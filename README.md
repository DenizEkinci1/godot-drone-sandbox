# Drone Flight Sandbox

A small drone sim in Godot 4. You fly a quadcopter around a test town with the
keyboard and mouse, watch its onboard camera in a corner panel, and let it find
and land on helipads by itself.

The drone is a kinematic `CharacterBody3D` with no gravity: let go of the keys
and it stops and hovers. It leans forward when flying forward and banks when
strafing, but the lean is visual only.

Built and tested with Godot 4.7.2 on macOS.

## Running it

Open Godot, choose **Import**, pick `project.godot` in this folder and press
**Run Project** (F5). Or from a terminal:

```bash
bash tools/godot.sh --path .
```

`tools/godot.sh` looks for Godot in the Steam library, `~/Applications`,
`/Applications` and then on `PATH`. To use a specific binary:

```bash
GODOT_BIN=/Applications/Godot.app/Contents/MacOS/Godot bash tools/godot.sh --path .
```

Helipad detection needs the small Python service in `services/helipad-detector`
(see [its README](services/helipad-detector/README.md)). Start it like this and
leave it running while you play:

```bash
cd services/helipad-detector
bash tools/venv.sh uvicorn app.main:app --host 127.0.0.1 --port 8000
```

Without it the game still runs; the camera panel just shows "No signal".

## Controls

| Key | Action |
| --- | --- |
| `W` `A` `S` `D` | Move, relative to where the nose points |
| `Q` / `E` | Climb / descend |
| Mouse (left/right) | Turn the drone |
| Mouse (up/down) | Tilt the chase camera only |
| `Shift` | Boost |
| `R` | Back to the start, above the helipad |
| `Esc` | Release the mouse; click to capture it again |
| `Tab` | Settings menu (the game keeps running) |
| `↑` / `↓` | Tilt the onboard camera |
| `1` … `9` | Auto-land on the pad with that number |
| `X` | Cancel an auto-landing |
| `L` | LiDAR: tap to scan once, hold to keep scanning |
| `O` | Put a car-sized test obstacle on the main helipad, or take it away |

Keys are InputMap actions in `project.godot` and use physical key codes, so
WASD stays in the same place on non-QWERTY layouts.

## What's in it

### Flight

- No gravity. Vertical speed only changes with `Q`/`E` and drops back to zero.
- Horizontal speed never goes over `max_speed × boost_multiplier`. Letting go
  of `Shift` doesn't cut speed at once; it bleeds off at the deceleration rate.
- Everything moves through `move_and_slide()`, so the ground, buildings, trees
  and pads stop the drone. There is no damage.
- The chase camera sits on a `SpringArm3D` and pulls in when something is in
  the way.

The flight settings are exported on the `Drone` node (`DroneController`) and
can be changed in the inspector:

| Setting | Default | |
| --- | --- | --- |
| `max_speed` | 18 | top horizontal speed without boost (m/s) |
| `acceleration` / `deceleration` | 45 / 30 | m/s² |
| `vertical_speed` | 9 | climb and descent speed (m/s) |
| `boost_multiplier` | 1.8 | speed cap multiplier while `Shift` is held |
| `yaw_sensitivity` / `pitch_sensitivity` | 0.12 | degrees per mouse pixel |
| `max_tilt_degrees` | 18 | visual lean at full speed |
| `camera_distance` / `camera_height` | 6 / 1.1 | chase camera arm (m) |

`camera_distance` and `camera_height` are applied when the game starts, so the
arm looks too short when you open `drone.tscn` in the editor. That's expected.

### The world

A flat ground plane, fifteen buildings, sixteen trees, a simple road network
and six parked cars. The main helipad is in the middle; three more sit on
rooftops at 12 m, 20 m and 34 m. Roads are mesh only (no collision), so they
don't get in the way of the downward rays the landing code uses. None of the
cars is red, because the detector looks for red and white.

The helipad marking is plain mesh geometry, no textures. The altitude on the
HUD is measured from the ground plane, not from whatever is below the drone.

### Onboard camera

A second camera on the drone's nose renders into its own `SubViewport`, shown
in the panel at the top right. It is attached to the leaning part of the
drone, so the picture tilts with it; there's no gimbal. A light scanline and
noise shader sits on top.

