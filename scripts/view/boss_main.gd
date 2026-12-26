extends Node2D

## Boss defence: build the army in the Barracks, then hold off the boss.
##
## The battlefield takes the top of the screen and the Barracks panel sits under
## it. Before Fight you spend the starting Supply and arrange the opening draws;
## after Fight the Barracks stays live — Supply keeps ticking, and every recruit,
## merge and drill shows up in the next wave. The fight is one continuous battle
## simulated as it plays, LEAD seconds ahead of the screen, so a five-minute fight
## starts on the first frame. See BossFight for the rules and Barracks for the
## economy.

const MENU_SCENE := "res://scenes/menu.tscn"
const BOSS_PATH := "res://data/boss/arbiter.tres"
const BOARD_AREA := Rect2(10.0, 112.0, 700.0, 728.0)
const BARRACKS_AREA := Rect2(8.0, 844.0, 704.0, 286.0)
## How far ahead of the screen the simulation runs.
const LEAD := 2.0
const SPEEDS: Array[float] = [1.0, 2.0, 4.0]
## Ground tints for the zones: Left, Middle, Right, Central.
const ZONE_GROUND: Array[Color] = [
	Color(0.35, 0.55, 0.95, 0.10), Color(0.40, 0.85, 0.45, 0.09),
	Color(0.75, 0.45, 0.95, 0.10), Color(0.95, 0.80, 0.35, 0.12),
]

## The Blooming Garden's ground under the petal colours: faint greens and a warm centre.
const GARDEN_GROUND: Array[Color] = [
	Color(0.30, 0.70, 0.40, 0.12), Color(0.55, 0.80, 0.35, 0.10),
	Color(0.80, 0.45, 0.65, 0.11), Color(0.85, 0.60, 0.35, 0.13),
]

var board: BoardModel = null
var boss_data: BossData = null
var fight: BossFight = null
var barracks: Barracks = null
var sim: CombatSim = null
var phase := "prep"
var units := {}
var result := CombatSim.RESULT_DRAW

var _view: BoardView = null
var _player: BattlePlayer = null
var _panel: BarracksPanel = null
var _rng := RandomNumberGenerator.new()
var _speed_idx := 1
var _known_units := 0
var _cmd_btns: Dictionary = {}
var _buttons_row: HBoxContainer = null

var _title: Label = null
var _hp_bar: ProgressBar = null
var _crystal_line: Label = null
var _clock_line: Label = null
var _status: Label = null
var _banner: Label = null
## The big call across the field (the Heart Trial starting and ending).
var _announce: Label = null
var _announce_sub: Label = null
var _announce_tween: Tween = null
var _fight_btn: Button = null
var _speed_btn: Button = null
var _again_btn: Button = null

var _boss_uid := -1
var _boss_max := 1.0
var _phase_name := ""
var _next_move := ""
var _crystal_uids: Array[int] = []
var _crystal_hp: Dictionary = {}
var _crystal_max: Dictionary = {}
var _crystal_down: Dictionary = {}
var _sealed := true
var _next_wave_at := 0.0
var _waves := 0
## The phase track playing, as the HUD names it, or "" when the boss music is absent.
var _track := ""
## Which phase bar is on screen, and the stance meter while she is charging.
var _bar_index := 0
var _stance_need := 0.0
var _stance_taken := 0.0
## crystal uid -> playback time it will stand again.
var _rebuild_at: Dictionary = {}
## The running tally: the counter on the HUD and, at the end, the results screen.
var stats := BossStats.new()
var _counter: Label = null
## The fight clock and the enrage, right of the crystal line; and how many surges
## the screen has shown so far.
var _enrage_line: Label = null
var _enrage_shown := 0
var _collapse_btn: Button = null
var _boss_stats: Label = null
## Her petals, one coloured entry each, along the top of the field.
var _petal_hud: RichTextLabel = null
## index -> [callout, when]: what each petal last did, shown in its HUD entry for a moment.
var _petal_calls: Dictionary = {}
const PETAL_CALL_SECONDS := 1.6
var barracks_hidden := false
var _results: Control = null


func _exit_tree() -> void:
	Audio.boss_mix = false


func _ready() -> void:
	# Quieter, fewer effects and voices, so her music carries (Audio.boss_mix).
	Audio.boss_mix = true
	boss_data = load(GameSetup.boss_path()) as BossData
	if boss_data == null:
		boss_data = load(BOSS_PATH) as BossData
	boss_data = BossDifficulty.apply(boss_data, GameSetup.boss_difficulty)
	# The boss's own music from the moment the mode opens: phase one's track on the
	# setup screen, carrying straight on into the fight. Only when that file is not
	# on this machine — always the case in the web build — does an ordinary track
	# stand in for it.
	if not _play_phase_music(0):
		var track := GameSetup.roll_boss_track()
		Audio.play_music(track if not track.is_empty() else GameSetup.roll_battle_track())
	BoardModel.use_map(BossFight.make_map(boss_data.arena))
	board = BoardModel.new()
	_rng.seed = (GameSetup.debug_seed if GameSetup.debug_seed != 0
		else int(Time.get_unix_time_from_system()))

	fight = BossFight.new()
	fight.limit_army = GameSetup.boss_army_limit
	fight.place_structures(board, boss_data)
	barracks = Barracks.new()
	barracks.setup(boss_data, GameSetup.loadout_for(BoardModel.TEAM_B), _rng.seed)
	barracks.uncapped = GameSetup.boss_uncapped_upgrades
	barracks.income_exponential = GameSetup.boss_income_exponential
	barracks.rising_recruits = GameSetup.boss_rising_recruits
	var top := (1 << 20) if barracks.uncapped else 10
	barracks.ability_cap = top if GameSetup.boss_ability_lv10 else BossUpgrades.MAX_LEVEL

	_view = BoardView.new()
	_view.player_team = BoardModel.TEAM_B
	_view.min_tile = 20.0
	_view.zone_of = BossFight.zone_of_cell
	_view.zone_colors = (GARDEN_GROUND if boss_data.arena == &"garden" else ZONE_GROUND)
	_view.water_voids = boss_data.arena == &"garden"
	if boss_data.arena == &"garden":
		for i in BossFight.FLOWER_TIPS.size():
			_view.flower_shapes.append(BossFight.flower_outline(i))
		var heart := BossFight.FLOWER_HEART + Vector2(0.5, 0.5)
		_view.flower_heart = Vector3(heart.x, heart.y, BossFight.FLOWER_HEART_RADIUS + 0.5)
		_view.heart_tint = HEART_TINT
		for i in 6:
			_view.petal_tints.append(petal_tint(i, "dormant"))
	add_child(_view)
	_view.fit_to(BOARD_AREA)
	_view.bind(board)
	# Nothing to drag on the field — the army is built in the Barracks — but the
	# board still pans and zooms.
	_view.drag_dropped.connect(func(_a, _b): _view.sync_positions())

	_player = BattlePlayer.new()
	# Only the army screams: her summons die in crowds, and a scream for each of them
	# drowned the fight.
	_player.voice_team = BoardModel.TEAM_B
	add_child(_player)
	_player.event_played.connect(_on_event)
	_player.finished.connect(_on_finished)
	_build_ui()
	if not _build_video() and not boss_data.petals.is_empty():
		_build_dawn()
	_refresh_prep_hud()


# --- UI -----------------------------------------------------------------------

func _label(at: Vector2, size: int, color: Color) -> Label:
	var l := Label.new()
	l.position = at
	l.size = Vector2(672.0, 0.0)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l



func announce(title: String, sub: String, color: Color, seconds := 3.0) -> void:
	## A big call across the middle of the field: pops in, holds, fades.
	if _announce == null:
		return
	_announce.text = title
	_announce.add_theme_color_override("font_color", color)
	_announce_sub.text = sub
	for l in [_announce, _announce_sub]:
		l.visible = true
		l.modulate = Color(1, 1, 1, 0)
	_announce.pivot_offset = Vector2(336.0, 30.0)
	_announce.scale = Vector2(1.6, 1.6)
	if _announce_tween != null:
		_announce_tween.kill()
	_announce_tween = create_tween()
	_announce_tween.set_parallel(true)
	_announce_tween.tween_property(_announce, "modulate:a", 1.0, 0.18)
	_announce_tween.tween_property(_announce_sub, "modulate:a", 1.0, 0.25)
	_announce_tween.tween_property(_announce, "scale", Vector2.ONE, 0.3) \
		.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_announce_tween.chain().tween_interval(seconds)
	_announce_tween.chain().tween_property(_announce, "modulate:a", 0.0, 0.5)
	_announce_tween.parallel().tween_property(_announce_sub, "modulate:a", 0.0, 0.5)


