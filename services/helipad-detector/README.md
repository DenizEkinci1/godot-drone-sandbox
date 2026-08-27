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
  "confidence": 0.9487
}
```

This exact response is reproducible against the committed fixture; it is not
a hypothetical example.

### A miss

```bash
curl -s -F "file=@tests/fixtures/chase_no_helipad.png;type=image/png" \
  http://127.0.0.1:8000/detect
```

```json
{ "found": false, "box": null, "confidence": 0.0 }
```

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

Every detection parameter lives on one dataclass, `DetectorSettings` in
`app/detector.py`, and the endpoint uses its defaults with no overrides. There
is no configuration file or environment variable for these; changing one
means changing the default in code, which is deliberate - a detector whose
behaviour can silently drift per deployment is harder to reason about than
one whose behaviour is pinned in source and covered by tests.

| Tunable | Default | Governs |
| --- | --- | --- |
| `lower_red_hue` | `(0, 10)` | Low-hue-side red band (OpenCV's 0-179 hue scale) |
| `upper_red_hue` | `(170, 179)` | High-hue-side red band, across the hue wrap point |
| `red_saturation_floor` | `90` | Below this saturation, a pixel is too washed out to count as red |
| `red_value_floor` | `60` | Below this brightness, a pixel is too dark to count as red |
| `white_saturation_ceiling` | `70` | Above this saturation, a pixel is too coloured to count as white |
| `white_value_floor` | `140` | Below this brightness, a pixel is too dark to count as white |
| `min_contour_area` | `200` | Contours smaller than this (in pixels) are treated as noise, not scored |
| `circularity_floor` | `0.88` | Roundness score is 0 at or below this |
| `circularity_ideal` | `1.0` | Roundness score is 1 at or above this |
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

## Checks

Each command below is what the delivery's own validation plan runs; running
them yourself reproduces the same proof.

```bash
# Unit gate: the detector itself, on synthetic images with exact ground
# truth and on the committed real Godot renders.
bash tools/venv.sh python -m pytest -q tests/test_detector.py

# Contract gate: the HTTP layer, driven in-process through the ASGI app.
bash tools/venv.sh python -m pytest -q tests/test_api.py

# Everything together.
bash tools/venv.sh python -m pytest -q

# End-to-end: uvicorn as a real subprocess on a real port, driven over real
# HTTP against every fixture, including the 400 paths. Not run through
# pytest - it starts and stops an actual OS process. Writes
# test-output/E2E1.json.
bash tools/venv.sh python tests/e2e_live_service.py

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
