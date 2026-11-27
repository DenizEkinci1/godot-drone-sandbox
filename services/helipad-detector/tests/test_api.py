"""HTTP-layer tests: the response contract, the 400 paths, and parity with
calling the detector directly on the same bytes.

The detector itself is proven in test_detector.py; these tests are about what
the HTTP layer adds - content-type handling, the bounded reader, and mapping
ImageDecodeError to 400 - not about re-proving detection accuracy.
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
    """found/box/confidence plus detections, and nothing else.

    This test previously asserted a closed {found, box, confidence} contract
    and said that changing it needed its own sign-off rather than a silent
    pass-through of as_dict(). That sign-off exists: the multi-target contract
    lists POST /detect as a changed surface and DetectResponse.detections as a
    changed contract, because a caller tracking several helipads in one frame
    cannot work from a single best answer. So detections is now expected here.

    box_is_red_core is still expected to be ABSENT. Detection.as_dict() carries
    it, nothing has authorized surfacing it, and the reason this test exists is
    to keep as_dict() from leaking fields into the wire shape by accident - a
    job it still has for that field.
    """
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
    """Four whole markers in one frame come back as four detections.

    The single best answer is still reported in found/box/confidence, so the
    two halves of the response describe the same image without contradicting
    each other: the best answer must be one of the detections.
    """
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
    # The headline answer is one of them, so the two halves of the response
    # describe the same image. Ranking is NOT asserted on this fixture: all four
    # markers score exactly 1.0, and against equal keys a stable sort is
    # identical in both directions, so the assertion that used to be here passed
    # with the ordering reversed. It is asserted below instead, on radii
    # measured to score differently.
    assert body["box"] in [item["box"] for item in body["detections"]]


def test_the_live_response_ranks_detections_strongest_first(client):
    """Radii measured to separate: 110 -> 1.000000, 28 -> 0.979140, 18 -> 0.829120.

    The separation itself is asserted, so this cannot quietly become vacuous
    again if the scoring ever flattens these three.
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
    """Present and empty, not absent.

    A caller should never have to tell "this backend does not report several
    markers" apart from "there are none in this frame".
    """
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
    """A broken upload must never look like a completed 'nothing found' answer."""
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
    """The cumulative branch review's second finding: this used to be a 500.

    Moving from a declarative UploadFile parameter to a raw Request (to fix
    SEC-1, the unbounded-read finding) meant this module took over deciding
    what happens when there is no multipart boundary to find at all - and the
    first version of that decision let a missing Content-Type header reach
    MultiPartParser.parse(), which does self.headers["Content-Type"] as a
    plain dict lookup and raises KeyError, not caught by this module's own
    except MultiPartException. httpx sets no Content-Type header for a bare
    `content=` body, which is exactly this case.
    """
    response = client.post("/detect", content=b"hello world")
    assert response.status_code == 400
    assert "multipart/form-data" in response.json()["detail"]


