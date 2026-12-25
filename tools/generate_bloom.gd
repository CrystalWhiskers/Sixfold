extends SceneTree

## Builds data/boss/hollow_bloom.tres: the second boss, the Hollow Bloom.
##
## She is built ON the Arbiter — a deep copy of data/boss/arbiter.tres, so every
## tuning number the Arbiter has (health, caps, economy, summons, enrage) she shares —
## and then given her own name, look, move names, summon names and her six petals.
## Run this again after generate_boss.gd whenever the Arbiter changes.
##
##   godot --headless --script res://tools/generate_bloom.gd

const SOURCE := "res://data/boss/arbiter.tres"
const OUT := "res://data/boss/hollow_bloom.tres"

## The Arbiter's move ids -> the Bloom's names for them.
## Her moves that are shots with travel time rather than blows.
const BOLT_MOVES := [&"longspear", &"crossed_blades", &"crimson_cross", &"blade_rain", &"blade_storm",
	&"twin_fang_cross", &"thousand_cuts"]
const MOVE_NAMES := {
	&"crescent_sweep": "Vine Lash", &"falling_edge": "Root Spike", &"longspear": "Thornspear",
	&"breach_dash": "Burrow Rush", &"crossed_blades": "Twin Vines", &"heaven_split": "Canopy Crash",
	&"horizon_split": "Briar Wall", &"pouncing_ruin": "Pouncing Root",
	&"hunting_sweep": "Seeking Bramble", &"crimson_cross": "Petal Cross", &"shockwave": "Spore Burst",
	&"great_shockwave": "Great Spore Burst", &"blade_rain": "Thorn Rain", &"blade_storm": "Thorn Storm",
	&"onrush": "Overgrowth", &"endless_onrush": "Endless Overgrowth", &"thousand_cuts": "Thousand Thorns",
	&"gathering_storm": "Gathering Pollen", &"red_tide": "Rising Sap", &"last_breath": "Last Bloom",
	&"crimson_step": "Petal Step", &"crimson_arc": "Vine Arc", &"scything_sweep": "Scything Briar",
	&"crimson_pyre": "Rot Patch", &"silencing_edict": "Wilting Hush", &"scarlet_tide": "Pollen Tide",
	&"bladestorm_whirl": "Briar Whirl", &"twin_fang_cross": "Twin Stem Cross",
	&"rending_storm": "Rending Gale", &"vermilion_judgement": "Hollow Judgement",
	&"crimson_maelstrom": "Rot Maelstrom", &"crimson_retreat": "Rooting Retreat",
	&"scarlet_sanctum": "Hollow Sanctum", &"crimson_recovery": "Deep Rooting",
}
## The Arbiter's summon ids -> the Bloom's names and colours for them.
## Her garden's summons: each Arbiter summon she inherits becomes a plant of her own,
## with its own id (and so its own drawing) and its own trick in place of the
## Arbiter's. [new id, name, colour].
const MINIONS := {
	&"crimson_shade": [&"sprout", "Sprout", Color(0.45, 0.80, 0.40)],
	&"headhunter": [&"stalk_hunter", "Stalk Hunter", Color(0.30, 0.60, 0.30)],
	&"berserker": [&"bramble_brute", "Bramble Brute", Color(0.50, 0.38, 0.20)],
	&"scarlet_thorn": [&"thornspitter", "Thornspitter", Color(0.62, 0.82, 0.30)],
	&"blood_chalice": [&"sap_pod", "Sap Pod", Color(0.85, 0.65, 0.25)],
	&"thrall": [&"seedling", "Seedling", Color(0.55, 0.72, 0.32)],
	&"stalker": [&"creeper", "Creeper", Color(0.45, 0.32, 0.58)],
	&"ember_caster": [&"spore_caster", "Spore Caster", Color(0.78, 0.55, 0.88)],
}
const PHASES := ["Seedling", "Unfurling", "Full Bloom", "Withering Rage"]
## The song: the first dawn break and the length of one cycle, in seconds.
const DAWN_AT := 96.0
const CYCLE := 192.0


