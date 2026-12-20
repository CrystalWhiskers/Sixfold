extends SceneTree

## Battle the Computer: plays whole matches between two levels of the computer
## (ComputerAI) and prints who wins. Easy is the computer's old play.
##
##   godot --headless --script res://tools/measure_ai.gd
##   AI_A / AI_B (levels: 0 Easy, 1 Normal, 2 Hard; default 1 vs 0), AI_MATCHES (default 30)

const LOADOUT := "res://data/loadouts/starter.tres"


static func play_match(seed_value: int, level_a: int, level_b: int) -> Dictionary:
	var loadout := load(LOADOUT) as LoadoutData
	var board := BoardModel.new()
	var ais := [ComputerAI.new(), ComputerAI.new()]
	ais[0].level = level_a
	ais[1].level = level_b
	var rngs := [RandomNumberGenerator.new(), RandomNumberGenerator.new()]
	rngs[0].seed = seed_value * 7 + 1
	rngs[1].seed = seed_value * 7 + 2
	var wins := [0, 0]
	var seen := {0: [], 1: []}
	var tactics := {}
	var rounds := 0
	while wins[0] < MatchState.WINS_NEEDED and wins[1] < MatchState.WINS_NEEDED and rounds < 14:
		rounds += 1
		for team in 2:
			for d in loadout.draw(rngs[team], MatchState.UNITS_PER_DRAW):
				var free := board.free_deploy_cells(team)
				if free.is_empty():
					break
				board.place(UnitInstance.create(d, team), free[rngs[team].randi_range(0, free.size() - 1)])
		for team in 2:
			var ai: ComputerAI = ais[team]
			ai.merge(board, team, MatchState.UNITS_PER_DRAW)
			ai.choose_tactic(seen[1 - team], BoardModel.WIDTH)
			if OS.has_environment("AI_FORCE_TACTIC") and ai.level != ComputerAI.Level.EASY:
				ai.tactic = int(OS.get_environment("AI_FORCE_TACTIC")) as ComputerAI.Tactic
			if not OS.has_environment("AI_NO_ARRANGE"):
				ai.arrange(board, team)
			if ai.level != ComputerAI.Level.EASY:
				var key: String = ComputerAI.TACTIC_NAMES[ai.tactic]
				tactics[key] = int(tactics.get(key, 0)) + 1
		var roster: Array = []
		for u in board.all_units():
			roster.append([u, u.cell])
		for team in 2:
			var s: Array = []
			for u in board.units_of(team):
				s.append({data = u.data, cell = u.cell})
			seen[team] = s
		var sim := CombatSim.new()
		sim.setup(board, seed_value * 101 + rounds)
		var winner := sim.run()
		if winner >= 0:
			wins[winner] += 1
		for team in 2:
			ais[team].record(winner == team)
		board.clear()
		BoardModel.clear_changes()
		for r in roster:
			var u: UnitInstance = r[0]
			u.reset_for_battle()
			if not u.consumed:
				board.force_place(u, r[1])
	var champ := -1
	if wins[0] > wins[1]:
		champ = 0
	elif wins[1] > wins[0]:
		champ = 1
	return {winner = champ, wins = wins, rounds = rounds, tactics = tactics}


func _initialize() -> void:
	var a := int(OS.get_environment("AI_A")) if OS.has_environment("AI_A") else 1
	var b := int(OS.get_environment("AI_B")) if OS.has_environment("AI_B") else 0
	var n := int(OS.get_environment("AI_MATCHES")) if OS.has_environment("AI_MATCHES") else 30
	var a_wins := 0
	var b_wins := 0
	var tactics := {}
	for m in n:
		# Sides swap every match, so neither level always has the top half.
		var swap := m % 2 == 1
		var r := play_match(1000 + m, b if swap else a, a if swap else b)
		var w: int = r.winner
		if w >= 0:
			if (w == 0) != swap:
				a_wins += 1
			else:
				b_wins += 1
		for k in r.tactics:
			tactics[k] = int(tactics.get(k, 0)) + int(r.tactics[k])
	print("%s vs %s over %d matches: %s wins %d, %s wins %d, drawn %d   tactics used %s" % [
		ComputerAI.level_name(a), ComputerAI.level_name(b), n, ComputerAI.level_name(a), a_wins,
		ComputerAI.level_name(b), b_wins, n - a_wins - b_wins, str(tactics)])
	quit()
