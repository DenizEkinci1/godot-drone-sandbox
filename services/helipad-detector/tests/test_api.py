"""HTTP tests: the response shape, the 400 paths, and that the endpoint gives
the same answer as calling the detector directly on the same bytes.
"""

from __future__ import annotations

import asyncio
import struct
import zlib

import numpy as np
import pytest

from app.detector import DetectorSettings, detect_helipad
from app.main import SETTINGS, _read_body_bounded
from tests import synthetic


def _post(client, data: bytes, filename: str = "upload.png", content_type: str = "image/png"):
    return client.post("/detect", files={"file": (filename, data, content_type)})


def test_a_real_marker_matches_the_detector_called_directly(client):
    payload = synthetic.encode_png(synthetic.render_helipad()[0])
    expected = detect_helipad(payload, SETTINGS).as_dict()

    response = _post(client, payload)

    assert response.status_code == 200
    body = response.json()
    assert body["found"] == expected["found"]
    assert body["box"] == expected["box"]
    assert body["confidence"] == expected["confidence"]


def test_the_classical_response_carries_exactly_its_authorized_fields(client):
    """found/box/confidence plus detections, and nothing else."""
    payload = synthetic.encode_png(synthetic.render_helipad()[0])
    response = _post(client, payload)
    assert response.status_code == 200
    body = response.json()
    assert set(body) == {"found", "box", "confidence", "detections", "target_class_name"}
    assert "box_is_red_core" not in body
    # The service says which class it treats as the landing target, so a client
    # filtering on it never has to guess what this deployment was aimed at.
    assert body["target_class_name"] == "helipad"


def test_the_classical_backend_reports_every_marker_in_the_frame(client):
    """Four whole markers in one frame come back as four detections."""
    image, grounds = synthetic.render_helipads(
        [((200, 200), 90), ((650, 250), 60), ((300, 680), 110), ((700, 700), 75)]
    )
    response = _post(client, synthetic.encode_png(image))
    assert response.status_code == 200
    body = response.json()
    assert body["found"] is True
    assert len(body["detections"]) == len(grounds), (
        f"expected one detection per marker, got {body['detections']}"
    )
    assert all(item["class_name"] == "helipad" for item in body["detections"])
    assert body["box"] in [item["box"] for item in body["detections"]]


def test_the_live_response_ranks_detections_strongest_first(client):
    """Radii measured to separate: 110 -> 1.000000, 28 -> 0.979140, 18 ->
    0.829120.
    """
    image, _grounds = synthetic.render_helipads(
        [((200, 200), 110), ((650, 220), 28), ((300, 680), 18)]
    )
    response = _post(client, synthetic.encode_png(image))
    assert response.status_code == 200
    confidences = [item["confidence"] for item in response.json()["detections"]]
    assert len(set(confidences)) == len(confidences), (
        f"the fixture no longer separates its markers by confidence: {confidences}"
    )
    assert confidences == sorted(confidences, reverse=True), confidences


def test_a_frame_with_no_marker_reports_an_empty_detection_list(client):
    """Present and empty, not absent."""
    payload = synthetic.encode_png(synthetic.render_red_disc_without_white())
    response = _post(client, payload)
    assert response.status_code == 200
    body = response.json()
    assert body["found"] is False
    assert body["detections"] == []


def test_a_negative_image_reports_not_found_with_a_null_box(client):
    payload = synthetic.encode_png(synthetic.render_red_disc_without_white())
    response = _post(client, payload)
    assert response.status_code == 200
    body = response.json()
    assert body["found"] is False
    assert body["box"] is None


def test_a_jpeg_upload_is_also_accepted(client):
    payload = synthetic.encode_jpeg(synthetic.render_helipad()[0])
    response = _post(client, payload, filename="upload.jpg", content_type="image/jpeg")
    assert response.status_code == 200
    assert response.json()["found"] is True


def test_an_empty_upload_is_rejected_not_reported_as_absent(client):
    """A broken upload must never look like a completed 'nothing found' answer.
    """
    response = _post(client, b"")
    assert response.status_code == 400
    assert "empty" in response.json()["detail"]


def test_undecodable_bytes_are_rejected_with_400(client):
    response = _post(client, b"this is not an image, it is prose")
    assert response.status_code == 400
    assert "not a PNG or JPEG" in response.json()["detail"]


def test_an_unsupported_content_type_is_rejected_before_any_decoding(client):
    response = _post(client, b"hello world", filename="notes.txt", content_type="text/plain")
    assert response.status_code == 400
    assert "content type" in response.json()["detail"]


