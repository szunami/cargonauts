class_name LoseOverlay
extends CanvasLayer

# Text drawn over the level when the player loses. The player (player.gd)
# makes one in _ready and calls show_reason() whenever its lose_reason changes.

enum Reason { NONE, CRUSHED }

# First line for each reason; the undo/reset hint goes under it.
const REASON_TEXT := {
	Reason.CRUSHED: "Crushed",
}
const HINT := "Z to undo\nR to reset"

var _dim: ColorRect
var _label: Label

func _init() -> void:
	layer = 10
	_dim = ColorRect.new()
	_dim.color = Color(0, 0, 0, 0.45)
	_dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_dim)
	_label = Label.new()
	_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", 48)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 8)
	_dim.add_child(_label)
	show_reason(Reason.NONE)

func show_reason(reason: Reason) -> void:
	visible = reason != Reason.NONE
	if visible:
		_label.text = REASON_TEXT[reason] + "\n" + HINT
