#!/usr/bin/env python3
"""Build the self-contained GitHub Pages interactive showcase (`docs/index.html`).

Reuses `engine.html_exporter.export_vsvox_single_html()` in WebGL2 mode with:
- default live diagonal wipe view (`view_mode="wipe"`: FINAL | SPRITE STACK | NORMALS | VOLUME AO)
- deterministic `D24 Depth-Bucket` sorting (`depth_buckets=True`)
- minimal non-overlapping top header bar with version badge, GitHub link, and copyable install commands
- graceful `WebGL2 unavailable` fallback banner when WebGL2 context creation fails
"""

from __future__ import annotations

import argparse
import html
import re
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine.html_exporter import export_vsvox_single_html  # noqa: E402

GITHUB_URL = "https://github.com/NaJiKuN/sprite-stack-studio"
NPX_CMD = "npx voxelstack-skills install --all"
PLUGIN_CMD = "/plugin marketplace add NaJiKuN/sprite-stack-studio"
DEFAULT_VSVOX = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "grizzly_v2.vsvox"
DEFAULT_OUT = REPO_ROOT / "docs" / "index.html"
VERSION_FILE = REPO_ROOT / "VERSION"

_FAVICON_LINK = (
    '  <link rel="icon" type="image/svg+xml" href="data:image/svg+xml,'
    "%3Csvg%20xmlns%3D%27http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%27%20viewBox%3D%270%200%2032%2032%27%3E"
    "%3Crect%20width%3D%2732%27%20height%3D%2732%27%20rx%3D%276%27%20fill%3D%27%230b0f14%27%2F%3E"
    "%3Crect%20x%3D%273%27%20y%3D%273%27%20width%3D%2726%27%20height%3D%2726%27%20rx%3D%275%27%20fill%3D%27%23f59e0b%27%2F%3E"
    "%3Ctext%20x%3D%2716%27%20y%3D%2722%27%20text-anchor%3D%27middle%27%20font-family%3D%27system-ui%2Csans-serif%27%20font-size%3D%2715%27%20font-weight%3D%27800%27%20fill%3D%27%230b0f14%27%3EVS%3C%2Ftext%3E"
    '%3C%2Fsvg%3E" />\n'
)

_SHOWCASE_CSS = """
    #gh-showcase-bar {
      position: fixed;
      top: 0;
      left: 0;
      right: 0;
      z-index: 50;
      min-height: 40px;
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 6px 12px;
      padding: 6px 12px;
      background: rgba(11, 15, 22, 0.94);
      border-bottom: 1px solid #2b3442;
      backdrop-filter: blur(8px);
      font-size: 11px;
    }
    .gh-group {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      min-width: 0;
    }
    .gh-mark {
      background: var(--amber);
      color: #0b0f14;
      font-weight: 800;
      padding: 2px 6px;
      border-radius: 4px;
      letter-spacing: 0.03em;
    }
    .gh-title {
      font-weight: 700;
      color: var(--ink);
      white-space: nowrap;
    }
    .gh-ver {
      border: 1px solid rgba(56, 232, 255, 0.55);
      background: rgba(56, 232, 255, 0.12);
      color: var(--cyan);
      border-radius: 999px;
      padding: 1px 7px;
      font-family: ui-monospace, Consolas, monospace;
      font-size: 10px;
      font-weight: 700;
    }
    .gh-wipe-legend {
      color: #94a3b8;
      font-family: ui-monospace, Consolas, monospace;
      font-size: 10px;
      letter-spacing: 0.02em;
      white-space: nowrap;
    }
    .gh-cmd {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      background: #141c28;
      color: #dbeafe;
      border: 1px solid #334155;
      border-radius: 5px;
      padding: 3px 7px;
      font-family: ui-monospace, Consolas, monospace;
      font-size: 10px;
      cursor: pointer;
      white-space: nowrap;
      max-width: 100%;
    }
    .gh-cmd:hover {
      border-color: var(--cyan);
      color: var(--cyan);
    }
    .gh-cmd.copied {
      border-color: #34d399;
      color: #6ee7b7;
    }
    .gh-link {
      color: var(--cyan);
      text-decoration: none;
      border: 1px solid #334155;
      background: #1e293b;
      border-radius: 5px;
      padding: 3px 8px;
      font-weight: 600;
      white-space: nowrap;
    }
    .gh-link:hover {
      border-color: var(--cyan);
      background: rgba(56, 232, 255, 0.12);
    }
    #vx-hud {
      top: 52px;
      z-index: 20;
    }
    #vx-webgl-fallback {
      position: fixed;
      inset: 42px 0 0 0;
      z-index: 40;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 24px;
      background: rgba(13, 16, 22, 0.96);
    }
    .vx-fallback-card {
      max-width: 560px;
      width: 100%;
      background: #121822;
      border: 1px solid #334155;
      border-radius: 10px;
      padding: 20px 22px;
      box-shadow: 0 18px 48px rgba(0, 0, 0, 0.55);
    }
    .vx-fallback-card h1 {
      margin: 0 0 8px 0;
      font-size: 16px;
      color: #fca5a5;
    }
    .vx-fallback-card p {
      margin: 0 0 12px 0;
      line-height: 1.5;
      color: #cbd5e1;
      font-size: 12px;
    }
    .vx-fallback-detail {
      padding: 8px 10px;
      border-radius: 6px;
      background: #0b0f16;
      border: 1px solid #2b3442;
      color: #94a3b8;
      font-family: ui-monospace, Consolas, monospace;
      font-size: 11px;
      word-break: break-word;
      margin-bottom: 12px;
    }
    @media (max-width: 980px) {
      .gh-wipe-legend {
        display: none;
      }
    }
"""

