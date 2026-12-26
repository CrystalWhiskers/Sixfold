class_name BossFight
extends RefCounted

## Boss defence: one boss against an open field of three zones and four crystals,
## in one long continuous battle on the ordinary CombatSim.
##
## The board (make_map) is one wide open battlefield. The boss enters at the top.
## Below it are three wide ZONES, Left, Middle and Right, marked only by the colour
## of the ground and a few scattered rocks for cover. Each has a crystal standing in
## it. A fourth zone runs down the middle towards the bottom, holding the Central
## Crystal as far from the boss's entry as the board allows; it is sealed until the
## other three are gone. The boss goes for the zone crystals in a fixed order
## (BossData.crystal_order), fighting whatever gets in its way. When the last breaks,
## the seal comes off and it turns on the centre.
##
## The armies come from the Barracks: three sections, one per zone. Every
## `wave_seconds` each section sends a fresh copy of itself to its zone's crystal,
## on top of whoever is still standing (reinforcements STACK). Its units default to
## guarding that crystal, and go after the boss — anywhere on the field — once it
## comes within reach of them or of their crystal. A zone at its cap keeps the
## rest of a wave waiting, at most one section's worth, and drops them in as space
## opens. After the merge every section's wave arrives around the Central Crystal.
##
## The sim calls in three places: boss_turn() is the boss's whole turn, tick() runs
## the clocks and the waves, outcome() decides the fight, and holds() lets a guard
## stand still without pathfinding. Everything else — damage, death, summons, the
## event log — is the sim's ordinary machinery.

const UNDECIDED := -2

const WIDTH := 17
const HEIGHT := 26
## Rows 0..HUB_ROWS-1 are where the boss comes in.
const HUB_ROWS := 4
const ZONE_NAMES := ["Left", "Middle", "Right", "Central"]
## Zone boundaries: the Middle zone is the middle columns down to CENTRAL_TOP, the
## Central zone the same columns below it, Left and Right everything either side.
const MIDDLE_COLS := Vector2i(6, 10)
const CENTRAL_TOP := 18
const CRYSTAL_CELLS := [Vector2i(2, 17), Vector2i(8, 11), Vector2i(14, 17)]
const CENTRAL_CELL := Vector2i(8, 24)
const BOSS_CELL := Vector2i(8, 1)
## Scattered broken wall: cover, not corridors. Short segments, never a line.
const ROCKS := [
	Vector2i(4, 6), Vector2i(5, 6), Vector2i(11, 6), Vector2i(12, 6),
	Vector2i(1, 9), Vector2i(15, 9),
	Vector2i(7, 8), Vector2i(9, 8),
	Vector2i(4, 13), Vector2i(12, 13),
	Vector2i(7, 15), Vector2i(9, 15),
	Vector2i(2, 21), Vector2i(3, 21), Vector2i(13, 21), Vector2i(14, 21),
	Vector2i(6, 20), Vector2i(10, 20),
]
## How close a unit has to be for the boss to aim a move at it rather than at the
## crystal it is walking to.
const AIM_RADIUS := 4
## A guard leaves its crystal for the boss once the boss is this close to it...
const ENGAGE_RANGE := 6
## ...or this close to the crystal it guards.
const GUARD_RADIUS := 7
## How long a dash or leap takes on screen. The move itself is instant.
const LEAP_TIME := 0.18
## The sim's timeout when the boss has no time limit: never, in practice.
const NO_TIME_LIMIT := 1.0e9


## True only while a big move's blow is landing on a crystal that stood in its way.
var _crystal_accident := false
## The aim a sweep started with, kept for its later beats.
var _sweep_aim := Vector2i.ZERO
## Seconds before she may answer a crowd with her surround move again.
var surround_cd := 0.0
## Burning ground: {cells, left, tick, dps}.
var _blazes: Array[Dictionary] = []


func crowd_around() -> int:
	## How many of the army stand within two tiles of her.
	var n := 0
	for v in sim.board.units_in_box(boss.cell, 2, player_team()):
		if v.is_alive() and not v.structure:
			n += 1
	return n


func _tick_hazards() -> void:
	if surround_cd > 0.0:
		surround_cd -= CombatSim.TICK
	# The burning ground: twice a second, everything of the army standing in it burns.
	var i := _blazes.size() - 1
	while i >= 0:
		var b: Dictionary = _blazes[i]
		b.left = float(b.left) - CombatSim.TICK
		b.tick = float(b.tick) + CombatSim.TICK
		if float(b.tick) >= 0.5:
			b.tick = float(b.tick) - 0.5
			for c in b.cells:
				var v := sim.board.unit_at(c)
				if v != null and v.team == player_team() and v.is_alive() and not v.structure:
					_soul_blow = bool(b.get("soul", false))
					sim._damage(v, float(b.dps) * 0.5, boss, true)
					_soul_blow = false
		if float(b.left) <= 0.0:
			_blazes.remove_at(i)
		i -= 1
	# The mana seal wears off.
	for u in sim._units:
		if u.mana_suppressed > 0.0:
			u.mana_suppressed = maxf(u.mana_suppressed - CombatSim.TICK, 0.0)


func max_hit() -> float:
	## The most one blow can take off her, or INF with no cap. It creeps up with the
	## army: `max_hit_growth` more of the base cap per average upgrade level.
	if data.max_hit_percent <= 0.0:
		return INF
	var base := boss.stat(StatModifier.Stat.MAX_HP) * data.max_hit_percent
	return base * (1.0 + data.max_hit_growth * army_level())


func army_level() -> float:
	## The army's average upgrade level across its unit types, 0 with no barracks.
	if barracks == null or barracks.types.is_empty():
		return 0.0
	var total := 0
	for t in barracks.types:
		total += barracks.level_of(t.id)
	return float(total) / float(barracks.types.size())


func shape_crystal_damage(amount: float, source: UnitInstance, crystal: UnitInstance = null) -> float:
	## Her own blow on a crystal deals a fixed `crystal_hit_damage`; an accidental chip
	## from a big move keeps its own small, capped amount.
	if bulwark_left > 0.0:
		return 0.0
	if _loop_striking:
		return data.loop_strike_damage
	if _crystal_accident or source != boss or data.crystal_hit_damage <= 0.0:
		return amount
	if crystal == crystals[3] and data.central_hit_damage > 0.0:
		return data.central_hit_damage
	return data.crystal_hit_damage


func shape_boss_damage(amount: float, source: UnitInstance) -> float:
	## Every hit on her, after all the usual multipliers: ranged blows are cut by her
	## ranged resistance, and nothing lands bigger than her single-hit cap.
	var out := amount
	if source != null and source.team == player_team() and not source.structure:
		# Remembered, so she turns on whoever is hitting her.
		_struck_by[source.uid] = sim.elapsed
	if source != null and source.is_ranged():
		var reach := UnitData.band_tiles(source.stat_int(StatModifier.Stat.ATTACK_RANGE))
		var p := _phase()
		var resist := p.ranged_resist if p != null and p.ranged_resist > 0.0 else data.ranged_resist
		if reach >= data.long_range_tiles:
			var far := p.long_range_resist if p != null and p.long_range_resist > 0.0 else data.long_range_resist
			resist = maxf(resist, far)
		out *= 1.0 - clampf(resist, 0.0, 0.95)
	out = minf(out, max_hit())
	if gate_holds():
		# The health gate: nothing takes her below it until her recovery is over.
		out = minf(out, maxf(boss.current_hp - gate_hp(), 0.0))
	if source != null and source.team == player_team() and out > 0.0 and posture_cd <= 0.0:
		# Her posture: enough damage and she reels (see _check_posture).
		posture += out
	if source != null and source.team == player_team() and out > 0.0 and not source.boss \
			and not source.structure and source.is_alive():
		_reflect_petals(source, out)
	return out


# --- The health gate ------------------------------------------------------------

## Set once her gate has been reached (it is reached only once a fight).
var gate_reached := false


func gate_holds() -> bool:
	## True while the gate stands between her and the rest of her bar: in the gate's
	## phase, until it has been reached and her recovery is under way.
	return (data.gate_move != null and data.gate_phase >= 0 and phase == data.gate_phase
		and not gate_reached and pause_left <= 0.0)


func gate_hp() -> float:
	## The health the gate holds her at: `gate_at` of the way down the gate phase's bar.
	var full := boss.stat(StatModifier.Stat.MAX_HP)
	var top := data.phases[phase].hp_threshold * full
	var bottom := (data.phases[phase + 1].hp_threshold * full
		if phase + 1 < data.phases.size() else 0.0)
	return top - (top - bottom) * clampf(data.gate_at, 0.0, 1.0)


func _check_gate() -> void:
	## At the gate she takes no damage, and as soon as she is free of what she is in
	## the middle of she goes off to recover — sealed, healing, everything summoned.
	if not gate_holds() or not boss.is_alive() or boss.current_hp > gate_hp() + 0.5:
		return
	if in_stance() or not marked.is_empty():
		return
	gate_reached = true
	_begin_retreat(data.gate_move, true)
	boss.sealed = true


## Her lasting gain from the army's dead: one modifier, re-laid when the count grows.
var _death_mod: StatModifier = null
var dead_counted := 0


func _tick_death_power() -> void:
	if data.death_power <= 0.0 or not boss.is_alive():
		return
	var dead := 0
	for u in sim._units:
		if u.team == player_team() and not u.structure and not u.is_alive() and not u.is_lit():
			dead += 1
	if dead == dead_counted:
		return
	dead_counted = dead
	if _death_mod != null:
		boss.battle_modifiers.erase(_death_mod)
	_death_mod = StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT,
		data.death_power * float(dead))
	boss.add_battle_modifier(_death_mod)


## Her gain from what she kills herself: a small, lasting share of attack per kill,
## bigger for a higher tier and a more upgraded type, much smaller for an execution.
var kill_power := 0.0
var _kill_mod: StatModifier = null
var _executing := false


func kill_gain(victim: UnitInstance, executed := false) -> float:
	if data.kill_power <= 0.0 or victim == null:
		return 0.0
	var tier := float(maxi(victim.data.tier, 1) - 1)
	var lv := 0.0
	if barracks != null:
		lv = float(barracks.level_of(victim.data.id))
	var gain := data.kill_power * (1.0 + data.kill_power_per_tier * tier) * (1.0 + data.kill_power_per_level * lv)
	if executed:
		gain *= clampf(data.kill_execute_share, 0.0, 1.0)
	return gain


func on_army_fell(victim: UnitInstance, killer_uid: int) -> void:
	## Called for every death in the fight; only the army units SHE kills count.
	if victim == null or victim.structure or victim.team != player_team():
		return
	if boss == null or killer_uid != boss.uid or not boss.is_alive():
		return
	var gain := kill_gain(victim, _executing)
	if gain <= 0.0:
		return
	kill_power += gain
	if _kill_mod != null:
		boss.battle_modifiers.erase(_kill_mod)
	_kill_mod = StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT,
		kill_power)
	boss.add_battle_modifier(_kill_mod)


func _tick_regen() -> void:
	var p := _phase()
	if p != null and p.regen > 0.0 and boss.is_alive():
		heal_boss(boss.stat(StatModifier.Stat.MAX_HP) * p.regen * CombatSim.TICK)


func top_army_tier() -> int:
	## The highest tier of anything in the army on the field right now, 0 if none.
	var top := 0
	for u in sim.board.units_view():
		if u.team == player_team() and u.is_alive() and not u.structure and u.data != null:
			top = maxi(top, u.data.tier)
	return top


func execute_tier(mv: BossMove) -> int:
	## The tier a move will execute outright, or 0 if it executes nothing: the army's
	## highest tier, as long as that is at least the move's minimum.
	if mv == null or not mv.executes_top_tier:
		return 0
	var top := top_army_tier()
	return top if top >= maxi(mv.execute_min_tier, 1) else 0

## How many times she has surged (see BossData.enrage_*), and the modifiers that carry
## it, one pair per surge.
var enrage_stacks := 0
var _enrage_mods: Array[StatModifier] = []


func next_enrage_at() -> float:
	## The fight time of her next surge, or INF if she never enrages.
	if data.enrage_every <= 0.0:
		return INF
	return data.enrage_after + data.enrage_every * float(enrage_stacks)


func _tick_enrage() -> void:
	## The longer the fight, the stronger she gets: no clock runs out, but every surge
	## makes her hit harder and faster, and her summons tougher, for good.
	if not boss.is_alive() or sim.elapsed < next_enrage_at():
		return
	enrage_stacks += 1
	for m in [StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT,
				data.enrage_attack),
			StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT,
				data.enrage_speed)]:
		boss.add_battle_modifier(m)
		_enrage_mods.append(m)
	sim._emit("boss_enrage", {uid = boss.uid, cell = boss.cell, stacks = enrage_stacks,
		attack = data.enrage_attack * enrage_stacks, speed = data.enrage_speed * enrage_stacks,
		minions = data.enrage_minions * enrage_stacks, next_at = next_enrage_at()})

var data: BossData = null
var sim: CombatSim = null
var barracks: Barracks = null
var boss: UnitInstance = null
## Index 0..2 are the zone crystals, 3 is the Central Crystal.
var crystals: Array[UnitInstance] = []

var phase := 0
var merged := false
## Position in the phase's move list of the NEXT move to be marked.
var move_index := 0
var gap_left := 0.0
## Seconds left of a phase change's announcement, during which it does nothing.
var pause_left := 0.0
## The move currently marked on the board, or empty: {move, cells, left, aim}.
var marked: Dictionary = {}
var wave_left := 0.0
var waves := 0

## Units waiting for room, per zone (index 3 = the Central zone, after the merge).
var queued: Array = [[], [], [], []]
## uid -> the zone a unit was sent to guard: 0..2, or 3 once the armies merge.
var zone_of_uid: Dictionary = {}
var _phase_mods: Array[StatModifier] = []


# --- The board ----------------------------------------------------------------

static func make_map(arena: StringName = &"") -> MapData:
	var m := MapData.new()
	m.id = &"boss_field"
	m.display_name = "The Open Field"
	if arena == &"garden":
		return _make_garden(m)
	m.width = WIDTH
	m.height = HEIGHT
	m.has_neutral = false
	m.asymmetric = true
	var rows := PackedStringArray()
	for y in HEIGHT:
		var row := ""
		for x in WIDTH:
			row += MapData.WALL if ROCKS.has(Vector2i(x, y)) else MapData.OPEN
		rows.append(row)
	m.rows = rows
	m.note = "One open battlefield in four zones, with scattered rock for cover."
	return m


## The Blooming Garden (the Hollow Bloom's arena): the field itself is a flower — a
## round heart round the Middle crystal, and six petals reaching out from it: up to
## her entry, down to the Central crystal, and two to each side, the lower pair
## through the Left and Right crystals. Everything outside the petals is open water
## (void) no one can stand in. Petal k matches her petal k, so each lights up in its
## own colour when she grows that power.
const FLOWER_HEART := Vector2(8.0, 12.5)
const FLOWER_HEART_RADIUS := 3.3
## Where each petal points, clockwise from the top (matching her own six petal slots).
const FLOWER_TIPS := [
	Vector2(8.0, -1.0), Vector2(16.5, 4.5), Vector2(16.0, 20.5),
	Vector2(8.0, 26.5), Vector2(0.0, 20.5), Vector2(-0.5, 4.5),
]
const FLOWER_NONE := -2
const FLOWER_HEART_ID := -1


static func flower_petal_of(c: Vector2i) -> int:
	## Which part of the flower a tile is: FLOWER_HEART_ID for the heart, 0..5 for a
	## petal, FLOWER_NONE for the water round it.
	var p := Vector2(c)
	if p.distance_to(FLOWER_HEART) <= FLOWER_HEART_RADIUS:
		return FLOWER_HEART_ID
	for i in FLOWER_TIPS.size():
		var axis: Vector2 = FLOWER_TIPS[i] - FLOWER_HEART
		var length := axis.length()
		var d := axis / length
		var rel := p - FLOWER_HEART
		var along := rel.dot(d)
		if along < 0.0 or along > length + 0.6:
			continue
		# A teardrop: narrow at the heart, widest a little past halfway, pointed tip.
		var u := clampf(along / length, 0.0, 1.0)
		var width := 2.1 * pow(sin(u * PI), 0.8) + 0.7
		if absf(rel.dot(Vector2(-d.y, d.x))) <= width:
			return i
	return FLOWER_NONE


static func flower_outline(i: int) -> PackedVector2Array:
	## Petal `i` as a smooth teardrop, in tile units with (0, 0) the top-left corner
	## of the board, drawn half a tile wider than the tiles it covers so the shape
	## wraps them. For the view only: what is walkable is flower_petal_of().
	var axis: Vector2 = FLOWER_TIPS[i] - FLOWER_HEART
	var length := axis.length()
	var d := axis / length
	var side := Vector2(-d.y, d.x)
	var origin := FLOWER_HEART + Vector2(0.5, 0.5)
	var reach := length + 1.0
	var pts := PackedVector2Array()
	var steps := 18
	for k in steps + 1:
		var u := float(k) / float(steps)
		pts.append(origin + d * (u * reach) + side * _outline_width(u, reach / length))
	for k in range(steps - 1, -1, -1):
		var u := float(k) / float(steps)
		pts.append(origin + d * (u * reach) - side * _outline_width(u, reach / length))
	return pts


static func _outline_width(u: float, stretch: float) -> float:
	## Half the petal's drawn width `u` of the way out: the walkable teardrop's width
	## plus half a tile, closing to a point over the last sixth.
	var walk := 2.1 * pow(sin(minf(u * stretch, 1.0) * PI), 0.8) + 0.7
	return (walk + 0.45) * minf(1.0, (1.0 - u) * 6.0)


static func _make_garden(m: MapData) -> MapData:
	m.id = &"boss_garden"
	m.display_name = "The Blooming Garden"
	m.width = WIDTH
	m.height = HEIGHT
	m.has_neutral = false
	m.asymmetric = true
	var rows := PackedStringArray()
	for y in HEIGHT:
		var row := ""
		for x in WIDTH:
			row += MapData.VOID if flower_petal_of(Vector2i(x, y)) == FLOWER_NONE else MapData.OPEN
		rows.append(row)
	m.rows = rows
	m.note = "A field shaped like a flower: a round heart and six petals, with water all round."
	return m


static func zone_of_cell(c: Vector2i) -> int:
	## 0/1/2 for the Left/Middle/Right zones, 3 for the Central zone, -1 for the
	## boss's entry at the top.
	if c.y < HUB_ROWS:
		return -1
	if c.x >= MIDDLE_COLS.x and c.x <= MIDDLE_COLS.y:
		return 3 if c.y >= CENTRAL_TOP else 1
	return 0 if c.x < MIDDLE_COLS.x else 2


func player_team() -> int:
	return BoardModel.TEAM_B


func boss_team() -> int:
	return BoardModel.TEAM_A


# --- Setting up ---------------------------------------------------------------

