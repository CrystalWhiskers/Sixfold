class_name BossDifficulty
extends RefCounted

## Boss defence difficulty: five steps from Easy to Nightmare, Normal being the boss
## exactly as data/boss/arbiter.tres describes her. Each step is applied to a COPY of
## that data when the mode opens, so the file on disk never changes.
##
## What a step turns:
##   hp, atk      her health and attack
##   summons      the power of everything she summons
##   income       every Supply source: base income, income upgrades, passive growth
##                and the Supply paid for damage
##   attack_mode  her map-wide moves stop taking a share of max health and hit off her
##                attack instead (full attack, which grows all fight), and her ordinary
##                moves hit with her whole attack rather than 75% of it
##   petals       (a boss with petals, the Hollow Bloom) how strong each petal is
##   pace         how much sooner they bloom: 1.5 means after two thirds of the time
##                and two thirds of the health lost
##   enhanced     every petal in its stronger form (BossData.petal_enhanced)
##   regrow       every lost petal grows back at each new phase

const NAMES := ["Easy", "Normal", "Hard", "Brutal", "Nightmare"]
const NORMAL := 1

const LEVELS := [
	{hp = 0.6, atk = 0.8, summons = 0.75, income = 1.25, attack_mode = false,
		petals = 0.8, pace = 0.85, enhanced = false, regrow = false},
	{hp = 1.0, atk = 1.0, summons = 1.0, income = 1.0, attack_mode = false,
		petals = 1.0, pace = 1.0, enhanced = false, regrow = false},
	{hp = 1.3, atk = 1.2, summons = 1.25, income = 0.85, attack_mode = false,
		petals = 1.25, pace = 1.25, enhanced = true, regrow = false},
	{hp = 1.6, atk = 1.4, summons = 1.5, income = 0.7, attack_mode = true,
		petals = 1.5, pace = 1.5, enhanced = true, regrow = false},
	{hp = 2.0, atk = 1.6, summons = 2.0, income = 0.55, attack_mode = true,
		petals = 1.75, pace = 1.75, enhanced = true, regrow = true},
]


static func clamp_level(level: int) -> int:
	return clampi(level, 0, LEVELS.size() - 1)


static func name_of(level: int) -> String:
	return NAMES[clamp_level(level)]


static func describe(level: int, boss: BossData = null) -> String:
	## The menu's note: what this step does compared with Normal, about `boss` when
	## given (her name, her real health, and her petals only if she has any).
	level = clamp_level(level)
	var row: Dictionary = LEVELS[level]
	var who := boss.display_name if boss != null else "The boss"
	if level == NORMAL:
		if boss != null:
			return "%s as designed: %s health." % [who, BossStats.short(boss.max_hp)]
		return "The boss as designed."
	var parts: PackedStringArray = []
	if boss != null:
		parts.append("%s: health %s (%s)" % [who, BossStats.short(boss.max_hp * float(row.hp)), _pct(row.hp)])
	else:
		parts.append("Boss health %s" % _pct(row.hp))
	parts.append("attack %s" % _pct(row.atk))
	parts.append("summons %s" % _pct(row.summons))
	parts.append("income %s" % _pct(row.income))
	var line := ", ".join(parts) + "."
	if row.attack_mode:
		line += " Her map-wide attacks hit off her attack instead of max health, and every move hits with her full attack."
	if boss == null or not boss.petals.is_empty():
		var lead := " Her petals" if boss != null else " Hollow Bloom: petals"
		if float(row.pace) >= 1.0:
			line += "%s %s, and they bloom %d%% sooner" % [lead, _pct(row.petals),
				roundi((1.0 - 1.0 / float(row.pace)) * 100.0)]
		else:
			line += "%s %s, and they bloom later" % [lead, _pct(row.petals)]
		if row.enhanced:
			line += ", in their enhanced forms"
		line += "."
		if row.regrow:
			line += " Every lost petal grows back at each new phase."
	return line


static func _pct(mult: float) -> String:
	var p := roundi((mult - 1.0) * 100.0)
	return "%+d%%" % p


static func apply(base: BossData, level: int) -> BossData:
	## A copy of `base` at this difficulty. Normal returns `base` itself.
	level = clamp_level(level)
	if level == NORMAL or base == null:
		return base
	var row: Dictionary = LEVELS[level]
	var d: BossData = base.duplicate(true)
	d.max_hp = base.max_hp * float(row.hp)
	# Her single-hit cap stays the same number of points: it is a share of her health,
	# so the share moves the other way.
	if d.max_hit_percent > 0.0:
		d.max_hit_percent = base.max_hit_percent / float(row.hp)
	d.posture_damage = base.posture_damage * float(row.hp)
	d.attack_damage = base.attack_damage * float(row.atk)
	d.summon_power_mult = base.summon_power_mult * float(row.summons)
	var inc := float(row.income)
	d.base_income = base.base_income * inc
	d.income_step = base.income_step * inc
	d.passive_income = base.passive_income * inc
	d.damage_income = base.damage_income * inc
	d.summon_damage_income = base.summon_damage_income * inc
	if row.attack_mode:
		d.attack_mode = true
		d.small_move_share = 1.0
	if not base.petals.is_empty():
		d.petal_power_mult = base.petal_power_mult * float(row.petals)
		d.petal_enhanced = bool(row.enhanced)
		d.petal_regrow_on_phase = bool(row.regrow)
		var pace := float(row.pace)
		var grown: Array[BossPetal] = []
		for bp in base.petals:
			# Its own copy: the timings change, and the file on disk must not.
			var np: BossPetal = bp.duplicate(true)
			np.bloom_at_hp = 1.0 - (1.0 - bp.bloom_at_hp) / pace
			if bp.bloom_time >= 0.0:
				np.bloom_time = bp.bloom_time / pace
			grown.append(np)
		d.petals = grown
	return d
