# D205 — A vanished output's windows come back with it, and the tree stays configuration

**What a person asked for, and the two answers that shaped it.**  The roadmap line reads
"hotplug restore of group→output mapping, and a region tree in the state file".  D192
already files a vanished output's windows onto the first screen so nothing is lost; what it
does not do is remember where they came from.  The two halves were put to the person
because the second contradicts the decision log: D143, D149 and D150 all say a region tree
is structure the configuration describes and must not be written to the state file.  The
answers were to keep the tree out of the state file and to bring the windows back
automatically, so this slice does the mapping and drops the other half rather than
reversing three decisions.

**Remembering is memory, not state, because a client is not.**  The compositor keeps one
entry per output name: the group the output was showing, and for every client the names of
the region and group it was in.  It cannot be the state file: a file outlives the clients
it would have to name, and restoring a window means moving a live surface, not reading a
symbol.  What the state file should keep -- which group each present output shows -- it
already keeps (D138), so a restart still shows the groups it showed; the mapping from a
group to a screen between a cable going out and coming back lasts one session, which is
exactly the span in which the client exists.

**Where it is written and read.**  `REMEMBER-OUTPUT-WINDOWS` runs in `remove-output` before
its clients are filed away, so the entry is the arrangement the screen had and not the one
it was moved to.  `RESTORE-OUTPUT-WINDOWS` selects the recorded group on the returning
output's primary region and moves each remembered client to the same-named region and
group, falling back to the primary region and then to that region's selection when a name
no longer exists.  A client that closed while the monitor was away is skipped; a client the
person filed elsewhere in the meantime is moved back, because coming back is what the
recording is for.

**The ordering that makes the names right.**  `add-output` restores by default, which is
what a REPL call and a test want.  A VT screen that appears has a tree to install first --
the file's block for that connector, or the default one-region screen -- and the region and
group names a window goes back to are that tree's, not the default tree the output object
starts with.  So `add-vt-screen` passes `:restore-windows nil` and calls
`RESTORE-OUTPUT-WINDOWS` after `INSTALL-OUTPUT-REGION-TREE`: without the keyword, a window
remembered on a region called "right" would be sent to the primary region because the
default tree has only one, and the install that follows could not recover it.

**What a returning window loses.**  It comes back as a tile in its group, not as the
floating frame it may have been: a floating rectangle is geometry the layout does not keep
and this record does not carry it.  In a `:tags` region a client that belonged to several
groups is recorded once per group and put back in each; in a `:desktops` region it can only
have been in one.  Focus is not restored -- the output is placed, not necessarily focused,
and `assign-client` moves the windows without stealing the keyboard.

**Evidence.**  Two new tests: a window assigned to group 2 of a second output, removed with
it, and found again in the returning output's group 2 rather than the first screen's; and
an output showing group 3, removed and added again, showing group 3.  Suite: 43 suites /
1342 tests green; loads and purity green.

**Not in this slice.**  Floating geometry and focus restoration, remembering a window's
output across a session restart (the client does not survive it), and the live two-monitor
walk -- the only connector on this machine is HDMI-A-1, so the walk stays a harness rather
than a claim.

**Amended by D342.** Remembered output windows remain in memory; on removal all workspaces of a vanished output move together to the surviving output, and there is no state file (D342).
