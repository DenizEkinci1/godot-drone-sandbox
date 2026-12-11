"""HTTP API for the helipad detector: a single POST /detect endpoint.

The detector modules decide what is a valid image and what is a marker. This
module adds the HTTP side: a size limit on the request body before it is
fully read, a strict multipart shape (exactly one file field named "file"),
a content-type check, and a 400 response for every bad upload.

The route reads the raw Request instead of declaring an UploadFile
parameter. FastAPI would otherwise parse the whole multipart body first, and
Starlette's parser puts no size limit on file parts, so an oversized upload
would be received in full before any check ran. Here the body is read with
a limit first and then handed to Starlette's parser.

The backend is chosen once at startup with DETECTOR_BACKEND: "classical"
(the default, app.detector) or "yolo" (app.yolo_detector). Both raise the
same ImageDecodeError, so a bad image gets the same 400 response either way.
"""

from __future__ import annotations

import os

from fastapi import FastAPI, HTTPException, Request
from fastapi import UploadFile as FastAPIUploadFile
from pydantic import BaseModel
from python_multipart.exceptions import FormParserError
from starlette.datastructures import UploadFile
from starlette.formparsers import MultiPartException, MultiPartParser

from app.detector import DetectorSettings, ImageDecodeError, detect_helipad_group
from app.yolo_detector import (
    YoloDetectorSettings,
    assert_target_in_vocabulary,
    detect_objects,
    load_model,
)

SETTINGS = DetectorSettings()

# Read once at startup. Anything other than "yolo", including unset, means
# the classical detector.
_DETECTOR_BACKEND = os.environ.get("DETECTOR_BACKEND", "classical").strip().lower()

def _yolo_settings_from_environment() -> YoloDetectorSettings:
    """YoloDetectorSettings with any YOLO_* environment overrides applied.

    YOLO_MODEL_PATH is how a fine-tuned model from the README guide gets used.
    """
    kwargs: dict[str, object] = {}
    if "YOLO_MODEL_PATH" in os.environ:
        kwargs["model_path"] = os.environ["YOLO_MODEL_PATH"]
    if "YOLO_CONFIDENCE_THRESHOLD" in os.environ:
        kwargs["confidence_threshold"] = float(os.environ["YOLO_CONFIDENCE_THRESHOLD"])
    if "YOLO_TARGET_CLASS_NAME" in os.environ:
        kwargs["target_class_name"] = os.environ["YOLO_TARGET_CLASS_NAME"]
    return YoloDetectorSettings(**kwargs)


_YOLO_SETTINGS: YoloDetectorSettings | None = None
if _DETECTOR_BACKEND == "yolo":
    _YOLO_SETTINGS = _yolo_settings_from_environment()
    # Load at startup so a bad model path stops the service right away instead
    # of failing on the first request.
    _YOLO_MODEL = load_model(_YOLO_SETTINGS)
    # A target class the model doesn't know could never be found, so refuse to
    # start. Only checked when the class was set explicitly: the default
    # "helipad" isn't in the stock COCO model, and that is expected (the
    # backend still reports everything else it sees).
    if "YOLO_TARGET_CLASS_NAME" in os.environ:
        assert_target_in_vocabulary(_YOLO_MODEL, _YOLO_SETTINGS)

# Label for classical detections, the same as the YOLO default target.
CLASSICAL_CLASS_NAME = "helipad"

_ACCEPTED_CONTENT_TYPES = {"image/png", "image/jpeg", "image/jpg"}
# These say nothing about the format, so the byte check decides.
_GENERIC_CONTENT_TYPES = {None, "application/octet-stream"}
# Room for multipart framing on top of max_upload_bytes when reading the raw
# body. With one file part and python_multipart's header limits (8 headers,
# about 4 KB each), legitimate overhead stays under 35 KB. This only bounds
# memory; decode_image makes the real size decision on the file itself.
_MULTIPART_OVERHEAD_MARGIN_BYTES = 256 * 1024

app = FastAPI(title="Helipad Detector")


class BoxResponse(BaseModel):
    x: int
    y: int
    width: int
    height: int


class DetectionItem(BaseModel):
    """One detection from either backend; class_name is the backend's label."""

    class_name: str
    confidence: float
    box: BoxResponse


class DetectResponse(BaseModel):
    """Detection result.

    found, box and confidence describe the strongest match for
    target_class_name; box is null when found is false. detections lists
    everything found: every class the model reports for YOLO, every marker
    above the threshold (strongest first) for the classical backend. It is
    empty, not missing, when nothing was found. target_class_name is the class
    this service treats as a landing target.
    """

    # Detection.as_dict() also carries box_is_red_core; it is left out of the
    # API on purpose, and response_model would drop it anyway.
    found: bool
    box: BoxResponse | None
    confidence: float
    detections: list[DetectionItem] | None = None
    target_class_name: str


async def _read_body_bounded(request: Request, limit: int) -> bytes:
    """Read the request body, stopping about one chunk past limit.

    Reading the stream directly is the only way to stop an oversized upload
    before all of it has arrived.
    """
    chunks: list[bytes] = []
    total = 0
    async for chunk in request.stream():
        chunks.append(chunk)
        total += len(chunk)
        if total > limit:
            break
    return b"".join(chunks)


def _normalized_content_type(raw: str | None) -> str | None:
    """Lower-case the media type and drop any ``; parameter`` suffix.

    Media types are case-insensitive and may carry parameters, so
    ``IMAGE/PNG; charset=binary`` is still PNG.
    """
    if raw is None:
        return None
    return raw.split(";", 1)[0].strip().lower() or None