## --- The ring layout (BossData.layout "ring", the Hollow Bloom's) ---------------
## She holds the middle of the field and the army comes in from a ring all round her.
## No crystal stands on the field: the Central crystal is her Heart Crystal, a count
## kept off the board (with the song clock, of the loops left), the lane crystals are
## never placed, the fight starts "merged", and each Barracks
## section's waves land on its own arc of the ring: Left the upper left, Right the
## upper right, Middle the bottom.
const RING_BOSS_CELL := Vector2i(8, 12)
const RING_CENTRE := Vector2(8.0, 12.5)
## The middle of each section's arc, in degrees (0 = right, 90 = down), and how far
## either side of it its slots spread.
const RING_ARCS := [210.0, 90.0, 330.0]
const RING_SPREAD := 55.0


## In the ring she keeps to the heart of the field: she fights whatever reaches her,
## and every so often drifts to another spot within RING_ROAM tiles of the centre —
## or straight back to it if a move has carried her further out.
const RING_ROAM := 3
const RING_DRIFT_TIME := 0.9
var _wander_left := 20.0


func _ring_spot(from: Vector2i) -> Vector2i:
	## The centre of the field, or the free tile nearest it.
	var home := RING_BOSS_CELL
	if from == home or (sim.board.is_empty(home) and not BoardModel.is_blocked(home)):
		return home
	var best := from
	var best_d := 1 << 30
	for dy in range(-RING_ROAM, RING_ROAM + 1):
		for dx in range(-RING_ROAM, RING_ROAM + 1):
			var c := home + Vector2i(dx, dy)
			if not sim.board.is_empty(c) or BoardModel.is_blocked(c):
				continue
			var d := BoardModel.tile_distance(c, home)
			if d < best_d:
				best = c
				best_d = d
	return best


func _ring_turn(u: UnitInstance) -> void:
	var home := RING_BOSS_CELL
	var strayed := BoardModel.tile_distance(u.cell, home) > RING_ROAM
	if not strayed and _wander_left > 0.0:
		return
	_wander_left = sim.rng.randf_range(18.0, 30.0)
	var spots: Array[Vector2i] = []
	for dy in range(-RING_ROAM, RING_ROAM + 1):
		for dx in range(-RING_ROAM, RING_ROAM + 1):
			var c := home + Vector2i(dx, dy)
			if c == u.cell or BoardModel.tile_distance(c, home) > RING_ROAM:
				continue
			if sim.board.is_empty(c) and not BoardModel.is_blocked(c):
				spots.append(c)
	if spots.is_empty():
		return
	var to: Vector2i = spots[sim.rng.randi_range(0, spots.size() - 1)]
	if strayed:
		# Back towards the centre: the free spot nearest it.
		to = spots[0]
		for c in spots:
			if BoardModel.tile_distance(c, home) < BoardModel.tile_distance(to, home):
				to = c
	var from := u.cell
	if sim.board.move_unit(u, to):
		u.move_from = from
		u.target = null
		sim._emit("move", {uid = u.uid, from = from, to = to, duration = RING_DRIFT_TIME,
			step = 0, leap = true})
		sim._emit("boss_drift", {uid = u.uid, from = from, cell = to})


func is_ring() -> bool:
	return data != null and data.layout == &"ring"


func ring_home(section: int, slot: int) -> Vector2i:
	## Where slot `slot` of Barracks section `section` comes in on the ring.
	var n := maxi(barracks.slot_count() if barracks != null else 12, 1)
	var t := (float(slot) + 0.5) / float(n) - 0.5
	var deg: float = RING_ARCS[clampi(section, 0, 2)] + t * 2.0 * RING_SPREAD
	var r := data.ring_radius if data != null else 8.0
	var p := RING_CENTRE + Vector2(cos(deg_to_rad(deg)), sin(deg_to_rad(deg))) * r
	return Vector2i(clampi(roundi(p.x), 0, WIDTH - 1), clampi(roundi(p.y), 0, HEIGHT - 1))


func place_structures(board: BoardModel, boss_data: BossData) -> void:
	## Puts the boss and the four crystals on a board whose map is make_map(). Call
	## before CombatSim.setup().
	data = boss_data
	crystals.clear()
	for i in 4:
		var cd := UnitData.new()
		cd.id = &"crystal"
		cd.display_name = "%s Crystal" % ZONE_NAMES[i]
		cd.max_hp = data.central_crystal_hp if i == 3 else data.lane_crystal_hp
		cd.attack_damage = 0.0
		cd.can_move = false
		cd.can_attack = false
		cd.mana_per_attack = 0.0
		cd.accent = Color(0.55, 0.85, 0.95) if i < 3 else Color(0.95, 0.85, 0.50)
		var c := UnitInstance.create(cd, player_team())
		c.structure = true
		c.sealed = i == 3
		if is_ring():
			if i == 3:
				# Not a thing on the field: her Heart Crystal is the count of loops the
				# song has left, kept off the board (at her centre, for aiming).
				cd.display_name = "Heart Crystal"
				c.sealed = false
				c.cell = RING_BOSS_CELL
				c.reset_for_battle()
			else:
				# No lane crystals in the ring: never on the field, and never rebuilt.
				c.current_hp = 0.0
		else:
			board.force_place(c, CENTRAL_CELL if i == 3 else CRYSTAL_CELLS[i])
		crystals.append(c)
	var bd := UnitData.new()
	bd.id = data.id
	bd.display_name = data.display_name
	bd.max_hp = data.max_hp
	bd.attack_damage = data.attack_damage
	bd.attack_speed = data.attack_speed
	bd.move_time = data.move_time
	bd.sight_range = 40
	bd.mana_per_attack = 0.0
	bd.accent = data.accent
	bd.note = data.note
	boss = UnitInstance.create(bd, boss_team())
	boss.boss = true
	boss.percent_cap = data.percent_cap
	boss.hold_scale = data.hold_scale
	board.force_place(boss, RING_BOSS_CELL if is_ring() else BOSS_CELL)


func attach(p_sim: CombatSim, p_barracks: Barracks) -> void:
	## Hooks into a sim that has NOT been set up yet. The fight's own rules replace
	## the round clock: no sudden death, and the boss's time limit as the timeout.
	sim = p_sim
	barracks = p_barracks
	sim.boss_fight = self
	sim.sudden_death = 1.0e9
	# No time limit unless the data sets one: the enrage settles a long fight instead.
	sim.timeout = data.time_limit if data.time_limit > 0.0 else NO_TIME_LIMIT


func start() -> void:
	## After CombatSim.setup(): opens the fight, and the first wave goes out at once.
	zone_of_uid.clear()
	queued = [[], [], [], []]
	phase = 0
	merged = false
	move_index = 0
	marked = {}
	waves = 0
	trial_next = data.trial_first
	_loop_left = data.loop_strike_every
	if is_ring():
		merged = true
		crystals[3].sealed = false
	wave_left = data.wave_seconds
	gap_left = _phase().gap if _phase() != null else 999.0
	_apply_phase_mods()
	var ids: Array[int] = []
	for c in crystals:
		ids.append(c.uid)
	sim._emit("boss_start", {uid = boss.uid, name = data.display_name,
		title = data.title, max_hp = boss.stat(StatModifier.Stat.MAX_HP),
		crystals = ids, phase = phase, phase_name = _phase_name(),
		wave_seconds = data.wave_seconds, target_uid = current_target_uid()})
	# The Spire's Raise Host and every other "random unit from your own side"
	# draws from this pool: the player's own loadout.
	if barracks != null:
		sim.board.set_team_pool(player_team(), barracks.types)
	send_wave()


# --- Queries ------------------------------------------------------------------

func _phase() -> BossPhase:
	if data == null or data.phases.is_empty():
		return null
	return data.phases[clampi(phase, 0, data.phases.size() - 1)]


func _phase_name() -> String:
	var p := _phase()
	return "" if p == null else p.display_name


func current_target() -> UnitInstance:
	## The crystal it is going for. Before the seal lifts: the first zone crystal
	## standing in the fixed order — including one that has rebuilt, even after the
	## seal has lifted: while any lane crystal stands the Central Crystal is immune,
	## so she has to go back and break it. Only with all three down is it the centre.
	if merged and lane_crystals_left() == 0:
		return crystals[3]
	for zone in data.crystal_order:
		var c := crystals[zone]
		if c.is_alive():
			return c
	return crystals[3]


func may_hurt_crystal(crystal: UnitInstance, source: UnitInstance) -> bool:
	## A crystal takes damage from one thing only: the boss's own blow on the
	## crystal she is after. Her moves, her minions and anything splashing never do.
	if crystal == crystals[3] and lane_crystals_left() > 0:
		# The Central Crystal is immune while any lane crystal stands — a rebuilt one
		# included. She has to break the lanes again first.
		return false
	if song_clock():
		# The song is the clock: only the loop strikes hurt it.
		return _loop_striking
	return _crystal_accident or source == boss and crystal == current_target()


func current_target_uid() -> int:
	var t := current_target()
	return -1 if t == null else t.uid


func lane_crystals_left() -> int:
	var n := 0
	for i in 3:
		if crystals[i].is_alive():
			n += 1
	return n


func outcome() -> int:
	if not boss.is_alive():
		return player_team()
	if not crystals[3].is_alive():
		return boss_team()
	return UNDECIDED


var _side_cache: Array[UnitInstance] = []
var _side_cache_at := -1.0
var _side_cache_n := -1


func _her_side() -> Array[UnitInstance]:
	## Her summons on the field, gathered once a tick: every unit of the army asks.
	# Re-gathered each tick, and whenever anyone joins the field mid-tick.
	if not is_equal_approx(_side_cache_at, sim.elapsed) or _side_cache_n != sim._units.size():
		_side_cache_at = sim.elapsed
		_side_cache_n = sim._units.size()
		_side_cache.clear()
		for m in sim._units:
			if m.team == boss_team() and m != boss and m.is_alive():
				_side_cache.append(m)
	return _side_cache


func player_target(u: UnitInstance) -> UnitInstance:
	## What one of the player's units fights. The boss, whenever it can: if the boss
	## is in reach it is the target whatever else is closer. A minion is fought only
	## when the boss is out of reach and the minion is IN reach — it is in the way, or
	## at arm's length. Otherwise the unit marches on the boss.
	if not boss.is_alive():
		return null
	if trial_core != null and trial_core.is_alive() and _trial_hands.has(u.uid):
		# Dropped for the trial: straight for the key part.
		return trial_core
	var reach := sim.reach_against(u, boss)
	if BoardModel.in_reach(u.cell, boss.cell, reach) and sim._has_shot(u, boss):
		return boss
	var near: UnitInstance = null
	var near_d := 1 << 30
	for m in _her_side():
		if not m.is_alive() or m.team != boss_team() or m.is_hidden():
			continue
		if m == trial_core and not _trial_hands.has(u.uid):
			continue  # warded: only the units dropped for the trial can hurt it
		if not BoardModel.in_reach(u.cell, m.cell, sim.reach_against(u, m)):
			continue
		var d := BoardModel.tile_distance(u.cell, m.cell)
		if d < near_d or (d == near_d and near != null and m.uid < near.uid):
			near = m
			near_d = d
	return near if near != null else boss


# --- The boss's turn ----------------------------------------------------------

func boss_turn() -> void:
	var u := boss
	if u.is_held():
		return
	if not marked.is_empty():
		# Committed. It stands in the middle of its own mark until the blow lands.
		return
	if pause_left > 0.0:
		# Announcing a new phase: it stands where it is and does nothing at all.
		return
	if u.state != UnitInstance.State.IDLE:
		sim._advance_timer(u)
		return
	if gap_left <= 0.0:
		_mark_next_move()
		return
	if data.bolt_basic:
		# She shoots: her basic attack flies, and takes its time getting there.
		var mark := _bolt_target()
		if mark != null:
			u.target = mark
			if u.can_attack_now():
				_shoot(u, mark)
			return
	var foe := _foe_in_reach()
	if foe != null:
		u.target = foe
		if u.can_attack_now():
			_petal_proc(BossPetal.Kind.GALE, 1.0, foe, 1.5)
			sim._begin_attack(u)
		return
	if is_ring():
		_ring_turn(u)
		return
	var striker := retaliation_target()
	if striker != null:
		# Turned on by whoever is hitting her: she goes after them, not the crystal.
		if u.can_move_now():
			u.target = striker
			sim._begin_move(u)
		return
	var aim := current_target()
	if song_clock():
		# Nothing to gain at the crystal: she hunts the army.
		var prey := _nearest_army()
		if prey != null:
			aim = prey
	if aim == null or not u.can_move_now():
		return
	u.target = aim
	sim._begin_move(u)


## uid -> when that unit of the army last hit her. Anyone who hit her in the last
## RETALIATE_MEMORY seconds and stands within RETALIATE_LEASH tiles, she turns on —
## leaving the crystal until they are dealt with.
var _struck_by: Dictionary = {}
const RETALIATE_MEMORY := 4.0
const RETALIATE_LEASH := 6


func is_retaliating_on(v: UnitInstance) -> bool:
	return (v != null and v.is_alive() and _struck_by.has(v.uid)
		and sim.elapsed - float(_struck_by[v.uid]) <= RETALIATE_MEMORY)


func retaliation_target() -> UnitInstance:
	## The nearest of the army that has hit her lately and is close enough to go after.
	var best: UnitInstance = null
	var best_d := RETALIATE_LEASH + 1
	for uid in _struck_by.keys():
		if sim.elapsed - float(_struck_by[uid]) > RETALIATE_MEMORY:
			_struck_by.erase(uid)
			continue
	for v in sim.board.units_in_box(boss.cell, RETALIATE_LEASH, player_team()):
		if v.structure or v.sealed or not is_retaliating_on(v):
			continue
		var d := BoardModel.box_distance(boss.cell, v.cell)
		if d < best_d or (d == best_d and best != null and v.uid < best.uid):
			best = v
			best_d = d
	return best


func _foe_in_reach() -> UnitInstance:
	## What it swings at when it is not using a move: the crystal it wants if it is
	## standing at it, otherwise the weakest thing in arm's reach — it is cutting a
	## way through, not picking a fight.
	var want := current_target()
	var best: UnitInstance = null
	var striker: UnitInstance = null
	for v in sim.board.units_in_box(boss.cell, 1, player_team()):
		if v.structure or v.sealed or not is_retaliating_on(v):
			continue
		if striker == null or v.current_hp < striker.current_hp or (is_equal_approx(v.current_hp, striker.current_hp) and v.uid < striker.uid):
			striker = v
	if striker != null:
		# Something is hitting her: she hits back before the crystal.
		return striker
	for v in sim.board.units_in_box(boss.cell, 1, player_team()):
		if not v.is_alive() or v.sealed:
			continue
		if v == want and not song_clock():
			return v
		if v.structure:
			continue
		if best == null or v.current_hp < best.current_hp \
				or (is_equal_approx(v.current_hp, best.current_hp) and v.uid < best.uid):
			best = v
	return best


static func is_big(m: BossMove) -> bool:
	return m != null and (m.windup > 0.0 or m.shape == BossMove.Shape.STANCE
		or m.shape == BossMove.Shape.RETREAT)


func _split(p: BossPhase) -> Array:
	## [ordinary moves in cycle order, big moves].
	var normals: Array[BossMove] = []
	var bigs: Array[BossMove] = []
	for m in p.moves:
		if is_big(m):
			if not bigs.has(m):
				bigs.append(m)
		else:
			normals.append(m)
	return [normals, bigs]


func big_chance_of(p: BossPhase) -> float:
	if p == null:
		return 0.0
	if p.big_chance >= 0.0:
		return p.big_chance
	var n := 0
	for m in p.moves:
		if is_big(m):
			n += 1
	return float(n) / maxf(float(p.moves.size()), 1.0)


func next_move() -> BossMove:
	## The next of her ORDINARY moves, which still come round in their listed order.
	var p := _phase()
	if p == null or p.moves.is_empty():
		return null
	var normals: Array = _split(p)[0]
	if normals.is_empty():
		return p.moves[move_index % p.moves.size()]
	return normals[move_index % normals.size()]


func army_within(r: int) -> int:
	var n := 0
	for v in sim.board.units_in_box(boss.cell, r, player_team()):
		if v.is_alive() and not v.structure:
			n += 1
	return n


var _last_big: BossMove = null


func _mark_next_move() -> void:
	var p := _phase()
	# Crowded: whatever was next in her cycle waits, and she answers the crowd with
	# her surround move — a big one, wound up first like every big one.
	if data.surround_move != null and surround_cd <= 0.0 and crowd_around() >= data.surround_count:
		surround_cd = p.surround_cooldown if p != null and p.surround_cooldown > 0.0 else data.surround_cooldown
		_mark(data.surround_move)
		return
	# A big one, at random — the chance grows phase by phase — but only if there is
	# anyone near enough to be worth it. Otherwise the next ordinary move, and only if
	# someone is in reach of it: she does not swing at empty ground; she walks on.
	var bigs: Array = _split(p)[1] if p != null else []
	if not bigs.is_empty() and sim.rng.randf() < big_chance_of(p) and army_within(10) > 0:
		var pick: BossMove = bigs[sim.rng.randi_range(0, bigs.size() - 1)]
		if pick == _last_big and bigs.size() > 1:
			pick = bigs[(bigs.find(pick) + 1) % bigs.size()]
		_last_big = pick
		if pick.shape == BossMove.Shape.STANCE:
			_begin_stance(pick)
		else:
			_mark(pick)
		return
	var mv := next_move()
	if mv == null:
		gap_left = 999.0
		return
	if army_within(6) == 0:
		gap_left = 0.5
		return
	var n_normals: int = maxi((_split(p)[0] as Array).size(), 1)
	move_index = (move_index + 1) % n_normals
	if mv.shape == BossMove.Shape.STANCE:
		_begin_stance(mv)
		return
	_mark(mv)


# --- The charge-up stance -----------------------------------------------------

var _stance_mods: Array[StatModifier] = []
var _stagger_mods: Array[StatModifier] = []
var _boost_mods: Array[StatModifier] = []
var stagger_left := 0.0
var boost_left := 0.0


func in_stance() -> bool:
	return bool(marked.get("stance", false))


func _begin_stance(mv: BossMove) -> void:
	## It plants itself and gathers power: less damage taken, and a meter the player
	## can see filling. The meter is the damage it has taken since it began.
	_stance_mods = [StatModifier.make(StatModifier.Stat.DAMAGE_TAKEN,
		StatModifier.Mode.PERCENT, -clampf(mv.stance_resist, 0.0, 0.95))]
	for m in _stance_mods:
		boss.add_battle_modifier(m)
	marked = {move = mv, stance = true, left = maxf(mv.telegraph, CombatSim.TICK),
		hp = boss.current_hp, taken = 0.0, cells = [] as Array[Vector2i]}
	boss.target = null
	sim._emit("boss_stance", {uid = boss.uid, name = mv.display_name, cell = boss.cell,
		seconds = mv.telegraph, threshold = mv.break_threshold, phase = phase})


