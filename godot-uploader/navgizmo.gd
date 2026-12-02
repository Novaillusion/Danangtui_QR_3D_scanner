extends Control
## Blender-style navigation gizmo (top-right of the viewport): shows the X/Y/Z axes as seen by
## the preview camera. Click an axis circle to look along it; drag to orbit.
## Needs `host` (main.gd) with: cam (Camera3D), view_from(direction: Vector3), orbit_by(delta: Vector2).

var host = null

const AXES := [
	[Vector3.RIGHT, Color(0.93, 0.32, 0.32), "X"],
	[Vector3.UP, Color(0.45, 0.85, 0.3), "Y"],
	[Vector3.BACK, Color(0.32, 0.55, 1.0), "Z"],
]

var _hover := -1          # index into _points
var _points: Array = []   # [{pos, dir, color, label, depth}]
var _drag := false
var _moved := 0.0


func _ready() -> void:
	custom_minimum_size = Vector2(96, 96)
	mouse_filter = Control.MOUSE_FILTER_STOP


func _process(_d: float) -> void:
	queue_redraw()


func _draw() -> void:
	if host == null or host.cam == null:
		return
	var b: Basis = host.cam.global_transform.basis
	var c := size * 0.5
	var radius := minf(size.x, size.y) * 0.36
	if _hover >= 0 or _drag:
		draw_circle(c, minf(size.x, size.y) * 0.5, Color(1, 1, 1, 0.08))
	_points.clear()
	for a in AXES:
		for sgn in [1.0, -1.0]:
			var d: Vector3 = a[0] * sgn
			_points.append({
				"pos": c + Vector2(d.dot(b.x), -d.dot(b.y)) * radius,
				"dir": d, "color": a[1], "label": a[2] if sgn > 0.0 else "", "depth": d.dot(b.z),
			})
	var order := range(_points.size())
	order.sort_custom(func(i, j): return _points[i]["depth"] < _points[j]["depth"])   # far ones first
	var font := get_theme_font("font", "Label")
	var fs := get_theme_font_size("font_size", "Label") - 1
	for i in order:
		var p: Dictionary = _points[i]
		var col: Color = p["color"]
		if p["label"] != "":
			draw_line(c, p["pos"], col, 2.0, true)
			draw_circle(p["pos"], 9.0, col.lightened(0.25) if i == _hover else col)
			var w := font.get_string_size(p["label"], HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			draw_string(font, p["pos"] + Vector2(-w * 0.5, fs * 0.36), p["label"], HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(0.1, 0.1, 0.1))
		else:
			draw_circle(p["pos"], 7.0, Color(col, 0.35 if i != _hover else 0.6))
			draw_arc(p["pos"], 7.0, 0, TAU, 24, Color(col, 0.8), 1.2, true)


func _pick(pos: Vector2) -> int:
	var best := -1
	var best_d := 11.0
	for i in _points.size():
		var d: float = pos.distance_to(_points[i]["pos"])
		if d < best_d:
			best_d = d
			best = i
	return best


func _gui_input(ev: InputEvent) -> void:
	if ev is InputEventMouseMotion:
		var mm := ev as InputEventMouseMotion
		if _drag:
			_moved += mm.relative.length()
			host.orbit_by(mm.relative)
		else:
			_hover = _pick(mm.position)
	elif ev is InputEventMouseButton and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		var mb := ev as InputEventMouseButton
		if mb.pressed:
			_drag = true
			_moved = 0.0
		else:
			if _moved < 3.0:
				var i := _pick(mb.position)
				if i >= 0:
					host.view_from(_points[i]["dir"])
			_drag = false
		accept_event()


func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_EXIT:
		_hover = -1
