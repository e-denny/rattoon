# D126 — Direct scanout, sustained: 891 of 893 frames on the plane for 30 s

**Date:** 2026-11-30
**Status:** measured on card1, clean: **zero refusals, zero lost frames, zero modesets**, the
pointer on its own plane throughout.  D97's sentence is met for the engaging half.
**Slice:** the first run after D125, and the end of the arc D97 opened

`TINYWL_FRAME_LOG=/tmp/frames19.log ... --launch weston-simple-vulkan -f -o`
(`/tmp/console19.log`), 3840x2160, 30 s:

    frames 893   flips 893   sequence 893      lost=0   switches=0
    direct=148, 299, 449, 600, 751             at 5, 10, 15, 20, 25 s
    direct=t on 891 of 893 frames              the two others are before the client mapped
    cli=0,0,3840,2160 on 891 frames            the client's buffer is the screen
    cursor=plane on 893 of 893, cursorerr=0, cursorplane=753
    flip=ud=N/N on all 891                     every completion was its own
    gap=32..34 ms (30 fps)  wait=12 ms  draw=0.0ms on direct frames
    "refused an atomic commit" 0    modesets 0    fds=36 (constant)

The compositor, with a fullscreen GPU client on screen, draws nothing per frame: the frame
costs one atomic commit of one plane property, and the picture is the client's memory.  That is
what the plane list, the format table, the whole-buffer cursor rule, `set_fullscreen`, the
feedback narrowing and the framebuffer/modifier work were for.

**What made the difference from D122-D125**, in order, because the sequence is the point:

| decision | what it fixed |
|---|---|
| D115 | a fullscreen client is configured at the output's size and covers it |
| D117-D118 | the client allocates a layout the plane will scan (the feedback is the plane's) |
| D120 | the framebuffer is named *with* its modifier; only a one-framebuffer layout offered |
| D119, D121 | an import or a commit the card refuses is a composited frame, never a dead session |
| D122, D123 | a refused flip is repaired with a modeset, and every refusal is logged once |
| D124 | a refused buffer is remembered per buffer, so a swapchain does not retry for ever |
| D125 | the framebuffer the plane is reading is retired, not released -- the last cause |

**What this does not do.**  The other half of D97's sentence -- "and disengages on popup" -- is
not measured: `weston-simple-vulkan` opens no popup.  The disengage *path* is the `:items`
clause, which is exercised by the switcher and by a second window, and its refusal line exists,
but no run has yet put a popup over a directly scanned client.  Nothing here says anything about
async flips, overlay planes, rotation or a scaled pointer; those are still phase-5 leftovers.
And one 30 s run is not a soak: the fd count was constant and no frame was lost, but a
multi-hour direct-scanout soak has not been run.

**The lesson.**  Eleven decisions and six hardware runs to make one frame cost one commit.  Each
run was worth exactly one question asked in the log, and the ones that felt like regressions --
a frozen screen, a dead session -- were the ones that taught the rule: a refusal is a composited
frame, and the plane reads a framebuffer until the flip that replaces it.
