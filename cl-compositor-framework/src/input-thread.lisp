;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The threaded input worker, its immutable batches and the libseat broker
;;;; (D347, docs/threading-plan.md §1).
;;;;
;;;; The input thread owns libinput: its context, descriptor, device discoveries
;;;; and raw event decoding.  It copies every field out of a libinput event before
;;;; libinput_event_destroy, accumulates pointer motion against an immutable output
;;;; geometry snapshot, and publishes immutable event batches to the main thread.
;;;; Main keeps policy, protocol serials, the sink and the authoritative pointer;
;;;; it drains batches before timers and idles and calls the same APPLY-RAW-EVENT /
;;;; DELIVER seam the single-thread path uses.
;;;;
;;;; libseat stays on main.  When libinput asks the worker to open or close a
;;;; device, the worker posts a broker request and waits for the reply; main
;;;; services it through cf.session and returns the descriptor or -errno.  The
;;;; worker never touches the session or the compositor, and a pause, resume,
;;;; close or main-stall wait never deadlocks because main keeps answering broker
;;;; requests while it waits for the worker's acknowledgement.

(in-package #:cl-user)

(in-package #:cf.backend.libinput)

;;; ---------------------------------------------------------------------------
;;; Snapshot/message structures
;;; ---------------------------------------------------------------------------

(defstruct (input-event-batch
            (:constructor %make-input-event-batch)
            (:conc-name input-event-batch-)
            (:copier nil))
  "A fixed batch of immutable input snapshots published by the input thread.

EVENTS is a simple vector of preallocated INPUT-EVENT-SNAPSHOT slots; only the
first COUNT entries are live.  The worker owns the batch while filling it and
main owns it after the mailbox transfer; when main finishes applying the batch it
returns it to the shared pool, where the worker refills the same slots (D347)."
  (sequence 0 :type integer)
  (monotonic-time 0d0 :type double-float)
  (events nil)
  (count 0 :type fixnum)
  (capacity 0 :type fixnum)
  (ignored 0 :type fixnum)
  (coalesced 0 :type fixnum))

(defstruct (input-batch-pool
            (:constructor %make-input-batch-pool)
            (:conc-name input-batch-pool-)
            (:copier nil))
  "A lock-protected fixed stack of preallocated event batches (D347)."
  lock
  entries
  (count 0 :type fixnum)
  (capacity 0 :type fixnum))

(defparameter *input-batch-capacity* 64
  "Events one preallocated batch holds; a full batch is flushed early.")

(defparameter *input-batch-pool-size* 8
  "How many batches the shared free stack keeps for zero-allocation reuse.")

(defparameter *input-broker-timeout-default* 5.0
  "Default seconds an input worker waits for a libseat broker reply.")

(defparameter *input-request-timeout* 5.0
  "Default seconds main waits for an input command acknowledgement.")

(defstruct (input-command
            (:constructor make-input-command)
            (:conc-name input-command-)
            (:copier nil))
  "One main-to-input immutable command.

KIND is :START, :SUSPEND, :RESUME, :CLOSE, :SETTINGS, :GEOMETRY, :ADD-DEVICE,
:SCRIPT, :FLUSH, :STATUS or a test broker command.  PAYLOAD is a freshly copied
plist or vector fixed before publication; REQUEST-ID matches the INPUT-RESULT."
  kind
  request-id
  payload)

(defstruct (input-result
            (:constructor make-input-result)
            (:conc-name input-result-)
            (:copier nil))
  "The input worker's completion or error for one command (D347)."
  request-id
  kind
  (status :ok)
  (value nil)
  (message "" :type string))

(defstruct (input-broker-request
            (:constructor make-input-broker-request)
            (:conc-name input-broker-request-)
            (:copier nil))
  "An open/close request the input worker sends to main's libseat broker (D347)."
  request-id
  operation
  (path "" :type string)
  (flags 0 :type integer)
  (fd -1 :type integer)
  (deadline 0d0 :type double-float))

(defstruct (input-broker-reply
            (:constructor make-input-broker-reply)
            (:conc-name input-broker-reply-)
            (:copier nil))
  "Main's answer to an INPUT-BROKER-REQUEST: a descriptor or -errno."
  request-id
  (value 0 :type integer))

;;; ---------------------------------------------------------------------------
;;; Polling helper for the worker loop
;;; ---------------------------------------------------------------------------

(cffi:defcstruct (input-worker-pollfd :conc-name input-worker-pollfd-)
  (fd :int)
  (events :short)
  (revents :short))

(cffi:defcfun ("poll" %input-worker-poll) :int
  (fds :pointer) (count :unsigned-long) (timeout :int))

(defconstant +input-poll-in+ #x1)
(defconstant +input-poll-err+ #x8)
(defconstant +input-poll-hup+ #x10)
(defconstant +input-poll-nval+ #x20)
(defconstant +input-etimedout+ 110)

(defparameter *input-worker-poll-timeout-ms* 100
  "How long the input worker may sleep in poll before touching its heartbeat.

A blocking poll left an idle worker without a liveness beat, which the stall
guard would read as a frozen worker; a finite timeout keeps the beat fresh at
almost no cost (D350).")

(defun input-worker-poll (inbox-fd context-fd
                          &key (timeout-ms *input-worker-poll-timeout-ms*))
  "Wait for INBOX-FD or CONTEXT-FD to become readable.

CONTEXT-FD may be -1 while the worker is suspended or has no context.  Returns
(values inbox-readable-p context-readable-p).  A signalled poll is retried."
  (cffi:with-foreign-object (fds '(:struct input-worker-pollfd) 2)
    (let ((first (cffi:mem-aptr fds '(:struct input-worker-pollfd) 0))
          (second (cffi:mem-aptr fds '(:struct input-worker-pollfd) 1))
          (count 1))
      (setf (input-worker-pollfd-fd first) inbox-fd
            (input-worker-pollfd-events first) +input-poll-in+
            (input-worker-pollfd-revents first) 0)
      (when (>= context-fd 0)
        (setf (input-worker-pollfd-fd second) context-fd
              (input-worker-pollfd-events second) +input-poll-in+
              (input-worker-pollfd-revents second) 0)
        (setf count 2))
      (loop
        (let ((result (%input-worker-poll fds count timeout-ms)))
          (cond
            ((>= result 0)
             (flet ((ready (pointer)
                      (let ((revents (input-worker-pollfd-revents pointer)))
                        (not (zerop (logand revents
                                            (logior +input-poll-in+ +input-poll-err+
                                                    +input-poll-hup+ +input-poll-nval+)))))))
               (return (values (ready first)
                               (and (= count 2) (ready second))))))
            ((= (ffi:errno) ffi:+eintr+))
            (t (error 'input-error :operation "poll"
                                   :detail (ffi:errno)))))))))

;;; ---------------------------------------------------------------------------
;;; The worker object
;;; ---------------------------------------------------------------------------

(defclass input-worker ()
  ((id :initarg :id :reader input-worker-id)
   (context :initform (cffi:null-pointer) :accessor input-worker-context)
   (udev :initform (cffi:null-pointer) :accessor input-worker-udev)
   (interface :initform (cffi:null-pointer) :accessor input-worker-interface)
   (devices :initform (make-hash-table :test #'equal)
            :reader input-worker-devices)
   (device-pointers :initform (make-hash-table :test #'equal)
                    :reader input-worker-device-pointers)
   (width :initform 0 :accessor input-worker-width)
   (height :initform 0 :accessor input-worker-height)
   (pointer-x :initform 0 :accessor input-worker-pointer-x)
   (pointer-y :initform 0 :accessor input-worker-pointer-y)
   (settings :initform nil :accessor input-worker-settings)
   (suspended-p :initform nil :accessor input-worker-suspended-p)
   (inbox :initarg :inbox :reader input-worker-inbox)
   (outbox :initarg :outbox :reader input-worker-outbox)
   (reply-mailbox :initarg :reply-mailbox :reader input-worker-reply-mailbox)
   (broker-timeout :initarg :broker-timeout :initform *input-broker-timeout-default*
                   :accessor input-worker-broker-timeout)
   (pool :initarg :pool :reader input-worker-pool)
   (current-batch :initform nil :accessor input-worker-current-batch)
   (motion-slots :initform (make-hash-table :test #'equal)
                 :reader input-worker-motion-slots)
   (stream-sequences :initform (make-hash-table :test #'equal)
                     :reader input-worker-stream-sequences)
   (batch-sequence :initform 0 :accessor input-worker-batch-sequence)
   (broker-request-id :initform 0 :accessor input-worker-broker-request-id)
   (scratch :initform (make-raw-event) :reader input-worker-scratch)
   ;; The monotonic timestamp for the current poll/dispatch iteration.  Reading
   ;; the clock once per iteration instead of once per motion event keeps the
   ;; 1000 Hz publication path free of a per-event boxed double allocation.
   (now :initform 0d0 :accessor input-worker-now)
   (ignored-pending :initform 0 :accessor input-worker-ignored-pending)
   (closed-p :initform nil :accessor input-worker-closed-p)
   (entry :initform nil :accessor input-worker-entry)
   (dispatched :initform 0 :accessor input-worker-dispatched)
   ;; Input-thread cursor routes to KMS workers (D348).  NIL in the ordinary
   ;; worker and headless tests, which keeps the warm motion path zero-cons.
   (cursor-routes :initform nil :accessor input-worker-cursor-routes)))

(defmethod event-source-width ((worker input-worker))
  (input-worker-width worker))
(defmethod event-source-height ((worker input-worker))
  (input-worker-height worker))
(defmethod event-source-devices ((worker input-worker))
  (input-worker-devices worker))
(defmethod event-source-device-snapshot-p ((worker input-worker))
  (declare (ignore worker))
  t)

;;; ---------------------------------------------------------------------------
;;; Preallocated batches and the shared free stack
;;; ---------------------------------------------------------------------------

(defun create-input-event-batch (capacity)
  "Allocate one batch with CAPACITY preallocated event slots."
  (let* ((events (make-array capacity)))
    (dotimes (index capacity)
      (setf (aref events index) (make-raw-event)))
    (%make-input-event-batch :events events :capacity capacity)))

(defun make-input-batch-pool (&key (size *input-batch-pool-size*)
                                   (capacity *input-batch-capacity*))
  "Allocate a fixed pool of SIZE batches, each holding CAPACITY event slots."
  (let* ((entries (make-array (max 1 size)))
         (pool (%make-input-batch-pool
                :lock (bordeaux-threads:make-lock "input batch pool")
                :entries entries
                :capacity (max 1 size))))
    (dotimes (index (length entries))
      (setf (aref entries index) (create-input-event-batch capacity)))
    (setf (input-batch-pool-count pool) (length entries))
    pool))

(defun acquire-input-batch (pool)
  "Pop one free batch from POOL, or NIL when the stack is empty."
  (bordeaux-threads:with-lock-held ((input-batch-pool-lock pool))
    (let ((count (input-batch-pool-count pool)))
      (when (plusp count)
        (let ((batch (aref (input-batch-pool-entries pool) (decf count))))
          (setf (input-batch-pool-count pool) count
                (aref (input-batch-pool-entries pool) count) nil)
          (setf (input-event-batch-count batch) 0
                (input-event-batch-ignored batch) 0
                (input-event-batch-coalesced batch) 0)
          batch)))))

(defun release-input-batch (pool batch)
  "Return BATCH to POOL for the worker to refill, or drop it when the stack is full."
  (when (and pool batch)
    (bordeaux-threads:with-lock-held ((input-batch-pool-lock pool))
      (let ((count (input-batch-pool-count pool)))
        (when (< count (input-batch-pool-capacity pool))
          (setf (aref (input-batch-pool-entries pool) count) batch
                (input-batch-pool-count pool) (1+ count))))))
  batch)

;;; ---------------------------------------------------------------------------
;;; Copying events without allocating
;;; ---------------------------------------------------------------------------

(defun copy-raw-event-into (destination source)
  "Copy every field of SOURCE into DESTINATION and return DESTINATION.

Used to move a decoded event from the worker's scratch slot into a batch slot or
when the test seam scripts an already-decoded event.  No new conses or structs
are made: the slot is preallocated for the hot path (D347)."
  (setf (raw-event-type destination) (raw-event-type source)
        (raw-event-kind destination) (raw-event-kind source)
        (raw-event-sequence destination) (raw-event-sequence source)
        (raw-event-stream destination) (raw-event-stream source)
        (raw-event-monotonic-time destination) (raw-event-monotonic-time source)
        (raw-event-coalesced destination) (raw-event-coalesced source)
        (raw-event-position-x destination) (raw-event-position-x source)
        (raw-event-position-y destination) (raw-event-position-y source)
        (raw-event-position-resolved-p destination)
        (raw-event-position-resolved-p source)
        (raw-event-device-configured-p destination)
        (raw-event-device-configured-p source)
        (raw-event-key destination) (raw-event-key source)
        (raw-event-key-state destination) (raw-event-key-state source)
        (raw-event-touch-id destination) (raw-event-touch-id source)
        (raw-event-fingers destination) (raw-event-fingers source)
        (raw-event-time destination) (raw-event-time source)
        (raw-event-cancelled destination) (raw-event-cancelled source)
        (raw-event-scale destination) (raw-event-scale source)
        (raw-event-rotation destination) (raw-event-rotation source)
        (raw-event-dx destination) (raw-event-dx source)
        (raw-event-dy destination) (raw-event-dy source)
        (raw-event-dx-unaccel destination) (raw-event-dx-unaccel source)
        (raw-event-dy-unaccel destination) (raw-event-dy-unaccel source)
        (raw-event-absolute-x destination) (raw-event-absolute-x source)
        (raw-event-absolute-y destination) (raw-event-absolute-y source)
        (raw-event-button destination) (raw-event-button source)
        (raw-event-button-state destination) (raw-event-button-state source)
        (raw-event-axis destination) (raw-event-axis source)
        (raw-event-value destination) (raw-event-value source)
        (raw-event-device destination) (raw-event-device source)
        (raw-event-tool destination) (raw-event-tool source)
        (raw-event-changed destination) (raw-event-changed source)
        (raw-event-proximity destination) (raw-event-proximity source)
        (raw-event-tip destination) (raw-event-tip source)
        (raw-event-tool-button destination) (raw-event-tool-button source)
        (raw-event-tool-button-state destination) (raw-event-tool-button-state source)
        (raw-event-pressure destination) (raw-event-pressure source)
        (raw-event-distance destination) (raw-event-distance source)
        (raw-event-tilt-x destination) (raw-event-tilt-x source)
        (raw-event-tilt-y destination) (raw-event-tilt-y source)
        (raw-event-slider destination) (raw-event-slider source)
        (raw-event-wheel-degrees destination) (raw-event-wheel-degrees source)
        (raw-event-wheel-clicks destination) (raw-event-wheel-clicks source)
        (raw-event-pad-button destination) (raw-event-pad-button source)
        (raw-event-pad-button-state destination) (raw-event-pad-button-state source)
        (raw-event-ring-number destination) (raw-event-ring-number source)
        (raw-event-ring-position destination) (raw-event-ring-position source)
        (raw-event-ring-source destination) (raw-event-ring-source source)
        (raw-event-strip-number destination) (raw-event-strip-number source)
        (raw-event-strip-position destination) (raw-event-strip-position source)
        (raw-event-strip-source destination) (raw-event-strip-source source)
        (raw-event-pad-key destination) (raw-event-pad-key source)
        (raw-event-pad-key-state destination) (raw-event-pad-key-state source)
        (raw-event-dial-number destination) (raw-event-dial-number source)
        (raw-event-dial-delta destination) (raw-event-dial-delta source)
        (raw-event-pad-mode destination) (raw-event-pad-mode source)
        (raw-event-pad-mode-group destination) (raw-event-pad-mode-group source))
  destination)

(defun copy-raw-event (source)
  "A fresh INPUT-EVENT-SNAPSHOT with the fields of SOURCE, for the test seam."
  (copy-raw-event-into (make-raw-event) source))

;;; ---------------------------------------------------------------------------
;;; Worker device pointers and configuration
;;; ---------------------------------------------------------------------------

(defun worker-note-device-pointer (worker sysname device)
  "Keep a worker-owned reference to DEVICE under SYSNAME."
  (let ((previous (gethash sysname (input-worker-device-pointers worker))))
    (cond
      ((and previous (cffi:pointer-eq previous device)) previous)
      (t
       (when previous (%device-unref previous))
       (%device-ref device)
       (setf (gethash sysname (input-worker-device-pointers worker)) device)))))

(defun worker-forget-device-pointer (worker sysname)
  "Give back the worker's reference to the device called SYSNAME."
  (multiple-value-bind (device present-p)
      (gethash sysname (input-worker-device-pointers worker))
    (when present-p
      (remhash sysname (input-worker-device-pointers worker))
      (%device-unref device))))

(defun worker-release-device-pointers (worker)
  "Give back every device reference WORKER holds before freeing its context."
  (maphash (lambda (sysname device)
             (declare (ignore sysname))
             (%device-unref device))
           (input-worker-device-pointers worker))
  (clrhash (input-worker-device-pointers worker)))

(defun worker-device-plist (info)
  "INFO as a plist, converting an INPUT-DEVICE-SNAPSHOT when necessary."
  (cond ((null info) nil)
        ((input-device-snapshot-p info) (input-device-snapshot-to-plist info))
        (t info)))

(defun worker-apply-settings-to-devices (worker settings)
  "Write SETTINGS to every device pointer WORKER holds and return how many."
  (let ((applied 0))
    (maphash (lambda (sysname device)
               (let* ((cached (gethash sysname (input-worker-devices worker)))
                      (info (or (and cached (worker-device-plist cached))
                                (list :sysname sysname :name "" :caps '())))
                      (effective (effective-device-settings info settings)))
                 (apply-device-pointer-settings device (device-pointer-caps device)
                                                effective)
                 (incf applied)))
             (input-worker-device-pointers worker))
    applied))

;;; ---------------------------------------------------------------------------
;;; Worker-side stream sequences, timestamps and pointer accumulation
;;; ---------------------------------------------------------------------------

(defun worker-stream-key (raw)
  "The coalescing/sequence key for RAW: its device sysname or its event family."
  (let ((device (raw-event-device raw)))
    (cond
      ((input-device-snapshot-p device)
       (let ((sysname (input-device-snapshot-sysname device)))
         (if (plusp (length sysname)) sysname (raw-event-kind raw))))
      ((listp device)
       (let ((sysname (getf device :sysname)))
         (if (and (stringp sysname) (plusp (length sysname)))
             sysname
             (or (raw-event-kind raw) :input))))
      (t (or (raw-event-kind raw) :input)))))

(defun worker-next-sequence (worker stream)
  "Return the next per-stream sequence number for STREAM."
  (let ((next (1+ (gethash stream (input-worker-stream-sequences worker) 0))))
    (setf (gethash stream (input-worker-stream-sequences worker)) next)
    next))

(defun worker-tag-event (worker raw now)
  "Give RAW its stream, sequence, timestamps and coalesced count."
  (declare (optimize (speed 2) (safety 1)))
  (let* ((stream (worker-stream-key raw))
         (sequence (worker-next-sequence worker stream))
         (time (the double-float now)))
    (declare (type double-float time))
    (setf (raw-event-stream raw) stream
          (raw-event-sequence raw) sequence
          (raw-event-monotonic-time raw) time
          (raw-event-coalesced raw) 1)
    sequence))

(defun worker-accumulate-motion (worker raw)
  "Accumulate RAW's delta into WORKER's pointer, clamped to its geometry snapshot."
  (locally (declare (optimize (speed 2) (safety 1)))
    (let* ((dx (raw-event-dx raw))
           (dy (raw-event-dy raw))
           (x-sum (+ (input-worker-pointer-x worker) dx))
           (y-sum (+ (input-worker-pointer-y worker) dy))
           (x-limit (input-worker-width worker))
           (y-limit (input-worker-height worker))
           (x (if (plusp x-limit)
                  (max 0 (min (round (the double-float x-sum)) (1- x-limit)))
                  0))
           (y (if (plusp y-limit)
                  (max 0 (min (round (the double-float y-sum)) (1- y-limit)))
                  0)))
      (declare (type double-float dx dy x-sum y-sum))
      (setf (input-worker-pointer-x worker) x
            (input-worker-pointer-y worker) y
            (raw-event-position-x raw) x
            (raw-event-position-y raw) y
            (raw-event-position-resolved-p raw) t)))
  raw)

(defun worker-resolve-absolute (worker raw)
  "Resolve RAW's absolute pointer position against WORKER's geometry snapshot."
  (locally (declare (optimize (speed 2) (safety 1)))
    (let* ((absolute-x (raw-event-absolute-x raw))
           (absolute-y (raw-event-absolute-y raw))
           (x-limit (input-worker-width worker))
           (y-limit (input-worker-height worker))
           (x (if (plusp x-limit)
                  (max 0 (min (round (the double-float absolute-x)) (1- x-limit)))
                  0))
           (y (if (plusp y-limit)
                  (max 0 (min (round (the double-float absolute-y)) (1- y-limit)))
                  0)))
      (declare (type double-float absolute-x absolute-y))
      (setf (input-worker-pointer-x worker) x
            (input-worker-pointer-y worker) y
            (raw-event-position-x raw) x
            (raw-event-position-y raw) y
            (raw-event-position-resolved-p raw) t)))
  raw)

;;; ---------------------------------------------------------------------------
;;; Publishing batches; motion coalescing
;;; ---------------------------------------------------------------------------

(defun worker-flush-batch (worker)
  "Hand WORKER's current batch to main and start a fresh one when needed.

A new non-motion event is never coalesced; a motion may replace the pending
motion in the current batch for the same stream until a barrier (key, button,
touch, tablet or device event) clears the coalescing slots.  The batch is
published through the bounded outbox mailbox with an eventfd wake."
  (let ((batch (input-worker-current-batch worker)))
    (when (and batch (plusp (input-event-batch-count batch))
               (not (input-worker-closed-p worker)))
      (incf (input-worker-batch-sequence worker))
      (setf (input-event-batch-sequence batch) (input-worker-batch-sequence worker)
            (input-event-batch-monotonic-time batch)
            (ffi:monotonic-seconds)
            (input-event-batch-ignored batch) (input-worker-ignored-pending worker)
            (input-worker-ignored-pending worker) 0)
      (let ((status (thread:mailbox-enqueue-wait (input-worker-outbox worker) batch)))
        (when (eq status :closed)
          (setf (input-worker-closed-p worker) t))))
    (setf (input-worker-current-batch worker) nil)
    (clrhash (input-worker-motion-slots worker))
    (unless (input-worker-closed-p worker)
      (let ((fresh (acquire-input-batch (input-worker-pool worker))))
        (when fresh
          (setf (input-event-batch-ignored fresh) 0
                (input-event-batch-coalesced fresh) 0
                (input-event-batch-count fresh) 0)
          (setf (input-worker-current-batch worker) fresh))))
    batch))

(defun worker-current-batch-for-append (worker)
  "Return a current batch with room, flushing a full one first."
  (let ((batch (input-worker-current-batch worker)))
    (when (or (null batch)
              (>= (input-event-batch-count batch)
                  (input-event-batch-capacity batch)))
      (when batch
        (worker-flush-batch worker))
      (setf batch (input-worker-current-batch worker)))
    (when (null batch)
      ;; The pool is exhausted because main is behind: allocate a fallback batch
      ;; rather than dropping a key/button.  The common path stays allocation-free.
      (setf batch (create-input-event-batch *input-batch-capacity*))
      (setf (input-worker-current-batch worker) batch))
    batch))

(defun worker-coalesce-motion (worker batch index raw)
  "Replace the pending motion at INDEX in BATCH with RAW's latest state."
  (declare (ignore worker))
  (locally (declare (optimize (speed 2) (safety 1)))
    (let ((slot (aref (input-event-batch-events batch) index))
          (dx (raw-event-dx raw))
          (dy (raw-event-dy raw))
          (dx-unaccel (raw-event-dx-unaccel raw))
          (dy-unaccel (raw-event-dy-unaccel raw))
          (time (raw-event-monotonic-time raw)))
      (declare (type double-float dx dy dx-unaccel dy-unaccel time))
      (setf (raw-event-position-x slot) (raw-event-position-x raw)
            (raw-event-position-y slot) (raw-event-position-y raw)
            (raw-event-position-resolved-p slot) t
            (raw-event-dx slot) dx
            (raw-event-dy slot) dy
            (raw-event-dx-unaccel slot) dx-unaccel
            (raw-event-dy-unaccel slot) dy-unaccel
            (raw-event-sequence slot) (raw-event-sequence raw)
            (raw-event-monotonic-time slot) time
            (raw-event-coalesced slot)
            (1+ (raw-event-coalesced slot)))
      (incf (input-event-batch-coalesced batch))))
  raw)

(defun worker-publish-raw (worker raw)
  "Publish RAW (worker-owned scratch) into the current batch, coalescing motion."
  (let* ((batch (worker-current-batch-for-append worker))
         (kind (raw-event-kind raw))
         (motion-p (eq kind :motion))
         (stream (raw-event-stream raw))
         (existing (and motion-p
                        (gethash stream (input-worker-motion-slots worker)))))
    (cond
      ((and existing
            (< existing (input-event-batch-count batch)))
       (worker-coalesce-motion worker batch existing raw))
      (t
       (let ((index (input-event-batch-count batch))
             (slot (aref (input-event-batch-events batch)
                         (input-event-batch-count batch))))
         (copy-raw-event-into slot raw)
         (incf (input-event-batch-count batch))
         (if motion-p
             (setf (gethash stream (input-worker-motion-slots worker)) index)
             ;; Any non-motion event is a barrier: later motion cannot coalesce
             ;; across a key, button, touch, tablet or device change.
             (clrhash (input-worker-motion-slots worker))))))
    raw))

(defun worker-post-cursor-positions (worker raw)
  "Post RAW's resolved pointer position directly to matching KMS cursor routes.

Each matching route's inbox is a bounded coalescing mailbox; latest wins per output.
The input thread does no waiting and the KMS worker drops the position when main has
published :main cursor authority (D348).  With no routes this function does nothing,
so the warm motion path remains allocation-free."
  (let ((routes (input-worker-cursor-routes worker)))
    (when routes
      (let ((x (raw-event-position-x raw))
            (y (raw-event-position-y raw))
            (sequence (raw-event-sequence raw))
            (time (raw-event-monotonic-time raw)))
        (dolist (route routes)
          (let ((origin-x (drm:kms-cursor-route-x-origin route))
                (origin-y (drm:kms-cursor-route-y-origin route))
                (width (drm:kms-cursor-route-width route))
                (height (drm:kms-cursor-route-height route)))
            (when (and (<= origin-x x) (< x (+ origin-x width))
                       (<= origin-y y) (< y (+ origin-y height)))
              (let ((position (drm:make-kms-cursor-position
                               :output-id (drm:kms-cursor-route-output-id route)
                               :x (float (- x origin-x) 1d0)
                               :y (float (- y origin-y) 1d0)
                               :sequence sequence
                               :time time)))
                (thread:mailbox-enqueue
                 (drm:kms-cursor-route-inbox route)
                 (drm::make-kms-request
                  :kind :cursor-move
                  :payload (list :position position))
                 :coalesce-key (list :cursor (drm:kms-cursor-route-output-id route))))))))))
  nil)

(defun worker-publish-scratch (worker)
  "Tag, accumulate where needed and publish WORKER's scratch slot.

Scratch's stream/sequence and pointer resolution are done here so both real
libinput events and the scripted test seam share one publication path.  The
monotonic timestamp comes from WORKER's current iteration slot, so the motion
publication path itself allocates nothing once its batch is warm (D347)."
  (locally (declare (optimize (speed 2) (safety 1)))
    (let ((raw (input-worker-scratch worker))
          (now (input-worker-now worker)))
      (worker-tag-event worker raw now)
      (case (raw-event-kind raw)
        (:motion (worker-accumulate-motion worker raw))
        (:motion-absolute (worker-resolve-absolute worker raw)))
      (worker-publish-raw worker raw)
      (when (and (input-worker-cursor-routes worker)
                 (member (raw-event-kind raw) '(:motion :motion-absolute)))
        (worker-post-cursor-positions worker raw)))))

;;; ---------------------------------------------------------------------------
;;; Worker decoding from libinput
;;; ---------------------------------------------------------------------------

(defun worker-handle-libinput-event (worker event)
  "Copy and translate one libinput event on the input thread.

Every field is read while EVENT is alive; the caller destroys EVENT in an
UNWIND-PROTECT.  No libinput pointer is stored in the scratch snapshot.  Device
add/remove also updates the worker's own device table and applies settings while
the device pointer is valid."
  (let* ((type (%event-get-type event))
         (kind (event-kind type))
         (scratch (input-worker-scratch worker)))
    (cond
      ((null kind)
       (incf (input-worker-ignored-pending worker))
       nil)
      ((eq kind :device-added)
       (let* ((device (%event-get-device event))
              (info (device-info device))
              (snapshot (input-device-snapshot-from-plist info))
              (sysname (input-device-snapshot-sysname snapshot)))
         (worker-note-device-pointer worker sysname device)
         (configure-device-with-settings device info (input-worker-settings worker))
         (setf (gethash sysname (input-worker-devices worker)) snapshot)
         (reset-raw-event scratch type kind)
         (setf (raw-event-device scratch) snapshot
               (raw-event-device-configured-p scratch) t)
         (worker-publish-scratch worker)))
      ((eq kind :device-removed)
       (let* ((device (%event-get-device event))
              (info (device-info device))
              (snapshot (input-device-snapshot-from-plist info))
              (sysname (input-device-snapshot-sysname snapshot)))
         (worker-forget-device-pointer worker sysname)
         (remhash sysname (input-worker-devices worker))
         (reset-raw-event scratch type kind)
         (setf (raw-event-device scratch) snapshot)
         (worker-publish-scratch worker)))
      (t
       (let ((raw (read-event-into scratch worker event type)))
         (when raw
           (worker-publish-scratch worker))))))
  nil)

(defun worker-dispatch-events (worker)
  "Dispatch WORKER's context once, decode every event and flush the batch.

Returns the number of libinput events read.  Each event pointer is destroyed in
an UNWIND-PROTECT whether or not decoding succeeds, and no pointer escapes."
  (unless (or (input-worker-suspended-p worker)
              (cffi:null-pointer-p (input-worker-context worker))
              (input-worker-closed-p worker))
    (when (minusp (%dispatch (input-worker-context worker)))
      (error 'input-error :operation "dispatch" :detail (ffi:errno)))
    (let ((count 0))
      (loop
        (let ((event (%get-event (input-worker-context worker))))
          (when (cffi:null-pointer-p event)
            (return))
          (incf count)
          (unwind-protect
               (handler-case
                   (worker-handle-libinput-event worker event)
                 (error (condition)
                   (thread:log-worker-message
                    :error "input event dropped: ~A" condition)))
            (%event-destroy event))))
      (incf (input-worker-dispatched worker) count)
      (when (plusp count)
        (worker-flush-batch worker))
      count)))

;;; ---------------------------------------------------------------------------
;;; The libseat broker (worker request, main reply)
;;; ---------------------------------------------------------------------------

(defun worker-broker-request (worker operation path flags fd)
  "Post one open/close broker request and wait for main's reply.

Returns the descriptor for :OPEN, 0 for :CLOSE, or a negative errno on refusal or
timeout.  The request deadline is fixed here; main checks it before opening so a
late reply cannot leak a descriptor after the worker gave up."
  (let* ((now (ffi:monotonic-seconds))
         (timeout (max 0.001 (input-worker-broker-timeout worker)))
         (deadline (+ now timeout))
         (id (incf (input-worker-broker-request-id worker)))
         (request (make-input-broker-request
                   :request-id id
                   :operation operation
                   :path (if (stringp path) (copy-seq path) "")
                   :flags (or flags 0)
                   :fd (or fd -1)
                   :deadline deadline))
         (status (thread:mailbox-enqueue-wait
                  (input-worker-outbox worker) request
                  :timeout (max 0.001 (- deadline (ffi:monotonic-seconds))))))
    (unless (eq status :enqueued)
      (thread:log-worker-message
       :warn "input broker request ~(~A~) ~A could not be queued (~A)"
       operation path status)
      (return-from worker-broker-request (- +input-etimedout+)))
    (loop
      (let ((remaining (- deadline (ffi:monotonic-seconds))))
        (when (<= remaining 0)
          (thread:log-worker-message
           :warn "input broker ~(~A~) ~A timed out after ~,2Fs"
           operation path timeout)
          (return (- +input-etimedout+)))
        (multiple-value-bind (reply found-p)
            (thread:mailbox-receive (input-worker-reply-mailbox worker)
                                    :timeout remaining)
          (unless found-p
            (return (- +input-etimedout+)))
          (when (input-broker-reply-p reply)
            (if (= (input-broker-reply-request-id reply) id)
                (return (input-broker-reply-value reply))
                ;; A late reply for an earlier timed-out request: ignore it and
                ;; keep waiting for ours; main never opens past a deadline, but a
                ;; close reply can arrive late and is harmless to skip.
                nil)))))))

(defun threaded-open-restricted (driver path flags)
  "libinput open_restricted on the input thread: ask main to open PATH."
  (let ((worker (input-driver-worker driver)))
    (if (null worker)
        (- ffi:+eacces+)
        (let ((fd (worker-broker-request worker :open path flags -1)))
          fd))))

(defun threaded-close-restricted (driver fd)
  "libinput close_restricted on the input thread: ask main to close FD."
  (let ((worker (input-driver-worker driver)))
    (when worker
      (worker-broker-request worker :close "" 0 fd))
    nil))

;;; ---------------------------------------------------------------------------
;;; Worker script seam and worker loop
;;; ---------------------------------------------------------------------------

(defun worker-handle-script (worker events)
  "Process a vector of already-decoded test events through the worker path.

This is the deterministic seam for differential and coalescing tests: it reuses
the same tag/accumulate/coalesce/publish code as real libinput events without
needing a device.  Each template is copied into the preallocated scratch slot."
  (let ((count 0))
    (loop for index below (length events)
          for template = (aref events index)
          do (copy-raw-event-into (input-worker-scratch worker) template)
             (worker-publish-scratch worker)
             (incf count))
    (worker-flush-batch worker)
    count))

(defun worker-post-result (worker kind request-id &key (status :ok) value (message ""))
  "Send an INPUT-RESULT for REQUEST-ID to main on the outbox."
  (thread:mailbox-enqueue
   (input-worker-outbox worker)
   (make-input-result :request-id request-id :kind kind :status status
                      :value value :message message)))

(defun worker-handle-command (worker command)
  "Run COMMAND on the input thread; return :CLOSE when the loop must exit."
  (let ((kind (input-command-kind command))
        (id (input-command-request-id command))
        (payload (input-command-payload command)))
    (setf (input-worker-now worker) (ffi:monotonic-seconds))
    (handler-case
        (case kind
          (:start
           (let* ((udev (getf payload :udev))
                  (seat-name (getf payload :seat-name))
                  (settings (getf payload :settings)))
             (setf (input-worker-width worker) (getf payload :width 0)
                   (input-worker-height worker) (getf payload :height 0)
                   (input-worker-settings worker) (if settings (copy-tree settings) nil)
                   (input-worker-interface worker) (%interface))
             (let ((context (if udev
                                (progn
                                  (setf (input-worker-udev worker) (make-udev))
                                  (%udev-create-context
                                   (input-worker-interface worker)
                                   (cffi:make-pointer (input-worker-id worker))
                                   (input-worker-udev worker)))
                                (%path-create-context
                                 (input-worker-interface worker)
                                 (cffi:make-pointer (input-worker-id worker))))))
               (when (cffi:null-pointer-p context)
                 (error 'input-error :operation "create-context"))
               (setf (input-worker-context worker) context)
               (when udev
                 (when (minusp (%udev-assign-seat context seat-name))
                   (error 'input-error :operation "assign-seat" :detail seat-name)))
               (worker-post-result worker :start id
                                   :value (%get-fd context)))))
          (:settings
           (let* ((settings (getf payload :settings))
                  (copy (if settings (copy-tree settings) nil)))
             (setf (input-worker-settings worker) copy)
             (worker-post-result worker :settings id
                                 :value (worker-apply-settings-to-devices worker copy))))
          (:geometry
           (setf (input-worker-width worker) (getf payload :width)
                 (input-worker-height worker) (getf payload :height))
           (worker-post-result worker :geometry id :value t))
          (:add-device
           (let ((pointer (%path-add-device (input-worker-context worker)
                                            (getf payload :path))))
             (worker-post-result worker :add-device id
                                 :value (not (cffi:null-pointer-p pointer)))))
          (:suspend
           (unless (input-worker-suspended-p worker)
             (when (cffi:null-pointer-p (input-worker-context worker))
               (error 'input-error :operation "suspend" :detail "no context"))
             (%suspend (input-worker-context worker))
             (setf (input-worker-suspended-p worker) t))
           (worker-post-result worker :suspend id :value t))
          (:resume
           (when (input-worker-suspended-p worker)
             (when (minusp (%resume (input-worker-context worker)))
               (error 'input-error :operation "resume" :detail (ffi:errno)))
             (setf (input-worker-suspended-p worker) nil))
           (worker-post-result worker :resume id :value t))
          (:flush
           (worker-dispatch-events worker)
           (worker-flush-batch worker)
           (worker-post-result worker :flush id :value t))
          (:script
           (let ((count (worker-handle-script worker (getf payload :events))))
             (worker-post-result worker :script id :value count)))
          (:status
           (worker-post-result
            worker :status id
            :value (list :suspended (input-worker-suspended-p worker)
                         :width (input-worker-width worker)
                         :height (input-worker-height worker)
                         :pointer-x (input-worker-pointer-x worker)
                         :pointer-y (input-worker-pointer-y worker)
                         :coalesced (if (input-worker-current-batch worker)
                                      (input-event-batch-coalesced
                                       (input-worker-current-batch worker))
                                      0)
                         :settings (input-worker-settings worker))))
          (:test-broker-open
           (let ((fd (worker-broker-request worker :open
                                            (getf payload :path)
                                            (getf payload :flags 0)
                                            -1)))
             (worker-post-result worker :test-broker-open id :value fd)))
          (:test-broker-close
           (let ((result (worker-broker-request worker :close "" 0
                                                (getf payload :fd -1))))
             (worker-post-result worker :test-broker-close id :value result)))
          (:cursor-routes
           (setf (input-worker-cursor-routes worker)
                 (copy-list (getf payload :routes)))
           (worker-post-result worker :cursor-routes id :value
                               (length (input-worker-cursor-routes worker))))
          (:close
           (setf (input-worker-closed-p worker) t)
           ;; libinput_unref calls close_restricted for every device it holds;
           ;; main keeps servicing the broker while waiting for this result.
           (worker-release-device-pointers worker)
           (unless (cffi:null-pointer-p (input-worker-context worker))
             (%unref (input-worker-context worker))
             (setf (input-worker-context worker) (cffi:null-pointer)))
           (unless (cffi:null-pointer-p (input-worker-interface worker))
             (cffi:foreign-free (input-worker-interface worker))
             (setf (input-worker-interface worker) (cffi:null-pointer)))
           (unless (cffi:null-pointer-p (input-worker-udev worker))
             (%udev-unref (input-worker-udev worker))
             (setf (input-worker-udev worker) (cffi:null-pointer)))
           (worker-post-result worker :close id :value t)
           (return-from worker-handle-command :close))
          (otherwise
           (error 'input-error :operation "command"
                               :detail (format nil "unknown command ~S" kind))))
      (error (condition)
        (thread:log-worker-message :error "input command ~(~A~) failed: ~A"
                                   kind condition)
        (worker-post-result worker kind id :status :error
                            :message (princ-to-string condition)))))
  :continue)

(defun input-worker-drain-inbox (worker)
  "Process every queued command; return :CLOSE when one asked to close."
  (loop
    (multiple-value-bind (command found-p)
        (thread:mailbox-receive (input-worker-inbox worker) :timeout 0)
      (unless found-p
        (return :continue))
      (when (eq (worker-handle-command worker command) :close)
        (return :close)))))

(defun input-worker-run (worker entry)
  "The rattoon-input thread body: poll the mailbox and libinput, decode, post."
  (setf (input-worker-entry worker) entry)
  (let ((inbox-fd (thread:mailbox-wake-fd (input-worker-inbox worker))))
    (loop
      (thread:touch-thread entry)
      (when (input-worker-closed-p worker)
        (return))
      (setf (input-worker-now worker) (ffi:monotonic-seconds))
      (let ((context-fd (if (or (input-worker-suspended-p worker)
                                (cffi:null-pointer-p (input-worker-context worker)))
                            -1
                            (%get-fd (input-worker-context worker)))))
        (multiple-value-bind (inbox-ready context-ready)
            (input-worker-poll inbox-fd context-fd)
          (when inbox-ready
            (ffi:read-event-fd inbox-fd)
            (setf (input-worker-now worker) (ffi:monotonic-seconds))
            (when (eq (input-worker-drain-inbox worker) :close)
              (return)))
          (when (and context-ready
                     (not (input-worker-closed-p worker))
                     (not (input-worker-suspended-p worker)))
            ;; A single dispatch iteration gets one timestamp; all events read
            ;; in this burst carry it, and publishing them allocates nothing.
            (setf (input-worker-now worker) (ffi:monotonic-seconds))
            (unwind-protect
                 (handler-case
                     (worker-dispatch-events worker)
                   (error (condition)
                     (thread:log-worker-message
                      :error "input dispatch failed: ~A" condition)))
              ;; A dispatch error must never leave the input thread holding a
              ;; context it no longer drives; flush whatever was decoded.
              (when (input-worker-current-batch worker)
                (handler-case (worker-flush-batch worker) (error () nil))))))))))

;;; ---------------------------------------------------------------------------
;;; Main-side service of the outbox and broker
;;; ---------------------------------------------------------------------------

(defun input-driver-failure-log (driver snapshot)
  "Log a captured worker failure on main and ask a live session to stop.

An input worker that died cannot be transparently replaced while its libinput
context and device grabs are still on the dead thread, so main records the
condition/backtrace and requests a clean stop of the session loop instead of
running on without input.  A test driver with no compositor only records it.
(D347)"
  (srv:log-message :error "input worker ~A failed (~A): ~A~@[~%~A~]"
                   (thread:condition-snapshot-thread snapshot)
                   (thread:condition-snapshot-type snapshot)
                   (thread:condition-snapshot-message snapshot)
                   (thread:condition-snapshot-backtrace snapshot))
  (push snapshot (input-driver-callback-errors driver))
  (let ((compositor (input-driver-compositor driver)))
    (when compositor
      (handler-case
          (let ((display (cf:compositor-display compositor)))
            (unless (srv:display-closed-p display)
              (reactor:request-stop (srv:display-reactor display))))
        (error () nil))))
  nil)

(defun answer-input-broker-request (driver request)
  "Service one libseat broker request on the main thread and reply to the worker."
  (let* ((request-id (input-broker-request-request-id request))
         (operation (input-broker-request-operation request))
         (value 0))
    (handler-case
        (case operation
          (:open
           (when (> (ffi:monotonic-seconds) (input-broker-request-deadline request))
             (setf value (- +input-etimedout+)))
           (when (>= value 0)
             (let ((session (input-driver-session driver))
                   (path (input-broker-request-path request)))
               (cond
                 ((and session (not (session:session-enabled-p session)))
                  (setf value (- ffi:+ebusy+)))
                 (session
                  (handler-case
                      (multiple-value-bind (fd id)
                          (session:open-session-device session path)
                        (setf (gethash fd (input-driver-open-fds driver)) id
                              value fd))
                    (session:session-error (condition)
                      (setf value (- (or (session:session-error-errno condition)
                                         ffi:+eacces+))))
                    (error () (setf value (- ffi:+eacces+)))))
                 (t
                  (handler-case
                      (let ((fd (ffi:open-path path :direction :io :nonblock t)))
                        (setf (gethash fd (input-driver-open-fds driver)) t
                              value fd))
                    (ffi:io-error (condition)
                      (setf value (- (ffi:io-error-errno condition))))
                    (error () (setf value (- ffi:+eacces+)))))))))
          (:close
           (let ((fd (input-broker-request-fd request)))
             (multiple-value-bind (owner known-p)
                 (gethash fd (input-driver-open-fds driver))
               (when known-p
                 (remhash fd (input-driver-open-fds driver))
                 (handler-case
                     (cond
                       ((eq owner t)
                        (when (and (integerp fd) (plusp fd) (ffi:fd-open-p fd))
                          (ffi:close-fd fd)))
                       ((input-driver-session driver)
                        (session:close-session-device (input-driver-session driver)
                                                      owner))
                       (t
                        (when (and (integerp fd) (plusp fd) (ffi:fd-open-p fd))
                          (ffi:close-fd fd))))
                   (error (condition)
                     (%record-callback-error driver condition)))))
             (setf value 0)))
          (otherwise
           (setf value (- ffi:+einval+))))
      (error (condition)
        (%record-callback-error driver condition)
        (setf value (- ffi:+eacces+))))
    (thread:mailbox-enqueue (input-driver-reply-mailbox driver)
                            (make-input-broker-reply :request-id request-id
                                                     :value value)))
  nil)

(defun apply-input-batch (driver batch)
  "Apply BATCH's snapshots on main through APPLY-RAW-EVENT, in order."
  (let ((events (input-event-batch-events batch))
        (count (input-event-batch-count batch))
        (latency (max 0d0 (- (ffi:monotonic-seconds)
                             (input-event-batch-monotonic-time batch)))))
    (setf (input-driver-event-to-apply-latency driver) latency)
    (when (> latency (input-driver-max-event-to-apply-latency driver))
      (setf (input-driver-max-event-to-apply-latency driver) latency))
    (incf (input-driver-coalesced-count driver)
          (max 0 (input-event-batch-coalesced batch)))
    (loop for index below count
          do (apply-raw-event driver (aref events index)))
    (when (plusp (input-event-batch-ignored batch))
      (incf (input-driver-ignored-count driver) (input-event-batch-ignored batch)))
    (release-input-batch (input-driver-batch-pool driver) batch)
    count))

(defun stash-pending-batch (driver batch)
  "Append BATCH to DRIVER's main-side pending queue without applying it yet."
  (let ((cell (list batch)))
    (if (input-driver-pending-tail driver)
        (setf (cdr (input-driver-pending-tail driver)) cell
              (input-driver-pending-tail driver) cell)
        (setf (input-driver-pending-batches driver) cell
              (input-driver-pending-tail driver) cell)))
  batch)

(defun drain-pending-batches (driver)
  "Apply and return all batches stashed during a bounded control wait."
  (let ((applied 0))
    (loop while (input-driver-pending-batches driver)
          for cell = (input-driver-pending-batches driver)
          do (setf (input-driver-pending-batches driver) (cdr cell))
             (unless (input-driver-pending-batches driver)
               (setf (input-driver-pending-tail driver) nil))
             (incf applied (apply-input-batch driver (car cell))))
    applied))

(defun discard-pending-batches (driver)
  "Release every stashed batch without applying it (used on shutdown)."
  (loop while (input-driver-pending-batches driver)
        for cell = (input-driver-pending-batches driver)
        do (setf (input-driver-pending-batches driver) (cdr cell))
           (release-input-batch (input-driver-batch-pool driver) (car cell)))
  (setf (input-driver-pending-batches driver) nil
        (input-driver-pending-tail driver) nil)
  nil)

(defun process-outbox-item (driver item apply-p)
  "Process one outbox value on main; return the number of events applied."
  (typecase item
    (input-event-batch
     (if apply-p
         (apply-input-batch driver item)
         (progn (stash-pending-batch driver item) 0)))
    (input-broker-request
     (answer-input-broker-request driver item)
     0)
    (input-result
     (setf (gethash (input-result-request-id item)
                    (input-driver-results driver))
           item
           (input-driver-last-command-result driver) item)
     0)
    (thread:condition-snapshot
     (input-driver-failure-log driver item)
     0)
    (t 0)))

(defun service-threaded-outbox (driver &key (apply-p t))
  "Drain DRIVER's outbox non-blocking and process every item; return applied count."
  (let ((applied 0))
    (dolist (item (thread:mailbox-drain (input-driver-outbox driver)))
      (incf applied (process-outbox-item driver item apply-p)))
    applied))

(defun drain-threaded-input (driver)
  "Apply pending batches first, then drain and apply the worker's outbox."
  (let ((applied (drain-pending-batches driver)))
    (incf applied (service-threaded-outbox driver :apply-p t))
    applied))

(defun drain-input (driver)
  "Drain DRIVER's decoded input on the main thread.

In threaded mode this applies pending batches and every batch the worker has
posted, and services any queued broker requests; in single-thread mode it does
nothing because the reactor polls libinput's descriptor directly."
  (if (and driver (input-driver-threaded-p driver))
      (drain-threaded-input driver)
      0))

(defun list-input-drivers-for-compositor (compositor)
  "Every input driver belonging to COMPOSITOR, sorted by driver id."
  (let ((drivers (bordeaux-threads:with-lock-held (*drivers-lock*)
                   (loop for driver being the hash-values of *drivers*
                         when (eq compositor (input-driver-compositor driver))
                           collect driver))))
    (sort drivers #'< :key #'input-driver-id)))

(defun input-driver-statistics (driver)
  "Diagnostic plist for DRIVER: worker liveness, mailboxes, latencies and counters.

Reads only main-owned fields and lock-protected mailbox/registry state, so it
never blocks on the worker and stays usable for a stalled or dead driver."
  (let* ((entry (input-driver-worker-thread driver))
         (inbox (input-driver-inbox driver))
         (outbox (input-driver-outbox driver))
         (reply (input-driver-reply-mailbox driver))
         (drops (+ (if inbox (thread:mailbox-dropped-count inbox) 0)
                   (if outbox (thread:mailbox-dropped-count outbox) 0)
                   (if reply (thread:mailbox-dropped-count reply) 0))))
    (list :id (input-driver-id driver)
          :threaded-p (input-driver-threaded-p driver)
          :worker (and entry (thread:thread-entry-name entry))
          :worker-alive-p (and entry (thread:thread-entry-alive-p entry))
          :worker-liveness (and entry (thread:thread-liveness entry))
          :worker-failure
          (let ((failure (and entry (thread:thread-entry-failure entry))))
            (and failure (thread:condition-snapshot-message failure)))
          :suspended (input-driver-suspended-p driver)
          :inbox (and inbox (thread:mailbox-statistics inbox))
          :outbox (and outbox (thread:mailbox-statistics outbox))
          :reply-mailbox (and reply (thread:mailbox-statistics reply))
          :coalesced (input-driver-coalesced-count driver)
          :dropped drops
          :event-to-apply-latency (input-driver-event-to-apply-latency driver)
          :max-event-to-apply-latency
          (input-driver-max-event-to-apply-latency driver)
          :events (input-driver-event-count driver)
          :keys (input-driver-key-count driver)
          :motions (input-driver-motion-count driver)
          :buttons (input-driver-button-count driver)
          :devices (length (input-driver-device-names driver))
          :callback-errors (length (input-driver-callback-errors driver)))))

(defun add-threaded-input-source (driver reactor)
  "Register the outbox wake eventfd with REACTOR and return its source.

The callback runs in the reactor's source phase, before timers and idles, so
input batches are applied before the cycle paints."
  (let* ((outbox (input-driver-outbox driver))
         (wake-fd (thread:mailbox-wake-fd outbox)))
    (reactor:add-source
     reactor wake-fd
     :name "input-mailbox"
     :on-readable
     (lambda (source events)
       (declare (ignore source events))
       (ffi:read-event-fd wake-fd)
       (drain-threaded-input driver)))))

;;; ---------------------------------------------------------------------------
;;; Main requests and lifecycle
;;; ---------------------------------------------------------------------------

(defun send-input-command (driver kind payload &key (timeout 1.0))
  "Enqueue a command on DRIVER's inbox and return its request id."
  (let ((inbox (input-driver-inbox driver)))
    (unless inbox
      (error 'input-error :operation "send-command" :detail "no input worker"))
    (let* ((id (incf (input-driver-next-request-id driver)))
           (command (make-input-command :kind kind :request-id id
                                        :payload payload))
           (status (thread:mailbox-enqueue-wait inbox command :timeout timeout)))
      (unless (eq status :enqueued)
        (error 'input-error
               :operation "send-command"
               :detail (format nil "input inbox refused ~(~A~) (~A)" kind status)))
      id)))

(defun wait-for-input-result (driver request-id &key (timeout *input-request-timeout*))
  "Wait for REQUEST-ID's result while servicing the broker and stashing events.

Main must keep answering libseat open/close requests while a worker command is
pending, or a suspend/resume/close that triggers libinput device callbacks would
deadlock.  Event batches are stashed in order and applied on the next main cycle;
broker requests and results are handled immediately.  Returns an INPUT-RESULT
(status :error on timeout or worker failure)."
  (let ((deadline (+ (ffi:monotonic-seconds) (max 0.001 timeout))))
    (loop
      (let ((result (gethash request-id (input-driver-results driver))))
        (when result
          (remhash request-id (input-driver-results driver))
          (return result)))
      (let ((remaining (- deadline (ffi:monotonic-seconds))))
        (when (<= remaining 0)
          (let ((result (make-input-result
                         :request-id request-id :kind :timeout :status :error
                         :message "timed out waiting for the input worker")))
            (setf (input-driver-last-command-result driver) result)
            (return result))))
      (multiple-value-bind (item found-p)
          (thread:mailbox-receive (input-driver-outbox driver)
                                  :timeout (min 0.05 (- deadline (ffi:monotonic-seconds))))
        (when found-p
          (if (thread:condition-snapshot-p item)
              (progn
                (input-driver-failure-log driver item)
                (let ((result (make-input-result
                               :request-id request-id :kind :error :status :error
                               :message (thread:condition-snapshot-message item))))
                  (setf (input-driver-last-command-result driver) result)
                  (return result)))
              (process-outbox-item driver item nil))))
      ;; Drain anything else that is already queued before blocking again.
      (loop
        (multiple-value-bind (item found-p)
            (thread:mailbox-receive (input-driver-outbox driver) :timeout 0)
          (unless found-p (return))
          (if (thread:condition-snapshot-p item)
              (progn
                (input-driver-failure-log driver item)
                (let ((result (make-input-result
                               :request-id request-id :kind :error :status :error
                               :message (thread:condition-snapshot-message item))))
                  (setf (input-driver-last-command-result driver) result)
                  (return-from wait-for-input-result result)))
              (process-outbox-item driver item nil)))))))

(defun run-input-command (driver kind payload &key (timeout *input-request-timeout*))
  "Send one command and wait for its result; return the INPUT-RESULT."
  (let* ((request-id (send-input-command driver kind payload :timeout timeout))
         (result (wait-for-input-result driver request-id :timeout timeout)))
    (setf (input-driver-last-command-result driver) result)
    result))

(defun open-threaded-input (driver &key (seat-name "seat0") (udev t))
  "Start the rattoon-input worker and create DRIVER's libinput context on it."
  (let* ((inbox (thread:make-mailbox :capacity 64 :name "input-inbox"))
         (outbox (thread:make-mailbox :capacity 128 :name "input-outbox"))
         (reply (thread:make-mailbox :capacity 16 :name "input-broker-reply"))
         (pool (make-input-batch-pool))
         (worker (make-instance 'input-worker
                                :id (input-driver-id driver)
                                :inbox inbox
                                :outbox outbox
                                :reply-mailbox reply
                                :pool pool
                                :broker-timeout (input-driver-broker-timeout driver))))
    (setf (input-driver-inbox driver) inbox
          (input-driver-outbox driver) outbox
          (input-driver-reply-mailbox driver) reply
          (input-driver-batch-pool driver) pool
          (input-driver-worker driver) worker
          (input-driver-pending-batches driver) nil
          (input-driver-pending-tail driver) nil)
    (let ((settings (and (driver-pointer-settings driver)
                         (copy-tree (driver-pointer-settings driver)))))
      (setf (input-driver-threaded-settings driver) settings)
      (setf (input-driver-worker-thread driver)
            (thread:start-thread
             "rattoon-input"
             (lambda (entry)
               (handler-case
                   (input-worker-run worker entry)
                 (error (condition)
                   (thread:log-worker-message :error "input worker failed: ~A" condition)
                   (error condition))))
             :kind :worker
             :kind :input
             :failure-mailbox outbox))
      (let* ((payload (list :udev (and udev t)
                            :seat-name (if (stringp seat-name) (copy-seq seat-name) seat-name)
                            :width (input-driver-width driver)
                            :height (input-driver-height driver)
                            :settings settings))
             (result (run-input-command driver :start payload
                                        :timeout (max *input-request-timeout* 10.0))))
        (unless (eq (input-result-status result) :ok)
          (setf (input-driver-last-command-result driver) result)
          (ignore-errors
            (let ((close (run-input-command driver :close nil :timeout 2.0)))
              (declare (ignore close))))
          (thread:join-thread (input-driver-worker-thread driver) :timeout 1.0)
          (thread:unregister-thread (input-driver-worker-thread driver))
          (setf (input-driver-worker-thread driver) nil
                (input-driver-worker driver) nil)
          (thread:close-mailbox inbox)
          (thread:close-mailbox outbox)
          (thread:close-mailbox reply)
          (error 'input-error
                 :operation "create-context"
                 :detail (input-result-message result)))
        (setf (input-driver-worker-fd driver) (input-result-value result)))))
  driver)

(defun remove-threaded-input-hooks (driver)
  "Remove the driver's seat hooks, if a seat still has them."
  (let ((seat (input-driver-session driver)))
    (when seat
      (when (input-driver-seat-enable-hook driver)
        (session:remove-session-enable-hook seat
                                            (input-driver-seat-enable-hook driver)))
      (when (input-driver-seat-disable-hook driver)
        (session:remove-session-disable-hook
         seat (input-driver-seat-disable-hook driver)))
      (when (input-driver-seat-pre-disable-hook driver)
        (session:remove-session-pre-disable-hook
         seat (input-driver-seat-pre-disable-hook driver))))
    (setf (input-driver-seat-enable-hook driver) nil
          (input-driver-seat-disable-hook driver) nil
          (input-driver-seat-pre-disable-hook driver) nil))
  driver)

(defun close-threaded-input (driver)
  "Stop the input worker, free its context on that thread and forget the driver.

Main keeps answering broker requests while the worker's libinput_unref closes
devices, so the join never waits on an outstanding open/close request (D347)."
  (remove-threaded-input-hooks driver)
  (when (input-driver-source driver)
    (handler-case
        (reactor:remove-source
         (srv:display-reactor
          (cf:compositor-display (input-driver-compositor driver)))
         (input-driver-source driver))
      (error () nil))
    (setf (input-driver-source driver) nil))
  (let ((inbox (input-driver-inbox driver))
        (outbox (input-driver-outbox driver))
        (entry (input-driver-worker-thread driver)))
    (when inbox
      (ignore-errors
        (let* ((id (incf (input-driver-next-request-id driver)))
               (command (make-input-command :kind :close :request-id id)))
          (thread:mailbox-enqueue-wait inbox command :timeout 1.0))))
    (when entry
      (let ((deadline (+ (ffi:monotonic-seconds) 10.0)))
        (loop
          ;; Service outbox while the worker closes its context/devices.
          (loop
            (multiple-value-bind (item found-p)
                (thread:mailbox-receive outbox :timeout 0)
              (unless found-p (return))
              (process-outbox-item driver item nil)))
          (if (thread:join-thread entry :timeout 0.01)
              (return)
              (when (> (ffi:monotonic-seconds) deadline)
                (thread:log-worker-message
                 :error "input worker did not stop within 10s")
                (return))))))
    ;; Drain any last broker requests/replies and close the descriptors they left.
    (when outbox
      (loop
        (multiple-value-bind (item found-p)
            (thread:mailbox-receive outbox :timeout 0)
          (unless found-p (return))
          (process-outbox-item driver item nil)))))
  (discard-pending-batches driver)
  (when (and (input-driver-session driver) (hash-table-count (input-driver-open-fds driver)))
    (maphash (lambda (fd owner)
               (handler-case
                   (if (eq owner t)
                       (when (and (integerp fd) (plusp fd) (ffi:fd-open-p fd))
                         (ffi:close-fd fd))
                       (session:close-session-device (input-driver-session driver) owner))
                 (error () nil)))
             (input-driver-open-fds driver)))
  (clrhash (input-driver-open-fds driver))
  (clrhash (input-driver-devices driver))
  (when (input-driver-inbox driver)
    (thread:close-mailbox (input-driver-inbox driver)))
  (when (input-driver-outbox driver)
    (thread:close-mailbox (input-driver-outbox driver)))
  (when (input-driver-reply-mailbox driver)
    (thread:close-mailbox (input-driver-reply-mailbox driver)))
  (when (input-driver-worker-thread driver)
    (thread:unregister-thread (input-driver-worker-thread driver)))
  (setf (input-driver-worker-thread driver) nil
        (input-driver-worker driver) nil
        (input-driver-inbox driver) nil
        (input-driver-outbox driver) nil
        (input-driver-reply-mailbox driver) nil
        (input-driver-batch-pool driver) nil
        (input-driver-suspended-p driver) nil
        (input-driver-worker-fd driver) -1
        (input-driver-context driver) (cffi:null-pointer)
        (input-driver-interface driver) (cffi:null-pointer)
        (input-driver-udev driver) (cffi:null-pointer))
  (unregister-driver driver)
  t)

(defun suspend-threaded-input (driver)
  "Ask the worker to suspend libinput and wait for its acknowledgement.

Main services the broker's close requests while waiting.  Sets the driver's
suspended-p flag only after the worker acknowledged; returns true."
  (when (input-driver-suspended-p driver)
    (return-from suspend-threaded-input t))
  (let ((result (run-input-command driver :suspend nil :timeout 10.0)))
    (unless (eq (input-result-status result) :ok)
      (error 'input-error :operation "suspend"
                           :detail (input-result-message result)))
    (setf (input-driver-suspended-p driver) t)
    t))

(defun resume-threaded-input (driver)
  "Ask the worker to resume libinput, opening devices through the broker."
  (unless (input-driver-suspended-p driver)
    (return-from resume-threaded-input t))
  (let ((result (run-input-command driver :resume nil :timeout 10.0)))
    (unless (eq (input-result-status result) :ok)
      (error 'input-error :operation "resume"
                           :detail (input-result-message result)))
    (setf (input-driver-suspended-p driver) nil)
    t))

(defun apply-threaded-pointer-settings (driver)
  "Send DRIVER's compositor pointer settings to the worker and wait for its result.

Main no longer writes libinput device state directly; the reloader receives the
applied count or records the worker's error.  Returns the applied device count."
  (let* ((settings (driver-pointer-settings driver))
         (copy (and settings (copy-tree settings)))
         (result (run-input-command driver :settings (list :settings copy)
                                    :timeout *input-request-timeout*)))
    (setf (input-driver-threaded-settings driver) copy
          (input-driver-last-command-result driver) result)
    (cond
      ((eq (input-result-status result) :ok)
       (or (input-result-value result) 0))
      (t
       (srv:log-message :warn "input: pointer settings were not applied: ~A"
                        (input-result-message result))
       0))))

(defun add-threaded-input-device (driver path)
  "Ask the worker to add PATH to its path context; return true when libinput did."
  (let ((result (run-input-command driver :add-device
                                   (list :path (if (stringp path) (copy-seq path) path))
                                   :timeout *input-request-timeout*)))
    (and (eq (input-result-status result) :ok)
         (input-result-value result))))

(defun set-input-geometry (driver width height)
  "Update DRIVER's immutable output geometry snapshot; return DRIVER.

In threaded mode the worker clamps subsequent pointer accumulation to the new
snapshot, so a property change reaches the thread without main writing its state."
  (setf (input-driver-width driver) width
        (input-driver-height driver) height)
  (when (input-driver-threaded-p driver)
    (let ((result (run-input-command driver :geometry
                                     (list :width width :height height)
                                     :timeout *input-request-timeout*)))
      (unless (eq (input-result-status result) :ok)
        (error 'input-error :operation "geometry"
                             :detail (input-result-message result)))))
  driver)

(defun set-input-cursor-routes (driver routes)
  "Replace the threaded input worker's KMS cursor routes and return DRIVER.

ROUTES is a list of immutable KMS-CURSOR-ROUTE structures, one per screen whose card
has a threaded KMS worker and whose main-published authority may let the input thread
move the cursor plane directly.  Main switches authority to :main on grabs,
constraints, locks, warps, image changes and output changes.  A single-thread driver
has no worker to route to and ignores the list."
  (when (input-driver-threaded-p driver)
    (let ((copy (copy-list routes)))
      (let ((result (run-input-command driver :cursor-routes
                                       (list :routes copy)
                                       :timeout *input-request-timeout*)))
        (unless (eq (input-result-status result) :ok)
          (error 'input-error :operation "cursor-routes"
                               :detail (input-result-message result))))))
  driver)

(defun submit-input-script (driver events)
  "Run a vector of decoded test events through the worker path and drain their batches.

Used by the differential and coalescing tests: returns the number of events
submitted.  The vector is copied into fresh snapshots before publication."
  (let* ((copy (map 'simple-vector #'copy-raw-event events))
         (result (run-input-command driver :script (list :events copy)
                                    :timeout *input-request-timeout*)))
    (unless (eq (input-result-status result) :ok)
      (error 'input-error :operation "script"
                           :detail (input-result-message result)))
    (or (input-result-value result) 0)))

(defun flush-threaded-input (driver)
  "Dispatch the worker's libinput queue, flush its batch and return after drain."
  (let ((result (run-input-command driver :flush nil :timeout *input-request-timeout*)))
    (unless (eq (input-result-status result) :ok)
      (error 'input-error :operation "flush"
                           :detail (input-result-message result))))
  (drain-threaded-input driver))

(defun request-threaded-broker-open (driver path &key flags)
  "Test seam: ask the worker to perform one broker open and return its result value."
  (let ((result (run-input-command driver :test-broker-open
                                   (list :path (copy-seq path) :flags (or flags 0))
                                   :timeout *input-request-timeout*)))
    (unless (eq (input-result-status result) :ok)
      (error 'input-error :operation "broker-open"
                           :detail (input-result-message result)))
    (input-result-value result)))

(defun request-threaded-broker-close (driver fd)
  "Test seam: ask the worker to perform one broker close and return its result value."
  (let ((result (run-input-command driver :test-broker-close
                                   (list :fd fd)
                                   :timeout *input-request-timeout*)))
    (unless (eq (input-result-status result) :ok)
      (error 'input-error :operation "broker-close"
                           :detail (input-result-message result)))
    (input-result-value result)))
