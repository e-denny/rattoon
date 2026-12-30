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

The inner and outer border rings are on every side and the bar on one side -- the top,
bottom, left or right, whichever BAR-POSITION says; a bar with :ATTACH :NONE also adds
its gap on the bar's side.  FRAME-CONTENT-RECT subtracts these to place a client, and
a caller that has a content rectangle and wants the frame's own adds them back (a drag
writing its result into the model)."
  (let* ((border (decoration-total-border-width decoration))
         (drawn (decoration-bar-drawn-p decoration))
         (bar (if drawn (max 0 (decoration-bar-height decoration)) 0))
         (gap (if (and drawn (eq (decoration-attach decoration) :none))
                  (decoration-effective-gap decoration)
                  0))
         (side (+ bar gap))
         (top 0)
         (bottom 0)
         (left 0)
         (right 0))
    (when drawn
      (case (decoration-bar-position decoration)
        (:bottom (setf bottom side))
        (:left (setf left side))
        (:right (setf right side))
        (t (setf top side))))
    (values (+ border left) (+ border top) (+ border right) (+ border bottom))))

(defun frame-content-rect (decoration x y width height)
  "Four values: the rectangle inside DECORATION's border and bar in X, Y, WIDTH, HEIGHT.

X, Y, WIDTH and HEIGHT are a frame's outer rectangle, as its layout gives it.  Both
border rings are taken from all four sides and the bar from the top, bottom, left or
right, whichever BAR-POSITION says; a bar placed outside the border by :ATTACH :JOINED
or :NONE takes its thickness (and :NONE's gap) from the content's edge on that side, and
that inner rectangle is what the frame's shown client is configured to, so dragging, hit
testing and the client's own pixels all agree with the chrome.  A frame too small to
hold its chrome still answers a rectangle at least one pixel wide and high, because a
client is asked for a size and zero is not one."
  (multiple-value-bind (left top right bottom) (frame-content-insets decoration)
    (values (+ x left)
            (+ y top)
            (max 1 (- width left right))
            (max 1 (- height top bottom)))))

(defun frame-bar-rect (decoration x y width height)
  "The bar's rectangle inside DECORATION in X, Y, WIDTH, HEIGHT, or NIL.

Answers (X Y WIDTH HEIGHT) on the side BAR-POSITION names -- the top, bottom, left or
right -- or NIL when DECORATION draws no bar.  With :ATTACH :FRAMED the bar spans the
frame's inner height or width inside the border rings; with :JOINED or :NONE it sits
outside the border and spans the frame's full edge."
  (when (decoration-bar-drawn-p decoration)
    (let* ((border (decoration-total-border-width decoration))
           (thickness (max 0 (decoration-bar-height decoration)))
           (position (decoration-bar-position decoration)))
      (if (decoration-bar-outside-p decoration)
          (case position
            (:bottom (list x (- (+ y height) thickness) (max 1 width) thickness))
            (:left (list x y thickness (max 1 height)))
            (:right (list (- (+ x width) thickness) y thickness (max 1 height)))
            (t (list x y (max 1 width) thickness)))
          (let ((inner-x (+ x border))
                (inner-y (+ y border))
                (inner-width (max 1 (- width (* 2 border))))
                (inner-height (max 1 (- height (* 2 border)))))
            (case position
              (:bottom (list inner-x (- (+ inner-y inner-height) thickness)
                             inner-width thickness))
              (:left (list inner-x inner-y thickness inner-height))
              (:right (list (- (+ inner-x inner-width) thickness) inner-y
                            thickness inner-height))
              (t (list inner-x inner-y inner-width thickness))))))))

(defun frame-window-rect (decoration x y width height)
  "The rectangle DECORATION draws the window background and border rings around.

Returns (X Y WIDTH HEIGHT).  A :FRAMED bar is inside the border, so the window is the
whole frame rectangle; a :JOINED or :NONE bar is outside the border, so the window
rectangle is the frame less the bar and, for :NONE, the gap on the bar's side."
  (if (decoration-bar-outside-p decoration)
      (let* ((thickness (max 0 (decoration-bar-height decoration)))
             (gap (decoration-effective-gap decoration))
             (side (+ thickness gap)))
        (case (decoration-bar-position decoration)
          (:bottom (list x y (max 1 width) (max 1 (- height side))))
          (:left (list (+ x side) y (max 1 (- width side)) (max 1 height)))
          (:right (list x y (max 1 (- width side)) (max 1 height)))
          (t (list x (+ y side) (max 1 width) (max 1 (- height side))))))
      (list x y (max 1 width) (max 1 height))))

;;; ---------------------------------------------------------------------------
;;; Resolving decoration before geometry
;;; ---------------------------------------------------------------------------

(defun resolve-frame-decoration (frame compositor base &optional group)
  "Give FRAME the Decoration its shown client's Window rule asks for, or BASE.

The decoration is resolved before the layout computes content rectangles: the border
and the bar are the client's inset, so a frame placed before its decoration is resolved
would give its client the whole rectangle and draw the chrome underneath it.  When
GROUP is given and the decoration asks for a :NONE attach with a :GAP of -1, the gap is
replaced by GROUP's layout gap before geometry is computed, so every caller sees the
same resolved number.  Returns FRAME."
  (let* ((client (frame-shown-client frame))
         (decoration (if client
                         (decoration-for-window client compositor)
                         base)))
    (when (and group
               (eq (decoration-attach decoration) :none)
               (minusp (decoration-gap decoration)))
      (setf decoration
            (decoration-over decoration
                             (list :gap (max 0 (layout-gap
                                                (workspace-effective-layout group)))))))
    (setf (frame-decoration frame) decoration))
  frame)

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
         (group (frame-workspace frame compositor))
         (region (and group (workspace-region group)))
         (output (and region (region-output region)))
         (output-rect (and output (list (output-x output) (output-y output)
                                        (output-width output) (output-height output))))
         (overview-p (and (typep compositor 'rattoon-compositor)
                          (compositor-overview compositor)
                          t))
         (old-active (and nodes (frame-decoration-nodes-active nodes)))
         (old-border-colour
           (and nodes
                (scene:rect-node-color (frame-decoration-nodes-border nodes)))))
    (sync-frame-decoration scene frame x y width height
                           :decoration drawing
                           :content-rect content-rect
                           :active active
                           :visible visible
                           :dim (event-dim compositor :dim-unfocused)
                           :output-rect output-rect
                           :overview-p overview-p)
    (sync-frame-focus-animations compositor frame old-active old-border-colour)
    drawing))

