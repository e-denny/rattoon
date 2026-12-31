;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Frames, tabs, workspaces and layouts, checked on symbols.
;;;;
;;;; None of this needs a compositor: a frame's stack, a workspace's tree and a workspace's
;;;; rectangle are data, so the arrangements the model allows -- empty slots, tabs,
;;;; a dwindle half beside a floating half -- are asserted on numbers and lists.
;;;; What a client's configure looks like belongs to tests/unit/rattoon.lisp, which
;;;; has a compositor to ask.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.windows
  (:use #:cl #:rove)
  (:documentation "Tests for frames, tabs, workspaces and layout arithmetic."))

(in-package #:wayland.test.windows)

;;; ---------------------------------------------------------------------------
;;; Frames
;;; ---------------------------------------------------------------------------

(deftest an-empty-frame-holds-nothing
  (let ((frame (rattoon:make-frame)))
    (ok (rattoon:frame-empty-p frame)
        "a frame made with no client is empty")
    (ok (null (rattoon:frame-shown-client frame))
        "an empty frame displays nothing")
    (ok (zerop (rattoon:frame-client-count frame))
        "and counts no clients")))

(deftest a-frame-shows-the-client-that-arrived
  (let ((frame (rattoon:make-frame)))
    (rattoon:frame-add-client frame 'a)
    (rattoon:frame-add-client frame 'b)
    (ok (equal '(a b) (rattoon:frame-stack frame))
        "clients are appended in the order they arrive")
    (ok (eq 'b (rattoon:frame-shown-client frame))
        "the newest client is the tab on top")
    (rattoon:frame-add-client frame 'a)
    (ok (equal '(a b) (rattoon:frame-stack frame))
        "adding a client twice does not duplicate it")
    (ok (eq 'a (rattoon:frame-shown-client frame))
        "and shows the one that was added again")))

(deftest rotating-a-frame-visits-every-tab
  (let ((frame (rattoon:make-frame :stack (list 'a 'b 'c) :shown 0)))
    (ok (eq 'b (rattoon:frame-rotate frame :direction :next))
        "next shows the following tab")
    (ok (eq 'c (rattoon:frame-rotate frame :direction :next))
        "and the one after that")
    (ok (eq 'a (rattoon:frame-rotate frame :direction :next))
        "wrapping at the end")
    (ok (eq 'c (rattoon:frame-rotate frame :direction :previous))
        "previous wraps at the start")
    (let ((single (rattoon:make-frame :stack (list 'only))))
      (ok (eq 'only (rattoon:frame-rotate single :direction :next))
          "a frame with one client rotates to itself"))))

(deftest removing-the-shown-tab-shows-its-neighbour
  (let ((frame (rattoon:make-frame :stack (list 'a 'b 'c) :shown 1)))
    (ok (eq 'b (rattoon:frame-remove-client frame 'b))
        "the removed client is the answer")
    (ok (equal '(a c) (rattoon:frame-stack frame))
        "the stack keeps the others in order")
    (ok (eq 'c (rattoon:frame-shown-client frame))
        "the tab that took its place is shown")
    (rattoon:frame-remove-client frame 'c)
    (ok (eq 'a (rattoon:frame-shown-client frame))
        "removing the last of a tail falls back to the previous tab")
    (ok (null (rattoon:frame-remove-client frame 'never))
        "removing an absent client reports that it was absent")))

(deftest a-frame-hiding-a-tab-reports-one-shown-client
  (let ((group (rattoon:make-workspace :name "1"))
        (a 'a) (b 'b))
    (rattoon:workspace-add-window group a)
    (let ((frame (rattoon:workspace-frame-of group a)))
      (rattoon:workspace-add-window group b :frame frame)
      (ok (equal '(a b) (rattoon:workspace-windows group))
          "a tab is a client of the workspace, in stack order")
      (ok (equal (list b) (remove nil (rattoon:workspace-shown-windows group)))
          "but the workspace displays one client per frame"))))

;;; ---------------------------------------------------------------------------
;;; Empty slots and splitting
;;; ---------------------------------------------------------------------------

(deftest splitting-an-empty-frame-gives-two-empty-slots
  (let* ((group (rattoon:make-workspace :name "1"
                                        :layout (rattoon:make-dwindle-layout)))
         (tree (rattoon:workspace-split-frame group :direction :row)))
    (ok (= 2 (rattoon:container-frame-count tree))
        "the empty frame became two")
    (ok (every #'rattoon:frame-empty-p (rattoon:container-frames tree))
        "and both are empty, waiting for a launch")
    (ok (eq (rattoon:workspace-target-frame group) nil)
        "splitting does not pick a target by itself")
    (rattoon:workspace-focus-frame group (first (rattoon:container-frames tree)))
    (rattoon:workspace-add-window group 'launched)
    (ok (eq 'launched
            (rattoon:frame-shown-client (first (rattoon:container-frames tree))))
        "the client launched into the frame the user selected")
    (ok (rattoon:frame-empty-p (second (rattoon:container-frames tree)))
        "and the other slot is still empty")))

(deftest splitting-a-frame-with-a-client-keeps-the-client
  (let ((group (rattoon:make-workspace :name "1")))
    (rattoon:workspace-add-window group 'a)
    (let* ((tree (rattoon:workspace-split-frame group :direction :column))
           (frames (rattoon:container-frames tree)))
      (ok (= 2 (length frames))
          "one client and one empty slot")
      (ok (eq 'a (rattoon:frame-shown-client (first frames)))
          "the client stayed where it was")
      (ok (rattoon:frame-empty-p (second frames))
          "and the new slot is empty"))))

(deftest closing-a-window-gives-its-frame-back
  (let ((group (rattoon:make-workspace :name "1")))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (ok (= 2 (rattoon:workspace-tab-count group))
        "two clients are two frames in a tiling layout")
    (rattoon:workspace-remove-window group 'b)
    (ok (= 1 (rattoon:workspace-tab-count group))
        "the empty frame left with it")
    (rattoon:workspace-remove-window group 'a)
    (ok (= 1 (rattoon:workspace-tab-count group))
        "but a workspace always keeps one frame for the next client")))

(deftest a-workspace-with-tabs-keeps-the-frame-when-a-tab-closes
  (let ((group (rattoon:make-workspace :name "1")))
    (rattoon:workspace-add-window group 'a)
    (let ((frame (rattoon:workspace-frame-of group 'a)))
      (rattoon:workspace-add-window group 'b :frame frame)
      (rattoon:workspace-remove-window group 'a)
      (ok (= 1 (rattoon:workspace-tab-count group))
          "the frame is still there for its remaining tab")
      (ok (eq 'b (rattoon:frame-shown-client frame))
          "and the remaining tab is shown"))))

;;; ---------------------------------------------------------------------------
;;; Insertion rules
;;; ---------------------------------------------------------------------------

(deftest dwindle-splits-the-focused-frame-across-the-other-axis
  (let* ((group (rattoon:make-workspace :name "1"
                                        :layout (rattoon:make-dwindle-layout)))
         (a 'a) (b 'b) (c 'c))
    (rattoon:workspace-add-window group a)
    (rattoon:workspace-add-window group b)
    (let ((tree (rattoon:workspace-frames group)))
      (ok (eq :row (rattoon:container-depth-direction
                    tree (rattoon:workspace-frame-of group b)))
          "the second client splits the first's space side by side"))
    (rattoon:workspace-add-window group c)
    (let ((tree (rattoon:workspace-frames group)))
      (ok (= 3 (rattoon:container-frame-count tree))
          "every client got its own frame")
      (ok (eq :column (rattoon:container-depth-direction
                       tree (rattoon:workspace-frame-of group c)))
          "the third splits the second's space the other way")
      (ok (equal (list (list 0 0 50 100) (list 50 0 50 50) (list 50 50 50 50))
                 (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 100 100)))
          "and the rectangles follow the splits"))))

(deftest a-dwindle-keeps-a-split-s-axis-when-asked
  (let* ((layout (rattoon:make-dwindle-layout :preserve-split t))
         (group (rattoon:make-workspace :name "1" :layout layout)))
    (dolist (client '(a b c))
      (rattoon:workspace-add-window group client))
    (let* ((tree (rattoon:workspace-frames group))
           (frames (rattoon:container-frames tree)))
      (ok (eq :row (rattoon:container-depth-direction tree (third frames)))
          "the third frame follows the parent split's row axis instead of alternating")
      (ok (equal '((0 0 50 100) (50 0 25 100) (75 0 25 100))
                 (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 100 100)))
          "so three frames sit side by side with the preserved row split"))))

(deftest a-master-option-chooses-where-a-new-frame-goes
  (flet ((windows (layout)
           (let ((group (rattoon:make-workspace :name "1" :layout layout)))
             (dolist (client '(a b c d))
               (rattoon:workspace-add-window group client))
             (rattoon:workspace-windows group))))
    (ok (equal '(a b c d) (windows (rattoon:make-master-stack-layout)))
        "the default appends new frames in layout order")
    (ok (equal '(a d c b)
               (windows (rattoon:make-master-stack-layout :new-on-top t)))
        "new-on-top puts each newcomer at the top of the stack")
    (ok (equal '(d c b a)
               (windows (rattoon:make-master-stack-layout :new-becomes-master t)))
        "new-becomes-master puts each newcomer at the head of the masters")
    (ok (equal '(d c b a)
               (windows (rattoon:make-master-stack-layout :new-on-top t
                                                          :new-becomes-master t)))
        "a new master wins over a new stack top")))

(deftest master-stack-tiles-every-frame-including-empty-ones
  (let* ((group (rattoon:make-workspace :name "1"
                                        :layout (rattoon:make-master-stack-layout
                                                 :master-ratio 1/2)))
         (rects nil))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (rattoon:workspace-split-frame group :direction :row)
    (setf rects (rattoon:workspace-frame-rects group 0 0 1000 600))
    (ok (= 3 (length rects))
        "two clients and an empty slot are three tiles")
    (ok (equal '(0 0 500 600) (rest (first rects)))
        "the master column takes its ratio of the width")
    (ok (equal '(500 0 500 300) (rest (second rects)))
        "the stack column is tiled from the top")
    (ok (equal '(500 300 500 300) (rest (third rects)))
        "and the empty frame still gets its share")))

(deftest a-floating-frame-keeps-the-rectangle-it-was-given
  (let* ((output (rattoon:make-rattoon-output :x 600 :y 0 :width 600 :height 400
                                              :layout (rattoon:make-floating-layout)
                                              :workspace-count 1))
         (group (rattoon:output-selection output)))
    (rattoon:workspace-add-window group 'a)
    (setf (rattoon:frame-rect (rattoon:workspace-frame-of group 'a))
          '(700 50 300 200))
    (ok (equal '((700 50 300 200))
               (mapcar #'rest (rattoon:workspace-frame-rects group 600 0 600 400)))
        "a floating frame is where the user put it")
    (ok (equal '(600 0 600 400)
               (rattoon:clamp-frame-rect '(0 0 900 900) 600 0 600 400))
        "and a rectangle bigger than its output area is clamped to it")))

;;; ---------------------------------------------------------------------------
;;; Workspaces
;;; ---------------------------------------------------------------------------

(deftest an-output-selects-one-of-its-workspaces
  (let* ((output (rattoon:make-rattoon-output :width 800 :height 600
                                              :workspace-count 3))
         (first-workspace (rattoon:output-selection output)))
    (ok (string= "1" (rattoon:workspace-name first-workspace))
        "the first workspace is selected when the output is made")
    (ok (eq (rattoon:output-workspace output "2")
            (rattoon:output-select output "2"))
        "a workspace can be selected by name")
    (ok (string= "2" (rattoon:workspace-name (rattoon:output-selection output)))
        "and the selection is what the output reports")
    (ok (eq first-workspace (rattoon:output-workspace output "1"))
        "the old workspace is still there, just not shown")
    (ok (eq (rattoon:output-workspace output 2)
            (rattoon:output-workspace output "2"))
        "a workspace resolves by its number too")))

(deftest an-output-keeps-its-workspaces-out-of-each-others-way
  (let* ((output (rattoon:make-rattoon-output :width 800 :height 600
                                              :workspace-count 2))
         (one (rattoon:output-workspace output "1"))
         (two (rattoon:output-workspace output "2")))
    (rattoon:workspace-add-window one 'a)
    (rattoon:workspace-add-window two 'b)
    (ok (equal '(a) (rattoon:output-clients output))
        "only the selected workspace's clients are shown")
    (rattoon:output-select output two)
    (ok (equal '(b) (rattoon:output-clients output))
        "selecting the other workspace shows its clients instead")
    (ok (equal '(a b) (rattoon:output-clients output :all t))
        "and every workspace keeps its own arrangement")))

(deftest a-workspace-without-a-layout-falls-back-to-master-stack
  (let ((workspace (rattoon:make-workspace :name "1")))
    (ok (typep (rattoon:workspace-effective-layout workspace) 'rattoon:master-stack)
        "a workspace with no layout falls back to master and stack")
    (setf (rattoon:workspace-layout workspace) (rattoon:make-dwindle-layout))
    (ok (typep (rattoon:workspace-effective-layout workspace) 'rattoon:dwindle)
        "and a workspace's own layout wins")))

(deftest a-workspace-on-its-own-still-has-geometry
  (let ((workspace (rattoon:make-workspace :name "1")))
    (ok (equal (list (list 0 0 1280 800))
               (mapcar #'rest (rattoon:workspace-frame-rects workspace 0 0 1280 800)))
        "a workspace with no output lays out in the default rectangle")
    (ok (typep (rattoon:workspace-effective-layout workspace) 'rattoon:master-stack)
        "and falls back to master and stack")))

(deftest a-workspace-keeps-its-identity-and-rejects-duplicates
  (let* ((output (rattoon:make-rattoon-output :width 800 :height 600
                                              :workspace-count 2))
         (one (rattoon:output-workspace output "1")))
    (ok (string= "1" (rattoon:workspace-name one))
        "a workspace's default name is its number as a string")
    (ok (= 1 (rattoon:workspace-number one))
        "and its number is the positive integer identity")
    (ok (eq :desktop (rattoon:workspace-type one))
        "a workspace starts as a desktop")
    (ok (rattoon:workspace-persistent one)
        "an explicit workspace-count workspace persists")
    (ok (signals (rattoon:output-add-workspace output :name "1" :number 9) 'error)
        "a duplicate name on one output is refused")
    (ok (signals (rattoon:output-add-workspace output :name "dup" :number 1) 'error)
        "a duplicate number on one output is refused")
    (ok (signals (rattoon:output-add-workspace output :number 0) 'error)
        "a non-positive workspace number is refused")
    (let ((named (rattoon:output-add-workspace output :name "code")))
      (ok (= 3 (rattoon:workspace-number named))
          "an unnamed number takes the lowest free positive integer")
      (ok (string= "code" (rattoon:workspace-name named))
          "and keeps the name it was given")
      (ok (eq output (rattoon:workspace-output named))
          "and the workspace belongs to the output that made it"))))

;;; ---------------------------------------------------------------------------
;;; The layout registry
;;; ---------------------------------------------------------------------------

(deftest every-built-in-policy-is-registered
  (dolist (name '(:master :master-stack :dwindle :floating :scrolling :monocle
                  :stacking :tabbed))
    (ok (member name (rattoon:layout-types))
        (format nil "~S is a policy the image knows" name)))
  (dolist (name '(:monocle :scrolling :stacking :floating))
    (ok (typep (rattoon:make-layout name '()) 'rattoon:layout)
        (format nil "~S builds a layout" name)))
  (ok (stringp (rattoon:layout-documentation :scrolling))
      "a policy carries the documentation its file gave it")
  (ok (handler-case (progn (rattoon:make-layout :no-such-layout '()) nil)
        (error () t))
      "an unknown policy is refused, and the error names the known ones"))

(defclass full-workspace (rattoon:layout)
  ()
  (:documentation "A test policy: every frame fills the whole workspace."))

(defmethod rattoon:layout-frame-rects ((layout full-workspace) group x y width height)
  (rattoon:pair-frames-with-rects
   (rattoon:container-frames (rattoon:workspace-frames group))
   (loop repeat (rattoon:container-frame-count (rattoon:workspace-frames group))
         collect (list x y width height))))

(rattoon:define-layout :full-workspace (options)
  ;; The string documents the layout for LAYOUT-DOCUMENTATION; nothing else is left for
  ;; the constructor to configure, so OPTIONS is ignored.
  "Every frame fills the workspace; a test's own policy, registered at load."
  (declare (ignore options))
  (make-instance 'full-workspace))

(deftest a-user-policy-registers-itself
  (ok (member :full-workspace (rattoon:layout-types))
      "a policy a file registers is in the registry")
  (let ((layout (rattoon:make-layout :full-workspace '())))
    (ok (typep layout 'full-workspace)
        "and the registry builds it")
    (let ((group (rattoon:make-workspace :name "1" :layout layout)))
      (rattoon:workspace-add-window group 'a)
      (rattoon:workspace-add-window group 'b)
      (ok (equal (list (list 0 0 800 600) (list 0 0 800 600))
                 (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 800 600)))
          "and its geometry is the geometry it implements"))))

;;; ---------------------------------------------------------------------------
;;; Monocle, stacking and scrolling
;;; ---------------------------------------------------------------------------

(defun three-window-workspace (layout)
  "Return a workspace holding clients A, B and C, with C focused and LAYOUT in charge.

LAYOUT is the layout object the workspace runs; the clients arrive through the ordinary
insertion path, so their frames are whatever LAYOUT makes of three clients."
  (let ((workspace (rattoon:make-workspace :name "1" :layout layout)))
    (dolist (client '(a b c))
      (rattoon:workspace-add-window workspace client))
    workspace))

(deftest monocle-fills-the-workspace-and-shows-one-window
  (let* ((group (three-window-workspace (rattoon:make-monocle-layout)))
         (rects (rattoon:workspace-frame-rects group 0 0 800 600)))
    (ok (equal (list (list 0 0 800 600) (list 0 0 800 600) (list 0 0 800 600))
               (mapcar #'rest rects))
        "every frame is where the monocle draws")
    (ok (equal (list 'c) (rattoon:workspace-visible-clients group))
        "only the focused frame's client is displayed")
    (rattoon:workspace-focus-window group 'a)
    (ok (equal (list 'a) (rattoon:workspace-visible-clients group))
        "and moving the focus moves the monocle")))

(deftest stacking-puts-every-window-on-screen-in-a-pile
  (let* ((group (three-window-workspace (rattoon:make-stacking-layout :step 20)))
         (rects (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 800 600))))
    (ok (equal (list 0 20 40) (mapcar #'second rects))
        "each frame is pushed down by one more step")
    (ok (every (lambda (rect) (= 800 (third rect))) rects)
        "every frame is the workspace's width")
    (ok (equal (list 'a 'b 'c) (rattoon:workspace-visible-clients group))
        "every client is displayed, which is what makes it a stack")
    (ok (= 560 (fourth (third rects)))
        "and each frame is shortened by its offset, so the pile stays inside the workspace")))

(deftest a-stack-step-cannot-push-a-frame-off-the-workspace
  (let* ((group (three-window-workspace (rattoon:make-stacking-layout :step 400)))
         (rects (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 800 600))))
    (ok (< (second (third rects)) 600)
        "the last frame still starts inside the workspace")))

(deftest scrolling-lays-columns-out-as-a-strip
  (let* ((group (three-window-workspace (rattoon:make-scrolling-layout)))
         (rects (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 1000 600))))
    (ok (equal (list -500 0 500) (mapcar #'first rects))
        "the focused column ends at the workspace's right edge and the others are before it")
    (ok (every (lambda (rect) (= 500 (third rect))) rects)
        "each column is the layout's share of the workspace's width")
    (ok (equal (list 'a 'b 'c) (rattoon:workspace-visible-clients group))
        "each column displays its frame's client, so three columns show three windows")))

(deftest a-scrolling-strip-can-centre-itself-in-the-workspace
  (let* ((layout (rattoon:make-scrolling-layout :default-extent 1/3
                                                 :center-underfull-strip t))
         (group (rattoon:make-workspace :name "1" :layout layout)))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (ok (equal '((150 0 300 600) (450 0 300 600))
               (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 900 600)))
        "a strip narrower than the workspace is centred instead of left-aligned")))

(deftest a-scrolling-column-can-stay-centred-on-the-focus
  (let* ((always (rattoon:make-scrolling-layout :default-extent 2/3
                                                 :center-focused :always))
         (group (rattoon:make-workspace :name "1" :layout always)))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (ok (equal '(-450 150)
               (mapcar #'second (rattoon:workspace-frame-rects group 0 0 900 600)))
        "the focused second column is centred, its neighbour on the left")
    (rattoon:workspace-focus-window group 'a)
    (ok (equal '(150 750)
               (mapcar #'second (rattoon:workspace-frame-rects group 0 0 900 600)))
        "moving the focus to the first column centres that one instead")))

(deftest a-scrolling-overflow-can-centre-only-when-it-does-not-fit
  (let* ((on-overflow (rattoon:make-scrolling-layout :center-focused :on-overflow))
         (group (rattoon:make-workspace :name "1" :layout on-overflow)))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (rattoon:workspace-focus-window group 'a)
    (ok (equal '(0 450)
               (mapcar #'second (rattoon:workspace-frame-rects group 0 0 900 600)))
        "a fitting strip keeps the left edge")
    (rattoon:workspace-add-window group 'c)
    (rattoon:workspace-focus-window group 'b)
    (ok (equal '(-225 225 675)
               (mapcar #'second (rattoon:workspace-frame-rects group 0 0 900 600)))
        "an overflowing strip centres the focused middle column"))
  ;; A narrower default extent still accepts Umbriel's spelling of the option.
  (let* ((layout (rattoon:make-layout :scrolling '(:default-extent-fraction 1/3)))
         (group (rattoon:make-workspace :name "1" :layout layout)))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (ok (= 300 (fourth (first (rattoon:workspace-frame-rects group 0 0 900 600))))
        "default-extent-fraction is the same option as default-extent")))

(deftest a-single-scrolling-column-uses-the-whole-workspace
  (let ((group (rattoon:make-workspace :name "1"
                                       :layout (rattoon:make-scrolling-layout))))
    (rattoon:workspace-add-window group 'only)
    (ok (equal (list (list 0 0 1000 600))
               (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 1000 600)))
        "one window is not half a screen scrolled to the edge")))

(deftest scrolling-columns-stack-frames-vertically
  (let ((group (rattoon:make-workspace :name "1"
                                       :layout (rattoon:make-scrolling-layout))))
    (rattoon:workspace-add-window group 'a)
    ;; A vertical split leaves one column of two frames; B goes in the lower half.
    (rattoon:workspace-split-frame group :direction :column)
    (let ((frames (rattoon:container-frames (rattoon:workspace-frames group))))
      (rattoon:workspace-add-window group 'b :frame (second frames)))
    (let ((rects (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 1000 600))))
      (ok (= 1 (length (rattoon:scrolling-columns (rattoon:workspace-frames group))))
          "a column split is one column")
      (ok (equal (list 0 300) (mapcar #'second rects))
          "and its frames stack from the top, each half the height"))))

(deftest a-column-width-belongs-to-the-workspace
  (let* ((output (rattoon:make-rattoon-output :width 1000 :height 600
                                              :layout (rattoon:make-scrolling-layout)
                                              :workspace-count 2))
         (one (rattoon:output-workspace output "1"))
         (two (rattoon:output-workspace output "2")))
    (rattoon:workspace-add-window one 'a)
    (rattoon:workspace-add-window one 'a2)
    (rattoon:workspace-add-window two 'b)
    (ok (= 700 (rattoon:adjust-column-width one 200))
        "widening the workspace's column answers the new width")
    (ok (equal (list (list -400 0 700 600) (list 300 0 700 600))
               (mapcar #'rest (rattoon:workspace-frame-rects one 0 0 1000 600)))
        "and the layout uses it, scrolled so the focused column ends at the right edge")
    (ok (equal (list (list 0 0 1000 600))
               (mapcar #'rest (rattoon:workspace-frame-rects two 0 0 1000 600)))
        "while the output's other workspace keeps its own width")))

;;; ---------------------------------------------------------------------------
;;; Floating frames
;;;
;; A floating frame is a frame of the group that is not in the tree the layout divides.
;; It keeps its own rectangle, so a window can float over the tiles without any policy
;; knowing about it; these tests are the model's, so the windows are symbols.
;; ---------------------------------------------------------------------------

(deftest a-floating-window-joins-a-frame-outside-the-tree
  (let ((group (rattoon:make-workspace :name "1")))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'dialog :float t)
    (ok (= 1 (length (rattoon:workspace-tiled-frames group)))
        "the floating window adds no tile")
    (ok (= 1 (length (rattoon:workspace-floating-frames group)))
        "it has a frame of its own, outside the tree")
    (ok (eq 'dialog (rattoon:frame-shown-client
                     (first (rattoon:workspace-floating-frames group))))
        "and that frame holds it")
    (ok (equal '(a dialog) (rattoon:workspace-windows group))
        "the group holds both, the tiled clients first")
    (ok (equal '(a dialog) (rattoon:workspace-shown-windows group))
        "and shows both")
    (ok (= 2 (rattoon:workspace-tab-count group))
        "the tab count includes the floating frame")
    (ok (eq 'dialog (rattoon:frame-shown-client
                     (rattoon:workspace-frame-of group 'dialog)))
        "the frame is found by its client like any other")))

(deftest a-floating-frame-keeps-its-own-rectangle
  (let* ((output (rattoon:make-rattoon-output :width 1000 :height 600
                                              :layout (rattoon:make-master-stack-layout)
                                              :workspace-count 1))
         (group (rattoon:output-selection output)))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'dialog :float t)
    (let ((rects (rattoon:workspace-frame-rects group 0 0 1000 600)))
      (ok (= 2 (length rects)) "the tile and the floating frame are both reported")
      (ok (equal '(0 0 1000 600) (rest (first rects)))
          "the tile is the whole output area, as the layout says")
      (ok (equal '(167 100 666 400) (rest (second rects)))
          "the floating frame is centred over the tile, not tiled")
      (ok (eq 'dialog (rattoon:frame-shown-client (first (second rects))))
          "and the second rectangle belongs to the floating frame"))))

(deftest a-floating-window-takes-the-keyboard-but-not-the-launch-slot
  (let ((group (rattoon:make-workspace :name "1"
                                       :layout (rattoon:make-monocle-layout))))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (let ((tiled (rattoon:workspace-frame-of group 'b)))
      (rattoon:workspace-add-window group 'dialog :float t)
      (let ((floating (first (rattoon:workspace-floating-frames group))))
        (ok (eq 'dialog (rattoon:workspace-focused group))
            "the floating window has the keyboard")
        (ok (eq tiled (rattoon:workspace-target-frame group))
            "but the launch slot is still the tiled frame the user was in")
        (ok (equal '(b dialog) (rattoon:workspace-visible-clients group))
            "so a monocle keeps its tile and shows the floating window above it")
        (rattoon:workspace-add-window group 'c)
        (ok (not (eq floating (rattoon:workspace-frame-of group 'c)))
            "the next tiled client does not join the floating frame")
        (ok (equal '(dialog) (rattoon:frame-stack floating))
            "which still holds only the window it was made for")))))

(deftest closing-a-floating-window-removes-its-frame
  (let ((group (rattoon:make-workspace :name "1")))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'dialog :float t)
    (ok (eq 'dialog (rattoon:workspace-remove-window group 'dialog))
        "the floating window is removed like any other")
    (ok (null (rattoon:workspace-floating-frames group))
        "and its frame goes with it, because it was made for that client")
    (ok (= 1 (rattoon:workspace-tab-count group))
        "the group is back to its one tile")
    (ok (equal '(a) (rattoon:workspace-windows group))
        "and to its one client")))

(deftest a-floating-window-is-not-split-or-turned-into-a-tile
  (let ((group (rattoon:make-workspace :name "1"))
        (dialog nil))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'dialog :float t)
    (setf dialog (first (rattoon:workspace-floating-frames group)))
    (rattoon:workspace-split-frame group :direction :row)
    (ok (= 2 (length (rattoon:workspace-tiled-frames group)))
        "the split made a second tile")
    (ok (eq dialog (first (rattoon:workspace-floating-frames group)))
        "and left the floating frame untouched")
    (ok (null (member dialog (rattoon:container-frames
                              (rattoon:workspace-frames group))
                       :test #'eq))
        "the floating frame is not in the tree a split divides")))

;;; ---------------------------------------------------------------------------
;;; Group lifecycle
;;; ---------------------------------------------------------------------------

(deftest a-fixed-output-keeps-its-empty-workspaces
  (let* ((output (rattoon:make-rattoon-output :workspace-count 3))
         (two (rattoon:output-workspace output "2")))
    (rattoon:workspace-add-window two 'a)
    (rattoon:workspace-remove-window two 'a)
    (ok (zerop (rattoon:output-prune-workspaces output))
        "a fixed output removes nothing")
    (ok (= 3 (rattoon:output-workspace-count output))
        "and keeps every workspace it was made with")))

(deftest a-dynamic-output-removes-a-workspace-that-lost-its-last-client
  (let* ((output (rattoon:make-rattoon-output :workspace-count 3))
         (two (rattoon:output-workspace output "2")))
    (setf (rattoon:workspace-persistent two) nil)
    (rattoon:workspace-add-window two 'a)
    (rattoon:workspace-remove-window two 'a)
    (ok (= 1 (rattoon:output-prune-workspaces output))
        "an empty dynamic workspace that is not selected goes")
    (ok (= 2 (rattoon:output-workspace-count output))
        "and the persistent workspaces are kept")))

(deftest a-dynamic-output-never-prunes-below-one-workspace
  (let* ((output (rattoon:make-rattoon-output :workspace-count 3)))
    (dolist (workspace (coerce (rattoon:output-workspaces output) 'list))
      (setf (rattoon:workspace-persistent workspace) nil))
    (ok (= 2 (rattoon:output-prune-workspaces output))
        "two empty dynamic workspaces go, leaving the selected one")
    (ok (= 1 (rattoon:output-workspace-count output))
        "so a session cannot prune away its last workspace")))

(deftest a-dynamic-output-keeps-the-workspace-being-shown
  (let* ((output (rattoon:make-rattoon-output :workspace-count 3))
         (one (rattoon:output-workspace output "1")))
    (dolist (workspace (coerce (rattoon:output-workspaces output) 'list))
      (setf (rattoon:workspace-persistent workspace) nil))
    (rattoon:output-select output one)
    (rattoon:workspace-add-window one 'a)
    (rattoon:workspace-remove-window one 'a)
    (rattoon:output-prune-workspaces output)
    (ok (member one (coerce (rattoon:output-workspaces output) 'list) :test #'eq)
        "the selected workspace is where the user is, so it stays")))

(deftest a-dynamic-output-keeps-an-empty-workspace-ahead
  (let* ((output (rattoon:make-rattoon-output :workspace-count 1))
         (one (rattoon:output-workspace output "1")))
    (setf (rattoon:workspace-persistent one) nil)
    (rattoon:workspace-add-window one 'a)
    (let ((ahead (rattoon:output-ensure-empty-ahead output)))
      (ok (and ahead (null (rattoon:workspace-windows ahead)))
          "a workspace with nothing in it is waiting after the selected one")
      (ok (= 2 (rattoon:output-workspace-count output))
          "and the output grew by one")
      (ok (string= "2" (rattoon:workspace-name ahead))
          "numbered directly after the workspace that gained the client")
      (ok (eq one (rattoon:output-selection output))
          "without taking the screen from the user")
      (rattoon:output-prune-workspaces output)
      (ok (rattoon:output-workspace output "2")
          "a prune keeps the ahead workspace while the selected one holds a client"))))

(deftest a-dynamic-output-numbers-the-ahead-workspace-after-the-current-one
  (let* ((output (rattoon:make-rattoon-output :workspace-count 2))
         (one (rattoon:output-workspace output "1"))
         (two (rattoon:output-workspace output "2")))
    (dolist (workspace (list one two))
      (setf (rattoon:workspace-persistent workspace) nil))
    (rattoon:output-select output two)
    (rattoon:output-remove-workspace output one)
    (rattoon:workspace-add-window two 'a)
    (ok (equal '("2" "3") (rattoon:output-workspace-names output))
        "a missing lower number is not reused for the ahead workspace")))

(deftest emptying-a-dynamic-workspace-removes-the-empty-workspace-after-it
  (let* ((output (rattoon:make-rattoon-output :workspace-count 2))
         (one (rattoon:output-workspace output "1"))
         (two (rattoon:output-workspace output "2")))
    (setf (rattoon:workspace-persistent one) nil
          (rattoon:workspace-persistent two) nil)
    (rattoon:output-select output one)
    (rattoon:workspace-add-window one 'a)
    (rattoon:workspace-add-window two 'b)
    (let ((three (rattoon:output-add-workspace output :number 3)))
      (setf (rattoon:workspace-persistent three) nil))
    (rattoon:workspace-remove-window two 'b)
    (ok (null (rattoon:output-workspace output "3"))
        "the empty workspace 3 after the emptied workspace 2 is removed")
    (ok (rattoon:output-workspace output "2")
        "while workspace 2 itself stays")))

(deftest a-new-workspace-is-named-with-the-first-free-number
  (let* ((output (rattoon:make-rattoon-output :workspace-count 2))
         (named (rattoon:output-add-workspace output :name "code")))
    (ok (= 3 (rattoon:workspace-number named))
        "a hand-named workspace gets the lowest free number")
    (let ((created (rattoon:output-add-workspace output)))
      (ok (string= "4" (rattoon:workspace-name created))
          "a default workspace is named after its number")
      (ok (= 4 (rattoon:workspace-number created))
          "and takes the next free number"))))

(deftest a-created-workspace-lands-in-number-order
  (let* ((output (rattoon:make-rattoon-output :workspace-count 1))
         (three (rattoon:output-add-workspace output :name "3" :number 3))
         (group (rattoon:output-add-workspace output)))
    (ok (string= "2" (rattoon:workspace-name group))
        "the hole in the numbering is what a new workspace is called")
    (ok (= 2 (rattoon:workspace-number group))
        "and it gets that number")
    (ok (equal '("1" "2" "3")
               (rattoon:output-workspace-names output))
        "it is inserted where the number belongs, not appended")))

(defun phase-1-remove-ok-p (output workspace)
  "Return T when WORKSPACE was removed from OUTPUT, and NIL otherwise.

Removal signals an error rather than answering NIL when it refuses, so a test that
expects a refusal wraps the call in HANDLER-CASE; this wrapper hands the assertion a
plain boolean for the removal that should succeed."
  (and (rattoon:output-remove-workspace output workspace) t))

(deftest removing-a-workspace-refuses-to-lose-windows-or-the-last-one
  (let* ((output (rattoon:make-rattoon-output :workspace-count 2))
         (one (rattoon:output-workspace output "1"))
         (two (rattoon:output-workspace output "2")))
    (rattoon:workspace-add-window two 'a)
    (ok (handler-case (progn (rattoon:output-remove-workspace output two) nil)
          (error () t))
        "a workspace that still holds a client is refused")
    (ok (phase-1-remove-ok-p output one)
        "an empty workspace can be removed")
    (ok (handler-case (progn (rattoon:output-remove-workspace
                              output (rattoon:output-selection output))
                             nil)
          (error () t))
        "and the last workspace cannot")))

(deftest switching-past-the-end-grows-a-dynamic-output
  (let* ((output (rattoon:make-rattoon-output :workspace-count 2))
         (two (rattoon:output-workspace output "2")))
    (setf (rattoon:workspace-persistent two) nil)
    (rattoon:workspace-add-window two 'a)
    (rattoon:output-select output two)
    (let ((next (rattoon::switch-workspace-by output 1)))
      (ok (= 3 (rattoon:output-workspace-count output))
          "the output grew a workspace rather than wrapping")
      (ok (eq next (aref (rattoon:output-workspaces output) 2))
          "and the answer is the new workspace"))))

(deftest switching-past-the-end-wraps-a-fixed-output
  (let* ((output (rattoon:make-rattoon-output :workspace-count 2))
         (two (rattoon:output-workspace output "2")))
    (rattoon:output-select output two)
    (let ((next (rattoon::switch-workspace-by output 1)))
      (ok (= 2 (rattoon:output-workspace-count output))
          "a fixed output does not grow")
      (ok (eq next (rattoon:output-workspace output "1"))
          "it wraps to the first workspace"))))

;;; ---------------------------------------------------------------------------
;;; Consuming and expelling a scrolling column
;;; ---------------------------------------------------------------------------

(defun scrolling-group-of (&rest columns)
  "Return a scrolling group whose columns hold the client symbols in COLUMNS.

COLUMNS is a list of columns, each a list of client symbols.  Each frame is built with
one client in its stack, so the group's strip is exactly the arrangement asked for."
  (let* ((layout (rattoon:make-layout :scrolling))
         (group (rattoon:make-workspace :name "1" :layout layout))
         (frames (loop for column in columns
                       collect (loop for client in column
                                     for frame = (rattoon:make-frame)
                                     do (setf (rattoon:frame-stack frame) (list client))
                                     collect frame))))
    (rattoon:scrolling-set-columns group frames)
    group))

(defun column-clients (group)
  "Return the clients of GROUP's columns, as a list of lists.

Each inner list holds the clients of one column in that column's own order, which is
what a test compares against after a consume or an expel."
  (loop for column in (rattoon:scrolling-columns (rattoon:workspace-frames group))
        collect (loop for frame in column append (rattoon:frame-stack frame))))

(deftest consuming-a-frame-stacks-it-into-the-column-before
  (let ((group (scrolling-group-of '(a) '(b c) '(d))))
    (setf (rattoon:workspace-focused group) 'b)
    (ok (eq 'b (rattoon:frame-shown-client (rattoon:scrolling-consume-frame group)))
        "the focused frame is the one that moves")
    (ok (equal '((a b) (c) (d)) (column-clients group))
        "it joins the column before it and the old column loses it")))

(deftest consuming-from-the-first-column-does-nothing
  (let ((group (scrolling-group-of '(a) '(b))))
    (setf (rattoon:workspace-focused group) 'a)
    (ok (null (rattoon:scrolling-consume-frame group))
        "there is no column before the first one")
    (ok (equal '((a) (b)) (column-clients group)) "and the strip is unchanged")))

(deftest consuming-out-of-a-two-frame-column-keeps-the-other-frame
  (let ((group (scrolling-group-of '(a) '(b c) '(d))))
    (setf (rattoon:workspace-focused group) 'c)
    (rattoon:scrolling-consume-frame group)
    (ok (equal '((a c) (b) (d)) (column-clients group))
        "only the focused frame moved, and the column it left still has b")))

(deftest expelling-gives-a-frame-its-own-column-after
  (let ((group (scrolling-group-of '(a b c) '(d))))
    (setf (rattoon:workspace-focused group) 'b)
    (ok (eq 'b (rattoon:frame-shown-client (rattoon:scrolling-expel-frame group)))
        "b is the frame that moves")
    (ok (equal '((a c) (b) (d)) (column-clients group))
        "b becomes the column after the one it left")))

(deftest expelling-a-lone-frame-does-nothing
  (let ((group (scrolling-group-of '(a) '(b))))
    (setf (rattoon:workspace-focused group) 'b)
    (ok (null (rattoon:scrolling-expel-frame group))
        "a frame alone in its column is already a column")
    (ok (equal '((a) (b)) (column-clients group)) "and the strip is unchanged")))

(deftest an-edges-maximized-frame-fills-the-workspace-without-the-margin
  (let* ((group (rattoon:make-workspace :name "1"
                                        :layout (rattoon:make-master-stack-layout
                                                 :gap 8 :margin 10)))
         (frame nil))
    (rattoon:workspace-add-window group 'a)
    (rattoon:workspace-add-window group 'b)
    (setf frame (rattoon:workspace-frame-of group 'a)
          (rattoon:frame-maximized-p frame) t
          (rattoon:frame-maximize-to-edges-p frame) t)
    (let ((rects (rattoon:workspace-frame-rects group 0 0 1000 600)))
      (ok (equal '(0 0 1000 600) (rest (first rects)))
          "edges maximize ignores the layout margin and fills the workspace")
      (ok (not (equal (rest (first rects)) (rest (second rects))))
          "the covered frame keeps the layout rectangle"))))

(deftest scrolling-scroll-step-is-between-one-and-a-thousand
  (ok (= 60 (rattoon:scrolling-scroll-step (rattoon:make-scrolling-layout)))
      "a scrolling layout pans 60 logical pixels by default")
  (ok (= 30 (rattoon:scrolling-scroll-step
             (rattoon:make-scrolling-layout :scroll-step 30)))
      "the step is configurable")
  (ok (signals (rattoon:make-scrolling-layout :scroll-step 0))
      "a step below one pixel is refused")
  (ok (signals (rattoon:make-scrolling-layout :scroll-step 1001))
      "a step above a thousand pixels is refused"))
