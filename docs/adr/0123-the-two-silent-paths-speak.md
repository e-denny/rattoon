# D123 — The two silent paths speak

**Date:** 2026-11-30
**Status:** measured gap, closed: `/tmp/console17.log` lost 1982 frames and said why for
none of them.
**Slice:** the run that followed D122

D122 added a repair and a loss line, and the very next run produced neither: 1982 lost frames,
`flips=3`, and a log of nothing but the card's per-commit refusals.  Two decisions were being
made in silence:

1. `vt-output-present` answers `:lost` for a screen taken away (EACCES) **or for a commit that
   was accepted and never retired** (`:await-flip`, D86's stall) -- and logged nothing for
   either.  A run where every frame is lost looked exactly like a run where every frame is
   fine, except for one number in the statistics line.
2. `vt-recover-screen` decided not to repair -- no plane, screen not ours, `:await-flip`, or
   the three-attempt limit -- and said nothing about the decision.

Both now say why, once per run: `vt: the screen refused a frame: <the card's words>` from the
present, and `vt: a flip was refused (...); no modeset: <the reason>` from the repair that was
not attempted.  The repair itself logs *before* it modesets, so a repair that hangs or is cut
short still leaves its line.

**Measured (in-process, no card):** the logging is asserted by the existing recovery tests; the
probe that drives the real presenter path shows the lines in order:

    vt: a flip was refused (QUEUE-PAGE-FLIP ... Invalid argument (errno 22)); repairing
    the screen with a modeset
    vt: a modeset put our buffer back -- the flip before it was refused (NIL)

**The lesson.**  A refusal and a fallback are both decisions, and this session has now learned
that three times over (D113, D116, D123): the branch that says nothing is the branch that costs
a hardware run to find.
