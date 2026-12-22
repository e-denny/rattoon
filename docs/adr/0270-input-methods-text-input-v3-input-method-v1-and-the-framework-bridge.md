# D270 — Input methods: text-input-v3, input-method-v1 and the framework bridge

**Context.**  The next Phase 7 item was input methods: applications describe a focused
text field with `zwp_text_input_manager_v3`/`zwp_text_input_v3`, and an input method
client binds `zwp_input_method_v1` to receive a context and compose text into that
field.  The text-input and input-method XML were vendored but not compiled, there was no
server state machine for either side, and no compositor code linked a text input to an
input method.

**Decision.**  Implement `text-input-unstable-v3` at version 2 and
`input-method-unstable-v1` at version 1, with the bridge between them in the framework.

1. **Server text-input state machine in `cl-wayland-server/src/text-input.lisp`.**
   `zwp_text_input_manager_v3` makes one `zwp_text_input_v3` per `wl_seat`, validating
   that the seat belongs to the same connection.  Text-input focus follows the seat's
   keyboard focus: `text-input-focus-changed` is called from `set-keyboard-focus` after
   the keyboard leave/enter events and sends leave to the old client's text inputs and
   enter to every text-input object of the client owning the new surface, invalidating
   pending and current state on both transitions.  A text input created while its
   client's surface already has keyboard focus receives enter at creation.  Requests
   without a focused surface are ignored until the next enter.

   State is double-buffered: `set_surrounding_text`, `set_text_change_cause`,
   `set_content_type`, `set_cursor_rectangle`, `set_available_actions`, `enable` and
   `disable` modify pending state; `commit` applies it atomically, increments the
   object's commit count and sends `done` with that count.  Only one text input per seat
   can be enabled: an `enable` when another is already enabled is ignored, and a commit
   that loses the race sees the other enabled and drops the pending enable.  The change
   cause resets to `input_method` after a commit.  Version 2's `set_available_actions`
   parses the little-endian u32 array, rejects `none`, duplicates and unknown actions
   with `invalid_action`, and stores the accepted values; action, language, preedit_hint
   events and the panel show/hide hints are implemented.  The version-2 cursor rectangle
   is two-stage: `commit` moves the pending rectangle to a committed copy and the focused
   surface's next `wl_surface.commit` applies it (through `text-input-surface-committed`
   in `apply-surface-commit`); a version-1 client's commit applies it directly.  A
   committed enable or disable and a focus change invalidate both cursor rectangle
   stages.  `send-text-input-preedit-string`, `-commit-string`, `-delete-surrounding-
   text`, `-done`, `-action`, `-language` and `-preedit-hint` are the compositor's event
   seams; destroy and manager-destroy lifetimes leave the other objects working as the
   protocol requires.
2. **Server input-method state machine in `cl-wayland-server/src/input-method.lisp`.**
   `zwp_input_method_v1` has no manager request, so the global is bound directly and the
   bound object joins `display-input-methods`.  `send-input-method-activate` creates a
   server-allocated `zwp_input_method_context_v1`, links it to the text input the
   compositor passes through `:text-input`, sends `activate`, and
   `send-input-method-deactivate` sends `deactivate` and marks the context inactive.
   Context events are sent through `send-input-method-context-surrounding-text`, `-reset`,
   `-content-type`, `-invoke-action`, `-commit-state` and `-preferred-language`;
   `commit-state` records the serial a client echoes.  Context requests decode and record
   pending state where the old protocol says it is consumed: preedit styling and cursor
   belong to the next preedit_string, delete_surrounding_text and cursor_position belong
   to the next commit_string, and `grab_keyboard` creates the requested `wl_keyboard`
   resource (at version 1) even on an inactive context.  Every request calls a compositor
   hook (`input-method-commit-string` and friends) with a do-nothing default.  The
   `zwp_input_panel_v1`/`zwp_input_panel_surface_v1` interfaces are implemented as surface
   roles: one panel object per wl_surface, `:toplevel` with output and position or
   `:overlay`, with `input-panel-surface-toplevel`/`-overlay` hooks and a
   `:input-panel` role name.  `input-methods-on-display` prunes destroyed input method
   objects.
3. **Framework bridge in `cl-compositor-framework/src/input-method.lisp`.**  The headless
   compositor advertises the text-input manager, the input-method global and the input
   panel global, and keeps `compositor-input-method-contexts` as a list of
   (context . text-input) pairs.  When `text-input-committed` sees a focused enabled text
   input it activates a context on the first live input method and sends surrounding
   text, content type and commit_state; a later commit resends the state with a fresh
   serial, adding `reset` when the change cause is `other`.  It deactivates the context on
   a disabled commit, on focus loss (`text-input-focus-noted` with NIL) or on text-input
   destruction (`text-input-gone`).  On the input-method side,
   `input-method-commit-string` and `input-method-preedit-string` check the request's
   serial against the context's latest commit_state and drop stale ones; a matching
   commit translates a pending delete_surrounding_text span (index relative to the
   cursor, split into text-input's before/after byte lengths) and commit_string into
   text-input events flushed by `done`, and a matching preedit translates preedit_cursor
   into cursor_begin/cursor_end and flushes with `done`.  Destroying a context removes the
   association so the next commit activates a fresh one.
4. **Tests and docs record the contract.**  `tests/unit/text-input.lisp` (18 tests) pins
   the global version, seat link, enter on focus and on creation, focus change
   invalidation, commit state and serial accumulation, the staged version-2 rectangle
   against the version-1 immediate path, version-1 refusal of version-2 requests, disable
   clearing and rectangle invalidation, focus-less request ignoring, one-enabled-per-seat
   enforcement, two-client focus gating, available_actions validation and buffering, the
   version-2 event fields, panel hints and manager/object destruction.
   `tests/unit/input-method.lisp` (15 tests) pins the globals, direct binding, activation
   with state, enable without an input method, preedit/cursor and delete/commit
   translation, cursor-relative delete splitting, reset only for an `other` cause, stale
   serial rejection, deactivation on disable, focus loss and text-input destruction,
   context destruction and replacement, pending request recording with `grab_keyboard`,
   and the input panel role state.  `docs/framework.md`, `docs/roadmap.md` and `PLAN.md`
   describe the modules and the bridge.

**Consequences.**  An input-method client that binds `zwp_input_method_v1` receives a
context when the focused application text input enables, with its surrounding text,
content type, change resets and commit-state serial, and its serial-matched commit and
preedit requests reach the application as text-input events and `done`; an application
that binds `zwp_text_input_manager_v3` at version 2 can enable, disable, describe its
field and receive text-input events.  Known limits: no real input-method client or
on-screen keyboard has been exercised; the input panel role is recorded and advertised
but the framework has no placement policy for panel surfaces; key, modifiers, keysym,
modifiers_map, language and text_direction requests are hooks with no keyboard routing;
preedit styling is recorded on the context but not converted to version-2 preedit hints;
the old protocol's reset-commit string and cursor_position have no text-input-v3
equivalent and are dropped or recorded; context serial matching is strict equality; and
a text input that was enabled before any input method bound waits for its next commit to
activate a context on the newly bound input method.

**Evidence.**  `wayland.test.text-input` (18 tests) and `wayland.test.input-method` (15
tests) pass as a 2-suite run of 33 tests; the full suite reports 51 suites, 1518 tests,
0 failed, 0 skipped.  `./scripts/purity-check.sh` reports `purity: ok`.