func _button(text: String, handler: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(150, 54)
	b.pressed.connect(Audio.play_confirm)
	b.pressed.connect(handler)
	return b



func _crystal_text() -> String:
	if boss_data != null and boss_data.layout == &"ring" and _crystal_uids.size() > 3:
		var heart := _crystal_uids[3]
		if boss_data.loop_strike_every > 0.0 and boss_data.loop_strike_damage > 0.0 and not _crystal_down.has(heart):
			var hp := float(_crystal_hp.get(heart, 0.0))
			var every := boss_data.loop_strike_every
			var now := _player.clock() if _player != null and phase == "fight" else 0.0
			return "Heart Crystal: %d of %d loops left  ·  she strikes it in %s" % [
				ceili(hp / boss_data.loop_strike_damage - 0.0001),
				ceili(boss_data.central_crystal_hp / boss_data.loop_strike_damage - 0.0001),
				_mmss(every - fmod(now, every))]
		return "Heart Crystal: " + ("BROKEN" if _crystal_down.has(heart)
			else "%.0f" % float(_crystal_hp.get(heart, 0.0)))
	var parts: PackedStringArray = []
	for i in _crystal_uids.size():
		var uid := _crystal_uids[i]
		var name: String = BossFight.ZONE_NAMES[i]
		if _crystal_down.has(uid):
			var back: float = float(_rebuild_at.get(uid, -1.0))
			if back >= 0.0 and _player != null:
				parts.append("%s rebuilding %ds" % [name, ceili(maxf(back - _player.clock(), 0.0))])
			else:
				parts.append("%s BROKEN" % name)
		elif i == 3 and (_sealed or _lanes_standing()):
			parts.append("Central immune" if not _sealed else "Central sealed")
		else:
			parts.append("%s %.0f" % [name, float(_crystal_hp.get(uid, 0.0))])
	return "Crystals: " + "  ·  ".join(parts)



func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(root)
	_title = _label(Vector2(24, 8), 20, Color(1.0, 0.80, 0.74))
	root.add_child(_title)
	_hp_bar = ProgressBar.new()
	_hp_bar.position = Vector2(24, 40)
	_hp_bar.size = Vector2(672, 20)
	_hp_bar.show_percentage = false
	var fill := StyleBoxFlat.new()
	fill.bg_color = Color(0.82, 0.16, 0.15)
	_hp_bar.add_theme_stylebox_override("fill", fill)
	root.add_child(_hp_bar)
	_crystal_line = _label(Vector2(24, 64), 14, Color(0.70, 0.88, 0.96))
	root.add_child(_crystal_line)
	_clock_line = _label(Vector2(24, 86), 14, Color(0.95, 0.88, 0.60))
	root.add_child(_clock_line)
	_petal_hud = RichTextLabel.new()
	_petal_hud.bbcode_enabled = true
	_petal_hud.fit_content = true
	_petal_hud.scroll_active = false
	_petal_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_petal_hud.position = Vector2(24, 108)
	_petal_hud.size = Vector2(672, 0)
	_petal_hud.add_theme_font_size_override("normal_font_size", 13)
	_petal_hud.add_theme_color_override("default_color", Color(0.95, 0.90, 0.80))
	_petal_hud.add_theme_constant_override("outline_size", 4)
	_petal_hud.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	root.add_child(_petal_hud)
	# The two numbers you watch: what the army has dealt, and what it has lost.
	# Right-aligned on the title row, where the boss's name leaves room.
	_counter = _label(Vector2(24, 12), 15, Color(0.98, 0.92, 0.80))
	_counter.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_counter.add_theme_constant_override("outline_size", 4)
	_counter.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	root.add_child(_counter)
	_enrage_line = _label(Vector2(24, 64), 14, Color(1.0, 0.62, 0.50))
	_enrage_line.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	root.add_child(_enrage_line)

	_panel = BarracksPanel.new()
	_panel.position = BARRACKS_AREA.position
	_panel.size = BARRACKS_AREA.size
	root.add_child(_panel)
	_panel.setup(barracks)
	_panel.changed.connect(func(msg: String): _status.text = msg)
	_panel.field_drop.connect(drop_onto_field)
	# Collapse the Barracks away to see the whole field larger, and back.
	_collapse_btn = Button.new()
	_collapse_btn.text = "▾ Hide Barracks"
	_collapse_btn.position = Vector2(560, 818)
	_collapse_btn.size = Vector2(150, 24)
	_collapse_btn.add_theme_font_size_override("font_size", 12)
	_collapse_btn.pressed.connect(toggle_barracks)
	root.add_child(_collapse_btn)
	# Her strength, always on show under the field.
	_boss_stats = _label(Vector2(24, 1158), 13, Color(1.0, 0.70, 0.62))
	_boss_stats.add_theme_constant_override("outline_size", 3)
	_boss_stats.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	root.add_child(_boss_stats)

	_status = _label(Vector2(24, 1134), 14, Color(0.65, 0.71, 0.79))
	root.add_child(_status)
	var buttons := HBoxContainer.new()
	buttons.position = Vector2(24, 1182)
	buttons.add_theme_constant_override("separation", 12)
	root.add_child(buttons)
	_fight_btn = _button("Fight", _on_fight)
	buttons.add_child(_fight_btn)
	# Commander abilities: shown in the Fight button's place once the fight is on.
	_buttons_row = buttons
	for id in BossFight.COMMAND_ORDER:
		var cb := _button(String(BossFight.COMMANDS[id].name), use_command.bind(id))
		cb.tooltip_text = String(BossFight.COMMANDS[id].note)
		cb.add_theme_font_size_override("font_size", 14)
		cb.visible = false
		buttons.add_child(cb)
		_cmd_btns[id] = cb
	_speed_btn = _button("Speed x2", _cycle_speed)
	buttons.add_child(_speed_btn)
	_again_btn = _button("Again", _on_again)
	_again_btn.visible = false
	buttons.add_child(_again_btn)
	buttons.add_child(_button("Menu", _ask_quit))

	_banner = _label(Vector2(24, 440), 54, Color(1.0, 0.9, 0.8))
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.add_theme_constant_override("outline_size", 10)
	_banner.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_banner.visible = false
	root.add_child(_banner)
	_announce = _label(Vector2(24, 330), 44, Color(1.0, 0.85, 0.4))
	_announce.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_announce.add_theme_constant_override("outline_size", 10)
	_announce.add_theme_color_override("font_outline_color", Color(0.15, 0.02, 0.02, 0.95))
	_announce.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_announce.visible = false
	root.add_child(_announce)
	_announce_sub = _label(Vector2(24, 392), 18, Color(1.0, 0.95, 0.85))
	_announce_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_announce_sub.add_theme_constant_override("outline_size", 6)
	_announce_sub.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_announce_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_announce_sub.visible = false
	root.add_child(_announce_sub)


func _refresh_prep_hud() -> void:
	_title.text = "%s — %s" % [boss_data.display_name, boss_data.title]
	_hp_bar.max_value = boss_data.max_hp
	_hp_bar.value = boss_data.max_hp
	_crystal_line.text = "Crystals: Left · Middle · Right %.0f each, Central %.0f (sealed until the three fall)" % [
		boss_data.lane_crystal_hp, boss_data.central_crystal_hp]
	_clock_line.text = "Every %.0fs each Barracks section sends a fresh copy of itself to its crystal." % boss_data.wave_seconds
	if boss_data.layout == &"ring":
		_crystal_line.text = "She holds the middle; your army comes in from all round her. Her Heart Crystal: %.0f." % boss_data.central_crystal_hp
		if boss_data.loop_strike_every > 0.0:
			_crystal_line.text = "The song is the clock: every %s loop she strikes the Heart Crystal. %d loops (%s) to beat her." % [
				_mmss(boss_data.loop_strike_every), roundi(boss_data.central_crystal_hp / maxf(boss_data.loop_strike_damage, 1.0)),
				_mmss(boss_data.loop_strike_every * roundf(boss_data.central_crystal_hp / maxf(boss_data.loop_strike_damage, 1.0)))]
		_clock_line.text = "Every %.0fs each Barracks section sends a fresh copy of itself onto its arc of the ring round her." % boss_data.wave_seconds
	_status.text = "Build your army in the Barracks — recruit, drag onto twins to merge, drill. Then Fight."
	_enrage_line.text = ("No time limit  ·  she enrages from %s" % _mmss(boss_data.enrage_after)
		if boss_data.enrage_every > 0.0 else "No time limit")


# --- The fight ----------------------------------------------------------------

func _on_fight() -> void:
	if phase != "prep":
		return
	phase = "fight"
	_fight_btn.disabled = true
	_fight_btn.visible = false
	for b in _buttons_row.get_children():
		if b is Button:
			(b as Button).custom_minimum_size = Vector2(106, 54)
	for id in _cmd_btns:
		_cmd_btns[id].visible = true
	_view.interactive = false
	sim = CombatSim.new()
	fight.attach(sim, barracks)
	sim.setup(board, _rng.seed)
	fight.start()
	units = sim.unit_map()
	for u in sim._pending_units:
		units[u.uid] = u
	_known_units = sim.units_added
	_view.rebuild()
	_player.speed = SPEEDS[_speed_idx]
	_player.live = true
	_restart_song()
	_player.play(_view, sim.events, units)
	_status.text = "Hold the field. The Barracks stays open: Supply keeps coming in."
	_counter.text = counter_text()


## The Heart Trial as the player sees it: when it ends (on the watched clock), and
## what the key part is called. -1 when none is running.
var _trial_until := -1.0
var _trial_core := ""


func _process(delta: float) -> void:
	_follow_song()
	if _boss_stats != null and fight != null and fight.boss != null:
		_boss_stats.text = boss_stats_text()
	if _petal_hud != null:
		var ptxt := petal_hud_text()
		if _petal_hud.text != ptxt:
			_petal_hud.text = ptxt
	if phase != "fight" or sim == null:
		return
	if not sim.is_finished():
		# Supply runs on the clock the player is watching, not the simulation's.
		barracks.tick(delta * _player.speed)
		sim.step_until(_player.clock() + LEAD)
		if sim.units_added != _known_units or not sim._pending_units.is_empty():
			for u in sim._units:
				units[u.uid] = u
			for u in sim._pending_units:
				units[u.uid] = u
			_known_units = sim.units_added
		if sim.is_finished():
			_player.live = false
	_refresh_commands()
	_panel.refresh_if_changed()
	if not _rebuild_at.is_empty():
		_crystal_line.text = _crystal_text()
	elif boss_data.layout == &"ring":
		_crystal_line.text = _crystal_text()
	_enrage_line.text = enrage_text(_player.clock())
	var left := maxf(_next_wave_at - _player.clock(), 0.0)
	_clock_line.text = "Next wave in %.0fs  ·  wave %d  ·  %s%s%s" % [
		left, _waves, _phase_name,
		("  ·  next: %s" % _next_move) if not _next_move.is_empty() else "",
		("  ·  ♪ %s" % _track) if not _track.is_empty() else ""]
	if _trial_until > _player.clock():
		_clock_line.text = "%s TRIAL — drop units to break it: %ds left" % [_trial_core.to_upper(),
			ceili(_trial_until - _player.clock())]
		var glow := 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.008)
		_clock_line.add_theme_color_override("font_color", Color(1.0, 0.85, 0.35).lerp(Color(1.0, 0.4, 0.35), glow))
		if _panel != null:
			_panel.modulate = Color(1, 1, 1).lerp(Color(1.35, 1.2, 0.75), glow)
	else:
		_clock_line.add_theme_color_override("font_color", Color(0.95, 0.88, 0.60))
		if _panel != null:
			_panel.modulate = Color.WHITE
	if _stance_need > 0.0:
		# The stance meter: how close the army is to breaking her charge.
		_clock_line.text = "STANCE — break it: %d / %d damage" % [
			roundi(minf(_stance_taken, _stance_need)), roundi(_stance_need)]


