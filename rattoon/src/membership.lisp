;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Window membership: the one lookup for where a window is.
;;;;
;;;; A window's place is its (Region, Group, Frame) slots in the model: tiled or
;;;; floating frames, the Group that minimized it, and whether it is on the
;;;; compositor's scratchpad.  The single-display rule stays in the model (D145):
;;;; ASSIGN-CLIENT is the one thing that changes a membership, and this module
;;;; answers questions over the data rather than keeping a second index beside it.
;;;; Every location query -- the frame, group, region and slot questions, the
;;;; frame that floats over the tiles, the minimized search and the scratchpad
;;;; membership -- is answered here, so a new location or filter is learned in
;;;; one place.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Traversal
;;; ---------------------------------------------------------------------------

(defun map-compositor-regions (function &optional (compositor *compositor*))
  "Call FUNCTION on every leaf region of COMPOSITOR, in output order."
  (when compositor
    (dolist (region (screens compositor))
      (funcall function region)))
  nil)

(defun map-compositor-groups (function &optional (compositor *compositor*))
  "Call FUNCTION with each REGION and GROUP of COMPOSITOR, in display order."
  (map-compositor-regions
   (lambda (region)
     (dolist (group (coerce (region-groups region) 'list))
       (funcall function region group)))
   compositor)
  nil)

(defun group-frames (group)
  "Every Frame of GROUP: the tiled ones in layout order, then the floating ones."
  (append (container-frames (workspace-frames group))
          (workspace-floating-frames group)))

(defun group-maximized-frame (group)
  "The Frame of GROUP that is maximized, or NIL when none is."
  (find-if #'frame-maximized-p (group-frames group)))

;;; ---------------------------------------------------------------------------
;;; Shown frames
;;; ---------------------------------------------------------------------------

(defun shown-frames (&optional (compositor *compositor*))
  "Every Shown frame of COMPOSITOR with its Layout rectangle, in screen order.

Each entry is a plist (:FRAME FRAME :RECT (X Y WIDTH HEIGHT) :GROUP GROUP :REGION
REGION :VISIBLE BOOLEAN).  The list covers every Frame of each leaf Region's selected
Group, in output, region and frame order: groups that are not selected are not Shown
frames, and a group with no Frame contributes nothing.  RECT is the Layout rectangle
WORKSPACE-FRAME-RECTS reports, the one placement and hit testing share.  VISIBLE is
NIL when another maximized Frame in the same Group hides this one; the Frame is still
listed because the Screen settle places and configures it."
  (let ((frames '()))
    (when compositor
      (dolist (region (screens compositor))
        (let ((group (region-selection region)))
          (when group
            (let* ((fullscreen (workspace-fullscreen-frame group))
                   (maximized (and (null fullscreen)
                                   (group-maximized-frame group))))
              (dolist (rect (workspace-frame-rects group
                                                   (region-x region)
                                                   (region-y region)
                                                   (region-width region)
                                                   (region-height region)))
                (destructuring-bind (frame x y width height) rect
                  (push (list :frame frame
                              :rect (list x y width height)
                              :group group
                              :region region
                              :visible (if fullscreen
                                           (eq frame fullscreen)
                                           (or (null maximized)
                                               (eq frame maximized))))
                        frames))))))))
    (nreverse frames)))

;;; ---------------------------------------------------------------------------
;;; One window's memberships
;;; ---------------------------------------------------------------------------

(defun window-membership (window &optional (compositor *compositor*))
  "Where WINDOW is in COMPOSITOR: slots, floating slot and holding group.

The first value is every (REGION GROUP FRAME) slot WINDOW occupies, in output,
region and group order -- more than one in a :TAGS region, always in one region
under the single-display rule.  The second is the first slot whose Frame is
floating under WORKSPACE-FLOATING-FRAME-P, which includes a :FLOATING layout's
frames, or NIL; a rule that resizes a floating window finds it even when the
window also lives in a tiled tag.  The third is the first Group that holds the
window in a frame or in its minimized list, which is the group a minimize or
taskbar-activation question asks for."
  (let ((slots '())
        (floating nil)
        (holding-group nil))
    (when (and window compositor)
      (map-compositor-groups
       (lambda (region group)
         (let ((frame (workspace-frame-of group window)))
           (when frame
             (let ((slot (list region group frame)))
               (push slot slots)
               (when (and (null floating)
                          (workspace-floating-frame-p group frame))
                 (setf floating slot))
               (unless holding-group
                 (setf holding-group group)))))
         (when (and (null holding-group)
                    (member window (workspace-minimized group) :test #'eq))
           (setf holding-group group)))
       compositor))
    (values (nreverse slots) floating holding-group)))

;;; ---------------------------------------------------------------------------
;;; Location queries
;;; ---------------------------------------------------------------------------

(defun client-slots (&optional client (compositor *compositor*))
  "Every (REGION GROUP FRAME) CLIENT is a member of, across every region.

A client may appear in several groups of one region -- that is what a :TAGS region is
for -- but every slot it has is in the same region, which is the invariant the move
operations keep."
  (window-membership client compositor))

(defun client-region (&optional client (compositor *compositor*))
  "The region CLIENT's memberships all live in, or NIL when it is not placed."
  (first (first (window-membership client compositor))))

(defun client-displayed-p (&optional client (compositor *compositor*))
  "True when CLIENT is the tab of a frame in a selected group of its region.

A :TAGS client has several slots and exactly one of them can be the displayed one, so
the question is whether any slot is in its region's selection with the client shown --
not whether the first one is."
  (some (lambda (slot)
          (and (region-selected-p (first slot) (second slot))
               (eq client (frame-shown-client (third slot)))))
        (client-slots client compositor)))

(defun window-frame (window &optional (compositor *compositor*))
  "The frame WINDOW is a member of in COMPOSITOR, or NIL.

A client belongs to one frame of one group of one region per output, so the first frame
that holds it is the answer; a client that is in no frame -- one being moved, or one
that has just mapped -- answers NIL."
  (third (first (window-membership window compositor))))

(defun frame-workspace (frame &optional (compositor *compositor*))
  "The group FRAME belongs to in COMPOSITOR, or NIL when it belongs to none.

A frame is a leaf of one group's tree or one of its floating frames, so the first group
that holds it is the answer."
  (when (and frame compositor)
    (block found
      (map-compositor-groups
       (lambda (region group)
         (declare (ignore region))
         (when (member frame (group-frames group) :test #'eq)
           (return-from found group)))
       compositor))))

(defun window-context (window &optional (compositor *compositor*))
  "The group, region and frame WINDOW occupies, as three values, or NIL.

A client is in one frame of one group of one region per output.  Three values rather
than one object because max and min need the frame for their question and the region
for the area, and a minimized client has a group but no frame."
  (let ((slot (first (window-membership window compositor))))
    (when slot
      (values (second slot) (first slot) (third slot)))))

(defun workspace-holding (window &optional (compositor *compositor*))
  "The group that holds WINDOW, in a frame or minimized, or NIL when none does.

The minimized list is searched too, because a minimized window is exactly the one a
taskbar activation has to find a home for."
  (nth-value 2 (window-membership window compositor)))

(defun window-floating-slot (window &optional (compositor *compositor*))
  "The (REGION GROUP FRAME) slot of WINDOW's first floating membership, or NIL.

This is the frame SIZE-FLOATING-WINDOW resizes, so a tagged window that is tiled in one
group and floating in another answers with the floating frame rather than the first
slot.  A frame floating under a :FLOATING layout counts, like one in the group's
floating list, and a maximized floating frame is still this slot because its rectangle
remains the state a size rule writes."
  (nth-value 1 (window-membership window compositor)))

(defun movable-floating-frame-p (group frame)
  "True when FRAME is a movable floating Frame of GROUP.

A Frame is movable floating when WORKSPACE-FLOATING-FRAME-P says it floats and it is
not maximized: a maximized Frame is drawn at its Group's area rather than at its own
rectangle, so its rectangle is not where its pixels are.  MOVABLE-FLOATING-SLOT-P and
the pointer hit tests share this one rule."
  (and group frame
       (workspace-floating-frame-p group frame)
       (not (frame-maximized-p frame))
       (not (frame-fullscreen-p frame))))

(defun movable-floating-slot-p (slot)
  "True when SLOT holds a floating frame a drag or nudge may move.

A maximized frame is drawn at its Group's area rather than at its own rectangle, so it
is a floating membership for a size rule but has nowhere to be dragged."
  (destructuring-bind (region group frame) slot
    (declare (ignore region))
    (movable-floating-frame-p group frame)))

(defun window-movable-floating-slot (window &optional (compositor *compositor*))
  "The (REGION GROUP FRAME) slot of WINDOW's first movable floating frame, or NIL.

This is the frame a drag or nudge moves: the first slot whose frame floats and is not
maximized.  WINDOW-FLOATING-SLOT answers the first floating slot including a maximized
one, which is the frame a size rule writes; both scan WINDOW-MEMBERSHIP's slot list and
differ only by the maximized filter."
  (find-if #'movable-floating-slot-p (window-membership window compositor)))

(defun tiled-window-p (client &optional (compositor *compositor*))
  "True when CLIENT is in a frame the arrangement owns rather than a movable floating one.

A client the model does not hold yet -- one being placed, or one that has mapped without
a frame -- is not tiled: the arrangement has not claimed its rectangle, so a gesture on
it is the framework's to make.  A maximized floating frame is arrangement-owned, and a
tagged client with a movable floating slot is not tiled; both answers are what a
client-requested move or resize in DRAG.LISP sees."
  (and client compositor
       (let ((slots (window-membership client compositor)))
         (and slots (notany #'movable-floating-slot-p slots)))))

;;; ---------------------------------------------------------------------------
;;; Every window, minimized window and scratchpad member
;;; ---------------------------------------------------------------------------

(defun compositor-windows (&optional (compositor *compositor*))
  "Every client placed in a frame of COMPOSITOR, once each, in traversal order.

Minimized and scratchpad windows are not in any frame, so a rule that reapplies to the
windows already on screen leaves them where they are."
  (let ((windows '()))
    (map-compositor-groups
     (lambda (region group)
       (declare (ignore region))
       (dolist (window (workspace-windows group))
         (pushnew window windows :test #'eq)))
     compositor)
    (nreverse windows)))

(defun minimized-window-entries (&optional (compositor *compositor*))
  "Every (GROUP WINDOW) on a minimized list of COMPOSITOR, in traversal order.

The entries are a fresh list, so a caller may restore a window and remove it from its
group while walking the snapshot."
  (let ((entries '()))
    (map-compositor-groups
     (lambda (region group)
       (declare (ignore region))
       (dolist (window (workspace-minimized group))
         (push (list group window) entries)))
     compositor)
    (nreverse entries)))

(defun scratchpad-window-p (window &optional (compositor *compositor*))
  "True when WINDOW is on COMPOSITOR's scratchpad list."
  (and window compositor
       (member window (compositor-scratchpad compositor) :test #'eq)
       t))

(defun prune-dead-scratchpad-windows (&optional (compositor *compositor*))
  "Drop dead surfaces from COMPOSITOR's scratchpad list; return true when any went."
  (when compositor
    (let ((alive (remove-if-not #'live-window-p (compositor-scratchpad compositor))))
      (unless (= (length alive) (length (compositor-scratchpad compositor)))
        (setf (compositor-scratchpad compositor) alive)
        t))))
