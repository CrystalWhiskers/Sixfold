extends Node

const ROUNDS := 6
## A stall guard, not a performance budget — and frames are the wrong unit for
## it, which is why this number is so large.
##
## The round-end and battle-start holds are REAL-TIME timers. Headless Godot runs
## _process as fast as the machine allows, so how many frames pass during a
## 0.2-second hold depends entirely on how loaded the box is: on a quiet run it
## was blowing a 20,000-frame budget and reporting "stuck in phase Battle", which
## read exactly like a hung round loop and was nothing of the kind. It failed
## about one run in three.
##
## Kept as frames rather than converted to seconds because every other counter in
## here is frames, and the only job this has is to stop an actually-hung suite
## from running forever. Six figures of headroom costs a couple of seconds in the
## worst case and removes the false alarm entirely.
const MAX_FRAMES := 400000

var _main: Node2D
var _frames := 0
var _rounds_played := 0
## music_checks as it stood once setup finished. The wiring check below counts
## from here, because the boss-rule checks at setup call _refresh_music() a few
## times themselves and would otherwise satisfy the very count they are meant to
## leave alone.
var _music_checks_at_start := 0
var _force_seen := false
var _force_min := 999
var _force_wipe_seen := false
var _inspector_checked := false
var _recruits_seen := 0
var _spent_seen := 0
var _no_room_seen := false
var _failed := 0
var _last_phase := -1
var _buff_picks := 0
var _picker_frames := 0
var _hold_checked := false
var _start_hold_checked := false
var _status_overflow := ""
var _hud_overflow := ""
var _done := false
var _roster_before := -1
var _roster_after := -1


func _ready() -> void:
	print("\n=== Sixfold — scene smoke test ===\n")
	var packed := load("res://scenes/main.tscn") as PackedScene
	if packed == null:
		push_error("main.tscn failed to load")
		get_tree().quit(1)
		return
	GameSetup.reload_catalogue()
	GameSetup.mode = GameSetup.Mode.VS_COMPUTER
	var forced := OS.get_environment("SIXFOLD_SEED")
	if not forced.is_empty():
		GameSetup.debug_seed = forced.to_int()
		print("(forced match seed %d)" % GameSetup.debug_seed)
	for i in GameSetup.SLOTS:
		GameSetup.set_slot(BoardModel.TEAM_B, i, 5 + i)
		GameSetup.set_slot(BoardModel.TEAM_A, i, 5 + i)
	_main = packed.instantiate() as Node2D
	if _main == null:
		push_error("main.tscn did not instantiate as Node2D")
		get_tree().quit(1)
		return
	add_child(_main)
	_main._player.speed = 80.0
	_check_unbound_board_survives()
	_check_every_sound_loaded()
	_check_aura_zone_overlay()


func _process(_delta: float) -> void:
	if _done:
		return
	_frames += 1
	if _frames < 3:
		return

	if _frames == 3:
		_check("scene has a BoardView", _main.get_node_or_null("BoardView") != null)
		_check("the bench is gone from the scene",
		_main.get_node_or_null("UI/Root/Bench") == null,
		"a Bench node is still in main.tscn")
		_check("loadout resolved", _main.loadout != null)
		_check("every unit on the board came from the loadout",
			_all_from_loadout(), "something was drawn that is not in the loadout")
		_check("the round-end pause is long enough to read",
			_main.round_end_hold >= 1.0,
			"hold is %.2fs" % _main.round_end_hold)
		# Short, because every hold is real time and the suite plays several rounds.
		_main.round_end_hold = 0.05
		_main.battle_start_hold = 0.15
		_check("the status line wraps instead of running off the screen",
			_main._status.autowrap_mode != TextServer.AUTOWRAP_OFF)
		var screen := Rect2(Vector2.ZERO, _main.get_viewport_rect().size)
		_check("the status line stays inside the window",
			screen.encloses(Rect2(_main._status.position, _main._status.size)),
			"label at %s sized %s" % [_main._status.position, _main._status.size])
		_check("the first draw landed on the board",
			_main.board.count_of(BoardModel.TEAM_B) == MatchState.UNITS_PER_DRAW,
			"got %d units, expected %d" % [
				_main.board.count_of(BoardModel.TEAM_B), MatchState.UNITS_PER_DRAW])
		_check("opponent deployed", _main.board.count_of(BoardModel.TEAM_A) > 0)
		_check("board starts within bounds", _all_units_in_bounds())
		_check_fog_up()

	_watch_status_label()
	_watch_force_bar()

	var phase: int = MatchState.phase
	if phase != _last_phase:
		_last_phase = phase

	match phase:
		MatchState.Phase.BATTLE:
			_watch_round_end_hold()
		MatchState.Phase.PREP:
			_do_prep()
		MatchState.Phase.BUFF_PICK:
			_do_buff_pick()
		MatchState.Phase.ROUND_END:
			_rounds_played += 1
			_check("round %d left a legal board" % _rounds_played, _all_units_in_bounds())
			_check("no unit sits in the neutral row after a round" , _none_in_neutral_row())
			_roster_after = _main.board.all_units().size()
			_check("the whole roster comes back after the battle",
				_roster_after == _roster_before
					+ (_main._kept_recruits - _recruits_seen)
					- (_main._spent_casters - _spent_seen),
				"%d before, %d after, %d raised, %d spent" % [
					_roster_before, _roster_after,
					_main._kept_recruits - _recruits_seen,
					_main._spent_casters - _spent_seen])
			_recruits_seen = _main._kept_recruits
			_spent_seen = _main._spent_casters
			_check("everyone is restored at full health", _all_at_full_health())
			if _rounds_played >= ROUNDS or MatchState.is_match_over():
				_report()
				return
			_main._on_fight_pressed()
		MatchState.Phase.MATCH_END:
			# A drawn round costs both sides a life, so both can cross the line
			# together and a drawn MATCH is now a legal outcome. What has to hold is
			# that somebody actually ran out of lives, not that somebody won.
			_check("match ended because a side ran out of lives",
				MatchState.wins[0] >= MatchState.WINS_NEEDED
				or MatchState.wins[1] >= MatchState.WINS_NEEDED,
				"scores %d-%d" % [MatchState.wins[0], MatchState.wins[1]])
			# The round loop has to ASK the boss rule, once per prep phase. The
			# checks further down prove the rule answers correctly; this is the one
			# that proves the call site is still there.
			# Run HERE, after the match, because it puts a tier 6 on the board and
			# takes it off again. Doing that during setup left the first round with
			# a board the round loop could not resolve and the suite hung in the
			# battle phase — a mutating check belongs where there is nothing left to
			# disturb.
			_check_banned_buffs_reach_the_picker()
			_check_the_boss_rule_reaches_the_music()
			_check_the_charge_reaches_the_view()
			_check_double_click_merges()
			_check_the_apex_and_the_puppet_are_marked()
			_check_merge_all_button()
			_check_the_assassin_cloaks_before_it_jumps()
			_check_possession_reaches_the_view()
			_check_the_powderkeg_reaches_the_view()
			_check_the_banner_is_planted_on_the_view()
			var asked: int = _main.music_checks - _music_checks_at_start
			_check("the boss rule was asked at every round start",
				asked >= _rounds_played and asked > 0,
				"asked %d times over %d rounds" % [asked, _rounds_played])
			_report()
			return

	if _frames > MAX_FRAMES:
		_check("test completed before the frame budget", false,
			"stuck in phase %s after %d frames" % [MatchState.phase_name(), _frames])
		_report()


func _do_buff_pick() -> void:
	var picker: BuffPicker = _main._picker
	if picker == null or not picker.visible:
		return
	_picker_frames += 1
	if _picker_frames < 4:
		return
	_picker_frames = 0
	if _buff_picks == 0:
		var options: Array = picker._options
		_check("the picker offers three buffs", options.size() == BuffPool.OPTIONS,
			"offered %d" % options.size())
		_check("the rolled rarity is one the odds allow",
			MatchState.rarity_chance(picker._rarity) > 0.0,
			"%s had a 0%% chance on pick %d" % [
				BuffData.rarity_name(picker._rarity), MatchState.buff_pick_number()])
		_check("the picker tells you what the odds were",
			not String(picker._subtitle.text).is_empty()
			and picker._subtitle.visible,
			"subtitle reads '%s'" % picker._subtitle.text)
		var descriptions_read := true
		for o in options:
			if String(o.describe(picker._rarity)).is_empty():
				descriptions_read = false
		_check("every offered buff describes itself", descriptions_read)
		_check_cards_are_on_screen(picker)
		_check_buff_bars_are_placed()
	var before: int = _main._buffs_for(BoardModel.TEAM_B).size()
	picker._on_take(0)
	_buff_picks += 1
	_check("taking a buff records it for the player",
		_main._buffs_for(BoardModel.TEAM_B).size() == before + 1)
	_check("the opponent picks at the same rarity",
		_main._buffs_for(BoardModel.TEAM_A).size() == before + 1)
	var yours: Dictionary = _main._buffs_for(BoardModel.TEAM_B).picks[before]
	var theirs: Dictionary = _main._buffs_for(BoardModel.TEAM_A).picks[before]
	_check("both sides land on the same rarity even though it was rolled",
		yours.rarity == theirs.rarity,
		"you got %s, they got %s" % [
			BuffData.rarity_name(yours.rarity), BuffData.rarity_name(theirs.rarity)])
	_check("the picker closes once a buff is taken", not picker.visible)
	_check("the buff round moves straight into prep",
		MatchState.phase == MatchState.Phase.PREP,
		"phase is %s" % MatchState.phase_name())
	_check_bars_show_the_picks()


func _bar(team: int) -> BuffBar:
	return _main._bars[team]


func _check_buff_bars_are_placed() -> void:
	var board_top: float = _main._board_view.position.y
	var board_bottom: float = board_top + BoardModel.HEIGHT * _main._board_view.tile_size
	var mine := _bar(BoardModel.TEAM_B)
	var theirs := _bar(BoardModel.TEAM_A)

	_check("your buff bar sits under your half of the board",
		mine.position.y >= board_bottom,
		"bar at y %.0f, board ends at %.0f" % [mine.position.y, board_bottom])
	_check("the opponent's buff bar sits above their half",
		theirs.position.y + theirs.size.y <= board_top,
		"bar ends at y %.0f, board starts at %.0f" % [
			theirs.position.y + theirs.size.y, board_top])
	_check("both bars line up with the board",
		is_equal_approx(mine.position.x, _main._board_view.position.x)
		and is_equal_approx(theirs.position.x, _main._board_view.position.x))

	var screen := Rect2(Vector2.ZERO, _main.get_viewport_rect().size)
	_check("both bars are inside the window",
		screen.encloses(Rect2(mine.position, mine.size))
		and screen.encloses(Rect2(theirs.position, theirs.size)))
	_check("the two bars are told apart by heading",
		mine.heading != theirs.heading and not mine.heading.is_empty())


