# D185 — DPMS is the CRTC's ACTIVE property, not the connector's

**What D182 got wrong, and the card that said so.**  D182 chose "one atomic commit naming
only the connector's DPMS property", on the theory that the CRTC's mode, framebuffer and
plane would stay programmed and waking would cost one commit.  The first walk on real
hardware refused it, every time:

```
vt: the card refused an atomic commit (errno 22); it named: 138/3233857728 DPMS=3
vt: the card refused to switch the screen off: ... Invalid argument (errno 22)
```

The blank was a black frame; the monitor never lost its signal.

**Why.**  That is not a driver quirk.  The kernel refuses it by design:
`drm_atomic_uapi.c` answers `EINVAL` to an atomic request that names a connector's DPMS
property ("legacy ... can only be set via legacy uAPI"), because the property is a
compatibility shim.  The kernel's own legacy DPMS handler,
`drm_atomic_connector_commit_dpms`, implements a power request by setting the CRTC's
`ACTIVE` state; on atomic drivers that property *is* DPMS.

**The correction.**  `DRM-SET-CRTC-ACTIVE` writes `ACTIVE = 1/0` on the scanout's CRTC in
one commit, allowed to be a modeset because an active change is one, and names nothing
else.  `ACTIVE` off keeps the CRTC enabled with its mode, framebuffer and plane, which is
what the kernel promises userspace: the driver "must not release any shared resources if
active is set to false but enable still true", and "a DPMS On always succeeds".  So the
cheap wake D182 wanted is still the shape; only the property was wrong.  `DPMS`-property
helper functions are gone, and `*dpms-setter*` now takes `(device crtc-id on-p)`.

**Evidence.**  The refusal above is from card1/HDMI-A-1 (D184's VT run, phase B); the unit
tests cover the seam and the ordering, and nothing less than a card can test the commit
itself, since the recording device never reaches the ioctl.  The corrected commit was then
walked on the same screen with the same harness: `vt: the screen is off (CRTC 108 ACTIVE 0)`
at the blank -- the monitor visibly powered down -- then `vt: the screen is on (CRTC 108
ACTIVE 1)` as the lock started, and the session locked, took the keyboard, unlocked and
logged `the lock client exited (0) after unlocking`.  The order is the one D182 asked for:
signal off after the black frame, signal on before the locked frame.
