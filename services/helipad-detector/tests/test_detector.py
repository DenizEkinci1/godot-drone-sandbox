"""Tests for the classical detector.

Positives are judged by overlap with ground truth, not just "something was
found". Every setting has a case where changing it changes the result. The
negatives include shapes that pass one rule and fail the other (a red disc
with no white, a red square with white), so both rules are needed.
"""

from __future__ import annotations

import dataclasses
import math
import json
import pathlib
import struct
import zlib

import numpy as np
import pytest

from app.detector import (
    DetectorSettings,
    ImageDecodeError,
    declared_dimensions,
    detect_helipad,
    detect_helipad_group,
)
from tests import synthetic

#: The agreed bar for a correct box.
MIN_IOU = 0.5
DEFAULTS = DetectorSettings()


def _iou(ground: synthetic.Ground, detection) -> float:
    assert detection.box is not None, "a found detection must carry a box"
    reported = (detection.box.x, detection.box.y, detection.box.width, detection.box.height)
    return synthetic.intersection_over_union(ground.as_tuple(), reported)


def _png_declaring(width: int, height: int) -> bytes:
    """A tiny, structurally valid PNG header claiming an enormous image."""

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\x0a"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(b"\x00" * 12))
        + chunk(b"IEND", b"")
    )


POSITIVES = [
    ("centred", dict()),
    ("small and off centre", dict(centre=(150, 330), radius=70)),
    ("large", dict(radius=200)),
    ("rotated glyph", dict(rotation_degrees=33.0)),
    ("noisy", dict(noise_sigma=12.0)),
    ("red past the hue wrap", dict(red_bgr=synthetic.WRAPPED_RED_BGR)),
    ("fully visible near the edge", dict(centre=(130, 130), radius=100)),
    ("on a bright background", dict(background_bgr=(235, 238, 242))),
    ("on a dark background", dict(background_bgr=(28, 30, 34))),
]


@pytest.mark.parametrize("label,kwargs", POSITIVES, ids=[p[0] for p in POSITIVES])
def test_marker_is_found_with_a_box_that_overlaps_ground_truth(label, kwargs):
    image, ground = synthetic.render_helipad(**kwargs)
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found, f"{label}: confidence {detection.confidence} scores {detection.scores}"
    overlap = _iou(ground, detection)
    assert overlap >= MIN_IOU, f"{label}: IoU {overlap:.3f} against {ground.as_tuple()}"
    assert 0.0 <= detection.confidence <= 1.0


def test_the_marker_is_found_in_jpeg_as_well_as_png():
    image, ground = synthetic.render_helipad()
    detection = detect_helipad(synthetic.encode_jpeg(image))
    assert detection.found
    assert _iou(ground, detection) >= MIN_IOU


NEGATIVES = [
    ("a long red bar", synthetic.render_red_bar),
    ("a red ellipse", synthetic.render_red_ellipse),
    ("a red square", synthetic.render_red_square),
    ("a red hexagon", synthetic.render_red_hexagon),
    ("a round red disc with no white", synthetic.render_red_disc_without_white),
    ("a white disc with no red", synthetic.render_white_disc),
    ("small red confetti on white", synthetic.render_red_confetti),
    ("a red disc ringed by bright green", synthetic.render_helipad_ringed_with_colour),
    ("flat background", synthetic.render_empty),
    ("random noise", synthetic.render_noise),
]


@pytest.mark.parametrize("label,render", NEGATIVES, ids=[n[0] for n in NEGATIVES])
def test_images_without_a_marker_return_an_empty_result(label, render):
    detection = detect_helipad(synthetic.encode_png(render()))
    assert not detection.found, f"{label}: confidence {detection.confidence} scores {detection.scores}"
    assert detection.box is None, f"{label}: a rejected candidate must not carry a box"
    assert detection.confidence < DEFAULTS.confidence_threshold


def test_both_confidence_factors_can_refuse_on_their_own():
    """Neither rule may be redundant."""
    round_but_not_red_white = detect_helipad(
        synthetic.encode_png(synthetic.render_red_disc_without_white())
    )
    red_white_but_not_round = detect_helipad(synthetic.encode_png(synthetic.render_red_square()))
    assert not round_but_not_red_white.found
    assert round_but_not_red_white.scores["shape_score"] > 0.0, (
        "this case must pass the shape rule, or it is not testing the colour rule"
    )
    assert not red_white_but_not_round.found
    assert red_white_but_not_round.scores.get("shape_score", 0.0) == 0.0


def test_the_reported_box_covers_the_white_rim_not_only_the_red_ring():
    """The box must describe the marker, not its red part."""
    radius = 150
    image, ground = synthetic.render_helipad(radius=radius)
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    width_ratio = detection.box.width / ground.width
    assert width_ratio >= 0.95, (
        f"box width {detection.box.width} is {width_ratio:.3f} of the marker width "
        f"{ground.width}; the red ring alone would be {synthetic.RED_RING_FRACTION:.2f}"
    )
    assert _iou(ground, detection) >= 0.90


def test_a_bright_background_does_not_inflate_the_box():
    """White that never ends is a background, not a rim."""
    image, ground = synthetic.render_helipad(background_bgr=(238, 240, 244))
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert detection.box.width <= ground.width * 1.1, (
        f"box width {detection.box.width} ballooned past the marker width {ground.width}"
    )
    assert _iou(ground, detection) >= MIN_IOU


