class_name Apple2ProgramDisk
extends RefCounted

## Ultima IV Apple II Program graphics — DOS 3.3 SHP0 / SHP1 on a .dsk,
## or the same banks inside a ProDOS hard-disk image (.po / .hdv).
## ProDOS ports name those banks S.HP0 / S.HP1. Town SHP0/SHP1 are smaller
## and are not the program tile banks.

const DSK_SIZE := 143360
const PRODOS_BLOCK := 512
const PRODOS_MAX_BYTES := 64 * 1024 * 1024
const BANK_SIZE := 4096
const TILE_COUNT := 256
const SRC_W := 14
const SRC_H := 16
const MONO_W := 28
const MONO_H := 32
const MONO_DIM := 63 ## Mariani half-scanline: (255 & 0xFC) >> 2
const CACHE_DIR := "user://apple2"
const PACK_PATH := "user://apple2/shapes.u4hgr"
const HUE_PATH := "user://apple2/hue_monitor.bin"
const PACK_MAGIC := "U4HG"
const PACK_VERSION := 1
const HUE_BYTES := 4 * 4096 * 3

const CHROMA_GAIN := 7.438011255
const CHROMA_0 := -0.7318893645
const CHROMA_1 := 1.2336442711
const LUMA_GAIN := 13.71331570
const LUMA_0 := -0.3961075449
const LUMA_1 := 1.1044202472
const SIGNAL_GAIN := 7.614490548
const SIGNAL_0 := -0.2718798058
const SIGNAL_1 := 0.7465656072
const I_TO_R := 0.956
const I_TO_G := -0.272
const I_TO_B := -1.105
const Q_TO_R := 0.621
const Q_TO_G := -0.647
const Q_TO_B := 1.702


static func dsk_file_key(path: String) -> String:
	if path.is_empty() or not FileAccess.file_exists(path):
		return ""
	return "%s:%d:%d" % [path, _file_len(path), FileAccess.get_modified_time(path)]


