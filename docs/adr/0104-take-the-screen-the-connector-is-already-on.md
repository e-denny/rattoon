# D104 — Take the screen the connector is already on

**Date:** 2026-11-29
**Status:** changed and tested (576 tests, 0 failed); the hardware answer is the next run.
**Slice:** the atomic modeset card1 refused with EINVAL -- first candidate, and the shape of the request

D103's trail printed the request the kernel refused, and the request is complete: the connector's
`CRTC_ID`, the CRTC's `ACTIVE` and `MODE_ID`, and the primary plane's `CRTC_ID`, `FB_ID` and both
rectangles, with `SRC_W=251658240` -- exactly `3840<<16` -- and `ALLOW_MODESET` already in the
flags.  So the refusal is not a missing property, a bad rectangle or a missing flag.

**What the request did show** is *which* CRTC it named: **114**.  The console's mode was on **108**
-- `HDMI-A-1`'s encoder is bound to 108, and the inventory says so.  `DRM-SCANOUT-CRTC` had
preferred an idle CRTC on purpose, "an idle CRTC is not stolen", which is right while another
compositor owns the card and wrong the moment this one holds master: moving a connector from 108
to 114 leaves 108 active with nothing attached, and that is an inconsistent atomic state -- the
kind `drm_atomic_check_mode` refuses.  It also explains the second observation exactly: the
cable-reprobe reprogram succeeded because by then the connector and the mode were somewhere the
kernel accepted, so no modeset was *needed* and nothing had to be validated.

**What changed.** The connector's encoder names the CRTC that drives it, so that CRTC is this
screen and taking it is not theft: `DRM-CONNECTOR-CURRENT-CRTC` reads it, and
`DRM-SCANOUT-CRTC` orders the choices as explicit `CRTC-ID` > *the screen it is already on* > an
idle CRTC > the first possible one.  A connector attached to none -- a cable just plugged in --
still gets an idle CRTC and leaves the busy ones alone, which is the case the old rule was for.

**Evidence.** Two tests replace the one that asserted the old preference: a connector whose
encoder is bound to a busy CRTC now takes that CRTC (and the helper reads the same binding), and
a connector bound to nothing still prefers an idle one.  576 tests, 0 failed.

**What this does not do.** It does not prove the EINVAL is gone: it is the strongest candidate the
trail supports, not a measurement.  If the next run still refuses, the same line will name the
CRTC -- 108 if this change took effect -- and the next candidates are the `MODE_ID` blob's
contents (a mode the driver does not accept, which the legacy `SETCRTC` path never has to hand
over as a blob) and the plane's format against the mode.  The cursor plane's 1030 refusals are
very likely a consequence of the modeset never having applied, and are worth re-reading only
after this one is settled.

**The lesson.** "Do not steal a CRTC another client is using" and "program the screen this
connector is already on" are the same rule at different times, and the code had only the first.
Both were written down as deliberate; only one of them was ever measured against a card this
process held master on.
