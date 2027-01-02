;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; wayland.thread: mailboxes, worker start/join, condition capture, the thread
;;;; registry, the worker log ring and the deterministic test harness (D346).

(in-package #:cl-user)

(uiop:define-package #:wayland.test.thread
  (:use #:cl #:rove)
  (:documentation "Tests for the worker/mailbox substrate in wayland.thread.")
  (:local-nicknames
   (:thread :wayland.thread)
   (:ffi :wayland.ffi)
   (:rt :wayland.reactor)
   (:srv :wayland.server)
   (:bt :bordeaux-threads)
   (:harness :wayland.test.thread-harness)))

(in-package #:wayland.test.thread)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defmacro with-mailbox ((var &rest arguments) &body body)
  `(let ((,var (thread:make-mailbox ,@arguments)))
     (unwind-protect (progn ,@body)
       (thread:close-mailbox ,var))))

(defun cleanup-thread (entry)
  "Join ENTRY for a bounded time and unregister it so one test cannot leak a name."
  (when entry
    (ignore-errors (thread:join-thread entry :timeout 1.0))
    (ignore-errors (thread:unregister-thread entry))))

;;; ---------------------------------------------------------------------------
;;; Mailboxes
;;; ---------------------------------------------------------------------------

(deftest mailbox-keeps-fifo-order-and-drains-once
  (with-mailbox (mailbox :capacity 8 :name "fifo")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :a)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :b)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :c)))
    (ok (= 3 (thread:mailbox-depth mailbox)))
    (ok (= 3 (thread:mailbox-high-water mailbox)))
    (ok (equal '(:a :b :c) (thread:mailbox-drain mailbox)))
    (ok (= 0 (thread:mailbox-depth mailbox)))
    (ok (null (thread:mailbox-drain mailbox)) "a drained mailbox is empty")
    (ok (= 3 (thread:mailbox-enqueued-count mailbox)))
    (ok (= 3 (thread:mailbox-dequeued-count mailbox)))
    (ok (equal '(:c :d)
               (progn (thread:mailbox-enqueue mailbox :c)
                      (thread:mailbox-enqueue mailbox :d)
                      (thread:mailbox-drain mailbox)))
        "a mailbox remains usable after a drain")
    (let ((stats (thread:mailbox-statistics mailbox)))
      (ok (string= "fifo" (getf stats :name)))
      (ok (= 8 (getf stats :capacity)))
      (ok (= 3 (getf stats :high-water)))
      (ok (= 5 (getf stats :enqueued)))
      (ok (= 5 (getf stats :dequeued)))
      (ok (= 0 (getf stats :depth)))
      (ok (null (getf stats :closed-p))))))

(deftest mailbox-bounds-its-queue-and-wakes-a-waiting-sender
  (with-mailbox (mailbox :capacity 2 :name "bounded")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :one)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :two)))
    (ok (eq :full (thread:mailbox-enqueue mailbox :three)))
    (ok (= 1 (thread:mailbox-dropped-count mailbox)))
    (ok (= 2 (thread:mailbox-depth mailbox)))
    (ok (equal '(:one :two) (thread:mailbox-drain mailbox)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :four))))
  ;; A coalescing slot can still be replaced while the FIFO is otherwise full:
  ;; nothing new is added to the queue, so no bound is broken.
  (with-mailbox (mailbox :capacity 1 :name "full-coalesce")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox "motion-1" :coalesce-key :pointer)))
    (ok (eq :coalesced (thread:mailbox-enqueue mailbox "motion-2" :coalesce-key :pointer)))
    (ok (equal '("motion-2") (thread:mailbox-drain mailbox))))
  ;; A waiting sender blocks only while the mailbox is full and resumes on drain.
  (with-mailbox (mailbox :capacity 1 :name "backpressure")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :first)))
    (let ((result :unset) (entry nil))
      (unwind-protect
           (progn
             (setf entry
                   (thread:start-thread
                    "backpressure-sender"
                    (lambda (entry)
                      (declare (ignore entry))
                      (setf result
                            (thread:mailbox-enqueue-wait mailbox :second :timeout 2.0)))
                    :kind :test))
             (sleep 0.1)
             (ok (eq result :unset) "the sender is still waiting while the mailbox is full")
             (ok (equal '(:first) (thread:mailbox-drain mailbox)))
             (ok (thread:join-thread entry :timeout 1.0))
             (ok (eq result :enqueued) "draining the mailbox wakes the waiting sender")
             (ok (equal '(:second) (thread:mailbox-drain mailbox))))
        (cleanup-thread entry))))
  (with-mailbox (mailbox :capacity 1 :name "full-wait-timeout")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :item)))
    (ok (eq :full (thread:mailbox-enqueue-wait mailbox :other :timeout 0.01)))))

(deftest mailbox-coalesces-latest-per-stream-without-crossing-a-barrier
  (with-mailbox (mailbox :capacity 8 :name "coalesce")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox "pos-1" :coalesce-key :pointer)))
    (ok (eq :coalesced (thread:mailbox-enqueue mailbox "pos-2" :coalesce-key :pointer)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox "key-a")))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox "pos-3" :coalesce-key :pointer))
        "a motion after a non-motion event starts a new slot")
    (ok (eq :coalesced (thread:mailbox-enqueue mailbox "pos-4" :coalesce-key :pointer)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox "touch-1" :coalesce-key :touch)))
    (ok (eq :coalesced (thread:mailbox-enqueue mailbox "touch-2" :coalesce-key :touch)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox "key-b")))
    (ok (equal '("pos-2" "key-a" "pos-4" "touch-2" "key-b")
               (thread:mailbox-drain mailbox))
        "non-motion events keep their order and are never coalesced")
    (ok (= 3 (thread:mailbox-coalesced-count mailbox)))
    (ok (= 5 (thread:mailbox-enqueued-count mailbox)))
    (ok (eq :enqueued
            (thread:mailbox-enqueue mailbox "after-drain" :coalesce-key :pointer))
        "a drain clears the coalescing slots as well as the queue")
    (ok (eq :coalesced
            (thread:mailbox-enqueue mailbox "after-drain-2" :coalesce-key :pointer)))
    (ok (equal '("after-drain-2") (thread:mailbox-drain mailbox)))))

(deftest mailbox-wakes-a-waiting-reactor-without-other-work
  (let ((mailbox (thread:make-mailbox :capacity 4 :name "wake-up"))
        (reactor nil)
        (sender nil))
    (unwind-protect
         (progn
           (setf reactor (rt:make-reactor))
           (let ((woke nil)
                 (start (rt:monotonic-now)))
             (rt:add-source reactor (thread:mailbox-wake-fd mailbox)
                            :on-readable
                            (lambda (source events)
                              (declare (ignore source events))
                              (ffi:read-event-fd (thread:mailbox-wake-fd mailbox))
                              (setf woke t)))
             (setf sender
                   (bt:make-thread
                    (lambda ()
                      (sleep 0.03)
                      (thread:mailbox-enqueue mailbox :woken))
                    :name "mailbox-waker"))
             (rt:run-once reactor :timeout 2.0)
             (bt:join-thread sender)
             (setf sender nil)
             (ok woke "the mailbox wake fd made the reactor return with no other source")
             (ok (< (- (rt:monotonic-now) start) 0.8)
                 "the wakeup did not wait for the reactor's timeout")
             (ok (equal '(:woken) (thread:mailbox-drain mailbox)))))
      (when sender (ignore-errors (bt:join-thread sender)))
      (when reactor (rt:close-reactor reactor))
      (thread:close-mailbox mailbox))))

(deftest mailbox-drains-pending-items-during-shutdown
  (with-mailbox (mailbox :capacity 4 :name "close-drain")
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :one)))
    (ok (eq :enqueued (thread:mailbox-enqueue mailbox :two)))
    (thread:close-mailbox mailbox)
    (ok (thread:mailbox-closed-p mailbox))
    (ok (eq :closed (thread:mailbox-enqueue mailbox :three)))
    (ok (equal '(:one :two) (thread:mailbox-drain mailbox))
        "closing refuses new items but leaves pending ones drainable")
    (ok (thread:close-mailbox mailbox) "closing twice is harmless"))
  ;; A worker loop blocked in MAILBOX-RECEIVE wakes on close, drains what was
  ;; queued before it and exits rather than hanging the shutdown.
  (let ((inbox (thread:make-mailbox :capacity 4 :name "shutdown-inbox"))
        (received nil)
        (entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (thread:start-thread
                  "shutdown-receiver"
                  (lambda (entry)
                    (declare (ignore entry))
                    (loop
                      (multiple-value-bind (value found-p)
                          (thread:mailbox-receive inbox :timeout 2.0)
                        (unless found-p (return))
                        (push value received))))
                  :kind :test))
           (ok (eq :enqueued (thread:mailbox-enqueue inbox :one)))
           (ok (eq :enqueued (thread:mailbox-enqueue inbox :two)))
           (thread:close-mailbox inbox)
           (ok (thread:join-thread entry :timeout 1.0)
               "a receiver loop exits after the mailbox closes")
           (ok (equal '(:one :two) (reverse received))))
      (cleanup-thread entry)
      (thread:close-mailbox inbox))))

;;; ---------------------------------------------------------------------------
;;; Threads, signals and failures
;;; ---------------------------------------------------------------------------

(deftest worker-keeps-sbcl-deferrable-signals-out-of-its-mask
  (let ((blocked nil) (deferrable nil) (thread-name nil) (entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (thread:start-thread
                  "signal-mask-worker"
                  (lambda (entry)
                    (declare (ignore entry))
                    (setf thread-name (bt:thread-name (bt:current-thread)))
                    (setf blocked
                          (mapcar (lambda (signal)
                                    (list signal (ffi:blocked-signal-p signal)))
                                  thread:+worker-signals+))
                    (setf deferrable
                          (mapcar (lambda (signal)
                                    (list signal (ffi:blocked-signal-p signal)))
                                  (list ffi:+sighup+ ffi:+sigint+
                                        ffi:+sigterm+ ffi:+sigchld+))))
                  :kind :test))
           (ok (thread:join-thread entry :timeout 1.0))
           (ok (string= "signal-mask-worker" thread-name)
               "the registry name is also the native thread name")
           #+sbcl
           (progn
             (ok (equal (list ffi:+sigusr1+) thread:+worker-signals+)
                 "an SBCL worker blocks only SIGUSR1, outside the deferrable set")
             (ok (every #'second blocked)
                 "the worker's own signal is blocked on the worker thread")
             (ok (notany #'second deferrable)
                 "SBCL's deferrable signals are left to its stop-for-GC handler"))
           #-sbcl
           (progn
             (ok (= 5 (length thread:+worker-signals+)))
             (ok (every #'second blocked)
                 "every worker signal is blocked on the worker thread")))
      (cleanup-thread entry))))

(deftest worker-survives-full-gc-while-in-a-foreign-call
  #+sbcl
  (let ((stop nil) (entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (thread:start-thread
                  "gc-foreign-worker"
                  (lambda (entry)
                    (declare (ignore entry))
                    (loop until stop
                          do (ffi:monotonic-seconds)))
                  :kind :test))
           (dotimes (index 10)
             (declare (ignore index))
             (sb-ext:gc :full t))
           (setf stop t)
           (ok (thread:join-thread entry :timeout 5.0)
               "a worker inside a foreign call survives stop-for-GC"))
      (setf stop t)
      (cleanup-thread entry)))
  #-sbcl
  (ok t))

(deftest worker-captures-errors-and-delivers-them-to-main
  (let ((failures (thread:make-mailbox :capacity 2 :name "failures"))
        (entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (thread:start-thread
                  "failing-worker"
                  (lambda (entry)
                    (declare (ignore entry))
                    (error "worker exploded ~D" 7))
                  :failure-mailbox failures
                  :kind :test))
           (ok (thread:join-thread entry :timeout 1.0)
               "the worker exits cleanly after capturing its error")
           (let ((snapshot (thread:thread-entry-failure entry)))
             (ok snapshot "the entry records the condition snapshot")
             (ok (eq 'simple-error (thread:condition-snapshot-type snapshot)))
             (ok (search "worker exploded 7"
                         (thread:condition-snapshot-message snapshot)))
             (ok (and (stringp (thread:condition-snapshot-backtrace snapshot))
                      (plusp (length (thread:condition-snapshot-backtrace snapshot))))
                 "the snapshot carries a live backtrace")
             (ok (string= "failing-worker"
                          (thread:condition-snapshot-thread snapshot)))
             (let ((delivered (thread:mailbox-drain failures)))
               (ok (= 1 (length delivered)))
               (ok (eq snapshot (first delivered))
                   "main receives the same snapshot object as the entry holds")))
           (ok (thread:thread-entry-exited-p entry))
           (ok (not (thread:thread-entry-alive-p entry))))
      (cleanup-thread entry)
      (thread:close-mailbox failures))))

(deftest a-worker-failure-never-enters-the-debugger
  (let ((debugger-entered nil)
        (previous *debugger-hook*)
        (entry nil))
    (unwind-protect
         (progn
           (setf *debugger-hook*
                 (lambda (condition hook)
                   (declare (ignore hook))
                   (setf debugger-entered (princ-to-string condition))))
           (setf entry
                 (thread:start-thread
                  "no-debugger-worker"
                  (lambda (entry)
                    (declare (ignore entry))
                    (error "must not reach the debugger"))
                  :kind :test))
           (ok (thread:join-thread entry :timeout 1.0))
           (ok (null debugger-entered)
               "the worker's condition was captured rather than reaching the hook")
           (ok (search "must not reach the debugger"
                       (thread:condition-snapshot-message
                        (thread:thread-entry-failure entry)))))
      (setf *debugger-hook* previous)
      (cleanup-thread entry))))

(deftest join-thread-is-bounded-and-leaves-a-live-worker-joinable
  (let ((worker nil))
    (unwind-protect
         (progn
           (setf worker
                 (harness:start-scripted-worker
                  "join-timeout-worker"
                  (lambda (worker)
                    (harness:scripted-worker-point worker :parked))))
           (ok (harness:scripted-worker-wait-point worker :parked))
           (let ((start (ffi:monotonic-seconds)))
             (ok (null (harness:scripted-worker-join worker :timeout 0.05))
                 "a bounded join returns NIL when the worker does not finish")
             (ok (< (- (ffi:monotonic-seconds) start) 0.5)
                 "the join returned near its timeout rather than blocking"))
           (ok (thread:thread-entry-alive-p (harness:scripted-worker-entry worker)))
           (harness:scripted-worker-resume worker)
           (ok (harness:scripted-worker-join worker :timeout 1.0)
               "the same worker is still joinable after a timed-out join")
           (ok (thread:thread-entry-exited-p (harness:scripted-worker-entry worker))))
      (when (and worker
                 (thread:thread-entry-alive-p (harness:scripted-worker-entry worker)))
        (harness:scripted-worker-resume worker))
      (when worker
        (ignore-errors (harness:scripted-worker-join worker :timeout 1.0))
        (ignore-errors
          (thread:unregister-thread (harness:scripted-worker-entry worker)))))))

;;; ---------------------------------------------------------------------------
;;; Registry and liveness
;;; ---------------------------------------------------------------------------

(deftest registry-names-threads-and-tracks-liveness-on-the-fake-clock
  (harness:with-fake-clock (clock 100.0d0)
    (let ((worker nil))
      (unwind-protect
           (progn
             (setf worker
                   (harness:start-scripted-worker
                    "registry-worker"
                    (lambda (worker)
                      (harness:scripted-worker-point worker :ready)
                      :done)
                    :kind :input))
             (ok (harness:scripted-worker-wait-point worker :ready))
             (let ((entry (harness:scripted-worker-entry worker)))
               (ok (string= "registry-worker" (thread:thread-entry-name entry)))
               (ok (eq :input (thread:thread-entry-kind entry)))
               (ok (= 100.0d0 (thread:thread-entry-started-at entry)))
               (ok (= 100.0d0 (thread:thread-entry-beat entry)))
               (ok (thread:thread-entry-alive-p entry))
               (ok (eq entry (thread:find-thread-entry "registry-worker")))
               (ok (member entry (thread:list-thread-entries)))
               (harness:advance-fake-clock clock 5.0d0)
               (ok (= 5.0d0 (thread:thread-liveness entry)))
               (thread:touch-thread entry)
               (ok (= 0.0d0 (thread:thread-liveness entry)))
               (ok (signals
                    (thread:start-thread
                     "registry-worker"
                     (lambda (entry) (declare (ignore entry))))
                    'thread:thread-error)
                   "a live duplicate thread name is refused")
               (let ((dump (with-output-to-string (stream)
                             (thread:dump-thread-registry stream))))
                 (ok (search "registry-worker" dump))
                 (ok (search "alive" dump)))
               (harness:scripted-worker-resume worker)
               (ok (harness:scripted-worker-join worker :timeout 1.0))
               (ok (thread:thread-entry-exited-p entry))
               (ok (not (thread:thread-entry-alive-p entry)))
               (ok (= 105.0d0 (thread:thread-entry-stopped-at entry)))
               (let ((dump (with-output-to-string (stream)
                             (thread:dump-thread-registry stream))))
                 (ok (search "exited" dump)))))
        (when worker
          (ignore-errors (harness:scripted-worker-resume worker))
          (ignore-errors (harness:scripted-worker-join worker :timeout 1.0))
          (ignore-errors
            (thread:unregister-thread (harness:scripted-worker-entry worker)))))))
  ;; The main thread can be registered under its own name and found as the
  ;; current thread; stopping a session unregisters it.
  (let ((entry (thread:register-main-thread "rattoon-main-test" :main)))
    (unwind-protect
         (progn
           (ok (eq entry (thread:find-thread-entry "rattoon-main-test")))
           (ok (eq :main (thread:thread-entry-kind entry)))
           (ok (eq entry (thread:current-thread-entry)))
           (ok (thread:thread-entry-alive-p entry)))
      (thread:unregister-thread entry))))

;;; ---------------------------------------------------------------------------
;;; Worker log ring
;;; ---------------------------------------------------------------------------

(deftest worker-log-ring-bounds-rate-limits-and-drains-in-order
  (thread:clear-worker-log-ring)
  (unwind-protect
       (harness:with-fake-clock (clock 200.0d0)
         (let ((accepted 0))
           (dotimes (index 100)
             (when (thread:log-worker-message :info "burst ~D" index)
               (incf accepted)))
           (ok (= accepted thread:*worker-log-rate-limit*)
               "only one rate window of lines is accepted")
           (ok (>= (thread:worker-log-dropped-count) 68))
           (let* ((emitted '())
                  (records (thread:drain-worker-log-ring
                            :emit (lambda (record) (push record emitted)))))
             (ok (= accepted (length records)))
             (ok (= accepted (length emitted)))
             (ok (equal (mapcar #'thread:log-record-text records)
                        (mapcar #'thread:log-record-text (reverse emitted)))
                 "emit sees records in oldest-first order")
             (ok (every (lambda (record) (= 200.0d0 (thread:log-record-time record)))
                        records))
             (ok (stringp (thread:log-record-source (first records))))
             (ok (eq :info (thread:log-record-level (first records))))
             (ok (null (thread:drain-worker-log-ring)) "a drain empties the ring"))
           ;; The rate window advances with the clock.
           (harness:advance-fake-clock clock 2.0d0)
           (ok (thread:log-worker-message :warn "after the window"))
           (ok (= 1 (length (thread:drain-worker-log-ring)))))
         ;; The ring itself is bounded too: with a high rate limit the oldest
         ;; entries are overwritten and counted as dropped.
         (let ((thread:*worker-log-capacity* 4)
               (thread:*worker-log-rate-limit* 100))
           (thread:clear-worker-log-ring)
           (dotimes (index 10)
             (thread:log-worker-message :info "ring ~D" index))
           (ok (= 4 (thread:worker-log-depth)))
           (let ((records (thread:drain-worker-log-ring)))
             (ok (= 4 (length records)))
             (ok (equal '("ring 6" "ring 7" "ring 8" "ring 9")
                        (mapcar #'thread:log-record-text records))
                 "a full ring keeps the newest records"))
           (ok (>= (thread:worker-log-dropped-count) 6))))
    (thread:clear-worker-log-ring)))

(deftest drained-worker-logs-are-written-through-the-main-logger
  (thread:clear-worker-log-ring)
  (let ((srv:*log-level* :info)
        (srv:*log-stream* (make-string-output-stream)))
    (unwind-protect
         (progn
           (ok (thread:log-worker-message :info "worker says hello"))
           (rattoon::drain-worker-logs)
           (let ((text (get-output-stream-string srv:*log-stream*)))
             (ok (search "worker says hello" text))
             (ok (search "worker " text))))
      (thread:clear-worker-log-ring))))

;;; ---------------------------------------------------------------------------
;;; Deterministic harness
;;; ---------------------------------------------------------------------------

(deftest harness-parks-main-while-a-worker-still-progresses
  (let ((entered (bt:make-semaphore :name "stall entered" :count 0))
        (release (bt:make-semaphore :name "stall release" :count 0))
        (progress nil)
        (entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (thread:start-thread
                  "progress-worker"
                  (lambda (entry)
                    (declare (ignore entry))
                    (bt:wait-on-semaphore entered :timeout 2.0)
                    (setf progress :worker-ran)
                    (bt:signal-semaphore release))
                  :kind :test))
           ;; STALL-MAIN signals ENTERED and blocks the main thread; the worker
           ;; wakes, makes progress and releases main only after it has.
           (ok (harness:stall-main release :entered entered :timeout 2.0))
           (ok (eq progress :worker-ran)
               "the worker progressed while the main thread was parked")
           (ok (thread:join-thread entry :timeout 1.0)))
      (if (thread:thread-entry-alive-p entry)
          (progn
            (bt:signal-semaphore entered)
            (bt:signal-semaphore release)))
      (cleanup-thread entry))))
