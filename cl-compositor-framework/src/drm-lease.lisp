;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; DRM leasing on the framework side: a wp_drm_lease_device_v1 global for a
;;;; DRM card, its connector offers kept in step with hotplug, and the three
;;;; backend calls bound to libdrm.
;;;;
;;;; The protocol state machine is cl-wayland-server/src/drm-lease.lisp.  What
;;;; this file adds is the card's half: which connectors are leasable, how a
;;;; client gets a non-master descriptor to inspect the node with, and how a
;;;; requested set of connectors becomes a kernel lease.  A headless or nested
;;;; session has no DRM node and advertises nothing; a VT session advertises it
;;;; once the seat has given it the card.

(in-package #:cf.drm-lease)

(defclass drm-lease-backend ()
  ((device :initarg :device :initform nil :reader drm-lease-backend-device)
   (device-function :initarg :device-function :initform nil
                    :reader drm-lease-backend-device-function)
   (path :initarg :path :initform nil :reader drm-lease-backend-path)
   (fd-function :initarg :fd-function :initform nil
                :reader drm-lease-backend-fd-function))
  (:documentation
   "The DRM implementation of the lease device's three backend calls.

DEVICE is fixed for a session that owns one descriptor; DEVICE-FUNCTION, when
present, answers the output's current drm-device so a VT re-enable does not
need a new global.  PATH is the card node to open for a client's drm_fd, kept
separately from the current device because a VT switch can close the descriptor
without changing the node's name.  FD-FUNCTION overrides the descriptor open
for a test or a caller that creates fds another way."))

(defun make-drm-lease-backend (&key device device-function path fd-function)
  "Return a DRM lease backend over DEVICE or DEVICE-FUNCTION's answer."
  (make-instance 'drm-lease-backend :device device
                                    :device-function device-function
                                    :path path
                                    :fd-function fd-function))

(defun drm-lease-backend-current-device (backend)
  "The DRM device BACKEND should use right now, or NIL when there is none."
  (let ((function (drm-lease-backend-device-function backend)))
    (if function
        (funcall function)
        (drm-lease-backend-device backend))))

(defun current-lease-device (backend)
  "The live DRM device for BACKEND, or NIL when its descriptor is gone."
  (let ((device (drm-lease-backend-current-device backend)))
    (and device (drm:drm-device-open-p device) device)))

(defmethod srv:drm-lease-device-fd ((backend drm-lease-backend))
  "Open a fresh non-master descriptor to BACKEND's card and return it.

The client uses this descriptor to ask the card what connectors and modes it
has before submitting a lease request.  It is a separate open, not a duplicate
of the compositor's master descriptor: the client must not inherit the
compositor's DRM master authority through it."
  (if (drm-lease-backend-fd-function backend)
      (funcall (drm-lease-backend-fd-function backend))
      (let* ((device (current-lease-device backend))
             (path (or (drm-lease-backend-path backend)
                       (and device (drm:drm-device-path device)))))
        (unless path
          (error "the lease backend has no DRM node to open"))
        (ffi:open-path path :direction :io))))

(defmethod srv:drm-lease-create ((backend drm-lease-backend) connector-ids)
  "Create a kernel lease on BACKEND's card for CONNECTOR-IDS."
  (let ((device (current-lease-device backend)))
    (unless device
      (error "the DRM device for this lease is not open"))
    (drm:drm-lease-create device connector-ids)))

(defmethod srv:drm-lease-revoke ((backend drm-lease-backend) lessee-id)
  "Revoke lease LESSEE-ID on BACKEND's current card, if it is still open."
  (let ((device (current-lease-device backend)))
    (when device
      (drm:drm-lease-revoke device lessee-id)))
  t)

(defun drm-lease-connector-specs (device)
  "The connected connectors of DEVICE as lease-offer plists.

Returns a list of (:NAME :DESCRIPTION :CONNECTOR-ID) plists in inventory order.
A connector that is disconnected is left out: the protocol allows a compositor
to offer one anyway, but a lease for a cable nobody plugged in is a promise a
person cannot use."
  (let ((inventory (drm:drm-inventory device :probe nil)))
    (loop for connector in (drm:drm-inventory-connected-connectors inventory)
          collect (list :name (drm:drm-connector-name connector)
                        :description
                        (format nil "DRM connector ~A (~A)"
                                (drm:drm-connector-name connector)
                                (drm:drm-connector-type-name
                                 (drm:drm-connector-type connector)))
                        :connector-id (drm:drm-connector-id connector)))))

(defun add-drm-lease-device-global (display &key device device-function path
                                                   fd-function)
  "Advertise DISPLAY's DRM lease device for a card and return its record.

DEVICE is a drm-device, or DEVICE-FUNCTION answers one later; PATH is the card
node clients get a non-master descriptor for.  The global is offered only when
the card can be read now, because a global with no descriptor behind it promises
a node the client can never inspect.  Returns the
DRM-LEASE-DEVICE-RECORD, or NIL when no card is available."
  (let* ((backend (make-drm-lease-backend :device device
                                          :device-function device-function
                                          :path path
                                          :fd-function fd-function))
         (current (drm-lease-backend-current-device backend)))
    (when current
      (srv:add-drm-lease-device-global
       display
       :backend backend
       :connectors (drm-lease-connector-specs current)))))

(defun sync-drm-lease-connectors (record &key device)
  "Bring RECORD's connector offers up to date with the card's connected connectors.

DEVICE, when given, is the device to read instead of the backend's current one;
a VT session passes its output's device so a hotplug poll can reconcile offers
without guessing which descriptor is current."
  (let ((device (or device
                    (let ((backend (srv:drm-lease-device-record-backend record)))
                      (and (typep backend 'drm-lease-backend)
                           (current-lease-device backend))))))
    (when device
      (srv:drm-lease-sync-connectors record (drm-lease-connector-specs device))))
  record)

(defun revoke-drm-leases (record)
  "Finish every lease RECORD still has, revoking them on the card; return RECORD."
  (srv:revoke-drm-leases record)
  record)
