#!/bin/sh
# live.t - run a BUILT stack headless and prove each of our patches still
# does its job, by behaviour rather than by applying cleanly. Skips unless
# WFM_LIVE_PREFIX names a built prefix (setup.sh verify discards its own),
# so the fast suite stays fast:
#
#   WFM_LIVE_PREFIX=/var/tmp/wfm-prefix sh test/live.t
#
# Every check is exact, and each was proven to FAIL against a stock build
# of the same pins (every patch swapped for a no-op):
#
#   startup-image   both headless outputs log a committed startup frame
#   scale-clamp     a scale 0.5 1280x720 output stays 1280 wide, AND survives
#                   a window mapping on it (stock aborts: it hands 0.5 to
#                   wlroots' int preferred_buffer_scale, which asserts > 0)
#   pixdecor        title_font "sans 24" is 32px, so the bar is 48, not 56
#   filters         a shader reading `frame_margins` sees the titlebar
#   ipc-guard       moving a dialog to another output is refused over IPC
#                   and the compositor survives (stock aborts on a dassert)
#   ipc-size        configure-view refuses a width or height below 1 with
#                   code invalid-size and the refusal changes nothing: not
#                   the size, not the output it also named; a valid size
#                   still applies (stock answers ok, stores the bad size and
#                   moves the view)
#   security-ctx    a client through a security-context socket sees EXACTLY
#                   allowed_protocols, while a plain client still sees
#                   screencopy (stock has no allowlist: its denylist leaks
#                   everything it does not name)
#   enclave-mark    a window from that context, drawing its OWN decorations,
#                   carries the configured frame just outside its edge; a
#                   personal window does not; fullscreen moves the frame onto
#                   the inner edge (stock has no such plugin)
#   ipc-context     the IPC view description carries the client's security
#                   context: absent for a personal window, the engine /
#                   app-id / instance for an enclave one, and present but
#                   EMPTY for a context that named nothing (three states)
#   toplevel-capture a sandboxed client's window list holds ONLY its own
#                   instance's windows while a plain client's holds all; it
#                   captures its own window's real pixels, cannot even name a
#                   personal one, and keeps streaming a window that is
#                   entirely off-screen; a plain client asking for an enclave
#                   window gets it BLACK (stock has no such plugin)
#   screen-capture  an enclave's SCREEN share, through its own socket: one
#                   screen-capture global (its own; the allowlist never names
#                   the protocol), its window drawn WHOLE where a personal one
#                   covers it, no personal pixel, no enclave mark, and the
#                   window's decorations exactly as on screen; the plain
#                   socket gets the screen with every enclave window drawn
#                   BLACK (content, decorations and mark), a personal window
#                   above one still drawn over it (stock has no such source)
#   xdpw-window-only the patched portal-wlr, on a private bus with a private
#                   pipewire: through the SANDBOX socket it starts, offers
#                   screens and windows (3; windows only, 2, where the
#                   compositor has no enclave screen source), shows its
#                   chooser exactly the sandbox's own windows and a monitor
#                   per output, starts a window stream a browser-shaped
#                   consumer READS frames from, restores that window for a
#                   second session without re-running the chooser, and
#                   starts and reads a monitor stream;
#                   through the plain socket it offers both (3). Stock exits
#                   on the sandbox socket ("supports neither"). Skipped with
#                   a loud line when pipewire, dbus-run-session or the
#                   built backend is absent.
#   ipc-identifier  the IPC view description carries the window's
#                   ext-foreign-toplevel-list identifiers, each EQUAL to what
#                   a client of that list was sent: "toplevel-identifier" to
#                   a plain client's, security-context's own to the enclave
#                   client's, the two distinct, and already present in the
#                   view-mapped event (stock: no such keys)
#   mark-hugs       an enclave window that pixdecor decorates, with shadows and
#                   rounded corners on (the user's real setup): the frame sits
#                   on the VISIBLE edge, not a shadow-width out where the
#                   shadow-inclusive geometry would put it, and its corners
#                   are rounded like the window's (session 4)
#   screen-pointer  in an enclave's screen share the POINTER is drawn only when
#                   the topmost window under it is the enclave's: over its
#                   window, yes; over a personal window, and over nothing, no
#                   (a session of its own, with stipc to move the pointer)
#   capture-gpu     on a real GPU (a session of its own, only when a render
#                   node is usable and libgbm is present; otherwise a loud
#                   skip line): a window captures into a dmabuf of a format
#                   and modifier the session offered, AND into shm, both
#                   with the window's real pixels (stock: no such plugin)
#   edge-flip-armed (see edge-warp-off)
#   edge-warp       pushed across the part of an edge with nothing beyond
#                   it, the pointer lands on the neighbouring output (stock
#                   has no such plugin; it stops dead)
#   edge-warp-off   switched OFF live over IPC, that part is a wall again,
#                   AND edge-flipping does not flip there: an edge any output
#                   touches is interior to it, which is the one thing the two
#                   plugins' independence rests on. ARMED first: a push into
#                   a truly exterior edge must flip, or "no flip" proves
#                   nothing (pointer flipping defaults OFF, and the first
#                   version of this check passed against a planted
#                   edge-flipping for exactly that reason)
#   edge-warp-prop  proportional, set live, lands at the same fraction along
#   backoff-alive   an output whose every frame fails its test (a shim
#                   preloaded into this run, test/live-failtest.c, as when a
#                   dock's connector vanishes) under a window that keeps
#                   redrawing AND a running animation: IPC still answers
#                   (stock livelocks, repainting from an idle callback
#                   forever, so it never polls again)
#   backoff-rate    failures stay near one per 16ms, and are NOT zero (zero
#                   would mean the shim failed nothing and proved nothing)
#   backoff-recover once the output's tests pass again its frames commit:
#                   the failures stop and a screenshot of it succeeds
#   unplug-removed  the undock itself, nested: WL-2 of a wayfire running
#                   inside another fails every frame, then its window is
#                   closed from outside, which is wlroots' backend removing
#                   the output exactly as a hotplug does. With the fault
#                   STILL on, the nested wayfire drops WL-2 (stock never
#                   reads the removal: the same livelock, IPC dead)
#   unplug-quiet    and the failures stop, because the output is gone
#   ipc-name        a client that never reads its replies is dropped, and the
#                   log line names it: its pid, its process name and the
#                   reason (stock says only "Error sending json to client!",
#                   which left a dropped event stream unexplained for weeks)
#   stale-timeout   a window that stops answering configures (test/live-
#                   lagger.c, as a Chromium window on a hidden workspace)
#                   is resized over IPC: wayfire's transaction times out and
#                   the view reads the new size while the client keeps its
#                   old one. The premise for the next two (both builds)
#   stale-commit    the window then commits a frame at its OLD size, acking
#                   nothing: the view keeps the size it was given (stock
#                   reads it as the client resizing itself and adopts the
#                   old size)
#   stale-catchup   once the window acks the newest configure it draws at
#                   the size it was given (stock sent it a configure for the
#                   old size, which it obeys)
#   stale-own       with nothing left to ack, a window that resizes ITSELF
#                   is still followed: the patch refuses only stale frames
#   idle-audit      who holds idle off: nothing listed when nothing holds; a
#                   window's inhibitor named by the client's pid, its view
#                   and visibility, still listed (not visible) once
#                   minimized; released on request and on disconnect, each
#                   logged; one with no window has no view; and wayfire's
#                   counter up with no client inhibitor (stock idle on a
#                   fullscreen window) reads inconsistent (stock has no
#                   such plugin)
#   idle-awake      the holder is marked on sight (tackup TW1): a plain
#                   window holding idle off gets the awake frame and tab, and
#                   loses both on release; an enclave holder KEEPS its
#                   enclave frame and name tab and gains the awake tab beside
#                   it; one taken before the window mapped is marked once it
#                   maps; a fullscreen holder is not marked
#   activation      xdg-activation across sandbox boundaries, seven cases:
#                   a token from an enclave activates only its own enclave's
#                   windows; a personal token activates anything; a token
#                   with no creating surface cannot pull focus INTO an enclave
#                   (stock honours all seven)
#   activation-ipc  xdg-activation/activate-view raises a window with a
#                   token the caller holds (severance's enclave raise): it
#                   switches workspace, consumes the token, and refuses a
#                   used, unknown, expired or cross-enclave token, a
#                   missing view or a malformed request, each with its
#                   code (stock has no method)
#   wallpaper-slice per-output slices (hwdp W2): `X Y OUTPUT /abs` draws that
#                   image over exactly that output, split where it was cut;
#                   another output falls back to the plain `X Y FILE` line
#                   (covered over the union); a slice for an absent output
#                   draws nowhere; a plain FILE with a space still loads; a
#                   missing slice falls back to the plain line (stock reads
#                   `OUTPUT /abs` as one file name and shows no wallpaper)
#   wallpaper-caps  the RUNNING plugin says it reads slices, over IPC
#                   (hwdp W3): `slices: true`, still there after one
#                   output's instance stops, gone once the plugin unloads
#                   (stock has no such method)
#   wallpaper-share two outputs on one map decode each file ONCE: the
#                   decoded images are shared (tackup TW3)
#   wallpaper-regrid vwidth and vheight in one set: one regrid per output
#                   (wayfire signals each dimension apart) and no decode,
#                   the new cell drawn from what was already loaded
#   wallpaper-onepass the grid and a new map in one set: one pass, and only
#                   the one file the map adds is decoded
#   wallpaper-recut a file re-cut at the same path is drawn new: the cache
#                   is checked against the disk (a guard on the cache:
#                   stock draws it new too, and fails only for want of the
#                   decode line)
#   wallpaper-trim  a cache pass that drops images logs one line: the
#                   KiB dropped, in use, peak and kept, and the files
#                   (stock never logs a drop)
#   wallpaper-dock  a dock round trip after the first dock decodes and
#                   drops nothing: nested, real output removal and arrival
#                   (stock trimmed as the first output finished, before the
#                   rest asked, and a redock re-decoded 7 of 8 slices)
#   wallpaper-async the desk keeps answering while images decode: a request
#                   sent right after a set that starts a decode is answered
#                   in under half the time that decode takes (hwdp W5; a
#                   decode on the compositor's thread holds the request
#                   for all of it)
#   stacking-get    four overlapping windows read back bottom to top in
#                   map order, the top one's colour on screen (stock has
#                   no read of stacking at all)
#   stacking-set    one set reorders all four: read back exact, the new
#                   top on screen, ONE layer rewritten, focus unmoved
#   stacking-partial a partial list swaps only the views it names, into
#                   the slots they held; a gone and a repeated id are
#                   skipped and named, a bad request is coded
#   stacking-parked views sent to a set no output shows (as preserve-output
#                   parks an unplugged output's) are read in order, and
#                   one set orders both sets: two layers rewritten
#   stacking-event  one stacking-changed# event per set that changed: a
#                   core raise, a set and an unmap inside the parked set
#                   (whose updates never reach the scene root), a move
#                   (both sets); none for a no-op set (the old plugin
#                   sends none; the vanished-set event is not checked)
#   wallpaper-first-frame at startup the first wallpaper is waited for, so
#                   a login's first frame has it (async there would show
#                   the background colour first: a blip at every login),
#                   but for 2s at most: an image held 4s at open delays
#                   the first IPC answer ~2s, then lands by itself
#   filters-output  a view shader set on a window on HEADLESS-2, that output
#                   then switched off (which FREES wayfire's output): the
#                   shader replaced still renders on the window's new output,
#                   and a shader unset without a replace still fades out and
#                   goes, so its hook followed the window (hwdp W4; stock
#                   segfaults at the replace, freeing the old node)
#   capture-teardown a shutdown with windows mapped and plugins unloaded as
#                   they go (enable_so_unloading): toplevel-capture leaves
#                   nothing on the views, so wayfire exits without a fault
#                   (without its fini, every such shutdown segfaulted)
#   annotate-grid   the workspace grid grown and shrunk at runtime, each new
#                   corner visited: annotate survives every step (stock
#                   indexes past the table it built at init and aborts on
#                   the first visit to a grown column; hwdp W1)
#   activation-far  an honoured activation of a window that is NOT on
#                   screen brings it there, as window-rules/focus-view does:
#                   on another workspace of the same output, and of the
#                   other output (severance SV12)
#
# Two compositor runs, so the scale-0.5 crash on stock cannot hide the other
# checks. All checks run and report; the test fails if any did. A caller's
# WAYFIRE_PLUGIN_PATH passes through (it is searched first), which is how a
# single stock plugin is swapped in as a control; XDG_DATA_HOME is pinned to
# scratch so no user-installed plugin can leak in.
. "$(dirname "$0")/harness_lib"
harness_init live
P=${WFM_LIVE_PREFIX:-}
[ -n "$P" ] || skip "set WFM_LIVE_PREFIX to a built prefix"
[ -x "$P/bin/wayfire" ] || fail "no wayfire under $P"
for _c in foot grim python3 wayland-info wayland-scanner cc pkg-config \
  wlr-randr; do
  dep_need cmd "$_c"
done
dep_need gi Gtk-3.0
dep_need file /usr/include/wayland-client.h
dep_need file /usr/share/pkgconfig/wayland-protocols.pc
# proto_skip <xml>: a protocol this wayland-protocols lacks (too old)
proto_skip() {
  dep_need file /usr/share/pkgconfig/wayland-protocols.pc
  skip "needs $1 (a newer $DEP_PKG)"
}

WF_PID=; FOOT_PID=; DLG_PID=; SC_PID=; ENC_PID=; TICK_PID=; FAILS=0
CTX_PIDS=
ACT_PIDS=
# The test allowlist, in C sort order: what a sandboxed client must see,
# exactly. foot needs subcompositor and the data device to map at all, and
# with no decoration protocol listed it must draw its own decorations.
# The three ext_ protocols are the window-sharing set (SV9).
ALLOW="ext_foreign_toplevel_image_capture_source_manager_v1
  ext_foreign_toplevel_list_v1 ext_image_copy_capture_manager_v1
  wl_compositor wl_data_device_manager wl_output wl_seat wl_shm
  wl_subcompositor xdg_activation_v1 xdg_wm_base"
ALLOW=$(printf '%s\n' $ALLOW | tr '\n' ' ' | sed 's/ $//')
MARK="255 0 255"
PLUGINS="ipc ipc-rules pixdecor filters security-context-v1 enclave-mark
  toplevel-capture xdg-activation vswitch"
PLUGINS=$(printf '%s ' $PLUGINS | sed 's/ $//')

_live_stop() {
  for _p in $CTX_PIDS $ACT_PIDS $TICK_PID $ENC_PID $SC_PID $DLG_PID \
    $FOOT_PID $WF_PID; do
    kill "$_p" 2>/dev/null || :
  done
  CTX_PIDS=; ACT_PIDS=; TICK_PID=; ENC_PID=; SC_PID=; DLG_PID=; FOOT_PID=
  WF_PID=
}
# Re-armed with the client cleanup in front; T was checked by harness_init
# and is baked in as a literal, as there.
_lc="'$T'"
# WFM_LIVE_KEEP=<dir>: copy the scratch tree (logs, client output) there
# before it is removed, to debug a failure after the fact.
_live_keep() {
  [ -n "${WFM_LIVE_KEEP:-}" ] || return 0
  mkdir -p "$WFM_LIVE_KEEP" && cp -r "$T/." "$WFM_LIVE_KEEP/" 2>/dev/null
  printf 'live: scratch tree kept in %s\n' "$WFM_LIVE_KEEP" >&2
}
# shellcheck disable=SC2064  # expanding NOW is the point
trap "_live_stop; _live_keep; rm -rf -- $_lc" EXIT INT TERM

CHECKS=0
check() {   # <name> <0 = pass> <detail>
  CHECKS=$((CHECKS + 1))
  if [ "$2" = 0 ]; then printf '  ok   %s: %s\n' "$1" "$3"
  else printf '  FAIL %s: %s\n' "$1" "$3"; FAILS=$((FAILS + 1)); fi
}
ipc() { python3 -I "$HERE/test/live-ipc" "$SOCK" "$@"; }
# jpy <python expr over d>: evaluate against the JSON on stdin
jpy() { python3 -I -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
alive() { [ -n "$WF_PID" ] && kill -0 "$WF_PID" 2>/dev/null; }
# died <name>: report a check that cannot run, with the compositor's last
# word: a wlroots assert, wayfire's own dassert message, or a fatal signal.
died() {
  check "$1" 1 "compositor not running: $(grep -m 1 -e Assert \
    -e 'Cannot move' -e Fatal "$S/wf.log" 2>/dev/null \
    || echo 'no fatal line in its log')"
}

# build_secctx: compile test/live-secctx.c against the staging protocol
build_secctx() {
  _x=$(pkg-config --variable=pkgdatadir wayland-protocols)
  _x=$_x/staging/security-context/security-context-v1.xml
  [ -f "$_x" ] || proto_skip security-context-v1
  wayland-scanner client-header "$_x" "$T/security-context-v1-client-protocol.h"
  wayland-scanner private-code "$_x" "$T/security-context-v1-protocol.c"
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -o "$T/secctx" "$HERE/test/live-secctx.c" \
    "$T/security-context-v1-protocol.c" -I"$T" \
    $(pkg-config --cflags --libs wayland-client) \
    || fail "could not build the security-context test client"
}

# build_capture: compile test/live-capture.c against its three protocols
build_capture() {
  _d=$(pkg-config --variable=pkgdatadir wayland-protocols)/staging
  for _x in ext-foreign-toplevel-list/ext-foreign-toplevel-list-v1 \
            ext-image-capture-source/ext-image-capture-source-v1 \
            ext-image-copy-capture/ext-image-copy-capture-v1; do
    [ -f "$_d/$_x.xml" ] || proto_skip "${_x#*/}"
    wayland-scanner client-header "$_d/$_x.xml" \
      "$T/${_x#*/}-client-protocol.h"
    wayland-scanner private-code "$_d/$_x.xml" "$T/${_x#*/}-protocol.c"
  done
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -o "$T/capture" "$HERE/test/live-capture.c" \
    "$T/ext-foreign-toplevel-list-v1-protocol.c" \
    "$T/ext-image-capture-source-v1-protocol.c" \
    "$T/ext-image-copy-capture-v1-protocol.c" -I"$T" \
    $(pkg-config --cflags --libs wayland-client) \
    || fail "could not build the capture test client"
  build_capture_gbm "$_d"
}

# build_capture_gbm <staging dir>: the same client WITH_GBM, for the GPU
# session; absent (and that session skipped, loudly) without libgbm
build_capture_gbm() {
  dep_have file /usr/include/gbm.h || return 0
  _x=$(pkg-config --variable=pkgdatadir wayland-protocols)
  _x=$_x/stable/linux-dmabuf/linux-dmabuf-v1.xml
  [ -f "$_x" ] || return 0
  wayland-scanner client-header "$_x" "$T/linux-dmabuf-v1-client-protocol.h"
  wayland-scanner private-code "$_x" "$T/linux-dmabuf-v1-protocol.c"
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -DWITH_GBM -o "$T/capture-gbm" "$HERE/test/live-capture.c" \
    "$T/ext-foreign-toplevel-list-v1-protocol.c" \
    "$T/ext-image-capture-source-v1-protocol.c" \
    "$T/ext-image-copy-capture-v1-protocol.c" \
    "$T/linux-dmabuf-v1-protocol.c" -I"$T" \
    $(pkg-config --cflags --libs wayland-client gbm) \
    || fail "could not build the GPU capture test client"
}

# build_activate: test/live-activate.c, with the virtual-keyboard protocol
# vendored in test/protocols (wlroots ships it but installs no copy)
build_activate() {
  _d=$(pkg-config --variable=pkgdatadir wayland-protocols)
  for _x in "$_d/stable/xdg-shell/xdg-shell.xml" \
            "$_d/staging/xdg-activation/xdg-activation-v1.xml" \
            "$HERE/test/protocols/virtual-keyboard-unstable-v1.xml"; do
    [ -f "$_x" ] || proto_skip "$_x"
    _n=$(basename "$_x" .xml)
    wayland-scanner client-header "$_x" "$T/$_n-client-protocol.h"
    wayland-scanner private-code "$_x" "$T/$_n-protocol.c"
  done
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -o "$T/activate" "$HERE/test/live-activate.c" \
    "$T/xdg-shell-protocol.c" "$T/xdg-activation-v1-protocol.c" \
    "$T/virtual-keyboard-unstable-v1-protocol.c" -I"$T" \
    $(pkg-config --cflags --libs wayland-client) \
    || fail "could not build the activation test client"
}

# build_inhibit: test/live-inhibit.c, a client that takes an idle inhibitor
build_inhibit() {
  _d=$(pkg-config --variable=pkgdatadir wayland-protocols)
  for _x in "$_d/stable/xdg-shell/xdg-shell.xml" \
            "$_d/unstable/idle-inhibit/idle-inhibit-unstable-v1.xml"; do
    [ -f "$_x" ] || proto_skip "$_x"
    _n=$(basename "$_x" .xml)
    wayland-scanner client-header "$_x" "$T/$_n-client-protocol.h"
    wayland-scanner private-code "$_x" "$T/$_n-protocol.c"
  done
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -o "$T/inhibit" "$HERE/test/live-inhibit.c" \
    "$T/xdg-shell-protocol.c" "$T/idle-inhibit-unstable-v1-protocol.c" \
    -I"$T" $(pkg-config --cflags --libs wayland-client) \
    || fail "could not build the idle-inhibit test client"
}

# build_lagger: test/live-lagger.c, against xdg-shell (stable)
build_lagger() {
  _x=$(pkg-config --variable=pkgdatadir wayland-protocols)
  _x=$_x/stable/xdg-shell/xdg-shell.xml
  [ -f "$_x" ] || proto_skip "$_x"
  [ -f "$T/xdg-shell-protocol.c" ] || {
    wayland-scanner client-header "$_x" "$T/xdg-shell-client-protocol.h"
    wayland-scanner private-code "$_x" "$T/xdg-shell-protocol.c"; }
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -o "$T/lagger" "$HERE/test/live-lagger.c" "$T/xdg-shell-protocol.c" \
    -I"$T" $(pkg-config --cflags --libs wayland-client) \
    || fail "could not build the lagging-window test client"
}

# build_failtest: test/live-failtest.c as a preload, against the wlroots
# headers of the prefix under test (it reads struct wlr_output's name)
build_failtest() {
  _a=$(cc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -shared -fPIC -DWLR_USE_UNSTABLE -o "$T/failtest.so" \
    "$HERE/test/live-failtest.c" \
    $(PKG_CONFIG_PATH="$P/lib/$_a/pkgconfig" pkg-config --cflags \
      wlroots-0.20) -ldl \
    || fail "could not build the failtest preload"
}

# build_pwconsume: the browser-shaped PipeWire consumer xdpw-window-only
# reads a started stream with; absent (that check skipped, loudly) without
# libpipewire's headers
build_pwconsume() {
  dep_have file /usr/include/pipewire-0.3/pipewire/pipewire.h || return 0
  # shellcheck disable=SC2046  # pkg-config output is a word list
  cc -o "$T/pwconsume" "$HERE/test/live-pwconsume.c" \
    $(pkg-config --cflags --libs libpipewire-0.3) \
    || fail "could not build the pipewire consumer"
}

write_fixtures() {
  mkdir -m 0700 "$T/data"
  build_secctx
  build_capture
  build_pwconsume
  build_activate
  build_inhibit
  build_lagger
  build_failtest
  printf '[csd]\npreferred=server\n' > "$T/foot.ini"
  python3 -I -c 'import sys; sys.stdout.buffer.write(
    b"P6\n64 64\n255\n" + b"\xff\x00\x00" * 4096)' > "$T/start.ppm"
  cat > "$T/frame.glsl" <<'EOF'
#version 300 es
@builtin_ext@
@builtin@

precision mediump float;

uniform sampler2D in_tex;
uniform vec4 frame_margins;
out vec4 out_color;
in mediump vec2 uvpos;

void main()
{
    out_color = frame_margins.w > 0.5 ? vec4(1.0, 0.0, 0.0, 1.0)
                                      : vec4(0.0, 1.0, 0.0, 1.0);
}
EOF
}

# write_ini <file> <outputs body>: the shared core section plus outputs
write_ini() {
  { printf '%s\n' '[core]' \
      "plugins = $PLUGINS" \
      'preferred_decoration_mode = server' 'xwayland = false' '' \
      '[pixdecor]' 'title_font = sans 24' 'border_size = 4' '' \
      '[security-context-v1]' \
      "allowed_protocols = $(printf '%s' "$ALLOW" | sed 's/ /, /g')" '' \
      '[enclave-mark]' 'thickness = 6' 'colors = titan=1.0 0.0 1.0 1.0' ''
    printf '%s\n' "$2"; } > "$1"
}

start_wayfire() {   # <session dir> <ini> <output count>
  S=$1; SOCK=$S/ipc.sock; RUN=$S/run
  mkdir -p "$S"; mkdir -m 0700 "$RUN"
  # WF_ENV: extra VAR=value words for this compositor ONLY (e.g. a
  # preload); env parses them, none hold spaces.
  # shellcheck disable=SC2086  # WF_ENV is a word list
  env -u WAYLAND_DISPLAY -u DISPLAY -u WAYFIRE_SOCKET ${WF_ENV:-} \
    XDG_RUNTIME_DIR="$RUN" XDG_DATA_HOME="$T/data" WLR_BACKENDS=headless \
    WLR_HEADLESS_OUTPUTS="$3" WLR_LIBINPUT_NO_DEVICES=1 \
    _WAYFIRE_SOCKET="$SOCK" WAYFIRE_STARTUP_IMAGE="$T/start.ppm" \
    "$P/bin/wayfire" -c "$2" > "$S/wf.log" 2>&1 &
  WF_PID=$!
  _i=0
  until ipc window-rules/list-outputs > "$S/outputs.json" 2>/dev/null; do
    _i=$((_i + 1))
    [ "$_i" -lt 100 ] || { tail -20 "$S/wf.log" >&2
      fail "wayfire did not answer IPC within 10s"; }
    alive || { tail -20 "$S/wf.log" >&2; fail "wayfire exited at startup"; }
    sleep 0.1
  done
  WLD=
  for _s in "$RUN"/wayland-*; do
    [ -S "$_s" ] && { WLD=${_s##*/}; break; }
  done
  [ -n "$WLD" ] || fail "no wayland socket in $RUN"
}

# client <log name> <cmd...>: run a client on the session, in the
# background. The `&` is on the command itself, not on a call to this
# function, so $! afterwards is the client and not a wrapper subshell.
client() {
  _cl=$1; shift
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN GDK_BACKEND=wayland \
    "$@" > "$S/$_cl.log" 2>&1 &
}
start_foot() {
  client foot foot -c "$T/foot.ini" --app-id wfm-foot sleep 600; FOOT_PID=$!
}

# wait_view <python predicate over v>: print the first matching view as JSON
wait_view() {
  _i=0
  while [ "$_i" -lt 100 ] && alive; do
    _v=$(ipc window-rules/list-views 2>/dev/null | jpy "json.dumps(next(
      (v for v in d if v.get('mapped') and ($1)), None))" 2>/dev/null)
    case $_v in null | '') ;; *) printf '%s\n' "$_v"; return 0 ;; esac
    _i=$((_i + 1)); sleep 0.1
  done
  return 1
}

