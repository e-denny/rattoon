# D274 — DRM leasing (`drm-lease-v1`) over a card's own lease calls

**Context.**  The other half of Phase 7's output item was DRM leasing: a VR runtime or
a kiosk asks the compositor to lend it a connector so it can become DRM master of that
output itself.  The protocol XML (`wp_drm_lease_device_v1`, its connector, request and
lease objects) was vendored but not compiled, there was no server state machine, the
DRM backend had no lease calls, and the VT session had no way to advertise a lease
node.  The existing explicit-sync slice had already established the shape for a DRM
protocol with kernel calls behind generic functions: the server owns the protocol
state machine and a recording backend can exercise it without a card.

**Decision.**  Implement `drm-lease-v1` at version 1 across the server, framework and
VT session.

1. **Protocol state machine in `cl-wayland-server/src/drm-lease.lisp`.**  A lease
   device record is one DRM node's shared state: a backend implementing
   `DRM-LEASE-DEVICE-FD`, `DRM-LEASE-CREATE` and `DRM-LEASE-REVOKE`, the connector
   records it can offer, the live per-client device bindings and the live leases.
   Binding the global sends `drm_fd`, one connector event and its name, description,
   connector_id and done per available connector, then device done; each binding gets
   its own server-allocated connector objects because the event names a new id in
   that client's range.  `create_lease_request` makes a request carrying the node;
   `request_connector` rejects a connector from another device with `wrong_device`,
   a repeated one with `duplicate_connector`, and `submit` with no connector is
   `empty_lease`.  A submitted request becomes a lease object and is destroyed at
   once, as the protocol requires; the backend either returns a descriptor and
   lessee id, in which case the connectors are marked leased and withdrawn from every
   binding before `lease_fd`, or the client gets `finished` with no descriptor and the
   offers stay in place.  Destroying a granted lease revokes the kernel lease and
   re-offers its connectors; a lease already revoked or never granted is not revoked
   twice.  Connector withdrawal keeps the offered object alive and destroyable, and
   destroying an offer never affects a request or lease that already named its
   connector record.  Hotplug helpers add, update, remove and reconcile connectors;
   removing a connector or the whole node finishes the leases that used it, and
   `release` sends `released` and destroys only the device binding, leaving existing
   connectors, requests and leases working.
2. **DRM calls in `cl-compositor-framework/src/drm.lisp`.**  `drm-lease-create`
   builds the kernel's object list from `DRM-LEASE-OBJECTS` -- each requested
   connector, a CRTC that can drive it and the planes that CRTC may use -- and calls
   `drmModeCreateLease`, which returns the lease descriptor and writes the lessee id.
   `drm-lease-revoke` calls `drmModeRevokeLease`.  Both are generic functions over a
   DRM device so a recording card can check the arguments and lessee id without a
   GPU.  The framework module `cf.drm-lease` binds the server's three backend calls to
   these: a fresh non-master open of the card node for `drm_fd`, the lease create and
   revoke calls, and a connector list built from the card's connected connectors.
3. **The VT session advertises one lease device per card.**  When a DRM session has
   programmed its card, it registers `wp_drm_lease_device_v1` through the framework,
   passing the card's node path and a device function so a VT re-enable does not need
   a new global.  The connector poll reconciles the lease device's offers with the
   cable state after a connector change, and a seat disable hook revokes every live
   lease because a VT switch takes DRM master away; a re-enable offers the connectors
   again.  A headless or nested session has no card and advertises nothing.

**Consequences.**  A client on a VT session can bind `wp_drm_lease_device_v1`, inspect
the card through the non-master descriptor, request a set of connectors, receive a
lease descriptor when the card grants one or `finished` when it does not, and lose the
lease cleanly when it destroys it, when the connector goes away or when the VT is
switched away.  The protocol state machine, the libdrm argument list, the hotplug
reconciliation and the VT hook are covered by recording backends.  Known limits: the
kernel lease path has not been exercised against a real card from an automated test
(creating a lease needs DRM master, which needs a VT session); multi-GPU -- one
session driving screens on more than one card, with a lease device for each -- and
`wlr-output-management` remain open; a lease device is not relocated or re-created
across a seat disable, it stays advertised and simply finishes its leases.

**Evidence.**  `wayland.test.drm-lease` (18 tests) pins the global and its initial
descriptor/connector burst, per-client connector objects, request errors
(`wrong_device`, `duplicate_connector`, `empty_lease`), a granted lease and the
withdrawn connector, a second client being refused a leased connector, a refused
lease, lease destruction revoking and re-offering, revocation and device removal,
device release and connector destruction leaving existing requests intact, the kernel
object list, the recording-card backend calls, connected-only offers and hotplug
syncing.  The targeted `drm-lease drm rattoon config schema` run reports 7 suites,
576 tests, 0 failed, 0 skipped.
