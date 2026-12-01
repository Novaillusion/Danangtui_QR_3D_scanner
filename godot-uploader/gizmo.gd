extends Node3D
## On-screen transform gizmo for the 3D preview: move arrows, rotation rings and scale handles.
## main.gd forwards mouse events (in preview-viewport pixels) and reads/writes the transform via:
##   host.gizmo_values() -> {pos: Vector3, rot: Vector3 (degrees), scl: Vector3}
##   host.gizmo_apply(pos, rot, scl)
##   host.gizmo_snap() -> float   (snap step as a fraction: 0.05 … 1.0)
##   host.gizmo_uniform() -> bool (scale all axes together)
## Handles are picked in screen space, so they're easy to grab at any zoom.
## While dragging: Shift = 10× slower (precise), Ctrl = snap.

const AXIS_COLORS := [Color(0.93, 0.32, 0.32), Color(0.45, 0.85, 0.3), Color(0.32, 0.55, 1.0)]
const HOVER_COLOR := Color(1.0, 0.86, 0.25)
const SCREEN_SIZE := 0.17       # gizmo size relative to its distance from the camera
const AXES := "xyz"

var host = null                 # main.gd (untyped: we call its own methods)
var cam: Camera3D
var mode := "move"              # "move", "rotate" or "scale"
var hover := ""                 # handle under the mouse: mx my mz mxz | rx ry rz | sx sy sz su
var drag := {}                  # current drag state ({} = not dragging)

var _mats := {}                 # handle id -> material
var _move_root := Node3D.new()
var _rot_root := Node3D.new()
var _scale_root := Node3D.new()
var _rings: Array = []          # ring holders for x, y, z
var _size := 1.0                # current world size of the gizmo


func _ready() -> void:
	add_child(_move_root)
	add_child(_rot_root)
	add_child(_scale_root)
	for i in 3:
		var id := AXES[i]
		var b := _axis_basis(i)
		# move: arrow along the axis
		var mm := _mat("m" + id, AXIS_COLORS[i])
		_add_mesh(_move_root, _cylinder(0.012, 0.012, 0.8), mm, Transform3D(b, b * Vector3(0, 0.55, 0)))
		_add_mesh(_move_root, _cylinder(0.0, 0.06, 0.22), mm, Transform3D(b, b * Vector3(0, 1.04, 0)))
		# rotate: ring around the (gimbal) axis
		var holder := Node3D.new()
		_rot_root.add_child(holder)
		_rings.append(holder)
		var torus := TorusMesh.new()
		torus.inner_radius = 0.955
		torus.outer_radius = 1.0
		torus.rings = 96
		torus.ring_segments = 8
		_add_mesh(holder, torus, _mat("r" + id, AXIS_COLORS[i]), Transform3D())
		# scale: line with a cube at the end
		var sm := _mat("s" + id, AXIS_COLORS[i])
		_add_mesh(_scale_root, _cylinder(0.01, 0.01, 0.8), sm, Transform3D(b, b * Vector3(0, 0.5, 0)))
		var cube := BoxMesh.new()
		cube.size = Vector3.ONE * 0.11
		_add_mesh(_scale_root, cube, sm, Transform3D(b, b * Vector3(0, 0.95, 0)))
	# move on the ground plane (X/Z)
	var quad := QuadMesh.new()
	quad.size = Vector2(0.22, 0.22)
	_add_mesh(_move_root, quad, _mat("mxz", Color(1.0, 0.8, 0.25, 0.55)),
		Transform3D(Basis(Vector3.RIGHT, -PI / 2), Vector3(0.3, 0, 0.3)))
	# uniform scale cube in the middle
	var center := BoxMesh.new()
	center.size = Vector3.ONE * 0.15
	_add_mesh(_scale_root, center, _mat("su", Color(0.92, 0.92, 0.92)), Transform3D())


func _process(_delta: float) -> void:
	if cam == null or host == null or not visible:
		return
	var v: Dictionary = host.gizmo_values()
	var p: Vector3 = v["pos"]
	position = p
	_size = maxf(0.001, cam.global_position.distance_to(p) * SCREEN_SIZE)
	scale = Vector3.ONE * _size
	_move_root.visible = mode == "move"
	_rot_root.visible = mode == "rotate"
	_scale_root.visible = mode == "scale"
	var axes := _gimbal_axes(v["rot"])
	for i in 3:
		(_rings[i] as Node3D).basis = _basis_with_y(axes[i])
	_scale_root.basis = _rot_basis(v["rot"])
	var active := str(drag.get("id", ""))
	for id in _mats:
		var m: StandardMaterial3D = _mats[id]
		var base: Color = m.get_meta("base")
		m.albedo_color = HOVER_COLOR if (id == hover or id == active) else base


