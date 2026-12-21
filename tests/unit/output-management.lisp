;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; wlr-output-management-unstable-v1 (version 4): the head/mode announcement,
;;;; configurations, apply/test, stale serial cancellation, protocol errors and
;;;; the framework's output model behind the head properties.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.output-management
  (:use #:cl #:rove)
  (:import-from #:wayland.test.server
                #:run-server
                #:raw-connect
                #:send-message
                #:send-bind
                #:send-get-registry
                #:read-events
                #:error-reply)
  (:documentation
   "Tests for zwlr_output_manager_v1 and the framework's output-management seam."))

(eval-when (:compile-toplevel :load-toplevel :execute)
  #+sbcl (sb-ext:add-package-local-nickname :srv :wayland.server :wayland.test.output-management)
  #+sbcl (sb-ext:add-package-local-nickname :cf :cf :wayland.test.output-management)
  #+sbcl (sb-ext:add-package-local-nickname :wire :wayland.wire :wayland.test.output-management)
  #+sbcl (sb-ext:add-package-local-nickname :ffi :wayland.ffi :wayland.test.output-management)
  #+sbcl (sb-ext:add-package-local-nickname :object :wayland.object :wayland.test.output-management)
)

(in-package #:wayland.test.output-management)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  "Create a private runtime directory for a compositor fixture."
  (let ((path (format nil "/tmp/cl-wayland-output-mgmt-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-output-compositor ((compositor &key (width 800) (height 600)
                                                    (scale 1))
                                  &body body)
  "Run BODY with COMPOSITOR bound to a headless compositor on a private socket."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let ((,compositor (cf:make-headless-compositor
                                :width ,width :height ,height :scale ,scale
                                :display-name "output-mgmt-test-0"
                                :runtime-dir ,directory)))
              (unwind-protect (locally ,@body)
                (srv:close-display (cf:compositor-display ,compositor))))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defun global-named (display interface)
  "Return the global DISPLAY advertises for INTERFACE, or NIL."
  (find interface (srv:display-globals display)
        :key #'srv:global-interface :test #'string=))

(defun events-on (events object-id)
  "The events in EVENTS whose target is OBJECT-ID."
  (remove-if-not (lambda (event) (= object-id (first event))) events))

(defun event-opcodes (events object-id)
  "The opcodes of the events in EVENTS whose target is OBJECT-ID."
  (mapcar #'second (events-on events object-id)))

(defun find-event (events object-id opcode)
  "The first event in EVENTS on OBJECT-ID with OPCODE."
  (find-if (lambda (event)
             (and (= object-id (first event)) (= opcode (second event))))
           events))

(defun event-uint (events object-id opcode)
  "The first uint argument of the first event on OBJECT-ID with OPCODE."
  (let ((event (find-event events object-id opcode)))
    (when event (wire:read-uint (third event)))))

(defun event-int (events object-id opcode)
  "The first int argument of the first event on OBJECT-ID with OPCODE."
  (let ((event (find-event events object-id opcode)))
    (when event (wire:read-int (third event)))))

(defun event-fixed (events object-id opcode)
  "The first fixed argument of the first event on OBJECT-ID with OPCODE."
  (let ((event (find-event events object-id opcode)))
    (when event (wire:read-fixed (third event)))))

(defun event-int-pair (events object-id opcode)
  "The two int arguments of the first event on OBJECT-ID with OPCODE."
  (let ((event (find-event events object-id opcode)))
    (when event
      (let ((reader (third event)))
        (list (wire:read-int reader) (wire:read-int reader))))))

(defun event-uint-pair (events object-id opcode)
  "The two uint arguments of the first event on OBJECT-ID with OPCODE."
  (let ((event (find-event events object-id opcode)))
    (when event
      (let ((reader (third event)))
        (list (wire:read-uint reader) (wire:read-uint reader))))))

(defun event-string (events object-id opcode)
  "The first string argument of the first event on OBJECT-ID with OPCODE."
  (let ((event (find-event events object-id opcode)))
    (when event (wire:read-string (third event)))))

(defun bind-manager (display socket &key (version 4) (manager-id 5))
  "Bind zwlr_output_manager_v1 at VERSION and return the binding plist.

The plist has :HEADS (head ids in manager order), :MODES (mode ids in the same
order), :SERIAL (the done serial) and :EVENTS (the initial batch, with the
manager.head, manager.done and head.mode readers consumed)."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)
  (send-bind socket 2 (srv:global-name (global-named display "zwlr_output_manager_v1"))
             "zwlr_output_manager_v1" version manager-id)
  (run-server display)
  (let* ((events (read-events socket))
         (heads (loop for event in events
                      when (and (= manager-id (first event)) (= 0 (second event)))
                        collect (wire:read-uint (third event))))
         (serial (let ((done (find-event events manager-id 1)))
                   (and done (wire:read-uint (third done)))))
         (modes (loop for head in heads
                      for mode-event = (find-event events head 3)
                      collect (and mode-event (wire:read-uint (third mode-event))))))
    (list :heads heads :modes modes :serial serial :events events)))

(defun bind-single-output-manager (display socket &key (manager-id 5))
  "Bind the manager and return HEAD-ID, MODE-ID and SERIAL values for one output."
  (let ((binding (bind-manager display socket :manager-id manager-id)))
    (values (first (getf binding :heads))
            (first (getf binding :modes))
            (getf binding :serial)
            (getf binding :events))))

(defun create-configuration (display socket serial &key (config-id 10)
                                                    (manager-id 5))
  "Send zwlr_output_manager_v1.create_configuration and return CONFIG-ID."
  (send-message socket manager-id 0
                (lambda (buffer)
                  (wire:put-new-id buffer config-id)
                  (wire:put-uint buffer serial)))
  (run-server display)
  config-id)

(defun enable-head (display socket config-id head-id &key (head-config-id 11))
  "Send configuration.enable_head and return HEAD-CONFIG-ID."
  (send-message socket config-id 0
                (lambda (buffer)
                  (wire:put-new-id buffer head-config-id)
                  (wire:put-object buffer head-id)))
  (run-server display)
  head-config-id)

(defun disable-head (display socket config-id head-id)
  "Send configuration.disable_head."
  (send-message socket config-id 1
                (lambda (buffer) (wire:put-object buffer head-id)))
  (run-server display))

(defun configuration-request (display socket config-id opcode &optional writer)
  "Send a configuration request (or test/apply/destroy) and run a cycle."
  (send-message socket config-id opcode writer)
  (run-server display))

(defun head-config-request (display socket head-config-id opcode &optional writer)
  "Send a configuration_head request and run a cycle."
  (send-message socket head-config-id opcode writer)
  (run-server display))

;;; ---------------------------------------------------------------------------
;;; Announcement
;;; ---------------------------------------------------------------------------

(deftest the-output-manager-is-advertised-at-version-four
  (with-output-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (global (global-named display "zwlr_output_manager_v1")))
      (ok global "the output manager is a global")
      (ok (= 4 (srv:global-version global))
          "version 4 includes adaptive sync and release requests"))))

(deftest binding-the-manager-announces-head-modes-and-done
  (with-output-compositor (compositor :width 400 :height 300 :scale 2)
    (let ((socket (raw-connect (cf:compositor-display compositor))))
      (unwind-protect
           (let* ((display (cf:compositor-display compositor))
                  (binding (bind-manager display socket))
                  (events (getf binding :events))
                  (head (first (getf binding :heads)))
                  (mode (first (getf binding :modes)))
                  (serial (getf binding :serial)))
             (ok head "manager.head introduced a head")
             (ok mode "head.mode introduced a mode")
             (ok (and (integerp serial) (plusp serial)) "manager.done carried a serial")
             (ok (find 0 (event-opcodes events head)) "head.name is opcode 0")
             (ok (find 1 (event-opcodes events head)) "head.description is opcode 1")
             (ok (find 3 (event-opcodes events head)) "head.mode is opcode 3")
             (ok (find 4 (event-opcodes events head)) "head.enabled is opcode 4")
             (ok (find 5 (event-opcodes events head)) "head.current_mode is opcode 5")
             (ok (find 6 (event-opcodes events head)) "head.position is opcode 6")
             (ok (find 7 (event-opcodes events head)) "head.transform is opcode 7")
             (ok (find 8 (event-opcodes events head)) "head.scale is opcode 8")
             (ok (find 13 (event-opcodes events head)) "head.adaptive_sync is opcode 13")
             (ok (equal "HEADLESS-1" (event-string events head 0)))
             (ok (search "cl-compositor-framework" (event-string events head 1)))
             (ok (= 1 (event-uint events head 4)) "the head starts enabled")
             (ok (= mode (event-uint events head 5))
                 "current_mode names the advertised mode object")
             (ok (equal '(0 0) (event-int-pair events head 6))
                 "position is (0, 0)")
             (ok (= 0 (event-uint events head 7)) "transform is normal")
             (ok (= 2 (event-fixed events head 8)) "scale is fixed 2")
             (ok (= 0 (event-uint events head 13)) "adaptive sync starts disabled")
             ;; The mode's own events: size 800x600, refresh 60000, preferred.
             (ok (equal '(800 600) (event-uint-pair events mode 0))
                 "mode.size arrived")
             (ok (= 60000 (event-uint events mode 1)))
             (ok (find-event events mode 2) "mode.preferred arrived")
             (ok (not (find-event events head 2))
                 "a virtual output with no physical size omits physical_size"))
        (ffi:close-fd socket)))))

;;; ---------------------------------------------------------------------------
;;; Apply, test and disable
;;; ---------------------------------------------------------------------------

(deftest applying-a-configuration-updates-the-output-and-sends-changes
  (with-output-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager display socket)
             (create-configuration display socket serial)
             (enable-head display socket 10 head)
             (head-config-request display socket 11 1
                                  (lambda (buffer)
                                    (wire:put-int buffer 1200)
                                    (wire:put-int buffer 900)
                                    (wire:put-int buffer 75000)))
             (head-config-request display socket 11 2
                                  (lambda (buffer)
                                    (wire:put-int buffer 10)
                                    (wire:put-int buffer 20)))
             (head-config-request display socket 11 3
                                  (lambda (buffer) (wire:put-int buffer 1)))
             (head-config-request display socket 11 4
                                  (lambda (buffer) (wire:put-fixed buffer 3/2)))
             (head-config-request display socket 11 5
                                  (lambda (buffer) (wire:put-uint buffer 1)))
             (configuration-request display socket 10 2) ; apply
             (let ((events (read-events socket)))
               (ok (find-event events 10 0) "configuration.succeeded arrived")
               (ok (not (find-event events 10 1)) "and not failed")
               (ok (find-event events 5 1) "manager.done follows the changes")
               (ok (> (event-uint events 5 1) serial) "with a fresh serial")
               (ok (equal '(10 20) (event-int-pair events head 6))
                   "position changed")
               (ok (= 1 (event-uint events head 7)) "transform changed")
               (ok (= 3/2 (event-fixed events head 8)) "scale changed")
               (ok (= 1 (event-uint events head 13)) "adaptive sync enabled")
               (ok (find-event events mode 3)
                   "the old mode object finished")
               (let* ((new-mode-event (find-event events head 3))
                      (new-mode (wire:read-uint (third new-mode-event))))
                 (ok new-mode "a new mode object was announced")
                 (ok (= new-mode (event-uint events head 5))
                     "current_mode names the new mode")
                 (ok (equal '(1200 900) (event-uint-pair events new-mode 0)))
                 (ok (= 75000 (event-uint events new-mode 1)))))
             (let ((output (cf:compositor-primary-output compositor)))
               (ok (= 10 (cf:output-x output)))
               (ok (= 20 (cf:output-y output)))
               (ok (= 1 (cf:output-transform output)))
               (ok (= 3/2 (cf:output-scale output)))
               (ok (= 800 (cf:output-width output))
                   "layout is mode over scale")
               (ok (= 600 (cf:output-height output)))
               (ok (= 75000 (cf:output-refresh output)))
               (ok (cf:output-adaptive-sync-p output))))
        (ffi:close-fd socket)))))

(deftest test-validates-without-changing-the-output
  (with-output-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager display socket)
             (declare (ignore mode))
             (create-configuration display socket serial)
             (enable-head display socket 10 head)
             (head-config-request display socket 11 4
                                  (lambda (buffer) (wire:put-fixed buffer 2)))
             (configuration-request display socket 10 3) ; test
             (let ((events (read-events socket)))
               (ok (find-event events 10 0) "configuration.succeeded arrived")
               (ok (not (find-event events 5 1))
                   "a test sends no manager.done: nothing changed")
               (ok (= 1 (cf:output-scale
                         (cf:compositor-primary-output compositor)))
                   "the output was not modified")))
        (ffi:close-fd socket)))))

(deftest a-disabled-head-is-not-rendered-and-enabling-replays-state
  (with-output-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager display socket)
             (declare (ignore mode))
             (let ((output (cf:compositor-primary-output compositor)))
               (create-configuration display socket serial)
               (disable-head display socket 10 head)
               (configuration-request display socket 10 2)
               (let ((events (read-events socket)))
                 (ok (find-event events 10 0) "disable succeeded")
                 (ok (= 0 (event-uint events head 4)) "head.enabled is zero")
                 (ok (not (cf:output-enabled-p output))))
               (ok (null (cf.backend.headless:render-output-frame compositor output))
                   "a disabled output renders nothing")
               ;; The initial manager done was serial 1 and disable bumped it to 2.
               ;; Fresh ids: the first configuration is still alive until its
               ;; client destroys it.
               (create-configuration display socket 2 :config-id 12)
               (enable-head display socket 12 head :head-config-id 13)
               (configuration-request display socket 12 2)
               (let ((events (read-events socket)))
                 (ok (find-event events 12 0) "enable succeeded")
                 (ok (= 1 (event-uint events head 4)) "head.enabled is one")
                 (ok (find-event events head 5)
                     "current_mode is replayed when the head is enabled again")
                 (ok (find-event events head 6) "position is replayed")
                 (ok (find-event events head 7) "transform is replayed")
                 (ok (find-event events head 8) "scale is replayed")
                 (ok (cf:output-enabled-p output))))
        (ffi:close-fd socket))))))

