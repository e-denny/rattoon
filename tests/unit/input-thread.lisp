;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The threaded input worker: immutable snapshots, batch ordering and
;;;; coalescing, the single-thread differential, device configuration commands,
;;;; the libseat broker, the VT park/resume handshake and the allocation-free
;;;; motion publication path (D347, docs/threading-plan.md §1).

(in-package #:cl-user)

(uiop:define-package #:wayland.test.input-thread
  (:use #:cl #:rove)
  (:documentation
   "Tests for the rattoon-input worker and its main-thread seams.")
  (:local-nicknames
   (:li :cf.backend.libinput)
   (:cf :cf)
   (:session :cf.session)
   (:ffi :wayland.ffi)
   (:srv :wayland.server)
   (:thread :wayland.thread)
   (:rt :wayland.reactor)
   (:bt :bordeaux-threads)
   (:harness :wayland.test.thread-harness)))

(in-package #:wayland.test.input-thread)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defmacro with-input-compositor ((compositor) &body body)
  "Run BODY with a small headless COMPOSITOR on a private socket."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (format nil "/tmp/cl-wayland-input-thread-test-~D-~D/"
                               (get-universal-time) (incf *directory-counter*)))
           (srv:*log-level* :warn))
       (ensure-directories-exist ,directory)
       (ffi:chmod-path (string-right-trim "/" ,directory) #o700)
       (unwind-protect
            (let ((,compositor (cf:make-compositor :target t
                                :width 800 :height 600
                                :display-name "input-thread-test-0"
                                :runtime-dir ,directory)))
              (unwind-protect (locally ,@body)
                (srv:close-display (cf:compositor-display ,compositor))))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                   :validate t))))))

