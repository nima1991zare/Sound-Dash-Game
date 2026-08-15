extends Node3D
## The 3D gameplay scene. Owns and wires together:
##   * Conductor (master music clock)
##   * TrackBuilder (treadmill world)
##   * PlayerController + Camera3D (with beat sway / FOV kick / shake)
##   * Object pools for obstacles & collectibles (zero runtime allocation)
##   * Music-reactive environment (glow, lights, sky, particles)
##   * Scoring, combo, shields, HUD, pause menu, and the fail/finish flow
##
## SYNC MODEL: every frame we read `conductor.song_time` (derived from the
## audio hardware clock) and convert it to a track distance via the speed
## map. Every active event is then positioned at
##   z = -(event_dist - current_dist)
## so obstacles are a pure function of song time and can never drift.

const PlayerScene := preload("res://scenes/player.tscn")
const ObstacleScene := preload("res://scenes/obstacle.tscn")
const CollectibleScene := preload("res://scenes/collectible.tscn")

const LANE_W := 2.0
const LOOKAHEAD_DIST := 70.0      # spawn events this many meters ahead
const DESPAWN_DIST := 8.0         # release events this far behind
const OBSTACLE_POOL_SIZE := 24
const NOTE_POOL_SIZE := 40
const PERFECT_WINDOW := 0.12      # seconds around an onset for "PERFECT"

enum State { COUNTDOWN, RUNNING, ENDED }

var state := State.COUNTDOWN

# Core systems
var conductor: Conductor
var track: TrackBuilder
var player: PlayerController
var cam: Camera3D
var hud: Hud

# Level data
var events: Array = []
var speed_map: Dictionary = {}
var onset_times := PackedFloat32Array()   # sorted, for judgment lookups
var onset_strengths := PackedFloat32Array()
var analysis: Dictionary = {}

# Spawning / pooling
var _spawn_idx := 0
var _active: Array = []                   # [{ev, node}, ...]
var _obstacle_pool: Array = []
var _note_pool: Array = []

# Scoring
var score := 0
var combo := 0
var shields := 3
var notes_collected := 0
var notes_total := 0
var obstacles_total := 0
var hits := 0
var dodged := 0
var perfect_actions := 0

# Visuals
var _sun: DirectionalLight3D
var _env: Environment
var _sky_mat: ProceduralSkyMaterial
var _beat_particles: GPUParticles3D
var _sparkle_particles: GPUParticles3D
var _shake := 0.0
var _hue := 0.52
var _quality := "medium"

# Pause
var _pause_layer: CanvasLayer


func _ready() -> void:
	# Running game.tscn directly (F6) without a song: bail out gracefully.
	if not GameState.ready_to_play():
		push_warning("Sound Dash: no analyzed song in GameState; returning to song select.")
		GameState.goto_screen.call_deferred("song_select")
		return

	_quality = str(SaveManager.get_setting("quality"))
	analysis = GameState.analysis
	events = GameState.level_events

	# Reset per-run flags on the (persistent) event dictionaries so instant
	# retry works without regenerating the level.
	for e: Dictionary in events:
		e.erase("resolved")

	# Speed map: distance as a function of song time.
	speed_map = LevelGenerator.build_speed_map(analysis)
	LevelGenerator.apply_distances(events, speed_map)

	# Sorted onset times for beat-accuracy judgments and beat-strength FX.
	for o: Array in analysis.get("onsets", []):
		onset_times.append(float(o[0]))
		onset_strengths.append(float(o[1]))

	for e: Dictionary in events:
		if e["type"] == LevelGenerator.TYPE_NOTE:
			notes_total += 1
		else:
			obstacles_total += 1

	_build_environment()
	_build_world()
	_build_pools()
	_build_particles()
	_build_pause_menu()

	conductor = Conductor.new()
	add_child(conductor)
	conductor.setup(GameState.stream, analysis)
	conductor.beat.connect(_on_beat)
	conductor.song_finished.connect(func(): _finish_run(false))

	hud = Hud.new()
	add_child(hud)
	hud.set_shields(shields)

	_run_countdown()


