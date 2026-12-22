# D229 — A session draws with the GPU unless it is told not to

**What was wrong.**  `--gl` reached `start` as `:gl t` and only the *headless* branch of
`START` ever read it.  The `:drm` branch built its compositor with
`:renderer (or renderer (cf.render:reference-renderer))` and never looked at `gl`, so
`rattoon --drm --gl` -- the spelling `scripts/rattoon.sh` documented as "take a VT and
draw with the GPU" -- drew with pixman.  Nothing said so: the flag was accepted, the
session started, and the pixels came from the CPU.  `cl-tinywl` had the step
(`(when gl (make-gles2-renderer))` in its `START-VT`) from the beginning; rattoon never
copied it.

**The fix.**  Acceleration is the default and the flags describe the exception.

1. **`parse-arguments` asks for the GPU unless `--no-gl` is given**, so the default is
   written once, in the command line, rather than by every caller or by a launcher.
   `--gl` is still accepted and still asks for the GPU: a script that names the default it
   already has is not a mistake, and removing the spelling would turn somebody's working
   command line into `unknown option`.  The last of `--gl`/`--no-gl` wins, as every option
   here works.
2. **`START`'s `:DRM` branch opens the GPU renderer before the seat**, the order
   `cl-tinywl` uses, so a machine that cannot draw with it says so on a terminal somebody
   can read rather than after taking the screen away from the text console.
3. **`GPU-RENDERER-OR-REFERENCE` is what both branches ask**, and its answer to a refused
   GPU is the reference renderer plus a warning, not an error.  That is README's first
   ground rule kept while the default changes: `wl_shm` and dumb buffers are the ground
   floor and the GPU is the faster way to the same pixels, so a compositor must not become
   unable to start on a machine without EGL.  A silent fallback would make a broken GPU
   stack look like a slow one; the warning is the difference.
4. **`scripts/rattoon.sh` does not pass `--gl`.**  Its examples lose the flag and gain
   `--no-gl`, and its header says where the default lives.  A launcher that passed a
   renderer choice would be a second place deciding how a session draws.
5. **A nested session draws through the parent's buffers**, so `--no-gl` is what it gets
   either way; `--help` says so rather than leaving the flag looking broken.

**Why the default and not a launcher flag.**  `--gl` being opt-in made the *documented*
VT command line the wrong one, and a person had to know that a compositor in 2026 draws
with the GPU to type it.  What the compositor should make easy is the fast path; the
deliberate slow path has a name because there is a reason to want it -- a driver that
draws wrong colours, a screenshot that must match the reference renderer pixel for pixel,
a machine whose EGL is broken.

**What is deliberately not START's default.**  `START` keeps `:gl nil`, so a caller that
builds a compositor programmatically -- every test in this tree -- is not made to open a
driver, and `:config-path nil` sessions behave as they did.  The command line is where
"the GPU unless told otherwise" belongs, because the command line is the only caller with
a person behind it.

**Evidence.**  `the-command-line-runs-on-the-gpu` in `wayland.test.rattoon`: no arguments
gives `:gl t`, `--drm` gives `:gl t`, `--no-gl` gives NIL, `--gl` still gives `:gl t`, and
`--gl --no-gl` gives NIL.  The renderer choice itself was exercised here, with
`(rattoon::gpu-renderer-or-reference)` answering a `GLES2-RENDERER` on this machine, and a
throwaway redefinition of `MAKE-GLES2-RENDERER` that signals `GLES2-ERROR` making it answer
the `PIXMAN-RENDERER` after logging

```
session: the GPU could not be opened (GLES2 renderer: probe: this machine has no usable
EGL); drawing with the reference renderer. Pass --no-gl to ask for this.
```

A headless session by command line started and served a client in both modes (`./scripts/rattoon.sh
--headless` and the same with `--no-gl`).  The VT path is not exercised here -- this
machine's DRM/VT gates are not part of the hermetic suite -- so `:DRM`'s renderer line is
read, not run: it is the same two lines `cl-tinywl`'s `START-VT` has had since D138's
neighbour, applied to the same `vt:open-vt-output` call.  Suite: 43 suites / 1283 tests
green.
