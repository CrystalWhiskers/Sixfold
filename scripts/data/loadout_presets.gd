class_name LoadoutPresets
extends RefCounted

## Ready-made loadouts, one click in the loadout editor. Each is five unit ids from
## the roster, built round one idea; an id the roster no longer has is skipped.
## Works on a catalogue (the roster's units) and a side's slots (indices into it),
## the way GameSetup keeps them.

const ALL := [
	{name = "Shield Wall", note = "Hold the line: two walls of armour, a banner, a healer behind and a bow at the back.",
		units = [&"warden", &"aegis", &"bannerman", &"hospitaller", &"archer"]},
	{name = "Glass Cannon", note = "Kill them before they kill you: the hardest hitters, and a Herald to make them harder.",
		units = [&"reaver", &"assassin", &"culverin", &"pyre", &"herald"]},
	{name = "Lifeblood", note = "Outlast everything: healers, drinkers and a Martyr who grows as it bleeds.",
		units = [&"hospitaller", &"seraph", &"leech", &"martyr", &"warden"]},
	{name = "Arcane Engine", note = "Spells all round: a Wellspring fills everyone's bar and the casters spend it.",
		units = [&"wellspring", &"vexer", &"pyre", &"stasis", &"siren"]},
	{name = "Siegeworks", note = "Build a fort: walls, a turret, a wall-breaker, a cannon and a tower that never forgets.",
		units = [&"mason", &"engineer", &"sapper", &"culverin", &"spire"]},
	{name = "Undying", note = "Death is a setback: they come back, raise the fallen, and grow fat on the losses.",
		units = [&"revenant", &"vigil", &"devourer", &"martyr", &"conjurer"]},
	{name = "Lockdown", note = "Nobody moves: hooks, freezes, slows and a ring of stars round anything that closes in.",
		units = [&"grappler", &"stasis", &"siren", &"vexer", &"starcaller"]},
	{name = "Skirmishers", note = "Fast feet and reach: blades up front, shooters behind, a Breaker to open the way.",
		units = [&"reaver", &"lancer", &"breaker", &"archer", &"starcaller"]},
]


static func indices(catalogue: Array[UnitData], index: int) -> Array[int]:
	## The catalogue indices of a preset's units, in order; missing ones left out.
	var out: Array[int] = []
	if index < 0 or index >= ALL.size():
		return out
	for id in ALL[index].units:
		for c in catalogue.size():
			if catalogue[c].id == id:
				out.append(c)
				break
	return out


static func fill(slots: Array[int], catalogue: Array[UnitData], index: int) -> bool:
	## Fills the slots from a preset. A preset short of units (the roster lost one)
	## keeps the old slot for whatever it cannot fill.
	var picks := indices(catalogue, index)
	if picks.is_empty():
		return false
	for i in mini(picks.size(), slots.size()):
		slots[i] = picks[i]
	return true


static func matching(slots: Array[int], catalogue: Array[UnitData]) -> int:
	## Which preset the slots are exactly, or -1.
	for p in ALL.size():
		if indices(catalogue, p) == slots:
			return p
	return -1