static func _mmss(s: float) -> String:
	return "%d:%02d" % [int(s) / 60, int(s) % 60]


func enrage_text(now: float) -> String:
	## "3:12 · enrage in 0:48", then "4:40 · ENRAGED ×1 · surge in 0:20".
	if boss_data.enrage_every <= 0.0:
		return _mmss(now)
	var next := boss_data.enrage_after + boss_data.enrage_every * float(_enrage_shown)
	if _enrage_shown == 0:
		return "%s  ·  enrage in %s" % [_mmss(now), _mmss(maxf(next - now, 0.0))]
	return "%s  ·  ENRAGED ×%d  ·  surge in %s" % [_mmss(now), _enrage_shown,
		_mmss(maxf(next - now, 0.0))]


func counter_text() -> String:
	return "Dealt %s   ·   Lost %d" % [BossStats.short(stats.dealt), stats.lost]


func _earn_from(e: Dictionary) -> void:
	## Supply for the army hurting her or her summons, paid as the blow is SEEN, not
	## when the simulation ahead of the screen worked it out.
	if fight == null or barracks == null or bool(e.get("bleed", false)):
		return
	var victim: UnitInstance = units.get(int(e.uid))
	var source: UnitInstance = units.get(int(e.get("source_uid", -1)))
	if victim == null or source == null or victim.structure:
		return
	if victim.team != fight.boss_team() or source.team != fight.player_team():
		return
	barracks.earn_from_damage(float(e.get("amount", 0.0)), victim == fight.boss, fight.boss_scale())


