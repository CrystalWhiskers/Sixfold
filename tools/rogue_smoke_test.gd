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
	scn.toggle_danger()
	_check("Risk it makes the fight dangerous: a bigger enemy", run.danger and scn._title.text.contains("DANGEROUS")
		and scn.board.living_units_of(RogueRun.ENEMY).size() >= 2 + RogueRun.DANGER_EXTRA)
	scn.toggle_danger()
	_check("and it can be turned off again", not run.danger)
	var arch: Vector2i = run.roster[1].cell
	# What was broken: something on screen swallowed every click on the board, so no
	# unit could be picked up. Nothing that takes the mouse may cover the board.
	var to := Vector2i(6, 17)
	var xf: Transform2D = scn._view.get_global_transform_with_canvas()
	var p0: Vector2 = xf * scn._view.cell_to_pos(arch)
	var blockers: Array[String] = []
	var stack: Array[Node] = [scn]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children())
		if n is Control and (n as Control).is_visible_in_tree() and (n as Control).mouse_filter != Control.MOUSE_FILTER_IGNORE \
				and (n as Control).get_global_rect().has_point(p0):
			blockers.append(String(n.name) + ":" + n.get_class())
	_check("nothing on screen covers the board and eats its clicks", blockers.is_empty(), str(blockers))
	_check("the whole valley fits on screen", not scn._view.overflows(), "tiles %.0f" % scn._view.tile_size)
	scn._on_drag(arch, to)
	_check("dragging a unit moves it", run.index_at(to) == 1 and scn.board.unit_at(to) != null)
	_check("the battlefield is the Sundered Vale", BoardModel.WIDTH == 12 and BoardModel.HEIGHT == 22)
	_check("the enemy is mostly hidden in the fog at the start", scn.hidden_count() > 0 and not scn._seen.is_empty())
	scn._on_pressed(to)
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
	# The boss level, fought live under orders.
	if run.is_over():
		run.start(99)
		run.quick_start()
	run.lives = 3
	run.level = RogueRun.LEVELS.size() - 1
	for k in 6:
		run.add_unit(RogueRun.ROSTER[k], 4, [])
	scn._enter_level()
	scn._player.speed = 4.0
	scn.start_fight()
	_check("the boss level is fought live", scn.live and scn._player.live and not scn.sim.is_finished())
	_check("with the order buttons on screen", scn._boss_row.visible and scn._orders_line.visible)
	await get_tree().create_timer(0.5).timeout
	var boss_u: UnitInstance = null
	for u in scn.sim._units:
		if u.team == RogueRun.ENEMY and u.data.id == RogueRun.BOSS_UNIT:
			boss_u = u
	var bv: UnitView = scn._view.view_for(boss_u.uid)
	_check("tapping the warlord finds it", scn.enemy_at_screen(bv.global_position) == boss_u)
	scn.focus_on(boss_u)
	_check("and focuses it", scn.hooks.focus == boss_u and scn._orders_line.text.contains("Tyrant"))
	scn.toggle_order(RogueHooks.ORDER_CHARGE)
	_check("Charge is on", scn.hooks.order == RogueHooks.ORDER_CHARGE and scn._order_btns[RogueHooks.ORDER_CHARGE].button_pressed)
	scn.toggle_order(RogueHooks.ORDER_CHARGE)
	_check("and off again", scn.hooks.order == RogueHooks.ORDER_FREE)
	_check("Rally fires", scn.use_command(&"rally"))
	await get_tree().create_timer(0.3).timeout
	_check("and its button shows the cooldown", scn._cmd_btns[&"rally"].disabled and scn._cmd_btns[&"rally"].text.contains("s"))
	var bt := 0.0
	while scn.phase == "battle" and bt < 400.0:
		await get_tree().process_frame
		bt += get_process_delta_time()
	await get_tree().create_timer(1.5).timeout
	_check("the boss fight ends", scn.phase != "battle" and not scn._boss_row.visible, "after %.0fs" % bt)
	print("  (boss: %s)" % ("won" if run.won else "lost"))
	Engine.time_scale = 1.0
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)
