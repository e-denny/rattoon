;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Focus changes: the one place that makes the keyboard, the model and the screen agree.
;;;;
;;;; A Focus change is a requested focus (a Group and the Window it should show, or NIL
;;;; for an empty Group) or a reconciled focus (the framework's seat moved the keyboard
;;;; and rattoon follows).  In both, the model's Group focus and focused Output, the
;;;; seat's Keyboard focus, the Layout and the Decoration are brought into step in that
;;;; order.  The ordering lives here rather than at each caller because a focus change
;;;; is geometry to a scrolling strip (D247) and the Decoration is resolved from the
;;;; focus stack (D215, D226); a caller that re-stated the order could get one of them
;;;; wrong.  Raising a Window stays separate, because focus and stacking are different
;;;; answers (D45).
;;;;
;;;; The settle pass resolves Decoration, geometry and chrome together, so a requested
;;;; Focus change needs one pass for both.  A reconciled focus that is not a Window in a
;;;; Frame changes no model focus, so it calls the chrome-only branch, REFRESH-CHROME.

(in-package #:cl-user)

(in-package #:rattoon)

(defun settle-focus (group compositor &key layout-p)
  "Update the focused Output for GROUP and settle the screen on COMPOSITOR.

When GROUP names a Region, its Output becomes the focused one.  LAYOUT-P true runs
APPLY-LAYOUT, which also resolves the Decoration; NIL runs REFRESH-CHROME alone, for
a Keyboard focus that is not a Window in a Frame and so changed no model focus.  Returns
COMPOSITOR."
  (when compositor
    (when group
      (let ((region (workspace-region group)))
        (when region
          (setf (focused-output compositor)
                (or (region-output region) (focused-output compositor))))))
    (if layout-p
        (apply-layout compositor)
        (refresh-chrome compositor)))
  compositor)

(defun focus-change (group window &optional (compositor *compositor*))
  "Make GROUP's focus and WINDOW the one COMPOSITOR shows and listens to, and return it.

GROUP is the group the change belongs to, and WINDOW is a Window of it or NIL when the
group has none; NIL clears the Keyboard focus and still lays the group out.  A Window
that is not in GROUP is refused with NIL and changes nothing.  The Group's focus and
shown tab, the seated Keyboard focus and the focused Output move together, then the
Layout runs and the Decoration follows it (D215, D226, D247).  Raising a Window is not
part of a Focus change (D45).  Returns the focused Window, or NIL."
  (when (and compositor group)
    ;; A scrolling strip's overview pick and manual pan belong to the focused column;
    ;; when the keyboard moves to a different column the strip follows the normal rule
    ;; again so the new column's edge is revealed.  A tab switch inside the same column
    ;; keeps the pick or pan, because the column is the same place.
    (let* ((old-client (workspace-focused group))
           (old-frame (and old-client (workspace-frame-of group old-client)))
           (new-frame (and window (workspace-frame-of group window))))
      (unless (eq old-frame new-frame)
        (setf (workspace-layout-setting group :centered-frame) nil
              (workspace-layout-setting group :scroll-offset) nil)))
    (let ((focused (if window
                      (workspace-focus-window group window)
                      nil)))
      (unless (and window (null focused))
        (cf:focus-surface compositor (and focused (live-window-p focused) focused))
        (settle-focus group compositor :layout-p t)
        focused))))

(defun reconcile-focus (&optional (compositor *compositor*))
  "Bring COMPOSITOR's model and screen into agreement with the seat's Keyboard focus.

This is the inbound half of a Focus change: the framework's click-to-focus,
follow-the-mouse, activation and a right-mapped window move the Keyboard focus without
a rattoon command, so this reads the seat and follows it.  A Window in a Frame becomes
its Group's focused client, its Output becomes the focused Output, and the Layout and
Decoration follow; any other Surface leaves the model and focused Output alone and only
resolves the Decoration.  Returns the focused Window, or NIL when the Keyboard focus is
not a Window."
  (when compositor
    (let* ((seat (cf:compositor-seat compositor))
           (surface (and seat (srv:seat-keyboard-focus seat)))
           (frame (and surface (window-frame surface compositor)))
           (group (and frame (frame-workspace frame compositor)))
           (focused (and group (workspace-focus-window group surface))))
      (if focused
          (progn
            (settle-focus group compositor :layout-p t)
            focused)
          (progn
            (settle-focus nil compositor :layout-p nil)
            nil)))))
