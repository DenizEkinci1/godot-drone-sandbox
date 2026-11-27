"""FastAPI surface for the helipad detector: a single POST /detect endpoint.

The detector in app.detector is the sole authority on what counts as a valid
image and what counts as a marker; the exact accept/reject decision against
max_upload_bytes, and every other rejection (empty, undecodable, header-
declared oversize, pixel ceiling), is detect_helipad's alone, decided on the
same bytes a direct call would receive, so a request and a direct call never
disagree. What this module adds on top of that pure function: a memory bound
on the request body before it is fully read, a constraint on the multipart
request shape to match this endpoint's actual contract (exactly one file
field named "file", nothing else), a content-type check, and mapping both
ImageDecodeError and every multipart-parsing failure to a 400 response.

The route takes the raw Request rather than a declarative UploadFile
parameter on purpose. FastAPI resolves an UploadFile parameter by calling
Request.form() before the route body runs at all, which hands off to
Starlette's MultiPartParser - whose only size guard, max_part_size, checks
plain form fields (MultiPartParser.on_part_data, the `self._current_part.file
is None` branch) and never the file part itself, which is queued straight to
a SpooledTemporaryFile with no limit. Measured: an 8 MiB ceiling did nothing
against a trickled 20 MiB upload, which was received to completion - spooled
to disk past Starlette's own 1 MiB in-memory threshold - before this
service's own guards had run at all. Reading the raw body ourselves, bounded,
before any multipart parsing starts, is the only point in the stack that can
actually stop it early; the multipart parsing itself is then handed to
Starlette's own parser anyway, fed from the bytes already read, so nothing
about part boundaries or content-disposition headers is reimplemented here.

Four rounds of remediation followed the same shape - a fix that closed
exactly what was found while leaving something adjacent, in the same two
functions, discovered by cumulative-review passes rather than by a phase
review: a missing Content-Type header crashed with 500 (fixed by checking for
it explicitly); multipart framing overhead falsely rejected files right at
the byte ceiling (fixed with a margin); python_multipart's own exception
hierarchy, distinct from Starlette's, escaped as further 500s (fixed by
catching both); the margin itself was defeated by header-heavy overhead
(fixed by making it a provable bound instead of an estimate); and a request
carrying fields outside the contract was silently accepted rather than
rejected (fixed by constraining the parser to the contract it actually
serves). Each is documented at its own site below with what was measured,
not only what was concluded.

None of the above depends on which detection backend answers a request. This
module also selects between two: the classical pipeline in app.detector (the
only one that existed before this addition) and a real YOLOv8 model in
app.yolo_detector, chosen once at import time by the DETECTOR_BACKEND
environment variable and never per request. Both raise the identical
ImageDecodeError for the identical reasons, so everything above - the body
bound, the multipart contract, the content-type check - applies unchanged to
either.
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

#: Selects which detection backend serves every request. Read once at import
#: time, not per request: switching backends is a configuration-and-restart
#: action, matching the discovery decision that this is a process-level
#: choice, never something a caller can influence per call. Any value other
#: than "yolo" (including unset) keeps this service's original, only
#: behavior - classical mode is not new code, it is the absence of a branch.
_DETECTOR_BACKEND = os.environ.get("DETECTOR_BACKEND", "classical").strip().lower()

def _yolo_settings_from_environment() -> YoloDetectorSettings:
    """Builds YoloDetectorSettings from optional environment overrides.

    Every field falls back to YoloDetectorSettings' own default when its
    variable is unset, so DETECTOR_BACKEND=yolo alone is enough to run the
    stock pretrained model with no further configuration. YOLO_MODEL_PATH is
    what makes the README's fine-tuning guide actually usable end to end:
    without a way to point the running service at a fine-tuned .pt file, that
    guide would produce a model nothing in this service could ever load.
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
    # Loaded eagerly at import time, not lazily on the first request: a
    # misconfigured model_path (missing file, corrupt weights, a failed
    # auto-download) must fail this service closed at startup - the whole
    # process refuses to come up - rather than serving classical-looking 200s
    # until whichever request happens to be first, which would then fail in a
    # way an operator has to reproduce instead of seeing immediately in the
    # startup log. load_model's own ModelLoadError propagates uncaught here on
    # purpose.
    _YOLO_MODEL = load_model(_YOLO_SETTINGS)
    # The target class goes under the same startup rule as the weights, but ONLY
    # when an operator actually chose it. A class the loaded model never reports
    # could not be found by any frame, so an explicit YOLO_TARGET_CLASS_NAME
    # that is absent from the model's vocabulary - "buss", "Bus", a label from
    # another model's set - refuses to come up rather than answering a confident
    # found=false forever. Review pass 12 found the "either it works or it is
    # refused" promise holding only for a padded value; this is the rest of it.
    #
    # The DEFAULT is deliberately exempt, and the first version of this check
    # was wrong to refuse it. target_class_name defaults to "helipad", the stock
    # COCO weights know 80 classes and none of them is a helipad, and that is
    # not a misconfiguration - it is the documented state of this backend, which
    # the README presents as useful (general detection immediately) and which
    # tests/e2e_backend_switch.py asserts by name in
    # yolo_default_target_class_is_honestly_not_found_in_a_stock_model. Refusing
    # it would have made DETECTOR_BACKEND=yolo unable to start at all; the
    # existing suite caught that before it shipped.
    if "YOLO_TARGET_CLASS_NAME" in os.environ:
        assert_target_in_vocabulary(_YOLO_MODEL, _YOLO_SETTINGS)