_SHOWCASE_CHROME_JS = """
(function initShowcaseChrome() {
  const bar = document.getElementById("gh-showcase-bar");
  const hud = document.getElementById("vx-hud");
  function syncHudOffset() {
    if (!bar || !hud) return;
    const h = Math.ceil(bar.getBoundingClientRect().height);
    hud.style.top = (h + 10) + "px";
  }
  syncHudOffset();
  window.addEventListener("resize", syncHudOffset);
  if (typeof ResizeObserver === "function" && bar) {
    const ro = new ResizeObserver(syncHudOffset);
    ro.observe(bar);
  }
  const copyButtons = document.querySelectorAll(".gh-cmd[data-copy]");
  for (const btn of copyButtons) {
    const baseText = btn.textContent;
    let timerId = null;
    btn.addEventListener("click", async () => {
      const cmd = btn.getAttribute("data-copy") || "";
      let ok = false;
      try {
        if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
          await navigator.clipboard.writeText(cmd);
          ok = true;
        }
      } catch (_err) {
        ok = false;
      }
      if (!ok) {
        const ta = document.createElement("textarea");
        ta.value = cmd;
        ta.setAttribute("readonly", "");
        ta.style.position = "fixed";
        ta.style.opacity = "0";
        document.body.appendChild(ta);
        ta.select();
        try {
          ok = document.execCommand("copy");
        } catch (_err2) {
          ok = false;
        }
        document.body.removeChild(ta);
      }
      if (timerId !== null) clearTimeout(timerId);
      btn.classList.toggle("copied", ok);
      btn.textContent = ok ? "Copied: " + cmd : cmd;
      timerId = setTimeout(() => {
        btn.classList.remove("copied");
        btn.textContent = baseText;
        timerId = null;
      }, 1500);
    });
  }
})();
"""

_ORIG_ERROR_BANNER = """    const banner = document.createElement("div");
    banner.setAttribute("role", "alert");
    banner.style.cssText = "position:fixed;inset:0;display:flex;align-items:center;justify-content:center;padding:24px;background:rgba(13,16,22,0.94);color:#fca5a5;font:13px/1.5 ui-monospace,Consolas,monospace;text-align:center;";
    banner.textContent = `Failed to initialize WebGL2 viewer: ${msg}`;
    document.body.appendChild(banner);"""

_ENHANCED_ERROR_BANNER = """    const prev = document.getElementById("vx-webgl-fallback");
    if (prev) prev.remove();
    const banner = document.createElement("div");
    banner.id = "vx-webgl-fallback";
    banner.setAttribute("role", "alert");
    const card = document.createElement("div");
    card.className = "vx-fallback-card";
    const h1 = document.createElement("h1");
    h1.textContent = "WebGL2 unavailable";
    const p = document.createElement("p");
    p.textContent = "This interactive VoxelStack Studio showcase requires WebGL2 hardware or software rendering. Enable WebGL2 in your browser or install the CLI/skills locally.";
    const detail = document.createElement("div");
    detail.className = "vx-fallback-detail";
    detail.textContent = msg;
    const link = document.createElement("a");
    link.className = "gh-link";
    link.href = "https://github.com/NaJiKuN/sprite-stack-studio";
    link.target = "_blank";
    link.rel = "noopener noreferrer";
    link.textContent = "Open on GitHub";
    card.appendChild(h1);
    card.appendChild(p);
    card.appendChild(detail);
    card.appendChild(link);
    banner.appendChild(card);
    document.body.appendChild(banner);"""


def _read_version(version_path: Path) -> str:
    raw = version_path.read_text(encoding="utf-8").strip()
    if not raw:
        raise ValueError(f"Empty version file: {version_path}")
    return raw


