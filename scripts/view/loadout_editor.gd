class_name LoadoutEditor
extends Control

signal closed

const PANEL_WIDTH := 640.0
const ROW_HEIGHT := 40.0
const DETAIL_HEIGHT := 176.0
const PREVIEW_SIZE := Vector2(112.0, 112.0)
const GRID_COLUMNS := 6
const GRID_HEIGHT := 216.0
const ICON_SIZE := Vector2(34.0, 34.0)

var _rows: Dictionary = {}
var _summaries: Dictionary = {}
var _detail: Label = null
var _detail_title: Label = null
var _focus: UnitData = null
var _map_label: Label = null
var _map_note: Label = null
var _map_preview: MapPreview = null
var _map_grid: GridContainer = null
var _map_group: ButtonGroup = null
var _chips: Array[MapChip] = []
var _icons: Dictionary = {}
var _detail_icon: UnitIcon = null
var _presets: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false

	var shade := ColorRect.new()
	shade.color = Color(0.04, 0.05, 0.08, 0.96)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(shade)

	var frame := MarginContainer.new()
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.add_theme_constant_override("margin_left", 24)
	frame.add_theme_constant_override("margin_right", 24)
	frame.add_theme_constant_override("margin_top", 40)
	frame.add_theme_constant_override("margin_bottom", 40)
	add_child(frame)

	# Title and buttons are pinned; everything between them scrolls. The panel
	# grew a 33-map grid and pushed Done off the bottom of the screen, and a
	# menu you cannot leave is worse than one you have to scroll.
	var shell := VBoxContainer.new()
	shell.add_theme_constant_override("separation", 12)
	frame.add_child(shell)

	var title := Label.new()
	title.text = "Loadouts"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	title.add_theme_font_size_override("font_size", 26)
	shell.add_child(title)

	var page := ScrollContainer.new()
	page.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	shell.add_child(page)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 18)
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(column)

	var blurb := Label.new()
	blurb.text = "Pick the board, then fill five slots each. Repeat a unit to weight your draw toward it — and to weight the merge lottery, which rolls from this same list. Click a slot to pick from every unit, or use the arrows; hover a slot to read what that unit does."
	blurb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	blurb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	blurb.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	blurb.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	blurb.add_theme_font_size_override("font_size", 13)
	blurb.add_theme_color_override("font_color", Color(0.60, 0.65, 0.74))
	column.add_child(blurb)

	column.add_child(_build_map_block())

	for team in [BoardModel.TEAM_B, BoardModel.TEAM_A]:
		column.add_child(_build_team_block(team))

	column.add_child(_build_detail_panel())

	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	buttons.add_theme_constant_override("separation", 12)
	shell.add_child(buttons)

	var reset := Button.new()
	reset.text = "Reset both"
	reset.custom_minimum_size = Vector2(150, 46)
	reset.pressed.connect(Audio.play_confirm)
	reset.pressed.connect(_on_reset)
	buttons.add_child(reset)

	var done := Button.new()
	done.text = "Done"
	done.custom_minimum_size = Vector2(150, 46)
	done.pressed.connect(Audio.play_confirm)
	done.pressed.connect(_on_done)
	buttons.add_child(done)


func _build_map_block() -> Control:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.09, 0.10, 0.14, 0.98)
	style.border_color = Color(0.58, 0.56, 0.44)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(14)
	card.add_theme_stylebox_override("panel", style)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)

	var heading := Label.new()
	heading.text = "Map"
	heading.add_theme_font_size_override("font_size", 18)
	heading.add_theme_color_override("font_color", Color(0.80, 0.77, 0.60))
	column.add_child(heading)

	# Thirty-odd boards do not fit behind a pair of arrows, so they are a grid of
	# shapes you pick by looking. The scroller is deliberately short — the panel
	# has two loadouts and a detail pane under it that must stay on screen.
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0.0, GRID_HEIGHT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(scroll)

	_map_grid = GridContainer.new()
	_map_grid.columns = GRID_COLUMNS
	_map_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_grid.add_theme_constant_override("h_separation", 8)
	_map_grid.add_theme_constant_override("v_separation", 8)
	scroll.add_child(_map_grid)

	_map_group = ButtonGroup.new()
	for i in GameSetup.maps.size():
		var chip := MapChip.new()
		chip.button_group = _map_group
		chip.set_map(GameSetup.maps[i])
		chip.pressed.connect(Audio.play_confirm)
		chip.pressed.connect(_on_pick_map.bind(i))
		_map_grid.add_child(chip)
		_chips.append(chip)

	var body := HBoxContainer.new()
	body.add_theme_constant_override("separation", 12)
	column.add_child(body)

	_map_preview = MapPreview.new()
	_map_preview.custom_minimum_size = PREVIEW_SIZE
	_map_preview.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	body.add_child(_map_preview)

	var chosen := VBoxContainer.new()
	chosen.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chosen.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	chosen.add_theme_constant_override("separation", 4)
	body.add_child(chosen)

	_map_label = Label.new()
	_map_label.add_theme_font_size_override("font_size", 16)
	chosen.add_child(_map_label)

	_map_note = Label.new()
	_map_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_map_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_note.add_theme_font_size_override("font_size", 13)
	_map_note.add_theme_color_override("font_color", Color(0.60, 0.65, 0.74))
	chosen.add_child(_map_note)

	return card


