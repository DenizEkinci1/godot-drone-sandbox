"""Classical detection of a red-and-white circular helipad marker.

Plain image processing, no machine learning:

1. Threshold red in HSV, using two hue bands because red wraps around.
2. Close the mask so the H glyph and soft edges don't break the ring apart.
3. Score each outer contour on the two things a marker has and most red
   objects don't: an elliptical outline and a white ring around it. The
   outline is compared with the contour's fitted ellipse, so a marker seen
   at an angle still scores well. An elongation limit refuses long shapes.
4. Report the box of the connected red-and-white region, or the red core's
   own box when that region reaches too far.

Confidence is the shape score times the ring factor, so a good score on one
can't make up for a failing score on the other.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import cv2
import numpy as np


class ImageDecodeError(ValueError):
    """Raised when the bytes aren't an image.

    Kept separate from "no marker found" so callers can tell the two apart.
    """


@dataclass(frozen=True)
class DetectorSettings:
    """All detector tuning in one place."""

    # Hue ranges of the two red bands (OpenCV hue runs 0-179).
    lower_red_hue: tuple[int, int] = (0, 10)
    upper_red_hue: tuple[int, int] = (170, 179)
    # Below these a pixel is too pale or too dark to count as red.
    red_saturation_floor: int = 90
    red_value_floor: int = 60

    # White means at most this saturated and at least this bright.
    white_saturation_ceiling: int = 70
    white_value_floor: int = 140

    # Smaller contours are ignored. This matters for accuracy too: below a few
    # pixels any red dot looks like a circle, so raise this if small red
    # objects start being reported.
    min_contour_area: int = 200
    # The outline may deviate from its fitted ellipse by at most
    # base + raster_slack / semi_minor_axis, measured as the spread of the
    # points' radii in the ellipse's frame. The 1/r term allows for pixel
    # staircase noise, which grows as the marker gets smaller. Hexagons and
    # squares stay well above the limit at any size.
    ellipse_deviation_base: float = 0.008
    # The base covers JPEG noise. With 0.40 every synthetic marker from 12 to
    # 29 px radius is found, and the hexagon, square and bar fixtures are not.
    ellipse_deviation_raster_slack: float = 0.40
    # Below this fraction of the limit the shape scores full marks. Much lower
    # and the smallest real markers fall under the confidence threshold.
    ideal_deviation_fraction: float = 0.55
    # Longest over shortest axis of the fitted ellipse. A circle seen at angle
    # t reads 1/cos(t), so 2.0 accepts views up to about 60 degrees off
    # vertical. An oblique circle and a real ellipse look the same, so a higher
    # limit would also let elongated red objects through.
    max_elongation: float = 2.0
    # Share of the ring that must be white for a full ring score.
    white_ring_target: float = 0.50
    # How far past the red core the rim may reach, as a multiple of its radius.
    # Limits both the ring sampling and how far the reported box may grow. At
    # 1.25 a marker inside a white landing square keeps its own box.
    ring_search_multiple: float = 1.25
    # With no white at all, a marker keeps at most this share of its shape
    # score, which can't reach the threshold.
    ring_floor_weight: float = 0.30

    # Below this confidence the answer is "nothing here".
    confidence_threshold: float = 0.5
    # Larger uploads are refused before decoding.
    max_upload_bytes: int = 8 * 1024 * 1024
    # A small file can declare a huge image, so pixels are capped too.
    max_decoded_pixels: int = 40_000_000

    def __post_init__(self) -> None:
        """Refuse settings that can't produce a meaningful verdict."""
        problems: list[str] = []
        for name in ("ring_floor_weight", "confidence_threshold"):
            value = getattr(self, name)
            if not 0.0 <= value <= 1.0:
                problems.append(f"{name} must be between 0 and 1, got {value}")
        # Must be above 1.0 or the ring is never sampled. How far above depends
        # on the marker size; the default 1.25 is clear of every size measured.
        if self.ring_search_multiple <= 1.0:
            problems.append(
                f"ring_search_multiple must exceed 1.0, got {self.ring_search_multiple}"
            )
        # Below 1.0 nothing passes, not even a perfect circle.
        if self.max_elongation < 1.0:
            problems.append(
                f"max_elongation must be at least 1.0, got {self.max_elongation}"
            )
        if not 0.0 < self.white_ring_target <= 1.0:
            problems.append(
                f"white_ring_target must be above 0 and at most 1, got {self.white_ring_target}"
            )
        for name in ("ideal_deviation_fraction",):
            value = getattr(self, name)
            if not 0.0 <= value <= 1.0:
                problems.append(f"{name} must be between 0 and 1, got {value}")
        # At 1.0 every shape would score either 0 or 1.
        if not 0.0 < self.ideal_deviation_fraction < 1.0:
            problems.append(
                "ideal_deviation_fraction must be between 0 and 1 exclusive, got "
                f"{self.ideal_deviation_fraction}"
            )
        if self.ellipse_deviation_base < 0.0:
            problems.append(
                f"ellipse_deviation_base must not be negative, got {self.ellipse_deviation_base}"
            )
        if self.ellipse_deviation_raster_slack < 0.0:
            problems.append(
                "ellipse_deviation_raster_slack must not be negative, got "
                f"{self.ellipse_deviation_raster_slack}"
            )
        for name in (
            "red_saturation_floor", "red_value_floor",
            "white_saturation_ceiling", "white_value_floor",
        ):
            value = getattr(self, name)
            if not 0 <= value <= 255:
                problems.append(f"{name} must be between 0 and 255, got {value}")
        for name in ("max_upload_bytes", "max_decoded_pixels"):
            if getattr(self, name) <= 0:
                problems.append(f"{name} must be positive, got {getattr(self, name)}")
        # At least 1, so the scoring code can rely on area >= 1.
        if self.min_contour_area < 1:
            problems.append(f"min_contour_area must be at least 1, got {self.min_contour_area}")
        for name, bounds in (
            ("lower_red_hue", 179), ("upper_red_hue", 179),
        ):
            low, high = getattr(self, name)
            if not 0 <= low <= high <= bounds:
                problems.append(f"{name} must be an ordered pair within 0..{bounds}, got {(low, high)}")
        if problems:
            raise ValueError("invalid detector settings: " + "; ".join(problems))


