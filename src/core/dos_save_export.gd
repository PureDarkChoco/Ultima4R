class_name DosSaveExport
extends RefCounted

## Ultima IV DOS PARTY.SAV (+ MONSTERS/OUTMONST) writer — reverse of DosSaveImport.

const _DosImport := preload("res://src/core/dos_save_import.gd")
const _DungeonPortals := preload("res://src/map/dungeon_portals.gd")
const _WorldPortals := preload("res://src/map/world_portals.gd")
const _WorldMap := preload("res://src/map/world_map_data.gd")

## Classic MONSTERS.SAV: slots 0..7 creatures, 8..31 inanimate objects (xu4 savegame.h).
const _MONSTER_CREATURE_SLOTS := 8
const _MONSTER_TABLE_SLOTS := 32
## PARTY.NEW companions: Mariah / Jaana / Julia / Katrina are female.
const _FEMALE_COMPANION_CLASSES: Array[int] = [0, 3, 4, 7]
## PARTY.NEW player-record `unknown` word (Julia = 1, Katrina = 6, others 0).
const _COMPANION_UNKNOWN: Array[int] = [0, 0, 0, 0, 1, 0, 0, 6]
const _HP_MAX := 800
const _STAT_MAX := 50

const _OVERLAY_TIDS: Array[int] = [16, 17, 18, 19, 20, 21, 24, 60]
## Same KS X 1001 Johab index tables as DosSaveImport (encode uses reverse lookup).
const _JOHAB_CHO: Array[int] = [
	-1, -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13,
	14, 15, 16, 17, 18, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
]
const _JOHAB_JUNG: Array[int] = [
	-1, -1, -1, 0, 1, 2, 3, 4, -1, -1, 5, 6, 7, 8, 9, 10,
	-1, -1, 11, 12, 13, 14, 15, 16, -1, -1, 17, 18, 19, 20, -1, -1,
]
const _JOHAB_JONG: Array[int] = [
	-1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
	15, 16, -1, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, -1, -1,
]


static func detect_target_edition(dir_path: String) -> String:
	## Follow the linked install (TLK language), not a possibly polluted PARTY.SAV.
	return _DosImport.detect_install_edition(dir_path)


static func export_to_data_dir(dir_path: String, game: Dictionary, world: Dictionary) -> Dictionary:
	var root := dir_path.strip_edges()
	if root.is_empty() or not DirAccess.dir_exists_absolute(root):
		return {"ok": false, "error": "unset"}
	var edition := detect_target_edition(root)
	## Classic DOS cannot save inside a town/dungeon — flatten to the entrance tile.
	var classic_world := classic_world_from_remake(world)
	var party := party_from_remake(game, classic_world, edition)
	if not bool(party.get("ok", false)):
		return {"ok": false, "error": str(party.get("error", "invalid"))}
	var bytes := build_party_bytes(party, edition)
	if bytes.size() != _DosImport.PARTY_BYTES:
		return {"ok": false, "error": "invalid"}
	var party_path := root.path_join("PARTY.SAV")
	if not _write_bytes(party_path, bytes):
		return {"ok": false, "error": "write"}
	## Always surface MONSTERS.SAV after flattening town/dungeon saves.
	var monsters := build_monster_bytes(classic_world)
	_write_bytes(root.path_join("MONSTERS.SAV"), monsters)
	return {
		"ok": true,
		"path": party_path,
		"edition": edition,
		"summary": _DosImport.summary(party),
	}


