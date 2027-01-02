"""VoxelStack Studio — Live Machine-Readable Capability Introspection Registry (`engine/capabilities.py`).

Pure Python stdlib + existing `engine/` modules (zero external dependencies).
Introspects the live codebase directly as the single source of truth so MCP tools,
MCP Resources, `doc_router.py`, CLI tooling, and Zero-Omission Anti-Drift gates
never drift from the actual engine implementation.
"""

from __future__ import annotations

import ast
import functools
import json
from pathlib import Path
import re
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent

CAPABILITY_DOMAINS: tuple[str, ...] = (
    "cli",
    "rest",
    "schemas",
    "asset_craft",
    "vfx",
    "motion",
    "terrain_2d",
    "path_b_3d",
    "rts_lockstep",
    "web_studio",
    "mcp",
    "skills",
)

CATALOG_NAMES: tuple[str, ...] = (
    "vfx_presets",
    "vfx_ramps",
    "materials",
    "biomes",
    "body_plans",
    "motion_primitives",
    "tactical_2d",
    "presenter_viewmodes",
    "diagnostics",
    "gates",
)

SCHEMA_IDS: tuple[str, ...] = (
    "vscsg2",
    "vsply1",
    "vsvfx1",
    "vst2d1",
    "vsmap1",
    "vsroster1",
    "vssyncforensics1",
)

SURFACE_PATTERNS: tuple[str, ...] = (
    "panel_seams",
    "rivet_trim",
    "bayer_weathering",
    "wood_planks",
    "stone_masonry",
    "roof_tiles",
    "leaf_clusters",
    "cloth_folds",
    "metal_glints",
)

INTEROP_EXPORT_FORMATS: tuple[str, ...] = (
    "path_a",
    "spritesheet",
    "aseprite",
    "single_html",
    "tileset",
    "map_2d",
    "terrain_2d",
    "vox",
    "glb",
    "package",
    "apng",
)

MICRO_DIRECTIVE_TOPICS: tuple[str, ...] = (
    "volume",
    "walk",
    "tiles",
    "effects",
    "identity",
)

PRESENTER_MODES: tuple[dict[str, Any], ...] = (
    {"id": "nearest", "int": 0, "desc": "Direct 1:1 nearest-neighbor crisp pixel blit (default, 0 extra viewport pass)"},
    {"id": "sharp_bilinear", "int": 1, "desc": "Texel-center prefiltered sharp bilinear for fractional 1080p/1440p/4K scaling"},
    {"id": "integer", "int": 2, "desc": "Strict integer-multiple pillarboxed/letterboxed pixel-perfect scaling"},
    {"id": "crt_subtle", "int": 3, "desc": "Subtle scanline + warm mask preset layered over sharp texel presentation"},
)

VIEW_MODES: tuple[dict[str, Any], ...] = (
    {"id": "final", "int": 0, "desc": "Full lit + outlined + emissive + bloom composite (default)"},
    {"id": "sprite_stack", "int": 1, "desc": "Exploded 3D slice-stack visualization (marchStack, outline suppressed)"},
    {"id": "normals", "int": 2, "desc": "World/view normal-map diagnostic visualization"},
    {"id": "volume_ao", "int": 3, "desc": "Baked 3D voxel ambient occlusion diagnostic pass"},
    {"id": "wipe", "int": 4, "desc": "4-band diagonal wipe comparing Final / Sprite Stack / Normals / Volume AO"},
)

_MOTION_CLASS_ROLES: dict[str, dict[str, str]] = {
    "SecondOrderScalar": {"group": "foundation", "purpose": "Analytic 2nd-order spring-damper ODE (scalar) with Lyapunov rest snap"},
    "SecondOrderVec2": {"group": "foundation", "purpose": "Analytic 2nd-order spring-damper ODE (2D vector) for inertia/tilt"},
    "ChassisBody2D": {"group": "primitive", "purpose": "Tracked/wheeled vehicle pitch+roll suspension, acceleration squat, recoil impulse & engine rumble"},
    "TurretController2D": {"group": "primitive", "purpose": "Unwrapped-radian yaw tracking, slew limits, and gyroscopic hull-tilt stabilization (e.g. 80%)"},
    "DistanceGait2D": {"group": "helper", "purpose": "Stride-distance phase accumulator driving ground-locked foot cycles"},
    "ProceduralWalker2D": {"group": "primitive", "purpose": "Biped/quadruped/hexapod stride gait, stomp squash, hip lean, and foot contact triggers"},
    "FixedWingBody2D": {"group": "primitive", "purpose": "Fixed-wing aircraft banking roll, turn radius, altitude climb, and contrail emission"},
    "RotorBlurState": {"group": "helper", "purpose": "Helicopter/VTOL rotor spin-up angular velocity and blur-disc alpha state"},
    "HoverFloat2D": {"group": "primitive", "purpose": "Anti-grav/VTOL multi-harmonic hover bob, directional lean, and downwash coupling"},
    "ChainBody2D": {"group": "primitive", "purpose": "Articulated multi-segment chains (serpents, trailers, tethered buoys, cables)"},
    "BallisticHopBody2D": {"group": "primitive", "purpose": "Parabolic hop/leap trajectories with takeoff crouch and landing impact squash"},
    "SignalBeacon2D": {"group": "auxiliary", "purpose": "Expanding concentric radar/comms signal arcs with periodic pulse envelopes"},
    "OrganicWave2D": {"group": "primitive", "purpose": "Soft-body breathing, wind sway, and sinusoidal organic undulation"},
    "OrbitPath2D": {"group": "auxiliary", "purpose": "Circular/elliptical orbital satellite, drone, or defense-orb motion"},
    "Actuator2D": {"group": "auxiliary", "purpose": "Linear pistons, recoil slides, gates, radar sweep pauses, and mechanical strokes"},
    "SubterraneanBurrow2D": {"group": "primitive", "purpose": "Subterranean dive/underground/emerge state machine driving clip_z_offset and dust bursts"},
    "JumpjetBody2D": {"group": "primitive", "purpose": "Rocket-assisted jumpjet ballistic flight with AGL lift, pitch-forward thrust, and touchdown impulse"},
    "LocomotionOverrideStack2D": {"group": "composer", "purpose": "Priority override stack composing burrow, jumpjet, stun, or amphibious modes without clobbering base locomotion"},
}