func _check_bars_show_the_picks() -> void:
	var mine := _bar(BoardModel.TEAM_B)
	var theirs := _bar(BoardModel.TEAM_A)
	_check("your bar lists every buff you hold",
		mine._entries.size() == _main._buffs_for(BoardModel.TEAM_B).size(),
		"%d chips for %d buffs" % [
			mine._entries.size(), _main._buffs_for(BoardModel.TEAM_B).size()])
	_check("you can read the opponent's buffs off their bar",
		theirs._entries.size() == _main._buffs_for(BoardModel.TEAM_A).size()
		and theirs._entries.size() > 0,
		"%d chips for %d buffs" % [
			theirs._entries.size(), _main._buffs_for(BoardModel.TEAM_A).size()])
	_check_hover_reads_a_buff(theirs)
	_check_hover_reads_a_buff(mine)
	_check_idle_buffs_are_greyed(theirs, BoardModel.TEAM_A)


func _check_idle_buffs_are_greyed(bar: BuffBar, team: int) -> void:
	var present: Dictionary = _main._types_on_board(team)
	var mismatched: PackedStringArray = []
	for i in bar._entries.size():
		var e: Dictionary = bar._entries[i]
		var want: bool = TeamBuffs.is_live(_main._buffs_for(team).picks[i].buff, present)
		if bool(e.live) != want:
			mismatched.append(String(e.text))
		if not bool(e.live) and String(e.idle_reason).is_empty():
			mismatched.append("%s has no reason" % e.text)
	_check("every chip's live/greyed state matches the board",
		mismatched.is_empty(), "; ".join(mismatched))

	var starved := TeamBuffs.new()
	starved.add(_main._buffs.by_id(&"ironwall"), BuffData.Rarity.GOLD)
	var probe := BuffBar.new()
	probe.size = bar.size
	probe.set_picks(starved.picks, {&"archer": true})
	_check("a unit buff with none of that unit out reads as greyed",
		not bool(probe._entries[0].live))
	_check("its tooltip says why it is doing nothing",
		probe._get_tooltip(probe._chips[0].get_center()).contains("Inactive"),
		probe._get_tooltip(probe._chips[0].get_center()))
	probe.set_picks(starved.picks, {&"warden": true})
	_check("it lights back up when that unit returns to the board",
		bool(probe._entries[0].live)
		and not probe._get_tooltip(probe._chips[0].get_center()).contains("Inactive"))
	probe.free()


func _check_hover_reads_a_buff(bar: BuffBar) -> void:
	_check("the bar can be hovered at all",
		bar.mouse_filter != Control.MOUSE_FILTER_IGNORE,
		"mouse_filter is %d" % bar.mouse_filter)
	_check("hovering a chip is possible — the bar remembers where it drew them",
		bar._chips.size() == bar._entries.size(),
		"%d hit areas for %d chips" % [bar._chips.size(), bar._entries.size()])
	if bar._chips.is_empty():
		return

	var tip: String = bar._get_tooltip(bar._chips[0].get_center())
	var first: Dictionary = bar._entries[0]
	_check("hovering an enemy buff tells you what it does",
		tip.contains(first.text) and tip.contains(first.rarity)
		and tip.contains(String(first.detail)),
		"tooltip was '%s'" % tip)
	_check("hovering empty bar space says nothing",
		bar._get_tooltip(Vector2(bar.size.x - 2.0, bar.size.y * 0.5)).is_empty())
	_check("the tooltip is built as a wrapped panel, not one long line",
		bar._make_custom_tooltip(tip) is PanelContainer)


func _check_cards_are_on_screen(picker: BuffPicker) -> void:
	var screen := Rect2(Vector2.ZERO, picker.get_viewport_rect().size)
	# The column ends with the reroll row, which is not an option card. Dropped by
	# identity rather than by counting from the end, so adding anything else to the
	# column later cannot quietly make this miscount again.
	var cards: Array[Node] = []
	for child in picker._column.get_children():
		if child != picker._reroll and not child.is_ancestor_of(picker._reroll):
			cards.append(child)
	_check("the picker built a card for every option",
		cards.size() == picker._options.size(),
		"%d cards for %d options" % [cards.size(), picker._options.size()])
	_check("and a reroll below them", picker._reroll != null
		and picker.rerolls_left() > 0,
		"%d rerolls" % picker.rerolls_left())

	var offenders: PackedStringArray = []
	var last_bottom := -1.0
	var stacked := true
	for i in cards.size():
		var card: Control = cards[i]
		var r := Rect2(card.global_position, card.size)
		if r.size.x <= 1.0 or r.size.y <= 1.0:
			offenders.append("card %d has no size (%s)" % [i, r.size])
			continue
		if not screen.encloses(r):
			offenders.append("card %d at %s spills out of %s" % [i, r, screen.size])
		if r.position.y < last_bottom:
			stacked = false
		last_bottom = r.position.y + r.size.y
	_check("every buff card sits fully inside the window", offenders.is_empty(),
		"; ".join(offenders))
	_check("the cards stack top to bottom, not side by side", stacked)

	if cards.size() >= 2:
		var a: Control = cards[0]
		var b: Control = cards[1]
		_check("the stack is horizontally centred",
			is_equal_approx(a.global_position.x, b.global_position.x)
			and absf((a.global_position.x + a.size.x * 0.5) - screen.size.x * 0.5) < 2.0,
			"card left edges at %.1f and %.1f, screen is %.0f wide" % [
				a.global_position.x, b.global_position.x, screen.size.x])
		_check("the stack sits in the lower half of the screen",
			a.global_position.y > screen.size.y * 0.4,
			"top card starts at y %.0f of %.0f" % [
				a.global_position.y, screen.size.y])


func _all_from_loadout() -> bool:
	# This used to name five units by hand, from back when those five were the
	# new ones. It survived two roster reorders as a list of the wrong names. The
	# invariant worth holding is that the board is drawn from the loadout and
	# nothing leaks in from outside it.
	# Per team, from the loadout that team actually drew with. `_main.loadout` is
	# the starter file on disk, which is *not* what the board was dealt from once
	# the slots have been set — comparing against it fails for the wrong reason.
	for team in [BoardModel.TEAM_A, BoardModel.TEAM_B]:
		var lo: LoadoutData = _main._loadout_for(team)
		if lo == null:
			return false
		var allowed := {}
		for d in lo.units:
			allowed[String(d.id)] = true
		for u in _main.board.units_of(team):
			if not allowed.has(String(u.data.id)):
				return false
	return true


func _watch_status_label() -> void:
	if _hud_overflow.is_empty():
		var hud: Label = _main._hud
		if hud.get_visible_line_count() < hud.get_line_count():
			_hud_overflow = hud.text
	if not _status_overflow.is_empty():
		return
	var lbl: Label = _main._status
	if lbl.get_visible_line_count() < lbl.get_line_count():
		_status_overflow = lbl.text


func _watch_force_bar() -> void:
	var bar: ForceBar = _main._force
	if bar == null:
		return
	if MatchState.phase == MatchState.Phase.BATTLE and bar.visible:
		_force_seen = true
		_force_min = mini(_force_min, bar.total())
		if bar.mine == 0 or bar.theirs == 0:
			_force_wipe_seen = true


func _check_inspector() -> void:
	if _inspector_checked:
		return
	_inspector_checked = true
	var inspector: UnitInspector = _main._inspector
	_check("the board has a unit inspector over it", inspector != null)
	if inspector == null:
		return
	_check("the inspector covers the board window",
		inspector.position == _main._board_view.view_area.position
		and inspector.size == _main._board_view.view_area.size,
		"inspector at %s sized %s, window %s, board at %s sized %s" % [
			inspector.position, inspector.size,
			_main._board_view.view_area, _main._board_view.position,
			_main._board_view.board_size()])
	_check("the inspector takes mouse input without stealing drags",
		inspector.mouse_filter == Control.MOUSE_FILTER_PASS)

	var mine: Array[UnitInstance] = _main.board.living_units_of(_main.PLAYER_TEAM)
	_check("there is something of yours to inspect", not mine.is_empty())
	if mine.is_empty():
		return
	var unit: UnitInstance = mine[0]
	# The inspector sits over the window; the board scrolls beneath it. A point
	# on the board is only the same point on the inspector when the two happen
	# to be aligned, so convert rather than assume.
	var at: Vector2 = _main._board_view.cell_to_pos(unit.cell) \
		+ _main._board_view.position - inspector.position
	_check("hovering one of your units finds it",
		inspector.unit_under(at) == unit)
	var tip: String = inspector._get_tooltip(at)
	_check("hovering it explains what it does",
		tip.contains(unit.data.display_name) and tip.contains(
			UnitCodex.ability_name(unit.data) if unit.data.ability != null
			else "No ability"),
		tip)
	_check("the tooltip says whose it is",
		tip.contains(GameSetup.team_name(unit.team)), tip)
	_check("hovering empty board says nothing",
		inspector._get_tooltip(Vector2(-500.0, -500.0)).is_empty())

	var panel := inspector._make_custom_tooltip(tip) as Control
	_check("the tooltip is a wrapped panel, not one long line",
		panel != null and panel.get_child_count() > 0
		and (panel.get_child(0) as Label).autowrap_mode != TextServer.AUTOWRAP_OFF)
	if panel != null:
		panel.free()

	var theirs: Array[UnitInstance] = _main.board.living_units_of(
		BoardModel.enemy_of(_main.PLAYER_TEAM))
	if not theirs.is_empty() and _main._board_view.fog:
		_check("fog keeps the enemy's card hidden during prep",
			inspector.unit_under(
				_main._board_view.cell_to_pos(theirs[0].cell)) == null)

	_main._on_unit_inspected(unit)
	_check("clicking a unit writes its card into the status line",
		_main._status.text.contains(unit.data.display_name), _main._status.text)


