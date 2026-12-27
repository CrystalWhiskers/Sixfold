extends Node2D

## The Roguelike mode's screen: a run of levels (RogueRun) on one board. Between
## fights you arrange and merge your formation, pick rewards and shop; in a fight
## it plays out like any battle, with your units' traits (RogueHooks) on top.

const BOARD_AREA := Rect2(60.0, 100.0, 600.0, 790.0)
const MENU_SCENE := "res://scenes/menu.tscn"
const SPEEDS: Array[float] = [1.0, 2.0, 4.0]

var run := RogueRun.new()
var board: BoardModel = null
var phase := "prep"
var sim: CombatSim = null

var _view: BoardView = null
var _player: BattlePlayer = null
var _speed_idx := 0
var _selected := Vector2i(-1, -1)

var _title: Label
var _stats: Label
var _path: RichTextLabel
var _relics: RichTextLabel
var _info: Label
var _cards: HBoxContainer
var _cards2: HBoxContainer
var _status: Label
var _banner: Label
var _fight_btn: Button
var _sell_btn: Button
var _speed_btn: Button
var _extra_btn: Button


func _ready() -> void:
	Audio.play_music(GameSetup.roll_battle_track())
	var bg := CanvasLayer.new()
	bg.layer = -5
	add_child(bg)
	var fill := ColorRect.new()
	fill.color = Color(0.07, 0.08, 0.11)
	fill.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.add_child(fill)

	run.start(GameSetup.debug_seed if GameSetup.debug_seed != 0 else int(Time.get_unix_time_from_system()))
	_view = BoardView.new()
	_view.player_team = RogueRun.PLAYER
	add_child(_view)
	_view.fit_to(BOARD_AREA)
	_view.drag_dropped.connect(_on_drag)
	_view.cell_pressed.connect(_on_pressed)
	_player = BattlePlayer.new()
	_player.voice_team = RogueRun.PLAYER
	add_child(_player)
	_player.finished.connect(_on_fight_over)
	_build_ui()
	_enter_level()


# --- UI ---------------------------------------------------------------------------

func _label(at: Vector2, size: int, color: Color, width := 672.0) -> Label:
	var l := Label.new()
	l.position = at
	l.size = Vector2(width, 0.0)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_constant_override("outline_size", 4)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	return l


func _rich(at: Vector2, size: int) -> RichTextLabel:
	var r := RichTextLabel.new()
	r.bbcode_enabled = true
	r.fit_content = true
	r.scroll_active = false
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r.position = at
	r.size = Vector2(672, 0)
	r.add_theme_font_size_override("normal_font_size", size)
	r.add_theme_font_size_override("bold_font_size", size)
	return r


func _button(text: String, handler: Callable, w := 150.0) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(w, 54)
	b.add_theme_font_size_override("font_size", 16)
	b.pressed.connect(Audio.play_confirm)
	b.pressed.connect(handler)
	return b


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(root)
	_title = _label(Vector2(24, 8), 20, Color(0.98, 0.88, 0.62))
	root.add_child(_title)
	_stats = _label(Vector2(24, 10), 18, Color(0.95, 0.95, 0.95))
	_stats.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	root.add_child(_stats)
	_path = _rich(Vector2(24, 42), 14)
	root.add_child(_path)
	_relics = _rich(Vector2(24, 66), 13)
	root.add_child(_relics)
	_banner = _label(Vector2(24, 440), 46, Color.WHITE)
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.add_theme_constant_override("outline_size", 10)
	_banner.visible = false
	root.add_child(_banner)
	_info = _label(Vector2(24, 918), 13, Color(0.86, 0.90, 0.98))
	root.add_child(_info)
	_cards = HBoxContainer.new()
	_cards.position = Vector2(16, 976)
	_cards.size = Vector2(688, 0)
	_cards.add_theme_constant_override("separation", 8)
	_cards.alignment = BoxContainer.ALIGNMENT_CENTER
	root.add_child(_cards)
	_cards2 = HBoxContainer.new()
	_cards2.position = Vector2(16, 1094)
	_cards2.size = Vector2(688, 0)
	_cards2.add_theme_constant_override("separation", 8)
	_cards2.alignment = BoxContainer.ALIGNMENT_CENTER
	root.add_child(_cards2)
	_status = _label(Vector2(24, 894), 14, Color(0.95, 0.88, 0.60))
	root.add_child(_status)
	var row := HBoxContainer.new()
	row.position = Vector2(24, 1196)
	row.add_theme_constant_override("separation", 8)
	root.add_child(row)
	_fight_btn = _button("Fight", _on_fight)
	row.add_child(_fight_btn)
	_extra_btn = _button("Reroll", _on_extra, 130)
	row.add_child(_extra_btn)
	_sell_btn = _button("Sell", _on_sell, 120)
	row.add_child(_sell_btn)
	_speed_btn = _button("Speed x1", _on_speed, 120)
	row.add_child(_speed_btn)
	row.add_child(_button("Menu", _on_menu, 120))


