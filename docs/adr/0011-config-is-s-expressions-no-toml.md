# D11 — Config is s-expressions; no TOML

**Status:** accepted (user requirement)

**Context.** Umbriel uses live-reloaded TOML because its users expect it. In Lisp, an
s-expression config is read by `read`, validated as data, macro-expandable, and can *be*
code: keybinds can call named commands, layouts can be parameterised. TOML would mean a
parser dependency and a second configuration language underneath the first.

**Decision.** `~/.config/rattoon/init.lisp` is the canonical config. It is a list of
declarative sections (`output`, `layout`, `bind`, `device`, `rule`, `layer-rule`, `startup`,
`env`), read with `*read-eval*` bound to `nil` in a dedicated package, validated against a
per-section schema, and applied atomically with rollback. Keybindings reference *registered
commands* (with data arguments), not arbitrary evaluation. Arbitrary Lisp in the config is
available only behind an explicit `(enable-lisp-config)` opt-in.

Design details in [`docs/config-and-control.md`](docs/config-and-control.md).

**Consequences.** No TOML parser; config is inspectable (`(rattoon:current-config)`),
diffable, and reloadable with precise diagnostics (line numbers, unknown keys, range
errors). The REPL and the config speak the same language. Umbriel users need a translation
table; a TOML compatibility reader is explicitly **not** planned, because it would
reintroduce the second language. Security posture: a config file is trusted input from the
user's own home directory, but it is still read as data by default, so a stray paste cannot
execute code.
