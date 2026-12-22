# D135 — A menu is the reason direct scanout lets go, and the client that says so

**Date:** 2026-12-02
**Status:** changed and tested: **634 tests, 0 failed** (one new); `render-dmabuf-gate`
**43 checks, 0 failed** (seven new: clause 29's eighth case); `drm-modeset` 150 tests;
`tinywl-parity`, `popup-gate` (31), `drm-gate` (55), `input-gate` (34, one skip),
`xkb-gate` (90), `check-loads` and purity clean; `make check` passed every target up to
`drm-modeset`, which answers 77 in this image because there is no vkms (pre-existing).
**Measured on card1**, twice: phase 5's sentence is fully walked -- every frame the compositor
decided before the menu mapped went to the plane (358-360 of them), **none after it**, and
every frame after the menu closed went back to it (359-360), with no lost frame anywhere and
`cursor=plane` on all 1082 lines (the card runs below).
**Slice:** phase 5's last unmeasured sentence -- "direct scanout engages for a fullscreen
1080p client **and disengages on popup**"

D126 measured the engaging half on card1 (891 of 893 frames), and D134 re-measured it at
version 5 (1460 of 1464).  The second half was never measured, and it was not a missing
run: it was a missing client.  `weston-simple-vulkan -f -o` is a fullscreen dma-buf toplevel
with no menu of any kind, and `tests/c-client/wayland-popup-client.c` is a shared-memory
window with no dma-buf parent, so nothing here could be both things at once -- and a popup
over a *composited* window is not the question.  The question is what the compositor does
to a screen that is showing a client's memory when a second node appears on top of it.

**The mechanism was already there, and this slice proves it rather than adding it.**
`vt-direct-scanout-decision` refuses when the scene has anything but one client buffer, in
the `:items` clause; `vt-output-present-frame` gives the client's framebuffer back (retired
until the next flip, D125), drops the import, and calls `forget-vt-screen-contents` so that
the compositor's own buffers are no longer believed to describe the screen (D84's rule,
applied to a transition instead of a lost frame).  Nothing in the code changed to make a
popup disengage, and that is worth saying plainly: the slice's work is the instrument, and
the instrument found nothing wrong.