func _tick_stance() -> void:
	var mv: BossMove = marked.move
	var lost := maxf(float(marked.hp) - boss.current_hp, 0.0)
	marked.taken = float(marked.taken) + lost
	marked.hp = boss.current_hp
	marked.left = float(marked.left) - CombatSim.TICK
	if lost > 0.0:
		sim._emit("boss_stance_meter", {uid = boss.uid, taken = marked.taken,
			threshold = mv.break_threshold})
	if float(marked.taken) >= mv.break_threshold:
		_break_stance(mv)
	elif float(marked.left) <= 0.0:
		_complete_stance(mv)


func _end_stance() -> void:
	for m in _stance_mods:
		boss.battle_modifiers.erase(m)
	_stance_mods.clear()
	marked = {}


func _break_stance(mv: BossMove) -> void:
	## Broken: staggered, open to everything, and its cycle carries on afterwards.
	_end_stance()
	boss.stun_left = maxf(boss.stun_left, mv.stagger_seconds)
	boss.state = UnitInstance.State.IDLE
	_stagger_mods = [StatModifier.make(StatModifier.Stat.DAMAGE_TAKEN,
		StatModifier.Mode.PERCENT, mv.stagger_amp)]
	for m in _stagger_mods:
		boss.add_battle_modifier(m)
	stagger_left = mv.stagger_seconds
	var p := _phase()
	gap_left = maxf(p.gap if p != null else 3.0, mv.stagger_seconds)
	sim._emit("boss_stance_broken", {uid = boss.uid, cell = boss.cell,
		seconds = mv.stagger_seconds})
	sim._emit("stun", {uid = boss.uid, cell = boss.cell, seconds = mv.stagger_seconds})


## Her posture: damage the army deals her builds it; at `posture_damage` she reels —
## stunned, unable to do anything, and taking `posture_amp` more — for
## `posture_seconds`. Then it starts again from nothing after `posture_cooldown`.
var posture := 0.0
var posture_cd := 0.0
var staggers := 0


# --- Petals ---------------------------------------------------------------------
#
# A boss with petals (the Hollow Bloom) grows passive powers as the fight goes on.
# Each blooms at a share of her health (or at a time in her music) and brings a bud
# onto the field; destroy the bud and the petal withers — its power is gone, and she
# reels.

## index -> state: "dormant", "bloomed", "withered".
var petal_state: Dictionary = {}
## uid of a bud -> the index of its petal.
var _buds: Dictionary = {}
## uid of a bud -> the bud itself (it is still pending when it first appears).
var _bud_units: Dictionary = {}
## index -> modifiers a petal put on her.
var _petal_mods: Dictionary = {}
var _pollen_left := 0.0


func petal_count() -> int:
	return data.petals.size() if data != null else 0


func petals_bloomed() -> int:
	var n := 0
	for i in petal_state:
		if petal_state[i] == "bloomed":
			n += 1
	return n


func petal_active(kind: int) -> bool:
	return _petal_of(kind) != null


func _petal_of(kind: int) -> BossPetal:
	for i in petal_state:
		if petal_state[i] == "bloomed" and data.petals[i].kind == kind:
			return data.petals[i]
	return null


func _tick_petals() -> void:
	if data == null or data.petals.is_empty() or boss == null or not boss.is_alive():
		return
	var frac := boss.current_hp / maxf(boss.stat(StatModifier.Stat.MAX_HP), 1.0)
	if data.petal_random_order:
		# The timings say how many she has grown by now; which ones is down to chance.
		var due := 0
		for p in data.petals:
			if frac <= p.bloom_at_hp or (p.bloom_time >= 0.0 and sim.elapsed >= p.bloom_time):
				due += 1
		while petal_state.size() < due and _bloom_random():
			pass
	for i in (range(0) if data.petal_random_order else range(data.petals.size())):
		var p: BossPetal = data.petals[i]
		var st: String = petal_state.get(i, "dormant")
		if st == "dormant":
			var by_time := p.bloom_time >= 0.0 and sim.elapsed >= p.bloom_time
			if frac <= p.bloom_at_hp or by_time:
				_bloom(i)
	# A bud that has fallen withers its petal.
	for uid in _buds.keys():
		var bud: UnitInstance = _bud_units.get(uid, null)
		if bud == null or not bud.is_alive():
			var idx: int = _buds[uid]
			_bud_units.erase(uid)
			_buds.erase(uid)
			_wither(idx)
	# The powers that act on their own.
	var root := _petal_of(BossPetal.Kind.ROOT)
	if root != null and boss.state != UnitInstance.State.MOVING:
		var mended := heal_boss(boss.stat(StatModifier.Stat.MAX_HP) * root.power * CombatSim.TICK)
		if mended > 0.0:
			_petal_proc(BossPetal.Kind.ROOT, mended, null, 1.0)
	var pollen := _petal_of(BossPetal.Kind.POLLEN)
	if pollen != null and data.swarm_kind != null:
		_pollen_left -= CombatSim.TICK
		if _pollen_left <= 0.0:
			_pollen_left = maxf(pollen.period, 1.0)
			var cells: Array[Vector2i] = []
			for k in maxi(int(pollen.power), 1):
				if minions_alive() + cells.size() >= summon_ceiling():
					break
				var c := _nearest_free(boss.cell + Vector2i(sim.rng.randi_range(-3, 3), 3), Vector2i(-1, -1))
				if c == Vector2i(-1, -1) or cells.has(c):
					continue
				cells.append(c)
				_summon_marks.append({cell = c, left = data.summon_warning, power = 1.0,
					kind = data.swarm_kind})
			if not cells.is_empty():
				sim._emit("boss_summon", {uid = boss.uid, cells = cells, seconds = data.summon_warning,
					cell = boss.cell, swarm = true})
				_petal_proc(BossPetal.Kind.POLLEN, cells.size())


func _regrow_petals() -> void:
	## The hardest difficulty: every withered petal grows back, bud and all.
	var lost: Array[int] = []
	for i in petal_state:
		if petal_state[i] == "withered":
			lost.append(i)
	for i in lost:
		petal_state.erase(i)
		_bloom(i)
	if not lost.is_empty():
		sim._emit("petal_regrow", {uid = boss.uid, cell = boss.cell, count = lost.size()})


func slow_seconds() -> float:
	return AURA_SLOW_SECONDS * (1.6 if data.petal_enhanced else 1.0)


func _bloom_random() -> bool:
	## A dormant petal, chosen at random, blooms. False when none is left.
	var left: Array[int] = []
	for i in data.petals.size():
		if not petal_state.has(i):
			left.append(i)
	if left.is_empty():
		return false
	_bloom(left[sim.rng.randi_range(0, left.size() - 1)])
	return true


func _bloom(i: int) -> void:
	var p: BossPetal = data.petals[i]
	petal_state[i] = "bloomed"
	if p.kind == BossPetal.Kind.GALE:
		var m := StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, p.power)
		boss.add_battle_modifier(m)
		_petal_mods[i] = [m]
	if p.kind == BossPetal.Kind.POLLEN:
		_pollen_left = 2.0
	var bud_cell := Vector2i(-1, -1)
	if p.bud != null:
		bud_cell = _bud_cell(i)
		if bud_cell != Vector2i(-1, -1):
			var bud := _spawn_minion(bud_cell, 1.0, p.bud)
			if bud != null:
				_buds[bud.uid] = i
				_bud_units[bud.uid] = bud
	sim._emit("petal_bloom", {uid = boss.uid, index = i, name = p.display_name, kind = p.kind,
		note = p.note, color = p.color, cell = bud_cell, count = petals_bloomed()})


func _wither(i: int) -> void:
	if petal_state.get(i, "") != "bloomed":
		return
	var p: BossPetal = data.petals[i]
	petal_state[i] = "withered"
	for m in _petal_mods.get(i, []):
		boss.battle_modifiers.erase(m)
	_petal_mods.erase(i)
	# She reels at her next free moment: the bud's loss fills her posture.
	if data.posture_damage > 0.0 and posture_cd <= 0.0:
		posture = maxf(posture, data.posture_damage)
	sim._emit("petal_wither", {uid = boss.uid, index = i, name = p.display_name,
		cell = boss.cell, count = petals_bloomed()})


func _bud_cell(petal := -1) -> Vector2i:
	## A free tile of the field at the right distance from her, at random. On her flower
	## field, a bud grows in its own petal: the aqua one's in the aqua petal, and so on.
	if petal >= 0 and data.arena == &"garden":
		var own: Array[Vector2i] = []
		for y in HEIGHT:
			for x in WIDTH:
				var pc := Vector2i(x, y)
				if flower_petal_of(pc) == petal and sim.board.is_empty(pc) and not BoardModel.is_blocked(pc) \
						and BoardModel.box_distance(pc, boss.cell) >= 3:
					own.append(pc)
		if not own.is_empty():
			return own[sim.rng.randi_range(0, own.size() - 1)]
	var options: Array[Vector2i] = []
	for y in range(HUB_ROWS, HEIGHT):
		for x in WIDTH:
			var c := Vector2i(x, y)
			var d := BoardModel.box_distance(c, boss.cell)
			if d < data.bud_min_range or d > data.bud_max_range:
				continue
			if not sim.board.is_empty(c) or BoardModel.is_blocked(c):
				continue
			options.append(c)
	if options.is_empty():
		return _nearest_free(boss.cell + Vector2i(0, data.bud_min_range), Vector2i(-1, -1))
	return options[sim.rng.randi_range(0, options.size() - 1)]


# --- Her projectiles -------------------------------------------------------------

## Aimed shots: each lands on its target when its flight is over (if it still stands).
var _bolts: Array = []
## Travelling shots along lines: each tile is struck when the shot reaches it, on
## whoever stands there then — step off the line in time and it misses.
var _volley_hits: Array = []
## A second wave waiting its turn (the Multishot petal doubles every projectile).
var _later_volleys: Array = []
var _nova_left := 0.0
var _sniper_left := 0.0
var _aura_left := 0.0
## uid -> {unit, mods, left}: the army slowed by her aura.
var _chills: Dictionary = {}
const SPLASH_RADIUS := 1
const AURA_RADIUS := 2
const AURA_SLOW_SECONDS := 1.5
const NOVA_REACH := 12.0
const NOVA_SPEED := 6.0
const SNIPER_SPEED := 14.0
const DOUBLE_GAP := 0.3


## Her petals grow with her enrage (her rage — the same thing): every surge makes each petal's power
## this much stronger (and the Nova fires more shots, the aura reaches further).
const RAGE_PETAL_SCALE := 0.25
## The Twin petal's extra chance for any blow of hers to crit, before rage.
const TWIN_CRIT := 0.15


func rage_mult() -> float:
	return (1.0 + RAGE_PETAL_SCALE * float(enrage_stacks)) * data.petal_power_mult


func aura_radius() -> int:
	if data.petal_enhanced:
		return mini(AURA_RADIUS + 1 + enrage_stacks / 2, 5)
	return mini(AURA_RADIUS + enrage_stacks / 2, 4)


func boss_crit_bonus(source: UnitInstance) -> float:
	## Extra crit chance on her blows (the Twin petal), or 0.
	if source == null or source != boss or petal_index(BossPetal.Kind.MULTISHOT) < 0:
		return 0.0
	return minf(TWIN_CRIT * rage_mult(), 0.6)


func shot_count() -> int:
	if petal_index(BossPetal.Kind.MULTISHOT) < 0:
		return 1
	return 3 if data.petal_enhanced else 2


func nova_rays() -> int:
	## How many shots her Nova petal fires all round.
	var pi := petal_index(BossPetal.Kind.NOVA)
	if pi < 0:
		return 0
	var rays := maxi(int(data.petals[pi].power), 4) + 2 * enrage_stacks
	return roundi(rays * 1.5) if data.petal_enhanced else rays


func splash_radius() -> int:
	if petal_index(BossPetal.Kind.SPLASH) < 0:
		return 0
	return SPLASH_RADIUS + (1 if data.petal_enhanced else 0)


func fire_bolt(target: UnitInstance, dmg: float, speed: float, splash := 0, kind := -1) -> void:
	## One aimed shot at `target`, landing after its flight.
	var flight := maxf(Vector2(target.cell - boss.cell).length() / maxf(speed, 0.1), 0.05)
	_bolts.append({target = target, left = flight, dmg = dmg, splash = splash})
	var col := data.accent
	if kind >= 0 and petal_index(kind) >= 0:
		col = data.petals[petal_index(kind)].color
	sim._emit("boss_bolt", {uid = boss.uid, from = boss.cell, to = target.cell,
		target_uid = target.uid, flight = flight, color = col})


func fire_volley(cells: Array[Vector2i], speed: float, dmg: float, mv: BossMove = null,
		color := Color(0, 0, 0, 0), wave := 0) -> void:
	## Shots flying out from her along `cells`: each tile struck as they reach it. With
	## the Multishot petal a second wave follows a moment later.
	var hit := {}
	for c in cells:
		_volley_hits.append({cell = c, left = Vector2(c - boss.cell).length() / maxf(speed, 0.1),
			dmg = dmg, mv = mv, hit = hit})
	sim._emit("boss_volley", {uid = boss.uid, from = boss.cell, cells = cells, speed = speed,
		color = color if color.a > 0.0 else data.accent})
	if wave == 0 and shot_count() > 1:
		for k in range(1, shot_count()):
			_later_volleys.append({left = DOUBLE_GAP * k, cells = cells, speed = speed, dmg = dmg, mv = mv,
				color = color})
		_petal_proc(BossPetal.Kind.MULTISHOT, 1.0)


func _bolt_target() -> UnitInstance:
	## Her basic shot's mark: whoever has hit her lately, else the nearest of the army
	## within `bolt_range`.
	var best: UnitInstance = null
	var best_d := 1 << 30
	for v in sim.board.units_in_box(boss.cell, data.bolt_range, player_team()):
		if v.structure or v.sealed or not v.is_alive() or v.is_hidden():
			continue
		var d := BoardModel.tile_distance(boss.cell, v.cell) - (100 if is_retaliating_on(v) else 0)
		if d < best_d or (d == best_d and best != null and v.uid < best.uid):
			best = v
			best_d = d
	return best


func _shoot(u: UnitInstance, mark: UnitInstance) -> void:
	## Her basic attack: a shot (two with the Multishot petal) at `mark`, bursting on
	## landing with the Splash petal.
	sim._enter(u, UnitInstance.State.ATTACKING, sim.attack_interval(u))
	var dmg := u.stat(StatModifier.Stat.ATTACK_DAMAGE)
	var splash := splash_radius()
	fire_bolt(mark, dmg, data.bolt_speed, splash)
	var used: Array[UnitInstance] = [mark]
	for k in shot_count() - 1:
		var other := mark
		for v in sim.board.units_in_box(boss.cell, data.bolt_range, player_team()):
			if not used.has(v) and not v.structure and not v.sealed and v.is_alive() and not v.is_hidden():
				other = v
				break
		used.append(other)
		fire_bolt(other, dmg, data.bolt_speed, splash, BossPetal.Kind.MULTISHOT)
		_petal_proc(BossPetal.Kind.MULTISHOT, 1.0, other, 1.5)


func _tick_projectiles() -> void:
	var i := _bolts.size() - 1
	while i >= 0:
		var b: Dictionary = _bolts[i]
		b.left = float(b.left) - CombatSim.TICK
		if float(b.left) <= 0.0:
			_bolts.remove_at(i)
			var t: UnitInstance = b.target
			if t != null and t.is_alive() and boss.is_alive():
				sim._damage(t, float(b.dmg), boss)
				if int(b.splash) > 0:
					var n := 0
					var share := minf(float(data.petals[maxi(petal_index(BossPetal.Kind.SPLASH), 0)].power) * rage_mult(), 1.5)
					for o in sim.board.units_in_box(t.cell, int(b.splash), player_team()):
						if o != t and o.is_alive() and not o.structure and not o.sealed:
							sim._damage(o, float(b.dmg) * share, boss, true)
							n += 1
					sim._emit("boss_splash", {uid = boss.uid, cell = t.cell, radius = int(b.splash)})
					_petal_proc(BossPetal.Kind.SPLASH, float(n), t, 0.8)
		i -= 1
	i = _volley_hits.size() - 1
	while i >= 0:
		var h: Dictionary = _volley_hits[i]
		h.left = float(h.left) - CombatSim.TICK
		if float(h.left) <= 0.0:
			_volley_hits.remove_at(i)
			var v := sim.board.unit_at(h.cell)
			if v != null and v.team == player_team() and v.is_alive() and not v.structure \
					and not v.sealed and not h.hit.has(v.uid) and boss.is_alive():
				h.hit[v.uid] = true
				var mv: BossMove = h.mv
				sim._damage(v, move_hit(mv, v) if mv != null else float(h.dmg), boss, true)
		i -= 1
	i = _later_volleys.size() - 1
	while i >= 0:
		var w: Dictionary = _later_volleys[i]
		w.left = float(w.left) - CombatSim.TICK
		if float(w.left) <= 0.0:
			_later_volleys.remove_at(i)
			fire_volley(w.cells, float(w.speed), float(w.dmg), w.mv, w.color, 1)
		i -= 1


func _tick_bloom_petals() -> void:
	## The powers of her petals that act on their own clock.
	if not boss.is_alive():
		return
	var atk := boss.stat(StatModifier.Stat.ATTACK_DAMAGE)
	var pi := petal_index(BossPetal.Kind.NOVA)
	if pi >= 0:
		_nova_left -= CombatSim.TICK
		if _nova_left <= 0.0:
			var p: BossPetal = data.petals[pi]
			_nova_left = maxf(p.period, 1.0)
			var rays := nova_rays()
			var cells: Array[Vector2i] = []
			var seen := {}
			var turn := sim.rng.randf() * TAU
			for r in rays:
				var a := turn + TAU * float(r) / float(rays)
				var dir := Vector2(cos(a), sin(a))
				var s := 1.0
				while s <= NOVA_REACH:
					var c := boss.cell + Vector2i(roundi(dir.x * s), roundi(dir.y * s))
					s += 0.5
					if not sim.board.in_bounds(c):
						break
					if c != boss.cell and not seen.has(c):
						seen[c] = true
						cells.append(c)
			fire_volley(cells, NOVA_SPEED, atk * 0.8 * rage_mult(), null, p.color)
			_petal_proc(BossPetal.Kind.NOVA, float(rays))
	pi = petal_index(BossPetal.Kind.MEND)
	if pi >= 0:
		var got := heal_boss(boss.stat(StatModifier.Stat.MAX_HP) * data.petals[pi].power * rage_mult() * CombatSim.TICK)
		if got > 0.0:
			_petal_proc(BossPetal.Kind.MEND, got, null, 1.0)
	pi = petal_index(BossPetal.Kind.SNIPER)
	if pi >= 0:
		_sniper_left -= CombatSim.TICK
		if _sniper_left <= 0.0:
			var p: BossPetal = data.petals[pi]
			_sniper_left = maxf(p.period / rage_mult(), 0.3)
			var far: Array[UnitInstance] = []
			for v in sim._units:
				if v.is_alive() and v.team == player_team() and not v.structure and not v.sealed \
						and not v.is_hidden() and BoardModel.tile_distance(boss.cell, v.cell) > data.bolt_range:
					far.append(v)
			for k in mini(shot_count() + (1 if data.petal_enhanced else 0), far.size()):
				var t: UnitInstance = far[sim.rng.randi_range(0, far.size() - 1)]
				fire_bolt(t, atk * p.power * rage_mult(), SNIPER_SPEED, 0, BossPetal.Kind.SNIPER)
				_petal_proc(BossPetal.Kind.SNIPER, 1.0, t)
	pi = petal_index(BossPetal.Kind.AURA)
	if pi >= 0:
		_aura_left -= CombatSim.TICK
		if _aura_left <= 0.0:
			_aura_left = 1.0
			var n := 0
			for v in sim.board.units_in_box(boss.cell, aura_radius(), player_team()):
				if not v.is_alive() or v.structure or v.sealed:
					continue
				sim._damage(v, atk * data.petals[pi].power * rage_mult(), boss, true)
				_chill(v)
				n += 1
			sim._emit("boss_aura", {uid = boss.uid, cell = boss.cell, radius = aura_radius(),
				color = data.petals[pi].color})
			if n > 0:
				_petal_proc(BossPetal.Kind.AURA, float(n), null, 0.0)
	# The slowed recover.
	for uid in _chills.keys():
		var ch: Dictionary = _chills[uid]
		ch.left = float(ch.left) - CombatSim.TICK
		if float(ch.left) <= 0.0 or not (ch.unit as UnitInstance).is_alive():
			for m in ch.mods:
				(ch.unit as UnitInstance).battle_modifiers.erase(m)
			_chills.erase(uid)


