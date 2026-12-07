extends Control
## QR 3D Uploader
## Load a .glb/.fbx model from this PC, adjust its transform, lighting and materials while
## previewing it on a QR code, then upload it to the GitHub repo behind the QR AR website.
## Everything set here is saved in models.json and used by the website exactly the same way.

const GitHubClient = preload("res://github.gd")

const SETTINGS_PATH := "user://settings.cfg"
const DEFAULT_OWNER := "Novaillusion"
const DEFAULT_REPO := "Danangtui_QR_3D_scanner"
const DEFAULT_SITE := "https://ar.danangtui.vn/"
const MAX_UPLOAD_MB := 50.0
const MODEL_EXTS := ["glb", "fbx"]
const IMAGE_EXTS := ["png", "jpg", "jpeg", "webp"]
const VIDEO_EXTS := ["mp4", "webm", "mov", "m4v"]
## Same defaults as the website (chroma.js → DEFAULT_CHROMA).
const DEFAULT_CHROMA := {"enabled": false, "color": "#00ff00", "similarity": 0.4, "smoothness": 0.08, "spill": 0.1}
const PreviewServer = preload("res://preview_server.gd")
const Gizmo = preload("res://gizmo.gd")
const UiStyle = preload("res://ui_style.gd")
const BField = preload("res://bfield.gd")
const NavGizmo = preload("res://navgizmo.gd")
const PROP_ICONS := {"Content": "content", "Transform": "transform", "Lighting": "sun", "Material": "material", "Video": "film"}
const UI_SCALES := [0.0, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]   # 0 = automatic
const UNDO_LIMIT := 10                 # transform undo steps kept
const TAB_CONTENT := 0
const TAB_LIGHTING := 2
const TAB_MATERIAL := 3
const TAB_VIDEO := 4
const ALL_MATS := "*"

## Same defaults as the website (index.html → DEFAULT_LIGHTING).
const DEFAULT_LIGHTING := {
	"ambient": 1.6, "ambientColor": "#ffffff", "sun": 2.2, "sunColor": "#ffffff",
	"sunAzimuth": 26.6, "sunElevation": 53.3, "exposure": 1.0, "shadow": 0.55, "environment": 0.6,
}

var gh: GitHubClient
var settings := ConfigFile.new()
var site_url := DEFAULT_SITE

var models := {}            # key -> entry (Dictionary) from models.json
var selected_key := ""      # key being edited; "" = new model
var picked_path := ""       # local model file chosen for upload
var key_touched := false
var busy := false

# material state
var mat_overrides := {}     # material name (or "*") -> { color, metalness, ... , map }
var mat_refs := {}          # material name -> Array of preview materials (duplicates we can edit)
var mat_orig := {}          # material name -> original values
var tex_cache := {}         # "local:<path>" or repo path -> Texture2D
var light_dirty := false    # lighting differs from the defaults

# video / trigger picture state
var content_type := "model"      # "model" or "video"
var picked_video := ""           # local video chosen for upload
var picked_target := ""          # local trigger picture chosen for upload
var target_removed := false      # the user removed the entry's trigger picture
var target_tex: Texture2D        # trigger picture shown on the ground of the preview
var video_aspect := 9.0 / 16.0   # reported by the browser preview
var preview_server = null        # local web server for the browser video preview

# --- UI ---
var model_list: ItemList
var form_title: Label
var file_label: Label
var name_edit: LineEdit
var key_edit: LineEdit
var anim_edit: LineEdit
var pos_spins: Array = []
var rot_spins: Array = []
var scale_spins: Array = []
var scale_lock: CheckBox
var light_ui := {}          # lighting field -> number field or ColorPickerButton
var mat_select: OptionButton
var mat_ui := {}            # material field -> number field or ColorPickerButton
var mat_tex_label: Label
var tabs: TabContainer
var upload_btn: Button
var qr_btn: Button
var delete_btn: Button
var status_label: Label
var file_dialog: FileDialog
var tex_dialog: FileDialog
var settings_dialog: ConfirmationDialog
var confirm_delete: ConfirmationDialog
var s_owner: LineEdit
var s_repo: LineEdit
var s_branch: LineEdit
var s_token: LineEdit
var s_site: LineEdit
var content_select: OptionButton
var model_rows: Array = []       # inspector rows only shown for 3D models
var video_rows: Array = []       # inspector rows only shown for videos
var video_label: Label
var target_label: Label
var target_thumb: TextureRect
var qr_check: CheckBox           # unticked = picture only (the QR code is ignored)
var video_dialog: FileDialog
var target_dialog: FileDialog
var place_select: OptionButton
var loop_check: CheckBox
var sound_check: CheckBox
var key_check: CheckBox
var chroma_ui := {}              # color / similarity / smoothness / spill controls

# --- 3D preview ---
var viewport: SubViewport
var env: Environment
var sun: DirectionalLight3D
var shadow_mat: StandardMaterial3D
var sky_mat: ProceduralSkyMaterial
var ground_mesh: PlaneMesh       # the QR code / trigger picture under the content
var ground_mat: StandardMaterial3D
var paper_mesh: PlaneMesh
var fake_qr_tex: ImageTexture
var pivot: Node3D
var cam: Camera3D
var wrap: Node3D            # user transform (same as the website's wrap group)
var model_root: Node3D      # fitted model: 0.9 of the QR width, standing on the code
var anim_player: AnimationPlayer
var dragging := false       # left button held in the view
var mid_dragging := false   # middle button held (pans)
var preview_box: TextureRect        # shows the 3D preview, rendered off-screen at full resolution
var ui_scale_pref := 0.0              # 0 = automatic (from the screen), else a fixed interface size
var ui_scale_select: OptionButton
var gizmo = null                      # transform gizmo in the 3D preview (gizmo.gd)
var gizmo_dragging := false
var undo_stack: Array = []            # earlier transform states (newest last)
var redo_stack: Array = []
var last_committed := {}              # transform state after the last finished change
var change_open := false              # a change (drag / burst of edits) is in progress
var edit_timer: Timer                 # groups quick slider/number edits into one undo step
var undo_btn: Button
var redo_btn: Button
var gizmo_buttons := {}               # mode -> Button
var snap_select: OptionButton
var snap_info: Label
var prop_buttons: Array = []          # Blender-style vertical tab strip of the properties editor
var prop_group := ButtonGroup.new()
var prop_strip: VBoxContainer
var prop_title: Label
var file_menu: PopupMenu
var toast: PanelContainer             # message box at the bottom of the viewport
var toast_label: Label
var toast_gen := 0
var list_menu: PopupMenu              # right-click menu of the outliner
var rename_dialog: ConfirmationDialog
var rename_edit: LineEdit
var progress_bar: ProgressBar
var progress_total := 1     # steps in the current upload/update
var progress_done := 0      # finished steps
var progress_shown := 0.0   # 0..1 shown on the bar (creeps forward while a step is running)
var done_dialog: AcceptDialog
var done_qr_btn: Button
var yaw := 0.6
var pitch := -0.55
var dist := 2.6


func _ready() -> void:
	get_window().title = "QR 3D Uploader"
	get_window().files_dropped.connect(_on_files_dropped)
	gh = GitHubClient.new()
	add_child(gh)
	_build_ui()
	_load_settings()
	_new_model()
	if gh.token == "":
		_set_status("Welcome! Open Settings and paste your GitHub token. You can already load and preview models from this PC.")
		_open_settings()
	else:
		_refresh()


# =====================================================================
# UI construction
# =====================================================================

