extends CanvasLayer
##
## Minimal flight readout: ground speed, altitude and a one-line control hint.
##
## The HUD only reports. Every number comes from the drone controller, which
## stays the single authority over the flight state.

const CONTROL_HINT := "W A S D  move     Q / E  climb / descend     Shift  boost     Mouse  look     R  reset to helipad     L  LiDAR scan     O  test obstacle     Esc  free the cursor"

@onready var _readout: Label = $Readout
@onready var _hint: Label = $Hint

var _drone: Node3D = null


func _ready() -> void:
	_drone = get_tree().get_first_node_in_group("drone") as Node3D
	_hint.text = CONTROL_HINT
	if _drone == null:
		push_warning("DroneHud found no node in the \"drone\" group; the readout stays empty.")


func _process(_delta: float) -> void:
	if _drone == null:
		return
	_readout.text = get_readout_text()


## The readout as it appears on screen. Exposed so the engine-driven scenario can
## compare it against the controller instead of scraping a private node.
func get_readout_text() -> String:
	if _drone == null:
		return ""
	return "SPEED %6.1f m/s\nALT   %6.1f m" % [_drone.get_horizontal_speed(), _drone.get_altitude()]
