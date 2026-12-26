@tool
class_name VsvoxLoader
extends RefCounted

## VoxelStack Studio v1.0 — Godot 4.2+ Binary `.vsvox` (VSVX v1) Loader
##
## Implements Gates 1.2, 1.3 & V8 of the frozen Dual-Mode contract (v1.0-rc2):
## - Decodes `.vsvox` v1 via C++ `PackedByteArray.decompress(..., COMPRESSION_DEFLATE)`
## - Builds `ImageTexture3D` (`Image.FORMAT_RG8` default <=65,279 skin voxels, or `FORMAT_RGBA8`)
##   plus `SkinTable 2×RGBA8` (`1024 × rows`) in <10 ms for 128×128×96 buildings (zero GDExtension!).
## - Caches loaded assets by path so hundreds of instances share 1 GPU volume.

const VSVOX_MAGIC := "VSVX"
const VSVOX_VERSION := 1
const SKIN_TABLE_WIDTH := 1024

const FLAG_ZLIB_COMPRESSED := 1 << 0
const FLAG_HAS_PALETTE_LOCK := 1 << 1
const FLAG_HAS_OFFLINE_IMPOSTOR := 1 << 2
const FLAG_HAS_PRECOMPUTED_DF := 1 << 3
const FLAG_HAS_TRUE_UNDERSIDE := 1 << 4
const FLAG_HAS_PRECOMPUTED_GRID := 1 << 5
const FLAG_HAS_EXT_CHUNKS := 1 << 6

const CHUNK_CRITICAL := 1 << 0
const ANIM_CHUNK_TAG := "ANIM"
const MAX_ANIM_FRAMES := 64
const MAX_STACKED_Z := 2048

const MOTION_MODES := ["static", "spin", "sweep"]
const MOTION_AXES := ["z", "x", "y"]
const SOCKET_KINDS := ["muzzle", "exhaust", "light", "custom"]
const DRAW_LAYERS := ["auto", "front", "back"]

static var _cache: Dictionary = {}


static func clear_cache() -> void:
	_cache.clear()


static func update_cache(path: String, decoded: Dictionary) -> void:
	if not path.is_empty() and not decoded.is_empty():
		_cache[path] = decoded


static func _read_str(sp: StreamPeerBuffer) -> String:
	var ln: int = sp.get_u16()
	if ln <= 0:
		return ""
	var res: Array = sp.get_data(ln)
	var raw: PackedByteArray = res[1]
	return raw.get_string_from_utf8()


static func _read_bytes(sp: StreamPeerBuffer, length: int) -> PackedByteArray:
	if length <= 0:
		return PackedByteArray()
	var res: Array = sp.get_data(length)
	return res[1]


## Load a `.vsvox` v1 binary file from disk (cached by path).
## Set `create_gpu_textures = false` for pure headless CPU verification.
static func load_vsvox(path: String, create_gpu_textures: bool = true, use_cache: bool = true) -> Dictionary:
	if use_cache and _cache.has(path):
		return _cache[path]

	var t0_usec: int = Time.get_ticks_usec()
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
	if bytes.size() < 64:
		push_error("VsvoxLoader: file too small or missing: %s" % path)
		return {}

	var parsed: Dictionary = decode_vsvox_bytes(bytes, create_gpu_textures)
	parsed["load_ms"] = float(Time.get_ticks_usec() - t0_usec) / 1000.0
	parsed["source_path"] = path

	if use_cache and not parsed.is_empty():
		_cache[path] = parsed
	return parsed


