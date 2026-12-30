;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Dragging a line the arrangement is divided by.
;;;;
;;;; What a drag writes is one of four things, and each answers a question the model can
;;;; ask rather than one this file guesses:
;;;;
;;;;   A REGION SPLIT divides the screen, so every layout respects it: change its ratio
;;;;   and each side's layout divides the smaller rectangle by its own rule.
;;;;
;;;;   A FRAME SPLIT is an arrangement inside one group, so the policy says where its
;;;;   lines are -- LAYOUT-BOUNDARIES (D151).  Dwindle's lines are its tree's splits;
;;;;   a policy that arranges by position answers NIL, because dragging a line it would
;;;;   ignore is a control that does nothing.
;;;;
;;;;   A MASTER RATIO and a COLUMN WIDTH are also inside one group, and the policy that
;;;;   divides by them answers with them (D152).  Both are written as the group's own
;;;;   settings, never as the layout's: a region shares its layout object among its
;;;;   groups, so dragging the divider in one group must not move it in every group.
;;;
;;;;   A FLOATING FRAME's RECTANGLE is the fifth, and it is not a line at all: a floating
;;;;   window is outside the tree a layout divides, so the press that moves or resizes it
;;;;   is the press that would otherwise be its own.  The grab writes the frame's
;;;;   rectangle, which is the floating frame's whole place and size (D156, D158).  A key
;;;;   asks the same question with a direction instead of a pointer: MOVE-FLOATING and
;;;;   RESIZE-FLOATING nudge that rectangle, and an edge that reaches the region's edge,
;;;;   a neighbour's edge or a grid lands on it (D160, D202).
;;;;
;;;; Enumerating all of them through the same description keeps one hit test and one
;;;; grab: a boundary is a line (its axis, its position, its own extent) and a value to
;;;; write (the span it divides and what object owns the value).  A region split's span
;;;; is its rectangle; the others' are the spaces the layout drew, with the same
;;;; arithmetic the layout used to draw them.
;;;;
;;;; The gesture is a modifier and the left button within a few pixels of a line.  A
;;;; modifier is required because a line is the edge of a client's rectangle rather
;;;; than a gap (a split has no gap, D143), so without one the press belongs to the
;;;; client -- and a compositor that takes those silently is a compositor whose windows
;;;; cannot be clicked at their edges.  Which modifier is the configuration's: Super
;;;; unless SET-DRAG-MODIFIER names another, because the built-in key map uses Alt.