func _on_event(e: Dictionary) -> void:
	stats.record(e, units)
	if e.kind == "damage":
		_earn_from(e)
	if _counter != null and (e.kind == "damage" or e.kind == "death"):
		_counter.text = counter_text()
	match e.kind:
		"boss_start":
			_boss_uid = int(e.uid)
			_boss_max = float(e.max_hp)
			_bar_index = int(e.phase)
			_show_bar(_boss_max)
			_phase_name = String(e.phase_name)
			_play_phase_music(int(e.phase))
			_crystal_uids.clear()
			for uid in e.crystals:
				_crystal_uids.append(int(uid))
				var c: UnitInstance = units.get(int(uid), null)
				if c == null and fight != null:
					# Off the board (the ring's Heart Crystal): the fight still has it.
					for fc in fight.crystals:
						if fc.uid == int(uid):
							c = fc
				var hp := c.stat(StatModifier.Stat.MAX_HP) if c != null else 0.0
				_crystal_hp[int(uid)] = hp
				_crystal_max[int(uid)] = hp
			_next_wave_at = float(e.t) + float(e.wave_seconds)
			_crystal_line.text = _crystal_text()
		"damage", "heal":
			var uid := int(e.uid)
			if uid == _boss_uid:
				_show_bar(float(e.hp))
			elif _crystal_hp.has(uid):
				_crystal_hp[uid] = float(e.hp)
				_crystal_line.text = _crystal_text()
		"boss_phase":
			_phase_name = String(e.name)
			if _dawn_sky != null:
				dawn_to(int(e.index))
			_bar_index = int(e.index)
			_show_bar(float(e.get("hp", _boss_max)))
			_play_phase_music(int(e.index))
			_status.text = "%s takes up %s." % [boss_data.display_name, _phase_name]
			_phase_cutscene(int(e.index), _phase_name)
		"boss_stance":
			_stance_need = float(e.threshold)
			_stance_taken = 0.0
			_status.text = "%s is gathering power — deal %d damage to break %s!" % [
				boss_data.display_name, roundi(_stance_need), String(e.name)]
		"boss_stance_meter":
			_stance_taken = float(e.taken)
		"boss_staggered":
			_status.text = "%s reels! Stunned for %ds and taking %d%% more damage — hit her now!" % [
				boss_data.display_name, roundi(float(e.seconds)), roundi(float(e.amp) * 100.0)]
		"boss_stance_broken":
			_stance_need = 0.0
			_status.text = "Broken! %s is staggered and takes extra damage." % boss_data.display_name
		"boss_empowered":
			_stance_need = 0.0
			_status.text = "%s is empowered — and lets loose!" % boss_data.display_name
		"boss_summon":
			if bool(e.get("edge", false)):
				return  # her steady trickle at the edge is not news every time
			_status.text = ("%s calls a swarm of thralls!" if bool(e.get("swarm", false)) else ("%s's Stalkers close in on your ranged units from the edge!" if bool(e.get("flank", false)) else "%s calls her shades — stay out of the circles!")) % boss_data.display_name
		"song_strike":
			_crystal_hp[int(e.crystal_uid)] = float(e.hp)
			_crystal_line.text = _crystal_text()
			_status.text = ("The song loops — %s strikes the Heart Crystal! %d loop%s left." % [
				boss_data.display_name, int(e.left), "" if int(e.left) == 1 else "s"]) if int(e.left) > 0 \
				else "The song loops one last time — the Heart Crystal shatters."
		"trial_start":
			_trial_until = float(e.t) + float(e.seconds)
			_trial_core = String(e.core_name)
			_status.text = "%s! She plants her %s and wards it — only units you DROP from the Barracks now can hurt it. Every drop is ready: drag units onto the field!" % [String(e.name), _trial_core]
			announce(String(e.name).to_upper(), "Drag units from the Barracks onto the glowing %s — %ds!" % [_trial_core, roundi(float(e.seconds))], Color(1.0, 0.82, 0.35))
		"trial_end":
			_trial_until = -1.0
			if bool(e.won):
				announce("%s BROKEN!" % String(e.core_name).to_upper(), ("Heart Crystal +%d  ·  she reels" % roundi(float(e.get("mended", 0.0)))) if float(e.get("mended", 0.0)) > 0.0 else "She reels!", Color(0.55, 1.0, 0.55), 2.2)
			else:
				announce("THE %s RIPENS" % String(e.core_name).to_upper(), ("She grows her %s" % String(e.get("petal", ""))) if String(e.get("petal", "")) != "" else "Too slow!", Color(1.0, 0.35, 0.35), 2.2)
			if e.has("crystal_uid"):
				_crystal_hp[int(e.crystal_uid)] = float(e.crystal_hp)
				_crystal_line.text = _crystal_text()
			if bool(e.won) and float(e.get("mended", 0.0)) > 0.0:
				_status.text = "The %s is broken — the Heart Crystal mends %d, and %s reels for %ds!" % [String(e.core_name), roundi(float(e.mended)), boss_data.display_name, roundi(float(e.stagger))]
			elif bool(e.won):
				_status.text = "The %s is broken — %s reels for %ds, taking extra damage!" % [String(e.core_name), boss_data.display_name, roundi(float(e.stagger))]
			elif String(e.get("petal", "")) != "":
				_status.text = "The %s ripens — %s grows her %s!" % [String(e.core_name), boss_data.display_name, String(e.petal)]
			else:
				_status.text = "The %s ripens: %s heals %d%% and every crystal cracks (−%d%%)." % [String(e.core_name), boss_data.display_name, roundi(float(e.heal) * 100.0), roundi(float(e.crack) * 100.0)]
		"petal_proc":
			var amt := roundi(float(e.amount))
			var call := ""
			match int(e.petal_kind):
				BossPetal.Kind.THORN:
					call = "THORNS −%d" % amt
				BossPetal.Kind.MIRROR:
					call = "MIRRORED −%d" % amt
				BossPetal.Kind.ROOT:
					call = "ROOTED +%d" % amt
				BossPetal.Kind.GALE:
					call = "SWIFT STRIKE"
				BossPetal.Kind.EMBER:
					call = "%d TILES BURN" % amt
				BossPetal.Kind.POLLEN:
					call = "%d SPROUT" % amt
				BossPetal.Kind.NOVA:
					call = "NOVA: %d SHOTS" % amt
				BossPetal.Kind.MULTISHOT:
					call = "TWIN SHOT"
				BossPetal.Kind.MEND:
					call = "MENDED +%d" % amt
				BossPetal.Kind.SPLASH:
					call = "BURST HITS %d" % amt
				BossPetal.Kind.SNIPER:
					call = "LONG SHOT"
				BossPetal.Kind.AURA:
					call = "%d WILTED" % amt
			_petal_calls[int(e.index)] = [call, Time.get_ticks_msec() * 0.001]
		"petal_bloom":
			_tint_petal(int(e.index), "bloomed")
			_status.text = "%s blooms: %s. Destroy its bud on the field to wither it!" % [
				String(e.name), String(e.get("note", ""))]
		"commander":
			var cc := Color(1.0, 0.45, 0.35) if String(e.command) == "rally" else (Color(1.0, 0.85, 0.4) if String(e.command) == "bulwark" else Color(0.6, 0.85, 1.0))
			announce(String(e.name).to_upper() + "!", String(BossFight.COMMANDS[StringName(e.command)].note), cc, 1.6)
		"petal_regrow":
			announce("HER PETALS REGROW", "%d lost petal%s bloom again — destroy the buds again!" % [int(e.count),
				"" if int(e.count) == 1 else "s"], Color(1.0, 0.45, 0.55), 2.6)
		"petal_wither":
			_tint_petal(int(e.index), "withered")
			_status.text = "%s withers — its power is gone, and %s reels." % [String(e.name),
				boss_data.display_name]
		"boss_retreat":
			if bool(e.get("gate", false)):
				_status.text = "%s hits her health gate — she can't be hurt while she recovers. Clear her summons!" % boss_data.display_name
			else:
				_status.text = "%s retreats to heal and calls everything she has — she takes %d%% more damage now. Hit her!" % [
					boss_data.display_name, roundi(float(e.vulnerability) * 100.0)]
		"boss_retreat_end":
			if bool(e.completed):
				_status.text = "%s returns stronger: +%d%% attack, +%d%% speed." % [
					boss_data.display_name, roundi(float(e.attack) * 100.0),
					roundi(float(e.speed) * 100.0)]
			else:
				_status.text = "Her retreat is cut short — she gains nothing from it."
		"boss_enrage":
			_enrage_shown = int(e.stacks)
			_status.text = "%s surges! Enraged ×%d: +%d%% attack, +%d%% speed, summons +%d%%. Finish her!" % [
				boss_data.display_name, int(e.stacks), roundi(float(e.attack) * 100.0),
				roundi(float(e.speed) * 100.0), roundi(float(e.minions) * 100.0)]
		"boss_ward":
			if int(e.shades) > 0:
				_status.text = "%d %s%s shield %s: she takes %d%% less damage. Kill them!" % [
					int(e.shades), ("sprout" if boss_data.minion_id == &"sprout" else "shade"),
					"" if int(e.shades) == 1 else "s", boss_data.display_name,
					roundi(float(e.cut) * 100.0)]
		"boss_windup":
			_status.text = "%s is charging %s!" % [boss_data.display_name, String(e.name)]
			_next_move = String(e.name)
		"crystal_rebuilding":
			_rebuild_at[int(e.uid)] = float(e.t) + float(e.seconds)
			_status.text = "The %s Crystal is down — its section reinforces the centre while it rebuilds." % BossFight.ZONE_NAMES[int(e.lane)]
		"crystal_restored":
			_crystal_down.erase(int(e.uid))
			_rebuild_at.erase(int(e.uid))
			_crystal_hp[int(e.uid)] = float(e.hp)
			_crystal_line.text = _crystal_text()
			_status.text = "The %s Crystal stands again. The Central Crystal is immune until it falls again." % BossFight.ZONE_NAMES[int(e.lane)]
		"boss_telegraph":
			_next_move = String(e.name)
			if int(e.get("executes", 0)) > 0:
				_status.text = "%s will EXECUTE every tier %d it hits — get them out of the dark red!" % [
					String(e.name), int(e.executes)]
		"boss_blaze":
			_status.text = "%s sets the ground burning — move out of the orange!" % String(e.name)
		"boss_suppress":
			_status.text = "%s seals the mana of %d of your units for %ds." % [String(e.name),
				(e.uids as Array).size(), roundi(float(e.seconds))]
		"boss_execute":
			_status.text = "%s executed %d of your tier %d units." % [String(e.name),
				(e.cells as Array).size(), int(e.tier)]
		"boss_strike":
			_next_move = ""
		"wave":
			_waves = int(e.index)
			_next_wave_at = float(e.t) + float(e.next_in)
			_status.text = "Wave %d: %d arrived%s." % [_waves, int(e.placed),
				(", %d waiting for room" % int(e.queued)) if int(e.queued) > 0 else ""]
		"death":
			if _crystal_hp.has(int(e.uid)):
				_crystal_down[int(e.uid)] = true
				_crystal_line.text = _crystal_text()
				_status.text = "A crystal has broken."
		"crystals_merge":
			_sealed = false
			_crystal_line.text = _crystal_text()
			_status.text = "The lane crystals are gone. The armies merge on the Central Crystal."
		"end":
			result = int(e.winner)


