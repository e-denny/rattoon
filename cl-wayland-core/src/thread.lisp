;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Worker threads, bounded mailboxes, the thread registry and the worker log
;;;; ring (D346).
;;;;
;;;; The threading substrate is deliberately small: a named thread start that
;;;; blocks the termination signals before any worker code runs, a mailbox that
;;;; is a locked bounded FIFO with coalescing slots, a registry with liveness
;;;; timestamps, and a non-blocking log ring drained by the main thread.  There
;;;; is no second reactor and no global compositor lock; a worker receives plain
;;;; values from its inbox and sends plain values back through a mailbox.
;;;;
;;;; bordeaux-threads is the threading layer rather than SBCL's native threads.
;;;; The only implementation-specific code is the live backtrace captured for a
;;;; worker failure, which returns NIL where the implementation cannot take one.

(in-package #:wayland.thread)

(defparameter +worker-signals+
  #+sbcl (list wayland.ffi:+sigusr1+)
  #-sbcl (list wayland.ffi:+sigint+
                wayland.ffi:+sigterm+
                wayland.ffi:+sighup+
                wayland.ffi:+sigchld+
                wayland.ffi:+sigusr1+)
  "The signals every worker thread blocks before running its own code.

On SBCL only SIGUSR1 is blocked.  SBCL's runtime owns its deferrable signal set
(SIGHUP, SIGINT, SIGTERM, SIGCHLD, SIGURG, SIGALRM and the rest) and raises a
fatal error when its SIGURG stop-for-GC handler runs while only part of that set
is blocked -- exactly what a worker inside a foreign call looks like when the
termination and child signals are blocked by hand.  SBCL's interrupt handler is
process-wide, and the reactor's SBCL handler only posts a command, so it is safe
for a worker to receive a termination or reload signal; the main loop applies
it.  SIGUSR1 is outside the deferrable set and stays blocked so the reactor's
signalfd path cannot lose it to a worker.  Other implementations use
ADD-SIGNAL-SOURCE and need all five blocked so a process-directed signal reaches
the descriptor rather than a worker.")

;; The clock is a function so tests can bind a fake one and step liveness and
;; log rate windows without sleeping.  Production always reads the monotonic
;; clock, which cannot jump with a wall-clock adjustment.
(defvar *clock-function* #'wayland.ffi:monotonic-seconds
  "Returns the current monotonic time in seconds.

Bound to a fake clock by the test harness; production uses the monotonic clock.")

(defun current-time ()
  "Seconds on the clock the thread layer is using."
  (funcall *clock-function*))

;;; ---------------------------------------------------------------------------
;;; Conditions and condition snapshots
;;; ---------------------------------------------------------------------------

(define-condition thread-error (error)
  ((detail :initarg :detail :initform nil :reader thread-error-detail))
  (:report (lambda (condition stream)
             (format stream "thread error~@[: ~A~]"
                     (thread-error-detail condition)))))

(defstruct (condition-snapshot
            (:constructor %make-condition-snapshot)
            (:conc-name %snapshot-))
  (thread "" :type string)
  type
  (message "" :type string)
  backtrace
  (time 0d0 :type real))

(defun condition-snapshot-thread (snapshot) (%snapshot-thread snapshot))
(defun condition-snapshot-type (snapshot) (%snapshot-type snapshot))
(defun condition-snapshot-message (snapshot) (%snapshot-message snapshot))
(defun condition-snapshot-backtrace (snapshot) (%snapshot-backtrace snapshot))
(defun condition-snapshot-time (snapshot) (%snapshot-time snapshot))

(defun capture-backtrace (&optional (count 30))
  "Return the calling thread's Lisp backtrace as a string, or NIL.

SBCL can print the live stack, so the worker error handler calls this before the
stack unwinds.  Other implementations return NIL; the condition and message are
still captured."
  #+sbcl
  (handler-case
      (with-output-to-string (stream)
        (let ((*print-right-margin* 120))
          (sb-debug:print-backtrace :stream stream :count count)))
    (error () nil))
  #-sbcl
  (declare (ignore count))
  #-sbcl
  nil)

(defun capture-condition-snapshot (condition &key (thread-name "?") (clock *clock-function*))
  "Capture CONDITION as an immutable snapshot for delivery to the main thread.

THREAD-NAME names the worker that caught it and CLOCK supplies the timestamp.
The condition object itself stays on the worker; only its class name, printed
message, backtrace string and time cross the thread boundary.  Returns the
snapshot."
  (let* ((message (handler-case (princ-to-string condition)
                    (error () "<unprintable condition>")))
         (type (handler-case (class-name (class-of condition))
                 (error () (type-of condition))))
         (backtrace (capture-backtrace)))
    (%make-condition-snapshot :thread thread-name
                              :type type
                              :message message
                              :backtrace backtrace
                              :time (funcall clock))))

;;; ---------------------------------------------------------------------------
;;; Thread registry
;;; ---------------------------------------------------------------------------
;;
;; The registry is process-wide because diagnostics and crash reports read it
;; from wherever they run.  Entries outlive the thread they describe until the
;; session unregisters them, so a dead worker remains visible as "exited with
;; this failure" instead of disappearing.  A name may be registered again once
;; the old entry has exited.

(defstruct (thread-entry
            (:constructor %make-thread-entry)
            (:conc-name %entry-))
  (name "" :type string)
  (kind :worker)
  thread
  clock
  lock
  (started-at 0d0 :type real)
  (beat 0d0 :type real)
  (stopped-at nil)
  (exited-p nil)
  failure
  finish)

(defvar *registry-lock* (bordeaux-threads:make-lock "wayland.thread registry"))
(defvar *thread-registry* (make-hash-table :test #'equal)
  "Thread entries keyed by name; guarded by *REGISTRY-LOCK*.")

(defvar *current-thread-entry* nil
  "The entry for the calling thread when it is a worker started here.")

(defun make-thread-entry-instance (name kind clock thread)
  (let ((now (funcall clock)))
    (%make-thread-entry :name name
                        :kind kind
                        :thread thread
                        :clock clock
                        :lock (bordeaux-threads:make-lock
                               (format nil "~A state" name))
                        :started-at now
                        :beat now
                        :finish (bordeaux-threads:make-semaphore
                                 :name (format nil "~A finish" name)
                                 :count 0))))

(defun thread-entry-name (entry) (%entry-name entry))
(defun thread-entry-kind (entry) (%entry-kind entry))
(defun thread-entry-thread (entry) (%entry-thread entry))
(defun thread-entry-started-at (entry) (%entry-started-at entry))

(defun thread-entry-beat (entry)
  "The last liveness timestamp ENTRY recorded."
  (bordeaux-threads:with-lock-held ((%entry-lock entry))
    (%entry-beat entry)))

(defun thread-entry-stopped-at (entry)
  "When ENTRY's thread finished, or NIL while it has not."
  (bordeaux-threads:with-lock-held ((%entry-lock entry))
    (%entry-stopped-at entry)))

(defun thread-entry-exited-p (entry)
  "True once ENTRY's thread function has returned or failed."
  (bordeaux-threads:with-lock-held ((%entry-lock entry))
    (%entry-exited-p entry)))

(defun thread-entry-alive-p (entry)
  "True while ENTRY's thread is still running."
  (let ((thread (thread-entry-thread entry)))
    (and thread
         (not (thread-entry-exited-p entry))
         (bordeaux-threads:thread-alive-p thread))))

(defun thread-entry-failure (entry)
  "The condition snapshot ENTRY's worker captured, or NIL."
  (bordeaux-threads:with-lock-held ((%entry-lock entry))
    (%entry-failure entry)))

(defun resolve-thread-entry (designator)
  "The THREAD-ENTRY named by DESIGNATOR, which may be an entry or a name."
  (cond
    ((typep designator 'thread-entry) designator)
    ((stringp designator) (find-thread-entry designator))
    (t nil)))

(defun find-thread-entry (name)
  "The registered entry called NAME, or NIL."
  (bordeaux-threads:with-lock-held (*registry-lock*)
    (gethash name *thread-registry*)))

(defun list-thread-entries ()
  "Every registered thread entry, sorted by name for stable diagnostics."
  (let ((entries (bordeaux-threads:with-lock-held (*registry-lock*)
                   (loop for entry being the hash-values of *thread-registry*
                         collect entry))))
    (sort entries #'string< :key #'thread-entry-name)))

(defun register-thread-entry (entry)
  "Put ENTRY in the registry, refusing to replace a live thread of the same name."
  (bordeaux-threads:with-lock-held (*registry-lock*)
    (let ((existing (gethash (%entry-name entry) *thread-registry*)))
      (when (and existing (thread-entry-alive-p existing))
        (error 'thread-error
               :detail (format nil "a live thread named ~S is already registered"
                               (%entry-name entry))))
      (setf (gethash (%entry-name entry) *thread-registry*) entry)))
  entry)

(defun unregister-thread (designator)
  "Remove DESIGNATOR (an entry or name) from the registry and return it.

When DESIGNATOR is an entry and the registry now holds a newer entry under the
same name, the newer entry is left alone; this is the race between an old
worker's cleanup and a replacement worker starting under the same name."
  (let* ((entry (and (typep designator 'thread-entry) designator))
         (name (if entry (%entry-name entry) designator)))
    (bordeaux-threads:with-lock-held (*registry-lock*)
      (let ((current (gethash name *thread-registry*)))
        (when (and current (or (null entry) (eq current entry)))
          (remhash name *thread-registry*)
          current)))))

(defun current-thread-entry ()
  "The registry entry for the calling thread, or NIL when it is not registered."
  (or *current-thread-entry*
      (let ((current (bordeaux-threads:current-thread)))
        (dolist (entry (list-thread-entries))
          (when (eq (%entry-thread entry) current)
            (return entry))))))

(defun register-main-thread (&optional (name "rattoon-main") (kind :main))
  "Register the calling thread under NAME and return its entry.

A session calls this once at startup so diagnostics and the stall guard have a
liveness timestamp for the main thread beside the worker entries.  Calling it
again for the same thread and name refreshes the beat and returns the same
entry; a previous exited entry under the name is replaced."
  (let ((current (bordeaux-threads:current-thread))
        (existing (find-thread-entry name)))
    (when (and existing
               (eq (%entry-thread existing) current)
               (not (thread-entry-exited-p existing)))
      (touch-thread existing)
      (return-from register-main-thread existing))
    (let ((entry (make-thread-entry-instance name kind *clock-function* current)))
      (register-thread-entry entry)
      (touch-thread entry)
      entry)))

(defun touch-thread (designator &optional time)
  "Record a liveness timestamp for DESIGNATOR (an entry or name) and return it.

TIME defaults to the thread's clock.  An exited entry is not updated: its last
timestamp is when it stopped, which is what a stall report should show."
  (let ((entry (resolve-thread-entry designator)))
    (when entry
      (bordeaux-threads:with-lock-held ((%entry-lock entry))
        (unless (%entry-exited-p entry)
          (setf (%entry-beat entry) (or time (funcall (%entry-clock entry))))))
      (thread-entry-beat entry))))

(defun thread-liveness (designator &optional now)
  "Seconds since DESIGNATOR last touched its beat, or NIL when unknown.

NOW defaults to the entry's own clock, so a test binding a fake clock sees the
same time the thread recorded."
  (let ((entry (resolve-thread-entry designator)))
    (when entry
      (let ((beat (thread-entry-beat entry)))
        (when beat
          (- (or now (funcall (%entry-clock entry))) beat))))))

(defun dump-thread-registry (&optional (stream *standard-output*))
  "Write one readable line per registered thread and return NIL.

A crash report or diagnostics command can call this to show which threads
existed, whether they were alive, how stale their beats were and what condition
stopped a failed worker."
  (format stream "threads:~%")
  (dolist (entry (list-thread-entries))
    (let ((failure (thread-entry-failure entry)))
      (format stream "  ~A (~(~A~)) ~A beat ~,3F~@[ (~,3Fs ago)~]~@[ failure ~A~]~%"
              (thread-entry-name entry)
              (thread-entry-kind entry)
              (if (thread-entry-alive-p entry) "alive" "exited")
              (thread-entry-beat entry)
              (let ((age (thread-liveness entry)))
                (and age (>= age 0) age))
              (and failure (condition-snapshot-message failure)))))
  nil)

;;; ---------------------------------------------------------------------------
;;; Thread start, join and failure capture
;;; ---------------------------------------------------------------------------
;;
;; Every condition that escapes a worker body is caught while the stack is
;; live, recorded in both the registry entry and (when the caller supplied one)
;; a delivery mailbox, and the thread is finalized without reaching the
;; debugger.  The function a worker runs receives its entry so it can call
;; TOUCH-THREAD at its own checkpoints and read the worker's own name.

(defun start-thread (name function
                     &key (kind :worker)
                          (block-signals +worker-signals+)
                          failure-mailbox
                          (clock *clock-function*))
  "Start a named worker thread running FUNCTION with its entry and return the entry.

NAME is the thread's name in the registry and the native thread name.  Before
FUNCTION runs, the thread blocks BLOCK-SIGNALS (see +WORKER-SIGNALS+, which on
SBCL is only SIGUSR1 so the runtime's deferrable signals are left alone) and
records its start time.  A condition that escapes FUNCTION is captured with
a live backtrace into THREAD-ENTRY-FAILURE and, when FAILURE-MAILBOX is given,
offered to that mailbox as one plain CONDITION-SNAPSHOT; the worker then exits
normally instead of entering a debugger.  CLOCK supplies all timestamps taken
by this worker, so a deterministic test can bind a fake clock here."
  (check-type name string)
  (when (zerop (length name))
    (error 'thread-error :detail "a thread name cannot be empty"))
  (let ((entry (make-thread-entry-instance name kind clock nil))
        (thread nil))
    (register-thread-entry entry)
    (handler-case
        (setf thread
              (bordeaux-threads:make-thread
               (lambda ()
                 (when block-signals
                   (apply #'wayland.ffi:block-signals block-signals))
                 (let ((*current-thread-entry* entry))
                   (bordeaux-threads:with-lock-held ((%entry-lock entry))
                     (unless (%entry-thread entry)
                       (setf (%entry-thread entry) (bordeaux-threads:current-thread)))
                     (setf (%entry-beat entry) (funcall (%entry-clock entry))))
                   (unwind-protect
                        (let ((failure nil))
                          (block body
                            (handler-bind
                                ((condition
                                  (lambda (condition)
                                    (setf failure
                                          (capture-condition-snapshot
                                           condition
                                           :thread-name name
                                           :clock (%entry-clock entry)))
                                    (return-from body nil))))
                              (funcall function entry)))
                          (when failure
                            (bordeaux-threads:with-lock-held ((%entry-lock entry))
                              (setf (%entry-failure entry) failure))
                            (when failure-mailbox
                              (ignore-errors
                                (mailbox-enqueue failure-mailbox failure)))))
                     (bordeaux-threads:with-lock-held ((%entry-lock entry))
                       (setf (%entry-stopped-at entry) (funcall (%entry-clock entry))
                             (%entry-exited-p entry) t))
                     (bordeaux-threads:signal-semaphore (%entry-finish entry)))))
               :name name))
      (error (condition)
        (unregister-thread entry)
        (error condition)))
    (bordeaux-threads:with-lock-held ((%entry-lock entry))
      (unless (%entry-thread entry)
        (setf (%entry-thread entry) thread)))
    entry))

(defun join-thread (designator &key timeout)
  "Wait up to TIMEOUT seconds for DESIGNATOR to finish, returning true if it did.

TIMEOUT NIL waits until the thread finishes.  A timeout returns NIL and leaves
the worker running and joinable later; the substrate never destroys a thread,
because a worker stuck in a foreign call is not made safe by terminating it.
The finish semaphore is signaled by the worker's own wrapper just before the
native thread exits, so a successful wait can join the native thread without
blocking."
  (let ((entry (resolve-thread-entry designator)))
    (when entry
      (let ((thread (thread-entry-thread entry)))
        (cond
          ((null thread) nil)
          ((not (bordeaux-threads:thread-alive-p thread))
           (ignore-errors (bordeaux-threads:join-thread thread))
           t)
          ((and timeout (<= timeout 0))
           nil)
          ((bordeaux-threads:wait-on-semaphore (%entry-finish entry) :timeout timeout)
           (ignore-errors (bordeaux-threads:join-thread thread))
           t)
          (t nil))))))

;;; ---------------------------------------------------------------------------
;;; Mailboxes
;;; ---------------------------------------------------------------------------
;;
;; A mailbox is a bounded FIFO plus one latest-wins coalescing slot per key.
;; The key is a device or stream name; a coalescing enqueue replaces the
;; pending value in its existing slot instead of appending.  Any non-coalescing
;; enqueue is a barrier: it clears the coalescing slots, so a motion after a
;; button or key never collapses across that event.  Every item still in the
;; queue is either an event that has not been coalesced or the latest value of
;; its key; keys, buttons and touch events are never silently dropped.
;;
;; The mailbox owns a non-blocking eventfd as its wake source.  A main cycle can
;; register it with the reactor; a worker loop can use MAILBOX-RECEIVE, which
;; waits on a condition variable without polling.  Sends are non-blocking and
;; return a status; MAILBOX-ENQUEUE-WAIT is the bounded-wait variant for a
;; caller that is willing to wait for space.

(defstruct (mailbox
            (:constructor %make-mailbox)
            (:conc-name %mailbox-))
  (name "mailbox" :type string)
  (capacity 64 :type fixnum)
  items
  (head 0 :type fixnum)
  (count 0 :type fixnum)
  coalesce-slots
  lock
  (wake-fd -1 :type fixnum)
  (closed-p nil)
  (enqueued 0 :type fixnum)
  (dequeued 0 :type fixnum)
  (coalesced 0 :type fixnum)
  (dropped 0 :type fixnum)
  (high-water 0 :type fixnum)
  (space-waiters 0 :type fixnum)
  (data-waiters 0 :type fixnum)
  space-semaphore
  data-semaphore)

(defun make-mailbox (&key (capacity 64) (name "mailbox"))
  "Make a bounded mailbox of CAPACITY items with an eventfd wake source.

CAPACITY must be positive.  NAME labels the mailbox in diagnostics and in
lock/semaphore names.  The mailbox owns the eventfd until CLOSE-MAILBOX; use
MAILBOX-WAKE-FD to register it with a reactor before closing."
  (check-type capacity fixnum)
  (check-type name string)
  (unless (plusp capacity)
    (error 'thread-error :detail (format nil "mailbox capacity must be positive, not ~D" capacity)))
  (%make-mailbox :name name
                 :capacity capacity
                 :items (make-array capacity :initial-element nil)
                 :coalesce-slots (make-hash-table :test #'equal)
                 :lock (bordeaux-threads:make-lock (format nil "mailbox ~A" name))
                 :wake-fd (wayland.ffi:make-event-fd)
                 :space-semaphore (bordeaux-threads:make-semaphore
                                   :name (format nil "~A space" name)
                                   :count 0)
                 :data-semaphore (bordeaux-threads:make-semaphore
                                  :name (format nil "~A data" name)
                                  :count 0)))

(defun mailbox-name (mailbox) (%mailbox-name mailbox))
(defun mailbox-capacity (mailbox) (%mailbox-capacity mailbox))
(defun mailbox-wake-fd (mailbox) (%mailbox-wake-fd mailbox))

(defun mailbox-closed-p (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-closed-p mailbox)))

(defun mailbox-depth (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-count mailbox)))

(defun mailbox-high-water (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-high-water mailbox)))

(defun mailbox-enqueued-count (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-enqueued mailbox)))

(defun mailbox-dequeued-count (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-dequeued mailbox)))

(defun mailbox-coalesced-count (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-coalesced mailbox)))

(defun mailbox-dropped-count (mailbox)
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (%mailbox-dropped mailbox)))

(defun mailbox-statistics (mailbox)
  "Return one plain plist snapshot of MAILBOX's depth, high-water and counters.

The snapshot is taken under the mailbox lock so diagnostics can read depth and
high-water together without another thread moving the queue between fields.  It
is safe to call on a closed mailbox: depth and counters remain readable.  Keys
are :NAME, :CAPACITY, :DEPTH, :HIGH-WATER, :ENQUEUED, :DEQUEUED, :COALESCED,
:DROPPED and :CLOSED-P."
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (list :name (%mailbox-name mailbox)
          :capacity (%mailbox-capacity mailbox)
          :depth (%mailbox-count mailbox)
          :high-water (%mailbox-high-water mailbox)
          :enqueued (%mailbox-enqueued mailbox)
          :dequeued (%mailbox-dequeued mailbox)
          :coalesced (%mailbox-coalesced mailbox)
          :dropped (%mailbox-dropped mailbox)
          :closed-p (%mailbox-closed-p mailbox))))

(defun %mailbox-signal-wake (mailbox)
  ;; Called with the mailbox lock held: the fd cannot be closed concurrently by
  ;; CLOSE-MAILBOX while a signal is in flight.
  (let ((fd (%mailbox-wake-fd mailbox)))
    (when (>= fd 0)
      (ignore-errors (wayland.ffi:signal-event-fd fd)))))

(defun %mailbox-try-enqueue (mailbox value coalesce-key)
  ;; Lock held.  Returns (values status wake-p); status is :ENQUEUED,
  ;; :COALESCED, :FULL or :CLOSED.
  (cond
    ((%mailbox-closed-p mailbox)
     (values :closed nil))
    (coalesce-key
     (multiple-value-bind (index found)
         (gethash coalesce-key (%mailbox-coalesce-slots mailbox))
       (cond
         (found
          (setf (aref (%mailbox-items mailbox) index) value)
          (incf (%mailbox-coalesced mailbox))
          (values :coalesced t))
         ((>= (%mailbox-count mailbox) (%mailbox-capacity mailbox))
          (incf (%mailbox-dropped mailbox))
          (values :full nil))
         (t
          (let* ((capacity (%mailbox-capacity mailbox))
                 (index (mod (+ (%mailbox-head mailbox) (%mailbox-count mailbox))
                             capacity)))
            (setf (aref (%mailbox-items mailbox) index) value)
            (setf (gethash coalesce-key (%mailbox-coalesce-slots mailbox)) index)
            (incf (%mailbox-count mailbox))
            (incf (%mailbox-enqueued mailbox))
            (when (> (%mailbox-count mailbox) (%mailbox-high-water mailbox))
              (setf (%mailbox-high-water mailbox) (%mailbox-count mailbox)))
            (values :enqueued t))))))
    (t
     (if (>= (%mailbox-count mailbox) (%mailbox-capacity mailbox))
         (progn
           (incf (%mailbox-dropped mailbox))
           (values :full nil))
         (let* ((capacity (%mailbox-capacity mailbox))
                (index (mod (+ (%mailbox-head mailbox) (%mailbox-count mailbox))
                            capacity)))
           ;; A non-coalescing item closes the epoch: later motions must not
           ;; replace anything queued before this event.
           (clrhash (%mailbox-coalesce-slots mailbox))
           (setf (aref (%mailbox-items mailbox) index) value)
           (incf (%mailbox-count mailbox))
           (incf (%mailbox-enqueued mailbox))
           (when (> (%mailbox-count mailbox) (%mailbox-high-water mailbox))
             (setf (%mailbox-high-water mailbox) (%mailbox-count mailbox)))
           (values :enqueued t))))))

(defun mailbox-enqueue (mailbox value &key coalesce-key)
  "Offer VALUE to MAILBOX without waiting and return the acceptance status.

COALESCE-KEY, when non-NIL, names a device or stream whose pending value this
replaces if one is queued in the current epoch; otherwise VALUE appends to the
FIFO and clears every coalescing slot (the barrier rule).  Returns :ENQUEUED,
:COALESCED, :CLOSED or :FULL.  A full mailbox refuses the value and counts it
in MAILBOX-DROPPED-COUNT; it never evicts queued events."
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (multiple-value-bind (status wake)
        (%mailbox-try-enqueue mailbox value coalesce-key)
      (when (or (eq status :enqueued) (eq status :coalesced))
        (when wake
          (%mailbox-signal-wake mailbox))
        (when (eq status :enqueued)
          (let ((waiters (%mailbox-data-waiters mailbox)))
            (when (plusp waiters)
              (bordeaux-threads:signal-semaphore
               (%mailbox-data-semaphore mailbox) :count waiters)))))
      status)))

(defun mailbox-enqueue-wait (mailbox value &key coalesce-key timeout)
  "Offer VALUE to MAILBOX, waiting up to TIMEOUT seconds for space.

Returns :ENQUEUED, :COALESCED, :CLOSED or :FULL.  TIMEOUT NIL waits until the
value is accepted or the mailbox closes; zero tries once.  Waiting releases the
mailbox lock around the semaphore, so the consumer is never blocked by a waiting
producer."
  (let ((deadline (when timeout
                    (+ (wayland.ffi:monotonic-seconds) (max 0 timeout)))))
    (loop
      (let ((outcome nil) (waiting-p nil) (remaining nil))
        (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
          (multiple-value-bind (status wake)
              (%mailbox-try-enqueue mailbox value coalesce-key)
            (cond
              ((or (eq status :enqueued) (eq status :coalesced))
               (when wake
                 (%mailbox-signal-wake mailbox))
               (when (eq status :enqueued)
                 (let ((waiters (%mailbox-data-waiters mailbox)))
                   (when (plusp waiters)
                     (bordeaux-threads:signal-semaphore
                      (%mailbox-data-semaphore mailbox) :count waiters))))
               (setf outcome status))
              ((eq status :closed)
               (setf outcome :closed))
              ((and deadline (>= (wayland.ffi:monotonic-seconds) deadline))
               (incf (%mailbox-dropped mailbox))
               (setf outcome :full))
              (t
               (incf (%mailbox-space-waiters mailbox))
               (setf waiting-p t
                     remaining (when deadline
                                 (max 0.0 (- deadline (wayland.ffi:monotonic-seconds)))))))))
        (when outcome
          (return outcome))
        (when waiting-p
          (bordeaux-threads:wait-on-semaphore
           (%mailbox-space-semaphore mailbox) :timeout remaining)
          (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
            (decf (%mailbox-space-waiters mailbox))))))))

(defun mailbox-drain (mailbox)
  "Remove and return every queued value in MAILBOX, oldest first.

The coalescing slots are cleared with the queue, and waiting producers are
woken.  A closed mailbox still drains whatever was accepted before it closed;
only after the drain does it read empty."
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (let ((count (%mailbox-count mailbox)))
      (if (zerop count)
          nil
          (let* ((capacity (%mailbox-capacity mailbox))
                 (items (%mailbox-items mailbox))
                 (head (%mailbox-head mailbox))
                 (result (loop for index below count
                               collect (aref items (mod (+ head index) capacity)))))
            (loop for index below count
                  do (setf (aref items (mod (+ head index) capacity)) nil))
            (setf (%mailbox-head mailbox) 0
                  (%mailbox-count mailbox) 0)
            (clrhash (%mailbox-coalesce-slots mailbox))
            (incf (%mailbox-dequeued mailbox) count)
            (let ((waiters (%mailbox-space-waiters mailbox)))
              (when (plusp waiters)
                (bordeaux-threads:signal-semaphore
                 (%mailbox-space-semaphore mailbox) :count waiters)))
            result)))))

(defun mailbox-receive (mailbox &key timeout)
  "Wait for one value from MAILBOX and return (values VALUE FOUND-P).

Removes the oldest queued value and returns it with true.  Returns (values NIL
NIL) when TIMEOUT expires, or when the mailbox is closed and empty.  This is
the worker-side receive: it blocks on the mailbox's data semaphore rather than
polling its wake fd."
  (let ((deadline (when timeout
                    (+ (wayland.ffi:monotonic-seconds) (max 0 timeout)))))
    (loop
      (let ((value nil) (outcome nil) (waiting-p nil) (remaining nil))
        (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
          (cond
            ((plusp (%mailbox-count mailbox))
             (let* ((capacity (%mailbox-capacity mailbox))
                    (items (%mailbox-items mailbox))
                    (head (%mailbox-head mailbox)))
               (setf value (aref items head)
                     (aref items head) nil
                     (%mailbox-head mailbox) (mod (1+ head) capacity))
               (decf (%mailbox-count mailbox))
               ;; A partial remove starts a new epoch: a later motion cannot
               ;; collapse into a slot that has already been handed to the worker.
               (clrhash (%mailbox-coalesce-slots mailbox))
               (incf (%mailbox-dequeued mailbox))
               (let ((waiters (%mailbox-space-waiters mailbox)))
                 (when (plusp waiters)
                   (bordeaux-threads:signal-semaphore
                    (%mailbox-space-semaphore mailbox) :count waiters)))
               (setf outcome :value)))
            ((%mailbox-closed-p mailbox)
             (setf outcome :closed))
            ((and deadline (>= (wayland.ffi:monotonic-seconds) deadline))
             (setf outcome :timeout))
            (t
             (incf (%mailbox-data-waiters mailbox))
             (setf waiting-p t
                   remaining (when deadline
                               (max 0.0 (- deadline (wayland.ffi:monotonic-seconds))))))))
        (cond
          ((eq outcome :value) (return (values value t)))
          ((member outcome '(:closed :timeout)) (return (values nil nil)))
          (waiting-p
           (bordeaux-threads:wait-on-semaphore
            (%mailbox-data-semaphore mailbox) :timeout remaining)
           (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
             (decf (%mailbox-data-waiters mailbox)))))))))

(defun close-mailbox (mailbox)
  "Close MAILBOX: refuse new sends, wake waiters and close the wake eventfd.

Values already queued remain drainable.  Closing twice is harmless.  Remove
any reactor source that registered MAILBOX-WAKE-FD before closing it."
  (bordeaux-threads:with-lock-held ((%mailbox-lock mailbox))
    (unless (%mailbox-closed-p mailbox)
      (setf (%mailbox-closed-p mailbox) t)
      (when (>= (%mailbox-wake-fd mailbox) 0)
        (wayland.ffi:close-fd (%mailbox-wake-fd mailbox))
        (setf (%mailbox-wake-fd mailbox) -1))
      (let ((data-waiters (%mailbox-data-waiters mailbox))
            (space-waiters (%mailbox-space-waiters mailbox)))
        (when (plusp data-waiters)
          (bordeaux-threads:signal-semaphore
           (%mailbox-data-semaphore mailbox) :count data-waiters))
        (when (plusp space-waiters)
          (bordeaux-threads:signal-semaphore
           (%mailbox-space-semaphore mailbox) :count space-waiters)))))
  mailbox)

;;; ---------------------------------------------------------------------------
;;; Worker log ring
;;; ---------------------------------------------------------------------------
;;
;; Workers cannot write to the shared log stream: SRV:LOG-MESSAGE formats and
;; flushes to a stream that belongs to the main thread.  A worker formats one
;; line into this bounded ring and returns; the main thread drains the ring and
;; passes each record to the logger.  Per-source rate limiting and the bounded
;; ring mean a worker looping on a failure cannot spend the main thread's time
;; or the terminal's scrollback in log output.

(defparameter *worker-log-capacity* 256
  "How many formatted worker log lines the ring holds before evicting the oldest.")

(defparameter *worker-log-rate-limit* 32
  "How many lines one source may queue in one rate window.")

(defparameter *worker-log-rate-window* 1.0d0
  "The length of the per-source rate window in seconds.")

(defvar *worker-log-lock* (bordeaux-threads:make-lock "wayland.thread log ring"))
(defvar *worker-log-records* (make-array *worker-log-capacity* :initial-element nil))
(defvar *worker-log-head* 0)
(defvar *worker-log-count* 0)
(defvar *worker-log-rates* (make-hash-table :test #'equal))
(defvar *worker-log-dropped* 0)

(defstruct (log-record
            (:constructor %make-log-record)
            (:conc-name %log-record-))
  (level :info)
  (source "" :type string)
  (text "" :type string)
  (time 0d0 :type real))

(defun log-record-level (record) (%log-record-level record))
(defun log-record-source (record) (%log-record-source record))
(defun log-record-text (record) (%log-record-text record))
(defun log-record-time (record) (%log-record-time record))

(defun worker-log-depth ()
  "How many records are currently waiting in the worker log ring."
  (bordeaux-threads:with-lock-held (*worker-log-lock*)
    *worker-log-count*))

(defun worker-log-dropped-count ()
  "How many worker log lines were refused or evicted since the last clear."
  (bordeaux-threads:with-lock-held (*worker-log-lock*)
    *worker-log-dropped*))

(defun %worker-log-source ()
  (let ((entry (current-thread-entry)))
    (or (and entry (thread-entry-name entry))
        (bordeaux-threads:thread-name (bordeaux-threads:current-thread))
        "worker")))

(defun %worker-log-insert-locked (record)
  (let* ((capacity (length *worker-log-records*))
         (records *worker-log-records*))
    (cond
      ((zerop capacity)
       (incf *worker-log-dropped*))
      ((< *worker-log-count* capacity)
       (setf (aref records (mod (+ *worker-log-head* *worker-log-count*) capacity))
             record)
       (incf *worker-log-count*))
      (t
       ;; The ring is full: overwrite the oldest record so the newest failure
       ;; context survives, and count the eviction as dropped.
       (setf (aref records *worker-log-head*) record
             *worker-log-head* (mod (1+ *worker-log-head*) capacity))
       (incf *worker-log-dropped*))))
  record)

(defun log-worker-message (level control &rest arguments)
  "Format a worker log line and offer it to the main-thread log ring.

Safe from any thread and non-blocking in the sense that it never waits on I/O or
the main loop: it takes the ring lock, applies the per-source rate limit, and
returns true when the record was queued and NIL when it was dropped.  The
source name is the calling thread's registry name.  The main thread drains the
ring with DRAIN-WORKER-LOG-RING and writes through its own logger."
  (let* ((now (current-time))
         (source (%worker-log-source))
         (text (handler-case (apply #'format nil control arguments)
                 (error () "worker log message could not be formatted"))))
    (bordeaux-threads:with-lock-held (*worker-log-lock*)
      (let* ((rates *worker-log-rates*)
             (state (gethash source rates))
             (window-start (if state (car state) now))
             (count (if state (cdr state) 0)))
        (when (> (- now window-start) *worker-log-rate-window*)
          (setf window-start now count 0))
        (if (>= count *worker-log-rate-limit*)
            (progn
              (setf (gethash source rates) (cons window-start count))
              (incf *worker-log-dropped*)
              nil)
            (progn
              (setf (gethash source rates) (cons window-start (1+ count)))
              (%worker-log-insert-locked
               (%make-log-record :level level
                                 :source source
                                 :text text
                                 :time now))
              t))))))

(defun drain-worker-log-ring (&key emit)
  "Remove all queued worker log records and return them, oldest first.

When EMIT is a function it is called once per record, in order, after the ring
is emptied and outside the ring lock; the caller typically passes a closure
that writes to the session's logger.  The per-source rate windows are not reset
by a drain, so a drain every frame still rate-limits a noisy worker."
  (let (records)
    (bordeaux-threads:with-lock-held (*worker-log-lock*)
      (let* ((capacity (length *worker-log-records*))
             (count *worker-log-count*)
             (head *worker-log-head*))
        (setf records (loop for index below count
                            collect (aref *worker-log-records*
                                          (mod (+ head index) capacity)))
              *worker-log-records* (make-array capacity :initial-element nil)
              *worker-log-count* 0
              *worker-log-head* 0)))
    (when emit
      (dolist (record records)
        (funcall emit record)))
    records))

(defun clear-worker-log-ring ()
  "Empty the worker log ring, reset rate windows and dropped count, and return NIL.

A test or a new session calls this to start from a clean ring; production
sessions drain instead so rate limiting spans the whole session."
  (bordeaux-threads:with-lock-held (*worker-log-lock*)
    (setf *worker-log-records*
          (make-array (max 1 *worker-log-capacity*) :initial-element nil)
          *worker-log-head* 0
          *worker-log-count* 0
          *worker-log-rates* (make-hash-table :test #'equal)
          *worker-log-dropped* 0))
  nil)
