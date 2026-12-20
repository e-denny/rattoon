;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The framework's half of wlr-output-management-unstable-v1.
;;;;
;;;; The server module owns the protocol objects, serials, validation and
;;;; configuration lifecycle.  This file answers its three questions for every
;;;; headless-compositor output -- which heads exist, what each head looks like,
;;;; and how a validated configuration reaches the output model -- and calls the
;;;; notification hook whenever a framework setter changes an output.
;;;;
;;;; A head's mode is derived from the output's layout size and scale: its
;;;; hardware size is layout times scale rounded, and its refresh is the
;;;; output's recorded refresh (60 Hz by default).  Applying a mode converts the
;;;; requested hardware size back into layout coordinates at the new scale, so a
;;;; 3840x2160 mode at scale 3/2 is the 2560x1440 desktop a configuration asks
;;;; for.  Basic limits are stated in OUTPUT-MANAGEMENT.LISP.

(in-package #:cf.backend.headless)

(defun output-management-mode-value (output)
  "The mode plist describing OUTPUT's current mode, ready for the protocol layer."
  (let* ((scale (max 1 (output-scale output)))
         (width (max 1 (round (* (output-width output) scale))))
         (height (max 1 (round (* (output-height output) scale))))
         (refresh (output-refresh output)))
    (list :width width :height height
          :refresh (and (integerp refresh) (plusp refresh) refresh)
          :preferred-p t)))

(defmethod srv:output-management-heads ((compositor headless-compositor))
  "The framework's outputs are the heads in draw order."
  (copy-list (compositor-outputs compositor)))

(defmethod srv:output-management-head-info ((compositor headless-compositor) output)
  "The current output-management description of OUTPUT, or NIL when it is gone."
  (when (find output (compositor-outputs compositor) :test #'eq)
    (let ((enabled (output-enabled-p output))
          (mode (output-management-mode-value output)))
      (append
       (list :name (output-name output)
             :description (output-description output)
             :enabled-p enabled
             :modes (list mode)
             :position-x (output-x output)
             :position-y (output-y output)
             :transform (output-transform output)
             :scale (output-scale output)
             :adaptive-sync-p (output-adaptive-sync-p output))
       (when (and (plusp (output-physical-width output))
                  (plusp (output-physical-height output)))
         (list :physical-width (output-physical-width output)
               :physical-height (output-physical-height output)))
       (when enabled
         (list :current-mode mode))))))

(defun output-management-change-valid-p (change outputs)
  "True when CHANGE names an output in OUTPUTS and its values are usable."
  (let ((output (getf change :head))
        (mode (getf change :mode))
        (scale (getf change :scale))
        (transform (getf change :transform)))
    (and (find output outputs :test #'eq)
         (or (null scale) (and (realp scale) (plusp scale)))
         (or (null mode)
             (and (integerp (getf mode :width))
                  (integerp (getf mode :height))
                  (plusp (getf mode :width))
                  (plusp (getf mode :height))
                  (let ((refresh (getf mode :refresh)))
                    (or (null refresh) (and (integerp refresh) (>= refresh 0))))))
         (or (null transform) (<= 0 transform 7)))))

(defmethod srv:output-management-apply
    ((compositor headless-compositor) changes test-p)
  "Validate or apply CHANGES to the headless outputs; return true on success.

Every change is validated before anything is modified, so a failed apply leaves
the outputs as they were.  On apply, enabling/disabling, mode, scale, position,
transform and adaptive sync are written to the framework output; resize and
scale send their own wl_output events, and a position/transform/enable change
calls UPDATE-OUTPUT-EVENTS once.  Output-management notifications are suppressed
by the protocol layer around this call so the configuration's succeeded event
precedes the resulting head changes."
  (let ((outputs (compositor-outputs compositor)))
    (unless (every (lambda (change) (output-management-change-valid-p change outputs))
                   changes)
      (return-from srv:output-management-apply nil))
    (when test-p
      (return-from srv:output-management-apply t))
    (let ((needs-output-events nil))
      (dolist (change changes)
        (let* ((output (getf change :head))
               (current-scale (output-scale output))
               (new-scale (or (getf change :scale) current-scale)))
          (when (member :enabled-p change)
            (let ((enabled (not (null (getf change :enabled-p)))))
              (unless (eq enabled (output-enabled-p output))
                (setf (output-enabled-p output) enabled
                      needs-output-events t))))
          (cond
            ((getf change :mode)
             (let* ((mode (getf change :mode))
                    (width (max 1 (ceiling (/ (getf mode :width) new-scale))))
                    (height (max 1 (ceiling (/ (getf mode :height) new-scale)))))
               (when (/= new-scale current-scale)
                 (set-output-scale output new-scale))
               (when (or (/= width (output-width output))
                         (/= height (output-height output)))
                 (resize-output output width height))
               (setf (output-refresh output) (or (getf mode :refresh) 0))))
            ((/= new-scale current-scale)
             (set-output-scale output new-scale)))
          (when (getf change :position)
            (let ((position (getf change :position)))
              (setf (output-x output) (first position)
                    (output-y output) (second position)
                    needs-output-events t)))
          (when (member :transform change)
            (setf (output-transform output) (getf change :transform)
                  needs-output-events t))
          (when (member :adaptive-sync-p change)
            (set-output-adaptive-sync output (getf change :adaptive-sync-p)))))
      (when needs-output-events
        (update-output-events compositor))
      (setf (compositor-dirty-p compositor) t)
      (request-frame compositor)
      t)))
