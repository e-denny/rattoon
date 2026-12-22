# D50 — A buffer's age is how many frames it missed, and two frames is all a two-buffer session can be behind

**Date:** 2026-11-26
**Status:** accepted
**Slice:** phase 2b, rendering (buffer age for the nested path)

D48's damage is only useful for the nested backend if the buffer it paints into still holds
what the parent is showing. With two buffers, a buffer is either the last frame's (age 1) or
the one before it (age 2) -- and after two frames it must be painted whole. The old code
avoided the question by damaging the whole surface on every commit, which is correct and
wastes the whole frame.

**Decision.**

1. **Two damage entries, newest first, and a frame number per slot.** A slot is painted
   whole if it has never been presented; otherwise the frame repaints the union of the
   damage of every frame this slot missed. Two entries is not a tuning constant: with two
   buffers, a slot can only ever be two frames behind, so a third entry would describe a
   state no slot can be in.
2. **A frame recorded as `:full` makes every slot that missed it full.** A resize or a new
   buffer paints everything, so the *other* slot's contents are unknown rather than
   partially known; recording "whole" and treating an unknown entry as whole is what keeps
   the arithmetic honest after a configure.
3. **A frame that paints nothing gives its slot back without a commit.** The compositor
   still calls the presenter with an empty region; the nested presenter then attaches and
   commits nothing, marks the slot free, and records the frame. Presenting an unchanged
   buffer would cost a parent round trip and a parent repaint for no pixels, and *not*
   returning the slot was a real deadlock found the first time a client mapped after an
   idle frame: both slots were taken by frames that had nothing to draw, and no frame could
   ever be prepared again.
4. **The frame sequence and the presented-frame count are separate numbers.** A frame that
   paints nothing still occupies a sequence number (the history has to be able to say "that
   frame painted nothing"); `nested-frame-count` stays what the gate reads as "frames the
   parent was shown".

**Evidence.** The deadlock above is the evidence for 3: a nested session with one client
presented exactly one frame and then stopped, with both slots busy and `frame-dirty` still
true. After the fix the same probe shows 259 frames in 1.5 seconds (a client that redraws on
every frame callback), and the nested gate's pixel grid passes. Gate clause 19's nested
section checks the scale plumbing end to end; the nested gate and the tinywl parity script
(both runs) check that partial presenting did not change what the parent sees. The
`record-frame-damage` ring reuses two regions, so recording a frame allocates nothing, and five
unit tests pin the age arithmetic: a slot nobody has seen, a slot that missed one frame (the
region is that frame's damage), one that missed a full frame, one whose missing frame was never
recorded, and a history that keeps two frames and no more.

**Consequences.** The nested path now damages what changed, in surface-local coordinates
(device pixels divided by the scale, rounded outwards -- a damage rectangle a pixel too
small leaves a stale pixel, one too large only repaints it). What this does not do: more
than two buffers, `wp_commit_timing`/explicit sync, or presenting a frame that is still
being read by the parent (the one-frame-in-flight rule from phase 3e still holds). The
lesson: **incremental drawing is only sound against a buffer whose age you know, so count
the frames a buffer missed and stop pretending after two.**
