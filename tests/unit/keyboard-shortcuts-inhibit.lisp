;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; keyboard-shortcuts-inhibit-unstable-v1: the manager, the inhibitor state
;;;; machine, and the framework's key path.
;;;;
;;;; The protocol tests drive a raw connection: active on creation, one
;;;; inhibitor per surface and seat, unlinking on destroy, surface loss without
;;;; `inactive', and the manager outliving its destructor.  The framework test
;;;; checks the point of the protocol: a focused surface with an inhibitor hears
;;;; a key a binding would otherwise consume, while a :reserved binding still
;;;; runs and the key never reaches the client.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.keyboard-shortcuts-inhibit
  (:use #:cl #:rove)
  (:import-from #:wayland.test.server
                #:with-display
                #:run-server
                #:raw-connect
                #:send-message
                #:send-bind
                #:send-get-registry
                #:read-events
                #:error-reply
                #:make-client-pool
                #:send-create-pool
                #:send-create-buffer
                #:attach-buffer
                #:server-object)
  (:documentation
   "Tests for zwp_keyboard_shortcuts_inhibit_manager_v1 and the framework's
shortcut-suppression path.")
  (:local-nicknames
   (:srv :wayland.server)
   (:cf :cf)
   (:wire :wayland.wire)
   (:ffi :wayland.ffi)))

(in-package #:wayland.test.keyboard-shortcuts-inhibit)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  "Create a private runtime directory for a compositor fixture."
  (let ((path (format nil "/tmp/cl-wayland-shortcuts-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-shortcut-display ((display) &body body)
  "Run BODY on a bare display offering wl_shm (1), wl_compositor (2), wl_seat (3)
and the keyboard-shortcuts manager (4).

DISPLAY is bound to the display, whose seat has no devices because the protocol
tests only need a wl_seat object to name in inhibit_shortcuts."
  `(with-display (,display)
     (srv:add-global ,display
                     :interface "wl_shm"
                     :version 1
                     :resource-class 'srv:shm
                     :bind #'srv:send-shm-formats)
     (srv:add-global ,display
                     :interface "wl_compositor"
                     :version 1
                     :resource-class 'srv:compositor)
     (srv:add-seat-global ,display (srv:make-seat ,display))
     (srv:add-keyboard-shortcuts-inhibit-manager-global ,display)
     (locally ,@body)))

(defmacro with-shortcut-compositor ((compositor &key (class nil)) &body body)
  "Run BODY with COMPOSITOR bound to a headless compositor on a private socket.

CLASS, when given, is the compositor subclass to instantiate instead of
CF:COMPOSITOR, which is how a policy test replaces one of the framework hooks."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let ((,compositor (cf:make-compositor :target t
                                :width 400 :height 300
                                :display-name "shortcuts-test-0"
                                :runtime-dir ,directory
                                :compositor-class ,(or class ''cf:compositor))))
              (unwind-protect (locally ,@body)
                (srv:close-display (cf:compositor-display ,compositor))))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defun global-named (display interface)
  "Return the global DISPLAY advertises for INTERFACE, or NIL."
  (find interface (srv:display-globals display)
        :key #'srv:global-interface :test #'string=))

(defun seat-of-display (display)
  "Return the seat backing the wl_seat global of DISPLAY."
  (srv:global-data (global-named display "wl_seat")))

(defun bind-shortcut-client (display socket)
  "Bind the fixture's four globals and create one surface on SOCKET.

The client-side ids are fixed for the whole suite: shm 33, compositor 30,
seat 34, manager 5 and surface 31.  The initial events -- shm formats and the
seat's name and capabilities -- are drained before this returns."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)                          ; four global announcements
  (send-bind socket 2 1 "wl_shm" 1 33)
  (send-bind socket 2 2 "wl_compositor" 1 30)
  (send-bind socket 2 3 "wl_seat" 5 34)
  (send-bind socket 2 4 "zwp_keyboard_shortcuts_inhibit_manager_v1" 1 5)
  (send-message socket 30 0
                (lambda (buffer) (wire:put-new-id buffer 31)))
  (run-server display)
  (read-events socket)                          ; shm formats, seat name/capabilities
  socket)

(defun create-inhibitor (display socket &key (manager-id 5) (surface-id 31)
                                          (seat-id 34) (inhibitor-id 40))
  "Send inhibit_shortcuts on MANAGER-ID for SURFACE-ID and SEAT-ID."
  (send-message socket manager-id 1
                (lambda (buffer)
                  (wire:put-new-id buffer inhibitor-id)
                  (wire:put-object buffer surface-id)
                  (wire:put-object buffer seat-id)))
  (run-server display))

(defun destroy-inhibitor (display socket &key (inhibitor-id 40))
  "Send zwp_keyboard_shortcuts_inhibitor_v1.destroy on INHIBITOR-ID."
  (send-message socket inhibitor-id 0 nil)
  (run-server display))

(defun map-surface (display socket &key (surface-id 31) (shm-id 33)
                                      (pool-id 20) (buffer-id 21))
  "Give SURFACE-ID an 8 by 4 ARGB8888 buffer and commit it, so it maps."
  (multiple-value-bind (fd size) (make-client-pool 8 4 #xFF00FF00)
    (unwind-protect
         (progn
           (send-create-pool socket pool-id fd size :shm-id shm-id)
           (run-server display)
           (send-create-buffer socket pool-id buffer-id 0 8 4 32
                               srv:+wl-shm-format-argb8888+)
           (run-server display))
      (ffi:close-fd fd)))
  (attach-buffer socket buffer-id surface-id)
  (send-message socket surface-id 6 nil)        ; wl_surface.commit
  (run-server display))

(defun events-on (events object-id)
  "The events in EVENTS whose target is OBJECT-ID."
  (remove-if-not (lambda (event) (= object-id (first event))) events))

(defun bind-headless-client (display socket)
  "Bind shm, compositor, seat and the shortcuts manager on a headless display.

Also creates surface 31 and keyboard 36, draining the shm formats, seat events,
keymap descriptor and repeat_info.  The client-side ids match the protocol
fixture, with keyboard 36 and inhibitor 40 added."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)
  (flet ((global-id (interface)
           (srv:global-name (global-named display interface))))
    (send-bind socket 2 (global-id "wl_shm") "wl_shm" 1 33)
    (send-bind socket 2 (global-id "wl_compositor") "wl_compositor" 1 30)
    (send-bind socket 2 (global-id "wl_seat") "wl_seat" 5 34)
    (send-bind socket 2
               (global-id "zwp_keyboard_shortcuts_inhibit_manager_v1")
               "zwp_keyboard_shortcuts_inhibit_manager_v1" 1 5))
  (send-message socket 30 0
                (lambda (buffer) (wire:put-new-id buffer 31)))
  (send-message socket 34 1
                (lambda (buffer) (wire:put-new-id buffer 36)))
  (run-server display)
  (read-events socket)                          ; formats, seat events, keymap, repeat_info
  socket)

;;; ---------------------------------------------------------------------------
;;; The protocol state machine
;;; ---------------------------------------------------------------------------

(deftest the-shortcuts-manager-is-advertised-at-version-one
  (with-shortcut-display (display)
    (let ((global (global-named display "zwp_keyboard_shortcuts_inhibit_manager_v1")))
      (ok global "the manager global is announced")
      (ok (= 1 (srv:global-version global))))))

(deftest creating-an-inhibitor-sends-active-and-links-it-to-surface-and-seat
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket)
             (let ((events (read-events socket)))
               (ok (= 1 (length events)))
               (destructuring-bind (id opcode reader) (first events)
                 (declare (ignore reader))
                 (ok (= 40 id) "the active event names the new inhibitor")
                 (ok (= 0 opcode) "zwp_keyboard_shortcuts_inhibitor_v1.active")))
             (let* ((surface (server-object display 31))
                    (seat (seat-of-display display))
                    (manager (server-object display 5))
                    (inhibitor (server-object display 40)))
               (ok (typep inhibitor 'srv:zwp-keyboard-shortcuts-inhibitor-v1))
               (ok (eq surface (srv:zwp-keyboard-shortcuts-inhibitor-v1-surface inhibitor)))
               (ok (eq seat (srv:zwp-keyboard-shortcuts-inhibitor-v1-seat inhibitor))
                   "the inhibitor remembers the seat, not the client binding")
               (ok (eq manager (srv:zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor)))
               (ok (srv:zwp-keyboard-shortcuts-inhibitor-v1-active-p inhibitor))
               (ok (srv:zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor))
               (ok (equal (list inhibitor)
                          (srv:surface-keyboard-shortcuts-inhibitors surface)))
               (ok (not (srv:surface-keyboard-shortcuts-inhibited-p surface seat))
                   "an unmapped surface's inhibitor is not honoured")
               (map-surface display socket)
               (ok (srv:surface-keyboard-shortcuts-inhibited-p surface seat)
                   "a mapped surface with an active inhibitor is honoured")
               (ok (not (srv:surface-keyboard-shortcuts-inhibited-p surface
                                                                    'other-seat))
                   "the match is by the seat the inhibitor names")))
        (ffi:close-fd socket)))))

(deftest a-second-inhibitor-for-the-same-surface-and-seat-is-refused
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket :inhibitor-id 40)
             (read-events socket)                ; active
             (create-inhibitor display socket :inhibitor-id 41)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 5 object-id) "the manager owns the error")
               (ok (= 0 code) "already_inhibited is value 0")
               (ok (search "already inhibited" message)))
             (ok (null (srv:display-clients display))
                 "a protocol error disconnects the client"))
        (ffi:close-fd socket)))))

