"""Chebyshev L∞ 3D Distance Field, Skin Extraction, RG8/RGBA8 Grid3D, and Strict Single-Axis 3D DDA.

Implements Gates 1.2 and 2 of the frozen VoxelStack Dual-Mode contract (v1.0-rc2):
- 6-connected skin voxel extraction & structural interior_rgb computation.
- Provably exact Chebyshev L∞ 3D Distance Field (vectorized separable box-dilation AND
  exact scalar 2-pass 26-neighbor sweep reference matching JS/C/Godot).
- Grid3D UNORM8 builder: RG8 (<= 65,279 skin voxels) with automatic RGBA8 upgrade (> 65,279).
- Strict Single-Axis 3D DDA + Exact Integer L∞ Slab Jump (zero 45-deg diagonal teleport,
  zero floating-point epsilon loops, 100% invariant to canonical_dz / z_scale).
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any

import numpy as np

RG8_MAX_SKIN_VOXELS = 65279  # 65535 - 256


@dataclass
class RayHit:
    """Result of a Strict Single-Axis 3D DDA ray trace in integer voxel index space."""

    hit: bool
    is_interior: bool = False
    skin_idx: int = -1
    voxel: tuple[int, int, int] = (-1, -1, -1)  # (x, y, z)
    t_index: float = 0.0
    pos_g: tuple[float, float, float] = (0.0, 0.0, 0.0)
    face_normal_g: tuple[float, float, float] = (0.0, 0.0, 1.0)
    steps: int = 0


def extract_skin_mask(occ: np.ndarray) -> np.ndarray:
    """Extract solid voxels touching at least one 6-connected air or boundary neighbor.

    Args:
        occ: Boolean occupancy array of shape (Z, D, W).

    Returns:
        Boolean array of shape (Z, D, W) where True indicates a skin voxel.
    """
    occ_b = np.asarray(occ, dtype=bool)
    if occ_b.ndim != 3:
        raise ValueError(f"Expected 3D occupancy (Z, D, W), got {occ_b.shape}")
    if not occ_b.any():
        return np.zeros_like(occ_b, dtype=bool)

    padded = np.pad(occ_b, 1, mode="constant", constant_values=False)
    enclosed = (
        padded[:-2, 1:-1, 1:-1]
        & padded[2:, 1:-1, 1:-1]
        & padded[1:-1, :-2, 1:-1]
        & padded[1:-1, 2:, 1:-1]
        & padded[1:-1, 1:-1, :-2]
        & padded[1:-1, 1:-1, 2:]
    )
    return occ_b & (~enclosed)


def compute_interior_rgb(
    occ: np.ndarray,
    skin_mask: np.ndarray,
    albedo_u8: np.ndarray,
    darken: float = 0.55,
) -> tuple[int, int, int]:
    """Compute structural cross-section interior RGB (mean skin RGB darkened by 0.55x)."""
    mask = np.asarray(skin_mask, dtype=bool)
    if not mask.any():
        mask = np.asarray(occ, dtype=bool)
    if not mask.any():
        return (72, 76, 84)
    pts = np.asarray(albedo_u8[mask, :3], dtype=np.float32)
    mean_rgb = np.mean(pts, axis=0) * float(darken)
    r, g, b = np.clip(np.round(mean_rgb), 0.0, 255.0).astype(np.int32).tolist()
    return (int(r), int(g), int(b))


def _dilate_3x3x3_bool(mask: np.ndarray) -> np.ndarray:
    """Exact unit Chebyshev L∞ ball dilation via 3 separable 1D 3-tap OR passes."""
    Z, D, W = mask.shape
    out = mask.copy()
    if Z > 1:
        tmp = out.copy()
        out[1:, :, :] |= tmp[:-1, :, :]
        out[:-1, :, :] |= tmp[1:, :, :]
    if D > 1:
        tmp = out.copy()
        out[:, 1:, :] |= tmp[:, :-1, :]
        out[:, :-1, :] |= tmp[:, 1:, :]
    if W > 1:
        tmp = out.copy()
        out[:, :, 1:] |= tmp[:, :, :-1]
        out[:, :, :-1] |= tmp[:, :, 1:]
    return out


def compute_chebyshev_df_3d(occ: np.ndarray, max_dist: int = 255) -> np.ndarray:
    """Compute the EXACT Chebyshev (L∞) 3D distance field in fast vectorized NumPy.

    Semantics:
    - Solid voxel (`occ == True`): `0`
    - Air voxel (`occ == False`): `min(max_dist, min_{s in Solid} max(|z-sz|, |y-sy|, |x-sx|))`
      Guaranteed `>= 1` on every air voxel and NEVER overestimates true L∞ distance.
    """
    occ_b = np.asarray(occ, dtype=bool)
    if occ_b.ndim != 3:
        raise ValueError(f"Expected 3D occupancy (Z, D, W), got {occ_b.shape}")
    cap = max(1, min(255, int(max_dist)))

    if not occ_b.any():
        return np.full(occ_b.shape, cap, dtype=np.uint8)
    if occ_b.all():
        return np.zeros(occ_b.shape, dtype=np.uint8)

    df = np.zeros(occ_b.shape, dtype=np.uint8)
    cur = occ_b.copy()

    for d in range(1, cap + 1):
        air = ~cur
        if not air.any():
            break
        df[air] = d
        if d < cap:
            cur = _dilate_3x3x3_bool(cur)

    return df


def compute_chebyshev_df_3d_two_pass(occ: np.ndarray, max_dist: int = 255) -> np.ndarray:
    """Exact in-place 2-Pass 26-Neighbor Sweep reference matching JS/C runtime algorithm.

    Used to cross-verify exact parity with `compute_chebyshev_df_3d` and brute-force L∞.
    """
    occ_b = np.asarray(occ, dtype=bool)
    Z, D, W = occ_b.shape
    cap = max(1, min(255, int(max_dist)))
    df = np.where(occ_b, 0, cap).astype(np.int32)

    # Precompute 13 causal forward offsets and 13 anti-causal backward offsets
    fwd_offsets: list[tuple[int, int, int]] = []
    bwd_offsets: list[tuple[int, int, int]] = []
    for dz in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                if dz == 0 and dy == 0 and dx == 0:
                    continue
                if dz < 0 or (dz == 0 and dy < 0) or (dz == 0 and dy == 0 and dx < 0):
                    fwd_offsets.append((dz, dy, dx))
                else:
                    bwd_offsets.append((dz, dy, dx))

    # Forward pass (z, y, x ascending)
    for z in range(Z):
        for y in range(D):
            for x in range(W):
                cur = int(df[z, y, x])
                if cur == 0:
                    continue
                best = cur
                for dz, dy, dx in fwd_offsets:
                    nz, ny, nx = z + dz, y + dy, x + dx
                    if 0 <= nz < Z and 0 <= ny < D and 0 <= nx < W:
                        cand = int(df[nz, ny, nx]) + 1
                        if cand < best:
                            best = cand
                df[z, y, x] = best

    # Backward pass (z, y, x descending)
    for z in range(Z - 1, -1, -1):
        for y in range(D - 1, -1, -1):
            for x in range(W - 1, -1, -1):
                cur = int(df[z, y, x])
                if cur == 0:
                    continue
                best = cur
                for dz, dy, dx in bwd_offsets:
                    nz, ny, nx = z + dz, y + dy, x + dx
                    if 0 <= nz < Z and 0 <= ny < D and 0 <= nx < W:
                        cand = int(df[nz, ny, nx]) + 1
                        if cand < best:
                            best = cand
                df[z, y, x] = best

    return np.clip(df, 0, cap).astype(np.uint8)


def build_grid3d(
    occ: np.ndarray,
    skin_mask: np.ndarray | None = None,
    df: np.ndarray | None = None,
    force_mode: int | None = None,
    skin_index_offset: int = 0,
) -> tuple[np.ndarray, int, np.ndarray, np.ndarray]:
    """Pack occupancy, skin indices, and Chebyshev L∞ DF into RG8 or RGBA8 UNORM8 Grid3D.

    Returns:
        `(grid_u8, grid_mode, skin_coords_zyx, df_u8)` where:
        - `grid_mode == 0`: `grid_u8` shape `(Z, D, W, 2)` uint8 (RG8 UNORM):
            `v16 = R + 256*G`: `0` interior, `1..255` air L∞, `256..65535` skin `idx = v16 - 256`.
        - `grid_mode == 1`: `grid_u8` shape `(Z, D, W, 4)` uint8 (RGBA8 UNORM):
            `R = 0` interior, `1..254` air L∞, `255` skin with 24-bit `idx = G + 256*B + 65536*A`.
        - `skin_coords_zyx`: `(N_skin, 3)` int32 coordinates in deterministic C-order `(z, y, x)`.
    """
    occ_b = np.asarray(occ, dtype=bool)
    Z, D, W = occ_b.shape
    skin_b = extract_skin_mask(occ_b) if skin_mask is None else np.asarray(skin_mask, dtype=bool)
    skin_coords = np.argwhere(skin_b).astype(np.int32)
    skin_count = int(skin_coords.shape[0])
    idx_base = max(0, int(skin_index_offset))
    max_skin_end = idx_base + skin_count

    if force_mode is None:
        grid_mode = 0 if max_skin_end <= RG8_MAX_SKIN_VOXELS else 1
    else:
        grid_mode = int(force_mode)
        if grid_mode == 0 and max_skin_end > RG8_MAX_SKIN_VOXELS:
            raise ValueError(f"skin_end={max_skin_end} exceeds RG8 limit ({RG8_MAX_SKIN_VOXELS})")

    df_cap = 255 if grid_mode == 0 else 254
    df_u8 = compute_chebyshev_df_3d(occ_b, max_dist=df_cap) if df is None else np.clip(df, 0, df_cap).astype(np.uint8)
    air = ~occ_b

    if grid_mode == 0:
        grid = np.zeros((Z, D, W, 2), dtype=np.uint8)
        # Interior stays (0, 0). Air gets (df, 0) where df in [1..255].
        grid[air, 0] = np.maximum(df_u8[air], 1)
        if skin_count > 0:
            v16 = np.arange(256 + idx_base, 256 + idx_base + skin_count, dtype=np.uint32)
            zz, yy, xx = skin_coords[:, 0], skin_coords[:, 1], skin_coords[:, 2]
            grid[zz, yy, xx, 0] = (v16 & 0xFF).astype(np.uint8)
            grid[zz, yy, xx, 1] = ((v16 >> 8) & 0xFF).astype(np.uint8)
    else:
        grid = np.zeros((Z, D, W, 4), dtype=np.uint8)
        grid[air, 0] = np.maximum(np.minimum(df_u8[air], 254), 1)
        if skin_count > 0:
            idx = np.arange(idx_base, idx_base + skin_count, dtype=np.uint32)
            zz, yy, xx = skin_coords[:, 0], skin_coords[:, 1], skin_coords[:, 2]
            grid[zz, yy, xx, 0] = 255
            grid[zz, yy, xx, 1] = (idx & 0xFF).astype(np.uint8)
            grid[zz, yy, xx, 2] = ((idx >> 8) & 0xFF).astype(np.uint8)
            grid[zz, yy, xx, 3] = ((idx >> 16) & 0xFF).astype(np.uint8)

    return grid, grid_mode, skin_coords, df_u8


def _decode_grid_cell(grid_u8: np.ndarray, grid_mode: int, cx: int, cy: int, cz: int) -> tuple[int, int]:
    """Return `(kind, payload)` for cell `(cx, cy, cz)`:
    - kind == 0: interior solid (`payload = 0`)
    - kind == 1: air (`payload = L∞ distance >= 1`)
    - kind == 2: skin hit (`payload = skin_idx >= 0`)
    """
    if grid_mode == 0:
        r = int(grid_u8[cz, cy, cx, 0])
        g = int(grid_u8[cz, cy, cx, 1])
        v16 = r + (g << 8)
        if v16 == 0:
            return (0, 0)
        if v16 <= 255:
            return (1, v16)
        return (2, v16 - 256)

    r = int(grid_u8[cz, cy, cx, 0])
    if r == 0:
        return (0, 0)
    if r < 255:
        return (1, r)
    idx = (
        int(grid_u8[cz, cy, cx, 1])
        | (int(grid_u8[cz, cy, cx, 2]) << 8)
        | (int(grid_u8[cz, cy, cx, 3]) << 16)
    )
    return (2, idx)


def strict_single_axis_dda_cpu(
    grid_u8: np.ndarray,
    grid_mode: int,
    ray_origin_g: tuple[float, float, float],
    ray_dir_g: tuple[float, float, float],
    cutaway_z: int | None = None,
    max_steps: int = 512,
    use_df_skip: bool = True,
) -> RayHit:
    """Reference Strict Single-Axis 3D DDA + Exact Integer L∞ Slab Jump in index space.

    Matches Gate 2.2 identically:
    - Ray `(ray_origin_g, ray_dir_g)` is ALREADY transformed into integer voxel index space
      (so `canonical_dz / z_scale` and arbitrary 6-DOF rotations never distort L∞ jumps).
    - Uses Strict Single-Axis Tie-Break (`X <= Y && X <= Z`, else `Y <= Z`, else `Z`) so a
      45-degree isometric ray NEVER teleports diagonally through 1-voxel walls into interior.
    - Performs exact integer `L∞` slab jumps with zero arbitrary floating-point epsilon loops.
    """
    Z, D, W = grid_u8.shape[:3]
    z_lim = Z if cutaway_z is None else max(0, min(Z, int(cutaway_z)))
    if W <= 0 or D <= 0 or z_lim <= 0:
        return RayHit(hit=False)

    ox, oy, oz = float(ray_origin_g[0]), float(ray_origin_g[1]), float(ray_origin_g[2])
    dx, dy, dz = float(ray_dir_g[0]), float(ray_dir_g[1]), float(ray_dir_g[2])
    d_len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if d_len < 1e-12:
        return RayHit(hit=False)
    dx /= d_len
    dy /= d_len
    dz /= d_len

    bmin = (0.0, 0.0, 0.0)
    bmax = (float(W), float(D), float(z_lim))
    o_arr = (ox, oy, oz)
    d_arr = (dx, dy, dz)

    # Exact Ray-AABB slab intersection
    t_enter = -1e30
    t_exit = 1e30
    enter_axis = -1
    inv_d = [0.0, 0.0, 0.0]

    for a in range(3):
        da = d_arr[a]
        if abs(da) < 1e-12:
            if o_arr[a] < bmin[a] or o_arr[a] >= bmax[a]:
                return RayHit(hit=False)
            inv_d[a] = 1e30
        else:
            inv = 1.0 / da
            inv_d[a] = inv
            t0 = (bmin[a] - o_arr[a]) * inv
            t1 = (bmax[a] - o_arr[a]) * inv
            if t0 > t1:
                t0, t1 = t1, t0
            if t0 > t_enter:
                t_enter = t0
                enter_axis = a
            if t1 < t_exit:
                t_exit = t1

    if t_exit < max(0.0, t_enter):
        return RayHit(hit=False)

    t = max(0.0, t_enter)
    # Determine initial integer voxel strictly clamped inside [0..dim-1]
    dims = (W, D, z_lim)
    step = [1 if d_arr[a] >= 0.0 else -1 for a in range(3)]
    c = [0, 0, 0]
    for a in range(3):
        if t == t_enter and a == enter_axis and t_enter > 0.0:
            c[a] = 0 if step[a] > 0 else dims[a] - 1
        else:
            pos_a = o_arr[a] + t * d_arr[a]
            ci = int(math.floor(pos_a))
            if ci < 0:
                ci = 0
            elif ci >= dims[a]:
                ci = dims[a] - 1
            c[a] = ci

    face_n = [0.0, 0.0, 1.0]
    if t_enter > 0.0 and enter_axis >= 0:
        face_n = [0.0, 0.0, 0.0]
        face_n[enter_axis] = -float(step[enter_axis])

    def _init_tmax(cell: list[int]) -> tuple[list[float], list[float]]:
        tm = [1e30, 1e30, 1e30]
        td = [1e30, 1e30, 1e30]
        for a in range(3):
            da = d_arr[a]
            if abs(da) >= 1e-12:
                next_b = float(cell[a] + 1) if step[a] > 0 else float(cell[a])
                tm[a] = (next_b - o_arr[a]) * inv_d[a]
                td[a] = abs(inv_d[a])
        return tm, td

    t_max, t_delta = _init_tmax(c)

    for step_idx in range(1, max_steps + 1):
        cx, cy, cz = c[0], c[1], c[2]
        if cx < 0 or cx >= W or cy < 0 or cy >= D or cz < 0 or cz >= z_lim:
            return RayHit(hit=False, steps=step_idx)

        kind, payload = _decode_grid_cell(grid_u8, grid_mode, cx, cy, cz)
        if kind == 2:  # Skin Hit
            return RayHit(
                hit=True,
                is_interior=False,
                skin_idx=payload,
                voxel=(cx, cy, cz),
                t_index=t,
                pos_g=(ox + t * dx, oy + t * dy, oz + t * dz),
                face_normal_g=(face_n[0], face_n[1], face_n[2]),
                steps=step_idx,
            )
        if kind == 0:  # Solid Interior (exposed by cutaway or ray origin inside)
            return RayHit(
                hit=True,
                is_interior=True,
                skin_idx=-1,
                voxel=(cx, cy, cz),
                t_index=t,
                pos_g=(ox + t * dx, oy + t * dy, oz + t * dz),
                face_normal_g=(face_n[0], face_n[1], face_n[2]),
                steps=step_idx,
            )

        # Air cell with Chebyshev L∞ distance `dist >= 1`
        dist = payload
        if use_df_skip and dist >= 2:
            # Exact Integer L∞ Slab Jump out of guaranteed-empty cube B_empty = [c-(d-1), c+d]
            win_axis = -1
            t_jump = 1e30
            b_far = [0, 0, 0]
            for a in range(3):
                bf = (c[a] + dist) if step[a] > 0 else (c[a] - dist + 1)
                b_far[a] = bf
                if abs(d_arr[a]) >= 1e-12:
                    te = (float(bf) - o_arr[a]) * inv_d[a]
                    # Strict single-axis tie-break X -> Y -> Z
                    if te < t_jump:
                        t_jump = te
                        win_axis = a

            if win_axis < 0:
                return RayHit(hit=False, steps=step_idx)

            t = max(t, t_jump)
            lo = [c[a] - (dist - 1) for a in range(3)]
            hi = [c[a] + (dist - 1) for a in range(3)]
            c_new = [0, 0, 0]
            for a in range(3):
                if a == win_axis:
                    c_new[a] = b_far[a] if step[a] > 0 else (b_far[a] - 1)
                else:
                    ci = int(math.floor(o_arr[a] + t * d_arr[a]))
                    if ci < lo[a]:
                        ci = lo[a]
                    elif ci > hi[a]:
                        ci = hi[a]
                    c_new[a] = ci
            c = c_new
            face_n = [0.0, 0.0, 0.0]
            face_n[win_axis] = -float(step[win_axis])
            t_max, t_delta = _init_tmax(c)
        else:
            # Strict Single-Axis 3D DDA (NEVER steps two axes simultaneously!)
            if t_max[0] <= t_max[1] and t_max[0] <= t_max[2]:
                t = max(t, t_max[0])
                c[0] += step[0]
                t_max[0] += t_delta[0]
                face_n = [-float(step[0]), 0.0, 0.0]
            elif t_max[1] <= t_max[2]:
                t = max(t, t_max[1])
                c[1] += step[1]
                t_max[1] += t_delta[1]
                face_n = [0.0, -float(step[1]), 0.0]
            else:
                t = max(t, t_max[2])
                c[2] += step[2]
                t_max[2] += t_delta[2]
                face_n = [0.0, 0.0, -float(step[2])]

    return RayHit(hit=False, steps=max_steps)


def world_ray_to_index_ray(
    ray_origin_w: np.ndarray | tuple[float, float, float],
    ray_dir_w: np.ndarray | tuple[float, float, float],
    part_pos_w: np.ndarray | tuple[float, float, float],
    part_rot_mat3: np.ndarray,
    pivot_grid_xyz: tuple[float, float, float],
    canonical_dz: float = 1.0,
    part_scale: float = 1.0,
) -> tuple[tuple[float, float, float], tuple[float, float, float]]:
    """Transform a world-space ray into integer voxel index space (Gate 2.1).

    Proves L∞ Chebyshev invariance under arbitrary 6-DOF rotation AND non-unit `canonical_dz`.
    """
    ow = np.asarray(ray_origin_w, dtype=np.float64)
    dw = np.asarray(ray_dir_w, dtype=np.float64)
    tw = np.asarray(part_pos_w, dtype=np.float64)
    rot_inv = np.asarray(part_rot_mat3, dtype=np.float64).T  # orthonormal inverse
    inv_s = 1.0 / max(1e-6, float(part_scale))
    inv_dz = 1.0 / max(1e-6, float(canonical_dz))

    o_loc = rot_inv @ ((ow - tw) * inv_s)
    d_loc = rot_inv @ dw

    o_g = (
        float(o_loc[0] + pivot_grid_xyz[0]),
        float(o_loc[1] + pivot_grid_xyz[1]),
        float(o_loc[2] * inv_dz + pivot_grid_xyz[2]),
    )
    dg_raw = np.array([d_loc[0], d_loc[1], d_loc[2] * inv_dz], dtype=np.float64)
    dg_len = float(np.linalg.norm(dg_raw))
    if dg_len < 1e-12:
        return o_g, (0.0, 0.0, -1.0)
    dg = dg_raw / dg_len
    return o_g, (float(dg[0]), float(dg[1]), float(dg[2]))
