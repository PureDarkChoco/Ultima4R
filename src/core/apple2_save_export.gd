class_name Apple2SaveExport
extends RefCounted

## Ultima IV Apple II PRTY + ROST writer — reverse of Apple2SaveImport.

const _DosImport := preload("res://src/core/dos_save_import.gd")
const _DosExport := preload("res://src/core/dos_save_export.gd")
const _AppleImport := preload("res://src/core/apple2_save_import.gd")
const _Disk := preload("res://src/core/apple2_program_disk.gd")

## DOS orientation W,N,E,S → Apple N,E,S,W.
const _DOS_TO_APPLE_DIR: Array[int] = [1, 2, 3, 0]
const ROST_BYTES := 0x15A


static func export_configured(game: Dictionary, world: Dictionary) -> Dictionary:
	## Apple II is always English ASCII; flatten town/dungeon to world entrance.
	var classic_world := _DosExport.classic_world_from_remake(world)
	var party := _DosExport.party_from_remake(game, classic_world, _DosImport.EDITION_EN)
	if not bool(party.get("ok", false)):
		return {"ok": false, "error": "invalid"}
	_force_ascii_names(party, game)
	var prty := build_prty(party)
	var rost := build_rost(party)
	if prty.size() != _AppleImport.PRTY_BYTES or rost.size() < _AppleImport.ROST_MIN:
		return {"ok": false, "error": "invalid"}
	var monsters := _DosExport.build_monster_bytes(classic_world)
	## Surface LIST — classic cannot resume inside a dungeon from this export.
	var monster_name := "LIST"
	if GameState.apple2_program_includes_britannia():
		var path := GameState.apple2_dsk_path.strip_edges()
		if path.is_empty() or not FileAccess.file_exists(path):
			return {"ok": false, "error": "missing"}
		if not _Disk.write_prodos_named(path, "PRTY", prty):
			return {"ok": false, "error": "write"}
		if not _Disk.write_prodos_named(path, "ROST", rost):
			return {"ok": false, "error": "write"}
		_Disk.write_prodos_named(path, monster_name, monsters)
		return {
			"ok": true,
			"path": path,
			"edition": _DosImport.EDITION_EN,
			"summary": _DosImport.summary(party),
		}
	if not GameState.apple2_britannia_path_committed():
		return {"ok": false, "error": "unset"}
	if GameState.apple2_britannia_path_missing():
		return {"ok": false, "error": "missing"}
	var dsk := GameState.apple2_britannia_dsk_path.strip_edges()
	if not _Disk.write_catalog_file(dsk, "PRTY", prty):
		return {"ok": false, "error": "write"}
	if not _Disk.write_catalog_file(dsk, "ROST", rost):
		return {"ok": false, "error": "write"}
	_Disk.write_catalog_file(dsk, monster_name, monsters)
	return {
		"ok": true,
		"path": dsk,
		"edition": _DosImport.EDITION_EN,
		"summary": _DosImport.summary(party),
	}


static func build_prty(party: Dictionary) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(_AppleImport.PRTY_BYTES)
	out.fill(0)
	var in_dungeon := int(party.get("location", 0)) >= 0x11
	var x := int(party.get("x", 0))
	var y := int(party.get("y", 0))
	if in_dungeon:
		out[0] = int(party.get("dngx", 0)) & 0xFF
		out[1] = int(party.get("dngy", 0)) & 0xFF
		out[0x08] = x & 0xFF
		out[0x09] = y & 0xFF
		out[0x0B] = 0x03 ## dungeon map type
	else:
		out[0] = x & 0xFF
		out[1] = y & 0xFF
		out[0x08] = x & 0xFF
		out[0x09] = y & 0xFF
		out[0x0B] = 0x00
	out[0x0A] = int(party.get("location", 0)) & 0xFF
	out[0x0C] = int(party.get("dnglevel", 0)) & 0xFF
	out[0x0D] = 1 if int(party.get("balloon_or_torch", 0)) != 0 and int(party.get("transport", 0)) == 0x18 else 0
	out[0x0E] = int(party.get("transport", 0x1F)) & 0xFF
	out[0x0F] = int(party.get("members", 1)) & 0xFF
	out[0x10] = _DOS_TO_APPLE_DIR[clampi(int(party.get("orientation", 0)), 0, 3)] & 0xFF
	out[0x11] = int(party.get("balloon_or_torch", 0)) & 0xFF if in_dungeon else out[0x0D]
	out[0x12] = int(party.get("trammel", 0)) & 0xFF
	out[0x13] = int(party.get("felucca", 0)) & 0xFF
	out[0x15] = int(party.get("lb_intro", 0)) & 0xFF
	out[0x16] = int(party.get("lastcamp", 0)) & 0xFF
	out[0x17] = int(party.get("lastvirtue", 0)) & 0xFF
	out[0x19] = int(party.get("lastmeditation", 0)) & 0xFF
	out[0x1A] = int(party.get("lastreagent", 0)) & 0xFF
	_write_bcd(out, 0x1B, 1, clampi(int(party.get("ship_hull", 50)), 0, 99))
	_write_bcd(out, 0x1C, 4, maxi(0, int(party.get("moves", 0))))
	return out