def test_a_request_with_no_content_type_header_at_all_is_a_clean_400(client):
    """A request with no content type gets a 400, not a server error."""
    response = client.post("/detect", content=b"hello world")
    assert response.status_code == 400
    assert "multipart/form-data" in response.json()["detail"]


def test_a_generic_content_type_falls_back_to_byte_level_detection(client):
    """A generic or absent content type is not the same as an unsupported one.
    """
    payload = synthetic.encode_png(synthetic.render_helipad()[0])

    response = client.post("/detect", files={"file": ("upload", payload, None)})
    assert response.status_code == 200
    assert response.json()["found"] is True

    response = client.post(
        "/detect", files={"file": ("upload.png", payload, "application/octet-stream")}
    )
    assert response.status_code == 200
    assert response.json()["found"] is True


def test_a_jpeg_upload_declared_with_the_non_standard_jpg_alias_is_accepted(client):
    """image/jpg is in the accepted set but was never exercised."""
    payload = synthetic.encode_jpeg(synthetic.render_helipad()[0])
    response = client.post("/detect", files={"file": ("upload.jpg", payload, "image/jpg")})
    assert response.status_code == 200
    assert response.json()["found"] is True


def test_content_type_matching_ignores_case_and_parameters(client):
    """A media type is case-insensitive by definition (RFC 6838 4.2), and a
    Content-Type header may carry parameters after the type (RFC 2045 5.1).
    Comparing the raw header string rejected IMAGE/PNG and anything with a
    trailing parameter - not because the format was wrong, but because the
    comparison had not normalized what it was comparing against.
    """
    payload = synthetic.encode_png(synthetic.render_helipad()[0])
    for content_type in (
        "IMAGE/PNG",
        "Image/Png",
        "image/png; charset=binary",
        "image/png ",
        "APPLICATION/OCTET-STREAM",
    ):
        response = client.post("/detect", files={"file": ("upload.png", payload, content_type)})
        assert response.status_code == 200, (
            f"content type {content_type!r} was rejected but should normalize to an accepted one"
        )
        assert response.json()["found"] is True


def test_an_oversized_upload_is_rejected_with_400_not_500(client):
    oversized = b"\x89PNG\r\n\x1a\n" + b"\x00" * SETTINGS.max_upload_bytes
    assert len(oversized) > SETTINGS.max_upload_bytes
    response = _post(client, oversized)
    assert response.status_code == 400
    assert "byte limit" in response.json()["detail"]


def _real_png_padded_to(target_bytes: int) -> bytes:
    """A genuinely valid, decodable PNG at close to an exact byte length."""
    image, _ = synthetic.render_helipad(size=(1600, 1600), centre=(800, 800), radius=700)
    import cv2

    ok, buffer = cv2.imencode(".png", image, [cv2.IMWRITE_PNG_COMPRESSION, 0])
    assert ok
    data = bytearray(buffer.tobytes())
    assert len(data) < target_bytes, "base render is not small enough to pad up from"
    pad_len = target_bytes - len(data) - 12
    chunk_type = b"meXt"
    chunk_data = np.random.default_rng(0).integers(0, 256, pad_len, dtype=np.uint8).tobytes()
    crc = zlib.crc32(chunk_type + chunk_data) & 0xFFFFFFFF
    chunk = struct.pack(">I", pad_len) + chunk_type + chunk_data + struct.pack(">I", crc)
    insert_at = len(data) - 12  # right before the IEND chunk
    data = data[:insert_at] + chunk + data[insert_at:]
    return bytes(data)


def test_a_file_right_at_the_byte_ceiling_is_not_falsely_rejected(client):
    """Multipart framing must not count against the file's own size limit."""
    payload = _real_png_padded_to(SETTINGS.max_upload_bytes)
    assert len(payload) == SETTINGS.max_upload_bytes
    response = _post(client, payload)
    assert response.status_code == 200, (
        f"a file at exactly the documented ceiling was rejected: {response.json()}"
    )
    assert response.json()["found"] is True


