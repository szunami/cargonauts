class_name LoseOverlay
extends CanvasLayer

# Text drawn over the level when the player loses. The player (player.gd)
# makes one in _ready and calls show_reason() whenever its lose_reason changes.
# The text shows SHOW_DELAY seconds after the loss and hides at once on undo.

enum Reason { NONE, CRUSHED, SUFFOCATED, ATTACKED }

# First line for each reason; the undo/reset hint goes under it.
const REASON_TEXT := {
	Reason.CRUSHED: "Crushed",
	Reason.SUFFOCATED: "Suffocated",
	Reason.ATTACKED: "Attacked",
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

# Seconds between losing and the text appearing, so the death is seen first.
const SHOW_DELAY := 0.5

# Bumped on every show_reason(), so a delayed show from an earlier call (say,
# one undone within the delay) does nothing.
var _shows := 0

# Hides at once for NONE; otherwise shows the reason after SHOW_DELAY.
func show_reason(reason: Reason) -> void:
	_shows += 1
	visible = false
	if reason == Reason.NONE:
		return
	_label.text = REASON_TEXT[reason] + "\n" + HINT
	if !is_inside_tree():
		visible = true
		return
	var shows := _shows
	await get_tree().create_timer(SHOW_DELAY).timeout
	if shows == _shows:
		visible = true
