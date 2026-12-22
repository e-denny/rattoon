# D195 — A file names the session's spacing and who draws the chrome

**What a person asked for.**  A gaps width, and client-side decorations on or off.  The
third group of the configuration slice, after output and keyboard (D193) and the pointer
(D194).

**The spacing.**  A `(gaps :width N :margin M)` section is the session's spacing: `:width`
is the space between neighbouring frames, the layout's `:gaps`, and `:margin` the space
between the outer frames and a region's edge, which is the layout's `:margin`.  The
fallback happens where a spec becomes a layout: `layout-from-spec` fills a spacing the
spec does not name from the compositor, and keeps the one it does, so `(region left :layout
:dwindle :gaps 2)` is two pixels in a session that says eight, and `:margin 0` written in
a file is a statement rather than silence.  The alternative -- baking zeros into every
spec, which is what D193's parser did -- cannot tell "no gaps" from "not said", so the
zeros moved out of `layout-spec` and `merged-layout-spec` and into the one call that knows
the session.  The section rides in the layout signature, so editing it alone rebuilds every
group's layout and re-spaces the screen; a group created later inherits from its region's
layout, which already carries the spacing.

**Who draws the chrome.**  `(decoration :client-side t)` says the session expects its
clients to draw their own decorations.  It is a key of the `(decoration ...)` section only,
not of `(rule ...)`: it is a statement about the protocol answer every client receives, and
a rule that changed it would promise a per-window mode the compositor had already answered
for.  The framework gained the answer hook: `toplevel-decoration-mode-answer (surface
toplevel requested)` is asked by `get_toplevel_decoration`, `set_mode` and `unset_mode`, the
default agrees with the client and answers `:server-side` when the client asked for
nothing, and rattoon's method answers `:client-side` for every window in a session that
asked for it.  The mode in force is recorded on the toplevel next to the requested one, so
the frame follows the answer and not the request -- otherwise a client whose `server-side`
request was answered `client-side` would get the compositor's bar over its own header bar.
The chrome itself needs no new rule: `:bar :auto` already draws no bar for a client whose
answer is client-side, so `:client-side t` with the shipped decoration is a session of
undecorated windows with their borders.  `:bar :always` still draws a bar (the person asked
for one), and a client that cannot negotiate decorations keeps one, because only the
compositor can give it a title.  Applying a configuration that changes the expectation
answers the windows already on screen again, through `answer-decoration-modes`.

**A guard for the section forms.**  D194 found that `rattoon.config` had no `keyboard`
macro; this group could have repeated it with `gaps`.  Both are macros now, and a test
walks the schema and asks for each section's `macro-function`, so the schema and the macro
namespace cannot drift again without a failing test naming the section.

**Shipped file and docs.**  `rattoon/config/init.lisp` says its spacing once with a
`(gaps ...)` section instead of on every layout line, and records what `:client-side t`
would do; `docs/config-and-control.md` gains the spacing bullet, the `:client-side` bullet
in the decoration section and the two sections in its sample and schema list; the framework
and roadmap docs carry the answer hook and the two settings.

**Evidence.**  Three configuration tests (a decoration section expecting client-side
decorations, including that a rule may not; a gaps section kept, and refusals for each type,
an unknown key and a second section), five rattoon tests (the session's spacing reaches every
layout that names none and insets the client, a region's own gaps win, editing the section
re-spaces, the negotiation is answered from the session, and the mode in force decides the
bar), one init test (every schema section is a macro a file can write), and three new
assertions in the server's decoration test (the mode in force after the default answer, a
client-side answer, and unsetting).  The re-answer of windows already on screen is not
unit-tested: a negotiated decoration object needs a client, which the rattoon tests do not
have.  Suite: 41 suites / 1290 tests green; loads and purity green.