COOKBOOK_RECIPES: dict[str, dict[str, Any]] = {
    "amphibious_tank_water_turret": {
        "id": "amphibious_tank_water_turret",
        "title": "Amphibious Tank with Gyro Turret on 6-Layer Pixel Water",
        "systems": ["VoxelTerrainCanvas2D(water_enhanced=true)", "SpriteStack2D(buoyancy+mirror_z)", "ChassisBody2D", "TurretController2D(gyro_scale=0.2)", "register_water_wake_source"],
        "causal_rules": [
            "Register wake source with reserved=true for hero craft so FIFO wake eviction never drops it.",
            "Keep buoyancy + chassis + recoil as distinct named layers in SpriteStack2D Pose Layer Stack (world_shear_xy) so 360° camera rotation rotates all shears coherently.",
            "Apply part_deform_scale=0.20 on turret part while hull stays at 1.00 so turret stabilizes 80% against wave roll.",
        ],
        "verify": ["VRAM <= 262,144 B (lazy wake +8,192 B = 257,610 B)", "DC == 1", "scene_headless_capture(water_enhanced=True)"],
    },
    "burrow_ambush_searchlight": {
        "id": "burrow_ambush_searchlight",
        "title": "Subterranean Ambush Revealed by Sweeping Searchlight & Sonic Wave",
        "systems": ["SubterraneanBurrow2D", "LocomotionOverrideStack2D", "u_searchlights[4](SWEEP/FOLLOW)", "query_searchlight_reveal", "trigger_sonic_wave", "vpl_light_steps=8"],
        "causal_rules": [
            "Drive burrow via LocomotionOverrideStack2D so base ChassisBody2D/ProceduralWalker2D state resumes seamlessly on emerge.",
            "SubterraneanBurrow2D outputs clip_z_offset synced to SpriteStack2D; unit sinks smoothly into terrain without z-fighting.",
            "FoW is evaluated BEFORE WAVE_SONIC and lighting in voxel_terrain_canvas2d.gdshader — hidden shroud cells never leak silhouettes.",
            "Use single-site vpl_light_steps (e.g. 8) which supersedes shading_bands automatically without double quantization.",
        ],
        "verify": ["scene_headless_capture(searchlights_enabled=True, vpl_light_steps=8, burrow_demo=True, sonic_wave=True)", "orphans_delta == 0"],
    },
    "jumpjet_infantry_vfx_burst": {
        "id": "jumpjet_infantry_vfx_burst",
        "title": "Jumpjet Infantry Squad with PixelFX Thruster & Impact Dust",
        "systems": ["vscsg/2(extends:infantry_humanoid)", "JumpjetBody2D", "LocomotionOverrideStack2D", "vsvfx/1(ember_drift/cannon_muzzle)", "SpriteStackVfx2D"],
        "causal_rules": [
            "Author infantry using extends:'infantry_humanoid' + spec_kits, enable snap_voxel_bob=true, and audit with craft_audit_asset(motion_qa=True, biome=...).",
            "Keep JumpjetBody2D AGL altitude added cleanly to world_z in controller _sync_scene so shadows displace along sun throw vector.",
            "Lock vsvfx/1 ramps to one of the 25 VFX_RAMPS with palette_lock so thruster sparks stay coherent with unit shading.",
        ],
        "verify": ["craft_audit_asset(role='infantry', motion_qa=True)", "craft_audit_vfx(preset='ember_drift')", "scene_headless_capture(jumpjet_demo=True)"],
    },
    "hd2x_4k_presenter_pipeline": {
        "id": "hd2x_4k_presenter_pipeline",
        "title": "Crisp 4K Sub-Pixel 2x HD Asset + Sharp-Bilinear Presenter Pipeline",
        "systems": ["export-path-a(--hd-subpixel-2x)", "export-spritesheet(--hd-subpixel-2x)", "export-single-html(--presenter sharp_bilinear)", "Game2DController.set_presenter_mode"],
        "causal_rules": [
            "Symmetric 4-pass quarter-pixel supersampling doubles edge fidelity while preserving exact binary alpha, palette lock, and 0 cross-frame bleed.",
            "Use presenter='sharp_bilinear' for fractional display resolutions (1080p/1440p) or 'integer' for strict pixel-locked 4K.",
            "Never pass --hd-subpixel-2x on vsvfx/1 JSON inputs (strictly rejected for 3D .vsvox inputs only).",
        ],
        "verify": ["craft_export_bundle(format='path_a', hd_subpixel_2x=True)", "craft_export_bundle(format='single_html', presenter='sharp_bilinear')"],
    },
    "multi_biome_rts_match": {
        "id": "multi_biome_rts_match",
        "title": "Deterministic Tournament RTS Map, Dual-Atlas Roster & Clean-Room SDK Ship",
        "systems": ["vsmap/1(Q22.10)", "vsroster/1(Dual-Atlas SB)", "install-sdk(--with-template/--with-2d-template)", "sim-probe"],
        "causal_rules": [
            "Validate symmetry_mae_vox, build_area_parity_pct, and q10_fim_parity_pct via validate_map before shipping.",
            "Keep faction roster inside Impostor <= 64 SB and Shadow <= 16 SB (live RTS gate <= 13/16) with MIN_RIVAL_OKLAB_DE >= 0.18.",
            "Exported Godot projects never depend on cli.py at runtime and must contain 0 SDK class_name annotations in 2D templates and 0 res:// literals inside voxel_path_b/.",
        ],
        "verify": ["world_pipeline(action='generate_map')", "world_pipeline(action='validate_map')", "world_pipeline(action='build_roster')", "sim_run_probe"],
    },
    "lockstep_desync_triage": {
        "id": "lockstep_desync_triage",
        "title": "Non-Invasive Lockstep Desync Forensics (Zero-Mutation Triage)",
        "systems": ["RtsSyncForensics.gd", "run_sim_probe.gd(--forensics-out)", "scripts/lockstep_forensics.py(vssyncforensics/1)", "sim_run_probe", "sim_diff_forensics"],
        "causal_rules": [
            "Capture traces from two runs/peers via sim_run_probe(forensics_out=...) without touching frozen RtsUnitSim.gd.",
            "Compare via sim_diff_forensics which performs lossless 16-char hex u64 and decimal-string i64 comparison across all 7 subsystems (units, projectiles, build_queues, resources, craters, flow_meta, rng).",
            "Check truncated_before_divergence / no_overlapping_ticks flags before trusting the earliest reported tick.",
        ],
        "verify": ["sim_run_probe(forensics_out=...)", "sim_diff_forensics(trace_a_path=..., trace_b_path=...)"],
    },
}


def _read_version() -> str:
    vf = REPO_ROOT / "VERSION"
    return vf.read_text(encoding="utf-8").strip() if vf.is_file() else "0.0.0"


def _read_sw_cache_version() -> tuple[str, int]:
    sw_path = REPO_ROOT / "frontend" / "sw.js"
    if not sw_path.is_file():
        return ("unknown", 0)
    txt = sw_path.read_text(encoding="utf-8")
    cm = re.search(r'const\s+CACHE_NAME\s*=\s*"([^"]+)"', txt)
    sm = re.search(r"const\s+SHELL_URLS\s*=\s*\[(.*?)\];", txt, flags=re.DOTALL)
    urls = re.findall(r'"([^"]+)"', sm.group(1)) if sm else []
    return (cm.group(1) if cm else "unknown", len(urls))


def _literal_eval_safe(node: ast.AST | None) -> Any:
    if node is None:
        return None
    try:
        return ast.literal_eval(node)
    except Exception:
        return None


