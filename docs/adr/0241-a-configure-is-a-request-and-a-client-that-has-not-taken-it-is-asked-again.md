# D241 — A configure is a request, and a client that has not taken it is asked again

**What was wrong.** A Firefox window launched onto workspace 2 filled the frame's height
but not its width: the frame, its border and its fill were at the whole tile, and the
client's pixels stopped about 255 layout pixels short, leaving a band of frame fill down
the right-hand side. It filled the frame after a click, which is why it read as a window
that "resizes when you touch it" rather than as anything wrong with the layout.

It is not the layout. The screenshot is 3840x2160 of a 2560x1440 output at scale 3/2, so
the frame is (8,38) 2544x1394 between an 8-pixel margin and an 8-pixel gap under a
30-pixel bar, and the border is drawn at exactly the right edge and bottom. Only the
client is narrow, and its height is the tile's (clipped at the frame's bottom edge).

The configure is a request, and rattoon asked once. `place-window` sends the slot's size
and then suppresses further asks while the *last sent* configure equals the slot, so a
client that did not take that configure is never asked again -- and the configure it did
not take is the one that arrives with the map. Measured on this machine with the same
geometry, the same rule and the same Firefox: rattoon sends `0x0` (the initial "you
choose"), then `2540x1364` with the activated state in the same cycle as the map, and the
client answers with a window of **2508x1364** -- 32 pixels short -- and stays there for as
long as nothing asks again. Firefox clamps a configure that is nearly the output's width
by its own decoration margins (2560 - 2x26 = 2508). A second window in the group narrowed
the same client's slot to 1517 and it took **exactly** 1517, so the client is not refusing
sizes; it is not taking *that* one. The reason a click helped is that activation asks
again, through a path that bypasses the suppression.

**The decision.** The commit is the client's answer, so it is where the two sizes can be
compared. `on-surface-commit` now calls `retry-toplevel-size`: when the client's own size
-- its declared window geometry, or its buffer when it declares none -- disagrees with the
last configure, the configure is sent again. The repeat is bounded by the size that was
asked, remembered on the frame (`configure-retried`): a client that answers the same way
twice is left alone, because a compositor that asks a client for a size it has twice
declined is a compositor fighting a client on every frame. A disagreement with a
*different* size is a new question and is asked again -- that means the slot moved and the
client has not followed.

**What this does not fix.** A client that clamps keeps the few pixels it took away:
Firefox at nearly the whole output's width still ends 32 pixels short of its slot, and the
band stays until anything re-configures it. That is the client's answer to a size it will
not accept, and the compositor's job is to ask once and then draw what was committed. The
alternative -- drawing the client's buffer to the frame's rectangle, ignoring the window
geometry it declared -- was considered and rejected: it fixes the band by drawing a
client's decoration shadow over the slot it does not own, and a client that means to be
smaller than its slot would be drawn bigger than it asked for.

**Evidence.** `wayland.test.rattoon` gains one test on the recording toplevel: a commit
whose window geometry is one pixel narrower than the slot asks for the slot again; the
same answer a second time asks nothing; and a client that took its size is never asked.
Green live, on a real client: `weston-simple-shm` commits every frame, and with its
declared geometry set to 500x300 in a 1011x1364 slot the log says `took 500x300 of the
1011x1364 it was given; asking again` exactly once and the frame records the retried size.
A well-behaved client is untouched: Firefox on a fresh profile took 2540x1364 and the
frame's `configure-retried` stayed NIL. The whole suite is green: 43 suites / 1310 tests.
What the walk has to answer is the case that started this: launch Firefox onto workspace
2 and see whether it fills the frame now, or whether it is the clamp rather than the drop.
