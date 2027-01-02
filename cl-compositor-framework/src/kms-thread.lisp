;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The per-card KMS worker, its request/reply catalog, the proxy device the
;;;; main thread keeps, and the cursor bypass (D348, docs/threading-plan.md §2).
;;;;
;;;; One named worker owns one card's DRM descriptor and every ioctl against it.
;;;; Main talks to it through bounded mailboxes of immutable request and completion
;;;; structs; no CLOS graph, foreign pointer or property cache crosses the thread
;;;; boundary.  The main thread keeps the logical pointer, policy, scene, renderer
;;;; and buffer mappings; the worker keeps the card, its property/plane caches,
;;;; the flip in flight per CRTC and the cursor plane's picture and position.
;;;;
;;;; Presentation is asynchronous: a :present request carries the framebuffer,
;;;; crtc, window/tag and whether it is direct, and the worker serialises flips
;;;; and posts one completion when the kernel retires (or refuses) the frame.
;;;; Control operations (inventory, modeset, framebuffer create/destroy, lease,
;;;; syncobj) take the bounded request/reply path and never wait on main.
;;;;
;;;; The hardware cursor is the one bypass: main publishes an immutable cursor
;;;; snapshot plus authority.  With :input authority the input thread posts
;;;; clamped positions straight to this worker's coalescing inbox; a flip in
;;;; flight defers the move until its completion so the plane never disagrees
;;;; with the frame on screen.  Any grab, constraint, lock, warp, image change
;;;; or output change switches authority to :main and sends the absolute
;;;; position.

