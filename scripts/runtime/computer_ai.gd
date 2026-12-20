class_name ComputerAI
extends RefCounted

## The computer's side in Battle the Computer: how it merges, where it stands its
## units, and which buffs it takes.
##
## Easy plays the way the computer always did: units wherever they landed, a few
## merges, and buffs picked at random. Normal and Hard think about it:
##
## - Merges: everything that can merge does, highest tiers first.
## - Formation: each unit has a role (tank, fighter, diver, support, ranged, post),
##   and the round's tactic says where each role stands:
##     PHALANX   — a wall of tanks and fighters across the front, support behind
##                 them, the ranged in the back middle.
##     PINCER    — the melee split onto both wings to wrap round, the ranged in the
##                 back middle, divers on the outer edges.
##     SPEARHEAD — everything stacked into one third of the field to break through
##                 it: the third where the player's last formation was weakest.
## - Tactics: it starts with a Phalanx. Normal keeps a tactic until it loses with
##   it, then moves on to the next. Hard reads the player's last formation — lots of
##   ranged in the back calls for a Pincer to reach them, a lopsided line for a
##   Spearhead into the thin side — and never repeats a tactic that just lost.
## - Buffs: scored, not random — buffs for the units it actually has, team-wide
##   stat buffs, and one-shot gifts when there is room for them. Hard rerolls a poor
##   hand once.

enum Level { EASY, NORMAL, HARD }
enum Tactic { PHALANX, PINCER, SPEARHEAD }
const TACTIC_NAMES := ["Phalanx", "Pincer", "Spearhead"]
const TACTIC_NOTES := [
	"a wall of melee across the front, its ranged behind",
	"its melee split onto both wings to wrap round you",
	"everything stacked into one third of the field",
]
const LEVEL_NAMES := ["Easy", "Normal", "Hard"]

var level: Level = Level.NORMAL
var tactic: Tactic = Tactic.PHALANX
## Which third of the field (0 left, 1 middle, 2 right) a Spearhead goes into.
var spear_third := 1
## Tactic -> rounds lost with it.
var losses: Dictionary = {}
var _last_used: Tactic = Tactic.PHALANX
var _lost_last := false


static func level_name(l: int) -> String:
	return LEVEL_NAMES[clampi(l, 0, LEVEL_NAMES.size() - 1)]


static func describe_level(l: int) -> String:
	match l:
		Level.EASY:
			return "Places units where they land and picks buffs at random."
		Level.HARD:
			return "Reads your last formation and counters it; never repeats a tactic that lost."
	return "Merges everything, forms up by role, and changes tactic when it loses."


func tactic_line() -> String:
	if level == Level.EASY:
		return ""
	return "The computer forms a %s: %s." % [TACTIC_NAMES[tactic], TACTIC_NOTES[tactic]]


# --- Rounds -------------------------------------------------------------------

func record(won: bool) -> void:
	## The round it just fought with `tactic` is over.
	_last_used = tactic
	_lost_last = not won
	if not won:
		losses[tactic] = int(losses.get(tactic, 0)) + 1


func choose_tactic(enemy_seen: Array, width: int) -> Tactic:
	## Picks the coming round's tactic from how the last ones went and, on Hard, from
	## the player's last formation (`enemy_seen`: [{data, cell}]).
	if level == Level.EASY:
		return tactic
	spear_third = _weakest_third(enemy_seen, width)
	if level == Level.NORMAL:
		if _lost_last:
			tactic = ((int(_last_used) + 1) % TACTIC_NAMES.size()) as Tactic
		return tactic
	# Hard: read the player.
	var want := Tactic.PHALANX
	var ranged := 0
	var thirds := [0.0, 0.0, 0.0]
	var total := 0.0
	for e in enemy_seen:
		var d: UnitData = e.data
		if d == null:
			continue
		if d.attack_type == UnitData.AttackType.RANGED:
			ranged += 1
		var w := float(maxi(d.tier, 1))
		thirds[_third_of(Vector2i(e.cell).x, width)] += w
		total += w
	if not enemy_seen.is_empty() and float(ranged) / float(enemy_seen.size()) >= 0.5:
		want = Tactic.PINCER   # their strength is in the back: go round to it
	elif total > 0.0 and thirds.min() <= total * 0.18:
		want = Tactic.SPEARHEAD   # a thin side: break through it
	if _lost_last and want == _last_used:
		# Never the same thing twice after it lost: the least-beaten other tactic.
		var best := -1
		for t in TACTIC_NAMES.size():
			if t == int(_last_used):
				continue
			if best < 0 or int(losses.get(t, 0)) < int(losses.get(best, 0)):
				best = t
		want = best as Tactic
	tactic = want
	return tactic