(defun raw (kind &rest arguments)
  (apply #'li:make-raw-event :kind kind arguments))

(defun driver-counter-snapshot (driver)
  (list :events (li:input-driver-event-count driver)
        :keys (li:input-driver-key-count driver)
        :motions (li:input-driver-motion-count driver)
        :buttons (li:input-driver-button-count driver)
        :axes (li:input-driver-axis-count driver)
        :gestures (li:input-driver-gesture-count driver)
        :tablet-tool (li:input-driver-tablet-tool-count driver)
        :tablet-pad (li:input-driver-tablet-pad-count driver)
        :touch (li:input-driver-touch-count driver)
        :ignored (li:input-driver-ignored-count driver)
        :unknown-keys (li:input-driver-unknown-key-count driver)
        :added (li:input-driver-device-added-count driver)
        :removed (li:input-driver-device-removed-count driver)
        :pointer-x (li:input-driver-pointer-x driver)
        :pointer-y (li:input-driver-pointer-y driver)))

(defmacro with-open-threaded-driver ((driver &rest make-arguments) &body body)
  `(let ((,driver (li:make-input-driver :threads t :width 800 :height 600
                                        ,@make-arguments)))
     (unwind-protect
          (progn
            (li:open-input ,driver :udev nil)
            (locally ,@body))
       (li:close-input ,driver))))

;; A recording seat with no provider behind it: open-device returns a memfd and
;; records the thread it ran on, so the broker test can prove main did the open.
(defclass broker-session (session:session)
  ((open-log :initform nil :accessor broker-open-log)
   (close-log :initform nil :accessor broker-close-log)
   (next-id :initform 0 :accessor broker-next-id)
   (log :initform nil :accessor broker-log)))

(defmethod session:%open-seat ((session broker-session))
  (cffi:null-pointer))

(defmethod session:%close-seat ((session broker-session))
  t)

(defmethod session:%acknowledge-disable ((session broker-session))
  (push :acknowledge (broker-log session))
  t)

(defmethod session:%dispatch ((session broker-session) timeout)
  (declare (ignore timeout))
  0)

(defmethod session:%seat-fd ((session broker-session))
  99)

(defmethod session:%open-device ((session broker-session) path)
  (push (list path (bt:current-thread) (ffi:monotonic-seconds))
        (broker-open-log session))
  (values (ffi:memfd-create "cl-wayland-input-thread-test-device")
          (incf (broker-next-id session))))

(defmethod session:%close-device ((session broker-session) id)
  (push id (broker-close-log session))
  t)

(defun make-enabled-broker-session ()
  (let ((session (session:open-session :class 'broker-session)))
    (session:note-seat-enabled session)
    session))

;;; ---------------------------------------------------------------------------
;;; Immutable snapshots and batches
;;; ---------------------------------------------------------------------------

(deftest snapshot-types-copy-device-fields-before-publication
  (let* ((source (list :name "Virtual Mouse" :sysname "event9" :vendor 7
                       :product 9 :bustype 3 :caps (list :pointer :gesture)
                       :tablet-pad (list :buttons 4 :rings 0 :strips 0 :dials 0
                                         :groups nil)))
         (snapshot (li:input-device-snapshot-from-plist source)))
    (ok (typep snapshot 'li:input-device-snapshot))
    (ok (not (eq snapshot (li:input-device-snapshot-from-plist source)))
        "a fresh snapshot is a distinct struct")
    ;; Mutating the plist the snapshot came from must not change the snapshot.
    (setf (getf source :name) "Changed"
          (getf source :caps) '(:keyboard))
    (ok (equal "Virtual Mouse" (li:input-device-snapshot-name snapshot)))
    (ok (equal '(:pointer :gesture) (li:input-device-snapshot-caps snapshot)))
    (let ((plist (li:input-device-snapshot-to-plist snapshot)))
      (setf (getf plist :name) "Also changed")
      (ok (equal "Virtual Mouse" (li:input-device-snapshot-name snapshot)))
      (ok (equal "Virtual Mouse" (getf (li:input-device-snapshot-to-plist snapshot)
                                       :name))))
    (ok (equal "event9" (getf (li:input-device-snapshot-to-plist snapshot) :sysname)))
    (ok (= 4 (getf (getf (li:input-device-snapshot-to-plist snapshot) :tablet-pad)
                   :buttons)))))

(deftest event-snapshot-and-batch-are-plain-immutable-values
  (let* ((event (raw :motion :dx 3d0 :dy 4d0 :sequence 11 :stream "event0"
                     :monotonic-time 12.5d0))
         (batch (li::create-input-event-batch 2)))
    (ok (typep event 'li:input-event-snapshot))
    (ok (typep event 'li:raw-event))
    (ok (li:input-event-snapshot-p event))
    (ok (= 11 (li:raw-event-sequence event)))
    (ok (equal "event0" (li:raw-event-stream event)))
    (ok (= 12.5d0 (li:raw-event-monotonic-time event)))
    (setf (aref (li:input-event-batch-events batch) 0) event
          (li:input-event-batch-count batch) 1
          (li:input-event-batch-sequence batch) 7
          (li:input-event-batch-monotonic-time batch) 99.5d0)
    (ok (typep batch 'li:input-event-batch))
    (ok (= 7 (li:input-event-batch-sequence batch)))
    (ok (= 1 (li:input-event-batch-count batch)))
    (ok (eq event (aref (li:input-event-batch-events batch) 0)))))

;;; ---------------------------------------------------------------------------
;;; Worker lifecycle and the single-thread fallback
;;; ---------------------------------------------------------------------------

(deftest threaded-start-input-runs-a-named-worker-and-stops-cleanly
  (with-input-compositor (compositor)
    (let ((driver (cf:start-input compositor :udev nil :threads t)))
      (unwind-protect
           (progn
             (ok (li:input-driver-threaded-p driver))
             (ok (not (null (li:input-driver-source driver))))
             (ok (>= (li:input-fd driver) 0)
                 "main learns the context descriptor from the worker's start reply")
             (let ((entry (thread:find-thread-entry "rattoon-input")))
               (ok entry "the worker is registered under the plan's name")
               (ok (thread:thread-entry-alive-p entry)))
             (ok (li:suspend-input driver))
             (ok (li:input-driver-suspended-p driver))
             (ok (li:resume-input driver))
             (ok (not (li:input-driver-suspended-p driver))))
        (cf:stop-input driver)
        (ok (null (li:input-driver-source driver)))
        (ok (null (thread:find-thread-entry "rattoon-input"))
            "stopping the worker unregisters its registry entry")))))

(deftest single-thread-remains-the-default-and-the-fallback
  (with-input-compositor (compositor)
    (let ((driver (cf:start-input compositor :udev nil)))
      (unwind-protect
           (progn
             (ok (not (li:input-driver-threaded-p driver)))
             (ok (null (thread:find-thread-entry "rattoon-input"))
                 "no input worker starts when the threaded path was not asked for")
             (ok (not (null (li:input-driver-source driver)))))
        (cf:stop-input driver)))))

(deftest input-driver-statistics-report-worker-liveness-mailboxes-and-latency
  (with-input-compositor (compositor)
    (let ((driver (cf:start-input compositor :udev nil :threads t)))
      (unwind-protect
           (progn
             (li:submit-input-script
              driver
              (vector (raw :motion :dx 10d0 :dy 5d0)
                      (raw :keyboard-key :key 30 :key-state :pressed)))
             (li:drain-input driver)
             (let ((stats (li:input-driver-statistics driver)))
               (ok (getf stats :threaded-p))
               (ok (string= "rattoon-input" (getf stats :worker)))
               (ok (eq t (getf stats :worker-alive-p)))
               (ok (numberp (getf stats :worker-liveness)))
               (ok (and (getf stats :inbox)
                        (plusp (getf (getf stats :inbox) :capacity))))
               (ok (and (getf stats :outbox)
                        (plusp (getf (getf stats :outbox) :high-water))))
               (ok (numberp (getf stats :event-to-apply-latency)))
               (ok (>= (getf stats :max-event-to-apply-latency)
                       (getf stats :event-to-apply-latency)))
               (ok (member driver (li:list-input-drivers-for-compositor compositor))))
             (let ((dump (with-output-to-string (stream)
                           (cf:dump-state compositor stream))))
               (ok (search "threads:" dump))
               (ok (search "workers:" dump))
               (ok (search "input " dump))
               (ok (search "rattoon-input" dump))))
        (cf:stop-input driver)))))


;;; ---------------------------------------------------------------------------
;;; Differential trace and pointer accumulation
;;; ---------------------------------------------------------------------------

(deftest single-thread-and-threaded-event-traces-match
  (let* ((device '(:name "Virtual Mixed Device" :sysname "event5" :vendor 1
                   :product 2 :bustype 3 :caps (:pointer :keyboard :touch)
                   :tablet-pad nil))
         (tablet-device '(:name "Virtual Tablet" :sysname "event6" :vendor 1
                          :product 3 :bustype 3 :caps (:tablet-tool :tablet-pad)
                          :tablet-pad nil))
         (tool '(:key 17 :name "Pen" :tool-type :pen :hardware-serial nil
                 :hardware-id nil :unique-p nil :capabilities (:pressure :tilt)))
         (script
           (vector
            (raw :motion :dx 10d0 :dy 5d0)
            (raw :keyboard-key :key 30 :key-state :pressed)
            (raw :button :button #x110 :button-state :pressed)
            (raw :scroll-wheel :axis :vertical :value 12d0
                 :device '(:name "Mouse" :sysname "event7" :caps (:pointer)))
            (raw :motion :dx -3d0 :dy 3d0)
            (raw :motion-absolute :absolute-x 123.6d0 :absolute-y 45.2d0)
            (raw :gesture-swipe-begin :time 100 :fingers 3)
            (raw :gesture-swipe-update :time 110 :fingers 3 :dx 12.5d0 :dy -4d0)
            (raw :gesture-swipe-end :time 120 :fingers 3 :cancelled t)
            (raw :touch-down :time 10 :touch-id 4 :absolute-x 100d0 :absolute-y 200d0
                 :device device)
            (raw :touch-motion :time 20 :touch-id 4 :absolute-x 120d0 :absolute-y 220d0
                 :device device)
            (raw :touch-frame :time 20 :device device)
            (raw :touch-up :time 30 :touch-id 4 :device device)
            (raw :device-added :device tablet-device)
            (raw :tablet-tool-axis :time 40 :device tablet-device :tool tool
                 :changed '(:x :pressure) :absolute-x 100d0 :absolute-y 200d0
                 :pressure 0.5d0)
            (raw :tablet-pad-dial :time 50 :device tablet-device
                 :dial-number 1 :dial-delta 120d0 :pad-mode 1 :pad-mode-group 0)
            (raw :device-removed :device tablet-device)))
         (single-trace nil)
         (threaded-trace nil)
         (single (li:make-input-driver
                  :width 800 :height 600
                  :sink (lambda (kind payload) (push (list kind payload) single-trace))))
         (threaded (li:make-input-driver
                    :width 800 :height 600 :threads t
                    :sink (lambda (kind payload)
                            (push (list kind payload) threaded-trace)))))
    (unwind-protect
         (progn
           (loop for index below (length script)
                 do (li:apply-raw-event single (aref script index)))
           (li:open-input threaded :udev nil)
           (ok (= (length script) (li:submit-input-script threaded script)))
           (li:drain-input threaded)
           (ok (equal (reverse single-trace) (reverse threaded-trace))
               "the same scripted input reaches the sink identically in both paths")
           (ok (equal (driver-counter-snapshot single)
                      (driver-counter-snapshot threaded))
               "counters and the accumulated pointer agree unit by unit")
           (ok (= 124 (li:input-driver-pointer-x threaded))
               "the worker accumulated and clamped the output coordinate, not main")
           (ok (= 45 (li:input-driver-pointer-y threaded)))
           (ok (equal (li:input-driver-device-names single)
                      (li:input-driver-device-names threaded))))
      (li:close-input single)
      (li:close-input threaded))))

(deftest worker-tags-streams-and-sequences-and-coalesces-motion
  (let* ((events (vector
                  (raw :motion :dx 10d0 :dy 5d0)
                  (raw :motion :dx 4d0 :dy 1d0)
                  (raw :keyboard-key :key 30 :key-state :pressed)
                  (raw :motion :dx 2d0 :dy 2d0)
                  (raw :button :button #x110 :button-state :pressed)
                  (raw :motion :dx 1d0 :dy 1d0)
                  (raw :motion :dx 1d0 :dy 1d0)))
         (trace nil)
         (driver (li:make-input-driver
                  :width 800 :height 600 :threads t
                  :sink (lambda (kind payload) (push (list kind payload) trace)))))
    (unwind-protect
         (progn
           (li:open-input driver :udev nil)
           (li:submit-input-script driver events)
           ;; SUBMIT-IN-GROUP stashed the batch for the next main cycle; inspect it
           ;; before draining so the coalescing is visible in the snapshot itself.
           (let* ((pending (li::input-driver-pending-batches driver))
                  (batch (first pending))
                  (batch-events (li:input-event-batch-events batch))
                  (count (li:input-event-batch-count batch)))
             (ok pending "the worker posted a batch before the command result")
             (ok (plusp (li:input-event-batch-sequence batch)))
             (ok (plusp (li:input-event-batch-monotonic-time batch)))
             (ok (= 5 count)
                 "two motion bursts coalesce, the key and button keep their events")
             (ok (eq :motion (li:raw-event-kind (aref batch-events 0))))
             (ok (= 2 (li:raw-event-coalesced (aref batch-events 0))))
             (ok (= 14 (li:raw-event-position-x (aref batch-events 0))))
             (ok (= 6 (li:raw-event-position-y (aref batch-events 0))))
             (ok (plusp (li:raw-event-sequence (aref batch-events 0))))
             (ok (not (null (li:raw-event-stream (aref batch-events 0)))))
             (ok (eq :keyboard-key (li:raw-event-kind (aref batch-events 1))))
             (ok (eq :motion (li:raw-event-kind (aref batch-events 2))))
             (ok (eq :button (li:raw-event-kind (aref batch-events 3))))
             (ok (= 2 (li:raw-event-coalesced (aref batch-events 4))))
             (ok (= 18 (li:raw-event-position-x (aref batch-events 4))))
             (ok (= 10 (li:raw-event-position-y (aref batch-events 4))))
             (ok (> (li:raw-event-sequence (aref batch-events 2))
                    (li:raw-event-sequence (aref batch-events 0)))
                 "motion sequence advances even across a barrier"))
           (li:drain-input driver)
           (let ((kinds (mapcar #'first (reverse trace)))
                 (motions (loop for (kind payload) in (reverse trace)
                                when (eq kind :motion) collect payload)))
             (ok (equal '(:motion :key :motion :button :motion) kinds))
             (ok (= 7 (li:input-driver-event-count driver))
                 "the coalesced raw events are still counted")
             (ok (= 5 (li:input-driver-motion-count driver)))
             (ok (zerop (li:input-driver-unknown-key-count driver)))
             (ok (equal '(14 16 18) (mapcar (lambda (p) (getf p :x)) motions)))))
      (li:close-input driver))))

(deftest worker-clamps-against-updated-geometry-snapshot
  (with-open-threaded-driver (driver)
    (li:submit-input-script driver (vector (raw :motion :dx 5000d0 :dy 5000d0)))
    (li:drain-input driver)
    (ok (= 799 (li:input-driver-pointer-x driver)))
    (ok (= 599 (li:input-driver-pointer-y driver)))
    (cf:set-input-geometry driver 400 300)
    (li:submit-input-script driver (vector (raw :motion :dx 0d0 :dy 0d0)))
    (li:drain-input driver)
    (ok (= 399 (li:input-driver-pointer-x driver))
        "the worker re-clamped against the new immutable geometry snapshot")
    (ok (= 299 (li:input-driver-pointer-y driver)))))

(deftest main-drains-input-batches-before-timers-and-idles
  (with-input-compositor (compositor)
    (let* ((order '())
           (driver (cf:start-input compositor :udev nil :threads t
                                   :sink (lambda (kind payload)
                                           (declare (ignore kind payload))
                                           (push :input order)))))
      (unwind-protect
           (progn
             (li::send-input-command
              driver :script
              (list :events (vector (raw :keyboard-key :key 30 :key-state :pressed))))
             (loop repeat 400
                   until (>= (thread:mailbox-depth (li::input-driver-outbox driver)) 2)
                   do (sleep 0.005))
             (rt:add-timer (srv:display-reactor (cf:compositor-display compositor))
                           0.0 (lambda (timer)
                                 (declare (ignore timer))
                                 (push :timer order)))
             (srv:run-once (cf:compositor-display compositor) :timeout 0.2)
             (ok (equal '(:input :timer) (reverse order))
                 "the input mailbox source ran before the due timer in the same cycle"))
        (cf:stop-input driver)))))

;;; ---------------------------------------------------------------------------
;;; Main-thread assertion
;;; ---------------------------------------------------------------------------

(deftest apply-and-deliver-assert-the-main-thread
  (let ((driver (li:make-input-driver :width 100 :height 100 :threads t))
        (caught nil)
        (delivered nil))
    (unwind-protect
         (progn
           (setf delivered
                 (bt:make-thread
                  (lambda ()
                    (handler-case
                        (li:apply-raw-event
                         driver (raw :keyboard-key :key 30 :key-state :pressed))
                      (li:input-error (condition)
                        (setf caught condition))))
                  :name "wrong-thread-input"))
           (bt:join-thread delivered)
           (ok (typep caught 'li:input-error))
           (ok (search "main thread" (princ-to-string caught))))
      (li:close-input driver))))

;;; ---------------------------------------------------------------------------
;;; Device configuration commands
;;; ---------------------------------------------------------------------------

(deftest pointer-settings-are-routed-to-the-worker-with-a-result
  (with-input-compositor (compositor)
    (let ((driver (cf:start-input compositor :udev nil :threads t)))
      (unwind-protect
           (progn
             (cf:set-pointer-settings
              compositor '(:accel-speed 0.25d0 :accel-profile :adaptive
                           :touchpad (:tap nil :natural-scroll nil
                                           :scroll-method :edge
                                           :drag-lock :sticky)
                           :mouse (:scroll-button :mouse-back)))
             (let ((result (li:input-driver-last-command-result driver)))
               (ok (not (null result)))
               (ok (eq :settings (li::input-result-kind result)))
               (ok (eq :ok (li::input-result-status result)))
               (ok (= 0 (li::input-result-value result))
                   "the path context has no devices to apply to, and says so"))
             (ok (equal '(:accel-speed 0.25d0 :accel-profile :adaptive
                          :touchpad (:tap nil :natural-scroll nil
                                          :scroll-method :edge
                                          :drag-lock :sticky)
                          :mouse (:scroll-button :mouse-back))
                        (li:input-driver-threaded-settings driver)))
             (ok (zerop (hash-table-count (li:input-driver-device-pointers driver)))
                 "main did not write libinput device state or keep device pointers"))
        (cf:stop-input driver)))))

;;; ---------------------------------------------------------------------------
;;; libseat broker, timeouts and main stall
;;; ---------------------------------------------------------------------------

(deftest broker-opens-and-closes-through-main-and-refuses-when-disabled
  (let ((seat (make-enabled-broker-session)))
    (unwind-protect
         (let ((driver (li:make-input-driver
                        :width 100 :height 100 :threads t :session seat
                        :broker-timeout 1.0)))
           (unwind-protect
                (progn
                  (li:open-input driver :udev nil)
                  (let ((fd (li::request-threaded-broker-open driver "/dev/null")))
                    (ok (>= fd 0))
                    (ok (ffi:fd-open-p fd))
                    (ok (= 1 (li:input-driver-open-count driver)))
                    (let ((entry (first (broker-open-log seat))))
                      (ok (equal "/dev/null" (first entry)))
                      (ok (eq (bt:current-thread) (second entry))
                          "the seat open ran on the main thread, not the worker")))
                  (let ((fd (loop for fd being the hash-keys of (li:input-driver-open-fds driver)
                                  return fd)))
                    (ok (integerp fd))
                    (ok (= 0 (li::request-threaded-broker-close driver fd)))
                    (ok (not (ffi:fd-open-p fd)))
                    (ok (zerop (li:input-driver-open-count driver)))
                    (ok (= 1 (length (broker-close-log seat)))))
                  ;; A disabled seat refuses opens with -EBUSY before touching libseat.
                  (let ((opens-before (length (broker-open-log seat))))
                    (session:note-seat-disabled seat)
                    (ok (= (- ffi:+ebusy+)
                           (li::request-threaded-broker-open driver "/dev/null")))
                    (ok (= opens-before (length (broker-open-log seat))))
                    (session:note-seat-enabled seat)))
             (li:close-input driver)))
      (session:close-session seat))))

(deftest main-stalled-in-a-long-frame-delays-open-without-deadlocking
  (let* ((seat (make-enabled-broker-session))
         (driver (li:make-input-driver
                  :width 100 :height 100 :threads t :session seat
                  :broker-timeout 2.0))
         (release (bt:make-semaphore :name "main stall release" :count 0))
         (entered (bt:make-semaphore :name "main stall entered" :count 0))
         (id nil)
         (result nil))
    (unwind-protect
         (progn
           (li:open-input driver :udev nil)
           (setf id (li::send-input-command
                     driver :test-broker-open (list :path "/dev/null" :flags 0)))
           ;; Park main in the harness stall hook while a helper releases it after
           ;; 150ms.  The worker reaches libseat's open callback, posts its request
           ;; and waits; nothing deadlocks.
           (let ((releaser
                   (bt:make-thread
                    (lambda ()
                      (bt:wait-on-semaphore entered :timeout 2.0)
                      (sleep 0.15)
                      (bt:signal-semaphore release))
                    :name "main-stall-releaser")))
             (unwind-protect
                  (let ((start (ffi:monotonic-seconds)))
                    (harness:stall-main release :entered entered)
                    (setf result (li::wait-for-input-result driver id :timeout 2.0))
                    (ok (>= (- (ffi:monotonic-seconds) start) 0.14)
                        "the open was delayed until main came back")
                    (ok (eq :ok (li::input-result-status result)))
                    (ok (>= (li::input-result-value result) 0))
                    (ok (= 1 (length (broker-open-log seat)))
                        "the broker serviced the request once main resumed"))
               (bt:join-thread releaser))))
      (li:close-input driver)
      (session:close-session seat))))

(deftest broker-request-times-out-without-leaking-when-main-is-stalled
  (let* ((seat (make-enabled-broker-session))
         (driver (li:make-input-driver
                  :width 100 :height 100 :threads t :session seat
                  :broker-timeout 0.05)))
    (unwind-protect
         (progn
           (li:open-input driver :udev nil)
           (let* ((id (li::send-input-command
                       driver :test-broker-open (list :path "/dev/null" :flags 0)))
                  (result (progn
                            ;; Main stays stalled past the worker's broker timeout.
                            (sleep 0.12)
                            (li::wait-for-input-result driver id :timeout 1.0))))
             (ok (eq :ok (li::input-result-status result)))
             (ok (= (- 110) (li::input-result-value result))
                 "the worker gave up with -ETIMEDOUT")
             (ok (null (broker-open-log seat))
                 "the expired request opened nothing when main later serviced it")
             (ok (zerop (li:input-driver-open-count driver))
                 "no descriptor leaked")))
      (li:close-input driver)
      (session:close-session seat))))

(deftest closing-with-an-outstanding-broker-open-services-it-and-closes-the-descriptor
  (let* ((seat (make-enabled-broker-session))
         (driver (li:make-input-driver
                 :width 100 :height 100 :threads t :session seat
                 :broker-timeout 1.0)))
    (unwind-protect
         (progn
           (li:open-input driver :udev nil)
           ;; Queue the open command and close immediately without waiting for its
           ;; result: close must keep answering the broker and never join while an
           ;; open request is still outstanding.
           (let ((id (li::send-input-command
                      driver :test-broker-open (list :path "/dev/null" :flags 0))))
             (declare (ignore id))
             (li:close-input driver)
             (ok (= 1 (length (broker-open-log seat))))
             (ok (= 0 (li:input-driver-open-count driver)))
             (ok (null (find "rattoon-input" (thread:list-thread-entries)
                             :key #'thread:thread-entry-name :test #'string=)))))
      (ignore-errors (li:close-input driver))
      (session:close-session seat))))

;;; ---------------------------------------------------------------------------
;;; VT park/resume handshake
;;; ---------------------------------------------------------------------------

(deftest vt-disable-parks-input-before-acknowledging-and-enable-resumes-it
  (with-input-compositor (compositor)
    (let* ((seat (session:open-session :class 'broker-session))
           (driver nil)
           (probe-saw-suspended nil))
      (unwind-protect
           (progn
             (session:note-seat-enabled seat)
             (setf driver (cf:start-input compositor :udev nil :session seat :threads t))
             (ok (= 1 (length (session:session-on-pre-disable seat))))
             (ok (null (session:session-on-disabled seat))
                 "a threaded driver parks on the pre-disable hook, not after the close")
             ;; Added after the driver's hook, so it runs only if suspend already
             ;; acknowledged while the seat still held the devices.
             (let ((probe-hook
                     (lambda (session)
                       (declare (ignore session))
                       (setf probe-saw-suspended (li:input-driver-suspended-p driver))
                       (push :probe (broker-log seat)))))
               (session:add-session-pre-disable-hook seat probe-hook)
               (setf probe-hook probe-hook))
             (session:note-seat-disabled seat)
             (ok probe-saw-suspended
                 "the worker acknowledged suspend before the seat closed devices")
             (ok (li:input-driver-suspended-p driver))
             (ok (member :acknowledge (broker-log seat))
                 "the disable was acknowledged")
             (ok (position :probe (reverse (broker-log seat)))
                 "the probe hook ran during the pre-disable phase")
             (session:note-seat-enabled seat)
             (ok (not (li:input-driver-suspended-p driver))
                 "enable resumed the input worker after the seat came back"))
        (when driver (cf:stop-input driver))
        ;; Leave only the hook our probe added, then remove it for the clean check.
        (ok (= 1 (length (session:session-on-pre-disable seat))))
        (dolist (hook (copy-list (session:session-on-pre-disable seat)))
          (session:remove-session-pre-disable-hook seat hook))
        (ok (null (session:session-on-enabled seat)))
        (ok (null (session:session-on-pre-disable seat)))
        (session:close-session seat)))))

;;; ---------------------------------------------------------------------------
;;; Allocation measurement
;;; ---------------------------------------------------------------------------

(deftest motion-publication-is-allocation-free-once-warm
  #+sbcl
  (let* ((pool (li::make-input-batch-pool :size 2 :capacity 16))
         (inbox (thread:make-mailbox :capacity 2 :name "cons-inbox"))
         (outbox (thread:make-mailbox :capacity 2 :name "cons-outbox"))
         (reply (thread:make-mailbox :capacity 2 :name "cons-reply"))
         (worker (make-instance 'li::input-worker
                                :id 1 :inbox inbox :outbox outbox
                                :reply-mailbox reply :pool pool))
         (raw (li::input-worker-scratch worker)))
    (unwind-protect
         (progn
           (setf (li::input-worker-width worker) 800
                 (li::input-worker-height worker) 600
                 (li::input-worker-current-batch worker)
                 (li::acquire-input-batch pool))
           (li::reset-raw-event raw 400 :motion)
           (setf (li:raw-event-dx raw) 1d0
                 (li:raw-event-dy raw) 1d0)
           (dotimes (index 10)
             (declare (ignore index))
             (li::worker-publish-scratch worker))
           (let* ((before (sb-ext:get-bytes-consed))
                  (iterations 1000))
             (dotimes (index iterations)
               (declare (ignore index))
               (setf (li:raw-event-dx raw) 1d0
                     (li:raw-event-dy raw) 1d0)
               (li::worker-publish-scratch worker))
             (let* ((after (sb-ext:get-bytes-consed))
                    (delta (- after before)))
               (ok (zerop delta)
                   (format nil "no consing per motion event once warm (got ~D bytes over ~D events)"
                           delta iterations))))
           (let ((batch (li::input-worker-current-batch worker)))
             (ok (= 1 (li:input-event-batch-count batch))
                 "the warm motion burst stays in one coalesced slot")
             (ok (> (li:raw-event-coalesced
                     (aref (li:input-event-batch-events batch) 0))
                    1000))))
      (thread:close-mailbox inbox)
      (thread:close-mailbox outbox)
      (thread:close-mailbox reply)))
  #-sbcl
  (ok t "bytes-consed measurement is SBCL-specific"))
