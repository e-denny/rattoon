# D194 — A file names what the mouse does, and whether the keyboard follows it

**What a person asked for.**  A mouse setting: whether focus follows the pointer, and how
the mouse accelerates.  The group after the keyboard's, in the one-commit-per-group order
the earlier slice set out.

**The section.**  `(pointer ...)` takes libinput's own vocabulary:
`:accel-speed`, a number from -1 to 1 with 0 the device's own speed; `:accel-profile`,
`:flat` or `:adaptive`; `:natural-scroll`, true or NIL; and the rattoon-side
`:focus-follows-mouse` and `:focus-delay`.  An absent key means each device's own answer,
so `:natural-scroll NIL` is a statement (scroll the other way) and leaving the key out is
not.  The section appears once, and a `(pointer ...)` inside an `(output ...)` block is
refused with the other session-wide sections.

**The device half.**  The framework gained `set-pointer-settings`, which keeps the plist on
the compositor and writes it, through `cf.backend.libinput`, to every pointer device open
now and to every device that arrives later.  A device pointer from a `DEVICE_ADDED` event
is only valid for that event, so the driver now keeps a reference of its own per sysname
and gives it back on removal or on close -- without that a reload could only affect the
next mouse plugged in.  Acceleration is written only when the device offers it, and a
profile only when the device lists that bit.  Natural scrolling without a setting keeps the
per-device default (on for a touchpad, off for a wheel); a setting wins for every device
that can scroll, which is what a person asking for it means.

**The focus half.**  `focus-follows-mouse` is rattoon's policy, not libinput's: an `:after`
method on `cf:on-pointer-motion` focuses the window under the pointer through the same
`shell-takes-keyboard-focus` question a press asks, so a bar, a notification, a lock screen
and a drag-and-drop in flight are all left alone.  Following never raises a window -- a
press still decides the stacking -- so the keyboard and the topmost window may differ, which
is the point of not moving the hand to the keyboard.  A `:focus-delay` arms a one-shot
reactor timer that every further motion replaces, so the delay is "how long the pointer has
rested"; `focus-follow-fired` is the step the timer takes, callable on its own so the test
drives the clock instead of sleeping.

**A missing macro, found on the way.**  D193 documented `(keyboard ...)` as a section form
a Lisp file may write, but `rattoon.config` had no `keyboard` macro -- only the data reader
knew the name -- so the shipped file's commented example would have been a call to an
undefined function.  `keyboard` and `pointer` are both macros now, and a test evaluates a
file that writes them.

**Shipped file and docs.**  `rattoon/config/init.lisp` and `docs/config-and-control.md`
gain a commented pointer example and a paragraph; the roadmap's input items record the
session's acceleration and scrolling direction, and follow-the-mouse focus with its delay.

**Evidence.**  Three configuration tests (the section kept, with an explicit NIL distinct
from an absent key; refusals for each value type; and only one section, plus a refusal
inside an `(output ...)` block), three libinput tests (the natural-scrolling decision, the
profile bit, and that every C call these settings make resolves in the library), eight
rattoon tests (the settings reach the compositor, a later file turns following off, a
motion does not steal the keyboard by default, it does when asked, a delay waits for the
pointer to rest and restarts on every motion, a delay alone does not turn following on, a
hidden window does not take the keys by being hovered, and a negative delay is refused), and
one init test (the two section macros are recorded as written).  Suite: 41 suites / 1281
tests green; loads and purity green.
