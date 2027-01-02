"""Closed-Loop AI Craft Session, Directional Latch & Numeric Auto-Repair (`v1.6.9`).

Pure Python stdlib + NumPy only (zero new dependencies).
Reuses `engine.aesthetic_qa`, `engine.csg_voxel`, `engine.ply_dsl`,
`engine.spec_kits.resolve_spec_inheritance`, `engine.roster_builder`,
`engine.inverse_ref`, and `engine.vfx_tree`.
"""

from __future__ import annotations

import copy
import datetime as _dt
import hashlib
import json
import math
import os
import tempfile
import uuid
from pathlib import Path
from typing import Any, Literal

import numpy as np

from . import aesthetic_qa as engine_aes
from . import csg_voxel as engine_csg
from . import inverse_ref as engine_iref
from . import ply_dsl as engine_ply
from . import roster_builder as engine_roster
from . import spec_kits as engine_kits
from . import vfx_tree as engine_vfx

SESSION_SCHEMA = "vscraftsession/1"
MAX_ALLOWED_ITERS = 4
DEFAULT_TARGET_SCORE = 80.0
SCALAR_REGRESSION_TOL = 0.02

SCALAR_CONTRACTS: dict[str, tuple[Literal["higher", "lower"], float]] = {
    # Assets
    "biome_contrast_de": ("higher", 0.12),
    "p25_de": ("higher", 0.06),
    "l_span": ("higher", 0.16),
    "mass_retention": ("higher", 0.70),
    "largest_cc_ratio": ("higher", 0.85),
    "confetti_noise": ("lower", 0.62),
    "vfill3d_core": ("lower", 0.88),
    # VFX
    "loop_seam_ratio": ("lower", 0.08),
    "speckle": ("lower", 0.08),
    "gap28": ("lower", 0.05),
}

_VALID_ASSET_KINDS = frozenset({"asset", "vfx"})
_SPECK_KINDS = frozenset({"burst", "smoke", "debris", "trail"})
_MAX_CLIP_REPAIR_STEPS = 8


# ---------------------------------------------------------------------------
# Serialization & exception-safe atomic I/O helpers
# ---------------------------------------------------------------------------


