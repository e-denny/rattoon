# D317 — Blur repeats and adjusts its kernel, and clients can request a region

**Date:** 2026-12-28
**Status:** accepted; unit, headless pixel and GLES2 context checks, no hardware or VT gate.
**Slice:** Phase 2.2 blur renderer and client-request keys (`cl-wayland-protocols/cl-wayland-protocols.asd`, `cl-wayland-server/src/background-effect.lisp`, `cl-wayland-server/src/objects.lisp`, `cl-wayland-server/src/surface.lisp`, `cl-wayland-server/src/surface-teardown.lisp`, `cl-wayland-server/src/events.lisp`, `cl-wayland-server/src/package.lisp`, `cl-compositor-framework/src/compositor.lisp`, `cl-compositor-framework/src/render.lisp`, `cl-compositor-framework/src/render-pixman.lisp`, `cl-compositor-framework/src/render-gles2.lisp`, `cl-compositor-framework/src/scene.lisp`, `cl-compositor-framework/src/package.lisp`, `rattoon/src/decoration.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/settle.lisp`, `rattoon/src/motion.lisp`, `rattoon/src/package.lisp`, `rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/render.lisp`, `tests/unit/rattoon.lisp`, `tests/unit/background-effect.lisp`, `docs/`)

**Context.** D299 gave the session a blur master switch and fallback radius, and
refused Umbriel's other `[appearance.blur]` keys by name. The renderer still ran one
fixed nine-tap separable pass with no post-processing, and the server offered no
`ext-background-effect-v1`, so a client could neither ask for blur over a surface
region nor tune the blur it asked for. The remaining Phase 2.2 keys were therefore
the pass count, deterministic noise, brightness/contrast/saturation, the client-request
policy, and the per-surface blur protocol, with `:optimized` kept as the shared-cache
request.

**Decision.**

1. **`SET-BLUR` accepts all nine session blur settings.** `:enabled` (default true)
   and `:radius` (0..100 layout pixels, default 0) keep their D299 meanings and
   gains the range bound. `:client-requests` (boolean, default true) controls whether
   client-requested regions are honored; `:optimized` (boolean, default true) is stored
   and forwarded as the shared-cached-path request; `:passes` is an integer 0..8
   (default 1; zero disables blur); `:noise` is 0..1 (default 0); and `:brightness`,
   `:contrast` and `:saturation` are 0..2 (default 1). Omitted keys keep their
   previous values, malformed or out-of-range values are refused naming the option,
   and `BEGIN-CONFIGURATION` resets every key. The defaults reproduce rattoon's
   previous single-pass unadjusted blur.
2. **The renderer seam carries blur options and both renderers interpret them.**
   `BLUR-BACKDROP` gains an `:options` plist and `CF.RENDER` exports
   `BLUR-OPTIONS-PASSES`, `-NOISE`, `-BRIGHTNESS`, `-CONTRAST`, `-SATURATION`,
   `-OPTIMIZED`, `BLUR-NOISE-SAMPLE` and `ADJUST-BLUR-WORD`. `:passes` repeats the
   nine-tap separable kernel that many times, with padding and damage expansion
   growing with the pass count; `passes 0` draws nothing. Brightness, contrast and
   saturation operate on premultiplied ARGB around the alpha (brightness scales,
   contrast pivots about half the alpha, saturation mixes about premultiplied luma,
   all clamped to the alpha), followed by deterministic pixel-coordinate noise from
   `BLUR-NOISE-SAMPLE`, whose arithmetic the GLES2 composite shader evaluates too.
   The pixman and GLES2 implementations share the same defaults, so the identity
   options keep the previous pixels bit for bit. `:optimized` is accepted and passed
   through but the single-scene renderer currently takes the live backdrop path for
   both values, because rattoon has no separate wallpaper-only source; that is a
   documented limit rather than a second render path.
3. **Blur options reach every blurred shape and its damage.** `RECT-NODE` gains
   `:BLUR-OPTIONS` and `BUFFER-NODE` gains `:BLUR` and `:BLUR-OPTIONS`; the draw item,
   its signature and offset bookkeeping carry both, the frame background, scratchpad
   backdrop and client regions are given the session plist, and
   `EXPAND-DAMAGE-FOR-BLUR` expands each blurred shape or client region by the
   pass-aware padding so backdrop changes repaint it.
