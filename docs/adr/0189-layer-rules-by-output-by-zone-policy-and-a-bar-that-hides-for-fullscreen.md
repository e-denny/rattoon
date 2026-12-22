# D189 — Layer rules by output, by zone policy, and a bar that hides for fullscreen

**What D180 left open.**  D180's layer rule was `(:namespace NAME :layer LAYER)` and
nothing else: one bar's namespace could be put in one layer, the client's exclusive zone
was always honoured, and the roadmap's "smart-hide bars" had no mechanism.  D181 made
every other layer decision per output; the rule was not.

**Three keys.**  `:OUTPUT` names a connector, so two bars with one namespace can be
configured differently; NIL or `"*"` means every output, and the comparison is against
the output the surface is on, case-insensitively because a connector label comes from the
card.  `:EXCLUSIVE` decides whether the client's zone counts: absent or true keeps it, NIL
ignores it, which is what a panel that draws over the layout means.  The checked rule
records `:CLIENT` or `:IGNORE` rather than a boolean, because a key that is absent and one
that is NIL do not mean the same thing.  `:HIDE T` is smart hide: while a *visible* window
on the surface's output is fullscreen, the bar is hidden and its zone stops counting; it
comes back when fullscreen ends.  A fullscreen window in a group nobody is looking at does
not hide anything, because the bar is hiding for a window a person can see.

**The seams, and why they are in the framework.**  Two generics join the policy to the
protocol: `effective-exclusive-zone (compositor layer-surface)` (default: the client's
number) and `layer-surface-hidden-p (compositor layer-surface)` (default: NIL).  The
usable area, the surface's own placement and the arrangement all read them, so a hidden
bar's pixels and the space it reserves change in the same arrangement -- a bar that is
invisible but still reserves thirty pixels would be a hole at the top of every layout.
The framework hides and shows the node in `arrange-layer-surfaces`; rattoon answers the
two questions from its rules and from a fullscreen window on the same output.

**The trigger.**  Fullscreen is the framework's decision (D181), so rattoon advises
`toplevel-fullscreen-requested` and `toplevel-fullscreen-ended` and calls
`refresh-layer-layout`: arrange the layers, recompute the usable area, place the windows.
One arrangement keeps the pixels, the zone and the layout from disagreeing for a frame.

**Evidence.**  Four new tests (three in `wayland.test.rattoon`, one in
`wayland.test.config`): a rule that names an output applies only there, a rule with
`:exclusive nil` leaves the whole output usable while the client still asks for its zone,
and a smart-hide bar disappears and releases its zone for a fullscreen window and returns;
the config test checks the three keys' checked values (including that an absent
`:exclusive` means `:CLIENT`).  Suite **41 suites / 1221 tests**, loads and purity green.

Live, with real clients -- waybar and weston-terminal in a headless 800x600 session, the
rule `(:namespace "waybar" :layer :top :exclusive :client :hide t)`: the usable area was
`800x570` with the bar up; fullscreen hid the bar's node and the area became `800x600`;
unsetting fullscreen brought the bar back and the area returned to `800x570`.  The
`toplevel-fullscreen-ended` advice alone was enough -- the bar was visible before any
manual refresh.

**What this does not do.**  Smart hide is about fullscreen, not about the pointer: a
bar that slides away when the hand leaves it is the client's business (the protocol has
no hidden state, and the bar is not told it was hidden -- its configure still carries the
size it would have had).  There is no `:exclusive-zone` number to override the client's
own zone with a different one, and no bar-specific reveal edge.  And the VT/DRM backend
still hands the compositor one target, so the per-output rules are proven on headless
outputs; a second physical connector remains the hardware half of D181.
