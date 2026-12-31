# D207 — A rule names a floating window's size, and the checker will not take a dead key

**What the line had left.**  The phase-6 Window management item reads "window rules that name
an output or a size, and `:reapply` for windows already on screen".  Two thirds were already
built: `:output` came with per-output region trees (D162) and is resolved against that
output's tree, and `:reapply` came with the reload work (D188), where applying a configuration
puts the windows a rule names where it says.  Only `:size` was missing, so that is the slice.

**A size needs `:float t`, and the checker says so.**  A tiled window's size is the
arrangement's: the layout divides the region and the frame takes its share, so a `:size` on a
tiled window is a key that can never do anything.  Accepting it would be worse than refusing
it, because the file would look like it said what the window's size is and the screen would
keep saying otherwise.  So a rule with `:size` and no `:float t` is a configuration error,
with the hint that says where a size belongs, and the two keys together are the honest way to
ask for a dialog that opens at a size.

**One parser for a size, and a name clash worth recording.**  `:size` takes the same two
forms `:mode` takes -- `"800x600"` or `(800 600)`, both numbers positive integers -- so the
parsing moved into `PARSE-SIZE-VALUE` and `:mode` calls it too, rather than the two growing
apart.  The first version was called `PARSE-SIZE`, which is also the name of the command
line's `--size` parser in `main.lisp`; `main.lisp` loads after `config.lisp`, so the CLI's
two-value parser silently replaced the checker's and the first test of the feature failed with
a list of one number.  The name is now `PARSE-SIZE-VALUE`, and the lesson is the one the tree
keeps relearning: a `DEFUN` in one file can quietly undo a helper in another, and only a real
run says which one is in the image.

**The placement is the floating frame's rectangle, because that is the state.**  D156 made a
floating frame's `RECT` its whole place and size, so `SIZE-FLOATING-WINDOW` walks the outputs,
regions and groups for the floating frame holding the client, keeps the position the cascade
gave it, sets the size, clamps the rectangle inside the region and applies the layout.  It is
called from `PLACE-NEW-WINDOW` after `ASSIGN-CLIENT` has made the frame, and from
`REAPPLY-WINDOW-RULES` after the rule has put an existing window where it belongs, so a
`(rule ... :reapply t)` that gains a size resizes the window it already has instead of only
applying to the next launch.  A client that is not floating, or has gone, answers NIL rather
than erroring, which is what keeps a rule harmless when its window closed.

**The docs were stale as well as incomplete.**  §5.6 still said `:reapply` "does not exist
yet (D157)" and the "What does not" list still claimed no `:reapply` and no size rule.  The
paragraph now describes `:reapply` as the exception to "a rule is about a new window", with
the region, group, layout, float and size a launch gets and the keyboard left alone, and the
list keeps only a rule that names a layer surface and a state file that remembers a tree.

**Evidence.**  Three new tests: the dialect takes both size forms, refuses a size without
`:float t` with the hint that explains why, and refuses a size that is not two positive
numbers; a rule with a size gives a new floating window that size instead of the client's
request; and a `:reapply` rule with a size resizes a window that is already floating.  Suite:
43 suites / 1348 tests green; loads and purity green.

**Not in this slice.**  A size for a tiled window (refused, above), so a rule cannot pin a
tile; a `:reapply` that turns a tiled window in the same group into a floating one, because
D156's "a client added to a group it is already in stays where it is" blocks the float before
the size could apply -- that is a change to how a move decides float, not to rules; and a
position beside the size (`:position` or a corner), which would be a second rectangle key and
is not what the line asked for.

**Amended by D342.** `:output` remains; `:region` was removed in favour of `:workspace` with a name or positive number, and the state file that remembered a tree is gone (D342).