func _on_finished(_winner: int) -> void:
	phase = "over"
	var won := result == BoardModel.TEAM_B
	if won and play_cutscene:
		await _victory_cutscene()
	_banner.text = "VICTORY" if won else "DEFEAT"
	_banner.add_theme_color_override("font_color",
		Color(0.70, 0.95, 0.70) if won else Color(1.0, 0.45, 0.40))
	_banner.visible = true
	var clock := "%d:%02d" % [int(sim.duration()) / 60, int(sim.duration()) % 60]
	if won:
		_status.text = "%s falls after %s." % [boss_data.display_name, clock]
	elif not fight.crystals[3].is_alive():
		_status.text = "The Central Crystal falls after %s." % clock
	else:
		_status.text = "Time is up after %s — %s holds the field." % [
			clock, boss_data.display_name]
	if won:
		_victory_banner()
		if play_cutscene:
			await _pause(1.4)
	_again_btn.visible = true
	_show_results(won, clock)


# --- Her fall ---------------------------------------------------------------------

## The cutscene when her health reaches zero. Off for the headless smoke tests, which
## read the results the moment the fight is over; a click skips the rest of it.
var play_cutscene := DisplayServer.get_name() != "headless"
var cutscene_running := false
var _skip_cutscene := false
var _cutscene_layer: CanvasLayer = null


func _pause(seconds: float) -> void:
	## Waits `seconds`, or less if the player clicked to skip.
	var left := seconds
	while left > 0.0 and not _skip_cutscene and is_inside_tree():
		await get_tree().process_frame
		left -= get_process_delta_time()


func _victory_cutscene() -> void:
	## She reels, the field shakes and flashes red, rings of light burst from her, a
	## white-out — and her name, falling.
	cutscene_running = true
	_skip_cutscene = false
	_cutscene_layer = CanvasLayer.new()
	_cutscene_layer.layer = 4
	add_child(_cutscene_layer)
	var veil := ColorRect.new()
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	veil.color = Color(0.8, 0.08, 0.08, 0.0)
	veil.mouse_filter = Control.MOUSE_FILTER_STOP
	veil.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.pressed:
			_skip_cutscene = true)
	_cutscene_layer.add_child(veil)
	var fallen := Label.new()
	fallen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	fallen.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	fallen.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	fallen.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	fallen.text = "%s\nFALLS" % boss_data.display_name.to_upper()
	fallen.add_theme_font_size_override("font_size", 40)
	fallen.add_theme_color_override("font_color", Color(1.0, 0.86, 0.80))
	fallen.add_theme_constant_override("outline_size", 12)
	fallen.add_theme_color_override("font_outline_color", Color(0.25, 0.0, 0.0, 0.95))
	fallen.modulate.a = 0.0
	fallen.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cutscene_layer.add_child(fallen)

	var at := _view.cell_to_pos(fight.boss.cell)
	var fx := _view.effects()
	var origin := _view.position
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	Audio.play_boss_charge()
	# She reels: the field shakes, red pulses, rings of light burst from her.
	for beat in 7:
		if _skip_cutscene:
			break
		fx.ring(at, _view.tile_size * 0.3, _view.tile_size * (2.5 + beat * 0.8),
			Color(1.0, 0.32 + beat * 0.08, 0.25), 0.8)
		veil.color.a = 0.32
		var strength := 4.0 + beat * 2.0
		for f in 8:
			if _skip_cutscene:
				break
			_view.position = origin + Vector2(rng.randf_range(-strength, strength),
				rng.randf_range(-strength, strength))
			veil.color.a = maxf(veil.color.a - 0.05, 0.0)
			await get_tree().process_frame
		await _pause(0.08)
	_view.position = origin
	# The white-out, and her name.
	Audio.play_boss_slam()
	if not _skip_cutscene:
		for k in 3:
			fx.ring(at, _view.tile_size * 0.5, _view.tile_size * 9.0, Color(1.0, 0.95, 0.85), 1.2)
	veil.color = Color(1.0, 0.96, 0.90, 0.0)
	var tw := create_tween()
	tw.tween_property(veil, "color:a", 1.0, 0.35)
	tw.parallel().tween_property(fallen, "modulate:a", 1.0, 0.6)
	tw.tween_interval(0.3)
	tw.tween_property(veil, "color:a", 0.0, 1.1)
	await _pause(2.6)
	tw.kill()
	var out := create_tween()
	out.tween_property(fallen, "modulate:a", 0.0, 0.4)
	await _pause(0.45)
	_cutscene_layer.queue_free()
	_cutscene_layer = null
	_view.position = origin
	cutscene_running = false


func _victory_banner() -> void:
	## VICTORY slams in, gold and oversized, and settles.
	_banner.add_theme_color_override("font_color", Color(1.0, 0.86, 0.42))
	_banner.add_theme_font_size_override("font_size", 72)
	_banner.pivot_offset = Vector2(_banner.size.x * 0.5, 40.0)
	if not play_cutscene:
		return
	_banner.scale = Vector2(2.6, 2.6)
	_banner.modulate.a = 0.0
	var tw := create_tween()
	tw.tween_property(_banner, "scale", Vector2.ONE, 0.45).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.parallel().tween_property(_banner, "modulate:a", 1.0, 0.25)
	_view.effects().ring(_view.cell_to_pos(fight.boss.cell), _view.tile_size * 0.5,
		_view.tile_size * 12.0, Color(1.0, 0.86, 0.42), 1.0)
	Audio.play_promotion()


func result_rows(won: bool, clock: String) -> Array:
	## The results screen, as [label, value] rows — kept apart from the drawing so a
	## test can read exactly what the player is shown.
	var full := maxf(fight.boss.stat(StatModifier.Stat.MAX_HP), 1.0)
	var left := maxf(fight.boss.current_hp, 0.0) if fight.boss.is_alive() else 0.0
	var levels := 0
	for t in barracks.types:
		levels += barracks.level_of(t.id)
	var rows := [
		["Result", ("Victory in %s" % clock) if won else ("Defeat after %s" % clock)],
		["Boss health left", "%d%%" % roundi(left / full * 100.0)],
		["Phase reached", "%d of %d — %s" % [stats.phase_reached + 1, boss_data.phases.size(),
			boss_data.phases[mini(stats.phase_reached, boss_data.phases.size() - 1)].display_name]],
		["Damage dealt", "%s" % BossStats.short(stats.dealt)],
		["   to the boss", "%s" % BossStats.short(stats.to_boss)],
		["   to her summons", "%s" % BossStats.short(stats.to_summons)],
		["Damage taken", "%s" % BossStats.short(stats.taken)],
		["Units sent", "%d" % stats.deployed],
		["Units lost", "%d" % stats.lost],
		["Summons killed", "%d" % stats.summons_killed],
		["Crystals broken", "%d" % stats.crystals_broken],
		["Retreats she finished", "%d" % stats.retreats],
		["Enrage surges", "%d" % _enrage_shown],
		["Waves", "%d" % _waves],
		["Difficulty", BossDifficulty.name_of(GameSetup.boss_difficulty)],
		["Supply from damage", "%d" % roundi(barracks.damage_earned)],
		["Supply spent", "%d" % roundi(barracks.spent)],
		["Recruits / upgrade levels", "%d / %d" % [barracks.recruits, levels]],
	]
	var top := stats.top_dealers(3)
	for i in top.size():
		rows.append(["Top damage #%d" % (i + 1), "%s — %s" % [top[i][0],
			BossStats.short(float(top[i][1]))]])
	return rows


