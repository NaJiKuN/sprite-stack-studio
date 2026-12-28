"""FastAPI v2 API routers for VoxelStack Studio v1.5.3."""

from .csg_ref import router as csg_ref_router
from .maps_roster import router as maps_roster_router
from .spritesheet import router as spritesheet_router

__all__ = [
    "csg_ref_router",
    "maps_roster_router",
    "spritesheet_router",
]
