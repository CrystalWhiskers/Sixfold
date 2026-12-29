class_name RogueMap
extends RefCounted

## The Roguelike's own battlefield: the Sundered Vale. Much bigger than any match
## board, with three ways through — the cliff road on the left (high ground, reached
## by stairs), the bridges over the river in the middle, and the forest on the right
## (brush you can hide in) — and walls that turn the open ground into switchbacks.
##
## The enemy holds the top half, you the bottom. Glyphs are MapData's, plus one of
## our own: "*" is BRUSH, open ground that hides whoever stands in it (RogueHooks).

const BRUSH := "*"

const ROWS: Array[String] = [
	"............",
	"..^^^...***.",
	"./^^^..****.",
	"..##.....**.",
	"......#.....",
	"**...###..^^",
	"***.......^^",
	"**...%%..../",
	"....#..#....",
	"..^.#..#.^..",
	"XX/.XXXX./XX",
	"XX/.XXXX./XX",
	"..^.#..#.^..",
	"....#..#....",
	"/....%%...**",
	"^^.......***",
	"^^..###...**",
	".....#......",
	".**.....##..",
	".****..^^^/.",
	".***...^^^..",
	"............",
]

static var _map: MapData = null


static func map() -> MapData:
	if _map == null:
		var m := MapData.new()
		m.id = &"sundered_vale"
		m.display_name = "The Sundered Vale"
		m.width = ROWS[0].length()
		m.height = ROWS.size()
		m.has_neutral = false
		m.asymmetric = true
		var rows := PackedStringArray()
		for r in ROWS:
			rows.append(r.replace(BRUSH, MapData.OPEN))
		m.rows = rows
		m.note = "Three roads through a river valley: cliffs, bridges and forest."
		_map = m
	return _map


static func apply() -> void:
	BoardModel.use_map(map())


static func brush_cells() -> Dictionary:
	var out := {}
	for y in ROWS.size():
		for x in ROWS[y].length():
			if ROWS[y][x] == BRUSH:
				out[Vector2i(x, y)] = true
	return out
