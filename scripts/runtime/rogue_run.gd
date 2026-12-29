class_name RogueRun
extends RefCounted

## One Roguelike run: the levels, your formation, your relics, cash and lives. Pure
## state and rules, so the tests can play a run without a screen. The screen is
## scripts/view/rogue_main.gd.

const PLAYER := BoardModel.TEAM_B
const ENEMY := BoardModel.TEAM_A

## The run, level by level.
const LEVELS: Array[String] = [
	"battle", "battle", "battle", "shop", "elite",
	"battle", "battle", "shop", "elite",
	"battle", "shop", "boss",
]
const START_LIVES := 3
const START_CASH := 5
const START_UNITS: Array[StringName] = [&"warden", &"archer", &"lancer"]
## The opening draft: pick this many from DRAFT_SIZE choices. Your loadout does
## not matter here; the run is built from what you pick.
const DRAFT_PICKS := 3
const DRAFT_SIZE := 6
const MAX_TRAITS := 3
const REROLL_COST := 2
## How often a special unit, or a trait on an ordinary one, turns up.
const SPECIAL_CHANCE := 0.12
const ELITE_SPECIAL_CHANCE := 0.25
const SHOP_SPECIAL_CHANCE := 0.15
const TRAIT_CHANCE := 0.12
## A dangerous fight: you choose it before a battle or elite. The enemy is bigger
## and every one of them has a trait; win and the cash is doubled and the loot is
## better (Epic or Legendary traits, more specials); lose and it costs two lives.
const DANGER_EXTRA := 2
const DANGER_LIVES := 2

## The ordinary units a run recruits from.
const ROSTER: Array[StringName] = [
	&"warden", &"archer", &"lancer", &"reaver", &"breaker", &"vexer", &"aegis",
	&"herald", &"culverin", &"colossus", &"grappler", &"hospitaller", &"bannerman",
	&"starcaller", &"assassin", &"swordman", &"siren", &"pyre",
]

## The boss level's warlord: a unit made huge, with an escort.
const BOSS_UNIT := &"tyrant"
const BOSS_TIER := 5
const BOSS_HP_MULT := 4.0
const BOSS_DMG_MULT := 1.6

var lives := START_LIVES
var cash := START_CASH
var level := 0
## Your formation: {id, tier, cell, traits}
var roster: Array[Dictionary] = []
var relics: Array[StringName] = []
var shop: Array[Dictionary] = []
var rewards: Array[Dictionary] = []
## The opening draft still on offer, and how many picks are left.
var draft: Array[Dictionary] = []
var draft_left := 0
## Recipes found this run, by result id.
var found: Dictionary = {}
## This level is being fought as a dangerous encounter.
var danger := false
## The fight just finished was dangerous: its rewards are the better ones.
var last_danger := false
var won := false
var lost := false
var rng := RandomNumberGenerator.new()
var _seed := 0


func start(seed_value: int) -> void:
	RogueMap.apply()
	_seed = seed_value
	rng.seed = seed_value
	lives = START_LIVES
	cash = START_CASH
	level = 0
	roster.clear()
	relics.clear()
	shop.clear()
	rewards.clear()
	found.clear()
	won = false
	lost = false
	roll_draft()


func roll_draft() -> void:
	## Six units to start the run with, one of them special; you take three.
	draft.clear()
	draft_left = DRAFT_PICKS
	var pool := ROSTER.duplicate()
	for i in DRAFT_SIZE - 1:
		var id: StringName = pool.pop_at(rng.randi_range(0, pool.size() - 1))
		draft.append({kind = "unit", id = id, tier = 1, traits = [], price = 0})
	var sp := RogueContent.findable_specials()
	draft.append({kind = "unit", id = sp[rng.randi_range(0, sp.size() - 1)], tier = 1, traits = [], price = 0})


func take_draft(i: int) -> bool:
	if draft_left <= 0 or i < 0 or i >= draft.size():
		return false
	var o: Dictionary = draft[i]
	add_unit(o.id, 1, o.traits)
	draft.remove_at(i)
	draft_left -= 1
	if draft_left <= 0:
		draft.clear()
	return true


func drafting() -> bool:
	return draft_left > 0


func quick_start() -> void:
	## Skip the draft with the default three (the tests use this).
	draft.clear()
	draft_left = 0
	for id in START_UNITS:
		add_unit(id, 1, [])


func node() -> String:
	return LEVELS[clampi(level, 0, LEVELS.size() - 1)]


func is_over() -> bool:
	return won or lost


func cap() -> int:
	## How many units the formation may hold: it grows as the run goes on.
	return mini(4 + level, BoardModel.new().deploy_cells(PLAYER).size())


