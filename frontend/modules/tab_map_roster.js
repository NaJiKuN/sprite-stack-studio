/**
 * VoxelStack Studio v1.5.3 — Multi-Biome RTS Map Generator/Validator & Dual-Atlas Roster Tab
 */

import { mapsGenerate, mapsValidate, rosterBuild } from "./api_client.js?v=268";

const BIOME_OPTIONS = [
  { id: "temperate", label: "Temperate Valley (temperate)" },
  { id: "arid", label: "Arid Canyon / Desert (arid)" },
  { id: "arctic", label: "Snow Ridge / Arctic (arctic)" },
  { id: "urban", label: "Urban Ruins (urban)" },
  { id: "archipelago", label: "Archipelago Islands (archipelago)" }
];

const DEFAULT_ROSTER_MANIFEST = JSON.stringify(
  {
    schema: "vsroster/1",
    name: "skirmish_core",
    factions: [
      { id: "atc", name: "ATC", team_color: "#38c9f0" },
      { id: "vid", name: "VID", team_color: "#f08c28" }
    ],
    units: [
      {
        id: "trooper",
        role: "infantry",
        source: "adapters/godot/vertical_slice/assets/trooper.vsvox"
      },
      {
        id: "grizzly_v2",
        role: "vehicle",
        source: "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox"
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
    .replace(/"/g, "&quot;");
}

function fmtNum(v, digits = 2) {
  const n = Number(v);
  return Number.isFinite(n) ? n.toFixed(digits) : "--";
}

function badgeHtml(ok, passText = "PASS", warnText = "WARN") {
  const cls = ok ? "v153-badge v153-badge-pass" : "v153-badge v153-badge-warn";
  return `<span class="${cls}">${ok ? passText : warnText}</span>`;
}

export function initMapRosterTab(container, ctx = {}) {
  if (!container) return null;

  const notify = (msg, kind = "info") => ctx.showToast?.(msg, kind);
  let lastGeneratedMap = null;

  container.innerHTML = `
    <div class="v153-grid-2">
      <!-- LEFT: Multi-Biome RTS Map Generator & Validator -->
      <div class="v153-col">
        <section class="v153-card v153-card-stretch">
          <header class="v153-card-head">
            <span class="v153-card-title">Multi-Biome RTS Map Generator &amp; Validator</span>
            <span class="v153-mono">vsmap/1 · Q22.10</span>
          </header>

          <div class="v153-row">
            <label class="v153-field">
              <span>Map Name</span>
              <input id="v153-map-name" class="cad-input" type="text" value="skirmish_valley" />
            </label>
            <label class="v153-field">
              <span>Biome</span>
              <select id="v153-map-biome" class="cad-select">
                ${BIOME_OPTIONS.map((b) => `<option value="${b.id}">${esc(b.label)}</option>`).join("")}
              </select>
            </label>
          </div>

          <div class="v153-row v153-row-4">
            <label class="v153-field">
              <span>Players</span>
              <input id="v153-map-players" class="cad-input" type="number" min="2" max="8" step="2" value="2" />
            </label>
            <label class="v153-field">
              <span>Seed</span>
              <input id="v153-map-seed" class="cad-input" type="number" min="0" max="999999" value="42" />
            </label>
            <label class="v153-field">
              <span>Grid Size</span>
              <select id="v153-map-grid" class="cad-select">
                <option value="129" selected>129×129</option>
                <option value="257">257×257</option>
                <option value="513">513×513</option>
              </select>
            </label>
            <label class="v153-field">
              <span>Cell Size</span>
              <input id="v153-map-cell" class="cad-input" type="number" step="1" min="4" max="32" value="8" />
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-map-gen" class="btn btn-primary btn-sm" type="button">Generate Map</button>
            <button id="v153-btn-map-val" class="btn btn-teal btn-sm" type="button">Validate Map</button>
          </div>

          <div class="v153-map-preview-stage" id="v153-map-preview-wrap">
            <div class="v153-empty-hint">Generate a tournament-fair RTS map to inspect pixelated height &amp; biome preview</div>
          </div>

          <div id="v153-map-validation" class="v153-result-box" hidden></div>
        </section>
      </div>

      <!-- RIGHT: Dual-Atlas SB Roster Builder & Budget Gauge -->
      <div class="v153-col">
        <section class="v153-card v153-card-stretch">
          <header class="v153-card-head">
            <span class="v153-card-title">Dual-Atlas SB Roster Builder</span>
            <span class="v153-mono">Budget Cap &lt;= 64 SB</span>
          </header>

          <div class="v153-budget-panel" id="v153-sb-budget-panel">
            <div class="v153-budget-row">
              <div class="v153-budget-head">
                <span>Impostor Atlas SB (Peak / Steady)</span>
                <span class="v153-mono" id="v153-sb-imp-text">0 / 64 SB</span>
              </div>
              <div class="v153-progress-track">
                <div class="v153-progress-fill" id="v153-sb-imp-bar" style="width:0%"></div>
              </div>
            </div>
            <div class="v153-budget-row">
              <div class="v153-budget-head">
                <span>Shadow Atlas SB (Peak / Steady)</span>
                <span class="v153-mono" id="v153-sb-shd-text">0 / 64 SB</span>
              </div>
              <div class="v153-progress-track">
                <div class="v153-progress-fill" id="v153-sb-shd-bar" style="width:0%"></div>
              </div>
            </div>
          </div>

          <label class="v153-field">
            <span>Roster Manifest JSON (or specify manifest_path below)</span>
            <textarea id="v153-roster-json" class="cad-input v153-code-area" rows="10">${esc(DEFAULT_ROSTER_MANIFEST)}</textarea>
          </label>

          <div class="v153-row">
            <label class="v153-field v153-field-grow">
              <span>Optional Manifest Path (overrides JSON if set)</span>
              <input id="v153-roster-path" class="cad-input" type="text" placeholder="e.g. exports/roster.json" />
            </label>
            <label class="v153-check v153-check-align">
              <input id="v153-roster-force" class="cad-check" type="checkbox" />
              <span>Force Rebuild</span>
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-roster-build" class="btn btn-primary btn-sm" type="button">Build &amp; Audit Roster</button>
          </div>

          <div id="v153-roster-result" class="v153-result-box" hidden></div>
        </section>
      </div>
    </div>
  `;

  const mapPreviewWrap = container.querySelector("#v153-map-preview-wrap");
  const mapValBox = container.querySelector("#v153-map-validation");

  function renderMapValidation(v, downloadUrl = null) {
    if (!v) return;
    const errs = Array.isArray(v.errors) ? v.errors : [];
    const warns = Array.isArray(v.warnings) ? v.warnings : [];
    mapValBox.hidden = false;
    mapValBox.innerHTML = `
      <div class="v153-res-row">
        ${badgeHtml(Boolean(v.ok) && errs.length === 0, "FAIR MAP", "ISSUES")}
        <span class="v153-mono">${esc(v.name || "map")} · ${esc(v.biome || "--")} · ${esc(v.players ?? "--")}P · ${esc(v.grid_w ?? "--")}×${esc(v.grid_d ?? "--")}</span>
        ${downloadUrl ? `<a class="btn btn-xs btn-teal" href="${esc(downloadUrl)}" download>Download .vsmap.json</a>` : ""}
      </div>
      <div class="v153-kv-grid">
        <div><span>Symmetry MAE</span><strong>${fmtNum(v.symmetry_mae_vox, 3)} vox</strong></div>
        <div><span>Build Parity</span><strong>${fmtNum(v.build_area_parity_pct, 1)}%</strong></div>
        <div><span>Q10-FIM Parity</span><strong>${fmtNum(v.q10_fim_parity_pct, 1)}%</strong></div>
        <div><span>Platforms</span><strong>${esc(v.platform_count ?? 0)}</strong></div>
      </div>
      ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
      ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
    `;
  }

  // Generate Map
  const btnMapGen = container.querySelector("#v153-btn-map-gen");
  btnMapGen.addEventListener("click", async () => {
    const name = container.querySelector("#v153-map-name").value.trim() || "skirmish_valley";
    const biome = container.querySelector("#v153-map-biome").value;
    const players = Number(container.querySelector("#v153-map-players").value) || 2;
    const seed = Number(container.querySelector("#v153-map-seed").value) || 42;
    const grid = Number(container.querySelector("#v153-map-grid").value) || 129;
    const cell_size = Number(container.querySelector("#v153-map-cell").value) || 8.0;

    btnMapGen.disabled = true;
    try {
      const res = await mapsGenerate({
        name,
        biome,
        players,
        seed,
        grid_w: grid,
        grid_d: grid,
        cell_size
      });
      lastGeneratedMap = res.map || null;
      if (res.preview_png_b64) {
        mapPreviewWrap.innerHTML = `
          <img class="v153-map-img" src="data:image/png;base64,${res.preview_png_b64}" alt="RTS Map Preview" />
        `;
      }
      renderMapValidation(res.validation || { ok: res.ok, name, biome, players, grid_w: grid, grid_d: grid }, res.download_url);
      notify(`Generated map ${name} (${biome}).`, "info");
    } catch (err) {
      notify(`Map generation failed: ${err.message}`, "error");
    } finally {
      btnMapGen.disabled = false;
    }
  });

  // Validate Map
  const btnMapVal = container.querySelector("#v153-btn-map-val");
  btnMapVal.addEventListener("click", async () => {
    if (!lastGeneratedMap) {
      notify("Generate a map first before validating.", "warn");
      return;
    }
    btnMapVal.disabled = true;
    try {
      const res = await mapsValidate({ map: lastGeneratedMap });
      renderMapValidation(res);
      notify(res.ok ? "Map validation passed." : "Map validation reported issues.", res.ok ? "info" : "warn");
    } catch (err) {
      notify(`Map validation failed: ${err.message}`, "error");
    } finally {
      btnMapVal.disabled = false;
    }
  });

  // Budget Gauge Updater
  function updateSbGauge(barEl, textEl, peak, steady, cap = 64) {
    const effCap = Math.max(1, Number(cap) || 64);
    const p = Number(peak) || 0;
    const s = Number(steady) || 0;
    const pct = Math.min(100, Math.round((p / effCap) * 100));
    barEl.style.width = `${pct}%`;
    barEl.classList.remove("is-ok", "is-warn", "is-over");
    if (p > effCap) barEl.classList.add("is-over");
    else if (p > effCap * 0.75) barEl.classList.add("is-warn");
    else barEl.classList.add("is-ok");
    textEl.textContent = `${p} peak / ${s} steady (cap ${effCap} SB)`;
  }

  // Build Roster
  const btnRoster = container.querySelector("#v153-btn-roster-build");
  const rosterBox = container.querySelector("#v153-roster-result");
  btnRoster.addEventListener("click", async () => {
    const manifestPath = container.querySelector("#v153-roster-path").value.trim();
    const force = container.querySelector("#v153-roster-force").checked;
    let payload = { force };

    if (manifestPath) {
      payload.manifest_path = manifestPath;
    } else {
      try {
        payload.manifest = JSON.parse(container.querySelector("#v153-roster-json").value);
      } catch (e) {
        notify(`Invalid roster JSON: ${e.message}`, "error");
        return;
      }
    }

    btnRoster.disabled = true;
    try {
      const res = await rosterBuild(payload);
      const b = res.atlas_budget || {};
      const impCap = b.impostor_cap_sb ?? 64;
      const shdCap = b.shadow_cap_sb ?? 64;
      const impPeak = b.impostor_peak_sb ?? 0;
      const shdPeak = b.shadow_peak_sb ?? 0;
      updateSbGauge(
        container.querySelector("#v153-sb-imp-bar"),
        container.querySelector("#v153-sb-imp-text"),
        impPeak,
        b.impostor_steady_sb ?? 0,
        impCap
      );
      updateSbGauge(
        container.querySelector("#v153-sb-shd-bar"),
        container.querySelector("#v153-sb-shd-text"),
        shdPeak,
        b.shadow_steady_sb ?? 0,
        shdCap
      );

      const budgetOk = impPeak <= impCap && shdPeak <= shdCap;
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      const units = Array.isArray(res.units) ? res.units : [];

      rosterBox.hidden = false;
      rosterBox.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok) && budgetOk && errs.length === 0, "BUDGET OK", "OVER BUDGET")}
          <span class="v153-mono">units=${esc(res.unit_count ?? units.length)} · rebuilt=${esc(res.rebuilt ?? 0)} · cached=${esc(res.cached ?? 0)} · ${fmtNum(res.elapsed_ms, 1)} ms</span>
        </div>
        ${
          units.length
            ? `<table class="v153-table">
                <thead><tr><th>Unit</th><th>Role</th><th>Status</th></tr></thead>
                <tbody>
                  ${units
                    .map(
                      (u) => `<tr>
                        <td class="v153-mono">${esc(u.id || u.asset_id || "--")}</td>
                        <td>${esc(u.role || "--")}</td>
                        <td>${badgeHtml(u.ok !== false, "OK", "WARN")}</td>
                      </tr>`
                    )
                    .join("")}
                </tbody>
              </table>`
            : ""
        }
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
      notify(`Roster built (${res.unit_count ?? units.length} units).`, budgetOk ? "info" : "warn");
    } catch (err) {
      notify(`Roster build failed: ${err.message}`, "error");
    } finally {
      btnRoster.disabled = false;
    }
  });

  return {};
}