def test_a_generic_content_type_falls_back_to_byte_level_detection(client):
    """A generic or absent content type is not the same as an unsupported one.

    A client that does not know or will not declare a specific type sends
    application/octet-stream, or nothing the multipart layer can infer from
    an extensionless filename - httpx itself defaults to octet-stream in that
    case, which is what first caught this. Neither is a claim about the
    format, so the byte-level check in detect_helipad is what actually
    decides, and a genuine PNG must still succeed either way.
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
    """image/jpg is in the accepted set but was never exercised.

    It is not an IANA-registered type - image/jpeg is - but some clients send
    it anyway, which is why it is accepted rather than pruned. Confirmed by
    mutation that nothing else in the suite reaches this value: removing it
    from _ACCEPTED_CONTENT_TYPES left every test green.
    """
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
    """A genuinely valid, decodable PNG at close to an exact byte length.

    Pads with a private ancillary chunk (lowercase first letter, per the PNG
    spec, so a decoder that does not recognise it must skip it rather than
    fail) inserted just before IEND, filled with incompressible bytes so its
    size is not lost to zlib on re-encode.
    """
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
    """The cumulative branch review's other finding: multipart framing counted
    against the file's own budget.

    The bounded read that fixed SEC-1 was first written to stop at exactly
    max_upload_bytes - but that bound covers the whole multipart body, and the
    boundary line plus the file part's own Content-Disposition and
    Content-Type headers add on the order of 150-200 bytes on top of the
    file's content. A file legitimately at the documented ceiling was pushed
    just over that raw-body bound by bytes that were never its own, and
    rejected with a misleading "exceeds the byte limit" for content that did
    not. This is a real, valid, decodable PNG at exactly max_upload_bytes.
    """
    payload = _real_png_padded_to(SETTINGS.max_upload_bytes)
    assert len(payload) == SETTINGS.max_upload_bytes
    response = _post(client, payload)
    assert response.status_code == 200, (
        f"a file at exactly the documented ceiling was rejected: {response.json()}"
    )
    assert response.json()["found"] is True


def test_a_header_heavy_part_still_does_not_falsely_reject_a_near_ceiling_file(client):
    """The first margin (8 KiB) was itself defeated by overhead, not content.

    Six custom headers on the file part, each individually within the
    parser's own limits, push framing to about 18 KB for a file 100 bytes
    under the ceiling - comfortably past the first margin, comfortably under
    the current one. python_multipart does in fact cap both header count (8)
    and header line length (~4.2 KB) per part - DEFAULT_MAX_HEADER_COUNT and
    DEFAULT_MAX_HEADER_SIZE - which is what makes the current margin a
    provable bound rather than another guess; this fixture stays well inside
    those caps to prove the margin holds for realistic-shaped abuse, not only
    in the narrow theoretical worst case.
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

    Starlette's MultiPartException covers only the checks Starlette makes
    itself (too many files/fields, a part over max_part_size, a missing
    boundary parameter). The byte-level state machine underneath - invoked
    from inside MultiPartParser.parse() - raises python_multipart's own
    FormParserError (or a subclass) for a genuinely malformed stream, and
    that is a different exception hierarchy entirely. All three shapes here
    escaped a narrower `except MultiPartException` as an unhandled 500.
    """
    response = client.post("/detect", content=body, headers={"content-type": content_type})
    assert response.status_code == 400, f"{label}: got {response.status_code}, not a clean 400"


def test_extra_form_fields_are_rejected_not_silently_ignored(client):
    """A different gap than the margin, found while investigating it.

    This is not another instance of BODY-1/MARGIN-1 (a legitimate file
    falsely rejected) - a request carrying fields this endpoint's contract
    never defines was never legitimate to begin with. What was actually
    wrong: before max_fields=0 was added to the parser, such a request was
    silently ACCEPTED - Starlette's own default (max_fields=1000) tolerates
    20 small decoy fields without complaint, form.get("file") still finds
    the real file, and the decoys are processed and thrown away with no
    signal that the request did not match the contract at all. Measured:
    with the parser left at its default, this exact request returns 200 and
    a correct detection, the decoys completely invisible to the caller.
    Confirmed by mutation - removing max_fields=0 reproduces that silent
    acceptance exactly. A large-decoy-count variant (950 fields) was tried
    first and found to prove nothing on its own: its ~305 KB of decoy
    overhead is bigger than the 256 KiB margin in app/main.py, but paired
    with a near-ceiling file that made the REQUEST'S TOTAL SIZE exceed the
    full rejection threshold (max_upload_bytes + margin, 8,650,752 bytes
    against a measured 8,693,058) - rejected by the margin regardless of
    field count, so it did not discriminate this fix at all.
    """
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
    """The pre-decode pixel guard still applies end to end, through the HTTP layer."""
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
    """Bounds memory even against an endless stream.

    TestClient posting one large-but-finite body would not distinguish
    'bounded reading' from 'happened to fit in memory anyway'. An endless
    stream is what actually proves the reader stops itself rather than
    reading everything and checking the length afterwards - the same gap
    detect_image's header-declared-size guards close on the decode side, and
    the gap this module's docstring records finding in Starlette's own
    multipart parser, which has no such bound for file parts at all.
    """
    request = _EndlessRequest()
    limit = DetectorSettings().max_upload_bytes

    data = asyncio.run(_read_body_bounded(request, limit))

    assert len(data) > limit, "must read past the ceiling so the caller can detect it"
    assert len(data) < limit * 1.05, "must not read dramatically more than the ceiling"
    assert request.chunks_yielded < 10_000, "must not keep reading an endless stream indefinitely"


def test_openapi_still_documents_the_multipart_file_upload(client):
    """Taking a raw Request instead of a declarative UploadFile parameter
    (for SEC-1) means FastAPI no longer generates this automatically - without
    openapi_extra, /openapi.json described POST /detect with no request body
    at all, and /docs's "Try it out" had no field to attach a file to. The
    actual contract did not change; only whether it was still discoverable.

    Two rounds of a hand-copied schema each carried a claim of matching a
    real UploadFile parameter that went stale as this repo's pinned FastAPI
    changed what one actually generates - format: binary, then a missing
    title. app.main._upload_file_request_body_schema now generates this from
    a genuine throwaway UploadFile route instead of a maintained copy, which
    is what these values are pinned against here - not "the schema we wrote
    happens to equal itself," but the literal shape a version of FastAPI new
    enough to be installed is known to produce. If a future FastAPI upgrade
    changes that shape, this is the test that should fail, and would be
    telling the truth when it does: the generator's output changed, which is
    exactly the case a hand-copied schema could not detect on its own.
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


