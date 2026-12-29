extends Node2D

## The Roguelike mode's screen: a run of levels (RogueRun) on one board. Between
## fights you arrange and merge your formation, pick rewards and shop; in a fight
## it plays out like any battle, with your units' traits (RogueHooks) on top.

const BOARD_AREA := Rect2(10.0, 96.0, 700.0, 884.0)
## A smaller board while picking from cards (draft, rewards, shop), so the cards
## have room.
const COMPACT_AREA := Rect2(60.0, 96.0, 600.0, 650.0)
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
	# Behind everything, and it must not take the clicks: a full-screen rect that
	# swallowed them was why units could not be dragged.
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fill.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.add_child(fill)

	run.start(GameSetup.debug_seed if GameSetup.debug_seed != 0 else int(Time.get_unix_time_from_system()))
	_view = BoardView.new()
	_view.player_team = RogueRun.PLAYER
	# The valley is big: let its tiles shrink to fit rather than overflow the screen.
	_view.min_tile = 20.0
	add_child(_view)
	_view.fit_to(BOARD_AREA)
	_view.drag_dropped.connect(_on_drag)
	_view.cell_pressed.connect(_on_pressed)
	_build_layers()
	_player = BattlePlayer.new()
	_player.voice_team = RogueRun.PLAYER
	add_child(_player)
	_player.finished.connect(_on_fight_over)
	_player.event_played.connect(_on_event)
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
	_build_boss_row(root)


func _card(parent: Container, title: String, body: String, btn: String, cb: Callable, tint: Color,
		enabled := true, h := 110.0) -> void:
	var panel := PanelContainer.new()
	panel.clip_contents = true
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
	RogueMap.apply()
	board = BoardModel.new()
	var ph := RogueHooks.new()
	if phase == "shop" or phase == "draft":
		run.build_board(board, ph, false)
	else:
		run.build_board(board, ph)
	_board_hooks = ph
	_view.interactive = true
	_view.set_fog(false)
	_view.bind(board)
	_prep_vision()


func _refresh() -> void:
	_layout()
	_title.text = "Roguelike — level %d of %d: %s%s" % [run.level + 1, RogueRun.LEVELS.size(), run.level_name(),
		" (DANGEROUS)" if run.danger else ""]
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


var _compact := false


func _layout() -> void:
	var compact := phase == "draft" or phase == "shop" or phase == "reward"
	if compact != _compact:
		_compact = compact
		_view.fit_to(COMPACT_AREA if compact else BOARD_AREA)
	var top := (COMPACT_AREA.end.y if compact else BOARD_AREA.end.y) + 4.0
	_status.position.y = top
	_info.position.y = top + 24.0
	_cards.position.y = top + (96.0 if compact else 82.0)
	_place_row2.call_deferred()


func _place_row2() -> void:
	# Under the first row of cards, however tall its text made it.
	for row in [_cards, _cards2]:
		row.reset_size()
		row.size.x = 688.0
	_cards2.position.y = _cards.position.y + (_cards.size.y if _cards.get_child_count() > 0 else 0.0) + 8.0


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
	_extra_btn.visible = phase == "shop" or phase == "reward" or (phase == "prep" and run.can_risk())
	_extra_btn.text = "Reroll $%d" % RogueRun.REROLL_COST if phase == "shop" else "Skip (+$2)"
	if phase == "prep":
		_extra_btn.text = "Danger: ON" if run.danger else "Risk it"
		_extra_btn.add_theme_color_override("font_color", Color(1.0, 0.45, 0.35) if run.danger else Color(0.95, 0.80, 0.55))
	else:
		_extra_btn.remove_theme_color_override("font_color")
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
			_info.text = "Tap a unit to read it. Twins merge a tier up; two different specials of one tier may have a recipe. %s" % fog_note()
		else:
			_info.text = ""
		return
	var e: Dictionary = run.roster[i]
	_info.text = unit_info(RogueContent.unit_for(e.id, int(e.tier)), e.traits, false)


func unit_info(d: UnitData, traits: Array, enemy: bool) -> String:
	var lines: Array[String] = ["%s%s%s T%d — %s, %d health, %d attack" % ["Enemy " if enemy else "",
		"★ " if RogueContent.is_special(d.id) else "", RogueContent.unit_for(d.id, 1).display_name, d.tier,
		d.range_name(), roundi(d.max_hp), roundi(d.attack_damage)]]
	for t in traits:
		lines.append(RogueContent.trait_line(t))
	if traits.is_empty():
		lines.append("No traits.")
	return "\n".join(lines)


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
	if _selected.x < 0 and board != null:
		# An enemy you can see: read it too.
		var u := board.unit_at(cell)
		if u != null and u.team == RogueRun.ENEMY and not _hidden.has(u.uid):
			_info.text = unit_info(u.data, traits_of(u), true)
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
	if phase == "prep":
		toggle_danger()
	elif phase == "shop":
		if run.reroll_shop():
			_status.text = "New stock."
		_refresh()
	elif phase == "reward":
		run.rewards.clear()
		run.cash += 2
		_enter_level()


