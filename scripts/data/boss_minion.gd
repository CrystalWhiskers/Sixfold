class_name BossMinion
extends Resource

## One kind of thing a boss can summon, beyond her ordinary shades: the summons she
## calls during a Retreat. Every one is scaled by the phase's `minion_power`.
##
## `id` also picks the minion's icon on the board (UnitView._draw_minion), so a new
## kind wants a drawing there too — without one it falls back to letters.

@export var id: StringName = &""
@export var display_name: String = "Minion"
@export var max_hp: float = 300.0
@export var attack_damage: float = 25.0
@export var attack_speed: float = 1.0
@export var move_time: float = 0.8
@export_range(1, 7) var attack_range: int = 1
@export var ranged: bool = false
@export var can_move: bool = true
@export var can_attack: bool = true
## While it stands, it mends the boss by this share of her full health every second
## (0.003 = 0.3%) — never past the top of her current health bar.
@export var heal_boss: float = 0.0
## Hits everything of the army beside its circle as it arrives, this many of its own
## blows. 0 for none.
@export var burst_mult: float = 0.0
## Who it hunts. NEAREST: whatever of the army is closest (the default). TOP_TIER:
## the highest-tier unit on the field, wherever it is — a Headhunter. CROWD: the
## thickest knot of the army — a Berserker, whose swings land on everything round
## its target (`cleave_radius`). RANGED: the army's bows and casters, wherever they
## stand — a Stalker, called in at the edge of the arena behind them.
enum Targeting { NEAREST, TOP_TIER, CROWD, RANGED }
@export var targeting: Targeting = Targeting.NEAREST
@export var cleave_radius: int = 0
## A minor splash: every hit also lands `splash_share` of itself on the enemies within
## `splash_radius` tiles of what it hit.
@export var splash_radius: int = 0
@export var splash_share: float = 0.0
## Whether what it kills stays dead — no second wind, no raise. Only a few have it
## (the Headhunter); her ordinary summons kill the ordinary way.
@export var soul_taker: bool = false
@export var accent: Color = Color(0.85, 0.25, 0.30)
## --- Tricks of their own (the Hollow Bloom's garden summons each have one) ---
## Pops when cut down: this many of its own blows on every one of the army within a
## tile of where it fell. 0 for none.
@export var death_burst_mult: float = 0.0
## Its first blow on anything roots it to the spot (a stun) for this many seconds.
@export var first_strike_stun: float = 0.0
## Its hide is thorny: whoever strikes it in melee takes this share of the blow back.
@export var thorns_share: float = 0.0
## Its shots go through: they hit this many units in a line (1 = only the target).
@export var pierce_targets: int = 1
## Instead of healing her, it mends her other summons within `mend_radius` tiles by
## this share of their full health every second.
@export var mend_allies: float = 0.0
@export var mend_radius: int = 2
## Cut down, it grows back once, `regrow_seconds` later on the same spot, at this share
## of its strength. 0 for never.
@export var regrow_share: float = 0.0
@export var regrow_seconds: float = 3.0
## Arrives burrowed (unseen, untargetable) for up to this many seconds; it comes up
## when it strikes, and that first strike hits `ambush_mult` times as hard.
@export var burrow_seconds: float = 0.0
@export var ambush_mult: float = 1.0
## Its blows leave a patch of spores (the 3x3 round what it hit) for this many
## seconds, hurting the army standing in it by `spore_share` of its attack a second.
@export var spore_seconds: float = 0.0
@export var spore_share: float = 0.0
