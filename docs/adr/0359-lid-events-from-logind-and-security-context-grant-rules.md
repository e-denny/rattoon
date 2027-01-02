# D359 — Lid close/open commands from logind and security-context grant rules

**Date:** 2027-01-02
**Status:** accepted; unit and configuration tests only, no hardware, VT, GPU or
real-client gate needed (no renderer or backend presentation path changed; the logind
monitor and security-context global filter are control paths).
**Slice:** Umbriel configuration Phase 8.3 (`cl-wayland-server/src/global.lisp`,
`cl-wayland-server/src/registry.lisp`, `cl-wayland-server/src/objects.lisp`,
`cl-wayland-server/src/package.lisp`, `cl-compositor-framework/src/dbus.lisp`,
`cl-compositor-framework/src/logind.lisp`, `cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/config-support.lisp`, `rattoon/src/logind.lisp`,
`rattoon/src/security.lisp`, `rattoon/src/package.lisp`, `rattoon/rattoon.asd`,
`rattoon/config/init.lisp`, `~/.config/rattoon/init.lisp`, `tests/unit/dbus.lisp`,
`tests/unit/logind.lisp`, `tests/unit/config.lisp`,
`tests/unit/security-context.lisp`, `docs/`).

**Context.**  Phase 8.3 in `docs/umbriel-config-plan.md` asks for Umbriel's `[events]`
lid close/open commands and its `[[security_context_rule]]` per-application grants.
Rattoon already had a logind D-Bus monitor for sleep and session-lock signals, but it
subscribed only to `PrepareForSleep` and `Session.Lock`/`Unlock`, had no lid hook or
`SET-EVENTS` setter, and its D-Bus reader/writer spoke only basic scalar types.  The
server already implemented `wp_security_context_manager_v1` and hid the manager global
from sandboxed clients, while the compositor core registered that manager for every
session; but sandboxed connections were not restricted to a baseline protocol set and
there was no rule setter to grant extra globals.  A display could not consult a policy
on registry announcement or bind beyond each global's own `visible-filter`.

**Decision.**

1. **Lid events come from logind's combined property, through the existing monitor.**
   `cl-compositor-framework/src/dbus.lisp` extends its wire support with variants,
   arrays and the dict entry needed for `PropertiesChanged` (`a{sv}` plus `as`) and reads
   a `v` reply for `Properties.Get`; `logind.lisp` subscribes to the manager's
   `PropertiesChanged` on `/org/freedesktop/login1`, reads `Manager.LidClosed` once when
   the monitor opens (so a session started while the lid is already closed hears about
   it) and follows each change.  The combined state means a machine with more than one
   lid switch stays closed while any is closed.  A repeated value is ignored.
2. **The framework hook is `CF:LID-STATE-CHANGED (compositor closed-p)`.**  Its default
   logs; rattoon's method logs and runs the configured command through `SPAWN` in this
   session's environment.  `SET-EVENTS :LID-CLOSE ... :LID-OPEN ...` stores each command
   as a word list (a string is split on whitespace, a non-empty list of words is taken
   as written, NIL runs nothing); an omitted key resets to NIL in the call and
   `BEGIN-CONFIGURATION` resets both before a reload.  Unknown keys and malformed
   commands are refused by name.  A session with no logind monitor has no lid events.
3. **The display gains a global policy consulted on announcement and bind.**
   `WAYLAND.SERVER:DISPLAY-GLOBAL-FILTER` is a function of `(GLOBAL CLIENT)` or NIL;
   `GLOBAL-VISIBLE-TO-CLIENT-P` checks it after a global's own `visible-filter`, and
   `wl_registry.bind` refuses a global the policy denies with `invalid_object` before
   allocating the resource.  The manager global's own `visible-filter` still hides it
   from sandboxed registries, and its bind function still answers `nested`; the
   framework policy lets that global reach its bind function for the protocol-specific
   error.
