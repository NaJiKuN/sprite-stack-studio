"""Parametric Spec Inheritance (`extends`/`remove`/`use`) & Infantry Kit Library (`vscsg/2`).

Pure Python stdlib (zero PyYAML, zero eval()/exec()).
"""

from __future__ import annotations

import copy
import json
import math
import re
from pathlib import Path
from typing import Any

STUDIO_ROOT = Path(__file__).resolve().parent.parent

_META_KEYS = ("extends", "remove", "use", "defaults", "with")
_EXACT_PARAM_RE = re.compile(r"^\$([A-Za-z_][A-Za-z0-9_]*)$")
_EMBED_PARAM_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}")
_SAFE_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")


def _swap_lateral(name: str) -> str:
    if name.endswith("_l"):
        return name[:-2] + "_r"
    if name.endswith("_r"):
        return name[:-2] + "_l"
    return name


def _is_finite_num(v: Any) -> bool:
    return not isinstance(v, bool) and isinstance(v, (int, float)) and math.isfinite(float(v))


def _resolve_safe_json_path(
    raw_ref: str,
    *,
    base_dir: Path | None,
    allowed_root: Path | None,
    origin_ctx: str,
    suffixes: tuple[str, ...] = (".json",),
) -> Path:
    """Strictly resolve a relative `.json` path confined inside `allowed_root` (blocks traversal & symlink escapes)."""
    s = str(raw_ref or "").strip()
    if not s or "\x00" in s or "\\" in s or ":" in s or s.startswith("/"):
        raise ValueError(f"Unsafe path reference {raw_ref!r} in {origin_ctx}: absolute/drive paths are forbidden.")
    parts = s.split("/")
    if any(part in ("..", "") for part in parts):
        raise ValueError(f"Unsafe path reference {raw_ref!r} in {origin_ctx}: path traversal ('..') is forbidden.")
    if base_dir is None or allowed_root is None:
        raise ValueError(
            f"Cannot resolve relative path {raw_ref!r} in {origin_ctx} without base_dir."
        )

    root_res = allowed_root.resolve()
    base_res = base_dir.resolve()
    if not base_res.is_relative_to(root_res):
        raise ValueError(f"base_dir escapes allowed root in {origin_ctx}.")

    candidates = [s]
    if not any(s.lower().endswith(sfx) for sfx in suffixes):
        for sfx in suffixes:
            candidates.append(s + sfx)

    for rel in candidates:
        cand = (base_res / rel).resolve()
        if not cand.is_relative_to(root_res):
            raise ValueError(
                f"Path reference {raw_ref!r} in {origin_ctx} escapes allowed directory '{root_res}'."
            )
        if cand.is_file():
            return cand

    raise ValueError(f"Referenced file {raw_ref!r} not found under '{base_res}' (from {origin_ctx}).")


