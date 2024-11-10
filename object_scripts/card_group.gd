extends Node2D


# A reference to the Card scene
@export var card_scene: PackedScene

# List to hold references to all cards in this group
var cards = []
var scale_factor: float = 1.0
var curved: bool = true

# Function to add a card to the group
func add_card(suit, rank, face_up=true):
	# Instance a new card
	var card = card_scene.instantiate()                    
	add_child(card)  # Add the card to this group

	# Set card properties
	card.set_card(suit, rank)
	card.face_up = face_up
	card.scale_factor = scale_factor
	card.is_anchored = true
	card.update_card_face()

	# Store the card in the cards array
	cards.append(card)

	# Position the card (for example, staggered layout for hands)
	layout_cards()
func set_scale_factor(new_scale_factor):
	scale_factor = new_scale_factor
	for card in cards:
		card.set_scale_factor(new_scale_factor)
	layout_cards()
# Function to lay out cards
func layout_cards():
	# Example: Layout cards in a line with slight offset
	var x_offset = 50
	for i in range(cards.size()):
		cards[i].position = Vector2(i * x_offset * scale_factor, 0)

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
