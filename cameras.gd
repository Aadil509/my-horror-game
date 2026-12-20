extends Node3D

@onready var camera_a = $Camera3D
@onready var player_camera = $"../Hero/CameraPivot/SpringArm3D/Camera3D"

func change_camera(new_camera: Camera3D):

	new_camera.make_current()

func _on_area_3d_body_entered(body):
	if body.is_in_group("player"):
		change_camera(camera_a)

func _on_area_3d_body_exited(body):
	if body.is_in_group("player"):
		change_camera(player_camera)
