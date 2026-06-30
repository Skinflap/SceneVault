extends SceneTree
## Headless test for SceneVault. Run:
##   godot --headless --path . -s tests/test_scene_vault.gd
## Exits 0 on all-pass, 1 on any failure.
##
## Covers the logic projects break: the double-transition guard, the history
## back-stack (incl. the max-history cap), the fade-overlay configuration
## (full-rect cover + input blocked + starts transparent), and the threaded
## load-status mapping. The visual fade tween and the actual scene swap need a
## live frame loop / display and are intentionally exercised in-engine, not here.

var _failures := 0

func _check(cond: bool, label: String) -> void:
	if cond:
		print("  ok   ", label)
	else:
		_failures += 1
		print("  FAIL ", label)


func _make() -> Object:
	var SceneVault := load("res://addons/scene_vault/scene_vault.gd")
	return SceneVault.new()


func _initialize() -> void:
	var SceneVault := load("res://addons/scene_vault/scene_vault.gd")

	# --- 1. transition guard (the double-load race) ---
	var sv = _make()
	_check(not sv.is_transitioning(), "starts idle")
	_check(sv._begin("res://a.tscn") == true, "first begin accepted")
	_check(sv.is_transitioning(), "transitioning after begin")
	_check(sv._begin("res://b.tscn") == false, "re-entrant begin rejected")
	sv._end()
	_check(not sv.is_transitioning(), "idle after end")
	_check(sv._begin("res://c.tscn") == true, "begin accepted again after end")
	sv._end()
	_check(sv._begin("") == false, "empty path rejected")
	_check(not sv.is_transitioning(), "empty-path reject left state idle")

	# --- 2. history back-stack ---
	var sv2 = _make()
	_check(not sv2.can_go_back(), "no history at start")
	_check(sv2.current_scene_path() == "", "no current scene at start")
	sv2._record("res://menu.tscn")
	_check(sv2.current_scene_path() == "res://menu.tscn", "first record sets current")
	_check(not sv2.can_go_back(), "first record pushes nothing")
	sv2._record("res://level1.tscn")
	_check(sv2.current_scene_path() == "res://level1.tscn", "second record updates current")
	_check(sv2.can_go_back(), "can go back after second scene")
	sv2._record("res://level1.tscn")
	_check(sv2._history.size() == 1, "re-recording same scene pushes nothing")
	sv2._record("res://level2.tscn")
	_check(sv2._history.size() == 2, "distinct scene pushes onto stack")
	_check(sv2._history[0] == "res://menu.tscn", "stack bottom is oldest")
	_check(sv2._history[1] == "res://level1.tscn", "stack top is most recent prior")

	# --- 3. history cap ---
	var sv3 = _make()
	sv3.max_history = 3
	sv3._record("a")
	for n in ["b", "c", "d", "e"]:
		sv3._record(n)
	_check(sv3._history.size() == 3, "history capped at max_history")
	_check(sv3._history[0] == "b", "cap drops oldest entries first")
	_check(sv3.current_scene_path() == "e", "current still tracks latest under cap")
	sv3.clear_history()
	_check(not sv3.can_go_back(), "clear_history empties the stack")

	# --- 4. overlay configuration ---
	var overlay = SceneVault._build_overlay(Color(0.1, 0.2, 0.3, 1.0), 64)
	_check(overlay is CanvasLayer, "overlay is a CanvasLayer")
	_check(overlay.layer == 64, "overlay layer set")
	var rect = overlay.get_child(0)
	_check(rect is ColorRect, "overlay child is a ColorRect")
	_check(rect.color.is_equal_approx(Color(0.1, 0.2, 0.3, 1.0)), "fade color applied")
	_check(is_equal_approx(rect.modulate.a, 0.0), "overlay starts transparent")
	_check(rect.mouse_filter == Control.MOUSE_FILTER_STOP, "overlay blocks input")
	_check(is_equal_approx(rect.anchor_right, 1.0) and is_equal_approx(rect.anchor_bottom, 1.0),
		"overlay covers the full rect")
	overlay.free()

	# --- 5. threaded load-status mapping ---
	var loading = SceneVault._map_load(ResourceLoader.THREAD_LOAD_IN_PROGRESS, [0.5])
	_check(loading["state"] == sv.LOAD_LOADING, "in-progress maps to LOADING")
	_check(is_equal_approx(loading["ratio"], 0.5), "in-progress reports its ratio")
	var loading_noprog = SceneVault._map_load(ResourceLoader.THREAD_LOAD_IN_PROGRESS, [])
	_check(is_equal_approx(loading_noprog["ratio"], 0.0), "missing progress -> 0.0 ratio")
	var done = SceneVault._map_load(ResourceLoader.THREAD_LOAD_LOADED, [1.0])
	_check(done["state"] == sv.LOAD_DONE and is_equal_approx(done["ratio"], 1.0),
		"loaded maps to DONE at ratio 1.0")
	var failed = SceneVault._map_load(ResourceLoader.THREAD_LOAD_FAILED, [])
	_check(failed["state"] == sv.LOAD_FAILED, "failed maps to FAILED")
	var invalid = SceneVault._map_load(ResourceLoader.THREAD_LOAD_INVALID_RESOURCE, [])
	_check(invalid["state"] == sv.LOAD_FAILED, "invalid resource maps to FAILED")

	# --- 6. config defaults sane ---
	var sv4 = _make()
	_check(sv4.fade_duration > 0.0, "default fade_duration positive")
	_check(sv4.overlay_layer >= 1, "default overlay_layer in front")
	_check(sv4.max_history > 0, "default max_history positive")

	for inst in [sv, sv2, sv3, sv4]:
		inst.free()

	print("")
	if _failures == 0:
		print("ALL PASS")
		quit(0)
	else:
		print(_failures, " FAILURE(S)")
		quit(1)