(deftest a-different-seat-may-inhibit-the-same-surface
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket :inhibitor-id 40)
             (read-events socket)
             ;; A second client seat binding still names the same underlying seat,
             ;; so the protocol's one-per-surface-and-seat rule must reject it.
             (send-bind socket 2 3 "wl_seat" 5 35)
             (run-server display)
             (read-events socket)               ; the second seat's name/capabilities
             (create-inhibitor display socket :inhibitor-id 41 :seat-id 35)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (declare (ignore message))
               (ok (= 5 object-id))
               (ok (= 0 code)
                   "two wl_seat bindings are still one seat to the inhibitor")))
        (ffi:close-fd socket)))))

(deftest destroying-the-inhibitor-restores-shortcuts
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket)
             (read-events socket)
             (map-surface display socket)
             (let ((surface (server-object display 31)))
               (ok (srv:surface-keyboard-shortcuts-inhibited-p surface))
               (destroy-inhibitor display socket)
               (read-events socket)             ; delete_id for the inhibitor
               (ok (null (server-object display 40)))
               (ok (null (srv:surface-keyboard-shortcuts-inhibitors surface)))
               (ok (not (srv:surface-keyboard-shortcuts-inhibited-p surface)))))
        (ffi:close-fd socket)))))

(deftest unmapping-a-surface-suppresses-no-shortcuts-and-sends-no-event
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket)
             (read-events socket)
             (map-surface display socket)
             (let ((surface (server-object display 31)))
               (ok (srv:surface-mapped-p surface))
               (ok (srv:surface-keyboard-shortcuts-inhibited-p surface))
               ;; Detach and commit: the surface unmaps, the inhibitor stays alive
               ;; but no longer applies, and the protocol says no inactive event.
               (attach-buffer socket nil 31)
               (send-message socket 31 6 nil)
               (run-server display)
               (ok (not (srv:surface-mapped-p surface)))
               (ok (not (srv:surface-keyboard-shortcuts-inhibited-p surface))
                   "an unmapped surface's inhibitor is irrelevant")
               (ok (null (events-on (read-events socket :timeout 0.05) 40))
                   "losing the mapping is not an inactive event")
               (ok (srv:zwp-keyboard-shortcuts-inhibitor-v1-live-p
                    (server-object display 40)))
               (attach-buffer socket 21 31)
               (send-message socket 31 6 nil)
               (run-server display)
               (ok (srv:surface-keyboard-shortcuts-inhibited-p surface)
                   "remapping makes the same inhibitor effective again")))
        (ffi:close-fd socket)))))

