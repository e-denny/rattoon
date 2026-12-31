# D275 — Multi-GPU: one session drives screens on every card with a screen

**Context.**  A VT session could already drive every connector on one card (D192) and
advertise that card for DRM leasing (D274), but the card itself was a single choice:
`choose-card` returned one path, `start` opened one root screen and shared it among
that card's connectors, the connector poll asked only the first card for new cables,
and the session held one lease device record.  A machine with two GPUs therefore left
the second card's screens dark, and a connector name such as `HDMI-A-1` is not unique
across cards even though output names key region trees, rules and state.

**Decision.**  Take every card with a connected connector and treat each card as its
own descriptor and lease-device unit.

1. **Card choice.**  `cf.backend.vt:choose-cards` returns every card with a connected
   connector, in card order; when at least one real card has a screen the virtual
   cards are left out (vkms always claims a connected connector), and when no card
   has a screen it returns the first card so a refusal still names a device that
   exists.  `choose-card` is its first element, keeping the single-card answer.  A VT
   session with no `--card`/`:card` takes all of them; `:card PATH` restricts the
   session to that one card, and the programmatic `:cards` list names several
   explicitly (duplicates are dropped).
2. **One root screen per card.**  `start` opens the first chosen card as it did
   before, then for each remaining card opens a root `vt-output`, pins its first
   connector when that card has more than one, adds every other connected connector
   with `:share`.  The shared helper `add-card-connectors` is used both at start and
   by the connector poll, and `poll-connectors` asks every card's root rather than the
   first card's.  Every card's root screen stays when its cable goes away -- it holds
   the card's descriptor and waits for a connector -- while non-root screens are
   removed as before.  If a root screen is removed through `remove-vt-screen` while
   sharers remain, the descriptor and seat device id move to the earliest sharer and
   the other sharers are rewired to it before the old root closes.
3. **Output names stay unique.**  A screen on the session's first card keeps its
   connector name (`HDMI-A-1`), which leaves single-card configurations unchanged.  A
   screen on a later card is named `<card-node>-<connector>` (`card2-HDMI-A-1`).  The
   naming is recomputed on a hotplug rename too, so an automatic connector following
   its card to another socket still gets a name the configuration can match.
4. **One lease device per card.**  The session records a `session-lease-entry` (card
   path and lease record) per card; the legacy `session-drm-lease-device` slot holds
   the first record.  Each lease device's backend resolves its card's current device
   dynamically through `session-card-device`, so a root handoff does not break the
   global clients already bound.  The connector poll syncs each record against its
   own card's device, and the seat disable hook revokes every card's leases.

**Consequences.**  A VT session on a machine with two GPUs programs the connected
connectors of both cards as screens in one layout, names them uniquely, polls both
cards for hotplug, and offers one `wp_drm_lease_device_v1` per card whose connector
list follows that card.  A single-card session behaves as before: one card chosen,
plain connector output names, one lease device.  Known limits: the compositor still
has one renderer, one dma-buf feedback advertisement and one explicit-sync global,
all built from the first card's device and primary-plane formats, so a client
allocating through dma-buf feedback may choose the first card for a screen on the
second, and explicit-sync timeline handles live on the first card; a card whose
programming fails is logged and left out; no two-card hardware walk has been run
(this machine has one GPU and only HDMI-A-1 connected).  Output leasing beyond
`drm-lease-v1` -- leasing a virtual or headless output -- is still not implemented.

**Evidence.**  Four new tests: `wayland.test.rattoon` gains
`a-session-with-two-cards-takes-both-with-a-screen` (real cards preferred, virtual
cards only when no real screen exists, first-card fallback, no-card nil),
`screens-on-a-second-card-are-named-with-their-card` and
`removing-a-cards-root-hands-its-descriptor-to-a-sharer`;
`wayland.test.drm-lease` gains `each-card-gets-its-own-lease-device-and-sync` (two
device globals, independent connector lists, syncing one leaves the other alone).
The targeted `rattoon config drm-lease` run reports 3 suites, 357 tests, 0 failed, 0
skipped; the full suite reports 53 suites, 1568 tests, 0 failed, 0 skipped; and
`./scripts/purity-check.sh` reports `purity: ok`.

**Amended by D342.** Output names still key workspace declarations, rules and remembered windows; there is no session state file and region trees were removed.