def _extract_flags_from_func_node(fn_node: ast.AST) -> list[dict[str, Any]]:
    flags: list[dict[str, Any]] = []
    seen: set[str] = set()
    for node in ast.walk(fn_node):
        if not isinstance(node, ast.Call):
            continue
        func = node.func
        if not (isinstance(func, ast.Attribute) and func.attr == "add_argument"):
            continue
        names: list[str] = []
        for arg in node.args:
            val = _literal_eval_safe(arg)
            if isinstance(val, str):
                names.append(val)
        if not names:
            continue
        primary = next((n for n in names if n.startswith("--")), names[0])
        if primary in seen:
            continue
        seen.add(primary)
        entry: dict[str, Any] = {"names": names}
        for kw in node.keywords:
            if kw.arg in ("default", "choices", "required", "action", "help"):
                val = _literal_eval_safe(kw.value)
                if val is not None:
                    entry[kw.arg] = list(val) if isinstance(val, tuple) else val
                elif kw.arg == "choices":
                    entry["choices"] = ast.unparse(kw.value)
        flags.append(entry)
    return flags


@functools.lru_cache(maxsize=1)
def introspect_cli_subcommands() -> list[dict[str, Any]]:
    """Parse `cli.py` AST to extract all dispatched subcommands and their flags."""
    cli_path = REPO_ROOT / "cli.py"
    src = cli_path.read_text(encoding="utf-8")
    tree = ast.parse(src, filename=str(cli_path))

    func_map: dict[str, ast.FunctionDef] = {
        node.name: node for node in tree.body if isinstance(node, ast.FunctionDef)
    }
    dispatched: list[tuple[str, str]] = []
    for m in re.finditer(r'raw_argv\[0\]\s*==\s*"([a-z0-9-]+)"\s*:\s*\n\s*return\s+([a-zA-Z0-9_]+)\(', src):
        cmd, handler = m.group(1), m.group(2)
        if not any(c == cmd for c, _ in dispatched):
            dispatched.append((cmd, handler))

    results: list[dict[str, Any]] = []
    for cmd, handler_name in dispatched:
        fn = func_map.get(handler_name)
        flags: list[dict[str, Any]] = []
        if fn is not None:
            flags = _extract_flags_from_func_node(fn)
            # Also inspect helper `_build_<cmd>_parser()` calls inside the handler.
            for call in ast.walk(fn):
                if isinstance(call, ast.Call) and isinstance(call.func, ast.Name):
                    callee = func_map.get(call.func.id)
                    if callee is not None and "parser" in callee.name:
                        extra = _extract_flags_from_func_node(callee)
                        existing = {f["names"][0] for f in flags}
                        for ef in extra:
                            if ef["names"][0] not in existing:
                                flags.append(ef)
                                existing.add(ef["names"][0])
        # Extract one-line description from parser call if present.
        desc = ""
        for f_candidate in (fn, func_map.get(f"_build_{cmd.replace('-', '_')}_parser")):
            if f_candidate is None:
                continue
            for call in ast.walk(f_candidate):
                if isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute) and call.func.attr == "ArgumentParser":
                    for kw in call.keywords:
                        if kw.arg == "description":
                            val = _literal_eval_safe(kw.value)
                            if isinstance(val, str):
                                desc = val.strip()
                                break
                if desc:
                    break
            if desc:
                break

        results.append(
            {
                "command": cmd,
                "handler": handler_name,
                "description": desc,
                "flags": flags,
                "flag_names": [next((n for n in f["names"] if n.startswith("--")), f["names"][0]) for f in flags],
            }
        )
    return results


@functools.lru_cache(maxsize=1)
def introspect_rest_routes() -> list[dict[str, Any]]:
    """Parse `server_routers/*.py` to extract all `/api/v2/*` routes and parsed fields."""
    routers_dir = REPO_ROOT / "server_routers"
    routes: list[dict[str, Any]] = []
    for rp in sorted(routers_dir.glob("*.py")):
        if rp.name in ("__init__.py", "security.py"):
            continue
        src = rp.read_text(encoding="utf-8")
        tree = ast.parse(src, filename=str(rp))
        func_map: dict[str, ast.AST] = {
            node.name: node for node in tree.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        }
        for node in tree.body:
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            for dec in node.decorator_list:
                if not isinstance(dec, ast.Call) or not isinstance(dec.func, ast.Attribute):
                    continue
                if dec.func.attr not in ("get", "post", "put", "delete", "patch"):
                    continue
                path_arg = _literal_eval_safe(dec.args[0]) if dec.args else None
                if not isinstance(path_arg, str):
                    continue
                # Gather `fields.get("<key>")` and `body.get("<key>")` across handler + delegated helper.
                inspected_nodes = [node]
                for sub in ast.walk(node):
                    if isinstance(sub, ast.Call) and isinstance(sub.func, ast.Name):
                        helper = func_map.get(sub.func.id)
                        if helper is not None and helper not in inspected_nodes:
                            inspected_nodes.append(helper)
                field_keys: set[str] = set()
                for target_fn in inspected_nodes:
                    for sub in ast.walk(target_fn):
                        if (
                            isinstance(sub, ast.Call)
                            and isinstance(sub.func, ast.Attribute)
                            and sub.func.attr == "get"
                            and isinstance(sub.func.value, ast.Name)
                            and sub.func.value.id in ("fields", "body")
                            and sub.args
                        ):
                            k = _literal_eval_safe(sub.args[0])
                            if isinstance(k, str):
                                field_keys.add(k)
                routes.append(
                    {
                        "method": dec.func.attr.upper(),
                        "path": f"/api/v2{path_arg}",
                        "router": rp.name,
                        "handler": node.name,
                        "fields": sorted(field_keys),
                    }
                )
    return routes


@functools.lru_cache(maxsize=1)
def introspect_motion_primitives() -> list[dict[str, Any]]:
    """Parse `adapters/godot/SpriteStackMotion2D.gd` live for all classes & public methods."""
    gd_path = REPO_ROOT / "adapters" / "godot" / "SpriteStackMotion2D.gd"
    lines = gd_path.read_text(encoding="utf-8").splitlines()
    classes: list[dict[str, Any]] = []
    current: dict[str, Any] | None = None
    for idx, line in enumerate(lines, 1):
        cm = re.match(r"^class\s+(\w+)\s+extends\s+(\w+)\s*:", line)
        if cm:
            name = cm.group(1)
            if name.startswith("_"):
                current = None
                continue
            meta = _MOTION_CLASS_ROLES.get(name, {"group": "primitive", "purpose": ""})
            current = {
                "name": name,
                "extends": cm.group(2),
                "group": meta["group"],
                "purpose": meta["purpose"],
                "line": idx,
                "methods": [],
            }
            classes.append(current)
            continue
        if current is not None:
            fm = re.match(r"^\t(?:static\s+)?func\s+([a-zA-Z][a-zA-Z0-9_]*)\s*\(([^)]*)\)", line)
            if fm and not fm.group(1).startswith("_"):
                current["methods"].append(fm.group(1))
    return classes


