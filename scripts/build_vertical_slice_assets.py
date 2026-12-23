#!/usr/bin/env python3
"""Generate the 3 canonical `.vsvox` v1 assets for the Godot 4.3+ Physical RTS Vertical Slice:

1. `grizzly_v2.vsvox`       — Pixel-faithful 3-part Grizzly V2 tank (28x38x17 hull + turret + gun)
2. `gunship.vsvox`          — 2-part elevated gunship (hull + pure-yaw rotor, caster_layer=1)
3. `power_factory_128.vsvox`— 128x128x96 RG8 building with precomputed df_zlib/grid_zlib (Gate V8 <10ms)
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT))

from engine.maps import compute_sdf_normals
from engine.vsvox import VsvoxPartData, encode_vsvox, write_vsvox_manifest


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
    """128x128x96 RG8 industrial power factory (<=65,279 skin voxels -> RG8 default, Gate V8 <10 ms!)."""
    W, D, Z = 128, 128, 96
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
    team = np.zeros((Z, D, W), dtype=np.float32)
    emis = np.zeros((Z, D, W), dtype=np.float32)
    mat = np.full((Z, D, W), 6, dtype=np.uint8) # Concrete

    # Main fortified concrete base (solid interior -> compact RG8 skin count ~48K!)
    occ[0:48, 22:106, 22:106] = True
    rgb[0:48, 22:106, 22:106] = (128, 134, 144)
    # Upper stepped industrial deck
    occ[48:66, 30:98, 30:98] = True
    rgb[48:66, 30:98, 30:98] = (156, 162, 174)
    # Team color banner around upper perimeter
    team[54:62, 30:98, 30:98] = 0.92
    rgb[54:62, 30:98, 30:98] = (218, 172, 46)
    mat[54:62, 30:98, 30:98] = 1
    # Twin plasma cooling towers + glowing cyan reactor cores
    for cx in (46, 82):
        occ[66:90, 44:76, cx - 12:cx + 12] = True
        rgb[66:90, 44:76, cx - 12:cx + 12] = (104, 112, 126)
        mat[66:90, 44:76, cx - 12:cx + 12] = 2
        occ[84:94, 52:68, cx - 6:cx + 6] = True
        rgb[84:94, 52:68, cx - 6:cx + 6] = (72, 232, 255)
        emis[84:94, 52:68, cx - 6:cx + 6] = 0.95
        mat[84:94, 52:68, cx - 6:cx + 6] = 15

    # Fast analytical normals for 128x128x96 (box faces + smooth SDF)
    nrm = compute_sdf_normals(occ, sigma=1.2, canonical_dz=1.0)
    part = VsvoxPartData(
        part_id="power-factory-main",
        parent_idx=-1,
        occ=occ,
        albedo_ao_rgb=rgb,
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
    return encode_vsvox(
        parts=[part],
        canonical_size=(W, D, Z),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        precompute_df="on",
        has_true_underside=False,
    )


def main() -> None:
    out_dir = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
    out_dir.mkdir(parents=True, exist_ok=True)

    for fname, fn in [
        ("grizzly_v2.vsvox", build_grizzly_v2),
        ("gunship.vsvox", build_gunship),
        ("power_factory_128.vsvox", build_power_factory_128),
    ]:
        data = fn()
        target = out_dir / fname
        target.write_bytes(data)
        man = write_vsvox_manifest(target, data)
        print(
            f"Wrote {target.relative_to(REPO_ROOT)} ({len(data) / 1024.0:.2f} KB) "
            f"| parts={man['part_ids']} sockets={man['socket_ids']}"
        )


if __name__ == "__main__":
    main()
