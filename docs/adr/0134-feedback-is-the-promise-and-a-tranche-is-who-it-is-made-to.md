# D134 — Feedback is the promise, and a tranche is who it is made to

**Date:** 2026-12-01
**Status:** changed and tested: **633 tests, 0 failed** (12 new); `tinywl-parity` passes
(headless 53 checks, nested 62); `drm-gate` 55 checks, 0 failed; `render-dmabuf-gate` 36
checks, 0 failed -- including **`weston-simple-dmabuf-feedback`**, a real client that reads
the table, picks a pair and allocates a dma-buf this compositor then draws (7,500 non-black
pixels); `check-loads` and purity clean.  **Measured on card1**: a v5 GL session with a
fullscreen Vulkan client kept `direct=t` on **1460 of 1464 frames** (D126's number was 891
of 893 at v3), with the two frames it lost refused for *room* rather than for their layout --
see the third run below.  The popup half of the gate sentence is still unmeasured.
**Slice:** the last phase-5 protocol item -- `linux-dmabuf` feedback objects, roadmap 5d's
remaining half

D118 met a real defect with the only instrument the protocol had at version 3: the client
picks from what it is told, so the list had to be the *narrowest* true one -- the primary
plane's own table, intersected with what the renderer imports and filtered to the layouts
one framebuffer can name.  It worked (the Vulkan client stopped choosing a layout AddFB2
refuses), and it cost something the decision said out loud: a window that will be
*composited* was offered only the layouts a *fullscreen* frame needs.  At version 3 the two
promises -- `this can be scanned` and `this can be imported` -- have one channel, so the
list can only be as wide as the narrowest of them.

Version 4 splits the channel.  The format list becomes a table in a descriptor, indexed;
the sampling device is named; and the preferences are **tranches**, in descending order of
preference, each with a target device and its own flags.  A compositor with two devices and
two truths can finally say both:

| tranche | target | flags | pairs |
|---|---|---|---|
| first | the card's dev_t (the plane) | `scanout` | the plane's list -- D118's answer, unchanged |
| second | the render node's dev_t | none | the renderer's wider list, minus the first |

No scanout flag on the second means no scanout promise, which is exactly what
`importable but not scannable` is.  The order is the preference, so a client that wants the
best path tries the first tranche and finds it is the same list a v3 client was given.