@functools.lru_cache(maxsize=1)
def introspect_tactical_2d() -> dict[str, Any]:
    """Parse `VoxelTerrainCanvas2D.gd` & `voxel_terrain_canvas2d.gdshader` for live 2D runtime API."""
    gd_path = REPO_ROOT / "adapters" / "godot" / "VoxelTerrainCanvas2D.gd"
    sh_path = REPO_ROOT / "adapters" / "godot" / "voxel_terrain_canvas2d.gdshader"
    gd_txt = gd_path.read_text(encoding="utf-8")
    sh_txt = sh_path.read_text(encoding="utf-8")

    public_funcs = sorted(
        {
            m.group(1)
            for m in re.finditer(r"^(?:static\s+)?func\s+([a-zA-Z][a-zA-Z0-9_]*)\s*\(", gd_txt, flags=re.M)
            if not m.group(1).startswith("_")
        }
    )
    shader_uniforms = sorted(
        {m.group(1) for m in re.finditer(r"^\s*uniform\s+\S+\s+([a-zA-Z_][a-zA-Z0-9_]*)", sh_txt, flags=re.M)}
    )
    return {
        "node_script": "adapters/godot/VoxelTerrainCanvas2D.gd",
        "shader": "adapters/godot/voxel_terrain_canvas2d.gdshader",
        "draw_calls": 1,
        "vram_bytes_129": 249418,
        "vram_budget_bytes": 262144,
        "lazy_wake_extra_bytes": 8192,
        "public_methods_count": len(public_funcs),
        "key_subsystems": {
            "point_lights": {"uniform": "u_point_light_pos_rad[16]", "max": 16, "dc_cost": 0},
            "searchlights": {
                "uniform": "u_searchlight_origin_cone[4]",
                "max": 4,
                "modes": ["STATIC", "SWEEP", "CIRCLE", "FOLLOW"],
                "methods": [f for f in public_funcs if "searchlight" in f],
                "dc_cost": 0,
            },
            "vpl_lighting": {
                "uniform": "vpl_light_steps",
                "range": "0 (disabled) or 2..32 (recommended 4/8/16)",
                "rule": "Single-site chroma-preserving quantization; supersedes shading_bands automatically.",
            },
            "tactical_waves": {
                "uniform": "u_tactical_wave_p0_p1[4]",
                "max": 4,
                "kinds": ["WAVE_SONIC (kind=1, ramp-safe ground refraction)", "WAVE_LASER (kind=2, beam + halo)"],
                "fow_rule": "Strictly gated on fow_is_vis (FoW hoisted before waves & lighting).",
                "methods": [f for f in public_funcs if "wave" in f or "sonic" in f or "laser" in f],
            },
            "water": {
                "opt_in": "water_enhanced",
                "layers": 6,
                "methods": [f for f in public_funcs if "water" in f or "wake" in f],
            },
            "foliage_air": {
                "opt_in": "grass_enhanced",
                "max_rotors": 4,
                "max_blasts": 8,
                "methods": [f for f in public_funcs if any(k in f for k in ("rotor", "blast", "air", "wind", "brush"))],
            },
            "tactical_layer": {
                "fow_states": {"0": "SHROUD", "128": "EXPLORED", "255": "VISIBLE"},
                "tread_tex": "256x256 2-bit packed R8 (16,384 B)",
                "tactical_rings_max": 16,
                "height_pyramid": "2-level conservative L1(8x8)+L2(32x32) FixAABB+DDA (+1,088 B)",
            },
        },
        "shader_uniform_count": len(shader_uniforms),
        "public_methods": public_funcs,
    }


@functools.lru_cache(maxsize=1)
def introspect_gates() -> dict[str, Any]:
    """Parse `verify_vertical_slice.gd` `_GATE_REGISTRY` for all live Godot G1-G36 gates."""
    vs_path = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_vertical_slice.gd"
    txt = vs_path.read_text(encoding="utf-8")
    reg_m = re.search(r"const\s+_GATE_REGISTRY[^=]*=\s*\[([\s\S]*?)\n\]", txt)
    entries: list[dict[str, Any]] = []
    all_g_nums: set[int] = set()
    if reg_m:
        for line in reg_m.group(1).splitlines():
            tags = re.findall(r'"([^"]+)"', line)
            sm = re.search(r'"script"\s*:\s*([A-Za-z0-9_]+)', line)
            if tags:
                entries.append({"tags": tags, "script_const": sm.group(1) if sm else ""})
                for tg in tags:
                    gm = re.fullmatch(r"G(\d+)", tg)
                    if gm:
                        all_g_nums.add(int(gm.group(1)))
    return {
        "range": f"G{min(all_g_nums)}-G{max(all_g_nums)}" if all_g_nums else "unknown",
        "gate_numbers": sorted(all_g_nums),
        "registry_entries": entries,
        "mutation_audit": "scripts/mutation_gate_audit.py (10/10 cross-runtime kill rate)",
        "singularity_gate": "tests/test_v171_ai_singularity.py",
    }


@functools.lru_cache(maxsize=1)
def introspect_skills() -> list[dict[str, Any]]:
    """Scan `skills/*/SKILL.md` live for registered skills, line counts, and reference cards."""
    skills_dir = REPO_ROOT / "skills"
    out: list[dict[str, Any]] = []
    if not skills_dir.is_dir():
        return out
    for d in sorted(p for p in skills_dir.iterdir() if p.is_dir()):
        sm = d / "SKILL.md"
        if not sm.is_file():
            continue
        text = sm.read_text(encoding="utf-8")
        lines = text.splitlines()
        desc = ""
        dm = re.search(r"^description:\s*(.*)$", text, flags=re.M)
        if dm:
            raw = dm.group(1).strip()
            if raw in (">-", ">", "|", "|-"):
                fm_end = text.find("\n---", 3)
                block = text[dm.end() : fm_end if fm_end != -1 else dm.end() + 400]
                desc = " ".join(ln.strip() for ln in block.splitlines() if ln.strip())
            else:
                desc = raw.strip("\"'")
        refs = sorted(str(r.relative_to(d)) for r in (d / "references").glob("*.md")) if (d / "references").is_dir() else []
        out.append(
            {
                "name": d.name,
                "skill_md_lines": len(lines),
                "max_lines": 140,
                "description": desc,
                "references": refs,
            }
        )
    return out