(in-package #:cl-user)

(in-package #:rattoon)

(defparameter +boundary-tolerance+ 5
  "How far from a boundary a press still grabs it, in layout pixels.")

(defparameter *drag-modifiers*
  `((:super . ,input:+modifier-mod4+)
    (:alt . ,input:+modifier-mod1+)
    (:ctrl . ,input:+modifier-control+))
  "The modifiers SET-DRAG-MODIFIER accepts, and the mask each names.

These are the same modifiers a binding may name, spelled as keywords because a section
holds keywords and not masks; SUPER is Mod4 and ALT is Mod1, as in a key specification.
DRAG-MODIFIER-MASK is what reads one.")

(defun drag-modifier-mask (name)
  "The xkbcommon modifier mask NAME (a keyword) names.

A name the section does not list answers NIL; the checker refuses it before a session
starts, so this is the belt to that braces."
  (cdr (assoc name *drag-modifiers* :test #'eq)))

(defun drag-modifier-p (&optional (compositor *compositor*))
  "True when the modifier that turns a press into a drag is held.

The modifier is the configuration's, from SET-DRAG-MODIFIER: Super unless the file
says otherwise, because the built-in key map uses Alt and a pointer gesture should not
share a modifier with the keys that walk windows and groups.  A file that runs nested
inside a compositor which takes Super -- or on a keyboard with no Super key -- names
another one instead of losing the gesture."
  (and compositor
       (logtest (compositor-drag-modifier compositor)
                (input:modifiers-depressed (cf:compositor-modifiers compositor)))))

;;; A tiled window's rectangle is the layout's, so a client that asks to move or resize
;;; itself is asking the compositor to take it out of the arrangement.  Running that as a
;;; free grab is what makes a window slide out from under its frame's border and bar, and
;;; the layout pass puts it back on release, so the gesture is refused instead: a tiled
;;; window cannot be dragged out of its tile by its own title bar.  A floating window is
;;; unaffected -- the grab moves it and GRAB-ENDED writes the rectangle into the frame.

(defmethod srv:toplevel-move-requested :around ((surface cf:cf-surface)
                                                toplevel serial seat)
  "Refuse a client-requested move of a tiled window, or of any window when disabled.

An application dragging its own title bar or empty tab strip asks through
xdg_toplevel.move.  A tiled window is arranged by its layout and is refused as before;
:CLIENT-WINDOW-DRAG NIL refuses the request for floating windows too (D337).  A
rattoon move drag starts with its toggle state clear."
  (declare (ignore serial seat))
  (let ((compositor (cf:surface-compositor surface)))
    (cond
      ((and (typep compositor 'rattoon-compositor)
            (not (compositor-client-window-drag compositor)))
       (srv:log-message :debug
                        "toplevel ~D: a move request is refused because :client-window-drag is nil"
                        (srv:resource-id toplevel))
       nil)
      ((and (typep compositor 'rattoon-compositor)
            (tiled-window-p surface compositor))
       (srv:log-message :debug
                        "toplevel ~D: a move request on a tiled window is refused; the arrangement owns its rectangle"
                        (srv:resource-id toplevel))
       nil)
      (t
       (when (typep compositor 'rattoon-compositor)
         (setf (compositor-drag-toggle-target compositor) nil
               (compositor-swallowed-pointer-buttons compositor) nil))
       (call-next-method)))))

(defmethod srv:toplevel-resize-requested :around ((surface cf:cf-surface)
                                                  toplevel serial seat edges)
  "Refuse a client-requested resize of a tiled window; pass everything else through."
  (declare (ignore serial seat edges))
  (let ((compositor (cf:surface-compositor surface)))
    (if (and (typep compositor 'rattoon-compositor)
             (tiled-window-p surface compositor))
        (progn
          (srv:log-message :debug
                           "toplevel ~D: a resize request on a tiled window is refused; the arrangement owns its rectangle"
                           (srv:resource-id toplevel))
          nil)
        (call-next-method))))

;;; ---------------------------------------------------------------------------
;;; Which lines exist
;;; ---------------------------------------------------------------------------

(defun region-splits (node)
  "Every split of NODE, in layout order."
  (if (typep node 'region-split)
      (cons node (append (region-splits (region-first node))
                         (region-splits (region-second node))))
      '()))

(defun region-split-boundary (split)
  "SPLIT as a boundary description, the line between its two sides.

The position comes from the first side's own rectangle rather than from the ratio, so
the line is exactly where the arithmetic that drew it put it; a region split has no gap,
so the pointer and the line agree exactly."
  (let ((first (region-first split)))
    (ecase (region-split-direction split)
      (:row (list :kind :region-split :target split :axis :x
                  :origin (region-x split)
                  :extent (max 1 (region-width split))
                  :position (+ (region-x first) (region-width first))
                  :start (region-y split)
                  :length (region-height split)))
      (:column (list :kind :region-split :target split :axis :y
                     :origin (region-y split)
                     :extent (max 1 (region-height split))
                     :position (+ (region-y first) (region-height first))
                     :start (region-x split)
                     :length (region-width split))))))

(defun region-split-boundaries (node)
  "Every draggable line of the region tree NODE."
  (mapcar #'region-split-boundary (region-splits node)))

(defun layout-boundaries-of (region)
  "Every draggable line of REGION's selected group, or NIL when it shows none."
  (let ((group (region-selection region)))
    (when group
      (layout-boundaries (workspace-effective-layout group) group
                         (region-x region) (region-y region)
                         (region-width region) (region-height region)))))

(defun boundary-at (compositor x y)
  "The boundary of COMPOSITOR nearest (X, Y) within tolerance, or NIL.

The nearest line wins, so a press in a corner where a region division and a frame
division meet moves the one that is closer -- and a line whose span does not cover the
press is not a candidate, which is what keeps a press on one half of a nested division
from grabbing the other half's line."
  (let ((best nil)
        (best-distance (1+ +boundary-tolerance+)))
    (dolist (output (compositor-outputs compositor))
      (let ((tree (first (output-regions output))))
        (dolist (boundary (append (region-split-boundaries tree)
                                  (loop for region in (region-leaves tree)
                                        append (layout-boundaries-of region))))
          (let ((distance (boundary-distance boundary x y)))
            (when (and distance (< distance best-distance))
              (setf best boundary
                    best-distance distance))))))
    best))

(defun boundary-distance (boundary x y)
  "How far (X, Y) is from BOUNDARY, or NIL when the press is not beside it."
  (let ((start (getf boundary :start))
        (length (getf boundary :length)))
    (ecase (getf boundary :axis)
      (:x (when (<= start y (+ start length))
            (abs (- x (getf boundary :position)))))
      (:y (when (<= start x (+ start length))
            (abs (- y (getf boundary :position))))))))

(defun all-boundaries (compositor)
  "Every draggable boundary of COMPOSITOR's visible regions and selected groups."
  (let ((boundaries '()))
    (dolist (output (compositor-outputs compositor))
      (let ((tree (first (output-regions output))))
        (dolist (boundary (append (region-split-boundaries tree)
                                  (loop for region in (region-leaves tree)
                                        append (layout-boundaries-of region))))
          (push boundary boundaries))))
    (nreverse boundaries)))

(defun nearest-boundary-at (compositor x y)
  "The boundary of COMPOSITOR nearest (X, Y) whose span covers the point, with no tolerance.

Mod+right-drag on a tiled window resizes from the nearest edge or corner, so this is
the point-to-line answer without BOUNDARY-AT's five-pixel press band (D337)."
  (let ((best nil)
        (best-distance nil))
    (dolist (boundary (all-boundaries compositor) best)
      (let ((distance (boundary-distance boundary x y)))
        (when (and distance (or (null best-distance) (< distance best-distance)))
          (setf best boundary
                best-distance distance))))))

(defun boundary-key (boundary)
  "A comparable identity for BOUNDARY, for double-click detection."
  (list (getf boundary :kind) (getf boundary :target)
        (getf boundary :axis) (getf boundary :position)))

(defun even-out-boundary (compositor boundary)
  "Give the two sides of BOUNDARY an equal share and lay COMPOSITOR out.

A frame split, master ratio or region split becomes 1/2; a scrolling strip's columns
become half the region width so two of them share the screen, which is Umbriel's
double-click on a gap (D337).  Returns COMPOSITOR."
  (let ((target (getf boundary :target)))
    (ecase (getf boundary :kind)
      (:region-split
       (setf (region-split-ratio target) 1/2)
       (region-resize target (region-x target) (region-y target)
                      (region-width target) (region-height target)))
      (:frame-split
       (setf (split-ratio target) 1/2))
      (:master-ratio
       (setf (workspace-layout-setting target :master-ratio) 0.5))
      (:column-width
       (let* ((region (workspace-region target))
              (width (if region (max 1 (floor (region-width region) 2)) 1)))
         (setf (workspace-layout-setting target :column-width) width))))
    (apply-layout compositor))
  compositor)

(defun mod-right-floating-edges (rect x y)
  "The edge or corner of RECT a Mod+right press at (X, Y) resizes from.

A press within an edge's tolerance takes that edge, and a corner takes both axes.  A
press in the body takes the nearest edge on each axis, or two when the pointer is near
a corner; this is what makes Mod+right-drag on a floating window a resize rather than a
move (D337)."
  (let ((near (floating-edges rect x y)))
    (if near
        near
        (destructuring-bind (rx ry width height) rect
          (let* ((distances (list (cons :left (- x rx))
                                  (cons :right (- (+ rx width) x))
                                  (cons :top (- y ry))
                                  (cons :bottom (- (+ ry height) y))))
                 (minimum (reduce #'min (mapcar #'cdr distances)))
                 (edges '()))
            (dolist (entry distances)
              (when (<= (cdr entry) (+ minimum +floating-resize-tolerance+))
                (push (car entry) edges)))
            (nreverse edges))))))

(defun mod-right-window-at (compositor x y &key frames)
  "The window under (X, Y) for a Mod+right gesture, as its surface, or NIL.

Only a visible toplevel counts: a layer surface or bare output is not something the
drag can resize (D337)."
  (let* ((hit (topmost-shown-frame
               compositor (or frames (shown-frames compositor))
               (lambda (record) (shown-frame-contains-point-p record x y)))))
    (when hit
      (frame-shown-client (getf hit :frame)))))

(defun mod-right-resize-target (compositor window x y &key frames)
  "What a Mod+right drag on WINDOW at (X, Y) would resize, as a plist, or NIL.

A floating window gives (:kind :floating :frame F :group G :region R :rect RECT :edges
EDGES); a tiled window gives (:kind :tiled :boundary BOUNDARY).  NIL means the window
has no resizable edge -- a maximized tile, or a layout with no boundary near it (D337)."
  (when window
    (multiple-value-bind (group region frame) (window-context window compositor)
      (declare (ignore region))
      (when (and group frame)
        (cond
          ((window-movable-floating-slot window compositor)
           (let* ((slot (window-movable-floating-slot window compositor))
                  (frame (third slot))
                  (rect (or (and (floating-frame-at compositor x y :frames frames)
                                 (getf (floating-frame-at compositor x y :frames frames) :rect))
                            (frame-rect frame))))
             (when rect
               (list :kind :floating
                     :frame frame :group (second slot) :region (first slot)
                     :rect rect
                     :edges (mod-right-floating-edges rect x y)))))
          ((and (tiled-window-p window compositor)
                (not (frame-maximized-p frame)))
           (let ((boundary (nearest-boundary-at compositor x y)))
             (when boundary
               (list :kind :tiled :boundary boundary)))))))))

(defun start-mod-right-resize (compositor target x y)
  "Start the resize TARGET describes at the press point (X, Y), or return NIL."
  (case (getf target :kind)
    (:floating
     (begin-floating-grab compositor
                          (list :frame (getf target :frame)
                                :group (getf target :group)
                                :region (getf target :region)
                                :rect (getf target :rect))
                          x y
                          :mode :resize
                          :edges (getf target :edges)))
    (:tiled
     (begin-boundary-grab compositor (getf target :boundary) x y))))

(defun begin-mod-right-resize (compositor x y &key frames)
  "Start a Mod+right resize for the window under (X, Y), or return NIL.

A floating window resizes from its nearest edge or corner through the floating grab; a
tiled window resizes from the nearest layout or region boundary through a boundary
grab.  The window takes focus first, as a pointer press does.  Returns the grab or NIL
when the window has no resizable edge (D337)."
  (let ((window (mod-right-window-at compositor x y :frames frames)))
    (when window
      (let ((target (mod-right-resize-target compositor window x y :frames frames)))
        (when target
          (multiple-value-bind (group region frame) (window-context window compositor)
            (declare (ignore region))
            (when (and group frame)
              (let ((node (scene-node window)))
                (when node (cf:raise-window-with-popups compositor node)))
              (focus-change group window compositor :reason :pointer)))
          (start-mod-right-resize compositor target x y))))))

(defun tiled-edge-at (compositor x y &key frames)
  "The tiled edge boundary under (X, Y) when :TILED-EDGE-RESIZE is enabled, or NIL.

Only a point not over a movable floating window and not on a layer/panel surface is a
tiled edge; the boundary itself is the same description a drag reads, so the press and
the cursor agree (D337)."
  (when (and (compositor-tiled-edge-resize compositor)
             (not (cf:compositor-locked-p compositor))
             (not (cf:layer-exclusive-focus-held-p compositor))
             (not (cf:compositor-grab compositor))
             (null (floating-frame-at compositor x y :frames frames)))
    (boundary-at compositor x y)))

(defun swallow-pointer-button (compositor button)
  "Remember BUTTON as consumed without a grab so its release is swallowed too."
  (pushnew button (compositor-swallowed-pointer-buttons compositor))
  compositor)

(defclass pending-mod-right-grab (cf.grab:grab)
  ((compositor :initarg :compositor :reader pending-mod-right-grab-compositor)
   (window :initarg :window :reader pending-mod-right-grab-window)
   (kind :initarg :kind :reader pending-mod-right-grab-kind)
   (floating :initarg :floating :initform nil
             :reader pending-mod-right-grab-floating)
   (boundary :initarg :boundary :initform nil
             :reader pending-mod-right-grab-boundary)
   (start-x :initarg :start-x :reader pending-mod-right-grab-start-x)
   (start-y :initarg :start-y :reader pending-mod-right-grab-start-y)
   (started-p :initform nil :accessor pending-mod-right-grab-started-p))
  (:documentation
   "A Mod+right press held until the pointer leaves the double-click slop.

With :MOD-RIGHT-DOUBLE-CLICK :MAXIMIZE a second click must be able to read the
maximize state before a resize grab has touched it, so the first press waits for more
than eight pixels of motion before starting the real resize grab (D337)."))

(defmethod cf.grab:grab-motion ((grab pending-mod-right-grab) x y)
  "Start the pending resize once the pointer has moved more than eight pixels."
  (unless (pending-mod-right-grab-started-p grab)
    (let ((dx (- x (pending-mod-right-grab-start-x grab)))
          (dy (- y (pending-mod-right-grab-start-y grab))))
      (when (> (+ (* dx dx) (* dy dy)) (* 8 8))
        (setf (pending-mod-right-grab-started-p grab) t)
        (let ((real (case (pending-mod-right-grab-kind grab)
                      (:floating
                       (begin-floating-grab
                        (pending-mod-right-grab-compositor grab)
                        (pending-mod-right-grab-floating grab)
                        (pending-mod-right-grab-start-x grab)
                        (pending-mod-right-grab-start-y grab)
                        :mode :resize
                        :edges (getf (pending-mod-right-grab-floating grab) :edges)))
                      (:tiled
                       (begin-boundary-grab
                        (pending-mod-right-grab-compositor grab)
                        (pending-mod-right-grab-boundary grab)
                        (pending-mod-right-grab-start-x grab)
                        (pending-mod-right-grab-start-y grab))))))
          (when real
            (cf.grab:grab-motion real x y)))))))

(defun note-drag-edge-scroll-motion-safe (compositor)
  "Call the edge scroll hook when INPUT.lisp has been loaded."
  (when (fboundp 'note-drag-edge-scroll-motion)
    (funcall 'note-drag-edge-scroll-motion compositor)))

(defun apply-drag-toggle (compositor grab)
  "Apply the pending :WINDOW-DRAG-TOGGLE target when GRAB ends, and clear it.

A floating move drag can drop as tiled, or toggle pinned; a pinned fullscreen window
skips the impossible change.  The client and its frame are recovered from GRAB so this
works for both a compositor drag and an application-requested move (D337)."
  (let ((target (compositor-drag-toggle-target compositor))
        (window (and (typep grab 'floating-grab)
                     (frame-shown-client (floating-grab-frame grab))))
        (frame nil)
        (group nil))
    (when (or (typep grab 'floating-grab) (typep grab 'cf.grab:move-grab))
      (unless window
        (let ((node (cf.grab:grab-node grab)))
          (setf window (and node (client-of-node node)))))
      (when window
        (multiple-value-bind (context-group context-region context-frame)
            (window-context window compositor)
          (declare (ignore context-region))
          (setf group context-group frame context-frame))))
    (setf (compositor-drag-toggle-target compositor) nil)
    (when (and target window frame group (live-window-p window))
      (case target
        (:tiled
         (when (and (member frame (workspace-floating-frames group) :test #'eq)
                    (not (frame-maximized-p frame)))
           (frame-remove-client frame window)
           (workspace-forget-empty-frame group frame)
           (workspace-add-window group window :focus t
                                 :default-display (workspace-tab-option
                                                   group :default-display compositor)
                                 :new-tab-position (workspace-tab-option
                                                    group :new-tab-position compositor))
           (focus-change group window compositor :reason :pointer)
           (apply-layout compositor)))
        (:floating
         (when (not (workspace-floating-frame-p group frame))
           (workspace-float-window group window)
           (focus-change group window compositor :reason :pointer)
           (apply-layout compositor)))
        (:pinned
         (when (and (movable-floating-frame-p group frame)
                    (not (client-fullscreen-p window)))
           (setf (frame-pinned-p frame) t)
           (apply-layout compositor)))
        (:unpinned
         (when (frame-pinned-p frame)
           (setf (frame-pinned-p frame) nil)
           (apply-layout compositor)))))
    compositor))

(defun movable-drag-window (grab)
  "The COMPOSITOR, WINDOW, FRAME, GROUP and mode a move drag can toggle, or NIL.

Only a move drag -- not a boundary drag or a resize -- can retarget its drop; a
scratchpad window has no arrangement to drop into and is skipped (D337)."
  (let ((compositor (cf.grab:grab-owner grab)))
    (when (and (typep compositor 'rattoon-compositor)
               (or (and (typep grab 'floating-grab)
                        (eq (floating-grab-mode grab) :move))
                   (typep grab 'cf.grab:move-grab)))
      (let* ((node (if (typep grab 'floating-grab)
                       (scene-node (frame-shown-client (floating-grab-frame grab)))
                       (cf.grab:grab-node grab)))
             (window (and node (client-of-node node))))
        (when (and window (live-window-p window)
                   (not (member window (compositor-scratchpad compositor) :test #'eq)))
          (multiple-value-bind (group region frame) (window-context window compositor)
            (declare (ignore region))
            (when (and group frame)
              (values compositor window frame group :move))))))))

(defmethod cf.grab:grab-button :around ((grab cf.grab:grab) button state)
  "The other main button during a move drag toggles its drop target (D337).

A right press during a left move drag sets the drop target according to
:WINDOW-DRAG-TOGGLE and is consumed together with its release; the initiating button
still ends the grab through the default method, which is when the target applies."
  (let ((bindings (multiple-value-list (movable-drag-window grab))))
    (cond
      ((null (first bindings)) (call-next-method))
      ((and (eq state :pressed) (= button #x111))
       (let* ((compositor (first bindings))
              (window (second bindings))
              (frame (third bindings))
              (toggle (compositor-window-drag-toggle compositor)))
         (declare (ignore window))
         (if (eq toggle :none)
             (progn (push button (compositor-swallowed-pointer-buttons compositor)) t)
             (progn
               (case toggle
                 (:floating
                  (setf (compositor-drag-toggle-target compositor)
                        (if (eq (compositor-drag-toggle-target compositor) :tiled)
                            :floating
                            :tiled)))
                 (:pinned
                  (setf (compositor-drag-toggle-target compositor)
                        (let ((current (or (compositor-drag-toggle-target compositor)
                                           (if (frame-pinned-p frame)
                                               :pinned :unpinned))))
                          (if (eq current :pinned) :unpinned :pinned)))))
               (push button (compositor-swallowed-pointer-buttons compositor))
               t))))
      ((and (eq state :released)
            (member button (compositor-swallowed-pointer-buttons
                            (first bindings))))
       (setf (compositor-swallowed-pointer-buttons (first bindings))
             (remove button (compositor-swallowed-pointer-buttons (first bindings))))
       t)
      (t (call-next-method)))))

;;; ---------------------------------------------------------------------------
;;; What a drag writes
;;; ---------------------------------------------------------------------------

(defun boundary-ratio (boundary coordinate)
  "The ratio BOUNDARY gets when the pointer is at COORDINATE on its axis.

COORDINATE is the pointer's X for a vertical line and the Y for a horizontal one.  The
raw fraction across :ORIGIN and :EXTENT is mapped through :RATIO-BASE and :RATIO-SCALE
when the line's relation to the ratio is not the plain left-to-right one (a master
column on the right or centred splits the same ratio around the line differently).  The
result is clamped to the range a split may have, so a drag past an edge stops at a
sliver rather than turning a side inside out."
  (let* ((raw (/ (- coordinate (getf boundary :origin))
                 (max 1 (getf boundary :extent))))
         (ratio (+ (getf boundary :ratio-base 0)
                   (* (getf boundary :ratio-scale 1) raw))))
    (max 0.05 (min 0.95 (coerce ratio 'single-float)))))

(defun resize-boundary (boundary coordinate)
  "Move BOUNDARY to COORDINATE and return the value it now has.

The value is a ratio for the things that divide space by a share -- a region split, a
frame split, a master column -- and pixels for a scrolling column, which is a width.
A region split is resized after its ratio changes, because its children's rectangles
are derived from it; a frame split only records the ratio and the layout recomputes; a
master ratio and a column width are written as the group's own settings, so the other
groups of the region keep theirs (D148, D152)."
  (let ((target (getf boundary :target)))
    (ecase (getf boundary :kind)
      (:region-split
       (let ((ratio (boundary-ratio boundary coordinate)))
         (setf (region-split-ratio target) ratio)
         (region-resize target (region-x target) (region-y target)
                        (region-width target) (region-height target))
         ratio))
      (:frame-split
       (let ((ratio (boundary-ratio boundary coordinate)))
         (setf (split-ratio target) ratio)
         ratio))
      (:master-ratio
       ;; A master column narrower than a tenth or wider than nine tenths is what the
       ;; constructor refuses, so a drag stops at the same place a configuration does.
       (let ((ratio (max 0.1 (min 0.9 (boundary-ratio boundary coordinate)))))
         (setf (workspace-layout-setting target :master-ratio) ratio)
         ratio))
      (:column-width
       ;; A strip's line is the focused column's right edge when it is the first column
       ;; and its left edge otherwise, because a strip that has overflowed is anchored to
       ;; the region's right edge.  :SIDE names which edge the line is and :ORIGIN is the
       ;; column's other edge, so the width the drag means is the distance between them --
       ;; dragging the left edge leftward widens the column.
       (let* ((region (workspace-region target))
              (region-width (if region (region-width region) 1280))
              (distance (if (eq (getf boundary :side) :left)
                            (- (getf boundary :origin) coordinate)
                            (- coordinate (getf boundary :origin))))
              (width (max (floor region-width 10)
                          (min region-width distance))))
         (setf (workspace-layout-setting target :column-width) width)
         width)))))

;;; ---------------------------------------------------------------------------
;;; The grab
;;; ---------------------------------------------------------------------------

(defclass boundary-grab (cf.grab:grab)
  ((boundary :initarg :boundary :reader boundary-grab-boundary)
   (compositor :initarg :compositor :reader boundary-grab-compositor)
   ;; How far the pointer was from the line when the drag began.  Kept so the line
   ;; follows the pointer's *movement*: a press five pixels off the line does not jump
   ;; the line five pixels on the first motion.
   (offset :initarg :offset :reader boundary-grab-offset))
  (:documentation
   "A drag of one boundary: a region split's line, a frame split's, or a group setting's.

The grab holds the boundary description, the compositor, and the pointer's offset from
the line.  Every motion writes the new value through RESIZE-BOUNDARY and lays the screen
out again, so the window keeps up with the mouse; there is nothing to commit when the
button is released, because the value *is* the state.  A region split's ratio is not
written to the state file (a region tree is configuration, D143); a frame split's lives
in the group's frame tree, and a master ratio or column width in the group's layout
settings -- both the group's own arrangement, not the region's."))

(defmethod cf.grab:grab-motion ((grab boundary-grab) x y)
  "Move the boundary GRAB holds to the pointer, and lay the screen out again."
  (let* ((boundary (boundary-grab-boundary grab))
         (coordinate (ecase (getf boundary :axis)
                       (:x x)
                       (:y y))))
    (resize-boundary boundary (+ coordinate (boundary-grab-offset grab)))
    (let ((*animate-layout-changes* nil))
      (apply-layout (boundary-grab-compositor grab)))))

(defun begin-boundary-grab (compositor boundary x y)
  "Start dragging BOUNDARY, with the pointer at (X, Y), and return the grab."
  (let ((pointer (ecase (getf boundary :axis) (:x x) (:y y))))
    (cf:start-grab
     compositor
     (make-instance 'boundary-grab
                    :boundary boundary
                    :compositor compositor
                    :offset (- (getf boundary :position) pointer)))))

;;; ---------------------------------------------------------------------------
;;; Moving and resizing a floating window
;;;
;; A floating frame is outside the tree a layout divides, so the arrangement cannot say
;; where the press inside it belongs: the window's own rectangle is what a drag changes.
;; The grab writes the frame's RECT, which is the same slot a floating layout uses
;; (D156), and lays the screen out again, so the model and the pixels cannot disagree.
;; ---------------------------------------------------------------------------

(defparameter +floating-resize-tolerance+ 8
  "How close to a floating window's edge a press resizes rather than moves, in pixels.

Wider than a boundary's five because a floating window's edge is also where its shadow
and its client-side decoration live, so a person aiming at the edge is less exact there.")

(defparameter +floating-minimum-size+ 64
  "The smallest a drag may make a floating window, in both directions.

A window smaller than this has no title area left to grab and nothing to read, so a drag
stops here rather than at a sliver.")

(defun frame-stack-index (compositor frame)
  "Where FRAME's shown client sits in COMPOSITOR's scene, or NIL when it is not on screen.

The index is the position in the scene root's child list, so a later (higher) number is a
window drawn over an earlier one.  A frame with no shown client, a client whose node is
hidden, and a frame that has not been drawn yet have no index: they cannot be hit by a
press, because there are no pixels there to hit (D249)."
  (let* ((scene (cf:compositor-scene compositor))
         (children (and scene (scene:node-children (scene:scene-root scene))))
         (client (frame-shown-client frame))
         (node (and client (cf:surface-scene-node client))))
    (when (and children node (scene:node-visible-p node))
      (position node children))))

(defun shown-frame-contains-point-p (record x y)
  "True when the rectangle of the shown-frame RECORD contains (X, Y).

The rectangle is the Shown frame's Layout rectangle, and the edges are inclusive as the
pointer hit tests have always taken them."
  (destructuring-bind (rx ry rw rh) (getf record :rect)
    (and (<= rx x (+ rx rw))
         (<= ry y (+ ry rh)))))

(defun topmost-shown-frame (compositor frames predicate)
  "The drawn Shown frame in FRAMES matching PREDICATE with the highest stack index.

FRAMES is a list SHOWN-FRAMES returned for COMPOSITOR.  PREDICATE is called with each
record.  A Frame whose shown client has no visible Scene node has no stack index and
cannot be hit, and a record whose VISIBLE flag is NIL is hidden by a maximized sibling;
both are skipped (D249).  Returns the winning record, or NIL when none matches."
  (let ((best nil) (best-index -1))
    (dolist (record frames best)
      (when (and (getf record :visible)
                 (funcall predicate record))
        (let ((index (frame-stack-index compositor (getf record :frame))))
          (when (and index (> index best-index))
            (setf best record
                  best-index index)))))))

(defun floating-frame-at (compositor x y &key frames)
  "The movable floating Shown frame under (X, Y), as a record, or NIL.

Only the selected groups of COMPOSITOR's regions are on screen, so SHOWN-FRAMES is the
set searched; FRAMES, when given, is that list computed once by the caller's event.  A
frame floats when MOVABLE-FLOATING-FRAME-P says so -- in the group's FLOATING list or
under the :FLOATING layout, and not maximized -- and the rectangle is the Layout
rectangle the frame is drawn at.  The frame drawn highest in the Scene wins when two
overlap (D249)."
  (let ((frames (or frames (shown-frames compositor))))
    (topmost-shown-frame
     compositor frames
     (lambda (record)
       (and (movable-floating-frame-p (getf record :group) (getf record :frame))
            (shown-frame-contains-point-p record x y))))))

(defun floating-edges (rect x y)
  "The edges or corner of RECT the pointer at (X, Y) is close enough to resize from.

Returns a list of :LEFT, :RIGHT, :TOP and :BOTTOM; two of them is a corner.  The empty
list means the press moves the window instead.  A window narrower than twice the
tolerance matches both of its edges, which is harmless: the drag then resizes the whole
width."
  (destructuring-bind (rect-x rect-y width height) rect
    (let ((edges '()))
      (when (<= (abs (- x rect-x)) +floating-resize-tolerance+)
        (push :left edges))
      (when (<= (abs (- x (+ rect-x width))) +floating-resize-tolerance+)
        (push :right edges))
      (when (<= (abs (- y rect-y)) +floating-resize-tolerance+)
        (push :top edges))
      (when (<= (abs (- y (+ rect-y height))) +floating-resize-tolerance+)
        (push :bottom edges))
      (nreverse edges))))

(defclass floating-grab (cf.grab:grab)
  ((frame :initarg :frame :reader floating-grab-frame)
   (group :initarg :group :reader floating-grab-group)
   (region :initarg :region :reader floating-grab-region)
   (compositor :initarg :compositor :reader floating-grab-compositor)
   ;; :MOVE when the press was inside the window, :RESIZE when it was on an edge.
   (mode :initarg :mode :reader floating-grab-mode)
   (edges :initarg :edges :initform nil :reader floating-grab-edges)
   (start-x :initarg :start-x :reader floating-grab-start-x)
   (start-y :initarg :start-y :reader floating-grab-start-y)
   ;; The rectangle the drag started from, so the movement is applied to it each time
   ;; rather than accumulated: a lost motion event cannot leave the window drifting.
   (origin-rect :initarg :origin-rect :reader floating-grab-origin-rect)
   ;; The elastic-sheet state when drag physics is on, or NIL for a rigid drag.
   (physics :initform nil :accessor floating-grab-physics))
  (:documentation
   "A drag of one floating window: its position when the press was inside it, its size
when the press was on an edge.

The grab writes the frame's rectangle and lays the screen out again, so the window's
place is model state that the next layout pass agrees with -- the same contract a
boundary drag has with a ratio.  There is nothing to commit on release: the rectangle
is the state.  It is not written to the state file, so a restart cascades the window
again (D156)."))

(defun move-floating-rect (rect dx dy region)
  "RECT moved by (DX, DY) on REGION, kept inside the region."
  (destructuring-bind (x y width height) rect
    (clamp-frame-rect (list (+ x dx) (+ y dy) width height)
                      (region-x region) (region-y region)
                      (region-width region) (region-height region))))

(defun resize-floating-rect (rect edges dx dy region)
  "RECT resized from EDGES by (DX, DY), with the opposite edges held still.

The edge or edges the drag started on follow the pointer; the others stay where they
were, so dragging the left edge moves the left side under the hand and lets the right
side alone.  The result stays inside REGION and no side goes below
+FLOATING-MINIMUM-SIZE+.  A drag that cannot move a side as far as the pointer asks
stops that side at the limit and lets the other axis keep following."
  (destructuring-bind (x y width height) rect
    (let* ((left (region-x region))
           (top (region-y region))
           (right (+ left (region-width region)))
           (bottom (+ top (region-height region)))
           (new-x x) (new-y y) (new-width width) (new-height height))
      (when (member :left edges)
        (setf new-x (max left (min (+ x dx) (+ x width (- +floating-minimum-size+))))
              new-width (- (+ x width) new-x)))
      (when (member :right edges)
        (setf new-width (max +floating-minimum-size+
                             (min (+ width dx) (- right x)))))
      (when (member :top edges)
        (setf new-y (max top (min (+ y dy) (+ y height (- +floating-minimum-size+))))
              new-height (- (+ y height) new-y)))
      (when (member :bottom edges)
        (setf new-height (max +floating-minimum-size+
                              (min (+ height dy) (- bottom y)))))
      (list new-x new-y new-width new-height))))

(defmethod cf.grab:grab-motion ((grab floating-grab) x y)
  "Move or resize the floating frame GRAB holds, and lay the screen out again."
  (let* ((rect (floating-grab-origin-rect grab))
         (dx (- x (floating-grab-start-x grab)))
         (dy (- y (floating-grab-start-y grab)))
         (region (floating-grab-region grab))
         (moved (if (eq (floating-grab-mode grab) :move)
                    (move-floating-rect rect dx dy region)
                    (resize-floating-rect rect (floating-grab-edges grab)
                                          dx dy region))))
    (setf (frame-rect (floating-grab-frame grab)) moved)
    (let ((*animate-layout-changes* nil))
      (apply-layout (floating-grab-compositor grab)))
    (let ((physics (floating-grab-physics grab)))
      (when (and physics (eq (floating-grab-mode grab) :move))
        (physics-pointer-move physics x y moved)))))

(defun begin-frame-drag-opacity (compositor frame)
  "Fade FRAME's window and chrome while a move grab carries it, and return FRAME.

The factor is the frame's resolved :DRAG-OPACITY (default 1D0, which changes nothing),
multiplied into the resting rule opacity that FOCUS and the opacity animation leave
on the nodes.  A focus opacity animation in flight for FRAME is cancelled first so it
cannot write the unfaded value back during the drag; the nodes it touches are the
same ones FRAME-VISUAL-NODES lists apart from the unfocused shade, which is separate
dimming.  Nothing is saved when there is no fade or one is already applied."
  (let* ((nodes (and frame (frame-decoration-nodes frame)))
         (decoration (and frame (frame-drawing-decoration frame)))
         (factor (if decoration
                     (max 0d0 (min 1d0
                                    (float (decoration-drag-opacity decoration) 1d0)))
                     1d0)))
    (when (and nodes (< factor 1d0)
               (null (frame-decoration-nodes-drag-opacity-nodes nodes)))
      (cancel-animation compositor (list :opacity frame))
      (let* ((shade (frame-decoration-nodes-shade nodes))
             (visual (remove shade (frame-visual-nodes frame) :test #'eq))
             (base (max 0d0 (min 1d0
                                  (float (frame-decoration-nodes-opacity-target nodes) 1d0))))
             (faded (max 0d0 (min 1d0 (* base factor)))))
        (dolist (node visual)
          (setf (scene:node-opacity node) faded))
        (setf (frame-decoration-nodes-drag-opacity-nodes nodes) visual))))
  frame)

(defun end-frame-drag-opacity (frame)
  "Put back the nodes BEGIN-FRAME-DRAG-OPACITY faded for FRAME, and return FRAME.

The resting value is the frame's opacity target, so a rule-opacity fade that had
started before the grab still ends at the value the rule names."
  (let* ((nodes (and frame (frame-decoration-nodes frame)))
         (faded (and nodes (frame-decoration-nodes-drag-opacity-nodes nodes))))
    (when faded
      (let ((base (max 0d0 (min 1d0
                                (float (frame-decoration-nodes-opacity-target nodes) 1d0)))))
        (dolist (node faded)
          (setf (scene:node-opacity node) base)))
      (setf (frame-decoration-nodes-drag-opacity-nodes nodes) nil)))
  frame)

(defun begin-floating-grab (compositor floating x y &key mode (edges nil edges-supplied-p))
  "Start moving or resizing the window FLOATING describes, with the pointer at (X, Y).

A press within +FLOATING-RESIZE-TOLERANCE+ of an edge or corner resizes from it, and a
press anywhere else inside the window moves it.  MODE and EDGES are for a press on a
frame's own chrome: the title bar moves the window even at a point the tolerance would
call an edge, and a corner of the bar still resizes from its corner.  Returns the grab."
  (let* ((rect (getf floating :rect))
         (edges (if edges-supplied-p edges (floating-edges rect x y)))
         (mode (or mode (if edges :resize :move)))
         (grab (make-instance 'floating-grab
                              :frame (getf floating :frame)
                              :group (getf floating :group)
                              :region (getf floating :region)
                              :compositor compositor
                              :mode mode
                              :edges edges
                              :start-x x
                              :start-y y
                              :origin-rect rect)))
    (when (eq mode :move)
      (setf (floating-grab-physics grab)
            (drag-physics-state compositor
                                (getf floating :frame)
                                (getf floating :group)
                                (getf floating :region)
                                rect x y)))
    (when (eq mode :move)
      (setf (compositor-drag-toggle-target compositor) nil))
    (prog1 (cf:start-grab compositor grab)
      ;; The bar or modifier drag fades the floating window while it moves; the
      ;; grab's end puts the nodes back to their resting opacity (D298).
      (when (eq mode :move)
        (begin-frame-drag-opacity compositor (getf floating :frame))))))

(defun frame-chrome-hit (compositor x y &key frames)
  "The topmost Frame under (X, Y) and what a bare press on its chrome would do, or NIL.

Returns a plist (:frame FRAME :group GROUP :region REGION :rect RECT :mode MODE :edges
EDGES), or NIL when the point is on a client's pixels rather than on chrome the
compositor drew.  The bar of a frame is chrome: on a floating frame it moves the
window, on a tiled one it focuses it.  A floating frame's border and edge tolerance
also resize it -- a corner resizes even where it meets the bar.  Only the topmost
frame under the point is asked, so a bar behind another window is never pressed through
it; a frame whose bar was configured away and whose border is zero has no bare-press
chrome at all, which keeps a window with client-side decoration entirely the client's.
FRAMES, when given, is the list SHOWN-FRAMES returned for the caller's event."
  (let* ((frames (or frames (shown-frames compositor)))
         (record (topmost-shown-frame
                  compositor frames
                  (lambda (record)
                    (and (frame-shown-client (getf record :frame))
                         (shown-frame-contains-point-p record x y))))))
    (when record
      (let* ((frame (getf record :frame))
             (group (getf record :group))
             (region (getf record :region))
             (rect (getf record :rect))
             (decoration (frame-drawing-decoration frame)))
        (destructuring-bind (frame-x frame-y frame-width frame-height) rect
          (let* ((bar (frame-bar-rect decoration frame-x frame-y
                                      frame-width frame-height))
                 (on-bar (and bar
                              (destructuring-bind (bar-x bar-y bar-width bar-height) bar
                                (and (<= bar-x x (+ bar-x bar-width))
                                     (< x (+ bar-x bar-width))
                                     (<= bar-y y (+ bar-y bar-height))
                                     (< y (+ bar-y bar-height))))))
                 (floating (movable-floating-frame-p group frame))
                 (edges (and floating (floating-edges rect x y)))
                 (chrome (or (decoration-bar-drawn-p decoration)
                             (plusp (decoration-total-border-width decoration))))
                 (corner (and edges
                              (or (member :left edges) (member :right edges))
                              (or (member :top edges) (member :bottom edges))))
                 (mode (cond ((and floating chrome corner) :resize)
                             (on-bar (if floating :move :focus))
                             ((and floating chrome edges) :resize)
                             (t nil))))
            (when mode
              (list :frame frame :group group :region region :rect rect
                    :mode mode :edges edges))))))))

(defun press-frame-chrome (compositor chrome x y)
  "Focus the frame CHROME names and start the drag its chrome promises; return true.

A press on any frame's bar gives its shown client the keyboard and raises it with its
popups.  A bar on a floating frame -- one in the group's floating list or one the
:floating layout keeps at its own rectangle -- also starts a move grab, so dragging the
bar carries the window; a corner or edge of such a frame starts a resize grab instead.
A tiled frame's bar only focuses it, because the arrangement owns where it sits (D158)."
  (let ((frame (getf chrome :frame))
        (group (getf chrome :group))
        (client (frame-shown-client (getf chrome :frame))))
    (when (and group client)
      (let ((node (scene-node client)))
        (when node (cf:raise-window-with-popups compositor node)))
      (focus-change group client compositor :reason :pointer))
    (when (member (getf chrome :mode) '(:move :resize))
      (begin-floating-grab compositor
                           (list :frame frame :group group
                                 :region (getf chrome :region)
                                 :rect (getf chrome :rect))
                           x y
                           :mode (getf chrome :mode)
                           :edges (getf chrome :edges))))
  t)

(defun rattoon-compositor-of-grab (grab)
  "The rattoon compositor owning GRAB, or NIL when another system's compositor does.

The framework's move and resize grabs are used by every compositor built on it --
tinywl, the framework's own tests -- so the write-back that ends a drag must answer only
for a compositor whose windows are rattoon's regions and frames."
  (let ((compositor (cf.grab:grab-owner grab)))
    (and (typep compositor 'rattoon-compositor) compositor)))

(defun client-of-node (node)
  "The surface drawn by scene NODE, or NIL when NODE is not a client's buffer."
  (and (typep node 'scene:buffer-node) (scene:buffer-node-surface node)))

(defmethod srv:toplevel-move-requested :after ((surface cf:cf-surface)
                                               toplevel serial seat)
  "Fade the frame a client-requested move carries to its :DRAG-OPACITY, if allowed.

The framework starts the move grab for the client's own title bar; the draw order
and end of that grab are the same as a compositor bar drag, so the frame's opacity
follows the grab here.  A tiled window was refused by the :AROUND method above and
never reaches this method; a request with no button down starts no grab."
  (declare (ignore toplevel serial seat))
  (let* ((compositor (cf:surface-compositor surface))
         (grab (and compositor (cf:compositor-grab compositor)))
         (node (and grab (cf.grab:grab-node grab)))
         (client (and node (client-of-node node))))
    (when (and (typep compositor 'rattoon-compositor)
               (typep grab 'cf.grab:move-grab)
               client)
      (let ((frame (window-frame client compositor)))
        (when frame
          (begin-frame-drag-opacity compositor frame))))))

(defun commit-floating-rect (slot rect)
  "Set the floating frame in SLOT to RECT, clamped inside its region, or do nothing.

SLOT is the (REGION GROUP FRAME) membership the caller already found, so a drag never
looks it up twice.  This is how a drag that the framework ran ends in the model: the
grab moved a scene node, and a floating window's place is the frame's rectangle, so the
node becomes the rectangle rather than the next layout pass undoing the move.  A tiled
client has no floating slot, so nothing is committed and the layout pass is what puts it
back where the arrangement says.  Returns the frame it wrote, or NIL."
  (when slot
    (destructuring-bind (region group frame) slot
      (declare (ignore group))
      (setf (frame-rect frame)
            (clamp-frame-rect rect
                              (region-x region) (region-y region)
                              (region-width region) (region-height region))))))

(defmethod cf.grab:grab-ended :after ((grab cf.grab:move-grab) reason)
  "A client-requested move of a floating window becomes the frame's rectangle.

A client moves itself with xdg_toplevel.move from a title bar it drew, and the framework
runs that as a move grab on the scene node.  For a floating window the node's position is
not the state -- the frame's rectangle is -- so the drag is written back here; a tiled
window is arranged by its layout, which the layout pass restores.  The grab moves the
node, which draws the buffer, so the rectangle is recovered from the window geometry and
the frame's own chrome: a client-side decoration's shadow and the frame's border and bar
are all outside the rectangle the person dragged.  A move that was superseded commits
what it had done rather than losing it, so REASON is not consulted."
  (declare (ignore reason))
  (let ((compositor (rattoon-compositor-of-grab grab))
        (node (cf.grab:grab-node grab)))
    (when compositor
      (let ((client (client-of-node node)))
        (when client
          (let ((frame (window-frame client compositor)))
            (when frame (end-frame-drag-opacity frame)))
          (let ((slot (window-movable-floating-slot client compositor)))
            (when slot
              (let ((frame (third slot)))
                (multiple-value-bind (content-x content-y) (client-visible-position client)
                  (multiple-value-bind (left top)
                      (frame-content-insets (frame-drawing-decoration frame))
                    (let ((rect (frame-rect frame)))
                      (commit-floating-rect
                       slot
                       (list (- content-x left) (- content-y top)
                             (third rect) (fourth rect)))))))))))
      (apply-drag-toggle compositor grab)
      (apply-layout compositor)
      (update-cursor-shape compositor))))

(defmethod cf.grab:grab-ended :after ((grab cf.grab:resize-grab) reason)
  "A client-requested resize of a floating window becomes the frame's rectangle.

The size is the one the drag asked for, which the grab has already sent as a configure;
the client's own buffer may still be on its way, and the frame's rectangle is what the
next layout pass asks for.  Both numbers are window-geometry numbers, so the frame's
rectangle is the size plus the frame's own border and bar, placed from the window's
visible origin rather than its buffer's.  A tiled window is put back by the layout pass
as above."
  (declare (ignore reason))
  (let ((compositor (rattoon-compositor-of-grab grab))
        (node (cf.grab:grab-node grab)))
    (when compositor
      (let ((client (client-of-node node)))
        (when client
          (let ((slot (window-movable-floating-slot client compositor)))
            (when slot
              (let ((frame (third slot)))
                (multiple-value-bind (content-x content-y) (client-visible-position client)
                  (multiple-value-bind (left top right bottom)
                      (frame-content-insets (frame-drawing-decoration frame))
                    (commit-floating-rect
                     slot
                     (list (- content-x left) (- content-y top)
                           (+ (cf.grab:resize-grab-requested-width grab) left right)
                           (+ (cf.grab:resize-grab-requested-height grab) top bottom))))))))))
      (apply-layout compositor)
      (update-cursor-shape compositor))))

;;; ---------------------------------------------------------------------------
;;; Nudging a floating window from the keyboard
;;
;; A pointer puts a window where the eye wants it; a key has to be told a direction and a
;; distance, and then it should be able to mean a line without counting pixels.  The
;; nudge is the same arithmetic the drag uses -- MOVE-FLOATING-RECT and
;; RESIZE-FLOATING-RECT -- so the two gestures cannot disagree about the floor, the region
;; or the opposite edges, and SNAP-EDGE adds the lines a key may land on: the region's
;; edge, another window's edge flush against it or in line with it, and a grid.
;; ---------------------------------------------------------------------------

(defparameter +floating-nudge-step+ 8
  "How far one key press moves or resizes a floating window, in pixels.

The same distance as +FLOATING-RESIZE-TOLERANCE+: a nudge reaches the edge the pointer
would call an edge, so a key and a hand agree about where a window is at the edge.")

(defun rect-edge (rect edge)
  "The coordinate of RECT's EDGE: its left or right X, its top or bottom Y."
  (destructuring-bind (x y width height) rect
    (ecase edge
      (:left x)
      (:right (+ x width))
      (:top y)
      (:bottom (+ y height)))))

(defun region-edge (region edge)
  "The coordinate of REGION's EDGE, on the same axis RECT-EDGE works in."
  (ecase edge
    (:left (region-x region))
    (:right (+ (region-x region) (region-width region)))
    (:top (region-y region))
    (:bottom (+ (region-y region) (region-height region)))))

(defun floating-neighbours (group frame region)
  "The rectangles of GROUP's frames other than FRAME, inside REGION.

A tiled frame's rectangle is the one the arrangement divides the region into and a
floating frame's is its own, so both are lines a nudged window can line up with.  FRAME
is left out because a window cannot snap to the place it is already in."
  (loop for (other x y width height)
          in (workspace-frame-rects group
                                    (region-x region) (region-y region)
                                    (region-width region) (region-height region))
        unless (eq other frame)
          collect (list x y width height)))

(defun neighbour-lines (rects edge)
  "The coordinates RECTS offer a window's EDGE: flush against each, and in line with each.

A window moving right meets a neighbour with its right edge at the neighbour's left; a
window further along has its right edge at the neighbour's right.  Both are what a
person means by being in line with that one, so both are candidates, and the other axis
reads the same way for the top and bottom edges."
  (loop for (x y width height) in rects
        append (ecase edge
                 ((:left :right)
                  (let ((left x) (right (+ x width)))
                    (if (eq edge :left) (list right left) (list left right))))
                 ((:top :bottom)
                  (let ((top y) (bottom (+ y height)))
                    (if (eq edge :top) (list bottom top) (list top bottom)))))))

(defun nearest-reached-line (value before lines tolerance)
  "The nearest of LINES to VALUE, within TOLERANCE, that VALUE has come nearer than BEFORE.

BEFORE is the edge's coordinate when the gesture started, and LINES is a list of
coordinates the edge may land on.  Requiring the edge to have come nearer is what stops
a line being sticky: a step that moves a window off an edge lands one step away, which is
the tolerance, so a bare distance test would pull it back onto the line it just left.  A
line the window has passed over still qualifies, which is what snapping through a line
means: it lands on it rather than just short of it.  Returns NIL when no line is near
enough, which is distinct from a line that is exactly where the edge already is."
  (let ((best nil)
        (best-distance (1+ tolerance)))
    (dolist (line lines)
      (let ((distance (abs (- line value))))
        (when (and (<= distance tolerance)
                   (< distance (abs (- line before)))
                   (< distance best-distance))
          (setf best line best-distance distance))))
    best))

(defun grid-line (value origin step)
  "The line of a STEP grid, measured from ORIGIN, nearest VALUE."
  (+ origin (* step (round (- value origin) step))))

(defun snap-edge (rect before edge region neighbours grid)
  "Where EDGE of a nudged window lands, or NIL when it reached no line.

The lines are the region's own edge, another window's edges -- flush against one, or in
line with one -- and, when GRID is a step, the grid lines measured from the region's
origin.  A window's edge and the region's edge win over the grid: a window that has a
neighbour to line up with does, and the grid is what is left for one that has none."
  (let* ((value (rect-edge rect edge))
         (was (rect-edge before edge))
         (lines (cons (region-edge region edge)
                      (neighbour-lines neighbours edge))))
    (or (nearest-reached-line value was lines +floating-resize-tolerance+)
        (and grid
             (nearest-reached-line
              value was
              (list (grid-line value
                               (if (member edge '(:left :right))
                                   (region-x region)
                                   (region-y region))
                               grid))
              +floating-resize-tolerance+)))))

(defun floating-rect-inside-p (rect region)
  "True when RECT is at least +FLOATING-MINIMUM-SIZE+ and lies inside REGION."
  (destructuring-bind (x y width height) rect
    (and (>= width +floating-minimum-size+)
         (>= height +floating-minimum-size+)
         (<= (region-x region) x)
         (<= (region-y region) y)
         (<= (+ x width) (+ (region-x region) (region-width region)))
         (<= (+ y height) (+ (region-y region) (region-height region))))))

(defun snap-moved-rect (rect before edge region neighbours &key grid)
  "RECT translated so EDGE, which the nudge brought to a line, sits on it.

RECT is where the nudge put the window and BEFORE is where it was.  A move keeps the
window's size, so the whole rectangle shifts by the distance the edge still has to go,
and the result is clamped inside REGION again: a grid line just past the region's edge
is a place the window may not end up."
  (let* ((line (or (snap-edge rect before edge region neighbours grid)
                   (rect-edge rect edge)))
         (shift (- line (rect-edge rect edge))))
    (if (zerop shift)
        rect
        (destructuring-bind (x y width height) rect
          (if (member edge '(:left :right))
              (clamp-frame-rect (list (+ x shift) y width height)
                                (region-x region) (region-y region)
                                (region-width region) (region-height region))
              (clamp-frame-rect (list x (+ y shift) width height)
                                (region-x region) (region-y region)
                                (region-width region) (region-height region)))))))

(defun snap-resized-rect (rect before edge region neighbours &key grid)
  "RECT with EDGE on the nearest line it reached, the opposite side held where it is.

RECT is where the resize put the window and BEFORE is where it was, which is what says
whether the edge is arriving or leaving.  A resize moves one side, so only that side
changes: snapping the left edge moves the window's origin, and the right edge stays.  A
line that would make the window smaller than the least size, or push it out of the
region, is not taken: the resize has already stopped at that limit and snapping must not
undo it."
  (let ((line (or (snap-edge rect before edge region neighbours grid)
                  (rect-edge rect edge))))
    (if (= line (rect-edge rect edge))
        rect
        (destructuring-bind (x y width height) rect
          (let ((snapped (ecase edge
                           (:left (list line y (- (+ x width) line) height))
                           (:right (list x y (- line x) height))
                           (:top (list x line width (- (+ y height) line)))
                           (:bottom (list x y width (- line y))))))
            (if (floating-rect-inside-p snapped region)
                snapped
                rect))))))

(defun direction-edge (direction)
  "The edge of a rectangle that DIRECTION names.

A command is told :UP and :DOWN, which is how a person says where a window goes; a
rectangle has a top and a bottom, which is what the geometry and the snapping work in.
This is the one place the two vocabularies meet."
  (ecase direction
    (:left :left)
    (:right :right)
    (:up :top)
    (:down :bottom)))

(defun focused-floating-frame (&optional (compositor *compositor*))
  "The floating frame the focused client is in, its region, and its group, or NIL.

Three values: the frame, or NIL when the focused client is tiled or there is none; the
region the frame is clamped to; and the group it belongs to.  Keyboard focus is what says
which window a key means, so a key that nudges a floating window works on the window the
person is looking at rather than on whichever floating window a pointer touched last, and
the group is what says which other windows it can line up with."
  (let ((slot (window-movable-floating-slot
               (first (cf:compositor-focus-stack compositor)) compositor)))
    (when slot
      (destructuring-bind (region group frame) slot
        (values frame region group)))))

(defun floating-frame-current-rect (group frame region)
  "The rectangle GROUP's layout currently draws FRAME with, as (X Y WIDTH HEIGHT).

A frame that has only just joined a :floating layout may have no FRAME-RECT yet and is
still cascaded on screen; this asks WORKSPACE-FRAME-RECTS, which the drawing also reads,
so a key that nudges the window starts from the pixels the person is looking at."
  (let ((entry (find frame
                     (workspace-frame-rects group
                                            (region-x region) (region-y region)
                                            (region-width region) (region-height region))
                     :key #'first :test #'eq)))
    (when entry (rest entry))))

(defun move-floating (direction &key (step +floating-nudge-step+) (snap t) grid
                                  (compositor *compositor*))
  "Move the focused floating window STEP pixels in DIRECTION and return its rectangle.

DIRECTION is :LEFT, :RIGHT, :UP or :DOWN, and STEP is a whole number of pixels.  The
window moves by translating, so its size is untouched, and it stays inside its region
however far it is nudged.  With SNAP true -- the default -- a window that comes within
+FLOATING-RESIZE-TOLERANCE+ of the region's edge, or of another window's edge, lands on
that line while moving towards it: flush against a neighbour, or in line with one, so one
key press can mean flush against that window without the person counting pixels.  GRID, a
whole number of pixels, adds a grid, measured from the region's origin, for a window with
no neighbour to line up with; a window edge and the region's edge win over it.  SNAP NIL
moves by exactly STEP, every time.  The region is the one the window already lives in, not
the focused region, because a floating window cannot be pushed out of the region that
holds it.

Returns the rectangle the window now has, or NIL when the focused client is not a
floating window, so a binding that moves one is harmless while a tile has the focus."
  (multiple-value-bind (frame region group) (focused-floating-frame compositor)
    (let ((before (and frame (or (frame-rect frame)
                                 (floating-frame-current-rect group frame region)))))
      (when before
        (let* ((dx (ecase direction (:left (- step)) (:right step) ((:up :down) 0)))
               (dy (ecase direction (:up (- step)) (:down step) ((:left :right) 0)))
               (moved (move-floating-rect before dx dy region))
               (rect (if snap
                         (snap-moved-rect moved before (direction-edge direction) region
                                          (floating-neighbours group frame region)
                                          :grid grid)
                         moved)))
          (setf (frame-rect frame) rect)
          (apply-layout compositor)
          rect)))))

(defun resize-floating (direction &key (step +floating-nudge-step+) (snap t) grid
                                     (compositor *compositor*))
  "Grow the focused floating window STEP pixels towards DIRECTION and return its rect.

DIRECTION names the edge that moves -- :LEFT, :RIGHT, :UP or :DOWN -- so the opposite
edges stay where they are, which is the same gesture the pointer makes from an edge.  A
negative STEP shrinks from that edge, so (RESIZE-FLOATING :LEFT :STEP -20) pulls the
left side in by twenty pixels.  The region, the smallest size and the snapping are the
same as MOVE-FLOATING's, applied to the edge that moved: a resize may land flush against
another window, in line with one, or on the grid GRID names.

Returns the rectangle the window now has, or NIL when the focused client is not a
floating window."
  (multiple-value-bind (frame region group) (focused-floating-frame compositor)
    (let ((before (and frame (or (frame-rect frame)
                                 (floating-frame-current-rect group frame region)))))
      (when before
        (let* ((dx (ecase direction (:left (- step)) (:right step) ((:up :down) 0)))
               (dy (ecase direction (:up (- step)) (:down step) ((:left :right) 0)))
               (resized (resize-floating-rect before (list (direction-edge direction))
                                              dx dy region))
               (rect (if snap
                         (snap-resized-rect resized before (direction-edge direction) region
                                            (floating-neighbours group frame region)
                                            :grid grid)
                         resized)))
          (setf (frame-rect frame) rect)
          (apply-layout compositor)
          rect)))))

;;; ---------------------------------------------------------------------------
;;; What the pointer looks like
;;;
;; A ring around a line or a window edge is a promise about the next press, so the picture
;; is chosen from the same hit tests the press uses: no second idea of where a boundary is.
;; ---------------------------------------------------------------------------

(defun cursor-shape-at (compositor x y &key frames)
  "The shape the pointer should have at (X, Y): the gesture under it, or :ARROW.

A floating window is over the tiles, so its edges are asked first: a corner is a diagonal
arrow, one edge its axis, and the body of the window the four-way move arrow.  A boundary
line is a resize arrow on its axis.  Anything else is the arrow, because the press there
belongs to the client.  FRAMES, when given, is the list SHOWN-FRAMES returned for the
caller's event."
  (let ((floating (floating-frame-at compositor x y :frames frames)))
    (if floating
        (cursor-shape-for-edges (floating-edges (getf floating :rect) x y))
        (let ((boundary (boundary-at compositor x y)))
          (if boundary
              (cursor-shape-for-axis (getf boundary :axis))
              :arrow)))))

(defun title-bar-button-at (compositor x y &key frames)
  "The frame and kind of the title-bar button under (X, Y), or NIL.

Only the Shown frames are tested, like TAB-AT, and the topmost frame whose drawn button
contains the point wins.  The rectangles come from the last drawing's geometry, so a
button cannot look one size and be hit at another.  Returns two values: FRAME and KIND."
  (let* ((frames (or frames (shown-frames compositor)))
         (record (topmost-shown-frame
                  compositor frames
                  (lambda (record)
                    (frame-title-bar-button-at (getf record :frame) x y)))))
    (when record
      (let ((frame (getf record :frame)))
        (values frame (frame-title-bar-button-at frame x y))))))

(defun same-title-bar-button-p (a b)
  "True when A and B name the same (FRAME . KIND) button, or are both NIL."
  (or (and (null a) (null b))
      (and a b (eq (car a) (car b)) (eq (cdr a) (cdr b)))))

(defun set-frame-button-nodes (compositor frame hovered pressed)
  "Record HOVERED and PRESSED button kinds on FRAME's decoration nodes and redraw.

A frame that has never been drawn has no nodes to update; the next sync reads the
state when it draws.  Redrawing uses the stored rectangle and decoration, so a hover
change repaints the bar rather than laying the screen out again."
  (let ((nodes (and frame (frame-decoration-nodes frame))))
    (when nodes
      (setf (frame-decoration-nodes-hovered-button nodes) hovered
            (frame-decoration-nodes-pressed-button nodes) pressed)
      (resync-frame-decoration frame compositor))))

(defun update-title-bar-button-hover (compositor)
  "Update COMPOSITOR's hovered title-bar button for the pointer and return it.

Only a change in the (FRAME . KIND) under the pointer redraws the affected frames, so
ordinary motion across a bar does not resync every decoration."
  (let* ((x (cf:compositor-cursor-x compositor))
         (y (cf:compositor-cursor-y compositor))
         (hit (and x y (multiple-value-list (title-bar-button-at compositor x y))))
         (new (and hit (cons (first hit) (second hit))))
         (old (compositor-hovered-title-bar-button compositor)))
    (unless (same-title-bar-button-p old new)
      (setf (compositor-hovered-title-bar-button compositor) new)
      (dolist (frame (remove-duplicates
                      (remove nil (list (car old) (car new))) :test #'eq))
        (let ((hovered (and (eq frame (car new)) (cdr new)))
              (pressed (and (eq frame (car (compositor-pressed-title-bar-button
                                           compositor)))
                            (cdr (compositor-pressed-title-bar-button compositor)))))
          (set-frame-button-nodes compositor frame hovered pressed))))
    new))

(defun set-title-bar-button-pressed (compositor value)
  "Set COMPOSITOR's pressed title-bar button to VALUE, a (FRAME . KIND) or NIL.

Updates the hover and pressed kinds on the frame's nodes so the symbol can appear and
recolour while the button is held, and redraws the affected frame."
  (let ((old (compositor-pressed-title-bar-button compositor)))
    (unless (same-title-bar-button-p old value)
      (setf (compositor-pressed-title-bar-button compositor) value)
      (dolist (frame (remove-duplicates
                      (remove nil (list (car old) (car value))) :test #'eq))
        (let ((hovered (and (eq frame (car (compositor-hovered-title-bar-button
                                           compositor)))
                            (cdr (compositor-hovered-title-bar-button compositor))))
              (pressed (and (eq frame (car value)) (cdr value))))
          (set-frame-button-nodes compositor frame hovered pressed))))
    value))

(defun window-fixed-size-p (window)
  "True when WINDOW's client gave both a maximum width and height.

A fixed-size window has no maximized state to take, so its title-bar maximize button is
disabled as Umbriel's is."
  (multiple-value-bind (minimum-width minimum-height maximum-width maximum-height)
      (window-size-hints window)
    (declare (ignore minimum-width minimum-height))
    (and (integerp maximum-width) (plusp maximum-width)
         (integerp maximum-height) (plusp maximum-height))))

(defun title-bar-button-enabled-p (frame kind)
  "True when title-bar button KIND may act on FRAME's shown client."
  (let ((client (frame-shown-client frame)))
    (and client
         (not (and (eq kind :maximize) (window-fixed-size-p client))))))

(defun activate-title-bar-button (compositor frame kind)
  "Run the action of title-bar button KIND on FRAME's shown client.

Close asks the client to close, minimize takes it out of the arrangement and maximize
toggles the frame's maximized state.  Disabled buttons do nothing and a frame whose
client has gone is ignored.  Returns the action's answer, or NIL."
  (let ((client (frame-shown-client frame)))
    (when (and client (title-bar-button-enabled-p frame kind))
      (case kind
        (:close (close-window :window client :compositor compositor))
        (:minimize (minimize-window client compositor))
        (:maximize (if (frame-maximized-p frame)
                       (unmaximize-window client compositor)
                       (maximize-window client compositor)))))))

(defun update-cursor-shape (compositor)
  "Show the shape the gesture under the pointer would use, and return it.

With the drag modifier held the shape is the one CURSOR-SHAPE-AT finds -- a floating
window's body or edges, or a boundary line.  Without it only the chrome the compositor
drew can promise a press: a floating frame's bar is the move arrow and its border or edge
its resize arrow, while the client's own pixels stay the client's, so the arrow is the
honest shape there (D159).  With :TILED-EDGE-RESIZE the tiled edge band also shows its
resize arrow (D337).  A title-bar button keeps the arrow because it acts rather than
dragging, and nothing under the pointer is the arrow."
  (let* ((x (cf:compositor-cursor-x compositor))
         (y (cf:compositor-cursor-y compositor))
         (frames (shown-frames compositor)))
    (set-cursor-shape
     (if (drag-modifier-p compositor)
         (cursor-shape-at compositor x y :frames frames)
         (if (and x y (title-bar-button-at compositor x y :frames frames))
             :arrow
             (let ((chrome (frame-chrome-hit compositor x y :frames frames)))
               (cond ((and (null chrome) x y
                           (tiled-edge-at compositor x y :frames frames))
                      (cursor-shape-for-axis
                       (getf (tiled-edge-at compositor x y :frames frames) :axis)))
                     ((null chrome) :arrow)
                     ((eq (getf chrome :mode) :resize)
                      (cursor-shape-for-edges (getf chrome :edges)))
                     ((eq (getf chrome :mode) :move) :move)
                     (t :arrow)))))
     compositor)))

(defmethod cf:on-pointer-motion ((compositor rattoon-compositor))
  "A motion over a boundary or a floating edge shows what the press would do.

The shape is decided before the seat hears the motion, so the picture and the hit test
that a press would use are the same arithmetic.  The keys decide the modifier, and a
modifier pressed while the pointer rests does not reach here: the shape changes on the
next motion, which is the event a person produces before pressing anyway.  The
hovered title-bar button is updated first so a hover glyph is drawn with the same
geometry the press will use."
  (update-title-bar-button-hover compositor)
  (update-cursor-shape compositor))

(defmethod cf.grab:grab-motion :before ((grab boundary-grab) x y)
  "A boundary drag keeps its arrow while the button is down, modifier or no modifier."
  (declare (ignore x y))
  (set-cursor-shape (cursor-shape-for-axis (getf (boundary-grab-boundary grab) :axis))
                    (boundary-grab-compositor grab)))

(defmethod cf.grab:grab-motion :before ((grab floating-grab) x y)
  "A floating drag keeps the shape it started with: the move arrow or the corner's."
  (declare (ignore x y))
  (set-cursor-shape (if (eq (floating-grab-mode grab) :move)
                        :move
                        (cursor-shape-for-edges (floating-grab-edges grab)))
                    (floating-grab-compositor grab)))

(defmethod cf.grab:grab-ended :after ((grab boundary-grab) reason)
  "When a boundary drag ends, the pointer goes back to what it is over now.

The release is consumed by the grab, so ON-POINTER-BUTTON never sees it; this is where
the arrow, or the shape the pointer would have without a drag, comes back."
  (declare (ignore reason))
  (update-cursor-shape (boundary-grab-compositor grab)))

(defmethod cf.grab:grab-ended :after ((grab floating-grab) reason)
  "A floating drag's release settles a physics sheet and asks the pointer what it is over.

The pending :WINDOW-DRAG-TOGGLE target, if any, applies before the physics settles so a
drop as tiled works from the frame the grab carried (D337)."
  (declare (ignore reason))
  (let ((compositor (floating-grab-compositor grab)))
    (apply-drag-toggle compositor grab)
    (end-frame-drag-opacity (floating-grab-frame grab))
    (physics-release (floating-grab-physics grab))
    (update-cursor-shape compositor)))

(defmethod cf:on-pointer-button ((compositor rattoon-compositor) button state)
  "A press on a tab or a frame's chrome chooses it; a drag moves or resizes a floating window.

A press on a tab is the bar's: it selects the client whose tab it landed on, whether or
not a modifier is held, because the bar is chrome rather than a client's pixels.  A press
on a frame's title bar focuses its window and raises it, and on a floating window starts a
drag that moves it -- that gesture needs no modifier because the bar is the compositor's
own chrome.  A press on a floating frame's border or edge resizes it without a modifier
too.  With the drag modifier held, the whole floating frame -- one in the group's floating
list or one the :floating layout keeps at its own rectangle -- moves, or resizes within
eight pixels of an edge, and a boundary line behind it resizes the two sides; the floating
window is drawn over the tiles, so it hears the press before a line behind it does.  The
press that starts a drag is consumed, and so is the release: the grab owns the pointer
until then, which is why a client never sees a press it should not act on.  A press on a
client's pixels without the modifier takes the framework's path -- focus what is under the
pointer and let the client hear the click.  A drag-and-drop in flight owns the pointer,
so the press belongs to the drag that is carrying something.  With SET-TABS
:MIDDLE-CLICK-CLOSES, a middle press on a tab slot asks that tab's client to close
instead of reaching the window underneath.

[TILED-EDGE-RESIZE] turns a left press on a tiled boundary into a boundary drag and a
second click on the same gap equalises the two sides; [WINDOW-DRAG-TOGGLE] lets the other
main button change a move drag's drop target; [MOD-RIGHT-DOUBLE-CLICK] gives a second
Mod+right click its maximize action while the first waits eight pixels before resizing
(D337)."
  ;; A press on a tab is chrome's, before any gesture: it chooses the tab the pointer
  ;; names, the same operation a key does, and the client never sees the click.  A middle
  ;; press on a slot is also chrome's when the session asked for close-on-middle-click.
  ;; One shown-frame list answers every hit test in this press.
  (let ((*pointer-focus-in-progress* t))
    ;; A swallowed release belongs to a press a policy consumed without a grab.
    (let ((swallowed (compositor-swallowed-pointer-buttons compositor)))
      (when (and (eq state :released) (member button swallowed))
        (setf (compositor-swallowed-pointer-buttons compositor)
              (remove button swallowed))
        (return-from cf:on-pointer-button t)))
    (let* ((drag-active (srv:data-drag-active-p (cf:compositor-seat compositor)))
           (press-p (and (eq button :left) (eq state :pressed) (not drag-active)))
           (middle-press-p (and (eq button :middle) (eq state :pressed)
                                (not drag-active)))
           (right-press-p (and (eq button :right) (eq state :pressed)
                               (not drag-active)))
           (modified (drag-modifier-p compositor))
           (button-release-p
             (and (eq button :left) (eq state :released)
                  (compositor-pressed-title-bar-button compositor)))
           (hit-p (or press-p middle-press-p button-release-p right-press-p))
           (x (and hit-p (cf:compositor-cursor-x compositor)))
           (y (and hit-p (cf:compositor-cursor-y compositor)))
           (frames (and hit-p (shown-frames compositor))))
      ;; Mod+right is the resize gesture; with :MOD-RIGHT-DOUBLE-CLICK :MAXIMIZE a
      ;; second click within 300 ms and 8 px toggles maximize instead (D337).
      (when (and right-press-p modified x y)
        (let ((window (mod-right-window-at compositor x y :frames frames)))
          (when window
            (multiple-value-bind (group region frame)
                (window-context window compositor)
              (declare (ignore region))
              (when (and group frame)
                (let ((node (scene-node window)))
                  (when node (cf:raise-window-with-popups compositor node)))
                (focus-change group window compositor :reason :pointer)
                (if (eq (compositor-mod-right-double-click compositor) :maximize)
                    (let* ((last (compositor-last-mod-right-click compositor))
                           (now (ffi:monotonic-seconds)))
                      (if (and last (eq (fourth last) window)
                               (<= (- now (first last)) 0.3d0)
                               (<= (+ (* (- x (second last)) (- x (second last)))
                                      (* (- y (third last)) (- y (third last))))
                                   64))
                          (progn
                            (setf (compositor-last-mod-right-click compositor) nil)
                            (swallow-pointer-button compositor :right)
                            (if (frame-maximized-p frame)
                                (unmaximize-window window compositor)
                                (maximize-window window compositor))
                            (update-cursor-shape compositor)
                            (return-from cf:on-pointer-button t))
                          (progn
                            (setf (compositor-last-mod-right-click compositor)
                                  (list now x y window))
                            (let ((target (mod-right-resize-target
                                           compositor window x y :frames frames)))
                              (when target
                                (cf:start-grab
                                 compositor
                                 (make-instance 'pending-mod-right-grab
                                                :compositor compositor
                                                :window window
                                                :kind (getf target :kind)
                                                :floating (and (eq (getf target :kind)
                                                                   :floating)
                                                               target)
                                                :boundary (getf target :boundary)
                                                :start-x x :start-y y
                                                :button #x111))
                                (return-from cf:on-pointer-button t)))
                            (swallow-pointer-button compositor :right)
                            (return-from cf:on-pointer-button t))))
                    (progn
                      (when (begin-mod-right-resize compositor x y :frames frames)
                        (return-from cf:on-pointer-button t))
                      (swallow-pointer-button compositor :right)
                      (return-from cf:on-pointer-button t))))))))
      (when button-release-p
        (let* ((pressed (compositor-pressed-title-bar-button compositor))
               (frame (car pressed))
               (kind (cdr pressed)))
          (set-title-bar-button-pressed compositor nil)
          (multiple-value-bind (hit-frame hit-kind)
              (title-bar-button-at compositor x y :frames frames)
            (when (and (eq hit-frame frame) (eq hit-kind kind))
              (activate-title-bar-button compositor frame kind)))
          (update-title-bar-button-hover compositor)
          (update-cursor-shape compositor)
          (return-from cf:on-pointer-button t)))
      (when press-p
        (multiple-value-bind (frame kind) (title-bar-button-at compositor x y :frames frames)
          (when (and frame kind)
            (set-title-bar-button-pressed compositor (cons frame kind))
            (return-from cf:on-pointer-button t))))
      (when middle-press-p
        (multiple-value-bind (frame client)
            (tab-at compositor x y :frames frames :slots-only t)
          (when (and frame client
                     (workspace-tab-option (frame-workspace frame compositor)
                                           :middle-click-closes compositor))
            (close-window :window client :compositor compositor)
            (return-from cf:on-pointer-button t))))
      (when press-p
        (multiple-value-bind (frame client) (tab-at compositor x y :frames frames)
          (when frame
            (select-tab frame client compositor :reason :pointer)
            (return-from cf:on-pointer-button t))))
      ;; A modifier-free press on a tiled edge starts its boundary drag, or a second
      ;; click on the same gap equalises the two sides (D337).
      (when (and press-p (not modified) (compositor-tiled-edge-resize compositor))
        (let ((boundary (and (null (frame-chrome-hit compositor x y :frames frames))
                             (tiled-edge-at compositor x y :frames frames))))
          (when boundary
            (let* ((now (ffi:monotonic-seconds))
                   (last (compositor-last-tiled-edge-click compositor))
                   (key (boundary-key boundary)))
              (if (and last (equal (fourth last) key)
                       (<= (- now (first last)) 0.3d0)
                       (<= (+ (* (- x (second last)) (- x (second last)))
                              (* (- y (third last)) (- y (third last))))
                           64))
                  (progn
                    (setf (compositor-last-tiled-edge-click compositor) nil)
                    (even-out-boundary compositor boundary)
                    (swallow-pointer-button compositor :left)
                    (update-cursor-shape compositor)
                    (return-from cf:on-pointer-button t))
                  (progn
                    (setf (compositor-last-tiled-edge-click compositor)
                          (list now x y key))
                    (begin-boundary-grab compositor boundary x y)
                    (return-from cf:on-pointer-button t)))))))
      (prog1
          (if press-p
              (let* ((floating (floating-frame-at compositor x y :frames frames))
                     (chrome (and (not modified)
                                  (frame-chrome-hit compositor x y :frames frames))))
                (cond
                  ((and modified floating)
                   (begin-floating-grab compositor floating x y)
                   t)
                  ((and modified (not floating))
                   (let ((boundary (boundary-at compositor x y)))
                     (if boundary
                         (progn (begin-boundary-grab compositor boundary x y) t)
                         (call-next-method))))
                  (chrome
                   (press-frame-chrome compositor chrome x y))
                  (t (call-next-method))))
              (call-next-method))
        ;; A press can change the keyboard focus without going through any command: the
        ;; framework's click-to-focus runs inside CALL-NEXT-METHOD, and a command is not on
        ;; that path.  Reconcile the model and the screen here, where every press passes.
        (when (eq state :pressed)
          (reconcile-focus compositor))
        ;; A release ends the drag, so the picture goes back to what the pointer is over now;
        ;; a press that started a drag keeps the shape it started with.
        (when (eq state :released)
          (update-cursor-shape compositor))))))

(defun end-grab (&optional (compositor *compositor*))
  "End the pointer interaction COMPOSITOR is in and return true when one ended.

This is the command a binding gives a drag a way out of, because the default bindings
leave Escape to the clients:
(define-key \"Super+Escape\" (end-grab)).  It ends any grab, not only a boundary drag, since
cancelling the mouse is what a person means by it."
  (and compositor (cf:end-active-grab compositor :reason :requested)))

;;; ---------------------------------------------------------------------------
;;; Configuring the drag gesture
;;; ---------------------------------------------------------------------------

(defun set-drag-modifier (modifier)
  "Set the modifier that turns a press into a drag: :super, :alt or :ctrl.

Returns the mask it installed.  The modifier is read by the press, the floating grab,
the boundary grab and the gesture cursor shape alike, so one call changes the whole
gesture."
  (let* ((compositor (config-compositor))
         (mask (drag-modifier-mask (config-keyword modifier))))
    (unless mask
      (error "~S is not a drag modifier; write :super, :alt or :ctrl" modifier))
    (setf (compositor-drag-modifier compositor) mask)
    mask))