def test_a_header_heavy_part_still_does_not_falsely_reject_a_near_ceiling_file(client):
    """The first margin (8 KiB) was itself defeated by overhead, not content.
    """
    payload = _real_png_padded_to(SETTINGS.max_upload_bytes - 100)
    boundary = b"----margintest"
    extra_headers = b"".join(
        f"X-Custom-Header-{i}: {'z' * 3000}\r\n".encode() for i in range(6)
    )
    prefix = (
        b"--" + boundary + b'\r\nContent-Disposition: form-data; name="file"; '
        b'filename="x.png"\r\nContent-Type: image/png\r\n' + extra_headers + b"\r\n"
    )
    body = prefix + payload + b"\r\n--" + boundary + b"--\r\n"
    response = client.post(
        "/detect",
        content=body,
        headers={"content-type": f"multipart/form-data; boundary={boundary.decode()}"},
    )
    assert response.status_code == 200, (
        f"a near-ceiling file was rejected because of header overhead, not content: {response.json()}"
    )
    assert response.json()["found"] is True


@pytest.mark.parametrize(
    "label,content_type,body",
    [
        (
            "empty boundary value",
            "multipart/form-data; boundary=",
            b"--\r\n\r\n--\r\n",
        ),
        (
            "delimiter lines that do not match the declared boundary",
            "multipart/form-data; boundary=realboundary",
            b'--realboundary\r\nContent-Disposition: form-data; name="file"; '
            b'filename="x.png"\r\nContent-Type: image/png\r\n\r\nDATA\r\n--WRONGboundary--\r\n',
        ),
        (
            "a malformed quoted boundary",
            'multipart/form-data; boundary="unterminated',
            b"--x\r\n\r\n",
        ),
    ],
)
def test_a_malformed_multipart_body_is_a_clean_400_not_a_500(client, label, content_type, body):
    """python_multipart's own parser raises outside Starlette's exception type.
    """
    response = client.post("/detect", content=body, headers={"content-type": content_type})
    assert response.status_code == 400, f"{label}: got {response.status_code}, not a clean 400"


def test_extra_form_fields_are_rejected_not_silently_ignored(client):
    """A different gap than the margin, found while investigating it."""
    import cv2

    image, _ = synthetic.render_helipad(size=(400, 400), centre=(200, 200), radius=150)
    ok, small_png = cv2.imencode(".png", image)
    assert ok
    boundary = b"----smalldecoy"
    decoys = b"".join(
        b"--" + boundary + b'\r\nContent-Disposition: form-data; name="decoy%d"\r\n\r\n' % i
        + b"x" * 100 + b"\r\n"
        for i in range(20)
    )
    file_part = (
        b"--" + boundary + b'\r\nContent-Disposition: form-data; name="file"; '
        b'filename="x.png"\r\nContent-Type: image/png\r\n\r\n' + small_png.tobytes() + b"\r\n"
    )
    body = decoys + file_part + b"--" + boundary + b"--\r\n"

    response = client.post(
        "/detect", content=body,
        headers={"content-type": f"multipart/form-data; boundary={boundary.decode()}"},
    )
    assert response.status_code == 400, (
        f"a request with fields outside the contract was accepted rather than rejected: {response.status_code}"
    )


def test_a_jpeg_header_declaring_a_huge_image_is_refused_before_decoding(client):
    """The pre-decode pixel guard still applies end to end, through the HTTP
    layer.
    """
    import cv2

    ok, buffer = cv2.imencode(".jpg", synthetic.render_helipad(radius=40)[0])
    assert ok
    raw = bytearray(buffer.tobytes())
    index = 2
    while index + 9 < len(raw):
        if raw[index] != 0xFF:
            index += 1
            continue
        marker = raw[index + 1]
        if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
            raw[index + 5 : index + 7] = (30000).to_bytes(2, "big")
            raw[index + 7 : index + 9] = (30000).to_bytes(2, "big")
            break
        index += 2 + int.from_bytes(raw[index + 2 : index + 4], "big")
    response = _post(client, bytes(raw), filename="upload.jpg", content_type="image/jpeg")
    assert response.status_code == 400
    assert "declares 30000 by 30000" in response.json()["detail"]


class _EndlessRequest:
    """A Request stand-in whose body stream never ends, one chunk per read."""

    _CHUNK_BYTES = 64 * 1024

    def __init__(self) -> None:
        self.chunks_yielded = 0

    async def stream(self):
        while True:
            self.chunks_yielded += 1
            yield b"\x00" * self._CHUNK_BYTES


def test_the_bounded_reader_stops_once_the_ceiling_is_crossed():
    """Bounds memory even against an endless stream."""
    request = _EndlessRequest()
    limit = DetectorSettings().max_upload_bytes

    data = asyncio.run(_read_body_bounded(request, limit))

    assert len(data) > limit, "must read past the ceiling so the caller can detect it"
    assert len(data) < limit * 1.05, "must not read dramatically more than the ceiling"
    assert request.chunks_yielded < 10_000, "must not keep reading an endless stream indefinitely"


