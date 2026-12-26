#!/usr/bin/env python3
"""Generate the 3 canonical `.vsvox` v1 assets for the Godot 4.3+ Physical RTS Vertical Slice:

1. `grizzly_v2.vsvox`       — Pixel-faithful 3-part Grizzly V2 tank (28x38x17 hull + turret + gun)
2. `gunship.vsvox`          — 2-part elevated gunship (hull + pure-yaw rotor, caster_layer=1)
3. `power_factory_128.vsvox`— 128x128x96 RG8 building with precomputed df_zlib/grid_zlib (Gate V8 <10ms)
"""

from __future__ import annotations

import os
import sys
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT))

from engine.csg_voxel import compile_csg_spec, compiled_csg_to_vsvox_bytes
from engine.maps import compute_sdf_normals
from engine.slice_importer import import_slices_to_vsvox
from engine.vsvox import VsvoxPartData, decode_vsvox, encode_vsvox, write_vsvox_manifest


def _camo_grizzly(x: int, y: int, z: int, base_rgb: tuple[int, int, int]) -> tuple[int, int, int]:
    cx, cy, cz = x // 2, y // 2, z // 2
    h = ((cx * 73856093) ^ (cy * 19349663) ^ (cz * 83492791)) & 0xFF
    h2 = ((x * 2654435761) ^ (y * 2246822519) ^ (z * 3266489917)) & 0xFF
    if h < 48:
        return (max(0, base_rgb[0] - 58), max(0, base_rgb[1] - 56), max(0, base_rgb[2] - 62))
    delta = -24 if h < 96 else (14 if h > 205 else 0)
    fine = -8 if (h2 & 7) == 0 else (6 if (h2 & 7) == 7 else 0)
    d = delta + fine
    return (
        max(0, min(255, base_rgb[0] + d)),
        max(0, min(255, base_rgb[1] + d)),
        max(0, min(255, base_rgb[2] + d)),
    )


def _make_part(W: int, D: int, Z: int) -> dict[str, np.ndarray]:
    return {
        "occ": np.zeros((Z, D, W), dtype=bool),
        "rgb": np.zeros((Z, D, W, 3), dtype=np.uint8),
        "team": np.zeros((Z, D, W), dtype=np.float32),
        "emis": np.zeros((Z, D, W), dtype=np.float32),
        "mat": np.zeros((Z, D, W), dtype=np.uint8),
    }


def _box(A: dict[str, np.ndarray], x0: int, x1: int, y0: int, y1: int, z0: int, z1: int, col: tuple[int, int, int], team: float = 0.0, emis: float = 0.0, mat: int = 0, mottle: bool = False) -> None:
    Z, D, W = A["occ"].shape
    x0, x1 = max(0, int(x0)), min(W, int(x1))
    y0, y1 = max(0, int(y0)), min(D, int(y1))
    z0, z1 = max(0, int(z0)), min(Z, int(z1))
    if x0 >= x1 or y0 >= y1 or z0 >= z1:
        return
    A["occ"][z0:z1, y0:y1, x0:x1] = True
    if mottle:
        for z in range(z0, z1):
            for y in range(y0, y1):
                for x in range(x0, x1):
                    A["rgb"][z, y, x] = _camo_grizzly(x, y, z, col)
    else:
        A["rgb"][z0:z1, y0:y1, x0:x1] = col
    A["team"][z0:z1, y0:y1, x0:x1] = team
    A["emis"][z0:z1, y0:y1, x0:x1] = emis
    A["mat"][z0:z1, y0:y1, x0:x1] = mat


def _to_part(pid: str, parent_idx: int, A: dict[str, np.ndarray], pivot_xyz: tuple[float, float, float], attach_xyz: tuple[float, float, float], *, recoil_en: bool = False, motion: dict | None = None, caster_layer: int = 0, sigma: float = 1.0) -> VsvoxPartData:
    occ = A["occ"]
    Z = occ.shape[0]
    nrm = compute_sdf_normals(occ, sigma=sigma, canonical_dz=1.0)
    occ_f = occ.astype(np.float32)
    padded = np.pad(occ_f, 1, mode="constant", constant_values=0.0)
    nbrs = (
        padded[2:, 1:-1, 1:-1] + padded[:-2, 1:-1, 1:-1]
        + padded[1:-1, 2:, 1:-1] + padded[1:-1, :-2, 1:-1]
        + padded[1:-1, 1:-1, 2:] + padded[1:-1, 1:-1, :-2]
    ) / 6.0
    ao = np.clip(1.0 - 0.36 * nbrs, 0.56, 1.0)
    eff_ao = 1.0 - (1.0 - A["emis"]) * (1.0 - ao)
    albedo_ao = np.clip(np.round(A["rgb"].astype(np.float32) * eff_ao[..., None]), 0, 255).astype(np.uint8)
    albedo_ao[~occ] = 0
    return VsvoxPartData(
        part_id=pid,
        parent_idx=parent_idx,
        occ=occ,
        albedo_ao_rgb=albedo_ao,
        normals=nrm,
        team_mask=A["team"],
        emissive_mask=A["emis"],
        material_ids=A["mat"],
        pivot_xyz=pivot_xyz,
        attach_xyz=attach_xyz,
        z_min_phys=attach_xyz[2] - pivot_xyz[2],
        z_max_phys=attach_xyz[2] - pivot_xyz[2] + float(Z),
        motion=motion or {"mode": "static", "axis": "z", "direction": 1, "symmetry_period": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0},
        recoil={"enabled": recoil_en, "distance_px": 4.5 if recoil_en else 0.0, "duration_ms": 220, "fire_mode": "alternate", "rpm": 45},
        caster_layer_default=caster_layer,
    )