check_startup_image() {
  _n=$(grep -c 'startup_image: HEADLESS-[12] submit=true commit=true' \
    "$S/wf.log")
  [ "$_n" = 2 ]; check startup-image $? "$_n of 2 outputs committed the frame"
}

# Session 1: ONE output at scale 0.5, and a real window mapped on it.
session_scale() {
  write_ini "$T/scale.ini" "$(printf '%s\n' '[output:HEADLESS-1]' \
    'mode = 1280x720@60000' 'scale = 0.5')"
  start_wayfire "$T/s1" "$T/scale.ini" 1
  _w=$(jpy "[int(o['geometry']['width']) for o in d
    if o['name'] == 'HEADLESS-1'][0]" < "$S/outputs.json")
  start_foot
  if ! wait_view "v['app-id'] == 'wfm-foot'" > /dev/null; then
    if alive; then check scale-clamp 1 "foot never mapped"
    else died scale-clamp; fi
  else
    [ "$_w" = 1280 ]
    check scale-clamp $? "output is $_w wide, survived a window mapping"
  fi
  _live_stop
}

check_pixdecor() {   # <foot view json>
  # IPC geometry is float; title = top margin minus the (border) bottom one
  _t=$(printf '%s\n' "$1" | jpy "int((d['base-geometry']['y']
    - d['geometry']['y']) - ((d['geometry']['y'] + d['geometry']['height'])
    - (d['base-geometry']['y'] + d['base-geometry']['height'])))")
  [ "$_t" = 48 ]; check pixdecor $? "titlebar is $_t px (want 48)"
}

check_filters() {   # <foot view json>
  _id=$(printf '%s\n' "$1" | jpy "d['id']")
  _xy=$(printf '%s\n' "$1" | jpy "'%d,%d' % (
    d['base-geometry']['x'] + d['base-geometry']['width'] // 2,
    d['base-geometry']['y'] + d['base-geometry']['height'] // 2)")
  ipc wf/filters/set-view-shader \
    "{\"view-id\": $_id, \"shader-path\": \"$T/frame.glsl\"}" > /dev/null
  sleep 1
  _px=$(WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -g "$_xy 1x1" \
    -t ppm - | python3 -I -c 'import sys; print(*sys.stdin.buffer.read()[-3:])')
  [ "$_px" = "255 0 0" ]
  check filters $? "client pixel under the shader is [$_px] (want 255 0 0)"
}

check_ipc_guard() {
  if ! _d=$(wait_view "v['title'] == 'wfm-dialog' and v['parent'] != -1")
  then
    if alive; then check ipc-guard 1 "the dialog never mapped with a parent"
    else died ipc-guard; fi
    return
  fi
  _id=$(printf '%s\n' "$_d" | jpy "d['id']")
  _on=$(printf '%s\n' "$_d" | jpy "d['output-id']")
  # The OTHER output: a move to the one it is already on returns early in
  # upstream before any parent check, which proves nothing either way.
  _o2=$(jpy "[o['id'] for o in d if o['id'] != $_on][0]" < "$S/outputs.json")
  _r=$(ipc window-rules/configure-view "{\"id\": $_id, \"output_id\": $_o2}")
  _rc=$?
  sleep 0.5
  if [ "$_rc" != 0 ] || ! alive; then
    died ipc-guard; return
  fi
  case $_r in
    *child/dialog*) check ipc-guard 0 "refused, compositor alive" ;;
    *) check ipc-guard 1 "unexpected reply: $_r" ;;
  esac
}

# check_ipc_size <foot view json>: bad sizes are refused, coded and with no
# effect; a good one still lands (the positive control). Each bad request
# also names the OTHER output: stock moved the view before it read the
# geometry, so "refusal changes nothing" is a property of its own.
check_ipc_size() {
  _id=$(printf '%s\n' "$1" | jpy "d['id']")
  _vi() { ipc window-rules/view-info "{\"id\": $_id}" | jpy "'%s %d %d' % (
    d['info']['output-id'], d['info']['geometry']['width'],
    d['info']['geometry']['height'])"; }
  # Where it is NOW: earlier checks move it from where it mapped.
  _before=$(_vi); _on=${_before%% *}; _bad=0; _d=
  _o2=$(jpy "[o['id'] for o in d if o['id'] != $_on][0]" < "$S/outputs.json")
  for _g in -5:1 1:-5 0:0 0.5:300; do
    _r=$(ipc window-rules/configure-view "{\"id\": $_id, \"output_id\":
      $_o2, \"geometry\": {\"x\": 10, \"y\": 10, \"width\": ${_g%:*},
      \"height\": ${_g#*:}}}" 2>&1) || true
    case $_r in
      *'"invalid-size"'*) ;;
      *) _bad=$((_bad + 1)); _d="$_d ${_g}=[$_r]" ;;
    esac
  done
  sleep 0.3
  _after=$(_vi)
  [ "$_after" = "$_before" ] || { _bad=$((_bad + 1))
    _d="$_d changed [$_before] to [$_after]"; }
  ipc window-rules/configure-view "{\"id\": $_id, \"geometry\": {\"x\":
    20, \"y\": 20, \"width\": 400, \"height\": 300}}" > /dev/null || true
  # foot rounds to whole cells: near 400x300, on the output it was on
  _near() { set -- $(_vi)
    [ "$1" = "$_on" ] && [ $((400 - $2)) -lt 20 ] && [ $(($2 - 400)) -lt 20 ] \
      && [ $((300 - $3)) -lt 20 ] && [ $(($3 - 300)) -lt 20 ]; }
  if ! until_true _near; then
    _bad=$((_bad + 1)); _d="$_d control 400x300 gave [$(_vi)]"
  fi
  if ! alive; then died ipc-size
  elif [ "$_bad" = 0 ]; then
    check ipc-size 0 "4 of 4 coded invalid-size, view unchanged, 400x300 lands"
  else check ipc-size 1 "$_bad wrong:$_d"; fi
}

# interfaces <display>: the distinct global names a client on it is offered,
# sorted (unique: there is one wl_output global per output)
interfaces() {
  WAYLAND_DISPLAY=$1 XDG_RUNTIME_DIR=$RUN wayland-info 2>/dev/null \
    | sed -n "s/^interface: '\([^']*\)'.*/\1/p" | LC_ALL=C sort -u \
    | tr '\n' ' ' \
    | sed 's/ $//'
}

check_secctx() {
  client secctx "$T/secctx" "$S/ctx.sock" titan; SC_PID=$!
  _i=0
  until grep -q ready "$S/secctx.log" 2>/dev/null; do
    _i=$((_i + 1))
    if [ "$_i" -ge 50 ] || ! kill -0 "$SC_PID" 2>/dev/null; then
      check security-ctx 1 "no context: $(cat "$S/secctx.log")"; return
    fi
    sleep 0.1
  done
  _seen=$(interfaces "$S/ctx.sock")
  _plain=$(interfaces "$WLD")
  # The allowlist, plus the enclave's OWN screen-capture global, which the
  # allowlist never names: it is scoped to the instance by toplevel-capture
  # (security-context.hpp, instance_scope_t), so it is the only one there.
  _want=$(printf '%s\n' $ALLOW ext_output_image_capture_source_manager_v1 \
    | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')
  if [ "$_seen" != "$_want" ]; then
    check security-ctx 1 "sandboxed client sees [$_seen], want [$_want]"
  else
    case " $_plain " in
      *" zwlr_screencopy_manager_v1 "*)
        check security-ctx 0 "sandboxed: the allowlist and its own screen" ;;
      *) check security-ctx 1 "a PLAIN client lost screencopy: [$_plain]" ;;
    esac
  fi
}

# pixel <x> <y>: the "r g b" of one pixel of the session, layout coords
pixel() {
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -g "$1,$2 1x1" -t ppm - \
    | python3 -I -c 'import sys; print(*sys.stdin.buffer.read()[-3:])'
}

# place <view id> <x> <y> <w> <h> [fullscreen]: onto HEADLESS-1, in its
# local coordinates. Do not assume where it sits in the layout (measured: at
# x=1280, after HEADLESS-2): `at` turns local coordinates into layout ones.
place() {
  _o1=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-1'][0]" \
    < "$S/outputs.json")
  ipc window-rules/configure-view "{\"id\": $1, \"output_id\": $_o1,
    \"fullscreen\": ${6:-false}, \"geometry\": {\"x\": $2, \"y\": $3,
    \"width\": $4, \"height\": $5}}" > /dev/null
}

# where <view id>: its output and geometry, for a failure message
where() {
  ipc window-rules/view-info "{\"id\": $1}" | jpy "'view %d on %s at %s' % (
    d['info']['id'], d['info']['output-name'], d['info']['geometry'])"
}

at() {   # <local x> <local y>: the HEADLESS-1 pixel there, layout coords
  _ox=$(jpy "[int(o['geometry']['x']) for o in d
    if o['name'] == 'HEADLESS-1'][0]" < "$S/outputs.json")
  _oy=$(jpy "[int(o['geometry']['y']) for o in d
    if o['name'] == 'HEADLESS-1'][0]" < "$S/outputs.json")
  pixel $((_ox + $1)) $((_oy + $2))
}

# tab_stats <view id>: "<mark> <ink>" pixel counts in the strip just above
# the view's frame at its right end, where the name tab sits: <mark> in the
# enclave colour, <ink> in neither that nor the background (the lettering).
tab_stats() {
  _g=$(ipc window-rules/view-info "{\"id\": $1}" | jpy "'%d %d %d' % (
    d['info']['geometry']['x'], d['info']['geometry']['y'],
    d['info']['geometry']['width'])")
  set -- $_g
  _ox=$(jpy "[int(o['geometry']['x']) for o in d
    if o['name'] == 'HEADLESS-1'][0]" < "$S/outputs.json")
  # thickness 6: the frame's outer right edge is x+w+6, its top is y-6
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -g \
    "$((_ox + $1 + $3 + 6 - 40)),$(($2 - 6 - 12)) 40x12" -t ppm - \
    | python3 -I -c 'import sys
d = sys.stdin.buffer.read()
px = d[d.index(b"255\n") + 4:]
mark = ink = 0
for i in range(0, len(px), 3):
    p = tuple(px[i:i + 3])
    if p == (255, 0, 255): mark += 1
    elif p != (25, 25, 25): ink += 1
print(mark, ink)'
}

check_enclave_mark() {   # <personal foot view json>
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN foot -c "$T/foot.ini" \
    --app-id wfm-enclave sleep 600 > "$S/enclave.log" 2>&1 &
  ENC_PID=$!
  if ! _e=$(wait_view "v['app-id'] == 'wfm-enclave'"); then
    check enclave-mark 1 "the enclave foot never mapped: $(tail -n 1 \
      "$S/enclave.log")"; return
  fi
  _eid=$(printf '%s\n' "$_e" | jpy "d['id']")
  _pid=$(printf '%s\n' "$1" | jpy "d['id']")
  place "$_eid" 100 100 400 300; place "$_pid" 700 100 400 300
  sleep 1
  _em=$(at 97 250); _pm=$(at 697 250)
  _et=$(tab_stats "$_eid"); _pt=$(tab_stats "$_pid")
  place "$_eid" 0 0 1280 720 true
  sleep 1
  _fs=$(at 2 360)
  # The name tab: mostly the enclave colour with lettering on it, and
  # nothing of the kind above a personal window.
  _tab=1
  # shellcheck disable=SC2086  # "<mark> <ink>", two numbers
  set -- $_et $_pt
  [ "$1" -gt 150 ] && [ "$2" -gt 5 ] && [ "$3" = 0 ] && _tab=0
  if [ "$_em" = "$MARK" ] && [ "$_pm" != "$MARK" ] && [ "$_fs" = "$MARK" ] \
    && [ "$_tab" = 0 ]
  then check enclave-mark 0 \
    "framed [$_em], personal [$_pm], fullscreen [$_fs], tab [$_et]"
  else check enclave-mark 1 \
    "enclave [$_em] personal [$_pm] fullscreen [$_fs] tab [$_et] personal-tab
    [$_pt] (mark is [$MARK]);
    $(where "$_eid"); $(where "$_pid"); outputs $(jpy "[(o['name'],
    o['geometry']) for o in d]" < "$S/outputs.json")"
  fi
}

# context_of <view id>: its IPC security-context, as "absent" or
# "engine|app-id|instance"
context_of() {
  ipc window-rules/view-info "{\"id\": $1}" | jpy "'absent' if
    'security-context' not in d['info'] else '|'.join((
    d['info']['security-context'].get('sandbox-engine', '?'),
    d['info']['security-context'].get('app-id', '?'),
    d['info']['security-context'].get('instance-id', '?')))"
}

check_ipc_context() {   # <personal foot view json>
  client anonctx "$T/secctx" "$S/ctx-anon.sock" -; CTX_PIDS=$!
  until_true "grep -q ready '$S/anonctx.log'"
  WAYLAND_DISPLAY=$S/ctx-anon.sock XDG_RUNTIME_DIR=$RUN foot \
    -c "$T/foot.ini" --app-id wfm-anon sleep 600 > "$S/anon.log" 2>&1 &
  CTX_PIDS="$CTX_PIDS $!"
  _a=$(wait_view "v['app-id'] == 'wfm-anon'" | jpy "d['id']")
  _e=$(wait_view "v['app-id'] == 'wfm-enclave'" | jpy "d['id']")
  _p=$(printf '%s\n' "$1" | jpy "d['id']")
  _cp=$(context_of "$_p"); _ce=$(context_of "$_e"); _ca=$(context_of "$_a")
  _d="personal [$_cp] enclave [$_ce] unnamed [$_ca]"
  if [ "$_cp" = absent ] && [ "$_ce" = "wayfire-mods-test|wfm-test|titan" ] \
     && [ "$_ca" = "||" ]; then
    check ipc-context 0 "$_d"
  else
    check ipc-context 1 "$_d"
  fi
}

# capture_as <display> <client args...> [/path/to/client]: run the capture
# client on that display; a trailing absolute path picks another build (the
# GPU session's gbm one). `list` has one argument, `stream` three.
capture_as() {
  _cd=$1; shift
  _cb=$T/capture
  if [ "$#" = 3 ]; then
    case $3 in /*) _cb=$3; set -- "$1" "$2" ;; esac
  fi
  WAYLAND_DISPLAY=$_cd XDG_RUNTIME_DIR=$RUN timeout 10 "$_cb" "$@" 2>/dev/null
}

has() { case $1 in *"$2"*) return 0 ;; esac; return 1; }   # <text> <part>

check_toplevel_capture() {
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN foot --app-id wfm-tick \
    -o colors.background=00ff00 sh -c \
    'while :; do printf "\033[2J%s" "$(date +%N)"; sleep 0.2; done' \
    > "$S/tick.log" 2>&1 &
  TICK_PID=$!
  _t=$(wait_view "v['app-id'] == 'wfm-tick'") || {
    check toplevel-capture 1 "the ticker never mapped"; return; }
  _mine=$(capture_as "$S/ctx.sock" list | tr '\n' ' ')
  _all=$(capture_as "$WLD" list | tr '\n' ' ')
  _own=$(capture_as "$S/ctx.sock" capture wfm-tick)
  _foreign=$(capture_as "$S/ctx.sock" capture wfm-foot)
  _veiled=$(capture_as "$WLD" capture wfm-tick)
  place "$(printf '%s\n' "$_t" | jpy "d['id']")" 5000 5000 400 300
  sleep 0.5
  _stream=$(capture_as "$S/ctx.sock" stream wfm-tick 3)
  # Resized while streaming (about 0.5s into ~2s of frames): exactly one
  # frame must be redone at the new size, and the stream must carry on.
  ( sleep 0.5; place "$(printf '%s\n' "$_t" | jpy "d['id']")" 5000 5000 \
    500 400 ) &
  _rz=$!
  _resize=$(capture_as "$S/ctx.sock" stream wfm-tick 10)
  # Only the resizer: a bare `wait` also waits for wayfire and every client.
  wait "$_rz"
  _detail="sandbox lists [$_mine]; own [$_own]; foreign [$_foreign];"
  _detail="$_detail personal asks for it [$_veiled];"
  _detail="$_detail off-screen [$_stream]; resized mid-stream [$_resize]"
  _ok=0
  has "$_mine" "toplevel wfm-foot" && _ok=1        # a personal window leaked
  has "$_mine" "toplevel wfm-tick" || _ok=1        # its own window missing
  has "$_mine" "lists 1" || _ok=1                  # exactly one list
  has "$_all" "toplevel wfm-foot" || _ok=1         # personal sees everything
  has "$_all" "toplevel wfm-tick" || _ok=1
  case $_own in "captured "*" 0 255 0") ;; *) _ok=1 ;; esac
  [ "$_foreign" = "not found" ] || _ok=1
  case $_veiled in "captured "*" 0 0 0") ;; *) _ok=1 ;; esac
  # retries 0: a session opened AFTER the move must be told the new size
  [ "$_stream" = "streamed 3 retries 0" ] || _ok=1
  [ "$_resize" = "streamed 10 retries 1" ] || _ok=1
  check toplevel-capture "$_ok" "$_detail"
}

# check_xdpw: the patched portal backend against both sockets (see the
# header). Every process is started by name and stopped by its own pid.
XDPW=${WFM_LIVE_XDPW:-$P/libexec/xdg-desktop-portal-wlr}
# check_screen_capture: an enclave's SCREEN share draws its own windows and
# nothing else. Through the enclave socket: exactly one screen-capture global
# (its own: the allowlist never names the protocol), an enclave window drawn
# WHOLE where a personal one covers it, no personal pixel and no enclave mark,
# and the window's decorations exactly as on screen. Through the personal
# socket, the screen with the enclave window BLACK (titlebar and mark too),
# the personal window above it still drawn over it.
check_screen_capture() {
  for _v in wfm-foot wfm-enclave; do
    _i=$(wait_view "v['app-id'] == '$_v'" | jpy "d['id']") &&
      place "$_i" 5000 5000 300 200
  done
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN foot -c "$T/foot.ini" \
    --app-id wfm-blue -o colors.background=0000ff sleep 600 \
    > "$S/blue.log" 2>&1 &
  CTX_PIDS="$CTX_PIDS $!"
  _b=$(wait_view "v['app-id'] == 'wfm-blue'") || {
    check screen-capture 1 "the enclave window never mapped"; return; }
  client red foot -c "$T/foot.ini" --app-id wfm-red \
    -o colors.background=ff0000 sleep 600
  CTX_PIDS="$CTX_PIDS $!"
  _r=$(wait_view "v['app-id'] == 'wfm-red'") || {
    check screen-capture 1 "the personal window never mapped"; return; }
  place "$(printf '%s\n' "$_b" | jpy "d['id']")" 100 150 500 400
  place "$(printf '%s\n' "$_r" | jpy "d['id']")" 350 300 500 400
  sleep 1
  # 450,450 is under BOTH (red on top); 300,160 is the blue window's titlebar;
  # 200,300 is blue only.
  _en=$(capture_as "$S/ctx.sock" screen HEADLESS-1 450,450 300,160 \
    200,300 | tr '\n' ' ')
  _pe=$(capture_as "$WLD" screen HEADLESS-1 450,450 300,160 200,300 \
    | tr '\n' ' ')
  _cnt() { printf '%s\n' "$1" | sed -n "s/.* $2 \([0-9]*\) .*/\1/p"; }
  _px() { printf '%s\n' "$1" |
    sed -n "s/.*at $2 \([0-9]* [0-9]* [0-9]*\).*/\1/p"; }
  _ok=0
  has "$_en" "managers 1 " || _ok=1                # its own, and only that
  has "$_pe" "managers 1 " || _ok=1                # the veiled one only
  [ "$(_cnt "$_en" red)" = 0 ] || _ok=1            # nothing personal
  [ "$(_cnt "$_en" magenta)" = 0 ] || _ok=1        # no enclave mark
  [ "$(_cnt "$_pe" red)" -gt 0 ] 2>/dev/null || _ok=1  # personal is drawn
  [ "$(_cnt "$_pe" blue)" = 0 ] || _ok=1           # no enclave content
  [ "$(_cnt "$_pe" magenta)" = 0 ] || _ok=1        # nor its mark
  [ "$(_px "$_en" '450 450')" = "0 0 255" ] || _ok=1   # drawn whole
  [ "$(_px "$_pe" '450 450')" = "255 0 0" ] || _ok=1   # red still above it
  [ "$(_px "$_en" '200 300')" = "0 0 255" ] || _ok=1
  [ "$(_px "$_pe" '200 300')" = "0 0 0" ] || _ok=1     # veiled
  _tb=$(_px "$_en" '300 160')
  case $_tb in ''|'0 0 0'|'0 0 255') _ok=1 ;; esac     # a titlebar is drawn
  [ "$(_px "$_pe" '300 160')" = "0 0 0" ] || _ok=1     # and veiled too
  check screen-capture "$_ok" "enclave [$_en]; personal [$_pe]"
}

