extends PanelContainer

signal drag_requested(pointer: Vector2)
signal placement_requested(placement: int)

var _heading := Label.new()
var _content := VBoxContainer.new()


func _init() -> void:
	var layout := VBoxContainer.new()
	add_child(layout)

	var header := HBoxContainer.new()
	layout.add_child(header)

	var collapse := _header_button("−", "Contraer panel")
	header.add_child(collapse)
	collapse.pressed.connect(func() -> void:
		_content.visible = not _content.visible
		collapse.text = "−" if _content.visible else "+"
		collapse.tooltip_text = "Contraer panel" if _content.visible else "Expandir panel"
	)

	_heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_heading.mouse_filter = Control.MOUSE_FILTER_STOP
	_heading.mouse_default_cursor_shape = Control.CURSOR_MOVE
	_heading.tooltip_text = "Arrastrar para mover el panel"
	_heading.gui_input.connect(_on_heading_input)
	header.add_child(_heading)

	var placement := MenuButton.new()
	placement.text = "↔"
	placement.tooltip_text = "Cambiar ubicación"
	placement.focus_mode = Control.FOCUS_NONE
	header.add_child(placement)
	var menu := placement.get_popup()
	menu.add_item("Acoplar a la izquierda")
	menu.add_item("Acoplar a la derecha")
	menu.add_item("Dejar flotante")
	menu.id_pressed.connect(func(id: int) -> void: placement_requested.emit(id))

	var close := _header_button("×", "Cerrar panel. Clic derecho para reabrirlo.")
	header.add_child(close)
	close.pressed.connect(hide)

	layout.add_child(_content)


func set_title(title: String) -> void:
	_heading.text = title


func get_title() -> String:
	return _heading.text


func add_content(control: Control) -> void:
	_content.add_child(control)


func _header_button(caption: String, hint: String) -> Button:
	var button := Button.new()
	button.text = caption
	button.tooltip_text = hint
	button.focus_mode = Control.FOCUS_NONE
	return button


func _on_heading_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		drag_requested.emit(_heading.get_global_transform_with_canvas() * event.position)
		_heading.accept_event()


func add_number(
	label: String, initial: float, minimum: float, maximum: float, step: float,
	on_change: Callable, suffix: String = ""
) -> SpinBox:
	var row := HBoxContainer.new()
	add_content(row)

	var caption := Label.new()
	caption.text = label
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(caption)

	var field := SpinBox.new()
	field.min_value = minimum
	field.max_value = maximum
	field.step = step
	field.suffix = suffix
	field.set_value_no_signal(initial)
	field.value_changed.connect(on_change)
	row.add_child(field)
	return field
