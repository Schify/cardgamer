extends Node2D

# Number of cards to spawn
var num_cards: int = 13
# Card spacing
var card_spacing: float = 70.0

# Path to the Card scene
@export var card_scene: PackedScene
@export var card_group_scene: PackedScene


# Called when the scene is ready
func _ready():
	#load background textute
	#var image = Image.load_from_file("res://texture/table/playing_cards_template___wooden_back_by_toomanypenguins_d9r55w3-414w-2x.jpg")
	#var texture = ImageTexture.create_from_image(image)
	#texture.set_size_override(Vector2($TableSprite.scale.x,$TableSprite.scale.y))
	#$TableSprite.texture = texture
	test_layout()
	
func test_layout():	
	var suits = ["hearts", "spades", "diamonds", "clubs"]
	var deck =card_group_scene.instantiate()
	deck.name = "deck"  # deterministic names: must match on all peers
	deck.x_offset = 0

	deck.global_position = get_viewport_rect().size / 2
	deck.face_up = false
	
	for line in [0,1,2,3]:
		var suit = suits[line]
		for i in range(num_cards):
			var card = card_scene.instantiate()  # Create a new card
			card.set_card(suit, i+2)  # Set card suit and rank (for testing)
			deck.move_card(card)
	add_child(deck)
	deck.set_scale_factor(0.2)
	# hands are created on every peer BEFORE any waiting, so snapshots can reach them
	var hands = []
	var num_hands = 7
	for line in range(num_hands):
		hands.append( card_group_scene.instantiate())
		hands[-1].name = "hand_%d" % line
		hands[-1].scale_factor = 0.15
		hands[-1].x_offset = 120
		hands[-1].curved = true
		hands[-1].face_up = true
		var angle = PI * 2 / num_hands * line
		hands[-1].position = deck.global_position + Vector2(-400*sin(angle), 200*cos(angle))
		hands[-1].rotation = (angle)
		add_child(hands[-1])
		hands[-1].layout_cards()

	Net.table_ready()    # clients ask the host for the current state
	Net.shuffle(deck)    # host only; replaces deck.shuffle_cards()
	if !Net.is_host():
		return           # clients just follow the host's actions
	await get_tree().create_timer(5.0).timeout

	var which_hand = 0
	var which_card = 0
	for card in deck.cards.duplicate():  # duplicate: move_card now mutates deck.cards
		Net.act("move", [card.id, "hand_%d" % which_hand])
		which_hand = (which_hand+1)%num_hands
		which_card += 1
		await get_tree().create_timer(0.05).timeout
