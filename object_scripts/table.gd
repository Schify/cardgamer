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
	var image = Image.load_from_file("res://texture/table/playing_cards_template___wooden_back_by_toomanypenguins_d9r55w3-414w-2x.jpg")
	var texture = ImageTexture.create_from_image(image)
	texture.set_size_override(Vector2($TableSprite.scale.x,$TableSprite.scale.y))
	$TableSprite.texture = texture
	
	var suits = ["hearts", "spades", "diamonds", "clubs"]
	for line in [0,1]:
		var suit = suits[line]
		for i in range(num_cards):
			var card = card_scene.instantiate()  # Create a new card
			card.set_card(suit, i+2)  # Set card suit and rank (for testing)
			card.global_position = Vector2(150 + i * card_spacing, 200+500*(0.2*line))  # Spread the cards out
			add_child(card)  # Add the card to the scene
	
	for line in [0,1]:
		var group =card_group_scene.instantiate()
		
		var suit = suits[line+2]
		group.global_position = Vector2(150+card_spacing,  200+500*(0.2*(line+2)))
		for i in range(num_cards):
			group.add_card(suit, i+2)  # Set card suit and rank (for testing)
		
		add_child(group)
		group.set_scale_factor(0.3)
		for card in group.cards:
			await get_tree().create_timer(0.05).timeout
			card.move_to(card.global_position + Vector2(0,-10), 30, 0.2)
			
		await get_tree().create_timer(1.0).timeout
	print_tree_pretty()