def test_openapi_still_documents_the_multipart_file_upload(client):
    """The handler reads a raw Request, so the upload is declared by hand in
    openapi_extra. Without it, /docs has no field to attach a file to.
    """
    spec = client.get("/openapi.json").json()
    request_body = spec["paths"]["/detect"]["post"]["requestBody"]
    schema = request_body["content"]["multipart/form-data"]["schema"]
    assert request_body["required"] is True
    assert schema["required"] == ["file"]
    assert schema["title"] == "Body_detect_detect_post"
    assert schema["properties"]["file"] == {
        "type": "string",
        "contentMediaType": "application/octet-stream",
        "title": "File",
    }



@pytest.fixture()
def yolo_app_module(monkeypatch):
    """Reloads app.main with DETECTOR_BACKEND=yolo, then reloads it back to the
    default afterward so later tests in this file see classical mode again
    regardless of test order.
    """
    import importlib

    import app.main as main_module

    monkeypatch.setenv("DETECTOR_BACKEND", "yolo")
    reloaded = importlib.reload(main_module)
    try:
        yield reloaded
    finally:
        monkeypatch.delenv("DETECTOR_BACKEND", raising=False)
        importlib.reload(main_module)


def test_yolo_backend_is_not_active_by_default(client):
    from app.main import _YOLO_SETTINGS

    assert _YOLO_SETTINGS is None


def test_yolo_mode_response_carries_a_populated_detections_field(yolo_app_module):
    from fastapi.testclient import TestClient

    import ultralytics
    import os as os_module

    bus_path = os_module.path.join(
        os_module.path.dirname(ultralytics.__file__), "assets", "bus.jpg"
    )
    with open(bus_path, "rb") as handle:
        payload = handle.read()

    client = TestClient(yolo_app_module.app)
    response = _post(client, payload, filename="bus.jpg", content_type="image/jpeg")

    assert response.status_code == 200
    body = response.json()
    assert "detections" in body
    assert len(body["detections"]) > 0
    class_names = {item["class_name"] for item in body["detections"]}
    assert "bus" in class_names
    assert "person" in class_names
    # The default target_class_name is "helipad", which the stock model has
    # never seen - found must stay false even though detections is populated.
    assert body["found"] is False
    assert body["box"] is None


def test_yolo_mode_still_rejects_malformed_uploads_the_same_way(yolo_app_module):
    from fastapi.testclient import TestClient

    client = TestClient(yolo_app_module.app)
    response = _post(client, b"", filename="empty.png")
    assert response.status_code == 400
    assert "empty" in response.json()["detail"]


def test_a_misconfigured_yolo_model_path_fails_the_app_to_construct(monkeypatch):
    import importlib

    import app.main as main_module

    monkeypatch.setenv("DETECTOR_BACKEND", "yolo")
    monkeypatch.setenv("YOLO_MODEL_PATH", "/nonexistent/path/model.pt")
    try:
        with pytest.raises(Exception, match="nonexistent"):
            importlib.reload(main_module)
    finally:
        monkeypatch.delenv("DETECTOR_BACKEND", raising=False)
        monkeypatch.delenv("YOLO_MODEL_PATH", raising=False)
        importlib.reload(main_module)


def test_yolo_settings_environment_overrides_reach_the_running_app(monkeypatch):
    import importlib

    import app.main as main_module

    monkeypatch.setenv("DETECTOR_BACKEND", "yolo")
    monkeypatch.setenv("YOLO_TARGET_CLASS_NAME", "bus")
    monkeypatch.setenv("YOLO_CONFIDENCE_THRESHOLD", "0.6")
    try:
        reloaded = importlib.reload(main_module)
        assert reloaded._YOLO_SETTINGS.target_class_name == "bus"
        assert reloaded._YOLO_SETTINGS.confidence_threshold == 0.6
    finally:
        monkeypatch.delenv("DETECTOR_BACKEND", raising=False)
        monkeypatch.delenv("YOLO_TARGET_CLASS_NAME", raising=False)
        monkeypatch.delenv("YOLO_CONFIDENCE_THRESHOLD", raising=False)
        importlib.reload(main_module)