func _initialize() -> void:
	var src := load(SOURCE) as BossData
	var b: BossData = src.duplicate(true)
	b.id = &"hollow_bloom"
	b.display_name = "The Hollow Bloom"
	b.title = "Heart of the Blooming Garden"
	b.note = "A vast flower gone hollow at the heart, rooted where the crystals stand. As the fight wears on she unfurls six petals, each a new power — and each grows a bud on the field. Cut a bud down and its petal withers."
	b.accent = Color(0.86, 0.12, 0.16)
	b.minion_name = "Sprout"
	for i in b.phases.size():
		var ph: BossPhase = b.phases[i]
		ph.display_name = PHASES[mini(i, PHASES.size() - 1)]
		# Her own music goes here when it is added; until then each phase takes one of
		# the game's boss tracks.
		ph.music_path = ""
		ph.music_label = "Bloom %d" % (i + 1)
	_rename_moves(b)
	_rename_minions(b)
	# Her Heart Trial: she plants a Heartseed and wards it; only units dropped from
	# the Barracks while it stands can break it.
	b.trial_name = "Heartseed Trial"
	b.trial_core_name = "Heartseed"
	b.trial_first = 150.0
	b.trial_every = 180.0
	b.trial_seconds = 25.0
	b.trial_core_hp = 7000.0
	b.trial_stagger = 6.0
	# Win it and the Heart Crystal mends 5000 (half a loop); fail and the seed ripens
	# into her next petal.
	b.trial_win_crystal = 5000.0
	b.trial_fail_petal = true
	b.trial_fail_heal = 0.0
	b.trial_fail_crystal = 0.15
	b.petals = _petals()
	b.bud_min_range = 4
	# She shoots: her basic attack is a shot with travel time, out to 5 tiles. Her
	# petals come in a random order.
	b.bolt_basic = true
	b.bolt_range = 5
	b.bolt_speed = 9.0
	b.petal_random_order = true
	b.bud_max_range = 8
	# She fights in her own arena, the Blooming Garden: a field shaped like a flower.
	b.arena = &"garden"
	# Laid out as a ring: one Heart Crystal with all the health in the heart of the
	# flower, her beside it, and the army coming in from a ring round them both.
	b.layout = &"ring"
	b.ring_radius = 8.5
	b.central_crystal_hp = 50000.0
	# The song is the clock: at the end of every 3:12 loop she strikes the Heart
	# Crystal for 10000, and nothing else can hurt it — five loops (16:00) to beat her.
	b.loop_strike_every = CYCLE
	b.loop_strike_damage = 10000.0
	b.central_hit_damage = 100.0
	# Her video and its song (the Flower Boss video, kept on this machine only:
	# audio/boss/ is never committed). The song is 80 BPM in 3:12 cycles of 256 beats;
	# the sky breaks into dawn at 1:36 of each cycle (beat 128) until 2:24 (beat 192),
	# and the dawn break is when her petals bloom, one a cycle, unless her health
	# brings one on sooner.
	b.background_video = "res://audio/boss/flower_boss.ogv"
	b.background_music = "res://audio/boss/flower_boss.ogg"
	# Mixed a little quieter than the other boss themes: lifted so it carries.
	b.background_music_db = 6.0
	b.music_bpm = 80.0
	b.music_offset = 0.18
	for i in b.petals.size():
		b.petals[i].bloom_time = DAWN_AT + CYCLE * i
	var err := ResourceSaver.save(b, OUT)
	print("  %s  err=%d" % [OUT, err])
	quit()


func _rename_moves(b: BossData) -> void:
	var seen := {}
	var all: Array = []
	for ph in b.phases:
		all.append_array(ph.moves)
		if ph.entry_move != null:
			all.append(ph.entry_move)
	for m in [b.surround_move, b.gate_move]:
		if m != null:
			all.append(m)
	while not all.is_empty():
		var m: BossMove = all.pop_back()
		if m == null or seen.has(m):
			continue
		seen[m] = true
		if MOVE_NAMES.has(m.id):
			m.display_name = MOVE_NAMES[m.id]
		if BOLT_MOVES.has(m.id) and not [BossMove.Shape.DASH, BossMove.Shape.LEAP, BossMove.Shape.ONRUSH,
				BossMove.Shape.STANCE, BossMove.Shape.RETREAT, BossMove.Shape.BLAZE,
				BossMove.Shape.SUPPRESS].has(m.shape):
			# Fired, not swung: her thorns fly out and take their time getting there.
			m.bolt = true
			m.bolt_speed = 7.0
		if m.finisher != null:
			all.append(m.finisher)