static func classic_world_from_remake(world: Dictionary) -> Dictionary:
	## Remake may store in_city / in_dungeon; classic PARTY.SAV is outdoors only.
	var out := world.duplicate(true)
	if bool(world.get("in_dungeon", false)):
		var dungeon_id := str(world.get("dungeon_id", ""))
		var pos := Vector2i(
			int(world.get("dungeon_return_x", world.get("x", 0))),
			int(world.get("dungeon_return_y", world.get("y", 0)))
		)
		if (pos.x == 0 and pos.y == 0) and not dungeon_id.is_empty():
			pos = _DungeonPortals.world_return_for(dungeon_id)
		## Abyss entrance sits in lava — park on grass two east, one north.
		if dungeon_id == _DungeonPortals.ID_ABYSS:
			pos = _DungeonPortals.ABYSS_ENTRANCE + Vector2i(2, -1)
		out["x"] = pos.x
		out["y"] = pos.y
		out["in_dungeon"] = false
		out["in_city"] = false
		out["transport"] = 0
		out["transport_tile"] = -1
		out["horse_gallop"] = false
		out["balloon_flying"] = false
		out.erase("dungeon_id")
		out.erase("dungeon_x")
		out.erase("dungeon_y")
		out.erase("dungeon_z")
		out.erase("dungeon_dir")
		return out
	if bool(world.get("in_city", false)):
		var x := int(world.get("city_return_x", world.get("x", 0)))
		var y := int(world.get("city_return_y", world.get("y", 0)))
		var fname := str(world.get("city_fname", ""))
		if not fname.is_empty():
			var portal: Dictionary = _WorldPortals.portal_for_fname(fname)
			if not portal.is_empty():
				x = int(portal.get("wx", x))
				y = int(portal.get("wy", y))
		out["x"] = x
		out["y"] = y
		out["in_city"] = false
		out["in_dungeon"] = false
		out["transport"] = 0
		out["transport_tile"] = -1
		out["horse_gallop"] = false
		out["balloon_flying"] = false
		return out
	out["in_city"] = false
	out["in_dungeon"] = false
	return out


static func party_from_remake(game: Dictionary, world: Dictionary, edition: String) -> Dictionary:
	## `world` should already be classic_world_from_remake() for export paths.
	var order: Array = game.get("party_order", [])
	if typeof(order) != TYPE_ARRAY or order.is_empty():
		return {"ok": false, "error": "members"}
	var members := mini(order.size(), _DosImport.PLAYER_COUNT)
	## KO DOS → Hangul names; English DOS / Apple II → ASCII English names.
	var lang := "ko" if edition == _DosImport.EDITION_KO else "en"
	var avatar_name := _avatar_name(game, edition)
	var players: Array[Dictionary] = []
	var in_party: Dictionary = {}
	for i in members:
		var klass := clampi(int(order[i]), 0, 7)
		in_party[klass] = true
		players.append(_player_from_remake(game, klass, i == 0, avatar_name, lang, edition))
	## Classic saves keep every unjoined companion after the active party — joining
	## swaps their record in by name, so blank slots would make them unrecruitable.
	for klass in 8:
		if players.size() >= _DosImport.PLAYER_COUNT:
			break
		if in_party.has(klass):
			continue
		players.append(_player_from_remake(game, klass, false, avatar_name, lang, edition))
	while players.size() < _DosImport.PLAYER_COUNT:
		players.append(_empty_player())
	## Never write classic dungeon/city location from remake indoor saves.
	var x := 0
	var y := 0
	var start_pos_v: Variant = game.get("start_pos", {})
	if typeof(start_pos_v) == TYPE_DICTIONARY:
		var sp: Dictionary = start_pos_v
		x = int(sp.get("x", 0))
		y = int(sp.get("y", 0))
	x = int(world.get("x", x))
	y = int(world.get("y", y))
	var transport_raw := _encode_transport(world)
	var balloon_or_torch := 0
	if int(world.get("transport", 0)) == 3 and bool(world.get("balloon_flying", false)):
		balloon_or_torch = 1
	var sextants := 1 if bool(game.get("has_sextant", false)) or bool(game.get("guild_sextant_listed", false)) else 0
	return {
		"ok": true,
		"edition": edition,
		"unknown1": 0,
		"moves": maxi(0, int(game.get("moves", 0))),
		"players": players,
		"food": clampi(int(game.get("food", 0)), 0, GameState.FOOD_MAX),
		"gold": clampi(int(game.get("gold", 0)), 0, 9999),
		"karma": _clamped_array(game.get("karma", []), 8, 99),
		"torches": clampi(int(game.get("torches", 0)), 0, 99),
		"gems": clampi(int(game.get("gems", 0)), 0, 99),
		"keys": clampi(int(game.get("keys", 0)), 0, 99),
		"sextants": sextants,
		"armor": _clamped_array(game.get("armor", []), 8, 99),
		"weapons": _clamped_array(game.get("weapons", []), 16, 99),
		"reagents": _clamped_array(game.get("reagents", []), 8, 99),
		"mixtures": _clamped_array(game.get("mixtures", []), 26, 99),
		"items": int(game.get("items", 0)),
		"x": clampi(x, 0, 255),
		"y": clampi(y, 0, 255),
		"stones": int(game.get("stones", 0)) & 0xFF,
		"runes": int(game.get("runes", 0)) & 0xFF,
		"members": members,
		"transport": transport_raw,
		"balloon_or_torch": balloon_or_torch,
		"trammel": clampi(int(game.get("trammel_phase", 0)), 0, 7),
		"felucca": clampi(int(game.get("felucca_phase", 0)), 0, 7),
		"ship_hull": clampi(int(game.get("ship_hull", 50)), 0, 50),
		"lb_intro": 1 if bool(game.get("lb_intro", false)) else 0,
		"lastcamp": int(game.get("lastcamp", 0)),
		"lastreagent": int(game.get("lastreagent", 0)),
		"lastmeditation": int(game.get("lastmeditation", 0)),
		"lastvirtue": int(game.get("lastvirtue", 0)),
		"dngx": 0,
		"dngy": 0,
		"orientation": 0,
		"dnglevel": 0,
		"location": 0,
	}