static func _third_of(x: int, width: int) -> int:
	return clampi(x * 3 / maxi(width, 1), 0, 2)


static func _weakest_third(enemy_seen: Array, width: int) -> int:
	var thirds := [0.0, 0.0, 0.0]
	for e in enemy_seen:
		var d: UnitData = e.data
		if d != null:
			thirds[_third_of(Vector2i(e.cell).x, width)] += float(maxi(d.tier, 1))
	# Thin itself, and away from where they are thick: a third next to their strength
	# counts a share of it.
	var best := 1
	var best_s := INF
	for i in 3:
		var s: float = thirds[i]
		for j in [i - 1, i + 1]:
			if j >= 0 and j < 3:
				s += float(thirds[j]) * 0.3
		if s < best_s:
			best_s = s
			best = i
	return best


# --- Merging ------------------------------------------------------------------

func merge(board: BoardModel, team: int, easy_limit: int) -> int:
	## Easy: at most `easy_limit` merges, the first pairs it finds. Otherwise every
	## merge there is, the highest tiers first, until nothing can merge.
	var done := 0
	var bound := board.units_of(team).size()
	while done < bound:
		if level == Level.EASY and done >= easy_limit:
			break
		var pair := _best_pair(board, team)
		if pair.is_empty():
			break
		board.merge(pair[0], pair[1], pair[1].cell)
		done += 1
	return done


func _best_pair(board: BoardModel, team: int) -> Array:
	var mine := board.units_of(team)
	var best: Array = []
	var best_tier := -1
	for a in mine:
		for b in mine:
			if a == b or not board.can_merge(a, b):
				continue
			if level == Level.EASY:
				return [a, b]
			if a.data.tier > best_tier:
				best_tier = a.data.tier

				best = [a, b]
	return best


# --- Formation ----------------------------------------------------------------

static func role_of(d: UnitData) -> StringName:
	if d == null:
		return &"fighter"
	if not d.can_move:
		return &"post"
	var k := d.ability.kind if d.ability != null else -1
	if k in [AbilityData.Kind.BLINK_STRIKE, AbilityData.Kind.CHARGE, AbilityData.Kind.POSSESS]:
		return &"diver"
	if k in [AbilityData.Kind.BURST_HEAL, AbilityData.Kind.SPEED_AURA, AbilityData.Kind.MANA_AURA,
			AbilityData.Kind.MEND, AbilityData.Kind.BANNER, AbilityData.Kind.REVIVE,
			AbilityData.Kind.RAISE, AbilityData.Kind.BUILD]:
		return &"support"
	if d.attack_type == UnitData.AttackType.RANGED:
		return &"ranged"
	if k in [AbilityData.Kind.TAUNT, AbilityData.Kind.REFLECT, AbilityData.Kind.SHELL,
			AbilityData.Kind.SHIELD]:
		return &"tank"
	# A sturdy melee body with not much bite is a tank; the rest are fighters.
	if d.max_hp >= d.attack_damage * 14.0:
		return &"tank"
	return &"fighter"


func arrange(board: BoardModel, team: int) -> void:
	## Stands every unit of `team` where the tactic wants its role. Easy leaves the
	## board as it is.
	if level == Level.EASY:
		return
	var cells := board.deploy_cells(team)
	if cells.is_empty():
		return
	var front := cells[0].y
	var back := cells[0].y
	for c in cells:
		front = maxi(front, c.y) if team == BoardModel.TEAM_A else mini(front, c.y)
		back = mini(back, c.y) if team == BoardModel.TEAM_A else maxi(back, c.y)
	var depth_max := absi(front - back)
	var units := board.units_of(team)
	# The strongest choose first, so they get the best spots for their role.
	units.sort_custom(func(a, b):
		if a.data.tier != b.data.tier:
			return a.data.tier > b.data.tier
		return a.uid < b.uid)
	for u in units:
		board.remove(u)
	var taken := {}
	for u in units:
		var role := role_of(u.data)
		var best := Vector2i(-1, -1)
		var best_s := INF
		for c in cells:
			if taken.has(c) or not board.is_empty(c):
				continue
			var s := _score(c, role, absi(front - c.y), depth_max, BoardModel.WIDTH)
			if s < best_s:
				best_s = s
				best = c
		if best == Vector2i(-1, -1) or not board.place(u, best):
			# Nowhere it wants: anywhere it can stand.
			for c in cells:
				if not taken.has(c) and board.place(u, c):
					best = c
					break
		taken[best] = true


