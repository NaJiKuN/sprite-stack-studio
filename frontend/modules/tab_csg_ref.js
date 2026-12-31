/**
 * VoxelStack Studio v1.5.6 — CSG Builder, Mode Grid-Snap Refine & Look-Round 6-Pass Strip Tab
 */

import {
  csgBuild,
  plyBuild,
  llmAuthorCheck,
  refRefine,
  refLookRound,
  validateAsset,
  buildFormData,
  toPngDataUrl,
  safeAssetUrl
} from "./api_client.js?v=280";

const BODY_PLANS = [
  { id: "biped_trooper", label: "Biped Trooper (Infantry)" },
  { id: "quadruped_mech", label: "Quadruped Mech (Walker)" },
  { id: "tracked_hull", label: "Tracked Hull (Armor)" },
  { id: "vtol_craft", label: "VTOL Craft (Aircraft)" },
  { id: "turret_bunker", label: "Turret Bunker (Defense)" }
];

const SURFACE_PATTERNS = [
  { id: "panel_seams", label: "Panel Seams" },
  { id: "rivet_trim", label: "Rivet Trim" },
  { id: "bayer_weathering", label: "Bayer Weathering" }
];

const DEFAULT_VSCSG_SNIPPET = JSON.stringify(
  {
    schema: "vscsg/2",
    asset_id: "custom_crate",
    voxel_size: 1.0,
    parts: [
      {
        id: "body",
        ops: [
          { op: "box", center: [0, 0, 8], size: [18, 18, 16], color: "#5e6a75" },
          { op: "box", center: [0, 0, 16.5], size: [14, 14, 2], color: "#38b2ac", team: true }
        ]
      }
    ]
  },
  null,
  2
);

const DEFAULT_VSPLY_SNIPPET = JSON.stringify(
  {
    schema: "vsply/1",
    asset_id: "starter_turret",
    role: "turret",
    canonical_dz: 1.0,
    default_elev_deg: 42.8,
    solid_interior: true,
    legend: {
      ".": null,
      "D": { color: "#232a32", material_id: 5 },
      "A": { color: "#586675", material_id: 0 },
      "M": { color: "#8e9ba8", material_id: 2 },
      "L": { color: "#b8c2cc", material_id: 6 },
      "T": { color: "#3dadea", team: 1.0, material_id: 1 },
      "E": { color: "#45e6ff", emissive: 0.95, material_id: 15 }
    },
    parts: [
      {
        id: "base",
        parent_id: null,
        attach_xyz: [0, 0, 0],
        layers: [
          {
            op: "ascii_grid",
            grid: [
              "..DDDDDD..",
              ".DDDDDDDD.",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              ".DDDDDDDD.",
              "..DDDDDD.."
            ],
            extrude: 3
          },
          {
            op: "ascii_grid",
            grid: [
              "...TTTT...",
              "..AATTTT..",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              "..AATTTT..",
              "...TTTT..."
            ],
            extrude: 3
          }
        ]
      },
      {
        id: "turret",
        parent_id: "base",
        attach_xyz: [0, 0, 5.0],
        layers: [
          {
            op: "ascii_grid",
            grid: [
              "..AAAAA..",
              ".AAAAAAA.",
              "TTAAAAATT",
              "TTAAAAATT",
              "TTAAAAATT",
              "TTAAAAATT",
              "TTAAAAATT",
              ".AAAAAAA.",
              "..AAAAA.."
            ],
            extrude: 3
          },
          {
            op: "ascii_grid",
            grid: [
              ".........",
              "..LLLLL..",
              ".LLLLLLL.",
              ".LLLLLLL.",
              ".LLLLLLL.",
              ".LLEEELL.",
              "..LEEEL..",
              "...EEE...",
              "........."
            ],
            extrude: 2
          }
        ]
      },
      {
        id: "gun",
        parent_id: "turret",
        attach_xyz: [0, 2.0, 2.0],
        layers: [
          {
            op: "ascii_grid",
            grid: ["MM", "MM", "DD", "DD", "DD", "DD", "LL", "LL"],
            extrude: 2,
            offset_xy: [0, 3]
          }
        ]
      }
    ],
    sockets: [
      {
        id: "muzzle_0",
        parent_id: "gun",
        kind: "muzzle",
        local_offset_px: [0.0, 7.0],
        local_z_px: 1.0,
        yaw_deg: 0.0,
        fire_group: "main"
      }
    ]
  },
  null,
  2
);

