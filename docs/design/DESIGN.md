# HUD design notes

The look and layout rules the HUD already follows, written down so a new panel
can match them without guessing.

## Idea

A quiet overlay on top of the flight view. The 3D world owns the screen; the
HUD keeps to the edges, uses dark see-through panels with light grey text, and
only the auto-landing prompt uses colour to ask for attention. No gradients,
shadows, blur or animation.

## Colours

There is no shared theme file. Each panel keeps its colours in its own
`@export` block, and the values are the same across panels. Hex is given for
reading only.

| Role | Value | Hex | Used by |
| --- | --- | --- | --- |
| Panel background | `Color(0.05, 0.06, 0.08, 0.72)` | #0D0F14 at 72% | history panel, LiDAR panel |
| Prompt background | `Color(0.05, 0.06, 0.08, 0.78)` | #0D0F14 at 78% | landing prompt / status line |
| Modal background | `Color(0.05, 0.06, 0.08, 0.88)` | #0D0F14 at 88% | settings menu |
| Text | `Color(0.878431, 0.898039, 0.921569, 1.0)` | #E0E5EB | panel titles and rows, hint, menu |
| Panel border | text colour at 50% | | history panel, LiDAR panel, prompt |
| Strong border | text colour at 85% | | FPV panel, settings menu |
| Secondary text | text colour at 80% | | LiDAR panel empty state |
| Readout text | `Color(1, 1, 1, 1)` | #FFFFFF | speed/altitude, landing status |
| Prompt (waiting for input) | `Color(1.0, 0.847059, 0.360784)` | #FFD85C | landing prompt |
| Warning | `Color(1.0, 0.541176, 0.396078)` | #FF8A65 | landing stopped |
| LiDAR boxes in the world | `Color(0.35, 0.85, 1.0, 0.9)` | #59D9FF at 90% | unshaded wireframe boxes |
| Detection box and label | `Color(1.0, 0.290196, 0.290196)` | #FF4A4A | helipad boxes on the FPV feed (18 px) |
| No-signal text | `Color(0.9, 0.9, 0.9, 0.9)` | #E6E6E6 at 90% | "No signal" on the FPV feed |
| Text outline | `Color(0, 0, 0, 0.75)`, size 5 | | text drawn straight over the world |

Text over the 3D world always has either a panel behind it or an outline. The
detection labels on the FPV feed are the one exception (see below).

## Type

- Godot's default theme font. Don't add another font family.
- Sizes (px): 22 readout, 20 menu title, 18 landing prompt, 16 hint and menu
  labels, 14 panel title, 13 panel row.
- Panel titles are upper case ("LIDAR OBJECTS", "DETECTION HISTORY").
- Rows are single lines and don't wrap; the panel is as wide as its longest
  real row.

## Spacing

- 20 px from the screen edge horizontally, 16 px vertically.
- 8 px between stacked panels.
- Panel padding 10 px across, 6 px down. Border 1 px; the FPV panel, landing
  prompt and settings menu use 2 px.
- Square corners, no shadows.

## Layout at 1280×720

```
x:  20                 422          776                    1260
y:  16  speed/alt (300×74)          FPV panel (484×274)
    98  LiDAR panel (402×208)       298 detection history (484×190)

   610        [ landing prompt / status: centred, 64 px from the bottom ]
   676  hint line (x 20–1131, grows with its text)
            settings menu: 420×210, centred (x 430–850, y 255–465)
```

- **Left column** (from x 20): readout, LiDAR panel below it.
- **Right column** (from x = W − 504): FPV panel, history below it, 484 px
  wide.
- **Bottom band** (y ≥ H − 110): only the hint and the landing prompt. The
  prompt is centred and grows with the number of pads. No panel goes above or
  below it; a panel there would cover the pad keys.
- **Settings menu** is a centred modal that comes after the panels in the
  scene, so it draws over them while open. The overlaps that are allowed on
  purpose are listed in `INTENDED_OVERLAPS` in `tests/final_polish_scenario.gd`.
  The LiDAR panel is 402 px wide so that it stays clear of the menu.

## Components

**Panel.** An outer `ColorRect` for the border, an inner `ColorRect` 1 px in
for the background, and a `VBoxContainer` inside the padding with the title,
the empty-state text and the rows. Panels ignore the mouse.

- **Height comes from the content.** Lay out the title and every row the panel
  can show at their real font size and measure it. A fixed height cuts off the
  last rows.
- **Hide rather than overlap.** If the window is too small to keep the panel
  clear of its neighbours, hide it. The LiDAR panel shows from 934×424 up.
- **Reuse rows.** Labels are created once; only their text and visibility
  change.
- **Empty state** always says something ("Press L to scan", "No detections
  yet") and keeps the panel's size, so nothing jumps when rows arrive.

**Status line (landing prompt).** Centred, 64 px from the bottom. Prompt colour
while waiting for a key, warning colour after a landing is stopped, white
otherwise. Only visible when it has something to say.

**Markers in the world.** Wireframe boxes are unshaded and unlit, and a flat
face stays a flat rectangle.

## Motion

None. Panels don't fade or slide; changes show up on the next frame, so there
is nothing to turn off for reduced motion. The noise on the FPV feed shows the
link quality and isn't decoration.

## Accessibility

- Text contrast of at least 4.5:1 against the worst realistic background (a
  panel in front of bright sky). Measured at 1280×720: panel background
  #464A50, row text 7.04:1, LiDAR empty state 5.19:1 (4.61:1 over pure white
  sky).
- Every action has a key except turning the drone, which uses the mouse (keys
  are in the README). Panels don't take focus or react to the mouse.

## Known exceptions

These are known deviations. New panels shouldn't copy them.

- The detection history panel has a fixed height (484×190) and works out its
  row count from that.
- Its empty-state text ("No detections yet") is text colour at 55%: 3.36:1
  over sky, below the 4.5:1 target.
- The detection labels on the FPV feed (red, 18 px) have no background or
  outline.
- The landing status line comes after the settings menu in the scene, so it
  draws over the open menu. At 1280×720 they don't meet (line at y ≥ 610,
  menu at y 255–465).

## Don'ts

- Gradients, blur, shadows, glow.
- Rounded corners and card styling.
- Coloured panel backgrounds; prompt and warning colours are for text only.
- Text over the 3D world with neither background nor outline.
- Animating panels in or out.
- Panels in the bottom band or the middle of the screen; the middle is for the
  modal only.
- New font families, emoji icons.
- Fixed-height panels that don't measure their content.
