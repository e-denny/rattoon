# D167 — Idle inhibition is state now, policy when there is an idle timer

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `idle-inhibit`, version 1

The protocol order after layer-shell put `idle-inhibit` next.  It is the smallest protocol
in the desktop set: a client creates an inhibitor for one of its surfaces, and while the
inhibitor lives the compositor should not blank, dim, lock or power down the output that
shows it.  There are no events, no error enum and no double-buffered state -- the object's
existence is the request -- so the interesting decisions are where the state lives and
what the compositor can honestly do with it before it has an idle timeout.

**An inhibitor is not a role.**  Any surface may have one: a toplevel playing a video, a
layer surface showing a presentation, or a bare surface a client maps for itself.
`create_inhibitor` therefore checks only that the surface belongs to the same connection;
it does not ask for a role, and it does not link the inhibitor from the surface's shell
slot.  The live set is a list on the `wl_surface`, because that is the question the
compositor asks, and more than one client object may inhibit the same surface.  The
manager keeps its own list only so that destroying it can unlink the objects from it.

**The inhibitor outlives its surface, but stops inhibiting.**  The protocol says an
inhibitor is not honoured while its surface is destroyed, unmapped, hidden or occluded, and
takes effect again if the surface becomes visible.  Destroying the client's inhibitor
resource when the surface dies would be wrong -- the client still owns the id and must be
able to destroy it -- so the server clears the inhibitor's surface pointer and marks it
inert, while the object stays in the client's table.  `surface-destroyed` is the new
server hook for referrers that are not roles; it runs after the role's lost hook and before
the buffers are released.

**A manager's destructor leaves its children alone.**  `zwp_idle_inhibit_manager_v1.destroy`
destroys the manager and nothing else, as Wayland constructors generally do; the inhibitors
survive and keep inhibiting, with their manager pointer cleared so nothing can write to the
dead id.  This is the same shape as the layer shell's manager, and it is what lets a client
create and keep inhibitors across a manager it no longer needs.

**The compositor's answer is a query, not a counter.**  `surface-idle-inhibited-p` is true
when a surface is mapped and holds at least one live inhibitor.  Mapping is part of the
answer because the protocol makes visibility a condition of honouring the request; this
implementation checks mapping and not occlusion, because the framework has one output and
no occluded-surface model.  `cf:idle-inhibited-p` asks the question of every surface
committed to a headless compositor, which is the form a policy wants.

**What this slice does not do.**  There is no idle timeout, screen blanking, dimming or
session-lock flow yet: nothing consults `idle-inhibited-p` outside the tests.  The protocol
state, the surface-lifetime handling and the query are real and tested; the timer that
would make an inhibitor observable is the session item in the roadmap, and when it lands it
reads this answer rather than reimplementing the condition.  Advertising the global before
that timer exists is deliberate: a client may inhibit whenever it likes, and the state must
be correct before the policy is added, not retrofitted under a live timer.

**Landed.**  `cl-wayland-protocols` generates `idle-inhibit-unstable-v1` from the vendored
XML.  `cl-wayland-server/src/idle-inhibit.lisp` holds the global, the manager, the
inhibitor, destruction, surface loss and `surface-idle-inhibited-p`; `objects.lisp` holds
the two classes and the surface's inhibitor list; `surface.lisp` adds the
`surface-destroyed` hook.  `cf.backend.headless` advertises the global and
`src/idle-inhibit.lisp` answers `idle-inhibited-p`.  Ten tests cover the advertised
version, creation and its links, mapping making the inhibitor effective, destroying one of
two, the manager's destructor, surface destruction leaving a legal but inert inhibitor, a
toplevel carrying an inhibitor without the role being disturbed, the `invalid_object`
refusal of a non-surface, and the headless compositor's answer.  The full suite is 26
suites and 964 tests, all passing.