check_xdpw() {
  _why=
  for _c in pipewire dbus-run-session busctl; do
    dep_have cmd "$_c" || _why=$DEP_WHY
  done
  [ -x "$XDPW" ] || _why="no backend at $XDPW"
  # build_pwconsume built it unless the headers are missing
  dep_have file /usr/include/pipewire-0.3/pipewire/pipewire.h || _why=$DEP_WHY
  if [ -n "$_why" ]; then
    printf '  skip xdpw-window-only: %s\n' "$_why"; return
  fi
  XDG_RUNTIME_DIR=$RUN pipewire > "$S/pw.log" 2>&1 &
  _pw=$!
  _i=0
  until [ -S "$RUN/pipewire-0" ] || [ "$_i" -ge 50 ]; do
    _i=$((_i + 1)); sleep 0.1
  done
  _x() {   # <display> <dir>
    mkdir -p "$2"
    # The ticker keeps drawing; any other window here is still, and a still
    # window's stream yields one frame, which reads like a stall.
    WINDOW_PICK='\[wfm-tick\]$' XDG_RUNTIME_DIR=$RUN timeout 60 \
      dbus-run-session --config-file="$HERE/test/live-xdpw-bus.conf" -- \
      sh "$HERE/test/live-xdpw" "$XDPW" "$1" "$2" "$T/pwconsume" \
      2> "$2/err" | tr '\n' ' '
  }
  _sb=$(_x "$S/ctx.sock" "$S/xdpw-sandbox")
  _pl=$(_x "$RUN/$WLD" "$S/xdpw-plain")
  kill "$_pw" 2>/dev/null; wait "$_pw" 2>/dev/null
  # The chooser's lines end "(<identifier>) [<app-id>]" (the app id is
  # xdpw-chooser-app-id's, for the picker's icons); the capture client lists
  # "toplevel <app-id> <identifier>". The two sets of PAIRS must be EQUAL,
  # taken straight after, so the count cannot drift between two looks, and a
  # label that lost or mangled its app id fails here.
  _own=$(capture_as "$S/ctx.sock" list \
    | awk '$1 == "toplevel" {print $3 "/" $2}' | sort | tr '\n' ' ')
  _got=$(sed -n 's/^Window: .*(\([0-9a-f]*\)) \[\([^]]*\)\]$/\1\/\2/p' \
    "$S/xdpw-sandbox/offered" 2>/dev/null | sort | tr '\n' ' ')
  _mon=$(grep -c '^Monitor' "$S/xdpw-sandbox/offered" 2>/dev/null) || _mon=0
  _ok=0
  # Screens AND windows through the sandbox: toplevel-capture gives the
  # enclave a screen source that draws only its own windows, so the backend
  # takes upstream's path and offers monitors (one per output, 2 here). The
  # window-only patch still guards a compositor without that source.
  has "$_sb" "types 3 " || _ok=1
  [ "$_got" = "$_own" ] || _ok=1          # exactly its own windows
  [ -n "$_own" ] || _ok=1                 # and it has some to offer
  [ "$_mon" = 2 ] || _ok=1                # a monitor per output
  has "$_sb" "started 0 " || _ok=1        # Start created a stream
  has "$_sb" "streams 1 " || _ok=1
  # and something can READ it: Start succeeding is not a share working
  case $_sb in *"consumed "[1-9]*) ;; *) _ok=1 ;; esac
  has "$_sb" "monitor 0 " || _ok=1        # a monitor share starts
  case $_sb in *"screen consumed "[1-9]*) ;; *) _ok=1 ;; esac  # and is read
  # A second session handed the first one's restore data reuses the window
  # without asking (Chrome previews through one session and shares through
  # another; 0.8.1 restores only outputs, so the person picked twice).
  has "$_sb" "restore yes" || _ok=1
  has "$_sb" "reprompt 0 " || _ok=1
  case $_sb in *"restored consumed "[1-9]*) ;; *) _ok=1 ;; esac
  has "$_sb" "alive yes" || _ok=1         # and it survived all of it
  has "$_pl" "types 3 " || _ok=1          # the plain client keeps both
  case $_pl in *"consumed "[1-9]*) ;; *) _ok=1 ;; esac
  check xdpw-window-only "$_ok" "sandbox [$_sb] offered [$_got] own [$_own]\
 monitors $_mon; plain [$_pl]"
}

# ident_of <list output> <app-id>: the identifier that list gave the window
ident_of() {
  printf '%s\n' "$1" | awk -v a="$2" '$1 == "toplevel" && $2 == a { print $3 }'
}
# ipc_ids <view json>: "<toplevel-identifier>|<security-context's>"
ipc_ids() {
  printf '%s\n' "$1" | jpy "'%s|%s' % (d.get('toplevel-identifier', ''),
    d.get('security-context', {}).get('toplevel-identifier', ''))"
}

# check_ipc_identifier: after check_toplevel_capture, with its ticker (an
# enclave window) and the personal foot still mapped
check_ipc_identifier() {
  _mine=$(capture_as "$S/ctx.sock" list); _all=$(capture_as "$WLD" list)
  _ti=$(ident_of "$_mine" wfm-tick); _tp=$(ident_of "$_all" wfm-tick)
  _fp=$(ident_of "$_all" wfm-foot)
  _t=$(ipc_ids "$(wait_view "v['app-id'] == 'wfm-tick'")")
  _f=$(ipc_ids "$(wait_view "v['app-id'] == 'wfm-foot'")")
  python3 -I "$HERE/test/live-ipc" "$SOCK" --watch view-mapped \
    > "$S/watch.log" 2>&1 &
  CTX_PIDS="$CTX_PIDS $!"
  until_true "grep -q watching '$S/watch.log'"
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN foot -c "$T/foot.ini" \
    --app-id wfm-idev sleep 600 > "$S/idev.log" 2>&1 &
  CTX_PIDS="$CTX_PIDS $!"
  until_true "grep -q '\"event\"' '$S/watch.log'"
  _ev=$(grep '"event"' "$S/watch.log" | jpy "d['view']['app-id']")
  _ev="$_ev $(ipc_ids "$(grep '"event"' "$S/watch.log" | jpy \
    "json.dumps(d['view'])")")"
  _d="enclave list [$_ti] plain list [$_tp] ipc [$_t];"
  _d="$_d personal plain [$_fp] ipc [$_f]; mapped event [$_ev]"
  _ok=0
  [ -n "$_ti" ] && [ -n "$_tp" ] && [ -n "$_fp" ] || _ok=1
  [ "$_ti" != "$_tp" ] || _ok=1           # each list mints its own
  [ "$_t" = "$_tp|$_ti" ] || _ok=1
  [ "$_f" = "$_fp|" ] || _ok=1             # personal: no instance identifier
  case $_ev in "wfm-idev "?*"|"?*) ;; *) _ok=1 ;; esac   # both, at map
  check ipc-identifier "$_ok" "$_d"
}

# act_display <personal|titan|work>: the socket a client of that side uses
act_display() {
  case $1 in personal) echo "$WLD" ;; titan) echo "$S/ctx.sock" ;;
    *) echo "$S/ctx-$1.sock" ;; esac
}

# until_true <shell condition>: poll it for up to 5s; returns its last status
until_true() {
  _u=0
  until eval "$1"; do
    _u=$((_u + 1)); [ "$_u" -lt 50 ] || return 1; sleep 0.1
  done
}
focused_app() {
  ipc window-rules/get-focused-view | jpy "d['info']['app-id']"
}

# act_case <creator side> <target side> <surface|nosurface>: one activation.
# Appends to $_got: "a" if the target took focus (honoured), "c" if the
# creator kept it, "x" no token, "?" no request. Runs in THIS shell, never in
# $(...): a subshell would lose the case counter and the recorded PIDs.
act_case() {
  _n=$((_n + 1)); _ci=$S/c$_n.in; _ai=$S/a$_n.in
  mkfifo "$_ci" "$_ai"
  WAYLAND_DISPLAY=$(act_display "$1") XDG_RUNTIME_DIR=$RUN "$T/activate" \
    token "c$_n" < "$_ci" > "$S/c$_n.out" 2> "$S/c$_n.err" &
  ACT_PIDS="$ACT_PIDS $!"
  exec 7> "$_ci"
  WAYLAND_DISPLAY=$(act_display "$2") XDG_RUNTIME_DIR=$RUN "$T/activate" \
    activate "a$_n" < "$_ai" > "$S/a$_n.out" 2>&1 &
  ACT_PIDS="$ACT_PIDS $!"
  exec 8> "$_ai"
  wait_view "v['app-id'] == 'a$_n'" > /dev/null
  _c=$(wait_view "v['app-id'] == 'c$_n'" | jpy "d['id']")
  ipc window-rules/focus-view "{\"id\": $_c}" > /dev/null
  # Wait on the CONDITIONS, never a fixed sleep: the session is busy (a
  # software renderer, earlier checks' clients), and a token minted before
  # focus lands is refused for a reason unrelated to this test.
  until_true "[ \"\$(focused_app)\" = c$_n ]"
  sleep 0.2   # the enter event, and its serial, reach the client
  echo "$3" >&7
  until_true "grep -q '^token' '$S/c$_n.out'"
  _tok=$(sed -n 's/^token //p' "$S/c$_n.out")
  printf '%s\n' "$_tok" >&8
  until_true "grep -q requested '$S/a$_n.out'"
  sleep 0.3   # the focus change, if any, is applied
  if [ -z "$_tok" ]; then _got=${_got}x
  elif ! grep -q requested "$S/a$_n.out"; then _got=$_got'?'
  else _got=$_got$(focused_app | cut -c1)
  fi
  exec 7>&- 8>&-
}

# act_far <same|other>: a PERSONAL token activating a TITAN window that is
# not on screen: it sits on HEADLESS-1's workspace (0,0) while that output
# shows (1,0), and the creator is on HEADLESS-1 (same) or HEADLESS-2
# (other). Prints "<HEADLESS-1 workspace x,y> <focused app> <focused output>"
# afterwards; honoured and brought on screen is "0,0 <target> HEADLESS-1".
act_far() {
  _n=$((_n + 1)); _ci=$S/c$_n.in; _ai=$S/a$_n.in
  mkfifo "$_ci" "$_ai"
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN "$T/activate" token "c$_n" \
    < "$_ci" > "$S/c$_n.out" 2> "$S/c$_n.err" &
  ACT_PIDS="$ACT_PIDS $!"
  exec 7> "$_ci"
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN "$T/activate" \
    activate "a$_n" < "$_ai" > "$S/a$_n.out" 2>&1 &
  ACT_PIDS="$ACT_PIDS $!"
  exec 8> "$_ai"
  _a=$(wait_view "v['app-id'] == 'a$_n'" | jpy "d['id']")
  _c=$(wait_view "v['app-id'] == 'c$_n'" | jpy "d['id']")
  _o1=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-1'][0]" \
    < "$S/outputs.json")
  _o2=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-2'][0]" \
    < "$S/outputs.json")
  ipc vswitch/set-workspace "{\"x\": 0, \"y\": 0, \"output-id\": $_o1}" \
    > /dev/null
  ipc window-rules/configure-view "{\"id\": $_a, \"output_id\": $_o1}" \
    > /dev/null
  if [ "$1" = same ]; then
    ipc window-rules/configure-view "{\"id\": $_c, \"output_id\": $_o1}" \
      > /dev/null
    ipc vswitch/set-workspace "{\"x\": 1, \"y\": 0, \"output-id\": $_o1,
      \"view-id\": $_c}" > /dev/null
  else
    ipc window-rules/configure-view "{\"id\": $_c, \"output_id\": $_o2}" \
      > /dev/null
    ipc vswitch/set-workspace "{\"x\": 1, \"y\": 0, \"output-id\": $_o1}" \
      > /dev/null
  fi
  ipc window-rules/focus-view "{\"id\": $_c}" > /dev/null
  until_true "[ \"\$(focused_app)\" = c$_n ]"
  _before=$(ipc window-rules/output-info "{\"id\": $_o1}" \
    | jpy "'%d,%d' % (d['workspace']['x'], d['workspace']['y'])")
  sleep 0.2
  echo surface >&7
  until_true "grep -q '^token' '$S/c$_n.out'"
  sed -n 's/^token //p' "$S/c$_n.out" >&8
  until_true "grep -q requested '$S/a$_n.out'"
  sleep 0.3
  printf '%s %s %s %s\n' "$_before" \
    "$(ipc window-rules/output-info "{\"id\": $_o1}" \
      | jpy "'%d,%d' % (d['workspace']['x'], d['workspace']['y'])")" \
    "$(focused_app)" \
    "$(ipc window-rules/get-focused-output | jpy "d['info']['name']")"
  exec 7>&- 8>&-
}

check_activation() {
  client actctx "$T/secctx" "$S/ctx-work.sock" work; ACT_PIDS=$!
  client kbd "$T/activate" kbd; ACT_PIDS="$ACT_PIDS $!"
  sleep 1
  _n=0; _got=
  for _c in "titan titan surface" "titan personal surface" \
            "titan work surface" "personal titan surface" \
            "personal personal surface" "personal titan nosurface" \
            "personal personal nosurface"; do
    # shellcheck disable=SC2086  # the case is three words on purpose
    act_case $_c
  done
  [ "$_got" = accaaca ]
  check activation $? "got [$_got], want [accaaca] (a: honoured, c: denied)"

  act_far same > "$S/far-same"; _fs=$(cat "$S/far-same"); _ns=$_n
  act_far other > "$S/far-other"; _fo=$(cat "$S/far-other")
  # "<before> <after> <focused> <output>": shown (1,0) before, (0,0) after
  if [ "$_fs" = "1,0 0,0 a$_ns HEADLESS-1" ] \
    && [ "$_fo" = "1,0 0,0 a$_n HEADLESS-1" ]; then
    check activation-far 0 "brought on screen: same output [$_fs], other
    output [$_fo]"
  else
    check activation-far 1 "want '1,0 0,0 a$_ns HEADLESS-1' and '1,0 0,0
    a$_n HEADLESS-1', got [$_fs] and [$_fo]"
  fi
}

# act_mint <side>: map a creator window on that side, focus it, and mint a
# token from its surface into $_tok (empty if refused). Its fifo stays open
# on fd 7 until the caller closes it. Runs in THIS shell (see act_case).
# After act_target, whose new window would otherwise take the focus.
act_mint() {
  _ci=$S/c$_n.in; mkfifo "$_ci"
  WAYLAND_DISPLAY=$(act_display "$1") XDG_RUNTIME_DIR=$RUN "$T/activate" \
    token "c$_n" < "$_ci" > "$S/c$_n.out" 2> "$S/c$_n.err" &
  ACT_PIDS="$ACT_PIDS $!"
  exec 7> "$_ci"
  _c=$(wait_view "v['app-id'] == 'c$_n'" | jpy "d['id']")
  ipc window-rules/focus-view "{\"id\": $_c}" > /dev/null
  until_true "[ \"\$(focused_app)\" = c$_n ]"
  sleep 0.2
  echo surface >&7
  until_true "grep -q '^token' '$S/c$_n.out'"
  _tok=$(sed -n 's/^token //p' "$S/c$_n.out")
}

# act_target <side>: map a window on that side that never uses a token
# itself; its view id in $_aid, its app-id a$_n.
act_target() {
  _n=$((_n + 1)); _ai=$S/a$_n.in; mkfifo "$_ai"
  WAYLAND_DISPLAY=$(act_display "$1") XDG_RUNTIME_DIR=$RUN "$T/activate" \
    activate "a$_n" < "$_ai" > "$S/a$_n.out" 2>&1 &
  ACT_PIDS="$ACT_PIDS $!"
  exec 8> "$_ai"
  _aid=$(wait_view "v['app-id'] == 'a$_n'" | jpy "d['id']")
}

# act_ipc <view id> <token>: xdg-activation/activate-view; prints "ok" or
# the error's code ("nocode" for an error without one: stock's unknown
# method), then ":" and the first letter of the focused app
act_ipc() {
  _r=$(ipc xdg-activation/activate-view "{\"id\": $1, \"token\": \"$2\"}" \
    | jpy "d.get('code', 'nocode') if 'error' in d else d.get('result')")
  sleep 0.3
  printf '%s:%s' "$_r" "$(focused_app | cut -c1)"
}

# The token-gated IPC raise (severance's enclave raise). Each case appends
# one "<reply>:<focused>" word to $_got.
check_activation_ipc() {
  _got=
  # a personal token raises a titan window on a workspace not shown, and
  # brings it on screen; the same token again is refused: it was consumed
  act_target titan; act_mint personal
  _o1=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-1'][0]" \
    < "$S/outputs.json")
  ipc vswitch/set-workspace "{\"x\": 0, \"y\": 0, \"output-id\": $_o1}" \
    > /dev/null
  ipc window-rules/configure-view "{\"id\": $_aid, \"output_id\": $_o1}" \
    > /dev/null
  _o2=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-2'][0]" \
    < "$S/outputs.json")
  ipc window-rules/configure-view "{\"id\": $_c, \"output_id\": $_o2}" \
    > /dev/null
  ipc vswitch/set-workspace "{\"x\": 1, \"y\": 0, \"output-id\": $_o1}" \
    > /dev/null
  ipc window-rules/focus-view "{\"id\": $_c}" > /dev/null
  until_true "[ \"\$(focused_app)\" = c$_n ]"
  _got="$_got $(act_ipc "$_aid" "$_tok")"
  _ws=$(ipc window-rules/output-info "{\"id\": $_o1}" \
    | jpy "'%d,%d' % (d['workspace']['x'], d['workspace']['y'])")
  ipc window-rules/focus-view "{\"id\": $_c}" > /dev/null
  until_true "[ \"\$(focused_app)\" = c$_n ]"
  _got="$_got $(act_ipc "$_aid" "$_tok")"
  _got="$_got $(act_ipc "$_aid" "wfm-no-such-token")"
  # a malformed request is refused with a code too: an uncoded error reads
  # as "no such method" to severance
  for _q in '{"token": "t"}' "{\"id\": \"$_aid\", \"token\": \"t\"}"; do
    _got="$_got $(ipc xdg-activation/activate-view "$_q" \
      | jpy "d.get('code', 'nocode')")"
  done
  exec 7>&- 8>&-
  # no such view: refused, and the token survives the failure
  act_target titan; act_mint personal
  _got="$_got $(act_ipc 4000000 "$_tok") $(act_ipc "$_aid" "$_tok")"
  exec 7>&- 8>&-
  # an enclave's token never raises a window outside its instance
  act_target personal; act_mint titan
  _got="$_got $(act_ipc "$_aid" "$_tok")"
  exec 7>&- 8>&-
  # an expired token is gone: wlroots destroys it on its timer
  ipc wayfire/set-config-options '{"xdg-activation/timeout": "1"}' \
    > /dev/null
  act_target titan; act_mint personal; sleep 1.5
  _got="$_got $(act_ipc "$_aid" "$_tok")"
  exec 7>&- 8>&-
  ipc wayfire/set-config-options '{"xdg-activation/timeout": "30"}' \
    > /dev/null
  _want=" ok:a bad-token:c bad-token:c bad-request bad-request"
  _want="$_want no-view:c ok:a denied:c bad-token:c"
  [ "$_got|$_ws" = "$_want|0,0" ]
  check activation-ipc $? "got [$_got] on (${_ws:-?}), want [$_want] on
    (0,0)"
}

# Session 2: two scale-1 outputs, for everything else.
session_main() {
  write_ini "$T/main.ini" "$(printf '%s\n' '[output:HEADLESS-1]' \
    'mode = 1280x720@60000' '' '[output:HEADLESS-2]' 'mode = 1280x720@60000')"
  start_wayfire "$T/s2" "$T/main.ini" 2
  check_startup_image
  check_secctx
  start_foot
  if _foot=$(wait_view "v['app-id'] == 'wfm-foot'"); then
    check_pixdecor "$_foot"
    check_filters "$_foot"
    check_enclave_mark "$_foot"
    check_ipc_context "$_foot"
    check_toplevel_capture
    check_screen_capture
    check_xdpw
    check_ipc_identifier
    check_activation
    check_activation_ipc
    check_ipc_size "$_foot"
  else
    check pixdecor 1 "foot never mapped"; check filters 1 "foot never mapped"
    check enclave-mark 1 "foot never mapped"
    check ipc-context 1 "foot never mapped"
    check toplevel-capture 1 "foot never mapped"
    check screen-capture 1 "foot never mapped"
    check ipc-identifier 1 "foot never mapped"
    check activation 1 "foot never mapped"
    check activation-ipc 1 "foot never mapped"
    check ipc-size 1 "foot never mapped"
  fi
  client dialog python3 -I "$HERE/test/live-dialog"; DLG_PID=$!
  check_ipc_guard
  _live_stop
}