func _on_pick_map(index: int) -> void:
	GameSetup.select_map(index)
	refresh()


func _refresh_map() -> void:
	if _map_label == null:
		return
	var m := GameSetup.current_map()
	if m == null:
		_map_label.text = "Standard"
		_map_note.text = "No maps on disk — running the default board."
		if _map_preview != null:
			_map_preview.set_map(null)
		return
	_map_label.text = "%s  ·  %s" % [m.display_name, m.summary()]
	var terrain := m.terrain_note()
	_map_note.text = m.note if terrain.is_empty() else "%s\n\n%s" % [m.note, terrain]
	if _map_preview != null:
		_map_preview.set_map(m)
	# The grid is the picker, so it has to agree with whatever the map actually
	# is — including a map chosen from somewhere other than a chip.
	for i in _chips.size():
		_chips[i].set_pressed_no_signal(i == GameSetup.map_index)


func _build_team_block(team: int) -> Control:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.09, 0.10, 0.14, 0.98)
	style.border_color = _tint(team)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(14)
	card.add_theme_stylebox_override("panel", style)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)

	var heading := Label.new()
	heading.text = _heading(team)
	heading.add_theme_font_size_override("font_size", 18)
	heading.add_theme_color_override("font_color", _tint(team))
	column.add_child(heading)

	# Presets: a whole loadout built round one idea, in one click.
	var presets := OptionButton.new()
	presets.custom_minimum_size = Vector2(0.0, 34.0)
	presets.add_theme_font_size_override("font_size", 14)
	presets.add_item("Preset loadouts…", 0)
	for p in LoadoutPresets.ALL.size():
		presets.add_item(String(LoadoutPresets.ALL[p].name), p + 1)
		presets.set_item_tooltip(p + 1, String(LoadoutPresets.ALL[p].note))
	presets.item_selected.connect(_on_preset.bind(team))
	column.add_child(presets)
	_presets[team] = presets

	var rows: Array[Label] = []
	var icons: Array[UnitIcon] = []
	for i in GameSetup.SLOTS:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 10)
		column.add_child(row)

		var index := Label.new()
		index.text = "%d." % (i + 1)
		index.custom_minimum_size = Vector2(26.0, ROW_HEIGHT)
		index.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		index.add_theme_color_override("font_color", Color(0.52, 0.57, 0.66))
		row.add_child(index)

		var left := Button.new()
		left.text = "<"
		left.custom_minimum_size = Vector2(44.0, ROW_HEIGHT)
		# The cycle arrows get the tap, not the confirm: they are how you browse
		# the roster, and you click them a dozen times to cross it.
		left.pressed.connect(Audio.play_select)
		left.pressed.connect(_on_cycle.bind(team, i, -1))
		row.add_child(left)

		var icon := UnitIcon.new()
		icon.custom_minimum_size = ICON_SIZE
		icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(icon)
		icons.append(icon)

		var name_label := Label.new()
		name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.custom_minimum_size = Vector2(0.0, ROW_HEIGHT)
		name_label.add_theme_font_size_override("font_size", 16)
		name_label.mouse_filter = Control.MOUSE_FILTER_STOP
		name_label.mouse_entered.connect(_on_slot_hovered.bind(team, i))
		# Click the slot to pick straight from the whole roster.
		name_label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		name_label.gui_input.connect(_on_slot_input.bind(team, i))
		row.add_child(name_label)
		rows.append(name_label)

		var right := Button.new()
		right.text = ">"
		right.custom_minimum_size = Vector2(44.0, ROW_HEIGHT)
		right.pressed.connect(Audio.play_select)
		right.pressed.connect(_on_cycle.bind(team, i, 1))
		row.add_child(right)

	_rows[team] = rows
	_icons[team] = icons

	var summary := Label.new()
	summary.add_theme_font_size_override("font_size", 13)
	summary.add_theme_color_override("font_color", Color(0.60, 0.65, 0.74))
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(summary)
	_summaries[team] = summary

	return card


