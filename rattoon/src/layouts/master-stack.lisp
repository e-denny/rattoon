;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Master and stack: a column of masters on one side, a stack of the rest beside it.
;;;;
;;;; The frames are taken in layout order and tiled in two columns, so the group's frame
;;;; tree is irrelevant here: a hand-made split does not survive a switch to this layout,
;;;; which is the price of a layout that arranges by position rather than by structure.
;;;; An empty frame takes a slot like any other, which is what lets a user lay out slots
;;;; before launching anything.

(in-package #:cl-user)

(in-package #:rattoon)

(defclass master-stack (layout)
  ((master-count :initarg :master-count :initform 1 :accessor master-count)
   (master-ratio :initarg :master-ratio :initform 0.55 :accessor master-ratio)
   (position :initarg :position :initform :left :accessor master-position)
   (new-on-top :initarg :new-on-top :initform nil :accessor master-new-on-top)
   (new-becomes-master :initarg :new-becomes-master :initform nil
                       :accessor master-new-becomes-master))
  (:documentation
   "A column of masters and a stack of the rest, with the masters left, right or centred.

MASTER-COUNT is how many frames the master column holds, and stops at the number of
frames there are: a group with one frame is one full-height column, whatever the count
says.  MASTER-RATIO is the master column's share of the width, between 0 and 1, and
applies only while a stack exists.

POSITION places the master column on the :LEFT (the default, preserving rattoon's
picture), on the :RIGHT, or in the :CENTER with the stack split into two side columns.
NEW-ON-TOP puts a new stack frame at the top of the stack instead of appending it, and
NEW-BECOMES-MASTER puts a new frame at the head of the master column, moving the old
last master into the stack."))

(defun make-master-stack-layout (&key (master-count 1) (master-ratio 0.55)
                                      (gap 0) (margin 0) (position :left)
                                      (new-on-top nil) (new-becomes-master nil))
  "A master-and-stack layout with the given parameters.

MASTER-COUNT defaults to 1 and must be at least 1.  MASTER-RATIO defaults to 0.55 and
is clamped to the range 0.1 to 0.9, which keeps both columns usable at any region
size.  POSITION is :LEFT, :RIGHT or :CENTER.  NEW-ON-TOP puts new stack frames at the
top of the stack, and NEW-BECOMES-MASTER puts them in the master column first.  GAP
and MARGIN default to 0 and must not be negative.  Returns the layout."
  (unless (and (integerp master-count) (plusp master-count))
    (error "MASTER-COUNT must be a positive integer, not ~S" master-count))
  (unless (and (numberp gap) (not (minusp gap)) (integerp gap))
    (error "GAP must be a non-negative integer, not ~S" gap))
  (unless (and (integerp margin) (not (minusp margin)))
    (error "MARGIN must be a non-negative integer, not ~S" margin))
  (let ((position (or (parse-master-position-value position)
                      (error ":position must be :left, :center or :right, not ~S"
                             position))))
    (make-instance 'master-stack
                   :name :master
                   :master-count master-count
                   :master-ratio (max 0.1 (min 0.9 master-ratio))
                   :position position
                   :new-on-top (and new-on-top t)
                   :new-becomes-master (and new-becomes-master t)
                   :gap gap
                   :margin margin)))

(defun master-stack-master-count (layout group)
  "How many masters GROUP's master column holds: its own setting, else the layout's.

Each workspace owns its layout object (D148, D342), so a count a user changed for one
workspace is stored on the workspace; the layout's value is what a workspace inherits
when it has said nothing."
  (or (workspace-layout-setting group :master-count) (master-count layout)))

(defun master-stack-master-ratio (layout group)
  "GROUP's master column share: its own setting, else the layout's.

The same reason as MASTER-STACK-MASTER-COUNT: a ratio dragged in one workspace must not
move the divider in every other workspace."
  (or (workspace-layout-setting group :master-ratio) (master-ratio layout)))

(defun master-stack-rects (layout x y width height count
                           &key (ratio (master-ratio layout))
                                (masters (master-count layout))
                                (position (master-position layout)))
  "COUNT rectangles in the master and stack columns inside X, Y, WIDTH, HEIGHT.

RATIO is the master column's share and MASTERS how many windows it holds; both default
to the layout's own and are passed explicitly when a group has its own (D152).  This is
the arithmetic behind both LAYOUT-RECTANGLES and LAYOUT-FRAME-RECTS, written once so a
count and a frame list cannot disagree.  POSITION places the master column left, right
or centred; a centred arrangement splits the stack into two equal side columns, with
the first stack frames on the left and any extra frame on the right."
  (when (plusp count)
    (multiple-value-bind (x y width height)
        (inset-rect x y width height (layout-margin layout))
      (let* ((gap (layout-gap layout))
             (masters (min masters count))
             (stacked (- count masters))
             (inner-width (max 1 (- width (* gap (if (zerop stacked) 0
                                                      (if (eq position :center) 2 1))))))
             (master-width
               (cond
                 ((zerop stacked) inner-width)
                 ((eq position :center)
                  (max 1 (min (max 1 (- inner-width 2))
                              (floor (* inner-width ratio)))))
                 (t (max 1 (min (1- inner-width)
                                (floor (* inner-width ratio)))))))
             (stack-width (if (zerop stacked) 0 (- inner-width master-width)))
             (left-count (if (eq position :center) (floor stacked 2) stacked))
             (right-count (if (eq position :center) (- stacked left-count) 0))
             (left-width (if (eq position :center)
                             (max 1 (floor (- inner-width master-width) 2))
                             stack-width))
             (right-width (if (eq position :center)
                              (max 1 (- inner-width master-width left-width))
                              stack-width)))
        (labels ((tile-column (column-x column-width column-count)
                   (loop for tile-height in (tile-sizes height column-count gap)
                         for column-y = y then (+ column-y tile-height gap)
                         collect (list column-x column-y column-width tile-height)))
                 (master-x ()
                   (cond
                     ((zerop stacked) x)
                     ((eq position :left) x)
                     ((eq position :right) (+ x stack-width gap))
                     (t (+ x left-width gap))))
                 (right-x ()
                   (if (eq position :center)
                       (+ x left-width gap master-width gap)
                       (+ x master-width gap))))
          (cond
            ((zerop stacked)
             (tile-column x inner-width masters))
            ((eq position :center)
             (append (tile-column (master-x) master-width masters)
                     (tile-column x left-width left-count)
                     (tile-column (right-x) right-width right-count)))
            ((eq position :right)
             (append (tile-column (master-x) master-width masters)
                     (tile-column x stack-width stacked)))
            (t
             (append (tile-column (master-x) master-width masters)
                     (tile-column (right-x) stack-width stacked)))))))))

(defmethod layout-rectangles ((layout master-stack) width height count)
  "Lay COUNT windows out in a master column and a stack column.

WIDTH and HEIGHT are the workspace area's size in layout coordinates.  The first
MASTER-COUNT windows fill the master column from the top down; the remaining windows
fill the stack column beside it.  With no stack the master column takes the whole
width, and MASTER-RATIO has no effect.  Returns the list of (X Y WIDTH HEIGHT)
rectangles described by LAYOUT-RECTANGLES."
  (master-stack-rects layout 0 0 width height count))

(defmethod layout-frame-rects ((layout master-stack) group x y width height)
  "Tile GROUP's frames in a master column and a stack column inside the region.

The frames are taken in layout order, so the tree's shape does not matter; an empty
frame takes a slot like any other, which is what lets a user arrange slots before
launching anything."
  (let ((frames (container-frames (workspace-frames group))))
    (pair-frames-with-rects
     frames
     (master-stack-rects layout x y width height (length frames)
                         :ratio (master-stack-master-ratio layout group)
                         :masters (master-stack-master-count layout group)
                         :position (master-position layout)))))

(defmethod layout-insertion-index ((layout master-stack) group)
  "Where a new MASTER-STACK frame goes in layout order.

NEW-BECOMES-MASTER puts it at the front, so it is the first master and the old last
master becomes the first stack frame.  Otherwise NEW-ON-TOP puts it immediately after
the masters, at the top of the stack; the default appends it at the end.  A group with
no stack yet keeps appending until there is a stack to put a frame on top of."
  (let ((count (container-frame-count (workspace-frames group))))
    (cond
      ((master-new-becomes-master layout) 0)
      ((master-new-on-top layout)
       (min count (master-stack-master-count layout group)))
      (t nil))))

(defmethod layout-boundaries ((layout master-stack) group x y width height)
  "The master column's divider(s), when there is a stack to divide off.

With no stack the master column takes the whole width and there is no line: the edge of
the region is not a division between two windows.  LEFT has one line at the master's
right edge, RIGHT one at its left edge, and CENTER both edges; the position is computed
with the same arithmetic LAYOUT-FRAME-RECTS uses -- the group's own ratio and count
included -- so the line is where the master column actually ends, and with a gap it
sits in the middle of the gap.  Dragging it writes the group's :MASTER-RATIO setting,
not the layout's, so it changes this group only (D152)."
  (let* ((frames (container-frames (workspace-frames group)))
         (count (length frames))
         (masters (min (master-stack-master-count layout group) count))
         (position (master-position layout))
         (ratio (master-stack-master-ratio layout group)))
    (when (> count masters)
      (multiple-value-bind (x y width height)
          (inset-rect x y width height (layout-margin layout))
        (let* ((gap (layout-gap layout))
               (columns (if (eq position :center) 3 2))
               (inner-width (max 1 (- width (* gap (1- columns)))))
               (master-width
                 (cond
                   ((eq position :center)
                    (max 1 (min (max 1 (- inner-width 2))
                                (floor (* inner-width ratio)))))
                   (t (max 1 (min (1- inner-width)
                                  (floor (* inner-width ratio)))))))
               (stack-width (if (eq position :center) 0 (- inner-width master-width)))
               (left-width (if (eq position :center)
                               (max 1 (floor (- inner-width master-width) 2))
                               stack-width))
               (half-gap (floor gap 2)))
          (flet ((line (pos ratio-base ratio-scale)
                   (list :kind :master-ratio :target group :axis :x
                         :origin x :extent inner-width
                         :ratio-base ratio-base :ratio-scale ratio-scale
                         :position (+ x pos half-gap)
                         :start y :length height)))
            (ecase position
              (:left
               (list (line (+ master-width) 0 1)))
              (:right
               (list (line stack-width 1 -1)))
              (:center
               (list (line left-width 1 -2)
                     (line (+ left-width gap master-width) -1 2))))))))))

(define-layout :master (options)
  "Masters on one side, a stack beside them (:MASTER and :MASTER-STACK)."
  (make-master-stack-layout :master-count (getf options :master-count 1)
                            :master-ratio (getf options :master-ratio 0.55)
                            :position (getf options :position :left)
                            :new-on-top (getf options :new-on-top nil)
                            :new-becomes-master (getf options :new-becomes-master nil)
                            :gap (getf options :gaps 0)
                            :margin (getf options :margin 0)))

(define-layout :master-stack (options)
  "Masters on one side, a stack beside them (:MASTER and :MASTER-STACK)."
  (make-master-stack-layout :master-count (getf options :master-count 1)
                            :master-ratio (getf options :master-ratio 0.55)
                            :position (getf options :position :left)
                            :new-on-top (getf options :new-on-top nil)
                            :new-becomes-master (getf options :new-becomes-master nil)
                            :gap (getf options :gaps 0)
                            :margin (getf options :margin 0)))
