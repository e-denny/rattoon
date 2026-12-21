;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; drm-lease-v1: the lease device, connector offers, lease requests and leases
;;;; over a recording backend, plus the framework's DRM lease helpers over a
;;;; recording card.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.drm-lease
  (:use #:cl #:rove)
  (:import-from #:wayland.test.server
                #:run-server
                #:raw-connect
                #:send-message
                #:send-bind
                #:send-get-registry
                #:read-events
                #:read-events-and-fds
                #:error-reply)
  (:documentation
   "Tests for wp_drm_lease_v1 and the framework's DRM lease backend."))

(eval-when (:compile-toplevel :load-toplevel :execute)
  #+sbcl (sb-ext:add-package-local-nickname :srv :wayland.server :wayland.test.drm-lease)
  #+sbcl (sb-ext:add-package-local-nickname :cf :cf :wayland.test.drm-lease)
  #+sbcl (sb-ext:add-package-local-nickname :drm :cf.backend.drm :wayland.test.drm-lease)
  #+sbcl (sb-ext:add-package-local-nickname :lease :cf.drm-lease :wayland.test.drm-lease)
  #+sbcl (sb-ext:add-package-local-nickname :wire :wayland.wire :wayland.test.drm-lease)
  #+sbcl (sb-ext:add-package-local-nickname :ffi :wayland.ffi :wayland.test.drm-lease)
)

(in-package #:wayland.test.drm-lease)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  (let ((path (format nil "/tmp/cl-wayland-drm-lease-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defclass fake-lease-backend ()
  ((device-fds :initform 0 :accessor fake-device-fds)
   (creates :initform '() :accessor fake-creates)
   (revokes :initform '() :accessor fake-revokes)
   (next-lessee :initform 7 :accessor fake-next-lessee)
   (grant-p :initarg :grant-p :initform t :accessor fake-grant-p))
  (:documentation
   "A lease backend that records each call and hands back memdescriptors.

GRANT-P NIL makes every create answer NIL, which is how a refused lease is
tested without a card that refuses."))

(defmethod srv:drm-lease-device-fd ((backend fake-lease-backend))
  (incf (fake-device-fds backend))
  (ffi:memfd-create "cl-wayland-drm-lease-device"))

(defmethod srv:drm-lease-create ((backend fake-lease-backend) connector-ids)
  (push (copy-list connector-ids) (fake-creates backend))
  (when (fake-grant-p backend)
    (let ((lessee (fake-next-lessee backend)))
      (incf (fake-next-lessee backend))
      (values (ffi:memfd-create "cl-wayland-drm-lease")
              lessee))))

(defmethod srv:drm-lease-revoke ((backend fake-lease-backend) lessee-id)
  (push lessee-id (fake-revokes backend))
  t)

(defmacro with-lease-display ((display backend) &body body)
  "Run BODY with a bare DISPLAY and a lease device global backed by BACKEND.

The device offers one connector, HDMI-A-1 at id 138."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let* ((,backend (make-instance 'fake-lease-backend))
                   (,display (srv:make-display :display-name "lease-test-0"
                                               :runtime-dir ,directory)))
              (srv:add-drm-lease-device-global
               ,display
               :backend ,backend
               :connectors (list (list :name "HDMI-A-1"
                                       :description "DRM connector HDMI-A-1 (HDMI-A)"
                                       :connector-id 138)))
              (unwind-protect (locally ,@body)
                (srv:close-display ,display)))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defun global-named (display interface)
  (find interface (srv:display-globals display)
        :key #'srv:global-interface :test #'string=))

(defun messages-on (events object-id &optional opcode)
  (remove-if-not (lambda (event)
                   (and (= object-id (first event))
                        (or (null opcode) (= opcode (second event)))))
                 events))

(defun opcodes-on (events object-id)
  (mapcar #'second (messages-on events object-id)))

(defun read-lease-events (display socket &key (close-fds t))
  "Run DISPLAY and return the events and descriptor count from SOCKET.

The received descriptors are closed unless CLOSE-FDS is NIL, so a test that is
not about a descriptor cannot leak one."
  (run-server display)
  (multiple-value-bind (events fds) (read-events-and-fds socket)
    (when close-fds
      (dolist (fd fds) (ffi:close-fd fd)))
    (values events (length fds))))

(defun bind-lease-device (display socket &key (device-id 5))
  "Run get_registry and bind the lease device global as DEVICE-ID.

Returns (values EVENTS FDS).  The caller closes FDS, which includes the initial
drm_fd descriptor."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)
  (send-bind socket 2
             (srv:global-name (global-named display "wp_drm_lease_device_v1"))
             "wp_drm_lease_device_v1" 1 device-id)
  (run-server display)
  (read-events-and-fds socket))

(defun connector-id-from (events &key (device-id 5))
  "The server-chosen connector object id in the first connector event on DEVICE-ID."
  (let ((event (find 1 (messages-on events device-id) :key #'second)))
    (destructuring-bind (id opcode reader) event
      (declare (ignore id opcode))
      (wire:read-uint reader))))

;;; ---------------------------------------------------------------------------
;;; The global and the initial burst
;;; ---------------------------------------------------------------------------

(deftest binding-the-lease-device-sends-a-descriptor-connectors-and-done
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (ok (= 1 (length fds)) "the device sends one DRM descriptor")
             (ok (equal '(0 1 2) (opcodes-on events 5))
                 "drm_fd, connector and done, in that order")
             (let ((connector (connector-id-from events)))
               (ok (equal '(0 1 2 3) (opcodes-on events connector))
                   "name, description, connector_id and done")
               (destructuring-bind (id opcode reader)
                   (first (messages-on events connector 0))
                 (declare (ignore id opcode))
                 (ok (equal "HDMI-A-1" (wire:read-string reader))))
               (destructuring-bind (id opcode reader)
                   (first (messages-on events connector 2))
                 (declare (ignore id opcode))
                 (ok (= 138 (wire:read-uint reader))
                     "the connector_id is the DRM object id"))))
        (ffi:close-fd socket)))))

(deftest a-late-client-gets-its-own-connector-and-descriptor
  (with-lease-display (display backend)
    (let ((first (raw-connect display))
          (second (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events-a fds-a) (bind-lease-device display first :device-id 5)
             (multiple-value-bind (events-b fds-b) (bind-lease-device display second :device-id 7)
               (dolist (fd (append fds-a fds-b)) (ffi:close-fd fd))
               (ok (= 1 (length fds-a)) "the first client gets a descriptor")
               (ok (= 1 (length fds-b)) "and so does the second")
               (ok (>= (connector-id-from events-a :device-id 5)
                       srv:+first-server-id+)
                   "the first connector id is server-chosen")
               (ok (>= (connector-id-from events-b :device-id 7)
                       srv:+first-server-id+)
                   "and so is the second client's, in its own range")))
        (ffi:close-fd first)
        (ffi:close-fd second)))))

;;; ---------------------------------------------------------------------------
;;; Requests and leases
;;; ---------------------------------------------------------------------------

(deftest a-submitted-lease-receives-a-descriptor-and-withdraws-the-connector
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (multiple-value-bind (reply reply-fds) (read-lease-events display socket)
                 (ok (= 1 reply-fds) "the lease descriptor arrived")
                 (ok (messages-on reply 7 0) "lease_fd was sent")
                 (ok (= 1 (length (fake-creates backend))) "the card was asked once")
                 (ok (equal '(138) (first (fake-creates backend)))
                     "with the requested connector's DRM id")
                 (ok (messages-on reply connector 4)
                     "the connector offer sent withdrawn")
                 (ok (messages-on reply 5 2)
                     "the device closed the batch with done")))))
        (ffi:close-fd socket))))

(deftest destroying-a-lease-revokes-it-and-offers-the-connector-again
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (read-lease-events display socket)
               (send-message socket 7 0 nil)
               (multiple-value-bind (reply reply-fds) (read-lease-events display socket)
                 (ok (zerop reply-fds) "destroy sends no descriptor")
                 (ok (equal '(7) (fake-revokes backend))
                     "the kernel lease was revoked with its lessee id")
                 (let ((reoffered (connector-id-from reply)))
                   (ok reoffered "the connector is offered again")
                   (ok (/= connector reoffered)
                       "as a fresh object id, since the old one was destroyed or kept"))
                 (ok (messages-on reply 5 2) "one done groups the new offer"))))
        (ffi:close-fd socket)))))

