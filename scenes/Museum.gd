extends Node3D

@onready var TiledExhibitGenerator = preload("res://scenes/TiledExhibitGenerator.tscn")
@onready var StaticData = preload("res://assets/resources/lobby_data.tres")
var _lobby_data_path = "res://assets/resources/lobby_data.tres"

@onready var QUEUE_DELAY = 0.05

# item types
@onready var WallItem = preload("res://scenes/items/WallItem.tscn")
@onready var _xr = Util.is_xr()

@onready var _exhibit_hist = []
@onready var _exhibits = {}
@onready var _backlink_map = {}
@onready var _current_room_title = "$Lobby"
@export var items_per_room_estimate = 7
@export var min_rooms_per_exhibit = 2

var _starting_height = 40
var _height_increment = 20
var _used_exhibit_heights = {}

@export var fog_depth = 10.0
@export var fog_depth_lobby = 20.0
@export var ambient_light_lobby = 0.4
@export var ambient_light = 0.2

var _grid
var _player
var _custom_door

func init(player):
  _player = player
  _set_up_lobby($Lobby)
  reset_to_lobby()

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
  $WorldEnvironment.environment.ssr_enabled = not _xr
  $WorldEnvironment.environment.ssao_enabled = not Util.is_compatibility_renderer()

  _grid = $Lobby/GridMap
  ExhibitFetcher.wikitext_complete.connect(_on_fetch_complete)
  ExhibitFetcher.wikidata_complete.connect(_on_wikidata_complete)
  ExhibitFetcher.commons_images_complete.connect(_on_commons_images_complete)
  GlobalMenuEvents.reset_custom_door.connect(_reset_custom_door)
  GlobalMenuEvents.set_custom_door.connect(_set_custom_door)
  GlobalMenuEvents.set_language.connect(_on_change_language)

func _get_free_exhibit_height() -> int:
  var height = _starting_height
  while _used_exhibit_heights.has(height):
    height += _height_increment
  _used_exhibit_heights[height] = true
  if OS.is_debug_build():
    print("placing exhibit at height=", height)
  return height

func _release_exhibit_height(height: int) -> void:
  _used_exhibit_heights.erase(height)

func _get_lobby_exit_zone(exit):
  var ex = Util.gridToWorld(exit.from_pos).x
  var ez = Util.gridToWorld(exit.from_pos).z
  for w in StaticData.wings:
    var c1 = w.corner_1
    var c2 = w.corner_2
    if ex >= c1.x and ex <= c2.x and ez >= c1.y and ez <= c2.y:
      return w
  return null

func _on_change_language(_lang = ""):
  # This is only safe to do if we're in the lobby
  if _current_room_title == "$Lobby":
    for exhibit in _exhibits.keys():
      if exhibit != "$Lobby":
        _erase_exhibit(exhibit)
    StaticData = ResourceLoader.load(_lobby_data_path, "", ResourceLoader.CACHE_MODE_IGNORE)
    _set_up_lobby($Lobby)

func _set_up_lobby(lobby):
  var exits = lobby.exits
  _exhibits["$Lobby"] = { "exhibit": lobby, "height": 0 }

  if OS.is_debug_build():
    print("Setting up lobby with %s exits..." % len(exits))

  var wing_indices = {}

  for exit in exits:
    var wing = _get_lobby_exit_zone(exit)

    if wing:
      if not wing_indices.has(wing.name):
        wing_indices[wing.name] = -1
      wing_indices[wing.name] += 1
      if wing_indices[wing.name] < len(wing.exhibits):
        exit.to_title = wing.exhibits[wing_indices[wing.name]]

    elif not _custom_door:
      _custom_door = exit
      _custom_door.entry_door.set_open(false, true)
      _custom_door.to_sign.visible = false

    exit.loader.body_entered.connect(_on_loader_body_entered.bind(exit))

func get_current_room():
  return _current_room_title

