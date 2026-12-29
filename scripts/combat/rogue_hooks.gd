class_name RogueHooks
extends RefCounted

## The Roguelike mode's traits, played out in a fight. Attached to a CombatSim as
## `sim.rogue`; the sim calls on_hit after every blow lands, on_death when a unit
## falls, start once the fight is set up and tick once a tick. Without it (every
## ordinary battle) none of this runs.
##
## A unit's traits live in `traits`, keyed by uid, so the sim itself never needs to
## know a trait exists.

const BURN_SHARE := 0.4
const BURN_SECONDS := 3.0
const CHAIN_SHARE := 0.5
const CHAIN_RANGE := 2
const LIFESTEAL_SHARE := 0.3
const EXPLODE_SHARE := 0.6
const SPLIT_HP := 0.5
const RALLY_BOOST := 0.3
const RALLY_RANGE := 2
const THORNS_SHARE := 0.25
const REGEN_PER_SECOND := 0.03
const AURA_BOOST := 0.2

var sim: CombatSim = null
## uid -> Array[StringName]
var traits: Dictionary = {}
## Burns in progress: {victim, source, dps, left}
var _burns: Array[Dictionary] = []
## Units that have already risen once this fight (Hydra).
var _risen: Dictionary = {}
## True while this script is itself dealing damage, so a chain hit does not chain,
## thorns do not bounce back and forth, and a burn tick does not start a new burn.
var _busy := false


func has(u: UnitInstance, t: StringName) -> bool:
	return u != null and (traits.get(u.uid, []) as Array).has(t)


func start() -> void:
	## Once the fight is set up: Warcry's opening boost.
	for u in sim._units:
		if not has(u, &"aura") or not u.is_alive():
			continue
		for v in sim.board.units_in_box(u.cell, 1, u.team):
			if v == u or not v.is_alive() or v.structure:
				continue
			v.add_battle_modifier(StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, AURA_BOOST))
			v.add_battle_modifier(StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, AURA_BOOST))
		_proc(u, "WARCRY", Color(0.95, 0.80, 0.35))


func on_hit(source: UnitInstance, victim: UnitInstance, total: float, landed: float, is_spell := false) -> void:
	if _busy or source == null or victim == null or source == victim or total <= 0.0:
		return
	_busy = true
	_on_hit_status(source, victim, total, is_spell)
	if has(source, &"burn") and victim.is_alive():
		_burns.append({victim = victim, source = source, dps = total * BURN_SHARE / BURN_SECONDS, left = BURN_SECONDS})
	if has(source, &"chain"):
		var best: UnitInstance = null
		var best_d := 1 << 20
		for v in sim.board.units_in_box(victim.cell, CHAIN_RANGE, victim.team):
			if v == victim or not v.is_alive() or v.structure:
				continue
			var d := BoardModel.tile_distance(victim.cell, v.cell)
			if d < best_d:
				best = v
				best_d = d
		if best != null:
			sim._emit("beam", {uid = source.uid, cells = [victim.cell, best.cell], washed = []})
			sim._damage(best, total * CHAIN_SHARE, source, true)
	if has(source, &"lifesteal") and source.is_alive() and landed > 0.0:
		var before := source.current_hp
		source.heal(landed * LIFESTEAL_SHARE)
		if source.current_hp > before:
			sim._emit("heal", {uid = source.uid, amount = source.current_hp - before, hp = source.current_hp,
				cell = source.cell})
	if has(victim, &"thorns") and source.is_alive():
		sim._damage(source, total * THORNS_SHARE, victim, true)
	_busy = false


func on_death(victim: UnitInstance) -> bool:
	## True when the unit got back up (Hydra), so the death is cancelled.
	if victim == null:
		return false
	if has(victim, &"explode"):
		_busy = true
		var blast := victim.stat(StatModifier.Stat.MAX_HP) * EXPLODE_SHARE
		var cells: Array[Vector2i] = []
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var c := victim.cell + Vector2i(dx, dy)
				if sim.board.in_bounds(c):
					cells.append(c)
		for v in sim.board.units_in_box(victim.cell, 1, BoardModel.enemy_of(victim.team)):
			if v.is_alive():
				sim._damage(v, blast, victim, true)
		sim._emit("fuse_blast", {uid = victim.uid, cell = victim.cell, cells = cells, damage = blast, diamond = false})
		_proc(victim, "VOLATILE!", Color(1.0, 0.55, 0.15))
		_busy = false
	if has(victim, &"rally"):
		for v in sim._units:
			if v.is_alive() and v.team == victim.team and not v.structure \
					and BoardModel.tile_distance(v.cell, victim.cell) <= RALLY_RANGE:
				v.add_battle_modifier(StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, RALLY_BOOST))
				_proc(v, "LAST STAND", Color(0.90, 0.90, 1.0))
	if has(victim, &"split") and not _risen.has(victim.uid):
		_risen[victim.uid] = true
		var home := victim.cell
		if not sim.board.is_empty(home):
			home = sim._any_free_cell(home, Vector2i(-1, -1))
		if sim.board.in_bounds(home) and sim.board.force_place(victim, home):
			sim._restore(victim, home, SPLIT_HP)
			_proc(victim, "HYDRA!", Color(0.40, 0.85, 0.55))
			return true
	return false