static func build_party_bytes(party: Dictionary, edition: String) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(_DosImport.PARTY_BYTES)
	out.fill(0)
	_put_u32(out, 0, int(party.get("unknown1", 0)))
	_put_u32(out, 4, int(party.get("moves", 0)))
	var players: Array = party.get("players", [])
	for i in _DosImport.PLAYER_COUNT:
		var p: Dictionary = players[i] if i < players.size() and typeof(players[i]) == TYPE_DICTIONARY else _empty_player()
		_write_player(out, 8 + i * _DosImport.PLAYER_BYTES, p, edition)
	var o := 0x140
	_put_s32(out, o, int(party.get("food", 0)))
	o += 4
	_put_s16(out, o, int(party.get("gold", 0)))
	o += 2
	for v in _int_array(party.get("karma", []), 8, 0):
		_put_s16(out, o, v)
		o += 2
	_put_s16(out, o, int(party.get("torches", 0)))
	o += 2
	_put_s16(out, o, int(party.get("gems", 0)))
	o += 2
	_put_s16(out, o, int(party.get("keys", 0)))
	o += 2
	_put_s16(out, o, int(party.get("sextants", 0)))
	o += 2
	for v in _int_array(party.get("armor", []), 8, 0):
		_put_s16(out, o, v)
		o += 2
	for v in _int_array(party.get("weapons", []), 16, 0):
		_put_s16(out, o, v)
		o += 2
	for v in _int_array(party.get("reagents", []), 8, 0):
		_put_s16(out, o, v)
		o += 2
	for v in _int_array(party.get("mixtures", []), 26, 0):
		_put_s16(out, o, v)
		o += 2
	_put_u16(out, o, int(party.get("items", 0)) & 0xFFFF)
	o += 2
	out[o] = int(party.get("x", 0)) & 0xFF
	out[o + 1] = int(party.get("y", 0)) & 0xFF
	out[o + 2] = int(party.get("stones", 0)) & 0xFF
	out[o + 3] = int(party.get("runes", 0)) & 0xFF
	o += 4
	_put_u16(out, o, int(party.get("members", 1)))
	o += 2
	_put_u16(out, o, int(party.get("transport", 0x1F)))
	o += 2
	_put_u16(out, o, int(party.get("balloon_or_torch", 0)))
	o += 2
	_put_u16(out, o, int(party.get("trammel", 0)))
	o += 2
	_put_u16(out, o, int(party.get("felucca", 0)))
	o += 2
	_put_u16(out, o, int(party.get("ship_hull", 50)))
	o += 2
	_put_u16(out, o, int(party.get("lb_intro", 0)))
	o += 2
	_put_u16(out, o, int(party.get("lastcamp", 0)))
	o += 2
	_put_u16(out, o, int(party.get("lastreagent", 0)))
	o += 2
	_put_u16(out, o, int(party.get("lastmeditation", 0)))
	o += 2
	_put_u16(out, o, int(party.get("lastvirtue", 0)))
	o += 2
	out[o] = int(party.get("dngx", 0)) & 0xFF
	out[o + 1] = int(party.get("dngy", 0)) & 0xFF
	o += 2
	_put_u16(out, o, int(party.get("orientation", 0)))
	o += 2
	_put_u16(out, o, int(party.get("dnglevel", 0)))
	o += 2
	_put_u16(out, o, int(party.get("location", 0)))
	return out