func _watch_round_end_hold() -> void:
	if _main._player.is_playing() or _hold_checked:
		return
	# Both holds look the same from here — neither is playing — so the ready
	# beat is simply the one that comes first.
	if not _start_hold_checked:
		_watch_battle_start_hold()
		return
	_hold_checked = true
	_check("the board holds after the last unit falls",
		MatchState.phase == MatchState.Phase.BATTLE,
		"phase already moved to %s" % MatchState.phase_name())
	_check("a result banner shows during the pause",
		_main._banner != null and _main._banner.visible,
		"banner reads '%s'" % ("" if _main._banner == null else _main._banner.text))

	var a: int = _main.board.living_units_of(BoardModel.TEAM_A).size()
	var b: int = _main.board.living_units_of(BoardModel.TEAM_B).size()
	# A wipe is no longer the only way a round can end. The clock decides one that
	# runs to 2:00 on body count, so both sides can still be standing — this used
	# to assert a wipe and failed about one run in five once the timer went in,
	# which is the test being out of date rather than the game being wrong.
	var by_clock: bool = _main._last_sim != null \
		and _main._last_sim.elapsed >= CombatSim.DEFAULT_TIMEOUT
	_check("either a side was wiped out or the clock decided it",
		a == 0 or b == 0 or by_clock,
		"A has %d, B has %d after %.1fs" % [
			a, b, 0.0 if _main._last_sim == null else _main._last_sim.elapsed])
	_check("the winner's units keep their end-of-battle places",
		_main.board.all_units().size() == a + b,
		"%d on the board, %d alive" % [_main.board.all_units().size(), a + b])

	var bar: ForceBar = _main._force
	_check("the force bar is still readable during the hold", bar.visible)
	_check("it agrees with the board about who is left",
		bar.mine == b and bar.theirs == a,
		"bar says %d v %d, board says %d v %d" % [bar.mine, bar.theirs, b, a])
	# Same reason: a round the clock decided leaves both sides on the bar, and
	# that is the correct picture of what happened.
	_check("a round that ended in a wipe leaves one side holding the whole bar",
		by_clock
		or is_equal_approx(bar.mine_share(), 1.0)
		or is_equal_approx(bar.mine_share(), 0.0)
		or bar.total() == 0,
		"share is %.2f" % bar.mine_share())


func _watch_battle_start_hold() -> void:
	if _start_hold_checked:
		return
	_start_hold_checked = true
	_check("the round starts with a beat of anticipation before anyone moves",
		_main.battle_start_hold >= 0.1 and MatchState.phase == MatchState.Phase.BATTLE)
	_check("the ready banner is up during that pause",
		_main._banner != null and _main._banner.visible,
		"banner reads '%s'" % ("" if _main._banner == null else _main._banner.text))
	_check("the shipped pause is long enough to register",
		_main.BATTLE_START_HOLD >= 0.75,
		"BATTLE_START_HOLD is %.2fs" % _main.BATTLE_START_HOLD)
	_check("nobody has taken a swing yet", not _main._player.is_playing())
	_check("the force bar is up before the first blow", _main._force.visible)
	_check("it opens with everyone on the field",
		_main._force.total() == _main.board.all_units().size(),
		"bar says %d, board holds %d" % [
			_main._force.total(), _main.board.all_units().size()])


func _do_prep() -> void:
	_hold_checked = false
	_start_hold_checked = false
	_check_inspector()
	_check_wheel_zoom()
	_check("the force bar is out of the way during prep",
		_main._force == null or not _main._force.visible)
	_check_rosters()
	_check_ghosts()
	_check_board_fits()
	_check_no_leftover_views()
	_check_playback_is_event_driven()
	_check("dealt exactly 6 units this turn",
		MatchState.UNITS_PER_DRAW == 6,
		"UNITS_PER_DRAW is %d" % MatchState.UNITS_PER_DRAW)
	_check("units arrive on the board without being placed",
		_main.board.count_of(BoardModel.TEAM_B) > 0,
		"the player's half is empty at the start of prep")
	var has_bench := false
	for prop in _main.get_property_list():
		if prop.name == "player_bench":
			has_bench = true
	_check("nothing is waiting off-board", not has_bench, "a bench still exists")
	_check_fog_up()
	_roster_before = _main.board.all_units().size()
	_main._on_fight_pressed()
	_check_fog_lifted()


var _wheel_checked := false


func _check_wheel_zoom() -> void:
	# Pushed through the real viewport as a real event, not by calling zoom_by().
	# Note the anchor-under-the-cursor behaviour is NOT covered: headless has no
	# real pointer, so get_global_mouse_position() does not follow the synthesised
	# event and every scroll here anchors on the window centre. What this proves
	# is the delivery path and the clamping, which is what actually broke.
	# The point of this test is the delivery path — whether a scroll actually
	# reaches BoardView._unhandled_input and is acted on — because the first
	# version of wheel zoom was wired up correctly and still did nothing, and no
	# test of the zoom maths would ever have caught it.
	if _wheel_checked:
		return
	_wheel_checked = true
	var view: BoardView = _main._board_view
	var before := view.zoom
	var scale_before := view.tile_size

	var over := view.view_area.get_center()
	_send_wheel(MOUSE_BUTTON_WHEEL_UP, over)
	_check("scrolling up over the board zooms in", view.zoom > before,
		"zoom stayed at %.2f" % view.zoom)
	_check("and the tiles actually got bigger", view.tile_size > scale_before,
		"tile size stayed at %.0f" % view.tile_size)

	var mid := view.zoom
	_send_wheel(MOUSE_BUTTON_WHEEL_DOWN, over)
	_check("scrolling down zooms back out", view.zoom < mid,
		"zoom stayed at %.2f" % view.zoom)

	# Off the board it must still be harmless rather than crash or run away.
	_send_wheel(MOUSE_BUTTON_WHEEL_UP, Vector2(-500.0, -500.0))
	_check("a scroll away from the board is still safe",
		view.zoom >= BoardView.MIN_ZOOM and view.zoom <= BoardView.MAX_ZOOM,
		"zoom went to %.2f" % view.zoom)

	# And it must clamp rather than run off in either direction.
	for i in 40:
		_send_wheel(MOUSE_BUTTON_WHEEL_UP, over)
	_check("zooming in stops at the limit",
		view.zoom <= BoardView.MAX_ZOOM + 0.001,
		"zoom reached %.2f" % view.zoom)
	for i in 60:
		_send_wheel(MOUSE_BUTTON_WHEEL_DOWN, over)
	_check("and zooming out stops at the other one",
		view.zoom >= BoardView.MIN_ZOOM - 0.001,
		"zoom reached %.2f" % view.zoom)
	_check("the tiles never shrink past readable",
		view.tile_size >= BoardView.FLOOR_TILE,
		"tiles are %.0f" % view.tile_size)

	view.reset_zoom()
	_check("reset puts it back to a plain fit",
		is_equal_approx(view.zoom, 1.0))


func _send_wheel(button: int, at: Vector2) -> void:
	var down := InputEventMouseButton.new()
	down.button_index = button
	down.pressed = true
	down.position = at
	down.global_position = at
	Input.warp_mouse(at)
	get_tree().root.push_input(down)
	var up := InputEventMouseButton.new()
	up.button_index = button
	up.pressed = false
	up.position = at
	up.global_position = at
	get_tree().root.push_input(up)


func _check_aura_zone_overlay() -> void:
	# The Wellspring's reach used to be emitted by the sim and handled by nobody,
	# so the one unit whose whole job is an area of effect showed no area at all.
	# The zone is persistent state on the board rather than a timed flash, so what
	# is worth asserting is that it goes in, survives, and comes out again.
	var view: BoardView = _main._board_view
	_check("the board starts with no aura zones", view._aura_zones.is_empty())
	view.add_aura_zone(4242, 2, BoardModel.TEAM_B)
	_check("a cast registers one", view._aura_zones.has(4242))
	_check("and it remembers how far it reaches",
		int(view._aura_zones[4242].radius) == 2,
		"radius %d" % int(view._aura_zones[4242].radius))
	# Idempotent: the Wellspring emits this on its opening instacast and again on
	# every later cast, and that is one zone, not four.
	view.add_aura_zone(4242, 2, BoardModel.TEAM_B)
	view.add_aura_zone(4242, 2, BoardModel.TEAM_B)
	_check("casting again does not stack a second one",
		view._aura_zones.size() == 1, "%d zones" % view._aura_zones.size())
	view.clear_aura_zone(4242)
	_check("and it goes when the caster dies", view._aura_zones.is_empty())
	view.add_aura_zone(4243, 1, BoardModel.TEAM_A)
	view.clear_aura_zones()
	_check("a new round starts clean", view._aura_zones.is_empty())


func _check_every_sound_loaded() -> void:
	# A renamed or missing .wav does not crash anything — Audio warns and carries
	# on silently, which is the right behaviour at runtime and a terrible one to
	# find out about by noticing a sound stopped happening. So the file list gets
	# asserted here instead. Autoloads exist in a scene test, which is why this
	# lives in the smoke suite and not in run_tests.
	_check("six melee swings loaded", Audio._melee.size() == 6,
		"%d loaded" % Audio._melee.size())
	_check("two ranged shots loaded", Audio._ranged.size() == 2,
		"%d loaded" % Audio._ranged.size())

	for pair in [
		["laser", Audio._laser], ["critical", Audio._crit],
		["merge", Audio._merge], ["promotion", Audio._promotion],
		["windfall", Audio._windfall], ["death", Audio._death],
		["confirm", Audio._confirm], ["round start", Audio._round_start],
		["select", Audio._select], ["pickup", Audio._pickup],
	]:
		_check("the %s sound loaded" % pair[0], pair[1] != null)
	_check("melee is mixed below everything else",
		Audio.MELEE_DB < Audio.SFX_DB,
		"melee %.0f dB against %.0f dB" % [Audio.MELEE_DB, Audio.SFX_DB])
	_check("and a crit is mixed above it", Audio.CRIT_DB > Audio.MELEE_DB)
	_check_voice_lines()
	_check_zoom_keeps_units_put()
	_check_every_ability_shows_its_icon()
	_music_checks_at_start = _main.music_checks


func _check_voice_lines() -> void:
	# The voices are placeholder material that is going to be deleted, so what is
	# asserted here is the MECHANISM, not the specific lines: that the pools load,
	# that they stay separate, and that an empty folder leaves a working game.
	_check("the death lines loaded (6 originals + 328 Deadlock pain_death)", Audio._death_voice.size() == 334,
		"%d loaded" % Audio._death_voice.size())
	_check("and the overkill lines loaded separately",
		Audio._overkill_voice.size() == 78,
		"%d loaded" % Audio._overkill_voice.size())

	# The pools must not share a stream. If an overkill line is also in the
	# ordinary pool then "exclusively on overkill" is not true, however the
	# picking works.
	var shared := 0
	for s in Audio._overkill_voice:
		if Audio._death_voice.has(s):
			shared += 1
	_check("no line is in both pools", shared == 0, "%d shared" % shared)

	# The day the folder is deleted. Every one of these calls runs on an ordinary
	# death, so an empty pool has to be silence rather than a crash — that is what
	# makes the removal a one-step job.
	var kept_death := Audio._death_voice
	var kept_overkill := Audio._overkill_voice
	Audio._death_voice = []
	Audio._overkill_voice = []
	Audio.play_death_voice(true)
	Audio.play_death_voice(false)
	_check("with the voice folder emptied, a death is still just a death", true)
	Audio._death_voice = kept_death
	Audio._overkill_voice = kept_overkill

	# The actual behaviour, not just the file lists: fire each kind a number of
	# times and look at what the voices were handed. Twenty draws from a pool of
	# three or six makes "it happened to pick the right one" not an explanation.
	_check("an overkill only ever plays an overkill line",
		_voices_drawn_from(true, Audio._overkill_voice, 20))
	_check("and an ordinary death never plays one",
		_voices_drawn_from(false, Audio._death_voice, 20))
	_check_a_death_actually_speaks()