func tick() -> void:
	var dt := CombatSim.TICK
	_tick_commands(dt)
	_tick_chills(dt)
	_tick_vision(dt)
	var i := _burns.size() - 1
	while i >= 0:
		var b: Dictionary = _burns[i]
		var v: UnitInstance = b.victim
		b.left = float(b.left) - dt
		if v.is_alive():
			_busy = true
			sim._damage(v, float(b.dps) * dt, b.source, true, false, false)
			_busy = false
		if float(b.left) <= 0.0 or not v.is_alive():
			_burns.remove_at(i)
		i -= 1
	for u in sim._units:
		if u.is_alive() and has(u, &"regen"):
			u.heal(u.stat(StatModifier.Stat.MAX_HP) * REGEN_PER_SECOND * dt)


func _proc(u: UnitInstance, text: String, color: Color) -> void:
	sim._emit("rogue_proc", {uid = u.uid, cell = u.cell, text = text, color = color})


# --- Boss level controls ---------------------------------------------------------
#
# On the boss level the fight runs live and the player gives orders. Everything is
# on the simulation's clock, so an order lands on the very next tick.

const ORDER_FREE := "free"
const ORDER_HOLD := "hold"
const ORDER_CHARGE := "charge"
const CHARGE_MOVE := -0.35
const CHARGE_DAMAGE := 0.15

const COMMANDS := {
	&"rally": {name = "Rally", cooldown = 40.0, seconds = 6.0, boost = 0.5,
		note = "Your whole army rages: +50% attack and attack speed for 6 seconds."},
	&"bulwark": {name = "Bulwark", cooldown = 35.0, seconds = 3.0,
		note = "Nothing can hurt your army for 3 seconds."},
}

## The side taking orders (the player's), or -1 when nobody is.
var commander_team := -1
var order := ORDER_FREE
var focus: UnitInstance = null
var _ready_at: Dictionary = {}
var _rally_left := 0.0
var bulwark_left := 0.0
var _rally_mods: Array[StatModifier] = []
var _charge_mods: Array[StatModifier] = []


func _elapsed() -> float:
	return sim.elapsed if sim != null else 0.0


func set_focus(u: UnitInstance) -> bool:
	## Every unit of yours goes for this enemy while it lives.
	if u == null or not u.is_alive() or u.team == commander_team:
		return false
	focus = u
	_proc(u, "FOCUS", Color(1.0, 0.85, 0.30))
	return true


func clear_focus() -> void:
	focus = null


func forced_target(u: UnitInstance) -> UnitInstance:
	if u.team != commander_team or focus == null:
		return null
	if not focus.is_alive():
		focus = null
		return null
	return focus


func set_order(o: String) -> void:
	## Hold: nobody of yours takes a step, they fight what reaches them. Charge:
	## faster, a little harder-hitting, and nobody backs off to keep their range.
	if o == order:
		return
	_clear_charge()
	order = o
	if o == ORDER_CHARGE:
		for u in sim._units:
			if u.team == commander_team and u.is_alive() and not u.structure:
				var mv := StatModifier.make(StatModifier.Stat.MOVE_TIME, StatModifier.Mode.PERCENT, CHARGE_MOVE)
				var dm := StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, CHARGE_DAMAGE)
				u.add_battle_modifier(mv)
				u.add_battle_modifier(dm)
				_charge_mods.append(mv)
				_charge_mods.append(dm)
	sim._emit("rogue_order", {order = o})


func _clear_charge() -> void:
	if _charge_mods.is_empty():
		return
	for u in sim._units:
		for m in _charge_mods:
			u.battle_modifiers.erase(m)
	_charge_mods.clear()


func holding(u: UnitInstance) -> bool:
	return order == ORDER_HOLD and u.team == commander_team


func charging(u: UnitInstance) -> bool:
	return order == ORDER_CHARGE and u.team == commander_team


func command_cooldown_left(id: StringName) -> float:
	return maxf(float(_ready_at.get(id, 0.0)) - _elapsed(), 0.0)


