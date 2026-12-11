# Third-party notices

Everything in this repository was written for this project. The game scenes
are built from Godot's primitive meshes, the shader is original, and the three
images in `services/helipad-detector/tests/fixtures/` are screenshots of this
game. There are no third-party models, textures, sounds or fonts.

The project depends on the software below. None of it is copied into the
repository: Godot is installed separately, and the Python packages come from
`services/helipad-detector/requirements.txt`. The licenses were read from each
installed package's own metadata.

| Software | Version | License | Used for |
| --- | --- | --- | --- |
| Godot Engine | 4.7.2 | MIT | Game engine |
| FastAPI | 0.141.1 | MIT | Detection service API |
| Uvicorn | 0.52.4 | BSD-3-Clause | Runs the service |
| python-multipart | 0.0.32 | Apache-2.0 | Image uploads |
| opencv-python-headless | 5.0.0.93 | Apache-2.0 (bundled components are listed in its `LICENSE-3RD-PARTY.txt`) | Classical detector |
| NumPy | 2.5.2 | BSD-3-Clause, with parts under 0BSD, MIT, Zlib and CC0-1.0 | Image arrays |
| Ultralytics | 8.4.131 | AGPL-3.0 | Optional YOLO backend |
| pytest | 9.1.1 | MIT | Service tests |
| HTTPX | 0.28.1 | BSD-3-Clause | Service tests |

## Ultralytics and AGPL-3.0

The service uses the classical OpenCV detector by default. Setting
`DETECTOR_BACKEND=yolo` switches to a YOLOv8 model loaded through
`ultralytics`, which downloads `yolov8n.pt` on first use. Both the package and
those weights are AGPL-3.0. Neither is stored in this repository.

Running the YOLO backend on your own machine is fine. If you let other people
use it over a network, or ship it inside a product, AGPL-3.0 can require you to
publish the source of the whole service. Ultralytics sells an Enterprise
license for closed-source use.

This is a summary, not legal advice.