# Session 4: pixdecor with shadows and rounded corners, and an enclave window
# it decorates. pixdecor counts its shadow in the view geometry, which once
# made the frame float a shadow-width off the window.
session_hug() {
  { printf '%s\n' '[core]' "plugins = $PLUGINS" \
      'preferred_decoration_mode = server' 'xwayland = false' '' \
      '[pixdecor]' 'border_size = 4' 'overlay_engine = rounded_corners' \
      'shadow_radius = 8' 'rounded_corner_radius = 12' '' \
      '[security-context-v1]' \
      "allowed_protocols = $(printf '%s' "$ALLOW zxdg_decoration_manager_v1" \
        | sed 's/ /, /g')" '' \
      '[enclave-mark]' 'thickness = 6' 'colors = titan=1.0 0.0 1.0 1.0' '' \
      '[output:HEADLESS-1]' 'mode = 1280x720@60000'
  } > "$T/hug.ini"
  start_wayfire "$T/s4" "$T/hug.ini" 1
  client secctx "$T/secctx" "$S/ctx.sock" titan; SC_PID=$!
  until_true "grep -q ready '$S/secctx.log'"
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN foot -c "$T/foot.ini" \
    --app-id wfm-hug sleep 600 > "$S/hug.log" 2>&1 &
  ENC_PID=$!
  if ! _h=$(wait_view "v['app-id'] == 'wfm-hug'"); then
    check mark-hugs 1 "the enclave foot never mapped"; _live_stop; return
  fi
  place "$(printf '%s\n' "$_h" | jpy "d['id']")" 100 80 800 500
  sleep 1
  check_mark_hugs "$(printf '%s\n' "$_h" | jpy "d['id']")"
  _live_stop
}

# check_mark_hugs <view id>: probe the frame against the VISIBLE window,
# which is the client plus pixdecor's border (4), without its shadow
check_mark_hugs() {
  _g=$(ipc window-rules/view-info "{\"id\": $1}" | jpy "'%d %d %d %d %d %d' % (
    d['info']['base-geometry']['x'], d['info']['base-geometry']['y'],
    d['info']['base-geometry']['width'], d['info']['base-geometry']['height'],
    d['info']['base-geometry']['x'] - d['info']['geometry']['x'] - 4,
    0)")
  # shellcheck disable=SC2086  # six numbers
  set -- $_g
  _vl=$(($1 - 4)); _vr=$(($1 + $3 + 4)); _vb=$(($2 + $4 + 4)); _sh=$5
  _mid=$(($2 + $4 / 2))
  _in=$(at $((_vl - 3)) "$_mid")            # in the frame, on the edge
  _old=$(at $((_vl - _sh - 3)) "$_mid")     # where a shadow-width-out frame was
  _edge=$(at $((_vr + 5)) $((_vb - 30)))    # right edge, clear of the corner
  _corner=$(at $((_vr + 5)) $((_vb + 5)))   # the square corner's own pixel
  _d="shadow $_sh; edge [$_in] shadow-out [$_old] right [$_edge]"
  _d="$_d corner [$_corner]"
  if [ "$_in" = "$MARK" ] && [ "$_old" != "$MARK" ] && \
     [ "$_edge" = "$MARK" ] && [ "$_corner" != "$MARK" ]; then
    check mark-hugs 0 "$_d"
  else
    check mark-hugs 1 "$_d (mark is [$MARK])"
  fi
}

# Session: the POINTER in an enclave's screen share, which is drawn only when
# the topmost window under it is the enclave's own (user's call, 2026-11-15).
# Its own session, since stipc (which moves the pointer) must not touch the
# main session's checks. An enclave window with a personal one over part of
# it; the pointer placed over the enclave window, over the personal window
# and over nothing, and each share taken with and without paint_cursors.
session_pointer() {
  write_ini "$T/ptr.ini" "$(printf '%s\n' '[output:HEADLESS-1]' \
    'mode = 1280x720@60000')"
  sed -i "s/^plugins = .*/& stipc/" "$T/ptr.ini"
  start_wayfire "$T/s9" "$T/ptr.ini" 1
  client secctx "$T/secctx" "$S/ctx.sock" titan; SC_PID=$!
  until_true "grep -q ready '$S/secctx.log'"
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN foot -c "$T/foot.ini" \
    --app-id wfm-blue -o colors.background=0000ff sleep 600 \
    > "$S/blue.log" 2>&1 &
  ENC_PID=$!
  # The personal window maps SECOND, so it is on top where the two overlap:
  # started together, either can win, and the test measures the wrong one.
  if ! _b=$(wait_view "v['app-id'] == 'wfm-blue'"); then
    check screen-pointer 1 "the enclave window never mapped"; _live_stop
    return
  fi
  client red foot -c "$T/foot.ini" --app-id wfm-red \
    -o colors.background=ff0000 sleep 600
  FOOT_PID=$!
  if ! _r=$(wait_view "v['app-id'] == 'wfm-red'"); then
    check screen-pointer 1 "the personal window never mapped"; _live_stop
    return
  fi
  place "$(printf '%s\n' "$_b" | jpy "d['id']")" 100 150 500 400
  place "$(printf '%s\n' "$_r" | jpy "d['id']")" 350 300 500 400
  sleep 1
  # <x> <y>: the pointer there, then "with|without" pixels just off its tip
  _shot() {
    ipc stipc/move_cursor "{\"x\": $1, \"y\": $2}" > /dev/null
    sleep 0.5
    _pts="$1,$2 $(($1 + 2)),$(($2 + 4)) $(($1 + 3)),$(($2 + 8))"
    export LIVE_CAPTURE_CURSORS=1
    # shellcheck disable=SC2086  # three points
    _w=$(capture_as "$S/ctx.sock" screen HEADLESS-1 $_pts | grep '^at' |
      tr '\n' ' ')
    unset LIVE_CAPTURE_CURSORS
    # shellcheck disable=SC2086
    _n=$(capture_as "$S/ctx.sock" screen HEADLESS-1 $_pts | grep '^at' |
      tr '\n' ' ')
    printf '%s|%s\n' "$_w" "$_n"
  }
  _en=$(_shot 200 300)     # over the enclave window: drawn
  _pe=$(_shot 500 450)     # over the personal window: not
  _no=$(_shot 1000 100)    # over nothing: not
  _ok=0
  [ -n "${_en%%|*}" ] || _ok=1
  [ "${_en%%|*}" != "${_en#*|}" ] || _ok=1
  [ "${_pe%%|*}" = "${_pe#*|}" ] || _ok=1
  [ "${_no%%|*}" = "${_no#*|}" ] || _ok=1
  check screen-pointer "$_ok" "with|without: over enclave [$_en]; over\
 personal [$_pe]; over nothing [$_no]"
  _live_stop
}

# Session 3: the same capture, on a real GPU, so a dmabuf path exists.
session_gpu() {
  _rn=
  for _n in /dev/dri/renderD*; do
    [ -r "$_n" ] && [ -w "$_n" ] && { _rn=$_n; break; }
  done
  if [ -z "$_rn" ] || [ ! -x "$T/capture-gbm" ]; then
    _why="no usable render node"
    if [ -n "$_rn" ]; then   # build_capture_gbm: no gbm, or no dmabuf xml
      if dep_have file /usr/include/gbm.h; then
        dep_have file /usr/share/pkgconfig/wayland-protocols.pc || :
        _why="needs linux-dmabuf-v1 (a newer $DEP_PKG)"
      else _why=$DEP_WHY; fi
    fi
    printf '  skip capture-gpu: %s\n' "$_why"
    return
  fi
  write_ini "$T/gpu.ini" "$(printf '%s\n' '[output:HEADLESS-1]' \
    'mode = 1280x720@60000')"
  WLR_RENDER_DRM_DEVICE=$_rn start_wayfire "$T/s3" "$T/gpu.ini" 1
  client gpu-win foot -o colors.background=00ff00 --app-id wfm-gpu sleep 600
  FOOT_PID=$!
  wait_view "v['app-id'] == 'wfm-gpu'" > /dev/null \
    || { check capture-gpu 1 "the window never mapped"; _live_stop; return; }
  _dma=$(capture_as "$WLD" capture-dmabuf wfm-gpu "$T/capture-gbm")
  _shm=$(capture_as "$WLD" capture wfm-gpu "$T/capture-gbm")
  _ok=1
  case "$_dma|$_shm" in
    "captured-dmabuf "*" 0 255 0 mod "*"|captured "*" 0 255 0") _ok=0 ;;
  esac
  check capture-gpu "$_ok" "on $_rn: dmabuf [$_dma]; shm [$_shm]"
  _live_stop
}

# Session 5: edge-warp. HEADLESS-2 at scale 2 is 640x360 logical beside
# HEADLESS-1's 1280x720, so HEADLESS-1's right edge has nothing beyond it
# below y=360. stipc feeds RELATIVE motion, which goes through wlroots'
# clamping exactly as a mouse does. edge-flipping is loaded too, with pointer
# flips ON (its default is off) and no approach detection, so any sample at
# an outer edge flips: the independence check needs a flipper that WOULD.
# A 9x9 wrapping grid, because on a 3-wide one three flips land back where
# they started and read as none (which is how the first draft passed a
# planted regression).
session_warp() {
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc edge-warp edge-flipping' \
    'xwayland = false' 'vwidth = 9' 'vheight = 9' '' \
    '[edge-flipping]' 'approach_zone_px = 0' 'max_approach_ms = 1000' \
    'enable_pointer_flip = true' 'wrap = true' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' '' \
    '[output:HEADLESS-2]' 'mode = 1280x720@60000' 'position = 1280,0' \
    'scale = 2' > "$T/warp.ini"
  start_wayfire "$T/s5" "$T/warp.ini" 2
  # Spaced past edge-flipping's 100ms tick: it samples the pointer on that
  # tick, so moves arriving faster are never judged at the edge at all.
  _wm() { ipc stipc/move_cursor "{\"x\": $1, \"y\": $2}" > /dev/null
    sleep 0.15; }
  _wc() { ipc window-rules/get_cursor_position \
    | jpy "'%d %d' % (int(d.get('pos', d)['x']), int(d.get('pos', d)['y']))"; }
  _ws() { ipc window-rules/list-outputs \
    | jpy "' '.join('%d,%d' % (o['workspace']['x'], o['workspace']['y'])
           for o in d)"; }
  _set() { ipc wayfire/set-config-options "{\"edge-warp/$1\": \"$2\"}" \
    > /dev/null; }
  _wa=$(_ws); _wm 640 400; _wm 0 400; _wm 640 400; _wb=$(_ws)
  [ "$_wa" != "$_wb" ]
  check edge-flip-armed $? "one sample at HEADLESS-1's outer left edge flips:
    workspaces $_wa -> $_wb"
  # The landing is INSET 16 from HEADLESS-2's last row, which is its outer
  # edge: a further sample there (the nudge) must flip nothing. Landing ON
  # that row did, in the first version of the plugin.
  _w0=$(_ws)
  _wm 640 400; _wm 1279 600; _wm 1300 600; _at=$(_wc); _wm 1301 343
  _w1=$(_ws)
  [ "$_at" = "1300 343" ] && [ "$_w1" = "$_w0" ]
  check edge-warp $? "pushed 21px right at y=600 (nothing beyond): at $_at,
    want 1300 343 on HEADLESS-2, 16 in from its edge; workspaces $_w1 (want
    $_w0, the landing flips nothing)"
  _set enabled false
  _wm 640 400; _wm 1279 600; _wm 1300 600; _wm 1300 600; _at=$(_wc)
  _w2=$(_ws)
  [ "$_at" = "1279 600" ] && [ "$_w2" = "$_w0" ]
  check edge-warp-off $? "switched off: at $_at (want 1279 600, a wall);
    workspaces $_w2 (want $_w0, no flip)"
  _set enabled true; _set proportional true
  _wm 640 400; _wm 1279 600; _wm 1300 600; _at=$(_wc)
  [ "$_at" = "1300 300" ]
  check edge-warp-prop $? "proportional: at $_at, want 1300 300 (600/720)"
  alive || died edge-warp
  _live_stop
}

# Session 6: output-commit-backoff. HEADLESS-1's every frame fails its test
# while $T/fail exists, as an undocked monitor's does before its hotplug is
# read, and a foot printing every 50ms keeps damaging it. The shim counts
# each failure into $T/fail.count. animate's startup fade runs throughout:
# its pre-render hook asks for a repaint INSIDE every paint, the shape any
# running animation has, so the retry timer alone would not break the loop
# (a build without paint()'s early return livelocks here; proven). The
# trigger is removed BEFORE teardown: a
# livelocked compositor cannot even handle SIGTERM (its signals come through
# the same starved event loop), and with the cause gone stock recovers too.
session_backoff() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules animate' \
    'xwayland = false' '' '[animate]' 'startup_duration = 120000ms linear' \
    '' '[output:HEADLESS-1]' 'mode = 1280x720@60000' > "$T/backoff.ini"
  WF_ENV="LD_PRELOAD=$T/failtest.so WFM_FAILTEST=$T/fail"
  WF_ENV="$WF_ENV WFM_FAILTEST_OUTPUT=HEADLESS-1"
  start_wayfire "$T/s6" "$T/backoff.ini" 1
  WF_ENV=
  client tick foot -c "$T/foot.ini" --app-id wfm-tick \
    sh -c 'while :; do date +%s.%N; sleep 0.05; done'
  FOOT_PID=$!
  wait_view "v['app-id'] == 'wfm-tick'" > /dev/null \
    || { check backoff-alive 1 "the redrawing window never mapped"
         _live_stop; return; }
  _n() { wc -c 2>/dev/null < "$T/fail.count" || echo 0; }
  _q() { timeout 3 python3 -I "$HERE/test/live-ipc" "$SOCK" "$1" \
    > /dev/null 2>&1; }
  : > "$T/fail"; sleep 0.5
  _c0=$(_n); _t0=$(date +%s%N)
  _ok=0
  for _m in window-rules/list-outputs window-rules/list-views \
            window-rules/list-outputs; do
    _q "$_m" || _ok=1
  done
  sleep 1
  _c1=$(_n); _t1=$(date +%s%N)
  check backoff-alive "$_ok" "IPC answered 3 calls while HEADLESS-1 failed
    every frame (stock: timeouts, it never polls again)"
  _ms=$(( (_t1 - _t0) / 1000000 )); _f=$((_c1 - _c0))
  _ok=1
  [ "$_f" -gt 0 ] && [ "$_f" -le $(( _ms * 3 / 32 + 5 )) ] && _ok=0
  check backoff-rate "$_ok" "$_f failures in ${_ms}ms (want 1 to ~1 per 16ms;
    stock: thousands)"
  rm -f "$T/fail"; sleep 1
  _c2=$(_n); sleep 1; _c3=$(_n)
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN timeout 5 \
    grim -o HEADLESS-1 "$S/shot.png" > "$S/grim.log" 2>&1
  _g=$?
  _ok=1
  [ "$_c3" = "$_c2" ] && [ "$_g" = 0 ] && _ok=0
  check backoff-recover "$_ok" "trigger removed: failures $_c2 -> $_c3 a second
    later (want no change), grim rc $_g (want 0)"
  alive || died backoff-alive
  _bp=$WF_PID
  _live_stop
  sleep 0.5; kill -KILL "$_bp" 2>/dev/null || :
}

# Session 7: the unplug, nested. A wayfire on the wayland backend inside a
# headless one: its outputs WL-1 and WL-2 are windows of the parent, and
# closing one makes wlroots destroy that output, the backend-side removal a
# hotplug is (so this checks the event that ENDS the real undock gets read,
# where backoff only took the fault away). The shim fails WL-2's every frame
# and stays on through the close; animate's fade damages every output
# without a client. Pixman, so the nested renderer needs nothing of the
# parent but shm.
session_unplug() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules' 'xwayland = false' '' \
    '[output:HEADLESS-1]' 'mode = 2560x1440@60000' > "$T/parent.ini"
  start_wayfire "$T/s7" "$T/parent.ini" 1
  _psock=$SOCK
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules animate' \
    'xwayland = false' '' '[animate]' 'startup_duration = 120000ms linear' \
    > "$T/nested.ini"
  _nsock=$S/nested.sock
  env -u DISPLAY -u WAYFIRE_SOCKET XDG_RUNTIME_DIR="$RUN" \
    WAYLAND_DISPLAY="$WLD" WLR_BACKENDS=wayland WLR_WL_OUTPUTS=2 \
    WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 _WAYFIRE_SOCKET="$_nsock" \
    LD_PRELOAD="$T/failtest.so" WFM_FAILTEST="$T/unplug" \
    WFM_FAILTEST_OUTPUT=WL-2 XDG_DATA_HOME="$T/data" \
    "$P/bin/wayfire" -c "$T/nested.ini" > "$S/nested.log" 2>&1 &
  _np=$!
  _q() { timeout 3 python3 -I "$HERE/test/live-ipc" "$1" "$2" ${3:+"$3"} \
    2>/dev/null; }
  _outs() { _q "$_nsock" window-rules/list-outputs \
    | jpy "' '.join(o['name'] for o in d)"; }
  _n() { wc -c 2>/dev/null < "$T/unplug.count" || echo 0; }
  _i=0; _o=
  until [ "$_o" = "WL-1 WL-2" ]; do
    _i=$((_i + 1)); _o=$(_outs 2>/dev/null)
    [ "$_i" -lt 50 ] || break
    sleep 0.2
  done
  [ "$_o" = "WL-1 WL-2" ] || { check unplug-removed 1 "the nested wayfire
    never came up with WL-1 and WL-2 (got '$_o')"
    kill -KILL "$_np" 2>/dev/null; _live_stop; return; }
  : > "$T/unplug"; sleep 1
  _c0=$(_n)
  _vid=$(_q "$_psock" window-rules/list-views | jpy "next(v['id'] for v in d
    if (v.get('title') or '').endswith('WL-2'))")
  _q "$_psock" window-rules/close-view "{\"id\": $_vid}" > /dev/null
  _i=0; _o=
  until [ "$_o" = WL-1 ] || [ "$_i" -ge 15 ]; do
    _i=$((_i + 1)); sleep 0.2; _o=$(_outs 2>/dev/null)
  done
  _ok=1
  [ "$_c0" -gt 0 ] && [ "$_o" = WL-1 ] && _ok=0
  check unplug-removed "$_ok" "WL-2 failing ($_c0 failures before the
    close), its window closed with the fault still on: nested outputs now
    '$_o' (want WL-1; stock never reads the removal)"
  _c1=$(_n); sleep 1; _c2=$(_n)
  [ "$_c1" = "$_c2" ]
  check unplug-quiet $? "failures $_c1 -> $_c2 a second later (want none:
    the failing output is gone)"
  rm -f "$T/unplug"; sleep 0.5
  kill "$_np" 2>/dev/null; _bp=$WF_PID
  _live_stop
  sleep 0.5; kill -KILL "$_np" "$_bp" 2>/dev/null || :
}

# Session 8b: xdg-stale-commit. live-lagger maps 400x300, stops answering
# configures, and is resized to 600x400 over IPC; then it commits a frame at
# its old size (acking nothing), catches up, and finally resizes itself.
# Commands go down a fifo held open on fd 7; each reply is waited for.
lag_do() {   # <command> <reply word>: send, print the reply line
  printf '%s\n' "$1" >&7
  _i=0
  until grep -q "^$2 " "$S/lagger.log" 2>/dev/null || [ "$_i" -ge 50 ]; do
    _i=$((_i + 1)); sleep 0.1
  done
  grep -m1 "^$2 " "$S/lagger.log" | cut -d' ' -f2
}
lag_view() {   # the lagger's view size, WxH
  ipc window-rules/list-views | jpy "'%dx%d' % next((v['geometry']['width'],
    v['geometry']['height']) for v in d if v.get('app-id') == 'wfm-lagger')"
}
session_stale() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules' 'xwayland = false' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' > "$T/stale.ini"
  start_wayfire "$T/s8b" "$T/stale.ini" 1
  mkfifo "$S/lag.in"
  exec 7<> "$S/lag.in"
  # Not through client(): an async command's stdin is /dev/null unless the
  # redirect is on the command itself.
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN "$T/lagger" wfm-lagger \
    < "$S/lag.in" > "$S/lagger.log" 2>&1 &
  ACT_PIDS="$ACT_PIDS $!"
  _v=$(wait_view "v.get('app-id') == 'wfm-lagger'") \
    || { exec 7>&-; died stale-timeout; _live_stop; return; }
  _id=$(printf '%s' "$_v" | jpy "d['id']")
  _cl=$(lag_do lag lagging)
  ipc window-rules/configure-view "{\"id\": $_id, \"geometry\":
    {\"x\": 0, \"y\": 0, \"width\": 600, \"height\": 400}}" > /dev/null
  sleep 0.5
  _vw=$(lag_view)
  [ "$_vw" = 600x400 ] && [ "$_cl" = 400x300 ]
  check stale-timeout $? "view $_vw, client $_cl (want 600x400, 400x300)"
  _cl=$(lag_do frame framed); sleep 0.3; _vw=$(lag_view)
  [ "$_vw" = 600x400 ] && [ "$_cl" = 400x300 ]
  check stale-commit $? "after a ${_cl} frame the view is $_vw (want
    600x400)"
  _cl=$(lag_do catchup caught-up); sleep 0.3; _vw=$(lag_view)
  [ "$_vw" = 600x400 ] && [ "$_cl" = 600x400 ]
  check stale-catchup $? "caught up, client $_cl, view $_vw (want both
    600x400)"
  _cl=$(lag_do grow grown); sleep 0.3; _vw=$(lag_view)
  [ "$_vw" = "$_cl" ] && [ "$_cl" != 600x400 ]
  check stale-own $? "client grew itself to $_cl, view $_vw (want equal)"
  exec 7>&-
  alive || died stale-own
  _live_stop
}