@dataclass(frozen=True)
class BoundingBox:
    x: int
    y: int
    width: int
    height: int

    def as_dict(self) -> dict[str, int]:
        return {"x": self.x, "y": self.y, "width": self.width, "height": self.height}


@dataclass(frozen=True)
class Detection:
    """One answer plus the component scores behind it.

    The scores show which property was weak. The HTTP response leaves them out.
    """

    found: bool
    box: BoundingBox | None
    confidence: float
    # box_is_red_core and elongation_ok are bools; the rest are floats.
    scores: dict[str, float | bool] = field(default_factory=dict)

    def as_dict(self) -> dict[str, object]:
        return {
            "found": self.found,
            "box": self.box.as_dict() if self.box is not None else None,
            "confidence": round(self.confidence, 4),
            # None when there is no box.
            "box_is_red_core": (
                bool(self.scores.get("box_is_red_core", False))
                if self.box is not None
                else None
            ),
        }


def decode_image(image_bytes: bytes, settings: DetectorSettings) -> np.ndarray:
    """Decode uploaded bytes into a BGR image, or raise ImageDecodeError."""
    if not image_bytes:
        raise ImageDecodeError("the upload was empty")
    if len(image_bytes) > settings.max_upload_bytes:
        raise ImageDecodeError(
            "the upload is %d bytes, above the %d byte limit"
            % (len(image_bytes), settings.max_upload_bytes)
        )
    if not _looks_like_supported_image(image_bytes):
        raise ImageDecodeError(
            "the upload is not a PNG or JPEG; the service accepts those two formats"
        )
    declared = declared_dimensions(image_bytes)
    if declared is not None:
        width, height = declared
        # Refuse before decoding: a tiny file can declare gigabytes of pixels.
        if width * height > settings.max_decoded_pixels:
            raise ImageDecodeError(
                "the image declares %d by %d pixels, above the %d pixel limit"
                % (width, height, settings.max_decoded_pixels)
            )
    buffer = np.frombuffer(image_bytes, dtype=np.uint8)
    try:
        image = cv2.imdecode(buffer, cv2.IMREAD_COLOR)
    # OpenCV raises, rather than returning None, above its own size limit.
    except cv2.error as failure:
        raise ImageDecodeError(
            "the bytes could not be decoded as a PNG or JPEG image: %s"
            % str(failure).strip().splitlines()[-1]
        ) from failure
    if image is None or image.size == 0:
        raise ImageDecodeError("the bytes could not be decoded as a PNG or JPEG image")
    pixels = image.shape[0] * image.shape[1]
    if pixels > settings.max_decoded_pixels:
        raise ImageDecodeError(
            "the image decodes to %d pixels, above the %d pixel limit"
            % (pixels, settings.max_decoded_pixels)
        )
    return image