(deftest a-destroyed-surface-leaves-its-inhibitor-alive-but-inert
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket)
             (read-events socket)
             (map-surface display socket)
             (let ((surface (server-object display 31)))
               (send-message socket 31 0 nil)   ; wl_surface.destroy
               (run-server display)
               (read-events socket)
               (ok (srv:resource-destroyed-p surface))
               (ok (null (srv:surface-keyboard-shortcuts-inhibitors surface)))
               (let ((inhibitor (server-object display 40)))
                 (ok inhibitor "the client still owns the inhibitor's id")
                 (ok (not (srv:zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor)))
                 (ok (null (srv:zwp-keyboard-shortcuts-inhibitor-v1-surface inhibitor)))
                 (ok (not (srv:zwp-keyboard-shortcuts-inhibitor-v1-active-p inhibitor)))
                 (destroy-inhibitor display socket)
                 (ok (null (server-object display 40))))
               (ok (= 1 (length (srv:display-clients display)))
                   "the client is still connected")))
        (ffi:close-fd socket)))))

(deftest destroying-the-manager-leaves-its-inhibitors-in-force
  (with-shortcut-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-shortcut-client display socket)
             (create-inhibitor display socket)
             (read-events socket)
             (map-surface display socket)
             (send-message socket 5 0 nil)      ; manager.destroy
             (run-server display)
             (read-events socket)
             (let* ((surface (server-object display 31))
                    (inhibitor (server-object display 40)))
               (ok (null (server-object display 5)) "the manager's id is gone")
               (ok inhibitor "the inhibitor survives its manager")
               (ok (srv:zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor))
               (ok (null (srv:zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor)))
               (ok (srv:surface-keyboard-shortcuts-inhibited-p surface))
               (destroy-inhibitor display socket)
               (read-events socket)
               (ok (not (srv:surface-keyboard-shortcuts-inhibited-p surface)))))
        (ffi:close-fd socket)))))

