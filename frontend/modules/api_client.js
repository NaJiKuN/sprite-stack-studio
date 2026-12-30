/**
 * VoxelStack Studio v1.5.6 — API v2 Client Module
 * Pure vanilla ES6 fetch wrapper supporting JSON and FormData payloads with
 * uniform error extraction for all `/api/v2/*` endpoints.
 */

export class ApiV2Error extends Error {
  constructor(message, status = 0, payload = null) {
    super(message);
    this.name = "ApiV2Error";
    this.status = status;
    this.payload = payload;
  }
}

async function parseResponseBody(res) {
  const ct = (res.headers.get("content-type") || "").toLowerCase();
  if (ct.includes("application/json")) {
    try {
      return await res.json();
    } catch (_) {
      return null;
    }
  }
  try {
    const txt = await res.text();
    if (!txt) return null;
    try {
      return JSON.parse(txt);
    } catch (_) {
      return { text: txt };
    }
  } catch (_) {
    return null;
  }
}

function extractErrorMessage(res, data) {
  if (data && typeof data === "object") {
    if (typeof data.detail === "string" && data.detail) return data.detail;
    if (Array.isArray(data.detail) && data.detail.length > 0) {
      const first = data.detail[0];
      if (typeof first === "string") return first;
      if (first && typeof first.msg === "string") return first.msg;
    }
    if (typeof data.error === "string" && data.error) return data.error;
    if (typeof data.message === "string" && data.message) return data.message;
  }
  return `HTTP ${res.status} ${res.statusText || ""}`.trim();
}

/**
 * Perform a POST request to an `/api/v2/*` endpoint using JSON or FormData.
 * @param {string} url
 * @param {object|FormData} body
 * @param {RequestInit} [options]
 * @returns {Promise<any>}
 */
export async function postV2(url, body = {}, options = {}) {
  const isFormData = typeof FormData !== "undefined" && body instanceof FormData;
  const headers = { ...(options.headers || {}) };
  let encodedBody;

  if (isFormData) {
    encodedBody = body;
  } else {
    if (!headers["Content-Type"] && !headers["content-type"]) {
      headers["Content-Type"] = "application/json";
    }
    encodedBody = JSON.stringify(body ?? {});
  }

  let res;
  try {
    res = await fetch(url, {
      method: "POST",
      ...options,
      headers,
      body: encodedBody
    });
  } catch (err) {
    throw new ApiV2Error(err?.message || "Network request failed", 0, null);
  }

  const data = await parseResponseBody(res);
  if (!res.ok) {
    throw new ApiV2Error(extractErrorMessage(res, data), res.status, data);
  }
  return data;
}

/**
 * Perform a GET request to an `/api/v2/*` endpoint.
 * @param {string} url
 * @param {RequestInit} [options]
 * @returns {Promise<any>}
 */
export async function getV2(url, options = {}) {
  const headers = { ...(options.headers || {}) };
  let res;
  try {
    res = await fetch(url, {
      method: "GET",
      ...options,
      headers
    });
  } catch (err) {
    throw new ApiV2Error(err?.message || "Network request failed", 0, null);
  }

  const data = await parseResponseBody(res);
  if (!res.ok) {
    throw new ApiV2Error(extractErrorMessage(res, data), res.status, data);
  }
  return data;
}

const SAFE_IMAGE_DATA_URL_RE = /^(?:data:image\/(?:png|webp|jpeg);base64,)?[A-Za-z0-9+/=\s]+$/;

/**
 * Validate and normalize a base64 PNG/WEBP/JPEG data URL.
 * Returns "" if the input contains invalid characters or an unsupported scheme.
 * @param {any} val
 * @returns {string}
 */
export function toPngDataUrl(val) {
  if (!val) return "";
  const s = String(val).trim();
  if (!s || !SAFE_IMAGE_DATA_URL_RE.test(s)) return "";
  return s.startsWith("data:") ? s : `data:image/png;base64,${s}`;
}

/**
 * Validate an asset download/preview URL to allow only clean relative paths
 * starting with "/" (not "//" or "/\\") or http(s) URLs.
 * Returns "" if unsafe.
 * @param {any} url
 * @returns {string}
 */