static func build_rost(party: Dictionary) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(ROST_BYTES)
	out.fill(0)
	var players: Array = party.get("players", [])
	## All 8 roster rows: active party first, then unjoined companions (so they can
	## still be recruited), same as the original ROST.
	for i in _DosImport.PLAYER_COUNT:
		if i >= players.size() or typeof(players[i]) != TYPE_DICTIONARY:
			continue
		var row: Dictionary = players[i]
		if str(row.get("name", "")).is_empty():
			continue
		_write_character(out, i * _AppleImport.ROST_CHAR, row)
	_write_bcd(out, 0x110, 3, maxi(0, int(party.get("food", 0))))
	_write_bcd(out, 0x113, 2, maxi(0, int(party.get("gold", 0))))
	var karma: Array = _int_list(party.get("karma", []), 8)
	for i in 8:
		_write_bcd(out, 0x100 + i, 1, clampi(int(karma[i]), 0, 99))
	_write_bcd(out, 0x108, 1, clampi(int(party.get("torches", 0)), 0, 99))
	_write_bcd(out, 0x109, 1, clampi(int(party.get("gems", 0)), 0, 99))
	_write_bcd(out, 0x10A, 1, clampi(int(party.get("keys", 0)), 0, 99))
	_write_bcd(out, 0x10B, 1, clampi(int(party.get("sextants", 0)), 0, 99))
	out[0x10C] = _reverse_bits(int(party.get("stones", 0)) & 0xFF)
	out[0x10D] = _reverse_bits(int(party.get("runes", 0)) & 0xFF)
	_write_items(out, int(party.get("items", 0)))
	var armor: Array = _int_list(party.get("armor", []), 8)
	for i in 8:
		_write_bcd(out, 0x118 + i, 1, clampi(int(armor[i]), 0, 99))
	var weapons: Array = _int_list(party.get("weapons", []), 16)
	for i in 16:
		_write_bcd(out, 0x120 + i, 1, clampi(int(weapons[i]), 0, 99))
	var reagents: Array = _int_list(party.get("reagents", []), 8)
	for i in 8:
		_write_bcd(out, 0x138 + i, 1, clampi(int(reagents[i]), 0, 99))
	var mixtures: Array = _int_list(party.get("mixtures", []), 26)
	for i in 26:
		_write_bcd(out, 0x140 + i, 1, clampi(int(mixtures[i]), 0, 99))
	return out


static func _force_ascii_names(party: Dictionary, game: Dictionary) -> void:
	var players: Array = party.get("players", [])
	if players.is_empty():
		return
	var en := str(game.get("player_name", "")).strip_edges()
	if en.is_empty():
		en = "Avatar"
	## Strip non-ASCII from avatar; companions already English class names from EN edition.
	var clean := ""
	for i in en.length():
		var c := en.unicode_at(i)
		if c >= 32 and c < 127:
			clean += String.chr(c)
	if clean.is_empty():
		clean = "Avatar"
	if typeof(players[0]) == TYPE_DICTIONARY:
		players[0]["name"] = clean