(defun hide-group-chrome (group)
  "Hide every Frame's chrome in GROUP, leaving its clients where they are."
  (dolist (frame (group-frames group))
    (hide-frame-decoration frame))
  group)

(defun placeholder-frame-p (group frame)
  "True when FRAME is GROUP's lone empty tiled frame, not a slot the user split.

A group is born with one empty frame so the first client has somewhere to go (D144),
and closing a client leaves that same frame behind.  It is not a tile to paint: its
background covers the whole region and hides the desktop picture behind the bar
(D310).  A group with more than one tiled frame holds empty leaves the user made by
splitting, and those keep their chrome so the slots stay visible and chooseable."
  (and (frame-empty-p frame)
       (not (member frame (workspace-floating-frames group) :test #'eq))
       (= 1 (container-frame-count (workspace-frames group)))))

;;; ---------------------------------------------------------------------------
;;; Settling one group
;;; ---------------------------------------------------------------------------

(defun restack-pinned-entries (compositor scene entries)
  "Raise every pinned frame in ENTRIES above normal frames and re-place its chrome.

The client and its popups are raised with CF:RAISE-WINDOW-WITH-POPUPS, then the frame
chrome is synced again so the border, bars and dim-behind move with the anchor rather
than staying under the windows now beneath it (D321).  Returns COMPOSITOR."
  (dolist (entry entries)
    (let ((frame (getf entry :frame)))
      (when (and (frame-pinned-p frame) (getf entry :visible))
        (let ((client (frame-shown-client frame)))
          (when client
            (let ((node (cf:surface-scene-node client)))
              (when node
                (cf:raise-window-with-popups compositor node)
                (destructuring-bind (fx fy fw fh) (getf entry :rect)
                  (sync-frame-chrome compositor scene frame fx fy fw fh
                                     (getf entry :active)
                                     (getf entry :visible)
                                     (getf entry :content))))))))))
  compositor)

(defun settle-group (compositor scene focused base group records)
  "Place and paint GROUP from its Shown-frame RECORDS; return its arrangement entries.

RECORDS are the group's SHOWN-FRAMES plists, which already carry each Frame, its Layout
rectangle and whether a maximized sibling hides it.  The Frames' Decorations are
resolved first, then those rectangles are used for both placement and chrome.  Returns
an ordered list of plists, one per Frame, as SETTLE-SCREEN documents."
  (let ((entries '())
        (visible-clients (workspace-visible-clients group)))
    (dolist (record records)
      (resolve-frame-decoration (getf record :frame) compositor base group))
    (dolist (record records)
      (let ((frame (getf record :frame))
            (rect (getf record :rect))
            (visible (getf record :visible)))
        (destructuring-bind (frame-x frame-y frame-width frame-height) rect
          (let* ((client (frame-shown-client frame))
                 (drawing (frame-drawing-decoration frame))
                 (content (multiple-value-list
                           (frame-content-rect drawing frame-x frame-y
                                               frame-width frame-height)))
                 (bar (frame-bar-rect drawing frame-x frame-y
                                      frame-width frame-height))
                 (active (and client (eq client focused)))
                 ;; The arrangement keeps the layout's VISIBLE answer; a lone empty
                 ;; placeholder paints no chrome, which is a separate question (D310).
                 (chrome-visible (and visible
                                      (not (placeholder-frame-p group frame)))))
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
                               active chrome-visible content)
            (push (list :frame frame
                        :rect (list frame-x frame-y frame-width frame-height)
                        :content content
                        :bar bar
                        :active active
                        :visible visible)
                  entries)))))
    (let ((result (nreverse entries)))
      (restack-pinned-entries compositor scene result)
      result)))

(defun refresh-group (compositor scene focused base region group)
  "Resolve and repaint the selected GROUP's chrome without placing its clients."
  (let* ((frames (group-frames group))
         (fullscreen (workspace-fullscreen-frame group))
         (maximized (and (null fullscreen)
                         (group-maximized-frame group)))
         (entries '()))
    (dolist (frame frames)
      (resolve-frame-decoration frame compositor base group))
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
               (visible (if fullscreen
                            (eq frame fullscreen)
                            (or (null maximized) (eq frame maximized))))
               (chrome-visible (and visible
                                    (not (placeholder-frame-p group frame)))))
          (sync-frame-chrome compositor scene frame
                             frame-x frame-y frame-width frame-height
                             active chrome-visible content)
          (push (list :frame frame
                      :rect (list frame-x frame-y frame-width frame-height)
                      :content content
                      :active active
                      :visible visible)
                entries))))
    (restack-pinned-entries compositor scene (nreverse entries))))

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
        (shown-by-region (make-hash-table :test #'eq))
        (arrangement '()))
    (dolist (record (shown-frames compositor))
      (push record (gethash (getf record :region) shown-by-region)))
    (dolist (output (compositor-outputs compositor))
      (dolist (region (region-leaves (first (output-regions output))))
        (let ((selection (region-selection region))
              (records (reverse (gethash region shown-by-region))))
          (dolist (group (coerce (region-groups region) 'list))
            (if (and selection (eq group selection))
                (setf arrangement
                      (nconc arrangement
                             (settle-group compositor scene focused base
                                           group records)))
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
  (sync-blur-capabilities compositor)
  (sync-all-surface-client-blur compositor)
  (sync-all-surface-rule-effects compositor)
  (let ((before (and *animate-layout-changes* (capture-visible-frame-rects compositor))))
    (let ((arrangement (settle-screen compositor)))
      (when before
        (animate-layout-changes compositor before))
      ;; :ALWAYS focus mode follows a layout that moves a new window under a resting
      ;; pointer; the helper lives in POINTER.lisp, loaded after this file (D336).
      (when (fboundp 'maybe-focus-pointer-after-layout)
        (funcall 'maybe-focus-pointer-after-layout compositor))
      (values compositor arrangement))))
