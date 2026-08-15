class_name Obstacle
extends Node3D
## A pooled 3D obstacle. One node can represent any obstacle type; `setup()`
## swaps the placeholder mesh when the pool recycles it into a different
## variant. game.gd owns the pool and repositions active obstacles every
## frame as a function of song time (see game.gd `_update_active_events`).
##
## Placeholder visuals (replace with real art later):
##   WALL     - tall magenta box blocking one lane (too tall to jump)
##   SPIKE    - orange cone in one lane (jump over it)
##   OVERHEAD - wide bar across all lanes at head height (slide under it)

## Heights used by game.gd's hit tests.
const WALL_SIZE := Vector3(1.8, 2.6, 0.5)
const SPIKE_HEIGHT := 1.4
const OVERHEAD_BAR_Y := 1.55

# Shared materials (built once, shared by every pooled instance).
static var _wall_mat: StandardMaterial3D
static var _spike_mat: StandardMaterial3D
static var _overhead_mat: StandardMaterial3D

var type := -1
var _mesh: MeshInstance3D


func _ready() -> void:
	_ensure_materials()
	_mesh = MeshInstance3D.new()
	add_child(_mesh)
	visible = false


## Configures this pooled node as the given LevelGenerator type.
func setup(new_type: int) -> void:
	if type != new_type:
		type = new_type
		match type:
			LevelGenerator.TYPE_WALL:
				var wall := BoxMesh.new()
				wall.size = WALL_SIZE
				_mesh.mesh = wall
				_mesh.material_override = _wall_mat
				_mesh.position = Vector3(0, WALL_SIZE.y * 0.5, 0)
			LevelGenerator.TYPE_SPIKE:
				var spike := CylinderMesh.new()
				spike.top_radius = 0.02
				spike.bottom_radius = 0.6
				spike.height = SPIKE_HEIGHT
				_mesh.mesh = spike
				_mesh.material_override = _spike_mat
				_mesh.position = Vector3(0, SPIKE_HEIGHT * 0.5, 0)
			LevelGenerator.TYPE_OVERHEAD:
				var bar := BoxMesh.new()
				bar.size = Vector3(6.6, 0.5, 0.5)
				_mesh.mesh = bar
				_mesh.material_override = _overhead_mat
				_mesh.position = Vector3(0, OVERHEAD_BAR_Y + 0.25, 0)
	visible = true


## Returns the node to the pool: hidden and parked far away.
func deactivate() -> void:
	visible = false
	position = Vector3(0, -100, 100)


static func _ensure_materials() -> void:
	if _wall_mat != null:
		return
	_wall_mat = StandardMaterial3D.new()
	_wall_mat.albedo_color = Color(0.4, 0.02, 0.25)
	_wall_mat.emission_enabled = true
	_wall_mat.emission = Color(1.0, 0.15, 0.6)
	_wall_mat.emission_energy_multiplier = 0.9

	_spike_mat = StandardMaterial3D.new()
	_spike_mat.albedo_color = Color(0.45, 0.2, 0.02)
	_spike_mat.emission_enabled = true
	_spike_mat.emission = Color(1.0, 0.5, 0.1)
	_spike_mat.emission_energy_multiplier = 0.9

	_overhead_mat = StandardMaterial3D.new()
	_overhead_mat.albedo_color = Color(0.35, 0.02, 0.02)
	_overhead_mat.emission_enabled = true
	_overhead_mat.emission = Color(1.0, 0.2, 0.2)
	_overhead_mat.emission_energy_multiplier = 0.9