#: The name every classical-backend detection is reported under. The classical
#: pipeline recognises exactly one kind of object, so this is a constant rather
#: than a setting; it matches YoloDetectorSettings.target_class_name's default
#: so both backends name the same thing the same way.
CLASSICAL_CLASS_NAME = "helipad"

_ACCEPTED_CONTENT_TYPES = {"image/png", "image/jpeg", "image/jpg"}
#: A client that does not know or will not declare a type sends this, or
#: nothing at all - it is not a claim about the format, so it falls through
#: to the byte-level check rather than being rejected outright. An empty
#: string is not listed separately: _normalized_content_type collapses it to
#: None, so a bare "" here would never be reached.
_GENERIC_CONTENT_TYPES = {None, "application/octet-stream"}
#: A coarse safety margin over max_upload_bytes for the raw multipart body,
#: not an accounting of realistic overhead. Multipart framing (boundary
#: lines, the file part's own headers) is measured at 136-170 bytes for
#: realistic filenames.
#:
#: An earlier, narrower margin (8 KiB) was defeated by overhead that was
#: legal but not realistic: six custom headers on the one file part, ~24.8 KB,
#: still within the parser's own per-part header limits. Fixed not by
#: guessing a bigger number but by making the bound exact: _extract_file_part
#: constrains MultiPartParser to max_fields=0, max_files=1 (this endpoint's
#: real contract - exactly one file part, nothing else), and python_multipart
#: caps that one part's own headers regardless (at most 8, at most ~4.2 KB
#: each - DEFAULT_MAX_HEADER_COUNT and DEFAULT_MAX_HEADER_SIZE in
#: python_multipart.multipart, applied here since Starlette never overrides
#: them). Together those make the worst-case legitimate overhead provably
#: under 35 KB, not merely observed to be small so far. This margin is 256
#: KiB - about 7.5x that provable worst case, as headroom against boundary-
#: line variance, not because a bigger number is what closes an unbounded
#: field count; max_fields=0 is what does that, independently of this value.
#: The exact accept/reject decision stays decode_image's alone, against the
#: extracted file's own byte count, never this raw-body total.
_MULTIPART_OVERHEAD_MARGIN_BYTES = 256 * 1024

app = FastAPI(title="Helipad Detector")


class BoxResponse(BaseModel):
    x: int
    y: int
    width: int
    height: int


