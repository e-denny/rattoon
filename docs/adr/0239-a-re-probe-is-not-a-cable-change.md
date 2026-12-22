# D239 — A re-probe is not a cable change

**What was wrong.** With D238 in, a VT switch back worked, and then the screen blink was
still there: the desktop appeared, went black for about a second, and came back. That is
exactly two hotplug polls a second apart, and the poll had three ways to be wrong about a
VT switch.

1. The kernel re-probes a connector on the way back from a switch, and while the probe runs
   the connector answers `:unknown`. `vt-output-current-connector` read that as "no
   connector at all", `pump-vt-hotplug` read no connector as the cable going, and the
   screen was given back -- for a question the card had not answered yet.
2. A probe whose EDID read fails answers `disconnected`, and the kernel's next probe
   answers `connected`. A VT switch is exactly when an I2C read fails first and works
   second, so the same one-poll lie could arrive as a plain `:disconnected`.
3. The same probe rewrites the mode list it reports (a mode it now calls preferred, a
   refresh derived again, a mode added or dropped), which changes the hotplug key. The poll
   treated a changed key as "a different monitor" and programmed the CRTC again -- a
   modeset for a screen that never moved, and a black frame until the next one.

**The decision.** Three questions instead of one, in `cf.backend.vt`.

1. **Undecided is not news.** A connector status of `:unknown` is a probe in flight:
   `vt-output-current-connector` keeps the connector it had, and `pump-vt-hotplug` answers
   `:unchanged` without touching the key. A screen showing a picture is not given back for
   a question the card has started answering.
2. **One "gone" is grace; two is a cable.** The screen is given back on the second poll in
   a row that says the connector is not there, not the first. A cable that really went is
   noticed within two seconds, and a probe that lied once costs nothing. The count is a
   slot on the output (`missing-polls`), reset by any poll that finds the connector.
3. **A changed key asks about the mode, not about the key.** The screen is programmed again
   only when the mode it is showing is no longer on offer -- which is what
   `revalidate-vt-screen` already computes, and what `adopt-vt-connector` forces when the
   socket is another one. Otherwise the new key is recorded against the same scanout and
   nothing moves, because the only thing that changed is the card's words.

`rattoon` says when any of this happens: `:unplugged`, `:replugged` and `:reprogrammed` each
log a line naming the connector, since each of them is a second of no picture. A *plain* VT
switch back is now supposed to reach none of them, which is what makes the next occurrence
readable: a session that logs one has found something else.

**What this gives up.** A cable pulled on purpose leaves the last picture up for one extra
second before the screen is given back. That is the price of not believing a single
`disconnected`, and it is the same second a person sees when they plug a cable back in.

**Evidence.** `wayland.test.drm-modeset` gains three tests and two of D62's are amended to
say why they now poll twice: an undecided connector is `:unchanged` and the scanout is not
touched; a re-probed mode list that still offers the mode programs nothing (no new
`:set-crtc` in the card's call log, the same scanout, the same mode); and an undecided
answer followed by a connected one settles to `:unchanged` twice, rather than re-deciding
every second. The amended ones are the unplugged cable (first poll keeps the picture,
second gives the screen back), the returned cable (two polls to give it back, then
`:replugged`) and the named connector waited for. The whole suite is green: 43 suites /
1307 tests. What a test cannot answer is whether the kernel on this machine actually
reports `:unknown` or a failed EDID read across a switch; that is the user's walk, and the
three log lines are what will say which of the three it was if it is still there.