# Session 8: ipc-name-dropped-client. A client renames itself (prctl) so its
# name is unmistakable, sends requests and never reads a reply, until its
# socket buffer is full and wayfire drops it. The log line must carry ITS
# pid and name, and the reason. It stays alive (sleeping) while that
# happens, so the name is still there to be read.
session_ipcname() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules' 'xwayland = false' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' > "$T/ipcname.ini"
  start_wayfire "$T/s8" "$T/ipcname.ini" 1
  python3 -I - "$SOCK" > "$S/slow.out" 2>&1 <<'SLOWPY' &
import ctypes, json, os, socket, struct, sys, time
ctypes.CDLL(None).prctl(15, b"wfm-slowreader", 0, 0, 0)   # PR_SET_NAME
print(os.getpid(), flush=True)
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
body = json.dumps({"method": "window-rules/list-outputs", "data": {}})
msg = struct.pack("=I", len(body)) + body.encode()
s.setblocking(False)
for _ in range(20000):           # never read: the replies pile up
    try:
        s.send(msg)
    except BlockingIOError:
        time.sleep(0.01)
    except OSError:
        break                    # dropped: the point
time.sleep(5)
SLOWPY
  _sp=$!
  _i=0
  until grep -q 'Error sending json to client' "$S/wf.log" 2>/dev/null \
      || [ "$_i" -ge 100 ]; do
    _i=$((_i + 1)); sleep 0.1
  done
  _pid=$(head -1 "$S/slow.out" 2>/dev/null)
  _line=$(grep -m1 'Error sending json to client' "$S/wf.log" 2>/dev/null)
  case $_line in
    *"client pid $_pid (wfm-slowreader): Resource temporarily unavailable;"*)
      check ipc-name 0 "named: ${_line#*client }" ;;
    *) check ipc-name 1 "want 'pid $_pid (wfm-slowreader): Resource
    temporarily unavailable', got: '${_line:-no drop logged}'" ;;
  esac
  kill "$_sp" 2>/dev/null; alive || died ipc-name
  _live_stop
}

# --- idle-audit: who is holding idle off -----------------------------------
# A session of its own, because it loads stock `idle`, whose fullscreen
# inhibitor is the one real way to make wayfire's private counter disagree
# with the client inhibitors wlroots lists: inhibited, with nobody holding it.
# On this fleet `idle` is not loaded, so in production that reading means a
# counter that has drifted, which is the wayfire bug the plugin exists to name.
audit() { ipc idle-audit/list; }
session_idleaudit() {
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules wm-actions idle idle-audit' \
    'xwayland = false' '' '[idle]' 'screensaver_timeout = -1' \
    'dpms_timeout = -1' 'disable_on_fullscreen = true' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' > "$T/idleaudit.ini"
  start_wayfire "$T/s9" "$T/idleaudit.ini" 1
  _a=$(audit 2>&1)
  case $_a in
    *'"inhibited": false'*'"consistent": true'*'"inhibitors": []'*)
      check idle-audit-empty 0 "nothing held, nothing listed" ;;
    *) check idle-audit-empty 1 "with no client: $_a" ;;
  esac

  # A window that takes one, driven over a FIFO so the test decides when it
  # releases. `exec` keeps $! the client itself, so its pid is the one the
  # compositor must report.
  mkfifo "$S/inh.fifo" "$S/bare.fifo"
  client inh sh -c "exec '$T/inhibit' window wfm-inhibit < '$S/inh.fifo'"
  _ip=$!; ACT_PIDS="$ACT_PIDS $_ip"
  exec 7> "$S/inh.fifo"
  _v=$(wait_view "v['app-id'] == 'wfm-inhibit'") \
    || { check idle-audit-holder 1 "the inhibiting window never mapped"
         exec 7>&-; _live_stop; return; }
  _vid=$(printf '%s' "$_v" | jpy "d['id']")
  sleep 0.5
  _a=$(audit 2>&1)
  _got=$(printf '%s' "$_a" | jpy "' '.join(str(x) for x in (
    d['inhibited'], d['consistent'], len(d['inhibitors']),
    d['inhibitors'][0]['pid'], d['inhibitors'][0]['view-id'],
    d['inhibitors'][0]['app-id'], d['inhibitors'][0]['visible'],
    d['inhibitors'][0]['since'] is not None))" 2>&1)
  if [ "$_got" = "True True 1 $_ip $_vid wfm-inhibit True True" ]; then
    check idle-audit-holder 0 "pid $_ip, view $_vid, visible, timed"
  else
    check idle-audit-holder 1 "want 'True True 1 $_ip $_vid wfm-inhibit True
    True', got '$_got' from: $_a"
  fi

  ipc wm-actions/set-minimized "{\"view_id\": $_vid, \"state\": true}" \
    > /dev/null 2>&1
  sleep 0.3
  _got=$(audit | jpy "' '.join(str(x) for x in (d['inhibited'],
    d['inhibitors'][0]['minimized'], d['inhibitors'][0]['visible'])) \
    if d['inhibitors'] else 'none'" 2>&1)
  if [ "$_got" = "True True False" ]; then
    check idle-audit-hidden 0 "a minimized holder still inhibits, not visible"
  else
    check idle-audit-hidden 1 "want 'True True False', got '$_got'"
  fi

  echo release >&7
  sleep 0.5
  _a=$(audit 2>&1)
  case $_a in
    *'"inhibited": false'*'"inhibitors": []'*)
      if grep -q "inhibitor released by pid $_ip (" "$S/wf.log"; then
        check idle-audit-release 0 "released, and the log names pid $_ip"
      else
        check idle-audit-release 1 "released, but no log line names $_ip"
      fi ;;
    *) check idle-audit-release 1 "after release: $_a" ;;
  esac

  # One with no window behind it, then the client killed while it holds:
  # disconnecting must release it, which is what rules out a dead pid's
  # inhibitor lingering.
  client bare sh -c "exec '$T/inhibit' bare < '$S/bare.fifo'"
  _bp=$!; ACT_PIDS="$ACT_PIDS $_bp"
  exec 8> "$S/bare.fifo"
  sleep 0.8
  _got=$(audit | jpy "' '.join(str(x) for x in (len(d['inhibitors']),
    d['inhibitors'][0]['pid'] if d['inhibitors'] else 0,
    d['inhibitors'][0]['view-id'] if d['inhibitors'] else 0))" 2>&1)
  if [ "$_got" = "1 $_bp None" ]; then
    check idle-audit-bare 0 "a surface with no window: pid $_bp, view null"
  else
    check idle-audit-bare 1 "want '1 $_bp None', got '$_got'"
  fi
  kill "$_bp" 2>/dev/null
  sleep 0.5
  case $(audit 2>&1) in
    *'"inhibitors": []'*) check idle-audit-disconnect 0 "killed, released" ;;
    *) check idle-audit-disconnect 1 "a killed client's inhibitor stayed" ;;
  esac
  exec 8>&-

  # wayfire's counter up with no client inhibitor anywhere: stock idle's
  # fullscreen inhibitor, on the window that no longer holds one.
  ipc wm-actions/set-minimized "{\"view_id\": $_vid, \"state\": false}" \
    > /dev/null 2>&1
  ipc wm-actions/set-fullscreen "{\"view_id\": $_vid, \"state\": true}" \
    > /dev/null 2>&1
  sleep 0.5
  _a=$(audit 2>&1)
  case $_a in
    *'"inhibited": true'*'"consistent": false'*'"inhibitors": []'*)
      check idle-audit-drift 0 "inhibited with no client holding: flagged" ;;
    *) check idle-audit-drift 1 "fullscreen under stock idle: $_a" ;;
  esac
  exec 7>&-
  alive || died idle-audit
  _live_stop
}

# --- idle-awake: the window holding idle off, marked (tackup TW1) ---------
# A session of its own: enclave-mark draws the mark, idle-audit counts the
# holders, and the enclave client may take an inhibitor only because the
# allowlist here lists the protocol (production's does too). The awake colour
# is set to pure green so a pixel names it exactly; white is the default.
AWAKE="0 255 0"
# awake_strip <view id>: "<green> <magenta>" pixel counts in the strip just
# above the frame's right end, where the tabs sit (the name tab rightmost,
# the awake tab to its left). No pixdecor here, so the window box IS the
# view geometry, and thickness 6 puts the frame's top at y-6.
awake_strip() {
  _g=$(ipc window-rules/view-info "{\"id\": $1}" | jpy "'%d %d %d' % (
    d['info']['geometry']['x'], d['info']['geometry']['y'],
    d['info']['geometry']['width'])")
  set -- $_g
  _ox=$(jpy "[int(o['geometry']['x']) for o in d
    if o['name'] == 'HEADLESS-1'][0]" < "$S/outputs.json")
  _oy=$(jpy "[int(o['geometry']['y']) for o in d
    if o['name'] == 'HEADLESS-1'][0]" < "$S/outputs.json")
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -g \
    "$((_ox + $1 + $3 + 6 - 160)),$((_oy + $2 - 6 - 12)) 160x12" -t ppm - \
    | python3 -I -c 'import sys
d = sys.stdin.buffer.read()
px = d[d.index(b"255\n") + 4:]
g = m = 0
for i in range(0, len(px), 3):
    p = tuple(px[i:i + 3])
    if p == (0, 255, 0): g += 1
    elif p == (255, 0, 255): m += 1
print(g, m)'
}
# awake_edge <view id>: the pixel 3px left of the window, mid-height: inside
# a 6px frame, the background with none
awake_edge() {
  _g=$(ipc window-rules/view-info "{\"id\": $1}" | jpy "'%d %d' % (
    d['info']['geometry']['x'],
    d['info']['geometry']['y'] + d['info']['geometry']['height'] // 2)")
  set -- $_g
  at $(($1 - 3)) "$2"
}
session_awake() {
  _pl='ipc ipc-rules wm-actions security-context-v1 enclave-mark idle-audit'
  { printf '%s\n' '[core]' "plugins = $_pl" \
      'xwayland = false' '' '[security-context-v1]' \
      "allowed_protocols = $(printf '%s' "$ALLOW zwp_idle_inhibit_manager_v1" \
        | sed 's/ /, /g')" '' \
      '[enclave-mark]' 'thickness = 6' 'colors = titan=1.0 0.0 1.0 1.0' \
      'awake_color = 0.0 1.0 0.0 1.0' '' \
      '[output:HEADLESS-1]' 'mode = 1280x720@60000'
  } > "$T/awake.ini"
  start_wayfire "$T/s10" "$T/awake.ini" 1

  # A PLAIN holder: framed and tabbed in the awake colour, then released.
  mkfifo "$S/plain.fifo" "$S/enc.fifo" "$S/early.fifo"
  client plain sh -c "exec '$T/inhibit' window wfm-awake < '$S/plain.fifo'"
  _pp=$!; ACT_PIDS="$ACT_PIDS $_pp"
  exec 7> "$S/plain.fifo"
  _v=$(wait_view "v['app-id'] == 'wfm-awake'") \
    || { check idle-awake 1 "the plain holder never mapped"
         exec 7>&-; _live_stop; return; }
  _pv=$(printf '%s' "$_v" | jpy "d['id']")
  place "$_pv" 100 150 300 200
  sleep 0.8
  _e=$(awake_edge "$_pv"); _s=$(awake_strip "$_pv")
  # shellcheck disable=SC2086  # "<green> <magenta>"
  set -- $_s
  if [ "$_e" = "$AWAKE" ] && [ "$1" -gt 150 ] && [ "$2" = 0 ]; then
    check idle-awake 0 "plain holder: frame [$_e], tab [$_s]"
  else
    check idle-awake 1 "plain holder: frame [$_e] (want [$AWAKE]), tab
    green/magenta [$_s] (want >150 / 0); $(where "$_pv")"
  fi

  echo release >&7
  sleep 0.8
  _e=$(awake_edge "$_pv"); _s=$(awake_strip "$_pv")
  # shellcheck disable=SC2086
  set -- $_s
  if [ "$_e" != "$AWAKE" ] && [ "$1" = 0 ] \
    && grep -q "view $_pv released idle" "$S/wf.log"; then
    check idle-awake-release 0 "unmarked on release: edge [$_e], tab [$_s]"
  else
    check idle-awake-release 1 "after release: edge [$_e], tab [$_s], log:
    $(grep -c 'released idle' "$S/wf.log") release lines"
  fi
  exec 7>&-

  # An ENCLAVE holder: its own frame and name tab stay, the awake tab joins.
  client secctx "$T/secctx" "$S/ctx.sock" titan; SC_PID=$!
  until_true "grep -q ready '$S/secctx.log'"
  WAYLAND_DISPLAY=$S/ctx.sock XDG_RUNTIME_DIR=$RUN \
    sh -c "exec '$T/inhibit' window wfm-awake-enc < '$S/enc.fifo'" \
    > "$S/enc.log" 2>&1 &
  _ep=$!; ACT_PIDS="$ACT_PIDS $_ep"
  exec 8> "$S/enc.fifo"
  _v=$(wait_view "v['app-id'] == 'wfm-awake-enc'") \
    || { check idle-awake-enclave 1 "the enclave holder never mapped:
         $(cat "$S/enc.log")"; exec 8>&-; _live_stop; return; }
  _ev=$(printf '%s' "$_v" | jpy "d['id']")
  place "$_ev" 600 150 300 200
  sleep 0.8
  _e=$(awake_edge "$_ev"); _s=$(awake_strip "$_ev")
  # shellcheck disable=SC2086
  set -- $_s
  if [ "$_e" = "$MARK" ] && [ "$1" -gt 150 ] && [ "$2" -gt 150 ]; then
    check idle-awake-enclave 0 "enclave frame kept [$_e], tabs [$_s]"
  else
    check idle-awake-enclave 1 "enclave holder: frame [$_e] (want [$MARK]),
    green/magenta [$_s] (want both >150); $(where "$_ev")"
  fi
  echo release >&8
  sleep 0.8
  _e=$(awake_edge "$_ev"); _s=$(awake_strip "$_ev")
  # shellcheck disable=SC2086
  set -- $_s
  if [ "$_e" = "$MARK" ] && [ "$1" = 0 ] && [ "$2" -gt 150 ]; then
    check idle-awake-enclave-release 0 "still the enclave's: [$_e] [$_s]"
  else
    check idle-awake-enclave-release 1 "after release: frame [$_e] (want
    [$MARK]), green/magenta [$_s] (want 0 / >150)"
  fi
  exec 8>&-

  # Taken before the surface had a window at all: marked once it maps.
  client early sh -c "exec '$T/inhibit' early wfm-awake-early \
    < '$S/early.fifo'"
  _yp=$!; ACT_PIDS="$ACT_PIDS $_yp"
  exec 9> "$S/early.fifo"
  _v=$(wait_view "v['app-id'] == 'wfm-awake-early'") \
    || { check idle-awake-early 1 "the early holder never mapped"
         exec 9>&-; _live_stop; return; }
  _yv=$(printf '%s' "$_v" | jpy "d['id']")
  place "$_yv" 100 450 300 200
  sleep 0.8
  _e=$(awake_edge "$_yv")
  if [ "$_e" = "$AWAKE" ]; then
    check idle-awake-early 0 "inhibitor before the window: marked at map"
  else
    check idle-awake-early 1 "inhibitor before the window: edge [$_e]"
  fi

  # Fullscreen: the window being looked at is not marked.
  place "$_yv" 0 0 1280 720 true
  sleep 0.8
  _e=$(at 2 360); _f=$(at 640 2)
  if [ "$_e" != "$AWAKE" ] && [ "$_f" != "$AWAKE" ]; then
    check idle-awake-fullscreen 0 "fullscreen holder unmarked: [$_e] [$_f]"
  else
    check idle-awake-fullscreen 1 "fullscreen holder marked: [$_e] [$_f]"
  fi
  exec 9>&-
  alive || died idle-awake
  _live_stop
}

# --- wallpaper-slice: pre-cut per-output slices (hwdp W2) -----------------
# ppm <file> <w> <h> <r g b> [<r g b> for the right half]: a test image
ppm() {
  python3 -I -c 'import sys
w, h = int(sys.argv[2]), int(sys.argv[3])
a = bytes(int(v) for v in sys.argv[4].split())
b = bytes(int(v) for v in (sys.argv[5] if len(sys.argv) > 5
                           else sys.argv[4]).split())
row = a * (w // 2) + b * (w - w // 2)
open(sys.argv[1], "wb").write(b"P6\n%d %d\n255\n" % (w, h) + row * h)' "$@"
}
# out_px <output> <fx> <fy>: the pixel at that fraction of the output
out_px() {
  _g=$(jpy "[ '%d %d %d %d' % (o['geometry']['x'], o['geometry']['y'],
    o['geometry']['width'], o['geometry']['height'])
    for o in d if o['name'] == '$1'][0]" < "$S/outputs.json")
  # shellcheck disable=SC2086  # four numbers
  set -- $_g "$2" "$3"
  pixel "$(python3 -I -c "print(int($1 + $3 * $5))")" \
    "$(python3 -I -c "print(int($2 + $4 * $6))")"
}
session_wallslice() {
  _w=$T/wall; mkdir -p "$_w"
  ppm "$_w/plain.ppm" 64 64 "0 255 0"                 # green
  ppm "$_w/split.ppm" 64 36 "0 0 255" "255 255 0"     # blue | yellow
  ppm "$_w/absent.ppm" 64 64 "255 0 0"                # red: never shown
  ppm "$_w/night sky.ppm" 64 64 "255 0 255"           # magenta
  ppm "$_w/h2.ppm" 64 64 "0 255 255"                  # cyan
  ppm "$_w/fallback.ppm" 64 64 "255 255 255"          # white
  printf '%s\n' '# a slice manifest, as wallpaper-slicer -M writes one' \
    "0 0 HEADLESS-1 $_w/split.ppm" "0 0 HEADLESS-9 $_w/absent.ppm" \
    "0 0 $_w/plain.ppm" \
    "1 0 night sky.ppm" "1 0 HEADLESS-2 $_w/h2.ppm" \
    "0 1 HEADLESS-1 $_w/missing.ppm" "0 1 $_w/fallback.ppm" \
    > "$_w/slices.map"
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules vswitch workspace-wallpaper' \
    'xwayland = false' '' '[workspace-wallpaper]' "directory = $_w" \
    "manifest = $_w/slices.map" 'mode = fill' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' '' \
    '[output:HEADLESS-2]' 'mode = 1280x720@60000' 'scale = 2' \
    'position = 1280,0' > "$T/wallslice.ini"
  start_wayfire "$T/s12" "$T/wallslice.ini" 2
  ipc window-rules/list-outputs > "$S/outputs.json"
  _seen=
  for _ws in "0 0" "1 0" "0 1"; do
    # shellcheck disable=SC2086  # two numbers
    set -- $_ws
    for _o in $(jpy "' '.join(str(o['id']) for o in d)" < "$S/outputs.json")
    do
      ipc vswitch/set-workspace \
        "{\"x\": $1, \"y\": $2, \"output-id\": $_o}" > /dev/null 2>&1
    done
    sleep 0.6
    _seen="$_seen|$1,$2: $(out_px HEADLESS-1 0.25 0.5)/$(out_px \
      HEADLESS-1 0.75 0.5) $(out_px HEADLESS-2 0.25 0.5)/$(out_px \
      HEADLESS-2 0.75 0.5)"
  done
  _want="|0,0: 0 0 255/255 255 0 0 255 0/0 255 0"
  _want="$_want|1,0: 255 0 255/255 0 255 0 255 255/0 255 255"
  _want="$_want|0,1: 255 255 255/255 255 255 255 255 255/255 255 255"
  if [ "$_seen" = "$_want" ]; then
    check wallpaper-slice 0 "slice, fallback, absent output, spaced file"
  else
    check wallpaper-slice 1 "want [$_want] got [$_seen]"
  fi

  # The capability is the CODE's: one answer while any instance runs.
  _cap() { ipc workspace-wallpaper/capabilities 2>&1 | tr -d '\n '; }
  _c1=$(_cap)
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN wlr-randr --output HEADLESS-2 \
    --off > /dev/null 2>&1
  sleep 0.5
  _c2=$(_cap)
  ipc wayfire/set-config-options \
    '{"core/plugins": "ipc ipc-rules vswitch"}' > /dev/null 2>&1
  sleep 0.5
  _c3=$(_cap)
  case "$_c1|$_c2|$_c3" in
    *'"slices":true'*'|'*'"slices":true'*'|'*) _ok=0 ;; *) _ok=1 ;; esac
  case $_c3 in *slices*) _ok=1 ;; esac
  check wallpaper-caps "$_ok" "running [$_c1], one output off [$_c2],
    unloaded [$_c3]"
  _live_stop
}

