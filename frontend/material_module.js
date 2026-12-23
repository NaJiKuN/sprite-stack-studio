/**
 * VoxelStack Studio v1.0 — 4-bit Material ID Palette & Brush Module (Path B)
 *
 * Loads the canonical 16-entry MaterialLUT from `/api/materials` and exposes
 * clean swatches for painting canonical `masks_b64.material` overrides.
 */

export const FALLBACK_MATERIALS = [
  { id: 0, name: "Matte Armor", color: "#6b7280" },
  { id: 1, name: "Painted Steel", color: "#3b82f6" },
  { id: 2, name: "Brushed Metal", color: "#cbd5e1" },
  { id: 3, name: "Polished Chrome", color: "#f8fafc" },
  { id: 4, name: "Glass / Canopy", color: "#38bdf8" },
  { id: 5, name: "Rubber / Treads", color: "#1f2937" },
  { id: 6, name: "Concrete", color: "#9ca3af" },
  { id: 7, name: "Sand / Dirt", color: "#d6b27a" },
  { id: 8, name: "Foliage", color: "#22c55e" },
  { id: 9, name: "Wood", color: "#a16207" },
  { id: 10, name: "Wet / Gloss", color: "#0ea5e9" },
  { id: 11, name: "Ceramic", color: "#e2e8f0" },
  { id: 12, name: "Dark Gunmetal", color: "#475569" },
  { id: 13, name: "Copper / Brass", color: "#d97706" },
  { id: 14, name: "Hazard", color: "#eab308" },
  { id: 15, name: "Energy Core", color: "#a855f7" },
];

export class MaterialBrushController {
  constructor(containerEl, onSelectMaterial = null) {
    this.containerEl = containerEl;
    this.onSelectMaterial = onSelectMaterial;
    this.materials = FALLBACK_MATERIALS.slice();
    this.activeMaterialId = 2; // Brushed Metal default brush
  }

  async init() {
    try {
      const res = await fetch("/api/materials");
      if (res.ok) {
        const data = await res.json();
        const cols = data.preview_colors || [];
        if (Array.isArray(data.materials) && data.materials.length === 16) {
          this.materials = data.materials.map((m, i) => ({
            ...m,
            color: cols[i] || FALLBACK_MATERIALS[i].color,
          }));
        }
      }
    } catch {
      // Offline/static fallback already populated
    }
    this.render();
  }

  render() {
    if (!this.containerEl) return;
    this.containerEl.innerHTML = "";
    for (const mat of this.materials) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "swatch-btn" + (mat.id === this.activeMaterialId ? " active" : "");
      btn.style.background = mat.color;
      btn.title = `#${mat.id} ${mat.name}`;
      btn.dataset.materialId = String(mat.id);
      btn.addEventListener("click", () => {
        this.activeMaterialId = mat.id;
        this.render();
        if (this.onSelectMaterial) this.onSelectMaterial(mat);
      });
      this.containerEl.appendChild(btn);
    }
  }

  getActiveColor() {
    const found = this.materials.find((m) => m.id === this.activeMaterialId);
    return found ? found.color : "#cbd5e1";
  }
}
