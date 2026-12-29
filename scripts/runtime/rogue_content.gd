class_name RogueContent
extends RefCounted

## Everything the Roguelike mode is made of that the ordinary game does not have:
## its universal buffs (relics), the traits a unit can carry, the special units only
## found in a run, and the recipes that merge two specials (or two relics) into
## something new. All defined here in code; nothing in data/ changes.


# --- Traits --------------------------------------------------------------------
#
# A trait rides on one unit for the whole run. RogueHooks makes them happen in a fight.

const TRAITS := {
	&"burn": {name = "Burning", kind = "On hit", rarity = &"common", text = "Its hits set the target burning: 40% of the hit again over 3 s."},
	&"chain": {name = "Chain", kind = "On hit", rarity = &"rare", text = "Each hit arcs to another enemy within 2 tiles for 50%."},
	&"lifesteal": {name = "Bloodthirst", kind = "On hit", rarity = &"rare", text = "Heals for 30% of the damage it deals."},
	&"explode": {name = "Volatile", kind = "On death", rarity = &"epic", text = "Explodes when it dies: 60% of its health to enemies around it."},
	&"split": {name = "Hydra", kind = "On death", rarity = &"legendary", text = "The first time it dies in a fight it rises again at half health."},
	&"rally": {name = "Last Stand", kind = "On death", rarity = &"rare", text = "When it dies, allies within 2 tiles get +30% attack for the fight."},
	&"thorns": {name = "Thorns", kind = "Passive", rarity = &"common", text = "Whoever hits it takes 25% of the hit back."},
	&"regen": {name = "Regrowth", kind = "Passive", rarity = &"common", text = "Heals 3% of its health every second."},
	&"aura": {name = "Warcry", kind = "Passive", rarity = &"rare", text = "Allies within 1 tile start the fight with +20% attack and attack speed."},
	&"frostbite": {name = "Frostbite", kind = "On hit", rarity = &"epic", text = "20% chance to freeze the target solid for 1 s."},
	&"chill": {name = "Chill", kind = "On hit", rarity = &"common", text = "Its hits chill: the target attacks 30% slower for 3 s."},
	&"concussive": {name = "Concussive", kind = "On hit", rarity = &"rare", text = "20% chance to stun the target for 0.8 s."},
	&"mirror": {name = "Mirror Shell", kind = "Passive", rarity = &"epic", text = "Projectiles hit it for half, and 60% flies back at the shooter."},
}


## How rare a trait is. Rarer ones turn up less often and glow brighter on a unit.
const RARITIES := {
	&"common": {name = "Common", color = Color(0.80, 0.82, 0.86), weight = 60.0, rank = 0},
	&"rare": {name = "Rare", color = Color(0.35, 0.65, 1.0), weight = 28.0, rank = 1},
	&"epic": {name = "Epic", color = Color(0.72, 0.42, 1.0), weight = 10.0, rank = 2},
	&"legendary": {name = "Legendary", color = Color(1.0, 0.70, 0.20), weight = 2.0, rank = 3},
}


static func rarity_of(t: StringName) -> StringName:
	return TRAITS[t].get("rarity", &"common") if TRAITS.has(t) else &"common"


static func rarity_color(r: StringName) -> Color:
	return RARITIES.get(r, RARITIES[&"common"]).color


static func best_rarity(traits: Array) -> StringName:
	## The rarest of a unit's traits: the colour it glows.
	var best := &""
	var rank := -1
	for t in traits:
		var r := rarity_of(t)
		if int(RARITIES[r].rank) > rank:
			rank = int(RARITIES[r].rank)
			best = r
	return best


static func roll_trait(rng: RandomNumberGenerator, min_rank := 0) -> StringName:
	## A trait, weighted by rarity: mostly Common, rarely Legendary. min_rank skips
	## the rarities below it (a dangerous fight's loot).
	var total := 0.0
	for t in TRAITS:
		var r: Dictionary = RARITIES[rarity_of(t)]
		if int(r.rank) >= min_rank:
			total += float(r.weight)
	var roll := rng.randf() * total
	for t in TRAITS:
		var r: Dictionary = RARITIES[rarity_of(t)]
		if int(r.rank) < min_rank:
			continue
		roll -= float(r.weight)
		if roll <= 0.0:
			return t
	return TRAITS.keys()[0]


static func short_trait(t: StringName) -> String:
	## Two or three letters for a trait, drawn on the unit itself.
	return String(TRAITS[t].get("short", String(TRAITS[t].name).substr(0, 3))) if TRAITS.has(t) else ""


static func trait_line(id: StringName) -> String:
	if not TRAITS.has(id):
		return ""
	var t: Dictionary = TRAITS[id]
	return "%s (%s, %s): %s" % [t.name, RARITIES[rarity_of(id)].name, t.kind, t.text]


