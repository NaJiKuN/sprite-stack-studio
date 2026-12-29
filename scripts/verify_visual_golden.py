#!/usr/bin/env python3
"""VoxelStack Studio v1.4.3 — Windowed SSIM (>= 0.992) Visual Golden Regression Gate.

Pure Python + NumPy + Pillow (zero SciPy / scikit-image dependencies).

Usage:
  python3 scripts/verify_visual_golden.py --record   # Capture/update tests/golden/ from latest showcase PNGs
  python3 scripts/verify_visual_golden.py --check    # Verify all golden PNGs pass windowed SSIM >= 0.992
  python3 scripts/verify_visual_golden.py --pair A.png B.png --min-ssim 0.992
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
GOLDEN_DIR = REPO_ROOT / "tests" / "golden"
ARTIFACT_DIR = Path("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d")

DEFAULT_TARGETS = [
    ("v142_rts_template_showcase.png", ARTIFACT_DIR / "v142_rts_template_showcase.png"),
    ("v143_destruction_bridge_lights.png", ARTIFACT_DIR / "v143_destruction_bridge_lights.png"),
]


def _box_blur_2d(img: np.ndarray, k: int = 8) -> np.ndarray:
    """Fast O(H*W) separable summed-area box filter of window size `k x k` (pure NumPy!)."""
    pad_lo = k // 2
    pad_hi = k - 1 - pad_lo
    p = np.pad(img, ((pad_lo, pad_hi), (pad_lo, pad_hi)), mode="edge")
    # Integral image along Y then X
    cs_y = np.cumsum(np.pad(p, ((1, 0), (0, 0)), mode="constant"), axis=0)
    win_y = (cs_y[k:, :] - cs_y[:-k, :]) / float(k)
    cs_x = np.cumsum(np.pad(win_y, ((0, 0), (1, 0)), mode="constant"), axis=1)
    win_xy = (cs_x[:, k:] - cs_x[:, :-k]) / float(k)
    return win_xy


def compute_windowed_ssim(img_a: np.ndarray, img_b: np.ndarray, win_size: int = 8) -> float:
    """Exact Wang-Bovik windowed SSIM (L=1.0, C1=0.01^2, C2=0.03^2) averaged across RGB channels."""
    a = np.asarray(img_a, dtype=np.float64)
    b = np.asarray(img_b, dtype=np.float64)
    if a.shape != b.shape:
        raise ValueError(f"Image shape mismatch: {a.shape} vs {b.shape}")
    if a.max() > 1.0 or b.max() > 1.0:
        a = a / 255.0
        b = b / 255.0
    if a.ndim == 2:
        a = a[..., None]
        b = b[..., None]

    c1 = 0.01 * 0.01
    c2 = 0.03 * 0.03
    ch_ssims: list[float] = []
    for ch in range(min(3, a.shape[2])):
        x = a[:, :, ch]
        y = b[:, :, ch]
        mu_x = _box_blur_2d(x, win_size)
        mu_y = _box_blur_2d(y, win_size)
        mu_x2 = mu_x * mu_x
        mu_y2 = mu_y * mu_y
        mu_xy = mu_x * mu_y
        sig_x2 = np.maximum(0.0, _box_blur_2d(x * x, win_size) - mu_x2)
        sig_y2 = np.maximum(0.0, _box_blur_2d(y * y, win_size) - mu_y2)
        sig_xy = _box_blur_2d(x * y, win_size) - mu_xy
        num = (2.0 * mu_xy + c1) * (2.0 * sig_xy + c2)
        den = (mu_x2 + mu_y2 + c1) * (sig_x2 + sig_y2 + c2)
        ch_ssims.append(float(np.mean(num / np.maximum(den, 1e-12))))
    return float(np.mean(ch_ssims))


def load_rgb_u8(path: Path) -> np.ndarray:
    with Image.open(path) as opened:
        return np.asarray(opened.convert("RGB"), dtype=np.uint8)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Windowed SSIM (>= 0.992) Visual Golden Regression Gate")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--record", action="store_true", help="Record current rendered PNGs into tests/golden/")
    mode.add_argument("--check", action="store_true", help="Verify rendered PNGs against tests/golden/")
    mode.add_argument("--pair", nargs=2, metavar=("IMG_A", "IMG_B"), help="Compare two PNG files directly")
    parser.add_argument("--min-ssim", type=float, default=0.992, help="Minimum passing windowed SSIM (default: 0.992)")
    parser.add_argument("--artifact-dir", type=str, default=str(ARTIFACT_DIR), help="Directory containing freshly rendered PNGs")
    args = parser.parse_args(argv)

    if args.pair:
        pa, pb = Path(args.pair[0]), Path(args.pair[1])
        ssim = compute_windowed_ssim(load_rgb_u8(pa), load_rgb_u8(pb))
        ok = ssim >= float(args.min_ssim)
        print(json.dumps({"ok": ok, "ssim": round(ssim, 6), "min_ssim": float(args.min_ssim), "a": str(pa), "b": str(pb)}))
        return 0 if ok else 1

    art_dir = Path(args.artifact_dir)
    GOLDEN_DIR.mkdir(parents=True, exist_ok=True)
    targets = [(name, art_dir / name) for name, _ in DEFAULT_TARGETS]

    if args.record:
        recorded: list[dict[str, object]] = []
        for name, src in targets:
            if not src.is_file():
                print(f"[warn] Missing rendered artifact to record: {src}", file=sys.stderr)
                continue
            # Store crisp 640x360 lossless PNG golden (compact in git while preserving exact art-pixel lattice!)
            with Image.open(src) as opened:
                img = opened.convert("RGB")
            if img.width > 640:
                img = img.resize((640, int(round(img.height * 640.0 / img.width))), Image.Resampling.NEAREST)
            dst = GOLDEN_DIR / name
            img.save(dst, format="PNG", optimize=True)
            recorded.append({"file": name, "size": [img.width, img.height], "bytes": dst.stat().st_size})
        if not recorded:
            print("[error] No artifacts recorded!", file=sys.stderr)
            return 1
        print(json.dumps({"recorded": recorded}, indent=2))
        return 0

    # --check
    golden_files = sorted(GOLDEN_DIR.glob("*.png"))
    if not golden_files:
        print(f"[error] No golden PNGs found in {GOLDEN_DIR}. Run with --record first.", file=sys.stderr)
        return 1

    results: list[dict[str, object]] = []
    all_ok = True
    for gf in golden_files:
        cand = art_dir / gf.name
        if not cand.is_file():
            # Allow offline repo check against committed golden if live artifact wasn't regenerated in this env
            results.append({"file": gf.name, "status": "missing_live_artifact", "ok": False})
            all_ok = False
            continue
        with Image.open(gf) as ref_opened:
            ref_img = ref_opened.convert("RGB")
        with Image.open(cand) as cur_opened:
            cur_img = cur_opened.convert("RGB")
        if cur_img.size != ref_img.size:
            cur_img = cur_img.resize(ref_img.size, Image.Resampling.NEAREST)
        ssim = compute_windowed_ssim(np.asarray(ref_img), np.asarray(cur_img))
        ok = ssim >= float(args.min_ssim)
        if not ok:
            all_ok = False
        results.append({"file": gf.name, "ssim": round(ssim, 6), "min_ssim": float(args.min_ssim), "ok": ok})

    print(json.dumps({"ok": all_ok, "results": results}, indent=2))
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
