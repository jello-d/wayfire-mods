# wayfire-xdg-stale-commit.patch

A window that has not yet acked the newest configure wayfire sent it is
behind, not resizing itself: a frame it commits at its old size is shown,
and the geometry wayfire gave it stands until it catches up. One file
(`src/view/xdg-shell/xdg-toplevel.cpp`), its hunk tagged
`wayfire-mods (xdg-stale-commit)`.

## Why

wayfire waits `core/transaction_timeout` (100ms) for a client to answer a
resize, then applies the new geometry anyway. A window that is not drawing
does not answer: on dragonfly (2026-12-16, a trace plugin recording every
configure, ack and commit) every Chromium-based window on a hidden
workspace (Chrome in both accounts, Signal, Slack) went unanswered for
40s to 67min, while kitty and the rest answered at once. When such a
window wakes, its first frame is still at its old size, drawn before it
reads its queue. Stock `handle_surface_commit` sees a size it did not ask
for, logs `Client-initiated resize`, adopts it, and sends a configure FOR
THE OLD SIZE, which the window then obeys over the one it had not read.
So a window usher placed after a dock change went back to its size on the
other desk, minutes or an hour later, at a workspace flip or an idle wake,
several windows at once.

The patch applies the same rule stock already uses while the transaction is
still waiting (`configure_serial < target_configure`: send nothing, wait)
after it has timed out: the frame is shown, the geometry kept, and no
configure goes out. When the window acks, its next commit is at the size it
was given. A window with nothing left to ack that resizes itself is
followed exactly as before; only frames from a window still behind are
refused.

## Proven

`test/live.t` session `stale`, with `test/live-lagger.c`, a client that
stops acking, commits a frame at its old size, then catches up, then grows
itself. Against the installed build without this patch, `stale-commit` and
`stale-catchup` FAIL (the view goes back to 400x300 and the client ends
there); with it all four pass, and `stale-own` (a self-resize still
followed) passes on both.

## Remove when

Upstream wayfire stops adopting a size from a client that owes an ack. Drop
it from `WAYFIRE_PATCHES` in `libexec/build-wayfire`, delete this pair,
remove `session_stale`, `build_lagger`, `test/live-lagger.c` and the
`stale-*` header rows from `test/live.t`, and its name from README.md's
patch list. `git grep xdg-stale-commit` then finds nothing (the session and
client are named `stale` and `lagger`).
