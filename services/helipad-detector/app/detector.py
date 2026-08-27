"""Classical detection of a red-and-white circular helipad marker.

The pipeline is deliberately plain image processing, no learning of any kind:

1. Threshold red in HSV. Red straddles the wrap point of the hue circle, so it
   takes two bands; a single band silently loses half of it.
2. Close the mask morphologically so the H glyph and the anti-aliased edge do
   not fragment the ring into pieces.
3. Take external contours and score each one on the two things the marker has
   and most red objects do not: it is round, and it is ringed by white. Both
   are factors, so either can refuse on its own. A width-to-height rule was
   tried and dropped: measured across stretch ratios 1.0 to 2.0 it never
   changed an outcome, because roundness already refuses everything it would.
4. Report the box of the connected red-and-white region the contour belongs
   to, so a rim of any thickness is covered without guessing how far to look.
   One bound keeps a surrounding surface out of it: the region may not reach
   further past the red core than a rim would. Past that bound the red core's
   own box is reported,
   which under-covers rather than over-covers.

The confidence multiplies the two rules rather than averaging them, on purpose:
a long red banner ringed by white must not be able to average its way over the
threshold, and neither must a round red disc with no white anywhere near it.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import cv2
import numpy as np


class ImageDecodeError(ValueError):
    """Raised when the supplied bytes are not a decodable image.

    Distinct from "no marker here" on purpose: the caller has to be able to
    tell a broken upload from an honest absence.
    """


@dataclass(frozen=True)
class DetectorSettings:
    """Every tunable in one place; the detector reads nothing else."""

    #: Hue range of the low red band, in OpenCV's 0-179 hue scale.
    lower_red_hue: tuple[int, int] = (0, 10)
    #: Hue range of the high red band, on the far side of the hue wrap.
    upper_red_hue: tuple[int, int] = (170, 179)
    #: Saturation and value floors below which a pixel is too washed out or too
    #: dark to be called red.
    red_saturation_floor: int = 90
    red_value_floor: int = 60

    #: A pixel counts as white when it is this unsaturated and this bright.
    white_saturation_ceiling: int = 70
    white_value_floor: int = 140

    #: Contours smaller than this are noise rather than a marker.
    min_contour_area: int = 200
    #: Roundness scoring: 0 at the floor, 1 at the ideal. Roundness is the
    #: contour's area over the area of its minimum enclosing circle, which is
    #: an area measure and therefore stable under rasterisation. Measured: the
    #: real marker holds 0.954 to 0.994 across resizes from full size down to
    #: a tenth and JPEG down to quality 10, while a hexagon reads 0.824 and a
    #: square 0.637. The ideal is a perfect circle so the score spreads across
    #: the range real markers occupy instead of saturating, which is what gives
    #: the confidence threshold something to decide.
    #: The perimeter form 4*pi*A/P^2 was tried first and rejected:
    #: it wandered 0.839 to 0.904 on the same frames, within 0.012 of the
    #: hexagon, because perimeter is dominated by the staircase of the raster.
    circularity_floor: float = 0.88
    circularity_ideal: float = 1.0
    #: Fraction of the annulus outside the red core that should read as white
    #: for the ring component to score 1.
    white_ring_target: float = 0.50
    #: How far past the red core a rim may reach. It bounds two things: how far
    #: out the rim colour is sampled, and how far the reported box may grow
    #: through the connected red-and-white region. A rim and the surface a
    #: marker is painted on are the same geometry, so one number decides both:
    #: at 1.25 a marker inside a white landing square keeps its own box while a
    #: rim reaching further is clipped to the red core, and at 1.8 that trade
    #: reverses. Measured on tests/fixtures/helipad_top_down.png, the quantity this
    #: bound compares - max(region_w, region_h)/2 over core_radius - is 1.0953.
    ring_search_multiple: float = 1.25
    #: Weight the white rim carries. At 0.30 a marker with no white at all
    #: keeps at most 30 percent of its roundness score, which cannot reach the
    #: threshold; this is what makes the red-and-white rule a rule.
    ring_floor_weight: float = 0.30

    #: Below this confidence the answer is "nothing here".
    confidence_threshold: float = 0.5
    #: Uploads larger than this are refused before any decoding is attempted.
    max_upload_bytes: int = 8 * 1024 * 1024
    #: A small file can declare an enormous image. Anything that declares or
    #: decodes to more pixels than this is refused, because the pipeline then
    #: builds an HSV copy and two masks on top of it.
    max_decoded_pixels: int = 40_000_000

    def __post_init__(self) -> None:
        """Refuse a configuration that cannot produce a meaningful verdict."""
        problems: list[str] = []
        for name in ("ring_floor_weight", "confidence_threshold"):
            value = getattr(self, name)
            if not 0.0 <= value <= 1.0:
                problems.append(f"{name} must be between 0 and 1, got {value}")
        # Strictly positive, unlike the two above: at a target of 0 every
        # ring_score is 0, confidence tops out at ring_floor_weight, and the
        # detector answers "nothing here" for every image including a perfect
        # marker - a configuration that cannot produce a meaningful verdict.
        # Above 1.0 is accepted, but "accepted" is not "useful at every size":
        # _white_ring_ratio clamps its step so the annulus is always sampled,
        # and a sample is not the same as a sample that clears the red core. A
        # single clamped sample sits on the core edge and reads about 0.20.
        # Measured at every even radius from 10 to 260, the smallest multiple
        # that finds a marker sawtooths rather than falling away with size:
        # core_radius is the equivalent-area radius of the red annulus, so the
        # single clamped sample lands on the inner white disc and whether it
        # crosses the H bars is a rasterisation accident. Worst is 1.04811 at
        # radius 14, and ten radii above 120 still refuse at 1.0000001 - worst
        # 1.00210 at 138. Only an upper bound over a range is honest here; the
        # shipped 1.25 sits well above all of them. Two earlier notes read this
        # curve off a handful of radii and called it flat, which it is not. A
        # 1.02 floor was tried here first and was wrong twice over: it was
        # generalised from a radius-120 marker, and no constant floor can hold
        # because the requirement scales with core_radius.
        if self.ring_search_multiple <= 1.0:
            problems.append(
                f"ring_search_multiple must exceed 1.0, got {self.ring_search_multiple}"
            )
        if not 0.0 < self.white_ring_target <= 1.0:
            problems.append(
                f"white_ring_target must be above 0 and at most 1, got {self.white_ring_target}"
            )
        for name in ("circularity_floor", "circularity_ideal"):
            value = getattr(self, name)
            if not 0.0 <= value <= 1.0:
                problems.append(f"{name} must be between 0 and 1, got {value}")
        if self.circularity_ideal <= self.circularity_floor:
            problems.append(
                "circularity_ideal must exceed circularity_floor, got "
                f"{self.circularity_ideal} and {self.circularity_floor}"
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
        # At least 1, not merely positive: the scoring path states "area >= 1"
        # as the invariant that makes its positivity guards unnecessary, and
        # 0.5 is accepted by a bare > 0 check.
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
    """One answer, with the component scores that produced it.

    The components are part of the contract rather than debug output: a caller
    that disagrees with a verdict needs to see which property was weak.
    """

    found: bool
    box: BoundingBox | None
    confidence: float
    #: box_is_red_core is a bool; the rest are floats.
    scores: dict[str, float | bool] = field(default_factory=dict)

    def as_dict(self) -> dict[str, object]:
        return {
            "found": self.found,
            "box": self.box.as_dict() if self.box is not None else None,
            "confidence": round(self.confidence, 4),
            # Surfaces the one case where the box is known to be tight, so a
            # consumer is not left to infer it from the numbers. None when
            # there is no box: a negative used to report False here, and on
            # some negatives True, which reads as a claim about a box that
            # does not exist.
            "box_is_red_core": (
                bool(self.scores.get("box_is_red_core", False))
                if self.box is not None
                else None
            ),
        }


def decode_image(image_bytes: bytes, settings: DetectorSettings) -> np.ndarray:
    """Decode uploaded bytes into a BGR image or explain why it cannot be done."""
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
        if width * height > settings.max_decoded_pixels:
            # Refuse before handing it to the decoder: a few hundred bytes can
            # declare an image the decoder would allocate gigabytes for.
            raise ImageDecodeError(
                "the image declares %d by %d pixels, above the %d pixel limit"
                % (width, height, settings.max_decoded_pixels)
            )
    buffer = np.frombuffer(image_bytes, dtype=np.uint8)
    try:
        image = cv2.imdecode(buffer, cv2.IMREAD_COLOR)
    except cv2.error as failure:
        # A header declaring dimensions above OpenCV's own pixel ceiling raises
        # rather than returning None; without this it escapes as a 500.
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

    Checked before the decoder is called: OpenCV will happily decode formats
    this service does not accept, allocating them first and only then being
    told they are unwanted.
    """
    return image_bytes[:8] == b"\x89PNG\r\n\x1a\x0a" or image_bytes[:2] == b"\xff\xd8"