The rig also encodes the current frame to PNG four times a second (2–5,
adjustable) on a worker thread and keeps the last eight in a ring buffer.
`capture_now()` does the same synchronously and returns the bytes; it costs
about 10 ms at 320×180, so don't call it every frame. Frames are only kept in
memory and sent to the detection service, never written to disk.

`tests/fpv_render_probe.gd` measures the cost: about 0.3 ms of render time per
frame and no dropped frames on the development machine.

### Helipad detection

`HelipadDetectionClient` posts the latest camera frame to the detection
service every 0.3 s. Each pad it finds gets a box and a label like
`2 · 87%`: the number is the key that lands there, the percentage is the
service's confidence. Up to nine pads are numbered; a tenth is still drawn,
without a number.

Numbers stick to their pad between polls (boxes are matched to the closest
box from the previous poll) and are only released after the pad hasn't been
seen for 3.5 s. That has to stay longer than the auto-landing's own 3 s
timeout, and `tests/static_check.gd` checks it does.

The service decides which class counts as a landing target and says so in
every response (`target_class_name`). If it can't be reached, the panel shows
"No signal" and recovers by itself when the service comes back.

### Signal loss, settings and history

The camera link gets worse with distance from the main helipad: clean up to
100 m, gone at 180 m. Short random dropouts happen too. While the link is
down, the picture breaks up and detection pauses, so a stale box never hangs
over a dead feed.

`Tab` opens a settings menu with the detection interval (50 ms to 1 s) and the
camera resolution (160×90, 320×180, 640×360). Changes apply at once and are
saved to `user://settings.cfg`. A missing or broken file falls back to
defaults.

Below the camera panel, a history panel lists recent sightings. One unbroken
sighting is one row with the best confidence seen; losing the pad and finding
it again starts a new row. It keeps the last 50.

### Auto-landing

When pads are in view, a prompt appears at the bottom:
`Helipad detected — pick a pad to land on: [1] [2]`. Nothing moves until you
press one of those numbers. Then the HUD shows each stage:

1. "Approaching": the drone turns toward the pad and flies to a point above
   it at the same height.
2. "Landing": it locks the target and descends, slowing down near the deck.
3. "Landing complete": it touches down and hands control back.

During the landing the flight keys, the mouse and the camera tilt keys do
nothing. `X` cancels at any time.

The target is found by casting a ray from the onboard camera through the
centre of the detected box and taking the point where it hits the world. In
testing, the target ends up within about 2 m of the centre of a 7 m pad. Boxes
cut off by the frame edge are ignored, since their centre isn't the pad's
centre.

The landing stops safely when one of these happens. Apart from `X`, the HUD
shows it as `Landing stopped — <reason>`:

| What happened | Message |
| --- | --- |
| You pressed `X` | Landing cancelled |
| No detection for 3 s while approaching | Target lost from view |
| The target moved more than 12 m at once, or 15 m in total | Target position jumped |
| No progress (1 m) for 6 s | Can't reach the target |
| LiDAR sees something on the pad | Obstacle on the pad |

Touchdown needs three things: low enough over the target, close enough
sideways, and an actual surface under the drone. The last one stops it from
"landing" in mid-air just past the edge of a roof.

The autopilot only goes down, never up, so a pad that isn't below the drone is
never offered.

### Landing-zone check

During an auto-landing the LiDAR scans on its own, and `LandingZoneMonitor`
looks at the pad after every scan. At least four points more than 0.3 m above
the deck, within 8 m of the target, count as an obstacle and stop the landing.
The deck height comes from the scan itself, so if the target ends up on a car
roof, the car still counts as an obstacle.

When the descent starts, the onboard camera (and the LiDAR with it) turns to
look straight down. The whole zone is in view at the start of the descent and
at 10 m; at 3 m only about 40% of it is. The landing scan runs at 5 Hz instead
of 10 to stay within the frame budget. `O` puts a test car on the main helipad
so you can try it.

### LiDAR

