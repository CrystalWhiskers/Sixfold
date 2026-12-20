extends SceneTree

## Builds only the Grappler, its Gaff Hook and its Undertow buff, and adds it to
## the roster — no other generated file is touched.
##
##   godot --headless --script res://tools/build_grappler.gd


func _initialize() -> void:
	print(DataBuilder.new().build_only([&"grappler", &"gaff_hook", &"undertow"]))
	quit()
