extends Node

## Plays the opening of a Roguelike run through the real screen: arrange, fight,
## pick a reward, shop, and checks each step. Run:
##   godot --headless --audio-driver Dummy res://tools/rogue_smoke_test.tscn

var _passed := 0
var _failed := 0
var scn


func _check(label: String, ok: bool, detail := "") -> void:
	if ok:
		_passed += 1
		print("  ok    ", label)
	else:
		_failed += 1
		print("  FAIL  ", label, " ", detail)


func _wait_phase(p: String, limit := 240.0) -> bool:
	var t := 0.0
	while scn.phase != p and t < limit:
		await get_tree().process_frame
		t += get_process_delta_time()
	return scn.phase == p


func _ready() -> void:
	Engine.time_scale = 4.0
	GameSetup.debug_seed = 4321
	scn = load("res://scenes/rogue.tscn").instantiate()
	add_child(scn)
	await get_tree().process_frame
	var run: RogueRun = scn.run
	_check("the run opens on the draft", scn.phase == "draft" and scn._cards.get_child_count() == 3 and scn._cards2.get_child_count() == 3)
	scn._on_draft(0)
	scn._on_draft(0)
	_check("each pick goes onto the board", scn.board.living_units_of(RogueRun.PLAYER).size() == 2)
	scn._on_draft(0)
	_check("the run opens on level 1, a battle", scn.phase == "prep" and run.level == 0)
	_check("your three starting units are on the board", scn.board.living_units_of(RogueRun.PLAYER).size() == 3)
	_check("and the enemy is shown", scn.board.living_units_of(RogueRun.ENEMY).size() >= 2)
	var arch: Vector2i = run.roster[1].cell
	scn._on_drag(arch, Vector2i(1, 8))
	_check("dragging moves a unit", run.index_at(Vector2i(1, 8)) == 1 and scn.board.unit_at(Vector2i(1, 8)) != null)
	scn._on_pressed(Vector2i(1, 8))
	# A sturdier start, so the walk-through reaches the rewards and the shop.
	run.add_relic(&"iron_hide")
	run.add_relic(&"whetstone")
	_check("tapping it shows its details", scn._info.text.contains("health"))
	var cleared := 0
	var shops := 0
	for step in 6:
		if run.is_over():
			break
		if scn.phase == "shop":
			shops += 1
			run.cash = 40
			scn._refresh()
			_check("the shop has stock", scn._cards.get_child_count() >= 3)
			scn._on_buy(0)
			_check("buying spends cash", run.cash < 40, scn._status.text)
			scn._on_fight()
			continue
		scn._player.speed = 8.0
		scn.start_fight()
		_check("level %d: the fight plays" % (run.level + 1), scn.phase == "battle")
		var lvl := run.level
		var t := 0.0
		while scn.phase == "battle" and t < 400.0:
			await get_tree().process_frame
			t += get_process_delta_time()
		await get_tree().create_timer(1.5).timeout
		_check("level %d: the fight ends" % (lvl + 1), scn.phase != "battle")
		if scn.phase == "reward":
			cleared += 1
			_check("a win offers three rewards", scn._cards.get_child_count() == 3)
			scn._on_take(0)
			_check("taking one moves on", run.level == lvl + 1 and scn.phase != "reward")
	print("  (cleared %d, shops %d, lives %d, level %d)" % [cleared, shops, run.lives, run.level + 1])
	_check("the run got somewhere", run.level >= 3 or run.is_over())
	Engine.time_scale = 1.0
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)
