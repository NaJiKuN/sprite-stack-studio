/**
 * VoxelStack Studio v1.5.6 — Multi-Biome RTS Map Generator/Validator & Dual-Atlas Roster Tab
 */

import {
  mapsGenerate,
  mapsValidate,
  mapsExport2d,
  mapsExportCanvas2d,
  mapsLoad,
  mapsProps,
  rosterBuild,
  simProbe,
  toPngDataUrl,
  safeAssetUrl
} from "./api_client.js?v=281";
import {
  TrackBEditorGL,
  DEFAULT_WATER_STATE,
  DEFAULT_FOLIAGE_STATE,
  normalizeTrackBBiome,
  validateCraterEntry,
  validatePointLights,
  validateTactical,
  validateUnitEntry,
  validateWaterState,
  validateFoliageState
} from "./track_b_editor_gl.js?v=281";

const SIM_FACTION_PRESETS = [
  { id: "vanguard,synapse", label: "1v1: Vanguard vs Synapse" },
  { id: "vanguard,nomad", label: "1v1: Vanguard vs Nomad" },
  { id: "synapse,nomad", label: "1v1: Synapse vs Nomad" },
  { id: "vanguard,synapse,nomad", label: "3-FFA: Vanguard vs Synapse vs Nomad" }
];

const SIM_MAP_OPTIONS = [
  { id: "skirmish_valley.vsmap.json", label: "Skirmish Valley (temperate)" },
  { id: "desert_canyon.vsmap.json", label: "Desert Canyon (desert)" },
  { id: "arctic_ridge.vsmap.json", label: "Arctic Ridge (arctic)" },
  { id: "archipelago_straits.vsmap.json", label: "Archipelago Straits (archipelago)" },
  { id: "urban_ruins.vsmap.json", label: "Urban Ruins (urban_ruins)" }
];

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
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function fmtNum(v, digits = 2) {
  const n = Number(v);
  return Number.isFinite(n) ? n.toFixed(digits) : "--";
}

function badgeHtml(ok, passText = "PASS", warnText = "WARN") {
  const cls = ok ? "v153-badge v153-badge-pass" : "v153-badge v153-badge-warn";
  return `<span class="${cls}">${esc(ok ? passText : warnText)}</span>`;
}