def build_grizzly_v2() -> bytes:
    ARMOR_PALE = (216, 218, 212)
    ARMOR_MID = (176, 180, 176)
    ARMOR_STEEL = (114, 120, 128)
    ARMOR_DARK = (66, 72, 82)
    GUN_CHARCOAL = (36, 40, 48)
    GUN_RIDGE = (128, 136, 148)
    TRACK_DARK = (44, 48, 56)
    TRACK_MID = (74, 80, 90)
    TEAM_BASE = (224, 174, 42)
    HEADLIGHT = (255, 246, 178)
    TAILLIGHT = (255, 84, 42)
    CYAN_OPTIC = (108, 244, 255)
    WELL_BROWN = (122, 92, 34)

    H = _make_part(28, 38, 17)
    for is_r, sx in ((False, 0), (True, 19)):
        _box(H, sx + 1, sx + 8, 3, 35, 0, 2, TRACK_DARK, mat=5)
        _box(H, sx, sx + 9, 2, 37, 2, 5, TRACK_DARK, mat=5)
        _box(H, sx + 1, sx + 8, 35, 38, 2, 6, TRACK_MID, mat=12)
        _box(H, sx + 1, sx + 8, 1, 3, 2, 6, TRACK_MID, mat=12)
        _box(H, sx, sx + 9, 3, 35, 5, 9, ARMOR_MID, mat=0, mottle=True)
        in_x0 = sx + 1 if not is_r else sx
        in_x1 = sx + 9 if not is_r else sx + 8
        _box(H, in_x0, in_x1, 4, 34, 9, 11, ARMOR_PALE, mat=0, mottle=True)
        _box(H, sx + 1, sx + 8, 34, 36, 6, 9, ARMOR_PALE, mat=0, mottle=True)
        _box(H, sx + 1, sx + 8, 36, 37, 5, 7, ARMOR_MID, mat=0, mottle=True)

    _box(H, 8, 20, 3, 26, 2, 9, ARMOR_MID, mat=0, mottle=True)
    _box(H, 8, 20, 4, 25, 9, 11, ARMOR_PALE, mat=0, mottle=True)
    for y in range(10, 22):
        for x in range(9, 19):
            if (x + 0.5 - 14.0) ** 2 + (y + 0.5 - 16.0) ** 2 <= 28.0:
                H["rgb"][8:10, y, x] = WELL_BROWN

    _box(H, 9, 19, 25, 34, 2, 6, ARMOR_MID, mat=0, mottle=True)
    _box(H, 10, 18, 26, 32, 6, 7, ARMOR_PALE, mat=0, mottle=True)
    _box(H, 10, 18, 32, 36, 2, 5, ARMOR_STEEL, mat=2)
    _box(H, 11, 17, 33, 36, 4, 5, ARMOR_DARK, mat=12)
    _box(H, 11, 17, 27, 31, 6, 7, ARMOR_DARK, mat=2)

    _box(H, 9, 19, 4, 12, 10, 11, ARMOR_PALE, mat=2)
    for gy in (4, 6, 8, 10):
        _box(H, 10, 18, gy, gy + 1, 10, 11, GUN_CHARCOAL, mat=2)
    for cx in (4.5, 23.5):
        for y in range(3, 9):
            for x in range(1, 27):
                r2 = (x + 0.5 - cx) ** 2 + (y + 0.5 - 6.0) ** 2
                if r2 <= 6.2:
                    H["occ"][10:12, y, x] = True
                    H["rgb"][10:12, y, x] = ARMOR_STEEL if r2 > 2.2 else ARMOR_DARK
                    H["mat"][10:12, y, x] = 2

    for sx_lo, sx_hi in ((0, 5), (23, 28)):
        for y in range(27, 34):
            for x in range(sx_lo, sx_hi):
                dx = x if sx_lo == 0 else (27 - x)
                if dx <= (3 if 28 <= y <= 32 else 1):
                    for z in range(6, 11):
                        if H["occ"][z, y, x]:
                            H["rgb"][z, y, x] = TEAM_BASE
                            H["team"][z, y, x] = 0.96
                            H["mat"][z, y, x] = 1
    for sx_lo, sx_hi in ((0, 7), (21, 28)):
        for y in range(11, 22):
            for x in range(sx_lo, sx_hi):
                dx = x if sx_lo == 0 else (27 - x)
                reach = 5 if 14 <= y <= 19 else (3 if 12 <= y <= 20 else 1)
                if dx <= reach:
                    for z in range(5, 11):
                        if H["occ"][z, y, x]:
                            H["rgb"][z, y, x] = TEAM_BASE
                            H["team"][z, y, x] = 0.96
                            H["mat"][z, y, x] = 1

    _box(H, 6, 8, 32, 34, 9, 11, HEADLIGHT, emis=0.96, mat=15)
    _box(H, 20, 22, 32, 34, 9, 11, HEADLIGHT, emis=0.96, mat=15)
    _box(H, 7, 10, 2, 3, 6, 8, TAILLIGHT, emis=0.92, mat=15)
    _box(H, 18, 21, 2, 3, 6, 8, TAILLIGHT, emis=0.92, mat=15)
    _box(H, 2, 3, 3, 4, 11, 15, ARMOR_DARK, mat=2)
    _box(H, 8, 9, 2, 3, 11, 16, ARMOR_DARK, mat=2)
    _box(H, 19, 20, 2, 3, 11, 17, ARMOR_DARK, mat=2)
    _box(H, 25, 26, 3, 4, 11, 15, ARMOR_DARK, mat=2)

    T = _make_part(18, 22, 16)
    _box(T, 2, 16, 3, 17, 0, 4, ARMOR_MID, mat=0, mottle=True)
    _box(T, 3, 15, 2, 18, 1, 5, ARMOR_PALE, mat=0, mottle=True)
    _box(T, 2, 4, 10, 16, 1, 4, TEAM_BASE, team=0.95, mat=1)
    _box(T, 14, 16, 10, 16, 1, 4, TEAM_BASE, team=0.95, mat=1)
    _box(T, 4, 14, 4, 15, 5, 8, ARMOR_PALE, mat=0, mottle=True)
    _box(T, 5, 13, 5, 14, 8, 10, ARMOR_PALE, mat=0, mottle=True)
    _box(T, 6, 12, 6, 12, 10, 12, ARMOR_PALE, mat=0, mottle=True)
    _box(T, 6, 9, 7, 9, 11, 12, GUN_CHARCOAL, mat=12)
    _box(T, 6, 12, 14, 20, 0, 5, ARMOR_DARK, mat=12)
    _box(T, 7, 11, 15, 21, 1, 4, GUN_CHARCOAL, mat=12)
    _box(T, 10, 11, 14, 16, 5, 8, CYAN_OPTIC, emis=0.96, mat=15)
    _box(T, 12, 13, 3, 4, 9, 16, ARMOR_DARK, mat=2)

    G = _make_part(3, 17, 4)
    _box(G, 0, 3, 0, 16, 0, 3, GUN_CHARCOAL, mat=12)
    for gy in range(1, 15):
        _box(G, 1, 2, gy, gy + 1, 2, 4, GUN_RIDGE if (gy % 2 == 0) else (62, 68, 78), mat=2)
    _box(G, 0, 3, 14, 17, 0, 3, (46, 52, 62), mat=12)
    _box(G, 1, 2, 16, 17, 1, 2, (16, 18, 22), mat=12)

    return encode_vsvox(
        parts=[
            _to_part("grizzly-hull", -1, H, (14.0, 19.0, 0.0), (0.0, 0.0, 0.0)),
            _to_part("grizzly-turret", 0, T, (9.0, 10.0, 0.0), (0.0, -3.5, 11.0), motion={"mode": "sweep", "axis": "z", "direction": 1, "symmetry_period": 1, "speed_deg_s": 40.0, "sweep_deg": 50.0}),
            _to_part("grizzly-gun-0", 1, G, (1.5, 1.5, 1.5), (0.0, 5.0, 2.5), recoil_en=True, sigma=0.9),
        ],
        canonical_size=(28, 38, 28),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        sockets=[
            {"id": "muzzle_0", "parent_id": "grizzly-gun-0", "kind": "muzzle", "local_offset_px": [0.0, 15.5], "local_z_px": 0.0, "yaw_deg": 0.0, "fire_group": "main", "fire_order": 0, "draw_layer": "front", "color": "#ffaa44"},
            {"id": "headlight_l", "parent_id": "grizzly-hull", "kind": "light", "local_offset_px": [-7.0, 14.0], "local_z_px": 10.0, "yaw_deg": 0.0, "fire_group": "", "fire_order": 0, "draw_layer": "auto", "color": "#fff2aa"},
            {"id": "headlight_r", "parent_id": "grizzly-hull", "kind": "light", "local_offset_px": [7.0, 14.0], "local_z_px": 10.0, "yaw_deg": 0.0, "fire_group": "", "fire_order": 0, "draw_layer": "auto", "color": "#fff2aa"},
        ],
        precompute_df="on",
        has_true_underside=True,
    )


