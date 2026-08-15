class_name LevelGenerator
extends RefCounted
## Converts analysis data (onsets + energy) into a deterministic list of 3D
## level events, and builds the speed/distance map that places those events
## on the track.
##
## HOW BEAT DATA MAPS TO OBSTACLES
## ---------------------------------------------------------------------------
##  * Strong BASS onsets  -> SPIKE (beat-timed jump) or WALL (lane change)
##                           placed in the player's PROJECTED lane, so the
##                           action is always required, always on the beat.
##  * MID onsets          -> lane-blocking WALLs: either in the projected
##                           lane (forcing a dodge) or in a side lane
##                           (density/flavor that never traps the player).
##  * Sustained bass      -> OVERHEAD bars spanning all lanes -> slide.
##  * HIGH onsets         -> floating collectible NOTEs in beat-timed arcs.
##  * Rapid beat runs     -> zig-zag chains of alternating walls.
##  * Quiet sections      -> rest zones: no obstacles at all.
##
## PLAYABILITY GUARANTEES
##  * A virtual player lane is simulated; every forced action moves it, so a
##    valid path always exists.
##  * Consecutive actions are separated by at least `min_gap` seconds
##    (scaled by difficulty, never below a human reaction floor).
##  * Deterministic RNG seeded from the song file hash: same file = same
##    level, every time, so tracks can be practiced and mastered.

enum { TYPE_WALL, TYPE_SPIKE, TYPE_OVERHEAD, TYPE_NOTE }

## Event dictionary: { "t": float, "lane": 0|1|2, "type": int, "dist": float }
## ("dist" is filled by apply_distances() once the speed map exists.)


# ================================================================ generate ==