func _show_results(won: bool, clock: String) -> void:
	## A panel over the field with the whole fight in numbers, and the way out.
	if _results != null:
		_results.queue_free()
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	var shade := ColorRect.new()
	shade.color = Color(0.02, 0.02, 0.04, 0.78)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.mouse_filter = Control.MOUSE_FILTER_STOP
	layer.add_child(shade)
	_results = shade

	var panel := PanelContainer.new()
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.10, 0.07, 0.07, 0.97)
	box.border_color = Color(0.85, 0.30, 0.25) if not won else Color(0.55, 0.85, 0.55)
	box.set_border_width_all(3)
	box.set_corner_radius_all(12)
	box.set_content_margin_all(22)
	panel.add_theme_stylebox_override("panel", box)
	panel.position = Vector2(70, 150)
	panel.custom_minimum_size = Vector2(580, 0)
	shade.add_child(panel)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	panel.add_child(column)
	var title := Label.new()
	title.text = "VICTORY" if won else "DEFEAT"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 40)
	title.add_theme_color_override("font_color",
		Color(0.70, 0.95, 0.70) if won else Color(1.0, 0.45, 0.40))
	column.add_child(title)
	var sub := Label.new()
	sub.text = "%s — %s" % [boss_data.display_name, boss_data.title]
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.add_theme_font_size_override("font_size", 15)
	sub.add_theme_color_override("font_color", Color(0.80, 0.72, 0.66))
	column.add_child(sub)
	column.add_child(HSeparator.new())

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 24)
	grid.add_theme_constant_override("v_separation", 5)
	column.add_child(grid)
	for row in result_rows(won, clock):
		var k := Label.new()
		k.text = String(row[0])
		k.add_theme_font_size_override("font_size", 16)
		k.add_theme_color_override("font_color", Color(0.72, 0.76, 0.84))
		k.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(k)
		var v := Label.new()
		v.text = String(row[1])
		v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		v.add_theme_font_size_override("font_size", 16)
		v.add_theme_color_override("font_color", Color(0.98, 0.94, 0.86))
		grid.add_child(v)

	column.add_child(HSeparator.new())
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", 14)
	column.add_child(buttons)
	buttons.add_child(_button("Again", _on_again))
	buttons.add_child(_button("Menu", _on_menu))
	var look := _button("See the field", func(): _results.visible = false)
	look.custom_minimum_size = Vector2(170, 54)
	buttons.add_child(look)


func _cycle_speed() -> void:
	_speed_idx = (_speed_idx + 1) % SPEEDS.size()
	_player.speed = SPEEDS[_speed_idx]
	_speed_btn.text = "Speed x%d" % int(SPEEDS[_speed_idx])


func use_command(id: StringName) -> bool:
	## A commander ability button: fires it if it is ready.
	if phase != "fight" or fight == null or sim == null:
		return false
	if not fight.use_command(id):
		_status.text = "%s is not ready yet (%ds)." % [String(BossFight.COMMANDS[id].name), ceili(fight.command_cooldown_left(id))]
		return false
	return true


func _refresh_commands() -> void:
	if fight == null or sim == null:
		return
	for id in _cmd_btns:
		var b: Button = _cmd_btns[id]
		var left := fight.command_cooldown_left(id)
		var nm := String(BossFight.COMMANDS[id].name)
		var txt := nm if left <= 0.0 else "%s %ds" % [nm, ceili(left)]
		if b.text != txt:
			b.text = txt
		b.disabled = left > 0.0 or sim.is_finished()


func _on_again() -> void:
	get_tree().reload_current_scene()


func drop_onto_field(section: int, slot: int, global_pos: Vector2) -> bool:
	## A Barracks unit dragged onto the battlefield: during the fight it lands where it
	## was let go (or the nearest free tile), and that unit then waits its cooldown —
	## longer the higher its tier — before it can be dropped again. Its slot stays in
	## the Barracks, and in the waves, as before.
	var d := barracks.at(section, slot)
	if d == null:
		return false
	if phase != "fight" or sim == null or sim.is_finished():
		_status.text = "Units can be dropped onto the field once the fight has started."
		return false
	if not barracks.drop_ready(section, slot):
		_status.text = "%s can be dropped again in %ds." % [d.display_name, ceili(barracks.drop_left(section, slot))]
		return false
	var local := _view.to_local(global_pos)
	var cell := _view.pos_to_cell(local)
	if cell.x < 0 or cell.y < 0 or cell.x >= BoardModel.WIDTH or cell.y >= BoardModel.HEIGHT:
		# Let go somewhere that is not the field: nothing happens.
		return false
	var u := fight.drop_unit(d, cell)
	if u == null:
		_status.text = "No room to drop %s there." % d.display_name
		return false
	barracks.start_drop_cooldown(section, slot)
	units[u.uid] = u
	Audio.play_recruit()
	_status.text = "%s dropped onto the field — ready again in %ds." % [d.display_name,
		ceili(barracks.drop_cooldown_for(d))]
	if fight.is_trial_hand(u) and fight.trial_core != null:
		_status.text = "%s dropped — it goes straight for the %s!" % [d.display_name,
			fight.data.trial_core_name]
	_panel.refresh()
	return true


var quit_dialog: ConfirmationDialog = null


func _ask_quit() -> void:
	## The Menu button mid-fight asks first: quitting throws the fight away. Once it
	## is over there is nothing to lose, and it just goes.
	if phase == "over":
		_on_menu()
		return
	if quit_dialog == null:
		quit_dialog = ConfirmationDialog.new()
		quit_dialog.title = "Quit the battle?"
		quit_dialog.dialog_text = "Leave this fight and go back to the menu?\nEverything in it will be lost."
		quit_dialog.ok_button_text = "Quit"
		quit_dialog.cancel_button_text = "Keep playing"
		quit_dialog.confirmed.connect(_on_menu)
		add_child(quit_dialog)
	quit_dialog.popup_centered()


func _on_menu() -> void:
	BoardModel.reset_map()
	get_tree().change_scene_to_file(MENU_SCENE)


# --- The Hollow Bloom's flower field --------------------------------------------
#
# Each petal of the field wears the colour of the petal of hers it stands for: faint
# while that power sleeps, bright once it blooms, grey once its bud is cut down. Her
# heart, in the middle, is red like her.

const HEART_TINT := Color(0.85, 0.12, 0.16, 0.22)
const PETAL_TINT_ALPHA := {"dormant": 0.16, "bloomed": 0.42, "withered": 0.10}


func petal_tint(i: int, state: String) -> Color:
	if boss_data == null or i < 0 or i >= boss_data.petals.size():
		return Color(0, 0, 0, 0)
	var col: Color = boss_data.petals[i].color
	if state == "withered":
		col = Color(0.55, 0.55, 0.50)
	col.a = float(PETAL_TINT_ALPHA.get(state, 0.1))
	return col


func _tint_petal(i: int, state: String) -> void:
	if _view == null or i < 0 or i >= _view.petal_tints.size():
		return
	_view.petal_tints[i] = petal_tint(i, state)
	_view.queue_redraw()


# --- The Hollow Bloom's video --------------------------------------------------
#
# When her data names a background video and it is on this machine, it plays behind
# the top of the screen (the HUD and the field), looped, in place of the gradient
# sky: the ground tiles turn see-through so it shows between the units. Its song is
# her music for the whole fight. The video carries no sound of its own; the song plays
# on the game's music player (so the volume settings apply) and the video follows it,
# starting over whenever the song does.

## The part of the screen the video covers: everything above the Barracks.
const VIDEO_RECT := Rect2(0.0, 0.0, 720.0, 840.0)
## How solid the ground stays over the video.
const VIDEO_GROUND_ALPHA := 0.35
## How far the video may wander from the song, in seconds, before it is pulled back.
const VIDEO_DRIFT := 0.4
var _resync_wait := 0.0
var _video: VideoStreamPlayer = null
var _song_pos := 0.0


func has_video() -> bool:
	return _video != null