func level_name(i := -1) -> String:
	var n := LEVELS[clampi(level if i < 0 else i, 0, LEVELS.size() - 1)]
	match n:
		"elite": return "Elite"
		"shop": return "Shop"
		"boss": return "Boss"
	return "Battle"


# --- Formation -------------------------------------------------------------------

func free_cell() -> Vector2i:
	var taken := {}
	for e in roster:
		taken[e.cell] = true
	# From the middle of your half outward, so a new unit lands where the fighting
	# will be rather than in a far corner.
	var cells := BoardModel.new().deploy_cells(PLAYER)
	var mid := BoardModel.HEIGHT - 1 - BoardModel.HEIGHT / 4
	cells.sort_custom(func(a, b): return absi(a.y - mid) * 20 + absi(a.x * 2 - BoardModel.WIDTH) < absi(b.y - mid) * 20 + absi(b.x * 2 - BoardModel.WIDTH))
	for c in cells:
		if not taken.has(c) and not BoardModel.is_high(c):
			return c
	return Vector2i(-1, -1)


func index_at(cell: Vector2i) -> int:
	for i in roster.size():
		if roster[i].cell == cell:
			return i
	return -1


func add_unit(id: StringName, tier: int, traits: Array) -> bool:
	if roster.size() >= cap():
		return false
	var c := free_cell()
	if c.x < 0:
		return false
	var t: Array = []
	for x in RogueContent.special_traits(id):
		t.append(x)
	for x in traits:
		if not t.has(x) and t.size() < MAX_TRAITS:
			t.append(x)
	roster.append({id = id, tier = tier, cell = c, traits = t})
	return true


func move_unit(from: Vector2i, to: Vector2i) -> String:
	## A drag on the formation: onto an empty tile moves, onto a twin merges, onto
	## anything else swaps. Returns what happened, for the status line.
	var a := index_at(from)
	if a < 0 or from == to:
		return ""
	if not BoardModel.new().can_deploy(PLAYER, to):
		return ""
	var b := index_at(to)
	if b < 0:
		roster[a].cell = to
		return "moved"
	var out := merge_result(roster[a], roster[b])
	if not out.is_empty():
		merge(a, b)
		return "merged"
	roster[a].cell = to
	roster[b].cell = from
	return "swapped"


func merge_result(a: Dictionary, b: Dictionary) -> Dictionary:
	## What two units become when merged, or {} when they cannot be. Twins go up a
	## tier; two specials with a recipe become the recipe's unit at the same tier.
	if int(a.tier) != int(b.tier):
		return {}
	var id := StringName()
	var tier := int(a.tier)
	if a.id == b.id:
		if RogueContent.unit_for(a.id, tier + 1) == null or RogueContent.unit_for(a.id, tier + 1).tier != tier + 1:
			return {}
		id = a.id
		tier += 1
	else:
		id = RogueContent.unit_recipe(a.id, b.id)
		if id == &"":
			return {}
	var t: Array = []
	for x in RogueContent.special_traits(id):
		t.append(x)
	for x in a.traits + b.traits:
		if not t.has(x) and t.size() < MAX_TRAITS:
			t.append(x)
	return {id = id, tier = tier, traits = t}


func merge(a: int, b: int) -> void:
	## Merge roster[a] into roster[b]: the result stands where b stood.
	var out := merge_result(roster[a], roster[b])
	if out.is_empty():
		return
	if roster[a].id != roster[b].id:
		found[out.id] = true
	out.cell = roster[b].cell
	roster[b] = out
	roster.remove_at(a)


func sell_value(e: Dictionary) -> int:
	return unit_price(e.id, int(e.tier)) / 2


func sell(cell: Vector2i) -> int:
	var i := index_at(cell)
	if i < 0 or roster.size() <= 1:
		return 0
	var v := sell_value(roster[i])
	cash += v
	roster.remove_at(i)
	return v


static func unit_price(id: StringName, tier: int) -> int:
	var base := 6 if RogueContent.is_special(id) else 3
	return base * (1 << (tier - 1))


# --- Relics ----------------------------------------------------------------------

func add_relic(id: StringName) -> void:
	relics.append(id)


func relic_combos() -> Array:
	## Every pair of relics you own that a recipe turns into something better.
	var out: Array = []
	for r in RogueContent.RELIC_RECIPES:
		if relics.has(r[0]) and relics.has(r[1]):
			out.append(r)
	return out


func combine_relics(a: StringName, b: StringName) -> StringName:
	var out := RogueContent.relic_recipe(a, b)
	if out == &"" or not relics.has(a) or not relics.has(b):
		return &""
	relics.erase(a)
	relics.erase(b)
	relics.append(out)
	found[out] = true
	return out


# --- Offers: rewards and the shop ---------------------------------------------------