def _build_header_html(version: str) -> str:
    safe_ver = html.escape(version, quote=True)
    safe_gh = html.escape(GITHUB_URL, quote=True)
    safe_npx = html.escape(NPX_CMD, quote=True)
    safe_plugin = html.escape(PLUGIN_CMD, quote=True)
    return (
        '  <header id="gh-showcase-bar" aria-label="VoxelStack Studio Showcase">\n'
        '    <div class="gh-group">\n'
        '      <span class="gh-mark">VS</span>\n'
        '      <span class="gh-title">VoxelStack Studio</span>\n'
        f'      <span class="gh-ver">v{safe_ver}</span>\n'
        '      <span class="gh-wipe-legend">WIPE: FINAL | SPRITE STACK | NORMALS | VOLUME AO</span>\n'
        '    </div>\n'
        '    <div class="gh-group">\n'
        f'      <button type="button" class="gh-cmd" data-copy="{safe_npx}" title="Click to copy">{safe_npx}</button>\n'
        f'      <button type="button" class="gh-cmd" data-copy="{safe_plugin}" title="Click to copy">{safe_plugin}</button>\n'
        f'      <a class="gh-link" href="{safe_gh}" target="_blank" rel="noopener noreferrer">GitHub</a>\n'
        '    </div>\n'
        '  </header>\n'
    )


def _validate_showcase_html(doc: str) -> None:
    if re.search(r'<(?:script|link)\b[^>]*\b(?:src|href)\s*=\s*["\']https?://', doc, flags=re.IGNORECASE):
        raise ValueError("Showcase HTML must not reference external CDN <script> or <link> URLs.")
    for forbidden in ("file://", "/tmp/", "/root/"):
        if forbidden in doc:
            raise ValueError(f"Showcase HTML contains forbidden string: {forbidden!r}")
    if "../" in doc:
        raise ValueError("Showcase HTML contains forbidden relative parent path '../'.")
    for required in (
        "window.VoxelViewer",
        "setViewMode",
        '__VS_INITIAL_VIEW_MODE = "wipe"',
        "__VS_DEPTH_BUCKETS = true",
        'rel="icon" type="image/svg+xml" href="data:image/svg+xml,',
        "WebGL2 unavailable",
        NPX_CMD,
        PLUGIN_CMD,
        GITHUB_URL,
    ):
        if required not in doc:
            raise ValueError(f"Showcase HTML is missing required marker: {required!r}")


def build_showcase(
    *,
    vsvox_path: Path = DEFAULT_VSVOX,
    out_path: Path = DEFAULT_OUT,
    write_nojekyll: bool = True,
) -> dict[str, Any]:
    version = _read_version(VERSION_FILE)
    vsvox_resolved = Path(vsvox_path).expanduser().resolve()
    out_resolved = Path(out_path).expanduser().resolve()
    out_resolved.parent.mkdir(parents=True, exist_ok=True)

    result = export_vsvox_single_html(
        vsvox_resolved,
        out_resolved,
        title=f"VoxelStack Studio v{version} — Interactive WebGL2 Showcase",
        mode="webgl2",
        view_mode="wipe",
        depth_buckets=True,
    )

    doc = out_resolved.read_text(encoding="utf-8")

    if "  <style>\n" not in doc:
        raise RuntimeError("Unexpected html_exporter output: missing <style> anchor.")
    if "</style>" not in doc:
        raise RuntimeError("Unexpected html_exporter output: missing </style> anchor.")
    if "<body>\n" not in doc:
        raise RuntimeError("Unexpected html_exporter output: missing <body> anchor.")
    if _ORIG_ERROR_BANNER not in doc:
        raise RuntimeError("Unexpected html_exporter output: missing showViewerError banner anchor.")

    doc = doc.replace("  <style>\n", f"{_FAVICON_LINK}  <style>\n", 1)
    doc = doc.replace("</style>", f"{_SHOWCASE_CSS}  </style>", 1)
    doc = doc.replace("<body>\n", f"<body>\n{_build_header_html(version)}", 1)
    doc = doc.replace(_ORIG_ERROR_BANNER, _ENHANCED_ERROR_BANNER, 1)
    doc = doc.replace("</body>", f"  <script>\n{_SHOWCASE_CHROME_JS}  </script>\n</body>", 1)

    _validate_showcase_html(doc)
    out_resolved.write_text(doc, encoding="utf-8")

    nojekyll_path: str | None = None
    if write_nojekyll:
        nj = out_resolved.parent / ".nojekyll"
        nj.write_text("", encoding="utf-8")
        nojekyll_path = str(nj)

    return {
        **result,
        "version": version,
        "bytes": out_resolved.stat().st_size,
        "view_mode": "wipe",
        "depth_buckets": True,
        "nojekyll": nojekyll_path,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build self-contained GitHub Pages WebGL2 showcase.")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="Output HTML path (default: docs/index.html)")
    parser.add_argument("--vsvox", type=Path, default=DEFAULT_VSVOX, help="Source .vsvox asset path")
    parser.add_argument(
        "--nojekyll",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Write an empty .nojekyll alongside the output HTML (default: enabled)",
    )
    args = parser.parse_args(argv)
    info = build_showcase(
        vsvox_path=args.vsvox,
        out_path=args.out,
        write_nojekyll=bool(args.nojekyll),
    )
    print(
        f"Built {info['file']} ({info['bytes']} bytes, v{info['version']}, "
        f"view={info['view_mode']}, depthBuckets={info['depth_buckets']})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
