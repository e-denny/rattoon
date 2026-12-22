;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Screen settle: the one pass that makes Layout, Decoration and the Scene agree.
;;;;
;;;; A frame's border and bar are the client's inset, so the decoration has to be
;;;; resolved before the content rectangle is computed, and the content rectangle has
;;;; to be computed once for both placement and chrome.  Keeping layout and chrome as
;;;; two exported passes let every caller choose an order and re-walk the same frames;
;;;; this module owns the order and the geometry, and decorations only paint the nodes
;;;; they are handed.  APPLY-LAYOUT is the one exported pass; REFRESH-CHROME is the
;;;; internal chrome-only branch for a focus move that changed no geometry.
;;;;
;;;; Layout-change animation stays outside: the wrapper captures the old rectangles,
;;;; calls the settle pass, and animates the difference, so timing never enters the
;;;; geometry and chrome sequence.

(in-package #:cl-user)

(in-package #:rattoon)

(defvar *animate-layout-changes* t
  "Whether APPLY-LAYOUT animates frames whose rectangles changed.

Bound to NIL while a pointer grab is moving or resizing a window, because the
grab's own motion is the animation and a second one would fight it.")

;;; ---------------------------------------------------------------------------
;;; Frame geometry
;;; ---------------------------------------------------------------------------
;;
;; The one statement of the division between a Frame's chrome and its content.
;; Decoration values live in DECORATION.lisp; the rectangles they inset are computed
;; here so placement, dragging, hit testing and the overview read the same answer.

(defun frame-content-insets (decoration)
  "Four values: the space DECORATION takes on the left, top, right and bottom of a frame.

The border is on every side and the bar on the top or the bottom, whichever
BAR-POSITION says.  FRAME-CONTENT-RECT subtracts these to place a client, and a caller
that has a content rectangle and wants the frame's own adds them back (a drag writing
its result into the model)."
  (let* ((border (max 0 (decoration-border-width decoration)))
         (bar (if (decoration-bar-drawn-p decoration)
                  (max 0 (decoration-bar-height decoration))
                  0))
         (top (if (eq (decoration-bar-position decoration) :bottom) 0 bar))
         (bottom (if (eq (decoration-bar-position decoration) :bottom) bar 0)))
    (values border (+ border top) border (+ border bottom))))

(defun frame-content-rect (decoration x y width height)
  "Four values: the rectangle inside DECORATION's border and bar in X, Y, WIDTH, HEIGHT.

X, Y, WIDTH and HEIGHT are a frame's outer rectangle, as its layout gives it.  The
border is taken from all four sides and the bar from the top or the bottom, whichever
BAR-POSITION says.  That inner rectangle is what the frame's shown client is configured
to, so dragging, hit testing and the client's own pixels all agree with the chrome.  A
frame too small to hold its chrome still answers a rectangle at least one pixel wide and
high, because a client is asked for a size and zero is not one."
  (multiple-value-bind (left top right bottom) (frame-content-insets decoration)
    (values (+ x left)
            (+ y top)
            (max 1 (- width left right))
            (max 1 (- height top bottom)))))

(defun frame-bar-rect (decoration x y width height)
  "The bar's rectangle inside DECORATION in X, Y, WIDTH, HEIGHT, or NIL.

Answers (X Y WIDTH HEIGHT) inside the frame's border, at the top or the bottom as
BAR-POSITION says, or NIL when DECORATION draws no bar.  The bar spans the frame's inner
width: the border is beside it, not over it."
  (when (decoration-bar-drawn-p decoration)
    (let* ((border (max 0 (decoration-border-width decoration)))
           (bar-height (max 0 (decoration-bar-height decoration)))
           (inner-x (+ x border))
           (inner-width (max 1 (- width (* 2 border))))
           (bar-y (if (eq (decoration-bar-position decoration) :bottom)
                      (- (+ y height) border bar-height)
                      (+ y border))))
      (list inner-x bar-y inner-width bar-height))))

;;; ---------------------------------------------------------------------------
;;; Resolving decoration before geometry
;;; ---------------------------------------------------------------------------

(defun resolve-frame-decoration (frame compositor base)
  "Give FRAME the Decoration its shown client's Window rule asks for, or BASE.

The decoration is resolved before the layout computes content rectangles: the border
and the bar are the client's inset, so a frame placed before its decoration is resolved
would give its client the whole rectangle and draw the chrome underneath it.  Returns
FRAME."
  (let ((client (frame-shown-client frame)))
    (setf (frame-decoration frame)
          (if client
              (decoration-for-window client compositor)
              base)))
  frame)

(defun group-frames (group)
  "Every Frame of GROUP: the tiled ones in layout order, then the floating ones."
  (append (container-frames (workspace-frames group))
          (workspace-floating-frames group)))

(defun group-maximized-frame (group)
  "The Frame of GROUP that is maximized, or NIL when none is."
  (find-if #'frame-maximized-p (group-frames group)))

;;; ---------------------------------------------------------------------------
;;; Chrome
;;; ---------------------------------------------------------------------------

(defun sync-frame-chrome (compositor scene frame x y width height
                          active visible content-rect)
  "Paint FRAME's chrome nodes in SCENE at its rectangle and return its drawing decoration.

ACTIVE selects the focused colours, VISIBLE says whether the frame is on screen, and
CONTENT-RECT is the inner rectangle computed once by the settle pass.  The focus
transition is started from the drawing state the nodes held before this sync."
  (let* ((drawing (frame-drawing-decoration frame))
         (nodes (frame-decoration-nodes frame))
         (old-active (and nodes (frame-decoration-nodes-active nodes)))
         (old-border-colour
           (and nodes
                (scene:rect-node-color (frame-decoration-nodes-border nodes)))))
    (sync-frame-decoration scene frame x y width height
                           :decoration drawing
                           :content-rect content-rect
                           :active active
                           :visible visible
                           :dim (event-dim compositor :dim-unfocused))
    (sync-frame-focus-animations compositor frame old-active old-border-colour)
    drawing))

(defun hide-group-chrome (group)
  "Hide every Frame's chrome in GROUP, leaving its clients where they are."
  (dolist (frame (group-frames group))
    (hide-frame-decoration frame))
  group)

;;; ---------------------------------------------------------------------------
;;; Settling one group
;;; ---------------------------------------------------------------------------

(defun settle-group (compositor scene focused base region group)
  "Place and paint the selected GROUP of REGION; return its arrangement entries.

The Group's Decorations are resolved first, then the frame rectangles are computed
once and used for both placement and chrome.  Returns an ordered list of plists, one
per Frame, as SETTLE-SCREEN documents."
  (let* ((frames (group-frames group))
         (maximized (group-maximized-frame group))
         (entries '()))
    (dolist (frame frames)
      (resolve-frame-decoration frame compositor base))
    (let ((rects (workspace-frame-rects group
                                        (region-x region)
                                        (region-y region)
                                        (region-width region)
                                        (region-height region)))
          (visible-clients (workspace-visible-clients group)))
      (dolist (rect rects)
        (destructuring-bind (frame frame-x frame-y frame-width frame-height) rect
          (let* ((client (frame-shown-client frame))
                 (drawing (frame-drawing-decoration frame))
                 (content (multiple-value-list
                           (frame-content-rect drawing frame-x frame-y
                                               frame-width frame-height)))
                 (bar (frame-bar-rect drawing frame-x frame-y
                                      frame-width frame-height))
                 (active (and client (eq client focused)))
                 (visible (or (null maximized) (eq frame maximized))))
            (destructuring-bind (content-x content-y content-width content-height)
                content
              (setf (frame-content-origin frame)
                    (list content-x content-y))
              (sync-frame-maximized-state frame content-width content-height)
              (dolist (tab (frame-stack frame))
                ;; Every client keeps its slot's geometry; visibility is the layout's
                ;; answer, so a hidden tab or maximized neighbour is hidden as well as
                ;; shown.
                (if (member tab visible-clients :test #'eq)
                    (place-window tab content-x content-y
                                  content-width content-height
                                  :visible t :frame frame)
                    (progn
                      (place-window tab content-x content-y
                                    content-width content-height
                                    :frame frame)
                      (let ((node (cf:surface-scene-node tab)))
                        (when node
                          (setf (scene:node-visible-p node) nil)))))))
            (sync-frame-chrome compositor scene frame
                               frame-x frame-y frame-width frame-height
                               active visible content)
            (push (list :frame frame
                        :rect (list frame-x frame-y frame-width frame-height)
                        :content content
                        :bar bar
                        :active active
                        :visible visible)
                  entries)))))
    (nreverse entries)))

(defun refresh-group (compositor scene focused base region group)
  "Resolve and repaint the selected GROUP's chrome without placing its clients."
  (let* ((frames (group-frames group))
         (maximized (group-maximized-frame group)))
    (dolist (frame frames)
      (resolve-frame-decoration frame compositor base))
    (dolist (rect (workspace-frame-rects group
                                         (region-x region)
                                         (region-y region)
                                         (region-width region)
                                         (region-height region)))
      (destructuring-bind (frame frame-x frame-y frame-width frame-height) rect
        (let* ((client (frame-shown-client frame))
               (drawing (frame-drawing-decoration frame))
               (content (multiple-value-list
                         (frame-content-rect drawing frame-x frame-y
                                             frame-width frame-height)))
               (active (and client (eq client focused)))
               (visible (or (null maximized) (eq frame maximized))))
          (sync-frame-chrome compositor scene frame
                             frame-x frame-y frame-width frame-height
                             active visible content))))))

;;; ---------------------------------------------------------------------------
;;; The settle pass
;;; ---------------------------------------------------------------------------

(defun settle-screen (compositor)
  "Settle COMPOSITOR's screen once and return the arrangement of its visible frames.

For every output and region leaf, the selected Group's Decorations are resolved, its
frame rectangles computed once, its clients placed and configured, and its chrome
painted from the same frame and content rectangles; non-selected Groups keep their
clients and have their chrome hidden unless a workspace transition still owns them.
The arrangement is a list of plists, one per visible Frame, in output, region and frame
order: (:FRAME :RECT :CONTENT :BAR :ACTIVE :VISIBLE), where RECT, CONTENT and BAR are
(X Y WIDTH HEIGHT) lists and BAR is NIL when the decoration draws none.  Requests one
frame.  Returns the arrangement."
  (let ((scene (cf:compositor-scene compositor))
        (focused (first (cf:compositor-focus-stack compositor)))
        (base (or (compositor-decoration compositor) +plain-decoration+))
        (arrangement '()))
    (dolist (output (compositor-outputs compositor))
      (dolist (region (region-leaves (first (output-regions output))))
        (let ((selection (region-selection region)))
          (dolist (group (coerce (region-groups region) 'list))
            (if (and selection (eq group selection))
                (setf arrangement
                      (nconc arrangement
                             (settle-group compositor scene focused base
                                           region group)))
                (unless (member group (compositor-transition-groups compositor)
                                :test #'eq)
                  (hide-group-chrome group)))))))
    (cf:request-frame compositor)
    arrangement))

(defun refresh-chrome (&optional (compositor *compositor*))
  "Resolve every visible Group's Decoration and repaint its chrome, without placing.

This is the chrome-only branch of the settle pass: a Keyboard focus that is not a
Window in a Frame changes which Frame is active but no geometry, and the finish of a
workspace transition changes visibility after the clients have already been hidden.
It resolves Decorations, repaints the chrome from the frame rectangles and requests a
frame, and leaves placement, content rectangles and client configures alone.  Returns
COMPOSITOR."
  (when compositor
    (let ((scene (cf:compositor-scene compositor))
          (focused (first (cf:compositor-focus-stack compositor)))
          (base (or (compositor-decoration compositor) +plain-decoration+)))
      (dolist (output (compositor-outputs compositor))
        (dolist (region (region-leaves (first (output-regions output))))
          (let ((selection (region-selection region)))
            (dolist (group (coerce (region-groups region) 'list))
              (if (and selection (eq group selection))
                  (refresh-group compositor scene focused base region group)
                  (unless (member group (compositor-transition-groups compositor)
                                  :test #'eq)
                    (hide-group-chrome group)))))))
      (cf:request-frame compositor)))
  compositor)

;;; ---------------------------------------------------------------------------
;;; The exported pass
;;; ---------------------------------------------------------------------------

(defun apply-layout (&optional (compositor *compositor*))
  "Settle COMPOSITOR's screen and return COMPOSITOR and the frame arrangement.

This is the one place geometry and chrome are applied together: Decorations are
resolved, frame and content rectangles computed once, clients placed and configured,
chrome painted from the same rectangles, and one frame requested.  Layout-change
animation wraps the pass: the old rectangles are captured before it and the frames that
moved are animated after it when *ANIMATE-LAYOUT-CHANGES* is true.

The second return value is the arrangement SETTLE-SCREEN returned: an ordered list of
plists with :FRAME, :RECT, :CONTENT, :BAR, :ACTIVE and :VISIBLE, one per visible Frame.
Callers that only command the screen take the first value; tests read the arrangement
instead of recomputing the geometry.  COMPOSITOR defaults to *COMPOSITOR*.  Returns
COMPOSITOR and the arrangement."
  (when *animate-layout-changes*
    (cancel-layout-animations compositor))
  (let ((before (and *animate-layout-changes* (capture-visible-frame-rects compositor))))
    (let ((arrangement (settle-screen compositor)))
      (when before
        (animate-layout-changes compositor before))
      (values compositor arrangement))))
