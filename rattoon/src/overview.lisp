;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The overview: every workspace of every output as a tile, drawn over the screen.
;;;;
;;;; D146 made the overview a computed view -- OVERVIEW, OVERVIEW-FRAMES and the three
;;;; commands -- and left the drawing for later.  This is the drawing, and it keeps the
;;;; same rule: nothing is stored.  The tiles are computed from the model each time the
;;;; overview opens, so they cannot be stale; what is kept is only the overlay's nodes and
;;;; the selection, which are what a person is looking at.
;;;;
;;;; A tile is one workspace of one output: a workspace that is not selected is drawn
;;;; too, which is the point of an overview -- it is how a workspace on another output or
;;;; another workspace of this output is reached without switching to it first.  Inside a
;;;; tile the workspace's own arrangement is scaled into the tile, so the picture says how
;;;; the workspace arranges, not only that it exists.  The old region tree was removed in
;;;; D342.
;;;;
;;;; The overlay is the framework's: a second root above every window and below the cursor,
;;;; never hit-tested.  Its background is opaque, so the windows under it are culled out of
;;;; the frame rather than painted over, and no window policy has to know it is up.  Keys
;;;; and the pointer reach it through the seams the framework already has for a modal
;;;; overlay (SWITCHER-KEY, ON-POINTER-BUTTON, ON-POINTER-MOTION), which is why the
;;;; overview can be modal without a new protocol.
;;;;
;;;; The pictures are snapshots: taken once, when the overview opens, at the size they are
;;;; drawn at.  A live thumbnail is the wrong answer for the reason cf.switcher records --
;;;; a client repaints when it likes, so the panel would repaint with it -- and a second
;;;; reason besides: a drag can carry a client to another tile, and the picture of it should
;;;; be the picture the person picked up.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; What it looks like
;;; ---------------------------------------------------------------------------
;;
;; The overview's colours come from the shared palette (SET-COLORS, D309), not from
;; constants here: the sheet is :OVERVIEW-BACKGROUND-TINT, a tile
;; :OVERVIEW-WORKSPACE-BACKGROUND, the frame outline :OVERVIEW-FRAME, labels
;; :TEXT-MUTED, titles :TEXT-PRIMARY, the selection ring :OVERVIEW-BADGE, the drop
;; ring :WARNING, a close box :ERROR and a drag ghost :INSERT-HINT.  The remaining
;; knobs below are pixel geometry, not colour.