static func _file_len(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0
	var n := int(f.get_length())
	f.close()
	return n


static func is_dsk_image(path: String) -> bool:
	if path.is_empty() or not FileAccess.file_exists(path):
		return false
	return _file_len(path) == DSK_SIZE


static func catalog_names(path: String) -> PackedStringArray:
	var dsk := _read_dsk(path)
	if dsk.is_empty():
		return PackedStringArray()
	var names := PackedStringArray()
	for row in _catalog_files(dsk):
		names.append(str(row["name"]))
	return names


static func read_catalog_file(path: String, wanted: String) -> PackedByteArray:
	## Raw DOS 3.3 file bytes (sector data, including a binary load header).
	var dsk := _read_dsk(path)
	if dsk.is_empty():
		return PackedByteArray()
	var key := wanted.strip_edges().to_upper()
	if key.is_empty():
		return PackedByteArray()
	for row in _catalog_files(dsk):
		if str(row["name"]).strip_edges().to_upper() != key:
			continue
		return _read_dos33_file(dsk, int(row["t"]), int(row["s"]))
	return PackedByteArray()


static func is_prodos_image(path: String) -> bool:
	## Header check only. .po and .hdv are raw ProDOS blocks; 2IMG wraps the same.
	if path.is_empty() or not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var n := int(f.get_length())
	if n < PRODOS_BLOCK * 3 or n > PRODOS_MAX_BYTES:
		f.close()
		return false
	var magic := f.get_buffer(4)
	if magic.get_string_from_ascii() == "2IMG":
		if n < 64:
			f.close()
			return false
		f.seek(8)
		var header := int(f.get_8()) | (int(f.get_8()) << 8)
		f.seek(24)
		var data_off := int(f.get_32())
		var data_len := int(f.get_32())
		f.close()
		if data_off < header or data_len < PRODOS_BLOCK * 3 or data_off + data_len > n:
			return false
		return _prodos_header_at(path, data_off, data_len)
	f.close()
	if n % PRODOS_BLOCK != 0:
		return false
	return _prodos_header_at(path, 0, n)


static func read_prodos_named(path: String, wanted: String) -> PackedByteArray:
	## File bytes from a ProDOS image. Britannia copies win over same-named files elsewhere.
	var image := _read_prodos_image(path)
	if image.is_empty():
		return PackedByteArray()
	var want := wanted.strip_edges().to_upper()
	if want.is_empty():
		return PackedByteArray()
	var best := {"rank": -1}
	_prodos_find_named(image, 2, "", want, best, {})
	var bytes: Variant = best.get("bytes", PackedByteArray())
	if typeof(bytes) != TYPE_PACKED_BYTE_ARRAY:
		return PackedByteArray()
	return bytes


static func write_prodos_named(path: String, wanted: String, data: PackedByteArray) -> bool:
	## Overwrite an existing ProDOS file in place when the new payload fits.
	var want := wanted.strip_edges().to_upper()
	if path.is_empty() or want.is_empty() or data.is_empty():
		return false
	var meta := _prodos_image_meta(path)
	if meta.is_empty():
		return false
	var image: PackedByteArray = meta["image"]
	var best := {"rank": -1}
	_prodos_find_named_meta(image, 2, "", want, best, {})
	if int(best.get("rank", -1)) < 0:
		return false
	var key := int(best.get("key", 0))
	var storage := int(best.get("storage", 0))
	var eof := int(best.get("eof", 0))
	var dir_block := int(best.get("dir_block", 0))
	var entry_off := int(best.get("entry_off", 0))
	if key <= 0 or eof <= 0 or data.size() > eof:
		return false
	if not _write_prodos_file(image, key, storage, data, eof):
		return false
	## Shrink or keep EOF in the directory entry.
	if dir_block > 0 and entry_off > 0:
		var off := dir_block * PRODOS_BLOCK + entry_off
		if off + 0x18 <= image.size():
			image[off + 0x15] = data.size() & 0xFF
			image[off + 0x16] = (data.size() >> 8) & 0xFF
			image[off + 0x17] = (data.size() >> 16) & 0xFF
	return _write_prodos_image(path, image, meta)


static func write_catalog_file(path: String, wanted: String, payload: PackedByteArray) -> bool:
	## Overwrite a DOS 3.3 catalog file, preserving its 4-byte binary load header.
	var want := wanted.strip_edges().to_upper()
	if path.is_empty() or want.is_empty() or payload.is_empty():
		return false
	var dsk := _read_dsk(path)
	if dsk.is_empty():
		return false
	var start_t := -1
	var start_s := -1
	for row in _catalog_files(dsk):
		if str(row["name"]).strip_edges().to_upper() != want:
			continue
		start_t = int(row["t"])
		start_s = int(row["s"])
		break
	if start_t < 0:
		return false
	var raw := _read_dos33_file(dsk, start_t, start_s)
	if raw.size() < 4:
		return false
	var load0 := int(raw[0])
	var load1 := int(raw[1])
	var new_raw := PackedByteArray()
	new_raw.append(load0)
	new_raw.append(load1)
	new_raw.append(payload.size() & 0xFF)
	new_raw.append((payload.size() >> 8) & 0xFF)
	new_raw.append_array(payload)
	## Fit into the existing sector chain (old file bytes including header).
	var capacity := raw.size()
	if new_raw.size() > capacity:
		return false
	while new_raw.size() < capacity:
		new_raw.append(0)
	if not _write_dos33_file(dsk, start_t, start_s, new_raw):
		return false
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(dsk)
	f.close()
	return true

static func _prodos_header_at(path: String, data_off: int, data_len: int) -> bool:
	if data_len < PRODOS_BLOCK * 3 or data_len % PRODOS_BLOCK != 0:
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	f.seek(data_off + PRODOS_BLOCK * 2)
	var b := f.get_buffer(PRODOS_BLOCK)
	f.close()
	if b.size() < PRODOS_BLOCK:
		return false
	var storage := (int(b[4]) >> 4) & 0x0F
	var nlen := int(b[4]) & 0x0F
	if storage != 0x0F or nlen < 1 or nlen > 15:
		return false
	return int(b[0x23]) == 0x27 and int(b[0x24]) > 0


static func looks_like_program_dsk(path: String) -> bool:
	if not find_shp_ts(path).is_empty():
		return true
	return _prodos_shape_banks(path).size() == 2


static func looks_like_britannia_dsk(path: String) -> bool:
	## Side C carries the surface map and camp/talk files. Program has SHP0/SHP1
	## and none of these names.
	var have := {}
	for raw in catalog_names(path):
		have[str(raw).strip_edges().to_upper()] = true
	if have.is_empty() or have.has("SHP0") or have.has("SHP1"):
		return false
	for req in ["TMAP", "CAMP", "TLST", "PRTY"]:
		if not have.has(req):
			return false
	return true


static func find_shp_ts(path: String) -> Dictionary:
	## { "SHP0": Vector2i(t,s), "SHP1": Vector2i(t,s) } or empty.
	var dsk := _read_dsk(path)
	if dsk.is_empty():
		return {}
	var out := {}
	for row in _catalog_files(dsk):
		var key := _shp_key(str(row["name"]))
		if key.is_empty():
			continue
		out[key] = Vector2i(int(row["t"]), int(row["s"]))
	if out.has("SHP0") and out.has("SHP1"):
		return out
	return {}


static func extract_banks(path: String) -> Array:
	## [shp0, shp1] PackedByteArray, or empty Array on failure.
	var dos := _extract_dos_banks(path)
	if dos.size() == 2:
		return dos
	var banks := _prodos_shape_banks(path)
	if banks.size() != 2:
		return []
	return expand_derived_field_tiles(banks[0], banks[1])


static func _extract_dos_banks(path: String) -> Array:
	var dsk := _read_dsk(path)
	if dsk.is_empty():
		return []
	var loc := {}
	for row in _catalog_files(dsk):
		var key := _shp_key(str(row["name"]))
		if key.is_empty():
			continue
		loc[key] = Vector2i(int(row["t"]), int(row["s"]))
	if not loc.has("SHP0") or not loc.has("SHP1"):
		return []
	var shp0 := _binary_payload(_read_dos33_file(dsk, loc["SHP0"].x, loc["SHP0"].y))
	var shp1 := _binary_payload(_read_dos33_file(dsk, loc["SHP1"].x, loc["SHP1"].y))
	if shp0.size() != BANK_SIZE or shp1.size() != BANK_SIZE:
		return []
	return expand_derived_field_tiles(shp0, shp1)


static func expand_derived_field_tiles(shp0: PackedByteArray, shp1: PackedByteArray) -> Array:
	## Stock SHP0/SHP1 store one field pattern (tile 68) and leave 69–71 blank.
	## Language-card setup copies that pattern into energy/fire/sleep by
	## toggling the HGR high bit (green/purple ↔ orange/blue) and swapping
	## the left/right bytes (complementary color). 4am LC dumps already have
	## all four filled — leave those alone.
	if shp0.size() != BANK_SIZE or shp1.size() != BANK_SIZE:
		return [shp0, shp1]
	if (
		_tile_has_ink(shp0, shp1, 69)
		and _tile_has_ink(shp0, shp1, 70)
		and _tile_has_ink(shp0, shp1, 71)
	):
		return [shp0, shp1]
	var src := -1
	for tid in range(68, 72):
		if _tile_has_ink(shp0, shp1, tid):
			src = tid
			break
	if src < 0:
		return [shp0, shp1]
	for y in SRC_H:
		var i := y * TILE_COUNT + src
		var bl := int(shp0[i]) & 0x7F
		var br := int(shp1[i]) & 0x7F
		var o68 := y * TILE_COUNT + 68
		var o69 := y * TILE_COUNT + 69
		var o70 := y * TILE_COUNT + 70
		var o71 := y * TILE_COUNT + 71
		shp0[o68] = bl
		shp1[o68] = br
		shp0[o69] = br | 0x80
		shp1[o69] = bl | 0x80
		shp0[o70] = bl | 0x80
		shp1[o70] = br | 0x80
		shp0[o71] = br
		shp1[o71] = bl
	return [shp0, shp1]


static func _tile_has_ink(shp0: PackedByteArray, shp1: PackedByteArray, tid: int) -> bool:
	for y in SRC_H:
		var i := y * TILE_COUNT + tid
		if int(shp0[i]) != 0 or int(shp1[i]) != 0:
			return true
	return false


static func pack_is_ready() -> bool:
	return FileAccess.file_exists(PACK_PATH) and _file_len(PACK_PATH) >= 8 + BANK_SIZE * 2 + HUE_BYTES


static func ensure_pack_from_dsk(path: String, cache_key: String = "") -> bool:
	if path.is_empty() or not looks_like_program_dsk(path):
		return false
	var key := cache_key if not cache_key.is_empty() else dsk_file_key(path)
	if pack_is_ready() and _load_cache_key() == key:
		return true
	var banks := extract_banks(path)
	if banks.size() != 2:
		return false
	return write_pack(banks[0], banks[1], key)


static func write_pack(shp0: PackedByteArray, shp1: PackedByteArray, cache_key: String) -> bool:
	if shp0.size() != BANK_SIZE or shp1.size() != BANK_SIZE:
		return false
	var hue := _ensure_hue_lut()
	if hue.size() != HUE_BYTES:
		return false
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
	var f := FileAccess.open(PACK_PATH, FileAccess.WRITE)
	if f == null:
		push_error("Apple2ProgramDisk: cannot write %s" % PACK_PATH)
		return false
	f.store_buffer(PACK_MAGIC.to_ascii_buffer())
	f.store_32(PACK_VERSION)
	f.store_buffer(shp0)
	f.store_buffer(shp1)
	f.store_buffer(hue)
	f.close()
	_save_cache_key(cache_key)
	return true


static func clear_pack() -> void:
	if FileAccess.file_exists(PACK_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PACK_PATH))
	var meta := CACHE_DIR.path_join("cache.cfg")
	if FileAccess.file_exists(meta):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(meta))


