extends Area2D
class_name Card
# Card properties
var suit: String
var rank: int
var face_up: bool = true
var drag_enabled: bool = true  # Whether the card is draggable
var scale_factor: float = 0.3
var anchor_position = Vector2.ZERO
var anchor_rotation: float = 0.0
var anchor_scale: float = 0.0
var prev_anchor = [Vector2.ZERO, 0.0]
var margin_size : float = 0.15
var highlight_noise_offset : float = NAN
var is_anchored = false
var id := -1            # network id, set in set_card()
var remote_until := 0   # ms timestamp: another player is holding this card
var use_assets := false   # engine mode: faces come from AssetStore packs (set + key), not from suit/rank files
var asset_set := "std"
var asset_key := ""
var back_ref := ""       # "set:key" of the card back to draw while face down ("" = the set's default)
var back_set := "std"
var label_text := ""     # text drawn on the placeholder when a face image is missing
var hint := 0           # engine mode: 1 = playable (glows), -1 = not playable (dimmed), 0 = no hint
var press_pos := Vector2.ZERO  # where the left button went down (click vs drag)

# Internal variables for dragging
var dragging: bool = false
var move_up: bool = false
var moving: bool = false
var was_moving: bool = false
var will_flip: bool = false
var drag_offset = Vector2.ZERO
var diff = Vector2.ZERO
var speed = 10
var turn_speed = 1.0
var scale_speed = 0.9
var stillness_dist = 1
# References to Sprite and CollisionShape
 
var picture_cards = {11: "jack", 12:"queen", 13:"king", 14:"ace", 15:"joker"}

func _ready():
	$CollisionShape2D.shape = RectangleShape2D.new()
	$CollisionShape2D.shape.extents = Vector2(500, 726)  # Adjust the size as needed
	$Sprite2D.scale = Vector2(scale_factor,scale_factor)
	update_collision_shape()
	update_highlight()
	anchor_position = position
	anchor_rotation = rotation_degrees
	anchor_scale = scale_factor
	set_scale_factor(anchor_scale)

# Initialize the card with a suit and rank
func set_card(s: String, r: int):
	suit = s
	rank = r
	id = Net.card_id(s, r)
	Net.cards[id] = self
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
	if use_assets:
		_update_face_from_assets()
		return
	var texture: Texture2D
	if face_up:
		var this_name = card_name()
		# Load a texture for the card's front (based on suit and rank)
		if rank>10 and rank < 14:
			texture = load("res://texture/cards/" + this_name + "2.png") as Texture2D
		else:
			texture = load("res://texture/cards/" + this_name + ".png") as Texture2D
	else:
		# Load the back of the card (card is face down)
		texture = load("res://texture/cards/back.png") as Texture2D
	$Sprite2D.set_texture(texture)
# Called when the player interacts with the card (dragging, etc.)

# Engine mode: the face (or back) comes from the installed asset packs; a missing image shows a
# coloured placeholder with the card's id, so the game stays playable without the artwork.
func _update_face_from_assets() -> void:
	var tex: Texture2D = null
	var text := ""
	if face_up:
		tex = AssetStore.face(asset_set, asset_key)
		if tex == null:
			tex = AssetStore.placeholder(asset_set)
			text = label_text if label_text != "" else asset_key
	else:
		tex = AssetStore.back(back_ref, back_set)
		if tex == null:
			tex = load("res://texture/cards/back.png") as Texture2D
	var changed_size: bool = $Sprite2D.texture == null or tex == null or $Sprite2D.texture.get_size() != tex.get_size()
	$Sprite2D.set_texture(tex)
	_set_face_label(text, tex)
	if changed_size and is_inside_tree() and $CollisionShape2D.shape != null:
		update_collision_shape()

func _set_face_label(text: String, tex: Texture2D) -> void:
	var l: Label = $Sprite2D.get_node_or_null("FaceLabel")
	if text == "":
		if l != null:
			l.visible = false
		return
	if l == null:
		l = Label.new()
		l.name = "FaceLabel"
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		l.add_theme_color_override("font_color", Color(0.1, 0.1, 0.15))
		l.add_theme_font_size_override("font_size", 64)     # texture pixels: the sprite is scaled down
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		$Sprite2D.add_child(l)
	var sz := tex.get_size()
	l.size = sz * 0.8
	l.position = -l.size / 2.0
	l.text = text
	l.visible = true

# Update the collision shape to match the sprite size
func update_collision_shape():
	# Check if the texture is loaded
	
	if $Sprite2D.texture:
		# Get the size of the texture
		var texture_size: Vector2 = $Sprite2D.texture.get_size()
		# Set the shape size (considering the scale)
		$CollisionShape2D.shape.extents = texture_size / 2 * scale_factor  # Divide by 2 because extents is half the size
		#$Highlight.position = $Sprite2D.position - 0.5*texture_size*Vector2(margin_size*scale_factor, margin_size*scale_factor)
		update_highlight()
	else:
		print("Error: Texture not loaded, cannot update collision shape.")

