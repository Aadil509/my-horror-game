extends "../leveldot_entity.gd"
## Where the player appears: at the start of the level, or when a Level Exit of another level
## leads here. The player stands on its base and looks the way its arrow points.
## LeveldotLevels moves the node that is already in the group "player" to this place; the player is
## not added to that group for you, your game does that.
# LeveldotLevels.start_node(world) is the level's default start,
# LeveldotLevels.place_player(world) moves the player there now.
const LEVELDOT_CATEGORY := "Level"
const LEVELDOT_EDITOR_SIZE := Vector3(0.6, 1.8, 0.6)

## The player starts here when the level is opened on its own. With none marked, the first Player Start of the level is used.
@export var default_start := false