# ============================================================== main loop ==

func _process(delta: float) -> void:
	if state != State.RUNNING:
		return

	var t := conductor.song_time
	var dist := LevelGenerator.dist_at(speed_map, t)

	track.update_track(dist)
	_spawn_ahead(dist)
	_update_active_events(dist, t)
	_update_camera(delta, t)
	_update_reactive_visuals(delta, t)

	hud.set_progress(conductor.progress())

	# Safety net: some streams stop a hair early/late.
	if t >= conductor.duration + 0.25:
		_finish_run(false)


# ================================================================ spawning ==

func _spawn_ahead(dist: float) -> void:
	while _spawn_idx < events.size() \
			and float(events[_spawn_idx]["dist"]) < dist + LOOKAHEAD_DIST:
		var ev: Dictionary = events[_spawn_idx]
		_spawn_idx += 1
		var node: Node3D
		if ev["type"] == LevelGenerator.TYPE_NOTE:
			if _note_pool.is_empty():
				continue                       # pool exhausted: skip visual
			node = _note_pool.pop_back()
			(node as Collectible).activate()
		else:
			if _obstacle_pool.is_empty():
				continue
			node = _obstacle_pool.pop_back()
			(node as Obstacle).setup(int(ev["type"]))
		_active.append({"ev": ev, "node": node})


func _release(entry: Dictionary) -> void:
	var node: Node3D = entry["node"]
	if node is Collectible:
		(node as Collectible).deactivate()
		_note_pool.append(node)
	else:
		(node as Obstacle).deactivate()
		_obstacle_pool.append(node)


## Repositions every active event from song time and resolves hits/pickups.
func _update_active_events(dist: float, _t: float) -> void:
	var i := _active.size() - 1
	while i >= 0:
		var entry: Dictionary = _active[i]
		var ev: Dictionary = entry["ev"]
		var node: Node3D = entry["node"]
		var dz := float(ev["dist"]) - dist          # meters ahead of player

		# Obstacle position is a pure function of song time (forward = -Z).
		var lane_x := (int(ev["lane"]) - 1) * LANE_W
		if ev["type"] == LevelGenerator.TYPE_OVERHEAD:
			lane_x = 0.0
		node.position = Vector3(lane_x, 0.0, -dz)

		# Hit / pickup window around the player (z = 0).
		if not ev.get("resolved", false) and absf(dz) < 0.45:
			_judge_event(ev, node, lane_x)

		# Passed behind: count dodges / misses and recycle the node.
		if dz < -DESPAWN_DIST:
			if not ev.get("resolved", false):
				ev["resolved"] = true
				if ev["type"] != LevelGenerator.TYPE_NOTE:
					dodged += 1
			_release(entry)
			_active.remove_at(i)
		i -= 1


## Math-based collision: lane overlap + player height vs. obstacle type.
func _judge_event(ev: Dictionary, node: Node3D, lane_x: float) -> void:
	var x_overlap := absf(player.position.x - lane_x)
	match int(ev["type"]):
		LevelGenerator.TYPE_NOTE:
			if x_overlap < 0.9 and player.position.y < 1.4:
				ev["resolved"] = true
				_collect_note(node)
		LevelGenerator.TYPE_WALL:
			# Too tall to jump: only a lane change avoids it.
			if x_overlap < 1.0:
				ev["resolved"] = true
				_register_hit(node)
		LevelGenerator.TYPE_SPIKE:
			# Jump over it (or be in another lane).
			if x_overlap < 0.8 and not player.is_airborne_high():
				ev["resolved"] = true
				_register_hit(node)
		LevelGenerator.TYPE_OVERHEAD:
			# Spans all lanes: sliding is the only way through.
			if not player.is_sliding():
				ev["resolved"] = true
				_register_hit(node)


# ================================================================= scoring ==

func _multiplier() -> float:
	return 1.0 + mini(combo, 50) * 0.06


