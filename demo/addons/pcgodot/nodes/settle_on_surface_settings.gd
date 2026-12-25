@tool
class_name LoomSettleOnSurfaceNodeSettings
extends LoomNodeSettings

@export_group("Settle On Surface")

## Half the width (X) and half the depth (Z) of what stands on a point, in its
## own frame at scale 1. The surface is read at the middle and at the four ends
## of this cross; the point's scale stretches it.
@export var footprint : Vector2 = Vector2(0.5, 0.5):
	set(value):
		footprint = value
		emit_changed()

## How far the point leans over to lie on the surface: 0 keeps its rotation (a
## tree stays upright), 1 lays it flat on the slope under its footprint (a log).
@export_range(0.0, 1.0) var follow_slope : float = 1.0:
	set(value):
		follow_slope = value
		emit_changed()

## The steepest lean, in degrees, that follow_slope may give.
@export_range(0.0, 90.0) var max_tilt : float = 40.0:
	set(value):
		max_tilt = value
		emit_changed()

## Lowered this much further after it rests; multiplied by the point's scale.
@export var sink : float = 0.0:
	set(value):
		sink = value
		emit_changed()

## On: points with no surface under their middle are dropped. Off: they pass unchanged.
@export var discard_misses : bool = false:
	set(value):
		discard_misses = value
		emit_changed()

func _init():
	super._init()
	resource_name = "Settle On Surface Settings"