func _build_detail_panel() -> Control:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(PANEL_WIDTH, DETAIL_HEIGHT)
	card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.07, 0.08, 0.11, 0.98)
	style.border_color = Color(0.30, 0.34, 0.42)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(14)
	card.add_theme_stylebox_override("panel", style)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	card.add_child(column)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 10)
	column.add_child(head)

	_detail_icon = UnitIcon.new()
	_detail_icon.custom_minimum_size = Vector2(30.0, 30.0)
	_detail_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_detail_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_child(_detail_icon)

	_detail_title = Label.new()
	_detail_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_detail_title.add_theme_font_size_override("font_size", 17)
	_detail_title.add_theme_color_override("font_color", Color(0.90, 0.92, 0.96))
	head.add_child(_detail_title)

	_detail = Label.new()
	_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail.add_theme_font_size_override("font_size", 13)
	_detail.add_theme_color_override("font_color", Color(0.72, 0.77, 0.85))
	_detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(_detail)

	return card


func _on_slot_hovered(team: int, index: int) -> void:
	var units := GameSetup.units_for(team)
	if index < 0 or index >= units.size():
		return
	show_unit(units[index])


func show_unit(d: UnitData) -> void:
	_focus = d
	if _detail == null or _detail_title == null:
		return
	if _detail_icon != null:
		_detail_icon.set_unit(d)
	if d == null:
		_detail_title.text = "Nothing selected"
		_detail.text = "Hover a slot to read what that unit does."
		return
	_detail_title.text = UnitCodex.headline(d)
	_detail.text = detail_body(d)


func focused() -> UnitData:
	return _focus


static func detail_body(d: UnitData) -> String:
	var lines: PackedStringArray = []
	if not d.note.is_empty():
		lines.append(d.note)
	lines.append(UnitCodex.stat_line(d))
	for t in UnitCodex.traits(d):
		lines.append("* %s" % t)
	lines.append(UnitCodex.ability_block(d))
	var charge := UnitCodex.charge_line(d)
	if not charge.is_empty():
		lines.append(charge)
	return "\n".join(lines)


func _heading(team: int) -> String:
	return GameSetup.team_name(team)


static func _tint(team: int) -> Color:
	return (Color(0.38, 0.66, 0.69) if team == BoardModel.TEAM_B
		else Color(0.83, 0.63, 0.39))


func open() -> void:
	refresh()
	visible = true


func refresh() -> void:
	_refresh_map()
	for team in _rows:
		var units := GameSetup.units_for(team)
		var labels: Array[Label] = _rows[team]
		for i in labels.size():
			var icons: Array[UnitIcon] = _icons[team]
			if i < units.size():
				var d: UnitData = units[i]
				labels[i].text = "%s  ·  %s" % [d.display_name, d.range_name()]
				labels[i].tooltip_text = UnitCodex.card(d)
				icons[i].set_unit(d)
			else:
				labels[i].text = "—"
				labels[i].tooltip_text = ""
				icons[i].set_unit(null)
		var heading_text := _heading(team)
		var summary: Label = _summaries[team]
		summary.text = "%s draws from: %s" % [heading_text, GameSetup.slot_summary(team)]
		if _presets.has(team):
			# Shows the preset the slots match, or the prompt once they have been changed.
			var menu: OptionButton = _presets[team]
			menu.select(GameSetup.preset_of(team) + 1)
			var pi := GameSetup.preset_of(team)
			menu.tooltip_text = String(LoadoutPresets.ALL[pi].note) if pi >= 0 else "Fill all five slots with a ready-made loadout."
	_refresh_detail()


func _refresh_detail() -> void:
	if _focus != null:
		show_unit(_focus)
		return
	var first := GameSetup.units_for(BoardModel.TEAM_B)
	show_unit(null if first.is_empty() else first[0])


# --- The unit picker: click a slot, choose from every unit at once ------------