def _marker_on_white_pad(pad_size: int) -> tuple[np.ndarray, synthetic.Ground]:
    """A marker painted inside a white landing square, the common presentation.
    """
    import cv2

    marker, ground = synthetic.render_helipad(radius=120)
    surround = np.full(marker.shape, synthetic.GRASS_BGR, np.uint8)
    half = pad_size // 2
    cv2.rectangle(
        surround, (240 - half, 240 - half), (240 + half, 240 + half), synthetic.WHITE_BGR, -1
    )
    background = np.all(marker == np.array(synthetic.GRASS_BGR, dtype=np.uint8), axis=2)
    marker[background] = surround[background]
    return marker, ground


@pytest.mark.parametrize("pad_size", [260, 300, 340, 380, 420, 470])
def test_a_marker_inside_a_white_landing_square_keeps_its_own_box(pad_size):
    """The box must not grow into the surface the marker is painted on."""
    pad, ground = _marker_on_white_pad(pad_size)
    detection = detect_helipad(synthetic.encode_png(pad))
    assert detection.found
    assert _iou(ground, detection) >= MIN_IOU, f"pad {pad_size}"


def test_a_marker_with_an_unusually_thick_rim_is_clipped_to_its_red_core():
    """A documented limit, measured rather than assumed."""
    image, ground = synthetic.render_helipad(red_fraction=0.62)
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert _iou(ground, detection) < MIN_IOU, (
        "the thick rim is no longer clipped: the limitation may have been lifted, so the "
        "README and the contract need updating rather than this test relaxing"
    )
    assert detection.box.width < ground.width
    assert detection.scores["box_is_red_core"] is True


def test_a_solid_red_disc_on_white_is_reported_as_a_marker():
    """A known limit of the rules: a solid red disc on white passes."""
    import cv2

    image = np.full((480, 480, 3), synthetic.WHITE_BGR, np.uint8)
    cv2.circle(image, (240, 240), 120, synthetic.RED_BGR, -1, lineType=cv2.LINE_AA)
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found, (
        "the solid disc is no longer accepted: the limitation has been lifted, so the "
        "README and the contract need updating rather than this test relaxing"
    )
    dimmed = synthetic.scale_channel(TestDegradation._real_marker(), 2, 0.55)
    assert detection.confidence > detect_helipad(synthetic.encode_png(dimmed)).confidence


def test_a_marker_on_a_white_stripe_keeps_its_own_box():
    """Which dimension the reach bound reads is load-bearing."""
    image, ground = synthetic.render_helipad_on_white_stripe()
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert _iou(ground, detection) >= MIN_IOU
    assert detection.box.width <= ground.width * 1.5, (
        f"box width {detection.box.width} ran along the stripe past the marker "
        f"width {ground.width}"
    )


def test_a_hard_edged_annulus_does_not_return_its_own_hole_as_the_marker():
    """The seed-lands-on-background branch, with a fixture that reaches it."""
    image, ground = synthetic.render_hard_edged_annulus_on_white()
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert detection.scores["box_is_red_core"] is True
    assert detection.box.width >= ground.width * 0.95, (
        f"box width {detection.box.width} is far under the marker's {ground.width}: "
        "the hole's own component was measured instead of the marker"
    )
    assert _iou(ground, detection) >= 0.90


def test_a_marker_whose_ring_fragments_is_still_found():
    """What the morphological close is for."""
    image, ground = synthetic.render_helipad_with_a_fragmented_ring()
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found, (
        "the fragmented ring was not rejoined: the morphological close is what "
        "makes this marker findable"
    )
    assert _iou(ground, detection) >= MIN_IOU


def test_a_marker_on_a_vertical_stripe_keeps_its_own_box():
    """The horizontal stripe turned on its side."""
    image, ground = synthetic.render_helipad_on_vertical_white_stripe()
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert _iou(ground, detection) >= MIN_IOU
    assert detection.box.height <= ground.height * 1.5, (
        f"box height {detection.box.height} ran along the stripe past the marker "
        f"height {ground.height}"
    )


def test_a_marker_on_a_snug_white_pad_keeps_its_own_box():
    """A region whose mean dimension slips under the bound."""
    image, ground = synthetic.render_helipad_on_a_short_white_pad()
    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert detection.box.width <= ground.width * 1.05, (
        f"box width {detection.box.width} spread onto the pad past the marker "
        f"width {ground.width}"
    )


def test_a_negative_makes_no_claim_about_a_box_it_does_not_have():
    """box_is_red_core is None when there is no box."""
    for label, render in NEGATIVES:
        payload = synthetic.encode_png(render())
        answer = detect_helipad(payload).as_dict()
        assert answer["found"] is False, label
        assert answer["box"] is None, label
        assert answer["box_is_red_core"] is None, (
            f"{label} reported box_is_red_core={answer['box_is_red_core']} with no box"
        )


def test_the_response_says_when_the_box_fell_back_to_the_red_core():
    exact, _ = synthetic.render_helipad()
    clipped, _ = synthetic.render_helipad(red_fraction=0.62)
    assert detect_helipad(synthetic.encode_png(exact)).as_dict()["box_is_red_core"] is False
    assert detect_helipad(synthetic.encode_png(clipped)).as_dict()["box_is_red_core"] is True


def test_a_marker_running_off_the_frame_is_not_reported():
    """A documented limit rather than a silent one."""
    detection = detect_helipad(synthetic.encode_png(synthetic.render_clipped_helipad()))
    assert not detection.found, (
        "a clipped marker is now found: the limitation may have been lifted, so the README "
        "and the contract need updating rather than this test relaxing"
    )
    assert detection.box is None


@pytest.mark.parametrize(
    "label,render",
    [(label, lambda r=render: r()) for label, render in NEGATIVES]
    + [("a marker", lambda: synthetic.render_helipad()[0])],
)
def test_confidence_always_lies_within_zero_and_one(label, render):
    detection = detect_helipad(synthetic.encode_png(render()))
    assert 0.0 <= detection.confidence <= 1.0, f"{label}: {detection.confidence}"