static func build_monster_bytes(world: Dictionary) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(_DosImport.MONSTERS_BYTES)
	out.fill(0)
	## Creatures fill 0..7 (prevTile = own tile, as xu4 writes for u4dos). Ships,
	## horses, etc. start at slot 8; their prevTile is the terrain beneath, and a
	## zero prevTile drops the record on load (so deep water is written as water).
	var terrain = _load_world_terrain()
	var slot := 0
	var creatures: Array = world.get("creatures", []) if typeof(world.get("creatures", [])) == TYPE_ARRAY else []
	for c in creatures:
		if slot >= _MONSTER_CREATURE_SLOTS:
			break
		if typeof(c) != TYPE_DICTIONARY:
			continue
		var tid := int(c.get("t", c.get("tid", 0)))
		if tid < 128:
			continue
		## Pirate ships keep facing in the tile id (128..131).
		if tid >= 128 and tid < 132:
			tid = 128 + (int(c.get("f", c.get("facing", tid - 128))) & 3)
		out[slot] = tid & 0xFF
		out[0x20 + slot] = int(c.get("x", 0)) & 0xFF
		out[0x40 + slot] = int(c.get("y", 0)) & 0xFF
		out[0x60 + slot] = tid & 0xFF
		out[0x80 + slot] = int(c.get("x", 0)) & 0xFF
		out[0xA0 + slot] = int(c.get("y", 0)) & 0xFF
		slot += 1
	slot = _MONSTER_CREATURE_SLOTS
	var overlays: Array = world.get("overlays", []) if typeof(world.get("overlays", [])) == TYPE_ARRAY else []
	for item in overlays:
		if slot >= _MONSTER_TABLE_SLOTS:
			break
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var tid := int(item.get("t", item.get("tid", 0)))
		if tid not in _OVERLAY_TIDS:
			continue
		var ox := int(item.get("x", 0)) & 0xFF
		var oy := int(item.get("y", 0)) & 0xFF
		out[slot] = tid & 0xFF
		out[0x20 + slot] = ox
		out[0x40 + slot] = oy
		out[0x60 + slot] = _terrain_under(terrain, ox, oy, tid)
		out[0x80 + slot] = ox
		out[0xA0 + slot] = oy
		slot += 1
	return out


static func _load_world_terrain():
	var path := GameState.resolve_u4_file("WORLD.MAP")
	if path.is_empty():
		return null
	var data = _WorldMap.new()
	if not data.load_from_path(path):
		return null
	return data


static func _terrain_under(terrain, x: int, y: int, tid: int) -> int:
	var t := 0
	if terrain != null:
		t = int(terrain.tile_at(x, y))
	else:
		t = 1 if tid >= 16 and tid <= 19 else 4
	## prevTile 0 is "empty slot"; deep water becomes plain water.
	return 1 if t == 0 else t


static func _avatar_name(game: Dictionary, edition: String) -> String:
	## Korean-patched DOS only: Hangul name. English DOS / Apple II: ASCII English.
	if edition == _DosImport.EDITION_KO:
		var ko := str(game.get("player_name_ko", "")).strip_edges()
		if not ko.is_empty():
			return ko
		## Fall back to English field if KO was never filled.
		var fallback := str(game.get("player_name", "")).strip_edges()
		return fallback if not fallback.is_empty() else "Avatar"
	var en := _ascii_only(str(game.get("player_name", "")).strip_edges())
	return en if not en.is_empty() else "Avatar"


static func _ascii_only(text: String) -> String:
	var out := ""
	for i in text.length():
		var c := text.unicode_at(i)
		if c >= 32 and c < 127:
			out += String.chr(c)
	return out.strip_edges()


