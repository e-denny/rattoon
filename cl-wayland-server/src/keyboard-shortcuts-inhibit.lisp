;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; keyboard-shortcuts-inhibit-unstable-v1 on the server side:
;;;; zwp_keyboard_shortcuts_inhibit_manager_v1 and
;;;; zwp_keyboard_shortcuts_inhibitor_v1.
;;;;
;;;; A client creates an inhibitor for one of its surfaces on a seat.  While that
;;;; surface is mapped and holds the seat's keyboard focus, the compositor should
;;;; let the surface see keys it would otherwise consume for its own shortcuts.
;;;; The protocol deliberately leaves the compositor a way out: it may keep a
;;;; reserved key combination (rattoon keeps the console VT chord) and may
;;;; deactivate an inhibitor on user request.  This implementation has no
;;;; deactivating UI, so an inhibitor is active from creation until destroyed;
;;;; the framework decides when it actually suppresses shortcuts by checking
;;;; SURFACE-KEYBOARD-SHORTCUTS-INHIBITED-P on the focused surface.
;;;;
;;;; Two details are easy to get wrong.  The inhibitor is not a role: any
;;;; surface may carry one, and destroying the surface leaves the client's
;;;; inhibitor id valid and destroyable.  And losing focus or unmapping the
;;;; surface does not send `inactive': the spec says no event is emitted in
;;;; those cases, only when the compositor deliberately restores shortcuts.

(in-package #:wayland.server)

;;; ---------------------------------------------------------------------------
;;; The global
;;; ---------------------------------------------------------------------------

(defun add-keyboard-shortcuts-inhibit-manager-global
    (display &key (version 1))
  "Register zwp_keyboard_shortcuts_inhibit_manager_v1 on DISPLAY and return it.

VERSION is the protocol's only version, 1.  The global is offered by the
headless compositor so a client that wants its keys -- a fullscreen game, a
remote-desktop viewer, a presentation -- can ask not to lose its shortcuts."
  (add-global display
              :interface "zwp_keyboard_shortcuts_inhibit_manager_v1"
              :version version
              :resource-class 'zwp-keyboard-shortcuts-inhibit-manager-v1))

;;; ---------------------------------------------------------------------------
;;; The manager
;;; ---------------------------------------------------------------------------

(defmethod zwp-keyboard-shortcuts-inhibit-manager-v1.destroy
    ((manager zwp-keyboard-shortcuts-inhibit-manager-v1))
  "Destroy MANAGER; the inhibitors it made stay alive, as the spec says.

Each inhibitor drops its pointer to the manager, because the manager's object id
is gone.  The inhibitors stay linked to their surfaces and keep suppressing
shortcuts until their clients destroy them or the surfaces die."
  (dolist (inhibitor (zwp-keyboard-shortcuts-inhibit-manager-v1-inhibitors manager))
    (when (eq (zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor) manager)
      (setf (zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor) nil)))
  (setf (zwp-keyboard-shortcuts-inhibit-manager-v1-inhibitors manager) nil)
  (destroy-resource manager))

(defmethod zwp-keyboard-shortcuts-inhibit-manager-v1.inhibit-shortcuts
    ((manager zwp-keyboard-shortcuts-inhibit-manager-v1) surface seat)
  "Create an inhibitor for SURFACE on SEAT and return it.

SURFACE must be a wl_surface and SEAT a wl_seat from MANAGER's connection;
anything else is invalid_object on the manager, because this protocol has no
object-type error of its own.  A second inhibitor for the same surface and seat
is already_inhibited -- also on the manager -- because the protocol allows one
per pair; a different surface or a different seat is allowed.

The inhibitor becomes active at once and the active event is sent before this
returns.  Whether the surface's focused state lets it suppress shortcuts is a
compositor question answered by SURFACE-KEYBOARD-SHORTCUTS-INHIBITED-P."
  (let ((client (resource-client manager)))
    (unless (and (typep surface 'surface)
                 (eq client (resource-client surface)))
      (protocol-error client (resource-id manager) +error-invalid-object+
                      "inhibit_shortcuts needs a wl_surface from this connection"))
    (unless (and (typep seat 'seat-resource)
                 (eq client (resource-client seat)))
      (protocol-error client (resource-id manager) +error-invalid-object+
                      "inhibit_shortcuts needs a wl_seat from this connection"))
    (let ((the-seat (seat-resource-seat seat)))
      (when (loop for existing in (surface-keyboard-shortcuts-inhibitors surface)
                  thereis (and (zwp-keyboard-shortcuts-inhibitor-v1-live-p existing)
                               (eq the-seat
                                   (zwp-keyboard-shortcuts-inhibitor-v1-seat
                                    existing))))
        (protocol-error client (resource-id manager)
                        +zwp-keyboard-shortcuts-inhibit-manager-v1-error-already-inhibited+
                        "shortcuts are already inhibited on wl_surface ~D for seat ~A"
                        (resource-id surface) (seat-name the-seat)))
      (let ((inhibitor (allocate-resource
                        client
                        (resolve-interface "zwp_keyboard_shortcuts_inhibitor_v1")
                        :version (resource-version manager)
                        :class 'zwp-keyboard-shortcuts-inhibitor-v1
                        :destroy-function #'destroy-keyboard-shortcuts-inhibitor)))
        (setf (zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor) manager
              (zwp-keyboard-shortcuts-inhibitor-v1-surface inhibitor) surface
              (zwp-keyboard-shortcuts-inhibitor-v1-seat inhibitor) the-seat
              (zwp-keyboard-shortcuts-inhibitor-v1-active-p inhibitor) t
              (zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor) t)
        (push inhibitor (surface-keyboard-shortcuts-inhibitors surface))
        (setf (zwp-keyboard-shortcuts-inhibit-manager-v1-inhibitors manager)
              (append (zwp-keyboard-shortcuts-inhibit-manager-v1-inhibitors manager)
                      (list inhibitor)))
        (log-message :debug "client ~D: keyboard shortcuts inhibitor ~D for wl_surface ~D on seat ~A"
                     (client-id client) (resource-id inhibitor)
                     (resource-id surface) (seat-name the-seat))
        (zwp-keyboard-shortcuts-inhibitor-v1.active inhibitor)
        inhibitor))))

;;; ---------------------------------------------------------------------------
;;; The inhibitor
;;; ---------------------------------------------------------------------------

(defmethod zwp-keyboard-shortcuts-inhibitor-v1.destroy
    ((inhibitor zwp-keyboard-shortcuts-inhibitor-v1))
  "Destroy INHIBITOR, restoring compositor shortcuts on its surface."
  (destroy-resource inhibitor))

(defun destroy-keyboard-shortcuts-inhibitor (inhibitor)
  "INHIBITOR's id is gone: unlink it from its surface and manager.

Either order is harmless: the surface may already be destroyed and have cleared
its link, and the manager may already be gone.  No event is sent because the
destructor request destroys the object that would receive it.  Returns NIL."
  (let ((surface (zwp-keyboard-shortcuts-inhibitor-v1-surface inhibitor)))
    (when surface
      (setf (surface-keyboard-shortcuts-inhibitors surface)
            (remove inhibitor (surface-keyboard-shortcuts-inhibitors surface)
                    :test #'eq)
            (zwp-keyboard-shortcuts-inhibitor-v1-surface inhibitor) nil)))
  (let ((manager (zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor)))
    (when manager
      (setf (zwp-keyboard-shortcuts-inhibit-manager-v1-inhibitors manager)
            (remove inhibitor
                    (zwp-keyboard-shortcuts-inhibit-manager-v1-inhibitors manager)
                    :test #'eq)
            (zwp-keyboard-shortcuts-inhibitor-v1-manager inhibitor) nil)))
  (setf (zwp-keyboard-shortcuts-inhibitor-v1-active-p inhibitor) nil
        (zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor) nil)
  nil)

(defun forget-surface-keyboard-shortcuts-inhibitors (surface)
  "SURFACE died: its inhibitors stop applying but their ids stay alive.

The protocol says a destroyed surface makes its inhibitors irrelevant without a
compositor sending `inactive'.  Destroying the resources would be wrong because
the client still owns those ids and may destroy them later.  Called from
SURFACE-DESTROYED.  Returns NIL."
  (dolist (inhibitor (surface-keyboard-shortcuts-inhibitors surface))
    (setf (zwp-keyboard-shortcuts-inhibitor-v1-surface inhibitor) nil
          (zwp-keyboard-shortcuts-inhibitor-v1-active-p inhibitor) nil
          (zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor) nil))
  (setf (surface-keyboard-shortcuts-inhibitors surface) nil)
  nil)

;;; ---------------------------------------------------------------------------
;;; The question a compositor asks
;;; ---------------------------------------------------------------------------

(defun surface-keyboard-shortcuts-inhibited-p (surface &optional seat)
  "Whether SURFACE currently asks the compositor to leave its keyboard keys alone.

True when SURFACE is mapped and has a live, active inhibitor for SEAT (or for
any seat when SEAT is NIL).  Focus is deliberately not part of this answer: the
framework asks about the surface that holds focus, and an inhibitor on an
unmapped surface is not honoured because a hidden client must not swallow keys
while another window is in front."
  (and surface
       (surface-mapped-p surface)
       (loop for inhibitor in (surface-keyboard-shortcuts-inhibitors surface)
             thereis (and (zwp-keyboard-shortcuts-inhibitor-v1-live-p inhibitor)
                          (zwp-keyboard-shortcuts-inhibitor-v1-active-p inhibitor)
                          (or (null seat)
                              (eq seat (zwp-keyboard-shortcuts-inhibitor-v1-seat
                                        inhibitor)))))
       t))
