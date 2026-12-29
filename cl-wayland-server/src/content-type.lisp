;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; content_type_v1 on the server side: wp_content_type_manager_v1 and
;;;; wp_content_type_v1.
;;;;
;;;; A client describes what a surface shows -- none, photo, video or game -- as
;;;; a presentation hint.  The protocol has no events.  The content type is
;;;; double-buffered with the surface's other state: set_content_type writes the
;;;; pending slot, wl_surface.commit makes it current, and destroying the object
;;;; schedules a revert to :none at the next commit.  A surface has at most one
;;;; live object; a second request is already_constructed.

(in-package #:wayland.server)

(defconstant +content-type-version+ 1
  "The only wp_content_type_manager_v1 version there has been.")

;;; ---------------------------------------------------------------------------
;;; The global
;;; ---------------------------------------------------------------------------

(defun add-content-type-manager-global
    (display &key (version +content-type-version+))
  "Register wp_content_type_manager_v1 on DISPLAY and return the GLOBAL.

VERSION is the version advertised, which is 1.  The global carries no initial
events; binding it lets a client attach a content-type object to a surface."
  (add-global display
              :interface "wp_content_type_manager_v1"
              :version version
              :resource-class 'wp-content-type-manager-v1))

;;; ---------------------------------------------------------------------------
;;; The manager
;;; ---------------------------------------------------------------------------

(defmethod wp-content-type-manager-v1.destroy
    ((manager wp-content-type-manager-v1))
  "Destroy MANAGER; the content-type objects it made stay alive, as the spec says."
  (destroy-resource manager))

(defmethod wp-content-type-manager-v1.get-surface-content-type
    ((manager wp-content-type-manager-v1) surface)
  "Create a content-type object for SURFACE and return it.

SURFACE must be a wl_surface from MANAGER's connection, and a surface may have at
most one live object: a second request raises the protocol's already_constructed
error.  The new object leaves the surface's content type as it was until the
client sets one and commits."
  (let ((client (resource-client manager)))
    (unless (and (typep surface 'surface)
                 (eq client (resource-client surface)))
      (protocol-error client (resource-id manager) +error-invalid-object+
                      "get_surface_content_type needs a wl_surface from this connection"))
    (let ((existing (surface-content-type-object surface)))
      (when (and existing (not (resource-destroyed-p existing)))
        (protocol-error client (resource-id manager)
                        +wp-content-type-manager-v1-error-already-constructed+
                        "wl_surface ~D already has content-type object ~D"
                        (resource-id surface) (resource-id existing))))
    (let ((object (allocate-resource
                   client
                   (resolve-interface "wp_content_type_v1")
                   :version (resource-version manager)
                   :class 'wp-content-type-v1
                   :destroy-function #'destroy-content-type)))
      (setf (wp-content-type-v1-manager object) manager
            (wp-content-type-v1-surface object) surface
            (surface-content-type-object surface) object)
      (log-message :debug "client ~D: content-type object ~D for wl_surface ~D"
                   (client-id client) (resource-id object) (resource-id surface))
      object)))

;;; ---------------------------------------------------------------------------
;;; The per-surface object
;;; ---------------------------------------------------------------------------

(defmethod wp-content-type-v1.set-content-type ((object wp-content-type-v1) value)
  "Record VALUE as OBJECT's pending content type and return NIL.

VALUE is the protocol's type enum: none, photo, video or game.  Anything outside
the enum is invalid_method.  The state becomes current at the associated
surface's next commit; a request on an object whose surface has died does nothing,
because the protocol makes the object inert."
  (let ((keyword (case value
                   (#.+wp-content-type-v1-type-none+ :none)
                   (#.+wp-content-type-v1-type-photo+ :photo)
                   (#.+wp-content-type-v1-type-video+ :video)
                   (#.+wp-content-type-v1-type-game+ :game)
                   (otherwise nil))))
    (unless keyword
      (protocol-error (resource-client object) (resource-id object)
                      +error-invalid-method+
                      "~D is not a wp_content_type_v1.type value" value))
    (let ((surface (wp-content-type-v1-surface object)))
      (when (and surface (not (resource-destroyed-p surface)))
        (setf (surface-pending-content-type surface) keyword
              (surface-content-type-pending-p surface) t))))
  nil)

(defmethod wp-content-type-v1.destroy ((object wp-content-type-v1))
  "Destroy OBJECT; its surface's content type reverts to :none at the next commit."
  (destroy-resource object))

(defun destroy-content-type (object)
  "OBJECT's id is gone: unlink it and schedule a revert to :none.

The current content type stays in force until wl_surface.commit, as the protocol
says.  A surface that has already gone has no state left to change."
  (let ((surface (wp-content-type-v1-surface object)))
    (when surface
      (when (eq object (surface-content-type-object surface))
        (setf (surface-content-type-object surface) nil))
      (unless (resource-destroyed-p surface)
        (setf (surface-pending-content-type surface) :none
              (surface-content-type-pending-p surface) t))
      (setf (wp-content-type-v1-surface object) nil)))
  (setf (wp-content-type-v1-manager object) nil)
  nil)

;;; ---------------------------------------------------------------------------
;;; Applying the content type at commit
;;; ---------------------------------------------------------------------------

(defmethod surface-content-type-commit ((surface surface))
  "Make SURFACE's pending content type current at commit."
  (when (surface-content-type-pending-p surface)
    (setf (surface-content-type surface)
          (surface-pending-content-type surface)
          (surface-pending-content-type surface) :none
          (surface-content-type-pending-p surface) nil))
  nil)

(defun forget-surface-content-type (surface)
  "SURFACE died: make its content-type object inert and clear its state.

The client still owns the object id and may destroy it later; a destroy then has
no surface state to change and only unlinks it.  Called from the surface teardown
hook.  Returns NIL."
  (let ((object (surface-content-type-object surface)))
    (when object
      (setf (surface-content-type-object surface) nil
            (wp-content-type-v1-surface object) nil)))
  (setf (surface-content-type surface) :none
        (surface-pending-content-type surface) :none
        (surface-content-type-pending-p surface) nil)
  nil)
