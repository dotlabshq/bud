# Look and motion

Measurements are in points for a reference Dock that is **60** high. For a Dock of height `H`, every length is multiplied by `s = H / 60`.
The engine works in this 60-point space; `s` is applied only when drawing.
`D` is the right edge of the Dock's glass and `CY` its vertical center. In the reference D=290, CY=132. y grows downward.

`reference/reference.html` is the source of truth. If something disagrees: reference HTML > `golden.json` > this file.

## Drops
There are always five drops, hidden inside the Dock when idle: `0` Claude, `1` Codex, `2-4` droplets.
All are capsules: corner radius = height / 2. `x`, `y` is the center.

### Goals
| State | Claude width | Codex width | Droplets |
|---|---|---|---|
| `idle` | in the Dock | in the Dock | in the Dock |
| `work` | 44 | 44 | visible |
| `open` (hover) | 178 | 104 | visible |
| `ask` (permission) | 170 | 44 | visible |
| `done` | 44 | 44 | in the Dock |

- Goal inside the Dock: `x = D - 26`, `y = CY`, `w = h = 40` (16 for droplets).
- Claude: the left edge is **always** `D + 30`, height 44, so it only grows to the right.
- Codex, when working: left edge = Claude's right edge + 16, height 44. Otherwise inside the Dock.
- Droplet `i` (0, 1, 2): 18x18, with `R` the right edge of the last large drop:
  `x = min(D + 374, R + 22 + (i > 1 ? 24 : 0))`, `y = CY + [-11, +13, -2][i]`. At most three are drawn.

## Motion
**60 fixed ticks** per second. Accumulate the time between frames and take one step per 1/60 s. A frame counts as at most 0.1 s.

For each drop, separately for `x, y, w, h`:
```
v     = (v + (goal - value) * 0.055) * 0.79
value = value + v
```
- Velocity is **not** reset when the goal changes. That is where the fluid feel comes from.
- `idle -> work`: passes the edge at tick 7 (about 0.12 s), reaches its farthest point at tick 16 (0.27 s, x=352.85 for a goal of 342), and settles around tick 45.

### Stretch (drawing only, never changes the engine's values)
```
q = min(10, |vx| * 0.9)
drawn w = w + q
drawn h = h - q * 0.7
```

### Liquid
- The visible level moves every tick: `l = l + (limit - l) * 0.1`. `limit` is the **used** percentage of the 5-hour window.
- Drawn inside a capsule mask 7 smaller than the drawn drop (3.5 on each side).
- `h' = drawn h - 7`, `top = y + h'/2 - h' * l/100`.
- The surface has 13 points, dividing the drop's width into 12 equal parts:
  `Y(X) = top + sin(t*3.2 + X*0.16) * m + vx * 0.5 * (X - x) / 22`
  `m` is 1.6 in `work` and 0 otherwise, `t` is in seconds. The last term is sloshing while moving.
- Visible only once the drop has left the Dock: `x - w/2 > D + 2`.
- Hidden when `w > 70` (there is text) and for Claude in `done`. It appears and disappears at once, without fading.

### Merging glass
The Dock's shape and the five drops are drawn in one layer with one color, then:
1. Gaussian blur with standard deviation **7**.
2. Alpha threshold `alpha' = clamp(22 * alpha - 10, 0, 1)` (the edge lies between 0.4545 and 0.5).
3. A 1 pt edge line toward the inside.

Dock shape: right edge `D`, height 60, corner 19. Icons, liquid and text are drawn afterwards and are not blurred.

### Text
Appears with a 0.2 s delay and a 0.2 s `ease`. Disappears **at once**. It is centered in the drop and moves with `w` on every frame.

## Colors
| Item | Value |
|---|---|
| Drop fill (reference only) | `#548085` |
| Edge line (reference only) | `#BFDBDE`, 80% |
| Claude liquid | `#F0997B` |
| Codex liquid | `#85B7EB` |
| Approve button | background `#FFFFFF`, symbol `#191919` |
| Deny button | background `#24474B`, white symbol |

The app does not use the reference fill and edge: it matches the real Dock's material (`Sources/Bud/Dock/OverlayPanel.swift`).

## Text and buttons
- SF Pro 12, regular 400, numbers 500, white. Commands: SF Mono 12.
- `ask`: the command, then round 28x28 ✓ and ✕ buttons. Symbol 15, line width 2.
- `done`: a 20 pt ✓, line width 2.
- Without data write `-`, not `0%`, and draw no liquid.

## Interaction
- Hovering in `idle` or `work` gives `open`; leaving returns to the previous state.
- Hover area: from `D + 10` to 4 past the right edge of the Claude drop, height 60. When idle, from `D - 8` to `D + 18`.
- Hovering does not close `ask`.
- `done` lasts 1700 ms.
- With Reduce Motion on, positions go straight to their goals and there are no waves.

## Where the app differs
- **Droplets** show working sessions after the first one, not subagents.
- **Errors** show ✕ instead of ✓ and a red edge (`#F2555A`).
- **Permission requests** can grow to 420 if there is room. If the command still does not fit, an `Open` button replaces ✓ / ✕.
- **Hovering while idle:** a drop opened from the Dock's edge stays open while the pointer is still there.
- **Corner layout:** without room next to the Dock, the drop rises from the bottom right of the screen, 14 from the edge.
- **Codex liquid** is not drawn, because the Codex limit is not read yet.
- Frame `07-hover` was captured with Turkish text.