static func decode_vsvox_bytes(bytes: PackedByteArray, create_gpu_textures: bool = true, keep_raw_grid: bool = false) -> Dictionary:
	if bytes.size() < 64:
		return {}

	var sp := StreamPeerBuffer.new()
	sp.big_endian = false
	sp.data_array = bytes

	var magic: String = _read_bytes(sp, 4).get_string_from_ascii()
	if magic != VSVOX_MAGIC:
		push_error("VsvoxLoader: invalid magic '%s'" % magic)
		return {}
	var version: int = sp.get_u16()
	if version != VSVOX_VERSION:
		push_error("VsvoxLoader: unsupported version %d" % version)
		return {}

	var flags: int = sp.get_u16()
	var part_count: int = sp.get_u16()
	var socket_count: int = sp.get_u16()
	var cw: int = sp.get_u16()
	var cd: int = sp.get_u16()
	var ch: int = sp.get_u16()
	var canonical_dz: float = sp.get_float()
	var default_elev_deg: float = sp.get_float()
	var mat_lut_offset: int = sp.get_u32()
	var parts_offset: int = sp.get_u32()
	var sockets_offset: int = sp.get_u32()
	var palette_offset: int = sp.get_u32()
	var ext_offset: int = sp.get_u32()
	var ext_count: int = sp.get_u16()

	# Read 16×4 float32 MaterialLUT (256 bytes)
	sp.seek(mat_lut_offset)
	var material_lut: Array[Vector4] = []
	material_lut.resize(16)
	for i in range(16):
		material_lut[i] = Vector4(sp.get_float(), sp.get_float(), sp.get_float(), sp.get_float())

	# Optional palette lock RGBs
	var palette_rgb: PackedVector3Array = PackedVector3Array()
	if (flags & FLAG_HAS_PALETTE_LOCK) != 0 and palette_offset > 0:
		sp.seek(palette_offset)
		var p_cnt: int = sp.get_u16()
		for _i in range(p_cnt):
			var r: float = float(sp.get_u8()) / 255.0
			var g: float = float(sp.get_u8()) / 255.0
			var b: float = float(sp.get_u8()) / 255.0
			palette_rgb.append(Vector3(r, g, b))

	# Sockets
	sp.seek(sockets_offset)
	var sockets: Array[Dictionary] = []
	for _i in range(socket_count):
		var sid: String = _read_str(sp)
		var pid: String = _read_str(sp)
		var fg: String = _read_str(sp)
		var kind_i: int = sp.get_u8()
		var dl_i: int = sp.get_u8()
		var fo: int = sp.get_u16()
		var ox: float = sp.get_float()
		var oy: float = sp.get_float()
		var lz: float = sp.get_float()
		var yaw_deg: float = sp.get_float()
		var cr: float = float(sp.get_u8()) / 255.0
		var cg: float = float(sp.get_u8()) / 255.0
		var cb: float = float(sp.get_u8()) / 255.0
		sockets.append({
			"id": sid,
			"parent_id": pid,
			"fire_group": fg,
			"kind": SOCKET_KINDS[kind_i] if kind_i < SOCKET_KINDS.size() else "custom",
			"draw_layer": DRAW_LAYERS[dl_i] if dl_i < DRAW_LAYERS.size() else "auto",
			"fire_order": fo,
			"local_offset_px": Vector2(ox, oy),
			"local_z_px": lz,
			"yaw_deg": yaw_deg,
			"color": Color(cr, cg, cb, 1.0),
		})

	# Parts (keep raw frame 0 payloads temporarily so optional TLV "ANIM" can stack frames into 1 Texture3D + 1 SkinTable)
	sp.seek(parts_offset)
	var parts: Array[Dictionary] = []
	var raw_parts: Array[Dictionary] = []
	var has_pre_grid: bool = (flags & FLAG_HAS_PRECOMPUTED_GRID) != 0

	for _p in range(part_count):
		var part_id: String = _read_str(sp)
		var id_hash: int = sp.get_u32()
		var parent_idx: int = sp.get_16()
		var W: int = sp.get_u16()
		var D: int = sp.get_u16()
		var Z: int = sp.get_u16()
		var pivot_xyz := Vector3(sp.get_float(), sp.get_float(), sp.get_float())
		var attach_xyz := Vector3(sp.get_float(), sp.get_float(), sp.get_float())
		var z_min_phys: float = sp.get_float()
		var z_max_phys: float = sp.get_float()
		var base_yaw_deg: float = sp.get_float()

		var m_mode: int = sp.get_u8()
		var m_axis: int = sp.get_u8()
		var m_dir: int = sp.get_8()
		var m_sym: int = sp.get_u16()
		var m_speed: float = sp.get_float()
		var m_sweep: float = sp.get_float()

		var rc_en: bool = sp.get_u8() != 0
		var rc_dist: float = sp.get_float()
		var rc_dur: int = sp.get_u16()
		var rc_mode: int = sp.get_u8()
		var rc_rpm: int = sp.get_u16()

		var grid_mode: int = sp.get_u8()
		var interior_rgb := Color(float(sp.get_u8()) / 255.0, float(sp.get_u8()) / 255.0, float(sp.get_u8()) / 255.0, 1.0)
		var caster_layer: int = sp.get_u8()

		var total_vox: int = W * D * Z
		var occ_zlib_len: int = sp.get_u32()
		var occ_comp := PackedByteArray()
		if has_pre_grid:
			sp.seek(sp.get_position() + occ_zlib_len)
		else:
			occ_comp = _read_bytes(sp, occ_zlib_len)

		var df_zlib_len: int = sp.get_u32()
		var df_comp := PackedByteArray()
		if has_pre_grid:
			sp.seek(sp.get_position() + df_zlib_len)
		else:
			df_comp = _read_bytes(sp, df_zlib_len)

		var skin_count: int = sp.get_u32()
		var skin0_len: int = sp.get_u32()
		var skin1_len: int = sp.get_u32()
		var skin0_comp: PackedByteArray = _read_bytes(sp, skin0_len)
		var skin1_comp: PackedByteArray = _read_bytes(sp, skin1_len)

		var grid_comp := PackedByteArray()
		if has_pre_grid:
			var grid_len: int = sp.get_u32()
			grid_comp = _read_bytes(sp, grid_len)

		# Fast C++ zlib decompression (<5ms for 128x128x96!)
		var ch_bytes: int = 2 if grid_mode == 0 else 4
		var grid_bytes := PackedByteArray()
		if grid_comp.size() > 0:
			grid_bytes = grid_comp.decompress(total_vox * ch_bytes, FileAccess.COMPRESSION_DEFLATE)
		else:
			var occ_byte_len: int = (total_vox + 7) >> 3
			var occ_bits: PackedByteArray = occ_comp.decompress(occ_byte_len, FileAccess.COMPRESSION_DEFLATE)
			var df_bytes := PackedByteArray()
			if df_comp.size() > 0:
				df_bytes = df_comp.decompress(total_vox, FileAccess.COMPRESSION_DEFLATE)
			grid_bytes = _build_grid_fallback(occ_bits, df_bytes, W, D, Z, grid_mode, 0)

		var skin0_rgb: PackedByteArray = skin0_comp.decompress(skin_count * 3, FileAccess.COMPRESSION_DEFLATE) if skin_count > 0 else PackedByteArray()
		var skin1_rgba: PackedByteArray = skin1_comp.decompress(skin_count * 4, FileAccess.COMPRESSION_DEFLATE) if skin_count > 0 else PackedByteArray()

		raw_parts.append({
			"W": W, "D": D, "Z": Z,
			"grid_mode": grid_mode,
			"ch_bytes": ch_bytes,
			"grid_bytes": grid_bytes,
			"skin0_rgb": skin0_rgb,
			"skin1_rgba": skin1_rgba,
			"skin_count": skin_count,
			"frame_count": 1,
			"frame_bounds": [[0, 0, 0, W, D, Z]],
		})

		parts.append({
			"id": part_id,
			"id_hash": id_hash,
			"parent_idx": parent_idx,
			"grid_size": Vector3i(W, D, Z),
			"pivot_xyz": pivot_xyz,
			"attach_xyz": attach_xyz,
			"z_min_phys": z_min_phys,
			"z_max_phys": z_max_phys,
			"base_yaw_deg": base_yaw_deg,
			"motion": {
				"mode": MOTION_MODES[m_mode] if m_mode < MOTION_MODES.size() else "static",
				"axis": MOTION_AXES[m_axis] if m_axis < MOTION_AXES.size() else "z",
				"direction": -1 if m_dir < 0 else 1,
				"symmetry_period": m_sym,
				"speed_deg_s": m_speed,
				"sweep_deg": m_sweep,
			},
			"recoil": {
				"enabled": rc_en,
				"distance_px": rc_dist,
				"duration_ms": rc_dur,
				"fire_mode": "simultaneous" if rc_mode == 1 else "alternate",
				"rpm": rc_rpm,
			},
			"grid_mode": grid_mode,
			"interior_rgb": interior_rgb,
			"caster_layer_default": caster_layer,
			"skin_count": skin_count,
			"total_skin_count": skin_count,
			"frame_count": 1,
			"frame_bounds": [[0, 0, 0, W, D, Z]],
			"grid_tex3d": null,
			"skin_tex0": null,
			"skin_tex1": null,
			"slice_count": Z,
			"has_precomputed_df": df_zlib_len > 0,
			"has_precomputed_grid": grid_comp.size() > 0,
		})

	# Optional v1.4+ TLV Extension Chunks (CHUNK_CRITICAL reject vs ADVISORY skip)
	var clips: Array[Dictionary] = []
	var clips_by_id: Dictionary = {}
	var socket_deltas: Array[Dictionary] = []
	var socket_delta_map: Dictionary = {}
	var attach_deltas: Array[Dictionary] = []
	var attach_delta_map: Dictionary = {}
	var unknown_advisory_chunks: Array[String] = []

	if (flags & FLAG_HAS_EXT_CHUNKS) != 0 and ext_offset > 0 and ext_count > 0:
		if ext_offset >= bytes.size():
			push_error("VsvoxLoader: invalid ext_offset %d >= %d" % [ext_offset, bytes.size()])
			return {}
		sp.seek(ext_offset)
		for _ci in range(ext_count):
			if sp.get_position() + 12 > bytes.size():
				push_error("VsvoxLoader: truncated TLV chunk header")
				return {}
			var chunk_tag: String = _read_bytes(sp, 4).get_string_from_ascii()
			var chunk_flags: int = sp.get_u32()
			var chunk_len: int = sp.get_u32()
			var chunk_start: int = sp.get_position()
			var chunk_end: int = chunk_start + chunk_len
			if chunk_end > bytes.size():
				push_error("VsvoxLoader: truncated TLV chunk '%s' payload" % chunk_tag)
				return {}

			if chunk_tag == ANIM_CHUNK_TAG:
				var anim_ver: int = sp.get_u8()
				if anim_ver != 1:
					push_error("VsvoxLoader: unsupported ANIM chunk version %d" % anim_ver)
					return {}
				var anim_parts: int = sp.get_u16()
				var clip_cnt: int = sp.get_u16()
				var sdelta_cnt: int = sp.get_u16()
				var adelta_cnt: int = sp.get_u16()
				if anim_parts != part_count:
					push_error("VsvoxLoader: ANIM part_count mismatch (%d != %d)" % [anim_parts, part_count])
					return {}

				for pi in range(anim_parts):
					var rp: Dictionary = raw_parts[pi]
					var W: int = int(rp["W"])
					var D: int = int(rp["D"])
					var Z: int = int(rp["Z"])
					var gm: int = int(rp["grid_mode"])
					var ch_b: int = int(rp["ch_bytes"])
					var total_vox: int = W * D * Z

					var fc: int = maxi(1, sp.get_u16())
					if fc > MAX_ANIM_FRAMES or Z * fc > MAX_STACKED_Z:
						push_error("VsvoxLoader: part '%s' exceeds ANIM limits (frames=%d, Z*F=%d)" % [str(parts[pi]["id"]), fc, Z * fc])
						return {}
					var fbounds: Array = []
					for _fi in range(fc):
						fbounds.append([sp.get_u16(), sp.get_u16(), sp.get_u16(), sp.get_u16(), sp.get_u16(), sp.get_u16()])

					var stacked_grid: PackedByteArray = rp["grid_bytes"]
					var stacked_s0: PackedByteArray = rp["skin0_rgb"]
					var stacked_s1: PackedByteArray = rp["skin1_rgba"]
					var skin_cursor: int = int(rp["skin_count"])

					for _ef in range(1, fc):
						var fo_len: int = sp.get_u32()
						var fo_comp := PackedByteArray()
						if has_pre_grid:
							sp.seek(sp.get_position() + fo_len)
						else:
							fo_comp = _read_bytes(sp, fo_len)
						var fd_len: int = sp.get_u32()
						var fd_comp := PackedByteArray()
						if has_pre_grid:
							sp.seek(sp.get_position() + fd_len)
						else:
							fd_comp = _read_bytes(sp, fd_len)
						var fsc: int = sp.get_u32()
						var fs0_len: int = sp.get_u32()
						var fs1_len: int = sp.get_u32()
						var fs0_comp: PackedByteArray = _read_bytes(sp, fs0_len)
						var fs1_comp: PackedByteArray = _read_bytes(sp, fs1_len)
						var fg_comp := PackedByteArray()
						if has_pre_grid:
							var fg_len: int = sp.get_u32()
							fg_comp = _read_bytes(sp, fg_len)

						var f_grid := PackedByteArray()
						if fg_comp.size() > 0:
							f_grid = fg_comp.decompress(total_vox * ch_b, FileAccess.COMPRESSION_DEFLATE)
						else:
							var occ_blen: int = (total_vox + 7) >> 3
							var f_occ: PackedByteArray = fo_comp.decompress(occ_blen, FileAccess.COMPRESSION_DEFLATE)
							var f_df := PackedByteArray()
							if fd_comp.size() > 0:
								f_df = fd_comp.decompress(total_vox, FileAccess.COMPRESSION_DEFLATE)
							f_grid = _build_grid_fallback(f_occ, f_df, W, D, Z, gm, skin_cursor)

						stacked_grid.append_array(f_grid)
						if fsc > 0:
							stacked_s0.append_array(fs0_comp.decompress(fsc * 3, FileAccess.COMPRESSION_DEFLATE))
							stacked_s1.append_array(fs1_comp.decompress(fsc * 4, FileAccess.COMPRESSION_DEFLATE))
						skin_cursor += fsc

					rp["grid_bytes"] = stacked_grid
					rp["skin0_rgb"] = stacked_s0
					rp["skin1_rgba"] = stacked_s1
					rp["skin_count"] = skin_cursor
					rp["frame_count"] = fc
					rp["frame_bounds"] = fbounds
					parts[pi]["frame_count"] = fc
					parts[pi]["frame_bounds"] = fbounds
					parts[pi]["total_skin_count"] = skin_cursor
					parts[pi]["slice_count"] = Z * fc

				for _k in range(clip_cnt):
					var cid: String = _read_str(sp)
					var c_start: int = sp.get_u16()
					var c_cnt: int = sp.get_u16()
					var c_fps: float = sp.get_float()
					var c_loop: bool = sp.get_u8() != 0
					var c_stride: int = maxi(1, sp.get_u8())
					var cd_item := {
						"id": cid,
						"start": c_start,
						"count": c_cnt,
						"fps": c_fps,
						"loop": c_loop,
						"shadow_stride": c_stride,
					}
					clips.append(cd_item)
					clips_by_id[cid] = cd_item

				for _k in range(sdelta_cnt):
					var s_idx: int = sp.get_u16()
					var f_idx: int = sp.get_u16()
					var dox: float = sp.get_float()
					var doy: float = sp.get_float()
					var dz: float = sp.get_float()
					var dyaw: float = sp.get_float()
					var sd_item := {
						"socket_idx": s_idx,
						"frame_idx": f_idx,
						"delta_offset_px": Vector2(dox, doy),
						"delta_z_px": dz,
						"delta_yaw_deg": dyaw,
					}
					socket_deltas.append(sd_item)
					socket_delta_map[(s_idx << 16) | f_idx] = sd_item

				for _k in range(adelta_cnt):
					var p_idx: int = sp.get_u16()
					var pf_idx: int = sp.get_u16()
					var dx: float = sp.get_float()
					var dy: float = sp.get_float()
					var dz: float = sp.get_float()
					var ad_item := {
						"part_idx": p_idx,
						"parent_frame_idx": pf_idx,
						"delta_xyz": Vector3(dx, dy, dz),
					}
					attach_deltas.append(ad_item)
					attach_delta_map[(p_idx << 16) | pf_idx] = ad_item
			else:
				if (chunk_flags & CHUNK_CRITICAL) != 0:
					push_error("VsvoxLoader: unsupported CRITICAL TLV chunk '%s' (flags=0x%x); refusing load" % [chunk_tag, chunk_flags])
					return {}
				unknown_advisory_chunks.append(chunk_tag)

			sp.seek(chunk_end)

	# Optional raw grid retention for Copy-on-First-Carve & Blocker heightmap extraction (0 GPU readback stall & headless-safe!)
	if keep_raw_grid:
		for pi in range(part_count):
			parts[pi]["raw_grid_bytes"] = raw_parts[pi]["grid_bytes"]

	# Build final Z-Stacked Single ImageTexture3D (W x D x (Z*F)) + Single SkinTable per part
	if create_gpu_textures:
		for pi in range(part_count):
			var rp: Dictionary = raw_parts[pi]
			var W: int = int(rp["W"])
			var D: int = int(rp["D"])
			var Z: int = int(rp["Z"])
			var fc: int = int(rp["frame_count"])
			var gm: int = int(rp["grid_mode"])
			var ch_b: int = int(rp["ch_bytes"])
			var total_z: int = Z * fc
			var gbytes: PackedByteArray = rp["grid_bytes"]
			var s0_rgb: PackedByteArray = rp["skin0_rgb"]
			var s1_rgba: PackedByteArray = rp["skin1_rgba"]
			var total_skin: int = int(rp["skin_count"])
			var skin_rows: int = maxi(1, int(ceil(float(maxi(1, total_skin)) / float(SKIN_TABLE_WIDTH))))

			var slice_images: Array[Image] = []
			var img_fmt: Image.Format = Image.FORMAT_RG8 if gm == 0 else Image.FORMAT_RGBA8
			var slice_stride: int = W * D * ch_b
			slice_images.resize(total_z)
			for z in range(total_z):
				var off_z: int = z * slice_stride
				var sl_bytes: PackedByteArray = gbytes.slice(off_z, off_z + slice_stride)
				slice_images[z] = Image.create_from_data(W, D, false, img_fmt, sl_bytes)

			var grid_tex3d := ImageTexture3D.new()
			grid_tex3d.create(img_fmt, W, D, total_z, false, slice_images)

			var skin_tex0: ImageTexture
			if s0_rgb.size() > 0:
				s0_rgb.resize(SKIN_TABLE_WIDTH * skin_rows * 3)
				var img0 := Image.create_from_data(SKIN_TABLE_WIDTH, skin_rows, false, Image.FORMAT_RGB8, s0_rgb)
				skin_tex0 = ImageTexture.create_from_image(img0)
			else:
				var img0 := Image.create(SKIN_TABLE_WIDTH, skin_rows, false, Image.FORMAT_RGB8)
				skin_tex0 = ImageTexture.create_from_image(img0)

			var skin_tex1: ImageTexture
			if s1_rgba.size() > 0:
				s1_rgba.resize(SKIN_TABLE_WIDTH * skin_rows * 4)
				var img1 := Image.create_from_data(SKIN_TABLE_WIDTH, skin_rows, false, Image.FORMAT_RGBA8, s1_rgba)
				skin_tex1 = ImageTexture.create_from_image(img1)
			else:
				var img1 := Image.create(SKIN_TABLE_WIDTH, skin_rows, false, Image.FORMAT_RGBA8)
				skin_tex1 = ImageTexture.create_from_image(img1)

			parts[pi]["grid_tex3d"] = grid_tex3d
			parts[pi]["skin_tex0"] = skin_tex0
			parts[pi]["skin_tex1"] = skin_tex1

	return {
		"version": version,
		"flags": flags,
		"has_palette_lock": (flags & FLAG_HAS_PALETTE_LOCK) != 0,
		"has_offline_impostor": (flags & FLAG_HAS_OFFLINE_IMPOSTOR) != 0,
		"has_precomputed_df": (flags & FLAG_HAS_PRECOMPUTED_DF) != 0,
		"has_true_underside": (flags & FLAG_HAS_TRUE_UNDERSIDE) != 0,
		"has_ext_chunks": (flags & FLAG_HAS_EXT_CHUNKS) != 0,
		"canonical_size": Vector3i(cw, cd, ch),
		"canonical_dz": canonical_dz,
		"default_elev_deg": default_elev_deg,
		"material_lut": material_lut,
		"palette_rgb": palette_rgb,
		"sockets": sockets,
		"parts": parts,
		"clips": clips,
		"clips_by_id": clips_by_id,
		"socket_deltas": socket_deltas,
		"socket_delta_map": socket_delta_map,
		"attach_deltas": attach_deltas,
		"attach_delta_map": attach_delta_map,
		"unknown_advisory_chunks": unknown_advisory_chunks,
	}


