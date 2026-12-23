"""VoxelStack Studio Core Engine package."""

from pathlib import Path

_VERSION_FILE = Path(__file__).resolve().parent.parent / "VERSION"
try:
    APP_VERSION: str = _VERSION_FILE.read_text(encoding="utf-8").strip() or "0.01"
except OSError:
    APP_VERSION = "0.01"

from .carver import build_voxel_volume, compute_thin_protection_mask
from .csg_voxel import (
    CSG_SCHEMA,
    CompiledCsgPart,
    compile_csg_part,
    compile_csg_spec,
    compiled_csg_to_vsvox_bytes,
    csg_validate,
    label_connected_components_3d,
    mutate_op_center_halfsize,
)
from .inverse_ref import (
    apply_per_part_stereo_carve,
    build_critic_sheet_and_audit,
    compute_cast_shadow_mask_dda,
    compute_projected_box,
    delight_and_project_albedo,
    detect_pixel_art_scale,
    estimate_symmetry_x,
    fit_csg_spec_to_reference,
    normalize_reference_image,
    register_pose_huber_chamfer,
    render_parts_orthographic_dda,
    strip_painted_outline,
)
from .cavity import (
    apply_cavity_carving,
    decode_canonical_mask,
    encode_cavity_mask_png_b64,
    suggest_cavity_masks,
)
from .mesh_voxelizer import (
    load_glb_meshes,
    load_mesh_parts,
    load_obj_meshes,
    parse_axis_convention,
    project_views_onto_part_voxels,
    voxelize_mesh_to_grid,
    write_glb_meshes,
)
from .pipeline import run_pipeline, run_sculta_bundle_pipeline
from .preflight import clean_background, extract_four_views, inspect_sheet
from .presets import PRESETS, QUICK_SPLIT_TEMPLATES, get_default_preset, get_quick_split_parts
from .slice_patch import (
    apply_slice_patches_multipart,
    apply_slice_patches_single,
    compute_preflight_sig,
    diffuse_nearest_occupied_rgb,
    evaluate_preflight_sig,
    migrate_slice_patches_to_ref_z,
    normalize_slice_patches,
    rescale_slice_patches,
    resolve_target_z_indices,
    shift_slice_patches,
)
from .types import (
    BakedPart,
    MeshPartSpec,
    PartRegion,
    ShapeSpec,
    ViewBundle,
    VoxelVolume,
    part_region_from_dict,
    part_region_to_dict,
    shape_spec_from_dict,
    shape_spec_to_dict,
)

__all__ = [
    "APP_VERSION",
    "ViewBundle",
    "VoxelVolume",
    "ShapeSpec",
    "PartRegion",
    "BakedPart",
    "MeshPartSpec",
    "shape_spec_from_dict",
    "shape_spec_to_dict",
    "part_region_from_dict",
    "part_region_to_dict",
    "PRESETS",
    "QUICK_SPLIT_TEMPLATES",
    "get_default_preset",
    "get_quick_split_parts",
    "inspect_sheet",
    "clean_background",
    "extract_four_views",
    "suggest_cavity_masks",
    "decode_canonical_mask",
    "encode_cavity_mask_png_b64",
    "apply_cavity_carving",
    "compute_thin_protection_mask",
    "build_voxel_volume",
    "load_glb_meshes",
    "load_obj_meshes",
    "load_mesh_parts",
    "write_glb_meshes",
    "parse_axis_convention",
    "voxelize_mesh_to_grid",
    "project_views_onto_part_voxels",
    "run_pipeline",
    "run_sculta_bundle_pipeline",
    "normalize_slice_patches",
    "compute_preflight_sig",
    "evaluate_preflight_sig",
    "resolve_target_z_indices",
    "migrate_slice_patches_to_ref_z",
    "shift_slice_patches",
    "rescale_slice_patches",
    "apply_slice_patches_single",
    "apply_slice_patches_multipart",
    "diffuse_nearest_occupied_rgb",
]

