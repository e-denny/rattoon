# D230 — A command line with no mode takes the screen

**What was wrong.**  `rattoon` typed at a text console started and drew nothing.  With no
mode, `parse-arguments` asked one question -- does WAYLAND_DISPLAY name a live socket --
and answered `:nested` when it did and **`:headless`** when it did not.  On a TTY there is
no parent, so the answer was the test backend: the session ran for real (it took the
socket, ran the startup hook, started `swaybg`, answered Alt+Escape) and drew every frame
into memory.  The first thing a person sees from a console is a compositor that appears to
work and shows nothing, which reads as a rendering bug rather than as the wrong mode.

**The fix.**  `DEFAULT-MODE` replaces the inline question and answers one of two modes:
`:NESTED` beside a live parent and `:DRM` otherwise.  A session either runs inside the
compositor it was started from or takes the screen, because those are the two things a
person starting a compositor means.  `:HEADLESS` -- memory, injection input -- has to be
asked for by name, which is what it already said about itself in the usage text.  The
seat-refused message stops advising `--drm`, since that is now what `rattoon` does by
itself, and names `--headless` as the way to run without a seat.

**Why not fall back to headless when the seat is refused.**  It was the obvious way to
avoid turning a working invocation into an error, and it is the bug again with a warning
in front of it: a machine whose seat is not available would draw nothing, and the person
would have to read the log to find out.  A refused seat is a session that cannot do what
was asked, and saying so is the answer.  The refusal also costs nothing to reach -- it
happens before anything is programmed -- so the error is the first thing printed.

**Evidence.**  `the-command-line-takes-the-screen-when-there-is-no-parent` in
`wayland.test.rattoon`: `DEFAULT-MODE` with a parent answers `:nested`, without one
`:drm`, a bare command line never answers `:headless` (the assertion is written as a
member test, so it holds on a machine with a parent and on one without), and a
WAYLAND_DISPLAY naming a socket that is not there is not a parent.

Run here with WAYLAND_DISPLAY unset, which is what a TTY looks like, on a machine whose
seat is already owned by the session it was started from:

```
$ env -u WAYLAND_DISPLAY ./scripts/rattoon.sh
rattoon: a VT session needs a seat this user may take, and this one was refused
(session open-seat failed: Function not implemented (errno 38)): start rattoon from a
text console, not from inside a compositor that already owns the screen (--headless
draws into memory and takes no seat)
```

before, the same command line started a headless session and drew nothing.  The VT path
itself is exercised on the machine's own console, not here.  Suite: 43 suites / 1284
tests green.