(in-package #:cl-user)

(in-package #:cf.backend.drm)

;;; ---------------------------------------------------------------------------
;;; Message structures
;;; ---------------------------------------------------------------------------

(defparameter *kms-request-timeout* 2.0
  "Default seconds main waits for a KMS control-operation completion.")

(defparameter *kms-present-timeout* 1.0
  "Default seconds a queued present may wait for its vblank before the worker
cancels it and reports :timeout.")

(defparameter *kms-pause-timeout* 10.0
  "Default seconds main waits for a KMS worker to acknowledge pause or close.")

(defparameter *kms-present-queue-depth* 2
  "How many presents may wait behind the flip in flight for one CRTC.")

(defconstant +kms-etimedout+ 110)
(defconstant +kms-poll-in+ #x1)
(defconstant +kms-poll-err+ #x8)
(defconstant +kms-poll-hup+ #x10)
(defconstant +kms-poll-nval+ #x20)

(defstruct (kms-request (:constructor make-kms-request)
                        (:conc-name kms-request-)
                        (:copier nil))
  "One immutable main-to-KMS message (D348).

KIND is a keyword from the catalog in docs/threading.md; PAYLOAD is a freshly
copied plist or an immutable snapshot structure fixed before publication.
COALESCE-KEY, when given by the mailbox sender, coalesces latest-wins for that
stream (cursor positions); control requests are barriers."
  request-id
  kind
  payload
  coalesce-key)

(defstruct (kms-completion (:constructor make-kms-completion)
                           (:conc-name kms-completion-)
                           (:copier nil))
  "One immutable KMS-to-main answer: status, value or error, and timing."
  request-id
  kind
  (status :ok)
  value
  (errno nil)
  (operation nil)
  (message "" :type string)
  (time 0d0 :type double-float))

(defstruct (kms-cursor-snapshot (:constructor make-kms-cursor-snapshot)
                                (:conc-name kms-cursor-snapshot-)
                                (:copier nil))
  "Main's immutable description of the pointer the card's cursor plane shows.

OUTPUT-ID names the screen, CRTC-ID/PLANE-ID/FB-HANDLE/FRAME-PICTURE say what
to show, POINTER-X/Y is the logical pointer in layout coordinates, GEOMETRY-WIDTH/HEIGHT
is the output box the input thread clamps into, HOTSPOT-* and SCALE convert the
logical pointer to the plane's device rectangle, VISIBLE-P hides it, AVAILABLE-P
says the card has a cursor plane, and AUTHORITY is :INPUT or :MAIN (D348)."
  (output-id nil)
  (card-id nil)
  (crtc-id nil)
  (plane-id nil)
  (framebuffer-id nil)
  (handle nil)
  (picture-width 0 :type fixnum)
  (picture-height 0 :type fixnum)
  (geometry-width 0 :type fixnum)
  (geometry-height 0 :type fixnum)
  (pointer-x 0d0 :type double-float)
  (pointer-y 0d0 :type double-float)
  (hotspot-x 0 :type fixnum)
  (hotspot-y 0 :type fixnum)
  (scale 1 :type real)
  (visible-p nil)
  (available-p nil)
  (atomic-p nil)
  (authority :main)
  (image-tag nil))

(defstruct (kms-cursor-position (:constructor make-kms-cursor-position)
                                (:conc-name kms-cursor-position-)
                                (:copier nil))
  "A clamped pointer position posted directly by the input thread (D348)."
  output-id
  (x 0d0 :type double-float)
  (y 0d0 :type double-float)
  (sequence 0 :type integer)
  (time 0d0 :type double-float))

(defstruct (kms-cursor-route (:constructor make-kms-cursor-route)
                             (:conc-name kms-cursor-route-)
                             (:copier nil))
  "An immutable input-thread route to one card's cursor worker (D348).

INBOX is the card's bounded KMS inbox mailbox (a synchronisation object shared with
the worker, not a mutable compositor object).  The input thread only enqueues
:coalesce-keyed :cursor-move requests into it while main's published authority is
:input; main switches authority to :main for grabs, constraints, locks, warps,
image changes and output changes."
  (card-id nil)
  (output-id nil)
  inbox
  (width 0 :type fixnum)
  (height 0 :type fixnum)
  (x-origin 0 :type fixnum)
  (y-origin 0 :type fixnum))

(defstruct (kms-pending-flip (:constructor make-kms-pending-flip)
                             (:conc-name kms-pending-flip-)
                             (:copier nil))
  "One flip the worker has queued and not yet retired.

REQUEST-ID is NIL for a compatibility queue-flip/atomic-commit (the event goes
back as :flip-event for the proxy's await path) and the :present request id for
the asynchronous presentation path.  BUFFER-INDEX and DIRECT-P tell main how to
update the scanout when the completion arrives."
  user-data
  request-id
  crtc-id
  buffer-index
  direct-p
  async-p
  (submitted-at 0d0 :type double-float)
  (deadline 0d0 :type double-float)
  tag)

(defstruct (kms-queued-present (:constructor make-kms-queued-present)
                               (:conc-name kms-queued-present-)
                               (:copier nil))
  "A present waiting behind the flip already in flight for its CRTC."
  request-id
  payload
  (submitted-at 0d0 :type double-float))

(defstruct (kms-buffer-ref (:constructor make-kms-buffer-ref)
                           (:conc-name kms-buffer-ref-)
                           (:copier nil))
  "A main-side reference count for a buffer named by an outstanding KMS request."
  (count 0 :type fixnum)
  (deferred-destroy-p nil))

(defstruct (kms-worker-metrics (:constructor %make-kms-worker-metrics)
                               (:conc-name %kms-metrics-))
  "Worker-side counters that diagnostics read on main without a request.

The worker writes under METRICS-LOCK; main copies the plist under the same lock.
This is the same bounded, lock-protected counter pattern as the mailbox and
thread-registry statistics, not shared compositor state (D348, D350)."
  lock
  (values nil))

(defun make-kms-worker-metrics ()
  "A fresh lock-protected worker metrics box."
  (%make-kms-worker-metrics
   :lock (bordeaux-threads:make-lock "kms worker metrics")))

(defun kms-metrics-note (metrics key value &key max-p)
  "Record VALUE under KEY in METRICS and return the stored value.

When MAX-P is true the slot keeps the largest value seen; otherwise the latest
value replaces it.  Called on the worker for cursor/present counters and read on
main by KMS-CARD-STATISTICS under the same lock."
  (when metrics
    (bordeaux-threads:with-lock-held ((%kms-metrics-lock metrics))
      (let* ((plist (%kms-metrics-values metrics))
             (current (getf plist key 0))
             (stored (if max-p (max (or value 0) (or current 0)) value)))
        (setf (getf plist key) stored
              (%kms-metrics-values metrics) plist)
        stored))))

(defun kms-metrics-plist (metrics)
  "A copy of METRICS' worker-side values, safe to read on main."
  (if metrics
      (bordeaux-threads:with-lock-held ((%kms-metrics-lock metrics))
        (copy-list (%kms-metrics-values metrics)))
      nil))

;;; ---------------------------------------------------------------------------
;;; The worker object and worker-side state
;;; ---------------------------------------------------------------------------

(defclass kms-worker ()
  ((name :initarg :name :reader kms-worker-name)
   (inbox :initarg :inbox :reader kms-worker-inbox)
   (outbox :initarg :outbox :reader kms-worker-outbox)
   (device :initarg :device :initform nil :accessor kms-worker-device)
   (preset-device :initarg :preset-device :initform nil
                  :reader kms-worker-preset-device)
   (synthetic-events-p :initarg :synthetic-events-p :initform nil
                       :reader kms-worker-synthetic-events-p)
   (auto-events-p :initarg :auto-events-p :initform nil
                  :reader kms-worker-auto-events-p)
   (entry :initform nil :accessor kms-worker-entry)
   (closed-p :initform nil :accessor kms-worker-closed-p)
   (paused-p :initform nil :accessor kms-worker-paused-p)
   (fatal-p :initform nil :accessor kms-worker-fatal-p)
   ;; DRM event completions are routed by the user-data the kernel echoes for
   ;; this device, which is unique per queued flip.
   (pending-flips :initform (make-hash-table :test #'eql)
                  :reader kms-worker-pending-flips)
   (pending-crtcs :initform (make-hash-table :test #'eql)
                  :reader kms-worker-pending-crtcs)
   (queued-presents :initform '()
                    :accessor kms-worker-queued-presents)
   (flip-counter :initform 0 :accessor kms-worker-flip-counter)
   (cursor-snapshots :initform (make-hash-table :test #'equal)
                     :reader kms-worker-cursor-snapshots)
   (cursor-positions :initform (make-hash-table :test #'equal)
                     :reader kms-worker-cursor-positions)
   ;; Latest input-thread timestamp per output for a position not yet committed;
   ;; KMS-WORKER-APPLY-CURSOR uses it so a move deferred behind a flip still
   ;; records its real motion-to-plane latency when the plane finally moves (D352).
   (cursor-times :initform (make-hash-table :test #'equal)
                 :reader kms-worker-cursor-times)
   (cursor-deferred :initform (make-hash-table :test #'equal)
                    :reader kms-worker-cursor-deferred)
   (cursor-applied :initform (make-hash-table :test #'equal)
                   :reader kms-worker-cursor-applied)
   (cursor-moves :initform 0 :accessor kms-worker-cursor-moves)
   (cursor-coalesced :initform 0 :accessor kms-worker-cursor-coalesced)
   (cursor-defers :initform 0 :accessor kms-worker-cursor-defers)
   (cursor-sets :initform 0 :accessor kms-worker-cursor-sets)
   (last-motion-latency :initform 0d0 :accessor kms-worker-last-motion-latency)
   (max-motion-latency :initform 0d0 :accessor kms-worker-max-motion-latency)
   (metrics :initarg :metrics :initform nil :reader kms-worker-metrics)))

;;; ---------------------------------------------------------------------------
;;; Main-side card object and proxy device
;;; ---------------------------------------------------------------------------

(defclass kms-card ()
  ((id :initarg :id :reader kms-card-id)
   (name :initarg :name :reader kms-card-name)
   (path :initarg :path :initform nil :accessor kms-card-path)
   (fd :initarg :fd :initform -1 :accessor kms-card-fd)
   (attributes :initarg :attributes :initform nil :accessor kms-card-attributes)
   (inbox :initarg :inbox :reader kms-card-inbox)
   (outbox :initarg :outbox :reader kms-card-outbox)
   (entry :initform nil :accessor kms-card-entry)
   (worker :initarg :worker :reader kms-card-worker)
   (preset-device :initarg :preset-device :initform nil
                  :reader kms-card-preset-device)
   (proxy-device :initform nil :accessor kms-card-proxy-device)
   (direct-device :initform nil :accessor kms-card-direct-device)
   (main-thread :initform nil :reader kms-card-main-thread)
   (lock :initform (bordeaux-threads:make-lock "kms card")
         :reader kms-card-lock)
   (request-counter :initform 0 :accessor kms-card-request-counter)
   (replies :initform (make-hash-table :test #'eql)
            :reader kms-card-replies)
   (sent-at :initform (make-hash-table :test #'eql)
            :reader kms-card-sent-at)
   (hotplug-snapshot :initform nil :accessor kms-card-hotplug-snapshot)
   (callbacks :initform (make-hash-table :test #'eql)
              :reader kms-card-callbacks)
   (waitable :initform (make-hash-table :test #'eql)
             :reader kms-card-waitable)
   (flip-events :initform (make-hash-table :test #'eql)
                :reader kms-card-flip-events)
   (watchers :initform '() :accessor kms-card-watchers)
   (pending-buffers :initform (make-hash-table :test #'eql)
                    :reader kms-card-pending-buffers)
   (buffer-refs :initform (make-hash-table :test #'eq)
                :reader kms-card-buffer-refs)
   (buffer-map-kinds :initform (make-hash-table :test #'eql)
                     :reader kms-card-buffer-map-kinds)
   (cursor-snapshot :initform nil :accessor kms-card-cursor-snapshot)
   (cursor-authority :initform :main :accessor kms-card-cursor-authority)
   (statistics :initform nil :reader kms-card-stat-values)
   (metrics :initarg :metrics :initform nil :reader kms-card-metrics)
   (fallback-p :initform nil :accessor kms-card-fallback-p)
   (failure :initform nil :accessor kms-card-failure)
   (suspended-p :initform nil :accessor kms-card-suspended-p)
   (closed-p :initform nil :accessor kms-card-closed-p)
   (source :initform nil :accessor kms-card-source)
   (reactor :initform nil :accessor kms-card-reactor)
   (fallback-hook :initform nil :accessor kms-card-fallback-hook))
  (:documentation
   "Main's handle to one card's KMS worker: mailboxes, request bookkeeping,
buffer references, cursor snapshots and the statistics a stall report reads."))

(defvar *kms-cards-lock* (bordeaux-threads:make-lock "cf.backend.drm kms cards"))
(defvar *kms-cards* (make-hash-table :test #'equal)
  "Registration of live and fallen-back KMS cards by name for diagnostics.

Guarded by *KMS-CARDS-LOCK*.  A card stays registered through fallback so a
crash report shows why the worker is gone; STOP-KMS-CARD and KILL-KMS-CARD
remove it, and a new card may replace a closed or fallen-back same-name entry.")

(defun register-kms-card (card)
  "Put CARD in the KMS card diagnostics registry and return CARD."
  (bordeaux-threads:with-lock-held (*kms-cards-lock*)
    (let ((existing (gethash (kms-card-name card) *kms-cards*)))
      (when (and existing (not (eq existing card))
                 (not (kms-card-closed-p existing))
                 (not (kms-card-fallback-p existing))
                 (let ((entry (kms-card-entry existing)))
                   (and entry (thread:thread-entry-alive-p entry))))
        (error 'drm-error :operation :kms-register
                          :path (kms-card-path card)))
      (setf (gethash (kms-card-name card) *kms-cards*) card)))
  card)

(defun unregister-kms-card (card)
  "Remove CARD from the diagnostics registry, leaving a newer entry alone."
  (when card
    (bordeaux-threads:with-lock-held (*kms-cards-lock*)
      (when (eq card (gethash (kms-card-name card) *kms-cards*))
        (remhash (kms-card-name card) *kms-cards*))))
  card)

(defun list-kms-cards ()
  "Every registered KMS card, sorted by name for stable diagnostics."
  (let ((cards (bordeaux-threads:with-lock-held (*kms-cards-lock*)
                 (loop for card being the hash-values of *kms-cards* collect card))))
    (sort cards #'string< :key #'kms-card-name)))

(defun find-kms-card-by-worker-entry (entry)
  "The registered card whose worker is ENTRY, or NIL."
  (when entry
    (find entry (list-kms-cards) :key #'kms-card-entry :test #'eq)))

(defclass kms-proxy-device (drm-device)
  ((card :initarg :card :reader kms-proxy-card)
   (proxy-open-p :initform t :accessor kms-proxy-open-p))
  (:documentation
   "The DRM-DEVICE main holds for a card owned by a KMS worker.

Every generic kernel call sends an immutable request and waits for the bounded
completion; the descriptor number is kept only for mmap and fd hand-off, never
for an ioctl on main (D348)."))

(defun kms-proxy-card-for (device)
  (kms-proxy-card device))

;;; ---------------------------------------------------------------------------
;;; Thread-local poll helper
;;; ---------------------------------------------------------------------------

(cffi:defcstruct (kms-pollfd :conc-name kms-pollfd-)
  (fd :int)
  (events :short)
  (revents :short))

(cffi:defcfun ("poll" %kms-poll) :int
  (fds :pointer) (count :unsigned-long) (timeout :int))

(defun kms-worker-poll (inbox-fd device-fd timeout-ms)
  "Wait for INBOX-FD or DEVICE-FD; returns (values inbox-ready-p device-ready-p)."
  (cffi:with-foreign-object (fds '(:struct kms-pollfd) 2)
    (let ((first (cffi:mem-aptr fds '(:struct kms-pollfd) 0))
          (second (cffi:mem-aptr fds '(:struct kms-pollfd) 1))
          (count 1))
      (setf (kms-pollfd-fd first) inbox-fd
            (kms-pollfd-events first) +kms-poll-in+
            (kms-pollfd-revents first) 0)
      (when (>= device-fd 0)
        (setf (kms-pollfd-fd second) device-fd
              (kms-pollfd-events second) +kms-poll-in+
              (kms-pollfd-revents second) 0)
        (setf count 2))
      (loop
        (let ((result (%kms-poll fds count timeout-ms)))
          (cond
            ((>= result 0)
             (flet ((ready (pointer)
                      (not (zerop (logand (kms-pollfd-revents pointer)
                                          (logior +kms-poll-in+ +kms-poll-err+
                                                  +kms-poll-hup+ +kms-poll-nval+))))))
               (return (values (ready first)
                               (and (= count 2) (ready second))))))
            ((= (wayland.ffi:errno) wayland.ffi:+eintr+))
            (t (return (values nil nil)))))))))

;;; ---------------------------------------------------------------------------
;;; Worker-side helpers
;;; ---------------------------------------------------------------------------

(defun kms-copy-hash-table (table)
  "A shallow copy of TABLE, used when iterating while entries change."
  (let ((copy (make-hash-table :test (hash-table-test table)
                               :size (max 8 (hash-table-size table)))))
    (maphash (lambda (key value) (setf (gethash key copy) value)) table)
    copy))

(defun kms-worker-notify (worker completion)
  "Send COMPLETION to main without waiting; return the mailbox status."
  (thread:mailbox-enqueue (kms-worker-outbox worker) completion))

(defun kms-worker-completion (worker request &key (status :ok) value errno operation
                                               (message "") time)
  (make-kms-completion :request-id (kms-request-request-id request)
                       :kind (kms-request-kind request)
                       :status status
                       :value value
                       :errno errno
                       :operation operation
                       :message (if (stringp message)
                                    (copy-seq message)
                                    (princ-to-string message))
                       :time (or time (wayland.ffi:monotonic-seconds))))

(defun kms-worker-invoke (worker function)
  "Run FUNCTION on WORKER's thread and return its value."
  (declare (ignore worker))
  (funcall function))

(defun kms-worker-device-description (device)
  "The plain attributes main needs to build its proxy device."
  (list :path (drm-device-path device)
        :driver-name (copy-seq (or (drm-device-driver-name device) ""))
        :version-major (drm-device-version-major device)
        :version-minor (drm-device-version-minor device)
        :version-patchlevel (drm-device-version-patchlevel device)
        :capabilities (copy-list (drm-device-capabilities device))
        :master-p (and (drm-device-master-p device) t)
        :fd (let ((fd (drm-device-fd device)))
              (if (integerp fd) fd -1))))

(defun kms-worker-adopt-device (worker &key fd path attributes)
  "Install DEVICE on WORKER's thread, closing the old one unless it was revoked."
  (let ((preset (kms-worker-preset-device worker)))
    (if preset
        (setf (kms-worker-device worker) preset)
        (let ((device (if fd
                          (apply #'adopt-drm-device fd path
                                 (when attributes (list :attributes attributes)))
                          (open-drm-device path))))
          (setf (kms-worker-device worker) device))))
  (let ((device (kms-worker-device worker)))
    (setf (drm-device-owner-thread device) (bordeaux-threads:current-thread))
    (kms-worker-device-description device)))

(defun kms-worker-cancel-all (worker &key (status :cancelled) (message "") (operation :cancelled))
  "Cancel every queued or in-flight completion on WORKER's thread."
  (let ((pending (kms-worker-pending-flips worker))
        (queued (reverse (kms-worker-queued-presents worker))))
    (maphash (lambda (user-data flip)
               (declare (ignore user-data))
               (when (kms-pending-flip-request-id flip)
                 (kms-worker-notify
                  worker
                  (make-kms-completion
                   :request-id (kms-pending-flip-request-id flip)
                   :kind :present :status status :errno nil :operation operation
                   :message message
                   :value (list :user-data (kms-pending-flip-user-data flip)
                                :crtc-id (kms-pending-flip-crtc-id flip)
                                :direct-p (kms-pending-flip-direct-p flip)
                                :buffer-index (kms-pending-flip-buffer-index flip)
                                :retired-buffer (kms-pending-flip-buffer-index flip)
                                :vblank-time nil
                                :tag (kms-pending-flip-tag flip))))))
             pending)
    (clrhash pending)
    (clrhash (kms-worker-pending-crtcs worker))
    (dolist (entry queued)
      (kms-worker-notify
       worker
       (make-kms-completion
        :request-id (kms-queued-present-request-id entry)
        :kind :present :status status :errno nil :operation operation
        :message message
        :value (list :queued-cancelled t))))
    (setf (kms-worker-queued-presents worker) '())
    (clrhash (kms-worker-cursor-deferred worker))
    (clrhash (kms-worker-cursor-times worker))))

(defun kms-worker-note-stat (worker key &optional value)
  "Keep the counter sampled by diagnostics in a tiny plist on the worker."
  (declare (ignore worker key value))
  nil)

;;; ---------------------------------------------------------------------------
;;; Cursor plane state on the worker
;;; ---------------------------------------------------------------------------

(defun kms-worker-clamp-pointer (snapshot x y)
  "Clamp logical pointer (X, Y) to SNAPSHOT's output box; two values."
  (let ((width (kms-cursor-snapshot-geometry-width snapshot))
        (height (kms-cursor-snapshot-geometry-height snapshot)))
    (values (if (plusp width)
                (max 0d0 (min (max 0d0 x) (float (1- width) 1d0)))
                (max 0d0 x))
            (if (plusp height)
                (max 0d0 (min (max 0d0 y) (float (1- height) 1d0)))
                (max 0d0 y)))))

(defun kms-worker-device-rectangle (snapshot x y)
  "Device-pixel cursor position for logical (X, Y) against SNAPSHOT."
  (let* ((scale (float (kms-cursor-snapshot-scale snapshot) 1d0))
         (device-x (round (* (- x (kms-cursor-snapshot-hotspot-x snapshot)) scale)))
         (device-y (round (* (- y (kms-cursor-snapshot-hotspot-y snapshot)) scale))))
    (values device-x device-y)))

(defun kms-worker-apply-cursor (worker snapshot &key (force-set nil))
  "Apply SNAPSHOT's picture/position to WORKER's cursor plane on its own thread.

Called only when no flip is in flight for the target CRTC, or after a flip
completion flushes the deferred state, so a cursor commit never races a flip
on the same plane (D348)."
  (let* ((device (kms-worker-device worker))
         (crtc-id (kms-cursor-snapshot-crtc-id snapshot))
         (output-id (kms-cursor-snapshot-output-id snapshot)))
    (when (and device crtc-id)
      (let ((previous (gethash output-id (kms-worker-cursor-applied worker)))
            (handle (kms-cursor-snapshot-handle snapshot))
            (width (kms-cursor-snapshot-picture-width snapshot))
            (height (kms-cursor-snapshot-picture-height snapshot))
            (visible (kms-cursor-snapshot-visible-p snapshot)))
        (if (not (and visible (kms-cursor-snapshot-available-p snapshot)))
            (when (or (not previous) (getf previous :handle) force-set)
              (ignore-errors (drm-device-set-cursor-bo device crtc-id 0 0 0))
              (setf (gethash output-id (kms-worker-cursor-applied worker))
                    (list :handle nil :width 0 :height 0 :x nil :y nil)))
            (progn
              (when (and handle
                         (not (and (not force-set)
                                   (getf previous :handle)
                                   (eql (getf previous :handle) handle)
                                   (eql (getf previous :width) width)
                                   (eql (getf previous :height) height))))
                (ignore-errors (drm-device-set-cursor-bo device crtc-id
                                                          handle width height))
                (incf (kms-worker-cursor-sets worker)))
              (let ((position (or (gethash output-id
                                            (kms-worker-cursor-positions worker))
                                  (cons (kms-cursor-snapshot-pointer-x snapshot)
                                        (kms-cursor-snapshot-pointer-y snapshot)))))
                (multiple-value-bind (x y)
                    (kms-worker-device-rectangle snapshot (car position) (cdr position))
                  (unless (and (not force-set)
                               (eql (getf previous :x) x)
                               (eql (getf previous :y) y))
                    (ignore-errors (drm-device-move-cursor device crtc-id x y))
                    (incf (kms-worker-cursor-moves worker))
                    (setf (gethash output-id (kms-worker-cursor-applied worker))
                          (list :handle handle :width width :height height
                                :x x :y y))
                    ;; A direct or deferred input position records its latency
                    ;; only when the plane actually moves; a cursor-snapshot
                    ;; republish has no input time and records nothing.
                    (let ((sent (gethash output-id (kms-worker-cursor-times worker))))
                      (when (and sent (plusp sent))
                        (remhash output-id (kms-worker-cursor-times worker))
                        (let ((latency (- (wayland.ffi:monotonic-seconds) sent)))
                          (when (>= latency 0d0)
                            (setf (kms-worker-last-motion-latency worker) latency)
                            (when (> latency (kms-worker-max-motion-latency worker))
                              (setf (kms-worker-max-motion-latency worker) latency))
                            (kms-metrics-note (kms-worker-metrics worker)
                                              :motion-to-cursor-plane-latency latency)
                            (kms-metrics-note (kms-worker-metrics worker)
                                              :max-motion-to-cursor-plane-latency latency
                                              :max-p t))))))))))))))

(defun kms-worker-crtc-flip-p (worker crtc-id)
  (not (null (gethash crtc-id (kms-worker-pending-crtcs worker)))))

(defun kms-worker-apply-cursor-or-defer (worker snapshot &key (force-set nil))
  "Apply SNAPSHOT now, or remember it until the flip in flight retires."
  (let ((crtc-id (kms-cursor-snapshot-crtc-id snapshot))
        (output-id (kms-cursor-snapshot-output-id snapshot)))
    (if (and crtc-id (kms-worker-crtc-flip-p worker crtc-id))
        (progn (setf (gethash output-id (kms-worker-cursor-deferred worker)) snapshot)
               (incf (kms-worker-cursor-defers worker))
               nil)
        (progn (remhash output-id (kms-worker-cursor-deferred worker))
               (ignore-errors (kms-worker-apply-cursor worker snapshot :force-set force-set))
               t))))

(defun kms-worker-handle-cursor-snapshot (worker snapshot)
  "Store SNAPSHOT and apply or defer its plane state."
  (let ((output-id (kms-cursor-snapshot-output-id snapshot)))
    (setf (gethash output-id (kms-worker-cursor-snapshots worker)) snapshot)
    (unless (kms-worker-crtc-flip-p worker (or (kms-cursor-snapshot-crtc-id snapshot) 0))
      ;; The absolute position comes with :main authority too, so store it before
      ;; applying when the snapshot carries one.
      (setf (gethash output-id (kms-worker-cursor-positions worker))
            (cons (kms-cursor-snapshot-pointer-x snapshot)
                  (kms-cursor-snapshot-pointer-y snapshot))))
    (kms-worker-apply-cursor-or-defer worker snapshot :force-set t)))

(defun kms-worker-handle-cursor-position (worker position &key direct-from-input)
  "Apply a pointer position POSTED for one output; returns T when applied.

A :main-authority snapshot ignores DIRECT-FROM-INPUT positions, because main has
taken the pointer back for a grab/constraint/lock/warp/image or output change
(D348).  Otherwise the position is clamped and either moves the plane or is
deferred behind the flip in flight for its CRTC."
  (let* ((output-id (kms-cursor-position-output-id position))
         (snapshot (gethash output-id (kms-worker-cursor-snapshots worker))))
    (when snapshot
      (when (or (not direct-from-input)
                (eq (kms-cursor-snapshot-authority snapshot) :input))
        (multiple-value-bind (x y)
            (kms-worker-clamp-pointer snapshot
                                      (kms-cursor-position-x position)
                                      (kms-cursor-position-y position))
          (let ((current (gethash output-id (kms-worker-cursor-positions worker))))
            (if (and current (eql (car current) x) (eql (cdr current) y))
                (progn (incf (kms-worker-cursor-coalesced worker))
                       :coalesced)
                (progn
                  (setf (gethash output-id (kms-worker-cursor-positions worker))
                        (cons x y))
                  (let ((sent (kms-cursor-position-time position)))
                    (when (plusp sent)
                      (setf (gethash output-id (kms-worker-cursor-times worker))
                            sent)))
                  (if (kms-worker-crtc-flip-p
                       worker (or (kms-cursor-snapshot-crtc-id snapshot) 0))
                      (progn (setf (gethash output-id (kms-worker-cursor-deferred worker))
                                   snapshot)
                             (incf (kms-worker-cursor-defers worker))
                             :deferred)
                      (progn
                        (ignore-errors
                          (kms-worker-apply-cursor worker snapshot))
                        :applied))))))))
  nil))

(defun kms-worker-flush-deferred-cursors (worker crtc-id)
  "After a flip on CRTC-ID retires, apply the latest deferred cursor snapshot."
  (when crtc-id
    (maphash (lambda (output-id snapshot)
               (when (or (null (kms-cursor-snapshot-crtc-id snapshot))
                         (eql crtc-id (kms-cursor-snapshot-crtc-id snapshot)))
                 (ignore-errors (kms-worker-apply-cursor worker snapshot))
                 (remhash output-id (kms-worker-cursor-deferred worker))))
             (kms-copy-hash-table (kms-worker-cursor-deferred worker)))))

;;; ---------------------------------------------------------------------------
;;; Presentation and flip completion on the worker
;;; ---------------------------------------------------------------------------

(defun kms-worker-issue-flip (worker payload)
  "Queue PAYLOAD as a flip on WORKER's thread; post an error completion if refused."
  (let* ((request-id (getf payload :request-id))
         (crtc-id (getf payload :crtc-id))
         (framebuffer-id (getf payload :framebuffer-id))
         (plane-id (getf payload :plane-id))
         (atomic-p (getf payload :atomic-p))
         (async-p (getf payload :async-p))
         (direct-p (getf payload :direct-p))
         (buffer-index (getf payload :buffer-index))
         (user-data (or (getf payload :user-data)
                        (incf (kms-worker-flip-counter worker))))
         (timeout-ms (or (getf payload :timeout-ms) 1000))
         (device (kms-worker-device worker))
         (submitted (or (getf payload :submitted-at) (wayland.ffi:monotonic-seconds)))
         (deadline (+ (wayland.ffi:monotonic-seconds) (/ timeout-ms 1000.0d0))))
    (handler-case
        (progn
          (if (and atomic-p plane-id)
              (drm-atomic-queue-page-flip device
                                          :crtc-id crtc-id
                                          :plane-id plane-id
                                          :framebuffer-id framebuffer-id
                                          :user-data user-data
                                          :async-p async-p)
              (drm-queue-page-flip device crtc-id framebuffer-id user-data
                                   :async-p async-p))
          (setf (gethash user-data (kms-worker-pending-flips worker))
                (make-kms-pending-flip :user-data user-data
                                       :request-id request-id
                                       :crtc-id crtc-id
                                       :buffer-index buffer-index
                                       :direct-p direct-p
                                       :async-p async-p
                                       :submitted-at submitted
                                       :deadline deadline
                                       :tag (getf payload :tag)))
          (when crtc-id
            (setf (gethash crtc-id (kms-worker-pending-crtcs worker)) user-data))
          ;; Auto-events is the deterministic test seam: a recording device that
          ;; answers DRM-READ-EVENTS immediately retires the flip without a
          ;; separate inject call.
          (when (and (or request-id (not (kms-worker-synthetic-events-p worker)))
                     (kms-worker-auto-events-p worker))
            (drm-read-events device :timeout-ms 0)))
      (drm-error (condition)
        (when request-id
          (kms-worker-notify
           worker
           (make-kms-completion
            :request-id request-id :kind :present :status :error
            :errno (drm-error-errno condition)
            :operation (drm-error-operation condition)
            :message (princ-to-string condition)
            :value (list :user-data user-data :crtc-id crtc-id
                         :direct-p direct-p :buffer-index buffer-index
                         :retired-buffer buffer-index
                         :vblank-time nil
                         :tag (getf payload :tag)
                         :latency (- (wayland.ffi:monotonic-seconds) submitted))))))
      (error (condition)
        (when request-id
          (kms-worker-notify
           worker
           (make-kms-completion
            :request-id request-id :kind :present :status :error
            :message (princ-to-string condition)
            :value (list :user-data user-data :crtc-id crtc-id
                         :direct-p direct-p :buffer-index buffer-index
                         :retired-buffer buffer-index
                         :vblank-time nil
                         :tag (getf payload :tag)
                         :latency (- (wayland.ffi:monotonic-seconds) submitted))))))
      (:no-error (value)
        (declare (ignore value))
        ;; A queued present waits for its event; a compatibility queue-flip has
        ;; no request id and answers nothing until its :flip-event arrives.
        nil))))

(defun kms-worker-enqueue-present (worker request payload)
  "Handle a :present request: queue it behind an in-flight flip, or issue it."
  (let ((crtc-id (getf payload :crtc-id)))
    (cond
      ((kms-worker-paused-p worker)
       (kms-worker-notify
        worker
        (make-kms-completion :request-id (kms-request-request-id request)
                             :kind :present :status :cancelled
                             :operation :paused :message "the KMS worker is parked"
                             :value (list :cancelled t))))
      ((and crtc-id (kms-worker-crtc-flip-p worker crtc-id))
       (let ((depth (count crtc-id (kms-worker-queued-presents worker)
                           :key (lambda (entry)
                                  (getf (kms-queued-present-payload entry) :crtc-id)))))
         (if (>= depth *kms-present-queue-depth*)
             (kms-worker-notify
              worker
              (make-kms-completion :request-id (kms-request-request-id request)
                                   :kind :present :status :error
                                   :operation :present :errno 11
                                   :message "the KMS present queue is full"
                                   :value (list :queue-full t)))
             (progn
               (setf (kms-worker-queued-presents worker)
                     (append (kms-worker-queued-presents worker)
                             (list (make-kms-queued-present
                                    :request-id (kms-request-request-id request)
                                    :payload (copy-tree payload)
                                    :submitted-at (wayland.ffi:monotonic-seconds)))))
               (let ((queued (length (kms-worker-queued-presents worker))))
                 (kms-metrics-note (kms-worker-metrics worker)
                                   :flip-queue-depth queued)
                 (kms-metrics-note (kms-worker-metrics worker)
                                   :flip-queue-high-water queued :max-p t))
               ;; The completion arrives when the queued frame is issued and retires.
               nil))))
      (t
       (kms-worker-issue-flip
        worker
        (append (copy-list payload)
                (list :request-id (kms-request-request-id request)
                      :submitted-at (wayland.ffi:monotonic-seconds))))))))

(defun kms-worker-dispatch-queued-pres (worker crtc-id)
  "Issue the next queued present for CRTC-ID, if any."
  (let ((queued (kms-worker-queued-presents worker))
        (chosen nil)
        (rest '()))
    (dolist (entry queued)
      (if (and (null chosen)
               (or (null crtc-id)
                   (eql crtc-id (getf (kms-queued-present-payload entry) :crtc-id))))
          (setf chosen entry)
          (push entry rest)))
    (setf (kms-worker-queued-presents worker) (nreverse rest))
    (when chosen
      (kms-worker-issue-flip
       worker
       (append (copy-list (kms-queued-present-payload chosen))
               (list :request-id (kms-queued-present-request-id chosen)
                     :submitted-at (kms-queued-present-submitted-at chosen)))))))

(defun kms-worker-handle-drm-event (worker event)
  "Route one parsed DRM EVENT to the flip it retires on WORKER's thread."
  (when (and (consp event)
             (eq :other (getf event :type))
             (= 3 (or (getf event :code) 0)))
    ;; DRM_EVENT_HOTPLUG: ask the card for a fresh immutable inventory snapshot
    ;; and post it as a :hotplug completion for main's watchers.
    (let ((device (kms-worker-device worker)))
      (when device
        (handler-case
            (kms-worker-notify
             worker
             (make-kms-completion :request-id nil :kind :hotplug :status :ok
                                  :value (drm-inventory device :probe nil)))
          (error (condition)
            (kms-worker-notify
             worker
             (make-kms-completion :request-id nil :kind :hotplug :status :error
                                  :message (princ-to-string condition))))))))
  (when (and (consp event)
             (eq :flip-complete (getf event :type)))
    (let* ((user-data (getf event :user-data))
           (flip (and user-data
                      (gethash user-data (kms-worker-pending-flips worker)))))
      (if flip
          (let* ((crtc-id (kms-pending-flip-crtc-id flip))
                 (request-id (kms-pending-flip-request-id flip))
                 (now (wayland.ffi:monotonic-seconds))
                 (latency (- now (kms-pending-flip-submitted-at flip))))
            (remhash user-data (kms-worker-pending-flips worker))
            (when crtc-id
              (remhash crtc-id (kms-worker-pending-crtcs worker)))
            (if request-id
                (kms-worker-notify
                 worker
                 (make-kms-completion
                  :request-id request-id :kind :present :status :ok
                  :value (list :event (copy-tree event)
                               :user-data user-data
                               :crtc-id crtc-id
                               :buffer-index (kms-pending-flip-buffer-index flip)
                               :retired-buffer (kms-pending-flip-buffer-index flip)
                               :direct-p (kms-pending-flip-direct-p flip)
                               :tag (kms-pending-flip-tag flip)
                               :vblank-time (drm-event-presentation-time event)
                               :latency latency
                               :time (drm-event-presentation-time event))))
                (kms-worker-notify
                 worker
                 (make-kms-completion :request-id nil :kind :flip-event :status :ok
                                      :value (list :event (copy-tree event)
                                                   :user-data user-data
                                                   :crtc-id crtc-id
                                                   :latency latency))))
            (kms-worker-flush-deferred-cursors worker crtc-id)
            (kms-worker-dispatch-queued-pres worker crtc-id))
          ;; An event for a user-data the worker is not tracking (a flip from
          ;; before a pause, or another owner on a shared card): hand it to main
          ;; as a plain flip-event so a compatibility watcher can still see it.
          (kms-worker-notify
           worker
           (make-kms-completion :request-id nil :kind :flip-event :status :ok
                                :value (list :event (copy-tree event)
                                             :user-data user-data
                                             :crtc-id (getf event :crtc-id)
                                             :latency 0d0))))))
  nil)

(defun kms-worker-read-device-events (worker &key (timeout-ms 0))
  "Read and route whatever DEVICE has for WORKER without waiting if 0."
  (let ((device (kms-worker-device worker)))
    (when device
      (handler-case
          (dolist (event (drm-read-events device :timeout-ms timeout-ms))
            (kms-worker-handle-drm-event worker event))
        (drm-error (condition)
          (when (and (drm-error-operation condition)
                     (not (eq :await-flip (drm-error-operation condition))))
            (thread:log-worker-message
             :error "kms ~A: reading events failed: ~A" (kms-worker-name worker)
             condition)))
        (error (condition)
          (thread:log-worker-message
           :error "kms ~A: reading events failed: ~A" (kms-worker-name worker)
           condition))))))

(defun kms-worker-expire-pending (worker)
  "Time out flips whose vblank never came so main can recover the screen."
  (let ((now (wayland.ffi:monotonic-seconds))
        (expired '()))
    (maphash (lambda (user-data flip)
               (when (and (> (kms-pending-flip-deadline flip) 0d0)
                          (>= now (kms-pending-flip-deadline flip)))
                 (push (cons user-data flip) expired)))
             (kms-worker-pending-flips worker))
    (dolist (entry expired)
      (let* ((user-data (car entry))
             (flip (cdr entry))
             (crtc-id (kms-pending-flip-crtc-id flip))
             (request-id (kms-pending-flip-request-id flip)))
        (remhash user-data (kms-worker-pending-flips worker))
        (when crtc-id (remhash crtc-id (kms-worker-pending-crtcs worker)))
        (if request-id
            (kms-worker-notify
             worker
             (make-kms-completion
              :request-id request-id :kind :present :status :timeout
              :operation :await-flip
              :message "the flip completion did not arrive within its deadline"
              :value (list :user-data user-data :crtc-id crtc-id
                           :buffer-index (kms-pending-flip-buffer-index flip)
                           :retired-buffer (kms-pending-flip-buffer-index flip)
                           :direct-p (kms-pending-flip-direct-p flip)
                           :tag (kms-pending-flip-tag flip)
                           :vblank-time nil
                           :latency (- now (kms-pending-flip-submitted-at flip)))))
            (kms-worker-notify
             worker
             (make-kms-completion :request-id nil :kind :flip-event :status :timeout
                                  :operation :await-flip
                                  :value (list :user-data user-data :crtc-id crtc-id
                                               :latency (- now (kms-pending-flip-submitted-at flip))))))
        ;; A timed-out flip is forgotten; the next queued frame may proceed and
        ;; main decides whether a modeset repair is needed.
        (kms-worker-flush-deferred-cursors worker crtc-id)
        (kms-worker-dispatch-queued-pres worker crtc-id)))
    expired))

;;; ---------------------------------------------------------------------------
;;; Control request dispatch on the worker
;;; ---------------------------------------------------------------------------

(defun kms-worker-dumb-buffer-from-payload (payload)
  (make-instance 'dumb-buffer
                 :width (getf payload :width)
                 :height (getf payload :height)
                 :bits-per-pixel (getf payload :bits-per-pixel 32)
                 :depth (getf payload :depth 24)
                 :handle (getf payload :handle)
                 :pitch (getf payload :pitch)
                 :size (getf payload :size)))

(defun kms-worker-handle-request (worker request)
  "Execute one REQUEST on WORKER's thread and return its value."
  (let* ((kind (kms-request-kind request))
         (payload (or (kms-request-payload request) '()))
         (device (kms-worker-device worker)))
    (case kind
      (:start
       (kms-worker-adopt-device worker
                                :fd (getf payload :fd)
                                :path (getf payload :path "seat")
                                :attributes (getf payload :attributes)))
      (:adopt-fd
       (let ((old (kms-worker-device worker)))
         (when (and old
                    (not (getf payload :descriptor-revoked nil))
                    (drm-device-open-p old))
           (ignore-errors (close-drm-device old))))
       (kms-worker-adopt-device worker
                                :fd (getf payload :fd)
                                :path (getf payload :path "seat")
                                :attributes (getf payload :attributes)))
      (:pause
       (setf (kms-worker-paused-p worker) t)
       (kms-worker-cancel-all worker :status :cancelled :operation :paused
                              :message "the KMS worker was parked")
       t)
      (:resume
       (when (or (getf payload :fd) (getf payload :path))
         (when (getf payload :fd)
           (let ((old (kms-worker-device worker)))
             (when (and old (drm-device-open-p old)
                        (not (getf payload :descriptor-revoked nil)))
               (ignore-errors (close-drm-device old))))
           (kms-worker-adopt-device worker
                                    :fd (getf payload :fd)
                                    :path (getf payload :path "seat")
                                    :attributes (getf payload :attributes))))
       (setf (kms-worker-paused-p worker) nil)
       ;; KMS-CARD-RESUME expects the plain device description so the proxy's fd
       ;; and metadata are refreshed after the seat handed a new descriptor in
       ;; (D351).  Returning T here left the proxy fd NIL after a VT switch back.
       (let ((current (kms-worker-device worker)))
         (if current (kms-worker-device-description current) t)))
      (:close
       (setf (kms-worker-paused-p worker) t)
       (kms-worker-cancel-all worker :status :cancelled :operation :closed
                              :message "the KMS worker closed")
       (when device
         (when (and (not (getf payload :descriptor-revoked nil))
                    (drm-device-open-p device))
           (ignore-errors (close-drm-device device)))
         (setf (drm-device-owner-thread device) nil))
       (setf (kms-worker-closed-p worker) t)
       t)
      (:descriptor-open
       (and device (drm-descriptor-open-p device) t))
      (:inventory
       (drm-inventory device :probe (if (getf payload :probe t) t nil)))
      (:claim-dumb
       (multiple-value-list
        (drm-claim-dumb device (getf payload :width) (getf payload :height)
                        (getf payload :bits-per-pixel 32))))
      (:map-dumb
       (if (eq (class-of device) (find-class 'drm-device))
           (list :kind :offset
                 :value (drm-map-dumb-offset device (getf payload :handle)))
           (list :kind :pointer
                 :value (drm-map-dumb-memory device
                                             (getf payload :handle)
                                             (getf payload :size)))))
      (:unmap-dumb
       (let ((buffer (kms-worker-dumb-buffer-from-payload payload)))
         (drm-unmap-dumb-memory device buffer)
         t))
      (:allocate-framebuffer
       (drm-allocate-framebuffer device (kms-worker-dumb-buffer-from-payload payload)))
      (:release-framebuffer
       (drm-release-framebuffer device (getf payload :id))
       t)
      (:release-dumb
       (drm-release-dumb device (getf payload :handle))
       t)
      (:import-dmabuf
       (drm-import-dmabuf device (getf payload :descriptor)))
      (:release-dmabuf-import
       (drm-release-dmabuf-import device (getf payload :handle)))
      (:add-framebuffer2
       (drm-add-framebuffer2 device
                             :width (getf payload :width)
                             :height (getf payload :height)
                             :fourcc (getf payload :fourcc)
                             :handle (getf payload :handle)
                             :pitch (getf payload :pitch)
                             :offset (getf payload :offset 0)
                             :modifier (getf payload :modifier)))
      (:export-dmabuf
       (drm-export-handle-dmabuf device (getf payload :handle)))
      (:client-cap
       (drm-client-cap device (getf payload :capability) (getf payload :value)))
      (:device-capability
       (drm-device-capability device (getf payload :capability)))
      (:object-properties
       (drm-object-properties device (getf payload :object-id)
                              (getf payload :object-type)))
      (:property-description
       (drm-property-description device (getf payload :property-id)))
      (:property-blob
       (drm-property-blob-octets device (getf payload :blob-id)))
      (:plane-in-formats
       (multiple-value-list (drm-plane-in-formats device (getf payload :plane-id))))
      (:planes
       (drm-planes device))
      (:create-mode-blob
       (drm-create-mode-blob device (getf payload :mode)))
      (:destroy-mode-blob
       (drm-destroy-mode-blob device (getf payload :id))
       t)
      (:master-query
       (drm-query-master device))
      (:master-request
       (drm-request-master device)
       t)
      (:master-release
       (drm-release-master device)
       t)
      (:program-crtc
       (drm-program-crtc device
                         (getf payload :crtc-id)
                         (getf payload :framebuffer-id)
                         (getf payload :x 0)
                         (getf payload :y 0)
                         (getf payload :connector-ids)
                         (getf payload :mode))
       t)
      (:queue-flip
       (let ((user-data (getf payload :user-data)))
         (drm-queue-page-flip device
                              (getf payload :crtc-id)
                              (getf payload :framebuffer-id)
                              user-data
                              :async-p (getf payload :async-p))
         (when user-data
           (setf (gethash user-data (kms-worker-pending-flips worker))
                 (make-kms-pending-flip
                  :user-data user-data :request-id nil
                  :crtc-id (getf payload :crtc-id)
                  :submitted-at (wayland.ffi:monotonic-seconds)
                  :deadline 0d0))
           (when (getf payload :crtc-id)
             (setf (gethash (getf payload :crtc-id) (kms-worker-pending-crtcs worker))
                   user-data)))
         (when (kms-worker-auto-events-p worker)
           (drm-read-events device :timeout-ms 0))
         t))
      (:atomic-commit
       (let ((flags (getf payload :flags 0))
             (user-data (getf payload :user-data))
             (trail (getf payload :trail))
             (test-only (getf payload :test-only nil)))
         (with-atomic-request (request device)
           (dolist (entry trail)
             (destructuring-bind (object-id object-type property-name value) entry
               (atomic-set device request object-id object-type property-name value)))
           (if test-only
               (drm-test-commit device request)
               (progn
                 (atomic-commit device request flags :user-data user-data)
                 (when (and user-data (plusp (logand flags +page-flip-event+)))
                   (let ((crtc-id (getf payload :crtc-id)))
                     (setf (gethash user-data (kms-worker-pending-flips worker))
                           (make-kms-pending-flip
                            :user-data user-data :request-id nil
                            :crtc-id crtc-id
                            :submitted-at (wayland.ffi:monotonic-seconds)
                            :deadline 0d0))
                     (when crtc-id
                       (setf (gethash crtc-id (kms-worker-pending-crtcs worker))
                             user-data))))
                 (when (kms-worker-auto-events-p worker)
                   (drm-read-events device :timeout-ms 0))
                 t)))))
      (:read-events
       (drm-read-events device :timeout-ms (getf payload :timeout-ms 0)))
      (:syncobj-supported
       (drm-syncobj-timeline-supported-p device))
      (:syncobj-create
       (drm-syncobj-create device :signaled (getf payload :signaled)))
      (:syncobj-export-fd
       (drm-syncobj-export-fd device (getf payload :handle)))
      (:syncobj-import-timeline
       (drm-syncobj-import-timeline device (getf payload :descriptor)))
      (:syncobj-destroy-timeline
       (drm-syncobj-destroy-timeline device (getf payload :handle)))
      (:syncobj-timeline-wait
       (drm-syncobj-timeline-wait device (getf payload :handle)
                                  (getf payload :point)
                                  :timeout-ms (getf payload :timeout-ms 1000)))
      (:syncobj-timeline-signal
       (drm-syncobj-timeline-signal device (getf payload :handle)
                                    (getf payload :point)))
      (:lease-create
       (multiple-value-list
        (drm-lease-create device (getf payload :connector-ids)
                          :flags (getf payload :flags +drm-cloexec+))))
      (:lease-revoke
       (drm-lease-revoke device (getf payload :lessee-id)))
      (:present
       (kms-worker-enqueue-present worker request payload)
       :queued)
      (:cursor-snapshot
       (kms-worker-handle-cursor-snapshot worker (getf payload :snapshot))
       t)
      (:cursor-position
       (kms-worker-handle-cursor-position
        worker (getf payload :position)
        :direct-from-input (getf payload :from-input nil))
       t)
      (:cursor-move
       ;; Input thread direct path: the payload is a KMS-CURSOR-POSITION.
       (kms-worker-handle-cursor-position worker (getf payload :position)
                                          :direct-from-input t)
       t)
      (:cursor-set-bo
       (drm-device-set-cursor-bo device (getf payload :crtc-id)
                                 (getf payload :handle)
                                 (getf payload :width)
                                 (getf payload :height)))
      (:cursor-move-device
       (drm-device-move-cursor device (getf payload :crtc-id)
                               (getf payload :x) (getf payload :y)))
      (:test-event
       (kms-worker-handle-drm-event worker (getf payload :event))
       t)
      (:test-sleep
       (sleep (float (getf payload :seconds 0.1) 1d0))
       t)
      (:test-status
       (list :paused (kms-worker-paused-p worker)
             :pending-flips (hash-table-count (kms-worker-pending-flips worker))
             :queued-presents (length (kms-worker-queued-presents worker))
             :cursor-moves (kms-worker-cursor-moves worker)
             :cursor-sets (kms-worker-cursor-sets worker)
             :cursor-coalesced (kms-worker-cursor-coalesced worker)
             :cursor-defers (kms-worker-cursor-defers worker)
             :last-motion-latency (kms-worker-last-motion-latency worker)
             :max-motion-latency (kms-worker-max-motion-latency worker)
             :cursor-applied (let ((out '()))
                               (maphash (lambda (key value)
                                          (push (list key value) out))
                                        (kms-worker-cursor-applied worker))
                               out)))
      (:test-require-thread
       (eq (drm-device-owner-thread device) (bordeaux-threads:current-thread)))
      (otherwise
       (error 'drm-error :operation (list :unknown-kms-request kind)
                         :errno nil :path (kms-worker-name worker))))))

(defun kms-worker-drain-inbox (worker)
  "Process every queued request on WORKER's thread; return :close when asked."
  (loop
    (multiple-value-bind (request found-p)
        (thread:mailbox-receive (kms-worker-inbox worker) :timeout 0)
      (unless found-p (return :continue))
      (when (eq (kms-request-kind request) :test-fatal)
        (setf (kms-worker-fatal-p worker) t)
        (error "injected KMS worker failure on ~A" (kms-worker-name worker)))
      (let ((completion nil))
        (handler-case
            (let ((value (kms-worker-handle-request worker request)))
              (setf completion
                    (kms-worker-completion worker request :value value)))
          (drm-error (condition)
            ;; TAKE-MASTER is best effort on a VT (D59): the kernel may refuse
            ;; SET MASTER on an unprivileged seat descriptor while the CRTC
            ;; programming still succeeds, so that expected refusal is not an
            ;; error line on every VT start.
            (unless (and (eq (kms-request-kind request) :master-request)
                         (member (drm-error-errno condition)
                                 (list ffi:+eacces+ ffi:+ebusy+)))
              (thread:log-worker-message
               :error "kms ~A: ~(~A~) failed: ~A" (kms-worker-name worker)
               (kms-request-kind request) condition))
            (setf completion
                  (kms-worker-completion worker request
                                         :status :error
                                         :errno (drm-error-errno condition)
                                         :operation (drm-error-operation condition)
                                         :message (princ-to-string condition))))
          (error (condition)
            (thread:log-worker-message
             :error "kms ~A: ~(~A~) failed: ~A" (kms-worker-name worker)
             (kms-request-kind request) condition)
            (setf completion
                  (kms-worker-completion worker request
                                         :status :error
                                         :message (princ-to-string condition)))))
        ;; Some requests (:present) answer later, when their flip retires; only
        ;; post an immediate completion when the handler did not defer one.
        (when (and completion
                   (not (and (eq (kms-request-kind request) :present)
                             (eq (kms-completion-status completion) :ok))))
          (when (eq (kms-request-kind request) :close)
            (kms-worker-notify worker completion)
            (return :close))
          (kms-worker-notify worker completion))
        (when (eq (kms-request-kind request) :close)
          (when (null completion)
            (kms-worker-notify
             worker
             (kms-worker-completion worker request :value t)))
          (return :close))))))

(defun kms-worker-run (worker entry)
  "The rattoon-kms-<card> thread body: poll inbox and DRM events, dispatch."
  (setf (kms-worker-entry worker) entry)
  (let ((inbox-fd (thread:mailbox-wake-fd (kms-worker-inbox worker))))
    (loop
      (thread:touch-thread entry)
      (when (kms-worker-closed-p worker)
        (return))
      (let* ((device (kms-worker-device worker))
             (device-fd (if (and device
                                 (not (kms-worker-paused-p worker))
                                 (not (kms-worker-synthetic-events-p worker))
                                 (drm-device-open-p device)
                                 (wayland.ffi:fd-open-p (drm-device-fd device)))
                            (drm-device-fd device)
                            -1)))
        (multiple-value-bind (inbox-ready device-ready)
            (kms-worker-poll inbox-fd device-fd 20)
          (when inbox-ready
            (wayland.ffi:read-event-fd inbox-fd)
            (when (eq (kms-worker-drain-inbox worker) :close)
              (return)))
          (when (and device
                     (not (kms-worker-paused-p worker))
                     (not (kms-worker-closed-p worker))
                     (or device-ready
                         (and (kms-worker-synthetic-events-p worker)
                              (kms-worker-auto-events-p worker)
                              (plusp (hash-table-count
                                      (kms-worker-pending-flips worker))))))
            (kms-worker-read-device-events worker :timeout-ms 0)))
        (when (and (not (kms-worker-paused-p worker))
                   (not (kms-worker-closed-p worker)))
          (kms-worker-expire-pending worker))))))

;;; ---------------------------------------------------------------------------
;;; Main-side request/reply plumbing
;;; ---------------------------------------------------------------------------

(defun kms-card-note-stat (card key &optional (delta 1) set)
  "Update one counter in CARD's statistics plist and return its new value."
  (let* ((plist (copy-list (kms-card-stat-values card)))
         (current (if set 0 (getf plist key 0)))
         (value (if set delta (+ current delta))))
    (setf (getf plist key) value)
    (setf (slot-value card 'statistics) plist)
    value))

(defun kms-card-next-request-id (card)
  (bordeaux-threads:with-lock-held ((kms-card-lock card))
    (incf (kms-card-request-counter card))))

(defun kms-card-send (card kind payload
                      &key callback waitable buffer coalesce-key
                        (timeout *kms-request-timeout*))
  "Enqueue one immutable request on CARD and return its request id.

CALLBACK is invoked on the main thread with the completion.  WAITABLE keeps the
completion in the replies table for KMS-CARD-WAIT-REQUEST.  BUFFER, when given,
is retained until the completion arrives (or the card falls back/cancels)."
  (let* ((id (kms-card-next-request-id card))
         (request (make-kms-request :request-id id :kind kind
                                    :payload payload :coalesce-key coalesce-key)))
    (setf (kms-request-request-id request) id)
    (when callback
      (setf (gethash id (kms-card-callbacks card)) callback))
    (when waitable
      (setf (gethash id (kms-card-waitable card)) t))
    (when buffer
      (retain-kms-buffer card buffer)
      (setf (gethash id (kms-card-pending-buffers card)) buffer))
    (let ((status (if coalesce-key
                      (thread:mailbox-enqueue (kms-card-inbox card) request
                                              :coalesce-key coalesce-key)
                      (thread:mailbox-enqueue-wait (kms-card-inbox card) request
                                                   :timeout timeout))))
      (unless (member status '(:enqueued :coalesced))
        (remhash id (kms-card-callbacks card))
        (remhash id (kms-card-waitable card))
        (when buffer
          (remhash id (kms-card-pending-buffers card))
          (release-kms-buffer card buffer))
        (error 'drm-error :operation :kms-enqueue :errno 11
                          :path (kms-card-path card)))
      (kms-card-note-stat card :requests)
      (setf (gethash id (kms-card-sent-at card)) (wayland.ffi:monotonic-seconds))
      id)))

(defun retain-kms-buffer (card buffer)
  "Add one main-side reference to BUFFER for an outstanding KMS request."
  (let ((entry (or (gethash buffer (kms-card-buffer-refs card))
                   (setf (gethash buffer (kms-card-buffer-refs card))
                         (make-kms-buffer-ref)))))
    (incf (kms-buffer-ref-count entry))
    entry))

(defun release-kms-buffer (card buffer)
  "Drop one main-side reference to BUFFER and run a deferred destroy when last."
  (let ((entry (gethash buffer (kms-card-buffer-refs card))))
    (when entry
      (decf (kms-buffer-ref-count entry))
      (when (and (<= (kms-buffer-ref-count entry) 0)
                 (kms-buffer-ref-deferred-destroy-p entry))
        (remhash buffer (kms-card-buffer-refs card))
        (funcall 'kms-run-deferred-buffer-destroy card buffer))))
  (values))

(defun kms-card-buffer-refcount (card buffer)
  "How many outstanding MKS requests or owners refer to BUFFER."
  (let ((entry (gethash buffer (kms-card-buffer-refs card))))
    (if entry (kms-buffer-ref-count entry) 0)))

(defun kms-card-buffer-retained-p (card buffer)
  "True while BUFFER has a reference that forbids unmapping/releasing it."
  (plusp (kms-card-buffer-refcount card buffer)))

(defun kms-buffer-retained-p (device buffer)
  "Card-level guard used by DRM-DESTROY-DUMB on a proxy device."
  (kms-card-buffer-retained-p (kms-proxy-card device) buffer))

(defun kms-defer-buffer-destroy (device buffer)
  "Remember BUFFER's destroy until every KMS request naming it completes."
  (let* ((card (kms-proxy-card device))
         (entry (or (gethash buffer (kms-card-buffer-refs card))
                    (setf (gethash buffer (kms-card-buffer-refs card))
                          (make-kms-buffer-ref)))))
    (setf (kms-buffer-ref-deferred-destroy-p entry) t)
    buffer))

(defun kms-run-deferred-buffer-destroy (card buffer)
  "Run the deferred destroy once CARD no longer references BUFFER."
  (let ((device (if (kms-card-fallback-p card)
                    (or (kms-card-direct-device card)
                        (kms-card-proxy-device card))
                    (kms-card-proxy-device card))))
    (when (and device (typep buffer 'dumb-buffer))
      (handler-case (drm-destroy-dumb device buffer)
        (error (condition)
          (thread:log-worker-message
           :warn "kms ~A: deferred buffer destroy failed: ~A"
           (kms-card-name card) condition))))))

(defun kms-card-watchers-notify (card completion)
  (dolist (watcher (copy-list (kms-card-watchers card)))
    (handler-case (funcall watcher completion)
      (error (condition)
        (thread:log-worker-message :error "kms watcher failed: ~A" condition)))))

(defun kms-store-flip-event (card user-data event)
  "Keep a compatibility flip event until DRM-AWAIT-FLIP on the proxy consumes it."
  (let ((bucket (gethash user-data (kms-card-flip-events card))))
    (setf (gethash user-data (kms-card-flip-events card))
          (append bucket (list event)))))

(defun kms-card-process-completion (card completion)
  "Route one completion on the main thread; return COMPLETION."
  (let* ((id (kms-completion-request-id completion))
         (kind (kms-completion-kind completion))
         (status (kms-completion-status completion))
         (value (kms-completion-value completion)))
    (kms-card-note-stat card :completions)
    (cond
      ((eq status :ok) nil)
      ((member status '(:error :timeout :cancelled))
       (kms-card-note-stat card :errors)))
    (let* ((sent (gethash id (kms-card-sent-at card)))
           (elapsed (and sent (- (wayland.ffi:monotonic-seconds) sent))))
      (when sent
        (remhash id (kms-card-sent-at card))
        (let ((plist (copy-list (kms-card-stat-values card))))
          (setf (getf plist :event-to-apply-latency) elapsed
                (getf plist :max-event-to-apply-latency)
                (max elapsed (getf plist :max-event-to-apply-latency 0d0)))
          (setf (slot-value card 'statistics) plist))))
    (when (and (consp value) (keywordp (first value)) (getf value :latency))
      (let* ((plist (copy-list (kms-card-stat-values card)))
             (latency (getf value :latency)))
        (setf (getf plist :last-latency) latency
              (getf plist :max-latency)
              (max latency (getf plist :max-latency 0d0))
              (getf plist :flip-queue-latency) latency
              (getf plist :max-flip-queue-latency)
              (max latency (getf plist :max-flip-queue-latency 0d0)))
        (setf (slot-value card 'statistics) plist)))
    (cond
      ((eq kind :flip-event)
       (let ((user-data (getf value :user-data)))
         (when user-data
           (if (eq status :ok)
               (kms-store-flip-event card user-data (copy-tree (getf value :event)))
               (kms-store-flip-event
                card user-data
                (list :type :flip-timeout :user-data user-data
                      :crtc-id (getf value :crtc-id)))))
         (kms-card-note-stat card :flip-completions)
         (kms-card-watchers-notify card completion)))
      ((eq kind :present)
       (when (eq status :ok)
         (kms-card-note-stat card :flip-completions))
       (when (eq status :timeout)
         (kms-card-note-stat card :flip-timeouts))
       (kms-card-watchers-notify card completion))
      ((eq kind :hotplug)
       (when (eq status :ok) (setf (kms-card-hotplug-snapshot card) value))
       (kms-card-watchers-notify card completion)))
    (when id
      (let ((buffer (gethash id (kms-card-pending-buffers card))))
        (when buffer
          (remhash id (kms-card-pending-buffers card))
          (release-kms-buffer card buffer)))
      (let ((callback (gethash id (kms-card-callbacks card)))
            (waitable-p (gethash id (kms-card-waitable card))))
        (when callback
          (remhash id (kms-card-callbacks card))
          (handler-case (funcall callback completion)
            (error (condition)
              (thread:log-worker-message
               :error "kms ~A: completion callback failed: ~A"
               (kms-card-name card) condition))))
        (when waitable-p
          (remhash id (kms-card-waitable card))
          (setf (gethash id (kms-card-replies card)) completion))))
    completion))

(defun kms-card-handle-failure (card snapshot)
  "Log a worker condition snapshot on main and begin the single-thread fallback."
  (srv:log-message :error "kms worker ~A failed (~A): ~A~@[~%~A~]"
                   (thread:condition-snapshot-thread snapshot)
                   (thread:condition-snapshot-type snapshot)
                   (thread:condition-snapshot-message snapshot)
                   (thread:condition-snapshot-backtrace snapshot))
  (setf (kms-card-failure card) snapshot)
  (kms-card-fallback card :reason snapshot))

(defun kms-card-process-item (card item)
  "Process one value drained from CARD's outbox mailbox on the main thread."
  (typecase item
    (kms-completion (kms-card-process-completion card item))
    (thread:condition-snapshot (kms-card-handle-failure card item))
    (t nil)))

(defun kms-card-drain (card)
  "Drain CARD's completion mailbox on the main thread; return items processed."
  (let ((count 0))
    (dolist (item (thread:mailbox-drain (kms-card-outbox card)))
      (incf count)
      (kms-card-process-item card item))
    count))

(defun kms-card-wait-request (card request-id &key (timeout *kms-request-timeout*))
  "Wait bounded for REQUEST-ID and return its KMS-COMPLETION or a timeout one."
  (let ((deadline (+ (wayland.ffi:monotonic-seconds) (max 0.001 timeout))))
    (loop
      (let ((reply (gethash request-id (kms-card-replies card))))
        (when reply
          (remhash request-id (kms-card-replies card))
          (return reply)))
      (let ((remaining (- deadline (wayland.ffi:monotonic-seconds))))
        (when (<= remaining 0)
          (return (make-kms-completion
                   :request-id request-id :kind :timeout :status :timeout
                   :operation :timeout :errno (- +kms-etimedout+)
                   :message "timed out waiting for the KMS worker"))))
      (multiple-value-bind (item found-p)
          (thread:mailbox-receive (kms-card-outbox card)
                                  :timeout (min 0.05 (- deadline (wayland.ffi:monotonic-seconds))))
        (when found-p (kms-card-process-item card item))))))

(defun kms-completion-error-condition (completion)
  "Rebuild a DRM-ERROR on main from COMPLETION's error fields."
  (make-condition 'drm-error
                  :operation (or (kms-completion-operation completion) :kms-request)
                  :errno (kms-completion-errno completion)
                  :path (kms-completion-message completion)))

(defun kms-card-request (card kind payload &key waitable buffer (timeout *kms-request-timeout*))
  "Send one control request and wait bounded for its completion value."
  (declare (ignore waitable))
  (let* ((id (kms-card-send card kind payload :waitable t :buffer buffer
                            :timeout timeout))
         (completion (kms-card-wait-request card id :timeout timeout)))
    (when (eq (kms-completion-status completion) :timeout)
      ;; A lost control reply is a dead or wedged worker: report and fall back.
      (error 'drm-error :operation :kms-timeout :errno (- +kms-etimedout+)
                        :path (kms-card-path card)))
    (unless (eq (kms-completion-status completion) :ok)
      (error (kms-completion-error-condition completion)))
    (kms-completion-value completion)))

(defun kms-card-wait-for-callback (card request-id &key (timeout *kms-request-timeout*))
  "Wait bounded until REQUEST-ID's callback completion has been delivered."
  (let ((deadline (+ (wayland.ffi:monotonic-seconds) (max 0.001 timeout))))
    (loop
      (kms-card-drain card)
      (unless (gethash request-id (kms-card-callbacks card))
        (return (values t (gethash request-id (kms-card-replies card)))))
      (let ((remaining (- deadline (wayland.ffi:monotonic-seconds))))
        (when (<= remaining 0)
          (return (values nil nil)))
        (multiple-value-bind (item found-p)
            (thread:mailbox-receive (kms-card-outbox card)
                                    :timeout (min 0.05 remaining))
          (when found-p (kms-card-process-item card item)))))))

(defun kms-card-cancel-request (card request-id)
  "Forget REQUEST-ID on main without waiting for its worker completion.

Used when a bounded wait gave up on a present: the callback and buffer reference
are dropped, so a late worker completion is ignored instead of touching a scanout
that has moved on (D348)."
  (remhash request-id (kms-card-callbacks card))
  (remhash request-id (kms-card-waitable card))
  (remhash request-id (kms-card-replies card))
  (let ((buffer (gethash request-id (kms-card-pending-buffers card))))
    (when buffer
      (remhash request-id (kms-card-pending-buffers card))
      (release-kms-buffer card buffer)))
  t)

;;; ---------------------------------------------------------------------------
;;; Proxy device methods
;;; ---------------------------------------------------------------------------

(defmethod drm-device-proxy-p ((device kms-proxy-device)) t)

(defun kms-proxy-request (device kind payload &key buffer timeout)
  (kms-card-request (kms-proxy-card device) kind payload :buffer buffer
                    :timeout (or timeout *kms-request-timeout*)))

(defmethod drm-descriptor-open-p ((device kms-proxy-device))
  (and (kms-proxy-open-p device)
       (let ((card (kms-proxy-card device)))
         (and (not (kms-card-fallback-p card))
              (handler-case (and (kms-proxy-request device :descriptor-open nil) t)
                (error () nil))))))

(defmethod drm-inventory ((device kms-proxy-device) &key (probe t))
  (kms-proxy-request device :inventory (list :probe (and probe t))))

(defmethod drm-claim-dumb ((device kms-proxy-device) width height bits-per-pixel)
  (let ((values (kms-proxy-request device :claim-dumb
                                   (list :width width :height height
                                         :bits-per-pixel bits-per-pixel))))
    (values (first values) (second values) (third values))))

(defmethod drm-map-dumb-memory ((device kms-proxy-device) handle size)
  (let* ((card (kms-proxy-card device))
         (result (kms-proxy-request device :map-dumb
                                    (list :handle handle :size size))))
    (case (getf result :kind)
      (:offset
       (setf (gethash handle (kms-card-buffer-map-kinds card)) :offset)
       (wayland.ffi:map-file (drm-device-fd device) size
                             :offset (getf result :value)
                             :protection (logior wayland.ffi:+prot-read+
                                                 wayland.ffi:+prot-write+)))
      (:pointer
       (setf (gethash handle (kms-card-buffer-map-kinds card)) :pointer)
       (getf result :value))
      (t (error 'drm-error :operation :map-dumb :errno nil
                           :path (drm-device-path device))))))

(defmethod drm-unmap-dumb-memory ((device kms-proxy-device) (buffer dumb-buffer))
  (let* ((card (kms-proxy-card device))
         (handle (dumb-buffer-handle buffer))
         (kind (gethash handle (kms-card-buffer-map-kinds card))))
    (remhash handle (kms-card-buffer-map-kinds card))
    (if (eq kind :pointer)
        (kms-proxy-request device :unmap-dumb
                           (list :handle handle :size (dumb-buffer-size buffer)
                                 :width (dumb-buffer-width buffer)
                                 :height (dumb-buffer-height buffer)
                                 :bits-per-pixel (dumb-buffer-bits-per-pixel buffer)
                                 :depth (dumb-buffer-depth buffer)
                                 :pitch (dumb-buffer-pitch buffer)))
        (wayland.ffi:unmap-file (dumb-buffer-mapping buffer)
                                (dumb-buffer-size buffer)))))

(defmethod drm-allocate-framebuffer ((device kms-proxy-device) (buffer dumb-buffer))
  (kms-proxy-request device :allocate-framebuffer
                     (list :width (dumb-buffer-width buffer)
                           :height (dumb-buffer-height buffer)
                           :bits-per-pixel (dumb-buffer-bits-per-pixel buffer)
                           :depth (dumb-buffer-depth buffer)
                           :handle (dumb-buffer-handle buffer)
                           :pitch (dumb-buffer-pitch buffer)
                           :size (dumb-buffer-size buffer))))

(defmethod drm-release-framebuffer ((device kms-proxy-device) id)
  (kms-proxy-request device :release-framebuffer (list :id id))
  (values))

(defmethod drm-release-dumb ((device kms-proxy-device) handle)
  (kms-proxy-request device :release-dumb (list :handle handle))
  (values))

(defmethod drm-query-master ((device kms-proxy-device))
  (kms-proxy-request device :master-query nil))

(defmethod drm-request-master ((device kms-proxy-device))
  (kms-proxy-request device :master-request nil)
  (setf (drm-device-master-p device) t)
  (values))

(defmethod drm-release-master ((device kms-proxy-device))
  (kms-proxy-request device :master-release nil)
  (setf (drm-device-master-p device) nil)
  (values))

(defmethod drm-client-cap ((device kms-proxy-device) capability value)
  (kms-proxy-request device :client-cap
                     (list :capability capability :value value)))

(defmethod drm-device-capability ((device kms-proxy-device) capability)
  (kms-proxy-request device :device-capability (list :capability capability)))

(defmethod drm-property-description ((device kms-proxy-device) property-id)
  (kms-proxy-request device :property-description
                     (list :property-id property-id)))

(defmethod drm-object-properties ((device kms-proxy-device) object-id object-type)
  (kms-proxy-request device :object-properties
                     (list :object-id object-id :object-type object-type)))

(defmethod drm-property-blob-octets ((device kms-proxy-device) blob-id)
  (kms-proxy-request device :property-blob (list :blob-id blob-id)))

(defmethod drm-plane-in-formats ((device kms-proxy-device) plane-id)
  (let ((values (kms-proxy-request device :plane-in-formats
                                   (list :plane-id plane-id))))
    (values (first values) (second values))))

(defmethod drm-planes ((device kms-proxy-device))
  (kms-proxy-request device :planes nil))

(defmethod drm-create-mode-blob ((device kms-proxy-device) mode)
  (kms-proxy-request device :create-mode-blob (list :mode mode)))

(defmethod drm-destroy-mode-blob ((device kms-proxy-device) id)
  (kms-proxy-request device :destroy-mode-blob (list :id id))
  (values))

(defmethod drm-import-dmabuf ((device kms-proxy-device) descriptor)
  (kms-proxy-request device :import-dmabuf (list :descriptor descriptor)))

(defmethod drm-release-dmabuf-import ((device kms-proxy-device) handle)
  (kms-proxy-request device :release-dmabuf-import (list :handle handle)))

(defmethod drm-add-framebuffer2 ((device kms-proxy-device)
                                 &key width height fourcc handle pitch (offset 0) modifier)
  (kms-proxy-request device :add-framebuffer2
                     (list :width width :height height :fourcc fourcc
                           :handle handle :pitch pitch :offset offset
                           :modifier modifier)))

(defmethod drm-export-handle-dmabuf ((device kms-proxy-device) handle)
  (kms-proxy-request device :export-dmabuf (list :handle handle)))

(defmethod drm-program-crtc ((device kms-proxy-device)
                             crtc-id framebuffer-id x y connector-ids mode)
  (kms-proxy-request device :program-crtc
                     (list :crtc-id crtc-id :framebuffer-id framebuffer-id
                           :x x :y y
                           :connector-ids (copy-list connector-ids)
                           :mode mode))
  (values))

(defmethod drm-queue-page-flip ((device kms-proxy-device)
                                crtc-id framebuffer-id user-data &key async-p)
  (kms-proxy-request device :queue-flip
                     (list :crtc-id crtc-id :framebuffer-id framebuffer-id
                           :user-data user-data :async-p (and async-p t)))
  (values))

(defmethod drm-read-events ((device kms-proxy-device) &key (timeout-ms -1))
  (kms-proxy-request device :read-events
                     (list :timeout-ms (max 0 (or timeout-ms 0)))))

(defmethod drm-syncobj-timeline-supported-p ((device kms-proxy-device))
  (kms-proxy-request device :syncobj-supported nil))

(defmethod drm-syncobj-create ((device kms-proxy-device) &key signaled)
  (kms-proxy-request device :syncobj-create (list :signaled (and signaled t))))

(defmethod drm-syncobj-export-fd ((device kms-proxy-device) handle)
  (kms-proxy-request device :syncobj-export-fd (list :handle handle)))

(defmethod drm-syncobj-import-timeline ((device kms-proxy-device) descriptor)
  (kms-proxy-request device :syncobj-import-timeline (list :descriptor descriptor)))

(defmethod drm-syncobj-destroy-timeline ((device kms-proxy-device) handle)
  (kms-proxy-request device :syncobj-destroy-timeline (list :handle handle)))

(defmethod drm-syncobj-timeline-wait ((device kms-proxy-device) handle point
                                      &key (timeout-ms 1000))
  (kms-proxy-request device :syncobj-timeline-wait
                     (list :handle handle :point point :timeout-ms timeout-ms)
                     :timeout (+ 1.0 (/ timeout-ms 1000.0))))

(defmethod drm-syncobj-timeline-signal ((device kms-proxy-device) handle point)
  (kms-proxy-request device :syncobj-timeline-signal
                     (list :handle handle :point point)))

(defmethod drm-lease-create ((device kms-proxy-device) connector-ids
                             &key (flags +drm-cloexec+))
  (let ((values (kms-proxy-request device :lease-create
                                   (list :connector-ids (copy-list connector-ids)
                                         :flags flags))))
    (values (first values) (second values))))

(defmethod drm-lease-revoke ((device kms-proxy-device) lessee-id)
  (kms-proxy-request device :lease-revoke (list :lessee-id lessee-id)))

(defmethod drm-device-set-cursor-bo ((device kms-proxy-device)
                                     crtc-id handle width height)
  (kms-proxy-request device :cursor-set-bo
                     (list :crtc-id crtc-id :handle handle
                           :width width :height height)))

(defmethod drm-device-move-cursor ((device kms-proxy-device) crtc-id x y)
  (kms-proxy-request device :cursor-move-device
                     (list :crtc-id crtc-id :x x :y y)))

;;; The plain functions in drm.lisp dispatch through these proxy helpers. -------

(defun kms-proxy-atomic-commit (device request flags &key user-data
                                                       watch-trail watched-p)
  "Send REQUEST's recorded triples to DEVICE's worker and commit them there."
  (declare (ignore request watched-p))
  (let* ((trail (copy-tree (reverse watch-trail)))
         (test-only (not (zerop (logand flags +atomic-test-only+))))
         (card (kms-proxy-card device))
         (value (kms-proxy-request
                 device :atomic-commit
                 (list :flags flags :user-data user-data :trail trail
                       :test-only test-only
                       :crtc-id nil))))
    (when (and (null test-only) (null value))
      nil)
    value))

(defun kms-proxy-test-commit (device request &key watch-trail)
  (declare (ignore request))
  (let ((trail (copy-tree (reverse watch-trail))))
    (kms-proxy-request device :atomic-commit
                       (list :flags +atomic-test-only+ :trail trail
                             :test-only t :crtc-id nil))))

(defun kms-proxy-await-flip (device crtc-id &key (timeout-ms 1000) user-data)
  "Wait for the proxy device's worker to post the completion USER-DATA names."
  (let* ((card (kms-proxy-card device))
         (key user-data)
         (deadline (and timeout-ms (+ (wayland.ffi:monotonic-seconds)
                                      (/ timeout-ms 1000.0d0)))))
    (labels ((pop-matching ()
               (let ((bucket (gethash key (kms-card-flip-events card))))
                 (loop for event in bucket
                       when (and (eq :flip-complete (getf event :type))
                                 (= crtc-id (getf event :crtc-id))
                                 (or (null user-data)
                                     (= user-data (getf event :user-data))))
                         do (setf (gethash key (kms-card-flip-events card))
                                  (remove event bucket :test #'eq))
                            (return event))))
             (any-event ()
               (when user-data
                 (let ((bucket (gethash key (kms-card-flip-events card))))
                   (let ((timeout (find :flip-timeout bucket :key (lambda (event)
                                                                    (getf event :type)))))
                     (when timeout
                       (setf (gethash key (kms-card-flip-events card))
                             (remove timeout bucket :test #'eq))
                       timeout))))))
      (loop
        (let ((event (or (pop-matching) (any-event))))
          (when event
            (if (eq :flip-timeout (getf event :type))
                (error 'drm-error :operation :await-flip :errno nil
                                   :path (drm-device-path device))
                (return event))))
        (kms-card-drain card)
        (let ((event (or (pop-matching) (any-event))))
          (when event
            (if (eq :flip-timeout (getf event :type))
                (error 'drm-error :operation :await-flip :errno nil
                                   :path (drm-device-path device))
                (return event))))
        (let ((remaining (if deadline
                             (- deadline (wayland.ffi:monotonic-seconds))
                             (- timeout-ms))))
          (when (and deadline (<= remaining 0))
            (error 'drm-error :operation :await-flip :errno nil
                               :path (drm-device-path device)))
          (multiple-value-bind (item found-p)
              (thread:mailbox-receive (kms-card-outbox card)
                                      :timeout (min 0.05 (max 0.001 remaining)))
            (when found-p (kms-card-process-item card item))))))))

(defun kms-proxy-close-device (device)
  (let* ((card (kms-proxy-card device))
         (fd (drm-device-fd device)))
    (setf (kms-proxy-open-p device) nil
          (drm-device-fd device) nil)
    (cond
      ((kms-card-fallback-p card)
       (when (and fd (integerp fd) (>= fd 0) (wayland.ffi:fd-open-p fd))
         (wayland.ffi:close-fd fd)))
      (card (ignore-errors (stop-kms-card card)))))
  (values))

(defun kms-proxy-watch-device (device reactor watcher)
  (declare (ignore reactor))
  (let ((card (kms-proxy-card device)))
    (pushnew watcher (kms-card-watchers card) :test #'eq))
  watcher)

(defun kms-proxy-unwatch-device (device watcher)
  (let ((card (kms-proxy-card device)))
    (setf (kms-card-watchers card)
          (remove watcher (kms-card-watchers card) :test #'eq)))
  (values))

;;; ---------------------------------------------------------------------------
;;; Starting, stopping, pausing and falling back
;;; ---------------------------------------------------------------------------

(defun kms-attributes->proxy-initargs (attributes)
  (list :path (getf attributes :path "seat")
        :driver-name (or (getf attributes :driver-name) "")
        :version-major (or (getf attributes :version-major) 0)
        :version-minor (or (getf attributes :version-minor) 0)
        :version-patchlevel (or (getf attributes :version-patchlevel) 0)
        :capabilities (copy-list (or (getf attributes :capabilities) '()))
        :master-p (getf attributes :master-p)))

(defun kms-card-build-proxy (card attributes)
  "Build the proxy device on main from the worker's plain ATTRIBUTES."
  (let ((proxy (apply #'make-instance 'kms-proxy-device
                      :card card
                      :fd (let ((fd (getf attributes :fd -1)))
                            (if (and (integerp fd) (>= fd 0)) fd 0))
                      (kms-attributes->proxy-initargs attributes))))
    (setf (kms-card-proxy-device card) proxy
          (kms-card-fd card) (getf attributes :fd -1))
    proxy))

(defun kms-card-describe-worker-device (card &key fd path attributes
                                                   (descriptor-revoked nil))
  (kms-card-request card (if fd :adopt-fd :start)
                    (list :fd fd :path path :attributes attributes
                          :descriptor-revoked descriptor-revoked)))

(defun start-kms-card (&key name (path "seat") fd device attributes
                            (synthetic nil) (auto-events nil)
                            (on-failure :fallback))
  "Start a named KMS worker for one card and return its KMS-CARD.

DEVICE is the test seam: a DRM-DEVICE handed to the worker instead of a real fd.
The worker owns the device and its ioctls from that moment; main keeps only the
proxy device in KMS-CARD-PROXY-DEVICE.  ON-FAILURE :FALLBACK records the worker
failure on the card and returns it with no proxy (the caller continues on the
single-thread path); :ERROR re-signals the DRM-ERROR."
  (let* ((inbox (thread:make-mailbox :capacity 256 :name (format nil "~A-inbox" name)))
         (outbox (thread:make-mailbox :capacity 256 :name (format nil "~A-outbox" name)))
         (metrics (make-kms-worker-metrics))
         (worker (make-instance 'kms-worker
                                :name name :inbox inbox :outbox outbox
                                :metrics metrics
                                :preset-device device
                                :synthetic-events-p (and synthetic t)
                                :auto-events-p (and auto-events t)))
         (card (make-instance 'kms-card
                              :id (if device (drm-device-path device) (or path name))
                              :name name :path (or path name)
                              :fd (or fd (and device (drm-device-fd device)) -1)
                              :attributes attributes
                              :metrics metrics
                              :inbox inbox :outbox outbox :worker worker
                              :preset-device device)))
    (setf (slot-value worker 'device) device)
    (setf (slot-value card 'main-thread) (bordeaux-threads:current-thread))
    (register-kms-card card)
    (setf (kms-card-entry card)
          (thread:start-thread
           name
           (lambda (entry)
             (handler-case
                 (kms-worker-run worker entry)
               (error (condition)
                 (setf (kms-worker-fatal-p worker) t)
                 (thread:log-worker-message
                  :error "kms ~A worker failed: ~A" name condition)
                 (error condition))))
           :kind :kms
           :failure-mailbox outbox))
    (let* ((request (make-kms-request
                     :request-id (kms-card-next-request-id card)
                     :kind :start
                     :payload (list :fd fd :path (or path "seat")
                                    :attributes attributes)))
           (id (kms-request-request-id request)))
      (setf (gethash id (kms-card-waitable card)) t)
      (let ((status (thread:mailbox-enqueue-wait inbox request :timeout 1.0)))
        (unless (eq status :enqueued)
          (error 'drm-error :operation :kms-start :errno 11 :path path)))
      (let ((completion (kms-card-wait-request card id :timeout 5.0)))
        (cond
          ((and (eq (kms-completion-status completion) :ok)
                (listp (kms-completion-value completion)))
           (kms-card-build-proxy card (kms-completion-value completion))
           card)
          (t
           (let ((failure (or (gethash :failure (kms-card-replies card))
                              (kms-completion-message completion))))
             (declare (ignore failure))
             (setf (kms-card-fallback-p card) t)
             (when (eq on-failure :error)
               (kill-kms-card card)
               (error 'drm-error :operation :kms-start :errno nil
                                 :path path)))
           (kill-kms-card card)
           card))))))

(defun kill-kms-card (card)
  "Join CARD's worker bounded and close its mailboxes; never destroys a live thread."
  (when card
    (unless (kms-card-closed-p card)
      (let ((entry (kms-card-entry card)))
        (ignore-errors
          (thread:mailbox-enqueue (kms-card-inbox card)
                                  (make-kms-request :request-id 0 :kind :close
                                                    :payload '(:descriptor-revoked t))))
        (when entry
          (when (thread:join-thread entry :timeout 2.0)
            (thread:unregister-thread entry))
          (setf (kms-card-entry card) nil))
        (setf (kms-card-closed-p card) t)
        (ignore-errors (thread:close-mailbox (kms-card-inbox card)))
        (ignore-errors (thread:close-mailbox (kms-card-outbox card)))))
    (unregister-kms-card card))
  card)

(defun kms-card-pause (card &key (timeout *kms-pause-timeout*))
  "Park CARD's worker after input: cancel queued presents, ack; true on success.

A failed pause is reported to the caller, which takes the fallback rather than
letting libseat take a card whose worker is still committing (D348)."
  (when (or (null card) (kms-card-fallback-p card))
    (return-from kms-card-pause t))
  (handler-case
      (let ((value (kms-card-request card :pause nil :timeout timeout)))
        (setf (kms-card-suspended-p card) t)
        (when value t))
    (error (condition)
      (srv:log-message :warn "kms ~A: pause failed: ~A" (kms-card-name card) condition)
      (kms-card-fallback card :reason condition)
      nil)))

(defun kms-card-resume (card &key fd path attributes (descriptor-revoked t)
                                      (timeout *kms-pause-timeout*))
  "Resume CARD's worker, adopting the seat's new descriptor when given."
  (when (or (null card) (kms-card-fallback-p card))
    (return-from kms-card-resume nil))
  (handler-case
      (let ((result (kms-card-request card :resume
                                      (list :fd fd :path path :attributes attributes
                                            :descriptor-revoked descriptor-revoked)
                                      :timeout timeout)))
        (when (and result (listp result) (getf result :fd))
          (let ((proxy (kms-card-proxy-device card)))
            (setf (kms-card-fd card) (getf result :fd))
            (when proxy
              (setf (drm-device-fd proxy) (getf result :fd)
                    (kms-proxy-open-p proxy) t
                    (drm-device-master-p proxy) (getf result :master-p))
              (setf (slot-value proxy 'driver-name) (or (getf result :driver-name) "")
                    (slot-value proxy 'version-major) (or (getf result :version-major) 0)
                    (slot-value proxy 'version-minor) (or (getf result :version-minor) 0)
                    (slot-value proxy 'version-patchlevel)
                    (or (getf result :version-patchlevel) 0)
                    (slot-value proxy 'capabilities)
                    (copy-list (or (getf result :capabilities) '())))
              ;; The descriptor changed under the proxy: properties and planes
              ;; from the previous activation are stale, and so is the remembered
              ;; answer to "does this driver do atomic commits?" -- DRM_CLIENT_CAP_ATOMIC
              ;; is per-file and the worker's new descriptor starts with atomic and
              ;; universal-planes caps off.  Leaving the proxy's cache at T skipped
              ;; the client-cap call, and the kernel then omitted the connector's
              ;; CRTC_ID property, so the resumed screen opened on the legacy path
              ;; with no cursor plane (found on hardware by the soak walk, D353).
              (drm-forget-properties proxy)
              (setf (drm-device-atomic-p proxy) :unknown))))
        (setf (kms-card-suspended-p card) nil)
        t)
    (error (condition)
      (srv:log-message :warn "kms ~A: resume failed: ~A" (kms-card-name card) condition)
      (kms-card-fallback card :reason condition)
      nil)))

(defun kms-card-fallback (card &key reason (log-level :error))
  "Take this card back onto the main thread after a worker death or failed pause.

Queued frames are completed as cancelled, the worker is joined bounded, and a
direct DRM-DEVICE is put in KMS-CARD-DIRECT-DEVICE from the descriptor the worker
left open.  A hook lets a VT output swap its scanout over and hide the hardware
cursor so the scene paints it; the single-thread presenter then continues (D348).
LOG-LEVEL controls the one line; a configuration that deliberately asks for the
single-thread path uses :INFO instead of an error (D351)."
  (unless (kms-card-fallback-p card)
    (setf (kms-card-fallback-p card) t)
    (when log-level
      (srv:log-message log-level
                       "kms ~A: falling back to the single-thread presenter~@[: ~A~]"
                       (kms-card-name card) reason))
    ;; Cancel every outstanding completion on main so a frame waiting on a flip
    ;; is not left holding its buffer or its presentation callbacks.
    (let ((callbacks (kms-copy-hash-table (kms-card-callbacks card)))
          (waiters (kms-copy-hash-table (kms-card-waitable card))))
      (maphash (lambda (id callback)
                 (remhash id (kms-card-callbacks card))
                 (let ((buffer (gethash id (kms-card-pending-buffers card))))
                   (when buffer
                     (remhash id (kms-card-pending-buffers card))
                     (release-kms-buffer card buffer)))
                 (let ((cancelled (make-kms-completion
                                   :request-id id :kind :present :status :cancelled
                                   :operation :fallback
                                   :message "the KMS worker fell back"
                                   :value (list :cancelled t))))
                   (when (gethash id waiters)
                     (remhash id (kms-card-waitable card))
                     (setf (gethash id (kms-card-replies card)) cancelled))
                   (handler-case (funcall callback cancelled)
                     (error (condition)
                       (thread:log-worker-message
                        :error "kms ~A: fallback callback failed: ~A"
                        (kms-card-name card) condition)))))
               callbacks)
      (maphash (lambda (id value)
                 (declare (ignore value))
                 (setf (gethash id (kms-card-replies card))
                       (make-kms-completion :request-id id :kind :cancelled
                                            :status :cancelled
                                            :operation :fallback
                                            :message "the KMS worker fell back")))
               waiters))
    ;; Join the dead worker bounded; a wedged worker stays joinable per D346.
    (let ((entry (kms-card-entry card)))
      (when entry
        (ignore-errors
          (thread:mailbox-enqueue (kms-card-inbox card)
                                  (make-kms-request :request-id 0 :kind :close
                                                    :payload '(:descriptor-revoked t))))
        (when (thread:join-thread entry :timeout 1.0)
          (thread:unregister-thread entry))
        (setf (kms-card-entry card) nil)))
    ;; Rebuild a direct device on main.  For a test device handed to the worker
    ;; the same object is reused now that its owner thread has stopped; for a
    ;; real card the descriptor the worker did not close is adopted on main.
    (let ((direct nil))
      (cond
        ((kms-card-preset-device card)
         (setf direct (kms-card-preset-device card))
         (setf (drm-device-owner-thread direct) nil))
        ((and (integerp (kms-card-fd card))
              (>= (kms-card-fd card) 0)
              (wayland.ffi:fd-open-p (kms-card-fd card)))
         (handler-case
             (setf direct
                   (adopt-drm-device (kms-card-fd card)
                                     (or (kms-card-path card) "seat")
                                     :attributes (kms-card-attributes card)))
           (error (condition)
             (srv:log-message :warn "kms ~A: no direct device to fall back to: ~A"
                              (kms-card-name card) condition)))))
      (setf (kms-card-direct-device card) direct)
      (let ((proxy (kms-card-proxy-device card)))
        (when proxy
          (setf (kms-proxy-open-p proxy) nil)))
      (let ((hook (kms-card-fallback-hook card)))
        (when hook
          (handler-case (funcall hook card direct reason)
            (error (condition)
              (thread:log-worker-message
               :warn "kms ~A: fallback hook failed: ~A"
               (kms-card-name card) condition))))))
    (unless (kms-card-closed-p card)
      (ignore-errors (thread:close-mailbox (kms-card-inbox card)))
      (ignore-errors (thread:close-mailbox (kms-card-outbox card)))
      (setf (kms-card-closed-p card) t)))
  card)

(defun stop-kms-card (card &key (timeout *kms-pause-timeout*))
  "Stop CARD's worker cleanly, restoring nothing itself; caller closed the screen."
  (when card
    (cond
      ((kms-card-closed-p card)
       (unregister-kms-card card))
      ((kms-card-fallback-p card)
       (kill-kms-card card))
      (t
       (when (kms-card-source card)
         (ignore-errors
           (wayland.reactor:remove-source (kms-card-reactor card)
                                          (kms-card-source card)))
         (setf (kms-card-source card) nil))
       (let ((id (kms-card-send card :close
                                (list :descriptor-revoked nil)
                                :waitable t :timeout timeout)))
         (kms-card-wait-request card id :timeout timeout))
       (let ((entry (kms-card-entry card)))
         (when entry
           (when (thread:join-thread entry :timeout timeout)
             (thread:unregister-thread entry))
           (setf (kms-card-entry card) nil)))
       (kms-card-drain card)
       (setf (kms-card-closed-p card) t)
       (ignore-errors (thread:close-mailbox (kms-card-inbox card)))
       (ignore-errors (thread:close-mailbox (kms-card-outbox card)))
       (unregister-kms-card card))))
  card)

(defun add-kms-card-source (card reactor &key on-completion)
  "Register CARD's outbox wake descriptor with REACTOR; return the source.

The callback drains completions, invokes ON-COMPLETION for each completion after
the card's bookkeeping and registered callback have run, and runs before timers
and idles in the main cycle.  A card already closed or in fallback has no source."
  (when (or (null card) (kms-card-fallback-p card) (kms-card-closed-p card))
    (return-from add-kms-card-source nil))
  (let* ((outbox (kms-card-outbox card))
         (wake-fd (thread:mailbox-wake-fd outbox)))
    (setf (kms-card-reactor card) reactor)
    (setf (kms-card-source card)
          (wayland.reactor:add-source
           reactor wake-fd
           :name (format nil "kms-~A" (kms-card-name card))
           :on-readable
           (lambda (source events)
             (declare (ignore source events))
             (wayland.ffi:read-event-fd wake-fd)
             (dolist (item (thread:mailbox-drain outbox))
               (if (typep item 'kms-completion)
                   (progn
                     (kms-card-process-item card item)
                     (when on-completion (funcall on-completion item)))
                   (kms-card-process-item card item))))))
    (kms-card-source card)))

;;; ---------------------------------------------------------------------------
;;; Asynchronous presentation, cursor publication and buffer references
;;; ---------------------------------------------------------------------------

(defun kms-submit-present (card &key crtc-id plane-id atomic-p framebuffer-id
                                   buffer-index user-data async-p direct-p
                                   (timeout-ms 1000) buffer callback tag
                                   damage frame-change)
  "Queue one immutable present request on CARD and return its request id.

The completion arrives on the main thread as a KMS-COMPLETION of kind :present:
:ok carries the kernel event and latency, :error carries the card's errno,
:timeout means the vblank did not arrive and :cancelled means a pause or
fallback cancelled the frame.  BUFFER is retained until that completion."
  (let* ((payload (list :crtc-id crtc-id :plane-id plane-id
                        :atomic-p (and atomic-p t)
                        :framebuffer-id framebuffer-id
                        :buffer-index buffer-index :user-data user-data
                        :async-p (and async-p t) :direct-p (and direct-p t)
                        :timeout-ms timeout-ms :tag tag
                        :damage damage :frame-change frame-change))
         (id (kms-card-send card :present payload :callback callback
                            :waitable t :buffer buffer)))
    id))

(defun kms-card-inject-event (card event)
  "Test seam: feed one parsed DRM EVENT to CARD's worker as if the kernel sent it.

Used by the recording-backend tests to control the exact interleaving of a flip
completion with cursor moves, image changes and pause (D348)."
  (kms-card-request card :test-event (list :event (copy-tree event))))

(defun kms-card-test-status (card)
  "Return the worker's plain diagnostic plist; blocks until the worker answers."
  (kms-card-request card :test-status nil))

(defun publish-kms-cursor-snapshot (card snapshot)
  "Publish SNAPSHOT to CARD's worker as one immutable message; return CARD.

The snapshot is copied fixed before publication; it wakes the worker directly and
does not wait for a reply.  AUTHORITY :main also carries the absolute pointer
position so the plane jumps to it rather than interpolating from input."
  (setf (kms-card-cursor-snapshot card) snapshot
        (kms-card-cursor-authority card)
        (kms-cursor-snapshot-authority snapshot))
  (when (and card (not (kms-card-fallback-p card)) (not (kms-card-closed-p card)))
    (kms-card-send card :cursor-snapshot (list :snapshot snapshot)
                   :coalesce-key (list :cursor-snapshot
                                       (kms-cursor-snapshot-output-id snapshot))))
  card)

(defun set-kms-cursor-authority (card authority &optional snapshot)
  "Switch CARD's cursor authority to :INPUT or :MAIN and publish SNAPSHOT.

Any grab, constraint, lock, warp, cursor-image change or output change calls this
with :MAIN and the absolute position; the input thread's direct path is off until
main publishes :INPUT again (D348)."
  (check-type authority (member :input :main))
  (setf (kms-card-cursor-authority card) authority)
  (when snapshot
    (setf (kms-cursor-snapshot-authority snapshot) authority)
    (publish-kms-cursor-snapshot card snapshot))
  card)

(defun submit-kms-cursor-position (card position &key from-input)
  "Send one clamped / absolute pointer POSITION to CARD's worker.

POSITION is a KMS-CURSOR-POSITION.  FROM-INPUT true marks the input thread's direct
path, which the worker ignores when authority is :main.  Coalesced latest-wins per
output so a motion burst costs one plane move."
  (when (and card (not (kms-card-fallback-p card)) (not (kms-card-closed-p card)))
    (kms-card-send card
                   (if from-input :cursor-move :cursor-position)
                   (list :position position :from-input (and from-input t))
                   :coalesce-key (list :cursor (kms-cursor-position-output-id position))
                   :timeout 0.05))
  position)

(defun kms-card-statistics (card)
  "Diagnostic plist for CARD: worker liveness, mailbox high-water marks,
coalesced/dropped counts, event-to-apply, flip-queue and cursor-plane latencies,
worker-side queue depths, buffer references and fallback state."
  (let* ((inbox (kms-card-inbox card))
         (outbox (kms-card-outbox card))
         (entry (kms-card-entry card))
         (plist (copy-list (kms-card-stat-values card))))
    (dolist (key '(:motion-to-cursor-plane-latency :max-motion-to-cursor-plane-latency
                   :flip-queue-depth :flip-queue-high-water))
      (let ((value (getf (kms-metrics-plist (kms-card-metrics card)) key)))
        (when value (setf (getf plist key) value))))
    (setf (getf plist :mailbox-depth) (thread:mailbox-depth inbox)
          (getf plist :mailbox-high-water) (thread:mailbox-high-water inbox)
          (getf plist :coalesced) (thread:mailbox-coalesced-count inbox)
          (getf plist :dropped) (thread:mailbox-dropped-count inbox)
          (getf plist :outbox-depth) (thread:mailbox-depth outbox)
          (getf plist :outbox-high-water) (thread:mailbox-high-water outbox)
          (getf plist :outbox-coalesced) (thread:mailbox-coalesced-count outbox)
          (getf plist :outbox-dropped) (thread:mailbox-dropped-count outbox)
          (getf plist :inbox) (thread:mailbox-statistics inbox)
          (getf plist :outbox) (thread:mailbox-statistics outbox)
          (getf plist :worker) (and entry (thread:thread-entry-name entry))
          (getf plist :worker-alive-p) (and entry (thread:thread-entry-alive-p entry))
          (getf plist :worker-liveness) (and entry (thread:thread-liveness entry))
          (getf plist :worker-failure)
          (let ((failure (and entry (thread:thread-entry-failure entry))))
            (and failure (thread:condition-snapshot-message failure)))
          (getf plist :buffer-references)
          (let ((total 0))
            (maphash (lambda (key entry)
                       (declare (ignore key))
                       (incf total (kms-buffer-ref-count entry)))
                     (kms-card-buffer-refs card))
            total)
          (getf plist :fallback) (kms-card-fallback-p card))
    plist))