func _set_custom_door(title):
  if _custom_door and is_instance_valid(_custom_door):
    _custom_door.to_title = title
    _custom_door.entry_door.set_open(true)

func _reset_custom_door(title):
  if _custom_door and is_instance_valid(_custom_door):
    _custom_door.entry_door.set_open(false)

func reset_to_lobby():
  _set_current_room_title("$Lobby")
  for exhibit_key in _exhibits:
    if exhibit_key == "$Lobby":
      _exhibits[exhibit_key]['exhibit'].visible = true
    else:
      _exhibits[exhibit_key]['exhibit'].visible = false

func _set_current_room_title(title):
  if title == "$Lobby":
    _backlink_map.clear()

  _current_room_title = title
  WorkQueue.set_current_exhibit(title)
  GlobalMenuEvents.emit_set_current_room(title)
  _start_queue()

  var fog_color = Util.gen_fog(_current_room_title)
  var environment = $WorldEnvironment.environment

  if environment.fog_light_color != fog_color:
    var tween = create_tween()
    tween.tween_property(
        environment,
        "fog_light_color",
        fog_color,
        1.0)

    tween.set_trans(Tween.TRANS_LINEAR)
    tween.set_ease(Tween.EASE_IN_OUT)

func _teleport(from_hall, to_hall, entry_to_exit=false):
  _prepare_halls_for_teleport(from_hall, to_hall, entry_to_exit)

func _prepare_halls_for_teleport(from_hall, to_hall, entry_to_exit=false):
  # If the to_hall doesn't exist yet, we teleport right away without animating,
  # so the player can't get stuck between exhibits.
  if not is_instance_valid(to_hall):
    _teleport_player(from_hall, to_hall, entry_to_exit)
    return

  if is_instance_valid(from_hall):
    from_hall.entry_door.set_open(false)
    from_hall.exit_door.set_open(false)

  to_hall.entry_door.set_open(false, true)
  to_hall.exit_door.set_open(false, true)

  var timer = $TeleportTimer
  Util.clear_listeners(timer, "timeout")
  timer.stop()
  timer.timeout.connect(
    _teleport_player.bind(from_hall, to_hall, entry_to_exit),
    ConnectFlags.CONNECT_ONE_SHOT
  )
  timer.start(HallDoor.animation_duration)

func _toggle_exhibit_visibility(hide_title: String, show_title: String) -> void:
  # If the new exhibit doesn't exist yet, we leave the old one shown for now.
  if not _exhibits.has(show_title):
    return

  if _exhibits.has(hide_title):
    var old_exhibit = _exhibits[hide_title]['exhibit']
    old_exhibit.visible = false

  var new_exhibit = _exhibits[show_title]['exhibit']
  new_exhibit.visible = true

func _teleport_player(from_hall, to_hall, entry_to_exit=false):
  var valid_hall = from_hall if is_instance_valid(from_hall) else (to_hall if is_instance_valid(to_hall) else null)
  if valid_hall:
    if entry_to_exit:
      _toggle_exhibit_visibility(valid_hall.to_title, valid_hall.from_title)
    else:
      _toggle_exhibit_visibility(valid_hall.from_title, valid_hall.to_title)

  if is_instance_valid(from_hall) and is_instance_valid(to_hall):
    var pos = _player.global_position if not _xr else _player.get_node("XRCamera3D").global_position
    var distance = (from_hall.position - pos).length()
    if distance > max_teleport_distance:
      return
    var diff_from = _player.global_position - from_hall.position
    var rot_diff = Util.vecToRot(to_hall.to_dir) - Util.vecToRot(from_hall.to_dir)

    # round to a number of quarter turns to prevent floating error
    var qturns = int(round(rot_diff / (PI / 2)))
    rot_diff = qturns * (PI / 2)

    _player.global_position = to_hall.position + diff_from.rotated(Vector3(0, 1, 0), rot_diff)
    if not _xr:
      _player.global_rotation.y = wrapf(_player.global_rotation.y + rot_diff, -PI, PI)
    else:
      _player.get_node("XRToolsPlayerBody").rotate_player(-rot_diff)

    if entry_to_exit:
      to_hall.entry_door.set_open(true)
    else:
      to_hall.exit_door.set_open(true)
      from_hall.entry_door.set_open(true, false)

    _set_current_room_title(from_hall.from_title if entry_to_exit else from_hall.to_title)
  elif is_instance_valid(from_hall):
    if entry_to_exit:
      _load_exhibit_from_entry(from_hall)
    else:
      _load_exhibit_from_exit(from_hall)
  elif is_instance_valid(to_hall):
    if entry_to_exit:
      _load_exhibit_from_exit(to_hall)
    else:
      _load_exhibit_from_entry(to_hall)