def declared_dimensions(image_bytes: bytes) -> tuple[int, int] | None:
    """Width and height from a PNG or JPEG header, without decoding pixels.

    Returns None when the header cannot be read, in which case the caller
    falls back to checking the decoded array.
    """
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
            if marker == 0xFF:
                # A fill byte, legal before any marker (T.81 B.1.1.2). Step over
                # the fill byte alone: stepping over the byte after it would
                # swallow the real marker code, resync into the entropy data and
                # lose the SOF - which silently skips the guard below.
                index += 1
                continue
            # Parameterless markers carry no length field: TEM, the restart
            # markers, SOI and EOI. 0x00 is not a marker at all - it is a
            # stuffed zero inside entropy-coded data. Reading a segment length
            # after any of them walks into the data and loses the SOF, which
            # silently skips the guard below. Measured: TEM and the stuffed
            # zero each defeated it while libjpeg decoded the file regardless.
            if marker in (0x00, 0x01, 0xD8, 0xD9) or 0xD0 <= marker <= 0xD7:
                index += 2
                continue
            segment_length = int.from_bytes(image_bytes[index + 2:index + 4], "big")
            # Start-of-frame markers carry the dimensions; C4, C8 and CC do not.
            if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
                height = int.from_bytes(image_bytes[index + 5:index + 7], "big")
                width = int.from_bytes(image_bytes[index + 7:index + 9], "big")
                return (width, height) if width and height else None
            # A declared length below 2 is malformed, but libjpeg does not stop:
            # skip_variable subtracts the length field's own two bytes and skips
            # what remains, so zero payload bytes are skipped and it resyncs onto
            # the real SOF. Bailing out here instead left every APPn, COM and DNL
            # at length 0 or 1 as a live bypass of the guard below - 36 of them,
            # measured. Advancing by at least 4 matches the decoder and keeps the
            # scan moving forward.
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