(defparameter +overview-tab-height+ 8
  "The height of a stacked frame's tab strip, in layout pixels, when the frame can hold one.

Eight is a 5x7 font and a pixel of space, and a frame shorter than three strips gets none:
a strip that covers the picture would be worse than the picture.")

(defparameter +overview-gap+ 8
  "Layout pixels between two tiles and between the grid and the screen's edge.")

(defparameter +overview-label-height+ 12
  "Layout pixels at the top of a tile, where its label goes.")

(defparameter +overview-highlight-border+ 2
  "Layout pixels of ring drawn round the selected frame, so the picture does not cover it.")

(defparameter +overview-close-size+ 8
  "The side of the close box, in layout pixels.")

(defparameter +overview-drag-threshold+ 4
  "How far the pointer must move with a button down before a click becomes a drag.

A press that never leaves its own pixel is a click -- a hand is not that steady -- and a
press that moves further is carrying the window somewhere.")

(defparameter +overview-minimum-frame-size+ 6
  "A frame smaller than this in either direction is not drawn and does not take a press.

At a grid of many groups a frame can be two pixels wide, and two pixels of picture is a
smudge that would eat the presses meant for the tile.")

;;; ---------------------------------------------------------------------------
;;; Configuration
;;; ---------------------------------------------------------------------------

(defstruct (overview-settings (:constructor %make-overview-settings))
  "The overview's look and behaviour from SET-OVERVIEW (D354).

ZOOM is NIL to fit each workspace into its tile as large as the tile allows, or a
number from 0.1 to 0.75 capping the preview scale.  TITLES controls window titles and
tab labels in the tiles (workspace labels remain); CLOSE-BUTTONS controls the close
boxes drawn in frames and the press target that closes a window.  Every default
preserves the overview rattoon drew before the setter existed."
  (zoom nil)
  (titles t)
  (close-buttons t))

(setf (documentation 'overview-settings-zoom 'function)
      "The largest preview scale in the overview, or NIL to fit the tile."
      (documentation 'overview-settings-titles 'function)
      "Whether the overview draws window titles and tab labels."
      (documentation 'overview-settings-close-buttons 'function)
      "Whether overview frames draw and hit-test their close box.")

(defun overview-settings-of (compositor)
  "COMPOSITOR's OVERVIEW-SETTINGS, creating the defaults on first use.

A compositor with no overview configuration yet still has the defaults: fit the tile,
draw titles and close boxes, which is the overview rattoon had before SET-OVERVIEW."
  (if compositor
      (or (compositor-overview-settings compositor)
          (setf (compositor-overview-settings compositor)
                (%make-overview-settings)))
      (%make-overview-settings)))

;;; ---------------------------------------------------------------------------
;;; The grid
;;; ---------------------------------------------------------------------------

(defun overview-grid (count width height)
  "The columns and rows a grid of COUNT tiles uses inside WIDTH x HEIGHT, as two values.

The grid follows the screen's shape: a wider screen gets more columns than rows, so four
groups on a 16:9 screen are two by two rather than four in a row.  The ideal column count is
rounded rather than rounded up -- rounding up turns four tiles into three columns and two rows
with two holes in it -- and then it is nudged one either way when a neighbouring count divides
the tiles exactly, because a grid with no holes in it is worth a slightly less square tile: nine
groups are three by three rather than four by three with three empty cells.

A count or a screen of zero answers one tile, so a caller never divides by a grid it does not
have."
  (if (or (not (plusp count)) (not (plusp width)) (not (plusp height)))
      (values 1 1)
      (let* ((ideal (max 1 (round (sqrt (* count (/ (float width)
                                                    (float height)))))))
             (columns (or (loop for candidate in (list ideal (1- ideal) (1+ ideal))
                                when (and (plusp candidate) (zerop (mod count candidate)))
                                  return candidate)
                          ideal))
             (columns (max 1 (min count columns))))
        (values columns (ceiling count columns)))))

(defun overview-tile-rects (count width height &key (gap +overview-gap+)
                                             (axis :horizontal))
  "COUNT equal tile rectangles filling WIDTH x HEIGHT, as (X Y WIDTH HEIGHT).

The grid is centred by construction -- the margin is the same GAP on every side and
between every pair -- and the tiles are as large as that leaves.  A remainder of a few
pixels goes to the right and bottom margins rather than to one oversized tile, because a
grid whose last tile is wider than the others reads as a mistake.  AXIS is :HORIZONTAL
(the default row-major order) or :VERTICAL, which fills a column top to bottom before
moving to the next, following an output's WORKSPACE-AXIS."
  (multiple-value-bind (columns rows) (overview-grid count width height)
    (let* ((inner-width (max 1 (- width (* 2 gap) (* gap (1- columns)))))
           (inner-height (max 1 (- height (* 2 gap) (* gap (1- rows)))))
           (tile-width (max 1 (floor inner-width columns)))
           (tile-height (max 1 (floor inner-height rows)))
           (rects (loop for index below (* columns rows)
                        for column = (mod index columns)
                        for row = (floor index columns)
                        collect (list (+ gap (* column (+ tile-width gap)))
                                      (+ gap (* row (+ tile-height gap)))
                                      tile-width tile-height))))
      (if (eq axis :vertical)
          (loop for index below count
                for column = (floor index rows)
                for row = (mod index rows)
                collect (nth (+ (* row columns) column) rects))
          (subseq rects 0 (min count (length rects)))))))

(defun overview-fit (area-width area-height box-width box-height &key (max-scale 1.0))
  "The scale and offset that fit AREA-WIDTH x AREA-HEIGHT inside a box, as three values.

The scale, then the X and Y of the area's top-left corner inside the box.  The area
keeps its shape and is centred, and it is never blown up past its own size or past
MAX-SCALE (set by SET-OVERVIEW :ZOOM): a tile larger than the area it shows would turn
a small arrangement into a blurry one, and the tiles of a grid are usually smaller than
the area anyway."
  (let* ((scale (min (float (min 1.0 max-scale))
                     (/ (float (max 1 box-width)) (max 1 area-width))
                     (/ (float (max 1 box-height)) (max 1 area-height))))
         (width (round (* area-width scale)))
         (height (round (* area-height scale))))
    (values scale
            (floor (- box-width width) 2)
            (floor (- box-height height) 2))))

;;; ---------------------------------------------------------------------------
;;; The tiles
;;; ---------------------------------------------------------------------------

(defun overview-label (output workspace multiple-output-p)
  "The label of a tile: the workspace, and the output when there is more than one.

A name is the workspace's own, and a workspace made by a command may have none; the
placeholder says so rather than leaving the tile anonymous."
  (let ((name (or (workspace-name workspace) "?")))
    (if multiple-output-p
        (format nil "~A ~A" (or (output-name output) "output") name)
        name)))

(defun overview-close-rect (rect size bar)
  "The close box in RECT, SIZE pixels square, or NIL when RECT is too small for one.

SIZE is the frame's scaled share of +OVERVIEW-CLOSE-SIZE+, so the box is 2 or 3 pixels in a
dense grid instead of an eight-pixel square that fills the bar it sits in.  BAR, when the
frame draws one, is where the box goes -- inset from its right end and centred in it, which
is where a title bar's own control would be; a frame with no bar puts the box in the
picture's corner.  A box on a four-pixel picture would be all box, so a frame too small to
hold one gets none and a press there is a press on the picture."
  (destructuring-bind (x y width height) rect
    (when (and (>= width (* 3 size)) (>= height (* 2 size)))
      (if bar
          (destructuring-bind (bar-x bar-y bar-width bar-height) bar
            (list (+ bar-x (- bar-width size 1))
                  (+ bar-y (max 0 (floor (- bar-height size) 2)))
                  size size))
          (list (+ x (- width size)) y size size)))))

(defun overview-bar-font (decoration bar-height)
  "The font a frame's title is drawn with in the overview, or NIL.

A bar is scaled with its frame, so its text is too: the size in the decoration's own font
description, times the share of the bar that survived the scaling, in the decoration's own
family.  A title scaled with the picture is a smudge at a dense grid and a name at a sparse
one, which is what the screen would look like from the same distance; the alternative -- a
legible font at a fixed size -- is text that covers most of a small bar.

NIL when the bar is too short for a font at all, and NIL when the description has no size to
scale, so a caller that gets NIL draws no title rather than a wrongly sized one."
  (let* ((description (decoration-bar-font decoration))
         (space (and description (position #\Space description :from-end t))))
    (when space
      (let ((family (subseq description 0 space))
            (size (parse-integer description :start (1+ space) :junk-allowed t))
            (bar (decoration-bar-height decoration)))
        (when (and size (plusp size) (plusp bar) (>= bar-height 3))
          (format nil "~A ~D" family
                  (max 1 (round (* size bar-height) bar))))))))

(defun overview-frame-title (client)
  "CLIENT's title, or NIL when it has none to show."
  (let ((title (and client (surface-title client))))
    (and title (plusp (length title)) title)))

(defun overview-tab-rects (rect clients shown)
  "One segment per client of a stacked frame, along the bottom of RECT, or NIL.

The strip is where a tab is visible and clickable: the shown client's segment is marked so
the picture above it reads as that client's, and a press on another segment chooses that
client.  A frame with one client has nothing to choose and gets no strip; a frame too small
or too narrow for a readable one gets none either, for the same reason a frame that scaled
away is not drawn."
  (destructuring-bind (x y width height) rect
    (let ((count (length clients))
          (strip (min +overview-tab-height+ (floor height 3))))
      (when (and (> count 1) (>= strip 4) (>= width (* 2 count)))
        (loop for client in clients
              for index from 0
              for left = (+ x (floor (* index width) count))
              for right = (+ x (floor (* (1+ index) width) count))
              collect (list :client client
                            :rect (list left (+ y (- height strip))
                                        (max 1 (1- (- right left))) strip)
                            :shown (eq client shown)))))))

(defun overview-tile-frames (workspace content rects &key (max-scale 1.0)
                                                        (close-buttons t))
  "The frames of RECTS placed inside CONTENT, one plist per frame.

RECTS is what WORKSPACE-FRAME-RECTS answers -- (FRAME X Y WIDTH HEIGHT) in the workspace's
coordinates -- and CONTENT is the part of the tile below the label.  Each plist holds the
frame, its rectangle in output coordinates, the content rectangle inside its chrome, the
bar it draws when its decoration draws one, the live clients of its stack, the client that
is its tab, and the close box, if the frame is big enough for one.

The arrangement is scaled rather than re-laid out: the workspace's own policy decided where
its frames are, and a picture that rearranged them would be a second opinion about the same
workspace."
  (let* ((area (workspace-area workspace))
         (area-x (first area))
         (area-y (second area))
         (area-width (third area))
         (area-height (fourth area)))
    (destructuring-bind (box-x box-y box-width box-height) content
      (multiple-value-bind (scale offset-x offset-y)
          (overview-fit area-width area-height box-width box-height
                        :max-scale max-scale)
        ;; The frame's chrome is scaled with the frame, which is what makes the picture
        ;; agree with the screen: a bar 26 pixels high on the screen is its own share of 26
        ;; in the tile, the client's rectangle is the one below it, and a decoration that
        ;; draws no bar leaves one rectangle with no band for a title to sit in.
        (flet ((place (rect-x rect-y rect-width rect-height)
                 (list (+ box-x offset-x (round (* scale (- rect-x area-x))))
                       (+ box-y offset-y (round (* scale (- rect-y area-y))))
                       (round (* scale rect-width))
                       (round (* scale rect-height)))))
          (loop for (frame frame-x frame-y frame-width frame-height) in rects
                for rect = (place frame-x frame-y frame-width frame-height)
                for decoration = (frame-drawing-decoration frame)
                for content-rect = (multiple-value-bind (x y width height)
                                       (frame-content-rect decoration frame-x frame-y
                                                           frame-width frame-height)
                                     (place x y width height))
                for bar = (let ((bar (frame-bar-rect decoration frame-x frame-y
                                                    frame-width frame-height)))
                            (and bar (apply #'place bar)))
                for close-size = (max 2 (round (* +overview-close-size+ scale)))
                ;; A frame that scaled away is left out rather than drawn as a sliver: it
                ;; could not be identified, so it could not be chosen on purpose.
                when (and (>= (third rect) +overview-minimum-frame-size+)
                          (>= (fourth rect) +overview-minimum-frame-size+))
                  collect (let ((clients (remove-if-not #'live-window-p (frame-stack frame)))
                                (shown (frame-shown-client frame)))
                            (list :frame frame
                                  :rect rect
                                  :content content-rect
                                  :bar bar
                                  :clients clients
                                  :shown shown
                                  :title (overview-frame-title shown)
                                  :title-font (and bar
                                                   (overview-bar-font decoration
                                                                      (fourth bar)))
                                  :tabs (overview-tab-rects rect clients shown)
                                  :close (and close-buttons clients
                                              (overview-close-rect rect close-size
                                                                   bar))))))))))

(defun overview-tile (output workspace rect index multiple-output-p
                      &key (zoom nil) (close-buttons t))
  "TILE for WORKSPACE on OUTPUT, drawn in RECT; INDEX is the tile's place in the grid.

ZOOM caps the preview scale when non-NIL, and CLOSE-BUTTONS decides whether each frame
carries a close box (D354).  Returns a plist of the output, the workspace, the label, the
tile's own rectangle, its frames, and its entries -- one per live client, in the order a
key visits them."
  (destructuring-bind (x y width height) rect
    (let* ((area (workspace-area workspace))
           (frames (overview-tile-frames
                    workspace
                    (list x (+ y +overview-label-height+)
                          width (max 1 (- height +overview-label-height+)))
                    (workspace-frame-rects workspace
                                           (first area) (second area)
                                           (third area) (fourth area))
                    :max-scale (or zoom 1.0d0)
                    :close-buttons close-buttons))
           (entries (loop for frame in frames
                          append (loop for client in (getf frame :clients)
                                       collect (list :tile index
                                                     :client client
                                                     :workspace workspace
                                                     :group workspace
                                                     :frame (getf frame :frame)
                                                     :rect (getf frame :rect))))))
      (list :output output :workspace workspace :group workspace :index index
            :label (overview-label output workspace multiple-output-p)
            :rect rect :frames frames :entries entries))))

(defun overview-layout (&optional (compositor *compositor*))
  "Every workspace of every output of COMPOSITOR as a tile, with its arrangement scaled in.

Returns a plist of :WIDTH and :HEIGHT (the screen the grid covers), :TILES in output and
workspace order, and :ENTRIES, the clients of every tile in the order the keyboard visits
them.  Empty frames are in the tiles and not in the entries, because they are drop targets
rather than choices.

Nothing here is remembered: the tiles are the model's answer computed now, which is what
keeps an overview from disagreeing with the screen (D146)."
  (let* ((width (cf:compositor-width compositor))
         (height (cf:compositor-height compositor))
         (slots (loop for output in (compositor-outputs compositor)
                      nconc (loop for workspace across (output-workspaces output)
                                  collect (list output workspace))))
         (axis (let* ((output (or (focused-output compositor)
                                  (first (compositor-outputs compositor))))
                      (axis (and output (output-workspace-axis output))))
                 (if (member axis '(:vertical :horizontal)) axis :horizontal)))
         (rects (overview-tile-rects (length slots) width height :axis axis))
         (multiple-output-p (rest (compositor-outputs compositor)))
         (settings (overview-settings-of compositor))
         (tiles (loop for (output workspace) in slots
                      for rect in rects
                      for index from 0
                      collect (overview-tile output workspace rect index
                                             multiple-output-p
                                             :zoom (overview-settings-zoom settings)
                                             :close-buttons
                                             (overview-settings-close-buttons settings)))))
    (list :width width :height height :tiles tiles
          :entries (loop for tile in tiles append (getf tile :entries)))))

;;; ---------------------------------------------------------------------------
;;; The view
;;; ---------------------------------------------------------------------------

(defstruct (overview-view (:constructor make-overview-view (compositor layout)))
  "One opening of the overview: its tiles, the selection and the overlay nodes it owns.

It exists only while the overview is up, and hiding it removes the nodes it added.  The
compositor holds it in COMPOSITOR-OVERVIEW and nothing else does.  POINTER is the press
in progress, as a plist of where it started, what it started on, and whether it has
moved far enough to be a drag.  GHOST is the footprint a drag carries under the pointer."
  (compositor nil :read-only t)
  (layout nil :read-only t)
  (index 0)
  ;; The overlay nodes each tile owns, in the grid's order, so an open/close
  ;; animation can slide the tiles without moving the background and the rings.
  (tile-nodes nil)
  (highlight nil)
  (drop nil)
  (ghost nil)
  (pointer nil))

;; A DEFSTRUCT has no per-slot documentation, so the accessors' docstrings are attached here.
(setf (documentation 'overview-view-index 'function)
      "The entry the overview's ring is on, as an index into its layout's entries."
      (documentation 'overview-view-layout 'function)
      "The grid the view drew: its tiles, each holding the entries it stands for."
      (documentation 'overview-view-ghost 'function)
      "The footprint node a drag carries under the pointer, hidden when nothing is dragged."
      (documentation 'overview-view-tile-nodes 'function)
      "The overlay nodes each tile owns, in the grid's order.")

(defun overview-view-selected (view)
  "The entry the overview's ring is on, or NIL when there is nothing to choose."
  (and view (nth (overview-view-index view) (getf (overview-view-layout view) :entries))))

;;; ---------------------------------------------------------------------------
;;; Drawing
;;; ---------------------------------------------------------------------------

(defun overview-add-rect (scene rect colour)
  "Put a filled RECT in COLOUR in SCENE's overlay and return the node."
  (destructuring-bind (x y width height) rect
    (scene:scene-add-overlay-node
     scene (scene:make-rect-node (max 1 width) (max 1 height) colour) :x x :y y)))

(defun overview-add-label (scene text x y width colour &key font)
  "Put TEXT at (X, Y), cut to WIDTH, in SCENE's overlay and return the node, or NIL.

FONT, when given, is a Pango description: the text is shaped at that size and ellipsised by
the shaper at WIDTH rather than cut for the bitmap font.  That is what a frame's title uses,
because its size belongs to the picture rather than to the font -- the tile is a smaller
screen, and the screen's title bar does not grow when the window does.

A label with no room left after the cut is not drawn: a single ellipsis says nothing that
the empty space does not."
  (let* ((cut (if font text (font:truncate-text text (max 1 width))))
         (node (if font
                   (scene:make-text-node cut :colour colour :font font
                                               :max-width (max 1 width))
                   (scene:make-text-node cut :colour colour))))
    (when (plusp (length cut))
      (scene:scene-add-overlay-node scene node :x x :y y))))

(defun overview-add-picture (scene compositor frame rect)
  "Put a snapshot of FRAME's tab into RECT, and return the node, or NIL when it has no pixels.

RECT is the frame's content rectangle -- inside its border and its bar, the rectangle the
client is configured to -- so the picture covers what the client owns and nothing the
frame draws: the bar above it keeps its title, and a frame whose decoration draws no bar
has its picture touching the border, which is what is on the screen.  The snapshot is
taken at the size the picture is drawn at, once, so drawing it later is a copy rather
than a resample.  A client with no drawable buffer -- or one that has gone between the
layout and this call -- leaves the frame's rectangle showing, which is the same picture
an empty frame has."
  (destructuring-bind (x y width height) rect
    (let ((client (getf frame :shown)))
      (when (and client (live-window-p client) (plusp width) (plusp height))
        (multiple-value-bind (octets pixel-width pixel-height)
            ;; The window, not its toplevel surface: a client that paints its page
            ;; into a sub-surface has a toplevel buffer that is chrome with a hole in
            ;; it, so a picture of one buffer is a bar over nothing (D245).
            (cf:snapshot-window
             client width height
             :scale (scene:scene-scale (cf:compositor-scene compositor))
             ;; The session's own renderer, because a dma-buf client's picture is
             ;; only drawable by the one that imported it; the reference renderer
             ;; refuses it, and that refusal used to take the whole draw with it.
             :renderer (cf:compositor-renderer compositor))
          (when octets
            (scene:scene-add-overlay-node
             scene (scene:make-snapshot-node octets pixel-width pixel-height
                                             width height)
             :x x :y y)))))))

(defun overview-add-tabs (scene frame palette)
  "Draw FRAME's tab strip in its colours from PALETTE, and return the number of tabs drawn.

The shown tab is PALETTE's :OVERVIEW-BADGE colour, so the picture above it is the tab it
names; the others are :OVERVIEW-FRAME, which is what makes them read as tabs rather than
as part of the picture."
  (let ((tabs (getf frame :tabs)))
    (dolist (tab tabs)
      (overview-add-rect
       scene (getf tab :rect)
       (if (getf tab :shown)
           (colour-palette-overview-badge palette)
           (colour-palette-overview-frame palette))))
    (length tabs)))

(defun overview-add-frame-title (scene frame palette)
  "Put FRAME's title where the screen has it: in the bar it draws, or in its tabs.

A stacked frame names each tab, because that is what makes the strip a list of choices.
A frame with one window draws its title in the frame's own bar and nowhere else: whether
there is a bar is the decoration's answer, so a frame whose configuration switched titles
off draws no title here either, and one that draws a bar has the title inside it, above
the picture rather than over it.  A bar scaled too short for the bitmap font gets no
title, for the same reason a tab strip that short gets none.  The title is painted in
PALETTE's :TEXT-PRIMARY colour."
  (let ((tabs (getf frame :tabs))
        (bar (getf frame :bar))
        (colour (colour-palette-text-primary palette)))
    (cond
      (tabs
       (dolist (tab tabs)
         (destructuring-bind (tab-x tab-y tab-width tab-height) (getf tab :rect)
           (when (>= tab-height +overview-tab-height+)
             (overview-add-label scene
                                 (or (overview-frame-title (getf tab :client)) "")
                                 (+ tab-x 2) (+ tab-y 1) (max 1 (- tab-width 4))
                                 colour)))))
      (bar
       (let ((font (getf frame :title-font)))
         (destructuring-bind (bar-x bar-y bar-width bar-height) bar
           (when (and font (>= bar-width 8))
             (overview-add-label scene (or (getf frame :title) "")
                                 (+ bar-x 2) (+ bar-y 1) (max 1 (- bar-width 4))
                                 colour :font font)))))))
  frame)

(defun overview-draw (view)
  "Create VIEW's overlay nodes and return VIEW.

The background is opaque, so the windows under the overview are culled out of the frame
rather than painted over: the overview is a picture of the model, not a sheet you can see
through.  Everything is created once per opening -- the tiles, the labels, the frame
rectangles, the pictures and the two rings -- because rebuilding the list on a keypress
would change the draw list's order, and a changed order is a full repaint by definition."
  (let* ((compositor (overview-view-compositor view))
         (scene (cf:compositor-scene compositor))
         (layout (overview-view-layout view))
         (palette (colour-palette-of compositor))
         (titles-p (overview-settings-titles (overview-settings-of compositor)))
         (tile-lists (make-hash-table :test #'eq)))
    (labels ((children () (scene:node-children (scene:scene-overlay scene)))
           (remember (tile start)
             (setf (gethash tile tile-lists)
                   (append (gethash tile tile-lists) (copy-list (nthcdr start (children)))))))
      (scene:scene-clear-overlay scene)
      (overview-add-rect scene (list 0 0 (getf layout :width) (getf layout :height))
                         (colour-palette-overview-background-tint palette))
      (dolist (tile (getf layout :tiles))
        (let ((start (length (children)))
              (rect (getf tile :rect)))
          (overview-add-rect scene rect
                             (colour-palette-overview-workspace-background palette))
          (overview-add-label scene (getf tile :label)
                              (+ (first rect) 4) (+ (second rect) 3)
                              (- (third rect) 8)
                              (colour-palette-text-muted palette))
          (remember tile start)))
      ;; The rings go under the pictures: a ring drawn over a picture would hide the top of
      ;; the window, and a picture inset by the frame border leaves an unfilled ring showing.
      (setf (overview-view-highlight view)
            (overview-add-rect scene (list 0 0 1 1)
                               (colour-palette-overview-badge palette))
            (overview-view-drop view)
            (overview-add-rect scene (list 0 0 1 1)
                               (colour-palette-warning palette)))
      (setf (scene:node-visible-p (overview-view-highlight view)) nil
            (scene:node-visible-p (overview-view-drop view)) nil)
      (dolist (tile (getf layout :tiles))
        (let ((start (length (children))))
          (dolist (frame (getf tile :frames))
            (let ((rect (getf frame :rect)))
              (overview-add-rect scene rect
                                 (colour-palette-overview-frame palette))
              (overview-add-picture scene compositor frame (getf frame :content))
              (overview-add-tabs scene frame palette)
              (when titles-p
                (overview-add-frame-title scene frame palette))
              (let ((close (getf frame :close)))
                (when close
                  (overview-add-rect scene close
                                     (colour-palette-error palette))))))
          (remember tile start)))
      ;; The ghost goes over the pictures: it is the thing in the hand, and a footprint under
      ;; a picture would be the one node a drag could not show.
      (setf (overview-view-ghost view)
            (overview-add-rect scene (list 0 0 1 1)
                               (colour-palette-insert-hint palette)))
      (setf (scene:node-visible-p (overview-view-ghost view)) nil)
      (setf (overview-view-tile-nodes view)
            (loop for tile in (getf layout :tiles) collect (gethash tile tile-lists))))
    (cf:request-frame compositor)
    view))

(defun overview-show-ring (node rect border)
  "Put NODE round RECT, BORDER pixels out, and make it visible.

The node's colour is the ring's colour, so a caller that wants both rings visible on the
same frame passes a wider border for the one underneath."
  (when node
    (destructuring-bind (x y width height) rect
      (scene:set-node-position node (- x border) (- y border))
      (scene:set-node-size node (+ width (* 2 border)) (+ height (* 2 border)))
      (setf (scene:node-visible-p node) t))))

(defun overview-ring-rect (rect border)
  "RECT grown by BORDER on every side, as (X Y WIDTH HEIGHT)."
  (destructuring-bind (x y width height) rect
    (list (- x border) (- y border)
          (+ width (* 2 border)) (+ height (* 2 border)))))

(defun overview-move-highlight (view)
  "Put VIEW's selection ring round the selected entry's frame, with no rebuild.

Navigation slides the ring from where it was drawn to its new place under the
overview's :WORKSPACE-CURVE when that table is active; with animation off it jumps."
  (let* ((entry (overview-view-selected view))
         (node (overview-view-highlight view))
         (rect (and entry (getf entry :rect)))
         (compositor (overview-view-compositor view)))
    (if rect
        (let* ((target (overview-ring-rect rect +overview-highlight-border+))
               (old (and node (scene:node-visible-p node)
                         (list (scene:node-x node) (scene:node-y node)
                               (scene:node-width node) (scene:node-height node)))))
          (multiple-value-bind (active duration curve)
              (event-animation-workspace-timing compositor :overview)
            (cancel-animation compositor :overview-highlight)
            (if (and active node old (not (equal old target)))
                (progn
                  (setf (scene:node-visible-p node) t)
                  (start-animation
                   compositor
                   :key :overview-highlight
                   :duration duration
                   :curve curve
                   :update (lambda (progress)
                             (destructuring-bind (ox oy ow oh) old
                               (destructuring-bind (tx ty tw th) target
                                 (scene:set-node-position node
                                                          (lerp ox tx progress)
                                                          (lerp oy ty progress))
                                 (scene:set-node-size node
                                                      (max 1 (round (lerp ow tw progress)))
                                                      (max 1 (round (lerp oh th progress)))))))
                   :finish (lambda ()
                             (destructuring-bind (tx ty tw th) target
                               (scene:set-node-position node tx ty)
                               (scene:set-node-size node tw th)))))
                (overview-show-ring node rect +overview-highlight-border+))))
        (progn
          (when compositor (cancel-animation compositor :overview-highlight))
          (when node (setf (scene:node-visible-p node) nil))))
    view))

(defun overview-show-drop (view target)
  "Show the drop ring round TARGET's frame, or hide it when TARGET is NIL.

The drop ring is drawn three pixels out rather than two, so a frame that is both the
selection and the drop target shows both rings instead of one ring drawn twice."
  (let ((node (overview-view-drop view))
        (rect (and target (getf target :rect))))
    (when node
      (if rect
          (overview-show-ring node rect (1+ +overview-highlight-border+))
          (setf (scene:node-visible-p node) nil)))
    view))

;;; ---------------------------------------------------------------------------
;;; Finding what is under the pointer
;;; ---------------------------------------------------------------------------

(defun overview-hit (view x y)
  "What (X, Y) is over in VIEW, as a plist, or NIL when it is the background.

The plist's :KIND is :CLOSE (with :ENTRY), :TAB (with :ENTRY and :RECT), :CLIENT (with
:ENTRY), :FRAME (with :TILE and :FRAME) or :TILE (with :TILE).  A close box is asked first
because it is smaller than the picture it sits on; a tab after it, because the strip is a
row of small choices; a frame with a client is an entry; an empty frame is a drop target
and chooses its group."
  (dolist (tile (getf (overview-view-layout view) :tiles))
    (destructuring-bind (tile-x tile-y tile-width tile-height) (getf tile :rect)
      (when (and (<= tile-x x (+ tile-x tile-width))
                 (<= tile-y y (+ tile-y tile-height)))
        (dolist (frame (getf tile :frames))
          (let ((close (getf frame :close)))
            (when (and close
                       (destructuring-bind (close-x close-y close-width close-height) close
                         (and (<= close-x x (+ close-x close-width))
                              (<= close-y y (+ close-y close-height)))))
              (return-from overview-hit
                (list :kind :close :tile tile :frame (getf frame :frame)
                      :entry (find (getf frame :frame)
                                   (getf tile :entries)
                                   :key (lambda (entry) (getf entry :frame))
                                   :test #'eq)
                      :rect (getf frame :rect))))))
        (dolist (frame (getf tile :frames))
          (dolist (tab (getf frame :tabs))
            (destructuring-bind (tab-x tab-y tab-width tab-height) (getf tab :rect)
              (when (and (<= tab-x x (+ tab-x tab-width))
                         (<= tab-y y (+ tab-y tab-height)))
                (return-from overview-hit
                  (list :kind :tab :tile tile :frame (getf frame :frame)
                        :entry (find (getf tab :client) (getf tile :entries)
                                     :key (lambda (entry) (getf entry :client))
                                     :test #'eq)
                        :rect (getf tab :rect)))))))
        (dolist (frame (getf tile :frames))
          (destructuring-bind (frame-x frame-y frame-width frame-height) (getf frame :rect)
            (when (and (<= frame-x x (+ frame-x frame-width))
                       (<= frame-y y (+ frame-y frame-height)))
              (let ((entry (find (getf frame :frame) (getf tile :entries)
                                 :key (lambda (entry) (getf entry :frame))
                                 :test #'eq)))
                (return-from overview-hit
                  (if entry
                      (list :kind :client :tile tile :frame (getf frame :frame)
                            :entry entry :rect (getf frame :rect))
                      (list :kind :frame :tile tile :frame (getf frame :frame)
                            :rect (getf frame :rect))))))))
        (return-from overview-hit (list :kind :tile :tile tile :rect (getf tile :rect))))))
  nil)

(defun overview-frame-at (view x y)
  "The frame of VIEW's grid under (X, Y), as a plist of :TILE, :FRAME and :RECT, or NIL.

This is the drop target's hit test: any frame of any tile, whether it has clients or not,
because a drop into a frame that already holds a window is how that window gains a tab."
  (let ((hit (overview-hit view x y)))
    (case (getf hit :kind)
      ((:client :frame) (list :tile (getf hit :tile) :frame (getf hit :frame)
                              :rect (getf hit :rect)))
      (t nil))))

;;; ---------------------------------------------------------------------------
;;; Walking and choosing
;;; ---------------------------------------------------------------------------

(defun overview-select-index (view index)
  "Put VIEW's ring on entry INDEX, wrapping at either end, and return the entry.

Wrapping is what makes two keys enough to visit everything, which is the same argument the
window cycle makes (D148): a separate first and last would be two keys nobody presses."
  (let* ((entries (getf (overview-view-layout view) :entries))
         (count (length entries)))
    (when (plusp count)
      (setf (overview-view-index view) (mod index count))
      (overview-move-highlight view)
      (overview-view-selected view))))

(defun overview-entry-of (entry)
  "ENTRY, an overview entry, as the OVERVIEW-ENTRY the model's commands take.

The three commands -- select, move and close -- took entries from OVERVIEW; this is the
same shape, so the view reuses them rather than repeating what selecting a window means."
  (make-overview-entry (getf entry :client) (getf entry :workspace)
                       (getf entry :frame) (getf entry :rect) nil))

(defun overview-step-tile (view step)
  "Select the first entry of the next tile in the STEP direction that has one.

Tiles with nothing in them are stepped over rather than selected: a ring on an empty tile
would be a ring nothing happens to when Enter is pressed.  Wrapping at the grid's ends
means two keys still visit every non-empty tile."
  (let* ((layout (overview-view-layout view))
         (entries (getf layout :entries))
         (tiles (coerce (getf layout :tiles) 'vector))
         (count (length tiles))
         (selected (overview-view-selected view))
         (current (or (and selected (getf selected :tile)) 0)))
    (when (plusp count)
      (loop for offset from 1 to count
            for index = (mod (+ current (* step offset)) count)
            for entry = (first (getf (aref tiles index) :entries))
            when entry
              do (return (overview-select-index view (position entry entries :test #'eq)))))))

(defun overview-next (&optional (compositor *compositor*))
  "Highlight the next client of the overview, wrapping, and return its entry.

COMPOSITOR defaults to *COMPOSITOR*.  The order is the tiles', then each frame's, then each
frame's stack, so Tab visits a group's windows in the order the group arranges them."
  (let ((view (and compositor (compositor-overview compositor))))
    (and view (overview-select-index view (1+ (overview-view-index view))))))

(defun overview-previous (&optional (compositor *compositor*))
  "Highlight the previous client of the overview, wrapping, and return its entry."
  (let ((view (and compositor (compositor-overview compositor))))
    (and view (overview-select-index view (1- (overview-view-index view))))))

(defun overview-next-tile (&optional (compositor *compositor*))
  "Highlight the first client of the next tile that has one, and return its entry."
  (let ((view (and compositor (compositor-overview compositor))))
    (and view (overview-step-tile view 1))))

(defun overview-previous-tile (&optional (compositor *compositor*))
  "Highlight the first client of the previous tile that has one, and return its entry."
  (let ((view (and compositor (compositor-overview compositor))))
    (and view (overview-step-tile view -1))))

(defun overview-choose-entry (compositor entry)
  "Show ENTRY's group, focus its client and take the overview away.

This is the click and the Enter, and it is OVERVIEW-SELECT: the output selects the
workspace, the workspace focuses the tab, the layout is applied and the keyboard moves
there."
  (overview-hide compositor)
  (overview-select (overview-entry-of entry) compositor))

(defun overview-choose-frame (compositor view tile frame)
  "Show TILE's group and choose FRAME as where the next launch goes, then take the overview away.

SWITCH-WORKSPACE is the path: selecting a workspace is not the same thing as showing it,
and a picture chosen in the overview must not leave the workspace it came from still on
screen behind it."
  (declare (ignore view))
  (overview-hide compositor)
  (let ((workspace (getf tile :workspace)))
    (switch-workspace workspace :compositor compositor)
    (workspace-focus-frame workspace frame)
    (apply-layout compositor)
    (cf:request-frame compositor)
    frame))

(defun overview-choose (view)
  "Act on the entry VIEW's ring is on: select and focus it, and take the overview away."
  (let ((entry (overview-view-selected view)))
    (when entry
      (overview-choose-entry (overview-view-compositor view) entry))))

(defun overview-close-entry (entry)
  "Ask ENTRY's client to close; the overview stays up and follows it when it goes.

The request is a protocol close, so the client decides and the window leaves its group
when it unmaps.  The picture is drawn from a snapshot, so it stays until the window has
gone; WORKSPACE-REMOVE-WINDOW refreshes the overview then, which is why nothing is hidden
here.  Returns the client, or NIL when it was already gone."
  (overview-close (overview-entry-of entry)))

(defun overview-drop (compositor entry target)
  "Move ENTRY's client into the frame TARGET names and take the overview away.

This is MOVE-CLIENT, so a drop from one workspace to another is a membership change under
the one-display rule and workspace type rules (D145, D342); a drop on the client's own
frame changes nothing.  Returns the
client, or NIL when it has gone."
  (overview-hide compositor)
  (let ((client (getf entry :client))
        (tile (getf target :tile)))
    (when (live-window-p client)
      (move-client client (getf tile :workspace)
                   :frame (getf target :frame) :compositor compositor))))

;;; ---------------------------------------------------------------------------
;;; The pointer
;;; ---------------------------------------------------------------------------

(defun overview-press (compositor view x y)
  "Begin a click or a drag at (X, Y), or close a window when the press is on its close box.

COMPOSITOR is part of the pointer handler's shape rather than used here: a press writes the
view's own pointer state, and the close it may ask for leaves the overview up, so there is
nothing on the compositor to change."
  (declare (ignore compositor))
  (let ((hit (overview-hit view x y)))
    (if (eq (getf hit :kind) :close)
        (overview-close-entry (getf hit :entry))
        (progn
          (setf (overview-view-pointer view)
                (let ((rect (getf hit :rect)))
                  (list :x x :y y :hit hit :entry (getf hit :entry) :moved nil
                        :grab-x (and rect (- x (first rect)))
                        :grab-y (and rect (- y (second rect))))))
          ;; The ring follows the press, so the picture under the hand is the picture a
          ;; release would choose.
          (when (getf hit :entry)
            (overview-select-index view
                                   (position (getf hit :entry)
                                             (getf (overview-view-layout view) :entries)
                                             :test #'eq)))))))

(defun overview-motion (compositor view x y)
  "Track the press in progress: a drag once it has moved, with the frame under it marked."
  (declare (ignore compositor))
  (let ((pointer (overview-view-pointer view)))
    (when pointer
      (unless (getf pointer :moved)
        (when (or (> (abs (- x (getf pointer :x))) +overview-drag-threshold+)
                  (> (abs (- y (getf pointer :y))) +overview-drag-threshold+))
          (setf (getf pointer :moved) t)))
      (when (getf pointer :moved)
        (overview-show-drop view (and (getf pointer :entry)
                                      (overview-frame-at view x y)))
        (overview-show-ghost view (getf pointer :entry) x y
                             (getf pointer :grab-x) (getf pointer :grab-y)))
      (setf (overview-view-pointer view) pointer))))

(defun overview-show-ghost (view entry x y grab-x grab-y)
  "Put the ghost of the window ENTRY describes under the pointer, or hide it.

GRAB-X and GRAB-Y are where the press landed inside the entry's picture, so the ghost is
held where the hand took it rather than jumping its top-left corner under the pointer.  The
ghost keeps the entry's scaled size and follows the pointer; a drag holds the footprint of a
window, not a second copy of its pixels (D206)."
  (let ((node (overview-view-ghost view))
        (rect (and entry (getf entry :rect))))
    (when node
      (if rect
          (progn
            (scene:set-node-position node (- x (or grab-x 0)) (- y (or grab-y 0)))
            (scene:set-node-size node (third rect) (fourth rect))
            (setf (scene:node-visible-p node) t))
          (setf (scene:node-visible-p node) nil)))
    view))

(defun overview-release (compositor view x y)
  "Finish the press: choose what was clicked, drop what was dragged, or close on the background."
  (let* ((pointer (overview-view-pointer view))
         (hit (getf pointer :hit))
         (entry (getf pointer :entry))
         (target (and (getf pointer :moved) (overview-frame-at view x y))))
    (setf (overview-view-pointer view) nil)
    (overview-show-drop view nil)
    (overview-show-ghost view nil 0 0 nil nil)
    (cond
      ((null pointer) nil)
      ((getf pointer :moved)
       (when target (overview-drop compositor entry target)))
      ((null hit) (overview-hide compositor))
      (t (case (getf hit :kind)
           ((:client :tab) (overview-choose-entry compositor entry))
           (:frame (overview-choose-frame compositor view (getf hit :tile) (getf hit :frame)))
           (:tile (overview-hide compositor)
                  (switch-workspace (getf (getf hit :tile) :workspace)
                                    :compositor compositor))
           (t (overview-hide compositor))))))
  t)

(defun overview-pointer-button (compositor view button state)
  "Hand a pointer button event to the overview while it is up."
  (when (eq button :left)
    (let ((x (cf:compositor-cursor-x compositor))
          (y (cf:compositor-cursor-y compositor)))
      (case state
        (:pressed (overview-press compositor view x y))
        (:released (overview-release compositor view x y))))))

;;; ---------------------------------------------------------------------------
;;; Keys
;;; ---------------------------------------------------------------------------

(defparameter +overview-keys+
  '("Tab" "ISO_Left_Tab" "j" "k" "h" "l" "Up" "Down" "Left" "Right"
    "Return" "c" "Escape")
  "The keys the overview answers itself, so they are never handed to a binding.

Every other press goes to a binding when the configuration has one for it.  The overlay
covers the screen, and it must not disable the configuration that put it there: the console
chord (Ctrl+Alt+F1..F12) is the way out of a session whose keyboard is grabbed (D240), and
a screenshot binding is how a person shows what the overlay looks like.  Both are bindings,
and neither is the overlay's to eat.")

(defun overview-yields-key-p (compositor name)
  "True when NAME, with the modifiers down now, is a key COMPOSITOR has bound.

A binding is the person's own configuration, and the overview is a view: the keys it does
not answer itself are the configuration's.  A binding that changes the model leaves this
overview as it was computed, and showing it again computes it again -- the same answer it
gives after any change it did not make itself."
  (and (not (member name +overview-keys+ :test #'string-equal))
       (let ((modifiers (cf:compositor-modifiers compositor)))
         (and modifiers
              (cf.keybindings:binding-for (cf:compositor-keybindings compositor)
                                          name
                                          (input:modifiers-depressed modifiers))))))

(defun overview-key (compositor name state)
  "Act on the key NAME in STATE while the overview is open, and return true.

Only a press acts, and a press the overview does not use is still consumed: a client the
overview is covering must not be typed into by a keypress aimed at the overlay, and a key
that fell through to the framework would open a switcher on top of the overview.  The one
exception is a press the configuration has bound, which is the compositor's own key and
runs behind the overlay (OVERVIEW-YIELDS-KEY-P).

Tab and j/k walk the entries, h/l walk the tiles, Enter chooses and Escape closes.  The
tile keys are what the grid is for: another workspace is one key away instead of a walk
through every window of the current one."
  (when (and (compositor-overview compositor)
             (eq state :pressed)
             (overview-yields-key-p compositor name))
    (return-from overview-key nil))
  (when (eq state :pressed)
    (let ((view (compositor-overview compositor)))
      (when view
        (cond
          ((member name '("Tab" "j" "Down") :test #'string-equal)
           (overview-next compositor))
          ((member name '("ISO_Left_Tab" "k" "Up") :test #'string-equal)
           (overview-previous compositor))
          ((member name '("l" "Right") :test #'string-equal)
           (overview-next-tile compositor))
          ((member name '("h" "Left") :test #'string-equal)
           (overview-previous-tile compositor))
          ((string-equal name "Return") (overview-choose view))
          ((string-equal name "c")
           (let ((entry (overview-view-selected view)))
             (when entry (overview-close-entry entry))))
          ((string-equal name "Escape") (overview-hide compositor))
          (t nil)))))
  t)

;;; ---------------------------------------------------------------------------
;;; Opening and closing
;;; ---------------------------------------------------------------------------

(defparameter +overview-animation-offset+ 18
  "How far, in layout pixels, a tile starts below its place while the overview opens.

The offset is what makes the grid read as arriving rather than appearing: the opacity
fade alone is a cross-dissolve, and a small slide gives the tiles a direction.")

(defun overview-capture-positions (nodes)
  "NODES as a list of (NODE X Y), the positions an animation must restore."
  (loop for node in nodes
        collect (list node (scene:node-x node) (scene:node-y node))))

(defun overview-tile-node-list (view)
  "Every node VIEW's tiles own, flattened."
  (apply #'append (overview-view-tile-nodes view)))

(defun overview-animate-in (compositor view)
  "Start COMPOSITOR's opening animation for VIEW, if one is configured."
  (multiple-value-bind (active duration curve)
      (event-animation-timing compositor :overview)
    (let* ((scene (cf:compositor-scene compositor))
           (nodes (copy-list (scene:node-children (scene:scene-overlay scene))))
           (effect (event-effect compositor :overview))
           (effect-states (capture-node-effects nodes))
           (tiles (overview-capture-positions (overview-tile-node-list view))))
      (when (and active nodes)
        (dolist (node nodes)
          (setf (scene:node-opacity node) 0d0))
        (dolist (state tiles)
          (destructuring-bind (node x y) state
            (scene:set-node-position node x (+ y +overview-animation-offset+))))
        (start-animation
         compositor
         :key :overview
         :duration duration
         :curve curve
       :update (lambda (progress)
                 (dolist (node nodes)
                   (setf (scene:node-opacity node) progress))
                 (set-nodes-effect nodes effect (- 1d0 progress))
                 (dolist (state tiles)
                   (destructuring-bind (node x y) state
                     (scene:set-node-position
                      node x (+ y (* +overview-animation-offset+ (- 1d0 progress)))))))
       :finish (lambda ()
                 (dolist (node nodes)
                   (setf (scene:node-opacity node) 1d0))
                 (dolist (state tiles)
                   (destructuring-bind (node x y) state
                     (scene:set-node-position node x y)))
                 (when effect (restore-node-effects effect-states))))))))

(defun overview-animate-out (compositor view)
  "Start COMPOSITOR's closing animation for VIEW's overlay, if one is configured."
  (multiple-value-bind (active duration curve)
      (event-animation-timing compositor :overview)
    (let* ((scene (cf:compositor-scene compositor))
           (nodes (copy-list (scene:node-children (scene:scene-overlay scene))))
           (effect (event-effect compositor :overview))
           (effect-states (capture-node-effects nodes))
           (tiles (overview-capture-positions (overview-tile-node-list view))))
      (when (and active nodes)
        (start-animation
         compositor
         :key :overview
         :duration duration
         :curve curve
       :update (lambda (progress)
                 (dolist (node nodes)
                   (setf (scene:node-opacity node) (- 1d0 progress)))
                 (set-nodes-effect nodes effect (- 1d0 progress))
                 (dolist (state tiles)
                   (destructuring-bind (node x y) state
                     (scene:set-node-position
                      node x (+ y (* +overview-animation-offset+ progress))))))
       :finish (lambda ()
                 (dolist (node nodes)
                   (setf (scene:node-opacity node) 1d0))
                 (dolist (state tiles)
                   (destructuring-bind (node x y) state
                     (scene:set-node-position node x y)))
                 (when effect (restore-node-effects effect-states))
                 (unless (compositor-overview compositor)
                   (scene:scene-clear-overlay scene)
                   (cf:request-frame compositor))))))))

(defun overview-show (&optional (compositor *compositor*))
  "Draw COMPOSITOR's overview over the screen and return the view.

Every workspace of every output becomes a tile, so a workspace that is not selected is
visible and reachable.  A press in flight is ended first, because the overlay takes the pointer and a
grab would keep it.  Showing an overview that is already up rebuilds it, which is what a
command that shows the current state should do."
  (when compositor
    (cancel-animation compositor :overview)
    (when (compositor-overview compositor)
      (setf (compositor-overview compositor) nil)
      (scene:scene-clear-overlay (cf:compositor-scene compositor))))
  (cf:end-active-grab compositor :reason :requested)
  (let* ((layout (overview-layout compositor))
         (view (make-overview-view compositor layout)))
    (setf (compositor-overview compositor) view)
    ;; Windows do not darken the overview: their :DIM-BEHIND shades are suppressed
    ;; while the sheet is up and restored when it closes (D320).
    (dolist (record (shown-frames compositor))
      (set-frame-dim-behind-visible (getf record :frame) nil))
    (set-cursor-shape :arrow compositor)
    (overview-draw view)
    (overview-select-index view 0)
    (overview-animate-in compositor view)
    view))

(defun overview-hide (&optional (compositor *compositor*))
  "Take COMPOSITOR's overview off the screen, and return true when there was one.

The overlay's nodes are removed, so nothing of the overview is left in the scene.  The
windows were never changed -- the overview only draws -- so the screen comes back as it
was, except for whatever the person chose on the way out.  With an overview duration
configured the removal waits for the closing fade, while the view is already detached so
input reaches the desktop again."
  (let ((view (and compositor (compositor-overview compositor))))
    (when view
      (when compositor (cancel-animation compositor :overview))
      (setf (compositor-overview compositor) nil)
      (if (and compositor
               (nth-value 0 (event-animation-timing compositor :overview)))
          (overview-animate-out compositor view)
          (scene:scene-clear-overlay (cf:compositor-scene compositor)))
      ;; The desktop behind the overview comes back with each window's :DIM-BEHIND
      ;; shade restored from the same rule resolution that hid it (D320).
      (when compositor (refresh-chrome compositor))
      (cf:request-frame compositor)
      t)))

(defun overview-refresh (&optional (compositor *compositor*))
  "Rebuild COMPOSITOR's overview from the model, keeping the ring where it can.

Called when a window leaves while the overview is up: the tiles are computed from the model
but the pictures are snapshots, so a refresh is the only way a picture of a closed window
can go.  The ring stays on the client it was on, or on the same position when that client
has gone; a press in flight is dropped, because the rectangles it started on belong to the
old grid.  Returns the new view, or NIL when no overview was up."
  (let ((view (and compositor (compositor-overview compositor))))
    (when view
      (cancel-animation compositor :overview)
      (let* ((selected (overview-view-selected view))
             (client (and selected (getf selected :client)))
             (index (overview-view-index view))
             (layout (overview-layout compositor))
             (entries (getf layout :entries))
             (fresh (make-overview-view compositor layout)))
        (setf (compositor-overview compositor) fresh)
        (overview-draw fresh)
        (let ((where (or (and client
                              (position client entries
                                        :key (lambda (entry) (getf entry :client))
                                        :test #'eq))
                         (and entries (min index (1- (length entries)))))))
          (if (and where (>= where 0))
              (overview-select-index fresh where)
              (overview-move-highlight fresh)))
        fresh))))

(defun overview-toggle (&optional (compositor *compositor*))
  "Show COMPOSITOR's overview, or hide it when it is up, and return the view or NIL.

This is the command a binding calls: (define-key \"Super+o\" (overview-toggle))."
  (if (and compositor (compositor-overview compositor))
      (progn (overview-hide compositor) nil)
      (overview-show compositor)))

;;; ---------------------------------------------------------------------------
;;; Configuring the overview and switcher
;;; ---------------------------------------------------------------------------

(defun overview-check-zoom (value)
  "VALUE as an overview preview scale cap, or NIL to fit the tile.

A scale must be a real number from 0.1 to 0.75, matching Umbriel's range; NIL clears the
cap and returns to fitting each workspace into its tile as large as the tile allows."
  (cond
    ((null value) nil)
    ((and (realp value) (<= 0.1 value 0.75)) (float value 1d0))
    (t (error ":zoom must be a number from 0.1 to 0.75 or NIL, not ~S" value))))

(defun set-overview (&rest options)
  "Set the overview's look and behaviour and return the plist now in force.

OPTIONS are :ZOOM, :TITLES and :CLOSE-BUTTONS, plus the Umbriel overview keys whose
behaviour rattoon does not have yet.  :ZOOM is NIL (the default) to fit each workspace
into its tile as large as the tile allows, or a number from 0.1 to 0.75 capping the
preview scale.  :TITLES (default T) draws window titles and tab labels in the tiles;
workspace labels remain.  :CLOSE-BUTTONS (default T) draws and hit-tests the close box
on each frame.  An omitted key keeps its previous value and a reload restores every
default.

The remaining keys name behaviour rattoon does not implement yet and are refused by
name when asked for: :BACKGROUND-BLUR (the overview is an opaque sheet with no blurred
desktop behind it), :WORKSPACE-WALLPAPER (it draws the palette background rather than
mirroring wallpapers), :SHORTCUTS and :SHORTCUT-KEYS (there are no shortcut badges),
:SCROLL-FACTOR-HORIZONTAL and :SCROLL-FACTOR-VERTICAL (there is no wheel or touchpad
overview navigation; the default 1.0 is accepted), and :RIGHT-BUTTON-PAN (there is no
pan navigation).

    (set-overview :zoom 0.5 :titles t :close-buttons nil)"
  (let* ((compositor (config-compositor))
         (settings (overview-settings-of compositor))
         (zoom (overview-settings-zoom settings))
         (titles (overview-settings-titles settings))
         (close-buttons (overview-settings-close-buttons settings))
         (unknown '()))
    (loop for (key value) on options by #'cddr
          do (case key
               (:zoom (setf zoom (overview-check-zoom value)))
               (:titles (setf titles (and value t)))
               (:close-buttons (setf close-buttons (and value t)))
               (:background-blur
                (when value
                  (error ":background-blur is not supported yet: rattoon's overview is an opaque sheet with no blurred desktop behind it")))
               (:workspace-wallpaper
                (when value
                  (error ":workspace-wallpaper is not supported yet: rattoon's overview draws the palette background rather than mirroring wallpapers")))
               (:shortcuts
                (when value
                  (error ":shortcuts is not supported yet: rattoon's overview has no shortcut badges")))
               (:shortcut-keys
                (unless (null value)
                  (error ":shortcut-keys is not supported yet: rattoon's overview has no shortcut badges")))
               ((:scroll-factor-horizontal :scroll-factor-vertical)
                (unless (and (realp value) (= value 1))
                  (error "~S is not supported yet: rattoon's overview has no wheel or touchpad navigation" key)))
               (:right-button-pan
                (when value
                  (error ":right-button-pan is not supported yet: rattoon's overview has no pan navigation")))
               (otherwise (push key unknown))))
    (when unknown
      (error "unknown overview option~P ~S; SET-OVERVIEW takes :zoom, :titles, :close-buttons, :background-blur, :workspace-wallpaper, :shortcuts, :shortcut-keys, :scroll-factor-horizontal, :scroll-factor-vertical and :right-button-pan"
             (length unknown) (nreverse unknown)))
    (setf (overview-settings-zoom settings) zoom
          (overview-settings-titles settings) titles
          (overview-settings-close-buttons settings) close-buttons)
    (when (compositor-overview compositor)
      (overview-refresh compositor))
    (list :zoom zoom :titles titles :close-buttons close-buttons
          :background-blur nil :workspace-wallpaper nil :shortcuts nil
          :shortcut-keys nil :scroll-factor-horizontal 1.0d0
          :scroll-factor-vertical 1.0d0 :right-button-pan nil)))

(defun set-switcher (&rest options)
  "Set the window switcher's behaviour and return the plist now in force.

OPTIONS are :MRU, :SHOW-CAPTION, :SHOW-ALL-OUTPUTS and :CURRENT-WORKSPACE-ONLY,
Umbriel's [overview.switcher] keys that map to what rattoon's switcher already does.
:MRU (default NIL) keeps the focus stack's least-recently-focused-first cycle order so a
tap of Tab lands on the next window; true lists the most recently focused first.
:SHOW-CAPTION (default T) draws each row's title.  :SHOW-ALL-OUTPUTS (default T) lists
windows of every output; nil limits the list to the output under the pointer (falling
back to the primary one).  :CURRENT-WORKSPACE-ONLY (default NIL) keeps only windows in
an output's active workspace, resolved through the framework's workspace seam.

The remaining keys name behaviour rattoon does not have yet and are refused by name
when asked for: :STYLE (rattoon has one row-with-thumbnail layout, not carousel, grid,
compact and icons modes), :SHOW-COUNT (no position counter), :SHOW-APP-ICON and
:COLORIZE-ICONS (the switcher draws no application icons).  An omitted key keeps its
previous value and a reload restores the defaults.

    (set-switcher :mru t :show-caption nil :show-all-outputs nil)"
  (let* ((compositor (config-compositor))
         (settings (or (cf:compositor-switcher-settings compositor) '()))
         (mru (getf settings :mru nil))
         (show-caption (getf settings :show-caption t))
         (show-all-outputs (getf settings :show-all-outputs t))
         (current-workspace-only (getf settings :current-workspace-only nil))
         (unknown '()))
    (loop for (key value) on options by #'cddr
          do (case key
               (:mru (setf mru (and value t)))
               (:show-caption (setf show-caption (and value t)))
               (:show-all-outputs (setf show-all-outputs (and value t)))
               (:current-workspace-only
                (setf current-workspace-only (and value t)))
               (:style
                (unless (null value)
                  (error ":style is not supported yet: rattoon's switcher has one row-with-thumbnail layout, not carousel, grid, compact or icons modes")))
               (:show-count
                (when value
                  (error ":show-count is not supported yet: rattoon's switcher draws no position counter")))
               (:show-app-icon
                (when value
                  (error ":show-app-icon is not supported yet: rattoon's switcher draws no application icons")))
               (:colorize-icons
                (when value
                  (error ":colorize-icons is not supported yet: rattoon's switcher draws no application icons")))
               (otherwise (push key unknown))))
    (when unknown
      (error "unknown switcher option~P ~S; SET-SWITCHER takes :style, :mru, :show-caption, :show-count, :show-app-icon, :colorize-icons, :show-all-outputs and :current-workspace-only"
             (length unknown) (nreverse unknown)))
    (setf (cf:compositor-switcher-settings compositor)
          (list :mru mru :show-caption show-caption
                :show-all-outputs show-all-outputs
                :current-workspace-only current-workspace-only))
    (list :style nil :mru mru :show-caption show-caption :show-count nil
          :show-app-icon nil :colorize-icons nil
          :show-all-outputs show-all-outputs
          :current-workspace-only current-workspace-only)))

(defmethod cf:switcher-window-in-current-workspace-p
    ((compositor rattoon-compositor) surface)
  "Whether SURFACE belongs to a workspace its output is currently showing.

The framework asks this when SET-SWITCHER :CURRENT-WORKSPACE-ONLY is on.  A window in a
group workspace counts when any output shows a workspace that holds it; a window kept
only on a scratchpad or in no workspace does not."
  (let ((workspace (workspace-holding surface compositor)))
    (and workspace
         (let ((output (workspace-output workspace)))
           (and output (output-selected-p output workspace))))))

;;; ---------------------------------------------------------------------------
;;; The seams that make it modal
;;; ---------------------------------------------------------------------------

(defmethod cf:switcher-key ((compositor rattoon-compositor) name state)
  "While the overview is open it holds the keyboard; otherwise the framework's switcher answers.

The framework asks this seam before a grab or a binding, which is exactly where a modal
overlay belongs: a key pressed while the overview is up is the overview's, and the same
seam is what stops Alt+Tab from drawing a second overlay on top of it.  The overview gives
back the one kind of key that is not its to answer -- a press the configuration bound, so
the console chord keeps working behind it (OVERVIEW-YIELDS-KEY-P)."
  (if (compositor-overview compositor)
      (overview-key compositor name state)
      (call-next-method)))

(defmethod cf:on-pointer-button :around ((compositor rattoon-compositor) button state)
  "While the overview is open, presses and releases are its clicks and drags, not a client's.

The press is consumed -- the framework's own path would focus the window under the pointer
and hand it the click -- and the release finishes whatever the press began."
  (if (compositor-overview compositor)
      (progn (overview-pointer-button compositor (compositor-overview compositor)
                                      button state)
             t)
      (call-next-method)))

(defmethod cf:on-pointer-motion :around ((compositor rattoon-compositor))
  "A motion while the overview is up tracks its drag, and asks no cursor shape.

The overview has no gesture to announce with a resize arrow: the pointer over it is choosing,
so the shape stays the arrow."
  (let ((view (compositor-overview compositor)))
    (if view
        (progn (overview-motion compositor view
                                (cf:compositor-cursor-x compositor)
                                (cf:compositor-cursor-y compositor))
               ;; Hot corners may still fire while the overview is open; an exclusive
               ;; keyboard layer does not suppress them in that state (D335).
               (when (fboundp 'update-hot-corners)
                 (funcall 'update-hot-corners compositor))
               t)
        (call-next-method))))