4. **The server implements `ext-background-effect-v1`.** The protocol is added to
   `cl-wayland-protocols`; `ext_background_effect_manager_v1` is always exposed and
   sends `capabilities`, `get_background_effect` makes one object per surface and
   raises `background_effect_exists` for a second live one, and
   `ext_background_effect_surface_v1.set_blur_region` snapshots a `wl_region` or NIL
   as pending state applied at the next `wl_surface.commit`. Destroying the effect
   object schedules the region's removal at the next commit while keeping the current
   region until then; destroying the manager leaves its objects working; destroying
   the surface makes the object inert and a later `set_blur_region` raises
   `surface_destroyed`. `SET-BACKGROUND-EFFECT-CAPABILITIES` drives the manager-wide
   blur bit and notifies every bound manager when it changes.
5. **Rattoon gates client requests from the session policy.** The framework always
   registers the manager global. `BLUR-CLIENT-CAPABILITIES` and
   `SYNC-BLUR-CAPABILITIES` advertise the blur bit only while `:enabled` and
   `:client-requests` are both true, updated on startup, on `SET-BLUR` and on reload.
   `SYNC-SURFACE-CLIENT-BLUR` puts the session radius and renderer options on each
   surface's buffer node when allowed, and `SYNC-ALL-SURFACE-CLIENT-BLUR` re-evaluates
   committed regions on every `APPLY-LAYOUT`; `ON-SURFACE-COMMIT` updates the surface
   on its own commits. `MAKE-BUFFER-ITEM` maps the committed surface-local region to
   device rectangles, clips it to the surface and rounded clip, and the draw path
   blurs the backdrop in those rectangles before compositing the client buffer, so a
   translucent client sees the blurred backdrop through its transparent pixels.
6. **Docs and configuration examples.** `docs/config-and-control.md`, `GLOSSARY.md`,
   `docs/umbriel-config-plan.md` and `docs/rattoon-architecture.html` describe the
   nine keys, the protocol and the optimized limit; both the shipped
   `rattoon/config/init.lisp` and the live user configuration carry the new keys as
   commented examples beside the enabled session blur, keeping the user's other
   customizations.

**Consequences.** A configuration can tune the blur kernel's passes, noise and colour
adjustments, enable or ignore client-requested blur, and let an `ext-background-effect-v1`
client frost chosen regions of its surface; both renderers apply the same options and
identity settings leave the previous picture unchanged. Known limits: `:optimized`
does not yet cache a shared wallpaper blur, the server stores regions per surface but
does not model `include_title_bar`, and per-window `blur_client_requests` rule
overrides remain for the Phase 4 rule slice. No live renderer/VT/hardware gate was run
beyond the surfaceless GLES2 context gate, which compiles the extended shader.

**Evidence.** `wayland.test.config` extends `blur-policy-is-validated-and-reset` with
all nine keys' defaults, storage, partial updates, range and unknown-key refusals,
capability advertisement and reset on reload (51 tests). `wayland.test.render` adds
`blur-passes-repeat-the-kernel-and-respect-the-pass-count` and
`blur-adjustments-and-noise-change-the-blurred-colour-deterministically` (73 tests),
covering repeated passes, zero passes, pass-aware padding, brightness/contrast/
saturation and deterministic noise. The new `wayland.test.background-effect` suite
adds six tests (`the-background-effect-manager-is-advertised-and-sends-capabilities`,
`a-blur-region-is-double-buffered-until-commit`,
`a-second-background-effect-object-for-one-surface-is-refused`,
`destroying-the-effect-object-removes-the-region-at-the-next-commit`,
`destroying-the-surface-leaves-the-effect-object-inert`,
`destroying-the-manager-leaves-the-effect-object-working`, 6 tests), covering the
protocol, capability updates, double buffering and lifetime rules.
`wayland.test.rattoon` adds
`client-requested-blur-follows-the-region-and-session-policy` (400 tests), checking
the radius/options on the client node and frame background, rendered frosting inside
the region, sharpness outside it, a region that stops before an edge, and removal.
The targeted four-suite run reports 4 suites, 530 tests, 0 failed, 0 skipped; the full
suite reports 59 suites, 1768 tests, 0 failed, 0 skipped. `./scripts/check-loads.sh`
loads all six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `./scripts/render-gles2-gate.sh`
reports 31 checks, 0 failed; `./scripts/rattoon.sh --check-config` loads the shipped
default, the live user configuration and a temporary file exercising every new setter;
`git diff --check` is clean. No VT, DRM or nested gate was run.