def detect_helipad(image_bytes: bytes, settings: DetectorSettings | None = None) -> Detection:
    """Find the best red-and-white circular marker in the image.

    Raises ImageDecodeError when the bytes are not an image. Returns a
    Detection with found False when they are an image with no marker in it.
    """
    settings = settings or DetectorSettings()
    image = decode_image(image_bytes, settings)
    hsv = cv2.cvtColor(image, cv2.COLOR_BGR2HSV)
    reds = red_mask(hsv, settings)
    whites = white_mask(hsv, settings)

    contours, _ = cv2.findContours(reds, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    # Labelled once for the image rather than once per contour: the labelling
    # covers the whole frame, so doing it inside the loop turned a large image
    # holding many red regions into seconds of work.
    if not len(contours):
        return Detection(found=False, box=None, confidence=0.0, scores={})
    regions = _label_marker_regions(reds, whites)
    best: Detection | None = None
    for contour in contours:
        candidate = _score_contour(contour, regions, whites, settings)
        if candidate is None:
            continue
        if best is None or candidate.confidence > best.confidence:
            best = candidate

    if best is None:
        return Detection(found=False, box=None, confidence=0.0, scores={})
    if not best.found:
        return Detection(found=False, box=None, confidence=best.confidence, scores=best.scores)
    return best


def _label_marker_regions(reds: np.ndarray, whites: np.ndarray):
    """Connected components of the combined red-and-white mask, labelled once."""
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
    # No positivity guards below this line: min_contour_area is validated
    # positive, so area >= 1 here, which forces both the enclosing radius and
    # core_radius above zero. The arcLength call that used to sit here was a
    # leftover of the rejected perimeter metric - nothing read its value but
    # its own impossible guard.
    (_centre_x, _centre_y), enclosing_radius = cv2.minEnclosingCircle(contour)
    # Area over the area of the smallest circle that contains the contour.
    # An area measure survives rasterisation; a perimeter measure does not.
    circularity = float(area / (np.pi * enclosing_radius * enclosing_radius))
    # boundingRect of a non-empty contour is at least 1x1.
    x, y, width, height = cv2.boundingRect(contour)
    aspect = width / height

    centre = (x + width / 2.0, y + height / 2.0)
    core_radius = float(np.sqrt(area / np.pi))
    ring_ratio = _white_ring_ratio(whites, centre, core_radius, settings)
    marker_box, box_is_red_core = _marker_region_box(
        regions, (x, y, width, height), core_radius, settings
    )

    circularity_score = _ramp(circularity, settings.circularity_floor, settings.circularity_ideal)
    ring_score = min(1.0, ring_ratio / settings.white_ring_target)

    # Both rules are factors, so either can refuse on its own. A red disc with
    # no white around it keeps only ring_floor_weight of its roundness, which
    # cannot reach the threshold; a red bar keeps none of it whatever its
    # surroundings look like.
    # Both terms are already in 0..1: _ramp clamps its output and the settings
    # validation bounds ring_floor_weight, so the product needs no clamp of its
    # own. The range is asserted across every fixture rather than defended by
    # unreachable code.
    ring_factor = settings.ring_floor_weight + (1.0 - settings.ring_floor_weight) * ring_score
    confidence = float(circularity_score * ring_factor)

    return Detection(
        found=confidence >= settings.confidence_threshold,
        box=marker_box,
        confidence=confidence,
        scores={
            "circularity": round(circularity, 4),
            "aspect": round(aspect, 4),
            "white_ring_ratio": round(ring_ratio, 4),
            "circularity_score": round(circularity_score, 4),
            "ring_score": round(ring_score, 4),
            "ring_factor": round(ring_factor, 4),
            # True when the surroundings forced the box back to the red core,
            # so the box under-covers the marker rather than matching it.
            "box_is_red_core": box_is_red_core,
        },
    )


def _ramp(value: float, floor: float, ideal: float) -> float:
    """0 at or below the floor, 1 at or above the ideal, linear between.

    ideal > floor is guaranteed: the settings validate circularity_ideal above
    circularity_floor, and that pair is this function's only call site.
    """
    return float(min(1.0, max(0.0, (value - floor) / (ideal - floor))))


def _white_ring_ratio(
    whites: np.ndarray,
    centre: tuple[float, float],
    core_radius: float,
    settings: DetectorSettings,
) -> float:
    """How white the annulus just outside the red core is.

    This scores the colour rule only. Where the marker ends is a separate
    question, answered by the connected region rather than by how far this
    scan happens to reach.
    """
    height, width = whites.shape[:2]
    limit = core_radius * settings.ring_search_multiple
    # limit > core_radius follows from ring_search_multiple being validated
    # above 1.0, so only the degenerate core is worth refusing.
    if core_radius <= 1.0:
        return 0.0
    # Clamped so the annulus is always sampled at least once. Without this a
    # multiple close to 1.0 leaves the loop body unrun and every verdict turns
    # negative - which validation cannot prevent on its own, because how close
    # is too close depends on core_radius.
    step = min(max(1.0, core_radius * 0.02), limit - core_radius)
    best = 0.0
    radius = core_radius + step
    while radius <= limit:
        best = max(best, _ring_white_ratio(whites, centre, radius, width, height))
        radius += step
    return best


def _marker_region_box(
    regions,
    red_box: tuple[int, int, int, int],
    core_radius: float,
    settings: DetectorSettings,
) -> tuple[BoundingBox, bool]:
    """The box of the red-and-white region holding this contour.

    Returns the box and whether it fell back to the red core rather than
    covering the whole marker.

    A rim within reach of the red core is part of the marker, so nothing has to
    guess where the white ends. One bound keeps a surrounding surface out of
    the box: markings painted inside a white landing square reach further past
    the core than a rim does. An area bound was tried beside this one and
    removed - measured across markers, thick rims, landing squares from 260 to
    470 pixels and a bright background the two never disagreed, so one of them
    was always dead code.

    Past the bound the red core's own box is reported and box_is_red_core is
    set. That flag says which path produced the box, not that the box is exact:
    on the region path the box can still over-cover by up to about a tenth of
    the marker width, and on the fallback path it under-covers. It is a hint
    about how the answer was reached, not a promise about its accuracy.
    """
    x, y, box_width, box_height = red_box
    fallback = BoundingBox(x=x, y=y, width=box_width, height=box_height)
    labels, stats = regions
    # The centre of a boundingRect taken inside the frame is inside the frame,
    # so this needs no clamping.
    seed_x = x + box_width // 2
    seed_y = y + box_height // 2
    label = int(labels[seed_y, seed_x])
    if label <= 0:
        # The seed landed on background: the hole of an annulus that is neither
        # red nor white. Component 0 is the background, and its bounding box is
        # the box of the background pixels, which for an enclosed hole is small
        # rather than frame-sized - small enough to pass the reach bound and be
        # returned as if it were the marker. This guard was removed once on the
        # strength of anti-aliased fixtures, where the outer edge band joins the
        # background component and hides the problem.
        return fallback, True
    left, top, region_w, region_h, _region_area = (int(v) for v in stats[label])
    # The larger dimension on purpose: an elongated region, a marker touching a
    # white stripe, must be judged by how far it runs, not by how narrow it is.
    reach = max(region_w, region_h) / 2.0
    # core_radius > 0 holds from the area gate, so the reach test stands alone.
    if reach > core_radius * settings.ring_search_multiple:
        return fallback, True
    return BoundingBox(x=left, y=top, width=region_w, height=region_h), False


def _ring_white_ratio(
    whites: np.ndarray,
    centre: tuple[float, float],
    radius: float,
    width: int,
    height: int,
) -> float:
    """Fraction of samples on a circle of this radius that are white."""
    samples = 64
    inside = 0
    white = 0
    for index in range(samples):
        angle = 2.0 * np.pi * index / samples
        px = int(round(centre[0] + radius * np.cos(angle)))
        py = int(round(centre[1] + radius * np.sin(angle)))
        if px < 0 or py < 0 or px >= width or py >= height:
            continue
        inside += 1
        if whites[py, px] > 0:
            white += 1
    if inside == 0:
        return 0.0
    return white / inside