**The device has to be the kernel's number, not ours.**  `main_device` and
`tranche_target_device` are an array of one `dev_t`: libwayland hands a client `(size, data)`
and the client `memcpy`s `sizeof(dev_t)` bytes, which it compares with the DRM nodes it can
open.  So `wayland.ffi:device-number` asks with **statx(2)** -- `struct statx` is a fixed
layout in `linux/stat.h` on every architecture, unlike `struct stat` -- and spells the answer
with glibc's `gnu_dev_makedev`.  The render node is the kernel's own topology, not a guess
from the card's name: `/sys/class/drm/<card>/device/drm/` lists every node of that GPU, and
the `renderD` one is where Mesa samples (card1's is 226:1, its render node 226:128).

**When there is no device, there is no version 5.**  `main_device` is not optional before
v6, and a made-up dev_t is a number a client will act on.  A surfaceless session -- headless
with no card behind it, which is what the nested and golden-test sessions are -- has nothing
to name, so `ADD-DMABUF-GLOBAL` advertises **3** and sends the deprecated events, exactly as
before.  The version is a property of the session, not of the interface: `+DMABUF-VERSION+`
is the newest promise available, and `+DMABUF-LEGACY-VERSION+` is the one every session can
keep.

**Version 5, not 4 or 6.**  4 is the feedback objects; 5's only protocol change is that the
`add` request now *requires* `invalid_format` for planes that disagree about their modifier,
which this code has checked since D78 discovered the two-plane AMD buffer.  Advertising 5
turns a courtesy into the promise it already was.  6 removes `main_device`, adds a
`sampling` tranche flag and `set_sampling_device`, and this compositor has exactly one
device to sample on -- there is nothing for a client to choose, so there is nothing to
promise; that stays its own slice, as the roadmap said.

**The pair, not the format, is checked.**  Version 4 also makes `invalid_format` the answer
for a format+modifier pair that was never advertised, which is what a client with a table
can be held to.  The check runs against the *union* of both tranches (a pair preferred for
compositing is still a pair we can import), treats `MOD_INVALID` as always acceptable (it
means `derive the layout from the memory`, and the card's import is the judge), and is
skipped below 4 -- a v3 client never saw a table and is judged by the format alone.  The
union is also what `invalid_format`'s message lists, so a client that gets it is told the
truth about what it could have sent.

**What changed.**  `cf.dmabuf` grows the table, the two devices and the tranches; a feedback
resource answers the whole set once, on creation, in the XML's order (table, device,
tranches, `done`), with the table in its own memfd.  `SCANNABLE-FORMATS` returns a second
value saying whether the plane honoured the intersection, so an empty intersection gets the
renderer's list *without* the scanout flag.  The `format`/`modifier` events are sent only to
a client below 4.  `cl-wayland-client` learns to parse what it asks for -- the table through
`mmap`, the tranche indices resolved against it -- which is what lets the unit suite check a
real client's view rather than the server's intentions.  `tinywl --drm` passes both device
numbers in; `make-headless-compositor` takes them for the gate and the tests.

**Evidence.**  The 10 new protocol tests: a 16-octet record read back as the pair it was made from; a
device argument of exactly `sizeof(dev_t)`; the two tranches in order with the plane's
indices first; no plane means no scanout flag; an unhonoured plane means no scanout flag; a
v5 client hears **no** deprecated event and parses the table, device and both tranches
through this project's own client; a v3 client still hears the two events and only the plane's
pair; a session with no device advertises 3; an unadvertised modifier is `invalid_format`
and a disconnect; and the advertised pair is imported.  The eleventh holds the two numbers
against the kernel itself: `wayland.ffi:device-number` equals `stat(2)`'s `st_rdev` for
card1, and `cf.backend.drm:drm-render-node-number` finds the `renderD` node the kernel lists
for that card.  Clause 29 then runs a client that is not ours:
`weston-simple-dmabuf-feedback` prints the tranches it received, chooses a GBM allocation
from them, and hands us a `DMABUF-BUFFER` we draw.  That client showed the whole
path working before any card run: a real allocator read a real table and produced pixels.

**What this does not do.**  It does not re-send feedback: the table and the devices are read
at open and fixed for the session, while the protocol allows a compositor to re-send when the
parameters change (a GPU hotplug, a modeset).  It does not differ per surface: every surface
gets the same table, because every surface here has the same plane behind it -- a
multi-output session is where that stops being true, and `get_surface_feedback`'s shape is
what will carry it.  It does not implement v6 (the sampling flag, `set_sampling_device`,
`invalid_dev_t_size`) and it does not check that a client's buffer was allocated on the
device it was told to use -- a client may ignore feedback, and its import is then the
answer.  It has not been read on a card in a session: the gate's client ran against a
headless GL session whose device numbers came from card1, which proves the numbers and the
table travel, not that a VT session's client allocates what the plane would scan.  That is
the first question of the next run, because vkcube and nautilus will now see version 5 where
D126's 891-frame direct-scanout run saw version 3.

**The first card run of this slice failed, and not because of it.**  The run was
`tinywl --drm --scale 2 --launch weston-simple-vulkan -f -o` *without* `--gl`, so the
renderer was pixman and `zwp_linux_dmabuf_v1` was never offered -- D72's first rule, and
nothing to do with version 5.  `weston-simple-vulkan` has no `wl_shm` path on a Wayland
surface, so it printed `Vulkan not supported on given Wayland surface` and asserted about
zero surface formats; the run's log said the screen was atomic, that a frame was drawn
(`draw=4.3ms` for a 4K repaint: pixman), and nothing at all about the dma-buf global, which
is the part worth fixing.  Reproduced here with a pixman headless probe: the global is
absent and the client dies with the same two lines.  `tinywl` now prints, before any client
can hit it, what it can be handed -- `drawing with pixman; zwp_linux_dmabuf_v1 is not offered
(this renderer cannot import a dma-buf), so a GPU client has no way to present -- --gl offers
it` -- and a GL session prints the version it advertises, which is 3 headless and 5 on a
card.  That line is the same rule as `cursorerr=` and `hotmax=` before it: the one client
that cannot fall back to `wl_shm` is the one whose failure says nothing about why.

**The second card run saw the protocol work and the gate sentence still unanswered.**  The
GL session was started with `weston-simple-vulkan`, and the log's first line is the new
diagnostic doing its job: `drawing with gles2; zwp_linux_dmabuf_v1 at version 5`.  The client
mapped, allocated from the table and presented through us for **1199 frames in 20 s** (~60
fps, `flips=1199`, `lost=0`, `switches=0`, `cursorplane=257`, `cursorerr=0`,
`cursorwait=1.0ms`), each frame composited from its dma-buf (`px=250000/1`).  So a real
Vulkan client on a real card accepted the table and the tranches: the protocol half of this
decision is confirmed on hardware.

What the run did **not** answer is the engaging half of D97's sentence, and the log says
why: every frame read `cli=0,0,500,500` with an ARGB buffer, so the decision refused at
`:transparent` -- correctly, because a window with alpha needs what is behind it.  The client
was windowed and alpha, i.e. not started with `-f -o`; the run's launch line named only the
program, which is why the line now names the arguments too
(`started "weston-simple-vulkan -f -o"`).  The `-f -o` run is the one that will say whether
a v5 client's own allocation still reaches the plane, and D126's 891 of 893 frames are the
number it has to match.

One thing in that run is worth its own question: alongside `:transparent`, the refusal log
says `:not-drawable` once -- "the client's buffer cannot be read right now" -- which is the
first time this slice has seen it with a GL renderer and a buffer that was, on the frames
around it, composited successfully.  D126's run had zero refusals, so either the windowed
path exposes a buffer whose import lags its first use, or the reason cycled through a
transient state; the refusal is said once per *kind*, so three lines is all the log can say.
The `-f -o` run answers it by not happening, or by happening again with the client's buffers
known to be opaque and covering.

**The third card run: the picture is the client's memory again, and two frames were lost for
room.**  `--drm --gl --scale 2 --connector HDMI-A-1 --launch "weston-simple-vulkan -f -o"`,
3840x2160, 20 s:

    frames 1198   flips 1196   sequence 1198   lost=2   direct=1194   switches=0
    draw=0.0ms on every direct frame, px=8294400/1 and cli-px=8294400/1 when a change came
    cursor=plane, cursorplane=1, cursorerr=0, cursorwait=1.0ms, fds=36
    direct=t on 1460 of the frame log's 1464 lines

The four lines that are not direct are the two startup frames (`cli=empty`) and **two lost
frames at the engage transition**:

    f=3 flip=lost   f=4 flip=lost   f=5 ... flip=ud=5/5 direct=t

and the log says what refused them: `the card refused an atomic commit (errno 28)` with the
plane's `FB_ID=161`, then `FB_ID=162`, then `vt: no direct scanout (commit): ... No space
left on device (errno 28)`.  ENOSPC is the errno the DRM documentation defines as the
driver having run out of "vram, iommu space or similar GPU address space needed for
framebuffer" -- a fact about the card's memory at that instant, on the frames where a 4K
client's two buffers were first pinned while the compositor's own buffers, the client's
imports and the modeset repair were all still fresh.  The frames after them went straight to
the plane, so the run recovered on its own: the refusals were about *room*, not about the
buffers.

**What changed.**  D121's memory of refused buffers is a verdict about memory (a layout the
plane will not take, a scaling limit), and it was written for a refusal that says
`drmModeAtomicCommit failed` -- which is where every such refusal is noticed, and not what
any of them are about.  ENOSPC is now its own answer, `:room`: the frame is lost, the buffer
is *not* remembered, and the same buffer is asked again; the line is said once per kind like
the rest, and it carries the buffer's layout and plane count --
`(XR24 modifier #x0 3840x2160, 1 plane)` -- because the two explanations that were on the
table (a DCC layout with planes the framebuffer path cannot name, and TTM pinning running
out) are told apart by exactly those numbers.  Everything else is unchanged: EINVAL is still
a verdict and still remembered, and not-master or a flip that never completed is still the
VT-switch case and still neither.

**Evidence.**  633 tests, 0 failed.  The new one refuses a flip with ENOSPC on a recording
card: the frame is `:lost`, `vt-output-direct-refused` stays empty, the refusal is `:room`,
the logged line names the layout and the plane count, and the same buffer goes direct as
soon as the card has room.  Under D121's classification it was remembered and the next frame
composited -- which is what the card run's *other* buffer did, and why the two lost frames
did not become a composited session.

**What this still does not do.**  It does not know how long the room will be missing: a card
out of space for a whole run loses every direct frame and says `(room)` once.  It does not
try a *permanent* refusal again (D121's rule stands -- that memory will not scan).  And it
cannot say which of the two 4K buffers was refused beyond the framebuffer id, because the
frame log does not carry the client's layout; the refusal line now does.

**The lesson.**  D118 narrowed one list because at version 3 there is one channel, and the
fix was right for the protocol that existed: the protocol's own answer to `two promises, one
list` was a second channel, not a narrower list -- and the version number was the part that
had to be earned first, because a session that cannot name a device is a session that must
not advertise 5.  The second lesson is about where device numbers come from: a compositor
that spells a `dev_t` its own way has told every Vulkan client on the machine that the GPU it
is rendering on is not the one it is presenting to.  The third is D121's, corrected here: a
refusal is classified by what it is *about*, not by the call that raised it -- the call only
says a commit failed, and one errno is the whole difference between a composited session and
the client's memory on the screen.  The moment a client engages is the moment the GPU's
memory is most crowded, so a refusal there is the least surprising one there is.