# --- Relics (universal buffs) ---------------------------------------------------
#
# Each is a set of stat changes on every unit of yours. `mods` is [stat, mode, value].

const RELICS := {
	&"whetstone": {name = "Whetstone", text = "+15% attack.", price = 6,
		mods = [[StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, 0.15]]},
	&"iron_hide": {name = "Iron Hide", text = "+20% health.", price = 6,
		mods = [[StatModifier.Stat.MAX_HP, StatModifier.Mode.PERCENT, 0.20]]},
	&"quickdraw": {name = "Quickdraw", text = "+15% attack speed.", price = 6,
		mods = [[StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, 0.15]]},
	&"plating": {name = "Plating", text = "Take 12% less damage.", price = 7,
		mods = [[StatModifier.Stat.DAMAGE_TAKEN, StatModifier.Mode.PERCENT, -0.12]]},
	&"fleet_boots": {name = "Fleet Boots", text = "Move 20% faster.", price = 5,
		mods = [[StatModifier.Stat.MOVE_TIME, StatModifier.Mode.PERCENT, -0.20]]},
	&"battery": {name = "Arcane Battery", text = "Abilities charge 30% faster.", price = 6,
		mods = [[StatModifier.Stat.MANA_REGEN, StatModifier.Mode.PERCENT, 0.30]]},
	&"fang_charm": {name = "Fang Charm", text = "Heal for 10% of damage dealt.", price = 7,
		mods = [[StatModifier.Stat.LIFESTEAL, StatModifier.Mode.FLAT, 0.10]]},
	# Relics that feed off frozen, stunned and chilled enemies.
	&"shatter": {name = "Shatter", text = "Your hits on frozen enemies deal +40% damage.", price = 7, mods = [],
		flags = {frozen_bonus = 0.4}},
	&"heavy_hand": {name = "Heavy Hand", text = "Your freezes and stuns last 50% longer.", price = 7, mods = [],
		flags = {hold_bonus = 0.5}},
	&"bully": {name = "Bully", text = "Your hits on stunned enemies deal +30% damage.", price = 6, mods = [],
		flags = {stunned_bonus = 0.3}},
	&"frost_lens": {name = "Frost Lens", text = "Your hits on chilled enemies deal +20% damage.", price = 6, mods = [],
		flags = {chilled_bonus = 0.2}},
	# Combined relics: only from a relic recipe.
	&"berserker_edge": {name = "Berserker's Edge", text = "+35% attack and +35% attack speed.", price = 0, combined = true,
		mods = [[StatModifier.Stat.ATTACK_DAMAGE, StatModifier.Mode.PERCENT, 0.35],
			[StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, 0.35]]},
	&"fortress": {name = "Fortress", text = "+45% health and take 25% less damage.", price = 0, combined = true,
		mods = [[StatModifier.Stat.MAX_HP, StatModifier.Mode.PERCENT, 0.45],
			[StatModifier.Stat.DAMAGE_TAKEN, StatModifier.Mode.PERCENT, -0.25]]},
	&"blood_magic": {name = "Blood Magic", text = "Heal for 20% of damage dealt; abilities charge 60% faster.", price = 0, combined = true,
		mods = [[StatModifier.Stat.LIFESTEAL, StatModifier.Mode.FLAT, 0.20],
			[StatModifier.Stat.MANA_REGEN, StatModifier.Mode.PERCENT, 0.60]]},
	&"windrunner": {name = "Windrunner", text = "Move 40% faster and +25% attack speed.", price = 0, combined = true,
		mods = [[StatModifier.Stat.MOVE_TIME, StatModifier.Mode.PERCENT, -0.40],
			[StatModifier.Stat.ATTACK_SPEED, StatModifier.Mode.PERCENT, 0.25]]},
	&"permafrost": {name = "Permafrost", text = "Hits on frozen enemies +80%; freezes and stuns last 75% longer.", price = 0, combined = true,
		mods = [], flags = {frozen_bonus = 0.8, hold_bonus = 0.75}},
	&"thunderclap": {name = "Thunderclap", text = "Hits on stunned enemies +60%; freezes and stuns last 75% longer.", price = 0, combined = true,
		mods = [], flags = {stunned_bonus = 0.6, hold_bonus = 0.75}},
	&"deep_winter": {name = "Deep Winter", text = "Hits on chilled enemies +40% and on frozen enemies +40%.", price = 0, combined = true,
		mods = [], flags = {chilled_bonus = 0.4, frozen_bonus = 0.4}},
}

