"""Batch 3.1a verification suite for VoxelStack Studio Pro v3.1 Z-Slice Touch-Up engine."""

from __future__ import annotations

import base64
import copy
import io
import sys
import tempfile
from pathlib import Path

import numpy as np
from fastapi.testclient import TestClient
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

import server
from engine import (
    apply_slice_patches_multipart,
    apply_slice_patches_single,
    compute_preflight_sig,
    diffuse_nearest_occupied_rgb,
    evaluate_preflight_sig,
    migrate_slice_patches_to_ref_z,
    normalize_slice_patches,
    rescale_slice_patches,
    resolve_target_z_indices,
    run_pipeline,
    shift_slice_patches,
)
from engine.presets import get_default_preset
from engine.project import load_project, normalize_project, save_project
from engine.slice_patch import format_hex_rgb, parse_hex_rgb_f32


def _decode_png_b64_rgba(data_url: str) -> np.ndarray:
    b64 = data_url.split(",", 1)[1] if "," in data_url else data_url
    return np.asarray(Image.open(io.BytesIO(base64.b64decode(b64))).convert("RGBA"), dtype=np.uint8)


def test_1_draft_to_bake_zero_dust():
    """Erase 2x2 canonical block (draft 0.5x) -> 0 dust voxels at 1.0x bake."""
    sheet = ROOT / "uploads" / "views_hd_2_.png"
    assert sheet.exists(), f"Missing fixture {sheet}"
    preset = get_default_preset("building")
    preset["slice_count"] = 36

    base_bake = run_pipeline(str(sheet), pipeline_preset=preset, asset_overrides={}, quality="bake")
    vb = base_bake["view_bundle"]
    orig_w, orig_d = int(vb.orig_W), int(vb.orig_D)
    z_mid = 10
    occ_base = base_bake["volume"].occ
    ys, xs = np.nonzero(occ_base[z_mid])
    assert ys.size > 0, "Expected occupied voxels on z=10"
    # Pick a solid interior pixel at 1.0x aligned to even canonical coords (draft 2x2 cell)
    cx = int(xs[xs.size // 2]) & ~1
    cy = int(ys[ys.size // 2]) & ~1
    assert occ_base[z_mid, cy : cy + 2, cx : cx + 2].any(), "Seed 2x2 should be occupied"

    sig = base_bake["preflight_sig"]
    patches = normalize_slice_patches(
        {
            "version": 2,
            "ref_grid": [orig_w, orig_d, 36],
            "preflight_sig": sig,
            "slices": [
                {
                    "z0_norm": z_mid / 36.0,
                    "z1_norm": (z_mid + 1) / 36.0,
                    "ref_z_idx": z_mid,
                    "layer_id": None,
                    "rows": {
                        str(cy): [[cx, 2, "E", None, None]],
                        str(cy + 1): [[cx, 2, "E", None, None]],
                    },
                }
            ],
        }
    )
    overrides = {"slice_patches": patches}
    res_draft = run_pipeline(str(sheet), pipeline_preset=preset, asset_overrides=overrides, quality="draft")
    res_bake = run_pipeline(str(sheet), pipeline_preset=preset, asset_overrides=overrides, quality="bake")

    assert res_draft["patch_status"]["state"] == "match"
    assert res_bake["patch_status"]["state"] == "match"
    # Zero dust in entire 2x2 block at 1.0x bake!
    remaining_bake = int(res_bake["volume"].occ[z_mid, cy : cy + 2, cx : cx + 2].sum())
    assert remaining_bake == 0, f"Expected 0 dust voxels at 1.0x bake, found {remaining_bake}"
    # Check thin_mask invariant: no True in thin_mask where occ is False
    assert int((res_bake["volume"].thin_mask & (~res_bake["volume"].occ)).sum()) == 0
    print("[PASS] 1. Draft 0.5x 2x2 erase -> Bake 1.0x leaves 0 dust voxels (+ thin_mask synced)")


def test_2_bidirectional_z_mapping():
    """Upsample 36->64 fills physical interval without dust stripe; downsample 64->36 never vanishes."""
    # 36 -> 64
    z0, z1 = 18 / 36.0, 19 / 36.0
    hits_up = resolve_target_z_indices(z0, z1, 64)
    assert len(hits_up) >= 1
    for k in hits_up:
        c = (k + 0.5) / 64.0
        assert z0 - 1e-9 <= c < z1 - 1e-9, f"Slice center {c} outside [{z0}, {z1})"
    # Verify ALL centers inside [z0, z1) are included
    expected_up = [k for k in range(64) if z0 - 1e-9 <= (k + 0.5) / 64.0 < z1 - 1e-9]
    assert hits_up == expected_up, f"{hits_up} != {expected_up}"

    # 64 -> 36: test EVERY single slice 0..63 maps to at least 1 valid target slice!
    for i in range(64):
        hits_dn = resolve_target_z_indices(i / 64.0, (i + 1) / 64.0, 36)
        assert len(hits_dn) >= 1, f"Slice {i}/64 vanished when downsampling to 36!"
        assert all(0 <= k < 36 for k in hits_dn)

    # Full pipeline migration check on synthetic 36 -> 64 -> 36
    occ64 = np.ones((64, 16, 16), dtype=bool)
    p36 = {
        "version": 2,
        "ref_grid": [16, 16, 36],
        "preflight_sig": None,
        "slices": [
            {
                "z0_norm": 18 / 36.0,
                "z1_norm": 19 / 36.0,
                "ref_z_idx": 18,
                "layer_id": None,
                "rows": {"5": [[4, 4, "E", None, None]]},
            }
        ],
    }
    o_up, _, _, _, st_up = apply_slice_patches_single(occ64, p36, 16, 16, None)
    assert st_up["state"] == "match"
    for k in expected_up:
        assert not o_up[k, 5, 4:8].any(), f"Slice {k} not erased in 36->64 interval!"

    p64_migrated = migrate_slice_patches_to_ref_z(p36, 64)
    assert p64_migrated["ref_grid"][2] == 64
    assert len(p64_migrated["slices"]) == len(expected_up)

    # Downsample 64 -> 36 using a single 1/64 slice
    p_tiny = {
        "version": 2,
        "ref_grid": [16, 16, 64],
        "preflight_sig": None,
        "slices": [
            {
                "z0_norm": 21 / 64.0,
                "z1_norm": 22 / 64.0,
                "ref_z_idx": 21,
                "layer_id": None,
                "rows": {"7": [[2, 3, "E", None, None]]},
            }
        ],
    }
    occ36 = np.ones((36, 16, 16), dtype=bool)
    o_dn, _, _, _, _ = apply_slice_patches_single(occ36, p_tiny, 16, 16, None)
    assert int((~o_dn[:, 7, 2:5]).sum()) >= 3, "64->36 patch vanished!"
    print(f"[PASS] 2. Bidirectional Z mapping (36->64 hits={hits_up}, all 64->36 slices preserved)")


def test_3_idempotency():
    """Overlapping RLE runs + repeated normalize/apply yield bit-identical outputs."""
    raw = {
        "version": 2,
        "ref_grid": [20, 20, 10],
        "preflight_sig": None,
        "slices": [
            {
                "z0_norm": 0.3,
                "z1_norm": 0.4,
                "ref_z_idx": 3,
                "layer_id": None,
                "rows": {
                    "4": [
                        [2, 5, "E", None, None],
                        [3, 3, "A", None, None],
                        [4, 2, "C", "#7BE9FF", None],
                        [5, 1, "E", None, None],
                    ]
                },
            }
        ],
    }
    n1 = normalize_slice_patches(raw)
    n2 = normalize_slice_patches(n1)
    assert n1 == n2, "normalize_slice_patches is not idempotent!"
    # Expected final cells on row 4: x=2:E, x=3:A, x=4:C(#7be9ff), x=5:E, x=6:E
    assert n1["slices"][0]["rows"]["4"] == [
        [2, 1, "E", None, None],
        [3, 1, "A", None, None],
        [4, 1, "C", "#7be9ff", None],
        [5, 2, "E", None, None],
    ], f"Unexpected normalized row: {n1['slices'][0]['rows']['4']}"

    occ0 = np.ones((10, 20, 20), dtype=bool)
    o1, a1, cm1, cr1, _ = apply_slice_patches_single(occ0, n1, 20, 20, None)
    o2, a2, cm2, cr2, _ = apply_slice_patches_single(o1, n2, 20, 20, None)
    assert np.array_equal(o1, o2)
    assert np.array_equal(a1, a2)
    assert np.array_equal(cm1, cm2)
    assert np.array_equal(cr1, cr2)
    print("[PASS] 3. Idempotent Row-RLE normalization & repeated application bit-identical")


def test_4_preflight_sig_guard_and_explicit_resolution():
    """Preflight mismatch never applies silently; shift & rescale resolve cleanly."""
    sig_base = {
        "orig_w": 32,
        "orig_d": 32,
        "orig_h": 24,
        "clean_bg": False,
        "side_nose": "left",
        "auto_align_fb": False,
        "view_offsets": [[0, 0], [0, 0], [0, 0], [0, 0]],
    }
    patches = normalize_slice_patches(
        {
            "version": 2,
            "ref_grid": [32, 32, 12],
            "preflight_sig": sig_base,
            "slices": [
                {
                    "z0_norm": 4 / 12.0,
                    "z1_norm": 5 / 12.0,
                    "ref_z_idx": 4,
                    "layer_id": None,
                    "rows": {"10": [[8, 4, "E", None, None]]},
                }
            ],
        }
    )

    occ = np.ones((12, 32, 32), dtype=bool)
    sig_offset = copy.deepcopy(sig_base)
    sig_offset["view_offsets"][0] = [3, -2]

    ev_off = evaluate_preflight_sig(sig_base, sig_offset)
    assert ev_off["state"] == "mismatch_offset" and ev_off["delta_xy"] == [3, -2]

    o_guard, _, _, _, st_guard = apply_slice_patches_single(occ, patches, 32, 32, sig_offset)
    assert st_guard["state"] == "mismatch_offset"
    assert np.array_equal(o_guard, occ), "Patch silently applied on offset mismatch!"

    shifted = shift_slice_patches(patches, dx=3, dy=-2, new_sig=sig_offset)
    o_sh, _, _, _, st_sh = apply_slice_patches_single(occ, shifted, 32, 32, sig_offset)
    assert st_sh["state"] == "match"
    assert not o_sh[4, 8, 11:15].any()
    assert o_sh[4, 10, 8:11].all()

    # Grid / orientation mismatch
    sig_grid = copy.deepcopy(sig_base)
    sig_grid["side_nose"] = "right"
    sig_grid["orig_w"] = 64
    sig_grid["orig_d"] = 64
    ev_g = evaluate_preflight_sig(sig_base, sig_grid)
    assert ev_g["state"] == "mismatch_grid"
    o_g, _, _, _, st_g = apply_slice_patches_single(occ, patches, 32, 32, sig_grid)
    assert st_g["state"] == "mismatch_grid"
    assert np.array_equal(o_g, occ), "Patch silently applied on grid mismatch!"

    rescaled = rescale_slice_patches(patches, 64, 64, 24, new_sig=sig_grid)
    occ_big = np.ones((24, 64, 64), dtype=bool)
    o_re, _, _, _, st_re = apply_slice_patches_single(occ_big, rescaled, 64, 64, sig_grid)
    assert st_re["state"] == "match"
    assert not o_re[8, 20, 16:24].any()
    assert not o_re[9, 20, 16:24].any()
    print("[PASS] 4. preflight_sig blocks silent misapplication & shift/rescale resolve cleanly")


def test_5_sculta_multipart_single_owner():
    """In multi-part volumes, erase hits ALL parts, add assigns to EXACTLY ONE owner."""
    hull = np.zeros((12, 16, 16), dtype=bool)
    hull[1:5, 3:13, 3:13] = True
    turret = np.zeros((12, 16, 16), dtype=bool)
    turret[4:8, 6:10, 6:10] = True  # overlaps hull at z=4!

    patches = normalize_slice_patches(
        {
            "version": 2,
            "ref_grid": [16, 16, 12],
            "preflight_sig": None,
            "slices": [
                {
                    "z0_norm": 4 / 12.0,
                    "z1_norm": 5 / 12.0,
                    "ref_z_idx": 4,
                    "layer_id": None,
                    "rows": {
                        "7": [
                            [7, 2, "E", None, None],         # overlaps both hull & turret -> erased from BOTH
                            [13, 1, "A", None, None],        # adjacent to hull -> owner=base_hull
                        ],
                        "8": [
                            [10, 1, "C", "#ffaa00", "turret_main"],  # explicit target -> owner=turret_main
                        ],
                    },
                }
            ],
        }
    )
    out_occ, auto_by, cm_by, cr_by, st = apply_slice_patches_multipart(
        {"base_hull": hull, "turret_main": turret},
        ["base_hull", "turret_main"],
        patches,
        16,
        16,
        None,
    )
    assert st["state"] == "match"
    # Erase cleared BOTH parts
    assert not out_occ["base_hull"][4, 7, 7:9].any()
    assert not out_occ["turret_main"][4, 7, 7:9].any()
    # Auto add (4, 7, 13) -> exactly ONE owner (base_hull)
    assert int(out_occ["base_hull"][4, 7, 13]) + int(out_occ["turret_main"][4, 7, 13]) == 1
    assert out_occ["base_hull"][4, 7, 13] and auto_by["base_hull"][4, 7, 13]
    # Explicit target color add (4, 8, 10) -> exactly ONE owner (turret_main)
    assert int(out_occ["base_hull"][4, 8, 10]) + int(out_occ["turret_main"][4, 8, 10]) == 1
    assert out_occ["turret_main"][4, 8, 10] and cm_by["turret_main"][4, 8, 10]
    assert np.allclose(cr_by["turret_main"][4, 8, 10], parse_hex_rgb_f32("#ffaa00"), atol=1e-4)
    print("[PASS] 5. Sculta multi-part: erase hits ALL parts, add owns EXACTLY 1 part")


def test_6_no_double_shading_and_auto_color_diffusion():
    """Raw unlit hex preserves exact color_unlit; detached auto voxel never bakes pitch-black."""
    sheet = ROOT / "uploads" / "views_hd_2_.png"
    preset = get_default_preset("building")
    preset["slice_count"] = 24
    preset["palette_lock_enabled"] = False
    preset["quantize_colors"] = 0

    base = run_pipeline(str(sheet), pipeline_preset=preset, asset_overrides={}, quality="draft")
    vb = base["view_bundle"]
    orig_w, orig_d = int(vb.orig_W), int(vb.orig_D)
    occ = base["volume"].occ
    unlit = base["full_maps"]["color_unlit"]
    z_test = 8
    ys, xs = np.nonzero(occ[z_test])
    py, px = int(ys[ys.size // 2]), int(xs[xs.size // 2])
    raw_rgb = unlit[z_test, py, px, :3]
    raw_hex = format_hex_rgb(raw_rgb[0], raw_rgb[1], raw_rgb[2])

    # Also pick an empty voxel >= 6px outside the silhouette to test Nearest Neighbor Diffusion
    empty_y, empty_x = 1, 1
    can_py = int(py * orig_d / vb.D)
    can_px = int(px * orig_w / vb.W)
    can_ey = int(empty_y * orig_d / vb.D)
    can_ex = int(empty_x * orig_w / vb.W)

    patches = normalize_slice_patches(
        {
            "version": 2,
            "ref_grid": [orig_w, orig_d, 24],
            "preflight_sig": base["preflight_sig"],
            "slices": [
                {
                    "z0_norm": z_test / 24.0,
                    "z1_norm": (z_test + 1) / 24.0,
                    "ref_z_idx": z_test,
                    "layer_id": None,
                    "rows": {
                        str(can_py): [[can_px, 1, "C", raw_hex, None]],
                        str(can_ey): [[can_ex, 1, "A", None, None]],
                    },
                }
            ],
        }
    )
    patched = run_pipeline(
        str(sheet), pipeline_preset=preset, asset_overrides={"slice_patches": patches}, quality="draft"
    )
    re_unlit = patched["full_maps"]["color_unlit"][z_test, py, px, :3]
    max_diff = int(np.abs(re_unlit.astype(np.int32) - raw_rgb.astype(np.int32)).max())
    assert max_diff <= 1, f"Double-shading detected! raw={raw_rgb} vs rebaked={re_unlit} (diff={max_diff})"

    assert patched["volume"].occ[z_test, empty_y, empty_x], "Detached auto voxel was not added!"
    auto_rgb = patched["full_maps"]["color_unlit"][z_test, empty_y, empty_x, :3]
    assert int(auto_rgb.sum()) > 0, f"Detached auto voxel baked black: {auto_rgb}"

    # Direct diffusion unit test for .vox-style detached voxel
    s_rgb = np.zeros((4, 8, 8, 3), dtype=np.float32)
    s_occ = np.zeros((4, 8, 8), dtype=bool)
    s_occ[1, 2, 2] = True
    s_rgb[1, 2, 2] = (0.2, 0.7, 0.9)
    fill = np.zeros((4, 8, 8), dtype=bool)
    fill[1, 2, 7] = True
    diffused = diffuse_nearest_occupied_rgb(s_occ, s_rgb, fill, max_iters=16)
    assert np.allclose(diffused[1, 2, 7], (0.2, 0.7, 0.9), atol=1e-4)
    print(f"[PASS] 6. Zero double-shading (max_diff={max_diff}) & auto-color diffusion rgb={auto_rgb.tolist()}")


def test_7_server_raw_slice_bundle_lru_hollow_and_ssproj_roundtrip():
    """Verify /api/raw-slice-bundle alpha==occ bit-exact, LRU max=3 + fallback rebuild, hollow/thin_wall, .ssproj."""
    client = TestClient(server.app)
    with server._RAW_SLICE_CACHE_LOCK:
        server._RAW_SLICE_CACHE.clear()

    assets = [
        ("uploads/views_hd_2_.png", 20),
        ("uploads/views_hd_2_.png", 24),
        ("uploads/1002372920.png", 20),
        ("uploads/1002372927.png", 20),
    ]
    tokens = []
    first_req = None
    for idx, (rel_path, slices) in enumerate(assets):
        req = {
            "source_path": str(ROOT / rel_path),
            "pipeline_preset": {"category": "building", "slice_count": slices, "shell_hollow": idx == 0},
            "asset_overrides": {},
            "quality": "draft",
        }
        if idx == 0:
            first_req = req
        r = client.post("/api/build-preview", json=req)
        assert r.status_code == 200, f"Build failed: {r.text}"
        body = r.json()
        assert "build_token" in body and body["build_token"]
        assert "main_volume_z" in body and body["main_volume_z"]["z_count"] == slices
        tokens.append(body["build_token"])

    # LRU strictly bounded to 3!
    with server._RAW_SLICE_CACHE_LOCK:
        assert len(server._RAW_SLICE_CACHE) == 3, f"LRU overflow: {len(server._RAW_SLICE_CACHE)}"
        assert tokens[0] not in server._RAW_SLICE_CACHE, "Oldest token was not evicted!"

    # Request evicted token WITHOUT fallback -> 404 RAW_SLICE_CACHE_MISS
    r_miss = client.post("/api/raw-slice-bundle", json={"build_token": tokens[0], "z": 8})
    assert r_miss.status_code == 404

    # Request evicted token WITH fallback_build_req -> automatic rebuild HTTP 200 + fresh token!
    r_fb = client.post(
        "/api/raw-slice-bundle",
        json={"build_token": tokens[0], "z": 8, "fallback_build_req": first_req},
    )
    assert r_fb.status_code == 200, f"Fallback rebuild failed: {r_fb.text}"
    bundle = r_fb.json()
    assert bundle["rebuilt"] is True
    assert bundle["build_token"] != tokens[0]
    assert bundle["curr"] is not None and bundle["prev"] is not None and bundle["next"] is not None

    # Verify alpha > 0 matches vol.occ[z] bit-for-bit!
    with server._RAW_SLICE_CACHE_LOCK:
        occ_ref = server._RAW_SLICE_CACHE[bundle["build_token"]]["occ"][bundle["z"]]
    lit_rgba = _decode_png_b64_rgba(bundle["curr"]["lit_b64"])
    unlit_rgba = _decode_png_b64_rgba(bundle["curr"]["unlit_b64"])
    assert np.array_equal(lit_rgba[..., 3] > 0, occ_ref), "lit alpha != vol.occ[z]!"
    assert np.array_equal(unlit_rgba[..., 3] > 0, occ_ref), "unlit alpha != vol.occ[z]!"

    # Verify hollow_b64 & thin_wall_b64 detection on explicit hollow ring
    ring_occ = np.zeros((3, 12, 12), dtype=bool)
    ring_occ[1, 3:9, 3:9] = True
    ring_occ[1, 4:8, 4:8] = False  # 1px thick wall enclosing 4x4 hollow interior!
    hollow_2d = server.engine_splitter._find_enclosed_interior_2d(ring_occ[1])
    thin_wall_2d = server._compute_thin_wall_1px_2d(ring_occ[1], hollow_2d)
    assert int(hollow_2d.sum()) == 16, f"Expected 16 hollow px, got {hollow_2d.sum()}"
    assert int(thin_wall_2d.sum()) == 16, f"Expected 16 1px-wall px (sides excl corners), got {thin_wall_2d.sum()}"

    # Test /api/slice-patch/resolve shift & rescale
    sample_patch = {
        "version": 2,
        "ref_grid": [32, 32, 12],
        "preflight_sig": None,
        "slices": [{"z0_norm": 4/12, "z1_norm": 5/12, "ref_z_idx": 4, "layer_id": None, "rows": {"10": [[8, 2, "E", None, None]]}}],
    }
    r_res = client.post("/api/slice-patch/resolve", json={"slice_patches": sample_patch, "action": "shift", "dx": 2, "dy": -1})
    assert r_res.status_code == 200
    assert r_res.json()["slice_patches"]["slices"][0]["rows"]["9"] == [[10, 2, "E", None, None]]

    # Test .ssproj save/load round-trip preserves slice_patches identically
    with tempfile.TemporaryDirectory() as tmpdir:
        proj_path = Path(tmpdir) / "test_roundtrip.ssproj"
        proj = normalize_project(
            {
                "version": 2,
                "asset_id": "views_hd_2_",
                "source_path": "uploads/views_hd_2_.png",
                "pipeline_preset": {"category": "building", "slice_count": 36},
                "asset_overrides": {"slice_patches": sample_patch},
            }
        )
        save_project(proj_path, proj)
        loaded = load_project(proj_path)
        assert loaded["asset_overrides"]["slice_patches"] == proj["asset_overrides"]["slice_patches"]

    print("[PASS] 7. /api/raw-slice-bundle alpha==occ, LRU max=3+fallback, hollow/thin_wall, resolve API, .ssproj round-trip")


if __name__ == "__main__":
    test_1_draft_to_bake_zero_dust()
    test_2_bidirectional_z_mapping()
    test_3_idempotency()
    test_4_preflight_sig_guard_and_explicit_resolution()
    test_5_sculta_multipart_single_owner()
    test_6_no_double_shading_and_auto_color_diffusion()
    test_7_server_raw_slice_bundle_lru_hollow_and_ssproj_roundtrip()
    print("\nALL 7 BATCH 3.1a VERIFICATION TESTS PASSED!")