# --- stacking: read and write z-order over IPC (usher, dock changes) ------
# Four foot windows, one colour each, stacked exactly over each other; the
# pixel at their centre is the top one's.
session_stacking() {
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc wm-actions wsets stacking' \
    'xwayland = false' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' \
    > "$T/stacking.ini"
  start_wayfire "$T/s28" "$T/stacking.ini" 1
  _sid=
  for _c in r:ff0000 g:00ff00 b:0000ff w:ffffff; do
    _n=${_c%%:*}
    client "st$_n" foot -c "$T/foot.ini" -o "colors.background=${_c#*:}" \
      --app-id "st-$_n" sleep 600
    eval "_p$_n=$!"
    _v=$(wait_view "v['app-id'] == 'st-$_n'" | jpy "d['id']")
    place "$_v" 200 150 400 300
    eval "_$_n=$_v"; _sid="$_sid $_v"; sleep 0.3
  done
  sleep 0.5
  _stk() {   # the views of the set with output $1 (or null), bottom first
    ipc stacking/get | jpy "' '.join(str(v) for w in d['wsets']
      if w['output'] == ($1) for v in w['views'])"
  }
  _top() { pixel 400 300; }
  _foc() { ipc window-rules/get-focused-view | jpy "d['info']['id']"; }
  _want="$_r $_g $_b $_w"
  _got=$(_stk "'HEADLESS-1'"); _px=$(_top)
  [ "$_got" = "$_want" ] && [ "$_px" = "255 255 255" ]
  check stacking-get $? "bottom to top [$_got] (want [$_want], map order),
    top pixel [$_px] (want white)"

  _f0=$(_foc)
  _rep=$(ipc stacking/set "{\"views\": [$_w, $_b, $_r, $_g]}")
  _l=$(printf '%s' "$_rep" | jpy "'%s/%s/%s' % (d.get('set'),
    d.get('layers'), d.get('skipped'))")
  _got=$(_stk "'HEADLESS-1'"); _px=$(_top); _f1=$(_foc)
  [ "$_got" = "$_w $_b $_r $_g" ] && [ "$_px" = "0 255 0" ] &&
    [ "$_l" = "4/1/[]" ] && [ "$_f1" = "$_f0" ]
  check stacking-set $? "set W B R G: read [$_got], top [$_px] (want
    green), set/layers/skipped $_l (want 4/1/[]), focus $_f0 -> $_f1"

  # Partial: G and W trade the slots they hold (bottom and top); B and R
  # stay. Then a gone id and a repeat are skipped, and a bad body coded.
  ipc stacking/set "{\"views\": [$_g, $_w]}" > /dev/null
  _got=$(_stk "'HEADLESS-1'"); _px=$(_top)
  _sk=$(ipc stacking/set "{\"views\": [999999, $_r, $_r]}" \
    | jpy "'%s/%s' % (d.get('set'), d.get('skipped'))")
  _bad=$(ipc stacking/set '{}' | jpy "d.get('code')")
  [ "$_got" = "$_g $_b $_r $_w" ] && [ "$_px" = "255 255 255" ] &&
    [ "$_sk" = "1/[999999, $_r]" ] && [ "$_bad" = bad-request ]
  check stacking-partial $? "set G W: read [$_got] (want G B R W), top
    [$_px] (want white); gone and repeat: set/skipped $_sk; {} -> $_bad"

  # Parked: B then R to set 9, which no output shows (its node is out of
  # the scene, where WSET_SORT_STACKING finds nothing). One set covers both.
  for _v in $_b $_r; do
    ipc wsets/send-view-to-wset "{\"view-id\": $_v, \"wset-index\": 9}" \
      > /dev/null
  done
  sleep 0.3
  _p0=$(_stk None)
  _rep=$(ipc stacking/set "{\"views\": [$_r, $_b, $_w, $_g]}" \
    | jpy "d.get('layers')")
  _p1=$(_stk None); _h1=$(_stk "'HEADLESS-1'"); _px=$(_top)
  [ "$_p0" = "$_b $_r" ] && [ "$_p1" = "$_r $_b" ] &&
    [ "$_h1" = "$_w $_g" ] && [ "$_rep" = 2 ] && [ "$_px" = "0 255 0" ]
  check stacking-parked $? "parked set [$_p0] (want B R) -> [$_p1] (want
    R B), shown set [$_h1] (want W G), layers $_rep (want 2), top [$_px]"

  # Events: one per set whose order changed, none for a no-op. A core raise
  # (heard at the scene root); inside the parked set, which the root never
  # hears, a set and an unmap; a move between sets (both sets, once each).
  _ev=$S/stacking-events
  ( exec python3 -I "$HERE/test/live-ipc" "$SOCK" --watch \
    stacking-changed# 0 > "$_ev" 2>&1 ) &
  _evp=$!
  _i=0
  while [ "$_i" -lt 50 ] && ! grep -q '^watching' "$_ev"; do
    _i=$((_i + 1)); sleep 0.1
  done
  _seen() { grep -c '^{' "$_ev" || :; }
  _evs() {   # the events after the first $1, one output:[views] per line
    grep '^{' "$_ev" | tail -n +$(($1 + 1)) | python3 -I -c 'import json
import sys
for line in sys.stdin:
    d = json.loads(line)
    print("%s:%s" % (d["output"], " ".join(map(str, d["views"]))))'
  }
  _step() {   # <ipc method> <json>: run it, print the events it caused
    _n0=$(_seen)
    _r=$(ipc "$1" "$2" | jpy "'' if d.get('result') == 'ok' else d")
    [ -z "$_r" ] || printf 'REFUSED %s\n' "$_r"
    sleep 0.4; _evs "$_n0"
  }
  _e1=$(_step wm-actions/bring-to-front \
    "{\"view_id\": $_w, \"state\": true}")
  _e2=$(_step stacking/set "{\"views\": [$_g, $_w]}")
  _e3=$(_step stacking/set "{\"views\": [$_b, $_r]}")
  _e4=$(_step wsets/send-view-to-wset \
    "{\"view-id\": $_w, \"wset-index\": 9}")
  _k4=$(_stk None)
  _n0=$(_seen); kill "$_pb" 2>/dev/null; sleep 0.6; _e5=$(_evs "$_n0")
  _k5=$(_stk None)
  _get=$(ipc stacking/get | jpy "'%s/%s' % ('event' in d, d.get('events'))")
  kill "$_evp" 2>/dev/null || :
  _w4=$(printf 'HEADLESS-1:%s\nNone:%s' "$_g" "$_k4")
  [ "$_e1" = "HEADLESS-1:$_g $_w" ] && [ -z "$_e2" ] &&
    [ "$_e3" = "None:$_b $_r" ] && [ "$_e4" = "$_w4" ] &&
    [ "$_e5" = "None:$_k5" ] && [ "$_k5" = "$_r $_w" ] &&
    [ "$_get" = "False/['stacking-changed#']" ]
  check stacking-event $? "raise W [$_e1] (want G W); no-op set [$_e2]
    (want none); parked set [$_e3] (want B R); W to the parked set
    [$(printf '%s' "$_e4" | tr '\n' ';')] (want G; $_k4); unmap B [$_e5]
    (want R W); get names [$_get]"
  _live_stop
}

# --- wallpaper-cache: a desk change decodes only what is new (tackup TW3) --
# _decodes / _grids: the plugin's own log lines so far, the instrument
# every check here reads (stock prints neither, so each check fails there)
_decodes() { grep -c 'workspace-wallpaper: .*: decoded' "$S/wf.log"; }
_grids() { grep 'workspace-wallpaper: .*: grid ' "$S/wf.log" \
  | grep -v ' 0x0 -> ' | sed 's/.*workspace-wallpaper: //' | sort \
  | tr '\n' ';'; }
# _ws_px <x> <y>: every output to workspace (x,y), then HEADLESS-1's centre
_ws_px() {
  for _o in $(jpy "' '.join(str(o['id']) for o in d)" < "$S/outputs.json")
  do
    ipc vswitch/set-workspace \
      "{\"x\": $1, \"y\": $2, \"output-id\": $_o}" > /dev/null 2>&1
  done
  sleep 0.6
  out_px HEADLESS-1 0.5 0.5
}
# bigpng <file> <n>: a 4000x4000 PNG that stb takes ~60ms to decode, made
# distinct per n so two are two decodes
bigpng() {
  python3 -I -c 'import struct, sys, zlib
w = h = 4000; n = int(sys.argv[2])
row = bytes((x * 7 + (x >> 3) + n) & 255 for x in range(w * 3))
raw = b"".join(b"\0" + row[y % 97:] + row[:y % 97] for y in range(h))
def chunk(k, d):
    return (struct.pack(">I", len(d)) + k + d
            + struct.pack(">I", zlib.crc32(k + d)))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n"
    + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))' "$@"
}
session_wallcache() {
  _w=$T/wallc; mkdir -p "$_w"
  ppm "$_w/r.ppm" 64 64 "255 0 0"; ppm "$_w/g.ppm" 64 64 "0 255 0"
  ppm "$_w/b.ppm" 64 64 "0 0 255"; ppm "$_w/w.ppm" 64 64 "255 255 255"
  ppm "$_w/m.ppm" 64 64 "255 0 255"
  # A: four files, every one inside the 2x2 it starts on, so growing to
  # 3x3 needs nothing new. B: m.ppm at (1,0), the rest as A.
  printf '%s\n' '0 0 r.ppm' '1 0 g.ppm' '0 1 b.ppm' '1 1 w.ppm' \
    '2 0 r.ppm' '2 1 g.ppm' '0 2 b.ppm' '1 2 w.ppm' '2 2 r.ppm' \
    > "$_w/a.map"
  sed 's/^1 0 g.ppm$/1 0 m.ppm/' "$_w/a.map" > "$_w/b.map"
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules vswitch workspace-wallpaper' \
    'xwayland = false' 'vwidth = 2' 'vheight = 2' '' \
    '[workspace-wallpaper]' "directory = $_w" "manifest = $_w/a.map" '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' '' \
    '[output:HEADLESS-2]' 'mode = 1280x720@60000' 'position = 1280,0' \
    > "$T/wallcache.ini"
  start_wayfire "$T/s16" "$T/wallcache.ini" 2
  ipc window-rules/list-outputs > "$S/outputs.json"
  sleep 0.5

  # Two outputs, one decode: the cache is shared, not per output.
  _d=$(_decodes)
  _l=$(grep -o 'decoded [0-9]* of [0-9]* images' "$S/wf.log" | tr '\n' ';')
  [ "$_d" = 1 ] && [ "$_l" = "decoded 4 of 4 images;" ]
  check wallpaper-share $? "both outputs started, decode lines [$_l]"

  # Both dimensions in one set: one regrid per output, and no decode.
  ipc wayfire/set-config-options \
    '{"core/vwidth": 3, "core/vheight": 3}' > /dev/null
  _px=$(_ws_px 2 0)
  _g=$(_grids)
  [ "$(_decodes)" = 1 ] && [ "$_px" = "255 0 0" ] &&
    [ "$_g" = "HEADLESS-1: grid 2x2 -> 3x3;HEADLESS-2: grid 2x2 -> 3x3;" ]
  check wallpaper-regrid $? "grids [$_g], decodes $(_decodes), (2,0) [$_px]"

  # Grid AND map in one set: one pass, one new file decoded, once.
  ipc wayfire/set-config-options "{\"core/vwidth\": 2, \"core/vheight\": 2,
    \"workspace-wallpaper/manifest\": \"$_w/b.map\"}" > /dev/null
  _px=$(_ws_px 1 0)
  _g=$(_grids)
  _g2="HEADLESS-1: grid 2x2 -> 3x3;HEADLESS-1: grid 3x3 -> 2x2;"
  _g2="${_g2}HEADLESS-2: grid 2x2 -> 3x3;HEADLESS-2: grid 3x3 -> 2x2;"
  _l=$(grep -o 'decoded [0-9]* of [0-9]* images' "$S/wf.log" | tr '\n' ';')
  [ "$_l" = "decoded 4 of 4 images;decoded 1 of 4 images;" ] &&
    [ "$_px" = "255 0 255" ] && [ "$_g" = "$_g2" ]
  check wallpaper-onepass $? "decodes [$_l], grids [$_g], (1,0) [$_px]"

  # A file re-cut at the same path is drawn new: the cache checks the disk.
  ppm "$_w/g.ppm" 64 64 "255 255 0"
  cp "$_w/a.map" "$_w/c.map"
  ipc wayfire/set-config-options \
    "{\"workspace-wallpaper/manifest\": \"$_w/c.map\"}" > /dev/null
  _px=$(_ws_px 1 0)
  [ "$_px" = "255 255 0" ] && [ "$(_decodes)" = 3 ]
  check wallpaper-recut $? "(1,0) after the re-cut [$_px], decodes $(_decodes)"

  # A drop is logged with its numbers. Two maps of four fresh 128x128
  # images (64 KiB each): the trim runs once both outputs have landed a
  # map, so the peak is one map, 256 KiB; after the second, p (256) and
  # the five 64x64 files (80) are idle, and the five, least recent, go.
  for _m in p q; do
    for _i in 1 2 3 4; do ppm "$_w/$_m$_i.ppm" 128 128 "$_i$_i 0 0"; done
    printf '%s\n' "0 0 ${_m}1.ppm" "1 0 ${_m}2.ppm" "0 1 ${_m}3.ppm" \
      "1 1 ${_m}4.ppm" > "$_w/$_m.map"
    ipc wayfire/set-config-options \
      "{\"workspace-wallpaper/manifest\": \"$_w/$_m.map\"}" > /dev/null
    sleep 0.5
  done
  _tl=$(grep 'workspace-wallpaper: cache dropped' "$S/wf.log" \
    | sed 's/.*: cache dropped/dropped/')
  _tn=$(printf '%s\n' "$_tl" | sed 's/.*://' | tr ' ' '\n' \
    | sed -n 's|.*/||p' | sort | tr '\n' ' ')
  [ "$(printf '%s\n' "$_tl" | grep -c .)" = 1 ] &&
    [ "${_tl%%:*}" = "dropped 80 KiB; in use 256, peak 256, idle kept 256" ] &&
    [ "$_tn" = "b.ppm g.ppm m.ppm r.ppm w.ppm " ]
  check wallpaper-trim $? "drop lines [$_tl], files [$_tn] (want one: 80
    KiB of b g m r w; in use 256, peak 256, idle kept 256)"

  # The desk keeps drawing while images decode (hwdp W5): a request sent
  # right after the set is answered long before the decode it started
  # has landed. Two 4000x4000 PNGs, ~60ms each for stb.
  bigpng "$_w/big1.png" 1; bigpng "$_w/big2.png" 2
  printf '%s\n' "0 0 $_w/big1.png" "1 0 $_w/big2.png" '0 1 b.ppm' \
    '1 1 w.ppm' > "$_w/d.map"
  _rtt=$(python3 -I "$HERE/test/live-setping" "$SOCK" \
    "{\"workspace-wallpaper/manifest\": \"$_w/d.map\"}")
  sleep 1
  _dms=$(grep -o 'decoded [0-9]* of [0-9]* images in [0-9]* ms' \
    "$S/wf.log" | tail -1 | awk '{print $(NF-1)}')
  [ -n "$_rtt" ] && [ -n "$_dms" ] && [ "$_dms" -ge 40 ] &&
    [ "$_rtt" -lt "$((_dms / 2))" ]
  check wallpaper-async $? "a request right after the set answered in \
${_rtt:-?} ms; the decode it started took ${_dms:-?} ms"
  _live_stop
}

# --- wallpaper-first-frame: a login shows the wallpaper at once (W5) ------
# Its one image is held 4s at open (test/live-slowopen.c): startup must
# WAIT for it, but only 2s (the bound), and it must land when it can.
session_wallfirst() {
  _w=$T/wallf; mkdir -p "$_w"
  python3 -I -c 'import struct, sys, zlib
w, h = 64, 64
raw = (b"\0" + b"\0\xff\0" * w) * h
def chunk(k, d):
    return (struct.pack(">I", len(d)) + k + d
            + struct.pack(">I", zlib.crc32(k + d)))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n"
    + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))' \
    "$_w/green.png"
  cc -shared -fPIC -o "$T/slowopen.so" "$HERE/test/live-slowopen.c" -ldl \
    || fail "could not build the slowopen preload"
  printf '%s\n' "0 0 $_w/green.png" > "$_w/f.map"
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules workspace-wallpaper' \
    'xwayland = false' 'vwidth = 1' 'vheight = 1' '' \
    '[workspace-wallpaper]' "manifest = $_w/f.map" '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' \
    > "$T/wallfirst.ini"
  _t0=$(date +%s%N)
  WF_ENV="LD_PRELOAD=$T/slowopen.so WFM_SLOWOPEN=$_w/green.png"
  WF_ENV="$WF_ENV WFM_SLOWOPEN_MS=4000"
  start_wayfire "$T/s17" "$T/wallfirst.ini" 1
  WF_ENV=
  _ms=$(( ($(date +%s%N) - _t0) / 1000000 ))
  _i=0; _px=
  until [ "$_px" = "0 255 0" ] || [ "$_i" -ge 30 ]; do
    _i=$((_i + 1)); sleep 0.2; _px=$(pixel 640 360)
  done
  [ "$_ms" -ge 1800 ] && [ "$_ms" -lt 3500 ] && [ "$_px" = "0 255 0" ]
  check wallpaper-first-frame $? "first IPC answer after ${_ms} ms, its
    image held 4000 ms at open (want ~2000: waited, and bounded), then
    the centre once it landed [$_px]"
  _live_stop
}

# --- wallpaper-dock: a dock round trip costs no decode ---------------------
# dragonfly's desks at 1/5: undocked 3x4 of eDP slices, docked 2x2 of
# eDP, DP-9 and DP-7 slices, in a nested wayfire (wayland backend, gles2 on
# the render node) whose outputs come and go for real (stipc). A replugged
# output gets a new name, so the map names every name the role may take.
session_walldock() {
  _rn=
  for _n in /dev/dri/renderD*; do
    [ -r "$_n" ] && [ -w "$_n" ] && { _rn=$_n; break; }
  done
  [ -n "$_rn" ] || { printf '  skip wallpaper-dock: no usable render node\n'
    return; }
  _w=$T/walld; mkdir -p "$_w"; : > "$_w/u.map"; : > "$_w/d.map"
  _i=0
  for _x in 0 1 2; do for _y in 0 1 2 3; do
    _i=$((_i + 1)); ppm "$_w/u$_i.ppm" 576 360 "$_i 0 90"
    echo "$_x $_y WL-1 $_w/u$_i.ppm" >> "$_w/u.map"
  done; done
  for _x in 0 1; do for _y in 0 1; do
    _i=$((_i + 1)); _c="$_i 9 90"
    ppm "$_w/e$_x$_y.ppm" 576 360 "$_c"; ppm "$_w/n$_x$_y.ppm" 512 288 "$_c"
    ppm "$_w/p$_x$_y.ppm" 432 768 "$_c"
    echo "$_x $_y WL-1 $_w/e$_x$_y.ppm" >> "$_w/d.map"
    for _o in 2 3 4 5 6 7; do
      _f=n; [ $((_o % 2)) = 1 ] && _f=p
      echo "$_x $_y WL-$_o $_w/$_f$_x$_y.ppm" >> "$_w/d.map"
    done
  done; done
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules' 'xwayland = false' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' > "$T/walldp.ini"
  WLR_RENDER_DRM_DEVICE=$_rn start_wayfire "$T/s27" "$T/walldp.ini" 1
  printf '%s\n' '[core]' "plugins = ipc ipc-rules stipc preserve-output \
wsync vswitch workspace-wallpaper" 'xwayland = false' 'vwidth = 3' \
    'vheight = 4' '' '[workspace-wallpaper]' "manifest = $_w/u.map" \
    > "$T/walldn.ini"
  _nsock=$S/nested.sock
  env -u DISPLAY -u WAYFIRE_SOCKET XDG_RUNTIME_DIR="$RUN" \
    WAYLAND_DISPLAY="$WLD" WLR_BACKENDS=wayland WLR_WL_OUTPUTS=1 \
    WLR_RENDERER=gles2 WLR_RENDER_DRM_DEVICE="$_rn" \
    WLR_LIBINPUT_NO_DEVICES=1 _WAYFIRE_SOCKET="$_nsock" \
    XDG_DATA_HOME="$T/data" \
    "$P/bin/wayfire" -c "$T/walldn.ini" > "$S/nested.log" 2>&1 &
  _np=$!
  _q() { timeout 5 python3 -I "$HERE/test/live-ipc" "$_nsock" "$@" \
    2>/dev/null; }
  _outs() { _q window-rules/list-outputs \
    | jpy "' '.join(sorted(o['name'] for o in d))"; }
  _lines() { grep -E 'workspace-wallpaper: .*(decoded|cache dropped)' \
    "$S/nested.log" | sed 's/.*workspace-wallpaper: //' \
    | sed 's/ in [0-9]* ms//; s/:.*dropped/: dropped/' | cut -c1-60; }
  _i=0; _o=
  until [ "$_o" = WL-1 ] || [ "$_i" -ge 50 ]; do
    _i=$((_i + 1)); sleep 0.2; _o=$(_outs || :)
  done
  _set() {   # <w> <h> <map>
    _q wayfire/set-config-options "{\"core/vwidth\": $1, \"core/vheight\":
      $2, \"workspace-wallpaper/manifest\": \"$3\"}" > /dev/null
  }
  _dock() {
    _q stipc/create_wayland_output > /dev/null; sleep 0.3
    _q stipc/create_wayland_output > /dev/null; sleep 1
    _set 2 2 "$_w/d.map"; sleep 1.5
  }
  _dock
  _d1=$(_lines | tr '\n' ';'); _n1=$(_lines | wc -l)
  _o1=$(_outs || :)
  for _o in $_o1; do
    [ "$_o" = WL-1 ] || { _q stipc/destroy_wayland_output \
      "{\"output\": \"$_o\"}" > /dev/null; sleep 0.9; }
  done
  _set 3 4 "$_w/u.map"; sleep 1.5
  _o2=$(_outs || :)
  _dock
  _o3=$(_outs || :)
  _rt=$(_lines | sed "1,${_n1}d" | tr '\n' ';')
  _ok=1
  [ "$(printf '%s' "$_d1" | grep -o 'decoded 4 of 4' | wc -l)" = 3 ] &&
    [ "$_o2" = WL-1 ] && [ "$(echo $_o3 | wc -w)" = 3 ] &&
    [ -z "$_rt" ] && _ok=0
  check wallpaper-dock "$_ok" "first dock [$_d1] (want three 4 of 4),
    outputs [$_o1] [$_o2] [$_o3]; the round trip after it [$_rt] (want
    nothing decoded, nothing dropped)"
  kill "$_np" 2>/dev/null; _bp=$WF_PID
  _live_stop
  sleep 0.5; kill -KILL "$_np" "$_bp" 2>/dev/null || :
}

# --- filters-output: a view shader outlives its output (hwdp W4) ----------
# wf_filters took its view's output once and handed its hook back to that
# output when destroyed; after an undock that output was freed. Switching a
# headless output off frees wayfire's output object (source NONE destroys
# it), so it reproduces the undock without a nested compositor.
session_filtersout() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules filters' \
    'xwayland = false' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' '' \
    '[output:HEADLESS-2]' 'mode = 1280x720@60000' 'position = 1280,0' \
    > "$T/filtersout.ini"
  start_wayfire "$T/s13" "$T/filtersout.ini" 2
  _o2=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-2'][0]" \
    < "$S/outputs.json")
  # Each client's stdin is a FIFO, and opening a FIFO to read blocks until
  # a writer opens it: the writer must open before the window can map.
  mkfifo "$S/fa.fifo" "$S/fb.fifo"
  client fa sh -c "exec '$T/inhibit' window wfm-fa < '$S/fa.fifo'"
  ACT_PIDS="$ACT_PIDS $!"
  exec 7> "$S/fa.fifo"
  client fb sh -c "exec '$T/inhibit' window wfm-fb < '$S/fb.fifo'"
  ACT_PIDS="$ACT_PIDS $!"
  exec 8> "$S/fb.fifo"
  _ids=
  for _n in fa fb; do
    _v=$(wait_view "v['app-id'] == 'wfm-$_n'" | jpy "d['id']") || _v=
    ipc window-rules/configure-view "{\"id\": ${_v:-0},
      \"output_id\": $_o2}" > /dev/null 2>&1
    _ids="$_ids $_v"
  done
  # shellcheck disable=SC2086  # two view ids
  set -- $_ids
  _va=${1:-0}; _vb=${2:-0}
  _sh() {
    ipc wf/filters/set-view-shader \
      "{\"view-id\": $1, \"shader-path\": \"$T/frame.glsl\"}" 2>&1 \
      | tr -d '\n '
  }
  _has() {
    ipc wf/filters/view-has-shader "{\"view-id\": $1}" \
      | jpy "d.get('has-shader')"
  }
  _r="set [$(_sh "$_va")$(_sh "$_vb")]"
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN wlr-randr --output HEADLESS-2 \
    --off > /dev/null 2>&1
  sleep 0.5
  _r="$_r replace [$(_sh "$_va")]"
  sleep 0.5
  _px=
  if alive; then
    _g=$(ipc window-rules/view-info "{\"id\": $_va}" | jpy "'%s %d %d' % (
      d['info']['output-name'],
      d['info']['geometry']['x'] + d['info']['geometry']['width'] // 2,
      d['info']['geometry']['y'] + d['info']['geometry']['height'] // 2)")
    # shellcheck disable=SC2086  # "<output> <x> <y>"
    set -- $_g
    _px="$1 $(at "$2" "$3")"
    ipc wf/filters/unset-view-shader "{\"view-id\": $_vb}" > /dev/null
    ipc wf/filters/unset-view-shader "{\"view-id\": $_va}" > /dev/null
    sleep 1.3
    _r="$_r gone [$(_has "$_vb") $(_has "$_va")]"
  fi
  case $_px in
    "HEADLESS-1 255 0 0"|"HEADLESS-1 0 255 0") _shown=0 ;; *) _shown=1 ;;
  esac
  if alive && [ "$_shown" = 0 ] && [ "${_r##*gone }" = "[False False]" ]
  then check filters-output 0 "$_r; drawn on [$_px]"
  else check filters-output 1 "$_r; drawn on [$_px]; $(grep -m 1 \
    -e Fatal "$S/wf.log" 2>/dev/null || echo 'no fatal line')"
  fi
  exec 7>&- 8>&-
  _live_stop
}

