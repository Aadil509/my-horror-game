extends Resource
## The levels of the game: the file LeveldotLevels reads to find the scene
## of a level a Level Exit leads to. The Leveldot Bridge writes it
## (Project Settings > Leveldot Bridge > Levels > List File, res://leveldot/generated/levels.tres)
## whenever an export of the game changes; it is not meant to be edited.
##
## One entry per exported level:
##   {"id":     the level's project id in the level editor (what an exit names),
##    "name":   its name there,
##    "dir":    the export folder,
##    "world":  <dir>/generated_world.tscn,
##    "scene":  the game's own scene that shows this level ("" when none does),
##    "scenes": every scene of the game that instances the generated world,
##    "chosen": true when the scene was chosen by hand on the Leveldot screen,
##    "starts": [{"id", "name", "default"}]  its Player Starts}
@export var levels: Array = []
