# D296 — A file places, enables and focuses an output, and names its mode refresh

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** output configuration (`rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/session.lisp`,
`cl-compositor-framework/src/vt.lisp`)

**Context.** `CONFIGURE-OUTPUT` named a screen's `:mode` (a layout size as `"WxH"` or
`(W H)`, with no refresh and no mode keyword), `:scale` and `:adaptive-sync`; everything
else a screen needs was either fixed or reachable only through the framework's
`wlr-output-management` apply seam.  A configuration could not say which monitor sits
where, leave a panel switched off while keeping its workspaces, choose a refresh rate or
ask a connector for its highest-refresh/highest-resolution mode, or point the pointer at
one screen when the session starts.  Umbriel's output settings named those options; rattoon
had the geometry writer (D292), the framework enabled flag (D282) and the DRM mode tables
but no configuration surface for them.

**Decision.** Extend `CONFIGURE-OUTPUT` and its stored option plist rather than add a
second setter or a schema.

1. **Mode specs carry refresh and keywords.** `PARSE-OUTPUT-MODE-VALUE` returns a plist:
   `(:kind :size :width W :height H [:refresh R])` or `(:kind :highest-refresh)` /
   `(:kind :highest-resolution)`.  `"WxH"` and `(W H)` keep their meaning (layout
   coordinates); `"WxH@REF"` adds a refresh in hertz, stored as an exact rational like a
   scale; the two keywords accept `:highest-refresh`/`:highest-resolution` and their
   underscore string spelling.  A refresh must be positive.  `:size` dimensions remain
   layout coordinates because that is what every existing configuration and D193/D235's
   layout-size arithmetic mean; a device mode is still `dimension x scale`.
2. **Keywords choose a physical mode from the connector.** `RESOLVE-OUTPUT-MODE-SPEC`
   asks the output's VT connector (`OUTPUT-CONNECTOR-MODES`) for its advertised modes and
   `OUTPUT-MODE-CHOICE` picks by refresh first or pixels first, tie-breaking by pixels,
   refresh and mode name.  The chosen physical mode is turned into a layout size at the
   output's scale by `LAYOUT-SIZE-FOR-MODE`, and its refresh travels with the geometry.
   A headless, nested or model-only output advertises no modes and keeps the mode it has.
3. **Refresh reaches the VT connector.** `SET-OUTPUT-GEOMETRY` gains `:refresh` (hertz),
   validated positive.  `SET-VT-OUTPUT-MODE` gains `:refresh`; `VT-MODE-FOR` picks the
   offered mode of the requested size whose refresh is nearest the request within one
   hertz, so 60 can select a 59.94 Hz mode and an unoffered refresh is refused (the
   geometry call answers NIL and keeps the size it had).  Without `:refresh`, the old
   first-mode-of-that-size choice is unchanged.  A successful VT mode write records the
   mode's millihertz on the framework output's `cf:output-refresh`; a headless/nested
   output records a requested refresh as metadata.  `wl_output.mode` refresh remains the
   framework's 60 Hz report, unchanged in this slice.
4. **Position is explicit or automatic.** `CONFIGURE-OUTPUT` takes `:position '(x y)` in
   logical coordinates (two integers).  `RELAYOUT-OUTPUTS` gives an output with a
   stored position that place and y, and places every other output left to right after
   the previous one starting at the origin; all outputs with no position behave exactly
   as before.  `APPLY-OUTPUT-SETTINGS-TO` writes a position and geometry through
   `SET-OUTPUT-GEOMETRY` (one writer, D292), so the framework output, output events,
   region fit and layout follow the existing hook once.
5. **Enabled toggles drawing only.** `CONFIGURE-OUTPUT :enabled` writes the framework
   output's `cf:output-enabled-p` when there is one and a `rattoon-output` fallback slot
   otherwise.  A disabled output stays in the model with its regions, groups and windows;
   the framework's renderer already skips it and `output-at` already ignores it for
   pointer placement (D282).  `BEGIN-CONFIGURATION` re-enables outputs before a new load,
   so a reload that omits `:enabled` brings a screen back and one that repeats the option
   disables it again.
6. **Startup focus is a startup act.** `:focus-at-startup t` is stored per output and
   `APPLY-STARTUP-FOCUS` runs once in `START` after the initial configuration load.  The
   first enabled output whose remembered options ask for it takes the pointer at its
   centre; a reload path never calls it, so editing the file does not jump the pointer.
7. **Transform stays deferred.** `:transform` is refused with a clear error because the
   framework records and reports a transform but does not rotate rendered pixels (D282);
   accepting it would tell clients a transform the compositor does not draw.  Rotation
   needs its own rendering and input-mapping slice.

**Consequences.** A file can place an output explicitly, keep an output switched off
without losing its workspaces, name a refresh or a highest-refresh/highest-resolution mode,
and choose which screen receives the pointer at startup, all through the one existing
configuration setter.  Relayouts keep configured positions; outputs without one still
share the automatic left-to-right layout.  The output geometry owner (D292) and the
framework enabled flag (D282) are reused, and the VT mode picker gains a refresh-matched
choice without changing callers that pass only a size.  Known limits: transform is
refused until rotation renders; a mode keyword uses the connector's advertised mode list
only on a VT screen (a headless/nested output keeps its size); refresh selection matches
within one hertz rather than exact millihertz; no hardware/VT live mode change was run for
this slice.

**Evidence.** `wayland.test.rattoon` gains seven tests: mode-spec parsing and rejections;
a recorded refresh and a keyword request over a headless output; connector mode choice
(`:highest-refresh`, `:highest-resolution`, nearest refresh, refusal of an unoffered
refresh) and keyword resolution at a scale; explicit position winning over relayout,
automatic placement of an unpositioned output, and position refusals; disabling and
re-enabling a framework-backed and a framework-less output including reset on reload;
startup focus moving to the configured output centre, not moving on reload, and skipping a
disabled output; and `set-output-geometry :refresh` metadata plus a VT refresh refusal.
`wayland.test.config` gains a session-start test that the pointer lands at the startup
focus output's centre.  The rattoon suite reports 1 suite, 342 tests, 0 failed, 0 skipped;
the targeted `config` and `output-management` suites report 2 suites, 41 tests, 0 failed,
0 skipped.  The full suite reports 58 suites, 1668 tests, 0 failed, 0 skipped.