static func render_mono_tile(shp0: PackedByteArray, shp1: PackedByteArray, tile_id: int) -> Image:
	var img := Image.create(MONO_W, MONO_H, false, Image.FORMAT_RGBA8)
	var tid := clampi(tile_id, 0, TILE_COUNT - 1)
	for src_y in SRC_H:
		var bl := int(shp0[src_y * TILE_COUNT + tid])
		var br := int(shp1[src_y * TILE_COUNT + tid])
		for src_x in SRC_W:
			var byte_v := bl if src_x < 7 else br
			var bit := src_x if src_x < 7 else src_x - 7
			var on := (byte_v >> bit) & 1
			var bright := 255 if on else 0
			var dim := MONO_DIM if on else 0
			for dx in 2:
				img.set_pixel(src_x * 2 + dx, src_y * 2, Color8(bright, bright, bright, 255))
				img.set_pixel(src_x * 2 + dx, src_y * 2 + 1, Color8(dim, dim, dim, 255))
	return img


static func _shp_key(name: String) -> String:
	var n := name.strip_edges().to_upper()
	if n == "SHP0" or n.begins_with("SHP0"):
		return "SHP0"
	if n == "SHP1" or n.begins_with("SHP1"):
		return "SHP1"
	return ""


static func _read_dsk(path: String) -> PackedByteArray:
	if not is_dsk_image(path):
		return PackedByteArray()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var dsk := f.get_buffer(DSK_SIZE)
	f.close()
	if dsk.size() != DSK_SIZE:
		return PackedByteArray()
	return dsk


