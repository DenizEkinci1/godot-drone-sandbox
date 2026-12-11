"""YOLOv8 detection backend (ultralytics), the alternative to detector.py.

One inference call gives two things:

1. ``detections``: every object the model found, with its class name,
   confidence and box. A stock COCO model has never seen a helipad, but it
   can still point out cars, people and so on.
2. ``found``/``box``/``confidence`` for the strongest object of
   ``target_class_name`` (default ``"helipad"``), in the same shape as the
   classical backend. With the stock model this is always ``found=False``
   until a model is fine-tuned with a helipad class (see the README).

The model is loaded once and cached by model_path; building a YOLO object
costs far more than one inference.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

from .detector import BoundingBox, DetectorSettings, decode_image


class ModelLoadError(RuntimeError):
    """Raised when the configured YOLO model can't be loaded.

    main.py loads the model at startup, so a bad model_path stops the service
    before it accepts any request.
    """


@dataclass(frozen=True)
class YoloDetectorSettings:
    """All YOLO backend tuning in one place."""

    # A model name (downloaded and cached by ultralytics) or a path to a .pt
    # file, fine-tuned or not.
    model_path: str = "yolov8n.pt"
    # ultralytics' own default.
    confidence_threshold: float = 0.25
    # The class reported through found/box/confidence.
    target_class_name: str = "helipad"
    # Same upload limits as the classical backend; decode_image reads these.
    max_upload_bytes: int = 8 * 1024 * 1024
    max_decoded_pixels: int = 40_000_000

    def __post_init__(self) -> None:
        problems: list[str] = []
        # Strip before checking: model_path is also the cache key. The
        # dataclass is frozen, hence object.__setattr__.
        object.__setattr__(self, "model_path", self.model_path.strip())
        if not self.model_path:
            problems.append("model_path must not be empty")
        if not 0.0 <= self.confidence_threshold <= 1.0:
            problems.append(
                f"confidence_threshold must be within 0..1, got {self.confidence_threshold}"
            )
        # Strip so "bus " from an .env file still matches "bus". Names the
        # model doesn't know are caught by assert_target_in_vocabulary.
        object.__setattr__(self, "target_class_name", self.target_class_name.strip())
        if not self.target_class_name:
            problems.append("target_class_name must not be empty")
        if self.max_upload_bytes <= 0:
            problems.append("max_upload_bytes must be positive")
        if self.max_decoded_pixels <= 0:
            problems.append("max_decoded_pixels must be positive")
        if problems:
            raise ValueError("invalid yolo detector settings: " + "; ".join(problems))


@dataclass(frozen=True)
class DetectedObject:
    """One YOLO detection, under the class name the model reports."""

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
    """Result in the same shape as the classical Detection, plus detections."""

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
    """Load the configured YOLO model, cached by model_path.

    Any failure (ultralytics missing, bad or missing weights, a failed
    download) becomes ModelLoadError. ultralytics has no single exception type
    for this, hence the broad except.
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


def assert_target_in_vocabulary(model: object, settings: YoloDetectorSettings) -> None:
    """Refuse a target class the loaded model can never report.

    A typo or a label from another model would otherwise give found=false on
    every frame while looking correctly configured. A model without a readable
    `names` list is let through.
    """

    names = getattr(model, "names", None)
    if isinstance(names, dict):
        vocabulary = {str(value) for value in names.values()}
    elif isinstance(names, (list, tuple)):
        vocabulary = {str(value) for value in names}
    else:
        return
    if not vocabulary or settings.target_class_name in vocabulary:
        return
    listed = ", ".join(sorted(vocabulary)[:40])
    suffix = ", ..." if len(vocabulary) > 40 else ""
    raise ModelLoadError(
        f"target_class_name {settings.target_class_name!r} is not a class this "
        f"model reports, so it could never be found; the model knows "
        f"{len(vocabulary)} classes: {listed}{suffix}"
    )


def detect_objects(image_bytes: bytes, settings: YoloDetectorSettings) -> YoloDetection:
    """Run YOLOv8 on the uploaded image.

    Raises the same ImageDecodeError as the classical backend for bad input.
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