func _card(parent: Container, title: String, body: String, btn: String, cb: Callable, tint: Color,
		enabled := true, h := 110.0) -> void:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(222, h)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.12, 0.13, 0.17, 0.96)
	sb.border_color = tint
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(6)
	panel.add_theme_stylebox_override("panel", sb)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 2)
	panel.add_child(col)
	var t := Label.new()
	t.text = title
	t.add_theme_font_size_override("font_size", 15)
	t.add_theme_color_override("font_color", tint)
	col.add_child(t)
	var b := Label.new()
	b.text = body
	b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	b.custom_minimum_size = Vector2(208, 0)
	b.size_flags_vertical = Control.SIZE_EXPAND_FILL
	b.add_theme_font_size_override("font_size", 11)
	b.add_theme_color_override("font_color", Color(0.85, 0.87, 0.92))
	col.add_child(b)
	var bt := Button.new()
	bt.text = btn
	bt.disabled = not enabled
	bt.add_theme_font_size_override("font_size", 13)
	bt.pressed.connect(Audio.play_confirm)
	bt.pressed.connect(cb)
	col.add_child(bt)
	parent.add_child(panel)


func _clear_cards() -> void:
	for c in _cards.get_children() + _cards2.get_children():
		c.get_parent().remove_child(c)
		c.queue_free()


static func offer_tint(o: Dictionary) -> Color:
	if o.kind == "relic":
		return Color(0.60, 0.85, 1.0)
	if RogueContent.is_special(o.id):
		return RogueContent.SPECIALS[o.id].accent.lightened(0.25)
	return Color(0.92, 0.92, 0.92) if (o.get("traits", []) as Array).is_empty() else Color(0.75, 0.95, 0.65)


# --- Flow -------------------------------------------------------------------------

func _enter_level() -> void:
	_banner.visible = false
	_selected = Vector2i(-1, -1)
	if run.is_over():
		_show_end()
		return
	if run.drafting():
		phase = "draft"
		_status.text = "Choose your starting units: %d more to pick." % run.draft_left
		_rebuild_board()
		_refresh()
		return
	if run.node() == "shop":
		phase = "shop"
		run.roll_shop()
		_status.text = "A shop. Spend your cash, then leave when you are ready."
	else:
		phase = "prep"
		_status.text = "Drag to arrange. Drop a unit on its twin to merge. The enemy is above."
		if run.node() == "boss":
			_status.text = "The boss level: a warlord and its guard. Set up carefully."
	_rebuild_board()
	_refresh()


func _rebuild_board() -> void:
	BoardModel.reset_map()
	board = BoardModel.new()
	var hooks := RogueHooks.new()
	if phase == "shop" or phase == "draft":
		run.build_board(board, hooks, false)
	else:
		run.build_board(board, hooks)
	_view.interactive = true
	_view.set_fog(false)
	_view.bind(board)


func _refresh() -> void:
	_title.text = "Roguelike — level %d of %d: %s" % [run.level + 1, RogueRun.LEVELS.size(), run.level_name()]
	_stats.text = "♥ %d   $%d" % [run.lives, run.cash]
	var parts: Array[String] = []
	for i in RogueRun.LEVELS.size():
		var n := run.level_name(i)
		var s := n.substr(0, 1) if n != "Shop" else "$"
		if n == "Boss":
			s = "BOSS"
		if i < run.level:
			parts.append("[color=#667]%s[/color]" % s)
		elif i == run.level:
			parts.append("[b][color=#ffd870]%s[/color][/b]" % ("[" + s + "]"))
		else:
			parts.append(("[color=#e07070]%s[/color]" if n == "Elite" or n == "Boss" else "[color=#aab]%s[/color]") % s)
	_path.text = "Path: " + "  ".join(parts) + "    [color=#99a]Units %d/%d[/color]" % [run.roster.size(), run.cap()]
	var rl: Array[String] = []
	for id in run.relics:
		var combined := bool(RogueContent.RELICS[id].get("combined", false))
		rl.append(("[color=#ffd070]%s[/color]" if combined else "[color=#9cd8ff]%s[/color]") % RogueContent.RELICS[id].name)
	_relics.text = "Relics: " + (", ".join(rl) if not rl.is_empty() else "[color=#778]none yet[/color]")
	_refresh_info()
	_refresh_cards()
	_refresh_buttons()


