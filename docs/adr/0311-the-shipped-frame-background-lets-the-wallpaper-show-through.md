# D311 — The shipped frame background lets the wallpaper show through

**Date:** 2026-12-27
**Status:** accepted; config reload check only.
**Slice:** shipped configuration (`rattoon/config/init.lisp`)

**Context.** Blur and transparency landed in D251 and D299, but the shipped frame
background `#1e1e1ee6` is 90% opaque.  A translucent client such as kitty with
`background_opacity 0.88` multiplies its own transparency with that 10%, leaving about
1% of the wallpaper visible — the user reported almost no desktop picture through kitty.

**Decision.** The shipped `SET-DECORATION` uses `:background-active "#1e1e1e33"` and
`:background-inactive "#18181833"` (20% alpha), so a terminal with
`background_opacity 0.70` still shows roughly a quarter of the blurred wallpaper.  The
same values are used in the user's `~/.config/rattoon/init.lisp` and kitty's
`background_opacity 0.70`; the blur policy and kitty blur rule stay as in D299.

**Consequences.** Translucent windows and their frame chrome show the wallpaper and
blur clearly while the dark tint and border keep text readable.  The built-in defaults
in code are unchanged; a configuration that names no frame background keeps the
previous picture.

**Evidence.** `./scripts/rattoon.sh --check-config rattoon/config/init.lisp` and the
user file load cleanly; `docs/config-and-control.md` documents the alpha multiplication.
