class_name BossPetal
extends Resource

## One of a boss's passive powers that grows in as the fight goes on (the Hollow
## Bloom's six petals). When it blooms she gains its power for good — unless the
## army destroys the bud it brings onto the field, which withers the petal: the power
## is gone and she staggers.

enum Kind {
	EMBER,   ## her ordinary moves leave burning ground behind them
	THORN,   ## melee blows on her hurt the striker back, `power` of the hit
	MIRROR,  ## ranged blows on her come back at the shooter, `power` of the hit
	ROOT,    ## she regenerates `power` of her full health a second while she stands still
	POLLEN,  ## a cluster of fodder every `period` seconds
	GALE,    ## `power` more attack speed
	# --- The Hollow Bloom's petals.
	NOVA,      ## every `period` seconds, `power` piercing shots fly out all round her
	MULTISHOT, ## every projectile of hers comes in twos
	MEND,      ## she heals `power` of her full health a second, always
	SPLASH,    ## her basic shots burst on landing: `power` of the blow to all round the target
	SNIPER,    ## every `period` seconds a long shot at one of the army far from her, `power` of her attack
	AURA,      ## every second, `power` of her attack to all within 2 tiles, and they are slowed
}

@export var id: StringName = &""
@export var display_name: String = "Petal"
@export var kind: Kind = Kind.GALE
## What the HUD says it does.
@export var note: String = ""
@export var color: Color = Color(0.8, 0.5, 0.9)
## Strength of the power — see Kind.
@export var power: float = 0.2
## For timed powers (POLLEN): seconds between them.
@export var period: float = 12.0
## It blooms once her health falls to this share of the whole, or — when her music
## has timings — at `bloom_time` seconds into the fight, whichever comes first.
@export var bloom_at_hp: float = 1.0
@export var bloom_time: float = -1.0
## The bud: what the army has to destroy to wither this petal.
@export var bud: BossMinion = null