static func _dsk_ts_offset(track: int, sector: int) -> int:
	return track * 16 * 256 + sector * 256


static func _catalog_files(dsk: PackedByteArray) -> Array:
	var files: Array = []
	var track := 17
	var sector := 15
	var seen: Dictionary = {}
	while track != 0:
		var key := track * 16 + sector
		if seen.has(key):
			break
		seen[key] = true
		var off := _dsk_ts_offset(track, sector)
		if off + 256 > dsk.size():
			break
		var next_t := int(dsk[off + 1])
		var next_s := int(dsk[off + 2])
		for i in 7:
			var e := off + 0x0B + i * 35
			var ftype := int(dsk[e + 2])
			if ftype == 0x00 or ftype == 0xFF:
				continue
			var chars := PackedStringArray()
			for j in 30:
				var b := int(dsk[e + 3 + j])
				var c := b & 0x7F
				if j == 1 and c == 0x01:
					continue
				if c >= 32 and c < 127:
					chars.append(String.chr(c))
			var name := "".join(chars).rstrip(" ")
			files.append({
				"name": name,
				"t": int(dsk[e]),
				"s": int(dsk[e + 1]),
			})
		track = next_t
		sector = next_s
	return files


static func _read_dos33_file(dsk: PackedByteArray, start_t: int, start_s: int) -> PackedByteArray:
	var data := PackedByteArray()
	var t := start_t
	var s := start_s
	var seen: Dictionary = {}
	while t != 0:
		var key := t * 16 + s
		if seen.has(key):
			break
		seen[key] = true
		var off := _dsk_ts_offset(t, s)
		if off + 256 > dsk.size():
			break
		var next_t := int(dsk[off + 1])
		var next_s := int(dsk[off + 2])
		var i := 0x0C
		while i < 254:
			var dt := int(dsk[off + i])
			var ds := int(dsk[off + i + 1])
			i += 2
			if dt == 0:
				break
			var data_off := _dsk_ts_offset(dt, ds)
			if data_off + 256 <= dsk.size():
				data.append_array(dsk.slice(data_off, data_off + 256))
		t = next_t
		s = next_s
	return data


static func _prodos_shape_banks(path: String) -> Array:
	var image := _read_prodos_image(path)
	if image.is_empty():
		return []
	var found := {}
	_prodos_scan_dir(image, 2, found, {})
	if not found.has("SHP0") or not found.has("SHP1"):
		return []
	var shp0: PackedByteArray = found["SHP0"]
	var shp1: PackedByteArray = found["SHP1"]
	if shp0.size() != BANK_SIZE or shp1.size() != BANK_SIZE:
		return []
	return [shp0, shp1]


