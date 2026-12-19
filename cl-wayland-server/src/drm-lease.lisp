;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; drm-lease-v1 on the server side: wp_drm_lease_device_v1, its connectors,
;;;; the lease request and the lease object itself.
;;;;
;;;; A compositor that owns DRM master can lend a connector -- the connector, a
;;;; CRTC that drives it and the planes that CRTC uses -- to a client as a
;;;; separate DRM master, so a VR runtime or a kiosk can program the screen
;;;; without going through the compositor.
;;;;
;;;; The protocol is a negotiation over a gift: the compositor offers connectors
;;;; and a non-master DRM descriptor, the client picks connectors into a request
;;;; and submits it, and the compositor answers with a lease descriptor or a
;;;; finished event.  The descriptor and the `drmModeCreateLease' ioctl are the
;;;; backend's business and sit behind three generic functions, so a recording
;;;; backend can exercise the whole state machine without a card and the
;;;; framework can bind them to libdrm.
;;;;
;;;; What is offered is per device binding, not per node: each client that binds
;;;; the device global gets its own wp_drm_lease_connector_v1 objects, because a
;;;; connector event names a new object id in that client's own range.  A
;;;; connector record is shared and outlives the offer, so destroying an offer
;;;; does not affect a request or lease that already named it.

(in-package #:wayland.server)

(defconstant +drm-lease-version+ 1
  "The only wp_drm_lease_device_v1 version there has been.")

;;; ---------------------------------------------------------------------------
;;; The backend contract
;;; ---------------------------------------------------------------------------

(defgeneric drm-lease-device-fd (backend)
  (:documentation
   "Return a fresh non-master DRM descriptor for BACKEND to send in drm_fd.

The server owns the descriptor once returned: it is queued in the event and
closed after the flush duplicates it into the client, the same contract every
other descriptor event has.  NIL means the node cannot be opened right now; the
device binding still exists and the client is told nothing about a descriptor it
cannot use.  A backend that throws is treated the same way and logged."))

(defgeneric drm-lease-create (backend connector-ids)
  (:documentation
   "Create a DRM lease for CONNECTOR-IDS on BACKEND; return (values FD LESSEE-ID).

FD is a fresh lease descriptor the server sends in lease_fd and closes after the
flush; LESSEE-ID is the kernel's id for the lease, remembered for revocation.
NIL or an error means the request is refused, and the client gets a finished
event with no descriptor."))

(defgeneric drm-lease-revoke (backend lessee-id)
  (:documentation
   "Revoke the lease LESSEE-ID on BACKEND.

Called when the client destroys a granted lease, when the compositor takes the
connector back, or when a VT switch takes DRM master away.  Errors are the
caller's to log and ignore: a lease whose DRM device has already gone has
nothing left to revoke."))

;;; ---------------------------------------------------------------------------
;;; Device and connector records
;;; ---------------------------------------------------------------------------

(defstruct (drm-lease-device-record
            (:constructor %make-drm-lease-device-record (&key backend connectors)))
  "One DRM node's leasable state, shared by every client binding of its global.

BACKEND implements the three calls above.  CONNECTORS is the list of
DRM-LEASE-CONNECTOR-RECORDs this node can offer; RESOURCES is the live
wp_drm_lease_device_v1 objects clients bound; LEASES is the live lease objects,
so losing master can finish them all; GLOBAL is the wl_registry global (NIL once
removed); REMOVED-P says the node is gone and nothing new may be offered."
  backend
  (connectors '())
  (resources '())
  (leases '())
  global
  (removed-p nil))

(defstruct (drm-lease-connector-record
            (:constructor %make-drm-lease-connector-record
                (&key device name description id)))
  "One physical connector a DRM node may lease out.

AVAILABLE-P is true while the connector is connected and present; OFFERED-P is
true while a connector event is standing in every bound client's list;
LEASED-P says a lease currently owns it and the compositor must not touch it.
LEASE is that lease object or NIL.  OFFERS is the list of
wp_drm_lease_connector_v1 resources across all clients, newest last."
  device
  (name "" :type string)
  (description "" :type string)
  (id 0 :type (unsigned-byte 32))
  (available-p t)
  (offered-p nil)
  (leased-p nil)
  lease
  (offers '()))

(defun drm-lease-device-live-resources (device)
  "DEVICE's live device bindings, with destroyed and released ones dropped."
  (let ((live (remove-if (lambda (resource)
                           (or (resource-destroyed-p resource)
                               (wp-drm-lease-device-v1-released-p resource)))
                         (drm-lease-device-record-resources device))))
    (setf (drm-lease-device-record-resources device) live)
    live))

(defun drm-lease-connector-offered-p (connector)
  "True when CONNECTOR currently stands offered to connected clients."
  (drm-lease-connector-record-offered-p connector))

(defun drm-lease-connector-lease (connector)
  "The lease that currently owns CONNECTOR, or NIL."
  (drm-lease-connector-record-lease connector))

(defun notify-drm-lease-device-done (device)
  "Send wp_drm_lease_device_v1.done to every live binding of DEVICE."
  (dolist (resource (drm-lease-device-live-resources device))
    (wp-drm-lease-device-v1.done resource)))

;;; ---------------------------------------------------------------------------
;;; Offering and withdrawing connectors
;;; ---------------------------------------------------------------------------

(defun destroy-drm-lease-connector-resource (resource)
  "RESOURCE is gone: drop its offer from its connector record; returns NIL.

A connector offer's destruction never affects an existing request or lease, so
nothing below the offer is touched.  The record's offer list is the only link."
  (let ((connector (wp-drm-lease-connector-v1-connector resource)))
    (when connector
      (setf (drm-lease-connector-record-offers connector)
            (remove resource (drm-lease-connector-record-offers connector)
                    :test #'eq))
      (setf (wp-drm-lease-connector-v1-connector resource) nil)))
  (setf (wp-drm-lease-connector-v1-device-resource resource) nil)
  nil)

(defun create-drm-lease-connector-resource (device-resource connector)
  "Create DEVICE-RESOURCE's offer for CONNECTOR and send its description.

Returns the new resource.  The connector event carries the server-chosen id,
then the connector's name, description, connector-id and done follow, in the
order the protocol's initialization sequence expects."
  (let* ((client (resource-client device-resource))
         (resource (make-resource
                    client
                    (allocate-server-id (client-objects client))
                    (resolve-interface "wp_drm_lease_connector_v1")
                    :version (resource-version device-resource)
                    :class 'wp-drm-lease-connector-v1
                    :destroy-function #'destroy-drm-lease-connector-resource)))
    (setf (wp-drm-lease-connector-v1-connector resource) connector
          (wp-drm-lease-connector-v1-device-resource resource) device-resource)
    (setf (drm-lease-connector-record-offers connector)
          (append (drm-lease-connector-record-offers connector) (list resource)))
    (wp-drm-lease-device-v1.connector device-resource resource)
    (wp-drm-lease-connector-v1.name resource
                                    (drm-lease-connector-record-name connector))
    (wp-drm-lease-connector-v1.description
     resource (drm-lease-connector-record-description connector))
    (wp-drm-lease-connector-v1.connector-id
     resource (drm-lease-connector-record-id connector))
    (wp-drm-lease-connector-v1.done resource)
    resource))

(defun offer-drm-lease-connector (connector)
  "Offer CONNECTOR to every live binding of its device and group with done.

Does nothing for a connector that is unavailable or currently leased.  The
connector becomes OFFERED-P so a binding made later knows to offer it too."
  (let ((device (drm-lease-connector-record-device connector)))
    (when (and (not (drm-lease-device-record-removed-p device))
               (drm-lease-connector-record-available-p connector)
               (not (drm-lease-connector-record-leased-p connector))
               (not (drm-lease-connector-record-offered-p connector)))
      (setf (drm-lease-connector-record-offered-p connector) t)
      (dolist (resource (drm-lease-device-live-resources device))
        (create-drm-lease-connector-resource resource connector))
      (notify-drm-lease-device-done device)))
  connector)

(defun withdraw-drm-lease-connector (connector)
  "Withdraw CONNECTOR from every binding and group the withdrawals with done.

The connector resources stay alive and destroyable, as the protocol says, but
they stop being links: a new offer later creates a fresh resource.  Does
nothing when the connector is not currently offered."
  (when (drm-lease-connector-record-offered-p connector)
    (let ((device (drm-lease-connector-record-device connector)))
      (setf (drm-lease-connector-record-offered-p connector) nil)
      (dolist (resource (copy-list (drm-lease-connector-record-offers connector)))
        (unless (resource-destroyed-p resource)
          (wp-drm-lease-connector-v1.withdrawn resource)
          (setf (wp-drm-lease-connector-v1-device-resource resource) nil)))
      (setf (drm-lease-connector-record-offers connector) nil)
      (notify-drm-lease-device-done device)))
  connector)

;;; ---------------------------------------------------------------------------
;;; The global and the device object
;;; ---------------------------------------------------------------------------

(defun add-drm-lease-device-global
    (display &key backend connectors (version +drm-lease-version+))
  "Register one wp_drm_lease_device_v1 global on DISPLAY and return its record.

BACKEND answers the native three calls; CONNECTORS is a list of plists with
:NAME, :DESCRIPTION and :CONNECTOR-ID, one per connector this node may lease.
The global is one per DRM node, as the protocol says.  Binding it immediately
sends drm_fd, one connector event and description per available connector, and
done."
  (let ((device (%make-drm-lease-device-record :backend backend)))
    (dolist (spec connectors)
      (drm-lease-add-connector device
                               :name (getf spec :name "connector")
                               :description (getf spec :description "")
                               :connector-id (getf spec :connector-id 0)))
    (setf (drm-lease-device-record-global device)
          (add-global display
                      :interface "wp_drm_lease_device_v1"
                      :version version
                      :resource-class 'wp-drm-lease-device-v1
                      :data device
                      :bind (lambda (resource)
                              (bind-drm-lease-device resource device))))
    device))

(defun bind-drm-lease-device (resource device)
  "Send RESOURCE its initial DRM descriptor and connector offers, then done."
  (setf (wp-drm-lease-device-v1-device resource) device
        (wp-drm-lease-device-v1-released-p resource) nil)
  (setf (drm-lease-device-record-resources device)
        (append (drm-lease-device-record-resources device) (list resource)))
  (handler-case
      (let ((fd (funcall #'drm-lease-device-fd
                         (drm-lease-device-record-backend device))))
        (when (and (integerp fd) (not (minusp fd)))
          (wp-drm-lease-device-v1.drm-fd resource fd)))
    (error (condition)
      (log-message :warn "client ~D: the DRM descriptor for a lease device could not be opened: ~A"
                   (client-id (resource-client resource)) condition)))
  (dolist (connector (drm-lease-device-record-connectors device))
    (when (and (drm-lease-connector-record-available-p connector)
               (not (drm-lease-connector-record-leased-p connector)))
      (setf (drm-lease-connector-record-offered-p connector) t)
      (create-drm-lease-connector-resource resource connector)))
  (wp-drm-lease-device-v1.done resource)
  resource)

(defun destroy-drm-lease-device-resource (resource)
  "RESOURCE is gone: unlink it from its device record and its offers.

Offers announced on RESOURCE stay alive and destroyable, as the protocol says;
they simply no longer name a live device object.  Returns NIL."
  (let ((device (wp-drm-lease-device-v1-device resource)))
    (when device
      (setf (drm-lease-device-record-resources device)
            (remove resource (drm-lease-device-record-resources device)
                    :test #'eq))
      (dolist (connector (drm-lease-device-record-connectors device))
        (dolist (offer (drm-lease-connector-record-offers connector))
          (when (eq resource (wp-drm-lease-connector-v1-device-resource offer))
            (setf (wp-drm-lease-connector-v1-device-resource offer) nil)))))
    (setf (wp-drm-lease-device-v1-device resource) nil))
  nil)

(defmethod wp-drm-lease-device-v1.release ((device wp-drm-lease-device-v1))
  "Send released and destroy DEVICE; its connectors, requests and leases survive."
  (setf (wp-drm-lease-device-v1-released-p device) t)
  (wp-drm-lease-device-v1.released device)
  (destroy-resource device)
  nil)

(defmethod wp-drm-lease-device-v1.create-lease-request
    ((device wp-drm-lease-device-v1))
  "Create a wp_drm_lease_request_v1 bound to DEVICE's DRM node and return it."
  (let* ((client (resource-client device))
         (request (allocate-resource
                   client
                   (resolve-interface "wp_drm_lease_request_v1")
                   :version (resource-version device)
                   :class 'wp-drm-lease-request-v1)))
    (setf (wp-drm-lease-request-v1-device request)
          (wp-drm-lease-device-v1-device device))
    request))

;;; ---------------------------------------------------------------------------
;;; Connector hotplug
;;; ---------------------------------------------------------------------------

(defun drm-lease-add-connector (device &key (name "") (description "")
                                             (connector-id 0))
  "Add a leasable connector to DEVICE and offer it to bound clients; return it.

A connector already present with CONNECTOR-ID is updated instead of duplicated:
its new name and description are sent to its offers, followed by done."
  (let ((existing (find connector-id (drm-lease-device-record-connectors device)
                        :key #'drm-lease-connector-record-id)))
    (if existing
        (progn
          (setf (drm-lease-connector-record-name existing) name
                (drm-lease-connector-record-description existing) description)
          (dolist (resource (copy-list (drm-lease-connector-record-offers existing)))
            (unless (resource-destroyed-p resource)
              (wp-drm-lease-connector-v1.description resource description)
              (wp-drm-lease-connector-v1.done resource)))
          existing)
        (let ((connector (%make-drm-lease-connector-record
                          :device device :name name :description description
                          :id connector-id)))
          (setf (drm-lease-device-record-connectors device)
                (append (drm-lease-device-record-connectors device)
                        (list connector)))
          (offer-drm-lease-connector connector)
          connector))))

(defun drm-lease-remove-connector (device connector)
  "Remove CONNECTOR from DEVICE: withdraw its offer, finish its leases, forget it.

A lease that still names the connector is revoked, because a connector that is
gone cannot be programmed any more.  The connector record itself stays
unavailable so an outstanding request that names it is refused instead of
leasing a resource the card no longer has."
  (let ((connector (if (integerp connector)
                       (find connector (drm-lease-device-record-connectors device)
                             :key #'drm-lease-connector-record-id)
                       connector)))
    (when connector
      (withdraw-drm-lease-connector connector)
      (setf (drm-lease-connector-record-available-p connector) nil
            (drm-lease-device-record-connectors device)
            (remove connector (drm-lease-device-record-connectors device)
                    :test #'eq))
      (when (drm-lease-connector-record-lease connector)
        (revoke-drm-lease (drm-lease-connector-record-lease connector))))
    connector))

(defun drm-lease-sync-connectors (device specs)
  "Make DEVICE's connectors match SPECS, adding, updating and withdrawing as needed.

SPECS is a list of plists in DRM-LEASE-ADD-CONNECTOR's keyword form, one per
connector the card says is connected now.  A connector that is no longer listed
is removed and its leases revoked; a new one is announced; one whose
description changed is updated.  Returns DEVICE."
  (let ((wanted (mapcar (lambda (spec) (getf spec :connector-id)) specs)))
    (dolist (connector (copy-list (drm-lease-device-record-connectors device)))
      (unless (member (drm-lease-connector-record-id connector) wanted)
        (drm-lease-remove-connector device connector))))
  (dolist (spec specs)
    (drm-lease-add-connector device
                             :name (getf spec :name "connector")
                             :description (getf spec :description "")
                             :connector-id (getf spec :connector-id 0)))
  device)

(defun remove-drm-lease-device-global (display device)
  "Withdraw DEVICE's global, connectors and leases from DISPLAY; return DEVICE.

The DRM node is going away (or the compositor is stopping), so the global is
removed, every offered connector withdrawn, every lease revoked and the device
marked removed.  Client objects that remain stay destroyable; no new offer or
lease can be made."
  (unless (drm-lease-device-record-removed-p device)
    (setf (drm-lease-device-record-removed-p device) t)
    (dolist (connector (copy-list (drm-lease-device-record-connectors device)))
      (withdraw-drm-lease-connector connector))
    (revoke-drm-leases device)
    (let ((global (drm-lease-device-record-global device)))
      (when global
        (remove-global display global)
        (setf (drm-lease-device-record-global device) nil))))
  device)

;;; ---------------------------------------------------------------------------
;;; Lease requests and leases
;;; ---------------------------------------------------------------------------

(defmethod wp-drm-lease-connector-v1.destroy ((connector wp-drm-lease-connector-v1))
  "Destroy one connector offer; existing requests and leases are unaffected."
  (destroy-resource connector)
  nil)

(defmethod wp-drm-lease-request-v1.request-connector
    ((request wp-drm-lease-request-v1) connector)
  "Add CONNECTOR to REQUEST, validating the device and duplicates."
  (let ((client (resource-client request))
        (device (wp-drm-lease-request-v1-device request)))
    (unless (typep connector 'wp-drm-lease-connector-v1)
      (protocol-error client (resource-id request) +error-invalid-object+
                      "request_connector needs a wp_drm_lease_connector_v1"))
    (let ((record (wp-drm-lease-connector-v1-connector connector)))
      (unless (and record (eq device (drm-lease-connector-record-device record)))
        (protocol-error client (resource-id request)
                        +wp-drm-lease-request-v1-error-wrong-device+
                        "the connector belongs to a different lease device"))
      (when (member record (wp-drm-lease-request-v1-connectors request) :test #'eq)
        (protocol-error client (resource-id request)
                        +wp-drm-lease-request-v1-error-duplicate-connector+
                        "connector ~D was already requested"
                        (drm-lease-connector-record-id record)))
      (setf (wp-drm-lease-request-v1-connectors request)
            (append (wp-drm-lease-request-v1-connectors request) (list record)))))
  nil)

(defmethod wp-drm-lease-request-v1.submit ((request wp-drm-lease-request-v1))
  "Submit REQUEST: make a lease object, destroy the request, and answer it.

An empty request is empty_lease.  Otherwise the request becomes a
wp_drm_lease_v1 and is destroyed at once, as the protocol requires, and the
lease is granted or refused immediately: the backend either returns a descriptor
and lessee id or the client is sent finished with no descriptor."
  (let ((client (resource-client request)))
    (when (null (wp-drm-lease-request-v1-connectors request))
      (protocol-error client (resource-id request)
                      +wp-drm-lease-request-v1-error-empty-lease+
                      "a lease request needs at least one connector"))
    (let* ((device (wp-drm-lease-request-v1-device request))
           (lease (allocate-resource
                   client
                   (resolve-interface "wp_drm_lease_v1")
                   :version (resource-version request)
                   :class 'wp-drm-lease-v1
                   :destroy-function #'destroy-drm-lease-resource)))
      (setf (wp-drm-lease-v1-device lease) device
            (wp-drm-lease-v1-connectors lease)
            (copy-list (wp-drm-lease-request-v1-connectors request)))
      (setf (drm-lease-device-record-leases device)
            (cons lease (drm-lease-device-record-leases device)))
      (destroy-resource request)
      (grant-drm-lease lease)))
  nil)

(defun drm-lease-connectors-leasable-p (device connectors)
  "True when every connector in CONNECTORS can be leased from DEVICE now."
  (and (not (drm-lease-device-record-removed-p device))
       (every (lambda (connector)
                (and (drm-lease-connector-record-available-p connector)
                     (not (drm-lease-connector-record-leased-p connector))
                     (member connector (drm-lease-device-record-connectors device)
                             :test #'eq)))
              connectors)))

(defun finish-drm-lease (lease)
  "Send LEASE its finished event and mark it finished; returns LEASE."
  (unless (wp-drm-lease-v1-finished-p lease)
    (setf (wp-drm-lease-v1-finished-p lease) t)
    (wp-drm-lease-v1.finished lease))
  lease)

(defun grant-drm-lease (lease)
  "Ask the backend for LEASE and send lease_fd or finished; return LEASE."
  (let* ((device (wp-drm-lease-v1-device lease))
         (connectors (wp-drm-lease-v1-connectors lease))
         (backend (drm-lease-device-record-backend device))
         (granted nil))
    (when (drm-lease-connectors-leasable-p device connectors)
      (handler-case
          (multiple-value-bind (fd lessee-id)
              (drm-lease-create backend
                                (mapcar #'drm-lease-connector-record-id connectors))
            (when (and (integerp fd) (not (minusp fd)) lessee-id)
              (setf (wp-drm-lease-v1-lessee-id lease) lessee-id
                    (wp-drm-lease-v1-granted-p lease) t
                    granted t)
              (wp-drm-lease-v1.lease-fd lease fd)
              ;; The lease now owns the output: other clients must stop seeing
              ;; it offered, and the compositor must not touch its CRTC or planes
              ;; until the lease is destroyed or revoked.
              (dolist (connector connectors)
                (setf (drm-lease-connector-record-leased-p connector) t
                      (drm-lease-connector-record-lease connector) lease)
                (withdraw-drm-lease-connector connector))))
        (error (condition)
          (log-message :warn "the DRM lease for connector~P ~{~D~^, ~} was refused: ~A"
                       (length connectors) (mapcar #'drm-lease-connector-record-id
                                                  (wp-drm-lease-v1-connectors lease))
                       condition))))
    (unless granted
      (finish-drm-lease lease)))
  lease)

(defun release-drm-lease-connectors (lease)
  "Give LEASE's connectors back to their devices, re-offering available ones."
  (dolist (connector (wp-drm-lease-v1-connectors lease))
    (when (eq lease (drm-lease-connector-record-lease connector))
      (setf (drm-lease-connector-record-leased-p connector) nil
            (drm-lease-connector-record-lease connector) nil)
      (offer-drm-lease-connector connector)))
  lease)

(defun revoke-drm-lease (lease)
  "Revoke LEASE: revoke its kernel lease, send finished, re-offer its connectors.

Idempotent: a lease already finished or revoked does nothing.  A lease that was
never granted needs no kernel call and no connectors released."
  (unless (or (wp-drm-lease-v1-finished-p lease)
              (wp-drm-lease-v1-revoked-p lease))
    (let ((device (wp-drm-lease-v1-device lease))
          (granted (wp-drm-lease-v1-granted-p lease)))
      (setf (wp-drm-lease-v1-revoked-p lease) t)
      (when granted
        (let ((backend (and device (drm-lease-device-record-backend device)))
              (lessee-id (wp-drm-lease-v1-lessee-id lease)))
          (when (and backend lessee-id)
            (handler-case (drm-lease-revoke backend lessee-id)
              (error (condition)
                (log-message :warn "the DRM lease ~D could not be revoked: ~A"
                             lessee-id condition))))))
      (finish-drm-lease lease)
      (when granted
        (release-drm-lease-connectors lease))))
  lease)

(defun revoke-drm-leases (device)
  "Revoke every live lease of DEVICE, e.g. because DRM master was lost; returns DEVICE.

A lease whose client has not destroyed it yet is finished rather than forgotten,
so a VT switch away cannot leave a client believing it still owns the screen."
  (dolist (lease (copy-list (drm-lease-device-record-leases device)))
    (unless (resource-destroyed-p lease)
      (revoke-drm-lease lease)))
  device)

(defmethod wp-drm-lease-v1.destroy ((lease wp-drm-lease-v1))
  "Destroy LEASE, revoking a granted kernel lease and re-offering its connectors."
  (destroy-resource lease)
  nil)

(defun destroy-drm-lease-resource (lease)
  "LEASE is gone: revoke it if the client still held it, then unlink it.

A lease already revoked or never granted has nothing left to revoke, and its
connectors have already been released or never taken; doing it here would
revoke a kernel lease twice or offer a connector whose new lease already has it."
  (let ((device (wp-drm-lease-v1-device lease)))
    (when (and (wp-drm-lease-v1-granted-p lease)
               (not (wp-drm-lease-v1-revoked-p lease)))
      (let ((backend (and device (drm-lease-device-record-backend device)))
            (lessee-id (wp-drm-lease-v1-lessee-id lease)))
        (when (and backend lessee-id)
          (handler-case (drm-lease-revoke backend lessee-id)
            (error (condition)
              (log-message :warn "the DRM lease ~D could not be revoked: ~A"
                           lessee-id condition)))))
      (setf (wp-drm-lease-v1-revoked-p lease) t)
      (release-drm-lease-connectors lease))
    (when device
      (setf (drm-lease-device-record-leases device)
            (remove lease (drm-lease-device-record-leases device) :test #'eq))
      (setf (wp-drm-lease-v1-device lease) nil)))
  nil)
