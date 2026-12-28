;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ext-background-effect-v1: the manager global, capability events, per-surface
;;;; blur regions, double buffering and object lifetime.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.background-effect
  (:use #:cl #:rove)
  (:import-from #:wayland.test.server
                #:run-server
                #:raw-connect
                #:send-message
                #:send-bind
                #:send-get-registry
                #:read-events
                #:error-reply
                #:server-object)
  (:documentation
   "Tests for ext_background_effect_manager_v1 and ext_background_effect_surface_v1.")
  (:local-nicknames
   (:srv :wayland.server)
   (:cf :cf)
   (:wire :wayland.wire)
   (:ffi :wayland.ffi)))

(in-package #:wayland.test.background-effect)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  "Create a private runtime directory for a compositor fixture."
  (let ((path (format nil "/tmp/cl-wayland-background-effect-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-background-effect-compositor ((compositor) &body body)
  "Run BODY with COMPOSITOR bound to a headless compositor on a private socket."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let ((,compositor (cf:make-compositor :target t
                                :width 64 :height 64
                                :display-name "background-effect-test-0"
                                :runtime-dir ,directory)))
              (unwind-protect (locally ,@body)
                (srv:close-display (cf:compositor-display ,compositor))))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defun global-named (display interface)
  "Return the global DISPLAY advertises for INTERFACE, or NIL."
  (find interface (srv:display-globals display)
        :key #'srv:global-interface :test #'string=))

(defun bind-background-effect-client (display socket &key (manager-id 5)
                                                        (compositor-id 30)
                                                        (surface-id 31))
  "Bind wl_compositor and ext_background_effect_manager_v1, and make a surface.

Returns the events read while binding, so a test can inspect the initial
capabilities event."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)
  (send-bind socket 2
             (srv:global-name (global-named display "wl_compositor"))
             "wl_compositor" 1 compositor-id)
  (send-bind socket 2
             (srv:global-name (global-named display
                                            "ext_background_effect_manager_v1"))
             "ext_background_effect_manager_v1" 1 manager-id)
  (send-message socket compositor-id 0
                (lambda (buffer) (wire:put-new-id buffer surface-id)))
  (run-server display)
  (read-events socket))

(defun create-effect-object (display socket &key (manager-id 5) (surface-id 31)
                                                (object-id 40))
  "Ask for an effect object for SURFACE-ID and run the server."
  (send-message socket manager-id 1
                (lambda (buffer)
                  (wire:put-new-id buffer object-id)
                  (wire:put-object buffer surface-id)))
  (run-server display))

(defun make-region (display socket &key (compositor-id 30) (region-id 50))
  "Create a wl_region through wl_compositor and return its id."
  (send-message socket compositor-id 1
                (lambda (buffer) (wire:put-new-id buffer region-id)))
  (run-server display)
  region-id)

(defun add-region-rect (display socket x y width height &key (region-id 50))
  "Add a rectangle to the fixture's wl_region and run the server."
  (send-message socket region-id 1
                (lambda (buffer)
                  (wire:put-int buffer x)
                  (wire:put-int buffer y)
                  (wire:put-int buffer width)
                  (wire:put-int buffer height)))
  (run-server display))

(defun set-blur-region (display socket region-id &key (object-id 40) (commit t)
                                                      (surface-id 31))
  "Set OBJECT-ID's pending blur region to REGION-ID (or NIL) and optionally commit."
  (send-message socket object-id 1
                (lambda (buffer)
                  (wire:put-object buffer region-id)))
  (when commit
    (send-message socket surface-id 6 nil))
  (run-server display))

(defun capability-events (events manager-id)
  "Return the capability flag values in EVENTS for MANAGER-ID."
  (loop for (id opcode reader) in events
        when (and (= id manager-id) (= opcode 0))
          collect (wire:read-uint reader)))

;;; ---------------------------------------------------------------------------
;;; The protocol
;;; ---------------------------------------------------------------------------

(deftest the-background-effect-manager-is-advertised-and-sends-capabilities
  (with-background-effect-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (progn
             (let ((global (global-named display "ext_background_effect_manager_v1")))
               (ok global "the background-effect manager is a global")
               (ok (= 1 (srv:global-version global))
                   "and version 1 is the only version the protocol has")))
             (send-get-registry socket 2)
             (run-server display)
             (read-events socket)
             (send-bind socket 2
                        (srv:global-name (global-named display
                                                       "ext_background_effect_manager_v1"))
                        "ext_background_effect_manager_v1" 1 5)
             (run-server display)
             (let ((flags (capability-events (read-events socket) 5)))
               (ok (equal '(0) flags)
                   "binding the manager sends the current capability bits"))
             (srv:set-background-effect-capabilities display
                                                       srv:+background-effect-capability-blur+)
             (run-server display)
             (let ((flags (capability-events (read-events socket) 5)))
               (ok (equal '(1) flags)
                   "changing capabilities notifies every bound manager"))
             (srv:set-background-effect-capabilities display
                                                       srv:+background-effect-capability-blur+)
             (run-server display)
             (ok (null (capability-events (read-events socket) 5))
                 "setting the same capabilities again sends no duplicate event")
             (srv:set-background-effect-capabilities display 0)
             (run-server display)
             (let ((flags (capability-events (read-events socket) 5)))
               (ok (equal '(0) flags)
                   "and turning the capability off is announced too"))
        (ffi:close-fd socket)))))

(deftest a-blur-region-is-double-buffered-until-commit
  (with-background-effect-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-background-effect-client display socket)
             (create-effect-object display socket)
             (let ((surface (server-object display 31))
                   (object (server-object display 40)))
               (ok (typep object 'srv:ext-background-effect-surface-v1)
                   "get_background_effect makes a per-surface object")
               (ok (eq surface (srv:ext-background-effect-surface-v1-surface object)))
               (ok (null (srv:surface-background-effect-region surface))
                   "the initial committed blur region is empty"))
             (make-region display socket)
             (add-region-rect display socket 4 5 10 20)
             (set-blur-region display socket 50 :commit nil)
             (let ((surface (server-object display 31)))
               (ok (null (srv:surface-background-effect-region surface))
                   "setting a region does not change the committed state before commit")
               (ok (equal '((4 5 10 20))
                          (srv:surface-pending-background-effect-region surface))
                   "the pending copy holds the snapshotted rectangle"))
             (send-message socket 31 6 nil)             ; wl_surface.commit
             (run-server display)
             (let ((surface (server-object display 31)))
               (ok (equal '((4 5 10 20))
                          (srv:surface-background-effect-region surface))
                   "commit makes the blur region current")
               (ok (not (srv:surface-background-effect-region-pending-p surface))
                   "and clears the pending state"))
             (set-blur-region display socket nil :commit nil)
             (let ((surface (server-object display 31)))
               (ok (equal '((4 5 10 20))
                          (srv:surface-background-effect-region surface))
                   "a null region is double-buffered too")
               (ok (null (srv:surface-pending-background-effect-region surface))
                   "the pending copy is empty"))
             (send-message socket 31 6 nil)
             (run-server display)
             (ok (null (srv:surface-background-effect-region
                        (server-object display 31)))
                 "commit removes the effect"))
        (ffi:close-fd socket)))))

(deftest a-second-background-effect-object-for-one-surface-is-refused
  (with-background-effect-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-background-effect-client display socket)
             (create-effect-object display socket)
             (read-events socket)
             (create-effect-object display socket :object-id 41)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 5 object-id) "the error names the manager")
               (ok (= 0 code) "background_effect_exists is error 0")
               (ok (search "already has" message))))
        (ffi:close-fd socket)))))