static func _read_prodos_image(path: String) -> PackedByteArray:
	if path.is_empty() or not FileAccess.file_exists(path):
		return PackedByteArray()
	var n := _file_len(path)
	if n < PRODOS_BLOCK * 3 or n > PRODOS_MAX_BYTES:
		return PackedByteArray()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var raw := f.get_buffer(n)
	f.close()
	if raw.size() >= 4 and raw.slice(0, 4).get_string_from_ascii() == "2IMG":
		return _unwrap_2img(raw)
	if _is_prodos_volume(raw):
		return raw
	return PackedByteArray()


static func _unwrap_2img(raw: PackedByteArray) -> PackedByteArray:
	if raw.size() < 64 or raw.slice(0, 4).get_string_from_ascii() != "2IMG":
		return PackedByteArray()
	var header := int(raw[8]) | (int(raw[9]) << 8)
	var data_off := _u32(raw, 24)
	var data_len := _u32(raw, 28)
	if data_off < header or data_len <= 0 or data_off + data_len > raw.size():
		return PackedByteArray()
	var body := raw.slice(data_off, data_off + data_len)
	if _is_prodos_volume(body):
		return body
	return PackedByteArray()


static func _is_prodos_volume(image: PackedByteArray) -> bool:
	if image.size() < PRODOS_BLOCK * 3 or image.size() % PRODOS_BLOCK != 0:
		return false
	var storage := (int(image[1024 + 4]) >> 4) & 0x0F
	var nlen := int(image[1024 + 4]) & 0x0F
	if storage != 0x0F or nlen < 1 or nlen > 15:
		return false
	return int(image[1024 + 0x23]) == 0x27 and int(image[1024 + 0x24]) > 0


static func _prodos_scan_dir(image: PackedByteArray, start: int, found: Dictionary, seen: Dictionary) -> void:
	var first := _block_at(image, start)
	if first.is_empty() or seen.has(start):
		return
	var elen := int(first[0x23])
	var eper := int(first[0x24])
	if elen < 0x27 or eper < 1 or 4 + elen * eper > PRODOS_BLOCK:
		return
	var bnum := start
	var header := true
	while bnum > 0 and not seen.has(bnum):
		seen[bnum] = true
		var block := _block_at(image, bnum)
		if block.is_empty():
			return
		var nxt := int(block[2]) | (int(block[3]) << 8)
		for i in eper:
			if header and i == 0:
				continue
			var off := 4 + i * elen
			if off + elen > block.size():
				break
			var stn := int(block[off])
			if stn == 0:
				continue
			var storage := (stn >> 4) & 0x0F
			var nlen := stn & 0x0F
			if nlen < 1 or nlen > 15 or storage == 0 or storage >= 0x0E:
				continue
			var chars := PackedByteArray()
			for c in nlen:
				chars.append(int(block[off + 1 + c]) & 0x7F)
			var name := chars.get_string_from_ascii()
			var ftype := int(block[off + 0x10])
			var key := int(block[off + 0x11]) | (int(block[off + 0x12]) << 8)
			var eof := int(block[off + 0x15]) | (int(block[off + 0x16]) << 8) | (int(block[off + 0x17]) << 16)
			if ftype == 0x0F and storage == 0x0D:
				_prodos_scan_dir(image, key, found, seen)
				continue
			var bank := _shape_bank_key(name)
			if bank.is_empty() or found.has(bank):
				continue
			if eof < BANK_SIZE or eof > BANK_SIZE + 16:
				continue
			var payload := _binary_payload(_read_prodos_file(image, key, storage, eof))
			if payload.size() == BANK_SIZE:
				found[bank] = payload
		header = false
		bnum = nxt


static func _prodos_find_named(
	image: PackedByteArray,
	start: int,
	dir_name: String,
	want: String,
	best: Dictionary,
	seen: Dictionary
) -> void:
	_prodos_find_named_meta(image, start, dir_name, want, best, seen)