func _on_loader_body_entered(body, hall, backlink=false):
  var target = hall.from_title if backlink else hall.to_title
  if target == "" or target == _current_room_title:
    return

  if body.is_in_group("Player"):
    if backlink:
      _load_exhibit_from_entry(hall)
    else:
      _load_exhibit_from_exit(hall)

func _load_exhibit_from_entry(entry):
  var prev_article = Util.coalesce(entry.from_title, "Fungus")

  if entry.from_title == "$Lobby":
    _link_backlink_to_exit($Lobby, entry)
    return

  if _exhibits.has(prev_article):
    var exhibit = _exhibits[prev_article].exhibit
    if is_instance_valid(exhibit):
      _link_backlink_to_exit(exhibit, entry)
      return

  ExhibitFetcher.fetch([prev_article], {
    "title": prev_article,
    "backlink": true,
    "entry": entry,
  })

func _load_exhibit_from_exit(exit):
  var next_article = Util.coalesce(exit.to_title, "Fungus")

  # TODO: this needs to only work if the hall type matches
  if _exhibits.has(next_article):
    var next_exhibit = _exhibits[next_article]
    if (
      next_exhibit.has("entry") and
      next_exhibit.entry.hall_type[1] == exit.hall_type[1] and
      next_exhibit.entry.floor_type == exit.floor_type
    ):
      _link_halls(next_exhibit.entry, exit)
      next_exhibit.entry.from_title = exit.from_title
      return
    else:
      # TODO: erase orphaned backlinks
      _erase_exhibit(next_article)

  ExhibitFetcher.fetch([next_article], {
    "title": next_article,
    "exit": exit
  })

func _add_item(exhibit, item_data):
  if not is_instance_valid(exhibit):
    return

  var slot = exhibit.get_item_slot()
  if slot == null:
    exhibit.add_room()
    if exhibit.has_item_slot():
      _add_item(exhibit, item_data)
    else:
      push_error("unable to add item slots to exhibit.")
    return

  var item = WallItem.instantiate()
  item.position = Util.gridToWorld(slot[0]) - slot[1] * 0.01
  item.rotation.y = Util.vecToRot(slot[1])

  # we use a delay to stop there from being a frame drop when a bunch of items are added at once
  # get_tree().create_timer(delay).timeout.connect(_init_item.bind(exhibit, item, item_data))
  _init_item(exhibit, item, item_data)

var text_item_fmt = "[color=black][b][font_size=200]%s[/font_size][/b]\n\n%s"

func _init_item(exhibit, item, data):
  if is_instance_valid(exhibit) and is_instance_valid(item):
    exhibit.add_child(item)
    item.init(data)

func _link_halls(entry, exit):
  _backlink_map[exit.to_title] = { "title": exit.from_title, "hall_type": exit.hall_type }

  if entry.linked_hall == exit and exit.linked_hall == entry:
    return

  for hall in [entry, exit]:
    Util.clear_listeners(hall, "on_player_toward_exit")
    Util.clear_listeners(hall, "on_player_toward_entry")

  exit.on_player_toward_exit.connect(_teleport.bind(exit, entry))
  entry.on_player_toward_entry.connect(_teleport.bind(entry, exit, true))
  exit.linked_hall = entry
  entry.linked_hall = exit

  if exit.player_in_hall and exit.player_direction == "exit":
    _teleport(exit, entry)
  elif entry.player_in_hall and entry.player_direction == "entry":
    _teleport(entry, exit, true)