def _looks_like_supported_image(image_bytes: bytes) -> bool:
    """True for PNG and JPEG magic bytes.

    Checked before decoding, because OpenCV would decode (and allocate) other
    formats too.
    """
    return image_bytes[:8] == b"\x89PNG\r\n\x1a\x0a" or image_bytes[:2] == b"\xff\xd8"


def declared_dimensions(image_bytes: bytes) -> tuple[int, int] | None:
    """Width and height from a PNG or JPEG header, or None."""
    if len(image_bytes) >= 24 and image_bytes[:8] == b"\x89PNG\r\n\x1a\x0a":
        if image_bytes[12:16] != b"IHDR":
            return None
        width = int.from_bytes(image_bytes[16:20], "big")
        height = int.from_bytes(image_bytes[20:24], "big")
        return (width, height) if width and height else None
    if len(image_bytes) >= 4 and image_bytes[:2] == b"\xff\xd8":
        index = 2
        end = len(image_bytes)
        while index + 9 < end:
            if image_bytes[index] != 0xFF:
                index += 1
                continue
            marker = image_bytes[index + 1]
            # A fill byte: skip just this one.
            if marker == 0xFF:
                index += 1
                continue
            # Markers with no length field, and 0x00 (stuffed data). Reading a
            # length here would lose the SOF and skip the size check.
            if marker in (0x00, 0x01, 0xD8, 0xD9) or 0xD0 <= marker <= 0xD7:
                index += 2
                continue
            segment_length = int.from_bytes(image_bytes[index + 2:index + 4], "big")
            # Start-of-frame markers hold the size; C4, C8 and CC don't.
            if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
                height = int.from_bytes(image_bytes[index + 5:index + 7], "big")
                width = int.from_bytes(image_bytes[index + 7:index + 9], "big")
                return (width, height) if width and height else None
            # Like libjpeg, treat a length below 2 as 2 and keep going.
            index += 2 + max(segment_length, 2)
    return None


def red_mask(hsv: np.ndarray, settings: DetectorSettings) -> np.ndarray:
    """Red pixels from both hue bands, closed into solid regions."""
    low = cv2.inRange(
        hsv,
        np.array([settings.lower_red_hue[0], settings.red_saturation_floor, settings.red_value_floor]),
        np.array([settings.lower_red_hue[1], 255, 255]),
    )
    high = cv2.inRange(
        hsv,
        np.array([settings.upper_red_hue[0], settings.red_saturation_floor, settings.red_value_floor]),
        np.array([settings.upper_red_hue[1], 255, 255]),
    )
    kernel = np.ones((5, 5), np.uint8)
    return cv2.morphologyEx(low | high, cv2.MORPH_CLOSE, kernel)


def white_mask(hsv: np.ndarray, settings: DetectorSettings) -> np.ndarray:
    """Bright, unsaturated pixels: the marker's rings and its H glyph."""
    return cv2.inRange(
        hsv,
        np.array([0, 0, settings.white_value_floor]),
        np.array([179, settings.white_saturation_ceiling, 255]),
    )


@dataclass(frozen=True)
class DetectionGroup:
    """All markers found in one image, plus the single best candidate.

    `best` is the strongest candidate even below the threshold, so a near miss
    can show why it failed. `found` lists every candidate above the threshold,
    strongest first.
    """

    best: Detection
    found: list[Detection]


def detect_helipad(image_bytes: bytes, settings: DetectorSettings | None = None) -> Detection:
    """Find the best red-and-white circular marker in the image.

    Raises ImageDecodeError if the bytes aren't an image. Returns a Detection
    with found=False if there is no marker.
    """
    return detect_helipad_group(image_bytes, settings).best


