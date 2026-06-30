extends Node
## SceneVault — a drop-in scene transition manager for Godot 4.
##
## The thing every game needs between levels and menus, and most projects ship
## three different broken versions of:
##   1. A fade so the swap isn't a hard cut, with input blocked while the screen
##      is covered (a stray click during the change shouldn't hit the old OR new
##      scene).
##   2. A guard so a second change_scene() call mid-transition can't fire — the
##      classic double-load race that leaves two scenes half-swapped or the fade
##      overlay stuck on screen.
##   3. Async loading with real progress, so a heavy scene shows a loading bar
##      instead of freezing the main thread.
##   4. A small history stack, so back() / reload_current() just work.
##
## Drop it in, autoload as "SceneVault", and call:
##   SceneVault.change_scene("res://levels/level_2.tscn")
##   await SceneVault.reload_current()
##   if SceneVault.can_go_back(): SceneVault.back()
##
## Tune fade_color / fade_duration / overlay_layer before the first transition.

signal transition_started(path: String)
## Emitted at the moment the screen is fully covered — the safe point to swap.
signal covered(path: String)
signal transition_finished(path: String)
## Emitted while a threaded load is in flight, ratio in 0.0..1.0.
signal load_progress(ratio: float)
signal transition_failed(path: String)

## Colour the screen fades to. Override before the first transition.
var fade_color: Color = Color.BLACK
## Seconds for each half of the fade (cover, then uncover).
var fade_duration: float = 0.3
## CanvasLayer.layer for the overlay — high so it sits above everything.
var overlay_layer: int = 128
## Cap on remembered scenes, so the history stack can't grow without bound.
var max_history: int = 32

# Load-state codes returned by _map_load(); mirror ResourceLoader's outcomes.
const LOAD_FAILED := 0
const LOAD_LOADING := 1
const LOAD_DONE := 2

var _transitioning: bool = false
var _overlay: CanvasLayer = null
var _rect: ColorRect = null
var _history: Array[String] = []
var _current: String = ""


func is_transitioning() -> bool:
	return _transitioning


func current_scene_path() -> String:
	return _current


# --- transitions ----------------------------------------------------------------

## Fade out, (threaded-)load `path`, swap to it, fade back in. Returns true on a
## completed swap, false if rejected (already transitioning / bad path) or the
## load failed. `instant` skips the fade for an immediate cut.
func change_scene(path: String, instant: bool = false) -> bool:
	if not _begin(path):
		return false
	transition_started.emit(path)
	_ensure_overlay()
	if not instant:
		await _fade(1.0)
	covered.emit(path)

	var packed := await _load_threaded(path)
	if packed == null:
		transition_failed.emit(path)
		if not instant:
			await _fade(0.0)
		_end()
		return false

	get_tree().change_scene_to_packed(packed)
	_record(path)
	if not instant:
		await _fade(0.0)
	_end()
	transition_finished.emit(path)
	return true


## Reload whatever scene SceneVault last loaded. No-op (false) if it loaded none.
func reload_current(instant: bool = false) -> bool:
	if _current == "":
		return false
	return await change_scene(_current, instant)


## Return to the previous scene on the history stack. The current scene is NOT
## pushed back on, so repeated back() walks the stack down.
func back(instant: bool = false) -> bool:
	if _history.is_empty():
		return false
	var prev: String = _history.pop_back()
	# Swap directly without re-recording, so history stays a true back-stack.
	if not _begin(prev):
		_history.append(prev)
		return false
	transition_started.emit(prev)
	_ensure_overlay()
	if not instant:
		await _fade(1.0)
	covered.emit(prev)
	var packed := await _load_threaded(prev)
	if packed == null:
		transition_failed.emit(prev)
		if not instant:
			await _fade(0.0)
		_end()
		return false
	get_tree().change_scene_to_packed(packed)
	_current = prev
	if not instant:
		await _fade(0.0)
	_end()
	transition_finished.emit(prev)
	return true


func can_go_back() -> bool:
	return not _history.is_empty()


func clear_history() -> void:
	_history.clear()


# --- transition guard (pure) ----------------------------------------------------
# Split out so the double-transition rejection — the bug this addon exists to
# prevent — is testable without a live tree.

func _begin(path: String) -> bool:
	if _transitioning or path == "":
		return false
	_transitioning = true
	return true


func _end() -> void:
	_transitioning = false


# --- history (pure) -------------------------------------------------------------

func _record(path: String) -> void:
	if _current != "" and _current != path:
		_history.append(_current)
		while _history.size() > max_history:
			_history.pop_front()
	_current = path


# --- overlay --------------------------------------------------------------------

func _ensure_overlay() -> void:
	if is_instance_valid(_overlay):
		return
	_overlay = _build_overlay(fade_color, overlay_layer)
	_rect = _overlay.get_child(0)
	# Add to the root, not to self — a CanvasLayer parented to a plain Node still
	# renders, but rooting it keeps it alive across change_scene_to_packed().
	get_tree().get_root().add_child(_overlay)


## Build the fade overlay node graph. Static + tree-free so the configuration
## (full-rect cover, input blocked, starts transparent) is unit-testable.
static func _build_overlay(color: Color, layer: int) -> CanvasLayer:
	var cl := CanvasLayer.new()
	cl.layer = layer
	var rect := ColorRect.new()
	rect.color = color
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	# Block input while the overlay is opaque so clicks never leak to a scene
	# that's fading out or hasn't fully faded in.
	rect.mouse_filter = Control.MOUSE_FILTER_STOP
	rect.modulate.a = 0.0
	cl.add_child(rect)
	return cl


func _fade(target_alpha: float) -> void:
	if not is_instance_valid(_rect):
		return
	if fade_duration <= 0.0:
		_rect.modulate.a = target_alpha
		return
	var tween := create_tween()
	tween.tween_property(_rect, "modulate:a", target_alpha, fade_duration)
	await tween.finished


# --- threaded load --------------------------------------------------------------

func _load_threaded(path: String) -> PackedScene:
	if not ResourceLoader.exists(path):
		return null
	var err := ResourceLoader.load_threaded_request(path)
	if err != OK:
		return null
	while true:
		var progress: Array = []
		var status := ResourceLoader.load_threaded_get_status(path, progress)
		var mapped := _map_load(status, progress)
		if mapped["state"] == LOAD_FAILED:
			return null
		if mapped["state"] == LOAD_DONE:
			load_progress.emit(1.0)
			break
		load_progress.emit(mapped["ratio"])
		await get_tree().process_frame
	var res := ResourceLoader.load_threaded_get(path)
	if res is PackedScene:
		return res
	return null


## Map a ResourceLoader threaded status + progress array to a {state, ratio}
## dict. Pure — the progress/heavy-load logic is testable without loading a file.
static func _map_load(status: int, progress: Array) -> Dictionary:
	var ratio := 0.0
	if not progress.is_empty():
		ratio = float(progress[0])
	match status:
		ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			return {"state": LOAD_FAILED, "ratio": 0.0}
		ResourceLoader.THREAD_LOAD_FAILED:
			return {"state": LOAD_FAILED, "ratio": 0.0}
		ResourceLoader.THREAD_LOAD_LOADED:
			return {"state": LOAD_DONE, "ratio": 1.0}
		_:
			return {"state": LOAD_LOADING, "ratio": ratio}
