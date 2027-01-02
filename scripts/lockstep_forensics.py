#!/usr/bin/env python3
"""VoxelStack Studio v1.7.0 — Lockstep Forensics Trace Comparator (`lockstep_forensics.py`).

Clean-Room MIT licensed implementation inspired by algorithmic concepts from
`sp00nznet/tiberiansun-recomp` (MIT). Standard library only.

Mirrors `adapters/godot/vertical_slice/RtsSyncForensics.gd:diff_traces()` identically:
- Lossless 16-char lowercase hex hash & `*_u64` comparisons
- Lossless decimal-string `*_i64` comparisons
- Strict chronological ascending tick sort
- Fail-closed `no_overlapping_ticks` when intersection is empty on non-empty traces
- `truncated_before_divergence` / `diverged_before_window` on wrapped ring buffers

CLI:
    python3 scripts/lockstep_forensics.py <trace_a.json> <trace_b.json> [--json]
    Exits 0 when identical, 2 when diverged, 1 on input/JSON errors.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

SCHEMA_VERSION = "vssyncforensics/1"

SUBSYSTEMS: tuple[str, ...] = (
    "units",
    "projectiles",
    "build_queues",
    "resources",
    "craters",
    "flow_meta",
    "rng",
)

UNIT_HASH_FIELDS: tuple[str, ...] = (
    "uid",
    "alive",
    "x_q10",
    "y_q10",
    "z_q10",
    "vx_q10",
    "vy_q10",
    "tx_q10",
    "ty_q10",
    "layer_id",
    "span_id",
    "hp_q10",
    "yaw_bam",
    "turret_bam",
    "tilt_pitch_bam",
    "tilt_roll_bam",
    "tilt_vp_q10",
    "tilt_vr_q10",
    "reload_ticks",
    "suppression_q10",
    "reveal_ticks",
    "anim_tick",
    "order_type",
    "hold_fire",
    "cargo_i64",
    "harvest_target_id",
    "ability_cd_ticks",
    "emp_stun_ticks",
    "overcharge_ticks",
    "smoke_ticks",
)

PROJ_HASH_FIELDS: tuple[str, ...] = (
    "pid",
    "kind",
    "faction",
    "shooter_uid",
    "target_uid",
    "target_layer",
    "x0_q10",
    "y0_q10",
    "z0_q10",
    "tx_q10",
    "ty_q10",
    "tz_q10",
    "x_q10",
    "y_q10",
    "z_q10",
    "vx_q10",
    "vy_q10",
    "vz_q10",
    "speed_q10",
    "arc_h_q10",
    "turn_blend_q10",
    "t_elapsed",
    "t_total",
    "ttl_ticks",
    "damage_q10",
    "splash_r_cells",
    "blast_p_q10",
    "crater_r_q10",
)

I64_DECIMAL_FIELDS: frozenset[str] = frozenset(
    {
        "credits_i64",
        "harvest_income_total_i64",
        "power_gen_i64",
        "power_drain_i64",
        "remaining_i64",
        "cargo_i64",
    }
)

U64_HEX_FIELDS: frozenset[str] = frozenset(
    {
        "rng_state_u64",
        "dirty_sector_mask_u64",
    }
)


def _norm_hex(v: Any) -> str:
    if isinstance(v, int) and not isinstance(v, bool):
        return f"{v & 0xFFFFFFFFFFFFFFFF:016x}"
    s = str(v or "").strip().lower()
    if s.startswith("0x"):
        s = s[2:]
    return s.zfill(16) if s else ""


def _norm_cmp_str(v: Any, field_name: str = "") -> str:
    if v is None:
        return "null"
    if field_name in U64_HEX_FIELDS:
        return _norm_hex(v)
    if field_name in I64_DECIMAL_FIELDS:
        if isinstance(v, bool):
            return "1" if v else "0"
        if isinstance(v, (int, float)):
            return str(int(v))
        return str(v).strip()
    if isinstance(v, bool):
        return "1" if v else "0"
    if isinstance(v, (int, float)):
        return str(int(v))
    if isinstance(v, list):
        return "[" + ",".join(str(x) for x in v) + "]"
    return str(v)


def _collect_field_diffs(
    fa: dict[str, Any], fb: dict[str, Any], ordered_keys: tuple[str, ...] | list[str]
) -> list[dict[str, Any]]:
    diffs: list[dict[str, Any]] = []
    seen: set[str] = set()
    for k in ordered_keys:
        seen.add(k)
        has_a = k in fa
        has_b = k in fb
        va = fa.get(k)
        vb = fb.get(k)
        if has_a != has_b or _norm_cmp_str(va, k) != _norm_cmp_str(vb, k):
            diffs.append({"field": k, "value_a": va, "value_b": vb})
    extra = sorted(
        ({str(k) for k in fa.keys()} | {str(k) for k in fb.keys()}) - seen
    )
    for k in extra:
        if k in seen:
            continue
        va = fa.get(k)
        vb = fb.get(k)
        if (k in fa) != (k in fb) or _norm_cmp_str(va, k) != _norm_cmp_str(vb, k):
            diffs.append({"field": k, "value_a": va, "value_b": vb})
    return diffs


def _sorted_union_keys(da: dict[str, Any], db: dict[str, Any]) -> list[str]:
    keys = {str(k) for k in da.keys()} | {str(k) for k in db.keys()}

    def _key_fn(s: str) -> tuple[int, int, str]:
        try:
            return (0, int(s), "")
        except ValueError:
            return (1, 0, s)

    return sorted(keys, key=_key_fn)


def _pinpoint_subsystem(
    sub: str, det_a: dict[str, Any], det_b: dict[str, Any]
) -> dict[str, Any]:
    empty_res: dict[str, Any] = {
        "entity_kind": "global",
        "entity_id": "",
        "field_diffs": [],
    }
    if not det_a or not det_b:
        return empty_res

    if sub == "units":
        ua = det_a.get("units") or {}
        ub = det_b.get("units") or {}
        for k in _sorted_union_keys(ua, ub):
            if (k in ua) != (k in ub):
                return {
                    "entity_kind": "unit",
                    "entity_id": k,
                    "field_diffs": [
                        {"field": "present", "value_a": k in ua, "value_b": k in ub}
                    ],
                }
            ea, eb = ua[k], ub[k]
            if _norm_hex(ea.get("hash")) != _norm_hex(eb.get("hash")):
                return {
                    "entity_kind": "unit",
                    "entity_id": k,
                    "field_diffs": _collect_field_diffs(
                        ea.get("fields") or {}, eb.get("fields") or {}, UNIT_HASH_FIELDS
                    ),
                }
    elif sub == "projectiles":
        pa = det_a.get("projectiles") or {}
        pb = det_b.get("projectiles") or {}
        for k in _sorted_union_keys(pa, pb):
            if (k in pa) != (k in pb):
                return {
                    "entity_kind": "projectile",
                    "entity_id": k,
                    "field_diffs": [
                        {"field": "present", "value_a": k in pa, "value_b": k in pb}
                    ],
                }
            ea, eb = pa[k], pb[k]
            if _norm_hex(ea.get("hash")) != _norm_hex(eb.get("hash")):
                return {
                    "entity_kind": "projectile",
                    "entity_id": k,
                    "field_diffs": _collect_field_diffs(
                        ea.get("fields") or {}, eb.get("fields") or {}, PROJ_HASH_FIELDS
                    ),
                }
        if len(pa) != len(pb):
            return {
                "entity_kind": "global",
                "entity_id": "projectiles",
                "field_diffs": [
                    {"field": "count", "value_a": len(pa), "value_b": len(pb)}
                ],
            }
    elif sub == "build_queues":
        ba = det_a.get("build_queues") or {}
        bb = det_b.get("build_queues") or {}
        for k in _sorted_union_keys(ba, bb):
            if (k in ba) != (k in bb):
                return {
                    "entity_kind": "unit",
                    "entity_id": k,
                    "field_diffs": [
                        {"field": "present", "value_a": k in ba, "value_b": k in bb}
                    ],
                }
            ea, eb = ba[k], bb[k]
            if _norm_hex(ea.get("hash")) != _norm_hex(eb.get("hash")):
                return {
                    "entity_kind": "unit",
                    "entity_id": k,
                    "field_diffs": _collect_field_diffs(
                        ea.get("fields") or {},
                        eb.get("fields") or {},
                        ("uid", "build_progress_ticks", "build_queue"),
                    ),
                }
    elif sub == "resources":
        ra = det_a.get("resources") or {}
        rb = det_b.get("resources") or {}
        if int(ra.get("num_factions", 0)) != int(rb.get("num_factions", 0)):
            return {
                "entity_kind": "global",
                "entity_id": "resources",
                "field_diffs": [
                    {
                        "field": "num_factions",
                        "value_a": int(ra.get("num_factions", 0)),
                        "value_b": int(rb.get("num_factions", 0)),
                    }
                ],
            }
        fa_map = ra.get("factions") or {}
        fb_map = rb.get("factions") or {}
        f_fields = (
            "credits_i64",
            "harvest_income_total_i64",
            "power_gen_i64",
            "power_drain_i64",
            "low_power_u8",
            "tech_tier",
        )
        for k in _sorted_union_keys(fa_map, fb_map):
            if (k in fa_map) != (k in fb_map):
                return {
                    "entity_kind": "faction",
                    "entity_id": k,
                    "field_diffs": [
                        {
                            "field": "present",
                            "value_a": k in fa_map,
                            "value_b": k in fb_map,
                        }
                    ],
                }
            fea, feb = fa_map[k], fb_map[k]
            if _norm_hex(fea.get("hash")) != _norm_hex(feb.get("hash")):
                return {
                    "entity_kind": "faction",
                    "entity_id": k,
                    "field_diffs": _collect_field_diffs(
                        fea.get("fields") or {}, feb.get("fields") or {}, f_fields
                    ),
                }
        rna = ra.get("resource_nodes") or {}
        rnb = rb.get("resource_nodes") or {}
        for k in _sorted_union_keys(rna, rnb):
            if (k in rna) != (k in rnb):
                return {
                    "entity_kind": "resource_node",
                    "entity_id": k,
                    "field_diffs": [
                        {"field": "present", "value_a": k in rna, "value_b": k in rnb}
                    ],
                }
            rea, reb = rna[k], rnb[k]
            if _norm_hex(rea.get("hash")) != _norm_hex(reb.get("hash")):
                return {
                    "entity_kind": "resource_node",
                    "entity_id": k,
                    "field_diffs": _collect_field_diffs(
                        rea.get("fields") or {},
                        reb.get("fields") or {},
                        ("id", "remaining_i64"),
                    ),
                }
    elif sub == "craters":
        ca = det_a.get("craters") or {}
        cb = det_b.get("craters") or {}
        for cname in ("vert_h_q10", "brick_solid_mask_u16"):
            ma = ca.get(cname) or {}
            mb = cb.get(cname) or {}
            for k in _sorted_union_keys(ma, mb):
                if (k in ma) != (k in mb) or _norm_cmp_str(
                    ma.get(k), cname
                ) != _norm_cmp_str(mb.get(k), cname):
                    return {
                        "entity_kind": "terrain_cell",
                        "entity_id": k,
                        "field_diffs": [
                            {
                                "field": cname,
                                "value_a": ma.get(k),
                                "value_b": mb.get(k),
                            }
                        ],
                    }
    elif sub == "flow_meta":
        fma = det_a.get("flow_meta") or {}
        fmb = det_b.get("flow_meta") or {}
        scalar_keys = (
            "_nav_ver",
            "active_blast_count",
            "touched_blast_nodes_size",
            "dirty_sector_mask_u64",
            "_sector_rr_cursor",
        )
        s_diffs = _collect_field_diffs(fma, fmb, scalar_keys)
        s_diffs = [d for d in s_diffs if d["field"] != "shadow_mask_u8"]
        if s_diffs:
            return {
                "entity_kind": "global",
                "entity_id": "flow_meta",
                "field_diffs": s_diffs,
            }
        sma = fma.get("shadow_mask_u8") or {}
        smb = fmb.get("shadow_mask_u8") or {}
        for k in _sorted_union_keys(sma, smb):
            if (k in sma) != (k in smb) or _norm_cmp_str(
                sma.get(k), "shadow_mask_u8"
            ) != _norm_cmp_str(smb.get(k), "shadow_mask_u8"):
                return {
                    "entity_kind": "terrain_cell",
                    "entity_id": k,
                    "field_diffs": [
                        {
                            "field": "shadow_mask_u8",
                            "value_a": sma.get(k),
                            "value_b": smb.get(k),
                        }
                    ],
                }
    elif sub == "rng":
        ga = det_a.get("rng") or {}
        gb = det_b.get("rng") or {}
        r_diffs = _collect_field_diffs(
            ga, gb, ("sim_tick", "_next_uid", "_next_proj_id", "rng_state_u64")
        )
        if r_diffs:
            return {"entity_kind": "global", "entity_id": "rng", "field_diffs": r_diffs}
    return empty_res


def _entries_by_tick(trace: dict[str, Any]) -> dict[int, dict[str, Any]]:
    out: dict[int, dict[str, Any]] = {}
    entries = trace.get("entries")
    if isinstance(entries, list):
        for e in entries:
            if isinstance(e, dict):
                out[int(e.get("tick", -1))] = e
    return out


def diff_traces(trace_a: dict[str, Any], trace_b: dict[str, Any]) -> dict[str, Any]:
    """Compare two `vssyncforensics/1` traces with strict fail-closed semantics."""
    map_a = _entries_by_tick(trace_a)
    map_b = _entries_by_tick(trace_b)
    common_ticks = sorted(set(map_a.keys()) & set(map_b.keys()))

    if not common_ticks:
        if not map_a and not map_b:
            return {
                "schema": SCHEMA_VERSION,
                "diverged": False,
                "status": "identical",
                "reason": "empty_traces",
                "truncated_before_divergence": False,
                "first_divergent_tick": -1,
                "total_hash_a": "",
                "total_hash_b": "",
                "divergent_subsystems": [],
                "first_subsystem": "",
                "entity_kind": "",
                "entity_id": "",
                "field_diffs": [],
            }
        return {
            "schema": SCHEMA_VERSION,
            "diverged": True,
            "status": "no_overlapping_ticks",
            "reason": "no_overlapping_ticks",
            "truncated_before_divergence": False,
            "first_divergent_tick": -1,
            "total_hash_a": "",
            "total_hash_b": "",
            "divergent_subsystems": [],
            "first_subsystem": "",
            "entity_kind": "global",
            "entity_id": "",
            "field_diffs": [],
        }

    earliest_common = common_ticks[0]
    dropped_any = (
        int(trace_a.get("dropped_ticks", 0) or 0) > 0
        or int(trace_b.get("dropped_ticks", 0) or 0) > 0
    )

    for tk in common_ticks:
        ea = map_a[tk]
        eb = map_b[tk]
        ha = _norm_hex(ea.get("total_hash"))
        hb = _norm_hex(eb.get("total_hash"))
        pa = ea.get("parts") or {}
        pb = eb.get("parts") or {}
        div_subs = [
            sub for sub in SUBSYSTEMS if _norm_hex(pa.get(sub)) != _norm_hex(pb.get(sub))
        ]
        if ha != hb or div_subs:
            truncated = (tk == earliest_common) and dropped_any
            first_sub = div_subs[0] if div_subs else "total"
            pin = _pinpoint_subsystem(
                first_sub, ea.get("details") or {}, eb.get("details") or {}
            )
            return {
                "schema": SCHEMA_VERSION,
                "diverged": True,
                "status": "diverged_before_window" if truncated else "diverged",
                "reason": "diverged_before_window" if truncated else "hash_mismatch",
                "truncated_before_divergence": truncated,
                "first_divergent_tick": tk,
                "total_hash_a": ha,
                "total_hash_b": hb,
                "divergent_subsystems": div_subs,
                "first_subsystem": first_sub,
                "entity_kind": str(pin.get("entity_kind", "global")),
                "entity_id": str(pin.get("entity_id", "")),
                "field_diffs": list(pin.get("field_diffs", [])),
            }

    return {
        "schema": SCHEMA_VERSION,
        "diverged": False,
        "status": "identical",
        "reason": "",
        "truncated_before_divergence": False,
        "first_divergent_tick": -1,
        "total_hash_a": "",
        "total_hash_b": "",
        "divergent_subsystems": [],
        "first_subsystem": "",
        "entity_kind": "",
        "entity_id": "",
        "field_diffs": [],
    }


def _format_human(res: dict[str, Any]) -> str:
    if not res.get("diverged"):
        return f"OK: {res.get('status')} (0 divergent ticks)"
    lines = [
        f"DESYNC: status={res.get('status')} tick={res.get('first_divergent_tick')} "
        f"truncated={res.get('truncated_before_divergence')}",
        f"  total_hash: a={res.get('total_hash_a')} b={res.get('total_hash_b')}",
        f"  subsystems: {res.get('divergent_subsystems')} (first={res.get('first_subsystem')})",
        f"  entity: kind={res.get('entity_kind')} id={res.get('entity_id')}",
    ]
    for fd in res.get("field_diffs") or []:
        lines.append(
            f"    field {fd.get('field')}: a={fd.get('value_a')!r} b={fd.get('value_b')!r}"
        )
    return "\n".join(lines)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Compare two VoxelStack lockstep forensic JSON traces."
    )
    parser.add_argument("trace_a", type=Path, help="Path to trace A JSON")
    parser.add_argument("trace_b", type=Path, help="Path to trace B JSON")
    parser.add_argument(
        "--json", dest="as_json", action="store_true", help="Print JSON output"
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    try:
        trace_a = json.loads(args.trace_a.read_text(encoding="utf-8"))
        trace_b = json.loads(args.trace_b.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"ERROR: failed to load traces: {exc}", file=sys.stderr)
        return 1
    if not isinstance(trace_a, dict) or not isinstance(trace_b, dict):
        print("ERROR: trace JSON roots must be objects", file=sys.stderr)
        return 1

    res = diff_traces(trace_a, trace_b)
    if args.as_json:
        print(json.dumps(res, indent=2, ensure_ascii=False))
    else:
        print(_format_human(res))
    return 2 if res.get("diverged") else 0


if __name__ == "__main__":
    raise SystemExit(main())
