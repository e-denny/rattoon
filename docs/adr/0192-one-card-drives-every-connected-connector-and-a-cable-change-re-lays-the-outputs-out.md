# D192 — One card drives every connected connector, and a cable change re-lays the outputs out

**The gap.**  Every backend handed the framework one target, so a session programmed one
connector: `--connector` (or the first connected one) and nothing else.  The framework could
already render several outputs and give each its own `wl_output`, damage history, usable area
and regions (D181), and `pump-vt-hotplug` could already notice a cable change on a screen it
had programmed, but no compositor polled it, no second screen was made, and the seam a backend
renders through was the *primary* output's by construction -- a second scanout had no preparer
of its own.

**The framework half.**  `headless-output` gains four optional slots --
`output-frame-preparer`, `-presenter`, `-repairer` and `output-power-hook`.
`render-output-frame` asks the output's own seam first and falls back to the compositor's for
the primary output, which is exactly what a one-screen backend (nested, VT) installs, so nothing
that worked before changes.  `call-output-power` walks the outputs, so a blank switches every
connector's signal off rather than the first one's; the compositor's own slot remains the
primary's hook.  `resize-output` resizes one output, announces it and repaints it whole, and
leaves a backend-prepared target to the backend's next preparer.  `add-output-global` takes
`:target`, including NIL for an output whose frames a backend prepares.  The client's damage is
now consumed in `render-frame` after every output has drawn, not inside each output's frame: a
window that spans two screens is painted on both before its damage is paid (a latent multi-output
defect that only became reachable with two real screens).

**The VT half.**  `open-vt-output` takes `:share`, the screen on the same card whose descriptor
this one borrows: DRM master belongs to the descriptor, not to the connector, so a second screen
must not open the card again.  A sharing screen never opens or closes the card; enabling it
enables its source first when that one has no screen, and disabling it clears its slots without
touching the descriptor.  `install-vt-frame-hooks` takes `:state`, the framework output the
hooks belong to: with it each connector has its own buffers, debt, flip and signal switch, and
without it the hooks stay on the compositor as they always were.  `vt-output-connector-explicit-p`
became an accessor, so a session that drives every connector can pin the screen the card chose
for it -- otherwise a pulled cable would make that screen follow whatever socket is still
plugged in, which is another screen's.

**The session half.**  A VT session owns `screens`, a list of `vt-screen` (a `vt-output` and the
model output built around it), the first screen first; `vt-output` stays as the first one.
`start` opens the first connector, pins it when there is more than one connected, then opens
every other connected connector as a screen of its own (`add-vt-screen`: a framework output with
no target, the backend's hooks on it, the file's tree for that connector, placed beside the
last).  A connector that refuses is logged, not fatal.  `poll-connectors` runs in `advance` at
most once a second: a screen that came back is resized (`cf:resize-output`), renamed when the
card moved it to another socket, and given the file's tree for its new name; a screen that went
away is removed with its windows filed onto the first screen; a connector no screen holds becomes
a new screen; then `sync-output-size` and `relayout-outputs` put everything in its place.  The
first screen is never removed -- a session keeps one to draw into -- and waits for its own socket.
`relayout-outputs` places the outputs left to right in draw order, in the framework's layout
space and the model's, re-fits every usable area and lays out again.  `remove-output` now files
the vanished output's windows into the first screen and hides the frames' chrome, instead of
leaving them in a region tree that no longer exists.  `install-output-region-tree` is the
per-output half of `install-region-tree`, which is what a screen that appears at runtime needs.
`sync-output-size` copies the position too, as its docstring always claimed.

**Limits.**  Each screen's flip is waited for in turn, so a two-screen frame is two flip waits
rather than one shared vblank (a shared wait needs the completion attributed across CRTCs).
The pointer is drawn into each screen's frames: the cursor-plane hook stays the compositor's, so
a second screen has no plane of its own and the pointer is one frame behind there rather than
moved by the card.  A screen's dmabuf formats are the first screen's (`make-rattoon` gets one
set).  And a second *physical* monitor is still untested: only HDMI-A-1 is connected on this
machine, DP-1 has no EDID, so the live two-screen walk is deferred; the connector list, the
screens, the layout and the per-output seam are covered by tests.

**Live walk.**  The one-screen VT path was re-walked on the real card from a console: one screen,
`3840x2160`, output `"HDMI-A-1"`, the card's connector list `("HDMI-A-1")`, the screen enabled and
the compositor seam installed; the background pixel `#FF204060` before any client; then a real
`weston-terminal` mapped and focused, frames and presentations advancing, the centre pixel
`#FF000000` (no longer the background); four seconds of the connector poll with the screens still
one and the hotplug count still one -- the one event is the kernel's re-probe after our own
modeset, D92's known first-poll answer, not a change; a clean stop with the screen back.
The harness's first attempt died on the pixel read: `drm-scanout-front` is the *index* of the
buffer the CRTC is scanning in the scanout's own vector, not the buffer, so a check that reads a
scanned-out pixel maps that index through `drm-scanout-buffers` first.

**Evidence.**  Eleven new tests: four framework (a second output's own preparer/presenter is
asked and its target used; a blank switches every output's signal; a one-output backend's
compositor-level power hook still serves the primary; one output resized alone leaves the other's
target alone), seven rattoon (a relayout places outputs side by side in both spaces; removing an
output files its windows into the group of the same name on the first; a connector becomes a
screen with its own seam, no framework target, its own name and position, and gives its window
back when it goes; a plugged-in output gets the tree the file describes for it and leaves the
first screen's tree alone; the card's connected connectors are read by name; a poll with no
connector changes nothing; the cursor plane is used for one screen and dropped for two).  Suite
41 suites / 1256 tests green; loads and purity green.

**Amended by D342.** Hotplug still adds and removes outputs; a vanished output's workspaces are carried together to the remaining output and a returning connector rebuilds its declarations.