func _chill(v: UnitInstance) -> void:
	## Her aura's slow: slower to move and to attack, for a moment after leaving it.
	if _chills.has(v.uid):
		_chills[v.uid].left = slow_seconds()
		return
	var mods := [StatModifier.make(StatModifier.Stat.MOVE_TIME, StatModifier.Mode.PERCENT, 0.5),
		StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, -0.35)]
	for m in mods:
		v.add_battle_modifier(m)
	_chills[v.uid] = {unit = v, mods = mods, left = slow_seconds()}


func is_chilled(v: UnitInstance) -> bool:
	return _chills.has(v.uid)


# --- Her petals at work, made visible ------------------------------------------

## What each bloomed petal has done so far, for the HUD: kind -> running total
## (damage sent back, health mended, tiles set burning, summons sprouted, blows sped).
var petal_totals: Dictionary = {}
var _petal_pending: Dictionary = {}
var _petal_shown: Dictionary = {}


func petal_index(kind: int) -> int:
	## The bloomed petal of this kind, or -1.
	for i in petal_state:
		if petal_state[i] == "bloomed" and data.petals[i].kind == kind:
			return i
	return -1


func _petal_proc(kind: int, amount: float, target: UnitInstance = null, gap := 0.0) -> void:
	## A petal just did something: counted for the HUD, and shown on the field (at
	## most once every `gap` seconds, with everything since added together).
	var i := petal_index(kind)
	if i < 0:
		return
	petal_totals[kind] = float(petal_totals.get(kind, 0.0)) + amount
	_petal_pending[kind] = float(_petal_pending.get(kind, 0.0)) + amount
	if sim.elapsed - float(_petal_shown.get(kind, -99.0)) < gap:
		return
	_petal_shown[kind] = sim.elapsed
	var p: BossPetal = data.petals[i]
	sim._emit("petal_proc", {uid = boss.uid, index = i, petal_kind = kind, name = p.display_name,
		color = p.color, amount = _petal_pending[kind], cell = boss.cell,
		target_uid = target.uid if target != null else -1,
		target_cell = target.cell if target != null else boss.cell})
	_petal_pending[kind] = 0.0


func _reflect_petals(source: UnitInstance, amount: float) -> void:
	## The thorn petal hurts melee strikers back; the mirror petal, shooters.
	var p := _petal_of(BossPetal.Kind.MIRROR if source.is_ranged() else BossPetal.Kind.THORN)
	if p == null or p.power <= 0.0:
		return
	sim._damage(source, amount * p.power, boss, true, false, false)
	_petal_proc(p.kind, amount * p.power, source, 0.3)


func on_the_beat(windup: float, telegraph: float) -> float:
	## A wound-up move's charge, stretched so its blow lands exactly on a beat of her
	## music. Unchanged for a boss without a tempo.
	if data == null or data.music_bpm <= 0.0:
		return windup
	var beat := 60.0 / data.music_bpm
	var land := sim.elapsed + windup + telegraph
	var k := ceilf((land - data.music_offset) / beat - 0.0001)
	var on := data.music_offset + k * beat
	return windup + maxf(on - land, 0.0)


func _check_posture() -> void:
	if posture_cd > 0.0:
		posture_cd = maxf(posture_cd - CombatSim.TICK, 0.0)
		return
	if data.posture_damage <= 0.0 or posture < data.posture_damage or not boss.is_alive():
		return
	# Never in the middle of something she has committed to: the next free moment.
	if not marked.is_empty() or in_stance() or pause_left > 0.0 or boss.sealed or stagger_left > 0.0:
		return
	stagger(data.posture_seconds, data.posture_amp)


func stagger(seconds: float, amp: float) -> void:
	## She reels: stunned for `seconds`, taking `amp` more damage the whole time.
	posture = 0.0
	posture_cd = seconds + data.posture_cooldown
	staggers += 1
	boss.stun_left = maxf(boss.stun_left, seconds)
	boss.state = UnitInstance.State.IDLE
	boss.state_timer = 0.0
	boss.target = null
	_stagger_mods = [StatModifier.make(StatModifier.Stat.DAMAGE_TAKEN,
		StatModifier.Mode.PERCENT, amp)]
	for m in _stagger_mods:
		boss.add_battle_modifier(m)
	stagger_left = seconds
	var p := _phase()
	gap_left = maxf(gap_left, maxf(p.gap if p != null else 3.0, seconds))
	sim._emit("boss_staggered", {uid = boss.uid, cell = boss.cell, seconds = seconds, amp = amp})
	sim._emit("stun", {uid = boss.uid, cell = boss.cell, seconds = seconds})


func _complete_stance(mv: BossMove) -> void:
	## Not broken: it comes out of the stance stronger and opens with its finisher.
	_end_stance()
	for m in _boost_mods:
		boss.battle_modifiers.erase(m)
	_boost_mods = [
		StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, mv.boost_attack),
		StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, mv.boost_speed),
	]
	for m in _boost_mods:
		boss.add_battle_modifier(m)
	boost_left = mv.boost_seconds
	sim._emit("boss_empowered", {uid = boss.uid, cell = boss.cell,
		seconds = mv.boost_seconds})
	if mv.finisher != null:
		_mark(mv.finisher)


# --- The retreat ---------------------------------------------------------------

## Her lasting gains from every retreat that ran its course, and how many that was.
var _retreat_mods: Array[StatModifier] = []
var _retreat_vuln: Array[StatModifier] = []
var retreats_completed := 0
## Where she can be sent to heal: the back of the field, in the hub.
const RETREAT_ROWS := 3


func retreat_cell() -> Vector2i:
	## The middle of the back of the field: the centre of the top row, or the free tile
	## nearest it — where she can be seen healing, behind her summons.
	if is_ring():
		# In the ring she has no back of the field: she heals where she belongs, at
		# the heart of it.
		return _ring_spot(boss.cell)
	var want := Vector2i(WIDTH / 2, 0)
	if want == boss.cell or (sim.board.is_empty(want) and not BoardModel.is_blocked(want)):
		return want
	var best := boss.cell
	var best_d := 1 << 30
	for y in RETREAT_ROWS:
		for x in WIDTH:
			var c := Vector2i(x, y)
			if not sim.board.is_empty(c) or BoardModel.is_blocked(c):
				continue
			var d := BoardModel.tile_distance(c, want)
			if d < best_d:
				best = c
				best_d = d
	return best


func _begin_retreat(mv: BossMove, gate := false) -> void:
	## She vanishes to the back of the field, calls her summons round her and heals —
	## open to everything while she does.
	var from := boss.cell
	var to := retreat_cell()
	if to != from and sim.board.move_unit(boss, to):
		boss.move_from = from
		sim._emit("move", {uid = boss.uid, from = from, to = to, duration = LEAP_TIME,
			leap = true})
	boss.target = null
	boss.state = UnitInstance.State.IDLE
	_retreat_vuln = [StatModifier.make(StatModifier.Stat.DAMAGE_TAKEN,
		StatModifier.Mode.PERCENT, maxf(mv.retreat_vulnerability, 0.0))]
	for m in _retreat_vuln:
		boss.add_battle_modifier(m)
	marked = {move = mv, retreat = true, left = maxf(mv.retreat_seconds, CombatSim.TICK),
		cells = [] as Array[Vector2i], gate = gate}
	sim._emit("boss_retreat", {uid = boss.uid, from = from, cell = boss.cell,
		name = mv.display_name, seconds = mv.retreat_seconds,
		vulnerability = mv.retreat_vulnerability, phase = phase, gate = gate})
	_summon_kinds(mv.retreat_summons)


func _summon_kinds(kinds: Array[BossMinion]) -> void:
	## A retreat's summons: every one in the list, in circles round her, not held to
	## the ordinary cap — this is her calling everything she has. Each steps out a
	## summon_warning later, like any other.
	var p := _phase()
	var power := p.minion_power if p != null else 1.0
	var cells: Array[Vector2i] = []
	var ring := [Vector2i(-2, 1), Vector2i(2, 1), Vector2i(-1, 2), Vector2i(1, 2), Vector2i(0, 2),
		Vector2i(-3, 2), Vector2i(3, 2), Vector2i(-2, 3), Vector2i(2, 3), Vector2i(0, 3)]
	for i in kinds.size():
		if minions_alive() + cells.size() >= mini(data.minion_cap + kinds.size(), summon_ceiling()):
			break
		var want: Vector2i = boss.cell + ring[i % ring.size()]
		var c := _nearest_free(want, boss.cell)
		if c == boss.cell or cells.has(c):
			continue
		cells.append(c)
		_summon_marks.append({cell = c, left = data.summon_warning, power = power,
			kind = kinds[i]})
	if not cells.is_empty():
		sim._emit("boss_summon", {uid = boss.uid, cells = cells, seconds = data.summon_warning,
			cell = boss.cell, retreat = true})


func _tick_retreat() -> void:
	marked.left = float(marked.left) - CombatSim.TICK
	if float(marked.left) <= 0.0:
		_end_retreat(true)


func _end_retreat(completed: bool) -> void:
	var mv: BossMove = marked.move
	if bool(marked.get("gate", false)):
		# Her recovery is over: she can be hurt again.
		boss.sealed = false
	for m in _retreat_vuln:
		boss.battle_modifiers.erase(m)
	_retreat_vuln.clear()
	marked = {}
	var p := _phase()
	gap_left = p.gap if p != null else 3.0
	if completed and boss.is_alive():
		# Back, and stronger for good: every retreat that runs its course stacks.
		retreats_completed += 1
		var gains := [
			StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT,
				mv.retreat_attack),
			StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT,
				mv.retreat_speed),
		]
		for m: StatModifier in gains:
			boss.add_battle_modifier(m)
			_retreat_mods.append(m)
	sim._emit("boss_retreat_end", {uid = boss.uid, cell = boss.cell, completed = completed,
		stacks = retreats_completed, attack = mv.retreat_attack * retreats_completed,
		speed = mv.retreat_speed * retreats_completed, gate = mv == data.gate_move})


func _tick_boosts() -> void:
	if stagger_left > 0.0:
		stagger_left -= CombatSim.TICK
		if stagger_left <= 0.0:
			for m in _stagger_mods:
				boss.battle_modifiers.erase(m)
			_stagger_mods.clear()
	if boost_left > 0.0:
		boost_left -= CombatSim.TICK
		if boost_left <= 0.0:
			for m in _boost_mods:
				boss.battle_modifiers.erase(m)
			_boost_mods.clear()
			sim._emit("boss_boost_end", {uid = boss.uid, cell = boss.cell})


func _mark(mv: BossMove, step := 0, wound := false) -> void:
	## Marks a move — or, for a chained one (Onrush's legs, the stripes' two beats),
	## its `step`-th part. The next part is marked when this one lands.
	##
	## A big move with a `windup` charges first: for that long she glows and its
	## name is up, and only then do the tiles get marked. Three beats in all —
	## charge, mark, blow.
	if step == 0 and not wound and mv.windup > 0.0:
		var wind := on_the_beat(mv.windup, mv.telegraph)
		marked = {move = mv, windup = true, left = wind, cells = [] as Array[Vector2i]}
		boss.target = null
		sim._emit("boss_windup", {uid = boss.uid, move = mv.id, name = mv.display_name,
			seconds = wind, cell = boss.cell, phase = phase})
		return
	if mv.shape == BossMove.Shape.RETREAT:
		if bar_of(boss.current_hp).x <= 0.0:
			# Her bar is already empty: the next one is about to begin, and a retreat
			# now would be cut short before it started.
			marked = {}
			var p := _phase()
			gap_left = p.gap if p != null else 3.0
			return
		_begin_retreat(mv)
		return
	var aim := _aim_for(mv)
	if mv.shape == BossMove.Shape.ARC and step > 0:
		# A sweep keeps the aim it started with, so each beat is the next slice round.
		aim = _sweep_aim
	_sweep_aim = aim
	var cells := move_cells(mv, boss.cell, aim, step)
	marked = {move = mv, cells = cells, left = maxf(mv.telegraph, CombatSim.TICK),
		aim = aim, step = step, doom = execute_tier(mv)}
	boss.target = null
	sim._emit("boss_telegraph", {uid = boss.uid, move = mv.id, name = mv.display_name,
		cells = cells, seconds = mv.telegraph, cell = boss.cell, phase = phase,
		executes = int(marked.doom), max_hp_percent = mv.max_hp_percent})


func _aim_for(mv: BossMove) -> Vector2i:
	## Where a move points. A dash heads straight for the crystal it is after; a leap
	## finds its own crowd; everything else points at the nearest of the army if
	## any is close, and at the crystal it is walking to if not.
	if mv.shape == BossMove.Shape.DASH:
		# At the crystal it is going for: a charge across the open field that carries
		# it most of the way there, through anything standing on the line.
		var t := current_target()
		return t.cell if t != null else boss.cell + Vector2i(0, 1)
	if mv.shape == BossMove.Shape.LEAP or mv.shape == BossMove.Shape.HUNT:
		return _thickest(mv)
	if mv.shape == BossMove.Shape.ONRUSH:
		# A hunting Onrush aims each leg at the army; a plain one ignores the aim.
		return _thickest_anywhere() if mv.seeks_army else NO_AIM
	if mv.shape == BossMove.Shape.BLAZE:
		var thick := _thickest_anywhere()
		return thick if thick != NO_AIM else current_target().cell
	var best: UnitInstance = null
	var best_d := AIM_RADIUS + 1
	for v in sim.board.units_in_box(boss.cell, AIM_RADIUS, player_team()):
		if not v.is_alive() or v.structure:
			continue
		var d := BoardModel.box_distance(boss.cell, v.cell)
		if d < best_d or (d == best_d and best != null and v.uid < best.uid):
			best = v
			best_d = d
	if best != null:
		return best.cell
	var t := current_target()
	return t.cell if t != null else boss.cell + Vector2i(0, 1)


func _crystal_after(c: UnitInstance) -> UnitInstance:
	## The crystal it will go for after this one, or this one if it is the last.
	var order: Array = []
	for lane in data.crystal_order:
		order.append(crystals[lane])
	order.append(crystals[3])
	var at := order.find(c)
	for i in range(at + 1, order.size()):
		if (order[i] as UnitInstance).is_alive():
			return order[i]
	return c


func _thickest(mv: BossMove) -> Vector2i:
	## The tile within the leap's reach with the most of the army in the box around
	## it. Ties go to the nearer, then to the lower uid of the unit it centres on.
	var best := current_target().cell
	var best_n := 0
	var best_d := 1 << 30
	var best_uid := 1 << 30
	for v in sim.board.units_in_box(boss.cell, mv.reach, player_team()):
		if not v.is_alive() or v.structure:
			continue
		var n := 0
		for w in sim.board.units_in_box(v.cell, mv.span, player_team()):
			if w.is_alive() and not w.structure:
				n += 1
		var d := BoardModel.box_distance(boss.cell, v.cell)
		if n > best_n or (n == best_n and (d < best_d or (d == best_d and v.uid < best_uid))):
			best = v.cell
			best_n = n
			best_d = d
			best_uid = v.uid
	return best


const NO_AIM := Vector2i(-1, -1)


func _thickest_anywhere() -> Vector2i:
	## The unit of the army, anywhere on the field, with the most of the army packed
	## round it — what a hunting Onrush runs through. Ties go to the one nearer the
	## boss, then to the lower uid. NO_AIM when there is no army on the field.
	var best := NO_AIM
	var best_n := -1
	var best_d := 1 << 30
	var best_uid := 1 << 30
	for v in sim.board.units_view():
		if v.team != player_team() or not v.is_alive() or v.structure:
			continue
		var n := 0
		for w in sim.board.units_in_box(v.cell, 1, player_team()):
			if w.is_alive() and not w.structure:
				n += 1
		var d := BoardModel.box_distance(boss.cell, v.cell)
		if n > best_n or (n == best_n and (d < best_d or (d == best_d and v.uid < best_uid))):
			best = v.cell
			best_n = n
			best_d = d
			best_uid = v.uid
	return best


static func aimed_line(at: Vector2i, aim: Vector2i) -> Array[Vector2i]:
	## Every tile on the straight line from `at` through `aim` and on to the edge of
	## the map — any angle, not just the eight directions. Stepped one tile at a time
	## along the longer axis, so the line has no gaps to slip through.
	var out: Array[Vector2i] = []
	var d := aim - at
	var steps := maxi(absi(d.x), absi(d.y))
	if steps == 0:
		return out
	var inc := Vector2(d) / float(steps)
	for i in range(1, WIDTH + HEIGHT):
		var c := Vector2i(roundi(at.x + inc.x * i), roundi(at.y + inc.y * i))
		if c.x < 0 or c.y < 0 or c.x >= WIDTH or c.y >= HEIGHT:
			break
		out.append(c)
	return out


static func _direction(from: Vector2i, to: Vector2i) -> Vector2i:
	var d := to - from
	var dir := Vector2i(signi(d.x), signi(d.y))
	if dir == Vector2i.ZERO:
		dir = Vector2i(0, 1)
	return dir


static func onrush_direction(at: Vector2i, step: int) -> Vector2i:
	## Which way an Onrush leg runs: always towards the far side of the map from where
	## she stands, and cycling diagonal, across, down-or-up, so the legs criss-cross
	## the whole field instead of tracing one line back and forth.
	var dx := 1 if at.x < WIDTH / 2 else -1
	var dy := 1 if at.y < HEIGHT / 2 else -1
	match step % 3:
		0:
			return Vector2i(dx, dy)
		1:
			return Vector2i(dx, 0)
	return Vector2i(0, dy)


