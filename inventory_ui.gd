extends Control

@onready var grid = $Panel/GridContainer
@onready var hero = get_node("../Hero")

@onready var health_bar = $Panel/HealthBar
@onready var health_text = $Panel/HealthText


func _ready():
	
	create_slots()

	Inventory.inventory_changed.connect(update_inventory)

	hero.health_changed.connect(update_health)

	update_health(hero.current_health, hero.max_health)
	update_inventory()

	visible = false
	  
func update_health(current, maximum):
	health_bar.max_value = maximum
	health_bar.value = current

	health_text.text = str(current) + " / " + str(maximum) + " HP"
 

func _unhandled_input(event):
	if event.is_action_pressed("inventory") and not event.is_echo():

		visible = not visible

		# Pause or resume the entire game
		get_tree().paused = visible

		if visible:
			update_inventory()

		get_viewport().set_input_as_handled()
	

func create_slots():
	for i in range(12):
		var slot = Button.new()

		slot.text = "Empty"
		slot.custom_minimum_size = Vector2(300, 40)

		slot.pressed.connect(_on_slot_pressed.bind(i))

		grid.add_child(slot)

func _on_slot_pressed(index: int):
	if index >= Inventory.items.size():
		return

	var item = Inventory.items[index]

	if item["type"] == "healing":
		if hero.current_health >= hero.max_health:
			print("Health is already full!")
			return

		hero.heal(item["heal_amount"])
		Inventory.remove_item(item["name"])

	elif item["type"] == "weapon":
		var is_equipped = not Inventory.equipped_weapon.is_empty() \
			and Inventory.equipped_weapon["name"] == item["name"]

		if is_equipped:
			Inventory.unequip_weapon()
			hero.on_weapon_unequipped()
		else:
			Inventory.equip_weapon(item)
			hero.equip_axe()
			
			
func update_inventory():
	var slots = grid.get_children()
	
	for i in range(slots.size()):
		if i < Inventory.items.size():
			slots[i].text = Inventory.items[i]["name"]
		else:
			slots[i].text = "Empty"