static func _write_character(rost: PackedByteArray, offset: int, player: Dictionary) -> void:
	## Apple II stores name/sex/status as high-bit ASCII (bit7 set). Writing
	## DOS-style low ASCII makes Ultima IV treat the party as wiped.
	var name := str(player.get("name", "Avatar")).to_ascii_buffer()
	for i in 16:
		if i < name.size() and int(name[i]) != 0:
			rost[offset + i] = (int(name[i]) & 0x7F) | 0x80
		else:
			rost[offset + i] = 0
	## Native Apple sex codes: '\' male, '{' female (import also accepts 0x0B/0x0C).
	var sex := int(player.get("sex", 0x0B))
	if sex == 0x0C or sex == 0x7B:
		rost[offset + 0x10] = 0x7B
	else:
		rost[offset + 0x10] = 0x5C
	rost[offset + 0x11] = int(player.get("class", 0)) & 0xFF
	var status := int(player.get("status", 0x47)) & 0x7F
	if status not in [0x47, 0x50, 0x53, 0x44]:
		status = 0x47
	rost[offset + 0x12] = status | 0x80
	_write_bcd(rost, offset + 0x13, 1, clampi(int(player.get("str", 0)), 0, 99))
	_write_bcd(rost, offset + 0x14, 1, clampi(int(player.get("dex", 0)), 0, 99))
	_write_bcd(rost, offset + 0x15, 1, clampi(int(player.get("int", 0)), 0, 99))
	_write_bcd(rost, offset + 0x16, 1, clampi(int(player.get("mp", 0)), 0, 99))
	rost[offset + 0x17] = int(player.get("unknown", 0)) & 0xFF
	_write_bcd(rost, offset + 0x18, 2, clampi(maxi(0, int(player.get("hp", 0))), 0, 9999))
	_write_bcd(rost, offset + 0x1A, 2, clampi(maxi(1, int(player.get("hp_max", 100))), 1, 9999))
	_write_bcd(rost, offset + 0x1C, 2, clampi(maxi(0, int(player.get("xp", 0))), 0, 9999))
	rost[offset + 0x1E] = int(player.get("weapon", 0)) & 0xFF
	rost[offset + 0x1F] = int(player.get("armor", 0)) & 0xFF


static func _write_items(rost: PackedByteArray, items: int) -> void:
	var bbc := 0
	if (items & GameState.ITEM_CANDLE) != 0:
		bbc |= 0x01
	if (items & GameState.ITEM_BOOK) != 0:
		bbc |= 0x02
	if (items & GameState.ITEM_BELL) != 0:
		bbc |= 0x04
	if (items & GameState.ITEM_CANDLE_USED) != 0:
		bbc |= 0x10
	if (items & GameState.ITEM_BOOK_USED) != 0:
		bbc |= 0x20
	if (items & GameState.ITEM_BELL_USED) != 0:
		bbc |= 0x40
	rost[0x10E] = bbc
	var key := 0
	if (items & GameState.ITEM_KEY_C) != 0:
		key |= 0x01
	if (items & GameState.ITEM_KEY_L) != 0:
		key |= 0x02
	if (items & GameState.ITEM_KEY_T) != 0:
		key |= 0x04
	rost[0x10F] = key
	rost[0x115] = 1 if (items & GameState.ITEM_HORN) != 0 else 0
	rost[0x116] = 1 if (items & GameState.ITEM_WHEEL) != 0 else 0
	if (items & GameState.ITEM_SKULL_DESTROYED) != 0:
		rost[0x117] = 0xFF
	elif (items & GameState.ITEM_SKULL) != 0:
		rost[0x117] = 1
	else:
		rost[0x117] = 0


static func _write_bcd(bytes: PackedByteArray, offset: int, count: int, value: int) -> void:
	var v := maxi(0, value)
	var digits: Array[int] = []
	for _i in count:
		digits.append(v % 100)
		v = int(v / 100)
	digits.reverse()
	for i in count:
		var d := digits[i]
		bytes[offset + i] = ((d / 10) << 4) | (d % 10)


static func _reverse_bits(value: int) -> int:
	var out := 0
	for i in 8:
		if (value & (1 << i)) != 0:
			out |= 1 << (7 - i)
	return out


static func _int_list(raw: Variant, size: int) -> Array:
	var out: Array = []
	out.resize(size)
	out.fill(0)
	if typeof(raw) != TYPE_ARRAY:
		return out
	var arr: Array = raw
	for i in mini(size, arr.size()):
		out[i] = int(arr[i])
	return out
