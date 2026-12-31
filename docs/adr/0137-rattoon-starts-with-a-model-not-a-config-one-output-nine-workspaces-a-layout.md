# D137 — `rattoon` starts with a model, not a config: one output, nine workspaces, a layout

**Date:** 2026-12-02
**Status:** implemented, tested and **walked with a real client**: **659 tests, 0 failed**
(20 new in `wayland.test.rattoon`); a headless session maps `weston-simple-shm` into
workspace 1, focuses it, places it at the output's origin, and hides it when workspace 2 is
switched to.
**Slice:** phase 6's core item -- the compositor object, one output, its workspaces, and a
master/stack layout

Phase 6 opens with a choice of order.  The roadmap lists the compositor object before the
layouts, and the layouts before the config; that order is right for a reason worth saying
out loud: a config reader needs something to configure, and a keybinding table needs
commands to bind.  So the first slice is the smallest thing that is unmistakably a
compositor and still fits in one reading: a session that takes clients, puts each new
window in the current workspace of the focused output, and tiles it.

**A workspace is policy state, and it is not the scene.**  A `WORKSPACE` holds a name, an
ordered list of windows, a layout and the window that last had the keyboard.  The scene
already holds a node per window and the framework already keeps a focus stack; both are
answers to different questions.  The scene answers *what covers what*, the focus stack
answers *who is next when the focused window closes*, and the workspace answers *which
windows are shown together and in which slot*.  Keeping the three apart is what lets a
workspace be hidden without destroying its windows and shown again with its order and its
focus intact, and it is why switching workspaces is a visibility change plus a re-layout
rather than a remove-and-re-add.

**The layout is arithmetic and nothing else.**  `LAYOUT-RECTANGLES` takes a layout, an
output size and a count, and returns rectangles; it never touches a node, a client or a
protocol.  All of the ways a tiling can be wrong -- a ratio that leaves the stack a
negative width, a gap counted once instead of between every pair, a master count larger
than the number of windows -- are then wrong on numbers, in a unit test, instead of wrong
on a screen.  `APPLY-WORKSPACE-LAYOUT` is the bridge: it moves each node to its slot's
origin and asks the client for the slot's size.

**A window's size belongs to the client, and the compositor can only ask.**  The position
is set directly; the size is a configure, and the client answers by committing a buffer.
`PLACE-WINDOW` asks only when the toplevel's last configure is not already this size, and
the server coalesces a configure to one send per cycle (`REQUEST-TOPLEVEL-SIZE`), so a
workspace switch with three windows does not queue nine allocations.  This is also why the
slice's demo is honest before any client honours a configure: a window that ignores the
size is composited at its own size, in its slot's corner, not stretched.

**The framework prunes the scene during the render pass, so policy must prune too.**  A
closed window leaves `COMPOSITOR-SURFACES` when the next frame is drawn, which keeps the
destroy out of the middle of the render walk.  A workspace that only learned about windows
at map time would keep a slot for a surface that no longer exists, and the layout would
leave a hole.  `PRUNE-WORKSPACES` is the matching half, run after each cycle: it removes
dead surfaces from every workspace, re-lays the current one out, and hands the keyboard to
the workspace's remembered window when that is still a live one.  The cost is a scan of a
small list per cycle; a hook in the framework would be cheaper, and this is the slice that
says so before adding one.

**What the slice deliberately leaves out.**  The session is headless.  Nested and DRM
sessions, crash-safe shutdown and the state file are the rest of the roadmap's first core
item; the output/workspace split is already the shape those need, because a second output
is another `RATTOON-OUTPUT` in a list rather than a rewrite.  There is no config reader,
no rules, no scrolling layout, no launch binding and no eval channel yet: `rattoon:main`
takes five options and the running image is reached by attaching a REPL.  The default
socket name is `rattoon-1`, not `wayland-0`, for the same reason tinywl uses `tinywl-1`:
the session this compositor is developed inside very likely owns `wayland-0`.

**The lesson.**  A workspace and a scene are both lists of windows, and the temptation is to
make one the other.  They diverge at the first question either cannot answer: a hidden
workspace is not in the scene, and a popup is in the scene but in no workspace.  The slice
spends two small classes and a scan per cycle to keep them separate, and the payoff is a
model where hiding, showing, reordering and focusing are each one function with one
meaning.

**Amended by D342.** The default workspace set is now one empty dynamic workspace instead of nine fixed workspaces, and an output owns its workspaces directly (D342).
