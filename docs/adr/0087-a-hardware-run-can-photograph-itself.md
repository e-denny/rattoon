# D87 — A hardware run can photograph itself

**Date:** 2026-11-29
**Status:** accepted; four tests, suite **557 tests, 0 failed**.
**Slice:** the diagnostic a VT has never had

A VT session has no X, no other compositor and nothing to take a screenshot with, so
"what is actually on the glass" could only ever be *described* to a person, never
measured. Two reports in one day needed it: the shape of a client's window, and whether
a frozen screen was our last frame or the console's. `TINYWL_SCREENSHOT=<path>` asks the
session to write one PNG at frame `TINYWL_SCREENSHOT_FRAME` (sixty by default, a second
at 60 Hz), from the same target the CRTC is scanning -- so the picture is the frame, not
a re-render of it.

The first thing it caught was itself. `target-octets-copy` returned `stride x height`
bytes, padding included, and the PNG writer read them as packed rows: a target with a
padded pitch came out **sheared four pixels a row** for the sixteen bytes the fake card
adds. Nothing on this machine pads at 3840x2160 (`pitch 15360`, measured; also 4096 at
1024x768), which is precisely why a diagnostic that only works on packed memory is worth
a test. The rows are now copied one at a time through the stride, and the copy is
`width * 4 * height` bytes -- what a PNG encoder and a pixel comparison both expect.

What that settled: with the copy fixed, the VT render path driven against a fake card
with a real `weston-simple-shm` client draws a **256x256 window at ratio 1.00**, and the
same client headless draws 256x256. So the reported 2:1 window is not in the scene's
geometry or in the renderer, and the next question -- what the card's own memory holds
when the window looks wrong -- is one the compositor can now answer about itself.