**The client is a fixture, and it is on a timer.**  In a real desktop a menu opens because a
person clicked.  The run that measures this one happens on a VT, where nobody can inject a
click, so `tests/c-client/wayland-dmabuf-popup-client.c` drives itself: fullscreen dma-buf
window for `--hold` seconds, an `xdg_popup` anchored inside its window for `--popup-hold`,
the popup destroyed, the window alone for `--hold`, exit 0 -- and one line per phase with a
timestamp, so the run's log says *when* `direct=` changed.  It is a C fixture linking
libwayland and libdrm like the others here (D1 applies to what we ship, not to the peer),
it binds `zwp_linux_dmabuf_v1` at **3** so it needs no feedback parser (D134's v5 path is
`weston-simple-dmabuf-feedback`'s job), and it redraws every frame because a client that
stops drawing is a client whose frames the compositor may rightly stop drawing -- and then
there would be no `direct=` lines to read.

**The buffer is the mode's size, not the layout's.**  A fullscreen configure is in layout
pixels (D115); a `wl_output.scale` says how many device pixels each of them is; so the
window's buffer is `configure × scale` with `buffer_scale` set to the scale.  On this
machine that is a 3840x2160 framebuffer at scale 2, which is the size of the CRTC's source
rectangle -- and it has to be, because a flip changes the plane's `FB_ID` and nothing else
(D97's presenter), so a buffer that is not the mode's size is a *scaling* request nothing
asks for.  The fixture says all of it out loud (`buffer 3840x2160, stride …, XR24 modifier
#x0, buffer_scale 2`) because a direct-scanout run that does not name the memory it handed
over is a run whose numbers cannot be checked against a photo.  That is also the one
property of this fixture that is not yet measured on a card: D134's Vulkan run engaged at
the same 3840x2160, and this client is built to reproduce exactly that framebuffer.

**The automated case counts the menu's pixels, then their absence.**  Clause 29's eighth
case runs the fixture against a headless GL session at 200x150 and asks the scene, not the
card: the window's buffer is a `DMABUF-BUFFER`, a menu maps over it, and the frame taken
then has **9,600 magenta pixels** (the popup, slid back inside the output by the
positioner's own rules) over **20,400 blue pixels** of the window -- the window is under
the menu, not replaced by it.  After the popup is destroyed the same capture has **zero
magenta** and the window in its third-phase colour (**29,271 red pixels**).  A headless
session has no plane, so no frame there is direct and no `direct=` transition can be
measured in it; what it proves is the client (both roles held at once, both pictures live,
the dismissal real) and the compositor's popup path end to end.

**The unit test pins the transition against a recording card.**  `cf.render.pixman` cannot
composite a client's dma-buf -- that is D72's rule, and why such a session never advertises
the global -- so the test drives the two calls `cf:render-frame` makes around the draw: the
preparer (which records the frame number against the buffer it will flip) and
`vt-output-present-frame`.  It asks, in order: one fullscreen opaque dma-buf window is
direct; a second direct frame keeps its history; a menu makes the decision answer `:items`
with `2 things are drawn`; the next present composites, names `:items` once as a kind,
clears `vt-output-direct-buffer` and `vt-output-direct-framebuffer`, tells the card to
release the framebuffer **and** the import, and empties both of the output's buffer tables
(the frame numbers and the damage debts) -- the "forget what the screen held" claim, which
is what makes the first composited frame after the menu paint whole; and when the menu is
gone the same buffer is imported a **second** time, because the plane had let the first
import go rather than merely stopped showing it (D125's reason for retiring the framebuffer
is that the flip that replaces it is the first moment releasing it is safe).

**The run.**  `scripts/dmabuf-popup-run.sh` builds the fixture, takes the screen with
`tinywl --drm --gl --scale 2`, starts the client on the session's socket once the screen is
programmed, writes everything to one interleaved log (`TINYWL_FRAME_LOG=1`, so frame lines
land between the compositor's own), gives the screen back, and then reads that log: the
renderer and the dmabuf version from the startup line, the buffer the client handed over,
and `direct=t` counts per phase with the refusal lines around them (`(empty)` for the
screen before the client, `(items)` for the menu, which is also where the popup phase
starts: a frame already in flight cannot be taken back).  It
exits non-zero if any of those is missing, and `--analyse <log>` re-reads a log without
taking the screen -- which is how the analysis was tested here, on a synthetic log with the
numbers D134's run produced.  `--control` runs the same client with no menu, so "the plane
never engaged" and "the plane did not let go" cannot be confused for each other; that
distinction is the whole reason the fixture has phases rather than one screenshot.

**The card run: the plane let go and took the screen back.**  `scripts/dmabuf-popup-run.sh`
from a text console, `--hold 6`, 3840x2160 at scale 2, twice
(`/tmp/cl-wayland-popup-run.19EpnR/` and `/tmp/cl-wayland-popup-run.b1xGXR/`):

    drawing with gles2; zwp_linux_dmabuf_v1 at version 5
    HDMI-A-1 is on again at 3840x2160 (1920x1080 layout, scale 2)
    both runs: 1082 frames, 719 direct=t, flip=lost 0, cursor=plane everywhere, ~60 fps

    run 2   f=3..360  direct   (358 frames)
            f=361     direct   but already in flight when the menu mapped
            f=362     the menu is in the scene: `(items)`, composited from here
            f=362..721         composited (360 frames)
            f=722     direct again, the same buffer back on the plane
            f=722..1081        direct (360 frames), then the teardown frame
    run 1   the same frames; the one in-flight frame fell on the other side of the
            client's phase line, which is why its summary read 360 / 0 / 359

The disengagement is one frame, and it says everything the unit test claims:

    f=362 front=->0 dmg=full chg=full cli=1280,720,240,160 req=empty draw=3.8ms cursor=plane
    f=363 front=0->1 dmg=full chg=0,0,3840,2160 cli=0,0,3840,2160 req=full px=full
    f=722 front=1->  dmg=full chg=full req=1540,720,372,364 direct=t draw=0.0ms cursor=plane

`cli=1280,720,240,160` is the menu: the positioner anchored it at (640,360) in layout pixels,
which is (1280,720) 240x160 on a scale-2 screen.  `dmg=full` on that frame is D84's rule doing
its job -- the compositor's own buffers were not a description of the screen any more, so the
first composited frame painted whole -- and `draw=3.8ms` is the 4K window composited once after
358 frames of `draw=0.0ms`.  Frame 722 is the plane taking the same buffer back: `front=` goes
to NIL (a direct frame is not one of our buffers, D98), the frame is full, and there is no lost
frame this time -- D134's two ENOSPC refusals at the first engage did not recur.  Every line
carries `cursor=plane` and `ud=n/n`, so no flip was refused and none was lost: 1082 frames,
1082 completions.  The only composited frames in the run are the two startup ones, the menu's
360, and the teardown after the client exited -- and the log names all three situations,
because `(empty)` and `(items)` are now different kinds.

**The run found three defects, all in the instrument.**  First, the script opened one log with
`>` for the compositor and `>>` for the client: two file offsets in one file, so the
compositor's next line was written *over* the client's, and every `dmabuf-popup:` phase line
was silently clobbered -- `client.log` came out empty.  The frames survived (they are the
compositor's own stream), which is how the run could still be read at all; the script now
creates the log once and appends from both writers, and the analysis refuses a log without the
fixture's own phase lines.  Second, the compositor never said *why* the plane was refused at
the transition: the startup frame (an empty screen) had already been refused as `:items` with
`0 things are drawn`, and a reason is reported once per *kind*, so the menu's `2 things are
drawn` was not news.  That is the same classification mistake D134 fixed for ENOSPC, one place
over: an empty scene is not a count.  The decision now answers **`:empty`** with
`nothing is drawn: there is no client window to scan`, so a run's first refusal names the
empty screen and the menu's `:items` is the second line; the unit test asserts exactly that
pair of lines.  Third, and this one only the second run could show: the analysis attributed
frames to phases by the *client's* phase line, and a frame the compositor had already prepared
before the menu mapped then looked like a direct frame in the popup phase (run 2 reported
`1 direct frame(s)` and the script failed).  It is not: the plane cannot take the menu off a
frame it is already presenting, and the compositor says exactly when it let go -- the `(items)`
line -- so the popup phase is now counted from that line, the frames in between are reported
as in flight, and more than two of them would be a compositor that cannot see a menu.  Run 2's
analysis is green on all thirteen checks; run 1's log predates the `:empty` fix and is kept as
the record of what it looked like.

**The lesson.**  A gate sentence with two halves needs two instruments, and the missing one
here was a *peer*, not a code path: the compositor had been refusing multi-item scenes since
D97, and no client in the repository could put a menu over a directly scanned buffer, so the
half that "did not work" was the half nobody had asked.  The second lesson is the shape of
the instrument: a measurement that has to happen on a VT cannot depend on input, so the
fixture is scripted, prints its phases with timestamps, and hands over a buffer whose size
and layout it states -- because the compositor's `direct=` is one number and the run has to
be able to say what memory that number is about.