class DetectionItem(BaseModel):
    """One detection, from either backend.

    Named for the YOLO backend when only that one produced these; the classical
    backend now fills the same shape, reporting every red-and-white marker it
    found under CLASSICAL_CLASS_NAME. class_name is whatever the answering
    backend calls the thing - a model's own vocabulary for YOLO, the single
    constant for classical.
    """

    class_name: str
    confidence: float
    box: BoxResponse


class DetectResponse(BaseModel):
    """found, box, confidence are the original, closed three-field contract;
    detections and target_class_name are this task's two additive fields.

    Detection.as_dict() (classical backend) also carries box_is_red_core,
    built in STEP-1 for a caller that needs to know whether a box is exact or
    clipped to the red core. It is deliberately not surfaced here: the
    approved STEP-2 contract was this closed three-field shape, and adding a
    field is a surface change that was never authorized for that backend.

    detections carries every object the answering backend found. For the YOLO
    backend that is every class the model reports, not only the configured
    target, so a stock pretrained model is useful for general detection
    immediately. For the classical backend it is every red-and-white marker
    that cleared the confidence threshold, strongest first - which is what
    lets a caller track and number several helipads in one frame instead of
    only ever seeing the best one.

    target_class_name says which class THIS service treats as its landing
    target. It exists because the answer is configurable - YOLO_TARGET_CLASS_NAME
    moves it - and only the service knows what it was set to. A client that
    assumed the answer instead got it wrong in both directions: it offered a bus
    as a landing pad when the target was something else, and then, once that was
    filtered out, showed nothing at all against a service correctly reporting a
    find. Always present, for both backends.

    found/box/confidence continue to describe the single strongest candidate
    exactly as they always have, for both backends. That is deliberate: every
    existing consumer reads those three and ignores fields it does not
    recognize, so adding this one changes nothing for them. It is present and
    empty rather than absent on a miss, so a caller never has to tell "no
    markers" apart from "this backend does not report them".
    """

    found: bool
    box: BoxResponse | None
    confidence: float
    detections: list[DetectionItem] | None = None
    target_class_name: str