func update_highlight():
	var texture_size: Vector2 = $Sprite2D.texture.get_size()
	var margin_width = min(texture_size[0], texture_size[1]) * margin_size
	$Highlight.set_size(Vector2(int(texture_size[0] + margin_width),
					 				int(texture_size[1]  + margin_width)))
	var rect_size = $Highlight.get_rect().size
	$Highlight.position =  - ( rect_size/ 2)
	$Highlight.material.set_shader_parameter("margin_size", 
					min(margin_width/rect_size.x,margin_width/rect_size.y)*scale_factor)
	if is_nan(highlight_noise_offset):
		#rng.seed=int(card_name())  # Initialize the seed
		randomize()
		highlight_noise_offset = randf()
		print("Highligh offset:", highlight_noise_offset, "\t", randi())
		$Highlight.material.set_shader_parameter("noise_offset",highlight_noise_offset)
		$Highlight.material.set_shader_parameter("noise.seed",randi())
	
func set_hint(h: int) -> void:
	hint = h
	$Highlight.visible = h > 0
	$Sprite2D.modulate = Color(0.62, 0.62, 0.66) if h < 0 else Color.WHITE

func set_scale_factor(new_scale_factor):
	if scale_factor == new_scale_factor:
		return
	scale_factor = new_scale_factor
	anchor_scale = new_scale_factor
	$Sprite2D.scale = Vector2(scale_factor,scale_factor)
	$Highlight.scale = Vector2(scale_factor,scale_factor)
	update_collision_shape()

func try_drop():
	if GameEngine.active and GameEngine.view:
		GameEngine.view.card_dropped(self)  # Lua game: the host decides what a drop means
		return
	for a in get_overlapping_areas():
		var p = a.get_parent()
		if p is CardGroup and p.accept_drops:
			Net.act("move", [id, str(p.name)])
			return
	Net.act("release", [id, !is_anchored, get_parent().to_global(anchor_position)])

# What remote peers see while someone else drags this card
func remote_drag(gpos):
	remote_until = Time.get_ticks_msec() + 400
	if get_parent().get_child(-1) != self:
		get_parent().move_child(self, -1)
	anchor_position = get_parent().to_local(gpos)


func move_to(pos = null, rot = null, scf = null):
	if pos:
		anchor_position = pos
	if rot:
		anchor_rotation = rot
	if scf:
		anchor_scale = scf 

func _input_event(viewport, event, shape_idx):
	if Time.get_ticks_msec() < remote_until:
		return  # another player is holding this card
	if !drag_enabled:
		return  # not interactive for this player (set by TableView)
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
				update_collision_shape()
		else:
			# Stop dragging when the left mouse button is released
			remove_from_group("selected")
			
			var clicked: bool = dragging and press_pos.distance_to(event.global_position) < 8.0
			if dragging && is_anchored && !move_up:
				anchor_position = prev_anchor[0]
				anchor_rotation = prev_anchor[1]
			if clicked and GameEngine.active and GameEngine.view:
				GameEngine.view.card_clicked(self)
			elif dragging:
				try_drop()
			dragging = false
			move_up = false
			
		if add_card :
			if event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
				dragging = true
				move_up = true
				drag_offset =  (global_position) - event.global_position
				press_pos = event.global_position
			
			elif event.button_index == MouseButton.MOUSE_BUTTON_RIGHT and event.pressed:
				will_flip = true

# Update the card's position while being dragged
func _process(delta):
	if will_flip:
		if !GameEngine.active:  # in Lua games flipping is a game rule, not a gesture
			Net.act("flip", [id, !face_up])
		will_flip = false
	if dragging:
		if move_up:#this marks the start of the movement
			move_up = false
			if is_anchored:
				prev_anchor = [anchor_position, anchor_rotation]
			else:
				get_parent().move_child($".",-1)
		anchor_position = get_parent().to_local(get_global_mouse_position() + drag_offset)
		Net.send_drag(id, get_global_mouse_position() + drag_offset)

	moving = false 
	
	diff = (abs(position-anchor_position))
	if  abs(diff.x)+ abs(diff.y) > stillness_dist || (anchor_position != position && was_moving):
		position = (lerp(position, anchor_position, speed * delta))
		was_moving = true
		moving = true
	
	if	rotation_degrees != anchor_rotation:
		rotation_degrees = lerp(rotation_degrees, anchor_rotation, turn_speed * delta)
		was_moving = true
		moving = true
		
	if scale_factor != anchor_scale: 
		scale_factor = lerp(scale_factor, anchor_scale, scale_speed * delta)
		$Sprite2D.scale = Vector2(scale_factor,scale_factor)
		$Highlight.scale= Vector2(scale_factor,scale_factor)
		update_highlight()
		was_moving = true
		moving = true
		
	if was_moving && !moving:
		was_moving = false
		update_card_face()
	