def test_every_response_declares_the_landing_target(client):
    """Present on a hit and on a miss, and on a rejected image's sibling."""
    hit = _post(client, synthetic.encode_png(synthetic.render_helipad()[0]))
    miss = _post(client, synthetic.encode_png(synthetic.render_red_disc_without_white()))
    assert hit.json()["target_class_name"] == "helipad"
    assert miss.json()["target_class_name"] == "helipad"


def test_a_padded_target_class_is_normalised_not_carried_through():
    """A padded setting must not become a target that can never be found."""
    from app.yolo_detector import YoloDetectorSettings

    for raw in ("bus ", " bus", "  bus  ", "\tbus\n"):
        settings = YoloDetectorSettings(target_class_name=raw)
        assert settings.target_class_name == "bus", repr(raw)
    # The field beside it, for the same reason: load_model uses model_path as
    # both the cache key and the path handed to YOLO().
    assert YoloDetectorSettings(model_path=" yolov8n.pt ").model_path == "yolov8n.pt"
    # A whitespace-only name is still refused, not normalised to empty.
    with pytest.raises(ValueError, match="target_class_name must not be empty"):
        YoloDetectorSettings(target_class_name="   ")


def test_a_padded_target_class_is_declared_stripped_on_the_wire(monkeypatch):
    """The normalisation has to reach the response, not just the dataclass."""
    from app import main as main_module
    from app.yolo_detector import YoloDetectorSettings

    monkeypatch.setattr(
        main_module, "_YOLO_SETTINGS", YoloDetectorSettings(target_class_name="  bus  ")
    )
    monkeypatch.setattr(
        main_module, "detect_objects",
        lambda _data, _settings: type("R", (), {"as_dict": lambda self: {
            "found": True,
            "box": {"x": 1, "y": 2, "width": 3, "height": 4},
            "confidence": 0.9,
            "detections": [{"class_name": "bus", "confidence": 0.9,
                            "box": {"x": 1, "y": 2, "width": 3, "height": 4}}],
        }})(),
    )
    from fastapi.testclient import TestClient

    with TestClient(main_module.app) as configured:
        response = _post(configured, synthetic.encode_png(synthetic.render_helipad()[0]))
    body = response.json()
    assert body["target_class_name"] == "bus"
    # What the client filters on matches the class it was given.
    assert body["detections"][0]["class_name"] == body["target_class_name"]


def test_a_target_the_model_cannot_report_is_refused_at_startup():
    """"Either it works or it is refused" has to hold for a typo too."""
    from app.yolo_detector import (
        ModelLoadError,
        YoloDetectorSettings,
        assert_target_in_vocabulary,
    )

    class Model:
        names = {0: "person", 1: "bicycle", 2: "bus"}

    assert_target_in_vocabulary(Model(), YoloDetectorSettings(target_class_name="bus"))
    for wrong in ("buss", "Bus", "fire_hydrant"):
        with pytest.raises(ModelLoadError, match="could never be found"):
            assert_target_in_vocabulary(
                Model(), YoloDetectorSettings(target_class_name=wrong)
            )
    # A list-shaped vocabulary is the other ultralytics shape.
    class ListModel:
        names = ["person", "bicycle", "bus"]

    assert_target_in_vocabulary(ListModel(), YoloDetectorSettings(target_class_name="bus"))
    with pytest.raises(ModelLoadError):
        assert_target_in_vocabulary(
            ListModel(), YoloDetectorSettings(target_class_name="buss")
        )
    class Opaque:
        pass

    assert_target_in_vocabulary(Opaque(), YoloDetectorSettings(target_class_name="buss"))


def test_the_declared_target_follows_the_configured_one(monkeypatch):
    """The whole point of the field: it is not a constant, it is configuration.
    """
    from app import main as main_module
    from app.yolo_detector import YoloDetectorSettings

    monkeypatch.setattr(
        main_module, "_YOLO_SETTINGS", YoloDetectorSettings(target_class_name="bus")
    )
    monkeypatch.setattr(
        main_module, "detect_objects",
        lambda _data, _settings: type("R", (), {"as_dict": lambda self: {
            "found": True,
            "box": {"x": 1, "y": 2, "width": 3, "height": 4},
            "confidence": 0.9,
            "detections": [{"class_name": "bus", "confidence": 0.9,
                            "box": {"x": 1, "y": 2, "width": 3, "height": 4}}],
        }})(),
    )
    from fastapi.testclient import TestClient

    with TestClient(main_module.app) as configured:
        response = _post(configured, synthetic.encode_png(synthetic.render_helipad()[0]))
    assert response.json()["target_class_name"] == "bus"