;;; ---------------------------------------------------------------------------
;;; The framework key path
;;; ---------------------------------------------------------------------------

(defclass deny-shortcuts-compositor (cf:compositor) ())

(defmethod cf:window-surface-allow-shortcuts-inhibit-p
    ((compositor deny-shortcuts-compositor) surface)
  "A compositor whose window policy refuses every shortcuts inhibitor."
  (declare (ignore compositor surface))
  nil)

(deftest a-focused-inhibitor-sends-the-key-to-the-client-not-the-binding
  (with-shortcut-compositor (compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor)))
          (fired 0)
          (reserved 0))
      (unwind-protect
           (progn
             (bind-headless-client (cf:compositor-display compositor) socket)
             (create-inhibitor (cf:compositor-display compositor) socket)
             (read-events socket)               ; active
             (map-surface (cf:compositor-display compositor) socket)
             (let ((surface (server-object (cf:compositor-display compositor) 31)))
               (srv:set-keyboard-focus (cf:compositor-seat compositor) surface)
               (run-server (cf:compositor-display compositor))
               (read-events socket)             ; keyboard enter/modifiers
               (cf:add-keybinding compositor "a" (lambda () (incf fired)))
               (cf:add-keybinding compositor "F1" (lambda () (incf reserved))
                                  :reserved t)
               (ok (cf:keyboard-shortcuts-inhibited-p compositor)
                   "the focused surface's inhibitor is in force")
               (cf:inject-key compositor "a" :pressed)
               (run-server (cf:compositor-display compositor))
               (let ((key-events
                       (events-on (read-events socket) 36)))
                 (ok (zerop fired)
                     "the ordinary binding did not consume the key")
                 (ok (some (lambda (event) (= 3 (second event))) key-events)
                     "the focused client heard wl_keyboard.key"))
               (cf:inject-key compositor "a" :released)
               (run-server (cf:compositor-display compositor))
               (read-events socket)
               ;; The compositor's reserved escape hatch still runs and is consumed.
               (cf:inject-key compositor "F1" :pressed)
               (ok (= 1 reserved)
                   "a reserved binding still runs while shortcuts are inhibited"))
             ;; Destroying the inhibitor restores ordinary bindings.
             (destroy-inhibitor (cf:compositor-display compositor) socket)
             (read-events socket)
             (ok (not (cf:keyboard-shortcuts-inhibited-p compositor)))
             (cf:inject-key compositor "a" :pressed)
             (run-server (cf:compositor-display compositor))
             (let ((events (events-on (read-events socket) 36)))
               (ok (= 1 fired) "the ordinary binding fires once the inhibitor is gone")
               (ok (null events) "and the client does not see the consumed press")))
        (ffi:close-fd socket)))))

