/**
 * VoxelStack Studio v1.5.6 — Universal Exporter Tab
 * Supports:
 * 1. Spritesheet (+ normal/emissive/depth maps, --godot-res-dir, Loop-Seam Audit badge table)
 * 2. Path A (Tight Rect + Articulated)
 * 3. Aseprite (.aseprite)
 * 4. Single-File HTML with interactive sandboxed iframe controlling `window.VoxelViewer`
 */

import {
  exportSpritesheet,
  exportPathA,
  exportAseprite,
  exportSingleHtml,
  toPngDataUrl
} from "./api_client.js?v=271";

function esc(val) {
  return String(val ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function fmtNum(v, digits = 3) {
  const n = Number(v);
  return Number.isFinite(n) ? n.toFixed(digits) : "--";
}

function badgeHtml(ok, passText = "PASS", warnText = "WARN") {
  const cls = ok ? "v153-badge v153-badge-pass" : "v153-badge v153-badge-warn";
  return `<span class="${cls}">${ok ? passText : warnText}</span>`;
}

export function initUniversalExportTab(container, ctx = {}) {
  if (!container) return null;

  const notify = (msg, kind = "info") => ctx.showToast?.(msg, kind);
  let activeSubTab = "spritesheet";
  let reqSeq = 1;

  container.innerHTML = `
    <div class="v153-export-shell">
      <div class="v153-export-top">
        <label class="v153-field v153-field-grow">
          <span>Source .vsvox Asset Path</span>
          <input id="v153-exp-path" class="cad-input" type="text" value="adapters/godot/vertical_slice/assets/trooper.vsvox" />
        </label>
        <label class="v153-field v153-field-md">
          <span>Asset ID (optional)</span>
          <input id="v153-exp-asset-id" class="cad-input" type="text" placeholder="auto from filename" />
        </label>
      </div>

      <div class="seg-group" id="v153-exp-subtabs" role="tablist">
        <button class="seg-btn active" type="button" data-exp-tab="spritesheet">Spritesheet + Loop-Seam</button>
        <button class="seg-btn" type="button" data-exp-tab="path_a">Path A (Tight Rect + Articulated)</button>
        <button class="seg-btn" type="button" data-exp-tab="aseprite">Aseprite (.aseprite)</button>
        <button class="seg-btn" type="button" data-exp-tab="single_html">Single-File HTML</button>
      </div>

      <!-- SUBTAB 1: SPRITESHEET -->
      <section class="v153-card" id="v153-exp-pane-spritesheet">
        <div class="v153-row v153-row-4">
          <label class="v153-field">
            <span>Directions</span>
            <select id="v153-ss-dirs" class="cad-select">
              <option value="8">8 dirs</option>
              <option value="16" selected>16 dirs</option>
              <option value="32">32 dirs</option>
            </select>
          </label>
          <label class="v153-field">
            <span>Shadow</span>
            <select id="v153-ss-shadow" class="cad-select">
              <option value="projected" selected>projected</option>
              <option value="oval">oval</option>
              <option value="none">none</option>
            </select>
          </label>
          <label class="v153-field">
            <span>Outline (px)</span>
            <input id="v153-ss-outline" class="cad-input" type="number" min="0" max="2" step="1" value="1" />
          </label>
          <label class="v153-field">
            <span>--godot-res-dir</span>
            <input id="v153-ss-godot-dir" class="cad-input" type="text" placeholder="assets/units/trooper" />
          </label>
        </div>

        <div class="v153-check-row">
          <span class="v153-mini-lbl">--maps Channels:</span>
          <label class="v153-check"><input type="checkbox" class="cad-check" data-ss-map="normal" checked /><span>normal</span></label>
          <label class="v153-check"><input type="checkbox" class="cad-check" data-ss-map="emissive" checked /><span>emissive</span></label>
          <label class="v153-check"><input type="checkbox" class="cad-check" data-ss-map="depth" checked /><span>depth</span></label>
        </div>

        <div class="v153-actions">
          <button id="v153-btn-exp-ss" class="btn btn-primary btn-sm" type="button">Export Spritesheet + Audit</button>
        </div>

        <div id="v153-ss-result" class="v153-result-box" hidden></div>
      </section>

      <!-- SUBTAB 2: PATH A -->
      <section class="v153-card" id="v153-exp-pane-path_a" hidden>
        <div class="v153-row">
          <label class="v153-field v153-field-sm">
            <span>Export Scale</span>
            <input id="v153-pa-scale" class="cad-input" type="number" step="0.25" min="0.25" max="4.0" value="1.0" />
          </label>
          <label class="v153-field v153-field-md">
            <span>Scale2x Sizes (--scale2x-sizes)</span>
            <input id="v153-pa-scale2x" class="cad-input" type="text" placeholder="e.g. 1.5,2 (optional)" />
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-pa-dedup" class="cad-check" type="checkbox" checked />
            <span>4-Map Dedup (z_remap_lut)</span>
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-pa-godot" class="cad-check" type="checkbox" />
            <span>Include Godot Adapter (SpriteStack2D + Batch2D + AngleCache2D)</span>
          </label>
        </div>
        <div class="v153-actions">
          <button id="v153-btn-exp-pa" class="btn btn-primary btn-sm" type="button">Export Articulated Path A</button>
        </div>
        <div id="v153-pa-result" class="v153-result-box" hidden></div>
      </section>

      <!-- SUBTAB 3: ASEPRITE -->
      <section class="v153-card" id="v153-exp-pane-aseprite" hidden>
        <p class="v153-hint-p">Exports every voxel part and Z-slice into a native layered <code>.aseprite</code> file with animation clips preserved.</p>
        <div class="v153-actions">
          <button id="v153-btn-exp-ase" class="btn btn-primary btn-sm" type="button">Export .aseprite</button>
        </div>
        <div id="v153-ase-result" class="v153-result-box" hidden></div>
      </section>

      <!-- SUBTAB 4: SINGLE-FILE HTML -->
      <section class="v153-card" id="v153-exp-pane-single_html" hidden>
        <div class="v153-row">
          <label class="v153-field v153-field-grow">
            <span>Viewer Title (optional)</span>
            <input id="v153-html-title" class="cad-input" type="text" placeholder="VoxelStack Standalone Viewer" />
          </label>
          <label class="v153-field v153-field-md">
            <span>Mode</span>
            <select id="v153-html-mode" class="cad-select">
              <option value="webgl2" selected>WebGL2 (Full DDA + Shaders)</option>
              <option value="canvas2d">Canvas2D (Zero-WebGL Span-RLE)</option>
            </select>
          </label>
          <label class="v153-field v153-field-sm" id="v153-html-steps-wrap" hidden>
            <span>Yaw Steps</span>
            <select id="v153-html-steps" class="cad-select">
              <option value="32">32</option>
              <option value="48" selected>48</option>
              <option value="72">72</option>
            </select>
          </label>
          <div class="v153-actions v153-actions-bottom">
            <button id="v153-btn-exp-html" class="btn btn-primary btn-sm" type="button">Export &amp; Preview Single HTML</button>
            <a id="v153-html-dl" class="btn btn-teal btn-sm" hidden download>Download .html</a>
          </div>
        </div>

        <div class="v153-viewer-ctrl-bar" id="v153-html-controls" hidden>
          <label class="v153-inline-ctrl">
            <span>Clip</span>
            <select id="v153-vv-clip" class="cad-select"></select>
          </label>
          <label class="v153-inline-ctrl">
            <span>Seek (s)</span>
            <input id="v153-vv-seek" type="range" min="0" max="2" step="0.05" value="0" />
            <span id="v153-vv-seek-val" class="v153-mono">0.00s</span>
          </label>
          <div class="seg-group seg-group-xs" id="v153-vv-moods">
            <button class="seg-btn active" type="button" data-vv-mood="noon">Noon</button>
            <button class="seg-btn" type="button" data-vv-mood="dusk">Dusk</button>
            <button class="seg-btn" type="button" data-vv-mood="cyber-night">Cyber-Night</button>
          </div>
          <label class="v153-check">
            <input id="v153-vv-cursor-light" class="cad-check" type="checkbox" checked />
            <span>Cursor Light</span>
          </label>
          <button id="v153-vv-metrics-btn" class="btn btn-xs" type="button">Refresh Metrics</button>
        </div>

        <div class="v153-iframe-wrap" id="v153-html-frame-wrap">
          <div class="v153-empty-hint">Export a Single-File HTML bundle to launch the interactive sandboxed VoxelViewer preview</div>
        </div>
        <div class="v153-mono v153-metrics-bar" id="v153-vv-metrics" hidden>Metrics: --</div>
      </section>
    </div>
  `;

  // Sub-tab switching
  const subBtns = container.querySelectorAll("#v153-exp-subtabs [data-exp-tab]");
  const panes = {
    spritesheet: container.querySelector("#v153-exp-pane-spritesheet"),
    path_a: container.querySelector("#v153-exp-pane-path_a"),
    aseprite: container.querySelector("#v153-exp-pane-aseprite"),
    single_html: container.querySelector("#v153-exp-pane-single_html")
  };

  subBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      activeSubTab = btn.dataset.expTab || "spritesheet";
      subBtns.forEach((b) => b.classList.toggle("active", b === btn));
      for (const [k, el] of Object.entries(panes)) {
        if (el) el.hidden = k !== activeSubTab;
      }
    });
  });

  function getCommonSource() {
    const vsvox_path = container.querySelector("#v153-exp-path").value.trim();
    const asset_id = container.querySelector("#v153-exp-asset-id").value.trim();
    return { vsvox_path, ...(asset_id ? { asset_id } : {}) };
  }

  // 1. Export Spritesheet
  const btnSs = container.querySelector("#v153-btn-exp-ss");
  const ssResult = container.querySelector("#v153-ss-result");
  btnSs.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    const dirs = Number(container.querySelector("#v153-ss-dirs").value) || 16;
    const shadow = container.querySelector("#v153-ss-shadow").value;
    const outline = Number(container.querySelector("#v153-ss-outline").value) || 0;
    const godot_res_dir = container.querySelector("#v153-ss-godot-dir").value.trim();
    const maps = Array.from(container.querySelectorAll("[data-ss-map]:checked")).map(
      (el) => el.dataset.ssMap
    );

    btnSs.disabled = true;
    try {
      const res = await exportSpritesheet({
        ...src,
        dirs,
        shadow,
        outline,
        maps,
        godot_res_dir
      });

      const audit = res.loop_seam_audit || res.metadata?.loop_seam_audit || {};
      const auditEntries = Object.entries(audit);
      ssResult.hidden = false;
      ssResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "EXPORTED", "ERR")}
          <strong>${esc(res.asset_id || "sheet")}</strong>
          <span class="v153-mono">${esc(res.out_dir || "")}</span>
          ${res.zip_url ? `<a class="btn btn-xs btn-teal" href="${esc(res.zip_url)}" download>Download ZIP</a>` : ""}
        </div>
        ${
          auditEntries.length
            ? `<table class="v153-table">
                <thead>
                  <tr><th>Clip</th><th>COM Δ (px)</th><th>Boundary IoU</th><th>Seam Ratio</th><th>Loop-Seam</th></tr>
                </thead>
                <tbody>
                  ${auditEntries
                    .map(([clipName, st]) => {
                      const ok = Boolean(st?.seam_ok ?? true);
                      return `<tr>
                        <td class="v153-mono">${esc(clipName)}</td>
                        <td class="v153-mono">${fmtNum(st?.com_delta_px, 2)}</td>
                        <td class="v153-mono">${fmtNum(st?.boundary_iou, 3)}</td>
                        <td class="v153-mono">${fmtNum(st?.seam_ratio, 2)}</td>
                        <td>${badgeHtml(ok)}</td>
                      </tr>`;
                    })
                    .join("")}
                </tbody>
              </table>`
            : `<div class="v153-mono v153-path-line">No looping clips to audit.</div>`
        }
        ${
          res.sheet_png_b64
            ? `<div class="v153-preview-row"><img class="v153-pixel-img v153-sheet-img" src="${toPngDataUrl(res.sheet_png_b64)}" alt="Spritesheet Preview" /></div>`
            : ""
        }
      `;
      notify(`Spritesheet exported (${res.asset_id || ""}).`, "info");
    } catch (err) {
      notify(`Spritesheet export failed: ${err.message}`, "error");
    } finally {
      btnSs.disabled = false;
    }
  });

  // 2. Export Path A
  const btnPa = container.querySelector("#v153-btn-exp-pa");
  const paResult = container.querySelector("#v153-pa-result");
  btnPa.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    const scale = Number(container.querySelector("#v153-pa-scale").value) || 1.0;
    const scale2x_sizes = container.querySelector("#v153-pa-scale2x").value.trim();
    const dedup_slices = container.querySelector("#v153-pa-dedup").checked;
    const include_godot_adapter = container.querySelector("#v153-pa-godot").checked;

    btnPa.disabled = true;
    try {
      const res = await exportPathA({
        ...src,
        scale,
        dedup_slices,
        include_godot_adapter,
        ...(scale2x_sizes ? { scale2x_sizes } : {})
      });
      const parts = Array.isArray(res.metadata?.parts) ? res.metadata.parts : [];
      const variants = Array.isArray(res.size_variants) ? res.size_variants : [];
      const varTags = variants.map((v) => esc(v.tag || `${v.scale}x`)).join(", ");
      const dedup = res.dedup_summary || res.metadata?.dedup_summary || null;
      const dedupByPart = new Map();
      if (Array.isArray(dedup?.per_part)) {
        dedup.per_part.forEach((dp) => {
          const k = dp?.id || dp?.part_id;
          if (k) dedupByPart.set(k, dp);
        });
      }
      const hasDedupTotals =
        dedup &&
        Number.isFinite(Number(dedup.unique_slices)) &&
        Number.isFinite(Number(dedup.total_slices));
      const dedupUnique = hasDedupTotals ? Number(dedup.unique_slices) : 0;
      const dedupTotal = hasDedupTotals ? Number(dedup.total_slices) : 0;
      const dedupPct = hasDedupTotals
        ? Number.isFinite(Number(dedup.saved_pct))
          ? Number(dedup.saved_pct)
          : (dedupTotal > 0 ? ((dedupTotal - dedupUnique) / dedupTotal) * 100 : 0)
        : 0;
      const dedupBadgeHtml = hasDedupTotals
        ? `<span class="v153-badge ${dedupPct > 0 ? "v153-badge-pass" : "v153-badge-info"}">Dedup: ${dedupUnique}/${dedupTotal} unique slices (${dedupPct > 0 ? `-${dedupPct.toFixed(1)}%` : "0.0%"})</span>`
        : "";

      paResult.hidden = false;
      paResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "PATH A READY", "ERR")}
          <strong>${esc(res.asset_id || "")}</strong>
          ${dedupBadgeHtml}
          <span class="v153-mono">parts=${esc(res.parts_count ?? parts.length)}${varTags ? ` · scale2x=[${varTags}]` : ""} · out=${esc(res.out_dir || "")}</span>
          ${res.zip_url ? `<a class="btn btn-xs btn-teal" href="${esc(res.zip_url)}" download>Download ZIP</a>` : ""}
        </div>
        ${
          parts.length
            ? `<table class="v153-table">
                <thead><tr><th>Part</th><th>Parent</th><th>Z Offset</th><th>Tight Rects</th><th>Unique/Total Slices</th></tr></thead>
                <tbody>
                  ${parts
                    .map((p, idx) => {
                      const dp = dedupByPart.get(p.id) || (Array.isArray(dedup?.per_part) ? dedup.per_part[idx] : null);
                      let sliceText = "--";
                      if (dp && dp.unique_slices != null && dp.total_slices != null) {
                        const pu = Number(dp.unique_slices);
                        const pt = Number(dp.total_slices);
                        const ps = Number.isFinite(Number(dp.saved_pct))
                          ? Number(dp.saved_pct)
                          : (pt > 0 ? ((pt - pu) / pt) * 100 : 0);
                        sliceText = `${pu}/${pt}${ps > 0 ? ` (-${ps.toFixed(1)}%)` : ""}`;
                      } else if (p.atlas?.unique_slices != null && p.atlas?.total_slices != null) {
                        sliceText = `${p.atlas.unique_slices}/${p.atlas.total_slices}`;
                      } else if (p.atlas?.tight_rects?.length != null) {
                        sliceText = String(p.atlas.tight_rects.length);
                      }
                      return `<tr>
                        <td class="v153-mono">${esc(p.id || "--")}</td>
                        <td class="v153-mono">${esc(p.parent_id || "root")}</td>
                        <td class="v153-mono">${esc(p.z_offset ?? 0)}</td>
                        <td class="v153-mono">${esc(p.atlas?.tight_rects?.length ?? "--")}</td>
                        <td class="v153-mono">${esc(sliceText)}</td>
                      </tr>`;
                    })
                    .join("")}
                </tbody>
              </table>`
            : ""
        }
      `;
      notify(`Path A exported (${res.parts_count ?? parts.length} parts).`, "info");
    } catch (err) {
      notify(`Path A export failed: ${err.message}`, "error");
    } finally {
      btnPa.disabled = false;
    }
  });

  // 3. Export Aseprite
  const btnAse = container.querySelector("#v153-btn-exp-ase");
  const aseResult = container.querySelector("#v153-ase-result");
  btnAse.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    btnAse.disabled = true;
    try {
      const res = await exportAseprite(src);
      aseResult.hidden = false;
      aseResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "ASEPRITE OK", "ERR")}
          <span class="v153-mono">${esc(res.file || "")} · ${esc(res.bytes ?? 0)} B · frames=${esc(res.frames ?? "--")} · parts=${esc(res.parts ?? "--")}</span>
          ${res.download_url ? `<a class="btn btn-xs btn-teal" href="${esc(res.download_url)}" download>Download .aseprite</a>` : ""}
        </div>
      `;
      notify("Aseprite file exported.", "info");
    } catch (err) {
      notify(`Aseprite export failed: ${err.message}`, "error");
    } finally {
      btnAse.disabled = false;
    }
  });

  // 4. Single-File HTML + Interactive Sandboxed iframe controlling window.VoxelViewer
  const btnHtml = container.querySelector("#v153-btn-exp-html");
  const htmlDl = container.querySelector("#v153-html-dl");
  const htmlModeSel = container.querySelector("#v153-html-mode");
  const htmlStepsWrap = container.querySelector("#v153-html-steps-wrap");
  const htmlStepsSel = container.querySelector("#v153-html-steps");
  const htmlCtrls = container.querySelector("#v153-html-controls");
  const frameWrap = container.querySelector("#v153-html-frame-wrap");
  const clipSelect = container.querySelector("#v153-vv-clip");
  const seekSlider = container.querySelector("#v153-vv-seek");
  const seekVal = container.querySelector("#v153-vv-seek-val");
  const moodBtns = container.querySelectorAll("#v153-vv-moods [data-vv-mood]");
  const cursorLightChk = container.querySelector("#v153-vv-cursor-light");
  const metricsBar = container.querySelector("#v153-vv-metrics");
  const btnMetrics = container.querySelector("#v153-vv-metrics-btn");

  htmlModeSel.addEventListener("change", () => {
    htmlStepsWrap.hidden = htmlModeSel.value !== "canvas2d";
  });

  let activeIframe = null;

  function applyMetrics(m) {
    if (!m || typeof m !== "object") return;
    metricsBar.hidden = false;
    const clips = Array.isArray(m.clips) ? m.clips : [];
    if (clips.length && clipSelect.options.length !== clips.length) {
      clipSelect.innerHTML = clips.map((c) => `<option value="${esc(c)}">${esc(c)}</option>`).join("");
    }
    if (m.activeClip && clipSelect.value !== m.activeClip) {
      clipSelect.value = m.activeClip;
    }
    const extra2d = m.mode === "canvas2d"
      ? ` | Mode: Canvas2D | Angles: ${m.cachedAngles ?? 0}/${m.turntableSteps ?? "--"} | Spans: ${m.spanCount ?? "--"}`
      : "";
    metricsBar.textContent = `Asset: ${m.assetId || "--"} | Clip: ${m.activeClip || "--"} (${fmtNum(m.clipTime, 2)}s) | Mood: ${m.mood || "--"} | Parts: ${m.partCount ?? "--"} | FPS: ${fmtNum(m.fps, 1)}${extra2d}`;
  }

  function sendViewerCommand(action, value) {
    if (!activeIframe) return;
    // Try direct handle first when same-origin sandbox allows it
    try {
      const vv = activeIframe.contentWindow?.VoxelViewer;
      if (vv && typeof vv[action] === "function") {
        const out = action === "getMetrics" ? vv.getMetrics() : vv[action](value);
        if (action === "getMetrics" && out) applyMetrics(out);
        else if (typeof vv.getMetrics === "function") applyMetrics(vv.getMetrics());
        return;
      }
    } catch (_) {
      // Cross-origin or opaque sandbox: fall through to postMessage
    }
    try {
      activeIframe.contentWindow?.postMessage(
        { type: "voxel-viewer:command", action, value, requestId: reqSeq++ },
        "*"
      );
    } catch (_) {}
  }

  window.addEventListener("message", (ev) => {
    if (!activeIframe || ev.source !== activeIframe.contentWindow) return;
    const msg = ev.data;
    if (msg && msg.type === "voxel-viewer:state" && msg.metrics) {
      applyMetrics(msg.metrics);
    }
  });

  clipSelect.addEventListener("change", () => sendViewerCommand("setClip", clipSelect.value));
  seekSlider.addEventListener("input", () => {
    const t = Number(seekSlider.value) || 0;
    seekVal.textContent = `${t.toFixed(2)}s`;
    sendViewerCommand("seek", t);
  });
  moodBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      const mood = btn.dataset.vvMood || "noon";
      moodBtns.forEach((b) => b.classList.toggle("active", b === btn));
      sendViewerCommand("setMood", mood);
    });
  });
  cursorLightChk.addEventListener("change", () => {
    sendViewerCommand("setCursorLight", cursorLightChk.checked);
  });
  btnMetrics.addEventListener("click", () => sendViewerCommand("getMetrics"));

  btnHtml.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    const title = container.querySelector("#v153-html-title").value.trim();
    const mode = htmlModeSel.value || "webgl2";
    const steps = Number(htmlStepsSel.value) || 48;

    btnHtml.disabled = true;
    try {
      const res = await exportSingleHtml({
        ...src,
        mode,
        ...(mode === "canvas2d" ? { steps } : {}),
        ...(title ? { title } : {})
      });
      if (res.download_url) {
        htmlDl.href = res.download_url;
        htmlDl.hidden = false;
      }
      htmlCtrls.hidden = false;
      frameWrap.innerHTML = "";
      const iframe = document.createElement("iframe");
      iframe.className = "v153-viewer-iframe";
      iframe.setAttribute("sandbox", "allow-scripts allow-same-origin");
      iframe.setAttribute("title", res.asset_id || "VoxelViewer Preview");
      if (typeof res.html === "string" && res.html.length > 0) {
        iframe.srcdoc = res.html;
      } else if (res.download_url) {
        iframe.src = res.download_url;
      }
      iframe.addEventListener("load", () => {
        setTimeout(() => sendViewerCommand("getMetrics"), 250);
      });
      frameWrap.appendChild(iframe);
      activeIframe = iframe;
      notify(`Single-File HTML exported (${res.bytes ?? 0} B).`, "info");
    } catch (err) {
      notify(`Single HTML export failed: ${err.message}`, "error");
    } finally {
      btnHtml.disabled = false;
    }
  });

  return {
    setAssetPath(p) {
      const el = container.querySelector("#v153-exp-path");
      if (el && p) el.value = p;
    }
  };
}