export function safeAssetUrl(url) {
  if (!url) return "";
  const s = String(url).trim();
  if (!s || /[\u0000-\u001f\u007f]/.test(s)) return "";
  if (s.startsWith("/") && !s.startsWith("//") && !s.startsWith("/\\")) {
    return s;
  }
  try {
    const parsed = new URL(s);
    if (parsed.protocol === "http:" || parsed.protocol === "https:") {
      return s;
    }
  } catch (_) {}
  return "";
}

/**
 * Helper to build a FormData payload from plain fields + file entries.
 * @param {Record<string, any>} fields
 * @param {Record<string, File|Blob>} [files]
 * @returns {FormData}
 */
export function buildFormData(fields = {}, files = {}) {
  const fd = new FormData();
  for (const [k, v] of Object.entries(fields)) {
    if (v === undefined || v === null) continue;
    if (typeof v === "object") {
      fd.append(k, JSON.stringify(v));
    } else {
      fd.append(k, String(v));
    }
  }
  for (const [k, f] of Object.entries(files)) {
    if (f) fd.append(k, f);
  }
  return fd;
}

// ==================== CSG & REFERENCE ENDPOINTS ====================

export function csgBuild(payload) {
  return postV2("/api/v2/csg/build", payload);
}

export function plyBuild(payload) {
  return postV2("/api/v2/ply/build", payload);
}

export function llmAuthorCheck(payload) {
  return postV2("/api/v2/llm/author-check", payload);
}

export function docRoute(topic, schemaJson = false) {
  const flag = schemaJson ? "1" : "0";
  return getV2(`/api/v2/doc-route/${encodeURIComponent(topic)}?schema_json=${flag}`);
}

export function refRefine(payload) {
  return postV2("/api/v2/ref/refine", payload);
}

export function refLookRound(payload) {
  return postV2("/api/v2/ref/look-round", payload);
}

export function validateAsset(payload) {
  return postV2("/api/v2/validate-asset", payload);
}

// ==================== MAPS & ROSTER ENDPOINTS ====================

export function mapsGenerate(payload) {
  return postV2("/api/v2/maps/generate", payload);
}

export function mapsValidate(payload) {
  return postV2("/api/v2/maps/validate", payload);
}

export function mapsExport2d(payload) {
  return postV2("/api/v2/maps/export-2d", payload);
}

export function mapsExportCanvas2d(payload) {
  return postV2("/api/v2/maps/export-canvas2d", payload);
}

export function mapsLoad(mapPath) {
  return getV2(`/api/v2/maps/load?map_path=${encodeURIComponent(String(mapPath || ""))}`);
}

export function mapsProps() {
  return getV2("/api/v2/maps/props");
}

export function rosterBuild(payload) {
  return postV2("/api/v2/roster/build", payload);
}

export function simProbe(payload) {
  return postV2("/api/v2/sim/probe", payload);
}

// ==================== UNIVERSAL EXPORT ENDPOINTS ====================

export function exportSpritesheet(payload) {
  return postV2("/api/v2/export/spritesheet", payload);
}

export function exportPathA(payload) {
  return postV2("/api/v2/export/path-a", payload);
}

export function exportAseprite(payload) {
  return postV2("/api/v2/export/aseprite", payload);
}

export function exportSingleHtml(payload) {
  return postV2("/api/v2/export/single-html", payload);
}

export function exportTileset(payload) {
  return postV2("/api/v2/export/tileset", payload);
}

export const apiV2 = {
  getV2,
  postV2,
  buildFormData,
  csgBuild,
  plyBuild,
  llmAuthorCheck,
  docRoute,
  refRefine,
  refLookRound,
  validateAsset,
  mapsGenerate,
  mapsValidate,
  mapsExport2d,
  mapsExportCanvas2d,
  mapsLoad,
  mapsProps,
  rosterBuild,
  simProbe,
  exportSpritesheet,
  exportPathA,
  exportAseprite,
  exportSingleHtml,
  exportTileset
};