func move_cells(mv: BossMove, at: Vector2i, aim: Vector2i, step := 0) -> Array[Vector2i]:
	## Every tile a move will hit, worked out when it is marked and never again: the
	## mark on the board IS the blow.
	var out: Array[Vector2i] = []
	# Enraged, her blows grow: every two surges widen a band by a row.
	var span := mv.span + enrage_stacks / 2
	match mv.shape:
		BossMove.Shape.ONRUSH:
			if mv.seeks_army and aim != NO_AIM and aim != at:
				# A band, not a thread: `span` tiles wide across the line of the charge.
				var d0 := aim - at
				var side := Vector2i(0, 1) if absi(d0.x) >= absi(d0.y) else Vector2i(1, 0)
				for c in aimed_line(at, aim):
					for k in _band(span):
						out.append(c + side * k)
			else:
				var d := onrush_direction(at, step)
				var c := at + d
				while c.x >= 0 and c.y >= 0 and c.x < WIDTH and c.y < HEIGHT:
					out.append(c)
					c += d
		BossMove.Shape.CROSS:
			for k in _band(span):
				for x in WIDTH:
					out.append(Vector2i(x, at.y + k))
				for y in HEIGHT:
					out.append(Vector2i(at.x + k, y))
		BossMove.Shape.RING:
			for y in HEIGHT:
				for x in WIDTH:
					var r := BoardModel.box_distance(Vector2i(x, y), at)
					if r >= mv.reach and r < mv.reach + maxi(span, 1):
						out.append(Vector2i(x, y))
		BossMove.Shape.STRIPES:
			# The whole stage, top to bottom: there is no row she leaves out.
			for y in HEIGHT:
				if y % 2 == step % 2:
					for x in WIDTH:
						out.append(Vector2i(x, y))
		BossMove.Shape.RAIN:
			var open: Array[Vector2i] = []
			for y in range(HUB_ROWS, HEIGHT):
				for x in WIDTH:
					if not BoardModel.is_blocked(Vector2i(x, y)):
						open.append(Vector2i(x, y))
			for i in mini(mv.count + 4 * enrage_stacks, open.size() / 2):
				out.append(open.pop_at(sim.rng.randi_range(0, open.size() - 1)))
		BossMove.Shape.HUNT:
			for k in _band(span):
				for x in WIDTH:
					out.append(Vector2i(x, aim.y + k))
		BossMove.Shape.ARC:
			# A slice of a circle round her: within `reach`, inside `arc_degrees`. Beat
			# `step` of a sweep is the next slice round from the one before.
			var width := deg_to_rad(mv.arc_degrees + 10.0 * enrage_stacks)
			var base := Vector2(aim - at).angle() if aim != at else PI * 0.5
			var centre := base + (float(step) - float(maxi(mv.legs, 1) - 1) * 0.5) * width
			var r := mv.reach + enrage_stacks / 2
			for y in range(at.y - r, at.y + r + 1):
				for x in range(at.x - r, at.x + r + 1):
					var c := Vector2i(x, y)
					if c == at or Vector2(c - at).length() > float(r) + 0.5:
						continue
					if absf(angle_difference(centre, Vector2(c - at).angle())) <= width * 0.5:
						out.append(c)
		BossMove.Shape.BLAZE:
			for dy in range(-span, span + 1):
				for dx in range(-span, span + 1):
					out.append(aim + Vector2i(dx, dy))
		BossMove.Shape.SUPPRESS:
			for y in range(at.y - mv.reach, at.y + mv.reach + 1):
				for x in range(at.x - mv.reach, at.x + mv.reach + 1):
					if Vector2i(x, y) != at:
						out.append(Vector2i(x, y))
	var dir := _direction(at, aim)
	var sy := dir.y if dir.y != 0 else 1
	var sx := dir.x if dir.x != 0 else 1
	match mv.shape:
		BossMove.Shape.ROWS:
			for k in _band(span):
				for x in range(at.x - mv.reach, at.x + mv.reach + 1):
					out.append(Vector2i(x, at.y + k * sy))
		BossMove.Shape.COLUMNS:
			for k in _band(span):
				for i in range(1, mv.reach + 1):
					out.append(Vector2i(at.x + k * sx, at.y + i * sy))
		BossMove.Shape.THRUST, BossMove.Shape.DASH:
			for i in range(1, mv.reach + 1):
				out.append(at + dir * i)
		BossMove.Shape.LEAP:
			for dy in range(-span, span + 1):
				for dx in range(-span, span + 1):
					out.append(aim + Vector2i(dx, dy))
	var kept: Array[Vector2i] = []
	for c in out:
		if sim != null and not sim.board.in_bounds(c):
			continue
		if BoardModel.is_blocked(c) or kept.has(c):
			continue
		kept.append(c)
	return kept


static func _band(span: int) -> Array[int]:
	## Offsets for a band `span` wide: centred when odd, leaning towards the aim
	## when even (a two-row combo is its own row and the one it is facing).
	var out: Array[int] = []
	var lo := -((span - 1) / 2)
	for k in range(lo, lo + maxi(span, 1)):
		out.append(k)
	return out


func _strike() -> void:
	var mv: BossMove = marked.move
	var cells: Array[Vector2i] = marked.cells
	var aim: Vector2i = marked.aim
	var step := int(marked.get("step", 0))
	# The tier announced when it was marked: what the mark said is what it does.
	var doom := int(marked.get("doom", 0))
	marked = {}
	var p := _phase()
	gap_left = p.gap if p != null else 4.0
	if not boss.is_alive():
		return
	sim._emit("boss_strike", {uid = boss.uid, move = mv.id, name = mv.display_name,
		cells = cells, cell = boss.cell})
	var dmg := boss.stat(StatModifier.Stat.ATTACK_DAMAGE) * maxf(mv.damage_mult, 0.0)
	var allies: Array[UnitInstance] = []
	var victims: Array[UnitInstance] = []
	for c in cells:
		var v := sim.board.unit_at(c)
		if v != null and v != boss and v.team == boss.team and v.is_alive() and is_big(mv) and not v.structure and data.friendly_fire:
			# Her big moves do not spare her own: a summon standing in one is hit too.
			allies.append(v)
			continue
		if v == null or v.team == boss.team or not v.is_alive() or v.sealed:
			continue
		if v.structure:
			# She never aims a move at a crystal, but a BIG one (wound up first) that
			# sweeps over one standing in the way hurts it, by `crystal_share` of the blow.
			if mv.windup > 0.0 and data.crystal_share > 0.0:
				_crystal_accident = true
				var chip := dmg * data.crystal_share
				if data.crystal_big_cap > 0.0:
					chip = minf(chip, data.crystal_big_cap)
				sim._damage(v, chip, boss, true)
				_crystal_accident = false
			continue
		victims.append(v)
	if mv.shape == BossMove.Shape.BLAZE:
		# No burst: the ground starts burning, and keeps burning.
		_blazes.append({cells = cells, left = mv.blaze_seconds, tick = 0.0, soul = mv.windup > 0.0,
			dps = boss.stat(StatModifier.Stat.ATTACK_DAMAGE) * mv.blaze_dps})
		sim._emit("boss_blaze", {uid = boss.uid, cells = cells, seconds = mv.blaze_seconds,
			name = mv.display_name})
		return
	if mv.shape == BossMove.Shape.SUPPRESS:
		var sealed_uids: Array[int] = []
		for v in victims:
			v.mana = 0.0
			v.mana_suppressed = maxf(v.mana_suppressed, mv.suppress_seconds)
			sealed_uids.append(v.uid)
			sim._emit("mana", {uid = v.uid, mana = 0.0, cell = v.cell})
		sim._emit("boss_suppress", {uid = boss.uid, cells = cells, uids = sealed_uids,
			seconds = mv.suppress_seconds, name = mv.display_name})
		return
	if mv.bolt:
		# A projectile move: its shots fly out now and strike each tile as they reach it.
		fire_volley(cells, mv.bolt_speed, 0.0, mv)
		victims.clear()
		allies.clear()
		doom = 0
	var doomed := doom
	var executed: Array[Vector2i] = []
	for v in victims:
		if doomed > 0 and v.data.tier >= doomed and bulwark_left <= 0.0:
			# Her execution (Bulwark holds it off too): the army's best die outright where they stand.
			executed.append(v.cell)
			_soul_blow = true
			_executing = true
			sim._execute(boss, v)
			_executing = false
			_soul_blow = false
			continue
		# And a share of the victim's own full health on top, for the moves that have it.
		var hit := move_hit(mv, v)
		_soul_blow = mv.windup > 0.0
		sim._damage(v, hit, boss, true)
		_soul_blow = false
	for a in allies:
		if a.is_alive():
			# Her own take only a quarter of the blow (75% less).
			sim._damage(a, move_hit(mv, a) * (1.0 - clampf(data.friendly_fire_resist, 0.0, 1.0)), boss, true)
	if not executed.is_empty():
		sim._emit("boss_execute", {uid = boss.uid, name = mv.display_name, cells = executed,
			tier = doomed, cell = boss.cell})
	if petal_active(BossPetal.Kind.EMBER) and not is_big(mv):
		# The ember petal: her ordinary blows leave the ground burning.
		var ember := _petal_of(BossPetal.Kind.EMBER)
		_blazes.append({cells = cells, left = 5.0, tick = 0.0, soul = false,
			dps = boss.stat(StatModifier.Stat.ATTACK_DAMAGE) * ember.power})
		sim._emit("boss_blaze", {uid = boss.uid, cells = cells, seconds = 5.0, name = ember.display_name})
		_petal_proc(BossPetal.Kind.EMBER, cells.size())
	if mv.shape == BossMove.Shape.DASH or mv.shape == BossMove.Shape.LEAP \
			or mv.shape == BossMove.Shape.ONRUSH:
		_land(mv, cells, aim)
	# Chained moves: the next leg or beat is marked the moment this one lands, so
	# each part is telegraphed on its own before it comes.
	# Enraged, every surge adds a dash to her Onrush.
	if mv.shape == BossMove.Shape.ONRUSH and step + 1 < mv.legs + enrage_stacks:
		_mark(mv, step + 1)
	elif mv.shape == BossMove.Shape.ARC and step + 1 < maxi(mv.legs, 1):
		_mark(mv, step + 1)
	elif mv.shape == BossMove.Shape.STRIPES and step == 0:
		_mark(mv, 1)


func move_hit(mv: BossMove, v: UnitInstance) -> float:
	## What one of her moves does to one of the army. A MAP-WIDE move (hp_scaled) hits
	## for a share of the victim's own full health — `big_hp_per_mult` per point of
	## the move's multiplier, growing with the square root of how far she has grown —
	## so it hurts a tank and a wisp alike. Everything else is a portion
	## (`small_move_share`) of her attack times its multiplier. Either way, plus any
	## share of full health the move carries of its own.
	var full := v.stat(StatModifier.Stat.MAX_HP)
	var extra := full * maxf(mv.max_hp_percent, 0.0)
	if mv.hp_scaled and data.big_hp_per_mult > 0.0 and not data.attack_mode:
		var share := maxf(mv.damage_mult, 0.0) * data.big_hp_per_mult * sqrt(boss_scale())
		if data.big_hp_cap > 0.0:
			share = minf(share, data.big_hp_cap)
		return full * share + extra
	var portion := data.small_move_share if data.small_move_share > 0.0 else 1.0
	return boss.stat(StatModifier.Stat.ATTACK_DAMAGE) * maxf(mv.damage_mult, 0.0) * portion + extra


func _land(mv: BossMove, cells: Array[Vector2i], aim: Vector2i) -> void:
	## Where a dash or a leap leaves the boss: as far along the dash as it can stand,
	## or beside the crowd it leapt on.
	var to := boss.cell
	if mv.shape == BossMove.Shape.DASH or mv.shape == BossMove.Shape.ONRUSH:
		for i in range(cells.size() - 1, -1, -1):
			if sim.board.is_empty(cells[i]):
				to = cells[i]
				break
	else:
		to = _nearest_free(aim, boss.cell)
	if to == boss.cell:
		return
	var from := boss.cell
	if sim.board.move_unit(boss, to):
		boss.move_from = from
		sim._emit("move", {uid = boss.uid, from = from, to = to, duration = LEAP_TIME,
			leap = true})


func _nearest_free(centre: Vector2i, fallback: Vector2i) -> Vector2i:
	var best := fallback
	var best_d := 1 << 30
	for dy in range(-2, 3):
		for dx in range(-2, 3):
			var c := centre + Vector2i(dx, dy)
			if not sim.board.in_bounds(c) or not sim.board.is_empty(c):
				continue
			var d := BoardModel.box_distance(c, centre) * 10 + BoardModel.tile_distance(c, centre)
			if d < best_d:
				best = c
				best_d = d
	return best


# --- The clocks ---------------------------------------------------------------

# --- The clocks ---------------------------------------------------------------

func tick() -> void:
	# No healing of hers — lifesteal included — ever climbs past the top of the bar
	# she is on: healing undoes damage, never a phase.
	if boss.is_alive() and not data.phases.is_empty():
		var top := data.phases[phase].hp_threshold * boss.stat(StatModifier.Stat.MAX_HP)
		if boss.current_hp > top:
			boss.current_hp = top
	_check_gate()
	_check_posture()
	_tick_petals()
	_tick_projectiles()
	_tick_bloom_petals()
	if in_stance():
		_tick_stance()
	elif bool(marked.get("windup", false)):
		marked.left = float(marked.left) - CombatSim.TICK
		if float(marked.left) <= 0.0:
			_mark(marked.move, 0, true)
	elif bool(marked.get("retreat", false)):
		_tick_retreat()
	elif not marked.is_empty():
		marked.left = float(marked.left) - CombatSim.TICK
		if float(marked.left) <= 0.0:
			_strike()
	elif pause_left > 0.0:
		pause_left = maxf(pause_left - CombatSim.TICK, 0.0)
		if pause_left <= 0.0:
			# The bar's break is over: it can be hurt again.
			boss.sealed = false
			# And the new phase opens with its signature move.
			var opener := _phase().entry_move if _phase() != null else null
			if opener != null and boss.is_alive() and marked.is_empty():
				_mark(opener)
	elif gap_left > 0.0:
		gap_left -= CombatSim.TICK
	_tick_enrage()
	_tick_death_power()
	_tick_hazards()
	_tick_solitude()
	_tick_regen()
	_tick_boosts()
	_tick_rebuilds()
	_tick_summons()
	_tick_summon_tricks()
	_tick_trial()
	_tick_song()
	_tick_commands()
	_wander_left -= CombatSim.TICK
	_refresh_upgrades()
	_check_crystals()
	_check_phase()
	wave_left -= CombatSim.TICK
	if wave_left <= 0.0:
		wave_left += data.wave_seconds
		send_wave()
	_drop_queued()


func _check_crystals() -> void:
	if merged or lane_crystals_left() > 0:
		return
	merged = true
	crystals[3].sealed = false
	for uid in zone_of_uid.keys():
		zone_of_uid[uid] = 3
	# Whatever was still waiting for the zones goes to the centre instead.
	for zone in 3:
		for e in queued[zone]:
			queued[3].append(e)
		queued[zone] = []
	sim._emit("crystals_merge", {central_uid = crystals[3].uid,
		cell = crystals[3].cell})
	_check_phase()
	# The armies merge now, not at the next wave: the centre is under attack.
	send_wave()
	wave_left = data.wave_seconds


# --- Commander abilities ---------------------------------------------------------
#
# Three buttons the player presses during the fight, each on its own cooldown and
# none costing Supply: a short rage for the whole army, a wave sent at once, and a
# moment where nothing can hurt the army. They are the decisions a maxed-out army
# still has to make — when to spend them.

const COMMANDS := {
	&"rally": {name = "Rally", note = "Your whole army rages: +50% attack and attack speed for 6 seconds.",
		cooldown = 60.0, seconds = 6.0, boost = 0.5},
	&"reinforce": {name = "Reinforce", note = "The next wave arrives now, and the wave clock starts again.",
		cooldown = 90.0},
	&"bulwark": {name = "Bulwark", note = "Nothing can hurt your army (crystals included) for 3 seconds.",
		cooldown = 75.0, seconds = 3.0},
}
const COMMAND_ORDER: Array[StringName] = [&"rally", &"reinforce", &"bulwark"]
## Each command's first use is open from the start of the fight.
var _command_ready_at := {}
var _rally_left := 0.0
var _rally_mods: Array = []
var bulwark_left := 0.0


func command_cooldown_left(id: StringName) -> float:
	return maxf(float(_command_ready_at.get(id, 0.0)) - sim.elapsed, 0.0)


func command_ready(id: StringName) -> bool:
	return COMMANDS.has(id) and command_cooldown_left(id) <= 0.0 and boss != null \
		and boss.is_alive() and not sim.is_finished()


func use_command(id: StringName) -> bool:
	## Fires a commander ability if it is off cooldown. True when it went off.
	if not command_ready(id):
		return false
	var c: Dictionary = COMMANDS[id]
	_command_ready_at[id] = sim.elapsed + float(c.cooldown)
	match id:
		&"rally":
			_end_rally()
			_rally_left = float(c.seconds)
			for u in sim._units:
				if u.is_alive() and u.team == player_team() and not u.structure:
					var a := StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, float(c.boost))
					var s := StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, float(c.boost))
					u.add_battle_modifier(a)
					u.add_battle_modifier(s)
					_rally_mods.append([u, a, s])
		&"reinforce":
			wave_left = data.wave_seconds
			send_wave()
		&"bulwark":
			bulwark_left = float(c.seconds)
	sim._emit("commander", {command = id, name = c.name, cell = boss.cell,
		seconds = float(c.get("seconds", 0.0)), cooldown = float(c.cooldown)})
	return true


func _end_rally() -> void:
	for r in _rally_mods:
		var u: UnitInstance = r[0]
		u.battle_modifiers.erase(r[1])
		u.battle_modifiers.erase(r[2])
	_rally_mods.clear()


func _tick_commands() -> void:
	if _rally_left > 0.0:
		_rally_left -= CombatSim.TICK
		if _rally_left <= 0.0:
			_end_rally()
	if bulwark_left > 0.0:
		bulwark_left = maxf(bulwark_left - CombatSim.TICK, 0.0)


func is_rallied() -> bool:
	return _rally_left > 0.0


# --- Waves --------------------------------------------------------------------