func _count_image_items(arr):
  var count = 0
  for i in arr:
    if i.has("type") and i.type == "image":
      count += 1
  return count

func _on_exit_added(exit, doors, backlink, new_exhibit, hall):
  var linked_exhibit = Util.coalesce(doors.pop_front(), "")
  exit.to_title = linked_exhibit
  exit.loader.body_entered.connect(_on_loader_body_entered.bind(exit))
  if is_instance_valid(hall) and backlink and exit.to_title == hall.to_title:
    _link_halls(hall, exit)

func _erase_exhibit(key):
  if OS.is_debug_build():
    print("erasing exhibit ", key)
  _exhibits[key].exhibit.queue_free()
  _release_exhibit_height(_exhibits[key].height)
  _global_item_queue_map.erase(key)
  WorkQueue.clear_exhibit(key)
  _exhibits.erase(key)
  var i = _exhibit_hist.find(key)
  if i >= 0:
    _exhibit_hist.remove_at(i)

func _on_fetch_complete(_titles, context):
  # we don't need to do anything to handle a prefetch
  if context.has("prefetch"):
    return

  var backlink = context.has("backlink") and context.backlink
  var hall = context.entry if backlink else context.exit
  var result = ExhibitFetcher.get_result(context.title)
  if not result or not is_instance_valid(hall):
    # TODO: show an out of order sign
    return

  var prev_title
  var entry_hall_type = hall.hall_type
  if backlink:
    var link = _backlink_map[context.title]
    prev_title = link.title
    entry_hall_type = link.hall_type
  else:
    prev_title = hall.from_title

  ItemProcessor.create_items(context.title, result, prev_title)

  var data
  while not data:
    data = await ItemProcessor.items_complete
    if not is_instance_valid(hall):
      return
    if data.title != context.title:
      data = null

  # Don't re-generate the exhibit again.
  if _exhibits.has(context.title):
    if backlink:
      _link_backlink_to_exit(_exhibits[context.title].exhibit, hall)
    else:
      _load_exhibit_from_exit(hall)
    return

  var doors = data.doors
  var items = data.items
  var extra_text = data.extra_text
  var exhibit_height = _get_free_exhibit_height()

  var new_exhibit = TiledExhibitGenerator.instantiate()
  add_child(new_exhibit)

  new_exhibit.exit_added.connect(_on_exit_added.bind(doors, backlink, new_exhibit, hall))
  new_exhibit.generate({
    "start_pos": Vector3.UP * exhibit_height,
    "min_room_dimension": min_room_dimension,
    "max_room_dimension": max_room_dimension,
    "room_count": max(
      len(items) / items_per_room_estimate,
      min_rooms_per_exhibit
    ),
    "title": context.title,
    "prev_title": prev_title,
    "no_props": len(items) < 10,
    "hall_type": entry_hall_type,
    "exit_limit": len(doors),
  })

  if not _exhibits.has(context.title):
    _exhibits[context.title] = { "entry": new_exhibit.entry, "exhibit": new_exhibit, "height": exhibit_height }
    _exhibit_hist.append(context.title)
    if len(_exhibit_hist) > max_exhibits_loaded:
      for e in range(len(_exhibit_hist)):
        var key = _exhibit_hist[e]
        if _exhibits.has(key):
          var old_exhibit = _exhibits[key]
          if key == _current_room_title:
            continue
          if old_exhibit.exhibit.title == new_exhibit.title:
            continue
          _erase_exhibit(key)
          break

  var image_titles = []
  var item_queue = []
  for item_data in items:
    if item_data:
      if item_data.type == "image" and item_data.has("title") and item_data.title != "":
        image_titles.append(item_data.title)
      item_queue.append(_add_item.bind(new_exhibit, item_data))

  if result.has("wikidata_entity"):
    _queue_item_front(context.title, ExhibitFetcher.fetch_wikidata.bind(result.wikidata_entity, {
      "exhibit": new_exhibit,
      "title": context.title,
      "hall": hall,
      "backlink": backlink,
      "extra_text": extra_text
    }))

  _queue_item_front(context.title, ExhibitFetcher.fetch_images.bind(image_titles, null))
  _queue_item(context.title, item_queue)

  if backlink:
    new_exhibit.entry.exit_door.set_open(true, true)
    new_exhibit.entry.loader.body_entered.connect(_on_loader_body_entered.bind(new_exhibit.entry, true))
  else:
    _link_halls(new_exhibit.entry, hall)

