# D262 — Xwayland: on-demand supervision of `xwayland-satellite`

**Context.**  The next Phase 7 item was Xwayland: supervise `xwayland-satellite`, start it on
demand with `-listenfd`, give children `DISPLAY`, and restart it after a crash (D12).  The
stack had `xdg-shell` and `wp_viewporter`, but advertised `xdg_wm_base` at version 1, while
`xwayland-satellite` 0.8.3 refuses to bind anything below version 2.  Stable xdg-shell
version 2 adds only the `tiled_left/right/top/bottom` state values -- no requests or events --
so offering it costs the state machine nothing.  There was also no owner for the X11 listening
sockets, display lock, satellite process or `DISPLAY` propagation.

**The decision.**
1. **Advertise `xdg_wm_base` at version 2.**  The framework's headless global moves from 1 to
   2 (the server still implements the v1 requests and ignores the newer ones).  This is the
   minimum the satellite binds; the protocol layer's refusal of unknown versions stays the
   same.
2. **Rattoon owns the X11 display and its sockets.**  A new `rattoon/src/xwayland.lisp`
   claims a display number starting at 0 by creating `/tmp/.X<n>-lock` with `O_CREAT|O_EXCL`
   and this process's pid (new `wayland.ffi:create-exclusive-file`), treats a lock whose pid
   is not in `/proc` as stale, and binds both `/tmp/.X11-unix/X<n>` and its abstract-namespace
   twin (the abstract bind is a new `:abstract` mode on `wayland.ffi:listen-unix-socket`).
   Both listening descriptors are registered with the display reactor.  A
   `(set-xwayland :enabled t :command '(...))` setter stores the setting on the compositor,
   opens the display at once, and is re-exported through `rattoon.config`; the built-in default
   is off and the shipped configuration enables it when `program-found-p` finds
   `xwayland-satellite` (the user's live configuration carries the same block).  The
   `--check-config` path binds `*xwayland-defer*` so checking a file never claims a display or
   leaves a socket in `/tmp`.
3. **The satellite starts only on the first X connection.**  Until a socket becomes readable
   no child runs.  When it does, the supervisor duplicates each listening descriptor without
   close-on-exec (`wayland.ffi:dup-fd :cloexec nil`), makes the duplicate blocking, passes it
   as `-listenfd <fd>` and names it in UIOP's `:preserve-fds`; SBCL's launcher closes inherited
   descriptors that are not preserved, which the gate exposed: without `:preserve-fds` the
   satellite received descriptor numbers pointing at nothing and Xwayland never listened on
   the X11 socket.  The parent closes its duplicates after the launch.  The child runs through
   `env` with the session's environment and its output goes where the compositor's does.
4. **Crash restart with backoff.**  `supervise-xwayland` runs once per session cycle: a dead
   child is logged with its exit code and uptime, its slot is cleared, and a restart is
   scheduled after 0.5 s, doubling per consecutive quick failure up to 10 s.  A satellite that
   ran for at least 5 s resets the backoff on its next exit.  A launcher that fails before a
   child exists leaves demand alive and is retried after the same backoff.  The process
   questions are generic functions (`xwayland-process-alive-p`, `-exit-code`,
   `xwayland-terminate-process`) so tests can stand a fake in their place.
5. **`DISPLAY` reaches children and published services.**  With a supervisor active,
   `spawn-environment` appends `DISPLAY=:N` after the configured variables and the session's
   `WAYLAND_DISPLAY`/`XDG_RUNTIME_DIR`, so a configured `DISPLAY` cannot misdirect a child.
   `publish-display-name` takes an optional X display and sends `DISPLAY=:N` beside
   `WAYLAND_DISPLAY` in both the user-manager and D-Bus activation assignments; `main` passes
   the session's supervised display.  Stopping the session or disabling the setter clears the
   value, removes the reactor sources, terminates the child, closes both listening descriptors
   and deletes the socket and lock files.  A reload that omits `set-xwayland` stops an earlier
   supervisor, while a reload that keeps the same command leaves a live one untouched.

**Consequences.**  A session with the setting enabled exports an X11 display and starts
`xwayland-satellite` only when an X client connects; X11 programs launched by the session
inherit `DISPLAY`, and crash supervision restores the bridge without a manual start.  A
machine without `xwayland-satellite` stays silently off (one warning in the log) and `DISPLAY`
is not set; `--check-config` works without opening any display.  The satellite and Xwayland
stay running once started even when no X client remains -- there is no idle kill -- and the
compositor relies on the satellite version that supports `-listenfd`; X settings and a
fallback for an older satellite are not implemented.  The lock allocator scans 0..999 and
uses `/proc/<pid>` as the liveness test.  The gated path needs no GPU, master or mode set, so
it can run beside a live session on display 0.

**Evidence.**  `wayland.test.xwayland` adds 10 tests covering the config setter and its
validation, live/stale lock handling, xdg-shell version 2, config load/reload, check-config
display deferral, on-demand launch with preserved descriptors, `DISPLAY` in child and spawn
environments, backoff crash restart and stable-run reset, failed-launch retry, and session
teardown; `wayland.test.io` adds three tests for exclusive lock files, abstract sockets and
inheritable duplication, and `wayland.test.rattoon` adds one for publishing `DISPLAY`.
`scripts/xwayland-gate.sh` runs the real `xwayland-satellite` and `xprop` against a headless
rattoon session and reports `xwayland-gate: 16 checks, 0 failed`; `--check-config` accepts both
the shipped and the live user configuration without leaving an X socket.  The full suite
reports 47 suites, 1424 tests, 0 failed, 0 skipped.  `./scripts/purity-check.sh` reports
`purity: ok` and `./scripts/check-loads.sh` reports `purity: no libwayland or libwlroots in
the image`.