@functools.lru_cache(maxsize=1)
def introspect_catalogs() -> dict[str, Any]:
    """Import live engine catalogs with zero static list duplication."""
    from engine import aesthetic_qa
    from engine import csg_voxel
    from engine import map_builder
    from engine import materials
    from engine import ply_dsl
    from engine import roster_builder
    from engine import spec_kits
    from engine import vfx_tree

    biomes: dict[str, Any] = {}
    for bname in sorted(map_builder.BIOME_CONFIGS.keys()):
        g = aesthetic_qa.resolve_biome_ground_rgb(bname)
        biomes[bname] = {
            "c0_hex": g["c0_hex"],
            "c1_hex": g["c1_hex"],
            "c0_oklab": [round(x, 4) for x in g["c0_oklab"]],
            "c1_oklab": [round(x, 4) for x in g["c1_oklab"]],
        }

    mats = [
        {
            "id": int(spec[0]),
            "name": str(spec[1]),
            "roughness": float(spec[2]),
            "spec_gain": float(spec[3]),
            "metallic": float(spec[4]),
            "fresnel": float(spec[5]),
        }
        for spec in materials.DEFAULT_MATERIAL_SPECS
    ]

    vfx_presets = {
        name: {
            "tier": "core" if name in vfx_tree.BUILTIN_VFX_PRESETS else "extended",
            "role": str(spec.get("role", "")),
            "duration_s": float(spec.get("duration_s", 0.0)),
            "loop": bool(spec.get("loop", False)),
            "node_count": len(spec.get("nodes") or []),
        }
        for name, spec in sorted(vfx_tree.ALL_VFX_PRESETS.items())
    }

    return {
        "vfx_presets": {
            "count": len(vfx_presets),
            "core_count": len(vfx_tree.BUILTIN_VFX_PRESETS),
            "extended_count": len(vfx_tree.VFX_EXTENDED_PRESETS),
            "presets": vfx_presets,
            "node_kinds": sorted(vfx_tree.VFX_NODE_KINDS),
            "roles": sorted(vfx_tree.VFX_ROLES),
            "ease_modes": sorted(vfx_tree.VFX_EASE_MODES),
            "fade_modes": sorted(vfx_tree.VFX_FADE_MODES),
            "builtin_palettes": sorted(vfx_tree.BUILTIN_PALETTES.keys()),
        },
        "vfx_ramps": {
            "count": len(vfx_tree.VFX_RAMPS),
            "names": sorted(vfx_tree.VFX_RAMPS.keys()),
            "ramps": {k: list(v) for k, v in sorted(vfx_tree.VFX_RAMPS.items())},
        },
        "materials": {
            "count": len(mats),
            "items": mats,
        },
        "biomes": {
            "count": len(biomes),
            "names": sorted(biomes.keys()),
            "aliases": dict(sorted(aesthetic_qa.BIOME_ALIASES.items())),
            "configs": biomes,
        },
        "body_plans": {
            "body_plans": sorted(csg_voxel.BODY_PLANS.keys()),
            "surface_patterns": list(SURFACE_PATTERNS),
            "csg_ops": sorted(csg_voxel.VALID_OP_TYPES),
            "sdf_ops": sorted(csg_voxel._SDF_OP_TYPES),
            "blend_modes": sorted(csg_voxel.VALID_BLEND_MODES),
            "kitbash_macros": sorted(csg_voxel.KITBASH_MACRO_TYPES),
            "arch_macros": sorted(csg_voxel.ARCH_MACRO_TYPES),
            "interop_formats": list(INTEROP_EXPORT_FORMATS),
            "micro_directives": list(MICRO_DIRECTIVE_TOPICS),
            "spec_kits_templates": sorted(spec_kits.BUILTIN_TEMPLATES.keys()),
            "ply_ops": sorted(ply_dsl.get_ply_schema_json()["ops"].keys()),
        },
        "motion_primitives": {
            "class_count": len(introspect_motion_primitives()),
            "classes": introspect_motion_primitives(),
        },
        "tactical_2d": introspect_tactical_2d(),
        "presenter_viewmodes": {
            "presenter_modes": list(PRESENTER_MODES),
            "view_modes": list(VIEW_MODES),
            "depth_buckets": "D24 Depth-Bucket opt-in (depthBuckets: true, stable entityId independent of array index, G4)",
            "hd_subpixel_2x": "Symmetric 4-pass quarter-pixel 2x HD voxel baking (--hd-subpixel-2x on export-path-a & export-spritesheet)",
        },
        "diagnostics": {
            "count": len(roster_builder.REPAIR_HINTS),
            "codes": dict(sorted(roster_builder.REPAIR_HINTS.items())),
        },
        "gates": introspect_gates(),
    }


def get_invariants() -> dict[str, Any]:
    """Return frozen boundaries, ecosystem counts, and causal coordinate contracts."""
    sw_cache, shell_count = _read_sw_cache_version()
    return {
        "version": _read_version(),
        "frozen_core_zero_diff": [
            "engine/vsvox.py (0 B vs v1.5.9)",
            "requirements.txt (6 Python packages only; pure stdlib MCP)",
            "adapters/godot/voxel_path_b/* (LLM_CONTRACT.md == 143 lines, 0 res://)",
            "adapters/godot/rts_template/* (Lockstep Hash == 3592460399058673855)",
            "adapters/godot/vertical_slice/tests/verify_g29_v160.gd..verify_g36_v170.gd",
        ],
        "protected_counts": {
            "cli_subcommands": len(introspect_cli_subcommands()),
            "rest_v2_routes": len(introspect_rest_routes()),
            "js_files": 22,
            "sw_cache": sw_cache,
            "shell_urls": shell_count,
            "track_b_vram_bytes": 249418,
            "track_b_vram_cap_bytes": 262144,
            "track_b_draw_calls": 1,
            "path_b_combat_dc_cap": 18,
            "path_b_shadow_sb_cap": 13,
            "impostor_sb_cap": 64,
            "shadow_sb_cap": 16,
            "skill_md_max_lines": 140,
        },
        "causal_coordinate_contracts": {
            "voxelstack_axes": "Z-up (+X right/forward heading in 2D motion, +Y forward in 3D vsvox, +Z up)",
            "godot_3d_conversion": "vsvox_to_godot_pos(v) = (x, z, y); vsvox_to_godot_quat(q) = Quaternion(-q.x, -q.z, -q.y, q.w)",
            "default_elevation_deg": 42.8,
            "oprt8_tilt_cap_deg": 8.0,
            "fixed_point_q10": "1024 = 1.0 vox (vsmap/1 Q22.10, RtsUnitSim pure int64)",
            "pose_layer_stack": "Store world_shear_xy in world space and rotate by yaw_deg at shader upload so 360° camera orbit stays physically coherent.",
            "pivot_contract": "CPU voxel center = (w-1)*0.5; GPU Rect2 center = w*0.5 — never mix.",
            "zero_sdk_class_name_in_2d_templates": "Load SpriteStack2D/Batch2D/VoxelTerrainCanvas2D/SpriteStackMotion2D dynamically via load() and type as Node2D/Node/RefCounted.",
        },
    }