func use_command(id: StringName) -> bool:
	if commander_team < 0 or not COMMANDS.has(id) or command_cooldown_left(id) > 0.0 or sim.is_finished():
		return false
	var c: Dictionary = COMMANDS[id]
	_ready_at[id] = _elapsed() + float(c.cooldown)
	match id:
		&"rally":
			_end_rally()
			_rally_left = float(c.seconds)
			for u in sim._units:
				if u.team == commander_team and u.is_alive() and not u.structure:
					for st in [StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Stat.ATTACK_SPEED]:
						var m := StatModifier.make(st, StatModifier.Mode.PERCENT, float(c.boost))
						u.add_battle_modifier(m)
						_rally_mods.append(m)
		&"bulwark":
			bulwark_left = float(c.seconds)
	sim._emit("commander", {command = String(id), name = c.name, seconds = float(c.seconds),
		cooldown = float(c.cooldown), cell = Vector2i.ZERO})
	return true


func _end_rally() -> void:
	for u in sim._units:
		for m in _rally_mods:
			u.battle_modifiers.erase(m)
	_rally_mods.clear()
	_rally_left = 0.0


func shape_damage(total: float, victim: UnitInstance, source: UnitInstance = null, is_spell := false) -> float:
	if bulwark_left > 0.0 and victim.team == commander_team:
		return 0.0
	if has(victim, &"mirror") and is_projectile(source, victim, is_spell):
		total *= 1.0 - MIRROR_BLOCK
	return _status_damage(total, victim, source)


func _tick_commands(dt: float) -> void:
	if _rally_left > 0.0:
		_rally_left -= dt
		if _rally_left <= 0.0:
			_end_rally()
	if bulwark_left > 0.0:
		bulwark_left = maxf(bulwark_left - dt, 0.0)


# --- Freeze, chill, stun, reflect, and the relics that feed off them ----------------

const FREEZE_CHANCE := 0.2
const FREEZE_SECONDS := 1.0
const STUN_CHANCE := 0.2
const STUN_SECONDS := 0.8
const CHILL_SPEED := -0.3
const CHILL_SECONDS := 3.0
const MIRROR_BLOCK := 0.5
const MIRROR_RETURN := 0.6

## team -> summed relic effects (frozen_bonus, stunned_bonus, chilled_bonus, hold_bonus)
var relic_flags: Dictionary = {}
## uid -> {unit, mod, left}
var _chills: Dictionary = {}


func set_relics(team: int, ids: Array) -> void:
	var sum := {}
	for id in ids:
		var f: Dictionary = RogueContent.RELICS.get(id, {}).get("flags", {})
		for k in f:
			sum[k] = float(sum.get(k, 0.0)) + float(f[k])
	relic_flags[team] = sum


func flag(team: int, key: String) -> float:
	return float((relic_flags.get(team, {}) as Dictionary).get(key, 0.0))


func hold_mult(team: int) -> float:
	## How much longer this side's freezes and stuns last.
	return 1.0 + flag(team, "hold_bonus")


func is_chilled(u: UnitInstance) -> bool:
	return u != null and _chills.has(u.uid)


static func is_projectile(source: UnitInstance, victim: UnitInstance, is_spell: bool) -> bool:
	## A basic attack fired from range: an arrow, a bolt, a shell. Abilities and
	## anything swung from the next tile are not.
	return source != null and not is_spell and source.data.attack_type != UnitData.AttackType.MELEE \
		and not BoardModel.is_beside(source.cell, victim.cell)


func _status_damage(total: float, victim: UnitInstance, source: UnitInstance) -> float:
	if source == null:
		return total
	var m := 1.0
	if victim.is_frozen():
		m += flag(source.team, "frozen_bonus")
	if victim.is_stunned():
		m += flag(source.team, "stunned_bonus")
	if is_chilled(victim):
		m += flag(source.team, "chilled_bonus")
	return total * m


func _on_hit_status(source: UnitInstance, victim: UnitInstance, total: float, is_spell: bool) -> void:
	if not victim.is_alive():
		return
	if has(source, &"frostbite") and not victim.is_frozen() and sim.rng.randf() < FREEZE_CHANCE:
		var secs := FREEZE_SECONDS * victim.hold_scale * hold_mult(source.team)
		victim.frozen_left = maxf(victim.frozen_left, secs)
		victim.state = UnitInstance.State.IDLE
		victim.state_timer = 0.0
		sim._emit("freeze", {uid = victim.uid, cell = victim.cell, seconds = secs, amp = victim.frozen_amp})
	if has(source, &"concussive") and not victim.is_stunned() and sim.rng.randf() < STUN_CHANCE:
		var s2 := STUN_SECONDS * victim.hold_scale * hold_mult(source.team)
		victim.stun_left = maxf(victim.stun_left, s2)
		victim.state = UnitInstance.State.IDLE
		victim.state_timer = 0.0
		sim._emit("stun", {uid = victim.uid, cell = victim.cell, seconds = s2})
	if has(source, &"chill"):
		if _chills.has(victim.uid):
			_chills[victim.uid].left = CHILL_SECONDS
		else:
			var m := StatModifier.make(StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, CHILL_SPEED)
			victim.add_battle_modifier(m)
			_chills[victim.uid] = {unit = victim, mod = m, left = CHILL_SECONDS}
			_proc(victim, "CHILLED", Color(0.60, 0.85, 1.0))
	if has(victim, &"mirror") and source.is_alive() and is_projectile(source, victim, is_spell):
		sim._emit("beam", {uid = victim.uid, cells = [victim.cell, source.cell], washed = []})
		sim._damage(source, total * MIRROR_RETURN, victim, true, false, false)