;;; ---------------------------------------------------------------------------
;;; Serials, hotplug and errors
;;; ---------------------------------------------------------------------------

(deftest an-outdated-serial-cancels-a-configuration
  (with-output-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager display socket)
             (declare (ignore head mode))
             (create-configuration display socket serial)
             (cf:resize-compositor compositor 500 400)
             (run-server display)
             (read-events socket)               ; the resize notification
             (configuration-request display socket 10 2) ; apply stale
             (let ((events (read-events socket)))
               (ok (find-event events 10 2) "configuration.cancelled arrived")
               (ok (not (find-event events 10 0)) "not succeeded")
               (ok (= 500 (cf:compositor-width compositor))
                   "the output keeps the resize"))
        (ffi:close-fd socket))))))

(deftest a-removed-head-finishes-and-bumps-the-serial
  (with-output-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (let* ((binding (bind-manager display socket))
                  (initial-serial (getf binding :serial)))
             (ok (= 1 (length (getf binding :heads))))
             (cf:add-output-global compositor
                                   :name "SECOND-1"
                                   :width 200 :height 100)
             (run-server display)
             (let* ((events (read-events socket))
                    (new-head (event-uint events 5 0))
                    (mode (event-uint events new-head 3))
                    (serial-after-add (event-uint events 5 1)))
               (ok new-head "adding an output announces a new head")
               (ok mode "with its mode")
               (ok (> serial-after-add initial-serial)
                   "manager.done carries a new serial")
               (cf:remove-output-global
                compositor
                (cf:output-global
                 (find "SECOND-1" (cf:compositor-outputs compositor)
                       :key #'cf:output-name :test #'string=)))
               (run-server display)
               (let ((events (read-events socket)))
                 (ok (find-event events new-head 9) "head.finished arrived")
                 (ok (find-event events mode 3) "mode.finished arrived")
                 (ok (> (event-uint events 5 1) serial-after-add)
                     "manager.done follows the removal")
                 (let* ((client (first (srv:display-clients display)))
                        (head-resource
                          (object:object-table-ref (srv:client-objects client)
                                                   new-head)))
                   (ok (srv:zwlr-output-head-v1-finished-p head-resource))))))
        (ffi:close-fd socket)))))

(deftest a-head-configured-twice-is-already-configured
  (with-output-compositor (compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor))))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager (cf:compositor-display compositor) socket)
             (declare (ignore mode))
             (create-configuration (cf:compositor-display compositor) socket serial)
             (enable-head (cf:compositor-display compositor) socket 10 head)
             (send-message socket 10 0
                           (lambda (buffer)
                             (wire:put-new-id buffer 12)
                             (wire:put-object buffer head)))
             (run-server (cf:compositor-display compositor))
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 10 object-id) "the error names the configuration")
               (ok (= 1 code) "already_configured_head")
               (ok (search "already configured" message))))
        (ffi:close-fd socket)))))

