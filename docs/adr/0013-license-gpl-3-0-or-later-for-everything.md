# D13 — License: GPL-3.0-or-later for everything

**Status:** accepted (user requirement)

**Context.** The project was initially drafted as MIT. The user wants copyleft instead, so a
compositor built on this framework cannot be closed. Version and scope were decided
explicitly: GPL-3 (not 2) because it is compatible with Apache-2.0 code, carries an express
patent grant and anti-tivoization terms, and is what river, niri and dwl use; "or later" so
the project can move to a future GPL version without tracking down every contributor.

**Decision.** GPL-3.0-or-later for **all** systems — `cl-wayland-core`, `cl-wayland-client`,
`cl-wayland-server`, `cl-compositor-framework`, `cl-tinywl`, `cl-rattoon` — plus the
documentation in `docs/`. One `LICENSE` at the repository root (the canonical GPL-3.0 text,
already committed), SPDX headers in source files
(`;; SPDX-License-Identifier: GPL-3.0-or-later`), and a short notice in each `.asd`.

Vendored protocol XML under `protocols/` keeps its own license: `wayland.xml` is MIT/HPND
and `wayland-protocols`/`wlr-protocols` are MIT. Those notices stay in place next to the
files. MIT → GPL is a compatible direction, so generating GPL code from those XML files is
unproblematic.

**Consequences.**

- Any compositor built on `cl-compositor-framework` is GPL-3.0-or-later. That is the intent:
  the framework is a commons, and improvements to it flow back.
- **Wayland clients are unaffected.** Firefox, kitty, GTK and Qt apps talk to the compositor
  over a socket using a protocol; that is not linking or a derivative work, so no client
  becomes GPL by running on `cl-rattoon`. The same holds for programs that send forms over the
  eval channel.
- Code that may be *copied* narrows: GPL-3 code (river, niri, dwl, sway where GPL) is
  compatible with attribution; GPL-2.0-only code is not, and neither is code with no license.
  The project's stance is still independent implementation — consult, do not transcribe — so
  this mostly affects convenience copying.
- wayflan's BSD-3-Clause is one-way compatible: adapting its code is fine, keeping the notice
  in the file is required.
- Dependencies are unaffected in practice (SBCL is public-domain/BSD, CFFI is MIT, `plump` is
  zlib, `alexandria` is MIT, `closer-mop` is MIT): permissive licenses are GPL-compatible.
- Distribution: any binary we ship (`save-lisp-and-die` image) is conveyed under GPL-3 and
  must come with corresponding source, which this repository is.
- A future decision could relicense a *client* library separately if non-GPL Lisp programs
  ever need it; that would require every copyright holder's agreement, which is why it is
  cheaper to keep one license now.
