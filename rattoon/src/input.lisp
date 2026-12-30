;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; input.lisp: session pointer behaviours (D337).
;;;;
;;;; Five configurable behaviours that sit beside the device and focus settings:
;;;; primary-selection paste (middle-click paste), whether applications may ask the
;;;; compositor to move their windows, what the other button does during a move drag,
;;;; a Mod+right double-click action, modifier-free resizing of tiled edges, and edge
;;;; scrolling while a drag is in flight.  The defaults preserve rattoon's previous
;;;; behaviour; Umbriel's different defaults are documented in the ADR.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Configuration
;;; ---------------------------------------------------------------------------

(defparameter +input-drag-edge-scroll-defaults+
  '(:enabled nil :trigger-zone 30 :delay-ms 100 :max-speed 1500.0d0)
  "The built-in drag edge scroll policy: off, so a session that configures nothing
keeps rattoon's previous scroll behaviour (D337).")

(defun input-window-drag-toggle-value (value)
  "VALUE normalised to :NONE, :FLOATING or :PINNED."
  (let ((keyword (pointer-keyword value)))
    (unless (member keyword '(:none :floating :pinned))
      (error ":window-drag-toggle must be :none, :floating or :pinned, not ~S" value))
    keyword))

(defun input-mod-right-double-click-value (value)
  "VALUE normalised to :NONE or :MAXIMIZE."
  (let ((keyword (pointer-keyword value)))
    (unless (member keyword '(:none :maximize))
      (error ":mod-right-double-click must be :none or :maximize, not ~S" value))
    keyword))

(defun input-drag-edge-scroll-value (value)
  "Normalise VALUE for :DRAG-EDGE-SCROLL into a plist of all four keys.

VALUE may be a boolean, meaning :ENABLED with the other defaults, or a plist with
:ENABLED, :TRIGGER-ZONE (1 to 1000 logical pixels), :DELAY-MS (0 to 10000) and
:MAX-SPEED (1.0 to 100000.0 logical pixels per second).  An omitted subkey keeps its
default; an unknown key is refused by name (D337)."
  (cond
    ((null value) (copy-list +input-drag-edge-scroll-defaults+))
    ((eq value t)
     (list :enabled t :trigger-zone 30 :delay-ms 100 :max-speed 1500.0d0))
    ((pointer-option-plist-p value)
     (let ((enabled nil)
           (trigger-zone 30)
           (delay-ms 100)
           (max-speed 1500.0d0))
       (loop for rest on value by #'cddr
             for key = (first rest)
             for argument = (second rest)
             do (case key
                  (:enabled (setf enabled (pointer-boolean argument)))
                  (:trigger-zone
                   (setf trigger-zone
                         (pointer-integer-range argument 1 1000 ":drag-edge-scroll :trigger-zone")))
                  (:delay-ms
                   (setf delay-ms
                         (pointer-integer-range argument 0 10000 ":drag-edge-scroll :delay-ms")))
                  (:max-speed
                   (unless (and (realp argument) (<= 1.0d0 argument 100000.0d0))
                     (error ":drag-edge-scroll :max-speed must be a number from 1.0 to 100000.0, not ~S"
                            argument))
                   (setf max-speed (coerce argument 'double-float)))
                  (t (error "unknown :drag-edge-scroll option ~S" key))))
       (list :enabled enabled :trigger-zone trigger-zone
             :delay-ms delay-ms :max-speed max-speed)))
    (t (error ":drag-edge-scroll must be a boolean or a plist, not ~S" value))))

(defun set-input (&rest options)
  "Set the session's input behaviours and return the plist now in force.

OPTIONS is the whole [input] policy section, mirroring Umbriel's top-level input keys:
:MIDDLE-CLICK-PASTE (default true, unlike Umbriel's false), :CLIENT-WINDOW-DRAG
(default true; NIL refuses an application's xdg_toplevel.move request),
:WINDOW-DRAG-TOGGLE (:NONE, :FLOATING or :PINNED; what the other button toggles during a
move drag), :MOD-RIGHT-DOUBLE-CLICK (:NONE or :MAXIMIZE), :TILED-EDGE-RESIZE (boolean,
default NIL), :DRAG-EDGE-SCROLL (boolean or a plist with :ENABLED, :TRIGGER-ZONE,
:DELAY-MS and :MAX-SPEED; default disabled) and :X11-INPUT-ALLOW (default NIL; true is
refused by name because rattoon has no EIS/X11 desktop input backend).  An omitted key
resets to its default because the call owns the section, and BEGIN-CONFIGURATION
resets it before a reload (D337).

    (set-input :middle-click-paste nil :client-window-drag nil
               :tiled-edge-resize t
               :drag-edge-scroll '(:enabled t :trigger-zone 30 :delay-ms 100 :max-speed 1500.0))"
  (let* ((compositor (config-compositor))
         (middle-click-paste t)
         (client-window-drag t)
         (window-drag-toggle :none)
         (mod-right-double-click :none)
         (tiled-edge-resize nil)
         (drag-edge-scroll (copy-list +input-drag-edge-scroll-defaults+))
         (unknown '()))
    (loop for (key value) on options by #'cddr
          do (case key
               (:middle-click-paste (setf middle-click-paste (pointer-boolean value)))
               (:client-window-drag (setf client-window-drag (pointer-boolean value)))
               (:window-drag-toggle
                (setf window-drag-toggle (input-window-drag-toggle-value value)))
               (:mod-right-double-click
                (setf mod-right-double-click (input-mod-right-double-click-value value)))
               (:tiled-edge-resize (setf tiled-edge-resize (pointer-boolean value)))
               (:drag-edge-scroll
                (setf drag-edge-scroll (input-drag-edge-scroll-value value)))
               (:x11-input-allow
                (when (pointer-boolean value)
                  (error ":x11-input-allow is not supported yet: rattoon has no EIS/X11 desktop input backend")))
               (otherwise (push key unknown))))
    (when unknown
      (error "unknown input option~P ~S; SET-INPUT takes :middle-click-paste, :client-window-drag, :window-drag-toggle, :mod-right-double-click, :tiled-edge-resize, :drag-edge-scroll and :x11-input-allow"
             (length unknown) (nreverse unknown)))
    (setf (compositor-middle-click-paste compositor) middle-click-paste
          (compositor-client-window-drag compositor) client-window-drag
          (compositor-window-drag-toggle compositor) window-drag-toggle
          (compositor-mod-right-double-click compositor) mod-right-double-click
          (compositor-tiled-edge-resize compositor) tiled-edge-resize
          (compositor-drag-edge-scroll compositor) drag-edge-scroll)
    (cf:set-primary-selection-enabled compositor middle-click-paste)
    (unless (getf drag-edge-scroll :enabled)
      (stop-drag-edge-scroll compositor))
    (list :middle-click-paste middle-click-paste
          :client-window-drag client-window-drag
          :window-drag-toggle window-drag-toggle
          :mod-right-double-click mod-right-double-click
          :tiled-edge-resize tiled-edge-resize
          :drag-edge-scroll drag-edge-scroll
          :x11-input-allow nil)))

(defun reset-input-policy (compositor)
  "Return COMPOSITOR's input policy to the built-in defaults on reload.

Primary-selection paste is offered again, the drag edge scroll timer is stopped, and
the double-click and swallowed-button state is forgotten (D337)."
  (stop-drag-edge-scroll compositor)
  (setf (compositor-middle-click-paste compositor) t
        (compositor-client-window-drag compositor) t
        (compositor-window-drag-toggle compositor) :none
        (compositor-mod-right-double-click compositor) :none
        (compositor-tiled-edge-resize compositor) nil
        (compositor-drag-edge-scroll compositor)
        (copy-list +input-drag-edge-scroll-defaults+)
        (compositor-swallowed-pointer-buttons compositor) nil
        (compositor-last-mod-right-click compositor) nil
        (compositor-last-tiled-edge-click compositor) nil)
  (cf:set-primary-selection-enabled compositor t)
  compositor)

;;; ---------------------------------------------------------------------------
;;; Drag edge scrolling
;;; ---------------------------------------------------------------------------

(defparameter +drag-edge-scroll-tick+ 0.016d0
  "How often an active edge scroll advances the strip, in seconds (about 60 Hz).")

(defun drag-edge-scroll-active-drag-p (compositor)
  "True when a pointer grab or a client data drag is in flight on COMPOSITOR."
  (let ((seat (cf:compositor-seat compositor)))
    (or (cf:compositor-grab compositor)
        (and seat (srv:data-drag-active-p seat)))))

(defun drag-edge-scroll-group (compositor)
  "The scrolling group and its layout under COMPOSITOR's pointer, or NIL and NIL.

The output and region are the ones containing the pointer, so a drag on a split screen
scrolls the strip it is actually over.  Returns GROUP and LAYOUT."
  (let* ((x (cf:compositor-cursor-x compositor))
         (y (cf:compositor-cursor-y compositor))
         (output (find-if (lambda (candidate)
                            (and (output-enabled-p candidate)
                                 (<= (output-x candidate) x)
                                 (< x (+ (output-x candidate)
                                         (output-width candidate)))
                                 (<= (output-y candidate) y)
                                 (< y (+ (output-y candidate)
                                         (output-height candidate)))))
                          (compositor-outputs compositor)))
         (region (and output (output-primary-region output)))
         (group (and region (region-selection region)))
         (layout (and group (workspace-effective-layout group))))
    (values (and (typep layout 'scrolling) group)
            (and (typep layout 'scrolling) layout))))

(defun drag-edge-scroll-region (group)
  "The region rectangle a drag edge scroll for GROUP measures its edges against."
  (let ((region (workspace-region group)))
    (and region (list (region-x region) (region-y region)
                      (region-width region) (region-height region)))))

(defun drag-edge-scroll-speed (compositor region)
  "The signed edge scroll speed for COMPOSITOR's pointer inside REGION, or 0.

Positive means the strip scrolls right/forward (pointer in the right trigger zone),
negative left/backward; the speed ramps linearly from zero at the inner edge of the
zone to MAX-SPEED at the output edge (D337)."
  (let* ((settings (compositor-drag-edge-scroll compositor))
         (trigger (min (getf settings :trigger-zone)
                       (max 1 (floor (third region) 2))))
         (max-speed (getf settings :max-speed))
         (x (cf:compositor-cursor-x compositor))
         (origin (first region))
         (extent (third region)))
    (cond
      ((< x (+ origin trigger))
       (- (* max-speed (/ (- (+ origin trigger) x) trigger))))
      ((> x (- (+ origin extent) trigger))
       (* max-speed (/ (- x (- (+ origin extent) trigger)) trigger)))
      (t 0d0))))

(defun scrolling-strip-offset-bounds (layout group)
  "The current offset and largest offset of GROUP's scrolling strip, as two values."
  (let* ((columns (scrolling-columns (workspace-frames group)))
         (gap (layout-gap layout))
         (count (length columns))
         (width (region-width (workspace-region group)))
         (widths (mapcar (lambda (column)
                           (scrolling-column-size layout group column width count))
                         columns))
         (focus (scrolling-focus-column group columns))
         (offset (scrolling-effective-offset layout group widths focus gap width))
         (maximum (max 0 (- (scrolling-strip-width widths gap) width))))
    (values offset maximum)))

(defun stop-drag-edge-scroll (compositor)
  "Cancel COMPOSITOR's drag edge scroll timer and state and return COMPOSITOR."
  (let ((timer (compositor-drag-edge-scroll-timer compositor)))
    (when timer
      (let ((display (cf:compositor-display compositor)))
        (when display
          (reactor:cancel-timer (srv:display-reactor display) timer)))
      (setf (compositor-drag-edge-scroll-timer compositor) nil)))
  (setf (compositor-drag-edge-scroll-state compositor) nil)
  compositor)

(defun arm-drag-edge-scroll-timer (compositor delay)
  "Arrange the next DRAG-EDGE-SCROLL-TICK after DELAY seconds."
  (let ((timer (compositor-drag-edge-scroll-timer compositor)))
    (when timer
      (reactor:cancel-timer (srv:display-reactor (cf:compositor-display compositor)) timer))
    (setf (compositor-drag-edge-scroll-timer compositor)
          (reactor:add-timer (srv:display-reactor (cf:compositor-display compositor))
                             (max 0.001d0 delay)
                             (lambda (timer)
                               (declare (ignore timer))
                               (setf (compositor-drag-edge-scroll-timer compositor) nil)
                               (drag-edge-scroll-tick compositor)))))
  compositor)

(defun note-drag-edge-scroll-motion (compositor)
  "Recompute COMPOSITOR's drag edge scroll target after pointer motion.

Called from the motion hook and from grab motion hooks.  A drag outside every edge
zone, with the feature off, or over a layout that does not scroll stops any pending
scroll; moving into a zone starts the delay once and keeps the existing timer while the
drag stays in the same zone and direction (D337)."
  (let ((settings (compositor-drag-edge-scroll compositor)))
    (if (or (not (getf settings :enabled))
            (cf:compositor-locked-p compositor)
            (not (drag-edge-scroll-active-drag-p compositor)))
        (stop-drag-edge-scroll compositor)
        (multiple-value-bind (group layout) (drag-edge-scroll-group compositor)
          (let ((region (and group (drag-edge-scroll-region group))))
            (if (null group)
                (stop-drag-edge-scroll compositor)
                (let ((speed (drag-edge-scroll-speed compositor region)))
                  (if (zerop speed)
                      (stop-drag-edge-scroll compositor)
                      (let* ((direction (if (plusp speed) :right :left))
                             (state (compositor-drag-edge-scroll-state compositor))
                             (timer (compositor-drag-edge-scroll-timer compositor))
                             (now (ffi:monotonic-seconds)))
                        (if (and state timer
                                 (eq (getf state :group) group)
                                 (eq (getf state :direction) direction))
                            (progn
                              (setf (getf state :speed) speed
                                    (getf state :region) region)
                              (setf (compositor-drag-edge-scroll-state compositor) state))
                            (progn
                              (stop-drag-edge-scroll compositor)
                              (setf (compositor-drag-edge-scroll-state compositor)
                                    (list :group group :layout layout :region region
                                          :direction direction :speed speed
                                          :delay-until (+ now (/ (getf settings :delay-ms) 1000.0d0))
                                          :last-time nil))
                              (arm-drag-edge-scroll-timer
                               compositor
                               (/ (getf settings :delay-ms) 1000.0d0)))))))))))
  compositor))

(defun drag-edge-scroll-step (compositor elapsed)
  "Advance COMPOSITOR's edge scroll by ELAPSED seconds and return true when moved.

This is the arithmetic a timer tick performs, kept separate from the clock so a test
can step it deterministically.  The pointer's zone speed is re-evaluated, the strip's
:SCROLL-OFFSET is advanced and clamped to the strip, the screen is laid out, and a data
drag retargets the newly revealed surface under the stationary pointer (D337)."
  (let* ((state (compositor-drag-edge-scroll-state compositor))
         (group (getf state :group))
         (layout (getf state :layout))
         (region (getf state :region)))
    (when (and state group layout
               (drag-edge-scroll-active-drag-p compositor)
               (getf (compositor-drag-edge-scroll compositor) :enabled))
      (let ((speed (drag-edge-scroll-speed compositor region)))
        (unless (zerop speed)
          (multiple-value-bind (offset maximum)
              (scrolling-strip-offset-bounds layout group)
            (let* ((direction (if (plusp speed) 1 -1))
                   (next (max 0 (min maximum
                                     (+ offset (* direction (abs speed) elapsed))))))
              (setf (workspace-layout-setting group :scroll-offset) next)
              (let ((*animate-layout-changes* nil))
                (apply-layout compositor))
              (let ((seat (cf:compositor-seat compositor)))
                (when (and seat (srv:data-drag-active-p seat))
                  (multiple-value-bind (surface x y) (cf:surface-under-cursor compositor)
                    (srv:update-data-drag seat surface x y))))
              (not (= next offset)))))))))

(defun drag-edge-scroll-tick (compositor &optional (now (ffi:monotonic-seconds)))
  "The drag edge scroll timer fired: step the strip and arm the next tick.

Before the delay has elapsed the timer is re-armed for the remaining time; the first
tick after the delay records the clock and arms the repeating tick; later ticks advance
by the elapsed monotonic time and stop when the strip reaches its limit or the drag ends
(D337)."
  (let ((state (compositor-drag-edge-scroll-state compositor)))
    (when (and state (drag-edge-scroll-active-drag-p compositor))
      (cond
        ((< now (getf state :delay-until))
         (arm-drag-edge-scroll-timer
          compositor (- (getf state :delay-until) now)))
        ((null (getf state :last-time))
         (setf (getf state :last-time) now)
         (setf (compositor-drag-edge-scroll-state compositor) state)
         (arm-drag-edge-scroll-timer compositor +drag-edge-scroll-tick+))
        (t
         (let ((elapsed (max 0d0 (min 0.1d0 (- now (getf state :last-time))))))
           (setf (getf state :last-time) now)
           (setf (compositor-drag-edge-scroll-state compositor) state)
           (cond
             ((not (plusp elapsed))
              (arm-drag-edge-scroll-timer compositor +drag-edge-scroll-tick+))
             ((drag-edge-scroll-step compositor elapsed)
              (arm-drag-edge-scroll-timer compositor +drag-edge-scroll-tick+))
             (t
              (stop-drag-edge-scroll compositor))))))))
  compositor)

;;; ---------------------------------------------------------------------------
;;; Grab hooks
;;; ---------------------------------------------------------------------------

(defmethod cf.grab:grab-motion :after ((grab cf.grab:grab) x y)
  "A pointer grab moving on a rattoon compositor may start or stop edge scrolling."
  (declare (ignore x y))
  (let ((compositor (cf.grab:grab-owner grab)))
    (when (typep compositor 'rattoon-compositor)
      (note-drag-edge-scroll-motion compositor))))

(defmethod cf.grab:grab-ended :after ((grab cf.grab:grab) reason)
  "A grab ending on a rattoon compositor stops any drag edge scroll timer."
  (declare (ignore reason))
  (let ((compositor (cf.grab:grab-owner grab)))
    (when (typep compositor 'rattoon-compositor)
      (stop-drag-edge-scroll compositor))
    nil))