func _tick_chills(dt: float) -> void:
	for uid in _chills.keys():
		var c: Dictionary = _chills[uid]
		c.left = float(c.left) - dt
		var u: UnitInstance = c.unit
		if float(c.left) <= 0.0 or not u.is_alive():
			u.battle_modifiers.erase(c.mod)
			_chills.erase(uid)


# --- Vision ------------------------------------------------------------------------
#
# On the Roguelike map you only fight what your side can see. A unit sees as far as
# its sight range (two tiles further from high ground), walls block the view, and a
# unit standing in brush cannot be seen at all unless an enemy is right beside it.
# A unit can still WALK toward an enemy it cannot see — scouting — but it cannot
# shoot one, and it picks a visible target over a hidden one.

const HIGH_SIGHT := 2
const VISION_EVENT_EVERY := 0.5

var vision := false
var brush: Dictionary = {}
var _seen_cache: Dictionary = {}
var _seen_tick := -1
var _vision_clock := 0.0


static func sight_of(u: UnitInstance) -> int:
	return u.data.sight_range + (HIGH_SIGHT if BoardModel.is_high(u.cell) else 0)


static func can_see(viewer: UnitInstance, cell: Vector2i, hidden_in_brush: bool) -> bool:
	var d := BoardModel.tile_distance(viewer.cell, cell)
	if hidden_in_brush:
		return d <= 1
	return d <= sight_of(viewer) and BoardModel.line_of_fire(viewer.cell, cell, viewer.team)


static func team_sees(units: Array, team: int, cell: Vector2i, in_brush: bool) -> bool:
	for v in units:
		if v.team == team and v.is_alive() and not v.structure and can_see(v, cell, in_brush):
			return true
	return false


func sees(team: int, target: UnitInstance) -> bool:
	## Whether `team` can see `target` this tick. Always true with vision off.
	if not vision or target == null:
		return true
	if target.team == team:
		return true
	var tick := roundi(_elapsed() / CombatSim.TICK)
	if tick != _seen_tick:
		_seen_tick = tick
		_seen_cache.clear()
	var key := target.uid * 4 + team
	if not _seen_cache.has(key):
		_seen_cache[key] = team_sees(sim._units, team, target.cell, brush.has(target.cell))
	return _seen_cache[key]


func visible_target(u: UnitInstance) -> UnitInstance:
	## The nearest enemy this unit's side can see, or null for none.
	if not vision:
		return null
	var best: UnitInstance = null
	var best_d := 1 << 20
	for v in sim._units:
		if v.team == u.team or not v.is_alive() or v.structure or v.is_riding():
			continue
		if not sees(u.team, v):
			continue
		var d := BoardModel.tile_distance(u.cell, v.cell)
		if d < best_d:
			best = v
			best_d = d
	return best


static func seen_cells(units: Array, team: int, brush_cells: Dictionary) -> Array[Vector2i]:
	## Every tile `team` can see right now: what the fog of war leaves clear.
	var out: Array[Vector2i] = []
	for y in BoardModel.HEIGHT:
		for x in BoardModel.WIDTH:
			var c := Vector2i(x, y)
			if team_sees(units, team, c, brush_cells.has(c)):
				out.append(c)
	return out


func _tick_vision(dt: float) -> void:
	## Tells the screen what the player can see, twice a second.
	if not vision or commander_team_view < 0:
		return
	_vision_clock -= dt
	if _vision_clock > 0.0:
		return
	_vision_clock = VISION_EVENT_EVERY
	var hidden: Array[int] = []
	for v in sim._units:
		if v.team != commander_team_view and v.is_alive() and not sees(commander_team_view, v):
			hidden.append(v.uid)
	sim._emit("vision", {team = commander_team_view,
		cells = seen_cells(sim._units, commander_team_view, brush), hidden = hidden})


## Whose view the screen shows (the player's), for the fog of war. -1 for none.
var commander_team_view := -1
