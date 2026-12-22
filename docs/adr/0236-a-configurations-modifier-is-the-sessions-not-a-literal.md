# D236 — A configuration's modifier is the session's, not a literal

**What was wrong.**  The shipped map is Super.  That is right on a TTY, where rattoon owns
the keyboard, and wrong nested: Umbriel -- and every other parent -- takes Super for its
own bindings and never passes a press with Super down to the child, so inside a nested
window the whole map was silent.  The reverse edit was the one made by hand: the live
configuration was rewritten to Alt, which works nested and is not the desktop convention on
a TTY, and one file cannot be both.

**The decision.**  The configuration computes its modifier when it is loaded, from the
session it is being loaded into, and every binding goes through it.

```lisp
(defparameter *prefix*
  (if (and *session* (eq (session-mode *session*) :drm)) "Super" "Alt"))

(defun key (chord) (format nil "~A+~A" *prefix* chord))
(define-key (key "Return") (launch "kitty"))
```

`SESSION-MODE` is the session's own answer: `:DRM` is a session that took a VT and with it
the machine's keyboard, so the prefix is Super; `:NESTED` runs inside a compositor that
already holds Super, so it is Alt; a `:HEADLESS` session has no keyboard and takes Alt so
that `--check-config`, which loads a file with no session at all, gets the same answer.  The
choice is `DEFPARAMETER` rather than `DEFVAR` so a reload recomputes it -- a derived value
should not survive the file that derived it -- although a running session's mode cannot
change, so in practice a reload reads the same answer.

**The floating layer takes a second modifier.**  `PREFIX+Alt` is the nudge and
`PREFIX+Alt+Shift` the resize, which is Super+Alt and Super+Alt+Shift on a TTY.  Nested,
prefixing Alt with Alt is not a chord, and `Alt+arrow` already focuses, so that layer uses
`PREFIX+Ctrl` instead: `(key2 "Left")` is `Super+Alt+Left` or `Alt+Ctrl+Left`.  This is the
same split the hand-written nested map had used, now derived instead of copied.  The
master-ratio adjustments keep `PREFIX+Ctrl+h/l` in both modes because Ctrl is already their
modifier and does not collide with the floating arrows.

The shipped file also binds `PREFIX+Shift+Escape` to `quit`.  It did not need to before:
the built-in `Alt+Escape` quit was never shadowed while the file's bindings were all Super.
Nested, the file's `PREFIX+Escape` lock lands on `Alt+Escape` and takes that key, so the map
has to offer the command somewhere of its own or a nested session with the shipped file
could not end itself.  `Alt+Escape` still quits on a TTY, untouched.

**What this supersedes.**  The shipped file's literal `Super+` bindings (D190, D191) and
the live configuration's literal `Alt+` bindings.  Both now define `*prefix*`, `*floating*`,
`key` and `key2` in the same words, so the file that a fresh session reads and the file a
person edits are one map with one rule.  The built-in Alt map is unchanged and still sits
underneath: on a TTY session `Alt+Escape` still quits after the file has taken
`Super+Escape` for the lock.

**Evidence.**  The shipped file and the live file were each loaded into a headless
compositor with `RATTOON:*SESSION*` bound to a `:DRM` session and then a `:NESTED` one, and
the binding table read back.  DRM: `q` 64 close, `q` 65 quit, `x` 65 kill, `Left` 64 focus,
65 move, 72 nudge, 73 resize, `h` 68 master ratio, `r` 68 reload.  Nested: the same keys at
8, 9, 12 and 13 (`Alt`, `Alt+Shift`, `Alt+Ctrl`, `Alt+Ctrl+Shift`), with `Alt+Left` still
focus and `Alt+Ctrl+Left` still the nudge -- no chord doubled.  A static scan of each file
finds no duplicate chord within a mode (72 in the live file, 69 in the shipped one).  The
`wayland.test.init` suite loads the shipped file against a `:DRM` session for the Super map
and a `:NESTED` one for the Alt map, including that `Alt+Ctrl+Left` is the nudge and nothing
is answered on Super; both configurations pass `--check-config`.
