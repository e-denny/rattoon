# D20 — The socket lock is `flock(2)`, not a POSIX record lock

**Status:** accepted

**Context.** A compositor has to answer "is another one already using this name?" without a
race, and leave a pid for the session manager. The two candidate locks are `fcntl`'s
`F_SETLK` and `flock(2)`.

**Decision.** `flock(fd, LOCK_EX | LOCK_NB)` on `<socket>.lock`, the holder's pid written into
it, mode 0600, taken *before* a stale socket file is unlinked; socket mode 0700. Teardown
unlinks the socket, releases the lock by closing, then unlinks the lock file.

**Consequences.**

- POSIX record locks belong to the *process*, so two servers in one image — a nested
  compositor, or a test that creates two displays — would both believe they held the name.
  A unit test caught exactly that: the expected `socket-in-use` never arrived. `flock` locks
  belong to the open file description, so the same process conflicts with itself the way a
  second process would.
- The lock is advisory, which is all it needs to be: the socket file mode is the access
  control, and the lock only arbitrates ownership of the name.
- A crashed server leaves its socket file behind; the next server holds the lock, so
  deleting that file is safe and is what it does.
