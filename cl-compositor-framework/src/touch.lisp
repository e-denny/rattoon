;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Touch input in the framework: virtual injection and the translation from
;;;; libinput's touch events to the seat's wl_touch seam.
;;;;
;;;; The server owns the wl_touch state machine: per-point implicit grabs, the
;;;; serial on down/up, per-object frame flags and cancel.  This file is the
;;;; policy seam above it.  A test or a backend injects a touch point at layout
;;;; coordinates through INJECT-TOUCH-*; a real device arrives through
;;;; HANDLE-TOUCH-INPUT, which hit-tests the down coordinate exactly as the
;;;; pointer path does and turns the granted surface and surface-local position
;;;; into wl_touch events.
;;;;
;;;; A touch point keeps the surface its down event named for its whole life:
;;;; the seat stores that implicit grab, and motion/up are converted relative to
;;;; the same surface's scene transform instead of being hit-tested again.  The
;;;; pointer's cursor node is never moved by touch.

(in-package #:cf.compositor)

;;; ---------------------------------------------------------------------------
;;; Hit testing and surface-local conversion
;;; ---------------------------------------------------------------------------

(defun touch-target-at (compositor x y)
  "The surface a touch at output-space (X, Y) grabs, and its local coordinates.

While the session is locked only the lock surface (if any) can be touched, the
same rule UPDATE-POINTER applies: a hidden window is still in the scene tree and
must not receive touch through the lock.  Otherwise this is SCENE-HIT-TEST, one
layer deep, returning only buffer nodes because a background rectangle is not a
window.  Returns three values or NIL when nothing takes the point."
  (if (compositor-locked-p compositor)
      (let ((lock-surface (lock-pointer-surface compositor x y)))
        (when lock-surface
          (multiple-value-bind (local-x local-y)
              (surface-point-for-output lock-surface x y)
            (values lock-surface local-x local-y))))
      (multiple-value-bind (node local-x local-y)
          (scene:scene-hit-test (compositor-scene compositor) x y)
        (when (and node (typep node 'scene:buffer-node))
          (values (scene:buffer-node-surface node) local-x local-y)))))

;;; ---------------------------------------------------------------------------
;;; Virtual touch injection
;;;
;;; Coordinates are in the compositor's layout space, like the pointer
;;; injectors, so a test names where on the desktop a finger landed rather than
;;; pre-computing one surface's coordinates.
;;; ---------------------------------------------------------------------------

(defun inject-touch-down (compositor id x y &key time)
  "Start touch point ID at layout (X, Y) on the surface under it; return its serial.

ID is the wl_touch point id the device assigned and stays with the point until
up or cancel.  X and Y are output/layout coordinates.  The surface under the
point receives wl_touch.down with its surface-local coordinates, and its client
implicitly grabs ID for the whole sequence.  Returns the fresh serial, or NIL
when no surface takes the point or the point's surface client has no wl_touch
object."
  (note-input-activity compositor)
  (note-cursor-touch compositor)
  (multiple-value-bind (surface local-x local-y)
      (touch-target-at compositor x y)
    (when surface
      (srv:send-touch-down (compositor-seat compositor) surface id
                           local-x local-y :time time))))

(defun inject-touch-motion (compositor id x y &key time)
  "Move touch point ID to layout (X, Y) and return how many wl_touch objects heard it.

The point keeps the surface it went down on, so the coordinates are converted
to that surface's space even when the finger has moved outside its bounds."
  (note-input-activity compositor)
  (note-cursor-touch compositor)
  (let* ((seat (compositor-seat compositor))
         (point (srv:seat-touch-point seat id))
         (surface (and point (srv:touch-point-surface point))))
    (if (or (null point) (null surface) (srv:resource-destroyed-p surface))
        0
        (multiple-value-bind (local-x local-y)
            (surface-point-for-output surface x y)
          (srv:send-touch-motion seat id local-x local-y :time time)))))

(defun inject-touch-up (compositor id &key time)
  "End touch point ID and return its serial, or NIL when ID was not active."
  (note-input-activity compositor)
  (note-cursor-touch compositor)
  (srv:send-touch-up (compositor-seat compositor) id :time time))

(defun inject-touch-frame (compositor)
  "Send wl_touch.frame to every touch object owing one; return how many heard it."
  (srv:send-touch-frame (compositor-seat compositor)))

(defun inject-touch-cancel (compositor)
  "Cancel every active touch sequence and return how many touch objects heard it."
  (srv:send-touch-cancel (compositor-seat compositor)))

;;; ---------------------------------------------------------------------------
;;; libinput touch events into the same seam
;;; ---------------------------------------------------------------------------

(defun handle-touch-input (compositor kind payload)
  "Feed one libinput touch KIND and PAYLOAD to COMPOSITOR; return NIL.

KIND is :TOUCH-DOWN, :TOUCH-MOTION, :TOUCH-UP, :TOUCH-FRAME or :TOUCH-CANCEL,
the sink kinds CF.BACKEND.LIBINPUT's decoder uses.  PAYLOAD carries :TIME and,
for the point events, :ID and (for down/motion) :X and :Y in output pixels.

PAYLOAD may carry :DEVICE, the libinput device description.  When its effective
settings disable touch input every event for that device is dropped, and a
:MAP-TO-OUTPUT name projects the driver coordinates into that output's layout
rectangle before the seat hit-tests them (D334)."
  (let* ((device (getf payload :device))
         (settings (device-effective-settings compositor device))
         (id (getf payload :id))
         (x (getf payload :x))
         (y (getf payload :y))
         (time (getf payload :time)))
    (unless (cf:device-disabled-p settings)
      (case kind
        (:touch-down
         (multiple-value-bind (mx my)
             (touch-device-layout-point compositor device x y)
           (inject-touch-down compositor id mx my :time time)))
        (:touch-motion
         (multiple-value-bind (mx my)
             (touch-device-layout-point compositor device x y)
           (inject-touch-motion compositor id mx my :time time)))
        (:touch-up (inject-touch-up compositor id :time time))
        (:touch-frame (inject-touch-frame compositor))
        (:touch-cancel (inject-touch-cancel compositor))
        (t nil)))
    nil))
