extends Node2D

class_name CardGroup
# A reference to the Card scene
@export var card_scene: PackedScene

# List to hold references to all cards in this group
var cards = []
var scale_factor: float = 1.0
var curved: bool = false
var curve_rad_ratio = 1.0
var x_offset = 50
var face_up = false

var accept_drops = true
var follow_face := true    # false: the owner of this group sets card.face_up itself (TableView)
var layout_fn := Callable() # optional custom layout (e.g. cards placed around the table)
# Function to add a card to the group

func _ready():
	$Center.scale = Vector2(0.3,0.3)
	if !GameEngine.active:
		Net.groups[str(name)] = self

func add_card(suit, rank, layout=true):
	# Instance a new card
	var card = card_scene.instantiate()                    
	add_child(card)  # Add the card to this group

	# Set card properties
	card.set_card(suit, rank)
	if follow_face:
		card.face_up = face_up
	card.scale_factor = scale_factor
	card.is_anchored = true
	card.update_card_face()

	# Store the card in the cards array
	cards.append(card)

	# Position the card (for example, staggered layout for hands)
	if layout:
		layout_cards()
	
func move_card(card):
	var old = card.get_parent()
	var glob_pos = card.global_position
	var glob_rot = card.global_rotation
	if old:
		old.remove_child(card)
		if old is CardGroup and old != self:
			old.cards.erase(card)  # previously left stale in the old group
			old.layout_cards()
	if !cards.has(card):
		cards.append(card)
	add_child(card)
	if follow_face:
		card.face_up = face_up
	card.anchor_scale = scale_factor
	card.is_anchored = true
	card.global_position=glob_pos
	card.global_rotation=glob_rot
	card.update_card_face()
	layout_cards()
	
func set_scale_factor(new_scale_factor):
	scale_factor = new_scale_factor
	for card in cards:
		card.set_scale_factor(new_scale_factor)
	layout_cards()
# Function to lay out cards
func shuffle_cards():
	cards.shuffle()
	for i in range(len(cards)):
		$".".move_child(cards[i], i)
	
	layout_cards()
func layout_cards():
	if layout_fn.is_valid():
		layout_fn.call()
		return
	# Example: Layout cards in a line with slight offset
	var group_center = Vector2(cards.size()/2 * x_offset * scale_factor,0.0)
	var new_anchor = Vector2.ZERO
	if curved:
		group_center.y= -(curve_rad_ratio * x_offset)/2 * (1+cos(atan(group_center.x/(curve_rad_ratio * x_offset))))
	var angle = 0.0
	for i in range(cards.size()):
		#cards[i].global_transform = global_transform.affine_inverse() * cards[i].global_transform 
		new_anchor = Vector2(i * x_offset * scale_factor, 0)-group_center
		if curved:
			angle = atan((new_anchor.x)/(curve_rad_ratio * x_offset))
			new_anchor.y -= (curve_rad_ratio * x_offset) * cos(angle)
		cards[i].anchor_position = new_anchor
		cards[i].anchor_rotation = rad_to_deg(angle)

# Function to remove a card from the group
func remove_card(card):
	if cards.has(card):
		cards.erase(card)
		card.queue_free()  # Remove card from scene
		layout_cards()  # Update layout

# Flip all cards in the group
func flip_all_cards():
	for card in cards:
		card.flip()
