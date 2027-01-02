# Umbriel configuration vs rattoon: gap analysis and implementation plan

**Status (last updated 2027-01-02; D359).** Phase 8.3 (events and security) is
implemented and verified in D359
(`docs/adr/0359-lid-events-from-logind-and-security-context-grant-rules.md`):
`SET-EVENTS :lid-close/:lid-open` runs configured commands from logind's combined
`Manager.LidClosed` property (the state found when the monitor opens and then each change),
and `ADD-SECURITY-RULE` / `DEFINE-SECURITY-RULE` grant extra Wayland globals to matching
sandboxed security-context clients on top of a baseline restricted allowlist, with hidden
globals also refused at bind.  Phase 8.2 (policy toggles and the palette
blank colour) is implemented and verified in D357
(`docs/adr/0357-session-general-policy-toggles-and-palette-blank-colour.md`): `SET-SESSION`
wires `:focus-on-activate` and `:attach-modal-dialogs` as session defaults that a window
rule still overrides, with rattoon's previous behaviour as the defaults; `SET-IDLE-POLICY`
accepts `:blank-colour` and a blank otherwise follows the shared palette's `:background`.
Phase 8.1 (Xwayland and DRM) is partially
implemented and verified in D355
(`docs/adr/0355-xwayland-capabilities-session-wait-policy-and-drm-card-exclusion-seam.md`):
`SET-XWAYLAND` accepts the satellite bridge's native-resolution and XSETTINGS capabilities
and an unmanaged primary output while refusing the unsupported alternatives by name;
`SET-SESSION :nvidia-sync-workaround` accepts the current GPU wait policy and refuses
disabling it by name; and `VT:CHOOSE-CARDS` / `START` accept ignored device paths and PCI
addresses, with `drm-sysfs-pci-address` reading the card's uevent. Exposing the DRM
exclusions as configuration is blocked by the configuration load order (the file is
evaluated after the VT session's cards are chosen) and remains unchecked. Phase 7.2
(overview and switcher settings) is implemented and verified in D354
(`docs/adr/0354-overview-and-switcher-settings.md`): `SET-OVERVIEW` wires `:zoom`,
`:titles` and `:close-buttons` and refuses the unimplemented blur/wallpaper/shortcut/pan
keys by name; `SET-SWITCHER` wires `:mru`, `:show-caption`, `:show-all-outputs` and
`:current-workspace-only` and refuses the unimplemented style/count/icon keys by name.
Phase 1.1 (output geometry, position,
enabled state, startup focus and mode refresh/keywords) is implemented and verified in
D296 (`docs/adr/0296-a-file-places-enables-and-focuses-outputs.md`); Phase 1.2 (output
VRR policy, tearing gate and direct-scanout gate) is implemented and verified in D297
(`docs/adr/0297-display-features-are-output-policy.md`); Phase 1.3 (per-output layout
defaults and workspace > output > session precedence) is implemented and verified in
D343 (`docs/adr/0343-per-output-layout-defaults-and-workspace-layout-precedence.md`); Phase 2.1 (window chrome) is
complete: D298
(`docs/adr/0298-window-drag-opacity-and-server-side-decoration-preference.md`) for
`:drag-opacity` and `:prefer-no-csd`, D302
(`docs/adr/0302-an-outer-border-ring-is-part-of-the-frames-inset.md`) for the outer
border ring, D303
(`docs/adr/0303-corner-shape-is-a-renderer-and-decoration-property.md`) for
`:corner-shape`, and D304
(`docs/adr/0304-fullscreen-frames-fill-the-usable-area-under-an-opaque-fullscreen-policy.md`)
for fullscreen layout and `:opaque-fullscreen`. Phase 2.2 is complete: D299
(`docs/adr/0299-blur-is-a-session-policy-with-a-master-switch.md`) implemented the
global blur policy's `:enabled` and `:radius`, and D317
(`docs/adr/0317-blur-renderer-controls-and-client-requested-blur.md`) added the
`:client-requests`, `:optimized`, `:passes`, `:noise`, `:brightness`, `:contrast` and
`:saturation` keys, the repeated-pass/adjusted renderer, and `ext_background_effect_v1`
client-requested blur (`:optimized` is stored and forwarded; the single-scene renderer
takes the live path for both values). Phase 2.3 is
complete in D301 (`docs/adr/0301-shadow-switch-title-bar-modes-and-alignment.md`) for
the shadow `:enabled` switch and `:shadow-softness` alias, the `:bar` `:negotiated` mode
with Umbriel's `:on`/`:forced`/`:off` names, and `:title-align`, and in D316
(`docs/adr/0316-title-bar-buttons-layout-hit-and-colours.md`) for the title-bar button
parameters, hit-tested actions and the full title-bar button/glyph colour set. Phase 2.4 is
complete through D308: `:title-align` landed in D301, `:title-format`, `:visible` and
`:hide-when-single` in D305
(`docs/adr/0305-tab-label-format-and-bar-visibility.md`), `:max-tabs` and `:overflow`
in D306 (`docs/adr/0306-tab-overflow-scrolls-or-shrinks-the-strip.md`), `:attach`,
`:gap` and the tab-bar colour table in D307
(`docs/adr/0307-a-tab-bar-attaches-separates-and-colours-its-slots.md`), and
`:bar-position` side bars, `:tab-bar-padding` and `:tab-bar-corner-radius` in D308
(`docs/adr/0308-a-tab-bar-pads-rounds-and-runs-down-a-side.md`); the urgent
tab-bar colours are refused until rattoon tracks urgency for hidden tabs. Phase 2.5
(the shared colour setter) is implemented and verified in D309
(`docs/adr/0309-one-palette-colours-chrome-the-overview-and-the-backdrop.md`); D317
(`docs/adr/0317-blur-renderer-controls-and-client-requested-blur.md`) completed the
remaining Phase 2.2 blur renderer and client-request keys; D310 and D311 also
landed the placeholder-chrome fix and the
wallpaper-showing shipped frame backgrounds. Phase 3.1 (layout option extensions) is
implemented through D313
(`docs/adr/0313-global-layout-policy-fullscreen-exit-maximize-to-edges-struts-and-strip-panning.md`):
master `:position`, `:new-on-top` and `:new-becomes-master`, dwindle `:preserve-split`
and `:new-toward-cursor`, scrolling `:center-underfull-strip`, `:center-focused`,
`:center-on-overview-select`, `:scroll-step` (with `SCROLL-LAYOUT` pan actions) and the
`:default-extent-fraction` alias (D312, D313), and the session-wide `:new-exits-fullscreen`,
`:client-maximize` (`:column`/`:edges`) and per-edge `:struts` keys (D313). Stacking `:drop-zones`
remains a feature gap until rattoon's stacking gains drop zones; the scrolling extent range
through four viewports landed in D321. Phase 3.2
(tabs options) is implemented and verified in D314
(`docs/adr/0314-tab-options-join-order-wrap-switch-and-middle-click.md`): `SET-TABS`
provides `:default-display` (`:normal`/`:tabbed`), `:new-tab-position` (`:end`/`:after-active`),
`:wrap-focus`, `:scroll-switches-tabs` and `:middle-click-closes`. Per-workspace
`layout.tabs` overrides wait for the workspaces slice, and `:scroll-switches-tabs`
defaults to NIL to preserve rattoon's previous client-scroll behaviour.
Phase 3.3 (workspaces) was first implemented in D315
(`docs/adr/0315-workspace-behaviour-and-named-workspace-declarations.md`) and then
redesigned into the workspace model of D342
(`docs/adr/0342-workspaces-own-identity-layouts-and-membership-directly-on-outputs.md`):
an output owns ordered workspaces with stable numbers, names, `:desktop`/`:group` types and
one layout each; `SET-WORKSPACES` (`:back-and-forth`, `:empty-above`, `:skip-empty`,
`:cross-output-switch`), per-output `:cyclic-workspaces` and `:workspace-axis` on
`CONFIGURE-OUTPUT`, and `DEFINE-WORKSPACE` declarations with `:number`, `:output`, `:type`,
`:persistent`, `:layout` and `:tabs` replace the old region/group mapping. The built-in
default is one empty dynamic workspace with an ahead workspace (D340) and empty-workspace
switches skip the outgoing transition (D341); `:min-workspaces` was removed and the region
tree, splits and session workspace state file are gone (D342). The Phase 0 workspace-model
decision is settled as an output-owned workspace inventory (D342); Phase 4.1 and 4.2 (window rule matching and
placement keys) are implemented and verified in D319
(`docs/adr/0319-window-rule-matching-and-placement-keys.md`), with rule combination
settled as first-match-wins. Phase 4.3 (window rule appearance keys) is implemented and
verified in D320 (`docs/adr/0320-window-rule-appearance-keys.md`): the rule `:decoration`
plist covers the full chrome set, top-level `:blur`, `:blur-popups`,
`:blur-client-requests`, `:blur-optimized` and `:dim-behind` are implemented, while
D321 (`docs/adr/0321-blur-alpha-pinned-cast-target-and-parent-following.md`) completed
the remaining Phase 4.1–4.3 gaps except the shader-effect keys: `:blur-ignore-alpha` is
a numeric client-alpha mask in both renderers, `:pinned` and `:is-pinned` open and track
floating frames stacked above normal windows, `:is-cast-target` reads a live capture
mark set through the cast-target tracking seam (no window-capture protocol producer
yet), `:attach-to-parent` follows later parent workspace moves, and
`:scrolling-extent` accepts 0.1 to 4 viewports. D338
(`docs/adr/0338-window-rule-effect-keys-backdrop-border-and-window.md`) completed the
last Phase 4.3 gap: window rules accept `:window-effect`, `:backdrop-effect`,
`:border-effect` and `:border-effect-unfocused`, naming effects from the existing
`DEFINE-EFFECT` registry; client content, the rounded frame backdrop (and popups) and
the border rings draw the warped result, with transition effects taking precedence for
`:window-effect` while they run. Phase 4.5 (layer rules) is implemented
and verified in D322
(`docs/adr/0322-layer-rule-matching-dim-behind-blur-and-capture-protection.md`) except
for the layer-rule `:backdrop-effect` and `:corner-radius` keys that are still not
wired: layer rules
gain regex/array namespace matching, a `:match` plist with `:namespace`, `:layer`,
`:output` and `:at-startup`, `:dim-behind` (a black rect beneath the layer node covering
its output), the `:blur`, `:blur-popups`, `:blur-ignore-alpha` and `:blur-optimized`
keys, and `:block-capture` (leave the layer and its descendants out of screencopy by
rendering a scratch capture pass); `:exclusive` now honours `nil`/`:ignore` as documented
and `:client`/`t` as honouring, and first-match-wins is preserved. The window-rule
shader-effect keys landed in D338. Phase 4.4 gained window
`:block-capture` in D323
(`docs/adr/0323-window-rule-block-capture-excludes-the-window-from-captures.md`): a window
rule leaves the window, its popups, sub-surfaces and frame chrome out of screencopy through
the framework capture-exclusion seam; `:allow-shortcuts-inhibit` landed in D325
(`docs/adr/0325-window-rule-allow-shortcuts-inhibit-configures-inhibitor-honouring.md`):
a window rule can refuse its keyboard-shortcuts inhibitor through the framework policy seam
while the client's inhibitor stays alive. Window `:confine-pointer` landed in D326
(`docs/adr/0326-window-rule-confine-pointer-confines-the-focused-window.md`): a window
rule keeps the pointer inside its frame while the window has keyboard focus and the
pointer is already inside, through the framework confinement-rectangle seam. Window
`:focus-on-activate` landed in D327
(`docs/adr/0327-window-rule-focus-on-activate-controls-activation-requests.md`): a
window rule can refuse an application's xdg-activation request through the framework
activation-policy seam, leaving a taskbar's direct activate alone. Window
`:tearing` landed in D328
(`docs/adr/0328-window-rule-tearing-controls-presentation-hints-while-focused.md`):
a focused window rule requests or vetoes asynchronous presentation through the
framework presentation-hint seam while the client's committed hint and the output's
tearing gate stay authoritative. Window `:vrr` landed in D329
(`docs/adr/0329-window-rule-vrr-overrides-the-output-policy-while-focused.md`):
a focused window rule overrides its output's VRR policy while the window has keyboard
focus, `:fullscreen` follows that window's own fullscreen state, and an unconfigured
output restores its previous adaptive-sync request when the rule stops applying. Window
`:windowed-fullscreen` landed in D330
(`docs/adr/0330-window-rule-windowed-fullscreen-keeps-a-client-request-in-its-slot.md`):
a client's fullscreen request receives fullscreen state while the window keeps its
ordinary slot, size and chrome, while placement `:fullscreen` and an active real
fullscreen stay real. Window `:touchpad-scroll-factor` landed in D331
(`docs/adr/0331-window-rule-touchpad-scroll-factor-multiplies-touchpad-axis.md`):
a live 0.1..10 multiplier on touchpad scroll events delivered to the matching window,
with mouse wheels and continuous sources unaffected. Window `:background-render`
landed in D332
(`docs/adr/0332-window-rule-background-render-and-xdg-shell-v6-suspended-state.md`):
the xdg-shell global moves to v6 with the `suspended` state, hidden/off-screen/covered
windows are configured suspended by default, and `:background-render t` keeps a hidden
window's frame callbacks and buffer releases flowing; `:hdr` is refused by name until
rattoon has an HDR output policy/colour subsystem (Phase 9).
Phase 5.4
gained its cursor visibility and hardware
cursor keys in D324
(`docs/adr/0324-cursor-visibility-and-hardware-cursor-policy.md`): `set-cursor` accepts
`:hardware-cursor`, `:hide-when-typing`, `:hide-on-touch` and `:hide-timeout` (seconds on
the idle clock), the framework tracks named hide reasons alongside blank and lock, and a
session can leave the cursor plane hidden so the scene paints the pointer. Phase 5.1
(keyboard) landed in D333
(`docs/adr/0333-keyboard-numlock-toggle-and-per-window-layout-tracking.md`):
`set-keyboard` accepts `:numlock-toggle` (default NIL, seeding the shared initial lock
state once for the first keyboard) and `:track-layout` (`:global`, the default, or
`:window`, remembering each window's layout across focus changes while panels and popups
keep the current one and a reload clears the remembered layouts). Phase 5.2 (device
settings) landed in D334
(`docs/adr/0334-pointer-device-settings-mapping-and-per-device-overrides.md`):
`set-pointer` owns nested `:touchpad`, `:mouse`, `:tablet` and `:touch` sections plus a
flat `:devices` override list keyed by libinput's exact device name; the libinput backend
applies the expanded property set (tap/drag/scroll/click/left-handed/send-events/
disable-while-typing/calibration/custom acceleration), scales each device's
`:scroll-factor`, and maps touch and tablet coordinates into a named output or the
focused window. Phase 5.3 (gestures and hot corners) landed in D335
(`docs/adr/0335-touchpad-swipe-actions-and-output-hot-corners.md`): a touchpad's
`:gestures` table maps three- and four-finger swipe directions to `:workspaces`,
`:overview` or `:none` (all `:none` remains the default and forwards to clients;
`:overview-spread` is refused by name until rattoon has a spread overview), and
`set-hot-corners` configures the four output corners with `:enabled`, `:delay-ms` and an
`:action` function or form, suppressed by fullscreen focused windows, exclusive-keyboard
layers (unless the overview is open), grabs and lock. Phase 5.4 (focus and cursor)
landed in D336
(`docs/adr/0336-focus-modes-hover-raise-scroll-limit-and-cursor-warping.md`):
`set-pointer` gained `:focus-mode` (`:off`/`:sloppy`/`:always`, with
`:focus-follows-mouse` kept compatible), `:follows-mouse-max-scroll`, `:hover-raises`,
`:hover-raise-delay-ms` and `:refocus-raises`; `set-cursor` gained `:follows-focus` and
`:warp-on-open` over the new framework `cf:warp-pointer` seam. Phase 5.5 (session input
policy) landed in D337
(`docs/adr/0337-session-input-policy-primary-selection-drags-and-tiled-edge-resize.md`):
`set-input` owns `:middle-click-paste` (gated at the display global and seat),
`:client-window-drag`, `:window-drag-toggle`, `:mod-right-double-click`,
`:tiled-edge-resize`, `:drag-edge-scroll` and `:x11-input-allow` (true refused by name
without an EIS/X11 backend). Phase 4.3's last gap landed in D338
(`docs/adr/0338-window-rule-effect-keys-backdrop-border-and-window.md`): window rules
accept `:window-effect`, `:backdrop-effect`, `:border-effect` and
`:border-effect-unfocused`, naming effects from the existing `DEFINE-EFFECT` registry,
with the scene and renderer seam extending effects to client content, the rounded
backdrop (and popups) and the border rings. Phase 6's binding table form and policy
integration landed in D339
(`docs/adr/0339-binding-table-form-unbind-release-repeat-cooldown-and-policy-flags.md`):
`define-key` accepts a table-form plist with `:action`, `:release`, `:repeat`,
`:cooldown-ms`, `:allow-when-locked` and `:allow-when-inhibited`, and `:unbind` on its
own removes a chord (restored on a later reload if it was inherited); the framework key
path gains release arming, a reactor repeat timer using the seat's repeat rate/delay,
per-phase cooldowns, and lock/inhibit policy flags. Phase 6.2 (submaps, mouse/wheel
chords, modifier-only chords and layout-aware ASCII fallback) is implemented and
verified in D344
(`docs/adr/0344-submaps-extra-chord-kinds-and-layout-aware-ascii-fallback.md`).
Phase 7.1 (named scratchpads: named pads, options, per-output visibility and restore
metadata) is implemented and verified in D345
(`docs/adr/0345-named-scratchpads-with-options-per-output-visibility-and-restore-metadata.md`).
The Phase 0 `Mod` alias decision is settled as no alias (explicit chords
such as `Super+...`). The Phase 0 gap-class decision is settled (2026-12-31): classes
(a) config-only and (b) small new policy have standing approval and proceed in plan
order, while class (c) large subsystems are in scope across Phases 6–9 and start only
on explicit user approval.

Sources read:

- Umbriel docs at <https://docs.noctalia.dev/umbriel/>: configuration, getting-started,
  outputs, input, pointer-and-focus, keybinds, appearance, title-bars, animation, effects,
  display-features, layout and the four layout pages, window-rules and its three subpages,
  layer-rules, scratchpads, workspaces and its subpages, spread-overview, security,
  streaming, xwayland, actions, troubleshooting.
- rattoon configuration surface: `rattoon/src/config.lisp`,
  `rattoon/src/config-support.lisp`, the setters in `compositor.lisp`, `decoration.lisp`,
  `animation.lisp`, `layout.lisp`, `workspace.lisp`, `groups.lisp`, `session.lisp`,
  `pointer.lisp`, `cursor.lisp`, `lock.lisp`, `xwayland.lisp`, `drag.lisp`, `spawn.lisp`,
  `rattoon/config/init.lisp`, and `docs/config-and-control.md` §5.

A note on shape: Umbriel is TOML with a fixed schema, includes, runtime overrides and a
schema-inspection command. rattoon is Lisp (D11, D14, D141): the configuration is calls to
setters and `define-key`, with no schema and no TOML reader. The plan therefore maps each
Umbriel option onto the existing rattoon setter that owns that part of the compositor,
and extends the setter rather than inventing a schema. Options whose behaviour does not
exist in rattoon are flagged as feature work, not as a missing keyword.

Rat-toon's current config surface (for reference):

- `configure-output` `:mode :scale :position :enabled :focus-at-startup :vrr :tearing
  :direct-scanout` (D296, D297; mode accepts `WxH[@HZ]`, `(W H)` or
  `:highest-refresh`/`:highest-resolution`; `:adaptive-sync t|nil` remains an alias for
  `:vrr :always`/`:disabled`); `add-virtual-output` / `remove-virtual-output`;
  `set-output-geometry` (`:x :y :width :height :scale :refresh`).
- `set-keyboard` `:rules :model :layout :variant :options :repeat-rate :repeat-delay
  :numlock-toggle :track-layout` (D333; `:numlock-toggle` defaults NIL unlike Umbriel).
- `set-pointer` `:accel-speed :accel-profile :natural-scroll :focus-follows-mouse
  :focus-mode :focus-delay :follows-mouse-max-scroll :hover-raises
  :hover-raise-delay-ms :refocus-raises`; `set-drag-modifier`.
- `set-input` `:middle-click-paste :client-window-drag :window-drag-toggle
  :mod-right-double-click :tiled-edge-resize :drag-edge-scroll :x11-input-allow` (D337).
- `set-cursor` `:size :theme :hardware-cursor :hide-when-typing :hide-timeout
  :hide-on-touch :follows-focus :warp-on-open`.
- `set-decoration` `:border-width :outer-border-width :outer-border-colour :radius
  :corner-shape :border-active :border-inactive :blur :drag-opacity :opaque-fullscreen
  :shadow-enabled :shadow-blur :shadow-colour :shadow-x :shadow-y
  :background-active :background-inactive :bar :bar-height :bar-font
  :title-colour-active :title-colour-inactive :title-align :button-position :buttons
  (:minimize :maximize :close) :button-size :button-gap :button-padding
  :button-corner-radius :button-glyph (:always :hover :never) :button-glyph-size
  :button-glyph-stroke :button-background :title-bar-close :title-bar-close-glyph
  :title-bar-close-glyph-hover :title-bar-maximize :title-bar-maximize-glyph
  :title-bar-maximize-glyph-hover :title-bar-minimize :title-bar-minimize-glyph
  :title-bar-minimize-glyph-hover :title-format :tab-max-width :tab-gap
  :tab-bar-padding :tab-bar-corner-radius :max-tabs :overflow :visible
  :hide-when-single :bar-position (:top :bottom :left :right) :attach :gap
  :tab-bar-background :tab-bar-text :tab-bar-active :tab-bar-active-text
  :tab-bar-active-unfocused :tab-bar-active-unfocused-text :tab-bar-gap :client-side
  :prefer-no-csd.
- `set-colors` `:background :text-primary :text-muted :accent-primary
  :accent-secondary :warning :error :insert-hint :backdrop :shadow
  :border-focused :border-unfocused :border-outer
  :overview-background-tint :overview-workspace-background :overview-badge
  :overview-frame :title-bar-background :title-bar-background-unfocused
  :title-bar-text :title-bar-text-unfocused :title-bar-close :title-bar-close-glyph
  :title-bar-close-glyph-hover :title-bar-maximize :title-bar-maximize-glyph
  :title-bar-maximize-glyph-hover :title-bar-minimize :title-bar-minimize-glyph
  :title-bar-minimize-glyph-hover :tab-bar-background :tab-bar-text :tab-bar-active
  :tab-bar-active-text :tab-bar-active-unfocused :tab-bar-active-unfocused-text
  :tab-bar-gap (D309, D316).
- `set-default-layout`, `set-workspace-layout`, `define-workspace` (`:number :output
  :type :persistent :layout :tabs`), `set-gaps` (`:width :margin`); layout options:
  master `:master-count :master-ratio :position :new-on-top :new-becomes-master`;
  dwindle `:preserve-split :new-toward-cursor`; scrolling `:column-width
  :extent-presets :default-extent` (alias `:default-extent-fraction`)
  `:center-underfull-strip :center-focused :center-on-overview-select :scroll-step`;
  stacking `:step`; monocle `:margin`; dwindle/floating `:gaps :margin`; session-wide
  keys on `set-default-layout`: `:new-exits-fullscreen :client-maximize :struts`; plus
  `:tabbed` alias and the `scroll-layout` command. Six layouts: master/master-stack,
  scrolling, dwindle, monocle, stacking, floating.
- `set-tabs` `:default-display (:normal :tabbed) :new-tab-position (:end :after-active)
  :wrap-focus :scroll-switches-tabs :middle-click-closes` (D314).
- `add-window-rule` `:app-id :title :match :output :workspace :float :size
  :reapply :decoration :layout :opacity :block-capture :allow-shortcuts-inhibit
  :confine-pointer :focus-on-activate :tearing :vrr :windowed-fullscreen
  :touchpad-scroll-factor :background-render :window-effect :backdrop-effect
  :border-effect :border-effect-unfocused` plus layout options (`:hdr` refused by name);
  first match wins.
- `add-layer-rule` `:namespace :match :layer :output :exclusive :hide :dim-behind
  :blur :blur-popups :blur-ignore-alpha :blur-optimized :block-capture`; first match
  wins (D322).
- `set-animations` (all event tables, curves, drag physics, custom effects),
  `define-curve`, `define-effect`.
- `set-idle-policy` `:timeout :blank :blank-colour :lock-command` (D357).
- `set-xwayland` `:enabled :command` (xwayland-satellite).
- `set-environment-variables`; `define-key` (keyboard chord + Lisp body, or table form
  `:action :release :repeat :cooldown-ms :allow-when-locked :allow-when-inhibited` and
  `:unbind`, D339); `add-hook`; `load-plugin`; startup hook.

---

## 1. Gap matrix

Legend: **yes** = rattoon has an equivalent; **partial** = same idea under a different
name/smaller scope; **no** = missing; **feature** = the option would configure behaviour
rattoon does not have yet.

### 1.1 General, session and environment

| Umbriel option | rattoon | Gap |
|---|---|---|
| `[include] files` / `optional.files` | Lisp `load`; config file is evaluated | No dedicated include; not needed (Lisp already composes). Optional watched includes could be a small helper if wanted. |
| runtime overrides (`config set/get/unset`, `--overrides`) | eval channel / REPL | Deliberate non-goal (no schema/TOML); do not port. |
| `config validate` / `config schema` | `--check-config` checker | Schema command is a non-goal; validation coverage can grow with each setter. |
| `general.autostart` | `*startup-hook*` + `spawn` | yes (different idiom). |
| `general.mod_key` | literal chords; shipped `*prefix*` recipe | partial; no setter/alias for `Mod`. |
| `general.xwayland` | `set-xwayland :enabled` | yes. |
| `general.xwayland_native_resolution` | `set-xwayland :native-resolution` (D355) | partial: xwayland-satellite always shows physical resolution, so true is accepted and false is refused by name; logical resolution needs built-in Xwayland semantics. |
| `general.xwayland_xsettings` | `set-xwayland :xsettings` (D355) | partial: the satellite always owns XSETTINGS, so true is accepted and false is refused by name. |
| `general.xwayland_primary_output` | `set-xwayland :primary-output` (D355) | partial: NIL/empty (unmanaged) is accepted; a named output is refused by name because the satellite chooses the RandR primary from the focused X11 window. |
| `general.nvidia_sync_workaround` | `set-session :nvidia-sync-workaround` (D355) | partial: true (rattoon's GPU renderer always waits with glFinish before scanout) is accepted; false is refused by name until an explicit-sync renderer fence exists. |
| `general.show_cheatsheet` | no cheatsheet | feature. |
| `general.focus_on_activate` | `set-session :focus-on-activate` (D357) plus window rule `:focus-on-activate` (D327) | yes; the session default is true (unlike Umbriel's false, preserving previous behaviour) and a rule's explicit key still wins. |
| `general.attach_modal_dialogs` | `set-session :attach-modal-dialogs` (D357) plus window rule `:attach-to-parent` (D319, D321) | yes; default nil preserves previous behaviour, attaches parented toplevels to the parent's workspace and later moves, and a rule's explicit key wins; rattoon has no xdg-dialog modal hint so any parented toplevel counts. |
| `[drm] ignored_devices`, `ignored_pci_addresses` | backend/session seam `vt:choose-cards :excluded-devices/:excluded-pci-addresses` and `start` keywords (D355) | partial: card selection can exclude by path or PCI address, but no configuration setter yet because the configuration file is evaluated after the VT session's cards are chosen; exposing them needs an early-configuration path. |
| `[environment] NAME = value` | `set-environment-variables` | yes. |
| `[events] lid_close`, `lid_open` | `set-events :lid-close/:lid-open` (D359) | yes; commands are strings split on whitespace or word lists, run through `spawn` for the logind `LidClosed` state found at monitor open and on each change (logind combines all lid switches), with both omitted keys reset to NIL and a reload clearing them. |
| `[screencast] disable_dynamic_confirmation` | no screencast actions | feature. |
| `[screenshot]` (region modifier/border/dim/hints/freeze/confirm/path/save/copy) | no built-in screenshot actions | feature. |
| `[global_shortcuts."app"]` overrides | no global-shortcut manager | feature. |
| `[scratchpad]` (name, spawn_when_empty, hide_when_empty, proportional_size, modal, sticky) | `define-scratchpad` with `:spawn-when-empty`, `:hide-when-empty`, `:proportional-size`, `:modal`, `:sticky`; implicit `default` pad kept, `:spawn-when-empty` runs on empty toggle and captures the launch; per-output visibility and restore metadata | yes through D345 (named pads; `:default-scratchpad` rule placement and Umbriel's launch-token capture are still not implemented) |
| idle inhibition | behaviour only | no config option needed. |

### 1.2 Outputs

| Umbriel option | rattoon | Gap |
|---|---|---|
| `enabled` | `:enabled` (D296; rendering-only, keeps workspaces/windows) | yes |
| `focus_at_startup` | `:focus-at-startup` (D296; once at startup, not reload) | yes |
| `mode` (WIDTHxHEIGHT@HZ, `highest_refresh`, `highest_resolution`) | `:mode "WxH"`, `"WxH@HZ"`, `(W H)`, `:highest-refresh`, `:highest-resolution` (D296) | partial: keywords need VT connector modes; `wl_output.mode` refresh still reports 60 Hz |
| `position [x,y]` | `:position '(x y)` (D296; explicit wins over auto left-to-right) | yes |
| `scale` | `:scale` (integer, rational, float, string) | yes |
| `transform` (normal/90/180/270/flipped-*) | refused by `configure-output` (D296); framework records/reports but does not rotate pixels (D282) | deferred until rotation rendering/input mapping |
| `vrr` (disabled/always/fullscreen/fullscreen_any) | `:vrr :disabled/:always/:fullscreen/:fullscreen-any` (D297; `:adaptive-sync` bool alias; `:fullscreen` = shown workspace, `:fullscreen-any` = any workspace on the output) | yes |
| `tearing` | `:tearing` bool (D297; default true preserving rattoon behaviour; gates the client's async request) | yes |
| `direct_scanout` | `:direct-scanout` bool (D297; default true; VT scanout gate refuses with `:disabled`) | yes |
| `hdr`, `sdr_white`, `sdr_transfer`, `color_profile`, `sdr_gamut`, `bit_depth` | — | no; colour/HDR pipeline feature |
| `workspaces` (dynamic / int / string array / global) | built-in dynamic default workspace plus output-owned `DEFINE-WORKSPACE` declarations (D340, D342) | partial: dynamic default and per-output declarations; no single `dynamic` vs array/global mode enum |
| `min_workspaces` | removed in D342 in favour of declared workspaces; dynamic outputs keep at least one workspace and the ahead workspace | no |
| `cyclic_workspaces` | `configure-output :cyclic-workspaces` (explicit clamp or wrap; legacy default wraps fixed and grows dynamic) | yes (D315) |
| `workspace_axis` (vertical/horizontal) | `configure-output :workspace-axis` orders overview tiles | yes (D315) |
| `layout.mode` (output-wide default) | `configure-output :default-layout` names the output's default layout; `set-default-layout` is session-wide; `set-workspace-layout` and `define-workspace :layout` win per workspace (D342, D343) | yes (D343) |
| `layout.scrolling.default_extent_fraction` | scrolling `:default-extent`/`:default-extent-fraction` in a workspace layout spec or an output `:default-layout` list (D312, D343) | yes for per-layout and per-output defaults; extent range reaches four viewports (D321) |
| `screen_effect`, `screen_cast_effect` | no screen effects | feature |

### 1.3 Input devices, pointer, focus, cursor

| Umbriel option | rattoon | Gap |
|---|---|---|
| `input.keyboard.layout/variant/options/model/repeat_rate/repeat_delay` | `set-keyboard` | yes (`:repeat-rate`, `:repeat-delay`) |
| `input.keyboard.numlock_toggle` | `set-keyboard :numlock-toggle` | yes (D333; default NIL unlike Umbriel's true, lock keys survive reloads/hotplug) |
| `input.keyboard.track_layout` (`global`/`window`) | `set-keyboard :track-layout` | yes (D333; `:global`/`:window`, reload clears remembered layouts; no layout-next/set commands yet) |
| `input.touchpad.*` (`enabled`, `tap`, `tap_and_drag`, `drag_lock`, `natural_scroll`, `left_handed`, `accel_profile`, `sensitivity`, `scroll_factor`, `disable_while_typing`, `disable_on_external_mouse`, `scroll_method`, `click_method`, `tap_button_map`) | `set-pointer :touchpad '(...)` (D334) | yes; `:sensitivity` aliases `:accel-speed`, `:drag-lock` is `:off`/`:timeout`/`:sticky`, `:scroll-factor` takes a number or `:horizontal`/`:vertical` plist, and an omitted `:tap` keeps libinput's default (taps enabled when supported) |
| `input.touchpad.gestures.three_finger/four_finger` (up/down/left/right -> workspaces/overview/overview_spread/none) | `set-pointer :touchpad '(:gestures ...)` (D335) | yes for `:workspaces`, `:overview` and `:none`; `:overview-spread` is refused by name until a spread overview exists, all-`:none` is the default and forwards to clients (unlike Umbriel's presets), and a swipe runs once on release rather than continuously following the fingers |
| `input.mouse` (`natural_scroll`, `left_handed`, `accel_profile`, `sensitivity`, `scroll_factor`, `scroll_button`, `scroll_button_lock`, custom accel curve) | `set-pointer :mouse '(...)` (D334) | yes; custom curves are `(:custom STEP P0 ...)` or `"custom STEP P0 ..."`, `:scroll-button` accepts `:mouse-left`/`:mouse-right`/`:mouse-middle`/`:mouse-back`/`:mouse-forward` or `"MouseLeft"` spellings, and naming a scroll button selects on-button-down scrolling |
| `input.tablet` (`enabled`, `map_to_output`, `map_to_focused_output`, `map_to_focused_window`, `left_handed`, `calibration_matrix`) | `set-pointer :tablet '(...)` (D334) | yes; focused-window > focused-output > named-output precedence, tablet coordinates converted to the focused surface's coordinates |
| `input.touch` (`enabled`, `map_to_output`) | `set-pointer :touch '(...)` (D334) | yes; touch coordinates project into the named output's rectangle before the scene hit test |
| `[[input.device]]` per-device overrides | `set-pointer :devices '((:name "..." ...))` (D334) | yes for pointer, tablet and touch keys plus `:enabled`, keyed by exact libinput device name with duplicate names refused; per-device keyboard layouts are not implemented because the seat has one keymap |
| `input.middle_click_paste` | `set-input :middle-click-paste` (D337) | yes; default T here unlike Umbriel's false, and NIL removes the primary-selection manager and gates the seat so existing clients receive no offers |
| `input.x11_input_allow` | `set-input :x11-input-allow` (D337) | refused by name when true: rattoon has no EIS/X11 desktop input backend; `nil` is accepted as the default |
| `input.client_window_drag` | `set-input :client-window-drag` (D337) | yes; NIL refuses an application's move request (tiled windows are already refused) |
| `input.window_drag_toggle` (`none`/`floating`/`pinned`) | `set-input :window-drag-toggle` (D337) | yes for drags rattoon has (floating move drag and application move grab); `:floating` can drop a floating window tiled but rattoon has no tiled move drag to produce the reverse |
| `input.mod_right_double_click` (`none`/`maximize`) | `set-input :mod-right-double-click` (D337) | yes; Mod+right also resizes floating/tiled windows (nearest edge or boundary), the first click waits 8 px before resizing when `:maximize` is on |
| `input.tiled_edge_resize` | `set-input :tiled-edge-resize` (D337) | partial: modifier-free boundary drag and double-click equalise for frame/master/column boundaries; no scrolling stretch-to-edge maximized special case and edges without a layout boundary do nothing |
| `input.focus.follows_mouse` (`off`/`sloppy`/`always`) | `set-pointer :focus-mode` / `:focus-follows-mouse` (D336) | yes; boolean stays compatible (`t` = `:sloppy`), `:always` refocuses under a still pointer when layout settles |
| `input.focus.follows_mouse_max_scroll` | `set-pointer :follows-mouse-max-scroll` (D336) | yes; nil no limit, 0.0 only fully visible columns |
| `input.focus.hover_raises`, `hover_raise_delay_ms`, `refocus_raises` | `set-pointer :hover-raises :hover-raise-delay-ms :refocus-raises` (D336) | yes; hover/refocus raising default NIL here (focus-only previous behaviour) unlike Umbriel's true |
| `input.cursor.theme`, `size` | `set-cursor` | yes |
| `input.cursor.hardware_cursor` | `set-cursor :hardware-cursor` (D324; nil hides the plane and the scene paints the pointer) | yes |
| `input.cursor.follows_focus` | `set-cursor :follows-focus` (D336) | yes; framework `cf:warp-pointer` seam, not pointer-driven focus/gestures/open/close replacement |
| `input.cursor.warp_on_open` | `set-cursor :warp-on-open` (D336) | yes; not unfocused windows, attached dialogs or windows opened while a button is held |
| `input.cursor.hide_when_typing` | `set-cursor :hide-when-typing` (D324; hides until pointer use) | yes |
| `input.cursor.hide_timeout_ms` | `set-cursor :hide-timeout` (D324; seconds on the idle clock's one-second tick) | yes; naming/unit differs |
| `input.cursor.hide_on_touch` | `set-cursor :hide-on-touch` (D324; hides until pointer use) | yes |
| `input.drag_edge_scroll` (`enabled`, `trigger_zone`, `delay_ms`, `max_speed`) | `set-input :drag-edge-scroll` (D337) | partial: linear edge speed for scrolling layouts during a grab or data drag; default disabled here unlike Umbriel's true; no overview card edge scroll, wheel pause or quadratic overview speed-up |
| `[hot_corners.<corner>]` (`enabled`, `delay_ms`, `action`) | `set-hot-corners` (D335) | yes for `:top-left`, `:top-right`, `:bottom-left`, `:bottom-right` with `:enabled`, `:delay-ms` and an `:action` function or quoted Lisp form; eight-pixel corner zones, delay 0 fires immediately, and the fullscreen/exclusive-layer/overview suppression rules follow Umbriel |

### 1.4 Appearance, chrome and colours

| Umbriel option | rattoon | Gap |
|---|---|---|
| `appearance.prefer_no_csd` | `set-decoration :prefer-no-csd t` answers server-side; `:client-side t` keeps precedence (D298; default agrees with client, unlike Umbriel's true) | yes |
| `appearance.border_width` | `:border-width` | yes |
| `appearance.outer_border_width` | `:outer-border-width :outer-border-colour` | yes (D302; default width 0 preserves single-border picture) |
| `appearance.corner_radius` | `:radius` | yes |
| `appearance.corner_shape` (`smooth`/`circular`) | `:corner-shape :smooth`/`:circular` on `set-decoration`, rules and decoration nodes; both renderers | yes (D303; default `:circular`, unlike Umbriel's `smooth`) |
| `appearance.drag_opacity` | `:drag-opacity` on move grabs (D298; default 1.0, resize drags not faded) | yes |
| `appearance.opaque_fullscreen` | `:opaque-fullscreen` on `set-decoration`; fullscreen frames fill the usable area without chrome, with or without an opaque backdrop | yes (D304; default `nil`, unlike Umbriel's `true`) |
| `appearance.blur.*` (`enabled`, `client_requests`, `optimized`, `passes`, `radius`, `noise`, `brightness`, `contrast`, `saturation`) | `set-blur` owns all nine keys; `set-decoration :blur` remains the per-frame override, the renderer repeats the kernel and applies noise/brightness/contrast/saturation, and `ext_background_effect_v1` exposes client-requested blur regions gated by `:enabled` and `:client-requests` (D299, D317) | yes; `:optimized` is stored and forwarded, but the current single-scene renderer takes the live backdrop path for both values |
| `appearance.shadow.*` (`enabled`, `softness`, `offset_x`, `offset_y`) | `:shadow-enabled :shadow-blur` (`:shadow-softness`) `:shadow-colour :shadow-x :shadow-y` | yes (D301; defaults preserve rattoon's no-shadow-until-blur) |
| `appearance.title_bar.mode` (`off`/`negotiated`/`on`/`forced`) | `:bar` `:auto` (`:on`), `:negotiated`, `:always` (`:forced`), `:never` (`:off`) | yes (D301) |
| `appearance.title_bar.height/font` | `:bar-height :bar-font` | yes |
| `appearance.title_bar.title_align` | `:title-align` (`:left`/`:center`/`:right`, also applied to tab titles) | yes (D301; default `:left`, unlike Umbriel's tab-bar center) |
| `appearance.title_bar.button_position`, `buttons`, `button_size`, `button_gap`, `button_padding`, `button_corner_radius`, `button_glyph`, `button_glyph_size`, `button_glyph_stroke`, `button_background` | `:button-position` (`:left`/`:right`), `:buttons` (`:minimize`/`:maximize`/`:close` from title outward), `:button-size :button-gap :button-padding :button-corner-radius :button-glyph` (`:always`/`:hover`/`:never`), `:button-glyph-size :button-glyph-stroke :button-background` on `set-decoration` and rules; drawn, hover-tested and clickable on single-client horizontal bars (D316) | yes; `:buttons` defaults NIL (buttonless bar) where Umbriel defaults to all three, and side bars draw no window buttons |
| `colors.title_bar.*` (background/text/close/maximize/minimize + glyph/hover) | active/inactive background and title colours plus `set-colors :title-bar-close :title-bar-close-glyph :title-bar-close-glyph-hover :title-bar-maximize :title-bar-maximize-glyph :title-bar-maximize-glyph-hover :title-bar-minimize :title-bar-minimize-glyph :title-bar-minimize-glyph-hover` (D316) | yes |
| `appearance.tab_bar.*` (`position`, `attach`, `height`, `font`, `padding`, `tab_gap`, `gap`, `corner_radius`, `title_format`, `title_align`, `visible`, `hide_when_single`, `max_tabs`, `overflow`) | `:bar-position` (top/bottom/left/right), `:bar-height`, `:bar-font`, `:tab-max-width`, `:tab-gap`, `:tab-bar-padding`, `:tab-bar-corner-radius`, `:title-align`, `:title-format`, `:visible`, `:hide-when-single`, `:max-tabs`, `:overflow`, `:attach`, `:gap` (D301, D305, D306, D307, D308); tab-bar colours | yes |
| `colors.tab_bar.*` | `:tab-bar-background`, `:tab-bar-text`, `:tab-bar-active`, `:tab-bar-active-text`, `:tab-bar-active-unfocused`, `:tab-bar-active-unfocused-text`, `:tab-bar-gap` (D307); `set-colors` tab-bar defaults (D309) | partial; urgent colours refused until rattoon tracks urgency for hidden tabs |
| `colors` top-level (`background`, `text_primary`, `text_muted`, `accent_primary`, `accent_secondary`, `warning`, `error`, `insert_hint`, `backdrop`, `shadow`) | `set-colors` (`:background :text-primary :text-muted :accent-primary :accent-secondary :warning :error :insert-hint :backdrop :shadow`) (D309) | yes; background and accents are stored for panels rattoon does not draw yet, the rest wire decoration/overview/backdrop defaults |
| `colors.border` (`focused`, `unfocused`, `outer`) | `:border-active`, `:border-inactive`, `:outer-border-colour`; `set-colors` `:border-focused :border-unfocused :border-outer` (D309) | yes (D302 for outer, D309 palette) |
| `colors.overview` (`background_tint`, `workspace_background`, `badge`) | `set-colors` `:overview-background-tint :overview-workspace-background :overview-badge` plus rattoon's `:overview-frame` (D309) | yes |

### 1.5 Layouts, tabs, workspaces

| Umbriel option | rattoon | Gap |
|---|---|---|
| `layout.mode` | `configure-output :default-layout` per output, `set-default-layout` session-wide | yes (D343) |
| `layout.gap` | `set-gaps :width` (+ `:margin` extra) | yes, naming differs |
| `layout.extent_presets` | scrolling `:extent-presets` | yes |
| `layout.new_exits_fullscreen` | `set-default-layout :new-exits-fullscreen` (`:tiled`/`:floating`/`:all`) | yes; `:pinned` arrival policy refused |
| `layout.client_maximize` (`column`/`edges`) | `:client-maximize` on `set-default-layout` (`:column`/`:edges`) | yes; edges fills usable area without struts/gaps/borders |
| `layout.struts.left/right/top/bottom` | `:struts` plist on `set-default-layout`, applied inside layer-exclusive zones | yes |
| `layout.scrolling.default_extent_fraction` | `:default-extent`/`:default-extent-fraction` (fraction) on a layout spec or in `configure-output :default-layout` | yes (D343; range through four viewports in D321) |
| `layout.scrolling.center_underfull_strip` | scrolling `:center-underfull-strip` | yes (D312) |
| `layout.scrolling.center_focused` (`never`/`always`/`on_overflow`) | scrolling `:center-focused` | yes (D312) |
| `layout.scrolling.center_on_overview_select` | scrolling `:center-on-overview-select` | yes (D313) |
| `layout.scrolling.scroll_step` | scrolling `:scroll-step` + `scroll-layout` command | yes (D313) |
| `layout.dwindle.preserve_split` | dwindle `:preserve-split` | yes (D312) |
| `layout.dwindle.new_toward_cursor` | dwindle `:new-toward-cursor` | yes (D312) |
| `layout.master.position` (`left`/`right`/`center`) | master `:position` | yes (D312) |
| `layout.master.default_width_fraction` | `:master-ratio` | yes |
| `layout.master.new_on_top` | master `:new-on-top` | yes (D312) |
| `layout.master.new_becomes_master` | master `:new-becomes-master` | yes (D312) |
| `layout.stacking.drop_zones`, `drop_zone_actions` | rattoon stacking is an ion3 pile, no drop zones | feature |
| `layout.tabs.default_display`, `new_tab_position`, `wrap_focus`, `scroll_switches_tabs`, `middle_click_closes` | `set-tabs` (`:default-display`, `:new-tab-position`, `:wrap-focus`, `:scroll-switches-tabs`, `:middle-click-closes`) | yes (D314); per-workspace overrides deferred, `:scroll-switches-tabs` default NIL vs Umbriel true |
| `[workspaces] back_and_forth`, `empty_above`, `skip_empty`, `cross_output_switch` | `set-workspaces` (`:back-and-forth`, `:empty-above`, `:skip-empty`, `:cross-output-switch`) | yes (D315) |
| `[[workspace]] name`, `home_output`, `persistent`, `order`, `index`, `output`, per-workspace `layout.*` | `define-workspace` (`:name`/`:number`, `:output`, `:type`, `:persistent`, `:layout` options, `:tabs`) and `set-workspace-layout` (D315, D342) | yes for declarations with layout and tab overrides; names/numbers order workspaces instead of a separate `order`, no positional `index` rule, and output ownership is per workspace rather than a home mapping |
| per-output `cyclic_workspaces`, `min_workspaces`, `workspace_axis` | `configure-output :cyclic-workspaces` and `:workspace-axis`; `:min-workspaces` removed in D342 | partial: no `min_workspaces` floor; declare persistent workspaces instead |

### 1.6 Window rules and layer rules

| Umbriel option | rattoon | Gap |
|---|---|---|
| `match.*` regex/arrays (`app_id`, `title`, `xdg_tag`, `content_type`, `is_dialog`, `at_startup`, `output`, `workspace`, `layout`, `is_focused`, `is_floating`, `is_fullscreen`, `is_maximized`, `is_maximized_to_edges`, `is_pinned`, `is_scratchpad`, `is_alone`, `is_only_window`, `is_cast_target`) | `:app-id`/`:title` strings/arrays/`(:regex ...)` and `:match` selectors for all the rest; live state selectors re-resolve on settle; `:is-pinned` and `:is-cast-target` read live state (cast target via the tracking seam; no window-capture protocol producer yet) | yes through D319/D321; `:is-only-window` excludes pinned and scratchpad windows |
| placement: `default_output`, `default_workspace`, `default_scratchpad`, `default_floating`, `default_floating_size` (fractions), `default_floating_size_px`, `default_position` + anchors, `default_scrolling_extent`, `_px`, `default_scrolling_column`, `_order`, `default_column_display`, `default_fullscreen`, `default_maximize`, `default_maximize_to_edges`, `default_focused`, `default_pinned`, `attach_to_parent` | `:output :workspace :float :size :size-fraction :position :scrolling-* :column-display :fullscreen :maximize :maximize-to-edges :focused :pinned :attach-to-parent :reapply :layout` | partial/yes (D319, D321); named scratchpads exist in D345 but no `:default-scratchpad` rule placement key yet; modal/Xwayland attachment still not distinguished, scrolling extent accepts 0.1..4 in the scrolling layout |
| appearance: `opacity` | `:opacity` | yes |
| appearance: `blur`, `blur_popups`, `blur_client_requests`, `blur_ignore_alpha`, `blur_optimized`, `dim_behind`, border/corner/shadow/title-bar keys, `backdrop_effect`, `border_effect`, `window_effect`, `border_effect_unfocused` | `:opacity`; `:decoration` plist covers border/outer border/radius/corner shape/shadow/colours/blur radius/title-bar/tab-bar/button overrides; top-level `:blur`, `:blur-popups`, `:blur-client-requests`, `:blur-ignore-alpha` (0..1, default 0), `:blur-optimized`, `:dim-behind` (D320, D321); `:window-effect`, `:backdrop-effect`, `:border-effect`, `:border-effect-unfocused` name a `DEFINE-EFFECT` preset or `:off`/`nil` (D338) | yes; effect keys use rattoon's named UV-warp registry (no presets/pools/multipass/audio/screen/cursor effects); `:blur-ignore-alpha` default 0 vs Umbriel 0.4 |
| behaviour: `confine_pointer`, `allow_shortcuts_inhibit`, `background_render`, `block_capture`, `focus_on_activate`, `windowed_fullscreen`, `touchpad_scroll_factor`, `vrr`, `tearing`, `hdr`, `block_move` | `:block-capture` leaves the window, its descendants and rattoon's frame chrome out of screencopy while visible (D323); `:allow-shortcuts-inhibit nil` makes the focused window's live inhibitor not suppress bindings (D325); `:confine-pointer t` keeps the pointer inside the focused window's frame while it was already inside (D326); `:focus-on-activate nil` refuses an application's activation request through the framework policy seam while a taskbar's activate still works (D327); `:tearing t/nil` requests or vetoes async presentation for the focused window through the framework presentation-hint seam while the output gate still applies (D328); `:vrr :disabled/:always/:fullscreen` overrides the output's VRR policy while the focused window is on it, with `:fullscreen` following the window's own fullscreen state (D329); `:windowed-fullscreen t` keeps a client fullscreen request in the window's ordinary slot while placement `:fullscreen` stays real (D330); `:touchpad-scroll-factor` 0.1..10 multiplies touchpad axes for the matching window (D331); `:background-render t` keeps a hidden/covered window drawing while the xdg-shell v6 suspended state covers the default (D332); `:hdr` and `:block-move` have no config key (HDR waits on Phase 9 colour, block-move policy not implemented) | partial; all behaviour keys except `:hdr` (refused by name until Phase 9 HDR/colour) and `:block-move` (not in the original Phase 4.4 list; Umbriel's newer behaviour key, not implemented) |
| rule combination | first match wins; later rules never override | deliberate difference from Umbriel's accumulate/later-wins, settled in D319 |
| `[[layer_rule]] match.namespace` regex/array, `match.layer`, `match.at_startup` | `:namespace` exact/regex/array, `:match` plist with `:namespace`/`:layer`/`:output`/`:at-startup`; `:layer` top-level is the action override | yes (D322); rattoon keeps first-match-wins unlike Umbriel's accumulation |
| layer rule `dim_behind`, `blur`, `blur_popups`, `blur_ignore_alpha`, `blur_optimized`, `block_capture` | `:dim-behind`, `:blur`, `:blur-popups`, `:blur-ignore-alpha`, `:blur-optimized`, `:block-capture` (D322); `:match` with `:namespace` regex/array, `:layer`, `:output`, `:at-startup`; first-match-wins | yes except effect keys and corner radius (D322) |

### 1.7 Keybinds

| Umbriel option | rattoon | Gap |
|---|---|---|
| `[keybinds] "Chord" = "action"` | `(define-key "Chord" body)` | yes, different action language (Lisp) |
| `"unbind"` | `(define-key "Chord" :unbind)` | implemented in D339; inherited bindings restored on reload |
| table form: `action`, `release`, `repeat`, `allow_when_locked`, `allow_when_inhibited`, `cooldown_ms`, `submap` | table-form plist with `:action :release :repeat :cooldown-ms :allow-when-locked :allow-when-inhibited :submap` | implemented in D339 and D344; `:repeat` defaults NIL unlike Umbriel and is disabled for modifier-only, wheel and submap-transition bindings |
| submap `submap[name],Chord` and `submap <name>` / `submap reset` | `(submap "name")`, `(submap :reset)`, `submap[name],Chord`, table `:submap NAME\|:reset`; default-context literal `(submap :reset)` emergency exit | implemented in D344; stack push/pop, scoped unbind, reload resets to default context |
| modifier-only chords | `(define-key "Super" ...)` / `"Alt"` / `"Ctrl"` / `"Shift"` | implemented in D344 as clean modifier taps; no `:release`, no repeat, cancelled by other key/button/scroll |
| Mouse*/Wheel* chords, mouse/wheel bindings need a modifier | `MouseLeft/Right/Middle/Back/Forward`, `WheelUp/Down/Left/Right` (aliases for `Scroll*`) require a modifier; mouse release supported | implemented in D344; mouse chords precede switcher/grabs/policy, locked only with `:allow-when-locked` |
| layout-aware ASCII fallback across layouts | active layout symbol plus printable ASCII symbol from another configured layout when active is non-ASCII | implemented in D344; active ASCII symbol wins and no unconfigured layout is invented |
| `global_shortcuts` overrides | no | feature |

### 1.8 Animation, effects, overview, security

| Umbriel option | rattoon | Gap |
|---|---|---|
| `[animation] enabled`, `duration_ms`, `curve`; event tables (windows_in/out/minimize/move/resize/opacity, workspaces, overview, scratchpad, dialogs, border, dim_unfocused, layers); styles; scale; dim; blur; workspace_curve; drag physics tuning; custom animation effects | `set-animations`, `define-curve`, `define-effect` cover all of these | mostly yes; differences: seconds vs ms, named `[animation.beziers]/[animation.springs]` use `define-curve`, `scratchpad.blur_strength` missing |
| `[effects] border/window/screen/screen_cast/cursor`, `max_fps`, `in_capture`, `border_unfocused`; `effects.preset.<name>` (`kind`, `shader`, `palette`, `padding`, `speed`, `animated`, `overlay`, `light.*`, `radius`); `effects.pool` (`choose`, `selection`); per-rule effect keys; output `screen_effect`; runtime effect actions | only custom GLES2 effects for transitions via `define-effect` and `:effect` | **no**: border/window/backdrop/screen/cursor effects, presets/pools, capture/max_fps config are a feature |
| `[overview]` (`zoom`, `scroll_factor_horizontal`, `scroll_factor_vertical`, `background_blur`, `workspace_wallpaper`, `shortcuts`, `titles`, `close_buttons`, `shortcut_keys`, `right_button_pan`) | `set-overview` owns `:zoom` (preview scale cap 0.1..0.75, default fit), `:titles` and `:close-buttons` (D354) | partial: background blur, wallpaper mirroring, shortcut badges/keys and wheel/pan navigation are refused by name until those behaviours exist; the no-op NIL/1.0 values are accepted |
| `[overview.spread]` (`all_workspaces`, `all_outputs`, `workspace_strip`) | no spread overview | feature |
| `[overview.switcher]` (`style`, `mru`, `show_caption`, `show_count`, `show_app_icon`, `colorize_icons`, `show_all_outputs`, `current_workspace_only`) | `set-switcher` owns `:mru`, `:show-caption`, `:show-all-outputs` and `:current-workspace-only` (D354); the framework switcher reads the settings from `compositor-switcher-settings` and rattoon answers the active-workspace seam | partial: `:style` modes, `:show-count`, `:show-app-icon` and `:colorize-icons` are refused by name until those views and icons exist |
| `[[security_context_rule]]` `match.sandbox_engine`, `match.app_id`, `allow_globals` | `add-security-rule` / `define-security-rule` (`:sandbox-engine`, `:app-id`, `:allow-globals`) (D359) | yes; selectors are whole-value matchers (string exact, whole-value regex, or matcher array), rules are additive and cannot expose the manager global, grants apply on registry/bind so restart an app after changing them; the framework's baseline restricted allowlist hides compositor-wide authority including capture, layer shell, session lock, input-method/virtual input, data-control, output management and DRM leasing. |

---

## 2. Plan

Each slice is independently committable: source change, unit tests, ADR, and the
matching docs update (`docs/config-and-control.md` §5.1 setter table, `GLOSSARY.md`,
`rattoon-architecture.html` when the configuration description changes). Defaults must
preserve current rattoon behaviour when an option is omitted, even where Umbriel's
default differs; the docs should call out intentional differences.

Checkboxes below mark what is implemented and verified: a completed slice is checked,
and a partial slice leaves its own box unchecked while checking the sub-items that have
landed.

Conventions:

- Extend the setter that owns the area; do not add a configuration schema, TOML reader,
  runtime override store, or generic option registry (D11, D14, D222).
- Option names are keywords in rattoon style (`:left-handed`, `:tap-and-drag`,
  `:allow-when-locked`); nested tables are plists as `set-animations` already does.
- A new setting is reset in `begin-configuration` unless it is structure.
- Validation belongs in the setter and reaches `--check-config`; invalid values fail the
  load with a clear message, matching existing setters.
- Anything that changes a framework seam gets framework tests plus rattoon tests.
- Keep exports minimal; exported setters follow the existing `rattoon` / `rattoon.config`
  re-export pattern.

### Phase 0 — Scope decisions (partly settled; no blanket sign-off)

Decisions:

1. [x] **Gap classes.** Settled 2026-12-31. Phase 1.1 was taken as the first
   implementation slice on 2026-12-22 and Phase 1.2 as the second; both were chosen alone
   by the user before this decision.
   - **Classes, by new capability:** (a) config-only over existing behaviour — a setter
     or parser wired into existing behaviour; (b) small new policy — one small new
     policy or seam within an existing subsystem, delivered in one ADR; (c) large
     subsystem — a new subsystem, a new protocol/backend dependency, or a
     multi-subsystem model change (HDR/colour, effects, screenshots, global shortcuts,
     spread overview, cheatsheet).
   - **Approval:** classes (a) and (b) proceed in plan order under standing approval,
     without asking before each slice. Class (c) starts only on explicit user approval;
     once approved, no separate design gate is required beyond the slice's normal ADR.
   - **Scope:** Phases 6–9 are in scope. Phases 6–8 are worked in plan order under the
     (a)/(b) standing approval; Phase 9 remains class (c), with each subsystem requiring
     explicit approval.
2. [x] **Rule combination semantics.** Settled 2026-12-28: keep first-match-wins
   (rattoon's previous behaviour) and document the difference from Umbriel's
   accumulate/later-wins; add selectors without changing merge semantics; implemented
   in D319.
3. [x] **Workspace model.** Settled 2026-12-30: an output owns an ordered workspace
   inventory directly, each workspace with a number, name, type, layout and persistence;
   the old region/group mapping of D315 was replaced by the workspace redesign of D342
   (with D340 dynamic ahead creation and D341 empty-workspace switches).
4. [x] **`Mod` alias.** Settled 2026-12-30: no alias; chords remain explicit (for
   example `Super+...`), matching rattoon's existing syntax.

### Phase 1 — Output options (extend `configure-output`)

1. [x] **Output geometry and mode — DONE (D296, verified; ADR 0296).**
   - [x] `:enabled` toggles rendering only (framework `cf:output-enabled-p`, with a
     `rattoon-output` fallback slot). Disabled outputs keep workspaces and windows;
     `begin-configuration` re-enables them before a reload, so omitting `:enabled`
     restores the screen. Chosen over relocating windows like an unplug.
   - [x] `:position '(x y)` in logical coordinates. `relayout-outputs` honours configured
     positions and still places unpositioned outputs left to right.
   - [x] `:focus-at-startup t` moves the pointer to the first enabled matching output's
     centre once after the initial config load (`apply-startup-focus` in `session.lisp`);
     reload never calls it.
   - [x] `:mode` accepts `"WxH"`, `"WxH@HZ"`, `(W H)`, `:highest-refresh` and
     `:highest-resolution`. Keywords read advertised modes from the VT connector, choose
     by refresh-first or area-first, and turn the chosen physical mode into a layout size
     at the output's scale. Headless/nested/model outputs with no advertised modes keep
     their mode. Refresh is stored as a rational; `vt:set-vt-output-mode` gained `:refresh`
     and matches within one hertz; `set-output-geometry` gained `:refresh`; a successful
     VT mode records its millihertz on `cf:output-refresh`, and headless/nested records a
     requested refresh as metadata. `wl_output.mode` still reports 60 Hz.
   - [x] `:transform` is **refused** with an error rather than accepted and ignored: the
     framework records and reports a transform but does not rotate rendered pixels (D282).
     Rotation/input mapping is deferred to its own slice. Mapping for a future transform
     option: `:normal :90 :180 :270 :flipped :flipped-90 :flipped-180 :flipped-270`.
   - [x] Tests added: 7 in `wayland.test.rattoon` and 1 in `wayland.test.config`. Full suite
     at completion: 58 suites, 1668 tests, 0 failed, 0 skipped; rattoon: 342 tests;
     `check-loads` and `purity-check` green. No hardware/VT live walk.
   - [x] Implementation files: `rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
     `rattoon/src/config.lisp`, `rattoon/src/session.lisp`,
     `cl-compositor-framework/src/vt.lisp`; docs updated in `docs/config-and-control.md`,
     `docs/GLOSSARY.md`, `docs/rattoon-architecture.html`, `rattoon/config/init.lisp`.
2. [x] **Display features — DONE (D297, verified; ADR 0297).**
   - [x] `:vrr` accepts `:disabled` (default), `:always`, `:fullscreen` and
     `:fullscreen-any` (plus the string/underscore spelling); `:adaptive-sync t|nil`
     normalizes into `:vrr :always|:disabled` and `:vrr` wins when both are given.  The
     policy is evaluated through `output-vrr-enabled-p`: `:fullscreen` asks the workspace
     the output shows (same basis as `output-fullscreen-window-p`), `:fullscreen-any` asks
     every workspace on that output through `output-any-fullscreen-window-p`.
     `refresh-output-vrr-policy` re-evaluates configured outputs from config apply and the
     event advice for window map, workspace switch, fullscreen start/end and window
     removal; an output without `:vrr` keeps whatever the backend or output management
     set.
   - [x] `:tearing` and `:direct-scanout` booleans default to T (rattoon's existing behaviour,
     deliberately unlike Umbriel's `tearing = false` default).  The framework gains
     `cf:output-tearing-allowed-p` and `cf:output-direct-scanout-allowed-p`: the former
     gates `output-frame-tearing-p` on top of D260's every-drawn-surface-asks rule, the
     latter makes `vt-direct-scanout-decision` refuse with `:disabled`.  `:tearing NIL`
     therefore turns client async requests into synchronous frames, and `:direct-scanout
     NIL` composites on the VT path.  No fullscreen eligibility or window-rule override
     is added here (Phase 4); `:transform` remains refused.
   - [x] `begin-configuration` restores the tearing/direct-scanout gates to T and turns adaptive
     sync off for outputs whose previous file named `:vrr`, so a reload omitting the keys
     returns to defaults before reapplying the new file.
   - [x] Tests added: 3 in `wayland.test.rattoon`, 1 in `wayland.test.drm-modeset`, and gate
     assertions in `wayland.test.tearing-control` (still 8 tests).  Targeted run: 3
     suites, 536 tests, 0 failed, 0 skipped; config + output-management: 2 suites, 41
     tests, 0 failed, 0 skipped.  Full suite and load/purity checks recorded in ADR 0297.
     No hardware/VT gate was run for adaptive sync (skipped; metadata/fake-card tested
     only).
   - [x] Implementation files: `rattoon/src/config-support.lisp`,
     `rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/init.lisp`,
     `cl-compositor-framework/src/compositor.lisp`,
     `cl-compositor-framework/src/vt.lisp`, `cl-compositor-framework/src/package.lisp`;
     docs updated in `docs/config-and-control.md`, `docs/framework.md`,
     `docs/memory-and-rendering.md`, `docs/GLOSSARY.md`, `docs/rattoon-architecture.html`,
     `rattoon/config/init.lisp`.
3. [x] **Per-output layout defaults — DONE (D343, verified; ADR 0343).**
   - [x] `CONFIGURE-OUTPUT :default-layout` names the layout spec workspaces on that
     output start with, as a layout name or a list `(TYPE :option value ...)`; the list
     form carries the layout's options, including scrolling's `:default-extent-fraction`.
     `:default-layout NIL` clears it and a reload that omits it resets the output.  A
     workspace's own declaration layout, `SET-WORKSPACE-LAYOUT` or `SET-LAYOUT` is
     recorded as explicit and beats the output default, which beats the session's
     `SET-DEFAULT-LAYOUT`; call order among the defaults does not matter.  Remembered
     `SET-WORKSPACE-LAYOUT` specs also apply to a workspace of that name created later.
     Output defaults are remembered for hotplugged and returning outputs.
   - [x] Tests for precedence: workspace declaration/setter > output > session default,
     call-order independence, reload clearing, clearing by `:default-layout NIL`, output
     default application to existing/new workspaces and a hotplugged output with declared
     and undeclared layouts.  Targeted suites `config windows`: 2 suites, 144 tests,
     0 failed, 0 skipped; full-suite and check evidence are in ADR 0343.
   - [x] Implementation files: `rattoon/src/compositor.lisp`, `rattoon/src/layout.lisp`,
     `rattoon/src/workspace.lisp`, `rattoon/src/groups.lisp`, `rattoon/src/config.lisp`,
     `rattoon/src/package.lisp`; docs updated in `docs/config-and-control.md`,
     `docs/GLOSSARY.md`, `docs/rattoon-architecture.html`, `rattoon/config/init.lisp`,
     `docs/umbriel-config-plan.md`.

Deferred to Phase 8/9: HDR/colour keys, screen effects.

### Phase 2 — Appearance and colours (extend `set-decoration`, add colour setter)

1. [x] **Window chrome — DONE (D298 for `:drag-opacity` and `:prefer-no-csd`; D302 for `:outer-border-width`; D303 for `:corner-shape`; D304 for `:opaque-fullscreen`).**
   - [x] **`:drag-opacity` — DONE (D298, verified; ADR 0298).** A decoration value in
     `0..1` defaulting to 1 (preserving rattoon behaviour, unlike Umbriel's 0.75).
     Move grabs fade the frame's visual nodes to resting opacity times the factor:
     floating bar/modifier drags and client-requested `xdg_toplevel.move` grabs both;
     resize drags do not fade.  Release or cancellation restores the resting target;
     a focus opacity animation in flight is cancelled first.  Value is validated by
     `config-decoration-plist` for `set-decoration` and window-rule decoration plists.
   - [x] **`:prefer-no-csd` — DONE (D298, verified; ADR 0298).**
     `(set-decoration :prefer-no-csd t)` answers `server-side` to every decoration
     negotiation; default
     NIL keeps agreeing with each client's request.  `:client-side t` wins when both are
     set.  It is a session key, not a rule key, and `set-decoration` re-answers windows
     already on screen.  Reload clears it beside the existing `:client-side` reset.
   - [x] **`:outer-border-width` — DONE (D302, verified; ADR 0302).** `:outer-border-width`
     (non-negative integer, default 0) and `:outer-border-colour` (default `#2a2a2a`) draw
     a second ring outside the inner border, with the outer colour static across focus.
     Both rings are part of the client's inset (`decoration-total-border-width`), the bar
     spans inside both rings, the inner ring is inset and its radius reduced by the outer
     width, and the client clip radius subtracts both widths.  Both keys are rule-
     overridable via `:decoration` and reset on reload.  Tests added by D302: 1 in
     `wayland.test.config` and 2 in `wayland.test.rattoon`; targeted run 2 suites, 389
     tests, 0 failed, 0 skipped.  Full suite and load/purity/check-config evidence are in
     ADR 0302.
   - [x] **`:corner-shape` (`:smooth`/`:circular`) — DONE (D303, verified; ADR 0303).**
     `set-decoration` and a rule's `:decoration` plist accept `:corner-shape` as
     `:smooth` or `:circular` (strings too), defaulting to `:circular` so the previous
     picture is preserved.  The decoration shapes its background, both border rings, its
     shadow, its blur mask and the client's rounded clip; pixman masks, shadow masks and
     clip masks key on the shape, and the shared `cf.render:rounded-rect-distance` /
     `corner-shape-extent` geometry matches the GLES2 shaders' gradient-normalised Lp
     superellipse.  Full-radius corners stay circles either way.  Tests added by D303:
     1 in `wayland.test.config`, 1 in `wayland.test.rattoon`, 3 in
     `wayland.test.render`, and extended corner-shape assertions in 1 existing
     `wayland.test.scene` test; see ADR 0303 for exact counts and full-suite evidence.
   - [x] **`:opaque-fullscreen` — DONE (D304, verified; ADR 0304).**
     Fullscreen frames fill the workspace's usable area, hide the other frames, and draw no
     border rings, title bar, radius or shadow.  `set-decoration :opaque-fullscreen t`
     (default `nil`, preserving rattoon's previous opacity/show-through behaviour) paints
     the screen background as an opaque backdrop behind the client, ignores window rule
     `:opacity` for fullscreen windows, and skips fullscreen blur; `nil` shows the
     desktop behind a translucent fullscreen client and lets a configured blur frost it.
     An opaque fullscreen client draws no backdrop item, keeping the one-item direct
     scanout path.  Tests added by D304: 1 in `wayland.test.config` and 2 in
     `wayland.test.rattoon`; full-suite evidence is in ADR 0304.
   - [x] Tests added by D298: 3 in `wayland.test.rattoon` and 1 in `wayland.test.config`;
     targeted run 2 suites, 377 tests, 0 failed, 0 skipped.  Full suite and load/purity
     evidence are in ADR 0298.
2. [x] **Blur settings — DONE (D299 for `:enabled` and `:radius`; D317 for renderer controls and client requests).**
   - [x] Extend the decoration/chrome configuration with a session blur policy setter
     `(set-blur :enabled BOOL :radius N)`; `:enabled` defaults true as a master switch
     and `:radius` defaults 0 as the fallback frame-backdrop radius.  A reload that omits
     it restores the defaults.  D317 adds `:client-requests`, `:optimized`, `:passes`
     (0..8), `:noise` (0..1) and `:brightness`, `:contrast` and `:saturation` (0..2);
     all are validated by name and reset on reload.
   - [x] Keep `set-decoration :blur N` and a rule's `:decoration '(:blur N)` working as
     per-frame overrides; a decoration with no `:blur` inherits the policy radius, and
     `:blur 0` turns blur off for that frame.
   - [x] The policy also gates the scratchpad backdrop blur; tests added in
     `wayland.test.config` (1) and `wayland.test.rattoon` (2) by D299 (ADR 0299).
   - [x] `:client-requests`, `:optimized`, `:passes`, `:noise`, `:brightness`, `:contrast`
     and `:saturation` — DONE (D317, verified; ADR 0317).  The kernel repeats `:passes`
     times and applies deterministic noise plus premultiplied brightness/contrast/
     saturation in both renderers; the options reach frame backgrounds, the scratchpad
     backdrop and client regions.  The server always registers
     `ext_background_effect_manager_v1`, double-buffers one region per surface with
     commit semantics, and `set-blur` drives its blur capability from `:enabled` and
     `:client-requests`; client regions are clipped to the surface/rounded clip and
     painted blurred before the client buffer.  `:optimized` is stored and forwarded,
     with the live renderer path for both values as a documented limit.  Tests added
     by D317: 2 in `wayland.test.render`, 6 in the new `wayland.test.background-effect`
     suite, 1 in `wayland.test.rattoon`, plus extended assertions in
     `wayland.test.config`; targeted run 4 suites, 530 tests, 0 failed, 0 skipped, and
     full suite 59 suites, 1768 tests, 0 failed, 0 skipped (ADR 0317).
3. [x] **Shadow and title bar — DONE (D301 for the shadow switch/softness alias and title-bar modes/alignment; D316 for buttons and their colour set).**
   - [x] **Shadow `:enabled` toggle and softness alias — DONE (D301, verified; ADR 0301).**
     `:shadow-enabled` (default true; NIL hides a shadow whose blur is positive) and
     `:shadow-softness` as an alias for `:shadow-blur` (canonical `:shadow-blur` wins
     when both are given; a negative softness is refused). Both are accepted by
     `set-decoration` and a rule's `:decoration` plist, and the switch is part of
     `decoration-plist` so a rule can override it.
   - [x] **Title bar `:mode` with `:forced` added, `:title-align` — DONE (D301, verified; ADR 0301).**
     `:bar` accepts `:auto` (`:on`), the new `:negotiated` (draws only when decoration
     negotiation selected server-side), `:always` (`:forced`) and `:never` (`:off`),
     with the string spellings accepted too. `:title-align` accepts `:left` (default,
     preserving the previous drawing), `:center` and `:right`, and places both a
     single-client bar title and each tab's title within its slot.
   - [x] **Buttons/params and the full title-bar colour set — DONE (D316, verified; ADR 0316).**
     `:button-position` (`:left`/`:right`), `:buttons` (duplicate-free list of
     `:minimize`/`:maximize`/`:close` from the title outward; default NIL keeps the
     buttonless bar), `:button-size` (-1 or 1..128), `:button-gap` (0..100),
     `:button-padding` (-1 or 0..100), `:button-corner-radius` (-1 or 0..100),
     `:button-glyph` (`:always`/`:hover`/`:never`), `:button-glyph-size` (-1 or
     1..128), `:button-glyph-stroke` (-1 or 0.5..16) and `:button-background` are
     decoration keys a rule can override. Single-client horizontal bars draw the row on
     the title-outward side, shrink padding then gap and drop innermost buttons on a
     narrow bar, reserve its width from the title area, and hit-test the same geometry;
     buttons act on release over the same button (close, minimize, maximize/restore;
     fixed-size windows disable maximize). A tab group draws its tab strip instead.
     `set-colors` accepts the nine title-bar button fill/glyph/hover keys and feeds
     them into decoration defaults.
   - [x] Tests added by D301: 1 in `wayland.test.config` and 3 in
     `wayland.test.rattoon`; targeted run 2 suites, 386 tests, 0 failed, 0 skipped. Full
     suite and load/purity/check-config evidence are in ADR 0301.  D316 adds 1 config
     test and 3 rattoon tests; see ADR 0316 for its evidence.
4. [x] **Tab bar — DONE (D301 for `:title-align`; D305 for `:title-format`, `:visible` and `:hide-when-single`; D306 for `:max-tabs` and `:overflow`; D307 for `:attach`, `:gap` and the tab-bar colour table; D308 for `:bar-position` side bars, `:tab-bar-padding` and `:tab-bar-corner-radius`; urgent colours deferred until urgency is tracked).**
   - [x] **`:title-align` — DONE (D301, verified; ADR 0301).** Shared with the bar title:
     `:left` (default), `:center` or `:right`, applied per tab slot.
   - [x] **`:title-format`, `:visible` and `:hide-when-single` — DONE (D305, verified; ADR 0305).**
     `:title-format` composes tab labels with `{title}` (title, falling back to app id),
     `{app_id}` and 1-based `{index}`, defaulting to `"{title}"` and drawing no text for
     an empty template. `:visible nil` hides every bar without reserving space and
     `:hide-when-single t` hides the bar while a frame holds fewer than two clients;
     both are decoration keys a rule can override, and hidden tabs still switch from the
     keyboard. Tests added by D305: 1 in `wayland.test.config` and 2 in
     `wayland.test.rattoon`; targeted run 2 suites, 397 tests, 0 failed, 0 skipped; see
     ADR 0305 for full-suite evidence. Rattoon spells Umbriel's `tab_bar.visible` as
     `:visible` on `SET-DECORATION`; its single bar serves both the single-client title
     and the multi-client tab strip, so the two switches gate the whole bar.
   - [x] **`:max-tabs` and `:overflow` — DONE (D306, verified; ADR 0306).**
     `:max-tabs` (integer 0..64, default 0 showing every tab) and `:overflow`
     (`:shrink`, the default preserving rattoon's narrowed slots, or `:scroll`) are
     decoration keys a rule can override. A scrolling strip shows a run of at most
     `:max-tabs` tabs following the shown tab, remembers where the run started so
     stepping moves it one slot at a time, and draws `‹`/`›` cycle buttons at the ends
     that select the previous/next tab (wrapping); `:shrink` ignores `:max-tabs` as
     Umbriel does. Tests added by D306: 1 in `wayland.test.config` and 1 in
     `wayland.test.rattoon`; targeted run 2 suites, 399 tests, 0 failed, 0 skipped; see
     ADR 0306 for full-suite evidence.
   - [x] **`:attach`, `:gap` and the tab-bar colour table — DONE (D307, verified; ADR 0307).**
     `:attach` is `:framed` (the default preserving rattoon's previous picture),
     `:joined` or `:none`, and `:gap` (-1..500, -1 follows the layout gap) separates a
     `:none` bar from its window. A joined or none bar spans the frame's full width
     outside the border rings, with the window background, border rings and shadow
     around the window alone; a `-1` gap resolves to the workspace layout's gap when the
     frame's decoration is settled. The `:tab-bar-background`, `:tab-bar-text`,
     `:tab-bar-active`, `:tab-bar-active-text`, `:tab-bar-active-unfocused`,
     `:tab-bar-active-unfocused-text` and `:tab-bar-gap` keys default to nil and paint
     tab slot fills, labels and strip gaps by state (nil keeps the previous frame or
     title colour and draws no slot fill; a coloured active slot replaces the accent
     line). `:tab-bar-urgent` and `:tab-bar-urgent-text` are refused by name until
     rattoon tracks urgency for hidden tabs. Tests added by D307: 1 in
     `wayland.test.config` and 2 in `wayland.test.rattoon`; targeted run 2 suites, 402
     tests, 0 failed, 0 skipped; see ADR 0307 for full-suite evidence.
   - [x] **`:bar-position` side bars, `:tab-bar-padding` and `:tab-bar-corner-radius` — DONE (D308, verified; ADR 0308).**
     `:bar-position` accepts `:top`, `:bottom`, `:left` and `:right` (strings too): a
     side bar runs down the frame's edge with slotted tabs stacked vertically, titles
     reading across, cycle buttons at top and bottom with `▴`/`▾` glyphs and the accent
     on the inner edge; framed side bars keep their two bar-side client corners square
     and joined or unattached bars leave all four rounded. `:tab-bar-padding` (0..64,
     default 4 preserving rattoon's previous padding; Umbriel defaults 8) spaces a label
     from either end of its slot and applies to the single-client title too;
     `:tab-bar-corner-radius` (-1..100, default -1 following the frame's radius) rounds
     a detached (`:attach :none`) slot fill and strip, while joined/framed bars keep
     square slot fills. Both are rule-overridable and reset on reload. Tests added by
     D308: 1 in `wayland.test.config` and 4 in `wayland.test.rattoon`; targeted run 2
     suites, 407 tests, 0 failed, 0 skipped; see ADR 0308 for full-suite evidence.
5. [x] **Colour setter — DONE (D309, verified; ADR 0309).**
   - [x] `SET-COLORS` with a `COLOUR-PALETTE` on the compositor (`COMPOSITOR-COLOURS`)
     covering top-level background, text_primary, text_muted, accent_primary,
     accent_secondary, warning, error, insert_hint, backdrop and shadow; border
     focused/unfocused/outer; overview background_tint/workspace_background/badge plus
     rattoon's overview_frame; title-bar background/background_unfocused/text/
     text_unfocused; and the tab-bar colour table. Border, shadow, title-bar and
     tab-bar entries are the defaults a decoration starts from, with explicit
     `SET-DECORATION` keys and window rules winning over them; the hard-coded overview
     constants now read the palette; `:backdrop` paints behind an opaque fullscreen
     window; unknown keys, malformed/required-empty values and urgent tab-bar colours
     are refused by name (the title-bar button/glyph colours D309 refused were added in
     D316). `:background`, accents and backdrop-unset are stored for future surfaces; a
     reload restores defaults.
   - [x] Tests: colour parsing, alpha premultiplication, per-rule decoration override
     precedence, explicit-decoration precedence, reset on reload, overview node and
     pixel colours, live repaint and opaque fullscreen backdrop. Tests added by D309: 1
     in `wayland.test.config` and 3 in `wayland.test.rattoon`; targeted run 2 suites,
     412 tests, 0 failed, 0 skipped; see ADR 0309 for full-suite evidence.

### Phase 3 — Layouts, tabs and workspaces

1. [x] **Layout option extensions — DONE except stacking drop zones (feature gap); D312 and D313.**
   - [x] Global/every layout: `:new-exits-fullscreen`, `:client-maximize`
     (`:column`/`:edges`), per-edge `:struts` — DONE (D313, verified; ADR 0313).
   - [x] Scrolling: `:default-extent-fraction` alias, `:center-underfull-strip`,
     `:center-focused` (`:never/:always/:on-overflow`), `:center-on-overview-select`,
     `:scroll-step` (with `scroll-layout` pan actions) — DONE (D312/D313, verified;
     ADR 0312/0313); the extent range reaches four viewports (D321), clamped to the
     workspace area.
   - [x] Dwindle: `:preserve-split`, `:new-toward-cursor` — DONE (D312, verified; ADR 0312).
   - [x] Master: `:position` (`:left/:right/:center`), `:new-on-top`, `:new-becomes-master` —
     DONE (D312, verified; ADR 0312; `:center` splits the stack into two side columns).
   - [ ] Stacking: `:drop-zones`, `:drop-zone-actions` only if rattoon's stacking gains
     drop zones; otherwise record as a feature gap, not an option.
   - [x] Tests added by D312: 2 in `wayland.test.config`, 5 in `wayland.test.windows` and
     5 in `wayland.test.rattoon`; by D313: 3 in `wayland.test.config`, 1 in
     `wayland.test.windows` and 7 in `wayland.test.rattoon`; see ADR 0312/0313 for exact
     counts and full-suite evidence.
2. [x] **Tabs options — DONE (D314, verified; ADR 0314).**
   - [x] `:default-display` (`:normal`/`:tabbed`), `:new-tab-position` (`:end`/
     `:after-active`), `:wrap-focus`, `:scroll-switches-tabs`, `:middle-click-closes` on
     `set-tabs`; defaults preserve rattoon's previous behaviour (`:scroll-switches-tabs`
     NIL unlike Umbriel); per-workspace `:tabs` overrides are provided by
     `define-workspace` (D315, D342).
   - [x] Tests added by D314: 2 in `wayland.test.config` and 5 in `wayland.test.rattoon`;
     see ADR 0314 for exact counts and full-suite evidence.
3. [x] **Workspaces — DONE (D315, redesigned in D340–D342; ADRs 0315, 0340, 0341, 0342).**
   - [x] Global settings setter (`set-workspaces`): `:back-and-forth`, `:empty-above`,
     `:skip-empty`, `:cross-output-switch` (`:focus`/`:pull`); defaults preserve
     rattoon's previous behaviour and all four reset on reload.
   - [x] Per-output `:cyclic-workspaces` and `:workspace-axis` on `configure-output`;
     `:cyclic-workspaces` accepts an explicit clamp or wrap (unset keeps legacy
     wrap/grow), and `:workspace-axis` orders the overview tiles. `:min-workspaces` was
     removed in D342 in favour of declared workspaces.
   - [x] Workspace declarations via `define-workspace`: name or `:number`, `:output`,
     `:type` (`:desktop`/`:group`), `:persistent`, `:layout` options and `:tabs`;
     declarations replace the built-in empty dynamic workspace, persist unless
     `:persistent nil`, follow returning outputs and hotplug, and reloads update existing
     workspace objects (D342).
   - [x] Built-in default of one empty dynamic workspace with ahead creation and pruning
     (D340) and empty-workspace switches skipping the outgoing transition (D341).
   - [x] Per-workspace layout and `:tabs` overrides stored on the workspace and resolved
     ahead of the session defaults.
   - [x] Tests added by D315: 4 in `wayland.test.config` and 5 in
     `wayland.test.rattoon`; the redesign's tests and ADR 0342 cover identity,
     types, persistence, output ownership, moves and output removal.

### Phase 4 — Window and layer rules

1. [x] **Matching — DONE (D319, verified; ADR 0319).**
   - [x] Add regex/array matching for `:app-id`/`:title` and a `:match` plist for new
     selectors: `:xdg-tag`, `:content-type`, `:is-dialog`, `:at-startup`, `:output`,
     `:workspace`, `:layout`, and the live state selectors (`:is-focused`, `:is-floating`,
     `:is-fullscreen`, `:is-maximized`, `:is-maximized-to-edges`, `:is-scratchpad`,
     `:is-alone`, `:is-only-window`).  Strings remain exact (case-insensitive for app id,
     title and output), arrays are any-of, and `(:regex PATTERN [:case-insensitive t])`
     uses the built-in regex engine.  `:is-pinned` and `:is-cast-target` joined the live
     state selectors in D321 (cast target through the tracking seam; no window-capture
     protocol producer yet), and `:is-only-window` excludes pinned and scratchpad windows.
   - [x] State selectors are re-evaluated whenever a live consumer resolves a rule
     (decoration on settle, opacity on focus/settle, and placement at open/reapply), and
     `:at-startup` is the first 60 seconds; placement keys stay open-once with `:reapply`
     re-applying them.
   - [x] Keep first-match-wins (Phase 0 settled) and document the difference from
     Umbriel's accumulate/later-wins.
2. [x] **Placement keys — DONE (D319, D321; ADR 0319, ADR 0321).**
   - [x] Fraction/px floating sizes (`:size-fraction`, existing `:size` px), anchor
     positions (`:position` with nine anchors), scrolling extent/column/order
     (`:scrolling-extent`, `:scrolling-extent-px`, `:scrolling-column`,
     `:scrolling-column-order`), column display (`:column-display`), fullscreen/maximize/
     maximize-to-edges, focused, and initial `:attach-to-parent`; all map to the existing
     assignment/placement path, with open-once semantics and `:reapply` covering every
     key.  D321 adds `:pinned` (opens floating and pinned, stacked above normal
     windows) and makes a child whose rule sets `:attach-to-parent t` follow later
     parent workspace moves while preserving its floating rectangle and pin state;
     modal/Xwayland tool attachment remains open.  `:scrolling-extent` accepts 0.1 to 4
     viewports in the scrolling layout.
3. [x] **Appearance keys — DONE (D320, D321, D338; ADR 0320, ADR 0321, ADR 0338).**
   - [x] The rule `:decoration` plist covers outer border, shadow (enabled/blur/colour/
     offsets and `:shadow-softness` alias), radius and corner shape, blur radius, colours
     and title-bar/tab-bar/button overrides (D301–D309, D316); D320 verifies the full
     set is reachable from a rule and adds `:blur-optimized` and `:dim-behind` to the
     decoration vocabulary.
   - [x] Top-level `:blur` (`t` uses the session/decoration radius, `nil` turns blur
     off), `:blur-popups` (whole-rectangle live blur behind a popup), `:blur-client-requests`
     (per-window and popup override of `SET-BLUR`'s policy, with capability advertised
     when global or any rule allows it), `:blur-optimized` (forwarded renderer override)
     and `:dim-behind` (0..1 output shade under the frame, stacked, input-transparent
     and overview-suppressed) — DONE (D320, verified; ADR 0320).
   - [x] `:blur-ignore-alpha` (0..1, default 0) masks frame background and buffer blur by
     client content alpha in both pixman and GLES2 — DONE (D321, verified; ADR 0321).
   - [x] `:window-effect`, `:backdrop-effect`, `:border-effect` and
     `:border-effect-unfocused` — DONE (D338, verified; ADR 0338): each names a
     registered `DEFINE-EFFECT` preset (or `:off`/`nil`); `:window-effect` sets the
     client node's resting effect (a transition wins while it runs), `:backdrop-effect`
     warps the rounded frame backdrop and popup rectangles in place of blur,
     `:border-effect` warps the focused window's visible border rings offscreen before
     compositing, and `:border-effect-unfocused t` keeps that effect on an unfocused
     window.
4. [ ] **Behaviour keys**
   - [x] `:block-capture` — DONE (D323, verified; ADR 0323): leaves the window, its
     sub-surfaces, popups and frame chrome out of screencopy through the shared
     capture-exclusion seam while the screen still shows it.
   - [x] `:allow-shortcuts-inhibit` — DONE (D325, verified; ADR 0325): a live window-rule
     flag consulted by the framework key path through
     `cf:window-surface-allow-shortcuts-inhibit-p`; `nil` leaves the client's inhibitor
     alive but stops it suppressing rattoon's shortcuts.
   - [x] `:confine-pointer` — DONE (D326, verified; ADR 0326): a live window-rule flag
     consulted by the framework pointer path through
     `cf:window-surface-confinement-rect`; while the window has keyboard focus and the
     pointer is already inside its frame, motion clamps to the frame's outer rectangle,
     while client locks/confine constraints, grabs, the overview and a locked session
     keep precedence or suspend it.
   - [x] `:focus-on-activate` — DONE (D327, verified; ADR 0327): a live window-rule flag
     consulted by the framework activation path through
     `cf:window-surface-focus-on-activate-p`; `nil` refuses a redeemed xdg-activation
     request so the window is not focused or revealed, while a taskbar's activate
     bypasses the policy as a direct user command and the default remains `t`.
   - [x] `:tearing` — DONE (D328, verified; ADR 0328): a focused window rule's `:tearing`
     boolean overrides async presentation in the framework render decision through
     `cf:window-surface-presentation-hint`; omitted keeps the client's committed hint and
     the output's `:tearing` gate still has the final say.
   - [x] `:vrr` — DONE (D329, verified; ADR 0329): a focused window rule's `:vrr` policy
     (`:disabled`/`:always`/`:fullscreen`) overrides its output's VRR policy while the
     window has keyboard focus, with `:fullscreen` following the window's own fullscreen
     state; an unconfigured output restores its previous adaptive-sync request when the
     rule stops, and a configured output recomputes its own policy.
   - [x] `:windowed-fullscreen` — DONE (D330, verified; ADR 0330): a client fullscreen
     request receives fullscreen state at its ordinary size while the frame keeps its
     slot, size and chrome; placement `:fullscreen` and an active real fullscreen stay
     real, and a reload changes only future requests.
   - [x] `:touchpad-scroll-factor` — DONE (D331, verified; ADR 0331): a live 0.1..10
     multiplier on touchpad axis delivery through
     `cf:window-surface-touchpad-scroll-factor`; popups inherit, mouse wheels and
     continuous sources are unaffected.
   - [x] `:background-render` — DONE (D332, verified; ADR 0332): the xdg-shell global
     moves to v6 with the `suspended` state; hidden, off-screen and fully covered windows
     are configured suspended by default, and `:background-render t` keeps their frame
     callbacks and buffer releases flowing through
     `cf:window-surface-background-render-p` and `sync-window-suspensions`.
   - [ ] `:hdr` — refused by name; waits on an HDR output policy and the Phase 9
     HDR/colour subsystem (large subsystem, needs its own explicit decision).
5. [x] **Layer rules — DONE (D322, verified; ADR 0322).**
   - [x] Regex/array namespace matching, `:match` with `:namespace`/`:layer`/`:output`/
     `:at-startup`, `:dim-behind`, `:blur`, `:blur-popups`, `:blur-ignore-alpha`,
     `:blur-optimized` and `:block-capture`; preserve `:exclusive`/`:hide`/`:output` and
     first-match-wins.  `:exclusive nil` now normalizes to ignore and `:client`/`:t`
     honours.  The layer-rule `:backdrop-effect`/`:corner-radius` keys remain feature
     gaps (the window-rule effect keys landed in D338); `block-capture` excludes
     sub-surfaces and popups and renders a scratch capture pass.

### Phase 5 — Input, pointer, focus and cursor

1. [x] **Keyboard — DONE (D333, verified; ADR 0333).**
   - [x] `:numlock-toggle` — DONE (D333): `set-keyboard` turns Num Lock on for the first
     keyboard when true (default NIL, unlike Umbriel's true); lock keys are shared and
     survive reloads/hotplug.
   - [x] `:track-layout` (`:global`/`:window`) — DONE (D333): `:window` remembers each
     window's layout across focus changes through the framework focus seam, panels
     and popups keep the current layout, a new window starts on layout 0, and a reload
     clears the remembered layouts. Localed fallback stays a framework/keymap concern
     if added.
2. [x] **Device settings — DONE (D334, verified; ADR 0334).**
   - [x] libinput property setters and `set-pointer` device sections: touchpad (enabled,
     tap, tap-and-drag, drag-lock, natural-scroll, left-handed, accel-profile including
     custom curves, sensitivity/accel-speed, scroll-factor scalar/per-axis,
     disable-while-typing, disable-on-external-mouse, scroll-method, click-method,
     tap-button-map), mouse (natural-scroll, left-handed, accel-profile, sensitivity,
     scroll-factor, scroll-button, scroll-button-lock), tablet (enabled, map-to-output,
     map-to-focused-output, map-to-focused-window, left-handed, calibration-matrix),
     touch (enabled, map-to-output).
   - [x] Tablet/touch coordinate mapping in `src/device-map.lisp`; effective `:enabled nil`
     drops touch and tablet events.
   - [x] Per-device `:devices` overrides keyed by exact libinput device name, layered over
     shared keys and the device-type section; duplicate names refused. Per-device keyboard
     layouts are not implemented (single seat keymap).
3. [x] **Gestures and hot corners — DONE (D335, verified; ADR 0335).**
   - [x] Touchpad three- and four-finger swipe direction -> `:workspaces`, `:overview` or
     `:none`, through the framework `cf:on-pointer-gesture` seam; all-`:none` forwards to
     clients, and `:overview-spread` is refused by name until a spread overview exists.
   - [x] Hot corners: per-corner `:enabled`, `:delay-ms` and `:action` on
     `set-hot-corners`, eight-pixel corner zones, dwell timer through `on-pointer-motion`,
     and fullscreen-focused-window/exclusive-keyboard-layer/grab/lock suppression
     (exclusive layers do not block while the overview is open).
4. [x] **Focus and cursor — DONE (D336, verified; ADR 0336).**
   - [x] Focus modes `:off/:sloppy/:always` replacing/extending the boolean while keeping
     `:focus-follows-mouse` compatible; `:follows-mouse-max-scroll`,
     `:hover-raises`, `:hover-raise-delay-ms`, `:refocus-raises` — DONE (D336): sloppy and
     always following through a focus reason, scroll-fraction gate, hover dwell timer and
     refocus raising on command/workspace/activation/system changes (hover and refocus
     raise default NIL like the previous focus-only behaviour).
   - [x] Cursor `:hardware-cursor`, `:hide-when-typing`, `:hide-timeout` and
     `:hide-on-touch` — DONE (D324, verified; ADR 0324): `set-cursor` owns the whole
     cursor section, the framework tracks `:typing`, `:touch` and `:timeout` hide reasons
     alongside `:blank` and `:lock`, pointer input clears typing/touch, any input clears
     the idle timeout, and `:hardware-cursor nil` hides the plane so the scene paints the
     pointer.
   - [x] Cursor `:follows-focus` and `:warp-on-open` — DONE (D336): new framework
     `cf:warp-pointer` seam (no device activity, relative delta or hidden-cursor wake;
     respects grabs/lock/constraints), wired to keyboard focus changes, keyboard moves
     and desktop activation for `:follows-focus`, and new focused non-parented windows
     with no button held for `:warp-on-open`.
5. [x] **Pointer behaviours — DONE (D337, verified; ADR 0337).**
   - [x] `set-input` flags: `:middle-click-paste` (display global removal + seat gate),
     `:client-window-drag`, `:window-drag-toggle` (`:none`/`:floating`/`:pinned` on a
     move drag's other button, applied on drop), `:mod-right-double-click`
     (`:none`/`:maximize` with eight-pixel pending resize), `:tiled-edge-resize`
     (modifier-free tiled boundary drag and double-click equalise),
     `:drag-edge-scroll` (`:enabled`/`:trigger-zone`/`:delay-ms`/`:max-speed`, linear
     edge speed on a scrolling strip during a grab or data drag) and
     `:x11-input-allow` (true refused by name without an EIS/X11 backend).
   - [x] Known limits: no tiled move drag (so `:window-drag-toggle :floating` only tiles
     a floating drop), no scrolling stretch-to-edge maximized special case, and no
     overview card edge scrolling.

### Phase 6 — Key binding model

1. [x] **Binding table form — DONE (D339, verified; ADR 0339).**
   - [x] Extend `define-key`/binding storage with: unbind (`:unbind`), `:repeat` flag,
     `:cooldown-ms`, `:allow-when-locked`, `:allow-when-inhibited`, and `:release`
     action (press + release pair). Table form is a plist after the spec; `:release`
     actions arm from the consuming binding, repeat uses the seat's repeat delay/rate,
     cooldowns are per press/release phase, and `:unbind` removes press and release
     phases (an inherited binding is restored at the next reload).
2. [x] **Submaps and chord kinds — DONE (D344, verified; ADR 0344).**
   - [x] Named submaps: a `submap[name],Chord` (optional comma) spec or keybinding-table
     membership; `:submap NAME` / `:submap :reset` post-action transitions; the
     `SUBMAP` command enters/pops one stack level; a default-context literal
     `(submap :reset)` chord remains an emergency exit from any depth; unbind and
     reload are scoped and a reload returns to the default context.
   - [x] Mouse chords `MouseLeft`, `MouseRight`, `MouseMiddle`, `MouseBack`,
     `MouseForward` and wheel chords `WheelUp`, `WheelDown`, `WheelLeft`, `WheelRight`
     (aliases for `Scroll*`) require a modifier; mouse press/release consumption and
     `:release` work before the switcher, grabs and policy.
   - [x] Modifier-only chords (`Super`, `Alt`, `Ctrl`, `Shift`) fire on a clean tap
     release, are cancelled by any other key, pointer button or scroll, and carry no
     `:release` or repeat.
   - [x] Layout-aware ASCII fallback: a real device code matches the active layout's
     level-zero symbol or, when that is non-ASCII, the first printable ASCII symbol on
     the same physical key from another configured layout; an ASCII active symbol is
     authoritative and no unconfigured layout is invented.
   - [x] Tests added: 7 in `wayland.test.config` and 1 in `wayland.test.input`; full
     suite 59 suites, 1894 tests, 0 failed, 0 skipped; `check-loads`, `purity-check` and
     both `--check-config` files green (ADR 0344).
3. [x] **Integration for the table-form flags — DONE (D339, verified; ADR 0339).**
   - [x] Ensure shortcuts-inhibit (D280) and lock handling respect allowed/inhibited flags;
     document semantics where rattoon differs (e.g., Lisp action bodies on release).
     Submap integration remains with item 2.

### Phase 7 — Scratchpads, overview, switcher

1. [x] **Named scratchpads — DONE (D345, verified; ADR 0345).**
   - [x] Extend the scratchpad from one implicit pad to named pads: `name`,
     `spawn-when-empty`, `hide-when-empty`, `proportional-size`, `modal`, `sticky`;
     per-output visibility rules and restore metadata.
   - [x] Model change: `compositor-scratchpad` becomes a collection keyed by name; keep the
     implicit `default` pad and current commands compatible.
2. [ ] **Overview and switcher config — PARTIAL (D354; ADR 0354).**
   - [x] `set-overview`: `:zoom`, `:titles` and `:close-buttons` are wired (D354);
     `:background-blur`, `:workspace-wallpaper`, `:shortcuts`/`:shortcut-keys`, nonzero
     `:scroll-factor-horizontal`/`:scroll-factor-vertical` and `:right-button-pan` are
     split off and refused by name until the overview has a blurred backdrop, wallpaper
     mirroring, shortcut badges or wheel/touchpad/pan navigation. The no-op NIL/1.0
     values are accepted; a live setter refreshes an open overview; reload resets.
   - [ ] Spread overview options and mode are a separate feature.
   - [x] Switcher options: `:mru`, `:show-caption`, `:show-all-outputs` and
     `:current-workspace-only` are wired through the framework switcher settings and a
     workspace seam (D354); `:style` modes, `:show-count`, `:show-app-icon` and
     `:colorize-icons` are split off and refused by name until those views and icons
     exist. Reload resets the switcher settings.
   - [x] Tests added by D354: 1 in `wayland.test.config`, 3 in `wayland.test.rattoon`
     and 2 in `wayland.test.switcher`; targeted run `config switcher rattoon`:
     3 suites, 597 tests, 0 failed, 0 skipped; full-suite evidence is in ADR 0354.

### Phase 8 — General, session, animation extras

1. [ ] **Xwayland and DRM — PARTIAL (D355; ADR 0355).**
   - [x] Extend `set-xwayland` with `:native-resolution`, `:xsettings` and
     `:primary-output` (D355): rattoon keeps the satellite-only bridge; true/true/NIL
     match its fixed behaviour and are accepted, while false/named-output request
     behaviours the satellite cannot provide and are refused by name with a clear
     message. A reload resets them.
   - [x] `set-session :nvidia-sync-workaround` (D355): true is accepted as the GPU
     renderer's existing `glFinish` wait before every scanout flip; false is refused by
     name until an explicit-sync renderer fence can replace it.
   - [ ] DRM exclusions (`ignored-devices`, `ignored-pci-addresses`): the backend
     card-selection seam is implemented (D355) — `vt:choose-cards`/`choose-card` accept
     `:excluded-devices` (symlinks resolved) and `:excluded-pci-addresses`, PCI addresses
     come from `drm-sysfs-pci-address`, and `rattoon:start` accepts the matching keywords.
     A configuration setter is still unchecked because the configuration file loads after
     the VT session's cards are chosen; exposing them needs an early-configuration path.
2. [x] **Policy toggles — DONE (D357, verified; ADR 0357).**
   - [x] `:focus-on-activate` and `:attach-modal-dialogs` on `SET-SESSION` (D357):
     session defaults for activation requests and parented dialogs, overridden by a
     window rule's explicit key; reload resets both to rattoon's previous behaviour.
   - [x] Idle policy blank colour (D357): `set-idle-policy :blank-colour` accepts a
     colour or nil, and the blank follows the shared palette's `:background` otherwise.
3. [x] **Events and security — DONE (D359, verified; ADR 0359).**
   - [x] Lid close/open commands via logind (`SET-EVENTS` + `CF:LID-STATE-CHANGED`,
     D359): logind's `Manager.LidClosed` property is read when the monitor opens and
     followed through `PropertiesChanged`; the configured commands run through `spawn`
     with this session's environment, and the framework's recording fake event tests
     cover the initial read and a closed/duplicate/open sequence.
   - [x] Security-context grant rules (`ADD-SECURITY-RULE` / `DEFINE-SECURITY-RULE`,
     D359): `:sandbox-engine` and `:app-id` selectors match the whole value, rules are
     additive and cannot expose the manager, and a framework baseline allowlist plus the
     display global filter restrict ordinary sandboxed connections on announcement and
     bind.
4. [ ] **Animation extras**
   - [ ] `scratchpad :blur-strength`, optional `duration_ms` acceptance if a millisecond
     spelling is wanted (keep seconds as the native unit and document it).

### Phase 9 — Large feature sets (explicit decision each)

Do not start these as part of a configuration-only push; each is a subsystem:

- [ ] Effects: border/window/backdrop/screen/cursor effects, preset/pool registry,
  `in-capture`, `max-fps`, border-unfocused, effect actions.
- [ ] HDR/SDR/colour management: `hdr`, `sdr_white`, `sdr_transfer`, `color_profile`,
  `sdr_gamut`, `bit_depth`, output colour descriptions and ICC handling.
- [ ] Screenshot/screencast actions and their configuration.
- [ ] Global shortcut overrides and approval/manager features.
- [ ] Cheatsheet overlay.
- [ ] Touchpad gesture overview/spread modes and spread overview itself.
- [ ] Title-bar button interaction and tab-bar overflow scrolling if not covered above.

### Deliberate non-goals

- TOML parser or a schema/registry for configuration options (D11).
- JSON `config schema`, JSON diagnostics protocol, or a message/IPC layer (D14).
- Persisted `--overrides` files or runtime `config set/get/unset` commands; the eval
  channel and REPL already cover runtime changes.
- Shell-owned UI (panels/launchers/notifications) and shell colours; those are separate
  clients in rattoon.
- Porting Umbriel's features that conflict with rattoon's architecture (TOML include
  merge rules, OMI/schema-driven validation, command registries), except where a
  narrow helper (optional watched include) is specifically requested.

---

## 3. Resume guide, ordering and verification

### How to resume in a later session

1. Read `AGENTS.md` and the latest completed ADR
   (`docs/adr/0359-lid-events-from-logind-and-security-context-grant-rules.md`
   for Phase 8.3 lid events and security-context grant rules (D359),
   `docs/adr/0358-returning-to-a-workspace-snaps-layout-and-following-hides-the-old-workspace.md`
   for the workspace-switch layout snap fix (D358),
   `docs/adr/0357-session-general-policy-toggles-and-palette-blank-colour.md` for
   Phase 8.2 session policy toggles and the palette blank colour (D357),
   `docs/adr/0355-xwayland-capabilities-session-wait-policy-and-drm-card-exclusion-seam.md`
   for the partial Phase 8.1 Xwayland/DRM slice (D355),
   `docs/adr/0354-overview-and-switcher-settings.md` for Phase 7.2 overview and
   switcher settings (D354), and `docs/adr/0353-threaded-vt-soak-fixes-and-walk.md` for
   the threading soak record; `docs/umbriel-config-plan.md` carries the checklist),
   then the relevant earlier slices:
   `docs/adr/0345-named-scratchpads-with-options-per-output-visibility-and-restore-metadata.md`
   for Phase 7.1 named scratchpads,
   `docs/adr/0344-submaps-extra-chord-kinds-and-layout-aware-ascii-fallback.md` for
   Phase 6.2 submaps, mouse/wheel chords, modifier-only chords and layout-aware ASCII
   fallback,
   `docs/adr/0343-per-output-layout-defaults-and-workspace-layout-precedence.md` for
   Phase 1.3 per-output layout defaults and workspace > output > session precedence,
   `docs/adr/0342-workspaces-own-identity-layouts-and-membership-directly-on-outputs.md`
   for the workspace redesign,
   `docs/adr/0339-binding-table-form-unbind-release-repeat-cooldown-and-policy-flags.md`
   for the Phase 6.1 binding table form, `:unbind`, release arming, repeat, cooldowns and
   lock/inhibit flags;
   `docs/adr/0338-window-rule-effect-keys-backdrop-border-and-window.md`
   for the Phase 4.3 window-rule effect keys;
   `docs/adr/0337-session-input-policy-primary-selection-drags-and-tiled-edge-resize.md`
   for Phase 5.5 `set-input`;
   `docs/adr/0336-focus-modes-hover-raise-scroll-limit-and-cursor-warping.md`
   for Phase 5.4 focus modes, hover/refocus raise, scroll limits and cursor warping;
   `docs/adr/0335-touchpad-swipe-actions-and-output-hot-corners.md`
   for the Phase 5.3 `:gestures` and `set-hot-corners` keys;
   `docs/adr/0334-pointer-device-settings-mapping-and-per-device-overrides.md`
   for the Phase 5.2 device sections, overrides and coordinate mapping;
   `docs/adr/0333-keyboard-numlock-toggle-and-per-window-layout-tracking.md`
   for the Phase 5.1 `:numlock-toggle` and `:track-layout` keys;
   `docs/adr/0332-window-rule-background-render-and-xdg-shell-v6-suspended-state.md`
   for the Phase 4.4 window `:background-render` key and the xdg-shell v6 suspended
   state; `docs/adr/0331-window-rule-touchpad-scroll-factor-multiplies-touchpad-axis.md`
   for the Phase 4.4 window `:touchpad-scroll-factor` key;
   `docs/adr/0330-window-rule-windowed-fullscreen-keeps-a-client-request-in-its-slot.md`
   for the Phase 4.4 window `:windowed-fullscreen` key;
   `docs/adr/0329-window-rule-vrr-overrides-the-output-policy-while-focused.md`
   for the Phase 4.4 window `:vrr` key; `docs/adr/0328-window-rule-tearing-controls-presentation-hints-while-focused.md`
   for the Phase 4.4 window `:tearing` key; `docs/adr/0327-window-rule-focus-on-activate-controls-activation-requests.md`
   for the Phase 4.4 window `:focus-on-activate` key; `docs/adr/0326-window-rule-confine-pointer-confines-the-focused-window.md`
   for the Phase 4.4 window `:confine-pointer` key; `docs/adr/0325-window-rule-allow-shortcuts-inhibit-configures-inhibitor-honouring.md`
   for the Phase 4.4 window `:allow-shortcuts-inhibit` key; `docs/adr/0324-cursor-visibility-and-hardware-cursor-policy.md`
   for the Phase 5.4 cursor visibility and hardware cursor keys; `docs/adr/0323-window-rule-block-capture-excludes-the-window-from-captures.md`
   for the Phase 4.4 window `:block-capture` key; `docs/adr/0322-layer-rule-matching-dim-behind-blur-and-capture-protection.md`
   for Phase 4.5 layer rules; `docs/adr/0321-blur-alpha-pinned-cast-target-and-parent-following.md`
   for Phase 4.1–4.3 follow-ups; `docs/adr/0320-window-rule-appearance-keys.md`
   for Phase 4.3 window rule appearance keys; `docs/adr/0319-window-rule-matching-and-placement-keys.md`
   for Phase 4.1/4.2 window rule selectors and placement keys; `docs/adr/0318-a-direct-configure-supersedes-a-queued-coalesced-size.md`
   for the title-bar maximize configure fix; `docs/adr/0317-blur-renderer-controls-and-client-requested-blur.md`
   for the Phase 2.2 renderer controls and client blur requests; `docs/adr/0316-title-bar-buttons-layout-hit-and-colours.md`
   for the Phase 2.3 title-bar buttons and colour set; `docs/adr/0315-workspace-behaviour-and-named-workspace-declarations.md`
   for the Phase 3.3 workspace options and named declarations; `docs/adr/0314-tab-options-join-order-wrap-switch-and-middle-click.md`
   for the Phase 3.2 tabs options; `0313-global-layout-policy-fullscreen-exit-maximize-to-edges-struts-and-strip-panning.md`
   for the global layout policy and scrolling pan actions; `0312-layout-policy-options-place-new-frames-and-centre-the-strip.md`
   for the Phase 3.1 layout policy options; `0309-one-palette-colours-chrome-the-overview-and-the-backdrop.md`
   for the Phase 2.5 shared palette setter; `0308-a-tab-bar-pads-rounds-and-runs-down-a-side.md`
   for the Phase 2.4 side bars/padding/corner radius; `0307-a-tab-bar-attaches-separates-and-colours-its-slots.md`
   for the attach/gap and tab-bar colour table; `0306-tab-overflow-scrolls-or-shrinks-the-strip.md`
   for the tab overflow subset; `0305-tab-label-format-and-bar-visibility.md`
   for the tab label/visibility subset; `0304-fullscreen-frames-fill-the-usable-area-under-an-opaque-fullscreen-policy.md`
   for the Phase 2.1 opaque fullscreen; `0303-corner-shape-is-a-renderer-and-decoration-property.md`
   for the Phase 2.1 corner shape; `0302-an-outer-border-ring-is-part-of-the-frames-inset.md`
   for the Phase 2.1 outer border; `0301-shadow-switch-title-bar-modes-and-alignment.md`
   for the Phase 2.3 shadow/title-bar subset and `:title-align`; `0299-blur-is-a-session-policy-with-a-master-switch.md`
   for the Phase 2.2 blur master switch and radius; `0298-window-drag-opacity-and-server-side-decoration-preference.md`
   for Phase 2.1's drag opacity and decoration preference; `0297-display-features-are-output-policy.md`
   for Phase 1.2; `0296-a-file-places-enables-and-focuses-outputs.md` for Phase 1.1),
   then this file's status and open decisions.
2. Check `git status`/`git log` for the committed history through D344 (D344 is the
   Phase 6.2 submap/chord-kind slice; D345 is the Phase 7.1 named-scratchpad slice,
   implemented in the working tree) and whether the latest ADR and this plan document
   are in the working tree or committed.
3. Take the next unchecked slice in plan order. Each Phase 0 decision is settled (gap
   classes, rule combination, workspace model, `Mod` alias): classes (a) and (b) have
   standing approval, while a class (c) slice needs explicit user approval before it
   starts. Phases 1–6 are complete; Phase 7.2 landed in D354 with the missing
   overview/switcher behaviours split off and refused by name; Phase 8.1 landed partially
   in D355 (Xwayland capability keys and NVIDIA wait policy accepted/refused by name, plus
   the DRM card-exclusion seam; the DRM configuration setter waits on early configuration
   loading); Phase 8.2 landed in D357 (session activation/dialog policy toggles and the
   palette blank colour); Phase 8.3 landed in D359 (logind lid event commands and
   security-context grant rules); the next unchecked work is Phase 8.4 (animation
   extras), with Phase 9 subsystems still class (c).
4. Implement one slice at a time: tests first or alongside, existing setter extended
   rather than a schema, `begin-configuration` reset for stateful options, new ADR
   numbered by scanning `docs/adr/` (D359 is the latest existing number; the next is
   D360), and docs updates (`docs/config-and-control.md` §5.1 setter table,
   `GLOSSARY.md`, `rattoon-architecture.html` when the configuration description
   changes).
5. Verify with the commands below; record exact counts in the ADR; leave uncommitted
   unless the user asks to commit/push.

Suggested next slices (small, testable, high value):

1. Phase 1 is complete through D343 (1.1 D296, 1.2 D297, 1.3 D343).  Phase 4.4's
   remaining `:hdr` waits on the Phase 9 HDR/colour subsystem (it is
   refused by name); Phase 4.3 is complete through D338, Phase 5
   input/pointer/focus/cursor config keys are complete through D337, and Phase 6 is
   complete through D344 (`Mod` remains explicit, no alias; submaps, mouse/wheel chords,
   modifier-only chords and layout-aware ASCII fallback are in D344). Phase 7.1 landed in
   D345 (named scratchpads with options, per-output visibility and restore metadata), and
   Phase 7.2 landed in D354 (overview zoom/titles/close-buttons and switcher
   MRU/captions/output scope/current-workspace filter, with the missing rendering and
   navigation behaviours split off and refused by name); Phase 8.1 landed partially in
   D355 (Xwayland capability keys and NVIDIA wait policy accepted/refused by name, plus
   the DRM card-exclusion seam; the DRM configuration setter waits on early
   configuration loading), and Phase 8.2 landed in D357 (session activation/dialog
   defaults and the palette blank colour), and Phase 8.3 landed in D359 (lid event
   commands and security-context grant rules); the spread overview and
   `:overview-spread` gesture remain a feature gap. Layer-rule `:backdrop-effect` and
   `:corner-radius` remain unwired
   (the window-rule effect keys landed in D338); Phase 3.1's stacking `:drop-zones` is a
   feature gap until stacking gains drop zones; a window-capture protocol producer for the
   `:is-cast-target` tracking seam also remains future work. Phase 5's deliberate gaps:
   no tiled move drag (window-drag-toggle floating only floats to tiled), no scrolling
   stretch-to-edge maximized special case, no overview card edge scroll, and
   `:x11-input-allow` is refused until an EIS/X11 backend exists.
2. Later phases from the gap matrix (Phase 8 general/events/security/animation extras) in
   plan order under the (a)/(b) standing approval, and Phase 9 large subsystems only once
   each is explicitly approved; each slice carries its own ADR.

Verification per slice:

- `./scripts/run-tests.sh rattoon` (plus framework suites for framework changes, e.g.
  `output-management`, `drm-modeset`).
- `./scripts/check-loads.sh` / `./scripts/purity-check.sh` when source changes.
- Full `./scripts/run-tests.sh` once at the end of a batch, reporting exact suite/test
  counts.
- `./scripts/rattoon.sh --check-config` for a configuration file exercising new
  setters, when a session/display is available; otherwise unit tests cover setter
  validation.
- Hardware/VT/nested gates only where a slice touches DRM/output features; record skips
  honestly in the ADR.

Open questions for the user before the relevant slices:

- Which phases are in scope next, and whether policy features (input devices, rules,
  keys) are wanted now or only config-over-existing-behaviour? Settled 2026-12-31:
  Phases 6–9 are in scope, including policy features; classes (a)/(b) proceed in plan
  order under standing approval and class (c) needs explicit approval per subsystem.
- Rule merge semantics: settled in D319 as keep first-match-wins.
- Are the large subsystems (effects, HDR/colour, screenshots, global shortcuts)
  wanted at all? Settled 2026-12-31: yes, they are in scope as class (c), started
  only on explicit user approval.