func _build_ui() -> void:
	var th := UiStyle.build_theme()
	theme = th
	get_window().theme = th            # dialogs too

	var bg := ColorRect.new()
	bg.color = UiStyle.C_GAP
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var root := VBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 0)
	add_child(root)

	# ---------------- top bar: menus + main actions ----------------
	var top := PanelContainer.new()
	top.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 0, 8, 3))
	root.add_child(top)
	var topbar := HBoxContainer.new()
	topbar.add_theme_constant_override("separation", 2)
	top.add_child(topbar)
	var logo := TextureRect.new()
	logo.texture = UiStyle.icon("qr", 48, Color("ffaf29"))
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	logo.custom_minimum_size = Vector2(26, 22)
	topbar.add_child(logo)
	file_menu = _menu(topbar, "File", [
		["New content", _new_model, KEY_MASK_CTRL | KEY_N],
		["Open model file…", func(): file_dialog.popup_centered_ratio(0.7), KEY_MASK_CTRL | KEY_O],
		["Open video…", func(): video_dialog.popup_centered_ratio(0.7), 0],
		["Set trigger picture…", func(): target_dialog.popup_centered_ratio(0.7), 0],
		null,
		["Upload to website", _on_upload, KEY_MASK_CTRL | KEY_S],
		["Show QR code", _on_show_qr, 0],
		["Delete from website…", func(): confirm_delete.popup_centered(), 0],
		["Rename…", _rename_selected, KEY_F2],
		null,
		["Refresh list", _refresh, 0],
		["Open website", func(): OS.shell_open(site_url), 0],
		["Settings…", _open_settings, 0],
		null,
		["Quit", func(): get_tree().quit(), KEY_MASK_CTRL | KEY_Q],
	])
	file_menu.about_to_popup.connect(func():
		file_menu.set_item_disabled(file_menu.get_item_index(6), selected_key == "" or busy)
		file_menu.set_item_disabled(file_menu.get_item_index(7), selected_key == "" or busy)
		file_menu.set_item_disabled(file_menu.get_item_index(8), selected_key == "" or busy)
	)
	_menu(topbar, "Edit", [
		["Undo", _undo, KEY_MASK_CTRL | KEY_Z],
		["Redo", _redo, KEY_MASK_CTRL | KEY_Y],
		null,
		["Reset transform", _reset_transform, 0],
		null,
		["Move tool", func(): _set_gizmo_mode("move"), KEY_W],
		["Rotate tool", func(): _set_gizmo_mode("rotate"), KEY_E],
		["Scale tool", func(): _set_gizmo_mode("scale"), KEY_R],
	])
	_menu(topbar, "View", [
		["Reset view", _reset_view, KEY_F],
		null,
		["Front", func(): view_from(Vector3.BACK), 0],
		["Back", func(): view_from(Vector3.FORWARD), 0],
		["Right", func(): view_from(Vector3.RIGHT), 0],
		["Left", func(): view_from(Vector3.LEFT), 0],
		["Top", func(): view_from(Vector3.UP), 0],
		null,
		["Live video preview (browser)", _open_video_preview, 0],
		null,
		["Bigger interface", func(): _step_ui_scale(1), KEY_MASK_CTRL | KEY_EQUAL],
		["Smaller interface", func(): _step_ui_scale(-1), KEY_MASK_CTRL | KEY_MINUS],
		["Automatic interface size", _auto_interface_size, KEY_MASK_CTRL | KEY_0],
	])
	_menu(topbar, "Help", [
		["Keyboard shortcuts", _show_shortcuts, 0],
		["Instructions (GitHub)", func(): OS.shell_open("https://github.com/%s/%s/tree/main/godot-uploader" % [gh.repo_owner, gh.repo]), 0],
	])
	var tspacer := Control.new()
	tspacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	topbar.add_child(tspacer)
	var app_title := Label.new()
	app_title.text = "QR 3D Uploader"
	app_title.add_theme_color_override("font_color", UiStyle.C_TEXT_DIM)
	topbar.add_child(app_title)
	var tspacer2 := Control.new()
	tspacer2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	topbar.add_child(tspacer2)
	qr_btn = _icon_button("Show QR", "qr", _on_show_qr)
	topbar.add_child(qr_btn)
	delete_btn = _icon_button("Delete", "trash", func(): confirm_delete.popup_centered())
	topbar.add_child(delete_btn)
	upload_btn = _icon_button("Upload to website", "upload", _on_upload)
	upload_btn.add_theme_stylebox_override("normal", UiStyle.box(UiStyle.C_ACCENT, 4, 12, 4))
	upload_btn.add_theme_stylebox_override("hover", UiStyle.box(UiStyle.C_ACCENT_HOVER, 4, 12, 4))
	upload_btn.add_theme_stylebox_override("pressed", UiStyle.box(UiStyle.C_ACCENT.darkened(0.2), 4, 12, 4))
	upload_btn.tooltip_text = "Upload / save to the website (Ctrl+S)"
	topbar.add_child(upload_btn)

	# ---------------- main area ----------------
	var area := MarginContainer.new()
	area.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		area.add_theme_constant_override("margin_" + side, 4)
	root.add_child(area)
	var split := HSplitContainer.new()
	area.add_child(split)

	# ---- 3D viewport (left, big) ----
	var vp_panel := PanelContainer.new()
	vp_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vp_panel.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 6, 0, 0))
	split.add_child(vp_panel)
	var vp_box := VBoxContainer.new()
	vp_box.add_theme_constant_override("separation", 0)
	vp_panel.add_child(vp_box)

	var vhead := PanelContainer.new()
	vhead.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 6, 8, 3))
	vp_box.add_child(vhead)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	vhead.add_child(bar)
	var vtitle := Label.new()
	vtitle.text = "3D Viewport"
	vtitle.add_theme_color_override("font_color", UiStyle.C_TEXT_DIM)
	bar.add_child(vtitle)
	bar.add_child(VSeparator.new())
	var snap_lbl := Label.new()
	snap_lbl.text = "Snap"
	bar.add_child(snap_lbl)
	snap_select = OptionButton.new()
	snap_select.focus_mode = Control.FOCUS_NONE
	snap_select.tooltip_text = "Snap size while holding Ctrl"
	for pct in range(5, 105, 5):
		snap_select.add_item("%d%%" % pct)
	snap_select.select(1)   # 10%
	snap_select.item_selected.connect(func(_i): _on_snap_changed())
	bar.add_child(snap_select)
	snap_info = Label.new()
	snap_info.add_theme_color_override("font_color", UiStyle.C_TEXT_DIM)
	bar.add_child(snap_info)
	var vspacer := Control.new()
	vspacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(vspacer)
	var live_btn := _icon_button("Live preview", "play", _open_video_preview)
	live_btn.tooltip_text = "Open the live video preview in your browser"
	live_btn.focus_mode = Control.FOCUS_NONE
	bar.add_child(live_btn)
	undo_btn = _icon_button("", "undo", _undo)
	undo_btn.tooltip_text = "Undo transform change (Ctrl+Z)"
	undo_btn.focus_mode = Control.FOCUS_NONE
	bar.add_child(undo_btn)
	redo_btn = _icon_button("", "redo", _redo)
	redo_btn.tooltip_text = "Redo (Ctrl+Y or Ctrl+Shift+Z)"
	redo_btn.focus_mode = Control.FOCUS_NONE
	bar.add_child(redo_btn)
	edit_timer = Timer.new()
	edit_timer.one_shot = true
	edit_timer.wait_time = 0.7
	edit_timer.timeout.connect(_end_change)
	add_child(edit_timer)

	# the view: rendered off-screen at real pixel size (stays sharp), shown through a TextureRect,
	# with overlays on top (tool strip, title, navigation gizmo, messages)
	var stack := Control.new()
	stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stack.clip_contents = true
	stack.custom_minimum_size = Vector2(380, 300)
	vp_box.add_child(stack)
	var view := TextureRect.new()
	view.set_anchors_preset(Control.PRESET_FULL_RECT)
	view.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	view.stretch_mode = TextureRect.STRETCH_SCALE
	view.mouse_filter = Control.MOUSE_FILTER_STOP
	view.gui_input.connect(_on_preview_input)
	# The view takes keyboard focus while the mouse is over it, so holding Space pans the view
	# instead of "pressing" whatever button had focus.
	view.focus_mode = Control.FOCUS_ALL
	view.mouse_entered.connect(func(): view.grab_focus())
	view.resized.connect(_resize_preview)
	preview_box = view
	stack.add_child(view)
	viewport = SubViewport.new()
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	viewport.size = Vector2i(800, 600)
	add_child(viewport)
	view.texture = viewport.get_texture()
	_build_preview_scene()

	form_title = Label.new()
	form_title.position = Vector2(58, 10)
	form_title.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))
	form_title.add_theme_font_size_override("font_size", 15)
	form_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stack.add_child(form_title)

	var tools_panel := PanelContainer.new()
	tools_panel.add_theme_stylebox_override("panel", UiStyle.box(Color(UiStyle.C_HEADER, 0.92), 6, 3, 3))
	tools_panel.position = Vector2(8, 10)
	stack.add_child(tools_panel)
	var tools := VBoxContainer.new()
	tools.add_theme_constant_override("separation", 2)
	tools_panel.add_child(tools)
	var group := ButtonGroup.new()
	for m in [["move", "move", "Move (W)"], ["rotate", "rotate", "Rotate (E)"], ["scale", "scale", "Scale (R)"]]:
		var b := Button.new()
		b.icon = UiStyle.icon(m[1])
		b.tooltip_text = m[2]
		b.toggle_mode = true
		b.button_group = group
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(34, 32)
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		var mode_name: String = m[0]
		b.pressed.connect(func(): _set_gizmo_mode(mode_name))
		tools.add_child(b)
		gizmo_buttons[mode_name] = b
	(gizmo_buttons["move"] as Button).button_pressed = true

	var nav = NavGizmo.new()
	nav.host = self
	nav.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	nav.offset_left = -108
	nav.offset_right = -8
	nav.offset_top = 8
	nav.offset_bottom = 108
	stack.add_child(nav)

	toast = PanelContainer.new()
	toast.add_theme_stylebox_override("panel", UiStyle.box(Color(0.1, 0.1, 0.1, 0.92), 6, 12, 8, Color(1, 1, 1, 0.08)))
	toast.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	toast.offset_left = 60
	toast.offset_right = -60
	toast.offset_top = -90
	toast.offset_bottom = -12
	toast.grow_vertical = Control.GROW_DIRECTION_BEGIN
	toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	toast.visible = false
	stack.add_child(toast)
	toast_label = Label.new()
	toast_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast.add_child(toast_label)

	# ---- right column: outliner (top) + properties (bottom) ----
	var right := VSplitContainer.new()
	right.custom_minimum_size.x = 420
	split.add_child(right)

	var outliner := PanelContainer.new()
	outliner.custom_minimum_size.y = 170
	right.add_child(outliner)
	var ob := VBoxContainer.new()
	ob.add_theme_constant_override("separation", 0)
	outliner.add_child(ob)
	var ohead := PanelContainer.new()
	ohead.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 6, 8, 3))
	ob.add_child(ohead)
	var orow := HBoxContainer.new()
	ohead.add_child(orow)
	var olabel := Label.new()
	olabel.text = "Outliner · on the website"
	olabel.tooltip_text = "Right-click an item to rename or delete it. Double-click or F2 renames."
	olabel.mouse_filter = Control.MOUSE_FILTER_PASS
	olabel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	orow.add_child(olabel)
	var new_btn := _icon_button("", "plus", _new_model)
	new_btn.tooltip_text = "New content (Ctrl+N)"
	new_btn.focus_mode = Control.FOCUS_NONE
	orow.add_child(new_btn)
	var ref_btn := _icon_button("", "refresh", _refresh)
	ref_btn.tooltip_text = "Refresh the list from the website"
	ref_btn.focus_mode = Control.FOCUS_NONE
	orow.add_child(ref_btn)
	var set_btn := _icon_button("", "settings", _open_settings)
	set_btn.tooltip_text = "Settings"
	set_btn.focus_mode = Control.FOCUS_NONE
	orow.add_child(set_btn)
	model_list = ItemList.new()
	model_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	model_list.fixed_icon_size = Vector2i(16, 16)
	model_list.item_selected.connect(_on_list_selected)
	model_list.allow_rmb_select = true
	model_list.item_clicked.connect(_on_list_clicked)
	model_list.item_activated.connect(func(_i): _rename_selected())      # double-click / Enter
	model_list.gui_input.connect(func(e):
		if e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_F2:
			_rename_selected()
			model_list.accept_event()
		elif e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_DELETE and selected_key != "":
			confirm_delete.popup_centered()
			model_list.accept_event()
	)
	list_menu = PopupMenu.new()
	list_menu.add_icon_item(UiStyle.icon("content"), "Rename…", 0, KEY_F2)
	list_menu.add_icon_item(UiStyle.icon("qr"), "Show QR code", 1)
	list_menu.add_separator()
	list_menu.add_icon_item(UiStyle.icon("trash"), "Delete from website…", 2, KEY_DELETE)
	list_menu.id_pressed.connect(func(id):
		match id:
			0:
				_rename_selected()
			1:
				_on_show_qr()
			2:
				confirm_delete.popup_centered()
	)
	add_child(list_menu)
	ob.add_child(model_list)

	var props := PanelContainer.new()
	props.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(props)
	var pb := HBoxContainer.new()
	pb.add_theme_constant_override("separation", 0)
	props.add_child(pb)
	var strip_panel := PanelContainer.new()
	strip_panel.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 6, 3, 6))
	pb.add_child(strip_panel)
	prop_strip = VBoxContainer.new()
	prop_strip.add_theme_constant_override("separation", 3)
	strip_panel.add_child(prop_strip)
	var pcol := VBoxContainer.new()
	pcol.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pcol.add_theme_constant_override("separation", 0)
	pb.add_child(pcol)
	var phead := PanelContainer.new()
	phead.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 0, 10, 4))
	pcol.add_child(phead)
	prop_title = Label.new()
	phead.add_child(prop_title)
	tabs = TabContainer.new()
	tabs.tabs_visible = false
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_AREA, 0, 0, 0))
	tabs.tab_changed.connect(func(_i): _sync_prop_strip())
	pcol.add_child(tabs)
	_build_model_tab()
	_build_transform_tab()
	_build_lighting_tab()
	_build_material_tab()
	_build_video_tab()
	_sync_prop_strip()

	# ---------------- status bar ----------------
	var sbar := PanelContainer.new()
	sbar.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_HEADER, 0, 10, 3))
	root.add_child(sbar)
	var srow := HBoxContainer.new()
	srow.add_theme_constant_override("separation", 12)
	sbar.add_child(srow)
	var keys := Label.new()
	keys.text = "LMB Orbit · Space+LMB / MMB Pan · Wheel / Ctrl+Shift+LMB Zoom · W E R Tools · Shift Precise · Ctrl Snap · F Reset view"
	keys.add_theme_color_override("font_color", UiStyle.C_TEXT_DIM)
	keys.clip_text = true
	keys.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	keys.size_flags_stretch_ratio = 1.2
	srow.add_child(keys)
	status_label = Label.new()
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.clip_text = true
	status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	status_label.mouse_filter = Control.MOUSE_FILTER_PASS
	srow.add_child(status_label)
	progress_bar = ProgressBar.new()
	progress_bar.min_value = 0
	progress_bar.max_value = 100
	progress_bar.show_percentage = true
	progress_bar.custom_minimum_size = Vector2(220, 18)
	progress_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	progress_bar.visible = false
	srow.add_child(progress_bar)

	_build_dialogs()


## A properties-editor tab (page) with a Blender-style panel holding a 2-column grid.
func _tab(title: String) -> GridContainer:
	var scroll := ScrollContainer.new()
	scroll.name = title
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tabs.add_child(scroll)
	var pad := MarginContainer.new()
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, 6)
	scroll.add_child(pad)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", UiStyle.box(UiStyle.C_PANEL, 6, 10, 8))
	pad.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	panel.add_child(box)
	var head := Label.new()
	head.text = title
	head.add_theme_color_override("font_color", Color.WHITE)
	box.add_child(head)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 5)
	box.add_child(grid)
	# icon in the vertical tab strip
	var idx := tabs.get_tab_count() - 1
	var b := Button.new()
	b.icon = UiStyle.icon(PROP_ICONS.get(title, "content"))
	b.tooltip_text = title
	b.toggle_mode = true
	b.button_group = prop_group
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(32, 30)
	b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.pressed.connect(func(): tabs.current_tab = idx)
	prop_strip.add_child(b)
	prop_buttons.append(b)
	return grid


func _sync_prop_strip() -> void:
	for i in prop_buttons.size():
		var b: Button = prop_buttons[i]
		b.visible = not tabs.is_tab_hidden(i)
		b.set_pressed_no_signal(i == tabs.current_tab)
	if tabs.current_tab >= 0 and prop_title != null:
		prop_title.text = tabs.get_tab_title(tabs.current_tab)


func _menu(bar: HBoxContainer, title: String, items: Array) -> PopupMenu:
	var mb := MenuButton.new()
	mb.text = title
	mb.flat = true
	mb.switch_on_hover = true
	mb.focus_mode = Control.FOCUS_NONE
	var pm := mb.get_popup()
	for i in items.size():
		var it = items[i]
		if it == null:
			pm.add_separator()
			continue
		pm.add_item(it[0], i, it[2] if it.size() > 2 else 0)
	pm.id_pressed.connect(func(id): (items[id][1] as Callable).call())
	bar.add_child(mb)
	return pm


func _icon_button(t: String, icon_name: String, cb: Callable) -> Button:
	var b := _button(t, cb)
	b.icon = UiStyle.icon(icon_name)
	if t == "":
		b.custom_minimum_size = Vector2(30, 0)
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return b


func _show_shortcuts() -> void:
	_notify("Keyboard shortcuts",
		"3D viewport (mouse over it)\n"
		+ "  Left-drag: orbit   ·   Space + drag or middle-drag: pan   ·   Wheel or Ctrl+Shift+drag: zoom\n"
		+ "  W / E / R: move / rotate / scale tool   ·   F: reset view\n"
		+ "  While dragging a handle: Shift = precise, Ctrl = snap\n\n"
		+ "Number fields: drag left/right (Shift precise, Ctrl snap), click to type – maths like 0.5*2 works\n\n"
		+ "Ctrl+Z / Ctrl+Y: undo / redo transform   ·   Ctrl+S: upload   ·   Ctrl+N: new   ·   Ctrl+O: open model\n"
		+ "Ctrl + / Ctrl − / Ctrl 0: interface size", false)


func _auto_interface_size() -> void:
	ui_scale_pref = 0.0
	_save_ui_scale()


## Navigation gizmo: look at the content from direction `d` (keeping the same distance).
func view_from(d: Vector3) -> void:
	d = d.normalized()
	pitch = clampf(-asin(clampf(d.y, -1.0, 1.0)), -1.55, 1.55)
	yaw = atan2(d.x, d.z)
	_update_camera()


func orbit_by(delta: Vector2) -> void:
	yaw -= delta.x * 0.01
	pitch = clampf(pitch - delta.y * 0.01, -1.55, 1.55)
	_update_camera()