func _score(c: Vector2i, role: StringName, d: int, depth_max: int, width: int) -> float:
	## Lower is better: how much `role` wants to stand on `c`, `d` rows behind the
	## front of its half.
	var cx := float(width - 1) * 0.5
	var side := absf(float(c.x) - cx)
	var lane := 0.0
	match tactic:
		Tactic.PHALANX:
			lane = side * 0.4
		Tactic.PINCER:
			# Melee on the wings; the rest stay central.
			lane = (cx - side) * 0.9 if role in [&"tank", &"fighter", &"diver"] else side * 0.5
		Tactic.SPEARHEAD:
			var mid := (float(spear_third) + 0.5) * float(width) / 3.0 - 0.5
			lane = absf(float(c.x) - mid) * 1.6
	match role:
		&"tank":
			return float(d) * 10.0 + lane
		&"fighter":
			return absf(float(d) - 0.5) * 8.0 + lane
		&"diver":
			# The flanks, near the front, to slip round the line.
			return float(d) * 4.0 + (cx - side) * 1.5 + (lane * 0.5 if tactic == Tactic.SPEARHEAD else 0.0)
		&"support":
			return absf(float(d) - 1.5) * 6.0 + lane
		&"post":
			return absf(float(d) - float(depth_max) * 0.5) * 4.0 + lane
	# Ranged (and anything else): the back.
	return float(depth_max - d) * 5.0 + lane


# --- Buffs --------------------------------------------------------------------

func pick_buff(options: Array, board: BoardModel, team: int,
		rng: RandomNumberGenerator) -> BuffData:
	if options.is_empty():
		return null
	if level == Level.EASY:
		return options[rng.randi_range(0, options.size() - 1)]
	var best: BuffData = null
	var best_s := -INF
	for b in options:
		var s := buff_score(b, board, team) + rng.randf() * (0.6 if level == Level.NORMAL else 0.2)
		if s > best_s:
			best_s = s
			best = b
	return best


func best_score(options: Array, board: BoardModel, team: int) -> float:
	var top := -INF
	for b in options:
		top = maxf(top, buff_score(b, board, team))
	return top


static func buff_score(b: BuffData, board: BoardModel, team: int) -> float:
	## How much this buff is worth to `team` right now.
	var mine := board.units_of(team)
	if b.unit_id != &"":
		# For particular units: worth it only for the ones it has, more the more it has.
		var weight := 0.0
		for u in mine:
			if u.data.id == b.unit_id or b.also_units.has(u.data.id):
				weight += float(maxi(u.data.tier, 1))
		return 0.2 if weight <= 0.0 else 2.0 + 1.2 * weight
	var free := board.free_deploy_cells(team).size()
	match b.kind:
		BuffData.Kind.STAT, BuffData.Kind.PERCENT_HP_DAMAGE:
			return 3.2
		BuffData.Kind.REGEN, BuffData.Kind.ROUND_SHIELD:
			return 2.6
		BuffData.Kind.EXTRA_DRAW:
			return 2.4 if free >= 6 else 1.0
		BuffData.Kind.MERGE_EXTRA_UNIT, BuffData.Kind.MERGE_EXTRA_TIER, BuffData.Kind.WILD_MERGE:
			return 2.5
		BuffData.Kind.FULL_ROSTER:
			return 2.0
		BuffData.Kind.BOARD_FILL:
			return 1.0 + float(free) / 6.0
		BuffData.Kind.TIER_GIFT:
			return 3.0
		BuffData.Kind.MIMIC:
			var top := 0
			for u in mine:
				top = maxi(top, u.data.tier)
			return 1.5 + float(top) * 0.5
		BuffData.Kind.SACRIFICE:
			return 1.5 if mine.size() >= 6 else 0.5
	return 1.5
