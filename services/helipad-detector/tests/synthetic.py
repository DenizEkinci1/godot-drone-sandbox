"""Synthetic helipad and non-helipad images with exact, known geometry.

They cover cases that are hard to get from a render on demand: a marker at the
frame edge, an elongated red shape, red on the far side of the hue wrap. The
proportions match the in-game helipad: white disc, red ring at 0.90, inner
white disc at 0.77, red H.
"""

from __future__ import annotations

from dataclasses import dataclass

import cv2
import numpy as np

#: Ring radii as fractions of the marker's outer radius.
RED_RING_FRACTION = 0.90
INNER_WHITE_FRACTION = 0.77

GRASS_BGR = (96, 113, 102)
WHITE_BGR = (229, 233, 240)
#: Vermilion, which lands in OpenCV's low hue band.
RED_BGR = (74, 74, 206)
#: A red pushed towards magenta, past the hue wrap in the high band.
WRAPPED_RED_BGR = (60, 20, 210)


@dataclass(frozen=True)
class Ground:
    """The box a correct detection should report, in pixels."""

    x: int
    y: int
    width: int
    height: int

    def as_tuple(self) -> tuple[int, int, int, int]:
        return (self.x, self.y, self.width, self.height)


def _draw_marker(
    image: np.ndarray,
    centre: tuple[int, int],
    radius: int,
    *,
    red_bgr: tuple[int, int, int] = RED_BGR,
    white_bgr: tuple[int, int, int] = WHITE_BGR,
    red_fraction: float = RED_RING_FRACTION,
    rotation_degrees: float = 0.0,
) -> None:
    """Draw one marker onto an existing canvas."""
    cv2.circle(image, centre, radius, white_bgr, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, centre, int(radius * red_fraction), red_bgr, -1, lineType=cv2.LINE_AA)
    cv2.circle(
        image, centre, int(radius * red_fraction * (INNER_WHITE_FRACTION / RED_RING_FRACTION)),
        white_bgr, -1, lineType=cv2.LINE_AA,
    )
    _draw_h(image, centre, int(radius * red_fraction / RED_RING_FRACTION), red_bgr, rotation_degrees)


def render_helipads(
    markers: list[tuple[tuple[int, int], int]],
    size: tuple[int, int] = (900, 900),
    background_bgr: tuple[int, int, int] = GRASS_BGR,
) -> tuple[np.ndarray, list[Ground]]:
    """Draw several whole markers on one canvas and return each one's true box.
    """
    height, width = size
    image = np.full((height, width, 3), background_bgr, dtype=np.uint8)
    grounds: list[Ground] = []
    for centre, radius in markers:
        _draw_marker(image, centre, radius)
        cx, cy = centre
        left = max(0, cx - radius)
        top = max(0, cy - radius)
        right = min(width, cx + radius)
        bottom = min(height, cy + radius)
        grounds.append(Ground(left, top, right - left, bottom - top))
    return image, grounds