(deftest destroying-the-effect-object-removes-the-region-at-the-next-commit
  (with-background-effect-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-background-effect-client display socket)
             (create-effect-object display socket)
             (make-region display socket)
             (add-region-rect display socket 0 0 8 8)
             (set-blur-region display socket 50)
             (ok (equal '((0 0 8 8))
                        (srv:surface-background-effect-region
                         (server-object display 31))))
             (send-message socket 40 0 nil)             ; effect object destroy
             (run-server display)
             (ok (null (server-object display 40)) "the object is gone")
             (ok (equal '((0 0 8 8))
                        (srv:surface-background-effect-region
                         (server-object display 31)))
                 "the committed region stays in force until commit")
             (send-message socket 31 6 nil)
             (run-server display)
             (ok (null (srv:surface-background-effect-region
                        (server-object display 31)))
                 "commit removes the region")
             (create-effect-object display socket :object-id 41)
             (ok (server-object display 41)
                 "a new object may be made after the old one is destroyed"))
        (ffi:close-fd socket)))))

(deftest destroying-the-surface-leaves-the-effect-object-inert
  (with-background-effect-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-background-effect-client display socket)
             (create-effect-object display socket)
             (send-message socket 31 0 nil)             ; wl_surface.destroy
             (run-server display)
             (read-events socket)                       ; the surface's delete_id
             (ok (null (srv:ext-background-effect-surface-v1-surface
                        (server-object display 40)))
                 "the object no longer points at the destroyed surface")
             (send-message socket 40 1
                           (lambda (buffer) (wire:put-object buffer nil)))
             (run-server display)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (ok (= 40 object-id) "the error names the effect object")
               (ok (= 0 code) "surface_destroyed is error 0")
               (ok (search "no longer exists" message))))
        (ffi:close-fd socket)))))

(deftest destroying-the-manager-leaves-the-effect-object-working
  (with-background-effect-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-background-effect-client display socket)
             (create-effect-object display socket)
             (send-message socket 5 0 nil)              ; manager destroy
             (run-server display)
             (ok (null (server-object display 5)) "the manager is gone")
             (ok (eq nil (srv:ext-background-effect-surface-v1-manager
                          (server-object display 40)))
                 "the object drops its pointer to the manager")
             (make-region display socket)
             (add-region-rect display socket 1 2 3 4)
             (set-blur-region display socket 50)
             (ok (equal '((1 2 3 4))
                        (srv:surface-background-effect-region
                         (server-object display 31)))
                 "and still sets its surface's blur region"))
        (ffi:close-fd socket)))))
