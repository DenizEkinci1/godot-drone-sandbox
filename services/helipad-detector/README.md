# Helipad Detector

A standalone Python service that finds a red-and-white circular helipad
marker in an uploaded image using classical OpenCV colour and shape rules -
no machine learning model, no GPU. It is independent of the Godot project
this repository also contains: nothing here imports from `scripts/` or
`scenes/`, and nothing there imports from here. The two communicate only in
the sense that a drone's onboard camera frame is exactly the kind of image
this service is built to accept.

## Installation

Requires Python 3.14 (developed and measured against 3.14.6). Confirm the
interpreter `venv.sh` will use before the first run - `python3 --version` -
since it defaults to whatever `python3` resolves to on your `PATH`:

```bash
cd services/helipad-detector
bash tools/venv.sh python -m pytest -q
```

`tools/venv.sh` creates `.venv/` from `requirements.txt` on first use and
rebuilds it whenever `requirements.txt` changes or a previous install did not
finish - you do not need to manage the virtual environment by hand. Prefix
every command below with `bash tools/venv.sh` (from `services/helipad-detector/`)
or `bash services/helipad-detector/tools/venv.sh` (from the repository root)
to run it inside that environment. If `python3` resolves to something other
than 3.14, point `PYTHON_BIN` at the right interpreter before the first run:

```bash
PYTHON_BIN=python3.14 bash tools/venv.sh python -m pytest -q
```

## Running the service

```bash
bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
```