func toggle_danger() -> void:
	## A dangerous encounter: a bigger enemy, every one with a trait. Win: double
	## cash and Epic or Legendary loot. Lose: two lives.
	if phase != "prep" or not run.can_risk():
		return
	run.danger = not run.danger
	_status.text = ("DANGEROUS: +%d enemies, a tier up, all with traits. Win: double cash, Epic+ loot. Lose: %d lives." % [RogueRun.DANGER_EXTRA, RogueRun.DANGER_LIVES]) if run.danger else "Back to an ordinary fight."
	_rebuild_board()
	_refresh()


func _on_speed() -> void:
	_speed_idx = (_speed_idx + 1) % SPEEDS.size()
	_player.speed = SPEEDS[_speed_idx]
	_refresh_buttons()


func _on_menu() -> void:
	live = false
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
	hooks = RogueHooks.new()
	RogueMap.apply()
	board = BoardModel.new()
	run.build_board(board, hooks)
	_view.bind(board)
	_view.interactive = false
	_board_hooks = hooks
	_hid_views.clear()
	_prep_vision()
	sim = CombatSim.new()
	sim.rogue = hooks
	# The boss level is fought live, under your orders; every other level is
	# simulated whole and played back.
	live = run.node() == "boss"
	if live:
		hooks.commander_team = RogueRun.PLAYER
	sim.setup(board, run.rng.randi())
	if not live:
		sim.run()
	_player.live = live
	_boss_row.visible = live
	_orders_line.visible = live
	if live:
		_refresh_orders()
	Audio.play_round_start()
	_status.text = "The boss fight: tap an enemy to focus it, Hold or Charge, and use Rally and Bulwark." if live else "Fighting..."
	_refresh()
	_player.speed = SPEEDS[_speed_idx]
	_player.play(_view, sim.events, sim.unit_map())


func _on_fight_over(_winner: int) -> void:
	_player.stop()
	clear_vision()
	live = false
	_boss_row.visible = false
	_orders_line.visible = false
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


# --- Boss level controls ----------------------------------------------------------

## The boss fight runs live, this far ahead of the screen, so an order shows up
## almost at once.
const LEAD := 0.25

var hooks: RogueHooks = null
var live := false
var _boss_row: HBoxContainer = null
var _order_btns: Dictionary = {}
var _cmd_btns: Dictionary = {}
var _orders_line: Label = null


func _build_boss_row(root: Control) -> void:
	_orders_line = _label(Vector2(24, 1010), 15, Color(1.0, 0.86, 0.45))
	_orders_line.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_orders_line.visible = false
	root.add_child(_orders_line)
	_boss_row = HBoxContainer.new()
	_boss_row.position = Vector2(24, 1080)
	_boss_row.add_theme_constant_override("separation", 8)
	_boss_row.visible = false
	root.add_child(_boss_row)
	for o in [RogueHooks.ORDER_HOLD, RogueHooks.ORDER_CHARGE]:
		var b := _button(String(o).capitalize(), toggle_order.bind(o), 160)
		b.toggle_mode = true
		b.add_theme_color_override("font_pressed_color", Color(1.0, 0.85, 0.30))
		b.add_theme_color_override("font_hover_pressed_color", Color(1.0, 0.85, 0.30))
		_boss_row.add_child(b)
		_order_btns[o] = b
	for id in RogueHooks.COMMANDS:
		var cb := _button(String(RogueHooks.COMMANDS[id].name), use_command.bind(id), 160)
		cb.tooltip_text = String(RogueHooks.COMMANDS[id].note)
		_boss_row.add_child(cb)
		_cmd_btns[id] = cb


func toggle_order(o: String) -> void:
	if not live or hooks == null:
		return
	hooks.set_order(RogueHooks.ORDER_FREE if hooks.order == o else o)
	_refresh_orders()


func use_command(id: StringName) -> bool:
	if not live or hooks == null:
		return false
	return hooks.use_command(id)


func focus_on(u: UnitInstance) -> void:
	## Tap an enemy: the whole army goes for it. Tap it again to let them choose.
	if not live or hooks == null:
		return
	if u == null or hooks.focus == u:
		hooks.clear_focus()
	else:
		hooks.set_focus(u)
	_refresh_orders()


