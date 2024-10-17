extends Node2D

# Number of cards to spawn
var num_cards: int = 13

# Card spacing
var card_spacing: float = 70.0

# Path to the Card scene
@export var card_scene: PackedScene

# Called when the scene is ready
func _ready():
	var suits = ["hearts", "spades", "diamonds", "clubs"]
	for line in range(len(suits)):
		var suit = suits[line]
		for i in range(num_cards):
			var card = card_scene.instantiate()  # Create a new card
			card.set_card(suit, i+2)  # Set card suit and rank (for testing)
			card.global_position = Vector2(150 + i * card_spacing, 200+500*(0.2*line))  # Spread the cards out
			add_child(card)  # Add the card to the scene
