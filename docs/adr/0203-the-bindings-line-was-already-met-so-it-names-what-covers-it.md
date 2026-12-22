# D203 — The bindings line was already met, so it names what covers it

**What was asked.**  The phase-6 roadmap keeps a line reading "move/resize/swap/focus
bindings" between the floating-window item and per-group layouts.  It predates D191 and
D196, which shipped the map and the resize keys, so the question was whether it is stale, a
tick, or a narrower remainder.

**What the code says.**  Focus: `Super` with an arrow or the vim row runs
`(focus-window :direction ...)`, `Super+Tab` and `Super+Shift+Tab` run
`focus-next-window` / `focus-previous-window`.  Move and swap: the same eight keys with
`Shift` run `(move-window :direction ...)`, which swaps the focused window's frame with that
neighbour (D191).  Resize: `Super+Ctrl+h` / `l` move the master divider by
`adjust-master-ratio`, and `Super+r` / `Super+Shift+r` step a scrolling column through the
layout's extents (D154, D196); `resize-floating` was unbound until D202, which bound it with
`Super+Alt+Shift` and an arrow.  Floating move is the same pair without `Shift`.  Each key
was read back from `rattoon/config/init.lisp`, and the shipped map's own test asserts the
forms.

**The one thing that is not a binding.**  A dwindle frame split's ratio has no command at
all: `LAYOUT-BOUNDARIES` says where the line is and the pointer drag writes it (D151), but
nothing nudges it from a key.  That is a missing command rather than an unbound one, so no
binding could exist for it; adding `adjust-frame-ratio` would be a new command and is not
this line.  Saying so here is the point of checking rather than ticking blind.

**The result.**  The line is ticked and rewritten to name the keys and the decisions that
cover it, so the next reader does not have to repeat the audit.  No code, tests or
behaviour changed; the suite stays at 43 suites / 1338 tests.