func _refresh_buttons() -> void:
	var between := phase == "prep" or phase == "shop"
	_fight_btn.visible = phase != "battle"
	_fight_btn.disabled = phase == "reward" or phase == "draft"
	match phase:
		"prep": _fight_btn.text = "Fight"
		"shop": _fight_btn.text = "Leave Shop"
		"reward": _fight_btn.text = "Pick one"
		"draft": _fight_btn.text = "Pick %d" % run.draft_left
		"over": _fight_btn.text = "New Run"
	_extra_btn.visible = phase == "shop" or (phase == "reward")
	_extra_btn.text = "Reroll $%d" % RogueRun.REROLL_COST if phase == "shop" else "Skip (+$2)"
	_extra_btn.disabled = phase == "shop" and run.cash < RogueRun.REROLL_COST
	var i := run.index_at(_selected)
	_sell_btn.visible = between
	_sell_btn.disabled = i < 0 or run.roster.size() <= 1
	_sell_btn.text = "Sell" if i < 0 else "Sell +$%d" % run.sell_value(run.roster[i])
	_speed_btn.text = "Speed x%d" % int(SPEEDS[_speed_idx])


func _refresh_info() -> void:
	var i := run.index_at(_selected)
	if i < 0:
		if phase == "prep" or phase == "shop":
			_info.text = "Tap a unit to see it. Twins merge a tier up. Two different special units of the same tier may have a recipe: try merging them."
		else:
			_info.text = ""
		return
	var e: Dictionary = run.roster[i]
	var d := RogueContent.unit_for(e.id, int(e.tier))
	var lines: Array[String] = ["%s T%d — %s, %d health, %d attack" % [RogueContent.unit_for(e.id, 1).display_name, int(e.tier), d.range_name(),
		roundi(d.max_hp), roundi(d.attack_damage)]]
	for t in e.traits:
		lines.append(RogueContent.trait_line(t))
	if (e.traits as Array).is_empty():
		lines.append("No traits.")
	_info.text = "\n".join(lines)


func _refresh_cards() -> void:
	_clear_cards()
	match phase:
		"draft":
			for i in run.draft.size():
				var o: Dictionary = run.draft[i]
				_card(_cards if i < 3 else _cards2, RogueRun.offer_name(o), RogueRun.offer_text(o), "Take",
					_on_draft.bind(i), offer_tint(o), true, 100.0)
		"reward":
			for i in run.rewards.size():
				var o: Dictionary = run.rewards[i]
				_card(_cards, RogueRun.offer_name(o), RogueRun.offer_text(o), "Take", _on_take.bind(i), offer_tint(o), true, 170.0)
		"shop":
			for i in run.shop.size():
				var o: Dictionary = run.shop[i]
				var row := _cards if i < 3 else _cards2
				_card(row, RogueRun.offer_name(o), RogueRun.offer_text(o), "Buy $%d" % int(o.price), _on_buy.bind(i),
					offer_tint(o), run.cash >= int(o.price), 100.0)
	if phase == "prep" or phase == "shop":
		var row2 := _cards if phase == "prep" else _cards2
		for r in run.relic_combos():
			var res: Dictionary = RogueContent.RELICS[r[2]]
			_card(row2, "Combine: " + String(res.name), "%s + %s → %s" % [RogueContent.RELICS[r[0]].name,
				RogueContent.RELICS[r[1]].name, res.text], "Combine", _on_combine.bind(r[0], r[1]),
				Color(1.0, 0.82, 0.40), true, 100.0)


# --- Input ------------------------------------------------------------------------

func _on_pressed(cell: Vector2i) -> void:
	if phase == "battle":
		return
	_selected = cell if run.index_at(cell) >= 0 else Vector2i(-1, -1)
	_refresh_info()
	_refresh_buttons()


func _on_drag(from: Vector2i, to: Vector2i) -> void:
	if phase != "prep" and phase != "shop":
		return
	var before_found := run.found.size()
	var what := run.move_unit(from, to)
	if what == "merged":
		Audio.play_merge()
		var e: Dictionary = run.roster[run.index_at(to)]
		var d := RogueContent.unit_for(e.id, int(e.tier))
		_status.text = ("New recipe! " if run.found.size() > before_found else "Merged: ") + "%s T%d." % [RogueContent.unit_for(e.id, 1).display_name, int(e.tier)]
		_selected = to
	elif what != "":
		_selected = to
	_rebuild_board()
	if what == "merged":
		_view.flash_cells([to], Color(1.0, 0.9, 0.5, 0.6), 0.5)
	_refresh()