(deftest a-refused-lease-sends-finished-and-keeps-the-offer
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (setf (fake-grant-p backend) nil)
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (multiple-value-bind (reply reply-fds) (read-lease-events display socket)
                 (ok (zerop reply-fds) "no descriptor was sent")
                 (ok (messages-on reply 7 1) "finished was sent instead")
                 (ok (null (messages-on reply 5 4))
                     "the connector stays offered")
                 ;; Destroying a lease that was never granted must not revoke.
                 (send-message socket 7 0 nil)
                 (read-lease-events display socket)
                 (ok (zerop (length (fake-revokes backend)))
                     "nothing to revoke for a refused lease"))))
        (ffi:close-fd socket)))))

(deftest requesting-the-same-connector-twice-is-duplicate-connector
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (run-server display)
               (destructuring-bind (object-id code message)
                   (error-reply (read-events socket))
                 (ok (= 6 object-id) "the error names the request")
                 (ok (= 1 code) "duplicate_connector is 1")
                 (ok (search "already requested" message)))))
        (ffi:close-fd socket)))))

(deftest submitting-an-empty-request-is-empty-lease
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (declare (ignore events))
             (dolist (fd fds) (ffi:close-fd fd))
             (send-message socket 5 0
                           (lambda (buffer) (wire:put-new-id buffer 6)))
             (send-message socket 6 1
                           (lambda (buffer) (wire:put-new-id buffer 7)))
             (run-server display)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 6 object-id))
               (ok (= 2 code) "empty_lease is 2")
               (ok (search "at least one connector" message))))
        (ffi:close-fd socket)))))

