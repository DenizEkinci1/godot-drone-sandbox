"""YOLOv8 detection backend (ultralytics), selectable alongside the classical
red-and-white marker pipeline in detector.py.

Two things this module produces from one inference call:

1. ``detections`` - every object the model found, with its own class name,
   confidence and box. This is what makes a stock pretrained model (which has
   never seen a helipad) immediately useful: it can already point out cars,
   people, and other COCO classes on a real photo.
2. A target-class-specific ``found``/``box``/``confidence`` summary, kept in
   the exact shape the classical backend already returns, computed by
   filtering ``detections`` down to whichever class name is configured as
   ``target_class_name`` (default ``"helipad"``) and keeping the strongest
   match. Against the stock model this is always ``found=False``, because no
   COCO class is called "helipad" - that becomes meaningful once someone
   fine-tunes a model with that class, which is what this task's README guide
   documents.

The model is loaded once and cached by model_path rather than once per
request: constructing a YOLO object parses and validates the whole network,
which costs far more than a single inference call.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

from .detector import BoundingBox, DetectorSettings, decode_image


class ModelLoadError(RuntimeError):
    """Raised when the configured YOLO model cannot be loaded.

    Deliberately distinct from a per-request detection failure: callers are
    expected to load the model once at process startup (see main.py) so a bad
    model_path fails the service fast, before it ever accepts a request,
    rather than failing confusingly on whichever request happens to be first.
    """


@dataclass(frozen=True)
class YoloDetectorSettings:
    """Every YOLO-backend tunable in one place, mirroring DetectorSettings'
    own "every tunable in one place" convention for the classical backend."""

    #: A bare ultralytics model name (auto-downloaded and cached by the
    #: library itself) or a path to a local/fine-tuned .pt weights file.
    model_path: str = "yolov8n.pt"
    #: Below this confidence, ultralytics itself discards a candidate box -
    #: matches the library's own documented default.
    confidence_threshold: float = 0.25
    #: Which class name in the model's own class list counts as "the
    #: thing this service reports through found/box/confidence".
    target_class_name: str = "helipad"
    #: Reuses the classical backend's own upload-safety defaults; decode_image
    #: only reads these two attributes, so this dataclass satisfies its
    #: duck-typed settings parameter without importing DetectorSettings at
    #: every call site.
    max_upload_bytes: int = 8 * 1024 * 1024
    max_decoded_pixels: int = 40_000_000

    def __post_init__(self) -> None:
        problems: list[str] = []
        if not self.model_path.strip():
            problems.append("model_path must not be empty")
        if not 0.0 <= self.confidence_threshold <= 1.0:
            problems.append(
                f"confidence_threshold must be within 0..1, got {self.confidence_threshold}"
            )
        if not self.target_class_name.strip():
            problems.append("target_class_name must not be empty")
        if self.max_upload_bytes <= 0:
            problems.append("max_upload_bytes must be positive")
        if self.max_decoded_pixels <= 0:
            problems.append("max_decoded_pixels must be positive")
        if problems:
            raise ValueError("invalid yolo detector settings: " + "; ".join(problems))


@dataclass(frozen=True)
class DetectedObject:
    """One YOLO detection: whatever class name the model itself reports."""

    class_name: str
    confidence: float
    box: BoundingBox

    def as_dict(self) -> dict[str, object]:
        return {
            "class_name": self.class_name,
            "confidence": round(self.confidence, 4),
            "box": self.box.as_dict(),
        }


@dataclass(frozen=True)
class YoloDetection:
    """found/box/confidence match the classical Detection's shape exactly, so
    main.py can build the same response fields from either backend; detections
    is the additive field only this backend populates."""

    found: bool
    box: BoundingBox | None
    confidence: float
    detections: list[DetectedObject] = field(default_factory=list)

    def as_dict(self) -> dict[str, object]:
        return {
            "found": self.found,
            "box": self.box.as_dict() if self.box is not None else None,
            "confidence": round(self.confidence, 4),
            "detections": [item.as_dict() for item in self.detections],
        }


_model_cache: dict[str, object] = {}


def load_model(settings: YoloDetectorSettings) -> object:
    """Loads (and caches, by model_path) the configured YOLO model.

    Raises ModelLoadError for anything that goes wrong: ultralytics missing,
    the weights file absent/corrupt, or a failed auto-download. The except
    clause below is deliberately broad - ultralytics does not document a
    single stable exception type for "could not load this model", and every
    failure here must become one typed, catchable error rather than an
    assortment of third-party exception classes leaking into this service.
    """
    cached = _model_cache.get(settings.model_path)
    if cached is not None:
        return cached
    try:
        from ultralytics import YOLO
    except ImportError as failure:
        raise ModelLoadError(f"ultralytics is not installed: {failure}") from failure
    try:
        model = YOLO(settings.model_path)
    except Exception as failure:  # noqa: BLE001 - see docstring above
        raise ModelLoadError(
            f"could not load YOLO model '{settings.model_path}': {failure}"
        ) from failure
    _model_cache[settings.model_path] = model
    return model


def detect_objects(image_bytes: bytes, settings: YoloDetectorSettings) -> YoloDetection:
    """Runs real YOLOv8 inference on the uploaded image.

    Raises ImageDecodeError (from decode_image) on bytes that are not a
    decodable PNG/JPEG within the configured size bounds - the same error the
    classical backend raises for the same problem, so main.py's existing
    error handling covers both backends without change.
    """
    image = decode_image(image_bytes, settings)  # type: ignore[arg-type]
    model = load_model(settings)
    results = model.predict(image, conf=settings.confidence_threshold, verbose=False)

    detected: list[DetectedObject] = []
    if results:
        result = results[0]
        boxes = result.boxes
        if boxes is not None and len(boxes) > 0:
            xyxy = boxes.xyxy.cpu().numpy()
            confs = boxes.conf.cpu().numpy()
            classes = boxes.cls.cpu().numpy()
            names = result.names
            for (x1, y1, x2, y2), conf, cls in zip(xyxy, confs, classes):
                class_id = int(cls)
                class_name = names.get(class_id, str(class_id))
                detected.append(
                    DetectedObject(
                        class_name=class_name,
                        confidence=float(conf),
                        box=BoundingBox(
                            x=int(round(float(x1))),
                            y=int(round(float(y1))),
                            width=int(round(float(x2) - float(x1))),
                            height=int(round(float(y2) - float(y1))),
                        ),
                    )
                )

    target_matches = [item for item in detected if item.class_name == settings.target_class_name]
    if target_matches:
        best = max(target_matches, key=lambda item: item.confidence)
        return YoloDetection(found=True, box=best.box, confidence=best.confidence, detections=detected)
    return YoloDetection(found=False, box=None, confidence=0.0, detections=detected)
