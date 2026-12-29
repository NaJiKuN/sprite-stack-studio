"""Shared image dimension and decompression-bomb safety guards."""

from __future__ import annotations

import warnings
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import IO

from PIL import Image

MAX_IMAGE_DIM = 8192
MAX_IMAGE_PIXELS = 33_554_432  # 32 Mi px (~128 MiB RGBA)


def validate_image_dimensions(width: int, height: int) -> tuple[int, int]:
    """Validate image dimensions against studio safety limits before pixel decoding."""
    if (
        isinstance(width, bool)
        or isinstance(height, bool)
        or not isinstance(width, int)
        or not isinstance(height, int)
    ):
        raise ValueError(
            f"Invalid image dimensions ({width!r}x{height!r}): expected positive integers"
        )
    if width <= 0 or height <= 0:
        raise ValueError(
            f"Invalid image dimensions ({width}x{height}): must be positive"
        )
    if width > MAX_IMAGE_DIM or height > MAX_IMAGE_DIM:
        raise ValueError(
            f"Image dimensions {width}x{height} exceed maximum allowed dimension ({MAX_IMAGE_DIM}px)"
        )
    if width * height > MAX_IMAGE_PIXELS:
        raise ValueError(
            f"Image pixel count {width * height} ({width}x{height}) exceeds maximum allowed ({MAX_IMAGE_PIXELS}px)"
        )
    return width, height


@contextmanager
def open_image_safe(src: str | Path | IO[bytes]) -> Iterator[Image.Image]:
    """Open an image while blocking decompression bombs before decoding pixel buffers.

    Suppresses Pillow's ``DecompressionBombWarning`` and converts
    ``Image.DecompressionBombError`` into ``ValueError``. Immediately validates
    ``im.size`` against ``MAX_IMAGE_DIM`` and ``MAX_IMAGE_PIXELS`` and closes the
    image before returning or raising.
    """
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", Image.DecompressionBombWarning)
            im = Image.open(src)
    except Image.DecompressionBombError as exc:
        raise ValueError(f"Image exceeds safe decompression limit: {exc}") from exc

    try:
        validate_image_dimensions(*im.size)
        yield im
    finally:
        im.close()