(deftest a-connector-from-another-lease-device-is-wrong-device
  (with-lease-display (display backend)
    (declare (ignore backend))
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (srv:add-drm-lease-device-global
              display
              :backend (make-instance 'fake-lease-backend)
              :connectors (list (list :name "DP-1"
                                      :description "two"
                                      :connector-id 128)))
             (multiple-value-bind (events fds) (bind-lease-device display socket)
               (declare (ignore events))
               (dolist (fd fds) (ffi:close-fd fd))
               ;; Bind the second global as device 8 and take its connector.
               (let ((second-global
                       (find "wp_drm_lease_device_v1"
                             (rest (srv:display-globals display))
                             :key #'srv:global-interface :test #'string=)))
                 (send-bind socket 2 (srv:global-name second-global)
                            "wp_drm_lease_device_v1" 1 8)
                 (multiple-value-bind (events2 fds2) (read-lease-events display socket)
                   (declare (ignore fds2))
                   (let ((second-connector (connector-id-from events2 :device-id 8)))
                     (send-message socket 5 0
                                   (lambda (buffer) (wire:put-new-id buffer 6)))
                     (send-message socket 6 0
                                   (lambda (buffer) (wire:put-object buffer second-connector)))
                     (run-server display)
                     (destructuring-bind (object-id code message)
                         (error-reply (read-events socket))
                       (ok (= 6 object-id))
                       (ok (= 0 code) "wrong_device is 0")
                       (ok (search "different lease device" message))))))))
        (ffi:close-fd socket)))))

(deftest a-connector-leased-to-one-client-cannot-be-leased-again
  (with-lease-display (display backend)
    (let ((first (raw-connect display)) (second (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events-a fds-a) (bind-lease-device display first :device-id 5)
             (dolist (fd fds-a) (ffi:close-fd fd))
             (multiple-value-bind (events-b fds-b) (bind-lease-device display second :device-id 8)
               (dolist (fd fds-b) (ffi:close-fd fd))
               (let ((connector-a (connector-id-from events-a :device-id 5))
                     (connector-b (connector-id-from events-b :device-id 8)))
                 (send-message first 5 0 (lambda (buffer) (wire:put-new-id buffer 6)))
                 (send-message first 6 0
                               (lambda (buffer) (wire:put-object buffer connector-a)))
                 (send-message first 6 1 (lambda (buffer) (wire:put-new-id buffer 7)))
                 (read-lease-events display first)
                 ;; The second client's offer was withdrawn, but its old id can
                 ;; still be named in a request; the lease is refused, not granted.
                 (send-message second 8 0 (lambda (buffer) (wire:put-new-id buffer 9)))
                 (send-message second 9 0
                               (lambda (buffer) (wire:put-object buffer connector-b)))
                 (send-message second 9 1 (lambda (buffer) (wire:put-new-id buffer 10)))
                 (multiple-value-bind (reply reply-fds)
                     (read-lease-events display second)
                   (ok (zerop reply-fds) "no second descriptor")
                   (ok (messages-on reply 10 1)
                       "the second request is finished without a lease")
                   (ok (= 1 (length (fake-creates backend)))
                       "the card was only asked for the first lease")))))
        (ffi:close-fd first)
        (ffi:close-fd second)))))

(deftest releasing-a-device-keeps-its-requests-and-connectors-working
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               ;; Release the device before submitting the request.
               (send-message socket 5 1 nil)
               (multiple-value-bind (reply reply-fds) (read-lease-events display socket)
                 (ok (zerop reply-fds) "release carries no descriptor")
                 (ok (messages-on reply 5 3) "released was sent"))
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (multiple-value-bind (reply reply-fds) (read-lease-events display socket)
                 (ok (= 1 reply-fds) "the existing request still leases the connector")
                 (ok (messages-on reply 7 0)))))
        (ffi:close-fd socket)))))