func _on_sell() -> void:
	var v := run.sell(_selected)
	if v > 0:
		_status.text = "Sold for $%d." % v
	_selected = Vector2i(-1, -1)
	_rebuild_board()
	_refresh()


func _on_take(i: int) -> void:
	var o: Dictionary = run.rewards[i]
	var room := run.roster.size() < run.cap()
	run.take_reward(i)
	_status.text = "Took %s." % RogueRun.offer_name(o) if o.kind == "relic" or room \
		else "No room for %s, so it was sold." % RogueRun.offer_name(o)
	_enter_level()


func _on_draft(i: int) -> void:
	var o: Dictionary = run.draft[i]
	run.take_draft(i)
	_enter_level()
	if run.drafting():
		_status.text = "Took %s. %d more to pick." % [RogueRun.offer_name(o), run.draft_left]
	else:
		_status.text = "Took %s. Your run begins: arrange them and fight." % RogueRun.offer_name(o)


func _on_buy(i: int) -> void:
	var o: Dictionary = run.shop[i]
	var r := run.buy(i)
	_status.text = "Bought %s." % RogueRun.offer_name(o) if r == "ok" else r
	_rebuild_board()
	_refresh()


func _on_combine(a: StringName, b: StringName) -> void:
	var out := run.combine_relics(a, b)
	if out != &"":
		Audio.play_merge()
		_status.text = "Combined into %s!" % RogueContent.RELICS[out].name
	_refresh()


func _on_extra() -> void:
	if phase == "shop":
		if run.reroll_shop():
			_status.text = "New stock."
		_refresh()
	elif phase == "reward":
		run.rewards.clear()
		run.cash += 2
		_enter_level()


func _on_speed() -> void:
	_speed_idx = (_speed_idx + 1) % SPEEDS.size()
	_player.speed = SPEEDS[_speed_idx]
	_refresh_buttons()


func _on_menu() -> void:
	_player.stop()
	get_tree().change_scene_to_file(MENU_SCENE)


func _on_fight() -> void:
	match phase:
		"shop":
			run.leave_shop()
			_enter_level()
		"over":
			run.start(int(Time.get_unix_time_from_system()))
			_enter_level()
		"prep":
			start_fight()


func start_fight() -> void:
	## The fight for this level, simulated in full and then played back.
	if phase != "prep":
		return
	phase = "battle"
	_selected = Vector2i(-1, -1)
	_rebuild_board()
	var hooks := RogueHooks.new()
	BoardModel.reset_map()
	board = BoardModel.new()
	run.build_board(board, hooks)
	_view.bind(board)
	_view.interactive = false
	sim = CombatSim.new()
	sim.rogue = hooks
	sim.setup(board, run.rng.randi())
	sim.run()
	Audio.play_round_start()
	_status.text = "Fighting..."
	_refresh()
	_player.speed = SPEEDS[_speed_idx]
	_player.play(_view, sim.events, sim.unit_map())


func _on_fight_over(_winner: int) -> void:
	_player.stop()
	var won := sim.result() == RogueRun.PLAYER
	var was := run.node()
	_banner.text = ("VICTORY" if was == "boss" else "LEVEL CLEARED") if won else "DEFEATED"
	_banner.add_theme_color_override("font_color", Color(0.55, 0.90, 0.55) if won else Color(0.95, 0.45, 0.40))
	_banner.visible = true
	await get_tree().create_timer(1.2).timeout
	if not is_inside_tree():
		return
	_banner.visible = false
	run.finish_level(won)
	if won and not run.won:
		phase = "reward"
		run.roll_rewards()
		_status.text = "Level cleared! +cash. Pick a reward."
		_rebuild_board()
		_view.interactive = false
		_refresh()
		return
	if not won and not run.lost:
		_status.text = "Defeated: you lose a life. On to the next level." if was != "boss" else "Defeated: you lose a life. Try the boss again."
	_enter_level()
	if not won and not run.lost:
		_status.text = "Defeated: you lose a life." + (" Try the boss again." if was == "boss" else " On to the next level.")


func _show_end() -> void:
	phase = "over"
	_banner.text = "RUN WON!" if run.won else "RUN OVER"
	_banner.add_theme_color_override("font_color", Color(1.0, 0.85, 0.40) if run.won else Color(0.95, 0.45, 0.40))
	_banner.visible = true
	_status.text = ("You beat the boss with %d lives left." % run.lives) if run.won \
		else "Out of lives on level %d." % (run.level + 1)
	_rebuild_board()
	_view.interactive = false
	_refresh()
