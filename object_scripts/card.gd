extends Area2D

# Card properties
var suit: String
var rank: int
var face_up: bool = true
var drag_enabled: bool = true  # Whether the card is draggable
var scale_factor: float = 0.3

# Internal variables for dragging
var dragging: bool = false
var move_up: bool = false
var will_flip: bool = false
var drag_offset = Vector2.ZERO

# References to Sprite and CollisionShape
 
var picture_cards = {11: "jack", 12:"queen", 13:"king", 14:"ace", 15:"joker"}

func _ready():
	$CollisionShape2D.shape = RectangleShape2D.new()
	$CollisionShape2D.shape.extents = Vector2(500, 726)  # Adjust the size as needed
	$Sprite2D.scale = Vector2(scale_factor,scale_factor)
	update_collision_shape()

# Initialize the card with a suit and rank
func set_card(s: String, r: int):
	suit = s
	rank = r
	update_card_face()

# Flip the card
func flip():
	face_up = !face_up
	update_card_face()

# Create card name
func card_name():
	var this_name  = ""
	if rank<=10:
		this_name =  str(rank) + "_of_" + suit
	else:
		this_name = picture_cards[rank] + "_of_" + suit
	return this_name

# Update the card's visual appearance
func update_card_face():
	var texture
	if face_up:
		var this_name = card_name()
		# Load a texture for the card's front (based on suit and rank)
		if rank>10 and rank < 14:
			texture = ResourceLoader.load("res://texture/cards/" + this_name + "2.png") as Texture2D
		else:
			texture = ResourceLoader.load("res://texture/cards/" + this_name + ".png") as Texture2D
	else:
		# Load the back of the card (card is face down)
		texture = ResourceLoader.load("res://texture/cards/back.png") as Texture2D
	$Sprite2D.set_texture(texture)
# Called when the player interacts with the card (dragging, etc.)

# Update the collision shape to match the sprite size
func update_collision_shape():
	# Check if the texture is loaded
	if $Sprite2D.texture:
		# Get the size of the texture
		var texture_size: Vector2 = $Sprite2D.texture.get_size()
		# Set the shape size (considering the scale)
		$CollisionShape2D.shape.extents = texture_size / 2 * scale_factor  # Divide by 2 because extents is half the size
	else:
		print("Error: Texture not loaded, cannot update collision shape.")

func _input_event(viewport, event, shape_idx):
	if event is InputEventMouseButton:
		# When left mouse button is pressed, start dragging
		var add_card = false
		if event.pressed:
			
			
			if get_tree().get_nodes_in_group("selected").is_empty():
				add_card = true
			elif get_tree().get_nodes_in_group("selected")[0].get_index() < $".".get_index():
				var prev_card = get_tree().get_nodes_in_group("selected")[0]
				prev_card.remove_from_group("selected")
				prev_card.dragging = false
				prev_card.move_up = false
				prev_card.will_flip = false

				add_card = true 
				
			if add_card:
				add_to_group("selected")
		else:
			# Stop dragging when the left mouse button is released
			remove_from_group("selected")
			dragging = false
			
		if add_card :
			if event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
				dragging = true
				move_up = true
				drag_offset = global_position - event.position		
			
			elif event.button_index == MouseButton.MOUSE_BUTTON_RIGHT and event.pressed:
				will_flip = true

# Update the card's position while being dragged
func _process(delta):
	if will_flip:
		flip()
		will_flip =false
	if dragging:
		if move_up:
			get_parent().move_child($".",-1)
			move_up = false
		global_position = get_global_mouse_position() + drag_offset