func _build_model_tab() -> void:
	var grid := _tab("Content")
	content_select = OptionButton.new()
	content_select.add_item("3D model")
	content_select.add_item("Video")
	content_select.item_selected.connect(func(i): _set_content_type("video" if i == 1 else "model", true))
	_row(grid, "Type", content_select)

	var file_row := HBoxContainer.new()
	file_label = Label.new()
	file_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	file_label.clip_text = true
	file_row.add_child(file_label)
	file_row.add_child(_button("Choose file…", func(): file_dialog.popup_centered_ratio(0.7)))
	model_rows.append(_row(grid, "Model file", file_row))
	model_rows.append(file_row)

	var video_row := HBoxContainer.new()
	video_label = Label.new()
	video_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	video_label.clip_text = true
	video_row.add_child(video_label)
	video_row.add_child(_button("Choose video…", func(): video_dialog.popup_centered_ratio(0.7)))
	video_rows.append(_row(grid, "Video file", video_row))
	video_rows.append(video_row)

	var target_box := VBoxContainer.new()
	var target_line := HBoxContainer.new()
	target_label = Label.new()
	target_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	target_label.clip_text = true
	target_line.add_child(target_label)
	target_line.add_child(_button("Choose…", func(): target_dialog.popup_centered_ratio(0.7)))
	target_line.add_child(_button("Remove", _remove_target))
	target_box.add_child(target_line)
	target_thumb = TextureRect.new()
	target_thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	target_thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	target_thumb.custom_minimum_size = Vector2(0, 110)
	target_thumb.visible = false
	target_box.add_child(target_thumb)
	qr_check = CheckBox.new()
	qr_check.text = "Also show it when its QR code is scanned"
	qr_check.button_pressed = true
	qr_check.tooltip_text = "Untick for picture only: visitors open the AR website and point the camera at the picture."
	target_box.add_child(qr_check)
	_row(grid, "Trigger picture", target_box)

	name_edit = LineEdit.new()
	name_edit.placeholder_text = "e.g. Dragon"
	name_edit.text_changed.connect(_on_name_changed)
	_row(grid, "Name", name_edit)

	key_edit = LineEdit.new()
	key_edit.placeholder_text = "e.g. dragon (a–z, 0–9, - and _)"
	key_edit.text_changed.connect(_on_key_typed)
	_row(grid, "QR key", key_edit)

	anim_edit = LineEdit.new()
	anim_edit.placeholder_text = "empty = first animation, or a name/number"
	anim_edit.text_changed.connect(func(_t): _play_animation())
	model_rows.append(_row(grid, "Animation", anim_edit))
	model_rows.append(anim_edit)

	var note := Label.new()
	note.text = "Formats: .glb (best) or .fbx. For .fbx, embed textures when exporting."
	note.modulate = Color(1, 1, 1, 0.6)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var spacer := Control.new()
	grid.add_child(spacer)
	grid.add_child(note)
	model_rows.append_array([spacer, note])

	var vnote := Label.new()
	vnote.text = "Video: .mp4 (H.264) works on all phones. 720p and under ~30 MB loads quickly. Green-screen settings are in the Video tab."
	vnote.modulate = Color(1, 1, 1, 0.6)
	vnote.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var vspacer := Control.new()
	grid.add_child(vspacer)
	grid.add_child(vnote)
	video_rows.append_array([vspacer, vnote])

	var tnote := Label.new()
	tnote.text = "Trigger picture (optional): the content also appears when the camera sees this picture – a poster, painting or photo. " \
		+ "Pictures with lots of detail and contrast work best; plain or repetitive ones are hard to recognise. Its QR code keeps working too."
	tnote.modulate = Color(1, 1, 1, 0.6)
	tnote.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	grid.add_child(Control.new())
	grid.add_child(tnote)


func _build_transform_tab() -> void:
	var grid := _tab("Transform")
	for i in 3:
		pos_spins.append(_num(grid, "Position " + "XYZ"[i], -5.0, 5.0, 0.001, 0.0, _on_transform_changed))
	for i in 3:
		rot_spins.append(_num(grid, "Rotation " + "XYZ"[i] + " (°)", -180.0, 180.0, 0.1, 0.0, _on_transform_changed))
	for f in pos_spins:
		f.snap_step = 0.1
	for f in rot_spins:
		f.snap_step = 15.0
	scale_lock = CheckBox.new()
	scale_lock.text = "Uniform scale"
	scale_lock.button_pressed = true
	scale_lock.toggled.connect(func(_on): _note_edit())
	_row(grid, "", scale_lock)
	for i in 3:
		var axis := i
		scale_spins.append(_num(grid, "Scale " + "XYZ"[i], 0.01, 20.0, 0.001, 1.0,
			func(v): _on_scale_changed(axis, v)))
	grid.add_child(Control.new())
	grid.add_child(_button("Reset transform", _reset_transform))
	var note := Label.new()
	note.text = "Units are QR-code widths. Y is up from the code; Z points to the code's bottom edge."
	note.modulate = Color(1, 1, 1, 0.6)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	grid.add_child(Control.new())
	grid.add_child(note)


func _build_lighting_tab() -> void:
	var grid := _tab("Lighting")
	light_ui["ambient"] = _num(grid, "Ambient light", 0.0, 6.0, 0.05, 1.6, _on_lighting_changed)
	light_ui["ambientColor"] = _color(grid, "Ambient color", Color.WHITE, _on_lighting_changed)
	light_ui["sun"] = _num(grid, "Sun light", 0.0, 10.0, 0.05, 2.2, _on_lighting_changed)
	light_ui["sunColor"] = _color(grid, "Sun color", Color.WHITE, _on_lighting_changed)
	light_ui["sunAzimuth"] = _num(grid, "Sun direction (°)", -180.0, 180.0, 1.0, 26.6, _on_lighting_changed)
	light_ui["sunElevation"] = _num(grid, "Sun height (°)", 0.0, 90.0, 1.0, 53.3, _on_lighting_changed)
	light_ui["exposure"] = _num(grid, "Exposure", 0.1, 4.0, 0.05, 1.0, _on_lighting_changed)
	light_ui["environment"] = _num(grid, "Reflections", 0.0, 3.0, 0.05, 0.6, _on_lighting_changed)
	light_ui["shadow"] = _num(grid, "Ground shadow", 0.0, 1.0, 0.05, 0.55, _on_lighting_changed)
	grid.add_child(Control.new())
	grid.add_child(_button("Reset lighting", _reset_lighting))
	var note := Label.new()
	note.text = "Lighting is saved per model. The sun turns with the QR code, so the model stays lit the same way as people walk around it."
	note.modulate = Color(1, 1, 1, 0.6)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	grid.add_child(Control.new())
	grid.add_child(note)


func _build_material_tab() -> void:
	var grid := _tab("Material")
	mat_select = OptionButton.new()
	mat_select.item_selected.connect(func(_i): _show_material_ui())
	_row(grid, "Material", mat_select)
	mat_ui["color"] = _color(grid, "Base color", Color.WHITE, func(c): _on_material_changed("color", c))
	mat_ui["metalness"] = _num(grid, "Metalness", 0.0, 1.0, 0.01, 0.0, func(v): _on_material_changed("metalness", v))
	mat_ui["roughness"] = _num(grid, "Roughness", 0.0, 1.0, 0.01, 1.0, func(v): _on_material_changed("roughness", v))
	mat_ui["emissive"] = _color(grid, "Glow color", Color.BLACK, func(c): _on_material_changed("emissive", c))
	mat_ui["emissiveIntensity"] = _num(grid, "Glow strength", 0.0, 20.0, 0.1, 1.0, func(v): _on_material_changed("emissiveIntensity", v))
	mat_ui["opacity"] = _num(grid, "Opacity", 0.0, 1.0, 0.01, 1.0, func(v): _on_material_changed("opacity", v))

	var tex_row := VBoxContainer.new()
	mat_tex_label = Label.new()
	mat_tex_label.clip_text = true
	tex_row.add_child(mat_tex_label)
	var tb := HBoxContainer.new()
	tb.add_child(_button("Replace…", func(): tex_dialog.popup_centered_ratio(0.7)))
	tb.add_child(_button("Remove", func(): _set_texture_override("")))
	tb.add_child(_button("Original", func(): _clear_material_field("map")))
	tex_row.add_child(tb)
	_row(grid, "Texture", tex_row)

	grid.add_child(Control.new())
	grid.add_child(_button("Reset this material", _reset_material))
	var note := Label.new()
	note.text = "'All materials' changes every part of the model; pick one material to change only that part. Only the settings you change are saved."
	note.modulate = Color(1, 1, 1, 0.6)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	grid.add_child(Control.new())
	grid.add_child(note)


func _build_video_tab() -> void:
	var grid := _tab("Video")
	place_select = OptionButton.new()
	place_select.add_item("Lying on the picture / code")
	place_select.add_item("Standing upright on it")
	place_select.item_selected.connect(func(_i): _update_video_preview())
	_row(grid, "Placement", place_select)
	loop_check = CheckBox.new()
	loop_check.text = "Loop the video"
	loop_check.button_pressed = true
	_row(grid, "", loop_check)
	sound_check = CheckBox.new()
	sound_check.text = "Has sound (viewers tap “Sound on”)"
	_row(grid, "", sound_check)

	key_check = CheckBox.new()
	key_check.text = "Make the background colour transparent"
	_row(grid, "Green screen", key_check)
	chroma_ui["color"] = _color(grid, "Key colour", Color("#00ff00"), func(_c): key_check.button_pressed = true)
	chroma_ui["similarity"] = _num(grid, "Similarity", 0.0, 1.0, 0.01, 0.4, func(_v): pass)
	chroma_ui["smoothness"] = _num(grid, "Edge softness", 0.0, 0.5, 0.005, 0.08, func(_v): pass)
	chroma_ui["spill"] = _num(grid, "Spill removal", 0.0, 0.5, 0.005, 0.1, func(_v): pass)
	grid.add_child(Control.new())
	grid.add_child(_button("Open live preview in browser", _open_video_preview))
	var note := Label.new()
	note.text = "Godot can't play videos, so the live preview opens in your web browser and updates as you change settings here. " \
		+ "Click the green background in the preview to pick the key colour. Raise Similarity until the background disappears; " \
		+ "raise Edge softness for smoother edges; Spill removal takes the green tint off hair and edges."
	note.modulate = Color(1, 1, 1, 0.6)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	grid.add_child(Control.new())
	grid.add_child(note)


func _chroma_values() -> Dictionary:
	return {
		"enabled": key_check.button_pressed,
		"color": _hex(chroma_ui["color"].color),
		"similarity": snappedf(chroma_ui["similarity"].value, 0.001),
		"smoothness": snappedf(chroma_ui["smoothness"].value, 0.001),
		"spill": snappedf(chroma_ui["spill"].value, 0.001),
	}


func _set_content_type(t: String, refresh_preview: bool) -> void:
	content_type = t
	content_select.select(1 if t == "video" else 0)
	for c in model_rows:
		c.visible = t == "model"
	for c in video_rows:
		c.visible = t == "video"
	tabs.set_tab_hidden(TAB_VIDEO, t != "video")
	tabs.set_tab_hidden(TAB_MATERIAL, t == "video")
	tabs.set_tab_hidden(TAB_LIGHTING, t == "video")   # videos are shown as filmed, without 3D lighting
	if tabs.is_tab_hidden(tabs.current_tab):
		tabs.current_tab = TAB_CONTENT
	_sync_prop_strip()
	if not refresh_preview:
		return
	if t == "video":
		_update_video_preview()
	elif picked_path != "":
		_show_model_bytes(FileAccess.get_file_as_bytes(picked_path), picked_path.get_extension().to_lower(), picked_path.get_base_dir())
	elif selected_key != "" and str(models.get(selected_key, {}).get("type", "")) != "video":
		_preview_remote(models[selected_key])
	else:
		_clear_preview()


func _build_dialogs() -> void:
	video_dialog = FileDialog.new()
	video_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	video_dialog.access = FileDialog.ACCESS_FILESYSTEM
	video_dialog.filters = PackedStringArray(["*.mp4, *.webm, *.mov, *.m4v ; Videos"])
	video_dialog.use_native_dialog = true
	video_dialog.title = "Choose a video"
	video_dialog.file_selected.connect(_on_video_picked)
	add_child(video_dialog)

	target_dialog = FileDialog.new()
	target_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	target_dialog.access = FileDialog.ACCESS_FILESYSTEM
	target_dialog.filters = PackedStringArray(["*.jpg, *.jpeg, *.png, *.webp ; Images"])
	target_dialog.use_native_dialog = true
	target_dialog.title = "Choose the trigger picture"
	target_dialog.file_selected.connect(_on_target_picked)
	add_child(target_dialog)

	file_dialog = FileDialog.new()
	file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	file_dialog.filters = PackedStringArray(["*.glb, *.fbx ; 3D models", "*.glb ; glTF binary", "*.fbx ; FBX"])
	file_dialog.use_native_dialog = true
	file_dialog.title = "Choose a 3D model"
	file_dialog.file_selected.connect(_on_file_picked)
	add_child(file_dialog)

	tex_dialog = FileDialog.new()
	tex_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	tex_dialog.access = FileDialog.ACCESS_FILESYSTEM
	tex_dialog.filters = PackedStringArray(["*.png, *.jpg, *.jpeg, *.webp ; Images"])
	tex_dialog.use_native_dialog = true
	tex_dialog.title = "Choose a texture image"
	tex_dialog.file_selected.connect(_on_texture_picked)
	add_child(tex_dialog)

	done_dialog = AcceptDialog.new()
	done_dialog.title = "Upload successful"
	done_qr_btn = done_dialog.add_button("Show QR code", true, "qr")
	done_dialog.custom_action.connect(func(action):
		if action == "qr":
			done_dialog.hide()
			_on_show_qr()
	)
	add_child(done_dialog)

	rename_dialog = ConfirmationDialog.new()
	rename_dialog.title = "Rename"
	rename_dialog.ok_button_text = "Rename"
	var rbox := VBoxContainer.new()
	rbox.custom_minimum_size = Vector2(380, 0)
	var rlbl := Label.new()
	rlbl.text = "New name (the QR key stays the same, so printed codes keep working):"
	rlbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rbox.add_child(rlbl)
	rename_edit = LineEdit.new()
	rename_edit.text_submitted.connect(func(_t):
		rename_dialog.hide()
		_rename_confirmed()
	)
	rbox.add_child(rename_edit)
	rename_dialog.add_child(rbox)
	rename_dialog.confirmed.connect(_rename_confirmed)
	add_child(rename_dialog)

	confirm_delete = ConfirmationDialog.new()
	confirm_delete.title = "Delete model"
	confirm_delete.dialog_text = "Remove this model from the website? Its printed QR codes will stop showing anything."
	confirm_delete.confirmed.connect(_on_delete)
	add_child(confirm_delete)

	settings_dialog = ConfirmationDialog.new()
	settings_dialog.title = "Settings"
	settings_dialog.ok_button_text = "Save"
	var sbox := VBoxContainer.new()
	sbox.custom_minimum_size = Vector2(560, 0)
	var sgrid := GridContainer.new()
	sgrid.columns = 2
	sbox.add_child(sgrid)
	s_owner = LineEdit.new()
	_row(sgrid, "GitHub owner", s_owner)
	s_repo = LineEdit.new()
	_row(sgrid, "Repository", s_repo)
	s_branch = LineEdit.new()
	_row(sgrid, "Branch", s_branch)
	s_token = LineEdit.new()
	s_token.secret = true
	s_token.placeholder_text = "github_pat_…"
	_row(sgrid, "Access token", s_token)
	s_site = LineEdit.new()
	_row(sgrid, "Website URL", s_site)
	ui_scale_select = OptionButton.new()
	for s in UI_SCALES:
		ui_scale_select.add_item("Automatic" if s == 0.0 else "%d%%" % int(round(s * 100.0)))
	ui_scale_select.item_selected.connect(func(i):
		ui_scale_pref = UI_SCALES[i]
		_save_ui_scale()
	)
	_row(sgrid, "Interface size", ui_scale_select)
	var help := Label.new()
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.custom_minimum_size.x = 540
	help.modulate = Color(1, 1, 1, 0.7)
	help.text = "Create the token at GitHub → Settings → Developer settings → Fine-grained tokens. " \
		+ "Repository access: only this repository. Permissions: Contents → Read and write. " \
		+ "The token is saved only on this PC."
	sbox.add_child(help)
	sbox.add_child(_button("Open GitHub token page",
		func(): OS.shell_open("https://github.com/settings/personal-access-tokens/new")))
	settings_dialog.add_child(sbox)
	settings_dialog.confirmed.connect(_on_settings_saved)
	add_child(settings_dialog)