func _collect_note(node: Node3D) -> void:
	notes_collected += 1
	combo += 1
	score += int(100 * _multiplier())
	hud.set_score(score)
	hud.set_combo(combo)
	if _sparkle_particles != null:
		_sparkle_particles.position = node.position + Vector3(0, 1, 0)
		_sparkle_particles.restart()
	(node as Collectible).visible = false   # recycled when it passes behind


func _register_hit(_node: Node3D) -> void:
	hits += 1
	combo = 0
	shields -= 1
	_shake = 0.5
	hud.set_combo(0)
	hud.set_shields(maxi(shields, 0))
	hud.flash_judgment("OUCH!", Color(1, 0.3, 0.3))
	if shields <= 0 or bool(SaveManager.get_setting("instant_fail")):
		_finish_run(true)


## Beat-accuracy bonus: actions timed within PERFECT_WINDOW of an onset.
func _on_player_action(_kind: String) -> void:
	if state != State.RUNNING:
		return
	if _nearest_onset_dt(conductor.song_time) <= PERFECT_WINDOW:
		perfect_actions += 1
		combo += 1
		score += int(25 * _multiplier())
		hud.set_score(score)
		hud.set_combo(combo)
		hud.flash_judgment("PERFECT!", Color(0.3, 1.0, 0.8))


## Seconds to the closest onset (binary search over the sorted time list).
func _nearest_onset_dt(t: float) -> float:
	if onset_times.is_empty():
		return INF
	var idx := onset_times.bsearch(t)
	var best := INF
	if idx < onset_times.size():
		best = minf(best, absf(onset_times[idx] - t))
	if idx > 0:
		best = minf(best, absf(onset_times[idx - 1] - t))
	return best


## Strength (0..1) of the onset nearest to time `t`, 0 if none nearby.
func _onset_strength_near(t: float, window: float) -> float:
	if onset_times.is_empty():
		return 0.0
	var idx := onset_times.bsearch(t)
	var best := 0.0
	for k in [idx - 1, idx]:
		if k >= 0 and k < onset_times.size() and absf(onset_times[k] - t) <= window:
			best = maxf(best, onset_strengths[k])
	return best


# ============================================================ run lifecycle ==

func _run_countdown() -> void:
	state = State.COUNTDOWN
	_countdown_step(3)


func _countdown_step(n: int) -> void:
	if n > 0:
		hud.show_countdown(str(n))
		get_tree().create_timer(0.8).timeout.connect(_countdown_step.bind(n - 1))
	else:
		hud.show_countdown("GO!")
		get_tree().create_timer(0.5).timeout.connect(func(): hud.show_countdown(""))
		state = State.RUNNING
		conductor.start()


func _finish_run(failed: bool) -> void:
	if state == State.ENDED:
		return
	state = State.ENDED
	conductor.stop()

	var note_ratio := float(notes_collected) / maxf(1.0, notes_total)
	var dodge_ratio := float(dodged) / maxf(1.0, obstacles_total)
	var accuracy := note_ratio * 0.6 + dodge_ratio * 0.4

	var grade := "F"
	if not failed:
		if accuracy >= 0.95:
			grade = "S"
		elif accuracy >= 0.85:
			grade = "A"
		elif accuracy >= 0.70:
			grade = "B"
		elif accuracy >= 0.50:
			grade = "C"
		else:
			grade = "D"

	var previous := SaveManager.get_score(GameState.song_hash)
	var new_best := false
	if not failed:
		new_best = SaveManager.record_score(GameState.song_hash,
				GameState.song_name, GameState.song_path,
				conductor.duration, score, grade)

	GameState.last_results = {
		"failed": failed,
		"score": score,
		"grade": grade,
		"accuracy": accuracy,
		"notes_collected": notes_collected,
		"notes_total": notes_total,
		"hits": hits,
		"best": maxi(int(previous.get("best_score", 0)), score if not failed else 0),
		"new_best": new_best,
	}
	GameState.goto_screen("results")


# =========================================================== pause handling ==

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause") and state == State.RUNNING:
		_set_paused(true)


func _notification(what: int) -> void:
	# Phone call / app switched to background / window lost focus:
	# pause audio and gameplay together. The clock resyncs on resume because
	# it is derived from the stream position.
	if what == NOTIFICATION_APPLICATION_PAUSED \
			or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		if state == State.RUNNING and is_inside_tree() and not get_tree().paused:
			_set_paused(true)