func _has_file(path: String) -> bool:
	return not path.is_empty() and ResourceLoader.exists(path)


func _build_video() -> bool:
	if boss_data == null or not _has_file(boss_data.background_video):
		return false
	var stream := load(boss_data.background_video) as VideoStream
	if stream == null:
		return false
	var layer := CanvasLayer.new()
	layer.layer = -1
	add_child(layer)
	# Under the video, and under the Barracks below it: a dark night.
	var under := ColorRect.new()
	under.color = Color(0.03, 0.02, 0.05)
	under.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	under.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(under)
	_video = VideoStreamPlayer.new()
	_video.stream = stream
	_video.expand = true
	_video.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_video.volume_db = -80.0
	_video.finished.connect(_restart_video)
	layer.add_child(_video)
	# Placed once it is in the tree: a size set before that is lost to the stream's own.
	_video.position = VIDEO_RECT.position
	_video.size = VIDEO_RECT.size
	_video.custom_minimum_size = VIDEO_RECT.size
	_video.play()
	_view.ground_alpha = VIDEO_GROUND_ALPHA
	# Over the video the water round the flower is left out, so the video shows there.
	_view.water_voids = false
	_outline_hud()
	return true


func _restart_video() -> void:
	if _video != null:
		_video.stop()
		_video.play()


func _restart_song() -> void:
	## Back to the top of the song and the video together: called when the fight
	## starts, so the fight's clock and the music's agree from the first beat.
	if boss_data == null or not _has_file(boss_data.background_music):
		return
	Audio.stop_music()
	_play_phase_music(0)
	_song_pos = 0.0
	_restart_video()


func _follow_song() -> void:
	## The video follows the song: whenever the two drift apart by more than a few
	## frames (the song looping, a stall, a hiccup) the video is put back on the
	## song's position.
	if _video == null or not Audio.now_playing().begins_with("boss_song"):
		return
	var pos := Audio.music_position()
	if not _video.is_playing():
		_video.play()
	_resync_wait -= get_process_delta_time()
	if _resync_wait <= 0.0 and absf(_video.stream_position - pos) > VIDEO_DRIFT:
		# At most once a second, so a seek that lands a little off is not chased.
		_video.stream_position = pos
		_resync_wait = 1.0
	_song_pos = pos


# --- The Hollow Bloom's sky ----------------------------------------------------
#
# Behind her field the sky goes from night to dawn with her music: each new phase
# breaks in with a white flash, then the sky warms a step — and by her last phase it
# is a full pink-and-orange dawn.

## Top and bottom colours of the sky for each phase, night to dawn.
const DAWN := [
	[Color(0.05, 0.03, 0.09), Color(0.08, 0.04, 0.12)],
	[Color(0.10, 0.06, 0.18), Color(0.22, 0.09, 0.20)],
	[Color(0.30, 0.13, 0.30), Color(0.55, 0.22, 0.25)],
	[Color(0.92, 0.55, 0.62), Color(1.00, 0.66, 0.38)],
]
var _dawn_sky: TextureRect = null
var _dawn_gradient: Gradient = null
var _dawn_flash: ColorRect = null
var dawn_stage := 0


func _build_dawn() -> void:
	var layer := CanvasLayer.new()
	layer.layer = -1
	add_child(layer)
	_dawn_gradient = Gradient.new()
	_dawn_gradient.set_color(0, DAWN[0][0])
	_dawn_gradient.set_color(1, DAWN[0][1])
	var tex := GradientTexture2D.new()
	tex.gradient = _dawn_gradient
	tex.fill_from = Vector2(0.5, 0.0)
	tex.fill_to = Vector2(0.5, 1.0)
	_dawn_sky = TextureRect.new()
	_dawn_sky.texture = tex
	_dawn_sky.stretch_mode = TextureRect.STRETCH_SCALE
	_dawn_sky.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_dawn_sky.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(_dawn_sky)
	# The flash sits over everything but the results, and lets the mouse through.
	var top := CanvasLayer.new()
	top.layer = 3
	add_child(top)
	_dawn_flash = ColorRect.new()
	_dawn_flash.color = Color(1, 1, 1, 0)
	_dawn_flash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_dawn_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(_dawn_flash)
	_outline_hud()


func _outline_hud() -> void:
	# A light sky behind light text: every line of the HUD gets a dark outline.
	for l in [_title, _crystal_line, _clock_line, _counter, _enrage_line, _boss_stats, _status]:
		if l != null:
			l.add_theme_constant_override("outline_size", 6)
			l.add_theme_color_override("font_outline_color", Color(0.06, 0.03, 0.08, 0.95))


func dawn_to(stage: int) -> void:
	## A white flash, and the sky warms to `stage` over a few seconds.
	stage = clampi(stage, 0, DAWN.size() - 1)
	if _dawn_sky == null or stage == dawn_stage:
		return
	dawn_stage = stage
	_dawn_flash.color = Color(1, 1, 1, 0.85)
	var flash := create_tween()
	flash.tween_property(_dawn_flash, "color:a", 0.0, 0.9).set_ease(Tween.EASE_OUT)
	var from_top: Color = _dawn_gradient.get_color(0)
	var from_bottom: Color = _dawn_gradient.get_color(1)
	var to_top: Color = DAWN[stage][0]
	var to_bottom: Color = DAWN[stage][1]
	var sky := create_tween()
	sky.tween_method(func(k: float) -> void:
		_dawn_gradient.set_color(0, from_top.lerp(to_top, k))
		_dawn_gradient.set_color(1, from_bottom.lerp(to_bottom, k)), 0.0, 1.0, 3.0)


func _play_phase_music(index: int) -> bool:
	## The phase's own stretch of music, looped until the next phase. When the file
	## is not there (the web build never has it) whatever is playing carries on.
	## Asking for the stretch that is already playing changes nothing, so the
	## Theme 1 that starts on the setup screen runs on into the fight unbroken.
	if boss_data == null or index < 0 or index >= boss_data.phases.size():
		return false
	if _has_file(boss_data.background_music):
		# One song for the whole fight: the same key every phase, so it plays on.
		if Audio.play_segment("boss_song", boss_data.background_music, 0.0, 0.0,
				boss_data.background_music_db):
			_track = "Flower Boss"
			return true
	var p := boss_data.phases[index]
	if Audio.play_segment("boss_phase_%d" % index, p.music_path, p.music_from, p.music_to):
		_track = p.music_label
		return true
	# Her own themes are not on this machine (never in the web build): each phase gets
	# one of the game's own boss tracks instead, a different one per phase, so the
	# music still turns over when she does.
	var stand_in := stand_in_track(index)
	if stand_in.is_empty():
		return false
	Audio.play_music(stand_in)
	_track = p.music_label if not p.music_label.is_empty() else "Theme %d" % (index + 1)
	return true


## The game's own boss tracks standing in for her phase themes, shuffled once a fight.
var _stand_ins: Array[String] = []


func stand_in_track(index: int) -> String:
	if _stand_ins.is_empty():
		_stand_ins = GameSetup._live_boss_tracks()
		if _stand_ins.is_empty():
			var battle := GameSetup.roll_battle_track()
			if not battle.is_empty():
				_stand_ins.append(battle)
		_stand_ins.shuffle()
	if _stand_ins.is_empty():
		return ""
	return _stand_ins[index % _stand_ins.size()]


func _show_bar(hp: float) -> void:
	## Each phase is its own bar: the HUD shows only the current one, full to empty,
	## and says which of the four it is.
	var phases := boss_data.phases
	var top := phases[_bar_index].hp_threshold * _boss_max
	var bottom := (phases[_bar_index + 1].hp_threshold * _boss_max
		if _bar_index + 1 < phases.size() else 0.0)
	_hp_bar.max_value = maxf(top - bottom, 1.0)
	_hp_bar.value = clampf(hp - bottom, 0.0, top - bottom)
	_title.text = "%s — bar %d of %d: %s" % [boss_data.display_name, _bar_index + 1,
		phases.size(), phases[_bar_index].display_name]

## The phase-change cutscene: the field darkens, the camera turns to her, and the new
## phase is announced across the screen while she is sealed and gathering herself —
## then she opens with the phase's signature move.
var _cutscene: Control = null
var phase_banner_text := ""