func send_wave() -> void:
	## One fresh copy of every Barracks section, on top of whoever is still
	## standing: each to its own zone's crystal, or all to the centre once merged.
	waves += 1
	if barracks != null:
		for section in Barracks.SECTIONS:
			# A section whose crystal has fallen sends its waves to the Central Crystal
			# from then on; the others keep coming to their own until theirs falls.
			var zone := 3 if merged or not crystals[section].is_alive() else section
			for e in barracks.template(section):
				queued[zone].append(e)
	# At most one section's worth may wait per zone (three for the merged centre):
	# a zone that has been full for three waves does not owe the player three armies
	# the moment it clears.
	for zone in 4:
		var cap := _queue_cap(zone)
		while (queued[zone] as Array).size() > cap:
			(queued[zone] as Array).pop_front()
	var placed := _drop_queued()
	var waiting := 0
	for q in queued:
		waiting += (q as Array).size()
	sim._emit("wave", {index = waves, placed = placed, queued = waiting,
		next_in = data.wave_seconds, merged = merged})


func _queue_cap(zone: int) -> int:
	var per := barracks.slot_count() if barracks != null else 0
	return per * 3 if zone == 3 else per


## Whether each zone's army on the field is held to BossData.zone_cap. Off by default
## (Settings: Army limit): every wave lands in full as long as there is ground to
## stand on. On, a full zone keeps the rest of its wave waiting.
var limit_army := false


func zone_cap(zone: int) -> int:
	if not limit_army or data.zone_cap <= 0:
		return 1 << 20
	return data.zone_cap * 3 if zone == 3 else data.zone_cap


func army_in_zone(zone: int) -> int:
	## How many of a zone's guards are on their feet.
	var n := 0
	for u in sim._units:
		if u.is_alive() and int(zone_of_uid.get(u.uid, -9)) == zone:
			n += 1
	for u in sim._pending_units:
		if u.is_alive() and int(zone_of_uid.get(u.uid, -9)) == zone:
			n += 1
	return n


func _drop_queued() -> int:
	var placed := 0
	for zone in 4:
		var q: Array = queued[zone]
		if q.is_empty():
			continue
		var room := zone_cap(zone) - army_in_zone(zone)
		while not q.is_empty() and room > 0:
			var e: Dictionary = q[0]
			var cell := spawn_cell(zone, e)
			if cell == Vector2i(-1, -1):
				break
			q.pop_front()
			_spawn(e, cell, zone)
			placed += 1
			room -= 1
	return placed


func home_cell(zone: int, e: Dictionary) -> Vector2i:
	## Where a unit from this Barracks slot would ideally stand: its slot laid out
	## just in front of its crystal. After the merge every section packs in round
	## the Central Crystal, nearest first, so the whole army lands in the centre.
	if is_ring() and e.has("section"):
		return ring_home(int(e.section), int(e.slot))
	var off: Vector2i = barracks.slot_offset(int(e.slot)) if barracks != null else Vector2i.ZERO
	if zone == 3:
		return CENTRAL_CELL + off
	return crystals[zone].cell + off


func spawn_cell(zone: int, e: Dictionary) -> Vector2i:
	## The free tile nearest its home, searched outwards ring by ring. A unit lands
	## near where it is meant to be or, on a crowded field, as near as it can.
	var home := home_cell(zone, e)
	for r in maxi(WIDTH, HEIGHT):
		var best := Vector2i(-1, -1)
		var best_d := 1 << 30
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var c := home + Vector2i(dx, dy)
				if not sim.board.in_bounds(c) or not sim.board.is_empty(c):
					continue
				if c.y < HUB_ROWS:
					continue
				var d := absi(dx) + absi(dy)
				if d < best_d:
					best = c
					best_d = d
		if best != Vector2i(-1, -1):
			return best
	return Vector2i(-1, -1)


## uid -> when a wave unit stepped onto the field, for its spawn protection.
var _spawned_at: Dictionary = {}
## uid -> how much of its spawn guard has been used up.
var _guard_used: Dictionary = {}


func spawn_guard_full(v: UnitInstance) -> float:
	## A fresh unit's whole spawn guard: `spawn_protect_hp` of its health, and at
	## least `spawn_protect_boss_hits` of her blows.
	var g := v.stat(StatModifier.Stat.MAX_HP) * data.spawn_protect_hp
	if boss != null and data.spawn_protect_boss_hits > 0.0:
		g = maxf(g, boss.stat(StatModifier.Stat.ATTACK_DAMAGE) * data.spawn_protect_boss_hits)
	return g


func spawn_guard_left(v: UnitInstance) -> float:
	## What is left of a fresh unit's flat spawn guard: `spawn_protect_hp` of its
	## health at the moment it lands, fading in a straight line to nothing by the end
	## of `spawn_protect_seconds`; what it soaks comes off it too.
	if not is_spawn_protected(v) or data.spawn_protect_hp <= 0.0:
		return 0.0
	var age := sim.elapsed - float(_spawned_at[v.uid])
	# Like a shield that fades: what is left is what has not been used, but never
	# more than the fading share of the whole.
	var full := spawn_guard_full(v)
	var cap := full * (1.0 - age / data.spawn_protect_seconds)
	return clampf(minf(full - float(_guard_used.get(v.uid, 0.0)), cap), 0.0, full)


func is_spawn_protected(v: UnitInstance) -> bool:
	## Fresh off a wave: for `spawn_protect_seconds` it shrugs off most of what hits it.
	if v == null or data.spawn_protect_seconds <= 0.0 or not _spawned_at.has(v.uid):
		return false
	return sim.elapsed - float(_spawned_at[v.uid]) < data.spawn_protect_seconds


func shape_army_damage(amount: float, victim: UnitInstance) -> float:
	## A wave unit just spawned is protected. With `spawn_protect_hp` it has a flat
	## guard worth that share of its health (over 100%), which fades to nothing over
	## `spawn_protect_seconds`: damage comes off the guard first. Otherwise it resists
	## `spawn_protect_resist` of all damage.
	if bulwark_left > 0.0:
		# Bulwark: nothing gets through.
		return 0.0
	if is_spawn_protected(victim) and data.spawn_protect_hp > 0.0:
		var left := spawn_guard_left(victim)
		var soak := minf(amount, left)
		_guard_used[victim.uid] = float(_guard_used.get(victim.uid, 0.0)) + soak
		return amount - soak
	if is_spawn_protected(victim):
		return amount * (1.0 - clampf(data.spawn_protect_resist, 0.0, 1.0))
	return amount


func crystal_attack_interval() -> float:
	## Her swing on a crystal runs at a fixed `crystal_attack_speed`, whatever her
	## phase haste or enrage. 0 when it is not fixed.
	return 1.0 / data.crystal_attack_speed if data.crystal_attack_speed > 0.0 else 0.0


func _spawn(e: Dictionary, cell: Vector2i, zone: int) -> void:
	var base: UnitData = e.data
	var u := UnitInstance.create(barracks.field_data(base) if barracks != null else base,
		player_team())
	var tb: TeamBuffs = sim.team_buffs.get(player_team(), null)
	if tb != null:
		tb.apply_to(u)
	if not sim.board.force_place(u, cell):
		return
	u.current_hp = u.stat(StatModifier.Stat.MAX_HP)
	u.move_from = cell
	zone_of_uid[u.uid] = zone
	base_of_uid[u.uid] = base
	_spawned_at[u.uid] = sim.elapsed
	sim._pending_units.append(u)
	sim._emit("summon", {
		uid = u.uid, owner_uid = -1, team = u.team, cell = cell,
		unit_id = u.data.id, tier = u.data.tier,
		hp = u.current_hp, max_hp = u.stat(StatModifier.Stat.MAX_HP),
		has_ability = u.data.ability != null, permanent = false, wave = true,
		zone = zone,
	})


func drop_unit(base: UnitData, cell: Vector2i) -> UnitInstance:
	## A unit dropped straight onto the field from the Barracks: it lands on `cell`,
	## or the nearest free tile to it, with the same upgrades and spawn protection
	## as a wave unit. Null when it could not land (the fight is over, no room).
	if base == null or boss == null or not boss.is_alive() or sim.is_finished():
		return null
	var at := cell
	if not sim.board.in_bounds(at) or not sim.board.is_empty(at) or BoardModel.is_blocked(at):
		at = _nearest_free(cell, Vector2i(-1, -1))
	if at == Vector2i(-1, -1) or not sim.board.in_bounds(at):
		return null
	var before := sim._pending_units.size()
	_spawn({data = base}, at, 3 if is_ring() else zone_of_cell(at))
	if sim._pending_units.size() == before:
		return null
	var u: UnitInstance = sim._pending_units.back()
	if trial_active():
		_trial_hands[u.uid] = true
	sim._emit("unit_dropped", {uid = u.uid, cell = at, trial = trial_active()})
	return u


func living_army() -> int:
	var n := 0
	for u in sim._units:
		if u.team == player_team() and u.is_alive() and not u.structure:
			n += 1
	for u in sim._pending_units:
		if u.team == player_team() and u.is_alive():
			n += 1
	return n


func _check_phase() -> void:
	if data == null or data.phases.is_empty():
		return
	var frac := boss.current_hp / maxf(boss.stat(StatModifier.Stat.MAX_HP), 1.0)
	var want := data.phase_for(frac, merged)
	if want <= phase:
		return
	# Beaten down to the next bar while she was off healing: the retreat is cut
	# short, and she gains nothing from it.
	if bool(marked.get("retreat", false)):
		_end_retreat(false)
	# One bar at a time. Each phase is its own health bar: however big the blow that
	# emptied this one, the next starts full — the overflow is lost — and nothing
	# can hurt the boss during the announcement.
	phase = phase + 1
	var top := data.phases[phase].hp_threshold * boss.stat(StatModifier.Stat.MAX_HP)
	boss.current_hp = maxf(boss.current_hp, top)
	move_index = 0
	_apply_phase_mods()
	var p := _phase()
	# The announcement: it stops for a breath, and its next move comes a full gap
	# after that, so the change of pattern is something you see coming.
	pause_left = maxf(p.entry_pause, 0.0)
	boss.sealed = pause_left > 0.0
	gap_left = maxf(gap_left, p.gap)
	sim._emit("boss_phase", {uid = boss.uid, index = phase, name = _phase_name(),
		cell = boss.cell, seconds = pause_left, hp = boss.current_hp})
	_summon_wave(p.summons_on_start, p.minion_power)
	summon_left = p.summon_every
	if data.petal_regrow_on_phase:
		_regrow_petals()


func bar_of(hp: float) -> Vector2:
	## The current phase's own bar: (health left in it, its size).
	var full := boss.stat(StatModifier.Stat.MAX_HP)
	var top := data.phases[phase].hp_threshold * full
	var bottom := (data.phases[phase + 1].hp_threshold * full
		if phase + 1 < data.phases.size() else 0.0)
	return Vector2(clampf(hp - bottom, 0.0, top - bottom), top - bottom)


# --- Summons ------------------------------------------------------------------

var summon_left := 0.0
const MINION_ID := &"crimson_shade"
## Circles marked on the ground, each becoming a minion when its clock runs out.
var _summon_marks: Array[Dictionary] = []


func minions_alive() -> int:
	var n := 0
	for u in sim._units:
		if u.is_alive() and u.team == boss_team() and u != boss:
			n += 1
	for u in sim._pending_units:
		if u.is_alive() and u.team == boss_team():
			n += 1
	return n + _summon_marks.size()


func _tick_summons() -> void:
	var p := _phase()
	if data.flank_kind != null and data.flank_every > 0.0 and boss.is_alive():
		flank_left -= CombatSim.TICK
		if flank_left <= 0.0:
			flank_left += data.flank_every
			if phase >= data.flank_from_phase:
				_flank()
	if data.edge_every > 0.0 and boss.is_alive():
		edge_left -= CombatSim.TICK
		if edge_left <= 0.0:
			edge_left += data.edge_every
			_edge_summon()
	if data.swarm_kind != null and data.swarm_every > 0.0 and boss.is_alive():
		swarm_left -= CombatSim.TICK
		if swarm_left <= 0.0:
			swarm_left += data.swarm_every
			_swarm()
	if p != null and p.summon_every > 0.0 and boss.is_alive():
		summon_left -= CombatSim.TICK
		if summon_left <= 0.0:
			summon_left += p.summon_every
			_summon_wave(p.summon_count + crowd_extra(), p.minion_power)
	var i := _summon_marks.size() - 1
	while i >= 0:
		var m: Dictionary = _summon_marks[i]
		m.left = float(m.left) - CombatSim.TICK
		if float(m.left) <= 0.0:
			_summon_marks.remove_at(i)
			_spawn_minion(m.cell, float(m.power), m.get("kind", null))
		i -= 1
	_refresh_ward()
	_tick_menders()


## Healing owed to the boss but not yet shown, so the bar is told about it a few
## times a second rather than every tick.
var _heal_unshown := 0.0
var _heal_clock := 0.0


func _tick_menders() -> void:
	## Every summon that mends her does so while it stands — kill them to stop it.
	if not boss.is_alive():
		return
	var rate := 0.0
	for u in sim._units:
		if u.is_alive() and u.team == boss_team() and u != boss:
			rate += float(_heal_rate.get(u.uid, 0.0))
	if bool(marked.get("retreat", false)):
		rate += (marked.move as BossMove).retreat_heal
	if rate > 0.0:
		heal_boss(boss.stat(StatModifier.Stat.MAX_HP) * rate * CombatSim.TICK)
	_heal_clock -= CombatSim.TICK
	if _heal_clock <= 0.0:
		_heal_clock = 0.5
		if _heal_unshown > 0.0:
			sim._emit("heal", {uid = boss.uid, amount = _heal_unshown, hp = boss.current_hp,
				cell = boss.cell})
			_heal_unshown = 0.0


func heal_boss(amount: float) -> float:
	## Mends her, never past the top of the health bar she is on: healing can undo
	## damage, not a phase. Returns how much it actually mended.
	if amount <= 0.0 or not boss.is_alive():
		return 0.0
	var top := data.phases[phase].hp_threshold * boss.stat(StatModifier.Stat.MAX_HP)
	var before := boss.current_hp
	boss.current_hp = minf(boss.current_hp + amount, maxf(top, before))
	var got := boss.current_hp - before
	_heal_unshown += got
	return got


## The damage cut the boss gets from the shades standing beside her, and how many it
## was worked out for — so it is only re-laid when that number changes.
var _ward_mod: StatModifier = null
var _ward_shades := 0


func shades_alive() -> int:
	var n := 0
	for u in sim._units:
		if u.is_alive() and u.team == boss_team() and u != boss and u.data.id == _shade_id():
			n += 1
	return n


func _refresh_ward() -> void:
	## While shades stand, she takes less damage: a share per shade. Killing them is
	## how you take it away again.
	if data.minion_ward_per_shade <= 0.0:
		return
	var n := shades_alive() if boss.is_alive() else 0
	if n == _ward_shades:
		return
	_ward_shades = n
	if _ward_mod != null:
		boss.battle_modifiers.erase(_ward_mod)
		_ward_mod = null
	var cut := clampf(data.minion_ward_per_shade * float(n), 0.0, 0.3)
	if n > 0:
		_ward_mod = StatModifier.make(StatModifier.Stat.DAMAGE_TAKEN,
			StatModifier.Mode.PERCENT, -cut)
		boss.add_battle_modifier(_ward_mod)
	sim._emit("boss_ward", {uid = boss.uid, cell = boss.cell, shades = n, cut = cut})


var _pool_n := 0
## Seconds until her next swarm of fodder.
var swarm_left := 30.0
## Seconds until her next flankers.
var flank_left := 20.0
## Her constant reinforcements at the edge of the arena: a few at a time, more as the
## fight goes on.
var edge_left := 10.0
var _edge_n := 0


func edge_count() -> int:
	## How many step in at the edge each time: `edge_count` at first, one more every
	## `edge_ramp_seconds`, up to `edge_count_max`.
	var extra := int(sim.elapsed / maxf(data.edge_ramp_seconds, 1.0))
	return clampi(data.edge_count + extra + crowd_extra() / 2, 0,
		maxi(data.edge_count_max, data.edge_count) + crowd_extra() / 2)


func _edge_summon() -> void:
	## A few of her summons step in at random spots along the edge of the arena.
	if data.summon_pool.is_empty():
		return
	var cells: Array[Vector2i] = []
	for i in edge_count():
		if minions_alive() + cells.size() >= summon_ceiling():
			break
		var side := sim.rng.randi_range(0, 2)
		var want: Vector2i
		if side == 0:
			want = Vector2i(0, sim.rng.randi_range(HUB_ROWS, HEIGHT - 1))
		elif side == 1:
			want = Vector2i(WIDTH - 1, sim.rng.randi_range(HUB_ROWS, HEIGHT - 1))
		else:
			want = Vector2i(sim.rng.randi_range(0, WIDTH - 1), HEIGHT - 1)
		var c := _free_tile_near(want, cells)
		if c == NO_AIM:
			continue
		cells.append(c)
		var kind: BossMinion = data.summon_pool[_edge_n % data.summon_pool.size()]
		_edge_n += 1
		_summon_marks.append({cell = c, left = data.summon_warning,
			power = _phase().minion_power if _phase() != null else 1.0, kind = kind})
	if not cells.is_empty():
		sim._emit("boss_summon", {uid = boss.uid, cells = cells, seconds = data.summon_warning,
			cell = boss.cell, edge = true})


func _flank() -> void:
	## Stalkers step in at the edge of the arena nearest the army's ranged units —
	## behind the back line, where the bows thought they were safe.
	var shooters: Array[UnitInstance] = []
	for v in sim._units:
		if v.is_alive() and v.team == player_team() and not v.structure and v.is_ranged():
			shooters.append(v)
	if shooters.is_empty():
		return
	var cells: Array[Vector2i] = []
	for i in data.flank_count + phase:
		if minions_alive() + cells.size() >= summon_ceiling():
			break
		var prey: UnitInstance = shooters[i % shooters.size()]
		var edges := [Vector2i(0, prey.cell.y), Vector2i(WIDTH - 1, prey.cell.y),
			Vector2i(prey.cell.x, HEIGHT - 1)]
		var edge: Vector2i = edges[0]
		for e in edges:
			if BoardModel.tile_distance(e, prey.cell) < BoardModel.tile_distance(edge, prey.cell):
				edge = e
		var c := _free_tile_near(edge, cells)
		if c == NO_AIM:
			continue
		cells.append(c)
		_summon_marks.append({cell = c, left = data.summon_warning,
			power = _phase().minion_power if _phase() != null else 1.0, kind = data.flank_kind})
	if not cells.is_empty():
		sim._emit("boss_summon", {uid = boss.uid, cells = cells, seconds = data.summon_warning,
			cell = boss.cell, flank = true})


func _free_tile_near(want: Vector2i, taken: Array[Vector2i]) -> Vector2i:
	## The free field tile (below the hub) nearest `want`, not already in `taken`.
	for r in 6:
		var best := NO_AIM
		var best_d := 1 << 30
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var c := want + Vector2i(dx, dy)
				if c.y < HUB_ROWS or not sim.board.in_bounds(c) or not sim.board.is_empty(c):
					continue
				if BoardModel.is_blocked(c) or taken.has(c):
					continue
				var d := absi(dx) + absi(dy)
				if d < best_d:
					best = c
					best_d = d
		if best != NO_AIM:
			return best
	return NO_AIM