def build_gunship() -> bytes:
    H = _make_part(24, 36, 13)
    # Landing skids (real underside detail!)
    _box(H, 6, 8, 12, 28, 0, 2, (48, 54, 62), mat=12)
    _box(H, 16, 18, 12, 28, 0, 2, (48, 54, 62), mat=12)
    _box(H, 7, 8, 15, 17, 2, 4, (64, 70, 80), mat=2)
    _box(H, 16, 17, 15, 17, 2, 4, (64, 70, 80), mat=2)
    _box(H, 7, 8, 23, 25, 2, 4, (64, 70, 80), mat=2)
    _box(H, 16, 17, 23, 25, 2, 4, (64, 70, 80), mat=2)
    # Armored fuselage + cockpit canopy
    _box(H, 8, 16, 12, 31, 4, 10, (92, 104, 118), mat=1, mottle=True)
    _box(H, 9, 15, 29, 34, 5, 9, (74, 86, 98), mat=1)
    _box(H, 9, 15, 25, 31, 7, 10, (70, 210, 245), emis=0.55, mat=4) # cockpit canopy
    # Stub weapon wings + team stripes + wingtip beacons
    _box(H, 1, 23, 16, 22, 6, 8, (112, 124, 138), mat=1)
    _box(H, 2, 7, 17, 21, 7, 9, (42, 184, 214), team=0.95, mat=1)
    _box(H, 17, 22, 17, 21, 7, 9, (42, 184, 214), team=0.95, mat=1)
    _box(H, 1, 2, 18, 20, 7, 8, (255, 70, 50), emis=0.92, mat=15)
    _box(H, 22, 23, 18, 20, 7, 8, (70, 255, 120), emis=0.92, mat=15)
    # Tail boom & vertical fin
    _box(H, 10, 14, 2, 13, 6, 9, (84, 96, 110), mat=1)
    _box(H, 11, 13, 1, 5, 8, 13, (64, 74, 86), mat=2)
    # Rotor mast
    _box(H, 11, 13, 19, 21, 10, 13, (56, 62, 70), mat=12)

    R = _make_part(30, 30, 3)
    _box(R, 13, 17, 13, 17, 0, 3, (46, 52, 60), mat=12)
    _box(R, 0, 30, 14, 16, 1, 2, (36, 40, 48), mat=12)
    _box(R, 14, 16, 0, 30, 1, 2, (36, 40, 48), mat=12)
    _box(R, 0, 2, 14, 16, 1, 2, (235, 190, 45), mat=14)
    _box(R, 28, 30, 14, 16, 1, 2, (235, 190, 45), mat=14)

    return encode_vsvox(
        parts=[
            _to_part("gunship-hull", -1, H, (12.0, 18.0, 0.0), (0.0, 0.0, 0.0), caster_layer=1),
            _to_part("gunship-rotor", 0, R, (15.0, 15.0, 0.0), (0.0, 2.0, 12.0), motion={"mode": "spin", "axis": "z", "direction": 1, "symmetry_period": 4, "speed_deg_s": 540.0, "sweep_deg": 0.0}, caster_layer=1, sigma=0.7),
        ],
        canonical_size=(30, 36, 16),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        sockets=[
            {"id": "wing_l", "parent_id": "gunship-hull", "kind": "muzzle", "local_offset_px": [-8.0, 4.0], "local_z_px": 6.0, "yaw_deg": 0.0, "fire_group": "rockets", "fire_order": 0, "draw_layer": "auto", "color": "#ff9944"},
            {"id": "wing_r", "parent_id": "gunship-hull", "kind": "muzzle", "local_offset_px": [8.0, 4.0], "local_z_px": 6.0, "yaw_deg": 0.0, "fire_group": "rockets", "fire_order": 1, "draw_layer": "auto", "color": "#ff9944"},
        ],
        precompute_df="on",
        has_true_underside=True,
    )


