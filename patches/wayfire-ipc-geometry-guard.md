# wayfire-ipc-geometry-guard.patch

`window-rules/configure-view` refuses a geometry whose width or height is
below 1 (NaN included), before it applies anything:

    {"error": "invalid size: width and height must be at least 1",
     "code": "invalid-size"}

One file (`plugins/ipc-rules/ipc-rules.cpp`), its hunk tagged
`wayfire-mods (ipc-geometry-guard)`. The geometry is now parsed and checked
up front, so a refused request moves nothing either (stock applied
`output_id` before it parsed the geometry). Every other answer is
unchanged; the code is there so a caller can tell this refusal from
wayfire's uncoded errors.

## Why

Stock only checks that the four fields parse. On dragonfly (2026-12-21)
usher nudged 1x1 windows to sizes like -5x1 and 1x-5; each call answered
ok, list-views then reported the negative size, and the renderer passed
pixman inverted rectangles: `*** BUG *** In pixman_region64f_init_rectf:
Invalid rectangle passed` in the session log, only in that minute. In a
headless rig with pixdecor and enclave-mark, those six sizes gave two such
lines and the same six with positive signs gave none (two runs each).

## Verified

`test/live.t` (`ipc-size`): -5x1, 1x-5, 0x0 and 0.5x300 on a foot window,
each also naming the other output, are each answered `invalid-size`, and
its size and output are unchanged; then 400x300 still applies (the positive
control; foot rounds to whole cells, so within 20px). The installed build
without the patch fails it: all four answered ok, the window took the bad
size and moved. So does each plant: no code, refuse after applying, refuse
a valid size, check the width only.

## Upstream

A candidate (not filed): stock should refuse a size below 1.
