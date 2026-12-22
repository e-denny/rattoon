# D16 — Generated protocol fasls depend on the generator's sources

**Status:** accepted

**Context.** The `:wayland-protocol` ASDF component writes a Lisp file from XML and compiles
it. ASDF decides whether that fasl is stale from the component's *inputs*, which by default
are just the XML. So changing `wayland.codegen` or `wayland.schema` — which change every
generated file — rebuilt nothing: the image kept the old generic function lambda lists,
and the next system to compile against them failed somewhere unrelated, or worse, agreed
with itself and disagreed with the XML.

**Decision.** `asdf:input-files` for the component includes `cl-wayland-core`'s
`src/schema.lisp` and `src/codegen.lisp`. A change to either re-generates and recompiles
every declared protocol on the next build.

**Consequences.** Editing the generator costs one regeneration (~1 s for the two protocols
currently declared), which is the correct price. It also means a `git checkout` of an older
generator forces the same rebuild, so a stale fasl cannot outlive the source it came from.
This was found the hard way: D15's change compiled against a fasl that predated it.