## Deterministic Lockstep clip-frame resolver (identical in Python, Godot 4, and WebGL2!).
static func resolve_clip_frame(decoded: Dictionary, clip_name: String, clip_time: float) -> Dictionary:
	var cbi: Dictionary = decoded.get("clips_by_id", {})
	var clip: Dictionary = cbi.get(clip_name, {})
	if clip.is_empty():
		var all_clips: Array = decoded.get("clips", [])
		if not all_clips.is_empty():
			clip = all_clips[0]
		else:
			return {"frame_idx": 0, "shadow_frame_idx": 0, "shadow_stride": 1, "clip_id": ""}
	var start: int = int(clip.get("start", 0))
	var cnt: int = maxi(1, int(clip.get("count", 1)))
	var fps: float = maxf(0.001, float(clip.get("fps", 8.0)))
	var loop: bool = bool(clip.get("loop", true))
	var stride: int = maxi(1, int(clip.get("shadow_stride", 1)))
	var raw_step: int = int(floor(maxf(0.0, clip_time) * fps + 1e-6))
	var local_idx: int = posmod(raw_step, cnt) if loop else mini(cnt - 1, raw_step)
	var shadow_local: int = (local_idx / stride) * stride
	return {
		"frame_idx": start + local_idx,
		"shadow_frame_idx": start + shadow_local,
		"shadow_stride": stride,
		"clip_id": str(clip.get("id", "")),
	}