def get_schema_spec(schema_id: str) -> dict[str, Any]:
    """Return canonical machine-readable contract for each of the 7 declarative schemas."""
    from engine import csg_voxel
    from engine import map_builder
    from engine import ply_dsl
    from engine import vfx_tree

    key = str(schema_id or "").strip().lower().replace("/", "").replace("_", "")
    aliases = {
        "vscsg2": "vscsg2",
        "vscsg": "vscsg2",
        "vsply1": "vsply1",
        "vsply": "vsply1",
        "vsvfx1": "vsvfx1",
        "vsvfx": "vsvfx1",
        "vst2d1": "vst2d1",
        "vst2d": "vst2d1",
        "vsmap1": "vsmap1",
        "vsmap": "vsmap1",
        "vsroster1": "vsroster1",
        "vsroster": "vsroster1",
        "vssyncforensics1": "vssyncforensics1",
        "forensics": "vssyncforensics1",
    }
    norm = aliases.get(key)
    if norm is None:
        raise ValueError(f"Unknown schema '{schema_id}'. Valid schemas: {', '.join(SCHEMA_IDS)}")

    if norm == "vsply1":
        return ply_dsl.get_ply_schema_json()
    if norm == "vscsg2":
        return {
            "schema": "vscsg/2",
            "supported_schemas": sorted(csg_voxel.SUPPORTED_CSG_SCHEMAS),
            "top_level_fields": ["schema", "asset_id", "role", "canonical_dz", "voxel_size", "extends", "with", "use", "palette", "bones", "parts", "sockets", "clips", "review"],
            "ops": sorted(csg_voxel.VALID_OP_TYPES),
            "sdf_ops": sorted(csg_voxel._SDF_OP_TYPES),
            "blend_modes": sorted(csg_voxel.VALID_BLEND_MODES),
            "kitbash_macros": sorted(csg_voxel.KITBASH_MACRO_TYPES),
            "arch_macros": sorted(csg_voxel.ARCH_MACRO_TYPES),
            "body_plans": sorted(csg_voxel.BODY_PLANS.keys()),
            "surface_patterns": list(SURFACE_PATTERNS),
            "limits": {
                "max_coord": csg_voxel.CSG_MAX_COORD,
                "max_extent": csg_voxel.CSG_MAX_EXTENT,
                "max_axis_voxels": csg_voxel.CSG_MAX_AXIS_VOXELS,
                "max_op_depth": csg_voxel.MAX_OP_DEPTH,
            },
            "cli": "python3 cli.py build-csg <spec.json> --out <dir> [--kit-dir <dir>] [--ref ref.png --fit]",
            "rest": "POST /api/v2/csg/build",
        }
    if norm == "vsvfx1":
        return {
            "schema": vfx_tree.VFX_SCHEMA,
            "top_level_fields": ["schema", "id", "extends", "role", "seed", "duration_s", "loop", "palette", "palette_lock", "ramp", "pixel_size", "outline_px", "fade_mode", "z_layer", "act", "nodes"],
            "node_kinds": sorted(vfx_tree.VFX_NODE_KINDS),
            "roles": sorted(vfx_tree.VFX_ROLES),
            "ease_modes": sorted(vfx_tree.VFX_EASE_MODES),
            "fade_modes": sorted(vfx_tree.VFX_FADE_MODES),
            "z_layers": sorted(vfx_tree.VFX_Z_LAYERS),
            "presets_count": len(vfx_tree.ALL_VFX_PRESETS),
            "ramps_count": len(vfx_tree.VFX_RAMPS),
            "limits": {
                "max_nodes": vfx_tree.MAX_NODES,
                "max_duration_s": vfx_tree.MAX_DURATION_S,
                "max_radius_px": vfx_tree.MAX_RADIUS_PX,
                "max_specks_per_node": vfx_tree.MAX_SPECKS_PER_NODE,
                "max_total_peak_specks": vfx_tree.MAX_TOTAL_PEAK_SPECKS,
                "max_camera_kick_px": vfx_tree.MAX_CAMERA_KICK_PX,
                "max_hitstop_s": vfx_tree.MAX_HITSTOP_S,
            },
            "cli": "python3 cli.py author-check <vfx.json> [--vfx-frames 8] [--gif] | cli.py export-spritesheet <vfx.json> --out <dir> --fps 12 --cell-size 64",
        }
    if norm == "vst2d1":
        return {
            "schema": "vst2d/1",
            "top_level_fields": ["schema", "map_path", "biome", "camera", "voxel", "lighting", "occlusion", "craters", "units"],
            "optional_omit_when_default_fields": ["point_lights", "tactical", "water", "foliage", "searchlights"],
            "lighting_optional_fields": ["vpl_light_steps (0 disabled or 2..32)"],
            "limits": {
                "craters_max": 64,
                "units_max": 128,
                "point_lights_max": 16,
                "tactical_rings_max": 16,
                "searchlights_max": 4,
                "camera_pitch_deg": [15.0, 80.0],
                "pixel_scale": [1.0, 8.0],
                "vram_budget_bytes": 262144,
            },
            "searchlight_canonical_keys": [
                "id", "origin_vox", "target_xy", "cone_rad", "range_vox", "color",
                "intensity", "behavior_mode", "sweep_amp_rad", "sweep_speed", "orbit_radius_vox", "phase",
            ],
            "cli": "python3 cli.py export-terrain-2d <map.vsmap.json> --out <dir> [--state-json preset.vst2d.json]",
            "rest": "POST /api/v2/maps/export-canvas2d",
        }
    if norm == "vsmap1":
        return {
            "schema": "vsmap/1",
            "fixed_point": "Q22.10 (<i4 int32, 1024 = 1.0 vox) + RFC-1950 zlib Base64",
            "biomes": sorted(map_builder.BIOME_CONFIGS.keys()),
            "players_range": [2, 8],
            "grid_sizes": [129, 257, 513],
            "validation_metrics": ["symmetry_mae_vox", "build_area_parity_pct", "q10_fim_parity_pct"],
            "cli": "python3 cli.py generate-map --biome <biome> --players <2..8> --out <file.vsmap.json> && cli.py validate-map <file.vsmap.json>",
            "rest": "POST /api/v2/maps/generate | POST /api/v2/maps/validate | GET /api/v2/maps/load",
        }
    if norm == "vsroster1":
        return {
            "schema": "vsroster/1",
            "top_level_fields": ["schema", "name", "factions", "units"],
            "budget_modes": ["match_partitioned", "global"],
            "limits": {
                "impostor_sb_max": 64,
                "shadow_sb_max": 16,
                "rts_live_shadow_sb_target": 13,
                "min_rival_oklab_de": 0.18,
                "min_team_mask_ratio": 0.01,
            },
            "cli": "python3 cli.py build-roster <manifest.json> --out <dir> [--force] [--json]",
            "rest": "POST /api/v2/roster/build",
        }
    return {
        "schema": "vssyncforensics/1",
        "subsystems": ["units", "projectiles", "build_queues", "resources", "craters", "flow_meta", "rng"],
        "lossless_rules": {
            "u64_hex_fields": ["total_hash", "rng_state_u64", "dirty_sector_mask_u64"],
            "i64_decimal_fields": ["credits_i64", "harvest_income_total_i64", "power_gen_i64", "power_drain_i64", "remaining_i64", "cargo_i64"],
        },
        "statuses": ["identical", "diverged", "diverged_before_window", "no_overlapping_ticks"],
        "cli": "python3 cli.py sim-probe --forensics-out trace.json && python3 scripts/lockstep_forensics.py trace_a.json trace_b.json --json",
        "mcp_tools": ["sim_run_probe", "sim_diff_forensics"],
    }


