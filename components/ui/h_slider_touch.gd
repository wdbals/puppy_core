extends HSlider
class_name HSliderTouch
## HSlider variant that lets a touch drag the slider handle.

var _touch_id := -1


func _gui_input(event: InputEvent) -> void:
	super._gui_input(event)

	if event is InputEventScreenTouch:
		if event.pressed:
			if _touch_id == -1:
				_touch_id = event.index
				_set_value_from_pos(event.position.x)
				accept_event()
		elif event.index == _touch_id:
			_touch_id = -1
			accept_event()
	elif event is InputEventScreenDrag and event.index == _touch_id:
		_set_value_from_pos(event.position.x)
		accept_event()


func _set_value_from_pos(pos_x: float) -> void:
	if size.x <= 0.0:
		return

	var proportion := clampf(pos_x / size.x, 0.0, 1.0)
	value = min_value + proportion * (max_value - min_value)
