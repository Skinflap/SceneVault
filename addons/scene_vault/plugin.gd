@tool
extends EditorPlugin
## Registers the SceneVault autoload when the plugin is enabled in the editor.

const AUTOLOAD_NAME := "SceneVault"

func _enter_tree() -> void:
	add_autoload_singleton(AUTOLOAD_NAME, "res://addons/scene_vault/scene_vault.gd")

func _exit_tree() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)