## Own both relics and they can be combined into the third.
const RELIC_RECIPES := [
	[&"whetstone", &"quickdraw", &"berserker_edge"],
	[&"iron_hide", &"plating", &"fortress"],
	[&"fang_charm", &"battery", &"blood_magic"],
	[&"fleet_boots", &"quickdraw", &"windrunner"],
	[&"shatter", &"heavy_hand", &"permafrost"],
	[&"bully", &"heavy_hand", &"thunderclap"],
	[&"frost_lens", &"shatter", &"deep_winter"],
]


static func relic_mods(id: StringName) -> Array[StatModifier]:
	var out: Array[StatModifier] = []
	if not RELICS.has(id):
		return out
	for m in RELICS[id].mods:
		out.append(StatModifier.make(m[0], m[1], m[2]))
	return out


static func buyable_relics() -> Array[StringName]:
	var out: Array[StringName] = []
	for id in RELICS:
		if not bool(RELICS[id].get("combined", false)):
			out.append(id)
	return out


static func relic_recipe(a: StringName, b: StringName) -> StringName:
	for r in RELIC_RECIPES:
		if (r[0] == a and r[1] == b) or (r[0] == b and r[1] == a):
			return r[2]
	return &""


# --- Special units --------------------------------------------------------------
#
# Each is a copy of an ordinary unit's six tiers with its own name, colour, a little
# more health and attack, and traits it always carries. Never in the ordinary roster.

const SPECIALS := {
	&"emberblade": {name = "Emberblade", base = &"reaver", accent = Color(0.95, 0.42, 0.18), hp = 1.1, dmg = 1.15,
		traits = [&"burn"]},
	&"stormbow": {name = "Stormbow", base = &"archer", accent = Color(0.45, 0.70, 1.0), hp = 1.0, dmg = 1.1,
		traits = [&"chain"]},
	&"bloodfang": {name = "Bloodfang", base = &"lancer", accent = Color(0.75, 0.12, 0.22), hp = 1.1, dmg = 1.1,
		traits = [&"lifesteal"]},
	&"cinderkeg": {name = "Cinderkeg", base = &"powderkeg", accent = Color(1.0, 0.55, 0.10), hp = 1.2, dmg = 1.0,
		traits = [&"explode"]},
	&"hydra_knight": {name = "Hydra Knight", base = &"warden", accent = Color(0.30, 0.70, 0.45), hp = 1.1, dmg = 1.0,
		traits = [&"split"]},
	&"thornguard": {name = "Thornguard", base = &"aegis", accent = Color(0.50, 0.62, 0.30), hp = 1.15, dmg = 1.0,
		traits = [&"thorns"]},
	&"mossback": {name = "Mossback", base = &"colossus", accent = Color(0.35, 0.55, 0.32), hp = 1.2, dmg = 1.0,
		traits = [&"regen"]},
	&"warchanter": {name = "Warchanter", base = &"herald", accent = Color(0.92, 0.75, 0.30), hp = 1.15, dmg = 1.1,
		traits = [&"aura"]},
	&"oathkeeper": {name = "Oathkeeper", base = &"bannerman", accent = Color(0.85, 0.85, 0.95), hp = 1.2, dmg = 1.0,
		traits = [&"rally"]},
	&"rimeblade": {name = "Rimeblade", base = &"swordman", accent = Color(0.62, 0.85, 1.0), hp = 1.1, dmg = 1.1,
		traits = [&"frostbite"]},
	&"sleetcaller": {name = "Sleetcaller", base = &"archer", accent = Color(0.75, 0.90, 0.98), hp = 1.0, dmg = 1.05,
		traits = [&"chill"]},
	&"thunderhoof": {name = "Thunderhoof", base = &"breaker", accent = Color(0.95, 0.85, 0.35), hp = 1.15, dmg = 1.05,
		traits = [&"concussive"]},
	&"mirrorguard": {name = "Mirrorguard", base = &"aegis", accent = Color(0.82, 0.88, 0.95), hp = 1.2, dmg = 1.0,
		traits = [&"mirror"]},
	# Merged specials: only from a unit recipe.
	&"tempest_lord": {name = "Tempest Lord", base = &"culverin", accent = Color(0.70, 0.55, 1.0), hp = 1.5, dmg = 1.5,
		traits = [&"burn", &"chain"], merged = true},
	&"ironbark": {name = "Ironbark", base = &"warden", accent = Color(0.42, 0.50, 0.28), hp = 1.8, dmg = 1.2,
		traits = [&"thorns", &"regen"], merged = true},
	&"brood_bomb": {name = "Brood Bomb", base = &"powderkeg", accent = Color(0.95, 0.30, 0.45), hp = 1.6, dmg = 1.3,
		traits = [&"explode", &"split"], merged = true},
	&"blood_herald": {name = "Blood Herald", base = &"tyrant", accent = Color(0.80, 0.25, 0.30), hp = 1.5, dmg = 1.4,
		traits = [&"lifesteal", &"aura"], merged = true},
	&"martyr_saint": {name = "Martyr Saint", base = &"seraph", accent = Color(1.0, 0.92, 0.65), hp = 1.6, dmg = 1.3,
		traits = [&"rally", &"regen"], merged = true},
	&"winters_heart": {name = "Winter's Heart", base = &"stasis", accent = Color(0.55, 0.80, 1.0), hp = 1.6, dmg = 1.4,
		traits = [&"frostbite", &"chill"], merged = true},
	&"stormwall": {name = "Stormwall", base = &"colossus", accent = Color(0.90, 0.80, 0.45), hp = 1.7, dmg = 1.3,
		traits = [&"concussive", &"mirror"], merged = true},
	&"glacier_ram": {name = "Glacier Ram", base = &"breaker", accent = Color(0.50, 0.75, 0.95), hp = 1.6, dmg = 1.4,
		traits = [&"frostbite", &"concussive"], merged = true},
}

