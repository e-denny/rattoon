# D290 — One membership lookup for where a window is

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the Window membership module (`rattoon/src/membership.lisp`)

**Context.** A window's place in rattoon is its memberships: `(region, group, frame)`
slots in tiled or floating frames, a group's minimized list, and the compositor's
scratchpad list.  The single-display invariant is structural (D145): `assign-client` is
the one operation that changes a window's memberships, and a region shows one group, so
no window can be displayed twice.  Reading that invariant was not structural: eight
functions each walked output → region → group → frame with slightly different inclusion
rules.  `frame-workspace` searched groups for a frame, `window-frame` and
`window-context` searched groups for a window, `workspace-holding` also checked
minimized lists, `client-region` read the first `client-slots` result,
`size-floating-window` searched all floating frames, `reapply-window-rules` collected
every framed window, and `unminimize-window` walked all minimized lists.  A new location
or filter (a floating membership, a tag, a minimized window) had to be remembered in
several unrelated copies.

**Decision.** `rattoon/src/membership.lisp` owns the location lookup, as an internal
module behind the existing exported queries.

1. **One traversal, one lookup.** `map-compositor-regions` and `map-compositor-groups`
   are the single output → leaf → group walk; `window-membership` walks the groups once
   and returns the window's slot list, its first floating slot, and the first group
   holding it (framed or minimized).  `client-slots`, `client-region`, `window-frame`,
   `window-context`, `workspace-holding` and `frame-workspace` are the same exported
   names, now delegates to that lookup; `window-floating-slot` answers the floating
   membership `size-floating-window` resizes; `compositor-windows` answers the unique
   framed windows `reapply-window-rules` moves; `minimized-window-entries` answers the
   cross-group search `unminimize-window` makes; and `scratchpad-window-p` and
   `prune-dead-scratchpad-windows` are the scratchpad membership check and cleanup.
   `prune-workspaces` uses `map-compositor-regions` and the scratchpad helper instead of
   its own four-level walk.
2. **A lookup, not a second model.** The lookup stays stateless over the existing
   frames, groups, minimized lists and scratchpad list.  D145's structural rule is not
   reopened, and there is no index to keep in step with direct model edits or tests.  A
   tag client still has several slots in one region, and the first slot remains the
   window's primary frame; the floating slot is tracked separately so a tagged window
   that is tiled in one group and floating in another still resizes the floating frame.
3. **The public surface stays the same.** The location query names remain exported and
   documented, so bindings, configuration and tests keep the same interface; the module
   itself is internal and no new symbol is exported.  `workspace-frame-of` stays the
   per-group membership primitive in `workspace.lisp`, and focused or rendering walks
   such as `settle.lisp` and `overview.lisp` are untouched.  `group-frames` moves from
   `settle.lisp` to the membership module because a group's frame list is part of the
   membership question.

**Consequences.** The eight divergent scans are gone, and every window-location question
-- framed, floating, tagged, minimized or scratchpad -- is answered in one module with
one traversal order.  A new location or filter has one place to live, and a query cannot
disagree with another about which slot is first.  The single-display rule remains where
D145 put it, in `assign-client`; the lookup adds no state to invalidate.  **Window
membership** is in `docs/GLOSSARY.md`; `docs/architecture.md` and
`docs/rattoon-architecture.html` list the module.

**Evidence.** `wayland.test.rattoon` gains
`one-membership-lookup-answers-tags-and-floating-together`, which checks that
`client-slots`, `window-frame`, `window-context`, `client-region`,
`workspace-holding` and `size-floating-window` agree for a tag client with one tiled and
one floating slot, and `unminimize-search-finds-a-minimized-window-in-another-group`,
which checks the cross-group minimized lookup.  The rattoon suite reports 1 suite, 321
tests, 0 failed, 0 skipped; the full suite reports 58 suites, 1,646 tests, 0 failed, 0
skipped.  `scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`, and `scripts/purity-check.sh` reports
`purity: ok`.
