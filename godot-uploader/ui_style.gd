extends RefCounted
## Blender-like look for the uploader: colours, a Theme for all controls, and small SVG icons.

const C_GAP := Color("1d1d1d")        # gaps between areas, window background
const C_AREA := Color("2b2b2b")       # editor background (outliner, properties)
const C_HEADER := Color("303030")     # header bars
const C_PANEL := Color("383838")      # section panels inside the properties editor
const C_PANEL_HEAD := Color("3d3d3d")
const C_WIDGET := Color("545454")     # buttons, number fields
const C_WIDGET_HOVER := Color("656565")
const C_FIELD := Color("1d1d1d")      # text fields
const C_ACCENT := Color("4772b3")     # selection / active
const C_ACCENT_HOVER := Color("5680c2")
const C_TEXT := Color("e6e6e6")
const C_TEXT_DIM := Color("a5a5a5")
const C_VIEWPORT := Color("393939")
const FONT_SIZE := 13


static func box(bg: Color, radius: int = 4, pad_h: float = 8.0, pad_v: float = 4.0, border: Color = Color(0, 0, 0, 0)) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad_h
	s.content_margin_right = pad_h
	s.content_margin_top = pad_v
	s.content_margin_bottom = pad_v
	if border.a > 0.0:
		s.set_border_width_all(1)
		s.border_color = border
	s.anti_aliasing = true
	return s


