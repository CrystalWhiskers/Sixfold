extends Node

## The boss defence screen, start to finish, headless: prep, the fight played back
## live against a simulation running ahead of it, and the result banner. The rules
## themselves are tested in run_tests.gd; this is about the screen.
##
##   godot --headless res://tools/boss_smoke_test.tscn

var _passed := 0
var _failed := 0
var _tree: SceneTree = null


func _check(label: String, condition: bool, detail := "") -> void:
	if condition:
		_passed += 1
		print("  ok    %s" % label)
	else:
		_failed += 1
		print("  FAIL  %s %s" % [label, detail])


func _ready() -> void:
	_tree = get_tree()
	print("\n=== Boss defence screen ===\n")
	if OS.has_environment("BOSS_CHOICE"):
		GameSetup.boss_choice = int(OS.get_environment("BOSS_CHOICE"))
	GameSetup.debug_seed = 4321
	var scn: Node = load("res://scenes/boss.tscn").instantiate()
	add_child(scn)
	await get_tree().process_frame
	var board: BoardModel = scn.board
	_check("the boss board is the open field, 17 x 26",
		BoardModel.WIDTH == 17 and BoardModel.HEIGHT == 26,
		"%dx%d" % [BoardModel.WIDTH, BoardModel.HEIGHT])
	_check("and the whole of it is on screen at once",
		scn._view.board_size().x <= scn.BOARD_AREA.size.x
		and scn._view.board_size().y <= scn.BOARD_AREA.size.y,
		"%s in %s" % [scn._view.board_size(), scn.BOARD_AREA.size])
	var ring: bool = scn.fight.is_ring()
	var structures := 0 if ring else 4
	_check("the crystals (four, or the ring's one Heart Crystal) and the boss are on the board, and nobody else yet",
		scn.fight.crystals.size() == 4
		and scn.fight.boss.cell == (BossFight.RING_BOSS_CELL if ring else BossFight.BOSS_CELL)
		and board.units_of(BoardModel.TEAM_B).size() == structures,
		"%d on the field" % board.units_of(BoardModel.TEAM_B).size())
	_check("the boss has a view, and so does the crystal (the ring has none on the field)",
		scn._view.view_for(scn.fight.boss.uid) != null
		and (ring or scn._view.view_for(scn.fight.crystals[3].uid) != null))
	_check("the HUD names the boss before the fight",
		scn._title.text.contains(scn.boss_data.display_name), scn._title.text)
	var b: Barracks = scn.barracks
	_check("the Barracks panel sits under the battlefield, with the opening draws in it",
		scn._panel != null and scn._panel.position.y >= scn.BOARD_AREA.end.y
		and b.unit_count(0) + b.unit_count(1) + b.unit_count(2) == scn.boss_data.start_draws)
	var supply_before := b.supply
	var price_before := b.recruit_price()
	scn._panel._on_recruit(1)
	_check("the Recruit button buys a unit into its section, and the next one costs more",
		b.unit_count(1) == 3 and is_equal_approx(b.supply, supply_before - price_before)
		and b.recruit_price() > price_before,
		"%d in Middle, Supply %.0f" % [b.unit_count(1), b.supply])
	# A drag in the panel, from one slot to an empty one, moves the unit.
	var from_rect: Rect2 = scn._panel.slot_rect(0, 0)
	var to_rect: Rect2 = scn._panel.slot_rect(0, b.slot_count() - 1)
	var moving: UnitData = b.at(0, 0)
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = from_rect.get_center()
	scn._panel._gui_input(press)
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = to_rect.get_center()
	scn._panel._gui_input(release)
	_check("the upgrade bar has a button for each of the five unit types",
		scn._panel._type_btns.size() == b.types.size() and b.types.size() == 5)
	b.supply += 1000.0
	scn._panel._on_upgrade(0)
	_check("and pressing one levels that unit type up",
		b.level_of(b.types[0].id) == 1 and scn._panel._type_btns[0].text.contains("Lv1"),
		scn._panel._type_btns[0].text)
	b.supply -= 1000.0 - b.upgrade_price(b.types[0].id) + b.upgrade_price(b.types[0].id)
	_check("dragging in the Barracks moves a unit to another slot",
		b.at(0, 0) == null and b.at(0, b.slot_count() - 1) == moving)

	var bloom_song: bool = scn.has_video()
	var music_here := ResourceLoader.exists("res://audio/boss/gebura_battle.mp3") and not bloom_song
	if bloom_song:
		_check("the Bloom plays her video behind the field, over see-through ground",
			scn._video.is_playing() and scn._view.ground_alpha < 1.0 and scn._dawn_sky == null)
		_check("and her song from the moment the mode opens", Audio.now_playing() == "boss_song",
			Audio.now_playing())
		_check("and it plays louder than the other music (it was quiet)",
			is_equal_approx(Audio._music.volume_db, Audio.MUSIC_DB + scn.boss_data.background_music_db)
			and scn.boss_data.background_music_db > 0.0, "%.1f dB" % Audio._music.volume_db)
		Audio._music.seek(30.0)
	# Without her themes (the web build), each phase still gets a theme of its own:
	# one of the game's boss tracks, a different one for each of the four.
	var stand: Array[String] = []
	for ph in 4:
		stand.append(scn.stand_in_track(ph))
	var distinct := {}
	for t in stand:
		distinct[t] = true
	_check("without her themes, the four phases get four different boss tracks",
		distinct.size() == mini(4, GameSetup.boss_tracks_on()) and not stand.has("")
		and ResourceLoader.exists("res://assets/music/%s.ogg" % stand[0]), str(stand))
	if music_here:
		_check("opening the mode starts Theme 1 at once, before Fight",
			Audio.now_playing() == "boss_phase_0" and scn._track == "Theme 1",
			"playing %s" % Audio.now_playing())
		Audio._music.seek(30.0)
	scn._on_fight()
	if bloom_song:
		_check("Fight starts her song and video again from the top, in step with the fight",
			Audio.now_playing() == "boss_song" and Audio._music.get_playback_position() < 5.0
			and scn._video.is_playing(), "at %.1fs" % Audio._music.get_playback_position())
	if music_here:
		_check("and Fight carries it on without starting it again",
			Audio.now_playing() == "boss_phase_0"
			and Audio._music.get_playback_position() >= 29.0,
			"at %.1fs" % Audio._music.get_playback_position())
	_check("Fight starts the live fight", scn.phase == "fight" and scn._player.live)
	if not bloom_song:
		_check("the Arbiter has no dawn sky or video; they are the Bloom's",
			scn._dawn_sky == null and not scn.has_video())
	scn._ask_quit()
	await get_tree().process_frame
	_check("Menu mid-fight asks before quitting, and stays put",
		scn.quit_dialog != null and scn.quit_dialog.visible and scn.phase == "fight"
		and scn.is_inside_tree())
	scn.quit_dialog.hide()
	_check("the army's deaths speak, her summons' do not", scn._player.voice_team == BoardModel.TEAM_B)
	_check("and the first wave is on the field at once, near its crystals",
		board.units_of(BoardModel.TEAM_B).size() == structures + b.unit_count(0) + b.unit_count(1)
			+ b.unit_count(2),
		"%d on the field" % board.units_of(BoardModel.TEAM_B).size())
	# Drag a Barracks unit onto the field mid-fight: it drops, then goes on cooldown.
	var slot_d := Vector2i(-1, -1)
	for s3 in Barracks.SECTIONS:
		for i3 in scn.barracks.slot_count():
			if slot_d.x < 0 and scn.barracks.at(s3, i3) != null:
				slot_d = Vector2i(s3, i3)
	var gp: Vector2 = scn._view.to_global(scn._view.cell_to_pos(Vector2i(8, 14)))
	var first_drop: bool = scn.drop_onto_field(slot_d.x, slot_d.y, gp)
	var again: bool = scn.drop_onto_field(slot_d.x, slot_d.y, gp)
	_check("a unit dragged onto the field drops, then waits out its cooldown",
		first_drop and not again and scn.barracks.drop_left(slot_d.x, slot_d.y) > 0.0, scn._status.text)
	var supply_at_fight := b.supply
	var hp_start: float = scn._hp_bar.value
	var saw_wave := false
	var saw_mark := false
	var frames := 0
	scn._player.speed = 4.0
	while scn.phase != "over" and frames < 20000:
		scn._process(0.05)
		scn._player._process(0.05)
		frames += 1
		if scn._waves > 0:
			saw_wave = true
		if not scn._next_move.is_empty():
			saw_mark = true
		if frames == 400:
			if bloom_song:
				_check("the HUD counts all five loops of the Heart Crystal (off the field, still counted)",
					scn._crystal_text().contains("5 of 5"), scn._crystal_text())
			_check("the simulation stays only a moment ahead of the screen",
				scn.sim.elapsed <= scn._player.clock() + scn.LEAD + 0.25 and not scn.sim.is_finished(),
				"sim %.1f, screen %.1f" % [scn.sim.elapsed, scn._player.clock()])
	_check("the fight finishes on screen", scn.phase == "over", "%d frames" % frames)
	_check("Supply kept coming in during the fight", b.supply > supply_at_fight + 50.0,
		"%.0f -> %.0f" % [supply_at_fight, b.supply])
	_check("the army did damage (to her or her summons)", scn.stats.dealt > 0.0
		or scn.result == BoardModel.TEAM_B, "%.0f / %.0f at %.0fs, %d dealt" % [scn.fight.boss.current_hp,
		scn.fight.boss.stat(StatModifier.Stat.MAX_HP), scn.sim.elapsed, scn.stats.dealt])
	_check("a reinforcement wave reached the HUD", saw_wave)
	_check("a move was named as it was marked", saw_mark)
	_check("and the banner says how it ended", scn._banner.visible
		and (scn._banner.text == "VICTORY" or scn._banner.text == "DEFEAT"), scn._banner.text)
	# The counters and the results screen.
	var st: BossStats = scn.stats
	_check("the HUD counts damage dealt and units lost",
		scn._counter.text.begins_with("Dealt") and scn._counter.text.contains("Lost")
		and st.dealt > 0.0 and st.to_boss > 0.0, scn._counter.text)
	_check("and its totals add up: boss plus summons is everything dealt",
		absf(st.to_boss + st.to_summons - st.dealt) < 0.5,
		"%.0f + %.0f vs %.0f" % [st.to_boss, st.to_summons, st.dealt])
	_check("units sent outnumber units lost", st.deployed >= st.lost and st.deployed > 0,
		"%d sent, %d lost" % [st.deployed, st.lost])
	_check("her stats are always on show under the field",
		scn._boss_stats.text.begins_with("Boss  ATK") and scn._boss_stats.text.contains("Hit cap"),
		scn._boss_stats.text)
	var area_before: Vector2 = scn._view.board_size()
	scn.toggle_barracks()
	_check("the Barracks folds away and the field grows into its space",
		not scn._panel.visible and scn._view.board_size().y > area_before.y,
		"%s -> %s" % [area_before, scn._view.board_size()])
	scn.toggle_barracks()
	_check("and comes back", scn._panel.visible)
	var bk: Barracks = scn.barracks
	for s2 in Barracks.SECTIONS:
		for i2 in bk.slot_count():
			bk.sections[s2][i2] = null
	bk.sections[0][0] = bk.types[0]
	bk.sections[0][1] = bk.types[0]
	bk.sections[0][2] = bk.types[0]
	bk.sections[0][3] = bk.types[0]
	scn._panel._on_merge_all(0)
	_check("Merge pairs merges every pair in a section at once",
		bk.unit_count(0) == 1 or bk.unit_count(0) == 2, "%d left" % bk.unit_count(0))
	_check("a results screen comes up at the end",
		scn._results != null and scn._results.visible)
	var rows: Array = scn.result_rows(scn.result == BoardModel.TEAM_B, "1:00")
	var keys := rows.map(func(r): return r[0])
	_check("with the fight's numbers on it",
		keys.has("Damage dealt") and keys.has("Units lost") and keys.has("Summons killed")
		and keys.has("Phase reached") and keys.has("Top damage #1"), "%s" % [keys])
	print("  (dealt %s, %d sent, %d lost, %d summons killed)" % [BossStats.short(st.dealt),
		st.deployed, st.lost, st.summons_killed])
	var down := 0
	for i in 3:
		if not scn.fight.crystals[i].is_alive():
			down += 1
	print("\n  (fight lasted %.0fs, %s, %d lane crystals down, %d waves)" % [
		scn.sim.duration(), scn._banner.text, down, scn._waves])
	# The phase music loops its own stretch. Only checkable here, where the Audio
	# autoload is live (the main suite runs before autoloads are ready).
	if ResourceLoader.exists("res://audio/boss/gebura_battle.mp3"):
		Audio.play_segment("smoke_phase_4", "res://audio/boss/gebura_battle.mp3", 183.2727, 0.0)
		_check("a stretch to the end of the file loops in the stream itself, on the exact sample",
			Audio._music.stream.get("loop") == true
			and is_equal_approx(float(Audio._music.stream.get("loop_offset")), 183.2727))
		Audio._restart_music()
		_check("a stretch that ran out starts again from its own start",
			absf(Audio._music.get_playback_position() - 183.2727) < 1.0,
			"at %.1fs" % Audio._music.get_playback_position())
		Audio.play_segment("smoke_phase_2", "res://audio/boss/gebura_battle.mp3", 91.6364, 183.2727)
		var mid: AudioStream = Audio._music.stream
		var mid_len := mid.get_length() if mid != null else 0.0
		var mid_loop := (mid_len - float(mid.get("loop_offset"))) if mid != null else 0.0
		_check("and a phase change switches to the next stretch",
			Audio.now_playing() == "smoke_phase_2"
			and absf(Audio._music.get_playback_position() - 91.6364) < 1.0)
		_check("a stretch that ends mid-file is cut there and looped by the engine, not by a per-frame check",
			mid is AudioStreamMP3 and mid.get("loop") == true and Audio._segment_to <= 0.0
			and mid_len >= 183.2727 and mid_len < 183.2727 + 0.03,
			"ends %.4fs" % mid_len)
		_check("and its loop is exactly the stretch's length (168 beats), so it keeps the beat",
			absf(mid_loop - (183.2727 - 91.6364)) < 0.0005, "%.4fs" % mid_loop)
		Audio.stop_music()
	# Boss music is for this mode only. Leaving puts the menu back on its own music,
	# and the ordinary battle and boss rotations never include the boss stretches.
	if music_here:
		Audio.play_segment("boss_phase_0", "res://audio/boss/gebura_battle.mp3", 0.0, 91.6364)
	var menu: Node = load("res://scenes/menu.tscn").instantiate()
	add_child(menu)
	_check("back at the menu, the menu music is playing, not the boss's",
		Audio.now_playing() == "menu_theme" and Audio._segment_from < 0.0,
		"playing %s" % Audio.now_playing())
	menu.queue_free()
	var leaked := false
	for i in range(1, Audio.battle_track_count + 1):
		leaked = leaked or Audio.battle_track(i).begins_with("boss_phase")
	for i in range(1, Audio.boss_track_count + 1):
		leaked = leaked or Audio.boss_track(i).begins_with("boss_phase")
	for f in DirAccess.get_files_at(Audio.MUSIC_DIR):
		leaked = leaked or f.contains("gebura") or f.contains("red_mist")
	_check("and the boss stretches are in neither the battle nor the boss rotation",
		not leaked)
	# Not scn._on_menu(): that changes the scene, and this test IS the scene.
	BoardModel.reset_map()
	BoardModel.reset_map()
	print("\n%d passed, %d failed" % [_passed, _failed])
	print("Boss smoke test passed." if _failed == 0 else "%d FAILURES" % _failed)
	_tree.quit(1 if _failed > 0 else 0)