static func _player_from_remake(
	game: Dictionary,
	klass: int,
	is_leader: bool,
	avatar_name: String,
	lang: String,
	_edition: String
) -> Dictionary:
	klass = clampi(klass, 0, 7)
	## Companions keep their classic names (Mariah, Iolo, …) — not class titles.
	var name := avatar_name if is_leader else _companion_name(klass, lang)
	var female := false
	if is_leader:
		female = str(game.get("player_sex", "male")) == "female"
	else:
		female = klass in _FEMALE_COMPANION_CLASSES
	var sex_raw := 0x0C if female else 0x0B
	var status_r := int(_array_at(game.get("member_status", []), klass, 0))
	var poisoned := bool(_array_at(game.get("member_poisoned", []), klass, false))
	var status := _status_to_dos(status_r, poisoned)
	var hp_max := clampi(int(_array_at(game.get("member_max_hp", []), klass, 100)), 1, _HP_MAX)
	var hp := clampi(int(_array_at(game.get("member_hp", []), klass, 100)), 0, hp_max)
	return {
		"hp": hp,
		"hp_max": hp_max,
		"xp": clampi(int(_array_at(game.get("member_xp", []), klass, 0)), 0, 9999),
		"str": clampi(int(_array_at(game.get("member_str", []), klass, 15)), 0, _STAT_MAX),
		"dex": clampi(int(_array_at(game.get("member_dex", []), klass, 15)), 0, _STAT_MAX),
		"int": clampi(int(_array_at(game.get("member_int", []), klass, 15)), 0, _STAT_MAX),
		"mp": clampi(int(_array_at(game.get("member_mp", []), klass, 0)), 0, 99),
		"unknown": 0 if is_leader else int(_COMPANION_UNKNOWN[klass]),
		"weapon": clampi(int(_array_at(game.get("member_weapons", []), klass, 0)), 0, 15),
		"armor": clampi(int(_array_at(game.get("member_armor", []), klass, 0)), 0, 7),
		"name": name,
		"sex": sex_raw,
		"class": klass,
		"status": status,
	}


static func _companion_name(klass: int, lang: String) -> String:
	if lang == "ko":
		return str(PartyRoster.COMPANION_NAMES_KO[klass])
	return str(PartyRoster.COMPANION_NAMES[klass])


static func _clamped_array(raw: Variant, size: int, hi: int) -> Array[int]:
	var out := _int_array(raw, size, 0)
	for i in out.size():
		out[i] = clampi(out[i], 0, hi)
	return out


static func _empty_player() -> Dictionary:
	return {
		"hp": 0, "hp_max": 0, "xp": 0, "str": 0, "dex": 0, "int": 0, "mp": 0,
		"unknown": 0, "weapon": 0, "armor": 0, "name": "", "sex": 0x0B, "class": 0, "status": 0x47,
	}


static func _write_player(bytes: PackedByteArray, offset: int, player: Dictionary, edition: String) -> void:
	_put_u16(bytes, offset, int(player.get("hp", 0)))
	_put_u16(bytes, offset + 2, int(player.get("hp_max", 0)))
	_put_u16(bytes, offset + 4, int(player.get("xp", 0)))
	_put_u16(bytes, offset + 6, int(player.get("str", 0)))
	_put_u16(bytes, offset + 8, int(player.get("dex", 0)))
	_put_u16(bytes, offset + 10, int(player.get("int", 0)))
	_put_u16(bytes, offset + 12, int(player.get("mp", 0)))
	_put_u16(bytes, offset + 14, int(player.get("unknown", 0)))
	_put_u16(bytes, offset + 16, int(player.get("weapon", 0)))
	_put_u16(bytes, offset + 18, int(player.get("armor", 0)))
	var name_bytes := encode_player_name(str(player.get("name", "")), edition)
	for i in 16:
		bytes[offset + 20 + i] = name_bytes[i] if i < name_bytes.size() else 0
	bytes[offset + 36] = int(player.get("sex", 0x0B)) & 0xFF
	bytes[offset + 37] = int(player.get("class", 0)) & 0xFF
	bytes[offset + 38] = int(player.get("status", 0x47)) & 0xFF