func _refresh_orders() -> void:
	if hooks == null:
		return
	for o in _order_btns:
		_order_btns[o].set_pressed_no_signal(hooks.order == o)
	for id in _cmd_btns:
		var left := hooks.command_cooldown_left(id)
		var nm := String(RogueHooks.COMMANDS[id].name)
		var txt := nm if left <= 0.0 else "%s %ds" % [nm, ceili(left)]
		if _cmd_btns[id].text != txt:
			_cmd_btns[id].text = txt
		_cmd_btns[id].disabled = left > 0.0 or not live
	var f := "none (tap an enemy)"
	if hooks.focus != null and hooks.focus.is_alive():
		f = "%s T%d" % [RogueContent.unit_for(hooks.focus.data.id, 1).display_name, hooks.focus.data.tier]
	var o := {RogueHooks.ORDER_FREE: "Free", RogueHooks.ORDER_HOLD: "Hold", RogueHooks.ORDER_CHARGE: "Charge"}
	var txt2 := "Order: %s   ·   Focus: %s" % [o[hooks.order], f]
	if hooks.bulwark_left > 0.0:
		txt2 += "   ·   BULWARK"
	_orders_line.text = txt2


func _process(_delta: float) -> void:
	if _over != null:
		_over.queue_redraw()
	if phase == "battle" and not _hidden.is_empty():
		_apply_hidden()
	if not live or sim == null:
		return
	if not sim.is_finished():
		sim.step_until(_player.clock() + LEAD)
		if sim.is_finished():
			_player.live = false
	_refresh_orders()
	if hooks.focus != null and hooks.focus.is_alive():
		var v := _view.view_for(hooks.focus.uid)
		if v != null and Engine.get_process_frames() % 20 == 0:
			_view.flash_cells([_view.pos_to_cell(v.position)], Color(1.0, 0.85, 0.30, 0.45), 0.3)


func enemy_at_screen(at: Vector2) -> UnitInstance:
	## The enemy drawn nearest a tap on the board, if the tap is on one.
	var best: UnitInstance = null
	var best_d := _view.tile_size * 0.75
	for u in sim._units:
		if u.team != RogueRun.ENEMY or not u.is_alive():
			continue
		var v := _view.view_for(u.uid)
		if v == null:
			continue
		var d := v.global_position.distance_to(at)
		if d < best_d:
			best = u
			best_d = d
	return best


func _unhandled_input(event: InputEvent) -> void:
	if not live or not (event is InputEventMouseButton):
		return
	var mb := event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_LEFT or not mb.pressed or not BOARD_AREA.has_point(mb.position):
		return
	var u := enemy_at_screen(get_viewport().get_canvas_transform().affine_inverse() * mb.position)
	if u != null:
		focus_on(u)


# --- The valley on screen: brush, fog of war, and traits on the units ------------

const FOG := Color(0.02, 0.03, 0.05, 0.62)
const BRUSH_FILL := Color(0.16, 0.36, 0.17, 0.55)
const BRUSH_TUFT := Color(0.38, 0.66, 0.30, 0.85)
const SPECIAL_RIM := Color(1.0, 0.86, 0.35)

## The traits of what is on the board now (prep or fight), by uid.
var _board_hooks: RogueHooks = null
var _under: Node2D = null
var _over: Node2D = null
var _brush: Dictionary = {}
## What the player can see: cell -> true. Empty means "no fog".
var _seen: Dictionary = {}
var _hidden: Dictionary = {}
var _hid_views: Dictionary = {}


func _build_layers() -> void:
	## Under the units: brush and fog. Over them: rarity glows and trait tags.
	_brush = RogueMap.brush_cells()
	_under = Node2D.new()
	_under.draw.connect(_draw_under)
	_view.add_child(_under)
	_over = Node2D.new()
	_over.z_index = 5
	_over.draw.connect(_draw_over)
	_view.add_child(_over)


func _tile_rect(c: Vector2i) -> Rect2:
	var t := _view.tile_size
	return Rect2(Vector2(c) * t, Vector2(t, t))


func _draw_under() -> void:
	var t := _view.tile_size
	for c in _brush:
		var r := _tile_rect(c)
		_under.draw_rect(r, BRUSH_FILL)
		for k in 3:
			var base := r.position + Vector2(t * (0.22 + 0.28 * k), t * 0.82)
			_under.draw_line(base, base + Vector2(-t * 0.08, -t * 0.34), BRUSH_TUFT, 1.5)
			_under.draw_line(base, base + Vector2(t * 0.06, -t * 0.40), BRUSH_TUFT, 1.5)
	if _seen.is_empty():
		return
	for y in BoardModel.HEIGHT:
		for x in BoardModel.WIDTH:
			var c := Vector2i(x, y)
			if not _seen.has(c):
				_under.draw_rect(_tile_rect(c), FOG)