## Two specials of the same tier merge into the third, at that tier.
const UNIT_RECIPES := [
	[&"emberblade", &"stormbow", &"tempest_lord"],
	[&"thornguard", &"mossback", &"ironbark"],
	[&"cinderkeg", &"hydra_knight", &"brood_bomb"],
	[&"bloodfang", &"warchanter", &"blood_herald"],
	[&"oathkeeper", &"mossback", &"martyr_saint"],
	[&"rimeblade", &"sleetcaller", &"winters_heart"],
	[&"thunderhoof", &"mirrorguard", &"stormwall"],
	[&"rimeblade", &"thunderhoof", &"glacier_ram"],
]

static var _chains: Dictionary = {}


static func unit_recipe(a: StringName, b: StringName) -> StringName:
	for r in UNIT_RECIPES:
		if (r[0] == a and r[1] == b) or (r[0] == b and r[1] == a):
			return r[2]
	return &""


static func is_special(id: StringName) -> bool:
	return SPECIALS.has(id)


static func findable_specials() -> Array[StringName]:
	var out: Array[StringName] = []
	for id in SPECIALS:
		if not bool(SPECIALS[id].get("merged", false)):
			out.append(id)
	return out


static func special_traits(id: StringName) -> Array[StringName]:
	var out: Array[StringName] = []
	if SPECIALS.has(id):
		for t in SPECIALS[id].traits:
			out.append(t)
	return out


static func base_unit(id: StringName) -> UnitData:
	## Tier 1 of an ordinary unit, from data/units.
	return load("res://data/units/%s_t1.tres" % id) as UnitData


static func special_unit(id: StringName, tier := 1) -> UnitData:
	## A special unit at `tier`: its own copy of its base unit's tiers, built once.
	if not SPECIALS.has(id):
		return null
	if not _chains.has(id):
		var spec: Dictionary = SPECIALS[id]
		var src := base_unit(spec.base)
		var chain: Array[UnitData] = []
		var cur := src
		while cur != null:
			var d: UnitData = cur.duplicate(false)
			d.id = id
			d.display_name = spec.name
			d.accent = spec.accent
			d.max_hp = cur.max_hp * float(spec.hp)
			d.attack_damage = cur.attack_damage * float(spec.dmg)
			d.next_tier = null
			if not chain.is_empty():
				chain[chain.size() - 1].next_tier = d
			chain.append(d)
			cur = cur.next_tier
		_chains[id] = chain
	var list: Array = _chains[id]
	return list[clampi(tier, 1, list.size()) - 1]


## Past a unit's last real tier (6 for most), every tier up multiplies its health
## and attack by this. A run has no tier cap.
const BEYOND_GROWTH := 1.8

static var _beyond: Dictionary = {}


static func unit_for(id: StringName, tier := 1) -> UnitData:
	## Any unit of a run at any tier: a special one or an ordinary one, and past its
	## last tier a stronger copy of that last tier, made once and kept.
	var first := special_unit(id, 1) if is_special(id) else base_unit(id)
	if first == null:
		return null
	var top := first
	while top.next_tier != null and top.tier < tier:
		top = top.next_tier
	if top.tier >= tier:
		return top
	var key := "%s:%d" % [id, tier]
	if not _beyond.has(key):
		var d: UnitData = top.duplicate(false)
		var f := pow(BEYOND_GROWTH, float(tier - top.tier))
		d.tier = tier
		d.max_hp = top.max_hp * f
		d.attack_damage = top.attack_damage * f
		d.next_tier = null
		_beyond[key] = d
	return _beyond[key]