(deftest omitting-a-head-is-unconfigured-head
  (with-output-compositor (compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor))))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager (cf:compositor-display compositor) socket)
             (declare (ignore head mode))
             (create-configuration (cf:compositor-display compositor) socket serial)
             (configuration-request (cf:compositor-display compositor) socket 10 2)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 10 object-id))
               (ok (= 2 code) "unconfigured_head")
               (ok (search "not configured" message))))
        (ffi:close-fd socket)))))

(deftest applying-or-testing-a-configuration-twice-is-already-used
  (with-output-compositor (compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor))))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager (cf:compositor-display compositor) socket)
             (declare (ignore mode))
             (create-configuration (cf:compositor-display compositor) socket serial)
             (disable-head (cf:compositor-display compositor) socket 10 head)
             (configuration-request (cf:compositor-display compositor) socket 10 3) ; test
             (read-events socket)
             (configuration-request (cf:compositor-display compositor) socket 10 2) ; apply
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 10 object-id))
               (ok (= 3 code) "already_used")
               (ok (search "already been applied or tested" message))))
        (ffi:close-fd socket)))))

(deftest setting-a-property-twice-is-already-set
  (with-output-compositor (compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor))))
      (unwind-protect
           (multiple-value-bind (head mode serial)
               (bind-single-output-manager (cf:compositor-display compositor) socket)
             (declare (ignore mode))
             (create-configuration (cf:compositor-display compositor) socket serial)
             (enable-head (cf:compositor-display compositor) socket 10 head)
             (head-config-request (cf:compositor-display compositor) socket 11 4
                                  (lambda (buffer) (wire:put-fixed buffer 1)))
             (send-message socket 11 4 (lambda (buffer) (wire:put-fixed buffer 2)))
             (run-server (cf:compositor-display compositor))
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 11 object-id) "the error names the configuration head")
               (ok (= 1 code) "already_set")
               (ok (search "already been set" message))))
        (ffi:close-fd socket)))))