Once it is up, interactive API docs are at `http://127.0.0.1:8000/docs`
(FastAPI's own default; not something this project built or maintains).

## The `/detect` endpoint

`POST /detect`, `multipart/form-data`, exactly one field named `file`
carrying a PNG or JPEG image and nothing else - a request carrying any
additional field, or a second file, is rejected rather than having the extra
field silently ignored. `image/png` and `image/jpeg` (and the non-standard
but sometimes-sent `image/jpg`) are accepted by their declared content type;
a generic or absent type (`application/octet-stream`, or no header at all)
falls through to checking the bytes themselves, so a client that does not
know or will not declare a specific type still works. Every rejection reason
below is a 400 with a `detail` string naming it - none is silent, though they
are not all decided in the same order: the body is read and parsed as
multipart before the file's own content type is checked, so an unsupported
content type on an otherwise-oversized upload surfaces as the size rejection
first.

### A hit

```bash
curl -s -F "file=@tests/fixtures/helipad_top_down.png;type=image/png" \
  http://127.0.0.1:8000/detect
```

```json
{
  "found": true,
  "box": { "x": 475, "y": 195, "width": 330, "height": 330 },
  "confidence": 1.0,
  "target_class_name": "helipad",
  "detections": [
    { "class_name": "helipad", "confidence": 1.0, "box": { "x": 475, "y": 195, "width": 330, "height": 330 } }
  ]
}
```

This exact response is reproducible against the committed fixture; it is not
a hypothetical example.

`target_class_name` is the class THIS service treats as its landing target:
`helipad` for the classical backend, and whatever `YOLO_TARGET_CLASS_NAME` is
set to for the YOLO one. It is always present. A client must filter on it
rather than on a constant of its own - the value is configurable here, so a
client that assumed it got it wrong in both directions: it offered a bus as a
landing pad when the service was aimed elsewhere, and once that was filtered
out it showed nothing at all against a service correctly reporting a find.

`found`/`box`/`confidence` describe the single strongest candidate, exactly as
they always have. `detections` lists every marker that cleared
`confidence_threshold`, strongest first - one entry here because the fixture
holds one marker. A caller tracking several pads at once reads that array; one
that only ever wanted the best answer keeps reading the three fields it always
read, unchanged.

### A miss

```bash
curl -s -F "file=@tests/fixtures/chase_no_helipad.png;type=image/png" \
  http://127.0.0.1:8000/detect
```

```json
{ "found": false, "box": null, "confidence": 0.0, "target_class_name": "helipad", "detections": [] }
```

`detections` is present and empty rather than absent, so a caller never has to
tell "no markers in this frame" apart from "this backend does not report them".

`box` is `null` exactly when `found` is `false`, never a zero-sized or
placeholder rectangle. `confidence` is always in `[0, 1]`; there is no
separate error field baked into a 200 response - a broken upload is a 400
response, not a 200 that merely happens to say `found: false`, so a caller
never has to guess which kind of "no" it received.

### 400 responses

The upload was empty, too large, an unsupported format, or bytes that will
not decode as a PNG or JPEG:

```bash
curl -s -o /dev/null -w "%{http_code}\n" -F "file=@/dev/null;type=image/png" \
  http://127.0.0.1:8000/detect
# 400
```

```json
{ "detail": "the upload was empty" }
```

Every 400 carries a `detail` string naming the specific reason - among them:
an empty upload, the byte ceiling exceeded, an unsupported content type, a
field other than `file` present, more than one file, a malformed multipart
body, or the underlying decode failure message - so a caller can log or
branch on why the request failed rather than only that it did.

## Tunables

Every classical-backend detection parameter lives on one dataclass,
`DetectorSettings` in `app/detector.py`, and the endpoint uses its defaults
with no overrides. There is no configuration file or environment variable for
these; changing one means changing the default in code, which is deliberate -
a detector whose behaviour can silently drift per deployment is harder to
reason about than one whose behaviour is pinned in source and covered by
tests. (`DETECTOR_BACKEND` and the YOLO-specific settings below are a
different kind of setting entirely - which detection engine runs, not how it
scores what it sees - and are deliberately environment-variable-driven; see
"Detection backends" below.)

| Tunable | Default | Governs |
| --- | --- | --- |
| `lower_red_hue` | `(0, 10)` | Low-hue-side red band (OpenCV's 0-179 hue scale) |
| `upper_red_hue` | `(170, 179)` | High-hue-side red band, across the hue wrap point |
| `red_saturation_floor` | `90` | Below this saturation, a pixel is too washed out to count as red |
| `red_value_floor` | `60` | Below this brightness, a pixel is too dark to count as red |
| `white_saturation_ceiling` | `70` | Above this saturation, a pixel is too coloured to count as white |
| `white_value_floor` | `140` | Below this brightness, a pixel is too dark to count as white |
| `min_contour_area` | `200` | Contours smaller than this (in pixels) are not scored. A detection rule, not only a work bound - see below |
| `ellipse_deviation_base` | `0.008` | Size-independent part of the shape budget; carries compression noise |
| `ellipse_deviation_raster_slack` | `0.40` | Divided by the fitted ellipse's semi-minor axis; carries the pixel staircase, which grows as a fraction of a shrinking marker |
| `ideal_deviation_fraction` | `0.55` | Fraction of that ceiling below which the shape scores full marks |
| `max_elongation` | `2.0` | Longest-over-shortest axis of the fitted ellipse; effectively how far off-axis the marker is still found |
| `white_ring_target` | `0.50` | Fraction of the ring outside the red core that must read white for full ring score |
| `ring_search_multiple` | `1.25` | How far past the red core's radius the white rim is searched, and how far the reported box may grow |
| `ring_floor_weight` | `0.30` | Minimum share of the roundness score a marker keeps even with no white ring at all |
| `confidence_threshold` | `0.5` | Below this combined score, the answer is `found: false` |
| `max_upload_bytes` | `8388608` (8 MiB) | Uploads larger than this are refused before any decoding is attempted |
| `max_decoded_pixels` | `40000000` | Images that declare or decode to more pixels than this are refused |

The reasoning behind each value - what was measured, what was tried and
rejected - is in the comments beside each field in `app/detector.py` and in
`tests/test_detector.py`'s `TestTunablesGovernTheOutcome`, which pins that
every one of them actually changes the outcome it claims to.

### Viewing angle, and what bounds it

The shape rule measures how far the contour strays from the ellipse fitted to
it, not how close it is to a circle. That distinction is what lets the marker
be found off-axis at all: a circle seen from an angle projects to an ellipse,
so a circle-based measure reports how square-on the camera is rather than what
it is looking at. Measured, the earlier one held to 20 degrees off vertical and
died at 25; this one holds to about 60.

Sixty is a deliberate stopping point, not a tuning accident. **An oblique circle
and a genuine ellipse are the same image**, and no shape measure can separate
them - measured, the red-ellipse negative fixture reads an elongation of 2.570
and the real marker at 70 degrees reads 2.596. `max_elongation` is therefore a
straight trade: raising it finds the marker from further off-axis and starts
accepting elongated red objects, lowering it does the reverse.

### Where the small end is decided

`min_contour_area` is a detection rule, not just a cost control. The shape
budget grows as 1/r to track a shrinking marker's own rasterisation noise, and
the same allowance that lets a distant helipad through lets any small round red
thing through with it: measured, a 7-pixel confetti dot scores a perfect 1.0
once the area bound is lifted. That is not a defect to tune away - below a few
pixels across, a dot really is a circle - so the area bound carries the rule at
that end, and it is the number to change if small red objects start being
reported.

## Detection backends

`/detect` can run on either of two backends, chosen by `DETECTOR_BACKEND`
once when the process starts - never per request, and never without a
restart. The default, and the only backend that existed before this feature,
is `classical`.

| Value | Behaviour |
| --- | --- |
| `classical` (default, or unset) | The OpenCV pipeline above. Same tuning and same scoring; it now reports every marker it finds rather than only the best one. |
| `yolo` | Real [YOLOv8](https://docs.ultralytics.com/models/yolov8/) inference via the `ultralytics` package. |

```bash
# Classical (default) - no environment variable needed.
bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000

# YOLO, with the stock pretrained model - auto-downloaded and cached by
# ultralytics on first use.
DETECTOR_BACKEND=yolo bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
```

If `DETECTOR_BACKEND=yolo` is set, the model is loaded once, eagerly, before
the process ever accepts a connection - a missing weights file, a corrupt
checkpoint, or a failed download makes the whole process refuse to start,
with the reason on stderr, rather than serving requests until the first one
happens to fail. Switching back to `classical` needs nothing but unsetting
the variable and restarting; nothing about the classical path is touched by
this feature at all.

### YOLO settings

| Environment variable | Default | Governs |
| --- | --- | --- |
| `YOLO_MODEL_PATH` | `yolov8n.pt` | A bare `ultralytics` model name (auto-downloaded) or a path to a local/fine-tuned `.pt` weights file - this is how you point the service at a model produced by the fine-tuning guide below. |
| `YOLO_CONFIDENCE_THRESHOLD` | `0.25` | Matches `ultralytics`' own documented default; a candidate box below this confidence is discarded by the model itself, before this service ever sees it. |
| `YOLO_TARGET_CLASS_NAME` | `helipad` | Which class name in the model's own class list is summarized into the response's `found`/`box`/`confidence` fields (see below). The stock pretrained model has no such class, so `found` is always `false` until a model trained with that class is configured. |

### Response shape: additive, backward compatible

Both backends answer with the same five fields, so a consumer reads one shape
regardless of which one is running. `found`/`box`/`confidence` continue to mean
what they always meant - "was the one thing this service is looking for found,
and where" - `target_class_name` says what that one thing IS for this
deployment, and `detections` carries everything the answering backend saw.

For the classical backend that is every red-and-white marker above
`confidence_threshold`, each named `helipad`. For the YOLO backend it is every
class the model reports, not only the configured target, so a stock pretrained
model is useful for general detection immediately:

```json
{
  "found": false,
  "box": null,
  "confidence": 0.0,
  "target_class_name": "helipad",
  "detections": [
    { "class_name": "bus", "confidence": 0.8729, "box": { "x": 23, "y": 231, "width": 782, "height": 526 } },
    { "class_name": "person", "confidence": 0.8653, "box": { "x": 48, "y": 399, "width": 197, "height": 504 } }
  ]
}
```

This is the actual response the stock model gives on `bus.jpg` (the sample
image `ultralytics` ships with, also used by `tests/test_yolo_detector.py`
and `tests/e2e_backend_switch.py`) - a real bus and real people, genuinely
detected, with no helipad-specific training at all. `found`/`box`/`confidence`
still mean exactly what they meant before: "was the one thing this service
cares about (`YOLO_TARGET_CLASS_NAME`) found, and where". `detections` is
additive and new: every object the model found, regardless of whether it
matches the target class - which is what makes a stock model immediately
useful for general-purpose object detection (vehicles, people, and whatever
else its 80 COCO classes cover) before any fine-tuning happens.

### Lisans notu (AGPL-3.0)

`ultralytics` (and the YOLOv8 weights it distributes) is licensed under
[AGPL-3.0](https://github.com/ultralytics/ultralytics/blob/main/LICENSE), not
the permissive licenses the rest of this service's dependencies use. AGPL-3.0
has a network-use clause: if this service is run so that other people can
interact with it over a network, the AGPL's source-availability obligations
can apply to the service as a whole, not only to `ultralytics` itself. This
was flagged and knowingly accepted for this project's current local/personal
use during discovery for this feature; anyone deploying this service more
broadly - especially publicly, or as part of a commercial product - should
review AGPL-3.0's terms themselves, or look at
[Ultralytics' Enterprise license](https://www.ultralytics.com/license) as the
commercial alternative. This is not legal advice, only a pointer to where the
decision lives.

## Fine-tuning a custom helipad model

The stock pretrained model (above) has never seen a helipad; `YOLO_TARGET_CLASS_NAME=helipad`
against it will always report `found: false`. This section is a real,
followable path to a model that can say `found: true` - it does not ship a
trained model itself, only the steps to produce one.

### 1. Collect and label images

You need real (or realistic) images of the helipad marker, photographed or
rendered from a range of distances, angles, and lighting - the wider the
range, the better the model generalizes beyond your exact examples. Godot's
own `tests/render_probe.gd` and `tests/fpv_render_probe.gd` in the sibling
project already show one way to capture real rendered frames from this
project's own helipad if you want a starting set with zero photography.

Label each image with a bounding box around the marker using any tool that
exports the [YOLO label
format](https://docs.ultralytics.com/datasets/detect/) - one `.txt` file per
image, one line per box: `<class_id> <x_center> <y_center> <width> <height>`,
all four coordinates normalized to `0..1` of the image size.
[LabelImg](https://github.com/HumanSignal/labelImg) and
[CVAT](https://www.cvat.ai/) both export this format directly.

### 2. Lay out the dataset

Ultralytics expects a specific directory shape and a `data.yaml` describing
it:

```
helipad_dataset/
├── data.yaml
├── images/
│   ├── train/   # most of your labeled images
│   └── val/     # a held-out slice, not used for training itself
└── labels/
    ├── train/   # one <name>.txt per image in images/train/, same filename
    └── val/     # one <name>.txt per image in images/val/, same filename
```

```yaml
# helipad_dataset/data.yaml
path: helipad_dataset
train: images/train
val: images/val
names:
  0: helipad
```

`names` must include `helipad` (or whatever value you plan to set
`YOLO_TARGET_CLASS_NAME` to) at whatever index your label files use as
`<class_id>` - index `0` above, matching a single-class dataset.

### 3. Train

```bash
bash tools/venv.sh yolo detect train \
  model=yolov8n.pt \
  data=helipad_dataset/data.yaml \
  epochs=100 \
  imgsz=640
```

`ultralytics` installs a `yolo` command-line tool alongside the Python
package; `model=yolov8n.pt` starts from the same stock weights this service
uses by default rather than training from scratch, which needs far less data
and time to reach a useful result. This writes a `runs/detect/train/`
directory containing `weights/best.pt` - the fine-tuned checkpoint - along
with training curves and validation images you can inspect to judge whether
it is ready.

### 4. Point the service at it

```bash
YOLO_MODEL_PATH=/absolute/path/to/runs/detect/train/weights/best.pt \
DETECTOR_BACKEND=yolo \
bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
```

If `helipad` is the only class in your dataset, `YOLO_TARGET_CLASS_NAME`
does not need to change from its default. `/detect` will now report
`found: true` with a real box and confidence whenever the fine-tuned model
recognizes the marker - and `detections` will only ever contain that one
class, since a single-class dataset produces a single-class model.

## Checks

Each command below is what the delivery's own validation plan runs; running
them yourself reproduces the same proof.

```bash
# Unit gate: the detector itself, on synthetic images with exact ground
# truth and on the committed real Godot renders.
bash tools/venv.sh python -m pytest -q tests/test_detector.py

# Contract gate: the HTTP layer, driven in-process through the ASGI app,
# including the YOLO-backend dispatch tests (which reload the app module
# with DETECTOR_BACKEND set, then reload it back afterward).
bash tools/venv.sh python -m pytest -q tests/test_api.py

# YOLO backend unit gate: real (fast) inference against the ultralytics
# package's own bundled sample image, settings validation, model-load
# failure handling.
bash tools/venv.sh python -m pytest -q tests/test_yolo_detector.py

# Everything together.
bash tools/venv.sh python -m pytest -q

# End-to-end: uvicorn as a real subprocess on a real port, driven over real
# HTTP against every fixture, including the 400 paths. Not run through
# pytest - it starts and stops an actual OS process. Writes
# test-output/E2E1.json by default.
bash tools/venv.sh python tests/e2e_live_service.py

# The same run, writing somewhere else. Several tasks in this repository name
# their primary scenario E2E1 and so write the same artifact; a caller that
# needs its own says so, rather than racing them. The default above is left
# alone because sealed contracts bind it.
bash tools/venv.sh python tests/e2e_live_service.py \
  --evidence-name MULTI-TARGET-E2E2.json --scenario-id E2E2

# End-to-end backend switch: the service started four times as real
# subprocesses - classical, yolo at its default target, yolo aimed at a
# non-default class, and a misconfigured yolo - proving the classical path
# answers exactly the five documented fields and leaks nothing beyond them, the
# yolo path returns real detections on a real photo, the declared target
# follows YOLO_TARGET_CLASS_NAME rather than being a constant, and a
# misconfigured yolo backend fails the process to start rather than serving
# requests. It no longer claims the
# classical response is byte-for-byte unchanged: the multi-target task added
# `detections` to it, with sign-off, and this gate was rewritten to assert the
# new shape. Writes test-output/E2E1.json by default; pass
# --evidence-name to run it as a check without overwriting that artifact.
bash tools/venv.sh python tests/e2e_backend_switch.py

# Regression on the Godot project this service lives beside (run from the
# repository root, not from services/helipad-detector/).
bash tools/godot.sh --headless --path . --script res://tests/static_check.gd
```

## Fixtures

`tests/fixtures/` holds three real Godot renders (not synthetic test images):
`helipad_top_down.png` (a marker, viewed from directly above), and
`chase_no_helipad.png` / `fpv_panel_no_helipad.png` (two camera views with the
helipad far outside the frame). `ground_truth.json` records the expected
result for each and, in full, how that result was derived - camera-geometry
projection for the marker's box, an independent colour-threshold pixel scan
for the two absences - so the ground truth does not come from the detector it
is used to test.
