;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; device-map.lisp: tablet and touch coordinates in the layout, and how a
;;;; configuration confines a device to an output or the focused window (D334).
;;;;
;;;; libinput reports tablet and touch coordinates in the driver's output space --
;;;; the primary output's size, which is what the driver was created with.  The
;;;; scene is one tree in layout space, so a tablet mapped to a second output or to
;;;; the focused window needs its normalized position projected into that rectangle
;;;; before a client sees it.  The projection is pure arithmetic kept here, leaving
;;;; the device description and the effective settings plist as the only inputs.

(in-package #:cl-user)

(in-package #:cf.compositor)

;;; ---------------------------------------------------------------------------
;;; Output and window rectangles
;;; ---------------------------------------------------------------------------

(defun device-effective-settings (compositor device-info)
  "The effective pointer/tablet/touch settings for DEVICE-INFO on COMPOSITOR.

NIL DEVICE-INFO (a synthetic event with no device) resolves to the empty plist, so an
injected device with no description is never accidentally disabled or confined."
  (if (and device-info (compositor-pointer-settings compositor))
      (cf:effective-device-settings device-info (compositor-pointer-settings compositor))
      '()))

(defun device-output-rect (compositor name)
  "The layout rectangle (X Y WIDTH HEIGHT) of COMPOSITOR's output called NAME, or NIL.

Output names match case-insensitively, like the configuration's own output lookups, so
\"DP-1\" and \"dp-1\" name the same connector (D334)."
  (let ((output (find name (compositor-outputs compositor)
                      :key #'output-name :test #'string-equal)))
    (when output
      (list (output-x output) (output-y output)
            (output-width output) (output-height output)))))

(defun focused-output-rect (compositor)
  "The layout rectangle of the output holding keyboard focus on COMPOSITOR, or the primary.

The focused surface's output is where keyboard focus is; with no focused surface the
first enabled output answers, falling back to the primary output the way OUTPUT-AT
does."
  (let* ((seat (compositor-seat compositor))
         (surface (and seat (srv:seat-keyboard-focus seat)))
         (output (if surface
                     (surface-output-of compositor surface)
                     (or (find-if #'output-enabled-p (compositor-outputs compositor))
                         (compositor-primary-output compositor)))))
    (when output
      (list (output-x output) (output-y output)
            (output-width output) (output-height output)))))

(defun focused-window-rect (compositor)
  "The layout rectangle of the keyboard-focused window on COMPOSITOR, or NIL.

A focused surface with no scene node yet has no rectangle to map onto; the answer is NIL
and the tablet keeps its ordinary coordinates until the window is drawn."
  (let* ((seat (compositor-seat compositor))
         (surface (and seat (srv:seat-keyboard-focus seat)))
         (node (and surface (surface-scene-node surface))))
    (when node
      (let ((width (scene:node-width node))
            (height (scene:node-height node)))
        (when (and (plusp width) (plusp height))
          (list (scene:node-x node) (scene:node-y node) width height))))))

(defun map-device-coordinate (compositor x y rect)
  "Project (X, Y) from COMPOSITOR's output space into RECT, returning two values.

X and Y are in the driver's space, 0..COMPOSITOR-WIDTH and 0..COMPOSITOR-HEIGHT, which
is the primary output's logical size.  RECT is (X Y WIDTH HEIGHT) in layout space.  A
foreign protocol coordinate is proportional to the primary output, so the same
fraction of RECT is where the device's point lands on the mapped output or window."
  (destructuring-bind (rx ry rw rh) rect
    (let* ((source-width (max 1 (compositor-width compositor)))
           (source-height (max 1 (compositor-height compositor))))
      (values (+ rx (* (/ x source-width) rw))
              (+ ry (* (/ y source-height) rh))))))

(defun touch-target-rect (compositor settings)
  "The layout rectangle a touch device under SETTINGS is mapped to, or NIL.

Only :MAP-TO-OUTPUT exists for touch: a touchscreen confined to a named output.  A
name that matches no current output leaves the touch unnapped rather than dropping it."
  (let ((name (getf settings :map-to-output)))
    (and (stringp name) (plusp (length name))
         (device-output-rect compositor name))))

(defun tablet-target-rect (compositor settings)
  "The layout rectangle a tablet under SETTINGS is mapped to, or NIL.

Umbriel's precedence is focused window, then focused output, then a named output.  A
mode whose target does not exist falls through to the next mode rather than leaving the
tablet unmapped, so a rule that follows the focused window still works on a desktop
with no window focused (D334)."
  (cond
    ((and (getf settings :map-to-focused-window)
          (focused-window-rect compositor)))
    ((and (getf settings :map-to-focused-output)
          (focused-output-rect compositor)))
    ((and (getf settings :map-to-output)
          (device-output-rect compositor (getf settings :map-to-output))))
    (t nil)))

(defun touch-device-layout-point (compositor device-info x y)
  "The layout (X, Y) a touch at driver-space (X, Y) reaches under COMPOSITOR's policy.

When the device's effective settings name an output, the point is projected into that
output's rectangle; with no map-to-output the coordinates pass through unchanged."
  (let* ((settings (device-effective-settings compositor device-info))
         (rect (touch-target-rect compositor settings)))
    (if rect
        (multiple-value-bind (mx my) (map-device-coordinate compositor x y rect)
          (values mx my))
        (values x y))))

(defun tablet-device-layout-point (compositor device-info surface x y)
  "The surface-local (X, Y) a tablet at driver-space (X, Y) reaches on SURFACE.

The configured map is projected into its target rectangle in layout space, then into
SURFACE's own coordinates, because tablet-v2 motion is surface-local.  With no target
rectangle the existing coordinates pass through unchanged, preserving the framework's
behaviour for an unmapped tablet."
  (let* ((settings (device-effective-settings compositor device-info))
         (rect (tablet-target-rect compositor settings)))
    (if (and rect surface)
        (multiple-value-bind (lx ly) (map-device-coordinate compositor x y rect)
          (surface-point-for-output surface lx ly))
        (values x y))))

;;; ---------------------------------------------------------------------------
;;; Surface-local conversion
;;; ---------------------------------------------------------------------------

(defun surface-point-for-output (surface x y)
  "Convert output-space (X, Y) into SURFACE's own coordinates; two values.

SURFACE's scene node carries the transform; a surface with no node yet answers
the output coordinates unchanged, which lets a caller fail quietly on a surface
that has already gone away."
  (let ((node (and surface (surface-scene-node surface))))
    (if (null node)
        (values x y)
        (multiple-value-bind (origin-x origin-y scale-x scale-y)
            (node-scene-transform node)
          (values (if (plusp scale-x) (/ (- x origin-x) scale-x) (- x origin-x))
                  (if (plusp scale-y) (/ (- y origin-y) scale-y) (- y origin-y)))))))