func _set_paused(paused: bool) -> void:
	get_tree().paused = paused
	_pause_layer.visible = paused
	conductor.set_music_paused(paused)


# ================================================================== world ==

func _build_world() -> void:
	track = TrackBuilder.new()
	add_child(track)

	player = PlayerScene.instantiate() as PlayerController
	add_child(player)
	player.action_performed.connect(_on_player_action)

	cam = Camera3D.new()
	cam.position = Vector3(0, 4.3, 5.5)
	cam.fov = 80.0
	add_child(cam)
	cam.look_at_from_position(cam.position, Vector3(0, 1.0, -8.0))


func _build_pools() -> void:
	# Everything is pre-instantiated: zero allocation during gameplay.
	for i in OBSTACLE_POOL_SIZE:
		var o := ObstacleScene.instantiate() as Obstacle
		add_child(o)
		o.deactivate()
		_obstacle_pool.append(o)
	for i in NOTE_POOL_SIZE:
		var c := CollectibleScene.instantiate() as Collectible
		add_child(c)
		c.deactivate()
		_note_pool.append(c)


func _build_environment() -> void:
	_env = Environment.new()
	_sky_mat = ProceduralSkyMaterial.new()
	_sky_mat.sky_top_color = Color(0.03, 0.02, 0.1)
	_sky_mat.sky_horizon_color = Color(0.2, 0.05, 0.3)
	_sky_mat.ground_bottom_color = Color(0.02, 0.02, 0.05)
	_sky_mat.ground_horizon_color = Color(0.2, 0.05, 0.3)
	var sky := Sky.new()
	sky.sky_material = _sky_mat
	_env.background_mode = Environment.BG_SKY
	_env.sky = sky
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	_env.ambient_light_energy = 0.6

	# Glow makes every emissive material pop; disabled on the low preset.
	if _quality != "low":
		_env.glow_enabled = true
		_env.glow_intensity = 0.9
		_env.glow_bloom = 0.1

	# Distance fog hides the segment spawn line at the horizon.
	_env.fog_enabled = true
	_env.fog_light_color = Color(0.1, 0.03, 0.18)
	_env.fog_density = 0.012

	var world_env := WorldEnvironment.new()
	world_env.environment = _env
	add_child(world_env)

	_sun = DirectionalLight3D.new()
	_sun.rotation_degrees = Vector3(-45, -30, 0)
	_sun.light_energy = 1.0
	_sun.light_color = Color(0.8, 0.7, 1.0)
	add_child(_sun)


func _build_particles() -> void:
	if _quality == "low":
		return

	# Burst fired on strong beats, ahead of the player between the rails.
	_beat_particles = _make_burst(Color(0.3, 1.0, 1.0), 24, 6.0)
	_beat_particles.position = Vector3(0, 0.5, -14)
	add_child(_beat_particles)

	# Sparkle fired at a note's position when collected.
	_sparkle_particles = _make_burst(Color(1.0, 0.9, 0.3), 16, 3.0)
	add_child(_sparkle_particles)


func _make_burst(color: Color, amount: int, velocity: float) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.one_shot = true
	p.explosiveness = 1.0
	p.lifetime = 0.7
	p.emitting = false

	var mat := ParticleProcessMaterial.new()
	mat.direction = Vector3(0, 1, 0)
	mat.spread = 80.0
	mat.initial_velocity_min = velocity * 0.5
	mat.initial_velocity_max = velocity
	mat.gravity = Vector3(0, -6, 0)
	mat.scale_min = 0.05
	mat.scale_max = 0.15
	mat.color = color
	p.process_material = mat

	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.12, 0.12, 0.12)
	var mesh_mat := StandardMaterial3D.new()
	mesh_mat.albedo_color = color
	mesh_mat.emission_enabled = true
	mesh_mat.emission = color
	mesh_mat.emission_energy_multiplier = 2.0
	mesh.material = mesh_mat
	p.draw_pass_1 = mesh
	return p


