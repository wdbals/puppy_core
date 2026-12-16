extends Node

enum Placement { LEFT, RIGHT, FLOATING }

const OptionsPanel = preload("res://puppy_core/components/debug/debug_options_panel.gd")
const DRAG_THRESHOLD := 4.0
const FPS_REFRESH_INTERVAL := 0.25

@onready var world_draw: Node2D = $WorldDraw
@onready var _ui_layer: CanvasLayer = $UILayer
@onready var _left_dock: VBoxContainer = $UILayer/Surface/LeftDock/PanelList
@onready var _right_dock: VBoxContainer = $UILayer/Surface/RightDock/PanelList
@onready var _floating: Control = $UILayer/Surface/Floating
@onready var _panel_menu: PopupMenu = $UILayer/PanelMenu

var info_label: Label
var _fps_label: Label
var _fps_elapsed := 0.0
var _panels: Array[OptionsPanel] = []
var _drag_panel: OptionsPanel
var _drag_start: Vector2
var _drag_offset: Vector2
var _is_dragging := false
var _monitors: Dictionary = {}
var _draw_requests: Array = []
var _draw_frame: Array = []
var _is_debug_visible := false
var _previous_mouse_mode := Input.MOUSE_MODE_CAPTURED


func _ready() -> void:
	if not OS.is_debug_build():
		queue_free()
		return

	process_mode = Node.PROCESS_MODE_ALWAYS
	world_draw.draw.connect(_on_world_draw)
	_panel_menu.id_pressed.connect(_on_panel_menu_pressed)
	_floating.resized.connect(_clamp_floating_panels)
	get_window().focus_exited.connect(_stop_drag)

	var performance_panel := add_options_panel("Rendimiento", Placement.LEFT)
	_fps_label = Label.new()
	performance_panel.add_content(_fps_label)


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("toggle_debug"):
		_set_debug_visible(not _is_debug_visible)
		get_viewport().set_input_as_handled()
		return

	if not _is_debug_visible:
		return

	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			_stop_drag()
			_open_panel_menu(event.position)
			get_viewport().set_input_as_handled()
		elif event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
			_stop_drag()
	elif event is InputEventMouseMotion and is_instance_valid(_drag_panel):
		_drag_to(event.position)
		get_viewport().set_input_as_handled()


func _set_debug_visible(enabled: bool) -> void:
	_is_debug_visible = enabled
	_ui_layer.visible = enabled
	world_draw.visible = enabled
	if enabled:
		_previous_mouse_mode = Input.mouse_mode
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_update_fps()
		_update_display()
	else:
		_panel_menu.hide()
		_stop_drag()
		_draw_requests.clear()
		_draw_frame.clear()
		Input.mouse_mode = _previous_mouse_mode


func _exit_tree() -> void:
	if _is_debug_visible:
		Input.mouse_mode = _previous_mouse_mode


func add_options_panel(title: String, placement: Placement = Placement.RIGHT) -> OptionsPanel:
	var panel := OptionsPanel.new()
	panel.set_title(title)
	panel.drag_requested.connect(_start_drag.bind(panel))
	panel.placement_requested.connect(func(location: int) -> void:
		_place_panel(panel, location)
	)
	panel.minimum_size_changed.connect(_fit_floating_panel.bind(panel), CONNECT_DEFERRED)
	_panels.append(panel)
	_place_panel(panel, placement)
	return panel


func _place_panel(panel: OptionsPanel, placement: Placement) -> void:
	var destination: Control = _right_dock
	match placement:
		Placement.LEFT:
			destination = _left_dock
		Placement.FLOATING:
			destination = _floating

	var old_parent := panel.get_parent()
	if old_parent == destination:
		return

	if old_parent:
		panel.reparent(destination)
	else:
		destination.add_child(panel)

	if destination == _floating:
		if not old_parent:
			panel.position = Vector2(24, 40)
		_fit_floating_panel(panel)


func _start_drag(pointer: Vector2, panel: OptionsPanel) -> void:
	_drag_panel = panel
	_drag_start = pointer
	_drag_offset = pointer - panel.get_global_transform_with_canvas().origin
	if panel.get_parent() == _floating:
		_floating.move_child(panel, -1)


