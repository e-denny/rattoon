;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The per-card KMS worker, immutable requests/completions, proxy device,
;;;; asynchronous presentation, buffer references, cursor bypass/serialisation,
;;;; pause/resume/fallback and the direct-ioctl guard (D348).

(in-package #:cl-user)

(uiop:define-package #:wayland.test.kms-thread
  (:use #:cl #:rove)
  (:documentation
   "Tests for the rattoon-kms-<card> worker and its main-thread seams.")
  (:local-nicknames
   (:drm :cf.backend.drm)
   (:vt :cf.backend.vt)
   (:li :cf.backend.libinput)
   (:session :cf.session)
   (:ffi :wayland.ffi)
   (:thread :wayland.thread)
   (:srv :wayland.server)
   (:harness :wayland.test.thread-harness)
   (:bt :bordeaux-threads)))

(in-package #:wayland.test.kms-thread)

;;; ---------------------------------------------------------------------------
;;; A recording card and hand-built inventory/mode values
;;; ---------------------------------------------------------------------------

(defun make-mode (&key (name "1024x768") (width 1024) (height 768))
  (drm::%make-drm-mode :name name :clock 65000
                       :hdisplay width :hsync-start (+ width 24)
                       :hsync-end (+ width 136) :htotal (+ width 320) :hskew 0
                       :vdisplay height :vsync-start (+ height 3)
                       :vsync-end (+ height 6) :vtotal (+ height 38) :vscan 0
                       :vrefresh 60 :flags 0 :type 8))

(defun make-inventory ()
  (let* ((mode (make-mode))
         (connector (drm::%make-drm-connector
                     :id 7 :name "Virtual-1" :type 0 :type-id 1
                     :status :connected :mm-width 0 :mm-height 0
                     :encoder-id 5 :modes (list mode) :encoders '(5)))
         (crtc (drm::%make-drm-crtc
                :id 33 :buffer-id 0 :x 0 :y 0
                :width (drm::drm-mode-hdisplay mode)
                :height (drm::drm-mode-vdisplay mode)
                :mode-valid-p t :mode mode))
         (encoder (drm::%make-drm-encoder
                   :id 5 :type 0 :crtc-id 33 :possible-crtcs 1 :possible-clones 0)))
    (drm::%make-drm-inventory
     :driver-name "vkms" :driver-version "1.0.0"
     :connectors (list connector) :crtcs (list crtc)
     :encoders (list encoder) :framebuffers '(55 77 99))))

(defclass recording-kms-device (drm:drm-device)
  ((calls :initform '() :accessor kd-calls)
   (inventory :initarg :inventory :initform (make-inventory) :accessor kd-inventory)
   (flip-error :initform nil :accessor kd-flip-error)
   (flip-error-errno :initarg :flip-error-errno :initform 22
                     :accessor kd-flip-error-errno)
   (handles :initform 0 :accessor kd-handles)
   (framebuffers :initform 0 :accessor kd-framebuffers)
   (cursor-x :initform nil :accessor kd-cursor-x)
   (cursor-y :initform nil :accessor kd-cursor-y)
   (cursor-handle :initform nil :accessor kd-cursor-handle)
   (queue-flip-error-fn :initform nil :accessor kd-queue-flip-error-fn)
   (master :initform nil :accessor kd-master)
   (leases :initform '() :accessor kd-leases)))

(defun new-kms-device (&rest initargs)
  "A recording device with a real (but unused) memfd descriptor so open-p is true."
  (let ((device (apply #'make-instance 'recording-kms-device
                       :fd (ffi:memfd-create "cl-wayland-kms-thread-test")
                       :path "/dev/dri/card-test" :driver-name "vkms"
                       initargs)))
    device))

(defun kd-record (device record)
  (push record (kd-calls device))
  record)

(defun kd-recorded (device)
  (reverse (kd-calls device)))

(defun kd-first (device kind)
  (find kind (kd-recorded device)
        :key (lambda (call) (if (consp call) (first call) call))))

(defun kd-count (device kind)
  (count kind (kd-recorded device)
         :key (lambda (call) (if (consp call) (first call) call))))

(defmethod drm:drm-descriptor-open-p ((device recording-kms-device))
  (and (drm:drm-device-fd device)
       (ffi:fd-open-p (drm:drm-device-fd device))))

(defmethod drm:drm-inventory ((device recording-kms-device) &key (probe t))
  (kd-record device (list :inventory probe))
  (kd-inventory device))

(defmethod drm:drm-client-cap ((device recording-kms-device) capability value)
  (declare (ignore capability value))
  (kd-record device :client-cap)
  nil)

(defmethod drm:drm-claim-dumb ((device recording-kms-device) width height bits-per-pixel)
  (kd-record device (list :create-dumb width height bits-per-pixel))
  (let ((pitch (* width 4)))
    (values (incf (kd-handles device)) pitch (* pitch height))))

(defmethod drm:drm-map-dumb-memory ((device recording-kms-device) handle size)
  (kd-record device (list :map-dumb handle size))
  :fake-mapping)

(defmethod drm:drm-unmap-dumb-memory ((device recording-kms-device) buffer)
  (kd-record device (list :unmap-dumb (drm::dumb-buffer-handle buffer)))
  (values))

(defmethod drm:drm-allocate-framebuffer ((device recording-kms-device) buffer)
  (kd-record device (list :add-framebuffer
                          (drm::dumb-buffer-width buffer)
                          (drm::dumb-buffer-height buffer)
                          (drm::dumb-buffer-handle buffer)))
  (incf (kd-framebuffers device)))

(defmethod drm:drm-release-framebuffer ((device recording-kms-device) id)
  (kd-record device (list :remove-framebuffer id))
  (values))

(defmethod drm:drm-release-dumb ((device recording-kms-device) handle)
  (kd-record device (list :destroy-dumb handle))
  (values))

(defmethod drm:drm-query-master ((device recording-kms-device))
  (kd-master device))

(defmethod drm:drm-request-master ((device recording-kms-device))
  (kd-record device :take-master)
  (setf (kd-master device) t)
  (values))

(defmethod drm:drm-release-master ((device recording-kms-device))
  (kd-record device :drop-master)
  (setf (kd-master device) nil)
  (values))

(defmethod drm:drm-program-crtc ((device recording-kms-device)
                                 crtc-id framebuffer-id x y connector-ids mode)
  (kd-record device (list :set-crtc crtc-id framebuffer-id x y
                          (copy-list connector-ids)
                          (and mode (drm:drm-mode-name mode))))
  (values))

(defmethod drm:drm-queue-page-flip ((device recording-kms-device)
                                    crtc-id framebuffer-id user-data &key async-p)
  (kd-record device (list :flip crtc-id framebuffer-id user-data :async-p async-p))
  (when (functionp (kd-queue-flip-error-fn device))
    (funcall (kd-queue-flip-error-fn device) crtc-id framebuffer-id user-data))
  (when (kd-flip-error device)
    (error 'drm:drm-error :operation :queue-page-flip
                          :errno (kd-flip-error-errno device)
                          :path (drm:drm-device-path device)))
  (values))

(defmethod drm:drm-read-events ((device recording-kms-device) &key (timeout-ms -1))
  (declare (ignore timeout-ms))
  (kd-record device :read-events)
  '())

(defmethod drm:drm-lease-create ((device recording-kms-device) connector-ids &key flags)
  (declare (ignore flags))
  (kd-record device (list :lease-create (copy-list connector-ids)))
  (values (ffi:memfd-create "cl-wayland-kms-lease") 17))

(defmethod drm:drm-lease-revoke ((device recording-kms-device) lessee-id)
  (kd-record device (list :lease-revoke lessee-id))
  (push lessee-id (kd-leases device))
  t)

(defmethod drm:drm-syncobj-timeline-supported-p ((device recording-kms-device))
  (kd-record device :syncobj-supported)
  t)

(defmethod drm:drm-syncobj-create ((device recording-kms-device) &key signaled)
  (kd-record device (list :syncobj-create signaled))
  42)

(defmethod drm:drm-syncobj-destroy-timeline ((device recording-kms-device) handle)
  (kd-record device (list :syncobj-destroy handle))
  t)

(defmethod drm:drm-syncobj-timeline-signal ((device recording-kms-device) handle point)
  (kd-record device (list :syncobj-signal handle point))
  t)

(defmethod drm:drm-syncobj-timeline-wait ((device recording-kms-device) handle point
                                          &key (timeout-ms 1000))
  (kd-record device (list :syncobj-wait handle point timeout-ms))
  t)

(defmethod drm:drm-device-set-cursor-bo ((device recording-kms-device)
                                         crtc-id handle width height)
  (kd-record device (list :set-cursor crtc-id handle width height))
  (setf (kd-cursor-handle device) handle)
  t)

(defmethod drm:drm-device-move-cursor ((device recording-kms-device) crtc-id x y)
  (kd-record device (list :move-cursor crtc-id x y))
  (setf (kd-cursor-x device) x (kd-cursor-y device) y)
  t)

(defmethod drm:drm-add-framebuffer2 ((device recording-kms-device)
                                     &key width height fourcc handle pitch offset modifier)
  (kd-record device (list :add-framebuffer2 width height fourcc handle pitch offset modifier))
  (incf (kd-framebuffers device)))

(defmethod drm:drm-import-dmabuf ((device recording-kms-device) descriptor)
  (kd-record device (list :import-dmabuf descriptor))
  (incf (kd-handles device)))

(defmethod drm:drm-release-dmabuf-import ((device recording-kms-device) handle)
  (kd-record device (list :release-import handle))
  handle)

(defun wait-until (predicate &key (timeout 1.0))
  "Wait for PREDICATE to become true, bounded; returns true when it did."
  (let ((deadline (+ (ffi:monotonic-seconds) timeout)))
    (loop
      (when (funcall predicate) (return t))
      (when (>= (ffi:monotonic-seconds) deadline) (return nil))
      (sleep 0.01))))

(defun drain-and-dispatch (card &key (timeout 0.05))
  "Let the card's worker consume its inbox and drain completions on main."
  (let ((deadline (+ (ffi:monotonic-seconds) timeout)))
    (loop
      (drm:kms-card-drain card)
      (when (>= (ffi:monotonic-seconds) deadline) (return)))
    (drm:kms-card-drain card)))

(defmacro with-kms-card ((card device &rest options) &body body)
  `(let* ((,device (new-kms-device))
          (,card (drm:start-kms-card
                  :name (format nil "rattoon-kms-test-~D" (get-universal-time))
                  :device ,device :synthetic t ,@options)))
     (unwind-protect (locally ,@body)
       (drm:stop-kms-card ,card))))

;;; ---------------------------------------------------------------------------
;;; Worker ownership, request/reply and direct-ioctl guard
;;; ---------------------------------------------------------------------------

(deftest kms-worker-owns-the-card-and-runs-a-named-thread
  (with-kms-card (card device)
    (let ((entry (thread:find-thread-entry (drm:kms-card-name card)))
          (proxy (drm:kms-card-proxy-device card)))
      (ok (not (null entry)) "a named rattoon-kms-* entry is registered")
      (ok (thread:thread-entry-alive-p entry))
      (ok (typep proxy 'drm::kms-proxy-device))
      (ok (drm:drm-device-proxy-p proxy))
      (ok (eq (drm:drm-device-owner-thread device)
              (thread:thread-entry-thread entry))
          "the device records the worker thread as its owner")
      ;; A generic call through the proxy runs on the worker and records there.
      (ok (drm:drm-inventory proxy))
      (ok (kd-first device :inventory))
      ;; A direct kernel call on the owner device from main is refused.
      (ok (signals (drm:drm-map-dumb-offset device 1) 'drm:drm-error)
          "main cannot call a kernel method on the worker-owned device directly")
      (ok (eq t (drm::kms-card-request card :test-require-thread nil))
          "requests execute on the worker thread"))))

(deftest kms-control-catalog-round-trips-through-the-worker
  (with-kms-card (card device)
    (let ((proxy (drm:kms-card-proxy-device card)))
      (ok (not (drm:drm-query-master proxy)) "master state starts false")
      (drm:drm-request-master proxy)
      (ok (drm:drm-query-master proxy))
      (drm:drm-release-master proxy)
      (ok (not (drm:drm-query-master proxy)))
      (ok (drm:drm-syncobj-timeline-supported-p proxy))
      (ok (= 42 (drm:drm-syncobj-create proxy :signaled t)))
      (ok (drm:drm-syncobj-timeline-signal proxy 42 3))
      (ok (drm:drm-syncobj-timeline-wait proxy 42 3 :timeout-ms 10))
      (ok (drm:drm-syncobj-destroy-timeline proxy 42))
      (multiple-value-bind (fd id) (drm:drm-lease-create proxy '(7))
        (ok (>= fd 0))
        (ok (= 17 id))
        (ffi:close-fd fd))
      (ok (drm:drm-lease-revoke proxy 17))
      (ok (member 17 (kd-leases device)))
      (ok (kd-first device :lease-create))
      (ok (kd-first device :syncobj-signal))
      (ok (kd-first device :syncobj-wait)))))

(deftest kms-proxy-opens-a-scanout-and-presents-with-an-injected-completion
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (scanout (drm:drm-open-scanout proxy :buffer-count 2))
           (buffer (drm:drm-scanout-buffer scanout 1))
           (user-data nil))
      (unwind-protect
           (progn
             (ok (= 2 (drm:drm-scanout-buffer-count scanout)))
             (ok (eq proxy (drm:drm-scanout-device scanout)))
             (ok (kd-first device :take-master))
             (ok (kd-first device :set-crtc)
                 "the scanout opened with legacy SETCRTC on the worker")
             (ok (= 2 (kd-count device :create-dumb)))
             ;; Queue a flip and complete it through the worker event seam.
             (setf user-data (drm:drm-scanout-queue-flip scanout buffer))
             (drm:kms-card-inject-event
              card (list :type :flip-complete :length 32 :user-data user-data
                         :tv-sec 1 :tv-usec 500000 :sequence 4 :crtc-id 33))
             (let ((event (drm:drm-scanout-await-flip scanout :timeout-ms 500)))
               (ok (eq :flip-complete (getf event :type)))
               (ok (= user-data (getf event :user-data)))
               (ok (= 1 (drm:drm-scanout-frames scanout)))
               (ok (= 1 (drm:drm-scanout-front scanout))
                   "the completed flip made its buffer the front")))
        (drm:drm-close-scanout scanout))
      (ok (kd-first device :drop-master)))))

;;; ---------------------------------------------------------------------------
;;; Asynchronous presentation, queueing, timeouts and refusals
;;; ---------------------------------------------------------------------------

(deftest kms-present-is-asynchronous-and-queues-behind-the-flip-in-flight
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 1024 :height 768 :bits-per-pixel 32
                                     :depth 24 :handle 7 :pitch 4096 :size 10)))
           (seen '()))
      (let ((id1 (drm:kms-submit-present
                  card :crtc-id 33 :framebuffer-id fb :user-data 101
                  :buffer-index 1 :direct-p nil :timeout-ms 500
                  :callback (lambda (completion)
                              (push (list :first (drm:kms-completion-status completion)
                                          (getf (drm:kms-completion-value completion) :event))
                                    seen))))
            (id2 (drm:kms-submit-present
                  card :crtc-id 33 :framebuffer-id fb :user-data 102
                  :buffer-index 0 :direct-p nil :timeout-ms 500
                  :callback (lambda (completion)
                              (push (list :second (drm:kms-completion-status completion))
                                    seen)))))
        (ok (integerp id1))
        (ok (integerp id2))
        (drain-and-dispatch card :timeout 0.1)
        (ok (= 1 (kd-count device :flip))
            "only the first present was issued while its flip is in flight")
        ;; Complete the first; the queued second is issued next.
        (drm:kms-card-inject-event
         card (list :type :flip-complete :length 32 :user-data 101
                    :tv-sec 1 :tv-usec 0 :sequence 1 :crtc-id 33))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (= 2 (kd-count device :flip)))
                        :timeout 0.5))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (find :first seen :key #'first))
                        :timeout 0.5))
        (ok (eq :ok (second (find :first seen :key #'first))))
        (ok (consp (third (find :first seen :key #'first))))
        ;; Complete the second.
        (drm:kms-card-inject-event
         card (list :type :flip-complete :length 32 :user-data 102
                    :tv-sec 2 :tv-usec 0 :sequence 2 :crtc-id 33))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (find :second seen :key #'first))
                        :timeout 0.5))
        (ok (eq :ok (second (find :second seen :key #'first))))
        (let ((stats (drm:kms-card-statistics card)))
          (ok (>= (getf stats :flip-completions) 2))
          (ok (getf stats :requests)))))))

(deftest kms-present-timeout-and-refusal-are-reported-without-hanging
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 640 :height 480 :bits-per-pixel 32
                                     :depth 24 :handle 9 :pitch 2560 :size 10)))
           (status nil))
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 201
                 :buffer-index 0 :timeout-ms 30
                 :callback (lambda (completion) (setf status (drm:kms-completion-status completion))))))
        (declare (ignorable id))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (not (null status)))
                        :timeout 1.0))
        (ok (eq :timeout status) "a flip whose vblank never comes is cancelled"))
      ;; A refused queue answers an error completion immediately.
      (setf (kd-flip-error device) t
            status nil)
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 202
                 :buffer-index 0 :timeout-ms 500
                 :callback (lambda (completion) (setf status (drm:kms-completion-status completion))))))
        (declare (ignorable id))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (not (null status)))
                        :timeout 1.0))
        (ok (eq :error status))
        (let ((stats (drm:kms-card-statistics card)))
          (ok (>= (getf stats :flip-timeouts) 1)))))))

(deftest kms-buffer-references-defer-destruction-until-the-present-completes
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (buffer (drm:drm-create-dumb proxy 64 64 :depth 32))
           (fb (drm:drm-add-framebuffer proxy buffer))
           (destroyed-p nil))
      (drm:drm-map-dumb proxy buffer)
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 301
                 :buffer-index nil :direct-p t :buffer buffer
                 :timeout-ms 500
                 :callback (lambda (completion)
                             (declare (ignore completion))
                             (setf destroyed-p t)))))
        (declare (ignorable id))
        (ok (= 1 (drm:kms-card-buffer-refcount card buffer)))
        (ok (drm:kms-card-buffer-retained-p card buffer))
        ;; Destroying while a request names the buffer defers it.
        (drm:drm-destroy-dumb proxy buffer)
        (ok (null (kd-first device :destroy-dumb))
            "the buffer is not unmapped while a flip still names it")
        (drm:kms-card-inject-event
         card (list :type :flip-complete :length 32 :user-data 301
                    :tv-sec 1 :tv-usec 0 :sequence 9 :crtc-id 33))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (not (null destroyed-p)))
                        :timeout 0.5))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (not (null (kd-first device :destroy-dumb))))
                        :timeout 0.5))
        (ok (zerop (drm:kms-card-buffer-refcount card buffer)))))))

;;; ---------------------------------------------------------------------------
;;; Cursor bypass, authority and serialisation with flips
;;; ---------------------------------------------------------------------------

(defun cursor-snapshot (&key (authority :input) (x 100d0) (y 80d0)
                             (handle 12) (visible-p t) (width 1024) (height 768)
                             (scale 1) (hotspot-x 1) (hotspot-y 1)
                             (crtc-id 33) (output-id "card-test:Virtual-1"))
  (drm:make-kms-cursor-snapshot
   :output-id output-id :card-id "rattoon-kms-test" :crtc-id crtc-id
   :handle handle :picture-width 64 :picture-height 64
   :geometry-width width :geometry-height height
   :pointer-x x :pointer-y y :hotspot-x hotspot-x :hotspot-y hotspot-y
   :scale scale :visible-p visible-p :available-p t :authority authority))

(deftest kms-cursor-plane-follows-authority-and-clamps-to-the-output-box
  (with-kms-card (card device)
    ;; No flip in flight when the cursor planes are set.
    (let ((snapshot (cursor-snapshot :authority :input :x 100d0 :y 80d0)))
      (drm:publish-kms-cursor-snapshot card snapshot)
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (not (null (kd-first device :set-cursor))))
                      :timeout 0.5))
      (ok (equal '(33 12 64 64) (rest (kd-first device :set-cursor))))
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (not (null (kd-first device :move-cursor))))
                      :timeout 0.5))
      (ok (equal '(33 99 79) (rest (kd-first device :move-cursor)))
          "hotspot is subtracted before scaling")
      ;; Input-authority positions move the plane directly.
      (drm:submit-kms-cursor-position
       card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                          :x 500d0 :y 400d0)
       :from-input t)
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (eql 499 (kd-cursor-x device)))
                      :timeout 0.5))
      (ok (= 399 (kd-cursor-y device)))
      ;; A position outside the box is clamped on the worker.
      (drm:submit-kms-cursor-position
       card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                          :x 5000d0 :y -50d0)
       :from-input t)
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (eql 1022 (kd-cursor-x device)))
                      :timeout 0.5))
      (ok (= -1 (kd-cursor-y device))
          "the hotspot can hang the plane one pixel off the edge")
      ;; Main authority ignores the direct input path and uses the absolute one.
      (let ((moves (kd-count device :move-cursor)))
        (drm:publish-kms-cursor-snapshot
         card (cursor-snapshot :authority :main :x 200d0 :y 150d0))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (eql 199 (kd-cursor-x device)))
                        :timeout 0.5))
        (drm:submit-kms-cursor-position
         card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                            :x 700d0 :y 500d0)
         :from-input t)
        (sleep 0.1)
        (drm:kms-card-drain card)
        (ok (= (1+ moves) (kd-count device :move-cursor))
            "an :input position is ignored while authority is :main")
        (drm:submit-kms-cursor-position
         card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                            :x 300d0 :y 250d0))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (eql 299 (kd-cursor-x device)))
                        :timeout 0.5))))))

(deftest kms-cursor-commits-are-serialised-with-flips
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 640 :height 480 :bits-per-pixel 32
                                     :depth 24 :handle 9 :pitch 2560 :size 10)))
           (completion nil))
      (drm:publish-kms-cursor-snapshot
       card (cursor-snapshot :authority :input :x 50d0 :y 40d0 :handle 12))
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (not (null (kd-first device :move-cursor))))
                      :timeout 0.5))
      ;; Issue a flip, then a cursor move during the flip.
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 401
                 :buffer-index 0 :timeout-ms 500
                 :callback (lambda (c) (setf completion c)))))
        (declare (ignorable id))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (not (null (kd-first device :flip))))
                        :timeout 0.5))
        (let ((before (kd-count device :move-cursor)))
          (drm:submit-kms-cursor-position
           card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                              :x 300d0 :y 300d0)
           :from-input t)
          (drm:publish-kms-cursor-snapshot
           card (cursor-snapshot :authority :input :x 310d0 :y 310d0 :handle 13))
          (sleep 0.1)
          (drm:kms-card-drain card)
          (ok (= before (kd-count device :move-cursor))
              "a cursor move during a flip is deferred, not applied mid-flip")
          (ok (= 1 (kd-count device :set-cursor))
              "an image change during a flip is deferred too")
          (drm:kms-card-inject-event
           card (list :type :flip-complete :length 32 :user-data 401
                      :tv-sec 1 :tv-usec 0 :sequence 3 :crtc-id 33))
          (ok (wait-until (lambda ()
                            (drm:kms-card-drain card)
                            (= (1+ before) (kd-count device :move-cursor)))
                          :timeout 0.5))
          (ok (wait-until (lambda ()
                            (drm:kms-card-drain card)
                            (= 2 (kd-count device :set-cursor)))
                          :timeout 0.5))
          ;; The flip call happened before the deferred cursor commit.
          (let* ((calls (kd-recorded device))
                 (flip-index (position :flip calls
                                       :key (lambda (call)
                                              (if (consp call) (first call) call))
                                       :from-end nil))
                 (move-index (position :move-cursor calls
                                       :key (lambda (call)
                                              (if (consp call) (first call) call))
                                       :from-end t)))
            (ok (< flip-index move-index)
                "the plane never shows a picture from a frame not yet presented"))
          (ok (wait-until (lambda () (not (null completion))) :timeout 0.5)))))))

(deftest deferred-cursor-commit-still-records-motion-to-plane-latency
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 640 :height 480 :bits-per-pixel 32
                                     :depth 24 :handle 9 :pitch 2560 :size 10)))
           (completion nil))
      (drm:publish-kms-cursor-snapshot
       card (cursor-snapshot :authority :input :x 50d0 :y 40d0 :handle 12))
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (not (null (kd-first device :move-cursor))))
                      :timeout 0.5))
      (drm:kms-submit-present
       card :crtc-id 33 :framebuffer-id fb :user-data 402
       :buffer-index 0 :timeout-ms 500
       :callback (lambda (c) (setf completion c)))
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (not (null (kd-first device :flip))))
                      :timeout 0.5))
      (drm:submit-kms-cursor-position
       card (drm:make-kms-cursor-position
             :output-id "card-test:Virtual-1" :x 300d0 :y 300d0
             :time (- (ffi:monotonic-seconds) 0.01))
       :from-input t)
      (sleep 0.1)
      (drm:kms-card-drain card)
      (ok (null (getf (drm:kms-card-statistics card)
                      :motion-to-cursor-plane-latency))
          "a deferred move is not counted before its plane commit")
      (drm:kms-card-inject-event
       card (list :type :flip-complete :length 32 :user-data 402
                  :tv-sec 1 :tv-usec 0 :sequence 4 :crtc-id 33))
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (eql 299 (kd-cursor-x device)))
                      :timeout 0.5))
      (let ((stats (drm:kms-card-statistics card)))
        (ok (plusp (or (getf stats :motion-to-cursor-plane-latency) 0d0))
            "the deferred commit records its motion-to-plane latency"))
      (ok (wait-until (lambda () (not (null completion))) :timeout 0.5)))))

(deftest vt-output-threaded-present-and-fallback-seams-work
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (output (make-instance 'vt:vt-output
                                  :session nil :path "fake-card" :threads t
                                  :buffer-count 2))
           (scanout (drm:drm-open-scanout proxy :buffer-count 2))
           (buffer (drm:drm-scanout-buffer scanout 1))
           (user-data nil))
      (setf (vt::vt-output-kms-card output) card
            (vt::vt-output-device output) proxy
            (vt::vt-output-width output) 1024
            (vt::vt-output-height output) 768
            (vt::vt-output-scanout output) scanout
            (vt::vt-output-current-buffer output) buffer)
      ;; Queue a triple-buffered composited present through the output seam.
      (ok (eq :queued (vt:vt-output-present-composited output :queue-p t)))
      (ok (drm:drm-scanout-pending-p scanout))
      (setf user-data (drm::drm-pending-flip-user-data
                       (drm::drm-scanout-pending scanout)))
      (drm:kms-card-inject-event
       card (list :type :flip-complete :length 32 :user-data user-data
                  :tv-sec 1 :tv-usec 0 :sequence 1 :crtc-id 33))
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (not (drm:drm-scanout-pending-p scanout)))
                      :timeout 0.5))
      (ok (= 1 (drm:drm-scanout-frames scanout)))
      (ok (eq :flip-complete (getf (drm:drm-scanout-last-event scanout) :type)))
      (ok (= 1 (drm:drm-scanout-front scanout)))
      ;; Fallback swaps the scanout to the direct device and turns the seam off.
      (vt::vt-output-kms-fallback output card device 'test-fallback)
      (ok (eq device (drm:drm-scanout-device scanout)))
      (ok (not (vt:vt-output-threaded-p output)))
      (ok (vt::vt-output-kms-fallback-recorded-p output)))))

(deftest stale-present-completion-after-blank-is-ignored
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (output (make-instance 'vt:vt-output
                                  :session nil :path "fake-card" :threads t
                                  :buffer-count 2))
           (scanout (drm:drm-open-scanout proxy :buffer-count 2))
           (buffer (drm:drm-scanout-buffer scanout 1))
           (user-data nil))
      (unwind-protect
           (progn
             (setf (vt::vt-output-kms-card output) card
                   (vt::vt-output-device output) proxy
                   (vt::vt-output-width output) 1024
                   (vt::vt-output-height output) 768
                   (vt::vt-output-scanout output) scanout
                   (vt::vt-output-current-buffer output) buffer)
             (thread:clear-worker-log-ring)
             (ok (eq :queued (vt:vt-output-present-composited output :queue-p t)))
             (setf user-data (drm::drm-pending-flip-user-data
                              (drm::drm-scanout-pending scanout)))
             (ok (integerp (vt::vt-output-kms-pending-request output)))
             (vt:blank-vt-output output)
             (ok (null (vt::vt-output-scanout output)))
             (ok (null (vt::vt-output-kms-pending-request output))
                 "blanking clears the in-flight request with the scanout")
             ;; The flip was already in flight on the worker; its completion
             ;; arrives after the scanout is closed.
             (drm:kms-card-inject-event
              card (list :type :flip-complete :length 32 :user-data user-data
                         :tv-sec 1 :tv-usec 0 :sequence 9 :crtc-id 33))
             (ok (wait-until (lambda ()
                               (drm:kms-card-drain card)
                               (zerop (getf (drm:kms-card-test-status card)
                                            :pending-flips)))
                             :timeout 0.5)
                 "the worker retired the flip after the scanout was gone")
             (drm:kms-card-drain card)
             (let ((records (thread:drain-worker-log-ring)))
               (ok (notany (lambda (record)
                             (search "completion callback failed"
                                     (thread:log-record-text record)))
                           records)
                   "the late completion is ignored rather than failing a callback")))
        (when (drm:drm-scanout-open-p scanout)
          (ignore-errors (drm:drm-close-scanout scanout)))))))

(deftest failed-present-completion-records-its-condition
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (output (make-instance 'vt:vt-output
                                  :session nil :path "fake-card" :threads t
                                  :buffer-count 2))
           (scanout (drm:drm-open-scanout proxy :buffer-count 2))
           (completion
             (drm::make-kms-completion
              :request-id 77 :kind :present :status :error
              :operation :await-flip :errno ffi:+eacces+)))
      (unwind-protect
           (progn
             (setf (vt::vt-output-kms-card output) card
                   (vt::vt-output-device output) proxy
                   (vt::vt-output-width output) 1024
                   (vt::vt-output-height output) 768
                   (vt::vt-output-scanout output) scanout
                   (vt::vt-output-kms-pending-request output) 77)
             (ok (eq completion
                     (vt::vt-output-kms-present-completion
                      output scanout completion)))
             (ok (null (vt::vt-output-kms-pending-request output)))
             (let ((result (vt::vt-output-kms-last-result output)))
               (ok (eq :error (getf result :status)))
               (ok (eq :lost (getf result :event)))
               (ok (typep (getf result :condition) 'drm:drm-error)
                   "a refused present records the condition it built")))
        (when (drm:drm-scanout-open-p scanout)
          (ignore-errors (drm:drm-close-scanout scanout)))))))

(deftest drm-warning-from-a-worker-goes-through-the-worker-log-ring
  (thread:clear-worker-log-ring)
  (let ((entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (thread:start-thread
                  "drm-log-warning-worker"
                  (lambda (entry)
                    (declare (ignore entry))
                    (drm::drm-log-warning "from a worker ~D" 7))
                  :kind :test))
           (ok (thread:join-thread entry :timeout 1.0))
           (let ((records (thread:drain-worker-log-ring)))
             (ok (= 1 (length records)))
             (ok (string= "from a worker 7"
                          (thread:log-record-text (first records))))))
      (ignore-errors (thread:unregister-thread entry)))))

(deftest kms-park-hook-runs-last-after-the-input-hook
  (with-kms-card (card device)
    (let* ((seat (make-instance 'session:session :id 999 :name "seat0"))
           (output (make-instance 'vt:vt-output
                                  :session seat :path "fake-card" :threads t))
           (events '()))
      (setf (vt::vt-output-kms-card output) card)
      (let ((input-like (lambda (session)
                          (declare (ignore session))
                          (push :input events))))
        (session:add-session-pre-disable-hook seat input-like)
        (vt:install-vt-kms-lifecycle output seat)
        (ok (= 2 (length (session:session-on-pre-disable seat))))
        ;; Re-ordering with :last puts the KMS park hook after input.
        (vt:install-vt-kms-lifecycle output seat :last t)
        (ok (= 2 (length (session:session-on-pre-disable seat)))
            "reordering does not duplicate the hook")
        (let ((hooks (session:session-on-pre-disable seat)))
          (ok (functionp (second hooks)))
          ;; The hook pauses the worker when run.
          (funcall (second hooks) seat)
          (ok (drm:kms-card-suspended-p card)))))))

;;; ---------------------------------------------------------------------------
;;; Pause/resume, close and fallback
;;; ---------------------------------------------------------------------------

(deftest kms-pause-cancels-queued-presents-and-resume-accepts-new-ones
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 320 :height 240 :bits-per-pixel 32
                                     :depth 24 :handle 3 :pitch 1280 :size 10)))
           (status nil))
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 501
                 :buffer-index 0 :timeout-ms 500
                 :callback (lambda (completion)
                             (setf status (drm:kms-completion-status completion))))))
        (declare (ignorable id))
        (wait-until (lambda () (drm:kms-card-drain card) (not (null (kd-first device :flip))))
                    :timeout 0.5)
        (ok (drm:kms-card-pause card))
        (ok (drm:kms-card-suspended-p card))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (not (null status)))
                        :timeout 0.5))
        (ok (eq :cancelled status) "pause cancelled the in-flight frame")
        (ok (getf (drm:kms-card-request card :test-status nil) :paused)
            "the worker still answers control requests while parked")
        ;; A VT disable clears the proxy fd; resume must return the worker's
        ;; device description so KMS-CARD-RESUME puts the fd back (D351).
        (setf (drm:drm-device-fd proxy) nil)
        (ok (drm:kms-card-resume card))
        (ok (integerp (drm:drm-device-fd proxy))
            "resume refreshed the proxy descriptor from the worker")
        (ok (not (drm:kms-card-suspended-p card)))
        (ok (not (getf (drm:kms-card-request card :test-status nil) :paused)))))))

(deftest kms-worker-death-falls-back-to-the-single-thread-device
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 320 :height 240 :bits-per-pixel 32
                                     :depth 24 :handle 3 :pitch 1280 :size 10)))
           (status nil)
           (direct nil))
      (setf (drm:kms-card-fallback-hook card)
            (lambda (card direct-device reason)
              (declare (ignore card reason))
              (setf direct direct-device)))
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 601
                 :buffer-index 0 :timeout-ms 500
                 :callback (lambda (completion)
                             (setf status (drm:kms-completion-status completion))))))
        (declare (ignorable id))
        (wait-until (lambda () (drm:kms-card-drain card) (not (null (kd-first device :flip))))
                    :timeout 0.5)
        ;; A fatal request escapes the worker body and is delivered as a condition.
        (ignore-errors
          (drm::kms-card-send card :test-fatal nil :waitable t :timeout 0.5))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (drm:kms-card-fallback-p card))
                        :timeout 1.0))
        (ok (eq :cancelled status) "the queued frame is cancelled, not wedged")
        (ok (not (null direct)))
        (ok (eq device direct)
            "the direct device is the card's own device, now unowned")
        (ok (null (drm:drm-device-owner-thread direct)))
        ;; The single-thread presenter can continue on the recovered device.
        (ok (drm:drm-claim-dumb direct 32 32 32))
        (ok (eq card (drm:kms-card-fallback card))
            "fallback is idempotent")))))

(deftest kms-startup-failure-marks-fallback-and-kills-the-worker
  (let* ((name (format nil "rattoon-kms-startup-~D" (get-universal-time)))
         (card (drm:start-kms-card :name name :path "/no/such/drm-card")))
    (unwind-protect
         (progn
           (ok (drm:kms-card-fallback-p card))
           (ok (null (drm:kms-card-proxy-device card)))
           (ok (null (thread:find-thread-entry name))
               "the failed worker was joined and unregistered"))
      (drm:kill-kms-card card))))

(deftest kms-cursor-positions-coalesce-latest-wins-while-the-worker-is-busy
  (with-kms-card (card device)
    (drm:publish-kms-cursor-snapshot
     card (cursor-snapshot :authority :input :x 10d0 :y 10d0 :handle 12))
    (ok (wait-until (lambda ()
                      (drm:kms-card-drain card)
                      (not (null (kd-first device :move-cursor))))
                    :timeout 0.5))
    ;; Occupy the worker, then post a burst whose latest position must win.
    (drm::kms-card-send card :test-sleep (list :seconds 0.25) :timeout 1.0)
    (dotimes (i 50)
      (drm:submit-kms-cursor-position
       card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                          :x (float (+ 20 i) 1d0)
                                          :y (float (+ 30 i) 1d0))
       :from-input t))
    (ok (wait-until (lambda ()
                      (drm:kms-card-drain card)
                      (eql 68 (kd-cursor-x device)))
                    :timeout 1.5))
    (ok (= 78 (kd-cursor-y device))
        "the last position won the coalescing slot")
    (ok (> (getf (drm:kms-card-statistics card) :coalesced) 10)
        "the coalescing counter saw the burst")))

(deftest kms-cursor-change-is-deferred-then-lost-across-a-park
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (fb (drm:drm-allocate-framebuffer
                proxy (make-instance 'drm::dumb-buffer
                                     :width 320 :height 240 :bits-per-pixel 32
                                     :depth 24 :handle 3 :pitch 1280 :size 10)))
           (seen '()))
      (drm:publish-kms-cursor-snapshot
       card (cursor-snapshot :authority :input :x 10d0 :y 10d0 :handle 12))
      (wait-until (lambda () (drm:kms-card-drain card)
                     (not (null (kd-first device :move-cursor))))
                  :timeout 0.5)
      (let ((id (drm:kms-submit-present
                 card :crtc-id 33 :framebuffer-id fb :user-data 701
                 :buffer-index 0 :timeout-ms 500
                 :callback (lambda (c) (push (drm:kms-completion-status c) seen)))))
        (declare (ignorable id))
        (wait-until (lambda () (drm:kms-card-drain card)
                       (not (null (kd-first device :flip))))
                    :timeout 0.5)
        ;; Change the image and position during the flip, then park the worker.
        (drm:publish-kms-cursor-snapshot
         card (cursor-snapshot :authority :input :x 90d0 :y 60d0 :handle 14))
        (drm:submit-kms-cursor-position
         card (drm:make-kms-cursor-position :output-id "card-test:Virtual-1"
                                            :x 150d0 :y 120d0)
         :from-input t)
        (ok (drm:kms-card-pause card))
        (ok (wait-until (lambda ()
                          (drm:kms-card-drain card)
                          (member :cancelled seen))
                        :timeout 0.5))
        (let ((moves (kd-count device :move-cursor)))
          (ok (= 1 (kd-count device :set-cursor))
              "the image change during the flip was not applied before the park")
          (ok (= moves (kd-count device :move-cursor)))
          (ok (drm:kms-card-resume card))
          (sleep 0.1)
          (drm:kms-card-drain card)
          (ok (= moves (kd-count device :move-cursor))
              "a parked worker does not apply the lost deferred move"))))))

(deftest kms-input-cursor-route-posts-directly-to-the-card-inbox
  (with-kms-card (card device)
    (let* ((inbox (drm::kms-card-inbox card))
           (route (drm:make-kms-cursor-route
                   :card-id (drm:kms-card-name card)
                   :output-id "card-test:Virtual-1"
                   :inbox inbox :width 1024 :height 768
                   :x-origin 0 :y-origin 0))
           (raw (li::make-raw-event :kind :motion
                                    :dx 0d0 :dy 0d0
                                    :position-x 400 :position-y 300
                                    :position-resolved-p t :stream "event0"
                                    :sequence 5 :monotonic-time 1d0))
           (worker (make-instance 'li::input-worker
                                  :id 99
                                  :inbox (thread:make-mailbox :capacity 2 :name "route-in")
                                  :outbox (thread:make-mailbox :capacity 2 :name "route-out")
                                  :reply-mailbox (thread:make-mailbox :capacity 2 :name "route-rep")
                                  :pool (li::make-input-batch-pool :size 1 :capacity 4))))
      (setf (li::input-worker-cursor-routes worker) (list route))
      (drm:publish-kms-cursor-snapshot
       card (cursor-snapshot :authority :input :x 10d0 :y 10d0 :handle 12))
      (wait-until (lambda () (drm:kms-card-drain card)
                     (not (null (kd-first device :move-cursor))))
                  :timeout 0.5)
      (li::worker-post-cursor-positions worker raw)
      (ok (wait-until (lambda ()
                        (drm:kms-card-drain card)
                        (eql 399 (kd-cursor-x device)))
                      :timeout 0.5))
      (ok (= 299 (kd-cursor-y device)))
      (thread:close-mailbox (li::input-worker-inbox worker))
      (thread:close-mailbox (li::input-worker-outbox worker))
      (thread:close-mailbox (li::input-worker-reply-mailbox worker)))))

;;; ---------------------------------------------------------------------------
;;; Slice 3: diagnostics, stall guard routing and responsiveness (D350)
;;; ---------------------------------------------------------------------------

(defun test-raw-event (kind &rest arguments)
  "A decoded raw input snapshot for the responsiveness test."
  (apply #'li::make-raw-event :kind kind arguments))

(deftest kms-statistics-expose-worker-liveness-mailboxes-and-latencies
  (let* ((device (new-kms-device))
         (name (format nil "rattoon-kms-stats-~D-~D"
                       (get-universal-time) (random 1000000)))
         (card (drm:start-kms-card :name name :device device :synthetic t)))
    (unwind-protect
         (progn
           (drm:publish-kms-cursor-snapshot
            card (cursor-snapshot :authority :input :x 100d0 :y 80d0
                                  :width 800 :height 600))
           (ok (wait-until (lambda ()
                             (drm:kms-card-drain card)
                             (not (null (kd-first device :move-cursor))))
                           :timeout 0.5))
           (drm:submit-kms-cursor-position
            card (drm:make-kms-cursor-position
                  :output-id "card-test:Virtual-1"
                  :x 400d0 :y 300d0 :sequence 1
                  :time (- (ffi:monotonic-seconds) 0.001))
            :from-input t)
           (ok (wait-until (lambda ()
                             (drm:kms-card-drain card)
                             (eql 399 (kd-cursor-x device)))
                           :timeout 0.5))
           (let* ((proxy (drm:kms-card-proxy-device card))
                  (fb (drm:drm-allocate-framebuffer
                       proxy (make-instance 'drm::dumb-buffer
                                            :width 320 :height 240
                                            :bits-per-pixel 32 :depth 24
                                            :handle 3 :pitch 1280 :size 10)))
                  (status nil))
             (drm:kms-submit-present
              card :crtc-id 33 :framebuffer-id fb :user-data 901
              :buffer-index 0 :timeout-ms 500
              :callback (lambda (completion)
                          (setf status (drm:kms-completion-status completion))))
             (ok (wait-until (lambda ()
                               (drm:kms-card-drain card)
                               (not (null (kd-first device :flip))))
                             :timeout 0.5))
             (drm:kms-card-inject-event
              card (list :type :flip-complete :length 32 :user-data 901
                         :tv-sec 1 :tv-usec 0 :sequence 1 :crtc-id 33))
             (ok (wait-until (lambda ()
                               (drm:kms-card-drain card)
                               (not (null status)))
                             :timeout 0.5)))
           (let ((stats (drm:kms-card-statistics card)))
             (ok (eq t (getf stats :worker-alive-p))
                 "diagnostics see the live worker")
             (ok (string= name (getf stats :worker)))
             (ok (numberp (getf stats :worker-liveness)))
             (ok (listp (getf stats :inbox)))
             (ok (listp (getf stats :outbox)))
             (ok (and (getf stats :inbox) (plusp (getf (getf stats :inbox) :capacity))))
             (ok (numberp (getf stats :mailbox-depth)))
             (ok (numberp (getf stats :mailbox-high-water)))
             (ok (numberp (getf stats :coalesced)))
             (ok (numberp (getf stats :dropped)))
             (ok (numberp (getf stats :event-to-apply-latency)))
             (ok (numberp (getf stats :flip-queue-latency)))
             (ok (>= (getf stats :max-flip-queue-latency)
                     (getf stats :flip-queue-latency)))
             (ok (numberp (getf stats :motion-to-cursor-plane-latency)))
             (ok (plusp (getf stats :motion-to-cursor-plane-latency)))
             (ok (numberp (getf stats :max-motion-to-cursor-plane-latency)))
             (ok (member card (drm:list-kms-cards))))
           (drm:stop-kms-card card)
           (ok (not (member card (drm:list-kms-cards)))
               "a stopped card leaves the diagnostics registry"))
      (drm:stop-kms-card card)
      (when (member card (drm:list-kms-cards))
        (drm:kill-kms-card card)))))

(deftest responsiveness-cursor-moves-during-main-stall-and-events-converge
  (with-kms-card (card device)
    (let* ((events (coerce
                    (loop for cycle below 100
                          append (append (loop repeat 7
                                               collect (test-raw-event
                                                        :motion :dx 1d0 :dy 1d0))
                                         (list (test-raw-event
                                                :keyboard-key
                                                :key (+ 30 (mod cycle 2))
                                                :key-state :pressed)
                                               (test-raw-event
                                                :motion :dx 1d0 :dy 1d0)
                                               (test-raw-event
                                                :button :button #x110
                                                :button-state :pressed))))
                    'vector))
           (trace '())
           (driver (li:make-input-driver
                    :width 800 :height 600 :threads t
                    :sink (lambda (kind payload)
                            (when (member kind '(:key :button :unknown-key))
                              (push (cons kind (copy-list payload)) trace)))))
           (release (bt:make-semaphore :name "main stall release" :count 0))
           (entered (bt:make-semaphore :name "main stall entered" :count 0))
           (cursor-while-stalled nil)
           (route (drm:make-kms-cursor-route
                   :card-id (drm:kms-card-name card)
                   :output-id "card-test:Virtual-1"
                   :inbox (drm::kms-card-inbox card)
                   :width 800 :height 600
                   :x-origin 0 :y-origin 0))
           (id nil))
      (unwind-protect
           (progn
             (li:open-input driver :udev nil)
             (li:set-input-cursor-routes driver (list route))
             (drm:publish-kms-cursor-snapshot
              card (cursor-snapshot :authority :input :x 10d0 :y 10d0
                                    :width 800 :height 600
                                    :hotspot-x 1 :hotspot-y 1))
             (ok (wait-until (lambda ()
                               (drm:kms-card-drain card)
                               (not (null (kd-first device :move-cursor))))
                             :timeout 0.5))
             ;; Queue the 1000-event synthetic stream, then block main while the
             ;; input thread decodes and the KMS thread moves the cursor plane.
             (setf id (li::send-input-command driver :script (list :events events)
                                              :timeout 1.0))
             (let ((releaser
                     (bt:make-thread
                      (lambda ()
                        (bt:wait-on-semaphore entered :timeout 2.0)
                        (setf cursor-while-stalled
                              (wait-until
                               (lambda ()
                                 (and (eql 798 (kd-cursor-x device))
                                      (eql 598 (kd-cursor-y device))))
                               :timeout 3.0))
                        (bt:signal-semaphore release))
                      :name "responsiveness-releaser")))
               (unwind-protect
                    (harness:stall-main release :entered entered)
                 (bt:join-thread releaser)))
             (let ((result (li::wait-for-input-result driver id :timeout 2.0)))
               (ok (eq :ok (li::input-result-status result))
                   "the worker finished the script while main was parked"))
             (li:drain-input driver)
             (ok cursor-while-stalled
                 "the cursor plane reached the final position while main was stalled")
             (ok (eql 798 (kd-cursor-x device)))
             (ok (eql 598 (kd-cursor-y device)))
             (ok (= 799 (li:input-driver-pointer-x driver))
                 "the pointer converges to the clamped final position")
             (ok (= 599 (li:input-driver-pointer-y driver)))
             (let* ((ordered (reverse trace))
                    (keys (loop for (kind . payload) in ordered
                                when (eq kind :key) collect (getf payload :code)))
                    (buttons (loop for (kind . payload) in ordered
                                   when (eq kind :button) collect (getf payload :code))))
               (ok (= 100 (length keys)) "every key was applied")
               (ok (= 100 (length buttons)) "every button was applied")
               (ok (equal keys (loop for cycle below 100
                                     collect (+ 30 (mod cycle 2))))
                   "keys kept their order across the stall")
               (ok (every (lambda (code) (= code #x110)) buttons))
               (ok (equal (loop for (kind . payload) in ordered
                                collect (if (eq kind :button) :button :key))
                          (loop repeat 100 append '(:key :button)))
                   "a key and its button were never reordered"))
             (let* ((outbox (li::input-driver-outbox driver))
                    (stats (li:input-driver-statistics driver)))
               (ok (zerop (thread:mailbox-depth outbox)))
               (ok (zerop (thread:mailbox-depth (li::input-driver-inbox driver))))
               (ok (and (plusp (thread:mailbox-high-water outbox))
                        (<= (thread:mailbox-high-water outbox)
                            (thread:mailbox-capacity outbox)))
                   "the outbox stays bounded under the synthetic stream")
               (ok (zerop (thread:mailbox-dropped-count outbox)))
               (ok (getf stats :threaded-p))
               (ok (eq t (getf stats :worker-alive-p)))
               (ok (numberp (getf stats :worker-liveness)))
               (ok (plusp (getf stats :coalesced)))
               (ok (numberp (getf stats :event-to-apply-latency)))
               (ok (>= (getf stats :max-event-to-apply-latency)
                       (getf stats :event-to-apply-latency)))
               (ok (numberp (getf (drm:kms-card-statistics card)
                                  :motion-to-cursor-plane-latency))))
             (let ((pool (li::input-driver-batch-pool driver)))
               (ok (<= (li::input-batch-pool-count pool)
                       (li::input-batch-pool-capacity pool))))
             #+sbcl
             (progn
               (sb-ext:gc :full t)
               (let ((before (sb-kernel:dynamic-usage))
                     (pool-before (li::input-batch-pool-count
                                   (li::input-driver-batch-pool driver))))
                 (li:submit-input-script driver events)
                 (li:drain-input driver)
                 (sb-ext:gc :full t)
                 (ok (= pool-before
                        (li::input-batch-pool-count
                         (li::input-driver-batch-pool driver)))
                     "a repeated burst reuses the same batch pool")
                 (ok (< (- (sb-kernel:dynamic-usage) before) (* 2 1024 1024))
                     "memory stays stable after the burst"))))
      (li:close-input driver)))))

(deftest cursor-authority-becomes-input-on-the-second-identical-publish
  (let* ((directory (format nil "/tmp/cl-wayland-kms-thread-test-~D-~D/"
                            (get-universal-time) (random 1000000)))
         (compositor nil))
    (ensure-directories-exist directory)
    (ffi:chmod-path (string-right-trim "/" directory) #o700)
    (unwind-protect
         (with-kms-card (card device)
           (setf compositor (cf:make-compositor :target t :width 320 :height 240
                                                :display-name "kms-cursor-authority-test"
                                                :runtime-dir directory))
           (let ((vt-output (make-instance 'vt:vt-output :session nil
                                           :path "/dev/dri/card1" :threads t)))
             (setf (vt:vt-output-kms-card vt-output) card
                   (vt::vt-output-frame-output vt-output)
                   (cf:compositor-primary-output compositor))
             (vt:vt-output-publish-kms-cursor vt-output compositor :result :plane)
             (ok (eq :main (drm:kms-card-cursor-authority card))
                 "the first snapshot is :main because the image changed")
             (vt:vt-output-publish-kms-cursor vt-output compositor :result :plane)
             (ok (eq :input (drm:kms-card-cursor-authority card))
                 "an identical second snapshot compares by content, not string identity")))
      (when compositor
        (ignore-errors (srv:close-display (cf:compositor-display compositor))))
      (ignore-errors (uiop:delete-directory-tree (pathname directory)
                                                :validate t)))))

(deftest disabling-threading-falls-back-every-live-kms-card-screen
  (with-kms-card (card device)
    (let* ((output-a (make-instance 'vt:vt-output :session nil :path "fake-a"
                                    :threads t))
           (output-b (make-instance 'vt:vt-output :session nil :path "fake-b"
                                    :threads t))
           (screen-a (rattoon:make-vt-screen :vt-output output-a))
           (screen-b (rattoon:make-vt-screen :vt-output output-b))
           (session (make-instance 'rattoon:session :mode :drm :compositor nil)))
      (setf (vt:vt-output-kms-card output-a) card
            (vt:vt-output-kms-card output-b) card
            (rattoon:session-screens session) (list screen-a screen-b))
      (rattoon::sync-session-kms-fallback-hooks session)
      (rattoon::fallback-session-kms-cards session "test disable")
      (ok (drm:kms-card-fallback-p card)
          "the card moved to the single-thread presenter")
      (ok (not (vt:vt-output-threaded-p output-a))
          "the first screen on the card took the fallback")
      (ok (not (vt:vt-output-threaded-p output-b))
          "every screen on the card took the fallback, not only the last hook")
      (ok (eq device (drm:kms-card-direct-device card))))))

(deftest stalled-worker-entry-posts-the-fallback-on-main
  (let* ((directory (format nil "/tmp/cl-wayland-kms-thread-test-~D-~D/"
                            (get-universal-time) (random 1000000)))
         (device (new-kms-device))
         (name (format nil "rattoon-kms-stall-~D-~D"
                       (get-universal-time) (random 1000000)))
         (card (drm:start-kms-card :name name :device device :synthetic t))
         (compositor nil))
    (ensure-directories-exist directory)
    (ffi:chmod-path (string-right-trim "/" directory) #o700)
    (unwind-protect
         (progn
           (setf compositor (cf:make-compositor :target t :width 320 :height 240
                                                :display-name name
                                                :runtime-dir directory))
           (let* ((session (make-instance 'rattoon:session :mode :headless
                                          :compositor compositor))
                  (entry (drm:kms-card-entry card)))
             (rattoon::handle-worker-stall session entry 2.5)
             (srv:run-once (cf:compositor-display compositor) :timeout 0)
             (ok (drm:kms-card-fallback-p card)
                 "main took the card back after the worker heartbeat missed")))
      (when compositor
        (ignore-errors (srv:close-display (cf:compositor-display compositor))))
      (drm:stop-kms-card card)
      (when (member card (drm:list-kms-cards))
        (drm:kill-kms-card card))
      (ignore-errors (uiop:delete-directory-tree (pathname directory)
                                                :validate t)))))

;;; ---------------------------------------------------------------------------
;;; The main-thread direct-ioctl guard, as a source check
;;; ---------------------------------------------------------------------------

(deftest mutating-drm-ioctls-live-in-the-drm-and-kms-modules-only
  #+sbcl
  (let ((root (asdf:system-relative-pathname
               :cl-compositor-framework "src/")))
    (dolist (name '("vt.lisp" "compositor.lisp" "output-management.lisp"
                    "tearing.lisp" "syncobj.lisp" "drm-lease.lisp"))
      (let ((text (uiop:read-file-string
                   (merge-pathnames name root))))
        (ok (null (search "%drm-" text))
            (format nil "~A does not call a raw libdrm ioctl directly" name))))
    (let ((rattoon-root (asdf:system-relative-pathname :rattoon "src/")))
      (dolist (name '("compositor.lisp" "session.lisp"))
        (let ((text (uiop:read-file-string
                     (merge-pathnames name rattoon-root))))
          (ok (null (search "%drm-" text))
              (format nil "rattoon ~A does not call a raw libdrm ioctl directly"
                      name))))))
  #-sbcl
  (ok t "source scan is SBCL/ASDF-specific"))

(deftest kms-resume-forgets-the-proxys-atomic-capability-and-caches
  (with-kms-card (card device)
    (let ((proxy (drm:kms-card-proxy-device card)))
      (setf (drm::drm-device-atomic-p proxy) t)
      (setf (gethash (cons 138 cf.backend.drm::+drm-mode-object-connector+)
                     (drm::drm-device-property-cache proxy))
            t)
      (ok (drm:kms-card-resume card :descriptor-revoked t))
      (ok (eq :unknown (drm::drm-device-atomic-p proxy))
          "resume makes the proxy ask DRM_CLIENT_CAP_ATOMIC on the new descriptor")
      (ok (zerop (hash-table-count (drm::drm-device-property-cache proxy)))
          "resume forgets the properties read from the old descriptor"))))

(deftest descriptor-closed-close-scanout-releases-the-exported-dmabuf-fds
  (with-kms-card (card device)
    (let* ((proxy (drm:kms-card-proxy-device card))
           (scanout (drm:drm-open-scanout proxy :buffer-count 2))
           (buffers (coerce (drm:drm-scanout-buffers scanout) 'list))
           (fds (loop for buffer in buffers
                      collect (let ((fd (wayland.ffi:memfd-create "soak-dmabuf")))
                                (setf (drm:dumb-buffer-dmabuf-fd buffer) fd)
                                fd))))
      (setf (drm::kms-proxy-open-p proxy) nil)
      (unwind-protect
           (progn
             (drm:drm-close-scanout scanout)
             (ok (drm:drm-scanout-descriptor-closed scanout))
             (ok (every (lambda (buffer) (null (drm:dumb-buffer-dmabuf-fd buffer)))
                        buffers)
                 "the exported dma-buf descriptors are closed without the card")
             (ok (every (lambda (fd) (not (wayland.ffi:fd-open-p fd))) fds)
                 "and none of the descriptors is left open"))
        (dolist (fd fds)
          (when (wayland.ffi:fd-open-p fd)
            (wayland.ffi:close-fd fd)))))))