The LiDAR scans what the onboard camera sees: 128 × 48 rays across the
camera's field of view, spread over six frames (10 Hz). Ground points are
removed, the rest are grouped into clusters, and each cluster gets a 3D box in
the world and a row in the panel at the top left, nearest first. Clustering
runs on a worker thread. Clusters have no labels: the LiDAR doesn't know what
it hit.

## Tests

Every test runs the real engine and the real scenes.
There are 19 test commands: 10 headless and 9 that need a window.
`tests/static_check.gd` counts the commands below and fails if that line is
wrong.

```bash
# Headless
bash tools/godot.sh --headless --path . --script res://tests/static_check.gd
bash tools/godot.sh --headless --path . --script res://tests/flight_unit_test.gd
bash tools/godot.sh --headless --path . --script res://tests/flight_scenario.gd
bash tools/godot.sh --headless --path . --script res://tests/fpv_unit_test.gd
bash tools/godot.sh --headless --path . --script res://tests/fpv_scenario.gd
bash tools/godot.sh --headless --path . --script res://tests/helipad_detection_unit_test.gd
bash tools/godot.sh --headless --path . --script res://tests/auto_landing_unit_test.gd
bash tools/godot.sh --headless --path . --script res://tests/final_polish_unit_test.gd
bash tools/godot.sh --headless --path . --script res://tests/landing_zone_unit_test.gd
bash tools/godot.sh --headless --path . --script res://tests/lidar_unit_test.gd

# In a window
bash tools/godot.sh --path . --script res://tests/render_probe.gd
bash tools/godot.sh --path . --script res://tests/fpv_render_probe.gd
bash tools/godot.sh --path . --script res://tests/helipad_detection_scenario.gd
bash tools/godot.sh --path . --script res://tests/auto_landing_scenario.gd
bash tools/godot.sh --path . --script res://tests/multi_target_scenario.gd
bash tools/godot.sh --path . --script res://tests/final_polish_scenario.gd
bash tools/godot.sh --path . --script res://tests/landing_zone_scenario.gd
bash tools/godot.sh --path . --script res://tests/lidar_scenario.gd
bash tools/godot.sh --path . --script res://tests/soak_probe.gd
```

A few notes:

- `auto_landing_unit_test` flies full landings in real time and takes about
  five minutes. `soak_probe` runs for ten minutes on purpose.
- `helipad_detection_scenario` starts the detection service itself, so it
  needs the service's virtual environment (run its tests once to create it).
- Windowed tests are less reliable when the window is hidden or minimised.
- Tests never read your saved settings; they load the scene through
  `tests/shipped_scene.gd`, which points the settings file somewhere else.
- Reports and screenshots go to `test-output/`. Most windowed tests take
  `-- --evidence-name <name>.json` to write a different file.

The detection service has its own tests:

```bash
cd services/helipad-detector
bash tools/venv.sh python -m pytest -q
```

## Project layout

```
project.godot        project settings and input actions
scenes/              main world, drone, helipad, camera panel
scripts/             all game code (one script per node)
shaders/             camera panel effect
tests/               test scripts (see above)
tools/godot.sh       finds Godot and runs it
services/helipad-detector/   the Python detection service
docs/design/DESIGN.md        HUD colours, sizes and layout rules
```

## Known limitations

- An obstacle that moves onto the pad during the last metre of the descent
  may not be seen: with the camera pointing straight down, a car 3.5 m from
  the centre is outside the view at about 1 m above the deck. From 2 m up it
  is seen on every pad.
- The target ray rejects walls but not flat roofs. If a flat-roofed building
  is between the camera and the pad, the target can land on the roof. The
  "target position jumped" rule and the prompt only showing while the pad is
  in view are what catch this.
- The approach is a straight line with no obstacle avoidance.
- The LiDAR can merge a car parked within about 2–3.5 m of a wall into the
  wall's cluster.
- No sound and no damage model. The only menu is the settings panel.
- Capturing frames needs a rendering device. Headless, `capture_now()`
  returns an empty buffer and warns once.
- The camera panel hides itself when the window is too narrow for it to sit
  clear of the speed readout (below 844 px wide by default).
- The detection service address can only be changed through the exported
  default, not in game.

## License

MIT, see [LICENSE](LICENSE). Third-party notes, including the AGPL-3.0
ultralytics package used by the optional YOLO backend, are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
