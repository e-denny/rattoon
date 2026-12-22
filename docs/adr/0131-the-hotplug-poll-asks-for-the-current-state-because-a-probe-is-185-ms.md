# D131 — The hotplug poll asks for the current state, because a probe is 185 ms

**Date:** 2026-11-30
**Status:** changed and tested: **615 tests, 0 failed**; `tinywl-parity` passes; `drm-gate` 55
checks; `check-loads` and purity clean; **measured on card1** (`/tmp/cursor-scale2h.log`):
`hotmax=183.1ms` is only the startup re-program -- a first inventory that probes by design
-- and never grows again, so the once-a-second 185 ms hitch is gone.
**Slice:** the loop's latency, measured after D128-D130 by the instruments those decisions
added

The sixth walk (`--gl`, `/tmp/cursor-scale2f.log`) split the cycle with the three maxima
D130's instrument added, and named the stall in one line:

    cyclemax=198.6ms seatmax=0.1ms hotmax=184.9ms dispmax=13.6ms

**`hotmax` is the cable poll**, and 185 ms is not a poll: it is a monitor.  `drm-hotplug-key`
built its key from `drm-inventory`, which reads each connector with `drmModeGetConnector` --
and that call makes the kernel **re-read the monitor's EDID over I2C**.  Once a second,
inside the loop every frame is drawn in, that is a fifth of a second that the compositor is
not listening to its input device: libinput's complaints during a drag, and the "jagged"
feel that survived three slices about the pointer and the configure.

**What changed.**  `read-connector` takes `:probe`, `read-inventory` and `DRM-INVENTORY` pass
it down, and the poll passes NIL, which selects `drmModeGetConnectorCurrent` -- the same
question answered from the state the kernel already has.  Programming a screen still probes
(the default is `T`), because there the monitor's modes are what is being asked for, and a
probe is what makes a monitor on a different cable arrive with its own modes (D62).

The key is unchanged in meaning: the kernel probes at hotplug and at open, so a cable that
moved is still a different key, and a different monitor on the same cable is still a
different key.  What the poll no longer does is make the hardware do work to answer a
question about something that has not changed.

**What the same line says about the others.**  `seatmax=0.1ms` -- libseat's dispatch is not
a cost.  `dispmax=63.8ms` (it grows over the run, D128's frame work included) is the display
cycle's worst case: with `--gl` a frame's draw is microseconds, so that is a *first* thing --
most likely the first texture upload of a new 29 MB client buffer, or the page faults of a
freshly mapped pool, both of which happen once per new size and neither of which the
compositor can avoid while a client changes size.  `cursorwait=1.5ms` is the number D129
could not produce: the legacy cursor pair really is asynchronous on this card (the atomic
fallback would have been ~30 ms), and `cursorplane=` climbs with the frames as it should.

**What this does not do.**  It does not stop a client from making the compositor fault in a
new 4K pool per resize step (the `dispmax` above), and it does not make pixman composite a
7.3M-pixel window in less than 9.5 ms -- `--gl` is the answer to that, which is why the
sixth walk used it.  It also does not replace polling with the kernel's hotplug event,
which needs udev or a DRM-event read the projector has not wired up (D62's choice stands).

**The lesson.**  A poll that costs the *device* work is not a poll, it is an action with a
side effect on the loop.  The number that found it was added one decision earlier for a
different question (`hotmax` was there to rule the cable poll *out*), which is the argument
for splitting a total into parts before the part is suspected: 185 ms of 198 ms is the whole
answer, and none of the three slices before this could have seen it.
