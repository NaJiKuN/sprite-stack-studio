#!/usr/bin/env python3
"""Deterministic 3-faction skirmish balance matrix runner for VoxelStack Studio v1.5.6.

Runs via `python3 cli.py sim-probe --json`:
  - 3 1v1 pairs (vanguard,synapse | vanguard,nomad | synapse,nomad) x 3 seeds (1337, 2026, 4096)
  - 1 3-FFA (vanguard,synapse,nomad) x 3 seeds (1337, 2026, 4096)
  - 1 repeat-seed determinism check verifying identical lockstep_hash

Writes `adapters/godot/rts_template/data/balance_report_v156.json`.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
CLI_PATH = REPO_ROOT / "cli.py"
DEFAULT_OUTPUT = REPO_ROOT / "adapters" / "godot" / "rts_template" / "data" / "balance_report_v156.json"
MAP_VALLEY = "res://rts_template/maps/skirmish_valley.vsmap.json"
MAP_DESERT = "res://rts_template/maps/desert_canyon.vsmap.json"
DEFAULT_TICKS = 1200
SEEDS = [1337, 2026, 4096]
PAIRS_1V1 = [
    ["vanguard", "synapse"],
    ["vanguard", "nomad"],
    ["synapse", "nomad"],
]
FFA_FACTIONS = ["vanguard", "synapse", "nomad"]
ALL_FACTIONS = ["vanguard", "synapse", "nomad"]
# Rotate 3-FFA slot order across the 3 seeds to cancel spawn-corner / AI-waypoint slot bias.
FFA_ROTATIONS = [
    ["vanguard", "synapse", "nomad"],
    ["synapse", "nomad", "vanguard"],
    ["nomad", "vanguard", "synapse"],
]
# 1v1 schedule: skirmish_valley with mirrored slots on seeds 1337/2026 + desert_canyon diagonal [0,2] on seed 4096.
SEED_1V1_MAPS = {
    1337: (MAP_VALLEY, False),
    2026: (MAP_VALLEY, True),
    4096: (MAP_DESERT, False),
}

SCORE_FORMULA = (
    "alive_units*120 + alive_buildings*220 + damage_dealt_vox*0.5 "
    "+ credits*0.2 + max(0, tech_tier-1)*150"
)
MIN_1V1_RATE = 0.25
MAX_1V1_RATE = 0.75


def compute_composite_score(pf: dict[str, Any]) -> float:
    alive_units = float(pf.get("alive_units", 0))
    alive_buildings = float(pf.get("alive_buildings", 0))
    damage_dealt = float(pf.get("damage_dealt_vox", 0.0))
    credits = float(pf.get("credits", 0))
    tech_tier = int(pf.get("tech_tier", 1))
    score = (
        alive_units * 120.0
        + alive_buildings * 220.0
        + damage_dealt * 0.5
        + credits * 0.2
        + max(0, tech_tier - 1) * 150.0
    )
    return round(score, 2)


def run_probe(
    factions: list[str],
    ticks: int,
    map_res: str,
    seed: int,
    godot_bin: str | None = None,
) -> dict[str, Any]:
    cmd = [
        sys.executable,
        str(CLI_PATH),
        "sim-probe",
        "--factions",
        ",".join(factions),
        "--ticks",
        str(ticks),
        "--map",
        map_res,
        "--seed",
        str(seed),
        "--json",
    ]
    if godot_bin:
        cmd.extend(["--godot", godot_bin])

    proc = subprocess.run(
        cmd,
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=240,
        check=False,
    )
    stdout = proc.stdout.strip()
    if not stdout:
        raise RuntimeError(
            f"Empty output from sim-probe ({','.join(factions)} seed={seed}): "
            f"rc={proc.returncode} stderr={proc.stderr.strip()}"
        )
    data = json.loads(stdout)
    if proc.returncode != 0 or not data.get("ok", False):
        raise RuntimeError(
            f"sim-probe failed ({','.join(factions)} seed={seed}): {data.get('error', data)}"
        )
    return data


def evaluate_match(mode: str, match_id: str, probe: dict[str, Any]) -> dict[str, Any]:
    per_faction_out: dict[str, Any] = {}
    scores: dict[str, float] = {}
    for fid, pf in probe["per_faction"].items():
        score = compute_composite_score(pf)
        entry = dict(pf)
        entry["composite_score"] = score
        per_faction_out[fid] = entry
        scores[fid] = score

    winner = probe.get("winner")
    if winner is not None:
        leaders = [str(winner)]
        win_kind = "elimination"
        lead_faction: str = str(winner)
    else:
        max_score = max(scores.values()) if scores else 0.0
        leaders = sorted([f for f, s in scores.items() if abs(s - max_score) < 1e-6])
        win_kind = "score_lead" if len(leaders) == 1 else "tie"
        lead_faction = leaders[0] if len(leaders) == 1 else "tie"

    return {
        "match_id": match_id,
        "mode": mode,
        "factions": list(probe["factions"]),
        "seed": int(probe["seed"]),
        "map": str(probe["map"]),
        "ticks": int(probe["ticks"]),
        "winner": winner,
        "victory_state": str(probe.get("victory_state", "")),
        "leaders": leaders,
        "lead_faction": lead_faction,
        "win_kind": win_kind,
        "lockstep_hash": str(probe["lockstep_hash"]),
        "elapsed_ms": int(probe.get("elapsed_ms", 0)),
        "per_faction": per_faction_out,
    }


def aggregate_factions(matches: list[dict[str, Any]], factions: list[str]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for fid in factions:
        f_matches = [m for m in matches if fid in m["per_faction"]]
        n = len(f_matches)
        if n == 0:
            continue
        elim_wins = sum(1 for m in f_matches if m["winner"] == fid)
        score_leads = sum(
            1 for m in f_matches if m["winner"] is None and m["lead_faction"] == fid
        )
        win_or_lead_weight = sum(
            (1.0 / len(m["leaders"])) for m in f_matches if fid in m["leaders"]
        )
        pfs = [m["per_faction"][fid] for m in f_matches]
        out[fid] = {
            "matches": n,
            "wins_elimination": elim_wins,
            "leads_score": score_leads,
            "win_or_lead_count": round(win_or_lead_weight, 3),
            "win_or_lead_rate": round(win_or_lead_weight / n, 4),
            "avg_score": round(sum(float(p["composite_score"]) for p in pfs) / n, 2),
            "avg_damage_dealt_vox": round(sum(float(p.get("damage_dealt_vox", 0.0)) for p in pfs) / n, 2),
            "avg_units_spawned": round(sum(float(p.get("units_spawned", 0)) for p in pfs) / n, 2),
            "avg_units_lost": round(sum(float(p.get("units_lost", 0)) for p in pfs) / n, 2),
            "avg_alive_units": round(sum(float(p.get("alive_units", 0)) for p in pfs) / n, 2),
            "avg_alive_buildings": round(sum(float(p.get("alive_buildings", 0)) for p in pfs) / n, 2),
            "avg_credits": round(sum(float(p.get("credits", 0)) for p in pfs) / n, 1),
            "t2_reached": sum(1 for p in pfs if int(p.get("first_t2_tick", -1)) >= 0),
            "t3_reached": sum(1 for p in pfs if int(p.get("first_t3_tick", -1)) >= 0),
        }
    return out


def aggregate_pairs(matches_1v1: list[dict[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for pair in PAIRS_1V1:
        key = f"{pair[0]}_vs_{pair[1]}"
        pair_set = set(pair)
        pm = [m for m in matches_1v1 if set(m["factions"]) == pair_set]
        out[key] = aggregate_factions(pm, pair)
    return out


def print_summary_table(title: str, summary: dict[str, Any]) -> None:
    print(f"\n=== {title} ===")
    header = (
        f"{'Faction':<10} {'N':>2} {'Elim':>4} {'Lead':>4} {'Rate':>7} "
        f"{'Score':>8} {'DmgVox':>8} {'Spwn':>5} {'Lost':>5} {'AliveU':>6} {'AliveB':>6} {'Cred':>7} {'T2/T3':>5}"
    )
    print(header)
    print("-" * len(header))
    for fid in ALL_FACTIONS:
        if fid not in summary:
            continue
        s = summary[fid]
        t_str = f"{s['t2_reached']}/{s['t3_reached']}"
        print(
            f"{fid:<10} {s['matches']:>2} {s['wins_elimination']:>4} {s['leads_score']:>4} "
            f"{s['win_or_lead_rate']*100:>6.1f}% {s['avg_score']:>8.1f} {s['avg_damage_dealt_vox']:>8.1f} "
            f"{s['avg_units_spawned']:>5.1f} {s['avg_units_lost']:>5.1f} {s['avg_alive_units']:>6.1f} "
            f"{s['avg_alive_buildings']:>6.1f} {s['avg_credits']:>7.1f} {t_str:>5}"
        )


def main() -> int:
    parser = argparse.ArgumentParser(description="Run v1.5.6 3-faction balance matrix.")
    parser.add_argument("--ticks", type=int, default=DEFAULT_TICKS, help="Fixed simulation ticks per match")
    parser.add_argument("--godot", default=None, help="Optional Godot binary path")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Output JSON report path")
    args = parser.parse_args()

    matches_1v1: list[dict[str, Any]] = []
    matches_3ffa: list[dict[str, Any]] = []

    print(
        f"Running v1.5.6 balance matrix: ticks={args.ticks}, seeds={SEEDS}, "
        f"1v1_maps=(valley[swap]+desert), 3ffa_map=desert(rotated slots)"
    )

    for pair in PAIRS_1V1:
        for seed in SEEDS:
            map_res, swap_slots = SEED_1V1_MAPS[seed]
            facs = [pair[1], pair[0]] if swap_slots else list(pair)
            map_tag = "valley" if map_res == MAP_VALLEY else "desert"
            match_id = f"1v1_{facs[0]}_{facs[1]}_{map_tag}_s{seed}"
            probe = run_probe(facs, args.ticks, map_res, seed, args.godot)
            rec = evaluate_match("1v1", match_id, probe)
            matches_1v1.append(rec)
            print(
                f"  [{match_id}] ticks={rec['ticks']} lead={rec['lead_faction']} ({rec['win_kind']}) "
                f"hash={rec['lockstep_hash']} ({rec['elapsed_ms']}ms)"
            )

    for idx, seed in enumerate(SEEDS):
        facs = FFA_ROTATIONS[idx % len(FFA_ROTATIONS)]
        match_id = f"3ffa_{'_'.join(f[:2] for f in facs)}_desert_s{seed}"
        probe = run_probe(facs, args.ticks, MAP_DESERT, seed, args.godot)
        rec = evaluate_match("3ffa", match_id, probe)
        matches_3ffa.append(rec)
        print(
            f"  [{match_id}] ticks={rec['ticks']} lead={rec['lead_faction']} ({rec['win_kind']}) "
            f"hash={rec['lockstep_hash']} ({rec['elapsed_ms']}ms)"
        )

    # Repeat-seed determinism check on 3-FFA first seed.
    det_ref = matches_3ffa[0]
    det_probe = run_probe(det_ref["factions"], args.ticks, det_ref["map"], det_ref["seed"], args.godot)
    det_hash2 = str(det_probe["lockstep_hash"])
    det_exact = det_hash2 == det_ref["lockstep_hash"]
    determinism_check = {
        "match_id": det_ref["match_id"],
        "factions": det_ref["factions"],
        "seed": det_ref["seed"],
        "ticks": args.ticks,
        "map": det_ref["map"],
        "hash_run1": det_ref["lockstep_hash"],
        "hash_run2": det_hash2,
        "exact_match": det_exact,
    }
    print(
        f"  [determinism:{det_ref['match_id']}] run1={det_ref['lockstep_hash']} "
        f"run2={det_hash2} exact_match={det_exact}"
    )

    summary_1v1 = aggregate_factions(matches_1v1, ALL_FACTIONS)
    pair_breakdown = aggregate_pairs(matches_1v1)
    summary_3ffa = aggregate_factions(matches_3ffa, ALL_FACTIONS)

    rates_1v1 = [summary_1v1[f]["win_or_lead_rate"] for f in ALL_FACTIONS]
    min_rate = min(rates_1v1)
    max_rate = max(rates_1v1)
    rates_ok = all(MIN_1V1_RATE <= r <= MAX_1V1_RATE for r in rates_1v1)
    engage_ok_1v1 = all(
        summary_1v1[f]["avg_units_spawned"] > 0.0 and summary_1v1[f]["avg_damage_dealt_vox"] > 0.0
        for f in ALL_FACTIONS
    )
    engage_ok_3ffa = all(
        summary_3ffa[f]["avg_units_spawned"] > 0.0 and summary_3ffa[f]["avg_damage_dealt_vox"] > 0.0
        for f in ALL_FACTIONS
    )
    all_pass = rates_ok and engage_ok_1v1 and engage_ok_3ffa and det_exact

    report = {
        "schema": "vsbalance/1",
        "version": "1.5.6",
        "config": {
            "1v1_schedule": {str(k): {"map": v[0], "swap_slots": v[1]} for k, v in SEED_1V1_MAPS.items()},
            "3ffa_map": MAP_DESERT,
            "3ffa_rotations": FFA_ROTATIONS,
            "ticks": args.ticks,
            "seeds": SEEDS,
            "pairs_1v1": PAIRS_1V1,
            "ffa_factions": FFA_FACTIONS,
            "score_formula": SCORE_FORMULA,
            "win_rate_bounds": [MIN_1V1_RATE, MAX_1V1_RATE],
        },
        "determinism_check": determinism_check,
        "summary_1v1": summary_1v1,
        "pair_breakdown": pair_breakdown,
        "summary_3ffa": summary_3ffa,
        "balance_gates": {
            "all_1v1_rates_in_range": rates_ok,
            "min_1v1_rate": min_rate,
            "max_1v1_rate": max_rate,
            "all_factions_spawn_and_damage_1v1": engage_ok_1v1,
            "all_factions_spawn_and_damage_3ffa": engage_ok_3ffa,
            "determinism_exact": det_exact,
            "all_pass": all_pass,
        },
        "matches": matches_1v1 + matches_3ffa,
    }

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    print_summary_table("1v1 Matrix Summary (9 matches)", summary_1v1)
    for pkey, psum in pair_breakdown.items():
        print_summary_table(f"1v1 Pair: {pkey}", psum)
    print_summary_table("3-FFA Summary (3 matches)", summary_3ffa)
    print(f"\nBalance Gates: {json.dumps(report['balance_gates'])}")
    print(f"Report written to: {args.output}")
    return 0 if all_pass else 1


if __name__ == "__main__":
    raise SystemExit(main())