(deftest destroying-a-connector-offer-does-not-affect-a-request
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket connector 0 nil)
               (run-server display)
               (read-events socket)
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (multiple-value-bind (reply reply-fds) (read-lease-events display socket)
                 (ok (= 1 reply-fds) "the request still grants a lease")
                 (ok (messages-on reply 7 0)))))
        (ffi:close-fd socket)))))

(deftest revoking-a-lease-finishes-it-and-offers-the-connector-again
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (read-lease-events display socket)
               (let ((record (srv:global-data (global-named display
                                                             "wp_drm_lease_device_v1"))))
                 (srv:revoke-drm-leases record)
                 (multiple-value-bind (reply reply-fds)
                     (read-lease-events display socket)
                   (ok (zerop reply-fds) "a revoke sends no descriptor")
                   (ok (messages-on reply 7 1) "the lease receives finished")
                   (ok (equal '(7) (fake-revokes backend))
                       "the kernel lease was revoked once")
                   (ok (connector-id-from reply)
                       "and the connector is offered to another lease")))
               ;; Destroying the already-finished lease must not revoke twice.
               (send-message socket 7 0 nil)
               (read-lease-events display socket)
               (ok (= 1 (length (fake-revokes backend)))
                   "a finished lease is not revoked again on destroy")))
        (ffi:close-fd socket)))))