(deftest invalid-requests-are-refused-with-their-error-codes
  ;; One compositor, a fresh connection per refused request, because a protocol
  ;; error disconnects the offending client.
  (with-output-compositor (compositor)
    (flet ((case-with-config-head (name opcode writer expected-code)
             (declare (ignore name))
             (let ((socket (raw-connect (cf:compositor-display compositor))))
               (unwind-protect
                    (multiple-value-bind (head mode serial)
                        (bind-single-output-manager (cf:compositor-display compositor)
                                                    socket)
                      (declare (ignore mode))
                      (create-configuration (cf:compositor-display compositor)
                                            socket serial)
                      (enable-head (cf:compositor-display compositor)
                                   socket 10 head)
                      (send-message socket 11 opcode writer)
                      (run-server (cf:compositor-display compositor))
                      (destructuring-bind (object-id code message)
                          (error-reply (read-events socket))
                        (declare (ignore message))
                        (ok (= 11 object-id))
                        (ok (= expected-code code))))
                 (ffi:close-fd socket)))))
      (case-with-config-head "invalid custom mode" 1
        (lambda (buffer)
          (wire:put-int buffer 0) (wire:put-int buffer 100) (wire:put-int buffer 0))
        3)
      (case-with-config-head "invalid transform" 3
        (lambda (buffer) (wire:put-int buffer 8))
        4)
      (case-with-config-head "invalid scale" 4
        (lambda (buffer) (wire:put-fixed buffer 0))
        5)
      (case-with-config-head "invalid adaptive sync" 5
        (lambda (buffer) (wire:put-uint buffer 2))
        6))))

(deftest a-mode-from-another-head-is-invalid-mode
  (with-output-compositor (compositor)
    (let ((display (cf:compositor-display compositor))
          (socket (raw-connect (cf:compositor-display compositor))))
      (unwind-protect
           (progn
             (cf:add-output-global compositor :name "SECOND-1"
                                              :width 320 :height 240)
             (let* ((binding (bind-manager display socket))
                    (heads (getf binding :heads))
                    (modes (getf binding :modes))
                    (serial (getf binding :serial)))
               (ok (= 2 (length heads)))
               (create-configuration display socket serial)
               (enable-head display socket 10 (first heads))
               (send-message socket 11 0
                             (lambda (buffer) (wire:put-object buffer (second modes))))
               (run-server display)
               (destructuring-bind (object-id code message)
                   (error-reply (read-events socket))
                 (declare (ignore message))
                 (ok (= 11 object-id))
                 (ok (= 2 code) "invalid_mode"))))
        (ffi:close-fd socket)))))
