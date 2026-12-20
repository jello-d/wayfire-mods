# wayfire-xdg-activation-ipc.patch

Adds `xdg-activation/activate-view` to Wayfire's `xdg-activation` plugin
(needs `wayfire-xdg-activation-sandbox.patch`, whose rule it reuses): an
IPC client activates a window with an xdg-activation token it holds,
for a broker that cannot present the token on the window's own
connection (severance raising a window inside its enclave on a tray
click).

## The method

    xdg-activation/activate-view {"id": <view id>, "token": "<token>"}

Success is `{"result": "ok"}`: the window is activated exactly as the
protocol would (`focus_request`, so its workspace is brought on screen)
and the token is CONSUMED. A failure leaves the token alive and answers
`{"error": "<text>", "code": "<code>"}`, the code stable:

| code          | when                                                  |
|---------------|-------------------------------------------------------|
| `bad-request` | `id` is not a view id, or `token` is not a string     |
| `bad-token`   | not live in wlroots (unknown, expired, or used),      |
|               | refused at creation (no seat or serial), or not the   |
|               | latest when `only_last_request` is set                |
| `no-view`     | no mapped toplevel has that id                        |
| `denied`      | the sandbox rule refuses it (see the sandbox patch)   |

Expiry is wlroots' own: its timer destroys a token after
`xdg-activation/timeout`, so an expired token is simply not found.

Like the protocol path, it does not care WHICH client presents the token:
wlroots ties a token to its creating client and seat serial only at
creation, and its activate request looks the token up by string alone.

A build without this patch answers `{"error": "No such method found!"}`
(wayfire's reply for any unregistered method), which carries no `code`. Every refusal of this method carries
one, a malformed request included, so a caller can tell the two apart.

## Verified

`test/live.t` (`activation-ipc`) mints real tokens and gets every row
above, plus the workspace switch and the replay refusal. The installed
build without the patch fails it, and so does each plant: no consume,
consume on a failed call, no sandbox rule, focus without the switch;
and the first draft, which left a malformed request uncoded.
