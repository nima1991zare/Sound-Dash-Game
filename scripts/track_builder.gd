class_name TrackBuilder
extends Node3D
## Builds the endless track with a pool of segments recycled treadmill-style.
##
## The PLAYER never moves forward: it stays near the world origin (z = 0)
## while the world scrolls past, which avoids floating-point precision
## problems on long songs. Each frame `update_track(dist)` receives the total
## distance traveled and repositions the fixed pool of segments using
## `fposmod`, so segments that scroll behind the camera wrap around to the
## front - zero allocations at runtime.
##
## All geometry is placeholder primitives (BoxMesh) with emissive neon
## materials, easy to replace with real art later.

const SEG_LEN := 8.0          # meters per segment
const NUM_SEGS := 14          # 1 behind + 13 ahead = ~104 m visible
const LANE_W := 2.0           # matches PlayerController.LANE_W
const TRACK_W := LANE_W * 3.3 # floor width

var floor_material: StandardMaterial3D
var rail_material: StandardMaterial3D
var line_material: StandardMaterial3D

var _segments: Array[Node3D] = []


func _ready() -> void:
	_build_materials()
	for i in NUM_SEGS:
		var seg := _build_segment()
		add_child(seg)
		_segments.append(seg)
	update_track(0.0)


## Repositions the segment pool for the given traveled distance.
## Forward is -Z; segment i sits ahead of the previous one, and the fposmod
## offset scrolls them all toward +Z (past the player).
func update_track(dist: float) -> void:
	var offset := fposmod(dist, SEG_LEN)
	for i in NUM_SEGS:
		_segments[i].position.z = SEG_LEN * (1 - i) + offset


## Music-reactive pulse: drives the emissive strength of rails and lane
## lines from the real-time spectrum (called every frame by game.gd).
func set_pulse(energy: float) -> void:
	rail_material.emission_energy_multiplier = 0.6 + energy * 3.0
	line_material.emission_energy_multiplier = 0.3 + energy * 1.5


## Hue shift for song sections (verse/chorus): re-tints the neon accents.
func set_accent_color(color: Color) -> void:
	rail_material.emission = color
	line_material.emission = color * 0.7


func _build_materials() -> void:
	floor_material = StandardMaterial3D.new()
	floor_material.albedo_color = Color(0.05, 0.05, 0.1)
	floor_material.metallic = 0.4
	floor_material.roughness = 0.7

	rail_material = StandardMaterial3D.new()
	rail_material.albedo_color = Color(0.05, 0.3, 0.35)
	rail_material.emission_enabled = true
	rail_material.emission = Color(0.1, 0.9, 0.9)
	rail_material.emission_energy_multiplier = 1.0

	line_material = StandardMaterial3D.new()
	line_material.albedo_color = Color(0.1, 0.1, 0.2)
	line_material.emission_enabled = true
	line_material.emission = Color(0.1, 0.6, 0.7)
	line_material.emission_energy_multiplier = 0.5


## One track segment: floor slab + two neon rails + two lane-divider strips.
func _build_segment() -> Node3D:
	var seg := Node3D.new()

	var floor_mesh := MeshInstance3D.new()
	var slab := BoxMesh.new()
	slab.size = Vector3(TRACK_W, 0.3, SEG_LEN)
	floor_mesh.mesh = slab
	floor_mesh.material_override = floor_material
	floor_mesh.position = Vector3(0, -0.15, 0)
	seg.add_child(floor_mesh)

	for side in [-1.0, 1.0]:
		var rail := MeshInstance3D.new()
		var rail_mesh := BoxMesh.new()
		rail_mesh.size = Vector3(0.25, 0.5, SEG_LEN)
		rail.mesh = rail_mesh
		rail.material_override = rail_material
		rail.position = Vector3(side * (TRACK_W * 0.5 + 0.12), 0.25, 0)
		seg.add_child(rail)

	for lane_line in [-1.0, 1.0]:
		var line := MeshInstance3D.new()
		var line_mesh := BoxMesh.new()
		line_mesh.size = Vector3(0.08, 0.02, SEG_LEN)
		line.mesh = line_mesh
		line.material_override = line_material
		line.position = Vector3(lane_line * LANE_W * 0.5, 0.02, 0)
		seg.add_child(line)

	return seg