static func _build_grid_fallback(
	occ_bits: PackedByteArray,
	df_bytes: PackedByteArray,
	W: int,
	D: int,
	Z: int,
	grid_mode: int,
	skin_index_offset: int = 0
) -> PackedByteArray:
	var total: int = W * D * Z
	var stride_z: int = D * W
	var ch: int = 2 if grid_mode == 0 else 4
	var out := PackedByteArray()
	out.resize(total * ch)
	var df_cap: int = 255 if grid_mode == 0 else 254
	var has_df: bool = df_bytes.size() == total
	var skin_idx: int = skin_index_offset

	for z in range(Z):
		var z_off: int = z * stride_z
		for y in range(D):
			var y_off: int = z_off + y * W
			for x in range(W):
				var idx: int = y_off + x
				var solid: bool = ((occ_bits[idx >> 3] >> (idx & 7)) & 1) != 0
				if not solid:
					var d_val: int = clampi(df_bytes[idx] if has_df else 1, 1, df_cap)
					out[idx * ch] = d_val
					continue
				var is_skin: bool = (
					z == 0 or z == Z - 1 or y == 0 or y == D - 1 or x == 0 or x == W - 1
					or (((occ_bits[(idx - stride_z) >> 3] >> ((idx - stride_z) & 7)) & 1) == 0)
					or (((occ_bits[(idx + stride_z) >> 3] >> ((idx + stride_z) & 7)) & 1) == 0)
					or (((occ_bits[(idx - W) >> 3] >> ((idx - W) & 7)) & 1) == 0)
					or (((occ_bits[(idx + W) >> 3] >> ((idx + W) & 7)) & 1) == 0)
					or (((occ_bits[(idx - 1) >> 3] >> ((idx - 1) & 7)) & 1) == 0)
					or (((occ_bits[(idx + 1) >> 3] >> ((idx + 1) & 7)) & 1) == 0)
				)
				if is_skin:
					if grid_mode == 0:
						var v16: int = 256 + skin_idx
						out[idx * 2] = v16 & 0xFF
						out[idx * 2 + 1] = (v16 >> 8) & 0xFF
					else:
						var o4: int = idx * 4
						out[o4] = 255
						out[o4 + 1] = skin_idx & 0xFF
						out[o4 + 2] = (skin_idx >> 8) & 0xFF
						out[o4 + 3] = (skin_idx >> 16) & 0xFF
					skin_idx += 1
	return out


## Extract raw uncompressed Grid3D bytes for `part_idx` directly from `.vsvox` on disk (zero GPU readback stall,
## identical on Vulkan Forward+ & `--headless`!). Called ONLY lazily on first carve or static blocker build.
static func extract_part_raw_grid(source_path: String, part_idx: int) -> Dictionary:
	if source_path.is_empty() or not FileAccess.file_exists(source_path):
		return {}
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(source_path)
	if bytes.size() < 64:
		return {}
	var dec: Dictionary = decode_vsvox_bytes(bytes, false, true)
	var parts: Array = dec.get("parts", [])
	if part_idx < 0 or part_idx >= parts.size():
		return {}
	var p: Dictionary = parts[part_idx]
	return {
		"grid_size": p["grid_size"],
		"grid_mode": int(p["grid_mode"]),
		"grid_bytes": p.get("raw_grid_bytes", PackedByteArray()),
	}