func _unit_offer(special_chance: float, min_rank := 0) -> Dictionary:
	var tier := offer_tier(special_chance > 0.5 or min_rank > 0)
	if rng.randf() < special_chance:
		var sp := RogueContent.findable_specials()
		var id: StringName = sp[rng.randi_range(0, sp.size() - 1)]
		return {kind = "unit", id = id, tier = tier, traits = [], price = unit_price(id, tier)}
	var oid: StringName = ROSTER[rng.randi_range(0, ROSTER.size() - 1)]
	var traits: Array = []
	# Traits are a find, not the norm: about one ordinary unit in eight has one,
	# and the rarer the trait the rarer the find. A dangerous fight's loot always
	# has one, Epic or better.
	if min_rank > 0 or rng.randf() < TRAIT_CHANCE:
		traits.append(RogueContent.roll_trait(rng, min_rank))
	var price := unit_price(oid, tier) + (2 if not traits.is_empty() else 0)
	return {kind = "unit", id = oid, tier = tier, traits = traits, price = price}


func offer_tier(elite := false) -> int:
	## Units on offer come in different tiers: mostly low early, higher as the run
	## goes on, and a tier more after an elite.
	var top := 1 + level / 3 + (1 if elite else 0)
	var tier := 1
	while tier < top and rng.randf() < 0.55:
		tier += 1
	return tier


func _relic_offer(taken: Array) -> Dictionary:
	var pool: Array = []
	for id in RogueContent.buyable_relics():
		if not relics.has(id) and not taken.has(id):
			pool.append(id)
	if pool.is_empty():
		return {}
	var id: StringName = pool[rng.randi_range(0, pool.size() - 1)]
	return {kind = "relic", id = id, price = int(RogueContent.RELICS[id].price)}


func roll_rewards() -> Array[Dictionary]:
	## Pick one of three after a win. Elites and the boss offer more specials.
	rewards.clear()
	var special := ELITE_SPECIAL_CHANCE if node() == "elite" else SPECIAL_CHANCE
	var min_rank := 0
	if last_danger:
		special = 0.5
		min_rank = 2
	last_danger = false
	var taken: Array = []
	for i in 3:
		var o := {}
		if i == 2 or rng.randf() < 0.25:
			o = _relic_offer(taken)
		if o.is_empty():
			o = _unit_offer(special, min_rank)
		else:
			taken.append(o.id)
		rewards.append(o)
	return rewards


func take_reward(i: int) -> bool:
	if i < 0 or i >= rewards.size():
		return false
	var o: Dictionary = rewards[i]
	if o.kind == "relic":
		add_relic(o.id)
	elif not add_unit(o.id, int(o.tier), o.traits):
		# No room: it is sold on the spot instead.
		cash += unit_price(o.id, int(o.tier)) / 2
	rewards.clear()
	return true


func roll_shop() -> Array[Dictionary]:
	shop.clear()
	var taken: Array = []
	for i in 3:
		shop.append(_unit_offer(SHOP_SPECIAL_CHANCE))
	for i in 2:
		var o := _relic_offer(taken)
		if not o.is_empty():
			taken.append(o.id)
			shop.append(o)
	return shop


func reroll_shop() -> bool:
	if cash < REROLL_COST:
		return false
	cash -= REROLL_COST
	roll_shop()
	return true


func buy(i: int) -> String:
	if i < 0 or i >= shop.size():
		return ""
	var o: Dictionary = shop[i]
	if cash < int(o.price):
		return "Not enough cash."
	if o.kind == "unit":
		if not add_unit(o.id, int(o.tier), o.traits):
			return "No room in the formation: merge or sell a unit first."
	else:
		add_relic(o.id)
	cash -= int(o.price)
	shop.remove_at(i)
	return "ok"


# --- Levels ------------------------------------------------------------------------

func finish_level(player_won: bool) -> void:
	## After a battle: cash, a life lost, the next level (the boss is fought again
	## until it falls or the run ends).
	var n := node()
	var was_danger := danger
	danger = false
	last_danger = was_danger
	if player_won:
		var pay := 3 + level / 2 + (3 if n == "elite" else 0)
		cash += pay * (2 if was_danger else 1)
		if n == "boss":
			won = true
			return
		level += 1
	else:
		lives -= DANGER_LIVES if was_danger else 1
		cash += 2
		if lives <= 0:
			lost = true
			return
		if n != "boss":
			level += 1


func can_risk() -> bool:
	return node() == "battle" or node() == "elite"


func leave_shop() -> void:
	level += 1