func _check_a_death_actually_speaks() -> void:
	# The two checks above prove Audio picks the right pool. This one proves
	# anybody CALLS it: without this, deleting the line from BattlePlayer leaves
	# every check in this suite green and the game silent.
	var view := BoardView.new()
	add_child(view)
	var player := BattlePlayer.new()
	add_child(player)
	var empty: Array[Dictionary] = []
	player.play(view, empty, {})

	for v in Audio._voices + Audio._death_voices:
		v.stream = null
	player._kill({uid = 4242, cell = Vector2i(2, 2),
		overkill = true, killer_uid = 1})
	var heard_overkill := false
	for v in Audio._voices + Audio._death_voices:
		if v.stream != null and Audio._overkill_voice.has(v.stream):
			heard_overkill = true
	_check("a death played through the view speaks an overkill line",
		heard_overkill)

	for v in Audio._voices + Audio._death_voices:
		v.stream = null
	player._kill({uid = 4243, cell = Vector2i(3, 3),
		overkill = false, killer_uid = 1})
	var heard_ordinary := false
	for v in Audio._voices + Audio._death_voices:
		if v.stream != null and Audio._death_voice.has(v.stream):
			heard_ordinary = true
	_check("and an ordinary one speaks an ordinary line", heard_ordinary)

	player.queue_free()
	view.queue_free()
	_check("a voice sits above the death thump it lands on",
		Audio.VOICE_DB > Audio.DEATH_DB)
	_check("and an overkill sits above an ordinary line",
		Audio.OVERKILL_DB > Audio.VOICE_DB)


func _voices_drawn_from(overkill: bool, allowed: Array, draws: int) -> bool:
	# Reads the stream each pooled player was actually handed. That is as close to
	# "what did the player hear" as a headless test can get, and it is the only
	# way to catch a pool being picked from the wrong list.
	for i in draws:
		for v in Audio._voices + Audio._death_voices:
			v.stream = null
		Audio.play_death_voice(overkill)
		var found := false
		for v in Audio._voices + Audio._death_voices:
			if v.stream == null:
				continue
			if not allowed.has(v.stream):
				return false
			found = true
		if not found:
			return false
	return true


func _check_zoom_keeps_units_put() -> void:
	# The bug this is here for: zooming during a battle used to fling every unit
	# somewhere else. Two causes, both fixed, both checked here.
	BoardModel.reset_map()
	var model := BoardModel.new()
	var unit := UnitInstance.create(
		load("res://data/units/warden_t1.tres") as UnitData, BoardModel.TEAM_A)
	model.force_place(unit, Vector2i(2, 3))

	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	view.bind(model)
	var v := view.ensure_view(unit)
	_check("the unit has a view to move around", v != null)
	if v == null:
		return

	var player := BattlePlayer.new()
	add_child(player)
	var log: Array[Dictionary] = []
	log.append({kind = "spawn", t = 0.0, uid = unit.uid, cell = Vector2i(2, 3),
		hp = 100.0, max_hp = 100.0, has_ability = false})
	# A far-future event so the player does not run out of log and declare the
	# battle over on the first frame — this test needs it still playing.
	log.append({kind = "counts", t = 999.0, a = 1, b = 1})
	player.play(view, log, {unit.uid: unit})
	player._process(0.05)

	var small := view.tile_size
	var before := v.position
	_check("the board is driving the unit's position", before != Vector2.ZERO)
	# Board space: where the unit is in TILES. This is the number that must not
	# move when the board rescales.
	var board_before := before / small

	view.zoom_by(1.25)
	player._process(0.05)
	var after := v.position
	var board_after := after / view.tile_size
	_check("zooming actually changed the tile size",
		not is_equal_approx(view.tile_size, small),
		"%.1f then %.1f" % [small, view.tile_size])
	_check("but the unit is still on the same tile after zooming in",
		board_before.distance_to(board_after) < 0.01,
		"was %s tiles, now %s" % [board_before, board_after])
	_check("and its pixel position scaled with the board",
		after.distance_to(before * (view.tile_size / small)) < 1.0,
		"expected %s, got %s" % [before * (view.tile_size / small), after])

	# Zooming back out has to land where it started, or repeated wheel clicks
	# walk the army off the board a little at a time.
	view.zoom_by(1.0 / 1.25)
	player._process(0.05)
	_check("and zooming back out returns it to exactly where it was",
		v.position.distance_to(before) < 1.0,
		"started %s, ended %s" % [before, v.position])

	# The second cause: the board must not re-place units from the model's cells
	# during a battle, because those cells are already the END of the round.
	_check("playback owns the positions while a battle is running", view.playback)
	unit.cell = Vector2i(5, 9)
	view.sync_positions()
	_check("so a sync during playback leaves the unit where playback put it",
		v.position.distance_to(before) < 1.0,
		"was moved to %s" % v.position)

	player.stop()
	_check("and the board takes them back when the battle ends", not view.playback)
	view.sync_positions()
	_check("after which a sync does move it to the model's cell",
		v.position.distance_to(view.cell_to_pos(Vector2i(5, 9))) < 1.0,
		"%s against %s" % [v.position, view.cell_to_pos(Vector2i(5, 9))])

	player.queue_free()
	view.queue_free()


func _check_the_boss_rule_reaches_the_music() -> void:
	# Asked three times below. The wiring count is read BEFORE this runs, so these
	# calls cannot pad it.
	# The menu suite proves the RULE works and the toggle works. This proves the
	# round loop actually asks: without it, _refresh_music could be deleted from
	# _begin_prep and every check over there would stay green.
	if Audio.boss_track_count <= 0:
		_check("no boss tracks on disk to test the rule with", true)
		return
	var board: BoardModel = _main.board
	var had := board.all_units().size()

	_main._refresh_music()
	_check("with no tier 6 about, the match track is playing",
		Audio._music_now == _main._match_track,
		"playing %s, match track is %s" % [
			Audio._music_now, _main._match_track])

	# Drop a tier 6 on the board and ask again.
	var top: UnitData = load("res://data/units/warden_t6.tres")
	var boss := UnitInstance.create(top, BoardModel.TEAM_A)
	var spot := Vector2i(-1, -1)
	for y in BoardModel.NEUTRAL_ROW:
		for x in BoardModel.WIDTH:
			if board.is_empty(Vector2i(x, y)):
				spot = Vector2i(x, y)
				break
		if spot.x >= 0:
			break
	_check("there is somewhere to put a tier 6", spot.x >= 0)
	if spot.x < 0:
		return
	board.force_place(boss, spot)
	_main._refresh_music()
	_check("a tier 6 on the board switches the music to a boss track",
		Audio._music_now.begins_with("boss_"), Audio._music_now)
	var turned_to := Audio._music_now

	# It is a ONE-WAY door, and this used to assert the opposite.
	#
	# The old rule went back to the ordinary theme on every round without a tier 6 and
	# re-rolled a boss track on every round with one, so a match where the big unit died
	# and got merged back flipped between two kinds of music round after round, and a run
	# of boss rounds played a different boss theme each time. The moment is meant to be
	# "the fight changed", and a moment that happens five times is not a moment.
	board.remove(boss)
	_main._refresh_music()
	_check("and it does NOT go back when the tier 6 leaves",
		Audio._music_now == turned_to,
		"playing %s, turned over to %s" % [Audio._music_now, turned_to])

	# Nor does it pick a different boss track next time it is asked. Checked across
	# several rounds, because a re-roll can land on the same track by luck once.
	var stayed := true
	for i in 6:
		board.force_place(boss, spot)
		_main._refresh_music()
		board.remove(boss)
		_main._refresh_music()
		if Audio._music_now != turned_to:
			stayed = false
	_check("and it is the same boss track every round after", stayed,
		"drifted to %s" % Audio._music_now)

	# The door only reopens for a NEW match. Without this the boss theme would leak from
	# one match into the next one's opening prep phase.
	_main._boss_track = ""
	_main._refresh_music()
	_check("a fresh match starts on ordinary music again",
		Audio._music_now == _main._match_track, Audio._music_now)
	_check("the board is as it was", board.all_units().size() == had,
		"%d units, started with %d" % [board.all_units().size(), had])


func _check_the_charge_reaches_the_view() -> void:
	# The model suite proves the charge resolves. This proves the VIEW does something with
	# it — the charge events have to be handled, or the unit teleports with no streak and
	# no label and it reads as a bug.
	#
	# The log below is the shape the simulation emits now: a "charge" that announces the
	# lane, one "charge_step" per tile with its own duration, and a "charge_end" at the
	# impact. It used to be a single "charge" event carrying the whole run, and the view
	# invented a duration for it and pinned the event log until the slide finished —
	# because the simulation resolved everything in one instant and the damage would
	# otherwise have landed while the runner was still three tiles away. The travel time
	# lives in the simulation now, so the view has nothing to paper over.
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	BoardModel.reset_map()
	var model := BoardModel.new()
	var runner := UnitInstance.create(
		load("res://data/units/breaker_t3.tres") as UnitData, BoardModel.TEAM_A)
	model.force_place(runner, Vector2i(2, 1))
	view.bind(model)
	var v := view.ensure_view(runner)
	var player := BattlePlayer.new()
	add_child(player)
	var per_tile := 0.35
	var log: Array[Dictionary] = []
	log.append({kind = "spawn", t = 0.0, uid = runner.uid, cell = Vector2i(2, 1),
		hp = 100.0, max_hp = 100.0, has_ability = true})
	log.append({kind = "charge", t = 0.0, uid = runner.uid, from = Vector2i(2, 1),
		dir = Vector2i(0, 1), per_tile = per_tile,
		cells = [Vector2i(2, 2), Vector2i(2, 3), Vector2i(2, 4), Vector2i(2, 5)]})
	for i in 4:
		log.append({kind = "charge_step", t = per_tile * float(i),
			uid = runner.uid, from = Vector2i(2, 1 + i), to = Vector2i(2, 2 + i),
			duration = per_tile})
	log.append({kind = "charge_end", t = per_tile * 4.0, uid = runner.uid,
		cell = Vector2i(2, 5), hit = true, target_cell = Vector2i(2, 6),
		dir = Vector2i(0, 1)})
	log.append({kind = "stun", t = per_tile * 4.0, uid = runner.uid,
		cell = Vector2i(2, 6), seconds = 1.35})
	log.append({kind = "counts", t = 999.0, a = 1, b = 1})
	player.play(view, log, {runner.uid: runner})
	player._process(0.05)

	# Checked in BOARD space, not pixels: the drawn position also carries the impact
	# lunge, which is a few pixels of deliberate overshoot and would make an exact pixel
	# comparison fail for the right reason at the wrong time.
	var start_at: Vector2 = player._pos.get(runner.uid, Vector2.ZERO)
	_check("the charge is animated as a run, not a teleport",
		v != null and player._moves.has(runner.uid),
		"no move registered for the runner")
	_check("and the run is uneased, because a charge has no wind-up",
		bool((player._moves.get(runner.uid, {}) as Dictionary).get("linear", false)))
	_check("it has not arrived yet",
		not start_at.is_equal_approx(Vector2(2.5, 5.5)),
		"already at %s" % start_at)
	# The absence of the hold is the whole point and it is worth asserting rather than
	# assuming: a hold reappearing here would mean the travel time had been taken back
	# out of the simulation and the view had gone back to faking it.
	_check("and the log is NOT pinned, because the simulation did the waiting",
		is_zero_approx(player._hold), "%.3fs hold" % player._hold)

	# Let it finish. The unit has to end up exactly where the simulation put it — an
	# animation that lands anywhere else desyncs the view from the model for the rest of
	# the round.
	for i in 60:
		player._process(0.05)
	var landed: Vector2 = player._pos.get(runner.uid, Vector2.ZERO)
	_check("and it ends the run at the far end of the lane",
		landed.is_equal_approx(Vector2(2.5, 5.5)), "ended at %s tiles" % landed)
	_check("the lane and the stun both drew something",
		view._flashes.size() >= 2, "%d flashes" % view._flashes.size())

	player.stop()
	player.queue_free()
	view.queue_free()


