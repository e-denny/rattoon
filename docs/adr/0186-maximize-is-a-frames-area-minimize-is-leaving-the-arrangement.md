# D186 — Maximize is a frame's area, minimize is leaving the arrangement

**Question.** `xdg_toplevel.set_maximized` and `set_minimized` have been recorded no-ops
since D172: the protocol layer stores the request and the compositor has no layout
behind it.  What do they mean in this model?

**Maximize: the frame takes the group's area.**  A frame is the layout's unit (D144), so
the state lives on the frame, `frame-maximized-p`.  `workspace-frame-rects` replaces a
maximized frame's rectangle with the region's, `workspace-visible-clients` answers with
that frame's shown tab alone, and `sync-decorations` hides the other frames' chrome.  The
rest of the layout is untouched, which is what makes restoring a recomputation rather
than a remembered geometry: clear the flag, lay out again, and the frame is back in the
split it was in -- even if the output has changed size since.  Every tab of a frame is
maximized together, because the frame is what the layout divides; a tab that joins a
maximized frame is told so by the same layout pass.  A floating frame is maximized the
same way (a maximized floating window fills the area).  The default key is Super+m.

**Minimize: the client leaves the layout, not the process.**  A minimized client is
removed with `workspace-remove-window`, the same path a close takes, so its space goes
back to the neighbours and the keyboard moves on; it is remembered in the group's
`workspace-minimized` list, stays mapped with its buffer and client, and its node is
hidden.  The way back is `(unminimize)`, a bar's `unset_minimized`, a bar's `activate`, or
an xdg activation token.  All four reach `restore-minimized-window`, which puts the
client back through `workspace-add-window` -- the layout's insertion rule decides where,
so a restored window never resurrects a geometry that no longer fits the screen.  A group
that is not the one on its region is shown first, so a bar's click brings the window to
the person rather than into a hidden group.  The default keys are Super+n and
Super+Shift+n.

**The protocol.**  xdg-shell gains `toplevel-maximize-requested`,
`toplevel-maximize-ended` and `toplevel-minimize-requested` generics, a `maximized` entry
in the recomputed state array, `set-toplevel-maximized`/`unset-toplevel-maximized` (they
take the area from the compositor, because only the layout knows it and a maximize is a
layout question, not a screen one) and `set-toplevel-minimized`/`clear-toplevel-minimized`
(a flag plus a taskbar notification; a configure cannot carry a minimized state, so
nothing is sent to the client).  The default methods log and do nothing, which is the
honest answer for a transport-only server.

**The activation seam.**  `show-and-focus-surface` is a generic now.  A minimized client
has no frame, so the framework's default -- make the node visible and focus it -- would
draw a window the model does not contain.  Rattoon's method restores it into its group and
shows that group; the token path and the taskbar path therefore agree.

**Commands.**  `(toggle-maximized)`, `(minimize)` and `(unminimize)` are in the command
schema, and Super+m, Super+n and Super+Shift+n are bound by default: a key that hides a
window with no key to bring it back is worse than no key at all.

**Evidence.**  Eight new tests (seven in `wayland.test.rattoon`, one in
`wayland.test.config`): the frame's area, hidden neighbours, the state array in the
configure, the client's own request, a bar's request, the Super+m binding, minimize
leaving the arrangement and the keyboard moving, the way back, activation, and a bar's
unset_minimized.  Suite **41 suites / 1201 tests**, loads and purity green.

Live, with a real client (`weston-terminal`) in a headless 800x600 session: before the
toggle the client's buffer was `(32 32 796 594)` at its tiled slot; after
`(toggle-maximized)` the frame was maximized, one client was visible, and the buffer was
`800x600` at `(0 0)`; switching group away and back kept it maximized; the toggle back
returned the buffer to `796x594`; `(minimize)` removed it from the group's windows, left
it in the minimized list with its node hidden and its process alive; `(unminimize)` put
it back, visible and focused.

**What this does not do.**  Maximize is per frame, so a tab group maximizes as a whole;
no "maximize vertically" or "maximize horizontally"; no per-window remember of a restore
rectangle across sessions (the frame's slot is recomputed); a minimized window comes back
through the insertion rule rather than into the exact split it left, because the tree has
no tombstone for it; no close/kill bindings or scratchpad; follow-mouse focus and urgent
hints remain open.

**One correction in passing.**  `apply-workspace-layout` used to pass `:visible NIL` to a
client the layout does not show, and `place-window` treated NIL as "leave it as it is" --
so a hidden tab or a frame behind a maximized one kept its node visible if nothing else
had hidden it.  It now hides explicitly, which is what makes max and min's hiding exact.
