extends Node3D
class_name HallCommon

signal on_player_toward_exit
signal on_player_toward_entry

@onready var loader = $LoaderTrigger
@onready var entry_door = $EntryDoor
@onready var exit_door = $ExitDoor
@onready var _detector = $HallDirectionDetector

@onready var from_sign = $FromSign
@onready var to_sign = $ToSign
@onready var floor_type

var _grid
var hall_type

var player_direction
var player_in_hall: bool:
  get:
    return _detector.player or false
  set(_value):
    pass

var from_title: String:
  get:
    return from_sign.text
  set(v):
    from_sign.text = v

var from_pos
var from_dir

var to_title: String:
  get:
    return to_sign.text
  set(v):
    to_sign.text = v

var to_pos
var to_dir
var linked_hall

static var UP = 1
static var FLAT = 0
static var DOWN = -1

func init(from_title, to_title, hall_start, hall_dir):
  floor_type = Util.gen_floor(from_title)
  loader.monitoring = true

  if grid is GridMap:
    _grid = grid_wrapper.instantiate()
    _grid.init(grid)
    add_child(_grid)
  else:
    _grid = grid

  hall_type = _hall_type

  from_dir = hall_dir
  from_pos = hall_start

  from_sign.position = Util.gridToWorld(to_pos + to_dir * 0.65) - position
  from_sign.position += to_dir.rotated(Vector3.UP, PI / 2).normalized() * 1.5
  from_sign.rotation.y = Util.vecToRot(to_dir) + PI
  from_sign.text = from_title
  from_sign.visible = false

  to_sign.position = Util.gridToWorld(hall_start - hall_dir * 0.60) - position
  to_sign.position -= hall_dir.rotated(Vector3.UP, PI / 2).normalized() * 1.5
  to_sign.rotation.y = Util.vecToRot(hall_dir)
  to_sign.text = to_title

  entry_door.position = Util.gridToWorld(from_pos) - 1.9 * from_dir - position
  entry_door.rotation.y = Util.vecToRot(from_dir) + PI
  exit_door.position = Util.gridToWorld(to_pos) + 1.9 * to_dir - position
  exit_door.rotation.y = Util.vecToRot(to_dir)
  entry_door.set_open(true, true)
  exit_door.set_open(false, true)

  _detector.monitoring = true
  _detector.direction_changed.connect(_on_direction_changed)
  _detector.init(Util.gridToWorld(from_pos), Util.gridToWorld(to_pos))

  ExhibitFetcher.wikitext_failed.connect(_on_fetch_failed)

func _on_fetch_failed(titles, message):
  for title in titles:
    if title == to_title:
      exit_door.set_message("Error Loading Exhibit: " + message)

func _on_direction_changed(direction):
  player_direction = direction
  if direction == "exit":
    emit_signal("on_player_toward_exit")
  else:
    emit_signal("on_player_toward_entry")