async def _read_body_bounded(request: Request, limit: int) -> bytes:
    """Read at most about one chunk past limit straight from the ASGI stream.

    This is the one place in the stack that ever sees the connection before
    the whole body has landed, so it is the only place that can stop reading
    early - the same read-then-check gap the header-declared-size guards in
    decode_image close one layer down, closed here one layer up.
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
    """Case-fold and drop any ``; parameter`` suffix.

    A media type is case-insensitive by definition (RFC 6838 SS4.2) and a
    Content-Type header may carry parameters after the type (RFC 2045 SS5.1),
    e.g. ``image/png; charset=binary``. Comparing the raw header string
    rejected ``IMAGE/PNG`` and any type with a parameter, which are not
    unsupported formats - they are the same declaration in a form the
    comparison did not normalize.
    """
    if raw is None:
        return None
    return raw.split(";", 1)[0].strip().lower() or None


async def _extract_file_part(body: bytes, request: Request) -> UploadFile:
    """Parse the (already bounded) body as multipart and return its file field.

    Feeds Starlette's own MultiPartParser from a single pre-read chunk instead
    of the live connection, so its part-boundary and header parsing is not
    reimplemented here - only the total size it can ever see is controlled,
    by the caller having already bounded `body` before this runs.

    Requires a multipart/form-data Content-Type to be present at all:
    MultiPartParser.parse() reads self.headers["Content-Type"] with a plain
    dict-style lookup, which raises KeyError - not MultiPartException - when
    the header is missing entirely, escaping this function's own except
    clause as an unhandled 500. FastAPI's declarative UploadFile parameter
    used to turn a missing field into a clean 422 before this module ever
    ran; taking the raw Request instead means that check is this function's
    job now.

    Catches FormParserError alongside Starlette's own MultiPartException:
    Starlette raises MultiPartException only for the checks it makes itself
    (max_files, max_fields, max_part_size, a missing boundary parameter). The
    byte-level state machine underneath - python_multipart's own parser,
    invoked from inside parser.parse() - raises FormParserError (or one of
    its subclasses: MultipartParseError, DecodeError, ...) for a genuinely
    malformed multipart stream, and neither of those is a MultiPartException.
    Reproduced with six distinct malformed shapes (an empty boundary value, a
    boundary over 256 bytes, a malformed quoted boundary, delimiter lines that
    do not match the declared boundary, more than eight headers on the file
    part, a single header line over roughly 4.1 KB): all six escaped a
    narrower except clause as an unhandled 500.
    """
    content_type_header = request.headers.get("content-type")
    if content_type_header is None or "multipart/form-data" not in content_type_header.lower():
        raise HTTPException(
            status_code=400,
            detail="the upload must be sent as multipart/form-data with a file field named 'file'",
        )

    async def _single_chunk_stream():
        yield body

    # max_fields=0, max_files=1: this endpoint's contract is exactly one file
    # field and nothing else, so the parser is constrained to match it rather
    # than left at Starlette's generic max_files=1000, max_fields=1000
    # defaults, sized for an arbitrary web form. Measured, that default let a
    # request carrying extra fields the contract never defines succeed
    # silently: 20 small decoy fields alongside a real file returned 200 with
    # a correct detection, the decoys thrown away with no signal the request
    # did not match the contract. A larger, 950-field version was tried first
    # as a margin-defeat case and discriminated nothing: its ~305 KB of decoy
    # overhead is itself bigger than the 256 KiB margin below, but that
    # overhead paired with a near-ceiling file put the REQUEST'S TOTAL SIZE
    # over the full rejection threshold (max_upload_bytes + margin =
    # 8,650,752 bytes, against a measured 8,693,058) - it was rejected by the
    # margin regardless of field count, so it proved nothing about this check.
    # This is what actually closes the gap; the margin below is a memory
    # bound, not a contract check, and the two are independent.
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
    """The requestBody schema a genuine UploadFile parameter would generate.

    FastAPI builds this automatically from a declarative UploadFile parameter
    - which the real route deliberately does not use (see its own docstring
    below), so nothing builds it there. Without one, /openapi.json (and so
    /docs's "Try it out") described POST /detect with no request body at all:
    a real, not merely cosmetic, discoverability regression, since the actual
    contract (this shape exactly) is unchanged and does not need to be
    guessed at from prose.

    Two rounds of a hand-copied version of this schema each carried a wrong
    or incomplete claim of matching what FastAPI actually generates: first
    `format: "binary"` where FastAPI now emits `contentMediaType`, then a
    file property missing the `title` FastAPI also emits. Both were true when
    written and both went stale as this repo's pinned FastAPI/pydantic
    changed what a real UploadFile parameter produces. Generating this from a
    genuine throwaway route instead - built with this same path and function
    name, so its component name (Body_detect_detect_post) matches what the
    real route would carry too - makes staleness structurally impossible:
    there is no longer a copy to fall out of sync, only this function's own
    output, current for whatever FastAPI version is actually installed.

    The wrapping object's $ref is resolved to its inline component schema
    rather than kept as a reference to a component this app's own spec would
    otherwise never define - a $ref is only an indirection for reuse, and no
    OpenAPI consumer (Swagger UI included) treats an inlined schema any
    differently from an equivalent $ref to one.
    """
    # fastapi.UploadFile specifically, not the starlette.datastructures one
    # imported as UploadFile elsewhere in this module for the real parsing
    # path: they are different classes (fastapi.UploadFile is not the same
    # object as starlette's), and FastAPI's own parameter-type recognition
    # only classifies the fastapi one as a file upload. Using the wrong one
    # here does not produce a slightly-wrong schema - it makes this call
    # raise FastAPIError at construction time, immediately on import.
    reference_app = FastAPI()

    @reference_app.post("/detect")
    async def detect(file: FastAPIUploadFile) -> None:  # pragma: no cover - never called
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
    # exclude_unset, not exclude_none: box is legitimately null on a miss and
    # must stay a present key with that value, which exclude_none would strip.
    #
    # It no longer filters anything else. This setting was written when
    # detections was a yolo-only key that had to be ABSENT - not null - for the
    # classical backend, and the comment here said so. That stopped being true
    # when the classical backend began reporting every marker it found: both
    # backends now always put detections in the payload, target_class_name is
    # always passed, and box, found and confidence always were, so no field of
    # this response is ever "unset". Removing the setting would very likely be a
    # no-op, but "very likely" is not the standard for a wire contract and this
    # is not the commit to find out in.
    #
    # Saying it plainly because the old comment was worse than wrong, it was
    # directional: it told a maintainer that omitting detections for the
    # classical backend was the intended contract. Acting on that reopens the
    # defect where the client's fallback publishes the headline box unfiltered
    # and offers a bus as somewhere to land.
    response_model_exclude_unset=True,
    openapi_extra={"requestBody": _DETECT_REQUEST_BODY_SCHEMA},
)
async def detect(request: Request) -> DetectResponse:
    # read_ceiling is a coarse memory-safety bound on the raw body, not the
    # precise accept/reject line: the framing around the file (boundary
    # lines, its own headers) counts against this read but is not part of
    # the file, so bounding the raw read to exactly max_upload_bytes counted
    # that overhead against the file and falsely rejected files right at the
    # documented limit. decode_image makes the exact, authoritative call
    # below, against the extracted file's own byte count - this only stops a
    # body that is clearly, unambiguously excessive from being read at all.
    read_ceiling = SETTINGS.max_upload_bytes + _MULTIPART_OVERHEAD_MARGIN_BYTES
    body = await _read_body_bounded(request, read_ceiling)
    if len(body) > read_ceiling:
        # A body stopped mid-stream here never received the closing boundary
        # a complete multipart message ends with. Handed to the parser
        # anyway, that reads as malformed rather than oversized - a real 400,
        # but the wrong reason, for a case this service's own README promises
        # a specific reason for.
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

    # The multipart part's bytes are a subset of the already-bounded body
    # above, so no second network bound is needed - only a plain read. The
    # part is already fully available (from the pre-read `body`, not the live
    # connection), so this does not reopen the unbounded-read gap. The exact
    # accept/reject decision against max_upload_bytes is decode_image's alone,
    # made against these bytes' own precise length, not the read_ceiling
    # margin above - which exists only to bound the network read, not to
    # decide the file's fate.
    data = await upload.read()

    # Both backends raise the identical ImageDecodeError for the identical
    # reason: detect_objects (app.yolo_detector) calls the same decode_image
    # this classical call does, so every existing rejection reason (empty,
    # oversized, undecodable, header-declared oversize, pixel ceiling) is
    # unchanged and identical regardless of which backend is selected.
    try:
        if _YOLO_SETTINGS is not None:
            payload = detect_objects(data, _YOLO_SETTINGS).as_dict()
        else:
            group = detect_helipad_group(data, SETTINGS)
            payload = group.best.as_dict()
            # The classical detector has no class vocabulary - it looks for one
            # thing - so every item it reports carries the same name the YOLO
            # backend targets by default, and a consumer reads one shape either
            # way rather than branching on which backend answered.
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
    # Both backends always produce the key now - yolo through YoloDetection's
    # as_dict, classical through the block above - so this None branch is
    # unreachable in practice and the conditional below always fires. It is kept
    # as a total function over the payload shape rather than an assertion that
    # every future backend will remember, and it is NOT evidence that a missing
    # detections key is a supported response: a consumer that sees one has
    # nothing to filter and falls back to the unfiltered headline box.
    response_fields: dict[str, object] = {
        "found": payload["found"], "box": box, "confidence": payload["confidence"],
        # Unconditional, unlike detections: a caller filtering on this must never
        # have to guess what a missing field meant.
        "target_class_name": (
            _YOLO_SETTINGS.target_class_name if _YOLO_SETTINGS is not None
            else CLASSICAL_CLASS_NAME
        ),
    }
    if detections is not None:
        response_fields["detections"] = detections
    return DetectResponse(**response_fields)