# --- capture-teardown: nothing of ours outlives our .so ------------------
# wayfire dlcloses each plugin right after its fini at shutdown when
# enable_so_unloading is on (tackup sets it), so data a plugin leaves on a
# view runs unmapped code when the view goes. `ipc` alone shuts down clean;
# wayfire's own ipc-rules leaks a method (tackup WM7), so it stays out.
session_capteardown() {
  printf '%s\n' '[core]' 'plugins = ipc toplevel-capture' 'xwayland = false' \
    '' '[workarounds]' 'enable_so_unloading = true' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' > "$T/capteardown.ini"
  start_wayfire "$T/s14" "$T/capteardown.ini" 1
  for _n in 1 2; do
    WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN foot -c "$T/foot.ini" \
      --app-id "wfm-td$_n" sleep 600 > /dev/null 2>&1 &
    ACT_PIDS="$ACT_PIDS $!"
  done
  sleep 1.5
  kill -TERM "$WF_PID"
  _i=0
  while kill -0 "$WF_PID" 2>/dev/null && [ "$_i" -lt 100 ]; do
    sleep 0.2; _i=$((_i + 1))
  done
  if grep -q 'Fatal error' "$S/wf.log"; then
    check capture-teardown 1 "shutdown faulted: $(grep -m 1 'Fatal' \
      "$S/wf.log")"
  elif kill -0 "$WF_PID" 2>/dev/null; then
    check capture-teardown 1 "still running 20s after SIGTERM"
  elif grep -q 'Unloading plugins' "$S/wf.log"; then
    check capture-teardown 0 "two windows mapped, unloaded, exited clean"
  else
    check capture-teardown 1 "no shutdown in the log at all"
  fi
  WF_PID=
  _live_stop
}

# --- annotate-grid: the grid changed at runtime (hwdp W1) -----------------
# annotate built one overlay per workspace at init and indexed by the live
# grid, so the first visit to a grown column aborted. Each step changes the
# grid over IPC, as apply-wayfire-runtime does, then switches to the new far
# corner, as an edge flip does.
session_annograd() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules vswitch annotate' \
    'xwayland = false' '' '[output:HEADLESS-1]' 'mode = 1280x720@60000' \
    > "$T/annograd.ini"
  start_wayfire "$T/s11" "$T/annograd.ini" 1
  if grep -q 'annotate plugin requires GLES2' "$S/wf.log"; then
    check annotate-grid 1 "annotate did not start (no GLES2), so this
    would prove nothing"; _live_stop; return
  fi
  _o=$(jpy "d[0]['id']" < "$S/outputs.json")
  _steps=
  for _g in "4 3 3 0" "2 2 1 1" "5 4 4 3" "3 3 0 0"; do
    # shellcheck disable=SC2086  # four numbers
    set -- $_g
    ipc wayfire/set-config-options \
      "{\"core/vwidth\": $1, \"core/vheight\": $2}" > /dev/null
    ipc vswitch/set-workspace \
      "{\"x\": $3, \"y\": $4, \"output-id\": $_o}" > /dev/null 2>&1
    sleep 0.5
    alive || break
    _steps="$_steps ${1}x$2@($3,$4)"
  done
  if alive && [ "$_steps" = " 4x3@(3,0) 2x2@(1,1) 5x4@(4,3) 3x3@(0,0)" ]
  then check annotate-grid 0 "grew, shrank, grew, back:$_steps"
  else check annotate-grid 1 "survived [$_steps]; $(grep -m 1 -e Assert \
    "$S/wf.log" 2>/dev/null || echo 'no assert in the log')"
  fi
  _live_stop
}

# surface-names: a label pinned on is drawn, is rebuilt for a grid set
# with both keys in one call (one deferred rebuild into one container,
# hwdp W5) and follows the workspace, and pinned off is gone. The box and
# the text are both red, so any pixel inside the label reads red.
session_names() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules vswitch surface-names' \
    'xwayland = false' 'vwidth = 2' 'vheight = 2' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' '' \
    '[surface-names]' 'background_color = \#FF0000FF' \
    'text_color = \#FF0000FF' 'position = center' \
    'HEADLESS-1_workspace_1_1 = 0 0 1 1 named' > "$T/names.ini"
  start_wayfire "$T/s18" "$T/names.ini" 1
  _o=$(jpy "d[0]['id']" < "$S/outputs.json")
  ipc surface-names/toggle '{}' > /dev/null 2>&1; sleep 0.6
  _on=$(out_px HEADLESS-1 0.5 0.5)
  _seen=
  for _g in "3 3 2 2" "2 2 1 1"; do
    # shellcheck disable=SC2086  # four numbers
    set -- $_g
    ipc wayfire/set-config-options \
      "{\"core/vwidth\": $1, \"core/vheight\": $2}" > /dev/null
    ipc vswitch/set-workspace \
      "{\"x\": $3, \"y\": $4, \"output-id\": $_o}" > /dev/null 2>&1
    sleep 0.6
    _seen="$_seen ${1}x$2@($3,$4)[$(out_px HEADLESS-1 0.5 0.5)]"
  done
  ipc surface-names/toggle '{}' > /dev/null 2>&1; sleep 1.2
  _off=$(out_px HEADLESS-1 0.5 0.5)
  _want=" 3x3@(2,2)[255 0 0] 2x2@(1,1)[255 0 0]"
  if alive && [ "$_on" = "255 0 0" ] && [ "$_seen" = "$_want" ] \
    && [ "$_off" != "255 0 0" ]
  then check names-pinned 0 "on [$_on],$_seen, off [$_off]"
  else check names-pinned 1 "on [$_on],$_seen, off [$_off]; want
    on red, red after each regrid, off not red"
  fi
  _live_stop
}

# edge-flipping's approach is the DESK's: sliding along a top edge onto
# the next panel, arriving sideways on a lower panel's top rows, or moving
# panel inside a band that lingering disarmed is no approach and must not
# flip; a flick still flips, exactly once. Production
# thresholds; HEADLESS-1 and 2 share a flush top edge, HEADLESS-3 sits 300
# lower (a jagged edge). 9x9 from the middle, so a double flip reads -2.
session_edgedesk() {
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc vswitch wsync edge-flipping' \
    'xwayland = false' 'vwidth = 9' 'vheight = 9' '' \
    '[edge-flipping]' 'edge_px = 2' 'approach_zone_px = 200' \
    'max_approach_ms = 15' 'check_interval_ms = 6' \
    'enable_pointer_flip = true' 'wrap = true' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' '' \
    '[output:HEADLESS-2]' 'mode = 1280x720@60000' 'position = 1280,0' '' \
    '[output:HEADLESS-3]' 'mode = 1280x720@60000' 'position = 2560,300' \
    > "$T/edgedesk.ini"
  start_wayfire "$T/s19" "$T/edgedesk.ini" 3
  for _o in $(jpy "' '.join(str(o['id']) for o in d)" < "$S/outputs.json")
  do
    ipc vswitch/set-workspace \
      "{\"x\": 4, \"y\": 4, \"output-id\": $_o}" > /dev/null 2>&1
  done
  _ep() { python3 -I "$HERE/test/live-edgepath" "$SOCK" "$@"; }
  _flush=$(_ep slide 1 1200 1400); _jag=$(_ep slide 301 2500 2700)
  _band=$(_ep band 150 1200 1300)
  _f1=$(_ep flick 640); _f2=$(_ep flick 1900)
  _got="flush $_flush jagged $_jag band $_band"
  _got="$_got flick-1 $_f1 flick-2 $_f2"
  [ "$_got" = "flush 0,0 jagged 0,0 band 0,0 flick-1 0,-1 flick-2 0,-1" ]
  check edge-desk $? "$_got (want 0,0 0,0 0,0 0,-1 0,-1: the slides
    flip nothing, each flick flips once); refusals: $(grep -c \
    'EDGEFLIP: refused' "$S/wf.log" || :)"
  alive || died edge-desk
  _live_stop
}

# atlas's wall keeps each workspace's aspect: a 3x4 grid on a 16:9 output
# is scaled by ONE factor and letterboxed, as expo does (it scaled the axes
# apart, so every cell came out 35% too wide). Each cell has its own
# wallpaper colour; cell (1,1)'s drawn box is measured, the side strip must
# read the backdrop, and a click at (450,632) must land on cell (0,3):
# the old, unfitted hit test read that point as (1,3).
# wall_reds <ppm> <x0> <y0> <x1> <y1>: label-red pixels in that box
wall_reds() {
  python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w = int(d[1].split()[0]); px = d[3]
x0, y0, x1, y1 = map(int, sys.argv[2:6])
n = 0
for y in range(y0, y1 + 1):
    for x in range(x0, x1 + 1):
        r, g, b = px[(y * w + x) * 3:(y * w + x) * 3 + 3]
        n += r > 120 and g < 40 and b < 40
print(n)' "$@"
}

session_atlaswall() {
  _w=$T/atlaswall; mkdir -p "$_w"; : > "$_w/map"
  for _x in 0 1 2; do for _y in 0 1 2 3; do
    ppm "$_w/c$_x$_y.ppm" 64 36 "$((40 + 60 * _x)) $((40 + 50 * _y)) 200"
    echo "$_x $_y $_w/c$_x$_y.ppm" >> "$_w/map"
  done; done
  # The labels sit mid-panel: the key cap covers a cell's top-left corner.
  _pl='ipc ipc-rules stipc vswitch workspace-wallpaper atlas surface-names'
  printf '%s\n' '[core]' "plugins = $_pl" \
    'xwayland = false' 'vwidth = 3' 'vheight = 4' '' \
    '[workspace-wallpaper]' "manifest = $_w/map" '' \
    '[surface-names]' 'background_color = \#FF0000FF' \
    'text_color = \#FF0000FF' 'show_unlabelled = false' \
    'HEADLESS-1_workspace_1_1 = 0.6 0.6 0.3 0.3 home' \
    'HEADLESS-1_workspace_5_1 = 0.6 0.6 0.3 0.3 five' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' \
    > "$T/atlaswall.ini"
  start_wayfire "$T/s20" "$T/atlaswall.ini" 1
  sleep 1
  ipc atlas/wall '{}' > /dev/null; sleep 1
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -t ppm "$S/wall.ppm"
  # The wall opens on cell (0,0) selected, so (1,1) (100,90,200) is dimmed
  # to inactive_brightness 0.7, about (70,63,140), and (0,0) (40,40,200)
  # is lit. Prints (1,1)'s size, aspect verdict and centre, then (0,0)'s
  # centre: "WxH ok cx cy hx hy".
  _box=$(python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w, h = map(int, d[1].split()); px = d[3]
def find(c, tol):
    xs, ys = [], []
    for y in range(h):
        for x in range(w):
            p = px[(y * w + x) * 3:(y * w + x) * 3 + 3]
            if all(abs(p[k] - c[k]) <= tol for k in range(3)):
                xs.append(x); ys.append(y)
    return xs, ys
xs, ys = find((70, 63, 140), 2)
hx, hy = find((40, 40, 200), 0)
if not xs or not hx:
    print("none 0 0 0 0 0 0 0 0 0 0 0 0 0"); sys.exit()
cw, ch = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
ok = abs(cw / ch - w / h) <= 0.02 * w / h
print("%dx%d %d %d %d %d %d" % (cw, ch, ok, (min(xs) + max(xs)) // 2,
      (min(ys) + max(ys)) // 2, (min(hx) + max(hx)) // 2,
      (min(hy) + max(hy)) // 2),
      min(xs), min(ys), max(xs), max(ys), min(hx), min(hy), max(hx),
      max(hy))' "$S/wall.ppm")
  set -- $_box
  _c11="${7} ${8} ${9} ${10}"; _c00="${11} ${12} ${13} ${14}"
  _side=$(pixel 50 300)
  [ "$2" = 1 ] && [ "$_side" = "25 25 25" ]
  check atlas-aspect $? "cell (1,1) drawn $1 (want 16:9 within 2%), side
    strip [$_side] (want the backdrop 25 25 25)"
  _open="$(wall_reds "$S/wall.ppm" $_c00) $(wall_reds "$S/wall.ppm" $_c11)"
  ipc stipc/move_cursor "{\"x\": $3, \"y\": $4}" > /dev/null; sleep 0.3
  _lit=$(pixel "$3" "$4"); _dim=$(pixel "$5" "$6")
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -t ppm "$S/hover.ppm"
  _hov="$(wall_reds "$S/hover.ppm" $_c00) $(wall_reds "$S/hover.ppm" $_c11)"
  python3 -I -c 'import sys
l, d = [list(map(int, a.split())) for a in sys.argv[1:3]]
sys.exit(0 if l == [100, 90, 200] and
         all(abs(a - b) <= 2 for a, b in zip(d, (28, 28, 140))) else 1)' \
    "$_lit" "$_dim"
  check atlas-hover $? "hovering cell (1,1) lit it [$_lit] (want 100 90
    200) and dimmed the start cell (0,0) [$_dim] (want 28 28 140, +-2)"
  # Red label px in cells (0,0) and (1,1): open, then hovered on (1,1).
  set -- $_open $_hov
  [ "$1" -gt 20 ] && [ "$2" = 0 ] && [ "$3" = 0 ] && [ "$4" -gt 20 ]
  check atlas-names $? "surface-names labels follow the selection: red px
    in (0,0),(1,1) at open [$_open] (want >20, 0), hovering (1,1) [$_hov]
    (want 0, >20)"
  ipc stipc/move_cursor '{"x": 450, "y": 632}' > /dev/null; sleep 0.2
  ipc stipc/feed_button '{"combo": "BTN_LEFT", "mode": "press"}' > /dev/null
  ipc stipc/feed_button '{"combo": "BTN_LEFT", "mode": "release"}' \
    > /dev/null
  sleep 0.5
  _ws=$(ipc window-rules/list-outputs \
    | jpy "'%d,%d' % (d[0]['workspace']['x'], d[0]['workspace']['y'])")
  [ "$_ws" = "0,3" ]
  check atlas-click $? "a click on cell (0,3) went to $_ws"
  alive || died atlas-aspect
  _live_stop
}

# The wall's single keys on a 3x2 grid of flat blue workspaces. Cell (i,j)
# sits at x = 1300 i s, y = 119 + 740 j s on screen, s = 1280/3880 (the
# wall's 3880x1460 letterboxed into 1280x720); a badge is a keycap in its
# top-left corner, counted by its default fill, neon green (56,255,20),
# which blue never is. Counted at FULL colour: a cap the dimming wash
# reached would not match, so this also holds "drawn above the wash".
# (an optional third number shifts the counted box right, past a cell's
# first cap to where a second one, TAB, sits)
key_badge() {
  python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w, h = map(int, d[1].split()); px = d[3]; s = 1280 / 3880
out = []
for c in sys.argv[2:]:
    i, j, dx = (list(map(int, c.split(","))) + [0])[:3]
    x0, y0 = int(1300 * i * s) + 6 + dx, int(119 + 740 * j * s) + 6
    def cap(x, y):
        r, g, b = px[(y * w + x) * 3:(y * w + x) * 3 + 3]
        return abs(r - 56) <= 8 and g >= 245 and abs(b - 20) <= 8
    out.append(str(sum(1 for y in range(y0, y0 + 50) for x in range(x0, x0 + 60)
                       if cap(x, y))))
print(" ".join(out))' "$@"
}
key_shot() {
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -t ppm "$S/$1.ppm"
}
key_down() { ipc stipc/feed_key "{\"key\": \"$1\", \"state\": true}" \
  > /dev/null; }
key_up() { ipc stipc/feed_key "{\"key\": \"$1\", \"state\": false}" \
  > /dev/null; }
# key_view_ws <app-id>: "in" if the view is on the shown workspace
key_view_ws() {
  ipc window-rules/list-views | jpy "next(('in' if 0 <= v['geometry']['x']
    < 1280 and 0 <= v['geometry']['y'] < 720 else 'out') for v in d
    if v['app-id'] == '$1')"
}
# thumb_boxes SHOT: each column-run blob of bright pixels (min > 150) in a
# grim shot as x0,y0-x1,y1:N, N of its 21x21 samples off the outputs.
thumb_boxes() {
  python3 -I -c 'import json, sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w, h = map(int, d[1].split()); px = d[3]
outs = [o["geometry"] for o in json.load(open(sys.argv[2]))]
def bright(x, y):
    return min(px[(y * w + x) * 3:(y * w + x) * 3 + 3]) > 150
cols = [[y for y in range(h) if bright(x, y)] for x in range(w)]
boxes, run = [], []
for x in range(w + 1):
    if x < w and cols[x]:
        run.append(x)
    elif run:
        ys = [y for c in run for y in cols[c]]
        boxes.append((run[0], min(ys), run[-1], max(ys))); run = []
def on(x, y):
    return any(o["x"] <= x < o["x"] + o["width"] and
               o["y"] <= y < o["y"] + o["height"] for o in outs)
for x0, y0, x1, y1 in boxes:
    off = sum(1 for a in range(21) for b in range(21)
              if not on(x0 + (x1 - x0) * a / 20, y0 + (y1 - y0) * b / 20))
    print("%d,%d-%d,%d:%d" % (x0, y0, x1, y1, off))' "$1" \
    "$S/outputs.json" | tr '\n' ' '
}

