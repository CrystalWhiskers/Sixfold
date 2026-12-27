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


func on_hit(source: UnitInstance, victim: UnitInstance, total: float, landed: float) -> void:
	if _busy or source == null or victim == null or source == victim or total <= 0.0:
		return
	_busy = true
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