def _load_json_object(path: Path, origin_ctx: str) -> dict[str, Any]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(f"Failed to load JSON {path.name} in {origin_ctx}: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError(f"Expected JSON object in {path.name} (from {origin_ctx}).")
    return data


def _substitute_params(obj: Any, params: dict[str, Any], origin: str) -> Any:
    """Safely substitute `"$param"` (typed) and `"${param}"` (formatted) with zero `eval()`."""
    if isinstance(obj, str):
        m = _EXACT_PARAM_RE.match(obj)
        if m:
            key = m.group(1)
            if key not in params:
                raise ValueError(
                    f"Unknown parameter '${key}' in {origin}. Available: {sorted(params.keys())}"
                )
            return copy.deepcopy(params[key])

        if "${" in obj:
            def _repl(match: re.Match[str]) -> str:
                key = match.group(1)
                if key not in params:
                    raise ValueError(
                        f"Unknown parameter '${{{key}}}' in {origin}. Available: {sorted(params.keys())}"
                    )
                return str(params[key])

            return _EMBED_PARAM_RE.sub(_repl, obj)
        return obj

    if isinstance(obj, list):
        return [_substitute_params(item, params, origin) for item in obj]
    if isinstance(obj, dict):
        return {k: _substitute_params(v, params, origin) for k, v in obj.items()}
    return copy.deepcopy(obj)


def _scale_shell(shell_val: Any, scale: float) -> Any:
    if isinstance(shell_val, dict):
        out = copy.deepcopy(shell_val)
        if _is_finite_num(out.get("thickness")):
            out["thickness"] = float(out["thickness"]) * scale
        return out
    if _is_finite_num(shell_val):
        return float(shell_val) * scale
    return copy.deepcopy(shell_val)


def _xform_vec3(v: Any, scale: float, offset: tuple[float, float, float]) -> Any:
    if not isinstance(v, list) or len(v) < 3:
        return copy.deepcopy(v)
    return [
        round(float(v[i]) * scale + offset[i], 4) if _is_finite_num(v[i]) else copy.deepcopy(v[i])
        for i in range(3)
    ] + [copy.deepcopy(x) for x in v[3:]]


def _xform_pair(p: Any, scale: float, du: float = 0.0, dv: float = 0.0) -> Any:
    if not isinstance(p, list) or len(p) < 2:
        return copy.deepcopy(p)
    return [
        round(float(p[0]) * scale + du, 4) if _is_finite_num(p[0]) else copy.deepcopy(p[0]),
        round(float(p[1]) * scale + dv, 4) if _is_finite_num(p[1]) else copy.deepcopy(p[1]),
    ] + [copy.deepcopy(x) for x in p[2:]]


def _transform_op(
    op: dict[str, Any],
    *,
    scale: float,
    offset: tuple[float, float, float],
    transform_children: bool = True,
) -> dict[str, Any]:
    """Transform a CSG op (including organic SDF & compound ops) by uniform `scale` and `offset`."""
    out = copy.deepcopy(op)
    otype = str(out.get("type", "")).strip().lower()
    has_xform = abs(scale - 1.0) > 1e-9 or abs(offset[0]) + abs(offset[1]) + abs(offset[2]) > 1e-9

    if has_xform:
        if otype in ("box", "chamfer_box", "wedge"):
            if isinstance(out.get("min"), list) and len(out["min"]) >= 3:
                out["min"] = _xform_vec3(out["min"], scale, offset)
            if isinstance(out.get("max"), list) and len(out["max"]) >= 3:
                out["max"] = _xform_vec3(out["max"], scale, offset)
            for ck in ("chamfer_xy", "chamfer_z", "chamfer_z_bottom"):
                if _is_finite_num(out.get(ck)):
                    out[ck] = round(float(out[ck]) * scale, 4)
        elif otype == "cylinder":
            c = out.get("center", [0.0, 0.0, 0.0])
            out["center"] = _xform_vec3(c, scale, offset)
            if _is_finite_num(out.get("radius")):
                out["radius"] = round(float(out["radius"]) * scale, 4)
            if _is_finite_num(out.get("height")):
                out["height"] = round(float(out["height"]) * scale, 4)
        elif otype in ("tube", "capsule"):
            if isinstance(out.get("p0"), list) and len(out["p0"]) >= 3:
                out["p0"] = _xform_vec3(out["p0"], scale, offset)
            if isinstance(out.get("p1"), list) and len(out["p1"]) >= 3:
                out["p1"] = _xform_vec3(out["p1"], scale, offset)
            if _is_finite_num(out.get("radius")):
                out["radius"] = round(float(out["radius"]) * scale, 4)
        elif otype in ("sphere", "ellipsoid"):
            c = out.get("center", [0.0, 0.0, 0.0])
            out["center"] = _xform_vec3(c, scale, offset)
            rad = out.get("radius")
            if isinstance(rad, list) and len(rad) >= 3:
                out["radius"] = [
                    round(float(r) * scale, 4) if _is_finite_num(r) else copy.deepcopy(r)
                    for r in rad[:3]
                ]
            elif _is_finite_num(rad):
                out["radius"] = round(float(rad) * scale, 4)
        elif otype == "polygon_extrude":
            ax = str(out.get("axis", "x")).lower()
            if ax == "x":
                du, dv, dt = offset[1], offset[2], offset[0]
            elif ax == "y":
                du, dv, dt = offset[0], offset[2], offset[1]
            else:
                du, dv, dt = offset[0], offset[1], offset[2]
            if isinstance(out.get("points_2d"), list):
                out["points_2d"] = [
                    _xform_pair(p, scale, du, dv)
                    for p in out["points_2d"]
                ]
            if _is_finite_num(out.get("t0")):
                out["t0"] = round(float(out["t0"]) * scale + dt, 4)
            if _is_finite_num(out.get("t1")):
                out["t1"] = round(float(out["t1"]) * scale + dt, 4)
        elif otype == "revolve":
            c = out.get("center", [0.0, 0.0, 0.0])
            out["center"] = _xform_vec3(c, scale, offset)
            if isinstance(out.get("profile"), list):
                out["profile"] = [
                    _xform_pair(p, scale, 0.0, 0.0)
                    for p in out["profile"]
                ]
            if _is_finite_num(out.get("thickness")):
                out["thickness"] = round(float(out["thickness"]) * scale, 4)
        elif otype == "spline_tube":
            if isinstance(out.get("points"), list):
                out["points"] = [_xform_vec3(p, scale, offset) for p in out["points"]]
            rad = out.get("radius")
            if isinstance(rad, list):
                out["radius"] = [
                    round(float(r) * scale, 4) if _is_finite_num(r) else copy.deepcopy(r)
                    for r in rad
                ]
            elif _is_finite_num(rad):
                out["radius"] = round(float(rad) * scale, 4)
            if isinstance(out.get("radii"), list):
                out["radii"] = [
                    round(float(r) * scale, 4) if _is_finite_num(r) else copy.deepcopy(r)
                    for r in out["radii"]
                ]
        elif otype == "smooth_blend":
            if _is_finite_num(out.get("k")):
                out["k"] = round(float(out["k"]) * scale, 4)
            if _is_finite_num(out.get("groove_depth")):
                out["groove_depth"] = round(float(out["groove_depth"]) * scale, 4)
        elif otype == "voxel_list":
            if isinstance(out.get("voxels"), list):
                out["voxels"] = [_xform_vec3(p, scale, offset) for p in out["voxels"]]

        if "shell" in out and out["shell"] is not None:
            out["shell"] = _scale_shell(out["shell"], scale)
        if isinstance(out.get("bone_pivot"), list) and len(out["bone_pivot"]) >= 3:
            out["bone_pivot"] = _xform_vec3(out["bone_pivot"], scale, offset)

    if transform_children and otype == "smooth_blend" and isinstance(out.get("children"), list):
        out["children"] = [
            _transform_op(ch, scale=scale, offset=offset, transform_children=True)
            if isinstance(ch, dict)
            else copy.deepcopy(ch)
            for ch in out["children"]
        ]
    return out


def _lookup_bone_pivot(bones: dict[str, Any] | None, bone_name: str) -> list[float] | None:
    """Resolve `bones[bone_name]['pivot']`, mirroring `_l <-> _r` when declared via `mirror_x: true`."""
    if not isinstance(bones, dict) or not bone_name:
        return None
    direct = bones.get(bone_name)
    if isinstance(direct, dict) and isinstance(direct.get("pivot"), list) and len(direct["pivot"]) >= 3:
        return [float(direct["pivot"][0]), float(direct["pivot"][1]), float(direct["pivot"][2])]
    if bone_name.endswith("_l") or bone_name.endswith("_r"):
        opp = _swap_lateral(bone_name)
        opp_def = bones.get(opp)
        if (
            isinstance(opp_def, dict)
            and opp_def.get("mirror_x") is True
            and isinstance(opp_def.get("pivot"), list)
            and len(opp_def["pivot"]) >= 3
        ):
            pv = opp_def["pivot"]
            return [-float(pv[0]), float(pv[1]), float(pv[2])]
    else:
        for suf in ("_l", "_r"):
            if bone_name.endswith(suf):
                break
    return None


def _clip_key(clip: dict[str, Any]) -> str:
    cid = clip.get("id")
    if isinstance(cid, str) and cid.strip():
        return cid.strip()
    nm = clip.get("name")
    if isinstance(nm, str) and nm.strip():
        return nm.strip()
    return ""


def _merge_review_keep(base_keep: Any, child_keep: Any) -> list[Any]:
    """Merge `review.keep` entries cleanly by semantic feature name/key while preserving order."""
    out: list[Any] = []
    idx_by_key: dict[str, int] = {}

    def _entry_key(item: Any) -> str:
        if isinstance(item, str):
            return f"str:{item}"
        if isinstance(item, dict):
            if item.get("name"):
                return f"name:{item['name']}"
            if item.get("tag"):
                return f"tag:{item['tag']}"
            if item.get("id"):
                return f"id:{item['id']}"
            if item.get("part") or item.get("bone"):
                return f"pb:{item.get('part', '')}:{item.get('bone', '')}"
        return ""

    for src in (base_keep, child_keep):
        if isinstance(src, dict):
            # Support dict-form keep maps as well by storing keyed items
            for k, v in src.items():
                item = dict(v) if isinstance(v, dict) else {"min_px": v}
                item.setdefault("name", k)
                ek = _entry_key(item)
                if ek in idx_by_key:
                    out[idx_by_key[ek]] = copy.deepcopy(item)
                else:
                    idx_by_key[ek] = len(out)
                    out.append(copy.deepcopy(item))
        elif isinstance(src, list):
            for entry in src:
                ek = _entry_key(entry)
                if ek and ek in idx_by_key:
                    if isinstance(out[idx_by_key[ek]], dict) and isinstance(entry, dict):
                        merged = copy.deepcopy(out[idx_by_key[ek]])
                        merged.update(copy.deepcopy(entry))
                        out[idx_by_key[ek]] = merged
                    else:
                        out[idx_by_key[ek]] = copy.deepcopy(entry)
                else:
                    if ek:
                        idx_by_key[ek] = len(out)
                    out.append(copy.deepcopy(entry))
    return out


def _merge_review(base_rev: Any, child_rev: Any) -> dict[str, Any]:
    out = copy.deepcopy(base_rev) if isinstance(base_rev, dict) else {}
    if not isinstance(child_rev, dict):
        return out
    for k, v in child_rev.items():
        if k == "keep":
            out["keep"] = _merge_review_keep(out.get("keep"), v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def _deep_merge_spec(
    base: dict[str, Any],
    base_origins: dict[str, str],
    child: dict[str, Any],
    child_origin: str | None,
) -> tuple[dict[str, Any], dict[str, str]]:
    """Deep-merge `child` onto `base` per `vscsg/2` inheritance contract, tracking `origin_map`."""
    merged = copy.deepcopy(base)
    origins = dict(base_origins)

    def _set_or_clear(key: str, origin: str | None) -> None:
        if origin:
            origins[key] = origin
        else:
            origins.pop(key, None)

    for k, v in child.items():
        if k in _META_KEYS:
            continue
        if k == "review":
            merged["review"] = _merge_review(merged.get("review"), v)
            continue
        if k == "bones":
            if not isinstance(v, dict):
                merged["bones"] = copy.deepcopy(v)
                continue
            b_out = dict(merged.get("bones") or {}) if isinstance(merged.get("bones"), dict) else {}
            for bn, bdef in v.items():
                if isinstance(bdef, dict) and isinstance(b_out.get(bn), dict) and not bdef.get("replace"):
                    entry = copy.deepcopy(b_out[bn])
                    entry.update({fk: copy.deepcopy(fv) for fk, fv in bdef.items() if fk != "replace"})
                    b_out[bn] = entry
                else:
                    entry = {fk: copy.deepcopy(fv) for fk, fv in bdef.items() if fk != "replace"} if isinstance(bdef, dict) else copy.deepcopy(bdef)
                    b_out[bn] = entry
                _set_or_clear(f"bones.{bn}", child_origin)
            merged["bones"] = b_out
            continue
        if k == "ik":
            if not isinstance(v, list):
                merged["ik"] = copy.deepcopy(v)
                continue
            ik_out = list(merged.get("ik") or []) if isinstance(merged.get("ik"), list) else []
            ik_idx = {str(e.get("id", "")): i for i, e in enumerate(ik_out) if isinstance(e, dict) and e.get("id")}
            for item in v:
                if not isinstance(item, dict):
                    ik_out.append(copy.deepcopy(item))
                    continue
                iid = str(item.get("id", "")).strip()
                if iid and iid in ik_idx:
                    ik_out[ik_idx[iid]] = copy.deepcopy(item)
                else:
                    if iid:
                        ik_idx[iid] = len(ik_out)
                    ik_out.append(copy.deepcopy(item))
                if iid:
                    _set_or_clear(f"ik.{iid}", child_origin)
            merged["ik"] = ik_out
            continue
        if k == "parts":
            if not isinstance(v, list):
                merged["parts"] = copy.deepcopy(v)
                continue
            p_out = list(merged.get("parts") or []) if isinstance(merged.get("parts"), list) else []
            p_idx = {str(e.get("id", "")): i for i, e in enumerate(p_out) if isinstance(e, dict) and e.get("id")}
            for p_child in v:
                if not isinstance(p_child, dict):
                    p_out.append(copy.deepcopy(p_child))
                    continue
                pid = str(p_child.get("id", "")).strip()
                replace_ops = bool(p_child.get("replace_ops", False))
                child_ops = copy.deepcopy(p_child.get("ops")) if isinstance(p_child.get("ops"), list) else None
                if pid and pid in p_idx:
                    target = copy.deepcopy(p_out[p_idx[pid]])
                    old_ops = list(target.get("ops") or [])
                    for pk, pv in p_child.items():
                        if pk in ("ops", "replace_ops"):
                            continue
                        target[pk] = copy.deepcopy(pv)
                    if any(pk not in ("id", "ops", "replace_ops") for pk in p_child):
                        _set_or_clear(f"parts.{pid}", child_origin)
                    if child_ops is not None:
                        if replace_ops:
                            for oi in range(len(old_ops)):
                                origins.pop(f"parts.{pid}.ops[{oi}]", None)
                            target["ops"] = child_ops
                            for oi in range(len(child_ops)):
                                _set_or_clear(f"parts.{pid}.ops[{oi}]", child_origin)
                        else:
                            base_len = len(old_ops)
                            target["ops"] = old_ops + child_ops
                            for oi in range(len(child_ops)):
                                _set_or_clear(f"parts.{pid}.ops[{base_len + oi}]", child_origin)
                    p_out[p_idx[pid]] = target
                else:
                    clean_p = {pk: copy.deepcopy(pv) for pk, pv in p_child.items() if pk != "replace_ops"}
                    if pid:
                        p_idx[pid] = len(p_out)
                        _set_or_clear(f"parts.{pid}", child_origin)
                        for oi in range(len(clean_p.get("ops") or [])):
                            _set_or_clear(f"parts.{pid}.ops[{oi}]", child_origin)
                    p_out.append(clean_p)
            merged["parts"] = p_out
            continue
        if k == "sockets":
            if not isinstance(v, list):
                merged["sockets"] = copy.deepcopy(v)
                continue
            s_out = list(merged.get("sockets") or []) if isinstance(merged.get("sockets"), list) else []
            s_idx = {str(e.get("id", "")): i for i, e in enumerate(s_out) if isinstance(e, dict) and e.get("id")}
            for item in v:
                if not isinstance(item, dict):
                    s_out.append(copy.deepcopy(item))
                    continue
                sid = str(item.get("id", "")).strip()
                if sid and sid in s_idx:
                    s_out[s_idx[sid]] = copy.deepcopy(item)
                else:
                    if sid:
                        s_idx[sid] = len(s_out)
                    s_out.append(copy.deepcopy(item))
                if sid:
                    _set_or_clear(f"sockets.{sid}", child_origin)
            merged["sockets"] = s_out
            continue
        if k == "clips":
            if not isinstance(v, list):
                merged["clips"] = copy.deepcopy(v)
                continue
            c_out = list(merged.get("clips") or []) if isinstance(merged.get("clips"), list) else []
            c_idx = {_clip_key(e): i for i, e in enumerate(c_out) if isinstance(e, dict) and _clip_key(e)}
            for item in v:
                if not isinstance(item, dict):
                    c_out.append(copy.deepcopy(item))
                    continue
                ck = _clip_key(item)
                if ck and ck in c_idx:
                    c_out[c_idx[ck]] = copy.deepcopy(item)
                else:
                    if ck:
                        c_idx[ck] = len(c_out)
                    c_out.append(copy.deepcopy(item))
                if ck:
                    _set_or_clear(f"clips.{ck}", child_origin)
            merged["clips"] = c_out
            continue

        merged[k] = copy.deepcopy(v)

    return merged, origins


def _filter_ops_by_tags(ops: list[Any], rm_tags: set[str]) -> tuple[list[Any], list[int]]:
    """Recursively remove ops matching `rm_tags`; returns `(kept_ops, kept_top_indices)`."""
    kept: list[Any] = []
    kept_indices: list[int] = []
    for idx, op in enumerate(ops):
        if not isinstance(op, dict):
            kept.append(op)
            kept_indices.append(idx)
            continue
        tag = str(op.get("tag", "") or "").strip()
        if tag and tag in rm_tags:
            continue
        if str(op.get("type", "")).strip().lower() == "smooth_blend" and isinstance(op.get("children"), list):
            new_ch, _ = _filter_ops_by_tags(op["children"], rm_tags)
            if not new_ch:
                continue
            op_c = dict(op)
            op_c["children"] = new_ch
            kept.append(op_c)
            kept_indices.append(idx)
        else:
            kept.append(op)
            kept_indices.append(idx)
    return kept, kept_indices


def _apply_remove(
    spec: dict[str, Any],
    origins: dict[str, str],
    remove_cfg: Any,
    origin_ctx: str,
) -> None:
    """Apply `remove` (list of op tags OR structured dict of ops/parts/bones/ik/sockets/clips)."""
    if isinstance(remove_cfg, list):
        rm_ops = {str(t).strip() for t in remove_cfg if isinstance(t, str) and t.strip()}
        rm_parts: set[str] = set()
        rm_bones: set[str] = set()
        rm_ik: set[str] = set()
        rm_sockets: set[str] = set()
        rm_clips: set[str] = set()
    elif isinstance(remove_cfg, dict):
        def _to_set(key: str) -> set[str]:
            val = remove_cfg.get(key)
            if val is None:
                return set()
            if not isinstance(val, list) or not all(isinstance(x, str) for x in val):
                raise ValueError(f"remove.{key} must be an array of strings in {origin_ctx}.")
            return {x.strip() for x in val if x.strip()}

        rm_ops = _to_set("ops")
        rm_parts = _to_set("parts")
        rm_bones = _to_set("bones")
        rm_ik = _to_set("ik")
        rm_sockets = _to_set("sockets")
        rm_clips = _to_set("clips")
    else:
        raise ValueError(
            f"'remove' must be a list of op tag strings or a structured object in {origin_ctx}."
        )

    if (rm_parts or rm_ops) and isinstance(spec.get("parts"), list):
        new_parts: list[dict[str, Any]] = []
        for p in spec["parts"]:
            if not isinstance(p, dict):
                continue
            pid = str(p.get("id", "")).strip()
            if pid in rm_parts:
                origins.pop(f"parts.{pid}", None)
                for k in [ek for ek in origins if ek.startswith(f"parts.{pid}.ops[")]:
                    origins.pop(k, None)
                continue
            if rm_ops and isinstance(p.get("ops"), list):
                old_ops = p["ops"]
                kept_ops, kept_idxs = _filter_ops_by_tags(old_ops, rm_ops)
                old_orig = {
                    oi: origins.pop(f"parts.{pid}.ops[{oi}]")
                    for oi in range(len(old_ops))
                    if f"parts.{pid}.ops[{oi}]" in origins
                }
                for new_i, old_i in enumerate(kept_idxs):
                    if old_i in old_orig:
                        origins[f"parts.{pid}.ops[{new_i}]"] = old_orig[old_i]
                p = dict(p)
                p["ops"] = kept_ops
            new_parts.append(p)
        spec["parts"] = new_parts

    if rm_bones and isinstance(spec.get("bones"), dict):
        for bn in rm_bones:
            spec["bones"].pop(bn, None)
            origins.pop(f"bones.{bn}", None)

    if rm_ik and isinstance(spec.get("ik"), list):
        new_ik: list[Any] = []
        for item in spec["ik"]:
            iid = str(item.get("id", "")).strip() if isinstance(item, dict) else ""
            if iid and iid in rm_ik:
                origins.pop(f"ik.{iid}", None)
                continue
            new_ik.append(item)
        spec["ik"] = new_ik

    if rm_sockets and isinstance(spec.get("sockets"), list):
        new_sock: list[Any] = []
        for item in spec["sockets"]:
            sid = str(item.get("id", "")).strip() if isinstance(item, dict) else ""
            if sid and sid in rm_sockets:
                origins.pop(f"sockets.{sid}", None)
                continue
            new_sock.append(item)
        spec["sockets"] = new_sock

    if rm_clips and isinstance(spec.get("clips"), list):
        new_clips: list[Any] = []
        for item in spec["clips"]:
            ck = _clip_key(item) if isinstance(item, dict) else ""
            if ck and ck in rm_clips:
                origins.pop(f"clips.{ck}", None)
                continue
            new_clips.append(item)
        spec["clips"] = new_clips


def _apply_use_kits(
    spec: dict[str, Any],
    origins: dict[str, str],
    use_list: Any,
    *,
    base_dir: Path | None,
    allowed_root: Path | None,
    origin_ctx: str,
) -> None:
    """Resolve and mount modular `use` kits onto `spec`, tracking `origin_map`."""
    if not isinstance(use_list, list):
        raise ValueError(f"'use' must be an array of kit mount objects in {origin_ctx}.")

    parts = spec.get("parts")
    if not isinstance(parts, list) or not parts:
        raise ValueError(f"Cannot mount kits via 'use' when 'parts' is empty in {origin_ctx}.")
    part_by_id = {str(p.get("id", "")): p for p in parts if isinstance(p, dict) and p.get("id")}
    default_part_id = next(
        (str(p["id"]) for p in parts if isinstance(p, dict) and p.get("id") and p.get("parent_id") in (None, "")),
        str(parts[0].get("id", "")),
    )

    bones = spec.get("bones") if isinstance(spec.get("bones"), dict) else {}
    sockets = spec.setdefault("sockets", [])
    if not isinstance(sockets, list):
        raise ValueError(f"'sockets' must be an array in {origin_ctx}.")
    existing_sock_ids = {str(s.get("id", "")).strip() for s in sockets if isinstance(s, dict) and s.get("id")}

    for ui, entry in enumerate(use_list):
        if not isinstance(entry, dict):
            raise ValueError(f"use[{ui}] must be an object in {origin_ctx}.")
        kit_ref = str(entry.get("kit", "") or "").strip()
        if not kit_ref:
            raise ValueError(f"use[{ui}].kit must be a non-empty string in {origin_ctx}.")
        as_name = str(entry.get("as", "") or "").strip()
        origin = f"kit:{kit_ref} (as {as_name})" if as_name else f"kit:{kit_ref}"

        if kit_ref in BUILTIN_KITS:
            kit_def = copy.deepcopy(BUILTIN_KITS[kit_ref])
        else:
            kit_path = _resolve_safe_json_path(
                kit_ref,
                base_dir=base_dir,
                allowed_root=allowed_root,
                origin_ctx=origin,
                suffixes=(".kit.json", ".json"),
            )
            kit_def = _load_json_object(kit_path, origin)

        defaults = kit_def.get("defaults") or {}
        if not isinstance(defaults, dict):
            raise ValueError(f"Kit defaults must be an object in {origin}.")
        with_raw = entry.get("with")
        if with_raw is None:
            with_params: dict[str, Any] = {}
        elif isinstance(with_raw, dict):
            with_params = with_raw
        else:
            raise ValueError(f"use[{ui}].with must be an object in {origin}.")
        params = copy.deepcopy(defaults)
        params.update(copy.deepcopy(with_params))

        scale_raw = entry.get("scale", 1.0)
        if not _is_finite_num(scale_raw) or float(scale_raw) <= 0.0:
            raise ValueError(f"use[{ui}].scale must be a positive finite number in {origin}.")
        scale = float(scale_raw)

        off_raw = entry.get("offset", [0.0, 0.0, 0.0])
        if not isinstance(off_raw, (list, tuple)) or len(off_raw) != 3 or not all(_is_finite_num(c) for c in off_raw):
            raise ValueError(f"use[{ui}].offset must be [dx, dy, dz] finite numbers in {origin}.")
        offset = (float(off_raw[0]), float(off_raw[1]), float(off_raw[2]))

        at_part = str(entry.get("at_part") or kit_def.get("at_part") or default_part_id).strip()
        if at_part not in part_by_id:
            raise ValueError(
                f"use[{ui}].at_part '{at_part}' not found in parts {sorted(part_by_id.keys())} ({origin})."
            )
        target_part = part_by_id[at_part]
        target_ops = target_part.setdefault("ops", [])

        at_bone_raw = entry.get("at_bone")
        at_bone = str(at_bone_raw).strip() if isinstance(at_bone_raw, str) and at_bone_raw.strip() else ""
        bone_pivot = _lookup_bone_pivot(bones, at_bone) if at_bone else None

        mirror_x_override = entry.get("mirror_x")
        if mirror_x_override is not None and not isinstance(mirror_x_override, bool):
            raise ValueError(f"use[{ui}].mirror_x must be a boolean in {origin}.")

        raw_ops = kit_def.get("ops") or []
        if not isinstance(raw_ops, list):
            raise ValueError(f"Kit 'ops' must be an array in {origin}.")

        sub_ops = _substitute_params(raw_ops, params, origin)
        for op in sub_ops:
            if not isinstance(op, dict):
                raise ValueError(f"Kit op must be an object in {origin}.")
            xf_op = _transform_op(op, scale=scale, offset=offset, transform_children=True)
            if as_name and not xf_op.get("tag"):
                xf_op["tag"] = as_name
            if at_bone:
                xf_op["bone"] = at_bone
                if bone_pivot is not None:
                    xf_op["bone_pivot"] = list(bone_pivot)
            if mirror_x_override is not None:
                xf_op["mirror_x"] = bool(mirror_x_override)
            idx_new = len(target_ops)
            target_ops.append(xf_op)
            origins[f"parts.{at_part}.ops[{idx_new}]"] = origin

        raw_sockets = kit_def.get("sockets") or []
        if raw_sockets:
            if not isinstance(raw_sockets, list):
                raise ValueError(f"Kit 'sockets' must be an array in {origin}.")
            sub_sockets = _substitute_params(raw_sockets, params, origin)
            for s in sub_sockets:
                if not isinstance(s, dict):
                    raise ValueError(f"Kit socket must be an object in {origin}.")
                sc = copy.deepcopy(s)
                sid_base = str(sc.get("id", f"{as_name or kit_ref}_sock")).strip()
                sid = sid_base
                if sid in existing_sock_ids:
                    pref = f"{as_name}_{sid_base}" if as_name else sid_base
                    sid = pref
                    n_c = 2
                    while sid in existing_sock_ids:
                        sid = f"{pref}_{n_c}"
                        n_c += 1
                sc["id"] = sid
                existing_sock_ids.add(sid)
                sc["parent_id"] = at_part

                l_off = sc.get("local_offset_px", [0.0, 0.0])
                if (
                    not isinstance(l_off, (list, tuple))
                    or len(l_off) < 2
                    or not _is_finite_num(l_off[0])
                    or not _is_finite_num(l_off[1])
                ):
                    raise ValueError(
                        f"Socket '{sid}' local_offset_px must be [x, y] finite numbers in {origin}."
                    )
                sc["local_offset_px"] = [
                    round(float(l_off[0]) * scale + offset[0], 4),
                    round(float(l_off[1]) * scale + offset[1], 4),
                ]
                lz_raw = sc.get("local_z_px", 0.0)
                if not _is_finite_num(lz_raw):
                    raise ValueError(
                        f"Socket '{sid}' local_z_px must be a finite number in {origin}."
                    )
                sc["local_z_px"] = round(float(lz_raw) * scale + offset[2], 4)
                if at_bone:
                    sc["bone"] = at_bone
                    if bone_pivot is not None:
                        sc["bone_pivot"] = list(bone_pivot)
                sockets.append(sc)
                origins[f"sockets.{sid}"] = origin

        kit_rev = kit_def.get("review")
        if isinstance(kit_rev, dict) and kit_rev.get("keep"):
            sub_rev = _substitute_params(kit_rev, params, origin)
            spec["review"] = _merge_review(spec.get("review"), sub_rev)


def _substitute_spec_params(spec: dict[str, Any], params: dict[str, Any], origin: str) -> dict[str, Any]:
    """Substitute `"$param"`/`"${param}"` across `spec`, skipping `"defaults"`, `"with"`, and `"use"` sub-blocks."""
    out: dict[str, Any] = {}
    for k, v in spec.items():
        if k in ("defaults", "with", "use"):
            out[k] = copy.deepcopy(v)
        else:
            out[k] = _substitute_params(v, params, origin)
    return out


def _resolve_recursive(
    spec: dict[str, Any],
    *,
    base_dir: Path | None,
    allowed_root: Path | None,
    max_depth: int,
    depth: int,
    active_stack: list[str],
    self_label: str | None,
    inherited_with: dict[str, Any] | None = None,
) -> tuple[dict[str, Any], dict[str, str]]:
    if depth > max_depth:
        raise ValueError(
            f"Spec 'extends' depth ({depth}) exceeds max_depth ({max_depth}). Chain: {' -> '.join(active_stack)}"
        )

    raw_defaults = spec.get("defaults")
    if raw_defaults is not None and not isinstance(raw_defaults, dict):
        raise ValueError(f"'defaults' must be an object in {self_label or spec.get('asset_id') or 'spec'}.")
    base_defaults: dict[str, Any] = copy.deepcopy(raw_defaults) if isinstance(raw_defaults, dict) else {}

    raw_with = spec.get("with")
    if raw_with is not None and not isinstance(raw_with, dict):
        raise ValueError(f"'with' must be an object in {self_label or spec.get('asset_id') or 'spec'}.")
    local_with: dict[str, Any] = copy.deepcopy(raw_with) if isinstance(raw_with, dict) else {}

    inc_with: dict[str, Any] = copy.deepcopy(inherited_with) if isinstance(inherited_with, dict) else {}
    own_params: dict[str, Any] = {**base_defaults, **inc_with}
    work_spec = spec
    if own_params:
        work_spec = _substitute_spec_params(
            spec,
            own_params,
            self_label or str(spec.get("asset_id") or "spec"),
        )

    ext_ref = work_spec.get("extends")
    if ext_ref is not None:
        if not isinstance(ext_ref, str) or not ext_ref.strip():
            raise ValueError("'extends' must be a non-empty built-in template name or relative .json path.")
        ext_key = ext_ref.strip()
        pass_with: dict[str, Any] = {**local_with, **inc_with}
        if ext_key in BUILTIN_TEMPLATES:
            token = f"template:{ext_key}"
            if token in active_stack:
                raise ValueError(f"Cyclic 'extends' detected: {' -> '.join(active_stack + [token])}")
            base_raw = copy.deepcopy(BUILTIN_TEMPLATES[ext_key])
            base_resolved, base_origins = _resolve_recursive(
                base_raw,
                base_dir=base_dir,
                allowed_root=allowed_root,
                max_depth=max_depth,
                depth=depth + 1,
                active_stack=active_stack + [token],
                self_label=f"extends:{ext_key}",
                inherited_with=pass_with or None,
            )
            # Mark items originating directly from this template
            base_origins = _seed_missing_origins(base_resolved, base_origins, f"extends:{ext_key}")
        else:
            ext_path = _resolve_safe_json_path(
                ext_key,
                base_dir=base_dir,
                allowed_root=allowed_root,
                origin_ctx=self_label or "spec",
                suffixes=(".json",),
            )
            token = f"file:{ext_path}"
            if token in active_stack:
                raise ValueError(f"Cyclic 'extends' detected: {' -> '.join(active_stack + [token])}")
            base_raw = _load_json_object(ext_path, self_label or "spec")
            base_resolved, base_origins = _resolve_recursive(
                base_raw,
                base_dir=ext_path.parent,
                allowed_root=allowed_root,
                max_depth=max_depth,
                depth=depth + 1,
                active_stack=active_stack + [token],
                self_label=f"extends:{ext_key}",
                inherited_with=pass_with or None,
            )
            base_origins = _seed_missing_origins(base_resolved, base_origins, f"extends:{ext_key}")

        merged, origins = _deep_merge_spec(base_resolved, base_origins, work_spec, self_label)
    else:
        merged = {k: copy.deepcopy(v) for k, v in work_spec.items() if k not in _META_KEYS}
        origins = _seed_missing_origins(merged, {}, self_label) if self_label else {}

    origin_ctx = self_label or str(merged.get("asset_id") or "spec")
    if "remove" in work_spec and work_spec["remove"] is not None:
        _apply_remove(merged, origins, work_spec["remove"], origin_ctx)
    if "use" in work_spec and work_spec["use"] is not None:
        _apply_use_kits(
            merged,
            origins,
            work_spec["use"],
            base_dir=base_dir,
            allowed_root=allowed_root,
            origin_ctx=origin_ctx,
        )

    for mk in _META_KEYS:
        merged.pop(mk, None)
    return merged, origins


def _seed_missing_origins(
    spec: dict[str, Any],
    origins: dict[str, str],
    default_origin: str | None,
) -> dict[str, str]:
    if not default_origin:
        return origins
    out = dict(origins)
    for bn in (spec.get("bones") or {}):
        out.setdefault(f"bones.{bn}", default_origin)
    for item in (spec.get("ik") or []):
        if isinstance(item, dict) and item.get("id"):
            out.setdefault(f"ik.{item['id']}", default_origin)
    for p in (spec.get("parts") or []):
        if isinstance(p, dict) and p.get("id"):
            pid = str(p["id"])
            out.setdefault(f"parts.{pid}", default_origin)
            for oi in range(len(p.get("ops") or [])):
                out.setdefault(f"parts.{pid}.ops[{oi}]", default_origin)
    for s in (spec.get("sockets") or []):
        if isinstance(s, dict) and s.get("id"):
            out.setdefault(f"sockets.{s['id']}", default_origin)
    for c in (spec.get("clips") or []):
        if isinstance(c, dict):
            ck = _clip_key(c)
            if ck:
                out.setdefault(f"clips.{ck}", default_origin)
    return out


def resolve_spec_inheritance(
    spec: dict[str, Any],
    *,
    base_dir: str | Path | None = None,
    max_depth: int = 8,
) -> tuple[dict[str, Any], dict[str, str]]:
    """Resolve `extends`, `remove`, `use`, `defaults`, and `with` into a pure `vscsg/2` spec + `origin_map`.

    Fast-path: returns `(spec, {})` immediately with zero copy/overhead when none of
    `_META_KEYS` are present.
    """
    if not isinstance(spec, dict) or not any(k in spec for k in _META_KEYS):
        return spec, {}
    bdir = Path(base_dir).expanduser().resolve() if base_dir is not None else None
    return _resolve_recursive(
        spec,
        base_dir=bdir,
        allowed_root=bdir,
        max_depth=int(max_depth),
        depth=0,
        active_stack=[],
        self_label=None,
        inherited_with=None,
    )


# ---------------------------------------------------------------------------
# Built-in Standard Template: infantry_humanoid
# Fits strictly inside role="infantry" (<=28 vox every axis, <=8000 skin,
# grounded z=0, 0 floating components, >=2x2 limbs, 27 total frames <= 64).
# Coordinate convention: +Z up, +Y forward, +X left, -X right.
# ---------------------------------------------------------------------------

BUILTIN_TEMPLATES: dict[str, dict[str, Any]] = {
    "infantry_humanoid": {
        "schema": "vscsg/2",
        "asset_id": "infantry_humanoid",
        "role": "infantry",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "snap_voxel_bob": False,
        "bones": {
            "hips": {"parent": None, "pivot": [0.0, 0.0, 7.0]},
            "spine": {"parent": "hips", "pivot": [0.0, 0.0, 7.5]},
            "chest": {"parent": "spine", "pivot": [0.0, 0.0, 10.5]},
            "neck": {"parent": "chest", "pivot": [0.0, 0.0, 13.5]},
            "head": {"parent": "neck", "pivot": [0.0, 0.0, 14.5]},
            "thigh_l": {"parent": "hips", "pivot": [1.8, 0.0, 7.0], "mirror_x": True},
            "shin_l": {"parent": "thigh_l", "pivot": [1.8, 0.0, 3.8], "mirror_x": True},
            "foot_l": {"parent": "shin_l", "pivot": [1.8, 0.0, 1.0], "mirror_x": True},
            "upper_arm_l": {"parent": "chest", "pivot": [3.6, 0.0, 12.6], "mirror_x": True},
            "forearm_l": {"parent": "upper_arm_l", "pivot": [3.8, 0.0, 9.8], "mirror_x": True},
            "hand_l": {"parent": "forearm_l", "pivot": [3.8, 0.2, 7.4], "mirror_x": True},
        },
        "ik": [
            {
                "id": "ik_leg_l",
                "start": "thigh_l",
                "joint": "shin_l",
                "end": "foot_l",
                "pole": [1.8, 8.0, 4.0],
                "target": [1.8, 0.0, 1.0],
                "mirror_x": True,
            },
            {
                "id": "ik_arm_l",
                "start": "upper_arm_l",
                "joint": "forearm_l",
                "end": "hand_l",
                "pole": [4.4, -5.5, 9.0],
                "target": [3.8, 0.2, 7.4],
                "mirror_x": True,
            },
        ],
        "parts": [
            {
                "id": "body",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "ops": [
                    {
                        "type": "box",
                        "tag": "legs",
                        "min": [0.8, -1.2, 0.0],
                        "max": [2.9, 2.0, 1.8],
                        "mirror_x": True,
                        "bone": "foot_l",
                        "bone_pivot": [1.8, 0.0, 1.0],
                        "color": "#1f2630",
                        "material_id": 5,
                    },
                    {
                        "type": "box",
                        "tag": "legs",
                        "min": [0.85, -1.1, 1.2],
                        "max": [2.8, 1.1, 4.4],
                        "mirror_x": True,
                        "bone": "shin_l",
                        "bone_pivot": [1.8, 0.0, 3.8],
                        "color": "#343f4d",
                        "material_id": 5,
                    },
                    {
                        "type": "box",
                        "tag": "legs",
                        "min": [0.8, -1.2, 3.6],
                        "max": [2.9, 1.2, 7.6],
                        "mirror_x": True,
                        "bone": "thigh_l",
                        "bone_pivot": [1.8, 0.0, 7.0],
                        "color": "#28323e",
                        "material_id": 5,
                    },
                    {
                        "type": "smooth_blend",
                        "tag": "torso",
                        "k": 1.2,
                        "bone": "hips",
                        "bone_pivot": [0.0, 0.0, 7.0],
                        "children": [
                            {
                                "type": "chamfer_box",
                                "min": [-3.0, -2.0, 6.4],
                                "max": [3.0, 2.0, 8.8],
                                "chamfer_xy": 0.7,
                                "color": "#2a3440",
                                "material_id": 5,
                            },
                            {
                                "type": "box",
                                "min": [-2.2, -1.6, 6.0],
                                "max": [2.2, 1.6, 7.2],
                                "color": "#1f2630",
                                "material_id": 5,
                            },
                        ],
                    },
                    {
                        "type": "smooth_blend",
                        "tag": "torso",
                        "k": 1.3,
                        "bone": "chest",
                        "bone_pivot": [0.0, 0.0, 10.5],
                        "children": [
                            {
                                "type": "chamfer_box",
                                "min": [-3.5, -2.2, 8.1],
                                "max": [3.5, 2.2, 13.7],
                                "chamfer_xy": 0.9,
                                "color": "#5f6e7e",
                                "material_id": 0,
                            },
                            {
                                "type": "chamfer_box",
                                "min": [-2.5, 1.4, 9.2],
                                "max": [2.5, 2.5, 13.0],
                                "chamfer_xy": 0.6,
                                "color": "#94a5b6",
                                "material_id": 2,
                            },
                        ],
                    },
                    {
                        "type": "box",
                        "tag": "torso",
                        "min": [-2.0, 1.9, 10.2],
                        "max": [2.0, 2.7, 12.1],
                        "bone": "chest",
                        "bone_pivot": [0.0, 0.0, 10.5],
                        "color": "#3dadea",
                        "team": 0.95,
                        "material_id": 1,
                    },
                    {
                        "type": "box",
                        "tag": "arms",
                        "min": [2.8, -1.1, 9.2],
                        "max": [4.8, 1.1, 13.4],
                        "mirror_x": True,
                        "bone": "upper_arm_l",
                        "bone_pivot": [3.6, 0.0, 12.6],
                        "color": "#445160",
                        "material_id": 0,
                    },
                    {
                        "type": "box",
                        "tag": "arms",
                        "min": [2.9, -0.9, 6.8],
                        "max": [4.7, 1.3, 10.2],
                        "mirror_x": True,
                        "bone": "forearm_l",
                        "bone_pivot": [3.8, 0.0, 9.8],
                        "color": "#7b8a99",
                        "material_id": 0,
                    },
                    {
                        "type": "box",
                        "tag": "arms",
                        "min": [3.0, -0.7, 6.0],
                        "max": [4.6, 1.4, 7.8],
                        "mirror_x": True,
                        "bone": "hand_l",
                        "bone_pivot": [3.8, 0.2, 7.4],
                        "color": "#262f39",
                        "material_id": 5,
                    },
                    {
                        "type": "box",
                        "tag": "neck",
                        "min": [-1.2, -1.1, 13.0],
                        "max": [1.2, 1.1, 15.0],
                        "bone": "neck",
                        "bone_pivot": [0.0, 0.0, 13.5],
                        "color": "#262f39",
                        "material_id": 5,
                    },
                    {
                        "type": "chamfer_box",
                        "tag": "head",
                        "min": [-2.3, -2.1, 14.3],
                        "max": [2.3, 2.3, 18.8],
                        "chamfer_xy": 0.9,
                        "bone": "head",
                        "bone_pivot": [0.0, 0.0, 14.5],
                        "color": "#c4d0dc",
                        "material_id": 2,
                    },
                    {
                        "type": "box",
                        "tag": "head",
                        "min": [-1.6, 1.6, 15.7],
                        "max": [1.6, 2.6, 17.2],
                        "bone": "head",
                        "bone_pivot": [0.0, 0.0, 14.5],
                        "color": "#45e6ff",
                        "emissive": 0.96,
                        "material_id": 15,
                    },
                ],
            }
        ],
        "sockets": [],
        "clips": [
            {
                "id": "idle",
                "part_id": "body",
                "fps": 3.0,
                "loop": True,
                "shadow_stride": 2,
                "snap_voxel_bob": True,
                "frames": 4,
                "hip_bob_z": "0.4 * sin(p)",
                "bones": {
                    "chest": {"rot": ["2.0 * sin(p)", 0.0, 0.0]},
                    "head": {"rot": ["-1.5 * sin(p)", 0.0, 0.0]},
                },
            },
            {
                "id": "walk",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 6,
                "channels": {
                    "stride": "2.1 * sin(p)",
                    "lift_l": "max(0.0, 1.1 * cos(p))",
                    "lift_r": "max(0.0, -1.1 * cos(p))",
                },
                "hip_bob_z": "-0.35 * abs(sin(p))",
                "bones": {
                    "spine": {"rot": [3.0, 0.0, "4.0 * sin(p)"]},
                    "chest": {"rot": [2.0, 0.0, "-4.0 * sin(p)"]},
                },
                "ik": {
                    "ik_leg_l": {"target": [1.8, "stride", "1.0 + lift_l"]},
                    "ik_leg_r": {"target": [-1.8, "-stride", "1.0 + lift_r"]},
                    "ik_arm_l": {"target": [3.8, "-0.65 * stride", 7.6]},
                    "ik_arm_r": {"target": [-3.8, "0.45 * stride", 7.6]},
                },
                "events": {"1": ["footstep_l"], "4": ["footstep_r"]},
            },
            {
                "id": "run",
                "part_id": "body",
                "fps": 13.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 6,
                "channels": {
                    "stride": "2.8 * sin(p)",
                    "lift_l": "max(0.0, 1.7 * cos(p))",
                    "lift_r": "max(0.0, -1.7 * cos(p))",
                },
                "hip_bob_z": "-0.6 * abs(sin(p))",
                "bones": {
                    "spine": {"rot": [10.0, 0.0, "7.0 * sin(p)"]},
                    "chest": {"rot": [6.0, 0.0, "-7.0 * sin(p)"]},
                    "head": {"rot": [-10.0, 0.0, 0.0]},
                },
                "ik": {
                    "ik_leg_l": {"target": [1.8, "stride", "1.0 + lift_l"]},
                    "ik_leg_r": {"target": [-1.8, "-stride", "1.0 + lift_r"]},
                    "ik_arm_l": {"target": [3.8, "-0.85 * stride", 8.2]},
                    "ik_arm_r": {"target": [-3.8, "0.65 * stride", 8.2]},
                },
                "events": {"1": ["footstep_l"], "4": ["footstep_r"]},
            },
            {
                "id": "fire",
                "part_id": "body",
                "fps": 10.0,
                "loop": False,
                "shadow_stride": 1,
                "keys": [
                    {
                        "pose": {
                            "hip_bob_z": 0.0,
                            "bones": {"chest": {"rot": [4.0, 0.0, -6.0]}},
                            "ik": {"ik_arm_r": {"target": [-3.6, 1.8, 8.6]}},
                        },
                        "tween": 0,
                        "duration_ms": 90.0,
                    },
                    {
                        "pose": {
                            "hip_bob_z": -0.2,
                            "bones": {"chest": {"rot": [-4.0, 0.0, -8.0]}},
                            "ik": {"ik_arm_r": {"target": [-3.6, 0.9, 9.0]}},
                        },
                        "tween": 0,
                        "duration_ms": 70.0,
                        "events": ["muzzle_fire"],
                    },
                    {
                        "pose": {
                            "hip_bob_z": 0.0,
                            "bones": {"chest": {"rot": [2.0, 0.0, -4.0]}},
                            "ik": {"ik_arm_r": {"target": [-3.7, 1.4, 8.4]}},
                        },
                        "tween": 0,
                        "duration_ms": 110.0,
                    },
                ],
            },
            {
                "id": "melee",
                "part_id": "body",
                "fps": 12.0,
                "loop": False,
                "shadow_stride": 1,
                "keys": [
                    {
                        "pose": {
                            "bones": {"chest": {"rot": [0.0, 0.0, -18.0]}},
                            "ik": {"ik_arm_r": {"target": [-4.2, -1.6, 10.4]}},
                        },
                        "tween": 1,
                        "ease": "in",
                        "duration_ms": 140.0,
                    },
                    {
                        "pose": {
                            "bones": {"chest": {"rot": [10.0, 0.0, 16.0]}},
                            "ik": {"ik_arm_r": {"target": [-2.8, 3.0, 9.0]}},
                        },
                        "tween": 1,
                        "ease": "out",
                        "duration_ms": 180.0,
                        "events": ["melee_hit"],
                    },
                ],
            },
            {
                "id": "die",
                "part_id": "body",
                "fps": 6.0,
                "loop": False,
                "shadow_stride": 1,
                "keys": [
                    {
                        "pose": {
                            "hip_bob_z": -1.0,
                            "bones": {
                                "hips": {"rot": [-12.0, 0.0, 6.0]},
                                "spine": {"rot": [-12.0, 0.0, 0.0]},
                            },
                        },
                        "tween": 1,
                        "ease": "in",
                        "duration_ms": 220.0,
                    },
                    {
                        "pose": {
                            "hip_bob_z": -2.6,
                            "bones": {
                                "hips": {"rot": [-28.0, 0.0, 14.0]},
                                "spine": {"rot": [-24.0, 0.0, 0.0]},
                                "head": {"rot": [-18.0, 0.0, 0.0]},
                            },
                            "ik": {
                                "ik_arm_l": {"target": [4.2, 0.6, 5.2]},
                                "ik_arm_r": {"target": [-4.2, -0.4, 5.0]},
                            },
                        },
                        "tween": 1,
                        "ease": "out",
                        "duration_ms": 300.0,
                        "events": ["death_fall"],
                    },
                ],
            },
        ],
    },
    "quadruped_walker_rig": {
        "schema": "vscsg/2",
        "asset_id": "quadruped_walker_rig",
        "role": "infantry",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "snap_voxel_bob": False,
        "defaults": {
            "body_color": "#5b6a58",
            "accent_color": "#9aa896",
            "leg_color": "#384136",
            "eye_color": "#ffaa33",
            "team_color": "#3dadea",
            "stride_len": 2.0,
            "lift_h": 1.3,
        },
        "bones": {
            "pelvis": {"parent": None, "pivot": [0.0, -4.0, 6.2]},
            "chest": {"parent": "pelvis", "pivot": [0.0, 3.0, 6.5]},
            "head": {"parent": "chest", "pivot": [0.0, 6.0, 8.2]},
            "tail": {"parent": "pelvis", "pivot": [0.0, -6.4, 6.6]},
            "leg_fl": {"parent": "chest", "pivot": [3.5, 3.6, 6.0]},
            "shin_fl": {"parent": "leg_fl", "pivot": [3.5, 3.6, 3.2]},
            "foot_fl": {"parent": "shin_fl", "pivot": [3.5, 3.6, 0.8]},
            "leg_fr": {"parent": "chest", "pivot": [-3.5, 3.6, 6.0]},
            "shin_fr": {"parent": "leg_fr", "pivot": [-3.5, 3.6, 3.2]},
            "foot_fr": {"parent": "shin_fr", "pivot": [-3.5, 3.6, 0.8]},
            "leg_bl": {"parent": "pelvis", "pivot": [3.5, -4.0, 6.0]},
            "shin_bl": {"parent": "leg_bl", "pivot": [3.5, -4.0, 3.2]},
            "foot_bl": {"parent": "shin_bl", "pivot": [3.5, -4.0, 0.8]},
            "leg_br": {"parent": "pelvis", "pivot": [-3.5, -4.0, 6.0]},
            "shin_br": {"parent": "leg_br", "pivot": [-3.5, -4.0, 3.2]},
            "foot_br": {"parent": "shin_br", "pivot": [-3.5, -4.0, 0.8]},
        },
        "ik": [
            {"id": "ik_leg_fl", "start": "leg_fl", "joint": "shin_fl", "end": "foot_fl", "pole": [3.5, -2.0, 3.6], "target": [3.5, 3.6, 0.8]},
            {"id": "ik_leg_fr", "start": "leg_fr", "joint": "shin_fr", "end": "foot_fr", "pole": [-3.5, -2.0, 3.6], "target": [-3.5, 3.6, 0.8]},
            {"id": "ik_leg_bl", "start": "leg_bl", "joint": "shin_bl", "end": "foot_bl", "pole": [3.5, -9.5, 3.6], "target": [3.5, -4.0, 0.8]},
            {"id": "ik_leg_br", "start": "leg_br", "joint": "shin_br", "end": "foot_br", "pole": [-3.5, -9.5, 3.6], "target": [-3.5, -4.0, 0.8]},
        ],
        "parts": [
            {
                "id": "body",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "ops": [
                    {"type": "chamfer_box", "tag": "torso", "min": [-2.6, -6.2, 5.0], "max": [2.6, -0.4, 8.8], "chamfer_xy": 0.7, "bone": "pelvis", "bone_pivot": [0.0, -4.0, 6.2], "color": "$body_color", "material_id": 0},
                    {"type": "chamfer_box", "tag": "torso", "min": [-2.7, -0.8, 5.2], "max": [2.7, 5.6, 9.4], "chamfer_xy": 0.7, "bone": "chest", "bone_pivot": [0.0, 3.0, 6.5], "color": "$accent_color", "material_id": 2},
                    {"type": "box", "tag": "team_stripe", "min": [-2.0, -2.4, 8.6], "max": [2.0, 2.8, 9.8], "bone": "chest", "bone_pivot": [0.0, 3.0, 6.5], "color": "$team_color", "team": 0.95, "material_id": 1},
                    {"type": "chamfer_box", "tag": "head", "min": [-1.8, 5.4, 6.6], "max": [1.8, 9.4, 9.8], "chamfer_xy": 0.5, "bone": "head", "bone_pivot": [0.0, 6.0, 8.2], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "eyes", "min": [-1.4, 8.6, 7.6], "max": [1.4, 9.6, 8.8], "bone": "head", "bone_pivot": [0.0, 6.0, 8.2], "color": "$eye_color", "emissive": 0.95, "material_id": 15},
                    {"type": "box", "tag": "tail", "min": [-0.9, -9.8, 5.8], "max": [0.9, -6.0, 7.6], "bone": "tail", "bone_pivot": [0.0, -6.4, 6.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fl", "min": [2.5, 2.6, 3.0], "max": [4.5, 4.6, 7.0], "bone": "leg_fl", "bone_pivot": [3.5, 3.6, 6.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "leg_fl", "min": [2.6, 2.7, 1.0], "max": [4.4, 4.5, 3.6], "bone": "shin_fl", "bone_pivot": [3.5, 3.6, 3.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fl", "min": [2.5, 2.5, 0.0], "max": [4.5, 4.9, 1.6], "bone": "foot_fl", "bone_pivot": [3.5, 3.6, 0.8], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fr", "min": [-4.5, 2.6, 3.0], "max": [-2.5, 4.6, 7.0], "bone": "leg_fr", "bone_pivot": [-3.5, 3.6, 6.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "leg_fr", "min": [-4.4, 2.7, 1.0], "max": [-2.6, 4.5, 3.6], "bone": "shin_fr", "bone_pivot": [-3.5, 3.6, 3.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fr", "min": [-4.5, 2.5, 0.0], "max": [-2.5, 4.9, 1.6], "bone": "foot_fr", "bone_pivot": [-3.5, 3.6, 0.8], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_bl", "min": [2.5, -5.0, 3.0], "max": [4.5, -3.0, 7.0], "bone": "leg_bl", "bone_pivot": [3.5, -4.0, 6.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "leg_bl", "min": [2.6, -4.9, 1.0], "max": [4.4, -3.1, 3.6], "bone": "shin_bl", "bone_pivot": [3.5, -4.0, 3.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_bl", "min": [2.5, -5.1, 0.0], "max": [4.5, -2.7, 1.6], "bone": "foot_bl", "bone_pivot": [3.5, -4.0, 0.8], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_br", "min": [-4.5, -5.0, 3.0], "max": [-2.5, -3.0, 7.0], "bone": "leg_br", "bone_pivot": [-3.5, -4.0, 6.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "leg_br", "min": [-4.4, -4.9, 1.0], "max": [-2.6, -3.1, 3.6], "bone": "shin_br", "bone_pivot": [-3.5, -4.0, 3.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_br", "min": [-4.5, -5.1, 0.0], "max": [-2.5, -2.7, 1.6], "bone": "foot_br", "bone_pivot": [-3.5, -4.0, 0.8], "color": "$leg_color", "material_id": 5},
                ],
            }
        ],
        "sockets": [],
        "clips": [
            {
                "id": "idle",
                "part_id": "body",
                "fps": 3.0,
                "loop": True,
                "shadow_stride": 2,
                "snap_voxel_bob": True,
                "frames": 4,
                "hip_bob_z": "0.35 * sin(p)",
                "bones": {
                    "chest": {"rot": ["1.5 * sin(p)", 0.0, 0.0]},
                    "head": {"rot": ["-2.0 * sin(p)", 0.0, 0.0]},
                    "tail": {"rot": [0.0, 0.0, "10.0 * sin(p)"]},
                },
            },
            {
                "id": "walk",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 6,
                "channels": {
                    "s_a": "${stride_len} * sin(p)",
                    "l_a": "max(0.0, ${lift_h} * cos(p))",
                    "s_b": "-${stride_len} * sin(p)",
                    "l_b": "max(0.0, -${lift_h} * cos(p))",
                },
                "hip_bob_z": "-0.3 * abs(sin(p))",
                "bones": {
                    "chest": {"rot": ["1.5 * cos(p)", 0.0, "2.0 * sin(p)"]},
                    "head": {"rot": ["-1.5 * cos(p)", 0.0, "-1.5 * sin(p)"]},
                    "tail": {"rot": [0.0, 0.0, "14.0 * sin(p)"]},
                },
                "ik": {
                    "ik_leg_fl": {"target": [3.5, "3.6 + s_a", "0.8 + l_a"]},
                    "ik_leg_br": {"target": [-3.5, "-4.0 + s_a", "0.8 + l_a"]},
                    "ik_leg_fr": {"target": [-3.5, "3.6 + s_b", "0.8 + l_b"]},
                    "ik_leg_bl": {"target": [3.5, "-4.0 + s_b", "0.8 + l_b"]},
                },
                "events": {"1": ["footstep_diag_a"], "4": ["footstep_diag_b"]},
            },
        ],
    },
    "hexapod_crawler_rig": {
        "schema": "vscsg/2",
        "asset_id": "hexapod_crawler_rig",
        "role": "infantry",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "snap_voxel_bob": False,
        "defaults": {
            "shell_color": "#4d5d42",
            "accent_color": "#8ea06e",
            "leg_color": "#2b3228",
            "eye_color": "#ff5533",
            "team_color": "#3dadea",
            "stride_len": 1.6,
            "lift_h": 1.3,
        },
        "bones": {
            "thorax": {"parent": None, "pivot": [0.0, 0.0, 4.6]},
            "abdomen": {"parent": "thorax", "pivot": [0.0, -3.4, 4.8]},
            "head": {"parent": "thorax", "pivot": [0.0, 3.6, 4.8]},
            "leg_fl": {"parent": "thorax", "pivot": [3.2, 2.8, 4.6]},
            "shin_fl": {"parent": "leg_fl", "pivot": [5.8, 3.8, 4.2]},
            "foot_fl": {"parent": "shin_fl", "pivot": [6.8, 4.2, 0.8]},
            "leg_ml": {"parent": "thorax", "pivot": [3.4, 0.0, 4.6]},
            "shin_ml": {"parent": "leg_ml", "pivot": [6.0, 0.0, 4.2]},
            "foot_ml": {"parent": "shin_ml", "pivot": [7.0, 0.0, 0.8]},
            "leg_bl": {"parent": "thorax", "pivot": [3.2, -2.8, 4.6]},
            "shin_bl": {"parent": "leg_bl", "pivot": [5.8, -3.8, 4.2]},
            "foot_bl": {"parent": "shin_bl", "pivot": [6.8, -4.2, 0.8]},
            "leg_fr": {"parent": "thorax", "pivot": [-3.2, 2.8, 4.6]},
            "shin_fr": {"parent": "leg_fr", "pivot": [-5.8, 3.8, 4.2]},
            "foot_fr": {"parent": "shin_fr", "pivot": [-6.8, 4.2, 0.8]},
            "leg_mr": {"parent": "thorax", "pivot": [-3.4, 0.0, 4.6]},
            "shin_mr": {"parent": "leg_mr", "pivot": [-6.0, 0.0, 4.2]},
            "foot_mr": {"parent": "shin_mr", "pivot": [-7.0, 0.0, 0.8]},
            "leg_br": {"parent": "thorax", "pivot": [-3.2, -2.8, 4.6]},
            "shin_br": {"parent": "leg_br", "pivot": [-5.8, -3.8, 4.2]},
            "foot_br": {"parent": "shin_br", "pivot": [-6.8, -4.2, 0.8]},
        },
        "ik": [
            {"id": "ik_leg_fl", "start": "leg_fl", "joint": "shin_fl", "end": "foot_fl", "pole": [7.5, 4.8, 8.0], "target": [6.8, 4.2, 0.8]},
            {"id": "ik_leg_ml", "start": "leg_ml", "joint": "shin_ml", "end": "foot_ml", "pole": [7.8, 0.0, 8.0], "target": [7.0, 0.0, 0.8]},
            {"id": "ik_leg_bl", "start": "leg_bl", "joint": "shin_bl", "end": "foot_bl", "pole": [7.5, -4.8, 8.0], "target": [6.8, -4.2, 0.8]},
            {"id": "ik_leg_fr", "start": "leg_fr", "joint": "shin_fr", "end": "foot_fr", "pole": [-7.5, 4.8, 8.0], "target": [-6.8, 4.2, 0.8]},
            {"id": "ik_leg_mr", "start": "leg_mr", "joint": "shin_mr", "end": "foot_mr", "pole": [-7.8, 0.0, 8.0], "target": [-7.0, 0.0, 0.8]},
            {"id": "ik_leg_br", "start": "leg_br", "joint": "shin_br", "end": "foot_br", "pole": [-7.5, -4.8, 8.0], "target": [-6.8, -4.2, 0.8]},
        ],
        "parts": [
            {
                "id": "body",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "ops": [
                    {"type": "chamfer_box", "tag": "thorax", "min": [-2.8, -3.2, 3.4], "max": [2.8, 3.4, 6.8], "chamfer_xy": 0.8, "bone": "thorax", "bone_pivot": [0.0, 0.0, 4.6], "color": "$shell_color", "material_id": 0},
                    {"type": "chamfer_box", "tag": "abdomen", "min": [-3.0, -8.2, 3.2], "max": [3.0, -3.0, 7.2], "chamfer_xy": 0.9, "bone": "abdomen", "bone_pivot": [0.0, -3.4, 4.8], "color": "$accent_color", "material_id": 2},
                    {"type": "box", "tag": "team_stripe", "min": [-1.8, -6.2, 6.6], "max": [1.8, -4.2, 7.6], "bone": "abdomen", "bone_pivot": [0.0, -3.4, 4.8], "color": "$team_color", "team": 0.95, "material_id": 1},
                    {"type": "chamfer_box", "tag": "head", "min": [-2.0, 3.0, 3.6], "max": [2.0, 6.2, 6.4], "chamfer_xy": 0.6, "bone": "head", "bone_pivot": [0.0, 3.6, 4.8], "color": "$shell_color", "material_id": 0},
                    {"type": "box", "tag": "eyes", "min": [-1.6, 5.4, 4.4], "max": [1.6, 6.4, 5.6], "bone": "head", "bone_pivot": [0.0, 3.6, 4.8], "color": "$eye_color", "emissive": 0.95, "material_id": 15},
                    {"type": "box", "tag": "leg_fl", "min": [2.8, 2.0, 3.6], "max": [6.4, 4.0, 5.6], "bone": "leg_fl", "bone_pivot": [3.2, 2.8, 4.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fl", "min": [5.6, 2.8, 0.0], "max": [7.6, 4.8, 4.6], "bone": "shin_fl", "bone_pivot": [5.8, 3.8, 4.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_ml", "min": [2.8, -1.0, 3.6], "max": [6.6, 1.0, 5.6], "bone": "leg_ml", "bone_pivot": [3.4, 0.0, 4.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_ml", "min": [5.8, -1.0, 0.0], "max": [7.8, 1.0, 4.6], "bone": "shin_ml", "bone_pivot": [6.0, 0.0, 4.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_bl", "min": [2.8, -4.0, 3.6], "max": [6.4, -2.0, 5.6], "bone": "leg_bl", "bone_pivot": [3.2, -2.8, 4.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_bl", "min": [5.6, -4.8, 0.0], "max": [7.6, -2.8, 4.6], "bone": "shin_bl", "bone_pivot": [5.8, -3.8, 4.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fr", "min": [-6.4, 2.0, 3.6], "max": [-2.8, 4.0, 5.6], "bone": "leg_fr", "bone_pivot": [-3.2, 2.8, 4.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_fr", "min": [-7.6, 2.8, 0.0], "max": [-5.6, 4.8, 4.6], "bone": "shin_fr", "bone_pivot": [-5.8, 3.8, 4.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_mr", "min": [-6.6, -1.0, 3.6], "max": [-2.8, 1.0, 5.6], "bone": "leg_mr", "bone_pivot": [-3.4, 0.0, 4.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_mr", "min": [-7.8, -1.0, 0.0], "max": [-5.8, 1.0, 4.6], "bone": "shin_mr", "bone_pivot": [-6.0, 0.0, 4.2], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_br", "min": [-6.4, -4.0, 3.6], "max": [-2.8, -2.0, 5.6], "bone": "leg_br", "bone_pivot": [-3.2, -2.8, 4.6], "color": "$leg_color", "material_id": 5},
                    {"type": "box", "tag": "leg_br", "min": [-7.6, -4.8, 0.0], "max": [-5.6, -2.8, 4.6], "bone": "shin_br", "bone_pivot": [-5.8, -3.8, 4.2], "color": "$leg_color", "material_id": 5},
                ],
            }
        ],
        "sockets": [],
        "clips": [
            {
                "id": "idle",
                "part_id": "body",
                "fps": 3.0,
                "loop": True,
                "shadow_stride": 2,
                "snap_voxel_bob": True,
                "frames": 4,
                "hip_bob_z": "0.25 * sin(p)",
                "bones": {
                    "abdomen": {"rot": ["2.5 * sin(p)", 0.0, 0.0]},
                    "head": {"rot": ["-2.0 * sin(p)", 0.0, 0.0]},
                },
            },
            {
                "id": "walk",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 6,
                "channels": {
                    "s_a": "${stride_len} * sin(p)",
                    "l_a": "max(0.0, ${lift_h} * cos(p))",
                    "s_b": "-${stride_len} * sin(p)",
                    "l_b": "max(0.0, -${lift_h} * cos(p))",
                },
                "hip_bob_z": "-0.25 * abs(sin(p))",
                "bones": {
                    "abdomen": {"rot": ["1.5 * cos(p)", 0.0, "3.0 * sin(p)"]},
                },
                "ik": {
                    "ik_leg_fl": {"target": [6.8, "4.2 + s_a", "0.8 + l_a"]},
                    "ik_leg_mr": {"target": [-7.0, "s_a", "0.8 + l_a"]},
                    "ik_leg_bl": {"target": [6.8, "-4.2 + s_a", "0.8 + l_a"]},
                    "ik_leg_fr": {"target": [-6.8, "4.2 + s_b", "0.8 + l_b"]},
                    "ik_leg_ml": {"target": [7.0, "s_b", "0.8 + l_b"]},
                    "ik_leg_br": {"target": [-6.8, "-4.2 + s_b", "0.8 + l_b"]},
                },
                "events": {"1": ["tripod_a"], "4": ["tripod_b"]},
            },
        ],
    },
    "winged_flyer_rig": {
        "schema": "vscsg/2",
        "asset_id": "winged_flyer_rig",
        "role": "infantry",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "snap_voxel_bob": False,
        "defaults": {
            "body_color": "#4f6272",
            "wing_color": "#7f9bb0",
            "accent_color": "#d4dce3",
            "eye_color": "#45e6ff",
            "team_color": "#3dadea",
            "flap_deg": 24.0,
        },
        "bones": {
            "body": {"parent": None, "pivot": [0.0, 0.0, 5.0]},
            "tail": {"parent": "body", "pivot": [0.0, -4.4, 5.4]},
            "wing_l": {"parent": "body", "pivot": [2.2, 0.4, 5.8]},
            "wing_outer_l": {"parent": "wing_l", "pivot": [6.6, 0.0, 5.8]},
            "wing_r": {"parent": "body", "pivot": [-2.2, 0.4, 5.8]},
            "wing_outer_r": {"parent": "wing_r", "pivot": [-6.6, 0.0, 5.8]},
        },
        "parts": [
            {
                "id": "body",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "ops": [
                    {"type": "chamfer_box", "tag": "fuselage", "min": [-2.2, -4.8, 3.8], "max": [2.2, 5.4, 7.2], "chamfer_xy": 0.7, "bone": "body", "bone_pivot": [0.0, 0.0, 5.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "skid", "min": [0.8, -1.6, 0.0], "max": [2.6, 2.0, 4.0], "bone": "body", "bone_pivot": [0.0, 0.0, 5.0], "color": "$body_color", "material_id": 5},
                    {"type": "box", "tag": "skid", "min": [-2.6, -1.6, 0.0], "max": [-0.8, 2.0, 4.0], "bone": "body", "bone_pivot": [0.0, 0.0, 5.0], "color": "$body_color", "material_id": 5},
                    {"type": "box", "tag": "team_stripe", "min": [-1.4, -1.2, 6.6], "max": [1.4, 2.8, 7.8], "bone": "body", "bone_pivot": [0.0, 0.0, 5.0], "color": "$team_color", "team": 0.95, "material_id": 1},
                    {"type": "box", "tag": "eyes", "min": [-1.4, 4.6, 5.0], "max": [1.4, 5.8, 6.2], "bone": "body", "bone_pivot": [0.0, 0.0, 5.0], "color": "$eye_color", "emissive": 0.95, "material_id": 15},
                    {"type": "chamfer_box", "tag": "tail", "min": [-1.8, -8.6, 4.6], "max": [1.8, -4.4, 6.4], "chamfer_xy": 0.5, "bone": "tail", "bone_pivot": [0.0, -4.4, 5.4], "color": "$accent_color", "material_id": 2},
                    {"type": "box", "tag": "wing_inner_l", "min": [2.2, -2.0, 4.8], "max": [6.8, 2.6, 6.8], "bone": "wing_l", "bone_pivot": [2.2, 0.4, 5.8], "color": "$wing_color", "material_id": 0},
                    {"type": "box", "tag": "wing_outer_l", "min": [6.6, -2.6, 5.0], "max": [11.2, 1.8, 6.8], "bone": "wing_outer_l", "bone_pivot": [6.6, 0.0, 5.8], "color": "$accent_color", "material_id": 2},
                    {"type": "box", "tag": "wing_inner_r", "min": [-6.8, -2.0, 4.8], "max": [-2.2, 2.6, 6.8], "bone": "wing_r", "bone_pivot": [-2.2, 0.4, 5.8], "color": "$wing_color", "material_id": 0},
                    {"type": "box", "tag": "wing_outer_r", "min": [-11.2, -2.6, 5.0], "max": [-6.6, 1.8, 6.8], "bone": "wing_outer_r", "bone_pivot": [-6.6, 0.0, 5.8], "color": "$accent_color", "material_id": 2},
                ],
            }
        ],
        "sockets": [],
        "clips": [
            {
                "id": "fly",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 6,
                "hip_bob_z": "0.8 * cos(p)",
                "bones": {
                    "body": {"rot": ["3.0 * sin(p)", 0.0, 0.0]},
                    "tail": {"rot": ["-4.0 * sin(p)", 0.0, 0.0]},
                    "wing_l": {"rot": [0.0, "-${flap_deg} * sin(p)", 0.0]},
                    "wing_outer_l": {"rot": [0.0, "-0.6 * ${flap_deg} * sin(p - 0.7)", 0.0]},
                    "wing_r": {"rot": [0.0, "${flap_deg} * sin(p)", 0.0]},
                    "wing_outer_r": {"rot": [0.0, "0.6 * ${flap_deg} * sin(p - 0.7)", 0.0]},
                },
                "events": {"2": ["wing_downstroke"]},
            },
            {
                "id": "glide",
                "part_id": "body",
                "fps": 4.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 4,
                "hip_bob_z": "0.35 * sin(p)",
                "bones": {
                    "body": {"rot": [2.0, "4.0 * sin(p)", 0.0]},
                    "wing_l": {"rot": [0.0, -8.0, 0.0]},
                    "wing_outer_l": {"rot": [0.0, -5.0, 0.0]},
                    "wing_r": {"rot": [0.0, 8.0, 0.0]},
                    "wing_outer_r": {"rot": [0.0, 5.0, 0.0]},
                },
            },
        ],
    },
    "axial_serpent_rig": {
        "schema": "vscsg/2",
        "asset_id": "axial_serpent_rig",
        "role": "infantry",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "snap_voxel_bob": False,
        "defaults": {
            "body_color": "#3f6e4c",
            "belly_color": "#98b878",
            "head_color": "#2c4f36",
            "eye_color": "#ffee33",
            "team_color": "#3dadea",
            "slither_deg": 14.0,
        },
        "bones": {
            "head": {"parent": None, "pivot": [0.0, 7.0, 2.0]},
            "seg_1": {"parent": "head", "pivot": [0.0, 4.4, 2.0]},
            "seg_2": {"parent": "seg_1", "pivot": [0.0, 1.4, 2.0]},
            "seg_3": {"parent": "seg_2", "pivot": [0.0, -1.6, 2.0]},
            "seg_4": {"parent": "seg_3", "pivot": [0.0, -4.6, 2.0]},
            "seg_5": {"parent": "seg_4", "pivot": [0.0, -7.6, 2.0]},
        },
        "parts": [
            {
                "id": "body",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "ops": [
                    {"type": "chamfer_box", "tag": "head", "min": [-2.2, 4.6, 0.0], "max": [2.2, 9.2, 3.6], "chamfer_xy": 0.7, "bone": "head", "bone_pivot": [0.0, 7.0, 2.0], "color": "$head_color", "material_id": 0},
                    {"type": "box", "tag": "eyes", "min": [-1.6, 8.2, 1.6], "max": [1.6, 9.4, 2.8], "bone": "head", "bone_pivot": [0.0, 7.0, 2.0], "color": "$eye_color", "emissive": 0.95, "material_id": 15},
                    {"type": "box", "tag": "seg_1", "min": [-2.0, 1.8, 0.0], "max": [2.0, 5.2, 3.2], "bone": "seg_1", "bone_pivot": [0.0, 4.4, 2.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "team_stripe", "min": [-1.2, 2.4, 2.6], "max": [1.2, 4.4, 3.8], "bone": "seg_1", "bone_pivot": [0.0, 4.4, 2.0], "color": "$team_color", "team": 0.95, "material_id": 1},
                    {"type": "box", "tag": "seg_2", "min": [-2.0, -1.2, 0.0], "max": [2.0, 2.4, 3.2], "bone": "seg_2", "bone_pivot": [0.0, 1.4, 2.0], "color": "$belly_color", "material_id": 2},
                    {"type": "box", "tag": "seg_3", "min": [-1.8, -4.2, 0.0], "max": [1.8, -0.6, 3.0], "bone": "seg_3", "bone_pivot": [0.0, -1.6, 2.0], "color": "$body_color", "material_id": 0},
                    {"type": "box", "tag": "seg_4", "min": [-1.5, -7.2, 0.0], "max": [1.5, -3.6, 2.6], "bone": "seg_4", "bone_pivot": [0.0, -4.6, 2.0], "color": "$belly_color", "material_id": 2},
                    {"type": "box", "tag": "seg_5", "min": [-1.1, -10.2, 0.0], "max": [1.1, -6.6, 2.2], "bone": "seg_5", "bone_pivot": [0.0, -7.6, 2.0], "color": "$head_color", "material_id": 5},
                ],
            }
        ],
        "sockets": [],
        "clips": [
            {
                "id": "slither",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "shadow_stride": 2,
                "frames": 6,
                "bones": {
                    "head": {"rot": [0.0, 0.0, "0.6 * ${slither_deg} * sin(p)"]},
                    "seg_1": {"rot": [0.0, 0.0, "${slither_deg} * sin(p - 0.8)"]},
                    "seg_2": {"rot": [0.0, 0.0, "${slither_deg} * sin(p - 1.6)"]},
                    "seg_3": {"rot": [0.0, 0.0, "${slither_deg} * sin(p - 2.4)"]},
                    "seg_4": {"rot": [0.0, 0.0, "${slither_deg} * sin(p - 3.2)"]},
                    "seg_5": {"rot": [0.0, 0.0, "${slither_deg} * sin(p - 4.0)"]},
                },
            },
        ],
    },
    "mechanical_turret_rig": {
        "schema": "vscsg/2",
        "asset_id": "mechanical_turret_rig",
        "role": "building",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "defaults": {
            "hull_color": "#4d5560",
            "turret_color": "#6b7684",
            "barrel_color": "#2a3038",
            "accent_color": "#d99b26",
            "team_color": "#3dadea",
            "radar_speed": 90.0,
        },
        "parts": [
            {
                "id": "hull",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "ops": [
                    {"type": "chamfer_box", "tag": "base", "min": [-7.0, -7.0, 0.0], "max": [7.0, 7.0, 5.0], "chamfer_xy": 2.0, "color": "$hull_color", "material_id": 0},
                    {"type": "box", "tag": "collar", "min": [-4.5, -4.5, 4.6], "max": [4.5, 4.5, 6.2], "color": "$barrel_color", "material_id": 5},
                    {"type": "box", "tag": "team_stripe", "min": [-5.2, 5.6, 2.0], "max": [5.2, 7.2, 3.8], "color": "$team_color", "team": 0.95, "material_id": 1},
                ],
            },
            {
                "id": "turret",
                "parent_id": "hull",
                "attach_xyz": [0.0, 0.0, 6.0],
                "attach_mode": "roof_locked",
                "motion": {"kind": "scan_pause", "amplitude_deg": 35.0, "period_s": 4.0, "pause_s": 1.0},
                "ops": [
                    {"type": "chamfer_box", "tag": "turret_body", "min": [-4.4, -4.6, 0.0], "max": [4.4, 4.2, 4.4], "chamfer_xy": 1.2, "color": "$turret_color", "material_id": 0},
                    {"type": "box", "tag": "visor", "min": [-2.2, 3.4, 1.8], "max": [2.2, 4.6, 3.2], "color": "$accent_color", "emissive": 0.92, "material_id": 15},
                ],
            },
            {
                "id": "barrel",
                "parent_id": "turret",
                "attach_xyz": [0.0, 4.0, 2.2],
                "ops": [
                    {"type": "box", "tag": "cannon", "min": [-1.2, 0.0, -1.1], "max": [1.2, 9.0, 1.1], "color": "$barrel_color", "material_id": 12},
                    {"type": "box", "tag": "muzzle_brake", "min": [-1.6, 8.2, -1.4], "max": [1.6, 10.2, 1.4], "color": "$accent_color", "material_id": 2},
                ],
            },
            {
                "id": "radar",
                "parent_id": "turret",
                "attach_xyz": [0.0, -2.0, 4.4],
                "motion": {"kind": "spin", "speed_deg_s": "$radar_speed"},
                "ops": [
                    {"type": "box", "tag": "mast", "min": [-0.9, -0.9, 0.0], "max": [0.9, 0.9, 2.6], "color": "$barrel_color", "material_id": 5},
                    {"type": "box", "tag": "dish", "min": [-3.0, -0.8, 2.0], "max": [3.0, 0.8, 4.0], "color": "$accent_color", "material_id": 2},
                ],
            },
        ],
        "sockets": [
            {
                "id": "muzzle_0",
                "parent_id": "barrel",
                "kind": "muzzle",
                "local_offset_px": [0.0, 10.2],
                "local_z_px": 0.0,
                "yaw_deg": 0.0,
                "fire_group": "main",
            }
        ],
        "clips": [],
    },
}


# ---------------------------------------------------------------------------
# 6 Modular Infantry Kits (local mount origin = [0, 0, 0], +Y forward, +Z up)
# ---------------------------------------------------------------------------

BUILTIN_KITS: dict[str, dict[str, Any]] = {
    "sculpted_head": {
        "defaults": {
            "skin_color": "#d8a98a",
            "visor_color": "#45e6ff",
            "hair_color": "#2f241d",
        },
        "ops": [
            {
                "type": "smooth_blend",
                "tag": "head",
                "blend_mode": "groove",
                "k": 1.1,
                "groove_depth": 0.45,
                "children": [
                    {
                        "type": "ellipsoid",
                        "center": [0.0, -0.1, 2.2],
                        "radius": [2.1, 2.2, 2.3],
                        "color": "$skin_color",
                        "material_id": 6,
                    },
                    {
                        "type": "chamfer_box",
                        "min": [-1.5, 0.1, 0.1],
                        "max": [1.5, 2.1, 2.1],
                        "chamfer_xy": 0.6,
                        "color": "$skin_color",
                        "material_id": 6,
                    },
                    {
                        "type": "box",
                        "min": [-1.8, 1.3, 2.2],
                        "max": [1.8, 2.5, 3.0],
                        "color": "$skin_color",
                        "material_id": 6,
                    },
                ],
            },
            {
                "type": "chamfer_box",
                "tag": "head",
                "min": [-2.0, -2.2, 2.8],
                "max": [2.0, 1.6, 4.5],
                "chamfer_xy": 0.7,
                "color": "$hair_color",
                "material_id": 7,
            },
            {
                "type": "box",
                "tag": "visor",
                "min": [-1.4, 1.7, 1.6],
                "max": [1.4, 2.5, 2.5],
                "color": "$visor_color",
                "emissive": 0.94,
                "material_id": 15,
            },
        ],
        "review": {
            "keep": [{"name": "visor", "tag": "visor", "min_px": 2}],
        },
    },
    "combat_helmet": {
        "defaults": {
            "color": "#5f6e7e",
            "trim_color": "#c9d4df",
            "visor_color": "#45e6ff",
        },
        "ops": [
            {
                "type": "revolve",
                "tag": "helmet",
                "axis": "z",
                "center": [0.0, -0.1, 1.8],
                "angle_range": [0.0, 360.0],
                "profile": [
                    [2.7, 0.0],
                    [2.8, 1.2],
                    [2.3, 2.4],
                    [1.2, 3.1],
                    [0.0, 3.3],
                ],
                "shell": {"thickness": 1.1},
                "color": "$color",
                "material_id": 0,
            },
            {
                "type": "chamfer_box",
                "tag": "helmet",
                "min": [-2.2, 0.4, 2.5],
                "max": [2.2, 3.0, 3.5],
                "chamfer_xy": 0.7,
                "color": "$trim_color",
                "material_id": 2,
            },
            {
                "type": "box",
                "tag": "helmet",
                "min": [-1.6, 0.8, 0.0],
                "max": [1.6, 2.6, 1.4],
                "color": "$color",
                "material_id": 0,
            },
            {
                "type": "box",
                "tag": "visor",
                "min": [-1.5, 1.9, 1.3],
                "max": [1.5, 2.8, 2.4],
                "color": "$visor_color",
                "emissive": 0.95,
                "material_id": 15,
            },
        ],
        "review": {
            "keep": [
                {"name": "helmet", "tag": "helmet", "min_px": 4},
                {"name": "visor", "tag": "visor", "min_px": 2},
            ],
        },
    },
    "assault_rifle": {
        "defaults": {
            "color": "#2d3640",
            "accent_color": "#94a5b6",
            "barrel_len": 4.2,
        },
        "ops": [
            {
                "type": "box",
                "tag": "rifle",
                "min": [-0.9, -2.4, -0.4],
                "max": [0.9, 0.0, 1.1],
                "color": "$color",
                "material_id": 12,
            },
            {
                "type": "chamfer_box",
                "tag": "rifle",
                "min": [-1.0, -0.4, -0.3],
                "max": [1.0, 3.4, 1.6],
                "chamfer_xy": 0.3,
                "color": "$accent_color",
                "material_id": 0,
            },
            {
                "type": "box",
                "tag": "rifle",
                "min": [-1.0, 2.8, 0.0],
                "max": [1.0, "$barrel_len", 1.5],
                "color": "$color",
                "material_id": 12,
            },
            {
                "type": "box",
                "tag": "rifle",
                "min": [-0.7, 0.6, -2.0],
                "max": [0.7, 2.1, 0.0],
                "color": "$color",
                "material_id": 12,
            },
        ],
        "sockets": [
            {
                "id": "muzzle_0",
                "kind": "muzzle",
                "local_offset_px": [0.0, "$barrel_len"],
                "local_z_px": 0.75,
                "yaw_deg": 0.0,
                "fire_group": "rifle",
            }
        ],
        "review": {
            "keep": [{"name": "rifle", "tag": "rifle", "min_px": 3}],
        },
    },
    "shoulder_pauldron": {
        "defaults": {
            "color": "#5f6e7e",
            "team_color": "#3dadea",
            "team": 0.95,
        },
        "ops": [
            {
                "type": "revolve",
                "tag": "pauldron",
                "axis": "z",
                "center": [0.0, 0.0, -0.6],
                "angle_range": [-80.0, 80.0],
                "profile": [
                    [2.1, 0.0],
                    [2.3, 1.1],
                    [1.8, 2.1],
                    [0.9, 2.5],
                ],
                "shell": {"thickness": 1.0},
                "color": "$color",
                "material_id": 0,
            },
            {
                "type": "box",
                "tag": "pauldron",
                "min": [-1.2, -1.2, 0.2],
                "max": [1.2, 1.2, 1.6],
                "color": "$team_color",
                "team": "$team",
                "material_id": 1,
            },
        ],
        "review": {
            "keep": [{"name": "pauldron", "tag": "pauldron", "min_px": 2}],
        },
    },
    "tactical_cloak": {
        "defaults": {
            "color": "#3a4552",
            "trim_color": "#8b98a8",
        },
        "ops": [
            {
                "type": "spline_tube",
                "tag": "cloak",
                "points": [
                    [-1.6, 0.2, 0.0],
                    [-2.0, -1.4, -2.5],
                    [-2.3, -2.1, -5.2],
                    [-2.4, -2.4, -7.2],
                ],
                "radii": [1.1, 1.3, 1.4, 1.1],
                "samples": 16,
                "shell": {"thickness": 1.0},
                "color": "$color",
                "material_id": 6,
            },
            {
                "type": "spline_tube",
                "tag": "cloak",
                "points": [
                    [0.0, 0.2, 0.0],
                    [0.0, -1.6, -2.6],
                    [0.0, -2.4, -5.4],
                    [0.0, -2.6, -7.4],
                ],
                "radii": [1.5, 1.7, 1.8, 1.4],
                "samples": 16,
                "shell": {"thickness": 1.0},
                "color": "$color",
                "material_id": 6,
            },
            {
                "type": "spline_tube",
                "tag": "cloak",
                "points": [
                    [1.6, 0.2, 0.0],
                    [2.0, -1.4, -2.5],
                    [2.3, -2.1, -5.2],
                    [2.4, -2.4, -7.2],
                ],
                "radii": [1.1, 1.3, 1.4, 1.1],
                "samples": 16,
                "shell": {"thickness": 1.0},
                "color": "$color",
                "material_id": 6,
            },
            {
                "type": "box",
                "tag": "cloak",
                "min": [-2.6, -2.8, -7.8],
                "max": [2.6, -1.3, -6.4],
                "color": "$trim_color",
                "material_id": 2,
            },
        ],
        "review": {
            "keep": [{"name": "cloak", "tag": "cloak", "min_px": 2}],
        },
    },
    "field_backpack": {
        "defaults": {
            "color": "#3d4856",
            "accent_color": "#7b8a99",
            "led_color": "#45e6ff",
        },
        "ops": [
            {
                "type": "chamfer_box",
                "tag": "backpack",
                "min": [-2.2, -2.4, -2.2],
                "max": [2.2, 0.4, 2.2],
                "chamfer_xy": 0.6,
                "color": "$color",
                "material_id": 0,
            },
            {
                "type": "spline_tube",
                "tag": "backpack",
                "points": [
                    [1.5, -1.0, 1.6],
                    [2.0, -0.2, 2.6],
                    [1.7, 1.0, 2.2],
                ],
                "radius": [0.65, 0.65],
                "samples": 12,
                "color": "$accent_color",
                "material_id": 12,
            },
            {
                "type": "spline_tube",
                "tag": "backpack",
                "points": [
                    [-1.5, -1.0, 1.6],
                    [-2.0, -0.2, 2.6],
                    [-1.7, 1.0, 2.2],
                ],
                "radius": [0.65, 0.65],
                "samples": 12,
                "color": "$accent_color",
                "material_id": 12,
            },
            {
                "type": "box",
                "tag": "backpack",
                "min": [-0.9, -2.6, 0.5],
                "max": [0.9, -1.8, 1.7],
                "color": "$led_color",
                "emissive": 0.92,
                "material_id": 15,
            },
        ],
        "review": {
            "keep": [{"name": "backpack", "tag": "backpack", "min_px": 2}],
        },
    },
}
