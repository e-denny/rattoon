# D76 — A client's pixels go to the GPU in their own byte order, and a gate that cannot fail

**Date:** 2026-11-28
**Status:** accepted (confirmed on the screen and the device: colours and wheel)
**Slice:** three reports from a real session: the wheel scrolls backwards, "the colours of
emacs look wrong — they are not even close", and no way to photograph the screen

**Decision.**

1. **Natural scrolling is enabled only where the device has gestures.**  `configure-device`
   applied libinput's natural-scrolling setting to *every* device that has the setting,
   which is libinput's opposite default and was recorded here as a deliberate choice.
   libinput applies natural scrolling to wheel events too, so a mouse wheel under
   `cl-tinywl` scrolled backwards against Umbriel (wlroots, libinput's default off) and
   against every other compositor on the machine.  `LIBINPUT_DEVICE_CAP_GESTURE` is a
   touchpad — the finger is on the surface and the content moving with it is what people
   expect — and a mouse does not have it, so a wheel keeps libinput's default.  Taps are
   unchanged.  `:gesture` is now part of a device's recorded capabilities, so the input gate
   can say which decision each device got.
2. **A client's bytes are uploaded in the order they are in.**  A wl_shm ARGB8888 or
   XRGB8888 pixel is a little-endian `0xAARRGGBB` word, so **its first byte in memory is
   blue**; `upload-scratch` uploaded it as `GL_RGBA`, putting that blue in the red channel.
   Every frame this compositor has ever drawn from a client buffer — or from a bitmap, the
   cursor included — went to the screen with **red and blue exchanged**.  The measured
   proof is the user's own two screenshots: Umbriel's Emacs background is `#282c34` and
   tinywl's was `#342c28`, the same colour with the red and blue bytes swapped, and the text
   `#f6f5f4` against `#f4f5f6`.  The upload is now `GL_BGRA`
   (`GL_EXT_texture_format_BGRA8888`, or GLES3 where it is core), and `make-gles2-renderer`
   **refuses to be created** without one of the two: a driver that cannot take a client's
   byte order would draw every frame with the wrong colours, and nothing in a frame says so.
3. **A session takes its own screenshots**, because a pixel difference needs a file from
   both sides.  `Print` is bound to `write-screenshot`, which writes the frame to
   `$XDG_CACHE_HOME/cl-rattoon/screenshot-<time>-<frame>.png`.  Not a shortcut around
   screencopy (phase 6): a VT session's render target *is* the scanout buffer (D71), so the
   pixels the CRTC reads are in this process and asking for them is a function call.
4. **The readback learns which way up a target is.**  Taking a screenshot exposed
   `target-octets-copy` turning the rows over unconditionally: true of a target the renderer
   reads back (`target-flip-y`), false of a dma-buf target, whose memory is top-down for the
   CRTC.  Every screenshot of a scanout session would have been upside down and nothing else
   would have noticed.  `rgba-bytes-to-argb` takes `:bottom-up-p`.

**Evidence — and a gate that was comparing nothing.**  The colour bug survived four slices
because **clause 27's five client cases never had a client in them**.  `run-client` ran the
scale client to completion and the frame was rendered afterwards, so each case compared a
frame containing no client against another frame containing no client: measured with a
throwaway probe, **40,000 pixels of pure black against 40,000 pixels of pure black**, and
160,000 for the magnified case.  D70's headline — "a real client's buffer at five
geometries, six cases, six identical frames" — was six identical *empty* frames for five of
the six.  The only case with content was the scene (rectangles, a veil, the cursor), and its
cursor is white on black, which is symmetric under a red/blue swap.

Clause 27 now starts the client, pumps until its buffer is mapped, renders *then*, and lets
the client exit; and every client case first asserts that **the client's red and blue are
in the frame** (512 px each at 1:1, 2048 magnified), so a blank comparison cannot pass
again.  Clause 27 goes from 9 to **14 checks**.  With the old `GL_RGBA` upload restored,
the repaired gate fails all five cases — `first at byte 0: pixman #xFFFF0000, gl
#xFF0000FF`, 2048 of 160,000 bytes differing — and with the fix they are identical again.
Clause 28 gains the same question on the *scanout* side, where no client is needed: a
premultiplied ARGB bitmap drawn through both renderers into two dumb buffers, compared over
64x64, plus "the client's red is red where the CRTC reads it" (`#xFF0000`) and its blue is
blue (`#x0000FF`), and the readback-is-the-mapping check; **12 checks**.  Clause 26 gains
"the driver takes a client's pixel order", **13 checks**.  Suite **520 -> 521 tests in
nineteen suites** (the screenshot's own test: a frame, a temporary cache directory, a file
that begins with the PNG signature); gate **26 passed, 0 failed, 2 skipped**; parity
headless **53**, nested **62**, descriptors `4 -> 4`; `loaded cl-rattoon`, purity clean.

**Confirmed.**  The user re-ran the GPU path on VT 2 and reported "the colors are fixed, as
well as the wheel behavior" — so the byte order reaches the screen as red-is-red, and a
mouse wheel turns the way it turns under Umbriel.  A second screenshot was not needed: the
first pair was the evidence for the defect, and the fix is measured where it matters, in the
scanout mapping and the gate (`#xFF0000` reads red, `#x0000FF` reads blue).

What this does not do: every draw still uploads its source (the per-buffer texture cache is
the phase-5 item that ends that), and a client buffer whose stride is wider than its width
still cannot be uploaded correctly, because GLES2 has no `GL_UNPACK_ROW_LENGTH` — no client
seen so far pads, but a gate does not exist for it either.

The lesson: **a fixture that cannot fail is not evidence.**  The renderer's channel order
was wrong from the first GPU frame, and the gate that was built to prove the GPU frame right
was comparing two empty screens — so the strongest evidence in the project pointed the wrong
way for four slices, and the thing that found the bug was a person saying "the colours look
wrong", and the thing that proved it was two screenshots.