static func generate(analysis: Dictionary, difficulty: float, seed_value: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value

	var duration := float(analysis.get("duration", 0.0))
	var onsets: Array = analysis.get("onsets", [])
	var energy: Array = analysis.get("energy", [])
	var bass_energy: Array = analysis.get("bass_energy", [])
	var estep := float(analysis.get("energy_step", 0.5))

	# Reaction gap between REQUIRED actions. difficulty 0.5..1.5 maps to a
	# relaxed 0.9 s down to a tight 0.3 s; never below human limits.
	var min_gap := clampf(0.45 / maxf(difficulty, 0.1), 0.3, 0.9)

	var events: Array = []
	var lane_block_times: Array = [[], [], []]  # per-lane obstacle times (for note placement)
	var vlane := 1                              # simulated player lane
	var last_action := -10.0

	# ---- split onsets by band ---------------------------------------------
	var bass_onsets: Array = []
	var mid_onsets: Array = []
	var high_onsets: Array = []
	for o: Array in onsets:
		match int(o[2]):
			0: bass_onsets.append(o)
			1: mid_onsets.append(o)
			2: high_onsets.append(o)

	# ---- action obstacles from bass + mid onsets ---------------------------
	var action_sources: Array = []
	for o: Array in bass_onsets:
		if float(o[1]) >= 0.35:
			action_sources.append(o)
	for o: Array in mid_onsets:
		if float(o[1]) >= 0.45:
			action_sources.append(o)
	action_sources.sort_custom(func(a, b): return a[0] < b[0])

	var i := 0
	while i < action_sources.size():
		var o: Array = action_sources[i]
		var t := float(o[0])
		var s := float(o[1])
		var band := int(o[2])

		# Intro grace, outro grace, rest zones, reaction spacing.
		if t < 3.0 or t > duration - 1.5 \
				or _sample(energy, estep, t) < 0.18 \
				or t - last_action < min_gap:
			i += 1
			continue

		# Rapid sequence detection: 3+ strong onsets each < 0.42 s apart
		# become a zig-zag lane-change chain (respecting min_gap).
		var chain := _chain_length(action_sources, i, 0.42)
		if chain >= 3 and s >= 0.5:
			var dir := 1 if vlane == 0 else (-1 if vlane == 2 else (1 if rng.randf() < 0.5 else -1))
			var placed := 0
			var k := i
			while k < action_sources.size() and placed < mini(chain, 5):
				var ct := float(action_sources[k][0])
				if ct - last_action >= min_gap and ct < duration - 1.5:
					events.append({"t": ct, "lane": vlane, "type": TYPE_WALL})
					lane_block_times[vlane].append(ct)
					vlane = clampi(vlane + dir, 0, 2)
					if vlane == 0 or vlane == 2:
						dir = -dir
					last_action = ct
					placed += 1
				k += 1
			i = k
			continue

		if band == 0 and s >= 0.7 and rng.randf() < 0.55:
			# Strong bass hit -> spike in the player's lane: beat-timed jump.
			events.append({"t": t, "lane": vlane, "type": TYPE_SPIKE})
			lane_block_times[vlane].append(t)
			last_action = t
		elif band == 0 or rng.randf() < 0.6:
			# Wall in the projected lane -> forced lane change.
			events.append({"t": t, "lane": vlane, "type": TYPE_WALL})
			lane_block_times[vlane].append(t)
			vlane = _pick_new_lane(vlane, rng)
			last_action = t
		else:
			# Mid flavor wall in a side lane; no action required, so it only
			# needs light spacing (still recorded so notes avoid it).
			var side := _pick_new_lane(vlane, rng)
			events.append({"t": t, "lane": side, "type": TYPE_WALL})
			lane_block_times[side].append(t)
			last_action = maxf(last_action, t - min_gap * 0.5)
		i += 1

	# ---- sustained bass -> overhead slide bars ------------------------------
	# Scan the bass-energy profile; long loud-bass stretches get an overhead
	# bar roughly every 4 seconds, if the moment is clear of other actions.
	var next_overhead_ok := 6.0
	for bi in bass_energy.size():
		var t := bi * estep
		if t < next_overhead_ok or t < 4.0 or t > duration - 2.0:
			continue
		if _sustained(bass_energy, bi, estep, 1.0, 0.6):
			# Snap the bar to the nearest onset so the slide lands on a beat.
			var snap := _nearest_onset_time(onsets, t, 0.4)
			if _clear_of_actions(events, snap, min_gap):
				events.append({"t": snap, "lane": 1, "type": TYPE_OVERHEAD})
				for l in 3:
					lane_block_times[l].append(snap)
				next_overhead_ok = snap + 4.0

	# ---- high-frequency hits -> collectible note arcs -----------------------
	var beat_len := 60.0 / maxf(float(analysis.get("bpm", 120.0)), 1.0)
	var note_spacing := clampf(beat_len * 0.25, 0.12, 0.25)
	var last_arc_end := 0.0
	for o: Array in high_onsets:
		var t := float(o[0])
		var s := float(o[1])
		if s < 0.3 or t < 3.0 or t > duration - 2.0 or t < last_arc_end + 0.5:
			continue
		if _sample(energy, estep, t) < 0.15:
			continue

		var count := 3 + int(s * 3.0)                  # 3..6 notes per arc
		var sweep := rng.randf() < 0.4                 # sweep across lanes?
		var lane := rng.randi_range(0, 2)
		var sweep_dir := 1 if lane == 0 else (-1 if lane == 2 else (1 if rng.randf() < 0.5 else -1))
		for k in count:
			var nt := t + k * note_spacing
			if nt > duration - 1.0:
				break
			var nlane := lane
			if sweep:
				nlane = clampi(lane + k * sweep_dir, 0, 2)
			# Never place a note inside an obstacle.
			if _lane_blocked(lane_block_times[nlane], nt, 0.25):
				continue
			events.append({"t": nt, "lane": nlane, "type": TYPE_NOTE})
		last_arc_end = t + count * note_spacing

	# ---- minimum content guarantee ------------------------------------------
	# Silence-heavy or very short tracks still get something to do: add
	# beat-grid walls wherever the level would otherwise be empty for > 6 s.
	var action_count := 0
	for e: Dictionary in events:
		if e["type"] != TYPE_NOTE:
			action_count += 1
	if duration > 10.0 and action_count < int(duration / 6.0):
		var grid_t := maxf(float(analysis.get("first_beat", 0.0)), 4.0)
		while grid_t < duration - 2.0:
			if _clear_of_actions(events, grid_t, 2.0):
				events.append({"t": grid_t, "lane": vlane, "type": TYPE_WALL})
				vlane = _pick_new_lane(vlane, rng)
			grid_t += maxf(beat_len * 4.0, 2.0)

	events.sort_custom(func(a, b): return a["t"] < b["t"])
	return events


# ============================================================== speed map ==

## Precomputes cumulative distance as a function of song time. Forward speed
## scales with the song's energy profile and BPM, and obstacle positions are
## the integral of that speed, so speed changes never desync the level:
##   speed(t) = base * (0.75 + 0.55 * energy(t))
static func build_speed_map(analysis: Dictionary) -> Dictionary:
	var energy: Array = analysis.get("energy", [1.0])
	var estep := float(analysis.get("energy_step", 0.5))
	var bpm := float(analysis.get("bpm", 120.0))

	# Faster songs run faster: 100 BPM ~ 10 m/s, 160 BPM ~ 12.4 m/s.
	var base_speed := clampf(6.0 + bpm * 0.04, 8.0, 14.0)

	var speeds := PackedFloat32Array()
	var dists := PackedFloat32Array()
	speeds.resize(energy.size() + 1)
	dists.resize(energy.size() + 1)
	var cum := 0.0
	for i in energy.size():
		var spd := base_speed * (0.75 + 0.55 * float(energy[i]))
		speeds[i] = spd
		dists[i] = cum
		cum += spd * estep
	speeds[energy.size()] = base_speed
	dists[energy.size()] = cum

	return {"speeds": speeds, "dists": dists, "step": estep, "base": base_speed}


## Distance traveled along the track at song time `t` (piecewise linear).
static func dist_at(map: Dictionary, t: float) -> float:
	var step := float(map["step"])
	var dists: PackedFloat32Array = map["dists"]
	var speeds: PackedFloat32Array = map["speeds"]
	var idx := int(t / step)
	if t <= 0.0:
		return speeds[0] * t                     # extrapolate before 0
	if idx >= dists.size() - 1:
		return dists[dists.size() - 1] + (t - (dists.size() - 1) * step) * speeds[speeds.size() - 1]
	return dists[idx] + (t - idx * step) * speeds[idx]


## Current forward speed at song time `t`.
static func speed_at(map: Dictionary, t: float) -> float:
	var step := float(map["step"])
	var speeds: PackedFloat32Array = map["speeds"]
	var idx := clampi(int(t / step), 0, speeds.size() - 1)
	return speeds[idx]


## Stamps every event with its track distance so the renderer can place it.
static func apply_distances(events: Array, map: Dictionary) -> void:
	for e: Dictionary in events:
		e["dist"] = dist_at(map, float(e["t"]))


# ================================================================= helpers ==

static func _sample(profile: Array, step: float, t: float) -> float:
	if profile.is_empty():
		return 1.0
	return float(profile[clampi(int(t / step), 0, profile.size() - 1)])


## True if `profile` stays above `threshold` for `span` seconds around bin i.
static func _sustained(profile: Array, i: int, step: float, span: float, threshold: float) -> bool:
	var bins := maxi(1, int(span / step))
	if i + bins > profile.size():
		return false
	for k in range(i, i + bins):
		if float(profile[k]) < threshold:
			return false
	return true


## Number of consecutive onsets starting at `idx` with gaps below `max_gap`.
static func _chain_length(sources: Array, idx: int, max_gap: float) -> int:
	var count := 1
	var k := idx
	while k + 1 < sources.size() \
			and float(sources[k + 1][0]) - float(sources[k][0]) < max_gap:
		count += 1
		k += 1
	return count


static func _pick_new_lane(current: int, rng: RandomNumberGenerator) -> int:
	# Prefer adjacent lanes (single swipe); the far lane only from the middle.
	match current:
		0: return 1 if rng.randf() < 0.75 else 2
		2: return 1 if rng.randf() < 0.75 else 0
		_: return 0 if rng.randf() < 0.5 else 2


static func _nearest_onset_time(onsets: Array, t: float, max_dist: float) -> float:
	var best := t
	var best_d := max_dist
	for o: Array in onsets:
		var d: float = absf(float(o[0]) - t)
		if d < best_d:
			best_d = d
			best = float(o[0])
		if float(o[0]) > t + max_dist:
			break
	return best


## True if no action obstacle sits within `window` seconds of `t`.
static func _clear_of_actions(events: Array, t: float, window: float) -> bool:
	for e: Dictionary in events:
		if e["type"] == TYPE_NOTE:
			continue
		if absf(float(e["t"]) - t) < window:
			return false
	return true


## True if `times` (sorted-ish list of obstacle times in one lane) has an
## entry within `window` of `t`.
static func _lane_blocked(times: Array, t: float, window: float) -> bool:
	for bt in times:
		if absf(float(bt) - t) < window:
			return true
	return false