func _drag_to(pointer: Vector2) -> void:
	if not _is_dragging:
		if _drag_start.distance_to(pointer) < DRAG_THRESHOLD:
			return
		_place_panel(_drag_panel, Placement.FLOATING)
		_is_dragging = true
	_drag_panel.position = _floating.get_global_transform_with_canvas().affine_inverse() * (
		pointer - _drag_offset
	)
	_clamp_panel(_drag_panel)


func _stop_drag() -> void:
	_drag_panel = null
	_is_dragging = false


func _fit_floating_panel(panel: OptionsPanel) -> void:
	if panel.get_parent() == _floating:
		panel.size.y = 0.0
		_clamp_panel(panel)


func _clamp_panel(panel: OptionsPanel) -> void:
	if panel.get_parent() != _floating:
		return
	# Keep the header reachable even if the content is taller than the viewport.
	var limit := _floating.size - panel.size
	if limit.y < 0.0:
		limit.y = _floating.size.y - 32.0
	panel.position = panel.position.clamp(Vector2.ZERO, limit.max(Vector2.ZERO))


func _clamp_floating_panels() -> void:
	for panel in _floating.get_children():
		_clamp_panel(panel)


func _open_panel_menu(pointer: Vector2) -> void:
	_panel_menu.clear()
	for id in _panels.size():
		var panel := _panels[id]
		if is_instance_valid(panel) and not panel.is_queued_for_deletion():
			_panel_menu.add_check_item(panel.get_title(), id)
			_panel_menu.set_item_checked(_panel_menu.item_count - 1, panel.visible)
	_panel_menu.reset_size()
	_panel_menu.position = Vector2i(get_viewport().get_final_transform() * pointer)
	_panel_menu.popup()


func _on_panel_menu_pressed(id: int) -> void:
	var panel := _panels[id]
	if is_instance_valid(panel):
		panel.visible = not panel.visible
		if panel.visible and panel.get_parent() == _floating:
			_floating.move_child(panel, -1)


func _process(delta: float) -> void:
	if not _is_debug_visible:
		return

	_fps_elapsed += delta
	if _fps_elapsed >= FPS_REFRESH_INTERVAL and _fps_label.is_visible_in_tree():
		_update_fps()
		_fps_elapsed = 0.0

	# Draw signals run after processing, so keep the submitted requests until then.
	var previous_frame := _draw_frame
	_draw_frame = _draw_requests
	_draw_requests = previous_frame
	_draw_requests.clear()
	world_draw.queue_redraw()


func _update_fps() -> void:
	_fps_label.text = "%d FPS" % Engine.get_frames_per_second()


func track(id: String, value: Variant) -> void:
	_monitors[id] = value
	_update_display()


func untrack(id: String) -> void:
	if _monitors.erase(id):
		_update_display()


func _update_display() -> void:
	if not _is_debug_visible:
		return
	if not info_label:
		if _monitors.is_empty():
			return
		var panel := add_options_panel("Monitores", Placement.LEFT)
		info_label = Label.new()
		panel.add_content(info_label)

	var lines := PackedStringArray()
	for key in _monitors:
		lines.append("%s: %s" % [key, _monitors[key]])
	info_label.text = "\n".join(lines)


func draw_line_3d(start: Vector2, end: Vector2, color: Color = Color.RED, width: float = 2.0) -> void:
	if not _is_debug_visible: return
	_draw_requests.append({
		"type": "line",
		"start": start,
		"end": end,
		"color": color,
		"width": width
	})

func draw_iso_circle(center: Vector2, radius: float, color: Color = Color.CYAN) -> void:
	if not _is_debug_visible: return
	_draw_requests.append({
		"type": "iso_circle",
		"center": center,
		"radius": radius,
		"color": color
	})

func _on_world_draw() -> void:
	for req in _draw_frame:
		match req.type:
			"line":
				world_draw.draw_line(req.start, req.end, req.color, req.width)
			"iso_circle":
				world_draw.draw_set_transform(req.center, 0.0, Vector2(1.0, 0.5))
				world_draw.draw_circle(Vector2.ZERO, radius_from_squared(req.radius), req.color)
				world_draw.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

func radius_from_squared(squared_val: float) -> float:
	return sqrt(squared_val)