# session_atlasfit: the docked dragonfly desk at 1/5 scale (eDP-1 under
# DP-9, DP-7 portrait to the right; union 1008x843, mostly no panel), 2x2.
# The wall goes in the largest grid lying wholly on panels: the band x
# 64..1008, y 195..768 over all three allows 330.6px cells, so the grid is
# x 195.4..876.6, y 195..768, and cell (0,0) maps its desk at 0.328.
# Stock fits the grid to the union, half of it where no panel is. The ring
# (ring-fit) and the switcher (switch-fit) take theirs from the same
# covered rectangles.
session_atlasfit() {
  _w=$T/atlasfit; mkdir -p "$_w"; : > "$_w/map"
  ppm "$_w/blue.ppm" 64 36 "40 40 200"
  for _x in 0 1; do for _y in 0 1; do
    echo "$_x $_y $_w/blue.ppm" >> "$_w/map"
  done; done
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc vswitch workspace-wallpaper atlas' \
    'xwayland = false' 'vwidth = 2' 'vheight = 2' '' \
    '[workspace-wallpaper]' "manifest = $_w/map" '' \
    '[atlas]' 'anim_duration = 100' 'gap_size = 20' '' \
    '[output:HEADLESS-1]' 'mode = 576x360@60000' 'position = 0,483' '' \
    '[output:HEADLESS-2]' 'mode = 432x768@60000' 'position = 576,0' '' \
    '[output:HEADLESS-3]' 'mode = 512x288@60000' 'position = 64,195' \
    > "$T/atlasfit.ini"
  start_wayfire "$T/s25" "$T/atlasfit.ini" 3
  sleep 1
  ipc atlas/wall '{}' > /dev/null; sleep 0.6; key_shot fit
  # "name=r,g,b" at layout points (grim's shot starts at the union's 0,0):
  # letterbox on each panel (DP-9 left of the grid, DP-7 right of it, eDP-1
  # below it), then in cell (0,0): its desk's DP-7 (blue) and its desk's
  # top-left corner, where no panel is (the card).
  _px=$(python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w = int(d[1].split()[0]); px = d[3]
for name, x, y in (("dp9", 100, 300), ("dp7", 950, 700), ("edp", 300, 820),
                   ("blue", 458, 293), ("card", 205, 205)):
    i = (y * w + x) * 3
    print("%s=%d,%d,%d" % ((name,) + tuple(px[i:i + 3])))' "$S/fit.ppm" \
    | tr '\n' ' ')
  _bad=$(printf '%s\n' "$_px" | python3 -I -c 'import sys
want = {"dp9": (26, 26, 26), "dp7": (26, 26, 26), "edp": (26, 26, 26),
        "blue": (40, 40, 200), "card": (51, 51, 51)}
bad = []
for kv in sys.stdin.read().split():
    k, v = kv.split("=")
    got = tuple(int(c) for c in v.split(","))
    if any(abs(a - b) > 3 for a, b in zip(got, want[k])):
        bad.append(k)
print(" ".join(bad))')
  [ -z "$_bad" ]
  check atlas-fit $? "letterbox on all three panels, blue and card in cell
    (0,0): [$_px] wrong: [${_bad:-none}]"
  # The gap: along y=300 (DP-9) the background run between cell (0,0)'s
  # right edge (526) and (1,0)'s left (546) is gap_size SCREEN pixels.
  _run=$(python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w = int(d[1].split()[0]); px = d[3]
def bg(x):
    i = (300 * w + x) * 3
    return all(abs(c - 26) <= 3 for c in px[i:i + 3])
runs, n = [], 0
for x in range(480, 576):
    if bg(x):
        n += 1
    elif n:
        runs.append(n); n = 0
if n:
    runs.append(n)
print(" ".join(map(str, runs)) or "none")' "$S/fit.ppm")
  case $_run in
    19 | 20 | 21) check atlas-gap 0 "one $_run px gap at y=300 (want 20)" ;;
    *) check atlas-gap 1 "background runs at y=300, x 480..575: $_run
      (want one of 20)" ;;
  esac
  ring_key KEY_ESC; sleep 0.3
  # The ring on the same desk, two windows: each thumbnail's bright box
  # (lit 255 or dimmed 179, the selection frame included) must lie wholly
  # on the outputs, sampled 21x21 against list-outputs. Stock lays the grid
  # over the union and the left thumbnail runs into the void beside DP-9.
  _fitv=
  for _n in 1 2; do
    client fit$_n foot -c "$T/foot.ini" -o colors.background=ffffff \
      -T same --app-id "fit$_n" sleep 600
    _v=$(wait_view "v['app-id'] == 'fit$_n'" | jpy "d['id']")
    place "$_v" 20 20 500 300
    _fitv="$_fitv $_v"
  done
  sleep 0.3
  ipc atlas/ring '{}' > /dev/null; sleep 0.6; key_shot ring
  _thumbs=$(thumb_boxes "$S/ring.ppm")
  set -- $_thumbs
  _ok=1
  if [ "$#" = 2 ]; then
    for _t in "$@"; do
      _b=${_t%:*}; _x0=${_b%%,*}; _x1=${_b#*-}; _x1=${_x1%%,*}
      [ "${_t##*:}" = 0 ] && [ $((_x1 - _x0)) -gt 300 ] || _ok=0
    done
  else _ok=0; fi
  [ "$_ok" = 1 ]
  check ring-fit $? "thumbnail boxes x0,y0-x1,y1:samples off the outputs
    [$_thumbs] (want two, each wider than 300, 0 off)"
  # The switcher on the same desk, both windows made tall (300x700, put at
  # y -300 so their centres, the switcher's membership test, stay on
  # HEADLESS-1). The centre slot fits a window into 30% x 62% of its area,
  # the wing beside it is dimmed (179, still bright). Stock centres on the
  # union and the centre window reaches above DP-9 and left of DP-7, where
  # no panel is.
  ring_key KEY_ESC; sleep 0.3
  for _v in $_fitv; do place "$_v" 20 -300 300 700; done
  sleep 0.3
  ipc atlas/switch '{}' > /dev/null; sleep 0.6; key_shot switch
  _thumbs=$(thumb_boxes "$S/switch.ppm")
  set -- $_thumbs
  _ok=1
  if [ "$#" = 2 ]; then
    for _t in "$@"; do [ "${_t##*:}" = 0 ] || _ok=0; done
  else _ok=0; fi
  [ "$_ok" = 1 ]
  check switch-fit $? "slot boxes x0,y0-x1,y1:samples off the outputs
    [$_thumbs] (want two, 0 off)"
  _live_stop
}

session_atlaskeys() {
  _w=$T/atlaskeys; mkdir -p "$_w"; : > "$_w/map"
  ppm "$_w/blue.ppm" 64 36 "40 40 200"
  for _x in 0 1 2; do for _y in 0 1; do
    echo "$_x $_y $_w/blue.ppm" >> "$_w/map"
  done; done
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc vswitch workspace-wallpaper atlas' \
    'xwayland = false' 'vwidth = 3' 'vheight = 2' '' \
    '[workspace-wallpaper]' "manifest = $_w/map" '' \
    '[atlas]' 'anim_duration = 100' 'wall_keys_default = 1' \
    'workspace_5 = m' '' '[vswitch]' 'duration = 600' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' \
    > "$T/atlaskeys.ini"
  start_wayfire "$T/s22" "$T/atlaskeys.ini" 1
  sleep 1
  ipc atlas/wall '{}' > /dev/null; sleep 0.6; key_shot open
  # (0,0) takes the default 1, (1,1) is workspace_5 = m, (1,0) has none
  _b=$(key_badge "$S/open.ppm" 0,0 1,0 1,1)
  set -- $_b
  [ "$1" -gt 500 ] && [ "$2" = 0 ] && [ "$3" -gt 500 ]
  check atlas-key-badge $? "full-colour cap px in cells (0,0) (1,0) (1,1),
    (1,1) dimmed [$_b] (want >500, 0, >500)"
  ring_key KEY_M; sleep 0.3; _j1=$(ring_ws)
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_Z; sleep 0.3; _jz=$(ring_ws)
  ring_key KEY_1; sleep 0.3; _j2=$(ring_ws)
  [ "$_j1|$_jz|$_j2" = "1,1|1,1|0,0" ]
  check atlas-key-jump $? "M went to $_j1 (want 1,1), an unbound Z left
    $_jz (want 1,1), 1 went to $_j2 (want 0,0)"

  # Plain M leaves the focused window behind; Shift+M takes it along.
  _f=$(ring_foot carried); place "$_f" 400 300 400 300
  ipc window-rules/focus-view "{\"id\": $_f}" > /dev/null; sleep 0.3
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_M; sleep 0.3; _p="$(ring_ws) $(key_view_ws carried)"
  # Back with the wall's own key: atlas will not open while vswitch's
  # animation holds the output, and that sometimes outlasts a fixed wait.
  ipc atlas/wall '{}' > /dev/null; sleep 0.6; ring_key KEY_1; sleep 0.3
  ipc window-rules/focus-view "{\"id\": $_f}" > /dev/null; sleep 0.3
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  key_down KEY_LEFTSHIFT; ring_key KEY_M; key_up KEY_LEFTSHIFT; sleep 0.3
  _s="$(ring_ws) $(key_view_ws carried) $(focused_app)"
  [ "$_p|$_s" = "1,1 out|1,1 in carried" ]
  check atlas-key-carry $? "M: [$_p] (want 1,1 out), Shift+M: [$_s] (want
    1,1 in carried)"

  # Opened during a workspace slide (600ms here), the wall opens once it
  # lands, where stock atlas refused; asked twice mid-slide, it does not.
  _o1=$(jpy "[o['id'] for o in d if o['name'] == 'HEADLESS-1'][0]" \
    < "$S/outputs.json")
  _sw="{\"x\": 2, \"y\": 0, \"output-id\": $_o1}"
  ipc vswitch/set-workspace "$_sw" > /dev/null
  ipc atlas/wall '{}' > /dev/null; sleep 1.2
  ring_key KEY_1; sleep 0.3; _s1=$(ring_ws)
  ipc vswitch/set-workspace "$_sw" > /dev/null
  ipc atlas/wall '{}' > /dev/null; ipc atlas/wall '{}' > /dev/null
  sleep 1.2; ring_key KEY_1; sleep 0.3; _s2=$(ring_ws)
  [ "$_s1|$_s2" = "0,0|2,0" ]
  check atlas-over-slide $? "wall asked mid-slide, then 1: [$_s1] (want
    0,0, it opened), asked twice mid-slide, then 1: [$_s2] (want 2,0)"

  # Tab goes back: on (2,0), come from (0,0), the wall marks (0,0) with a
  # <Tab> cap beside its own key (none beside the current cell's), and Tab
  # flips (0,0), (2,0), (0,0).
  ipc atlas/wall '{}' > /dev/null; sleep 0.6; key_shot tab
  _tc=$(key_badge "$S/tab.ppm" 0,0,55 2,0,55)
  ring_key KEY_TAB; sleep 0.3; _t1=$(ring_ws)
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_TAB; sleep 0.3; _t1="$_t1 $(ring_ws)"
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_TAB; sleep 0.3; _t1="$_t1 $(ring_ws)"
  set -- $_tc
  [ "$1" -gt 500 ] && [ "$2" = 0 ] && [ "$_t1" = "0,0 2,0 0,0" ]
  check atlas-tab $? "<Tab> cap px beside (0,0)'s key and the current
    (2,0)'s [$_tc] (want >500, 0); Tab x3 went [$_t1] (want 0,0 2,0 0,0)"

  # Hold and release: opened with Super held, Right then letting Super go
  # commits; a tap (Super up with no move) leaves the wall open for M.
  key_down KEY_LEFTMETA; ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_RIGHT; key_up KEY_LEFTMETA; sleep 0.4; _h1=$(ring_ws)
  key_down KEY_LEFTMETA; ipc atlas/wall '{}' > /dev/null; sleep 0.6
  key_up KEY_LEFTMETA; sleep 0.3; ring_key KEY_M; sleep 0.3; _h2=$(ring_ws)
  [ "$_h1|$_h2" = "1,0|1,1" ]
  check atlas-hold $? "Super held, Right, Super up: $_h1 (want 1,0); a
    tap then M: $_h2 (want 1,1, the wall stayed open)"

  # A desk's map arrives over IPC, as tackup sends hwdp's: it replaces the
  # ini's entries whole, and the next open shows and honours it. The
  # explicit 1 outranks the defaults, so workspace 1 takes the next one, 2.
  ipc wayfire/set-config-options '{"atlas/wall_keys": {"workspace_2": "1"},
    "atlas/wall_keys_default": "1 2"}' > /dev/null
  ipc atlas/wall '{}' > /dev/null; sleep 0.6; key_shot ipc
  _bi=$(key_badge "$S/ipc.ppm" 1,0 1,1)
  ring_key KEY_1; sleep 0.3; _jx=$(ring_ws)
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_2; sleep 0.3; _jx="$_jx $(ring_ws)"
  set -- $_bi
  [ "$1" -gt 500 ] && [ "$2" = 0 ] && [ "$_jx" = "1,0 0,0" ]
  check atlas-key-ipc $? "after setting workspace_2 = 1, defaults 1 2:
    cap px (1,0) (1,1) [$_bi] (want >500, 0), 1 then 2 went to [$_jx]
    (want 1,0 0,0)"

  # The cap colour is an option: set over IPC, the next open uses it.
  ipc wayfire/set-config-options \
    '{"atlas/key_color": "1.0 0.0 1.0 1.0"}' > /dev/null
  ipc atlas/wall '{}' > /dev/null; sleep 0.6; key_shot style
  _bs=$(key_badge "$S/style.ppm" 1,0)
  _mg=$(python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w = int(d[1].split()[0]); px = d[3]; s = 1280 / 3880
x0, y0 = int(1300 * s) + 6, 119 + 6
mg = bytes((255, 0, 255))
print(sum(1 for y in range(y0, y0 + 50) for x in range(x0, x0 + 60)
          if px[(y * w + x) * 3:(y * w + x) * 3 + 3] == mg))' "$S/style.ppm")
  ring_key KEY_ESC; sleep 0.3
  [ "$_bs" = 0 ] && [ "$_mg" -gt 500 ]
  check atlas-key-style $? "key_color magenta: cell (1,0) cap has $_bs
    green px (want 0) and $_mg magenta (want >500)"
  alive || died atlas-key-style
  _live_stop
}

# A ring pick (hover, click, arrows and Enter, Escape) and ring_all's
# crossing to the pick's workspace, on two 500x400 windows laid left and
# right (their thumbnails centre on (325,360) and (955,360) at gap 20) and
# a third on workspace (1,0). Starts with beta focused so a selection
# that merely starts on the first cell cannot pass.
ring_key() {
  ipc stipc/feed_key "{\"key\": \"$1\", \"state\": true}" > /dev/null
  ipc stipc/feed_key "{\"key\": \"$1\", \"state\": false}" > /dev/null
  sleep 0.2
}
ring_click() {
  ipc stipc/move_cursor "{\"x\": $1, \"y\": $2}" > /dev/null; sleep 0.2
  ipc stipc/feed_button '{"combo": "BTN_LEFT", "mode": "press"}' > /dev/null
  ipc stipc/feed_button '{"combo": "BTN_LEFT", "mode": "release"}' \
    > /dev/null
  sleep 0.6
}
ring_ws() {
  ipc window-rules/list-outputs \
    | jpy "'%d,%d' % (d[0]['workspace']['x'], d[0]['workspace']['y'])"
}
ring_foot() {
  client "$1" foot -c "$T/foot.ini" -o colors.background=ffffff \
    -T "$1" --app-id "$1" sleep 600
  wait_view "v['app-id'] == '$1'" | jpy "d['id']"
}
session_atlasring() {
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc vswitch atlas' \
    'xwayland = false' 'vwidth = 3' 'vheight = 1' '' \
    '[atlas]' 'anim_duration = 100' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' \
    > "$T/atlasring.ini"
  start_wayfire "$T/s21" "$T/atlasring.ini" 1
  _a=$(ring_foot alpha); _b=$(ring_foot beta); _g=$(ring_foot gamma)
  place "$_a" 40 100 500 400; place "$_b" 700 100 500 400
  ipc vswitch/send-view "{\"x\": 1, \"y\": 0, \"view-id\": $_g}" > /dev/null
  ipc window-rules/focus-view "{\"id\": $_b}" > /dev/null
  ipc stipc/move_cursor '{"x": 640, "y": 710}' > /dev/null; sleep 0.5

  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  _open="$(pixel 325 360) / $(pixel 955 360)"
  ipc stipc/move_cursor '{"x": 325, "y": 360}' > /dev/null; sleep 0.3
  _hover="$(pixel 325 360) / $(pixel 955 360)"
  _title=$(WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN \
    grim -g "265,515 120x40" -t ppm - | python3 -I -c 'import sys
d = sys.stdin.buffer.read().split(b"\n", 3)[3]
px = [d[i:i + 3] for i in range(0, len(d), 3)]
print(sum(1 for p in px if max(p) < 120), sum(1 for p in px if min(p) > 230))')
  ring_click 325 360
  _f1=$(focused_app)
  [ "$_open" = "179 179 179 / 255 255 255" ] &&
    [ "$_hover" = "255 255 255 / 179 179 179" ] && [ "$_f1" = alpha ] &&
    [ "${_title% *}" -gt 100 ] && [ "${_title#* }" -gt 20 ]
  check ring-pick $? "left / right thumbnail centres open [$_open] (want
    beta's lit, alpha's dimmed), hovered left [$_hover], a click there
    focused $_f1 (want alpha), the title box under it had
    ${_title% *} dark and ${_title#* } light px (want >100, >20)"

  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  ring_key KEY_RIGHT; ring_key KEY_ESC; sleep 0.4
  _esc=$(focused_app)
  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  ring_key KEY_RIGHT; ring_key KEY_ENTER; sleep 0.4
  _ent=$(focused_app)
  [ "$_esc" = alpha ] && [ "$_ent" = beta ]
  check ring-keys $? "Right then Escape left $_esc focused (want alpha),
    Right then Enter focused $_ent (want beta)"

  ipc atlas/ring_all '{}' > /dev/null; sleep 0.5
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -t ppm "$S/all.ppm"
  _gc=$(python3 -I -c 'import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w, h = map(int, d[1].split()); px = d[3]
pts = [(x, y) for y in range(0, h, 4) for x in range(w // 2, w, 4)
       if px[(y * w + x) * 3:(y * w + x) * 3 + 3] == bytes((179,) * 3)]
print("%d %d" % (sum(p[0] for p in pts) // len(pts),
                 sum(p[1] for p in pts) // len(pts)) if pts else "")' \
    "$S/all.ppm")
  [ -n "$_gc" ] && ring_click ${_gc% *} ${_gc#* }
  _fa=$(focused_app); _wa=$(ring_ws)
  [ "$_fa" = gamma ] && [ "$_wa" = 1,0 ]
  check ring-all-pick $? "a click on gamma's thumbnail (found at
    [${_gc:-none}]) focused $_fa on workspace $_wa (want gamma, 1,0)"
  alive || died ring-all-pick
  _live_stop
}

# Tab on TWO outputs: every switch is announced once per output, and the
# second announcement of the same switch must not overwrite "last" with
# the current workspace (Tab would then do nothing on any docked desk).
session_atlastab() {
  printf '%s\n' '[core]' 'plugins = ipc ipc-rules stipc vswitch atlas' \
    'xwayland = false' 'vwidth = 3' 'vheight = 1' '' \
    '[atlas]' 'anim_duration = 100' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' '' \
    '[output:HEADLESS-2]' 'mode = 1280x720@60000' > "$T/atlastab.ini"
  start_wayfire "$T/s24" "$T/atlastab.ini" 2
  sleep 0.5
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_3; sleep 0.3; _a=$(ring_ws)
  ipc atlas/wall '{}' > /dev/null; sleep 0.6
  ring_key KEY_TAB; sleep 0.3; _b=$(ring_ws)
  [ "$_a|$_b" = "2,0|0,0" ]
  check atlas-tab-outputs $? "two outputs: 3 went to $_a (want 2,0), then
    Tab to $_b (want 0,0)"
  alive || died atlas-tab-outputs
  _live_stop
}

# Ring hints on three windows laid out as the ring's 2-column grid will
# place them: alpha top-left, delta top-right, beta bottom-left. Grid
# order (alpha delta beta) is not the order they were created in, so
# hints dealt in window order fail: a s d by default, aa as sa from the
# alphabet "a s".
# A hint's cap is the keycap's default neon green (56,255,20) at full
# colour (drawn above the wash), which neither the thumbnails nor the
# floor are. Counted in each thumbnail's top-left corner (measured: they
# start near (127,62), (755,61) and (127,412)). Prints the three counts.
hint_caps() {
  WAYLAND_DISPLAY=$WLD XDG_RUNTIME_DIR=$RUN grim -t ppm - | python3 -I -c '
import sys
d = sys.stdin.buffer.read().split(b"\n", 3)
w = int(d[1].split()[0]); px = d[3]
def cap(x, y):
    r, g, b = px[(y * w + x) * 3:(y * w + x) * 3 + 3]
    return abs(r - 56) <= 8 and g >= 245 and abs(b - 20) <= 8
print(*(sum(cap(x, y) for y in range(y0, y0 + 60) for x in range(x0, x0 + 70))
        for x0, y0 in ((127, 62), (755, 61), (127, 412))))'
}
# caps_shown <counts>: how many of the three corners hold a cap
caps_shown() {
  _n=0; for _v in "$@"; do [ "$_v" -gt 500 ] && _n=$((_n + 1)); done
  echo "$_n"
}
session_atlashints() {
  printf '%s\n' '[core]' \
    'plugins = ipc ipc-rules stipc vswitch atlas directional-focus' \
    'xwayland = false' 'vwidth = 3' 'vheight = 1' '' \
    '[atlas]' 'anim_duration = 100' '' \
    '[directional-focus]' 'focus_right = <super> KEY_RIGHT' '' \
    '[output:HEADLESS-1]' 'mode = 1280x720@60000' 'position = 0,0' \
    > "$T/atlashints.ini"
  start_wayfire "$T/s23" "$T/atlashints.ini" 1
  _a=$(ring_foot alpha); _b=$(ring_foot beta); _d=$(ring_foot delta)
  place "$_a" 40 40 400 250; place "$_d" 800 40 400 250
  place "$_b" 40 420 400 250
  ipc window-rules/focus-view "{\"id\": $_a}" > /dev/null
  ipc stipc/move_cursor '{"x": 1270, "y": 710}' > /dev/null; sleep 0.5

  ipc atlas/ring '{}' > /dev/null; sleep 0.5; _on=$(hint_caps)
  ring_key KEY_ESC; sleep 0.4
  ipc wayfire/set-config-options '{"atlas/ring_hints": ""}' > /dev/null
  ipc atlas/ring '{}' > /dev/null; sleep 0.5; _off=$(hint_caps)
  ring_key KEY_ESC; sleep 0.4
  [ "$(caps_shown $_on)|$(caps_shown $_off)" = "3|0" ]
  check ring-hint-caps $? "cap px per corner with hints [$_on] (want all
    >500), with ring_hints empty [$_off] (want none)"

  ipc wayfire/set-config-options \
    '{"atlas/ring_hints": "a s d f g h j k l"}' > /dev/null
  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  ring_key KEY_D; sleep 0.4; _p1=$(focused_app)
  [ "$_p1" = beta ]
  check ring-hint-pick $? "D focused $_p1 (want beta, the third in grid
    order)"

  # Two keys each: S narrows to sa (one cap left, nothing picked yet), A
  # picks beta. A key that continues nothing starts over: S Z A S is as,
  # delta, and S S A is sa, beta (the second S begins a hint of its own).
  ipc wayfire/set-config-options '{"atlas/ring_hints": "a s"}' > /dev/null
  ipc window-rules/focus-view "{\"id\": $_a}" > /dev/null; sleep 0.3
  ipc atlas/ring '{}' > /dev/null; sleep 0.5; _c3=$(hint_caps)
  ring_key KEY_S; _c1=$(hint_caps); _mid=$(focused_app)
  ring_key KEY_A; sleep 0.4; _p2=$(focused_app)
  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  ring_key KEY_S; ring_key KEY_Z; ring_key KEY_A; ring_key KEY_S
  sleep 0.4; _p3=$(focused_app)
  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  ring_key KEY_S; ring_key KEY_S; ring_key KEY_A; sleep 0.4
  _p4=$(focused_app)
  [ "$(caps_shown $_c3)|$(caps_shown $_c1)" = "3|1" ] &&
    [ "$_mid|$_p2|$_p3|$_p4" = "alpha|beta|delta|beta" ]
  check ring-hint-two $? "caps [$_c3] then after S [$_c1] (want one left),
    focus after S [$_mid] (want alpha, not yet picked), after A [$_p2]
    (want beta), S Z A S [$_p3] (want delta), S S A [$_p4] (want beta)"

  # A binding on the same keys stands aside while the ring is open: with
  # directional-focus on Super+Right, Super+Right then Escape leaves focus
  # on alpha (it used to move real focus to delta under the ring).
  ipc window-rules/focus-view "{\"id\": $_a}" > /dev/null; sleep 0.3
  ipc atlas/ring '{}' > /dev/null; sleep 0.5
  key_down KEY_LEFTMETA; ring_key KEY_RIGHT; key_up KEY_LEFTMETA
  ring_key KEY_ESC; sleep 0.4; _k1=$(focused_app)
  [ "$_k1" = alpha ]
  check ring-keeps-keys $? "Super+Right then Escape in the ring left
    $_k1 focused (want alpha)"

  # Hold and release in the ring: Super held, Right, Super up picks the
  # thumbnail right of alpha's, delta's.
  ipc window-rules/focus-view "{\"id\": $_a}" > /dev/null; sleep 0.3
  key_down KEY_LEFTMETA; ipc atlas/ring '{}' > /dev/null; sleep 0.5
  ring_key KEY_RIGHT; key_up KEY_LEFTMETA; sleep 0.4; _r1=$(focused_app)
  [ "$_r1" = delta ]
  check ring-hold $? "Super held, Right, Super up focused $_r1 (want
    delta)"
  alive || died ring-hint-two
  _live_stop
}

write_fixtures
session_scale
session_main
session_hug
session_pointer
session_gpu
session_warp
session_backoff
session_unplug
session_ipcname
session_stale
session_idleaudit
session_awake
session_annograd
session_wallslice
session_wallcache
session_wallfirst
session_walldock
session_stacking
session_filtersout
session_capteardown
session_names
session_edgedesk
session_atlaswall
session_atlasring
session_atlaskeys
session_atlasfit
session_atlastab
session_atlashints
[ "$FAILS" = 0 ] || fail "$FAILS live check(s) failed against $P"
pass "$CHECKS checks against $P"