async def _extract_file_part(body: bytes, request: Request) -> UploadFile:
    """Parse the already-limited body as multipart and return its file field.

    Starlette's MultiPartParser does the parsing, fed from the bytes already
    read. A missing Content-Type would make the parser raise KeyError, so it is
    checked first. Both Starlette's MultiPartException and python_multipart's
    FormParserError become a 400.
    """
    content_type_header = request.headers.get("content-type")
    if content_type_header is None or "multipart/form-data" not in content_type_header.lower():
        raise HTTPException(
            status_code=400,
            detail="the upload must be sent as multipart/form-data with a file field named 'file'",
        )

    async def _single_chunk_stream():
        yield body

    # Exactly one file and no other fields, so requests outside the contract
    # are rejected instead of silently trimmed.
    parser = MultiPartParser(request.headers, _single_chunk_stream(), max_files=1, max_fields=0)
    try:
        form = await parser.parse()
    except (MultiPartException, FormParserError) as error:
        raise HTTPException(status_code=400, detail=str(error) or "malformed multipart request") from error
    upload = form.get("file")
    if not isinstance(upload, UploadFile):
        raise HTTPException(
            status_code=400, detail="the upload must be a multipart/form-data file field named 'file'"
        )
    return upload


def _upload_file_request_body_schema() -> dict:
    """The requestBody schema FastAPI generates for an UploadFile parameter.

    The real route reads the raw request, so FastAPI can't document its body.
    Building the schema from a throwaway route keeps it in step with whatever
    FastAPI version is installed, so /docs shows the upload field.
    """
    # Must be fastapi.UploadFile; starlette's class isn't recognised as a file
    # parameter and FastAPI would raise on import.
    reference_app = FastAPI()

    @reference_app.post("/detect")
    async def detect(file: FastAPIUploadFile) -> None:  # pragma: no cover
        return None

    spec = reference_app.openapi()
    request_body = spec["paths"]["/detect"]["post"]["requestBody"]
    schema_ref = request_body["content"]["multipart/form-data"]["schema"]["$ref"]
    component_name = schema_ref.rsplit("/", 1)[-1]
    inline_schema = spec["components"]["schemas"][component_name]
    return {
        "content": {"multipart/form-data": {"schema": inline_schema}},
        "required": request_body["required"],
    }


_DETECT_REQUEST_BODY_SCHEMA = _upload_file_request_body_schema()


@app.post(
    "/detect",
    response_model=DetectResponse,
    # exclude_unset, not exclude_none: box must stay present (as null) on a
    # miss.
    response_model_exclude_unset=True,
    openapi_extra={"requestBody": _DETECT_REQUEST_BODY_SCHEMA},
)
async def detect(request: Request) -> DetectResponse:
    # A memory bound only, with room for multipart framing. decode_image makes
    # the exact size decision below.
    read_ceiling = SETTINGS.max_upload_bytes + _MULTIPART_OVERHEAD_MARGIN_BYTES
    body = await _read_body_bounded(request, read_ceiling)
    # Report it as too large; the parser would call a cut-off body malformed.
    if len(body) > read_ceiling:
        raise HTTPException(
            status_code=400,
            detail=f"the upload exceeds the {SETTINGS.max_upload_bytes} byte limit",
        )
    upload = await _extract_file_part(body, request)

    content_type = _normalized_content_type(upload.content_type)
    if content_type not in _ACCEPTED_CONTENT_TYPES and content_type not in _GENERIC_CONTENT_TYPES:
        raise HTTPException(
            status_code=400,
            detail=(
                f"unsupported content type {upload.content_type!r}; the service "
                "accepts image/png and image/jpeg"
            ),
        )

    # Already in memory from the bounded read above.
    data = await upload.read()

    # Both backends decode with the same decode_image, so the rejection reasons
    # are the same either way.
    try:
        if _YOLO_SETTINGS is not None:
            payload = detect_objects(data, _YOLO_SETTINGS).as_dict()
        else:
            group = detect_helipad_group(data, SETTINGS)
            payload = group.best.as_dict()
            # Same shape as the YOLO backend, so clients don't need to know
            # which one answered.
            payload["detections"] = [
                {
                    "class_name": CLASSICAL_CLASS_NAME,
                    "confidence": round(item.confidence, 4),
                    "box": item.box.as_dict(),
                }
                for item in group.found
                if item.box is not None
            ]
    except ImageDecodeError as error:
        raise HTTPException(status_code=400, detail=str(error)) from error

    box = BoxResponse(**payload["box"]) if payload["box"] is not None else None
    detections = (
        [
            DetectionItem(
                class_name=item["class_name"],
                confidence=item["confidence"],
                box=BoxResponse(**item["box"]),
            )
            for item in payload["detections"]
        ]
        if "detections" in payload
        else None
    )
    # Both backends always set detections; the None branch above only keeps
    # this function total.
    response_fields: dict[str, object] = {
        "found": payload["found"], "box": box, "confidence": payload["confidence"],
        # Always present, so clients never have to guess.
        "target_class_name": (
            _YOLO_SETTINGS.target_class_name if _YOLO_SETTINGS is not None
            else CLASSICAL_CLASS_NAME
        ),
    }
    if detections is not None:
        response_fields["detections"] = detections
    return DetectResponse(**response_fields)