static func _prodos_find_named_meta(
	image: PackedByteArray,
	start: int,
	dir_name: String,
	want: String,
	best: Dictionary,
	seen: Dictionary
) -> void:
	var first := _block_at(image, start)
	if first.is_empty() or seen.has(start):
		return
	var elen := int(first[0x23])
	var eper := int(first[0x24])
	if elen < 0x27 or eper < 1 or 4 + elen * eper > PRODOS_BLOCK:
		return
	var bnum := start
	var header := true
	while bnum > 0 and not seen.has(bnum):
		seen[bnum] = true
		var block := _block_at(image, bnum)
		if block.is_empty():
			return
		var nxt := int(block[2]) | (int(block[3]) << 8)
		for i in eper:
			if header and i == 0:
				continue
			var off := 4 + i * elen
			if off + elen > block.size():
				break
			var stn := int(block[off])
			if stn == 0:
				continue
			var storage := (stn >> 4) & 0x0F
			var nlen := stn & 0x0F
			if nlen < 1 or nlen > 15 or storage == 0 or storage >= 0x0E:
				continue
			var chars := PackedByteArray()
			for c in nlen:
				chars.append(int(block[off + 1 + c]) & 0x7F)
			var name := chars.get_string_from_ascii()
			var ftype := int(block[off + 0x10])
			var key := int(block[off + 0x11]) | (int(block[off + 0x12]) << 8)
			var eof := int(block[off + 0x15]) | (int(block[off + 0x16]) << 8) | (int(block[off + 0x17]) << 16)
			if ftype == 0x0F and storage == 0x0D:
				_prodos_find_named_meta(image, key, name.to_upper(), want, best, seen)
				continue
			if name.to_upper() != want or eof <= 0:
				continue
			var rank := 2 if dir_name == "BRITANNIA" else 1
			if rank <= int(best.get("rank", -1)):
				continue
			var raw := _read_prodos_file(image, key, storage, eof)
			if raw.is_empty():
				continue
			best["rank"] = rank
			best["bytes"] = raw
			best["key"] = key
			best["storage"] = storage
			best["eof"] = eof
			best["dir_block"] = bnum
			best["entry_off"] = off
		header = false
		bnum = nxt


static func _write_prodos_file(
	image: PackedByteArray,
	key: int,
	storage: int,
	data: PackedByteArray,
	eof_capacity: int
) -> bool:
	if data.size() > eof_capacity or key <= 0:
		return false
	var padded := data.duplicate()
	while padded.size() < eof_capacity:
		padded.append(0)
	if storage == 1:
		var off := key * PRODOS_BLOCK
		if off + padded.size() > image.size() or padded.size() > PRODOS_BLOCK:
			return false
		for i in padded.size():
			image[off + i] = padded[i]
		return true
	if storage == 2:
		return _write_prodos_index(image, key, padded)
	if storage == 3:
		return _write_prodos_tree(image, key, padded)
	return false


static func _write_prodos_index(image: PackedByteArray, index_block: int, data: PackedByteArray) -> bool:
	var idx_off := index_block * PRODOS_BLOCK
	if idx_off + PRODOS_BLOCK > image.size():
		return false
	var remaining := data.size()
	var pos := 0
	var i := 0
	while remaining > 0 and i < 256:
		var bn := int(image[idx_off + i]) | (int(image[idx_off + 256 + i]) << 8)
		var chunk := mini(remaining, PRODOS_BLOCK)
		if bn == 0:
			return false
		var data_off := bn * PRODOS_BLOCK
		if data_off + chunk > image.size():
			return false
		for j in chunk:
			image[data_off + j] = data[pos + j]
		pos += chunk
		remaining -= chunk
		i += 1
	return remaining == 0


static func _write_prodos_tree(image: PackedByteArray, master: int, data: PackedByteArray) -> bool:
	var master_off := master * PRODOS_BLOCK
	if master_off + PRODOS_BLOCK > image.size():
		return false
	var remaining := data.size()
	var pos := 0
	var i := 0
	while remaining > 0 and i < 256:
		var bn := int(image[master_off + i]) | (int(image[master_off + 256 + i]) << 8)
		var chunk := mini(remaining, 256 * PRODOS_BLOCK)
		if bn == 0:
			return false
		var part := data.slice(pos, pos + chunk)
		if not _write_prodos_index(image, bn, part):
			return false
		pos += chunk
		remaining -= chunk
		i += 1
	return remaining == 0