def _now_utc_iso() -> str:
    return _dt.datetime.now(tz=_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _json_safe(obj: Any) -> Any:
    if obj is None or isinstance(obj, (bool, str, int)):
        return obj
    if isinstance(obj, float):
        return obj if math.isfinite(obj) else 0.0
    if isinstance(obj, np.bool_):
        return bool(obj)
    if isinstance(obj, np.integer):
        return int(obj)
    if isinstance(obj, np.floating):
        v = float(obj)
        return v if math.isfinite(v) else 0.0
    if isinstance(obj, np.ndarray):
        return _json_safe(obj.tolist())
    if isinstance(obj, Path):
        return str(obj)
    if isinstance(obj, (list, tuple)):
        return [_json_safe(x) for x in obj]
    if isinstance(obj, dict):
        return {str(k): _json_safe(v) for k, v in obj.items()}
    return str(obj)


def _canonical_json_bytes(payload: dict[str, Any]) -> bytes:
    return (
        json.dumps(_json_safe(payload), indent=2, ensure_ascii=False, sort_keys=True) + "\n"
    ).encode("utf-8")


def _atomic_write_bytes(path: Path, data: bytes) -> None:
    """Atomically write bytes with exception-safe fd/tmp cleanup (zero ResourceWarning)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{path.name}.",
        suffix=".tmp",
        dir=str(path.parent),
    )
    fh = None
    try:
        fh = os.fdopen(fd, "wb")
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    try:
        with fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _atomic_write_json(path: Path, payload: dict[str, Any]) -> bytes:
    raw = _canonical_json_bytes(payload)
    _atomic_write_bytes(path, raw)
    return raw


def _sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _is_finite_num(val: Any) -> bool:
    if isinstance(val, bool) or not isinstance(val, (int, float)):
        return False
    return math.isfinite(float(val))


def _is_vfx_spec(spec: dict[str, Any]) -> bool:
    schema = str(spec.get("schema") or "").strip().lower()
    if schema == "vsvfx/1":
        return True
    return ("nodes" in spec or "loop_period_s" in spec or "game_feel" in spec) and (
        "parts" not in spec
    )


def _is_ply_spec(spec: dict[str, Any]) -> bool:
    schema = str(spec.get("schema") or "").strip().lower()
    return schema.startswith("vsply/")


def _extract_diag_messages(items: Any) -> list[str]:
    out: list[str] = []
    if not isinstance(items, list):
        return out
    for it in items:
        if isinstance(it, str):
            s = it.strip()
            if s:
                out.append(s)
        elif isinstance(it, dict):
            msg = str(it.get("message") or it.get("repair_hint") or it.get("code") or "").strip()
            if msg:
                out.append(msg)
    return out


# ---------------------------------------------------------------------------
# HeadlessCraftSession
# ---------------------------------------------------------------------------


class HeadlessCraftSession:
    """Bounded, recovery-ready closed-loop craft session with Threshold-Guarded Directional Latch."""

    def __init__(
        self,
        out_dir: str | Path,
        *,
        session_id: str | None = None,
        asset_kind: str = "asset",
        biome: str = "temperate",
        role: str = "any",
        max_iters: int = MAX_ALLOWED_ITERS,
        target_score: float = DEFAULT_TARGET_SCORE,
    ) -> None:
        kind_l = str(asset_kind or "asset").strip().lower()
        if kind_l not in _VALID_ASSET_KINDS:
            raise ValueError(
                f"Invalid asset_kind {asset_kind!r}; expected one of {sorted(_VALID_ASSET_KINDS)}"
            )
        clamped_iters = max(1, min(MAX_ALLOWED_ITERS, int(max_iters)))
        if not _is_finite_num(target_score):
            raise ValueError(f"target_score must be finite, got {target_score!r}")

        self.out_dir = Path(out_dir)
        self.out_dir.mkdir(parents=True, exist_ok=True)
        self.ledger_path = self.out_dir / "session_ledger.json"

        self.session_id = str(session_id or f"craft_{uuid.uuid4().hex[:12]}")
        self.asset_kind = kind_l
        self.biome = str(biome or "temperate").strip().lower()
        self.role = str(role or "any").strip().lower()
        self.max_iters = clamped_iters
        self.target_score = float(target_score)

        self._eval_seq: int = 0
        self._best_iter: int | None = None
        self._best_score: float | None = None
        self._best_rank: tuple[int, int, float, int] | None = None
        self._best_spec_path: str | None = None
        self._best_spec_sha256: str | None = None
        self._best_strip_path: str | None = None
        self._best_hard_gates: dict[str, bool] = {}
        self._best_scalars: dict[str, float] = {}
        self._converged: bool = False
        self._stop_reason: str = "continue"
        self._next_hints: list[str] = []
        self._iterations: list[dict[str, Any]] = []
        self._events: list[dict[str, Any]] = []

        self._persist_ledger()

    def _remaining_iters(self) -> int:
        return max(0, self.max_iters - len(self._iterations))

    def _build_ledger_payload(self) -> dict[str, Any]:
        return {
            "schema": SESSION_SCHEMA,
            "session_id": self.session_id,
            "asset_kind": self.asset_kind,
            "biome": self.biome,
            "role": self.role,
            "max_iters": self.max_iters,
            "target_score": self.target_score,
            "eval_seq": self._eval_seq,
            "best_iter": self._best_iter,
            "best_score": self._best_score,
            "best_rank": list(self._best_rank) if self._best_rank is not None else None,
            "best_spec_path": self._best_spec_path,
            "best_spec_sha256": self._best_spec_sha256,
            "best_strip_path": self._best_strip_path,
            "best_hard_gates": dict(self._best_hard_gates),
            "best_scalars": dict(self._best_scalars),
            "converged": self._converged,
            "stop_reason": self._stop_reason,
            "remaining_iters": self._remaining_iters(),
            "next_hints": list(self._next_hints[:3]),
            "iterations": copy.deepcopy(self._iterations),
            "events": copy.deepcopy(self._events),
        }

    def _persist_ledger(self) -> None:
        _atomic_write_json(self.ledger_path, self._build_ledger_payload())

    def get_ledger(self) -> dict[str, Any]:
        """Return a deep copy of the current `vscraftsession/1` ledger."""
        return copy.deepcopy(self._build_ledger_payload())

    @classmethod
    def load(cls, ledger_path: str | Path) -> "HeadlessCraftSession":
        """Losslessly reload a `HeadlessCraftSession` from `session_ledger.json`."""
        lp = Path(ledger_path)
        raw_bytes = lp.read_bytes()
        data = json.loads(raw_bytes.decode("utf-8"))
        if not isinstance(data, dict) or data.get("schema") != SESSION_SCHEMA:
            raise ValueError(
                f"Invalid session ledger schema at {lp}: expected {SESSION_SCHEMA!r}"
            )

        inst = cls.__new__(cls)
        inst.out_dir = lp.parent
        inst.ledger_path = lp
        inst.session_id = str(data["session_id"])
        kind_l = str(data.get("asset_kind", "asset")).strip().lower()
        if kind_l not in _VALID_ASSET_KINDS:
            raise ValueError(f"Invalid asset_kind in ledger: {kind_l!r}")
        inst.asset_kind = kind_l
        inst.biome = str(data.get("biome", "temperate")).strip().lower()
        inst.role = str(data.get("role", "any")).strip().lower()
        inst.max_iters = max(1, min(MAX_ALLOWED_ITERS, int(data.get("max_iters", MAX_ALLOWED_ITERS))))
        inst.target_score = float(data.get("target_score", DEFAULT_TARGET_SCORE))
        inst._eval_seq = max(0, int(data.get("eval_seq", 0)))
        inst._best_iter = int(data["best_iter"]) if data.get("best_iter") is not None else None
        inst._best_score = float(data["best_score"]) if data.get("best_score") is not None else None
        raw_rank = data.get("best_rank")
        if isinstance(raw_rank, (list, tuple)) and len(raw_rank) == 4:
            inst._best_rank = (
                int(raw_rank[0]),
                int(raw_rank[1]),
                float(raw_rank[2]),
                int(raw_rank[3]),
            )
        else:
            inst._best_rank = None
        inst._best_spec_path = str(data["best_spec_path"]) if data.get("best_spec_path") else None
        inst._best_spec_sha256 = (
            str(data["best_spec_sha256"]) if data.get("best_spec_sha256") else None
        )
        inst._best_strip_path = (
            str(data["best_strip_path"]) if data.get("best_strip_path") else None
        )
        inst._best_hard_gates = {
            str(k): bool(v) for k, v in (data.get("best_hard_gates") or {}).items()
        }
        inst._best_scalars = {
            str(k): float(v)
            for k, v in (data.get("best_scalars") or {}).items()
            if _is_finite_num(v)
        }
        inst._converged = bool(data.get("converged", False))
        inst._stop_reason = str(data.get("stop_reason", "continue"))
        inst._next_hints = [str(x) for x in (data.get("next_hints") or [])][:3]
        inst._iterations = copy.deepcopy(list(data.get("iterations") or []))
        inst._events = copy.deepcopy(list(data.get("events") or []))
        return inst

    # ------------------------------------------------------------------
    # Spec evaluation
    # ------------------------------------------------------------------

    def evaluate_spec(self, spec: dict[str, Any] | str | Path) -> dict[str, Any]:
        """Evaluate an asset or VFX spec into a normalized result dict under `out_dir/eval_<n>/`."""
        self._eval_seq += 1
        eval_dir = self.out_dir / f"eval_{self._eval_seq}"
        eval_dir.mkdir(parents=True, exist_ok=True)
        self._persist_ledger()

        base_dir: Path | None = None
        spec_dict: dict[str, Any]
        if isinstance(spec, (str, Path)):
            sp = Path(spec)
            base_dir = sp.parent
            try:
                with sp.open("r", encoding="utf-8") as fh:
                    loaded = json.load(fh)
            except (OSError, ValueError) as exc:
                return self._eval_error_result(f"Failed to load spec from {sp}: {exc}")
            if not isinstance(loaded, dict):
                return self._eval_error_result(f"Spec at {sp} must be a JSON object.")
            spec_dict = loaded
        elif isinstance(spec, dict):
            spec_dict = copy.deepcopy(spec)
        else:
            return self._eval_error_result(
                f"spec must be a dict or Path, got {type(spec).__name__}."
            )

        if self.asset_kind == "vfx":
            return self._evaluate_vfx(spec_dict, eval_dir)
        return self._evaluate_asset(spec_dict, eval_dir, base_dir=base_dir)

    def _eval_error_result(self, message: str) -> dict[str, Any]:
        if self.asset_kind == "vfx":
            gates = {
                "compile_ok": False,
                "clip_ok": False,
                "climax_nonempty_ok": False,
                "end_empty_ok": False,
            }
        else:
            gates = {
                "compile_ok": False,
                "validate_ok": False,
                "gameplay_1x_ok": False,
                "value_hierarchy_ok": False,
                "silhouette_ok": False,
                "biome_contrast_ok": False,
            }
        return {
            "ok": False,
            "compile_ok": False,
            "score": 0.0,
            "warn_count": 0,
            "hard_gates": gates,
            "scalars": {},
            "diagnostics": [message],
            "strip_path": None,
            "raw_report": {"ok": False, "error": message},
        }

    def _evaluate_asset(
        self,
        spec_dict: dict[str, Any],
        eval_dir: Path,
        *,
        base_dir: Path | None,
    ) -> dict[str, Any]:
        is_ply = _is_ply_spec(spec_dict)
        try:
            if is_ply:
                bundle = engine_ply.compile_ply_spec(spec_dict, strict=True)
            else:
                bundle = engine_csg.compile_csg_spec(spec_dict, strict=True, base_dir=base_dir)
        except Exception as exc:
            return self._eval_error_result(f"Compile failed: {exc}")

        val_comp = bundle.get("validation") or {}
        if not bool(val_comp.get("ok", True)):
            errs = val_comp.get("errors") or ["Compile validation failed."]
            return self._eval_error_result("; ".join(str(e) for e in errs[:3]))

        aid = str(bundle.get("asset_id") or spec_dict.get("asset_id") or "asset")
        safe_aid = "".join(c if (c.isalnum() or c in "_-") else "_" for c in aid).strip("_-") or "asset"
        vsvox_path = eval_dir / f"{safe_aid}.vsvox"
        try:
            vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(bundle)
            _atomic_write_bytes(vsvox_path, vsvox_bytes)
        except Exception as exc:
            return self._eval_error_result(f"VSVOX encode failed: {exc}")

        eff_role = self.role
        if eff_role == "any" and isinstance(spec_dict.get("role"), str) and spec_dict["role"].strip():
            eff_role = spec_dict["role"].strip().lower()

        val_report: dict[str, Any] = {}
        try:
            val_report = engine_roster.validate_vsvox_file(vsvox_path, role=eff_role)
        except Exception as exc:
            val_report = {"ok": False, "errors": [str(exc)], "warnings": []}

        strip_path: str | None = None
        lr_res: dict[str, Any] = {}
        try:
            lr_res = engine_iref.render_look_round_strip(
                spec_dict,
                eval_dir,
                asset_id=safe_aid,
                compiled_bundle=bundle,
            )
            if lr_res.get("strip_path"):
                strip_path = str(lr_res["strip_path"])
        except Exception:
            strip_path = None

        try:
            aes = engine_aes.audit_asset_aesthetics(
                spec_dict,
                biome=self.biome,
                role=self.role,
                compiled_bundle=bundle,
            )
        except Exception as exc:
            return self._eval_error_result(f"Aesthetic audit failed: {exc}")

        g1x = aes.get("gameplay_1x_legibility") or {}
        vh = aes.get("value_hierarchy") or {}
        sil = aes.get("silhouette_complexity") or {}
        bc = aes.get("biome_contrast_de") or {}

        hard_gates = {
            "compile_ok": True,
            "validate_ok": bool(val_report.get("ok", False)),
            "gameplay_1x_ok": bool(g1x.get("gameplay_1x_ok", False)),
            "value_hierarchy_ok": bool(vh.get("value_hierarchy_ok", False)),
            "silhouette_ok": bool(sil.get("silhouette_ok", False)),
            "biome_contrast_ok": bool(bc.get("biome_contrast_ok", False)),
        }

        scalars: dict[str, float] = {}
        scalar_map = {
            "biome_contrast_de": bc.get("weighted_de"),
            "p25_de": bc.get("p25_de"),
            "l_span": vh.get("l_span"),
            "mass_retention": g1x.get("mass_retention"),
            "largest_cc_ratio": g1x.get("largest_cc_ratio"),
            "confetti_noise": vh.get("confetti_ratio"),
            "vfill3d_core": sil.get("vfill3d_core"),
        }
        for sk, sv in scalar_map.items():
            if _is_finite_num(sv):
                scalars[sk] = round(float(sv), 6)

        warnings_seen: list[str] = []
        for src_w in (
            _extract_diag_messages(val_comp.get("warnings")),
            _extract_diag_messages(val_report.get("warnings")),
            _extract_diag_messages(aes.get("warnings")),
        ):
            for w in src_w:
                if w not in warnings_seen:
                    warnings_seen.append(w)

        diagnostics: list[str] = []
        for src_d in (
            _extract_diag_messages(aes.get("repair_hints")),
            _extract_diag_messages(val_report.get("errors")),
            warnings_seen,
        ):
            for d in src_d:
                if d not in diagnostics:
                    diagnostics.append(d)

        score = round(float(aes.get("aesthetic_score", 0.0)), 4)
        ok = all(hard_gates.values())
        return {
            "ok": ok,
            "compile_ok": True,
            "score": score,
            "warn_count": len(warnings_seen),
            "hard_gates": hard_gates,
            "scalars": scalars,
            "diagnostics": diagnostics,
            "strip_path": strip_path,
            "raw_report": {
                "validation": val_report,
                "aesthetic": aes,
                "look_round": {"strip_path": strip_path, "audit_path": lr_res.get("audit_path")},
            },
        }

    def _evaluate_vfx(self, spec_dict: dict[str, Any], eval_dir: Path) -> dict[str, Any]:
        compiled, report = engine_vfx.compile_vfx_tree(spec_dict)
        if not bool(report.get("ok", False)) or compiled is None:
            errs = report.get("errors") or ["VFX compile failed."]
            is_loop_hint = bool(spec_dict.get("loop", False))
            gates = {
                "compile_ok": False,
                "clip_ok": False,
                "climax_nonempty_ok": False,
                ("loop_seam_ok" if is_loop_hint else "end_empty_ok"): False,
            }
            return {
                "ok": False,
                "compile_ok": False,
                "score": 0.0,
                "warn_count": len(report.get("warnings") or []),
                "hard_gates": gates,
                "scalars": {},
                "diagnostics": [str(e) for e in errs],
                "strip_path": None,
                "raw_report": {"compile": report, "visual_qa": None},
            }

        qa = engine_vfx.audit_vfx_visual_qa(compiled, cell_px=64)
        strip_path: str | None = None
        try:
            s_res = engine_vfx.render_vfx_contact_strip(compiled, eval_dir / "vfx_strip.png")
            strip_path = str(s_res.get("strip_path")) if s_res.get("strip_path") else None
        except Exception:
            strip_path = None

        degraded = bool(report.get("degraded", False))
        compile_clean = 20.0 - 10.0 * float(int(degraded))
        clip_ok = bool(qa.get("clip_ok", False))
        climax_ok = bool(qa.get("climax_nonempty_ok", False))
        is_loop = qa.get("end_empty_ok") is None
        tail_or_seam_ok = bool(qa.get("loop_seam_ok", False)) if is_loop else bool(qa.get("end_empty_ok", False))

        unique_colors: set[str] = set()
        for node in compiled.get("nodes") or []:
            for hex_c in node.get("ramp") or []:
                if isinstance(hex_c, str) and hex_c.strip():
                    unique_colors.add(hex_c.strip().lower())
        palette_richness = min(10.0, 2.5 * float(len(unique_colors)))

        score = round(
            max(
                0.0,
                min(
                    100.0,
                    compile_clean
                    + (25.0 if clip_ok else 0.0)
                    + (20.0 if climax_ok else 0.0)
                    + (25.0 if tail_or_seam_ok else 0.0)
                    + palette_richness,
                ),
            ),
            4,
        )

        hard_gates: dict[str, bool] = {
            "compile_ok": True,
            "clip_ok": clip_ok,
            "climax_nonempty_ok": climax_ok,
        }
        if is_loop:
            hard_gates["loop_seam_ok"] = tail_or_seam_ok
        else:
            hard_gates["end_empty_ok"] = tail_or_seam_ok

        scalars: dict[str, float] = {}
        if is_loop and _is_finite_num(qa.get("loop_seam_ratio")):
            scalars["loop_seam_ratio"] = round(float(qa["loop_seam_ratio"]), 6)
        for opt_k in ("speckle", "gap28"):
            if opt_k in qa and _is_finite_num(qa.get(opt_k)):
                scalars[opt_k] = round(float(qa[opt_k]), 6)

        warnings_seen = _extract_diag_messages(report.get("warnings"))
        diagnostics: list[str] = list(warnings_seen)
        if not clip_ok:
            diagnostics.append("VFX silhouette clips frame border; reduce radius/speed/gravity/rise/offset.")
        if not climax_ok:
            diagnostics.append("VFX climax frame is empty; check node counts and envelope alpha.")
        if is_loop and not tail_or_seam_ok:
            diagnostics.append("VFX loop seam exceeds threshold; smooth loop cycle transition.")
        if (not is_loop) and (not tail_or_seam_ok):
            diagnostics.append("VFX tail does not fade cleanly before end; extend dissipate_s >= sustain_s/0.80.")
        if degraded:
            for sn in _extract_diag_messages(report.get("schema_notes")):
                if sn not in diagnostics:
                    diagnostics.append(sn)

        ok = all(hard_gates.values())
        return {
            "ok": ok,
            "compile_ok": True,
            "score": score,
            "warn_count": len(warnings_seen),
            "hard_gates": hard_gates,
            "scalars": scalars,
            "diagnostics": diagnostics,
            "strip_path": strip_path,
            "raw_report": {"compile": report, "visual_qa": qa},
        }

    # ------------------------------------------------------------------
    # Threshold-Guarded Directional Latch & iteration recording
    # ------------------------------------------------------------------

    def _evaluate_latch(
        self,
        cur_hard_gates: dict[str, bool],
        cur_scalars: dict[str, float],
    ) -> tuple[list[str], list[str]]:
        regressions: list[str] = []
        tradeoff_notes: list[str] = []
        if self._best_iter is None:
            return regressions, tradeoff_notes

        # Hard gates: any True -> False blocks acceptance
        for gk, best_v in self._best_hard_gates.items():
            if best_v is True and not bool(cur_hard_gates.get(gk, False)):
                regressions.append(f"Hard gate regressed: {gk} (True -> False)")

        # Directional scalar contracts
        for sk, (direction, threshold) in SCALAR_CONTRACTS.items():
            if sk not in self._best_scalars or sk not in cur_scalars:
                continue
            bv = float(self._best_scalars[sk])
            cv = float(cur_scalars[sk])
            if direction == "higher":
                best_pass = bv >= threshold
                cur_pass = cv >= threshold
                if best_pass and not cur_pass:
                    regressions.append(
                        f"Scalar crossed failing threshold: {sk} ({bv:.4f} -> {cv:.4f}, min {threshold:.4f})"
                    )
                elif (not best_pass) and (cv < bv - SCALAR_REGRESSION_TOL):
                    regressions.append(
                        f"Failing scalar worsened: {sk} ({bv:.4f} -> {cv:.4f}, tol {SCALAR_REGRESSION_TOL})"
                    )
                elif best_pass and cur_pass and cv < bv - 1e-9:
                    tradeoff_notes.append(
                        f"{sk}: {bv:.4f} -> {cv:.4f} (still >= {threshold:.4f})"
                    )
            else:
                best_pass = bv <= threshold
                cur_pass = cv <= threshold
                if best_pass and not cur_pass:
                    regressions.append(
                        f"Scalar crossed failing threshold: {sk} ({bv:.4f} -> {cv:.4f}, max {threshold:.4f})"
                    )
                elif (not best_pass) and (cv > bv + SCALAR_REGRESSION_TOL):
                    regressions.append(
                        f"Failing scalar worsened: {sk} ({bv:.4f} -> {cv:.4f}, tol {SCALAR_REGRESSION_TOL})"
                    )
                elif best_pass and cur_pass and cv > bv + 1e-9:
                    tradeoff_notes.append(
                        f"{sk}: {bv:.4f} -> {cv:.4f} (still <= {threshold:.4f})"
                    )

        return regressions, tradeoff_notes

    def record_iteration(
        self,
        spec: dict[str, Any],
        eval_result: dict[str, Any],
        *,
        note: str = "",
    ) -> dict[str, Any]:
        """Record one evaluated iteration under the Threshold-Guarded Directional Latch."""
        if len(self._iterations) >= self.max_iters:
            return {
                "status": "budget_exhausted",
                "iter": len(self._iterations),
                "accepted": False,
                "regressions": [],
                "tradeoff_notes": [],
                "best_iter": self._best_iter,
                "best_score": self._best_score,
                "converged": self._converged,
                "stop_reason": self._stop_reason,
                "remaining_iters": 0,
                "next_hints": list(self._next_hints[:3]),
            }

        if not isinstance(spec, dict):
            raise ValueError(f"spec must be a dict, got {type(spec).__name__}")
        if not isinstance(eval_result, dict):
            raise ValueError(f"eval_result must be a dict, got {type(eval_result).__name__}")

        compile_ok = bool(eval_result.get("compile_ok", False))
        score = float(eval_result.get("score", 0.0)) if _is_finite_num(eval_result.get("score", 0.0)) else 0.0
        warn_count = max(0, int(eval_result.get("warn_count", 0)))
        cur_hard_gates = {
            str(k): bool(v) for k, v in (eval_result.get("hard_gates") or {}).items()
        }
        cur_scalars = {
            str(k): round(float(v), 6)
            for k, v in (eval_result.get("scalars") or {}).items()
            if _is_finite_num(v)
        }
        diagnostics = [str(d) for d in (eval_result.get("diagnostics") or []) if str(d).strip()]
        strip_path = str(eval_result["strip_path"]) if eval_result.get("strip_path") else None

        iter_num = len(self._iterations) + 1
        passed_hard_gates = sum(1 for v in cur_hard_gates.values() if v)
        cur_rank = (int(compile_ok), passed_hard_gates, round(score, 4), -warn_count)

        regressions, tradeoff_notes = self._evaluate_latch(cur_hard_gates, cur_scalars)
        accepted = (
            (len(regressions) == 0)
            and compile_ok
            and (self._best_iter is None or self._best_rank is None or cur_rank > self._best_rank)
        )

        rejection_reason: str | None = None
        if not accepted:
            if not compile_ok:
                rejection_reason = "compile_failed"
            elif regressions:
                rejection_reason = "; ".join(regressions[:3])
            else:
                rejection_reason = (
                    f"rank {list(cur_rank)} did not improve over best_rank "
                    f"{list(self._best_rank) if self._best_rank is not None else None}"
                )

        # Diff vs previous best before updating best_*
        diff_from_best: dict[str, Any] | None = None
        if self._best_iter is not None:
            gate_deltas = {
                k: [bool(self._best_hard_gates.get(k, False)), bool(cur_hard_gates.get(k, False))]
                for k in sorted(set(self._best_hard_gates) | set(cur_hard_gates))
                if bool(self._best_hard_gates.get(k, False)) != bool(cur_hard_gates.get(k, False))
            }
            scalar_deltas = {
                k: round(float(cur_scalars[k]) - float(self._best_scalars[k]), 6)
                for k in sorted(set(self._best_scalars) & set(cur_scalars))
                if abs(float(cur_scalars[k]) - float(self._best_scalars[k])) > 1e-9
            }
            diff_from_best = {
                "score_delta": round(score - float(self._best_score or 0.0), 4),
                "warn_delta": warn_count - (-(self._best_rank[3]) if self._best_rank else 0),
                "gate_deltas": gate_deltas,
                "scalar_deltas": scalar_deltas,
            }

        # Snapshot spec atomically
        iter_dir = self.out_dir / f"iter_{iter_num}"
        iter_spec_path = iter_dir / "spec.json"
        spec_bytes = _atomic_write_json(iter_spec_path, spec)
        spec_sha = _sha256_hex(spec_bytes)

        if accepted:
            best_spec_file = self.out_dir / "best_spec.json"
            _atomic_write_bytes(best_spec_file, spec_bytes)
            self._best_iter = iter_num
            self._best_score = round(score, 4)
            self._best_rank = cur_rank
            self._best_spec_path = str(best_spec_file)
            self._best_spec_sha256 = spec_sha
            self._best_strip_path = strip_path
            self._best_hard_gates = dict(cur_hard_gates)
            self._best_scalars = dict(cur_scalars)

        failed_gates = [k for k, v in cur_hard_gates.items() if not v]
        status = "accepted" if accepted else "rejected"
        self._iterations.append(
            {
                "iter": iter_num,
                "status": status,
                "accepted": accepted,
                "score": round(score, 4),
                "warn_count": warn_count,
                "spec_path": str(iter_spec_path),
                "strip_path": strip_path,
                "note": str(note or ""),
                "hard_gates": dict(cur_hard_gates),
                "failed_gates": failed_gates,
                "regressions": list(regressions),
                "tradeoff_notes": list(tradeoff_notes),
                "diff_from_best": diff_from_best,
                "rejection_reason": rejection_reason,
            }
        )

        remaining = self._remaining_iters()
        self._converged = (
            bool(self._best_hard_gates)
            and all(bool(v) for v in self._best_hard_gates.values())
            and (self._best_score is not None and self._best_score >= self.target_score)
        )
        if self._converged:
            self._stop_reason = "converged"
        elif remaining == 0:
            self._stop_reason = "max_iters_reached"
        else:
            self._stop_reason = "continue"

        hints: list[str] = []
        for h in regressions + diagnostics:
            hs = str(h).strip()
            if hs and hs not in hints:
                hints.append(hs)
            if len(hints) >= 3:
                break
        self._next_hints = hints

        self._persist_ledger()
        return {
            "status": status,
            "iter": iter_num,
            "accepted": accepted,
            "regressions": list(regressions),
            "tradeoff_notes": list(tradeoff_notes),
            "best_iter": self._best_iter,
            "best_score": self._best_score,
            "converged": self._converged,
            "stop_reason": self._stop_reason,
            "remaining_iters": remaining,
            "next_hints": list(self._next_hints[:3]),
        }

    # ------------------------------------------------------------------
    # Verified rollback (post-cap safe, logs ONLY in events[])
    # ------------------------------------------------------------------

    @staticmethod
    def _load_verified_spec_bytes(path_str: str | None, expected_sha: str) -> tuple[dict[str, Any], bytes] | None:
        if not path_str:
            return None
        p = Path(path_str)
        try:
            raw = p.read_bytes()
        except OSError:
            return None
        if _sha256_hex(raw) != expected_sha:
            return None
        try:
            obj = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            return None
        if not isinstance(obj, dict):
            return None
        return obj, raw

    def rollback_to_best(self) -> dict[str, Any]:
        """Return verified best spec; recovers from `iter_<k>/spec.json` if `best_spec.json` is damaged.

        Callable repeatedly and even after `max_iters_reached` or `converged`.
        Logs ONLY in `events[]` and raises `RuntimeError` BEFORE logging if unrecoverable.
        """
        if self._best_iter is None or not self._best_spec_sha256:
            raise RuntimeError("No accepted best iteration available for rollback.")

        expected_sha = self._best_spec_sha256
        primary_path = self._best_spec_path or str(self.out_dir / "best_spec.json")
        loaded = self._load_verified_spec_bytes(primary_path, expected_sha)
        recovered = False

        if loaded is None:
            idx = self._best_iter - 1
            if 0 <= idx < len(self._iterations):
                fallback_path = self._iterations[idx].get("spec_path")
                loaded = self._load_verified_spec_bytes(
                    str(fallback_path) if fallback_path else None,
                    expected_sha,
                )
                if loaded is not None:
                    recovered = True
                    best_dest = self.out_dir / "best_spec.json"
                    _atomic_write_bytes(best_dest, loaded[1])
                    self._best_spec_path = str(best_dest)

        if loaded is None:
            raise RuntimeError(
                f"Failed to verify best spec (best_iter={self._best_iter}, sha256={expected_sha}): "
                "both best_spec.json and iter snapshot are missing, corrupt, or hash-mismatched."
            )

        spec_obj = loaded[0]
        self._events.append(
            {
                "type": "rollback_to_best",
                "best_iter": self._best_iter,
                "recovered_from_iter_snapshot": recovered,
                "sha256": expected_sha,
                "timestamp_utc": _now_utc_iso(),
            }
        )
        self._persist_ledger()
        return copy.deepcopy(spec_obj)


# ---------------------------------------------------------------------------
# Deterministic numerical/structural auto-repair
# ---------------------------------------------------------------------------


def _patch_entry(op: str, path: str, before: Any, after: Any, reason: str) -> dict[str, Any]:
    return {
        "op": op,
        "path": path,
        "before": copy.deepcopy(before),
        "after": copy.deepcopy(after),
        "reason": reason,
    }


def _compute_part_world_min_z(
    parts: list[Any],
    canonical_dz: float,
) -> tuple[float | None, list[str]]:
    """Return `(min_ground_world_z, sorted_ground_root_part_ids)` across layer-0 voxels."""
    n = len(parts)
    if n == 0:
        return None, []

    can_dz = max(1e-6, float(canonical_dz))
    wpos: list[tuple[float, float, float]] = [(0.0, 0.0, 0.0)] * n
    wyaw: list[float] = [0.0] * n
    done = [False] * n
    visiting = [False] * n

    def _resolve(idx: int) -> None:
        if done[idx] or visiting[idx]:
            return
        visiting[idx] = True
        cp = parts[idx]
        par = int(getattr(cp, "parent_idx", -1))
        ax, ay, az = getattr(cp, "attach_xyz", (0.0, 0.0, 0.0))
        byaw = float(getattr(cp, "base_yaw_deg", 0.0))
        az_phys = float(az) * can_dz
        if 0 <= par < n and par != idx:
            _resolve(par)
            rad = math.radians(wyaw[par])
            c, s = math.cos(rad), math.sin(rad)
            wpos[idx] = (
                wpos[par][0] + float(ax) * c - float(ay) * s,
                wpos[par][1] + float(ax) * s + float(ay) * c,
                wpos[par][2] + az_phys,
            )
            wyaw[idx] = wyaw[par] + byaw
        else:
            wpos[idx] = (float(ax), float(ay), az_phys)
            wyaw[idx] = byaw
        visiting[idx] = False
        done[idx] = True

    for i in range(n):
        _resolve(i)

    min_gz: float | None = None
    ground_root_ids: list[str] = []
    seen_roots: set[str] = set()

    for i, cp in enumerate(parts):
        if int(getattr(cp, "caster_layer_default", 0)) != 0:
            continue
        occ = np.asarray(getattr(cp, "occ"), dtype=bool)
        if not occ.any():
            continue
        zs, _ys, _xs = np.nonzero(occ)
        pz = float(getattr(cp, "pivot_xyz", (0.0, 0.0, 0.0))[2])
        part_min_z = float(wpos[i][2]) + (float(zs.min()) - pz) * can_dz
        if min_gz is None or part_min_z < min_gz:
            min_gz = part_min_z

        # Walk up to true root ancestor (handles layer-1 root owning layer-0 children
        # and never mistakes a child turret override missing parent_id for a root).
        r = i
        hops = 0
        while hops < n:
            par = int(getattr(parts[r], "parent_idx", -1))
            if 0 <= par < n and par != r:
                r = par
                hops += 1
            else:
                break
        r_pid = str(getattr(parts[r], "part_id", f"part_{r}"))
        if r_pid not in seen_roots:
            seen_roots.add(r_pid)
            ground_root_ids.append(r_pid)

    return min_gz, ground_root_ids


def _diag_code_set(diags: list[dict[str, Any]], code: str) -> set[tuple[str, str]]:
    out: set[tuple[str, str]] = set()
    for d in diags:
        if d.get("code") == code:
            out.add((str(d.get("part_id") or ""), str(d.get("other_part_id") or "")))
    return out


def _repair_asset_spec(
    original: dict[str, Any],
    *,
    role: str,
    base_dir: str | Path | None,
) -> dict[str, Any]:
    working = copy.deepcopy(original)
    schema = str(working.get("schema") or "vscsg/2")
    is_ply = _is_ply_spec(working)

    try:
        if is_ply:
            resolved_spec = copy.deepcopy(working)
            bundle = engine_ply.compile_ply_spec(working, strict=True)
        else:
            resolved_spec, _origins = engine_kits.resolve_spec_inheritance(working, base_dir=base_dir)
            bundle = engine_csg.compile_csg_spec(working, strict=True, base_dir=base_dir)
    except Exception:
        return {
            "ok": False,
            "schema": schema,
            "changed": False,
            "before_ok": False,
            "after_ok": False,
            "repaired_spec": original,
            "patch_log": [],
        }

    parts = bundle.get("parts") or []
    can_dz = float(bundle.get("canonical_dz", 1.0))
    effective_role = role if role != "any" else str(resolved_spec.get("role") or "any")

    before_diags = engine_ply.audit_rig_geometry(parts, canonical_dz=can_dz, role=effective_role)
    before_codes = {str(d.get("code")) for d in before_diags}
    before_ok = "GROUND_Z_DETACHED" not in before_codes

    if before_ok or effective_role.strip().lower() == "aircraft":
        return {
            "ok": before_ok,
            "schema": schema,
            "changed": False,
            "before_ok": before_ok,
            "after_ok": before_ok,
            "repaired_spec": working,
            "patch_log": [],
        }

    min_gz, ground_root_ids = _compute_part_world_min_z(parts, can_dz)
    if min_gz is None or not ground_root_ids:
        return {
            "ok": False,
            "schema": schema,
            "changed": False,
            "before_ok": False,
            "after_ok": False,
            "repaired_spec": working,
            "patch_log": [],
        }

    dz_local = -min_gz / max(1e-6, can_dz)
    if abs(dz_local) < 1e-6:
        return {
            "ok": before_ok,
            "schema": schema,
            "changed": False,
            "before_ok": before_ok,
            "after_ok": before_ok,
            "repaired_spec": working,
            "patch_log": [],
        }

    part_by_id = {str(getattr(cp, "part_id", "")): cp for cp in parts}
    raw_parts = working.get("parts")
    if not isinstance(raw_parts, list):
        raw_parts = []
        working["parts"] = raw_parts
    raw_idx_by_id = {
        str(p.get("id", "")).strip(): i
        for i, p in enumerate(raw_parts)
        if isinstance(p, dict) and p.get("id")
    }

    patch_log: list[dict[str, Any]] = []
    for root_pid in ground_root_ids:
        cp = part_by_id.get(root_pid)
        if cp is None:
            continue
        ax, ay, az = [float(v) for v in getattr(cp, "attach_xyz", (0.0, 0.0, 0.0))]
        if root_pid in raw_idx_by_id:
            r_idx = raw_idx_by_id[root_pid]
            raw_p = raw_parts[r_idx]
            cur_att = raw_p.get("attach_xyz")
            if cur_att is None:
                new_att = [round(ax, 4), round(ay, 4), round(az + dz_local, 4)]
                raw_p["attach_xyz"] = new_att
                patch_log.append(
                    _patch_entry(
                        "add",
                        f"/parts/{r_idx}/attach_xyz",
                        None,
                        new_att,
                        f"Ground root '{root_pid}' to Z=0 (min_world_z={min_gz:.3f}, dz_local={dz_local:.4f})",
                    )
                )
            else:
                old_z = float(cur_att[2])
                new_z = round(old_z + dz_local, 4)
                raw_p["attach_xyz"] = [float(cur_att[0]), float(cur_att[1]), new_z]
                patch_log.append(
                    _patch_entry(
                        "replace",
                        f"/parts/{r_idx}/attach_xyz/2",
                        old_z,
                        new_z,
                        f"Ground root '{root_pid}' to Z=0 (min_world_z={min_gz:.3f}, dz_local={dz_local:.4f})",
                    )
                )
        else:
            # Inherited root via "extends": append minimal override without flattening "extends".
            new_att = [round(ax, 4), round(ay, 4), round(az + dz_local, 4)]
            override = {"id": root_pid, "attach_xyz": new_att}
            raw_parts.append(override)
            raw_idx_by_id[root_pid] = len(raw_parts) - 1
            patch_log.append(
                _patch_entry(
                    "add",
                    "/parts/-",
                    None,
                    override,
                    f"Ground inherited root '{root_pid}' to Z=0 without flattening extends "
                    f"(min_world_z={min_gz:.3f}, dz_local={dz_local:.4f})",
                )
            )

    if not patch_log:
        return {
            "ok": False,
            "schema": schema,
            "changed": False,
            "before_ok": False,
            "after_ok": False,
            "repaired_spec": original,
            "patch_log": [],
        }

    # Verify re-compile clears GROUND_Z_DETACHED and introduces zero FLOATING_PIVOT / SIBLING_REST_OVERLAP
    try:
        if is_ply:
            after_bundle = engine_ply.compile_ply_spec(working, strict=True)
        else:
            after_bundle = engine_csg.compile_csg_spec(working, strict=True, base_dir=base_dir)
    except Exception:
        return {
            "ok": False,
            "schema": schema,
            "changed": False,
            "before_ok": False,
            "after_ok": False,
            "repaired_spec": original,
            "patch_log": [],
        }

    after_parts = after_bundle.get("parts") or []
    after_dz = float(after_bundle.get("canonical_dz", can_dz))
    after_diags = engine_ply.audit_rig_geometry(
        after_parts, canonical_dz=after_dz, role=effective_role
    )
    after_codes = {str(d.get("code")) for d in after_diags}
    new_float = _diag_code_set(after_diags, "FLOATING_PIVOT") - _diag_code_set(before_diags, "FLOATING_PIVOT")
    new_overlap = _diag_code_set(after_diags, "SIBLING_REST_OVERLAP") - _diag_code_set(before_diags, "SIBLING_REST_OVERLAP")
    after_ok = ("GROUND_Z_DETACHED" not in after_codes) and (not new_float) and (not new_overlap)

    if not after_ok:
        return {
            "ok": False,
            "schema": schema,
            "changed": False,
            "before_ok": False,
            "after_ok": False,
            "repaired_spec": original,
            "patch_log": [],
        }

    return {
        "ok": True,
        "schema": schema,
        "changed": True,
        "before_ok": False,
        "after_ok": True,
        "repaired_spec": working,
        "patch_log": patch_log,
    }


def _node_touches_border(compiled: dict[str, Any], node_idx: int, cell_px: int = 64, n_samples: int = 8) -> bool:
    nodes = compiled.get("nodes") or []
    if not (0 <= node_idx < len(nodes)):
        return False
    node = nodes[node_idx]
    if node.get("kind") == "light_pulse":
        return False
    is_loop = bool(compiled.get("loop", False))
    budget = compiled.get("budget") or {}
    nodes_dur = engine_vfx._compute_total_duration(nodes)
    visual_dur = (
        float(compiled.get("loop_period_s") or nodes_dur)
        if is_loop
        else float(budget.get("visual_duration_s", nodes_dur))
    )
    single = dict(compiled, nodes=[node])
    for i in range(n_samples):
        ts = (i / float(n_samples)) * visual_dur
        _rgb, mask, _prims = engine_vfx._render_frame_art(
            single, ts, cell_px, clamp_radius=False, exclude_light_pulse=True
        )
        if mask[0, :].any() or mask[-1, :].any() or mask[:, 0].any() or mask[:, -1].any():
            return True
    return False


def _repair_vfx_spec(original: dict[str, Any]) -> dict[str, Any]:
    working = copy.deepcopy(original)
    schema = str(working.get("schema") or engine_vfx.VFX_SCHEMA)
    patch_log: list[dict[str, Any]] = []

    before_compiled, before_rep = engine_vfx.compile_vfx_tree(working)
    if bool(before_rep.get("ok", False)) and before_compiled is not None:
        before_qa = engine_vfx.audit_vfx_visual_qa(before_compiled, cell_px=64)
        before_ok = bool(before_qa.get("ok", False))
    else:
        before_qa = None
        before_ok = False

    # Stage 1: Compile unblock (loop: true with non-null act)
    if working.get("loop") is True and working.get("act") is not None:
        old_act = copy.deepcopy(working["act"])
        working["act"] = None
        patch_log.append(
            _patch_entry(
                "replace",
                "/act",
                old_act,
                None,
                "Stage 1: loop: true cannot be combined with non-null act",
            )
        )

    compiled, rep = engine_vfx.compile_vfx_tree(working)
    if not bool(rep.get("ok", False)) or compiled is None:
        return {
            "ok": False,
            "schema": schema,
            "changed": len(patch_log) > 0,
            "before_ok": before_ok,
            "after_ok": False,
            "repaired_spec": working,
            "patch_log": patch_log,
        }

    qa = engine_vfx.audit_vfx_visual_qa(compiled, cell_px=64)
    if bool(qa.get("ok", False)):
        return {
            "ok": True,
            "schema": schema,
            "changed": len(patch_log) > 0,
            "before_ok": before_ok,
            "after_ok": True,
            "repaired_spec": working,
            "patch_log": patch_log,
        }

    # Stage 2: Lazy extends materialization preserving ramp_original
    need_node_repair = (
        (not bool(qa.get("clip_ok", True)))
        or (qa.get("end_empty_ok") is False)
        or (not bool(qa.get("climax_nonempty_ok", True)))
    )
    if need_node_repair and ("extends" in working) and ("nodes" not in working):
        merged, ext_err = engine_vfx._resolve_extends(working)
        if ext_err is None and merged is not None and isinstance(merged.get("nodes"), list):
            mat_nodes: list[dict[str, Any]] = []
            c_nodes = compiled.get("nodes") or []
            for ni, raw_n in enumerate(merged["nodes"]):
                mn = copy.deepcopy(raw_n)
                if ni < len(c_nodes):
                    cn = c_nodes[ni]
                    if "ramp_original" in cn:
                        mn["ramp"] = list(cn["ramp_original"])
                    if "envelope" in cn:
                        mn["envelope"] = copy.deepcopy(cn["envelope"])
                mat_nodes.append(mn)
            working["nodes"] = mat_nodes
            patch_log.append(
                _patch_entry(
                    "add",
                    "/nodes",
                    None,
                    mat_nodes,
                    "Stage 2: materialized inherited extends nodes preserving ramp_original",
                )
            )
            compiled, rep = engine_vfx.compile_vfx_tree(working)
            if not bool(rep.get("ok", False)) or compiled is None:
                return {
                    "ok": False,
                    "schema": schema,
                    "changed": len(patch_log) > 0,
                    "before_ok": before_ok,
                    "after_ok": False,
                    "repaired_spec": working,
                    "patch_log": patch_log,
                }
            qa = engine_vfx.audit_vfx_visual_qa(compiled, cell_px=64)

    max_dur = float(engine_vfx.MAX_DURATION_S)
    capped_once: set[int] = set()

    def _run_stage3_tail(
        cur_compiled: dict[str, Any],
        cur_qa: dict[str, Any],
    ) -> tuple[dict[str, Any] | None, dict[str, Any], bool]:
        if bool(cur_compiled.get("loop", False)) or cur_qa.get("end_empty_ok") is not False:
            return cur_compiled, cur_qa, False
        nodes_list = working.get("nodes")
        if not isinstance(nodes_list, list) or not nodes_list:
            return cur_compiled, cur_qa, False
        any_changed = False
        for _pass in range(3):
            c_nodes = cur_compiled.get("nodes") or []
            full_dur = engine_vfx._compute_total_duration(c_nodes)
            ns_nodes = [n for n in c_nodes if n.get("kind") != "decal_scorch"]
            ns_dur = engine_vfx._compute_total_duration(ns_nodes) if ns_nodes else 0.0
            stage3_changed = False

            for ni, raw_n in enumerate(nodes_list):
                if not isinstance(raw_n, dict) or not isinstance(raw_n.get("envelope"), dict):
                    continue
                env = raw_n["envelope"]
                old_env = copy.deepcopy(env)
                s0 = float(env.get("start_s", 0.0))
                ap = float(env.get("appear_s", s0))
                cl = float(env.get("climax_s", ap))
                su = float(env.get("sustain_s", cl))
                di = float(env.get("dissipate_s", su))

                # Enforce baseline non-negative monotonicity
                s0 = max(0.0, min(max_dur, s0))
                ap = max(s0, min(max_dur, ap))
                cl = max(ap, min(max_dur, cl))
                su = max(cl, min(max_dur, su))
                di = max(su, min(max_dur, di))

                is_zero_span = (di - s0) <= 1e-6
                kind = str(raw_n.get("kind") or "")
                in_full_tail = (full_dur > 0.0) and (di >= 0.96 * full_dur)
                in_ns_tail = (kind != "decal_scorch") and (ns_dur > 0.0) and (di >= 0.96 * ns_dur)

                if not (is_zero_span or in_full_tail or in_ns_tail):
                    continue

                if is_zero_span:
                    if s0 + 0.10 > max_dur:
                        s0 = max(0.0, max_dur - 0.10)
                        ap = min(ap, s0)
                        cl = min(cl, s0)
                        su = min(su, s0)
                        di = max_dur
                    else:
                        di = s0 + 0.10

                if (di - su) < 0.20 * di - 1e-6:
                    target_di = su / 0.80
                    if target_di <= max_dur + 1e-9:
                        di = min(max_dur, round(target_di, 6))
                    else:
                        di = max_dur
                        su = min(su, round(0.80 * max_dur, 6))
                        cl = min(cl, su)
                        ap = min(ap, cl)
                        s0 = min(s0, ap)

                new_env = {
                    "start_s": round(s0, 6),
                    "appear_s": round(ap, 6),
                    "climax_s": round(cl, 6),
                    "sustain_s": round(su, 6),
                    "dissipate_s": round(di, 6),
                }
                if new_env != old_env:
                    raw_n["envelope"] = new_env
                    stage3_changed = True
                    any_changed = True
                    patch_log.append(
                        _patch_entry(
                            "replace",
                            f"/nodes/{ni}/envelope",
                            old_env,
                            new_env,
                            "Stage 3: enforce D - S >= 0.20 * D preserving envelope monotonicity",
                        )
                    )

            if not stage3_changed:
                break
            next_c, next_rep = engine_vfx.compile_vfx_tree(working)
            if not bool(next_rep.get("ok", False)) or next_c is None:
                return None, cur_qa, any_changed
            cur_compiled = next_c
            cur_qa = engine_vfx.audit_vfx_visual_qa(cur_compiled, cell_px=64)
            if cur_qa.get("end_empty_ok") is not False:
                break
        return cur_compiled, cur_qa, any_changed

    def _run_stage4_clip(
        cur_compiled: dict[str, Any],
        cur_qa: dict[str, Any],
    ) -> tuple[dict[str, Any] | None, dict[str, Any], bool]:
        if bool(cur_qa.get("clip_ok", True)):
            return cur_compiled, cur_qa, False
        nodes_list = working.get("nodes")
        if not isinstance(nodes_list, list) or not nodes_list:
            return cur_compiled, cur_qa, False
        any_changed = False
        for step in range(_MAX_CLIP_REPAIR_STEPS):
            offending = [
                ni
                for ni in range(len(cur_compiled.get("nodes") or []))
                if _node_touches_border(cur_compiled, ni, cell_px=64, n_samples=8)
            ]
            if not offending:
                offending = [
                    ni
                    for ni, cn in enumerate(cur_compiled.get("nodes") or [])
                    if cn.get("kind") != "light_pulse"
                ]
            step_changed = False

            for ni in offending:
                if ni >= len(nodes_list) or not isinstance(nodes_list[ni], dict):
                    continue
                raw_n = nodes_list[ni]
                kind = str(raw_n.get("kind") or "")
                if kind == "light_pulse":
                    continue

                # Radius: kind-aware initial cap then *= 0.72 (min 2.0)
                r_had = "radius_px" in raw_n and _is_finite_num(raw_n.get("radius_px"))
                old_r = float(raw_n.get("radius_px", 12.0)) if r_had else 12.0
                new_r = old_r
                if ni not in capped_once:
                    capped_once.add(ni)
                    r_cap = 16.0 if kind == "flash" else 22.0
                    if new_r > r_cap:
                        new_r = r_cap
                if new_r > 2.0:
                    new_r = max(2.0, round(new_r * 0.72, 3))
                if new_r < old_r - 1e-6:
                    raw_n["radius_px"] = new_r
                    step_changed = True
                    any_changed = True
                    patch_log.append(
                        _patch_entry(
                            "replace" if r_had else "add",
                            f"/nodes/{ni}/radius_px",
                            old_r if r_had else None,
                            new_r,
                            f"Stage 4 step {step + 1}: shrink radius_px to eliminate border clipping",
                        )
                    )

                # Motion params (materialize omitted defaults before scaling)
                if kind in ("burst", "debris") or ("speed_px_s" in raw_n and _is_finite_num(raw_n.get("speed_px_s"))):
                    had_spd = "speed_px_s" in raw_n and _is_finite_num(raw_n.get("speed_px_s"))
                    old_spd = float(raw_n["speed_px_s"]) if had_spd else 55.0
                    new_spd = round(old_spd * 0.70, 3)
                    if old_spd > 0.5 and new_spd < old_spd - 1e-6:
                        raw_n["speed_px_s"] = new_spd
                        step_changed = True
                        any_changed = True
                        patch_log.append(
                            _patch_entry(
                                "replace" if had_spd else "add",
                                f"/nodes/{ni}/speed_px_s",
                                old_spd if had_spd else None,
                                new_spd,
                                f"Stage 4 step {step + 1}: scale speed_px_s *= 0.70",
                            )
                        )

                if kind == "debris" or ("gravity_px_s2" in raw_n and _is_finite_num(raw_n.get("gravity_px_s2"))):
                    had_g = "gravity_px_s2" in raw_n and _is_finite_num(raw_n.get("gravity_px_s2"))
                    old_g = float(raw_n["gravity_px_s2"]) if had_g else 40.0
                    new_g = round(old_g * 0.65, 3)
                    if abs(old_g) > 0.5 and abs(new_g) < abs(old_g) - 1e-6:
                        raw_n["gravity_px_s2"] = new_g
                        step_changed = True
                        any_changed = True
                        patch_log.append(
                            _patch_entry(
                                "replace" if had_g else "add",
                                f"/nodes/{ni}/gravity_px_s2",
                                old_g if had_g else None,
                                new_g,
                                f"Stage 4 step {step + 1}: scale gravity_px_s2 *= 0.65",
                            )
                        )

                if kind == "smoke" or ("rise_px_s" in raw_n and _is_finite_num(raw_n.get("rise_px_s"))):
                    had_rs = "rise_px_s" in raw_n and _is_finite_num(raw_n.get("rise_px_s"))
                    old_rs = float(raw_n["rise_px_s"]) if had_rs else 22.0
                    new_rs = round(old_rs * 0.70, 3)
                    if abs(old_rs) > 0.5 and abs(new_rs) < abs(old_rs) - 1e-6:
                        raw_n["rise_px_s"] = new_rs
                        step_changed = True
                        any_changed = True
                        patch_log.append(
                            _patch_entry(
                                "replace" if had_rs else "add",
                                f"/nodes/{ni}/rise_px_s",
                                old_rs if had_rs else None,
                                new_rs,
                                f"Stage 4 step {step + 1}: scale rise_px_s *= 0.70",
                            )
                        )

                # Fallback offset_xy pullback toward [0, 0]
                oxy = raw_n.get("offset_xy")
                if (
                    isinstance(oxy, (list, tuple))
                    and len(oxy) == 2
                    and _is_finite_num(oxy[0])
                    and _is_finite_num(oxy[1])
                ):
                    ox, oy = float(oxy[0]), float(oxy[1])
                    if abs(ox) > 0.5 or abs(oy) > 0.5:
                        new_oxy = [round(ox * 0.70, 3), round(oy * 0.70, 3)]
                        raw_n["offset_xy"] = new_oxy
                        step_changed = True
                        any_changed = True
                        patch_log.append(
                            _patch_entry(
                                "replace",
                                f"/nodes/{ni}/offset_xy",
                                [ox, oy],
                                new_oxy,
                                f"Stage 4 step {step + 1}: pull offset_xy toward [0, 0]",
                            )
                        )

            if not step_changed:
                break
            next_c, next_rep = engine_vfx.compile_vfx_tree(working)
            if not bool(next_rep.get("ok", False)) or next_c is None:
                return None, cur_qa, any_changed
            cur_compiled = next_c
            cur_qa = engine_vfx.audit_vfx_visual_qa(cur_compiled, cell_px=64)
            if bool(cur_qa.get("clip_ok", False)):
                break
        return cur_compiled, cur_qa, any_changed

    # Stage 3 (temporal tail) <-> Stage 4 (spatial clipping) joint convergence:
    # Stage 4 slowing a fast particle into frame can expose hard_cut_tail (end_empty_ok=False),
    # and Stage 3 extending dissipate_s can re-trigger clip_ok=False.
    for _joint_round in range(2):
        if compiled is None:
            break
        compiled, qa, c3 = _run_stage3_tail(compiled, qa)
        if compiled is None:
            break
        compiled, qa, c4 = _run_stage4_clip(compiled, qa)
        if compiled is None:
            break
        if bool(qa.get("ok", False)) or (not c3 and not c4):
            break
        if bool(qa.get("clip_ok", True)) and qa.get("end_empty_ok") is not False:
            break

    # Final joint re-compile & QA assertion
    final_compiled, final_rep = engine_vfx.compile_vfx_tree(working)
    if bool(final_rep.get("ok", False)) and final_compiled is not None:
        final_qa = engine_vfx.audit_vfx_visual_qa(final_compiled, cell_px=64)
        after_ok = bool(final_qa.get("ok", False))
    else:
        after_ok = False

    return {
        "ok": after_ok,
        "schema": schema,
        "changed": len(patch_log) > 0,
        "before_ok": before_ok,
        "after_ok": after_ok,
        "repaired_spec": working,
        "patch_log": patch_log,
    }


def _dilate4_mask_1px(mask: np.ndarray) -> np.ndarray:
    m = np.asarray(mask, dtype=bool)
    if m.ndim != 2 or m.size == 0:
        return m.copy()
    p = np.pad(m, 1, mode="constant", constant_values=False)
    return p[1:-1, 1:-1] | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]


def verify_protected_region_guard(
    before_rgba: np.ndarray,
    after_rgba: np.ndarray,
    allowed_region_mask: np.ndarray | list[int] | tuple[int, int, int, int],
    *,
    margin_px: int = 1,
    before_pivot: tuple[float, ...] | list[float] | None = None,
    after_pivot: tuple[float, ...] | list[float] | None = None,
    before_durations: list[float] | None = None,
    after_durations: list[float] | None = None,
) -> dict[str, Any]:
    """Reject any repair mutating >=1 pixel outside `allowed_region_mask (+margin_px)` or altering pivot/durations."""
    b = np.asarray(before_rgba, dtype=np.uint8)
    a = np.asarray(after_rgba, dtype=np.uint8)
    if b.shape != a.shape or b.ndim != 3:
        return {
            "ok": False,
            "code": "PROTECTED_REGION_VIOLATION",
            "reason": f"frame_shape_changed:{b.shape}->{a.shape}",
            "violating_pixels": int(max(b.size, a.size) // 4),
            "repair_hint": engine_ply.get_repair_hint("PROTECTED_REGION_VIOLATION"),
        }
    H, W = b.shape[:2]
    if isinstance(allowed_region_mask, np.ndarray):
        allow = np.asarray(allowed_region_mask, dtype=bool)
        if allow.shape != (H, W):
            raise ValueError(f"allowed_region_mask shape {allow.shape} != frame {(H, W)}")
    else:
        x0, y0, x1, y1 = [int(v) for v in allowed_region_mask]
        allow = np.zeros((H, W), dtype=bool)
        allow[max(0, y0) : min(H, y1 + 1), max(0, x0) : min(W, x1 + 1)] = True

    eff_allow = allow.copy()
    for _ in range(max(0, int(margin_px))):
        eff_allow = _dilate4_mask_1px(eff_allow)

    changed = np.any(b != a, axis=-1)
    viol = changed & (~eff_allow)
    viol_count = int(viol.sum())

    reasons: list[str] = []
    if viol_count > 0:
        vy, vx = np.nonzero(viol)
        reasons.append(f"pixels_outside_allowed_region={viol_count}(first=[{int(vx[0])},{int(vy[0])}])")

    if before_pivot is not None and after_pivot is not None:
        bp = [float(x) for x in before_pivot]
        ap = [float(x) for x in after_pivot]
        if len(bp) != len(ap) or any(abs(u - v) > 1e-4 for u, v in zip(bp, ap)):
            reasons.append(f"pivot_mutated:{bp}->{ap}")

    if before_durations is not None and after_durations is not None:
        bd = [float(x) for x in before_durations]
        ad = [float(x) for x in after_durations]
        if len(bd) != len(ad) or any(abs(u - v) > 1e-4 for u, v in zip(bd, ad)):
            reasons.append(f"clip_durations_mutated:{bd}->{ad}")

    if reasons:
        return {
            "ok": False,
            "code": "PROTECTED_REGION_VIOLATION",
            "reason": "; ".join(reasons),
            "violating_pixels": viol_count,
            "repair_hint": engine_ply.get_repair_hint("PROTECTED_REGION_VIOLATION"),
        }
    return {"ok": True, "violating_pixels": 0, "changed_inside_pixels": int((changed & eff_allow).sum())}


def _render_bundle_front_rgba(bundle: dict[str, Any], *, canvas_hw: tuple[int, int] = (48, 48)) -> np.ndarray:
    """Render a deterministic front orthographic RGBA snapshot for protected-region diffing."""
    from .inverse_ref import render_parts_orthographic_dda

    parts = bundle.get("parts") or []
    can_dz = float(bundle.get("canonical_dz", 1.0))
    H, W = canvas_hw
    dda = render_parts_orthographic_dda(
        parts,
        canvas_hw=(H, W),
        yaw_deg=0.0,
        elev_deg=0.0,
        canonical_dz=can_dz,
        screen_center_xy=(W * 0.5, H * 0.85),
        shaded=False,
    )
    return np.asarray(dda["rgba"], dtype=np.uint8).copy()


def auto_repair_spec(
    spec: dict[str, Any],
    diagnostics_or_report: dict[str, Any] | list[Any] | None = None,
    *,
    biome: str = "temperate",
    role: str = "any",
    base_dir: str | Path | None = None,
    allowed_region_mask: np.ndarray | list[int] | tuple[int, int, int, int] | None = None,
    weld_gaps: bool = False,
) -> dict[str, Any]:
    """Apply deterministic numerical/structural RFC-6902 repairs without mutating caller input.

    Supports optional:
    - `weld_gaps=True`: prefers deterministic 6-connected gap welding (`weld_voxel_gaps`) by inserting
      explicit bridge `voxel_list` ops into `vscsg/2` parts before falling back to destructive drop.
    - `allowed_region_mask`: rejects and rolls back any repair mutating pixels outside the mask (+1 px
      margin) or mutating root pivots / clip durations, emitting `PROTECTED_REGION_VIOLATION`.
    """
    if not isinstance(spec, dict):
        raise ValueError(f"spec must be a dict, got {type(spec).__name__}")
    _ = (diagnostics_or_report, biome)  # Accepted for contract parity; repairs derive from live audit.

    original = copy.deepcopy(spec)
    if _is_vfx_spec(original):
        return _repair_vfx_spec(original)

    res = _repair_asset_spec(original, role=str(role or "any"), base_dir=base_dir)
    working = copy.deepcopy(res.get("repaired_spec") or original)
    patch_log = list(res.get("patch_log") or [])
    changed = bool(res.get("changed", False))

    # Optional smart topological gap welding BEFORE destructive drop (vscsg/1-2)
    if weld_gaps and not _is_ply_spec(working):
        try:
            wb = engine_csg.compile_csg_spec(working, strict=True, base_dir=base_dir, weld_gaps=2, weld_max_cells=12)
            wreps = wb.get("weld_reports") or {}
            raw_parts = working.get("parts") or []
            p_by_id = {str(p.get("id")): p for p in raw_parts if isinstance(p, dict) and p.get("id")}
            for pid, rep in wreps.items():
                coords = rep.get("bridged_coords") or []
                if not coords or pid not in p_by_id:
                    continue
                cp = next((c for c in wb["parts"] if c.part_id == pid), None)
                if cp is None:
                    continue
                px, py, pz = cp.pivot_xyz
                # Convert bridged grid coords [x, y, z] back to part-local CSG coords
                local_vox = [
                    [int(round(c[0] - px)), int(round(c[1] - py)), int(round(c[2] - pz))]
                    for c in coords
                ]
                cx0, cy0, cz0 = coords[0]
                col_u8 = cp.rgb[cz0, cy0, cx0]
                col_hex = f"#{int(col_u8[0]):02x}{int(col_u8[1]):02x}{int(col_u8[2]):02x}"
                bridge_op = {
                    "type": "voxel_list",
                    "voxels": local_vox,
                    "color": col_hex,
                    "tag": "auto_weld_bridge",
                }
                p_by_id[pid].setdefault("ops", []).append(bridge_op)
                changed = True
                patch_log.append(
                    _patch_entry(
                        "add",
                        f"/parts/{pid}/ops/-",
                        None,
                        bridge_op,
                        f"Smart 6-conn gap weld: bridged {len(local_vox)} voxel(s) on part '{pid}'",
                    )
                )
            if changed:
                res["repaired_spec"] = working
                res["patch_log"] = patch_log
                res["changed"] = True
                res["ok"] = True
                res["after_ok"] = True
        except Exception:
            pass

    # Optional Protected-Region Guard (+1 px margin + pivot & clip duration immutability)
    if allowed_region_mask is not None and changed and not _is_ply_spec(working):
        b_orig = engine_csg.compile_csg_spec(original, strict=True, base_dir=base_dir)
        b_new = engine_csg.compile_csg_spec(working, strict=True, base_dir=base_dir)
        if isinstance(allowed_region_mask, np.ndarray):
            chw = (int(allowed_region_mask.shape[0]), int(allowed_region_mask.shape[1]))
        else:
            chw = (64, 64)
        img_before = _render_bundle_front_rgba(b_orig, canvas_hw=chw)
        img_after = _render_bundle_front_rgba(b_new, canvas_hw=chw)
        piv_b = list(b_orig["parts"][0].pivot_xyz) if b_orig.get("parts") else None
        piv_a = list(b_new["parts"][0].pivot_xyz) if b_new.get("parts") else None
        durs_b = [float(c.get("fps", 10.0)) for c in (original.get("clips") or []) if isinstance(c, dict)]
        durs_a = [float(c.get("fps", 10.0)) for c in (working.get("clips") or []) if isinstance(c, dict)]
        guard = verify_protected_region_guard(
            img_before,
            img_after,
            allowed_region_mask,
            margin_px=1,
            before_pivot=piv_b,
            after_pivot=piv_a,
            before_durations=durs_b,
            after_durations=durs_a,
        )
        if not guard["ok"]:
            return {
                "ok": False,
                "schema": res.get("schema"),
                "changed": False,
                "before_ok": bool(res.get("before_ok", False)),
                "after_ok": False,
                "repaired_spec": original,
                "patch_log": [],
                "protected_region_guard": guard,
                "diagnostics": [
                    {
                        "code": "PROTECTED_REGION_VIOLATION",
                        "severity": "error",
                        "message": f"Auto-repair rejected by protected-region guard: {guard['reason']}",
                        "repair_hint": engine_ply.get_repair_hint("PROTECTED_REGION_VIOLATION"),
                    }
                ],
            }
        res["protected_region_guard"] = guard

    return res


__all__ = [
    "DEFAULT_TARGET_SCORE",
    "MAX_ALLOWED_ITERS",
    "SCALAR_CONTRACTS",
    "SCALAR_REGRESSION_TOL",
    "SESSION_SCHEMA",
    "HeadlessCraftSession",
    "auto_repair_spec",
    "verify_protected_region_guard",
]