def build_power_factory_128() -> bytes:
    """128x128x96 Micro-Greebled RG8 Industrial Power Factory (strictly <= 58,000 skin voxels, baked 3D Voxel AO, Gate V8 <10 ms!)."""
    from engine.maps import compute_voxel_ao
    W, D, Z = 128, 128, 96
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
    team = np.zeros((Z, D, W), dtype=np.float32)
    emis = np.zeros((Z, D, W), dtype=np.float32)
    mat = np.full((Z, D, W), 6, dtype=np.uint8)  # Concrete default

    def fill(x0, x1, y0, y1, z0, z1, col, m=6, t=0.0, e=0.0):
        occ[z0:z1, y0:y1, x0:x1] = True
        rgb[z0:z1, y0:y1, x0:x1] = col
        mat[z0:z1, y0:y1, x0:x1] = m
        team[z0:z1, y0:y1, x0:x1] = t
        emis[z0:z1, y0:y1, x0:x1] = e

    def carve(x0, x1, y0, y1, z0, z1):
        occ[z0:z1, y0:y1, x0:x1] = False
        team[z0:z1, y0:y1, x0:x1] = 0.0
        emis[z0:z1, y0:y1, x0:x1] = 0.0

    # 1. Stepped fortified foundation plinth (dark steel skirt + beveled concrete apron)
    fill(18, 110, 18, 110, 0, 8, (54, 58, 66), m=2)
    fill(20, 108, 20, 108, 8, 16, (92, 98, 108), m=6)
    # 2. Main armored factory core (solid interior -> compact RG8 skin count!)
    fill(24, 104, 24, 104, 16, 48, (132, 140, 152), m=6)

    # 3. Heavy corner armor buttresses (4 stepped diagonal bastions)
    for bx in (20, 96):
        for by in (20, 96):
            fill(bx, bx + 12, by, by + 12, 8, 34, (78, 86, 98), m=2)
            fill(bx + 2, bx + 10, by + 2, by + 10, 34, 46, (108, 116, 128), m=1)
            fill(bx + 3, bx + 9, by + 3, by + 9, 44, 48, (216, 174, 48), m=1, t=0.90)

    # 4. External vertical steel pilasters & dark horizontal panel seams around all 4 walls
    for px in range(34, 96, 14):
        fill(px, px + 5, 22, 25, 16, 48, (72, 80, 92), m=2)
        fill(px, px + 5, 103, 106, 16, 48, (72, 80, 92), m=2)
        fill(22, 25, px, px + 5, 16, 48, (72, 80, 92), m=2)
        fill(103, 106, px, px + 5, 16, 48, (72, 80, 92), m=2)
    # Dark armor belt band & crisp roof trim
    rgb[28:31, 24:104, 24:104] = (64, 70, 80)
    mat[28:31, 24:104, 24:104] = 2
    rgb[45:48, 24:104, 24:104] = (182, 190, 204)
    mat[45:48, 24:104, 24:104] = 1

    # 5. Recessed front (+Y) armored intake bay framed by yellow/black hazard stripes!
    carve(46, 82, 98, 106, 8, 34)
    fill(46, 82, 94, 98, 8, 34, (32, 36, 44), m=12) # Recessed bay gate
    # Horizontal roller shutter ribs painted onto gate
    for gz in range(12, 32, 4):
        rgb[gz:gz + 2, 94:98, 48:80] = (54, 60, 72)
    # Crisp yellow/black hazard apron & lintel framing bay (mat=14 painted markings)
    for hx in range(44, 84, 4):
        c_haz = (232, 186, 36) if ((hx // 4) % 2 == 0) else (28, 30, 34)
        fill(hx, min(84, hx + 4), 102, 108, 8, 12, c_haz, m=14)
        fill(hx, min(84, hx + 4), 101, 106, 34, 38, c_haz, m=14)
    # Glowing bay status lamps
    fill(44, 47, 103, 106, 31, 34, (255, 168, 48), m=15, e=0.92)
    fill(81, 84, 103, 106, 31, 34, (255, 168, 48), m=15, e=0.92)

    # 6. Recessed side louver grilles & flush chunky 4-vox chrome/steel manifold pipes
    for sy in (42, 66):
        carve(23, 26, sy, sy + 16, 20, 38)
        fill(24, 26, sy, sy + 16, 20, 38, (36, 42, 50), m=12)
        for lz in range(22, 37, 4):
            rgb[lz:lz + 2, sy:sy + 16, 24:26] = (86, 94, 106)
        carve(102, 105, sy, sy + 16, 20, 38)
        fill(102, 104, sy, sy + 16, 20, 38, (36, 42, 50), m=12)
        for lz in range(22, 37, 4):
            rgb[lz:lz + 2, sy:sy + 16, 102:104] = (86, 94, 106)

    # Chunky 4-vox side power conduits fused to upper deck (solid-backed -> low skin count!)
    for cx in (26, 98):
        fill(cx, cx + 4, 38, 86, 48, 54, (156, 168, 184), m=3) # Polished chrome conduits
        for ry in range(42, 84, 12):
            fill(cx - 1, cx + 5, ry, ry + 3, 47, 55, (58, 64, 74), m=2) # Dark steel pipe collars

    # 7. Stepped Upper Industrial Deck + Team-Colored Armored Shroud + Roof Transformer Fins
    fill(30, 98, 30, 98, 48, 64, (148, 156, 168), m=1)
    fill(32, 96, 32, 96, 54, 62, (220, 174, 46), m=1, t=0.92) # Crisp faction color band
    rgb[52:54, 30:98, 30:98] = (54, 60, 70)
    mat[52:54, 30:98, 30:98] = 2
    # Roof radiator transformer blocks along front upper deck
    for fx in range(38, 90, 10):
        fill(fx, fx + 6, 78, 92, 64, 72, (74, 82, 94), m=2)
        rgb[70:72, 78:92, fx:fx + 6] = (144, 154, 168)

    # 8. Twin Octagonal Ribbed Plasma Cooling Towers + Glowing Slotted Containment Cores + Connecting Bridge
    yy, xx = np.mgrid[0:D, 0:W]
    for cx in (46, 82):
        cy = 52
        dx = np.abs(xx - cx)
        dy = np.abs(yy - cy)
        # Octagonal cross-section (max(dx, dy) <= 13 and dx + dy <= 19)
        oct_outer = (np.maximum(dx, dy) <= 13) & ((dx + dy) <= 19)
        oct_core = (np.maximum(dx, dy) <= 9) & ((dx + dy) <= 13)
        for z_i in range(64, 88):
            occ[z_i, oct_outer] = True
            is_ring = (z_i in (65, 66, 73, 74, 81, 82, 86, 87))
            rgb[z_i, oct_outer] = (62, 68, 80) if is_ring else (112, 122, 136)
            mat[z_i, oct_outer] = 2 if is_ring else 1
            if z_i in (68, 69, 70, 71):
                team[z_i, oct_outer] = 0.88
                rgb[z_i, oct_outer] = (224, 178, 48)
        # Glowing cyan plasma reactor windows on 4 cardinal faces + bright crown turbine!
        for z_i in range(75, 85):
            win_x = oct_outer & (dx <= 3) & (dy >= 9)
            win_y = oct_outer & (dy <= 3) & (dx >= 9)
            win_m = win_x | win_y
            rgb[z_i, win_m] = (72, 232, 255)
            emis[z_i, win_m] = 0.95
            mat[z_i, win_m] = 15
        for z_i in range(88, 93):
            occ[z_i, oct_core] = True
            rgb[z_i, oct_core] = (86, 240, 255)
            emis[z_i, oct_core] = 0.96
            mat[z_i, oct_core] = 15

    # Solid steel bridge linking twin cooling towers + glowing status beacon mast
    fill(56, 72, 48, 56, 70, 76, (76, 84, 96), m=2)
    fill(62, 66, 36, 40, 64, 86, (66, 74, 84), m=3)
    fill(61, 67, 35, 41, 86, 90, (255, 86, 52), m=15, e=0.95)

    # Bake real SDF normals + real 3D Voxel AO (emissive-protected!) so every rib, louver & buttress pops!
    nrm = compute_sdf_normals(occ, sigma=1.0, canonical_dz=1.0)
    ao = compute_voxel_ao(occ, radius=2, normals=nrm)
    eff_ao = 1.0 - (1.0 - emis) * 0.44 * (1.0 - ao)
    rgb_ao = np.clip(np.round(rgb.astype(np.float32) * eff_ao[..., None]), 0, 255).astype(np.uint8)

    part = VsvoxPartData(
        part_id="power-factory-main",
        parent_idx=-1,
        occ=occ,
        albedo_ao_rgb=rgb_ao,
        normals=nrm,
        team_mask=team,
        emissive_mask=emis,
        material_ids=mat,
        pivot_xyz=(64.0, 64.0, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
        z_min_phys=0.0,
        z_max_phys=96.0,
        caster_layer_default=0,
    )
    out_bytes = encode_vsvox(
        parts=[part],
        canonical_size=(W, D, Z),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        precompute_df="on",
        has_true_underside=False,
    )
    # Enforce strict RG8 surface budget (<= 58,000 skin voxels, >= 7,279 headroom below 65,279 RG8 cap!)
    dec = decode_vsvox(out_bytes)
    p0 = dec["parts"][0]
    skin_n = int(p0["skin_count"])
    assert p0["grid_mode"] == 0 and skin_n <= 58000, f"power_factory_128 exceeded RG8 budget: mode={p0['grid_mode']} skin_count={skin_n}"
    return out_bytes


def _write_clip_slice_sheets(
    out_dir: Path,
    clip_name: str,
    color_frames: list[np.ndarray],
    team_frames: list[np.ndarray],
    em_frames: list[np.ndarray],
) -> None:
    """Export `(Z, D, W, 4)` frames as a real Aseprite/Pixelorama 2D row=frame, col=Z PNG sheet."""
    nf = len(color_frames)
    Z, D, W, _ = color_frames[0].shape
    for suf, flist in [("", color_frames), ("_team", team_frames), ("_emissive", em_frames)]:
        sheet = np.zeros((nf * D, Z * W, 4), dtype=np.uint8)
        for fi, arr in enumerate(flist):
            for zi in range(Z):
                sheet[fi * D : (fi + 1) * D, zi * W : (zi + 1) * W, :] = arr[zi]
        Image.fromarray(sheet, mode="RGBA").save(out_dir / f"{clip_name}{suf}.png")


def build_trooper_v14() -> bytes:
    """Build RTS-scale Rifle Trooper (`trooper.vsvox`, 16 frames: idle/walk/fire/die) by generating
    real raw 2D PNG slice sheets and compiling them end-to-end through `import_slices_to_vsvox()`.

    Tight RTS scale (standing ~10x12x15, prone die ~10x15x4) guarantees 100% of all 16 frames
    fit cleanly inside the 32 px Impostor Slab Tier (`<= 30x30 px` at every yaw angle!).
    """
    W, D, Z = 16, 18, 16
    cx, cy = W // 2, D // 2

    def _paint_box(col: np.ndarray, tm: np.ndarray, em: np.ndarray, x0: int, x1: int, y0: int, y1: int, z0: int, z1: int, rgb: tuple[int, int, int], t_a: int = 0, e_rgb: tuple[int, int, int] | None = None) -> None:
        xa, xb = max(0, x0), min(W, x1)
        ya, yb = max(0, y0), min(D, y1)
        za, zb = max(0, z0), min(Z, z1)
        if xa >= xb or ya >= yb or za >= zb:
            return
        col[za:zb, ya:yb, xa:xb, :3] = rgb
        col[za:zb, ya:yb, xa:xb, 3] = 255
        if t_a > 0:
            tm[za:zb, ya:yb, xa:xb, :3] = 255
            tm[za:zb, ya:yb, xa:xb, 3] = t_a
        if e_rgb is not None:
            em[za:zb, ya:yb, xa:xb, :3] = e_rgb
            em[za:zb, ya:yb, xa:xb, 3] = 255

    def _make_standing_pose(leg_l_dy: int, leg_r_dy: int, bob_z: int, arm_raise: int, muzzle_flash: bool, recoil_dy: int = 0) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        col = np.zeros((Z, D, W, 4), dtype=np.uint8)
        tm = np.zeros((Z, D, W, 4), dtype=np.uint8)
        em = np.zeros((Z, D, W, 4), dtype=np.uint8)
        # Boots + armored legs (anti-phase stride)
        _paint_box(col, tm, em, cx - 3, cx - 1, cy - 1 + leg_l_dy, cy + 2 + leg_l_dy, 0, 2, (38, 42, 48))
        _paint_box(col, tm, em, cx - 3, cx - 1, cy - 1 + leg_l_dy, cy + 1 + leg_l_dy, 2, 6 + bob_z, (78, 88, 100))
        _paint_box(col, tm, em, cx + 1, cx + 3, cy - 1 + leg_r_dy, cy + 2 + leg_r_dy, 0, 2, (38, 42, 48))
        _paint_box(col, tm, em, cx + 1, cx + 3, cy - 1 + leg_r_dy, cy + 1 + leg_r_dy, 2, 6 + bob_z, (78, 88, 100))
        # Armored torso + backpack + faction-colored chest/shoulders
        _paint_box(col, tm, em, cx - 3, cx + 3, cy - 2, cy + 2, 6 + bob_z, 11 + bob_z, (132, 144, 158))
        _paint_box(col, tm, em, cx - 2, cx + 2, cy - 3, cy - 1, 7 + bob_z, 11 + bob_z, (74, 82, 92))
        _paint_box(col, tm, em, cx - 4, cx - 2, cy - 1, cy + 2, 8 + bob_z, 11 + bob_z, (190, 200, 212), t_a=235)
        _paint_box(col, tm, em, cx + 2, cx + 4, cy - 1, cy + 2, 8 + bob_z, 11 + bob_z, (190, 200, 212), t_a=235)
        # Helmet + glowing cyan visor
        _paint_box(col, tm, em, cx - 2, cx + 2, cy - 2, cy + 2, 11 + bob_z, 15 + bob_z, (176, 188, 202), t_a=180)
        _paint_box(col, tm, em, cx - 1, cx + 1, cy + 1, cy + 2, 12 + bob_z, 14 + bob_z, (70, 232, 255), e_rgb=(70, 232, 255))
        # Pulse rifle held forward along +Y (recoil_dy shifts barrel back on fire frames!)
        rz = 8 + bob_z + arm_raise
        _paint_box(col, tm, em, cx + 1, cx + 3, cy + 1 + recoil_dy, cy + 6 + recoil_dy, rz, rz + 2, (46, 52, 60))
        if muzzle_flash:
            _paint_box(col, tm, em, cx + 1, cx + 3, cy + 6 + recoil_dy, cy + 7 + recoil_dy, rz, rz + 2, (255, 204, 88), e_rgb=(255, 192, 64))
        return col, tm, em

    def _make_die_pose(stage: int) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        col = np.zeros((Z, D, W, 4), dtype=np.uint8)
        tm = np.zeros((Z, D, W, 4), dtype=np.uint8)
        em = np.zeros((Z, D, W, 4), dtype=np.uint8)
        if stage == 0:
            return _make_standing_pose(0, -1, 0, 1, False, -1)
        if stage == 1:
            _paint_box(col, tm, em, cx - 3, cx + 3, cy - 3, cy + 2, 0, 4, (68, 76, 86))
            _paint_box(col, tm, em, cx - 3, cx + 3, cy - 4, cy + 1, 4, 8, (132, 144, 158), t_a=190)
            _paint_box(col, tm, em, cx - 2, cx + 2, cy - 5, cy - 1, 7, 11, (168, 178, 190), t_a=170)
            return col, tm, em
        if stage == 2:
            _paint_box(col, tm, em, cx - 3, cx + 3, cy - 6, cy + 3, 0, 4, (112, 122, 134), t_a=180)
            _paint_box(col, tm, em, cx - 2, cx + 2, cy - 7, cy - 3, 2, 6, (160, 170, 182), t_a=170)
            return col, tm, em
        # Stage 3: flat prone corpse (`10x14x4`)
        _paint_box(col, tm, em, cx - 3, cx - 1, cy + 1, cy + 6, 0, 3, (52, 58, 66))
        _paint_box(col, tm, em, cx + 1, cx + 3, cy + 1, cy + 6, 0, 3, (52, 58, 66))
        _paint_box(col, tm, em, cx - 3, cx + 3, cy - 4, cy + 2, 0, 4, (124, 134, 146), t_a=210)
        _paint_box(col, tm, em, cx - 2, cx + 2, cy - 8, cy - 4, 0, 4, (158, 168, 180), t_a=170)
        _paint_box(col, tm, em, cx + 3, cx + 5, cy - 2, cy + 4, 0, 2, (46, 52, 60))
        return col, tm, em

    idle_f = [_make_standing_pose(0, 0, 0, 0, False), _make_standing_pose(0, 0, 1, 0, False)]
    walk_f = [
        _make_standing_pose(+2, -2, 0, 0, False),
        _make_standing_pose(+1, -1, 1, 0, False),
        _make_standing_pose(0, 0, 1, 0, False),
        _make_standing_pose(-2, +2, 0, 0, False),
        _make_standing_pose(-1, +1, 1, 0, False),
        _make_standing_pose(0, 0, 1, 0, False),
    ]
    fire_f = [
        _make_standing_pose(1, -1, 0, 1, False, 0),
        _make_standing_pose(1, -1, 0, 1, True, -1),
        _make_standing_pose(1, -1, 0, 1, True, -2),
        _make_standing_pose(1, -1, 0, 0, False, -1),
    ]
    die_f = [_make_die_pose(s) for s in range(4)]

    sockets = [
        {
            "id": "muzzle_0",
            "parent_id": "trooper-body",
            "kind": "muzzle",
            "fire_group": "rifle",
            "local_offset_px": [2.0, 6.0],
            "local_z_px": 9.0,
            "yaw_deg": 0.0,
            "color": "#ffbb44",
        }
    ]
    socket_deltas = [
        {"socket_idx": 0, "frame_idx": 8, "delta_offset_px": [0.0, 0.0], "delta_z_px": 1.0, "delta_yaw_deg": 0.0},
        {"socket_idx": 0, "frame_idx": 9, "delta_offset_px": [0.0, -1.0], "delta_z_px": 1.0, "delta_yaw_deg": 0.0},
        {"socket_idx": 0, "frame_idx": 10, "delta_offset_px": [0.0, -2.0], "delta_z_px": 1.0, "delta_yaw_deg": 0.0},
        {"socket_idx": 0, "frame_idx": 15, "delta_offset_px": [2.0, -2.0], "delta_z_px": -8.0, "delta_yaw_deg": 0.0},
    ]

    with tempfile.TemporaryDirectory(prefix="vsvox_trooper_slices_") as td:
        tdir = Path(td)
        for cname, flist in [("idle", idle_f), ("walk", walk_f), ("fire", fire_f), ("die", die_f)]:
            _write_clip_slice_sheets(
                tdir,
                cname,
                [f[0] for f in flist],
                [f[1] for f in flist],
                [f[2] for f in flist],
            )
        payload, _info = import_slices_to_vsvox(
            tdir,
            asset_id="trooper",
            part_id="trooper-body",
            slice_size=(W, D),
            z_order="bottom-to-top",
            sockets=sockets,
            socket_deltas=socket_deltas,
            ao_strength=0.22,
            normal_sigma=0.85,
            canonical_dz=1.0,
            default_elev_deg=42.8,
            precompute_df="on",
            has_true_underside=True,
        )
    return payload


def build_mech_walker_v14() -> bytes:
    """Build 3-part hybrid Bipedal Mech Walker (`mech_walker.vsvox`) via `vscsg/1 + clips`:
    - `mech-legs`: 6-frame anti-phase walking stride (`leg_l` / `leg_r`) + Hip Bobbing Attach Deltas
    - `mech-torso`: static 360-degree rotating cockpit hull (factorized animation!)
    - `mech-gun-0`: Gate 4.1 recoiling autocannon pod + `muzzle_0` socket.
    """
    spec = {
        "schema": "vscsg/1",
        "asset_id": "mech_walker",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "parts": [
            {
                "id": "mech-legs",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "mirror_x": True,
                "ops": [
                    {"type": "chamfer_box", "min": [-5, -4, 9], "max": [5, 4, 13], "chamfer_xy": 1, "chamfer_z": 1, "color": "#586472", "material_id": 1},
                    {"type": "box", "min": [3, -2, 2], "max": [7, 2, 11], "mirror_x": True, "bone": "leg", "bone_pivot": [5, 0, 10], "color": "#808e9c", "material_id": 1, "team": 0.45},
                    {"type": "chamfer_box", "min": [2, -3, 0], "max": [8, 4, 3], "mirror_x": True, "bone": "leg", "bone_pivot": [5, 0, 10], "chamfer_xy": 1, "color": "#343b44", "material_id": 5},
                ],
            },
            {
                "id": "mech-torso",
                "parent_id": "mech-legs",
                "attach_xyz": [0.0, 0.0, 12.5],
                "attach_mode": "free",
                "mirror_x": True,
                "ops": [
                    {"type": "chamfer_box", "min": [-7, -7, 0], "max": [7, 8, 10], "chamfer_xy": 2, "chamfer_z": 2, "color": "#9aa8b8", "material_id": 1},
                    {"type": "chamfer_box", "min": [5, -5, 3], "max": [9, 5, 9], "mirror_x": True, "chamfer_xy": 1, "color": "#d4dee8", "team": 0.92, "material_id": 1},
                    {"type": "box", "min": [-4, 6, 4], "max": [4, 9, 8], "color": "#44e2ff", "emissive": 0.95, "material_id": 4},
                    {"type": "box", "min": [-4, -9, 2], "max": [4, -6, 8], "color": "#3c444e", "material_id": 2},
                ],
            },
            {
                "id": "mech-gun-0",
                "parent_id": "mech-torso",
                "attach_xyz": [9.0, 2.0, 5.0],
                "mirror_x": False,
                "recoil": {"enabled": True, "distance_px": 4.0, "duration_ms": 160, "fire_mode": "simultaneous", "rpm": 140},
                "ops": [
                    {"type": "box", "min": [-2, -2, -2], "max": [2, 4, 2], "color": "#4c5662", "material_id": 2},
                    {"type": "tube", "p0": [0, 3, 0], "p1": [0, 13, 0], "radius": 1.35, "color": "#2f363e", "material_id": 2},
                ],
            },
        ],
        "sockets": [
            {"id": "muzzle_0", "parent_id": "mech-gun-0", "kind": "muzzle", "fire_group": "main", "local_offset_px": [0.0, 13.0], "local_z_px": 0.0, "color": "#ffaa33"},
        ],
        "clips": [
            {
                "id": "walk",
                "part_id": "mech-legs",
                "fps": 10.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": [
                    {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": 0.0}, "leg_r": {"rot_x": 0.0}}},
                    {"hip_bob_z": 1.0, "bones": {"leg_l": {"rot_x": 22.0}, "leg_r": {"rot_x": -22.0}}},
                    {"hip_bob_z": 2.0, "bones": {"leg_l": {"rot_x": 28.0}, "leg_r": {"rot_x": -28.0}}},
                    {"hip_bob_z": 1.0, "bones": {"leg_l": {"rot_x": 0.0}, "leg_r": {"rot_x": 0.0}}},
                    {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": -22.0}, "leg_r": {"rot_x": 22.0}}},
                    {"hip_bob_z": 1.0, "bones": {"leg_l": {"rot_x": -28.0}, "leg_r": {"rot_x": 28.0}}},
                ],
            }
        ],
    }
    bundle = compile_csg_spec(spec, drop_floating=True, strict=True)
    return compiled_csg_to_vsvox_bytes(bundle, ao_strength=0.30, normal_sigma=0.90, precompute_df="on", has_true_underside=True)


def build_bridge_arch() -> bytes:
    """96x32x26 Vaulted Stone/Steel Overpass Bridge (`bridge_arch.vsvox`) for Layered Bridges (v1.4.3):
    - Grounded stone abutments at X in [0..14] & [82..96], open vaulted arch clearance z in [0..20] underneath!
    - Solid road deck at z in [20..24] (`deck_z = 24.0`), low stone/steel parapets z in [24..26], `has_true_underside=True`.
    """
    W, D, Z = 96, 32, 26
    A = _make_part(W, D, Z)
    STONE_DARK = (86, 90, 96)
    STONE_MID = (124, 128, 134)
    STONE_LIGHT = (158, 162, 166)
    ROAD_DARK = (54, 58, 64)
    ROAD_MID = (74, 78, 86)
    STRIPE_YELLOW = (224, 182, 42)
    STEEL_TRIM = (62, 70, 82)

    # 1. Grounded left & right masonry abutments + piers
    _box(A, 0, 14, 1, 31, 0, 24, STONE_MID, mat=6, mottle=True)
    _box(A, 82, 96, 1, 31, 0, 24, STONE_MID, mat=6, mottle=True)
    _box(A, 12, 18, 0, 32, 0, 8, STONE_DARK, mat=6)
    _box(A, 78, 84, 0, 32, 0, 8, STONE_DARK, mat=6)

    # 2. Vaulted structural stone arch span (clearance z < 19 in center so tanks/boats pass underneath!)
    cx_arch = 48.0
    for x in range(14, 82):
        u = abs(float(x) + 0.5 - cx_arch) / 34.0
        arch_bot = int(round(18.0 - 14.0 * (u * u)))
        arch_bot = max(4, min(19, arch_bot))
        # Structural arch soffit & spandrel walls
        _box(A, x, x + 1, 2, 30, arch_bot, 20, STONE_DARK if arch_bot < 16 else STONE_MID, mat=6, mottle=True)
        # Ribbed stone trim on outer faces
        _box(A, x, x + 1, 1, 3, max(4, arch_bot - 1), 22, STONE_LIGHT, mat=6)
        _box(A, x, x + 1, 29, 31, max(4, arch_bot - 1), 22, STONE_LIGHT, mat=6)

    # 3. Roadway deck (z = 20..24 -> deck_z = 24.0) with asphalt & dashed centerline
    _box(A, 0, 96, 2, 30, 20, 24, ROAD_MID, mat=6)
    _box(A, 0, 96, 4, 28, 22, 24, ROAD_DARK, mat=6)
    for sx in range(4, 92, 10):
        _box(A, sx, min(94, sx + 5), 15, 17, 23, 24, STRIPE_YELLOW, mat=14)

    # 4. Crisp 2-vox side curb parapets & corner steel bollards (z = 24..26)
    _box(A, 0, 96, 1, 3, 24, 26, STONE_LIGHT, mat=6)
    _box(A, 0, 96, 29, 31, 24, 26, STONE_LIGHT, mat=6)
    for bx in (2, 24, 47, 70, 92):
        _box(A, bx, bx + 2, 1, 3, 24, 26, STEEL_TRIM, mat=2)
        _box(A, bx, bx + 2, 29, 31, 24, 26, STEEL_TRIM, mat=2)

    return encode_vsvox(
        parts=[
            _to_part("bridge-span", -1, A, (48.0, 16.0, 0.0), (0.0, 0.0, 0.0), sigma=0.9),
        ],
        canonical_size=(W, D, Z),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        sockets=[],
        precompute_df="on",
        has_true_underside=True,
    )


def build_pine_tree() -> bytes:
    """Single-part ground-rooted 16x16x32 pine tree (`mat_id=8` foliage) for IHES wind/downdraft flex."""
    W, D, Z = 16, 16, 32
    A = _make_part(W, D, Z)
    BARK_DARK = (74, 52, 36)
    BARK_MID = (92, 66, 46)
    PINE_DARK = (34, 74, 42)
    PINE_MID = (48, 98, 54)
    PINE_TIP = (74, 126, 68)

    # Solid ground-rooted trunk (z=0..11 -> fb[2] == 0, piv.z == 0 for IHES eligibility!)
    _box(A, 6, 10, 6, 10, 0, 11, BARK_DARK, mat=6, mottle=True)
    _box(A, 7, 9, 7, 9, 0, 14, BARK_MID, mat=6)

    # Layered conical pine boughs (z=8..31, mat_id=8 foliage SSS!)
    tiers = [
        (8, 15, 7.0, PINE_DARK),
        (14, 21, 5.6, PINE_MID),
        (20, 27, 4.2, PINE_MID),
        (26, 32, 2.6, PINE_TIP),
    ]
    for z0, z1, r_base, col in tiers:
        span = max(1, z1 - z0)
        for z in range(z0, z1):
            frac = float(z - z0) / float(span)
            rad = max(0.8, r_base * (1.0 - 0.62 * frac))
            for y in range(D):
                for x in range(W):
                    dx = (x + 0.5) - 8.0
                    dy = (y + 0.5) - 8.0
                    if dx * dx + dy * dy <= rad * rad:
                        c_use = PINE_TIP if (z >= z1 - 2 and dx * dx + dy * dy > (rad * 0.55) ** 2) else col
                        _box(A, x, x + 1, y, y + 1, z, z + 1, c_use, mat=8, mottle=True)

    return encode_vsvox(
        parts=[
            _to_part("pine-tree", -1, A, (8.0, 8.0, 0.0), (0.0, 0.0, 0.0), sigma=0.85),
        ],
        canonical_size=(W, D, Z),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        sockets=[],
        precompute_df="on",
        has_true_underside=False,
    )


def build_hover_skiff() -> bytes:
    """Sleek amphibious 20x30x7 hover skiff (height 7 < 9.0 vox under-bridge arch trim!)."""
    W, D, Z = 20, 30, 7
    A = _make_part(W, D, Z)
    SKIRT = (42, 46, 52)
    HULL_DARK = (74, 86, 98)
    HULL_MAIN = (118, 134, 148)
    TRIM_LIGHT = (168, 182, 194)
    TEAM_STRIPE = (224, 184, 52)
    CANOPY = (64, 148, 210)
    GLOW_CYAN = (72, 232, 255)

    # Hover cushion skirt (z=0..2)
    _box(A, 2, 18, 2, 28, 0, 2, SKIRT, mat=4, mottle=True)
    # Tapered bow & armored deck (z=2..5)
    _box(A, 3, 17, 3, 25, 2, 5, HULL_MAIN, mat=1, mottle=True)
    _box(A, 5, 15, 25, 29, 2, 4, HULL_DARK, mat=2)
    _box(A, 7, 13, 28, 30, 2, 4, TRIM_LIGHT, mat=2)
    # Team color chevrons along port/starboard flanks
    _box(A, 3, 5, 8, 22, 3, 5, TEAM_STRIPE, mat=1, team=0.95)
    _box(A, 15, 17, 8, 22, 3, 5, TEAM_STRIPE, mat=1, team=0.95)
    # Low-profile armored cockpit & twin forward autocannon turret (z=5..7 -> max Z = 7!)
    _box(A, 6, 14, 11, 20, 5, 7, CANOPY, mat=5)
    _box(A, 7, 13, 18, 24, 5, 7, HULL_DARK, mat=12)
    _box(A, 9, 11, 23, 28, 5, 6, TRIM_LIGHT, mat=2)
    # Rear twin emissive hover thrusters
    _box(A, 4, 8, 2, 4, 2, 4, GLOW_CYAN, mat=15, emis=0.92)
    _box(A, 12, 16, 2, 4, 2, 4, GLOW_CYAN, mat=15, emis=0.92)

    sockets = [
        {"id": "muzzle_0", "parent_id": "skiff-hull", "local_offset_px": [0.0, 14.0], "local_z_px": 5.5, "yaw_deg": 0.0, "kind": "muzzle", "fire_group": "cannon"},
        {"id": "exhaust_0", "parent_id": "skiff-hull", "local_offset_px": [0.0, -13.0], "local_z_px": 3.0, "yaw_deg": 180.0, "kind": "exhaust", "fire_group": ""},
    ]
    return encode_vsvox(
        parts=[
            _to_part("skiff-hull", -1, A, (10.0, 15.0, 0.0), (0.0, 0.0, 0.0), sigma=0.8),
        ],
        canonical_size=(W, D, Z),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        sockets=sockets,
        precompute_df="on",
        has_true_underside=True,
    )


def main() -> None:
    out_dir = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
    out_dir.mkdir(parents=True, exist_ok=True)

    for fname, fn in [
        ("grizzly_v2.vsvox", build_grizzly_v2),
        ("gunship.vsvox", build_gunship),
        ("power_factory_128.vsvox", build_power_factory_128),
        ("trooper.vsvox", build_trooper_v14),
        ("mech_walker.vsvox", build_mech_walker_v14),
        ("bridge_arch.vsvox", build_bridge_arch),
        ("pine_tree.vsvox", build_pine_tree),
        ("hover_skiff.vsvox", build_hover_skiff),
    ]:
        data = fn()
        target = out_dir / fname
        target.write_bytes(data)
        man = write_vsvox_manifest(target, data)
        print(
            f"Wrote {target.relative_to(REPO_ROOT)} ({len(data) / 1024.0:.2f} KB) "
            f"| parts={man['part_ids']} clips={man.get('clip_ids', [])} sockets={man['socket_ids']}"
        )


if __name__ == "__main__":
    main()