func summon_ceiling() -> int:
	## However she calls them — waves, swarms, flankers, retreats — no more than this
	## many of her summons stand at once: twice her ordinary cap. Unkilled, they would
	## otherwise pile up until they boxed her in.
	return mini(maxi(data.minion_cap, 1) * 2 + crowd_extra() * 3, CROWD_CEILING_MAX)


## However big the army, never more of hers than this at once — the frame rate's limit.
const CROWD_CEILING_MAX := 64


func army_weight() -> float:
	## How much army is on the field: every unit counts its tier, times (1 + 10% per
	## upgrade level of its type), so stacked waves of big upgraded units weigh most.
	var w := 0.0
	for u in sim._units:
		if u.team != player_team() or not u.is_alive() or u.structure:
			continue
		var lv := float(barracks.level_of(u.data.id)) if barracks != null else 0.0
		w += float(maxi(u.data.tier, 1)) * (1.0 + 0.1 * lv)
	return w


func crowd_extra() -> int:
	## Extra summons she calls to answer a crowd: one per `crowd_weight_per_summon` of
	## army weight, up to `crowd_extra_max`.
	if data.crowd_weight_per_summon <= 0.0:
		return 0
	return clampi(int(army_weight() / data.crowd_weight_per_summon), 0, maxi(data.crowd_extra_max, 0))


func _swarm() -> void:
	## A crowd of fodder at once, in circles spread round her.
	var cells: Array[Vector2i] = []
	var count := data.swarm_count
	if phase == 0 and data.first_phase_swarm > 0:
		count = mini(count, data.first_phase_swarm)
	for i in count:
		if minions_alive() + cells.size() >= summon_ceiling():
			break
		var ang := TAU * float(i) / float(maxi(count, 1))
		var r := 2.0 + float(i % 3)
		var want := boss.cell + Vector2i(roundi(cos(ang) * r), roundi(sin(ang) * r) + 3)
		var c := _free_tile_near(want, cells)
		if c == NO_AIM:
			continue
		cells.append(c)
		_summon_marks.append({cell = c, left = data.summon_warning, power = 1.0,
			kind = data.swarm_kind})
	if not cells.is_empty():
		sim._emit("boss_summon", {uid = boss.uid, cells = cells, seconds = data.summon_warning,
			cell = boss.cell, swarm = true})
## uid -> how one of her summons picks its target (BossMinion.Targeting).
var _targeting: Dictionary = {}


func _next_pool_kind() -> BossMinion:
	if data.summon_pool.is_empty():
		return null
	var k: BossMinion = data.summon_pool[_pool_n % data.summon_pool.size()]
	_pool_n += 1
	return k


func boss_scale() -> float:
	## How far she has grown: her attack now over her base attack, never below 1.
	return maxf(boss.stat(StatModifier.Stat.ATTACK_DAMAGE) / maxf(data.attack_damage, 1.0), 1.0)


func summon_scale() -> float:
	## Her attack against her base (everything she has gained so far), times the army's
	## average upgrade bump across its unit types.
	var hers := boss.stat(StatModifier.Stat.ATTACK_DAMAGE) / maxf(data.attack_damage, 1.0)
	var army := 1.0
	if barracks != null and not barracks.types.is_empty():
		var total := 0.0
		for t in barracks.types:
			total += barracks.stat_bump(barracks.level_of(t.id))
		army = total / float(barracks.types.size())
	var raw := maxf(hers, 1.0) * maxf(army, 1.0)
	# Only a share of that growth reaches them, so the climb is slight, not a wall.
	var share := data.summon_scale_share if data.summon_scale_share > 0.0 else 1.0
	return 1.0 + (raw - 1.0) * share


func minion_tier() -> int:
	return clampi(data.minion_base_tier + phase
		+ enrage_stacks / maxi(data.minion_tier_surges, 1), 1, 6)


func _summon_wave(count: int, power: float) -> void:
	## Marks `count` summoning circles round the boss (up to the cap). Each becomes a
	## minion `summon_warning` seconds later — the circle is the telegraph.
	var cells: Array[Vector2i] = []
	for i in count:
		if minions_alive() + cells.size() >= data.minion_cap + crowd_extra() * 2:
			break
		var c := _nearest_free(boss.cell + Vector2i([-2, 2, 0, -1, 1][i % 5], 2), boss.cell)
		if c == boss.cell or cells.has(c):
			continue
		cells.append(c)
	if cells.is_empty():
		return
	for c in cells:
		_summon_marks.append({cell = c, left = data.summon_warning, power = power, kind = _next_pool_kind()})
	sim._emit("boss_summon", {uid = boss.uid, cells = cells, seconds = data.summon_warning,
		cell = boss.cell})


## uid -> the share of her full health a standing summon mends each second.
var _heal_rate: Dictionary = {}


func _spawn_minion(cell: Vector2i, power: float, kind: BossMinion = null) -> UnitInstance:
	## One summon stepping out of its circle: an ordinary shade, or `kind`.
	var raw_power := power
	if kind == null and data.minion_kind != null:
		kind = data.minion_kind
	power *= 1.0 + data.enrage_minions * float(enrage_stacks)
	power *= maxf(data.summon_power_mult, 0.01)
	# And they grow with the fight on both sides: with everything she has gained
	# (phase, enrage, fallen units, retreats) and with how far the army has been
	# upgraded — so a max-level army does not walk through them.
	power *= summon_scale()
	if not boss.is_alive():
		return null
	if not sim.board.is_empty(cell):
		cell = _nearest_free(cell, Vector2i(-1, -1))
		if cell == Vector2i(-1, -1):
			return null
	var md := UnitData.new()
	md.sight_range = 40
	md.mana_per_attack = 0.0
	# Her summons grow with the fight: a tier per phase, and more as she enrages.
	md.tier = minion_tier()
	var burst := data.minion_burst_mult
	if kind == null:
		md.id = _shade_id()
		md.display_name = data.minion_name
		md.max_hp = data.minion_hp * power
		md.attack_damage = data.minion_attack * power
		md.attack_speed = data.minion_attack_speed
		md.move_time = data.minion_move_time
		md.accent = data.accent.lightened(0.25)
	else:
		md.id = kind.id
		md.display_name = kind.display_name
		md.max_hp = kind.max_hp * power
		md.attack_damage = kind.attack_damage * power
		md.attack_speed = kind.attack_speed
		md.move_time = kind.move_time
		md.attack_range = kind.attack_range
		md.attack_type = UnitData.AttackType.RANGED if kind.ranged else UnitData.AttackType.MELEE
		md.can_move = kind.can_move
		md.can_attack = kind.can_attack
		md.accent = kind.accent
		burst = kind.burst_mult
		md.empower_splash_radius = kind.cleave_radius
		md.splash_radius = kind.splash_radius
		md.splash_share = kind.splash_share
		md.pierce_targets = maxi(kind.pierce_targets, 1)
	var m := UnitInstance.create(md, boss_team())
	if not sim.board.force_place(m, cell):
		return null
	m.current_hp = m.stat(StatModifier.Stat.MAX_HP)
	m.move_from = cell
	sim._pending_units.append(m)
	if kind != null and kind.heal_boss > 0.0:
		_heal_rate[m.uid] = kind.heal_boss
	if kind != null:
		_targeting[m.uid] = kind.targeting
		_kind_of[m.uid] = kind
		_power_of[m.uid] = raw_power
		if kind.burrow_seconds > 0.0:
			m.stealth_left = kind.burrow_seconds
			_burrowed[m.uid] = true
		if kind.soul_taker:
			_soul_takers[m.uid] = true
		if kind.cleave_radius > 0:
			# Its swings land on everything round what it hits.
			m.empowered = true
	sim._emit("summon", {
		uid = m.uid, owner_uid = boss.uid, team = m.team, cell = cell,
		unit_id = md.id, tier = md.tier, hp = m.current_hp, max_hp = m.current_hp,
		has_ability = false, permanent = false, minion = true,
	})
	_shade_burst(m, burst)
	return m


func _shade_burst(m: UnitInstance, mult: float) -> void:
	## A shade does not just appear: it tears out of its circle, hitting everything of
	## the army around it. The circle was the warning — standing in it costs.
	if mult <= 0.0:
		return
	var dmg := m.stat(StatModifier.Stat.ATTACK_DAMAGE) * mult
	var r := maxi(data.minion_burst_radius, 0)
	var cells: Array[Vector2i] = []
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var c := m.cell + Vector2i(dx, dy)
			if sim.board.in_bounds(c):
				cells.append(c)
	sim._emit("shade_burst", {uid = m.uid, cell = m.cell, cells = cells, radius = r})
	for v in sim.board.units_in_box(m.cell, r, player_team()):
		if v.is_alive() and not v.structure and not v.sealed:
			sim._damage(v, dmg, m, true)


# --- The song is the clock (BossData.loop_strike_every) -------------------------
#
# Her Heart Crystal cannot be hurt by anything she or her summons do. Instead, every
# time her song comes round to the end of a loop she strikes it for a fixed share —
# so the crystal is a count of loops, and the fight is a race to beat her before the
# song runs out of them. With no blows to spend on it she turns on the army instead.

var _loop_left := 0.0
var _loop_striking := false
var loop_strikes := 0


func song_clock() -> bool:
	return data != null and data.loop_strike_every > 0.0


func next_loop_strike() -> float:
	## Seconds until the song next comes round and she strikes the crystal.
	return _loop_left


func loops_left() -> int:
	## How many more loop strikes the Heart Crystal can take.
	if not song_clock() or data.loop_strike_damage <= 0.0:
		return 0
	return ceili(crystals[3].current_hp / data.loop_strike_damage - 0.0001) if crystals[3].is_alive() else 0


func _tick_song() -> void:
	if not song_clock() or boss == null or not boss.is_alive():
		return
	_loop_left -= CombatSim.TICK
	if _loop_left > 0.0:
		return
	_loop_left += data.loop_strike_every
	var heart := crystals[3]
	if not heart.is_alive():
		return
	loop_strikes += 1
	if is_ring():
		# Off the board: the strike comes straight off its count.
		heart.current_hp = maxf(heart.current_hp - data.loop_strike_damage, 0.0)
		if heart.current_hp <= 0.0:
			heart.state = UnitInstance.State.DEAD
	else:
		_loop_striking = true
		sim._damage(heart, data.loop_strike_damage, boss, true, false, false)
		_loop_striking = false
	sim._emit("song_strike", {uid = boss.uid, crystal_uid = heart.uid, cell = heart.cell,
		damage = data.loop_strike_damage, strikes = loop_strikes, left = loops_left(),
		hp = heart.current_hp})


func _nearest_army() -> UnitInstance:
	var best: UnitInstance = null
	var best_d := 1 << 30
	for v in sim._units:
		if v.team != player_team() or not v.is_alive() or v.structure or v.is_hidden():
			continue
		var d := BoardModel.tile_distance(boss.cell, v.cell)
		if d < best_d or (d == best_d and best != null and v.uid < best.uid):
			best = v
			best_d = d
	return best


# --- The Heart Trial: the drop minigame ----------------------------------------
#
# Every so often she plants a key part of herself on the field and wards it: nothing
# already fighting can hurt it. Only units DROPPED from the Barracks while the trial
# runs can break it — every drop cooldown is reset when it starts, so the whole
# Barracks is a hand of cards to play. Break it in time and she staggers; let the
# clock run out and she heals and every crystal cracks.

## Where the key part may be planted: one in each side's upper reach and one low in
## the middle. The trial picks the one with the least of the army near it.
const TRIAL_ANCHORS := [Vector2i(2, 6), Vector2i(14, 6), Vector2i(8, 19)]
const TRIAL_CORE_ID := &"heart_core"
var trial_core: UnitInstance = null
var trial_left := 0.0
var trial_next := 0.0
var trials_won := 0
var trials_lost := 0
## uid -> true for the units dropped while the trial runs: the only hands that can
## break the key part.
var _trial_hands: Dictionary = {}
var _trial_closing := false


func has_trial() -> bool:
	return data != null and not data.trial_name.is_empty()


func trial_active() -> bool:
	return trial_core != null


func is_trial_hand(u: UnitInstance) -> bool:
	return u != null and _trial_hands.has(u.uid)


func may_hurt_minion(victim: UnitInstance, source: UnitInstance) -> bool:
	## The key part is warded against everything but the hands dropped for it.
	if victim == null or victim != trial_core or _trial_closing:
		return true
	return source != null and _trial_hands.has(source.uid)


func _trial_cell() -> Vector2i:
	var best := Vector2i(-1, -1)
	var best_n := 1 << 30
	for k in TRIAL_ANCHORS.size():
		# Rotated by how many trials have run, so ties do not always pick the same.
		var a: Vector2i = TRIAL_ANCHORS[(k + trials_won + trials_lost) % TRIAL_ANCHORS.size()]
		var n := sim.board.units_in_box(a, 4, player_team()).size()
		if n < best_n:
			best_n = n
			best = a
	return _free_tile_near(best, [])


func _tick_trial() -> void:
	if not has_trial() or boss == null or not boss.is_alive():
		return
	if trial_active():
		trial_left -= CombatSim.TICK
		if not trial_core.is_alive():
			_end_trial(true)
		elif trial_left <= 0.0:
			_end_trial(false)
		return
	trial_next -= CombatSim.TICK
	if trial_next > 0.0:
		return
	# Not while she is between bars, retreating or behind her health gate.
	if pause_left > 0.0 or bool(marked.get("retreat", false)) or boss.sealed:
		trial_next = 2.0
		return
	_begin_trial()


func _begin_trial() -> void:
	var cell := _trial_cell()
	if cell == Vector2i(-1, -1):
		trial_next = 5.0
		return
	var kind := BossMinion.new()
	kind.id = TRIAL_CORE_ID
	kind.display_name = data.trial_core_name
	kind.max_hp = data.trial_core_hp
	kind.attack_damage = 0.0
	kind.can_move = false
	kind.can_attack = false
	kind.accent = data.accent
	var core := _spawn_minion(cell, 1.0, kind)
	if core == null:
		trial_next = 5.0
		return
	trial_core = core
	trial_left = data.trial_seconds
	_trial_hands.clear()
	if barracks != null:
		# The whole Barracks is ready to drop.
		barracks.drop_cd.clear()
		barracks.changes += 1
	sim._emit("trial_start", {uid = core.uid, cell = core.cell, seconds = data.trial_seconds,
		name = data.trial_name, core_name = data.trial_core_name, boss_uid = boss.uid})


func _end_trial(won: bool) -> void:
	var core := trial_core
	trial_core = null
	trial_next = data.trial_every
	_trial_hands.clear()
	var mended := 0.0
	var grew := ""
	var cracked: Array[Vector2i] = []
	if won:
		trials_won += 1
		stagger(data.trial_stagger, data.posture_amp)
		if data.trial_win_crystal > 0.0 and crystals[3].is_alive():
			# The Heart Crystal mends: never past its full health.
			var heart := crystals[3]
			mended = minf(data.trial_win_crystal, heart.stat(StatModifier.Stat.MAX_HP) - heart.current_hp)
			heart.current_hp += mended
	else:
		trials_lost += 1
		if data.trial_fail_petal:
			# The Heartseed ripens into her next petal, there and then.
			var before := petal_state.keys()
			if data.petal_random_order:
				_bloom_random()
			else:
				for pi in data.petals.size():
					if not petal_state.has(pi):
						_bloom(pi)
						break
			for pi in petal_state:
				if not before.has(pi):
					grew = data.petals[pi].display_name
		heal_boss(boss.stat(StatModifier.Stat.MAX_HP) * data.trial_fail_heal)
		for c in crystals:
			if c.is_alive() and not c.sealed and not song_clock():
				c.current_hp = maxf(c.current_hp - c.stat(StatModifier.Stat.MAX_HP) * data.trial_fail_crystal, 1.0)
				cracked.append(c.cell)
		if core != null and core.is_alive():
			_trial_closing = true
			sim._damage(core, core.current_hp * 10.0 + 1.0, boss, true, false, false)
			_trial_closing = false
	sim._emit("trial_end", {won = won, name = data.trial_name, core_name = data.trial_core_name,
		cell = core.cell if core != null else Vector2i.ZERO, boss_uid = boss.uid,
		cracked = cracked, stagger = data.trial_stagger, heal = data.trial_fail_heal,
		crack = data.trial_fail_crystal, mended = mended, petal = grew,
		crystal_uid = crystals[3].uid, crystal_hp = crystals[3].current_hp})


# --- Her summons' own tricks ----------------------------------------------------

## uid -> the BossMinion kind it was summoned as, and the power it was called with.
var _kind_of: Dictionary = {}
var _power_of: Dictionary = {}
## uids that have struck once (for first-strike roots), are burrowed, or regrew.
var _struck_once: Dictionary = {}
var _burrowed: Dictionary = {}
var _regrown: Dictionary = {}
## Summons waiting to grow back: {cell, left, kind, power}.
var _regrowing: Array[Dictionary] = []
var _mend_clock := 0.0


func _shade_id() -> StringName:
	return data.minion_id if data != null and data.minion_id != &"" else MINION_ID


func on_minion_strike(u: UnitInstance, victim: UnitInstance, dmg: float) -> void:
	## One of her summons has just landed an ordinary blow on `victim`.
	var kind: BossMinion = _kind_of.get(u.uid, null)
	if kind == null or victim == null:
		return
	if _burrowed.has(u.uid):
		# Up out of the ground — and that first blow lands hard.
		_burrowed.erase(u.uid)
		u.stealth_left = 0.0
		sim._emit("stealth", {uid = u.uid, on = false, duration = 0.0})
		sim._emit("minion_ambush", {uid = u.uid, cell = u.cell, target_cell = victim.cell})
		if victim.is_alive() and kind.ambush_mult > 1.0:
			sim._damage(victim, dmg * (kind.ambush_mult - 1.0), u)
	if kind.first_strike_stun > 0.0 and not _struck_once.has(u.uid) and victim.is_alive() \
			and not victim.structure and not victim.boss:
		var secs := kind.first_strike_stun * victim.hold_scale
		victim.stun_left = maxf(victim.stun_left, secs)
		victim.state = UnitInstance.State.IDLE
		victim.state_timer = 0.0
		sim._emit("stun", {uid = victim.uid, cell = victim.cell, seconds = secs})
		sim._emit("minion_snare", {uid = u.uid, cell = victim.cell, seconds = secs})
	_struck_once[u.uid] = true
	if kind.spore_seconds > 0.0 and kind.spore_share > 0.0:
		var cells: Array[Vector2i] = []
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var c := victim.cell + Vector2i(dx, dy)
				if sim.board.in_bounds(c) and not BoardModel.is_blocked(c):
					cells.append(c)
		_blazes.append({cells = cells, left = kind.spore_seconds, tick = 0.0, soul = false,
			dps = u.stat(StatModifier.Stat.ATTACK_DAMAGE) * kind.spore_share})
		sim._emit("minion_spores", {uid = u.uid, cells = cells, seconds = kind.spore_seconds,
			color = kind.accent})