export function initMapRosterTab(container, ctx = {}) {
  if (!container) return null;

  const notify = (msg, kind = "info") => ctx.showToast?.(msg, kind);
  let lastGeneratedMap = null;
  let lastCanvas2dState = null;
  let loadedTrackBCraters = [];
  let loadedTrackBUnits = [];
  let loadedTrackBPointLights = [];
  let loadedTrackBTactical = null;
  let loadedTrackBWater = null;
  let loadedTrackBFoliage = null;
  let editor = null;
  let propsLoaded = false;
  let availableProps = [
    { id: "grizzly_v2", label: "Grizzly Tank (grizzly_v2)", unit_height_vox: 27.0 },
    { id: "trooper", label: "Trooper (trooper)", unit_height_vox: 16.0 },
    { id: "pine_tree", label: "Pine Tree (pine_tree)", unit_height_vox: 32.0 }
  ];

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

          <div class="v153-row v153-row-3">
            <label class="v153-field">
              <span>2D Tileset Mode</span>
              <select id="v153-map2d-mode" class="cad-select">
                <option value="wang16" selected>Wang 16</option>
                <option value="blob47">Blob 47</option>
              </select>
            </label>
            <label class="v153-field">
              <span>2D Tile Vox (8–32)</span>
              <input id="v153-map2d-tile-vox" class="cad-input" type="number" min="8" max="32" step="1" value="16" />
            </label>
            <label class="v153-field">
              <span>2D Elev (°)</span>
              <input id="v153-map2d-elev" class="cad-input" type="number" min="15" max="90" step="0.01" value="42.8" />
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-map-gen" class="btn btn-primary btn-sm" type="button">Generate Map</button>
            <button id="v153-btn-map-val" class="btn btn-teal btn-sm" type="button">Validate Map</button>
            <button id="v153-btn-map-exp2d" class="btn btn-sm" type="button">Export 2D TileMapLayer</button>
          </div>

          <div class="v153-mini-lbl" style="border-top: 1px solid var(--border-subtle); padding-top: 8px; margin-top: 2px;">
            Track B &middot; VoxelTerrainCanvas2D (vst2d/1)
          </div>

          <div class="v153-row v153-row-3">
            <label class="v153-field">
              <span>Yaw (&deg;)</span>
              <input id="v153-trackb-yaw" class="cad-input" type="number" min="0" max="360" step="0.5" value="35.0" />
            </label>
            <label class="v153-field">
              <span>Pitch (&deg;)</span>
              <input id="v153-trackb-pitch" class="cad-input" type="number" min="15" max="80" step="0.1" value="42.8" />
            </label>
            <label class="v153-field">
              <span>Pixel Scale (1&ndash;8)</span>
              <input id="v153-trackb-pixel-scale" class="cad-input" type="number" min="1" max="8" step="0.5" value="2.0" />
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-map-exp-canvas2d" class="btn btn-teal btn-sm" type="button">Export 2D Live Terrain (Track B)</button>
            <button id="v153-btn-trackb-dl-state" class="btn btn-sm" type="button">Download vst2d/1 JSON</button>
            <button id="v153-btn-trackb-load-state" class="btn btn-sm" type="button">Load vst2d/1 JSON</button>
            <input id="v153-trackb-file-input" type="file" accept=".json,application/json" hidden />
          </div>

          <div class="v153-map-preview-stage" id="v153-map-preview-wrap">
            <div class="v153-empty-hint">Generate a tournament-fair RTS map to inspect pixelated height &amp; biome preview</div>
          </div>

          <div id="v153-map-validation" class="v153-result-box" hidden></div>
          <div id="v153-map-exp2d-result" class="v153-result-box" hidden></div>
          <div id="v153-map-canvas2d-result" class="v153-result-box" hidden></div>
        </section>
      </div>

      <!-- RIGHT: Dual-Atlas SB Roster Builder & Budget Gauge -->
      <div class="v153-col">
        <section class="v153-card v153-card-stretch">
          <header class="v153-card-head">
            <span class="v153-card-title">Dual-Atlas SB Roster Builder</span>
            <span class="v153-mono">Impostor &lt;= 64 SB · Shadow &lt;= 16 SB</span>
          </header>

          <div class="v153-budget-panel" id="v153-sb-budget-panel">
            <div class="v153-budget-row">
              <div class="v153-budget-head">
                <span>Impostor Atlas SB (Steady / LRU Peak)</span>
                <span class="v153-mono" id="v153-sb-imp-text">0 / 64 SB</span>
              </div>
              <div class="v153-progress-track">
                <div class="v153-progress-fill" id="v153-sb-imp-bar" style="width:0%"></div>
              </div>
            </div>
            <div class="v153-budget-row">
              <div class="v153-budget-head">
                <span>Shadow Atlas SB (Steady / LRU Peak)</span>
                <span class="v153-mono" id="v153-sb-shd-text">0 / 16 SB</span>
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
            <label class="v153-field v153-field-md">
              <span>Budget Mode</span>
              <select id="v153-roster-budget-mode" class="cad-select">
                <option value="match_partitioned" selected>match_partitioned (1v1 / 3-FFA)</option>
                <option value="global">global (all units)</option>
              </select>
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

      <!-- FULL WIDTH: Interactive Track B Live WebGL2 Canvas Editor -->
      <section class="v153-card v153-span-full" id="v153-trackb-editor-card">
        <header class="v153-card-head">
          <span class="v153-card-title">Interactive Track B Live WebGL2 Canvas</span>
          <span class="v153-mono" id="v153-trackb-readout">No map loaded · yaw=35.0° pitch=42.8° scale=2.0×</span>
        </header>

        <div class="v153-actions" style="flex-wrap:wrap;gap:6px;align-items:center;">
          <button id="v153-trackb-load-map-btn" class="btn btn-teal btn-sm" type="button">Load Map into WebGL2</button>
          <span class="v153-mono" style="opacity:0.55;">|</span>
          <div class="seg-group" id="v153-trackb-tools" role="group" aria-label="Track B Editor Tool">
            <button class="seg-btn active" type="button" data-tb-tool="orbit">Orbit</button>
            <button class="seg-btn" type="button" data-tb-tool="raise">Raise</button>
            <button class="seg-btn" type="button" data-tb-tool="lower">Lower</button>
            <button class="seg-btn" type="button" data-tb-tool="smooth">Smooth</button>
            <button class="seg-btn" type="button" data-tb-tool="flatten">Flatten</button>
            <button class="seg-btn" type="button" data-tb-tool="road">Paint Road</button>
            <button class="seg-btn" type="button" data-tb-tool="crater">Crater</button>
            <button class="seg-btn" type="button" data-tb-tool="prop">Place Prop</button>
            <button class="seg-btn" type="button" data-tb-tool="light">Place Light</button>
          </div>
        </div>

        <div class="v153-row" style="flex-wrap:wrap;align-items:flex-end;gap:8px;">
          <label class="v153-field" style="min-width:150px;">
            <span>Prop Asset</span>
            <select id="v153-trackb-prop-select" class="cad-select">
              ${availableProps.map((p) => `<option value="${esc(p.id)}" data-h="${esc(p.unit_height_vox)}">${esc(p.label)}</option>`).join("")}
            </select>
          </label>
          <label class="v153-field" style="width:92px;">
            <span>Radius (vox)</span>
            <input id="v153-trackb-brush-rad" class="cad-input" type="number" min="2" max="128" step="1" value="22" />
          </label>
          <label class="v153-field" style="width:92px;">
            <span>Strength / Depth</span>
            <input id="v153-trackb-brush-str" class="cad-input" type="number" min="0.5" max="48" step="0.5" value="3.0" />
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-trackb-pyr-toggle" class="cad-check" type="checkbox" checked />
            <span>Pyramid P1</span>
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-trackb-fow-toggle" class="cad-check" type="checkbox" />
            <span>FoW</span>
          </label>
          <button id="v153-trackb-undo" class="btn btn-sm" type="button" disabled>Undo (0)</button>
          <button id="v153-trackb-redo" class="btn btn-sm" type="button" disabled>Redo (0)</button>
          <button id="v153-trackb-del-sel" class="btn btn-sm" type="button">Delete Selected</button>
          <button id="v153-trackb-export-sculpted" class="btn btn-primary btn-sm" type="button">Export Sculpted Track B Godot Bundle</button>
        </div>

        <div class="v153-row" style="flex-wrap:wrap;align-items:flex-end;gap:8px;border-top:1px solid var(--border-subtle);padding-top:6px;">
          <label class="v153-check v153-check-align">
            <input id="v153-trackb-water-enh" class="cad-check" type="checkbox" />
            <span>Enhanced Water</span>
          </label>
          <label class="v153-field" style="width:128px;">
            <span>Pixel Stepping (0&ndash;16)</span>
            <input id="v153-trackb-water-quant" class="cad-input" type="range" min="0" max="16" step="1" value="8" />
          </label>
          <label class="v153-field" style="width:128px;">
            <span>Trail Budget (20&ndash;128)</span>
            <input id="v153-trackb-wake-budget" class="cad-input" type="range" min="20" max="128" step="1" value="64" />
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-trackb-wake-demo" class="cad-check" type="checkbox" />
            <span>Demo Turning Wake</span>
          </label>
          <label class="v153-field" style="width:128px;">
            <span>Wipe A/B (0&ndash;100)</span>
            <input id="v153-trackb-water-wipe" class="cad-input" type="range" min="0" max="100" step="1" value="0" />
          </label>
        </div>

        <div class="v153-row" style="flex-wrap:wrap;align-items:flex-end;gap:8px;border-top:1px solid var(--border-subtle);padding-top:6px;">
          <label class="v153-check v153-check-align">
            <input id="v153-trackb-grass-enh" class="cad-check" type="checkbox" />
            <span>Interactive Grass</span>
          </label>
          <label class="v153-field" style="width:128px;">
            <span>Wind Dir &deg; (0&ndash;360)</span>
            <input id="v153-trackb-wind-dir" class="cad-input" type="range" min="0" max="360" step="1" value="20" />
          </label>
          <label class="v153-field" style="width:128px;">
            <span>Wind (0&ndash;6)</span>
            <input id="v153-trackb-wind-str" class="cad-input" type="range" min="0" max="6" step="0.2" value="0" />
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-trackb-rotor-demo" class="cad-check" type="checkbox" />
            <span>Test Rotor Hover</span>
          </label>
        </div>

        <div id="v153-trackb-gl-wrap" style="width:100%;height:380px;border-radius:var(--radius-sm);border:1px solid var(--border-default);background:#0e1116;overflow:hidden;"></div>
        <div class="v153-mono" style="font-size:10.5px;color:var(--ink-muted);">
          Drag: Orbit / Sculpt &middot; Right-Drag: Orbit &middot; Middle / Shift+Drag: Pan &middot; Wheel: Scale (1&ndash;8&times;) &middot; Alt+Click: Delete Prop/Light
        </div>
      </section>

      <!-- FULL WIDTH: Headless Sim-Probe -->
      <section class="v153-card v153-span-full">
        <header class="v153-card-head">
          <span class="v153-card-title">Headless Sim-Probe</span>
          <span class="v153-mono">run_sim_probe.gd · deterministic lockstep</span>
        </header>

        <div class="v153-row v153-row-4">
          <label class="v153-field">
            <span>Preset / Factions</span>
            <select id="v153-sim-factions" class="cad-select">
              ${SIM_FACTION_PRESETS.map((p) => `<option value="${esc(p.id)}">${esc(p.label)}</option>`).join("")}
            </select>
          </label>
          <label class="v153-field">
            <span>Map</span>
            <select id="v153-sim-map" class="cad-select">
              ${SIM_MAP_OPTIONS.map((m) => `<option value="${esc(m.id)}"${m.id === "desert_canyon.vsmap.json" ? " selected" : ""}>${esc(m.label)}</option>`).join("")}
            </select>
          </label>
          <label class="v153-field">
            <span>Ticks (10–2400)</span>
            <input id="v153-sim-ticks" class="cad-input" type="number" min="10" max="2400" step="10" value="600" />
          </label>
          <label class="v153-field">
            <span>Seed</span>
            <input id="v153-sim-seed" class="cad-input" type="number" min="0" max="2147483647" step="1" value="1337" />
          </label>
        </div>

        <div class="v153-actions">
          <button id="v153-btn-sim-probe" class="btn btn-teal btn-sm" type="button">Run Sim-Probe</button>
        </div>

        <div id="v153-sim-result" class="v153-result-box" hidden></div>
      </section>
    </div>
  `;

  const mapPreviewWrap = container.querySelector("#v153-map-preview-wrap");
  const mapValBox = container.querySelector("#v153-map-validation");

  function renderMapValidation(v, downloadUrl = null) {
    if (!v) return;
    const errs = Array.isArray(v.errors) ? v.errors : [];
    const warns = Array.isArray(v.warnings) ? v.warnings : [];
    const safeDlUrl = safeAssetUrl(downloadUrl);
    mapValBox.hidden = false;
    mapValBox.innerHTML = `
      <div class="v153-res-row">
        ${badgeHtml(Boolean(v.ok) && errs.length === 0, "FAIR MAP", "ISSUES")}
        <span class="v153-mono">${esc(v.name || "map")} · ${esc(v.biome || "--")} · ${esc(v.players ?? "--")}P · ${esc(v.grid_w ?? "--")}×${esc(v.grid_d ?? "--")}</span>
        ${safeDlUrl ? `<a class="btn btn-xs btn-teal" href="${esc(safeDlUrl)}" download>Download .vsmap.json</a>` : ""}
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
      lastGeneratedMap = res.map ? { ...res.map, biome: normalizeTrackBBiome(res.map.biome || biome) } : null;
      resetTrackBState();
      if (lastGeneratedMap && editor) {
        try {
          await editor.loadVsmap(lastGeneratedMap, res.map_rel_path || res.map_path || "");
          syncEditorControlsFromState();
        } catch (glErr) {
          notify(`WebGL2 preview load warning: ${glErr.message}`, "warn");
        }
      }
      const previewSrc = toPngDataUrl(res.preview_png_b64);
      if (previewSrc) {
        mapPreviewWrap.innerHTML = `
          <img class="v153-map-img" src="${esc(previewSrc)}" alt="RTS Map Preview" />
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

  // Export 2D TileMapLayer (Godot 4.4 .tscn + .tres ZIP)
  const btnMapExp2d = container.querySelector("#v153-btn-map-exp2d");
  const mapExp2dBox = container.querySelector("#v153-map-exp2d-result");

  function formatLayerLabel(rawKey) {
    if (rawKey === "WaterLayer") return "Water";
    if (rawKey === "GroundLayer") return "Ground";
    if (rawKey === "RoadLayer") return "Road";
    const cliffMatch = /^CliffLayer(\d+)$/.exec(rawKey);
    if (cliffMatch) return `Cliff${cliffMatch[1]}`;
    return rawKey;
  }

  btnMapExp2d.addEventListener("click", async () => {
    const mode = container.querySelector("#v153-map2d-mode").value || "wang16";
    const tile_vox = Math.round(Number(container.querySelector("#v153-map2d-tile-vox").value));
    const elev_deg = Number(container.querySelector("#v153-map2d-elev").value);
    const seedRaw = container.querySelector("#v153-map-seed").value.trim();
    const seedParsed = seedRaw === "" ? 42 : Math.trunc(Number(seedRaw));

    if (!Number.isFinite(tile_vox) || tile_vox < 8 || tile_vox > 32) {
      notify("2D Tile Vox must be between 8 and 32.", "warn");
      return;
    }
    if (!Number.isFinite(elev_deg) || elev_deg < 15 || elev_deg > 90) {
      notify("2D Elevation Angle must be between 15° and 90°.", "warn");
      return;
    }

    const payload = {
      mode,
      tile_vox,
      elev_deg,
      seed: Number.isFinite(seedParsed) ? seedParsed : 42
    };
    let sourceLabel = "inline";
    if (lastGeneratedMap) {
      payload.map = lastGeneratedMap;
    } else {
      const selectedMapId = container.querySelector("#v153-sim-map")?.value || "skirmish_valley.vsmap.json";
      payload.map_path = `adapters/godot/rts_template/maps/${selectedMapId}`;
      sourceLabel = selectedMapId;
    }

    btnMapExp2d.disabled = true;
    try {
      const res = await mapsExport2d(payload);
      const meta = res.metadata || {};
      const zipUrl = safeAssetUrl(res.zip_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);
      const layerEntries = Object.entries(res.layer_counts || meta.used_cells || {});

      mapExp2dBox.hidden = false;
      mapExp2dBox.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "2D MAP READY", "ERR")}
          <strong>${esc(meta.map_name || sourceLabel)}</strong>
          <span class="v153-mono">${esc(meta.mode || mode)} · ${esc(sourceLabel)}</span>
          ${zipUrl ? `<a class="btn btn-xs btn-teal" href="${esc(zipUrl)}" download>Download Godot 4.4 .tscn + .tres (.zip)</a>` : ""}
        </div>
        ${
          layerEntries.length
            ? `<div class="v153-kv-grid">
                ${layerEntries
                  .map(
                    ([k, count]) =>
                      `<div><span>${esc(formatLayerLabel(k))}</span><strong>${esc(count ?? 0)} cells</strong></div>`
                  )
                  .join("")}
              </div>`
            : ""
        }
        ${
          previewSrc
            ? `<div class="v153-preview-row"><img class="v153-map-img" style="image-rendering: pixelated;" src="${esc(previewSrc)}" alt="Baked 2D TileMapLayer Preview" /></div>`
            : ""
        }
      `;
      notify(`Exported 2D TileMapLayer bundle (${meta.map_name || sourceLabel}).`, "info");
    } catch (err) {
      mapExp2dBox.hidden = false;
      mapExp2dBox.innerHTML = `<div class="v153-msg-err">2D TileMapLayer export failed: ${esc(err.message)}</div>`;
      notify(`2D TileMapLayer export failed: ${err.message}`, "error");
    } finally {
      btnMapExp2d.disabled = false;
    }
  });

  // Track B: VoxelTerrainCanvas2D (vst2d/1) live terrain bundle export / download / load
  const trackBYawInput = container.querySelector("#v153-trackb-yaw");
  const trackBPitchInput = container.querySelector("#v153-trackb-pitch");
  const trackBScaleInput = container.querySelector("#v153-trackb-pixel-scale");
  const btnMapExpCanvas2d = container.querySelector("#v153-btn-map-exp-canvas2d");
  const btnTrackBDlState = container.querySelector("#v153-btn-trackb-dl-state");
  const btnTrackBLoadState = container.querySelector("#v153-btn-trackb-load-state");
  const trackBFileInput = container.querySelector("#v153-trackb-file-input");
  const mapCanvas2dBox = container.querySelector("#v153-map-canvas2d-result");

  const trackBReadout = container.querySelector("#v153-trackb-readout");
  const trackBGlWrap = container.querySelector("#v153-trackb-gl-wrap");
  const btnTrackBLoadMap = container.querySelector("#v153-trackb-load-map-btn");
  const trackBToolBtns = container.querySelectorAll("#v153-trackb-tools [data-tb-tool]");
  const trackBPropSelect = container.querySelector("#v153-trackb-prop-select");
  const trackBBrushRad = container.querySelector("#v153-trackb-brush-rad");
  const trackBBrushStr = container.querySelector("#v153-trackb-brush-str");
  const trackBPyrToggle = container.querySelector("#v153-trackb-pyr-toggle");
  const trackBFowToggle = container.querySelector("#v153-trackb-fow-toggle");
  const trackBWaterEnh = container.querySelector("#v153-trackb-water-enh");
  const trackBWaterQuant = container.querySelector("#v153-trackb-water-quant");
  const trackBWakeBudget = container.querySelector("#v153-trackb-wake-budget");
  const trackBWakeDemo = container.querySelector("#v153-trackb-wake-demo");
  const trackBWaterWipe = container.querySelector("#v153-trackb-water-wipe");
  const trackBGrassEnh = container.querySelector("#v153-trackb-grass-enh");
  const trackBWindDir = container.querySelector("#v153-trackb-wind-dir");
  const trackBWindStr = container.querySelector("#v153-trackb-wind-str");
  const trackBRotorDemo = container.querySelector("#v153-trackb-rotor-demo");
  const btnTrackBUndo = container.querySelector("#v153-trackb-undo");
  const btnTrackBRedo = container.querySelector("#v153-trackb-redo");
  const btnTrackBDelSel = container.querySelector("#v153-trackb-del-sel");
  const btnTrackBExportSculpted = container.querySelector("#v153-trackb-export-sculpted");

  function isFiniteNum(v) {
    return typeof v === "number" && Number.isFinite(v);
  }

  function updateTrackBReadout() {
    if (!trackBReadout) return;
    if (!editor || !editor.hasLoadedMap()) {
      trackBReadout.textContent = `No map loaded · yaw=${fmtNum(trackBYawInput.value, 1)}° pitch=${fmtNum(trackBPitchInput.value, 1)}° scale=${fmtNum(trackBScaleInput.value, 1)}×`;
      if (btnTrackBUndo) { btnTrackBUndo.disabled = true; btnTrackBUndo.textContent = "Undo (0)"; }
      if (btnTrackBRedo) { btnTrackBRedo.disabled = true; btnTrackBRedo.textContent = "Redo (0)"; }
      return;
    }
    const st = editor.state;
    const vramKb = (st.getVramStats().totalBytes / 1024).toFixed(1);
    const dirtyTag = st.sculptDirty ? " · sculpted" : "";
    trackBReadout.textContent = `${st.biome} ${st.gw}×${st.gd} · yaw=${fmtNum(st.yawDeg, 1)}° pitch=${fmtNum(st.pitchDeg, 1)}° scale=${fmtNum(st.pixelScale, 1)}× · props=${st.props.length} lights=${st.pointLights.length} · ${vramKb} KB${dirtyTag}`;
    if (btnTrackBUndo) {
      btnTrackBUndo.disabled = st.undoStack.length === 0;
      btnTrackBUndo.textContent = `Undo (${st.undoStack.length})`;
    }
    if (btnTrackBRedo) {
      btnTrackBRedo.disabled = st.redoStack.length === 0;
      btnTrackBRedo.textContent = `Redo (${st.redoStack.length})`;
    }
  }

  function syncEditorControlsFromState() {
    if (!editor) return;
    const st = editor.state;
    trackBYawInput.value = String(Number(st.yawDeg.toFixed(1)));
    trackBPitchInput.value = String(Number(st.pitchDeg.toFixed(1)));
    trackBScaleInput.value = String(Number(st.pixelScale.toFixed(1)));
    if (trackBPyrToggle) trackBPyrToggle.checked = Boolean(st.useHeightPyramid);
    if (trackBFowToggle) trackBFowToggle.checked = Boolean(st.fowEnabled);
    if (trackBWaterEnh) trackBWaterEnh.checked = Boolean(st.waterEnhanced);
    if (trackBWaterQuant) trackBWaterQuant.value = String(st.waterQuantizeLevels);
    if (trackBWakeBudget) trackBWakeBudget.value = String(st.wakeTrailBudget);
    if (trackBWakeDemo) trackBWakeDemo.checked = Boolean(st.demoWakeEnabled);
    if (trackBWaterWipe) trackBWaterWipe.value = String(Math.round(st.waterWipeX * 100));
    syncFoliageControlsFromDict(st.getFoliageStateDict());
    if (trackBRotorDemo) trackBRotorDemo.checked = Boolean(st.rotorDemoEnabled);
    updateTrackBReadout();
  }

  function syncFoliageControlsFromDict(fol) {
    const f = fol || DEFAULT_FOLIAGE_STATE;
    if (trackBGrassEnh) trackBGrassEnh.checked = Boolean(f.grass_enhanced);
    const wx = Array.isArray(f.wind_vec_xy) ? Number(f.wind_vec_xy[0]) : 0;
    const wy = Array.isArray(f.wind_vec_xy) ? Number(f.wind_vec_xy[1]) : 0;
    const mag = Math.hypot(wx, wy);
    if (trackBWindStr) trackBWindStr.value = String(Number(Math.min(6, mag).toFixed(1)));
    if (trackBWindDir && mag > 1e-4) {
      const deg = ((Math.atan2(wy, wx) * 180) / Math.PI + 360) % 360;
      trackBWindDir.value = String(Math.round(deg));
    } else if (trackBWindDir && fol === DEFAULT_FOLIAGE_STATE) {
      trackBWindDir.value = "20";
    }
  }

  function readWindVecFromControls() {
    const dirDeg = trackBWindDir ? Number(trackBWindDir.value) : 20;
    const strVal = trackBWindStr ? Number(trackBWindStr.value) : 0;
    const mag = Number.isFinite(strVal) ? Math.max(0, Math.min(12, strVal)) : 0;
    if (mag <= 1e-5) return [0.0, 0.0];
    const rad = ((Number.isFinite(dirDeg) ? dirDeg : 20) * Math.PI) / 180.0;
    return [Number((Math.cos(rad) * mag).toFixed(4)), Number((Math.sin(rad) * mag).toFixed(4))];
  }

  function readFoliageStateFromControls() {
    const base = loadedTrackBFoliage
      ? { ...DEFAULT_FOLIAGE_STATE, ...loadedTrackBFoliage }
      : { ...DEFAULT_FOLIAGE_STATE, wind_vec_xy: readWindVecFromControls() };
    const grass_enhanced = trackBGrassEnh ? Boolean(trackBGrassEnh.checked) : base.grass_enhanced;
    return {
      ...base,
      grass_enhanced,
      wind_vec_xy: Array.isArray(base.wind_vec_xy) ? [base.wind_vec_xy[0], base.wind_vec_xy[1]] : readWindVecFromControls()
    };
  }

  function isFoliageDictDefault(f) {
    const wx = Array.isArray(f.wind_vec_xy) ? Number(f.wind_vec_xy[0]) : 0;
    const wy = Array.isArray(f.wind_vec_xy) ? Number(f.wind_vec_xy[1]) : 0;
    return (
      Boolean(f.grass_enhanced) === DEFAULT_FOLIAGE_STATE.grass_enhanced &&
      Math.abs(f.grass_density - DEFAULT_FOLIAGE_STATE.grass_density) < 1e-6 &&
      Math.abs(f.grass_blade_height_px - DEFAULT_FOLIAGE_STATE.grass_blade_height_px) < 1e-6 &&
      Math.abs(f.grass_bend_gain - DEFAULT_FOLIAGE_STATE.grass_bend_gain) < 1e-6 &&
      Math.abs(wx - DEFAULT_FOLIAGE_STATE.wind_vec_xy[0]) < 1e-6 &&
      Math.abs(wy - DEFAULT_FOLIAGE_STATE.wind_vec_xy[1]) < 1e-6 &&
      Math.abs(f.wind_gust_strength - DEFAULT_FOLIAGE_STATE.wind_gust_strength) < 1e-6 &&
      Math.abs(f.wind_gust_freq - DEFAULT_FOLIAGE_STATE.wind_gust_freq) < 1e-6
    );
  }

  function syncWaterControlsFromDict(water) {
    const w = water || DEFAULT_WATER_STATE;
    if (trackBWaterEnh) trackBWaterEnh.checked = Boolean(w.enhanced);
    if (trackBWaterQuant) trackBWaterQuant.value = String(w.quantize_levels);
    if (trackBWakeBudget) trackBWakeBudget.value = String(w.trail_budget);
  }

  function readWaterStateFromControls() {
    const base = loadedTrackBWater ? { ...DEFAULT_WATER_STATE, ...loadedTrackBWater } : { ...DEFAULT_WATER_STATE };
    const enhanced = trackBWaterEnh ? Boolean(trackBWaterEnh.checked) : base.enhanced;
    const qlRaw = trackBWaterQuant ? Number(trackBWaterQuant.value) : base.quantize_levels;
    const tbRaw = trackBWakeBudget ? Math.round(Number(trackBWakeBudget.value)) : base.trail_budget;
    return {
      ...base,
      enhanced,
      quantize_levels: Number.isFinite(qlRaw) ? Math.max(0, Math.min(16, qlRaw)) : DEFAULT_WATER_STATE.quantize_levels,
      trail_budget: Number.isFinite(tbRaw) ? Math.max(20, Math.min(128, tbRaw)) : DEFAULT_WATER_STATE.trail_budget
    };
  }

  function isWaterDictDefault(w) {
    return (
      Boolean(w.enhanced) === DEFAULT_WATER_STATE.enhanced &&
      w.layers_mask === DEFAULT_WATER_STATE.layers_mask &&
      Math.abs(w.quantize_levels - DEFAULT_WATER_STATE.quantize_levels) < 1e-6 &&
      Math.abs(w.caustics_strength - DEFAULT_WATER_STATE.caustics_strength) < 1e-6 &&
      Math.abs(w.ripple_strength - DEFAULT_WATER_STATE.ripple_strength) < 1e-6 &&
      Math.abs(w.shore_foam_rings - DEFAULT_WATER_STATE.shore_foam_rings) < 1e-6 &&
      Math.abs(w.bed_refraction_strength - DEFAULT_WATER_STATE.bed_refraction_strength) < 1e-6 &&
      Math.abs(w.wave_amp - DEFAULT_WATER_STATE.wave_amp) < 1e-6 &&
      w.trail_budget === DEFAULT_WATER_STATE.trail_budget
    );
  }

  function syncEntitiesFromEditor() {
    if (!editor || !editor.hasLoadedMap()) return;
    const st = editor.state;
    loadedTrackBUnits = cloneTrackBUnits(st.props);
    loadedTrackBPointLights = st.pointLights.map((l) => ({ ...l, pos_vs: [...l.pos_vs], color: [...l.color] }));
    const rings = st.rings.map((r) => ({ ...r, pos_xy: [...r.pos_xy], color: [...r.color] }));
    loadedTrackBTactical = (st.fowEnabled || rings.length > 0)
      ? { fow_enabled: Boolean(st.fowEnabled), rings }
      : null;
  }

  function resetTrackBState() {
    lastCanvas2dState = null;
    loadedTrackBCraters = [];
    loadedTrackBUnits = [];
    loadedTrackBPointLights = [];
    loadedTrackBTactical = null;
    loadedTrackBWater = null;
    loadedTrackBFoliage = null;
    if (trackBFowToggle) trackBFowToggle.checked = false;
    syncWaterControlsFromDict(DEFAULT_WATER_STATE);
    syncFoliageControlsFromDict(DEFAULT_FOLIAGE_STATE);
    if (trackBWakeDemo) trackBWakeDemo.checked = false;
    if (trackBWaterWipe) trackBWaterWipe.value = "0";
    if (trackBRotorDemo) trackBRotorDemo.checked = false;
    if (editor) {
      editor.state.resetWaterDefaults();
      editor.state.resetFoliageDefaults();
      editor.state.waterWipeX = 0.0;
      editor.setDemoWakeEnabled(false);
      editor.setRotorDemoEnabled(false);
    }
    updateTrackBReadout();
  }

  async function ensurePropsCatalogLoaded() {
    if (propsLoaded) return;
    propsLoaded = true;
    try {
      const res = await mapsProps();
      const list = Array.isArray(res) ? res : (Array.isArray(res?.props) ? res.props : []);
      if (list.length > 0) {
        availableProps = list
          .filter((p) => p && typeof p.id === "string" && p.id)
          .map((p) => ({
            id: p.id,
            label: p.label || p.id,
            unit_height_vox: isFiniteNum(p.unit_height_vox) ? p.unit_height_vox : 12.0
          }));
        if (availableProps.length > 0 && trackBPropSelect) {
          trackBPropSelect.innerHTML = availableProps
            .map((p) => `<option value="${esc(p.id)}" data-h="${esc(p.unit_height_vox)}">${esc(p.label)} (${esc(fmtNum(p.unit_height_vox, 0))}v)</option>`)
            .join("");
          editor?.setSelectedProp(availableProps[0].id, availableProps[0].unit_height_vox);
        }
      }
    } catch (_) {
      // Keep built-in fallback prop catalog
    }
  }

  editor = new TrackBEditorGL(trackBGlWrap, {
    onCameraChange(cam) {
      if (isFiniteNum(cam.yaw_deg)) trackBYawInput.value = String(Number(cam.yaw_deg.toFixed(1)));
      if (isFiniteNum(cam.pitch_deg)) trackBPitchInput.value = String(Number(cam.pitch_deg.toFixed(1)));
      if (isFiniteNum(cam.pixel_scale)) trackBScaleInput.value = String(Number(cam.pixel_scale.toFixed(1)));
      updateTrackBReadout();
    },
    onStateChange(kind) {
      if (kind === "props_changed" || kind === "lights_changed" || kind === "undo" || kind === "redo") {
        syncEntitiesFromEditor();
      }
      updateTrackBReadout();
    },
    onError(msg) {
      notify(msg, "error");
    }
  });
  editor.setCamera({
    yaw_deg: Number(trackBYawInput.value) || 35.0,
    pitch_deg: Number(trackBPitchInput.value) || 42.8,
    pixel_scale: Number(trackBScaleInput.value) || 2.0
  });

  function pushCameraInputsToEditor() {
    if (!editor) return;
    const yaw_deg = Number(trackBYawInput.value);
    const pitch_deg = Number(trackBPitchInput.value);
    const pixel_scale = Number(trackBScaleInput.value);
    editor.setCamera({
      ...(Number.isFinite(yaw_deg) ? { yaw_deg } : {}),
      ...(Number.isFinite(pitch_deg) ? { pitch_deg } : {}),
      ...(Number.isFinite(pixel_scale) ? { pixel_scale } : {})
    });
    updateTrackBReadout();
  }
  trackBYawInput.addEventListener("change", pushCameraInputsToEditor);
  trackBPitchInput.addEventListener("change", pushCameraInputsToEditor);
  trackBScaleInput.addEventListener("change", pushCameraInputsToEditor);

  trackBToolBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      const tool = btn.dataset.tbTool || "orbit";
      trackBToolBtns.forEach((b) => b.classList.toggle("active", b === btn));
      editor?.setTool(tool);
    });
  });

  trackBPropSelect?.addEventListener("change", () => {
    const opt = trackBPropSelect.selectedOptions?.[0];
    const h = Number(opt?.dataset?.h) || 12.0;
    editor?.setSelectedProp(trackBPropSelect.value, h);
  });

  trackBBrushRad?.addEventListener("input", () => {
    const v = Number(trackBBrushRad.value);
    if (editor && Number.isFinite(v)) editor.state.brushRadius = Math.max(2, Math.min(128, v));
  });
  trackBBrushStr?.addEventListener("input", () => {
    const v = Number(trackBBrushStr.value);
    if (editor && Number.isFinite(v)) {
      const c = Math.max(0.5, Math.min(48, v));
      editor.state.brushStrength = c;
      editor.state.craterDepth = c;
    }
  });
  trackBPyrToggle?.addEventListener("change", () => {
    if (!editor) return;
    editor.state.useHeightPyramid = Boolean(trackBPyrToggle.checked);
    editor.requestRender();
  });
  trackBFowToggle?.addEventListener("change", () => {
    if (!editor) return;
    editor.state.setFowEnabled(Boolean(trackBFowToggle.checked));
    syncEntitiesFromEditor();
    editor.requestRender();
    updateTrackBReadout();
  });
  trackBWaterEnh?.addEventListener("change", () => {
    if (!editor) return;
    editor.state.waterEnhanced = Boolean(trackBWaterEnh.checked);
    loadedTrackBWater = editor.state.isWaterDefault() ? null : editor.state.getWaterStateDict();
    editor.requestRender();
    updateTrackBReadout();
  });
  trackBWaterQuant?.addEventListener("input", () => {
    if (!editor) return;
    const v = Number(trackBWaterQuant.value);
    if (!Number.isFinite(v)) return;
    editor.state.waterQuantizeLevels = Math.max(0, Math.min(16, v));
    loadedTrackBWater = editor.state.isWaterDefault() ? null : editor.state.getWaterStateDict();
    editor.requestRender();
  });
  trackBWakeBudget?.addEventListener("input", () => {
    if (!editor) return;
    const v = Math.round(Number(trackBWakeBudget.value));
    if (!Number.isFinite(v)) return;
    editor.state.wakeTrailBudget = Math.max(20, Math.min(128, v));
    loadedTrackBWater = editor.state.isWaterDefault() ? null : editor.state.getWaterStateDict();
    editor.requestRender();
  });
  trackBWakeDemo?.addEventListener("change", () => {
    if (!editor) return;
    const on = Boolean(trackBWakeDemo.checked);
    if (on && !editor.state.waterEnhanced) {
      editor.state.waterEnhanced = true;
      if (trackBWaterEnh) trackBWaterEnh.checked = true;
      loadedTrackBWater = editor.state.isWaterDefault() ? null : editor.state.getWaterStateDict();
    }
    editor.setDemoWakeEnabled(on);
    updateTrackBReadout();
  });
  trackBWaterWipe?.addEventListener("input", () => {
    if (!editor) return;
    const v = Number(trackBWaterWipe.value);
    if (!Number.isFinite(v)) return;
    editor.state.waterWipeX = Math.max(0, Math.min(1, v / 100.0));
    editor.requestRender();
  });
  trackBGrassEnh?.addEventListener("change", () => {
    if (!editor) return;
    editor.state.grassEnhanced = Boolean(trackBGrassEnh.checked);
    loadedTrackBFoliage = editor.state.isFoliageDefault() ? null : editor.state.getFoliageStateDict();
    editor.requestRender();
    updateTrackBReadout();
  });
  function applyWindControlsToEditor() {
    if (!editor) return;
    editor.state.windVecXY = readWindVecFromControls();
    loadedTrackBFoliage = editor.state.isFoliageDefault() ? null : editor.state.getFoliageStateDict();
    editor.requestRender();
    updateTrackBReadout();
  }
  trackBWindDir?.addEventListener("input", applyWindControlsToEditor);
  trackBWindDir?.addEventListener("change", applyWindControlsToEditor);
  trackBWindStr?.addEventListener("input", applyWindControlsToEditor);
  trackBWindStr?.addEventListener("change", applyWindControlsToEditor);
  trackBRotorDemo?.addEventListener("change", () => {
    if (!editor) return;
    const on = Boolean(trackBRotorDemo.checked);
    if (on && !editor.state.grassEnhanced) {
      editor.state.grassEnhanced = true;
      if (trackBGrassEnh) trackBGrassEnh.checked = true;
      loadedTrackBFoliage = editor.state.isFoliageDefault() ? null : editor.state.getFoliageStateDict();
    }
    editor.setRotorDemoEnabled(on);
    updateTrackBReadout();
  });

  btnTrackBUndo?.addEventListener("click", () => editor?.undo());
  btnTrackBRedo?.addEventListener("click", () => editor?.redo());
  btnTrackBDelSel?.addEventListener("click", () => {
    if (!editor || !editor.hasLoadedMap()) return;
    const st = editor.state;
    if (st.selectedPropIndex >= 0 && st.selectedPropIndex < st.props.length) {
      st.pushUndo();
      st.props.splice(st.selectedPropIndex, 1);
      st.selectedPropIndex = -1;
      syncEntitiesFromEditor();
      editor.requestRender();
      updateTrackBReadout();
    } else if (st.selectedLightIndex >= 0 && st.selectedLightIndex < st.pointLights.length) {
      st.pushUndo();
      st.pointLights.splice(st.selectedLightIndex, 1);
      st.selectedLightIndex = -1;
      syncEntitiesFromEditor();
      editor.requestRender();
      updateTrackBReadout();
    } else {
      notify("Select a prop or light first (or Alt+Click one).", "warn");
    }
  });

  btnTrackBLoadMap?.addEventListener("click", async () => {
    const selectedMapId = container.querySelector("#v153-sim-map")?.value || "skirmish_valley.vsmap.json";
    const mapPath = `adapters/godot/rts_template/maps/${selectedMapId}`;
    btnTrackBLoadMap.disabled = true;
    try {
      await ensurePropsCatalogLoaded();
      const res = await mapsLoad(mapPath);
      const mapObj = (res && typeof res.vsmap === "object" && res.vsmap) || (res && typeof res.map === "object" && res.map) || res;
      if (!mapObj || mapObj.schema !== "vsmap/1") {
        throw new Error("Server returned invalid vsmap/1 payload.");
      }
      mapObj.biome = normalizeTrackBBiome(mapObj.biome);
      lastGeneratedMap = mapObj;
      resetTrackBState();
      await editor.loadVsmap(mapObj, res?.map_path || mapPath);
      syncEditorControlsFromState();
      notify(`Loaded ${selectedMapId} into live WebGL2 editor.`, "info");
    } catch (err) {
      notify(`Failed to load map into WebGL2 editor: ${err.message}`, "error");
    } finally {
      btnTrackBLoadMap.disabled = false;
    }
  });

  function readTrackBCamera() {
    const yaw_deg = Number(trackBYawInput.value);
    const pitch_deg = Number(trackBPitchInput.value);
    const pixel_scale = Number(trackBScaleInput.value);
    if (!Number.isFinite(yaw_deg) || yaw_deg < 0 || yaw_deg > 360) {
      notify("Track B yaw_deg must be between 0° and 360°.", "warn");
      return null;
    }
    if (!Number.isFinite(pitch_deg) || pitch_deg < 15 || pitch_deg > 80) {
      notify("Track B pitch_deg must be between 15° and 80°.", "warn");
      return null;
    }
    if (!Number.isFinite(pixel_scale) || pixel_scale < 1.0 || pixel_scale > 8.0) {
      notify("Track B pixel_scale must be between 1.0 and 8.0.", "warn");
      return null;
    }
    return { yaw_deg, pitch_deg, pixel_scale };
  }

  function cloneTrackBCraters(list) {
    return list.map((c) => ({
      ...c,
      ...(Array.isArray(c.xy) ? { xy: [...c.xy] } : {})
    }));
  }

  function cloneTrackBUnits(list) {
    return list.map((u) => ({
      ...u,
      ...(Array.isArray(u.world_xy) ? { world_xy: [...u.world_xy] } : {})
    }));
  }

  function buildTrackBStateOverride(cam, { clearCratersForBakedHeights = false } = {}) {
    syncEntitiesFromEditor();
    const base = lastCanvas2dState && typeof lastCanvas2dState === "object" ? lastCanvas2dState : {};
    const hasEditorMap = Boolean(editor && editor.hasLoadedMap());
    const rawBiome = hasEditorMap
      ? editor.state.biome
      : (typeof base.biome === "string" && base.biome ? base.biome : undefined);
    const state = {
      ...(rawBiome ? { biome: normalizeTrackBBiome(rawBiome) } : {}),
      ...(base.voxel && typeof base.voxel === "object" ? { voxel: { ...base.voxel } } : {}),
      ...(base.lighting && typeof base.lighting === "object" ? { lighting: { ...base.lighting } } : {}),
      ...(base.occlusion && typeof base.occlusion === "object" ? { occlusion: { ...base.occlusion } } : {}),
      camera: {
        ...(base.camera && typeof base.camera === "object" ? { ...base.camera } : {}),
        ...(hasEditorMap ? { center_vs: [editor.state.centerX, editor.state.centerY] } : {}),
        yaw_deg: cam.yaw_deg,
        pitch_deg: cam.pitch_deg,
        pixel_scale: cam.pixel_scale
      }
    };
    if (clearCratersForBakedHeights) {
      state.craters = [];
    } else if (lastCanvas2dState !== null || loadedTrackBCraters.length > 0) {
      state.craters = cloneTrackBCraters(loadedTrackBCraters);
    }
    if (hasEditorMap || lastCanvas2dState !== null || loadedTrackBUnits.length > 0) {
      state.units = cloneTrackBUnits(loadedTrackBUnits);
    }
    const plCheck = validatePointLights(loadedTrackBPointLights);
    if (plCheck.ok && plCheck.value.length > 0) {
      state.point_lights = plCheck.value;
    }
    const tacCheck = validateTactical(loadedTrackBTactical);
    if (tacCheck.ok && tacCheck.value) {
      state.tactical = tacCheck.value;
    }
    const curWater = hasEditorMap ? editor.state.getWaterStateDict() : readWaterStateFromControls();
    if (!isWaterDictDefault(curWater)) {
      const wCheck = validateWaterState(curWater);
      if (wCheck.ok) state.water = wCheck.value;
    }
    const curFoliage = hasEditorMap ? editor.state.getFoliageStateDict() : readFoliageStateFromControls();
    if (!isFoliageDictDefault(curFoliage)) {
      const fCheck = validateFoliageState(curFoliage);
      if (fCheck.ok) state.foliage = fCheck.value;
    }
    return state;
  }

  function currentTrackBMapStem() {
    if (lastGeneratedMap?.name) return String(lastGeneratedMap.name).replace(/[^A-Za-z0-9_-]/g, "_") || "map";
    const selectedMapId = container.querySelector("#v153-sim-map")?.value || "skirmish_valley.vsmap.json";
    return selectedMapId.replace(/\.vsmap\.json$/i, "").replace(/[^A-Za-z0-9_-]/g, "_") || "map";
  }

  async function runTrackBExport(forceBakedHeights = false) {
    const cam = readTrackBCamera();
    if (!cam) return;
    const hasEditorMap = Boolean(editor && editor.hasLoadedMap());
    const bakeSculpted = hasEditorMap && (forceBakedHeights || editor.state.sculptDirty);
    if (forceBakedHeights && !hasEditorMap) {
      notify("Load a map into the live WebGL2 canvas first.", "warn");
      return;
    }

    const activeBtn = forceBakedHeights ? btnTrackBExportSculpted : btnMapExpCanvas2d;
    activeBtn.disabled = true;
    try {
      const payload = {
        state: buildTrackBStateOverride(cam, { clearCratersForBakedHeights: bakeSculpted }),
        bundle_scripts: true
      };
      let sourceLabel = "inline";
      if (bakeSculpted) {
        payload.map = await editor.exportVsmap();
        sourceLabel = `${payload.map.name || currentTrackBMapStem()} (sculpted)`;
      } else if (lastGeneratedMap) {
        payload.map = lastGeneratedMap;
      } else {
        const selectedMapId = container.querySelector("#v153-sim-map")?.value || "skirmish_valley.vsmap.json";
        payload.map_path = `adapters/godot/rts_template/maps/${selectedMapId}`;
        sourceLabel = selectedMapId;
      }

      const res = await mapsExportCanvas2d(payload);
      const meta = res.metadata || {};
      const zipUrl = safeAssetUrl(res.zip_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);

      if (res.state_json && typeof res.state_json === "object" && !Array.isArray(res.state_json)) {
        lastCanvas2dState = {
          ...res.state_json,
          ...(typeof res.state_json.biome === "string" ? { biome: normalizeTrackBBiome(res.state_json.biome) } : {})
        };
        if (Array.isArray(res.state_json.craters)) {
          loadedTrackBCraters = cloneTrackBCraters(res.state_json.craters);
        }
        if (Array.isArray(res.state_json.units)) {
          loadedTrackBUnits = cloneTrackBUnits(res.state_json.units);
        }
        const plCheck = validatePointLights(res.state_json.point_lights);
        if (plCheck.ok) loadedTrackBPointLights = plCheck.value;
        const tacCheck = validateTactical(res.state_json.tactical);
        if (tacCheck.ok) loadedTrackBTactical = tacCheck.value;
        if (res.state_json.water !== undefined && res.state_json.water !== null) {
          const wCheck = validateWaterState(res.state_json.water);
          if (wCheck.ok) {
            loadedTrackBWater = wCheck.value;
            editor?.state.applyWaterStateDict(wCheck.value);
            syncWaterControlsFromDict(wCheck.value);
            editor?.requestRender();
          }
        } else {
          loadedTrackBWater = null;
          editor?.state.resetWaterDefaults();
          syncWaterControlsFromDict(DEFAULT_WATER_STATE);
          editor?.requestRender();
        }
        if (res.state_json.foliage !== undefined && res.state_json.foliage !== null) {
          const fCheck = validateFoliageState(res.state_json.foliage);
          if (fCheck.ok) {
            loadedTrackBFoliage = fCheck.value;
            editor?.state.applyFoliageStateDict(fCheck.value);
            syncFoliageControlsFromDict(fCheck.value);
            editor?.requestRender();
          }
        } else {
          loadedTrackBFoliage = null;
          editor?.state.resetFoliageDefaults();
          syncFoliageControlsFromDict(DEFAULT_FOLIAGE_STATE);
          editor?.requestRender();
        }
      }

      const craterCount = loadedTrackBCraters.length;
      const unitCount = loadedTrackBUnits.length;

      mapCanvas2dBox.hidden = false;
      mapCanvas2dBox.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "TRACK B READY", "ERR")}
          <strong>${esc(meta.map_name || sourceLabel)}</strong>
          <span class="v153-mono">yaw=${fmtNum(cam.yaw_deg, 1)}&deg; &middot; pitch=${fmtNum(cam.pitch_deg, 1)}&deg; &middot; scale=${fmtNum(cam.pixel_scale, 1)}x &middot; craters=${esc(craterCount)} &middot; units=${esc(unitCount)} &middot; lights=${esc(loadedTrackBPointLights.length)}</span>
          ${zipUrl ? `<a class="btn btn-xs btn-teal" href="${esc(zipUrl)}" download>Download Track B (.zip)</a>` : ""}
        </div>
        ${
          previewSrc
            ? `<div class="v153-preview-row"><img class="v153-map-img" style="image-rendering: pixelated;" src="${esc(previewSrc)}" alt="Track B VoxelTerrainCanvas2D Preview" /></div>`
            : ""
        }
      `;
      notify(`Exported Track B bundle (${meta.map_name || sourceLabel}).`, "info");
    } catch (err) {
      mapCanvas2dBox.hidden = false;
      mapCanvas2dBox.innerHTML = `<div class="v153-msg-err">Track B export failed: ${esc(err.message)}</div>`;
      notify(`Track B export failed: ${err.message}`, "error");
    } finally {
      activeBtn.disabled = false;
    }
  }

  btnMapExpCanvas2d.addEventListener("click", () => runTrackBExport(false));
  btnTrackBExportSculpted?.addEventListener("click", () => runTrackBExport(true));

  btnTrackBDlState.addEventListener("click", () => {
    const cam = readTrackBCamera();
    if (!cam) return;
    const base = lastCanvas2dState && typeof lastCanvas2dState === "object" ? lastCanvas2dState : {};
    const stem = currentTrackBMapStem();
    const rawBiome = (editor && editor.hasLoadedMap())
      ? editor.state.biome
      : (typeof base.biome === "string" && base.biome ? base.biome : (container.querySelector("#v153-map-biome")?.value || "temperate"));
    const override = buildTrackBStateOverride(cam);
    const doc = {
      schema: "vst2d/1",
      map_path: typeof base.map_path === "string" && base.map_path ? base.map_path : `${stem}.vsmap.json`,
      biome: normalizeTrackBBiome(rawBiome),
      craters: [],
      units: [],
      ...override
    };
    if (!Array.isArray(doc.camera.center_vs)) {
      doc.camera.center_vs = [0.0, 0.0];
    }
    const blob = new Blob([JSON.stringify(doc, null, 2)], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `${stem}_state.vst2d.json`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    notify(`Downloaded ${a.download}.`, "info");
  });

  btnTrackBLoadState.addEventListener("click", () => {
    trackBFileInput.value = "";
    trackBFileInput.click();
  });

  trackBFileInput.addEventListener("change", async () => {
    const file = trackBFileInput.files?.[0];
    if (!file) return;
    if (file.size > 262144) {
      notify("vst2d/1 JSON exceeds 256 KB limit.", "error");
      return;
    }

    let parsed;
    try {
      parsed = JSON.parse(await file.text());
    } catch (err) {
      notify(`Invalid vst2d/1 JSON: ${err.message}`, "error");
      return;
    }

    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed) || parsed.schema !== "vst2d/1") {
      notify('Invalid vst2d/1 JSON: schema must be "vst2d/1".', "error");
      return;
    }

    let nextBiome = null;
    if (parsed.biome !== undefined) {
      if (typeof parsed.biome !== "string" || !parsed.biome.trim()) {
        notify("Invalid vst2d/1 biome.", "error");
        return;
      }
      nextBiome = normalizeTrackBBiome(parsed.biome, "");
      if (!nextBiome) {
        notify(`Unknown vst2d/1 biome: ${parsed.biome}`, "error");
        return;
      }
    }

    const cam = parsed.camera && typeof parsed.camera === "object" && !Array.isArray(parsed.camera)
      ? parsed.camera
      : null;
    let nextYaw = null;
    let nextPitch = null;
    let nextScale = null;
    let nextCenter = null;
    if (cam) {
      if (cam.yaw_deg !== undefined) {
        if (!isFiniteNum(cam.yaw_deg)) {
          notify("Invalid vst2d/1 camera.yaw_deg.", "error");
          return;
        }
        nextYaw = ((cam.yaw_deg % 360) + 360) % 360;
      }
      if (cam.pitch_deg !== undefined) {
        if (!isFiniteNum(cam.pitch_deg) || cam.pitch_deg < 15 || cam.pitch_deg > 80) {
          notify("Invalid vst2d/1 camera.pitch_deg (must be 15..80).", "error");
          return;
        }
        nextPitch = cam.pitch_deg;
      }
      if (cam.pixel_scale !== undefined) {
        if (!isFiniteNum(cam.pixel_scale) || cam.pixel_scale < 1.0 || cam.pixel_scale > 8.0) {
          notify("Invalid vst2d/1 camera.pixel_scale (must be 1.0..8.0).", "error");
          return;
        }
        nextScale = cam.pixel_scale;
      }
      if (cam.center_vs !== undefined) {
        if (!Array.isArray(cam.center_vs) || cam.center_vs.length !== 2 || !cam.center_vs.every(isFiniteNum)) {
          notify("Invalid vst2d/1 camera.center_vs.", "error");
          return;
        }
        nextCenter = [...cam.center_vs];
      }
    }

    let nextCraters = [];
    if (parsed.craters !== undefined) {
      if (!Array.isArray(parsed.craters) || parsed.craters.length > 64) {
        notify("Invalid vst2d/1 craters[] (must be array of <= 64 objects).", "error");
        return;
      }
      for (let i = 0; i < parsed.craters.length; i++) {
        const check = validateCraterEntry(parsed.craters[i]);
        if (!check.ok) {
          notify(`Invalid vst2d/1 craters[${i}]: ${check.error}`, "error");
          return;
        }
        nextCraters.push(check.value);
      }
    }

    let nextUnits = [];
    if (parsed.units !== undefined) {
      if (!Array.isArray(parsed.units) || parsed.units.length > 128) {
        notify("Invalid vst2d/1 units[] (must be array of <= 128 objects).", "error");
        return;
      }
      for (let i = 0; i < parsed.units.length; i++) {
        const check = validateUnitEntry(parsed.units[i]);
        if (!check.ok) {
          notify(`Invalid vst2d/1 units[${i}]: ${check.error}`, "error");
          return;
        }
        nextUnits.push(check.value);
      }
    }

    const plCheck = validatePointLights(parsed.point_lights);
    if (!plCheck.ok) {
      notify(`Invalid vst2d/1 point_lights: ${plCheck.error}`, "error");
      return;
    }
    const tacCheck = validateTactical(parsed.tactical);
    if (!tacCheck.ok) {
      notify(`Invalid vst2d/1 tactical: ${tacCheck.error}`, "error");
      return;
    }
    let nextWater = null;
    if (parsed.water !== undefined && parsed.water !== null) {
      const wCheck = validateWaterState(parsed.water);
      if (!wCheck.ok) {
        notify(`Invalid vst2d/1 water: ${wCheck.error}`, "error");
        return;
      }
      nextWater = wCheck.value;
    }
    let nextFoliage = null;
    if (parsed.foliage !== undefined && parsed.foliage !== null) {
      const fCheck = validateFoliageState(parsed.foliage);
      if (!fCheck.ok) {
        notify(`Invalid vst2d/1 foliage: ${fCheck.error}`, "error");
        return;
      }
      nextFoliage = fCheck.value;
    }

    if (nextYaw !== null) trackBYawInput.value = String(nextYaw);
    if (nextPitch !== null) trackBPitchInput.value = String(nextPitch);
    if (nextScale !== null) trackBScaleInput.value = String(nextScale);

    lastCanvas2dState = { ...parsed, ...(nextBiome ? { biome: nextBiome } : {}) };
    loadedTrackBCraters = nextCraters;
    loadedTrackBUnits = nextUnits;
    loadedTrackBPointLights = plCheck.value;
    loadedTrackBTactical = tacCheck.value;
    loadedTrackBWater = nextWater;
    loadedTrackBFoliage = nextFoliage;

    if (editor && editor.hasLoadedMap()) {
      if (nextBiome) editor.state.setBiome(nextBiome);
      editor.setCamera({
        ...(nextYaw !== null ? { yaw_deg: nextYaw } : {}),
        ...(nextPitch !== null ? { pitch_deg: nextPitch } : {}),
        ...(nextScale !== null ? { pixel_scale: nextScale } : {}),
        ...(nextCenter !== null ? { center_vs: nextCenter } : {})
      });
      editor.setEntities({
        props: loadedTrackBUnits,
        pointLights: loadedTrackBPointLights,
        rings: loadedTrackBTactical?.rings || [],
        fowEnabled: Boolean(loadedTrackBTactical?.fow_enabled)
      });
      if (nextWater) editor.state.applyWaterStateDict(nextWater);
      else editor.state.resetWaterDefaults();
      if (nextFoliage) editor.state.applyFoliageStateDict(nextFoliage);
      else editor.state.resetFoliageDefaults();
      // Reset WebGL2 heights to clean base and replay parsed.craters[] into live heightfield
      editor.replayCraters(nextCraters);
      syncEditorControlsFromState();
    } else {
      if (editor) {
        if (nextWater) editor.state.applyWaterStateDict(nextWater);
        else editor.state.resetWaterDefaults();
        if (nextFoliage) editor.state.applyFoliageStateDict(nextFoliage);
        else editor.state.resetFoliageDefaults();
      }
      if (trackBFowToggle) {
        trackBFowToggle.checked = Boolean(loadedTrackBTactical?.fow_enabled);
      }
      syncWaterControlsFromDict(nextWater || DEFAULT_WATER_STATE);
      syncFoliageControlsFromDict(nextFoliage || DEFAULT_FOLIAGE_STATE);
    }

    mapCanvas2dBox.hidden = false;
    mapCanvas2dBox.innerHTML = `
      <div class="v153-res-row">
        ${badgeHtml(true, "VST2D LOADED", "ERR")}
        <strong>${esc(file.name)}</strong>
        <span class="v153-mono">yaw=${esc(trackBYawInput.value)}&deg; &middot; pitch=${esc(trackBPitchInput.value)}&deg; &middot; scale=${esc(trackBScaleInput.value)}x &middot; craters=${esc(loadedTrackBCraters.length)} &middot; units=${esc(loadedTrackBUnits.length)} &middot; lights=${esc(loadedTrackBPointLights.length)}</span>
      </div>
    `;
    notify(`Loaded vst2d/1 state (${loadedTrackBCraters.length} craters, ${loadedTrackBUnits.length} units, ${loadedTrackBPointLights.length} lights).`, "info");
  });

  // Budget Gauge Updater — fills and colors against Steady SB (LRU peak shown as context)
  function updateSbGauge(barEl, textEl, steady, peak, cap) {
    const effCap = Math.max(1, Number(cap) || 1);
    const s = Number(steady) || 0;
    const p = Number(peak) || 0;
    const pct = Math.min(100, Math.round((s / effCap) * 100));
    barEl.style.width = `${pct}%`;
    barEl.classList.remove("is-ok", "is-warn", "is-over");
    if (s > effCap) barEl.classList.add("is-over");
    else if (s > effCap * 0.75) barEl.classList.add("is-warn");
    else barEl.classList.add("is-ok");
    textEl.textContent = `${s} steady / ${effCap} SB (LRU peak ${p})`;
  }

  // Build Roster
  const btnRoster = container.querySelector("#v153-btn-roster-build");
  const rosterBox = container.querySelector("#v153-roster-result");
  btnRoster.addEventListener("click", async () => {
    const manifestPath = container.querySelector("#v153-roster-path").value.trim();
    const force = container.querySelector("#v153-roster-force").checked;
    const budget_mode = container.querySelector("#v153-roster-budget-mode").value || "match_partitioned";
    let payload = { force, budget_mode };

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
      const shdCap = b.shadow_cap_sb ?? 16;
      const impSteady = b.impostor_steady_sb ?? 0;
      const shdSteady = b.shadow_steady_sb ?? 0;
      const impPeak = b.impostor_peak_sb ?? 0;
      const shdPeak = b.shadow_peak_sb ?? 0;
      updateSbGauge(
        container.querySelector("#v153-sb-imp-bar"),
        container.querySelector("#v153-sb-imp-text"),
        impSteady,
        impPeak,
        impCap
      );
      updateSbGauge(
        container.querySelector("#v153-sb-shd-bar"),
        container.querySelector("#v153-sb-shd-text"),
        shdSteady,
        shdPeak,
        shdCap
      );

      const budgetOk = impSteady <= impCap && shdSteady <= shdCap;
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      const units = Array.isArray(res.units) ? res.units : [];
      const matchupAudits = Array.isArray(res.matchup_audits) ? res.matchup_audits : [];

      rosterBox.hidden = false;
      rosterBox.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok) && budgetOk && errs.length === 0, "BUDGET OK", "OVER BUDGET")}
          <span class="v153-badge v153-badge-info">${esc(res.budget_mode || budget_mode)}</span>
          <span class="v153-mono">units=${esc(res.unit_count ?? units.length)} · rebuilt=${esc(res.rebuilt ?? 0)} · cached=${esc(res.cached ?? 0)} · ${fmtNum(res.elapsed_ms, 1)} ms</span>
        </div>
        ${
          matchupAudits.length
            ? `<div class="v153-section-lbl">Matchup Audits (1v1 &amp; 3-FFA)</div>
              <table class="v153-table">
                <thead>
                  <tr><th>Matchup</th><th>Phase</th><th>Assets</th><th>Imp SB</th><th>Shd SB</th><th>VRAM</th><th>Status</th></tr>
                </thead>
                <tbody>
                  ${matchupAudits
                    .map(
                      (a) => `<tr>
                        <td class="v153-mono">${esc(a.matchup || "--")}</td>
                        <td>${esc(a.phase || "--")}</td>
                        <td class="v153-mono">${esc(a.asset_count ?? "--")}</td>
                        <td class="v153-mono">${esc(a.impostor_steady_sb ?? "--")} / ${esc(impCap)}</td>
                        <td class="v153-mono">${esc(a.shadow_steady_sb ?? "--")} / ${esc(shdCap)}</td>
                        <td class="v153-mono">${a.total_vram_mb != null ? `${fmtNum(a.total_vram_mb, 1)} / ${fmtNum(a.vram_cap_mb, 0)} MB` : "--"}</td>
                        <td>${badgeHtml(Boolean(a.ok), "PASS", "FAIL")}</td>
                      </tr>`
                    )
                    .join("")}
                </tbody>
              </table>`
            : ""
        }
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

  // Headless Sim-Probe
  const btnSim = container.querySelector("#v153-btn-sim-probe");
  const simBox = container.querySelector("#v153-sim-result");
  btnSim.addEventListener("click", async () => {
    const factionsRaw = container.querySelector("#v153-sim-factions").value || "vanguard,synapse";
    const factions = factionsRaw.split(",").map((s) => s.trim()).filter(Boolean);
    const map = container.querySelector("#v153-sim-map").value;
    const ticksVal = Math.round(Number(container.querySelector("#v153-sim-ticks").value));
    const seedVal = Math.round(Number(container.querySelector("#v153-sim-seed").value));

    if (!Number.isFinite(ticksVal) || ticksVal < 10 || ticksVal > 2400) {
      notify("Ticks must be between 10 and 2400.", "warn");
      return;
    }
    const seed = Number.isFinite(seedVal) ? seedVal : 1337;

    btnSim.disabled = true;
    try {
      const res = await simProbe({ factions, map, ticks: ticksVal, seed });
      const perFaction = res.per_faction && typeof res.per_faction === "object"
        ? Object.entries(res.per_faction)
        : [];
      const outcomeLabel = res.winner ? `WINNER: ${res.winner}` : (res.victory_state || "COMPLETE");

      simBox.hidden = false;
      simBox.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), outcomeLabel, "WARN")}
          <span class="v153-mono">hash=${esc(res.lockstep_hash ?? "--")} · ${fmtNum(res.elapsed_ms, 1)} ms · ticks=${esc(res.ticks ?? ticksVal)} · seed=${esc(res.seed ?? seed)} · ${esc(res.map || map)}</span>
        </div>
        ${
          perFaction.length
            ? `<table class="v153-table">
                <thead>
                  <tr><th>Faction</th><th>Units</th><th>Blds</th><th>Credits</th><th>Power</th><th>Tier</th><th>Spawn/Lost</th><th>Damage</th></tr>
                </thead>
                <tbody>
                  ${perFaction
                    .map(([key, f]) => {
                      const info = f || {};
                      const tierTitle = [
                        info.first_t2_tick != null ? `T2 @ ${info.first_t2_tick}` : "",
                        info.first_t3_tick != null ? `T3 @ ${info.first_t3_tick}` : ""
                      ].filter(Boolean).join(", ");
                      return `<tr>
                        <td class="v153-mono">${esc(info.faction || key)}</td>
                        <td class="v153-mono">${esc(info.alive_units ?? 0)}</td>
                        <td class="v153-mono">${esc(info.alive_buildings ?? 0)}</td>
                        <td class="v153-mono">${esc(info.credits ?? 0)}</td>
                        <td class="v153-mono">${esc(info.power_net ?? 0)}</td>
                        <td class="v153-mono" title="${esc(tierTitle)}">T${esc(info.tech_tier ?? 1)}</td>
                        <td class="v153-mono">${esc(info.units_spawned ?? 0)}/${esc(info.units_lost ?? 0)}</td>
                        <td class="v153-mono">${esc(info.damage_dealt_vox ?? 0)}</td>
                      </tr>`;
                    })
                    .join("")}
                </tbody>
              </table>`
            : `<div class="v153-empty-hint">No per-faction metrics returned.</div>`
        }
      `;
      notify(`Sim-Probe complete (${outcomeLabel}).`, "info");
    } catch (err) {
      simBox.hidden = false;
      simBox.innerHTML = `<div class="v153-msg-err">Sim-Probe failed: ${esc(err.message)}</div>`;
      notify(`Sim-Probe failed: ${err.message}`, "error");
    } finally {
      btnSim.disabled = false;
    }
  });

  return {
    setActive(flag) {
      const active = Boolean(flag);
      editor?.setActive(active);
      if (active) {
        ensurePropsCatalogLoaded();
        updateTrackBReadout();
      }
    },
    dispose() {
      editor?.dispose();
      editor = null;
    }
  };
}
