# D244 — The overview gives back a press the configuration has bound

**What was wrong.** With the overview up, every key was swallowed: `switcher-key` is asked
before a grab and before the binding table, and `overview-key` answered true for every
press.  So Ctrl+Alt+F1 -- which is a *compositor binding* (`install-vt-bindings`), because
libinput's grab means the kernel never sees the console chord -- did nothing, and neither
did the screenshot binding.  The overview could not be left for a VT and could not be
photographed, and the only way out was Escape.  The stall guard is no help here: the loop
is perfectly healthy, so there is nothing for it to hear as silence, which makes this the
same class of trap D240 was written for and outside what D240 can see.

**The decision.** The overview answers its own keys and yields every other press that
matches a binding in the compositor's table, with the modifier mask as it stands when the
key is pressed (`overview-yields-key-p`, using `binding-for`).  A key nothing is bound to
is still swallowed, so a client the overlay covers is never typed into and no second
overlay can open on top.  The keys the overview answers itself (Tab, j/k/h/l, the arrows,
Return, `c`, Escape) are excluded from the question, so a binding cannot take the overlay's
own keys away from it either.

**Consequences.** The console chord and any other bound key keep working behind the
overlay, which is the property D240 promised and the overlay had quietly taken away.  A
binding that *changes the model* -- a workspace switch, a move -- acts on the screen behind
the overview, and the grid stays as it was computed until it is shown again; the overview
is a view of the model at the moment it opened (D146), and re-showing it computes it again.
That is the price of not owning the keyboard: the alternative is an overlay that can
disable the configuration that started it.

**Evidence.** `wayland.test.rattoon` gains `a-bound-key-still-runs-behind-the-overview`:
with the overview up, Ctrl+Alt+F1 runs the binding registered for it and the overview stays
up; `j` is still the overview's; Escape still closes it.  The walk owed is the reported
one: Super+o, then Ctrl+Alt+F2, then the screenshot key.
