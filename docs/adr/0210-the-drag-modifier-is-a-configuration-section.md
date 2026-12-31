# D210 — The drag modifier is a configuration section

**What was wrong.**  The gesture that moves a floating window, resizes it from an edge and
drags a region split's line was hardcoded to Super (`DRAG-MODIFIER-P`, Mod4), on the
reasoning that the built-in key map uses Alt and a pointer gesture should not share a
modifier with the keys that walk windows and groups.  That is right for a session on its
own, and wrong for this one: nested inside Umbriel, whose own bindings take Super before a
nested window ever sees it, no part of the gesture could be reached, and a person with a
mouse and no Super key lost it everywhere.

**The decision.**  `(drag :modifier :super|:alt|:ctrl)`, a session-wide section, with
Super when the file says nothing so the shipped behaviour does not change.  The keyword
is checked against the section's own table (`*DRAG-MODIFIERS*`: :super is Mod4, :alt is
Mod1, :ctrl is Control -- the same masks a binding may name), stored on the compositor as
one mask, and read by `DRAG-MODIFIER-P` for the press, the floating grab, the boundary
grab and the gesture cursor shape alike, so what the pointer shows and what the press does
cannot disagree.  `APPLY-DRAG` is the section's application, so a reload moves the gesture
without restarting the session, and the reload diffing treats it like every other
session-wide section: unchanged means not reapplied.

**Evidence.**  Two new tests in `wayland.test.config` (the section is kept, a name is
case-folded, an absent section leaves the gesture alone, :shift / a number / a duplicate
section are refused) and one in `wayland.test.rattoon` (with `(drag :modifier :alt)` a
Super press starts no drag and an Alt press does, and the rectangle follows the pointer).
The user's file now says `(drag :modifier :alt)` beside the key map that already moved to
Alt.  Suite: 43 suites / 1354 tests green.

**Not in this slice.**  More than one modifier on the gesture (the mask is expressible,
the schema is not); a per-region gesture; and the plain left button on the compositor's
own chrome without any modifier, which is the other half of "moving a window with a
mouse" and is a policy about the bar, not about the modifier.

**Amended by D342.** The drag modifier still moves floating windows and layout boundaries; the old region-split line was removed with the region tree.
