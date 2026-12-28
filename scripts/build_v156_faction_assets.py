#!/usr/bin/env python3
"""Deterministic builder & QA gate for the 30 unique v1.5.6 faction assets.

Usage:
  python3 scripts/build_v156_faction_assets.py [--force] [--verify-only]

Guarantees:
  - Compiles ONLY the 30 NEW faction `.vsvox` assets + `match_manifests/*.json`
    under `adapters/godot/vertical_slice/assets/`.
  - NEVER overwrites legacy `grizzly_v2`, `gunship`, `mech_walker`, `trooper`,
    `hover_skiff`, `power_factory_128`, `bridge_arch`, or `pine_tree`.
  - Runs `cli.py author-check` on all 30 specs (`ok == true`, `baked_warn == false`,
    `0` errors, clean `audit_rig_geometry`).
  - Audits `match_partitioned` budgets at BOTH `sun_el=56.5°` and `sun_el=52.0°`
    (`3-FFA late Shadow Steady <= 13 / 16 SB`, `Impostor Steady <= 64 / 64 SB`).
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT))

from engine import ply_dsl as engine_ply
from engine import roster_builder as engine_roster
from engine import vsvox as engine_vsvox

ROSTER_MANIFEST = REPO_ROOT / "adapters" / "godot" / "rts_template" / "data" / "faction_roster_v156.vsroster.json"
ASSETS_OUT = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
LEGACY_PROTECTED = frozenset({
    "grizzly_v2", "gunship", "mech_walker", "trooper",
    "hover_skiff", "power_factory_128", "bridge_arch", "pine_tree",
})


def _author_check_role(roster_role: str) -> str:
    r = roster_role.lower()
    if r in ("infantry", "vehicle", "aircraft", "building"):
        return r
    return "any"


def _run_budget_audit(manifest: dict[str, Any], assets_dir: Path, sun_el_deg: float) -> dict[str, Any]:
    elev_deg = float(manifest.get("elev_deg", 42.8))
    factions = list(manifest.get("factions") or [])
    entries: list[dict[str, Any]] = []
    clip_errs: list[str] = []

    for u in manifest.get("units") or []:
        aid = str(u["asset_id"])
        vp = assets_dir / f"{aid}.vsvox"
        if not vp.is_file():
            clip_errs.append(f"Missing built asset: {vp}")
            continue
        dec = engine_vsvox.decode_vsvox(vp.read_bytes(), build_gpu_grids=False)
        b = engine_roster.compute_asset_atlas_budget(dec, unit_cfg=u, elev_deg=elev_deg, sun_el_deg=sun_el_deg)
        clip_errs.extend(f"{aid}: {e}" for e in b["clipping_errors"])
        entries.append({
            "asset_id": aid,
            "faction": str(u.get("faction", "shared")),
            "tier": int(u.get("tier", 1)),
            "gpu_bytes": engine_roster._estimate_decoded_gpu_bytes(dec),
            "budget": b,
        })

    audits, m_errs, m_warns = engine_roster._audit_matchup_phases(factions, entries)
    ffa_late = next((a for a in audits if a["matchup"] == "3ffa" and a["phase"] == "late"), None)
    return {
        "sun_el_deg": sun_el_deg,
        "ok": len(clip_errs) == 0 and len(m_errs) == 0,
        "clipping_errors": clip_errs,
        "matchup_errors": m_errs,
        "matchup_warnings": m_warns,
        "ffa_late": ffa_late,
        "entries": entries,
    }


def _snapshot_legacy(assets_dir: Path) -> dict[str, bytes]:
    snap: dict[str, bytes] = {}
    for name in LEGACY_PROTECTED:
        vp = assets_dir / f"{name}.vsvox"
        if vp.is_file():
            snap[name] = vp.read_bytes()
    return snap


def main() -> int:
    parser = argparse.ArgumentParser(description="Build & verify the 30 unique v1.5.6 faction assets.")
    parser.add_argument("--force", action="store_true", help="Force rebuild of all 30 faction assets.")
    parser.add_argument("--verify-only", action="store_true", help="Skip building; verify existing .vsvox & specs.")
    args = parser.parse_args()

    manifest = json.loads(ROSTER_MANIFEST.read_text(encoding="utf-8"))
    faction_units = [u for u in manifest["units"] if u.get("faction") not in ("shared", "neutral")]
    assert len(faction_units) == 30, f"Expected 30 faction units, got {len(faction_units)}"

    legacy_before = _snapshot_legacy(ASSETS_OUT)

    if not args.verify_only:
        with tempfile.TemporaryDirectory(prefix="vs_v156_roster_") as tmp_dir:
            tmp_out = Path(tmp_dir)
            report = engine_roster.build_faction_roster(
                ROSTER_MANIFEST,
                out_dir=tmp_out,
                force=bool(args.force),
                budget_mode="match_partitioned",
            )
            if not report["ok"]:
                print("[ERROR] build_faction_roster FAILED:")
                for err in report["errors"]:
                    print("  -", err)
                return 1

            # Copy ONLY the 30 new faction asset binaries + manifests + match_manifests!
            for u in faction_units:
                aid = str(u["asset_id"])
                if aid in LEGACY_PROTECTED:
                    raise RuntimeError(f"Refusing to overwrite legacy asset: {aid}")
                for ext in (".vsvox", ".vsvox.json"):
                    src = tmp_out / f"{aid}{ext}"
                    dst = ASSETS_OUT / f"{aid}{ext}"
                    dst.write_bytes(src.read_bytes())

            mm_src = tmp_out / "match_manifests"
            mm_dst = ASSETS_OUT / "match_manifests"
            mm_dst.mkdir(parents=True, exist_ok=True)
            for mf in sorted(mm_src.glob("*.json")):
                (mm_dst / mf.name).write_bytes(mf.read_bytes())

            print(
                f"[build] Built {len(faction_units)} unique assets "
                f"(rebuilt={report['rebuilt']}, cached={report['cached']}, {report['elapsed_ms']:.1f} ms)"
            )

    # Confirm legacy files are byte-for-byte untouched
    for name, before in legacy_before.items():
        after = (ASSETS_OUT / f"{name}.vsvox").read_bytes()
        if after != before:
            print(f"[ERROR] Protected legacy asset changed: {name}.vsvox")
            return 1

    # Run `cli.py author-check` on all 30 specs
    manifest_dir = ROSTER_MANIFEST.parent
    ac_failures: list[str] = []
    mech_summary: list[str] = []
    rig_issues: list[str] = []

    with tempfile.TemporaryDirectory(prefix="vs_v156_ac_") as ac_tmp:
        for u in faction_units:
            aid = str(u["asset_id"])
            spec_path = (manifest_dir / str(u["source"])).resolve()
            role = _author_check_role(str(u.get("role", "any")))
            proc = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "author-check", str(spec_path), "--role", role, "--out", ac_tmp],
                capture_output=True, text=True, check=False,
            )
            try:
                res = json.loads(proc.stdout)
            except json.JSONDecodeError:
                ac_failures.append(f"{aid}: invalid JSON stdout (rc={proc.returncode}): {proc.stdout[:200]} {proc.stderr[:200]}")
                continue
            codes = list(res.get("diag_codes") or [])
            bad_rig = [c for c in codes if c in ("FLOATING_PIVOT", "GROUND_Z_DETACHED", "SIBLING_REST_OVERLAP")]
            if bad_rig:
                rig_issues.append(f"{aid}: {bad_rig}")
            if not res.get("ok") or res.get("baked_warn") or int(res.get("error_count", 0)) > 0 or bad_rig:
                ac_failures.append(
                    f"{aid}: ok={res.get('ok')} baked_warn={res.get('baked_warn')} "
                    f"errs={res.get('errors')} codes={codes} warns={res.get('warnings')}"
                )
            else:
                vp = ASSETS_OUT / f"{aid}.vsvox"
                dec = engine_vsvox.decode_vsvox(vp.read_bytes(), build_gpu_grids=False)
                dims_str = ", ".join(f"{p['id']}:{'x'.join(map(str, p['grid_size']))}({p['frame_count']}f)" for p in dec["parts"])
                if aid in ("vg_siege_mech", "sy_aegis_walker"):
                    mech_summary.append(f"{aid} [{dims_str}]")
                print(
                    f"  [PASS] {aid:18s} L_span={res['l_span']:.3f} flat={res['flat_cutout']:.3f} "
                    f"gap28={res['gap28']:.3f} bytes={res['bytes']:6d} parts={dims_str}"
                )

    # Audit match_partitioned SB budget at BOTH sun_el=56.5° and sun_el=52.0°
    budget_ok = True
    for sun_el in (56.5, 52.0):
        ba = _run_budget_audit(manifest, ASSETS_OUT, sun_el)
        ffa = ba["ffa_late"]
        shd_sb = ffa["shadow_steady_sb"] if ffa else -1
        imp_sb = ffa["impostor_steady_sb"] if ffa else -1
        status = "PASS" if (ba["ok"] and shd_sb <= 13 and imp_sb <= 64) else "FAIL"
        print(
            f"[budget sun_el={sun_el:.1f}°] {status} | 3-FFA late: "
            f"Impostor={imp_sb}/64 SB | Shadow={shd_sb}/16 SB | "
            f"VRAM={ffa['total_vram_mb']:.2f}/{ffa['vram_cap_mb']:.2f} MB | "
            f"shd_tiers={ffa['shadow_steady_tiers']}"
        )
        if status != "PASS":
            budget_ok = False
            for e in ba["clipping_errors"] + ba["matchup_errors"]:
                print("  [ERR]", e)

    if mech_summary:
        print("[mechs] " + " | ".join(mech_summary))

    if ac_failures or rig_issues or not budget_ok:
        print(f"[FAIL] author-check failures: {len(ac_failures)}, rig issues: {len(rig_issues)}, budget_ok={budget_ok}")
        for f in ac_failures:
            print("  -", f)
        return 1

    print("[DONE] 30/30 author-check PASS, legacy untouched, match_partitioned budgets PASS (56.5° & 52.0°).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
