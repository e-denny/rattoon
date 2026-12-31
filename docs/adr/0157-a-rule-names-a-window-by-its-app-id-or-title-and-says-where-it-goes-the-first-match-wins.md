# D157 — A rule names a window by its app id or title and says where it goes; the first match wins

**Date:** 2026-12-03
**Status:** implemented and tested (**828 tests, 0 failed** overall; 18 new: 11 on the schema
and 7 on placement against a headless compositor).
**Slice:** window rules, the first of the candidates the session's handoff recorded

Every launch went to the focused region's selected group, so a browser could not be told to
open on the group it belongs to and a picture-in-picture window could not be told to float.
The configuration's schema refused `(rule ...)` outright; it is now a section like the others,
checked with the same suggestions and referential checks.

**A rule matches on what the client says about itself.**  `:APP-ID` is the client's
`xdg_toplevel.set_app_id`, and `:TITLE` is its `set_title` -- read from the role, not from the
framework's `WINDOW-TITLE`, which falls back to the app id when there is no title; a rule that
matched the fallback would fire on windows it was never written for.  Both compare
case-insensitively, because a title is prose and a capital letter is not worth a window in the
wrong place, and both are exact strings: there are no patterns, prefixes or regular expressions
in this dialect yet.  A rule must give at least one of the two; a rule with neither would take
every launch, so the checker refuses it and says why.

**A rule wins over the focused region.**  The point of writing `:region right` is to send a
window there while the pointer and the keyboard are somewhere else; the first rule in file order
that matches decides, and a later rule never overrides an earlier one, which is why a file that
repeats a matcher is refused (the second could never apply).  A name the running tree does not
have is ignored rather than fatal: a rule outlives a configuration change, and a launch is a bad
place to raise an error.  With the region decided, `:WORKSPACE` names a group of *that* region
and falls back to the group the region is showing; with no rule at all the answer is exactly
what it was before this decision, which is what keeps the default path testable and unchanged.

**A rule's `:LAYOUT` is the destination group's layout.**  A layout is per-group state
(D148, D152), so the rule sets it on the group it sends the window to and the next window the
rule sends there is arranged the same way.  That is also how a rule asks for a floating group;
`:FLOAT t` is the different, narrower request and uses D156's floating frame: this window is not
in the arrangement, but the rest of the group still is.

**Where the rules live.**  `PARSE-CONFIG` produces them, `APPLY-CONFIG` stores them on the
compositor (`COMPOSITOR-RULES`) rather than reaching through its `CONFIG` slot, because
placement must not depend on which configuration object is current, and `MULTIPLE-VALUE-BIND`
free of the config package's types keeps `on-new-toplevel` in `compositor.lisp` where the
placement policy already was.  Rules are consulted when a window maps and never afterwards, so
applying a configuration does not move the windows already on screen; `:reapply` is not in the
schema, so a file cannot ask for that yet either.

**Not done.**  No `:output`, `:size`, `:opacity`, `:state` or `:reapply`; no layer-shell rules
(`layer-rule` is still refused); no pattern, prefix or regular-expression matching; nothing
matches on a client's class or transient-for parent, because neither is published yet; and a
rule cannot put a window on another output's region tree because there is no `(output ...)`
section (per-output trees remain unimplemented).  No rule has been exercised against a real
client: the app id and the title are read from faked toplevels in a headless session.

**Amended by D342.** The rule model is unchanged, and its workspace selector accepts a workspace name or positive number instead of a region/group pair; `:region` was removed.