func _check_the_assassin_cloaks_before_it_jumps() -> void:
	# The simulation resolves the vanish and the strike in one instant. Played back
	# honestly that means the Assassin is already behind its victim on the frame the
	# cloak is drawn, which reads as a bug — so the log is held for a beat on the
	# vanish. This proves the beat exists and that the blink is on the far side of
	# it, not merely that the stealth event is handled.
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	BoardModel.reset_map()
	var model := BoardModel.new()
	var killer := UnitInstance.create(
		load("res://data/units/assassin_t3.tres") as UnitData, BoardModel.TEAM_A)
	model.force_place(killer, Vector2i(2, 1))
	view.bind(model)
	view.ensure_view(killer)
	var player := BattlePlayer.new()
	add_child(player)
	var log: Array[Dictionary] = []
	log.append({kind = "spawn", t = 0.0, uid = killer.uid, cell = Vector2i(2, 1),
		hp = 100.0, max_hp = 100.0, has_ability = true})
	# The order the simulation emits them in, which is the point being tested.
	log.append({kind = "stealth", t = 0.0, uid = killer.uid, on = true,
		duration = 2.0, cell = Vector2i(2, 1)})
	log.append({kind = "blink", t = 0.0, uid = killer.uid, from = Vector2i(2, 1),
		to = Vector2i(2, 8)})
	log.append({kind = "counts", t = 999.0, a = 1, b = 1})
	player.play(view, log, {killer.uid: killer})
	player._process(0.05)

	var v := view.view_for(killer.uid)
	_check("the cloak goes on", v != null and v.hidden_unit)
	_check("and the log waits a beat before the jump",
		player._hold > 0.0, "%.3fs hold" % player._hold)
	var at: Vector2 = player._pos.get(killer.uid, Vector2.ZERO)
	_check("so it has not jumped yet",
		at.is_equal_approx(Vector2(2.5, 1.5)), "already at %s" % at)
	for i in 30:
		player._process(0.05)
	_check("and then it is behind its victim",
		(player._pos.get(killer.uid, Vector2.ZERO) as Vector2)
			.is_equal_approx(Vector2(2.5, 8.5)),
		"ended at %s" % player._pos.get(killer.uid, Vector2.ZERO))

	player.stop()
	player.queue_free()
	view.queue_free()


func _check_possession_reaches_the_view() -> void:
	# The model suite proves the possession resolves. This proves the view does
	# something with it, which for this unit is unusually load-bearing: the Usurper
	# comes OFF the board, and a view left behind would be a unit standing on a tile
	# the model says is empty for the rest of the round.
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	BoardModel.reset_map()
	var model := BoardModel.new()
	var thief := UnitInstance.create(
		load("res://data/units/usurper_t3.tres") as UnitData, BoardModel.TEAM_A)
	var host := UnitInstance.create(
		load("res://data/units/warden_t3.tres") as UnitData, BoardModel.TEAM_B)
	model.force_place(thief, Vector2i(2, 1))
	model.force_place(host, Vector2i(2, 8))
	view.bind(model)
	view.ensure_view(thief)
	view.ensure_view(host)
	var player := BattlePlayer.new()
	add_child(player)
	var log: Array[Dictionary] = []
	for u in [thief, host]:
		log.append({kind = "spawn", t = 0.0, uid = (u as UnitInstance).uid,
			cell = (u as UnitInstance).cell, hp = 100.0, max_hp = 100.0,
			has_ability = true})
	log.append({kind = "possess", t = 0.0, uid = thief.uid, cell = Vector2i(2, 1),
		host_uid = host.uid, host_cell = Vector2i(2, 8), team = BoardModel.TEAM_A,
		forced_tier = 0, host_name = "Warden III", hp = 880.0, max_hp = 880.0})
	log.append({kind = "counts", t = 999.0, a = 2, b = 0})
	player.play(view, log, {thief.uid: thief, host.uid: host})
	player._process(0.05)

	_check("the Usurper's view goes when it gets inside something",
		view.view_for(thief.uid) == null)
	_check("and it is not given the death animation on the way",
		not player._pos.has(thief.uid))
	_check("the host is still drawn, with the new bar",
		view.view_for(host.uid) != null)
	_check("something was said about it",
		not view._floaters.is_empty(), "%d floaters" % view._floaters.size())

	# And it comes back as a husk.
	var husk_log: Array[Dictionary] = []
	husk_log.append({kind = "husk", t = 0.0, uid = thief.uid,
		cell = Vector2i(2, 8), from_uid = host.uid, hp = 1.0, max_hp = 1.0})
	husk_log.append({kind = "counts", t = 999.0, a = 1, b = 0})
	model.remove(host)
	model.force_place(thief, Vector2i(2, 8))
	player.play(view, husk_log, {thief.uid: thief, host.uid: host})
	player._process(0.05)
	_check("a husk is drawn again when its puppet falls",
		view.view_for(thief.uid) != null)
	var hp: Dictionary = player._hp.get(thief.uid, {})
	_check("on one health of one",
		is_equal_approx(float(hp.get("cur", 0.0)), 1.0)
		and is_equal_approx(float(hp.get("max", 0.0)), 1.0), str(hp))

	player.stop()
	player.queue_free()
	view.queue_free()


func _check_banned_buffs_reach_the_picker() -> void:
	# The custom screen can ban a buff; the menu suite proves the switch writes it
	# down. This proves the ROUND LOOP reads it — a banned buff that still turns up in
	# the picker is a switch that does nothing, and nothing else in the game would
	# notice.
	print("\nBanned buffs")
	var pool := BuffPool.new()
	pool.load_all()
	if pool.buffs.size() < 4:
		_check("there are buffs to ban", false)
		return
	var was_custom := GameSetup.custom
	var was_banned := GameSetup.custom_banned.duplicate()
	GameSetup.custom = true
	GameSetup.custom_banned = {}

	# A HANDFUL banned, not almost all of them. Written the other way round first —
	# ban everything but one — and it failed about one run in three for a reason that
	# had nothing to do with the bans: BuffPool.offer() deliberately ignores the
	# exclusions when they empty the pool, so a starved offer hands back EVERY buff.
	# Which buffs are left also depends on what is fielded, so whether the pool
	# starved varied with the board. See CustomPanel.floor_allowed().
	var banned: Array[StringName] = []
	for i in mini(6, pool.buffs.size() - BuffPool.OPTIONS):
		banned.append(pool.buffs[i].id)
		GameSetup.set_banned(pool.buffs[i].id, true)
	_check("there are bans to test with", banned.size() >= 3,
		"%d banned of %d buffs" % [banned.size(), pool.buffs.size()])
	var excluded: Array = _main._taken_ids(_main.PLAYER_TEAM)
	var missing: PackedStringArray = []
	for id in banned:
		if not excluded.has(id):
			missing.append(String(id))
	_check("the round loop folds every ban into its exclusions",
		missing.is_empty(), "%s never reached the offer" % ", ".join(missing))
	# The real board's fielded units, so the pool is not starved by this test's own
	# arrangement and the fallback above never fires.
	var fielded: Dictionary = _main._fielded_ids(_main.PLAYER_TEAM)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var leaked: PackedStringArray = []
	for i in 60:
		for b in pool.offer(rng, BuffPool.OPTIONS, excluded, fielded,
				BuffData.Rarity.GOLD):
			if banned.has(b.id):
				leaked.append(String(b.id))
	_check("and a banned buff never comes up", leaked.is_empty(),
		"%s got through" % ", ".join(leaked))
	# The offer still fills, so the bans cost the player options rather than picks.
	var short := 0
	for i in 20:
		if pool.offer(rng, BuffPool.OPTIONS, excluded, fielded,
				BuffData.Rarity.GOLD).size() < BuffPool.OPTIONS:
			short += 1
	_check("while the picker still gets a full three to choose from", short == 0,
		"%d of 20 offers came up short" % short)

	GameSetup.custom_banned = was_banned
	GameSetup.custom = was_custom


func _check_unbound_board_survives() -> void:
	var bare := BoardView.new()
	add_child(bare)
	bare.flash_cells([Vector2i(2, 2)], Color.RED, 1.0)
	bare._hover = Vector2i(3, 3)
	bare.fog = true
	bare._drag_uid = -1
	bare.queue_redraw()
	_check("an unbound BoardView was created and queued for drawing",
		bare.board == null and bare.is_inside_tree())


func _check_fog_up() -> void:
	var view: BoardView = _main.get_node("BoardView")
	_check("fog is up during prep", view.fog)
	_check("no enemy unit is in the tree while fogged",
		_enemy_views(view) == 0, "found %d" % _enemy_views(view))
	_check("player's own units stay visible under fog",
		_own_views(view) == _main.board.count_of(BoardModel.TEAM_B),
		"%d views for %d units" % [_own_views(view), _main.board.count_of(BoardModel.TEAM_B)])


