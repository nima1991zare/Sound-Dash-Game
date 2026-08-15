class_name Collectible
extends Node3D
## A pooled floating "note" pickup: a spinning golden coin (placeholder
## CylinderMesh) with an emissive glow. Spawned in beat-timed arcs by the
## level generator; collected when the player passes through its lane.

const HOVER_Y := 1.0        # height of the note center above the track

static var _mat: StandardMaterial3D

var _mesh: MeshInstance3D


func _ready() -> void:
	if _mat == null:
		_mat = StandardMaterial3D.new()
		_mat.albedo_color = Color(0.5, 0.4, 0.05)
		_mat.emission_enabled = true
		_mat.emission = Color(1.0, 0.85, 0.2)
		_mat.emission_energy_multiplier = 1.4

	_mesh = MeshInstance3D.new()
	var coin := CylinderMesh.new()
	coin.top_radius = 0.32
	coin.bottom_radius = 0.32
	coin.height = 0.08
	_mesh.mesh = coin
	_mesh.material_override = _mat
	_mesh.rotation.x = PI * 0.5    # face the player like a coin
	_mesh.position = Vector3(0, HOVER_Y, 0)
	add_child(_mesh)
	visible = false


func _process(delta: float) -> void:
	if visible:
		_mesh.rotation.z += delta * 4.0   # idle spin


func activate() -> void:
	visible = true


## Returns the node to the pool (game.gd fires the sparkle burst).
func deactivate() -> void:
	visible = false
	position = Vector3(0, -100, 100)
