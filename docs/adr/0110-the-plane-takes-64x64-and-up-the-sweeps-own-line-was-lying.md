# D110 — The plane takes 64x64 and up; the sweep's own line was lying

**Date:** 2026-11-29
**Status:** measured: the rule is the picture's size, with a floor of 64x64 and scaling
allowed.  The probe's bookkeeping was wrong and is fixed (580 tests, 0 failed).
**Slice:** direct scanout on the card -- the last measurement before the fix

`card1` (`/tmp/console9.log`) answered, and the first line of the answer was wrong:

    vt: cursor whole-picture sizes on plane 103: 16x16 refused((22)), 32x32 refused((22)),
    64x64 refused((NIL)), 128x128 refused((NIL)), 256x256 refused((NIL)) -- the plane takes
    no whole picture at any size swept

**`refused((NIL))` is the bug, in the report and not in the card.**  The producer built each
entry with `(list width height errno)` -- three elements -- and the formatter read it as a
dotted pair, `(cddr entry)`, which for a three-element list is *the rest of the list*:
`(22)`, or `(NIL)`.  A non-empty rest is never `NULL`, so every size read as refused, and
`~D` rendered the one-element list as `(22)`.  The unit test passed because it built its
input as dotted pairs by hand: it tested the reader against a representation the writer never
produced.  Entries are three-element lists everywhere now, and the test uses the same shape.

**What the run measured, read through the double parens:**

| picture | answer |
|---|---|
| 16x16, whole | EINVAL |
| 32x32, whole | EINVAL |
| 64x64, whole | **accepted** |
| 128x128, whole | **accepted** |
| 256x256, whole | accepted (the control) |
| 256x256 shown at 128x128 | **accepted** |

So the cursor plane takes a picture -- and a destination -- of **at least 64x64 and at most
256x256**, and it **scales**.  That single rule explains every refusal of this run: the 16x16
arrow, the 30x30 pointer, the `SRC 16x16` crop (its *destination* was 16x16 too), and the
plane at rest with `CRTC 256x256`.

**It also retracts one thing D107 was confident about.**  "The crop is the trigger" was
measured with a 16x16 destination, which the floor explains by itself; no crop was ever
offered at a legal size.  Whether this plane crops at all is unknown, and the fix does not
need to know, because a pointer smaller than 64x64 cannot be shown by cropping anyway.

**What this does not do.** It does not put the pointer on a plane.  It does not decide
between the two shapes a fix can take -- a whole buffer at 1:1 with transparent padding, or a
buffer shrunk to the smallest legal square -- and it says nothing about a pointer larger than
256x256, which has to be scaled down or composited.

**The lesson.** A diagnostic that prints its own table has to be read against its own
encoding, and the tell was in the output: `refused((22))` is not a number, it is a list
holding one.  A report that formats a sentinel through `~D` will print the sentinel's
parentheses rather than fail, so the mistakes that survive are the ones that produce *plausible*
text -- and a test that hand-builds the writer's data never touches the writer.
