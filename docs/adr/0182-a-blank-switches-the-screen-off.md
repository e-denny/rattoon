# D182 — A blank switches the screen off

**What D174 left as "black pixels".**  The idle blank was a frame with no items in it: the
output kept scanning black, which is the honest whole of a blank for a backend with no
screen.  A VT session has a screen, and a monitor that is being driven black still glows,
still burns its backlight and still keeps its scaler awake.  Turning the connector's signal
off is the difference between a blank and a dark room, and it is one property write.

**The seam is a backend hook, because the card is the backend's.**  `headless-compositor`
grew `output-power`, a function of `(compositor on-p)` exactly like the frame preparer and
presenter, and `call-output-power` answers NIL when no hook is installed: headless and
nested sessions, where the blank frame *is* the blank.  `blank-outputs` calls it after the
frame that painted the black is presented -- a connector switched off before its pixels are
on screen would leave the previous frame showing -- and `unblank-outputs` calls it before
the waking frame is requested, so the output is already on when the pixels arrive.  Neither
order is arbitrary; both are the race the other order loses.

**The VT backend writes the connector's DPMS property, and nothing else.**  `drm-connector-dpms`
reads the property's id and its name-to-value table; `dpms-enum-value` looks up `On` or
`Off` in the *driver's* table, because some drivers number `On` first and some last; and
`drm-set-connector-dpms` commits that one property.  The CRTC keeps its mode, its
framebuffer and its plane, so waking is one more commit and not a modeset -- which is what
makes DPMS different from closing the scanout, and why a VT switch, a pulled cable or a
legacy (non-atomic) CRTC simply declines: `vt-output-set-power` answers NIL and the frame
is the blank.  A refusal from the card is logged and answered with NIL, never signalled: an
idle blank must not become an error somebody has to read.

**Landed.**  `cl-compositor-framework`: `compositor-output-power`, `call-output-power`, the
two call sites in `idle.lisp`, `drm-connector-dpms`, `dpms-enum-value`,
`drm-set-connector-dpms`, `vt-output-set-power` and the `*dpms-setter*` seam, installed by
`install-vt-frame-hooks`.  Two framework tests (a blank asks for the signal off after the
frame and on before the waking one; a compositor with no hook still blanks) and five DRM/VT
tests (off and on name the connector; a legacy CRTC is not asked; a screen we do not own is
not asked; a refusal is answered; the enum is read in the driver's words).  The full suite
is **40 suites and 1177 tests**, all passing; `check-loads.sh` and `purity-check.sh` stay
green.

**What this does not do.**  No real monitor has been walked: a DPMS test takes the screen,
which needs its own approval, so the evidence is a recording card and the seam.  A blank
does not dim; there is one DPMS property write and no ladder.  Hotplug while blanked is the
VT's existing business -- the screen comes back as it did -- and a session that blanks and
then switches VT powers the connector off on the way out and on again when the blank ends,
because the hook is asked per blank rather than per switch.

**Corrected by D185.**  The mechanism above is wrong for atomic drivers: an atomic request
that names a connector's DPMS property is refused with EINVAL by the DRM core, so on real
hardware the blank was a black frame and the monitor never lost its signal.  The
CPU-side shape -- blank frame first, then the switch; switch on first, then the waking
frame -- stands.  The property is the CRTC's ACTIVE, not the connector's DPMS.
