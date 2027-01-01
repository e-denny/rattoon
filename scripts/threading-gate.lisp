;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The slice-3 threading gate.  Run by scripts/threading-gate.sh.
;;;; Exit status: 0 pass, 1 fail, 77 skip.
;;;;
;;;; This is the only gate that exercises the threaded VT path with a real
;;;; screen and input worker: it starts rattoon in :drm mode with --threads and
;;;; the eval socket, queues a synthetic script through the input worker and
;;;; blocks the main thread inside an eval form that sleeps, then checks that
;;;; the KMS worker moved the cursor plane while main was not cycling.  It also
;;;; checks the per-worker diagnostics in cf:dump-state, an optional VT switch
;;;; away/back (CL_THREADING_GATE_SWITCH_VT) and clean stop.  A connector hotplug
;;;; is a physical action; docs/testing.md §11 carries the manual walk.
;;;;
;;;; Prerequisites are checked honestly and exit 77 with the exact missing
;;;; one: no allowed card with a connected connector, no readable card, or a
;;;; seat another compositor owns.

(asdf:load-system "rattoon")

(in-package #:cl-user)

(defparameter *checks* 0)
(defparameter *failures* 0)

(defun check (value description &rest arguments)
  (incf *checks*)
  (if value
      (format t "  ok   ~A~%" (apply #'format nil description arguments))
      (progn
        (incf *failures*)
        (format t "  FAIL ~A~%" (apply #'format nil description arguments))))
  value)

(defun note (description &rest arguments)
  (format t "       ~A~%" (apply #'format nil description arguments)))

(defun skip (description &rest arguments)
  (format t "threading-gate: skip ~A~%" (apply #'format nil description arguments))
  (uiop:quit 77))

(defun finish (summary &rest arguments)
  (format t "~&threading-gate: ~D checks, ~D failed~%" *checks* *failures*)
  (if (plusp *failures*)
      (progn
        (format t "threading-gate: the threaded VT gate failed~%")
        (uiop:quit 1))
      (progn
        (format t "threading-gate: ~A~%" (apply #'format nil summary arguments))
        (uiop:quit 0))))

(defun current-vt ()
  "The VT this process is on: XDG_VTNR, else /sys/class/tty/tty0/active."
  (or (ignore-errors (parse-integer (uiop:getenv "XDG_VTNR")))
      (let ((path #p"/sys/class/tty/tty0/active"))
        (when (probe-file path)
          (with-open-file (stream path)
            (let ((line (read-line stream nil nil)))
              (when (and line (> (length line) 3) (string= "tty" line :end2 3))
                (ignore-errors (parse-integer line :start 3)))))))))

(defun allowed-card (path)
  "Is this gate willing to take PATH's screen?  Returns (values allowed driver)."
  (let ((driver (handler-case (cf.backend.drm:drm-driver-at path)
                  (cf.backend.drm:drm-error () nil)))
        (named (equal (uiop:getenv "CL_DRM_MODESET_CARD") path))
        (allowed (equal (uiop:getenv "CL_DRM_MODESET_ALLOW") "1")))
    (values (and driver
                 (or (cf.backend.drm:drm-virtual-driver-p driver)
                     (and named allowed)))
            driver)))

(defun card-has-connected-connector-p (path)
  "True when PATH opens read-only and reports a connected connector."
  (handler-case
      (let ((device (cf.backend.drm:open-drm-device path)))
        (unwind-protect
             (let ((inventory (cf.backend.drm:drm-inventory device :probe t)))
               (some #'cf.backend.drm:drm-connector-connected-p
                     (cf.backend.drm:drm-inventory-connectors inventory)))
          (cf.backend.drm:close-drm-device device)))
    (error (condition)
      (note "card ~A could not be probed: ~A" path condition)
      nil)))

(defun seat-problem (condition)
  "A sentence naming why the seat cannot be taken, or NIL for another error."
  (when (typep condition 'cf.session:session-error)
    (let ((errno (cf.session:session-error-errno condition)))
      (cond
        ((eql errno wayland.ffi:+enosys+)
         "libseat answered ENOSYS: no backend took the seat (seatd is not running, and logind will not hand over a session another compositor owns)")
        ((eql errno wayland.ffi:+ebusy+)
         "libseat answered EBUSY: this session is owned by another compositor -- run from a text console")
        ((eql errno wayland.ffi:+eacces+)
         "libseat answered EACCES: this user may not take the seat")
        (t nil)))))

;;; ---------------------------------------------------------------------------
;;; Evaluate a form over the session's own eval socket
;;; ---------------------------------------------------------------------------

(defun connect-eval (session)
  (wayland.ffi:connect-unix-socket
   (rattoon:eval-channel-path (rattoon:session-eval-channel session))))

(defun send-form (fd text)
  (wayland.ffi:write-octets
   fd (sb-ext:string-to-octets text :external-format :utf-8)))

(defun read-reply (session fd &key (cycles 600) (timeout 0.02))
  "Advance SESSION until the eval socket answers, then return the reply text."
  (let ((buffer (make-array 4096 :element-type '(unsigned-byte 8)))
        (collected (make-array 0 :element-type '(unsigned-byte 8)
                               :adjustable t :fill-pointer 0)))
    (loop repeat cycles
          do (rattoon:advance session :timeout timeout)
             (loop
               (multiple-value-bind (count eof)
                   (wayland.ffi:read-into fd buffer 0 (length buffer))
                 (declare (ignore eof))
                 (when (zerop count) (return))
                 (loop for index below count
                       do (vector-push-extend (aref buffer index) collected))))
             (when (plusp (length collected))
               (return)))
    (if (plusp (length collected))
        (sb-ext:octets-to-string collected :external-format :utf-8)
        "")))

;;; ---------------------------------------------------------------------------
;;; Prerequisites and session start
;;; ---------------------------------------------------------------------------

(let ((candidates '())
      (paths (cf.backend.drm:drm-device-paths)))
  (dolist (path paths)
    (multiple-value-bind (allowed driver) (allowed-card path)
      (when (and allowed (card-has-connected-connector-p path))
        (push (list path driver) candidates))))
  (unless candidates
    (skip "no allowed DRM card with a connected connector~@[ (cards: ~{~A~^, ~})~]; load vkms, or name a card with CL_DRM_MODESET_CARD and CL_DRM_MODESET_ALLOW=1"
          (mapcar #'file-namestring paths)))
  (let ((seat nil)
        (chosen (first candidates)))
    (handler-case
        (progn
          (setf seat (cf.session:open-session :name "seat0"))
          (unless (cf.session:session-enabled-p seat)
            (cf.session:close-session seat)
            (skip "the seat opened but is not enabled (state ~A): run this gate from a text console on a seat this user owns"
                  (cf.session:session-state-string seat))))
      (cf.session:session-error (condition)
        (skip "~A" (or (seat-problem condition)
                       (format nil "the seat could not be opened: ~A" condition)))))
    (cf.session:close-session seat)
    (destructuring-bind (card-path driver) chosen
      (note "card ~A (~A), driver ~A" (file-namestring card-path) card-path driver)
      (let* ((runtime-dir (format nil "/tmp/cl-wayland-threading-gate-~D-~D/"
                                  (get-universal-time) (random 1000000)))
             (session nil)
             (cards '())
             (fd -1))
        (ensure-directories-exist runtime-dir)
        (wayland.ffi:chmod-path (string-right-trim "/" runtime-dir) #o700)
        (unwind-protect
             (handler-case
                 (progn
                   (setf session
                         (handler-case
                             (rattoon:start
                              :mode :drm
                              :card card-path
                              :threads t
                              :config-path nil
                              :display-name (format nil "threading-gate-~D"
                                                    (random 1000000))
                              :runtime-dir runtime-dir
                              :eval-socket t)
                           (cf.session:session-error (condition)
                             (skip "~A" (or (seat-problem condition)
                                            (format nil "the VT session was refused: ~A"
                                                    condition))))
                           (cf.backend.drm:drm-error (condition)
                             (let ((errno (cf.backend.drm:drm-error-errno condition)))
                               (if (member errno (list wayland.ffi:+eacces+
                                                       wayland.ffi:+ebusy+))
                                   (skip "programming the screen on ~A was refused (~A) by ~A"
                                         (file-namestring card-path)
                                         (wayland.ffi:strerror errno)
                                         (cf.backend.drm:drm-error-operation condition))
                                   (error condition))))))
                   (check (not (null session)) "rattoon started on the VT with --threads")
                   (let ((input (rattoon:session-input session))
                         (screens (rattoon:session-screens session)))
                     (check (and input (cf.backend.libinput:input-driver-threaded-p input))
                            "the input worker is the threaded driver")
                     (setf cards (cf.backend.drm:list-kms-cards))
                     (check (and cards
                                 (some (lambda (card)
                                         (and (not (cf.backend.drm:kms-card-fallback-p card))
                                              (let ((entry (cf.backend.drm:kms-card-entry card)))
                                                (and entry
                                                     (wayland.thread:thread-entry-alive-p entry)))))
                                       cards))
                            "at least one KMS worker is alive on its card")
                     (check (plusp (length screens))
                            "the VT output opened ~D screen(s)" (length screens))
                     (check (probe-file (rattoon:eval-channel-path
                                         (rattoon:session-eval-channel session)))
                            "the eval socket exists")
                     (check (not (null (rattoon::session-stall-guard session)))
                            "the stall guard is watching the session"))
                   ;; The cursor bypass only engages after main has published a
                   ;; snapshot with :input authority.  The first frame publishes
                   ;; with :main (an image change); a couple of frames settle the
                   ;; snapshot and authority before the live stall begins.
                   (let* ((compositor (rattoon:session-compositor session))
                          (card (first cards)))
                     (loop repeat 60
                           until (and (cf.backend.drm:kms-card-cursor-snapshot card)
                                      (eq :input
                                          (cf.backend.drm:kms-card-cursor-authority card)))
                           do (cf:request-frame compositor)
                              (rattoon:advance session :timeout 0.01))
                     (check (and (cf.backend.drm:kms-card-cursor-snapshot card)
                                 (eq :input
                                     (cf.backend.drm:kms-card-cursor-authority card)))
                            "the cursor snapshot is published with :input authority before the stall"))
                   ;; --- the live main stall and the cursor bypass ---
                   (let* ((output (cf:compositor-primary-output
                                   (rattoon:session-compositor session)))
                          (width (cf:output-width output))
                          (height (cf:output-height output))
                          (input (rattoon:session-input session))
                          (keys-before (cf.backend.libinput:input-driver-key-count input))
                          (buttons-before
                           (cf.backend.libinput:input-driver-button-count input)))
                     (setf fd (connect-eval session))
                     (let ((form
                             (format nil
                                     "(let* ((session rattoon:*session*) (compositor (rattoon:session-compositor session)) (output (cf:compositor-primary-output compositor)) (width (cf:output-width output)) (height (cf:output-height output)) (driver (rattoon:session-input session)) (card (first (cf.backend.drm:list-kms-cards))) (before (cf.backend.drm:kms-card-test-status card)) (events (vector (cf.backend.libinput:make-raw-event :kind :motion-absolute :absolute-x (float (max 1 (floor width 4)) 1d0) :absolute-y (float (max 1 (floor height 4)) 1d0)) (cf.backend.libinput:make-raw-event :kind :keyboard-key :key 30 :key-state :pressed) (cf.backend.libinput:make-raw-event :kind :motion-absolute :absolute-x (float (floor width 2) 1d0) :absolute-y (float (floor height 2) 1d0)) (cf.backend.libinput:make-raw-event :kind :button :button #x110 :button-state :pressed)))) (cf.backend.libinput::send-input-command driver :script (list :events events) :timeout 2.0) (sleep 0.8) (let ((after (cf.backend.drm:kms-card-test-status card))) (list :card (cf.backend.drm:kms-card-name card) :moves-before (getf before :cursor-moves) :moves-after (getf after :cursor-moves) :sets-before (getf before :cursor-sets) :sets-after (getf after :cursor-sets) :applied (getf after :cursor-applied) :motion-latency (getf (cf.backend.drm:kms-card-statistics card) :motion-to-cursor-plane-latency))))")))
                       (send-form fd form)
                       (let ((reply (read-reply session fd)))
                         (check (and (plusp (length reply))
                                     (not (uiop:string-prefix-p ";;; error:" reply)))
                                "the eval form evaluated without a condition")
                         (let* ((parsed (handler-case
                                            (let ((*read-eval* nil))
                                              (read-from-string
                                               (string-trim '(#\Newline #\Space) reply)))
                                          (error () nil)))
                                (moved-while-stalled nil))
                           (setf moved-while-stalled
                                 (and (listp parsed)
                                      (> (or (getf parsed :moves-after) 0)
                                         (or (getf parsed :moves-before) 0))))
                           (check moved-while-stalled
                                  "the KMS worker moved the cursor plane while main was blocked in the eval form")
                           (check (and (listp parsed)
                                       (numberp (getf parsed :motion-latency))
                                       (>= (getf parsed :motion-latency) 0d0))
                                  "the worker published motion-to-plane latency")
                           (check (and (listp (getf parsed :applied))
                                       (plusp (length (getf parsed :applied))))
                                  "the worker reports the applied cursor position"))))
                     ;; Main returns: a few cycles drain the stashed batches so
                     ;; the key/button counters and pointer converge.
                     (loop repeat 8 do (rattoon:advance session :timeout 0.01))
                     (check (> (cf.backend.libinput:input-driver-key-count input)
                               keys-before)
                            "the key delivered while main was blocked was applied")
                     (check (> (cf.backend.libinput:input-driver-button-count input)
                               buttons-before)
                            "the button delivered while main was blocked was applied")
                     (check (and (= (cf.backend.libinput:input-driver-pointer-x input)
                                    (floor width 2))
                                 (= (cf.backend.libinput:input-driver-pointer-y input)
                                    (floor height 2)))
                            "the pointer converged to the last injected position")
                     ;; Diagnostics through the eval channel: the worker sections
                     ;; are in the state dump on a live VT session.
                     (send-form
                      fd (format nil
                                 "(let ((text (with-output-to-string (stream) (cf:dump-state rattoon:*compositor* stream)))) (and (not (null (search \"threads:\" text))) (not (null (search \"workers:\" text))) (not (null (search \"kms \" text))) (not (null (search \"input \" text))) (not (null (search (cf.backend.drm:kms-card-name (first (cf.backend.drm:list-kms-cards))) text))) t))"))
                     (let ((reply (string-trim '(#\Newline #\Space)
                                               (read-reply session fd :cycles 200))))
                       (check (string= "T" reply)
                              "cf:dump-state on the live session shows threads, workers and the KMS card")))
                   ;; --- optional VT switch away and back ---
                   (let ((target (ignore-errors
                                   (parse-integer
                                    (uiop:getenv "CL_THREADING_GATE_SWITCH_VT")))))
                     (cond
                       ((null target)
                        (note "VT switch round trip not requested: set CL_THREADING_GATE_SWITCH_VT=N (see docs/testing.md §11)"))
                       (t
                        (let ((here (current-vt))
                              (seat (rattoon:session-seat session)))
                          (cond
                            ((null here)
                             (note "current VT unknown (XDG_VTNR and /sys/class/tty/tty0/active unreadable); switch round trip skipped"))
                            ((= here target)
                             (note "CL_THREADING_GATE_SWITCH_VT names this gate's own VT (~D); nothing to switch to" here))
                            (t
                             (handler-case (cf.session:switch-session-to seat target)
                               (error (condition)
                                 (note "the switch request failed: ~A" condition)))
                             (loop repeat 200
                                   while (cf.session:session-enabled-p seat)
                                   do (rattoon:advance session :timeout 0.01))
                             (check (not (cf.session:session-enabled-p seat))
                                    "switching away disabled the seat")
                             (check (every (lambda (screen)
                                             (let ((vt (rattoon:vt-screen-vt-output screen)))
                                               (or (null vt)
                                                   (not (cf.backend.vt:vt-output-enabled-p vt)))))
                                           (rattoon:session-screens session))
                                    "and the outputs gave the screen back")
                             (note "returning to VT ~D; if logind refuses an inactive session's request, press Ctrl+Alt+F~D" here here)
                             (handler-case (cf.session:switch-session-to seat here)
                               (error (condition)
                                 (note "the return switch was refused: ~A" condition)))
                             (loop repeat 600
                                   until (cf.session:session-enabled-p seat)
                                   do (rattoon:advance session :timeout 0.05))
                             (check (cf.session:session-enabled-p seat)
                                    "coming back enabled the seat again")
                             (check (every (lambda (screen)
                                             (let ((vt (rattoon:vt-screen-vt-output screen)))
                                               (or (null vt)
                                                   (cf.backend.vt:vt-output-enabled-p vt))))
                                           (rattoon:session-screens session))
                                    "and the outputs took the screen again")))))))
                   (note "connector hotplug is a physical step: see docs/testing.md §11 for the manual walk")
                   ;; --- clean stop and thread teardown ---
                   (let ((screens (copy-list (rattoon:session-screens session))))
                     (rattoon:stop session)
                     (setf session nil)
                     (check (null rattoon:*session*) "stopping cleared the running session")
                     (check (every (lambda (screen)
                                     (let ((vt (rattoon:vt-screen-vt-output screen)))
                                       (or (null vt)
                                           (not (cf.backend.vt:vt-output-enabled-p vt)))))
                                   screens)
                            "the screen was given back on stop")
                     (check (null (wayland.thread:find-thread-entry "rattoon-input"))
                            "the input worker unregistered on stop")
                     (check (null (remove-if-not
                                   (lambda (entry)
                                     (uiop:string-prefix-p "rattoon-kms-"
                                                           (wayland.thread:thread-entry-name entry)))
                                   (wayland.thread:list-thread-entries)))
                            "the KMS worker unregistered on stop")
                     (check (null (cf.backend.drm:list-kms-cards))
                            "no KMS card remains registered after stop"))
                   (finish "main stalled, cursor moved on the KMS worker, diagnostics and clean stop passed"))
               (error (condition)
                 (when session
                   (ignore-errors (rattoon:stop session)))
                 (if (or (typep condition 'cf.session:session-error)
                         (and (typep condition 'cf.backend.drm:drm-error)
                              (member (cf.backend.drm:drm-error-errno condition)
                                      (list wayland.ffi:+eacces+
                                            wayland.ffi:+ebusy+))))
                     (skip "~A" condition)
                     (progn
                       (check nil "the threaded VT session failed: ~A" condition)
                       (finish "the threaded VT gate failed")))))
          (when fd (ignore-errors (wayland.ffi:close-fd fd)))
          (when session (ignore-errors (rattoon:stop session)))
          (ignore-errors
           (uiop:delete-directory-tree (pathname runtime-dir) :validate t)))))))