def detect_helipad_group(
    image_bytes: bytes, settings: DetectorSettings | None = None
) -> DetectionGroup:
    """Score every candidate in the image once. detect_helipad wraps this."""
    settings = settings or DetectorSettings()
    image = decode_image(image_bytes, settings)
    hsv = cv2.cvtColor(image, cv2.COLOR_BGR2HSV)
    reds = red_mask(hsv, settings)
    whites = white_mask(hsv, settings)

    nothing = Detection(found=False, box=None, confidence=0.0, scores={})
    contours, _ = cv2.findContours(reds, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    if not len(contours):
        return DetectionGroup(best=nothing, found=[])
    # Label the whole frame once, not once per contour.
    regions = _label_marker_regions(reds, whites)
    candidates: list[Detection] = []
    for contour in contours:
        candidate = _score_contour(contour, regions, whites, settings)
        if candidate is None:
            continue
        candidates.append(candidate)

    if not candidates:
        return DetectionGroup(best=nothing, found=[])
    # max() keeps the first of equal candidates.
    strongest = max(candidates, key=lambda item: item.confidence)
    found = sorted(
        (item for item in candidates if item.found),
        key=lambda item: item.confidence,
        reverse=True,
    )
    if strongest.found:
        return DetectionGroup(best=strongest, found=found)
    # A near miss keeps its scores but reports no box.
    return DetectionGroup(
        best=Detection(
            found=False, box=None, confidence=strongest.confidence, scores=strongest.scores
        ),
        found=found,
    )


def _label_marker_regions(reds: np.ndarray, whites: np.ndarray):
    """Connected components of the combined red-and-white mask."""
    marker_mask = cv2.bitwise_or(reds, whites)
    _count, labels, stats, _centroids = cv2.connectedComponentsWithStats(marker_mask, 8)
    return labels, stats


def _score_contour(
    contour: np.ndarray,
    regions,
    whites: np.ndarray,
    settings: DetectorSettings,
) -> Detection | None:
    area = cv2.contourArea(contour)
    if area < settings.min_contour_area:
        return None
    # min_contour_area >= 1, so the radii below are always positive.
    x, y, width, height = cv2.boundingRect(contour)
    aspect = width / height

    ellipse = _fit_ellipse(contour)
    # Too few points to fit an ellipse.
    if ellipse is None:
        return None
    (ellipse_centre, ellipse_axes, _rotation) = ellipse
    # fitEllipse returns the two axes in no particular order.
    minor_axis = float(min(ellipse_axes))
    major_axis = float(max(ellipse_axes))
    if minor_axis <= 0.0:
        return None
    deviation = _ellipse_deviation(contour, ellipse)
    elongation = float(major_axis / minor_axis)

    centre = (x + width / 2.0, y + height / 2.0)
    core_radius = float(np.sqrt(area / np.pi))
    ring_ratio = _white_ring_ratio(whites, ellipse, centre, core_radius, settings)
    marker_box, box_is_red_core = _marker_region_box(
        regions, (x, y, width, height), core_radius, settings
    )

    # The limit grows as the marker shrinks, in step with its pixel noise.
    deviation_ceiling = (
        settings.ellipse_deviation_base
        + settings.ellipse_deviation_raster_slack / (minor_axis / 2.0)
    )
    # Lower deviation is better, hence the negated ramp.
    shape_score = _ramp(
        -deviation,
        -deviation_ceiling,
        -deviation_ceiling * settings.ideal_deviation_fraction,
    )
    ring_score = min(1.0, ring_ratio / settings.white_ring_target)

    # Shape and ring multiply, so either can refuse alone. Both are in 0..1.
    ring_factor = settings.ring_floor_weight + (1.0 - settings.ring_floor_weight) * ring_score
    # A hard limit, not a score: anything under it is a fair oblique view.
    elongation_ok = elongation <= settings.max_elongation
    confidence = float(shape_score * ring_factor) if elongation_ok else 0.0

    return Detection(
        found=confidence >= settings.confidence_threshold,
        box=marker_box,
        confidence=confidence,
        scores={
            "ellipse_deviation": round(deviation, 5),
            "deviation_ceiling": round(deviation_ceiling, 5),
            "elongation": round(elongation, 4),
            "elongation_ok": elongation_ok,
            "aspect": round(aspect, 4),
            "white_ring_ratio": round(ring_ratio, 4),
            "shape_score": round(shape_score, 4),
            "ring_score": round(ring_score, 4),
            "ring_factor": round(ring_factor, 4),
            # True when the box fell back to the red core.
            "box_is_red_core": box_is_red_core,
        },
    )


def _ramp(value: float, floor: float, ideal: float) -> float:
    """0 at or below floor, 1 at or above ideal, linear in between."""
    return float(min(1.0, max(0.0, (value - floor) / (ideal - floor))))


def _fit_ellipse(contour: np.ndarray):
    """The ellipse OpenCV fits to the contour, or None if it can't fit one."""
    if len(contour) < 5:
        return None
    try:
        return cv2.fitEllipse(contour)
    except cv2.error:
        return None


def _ellipse_deviation(contour: np.ndarray, ellipse) -> float:
    """How far the contour strays from its fitted ellipse.

    Points are mapped into the ellipse's own frame, where the outline has
    radius 1.0, and the spread of their radii is returned: 0 for a perfect
    ellipse. Working in that frame makes the result independent of the
    viewing angle.
    """
    (centre, axes, rotation) = ellipse
    semi_minor = float(min(axes)) / 2.0
    semi_major = float(max(axes)) / 2.0
    if semi_minor <= 0.0:
        return float("inf")
    # fitEllipse's angle belongs to the first axis it returned, which may be
    # the minor one.
    theta = np.radians(rotation if axes[0] <= axes[1] else rotation + 90.0)
    cos_t = np.cos(theta)
    sin_t = np.sin(theta)
    points = contour.reshape(-1, 2).astype(np.float64)
    dx = points[:, 0] - centre[0]
    dy = points[:, 1] - centre[1]
    # Rotate into the ellipse frame and scale by each half-axis.
    across = (dx * cos_t + dy * sin_t) / semi_minor
    along = (-dx * sin_t + dy * cos_t) / semi_major
    radii = np.sqrt(across * across + along * along)
    return float(np.std(radii))


def _white_ring_ratio(
    whites: np.ndarray,
    ellipse,
    centre: tuple[float, float],
    core_radius: float,
    settings: DetectorSettings,
) -> float:
    """How white the band just outside the red core is.

    The samples follow the fitted ellipse rather than a circle, so the band is
    found from any viewing angle.
    """
    height, width = whites.shape[:2]
    (_ellipse_centre, axes, rotation) = ellipse
    if core_radius <= 1.0:
        return 0.0
    # The centre comes from the bounding rect and the radius from the area,
    # which is what the ring was tuned on; only the ellipse's shape is used.
    # Seen from straight down this is a circle of core_radius.
    aspect = float(max(axes)) / max(float(min(axes)), 1e-6)
    root_aspect = np.sqrt(aspect)
    semi_major_unit = core_radius * root_aspect
    semi_minor_unit = core_radius / root_aspect
    limit = core_radius * settings.ring_search_multiple
    # Always sample the band at least once.
    step = min(max(1.0, core_radius * 0.02), limit - core_radius)
    best = 0.0
    radius = core_radius + step
    while radius <= limit:
        scale = radius / core_radius
        best = max(
            best,
            _ring_white_ratio(
                whites,
                centre,
                semi_major_unit * scale,
                semi_minor_unit * scale,
                rotation,
                width,
                height,
            ),
        )
        radius += step
    return best


def _marker_region_box(
    regions,
    red_box: tuple[int, int, int, int],
    core_radius: float,
    settings: DetectorSettings,
) -> tuple[BoundingBox, bool]:
    """Box of the red-and-white region around this contour.

    Returns (box, box_is_red_core). If the region reaches further past the red
    core than a rim would, for example a white landing square around the
    marker, the red core's own box is returned and the flag is set.
    """
    x, y, box_width, box_height = red_box
    fallback = BoundingBox(x=x, y=y, width=box_width, height=box_height)
    labels, stats = regions
    seed_x = x + box_width // 2
    seed_y = y + box_height // 2
    label = int(labels[seed_y, seed_x])
    # The seed hit background, such as the hole of a ring. That box is small
    # enough to pass the reach check, so refuse it here.
    if label <= 0:
        return fallback, True
    left, top, region_w, region_h, _region_area = (int(v) for v in stats[label])
    # The longer side, so a marker touching a white stripe is caught.
    reach = max(region_w, region_h) / 2.0
    if reach > core_radius * settings.ring_search_multiple:
        return fallback, True
    return BoundingBox(x=left, y=top, width=region_w, height=region_h), False


def _ring_white_ratio(
    whites: np.ndarray,
    centre: tuple[float, float],
    semi_major: float,
    semi_minor: float,
    rotation_degrees: float,
    width: int,
    height: int,
) -> float:
    """Fraction of samples on this ellipse that land on white."""
    samples = 64
    theta = np.radians(rotation_degrees)
    cos_t = np.cos(theta)
    sin_t = np.sin(theta)
    inside = 0
    white = 0
    for index in range(samples):
        angle = 2.0 * np.pi * index / samples
        # Point on the axis-aligned ellipse, then rotated into place.
        ex = semi_major * np.cos(angle)
        ey = semi_minor * np.sin(angle)
        px = int(round(centre[0] + ex * cos_t - ey * sin_t))
        py = int(round(centre[1] + ex * sin_t + ey * cos_t))
        if px < 0 or py < 0 or px >= width or py >= height:
            continue
        inside += 1
        if whites[py, px] > 0:
            white += 1
    if inside == 0:
        return 0.0
    return white / inside
