/**
 * VoxelStack Studio v1.5.6 — Multi-Biome RTS Map Generator/Validator & Dual-Atlas Roster Tab
 */

import {
  mapsGenerate,
  mapsValidate,
  mapsExport2d,
  mapsExportCanvas2d,
  rosterBuild,
  simProbe,
  toPngDataUrl,
  safeAssetUrl
} from "./api_client.js?v=278";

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
      lastGeneratedMap = res.map || null;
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

  function isFiniteNum(v) {
    return typeof v === "number" && Number.isFinite(v);
  }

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

  function buildTrackBStateOverride(cam) {
    const base = lastCanvas2dState && typeof lastCanvas2dState === "object" ? lastCanvas2dState : {};
    const state = {
      ...(typeof base.biome === "string" && base.biome ? { biome: base.biome } : {}),
      ...(base.voxel && typeof base.voxel === "object" ? { voxel: { ...base.voxel } } : {}),
      ...(base.lighting && typeof base.lighting === "object" ? { lighting: { ...base.lighting } } : {}),
      ...(base.occlusion && typeof base.occlusion === "object" ? { occlusion: { ...base.occlusion } } : {}),
      camera: {
        ...(base.camera && typeof base.camera === "object" ? { ...base.camera } : {}),
        yaw_deg: cam.yaw_deg,
        pitch_deg: cam.pitch_deg,
        pixel_scale: cam.pixel_scale
      }
    };
    if (lastCanvas2dState !== null || loadedTrackBCraters.length > 0) {
      state.craters = cloneTrackBCraters(loadedTrackBCraters);
    }
    if (lastCanvas2dState !== null || loadedTrackBUnits.length > 0) {
      state.units = cloneTrackBUnits(loadedTrackBUnits);
    }
    return state;
  }

  function currentTrackBMapStem() {
    if (lastGeneratedMap?.name) return String(lastGeneratedMap.name).replace(/[^A-Za-z0-9_-]/g, "_") || "map";
    const selectedMapId = container.querySelector("#v153-sim-map")?.value || "skirmish_valley.vsmap.json";
    return selectedMapId.replace(/\.vsmap\.json$/i, "").replace(/[^A-Za-z0-9_-]/g, "_") || "map";
  }

  btnMapExpCanvas2d.addEventListener("click", async () => {
    const cam = readTrackBCamera();
    if (!cam) return;

    const payload = {
      state: buildTrackBStateOverride(cam),
      bundle_scripts: true
    };
    let sourceLabel = "inline";
    if (lastGeneratedMap) {
      payload.map = lastGeneratedMap;
    } else {
      const selectedMapId = container.querySelector("#v153-sim-map")?.value || "skirmish_valley.vsmap.json";
      payload.map_path = `adapters/godot/rts_template/maps/${selectedMapId}`;
      sourceLabel = selectedMapId;
    }

    btnMapExpCanvas2d.disabled = true;
    try {
      const res = await mapsExportCanvas2d(payload);
      const meta = res.metadata || {};
      const zipUrl = safeAssetUrl(res.zip_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);

      if (res.state_json && typeof res.state_json === "object" && !Array.isArray(res.state_json)) {
        lastCanvas2dState = res.state_json;
        if (Array.isArray(res.state_json.craters)) {
          loadedTrackBCraters = cloneTrackBCraters(res.state_json.craters);
        }
        if (Array.isArray(res.state_json.units)) {
          loadedTrackBUnits = cloneTrackBUnits(res.state_json.units);
        }
      }

      const craterCount = loadedTrackBCraters.length;
      const unitCount = loadedTrackBUnits.length;

      mapCanvas2dBox.hidden = false;
      mapCanvas2dBox.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "TRACK B READY", "ERR")}
          <strong>${esc(meta.map_name || sourceLabel)}</strong>
          <span class="v153-mono">yaw=${fmtNum(cam.yaw_deg, 1)}&deg; &middot; pitch=${fmtNum(cam.pitch_deg, 1)}&deg; &middot; scale=${fmtNum(cam.pixel_scale, 1)}x &middot; craters=${esc(craterCount)} &middot; units=${esc(unitCount)}</span>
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
      btnMapExpCanvas2d.disabled = false;
    }
  });

  btnTrackBDlState.addEventListener("click", () => {
    const cam = readTrackBCamera();
    if (!cam) return;
    const base = lastCanvas2dState && typeof lastCanvas2dState === "object" ? lastCanvas2dState : {};
    const stem = currentTrackBMapStem();
    const doc = {
      schema: "vst2d/1",
      map_path: typeof base.map_path === "string" && base.map_path ? base.map_path : `${stem}.vsmap.json`,
      biome: typeof base.biome === "string" && base.biome ? base.biome : (container.querySelector("#v153-map-biome")?.value || "temperate"),
      craters: [],
      units: [],
      ...buildTrackBStateOverride(cam)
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

    const cam = parsed.camera && typeof parsed.camera === "object" && !Array.isArray(parsed.camera)
      ? parsed.camera
      : null;
    let nextYaw = null;
    let nextPitch = null;
    let nextScale = null;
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
    }

    let nextCraters = [];
    if (parsed.craters !== undefined) {
      if (
        !Array.isArray(parsed.craters) ||
        parsed.craters.length > 64 ||
        !parsed.craters.every((c) => c && typeof c === "object" && !Array.isArray(c))
      ) {
        notify("Invalid vst2d/1 craters[] (must be array of <= 64 objects).", "error");
        return;
      }
      nextCraters = cloneTrackBCraters(parsed.craters);
    }

    let nextUnits = [];
    if (parsed.units !== undefined) {
      if (
        !Array.isArray(parsed.units) ||
        parsed.units.length > 128 ||
        !parsed.units.every((u) => u && typeof u === "object" && !Array.isArray(u))
      ) {
        notify("Invalid vst2d/1 units[] (must be array of <= 128 objects).", "error");
        return;
      }
      nextUnits = cloneTrackBUnits(parsed.units);
    }

    if (nextYaw !== null) trackBYawInput.value = String(nextYaw);
    if (nextPitch !== null) trackBPitchInput.value = String(nextPitch);
    if (nextScale !== null) trackBScaleInput.value = String(nextScale);

    lastCanvas2dState = parsed;
    loadedTrackBCraters = nextCraters;
    loadedTrackBUnits = nextUnits;

    mapCanvas2dBox.hidden = false;
    mapCanvas2dBox.innerHTML = `
      <div class="v153-res-row">
        ${badgeHtml(true, "VST2D LOADED", "ERR")}
        <strong>${esc(file.name)}</strong>
        <span class="v153-mono">yaw=${esc(trackBYawInput.value)}&deg; &middot; pitch=${esc(trackBPitchInput.value)}&deg; &middot; scale=${esc(trackBScaleInput.value)}x &middot; craters=${esc(loadedTrackBCraters.length)} &middot; units=${esc(loadedTrackBUnits.length)}</span>
      </div>
    `;
    notify(`Loaded vst2d/1 state (${loadedTrackBCraters.length} craters, ${loadedTrackBUnits.length} units).`, "info");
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

  return {};
}