def get_composability_matrix() -> dict[str, Any]:
    """Return causal composition rules explaining how subsystems combine safely."""
    return {
        "principles": [
            "Layered Pose Stack: SpriteStack2D accumulates named pose layers in world space (world_shear_xy) and rotates once by view yaw so Buoyancy + Chassis + Recoil + Burrow + Jumpjet never clobber each other.",
            "Override Stack: LocomotionOverrideStack2D arbitrates exclusive modes (burrow, jumpjet, stun) cleanly above base ground/amphibious movement.",
            "Zero-VRAM Tactical Composition: u_point_lights[16], u_searchlights[4], u_tactical_waves[4], vpl_light_steps, and Air Field rotors/blasts are pure shader uniforms (+0 DC, 0 B extra VRAM).",
            "Single-Site Quantization: setting vpl_light_steps >= 2 automatically supersedes shading_bands so light ramps never double-band.",
            "FoW-First Security: voxel_terrain_canvas2d.gdshader hoists fow_is_vis before WAVE_SONIC, WAVE_LASER, and dynamic lighting so shroud never leaks hidden terrain/units.",
            "Anti-Goodhart Verification: never optimize one metric alone; always pair quantitative QA (aesthetic_qa + motion_qa + liveness) with Vision inspection of rendered strips/proof boards.",
        ],
        "recipes": list(COOKBOOK_RECIPES.values()),
    }


def get_cookbook_recipe(recipe_id: str) -> dict[str, Any]:
    rid = str(recipe_id or "").strip().lower()
    if rid not in COOKBOOK_RECIPES:
        raise ValueError(f"Unknown cookbook recipe '{recipe_id}'. Valid recipes: {', '.join(sorted(COOKBOOK_RECIPES))}")
    return COOKBOOK_RECIPES[rid]


def get_catalog(name: str) -> dict[str, Any]:
    key = str(name or "").strip().lower()
    cats = introspect_catalogs()
    if key not in cats:
        raise ValueError(f"Unknown catalog '{name}'. Valid catalogs: {', '.join(CATALOG_NAMES)}")
    return {"catalog": key, **cats[key]}


def _build_domain_payload(domain: str, detail: str) -> dict[str, Any]:
    cats = introspect_catalogs()
    inv = get_invariants()

    if domain == "cli":
        cmds = introspect_cli_subcommands()
        if detail == "index":
            return {"count": len(cmds), "commands": [c["command"] for c in cmds]}
        if detail == "contract":
            return {
                "count": len(cmds),
                "commands": [{"command": c["command"], "flags": c["flag_names"], "description": c["description"]} for c in cmds],
            }
        return {"count": len(cmds), "commands": cmds}

    if domain == "rest":
        routes = introspect_rest_routes()
        if detail == "index":
            return {"count": len(routes), "routes": [f"{r['method']} {r['path']}" for r in routes]}
        return {
            "count": len(routes),
            "security": {"max_json_or_form_mib": 16, "max_upload_mib": 64, "strict_path_jail": True},
            "routes": routes,
        }

    if domain == "schemas":
        if detail == "index":
            return {"count": len(SCHEMA_IDS), "schemas": list(SCHEMA_IDS)}
        return {"count": len(SCHEMA_IDS), "schemas": {sid: get_schema_spec(sid) for sid in SCHEMA_IDS}}

    if domain == "asset_craft":
        bp = cats["body_plans"]
        base = {
            "schemas": ["vscsg/2", "vsply/1"],
            "body_plans": bp["body_plans"],
            "surface_patterns": bp["surface_patterns"],
            "csg_ops": bp["csg_ops"],
            "ply_ops": bp["ply_ops"],
            "spec_kits_templates": bp["spec_kits_templates"],
            "materials_count": cats["materials"]["count"],
            "hd_subpixel_2x": cats["presenter_viewmodes"]["hd_subpixel_2x"],
            "diagnostics_count": cats["diagnostics"]["count"],
            "qa_modules": ["engine/aesthetic_qa.py", "engine/agent_loop.py", "engine/motion_qa.py", "engine/inverse_ref.py"],
        }
        if detail == "full":
            base["materials"] = cats["materials"]["items"]
            base["diagnostics"] = cats["diagnostics"]["codes"]
        return base

    if domain == "vfx":
        vp = cats["vfx_presets"]
        vr = cats["vfx_ramps"]
        if detail == "index":
            return {
                "schema": "vsvfx/1",
                "preset_count": vp["count"],
                "core_presets": [k for k, v in vp["presets"].items() if v["tier"] == "core"],
                "extended_presets": [k for k, v in vp["presets"].items() if v["tier"] == "extended"],
                "ramp_count": vr["count"],
                "ramps": vr["names"],
                "node_kinds": vp["node_kinds"],
            }
        return {"schema": "vsvfx/1", "presets": vp, "ramps": vr}

    if domain == "motion":
        mp = cats["motion_primitives"]
        if detail == "index":
            return {
                "script": "adapters/godot/SpriteStackMotion2D.gd",
                "class_count": mp["class_count"],
                "classes": [c["name"] for c in mp["classes"]],
            }
        return {"script": "adapters/godot/SpriteStackMotion2D.gd", **mp}

    if domain == "terrain_2d":
        t2 = cats["tactical_2d"]
        pv = cats["presenter_viewmodes"]
        if detail == "index":
            return {
                "schema": "vst2d/1",
                "draw_calls": t2["draw_calls"],
                "vram_bytes_129": t2["vram_bytes_129"],
                "vram_budget_bytes": t2["vram_budget_bytes"],
                "biomes": cats["biomes"]["names"],
                "subsystems": sorted(t2["key_subsystems"].keys()),
                "presenter_modes": [m["id"] for m in pv["presenter_modes"]],
            }
        out = {**t2, "biomes": cats["biomes"], "presenter_modes": pv["presenter_modes"]}
        if detail == "contract":
            out.pop("public_methods", None)
        return out

    if domain == "path_b_3d":
        return {
            "sdk_dir": "adapters/godot/voxel_path_b/ (frozen, 0 res://)",
            "contract": "adapters/godot/voxel_path_b/LLM_CONTRACT.md (143 lines)",
            "core_nodes": ["VoxelViewportRig", "VoxelWorldBatch3D", "HeightMapTerrain", "VoxelVfxDirector", "VoxelEnvironmentModule", "ChassisSpringODE", "VoxelFogOfWar"],
            "budgets": {"combat_dc_max": 18, "strategic_dc_max": 4, "shadow_sb_max": 13, "oprt8_tilt_cap_deg": 8.0},
            "gates": cats["gates"]["range"],
        }

    if domain == "rts_lockstep":
        return {
            "template_dir": "adapters/godot/rts_template/ (frozen)",
            "lockstep_hash": 3592460399058673855,
            "factions": ["vanguard", "synapse", "nomad"],
            "maps": ["skirmish_valley", "desert_canyon", "arctic_ridge", "archipelago_straits", "urban_ruins"],
            "forensics": get_schema_spec("vssyncforensics1"),
            "cli": "python3 cli.py sim-probe --factions vanguard,synapse --ticks 600 [--forensics-out trace.json] --json",
        }

    if domain == "web_studio":
        sw_cache, shell_count = _read_sw_cache_version()
        return {
            "js_files": 22,
            "sw_cache": sw_cache,
            "shell_urls": shell_count,
            "workspaces": ["Asset Studio", "CSG / PLY Forge", "World & Track B", "Universal Export & QA"],
            "ux_features": ["Unified Telemetry Bar", "Ctrl+K Command Palette", "data-theme (dark|high-contrast)", "Full AR/EN + RTL i18n", "Tactical Lab (Searchlights drag, VPL, Waves)", "Client-side Lockstep Forensics Diff"],
            "viewer3d_gl": cats["presenter_viewmodes"],
        }

    if domain == "mcp":
        return {
            "server_script": "scripts/voxelstack_mcp.py",
            "protocol_version": "2024-11-05",
            "transport": "pure stdlib stdio JSON-RPC 2.0 (OS fd=1 isolated, NDJSON + Content-Length)",
            "tools_count": 12,
            "tools": [
                "studio_introspect",
                "studio_route_doc",
                "craft_build_asset",
                "craft_audit_asset",
                "craft_audit_vfx",
                "craft_auto_repair",
                "craft_tournament",
                "craft_export_bundle",
                "world_pipeline",
                "scene_headless_capture",
                "sim_run_probe",
                "sim_diff_forensics",
            ],
            "static_resources_count": 13,
            "resource_templates": [
                "voxelstack://capabilities/{domain}",
                "voxelstack://schemas/{schema_id}",
                "voxelstack://skills/{skill_name}",
                "voxelstack://cookbook/{recipe_id}",
            ],
            "prompts": [
                "craft_hero_asset",
                "craft_pixelfx_effect",
                "compose_2d_tactical_battlefield",
                "build_rts_map_and_roster",
                "import_to_voxel_stack",
                "debug_lockstep_desync",
                "verify_and_ship_cleanroom",
            ],
            "installer_cmd": "npx voxelstack-skills mcp-config --client antigravity|claude|cursor|codex|generic",
        }

    if domain == "skills":
        sk = introspect_skills()
        return {
            "count": len(sk),
            "installer": "bin/voxelstack-skills.mjs",
            "max_skill_md_lines": 140,
            "skills": sk if detail != "index" else [s["name"] for s in sk],
        }

    raise ValueError(f"Unknown domain '{domain}'. Valid domains: {', '.join(CAPABILITY_DOMAINS)}")


