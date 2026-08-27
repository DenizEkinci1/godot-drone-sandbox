"""Unit gate for the YOLOv8 detection backend.

Real inference throughout, on the ultralytics package's own bundled sample
image (bus.jpg - a bus and several people, ships with the ultralytics wheel
itself so this needs no fixture of its own and no network access beyond what
installing the package already required). Nothing here is mocked: a stub
model or a hand-built Results object could not prove ultralytics.YOLO's
actual output shape is what this module assumes it is.

target_class_name defaults to "helipad", which the stock pretrained model has
never seen - every "found" case in this file therefore configures a real COCO
class (a bus or a person) as the target, so the match-and-summarize logic is
proven positive at least once, not only in its always-false default shape.
"""

from __future__ import annotations

import os

import pytest

import ultralytics

from app.detector import ImageDecodeError
from app.yolo_detector import (
    DetectedObject,
    ModelLoadError,
    YoloDetectorSettings,
    detect_objects,
    load_model,
)

BUS_JPG = os.path.join(os.path.dirname(ultralytics.__file__), "assets", "bus.jpg")


@pytest.fixture(scope="module")
def bus_bytes() -> bytes:
    with open(BUS_JPG, "rb") as handle:
        return handle.read()


def test_settings_reject_an_out_of_range_confidence_threshold():
    with pytest.raises(ValueError, match="confidence_threshold"):
        YoloDetectorSettings(confidence_threshold=1.5)


def test_settings_reject_a_negative_confidence_threshold():
    with pytest.raises(ValueError, match="confidence_threshold"):
        YoloDetectorSettings(confidence_threshold=-0.1)


def test_settings_reject_an_empty_model_path():
    with pytest.raises(ValueError, match="model_path"):
        YoloDetectorSettings(model_path="   ")


def test_settings_reject_an_empty_target_class_name():
    with pytest.raises(ValueError, match="target_class_name"):
        YoloDetectorSettings(target_class_name="")


def test_settings_reject_a_non_positive_upload_bound():
    with pytest.raises(ValueError, match="max_upload_bytes"):
        YoloDetectorSettings(max_upload_bytes=0)


def test_settings_reject_a_non_positive_pixel_bound():
    with pytest.raises(ValueError, match="max_decoded_pixels"):
        YoloDetectorSettings(max_decoded_pixels=-1)


def test_a_bad_model_path_raises_model_load_error_not_something_else(bus_bytes):
    settings = YoloDetectorSettings(model_path="/nonexistent/path/model.pt")
    with pytest.raises(ModelLoadError, match="nonexistent"):
        detect_objects(bus_bytes, settings)


def test_the_model_is_cached_across_calls_with_the_same_path():
    settings = YoloDetectorSettings()
    first = load_model(settings)
    second = load_model(settings)
    assert first is second, "a second call with the same model_path must reuse the loaded model"


def test_real_inference_on_a_real_photo_finds_real_objects(bus_bytes):
    settings = YoloDetectorSettings()
    result = detect_objects(bus_bytes, settings)
    class_names = {item.class_name for item in result.detections}
    assert "bus" in class_names
    assert "person" in class_names
    assert all(0.0 <= item.confidence <= 1.0 for item in result.detections)
    assert all(item.box.width > 0 and item.box.height > 0 for item in result.detections)


def test_the_stock_model_never_reports_the_default_helipad_target(bus_bytes):
    settings = YoloDetectorSettings()  # target_class_name defaults to "helipad"
    result = detect_objects(bus_bytes, settings)
    assert result.found is False
    assert result.box is None
    assert result.confidence == 0.0
    # The absence of a match is not the absence of detections: this is what
    # makes the stock model useful before any fine-tuning happens at all.
    assert len(result.detections) > 0


def test_a_real_target_class_match_is_summarized_into_found_box_confidence(bus_bytes):
    settings = YoloDetectorSettings(target_class_name="bus")
    result = detect_objects(bus_bytes, settings)
    assert result.found is True
    assert result.box is not None
    assert result.box.width > 0 and result.box.height > 0
    assert 0.0 < result.confidence <= 1.0
    bus_items = [item for item in result.detections if item.class_name == "bus"]
    assert bus_items, "expected at least one bus detection to summarize"
    best = max(bus_items, key=lambda item: item.confidence)
    assert result.confidence == pytest.approx(best.confidence)
    assert (result.box.x, result.box.y, result.box.width, result.box.height) == (
        best.box.x, best.box.y, best.box.width, best.box.height,
    )


def test_the_strongest_match_wins_when_multiple_target_class_instances_exist(bus_bytes):
    # bus.jpg has several real "person" detections at different confidences;
    # the summary must pick the strongest one, not merely the first one found.
    settings = YoloDetectorSettings(target_class_name="person")
    result = detect_objects(bus_bytes, settings)
    assert result.found is True
    person_items = [item for item in result.detections if item.class_name == "person"]
    assert len(person_items) > 1, "this test needs more than one person detection to be meaningful"
    strongest = max(person_items, key=lambda item: item.confidence)
    assert result.confidence == pytest.approx(strongest.confidence)


def test_detect_objects_raises_image_decode_error_for_bytes_that_are_not_an_image():
    settings = YoloDetectorSettings()
    with pytest.raises(ImageDecodeError):
        detect_objects(b"this is not an image", settings)


def test_detect_objects_raises_image_decode_error_for_an_empty_upload():
    settings = YoloDetectorSettings()
    with pytest.raises(ImageDecodeError, match="empty"):
        detect_objects(b"", settings)


def test_detected_object_as_dict_matches_bounding_box_as_dict_shape():
    from app.detector import BoundingBox

    item = DetectedObject(class_name="bus", confidence=0.87285, box=BoundingBox(1, 2, 3, 4))
    payload = item.as_dict()
    assert payload == {
        "class_name": "bus",
        "confidence": 0.8729,
        "box": {"x": 1, "y": 2, "width": 3, "height": 4},
    }