func _phase_cutscene(index: int, name: String) -> void:
	phase_banner_text = "PHASE %d\n%s" % [index + 1, name.to_upper()]
	if _cutscene != null and is_instance_valid(_cutscene):
		_cutscene.queue_free()
	var layer := CanvasLayer.new()
	layer.layer = 4
	add_child(layer)
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(root)
	_cutscene = root
	var dim := ColorRect.new()
	dim.color = Color(0.10, 0.0, 0.02, 0.0)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(dim)
	var banner := Label.new()
	banner.text = phase_banner_text
	banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	banner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	banner.offset_top = -120.0
	banner.add_theme_font_size_override("font_size", 64)
	banner.add_theme_color_override("font_color", Color(1.0, 0.82, 0.70))
	banner.add_theme_constant_override("outline_size", 14)
	banner.add_theme_color_override("font_outline_color", Color(0.25, 0.0, 0.02))
	banner.modulate.a = 0.0
	banner.scale = Vector2(1.3, 1.3)
	banner.pivot_offset = Vector2(360, 640)
	root.add_child(banner)
	# Turn the camera to her, so the transformation is seen.
	if fight != null and fight.boss != null:
		_view.centre_on(fight.boss.cell)
	var t := create_tween().set_parallel(true)
	t.tween_property(dim, "color:a", 0.55, 0.35)
	t.tween_property(banner, "modulate:a", 1.0, 0.35)
	t.tween_property(banner, "scale", Vector2.ONE, 0.45).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	t.chain().tween_interval(1.6)
	t.chain().set_parallel(true)
	t.tween_property(dim, "color:a", 0.0, 0.6)
	t.tween_property(banner, "modulate:a", 0.0, 0.6)
	t.chain().tween_callback(layer.queue_free)
	Audio.play_boss_slam()


func toggle_barracks() -> void:
	## Folds the Barracks away and lets the field take its space, or brings it back.
	barracks_hidden = not barracks_hidden
	_panel.visible = not barracks_hidden
	_collapse_btn.text = "▴ Show Barracks" if barracks_hidden else "▾ Hide Barracks"
	_collapse_btn.position.y = (BARRACKS_AREA.end.y - 26.0) if barracks_hidden else 818.0
	var area := BOARD_AREA
	if barracks_hidden:
		area.size.y = BARRACKS_AREA.end.y - BOARD_AREA.position.y - 30.0
	_view.fit_to(area)
	Audio.play_confirm()


func boss_stats_text() -> String:
	## Everything she has gained, at a glance: attack against her base, attack speed,
	## mending, lifesteal, her single-hit cap and ranged resistance.
	var b := fight.boss
	var atk := b.stat(StatModifier.Stat.ATTACK_DAMAGE)
	var base := maxf(boss_data.attack_damage, 1.0)
	var spd := b.stat(StatModifier.Stat.ATTACK_SPEED) / maxf(boss_data.attack_speed, 0.01)
	var p := boss_data.phases[mini(fight.phase, boss_data.phases.size() - 1)]
	var regen := b.stat(StatModifier.Stat.MAX_HP) * p.regen
	var steal := b.stat(StatModifier.Stat.LIFESTEAL)
	var cap := fight.max_hit()
	var line := "Boss  ATK %d (x%.2f)  ·  SPD x%.2f  ·  Regen %d/s  ·  Steal %d%%  ·  Hit cap %s  ·  Ranged -%d%%" % [
		roundi(atk), atk / base, spd, roundi(regen), roundi(steal * 100.0),
		"none" if is_inf(cap) else str(roundi(cap)), roundi((p.ranged_resist if p.ranged_resist > 0.0 else boss_data.ranged_resist) * 100.0)]
	return line


func petal_hud_text() -> String:
	## Her petals at a glance, each in its own colour: what a bloomed one does and what
	## it has done so far; a withered one struck through; the next one's bloom time.
	if fight == null or fight.petal_count() == 0:
		return ""
	var parts: PackedStringArray = []
	var next_at := INF
	for i in boss_data.petals.size():
		var p: BossPetal = boss_data.petals[i]
		var st: String = fight.petal_state.get(i, "dormant")
		var hex := p.color.to_html(false)
		if st == "withered":
			parts.append("[color=#8a867c][s]%s[/s][/color]" % p.display_name.replace(" Petal", ""))
			continue
		if st != "bloomed":
			if p.bloom_time >= 0.0:
				next_at = minf(next_at, p.bloom_time)
			continue
		var done := float(fight.petal_totals.get(p.kind, 0.0))
		var what := ""
		match p.kind:
			BossPetal.Kind.GALE:
				what = "+%d%% attack speed" % roundi(p.power * 100.0)
			BossPetal.Kind.MIRROR:
				what = "shots bounce back %d%% · %s returned" % [roundi(p.power * 100.0), _short(done)]
			BossPetal.Kind.THORN:
				what = "melee hurts back %d%% · %s returned" % [roundi(p.power * 100.0), _short(done)]
			BossPetal.Kind.ROOT:
				what = "heals standing still · %s mended" % _short(done)
			BossPetal.Kind.EMBER:
				what = "burning ground · %d tiles set alight" % roundi(done)
			BossPetal.Kind.POLLEN:
				what = "%d seedlings every %ds · %d sprouted" % [roundi(p.power), roundi(p.period), roundi(done)]
			BossPetal.Kind.NOVA:
				what = "%d piercing shots all round every %ds · %d fired" % [fight.nova_rays(), roundi(p.period), roundi(done)]
			BossPetal.Kind.MULTISHOT:
				what = "every projectile %s, +%d%% crit · %d extra" % ["tripled" if fight.shot_count() > 2 else "doubled", roundi(fight.boss_crit_bonus(fight.boss) * 100.0), roundi(done)]
			BossPetal.Kind.MEND:
				what = "heals %.1f%%/s · %s mended" % [p.power * fight.rage_mult() * 100.0, _short(done)]
			BossPetal.Kind.SPLASH:
				what = "basic shots burst %d%% · %d splashed" % [roundi(minf(p.power * fight.rage_mult(), 1.5) * 100.0), roundi(done)]
			BossPetal.Kind.SNIPER:
				what = "shoots the far army · %d long shots" % roundi(done)
			BossPetal.Kind.AURA:
				what = "aura hurts + slows within %d · %d wilted" % [fight.aura_radius(), roundi(done)]
		var pc: Array = _petal_calls.get(i, [])
		if not pc.is_empty() and Time.get_ticks_msec() * 0.001 - float(pc[1]) < PETAL_CALL_SECONDS:
			what += "  [b][color=#%s]%s![/color][/b]" % [p.color.lightened(0.35).to_html(false), String(pc[0])]
		parts.append("[color=#%s]● %s[/color] %s" % [hex, p.display_name.replace(" Petal", ""), what])
	var head := "Petals %d/%d" % [fight.petals_bloomed(), fight.petal_count()]
	if fight.enrage_stacks > 0:
		# Her enrage (rage) surges strengthen every petal.
		head += " [color=#ff5a4a][b]ENRAGED ×%d: petals +%d%%[/b][/color]" % [fight.enrage_stacks,
			roundi(BossFight.RAGE_PETAL_SCALE * fight.enrage_stacks * 100.0)]
	if boss_data.petal_enhanced:
		# The difficulty: her stronger petals.
		head += " [color=#ffb0d0][b]ENHANCED ×%.2f[/b][/color]" % boss_data.petal_power_mult
	if parts.is_empty() and next_at < INF and _player != null:
		return "%s  ·  the first blooms in %s" % [head, _mmss(maxf(next_at - _player.clock(), 0.0))]
	return head + ":  " + "   ".join(parts)


func _short(v: float) -> String:
	if v >= 10000.0:
		return "%.0fk" % (v / 1000.0)
	if v >= 1000.0:
		return "%.1fk" % (v / 1000.0)
	return str(roundi(v))


func _lanes_standing() -> bool:
	## Whether any lane crystal stands, rebuilt ones included: the Central Crystal is
	## immune while one does.
	for i in mini(3, _crystal_uids.size()):
		if not _crystal_down.has(_crystal_uids[i]):
			return true
	return false