# ---- small UI helpers ----

func _title(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", 15)
	return l


func _button(t: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = t
	b.pressed.connect(cb)
	return b


## Blender-style property row: dim, right-aligned label on the left, control on the right.
func _row(grid: GridContainer, label_text: String, control: Control) -> Label:
	var l := Label.new()
	l.text = label_text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.custom_minimum_size.x = 118
	l.add_theme_color_override("font_color", UiStyle.C_TEXT_DIM)
	grid.add_child(l)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(control)
	return l


## Blender-style number field (drag to change, click to type). cb(value) runs only on user changes.
func _num(grid: GridContainer, label_text: String, lo: float, hi: float, step: float, value: float, cb: Callable) -> Range:
	var f = BField.new()
	f.min_value = lo
	f.max_value = hi
	f.step = step
	f.allow_greater = true
	f.allow_lesser = true
	f.value = value
	f.value_changed.connect(func(v): cb.call(v))
	_row(grid, label_text, f)
	return f


func _set_num(field: Range, v: float) -> void:
	field.set_value_no_signal(v)
	field.queue_redraw()


func _color(grid: GridContainer, label_text: String, value: Color, cb: Callable) -> ColorPickerButton:
	var b := ColorPickerButton.new()
	b.color = value
	b.edit_alpha = false
	b.custom_minimum_size = Vector2(80, 24)
	b.color_changed.connect(func(c): cb.call(c))
	_row(grid, label_text, b)
	return b


func _hex(c: Color) -> String:
	return "#" + c.to_html(false)


func _set_status(t: String, is_error: bool = false) -> void:
	status_label.text = t
	status_label.tooltip_text = t
	status_label.add_theme_color_override("font_color", Color("ff8a80") if is_error else UiStyle.C_TEXT)
	# the full message also pops up briefly at the bottom of the viewport (the status bar is one line)
	if toast != null:
		toast_gen += 1
		var gen := toast_gen
		toast_label.text = t
		toast_label.add_theme_color_override("font_color", Color("ff9a90") if is_error else UiStyle.C_TEXT)
		toast.visible = true
		await get_tree().create_timer(10.0 if is_error else 5.0).timeout
		if gen == toast_gen:
			toast.visible = false


func _set_busy(on: bool) -> void:
	busy = on
	upload_btn.disabled = on
	if on:
		qr_btn.disabled = true
		delete_btn.disabled = true
	else:
		_update_buttons()


func _update_buttons() -> void:
	delete_btn.disabled = busy or selected_key == ""
	qr_btn.disabled = busy or selected_key == ""


# =====================================================================
# Settings
# =====================================================================

func _load_settings() -> void:
	settings.load(SETTINGS_PATH)
	gh.repo_owner = settings.get_value("github", "owner", DEFAULT_OWNER)
	gh.repo = settings.get_value("github", "repo", DEFAULT_REPO)
	gh.branch = settings.get_value("github", "branch", "main")
	gh.token = settings.get_value("github", "token", "")
	site_url = _with_slash(settings.get_value("site", "url", DEFAULT_SITE))
	ui_scale_pref = float(settings.get_value("ui", "scale", 0.0))
	_apply_ui_scale()
	snap_select.select(clampi(int(settings.get_value("ui", "snap", 1)), 0, snap_select.item_count - 1))
	_on_snap_changed()


# ---- interface size (bigger screens) ----

## Interface size that suits the screen: follows Windows display scaling (DPI) and screen resolution.
func _auto_ui_scale() -> float:
	var screen := DisplayServer.window_get_current_screen()
	var dpi_scale := DisplayServer.screen_get_dpi(screen) / 96.0
	var size_scale := DisplayServer.screen_get_size(screen).y / 1080.0
	var s := maxf(maxf(dpi_scale, size_scale), DisplayServer.screen_get_scale(screen))
	return clampf(snappedf(s, 0.125), 1.0, 3.0)


func _apply_ui_scale() -> void:
	var s := ui_scale_pref if ui_scale_pref > 0.0 else _auto_ui_scale()
	get_window().content_scale_factor = s
	_resize_preview()
	if ui_scale_select != null:
		ui_scale_select.set_item_text(0, "Automatic (%d%%)" % int(round(_auto_ui_scale() * 100.0)))
		var idx := UI_SCALES.find(ui_scale_pref)
		ui_scale_select.select(idx if idx >= 0 else 0)


func _save_ui_scale() -> void:
	_apply_ui_scale()
	settings.set_value("ui", "scale", ui_scale_pref)
	settings.save(SETTINGS_PATH)
	_set_status("Interface size: %d%% (Ctrl + / Ctrl − to change, Ctrl 0 for automatic)." % int(round(get_window().content_scale_factor * 100.0)))


## Step to the next bigger/smaller size in the Interface size list.
func _step_ui_scale(direction: int) -> void:
	var cur := get_window().content_scale_factor
	var sizes := UI_SCALES.slice(1)   # without "automatic"
	var pick: float = sizes[0] if direction < 0 else sizes[sizes.size() - 1]
	if direction > 0:
		for s in sizes:
			if s > cur + 0.01:
				pick = s
				break
	else:
		for i in range(sizes.size() - 1, -1, -1):
			if sizes[i] < cur - 0.01:
				pick = sizes[i]
				break
	ui_scale_pref = pick
	_save_ui_scale()


## Ctrl + / Ctrl − / Ctrl 0 change the interface size, like zoom in a browser.
func _shortcut_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or not k.ctrl_pressed:
		return
	match k.keycode:
		KEY_EQUAL, KEY_PLUS, KEY_KP_ADD:
			_step_ui_scale(1)
		KEY_MINUS, KEY_KP_SUBTRACT:
			_step_ui_scale(-1)
		KEY_0, KEY_KP_0:
			ui_scale_pref = 0.0
			_save_ui_scale()
		KEY_Z:
			if k.shift_pressed:
				_redo()
			else:
				_undo()
		KEY_Y:
			_redo()
		KEY_S:
			_on_upload()
		KEY_N:
			_new_model()
		KEY_O:
			file_dialog.popup_centered_ratio(0.7)
		KEY_Q:
			get_tree().quit()
		_:
			return
	get_viewport().set_input_as_handled()


## Keep the off-screen 3D render at the preview box's real pixel size.
func _resize_preview() -> void:
	if preview_box == null or viewport == null:
		return
	var px := preview_box.size * get_window().content_scale_factor
	viewport.size = Vector2i(maxi(16, int(px.x)), maxi(16, int(px.y)))


func _open_settings() -> void:
	s_owner.text = gh.repo_owner
	s_repo.text = gh.repo
	s_branch.text = gh.branch
	s_token.text = gh.token
	s_site.text = site_url
	settings_dialog.popup_centered()


func _on_settings_saved() -> void:
	gh.repo_owner = s_owner.text.strip_edges()
	gh.repo = s_repo.text.strip_edges()
	gh.branch = s_branch.text.strip_edges() if s_branch.text.strip_edges() != "" else "main"
	gh.token = s_token.text.strip_edges()
	site_url = _with_slash(s_site.text.strip_edges())
	settings.set_value("github", "owner", gh.repo_owner)
	settings.set_value("github", "repo", gh.repo)
	settings.set_value("github", "branch", gh.branch)
	settings.set_value("github", "token", gh.token)
	settings.set_value("site", "url", site_url)
	settings.save(SETTINGS_PATH)
	_set_busy(true)
	_set_status("Checking access to %s/%s…" % [gh.repo_owner, gh.repo])
	var r: Dictionary = await gh.check_access()
	_set_busy(false)
	if not r["ok"]:
		_set_status(r["error"], true)
		return
	_set_status("Connected to %s/%s." % [gh.repo_owner, gh.repo])
	_refresh()


func _with_slash(url: String) -> String:
	return url if url.ends_with("/") else url + "/"


# =====================================================================
# Model list / form
# =====================================================================

func _refresh() -> void:
	if busy or gh.token == "":
		return
	_set_busy(true)
	_set_status("Loading model list…")
	var r: Dictionary = await gh.get_file("models.json")
	_set_busy(false)
	if not r["ok"]:
		_set_status("Could not load models.json: " + r["error"], true)
		return
	var cfg = JSON.parse_string((r["content"] as PackedByteArray).get_string_from_utf8())
	if not (cfg is Dictionary):
		_set_status("models.json in the repo is not valid JSON.", true)
		return
	models = cfg.get("models", {})
	model_list.clear()
	var keys := models.keys()
	keys.sort()
	for key in keys:
		var entry: Dictionary = models[key]
		var idx := model_list.add_item("%s   (%s)" % [entry.get("name", key), key],
			UiStyle.icon("film" if str(entry.get("type", "")) == "video" else "cube"))
		model_list.set_item_metadata(idx, key)
		if key == selected_key:
			model_list.select(idx)
	_set_status("%d model(s) on the website." % models.size())


func _new_model() -> void:
	selected_key = ""
	picked_path = ""
	key_touched = false
	model_list.deselect_all()
	form_title.text = "New content"
	file_label.text = "No file chosen – click Choose file… or drop a .glb/.fbx here"
	name_edit.text = ""
	key_edit.text = ""
	anim_edit.text = ""
	upload_btn.text = "Upload to website"
	_load_entry_to_ui({})
	_clear_preview()
	_update_buttons()


func _on_list_selected(index: int) -> void:
	var key: String = model_list.get_item_metadata(index)
	var entry: Dictionary = models.get(key, {})
	selected_key = key
	picked_path = ""
	key_touched = true
	form_title.text = "Edit: " + str(entry.get("name", key))
	file_label.text = str(entry.get("file", ""))
	name_edit.text = str(entry.get("name", ""))
	key_edit.text = key
	anim_edit.text = str(entry.get("animation", "")).trim_suffix(".0") if entry.has("animation") else ""
	upload_btn.text = "Save changes"
	_load_entry_to_ui(entry)
	_update_buttons()
	_preview_remote(entry)


## Put an entry's transform / lighting / material settings into the inspector.
func _load_entry_to_ui(entry: Dictionary) -> void:
	# transform (older entries used rotationY / offsetY)
	var pos: Array = entry.get("position", [0.0, entry.get("offsetY", 0.0), 0.0])
	var rot: Array = entry.get("rotation", [0.0, entry.get("rotationY", 0.0), 0.0])
	var sc = entry.get("scale", 1.0)
	var sca: Array = sc if sc is Array else [sc, sc, sc]
	for i in 3:
		_set_num(pos_spins[i], float(pos[i]))
		_set_num(rot_spins[i], float(rot[i]))
		_set_num(scale_spins[i], float(sca[i]))
	scale_lock.set_pressed_no_signal(not (sc is Array) or (sca[0] == sca[1] and sca[1] == sca[2]))
	_apply_transform()
	_clear_history()

	# lighting
	var lighting: Dictionary = entry.get("lighting", {})
	light_dirty = not lighting.is_empty()
	var L := DEFAULT_LIGHTING.duplicate()
	L.merge(lighting, true)
	_put_lighting_ui(L)

	# materials
	mat_overrides = (entry.get("materials", {}) as Dictionary).duplicate(true)
	_rebuild_material_list()

	# video settings
	picked_video = ""
	var is_video := str(entry.get("type", "")) == "video"
	video_label.text = str(entry.get("video", "")) if is_video and entry.has("video") \
		else "No video chosen – click Choose video… or drop an .mp4 here"
	place_select.select(1 if str(entry.get("videoPlacement", "flat")) == "upright" else 0)
	loop_check.set_pressed_no_signal(bool(entry.get("loop", true)))
	sound_check.set_pressed_no_signal(bool(entry.get("sound", false)))
	var ck := DEFAULT_CHROMA.duplicate()
	ck.merge(entry.get("chromaKey", {}), true)
	key_check.set_pressed_no_signal(bool(ck["enabled"]))
	chroma_ui["color"].color = Color(str(ck["color"]))
	_set_num(chroma_ui["similarity"], float(ck["similarity"]))
	_set_num(chroma_ui["smoothness"], float(ck["smoothness"]))
	_set_num(chroma_ui["spill"], float(ck["spill"]))

	# trigger picture
	picked_target = ""
	target_removed = false
	target_tex = null
	target_thumb.texture = null
	target_thumb.visible = false
	var tgt := str(entry.get("target", ""))
	target_label.text = tgt if tgt != "" else "None – shown by its QR code only"
	_update_ground()
	if tgt != "":
		_load_remote_target(tgt)
	qr_check.set_pressed_no_signal(str(entry.get("trigger", "")) != "picture")
	_update_qr_check()

	_set_content_type("video" if is_video else "model", false)


func _on_name_changed(t: String) -> void:
	if not key_touched:
		key_edit.text = _slug(t)


## "Rồng Vàng" -> "rong-vang"
func _slug(s: String) -> String:
	const GROUPS := {
		"a": "àáạảãâầấậẩẫăằắặẳẵ", "e": "èéẹẻẽêềếệểễ", "i": "ìíịỉĩ", "o": "òóọỏõôồốộổỗơờớợởỡ",
		"u": "ùúụủũưừứựửữ", "y": "ỳýỵỷỹ", "d": "đ",
	}
	var out := ""
	for ch in s.to_lower():
		var c: String = ch
		for base in GROUPS:
			if GROUPS[base].contains(c):
				c = base
				break
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9"):
			out += c
		elif out != "" and not out.ends_with("-"):
			out += "-"
	return out.trim_suffix("-")


## Keep the QR key valid while typing: "Tara Test" -> "tara-test" (lowercase, no spaces, no accents).
func _on_key_typed(t: String) -> void:
	key_touched = true
	var clean := _clean_key(t)
	if clean != t:
		var caret := key_edit.caret_column
		key_edit.text = clean
		key_edit.caret_column = mini(caret, clean.length())


func _clean_key(s: String) -> String:
	var out := ""
	for ch in _slug_chars(s.to_lower()):
		var c: String = ch
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "-" or c == "_":
			out += c
		elif c == " ":
			out += "-"
	return out


## Replace Vietnamese accented letters with plain ones ("ồ" -> "o", "đ" -> "d").
func _slug_chars(s: String) -> String:
	const GROUPS := {
		"a": "àáạảãâầấậẩẫăằắặẳẵ", "e": "èéẹẻẽêềếệểễ", "i": "ìíịỉĩ", "o": "òóọỏõôồốộổỗơờớợởỡ",
		"u": "ùúụủũưừứựửữ", "y": "ỳýỵỷỹ", "d": "đ",
	}
	var out := ""
	for ch in s:
		var c: String = ch
		for base in GROUPS:
			if GROUPS[base].contains(c):
				c = base
				break
		out += c
	return out


func _valid_key(key: String) -> bool:
	var re := RegEx.create_from_string("^[a-z0-9_-]+$")
	return re.search(key) != null


# =====================================================================
# Loading local files (dialog or drag & drop)
# =====================================================================

func _on_files_dropped(files: PackedStringArray) -> void:
	for f in files:
		var ext := f.get_extension().to_lower()
		if ext in MODEL_EXTS:
			_on_file_picked(f)
		elif ext in VIDEO_EXTS:
			_on_video_picked(f)
		elif ext in IMAGE_EXTS:
			# on the Material tab an image is a texture; anywhere else it's the trigger picture
			if tabs.current_tab == TAB_MATERIAL and content_type == "model":
				_on_texture_picked(f)
			else:
				_on_target_picked(f)
		else:
			_set_status("Can't use '%s' – drop a .glb/.fbx model, an .mp4 video or a .jpg/.png picture." % f.get_file(), true)


func _on_file_picked(path: String) -> void:
	if not FileAccess.file_exists(path):
		_set_status("File not found: " + path, true)
		return
	picked_path = path
	file_label.text = path
	_set_content_type("model", false)
	if name_edit.text.strip_edges() == "":
		name_edit.text = path.get_file().get_basename().capitalize()
		_on_name_changed(name_edit.text)
	var mb := FileAccess.get_file_as_bytes(path).size() / 1048576.0
	_set_status("Loaded %s (%.1f MB) from this PC. Adjust it, then upload." % [path.get_file(), mb], mb > MAX_UPLOAD_MB)
	# a new model has different materials: keep only the "all materials" settings
	var keep: Dictionary = mat_overrides.get(ALL_MATS, {})
	mat_overrides = {}
	if not keep.is_empty():
		mat_overrides[ALL_MATS] = keep
	_show_model_bytes(FileAccess.get_file_as_bytes(path), path.get_extension().to_lower(), path.get_base_dir())


func _on_video_picked(path: String) -> void:
	if not FileAccess.file_exists(path):
		_set_status("File not found: " + path, true)
		return
	picked_video = path
	video_label.text = path
	_set_content_type("video", true)
	if name_edit.text.strip_edges() == "":
		name_edit.text = path.get_file().get_basename().capitalize()
		_on_name_changed(name_edit.text)
	var f := FileAccess.open(path, FileAccess.READ)
	var mb := (f.get_length() if f else 0) / 1048576.0
	if mb > MAX_UPLOAD_MB:
		_set_status("%s is %.0f MB – too big to upload (max %d MB). Export it at 720p or lower quality first." % [path.get_file(), mb, int(MAX_UPLOAD_MB)], true)
	else:
		_set_status("Video %s (%.1f MB) selected. Open the live preview (Video tab) to check it and set up the green screen." % [path.get_file(), mb], mb > 30.0)


func _on_target_picked(path: String) -> void:
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		_set_status("Couldn't read the picture " + path.get_file(), true)
		return
	picked_target = path
	target_removed = false
	var hint := _target_quality_hint(img)
	img.generate_mipmaps()
	target_tex = ImageTexture.create_from_image(img)
	target_label.text = path.get_file()
	target_thumb.texture = target_tex
	target_thumb.visible = true
	_update_ground()
	_update_qr_check()
	_set_status("Trigger picture: %s. %s" % [path.get_file(), hint], hint.begins_with("Warning"))


func _remove_target() -> void:
	picked_target = ""
	target_tex = null
	target_removed = str(models.get(selected_key, {}).get("target", "")) != ""
	target_label.text = "None – shown by its QR code only"
	target_thumb.texture = null
	target_thumb.visible = false
	_update_ground()
	_update_qr_check()


## "Picture only" needs a trigger picture; without one the QR option stays on.
func _update_qr_check() -> void:
	var has_target := picked_target != "" or (not target_removed and str(models.get(selected_key, {}).get("target", "")) != "")
	qr_check.disabled = not has_target
	if not has_target:
		qr_check.set_pressed_no_signal(true)


## Rough check of how recognisable a picture is: phones need detail and contrast to find it.
func _target_quality_hint(src: Image) -> String:
	var img := src.duplicate() as Image
	img.convert(Image.FORMAT_L8)
	var w := 160
	var h := maxi(16, int(160.0 * img.get_height() / img.get_width()))
	img.resize(w, h, Image.INTERPOLATE_BILINEAR)
	var edges := 0
	for y in range(1, h - 1):
		for x in range(1, w - 1):
			var gx := absf(img.get_pixel(x + 1, y).r - img.get_pixel(x - 1, y).r)
			var gy := absf(img.get_pixel(x, y + 1).r - img.get_pixel(x, y - 1).r)
			if gx + gy > 0.12:
				edges += 1
	var ratio := float(edges) / float((w - 2) * (h - 2))
	if ratio < 0.04:
		return "Warning: this picture has very little detail, so phones may not recognise it. Choose a busier, high-contrast picture."
	if ratio < 0.09:
		return "It has a moderate amount of detail – recognition should work if the picture is printed large and well lit."
	return "Plenty of detail – good for recognition."


func _load_remote_target(path: String) -> void:
	var key_at := selected_key
	var r: Dictionary
	if path.begins_with("http"):
		r = await gh.download(path)
	else:
		r = await gh.get_raw(path)
	if selected_key != key_at or picked_target != "" or target_removed or not r["ok"]:
		return
	var img := Image.new()
	var bytes: PackedByteArray = r["bytes"]
	var ext := path.get_extension().to_lower()
	var err := ERR_FILE_UNRECOGNIZED
	if ext == "png":
		err = img.load_png_from_buffer(bytes)
	elif ext == "jpg" or ext == "jpeg":
		err = img.load_jpg_from_buffer(bytes)
	elif ext == "webp":
		err = img.load_webp_from_buffer(bytes)
	if err != OK:
		return
	img.generate_mipmaps()
	target_tex = ImageTexture.create_from_image(img)
	target_thumb.texture = target_tex
	target_thumb.visible = true
	_update_ground()


# ---- browser video preview (served by preview_server.gd) ----

func _open_video_preview() -> void:
	if preview_server == null:
		preview_server = PreviewServer.new()
		preview_server.host = self
		add_child(preview_server)
	var port: int = preview_server.start()
	if port == 0:
		_set_status("Couldn't start the preview (no free local port).", true)
		return
	OS.shell_open("http://127.0.0.1:%d/" % port)
	_set_status("Live preview opened in your browser. Keep this app open – the preview follows your settings here.")


func _file_url(path: String) -> String:
	return path if path.begins_with("http") else site_url + path


func preview_settings() -> Dictionary:
	var entry: Dictionary = models.get(selected_key, {})
	var video_url := ""
	if picked_video != "":
		video_url = "/video"
	elif str(entry.get("video", "")) != "":
		video_url = _file_url(str(entry["video"]))
	var target_url := ""
	if picked_target != "":
		target_url = "/target"
	elif not target_removed and str(entry.get("target", "")) != "":
		target_url = _file_url(str(entry["target"]))
	return {
		"videoUrl": video_url,
		"targetUrl": target_url,
		"chromaKey": _chroma_values(),
		"placement": "upright" if place_select.selected == 1 else "flat",
		"loop": loop_check.button_pressed,
		"position": [pos_spins[0].value, pos_spins[1].value, pos_spins[2].value],
		"rotation": [rot_spins[0].value, rot_spins[1].value, rot_spins[2].value],
		"scale": [scale_spins[0].value, scale_spins[1].value, scale_spins[2].value],
	}


func preview_video_path() -> String:
	return picked_video


func preview_target_path() -> String:
	return picked_target


func on_preview_pick(color: String) -> void:
	chroma_ui["color"].color = Color(color)
	key_check.button_pressed = true
	tabs.current_tab = TAB_VIDEO
	_set_status("Key colour %s picked from the preview." % color)


func on_preview_info(w: float, h: float) -> void:
	if w > 0.0 and h > 0.0:
		video_aspect = h / w
		_update_video_preview()


## Godot can't decode the video, so its 3D preview shows a stand-in panel of the right shape.
func _update_video_preview() -> void:
	if content_type != "video":
		return
	for c in wrap.get_children():
		c.queue_free()
	model_root = null
	anim_player = null
	var panel := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(1, video_aspect)
	panel.mesh = quad
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = Color(0.13, 0.16, 0.24)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	panel.material_override = m
	var label := Label3D.new()
	label.text = "Video\n(open the live preview to see it)"
	label.font_size = 40
	label.pixel_size = 0.002
	label.position.z = 0.003
	panel.add_child(label)
	if place_select.selected == 1:
		panel.position.y = video_aspect / 2.0
	else:
		panel.rotation.x = -PI / 2.0
		panel.position.y = 0.004
	var holder := Node3D.new()
	holder.add_child(panel)
	wrap.add_child(holder)


func _update_ground() -> void:
	if ground_mesh == null:
		return
	if target_tex != null:
		var a := float(target_tex.get_height()) / float(target_tex.get_width())
		ground_mesh.size = Vector2(1, a)
		ground_mat.albedo_texture = target_tex
		ground_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		paper_mesh.size = Vector2(1.06, a + 0.06)
	else:
		ground_mesh.size = Vector2(1, 1)
		ground_mat.albedo_texture = fake_qr_tex
		ground_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		paper_mesh.size = Vector2(1.4, 1.4)


func _on_texture_picked(path: String) -> void:
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		_set_status("Couldn't read the image " + path.get_file(), true)
		return
	img.generate_mipmaps()
	tex_cache["local:" + path] = ImageTexture.create_from_image(img)
	_set_texture_override("local:" + path)


# =====================================================================
# Transform
# =====================================================================

func _on_transform_changed(_v: float) -> void:
	_note_edit()
	_apply_transform()


func _on_scale_changed(axis: int, v: float) -> void:
	_note_edit()
	if scale_lock.button_pressed:
		for i in 3:
			if i != axis:
				_set_num(scale_spins[i], v)
	_apply_transform()


# ---- transform undo / redo ----

func _snapshot() -> Dictionary:
	return {
		"pos": Vector3(pos_spins[0].value, pos_spins[1].value, pos_spins[2].value),
		"rot": Vector3(rot_spins[0].value, rot_spins[1].value, rot_spins[2].value),
		"scl": Vector3(scale_spins[0].value, scale_spins[1].value, scale_spins[2].value),
		"uniform": scale_lock.button_pressed,
	}


func _restore(s: Dictionary) -> void:
	var p: Vector3 = s["pos"]
	var r: Vector3 = s["rot"]
	var c: Vector3 = s["scl"]
	for i in 3:
		_set_num(pos_spins[i], p[i])
		_set_num(rot_spins[i], r[i])
		_set_num(scale_spins[i], c[i])
	scale_lock.set_pressed_no_signal(bool(s["uniform"]))
	_apply_transform()


## A slider / number edit: the first one of a burst opens an undo step, which closes 0.7 s later.
func _note_edit() -> void:
	_begin_change()
	edit_timer.start()


func _begin_change() -> void:
	if change_open:
		return
	change_open = true
	if last_committed.is_empty():
		last_committed = _snapshot()
	if undo_stack.is_empty() or undo_stack.back() != last_committed:
		undo_stack.append(last_committed)
		if undo_stack.size() > UNDO_LIMIT:
			undo_stack.pop_front()
	redo_stack.clear()
	_update_undo_buttons()


func _end_change() -> void:
	edit_timer.stop()
	change_open = false
	last_committed = _snapshot()
	# a change that ended where it started isn't worth an undo step
	if not undo_stack.is_empty() and undo_stack.back() == last_committed:
		undo_stack.pop_back()
	_update_undo_buttons()


func _undo() -> void:
	if gizmo_dragging:
		return
	if change_open:
		_end_change()
	if undo_stack.is_empty():
		_set_status("Nothing to undo.")
		return
	redo_stack.append(_snapshot())
	last_committed = undo_stack.pop_back()
	_restore(last_committed)
	_update_undo_buttons()
	_set_status("Undo (%d more step(s) available)." % undo_stack.size())


func _redo() -> void:
	if gizmo_dragging:
		return
	if change_open:
		_end_change()
	if redo_stack.is_empty():
		_set_status("Nothing to redo.")
		return
	undo_stack.append(_snapshot())
	if undo_stack.size() > UNDO_LIMIT:
		undo_stack.pop_front()
	last_committed = redo_stack.pop_back()
	_restore(last_committed)
	_update_undo_buttons()
	_set_status("Redo.")


func _clear_history() -> void:
	undo_stack.clear()
	redo_stack.clear()
	change_open = false
	if edit_timer != null:
		edit_timer.stop()
	last_committed = _snapshot()
	_update_undo_buttons()


func _update_undo_buttons() -> void:
	if undo_btn != null:
		undo_btn.disabled = undo_stack.is_empty()
		redo_btn.disabled = redo_stack.is_empty()


func _reset_transform() -> void:
	_begin_change()
	for i in 3:
		_set_num(pos_spins[i], 0.0)
		_set_num(rot_spins[i], 0.0)
		_set_num(scale_spins[i], 1.0)
	scale_lock.set_pressed_no_signal(true)
	_apply_transform()
	_end_change()


## Same as the website: wrap.position, wrap.rotation (XYZ order, degrees), wrap.scale.
func _apply_transform() -> void:
	var r := Vector3(deg_to_rad(rot_spins[0].value), deg_to_rad(rot_spins[1].value), deg_to_rad(rot_spins[2].value))
	var basis := Basis(Vector3.RIGHT, r.x) * Basis(Vector3.UP, r.y) * Basis(Vector3.BACK, r.z)
	basis = basis * Basis.from_scale(Vector3(scale_spins[0].value, scale_spins[1].value, scale_spins[2].value))
	wrap.transform = Transform3D(basis, Vector3(pos_spins[0].value, pos_spins[1].value, pos_spins[2].value))


# =====================================================================
# Lighting
# =====================================================================

func _put_lighting_ui(L: Dictionary) -> void:
	for k in light_ui:
		var c = light_ui[k]
		if c is ColorPickerButton:
			c.color = Color(str(L[k]))
		else:
			_set_num(c, float(L[k]))
	_apply_lighting()


func _lighting_values() -> Dictionary:
	var L := {}
	for k in light_ui:
		var c = light_ui[k]
		L[k] = _hex(c.color) if c is ColorPickerButton else snappedf(c.value, 0.001)
	return L


func _on_lighting_changed(_v) -> void:
	light_dirty = true
	_apply_lighting()


func _reset_lighting() -> void:
	light_dirty = false
	_put_lighting_ui(DEFAULT_LIGHTING)


func _apply_lighting() -> void:
	var L := _lighting_values()
	# The website uses a hemisphere light + a sun; these factors give a similar look in Godot.
	env.ambient_light_color = Color(str(L["ambientColor"]))
	# three.js divides light by π for diffuse surfaces; Godot doesn't, hence the 1/PI factors.
	# The studio environment adds roughly 0.8 of extra all-round light per unit of "Reflections".
	var env_amount := float(L.get("environment", 0.6))
	env.ambient_light_energy = float(L["ambient"]) / PI + env_amount * 0.8
	sky_mat.energy_multiplier = env_amount
	sun.light_color = Color(str(L["sunColor"]))
	sun.light_energy = float(L["sun"]) / PI
	var az := deg_to_rad(float(L["sunAzimuth"]))
	var el := deg_to_rad(float(L["sunElevation"]))
	var dir := Vector3(sin(az) * cos(el), sin(el), cos(az) * cos(el))
	var up := Vector3.UP if absf(dir.y) < 0.99 else Vector3.FORWARD
	sun.basis = Basis.looking_at(-dir, up)
	env.tonemap_exposure = float(L["exposure"])
	shadow_mat.albedo_color = Color(0, 0, 0, float(L["shadow"]))


# =====================================================================
# Materials
# =====================================================================

func _rebuild_material_list() -> void:
	var prev := _current_mat()
	mat_select.clear()
	mat_select.add_item("All materials")
	mat_select.set_item_metadata(0, ALL_MATS)
	var names := mat_refs.keys()
	names.sort()
	for nm in names:
		if nm == "":
			continue  # unnamed materials can only be changed through "All materials"
		mat_select.add_item(nm)
		mat_select.set_item_metadata(mat_select.item_count - 1, nm)
	for i in mat_select.item_count:
		if mat_select.get_item_metadata(i) == prev:
			mat_select.select(i)
	_apply_materials()
	_show_material_ui()


func _current_mat() -> String:
	if mat_select == null or mat_select.item_count == 0 or mat_select.selected < 0:
		return ALL_MATS
	return str(mat_select.get_item_metadata(mat_select.selected))


## Effective values (original + overrides) of the selected material, shown in the inspector.
func _show_material_ui() -> void:
	var nm := _current_mat()
	var orig: Dictionary = {}
	if mat_orig.has(nm):
		orig = mat_orig[nm]
	elif not mat_orig.is_empty():
		orig = mat_orig[mat_orig.keys()[0]]
	var base := {
		"color": _hex(orig.get("color", Color.WHITE)),
		"metalness": orig.get("metallic", 0.0),
		"roughness": orig.get("roughness", 1.0),
		"emissive": _hex(orig.get("emission", Color.BLACK)) if orig.get("emission_enabled", false) else "#000000",
		"emissiveIntensity": orig.get("emission_energy", 1.0),
		"opacity": (orig.get("color", Color.WHITE) as Color).a,
	}
	var ov := _merged_overrides(nm)
	for k in mat_ui:
		var v = ov.get(k, base[k])
		var c = mat_ui[k]
		if c is ColorPickerButton:
			c.color = Color(str(v))
		else:
			_set_num(c, float(v))
	var m := str(ov.get("map", "(original)"))
	if m == "":
		m = "(removed)"
	mat_tex_label.text = m.trim_prefix("local:").get_file() if m.begins_with("local:") else m


func _merged_overrides(nm: String) -> Dictionary:
	var ov := {}
	ov.merge(mat_overrides.get(ALL_MATS, {}), true)
	if nm != ALL_MATS:
		ov.merge(mat_overrides.get(nm, {}), true)
	return ov


func _on_material_changed(field: String, value) -> void:
	var nm := _current_mat()
	if not mat_overrides.has(nm):
		mat_overrides[nm] = {}
	mat_overrides[nm][field] = _hex(value) if value is Color else snappedf(value, 0.001)
	_apply_materials()


func _set_texture_override(map_value: String) -> void:
	var nm := _current_mat()
	if not mat_overrides.has(nm):
		mat_overrides[nm] = {}
	mat_overrides[nm]["map"] = map_value
	_apply_materials()
	_show_material_ui()
	if map_value.begins_with("local:"):
		_set_status("Texture loaded from this PC for '%s'. It's uploaded together with the model." % _mat_label(nm))


func _clear_material_field(field: String) -> void:
	var nm := _current_mat()
	if mat_overrides.has(nm):
		mat_overrides[nm].erase(field)
		if mat_overrides[nm].is_empty():
			mat_overrides.erase(nm)
	_apply_materials()
	_show_material_ui()


func _reset_material() -> void:
	mat_overrides.erase(_current_mat())
	_apply_materials()
	_show_material_ui()


func _mat_label(nm: String) -> String:
	return "all materials" if nm == ALL_MATS else nm


## Collect the model's materials, replacing each with an editable copy.
func _collect_materials(root: Node) -> void:
	mat_refs = {}
	mat_orig = {}
	var copies := {}   # original material -> copy (shared materials stay shared)
	for n in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null:
			continue
		for s in mi.mesh.get_surface_count():
			var m := mi.get_active_material(s)
			if not (m is BaseMaterial3D):
				continue
			if not copies.has(m):
				copies[m] = m.duplicate()
			var copy: BaseMaterial3D = copies[m]
			mi.set_surface_override_material(s, copy)
			var nm := str(m.resource_name)
			if not mat_refs.has(nm):
				mat_refs[nm] = []
				mat_orig[nm] = {
					"color": copy.albedo_color, "texture": copy.albedo_texture,
					"metallic": copy.metallic, "roughness": copy.roughness,
					"emission_enabled": copy.emission_enabled, "emission": copy.emission,
					"emission_energy": copy.emission_energy_multiplier, "transparency": copy.transparency,
				}
			if not mat_refs[nm].has(copy):
				mat_refs[nm].append(copy)


## Apply "all materials" + per-material overrides to the preview (same rules as the website).
func _apply_materials() -> void:
	for nm in mat_refs:
		var orig: Dictionary = mat_orig[nm]
		var ov := {}
		ov.merge(mat_overrides.get(ALL_MATS, {}), true)
		ov.merge(mat_overrides.get(nm, {}), true)
		for m in mat_refs[nm]:
			var mat := m as BaseMaterial3D
			var col: Color = orig["color"]
			if ov.has("color"):
				var c := Color(str(ov["color"]))
				col = Color(c.r, c.g, c.b, col.a)
			if ov.has("opacity"):
				col.a = float(ov["opacity"])
			mat.albedo_color = col
			mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA if col.a < 0.999 else orig["transparency"]
			mat.metallic = float(ov.get("metalness", orig["metallic"]))
			mat.roughness = float(ov.get("roughness", orig["roughness"]))
			if ov.has("emissive") or ov.has("emissiveIntensity"):
				mat.emission_enabled = true
				mat.emission = Color(str(ov["emissive"])) if ov.has("emissive") else orig["emission"]
			else:
				mat.emission_enabled = orig["emission_enabled"]
				mat.emission = orig["emission"]
			mat.emission_energy_multiplier = float(ov.get("emissiveIntensity", orig["emission_energy"]))
			if ov.has("map"):
				var mp := str(ov["map"])
				mat.albedo_texture = tex_cache.get(mp, orig["texture"]) if mp != "" else null
			else:
				mat.albedo_texture = orig["texture"]


## Download textures referenced by an entry so the preview shows them.
func _fetch_remote_textures() -> void:
	for nm in mat_overrides.keys():
		var mp := str(mat_overrides[nm].get("map", ""))
		if mp == "" or mp.begins_with("local:") or tex_cache.has(mp):
			continue
		var r: Dictionary
		if mp.begins_with("http"):
			r = await gh.download(mp)
		else:
			r = await gh.get_raw(mp)
		if not r["ok"]:
			continue
		var img := Image.new()
		var bytes: PackedByteArray = r["bytes"]
		var ext := mp.get_extension().to_lower()
		var err := ERR_FILE_UNRECOGNIZED
		if ext == "png":
			err = img.load_png_from_buffer(bytes)
		elif ext == "jpg" or ext == "jpeg":
			err = img.load_jpg_from_buffer(bytes)
		elif ext == "webp":
			err = img.load_webp_from_buffer(bytes)
		if err == OK:
			img.generate_mipmaps()
			tex_cache[mp] = ImageTexture.create_from_image(img)
	_apply_materials()


# =====================================================================
# Upload / save / delete
# =====================================================================

func _on_upload() -> void:
	if busy:
		return
	var key := _clean_key(key_edit.text.strip_edges())
	key_edit.text = key
	var display_name := name_edit.text.strip_edges()
	if display_name == "":
		display_name = key
	if not _valid_key(key):
		_set_status("Please enter a QR key (letters a–z, numbers, - or _).", true)
		return
	var existing: Dictionary = models.get(selected_key, {})
	if content_type == "model" and picked_path == "" and str(existing.get("file", "")) == "":
		_set_status("Choose a model file first.", true)
		return
	if content_type == "video" and picked_video == "" and str(existing.get("video", "")) == "":
		_set_status("Choose a video file first.", true)
		return
	if key != selected_key and models.has(key):
		_set_status("The key '%s' is already used by another model. Pick a different key." % key, true)
		return
	if gh.token == "":
		_open_settings()
		return

	_set_busy(true)
	var send_model := content_type == "model" and picked_path != ""
	var send_video := content_type == "video" and picked_video != ""
	var send_target := picked_target != ""
	var uploaded_file := send_model or send_video or send_target
	var tex_count := 0
	if content_type == "model":
		for nm in mat_overrides:
			if str(mat_overrides[nm].get("map", "")).begins_with("local:"):
				tex_count += 1
	_progress_start(int(send_model) + int(send_video) + int(send_target) + tex_count + 2)   # files + models.json + refresh
	var entry: Dictionary = (models.get(selected_key, {}) as Dictionary).duplicate(true)
	entry["name"] = display_name

	# 1) model file (only when a new one was chosen)
	if send_model:
		var bytes := FileAccess.get_file_as_bytes(picked_path)
		if bytes.is_empty():
			_fail("Could not read the file: " + picked_path)
			return
		var mb := bytes.size() / 1048576.0
		if mb > MAX_UPLOAD_MB:
			_fail("The file is %.0f MB – please keep models under %d MB so phones can load them." % [mb, int(MAX_UPLOAD_MB)])
			return
		var repo_path := "models/%s.%s" % [key, picked_path.get_extension().to_lower()]
		_set_status("Uploading %s (%.1f MB)… this can take a minute for big files." % [picked_path.get_file(), mb])
		var ok: bool = await _upload_file(repo_path, bytes, "Upload model '%s'" % key)
		if not ok:
			return
		entry["file"] = repo_path
		_progress_next()

	# 1b) video and trigger picture
	if send_video:
		var vbytes := FileAccess.get_file_as_bytes(picked_video)
		if vbytes.is_empty():
			_fail("Could not read the video: " + picked_video)
			return
		var vmb := vbytes.size() / 1048576.0
		if vmb > MAX_UPLOAD_MB:
			_fail("The video is %.0f MB – the limit is %d MB. Export it at 720p or lower quality, then try again." % [vmb, int(MAX_UPLOAD_MB)])
			return
		var vpath := "models/%s.%s" % [key, picked_video.get_extension().to_lower()]
		_set_status("Uploading video %s (%.1f MB)… this can take a few minutes." % [picked_video.get_file(), vmb])
		var vok: bool = await _upload_file(vpath, vbytes, "Upload video '%s'" % key)
		if not vok:
			return
		entry["video"] = vpath
		_progress_next()
	if send_target:
		var pbytes := FileAccess.get_file_as_bytes(picked_target)
		if pbytes.is_empty():
			_fail("Could not read the picture: " + picked_target)
			return
		var ppath := "models/%s-target.%s" % [key, picked_target.get_extension().to_lower()]
		_set_status("Uploading trigger picture %s…" % picked_target.get_file())
		var pok: bool = await _upload_file(ppath, pbytes, "Upload trigger picture for '%s'" % key)
		if not pok:
			return
		entry["target"] = ppath
		_progress_next()
	elif target_removed:
		entry.erase("target")
	if qr_check.button_pressed or not entry.has("target"):
		entry.erase("trigger")
	else:
		entry["trigger"] = "picture"     # picture only: the AR viewer ignores its QR code

	# 2) textures loaded from this PC (3D models only)
	for nm in (mat_overrides.keys() if content_type == "model" else []):
		var mp := str(mat_overrides[nm].get("map", ""))
		if not mp.begins_with("local:"):
			continue
		var local := mp.trim_prefix("local:")
		var tbytes := FileAccess.get_file_as_bytes(local)
		if tbytes.is_empty():
			_fail("Could not read the texture " + local)
			return
		var part := "all" if nm == ALL_MATS else _slug(str(nm))
		if part == "":
			part = "mat"
		var tpath := "models/%s-%s.%s" % [key, part, local.get_extension().to_lower()]
		_set_status("Uploading texture %s…" % local.get_file())
		var tok: bool = await _upload_file(tpath, tbytes, "Upload texture for '%s'" % key)
		if not tok:
			return
		tex_cache[tpath] = tex_cache.get(mp)
		mat_overrides[nm]["map"] = tpath
		_progress_next()

	# 3) settings used by the website
	var uniform: bool = scale_lock.button_pressed
	entry["scale"] = snappedf(scale_spins[0].value, 0.001) if uniform else \
		[snappedf(scale_spins[0].value, 0.001), snappedf(scale_spins[1].value, 0.001), snappedf(scale_spins[2].value, 0.001)]
	entry["position"] = [snappedf(pos_spins[0].value, 0.001), snappedf(pos_spins[1].value, 0.001), snappedf(pos_spins[2].value, 0.001)]
	entry["rotation"] = [snappedf(rot_spins[0].value, 0.01), snappedf(rot_spins[1].value, 0.01), snappedf(rot_spins[2].value, 0.01)]
	entry.erase("rotationY")
	entry.erase("offsetY")
	if light_dirty:
		entry["lighting"] = _lighting_values()
	else:
		entry.erase("lighting")
	var mats := {}
	for nm in mat_overrides:
		if not (mat_overrides[nm] as Dictionary).is_empty():
			mats[nm] = mat_overrides[nm]
	if mats.is_empty():
		entry.erase("materials")
	else:
		entry["materials"] = mats
	var anim := anim_edit.text.strip_edges()
	if anim == "":
		entry.erase("animation")
	elif anim.is_valid_int():
		entry["animation"] = anim.to_int()
	else:
		entry["animation"] = anim

	# 3b) content-type specific fields
	if content_type == "video":
		entry["type"] = "video"
		for f in ["file", "materials", "animation", "lighting"]:
			entry.erase(f)
		entry["chromaKey"] = _chroma_values()
		entry["videoPlacement"] = "upright" if place_select.selected == 1 else "flat"
		entry["loop"] = loop_check.button_pressed
		entry["sound"] = sound_check.button_pressed
	else:
		for f in ["type", "video", "chromaKey", "videoPlacement", "loop", "sound"]:
			entry.erase(f)

	# 4) models.json (retry once if it changed meanwhile)
	_set_status("Linking '%s' to its QR code…" % key)
	for attempt in 4:
		var mj: Dictionary = await gh.get_file("models.json")
		if not mj["ok"]:
			_fail("Could not read models.json: " + mj["error"])
			return
		var cfg = JSON.parse_string((mj["content"] as PackedByteArray).get_string_from_utf8())
		if not (cfg is Dictionary):
			_fail("models.json in the repo is not valid JSON.")
			return
		if not cfg.has("models") or not (cfg["models"] is Dictionary):
			cfg["models"] = {}
		if selected_key != "" and selected_key != key:
			cfg["models"].erase(selected_key)
		cfg["models"][key] = entry
		var json_text := JSON.stringify(cfg, "  ", false) + "\n"
		var put: Dictionary = await gh.put_file("models.json", json_text.to_utf8_buffer(),
			"Add/update model '%s'" % key, mj["sha"])
		if put["ok"]:
			break
		if put["code"] != 409 or attempt == 3:
			_fail("Could not update models.json: " + put["error"])
			return
		await get_tree().create_timer(1.5 * (attempt + 1)).timeout

	_progress_next()
	selected_key = key
	picked_path = ""
	picked_video = ""
	picked_target = ""
	target_removed = false
	if entry.has("video"):
		video_label.text = str(entry["video"])
	target_label.text = str(entry.get("target", "None – shown by its QR code only"))
	form_title.text = "Edit: " + display_name
	upload_btn.text = "Save changes"
	file_label.text = str(entry.get("file", ""))
	_set_busy(false)
	_set_status("Refreshing the model list…")
	await _refresh()
	_show_material_ui()
	_progress_finish()
	_set_status("Done! '%s' is saved. The website updates in about 1 minute. Click 'Show QR' to print its code." % display_name)
	_notify("Upload successful" if uploaded_file else "Saved successfully",
		("Uploaded successfully!\n\n" if uploaded_file else "Changes saved successfully!\n\n") \
		+ "'%s' (QR key: %s) will appear on the website in about 1 minute." % [display_name, key])


## Create or overwrite a file in the repo. Shows the error and returns false on failure.
## GitHub answers 409 when the repo changed at the same moment (another save); then we simply retry.
func _upload_file(repo_path: String, bytes: PackedByteArray, message: String) -> bool:
	var up: Dictionary = {}
	for attempt in 4:
		var existing: Dictionary = await gh.get_file(repo_path)
		var sha: String = existing["sha"] if existing["ok"] else ""
		up = await gh.put_file(repo_path, bytes, message, sha)
		if up["ok"]:
			return true
		if up["code"] != 409 and up["code"] != 422:
			break
		await get_tree().create_timer(1.5 * (attempt + 1)).timeout
	_fail("Upload of %s failed: %s" % [repo_path.get_file(), up["error"]])
	return false


func _on_delete() -> void:
	if busy or selected_key == "":
		return
	var key := selected_key
	_set_busy(true)
	_progress_start(3)
	_set_status("Removing '%s'…" % key)
	var mj: Dictionary = await gh.get_file("models.json")
	if not mj["ok"]:
		_fail("Could not read models.json: " + mj["error"])
		return
	var cfg = JSON.parse_string((mj["content"] as PackedByteArray).get_string_from_utf8())
	if not (cfg is Dictionary) or not cfg.has("models"):
		_fail("models.json in the repo is not valid JSON.")
		return
	_progress_next()
	var old_entry: Dictionary = cfg["models"].get(key, {})
	cfg["models"].erase(key)
	var put: Dictionary = await gh.put_file("models.json", (JSON.stringify(cfg, "  ", false) + "\n").to_utf8_buffer(),
		"Remove model '%s'" % key, mj["sha"])
	if not put["ok"]:
		_fail("Could not update models.json: " + put["error"])
		return
	# delete the model file and its textures if they live in the repo and nothing else uses them
	_progress_next()
	var files := [str(old_entry.get("file", "")), str(old_entry.get("video", "")), str(old_entry.get("target", ""))]
	var mats: Dictionary = old_entry.get("materials", {})
	for nm in mats:
		files.append(str(mats[nm].get("map", "")))
	var used := JSON.stringify(cfg)
	for f in files:
		if f.begins_with("models/") and not used.contains("\"" + f + "\""):
			var info: Dictionary = await gh.get_file(f)
			if info["ok"] and info["sha"] != "":
				await gh.delete_file(f, "Delete file of model '%s'" % key, info["sha"])
	_set_busy(false)
	_new_model()
	await _refresh()
	_progress_finish()
	_set_status("'%s' was removed from the website." % key)
	_notify("Deleted", "'%s' was removed from the website. Its printed QR codes will now show nothing." % key, false)


# ---- outliner: right-click menu, rename ----

func _on_list_clicked(index: int, at_position: Vector2, mouse_button: int) -> void:
	if mouse_button != MOUSE_BUTTON_RIGHT:
		return
	model_list.select(index)
	if str(model_list.get_item_metadata(index)) != selected_key:
		_on_list_selected(index)
	list_menu.set_item_disabled(list_menu.get_item_index(0), busy)
	list_menu.set_item_disabled(list_menu.get_item_index(2), busy)
	var p := model_list.get_screen_transform() * at_position
	list_menu.popup(Rect2i(Vector2i(p), Vector2i.ZERO))


func _rename_selected() -> void:
	if selected_key == "" or busy:
		return
	rename_edit.text = str(models.get(selected_key, {}).get("name", selected_key))
	rename_dialog.title = "Rename “%s”" % rename_edit.text
	rename_dialog.popup_centered()
	rename_edit.grab_focus()
	rename_edit.select_all()


func _rename_confirmed() -> void:
	var key := selected_key
	var new_name := rename_edit.text.strip_edges()
	if key == "" or new_name == "" or busy:
		return
	if new_name == str(models.get(key, {}).get("name", "")):
		return
	_set_busy(true)
	_set_status("Renaming '%s'…" % key)
	for attempt in 4:
		var mj: Dictionary = await gh.get_file("models.json")
		if not mj["ok"]:
			_fail("Could not read models.json: " + mj["error"])
			return
		var cfg = JSON.parse_string((mj["content"] as PackedByteArray).get_string_from_utf8())
		if not (cfg is Dictionary) or not cfg.has("models") or not cfg["models"].has(key):
			_fail("'%s' is no longer on the website – click Refresh." % key)
			return
		cfg["models"][key]["name"] = new_name
		var put: Dictionary = await gh.put_file("models.json", (JSON.stringify(cfg, "  ", false) + "\n").to_utf8_buffer(),
			"Rename '%s' to '%s'" % [key, new_name], mj["sha"])
		if put["ok"]:
			break
		if put["code"] != 409 or attempt == 3:
			_fail("Could not rename: " + put["error"])
			return
		await get_tree().create_timer(1.5 * (attempt + 1)).timeout
	_set_busy(false)
	if selected_key == key:
		name_edit.text = new_name
		form_title.text = "Edit: " + new_name
	await _refresh()
	_set_status("Renamed to '%s'. The website shows the new name in about a minute." % new_name)


func _on_show_qr() -> void:
	if selected_key != "":
		OS.shell_open(site_url + "qr.html?m=" + selected_key.uri_encode())


# ---- progress + notifications ----

func _progress_start(steps: int) -> void:
	progress_total = maxi(1, steps)
	progress_done = 0
	progress_shown = 0.0
	progress_bar.value = 0
	progress_bar.modulate = Color.WHITE
	progress_bar.visible = true


func _progress_next() -> void:
	progress_done = mini(progress_done + 1, progress_total)
	progress_shown = maxf(progress_shown, float(progress_done) / progress_total)


func _progress_finish() -> void:
	progress_done = progress_total
	progress_shown = 1.0
	progress_bar.value = 100
	progress_bar.modulate = Color("8ff0a4")
	await get_tree().create_timer(2.5).timeout
	if not busy:
		progress_bar.visible = false


## While a step runs (GitHub doesn't report upload bytes), creep towards the end of that step.
func _process(delta: float) -> void:
	if gizmo != null and wrap != null:
		gizmo.visible = wrap.get_child_count() > 0
	if progress_bar == null or not progress_bar.visible or progress_done >= progress_total:
		return
	var step_end := float(progress_done + 1) / progress_total
	var cap := step_end - 0.1 / progress_total
	progress_shown += (cap - progress_shown) * minf(1.0, delta * 0.6)
	progress_bar.value = progress_shown * 100.0


func _notify(title_text: String, message: String, offer_qr: bool = true) -> void:
	done_dialog.title = title_text
	done_dialog.dialog_text = message
	done_qr_btn.visible = offer_qr
	done_dialog.popup_centered()


func _fail(msg: String) -> void:
	progress_bar.visible = false
	_set_busy(false)
	_set_status(msg, true)


# =====================================================================
# 3D preview
# =====================================================================

func _build_preview_scene() -> void:
	var env_node := WorldEnvironment.new()
	env = Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = UiStyle.C_VIEWPORT
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.tonemap_mode = Environment.TONE_MAPPER_AGX   # same as the website
	# neutral "studio" sky used only for reflections, like the website's RoomEnvironment
	sky_mat = ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.92, 0.92, 0.92)
	sky_mat.sky_horizon_color = Color(0.78, 0.78, 0.8)
	sky_mat.ground_horizon_color = Color(0.6, 0.6, 0.62)
	sky_mat.ground_bottom_color = Color(0.35, 0.35, 0.36)
	var sky := Sky.new()
	sky.sky_material = sky_mat
	env.sky = sky
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env_node.environment = env
	viewport.add_child(env_node)

	sun = DirectionalLight3D.new()
	viewport.add_child(sun)

	# Blender-like grid floor: X axis red, Z axis blue, lines every 0.25 (stronger every 1)
	var gmesh := ImmediateMesh.new()
	var gmat := StandardMaterial3D.new()
	gmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	gmat.vertex_color_use_as_albedo = true
	gmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	gmesh.surface_begin(Mesh.PRIMITIVE_LINES, gmat)
	for i in range(-24, 25):
		var v := i * 0.25
		var col := Color(1, 1, 1, 0.13) if i % 4 == 0 else Color(1, 1, 1, 0.06)
		gmesh.surface_set_color(Color(0.93, 0.32, 0.32, 0.7) if i == 0 else col)
		gmesh.surface_add_vertex(Vector3(-6, 0, v))
		gmesh.surface_add_vertex(Vector3(6, 0, v))
		gmesh.surface_set_color(Color(0.32, 0.55, 1.0, 0.7) if i == 0 else col)
		gmesh.surface_add_vertex(Vector3(v, 0, -6))
		gmesh.surface_add_vertex(Vector3(v, 0, 6))
	gmesh.surface_end()
	var grid_floor := MeshInstance3D.new()
	grid_floor.mesh = gmesh
	grid_floor.position.y = -0.006
	viewport.add_child(grid_floor)

	# white paper + QR code (1 x 1 unit, like on the website)
	var paper := MeshInstance3D.new()
	paper_mesh = PlaneMesh.new()
	paper_mesh.size = Vector2(1.4, 1.4)
	paper.mesh = paper_mesh
	var paper_mat := StandardMaterial3D.new()
	paper_mat.albedo_color = Color.WHITE
	paper.material_override = paper_mat
	paper.position.y = -0.002
	viewport.add_child(paper)

	var qr := MeshInstance3D.new()
	ground_mesh = PlaneMesh.new()
	ground_mesh.size = Vector2(1, 1)
	qr.mesh = ground_mesh
	ground_mat = StandardMaterial3D.new()
	fake_qr_tex = _fake_qr_texture()
	ground_mat.albedo_texture = fake_qr_tex
	ground_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	qr.material_override = ground_mat
	viewport.add_child(qr)

	# soft ground shadow, like the website's
	var blob := MeshInstance3D.new()
	var blob_mesh := PlaneMesh.new()
	blob_mesh.size = Vector2(1.3, 1.3)
	blob.mesh = blob_mesh
	var grad := Gradient.new()
	grad.set_color(0, Color(1, 1, 1, 1))
	grad.set_color(1, Color(1, 1, 1, 0))
	var gtex := GradientTexture2D.new()
	gtex.gradient = grad
	gtex.fill = GradientTexture2D.FILL_RADIAL
	gtex.fill_from = Vector2(0.5, 0.5)
	gtex.fill_to = Vector2(1.0, 0.5)
	shadow_mat = StandardMaterial3D.new()
	shadow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	shadow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	shadow_mat.albedo_texture = gtex
	shadow_mat.albedo_color = Color(0, 0, 0, 0.55)
	blob.material_override = shadow_mat
	blob.position.y = 0.003
	viewport.add_child(blob)

	wrap = Node3D.new()
	viewport.add_child(wrap)

	pivot = Node3D.new()
	pivot.position = Vector3(0, 0.35, 0)
	viewport.add_child(pivot)
	cam = Camera3D.new()
	cam.fov = 45
	pivot.add_child(cam)
	_update_camera()

	gizmo = Gizmo.new()
	gizmo.host = self
	gizmo.cam = cam
	gizmo.visible = false
	viewport.add_child(gizmo)


func _fake_qr_texture() -> ImageTexture:
	var n := 25
	var img := Image.create_empty(n, n, false, Image.FORMAT_RGB8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for y in n:
		for x in n:
			img.set_pixel(x, y, Color.BLACK if rng.randf() < 0.5 else Color.WHITE)
	for o in [Vector2i(0, 0), Vector2i(n - 7, 0), Vector2i(0, n - 7)]:
		for y in 7:
			for x in 7:
				var b := maxi(absi(x - 3), absi(y - 3))
				img.set_pixel(o.x + x, o.y + y, Color.BLACK if (b == 3 or b <= 1) else Color.WHITE)
	return ImageTexture.create_from_image(img)


func _update_camera() -> void:
	pivot.rotation = Vector3(pitch, yaw, 0)
	cam.position = Vector3(0, 0, dist)


func _on_preview_input(ev: InputEvent) -> void:
	if ev is InputEventKey:
		var k := ev as InputEventKey
		if k.keycode == KEY_SPACE:
			preview_box.accept_event()   # Space is for panning here, not for pressing buttons
		elif k.pressed and not k.echo and not k.ctrl_pressed:
			match k.keycode:
				KEY_F:
					_reset_view()
				KEY_W:
					_set_gizmo_mode("move")
				KEY_E:
					_set_gizmo_mode("rotate")
				KEY_R:
					_set_gizmo_mode("scale")
				_:
					return
			preview_box.accept_event()
		return
	if ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				preview_box.grab_focus()
				# a handle under the mouse starts a gizmo drag (Space still pans)
				if not Input.is_key_pressed(KEY_SPACE) and gizmo != null \
						and gizmo.begin_drag(_to_viewport(mb.position), _pick_tolerance()):
					gizmo_dragging = true
					_begin_change()
					return
				dragging = true
			else:
				if gizmo_dragging:
					gizmo.end_drag()
					_end_change()
					gizmo_dragging = false
				dragging = false
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			mid_dragging = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom(0.9)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom(1.1)
	elif ev is InputEventMouseMotion:
		var mm := ev as InputEventMouseMotion
		if gizmo_dragging:
			gizmo.drag_to(_to_viewport(mm.position), mm.shift_pressed, mm.ctrl_pressed)
		elif dragging or mid_dragging:
			if mid_dragging or Input.is_key_pressed(KEY_SPACE):
				_pan(mm.relative)
			elif mm.ctrl_pressed and mm.shift_pressed:
				_zoom(exp(mm.relative.y * 0.01))   # drag up = zoom in, drag down = zoom out
			else:
				yaw -= mm.relative.x * 0.01
				pitch = clampf(pitch - mm.relative.y * 0.01, -1.55, 1.55)
				_update_camera()
		elif gizmo != null:
			gizmo.update_hover(_to_viewport(mm.position), _pick_tolerance())


## Mouse position in the preview box → pixel in the off-screen 3D render.
func _to_viewport(p: Vector2) -> Vector2:
	return p * Vector2(viewport.size) / preview_box.size.max(Vector2.ONE)


## How close (in render pixels) the mouse must be to grab a handle.
func _pick_tolerance() -> float:
	return 9.0 * get_window().content_scale_factor


# ---- gizmo <-> Transform tab ----

func _set_gizmo_mode(m: String) -> void:
	if gizmo == null:
		return
	gizmo.mode = m
	gizmo.hover = ""
	(gizmo_buttons[m] as Button).set_pressed_no_signal(true)
	tabs.current_tab = 1   # Transform tab, so the numbers are visible while dragging


func _on_snap_changed() -> void:
	var f := gizmo_snap()
	snap_info.text = "= move %.2f · scale %.2f · rotate %s°" % [f, f, str(snappedf(90.0 * f, 0.1))]
	settings.set_value("ui", "snap", snap_select.selected)
	settings.save(SETTINGS_PATH)


func gizmo_snap() -> float:
	return (snap_select.selected + 1) * 0.05


func gizmo_uniform() -> bool:
	return scale_lock.button_pressed


func gizmo_values() -> Dictionary:
	return {
		"pos": Vector3(pos_spins[0].value, pos_spins[1].value, pos_spins[2].value),
		"rot": Vector3(rot_spins[0].value, rot_spins[1].value, rot_spins[2].value),
		"scl": Vector3(scale_spins[0].value, scale_spins[1].value, scale_spins[2].value),
	}


func gizmo_apply(p: Vector3, r: Vector3, s: Vector3) -> void:
	for i in 3:
		_set_num(pos_spins[i], snappedf(p[i], 0.0001))
		_set_num(rot_spins[i], snappedf(r[i], 0.01))
		_set_num(scale_spins[i], snappedf(s[i], 0.0001))
	_apply_transform()


## Move the orbit centre so the scene follows the mouse.
func _pan(delta: Vector2) -> void:
	var world_per_px := 2.0 * dist * tan(deg_to_rad(cam.fov) * 0.5) / maxf(1.0, preview_box.size.y)
	var b := cam.global_transform.basis
	pivot.position += (-b.x * delta.x + b.y * delta.y) * world_per_px


func _zoom(factor: float) -> void:
	dist = clampf(dist * factor, 0.2, 30.0)
	_update_camera()


func _reset_view() -> void:
	pivot.position = Vector3(0, 0.35, 0)
	yaw = 0.6
	pitch = -0.55
	dist = 2.6
	_update_camera()


func _clear_preview() -> void:
	for c in wrap.get_children():
		c.queue_free()
	model_root = null
	anim_player = null
	mat_refs = {}
	mat_orig = {}
	_rebuild_material_list()


func _preview_remote(entry: Dictionary) -> void:
	if str(entry.get("type", "")) == "video":
		_clear_preview()
		_update_video_preview()
		_set_status("Editing video '%s'. Open the live preview (Video tab) to see it." % selected_key)
		return
	_clear_preview()
	var file := str(entry.get("file", ""))
	if file == "" or file == "builtin":
		_set_status("This is the website's built-in model (no file to preview).")
		return
	var ext: String = file.get_extension().to_lower().split("?")[0]
	_set_status("Downloading %s for preview…" % file.get_file())
	var key_at_start := selected_key
	var r: Dictionary
	if file.begins_with("http"):
		r = await gh.download(file)
	else:
		r = await gh.get_raw(file)
	if selected_key != key_at_start or picked_path != "":
		return  # user selected something else meanwhile
	if not r["ok"]:
		_set_status("Could not download the model for preview: " + r["error"], true)
		return
	_show_model_bytes(r["bytes"], ext, "")
	await _fetch_remote_textures()
	_set_status("Editing '%s'. Change anything and click 'Save changes', or choose a new file to replace the model." % selected_key)


func _show_model_bytes(bytes: PackedByteArray, ext: String, base_path: String) -> void:
	for c in wrap.get_children():
		c.queue_free()
	model_root = null
	anim_player = null
	mat_refs = {}
	mat_orig = {}
	if bytes.is_empty():
		_set_status("The model file is empty.", true)
		_rebuild_material_list()
		return
	var doc: GLTFDocument
	var state: GLTFState
	if ext == "fbx":
		if not ClassDB.class_exists("FBXDocument"):
			_set_status("This Godot build can't preview .fbx files – uploading still works.")
			_rebuild_material_list()
			return
		doc = ClassDB.instantiate("FBXDocument")
		state = ClassDB.instantiate("FBXState")
	else:
		doc = GLTFDocument.new()
		state = GLTFState.new()
	var err := doc.append_from_buffer(bytes, base_path, state)
	if err != OK:
		_set_status("Couldn't read this model for the preview (error %d). It may still work on the website." % err, true)
		_rebuild_material_list()
		return
	var scene := doc.generate_scene(state)
	if scene == null:
		_set_status("Couldn't build the preview for this model.", true)
		_rebuild_material_list()
		return
	model_root = Node3D.new()
	wrap.add_child(model_root)
	model_root.add_child(scene)
	_fit_model()
	_collect_materials(scene)
	_rebuild_material_list()
	var players := scene.find_children("*", "AnimationPlayer", true, false)
	if players.size() > 0:
		anim_player = players[0]
		_play_animation()


## Same normalisation as the website: fit inside 0.9 of the QR width and stand on the code.
func _fit_model() -> void:
	var inv := model_root.global_transform.affine_inverse()
	var box := AABB()
	var first := true
	for n in model_root.find_children("*", "VisualInstance3D", true, false):
		var vi := n as VisualInstance3D
		var b: AABB = inv * vi.global_transform * vi.get_aabb()
		if first:
			box = b
			first = false
		else:
			box = box.merge(b)
	if first:
		return
	var box_size := box.size
	var s := 0.9 / maxf(maxf(box_size.x, box_size.z), maxf(box_size.y * 0.8, 0.000001))
	var c := box.get_center()
	model_root.scale = Vector3.ONE * s
	model_root.position = Vector3(-c.x * s, -box.position.y * s, -c.z * s)


func _play_animation() -> void:
	if anim_player == null:
		return
	var anim_names := anim_player.get_animation_list()
	if anim_names.is_empty():
		return
	var want := anim_edit.text.strip_edges()
	var pick: String = anim_names[0]
	if want.is_valid_int() and want.to_int() >= 0 and want.to_int() < anim_names.size():
		pick = anim_names[want.to_int()]
	elif want != "":
		for nm in anim_names:
			if nm == want or nm.ends_with("/" + want):
				pick = nm
				break
	var a := anim_player.get_animation(pick)
	if a:
		a.loop_mode = Animation.LOOP_LINEAR
	anim_player.play(pick)