def render_helipad(
    size: tuple[int, int] = (480, 480),
    centre: tuple[int, int] | None = None,
    radius: int = 120,
    rotation_degrees: float = 0.0,
    red_bgr: tuple[int, int, int] = RED_BGR,
    background_bgr: tuple[int, int, int] = GRASS_BGR,
    white_bgr: tuple[int, int, int] = WHITE_BGR,
    red_fraction: float = RED_RING_FRACTION,
    noise_sigma: float = 0.0,
    seed: int = 7,
) -> tuple[np.ndarray, Ground]:
    """Draw a helipad marker and return it with its exact bounding box."""
    height, width = size
    image = np.full((height, width, 3), background_bgr, dtype=np.uint8)
    cx, cy = centre if centre is not None else (width // 2, height // 2)

    _draw_marker(
        image, (cx, cy), radius,
        red_bgr=red_bgr, white_bgr=white_bgr,
        red_fraction=red_fraction, rotation_degrees=rotation_degrees,
    )

    if noise_sigma > 0.0:
        rng = np.random.default_rng(seed)
        noise = rng.normal(0.0, noise_sigma, image.shape)
        image = np.clip(image.astype(np.float64) + noise, 0, 255).astype(np.uint8)

    left = max(0, cx - radius)
    top = max(0, cy - radius)
    right = min(width, cx + radius)
    bottom = min(height, cy + radius)
    return image, Ground(left, top, right - left, bottom - top)


def _draw_h(
    image: np.ndarray,
    centre: tuple[int, int],
    radius: int,
    colour: tuple[int, int, int],
    rotation_degrees: float,
) -> None:
    """Three bars forming an H, rotated about the marker centre."""
    cx, cy = centre
    bar = max(2, int(radius * 0.12))
    leg = int(radius * 0.42)
    offset = int(radius * 0.26)
    rectangles = [
        (-offset - bar, -leg, -offset + bar, leg),
        (offset - bar, -leg, offset + bar, leg),
        (-offset, -bar, offset, bar),
    ]
    angle = np.deg2rad(rotation_degrees)
    cos_a, sin_a = np.cos(angle), np.sin(angle)
    for x0, y0, x1, y1 in rectangles:
        corners = np.array([[x0, y0], [x1, y0], [x1, y1], [x0, y1]], dtype=np.float64)
        rotated = np.stack(
            [
                corners[:, 0] * cos_a - corners[:, 1] * sin_a + cx,
                corners[:, 0] * sin_a + corners[:, 1] * cos_a + cy,
            ],
            axis=1,
        )
        cv2.fillConvexPoly(image, rotated.astype(np.int32), colour, lineType=cv2.LINE_AA)


def render_red_disc_without_white(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """A round red disc on grass: round, but nothing red-and-white about it."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cv2.circle(image, (width // 2, height // 2), 120, RED_BGR, -1, lineType=cv2.LINE_AA)
    return image


def render_red_square(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """A red square on white: as wide as it is tall, and ringed by white."""
    height, width = size
    image = np.full((height, width, 3), WHITE_BGR, dtype=np.uint8)
    cv2.rectangle(image, (140, 140), (340, 340), RED_BGR, -1)
    return image


def render_red_hexagon(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """A red hexagon on white: rounder than a square, still not a circle."""
    height, width = size
    image = np.full((height, width, 3), WHITE_BGR, dtype=np.uint8)
    cx, cy = width // 2, height // 2
    points = np.array(
        [[cx + 110 * np.cos(a), cy + 110 * np.sin(a)] for a in np.linspace(0, 2 * np.pi, 7)[:-1]],
        dtype=np.int32,
    )
    cv2.fillConvexPoly(image, points, RED_BGR, lineType=cv2.LINE_AA)
    return image


def render_red_confetti(size: tuple[int, int] = (480, 480), seed: int = 5) -> np.ndarray:
    """Small round red dots on white: round and ringed by white, but tiny."""
    height, width = size
    image = np.full((height, width, 3), WHITE_BGR, dtype=np.uint8)
    rng = np.random.default_rng(seed)
    for _ in range(40):
        cx = int(rng.integers(20, width - 20))
        cy = int(rng.integers(20, height - 20))
        cv2.circle(image, (cx, cy), int(rng.integers(3, 7)), RED_BGR, -1, lineType=cv2.LINE_AA)
    return image


def render_helipad_ringed_with_colour(
    size: tuple[int, int] = (480, 480), radius: int = 120,
    surround_bgr: tuple[int, int, int] = (60, 230, 60),
) -> np.ndarray:
    """A red disc ringed by a bright but strongly coloured band, not white."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cx, cy = width // 2, height // 2
    cv2.circle(image, (cx, cy), radius, surround_bgr, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    return image


def render_helipad_with_partial_rim(
    size: tuple[int, int] = (480, 480),
    radius: int = 120,
    coverage: float = 0.5,
) -> tuple[np.ndarray, Ground]:
    """A marker whose white rim survives over only part of its circumference.
    """
    image, ground = render_helipad(size=size, radius=radius)
    height, width = size
    cx, cy = width // 2, height // 2
    hidden = 1.0 - max(0.0, min(1.0, coverage))
    if hidden > 0.0:
        end_angle = 360.0 * hidden
        cv2.ellipse(
            image, (cx, cy), (radius + 2, radius + 2), 0.0, 0.0, end_angle,
            GRASS_BGR, -1, lineType=cv2.LINE_AA,
        )
        cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
        cv2.circle(
            image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA
        )
    return image, ground


def shift_hue(image: np.ndarray, degrees: int) -> np.ndarray:
    """Rotate hue, which is what a warm or cool illuminant does."""
    hsv = cv2.cvtColor(image, cv2.COLOR_BGR2HSV).astype(np.int16)
    hsv[:, :, 0] = np.clip(hsv[:, :, 0] + degrees, 0, 179)
    return cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR)


def scale_channel(image: np.ndarray, channel: int, factor: float) -> np.ndarray:
    """Scale one HSV channel: 1 for saturation, 2 for value."""
    hsv = cv2.cvtColor(image, cv2.COLOR_BGR2HSV).astype(np.float32)
    hsv[:, :, channel] = np.clip(hsv[:, :, channel] * factor, 0, 255)
    return cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR)


def render_helipad_on_white_stripe(
    size: tuple[int, int] = (480, 480), radius: int = 90
) -> tuple[np.ndarray, Ground]:
    """A marker sitting on a long white stripe, as on a painted taxiway line.
    """
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cv2.rectangle(image, (0, height // 2 - radius), (width, height // 2 + radius), WHITE_BGR, -1)
    cx, cy = width // 2, height // 2
    cv2.circle(image, (cx, cy), radius, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA)
    _draw_h(image, (cx, cy), radius, RED_BGR, 0.0)
    return image, Ground(cx - radius, cy - radius, 2 * radius, 2 * radius)


def render_helipad_on_a_white_pad(
    pad_width: int, size: tuple[int, int] = (520, 520), radius: int = 120
) -> tuple[np.ndarray, Ground]:
    """A marker centred on a square white pad of a caller-chosen width."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cx, cy = width // 2, height // 2
    half = pad_width // 2
    cv2.rectangle(image, (cx - half, cy - half), (cx + half, cy + half), WHITE_BGR, -1)
    cv2.circle(image, (cx, cy), radius, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA)
    return image, Ground(cx - radius, cy - radius, 2 * radius, 2 * radius)


def render_hard_edged_annulus_on_white(
    size: tuple[int, int] = (480, 480), radius: int = 110
) -> tuple[np.ndarray, Ground]:
    """A red ring with a dark hole on a white field, drawn without
    anti-aliasing.
    """
    height, width = size
    image = np.full((height, width, 3), WHITE_BGR, dtype=np.uint8)
    cx, cy = width // 2, height // 2
    cv2.circle(image, (cx, cy), radius, RED_BGR, -1)
    cv2.circle(image, (cx, cy), int(radius * 0.54), (40, 40, 40), -1)
    return image, Ground(cx - radius, cy - radius, 2 * radius, 2 * radius)


def render_helipad_on_vertical_white_stripe(
    size: tuple[int, int] = (480, 480), radius: int = 90
) -> tuple[np.ndarray, Ground]:
    """The horizontal stripe turned on its side."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cv2.rectangle(image, (width // 2 - radius, 0), (width // 2 + radius, height), WHITE_BGR, -1)
    cx, cy = width // 2, height // 2
    cv2.circle(image, (cx, cy), radius, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA)
    _draw_h(image, (cx, cy), radius, RED_BGR, 0.0)
    return image, Ground(cx - radius, cy - radius, 2 * radius, 2 * radius)


def render_helipad_on_a_short_white_pad(
    size: tuple[int, int] = (480, 480), radius: int = 90
) -> tuple[np.ndarray, Ground]:
    """A marker on a white pad only a little wider than the marker itself."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    half_w, half_h = int(radius * 1.19), radius
    cx, cy = width // 2, height // 2
    cv2.rectangle(image, (cx - half_w, cy - half_h), (cx + half_w, cy + half_h), WHITE_BGR, -1)
    cv2.circle(image, (cx, cy), radius, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA)
    _draw_h(image, (cx, cy), radius, RED_BGR, 0.0)
    return image, Ground(cx - radius, cy - radius, 2 * radius, 2 * radius)


def render_helipad_with_a_fragmented_ring(
    size: tuple[int, int] = (480, 480), radius: int = 110
) -> tuple[np.ndarray, Ground]:
    """A marker whose red ring is cut into arcs by thin white spokes."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cx, cy = width // 2, height // 2
    cv2.circle(image, (cx, cy), radius, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA)
    _draw_h(image, (cx, cy), radius, RED_BGR, 0.0)
    for index in range(6):
        angle = 2 * np.pi * index / 6
        inner = (int(cx + np.cos(angle) * radius * 0.5), int(cy + np.sin(angle) * radius * 0.5))
        outer = (int(cx + np.cos(angle) * radius), int(cy + np.sin(angle) * radius))
        cv2.line(image, inner, outer, WHITE_BGR, 2, lineType=cv2.LINE_8)
    return image, Ground(cx - radius, cy - radius, 2 * radius, 2 * radius)


def render_clipped_helipad(size: tuple[int, int] = (480, 480), radius: int = 120) -> np.ndarray:
    """A marker running off the left edge, so its contour is not a full circle.
    """
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cx, cy = radius // 2, height // 2
    cv2.circle(image, (cx, cy), radius, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * RED_RING_FRACTION), RED_BGR, -1, lineType=cv2.LINE_AA)
    cv2.circle(image, (cx, cy), int(radius * INNER_WHITE_FRACTION), WHITE_BGR, -1, lineType=cv2.LINE_AA)
    return image


def render_red_bar(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """A long red rectangle: red and ringed by white, but not round."""
    height, width = size
    image = np.full((height, width, 3), WHITE_BGR, dtype=np.uint8)
    cv2.rectangle(image, (60, 200), (420, 280), RED_BGR, -1)
    return image


def render_red_ellipse(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """A red ellipse: rounder than a bar, still not a circle."""
    height, width = size
    image = np.full((height, width, 3), WHITE_BGR, dtype=np.uint8)
    cv2.ellipse(image, (width // 2, height // 2), (180, 70), 0, 0, 360, RED_BGR, -1)
    return image


def render_white_disc(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """A circle with no red at all."""
    height, width = size
    image = np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)
    cv2.circle(image, (width // 2, height // 2), 120, WHITE_BGR, -1, lineType=cv2.LINE_AA)
    return image


def render_empty(size: tuple[int, int] = (480, 480)) -> np.ndarray:
    """Flat background."""
    height, width = size
    return np.full((height, width, 3), GRASS_BGR, dtype=np.uint8)


def render_noise(size: tuple[int, int] = (480, 480), seed: int = 11) -> np.ndarray:
    """Uniform random pixels."""
    height, width = size
    rng = np.random.default_rng(seed)
    return rng.integers(0, 256, (height, width, 3), dtype=np.uint8)


def encode_png(image: np.ndarray) -> bytes:
    ok, buffer = cv2.imencode(".png", image)
    if not ok:
        raise RuntimeError("failed to encode the synthetic image as PNG")
    return buffer.tobytes()


def encode_jpeg(image: np.ndarray, quality: int = 92) -> bytes:
    ok, buffer = cv2.imencode(".jpg", image, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
    if not ok:
        raise RuntimeError("failed to encode the synthetic image as JPEG")
    return buffer.tobytes()


def intersection_over_union(a: tuple[int, int, int, int], b: tuple[int, int, int, int]) -> float:
    """Standard IoU over two x, y, width, height boxes."""
    ax0, ay0, aw, ah = a
    bx0, by0, bw, bh = b
    ax1, ay1 = ax0 + aw, ay0 + ah
    bx1, by1 = bx0 + bw, by0 + bh
    inter_w = max(0, min(ax1, bx1) - max(ax0, bx0))
    inter_h = max(0, min(ay1, by1) - max(ay0, by0))
    intersection = inter_w * inter_h
    union = aw * ah + bw * bh - intersection
    if union <= 0:
        return 0.0
    return intersection / union
