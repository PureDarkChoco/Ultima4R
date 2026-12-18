extends Node

const DosImport := preload("res://src/core/dos_save_import.gd")
const DosExport := preload("res://src/core/dos_save_export.gd")
const AppleExport := preload("res://src/core/apple2_save_export.gd")
const AppleImport := preload("res://src/core/apple2_save_import.gd")
const Save := preload("res://src/core/save_game.gd")
const JournalData := preload("res://src/core/journal.gd")


func _ready() -> void:
	var test_dir := "user://dos_import_test"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(test_dir))
	var bytes := _fixture()
	var file := FileAccess.open(test_dir.path_join("party.sav"), FileAccess.WRITE)
	assert(file != null)
	file.store_buffer(bytes)
	file.close()
	## Invalid optional files must be ignored, not make PARTY.SAV unusable.
	file = FileAccess.open(test_dir.path_join("monsters.sav"), FileAccess.WRITE)
	assert(file != null)
	file.store_8(1)
	file.close()

	var result := DosImport.import_from_data_dir(test_dir)
	assert(bool(result.get("ok", false)))
	assert(str(result.get("edition", "")) == DosImport.EDITION_EN)
	var party: Dictionary = result["party"]
	assert(str(party.get("edition", "")) == DosImport.EDITION_EN)
	assert(int(party["moves"]) == 12345)
	assert(int(party["gold"]) == 789)
	assert(int(party["runes"]) == 0x03)
	assert(int(party["stones"]) == 0x05)
	var game: Dictionary = result["game"]
	assert(str(game["player_name"]) == "Sol")
	assert(str(game["player_name_ko"]) == "Sol")
	assert(str(game["player_sex"]) == "female")
	assert(int(game["player_class"]) == 2)
	assert((game["party_order"] as Array) == [2])
	var world: Dictionary = result["world"]
	assert(not bool(world["in_dungeon"]))
	assert(int(world["transport"]) == 3)
	assert((world["creatures"] as Array).is_empty())
	assert(str((result["summary"] as Dictionary).get("edition", "")) == DosImport.EDITION_EN)

	## Unused slots with high-bit junk must not flip English saves to KO (export
	## would then write Johab Hangul names that look corrupted in English DOS).
	var junked := bytes.duplicate()
	for slot in range(1, DosImport.PLAYER_COUNT):
		var base := 8 + slot * DosImport.PLAYER_BYTES + 20
		for j in 16:
			junked[base + j] = 0xA0 + ((slot * 3 + j) % 80)
	assert(str(DosImport.detect_edition(junked)) == DosImport.EDITION_EN)

	## A valid optional table restores the current creature/object tiles.
	file = FileAccess.open(test_dir.path_join("monsters.sav"), FileAccess.WRITE)
	assert(file != null)
	var monsters := PackedByteArray()
	monsters.resize(DosImport.MONSTERS_BYTES)
	monsters.fill(0)
	monsters[0] = 192
	monsters[0x20] = 40
	monsters[0x40] = 41
	monsters[0x60] = 193
	monsters[8] = 24
	monsters[0x20 + 8] = 42
	monsters[0x40 + 8] = 43
	monsters[0x60 + 8] = 24
	file.store_buffer(monsters)
	file.close()
	result = DosImport.import_from_data_dir(test_dir)
	assert(bool(result.get("ok", false)))
	world = result["world"]
	assert(int((world["creatures"] as Array)[0]["t"]) == 192)
	assert(int((world["overlays"] as Array)[0]["t"]) == 24)

	var gs := get_node_or_null("/root/GameState")
	assert(gs != null)
	gs.reset_party()
	gs.apply_save_dict(game, Save.VERSION)
	JournalData.seed_dos_import(gs)
	assert(gs.player_name == "Sol")
	assert(gs.moves == 12345)
	assert(gs.journal_known_virtues & 0x07 == 0x07)
	assert(JournalData.has_entry_id(gs, "britannia.start.runes"))
	assert(JournalData.has_entry_id(gs, "britannia.start.stones"))
	var save := Save.build_save(
		gs.to_save_dict(), world, gs.player_name,
		gs.moves, gs.player_class, {"kind": "britannia"}
	)
	assert(Save.is_loadable(save))
	var roundtrip: Variant = JSON.parse_string(JSON.stringify(save))
	assert(typeof(roundtrip) == TYPE_DICTIONARY)
	assert(Save.is_loadable(roundtrip as Dictionary))
	if "--slot-write" in OS.get_cmdline_user_args():
		## Run this branch with an isolated HOME so no real player slot is touched.
		assert(Save.write_slot(1, save))
		var loaded := Save.read_slot(1)
		assert(Save.is_loadable(loaded))
		assert(str((loaded["game"] as Dictionary)["player_name"]) == "Sol")
		assert(Save.delete_slot(1))

	## Korean DOS (NSM53): Johab avatar name + Abyss cell stored in x/y.
	file = FileAccess.open(test_dir.path_join("party.sav"), FileAccess.WRITE)
	assert(file != null)
	file.store_buffer(_fixture_korean_abyss())
	file.close()
	result = DosImport.import_from_data_dir(test_dir)
	assert(bool(result.get("ok", false)))
	assert(str(result.get("edition", "")) == DosImport.EDITION_KO)
	party = result["party"]
	assert(str((party["players"] as Array)[0]["name"]) == "카마로")
	game = result["game"]
	assert(str(game["player_name"]) == "카마로")
	assert(str(game["player_name_ko"]) == "카마로")
	assert(int(game["player_class"]) == 6)
	world = result["world"]
	assert(bool(world["in_dungeon"]))
	assert(str(world["dungeon_id"]) == "abyss")
	assert(int(world["dungeon_x"]) == 7)
	assert(int(world["dungeon_y"]) == 7)
	assert(int(world["dungeon_z"]) == 7)
	assert(str((result["summary"] as Dictionary).get("name", "")) == "카마로")

	assert(not bool(DosImport.parse_party(PackedByteArray([1, 2, 3])).get("ok", false)))

	## Export remake → PARTY.SAV roundtrip (Korean install: Hangul .TLK marker).
	var export_dir := "user://dos_export_test"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(export_dir))
	file = FileAccess.open(export_dir.path_join("PARTY.SAV"), FileAccess.WRITE)
	assert(file != null)
	file.store_buffer(_fixture_korean_abyss())
	file.close()
	## Minimal Johab talk so install detection sees KO (not PARTY alone).
	file = FileAccess.open(export_dir.path_join("BRITAIN.TLK"), FileAccess.WRITE)
	assert(file != null)
	file.store_buffer(PackedByteArray([0xC4, 0x61, 0xA0, 0x61, 0x9D, 0xA1]))
	file.close()
	## Abyss remake save exports outdoors on safe grass (entrance +2x, −1y).
	assert(bool(world.get("in_dungeon", false)))
	var exported := DosExport.export_to_data_dir(export_dir, game, world)
	assert(bool(exported.get("ok", false)))
	assert(str(exported.get("edition", "")) == DosImport.EDITION_KO)
	var reimport := DosImport.import_from_data_dir(export_dir)
	assert(bool(reimport.get("ok", false)))
	assert(str((reimport["game"] as Dictionary).get("player_name", "")) == "카마로")
	assert(not bool((reimport["world"] as Dictionary).get("in_dungeon", false)))
	assert(int((reimport["world"] as Dictionary).get("x", -1)) == 235)
	assert(int((reimport["world"] as Dictionary).get("y", -1)) == 232)
	## Johab encode roundtrip via party parse.
	var johab := DosExport.encode_player_name("카마로", DosImport.EDITION_KO)
	assert(johab.size() == 16)
	assert(johab[0] == 0xC4 and johab[1] == 0x61)
	## English edition uses ASCII English name, not Hangul.
	var en_party := DosExport.party_from_remake(
		{"player_name": "Sol", "player_name_ko": "카마로", "party_order": [2], "player_sex": "male"},
		{"x": 10, "y": 20, "in_city": false, "in_dungeon": false},
		DosImport.EDITION_EN
	)
	assert(str((en_party["players"] as Array)[0]["name"]) == "Sol")

	## English install (.TLK ASCII) must export ASCII even if PARTY.SAV is Johab-polluted.
	var en_dir := "user://dos_export_en_test"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(en_dir))
	file = FileAccess.open(en_dir.path_join("PARTY.SAV"), FileAccess.WRITE)
	assert(file != null)
	file.store_buffer(_fixture_korean_abyss())
	file.close()
	file = FileAccess.open(en_dir.path_join("BRITAIN.TLK"), FileAccess.WRITE)
	assert(file != null)
	file.store_buffer("Hello town talk".to_ascii_buffer())
	file.close()
	assert(str(DosExport.detect_target_edition(en_dir)) == DosImport.EDITION_EN)
	var en_game := {
		"player_name": "Sol",
		"player_name_ko": "카마로",
		"party_order": [6, 5],
		"player_sex": "male",
		"gold": 123456,
		"food": 5000,
		"karma": [10, 20, 30, 40, 50, 60, 70, 200],
		"member_hp": [200, 300, 300, 200, 200, 250, 180, 100],
		"member_max_hp": [200, 300, 300, 200, 200, 300, 200, 100],
		"member_xp": [125, 240, 205, 175, 110, 325, 150, 5],
		"member_str": [9, 16, 20, 17, 15, 17, 16, 11],
		"member_dex": [12, 19, 15, 16, 16, 14, 15, 12],
		"member_int": [20, 13, 11, 13, 12, 17, 15, 10],
		"member_mp": [20, 6, 0, 3, 3, 4, 7, 0],
		"member_weapons": [1, 3, 5, 2, 4, 6, 6, 1],
		"member_armor": [1, 1, 2, 1, 2, 3, 2, 1],
		"member_status": [0, 0, 0, 0, 0, 0, 0, 0],
		"member_poisoned": [false, false, false, false, false, false, false, false],
	}
	var en_world := {
		"x": 10, "y": 20, "in_city": false, "in_dungeon": false,
		"creatures": [{"x": 11, "y": 21, "t": 128, "f": 2}, {"x": 12, "y": 22, "t": 192}],
		"overlays": [{"x": 13, "y": 23, "t": 16}, {"x": 14, "y": 24, "t": 20}],
	}
	var en_exported := DosExport.export_to_data_dir(en_dir, en_game, en_world)
	assert(bool(en_exported.get("ok", false)))
	assert(str(en_exported.get("edition", "")) == DosImport.EDITION_EN)
	var en_bytes := FileAccess.get_file_as_bytes(en_dir.path_join("PARTY.SAV"))
	assert(en_bytes.slice(8 + 20, 8 + 23).get_string_from_ascii() == "Sol")
	var en_parsed := DosImport.parse_party(en_bytes)
	assert(bool(en_parsed.get("ok", false)))
	var en_players: Array = en_parsed["players"]
	## Active party first, then every unjoined companion with its classic name.
	assert(int(en_parsed["members"]) == 2)
	assert(str(en_players[1]["name"]) == "Dupre")
	assert(int(en_players[1]["class"]) == 5)
	assert(int(en_players[1]["sex"]) == 0x0B)
	assert(int(en_players[1]["hp"]) == 250)
	assert(int(en_players[1]["str"]) == 17)
	var en_names: Array[String] = []
	var en_classes: Dictionary = {}
	for p in en_players:
		en_names.append(str(p["name"]))
		en_classes[int(p["class"])] = true
		assert(int(p["status"]) == 0x47)
	assert(en_classes.size() == 8)
	assert(en_names.has("Mariah") and en_names.has("Katrina") and en_names.has("Iolo"))
	for p in en_players:
		if str(p["name"]) == "Mariah" or str(p["name"]) == "Katrina":
			assert(int(p["sex"]) == 0x0C)
		if str(p["name"]) == "Iolo":
			assert(int(p["sex"]) == 0x0B)
	## Caps: gold 9999, karma 99.
	assert(int(en_parsed["gold"]) == 9999)
	assert(int(en_parsed["food"]) == 5000)
	assert((en_parsed["karma"] as Array)[7] == 99)
	## Monster table: creatures 0..7 (pirate keeps facing), objects from slot 8.
	var mon_bytes := FileAccess.get_file_as_bytes(en_dir.path_join("MONSTERS.SAV"))
	assert(mon_bytes.size() == DosImport.MONSTERS_BYTES)
	assert(mon_bytes[0] == 130 and mon_bytes[0x20] == 11 and mon_bytes[0x40] == 21)
	assert(mon_bytes[1] == 192)
	assert(mon_bytes[2] == 0)
	assert(mon_bytes[8] == 16 and mon_bytes[0x20 + 8] == 13 and mon_bytes[0x60 + 8] != 0)
	assert(mon_bytes[9] == 20 and mon_bytes[0x60 + 9] != 0)
	var mon_table: Dictionary = DosImport._monster_table_from_bytes(mon_bytes)
	assert((mon_table["creatures"] as Array).size() == 2)
	assert((mon_table["overlays"] as Array).size() == 2)

	## Apple II ROST: all 8 rows with high-bit ASCII; PRTY/ROST re-import matches.
	var apple_party := DosExport.party_from_remake(en_game, en_world, DosImport.EDITION_EN)
	var apple_rost := AppleExport.build_rost(apple_party)
	var apple_prty := AppleExport.build_prty(apple_party)
	assert(apple_rost.size() == AppleExport.ROST_BYTES)
	var apple_rows := 0
	for row in 8:
		if int(apple_rost[row * 32]) != 0:
			apple_rows += 1
			assert((int(apple_rost[row * 32]) & 0x80) != 0)
			assert((int(apple_rost[row * 32 + 0x12]) & 0xFF) == 0xC7)
	assert(apple_rows == 8)
	var apple_back: Dictionary = AppleImport._party_from_disk(apple_prty, apple_rost)
	assert(bool(apple_back.get("ok", false)))
	assert(int(apple_back["members"]) == 2)
	assert(str((apple_back["players"] as Array)[1]["name"]) == "Dupre")
	assert(int(apple_back["gold"]) == 9999)

	DirAccess.remove_absolute(ProjectSettings.globalize_path(test_dir.path_join("party.sav")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(test_dir.path_join("monsters.sav")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(test_dir))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(export_dir.path_join("PARTY.SAV")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(export_dir.path_join("BRITAIN.TLK")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(export_dir.path_join("OUTMONST.SAV")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(export_dir.path_join("MONSTERS.SAV")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(export_dir))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(en_dir.path_join("PARTY.SAV")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(en_dir.path_join("BRITAIN.TLK")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(en_dir.path_join("MONSTERS.SAV")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(en_dir))
	print("DOS_IMPORT_TEST_OK")
	get_tree().quit()


func _fixture() -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(DosImport.PARTY_BYTES)
	out.fill(0)
	_put_u32(out, 4, 12345)
	var p := 8
	_put_u16(out, p, 250)
	_put_u16(out, p + 2, 300)
	_put_u16(out, p + 4, 456)
	_put_u16(out, p + 6, 21)
	_put_u16(out, p + 8, 22)
	_put_u16(out, p + 10, 23)
	_put_u16(out, p + 12, 24)
	_put_u16(out, p + 16, 4)
	_put_u16(out, p + 18, 3)
	var name := "Sol".to_ascii_buffer()
	for i in name.size():
		out[p + 20 + i] = name[i]
	out[p + 36] = 0x0C
	out[p + 37] = 2
	out[p + 38] = 0x47
	_put_u32(out, 0x140, 23456)
	_put_u16(out, 0x144, 789)
	for i in 8:
		_put_u16(out, 0x146 + i * 2, 0 if i == 0 else 50)
	_put_u16(out, 0x156, 7)
	_put_u16(out, 0x158, 8)
	_put_u16(out, 0x15A, 9)
	_put_u16(out, 0x15C, 1)
	_put_u16(out, 0x1D2, 0x0007)
	out[0x1D4] = 86
	out[0x1D5] = 107
	out[0x1D6] = 0x05
	out[0x1D7] = 0x03
	_put_u16(out, 0x1D8, 1)
	_put_u16(out, 0x1DA, 0x18)
	_put_u16(out, 0x1DC, 1)
	_put_u16(out, 0x1DE, 3)
	_put_u16(out, 0x1E0, 4)
	_put_u16(out, 0x1E2, 50)
	_put_u16(out, 0x1E4, 1)
	_put_u16(out, 0x1F2, 0xFFFF)
	_put_u16(out, 0x1F4, 0)
	return out


func _fixture_korean_abyss() -> PackedByteArray:
	## Minimal Korean DOS save: Johab "카마로", Abyss L8 with cell in x/y.
	var out := PackedByteArray()
	out.resize(DosImport.PARTY_BYTES)
	out.fill(0)
	_put_u32(out, 4, 100)
	var p := 8
	_put_u16(out, p, 800)
	_put_u16(out, p + 2, 800)
	_put_u16(out, p + 4, 8500)
	_put_u16(out, p + 6, 40)
	_put_u16(out, p + 8, 40)
	_put_u16(out, p + 10, 40)
	_put_u16(out, p + 12, 40)
	_put_u16(out, p + 16, 13)
	_put_u16(out, p + 18, 7)
	## 카마로 in Johab (same bytes as NSM53 PARTY.SAV).
	var johab := PackedByteArray([0xC4, 0x61, 0xA0, 0x61, 0x9D, 0xA1])
	for i in johab.size():
		out[p + 20 + i] = johab[i]
	out[p + 36] = 0x0B
	out[p + 37] = 6
	out[p + 38] = 0x47
	_put_u32(out, 0x140, 30000)
	_put_u16(out, 0x144, 100)
	_put_u16(out, 0x1D2, 0x1FFD)
	out[0x1D4] = 7
	out[0x1D5] = 7
	out[0x1D6] = 0xFF
	out[0x1D7] = 0xFF
	_put_u16(out, 0x1D8, 1)
	_put_u16(out, 0x1DA, 0x1F)
	_put_u16(out, 0x1DC, 31)
	_put_u16(out, 0x1E2, 50)
	_put_u16(out, 0x1E4, 1)
	out[0x1EE] = 0xE9
	out[0x1EF] = 0xE9
	_put_u16(out, 0x1F0, 2)
	_put_u16(out, 0x1F2, 7)
	_put_u16(out, 0x1F4, 0x18)
	return out


func _put_u16(bytes: PackedByteArray, offset: int, value: int) -> void:
	bytes[offset] = value & 0xFF
	bytes[offset + 1] = (value >> 8) & 0xFF


func _put_u32(bytes: PackedByteArray, offset: int, value: int) -> void:
	_put_u16(bytes, offset, value & 0xFFFF)
	_put_u16(bytes, offset + 2, (value >> 16) & 0xFFFF)