# --- Backend dispatch: DETECTOR_BACKEND, the additive detections field, and
# the fail-fast startup guarantee. main.py reads its backend once at import
# time, so exercising a different backend in-process means reloading the
# module with the environment variable already set - the same reload
# mechanism Python itself provides for exactly this, not a workaround. The
# live, real-subprocess proof of an actual restart-driven switch is
# tests/e2e_backend_switch.py; these tests cover the in-process dispatch and
# response-shape logic at unit speed.


@pytest.fixture()
def yolo_app_module(monkeypatch):
    """Reloads app.main with DETECTOR_BACKEND=yolo, then reloads it back to
    the default afterward so later tests in this file see classical mode
    again regardless of test order."""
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
    """Present on a hit and on a miss, and on a rejected image's sibling.

    A client filtering on this field cannot treat its absence as anything but
    malformed, so "sometimes present" would be the same bug in a new place.
    """
    hit = _post(client, synthetic.encode_png(synthetic.render_helipad()[0]))
    miss = _post(client, synthetic.encode_png(synthetic.render_red_disc_without_white()))
    assert hit.json()["target_class_name"] == "helipad"
    assert miss.json()["target_class_name"] == "helipad"


def test_a_padded_target_class_is_normalised_not_carried_through():
    """A padded setting must not become a target that can never be found.

    YOLO_TARGET_CLASS_NAME="bus " - one trailing space from a .env, a compose
    file or a shell export - used to pass the dataclass's own emptiness check,
    be stored unstripped, be declared on the wire verbatim, and then match no
    class in the model's vocabulary, so the service answered found=false for
    every frame forever while looking correctly configured. Review pass 11
    found it; review pass 12 then found that nothing executed the fix, so
    reverting it left every gate green. This is that gate.
    """
    from app.yolo_detector import YoloDetectorSettings

    for raw in ("bus ", " bus", "  bus  ", "\tbus\n"):
        settings = YoloDetectorSettings(target_class_name=raw)
        assert settings.target_class_name == "bus", repr(raw)
    # The field beside it, for the same reason: load_model uses model_path as
    # both the cache key and the path handed to YOLO().
    assert YoloDetectorSettings(model_path=" yolov8n.pt ").model_path == "yolov8n.pt"
    # And the whitespace-only case stays refused rather than normalised to empty.
    with pytest.raises(ValueError, match="target_class_name must not be empty"):
        YoloDetectorSettings(target_class_name="   ")


def test_a_padded_target_class_is_declared_stripped_on_the_wire(monkeypatch):
    """The normalisation has to reach the response, not just the dataclass.

    The client filters detections on the declared value, so a padded
    declaration on the wire is the failure mode even when the service's own
    matching happens to work.
    """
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
    # And the thing the client would filter on actually matches what it is given.
    assert body["detections"][0]["class_name"] == body["target_class_name"]


def test_a_target_the_model_cannot_report_is_refused_at_startup():
    """"Either it works or it is refused" has to hold for a typo too.

    A target absent from the loaded model's vocabulary - "buss", "Bus", a label
    from another model's set - passed every validation, was declared on the
    wire, and matched nothing forever. Review pass 12 measured that the promise
    held only for padding, so the general case is now decided at the same eager
    model load where a bad model_path already fails the service closed.
    """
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
    # A model that does not expose names is left alone rather than refused: the
    # check is for an operator's typo against a known vocabulary, not a filter
    # on model shapes this service has not seen.
    class Opaque:
        pass

    assert_target_in_vocabulary(Opaque(), YoloDetectorSettings(target_class_name="buss"))


def test_the_declared_target_follows_the_configured_one(monkeypatch):
    """The whole point of the field: it is not a constant, it is configuration.

    Driven through the module's own settings object rather than by starting a
    YOLO backend, which needs a model file; what is asserted is that the
    response reports the CONFIGURED target rather than a hardcoded default.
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