func _queue_extra_text(exhibit, extra_text):
  for item in extra_text:
    _queue_item(exhibit.title, _add_item.bind(exhibit, item))

func _link_backlink_to_exit(exhibit, hall):
  if not is_instance_valid(exhibit) or not is_instance_valid(hall):
    return

  var new_hall
  for exit in exhibit.exits:
    if exit.to_title == hall.to_title:
      new_hall = exit
      break
  if not new_hall and exhibit.entry:
    push_error("could not backlink new hall")
    new_hall = exhibit.entry
  if new_hall:
    _link_halls(hall, new_hall)

func _on_wikidata_complete(entity, ctx):
  var result = ExhibitFetcher.get_result(entity)
  if result and (result.has("commons_category") or result.has("commons_gallery")):
    if result.has("commons_category"):
      ExhibitFetcher.fetch_commons_images(result.commons_category, ctx)
    if result.has("commons_gallery"):
      ExhibitFetcher.fetch_commons_images(result.commons_gallery, ctx)
  else:
    _queue_extra_text(ctx.exhibit, ctx.extra_text)
    _queue_item(ctx.title, _on_finished_exhibit.bind(ctx))

func _on_commons_images_complete(images, ctx):
  if len(images) > 0:
    var item_data = ItemProcessor.commons_images_to_items(ctx.title, images, ctx.extra_text)
    for item in item_data:
      _queue_item(ctx.title, _add_item.bind(
        ctx.exhibit,
        item
      ))
  # for now we do not add all the remaining text if a commons category is present
  #_queue_extra_text(ctx.exhibit, ctx.extra_text)
  _queue_item(ctx.title, _on_finished_exhibit.bind(ctx))

func _on_finished_exhibit(ctx):
  if not is_instance_valid(ctx.exhibit):
    return
  if OS.is_debug_build():
    print("finished exhibit. slots=", len(ctx.exhibit._item_slots))
  if ctx.backlink:
    _link_backlink_to_exit(ctx.exhibit, ctx.hall)

var _queue_running = false
var _global_item_queue_map = {}

func _process_item_queue():
  var queue = _global_item_queue_map.get(_current_room_title, [])
  var callable = queue.pop_front()
  if not callable:
    _queue_running = false
    return
  else:
    _queue_running = true
    callable.call()
    get_tree().create_timer(QUEUE_DELAY).timeout.connect(_process_item_queue.bind())

func _queue_item_front(title, item):
  _queue_item(title, item, true)

func _queue_item(title, item, front = false):
  if not _exhibits.has(title):
    return
  if not _global_item_queue_map.has(title):
    _global_item_queue_map[title] = []
  if typeof(item) == TYPE_ARRAY:
    _global_item_queue_map[title].append_array(item)
  elif not front:
    _global_item_queue_map[title].append(item)
  else:
    _global_item_queue_map[title].push_front(item)
  _start_queue()

func _start_queue():
  if not _queue_running:
    _process_item_queue()

@export var max_teleport_distance: float = 10.0
@export var max_exhibits_loaded: int = 2
@export var min_room_dimension: int = 2
@export var max_room_dimension: int = 5