func _check_fog_lifted() -> void:
	var view: BoardView = _main.get_node("BoardView")
	_check("fog lifts when the battle starts", not view.fog)
	_check("enemy units appear on the reveal", _enemy_views(view) > 0)


func _enemy_views(view: BoardView) -> int:
	var n := 0
	for child in view.get_children():
		if child is UnitView and child.unit != null and child.unit.team != view.player_team:
			n += 1
	return n


func _own_views(view: BoardView) -> int:
	var n := 0
	for child in view.get_children():
		if child is UnitView and child.unit != null and child.unit.team == view.player_team:
			n += 1
	return n


func _check_no_leftover_views() -> void:
	var view: BoardView = _main.get_node("BoardView")
	var total := 0
	var ghostly := 0
	var faded := 0
	for child in view.get_children():
		if not (child is UnitView):
			continue
		total += 1
		if child.dying:
			ghostly += 1
		if child.dimmed:
			faded += 1
	var expected: int = _main.board.count_of(BoardModel.TEAM_B)
	_check("no corpses linger into prep", ghostly == 0, "%d still dying" % ghostly)
	_check("no dimmed leftovers in prep", faded == 0, "%d dimmed" % faded)
	_check("exactly one view per visible unit", total == expected,
		"%d views for %d units" % [total, expected])


func _check_playback_is_event_driven() -> void:
	var view: BoardView = _main.get_node("BoardView")
	var mismatched := 0
	var checked := 0
	for child in view.get_children():
		if not (child is UnitView) or child.unit == null or child.dying:
			continue
		checked += 1
		if child.hp_max <= 0.0:
			mismatched += 1
	_check("every live view carries its own health state",
		checked > 0 and mismatched == 0, "%d bad of %d" % [mismatched, checked])


func _all_at_full_health() -> bool:
	for u in _main.board.all_units():
		if not u.is_alive():
			return false
		if u.current_hp < u.stat(StatModifier.Stat.MAX_HP) - 0.01:
			return false
	return true


func _all_units_in_bounds() -> bool:
	for u in _main.board.all_units():
		if not _main.board.in_bounds(u.cell):
			return false
	return true


var _fit_checked := false
var _rosters_checked := false
var _ghosts_seen := false
var _ghost_rounds := 0


func _check_board_fits() -> void:
	if _fit_checked:
		return
	_fit_checked = true
	var view: BoardView = _main._board_view
	var area: Rect2 = _main.BOARD_AREA
	var span := view.board_size()
	_check("the board is laid out from the map, not a fixed tile count",
		is_equal_approx(span.x, BoardModel.WIDTH * view.tile_size)
		and is_equal_approx(span.y, BoardModel.HEIGHT * view.tile_size),
		"%s at tile %.0f for %dx%d" % [
			span, view.tile_size, BoardModel.WIDTH, BoardModel.HEIGHT])
	_check("whatever its shape, it fits the slot reserved for it",
		span.x <= area.size.x + 0.5 and span.y <= area.size.y + 0.5,
		"board %s against area %s" % [span, area.size])
	_check("and it is centred in that slot",
		area.encloses(Rect2(view.position, span)),
		"board at %s sized %s, area %s" % [view.position, span, area])
	_check("the tiles are big enough to see",
		view.tile_size >= 24.0, "%.0f px" % view.tile_size)


func _check_rosters() -> void:
	if _rosters_checked:
		return
	_rosters_checked = true
	var screen := Rect2(Vector2.ZERO, _main.get_viewport_rect().size)
	for team in [BoardModel.TEAM_A, BoardModel.TEAM_B]:
		var bar: RosterBar = _main._rosters[team]
		_check("%s has a roster strip" % GameSetup.short_name(team), bar != null)
		if bar == null:
			continue
		_check("it names the units that side draws from",
			not bar._entries.is_empty())
		var chips: int = bar._chips.size()
		_check("its chips are laid out, so they can be hovered", chips > 0)
		if chips > 0:
			var tip: String = bar._get_tooltip(bar._chips[0].get_center())
			_check("hovering a chip explains the unit",
				tip.contains(String(bar._entries[0].data.display_name)), tip)
		_check("the strip is on screen",
			screen.encloses(Rect2(bar.global_position, bar.size)),
			"at %s sized %s" % [bar.global_position, bar.size])

	var theirs: RosterBar = _main._rosters[BoardModel.TEAM_A]
	var mine: RosterBar = _main._rosters[BoardModel.TEAM_B]
	_check("theirs sits above the board and yours below it",
		theirs.position.y < _main._board_view.position.y
		and mine.position.y > _main._board_view.position.y,
		"theirs %.0f, mine %.0f" % [theirs.position.y, mine.position.y])

	var force: ForceBar = _main._force
	_check("the force bar stands beside the board, not above it", force.vertical
		and force.position.x >= _main._board_view.position.x
			+ _main._board_view.board_size().x,
		"bar at %s" % force.position)
	_check("and it is on screen",
		screen.encloses(Rect2(force.position, force.size)),
		"at %s sized %s" % [force.position, force.size])
	_check("nothing overlaps the roster strips",
		mine.position.y + mine.size.y <= _main._fight_btn.global_position.y,
		"strip ends at %.0f, buttons start at %.0f" % [
			mine.position.y + mine.size.y, _main._fight_btn.global_position.y])


func _check_ghosts() -> void:
	var seen: Array = _main._board_view.ghosts
	if _ghost_rounds == 0:
		_check("the first prep shows no ghosts — there is no last round yet",
			seen.is_empty(), "%d ghosts on round one" % seen.size())
	elif not _ghosts_seen and not seen.is_empty():
		_ghosts_seen = true
		var all_enemy := true
		for g in seen:
			if not _main.board.can_deploy(BoardModel.TEAM_A, g.cell):
				all_enemy = false
		_check("later preps show last round's enemy board through the fog",
			all_enemy, "a ghost sat outside the enemy half")
		_check("and the ghosts are data, not units in the tree",
			_main._board_view._views.size()
				== _main.board.living_units_of(BoardModel.TEAM_B).size(),
			"the enemy leaked real views")
	_ghost_rounds += 1


func _no_spent_unit_on_board() -> bool:
	for entry in _main._roster:
		var u: UnitInstance = entry.unit
		if u.consumed:
			return false
	for u in _main.board.all_units():
		if u.consumed:
			return false
	return true


func _none_in_neutral_row() -> bool:
	for u in _main.board.all_units():
		if _main.board.is_neutral(u.cell):
			return false
	return true


func _check(label: String, condition: bool, detail := "") -> void:
	if condition:
		print("  ok    %s" % label)
	else:
		_failed += 1
		print("  FAIL  %s %s" % [label, detail])


func _report() -> void:
	_done = true
	_check("the HUD never gets cut off", _hud_overflow.is_empty(),
		"clipped: '%s'" % _hud_overflow.replace("\n", " | "))
	_check("the status line never gets cut off", _status_overflow.is_empty(),
		"this message was clipped: '%s'" % _status_overflow)
	_check("a raised host that survives is added to the roster, not lost",
		_main._kept_recruits == _recruits_seen,
		"%d raised, %d accounted for" % [_main._kept_recruits, _recruits_seen])
	_check("the fog eventually shows last round's board", _ghosts_seen,
		"%d preps and never a ghost" % _ghost_rounds)
	_check("a spent Spire never comes back",
		_no_spent_unit_on_board(),
		"a consumed unit is still in the roster")
	_check("the force bar was on screen during the fighting", _force_seen)
	_check("its count fell as units died",
		_force_min < MatchState.UNITS_PER_DRAW * 2,
		"the lowest it ever read was %d" % _force_min)
	_check("it ended a round wholly one colour", _force_wipe_seen)
	_check("the force bar sits on screen above the board",
		_main._force != null
		and Rect2(Vector2.ZERO, _main.get_viewport_rect().size).encloses(
			Rect2(_main._force.position, _main._force.size)),
		"bar at %s sized %s" % [_main._force.position, _main._force.size])
	print("\nPlayed %d rounds. Score %s." % [_rounds_played, str(MatchState.wins)])
	if _failed > 0:
		print("%d FAILURES" % _failed)
	else:
		print("Scene smoke test passed.")
	get_tree().quit(1 if _failed > 0 else 0)


func _check_double_click_merges() -> void:
	# The gesture has to reach the board and actually merge. A signal nobody connected
	# looks identical from the outside to a signal nobody emits, and both look identical
	# to a game that simply does not have the feature.
	var board: BoardModel = _main.board
	_check("the board view offers a double-click",
		_main._board_view.has_signal("cell_double_clicked"))
	_check("and main is listening for it",
		_main._board_view.cell_double_clicked.is_connected(
			_main._on_cell_double_clicked))

	var was_phase := MatchState.phase
	MatchState.phase = MatchState.Phase.PREP
	var team: int = _main._active_team

	# Two of a kind, somewhere they can legally sit, and NOT next to each other — the
	# whole point of the gesture is that the drag would have been long.
	#
	# Room is MADE rather than looked for. This runs after a full match, so the player's
	# half is usually full and a version that scanned for empty cells reported "0 free"
	# and skipped itself — which is the worst way for a test to fail, because it passes.
	# Whatever is standing on the two tiles is lifted off and put back at the end.
	var kind: UnitData = load("res://data/units/warden_t1.tres")
	var spots: Array[Vector2i] = []
	for y in range(BoardModel.first_row(team), BoardModel.last_row(team)):
		for x in BoardModel.WIDTH:
			var c := Vector2i(x, y)
			if not BoardModel.is_blocked(c):
				spots.append(c)
	_check("there are two usable tiles on this half", spots.size() >= 2,
		"%d usable" % spots.size())
	if spots.size() < 2:
		MatchState.phase = was_phase
		return
	var evicted: Array[Dictionary] = []
	for c in [spots[0], spots[spots.size() - 1]]:
		var sitting := board.unit_at(c)
		if sitting != null:
			evicted.append({unit = sitting, cell = c})
			board.remove(sitting)
	var here: Vector2i = spots[0]
	var there: Vector2i = spots[spots.size() - 1]
	var a := UnitInstance.create(kind, team)
	var b := UnitInstance.create(kind, team)
	board.force_place(a, here)
	board.force_place(b, there)
	var before := board.all_units().size()

	# Which twin it picks is checked directly rather than inferred from where the board
	# ends up. The board after a full match has plenty of the player's units on it, so the
	# nearest twin to the clicked tile is often NOT the one this test placed — an earlier
	# version asserted the far tile had been emptied and failed for that reason, which
	# says nothing about the feature.
	# Typed explicitly: _main is reached through a Variant, so anything inferred from a
	# call on it has no static type and the whole file stops compiling.
	var chosen: UnitInstance = _main._merge_twin_for(board.unit_at(here))
	var nearest_gap := 1 << 30
	for other in board.units_of(team):
		if other == board.unit_at(here) or not board.can_merge(other, board.unit_at(here)):
			continue
		nearest_gap = mini(nearest_gap,
			BoardModel.tile_distance(other.cell, here))
	_check("it picks a twin at all", chosen != null)
	_check("and it picks the NEAREST one, so the result is predictable",
		chosen != null
		and BoardModel.tile_distance(chosen.cell, here) == nearest_gap,
		"gap %d, nearest is %d" % [
			0 if chosen == null else BoardModel.tile_distance(chosen.cell, here),
			nearest_gap])

	# Without the match's buffs for the gesture itself. A Windfall or a Promotion picked
	# earlier in the match rolls on this merge like any other — an extra unit, a
	# tier skipped — and the checks below are about the gesture, not the dice.
	var saved_buffs: Dictionary = board.team_buffs
	board.team_buffs = {}
	_main._on_cell_double_clicked(here)
	var landed := board.unit_at(here)
	# On the tile you POINTED AT. You said where you wanted the bigger unit; putting it
	# somewhere else and leaving a hole where you clicked is the opposite of the gesture.
	_check("double-clicking one of a pair merges them onto the clicked tile",
		landed != null and landed.data.tier == 2,
		"tier %d" % (0 if landed == null else landed.data.tier))
	_check("two units became one", board.all_units().size() == before - 1,
		"%d against %d" % [board.all_units().size(), before - 1])

	# A lone unit has nothing to merge with, and has to say so rather than do nothing.
	# A tier 6, because nothing merges past the top: a tier 1 could still find a
	# "twin" in a wild-merging unit, or in any unit at all after a Wild Merge pick.
	var lonely := UnitInstance.create(
		load("res://data/units/reaver_t6.tres"), team)
	var free_spot := Vector2i(-1, -1)
	for c in spots:
		if board.is_empty(c):
			free_spot = c
			break
	if free_spot.x >= 0:
		board.force_place(lonely, free_spot)
		var count := board.all_units().size()
		_main._on_cell_double_clicked(free_spot)
		_check("double-clicking a unit with no twin changes nothing",
			board.all_units().size() == count and board.unit_at(free_spot) == lonely)
		_check("and it says so instead of failing silently",
			_main._status.text.to_lower().contains("nothing to merge"),
			_main._status.text)
		board.remove(lonely)
	board.team_buffs = saved_buffs

	if board.unit_at(here) != null:
		board.remove(board.unit_at(here))
	# Everything that was standing here goes back, so the checks after this one see the
	# board they expect rather than one this test hollowed out.
	for row in evicted:
		board.force_place(row.unit, row.cell)
	MatchState.phase = was_phase


