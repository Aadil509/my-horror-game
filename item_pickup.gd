
extends Area3D

@export var item_name = "Axe"
@export var item_type = "Combat"
@export var heal_amount: float = 0.0
var player_nearby = false


func _ready():
	body_entered.connect(_on_body_entered)
	body_exited.connect(_on_body_exited)


func _on_body_entered(body):
	if body is CharacterBody3D:
		player_nearby = true


func _on_body_exited(body):
	if body is CharacterBody3D:
		player_nearby = false


func _process(_delta):
	if player_nearby and Input.is_action_just_pressed("interact"):
		collect_item()


func collect_item():
	var item = {
		"name": item_name,
		"type": item_type,
		"heal_amount": heal_amount
	}

	if Inventory.add_item(item):
		queue_free()