def _filter_by_query(obj: Any, needle: str) -> Any:
    q = needle.lower()
    if isinstance(obj, dict):
        matched: dict[str, Any] = {}
        for k, v in obj.items():
            if q in str(k).lower():
                matched[k] = v
            else:
                sub = _filter_by_query(v, needle)
                if sub not in (None, {}, []):
                    matched[k] = sub
        return matched
    if isinstance(obj, list):
        out = []
        for item in obj:
            if isinstance(item, (str, int, float, bool)):
                if q in str(item).lower():
                    out.append(item)
            else:
                sub = _filter_by_query(item, needle)
                if sub not in (None, {}, []):
                    out.append(sub)
        return out
    if q in str(obj).lower():
        return obj
    return None


def query_capabilities(
    *,
    domain: str = "all",
    detail: str = "index",
    query: str | None = None,
) -> dict[str, Any]:
    """Query the live capability registry with strict context-window budgeting."""
    dom = str(domain or "all").strip().lower()
    det = str(detail or "index").strip().lower()
    if det not in ("index", "contract", "full"):
        raise ValueError(f"Invalid detail '{detail}'. Expected one of: index, contract, full")

    if dom == "all":
        if det == "index":
            cats = introspect_catalogs()
            inv = get_invariants()
            payload: dict[str, Any] = {
                "version": inv["version"],
                "detail": "index",
                "domains": list(CAPABILITY_DOMAINS),
                "catalogs": list(CATALOG_NAMES),
                "schemas": list(SCHEMA_IDS),
                "counts": {
                    "cli_subcommands": inv["protected_counts"]["cli_subcommands"],
                    "rest_v2_routes": inv["protected_counts"]["rest_v2_routes"],
                    "js_files": inv["protected_counts"]["js_files"],
                    "vfx_presets": cats["vfx_presets"]["count"],
                    "vfx_ramps": cats["vfx_ramps"]["count"],
                    "materials": cats["materials"]["count"],
                    "biomes": cats["biomes"]["count"],
                    "body_plans": len(cats["body_plans"]["body_plans"]),
                    "csg_ops": len(cats["body_plans"]["csg_ops"]),
                    "ply_ops": len(cats["body_plans"]["ply_ops"]),
                    "motion_classes": cats["motion_primitives"]["class_count"],
                    "diagnostics": cats["diagnostics"]["count"],
                    "gates": cats["gates"]["range"],
                    "skills": len(introspect_skills()),
                    "mcp_tools": 12,
                },
                "invariants": inv["protected_counts"],
                "hint": "Call studio_introspect(domain='<domain>', detail='contract') or read voxelstack://catalog/<name> for deep specs.",
            }
        else:
            payload = {
                "version": _read_version(),
                "detail": det,
                "domains": {d: _build_domain_payload(d, det) for d in CAPABILITY_DOMAINS},
            }
    else:
        if dom not in CAPABILITY_DOMAINS:
            raise ValueError(f"Unknown domain '{domain}'. Valid domains: all, {', '.join(CAPABILITY_DOMAINS)}")
        payload = {
            "version": _read_version(),
            "domain": dom,
            "detail": det,
            "data": _build_domain_payload(dom, det),
        }

    q_str = (query or "").strip()
    if q_str:
        # When searching across `all` at `index`, search `contract` so flag/preset/class names hit cleanly!
        search_src = payload if (dom != "all" or det != "index") else {
            d: _build_domain_payload(d, "contract") for d in CAPABILITY_DOMAINS
        }
        filtered = _filter_by_query(search_src, q_str)
        return {
            "version": _read_version(),
            "domain": dom,
            "detail": det,
            "query": q_str,
            "matches": filtered if filtered is not None else {},
        }
    return payload


def summarize_index_bytes() -> int:
    return len(json.dumps(query_capabilities(domain="all", detail="index"), separators=(",", ":")).encode("utf-8"))
