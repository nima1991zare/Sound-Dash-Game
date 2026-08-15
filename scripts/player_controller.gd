class_name PlayerController
extends CharacterBody3D
## The runner. The player never moves forward (the world scrolls past it -
## see track_builder.gd); this script only handles:
##   * lane changes (smooth horizontal tween between 3 lanes)
##   * jumping (manual gravity for a snappy arcade arc)
##   * sliding (timed crouch with a squashed visual)
##   * input: keyboard actions AND touch swipes (swipe up/tap = jump,
##     down = slide, left/right = lane change)
##
## Gameplay collisions are resolved mathematically in game.gd (lane + height
## + track distance), which is deterministic and cheaper than physics.

signal action_performed(kind: String)   # "left" | "right" | "jump" | "slide"

const LANE_W := 2.0
const LANE_CHANGE_SPEED := 14.0   # m/s horizontal approach speed
const JUMP_VELOCITY := 8.2        # apex ~1.29 m at gravity 26
const GRAVITY := 26.0
const SLIDE_TIME := 0.6
const SWIPE_MIN_PX := 60.0        # touch gesture threshold

var lane := 1                     # 0 = left, 1 = middle, 2 = right
var y_velocity := 0.0
var slide_timer := 0.0

var _mesh: MeshInstance3D
var _touch_start := Vector2.ZERO
var _touch_index := -1


func _ready() -> void:
	_build_visuals()


func _physics_process(delta: float) -> void:
	# --- horizontal: ease toward the target lane -----------------------------
	var target_x := (lane - 1) * LANE_W
	position.x = move_toward(position.x, target_x, LANE_CHANGE_SPEED * delta)

	# --- vertical: manual gravity for arcade feel -----------------------------
	if position.y > 0.0 or y_velocity > 0.0:
		y_velocity -= GRAVITY * delta
		position.y = maxf(position.y + y_velocity * delta, 0.0)
		if position.y == 0.0:
			y_velocity = 0.0

	# --- slide timer + squash animation --------------------------------------
	if slide_timer > 0.0:
		slide_timer -= delta
	var target_scale_y := 0.45 if is_sliding() else 1.0
	_mesh.scale.y = lerpf(_mesh.scale.y, target_scale_y, 18.0 * delta)
	_mesh.position.y = 0.9 * _mesh.scale.y

	# Slight forward tilt while airborne, upright otherwise.
	var target_tilt := -0.35 if is_airborne() else 0.0
	_mesh.rotation.x = lerpf(_mesh.rotation.x, target_tilt, 10.0 * delta)


# ================================================================= queries ==

func is_airborne() -> bool:
	return position.y > 0.05


## High enough to clear a spike (checked by game.gd's hit logic).
func is_airborne_high() -> bool:
	return position.y > 0.7


func is_sliding() -> bool:
	return slide_timer > 0.0


# ================================================================= actions ==

func try_move(dir: int) -> void:
	var new_lane := clampi(lane + dir, 0, 2)
	if new_lane == lane:
		return
	lane = new_lane
	action_performed.emit("left" if dir < 0 else "right")


func try_jump() -> void:
	if is_airborne():
		return
	slide_timer = 0.0            # jumping cancels a slide
	y_velocity = JUMP_VELOCITY
	action_performed.emit("jump")


func try_slide() -> void:
	if is_airborne():
		# Air-slide: slam down fast, then slide on landing.
		y_velocity = -18.0
	slide_timer = SLIDE_TIME
	action_performed.emit("slide")


# =================================================================== input ==

func _unhandled_input(event: InputEvent) -> void:
	# Keyboard (desktop dev / testing).
	if event.is_action_pressed("move_left"):
		try_move(-1)
	elif event.is_action_pressed("move_right"):
		try_move(1)
	elif event.is_action_pressed("jump"):
		try_jump()
	elif event.is_action_pressed("slide"):
		try_slide()

	# Touch swipes (mobile). Mouse emulates touch in the editor.
	elif event is InputEventScreenTouch:
		if event.pressed and _touch_index == -1:
			_touch_index = event.index
			_touch_start = event.position
		elif not event.pressed and event.index == _touch_index:
			_resolve_swipe(event.position - _touch_start)
			_touch_index = -1


func _resolve_swipe(delta_px: Vector2) -> void:
	if delta_px.length() < SWIPE_MIN_PX:
		try_jump()               # short tap = jump
		return
	if absf(delta_px.x) > absf(delta_px.y):
		try_move(-1 if delta_px.x < 0.0 else 1)
	elif delta_px.y < 0.0:
		try_jump()               # swipe up
	else:
		try_slide()              # swipe down


# ================================================================= visuals ==

## Placeholder runner: an emissive cyan capsule (replace with a character
## model + AnimationPlayer later).
func _build_visuals() -> void:
	_mesh = MeshInstance3D.new()
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.35
	capsule.height = 1.8
	_mesh.mesh = capsule
	_mesh.position = Vector3(0, 0.9, 0)

	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.1, 0.7, 0.8)
	mat.emission_enabled = true
	mat.emission = Color(0.2, 1.0, 1.0)
	mat.emission_energy_multiplier = 1.2
	_mesh.material_override = mat
	add_child(_mesh)

	# Minimal collision shape so CharacterBody3D is well-formed (gameplay
	# hits are math-based; physics is not used for obstacle detection).
	var col := CollisionShape3D.new()
	var shape := CapsuleShape3D.new()
	shape.radius = 0.35
	shape.height = 1.8
	col.shape = shape
	col.position = Vector3(0, 0.9, 0)
	add_child(col)