def test_detection_is_deterministic():
    payload = synthetic.encode_png(synthetic.render_helipad()[0])
    first, second = detect_helipad(payload), detect_helipad(payload)
    assert first.as_dict() == second.as_dict()
    assert first.scores == second.scores


def test_the_strongest_candidate_wins_when_two_markers_are_present():
    """The selection rule, asserted in one direction only."""
    image, ground = synthetic.render_helipad(centre=(150, 240), radius=110)
    smaller, small_ground = synthetic.render_helipad(centre=(370, 240), radius=18)
    image[:, 300:] = smaller[:, 300:]

    alone = detect_helipad(synthetic.encode_png(image[:, :300]))
    small_alone = detect_helipad(synthetic.encode_png(smaller[:, 300:]))
    assert alone.confidence > small_alone.confidence, (
        f"the fixture no longer ranks as intended: large {alone.confidence:.4f} "
        f"vs small {small_alone.confidence:.4f}"
    )

    detection = detect_helipad(synthetic.encode_png(image))
    assert detection.found
    assert _iou(ground, detection) >= MIN_IOU, (
        f"the weaker candidate was returned: box {detection.box} against the "
        f"stronger marker's {ground} and the weaker one's {small_ground}"
    )


class TestDegradation:
    """The real render put through what a real image goes through."""

    @staticmethod
    def _real_marker():
        """The committed top-down render."""
        import cv2

        path = pathlib.Path(__file__).resolve().parent / "fixtures" / "helipad_top_down.png"
        assert path.exists(), f"the committed fixture is missing: {path}"
        image = cv2.imdecode(np.frombuffer(path.read_bytes(), np.uint8), cv2.IMREAD_COLOR)
        assert image is not None, f"the committed fixture did not decode: {path}"
        return image

    @pytest.mark.parametrize("scale", [1.0, 0.75, 0.50, 0.35, 0.25, 0.15, 0.10])
    def test_the_marker_survives_downscaling(self, scale):
        import cv2

        image = self._real_marker()
        if scale != 1.0:
            image = cv2.resize(image, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        assert detect_helipad(synthetic.encode_png(image)).found

    @pytest.mark.parametrize("quality", [50, 30, 20, 10])
    def test_the_marker_survives_jpeg_compression(self, quality):
        import cv2

        ok, buffer = cv2.imencode(
            ".jpg", self._real_marker(), [int(cv2.IMWRITE_JPEG_QUALITY), quality]
        )
        assert ok
        assert detect_helipad(buffer.tobytes()).found

    @pytest.mark.parametrize("radius", [9, 15, 21])
    def test_the_marker_survives_blur(self, radius):
        import cv2

        blurred = cv2.GaussianBlur(self._real_marker(), (radius, radius), 0)
        assert detect_helipad(synthetic.encode_png(blurred)).found

    @pytest.mark.parametrize("degrees", [-8, -4, 4, 8])
    def test_the_marker_survives_a_shifted_illuminant(self, degrees):
        # Hue rotation, not a channel gain: scaling all three channels equally
        # leaves hue and saturation untouched and proves nothing.
        shifted = synthetic.shift_hue(self._real_marker(), degrees)
        assert detect_helipad(synthetic.encode_png(shifted)).found


class TestRealGodotRenders:
    """The same overlap and absence assertions, against real rendered frames.
    """

    @staticmethod
    def _ground_truth() -> dict:
        path = pathlib.Path(__file__).resolve().parent / "fixtures" / "ground_truth.json"
        assert path.exists(), f"the committed ground truth is missing: {path}"
        return json.loads(path.read_text())

    @staticmethod
    def _load(filename: str) -> bytes:
        path = pathlib.Path(__file__).resolve().parent / "fixtures" / filename
        assert path.exists(), f"the committed fixture is missing: {path}"
        data = path.read_bytes()
        assert data, f"the committed fixture is empty: {path}"
        return data

    def test_the_real_top_down_render_overlaps_its_geometric_ground_truth(self):
        truth = self._ground_truth()["helipad_top_down.png"]
        assert truth["found"]
        payload = self._load("helipad_top_down.png")
        detection = detect_helipad(payload)
        assert detection.found
        ground = truth["box"]
        reported = (detection.box.x, detection.box.y, detection.box.width, detection.box.height)
        iou = synthetic.intersection_over_union(
            (ground["x"], ground["y"], ground["width"], ground["height"]), reported
        )
        assert iou >= MIN_IOU, (
            f"box {reported} overlaps the geometrically-derived ground truth {ground} "
            f"at IoU {iou:.4f}, under the {MIN_IOU} bar"
        )

    @pytest.mark.parametrize("filename", ["chase_no_helipad.png", "fpv_panel_no_helipad.png"])
    def test_a_real_frame_with_no_helipad_in_view_is_reported_absent(self, filename):
        truth = self._ground_truth()[filename]
        assert truth["found"] is False and truth["box"] is None
        payload = self._load(filename)
        detection = detect_helipad(payload)
        assert not detection.found, (
            f"{filename} is confirmed helipad-free by camera position and an independent "
            "colour scan (see ground_truth.json), but the detector now reports one"
        )
        assert detection.box is None


class TestTheRedCoreFlagIsAPathHintNotAnAccuracyClaim:
    """What box_is_red_core does and does not tell a caller."""

    def test_the_flag_flips_without_accuracy_changing(self):
        near, ground = synthetic.render_helipad_on_a_white_pad(265)
        past, _ = synthetic.render_helipad_on_a_white_pad(270)
        near_detection = detect_helipad(synthetic.encode_png(near))
        past_detection = detect_helipad(synthetic.encode_png(past))
        assert near_detection.scores["box_is_red_core"] is False
        assert past_detection.scores["box_is_red_core"] is True
        near_iou = _iou(ground, near_detection)
        past_iou = _iou(ground, past_detection)
        assert abs(near_iou - past_iou) < 0.01, (
            f"the flag flipped and accuracy moved from {near_iou:.4f} to {past_iou:.4f}; "
            "if the two now differ, the flag may have become an accuracy signal "
            "and this documented limit should be revisited"
        )

    def test_a_false_flag_can_still_over_cover_the_marker(self):
        image, ground = synthetic.render_helipad_on_a_white_pad(265)
        detection = detect_helipad(synthetic.encode_png(image))
        assert detection.scores["box_is_red_core"] is False
        assert detection.box.width > ground.width * 1.05, (
            f"box {detection.box.width} no longer over-covers the marker's {ground.width} "
            "while reporting False; if the box tightened, the flag may now be safe to "
            "read as exact and this documented limit should be revisited"
        )


class TestDocumentedColourLimits:
    """Where the colour floors give up, pinned so it cannot drift silently."""

    @staticmethod
    def _real_marker():
        return TestDegradation._real_marker()

    def test_a_moderately_dim_marker_is_still_found(self):
        dimmed = synthetic.scale_channel(self._real_marker(), 2, 0.75)
        assert detect_helipad(synthetic.encode_png(dimmed)).found

    def test_a_heavily_dimmed_marker_is_reported_as_absent_not_guessed(self):
        dimmed = synthetic.scale_channel(self._real_marker(), 2, 0.55)
        detection = detect_helipad(synthetic.encode_png(dimmed))
        assert not detection.found, (
            "the dim marker is now found: the colour floors may have improved, so the "
            "README limits need updating rather than this test relaxing"
        )
        assert detection.box is None

    def test_a_moderately_desaturated_marker_is_still_found(self):
        washed = synthetic.scale_channel(self._real_marker(), 1, 0.65)
        assert detect_helipad(synthetic.encode_png(washed)).found

    def test_a_heavily_desaturated_marker_is_reported_as_absent(self):
        washed = synthetic.scale_channel(self._real_marker(), 1, 0.45)
        assert not detect_helipad(synthetic.encode_png(washed)).found


class TestSettingsAreValidated:
    """A settings object that accepts nonsense produces nonsense verdicts."""

    @pytest.mark.parametrize(
        "override",
        [
            dict(ring_floor_weight=2.0),
            dict(ring_floor_weight=-1.0),
            dict(white_ring_target=-0.5),
            dict(white_ring_target=0.0),
            dict(white_ring_target=1.5),
            dict(confidence_threshold=-5.0),
            dict(ideal_deviation_fraction=1.0),
            dict(ring_search_multiple=0.5),
            dict(min_contour_area=0.5),
            dict(ideal_deviation_fraction=0.0),
            dict(ellipse_deviation_base=-0.1),
            dict(min_contour_area=0),
            dict(max_upload_bytes=0),
            dict(max_decoded_pixels=-1),
            dict(red_saturation_floor=-1),
            dict(red_value_floor=300),
            dict(white_saturation_ceiling=1000),
            dict(white_value_floor=-5),
            dict(lower_red_hue=(20, 5)),
            dict(upper_red_hue=(0, 500)),
        ],
    )
    def test_an_impossible_setting_is_refused(self, override):
        with pytest.raises(ValueError, match="invalid detector settings"):
            dataclasses.replace(DEFAULTS, **override)


class TestDecodeFailures:
    """Every unusable input must arrive as the typed error, never as a crash.
    """

    def test_empty_bytes_are_rejected(self):
        with pytest.raises(ImageDecodeError, match="empty"):
            detect_helipad(b"")

    def test_non_image_bytes_are_rejected(self):
        with pytest.raises(ImageDecodeError, match="not a PNG or JPEG"):
            detect_helipad(b"this is not an image, it is prose")

    def test_an_unsupported_image_format_is_refused_before_decoding(self):
        # OpenCV would decode a WEBP or a BMP happily, allocating it first and
        # only then being told the service does not accept it.
        webp = b"RIFF\x00\x00\x00\x00WEBPVP8 " + b"\x00" * 64
        with pytest.raises(ImageDecodeError, match="not a PNG or JPEG"):
            detect_helipad(webp)

    def test_truncated_image_bytes_are_rejected(self):
        with pytest.raises(ImageDecodeError, match="decoded"):
            detect_helipad(_png_declaring(64, 64)[:40])

    def test_an_oversized_upload_is_rejected_before_decoding(self):
        settings = dataclasses.replace(DEFAULTS, max_upload_bytes=64)
        with pytest.raises(ImageDecodeError, match="above the"):
            detect_helipad(synthetic.encode_png(synthetic.render_helipad()[0]), settings)

    def test_a_header_declaring_a_huge_image_is_refused_before_decoding(self):
        payload = _png_declaring(60000, 60000)
        assert len(payload) < 200
        with pytest.raises(ImageDecodeError, match="declares 60000 by 60000"):
            detect_helipad(payload)

    @staticmethod
    def _jpeg_declaring_30000_square(fill_bytes: int = 0, prefix: bytes = b"") -> bytes:
        """A small JPEG whose SOF claims 30000x30000, optionally behind
        markers.
        """
        import cv2

        ok, buffer = cv2.imencode(".jpg", synthetic.render_helipad(radius=40)[0])
        assert ok
        payload = bytearray(buffer.tobytes())
        # Rewrite the SOF dimensions in place, leaving the entropy data alone.
        index = 2
        while index + 9 < len(payload):
            if payload[index] != 0xFF:
                index += 1
                continue
            marker = payload[index + 1]
            if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
                payload[index + 5:index + 7] = (30000).to_bytes(2, "big")
                payload[index + 7:index + 9] = (30000).to_bytes(2, "big")
                payload[index:index] = prefix + b"\xff" * fill_bytes
                break
            index += 2 + int.from_bytes(payload[index + 2:index + 4], "big")
        return bytes(payload)

    def test_a_jpeg_header_declaring_a_huge_image_is_refused_before_decoding(self):
        with pytest.raises(ImageDecodeError, match="declares 30000 by 30000"):
            detect_helipad(self._jpeg_declaring_30000_square())

    @pytest.mark.parametrize(
        "prefix,label",
        [
            (b"\xff\x01", "TEM"),
            (b"\xff\x00", "a stuffed zero"),
            (b"\xff\xd0", "RST0"),
            (b"\xff\xd8", "a second SOI"),
            (b"\xff\x01\xff\x00\xff\xd0", "all three in a row"),
        ],
    )
    def test_parameterless_markers_before_the_sof_do_not_defeat_the_guard(self, prefix, label):
        """The class the fill-byte fix did not cover."""
        payload = self._jpeg_declaring_30000_square(prefix=prefix)
        assert declared_dimensions(payload) == (30000, 30000), (
            f"{label} before the SOF defeated the header parser"
        )
        with pytest.raises(ImageDecodeError, match="declares 30000 by 30000"):
            detect_helipad(payload)

    @pytest.mark.parametrize(
        "marker,label",
        [(0xE0, "APP0"), (0xE1, "APP1"), (0xEF, "APP15"), (0xFE, "COM"), (0xDC, "DNL")],
    )
    @pytest.mark.parametrize("declared_length", [0, 1])
    def test_a_malformed_segment_length_does_not_defeat_the_guard(
        self, marker, declared_length, label
    ):
        """The third member of this bug class, and the widest."""
        segment = bytes([0xFF, marker]) + declared_length.to_bytes(2, "big")
        payload = self._jpeg_declaring_30000_square(prefix=segment)
        assert declared_dimensions(payload) == (30000, 30000), (
            f"a {label} segment declaring length {declared_length} defeated the parser"
        )
        with pytest.raises(ImageDecodeError, match="declares 30000 by 30000"):
            detect_helipad(payload)

    @pytest.mark.parametrize("fill_bytes", [1, 2, 5])
    def test_fill_bytes_before_the_sof_do_not_defeat_the_pre_decode_guard(self, fill_bytes):
        """Fill bytes are legal JPEG (T.81 B.1.1.2) and libjpeg skips them."""
        payload = self._jpeg_declaring_30000_square(fill_bytes=fill_bytes)
        assert declared_dimensions(payload) == (30000, 30000)
        with pytest.raises(ImageDecodeError, match="declares 30000 by 30000"):
            detect_helipad(payload)

    def test_a_png_whose_first_chunk_is_not_ihdr_is_not_read(self):
        """The header parser refuses to guess when the layout is not PNG's."""
        payload = bytearray(_png_declaring(64, 64))
        payload[12:16] = b"JUNK"
        assert declared_dimensions(bytes(payload)) is None

    def test_a_jpeg_with_no_frame_header_reads_as_unreadable(self):
        """The fall-through: the scan walks the whole file and finds no SOF."""
        payload = b"\xff\xd8" + b"\xff\xe0" + (4).to_bytes(2, "big") + b"\x00\x00" + b"\x11" * 40
        assert declared_dimensions(payload) is None

    def test_the_scan_resyncs_past_bytes_that_are_not_markers(self):
        """The byte-at-a-time resync, which the malformed-length fix relies on.
        """
        payload = self._jpeg_declaring_30000_square(prefix=b"\x00\x11\x22\x33")
        assert declared_dimensions(payload) == (30000, 30000)

    def test_a_decoder_level_failure_arrives_as_the_typed_error(self):
        """The `except cv2.error` arm."""
        settings = dataclasses.replace(DEFAULTS, max_decoded_pixels=2_000_000_000)
        with pytest.raises(ImageDecodeError, match="could not be decoded"):
            detect_helipad(_png_declaring(40000, 40000), settings)

    def test_the_post_decode_ceiling_catches_what_the_header_check_missed(self, monkeypatch):
        """The backstop, which nothing reached."""
        import app.detector as detector_module

        monkeypatch.setattr(detector_module, "declared_dimensions", lambda _bytes: None)
        payload = synthetic.encode_png(np.zeros((2000, 2000, 3), np.uint8))
        settings = dataclasses.replace(DEFAULTS, max_decoded_pixels=1_000_000)
        with pytest.raises(ImageDecodeError, match="decodes to 4000000 pixels"):
            detect_helipad(payload, settings)

    def test_an_image_that_decodes_to_too_many_pixels_is_rejected(self):
        # Small on the wire, enormous in memory: the byte ceiling cannot catch
        # this one, so the pixel ceiling has to.
        payload = synthetic.encode_png(np.zeros((7000, 7000, 3), np.uint8))
        assert len(payload) < DEFAULTS.max_upload_bytes
        # "declares", not "decodes to": this one is caught by the header, which
        # is the point - the two messages must stay distinguishable.
        with pytest.raises(ImageDecodeError, match="declares 7000 by 7000"):
            detect_helipad(payload)


class TestTunablesGovernTheOutcome:
    """One case per setting, each isolating the setting it names."""

    def test_confidence_threshold_flips_found(self):
        """Driven on a marker that does NOT score a perfect 1.0."""
        payload = synthetic.encode_png(synthetic.render_helipad(radius=18)[0])
        baseline = detect_helipad(payload)
        assert baseline.found
        assert baseline.confidence < 1.0, (
            "the fixture must score below the ceiling or no threshold can flip it"
        )
        strict = dataclasses.replace(
            DEFAULTS, confidence_threshold=min(1.0, baseline.confidence + 0.05)
        )
        assert not detect_helipad(payload, strict).found

    def test_upper_red_hue_band_is_required_for_wrapped_red(self):
        payload = synthetic.encode_png(
            synthetic.render_helipad(red_bgr=synthetic.WRAPPED_RED_BGR)[0]
        )
        assert detect_helipad(payload).found
        without_wrap = dataclasses.replace(DEFAULTS, upper_red_hue=(179, 179))
        assert not detect_helipad(payload, without_wrap).found

    def test_lower_red_hue_band_is_required_for_ordinary_red(self):
        payload = synthetic.encode_png(synthetic.render_helipad()[0])
        assert detect_helipad(payload).found
        # Ordinary red sits at hue 0, so the band has to be moved off it
        # entirely; collapsing it to (0, 0) still matches.
        moved_off_red = dataclasses.replace(DEFAULTS, lower_red_hue=(60, 70))
        assert not detect_helipad(payload, moved_off_red).found

    def test_red_saturation_floor_governs_which_reds_count(self):
        payload = synthetic.encode_png(synthetic.render_helipad()[0])
        assert detect_helipad(payload).found
        picky = dataclasses.replace(DEFAULTS, red_saturation_floor=254)
        assert not detect_helipad(payload, picky).found

    def test_red_value_floor_governs_dark_reds(self):
        payload = synthetic.encode_png(synthetic.render_helipad(red_bgr=(30, 30, 90))[0])
        permissive = dataclasses.replace(DEFAULTS, red_value_floor=40)
        assert detect_helipad(payload, permissive).found
        strict = dataclasses.replace(DEFAULTS, red_value_floor=200)
        assert not detect_helipad(payload, strict).found

    def test_white_value_floor_governs_which_whites_count(self):
        dim_white = (150, 152, 156)
        payload = synthetic.encode_png(synthetic.render_helipad(white_bgr=dim_white)[0])
        assert detect_helipad(payload).found
        strict = dataclasses.replace(DEFAULTS, white_value_floor=200)
        assert not detect_helipad(payload, strict).found

    def test_white_saturation_ceiling_separates_white_from_merely_bright(self):
        # A red disc ringed by saturated green. Bright, but not white: at the
        # default it is refused, and only raising the ceiling admits it.
        payload = synthetic.encode_png(synthetic.render_helipad_ringed_with_colour())
        assert not detect_helipad(payload).found
        anything_bright_counts = dataclasses.replace(DEFAULTS, white_saturation_ceiling=255)
        assert detect_helipad(payload, anything_bright_counts).found

    def test_minimum_area_rejects_a_small_marker(self):
        payload = synthetic.encode_png(synthetic.render_helipad(radius=30)[0])
        assert detect_helipad(payload).found
        coarse = dataclasses.replace(DEFAULTS, min_contour_area=100_000)
        assert not detect_helipad(payload, coarse).found

    def test_minimum_area_is_the_rule_at_the_small_end(self):
        """What refuses a small round red thing, now that shape cannot."""
        payload = synthetic.encode_png(synthetic.render_red_confetti())
        assert not detect_helipad(payload).found, "confetti must be refused as shipped"

        no_area_rule = dataclasses.replace(DEFAULTS, min_contour_area=1)
        lifted = detect_helipad(payload, no_area_rule)
        assert lifted.found, (
            "the area bound is what refuses confetti now; if this stops being "
            "true the comment on min_contour_area needs revisiting"
        )

    def test_minimum_area_admits_a_marker_only_when_low_enough(self):
        payload = synthetic.encode_png(synthetic.render_helipad(radius=22)[0])
        assert detect_helipad(payload).found
        raised = dataclasses.replace(DEFAULTS, min_contour_area=2_000)
        assert not detect_helipad(payload, raised).found

    def test_the_deviation_ceiling_governs_the_shape_rule(self):
        payload = synthetic.encode_png(synthetic.render_helipad()[0])
        assert detect_helipad(payload).found
        # Demanding a deviation no real rasterised marker can reach refuses it.
        strict = dataclasses.replace(
            DEFAULTS, ellipse_deviation_base=0.0, ellipse_deviation_raster_slack=0.001
        )
        assert not detect_helipad(payload, strict).found

    def test_the_raster_slack_is_what_carries_a_small_marker(self):
        """The 1/r term is not decoration; without it small markers are lost.
        """
        payload = synthetic.encode_png(synthetic.render_helipad(radius=22)[0])
        assert detect_helipad(payload).found
        # Same total budget a full-size marker gets, but with no size term.
        flat = dataclasses.replace(
            DEFAULTS, ellipse_deviation_base=0.010, ellipse_deviation_raster_slack=0.0
        )
        assert not detect_helipad(payload, flat).found

    def test_elongation_alone_refuses_a_stretched_marker(self):
        """The rule that roundness used to provide implicitly."""
        import cv2

        image, _ = synthetic.render_helipad(radius=120)
        height, width = image.shape[:2]
        stretched = cv2.resize(image, (int(width * 2.4), height), interpolation=cv2.INTER_LINEAR)
        detection = detect_helipad(synthetic.encode_png(stretched))
        assert not detection.found
        assert detection.scores["elongation"] > DEFAULTS.max_elongation, (
            "the fixture must be stretched past the bound the test is about"
        )
        assert not detection.scores["elongation_ok"]

    def test_a_marker_seen_from_an_angle_is_still_found(self):
        """The reason the shape measure changed at all."""
        import cv2

        image, _ = synthetic.render_helipad(radius=120)
        height, width = image.shape[:2]
        for degrees in (30, 45, 55):
            squashed = cv2.resize(
                image,
                (width, max(1, int(height * math.cos(math.radians(degrees))))),
                interpolation=cv2.INTER_AREA,
            )
            detection = detect_helipad(synthetic.encode_png(squashed))
            assert detection.found, (
                f"a marker seen {degrees} degrees off vertical was refused: "
                f"{detection.confidence} {detection.scores}"
            )

    def test_ring_floor_weight_is_what_refuses_a_marker_with_no_white(self):
        payload = synthetic.encode_png(synthetic.render_red_disc_without_white())
        assert not detect_helipad(payload).found
        # Give the ring no say at all and the same red disc is accepted, which
        # is exactly what the floor exists to prevent.
        no_colour_rule = dataclasses.replace(DEFAULTS, ring_floor_weight=1.0)
        assert detect_helipad(payload, no_colour_rule).found

    def test_white_ring_target_governs_how_much_rim_is_enough(self):
        payload = synthetic.encode_png(synthetic.render_helipad()[0])
        assert detect_helipad(payload).found
        partial, _ = synthetic.render_helipad_with_partial_rim(coverage=0.4)
        partial_payload = synthetic.encode_png(partial)
        shipped = detect_helipad(partial_payload)
        lenient = detect_helipad(partial_payload, dataclasses.replace(DEFAULTS, white_ring_target=0.3))
        assert lenient.confidence > shipped.confidence
        assert shipped.scores["ring_score"] < 1.0

    @pytest.mark.parametrize("radius", [22, 40, 70, 120])
    @pytest.mark.parametrize("multiple", [1.02, 1.05, 1.10])
    def test_a_narrow_ring_search_still_samples_the_annulus(self, radius, multiple):
        """No constant floor can make this safe, so the step is clamped."""
        payload = synthetic.encode_png(synthetic.render_helipad(radius=radius)[0])
        settings = dataclasses.replace(DEFAULTS, ring_search_multiple=multiple)
        detection = detect_helipad(payload, settings)
        assert detection.found, (
            f"a radius-{radius} marker was refused at multiple {multiple} with "
            f"ring_score {detection.scores.get('ring_score')}: the ring scan "
            "may have taken no samples at all"
        )

    def test_where_a_narrow_ring_search_still_gives_up(self):
        """The limit the clamp did not remove, bounded rather than sampled."""
        worst_multiple, worst_radius = 1.0, None
        for radius in (13, 14, 15, 20, 28, 32, 36, 124, 136, 138, 236):
            payload = synthetic.encode_png(synthetic.render_helipad(radius=radius)[0])

            def found_at(multiple):
                settings = dataclasses.replace(DEFAULTS, ring_search_multiple=multiple)
                return detect_helipad(payload, settings).found

            assert found_at(DEFAULTS.ring_search_multiple), (
                f"a radius-{radius} marker is refused at the shipped default"
            )
            low, high = 1.0000001, 1.06
            assert found_at(high), f"a radius-{radius} marker is refused at {high}"
            for _ in range(22):
                middle = (low + high) / 2.0
                if found_at(middle):
                    high = middle
                else:
                    low = middle
            if high > worst_multiple:
                worst_multiple, worst_radius = high, radius

        assert worst_multiple < 1.05, (
            f"a radius-{worst_radius} marker now needs multiple {worst_multiple:.5f}, "
            "past the 1.04811 the sweep recorded: the cliff has worsened and the "
            "documented limit needs re-measuring rather than this bar being raised"
        )

    def test_the_small_end_is_governed_by_area_not_by_the_ring_search(self):
        """Where the small-marker limit now lives."""
        payload = synthetic.encode_png(synthetic.render_helipad(radius=12)[0])
        for multiple in (1.25, 1.30):
            settings = dataclasses.replace(DEFAULTS, ring_search_multiple=multiple)
            found_at_multiple = detect_helipad(payload, settings).found
            raised_area = dataclasses.replace(settings, min_contour_area=2_000)
            assert not detect_helipad(payload, raised_area).found, (
                f"the area bound no longer refuses a radius-12 marker at {multiple}"
            )
            assert found_at_multiple, (
                f"a radius-12 marker was refused at multiple {multiple} even with the "
                "shipped area bound; the ring search may have stopped reaching it"
            )

    @pytest.mark.parametrize("multiple", [1.0000001, 1.001, 1.25, 3.0])
    def test_the_ring_scan_stays_bounded_at_any_valid_multiple(self, multiple):
        """The clamp must not buy coverage with an unbounded loop."""
        import app.detector as detector_module

        samples = []
        original = detector_module._ring_white_ratio

        def counting(*args, **kwargs):
            samples.append(1)
            return original(*args, **kwargs)

        detector_module._ring_white_ratio = counting
        try:
            for radius in (22, 120, 300):
                payload = synthetic.encode_png(synthetic.render_helipad(radius=radius)[0])
                detect_helipad(
                    payload, dataclasses.replace(DEFAULTS, ring_search_multiple=multiple)
                )
        finally:
            detector_module._ring_white_ratio = original

        assert samples, "the ring scan took no samples at all"
        assert len(samples) <= 400, (
            f"the ring scan took {len(samples)} samples at multiple {multiple}: "
            "the step may now shrink without bound"
        )

    def test_a_very_wide_ring_search_samples_off_the_frame(self):
        """Why `if inside == 0` stays."""
        payload = synthetic.encode_png(synthetic.render_helipad(radius=120)[0])
        wide = dataclasses.replace(DEFAULTS, ring_search_multiple=50.0)
        # The verdict is not the point - surviving the off-frame sampling is.
        assert detect_helipad(payload, wide) is not None

    def test_ring_search_reach_bounds_how_far_the_box_may_grow(self):
        """The measured trade-off, pinned in both directions."""
        thick, thick_ground = synthetic.render_helipad(red_fraction=0.62)
        thick_payload = synthetic.encode_png(thick)
        pad, pad_ground = _marker_on_white_pad(340)
        pad_payload = synthetic.encode_png(pad)

        assert _iou(pad_ground, detect_helipad(pad_payload)) >= MIN_IOU
        assert _iou(thick_ground, detect_helipad(thick_payload)) < MIN_IOU

        wide = dataclasses.replace(DEFAULTS, ring_search_multiple=1.8)
        assert _iou(thick_ground, detect_helipad(thick_payload, wide)) >= 0.9
        assert _iou(pad_ground, detect_helipad(pad_payload, wide)) < MIN_IOU

    def test_max_decoded_pixels_governs_the_memory_ceiling(self):
        payload = synthetic.encode_png(synthetic.render_helipad()[0])
        assert detect_helipad(payload).found
        tiny = dataclasses.replace(DEFAULTS, max_decoded_pixels=1_000)
        with pytest.raises(ImageDecodeError, match="declares 480 by 480"):
            detect_helipad(payload, tiny)

class TestEveryMarkerInTheFrameIsReported:
    """One detection per marker, not just the best one."""

    @pytest.mark.parametrize(
        "label, markers",
        [
            ("two", [((220, 220), 100), ((660, 260), 70)]),
            ("three", [((200, 200), 90), ((650, 250), 60), ((300, 680), 110)]),
            (
                "four",
                [((200, 200), 90), ((650, 250), 60), ((300, 680), 110), ((700, 700), 75)],
            ),
        ],
    )
    def test_every_whole_marker_is_found_with_a_box_that_overlaps_its_own(
        self, label, markers
    ):
        image, grounds = synthetic.render_helipads(markers)
        group = detect_helipad_group(synthetic.encode_png(image))

        assert len(group.found) == len(grounds), (
            f"{label}: expected {len(grounds)} detections, got "
            f"{[(round(d.confidence, 4), d.box) for d in group.found]}"
        )
        # Each ground-truth marker is matched by exactly one reported box.
        for ground in grounds:
            overlapping = [
                detection
                for detection in group.found
                if _iou(ground, detection) >= MIN_IOU
            ]
            assert len(overlapping) == 1, (
                f"{label}: marker {ground.as_tuple()} matched {len(overlapping)} "
                f"boxes, expected exactly one"
            )

    def test_detections_are_ranked_strongest_first(self):
        """Radii chosen so the three markers actually score differently."""
        image, _grounds = synthetic.render_helipads(
            [((200, 200), 110), ((650, 220), 28), ((300, 680), 18)]
        )
        group = detect_helipad_group(synthetic.encode_png(image))
        confidences = [detection.confidence for detection in group.found]
        assert len(set(confidences)) == len(confidences), (
            "the fixture no longer separates its markers by confidence, so this "
            f"check cannot see an ordering change: {confidences}"
        )
        assert confidences == sorted(confidences, reverse=True), confidences

    def test_the_best_answer_is_one_of_the_reported_detections(self):
        """The two halves of the answer describe the same image."""
        image, _grounds = synthetic.render_helipads(
            [((220, 220), 100), ((660, 260), 70), ((320, 690), 85)]
        )
        group = detect_helipad_group(synthetic.encode_png(image))
        assert group.best.found
        assert group.best.box in [detection.box for detection in group.found]

    def test_a_frame_with_one_marker_reports_exactly_one(self):
        """The single-marker case is not a special case; it is n=1."""
        image, ground = synthetic.render_helipad()
        group = detect_helipad_group(synthetic.encode_png(image))
        assert len(group.found) == 1
        assert _iou(ground, group.found[0]) >= MIN_IOU

    def test_a_frame_with_no_marker_reports_nothing_found(self):
        group = detect_helipad_group(
            synthetic.encode_png(synthetic.render_red_disc_without_white())
        )
        assert group.found == []
        assert group.best.found is False

    def test_negatives_beside_a_real_marker_are_not_reported(self):
        """A marker sharing the frame with refusable red shapes."""
        image, grounds = synthetic.render_helipads([((220, 220), 100)])
        bar = synthetic.render_red_bar(size=(900, 900))
        # Paste the bar's red pixels into the lower half, clear of the marker.
        image[560:760, 200:700] = bar[140:340, :500]
        group = detect_helipad_group(synthetic.encode_png(image))
        assert len(group.found) == len(grounds), (
            f"a refusable shape was reported alongside the marker: "
            f"{[(round(d.confidence, 4), d.box) for d in group.found]}"
        )

    def test_detect_helipad_still_answers_exactly_as_before(self):
        """The original entry point is unchanged, including on a busy frame."""
        image, _grounds = synthetic.render_helipads(
            [((200, 200), 110), ((650, 250), 45), ((300, 680), 70)]
        )
        data = synthetic.encode_png(image)
        assert detect_helipad(data).as_dict() == detect_helipad_group(data).best.as_dict()

