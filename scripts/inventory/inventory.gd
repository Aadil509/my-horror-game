extends Node

signal inventory_changed

var equipped_weapon: Dictionary = {}
var items: Array = []

const MAX_ITEMS = 12

func equip_weapon(item: Dictionary):
	if item["type"] != "weapon":
		print("This item cannot be equipped!")
		return false

	equipped_weapon = item
	print("Equipped: ", item["name"])
	inventory_changed.emit()
	return true

func unequip_weapon():
	if equipped_weapon.is_empty():
		return
	print("Unequipped: ", equipped_weapon["name"])
	equipped_weapon = {}
	inventory_changed.emit()

func is_equipped(item: Dictionary) -> bool:
	return not equipped_weapon.is_empty() and equipped_weapon["name"] == item["name"]

func add_item(item: Dictionary):
	if items.size() >= MAX_ITEMS:
		print("Inventory is full!")
		return false

	items.append(item)
	print("Added item: ", item["name"])
	inventory_changed.emit()
	return true

func remove_item(item_name: String):
	for item in items:
		if item["name"] == item_name:
			items.erase(item)
			print("Removed: ", item_name)
			inventory_changed.emit()
			return true

	return false

func print_inventory():
	print("------ INVENTORY ------")
	for item in items:
		print(item["name"])
	print("-----------------------")
