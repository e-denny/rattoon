;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Deterministic test harness for the threading substrate (D346).
;;;;
;;;; Three pieces make worker tests reproducible without hardware or sleeps:
;;;; a fake monotonic clock, a scripted worker that can pause at named points,
;;;; and a helper that parks the main thread while a worker keeps running.  The
;;;; harness lives in the test system only; the shipped systems do not load it.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.thread-harness
  (:use #:cl)
  (:documentation
   "Fake clock, scripted workers and a main-thread stall hook for thread tests.")
  (:local-nicknames
   (:thread :wayland.thread)
   (:bt :bordeaux-threads)
   (:ffi :wayland.ffi))
  (:export
   #:fake-clock
   #:make-fake-clock
   #:fake-clock-time
   #:fake-clock-now
   #:advance-fake-clock
   #:with-fake-clock
   #:scripted-worker
   #:start-scripted-worker
   #:scripted-worker-entry
   #:scripted-worker-point
   #:scripted-worker-wait-point
   #:scripted-worker-resume
   #:scripted-worker-points
   #:scripted-worker-join
   #:stall-main))

(in-package #:wayland.test.thread-harness)

;;; ---------------------------------------------------------------------------
;;; Fake clock
;;; ---------------------------------------------------------------------------

(defstruct (fake-clock (:conc-name %fake-clock-))
  (time 100.0d0 :type real)
  (lock (bt:make-lock "fake clock")))

(defun fake-clock-time (clock)
  "The fake clock's current value in seconds."
  (bt:with-lock-held ((%fake-clock-lock clock))
    (%fake-clock-time clock)))

(defun fake-clock-now (clock)
  "The fake clock's current time, usable as WAYLAND.THREAD:*CLOCK-FUNCTION*."
  (fake-clock-time clock))

(defun advance-fake-clock (clock seconds)
  "Advance CLOCK by SECONDS and return its new time."
  (check-type seconds real)
  (bt:with-lock-held ((%fake-clock-lock clock))
    (incf (%fake-clock-time clock) seconds)))

(defmacro with-fake-clock ((clock &optional (start 100.0d0)) &body body)
  "Run BODY with WAYLAND.THREAD's clock bound to a fresh fake CLOCK.

The binding is dynamic on the calling main thread; START-THREAD captures the
clock function into each entry it creates, so a worker started inside the form
uses the same clock from its own thread."
  `(let ((,clock (make-fake-clock :time ,start)))
     (let ((wayland.thread::*clock-function*
             (lambda () (fake-clock-now ,clock))))
       ,@body)))

;;; ---------------------------------------------------------------------------
;;; Scripted worker
;;; ---------------------------------------------------------------------------
;;
;; A scripted worker calls SCRIPTED-WORKER-POINT at each place a test wants to
;; observe.  A pause point blocks until the test resumes it, which gives the
;; join-timeout and liveness tests a worker that is alive and doing nothing
;; without a sleep-based guess.

(defstruct (scripted-worker (:constructor %make-scripted-worker)
                            (:conc-name %scripted-))
  name
  entry
  lock
  cv
  (arrived nil)
  (arrival-count 0)
  (resume-count 0)
  (finished-p nil))

(defun start-scripted-worker (name function &key (kind :worker))
  "Start a scripted worker thread named NAME running FUNCTION with the worker.

FUNCTION receives the SCRIPTED-WORKER and calls SCRIPTED-WORKER-POINT at the
points the test drives.  The thread is a real WAYLAND.THREAD:START-THREAD with
the default signal mask, registry entry and failure capture."
  (let* ((worker (%make-scripted-worker
                  :name name
                  :lock (bt:make-lock (format nil "~A script" name))
                  :cv (bt:make-condition-variable :name (format nil "~A script" name))))
         (entry (thread:start-thread
                 name
                 (lambda (entry)
                   (setf (%scripted-entry worker) entry)
                   (unwind-protect
                        (funcall function worker)
                     (bt:with-lock-held ((%scripted-lock worker))
                       (setf (%scripted-finished-p worker) t)
                       (bt:condition-notify (%scripted-cv worker)))))
                 :kind kind)))
    (setf (%scripted-entry worker) entry)
    worker))

(defun scripted-worker-entry (worker)
  "The registry entry of scripted worker WORKER."
  (%scripted-entry worker))

(defun scripted-worker-point (worker name &key (pause t))
  "Record that WORKER reached NAME and optionally pause until resumed.

Returns NAME.  A paused point waits until enough SCRIPTED-WORKER-RESUME calls
have released it; waiting uses the condition variable with a short timeout so a
notify race cannot wedge a test."
  (bt:with-lock-held ((%scripted-lock worker))
    (let ((index (incf (%scripted-arrival-count worker))))
      (push name (%scripted-arrived worker))
      (bt:condition-notify (%scripted-cv worker))
      (when pause
        (loop while (< (%scripted-resume-count worker) index)
              do (bt:condition-wait (%scripted-cv worker) (%scripted-lock worker)
                                    :timeout 0.1)))))
  name)

(defun scripted-worker-wait-point (worker name &key (timeout 2.0))
  "Wait up to TIMEOUT seconds for WORKER to reach NAME; true when it did."
  (let ((deadline (+ (ffi:monotonic-seconds) timeout)))
    (bt:with-lock-held ((%scripted-lock worker))
      (loop
        (when (member name (%scripted-arrived worker) :test #'equal)
          (return t))
        (let ((left (- deadline (ffi:monotonic-seconds))))
          (when (or (<= left 0)
                    (and (%scripted-finished-p worker)
                         (not (member name (%scripted-arrived worker)
                                      :test #'equal))))
            (return nil))
          (bt:condition-wait (%scripted-cv worker) (%scripted-lock worker)
                             :timeout (min left 0.05)))))))

(defun scripted-worker-resume (worker)
  "Release one paused point of WORKER and return the new resume count."
  (bt:with-lock-held ((%scripted-lock worker))
    (prog1 (incf (%scripted-resume-count worker))
      (bt:condition-notify (%scripted-cv worker)))))

(defun scripted-worker-points (worker)
  "The point names WORKER has reached so far, in the order it reached them."
  (bt:with-lock-held ((%scripted-lock worker))
    (reverse (copy-list (%scripted-arrived worker)))))

(defun scripted-worker-join (worker &key timeout)
  "Join WORKER's thread with TIMEOUT; true when it had finished."
  (thread:join-thread (scripted-worker-entry worker) :timeout timeout))

;;; ---------------------------------------------------------------------------
;;; Main-thread stall hook
;;; ---------------------------------------------------------------------------

(defun stall-main (release &key entered (timeout 5.0))
  "Park the calling (main) thread until semaphore RELEASE is signaled.

When ENTERED is given, signal it just before waiting so a helper worker knows
the main thread is blocked.  Returns true on release and signals an error if
TIMEOUT expires, which keeps a broken test from wedging the suite.  This is a
test-only hook: nothing in the shipped systems calls it."
  (when entered
    (bt:signal-semaphore entered))
  (unless (bt:wait-on-semaphore release :timeout timeout)
    (error "the test main-thread stall was not released within ~As" timeout))
  t)