function esc(val) {
  return String(val ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function fmtNum(v, digits = 3) {
  const n = Number(v);
  return Number.isFinite(n) ? n.toFixed(digits) : "--";
}

function fmtPct(v, digits = 1) {
  const n = Number(v);
  return Number.isFinite(n) ? `${(n * 100).toFixed(digits)}%` : "--";
}

function badgeHtml(ok, passText = "PASS", warnText = "WARN") {
  const cls = ok ? "v153-badge v153-badge-pass" : "v153-badge v153-badge-warn";
  return `<span class="${cls}">${esc(ok ? passText : warnText)}</span>`;
}

function severityBadgeHtml(severity) {
  const sev = String(severity || "info").toUpperCase();
  let cls = "v153-badge v153-badge-info";
  if (sev === "ERROR" || sev === "FAIL") cls = "v153-badge v153-badge-error";
  else if (sev === "WARN" || sev === "WARNING") cls = "v153-badge v153-badge-warn";
  else if (sev === "OK" || sev === "PASS") cls = "v153-badge v153-badge-pass";
  return `<span class="${cls}">${esc(sev)}</span>`;
}

function renderDiagnosticCardsHtml(diagnostics) {
  const list = Array.isArray(diagnostics) ? diagnostics : [];
  if (!list.length) return "";
  return `
    <div class="v153-diag-list">
      ${list
        .map((d) => {
          const item = typeof d === "string" ? { code: "DIAG", severity: "info", message: d } : (d || {});
          const hint = item.repair_hint ? String(item.repair_hint) : "";
          return `
            <div class="v153-diag-card">
              <div class="v153-diag-head">
                ${severityBadgeHtml(item.severity)}
                <code class="v153-diag-code">${esc(item.code || "DIAG")}</code>
              </div>
              <div class="v153-diag-msg">${esc(item.message || "")}</div>
              ${hint ? `<div class="v153-repair-hint"><strong>Repair Hint:</strong> ${esc(hint)}</div>` : ""}
            </div>
          `;
        })
        .join("")}
    </div>
  `;
}

export function initCsgRefTab(container, ctx = {}) {
  if (!container) return null;

  const notify = (msg, kind = "info") => ctx.showToast?.(msg, kind);
  const onAssetPath = (p) => {
    if (!p) return;
    const lrPathEl = container.querySelector("#v153-lr-path");
    if (lrPathEl) lrPathEl.value = p;
    ctx.setActiveVsvoxPath?.(p);
  };

  container.innerHTML = `
    <div class="v153-grid-2">
      <!-- LEFT: CSG Builder + Mode Grid-Snap Refine -->
      <div class="v153-col">
        <section class="v153-card">
          <header class="v153-card-head">
            <span class="v153-card-title">CSG Builder (BODY_PLANS &amp; vscsg/2)</span>
            <div class="seg-group seg-group-xs" id="v153-csg-mode">
              <button class="seg-btn active" type="button" data-csg-mode="plan">Body Plan</button>
              <button class="seg-btn" type="button" data-csg-mode="raw">Raw vscsg/2</button>
              <button class="seg-btn" type="button" data-csg-mode="ply">vsply/1 Slices</button>
            </div>
          </header>

          <div id="v153-csg-plan-pane" class="v153-stack">
            <div class="v153-row">
              <label class="v153-field">
                <span>Body Plan</span>
                <select id="v153-body-plan" class="cad-select">
                  ${BODY_PLANS.map((p) => `<option value="${p.id}">${esc(p.label)}</option>`).join("")}
                </select>
              </label>
              <label class="v153-field">
                <span>Asset ID (optional)</span>
                <input id="v153-csg-asset-id" class="cad-input" type="text" placeholder="auto from plan" />
              </label>
            </div>

            <div class="v153-row">
              <label class="v153-field">
                <span>Scale</span>
                <input id="v153-csg-scale" class="cad-input" type="number" step="0.1" min="0.25" max="4.0" value="1.0" />
              </label>
              <label class="v153-field">
                <span>Pattern Seed</span>
                <input id="v153-csg-seed" class="cad-input" type="number" step="1" min="0" max="99999" value="1" />
              </label>
            </div>

            <div class="v153-check-row">
              <span class="v153-mini-lbl">Surface Patterns:</span>
              ${SURFACE_PATTERNS.map(
                (pat) => `
                  <label class="v153-check">
                    <input type="checkbox" class="cad-check" data-surface-pattern="${pat.id}" checked />
                    <span>${esc(pat.label)}</span>
                  </label>
                `
              ).join("")}
            </div>
          </div>

          <div id="v153-csg-raw-pane" class="v153-stack" hidden>
            <label class="v153-field">
              <span>Raw vscsg/2 JSON Spec</span>
              <textarea id="v153-csg-raw-json" class="cad-input v153-code-area" rows="8">${esc(DEFAULT_VSCSG_SNIPPET)}</textarea>
            </label>
          </div>

          <div id="v153-csg-ply-pane" class="v153-stack" hidden>
            <label class="v153-field">
              <span>Declarative vsply/1 Slice Spec (JSON)</span>
              <textarea id="v153-ply-raw-json" class="cad-input v153-code-area" rows="11">${esc(DEFAULT_VSPLY_SNIPPET)}</textarea>
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-csg-build" class="btn btn-primary btn-sm" type="button">Build CSG (.vsvox)</button>
            <button id="v153-btn-ply-build" class="btn btn-primary btn-sm" type="button" hidden>Build PLY (.vsvox)</button>
            <button id="v153-btn-author-check" class="btn btn-teal btn-sm" type="button">Run Author-Check</button>
            <button id="v153-btn-validate-asset" class="btn btn-sm" type="button">Validate Asset</button>
            <select id="v153-validate-role" class="cad-select v153-inline-select" title="Validation role">
              <option value="any">role: any</option>
              <option value="infantry">infantry</option>
              <option value="vehicle">vehicle</option>
              <option value="aircraft">aircraft</option>
              <option value="turret">turret</option>
              <option value="building">building</option>
            </select>
          </div>

          <div id="v153-csg-result" class="v153-result-box" hidden></div>
          <div id="v153-author-check-result" class="v153-result-box" hidden></div>
        </section>

        <section class="v153-card">
          <header class="v153-card-head">
            <span class="v153-card-title">Inverse Ref Refine &amp; Mode Grid-Snap</span>
            <label class="v153-check">
              <input id="v153-ref-grid-snap" class="cad-check" type="checkbox" checked />
              <span>Mode Grid-Snap</span>
            </label>
          </header>

          <div class="v153-stack">
            <div class="v153-row">
              <label class="v153-field">
                <span>Reference Image (PNG/WEBP)</span>
                <input id="v153-ref-file" class="cad-input" type="file" accept="image/png,image/jpeg,image/webp" />
              </label>
              <label class="v153-field">
                <span>Or Reference Path</span>
                <input id="v153-ref-path" class="cad-input" type="text" placeholder="uploads/ref.png" />
              </label>
            </div>

            <div class="v153-row v153-row-3">
              <label class="v153-field">
                <span>Art Scale (0 = auto)</span>
                <input id="v153-ref-scale" class="cad-input" type="number" min="0" max="16" step="1" value="0" />
              </label>
              <label class="v153-field">
                <span>Yaw (°)</span>
                <input id="v153-ref-yaw" class="cad-input" type="number" step="5" value="45" />
              </label>
              <label class="v153-field">
                <span>Elev (°)</span>
                <input id="v153-ref-elev" class="cad-input" type="number" step="0.5" value="42.8" />
              </label>
            </div>

            <div class="v153-actions">
              <button id="v153-btn-ref-refine" class="btn btn-teal btn-sm" type="button">Run Refine + Grid-Snap</button>
              <label class="v153-check">
                <input id="v153-ref-mirror-x" class="cad-check" type="checkbox" checked />
                <span>Mirror X</span>
              </label>
            </div>
          </div>

          <div id="v153-ref-result" class="v153-result-box" hidden></div>
        </section>
      </div>

      <!-- RIGHT: Look-Round 6-Pass Strip & 5 Automated Audit Gauges -->
      <div class="v153-col">
        <section class="v153-card v153-card-stretch">
          <header class="v153-card-head">
            <span class="v153-card-title">Look-Round 6-Pass Strip &amp; 5-Metric Audit</span>
            <span class="v153-pass-legend">Albedo · Normal · Depth · Emissive · AO-Light · Final</span>
          </header>

          <div class="v153-row">
            <label class="v153-field v153-field-grow">
              <span>.vsvox Path (or leave blank to use Raw CSG JSON)</span>
              <input id="v153-lr-path" class="cad-input" type="text" value="adapters/godot/vertical_slice/assets/grizzly_v2.vsvox" />
            </label>
            <label class="v153-field v153-field-sm">
              <span>Yaw (°)</span>
              <input id="v153-lr-yaw" class="cad-input" type="number" step="5" value="45" />
            </label>
            <label class="v153-field v153-field-sm">
              <span>Elev (°)</span>
              <input id="v153-lr-elev" class="cad-input" type="number" step="0.5" value="42.8" />
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-look-round" class="btn btn-primary btn-sm" type="button">Render Look-Round 6-Pass Strip</button>
          </div>

          <div class="v153-strip-stage" id="v153-lr-strip-wrap">
            <div class="v153-empty-hint">Run Look-Round to inspect 1× native &amp; 4× NEAREST 6-pass strip</div>
          </div>

          <div class="v153-gauges-grid" id="v153-lr-gauges">
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>1. Baked Shadow Audit</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">Raw albedo vs directional N·L / AO correlation</div>
            </div>
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>2. Orphan Speckle Ratio</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">1× isolated pixels (Oklab ΔE &gt; 0.08 vs 8-neighbors)</div>
            </div>
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>3. Oklab L-Span (1× Final)</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">L_p95 − L_p05 readability contrast (warn &lt; 0.18)</div>
            </div>
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>4. Flat Cutout Mass</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">4-connected flat regions &gt; 2.5% silhouette area</div>
            </div>
            <div class="v153-gauge-card v153-gauge-wide">
              <div class="v153-gauge-top"><span>5. Stack Angles Audit (28° &amp; 42.8°)</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">Low-angle gap ratio @ 28°, recommended sub-draws &amp; 42.8° silhouette fill</div>
            </div>
          </div>
        </section>
      </div>
    </div>
  `;

  let csgMode = "plan";
  const modeBtns = container.querySelectorAll("#v153-csg-mode [data-csg-mode]");
  const planPane = container.querySelector("#v153-csg-plan-pane");
  const rawPane = container.querySelector("#v153-csg-raw-pane");
  const plyPane = container.querySelector("#v153-csg-ply-pane");
  const btnBuild = container.querySelector("#v153-btn-csg-build");
  const btnPlyBuild = container.querySelector("#v153-btn-ply-build");

  modeBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      csgMode = btn.dataset.csgMode || "plan";
      modeBtns.forEach((b) => b.classList.toggle("active", b === btn));
      planPane.hidden = csgMode !== "plan";
      rawPane.hidden = csgMode !== "raw";
      plyPane.hidden = csgMode !== "ply";
      btnBuild.hidden = csgMode === "ply";
      btnPlyBuild.hidden = csgMode !== "ply";
    });
  });

  // Build CSG
  const csgResult = container.querySelector("#v153-csg-result");
  btnBuild.addEventListener("click", async () => {
    btnBuild.disabled = true;
    try {
      let payload;
      if (csgMode === "plan") {
        const body_plan = container.querySelector("#v153-body-plan").value;
        const assetIdRaw = container.querySelector("#v153-csg-asset-id").value.trim();
        const scale = Number(container.querySelector("#v153-csg-scale").value) || 1.0;
        const seed = Number(container.querySelector("#v153-csg-seed").value) || 1;
        const patterns = Array.from(container.querySelectorAll("[data-surface-pattern]:checked")).map(
          (el) => el.dataset.surfacePattern
        );
        payload = {
          body_plan,
          surface_patterns: patterns,
          overrides: {
            scale,
            surface_patterns: patterns,
            surface_pattern_seed: seed,
            ...(assetIdRaw ? { asset_id: assetIdRaw } : {})
          },
          ...(assetIdRaw ? { asset_id: assetIdRaw } : {})
        };
      } else {
        let spec;
        try {
          spec = JSON.parse(container.querySelector("#v153-csg-raw-json").value);
        } catch (parseErr) {
          notify(`Invalid vscsg/2 JSON: ${parseErr.message}`, "error");
          return;
        }
        payload = { spec };
      }

      const res = await csgBuild(payload);
      const outPath = res.vsvox_rel_path || res.vsvox_path || "";
      onAssetPath(outPath);

      const dlUrl = safeAssetUrl(res.download_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);

      csgResult.hidden = false;
      csgResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "BUILT", "ERR")}
          <strong>${esc(res.asset_id || "asset")}</strong>
          <span class="v153-mono">${esc(res.bytes ?? 0)} B · ${fmtNum(res.elapsed_ms, 1)} ms</span>
          ${dlUrl ? `<a class="btn btn-xs btn-teal" href="${esc(dlUrl)}" download>Download .vsvox</a>` : ""}
        </div>
        ${outPath ? `<div class="v153-mono v153-path-line">${esc(outPath)}</div>` : ""}
        ${
          previewSrc
            ? `<div class="v153-preview-row"><img class="v153-pixel-img" src="${esc(previewSrc)}" alt="CSG Preview" /></div>`
            : ""
        }
      `;
      notify(`Built CSG asset ${res.asset_id || ""}`, "info");
    } catch (err) {
      notify(`CSG build failed: ${err.message}`, "error");
    } finally {
      btnBuild.disabled = false;
    }
  });

  // Build PLY (vsply/1)
  btnPlyBuild.addEventListener("click", async () => {
    let spec;
    try {
      spec = JSON.parse(container.querySelector("#v153-ply-raw-json").value);
    } catch (parseErr) {
      notify(`Invalid vsply/1 JSON: ${parseErr.message}`, "error");
      return;
    }
    btnPlyBuild.disabled = true;
    try {
      const res = await plyBuild({ spec });
      const outPath = res.vsvox_rel_path || res.vsvox_path || "";
      onAssetPath(outPath);
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      const diags = Array.isArray(res.diagnostics) ? res.diagnostics : [];

      const dlUrl = safeAssetUrl(res.download_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);

      csgResult.hidden = false;
      csgResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "PLY BUILT", "ERR")}
          <strong>${esc(res.asset_id || "ply_asset")}</strong>
          <span class="v153-mono">${esc(res.bytes ?? 0)} B · ${fmtNum(res.elapsed_ms, 1)} ms</span>
          ${dlUrl ? `<a class="btn btn-xs btn-teal" href="${esc(dlUrl)}" download>Download .vsvox</a>` : ""}
        </div>
        ${outPath ? `<div class="v153-mono v153-path-line">${esc(outPath)}</div>` : ""}
        ${
          previewSrc
            ? `<div class="v153-preview-row"><img class="v153-pixel-img" src="${esc(previewSrc)}" alt="PLY Preview" /></div>`
            : ""
        }
        ${renderDiagnosticCardsHtml(diags)}
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
      notify(`Built PLY asset ${res.asset_id || ""}`, "info");
    } catch (err) {
      const valDiags = err.payload?.detail?.validation?.diagnostics;
      if (Array.isArray(valDiags) && valDiags.length) {
        csgResult.hidden = false;
        csgResult.innerHTML = `
          <div class="v153-res-row">
            ${severityBadgeHtml("error")}
            <strong>PLY build rejected</strong>
          </div>
          ${renderDiagnosticCardsHtml(valDiags)}
        `;
      }
      notify(`PLY build failed: ${err.message}`, "error");
    } finally {
      btnPlyBuild.disabled = false;
    }
  });

  // Unified LLM Author-Check
  const btnAuthorCheck = container.querySelector("#v153-btn-author-check");
  const authorCheckResult = container.querySelector("#v153-author-check-result");
  btnAuthorCheck.addEventListener("click", async () => {
    const role = container.querySelector("#v153-validate-role").value;
    let payload = { role };

    if (csgMode === "ply") {
      try {
        payload.spec = JSON.parse(container.querySelector("#v153-ply-raw-json").value);
      } catch (e) {
        notify(`Invalid vsply/1 JSON: ${e.message}`, "error");
        return;
      }
    } else if (csgMode === "raw") {
      try {
        payload.spec = JSON.parse(container.querySelector("#v153-csg-raw-json").value);
      } catch (e) {
        notify(`Invalid vscsg/2 JSON: ${e.message}`, "error");
        return;
      }
    } else {
      const vsvox_path = container.querySelector("#v153-lr-path").value.trim();
      if (!vsvox_path) {
        notify("Enter a .vsvox path or switch to Raw vscsg/2 / vsply/1 Slices.", "warn");
        return;
      }
      payload.vsvox_path = vsvox_path;
    }

    btnAuthorCheck.disabled = true;
    try {
      const res = await llmAuthorCheck(payload);
      const sum = res.audit_summary || {};
      const diags = Array.isArray(res.diagnostics) ? res.diagnostics : [];
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      const hasSummary = Object.keys(sum).length > 0;
      const stripSrc = toPngDataUrl(res.strip_png_b64);

      const bakedOk = sum.baked_warn === undefined ? true : !sum.baked_warn;
      const lSpan = Number(sum.oklab_l_span);
      const lSpanOk = Number.isFinite(lSpan) ? lSpan >= 0.18 : true;
      const speckle = Number(sum.orphan_speckle_ratio);
      const speckleOk = Number.isFinite(speckle) ? speckle <= 0.03 : true;
      const flatCut = Number(sum.flat_cutout_mass_ratio);
      const flatOk = Number.isFinite(flatCut) ? flatCut <= 0.025 : true;
      const gap28 = Number(sum.gap28);
      const gapOk = Number.isFinite(gap28) ? gap28 <= 0.08 : true;

      authorCheckResult.hidden = false;
      authorCheckResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "PASS", "WARN")}
          <strong>${esc(res.asset_id || "asset")}</strong>
          <span class="v153-badge v153-badge-info">${esc(res.source_schema || "vsvox")}</span>
          <span class="v153-mono">${fmtNum(res.elapsed_ms, 1)} ms</span>
        </div>
        ${stripSrc ? `<div class="v153-preview-row"><img class="v153-strip-img v153-ac-strip" src="${esc(stripSrc)}" alt="Author-Check 6-Pass Strip" /></div>` : ""}
        ${
          hasSummary
            ? `<div class="v153-metric-strip">
                <span class="v153-metric-pill ${bakedOk ? "is-pass" : "is-warn"}">Baked Shadow: <strong>${bakedOk ? "OK" : "WARN"}</strong>${sum.baked_mode ? ` (${esc(sum.baked_mode)})` : ""}</span>
                <span class="v153-metric-pill ${lSpanOk ? "is-pass" : "is-warn"}">L-Span: <strong>${fmtNum(sum.oklab_l_span, 3)}</strong></span>
                <span class="v153-metric-pill ${speckleOk ? "is-pass" : "is-warn"}">Speckle: <strong>${fmtPct(sum.orphan_speckle_ratio, 2)}</strong></span>
                <span class="v153-metric-pill ${flatOk ? "is-pass" : "is-warn"}">Flat Cutout: <strong>${fmtPct(sum.flat_cutout_mass_ratio, 2)}</strong></span>
                <span class="v153-metric-pill ${gapOk ? "is-pass" : "is-warn"}">28° Gap: <strong>${fmtPct(sum.gap28, 2)}</strong>${sum.sub_draws != null ? ` (sub=${esc(sum.sub_draws)})` : ""}</span>
              </div>`
            : ""
        }
        ${diags.length ? renderDiagnosticCardsHtml(diags) : (res.ok ? `<div class="v153-empty-hint">No diagnostic issues reported.</div>` : "")}
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
      notify(
        `Author-check ${res.ok ? "PASS" : "WARN"} (${res.asset_id || "asset"}).`,
        res.ok ? "info" : "warn"
      );
    } catch (err) {
      authorCheckResult.hidden = false;
      authorCheckResult.innerHTML = `<div class="v153-msg-err">Author-check failed: ${esc(err.message)}</div>`;
      notify(`Author-check failed: ${err.message}`, "error");
    } finally {
      btnAuthorCheck.disabled = false;
    }
  });

  // Validate Asset
  const btnValidate = container.querySelector("#v153-btn-validate-asset");
  btnValidate.addEventListener("click", async () => {
    const vsvox_path = container.querySelector("#v153-lr-path").value.trim();
    const role = container.querySelector("#v153-validate-role").value;
    if (!vsvox_path) {
      notify("Enter a .vsvox path to validate.", "warn");
      return;
    }
    btnValidate.disabled = true;
    try {
      const res = await validateAsset({ vsvox_path, role });
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      csgResult.hidden = false;
      csgResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok) && errs.length === 0, "VALID", "ISSUES")}
          <span class="v153-mono">role=${esc(res.role || role)} · parts=${esc(res.parts ?? "--")} · team=${fmtPct(res.team_mask_ratio)} · ${esc(res.bytes ?? 0)} B</span>
        </div>
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
    } catch (err) {
      notify(`Validate failed: ${err.message}`, "error");
    } finally {
      btnValidate.disabled = false;
    }
  });

  // Inverse Ref Refine + Mode Grid-Snap
  const btnRefine = container.querySelector("#v153-btn-ref-refine");
  const refResult = container.querySelector("#v153-ref-result");
  btnRefine.addEventListener("click", async () => {
    const fileInput = container.querySelector("#v153-ref-file");
    const refFile = fileInput.files?.[0] || null;
    const refPath = container.querySelector("#v153-ref-path").value.trim();
    if (!refFile && !refPath) {
      notify("Select a reference PNG or specify a reference path.", "warn");
      return;
    }
    const mode_grid_snap = container.querySelector("#v153-ref-grid-snap").checked;
    const artScaleVal = Number(container.querySelector("#v153-ref-scale").value) || 0;
    const yaw = Number(container.querySelector("#v153-ref-yaw").value) || 45.0;
    const elev = Number(container.querySelector("#v153-ref-elev").value) || 42.8;
    const mirror_x = container.querySelector("#v153-ref-mirror-x").checked;

    btnRefine.disabled = true;
    try {
      let body;
      if (refFile) {
        const fields = {
          mode_grid_snap: mode_grid_snap ? "true" : "false",
          yaw,
          elev,
          mirror_x: mirror_x ? "true" : "false"
        };
        if (artScaleVal > 0) fields.art_scale = artScaleVal;
        body = buildFormData(fields, { ref_file: refFile });
      } else {
        body = {
          ref_path: refPath,
          mode_grid_snap,
          yaw,
          elev,
          mirror_x,
          ...(artScaleVal > 0 ? { art_scale: artScaleVal } : {})
        };
      }
      const res = await refRefine(body);
      const gs = res.grid_snap || {};
      const snappedSrc = toPngDataUrl(res.snapped_png_b64);
      const criticSrc = toPngDataUrl(res.critic_sheet_b64);
      refResult.hidden = false;
      refResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "REFINED", "ERR")}
          <span class="v153-mono">grid_snap=${res.mode_grid_snap ? "ON" : "OFF"} · scale=${esc(gs.scale ?? "--")} · phase=(${esc(gs.phase_x ?? 0)},${esc(gs.phase_y ?? 0)})</span>
        </div>
        <div class="v153-preview-row">
          ${snappedSrc ? `<img class="v153-pixel-img" src="${esc(snappedSrc)}" alt="Snapped Ref" />` : ""}
          ${criticSrc ? `<img class="v153-pixel-img" src="${esc(criticSrc)}" alt="Critic Sheet" />` : ""}
        </div>
      `;
      if (res.vsvox_rel_path || res.vsvox_path) {
        onAssetPath(res.vsvox_rel_path || res.vsvox_path);
      }
      notify("Inverse ref refine complete.", "info");
    } catch (err) {
      notify(`Ref refine failed: ${err.message}`, "error");
    } finally {
      btnRefine.disabled = false;
    }
  });

  // Look-Round 6-Pass Strip
  const btnLookRound = container.querySelector("#v153-btn-look-round");
  const stripWrap = container.querySelector("#v153-lr-strip-wrap");
  const gaugesWrap = container.querySelector("#v153-lr-gauges");

  function renderAuditGauges(audit = {}) {
    const bs = audit.baked_shadow_audit || {};
    const bsOk = !bs.warning_flagged;

    const speckle = Number(audit.orphan_speckle_ratio);
    const speckleOk = Number.isFinite(speckle) ? speckle <= 0.03 : true;

    const lSpan = Number(audit.oklab_l_span);
    const lSpanOk = audit.oklab_l_span_warning !== undefined
      ? !audit.oklab_l_span_warning
      : (Number.isFinite(lSpan) ? lSpan >= 0.18 : true);

    const flatMass = Number(audit.flat_cutout_mass_ratio);
    const flatMax = Number(audit.flat_cutout_max_region_ratio);
    const flatOk = audit.flat_cutout_warning !== undefined
      ? !audit.flat_cutout_warning
      : (Number.isFinite(flatMass) ? flatMass <= 0.025 : true);

    const ang = audit.angle_audit || {};
    const gap28 = Number(ang.low_angle_gap_ratio_28deg);
    const subDraws = ang.recommended_sub_draws ?? "--";
    const fill42 = Number(ang.silhouette_fill_ratio_42deg);
    const angOk = Number.isFinite(gap28) ? gap28 <= 0.08 : true;

    gaugesWrap.innerHTML = `
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>1. Baked Shadow Audit</span>${badgeHtml(bsOk)}</div>
        <div class="v153-gauge-val">corr = ${fmtNum(bs.baked_shadow_corr, 3)}</div>
        <div class="v153-gauge-sub">Source: ${esc(audit.source_kind || "vsvox")}</div>
      </div>
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>2. Orphan Speckle Ratio</span>${badgeHtml(speckleOk)}</div>
        <div class="v153-gauge-val">${fmtPct(speckle, 2)}</div>
        <div class="v153-gauge-sub">1× Oklab ΔE &gt; 0.08 isolated pixels</div>
      </div>
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>3. Oklab L-Span (1× Final)</span>${badgeHtml(lSpanOk)}</div>
        <div class="v153-gauge-val">${fmtNum(lSpan, 3)}</div>
        <div class="v153-gauge-sub">Threshold &gt;= 0.18 contrast span</div>
      </div>
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>4. Flat Cutout Mass</span>${badgeHtml(flatOk)}</div>
        <div class="v153-gauge-val">${fmtPct(flatMass, 2)} (max ${fmtPct(flatMax, 2)})</div>
        <div class="v153-gauge-sub">4-connected flat regions &gt; 2.5% area</div>
      </div>
      <div class="v153-gauge-card v153-gauge-wide">
        <div class="v153-gauge-top"><span>5. Stack Angles Audit (28° &amp; 42.8°)</span>${badgeHtml(angOk)}</div>
        <div class="v153-gauge-val">28° gap: ${fmtPct(gap28, 2)} · sub_draws: ${esc(subDraws)} · 42.8° fill: ${fmtPct(fill42, 1)}</div>
        <div class="v153-gauge-sub">Flat-slice projection vs DDA reference</div>
      </div>
    `;
  }

  btnLookRound.addEventListener("click", async () => {
    const vsvox_path = container.querySelector("#v153-lr-path").value.trim();
    const yaw = Number(container.querySelector("#v153-lr-yaw").value) || 45.0;
    const elev = Number(container.querySelector("#v153-lr-elev").value) || 42.8;

    const payload = { yaw, elev };
    if (vsvox_path) {
      payload.vsvox_path = vsvox_path;
    } else {
      try {
        payload.spec = JSON.parse(container.querySelector("#v153-csg-raw-json").value);
      } catch (e) {
        notify("Provide a .vsvox path or valid Raw vscsg/2 JSON.", "warn");
        return;
      }
    }

    btnLookRound.disabled = true;
    try {
      const res = await refLookRound(payload);
      const stripSrc = toPngDataUrl(res.strip_png_b64);
      if (stripSrc) {
        stripWrap.innerHTML = `
          <img class="v153-strip-img" src="${esc(stripSrc)}" alt="Look-Round 6-Pass Strip" />
        `;
      }
      renderAuditGauges(res.audit || {});
      notify(`Look-Round strip rendered (${res.asset_id || "asset"}).`, "info");
    } catch (err) {
      notify(`Look-Round failed: ${err.message}`, "error");
    } finally {
      btnLookRound.disabled = false;
    }
  });

  return {
    setAssetPath(p) {
      const el = container.querySelector("#v153-lr-path");
      if (el && p) el.value = p;
    }
  };
}
