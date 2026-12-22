# D231 — The card is the one with a screen on it, not card0

**What was wrong.**  `rattoon` on a text console refused to start:
`/dev/dri/card0 failed: No such file or directory`.  The card was a default, spelled out
in three places -- `START`'s `:card`, `OPEN-VT-OUTPUT`'s `:path`, `cl-tinywl`'s `START-VT`
-- as `/dev/dri/card0`, which is a guess.  On this machine there is no `card0` at all: the
only GPU is `/dev/dri/card1` (amdgpu, `HDMI-A-1` connected), which is why every DRM
example in `docs/testing.md` passes `--card /dev/dri/card1` by hand.  D230 made
`rattoon` on a console take the VT, so a guess that had been wrong all along became the
first thing a person meets: the right mode, and then no screen.

**The fix.**  A card is not a screen -- what makes it one is a connector with something
plugged into it -- and a card answers that question without DRM master, so the choice is
asked instead of assumed.

1. **`VT:CHOOSE-CARD`** (`cl-compositor-framework/src/vt.lisp`) walks `DRM-DEVICE-PATHS`
   and answers the first card with a connected connector, preferring a card whose driver
   is not virtual: vkms reports a connected connector always, so a machine with vkms
   loaded beside a real GPU would otherwise hand a session the screen nobody is looking
   at.  With no card reporting a screen it answers the first card -- a device that exists,
   so the seat's own refusal is what a person reads -- and with no card at all, NIL.
2. **`CARD-HAS-A-SCREEN-P`** opens the card, reads the inventory and closes it again, and
   answers NIL for a card it cannot open: a node this process may not read is not one a
   session can take either, and the reason belongs to the seat's open.
3. **`START`'s `:card` defaults to NIL** and resolves through `CHOOSE-CARD` after the seat
   opens and before the screen is programmed, so a machine with no card at all gets one
   sentence naming `/dev/dri` instead of a per-path failure.  `cl-tinywl`'s `START-VT` does
   the same, since it had the identical bug and the same wrong default.  `--card` is
   unchanged and still wins over the choice.
4. **`OPEN-VT-OUTPUT`'s own default is left alone** -- it is a framework call whose
   caller now always passes a path -- but its docstring says where the answer comes from.

**Why not a better guess.**  Trying `card0` and then `card1` until one opens would pick
the card that *opens*, which is not the card that has a screen: a second GPU, a render
node's sibling with no outputs, or a vkms test bed would answer yes.  The question worth
asking is the one the kernel answers, and it is four ioctls on a machine that has already
opened the card.

**Evidence.**  On this machine, which is the machine that failed:

```
choose-card                    /dev/dri/card1
has-a-screen /dev/dri/card1    T
virtual /dev/dri/card1         NIL
```

and `/dev/dri` holds exactly `card1` and `renderD128`.  `a-session-takes-the-card-that-has-a-screen`
in `wayland.test.rattoon` pins the preference over a directory of three card nodes, with
the two questions as function designators so no card is opened: a real card with a screen
wins over a virtual one, a virtual card is better than no screen, a card with a screen
wins over the cards without one, no screen anywhere leaves the first card, and no card at
all answers NIL.  Suite: 43 suites / 1285 tests green.

**Not verified here.**  The session's own path -- seat, then `choose-card`, then the
screen -- needs a VT, and this environment refuses the seat (D230's evidence).  The three
pieces it is made of are each checked: `choose-card` here, `open-vt-output` by the DRM
gates, and the seat by starting a session on a console.  `rattoon --drm --card PATH` is
unchanged for anyone who wants to name the card.
