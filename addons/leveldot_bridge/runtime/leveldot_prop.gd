extends Node3D
## A prop whose model brings a camera. Model files exported with
## everything in them often carry the camera of the program they were made in;
## left in the level, it would be the first camera the game finds and take
## over the view. The level builder gives this script only to such props; it
## takes the model's cameras out when the game starts.


func _ready() -> void:
	for camera in find_children("*", "Camera3D", true, false):
		camera.queue_free()