4. **The framework defines the baseline restricted set.**
   `CF:SECURITY-CONTEXT-ALLOWED-GLOBAL-P (compositor context interface)` answers true
   for an ordinary connection (NIL context) and for an allowlist of ordinary-window
   protocols: compositor/subcompositor/shm/seat/output, data-device and primary
   selection, dmabuf, xdg-shell and decoration/tag/content-type, viewporter/fractional
   scale/presentation/tearing/colour/syncobj, activation/idle-inhibit/shortcut-inhibit,
   pointer constraints/relative/gestures, tablet, text-input, cursor-shape and
   background-effect.  A compositor-wide authority -- capture, layer shell, session lock,
   input-method and input-panel, data-control clipboard managers, output management, DRM
   leasing, xdg-output management and the security-context manager (which is left to its
   `nested` bind error) -- is not in the allowlist, and because the allowlist is
   explicit, a protocol added later stays hidden from restricted clients until reviewed.
   `MAKE-COMPOSITOR` installs the display filter that calls this generic.
5. **Rattoon adds `ADD-SECURITY-RULE` / `DEFINE-SECURITY-RULE` as additive grants.**
   Each rule takes optional `:SANDBOX-ENGINE` and `:APP-ID` selectors and required,
   non-empty `:ALLOW-GLOBALS` (a string or list of interface names).  Selectors use the
   window-rule matcher vocabulary but match the whole value: an exact string, a
   whole-value `(:regex ...)` (with its own `:case-insensitive` option) or a list of
   matchers.  A rule with no selector applies to every restricted client and is
   documented as such; unknown keys, empty/ill-typed allow lists and invalid regexes
   are refused by name.  Every matching rule contributes its globals on top of the
   framework baseline; the manager global cannot be exposed.  `BEGIN-CONFIGURATION`
   clears the rules, and grants are checked on registry creation and bind, so a sandboxed
   application is restarted after changing its rules.  The rule list is
   `COMPOSITOR-SECURITY-RULES`; rattoon's method on
   `CF:SECURITY-CONTEXT-ALLOWED-GLOBAL-P` adds matching grants and calls the framework
   method for the baseline.

**Consequences.**  A laptop lid closing or opening can run a configured helper through
logind's own combined state, including the state present at session start, without a
separate udev backend; `SET-EVENTS` is reset by a reload and validates commands by name.
Sandboxed Wayland connections now receive only the ordinary-window baseline by default
rather than seeing every global except the security-context manager; a configuration
can grant extra protocols to a matching sandbox engine/application with an explicit
name list, and a client that guesses a hidden global's numeric name is refused as well
as not being told about it.  Existing configurations with no new keys are unchanged
except that sandboxed clients see the restricted baseline.  Known limits: no real
sandbox engine or lid switch was exercised, the D-Bus additions cover the types the
logind subscription uses rather than being a general binding, the lid property is read
at monitor open and on changes only (there is no polling fallback for a bus that never
sends `PropertiesChanged`), and no hardware/VT/GPU/real-client gate was run.

**Evidence.**  `wayland.test.dbus` adds `arrays-and-variants-round-trip` and
`a-variant-property-reply-decodes`.  `wayland.test.logind` updates its scripted broker
for four AddMatch calls and the initial `LidClosed` read, and adds
`the-lid-state-runs-the-hook-on-open-and-on-change` (initial open, close, duplicate close
ignored, open).  `wayland.test.config` adds
`set-events-configures-lid-commands-and-resets` (string and list commands, both run with
the session environment, omitted key and reload reset, invalid command/unknown key
refusals) and `security-context-rules-grant-globals-and-reset` (baseline, additive grant,
whole-value engine mismatch, ordinary connection unrestricted, reload clear and
validation refusals).  `wayland.test.security-context` adds
`a-display-global-filter-hides-and-refuses-a-guessed-bind` and
`a-sandboxed-rattoon-client-gets-the-baseline-and-a-rule-grant` (real headless rattoon
session and raw Wayland client: baseline globals announced, restricted globals hidden and
a guessed bind refused as `invalid_object`, granted data-control global announced,
manager hidden).  Targeted `./scripts/run-tests.sh config security-context logind dbus`:
**4 suites, 152 tests, 0 failed, 0 skipped — PASSED**.  Full suite: **62 suites, 1988
tests, 0 failed, 0 skipped — PASSED**.  `./scripts/check-loads.sh` loads all six systems
and reports `purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `--check-config` reports `loaded` for both the shipped
`rattoon/config/init.lisp` and the user `~/.config/rattoon/init.lisp`, and for a scratch
file exercising `SET-EVENTS`, `ADD-SECURITY-RULE` and `DEFINE-SECURITY-RULE`
(`/tmp/phase83-config-check.lisp`); `git diff --check` is clean.  No hardware, VT, GPU or
real-client gate was run.
