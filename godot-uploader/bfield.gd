extends Range
## Blender-style number field.
##   Drag left/right to change the value (hold Shift = 10× finer, Ctrl = snap to `snap_step`).
##   Click (without dragging) or double-click to type a value; simple maths works ("0.5*2", "90/4").
##   Enter confirms, Esc cancels. The fill bar shows where the value sits between min and max.

const UiStyle = preload("res://ui_style.gd")

var label := ""               # optional text shown on the left inside the field
var show_fill := true
var snap_step := 0.0          # Ctrl-drag snap; 0 = 10 × step

var _hover := false
var _dragging := false
var _moved := 0.0
var _press_value := 0.0
var _acc := 0.0
var _edit: LineEdit = null
var _sb_bg: StyleBoxFlat
var _sb_bg_hover: StyleBoxFlat
var _sb_fill: StyleBoxFlat


func _init() -> void:
	focus_mode = Control.FOCUS_CLICK
	mouse_default_cursor_shape = Control.CURSOR_HSIZE
	custom_minimum_size = Vector2(90, 24)
	_sb_bg = UiStyle.box(UiStyle.C_WIDGET, 4, 0, 0, Color(0, 0, 0, 0.35))
	_sb_bg_hover = UiStyle.box(UiStyle.C_WIDGET_HOVER, 4, 0, 0, Color(0, 0, 0, 0.35))
	_sb_fill = UiStyle.box(UiStyle.C_ACCENT, 4, 0, 0)
	value_changed.connect(func(_v): queue_redraw())


func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_ENTER:
		_hover = true
		queue_redraw()
	elif what == NOTIFICATION_MOUSE_EXIT:
		_hover = false
		queue_redraw()


func _draw() -> void:
	var r := Rect2(Vector2.ZERO, size)
	draw_style_box(_sb_bg_hover if _hover or _dragging else _sb_bg, r)
	if show_fill and max_value > min_value:
		var f := clampf((value - min_value) / (max_value - min_value), 0.0, 1.0)
		if f > 0.0:
			draw_style_box(_sb_fill, Rect2(Vector2.ZERO, Vector2(maxf(size.x * f, 8.0), size.y)))
	if _edit != null:
		return
	var font := get_theme_font("font", "Label")
	var fs := get_theme_font_size("font_size", "Label")
	var y := (size.y + font.get_ascent(fs) - font.get_descent(fs)) * 0.5
	var col := Color("e6e6e6")
	if label != "":
		draw_string(font, Vector2(8, y), label, HORIZONTAL_ALIGNMENT_LEFT, size.x * 0.55, fs, Color("bdbdbd"))
	var txt := _fmt(value)
	if label == "":
		draw_string(font, Vector2(0, y), txt, HORIZONTAL_ALIGNMENT_CENTER, size.x, fs, col)
	else:
		draw_string(font, Vector2(0, y), txt, HORIZONTAL_ALIGNMENT_RIGHT, size.x - 8, fs, col)


func _fmt(v: float) -> String:
	var decimals := 0
	if step > 0.0 and step < 1.0:
		decimals = mini(4, int(ceil(-log(step) / log(10.0) - 0.0001)))
	return String.num(v, decimals) if decimals > 0 else str(int(round(v)))


func _gui_input(ev: InputEvent) -> void:
	if _edit != null or not editable:
		return
	if ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.double_click:
			_dragging = false
			_start_edit()
		elif mb.pressed:
			_dragging = true
			_moved = 0.0
			_acc = 0.0
			_press_value = value
		else:
			if _dragging and _moved < 3.0:
				_start_edit()              # a click without dragging types a value, like Blender
			_dragging = false
			queue_redraw()
		accept_event()
	elif ev is InputEventMouseMotion and _dragging:
		var mm := ev as InputEventMouseMotion
		_moved += absf(mm.relative.x)
		if _moved < 3.0:
			return
		var span := max_value - min_value
		var per_px := maxf(step, span / 500.0) if span > 0.0 else maxf(step, 0.01)
		if mm.shift_pressed:
			per_px *= 0.1
		_acc += mm.relative.x * per_px
		var v := _press_value + _acc
		if mm.ctrl_pressed:
			var s := snap_step if snap_step > 0.0 else step * 10.0
			v = snappedf(v, s)
		value = v
		accept_event()


func _start_edit() -> void:
	if _edit != null:
		return
	_edit = LineEdit.new()
	_edit.text = _fmt(value)
	_edit.set_anchors_preset(Control.PRESET_FULL_RECT)
	_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_edit)
	_edit.grab_focus()
	_edit.select_all()
	_edit.text_submitted.connect(func(_t): _finish_edit(true))
	_edit.focus_exited.connect(func(): _finish_edit(true))
	_edit.gui_input.connect(func(e):
		if e is InputEventKey and e.pressed and e.keycode == KEY_ESCAPE:
			_finish_edit(false)
	)
	queue_redraw()


func _finish_edit(apply: bool) -> void:
	if _edit == null:
		return
	var e := _edit
	_edit = null
	if apply:
		var txt := e.text.strip_edges().replace(",", ".")
		var expr := Expression.new()
		if txt != "" and expr.parse(txt) == OK:
			var res = expr.execute()
			if not expr.has_execute_failed() and (res is float or res is int):
				value = float(res)
	e.queue_free()
	queue_redraw()
