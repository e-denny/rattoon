# D299 — Blur is a session policy with a master switch and a fallback radius

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance blur settings (`rattoon/src/decoration.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/motion.lisp`,
`rattoon/src/package.lisp`)

**Context.** Umbriel's `[appearance.blur]` block makes blur a session-wide setting:
enabled, a radius, and renderer knobs for passes, noise and colour adjustments plus a
flag for blur clients ask for.  Rattoon had only `SET-DECORATION :blur N`, a single
radius stored on the decoration every frame starts from (and overridable per window
rule).  There was no master switch, no radius a frame could inherit, and no way to turn
blur off for a session without editing every decoration.  Phase 2.2 of the Umbriel plan
separates the part the current renderer supports from the parts that need new seams;
this slice takes `:enabled` and `:radius`, leaving the remaining keys as their own work.

**Decision.**

1. **A blur policy object owns the switch and the fallback radius.**
   `RATTOON-COMPOSITOR` gains a `BLUR-SETTINGS` slot (accessor
   `COMPOSITOR-BLUR-SETTINGS`), a struct with `ENABLED` (default true) and `RADIUS`
   (default zero).  `SET-BLUR` is the setter: `:enabled` is the master switch and
   `:radius` is a non-negative number of layout pixels.  A call changes only the keys
   it names, returns the plist now in force, and calls `APPLY-LAYOUT` so a live change
   repaints the screen.  `BEGIN-CONFIGURATION` clears the slot, so a reload that omits
   `SET-BLUR` returns to enabled with radius zero.
2. **`SET-DECORATION :blur` stays the per-frame override.**
   `DECORATION`'s blur slot now defaults to NIL, meaning "inherit the policy radius";
   zero means "no blur for this frame".  `CONFIG-DECORATION-PLIST` validates `:blur` as
   NIL or a non-negative real in layout pixels for both `SET-DECORATION` and a window
   rule's `:decoration` plist.  `EFFECTIVE-BLUR-RADIUS` resolves a frame's background
   blur: a disabled policy answers zero regardless of the decoration; otherwise an
   explicit decoration value wins, including zero, and NIL falls back to the policy
   radius.  Defaults preserve the previous picture: with no `SET-BLUR` and no
   `:blur`, the fallback radius is zero and the backdrop stays sharp; with
   `SET-DECORATION :blur N`, frames keep their radius.
3. **The master switch gates every backdrop blur.**
   `SYNC-FRAME-DECORATION` takes a `:COMPOSITOR` keyword (default `*compositor*`) and
   `RESYNC-FRAME-DECORATION` takes an optional one; the commit path passes its
   compositor so a resync after a client commit uses the same policy.  The scratchpad
   backdrop resolves its radius through the same function and is off when the policy is
   disabled; an event table that asks for `:blur t` still has a minimum radius of one
   when no radius is configured, preserving the old minimum.
4. **Unsupported Umbriel blur keys are refused, not ignored.**
   `SET-BLUR` accepts only `:enabled` and `:radius`.  `:client-requests`, `:optimized`,
   `:passes`, `:noise`, `:brightness`, `:contrast` and `:saturation` signal an error
   naming the key and the supported keys.  They need renderer or protocol seams rattoon
   does not have: passes and noise/saturation adjustments in the fixed nine-tap kernel,
   and `ext-background-effect-v1` for client-requested blur.  They are separate slices.

**Consequences.** A configuration can switch all backdrop blur off with
`(set-blur :enabled nil)` and give every frame without its own `:blur` a radius with
`(set-blur :radius 12)`, while a window rule or `SET-DECORATION :blur 0` still opts a
frame out.  Omitting `SET-BLUR` changes nothing, and the shipped configuration now uses
the setter for its frame blur.  A reload restores the defaults before the new file runs.
Known limits: the other Umbriel blur controls are not implemented and are refused by
name; the renderer still runs its one fixed kernel and there is no client blur protocol
or live renderer/VT walk for this slice.

**Evidence.** `wayland.test.config` adds
`blur-policy-is-validated-and-reset`, covering stored `:enabled`/`:radius`, a second
`SET-BLUR` preserving unspecified keys, refusal of a negative radius, refusal of an
unsupported key by name and a negative decoration `:blur`, and reset on reload (30
tests).  `wayland.test.rattoon` adds two tests:
`a-global-blur-radius-frosts-a-frame-that-names-none` draws the sharp-edge backdrop
through the reference path to prove the inherited radius is rendered, and
`blur-policy-gates-and-decoration-overrides-the-global-radius` covers inheritance, a
rule's explicit `:blur 0` override, `:enabled nil` overriding an explicit decoration
radius, and the scratchpad backdrop's policy radius and switch (350 tests).  The
targeted run reports 2 suites, 380 tests, 0 failed, 0 skipped.  The full suite reports
58 suites, 1679 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six
systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `./scripts/rattoon.sh --check-config
rattoon/config/init.lisp` reports `config: rattoon/config/init.lisp: loaded`;
`git diff --check` is clean.  No live renderer/VT/hardware gate was run.
