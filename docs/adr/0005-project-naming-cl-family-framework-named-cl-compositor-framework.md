# D5 — Project naming: `cl-*` family, framework named `cl-compositor-framework`

**Status:** accepted (user requirement)

**Context.** A `cl-wayland` name already belongs to Malcolm Still's libwayland binding,
and calling the framework `cl-wlroots` implies a binding.

**Decision.** Umbrella repo `cl-wayland-project`; systems `cl-wayland-core`,
`cl-wayland-client`, `cl-wayland-server`, `cl-compositor-framework`, `cl-tinywl`,
`cl-rattoon`. Lisp packages: `wayland.wire`, `wayland.protocol`, `wayland.server`,
`wayland.client`, `cf` (nickname for `cl-compositor-framework`), `rattoon`.