func enemy_army() -> Array[Dictionary]:
	## The enemy for this level, the same every time it is asked for.
	var r := RandomNumberGenerator.new()
	r.seed = _seed * 31 + level * 977 + 5
	var n := node()
	var out: Array[Dictionary] = []
	var count := mini(2 + int(level * 0.6), 12)
	var base_tier := 1 + level / 5
	if n == "elite":
		count += 1
	if danger:
		count += DANGER_EXTRA
		base_tier += 1
	# Spread over their half of the valley, never on its back row, so there is
	# something to find down every road.
	var front: Array[Vector2i] = []
	for c in BoardModel.new().deploy_cells(ENEMY):
		if c.y >= 1 and c.y <= BoardModel.HEIGHT / 2 - 2:
			front.append(c)
	for i in front.size():
		var j := r.randi_range(i, front.size() - 1)
		var tmp := front[i]
		front[i] = front[j]
		front[j] = tmp
	if n == "boss":
		out.append({id = BOSS_UNIT, tier = BOSS_TIER, cell = Vector2i(5, 3), traits = [&"regen", &"thorns"], boss = true})
		front.erase(Vector2i(5, 3))
		count = 7
	for i in count:
		var k := out.size()
		if k >= front.size():
			break
		var id: StringName = ROSTER[r.randi_range(0, ROSTER.size() - 1)]
		var bump := (0.0 if level < 2 else 0.3) + (0.25 if n == "elite" else (0.1 if n == "boss" else 0.0))
		var tier := base_tier + (1 if r.randf() < bump else 0)
		var traits: Array = []
		if n != "battle" or danger:
			traits.append(RogueContent.roll_trait(r))
		var d := RogueContent.unit_for(id, tier)
		out.append({id = id, tier = d.tier if d != null else 1, cell = front[k], traits = traits})
	return out


func enemy_power() -> float:
	## Every enemy grows a little stronger, level by level.
	return 1.0 + 0.04 * level


func build_board(board: BoardModel, hooks: RogueHooks, with_enemy := true) -> void:
	## Puts this level's fight on the board: your formation and the enemy, with
	## your relics on your units and every trait handed to the hooks.
	if hooks != null:
		hooks.set_relics(PLAYER, relics)
		# The valley: vision, brush, and the fog of war drawn from your side.
		hooks.vision = true
		hooks.brush = RogueMap.brush_cells()
		hooks.commander_team_view = PLAYER
	for e in roster:
		var u := _spawn(board, e, PLAYER, hooks)
		if u == null:
			continue
		for id in relics:
			u.apply_modifiers(RogueContent.relic_mods(id))
		u.current_hp = u.stat(StatModifier.Stat.MAX_HP)
	if not with_enemy:
		return
	var p := enemy_power()
	for e in enemy_army():
		var u := _spawn(board, e, ENEMY, hooks)
		if u == null:
			continue
		var hp := p * (BOSS_HP_MULT if e.get("boss", false) else 1.0)
		var dmg := p * (BOSS_DMG_MULT if e.get("boss", false) else 1.0)
		var mods: Array[StatModifier] = [
			StatModifier.make(StatModifier.Stat.MAX_HP, StatModifier.Mode.PERCENT, hp - 1.0),
			StatModifier.make(StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, dmg - 1.0),
		]
		u.apply_modifiers(mods)
		u.current_hp = u.stat(StatModifier.Stat.MAX_HP)


func _spawn(board: BoardModel, e: Dictionary, team: int, hooks: RogueHooks) -> UnitInstance:
	var d := RogueContent.unit_for(e.id, int(e.tier))
	if d == null:
		return null
	var u := UnitInstance.create(d, team)
	if not board.force_place(u, e.cell):
		return null
	if hooks != null and not (e.traits as Array).is_empty():
		hooks.traits[u.uid] = (e.traits as Array).duplicate()
	return u


# --- Text ----------------------------------------------------------------------------

static func offer_name(o: Dictionary) -> String:
	if o.kind == "relic":
		return String(RogueContent.RELICS[o.id].name)
	var d := RogueContent.unit_for(o.id, 1)
	return "%s T%d" % [("★ " if RogueContent.is_special(o.id) else "") + d.display_name if d != null else String(o.id), int(o.tier)]


static func offer_text(o: Dictionary) -> String:
	if o.kind == "relic":
		return "Relic: " + String(RogueContent.RELICS[o.id].text)
	var lines: Array[String] = []
	var t: Array = RogueContent.special_traits(o.id)
	for x in o.get("traits", []):
		if not t.has(x):
			t.append(x)
	for x in t:
		var tr: Dictionary = RogueContent.TRAITS[x]
		lines.append("%s (%s, %s): %s" % [tr.name, RogueContent.RARITIES[RogueContent.rarity_of(x)].name, tr.kind, tr.text])
	var d := RogueContent.unit_for(o.id, int(o.tier))
	if d != null:
		lines.push_front("%s · %d health · %d attack%s" % [d.range_name(), roundi(d.max_hp), roundi(d.attack_damage),
			(" · " + d.ability.display_name) if d.ability != null else ""])
	return "\n".join(lines)