func _rename_minions(b: BossData) -> void:
	var kinds: Array = []
	kinds.append_array(b.summon_pool)
	for k in [b.swarm_kind, b.flank_kind]:
		if k != null:
			kinds.append(k)
	for ph in b.phases:
		for m in ph.moves:
			if m != null and m.shape == BossMove.Shape.RETREAT:
				kinds.append_array(m.retreat_summons)
	if b.gate_move != null:
		kinds.append_array(b.gate_move.retreat_summons)
	for k in kinds:
		if k != null and MINIONS.has(k.id):
			_garden_summon(k)
			if k.id == &"sprout" and b.minion_kind == null:
				# Her ordinary summons are Sprouts too, trick and all.
				b.minion_kind = k
	b.minion_id = &"sprout"


func _garden_summon(k: BossMinion) -> void:
	var row: Array = MINIONS[k.id]
	var was := k.id
	k.id = row[0]
	k.display_name = row[1]
	k.accent = row[2]
	# Nothing of the Arbiter's own tricks comes along...
	k.burst_mult = 0.0
	k.soul_taker = false
	k.cleave_radius = 0
	k.splash_radius = 0
	k.splash_share = 0.0
	k.heal_boss = 0.0
	# ...each gets one of its own.
	match was:
		&"crimson_shade":
			# Pops when cut down, spattering everything beside it.
			k.death_burst_mult = 1.5
		&"headhunter":
			# Still hunts your highest tier; its first lash roots its prey.
			k.first_strike_stun = 2.0
		&"berserker":
			# Wades into the crowd; striking its thorny hide in melee hurts.
			k.thorns_share = 0.35
		&"scarlet_thorn":
			# Its thorns fly through three in a line.
			k.pierce_targets = 3
		&"blood_chalice":
			# Mends her other summons round it instead of her.
			k.mend_allies = 0.04
			k.mend_radius = 2
		&"thrall":
			# Cut down, it grows back once, a little smaller.
			k.regrow_share = 0.6
			k.regrow_seconds = 3.0
		&"stalker":
			# Comes up out of the ground behind your bows, and that first strike is heavy.
			k.burrow_seconds = 8.0
			k.ambush_mult = 2.5
		&"ember_caster":
			# Its bolts leave a cloud of spores on the ground round what they hit.
			k.spore_seconds = 4.0
			k.spore_share = 0.25


func _bud(id: StringName, name: String, color: Color) -> BossMinion:
	var m := BossMinion.new()
	m.id = id
	m.display_name = name
	m.max_hp = 2500.0
	m.attack_damage = 0.0
	m.can_move = false
	m.can_attack = false
	m.accent = color
	return m


func _petal(id: StringName, name: String, kind: BossPetal.Kind, note: String, color: Color,
		power: float, at_hp: float) -> BossPetal:
	var p := BossPetal.new()
	p.id = id
	p.display_name = name
	p.kind = kind
	p.note = note
	p.color = color
	p.power = power
	p.bloom_at_hp = at_hp
	p.bud = _bud(StringName("bud_%s" % id), "%s Bud" % name, color)
	return p


func _petals() -> Array[BossPetal]:
	var K := BossPetal.Kind
	# Round her heart (and round her flower field) clockwise from the top: aqua, purple,
	# green, orange, yellow, blue. She grows them in a random order.
	var out: Array[BossPetal] = [
		_petal(&"nova", "Nova Petal", K.NOVA, "every 8s, 12 piercing shots fly out all round her",
			Color(0.30, 0.92, 0.90), 12.0, 0.95),
		_petal(&"twin", "Twin Petal", K.MULTISHOT, "every projectile of hers comes in twos, and her blows crit 15% more often",
			Color(0.66, 0.36, 0.92), 2.0, 0.82),
		_petal(&"mend", "Mending Petal", K.MEND, "she heals 0.2% of her health every second",
			Color(0.36, 0.82, 0.30), 0.002, 0.68),
		_petal(&"burst", "Burst Petal", K.SPLASH, "her basic shots burst on landing (60% to all round)",
			Color(1.00, 0.55, 0.15), 0.6, 0.52),
		_petal(&"sniper", "Far-Shot Petal", K.SNIPER, "she keeps shooting at the army far from her",
			Color(1.00, 0.90, 0.25), 0.7, 0.36),
		_petal(&"frost", "Wilting Petal", K.AURA, "an aura round her hurts and slows (move and attack)",
			Color(0.25, 0.45, 1.00), 0.35, 0.20),
	]
	out[0].period = 8.0
	out[4].period = 1.2
	# Every petal grows with her RAGE (her enrage surges): +25% power a surge.
	return out