func traits_of(u: UnitInstance) -> Array:
	if u == null or _board_hooks == null:
		return []
	return _board_hooks.traits.get(u.uid, [])


func _draw_over() -> void:
	var font := ThemeDB.fallback_font
	var t := _view.tile_size
	var fs := clampi(roundi(t * 0.22), 7, 12)
	for uid in _view._views:
		var v: UnitView = _view._views[uid]
		if v == null or not v.visible or v.unit == null or not v.unit.is_alive():
			continue
		var tr := traits_of(v.unit)
		var special := RogueContent.is_special(v.unit.data.id)
		if tr.is_empty() and not special:
			continue
		var centre := v.position
		var box := Rect2(centre - Vector2(t, t) * 0.5, Vector2(t, t)).grow(-1.0)
		# The glow: the rarest trait's colour, gold for a special unit.
		var col := SPECIAL_RIM if special else RogueContent.rarity_color(RogueContent.best_rarity(tr))
		var pulse := 0.55 + 0.35 * sin(Time.get_ticks_msec() / 260.0 + float(uid))
		_over.draw_rect(box.grow(2.0), Color(col, 0.30 * pulse), false, 4.0)
		_over.draw_rect(box, Color(col, 0.95), false, 2.0)
		if special:
			_over.draw_string(font, box.position + Vector2(1, fs), "★", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, SPECIAL_RIM)
		# A tag per trait along the bottom of the tile, coloured by its rarity, wrapping
		# upward when there are more than fit on one row.
		var px := box.position.x + 1.0
		var y := box.end.y - fs - 3.0
		for x in tr:
			var code := RogueContent.short_trait(x).to_upper()
			var w := font.get_string_size(code, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x + 4.0
			if px + w > box.end.x + 1.0 and px > box.position.x + 1.0:
				px = box.position.x + 1.0
				y -= fs + 3.0
			var pill := Rect2(Vector2(px, y), Vector2(w, fs + 2.0))
			px += w + 1.0
			_over.draw_rect(pill, Color(0.05, 0.05, 0.08, 0.85))
			_over.draw_rect(pill, RogueContent.rarity_color(RogueContent.rarity_of(x)), false, 1.0)
			_over.draw_string(font, pill.position + Vector2(2, fs), code, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
				RogueContent.rarity_color(RogueContent.rarity_of(x)))


func set_vision(cells: Array, hidden: Array) -> void:
	_seen.clear()
	for c in cells:
		_seen[c] = true
	_hidden.clear()
	for uid in hidden:
		_hidden[int(uid)] = true
	_apply_hidden()
	_under.queue_redraw()


func clear_vision() -> void:
	_seen.clear()
	_hidden.clear()
	_apply_hidden()
	_under.queue_redraw()


func _apply_hidden() -> void:
	## Enemies in the fog are not drawn. Only views this hid are ever shown again.
	for uid in _hid_views.keys():
		var v: UnitView = _view.view_for(uid)
		if v != null and not _hidden.has(uid):
			v.visible = true
			_hid_views.erase(uid)
	for uid in _hidden:
		var v: UnitView = _view.view_for(uid)
		if v != null and v.visible:
			v.visible = false
			_hid_views[uid] = true


func _prep_vision() -> void:
	## Before a fight: what your formation can see from where it stands.
	if board == null or (phase != "prep" and phase != "battle"):
		clear_vision()
		return
	var units := board.all_units()
	var hidden: Array = []
	for u in units:
		if u.team == RogueRun.ENEMY and not RogueHooks.team_sees(units, RogueRun.PLAYER, u.cell, _brush.has(u.cell)):
			hidden.append(u.uid)
	_hid_views.clear()
	set_vision(RogueHooks.seen_cells(units, RogueRun.PLAYER, _brush), hidden)


func fog_note() -> String:
	if phase != "prep" or _hidden.is_empty():
		return ""
	return "%d enem%s hidden in the fog: move up or take high ground to see further." % [_hidden.size(), "y" if _hidden.size() == 1 else "ies"]


func hidden_count() -> int:
	return _hidden.size()


func _on_event(e: Dictionary) -> void:
	if String(e.kind) == "vision" and int(e.team) == RogueRun.PLAYER:
		set_vision(e.cells, e.hidden)