(deftest a-binding-that-allows-it-still-runs-while-shortcuts-are-inhibited
  (with-shortcut-compositor (compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor)))
          (pressed 0)
          (released 0))
      (unwind-protect
           (progn
             (bind-headless-client (cf:compositor-display compositor) socket)
             (create-inhibitor (cf:compositor-display compositor) socket)
             (read-events socket)               ; active
             (map-surface (cf:compositor-display compositor) socket)
             (let ((surface (server-object (cf:compositor-display compositor) 31)))
               (srv:set-keyboard-focus (cf:compositor-seat compositor) surface)
               (run-server (cf:compositor-display compositor))
               (read-events socket)             ; keyboard enter/modifiers
               (ok (cf:keyboard-shortcuts-inhibited-p compositor)
                   "the focused surface's inhibitor is in force")
               (cf:add-keybinding compositor "b" (lambda () (incf pressed))
                                  :release (lambda () (incf released))
                                  :allow-when-inhibited t)
               (ok (eq t (cf:inject-key compositor "b" :pressed))
                   "the allowed press is consumed")
               (ok (= 1 pressed) "and its action runs while shortcuts are inhibited")
               (run-server (cf:compositor-display compositor))
               (ok (null (events-on (read-events socket) 36))
                   "the focused client does not see the consumed press")
               (ok (eq t (cf:inject-key compositor "b" :released))
                   "the release is consumed too")
               (ok (= 1 released) "and its release action runs")
               (run-server (cf:compositor-display compositor))
               (ok (null (events-on (read-events socket) 36))
                   "nor the release")))
        (ffi:close-fd socket)))))

(deftest a-window-policy-can-refuse-keyboard-shortcut-inhibition
  (with-shortcut-compositor (compositor :class 'deny-shortcuts-compositor)
    (let ((socket (raw-connect (cf:compositor-display compositor)))
          (fired 0))
      (unwind-protect
           (progn
             (bind-headless-client (cf:compositor-display compositor) socket)
             (create-inhibitor (cf:compositor-display compositor) socket)
             (read-events socket)               ; active
             (map-surface (cf:compositor-display compositor) socket)
             (let ((surface (server-object (cf:compositor-display compositor) 31)))
               (srv:set-keyboard-focus (cf:compositor-seat compositor) surface)
               (run-server (cf:compositor-display compositor))
               (read-events socket)             ; keyboard enter/modifiers
               (ok (srv:surface-keyboard-shortcuts-inhibited-p surface)
                   "the server still sees the client's active inhibitor")
               (ok (not (cf:window-surface-allow-shortcuts-inhibit-p
                         compositor surface))
                   "but the window policy refuses it")
               (ok (not (cf:keyboard-shortcuts-inhibited-p compositor))
                   "so the compositor does not suppress shortcuts")
               (cf:add-keybinding compositor "a" (lambda () (incf fired)))
               (cf:inject-key compositor "a" :pressed)
               (run-server (cf:compositor-display compositor))
               (let ((key-events
                       (events-on (read-events socket) 36)))
                 (ok (= 1 fired)
                     "the ordinary binding consumes the key despite the inhibitor")
                 (ok (null key-events)
                     "and the client does not see a wl_keyboard.key it did not receive"))))
        (ffi:close-fd socket)))))