func _check_the_apex_and_the_puppet_are_marked() -> void:
	# Two marks that are pure drawing, so what is checked is the STATE behind them: the
	# flag the draw reads, and whether anything sets it. A halo nobody turns on and a halo
	# that is not drawn look the same from here, but the first is the one that keeps
	# happening in this codebase.
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	BoardModel.reset_map()
	var model := BoardModel.new()
	var apex := UnitInstance.create(
		load("res://data/units/warden_t6.tres") as UnitData, BoardModel.TEAM_A)
	var small := UnitInstance.create(
		load("res://data/units/warden_t3.tres") as UnitData, BoardModel.TEAM_B)
	model.force_place(apex, Vector2i(1, 1))
	model.force_place(small, Vector2i(3, 1))
	view.bind(model)
	var av := view.ensure_view(apex)
	var sv := view.ensure_view(small)
	_check("both units have views", av != null and sv != null)
	if av == null or sv == null:
		return

	# The halo turns. Motion is the whole point of it — a static glow stops being visible
	# after a minute of looking at the board — so a phase that never advances is the
	# failure worth catching.
	var before: float = av.apex_t
	for i in 12:
		av._process(0.05)
		sv._process(0.05)
	_check("a tier 6's halo animates", not is_equal_approx(av.apex_t, before),
		"%.3f against %.3f" % [av.apex_t, before])
	_check("and a tier 3 has no halo to animate", is_zero_approx(sv.apex_t),
		"%.3f" % sv.apex_t)
	_check("the apex tier is the top of the ladder, not a number picked at random",
		UnitView.APEX_TIER == 6, "%d" % UnitView.APEX_TIER)

	# The possession brackets, driven off the log like every other condition on a unit —
	# during playback the host's own is_possessed() is its state at the END of the round.
	var player := BattlePlayer.new()
	add_child(player)
	var log: Array[Dictionary] = []
	log.append({kind = "spawn", t = 0.0, uid = small.uid, cell = Vector2i(3, 1),
		hp = 100.0, max_hp = 100.0})
	log.append({kind = "possess", t = 0.0, uid = apex.uid, cell = Vector2i(1, 1),
		host_uid = small.uid, host_cell = Vector2i(3, 1),
		hp = 100.0, max_hp = 100.0, team = BoardModel.TEAM_A, forced_tier = 0})
	log.append({kind = "counts", t = 999.0, a = 1, b = 1})
	player.play(view, log, {apex.uid: apex, small.uid: small})
	player._process(0.05)
	_check("a possessed host is marked as one", sv.possessed)
	_check("and the mark animates so it does not read as a border",
		not is_zero_approx(sv.possessed_t) or _tick_possessed(sv))

	# Freed, and the mark has to go. A host handed back is its owner's again and must not
	# still be wearing the brackets.
	player._apply({kind = "possess_end", t = 0.0, uid = small.uid,
		cell = Vector2i(3, 1), hp = 100.0, max_hp = 100.0})
	_check("and a freed host loses the mark", not sv.possessed)

	# The other way it ends: the host dies and the husk pops out. A revived host must not
	# come back still marked.
	sv.possessed = true
	player._apply({kind = "husk", t = 0.0, uid = apex.uid, cell = Vector2i(2, 1),
		from_uid = small.uid, hp = 1.0, max_hp = 1.0})
	_check("and a husk popping out clears it too", not sv.possessed)

	player.stop()
	player.queue_free()
	view.queue_free()


func _tick_possessed(v: UnitView) -> bool:
	for i in 6:
		v._process(0.05)
	return not is_zero_approx(v.possessed_t)


func _check_merge_all_button() -> void:
	# The button has to exist, be wired, and actually empty the board of pairs. A handler
	# nobody connected and a button that merges one pair look the same from the outside as
	# a game that does not have the feature.
	_check("there is a Merge All button", _main._merge_all_btn != null)
	if _main._merge_all_btn == null:
		return
	_check("and it is wired up",
		_main._merge_all_btn.pressed.is_connected(_main._on_merge_all_pressed))

	var board: BoardModel = _main.board
	var was_phase := MatchState.phase
	MatchState.phase = MatchState.Phase.PREP
	var team: int = _main._active_team

	# Four of a kind, made room for the same way the double-click test does it. Four is
	# the number that matters: two merges make two tier 2s, and those two then pair — so
	# a single pass leaves work on the board and only a loop finishes the job.
	var spots: Array[Vector2i] = []
	for y in range(BoardModel.first_row(team), BoardModel.last_row(team)):
		for x in BoardModel.WIDTH:
			var c := Vector2i(x, y)
			if not BoardModel.is_blocked(c):
				spots.append(c)
	if spots.size() < 4:
		_check("there is room for four of a kind", false, "%d tiles" % spots.size())
		MatchState.phase = was_phase
		return
	var evicted: Array[Dictionary] = []
	var used: Array[Vector2i] = []
	for i in 4:
		var c: Vector2i = spots[i]
		var sitting := board.unit_at(c)
		if sitting != null:
			evicted.append({unit = sitting, cell = c})
			board.remove(sitting)
		used.append(c)
	var kind: UnitData = load("res://data/units/warden_t1.tres")
	for c in used:
		board.force_place(UnitInstance.create(kind, team), c)

	var before := board.units_of(team).size()
	_main._on_merge_all_pressed()
	var after := board.units_of(team).size()
	_check("pressing it merges more than one pair", before - after >= 3,
		"%d units became %d" % [before, after])
	# The real claim: nothing mergeable is LEFT. Pressing it twice must do nothing the
	# first press should have done.
	_check("and nothing mergeable is left behind",
		_main._next_merge_for(team).is_empty())
	var settled := board.units_of(team).size()
	_main._on_merge_all_pressed()
	_check("so pressing it again changes nothing",
		board.units_of(team).size() == settled,
		"%d against %d" % [board.units_of(team).size(), settled])
	_check("and it says so rather than doing nothing silently",
		_main._status.text.to_lower().contains("nothing left to merge"),
		_main._status.text)

	# Put the board back the way the rest of the suite expects it.
	for c in used:
		var left := board.unit_at(c)
		if left != null:
			board.remove(left)
	for row in evicted:
		board.force_place(row.unit, row.cell)
	MatchState.phase = was_phase