static func build_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = FONT_SIZE

	for tn in ["Label", "Button", "CheckBox", "OptionButton", "MenuButton", "LineEdit", "ItemList", "PopupMenu", "TabBar", "TooltipLabel", "ColorPickerButton", "ProgressBar"]:
		t.set_color("font_color", tn, C_TEXT)
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_pressed_color", "Button", Color.WHITE)
	t.set_color("font_disabled_color", "Button", Color(1, 1, 1, 0.35))

	# buttons
	var btn_border := Color(0, 0, 0, 0.35)
	for tn in ["Button", "OptionButton", "ColorPickerButton"]:
		t.set_stylebox("normal", tn, box(C_WIDGET, 4, 10, 4, btn_border))
		t.set_stylebox("hover", tn, box(C_WIDGET_HOVER, 4, 10, 4, btn_border))
		t.set_stylebox("pressed", tn, box(C_ACCENT, 4, 10, 4, btn_border))
		t.set_stylebox("hover_pressed", tn, box(C_ACCENT_HOVER, 4, 10, 4, btn_border))
		t.set_stylebox("disabled", tn, box(Color("3a3a3a"), 4, 10, 4, btn_border))
		t.set_stylebox("focus", tn, StyleBoxEmpty.new())
	t.set_constant("icon_max_width", "Button", 18)
	t.set_constant("h_separation", "Button", 6)

	# check boxes / menus: flat
	for tn in ["CheckBox", "MenuButton"]:
		t.set_stylebox("normal", tn, box(Color(0, 0, 0, 0), 4, 6, 3))
		t.set_stylebox("hover", tn, box(Color(1, 1, 1, 0.08), 4, 6, 3))
		t.set_stylebox("pressed", tn, box(Color(1, 1, 1, 0.12), 4, 6, 3))
		t.set_stylebox("hover_pressed", tn, box(Color(1, 1, 1, 0.12), 4, 6, 3))
		t.set_stylebox("focus", tn, StyleBoxEmpty.new())
	t.set_color("font_hover_color", "MenuButton", Color.WHITE)

	# text fields
	t.set_stylebox("normal", "LineEdit", box(C_FIELD, 4, 8, 4, Color(0, 0, 0, 0.4)))
	t.set_stylebox("focus", "LineEdit", box(C_FIELD, 4, 8, 4, C_ACCENT))
	t.set_stylebox("read_only", "LineEdit", box(Color("262626"), 4, 8, 4))
	t.set_color("font_placeholder_color", "LineEdit", Color(1, 1, 1, 0.3))
	t.set_color("caret_color", "LineEdit", Color.WHITE)
	t.set_color("selection_color", "LineEdit", C_ACCENT)

	# lists (outliner)
	t.set_stylebox("panel", "ItemList", box(C_AREA, 0, 4, 4))
	t.set_stylebox("focus", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("selected", "ItemList", box(Color("334d80"), 3, 4, 2))
	t.set_stylebox("selected_focus", "ItemList", box(Color("334d80"), 3, 4, 2))
	t.set_stylebox("hovered", "ItemList", box(Color(1, 1, 1, 0.06), 3, 4, 2))
	t.set_stylebox("cursor", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("cursor_unfocused", "ItemList", StyleBoxEmpty.new())
	t.set_color("font_selected_color", "ItemList", Color("ffaf29"))
	t.set_color("guide_color", "ItemList", Color(0, 0, 0, 0))
	t.set_constant("v_separation", "ItemList", 4)

	# menus / popups
	t.set_stylebox("panel", "PopupMenu", box(Color("181818"), 6, 4, 6, Color(1, 1, 1, 0.08)))
	t.set_stylebox("hover", "PopupMenu", box(C_ACCENT, 3, 6, 3))
	t.set_color("font_hover_color", "PopupMenu", Color.WHITE)
	t.set_color("font_disabled_color", "PopupMenu", Color(1, 1, 1, 0.3))
	t.set_color("font_accelerator_color", "PopupMenu", C_TEXT_DIM)
	t.set_constant("v_separation", "PopupMenu", 6)
	t.set_stylebox("panel", "TooltipPanel", box(Color("181818"), 4, 8, 5, Color(1, 1, 1, 0.1)))

	# panels, scrollbars, progress
	t.set_stylebox("panel", "PanelContainer", box(C_AREA, 6, 0, 0))
	t.set_stylebox("panel", "Panel", box(C_AREA, 6, 0, 0))
	for sb in ["VScrollBar", "HScrollBar"]:
		t.set_stylebox("scroll", sb, box(Color(0, 0, 0, 0), 4, 2, 2))
		t.set_stylebox("grabber", sb, box(Color(1, 1, 1, 0.18), 4, 2, 2))
		t.set_stylebox("grabber_highlight", sb, box(Color(1, 1, 1, 0.28), 4, 2, 2))
		t.set_stylebox("grabber_pressed", sb, box(Color(1, 1, 1, 0.35), 4, 2, 2))
	t.set_stylebox("background", "ProgressBar", box(C_FIELD, 4, 0, 0))
	t.set_stylebox("fill", "ProgressBar", box(C_ACCENT, 4, 0, 0))
	t.set_stylebox("separator", "VSeparator", box(Color(1, 1, 1, 0.08), 0, 0, 0))
	t.set_constant("separation", "VSeparator", 10)
	t.set_constant("separation", "HSplitContainer", 4)
	t.set_constant("separation", "VSplitContainer", 4)
	t.set_icon("grabber", "HSplitContainer", ImageTexture.new())
	t.set_icon("grabber", "VSplitContainer", ImageTexture.new())

	# dialogs (embedded windows)
	t.set_stylebox("embedded_border", "Window", box(C_HEADER, 8, 12, 12, Color(1, 1, 1, 0.08)))
	t.set_stylebox("embedded_unfocused_border", "Window", box(C_HEADER, 8, 12, 12, Color(1, 1, 1, 0.05)))
	t.set_color("title_color", "Window", C_TEXT)
	t.set_stylebox("panel", "AcceptDialog", box(C_AREA, 0, 12, 12))
	return t


# ---------------------------------------------------------------- icons

const ICONS := {
	"cube": "<path d='M8 1.5 14 4.8v6.4L8 14.5 2 11.2V4.8z M2 4.8 8 8l6-3.2 M8 8v6.5'/>",
	"film": "<rect x='1.5' y='3' width='13' height='10' rx='1.5'/><path d='M4.5 3v10 M11.5 3v10 M1.5 6.3h3 M1.5 9.7h3 M11.5 6.3h3 M11.5 9.7h3'/>",
	"sun": "<circle cx='8' cy='8' r='3'/><path d='M8 1v2 M8 13v2 M1 8h2 M13 8h2 M3 3l1.4 1.4 M11.6 11.6 13 13 M13 3l-1.4 1.4 M4.4 11.6 3 13'/>",
	"material": "<circle cx='8' cy='8' r='6.2'/><path d='M3.6 5.2c2.6 1.6 6.2 1.6 8.8 0 M5 3.3c1.8 1.6 1.8 7.8 0 9.4' opacity='.75'/>",
	"transform": "<path d='M8 1.5v13 M1.5 8h13 M8 1.5 6 3.5 M8 1.5l2 2 M8 14.5l-2-2 M8 14.5l2-2 M1.5 8l2-2 M1.5 8l2 2 M14.5 8l-2-2 M14.5 8l-2 2'/>",
	"content": "<rect x='2' y='2' width='12' height='12' rx='2'/><path d='M5 6h6 M5 8.5h6 M5 11h4'/>",
	"move": "<path d='M8 1.5v13 M1.5 8h13 M8 1.5 6 3.5 M8 1.5l2 2 M8 14.5l-2-2 M8 14.5l2-2 M1.5 8l2-2 M1.5 8l2 2 M14.5 8l-2-2 M14.5 8l-2 2'/>",
	"rotate": "<path d='M13 8a5 5 0 1 1-1.5-3.6 M13 2.5v2.6h-2.6'/>",
	"scale": "<rect x='2' y='7' width='7' height='7' rx='1'/><path d='M8 2h6v6 M14 2 9.5 6.5'/>",
	"image": "<rect x='1.5' y='2.5' width='13' height='11' rx='1.5'/><circle cx='5.5' cy='6.5' r='1.3'/><path d='M1.5 12l4-4 3 3 2-2 4 4'/>",
	"upload": "<path d='M8 11V2.5 M4.5 6 8 2.5 11.5 6 M2.5 11v2.5h11V11'/>",
	"qr": "<rect x='2' y='2' width='5' height='5'/><rect x='9' y='2' width='5' height='5'/><rect x='2' y='9' width='5' height='5'/><path d='M9 9h2v2H9z M12 12h2v2h-2z M12 9h2 M9 13h1'/>",
	"trash": "<path d='M2.5 4h11 M6 4V2.5h4V4 M4 4l.8 10h6.4L12 4 M6.7 6.5v5 M9.3 6.5v5'/>",
	"settings": "<circle cx='8' cy='8' r='2.3'/><path d='M8 1.5v2 M8 12.5v2 M1.5 8h2 M12.5 8h2 M3.4 3.4l1.4 1.4 M11.2 11.2l1.4 1.4 M12.6 3.4l-1.4 1.4 M4.8 11.2l-1.4 1.4'/>",
	"undo": "<path d='M5 3.5 2 6.5l3 3 M2.5 6.5h7a4 4 0 0 1 0 8H7'/>",
	"redo": "<path d='M11 3.5l3 3-3 3 M13.5 6.5h-7a4 4 0 0 0 0 8H9'/>",
	"plus": "<path d='M8 3v10 M3 8h10'/>",
	"refresh": "<path d='M13 8a5 5 0 1 1-1.5-3.6 M13 2.5v2.6h-2.6'/>",
	"globe": "<circle cx='8' cy='8' r='6.2'/><path d='M1.8 8h12.4 M8 1.8c2.2 2.2 2.2 10.2 0 12.4 M8 1.8c-2.2 2.2-2.2 10.2 0 12.4'/>",
	"play": "<path d='M5 3v10l8-5z'/>",
	"eye": "<path d='M1.5 8s2.5-4.5 6.5-4.5S14.5 8 14.5 8 12 12.5 8 12.5 1.5 8 1.5 8z'/><circle cx='8' cy='8' r='2'/>",
}

static var _cache := {}


## A 16×16 icon rendered sharp at `px` pixels (white lines; tint with modulate if needed).
static func icon(name: String, px: int = 48, color: Color = Color("e6e6e6")) -> Texture2D:
	var key := "%s:%d:%s" % [name, px, color.to_html()]
	if _cache.has(key):
		return _cache[key]
	var svg := "<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16' viewBox='0 0 16 16' fill='none' " \
		+ "stroke='#%s' stroke-width='1.3' stroke-linecap='round' stroke-linejoin='round'>%s</svg>" % [color.to_html(false), ICONS.get(name, "")]
	var img := Image.new()
	var err := img.load_svg_from_string(svg, px / 16.0)
	var tex: Texture2D = ImageTexture.create_from_image(img) if err == OK else ImageTexture.new()
	_cache[key] = tex
	return tex
