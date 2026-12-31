;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Window membership: the one lookup for where a window is.
;;;;
;;;; A window's place is its (Workspace, Frame) slots in the model: tiled or floating
;;;; frames, the Workspace that minimized it, and whether it is on the compositor's
;;;; scratchpad.  A client may be a member of several group workspaces at once, so the
;;;; single-display rule lives in the model: ASSIGN-CLIENT is the one thing that changes
;;;; a membership, and this module answers questions over the data rather than keeping a
;;;; second index beside it.  Every location query -- the frame, workspace and slot
;;;; questions, the frame that floats over the tiles, the minimized search and the
;;;; scratchpad membership -- is answered here, so a new location or filter is learned
;;;; in one place.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Traversal
;;; ---------------------------------------------------------------------------

(defun map-compositor-workspaces (function &optional (compositor *compositor*))
  "Call FUNCTION on every workspace of COMPOSITOR, in output order."
  (when compositor
    (dolist (output (compositor-outputs compositor))
      (dolist (workspace (coerce (output-workspaces output) 'list))
        (funcall function workspace))))
  nil)

(defun group-frames (workspace)
  "Every Frame of WORKSPACE: the tiled ones in layout order, then the floating ones."
  (append (container-frames (workspace-frames workspace))
          (workspace-floating-frames workspace)))

(defun group-maximized-frame (workspace)
  "The Frame of WORKSPACE that is maximized, or NIL when none is."
  (find-if #'frame-maximized-p (group-frames workspace)))

;;; ---------------------------------------------------------------------------
;;; Shown frames
;;; ---------------------------------------------------------------------------

(defun shown-frames (&optional (compositor *compositor*))
  "Every Shown frame of COMPOSITOR with its Layout rectangle, in screen order.

Each entry is a plist (:FRAME FRAME :RECT (X Y WIDTH HEIGHT) :GROUP WORKSPACE :VISIBLE
BOOLEAN).  The list covers every Frame of each output's selected Workspace, in output
and frame order: workspaces that are not selected are not Shown frames, and a workspace
with no Frame contributes nothing.  RECT is the Layout rectangle WORKSPACE-FRAME-RECTS
reports, the one placement and hit testing share.  VISIBLE is NIL when another maximized
Frame in the same Workspace hides this one; the Frame is still listed because the Screen
settle places and configures it."
  (let ((frames '()))
    (when compositor
      (dolist (output (compositor-outputs compositor))
        (let ((workspace (output-selection output)))
          (when workspace
            (let* ((fullscreen (workspace-fullscreen-frame workspace))
                   (maximized (and (null fullscreen)
                                   (group-maximized-frame workspace)))
                   (area (workspace-area workspace)))
              (dolist (rect (workspace-frame-rects workspace
                                                   (first area) (second area)
                                                   (third area) (fourth area)))
                (destructuring-bind (frame x y width height) rect
                  (push (list :frame frame
                              :rect (list x y width height)
                              :group workspace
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
  "Where WINDOW is in COMPOSITOR: slots, floating slot and holding workspace.

The first value is every (WORKSPACE FRAME) slot WINDOW occupies, in output and workspace
order -- more than one in a group workspace.  The second is the first slot whose Frame is
floating under WORKSPACE-FLOATING-FRAME-P, which includes a :FLOATING layout's frames, or
NIL; a rule that resizes a floating window finds it even when the window also lives in a
tiled tag.  The third is the first Workspace that holds the window in a frame or in its
minimized list, which is the workspace a minimize or taskbar-activation question asks
for."
  (let ((slots '())
        (floating nil)
        (holding-workspace nil))
    (when (and window compositor)
      (map-compositor-workspaces
       (lambda (workspace)
         (let ((frame (workspace-frame-of workspace window)))
           (when frame
             (let ((slot (list workspace frame)))
               (push slot slots)
               (when (and (null floating)
                          (workspace-floating-frame-p workspace frame))
                 (setf floating slot))
               (unless holding-workspace
                 (setf holding-workspace workspace)))))
         (when (and (null holding-workspace)
                    (member window (workspace-minimized workspace) :test #'eq))
           (setf holding-workspace workspace)))
       compositor))
    (values (nreverse slots) floating holding-workspace)))

;;; ---------------------------------------------------------------------------
;;; Location queries
;;; ---------------------------------------------------------------------------

(defun client-slots (&optional client (compositor *compositor*))
  "Every (WORKSPACE FRAME) CLIENT is a member of, across every output.

A client may appear in several group workspaces at once -- that is what a group
workspace is for -- and an output selects one workspace at a time, which is what keeps it
displayed at most once."
  (window-membership client compositor))

(defun client-held-workspaces (client &optional (compositor *compositor*))
  "Every workspace holding CLIENT in a frame or on its minimized list, in output order.

This is the membership set the output-ownership invariant constrains: a client may be
in several group workspaces of one output, and every one of them has to move together
when a workspace or output goes away."
  (let ((workspaces '()))
    (when (and client compositor)
      (map-compositor-workspaces
       (lambda (workspace)
         (when (or (workspace-frame-of workspace client)
                   (member client (workspace-minimized workspace) :test #'eq))
           (push workspace workspaces)))
       compositor))
    (nreverse workspaces)))

(defun client-workspace (&optional client (compositor *compositor*))
  "The workspace CLIENT's memberships all live in, or NIL when it is not placed."
  (first (first (window-membership client compositor))))

(defun client-displayed-p (&optional client (compositor *compositor*))
  "True when CLIENT is the tab of a frame in its output's selected workspace.

A client in several group workspaces has several slots and at most one of them can be
the displayed one, so the question is whether any slot is selected by its output with
the client shown -- not whether the first one is."
  (some (lambda (slot)
          (let ((workspace (first slot))
                (frame (second slot)))
            (and (output-selected-p (workspace-output workspace) workspace)
                 (eq client (frame-shown-client frame)))))
        (client-slots client compositor)))

(defun window-frame (window &optional (compositor *compositor*))
  "The frame WINDOW is a member of in COMPOSITOR, or NIL.

A client belongs to one frame of one workspace per output, so the first frame that holds
it is the answer; a client that is in no frame -- one being moved, or one that has just
mapped -- answers NIL."
  (second (first (window-membership window compositor))))

(defun frame-workspace (frame &optional (compositor *compositor*))
  "The workspace FRAME belongs to in COMPOSITOR, or NIL when it belongs to none.

A frame is a leaf of one workspace's tree or one of its floating frames, so the first
workspace that holds it is the answer."
  (when (and frame compositor)
    (block found
      (map-compositor-workspaces
       (lambda (workspace)
         (when (member frame (group-frames workspace) :test #'eq)
           (return-from found workspace)))
       compositor))))

(defun window-context (window &optional (compositor *compositor*))
  "The workspace and frame WINDOW occupies, as two values, or NIL.

A client is in one frame of one workspace per output.  Two values because max and min
need the frame for their question and the workspace for the area, and a minimized client
has a workspace but no frame."
  (let ((slot (first (window-membership window compositor))))
    (when slot
      (values (first slot) (second slot)))))

(defun workspace-holding (window &optional (compositor *compositor*))
  "The workspace that holds WINDOW, in a frame or minimized, or NIL when none does.

The minimized list is searched too, because a minimized window is exactly the one a
taskbar activation has to find a home for."
  (nth-value 2 (window-membership window compositor)))

(defun window-floating-slot (window &optional (compositor *compositor*))
  "The (WORKSPACE FRAME) slot of WINDOW's first floating membership, or NIL.

This is the frame SIZE-FLOATING-WINDOW resizes, so a client that is tiled in one workspace
and floating in another answers with the floating frame rather than the first slot.  A
frame floating under a :FLOATING layout counts, like one in the workspace's floating
list, and a maximized floating frame is still this slot because its rectangle remains the
state a size rule writes."
  (nth-value 1 (window-membership window compositor)))

(defun movable-floating-frame-p (group frame)
  "True when FRAME is a movable floating Frame of GROUP.

A Frame is movable floating when WORKSPACE-FLOATING-FRAME-P says it floats and it is
not maximized: a maximized Frame is drawn at its Workspace's area rather than at its own
rectangle, so its rectangle is not where its pixels are.  MOVABLE-FLOATING-SLOT-P and
the pointer hit tests share this one rule."
  (and group frame
       (workspace-floating-frame-p group frame)
       (not (frame-maximized-p frame))
       (not (frame-fullscreen-p frame))))

(defun movable-floating-slot-p (slot)
  "True when SLOT holds a floating frame a drag or nudge may move.

A maximized frame is drawn at its Workspace's area rather than at its own rectangle, so
it is a floating membership for a size rule but has nowhere to be dragged."
  (destructuring-bind (workspace frame) slot
    (movable-floating-frame-p workspace frame)))

(defun window-movable-floating-slot (window &optional (compositor *compositor*))
  "The (WORKSPACE FRAME) slot of WINDOW's first movable floating frame, or NIL.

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
client with a movable floating slot in one workspace is not tiled; both answers are what
a client-requested move or resize in DRAG.LISP sees."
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
    (map-compositor-workspaces
     (lambda (workspace)
       (dolist (window (workspace-windows workspace))
         (pushnew window windows :test #'eq)))
     compositor)
    (nreverse windows)))

(defun minimized-window-entries (&optional (compositor *compositor*))
  "Every (WORKSPACE WINDOW) on a minimized list of COMPOSITOR, in traversal order.

The entries are a fresh list, so a caller may restore a window and remove it from its
workspace while walking the snapshot."
  (let ((entries '()))
    (map-compositor-workspaces
     (lambda (workspace)
       (dolist (window (workspace-minimized workspace))
         (push (list workspace window) entries)))
     compositor)
    (nreverse entries)))

(defun scratchpad-window-p (window &optional (compositor *compositor*))
  "True when WINDOW is a member of any scratchpad of COMPOSITOR."
  (and window compositor (scratchpad-pad-of-window window compositor) t))

(defun prune-dead-scratchpad-windows (&optional (compositor *compositor*))
  "Drop dead surfaces from every scratchpad of COMPOSITOR; return true when any went.

A pad whose last member died hides itself when HIDE-WHEN-EMPTY is set, so the next
toggle opens the empty pad and runs SPAWN-WHEN-EMPTY again (D345).  A pad without that
option stays open empty, as it was opened, until toggled shut."
  (when compositor
    (let ((changed nil)
          (emptied '()))
      (maphash (lambda (name pad)
                 (declare (ignore name))
                 (let* ((members (scratchpad-members pad))
                        (alive (remove-if-not
                                (lambda (member)
                                  (live-window-p (scratchpad-member-window member)))
                                members)))
                   (unless (= (length alive) (length members))
                     (setf (scratchpad-members pad) alive
                           changed t)
                     (when (null alive)
                       (push pad emptied)))))
               (compositor-scratchpad compositor))
      (dolist (pad emptied)
        (when (and (scratchpad-visible-output pad)
                   (scratchpad-hide-when-empty pad))
          (hide-scratchpad-pad pad :compositor compositor :focus nil)))
      changed)))
