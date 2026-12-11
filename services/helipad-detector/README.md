# Helipad Detector

A small FastAPI service that finds the red-and-white helipad marker in an
image. By default it uses plain OpenCV colour and shape rules, with no model
and no GPU. An optional backend runs YOLOv8 instead.

The game sends its onboard camera frames here, but the service doesn't depend
on the Godot project and can be used on its own.

## Setup

Needs Python 3.14 (tested with 3.14.6).

```bash
cd services/helipad-detector
bash tools/venv.sh python -m pytest -q
```

`tools/venv.sh` creates `.venv/` from `requirements.txt` the first time and
rebuilds it when the requirements change, then runs the given command inside
it. Use it in front of every command below. If `python3` isn't 3.14, set
`PYTHON_BIN` (for example `PYTHON_BIN=python3.14`) before the first run.

## Running

```bash
bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
```

API docs are at `http://127.0.0.1:8000/docs` once it's running.

## `POST /detect`

Send `multipart/form-data` with exactly one field, `file`, holding a PNG or
JPEG.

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

- `found`, `box` and `confidence` describe the strongest match for
  `target_class_name`. `box` is `null` when `found` is false.
- `detections` lists everything found (strongest first for the classical
  backend). It is an empty list, not missing, when nothing was found.
- `target_class_name` is the class this service treats as a landing target:
  always `helipad` for the classical backend, `YOLO_TARGET_CLASS_NAME` for
  YOLO. Clients should filter on this field rather than hard-coding a name.

A frame with no marker gives
`{"found": false, "box": null, "confidence": 0.0, "target_class_name": "helipad", "detections": []}`.

Bad requests get a 400 with a `detail` message: an empty upload, a file over
8 MiB, an unsupported type, extra fields or files, a broken multipart body, or
an image that won't decode. A generic content type such as
`application/octet-stream` is fine; the bytes are checked instead.

## How the classical detector works

It looks for red regions, fits an ellipse to each, and scores how closely the
outline follows that ellipse. It then checks for a white ring around the red.
Confidence is the shape score times the ring factor, and anything under 0.5 is
not reported.

Fitting an ellipse rather than a circle is what lets it find the marker from
an angle. It works up to about 60° off vertical. Past that, a tilted circle
looks the same as an oval red object, so `max_elongation` (2.0) trades viewing
angle against false positives.

All settings live in `DetectorSettings` in `app/detector.py`. There's no config
file; change the defaults in code. The main ones:

| Setting | Default | |
| --- | --- | --- |
| `confidence_threshold` | 0.5 | minimum score to report |
| `max_elongation` | 2.0 | longest over shortest ellipse axis |
| `min_contour_area` | 200 | smallest red region scored (area in pixels); below this, any round red dot would pass |
| `white_ring_target` | 0.50 | share of the ring that must be white for full marks |
| `ring_search_multiple` | 1.25 | how far past the red core the white ring is searched |
| `max_upload_bytes` | 8 MiB | larger uploads are refused before decoding |
| `max_decoded_pixels` | 40,000,000 | larger images are refused |

The colour thresholds and the rest are documented next to each field.

## YOLO backend

```bash
DETECTOR_BACKEND=yolo bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
```

The backend is picked once at startup. With `yolo`, the model loads before the
server accepts connections, so a missing or broken model stops the process
instead of failing later.

| Variable | Default | |
| --- | --- | --- |
| `YOLO_MODEL_PATH` | `yolov8n.pt` | a model name (downloaded on first use) or a path to your own `.pt` |
| `YOLO_CONFIDENCE_THRESHOLD` | 0.25 | ultralytics' own default |
| `YOLO_TARGET_CLASS_NAME` | `helipad` | the class reported in `found`/`box`/`confidence` |

If you set `YOLO_TARGET_CLASS_NAME` yourself and the model has no such class,
the service refuses to start. The stock model doesn't know helipads, so with
the default `found` stays false until you train one. It still reports its 80
COCO classes in `detections`, which is handy for trying things out.

Ultralytics and its weights are AGPL-3.0. Read
[THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md) before using this
backend anywhere other than your own machine.

### Training a helipad model

1. Collect images of the marker from different heights, angles and light.
   `tests/render_probe.gd` and `tests/fpv_render_probe.gd` in the game already
   save rendered frames you can start from.
2. Label them in [YOLO format](https://docs.ultralytics.com/datasets/detect/)
   (one `.txt` per image, `<class> <x> <y> <w> <h>`, normalised).
   [LabelImg](https://github.com/HumanSignal/labelImg) and
   [CVAT](https://www.cvat.ai/) both export it.
3. Lay out the dataset:

   ```
   helipad_dataset/
     data.yaml
     images/train/  images/val/
     labels/train/  labels/val/
   ```

   ```yaml
   path: helipad_dataset
   train: images/train
   val: images/val
   names:
     0: helipad
   ```

4. Train, starting from the stock weights:

   ```bash
   bash tools/venv.sh yolo detect train model=yolov8n.pt data=helipad_dataset/data.yaml epochs=100 imgsz=640
   ```

5. Point the service at the result:

   ```bash
   YOLO_MODEL_PATH=/absolute/path/to/runs/detect/train/weights/best.pt \
   DETECTOR_BACKEND=yolo \
   bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
   ```

## Tests

```bash
bash tools/venv.sh python -m pytest -q
```

That covers the detector (`test_detector.py`), the HTTP layer
(`test_api.py`) and the YOLO backend (`test_yolo_detector.py`, real inference
on the sample image that ships with ultralytics).

Two more scripts start the service as a real process and talk to it over
HTTP. They run on their own, not through pytest, and write a JSON report to
`test-output/` at the repository root:

```bash
bash tools/venv.sh python tests/e2e_live_service.py
bash tools/venv.sh python tests/e2e_backend_switch.py
```

`e2e_backend_switch.py` needs the YOLO weights, which ultralytics downloads on
first use.

## Fixtures

`tests/fixtures/` has three screenshots from the game: `helipad_top_down.png`
(the marker from straight above) and two frames with no helipad in view.
`ground_truth.json` gives the expected answer for each and how it was worked
out. The box comes from the camera geometry, not from the detector.
