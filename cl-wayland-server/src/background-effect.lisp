;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ext-background-effect version 1 on the server side:
;;;; ext_background_effect_manager_v1 and ext_background_effect_surface_v1.
;;;;
;;;; A client asks for blur behind part of one of its surfaces by naming a
;;;; surface-local region.  The region is double-buffered with the surface's
;;;; other state and takes effect at wl_surface.commit; a destroyed effect object
;;;; removes its region at the next commit, while the last committed region stays
;;;; in force until then.  The manager always exists; whether the compositor
;;;; advertises the blur capability, and whether it applies a region, is policy
;;;; (D317).

(in-package #:wayland.server)

(defconstant +background-effect-version+ 1
  "The only ext_background_effect_manager_v1 version there has been.")

(defconstant +background-effect-capability-blur+ 1
  "The capability bit meaning the compositor can apply blur behind a surface.")

;;; ---------------------------------------------------------------------------
;;; The global and capabilities
;;; ---------------------------------------------------------------------------

(defun add-background-effect-manager-global
    (display &key (version +background-effect-version+))
  "Register ext_background_effect_manager_v1 on DISPLAY and return the GLOBAL.

VERSION is the version advertised, which is 1.  Binding the global creates a
manager, links it to DISPLAY for capability updates, and immediately sends the
display's current capability bits.  The global is always offered; a compositor
that does not want client-requested blur advertises capability zero."
  (add-global display
              :interface "ext_background_effect_manager_v1"
              :version version
              :resource-class 'ext-background-effect-manager-v1
              :bind #'bind-background-effect-manager))

(defun bind-background-effect-manager (manager)
  "Attach MANAGER to its display, remember it, and send its initial capabilities."
  (let ((display (resource-display manager)))
    (setf (resource-destroy-function manager)
          #'destroy-background-effect-manager
          (display-background-effect-managers display)
          (append (display-background-effect-managers display) (list manager)))
    (ext-background-effect-manager-v1.capabilities
     manager (display-background-effect-capabilities display))
    (log-message :debug "client ~D: background-effect manager ~D bound"
                 (client-id (resource-client manager)) (resource-id manager)))
  manager)

(defun set-background-effect-capabilities (display capabilities)
  "Set DISPLAY's background-effect CAPABILITIES and tell every bound manager.

CAPABILITIES is a bitfield from ext_background_effect_manager_v1.capability.
When it differs from the value in force every live manager is sent a fresh
capabilities event, as the protocol asks when capabilities change.  Returns the
capabilities now in force."
  (let ((old (display-background-effect-capabilities display)))
    (unless (= old capabilities)
      (setf (display-background-effect-capabilities display) capabilities)
      (let ((live '()))
        (dolist (manager (display-background-effect-managers display))
          (if (resource-destroyed-p manager)
              (setf (ext-background-effect-manager-v1-objects manager) nil)
              (progn
                (push manager live)
                (ext-background-effect-manager-v1.capabilities manager capabilities))))
        (setf (display-background-effect-managers display) (nreverse live))))
    capabilities))

;;; ---------------------------------------------------------------------------
;;; The manager
;;; ---------------------------------------------------------------------------

(defmethod ext-background-effect-manager-v1.destroy
    ((manager ext-background-effect-manager-v1))
  "Destroy MANAGER; the effect objects it made stay alive, as the spec says.

Each object drops its pointer to the manager, because the manager's id is gone.
The blur regions its objects set stay in force until their own destruction or
their surface's commit removes them."
  (dolist (object (ext-background-effect-manager-v1-objects manager))
    (when (eq (ext-background-effect-surface-v1-manager object) manager)
      (setf (ext-background-effect-surface-v1-manager object) nil)))
  (setf (ext-background-effect-manager-v1-objects manager) nil)
  (destroy-resource manager))

(defun destroy-background-effect-manager (manager)
  "MANAGER's id is gone: unlink it from its display and its objects."
  (let ((display (resource-display manager)))
    (when display
      (setf (display-background-effect-managers display)
            (remove manager (display-background-effect-managers display)
                    :test #'eq))))
  (dolist (object (ext-background-effect-manager-v1-objects manager))
    (when (eq (ext-background-effect-surface-v1-manager object) manager)
      (setf (ext-background-effect-surface-v1-manager object) nil)))
  (setf (ext-background-effect-manager-v1-objects manager) nil)
  nil)

(defmethod ext-background-effect-manager-v1.get-background-effect
    ((manager ext-background-effect-manager-v1) surface)
  "Create an effect object for SURFACE and return it.

SURFACE must be a wl_surface from MANAGER's connection, and a surface may have
at most one live effect object: a second request raises the protocol's
background_effect_exists error.  The new object starts with an empty region and
changes nothing until the client sets one and the surface commits."
  (let ((client (resource-client manager)))
    (unless (and (typep surface 'surface)
                 (eq client (resource-client surface)))
      (protocol-error client (resource-id manager) +error-invalid-object+
                      "get_background_effect needs a wl_surface from this connection"))
    (let ((existing (surface-background-effect surface)))
      (when (and existing (not (resource-destroyed-p existing)))
        (protocol-error client (resource-id manager)
                        +ext-background-effect-manager-v1-error-background-effect-exists+
                        "wl_surface ~D already has background effect object ~D"
                        (resource-id surface) (resource-id existing))))
    (let ((object (allocate-resource
                   client
                   (resolve-interface "ext_background_effect_surface_v1")
                   :version (resource-version manager)
                   :class 'ext-background-effect-surface-v1
                   :destroy-function #'destroy-background-effect)))
      (setf (ext-background-effect-surface-v1-manager object) manager
            (ext-background-effect-surface-v1-surface object) surface
            (surface-background-effect surface) object)
      (setf (ext-background-effect-manager-v1-objects manager)
            (append (ext-background-effect-manager-v1-objects manager)
                    (list object)))
      (log-message :debug "client ~D: background-effect object ~D for wl_surface ~D"
                   (client-id client) (resource-id object) (resource-id surface))
      object)))

;;; ---------------------------------------------------------------------------
;;; The per-surface object
;;; ---------------------------------------------------------------------------

(defmethod ext-background-effect-surface-v1.set-blur-region
    ((object ext-background-effect-surface-v1) region)
  "Snapshot REGION as OBJECT's pending blur region, or clear it when NIL.

REGION is a wl_region from the object's client, or NIL to remove the effect; the
rectangle list is copied now because the client may destroy the region at once.
The state becomes current at the associated surface's next commit.  If the
surface is gone the protocol's surface_destroyed error is raised.  Returns NIL."
  (let ((surface (ext-background-effect-surface-v1-surface object))
        (client (resource-client object)))
    (unless (and surface (not (resource-destroyed-p surface)))
      (protocol-error client (resource-id object)
                      +ext-background-effect-surface-v1-error-surface-destroyed+
                      "this object's wl_surface no longer exists"))
    (when (and region
               (not (and (typep region 'region)
                         (eq client (resource-client region)))))
      (protocol-error client (resource-id object) +error-invalid-object+
                      "set_blur_region needs a wl_region from this connection"))
    (setf (surface-pending-background-effect-region surface)
          (and region (region-rectangles region))
          (surface-background-effect-region-pending-p surface) t)
    nil))

(defmethod ext-background-effect-surface-v1.destroy
    ((object ext-background-effect-surface-v1))
  "Destroy OBJECT; its surface's blur region is removed at the next commit."
  (destroy-resource object))

(defun destroy-background-effect (object)
  "OBJECT's id is gone: schedule removal of its region and unlink it.

The last committed region stays in force until wl_surface.commit, as the
protocol says; a pending clear is recorded so the next commit removes it.  A
surface that has already gone has no region left to change.  Returns NIL."
  (let ((surface (ext-background-effect-surface-v1-surface object)))
    (when surface
      (when (eq object (surface-background-effect surface))
        (setf (surface-background-effect surface) nil))
      (unless (resource-destroyed-p surface)
        (setf (surface-pending-background-effect-region surface) nil
              (surface-background-effect-region-pending-p surface) t))
      (setf (ext-background-effect-surface-v1-surface object) nil)))
  (let ((manager (ext-background-effect-surface-v1-manager object)))
    (when manager
      (setf (ext-background-effect-manager-v1-objects manager)
            (remove object (ext-background-effect-manager-v1-objects manager)
                    :test #'eq))
      (setf (ext-background-effect-surface-v1-manager object) nil)))
  nil)

;;; ---------------------------------------------------------------------------
;;; Applying the region at commit
;;; ---------------------------------------------------------------------------

(defmethod surface-background-effect-commit ((surface surface))
  "Make SURFACE's pending background blur region current at commit."
  (when (surface-background-effect-region-pending-p surface)
    (setf (surface-background-effect-region surface)
          (surface-pending-background-effect-region surface)
          (surface-pending-background-effect-region surface) nil
          (surface-background-effect-region-pending-p surface) nil))
  nil)

(defun forget-surface-background-effect (surface)
  "SURFACE died: make its effect object inert and clear its region state.

The client still owns the object id and may destroy it later; a destroy then has
no surface state to change and only unlinks it.  Called from the surface
teardown hook.  Returns NIL."
  (let ((object (surface-background-effect surface)))
    (when object
      (setf (surface-background-effect surface) nil
            (ext-background-effect-surface-v1-surface object) nil)))
  (setf (surface-background-effect-region surface) nil
        (surface-pending-background-effect-region surface) nil
        (surface-background-effect-region-pending-p surface) nil)
  nil)