var _picker: Control = null
var _picker_title: Label = null
var _picker_grid: GridContainer = null
var _pick_team := -1
var _pick_index := -1
const PICKER_COLUMNS := 3


func _on_slot_input(event: InputEvent, team: int, index: int) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		Audio.play_select()
		open_picker(team, index)
		accept_event()


func open_picker(team: int, index: int) -> void:
	## A grid of every unit in the roster over the editor; one click puts the unit
	## in this slot.
	_pick_team = team
	_pick_index = index
	if _picker == null:
		_build_picker()
	_picker_title.text = "%s  ·  slot %d  —  pick a unit" % [_heading(team), index + 1]
	for c in _picker_grid.get_children():
		c.queue_free()
	var current := GameSetup.units_for(team)
	var here: UnitData = current[index] if index < current.size() else null
	for i in GameSetup.catalogue.size():
		var d: UnitData = GameSetup.catalogue[i]
		var b := Button.new()
		b.custom_minimum_size = Vector2(196.0, 50.0)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.tooltip_text = UnitCodex.card(d)
		b.toggle_mode = true
		b.button_pressed = d == here
		# Icon then name, laid out inside the button; the button itself has no text.
		var inside := HBoxContainer.new()
		inside.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		inside.offset_left = 8.0
		inside.add_theme_constant_override("separation", 8)
		inside.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(inside)
		var icon := UnitIcon.new()
		icon.custom_minimum_size = ICON_SIZE
		icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		inside.add_child(icon)
		icon.set_unit(d)
		var title_l := Label.new()
		title_l.text = "%s\n%s" % [d.display_name, d.range_name()]
		title_l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		title_l.size_flags_vertical = Control.SIZE_EXPAND_FILL
		title_l.add_theme_font_size_override("font_size", 13)
		title_l.add_theme_color_override("font_color", Color(0.98, 0.86, 0.46) if d == here
			else Color(0.88, 0.90, 0.95))
		title_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		inside.add_child(title_l)
		b.mouse_entered.connect(show_unit.bind(d))
		b.pressed.connect(_on_pick.bind(i))
		_picker_grid.add_child(b)
	_picker.visible = true


func close_picker() -> void:
	if _picker != null:
		_picker.visible = false


func picker_open() -> bool:
	return _picker != null and _picker.visible


func _on_pick(unit_index: int) -> void:
	Audio.play_confirm()
	GameSetup.set_slot(_pick_team, _pick_index, unit_index)
	show_unit(GameSetup.catalogue[unit_index])
	close_picker()
	refresh()


func _build_picker() -> void:
	_picker = Control.new()
	_picker.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_picker.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_picker)
	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.70)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.pressed:
			close_picker())
	_picker.add_child(dim)
	var card := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.09, 0.10, 0.14, 0.99)
	style.border_color = Color(0.45, 0.50, 0.60)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(12)
	card.add_theme_stylebox_override("panel", style)
	card.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	card.offset_left = 30.0
	card.offset_right = -30.0
	card.offset_top = 70.0
	card.offset_bottom = -70.0
	_picker.add_child(card)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	card.add_child(column)
	_picker_title = Label.new()
	_picker_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_picker_title.add_theme_font_size_override("font_size", 18)
	column.add_child(_picker_title)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(scroll)
	_picker_grid = GridContainer.new()
	_picker_grid.columns = PICKER_COLUMNS
	_picker_grid.add_theme_constant_override("h_separation", 8)
	_picker_grid.add_theme_constant_override("v_separation", 8)
	_picker_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_picker_grid)
	var cancel := Button.new()
	cancel.text = "Cancel"
	cancel.custom_minimum_size = Vector2(150, 44)
	cancel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	cancel.pressed.connect(Audio.play_select)
	cancel.pressed.connect(close_picker)
	column.add_child(cancel)
	_picker.visible = false


func _unhandled_key_input(event: InputEvent) -> void:
	if picker_open() and event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		close_picker()
		get_viewport().set_input_as_handled()


func _on_cycle(team: int, index: int, step: int) -> void:
	GameSetup.cycle_slot(team, index, step)
	refresh()


func _on_preset(item: int, team: int) -> void:
	if item > 0 and GameSetup.apply_preset(team, item - 1):
		Audio.play_select()
	refresh()


func _on_reset() -> void:
	GameSetup.reset_slots()
	refresh()


func _on_done() -> void:
	close_picker()
	visible = false
	closed.emit()