static func _prodos_image_meta(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var raw := f.get_buffer(int(f.get_length()))
	f.close()
	if raw.size() < PRODOS_BLOCK * 3:
		return {}
	if raw.size() >= 4 and raw.slice(0, 4).get_string_from_ascii() == "2IMG":
		var header := int(raw[8]) | (int(raw[9]) << 8)
		var data_off := _u32(raw, 24)
		var data_len := _u32(raw, 28)
		if data_off < header or data_len <= 0 or data_off + data_len > raw.size():
			return {}
		var body := raw.slice(data_off, data_off + data_len)
		if not _is_prodos_volume(body):
			return {}
		return {"image": body, "raw": raw, "data_off": data_off, "twoimg": true}
	if _is_prodos_volume(raw):
		return {"image": raw, "raw": raw, "data_off": 0, "twoimg": false}
	return {}


static func _write_prodos_image(path: String, image: PackedByteArray, meta: Dictionary) -> bool:
	var raw: PackedByteArray = meta.get("raw", PackedByteArray())
	if raw.is_empty():
		return false
	if bool(meta.get("twoimg", false)):
		var data_off := int(meta.get("data_off", 0))
		if data_off < 0 or data_off + image.size() > raw.size():
			return false
		for i in image.size():
			raw[data_off + i] = image[i]
	else:
		raw = image
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(raw)
	f.close()
	return true


static func _write_dos33_file(
	dsk: PackedByteArray,
	start_t: int,
	start_s: int,
	data: PackedByteArray
) -> bool:
	var t := start_t
	var s := start_s
	var pos := 0
	var seen: Dictionary = {}
	while t != 0 and pos < data.size():
		var key := t * 16 + s
		if seen.has(key):
			return false
		seen[key] = true
		var off := _dsk_ts_offset(t, s)
		if off + 256 > dsk.size():
			return false
		var next_t := int(dsk[off + 1])
		var next_s := int(dsk[off + 2])
		var i := 0x0C
		while i < 254 and pos < data.size():
			var dt := int(dsk[off + i])
			var ds := int(dsk[off + i + 1])
			i += 2
			if dt == 0:
				break
			var data_off := _dsk_ts_offset(dt, ds)
			if data_off + 256 > dsk.size():
				return false
			for j in 256:
				dsk[data_off + j] = data[pos] if pos < data.size() else 0
				pos += 1
		t = next_t
		s = next_s
	return pos >= data.size()


static func _shape_bank_key(name: String) -> String:
	## ProDOS renames SHP0 to S.HP0. Town disks keep a smaller file named SHP0.
	var n := name.strip_edges().to_upper().replace(".", "")
	if n == "SHP0":
		return "SHP0"
	if n == "SHP1":
		return "SHP1"
	return ""


static func _read_prodos_file(image: PackedByteArray, key: int, storage: int, eof: int) -> PackedByteArray:
	if eof <= 0 or key <= 0:
		return PackedByteArray()
	if storage == 1:
		var seedling := _block_at(image, key)
		if seedling.size() < eof:
			return PackedByteArray()
		return seedling.slice(0, eof)
	if storage == 2:
		return _read_prodos_index(image, key, eof)
	if storage == 3:
		return _read_prodos_tree(image, key, eof)
	return PackedByteArray()


static func _read_prodos_tree(image: PackedByteArray, master: int, eof: int) -> PackedByteArray:
	var idx := _block_at(image, master)
	if idx.size() != PRODOS_BLOCK:
		return PackedByteArray()
	var out := PackedByteArray()
	var remaining := eof
	var i := 0
	while remaining > 0 and i < 256:
		var bn := int(idx[i]) | (int(idx[256 + i]) << 8)
		var chunk := mini(remaining, 256 * PRODOS_BLOCK)
		if bn == 0:
			var zeros := PackedByteArray()
			zeros.resize(chunk)
			out.append_array(zeros)
		else:
			var part := _read_prodos_index(image, bn, chunk)
			if part.size() != chunk:
				return PackedByteArray()
			out.append_array(part)
		remaining -= chunk
		i += 1
	return out


static func _read_prodos_index(image: PackedByteArray, index_block: int, byte_count: int) -> PackedByteArray:
	var idx := _block_at(image, index_block)
	if idx.size() != PRODOS_BLOCK:
		return PackedByteArray()
	var out := PackedByteArray()
	var remaining := byte_count
	var i := 0
	while remaining > 0 and i < 256:
		var bn := int(idx[i]) | (int(idx[256 + i]) << 8)
		var chunk := mini(remaining, PRODOS_BLOCK)
		if bn == 0:
			var zeros := PackedByteArray()
			zeros.resize(chunk)
			out.append_array(zeros)
		else:
			var data := _block_at(image, bn)
			if data.size() != PRODOS_BLOCK:
				return PackedByteArray()
			if chunk == PRODOS_BLOCK:
				out.append_array(data)
			else:
				out.append_array(data.slice(0, chunk))
		remaining -= chunk
		i += 1
	if out.size() != byte_count:
		return PackedByteArray()
	return out


static func _block_at(image: PackedByteArray, index: int) -> PackedByteArray:
	var off := index * PRODOS_BLOCK
	if index < 0 or off + PRODOS_BLOCK > image.size():
		return PackedByteArray()
	return image.slice(off, off + PRODOS_BLOCK)


static func _u32(raw: PackedByteArray, offset: int) -> int:
	if offset < 0 or offset + 4 > raw.size():
		return 0
	return int(raw[offset]) | (int(raw[offset + 1]) << 8) | (int(raw[offset + 2]) << 16) | (int(raw[offset + 3]) << 24)


static func _binary_payload(raw: PackedByteArray) -> PackedByteArray:
	if raw.size() < 4:
		return PackedByteArray()
	var load := int(raw[0]) | (int(raw[1]) << 8)
	var length := int(raw[2]) | (int(raw[3]) << 8)
	if load == 0xD000 and length == BANK_SIZE and raw.size() >= 4 + BANK_SIZE:
		return raw.slice(4, 4 + BANK_SIZE)
	if raw.size() >= BANK_SIZE:
		return raw.slice(0, BANK_SIZE)
	return PackedByteArray()


static func _load_cache_key() -> String:
	var cfg := ConfigFile.new()
	if cfg.load(CACHE_DIR.path_join("cache.cfg")) != OK:
		return ""
	return str(cfg.get_value("pack", "dsk_key", "")).strip_edges()


static func _save_cache_key(key: String) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("pack", "dsk_key", key)
	cfg.save(CACHE_DIR.path_join("cache.cfg"))


static func _ensure_hue_lut() -> PackedByteArray:
	if FileAccess.file_exists(HUE_PATH) and _file_len(HUE_PATH) == HUE_BYTES:
		var hf := FileAccess.open(HUE_PATH, FileAccess.READ)
		if hf != null:
			var cached := hf.get_buffer(HUE_BYTES)
			hf.close()
			if cached.size() == HUE_BYTES:
				return cached
	var hue := _build_hue_monitor()
	if hue.size() == HUE_BYTES:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
		var wf := FileAccess.open(HUE_PATH, FileAccess.WRITE)
		if wf != null:
			wf.store_buffer(hue)
			wf.close()
	return hue


static func _build_hue_monitor() -> PackedByteArray:
	## AppleWin Color Monitor hue LUT (same coefficients as tools/build_a2_u4_color_composite.py).
	var out := PackedByteArray()
	out.resize(HUE_BYTES)
	var pi := PI
	var rad_45 := pi * 0.25
	var rad_90 := pi * 0.5
	var cycle_start := deg_to_rad(45.0)
	var i := 0
	var sig := _Biquad.new(SIGNAL_GAIN, SIGNAL_0, SIGNAL_1, false)
	var chroma := _Biquad.new(CHROMA_GAIN, CHROMA_0, CHROMA_1, true)
	var luma := _Biquad.new(LUMA_GAIN, LUMA_0, LUMA_1, false)
	for phase in 4:
		var phi := float(phase) * rad_90 + cycle_start
		for s in 4096:
			var t := s
			var y0 := 0.0
			var ii := 0.0
			var qq := 0.0
			var c := 0.0
			for _n in 12:
				var z := 1.0 if (t & 0x800) != 0 else 0.0
				t = (t << 1) & 0xFFFF
				for _k in 2:
					var zz := sig.step(z)
					c = chroma.step(zz)
					y0 = luma.step(zz)
					c *= 2.0
					ii += (c * cos(phi) - ii) / 8.0
					qq += (c * sin(phi) - qq) / 8.0
					phi += rad_45
			var color := s & 15
			var r32: float
			var g32: float
			var b32: float
			if color == 15:
				r32 = 1.0
				g32 = 1.0
				b32 = 1.0
			elif color == 0:
				r32 = 0.0
				g32 = 0.0
				b32 = 0.0
			else:
				r32 = clampf(y0 + I_TO_R * ii + Q_TO_R * qq, 0.0, 1.0)
				g32 = clampf(y0 + I_TO_G * ii + Q_TO_G * qq, 0.0, 1.0)
				b32 = clampf(y0 + I_TO_B * ii + Q_TO_B * qq, 0.0, 1.0)
			out[i] = int(r32 * 255.0)
			out[i + 1] = int(g32 * 255.0)
			out[i + 2] = int(b32 * 255.0)
			i += 3
	return out


class _Biquad:
	var x0 := 0.0
	var x1 := 0.0
	var x2 := 0.0
	var y0 := 0.0
	var y1 := 0.0
	var y2 := 0.0
	var gain := 1.0
	var a0 := 0.0
	var a1 := 0.0
	var chroma := false

	func _init(p_gain: float, p_a0: float, p_a1: float, p_chroma: bool) -> void:
		gain = p_gain
		a0 = p_a0
		a1 = p_a1
		chroma = p_chroma

	func step(z: float) -> float:
		x0 = x1
		x1 = x2
		x2 = z / gain
		y0 = y1
		y1 = y2
		if chroma:
			y2 = -x0 + x2 + (a0 * y0) + (a1 * y1)
		else:
			y2 = x0 + x2 + (2.0 * x1) + (a0 * y0) + (a1 * y1)
		return y2
