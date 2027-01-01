# D349 — Mask floating-point exceptions around Pango and pre-initialise fontconfig

**Date:** 2027-01-01
**Status:** accepted; fixes the SIGFPE crash when launching a client (kitty) whose
title makes rattoon shape text with Pango.
**Slice:** `cl-compositor-framework/src/text.lisp`, `docs/testing.md`,
`docs/framework.md`.

**Context.** Launching kitty on a VT session crashed rattoon with:

```
CORRUPTION WARNING in SBCL pid ... "[pango] fontcon":
Received signal 8 @ ... in non-lisp tid ..., resignaling to a lisp thread.
```

The non-Lisp `[pango] fontconfig` thread (Pango >= 1.52 spawns it unconditionally)
crashed inside `libfontconfig`'s `FcFontSetMatch` on a `cvtsd2ss` converting
fontconfig's `1e99` sentinel double to a float.  GDB showed the thread's MXCSR was
`0x1928`, inherited from SBCL's main thread (`0x1920`), with invalid/overflow
exceptions unmasked; the same conversion under a normal C process (MXCSR
`0x1f80`, all exceptions masked) yields infinity without a signal.  The same crash
made `wayland.test.text` exit 136 at `pango-draws-a-fractional-scale-at-its-own-resolution`,
and also reproduced at `HEAD` before D348.  Independently, Pango >= 1.52's
fontconfig thread runs `FcInit()` on its own, which can race the first
fontconfig call on the main thread.

**Decision.**

1. `cf.text:available-p` loads `libfontconfig` first and calls `FcInit()` once,
   single-threaded, before loading Pango/pangocairo.  Pango's background
   `FcInit()` then finds fontconfig already initialised instead of parsing the
   configuration concurrently.
2. `cf.text` gains `with-masked-fp-exceptions`, built on libm's
   `feholdexcept`/`feupdateenv` over a 64-byte opaque `fenv_t` buffer.
   `call-with-layout` runs inside it, so the Pango/fontconfig thread Pango spawns
   inherits an MXCSR with every floating-point exception masked; the caller's
   original environment (including SBCL's) is restored on unwind.
3. The Pango path remains optional and unchanged in shape: `*pango-enabled*` NIL,
   missing libraries and unshapeable fonts still fall back to the 5x7 bitmap font.
   No C shim or build change is required (libm is already loaded by the runtime).

**Consequences.** Text shaped through Pango no longer aborts the process when
Pango's fontconfig thread converts its sentinel doubles; SBCL's own Lisp
floating-point semantics are untouched outside the wrapped Pango call.  The extra
two fenv calls per layout are negligible next to shaping and layout creation, and
layouts are cached.  `wayland.test.text` runs green again, so the full suite is
unblocked.  The fix is in `cl-compositor-framework` because it owns the only
Pango entry point in the tree.

**Evidence.** `./scripts/run-tests.sh wayland.test.text`: **2 suites, 31 tests,
0 failed, 0 skipped** (the previously crashing `wayland.test.text` suite is 18
tests).  Full suite: **62 suites, 1950 tests, 0 failed, 0 skipped — PASSED**.