# ---------------------------------------------------------------- input (called by main.gd)

func update_hover(mouse: Vector2, tol: float) -> void:
	if drag.is_empty():
		hover = pick(mouse, tol) if visible else ""


func begin_drag(mouse: Vector2, tol: float) -> bool:
	if not visible:
		return false
	var id := pick(mouse, tol)
	if id == "":
		return false
	var v: Dictionary = host.gizmo_values()
	drag = {"id": id, "pos": v["pos"], "rot": v["rot"], "scl": v["scl"], "center": position,
		"size": _size, "acc_v": Vector3.ZERO, "acc_f": 0.0}
	var i := AXES.find(id.substr(1, 1)) if id.length() == 2 else -1
	if id.begins_with("m") and i >= 0:
		drag["axis"] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK][i]
	elif id.begins_with("s") and i >= 0:
		drag["axis"] = _rot_basis(v["rot"])[i]
	elif id.begins_with("r"):
		var b := _basis_with_y(_gimbal_axes(v["rot"])[i])
		drag["n"] = b.y
		drag["u"] = b.z
		drag["w"] = b.x
	var start = _param(mouse)
	if start == null:
		drag = {}
		return false
	drag["last"] = start
	return true


func drag_to(mouse: Vector2, precise: bool, snap: bool) -> void:
	if drag.is_empty():
		return
	var cur = _param(mouse)
	if cur == null:
		return
	var k := 0.1 if precise else 1.0
	var id: String = drag["id"]
	var pos: Vector3 = drag["pos"]
	var rot: Vector3 = drag["rot"]
	var scl: Vector3 = drag["scl"]
	var step: float = host.gizmo_snap()
	var i := AXES.find(id.substr(1, 1)) if id.length() == 2 else -1

	if id == "mxz":
		var dp: Vector3 = (cur - drag["last"]) * k
		dp.y = 0.0
		drag["acc_v"] += dp
		pos = drag["pos"] + drag["acc_v"]
		if snap:
			pos.x = snappedf(pos.x, step)
			pos.z = snappedf(pos.z, step)
	elif id.begins_with("m"):
		drag["acc_v"] += drag["axis"] * (float(cur) - float(drag["last"])) * k
		pos = drag["pos"] + drag["acc_v"]
		if snap:
			pos[i] = snappedf(pos[i], step)
	elif id.begins_with("r"):
		drag["acc_f"] += wrapf(float(cur) - float(drag["last"]), -PI, PI) * k
		rot[i] = rot[i] + rad_to_deg(drag["acc_f"])
		if snap:
			rot[i] = snappedf(rot[i], 90.0 * step)
		rot[i] = wrapf(rot[i], -180.0, 180.0)
	elif id == "su":
		drag["acc_f"] += -(float(cur) - float(drag["last"])) * 0.006 * k   # drag up = bigger
		scl = scl * exp(drag["acc_f"])
		if snap:
			scl = Vector3(_snap_scale(scl.x, step), _snap_scale(scl.y, step), _snap_scale(scl.z, step))
	else:
		drag["acc_f"] += (float(cur) - float(drag["last"])) * k / float(drag["size"])
		var f := maxf(0.02, 1.0 + float(drag["acc_f"]))
		if host.gizmo_uniform():
			scl = scl * f
			if snap:
				scl = Vector3(_snap_scale(scl.x, step), _snap_scale(scl.y, step), _snap_scale(scl.z, step))
		else:
			scl[i] = scl[i] * f
			if snap:
				scl[i] = _snap_scale(scl[i], step)
	drag["last"] = cur
	host.gizmo_apply(pos, rot, scl)


func end_drag() -> void:
	drag = {}


# ---------------------------------------------------------------- picking

func pick(mouse: Vector2, tol: float) -> String:
	if cam == null or host == null:
		return ""
	var c := position
	var v: Dictionary = host.gizmo_values()
	var best := ""
	var best_d := tol
	if mode == "move":
		var q: Array = []
		for p in [Vector3(0.19, 0, 0.19), Vector3(0.41, 0, 0.19), Vector3(0.41, 0, 0.41), Vector3(0.19, 0, 0.41)]:
			q.append(cam.unproject_position(c + p * _size))
		if _in_quad(mouse, q):
			best = "mxz"
			best_d = tol * 0.5
		for i in 3:
			var d: Vector3 = [Vector3.RIGHT, Vector3.UP, Vector3.BACK][i]
			var dist := _seg_dist3(mouse, c + d * _size * 0.15, c + d * _size * 1.15)
			if dist < best_d:
				best_d = dist
				best = "m" + AXES[i]
	elif mode == "rotate":
		var axes := _gimbal_axes(v["rot"])
		for i in 3:
			var b := _basis_with_y(axes[i])
			var prev := Vector3.ZERO
			for k in 65:
				var t := TAU * k / 64.0
				var p := c + (b.x * cos(t) + b.z * sin(t)) * _size * 0.978
				if k > 0:
					var dist := _seg_dist3(mouse, prev, p)
					if dist < best_d:
						best_d = dist
						best = "r" + AXES[i]
				prev = p
	else:
		if not cam.is_position_behind(c) and mouse.distance_to(cam.unproject_position(c)) < tol * 1.6:
			return "su"
		var rb := _rot_basis(v["rot"])
		for i in 3:
			var dist := _seg_dist3(mouse, c + rb[i] * _size * 0.15, c + rb[i] * _size * 1.02)
			if dist < best_d:
				best_d = dist
				best = "s" + AXES[i]
	return best


