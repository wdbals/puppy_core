extends PanelContainer

var _rows := VBoxContainer.new()


func _init() -> void:
	add_child(_rows)


func set_title(title: String) -> void:
	var heading := Label.new()
	heading.text = title
	_rows.add_child(heading)


func add_number(
	label: String, initial: float, minimum: float, maximum: float, step: float,
	on_change: Callable, suffix: String = ""
) -> SpinBox:
	var row := HBoxContainer.new()
	_rows.add_child(row)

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
