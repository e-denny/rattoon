# D103 — A refused atomic commit prints the request

**Date:** 2026-11-29
**Status:** added and tested (575 tests, 0 failed); the refusal's cause is the next run's answer.
**Slice:** the hardware attempt at direct scanout -- the atomic path that will not run on card1

D101 said which path the screen took, D102 said whether the pointer reached a plane, and both
pointed at the same wall: `DRM-MODE-ATOMIC-COMMIT` answered **EINVAL** on this card for the first
modeset and for every cursor commit (`cursorerr=297` in five seconds), while `FB_ID`-only page
flips and the cable-reprobe modeset both succeeded.  EINVAL is the least informative errno the
kernel has: it names no property, no object and no value, and nothing in this code kept a record
of what the request asked for.

**What landed.** While a request is being built, `ATOMIC-SET` records each triple --
`(OBJECT-ID TYPE NAME VALUE)` -- and `ATOMIC-COMMIT` prints them oldest-first when the kernel
refuses:

    vt: the card refused an atomic commit (errno 22); it named: 60/plane CRTC_ID=114 60/plane
    FB_ID=163 60/plane SRC_X=0 ... 114/crtc ACTIVE=1 114/crtc MODE_ID=57 ...

A request *is* that list, so the refusal becomes a list to compare against what the objects say
they accept -- which is the comparison the gate already makes in the other direction.

Recording is a second variable (`*ATOMIC-COMMIT-WATCHING*`), not a trail bound to `NIL`, because
a trail that is bound records and a trail that is `NIL` does not: one special cannot say both.
Binding it happens in `WITH-ATOMIC-REQUEST`, so every commit path -- modeset, flip, cursor -- is
covered by construction, and a frame built outside one records nothing and allocates nothing.

**Evidence.** One new test (575 total): the trail captures both triples, `FORMAT-ATOMIC-COMMIT-TRAIL`
renders them in the order they were added rather than reversed, and a trail with nothing watching
stays empty.

**What this does not do.** It does not fix the EINVAL, and it will print nothing until the next
run on the card -- the whole point is that the answer should come from the kernel rather than
from more reading.  It also does not narrow the two candidates by itself: the list will show
whether a property is *missing* (an object named but a required property absent) or *wrong* (a
value the plane refuses), and those want different fixes.

**The lesson.** Errnos that carry no detail are not evidence; they are a request for some. Three
decisions in a row (D101, D102, D103) have been the same move at three depths -- make the silent
choice, the counted refusal, the unprintable request say what they are -- and each one cost a few
lines against a run that costs a person their screen for two minutes.