func _build_pause_menu() -> void:
	_pause_layer = CanvasLayer.new()
	_pause_layer.layer = 10
	_pause_layer.visible = false
	# Must keep processing while the tree is paused.
	_pause_layer.process_mode = Node.PROCESS_MODE_WHEN_PAUSED
	add_child(_pause_layer)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_pause_layer.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_pause_layer.add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 18)
	center.add_child(box)

	var title := Label.new()
	title.text = "PAUSED"
	title.add_theme_font_size_override("font_size", 52)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)

	var resume := Button.new()
	resume.text = "Resume"
	resume.custom_minimum_size = Vector2(300, 64)
	resume.pressed.connect(func(): _set_paused(false))
	box.add_child(resume)

	var restart := Button.new()
	restart.text = "Restart (skips analysis)"
	restart.custom_minimum_size = Vector2(300, 64)
	restart.pressed.connect(func():
		_set_paused(false)
		GameState.goto_screen("game"))
	box.add_child(restart)

	var quit := Button.new()
	quit.text = "Quit to Song Select"
	quit.custom_minimum_size = Vector2(300, 64)
	quit.pressed.connect(func():
		_set_paused(false)
		GameState.goto_screen("song_select"))
	box.add_child(quit)


# ================================================================ visuals ==

func _on_beat(_index: int) -> void:
	if state != State.RUNNING:
		return
	hud.pulse_beat()
	# Strong beats (backed by a real onset) kick the camera and fire sparks.
	var strength := _onset_strength_near(conductor.song_time, 0.1)
	if strength > 0.6:
		_shake = maxf(_shake, 0.18)
		if _beat_particles != null:
			_beat_particles.restart()


func _update_camera(delta: float, _t: float) -> void:
	_shake = maxf(_shake - delta * 2.0, 0.0)
	var shake_offset := Vector3(
			randf_range(-1, 1), randf_range(-1, 1), 0) * _shake * 0.12

	# Follow the player's lane at half strength + subtle beat sway.
	var sway := sin(conductor.beat_phase() * TAU) * 0.06
	var base := Vector3(player.position.x * 0.45 + sway, 4.3, 5.5)
	cam.position = cam.position.lerp(base, 8.0 * delta) + shake_offset

	# FOV kick at higher speeds (plus a touch of live bass).
	var speed_ratio: float = LevelGenerator.speed_at(speed_map, conductor.song_time) \
			/ float(speed_map["base"])
	var target_fov: float = 80.0 + (speed_ratio - 1.0) * 25.0 \
			+ AudioBusManager.bass_energy() * 3.0
	cam.fov = lerpf(cam.fov, target_fov, 5.0 * delta)


## Real-time spectrum -> environment. Visual only; gameplay comes from the
## offline analysis so it stays deterministic.
func _update_reactive_visuals(delta: float, t: float) -> void:
	var bass := AudioBusManager.bass_energy()

	track.set_pulse(bass)

	# Section hue: high-energy parts (chorus/drop) shift the neon accents.
	var energy_now := _energy_at(t)
	var target_hue := fposmod(0.52 + energy_now * 0.35, 1.0)
	_hue = lerpf(_hue, target_hue, 0.8 * delta)
	var accent := Color.from_hsv(_hue, 0.85, 1.0)
	track.set_accent_color(accent)
	_sun.light_color = accent.lerp(Color.WHITE, 0.5)
	_sun.light_energy = 0.8 + bass * 0.6

	# Skybox gradient driven by overall song energy.
	_sky_mat.sky_horizon_color = Color.from_hsv(_hue, 0.7, 0.25 + energy_now * 0.3)
	_sky_mat.ground_horizon_color = _sky_mat.sky_horizon_color

	if _env.glow_enabled:
		_env.glow_intensity = 0.8 + bass * 0.7


func _energy_at(t: float) -> float:
	var profile: Array = analysis.get("energy", [])
	if profile.is_empty():
		return 0.5
	var step := float(analysis.get("energy_step", 0.5))
	return float(profile[clampi(int(t / step), 0, profile.size() - 1)])
