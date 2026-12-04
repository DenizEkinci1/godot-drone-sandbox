extends RefCounted
##
## The shipped scene, loaded the way a test must load it: with the player's own
## saved settings out of the way.
##
## The scene's SettingsStore reads user://settings.cfg when it enters the tree -
## the file the in-game settings menu writes. A test that adds the scene as
## shipped therefore runs against whatever the player last chose. That is not
## hypothetical: once the player picked a 640x360 feed, a check written for the
## default 320x180 one failed with no code changed (Faz 2, record 105). And a
## test that changed a value through the menu would write it into the player's
## file.
##
## So every SettingsStore in the scene is pointed at a file of the tests' own
## before the scene enters the tree, and that file is deleted first. Each load
## starts from the defaults, whatever an earlier test left behind, and the
## player's file is neither read nor written.
##
## Use it instead of load(...).instantiate() for any scene that is added to the
## tree. A scene that is only inspected, never added, does not run _ready and
## reads nothing.

# Preloaded rather than named by class_name: a plain `--script` run does not
# promise the global class names, as the other tests here note.
const SettingsStoreScript := preload("res://scripts/settings_store.gd")

const SETTINGS_PATH := "user://__test_settings.cfg"
const MAIN_SCENE := "res://scenes/main.tscn"


## Instantiates the scene at path, ready to be added to the tree.
static func instantiate(path: String = MAIN_SCENE) -> Node:
	if FileAccess.file_exists(SETTINGS_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SETTINGS_PATH))
	var scene := (load(path) as PackedScene).instantiate()
	for store in settings_stores(scene):
		store.settings_path = SETTINGS_PATH
	return scene


## Every SettingsStore under root, wherever it sits. Found by type rather than by
## path, so moving the store cannot quietly hand a test the player's settings.
static func settings_stores(root: Node) -> Array[Node]:
	var found: Array[Node] = []
	var pending: Array[Node] = [root]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		if node is SettingsStoreScript:
			found.append(node)
		pending.append_array(node.get_children(true))
	return found
