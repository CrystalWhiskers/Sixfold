extends SceneTree

## Builds only the Starcaller, its Orbiting Stars and its Gravity Well buff, adds it to
## the roster, and gives it its boss-defence upgrade levels — no other generated file
## is touched.
##
##   godot --headless --script res://tools/build_starcaller.gd


func _initialize() -> void:
	print(DataBuilder.new().build_only([&"starcaller", &"orbiting_stars", &"gravity_well"]))
	# Boss defence: each upgrade level makes the stars bigger and hit harder.
	var up := load("res://data/boss/upgrades.tres") as BossUpgrades
	up.levels[&"starcaller"] = [
		{"a.orbit_size": 0.42, "a.orbit_attack_multiple": 0.7, "a.orbit_speed": 2.6},
		{"a.orbit_size": 0.50, "a.orbit_attack_multiple": 0.8, "a.orbit_speed": 2.8},
		{"a.orbit_size": 0.58, "a.orbit_attack_multiple": 0.9, "a.orbit_speed": 3.0},
		{"a.orbit_size": 0.66, "a.orbit_attack_multiple": 1.0, "a.orbit_speed": 3.2},
		{"a.orbit_size": 0.85, "a.orbit_attack_multiple": 1.3, "a.orbit_speed": 3.6},
	]
	print("upgrades err=", ResourceSaver.save(up, "res://data/boss/upgrades.tres"))
	quit()