func _check_the_powderkeg_reaches_the_view() -> void:
	# A real simulation, played back for real: a Powderkeg killed in the middle of
	# a little crowd. The view has to put the warning footprint under it the moment
	# it lights, aim every runner's chevrons away from it, and swap the footprint for
	# a blast ring when it goes off.
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	BoardModel.reset_map()
	var model := BoardModel.new()
	var keg := UnitInstance.create(
		load("res://data/units/powderkeg_t1.tres") as UnitData, BoardModel.TEAM_B)
	var ally := UnitInstance.create(
		load("res://data/units/lancer_t1.tres") as UnitData, BoardModel.TEAM_B)
	var foe := UnitInstance.create(
		load("res://data/units/lancer_t1.tres") as UnitData, BoardModel.TEAM_A)
	var far := UnitInstance.create(
		load("res://data/units/spire_t1.tres") as UnitData, BoardModel.TEAM_A)
	model.force_place(keg, Vector2i(2, 7))
	model.force_place(ally, Vector2i(3, 8))
	model.force_place(foe, Vector2i(2, 5))
	model.force_place(far, Vector2i(2, 0))
	var sim := CombatSim.new()
	sim.crit_chance = 0.0
	sim.setup(model, 3)
	sim._damage(keg, 1000000.0, foe)
	for i in 40:
		sim.step()
	view.bind(model)
	var units := {}
	for u in [keg, ally, foe, far]:
		view.ensure_view(u)
		units[u.uid] = u
	var player := BattlePlayer.new()
	add_child(player)
	player.play(view, sim.events, units)
	var lit_t := -1.0
	var blast_t := -1.0
	for e in sim.events:
		if e.kind == "fuse_lit" and lit_t < 0.0:
			lit_t = float(e.t)
		elif e.kind == "fuse_blast" and blast_t < 0.0:
			blast_t = float(e.t)
	_check("the sim lit the keg and then blew it", lit_t >= 0.0 and blast_t > lit_t,
		"lit at %.1f, blast at %.1f" % [lit_t, blast_t])
	player._process(0.05)
	_check("a lit keg gets its warning footprint under it",
		view.has_fuse_mark(keg.uid))
	_check("and the units near it are marked as running",
		player.fleeing_count() == 2, "%d running" % player.fleeing_count())
	var fv := view.view_for(foe.uid)
	var kv := view.view_for(keg.uid)
	var away := Vector2.ZERO
	if fv != null and kv != null:
		away = (fv.position - kv.position).normalized()
	_check("with chevrons pointing away from the keg",
		fv != null and fv.flee_dir != Vector2.ZERO and fv.flee_dir.dot(away) > 0.9,
		"chevrons %s, away %s" % ["-" if fv == null else str(fv.flee_dir), away])
	# Halfway through the fuse the keg has walked; the chevrons must have followed.
	var mid := 0.0
	while mid < (blast_t - lit_t) * 0.6:
		player._process(0.05)
		mid += 0.05
	if fv != null and kv != null and is_instance_valid(fv) and is_instance_valid(kv):
		away = (fv.position - kv.position).normalized()
	_check("and re-aimed as the keg walks",
		fv != null and is_instance_valid(fv) and fv.flee_dir.dot(away) > 0.9)
	_check("the footprint is still there until it goes off",
		view.has_fuse_mark(keg.uid))
	var waited := 0.0
	while waited < 2.0 and view.has_fuse_mark(keg.uid):
		player._process(0.05)
		waited += 0.05
	_check("the footprint vanishes on the blast", not view.has_fuse_mark(keg.uid))
	_check("and a ring goes out from it", view.ring_count() >= 1,
		"%d rings" % view.ring_count())
	_check("and nobody is still running from a keg that is gone",
		player.fleeing_count() == 0 and (fv == null or not is_instance_valid(fv)
			or fv.flee_dir == Vector2.ZERO))
	player.stop()
	player.queue_free()
	view.queue_free()
	BoardModel.clear_changes()


func _check_the_banner_is_planted_on_the_view() -> void:
	# A Bannerman casting for real: its flag has to show up stuck in the ground of
	# the tile it stood on, and stay there after the Bannerman walks off.
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	BoardModel.reset_map()
	var model := BoardModel.new()
	var bm := UnitInstance.create(
		load("res://data/units/bannerman_t1.tres") as UnitData, BoardModel.TEAM_A)
	var foe := UnitInstance.create(
		load("res://data/units/warden_t1.tres") as UnitData, BoardModel.TEAM_B)
	model.force_place(bm, Vector2i(2, 9))
	model.force_place(foe, Vector2i(2, 2))
	var sim := CombatSim.new()
	sim.setup(model, 3)
	sim._resolve_banner(bm, bm.data.ability)
	for i in 10:
		sim.step()
	view.bind(model)
	var units := {}
	for u in [bm, foe]:
		view.ensure_view(u)
		units[u.uid] = u
	var player := BattlePlayer.new()
	add_child(player)
	player.play(view, sim.events, units)
	player._process(0.05)
	_check("a Bannerman's cast plants a flag on the board", view.flag_count() == 1,
		"%d flags" % view.flag_count())
	player.stop()
	player.queue_free()
	view.queue_free()
	BoardModel.clear_changes()


func _icons_after(caster: UnitInstance, foes: Array[UnitInstance],
		event: Dictionary) -> Array[Dictionary]:
	## Plays one event through a real BattlePlayer and returns every effect it put on
	## the icon layer. The effects themselves rather than pixels: a headless run draws
	## nothing, but what is queued is exactly what would be drawn.
	BoardModel.reset_map()
	var model := BoardModel.new()
	model.force_place(caster, caster.cell)
	for f in foes:
		model.force_place(f, f.cell)
	var view := BoardView.new()
	add_child(view)
	view.fit_to(Rect2(Vector2.ZERO, Vector2(900, 700)))
	view.bind(model)
	var units := {}
	var log: Array[Dictionary] = []
	var everyone: Array[UnitInstance] = [caster]
	everyone.append_array(foes)
	for u in everyone:
		view.ensure_view(u)
		units[u.uid] = u
		log.append({kind = "spawn", t = 0.0, uid = u.uid, cell = u.cell,
			hp = 100.0, max_hp = 100.0, has_ability = true})
	var e := event.duplicate()
	e["t"] = 0.01
	log.append(e)
	log.append({kind = "counts", t = 999.0, a = 1, b = 1})
	var player := BattlePlayer.new()
	add_child(player)
	player.play(view, log, units)
	player._process(0.05)
	var out: Array[Dictionary] = []
	for fx in view.effects()._fx:
		out.append(fx)
	player.stop()
	player.queue_free()
	view.queue_free()
	return out


static func _cast(caster: UnitInstance, ab: AbilityData, extra: Dictionary) -> Dictionary:
	## An "ability" event exactly as CombatSim._emit leaves it: the event type in
	## `kind`, and the ability's own kind under `ability_kind`.
	var e := {kind = "ability", ability = ab.id, ability_kind = ab.kind,
		uid = caster.uid, cell = caster.cell}
	e.merge(extra, true)
	return e


func _check_every_ability_shows_its_icon() -> void:
	## Every ability in the game puts its own icon on the board when it happens — the
	## shield over the Warden, the spear over the Lancer — so a player can see what just
	## happened and to whom, not only a label saying something did.
	var by_ability := {}
	var dir := DirAccess.open("res://data/units")
	for f in dir.get_files():
		if not f.ends_with("_t1.tres"):
			continue
		var d := load("res://data/units/" + f) as UnitData
		if d != null and d.ability != null and not by_ability.has(d.ability.id):
			by_ability[d.ability.id] = d
	_check("there are abilities on disk to check", by_ability.size() >= 20,
		"%d" % by_ability.size())
	var foe_data := load("res://data/units/warden_t1.tres") as UnitData
	var missing: Array[String] = []
	for id in by_ability:
		var d: UnitData = by_ability[id]
		var ab := d.ability
		var caster := UnitInstance.create(d, BoardModel.TEAM_A)
		caster.cell = Vector2i(2, 7)
		var foe := UnitInstance.create(foe_data, BoardModel.TEAM_B)
		foe.cell = Vector2i(2, 3)
		var event := {}
		# The passive ones never send an "ability" event; they show on their own.
		match ab.kind:
			AbilityData.Kind.REVIVE:
				event = {kind = "respawn_start", uid = caster.uid, cell = caster.cell,
					duration = 1.0}
			AbilityData.Kind.FRENZY:
				event = {kind = "frenzy", uid = caster.uid, cell = caster.cell, seconds = 2.0}
			AbilityData.Kind.FUSE:
				event = {kind = "fuse_lit", uid = caster.uid, cell = caster.cell, seconds = 1.5,
					offsets = [Vector2i.ZERO], fleeing = []}
			AbilityData.Kind.MEND:
				var patient := UnitInstance.create(foe_data, BoardModel.TEAM_A)
				patient.cell = Vector2i(2, 6)
				foe = patient
				event = {kind = "heal", uid = patient.uid, cell = patient.cell, amount = 5.0,
					hp = 50.0, mend = true, source_uid = caster.uid, from = caster.cell}
			AbilityData.Kind.CHARGE:
				event = {kind = "charge", uid = caster.uid, from = caster.cell,
					dir = Vector2i(0, -1), cells = [Vector2i(2, 6), Vector2i(2, 5)],
					per_tile = 0.1}
			_:
				event = _cast(caster, ab, {target_uid = foe.uid, target_cell = foe.cell,
					cells = [foe.cell], radius = 1})
		var want := AbilityFx.glyph_for(ab.id, ab.kind)
		var seen := false
		for fx in _icons_after(caster, [foe], event):
			if String(fx.type) == "glyph" and String(fx.shape) == want:
				seen = true
		if not seen:
			missing.append("%s (%s)" % [id, want])
	_check("every ability puts its own icon on the board when it happens",
		missing.is_empty(), ", ".join(missing))

	# The two that were asked for by name.
	var warden := load("res://data/units/warden_t1.tres") as UnitData
	var w := UnitInstance.create(warden, BoardModel.TEAM_A)
	w.cell = Vector2i(2, 7)
	var shield_icon := false
	var shield_ring := false
	for fx in _icons_after(w, [], _cast(w, warden.ability, {shield = 100.0})):
		if String(fx.type) == "glyph" and String(fx.shape) == "shield":
			shield_icon = true
		if String(fx.type) == "ring":
			shield_ring = true
	_check("the Warden's shield flashes up over it", shield_icon and shield_ring,
		"icon %s, ring %s" % [shield_icon, shield_ring])

	var lancer := load("res://data/units/lancer_t1.tres") as UnitData
	var l := UnitInstance.create(lancer, BoardModel.TEAM_A)
	l.cell = Vector2i(2, 7)
	var near := UnitInstance.create(foe_data, BoardModel.TEAM_B)
	near.cell = Vector2i(2, 6)
	var far := UnitInstance.create(foe_data, BoardModel.TEAM_B)
	far.cell = Vector2i(2, 5)
	var spear := {}
	var hits := 0
	var thrown := _icons_after(l, [near, far], _cast(l, lancer.ability, {
		target_uid = near.uid, target_cell = near.cell,
		cells = [near.cell, far.cell], amount = 10.0}))
	for fx in thrown:
		if String(fx.type) == "lance":
			spear = fx
		if String(fx.type) == "impact":
			hits += 1
	_check("the Lancer throws a spear", not spear.is_empty())
	if not spear.is_empty():
		# Straight up the column, and ending beyond the far enemy rather than on it: a
		# spear that stops at the second body has not gone THROUGH it.
		var from: Vector2 = spear.from
		var to: Vector2 = spear.to
		# The Lancer stands in the middle of column 2, so its x is two and a half tiles.
		var tile: float = from.x / 2.5
		var far_y: float = (float(far.cell.y) + 0.5) * tile
		_check("and it runs from the Lancer through both enemies and out the far side",
			absf(to.x - from.x) < 1.0 and to.y < far_y - tile * 0.3,
			"from %s to %s, far enemy at y %.0f" % [from, to, far_y])
	_check("with a hit marked on each of the two it went through", hits == 2,
		"%d hits" % hits)

	# The bug underneath all of it: the sim's ability events used to lose their
	# ability kind, so the view drew every one of them as a Haste.
	var sim := CombatSim.new()
	sim._emit("ability", {uid = 1, ability = &"impale", kind = AbilityData.Kind.PIERCE})
	var sent: Dictionary = sim.events[0]
	_check("an ability event still carries which kind of ability it was",
		sent.kind == "ability" and int(sent.get("ability_kind", -1)) == AbilityData.Kind.PIERCE,
		"%s" % sent)