(deftest removing-a-lease-device-withdraws-its-global-and-leases
  (with-lease-display (display backend)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (events fds) (bind-lease-device display socket)
             (dolist (fd fds) (ffi:close-fd fd))
             (let ((connector (connector-id-from events)))
               (send-message socket 5 0
                             (lambda (buffer) (wire:put-new-id buffer 6)))
               (send-message socket 6 0
                             (lambda (buffer) (wire:put-object buffer connector)))
               (send-message socket 6 1
                             (lambda (buffer) (wire:put-new-id buffer 7)))
               (read-lease-events display socket)
               (let ((record (srv:global-data (global-named display
                                                             "wp_drm_lease_device_v1"))))
                 (srv:remove-drm-lease-device-global display record)
                 (ok (null (global-named display "wp_drm_lease_device_v1"))
                     "the global is gone from the display")
                 (multiple-value-bind (reply reply-fds)
                     (read-lease-events display socket)
                   (ok (zerop reply-fds))
                   (ok (messages-on reply 7 1)
                       "the live lease was finished")
                   (ok (equal '(7) (fake-revokes backend)))))))
        (ffi:close-fd socket)))))

;;; ---------------------------------------------------------------------------
;;; The framework side
;;; ---------------------------------------------------------------------------

(defun make-connector (&key (name "HDMI-A-1") (id 138) (status :connected)
                            (encoders '()))
  (drm::%make-drm-connector :id id :name name :type 11 :type-id 1
                            :status status :modes '() :encoders encoders))

(defun make-encoder (&key (id 5) (possible-crtcs 1))
  (drm::%make-drm-encoder :id id :type 0 :crtc-id 0
                          :possible-crtcs possible-crtcs :possible-clones 0))

(defun make-crtc (&key (id 33) (buffer-id 0))
  (drm::%make-drm-crtc :id id :buffer-id buffer-id))

(defun make-inventory (&key connectors crtcs (encoders '()))
  (drm::%make-drm-inventory :driver-name "test" :driver-version "1"
                            :connectors connectors :crtcs crtcs
                            :encoders encoders))

(defun make-plane (&key (id 40) (possible-crtcs 1))
  (drm::%make-drm-plane :id id :type :primary :possible-crtcs possible-crtcs))

(deftest lease-objects-include-connector-crtc-and-its-planes
  (let* ((inventory (make-inventory
                     :connectors (list (make-connector :id 138))
                     :crtcs (list (make-crtc :id 33) (make-crtc :id 34))))
         (planes (list (make-plane :id 40 :possible-crtcs #b01)
                       (make-plane :id 41 :possible-crtcs #b10))))
    (ok (equal '(138 33 40)
               (drm:drm-lease-objects inventory planes '(138)))
        "the connector, its CRTC and the plane that CRTC can use"))
  (let* ((encoders (list (make-encoder :id 5 :possible-crtcs #b01)
                         (make-encoder :id 6 :possible-crtcs #b10)))
         (inventory (make-inventory
                     :connectors (list (make-connector :id 138 :encoders '(5))
                                       (make-connector :id 128 :name "DP-1"
                                                       :encoders '(6)))
                     :crtcs (list (make-crtc :id 33) (make-crtc :id 34 :buffer-id 9))
                     :encoders encoders))
         (planes (list (make-plane :id 40 :possible-crtcs #b01)
                       (make-plane :id 41 :possible-crtcs #b10))))
    (ok (equal '(138 33 40 128 34 41)
               (drm:drm-lease-objects inventory planes '(138 128)))
        "each connector takes its own CRTC and only that CRTC's planes"))
  (let ((inventory (make-inventory :connectors (list (make-connector :id 138))
                                   :crtcs (list (make-crtc :id 33)))))
    (ok (signals (drm:drm-lease-objects inventory '() '(999)) 'error)
        "a connector the card does not have is refused")))

(defclass recording-lease-device (drm:drm-device)
  ((lease-inventory :initarg :inventory :initform nil
                    :accessor recording-lease-inventory)
   (lease-calls :initform '() :accessor recording-lease-calls)
   (lease-fd :initarg :lease-fd :initform :ask :accessor recording-lease-fd)))

(defmethod drm:drm-inventory ((device recording-lease-device) &key (probe t))
  (declare (ignore probe))
  (recording-lease-inventory device))

(defmethod drm:drm-lease-create ((device recording-lease-device) connector-ids
                                 &key flags)
  (push (list :create connector-ids flags) (recording-lease-calls device))
  (values (if (eq (recording-lease-fd device) :ask)
              (ffi:memfd-create "cl-wayland-lease-test")
              (recording-lease-fd device))
          17))

(defmethod drm:drm-lease-revoke ((device recording-lease-device) lessee-id)
  (push (list :revoke lessee-id) (recording-lease-calls device))
  t)

(defun recording-lease-card (&rest initargs)
  "A recording DRM device with an open-looking descriptor and one connector."
  (apply #'make-instance 'recording-lease-device
         :path "memory" :fd 5
         :inventory (make-inventory
                     :connectors (list (make-connector :id 138))
                     :crtcs (list (make-crtc :id 33)))
         initargs))

(deftest the-framework-backend-forwards-its-calls-to-the-card
  (let* ((card (recording-lease-card))
         (backend (lease:make-drm-lease-backend
                   :device card
                   :fd-function (lambda () (ffi:memfd-create "cl-wayland-lease-node")))))
    (let ((fd (srv:drm-lease-device-fd backend)))
      (ok (>= fd 0) "the backend opens a fresh descriptor")
      (ffi:close-fd fd))
    (multiple-value-bind (fd lessee-id) (srv:drm-lease-create backend '(138))
      (ok (>= fd 0) "create returns a lease descriptor")
      (ok (= 17 lessee-id) "and the card's lessee id")
      (ffi:close-fd fd))
    (ok (srv:drm-lease-revoke backend 17))
    (ok (equal '((:create (138) nil) (:revoke 17))
               (reverse (recording-lease-calls card)))
        "create then revoke, with the connector id and the lessee id")))

(deftest the-framework-advertises-connected-connectors-only
  (let* ((card (recording-lease-card
                :inventory (make-inventory
                            :connectors (list (make-connector :id 138)
                                              (make-connector :id 128 :name "DP-1"
                                                              :status :disconnected))
                            :crtcs (list (make-crtc :id 33)))))
         (specs (lease:drm-lease-connector-specs card)))
    (ok (= 1 (length specs)) "a disconnected connector is not offered")
    (ok (equal "HDMI-A-1" (getf (first specs) :name)))
    (ok (equal 138 (getf (first specs) :connector-id)))
    (ok (search "HDMI-A" (getf (first specs) :description)))))

(deftest a-lease-device-global-is-registered-for-an-open-card
  (with-lease-display (display backend)
    (declare (ignore backend))
    (let ((specs (lease:drm-lease-connector-specs (recording-lease-card))))
      (ok (= 1 (length specs)))
      (let ((count (length (srv:display-globals display))))
        (let ((record (lease:add-drm-lease-device-global
                       display
                       :device (recording-lease-card)
                       :path "memory")))
          (ok record "a lease device record is returned")
          (ok (= (1+ count) (length (srv:display-globals display)))
              "one global was added")
          (ok (srv:drm-lease-device-record-p record))
          (ok (= 1 (length (srv:drm-lease-device-record-connectors record))))
          (ok (srv:drm-lease-connector-offered-p
               (first (srv:drm-lease-device-record-connectors record)))
              "the connector is offered at registration"))))))

(deftest each-card-gets-its-own-lease-device-and-sync
  ;; A multi-GPU session advertises one lease device per card, and each device's
  ;; connector list follows its own card rather than the first card's (D275).
  (with-lease-display (display backend)
    (declare (ignore backend))
    (let* ((before (length (srv:display-globals display)))
           (card-one (recording-lease-card))
           (card-two (let ((card (recording-lease-card)))
                       (setf (recording-lease-inventory card)
                             (make-inventory
                              :connectors (list (make-connector :id 128 :name "DP-1"))
                              :crtcs (list (make-crtc :id 34))))
                       card))
           (one (lease:add-drm-lease-device-global display
                                                   :device card-one :path "card1"))
           (two (lease:add-drm-lease-device-global display
                                                   :device card-two :path "card2")))
      (ok (= (+ before 2) (length (srv:display-globals display)))
          "one lease device global per card")
      (ok (equal "HDMI-A-1"
                 (srv:drm-lease-connector-record-name
                  (first (srv:drm-lease-device-record-connectors one))))
          "the first card offers its own connector")
      (ok (equal "DP-1"
                 (srv:drm-lease-connector-record-name
                  (first (srv:drm-lease-device-record-connectors two))))
          "the second card offers its own")
      (setf (recording-lease-inventory card-one)
            (make-inventory
             :connectors (list (make-connector :id 139 :name "HDMI-A-2"))
             :crtcs (list (make-crtc :id 33))))
      (lease:sync-drm-lease-connectors one :device card-one)
      (ok (equal "HDMI-A-2"
                 (srv:drm-lease-connector-record-name
                  (first (srv:drm-lease-device-record-connectors one))))
          "syncing the first card updates its offers")
      (ok (equal "DP-1"
                 (srv:drm-lease-connector-record-name
                  (first (srv:drm-lease-device-record-connectors two))))
          "and leaves the second card's offers alone"))))

(deftest syncing-connectors-follows-hotplug
  (with-lease-display (display backend)
    (let* ((card (recording-lease-card))
           (record (srv:add-drm-lease-device-global
                    display :backend backend
                    :connectors (list (list :name "HDMI-A-1"
                                            :description "one"
                                            :connector-id 138)))))
      (setf (recording-lease-inventory card)
            (make-inventory
             :connectors (list (make-connector :id 128 :name "DP-1"))
             :crtcs (list (make-crtc :id 33))))
      (lease:sync-drm-lease-connectors record :device card)
      (let ((connectors (srv:drm-lease-device-record-connectors record)))
        (ok (= 1 (length connectors)) "the vanished connector was dropped")
        (ok (equal "DP-1" (srv:drm-lease-connector-record-name (first connectors))))
        (ok (srv:drm-lease-connector-offered-p (first connectors)))))))
