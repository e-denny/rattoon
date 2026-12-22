# D96 — What the plane will scan, not just sample

**Date:** 2026-11-29
**Status:** accepted and measured on `card1`: **55 checks, 0 failed** in the no-master gate,
and the primary plane accepts six tiled layouts for XRGB8888 on this card.
**Slice:** phase 5, step 5g -- the second question direct scanout has to answer

D95 proved a dma-buf can become a framebuffer. What it could not say is *which* dma-bufs: a
plane that samples XRGB8888 (a property enum, D83) is a different statement from the layouts
that fourcc may arrive in, and a GPU client's buffer arrives tiled and compressed, with a
modifier as the only description of how to read it. Naming a framebuffer over a layout the
plane cannot scan does not fail -- it scans the wrong bytes, which is D54's fill-rect bug and
D87's shear in a third coat.

**What landed.** `DRM-PROPERTY-BLOB-OCTETS` (the read side of `drmModeGetPropertyBlob`; the
code could only *create* blobs), `DRM-PARSE-IN-FORMATS`, `DRM-PLANE-IN-FORMATS` and
`DRM-FORMAT-SUPPORTED-P`, plus `DRM_FORMAT_MOD_INVALID`. The parser is pure and the blob read
is a generic, so the awkward half is a unit test rather than a hardware run.

**What the card said** (plane 60, the CRTC's primary, read without master):

| | |
|---|---|
| formats | **20**, XRGB8888 among them |
| modifiers | **9** in total |
| LINEAR | listed explicitly for XRGB8888 |
| MOD_INVALID | **not** listed |
| tiled XRGB8888 | `0x0200000000513901`, `0x0200000000413901`, `0x0200000440517901`, `0x0200000440417901`, `0x0200000000401901`, `0x0200000000000901` |

So a GPU client on this card has six tiled layouts besides linear that the plane will scan, and
the direct-scanout decision is a lookup against this table rather than a guess. `ADDFB2` with no
modifier is still accepted (D95 measured framebuffer 163), which is the implicit-linear form and
a *different* question from "is MOD_INVALID in the table".

**The check I got wrong, kept as the finding.** The gate first asserted that the table lists
`DRM_FORMAT_MOD_INVALID`, because that is what "no modifier at all" means in the format-modifier
structure -- and this driver does not list it. The check failed, the driver was right, and the
assertion became a recorded measurement: whether a driver lists INVALID is its own choice and not
a defect. The same thing happened one level down: the parser's unit test failed on first run
because the fixture asked for format index 2 through `offset 1` and wrote bit `1` -- which is
index 1 -- so the test was wrong and the parser was right. Both are the same lesson in two
places: an assumption about a table is not a measurement of it.

**What this does not do.** No plane is assigned, no client's buffer is imported, and direct
scanout does not happen yet. `IN_FORMATS_MODIFIERS` (the older standalone modifier list some
drivers expose instead of the combined blob) is not read -- the combined blob is what an atomic
plane reports, and the fallback is "no IN_FORMATS, so assume nothing", which is the honest answer
for a driver that cannot describe itself. YUV formats are in the table and unused: a video
client's buffer will bring a layout and a colour encoding with it, and neither is handled.

**The lesson.** Two questions that read alike are not: "may this plane sample this format" and
"may it scan this format in this layout". The first is an enum on a property, the second is a
table with a bitmask whose offsets exist because more than 64 formats can be listed. Ask the
second one before promising a client that its buffer can go straight to the screen.
