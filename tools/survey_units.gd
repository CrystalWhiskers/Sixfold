extends SceneTree

## Every unit in the roster, swapped into a Warden's slot at the same tier, against
## the line with the Warden: 50% = exactly as good as a Warden there. A rough survey
## for spotting outliers, not a verdict — supports and summoners read low by design.
##
##   godot --headless --script res://tools/survey_units.gd   (SURVEY_RUNS, default 120)

var _roster: LoadoutData = null
var _runs := 120


func _pick(id: String) -> UnitData:
	for u in _roster.units:
		if String(u.id) == id:
			return u
	return null


func _line(board: BoardModel, team: int, spec: Array) -> void:
	var cells := board.deploy_cells(BoardModel.TEAM_A)
	if team == BoardModel.TEAM_B:
		var flipped: Array[Vector2i] = []
		for c in cells:
			flipped.append(BoardModel.mirror(c))
		cells = flipped
	var i := 0
	for row in spec:
		board.force_place(UnitInstance.create(BoardModel.at_tier(_pick(row[0]), row[1]), team), cells[i])
		i += 1


func _run(a: Array, b: Array) -> float:
	var wins := [0, 0]
	for i in _runs:
		BoardModel.reset_map()
		var board := BoardModel.new()
		_line(board, BoardModel.TEAM_A, a)
		_line(board, BoardModel.TEAM_B, b)
		var sim := CombatSim.new()
		sim.setup(board, i * 37 + 11)
		var w := sim.run()
		if w >= 0:
			wins[w] += 1
	return float(wins[0]) / maxf(float(wins[0] + wins[1]), 1.0) * 100.0


func _at(who: String, tier: int) -> Array:
	## Melee units take the front slot against a Warden there; anything with reach
	## takes the second slot against an Archer there, so a bow is not judged as a wall.
	if _pick(who).attack_type != UnitData.AttackType.MELEE:
		return [["warden", 2], [who, tier], ["warden", 1], ["archer", 1], ["seraph", 1]]
	return [[who, tier], ["archer", 2], ["warden", 1], ["archer", 1], ["seraph", 1]]


func _control(who: String, tier: int) -> Array:
	return _at("archer" if _pick(who).attack_type != UnitData.AttackType.MELEE else "warden", tier)


func _initialize() -> void:
	_roster = load("res://data/loadouts/roster.tres") as LoadoutData
	if OS.has_environment("SURVEY_RUNS"):
		_runs = int(OS.get_environment("SURVEY_RUNS"))
	print("\nunit          T2      T5")
	for d in _roster.units:
		var id := String(d.id)
		if OS.has_environment("SURVEY_ONLY") and not OS.get_environment("SURVEY_ONLY").split(",").has(id):
			continue
		var t2 := _run(_at(id, 2), _control(id, 2))
		var t5 := _run(_at(id, 5), _control(id, 5))
		print("  %-12s %-6s %5.1f%%  %5.1f%%" % [id, "melee" if d.attack_type == UnitData.AttackType.MELEE else "reach", t2, t5])
	quit()