## Drag parameter under the mouse: distance along an axis, a point on the ground plane,
## an angle around a ring, or the mouse height (uniform scale). null if it can't be measured.
func _param(mouse: Vector2):
	var id: String = drag["id"]
	var o := cam.project_ray_origin(mouse)
	var r := cam.project_ray_normal(mouse)
	var c: Vector3 = drag["center"]
	if id == "su":
		return mouse.y
	if id == "mxz":
		if absf(r.y) < 0.0001:
			return null
		var s := (c.y - o.y) / r.y
		if s < 0.0:
			return null
		return o + r * s
	if id.begins_with("r"):
		var n: Vector3 = drag["n"]
		var denom := r.dot(n)
		if absf(denom) < 0.0001:
			return null
		var q := o + r * ((c - o).dot(n) / denom) - c
		return atan2(q.dot(drag["w"]), q.dot(drag["u"]))
	# closest point on the axis line to the mouse ray
	var d: Vector3 = drag["axis"]
	var w0 := c - o
	var b := d.dot(r)
	var den := 1.0 - b * b
	if den < 0.0001:
		return null
	return (b * r.dot(w0) - d.dot(w0)) / den


func _seg_dist3(mouse: Vector2, a: Vector3, b: Vector3) -> float:
	if cam.is_position_behind(a) or cam.is_position_behind(b):
		return INF
	var sa := cam.unproject_position(a)
	var sb := cam.unproject_position(b)
	var ab := sb - sa
	var t := clampf((mouse - sa).dot(ab) / maxf(ab.length_squared(), 0.000001), 0.0, 1.0)
	return mouse.distance_to(sa + ab * t)


func _in_quad(p: Vector2, q: Array) -> bool:
	var side := 0.0
	for i in 4:
		var a: Vector2 = q[i]
		var b: Vector2 = q[(i + 1) % 4]
		var cr := (b - a).cross(p - a)
		if side == 0.0:
			side = signf(cr)
		elif signf(cr) != side:
			return false
	return true


# ---------------------------------------------------------------- maths (same rotation rules as main.gd)

func _rot_basis(r: Vector3) -> Basis:
	return Basis(Vector3.RIGHT, deg_to_rad(r.x)) * Basis(Vector3.UP, deg_to_rad(r.y)) * Basis(Vector3.BACK, deg_to_rad(r.z))


## The axes each rotation value turns around (rotation order X·Y·Z): X = world X,
## Y = X-rotated Y, Z = fully rotated Z. So each ring changes exactly one Transform value.
func _gimbal_axes(r: Vector3) -> Array:
	var bx := Basis(Vector3.RIGHT, deg_to_rad(r.x))
	var bxy := bx * Basis(Vector3.UP, deg_to_rad(r.y))
	return [Vector3.RIGHT, bx * Vector3.UP, bxy * Vector3.BACK]


func _basis_with_y(n: Vector3) -> Basis:
	n = n.normalized()
	var a := Vector3.RIGHT if absf(n.x) < 0.9 else Vector3.BACK
	var x := (a - n * a.dot(n)).normalized()
	var z := x.cross(n)
	return Basis(x, n, z)


func _axis_basis(i: int) -> Basis:
	if i == 0:
		return Basis(Vector3.BACK, -PI / 2)    # Y → X
	if i == 2:
		return Basis(Vector3.RIGHT, PI / 2)    # Y → Z
	return Basis()


func _snap_scale(v: float, step: float) -> float:
	return maxf(step, snappedf(v, step))


func _cylinder(top: float, bottom: float, height: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = top
	m.bottom_radius = bottom
	m.height = height
	m.radial_segments = 16
	m.rings = 1
	return m


func _mat(id: String, col: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.no_depth_test = true                 # always visible, even inside the model
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.render_priority = 10
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.albedo_color = col
	m.set_meta("base", col)
	_mats[id] = m
	return m


func _add_mesh(parent: Node3D, mesh: Mesh, mat: Material, xf: Transform3D) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.transform = xf
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