func on_minion_struck(victim: UnitInstance, source: UnitInstance, amount: float) -> void:
	## One of her summons has just been hit by `source` for `amount`.
	var kind: BossMinion = _kind_of.get(victim.uid, null)
	if kind == null or source == null or kind.thorns_share <= 0.0 or amount <= 0.0:
		return
	if source.team != player_team() or not source.is_alive() or source.structure:
		return
	if source.data.attack_type != UnitData.AttackType.MELEE \
			or BoardModel.tile_distance(source.cell, victim.cell) > 1:
		return
	sim._damage(source, amount * kind.thorns_share, victim, true, false, false)


func on_minion_fell(victim: UnitInstance) -> void:
	## One of her summons (or the trial's key part) has just been cut down.
	var kind: BossMinion = _kind_of.get(victim.uid, null)
	if kind == null:
		return
	if kind.death_burst_mult > 0.0:
		var dmg := victim.stat(StatModifier.Stat.ATTACK_DAMAGE) * kind.death_burst_mult
		var cells: Array[Vector2i] = []
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var c := victim.cell + Vector2i(dx, dy)
				if sim.board.in_bounds(c):
					cells.append(c)
		sim._emit("minion_pop", {uid = victim.uid, cell = victim.cell, cells = cells,
			color = kind.accent})
		for v in sim.board.units_in_box(victim.cell, 1, player_team()):
			if v.is_alive() and not v.structure and not v.sealed:
				sim._damage(v, dmg, victim, true, false, false)
	if kind.regrow_share > 0.0 and not _regrown.has(victim.uid) and boss.is_alive():
		_regrowing.append({cell = victim.cell, left = kind.regrow_seconds, kind = kind,
			power = float(_power_of.get(victim.uid, 1.0)) * kind.regrow_share})
		sim._emit("minion_regrow", {uid = victim.uid, cell = victim.cell,
			seconds = kind.regrow_seconds, color = kind.accent})


func _tick_summon_tricks() -> void:
	var i := _regrowing.size() - 1
	while i >= 0:
		var r: Dictionary = _regrowing[i]
		r.left = float(r.left) - CombatSim.TICK
		if float(r.left) <= 0.0:
			_regrowing.remove_at(i)
			if boss.is_alive():
				var m := _spawn_minion(r.cell, float(r.power), r.kind)
				if m != null:
					_regrown[m.uid] = true
		i -= 1
	# Menders: twice a second, each tops up her other summons around it.
	_mend_clock -= CombatSim.TICK
	if _mend_clock > 0.0:
		return
	_mend_clock = 0.5
	for u in sim._units:
		var kind: BossMinion = _kind_of.get(u.uid, null)
		if kind == null or kind.mend_allies <= 0.0 or not u.is_alive():
			continue
		for a in sim.board.units_in_box(u.cell, kind.mend_radius, boss_team()):
			if a == u or a == boss or not a.is_alive() or a == trial_core:
				continue
			var top := a.stat(StatModifier.Stat.MAX_HP)
			if a.current_hp < top:
				var amt := minf(top * kind.mend_allies * 0.5, top - a.current_hp)
				a.current_hp += amt
				sim._emit("heal", {uid = a.uid, amount = amt, hp = a.current_hp, cell = a.cell})


# --- Upgrades reach the field -------------------------------------------------

var _seen_revision := 0
## uid -> the plain (un-upgraded) UnitData a unit was sent as, so an upgrade bought
## later can be laid over it.
var base_of_uid: Dictionary = {}


func _refresh_upgrades() -> void:
	## An upgrade bought mid-fight reaches the units already fighting, not just the
	## next wave: each takes its type's new level, keeping the share of health it had.
	if barracks == null or barracks.revision == _seen_revision:
		return
	_seen_revision = barracks.revision
	for u in sim._units:
		if not u.is_alive() or u.team != player_team() or not base_of_uid.has(u.uid):
			continue
		var want := barracks.field_data(base_of_uid[u.uid])
		if want == u.data:
			continue
		var frac := u.current_hp / maxf(u.stat(StatModifier.Stat.MAX_HP), 1.0)
		u.data = want
		u.current_hp = u.stat(StatModifier.Stat.MAX_HP) * frac
		sim._emit("upgraded", {uid = u.uid, cell = u.cell, hp = u.current_hp,
			max_hp = u.stat(StatModifier.Stat.MAX_HP)})


func _apply_phase_mods() -> void:
	## Haste and lifesteal for the phase, as battle modifiers on the boss, replacing
	## the last phase's. Lifesteal through the stat means every source of its damage
	## heals it — swings and moves alike — through the sim's one drain rule.
	for m in _phase_mods:
		boss.battle_modifiers.erase(m)
	_phase_mods.clear()
	var p := _phase()
	if p == null:
		return
	if not is_equal_approx(p.haste, 1.0):
		_phase_mods.append(StatModifier.make(StatModifier.Stat.ATTACK_SPEED,
			StatModifier.Mode.PERCENT, p.haste - 1.0))
		_phase_mods.append(StatModifier.make(StatModifier.Stat.MOVE_TIME,
			StatModifier.Mode.PERCENT,
			BuffData.signed_percent(StatModifier.Stat.MOVE_TIME, p.haste - 1.0)))
	if p.lifesteal > 0.0:
		_phase_mods.append(StatModifier.make(StatModifier.Stat.LIFESTEAL,
			StatModifier.Mode.FLAT, p.lifesteal))
	if p.attack_bonus > 0.0:
		_phase_mods.append(StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE,
			StatModifier.Mode.PERCENT, p.attack_bonus))
	for m in _phase_mods:
		boss.add_battle_modifier(m)




# --- Crystals rebuild ---------------------------------------------------------

## lane -> seconds until a broken zone crystal stands again.
var rebuilding: Dictionary = {}
## lane -> how many times that crystal has been broken.
var times_broken: Dictionary = {}


func _tick_rebuilds() -> void:
	## A broken zone crystal rebuilds itself after crystal_rebuild_seconds, at
	## crystal_rebuild_fraction of its health. While it is down its section's waves
	## go to the Central Crystal; once it stands again they come back to it, and —
	## until the seal has lifted — so does the boss, in her fixed order.
	if is_ring():
		return
	for i in 3:
		var c := crystals[i]
		if c.is_alive():
			continue
		if not rebuilding.has(i):
			# Each break of the same crystal takes `crystal_rebuild_step` seconds longer
			# to come back: 90, 120, 150...
			var before := int(times_broken.get(i, 0))
			times_broken[i] = before + 1
			var secs := data.crystal_rebuild_seconds + data.crystal_rebuild_step * float(before)
			rebuilding[i] = secs
			sim._emit("crystal_rebuilding", {uid = c.uid, cell = c.cell, lane = i,
				seconds = secs})
		if lane_crystals_left() == 0 and crystals[3].is_alive():
			# All three are down and the centre is open: the rebuilds hold still while
			# she is at it, so a fixed rebuild time cannot keep the fight going for ever.
			continue
		rebuilding[i] = float(rebuilding[i]) - CombatSim.TICK
		if float(rebuilding[i]) <= 0.0 and _restore_crystal(i):
			rebuilding.erase(i)


func _restore_crystal(i: int) -> bool:
	var c := crystals[i]
	var cell: Vector2i = CRYSTAL_CELLS[i]
	if not sim.board.is_empty(cell):
		# Somebody is standing on its spot: it waits until they move.
		return false
	if not sim.board.force_place(c, cell):
		return false
	c.state = UnitInstance.State.IDLE
	# Its rebuild is done, however it was brought back: the next break starts a new one.
	rebuilding.erase(i)
	c.target = null
	c.shield = 0.0
	# The rebuild time is fixed, so it comes back weaker every time instead: each
	# rebuild at `crystal_rebuild_decay` of the last one's health. Without that the
	# three could be rebuilt faster than she can break them and the fight never ends.
	var again := maxi(int(times_broken.get(i, 1)) - 1, 0)
	var frac := data.crystal_rebuild_fraction
	if data.crystal_rebuild_decay > 0.0:
		frac *= pow(data.crystal_rebuild_decay, again)
	c.current_hp = c.stat(StatModifier.Stat.MAX_HP) * clampf(frac, 0.05, 1.0)
	# The view put its body away when it broke; a "summon" brings one back.
	sim._emit("summon", {uid = c.uid, owner_uid = -1, team = c.team, cell = cell,
		unit_id = c.data.id, tier = 1, hp = c.current_hp,
		max_hp = c.stat(StatModifier.Stat.MAX_HP), has_ability = false, permanent = true,
		wave = true, restored = true})
	sim._emit("crystal_restored", {uid = c.uid, cell = cell, lane = i, hp = c.current_hp})
	return true


func minion_target(u: UnitInstance) -> UnitInstance:
	## What one of her summons fights. Never a crystal — those are hers alone to break.
	## Most go for the nearest of the army; a Headhunter for its highest tier, wherever
	## it stands; a Berserker for the thickest knot.
	var how := int(_targeting.get(u.uid, BossMinion.Targeting.NEAREST))
	if how == BossMinion.Targeting.TOP_TIER:
		var prey: UnitInstance = null
		for v in sim._units:
			if not v.is_alive() or v.team != player_team() or v.structure or v.is_hidden():
				continue
			if prey == null or v.data.tier > prey.data.tier or (v.data.tier == prey.data.tier
					and BoardModel.tile_distance(u.cell, v.cell) < BoardModel.tile_distance(u.cell, prey.cell)):
				prey = v
		if prey != null:
			return prey
	elif how == BossMinion.Targeting.RANGED:
		var shooter: UnitInstance = null
		var best_d := 1 << 30
		for v in sim._units:
			if not v.is_alive() or v.team != player_team() or v.structure or v.is_hidden():
				continue
			if not v.is_ranged():
				continue
			var d := BoardModel.tile_distance(u.cell, v.cell)
			if d < best_d:
				shooter = v
				best_d = d
		if shooter != null:
			return shooter
	elif how == BossMinion.Targeting.CROWD:
		var knot := _thickest_anywhere()
		if knot != NO_AIM:
			var at_knot := sim.board.unit_at(knot)
			if at_knot != null and at_knot.is_alive():
				return at_knot
	var best: UnitInstance = null
	var best_d := 1 << 30
	for v in sim._units:
		if not v.is_alive() or v.team != player_team() or v.structure or v.is_hidden():
			continue
		var d := BoardModel.tile_distance(u.cell, v.cell)
		if d < best_d or (d == best_d and best != null and v.uid < best.uid):
			best = v
			best_d = d
	return best


# --- Souls, solitude ----------------------------------------------------------

func soul_kills(killer_uid: int, victim: UnitInstance) -> bool:
	## Only her BIG attacks take souls — the ones she winds up first, and the
	## executions they carry. What they kill stays dead: no Revenant's second wind,
	## and no Vigil raises it. Her ordinary swings, her quick moves and her summons
	## kill the ordinary way, and those can still come back.
	if victim == null or victim.team != player_team():
		return false
	if killer_uid == boss.uid:
		return _soul_blow
	# And the few summons that take souls too (the Headhunter).
	return _soul_takers.has(killer_uid)


## True while one of her big (wound-up) attacks is landing, burning included.
var _soul_blow := false
## uids of her summons whose kills take souls.
var _soul_takers: Dictionary = {}


## Paragons are empowered only with no other Paragon within this many tiles, and a
## Pariah strikes hardest with no ally near it at all — both re-read all fight long,
## since in this mode the army never stands still at an opening bell.
const PARAGON_SPACE := 3
var _empower_mods: Dictionary = {}
## uid -> seconds before a unit may step away again to find its solitude.
var _solitude_cd: Dictionary = {}


func wants_solitude(u: UnitInstance) -> bool:
	return u.team == player_team() and (u.data.alone_hp_damage > 0.0 or u.data.solo_empower)


func solitude_crowding(u: UnitInstance, at: Vector2i) -> int:
	## How badly `at` spoils this unit's solitude: allies too close for a Pariah,
	## other Paragons too close for a Paragon. 0 is alone.
	var n := 0
	for o in sim._units:
		if o == u or o.team != u.team or not o.is_alive() or o.structure:
			continue
		var d := BoardModel.box_distance(o.cell, at)
		if u.data.solo_empower:
			if o.data.id == u.data.id and d <= PARAGON_SPACE:
				n += PARAGON_SPACE + 1 - d
		elif d <= CombatSim.ISOLATION_RADIUS:
			n += 1
	return n


func _tick_solitude() -> void:
	for u in sim._units:
		if not u.is_alive() or not wants_solitude(u):
			continue
		if _solitude_cd.has(u.uid):
			_solitude_cd[u.uid] = maxf(float(_solitude_cd[u.uid]) - CombatSim.TICK, 0.0)
		var alone := solitude_crowding(u, u.cell) == 0
		if u.data.alone_hp_damage > 0.0 and _tick_pariah_charge(u, alone):
			continue
		if u.data.alone_hp_damage > 0.0 and alone != u.isolated:
			u.isolated = alone
			sim._emit("isolated" if alone else "crowded", {uid = u.uid, cell = u.cell})
		if u.data.solo_empower and alone != u.empowered:
			_set_empowered(u, alone)


## The Pariah's charge: alone for PARIAH_CHARGE_AFTER seconds, it stops looking for
## room and charges into the fight for PARIAH_CHARGE_SECONDS — faster on its feet and
## keeping its isolated strength however crowded it gets — then looks for room again.
const PARIAH_CHARGE_AFTER := 2.0
const PARIAH_CHARGE_SECONDS := 10.0
const PARIAH_CHARGE_SPEED := 0.4
var _alone_for: Dictionary = {}
var _charge_left: Dictionary = {}
var _charge_mods: Dictionary = {}


func is_pariah_charging(u: UnitInstance) -> bool:
	return u != null and float(_charge_left.get(u.uid, 0.0)) > 0.0


func _tick_pariah_charge(u: UnitInstance, alone: bool) -> bool:
	var out := _pariah_charge_step(u, alone)
	_show_isolation(u)
	return out


## uid -> [fill, charging] last sent to the view, so the meter is only re-sent on a change.
var _iso_shown: Dictionary = {}


func isolation_meter(u: UnitInstance) -> float:
	## The Pariah's meter: building towards a charge (0..1), or the charge left (1..0).
	if is_pariah_charging(u):
		return clampf(float(_charge_left[u.uid]) / PARIAH_CHARGE_SECONDS, 0.0, 1.0)
	return clampf(float(_alone_for.get(u.uid, 0.0)) / PARIAH_CHARGE_AFTER, 0.0, 1.0)


func _show_isolation(u: UnitInstance) -> void:
	var fill := snappedf(isolation_meter(u), 0.1)
	var charging := is_pariah_charging(u)
	var had: Array = _iso_shown.get(u.uid, [-1.0, false])
	if is_equal_approx(float(had[0]), fill) and bool(had[1]) == charging:
		return
	_iso_shown[u.uid] = [fill, charging]
	sim._emit("isolation_meter", {uid = u.uid, cell = u.cell, fill = fill, charging = charging})


func _pariah_charge_step(u: UnitInstance, alone: bool) -> bool:
	## True while it is charging (its isolation is held on for it).
	if is_pariah_charging(u):
		_charge_left[u.uid] = float(_charge_left[u.uid]) - CombatSim.TICK
		if float(_charge_left[u.uid]) > 0.0:
			return true
		# The charge is spent: back to looking for room.
		_charge_left.erase(u.uid)
		_alone_for[u.uid] = 0.0
		for m in _charge_mods.get(u.uid, []):
			u.battle_modifiers.erase(m)
		_charge_mods.erase(u.uid)
		return false
	_alone_for[u.uid] = float(_alone_for.get(u.uid, 0.0)) + CombatSim.TICK if alone else 0.0
	if float(_alone_for[u.uid]) < PARIAH_CHARGE_AFTER:
		return false
	_charge_left[u.uid] = PARIAH_CHARGE_SECONDS
	var quick := StatModifier.make(StatModifier.Stat.MOVE_TIME, StatModifier.Mode.PERCENT,
		-PARIAH_CHARGE_SPEED)
	u.add_battle_modifier(quick)
	_charge_mods[u.uid] = [quick]
	if not u.isolated:
		u.isolated = true
		sim._emit("isolated", {uid = u.uid, cell = u.cell})
	sim._emit("pariah_charge", {uid = u.uid, cell = u.cell, seconds = PARIAH_CHARGE_SECONDS})
	return true


func _set_empowered(u: UnitInstance, on: bool) -> void:
	var frac := u.current_hp / maxf(u.stat(StatModifier.Stat.MAX_HP), 1.0)
	for m in _empower_mods.get(u.uid, []):
		u.battle_modifiers.erase(m)
	_empower_mods.erase(u.uid)
	u.empowered = on
	if on:
		var mods: Array[StatModifier] = []
		if u.data.empower_hp_mult > 1.0:
			mods.append(StatModifier.make(StatModifier.Stat.MAX_HP, StatModifier.Mode.PERCENT,
				u.data.empower_hp_mult - 1.0))
		if u.data.empower_damage_mult > 1.0:
			mods.append(StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT,
				u.data.empower_damage_mult - 1.0))
		if not is_equal_approx(u.data.empower_attack_speed_mult, 1.0):
			mods.append(StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT,
				maxf(u.data.empower_attack_speed_mult, 0.05) - 1.0))
		for m in mods:
			u.add_battle_modifier(m)
		_empower_mods[u.uid] = mods
	# Same share of health either way, so stepping in and out is not a heal.
	u.current_hp = maxf(frac * u.stat(StatModifier.Stat.MAX_HP), 1.0)
	sim._emit("empowered" if on else "unempowered", {uid = u.uid, cell = u.cell,
		hp = u.current_hp, max_hp = u.stat(StatModifier.Stat.MAX_HP)})


func seek_solitude(u: UnitInstance) -> bool:
	## A Pariah or Paragon crowded by its own side steps away to be alone — it
	## goes looking for the room its power needs. One step at a time, at most once a
	## second, and only to a tile that is less crowded; ties go towards its target.
	if not wants_solitude(u) or not u.can_move_now():
		return false
	if is_pariah_charging(u):
		# Charging: it is going for the fight, not for room.
		return false
	if float(_solitude_cd.get(u.uid, 0.0)) > 0.0:
		return false
	var here := solitude_crowding(u, u.cell)
	if here == 0:
		return false
	var best := u.cell
	var best_n := here
	var best_d := 1 << 30
	for off in sim._neighbour_offsets():
		var c: Vector2i = u.cell + off
		if not sim.board.in_bounds(c) or not sim.board.is_empty(c) or BoardModel.is_blocked(c):
			continue
		if BoardModel.blocks_between(u.cell, c) or not BoardModel.can_climb(u.cell, c):
			continue
		var n := solitude_crowding(u, c)
		var d := BoardModel.tile_distance(c, u.target.cell) if u.target != null else 0
		if n < best_n or (n == best_n and n < here and d < best_d):
			best = c
			best_n = n
			best_d = d
	if best == u.cell:
		return false
	_solitude_cd[u.uid] = 1.0
	return sim._step_to(u, best)
