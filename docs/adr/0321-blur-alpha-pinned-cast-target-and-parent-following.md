# D321 — Blur alpha masking, pinned windows, cast-target state, parent following and wide columns

**Date:** 2026-12-28
**Status:** accepted; headless, unit and render checks only, no hardware or VT gate.
**Slice:** Phase 4.1–4.3 follow-ups of the Umbriel configuration plan
(`rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/frame.lisp`, `rattoon/src/settle.lisp`,
`rattoon/src/groups.lisp`, `rattoon/src/layouts/scrolling.lisp`,
`rattoon/src/package.lisp`, `cl-compositor-framework/src/render.lisp`,
`cl-compositor-framework/src/render-pixman.lisp`,
`cl-compositor-framework/src/render-gles2.lisp`,
`cl-compositor-framework/src/scene.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `tests/unit/render.lisp`, `docs/`)

**Context.** D319 left pinned windows, cast-target selectors, later parent following
and the one-viewport scrolling extent cap as refusals or limits; D320 left
`:blur-ignore-alpha` refused because the renderers could not mask a blur by client
alpha.  The shader-effect keys stay deferred until an effects subsystem exists.  This
slice closes the remaining gaps without inventing a schema or a new vocabulary.

**Decision.**

1. **`:blur-ignore-alpha` is an alpha threshold from 0 to 1.**  It skips backdrop blur
   where the client content is more transparent than the threshold (`alpha <
   threshold`; `0.0` disables the mask and preserves the pre-D321 picture).  Rattoon's
   default is therefore `0.0` rather than Umbriel's `0.4`, preserving existing
   configurations; a rule may set `0.01` to blur only where the application draws.
   The value lives on the decoration (`decoration-blur-ignore-alpha`) and is set live
   from the rule like `:blur-optimized` and `:dim-behind`.
2. **Both renderers mask blur by client alpha.**  `CF.RENDER:BLUR-BACKDROP` gained an
   optional `:mask` `BLUR-MASK` naming a client buffer, its destination rectangle and
   transform, the clip rectangle where the mask applies and the threshold.  Pixman
   samples the readable wl_shm buffer and combines the content mask with its rounded
   shape mask; GLES2 binds the client's existing texture on a second unit and the
   textured-rounded shader discards coverage where the sampled alpha is below the
   threshold.  The scene builds a mask from the buffer node's own geometry for buffer
   blur (client-requested and popup whole-surface blur) and from the shown client's
   content-alpha mapping for a frame background rect.  The frame mask applies only
   inside the content rectangle, so a title bar above it keeps its blur.  An opaque or
   unusable buffer and a zero threshold leave the old blur path untouched.  `BLUR-MASK`
   is part of the draw-item signature so a threshold or clip change repaints.
3. **`:pinned` opens floating and pins above normal windows.**  A rule's `:pinned t`
   floats the window into a frame of its own and sets `FRAME-PINNED-P`; an explicit
   `:pinned nil` clears the mark without unfloating.  The settle and refresh passes
   raise every pinned frame's client and popups above normal frames and re-place its
   chrome around the raised anchor, so focusing or raising a normal window cannot bury
   it.  `:is-pinned` reads the live frame flag, and `:is-only-window` excludes pinned
   and scratchpad windows.  A rule cannot select the pinned state it creates itself,
   because opening selectors see the placement preview before the frame exists.
4. **`:is-cast-target` tracks capture state.**  The compositor keeps a cast-target list
   and exposes `SET-WINDOW-CAST-TARGET` and `CAST-TARGET-WINDOW-P`; changing the mark
   re-settles the screen so the selector re-resolves live.  Whole-output and region
   screencopy never mark a window, matching Umbriel's rule that only window shares and
   window screenshots count.  Rattoon has no window-capture protocol producer yet, so
   the selector currently reflects only marks made through that seam; the screenshot/
   screencast subsystem remains future work.
5. **`:attach-to-parent` follows later parent moves.**  When a parent window is
   assigned to a region or group, a live child whose own matching rule sets
   `:attach-to-parent t` is assigned to the same region and group; a floating child
   keeps its frame rectangle and pin flag.  The child's rule is not inherited from the
   parent, preserving first-match-wins; modal/Xwayland tool attachment remains open.
6. **Scrolling extents reach four viewports.**  A rule's `:scrolling-extent` and
   `SET-EXTENT` accept 0.1 to 4.0; the scrolling layout clamps a column to four
   viewports rather than one, and non-scrolling layouts ignore frame extents.  The
   interactive drag/resize width still caps at the region, and `EXTENT-PRESETS` stay
   in the existing range; `ADD-WINDOW-RULE` documents the wider placement range.
7. **Both default config files carry commented examples.**  `rattoon/config/init.lisp`
   and the user's `~/.config/rattoon/init.lisp` describe pinned/cast-target selectors,
   parent following, wide scrolling extents and blur alpha masking, with commented
   examples for each; the user's unrelated customisations are unchanged.  The four
   shader-effect keys remain refused by name.

**Consequences.** A configuration can skip backdrop blur under transparent client
content, open a pinned floating window above normal windows, select pinned and
cast-target windows live, attach a dialog to its parent through later workspace or
output moves, and make a scrolling column wider than one viewport.  Existing behaviour
with no new keys is unchanged: the blur threshold defaults to zero, no window is pinned
or marked as a cast target, `:attach-to-parent` remains opt-in, and existing scrolling
rules are unchanged for extents at or below one.  Known limits: no window-capture
protocol produces cast-target marks yet; pinned frames are hidden by a fullscreen or
maximized sibling's layout path; modal/Xwayland attachment remains coarse and a
minimized or scratchpad child is not moved until it returns to a frame; interactive
column resize stays capped at the region width; shader-effect keys remain refused.

**Evidence.** `wayland.test.config` extends the rule validation tests for numeric
`:blur-ignore-alpha` bounds and refusals, `:pinned`, `:is-pinned`, `:is-cast-target`,
explicit `:pinned nil`, and scrolling extents up to four with out-of-range refusals.
`wayland.test.rattoon` adds `window-rule-blur-ignore-alpha-masks-frame-blur`
(rendered pixels and mask geometry/threshold), `window-rule-pinned-floats-and-stays-above-normal-windows`
(floating/pinned state, live `:is-pinned` opacity and stacking order against a raised
normal window), `window-rule-cast-target-selector-follows-state` (live opacity through
the tracking seam), and `window-rule-child-follows-parent-move`; it also covers
two-viewport scrolling extents and popup blur alpha-threshold plumbing.
`wayland.test.render` adds `a-blur-mask-skips-blur-where-client-content-is-transparent`
for the reference renderer mask.  Targeted `config rattoon scene render` reports 4
suites, 601 tests, 0 failed, 0 skipped; the full suite reports 59 suites, 1791 tests,
0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `./scripts/rattoon.sh --check-config`
reports `loaded` for both `rattoon/config/init.lisp` and the user's
`~/.config/rattoon/init.lisp`; `git diff --check` is clean.  No live VT/DRM/nested/
hardware session was run, and the GLES2 mask path is compiled but not exercised on a
GPU here.
