# D100 — `--launch` takes the rest of the command line

**Date:** 2026-11-29
**Status:** fixed and tested: 574 tests, 0 failed.
**Slice:** the first hardware attempt at direct scanout (D98), which never got a client

The first attempt to see direct scanout on the card used the command the note recommended:

    ./scripts/tinywl.sh --drm --card /dev/dri/card1 --gl --stats 5 --launch "weston-simple-egl -f"

and nothing appeared.  The log said why in one line, which is the only reason this is a
five-minute fix rather than a mystery:

    wayland-server [info] started "weston-simple-egl -f" (pid 30799) on tinywl-1
    tinywl-launch: line 1: exec: weston-simple-egl -f: not found

`--launch` took **one word** and passed it to the launcher as a single element, and the launcher
`exec "$@"`s its list faithfully -- so the whole string went to `exec(2)` as a file name.  The
launcher was right, the parser was narrow, and the compositor was fine: `frames=1` for the whole
run because there was never a client to draw.

**The fix.** `--launch` now consumes the rest of the command line, which is what a launcher
flag means everywhere else (`exec`, `env`, `xterm -e`).  It stays a vector, not a shell string:
no quoting, no redirection, no expansion -- a client with options is a client, not a script.  The
usage line says `--launch CMD [ARG...]` and a `--launch` with nothing after it is now an error a
person can read rather than a session with no client.

**Evidence.** The parser test asserts that `--launch weston-simple-egl -f --stats 5` gives the
client `("weston-simple-egl" "-f" "--stats" "5")` -- including an argument that looks like one of
ours and must not be parsed as one -- and that a bare `--launch` signals.  574 tests, 0 failed.

**What this does not do.** It does not make the client fullscreen or direct: that is the run the
fix unblocks.  And the log from this attempt is worth keeping for one number -- with `--gl` the
compositor's RSS was **278 MB against 149 MB** without it, which is the EGL context and Mesa's
own mappings, measured before any frame was drawn.

**The lesson.** A launcher that swallows its child's diagnostics makes this failure look like a
compositor that draws nothing; the comment in `LAUNCH-CLIENT` says exactly that, and it earned
its keep here on the first run.  The other half: a flag that takes one word where every other
tool takes the rest of the line is a defect its own help text cannot describe, so `--launch CMD`
was documented as if it worked.