static func encode_player_name(name: String, edition: String) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(16)
	out.fill(0)
	var raw := name.strip_edges()
	if raw.is_empty():
		return out
	var encoded := (
		_encode_johab_name(raw) if edition == _DosImport.EDITION_KO else raw.to_ascii_buffer()
	)
	for i in mini(encoded.size(), 15):
		out[i] = encoded[i]
	return out


static func _encode_johab_name(text: String) -> PackedByteArray:
	var out := PackedByteArray()
	for i in text.length():
		var ch := text.unicode_at(i)
		if ch >= 0xAC00 and ch <= 0xD7A3:
			var s := ch - 0xAC00
			var cho := int(s / 588)
			var jung := int((s % 588) / 28)
			var jong := s % 28
			var lead := _johab_field_index(_JOHAB_CHO, cho)
			var mid := _johab_field_index(_JOHAB_JUNG, jung)
			var trail := _johab_field_index(_JOHAB_JONG, jong)
			if lead < 0 or mid < 0 or trail < 0:
				continue
			var code := 0x8000 | (lead << 10) | (mid << 5) | trail
			out.append((code >> 8) & 0xFF)
			out.append(code & 0xFF)
		elif ch >= 32 and ch < 127:
			out.append(ch)
	return out


static func _johab_field_index(table: Array, unicode_index: int) -> int:
	for i in table.size():
		if int(table[i]) == unicode_index:
			return i
	return -1


static func _encode_transport(world: Dictionary) -> int:
	var transport := int(world.get("transport", 0))
	var tile := int(world.get("transport_tile", -1))
	match transport:
		2:
			if tile >= 0x10 and tile <= 0x13:
				return tile
			return 0x10
		1:
			if tile == 0x14 or tile == 0x15:
				return tile
			return 0x14
		3:
			return 0x18
		_:
			return 0x1F


static func _status_to_dos(status: int, poisoned: bool) -> int:
	if poisoned or status == 1:
		return 0x50
	match status:
		2:
			return 0x53
		3:
			return 0x44
		_:
			return 0x47


static func _int_array(raw: Variant, size: int, fill: int) -> Array[int]:
	var out: Array[int] = []
	out.resize(size)
	out.fill(fill)
	if typeof(raw) != TYPE_ARRAY:
		return out
	var arr: Array = raw
	for i in mini(size, arr.size()):
		out[i] = int(arr[i])
	return out


static func _array_at(raw: Variant, index: int, fallback: Variant) -> Variant:
	if typeof(raw) != TYPE_ARRAY:
		return fallback
	var arr: Array = raw
	if index < 0 or index >= arr.size():
		return fallback
	return arr[index]


static func _file_in_dir(dir_path: String, wanted: String) -> String:
	var root := dir_path.strip_edges()
	if root.is_empty() or not DirAccess.dir_exists_absolute(root):
		return ""
	var dir := DirAccess.open(root)
	if dir == null:
		return ""
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not dir.current_is_dir() and name.to_lower() == wanted.to_lower():
			dir.list_dir_end()
			return root.path_join(name)
		name = dir.get_next()
	dir.list_dir_end()
	return ""


static func _write_bytes(path: String, bytes: PackedByteArray) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(bytes)
	f.close()
	return true


static func _put_u16(bytes: PackedByteArray, offset: int, value: int) -> void:
	bytes[offset] = value & 0xFF
	bytes[offset + 1] = (value >> 8) & 0xFF


static func _put_s16(bytes: PackedByteArray, offset: int, value: int) -> void:
	var v := value
	if v < 0:
		v = (v + 0x10000) & 0xFFFF
	_put_u16(bytes, offset, v)


static func _put_u32(bytes: PackedByteArray, offset: int, value: int) -> void:
	_put_u16(bytes, offset, value & 0xFFFF)
	_put_u16(bytes, offset + 2, (value >> 16) & 0xFFFF)


static func _put_s32(bytes: PackedByteArray, offset: int, value: int) -> void:
	var v := value
	if v < 0:
		v = (v + 0x100000000) & 0xFFFFFFFF
	_put_u32(bytes, offset, v)
