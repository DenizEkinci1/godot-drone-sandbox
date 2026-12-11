extends RefCounted
## Loads the shipped main scene with the player's saved settings kept out of
## the way, so tests run against defaults.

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


## Every SettingsStore under root, found by type rather than by path, so
## moving the store can't quietly hand a test the player's settings.
static func settings_stores(root: Node) -> Array[Node]:
	var found: Array[Node] = []
	var pending: Array[Node] = [root]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		if node is SettingsStoreScript:
			found.append(node)
		pending.append_array(node.get_children(true))
	return found
