;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A workspace: an ordered arrangement of frames, and which client has focus.
;;;;
;;;; A workspace is policy state, not protocol state.  It names the clients an output
;;;; has chosen to show together and keeps the frame tree that arranges them.  The same
;;;; client can be in more than one group workspace (a tag) or in exactly one desktop;
;;;; that choice is the workspace's TYPE, and the workspace is the same object either
;;;; way.  A workspace can also be empty, and it can hold a frame with no client in it:
;;;; a slot made on purpose, waiting for a launch.
;;;;
;;;; APPLY-WORKSPACE-LAYOUT is the bridge to the scene: it turns the layout's
;;;; rectangles into node positions and asks each client for its slot's size.  A
;;;; layout computes the rectangles for the frames; the frame decides which of its
;;;; tabbed clients is displayed.

(in-package #:cl-user)

(in-package #:rattoon)

(declaim (special *compositor*))

(defvar *applying-workspace-rules* nil
  "True while workspace declarations are being applied, so adding a workspace cannot
recurse through APPLY-WORKSPACE-RULES forever.")

(defvar *declaration-replaced-default* nil
  "True when a declaration set replaced an output's built-in default workspace.

Bound by the configuration loader, which then settles each output on its
lowest-numbered workspace once the file has been read.")

(defclass workspace ()
  ((name :initarg :name :reader workspace-name)
   (number :initarg :number :initform nil :accessor workspace-number)
   (type :initarg :type :initform :desktop :accessor workspace-type)
   (layout :initarg :layout :initform nil :accessor workspace-layout)
   ;; True when LAYOUT was chosen for this workspace itself -- DEFINE-WORKSPACE
   ;; :layout, SET-WORKSPACE-LAYOUT, SET-LAYOUT or a window rule -- rather than applied
   ;; by an output or session default.  Defaults skip a workspace that carries its own
   ;; layout, so precedence is workspace > output > session regardless of call order
   ;; (D343).
   (layout-explicit-p :initform nil :accessor workspace-layout-explicit-p)
   (frames :initform (make-frame) :accessor workspace-frames)
   (floating :initform nil :accessor workspace-floating-frames)
   (focused :initform nil :accessor workspace-focused)
   (target-frame :initform nil :accessor workspace-target-frame)
   (layout-state :initform nil :accessor workspace-layout-state)
   (output :initarg :output :initform nil :accessor workspace-output)
   ;; Per-workspace overrides for SET-TABS, as a canonical plist of the keys a
   ;; DEFINE-WORKSPACE declaration named.  NIL falls back to the session's settings.
   (tab-options :initform nil :accessor workspace-tab-options)
   ;; Declaration metadata from DEFINE-WORKSPACE.  PERSISTENT-DECLARED-P says the
   ;; declaration named a persistence policy; DECLARED-OUTPUT is the output name the
   ;; declaration targets, kept beside the live owner so a returning connector can
   ;; reclaim its declared workspaces.  BUILT-IN-DEFAULT marks the one dynamic
   ;; workspace a fresh output starts with, so a declaration set can replace it.
   (persistent :initform nil :accessor workspace-persistent)
   (persistent-declared-p :initform nil :accessor workspace-persistent-declared-p)
   (declared-output :initform nil :accessor workspace-declared-output)
   (built-in-default :initform nil :accessor workspace-built-in-default-p)
   ;; Clients that were minimized out of the arrangement: still mapped, hidden, and
   ;; remembered so they can be put back.  They are not in any frame while here, which
   ;; is what makes them leave the layout rather than occupy a slot.
   (minimized :initform nil :accessor workspace-minimized))
  (:documentation
   "One named set of clients arranged together on one output.

NAME is what the workspace is called in bindings and queries, as a string, and NUMBER
is its stable positive-integer identity.  TYPE is :DESKTOP or :GROUP.  LAYOUT is this
workspace's own rule for dividing the output area.  FRAMES is the tree of containers:
its leaves are frames, and a frame holds 0..n clients with one shown.  FLOATING is the
frames that are not in that tree: a floating frame keeps its own rectangle and is laid
over the tiles rather than given a share of the area, so a workspace can hold a file
manager and its dialogs at once.  FOCUSED is the client that had the keyboard when the
workspace was last shown, or NIL.  TARGET-FRAME is the frame a new client should join,
set by focusing an empty frame, or NIL to let the layout decide.  LAYOUT-STATE is a
plist a layout may keep per-workspace settings in -- a scrolling workspace's column
width, for instance.  OUTPUT is the output this workspace belongs to, or NIL for one
that has not been given an output.  TAB-OPTIONS is the per-workspace SET-TABS override
plist a declaration installed; PERSISTENT, PERSISTENT-DECLARED-P, DECLARED-OUTPUT
and BUILT-IN-DEFAULT are the declaration metadata from DEFINE-WORKSPACE.
LAYOUT-EXPLICIT-P marks a layout chosen for this workspace itself, which output and
session layout defaults leave alone."))

(defun make-workspace (&key name number type layout output)
  "A workspace named NAME, numbered NUMBER, of TYPE, using LAYOUT on OUTPUT.

NAME defaults to the empty string and is stored as given.  The workspace starts with one
empty frame, so a client that arrives has somewhere to go.  Returns the workspace."
  (unless (member (or type :desktop) '(:desktop :group))
    (error "a workspace type must be :desktop or :group, not ~S" type))
  (make-instance 'workspace :name (or name "") :number number
                            :type (or type :desktop) :layout layout :output output))

(defun workspace-area (workspace)
  "The rectangle of WORKSPACE's output, or a stand-in for one without an output.

The stand-in is 1280 by 800 at the origin, the size the built-in defaults use, so a
workspace built on its own (in a test, or before an output claims it) still has
geometry to cascade a floating frame into."
  (let ((output (workspace-output workspace)))
    (or (and output (output-layout-area output))
        (list 0 0 1280 800))))

(defun workspace-effective-layout (workspace)
  "The layout that actually divides WORKSPACE's output area.

The workspace's own LAYOUT when it has one, else a master-and-stack layout made for the
occasion, so a caller that asks twice gets two objects but the same geometry."
  (or (workspace-layout workspace)
      (make-master-stack-layout)))

;;; ---------------------------------------------------------------------------
;;; An output's workspace set
;;; ---------------------------------------------------------------------------
;;
;; The workspace set belongs to the output directly.  Every lookup and mutation that a
;; binding, rule or configuration makes goes through these functions, so a workspace is
;; selected by its object, its name or its positive number in exactly one place.

(defun output-workspace-count (output)
  "How many workspaces OUTPUT has now."
  (length (output-workspaces output)))

(defun output-workspace-names (output)
  "The names of OUTPUT's workspaces, in order, as strings."
  (map 'list #'workspace-name (output-workspaces output)))

(defun workspace-name-number (name)
  "NAME read as a positive integer, or NIL when it is not one."
  (and (stringp name)
       (handler-case (let ((number (parse-integer name :junk-allowed nil)))
                       (and (plusp number) number))
         (error () nil))))

(defun output-workspace (output designator)
  "The workspace of OUTPUT named or numbered DESIGNATOR, or NIL.

DESIGNATOR may be a WORKSPACE object (returned when it belongs to OUTPUT), a string or
symbol naming one, or a positive integer workspace number."
  (cond
    ((null designator) nil)
    ((typep designator 'workspace)
     (and (or (null output) (eq (workspace-output designator) output))
          designator))
    ((integerp designator)
     (and (plusp designator)
          (find designator (and output (output-workspaces output))
                :key #'workspace-number :test #'=)))
    ((or (stringp designator) (symbolp designator))
     (let ((name (if (stringp designator) designator (string designator))))
       (find name (and output (output-workspaces output))
             :key #'workspace-name :test #'string=)))
    (t nil)))

(defun output-workspace-index (output workspace)
  "The position of WORKSPACE in OUTPUT's workspace order, or NIL."
  (position workspace (and output (output-workspaces output)) :test #'eq))

(defun output-select (output workspace)
  "Show WORKSPACE on OUTPUT and return it.

WORKSPACE is a workspace of OUTPUT or a name or number for one.  Only the selection
changes here: the caller shows and hides windows, because that is the scene's business.
A workspace that does not belong to OUTPUT is an error rather than a silent NIL."
  (let ((workspace (or (output-workspace output workspace)
                       (error "no workspace named or numbered ~S on output ~S"
                              workspace (and output (output-name output))))))
    (unless (output-workspace-index output workspace)
      (error "the workspace ~S is not on output ~S"
             (workspace-name workspace) (and output (output-name output))))
    (unless (eq (output-selection output) workspace)
      (setf (output-previous-selection output) (output-selection output))
      (setf (output-selection output) workspace))
    workspace))

(defun output-selected-p (output workspace)
  "True when WORKSPACE is what OUTPUT is showing."
  (eq workspace (output-selection output)))

(defun output-clients (output &key all)
  "The clients OUTPUT is showing, or with ALL every client of every one of its workspaces.

The shown clients are those of the selected workspace: one per frame, the frame's tab.  A
client that is a member of two workspaces appears once, in the workspace that is
selected, which is the single-display rule seen from the output's side."
  (if all
      (loop for workspace across (output-workspaces output)
            append (workspace-windows workspace))
      (let ((selection (output-selection output)))
        (and selection (workspace-visible-clients selection)))))

(defun output-next-workspace-number (output)
  "The smallest positive integer OUTPUT does not use as a workspace number or numeric name."
  (let ((numbers (loop for workspace across (output-workspaces output)
                       collect (workspace-number workspace)))
        (names (map 'list #'workspace-name (output-workspaces output))))
    (loop for index from 1
          unless (or (member index numbers :test #'=)
                     (member (format nil "~D" index) names :test #'string=))
            return index)))

(defun output-workspace-slot (output number)
  "Where a workspace numbered NUMBER belongs in OUTPUT's order."
  (let ((workspaces (output-workspaces output)))
    (or (loop for index from 0 below (length workspaces)
              for other = (workspace-number (aref workspaces index))
              when (and other (> other number))
                return index)
        (length workspaces))))

(defun output-effective-default-layout-spec (output compositor)
  "The default layout spec for OUTPUT's workspaces in COMPOSITOR.

OUTPUT's own CONFIGURE-OUTPUT :DEFAULT-LAYOUT comes first, then the session's
SET-DEFAULT-LAYOUT, then the built-in master-and-stack (D343).  OUTPUT may be NIL.
Returns a spec plist."
  (or (and output (output-default-layout-spec output))
      (and compositor (compositor-default-layout-spec compositor))
      (list :type :master)))

(defun apply-default-layout-to-workspace (workspace compositor)
  "Give WORKSPACE its output's effective default layout, unless it has its own.

WORKSPACE keeps an explicit layout -- one set by DEFINE-WORKSPACE :layout,
SET-WORKSPACE-LAYOUT, SET-LAYOUT or a window rule.  A workspace without one takes
OUTPUT's CONFIGURE-OUTPUT :DEFAULT-LAYOUT, then the session's SET-DEFAULT-LAYOUT (D343).
Returns WORKSPACE."
  (when (and workspace (not (workspace-layout-explicit-p workspace)))
    (let* ((output (workspace-output workspace))
           (spec (output-effective-default-layout-spec output compositor)))
      (set-workspace-layout-object workspace spec compositor :explicit nil)))
  workspace)

(defun apply-default-layout-to-output (output compositor)
  "Give every non-explicit workspace of OUTPUT its effective default layout.

Used when CONFIGURE-OUTPUT sets or clears :DEFAULT-LAYOUT, so the output's existing
workspaces follow the new default while a workspace's own layout stays put (D343).
Returns OUTPUT."
  (dolist (workspace (coerce (output-workspaces output) 'list))
    (apply-default-layout-to-workspace workspace compositor))
  output)

(defun output-add-workspace (output &key name number type layout select index persistent
                                    layout-explicit)
  "Add a workspace to OUTPUT and return it.

NAME and NUMBER identify it: a missing number comes from a numeric name or the smallest
free number, and a missing name is the number written as a string.  NAME and NUMBER must
each be unique on OUTPUT.  TYPE defaults to :DESKTOP.  A workspace without LAYOUT takes
the spec SET-WORKSPACE-LAYOUT remembered for its name, then OUTPUT's CONFIGURE-OUTPUT
:DEFAULT-LAYOUT, then the session's SET-DEFAULT-LAYOUT, then master-and-stack; a
remembered setter spec is treated as the workspace's own.  LAYOUT-EXPLICIT true marks an
explicit LAYOUT supplied by DEFINE-WORKSPACE as the workspace's own too.  SELECT says
whether the new workspace becomes the shown one -- false by default.  The workspace is
placed by number unless INDEX gives a zero-based position instead.  PERSISTENT true
keeps the workspace when empty and false (the default) makes it a dynamic workspace that
the output may prune.  Returns the new WORKSPACE."
  (let* ((name (and name (if (stringp name) name (string name))))
         (number (cond
                   (number number)
                   ((and name (workspace-name-number name)))
                   (t (output-next-workspace-number output))))
         (name (or name (format nil "~D" number)))
         (compositor (and (boundp '*compositor*) *compositor*))
         (remembered
           (and compositor
                (cdr (assoc name (compositor-workspace-layout-specs compositor)
                            :test #'string=))))
         (layout (or layout
                     (let ((spec (or remembered
                                     (output-effective-default-layout-spec
                                      output compositor))))
                       (layout-from-spec spec :compositor compositor))))
         (explicit (or layout-explicit (and remembered t)))
         (slot (if index
                   (max 0 (min index (length (output-workspaces output))))
                   (output-workspace-slot output number))))
    (unless (and (integerp number) (plusp number))
      (error "a workspace number must be a positive integer, not ~S" number))
    (when (find number (output-workspaces output) :key #'workspace-number :test #'=)
      (error "output ~S already has a workspace numbered ~D"
             (output-name output) number))
    (when (find name (output-workspaces output) :key #'workspace-name :test #'string=)
      (error "output ~S already has a workspace named ~S"
             (output-name output) name))
    (let ((workspace (make-instance 'workspace
                                    :name name :number number
                                    :type (or type :desktop)
                                    :layout layout :output output)))
      (when persistent
        (setf (workspace-persistent workspace) t))
      (setf (workspace-layout-explicit-p workspace) (and explicit t))
      (setf (output-workspaces output)
            (concatenate 'vector
                         (subseq (output-workspaces output) 0 slot)
                         (vector workspace)
                         (subseq (output-workspaces output) slot)))
      (when (or select (null (output-selection output)))
        (output-select output workspace))
      workspace)))

(defun output-remove-workspace (output workspace)
  "Remove WORKSPACE from OUTPUT and return it, or NIL when it was not there.

An output always keeps one workspace, and a workspace that still holds clients is
refused: a removal that silently dropped windows would be a worse answer than an error,
and the caller that means it can move them first and remove the workspace after.  When
the removed workspace was selected, the workspace before it takes the selection, or the
first one when it was the first."
  (let ((index (output-workspace-index output workspace)))
    (when index
      (when (= 1 (output-workspace-count output))
        (error "an output keeps at least one workspace; ~S is the last one"
               (workspace-name workspace)))
      (when (or (workspace-windows workspace) (workspace-minimized workspace))
        (error "the workspace ~S still holds ~D client~:P; move them before removing it"
               (workspace-name workspace)
               (+ (length (workspace-windows workspace))
                  (length (workspace-minimized workspace)))))
      (setf (output-workspaces output)
            (concatenate 'vector
                         (subseq (output-workspaces output) 0 index)
                         (subseq (output-workspaces output) (1+ index))))
      (setf (workspace-output workspace) nil)
      (when (eq workspace (output-selection output))
        (setf (output-selection output)
              (aref (output-workspaces output) (max 0 (1- index)))))
      (when (eq workspace (output-previous-selection output))
        (setf (output-previous-selection output) nil))
      workspace)))

(defun output-remove-workspace-raw (output workspace)
  "Remove WORKSPACE from OUTPUT without the client or last-workspace checks.

Only the built-in default replacement uses this: the default is empty and the
declaration about to replace it becomes the output's workspace, so the one-workspace
floor must not refuse the swap.  Returns WORKSPACE when it was there, or NIL."
  (let ((index (output-workspace-index output workspace)))
    (when index
      (setf (output-workspaces output)
            (concatenate 'vector
                         (subseq (output-workspaces output) 0 index)
                         (subseq (output-workspaces output) (1+ index))))
      (setf (workspace-output workspace) nil)
      (when (eq workspace (output-selection output))
        (setf (output-selection output) nil))
      (when (eq workspace (output-previous-selection output))
        (setf (output-previous-selection output) nil))
      workspace)))

(defun output-select-lowest-workspace (output)
  "Select OUTPUT's lowest-numbered workspace and return it, or NIL.

Workspaces are kept in number order, so the first element is the lowest-numbered
one.  Used when a session starts and after declarations replace the built-in
default, so the initial selection follows the settled decision that a session
starts on the lowest-numbered workspace of each output."
  (let ((workspaces (output-workspaces output)))
    (when (plusp (length workspaces))
      (let ((lowest (reduce (lambda (a b)
                              (if (< (workspace-number a) (workspace-number b))
                                  a b))
                            workspaces)))
        (setf (output-selection output) lowest)
        lowest))))

(defun output-dynamic-p (output)
  "True when OUTPUT has a dynamic workspace inventory.

A workspace is dynamic when its PERSISTENT flag is NIL: an undeclared workspace made
on demand, or a declared workspace whose declaration said :PERSISTENT NIL.  An output
holding only persistent workspaces is fixed: it wraps at the ends, does not create an
empty workspace ahead of a launch, and never prunes.  A declared persistent set is
therefore a fixed inventory, while an output with an on-demand workspace grows and
prunes around it."
  (some (lambda (workspace) (not (workspace-persistent workspace)))
        (coerce (output-workspaces output) 'list)))

(defun workspace-prunable-p (workspace output)
  "Whether an empty WORKSPACE on OUTPUT may be removed.

Persistence is the sole policy: a persistent workspace stays empty and a dynamic one
(an undeclared workspace, or one declared :PERSISTENT NIL) is pruned once it is no
longer shown.  OUTPUT is accepted for symmetry with the other output workspace helpers."
  (declare (ignore output))
  (not (workspace-persistent workspace)))

(defun output-prune-workspaces (output &optional (compositor (and (boundp '*compositor*) *compositor*)))
  "Remove the empty workspaces OUTPUT no longer needs, and return the count.

A workspace is removed when it is dynamic and empty, is not the selected one -- a user
sitting in an empty workspace is not surprised by it disappearing -- and OUTPUT would
still have at least one workspace without it.  When the selected workspace holds a
client, the empty dynamic workspace immediately after it is the ahead workspace the
next launch or step expects, so it is kept; emptying the selected workspace lets that
ahead workspace go.  :EMPTY-ABOVE protects the leading empty workspace.  Returns how
many workspaces were removed."
  (let* ((removed 0)
         (empty-above (and compositor (compositor-empty-above compositor)))
         (selection (output-selection output))
         (ahead (and selection
                     (not (workspace-empty-p selection))
                     (output-next-workspace-after output selection))))
    (dolist (workspace (coerce (output-workspaces output) 'list))
      (when (and (> (output-workspace-count output) 1)
                 (not (eq workspace selection))
                 (not (eq workspace ahead))
                 (workspace-empty-p workspace)
                 (workspace-prunable-p workspace output)
                 (not (and empty-above
                           (eq workspace (aref (output-workspaces output) 0)))))
        (when (output-remove-workspace output workspace)
          (incf removed))))
    removed))

(defun output-ensure-leading-empty-workspace (output &optional compositor)
  "Make sure OUTPUT has an empty workspace at the front when EMPTY-ABOVE is on.

Only a dynamic output (one holding a non-persistent workspace) does anything,
because the option is a workspace-inventory policy.
The leading workspace is empty and stays empty: if the first workspace holds clients a
new empty workspace is inserted before it.  Returns the leading workspace, or NIL when
none was needed."
  (when (and (output-dynamic-p output)
             (or (and compositor (compositor-empty-above compositor))
                 (and (boundp '*compositor*) *compositor*
                      (compositor-empty-above *compositor*)))
             (plusp (output-workspace-count output)))
    (let ((first (aref (output-workspaces output) 0)))
      (if (workspace-empty-p first)
          first
          (output-add-workspace output :index 0)))))

(defun output-next-workspace-number-after (output workspace)
  "The lowest free positive workspace number greater than WORKSPACE's number.

Used when a dynamic output creates the empty workspace that follows the workspace the
user is in.  A freed lower number is not reused for this ahead workspace: adding a
client to workspace 2 creates workspace 3 even when workspace 1 is no longer present."
  (let ((numbers (map 'list #'workspace-number (output-workspaces output)))
        (names (map 'list #'workspace-name (output-workspaces output))))
    (loop for candidate from (1+ (workspace-number workspace))
          unless (or (member candidate numbers :test #'=)
                     (member (format nil "~D" candidate) names :test #'string=))
            return candidate)))

(defun output-ensure-empty-ahead (output)
  "In a dynamic output, make sure there is an empty workspace after the selected one.

This is the create-on-demand half: a client added to the workspace the user is in
leaves an empty workspace after it.  A new ahead workspace takes the next free number
after the selected workspace rather than a hole earlier in the output, so workspace 2
gets workspace 3 even when workspace 1 has been pruned.  A fixed output does nothing
here.  Returns the empty workspace, whether it was created or already there, or NIL when
nothing was needed."
  (when (output-dynamic-p output)
    (output-ensure-leading-empty-workspace output)
    (let* ((workspaces (coerce (output-workspaces output) 'list))
           (selection (output-selection output))
           (index (or (position selection workspaces :test #'eq) 0))
           (after (nthcdr (1+ index) workspaces)))
      (or (find-if #'workspace-empty-p after)
          (when (and selection (workspace-windows selection))
            (output-add-workspace
             output
             :number (output-next-workspace-number-after output selection)))))))

(defun output-next-workspace-after (output workspace)
  "The workspace immediately after WORKSPACE in OUTPUT's ordered set, or NIL."
  (let ((index (output-workspace-index output workspace)))
    (when index
      (let ((workspaces (output-workspaces output)))
        (and (< (1+ index) (length workspaces))
             (aref workspaces (1+ index)))))))

(defun output-remove-empty-workspace-after (output workspace &optional compositor)
  "Remove the empty dynamic workspace immediately after WORKSPACE on OUTPUT.

This is what keeps a dynamic output from leaving an automatically created workspace
behind when WORKSPACE loses its last client.  The workspace being shown is never
removed, a persistent workspace stays, and :EMPTY-ABOVE protects a leading empty
workspace.  Returns the removed workspace, or NIL when nothing was removed."
  (let ((following (output-next-workspace-after output workspace)))
    (when (and following
               (> (output-workspace-count output) 1)
               (not (eq following (output-selection output)))
               (workspace-empty-p following)
               (workspace-prunable-p following output)
               (not (and compositor
                         (compositor-empty-above compositor)
                         (eq following (aref (output-workspaces output) 0)))))
      (output-remove-workspace output following))))

(defun output-live-workspaces (output)
  "The workspaces of OUTPUT that hold at least one client, in order."
  (remove-if (lambda (workspace) (null (workspace-windows workspace)))
             (coerce (output-workspaces output) 'list)))

(defun output-show-workspace (output workspace visible)
  "Show or hide WORKSPACE's clients on OUTPUT.

VISIBLE true shows each frame's tab and hides the other members of the frame; NIL hides
the whole workspace.  A workspace that is not selected is not shown, whatever VISIBLE
says, because an output displays one workspace and the selection is the answer to which.
Only the scene nodes change here.  Returns WORKSPACE."
  (let ((shown (and visible (output-selected-p output workspace)
                    (workspace-visible-clients workspace))))
    (dolist (frame (append (container-frames (workspace-frames workspace))
                           (workspace-floating-frames workspace)))
      (dolist (client (frame-stack frame))
        (let ((node (and client (cf:surface-scene-node client))))
          (when node
            (setf (scene:node-visible-p node)
                  (and shown (member client shown :test #'eq) t)))))))
  workspace)

(defun workspace-layout-setting (workspace key &optional default)
  "WORKSPACE's own setting called KEY, or DEFAULT.

A policy's per-workspace state -- a scrolling workspace's column width, the frame a
stack was last scrolled to -- goes here under the keyword the policy names."
  (getf (workspace-layout-state workspace) key default))

(defmethod (setf workspace-layout) :around (layout workspace)
  "Keep WORKSPACE's frames where they are when the layout is replaced.

A tiling layout computes each frame's rectangle and keeps none; the floating layout
gives every frame the rectangle it remembers (FRAME-RECT) and cascades a frame that has
none.  Without recording the rectangles in force first, converting a workspace from
:master to :floating forgot where every window was and cascaded them from the corner, so
the keypress meant to free the windows moved them all (D249).  Each frame that holds a
client gets the rectangle the old layout gave it, so the new layout starts from what is
on the screen; a tiling layout ignores FRAME-RECT and arranges the same frames by its own
rule.  A workspace with no output has no place on a screen yet and nothing to record."
  (when (and layout (not (eq layout (workspace-layout workspace))))
    (let ((area (workspace-area workspace)))
      (dolist (rect (workspace-frame-rects workspace
                                           (first area) (second area)
                                           (third area) (fourth area)))
        (let ((frame (first rect)))
          ;; A maximized or fullscreen frame is drawn at the workspace's area, not at its
          ;; own rectangle, so recording that would make it restore into the whole area.
          (when (and (frame-stack frame)
                     (not (frame-maximized-p frame))
                     (not (frame-fullscreen-p frame)))
            (setf (frame-rect frame) (rest rect)))))))
  (call-next-method))

(defun (setf workspace-layout-setting) (value workspace key)
  "Store VALUE as WORKSPACE's own layout setting KEY and return VALUE."
  (setf (getf (workspace-layout-state workspace) key) value))

(defun workspace-tab-option (workspace key compositor)
  "The tab setting KEY in force for WORKSPACE in COMPOSITOR.

A workspace declaration's :TABS plist wins for that workspace; an omitted key falls
back to the session's SET-TABS value on COMPOSITOR, or to rattoon's built-in default
when COMPOSITOR is NIL.  KEY is one of :DEFAULT-DISPLAY, :NEW-TAB-POSITION,
:WRAP-FOCUS, :SCROLL-SWITCHES-TABS and :MIDDLE-CLICK-CLOSES."
  (let ((overrides (and workspace (workspace-tab-options workspace))))
    (if (and overrides (member key overrides))
        (getf overrides key)
        (if compositor
            (case key
              (:default-display (compositor-default-display compositor))
              (:new-tab-position (compositor-new-tab-position compositor))
              (:wrap-focus (compositor-wrap-focus compositor))
              (:scroll-switches-tabs (compositor-scroll-switches-tabs compositor))
              (:middle-click-closes (compositor-middle-click-closes compositor)))
            (case key
              (:default-display :normal)
              (:new-tab-position :end)
              (:wrap-focus t)
              (:scroll-switches-tabs nil)
              (:middle-click-closes nil))))))

;;; ---------------------------------------------------------------------------
;;; The clients of a workspace
;;; ---------------------------------------------------------------------------

(defun workspace-tiled-frames (workspace)
  "The frames the layout arranges: the leaves of WORKSPACE's tree, in layout order."
  (container-frames (workspace-frames workspace)))

(defun workspace-floating-frame-p (workspace frame)
  "True when FRAME is one WORKSPACE's layout does not tile.

A frame in WORKSPACE-FLOATING-FRAMES was made outside the arrangement for a client that
asked to float.  A frame of a workspace whose layout floats -- the :floating layout -- is also
its own even though it stays a leaf of the tree, because that layout keeps each frame at
its FRAME-RECT rather than dividing the space.  A drag that moves a window and a nudge
that moves it by key both ask this question, so the two gestures agree about which
windows are free."
  (and frame workspace
       (or (member frame (workspace-floating-frames workspace) :test #'eq)
           (layout-floats-p (workspace-effective-layout workspace)))))

(defun workspace-floating-shown (workspace)
  "The displayed client of each floating frame of WORKSPACE, in the order they arrived."
  (mapcar #'frame-shown-client (workspace-floating-frames workspace)))

(defun workspace-windows (workspace)
  "Every client of WORKSPACE, in layout order: the tiled frames, then the floating ones.

An empty frame contributes nothing.  A floating frame is not in the tree the layout
divides, so its clients come after every tiled client.  Returns a fresh list, so a
caller may walk it while removing clients."
  (append (container-clients (workspace-frames workspace))
          (loop for frame in (workspace-floating-frames workspace)
                append (frame-stack frame))))

(defun workspace-empty-p (workspace)
  "True when WORKSPACE holds no client, tiled, floating or minimized."
  (and (null (workspace-windows workspace))
       (null (workspace-minimized workspace))))

(defun workspace-shown-windows (workspace)
  "The displayed client of each frame of WORKSPACE, in layout order.

This is what a workspace actually puts on the screen: one client per frame, the frame's
tab, the tiled frames first and the floating ones after them.  A frame that is empty
contributes NIL, so the tiled part stays aligned with CONTAINER-FRAMES and an empty
slot is still visible as a position."
  (append (mapcar #'frame-shown-client (container-frames (workspace-frames workspace)))
          (workspace-floating-shown workspace)))

(defun workspace-frame-of (workspace client)
  "The frame of WORKSPACE holding CLIENT, tiled or floating, or NIL when none does."
  (or (container-frame-of (workspace-frames workspace) client)
      (find-if (lambda (frame) (member client (frame-stack frame) :test #'eq))
               (workspace-floating-frames workspace))))

(defun workspace-note-focus (workspace window)
  "Make WINDOW the focused client of WORKSPACE and note where a launch belongs.

A tiled window also becomes the slot the next client joins.  A floating window takes
the keyboard but not the slot: the next client that belongs in the tiling goes where
the user was working, rather than into the floating frame's place on the screen, and a
DISPLAY of :SINGLE keeps showing the tiled frame the user was in."
  (let ((frame (workspace-frame-of workspace window)))
    (setf (workspace-focused workspace) window)
    (when (and frame
               (not (member frame (workspace-floating-frames workspace) :test #'eq)))
      (setf (workspace-target-frame workspace) frame))
    window))

(defun workspace-window-index (workspace window)
  "The position of WINDOW in WORKSPACE's layout order, or NIL when it is not there."
  (position window (workspace-windows workspace) :test #'eq))

;;; ---------------------------------------------------------------------------
;;; Clients joining and leaving
;;; ---------------------------------------------------------------------------

(defun workspace-insert-frame (workspace frame &key target direction before)
  "Put FRAME into WORKSPACE beside TARGET and return FRAME.

TARGET defaults to the last frame, which appends the new one in layout order.
DIRECTION defaults to :ROW and only a layout that reads the tree (DWINDLE) cares.
BEFORE places FRAME ahead of TARGET in layout order rather than after it."
  (let* ((tree (workspace-frames workspace))
         (target (or target (container-last-frame tree)))
         (direction (or direction :row)))
    (setf (workspace-frames workspace)
          (if (eq tree target)
              (if before
                  (make-frame-split frame tree :direction direction)
                  (make-frame-split tree frame :direction direction))
              (container-insert-frame tree frame
                                      :target target
                                      :direction direction
                                      :before before)))
    frame))

(defparameter +floating-cascade-offset+ 32
  "How far each new floating frame is offset from the last, in pixels.

A floating window would otherwise arrive exactly where the last one is, which makes the
second one look as if it never appeared.")

(defun window-size-hints (window)
  "WINDOW's xdg_toplevel minimum and maximum size hints.

Returns four values, the minimum width and height and the maximum width and height.  A
zero maximum means the client set no limit, which is what the protocol says.  A window
with no toplevel role answers zeroes, so a caller can treat the hints as absent."
  (let* ((shell (and (typep window 'srv:surface)
                     (srv:surface-shell-surface window)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (if (typep toplevel 'srv:xdg-toplevel)
        (values (srv:xdg-toplevel-min-width toplevel)
                (srv:xdg-toplevel-min-height toplevel)
                (srv:xdg-toplevel-max-width toplevel)
                (srv:xdg-toplevel-max-height toplevel))
        (values 0 0 0 0))))

(defun window-preferred-size (window)
  "The size WINDOW's client chose for itself, as (WIDTH HEIGHT), or NIL.

The surface's current buffer is the client's own idea of its size -- what it picked
before the compositor asked for anything -- which is the honest first rectangle for a
window that floats, where nothing else decides a size.  The xdg_toplevel's minimum and
maximum hints bound it, because a client that states a range means it.  A surface with
no buffer yet -- or something that is not a surface at all, which is what a test's
pseudo-client is -- answers NIL, and the caller falls back to its own geometry."
  (let* ((buffer (and (typep window 'srv:surface)
                      (srv:surface-current-buffer window)))
         (width (and buffer (cf.render:buffer-pixel-width buffer)))
         (height (and buffer (cf.render:buffer-pixel-height buffer))))
    (when (and width height (plusp width) (plusp height))
      (multiple-value-bind (minimum-width minimum-height maximum-width maximum-height)
          (window-size-hints window)
        (list (max (or minimum-width 0)
                   (if (and maximum-width (plusp maximum-width))
                       (min maximum-width width)
                       width))
              (max (or minimum-height 0)
                   (if (and maximum-height (plusp maximum-height))
                       (min maximum-height height)
                       height)))))))

(defun workspace-add-floating-window (workspace window)
  "Put WINDOW in a new floating frame of WORKSPACE and return the frame.

The frame is made outside the workspace's tiled tree, so no layout divides the space for
it.  It is centred in the workspace area -- a window floats to be seen, and a column of
windows is what it floated out of -- and sized to what the client asked for, the
surface's buffer bounded by its size hints, because a floating window's size is the
client's, not the compositor's; a client with no buffer yet gets two thirds of the area.  A second and
third floating window step down and right from that middle rather than landing on the
first.  The client joins the frame as its tab, which is what makes a dialog with a
floating window of its own fit the model.  Returns the frame."
  (let* ((frames (workspace-floating-frames workspace))
         (rect (workspace-area workspace))
         (area-width (third rect))
         (area-height (fourth rect))
         (size (or (window-preferred-size window)
                   (list (floor (* 2 area-width) 3) (floor (* 2 area-height) 3))))
         (placement (centred-window-rect (length frames)
                                         (first rect) (second rect)
                                         area-width area-height
                                         (first size) (second size)
                                         :offset +floating-cascade-offset+))
         (frame (make-frame
                 :rect (clamp-frame-rect placement
                                         (first rect) (second rect)
                                         area-width area-height))))
    (frame-add-client frame window)
    (setf (workspace-floating-frames workspace) (append frames (list frame)))
    frame))

(defun workspace-float-window (workspace window)
  "Move WINDOW out of WORKSPACE's arrangement and into a floating frame of its own.

WORKSPACE-ADD-WINDOW floats a window that is new to the workspace; this is the other request,
the one a rule with :REAPPLY makes about a window that is already tiled: the client keeps
its membership and leaves the tile it was sharing, its frame is forgotten when that leaves
nothing in it, and it is given a rectangle of its own.  A window that already floats is
left where it is, and one that is not in this workspace at all is not this function's
business.  Returns the floating frame, or NIL."
  (let ((frame (workspace-frame-of workspace window)))
    (cond
      ((null frame) nil)
      ((member frame (workspace-floating-frames workspace) :test #'eq) frame)
      (t
       (frame-remove-client frame window)
       (workspace-forget-empty-frame workspace frame)
       (workspace-add-floating-window workspace window)))))

(defun workspace-forget-empty-frame (workspace frame)
  "Drop FRAME from WORKSPACE if it is empty, and return true when it went.

A floating frame is made for its client, so it goes when it is empty.  A tiled frame
goes unless it is the workspace's only one, because a workspace always keeps a frame to put the
next client in (D144).  A removed frame also stops being the slot a launch fills.
Callers check that FRAME is empty; this only decides whether to keep it."
  (when (and (frame-empty-p frame)
             (cond
               ((member frame (workspace-floating-frames workspace) :test #'eq)
                (setf (workspace-floating-frames workspace)
                      (remove frame (workspace-floating-frames workspace) :test #'eq))
                t)
               ((> (container-frame-count (workspace-frames workspace)) 1)
                (setf (workspace-frames workspace)
                      (container-without-frame (workspace-frames workspace) frame))
                t)))
    (when (eq (workspace-target-frame workspace) frame)
      (setf (workspace-target-frame workspace) nil))
    (unless (or (member frame (workspace-floating-frames workspace) :test #'eq)
                (member frame (container-frames (workspace-frames workspace))
                        :test #'eq))
      (remove-frame-decoration frame))
    t))

(defun workspace-add-window (workspace window &key frame (focus t) float
                                             (default-display :normal)
                                             (new-tab-position :end))
  "Add WINDOW to WORKSPACE and return WINDOW.

WINDOW is a mapped toplevel client.  FRAME, when given, is the frame the client joins
as a tab and shown; that is the explicit 'move this into that workspace' case.  Otherwise
the client goes where the workspace is set up to put it:

- a new floating frame, when FLOAT is true, so a rule can give a window the rectangle
  it asked for instead of a tile (WORKSPACE-ADD-FLOATING-WINDOW);
- the target frame, when the user focused an empty one, so a launch fills the slot
  that was chosen;
- the workspace's only frame, when it is still empty, so the first client fills the workspace
  rather than sitting beside an empty slot;
- a tab in the target or focused frame when DEFAULT-DISPLAY is :TABBED, so a window that
  would have started a new column joins the active frame instead;
- a new frame, by the layout's insertion rule: appended for MASTER-STACK, split off
  the focused frame for DWINDLE, cascaded for FLOATING.

NEW-TAB-POSITION is :END (the default, append the newcomer to the frame's stack) or
:AFTER-ACTIVE (insert it beside the shown tab); it only matters when the client joins a
frame that already holds clients, including the :TABBED default-display case.  A client
already in the workspace keeps its place, and a client added to a second frame of the
same workspace is moved there.  FLOAT applies only to a client that is not in the
workspace yet,
because moving one out of the arrangement it was tiled in is a different request.  FOCUS
defaults to true and makes WINDOW the workspace's focused client; pass NIL to add without
taking the keyboard."
  (let ((existing (workspace-frame-of workspace window))
        (after-active (eq new-tab-position :after-active)))
    (cond
      (frame (frame-add-client frame window :after-active after-active))
      (existing (frame-show-client existing window))
      (float (workspace-add-floating-window workspace window))
      (t
       (let* ((tree (workspace-frames workspace))
              (frames (container-frames tree))
              (target (workspace-target-frame workspace))
              (layout (workspace-effective-layout workspace)))
         (cond
           ((and target (member target frames :test #'eq) (frame-empty-p target))
            (frame-add-client target window))
           ((and (= 1 (length frames)) (frame-empty-p (first frames)))
            (frame-add-client (first frames) window))
           ((eq default-display :tabbed)
            (let ((anchor (or (and target (member target frames :test #'eq) target)
                              (and (workspace-focused workspace)
                                   (workspace-frame-of workspace
                                                       (workspace-focused workspace)))
                              (container-last-frame tree))))
              (frame-add-client anchor window :after-active after-active)))
           (t
            (let* ((anchor (or (and target (member target frames :test #'eq) target)
                               (and (workspace-focused workspace)
                                    (workspace-frame-of workspace
                                                        (workspace-focused workspace)))
                               (container-last-frame tree)))
                   (new-frame (make-frame)))
              (ecase (layout-insertion layout)
                (:column
                 (let ((index (layout-insertion-index layout workspace)))
                   (cond
                     ((and index (zerop index))
                      (workspace-insert-frame workspace new-frame
                                              :target (first frames)
                                              :direction :row :before t))
                     ((and index (<= 0 index (length frames)))
                      (workspace-insert-frame workspace new-frame
                                              :target (nth (1- index) frames)
                                              :direction :row))
                     (t
                      (workspace-insert-frame workspace new-frame
                                              :target (container-last-frame tree)
                                              :direction :row)))))
                (:scroll
                 ;; A scrolling strip takes the newcomer as a column at the right, which
                 ;; is a :ROW split with the whole existing strip on one side; the
                 ;; layout flattens nested row splits, so it reads as one more column.
                 (setf (workspace-frames workspace)
                       (make-frame-split tree new-frame :direction :row)))
                (:split
                 (multiple-value-bind (direction before)
                     (layout-split-placement layout workspace anchor)
                   (workspace-insert-frame workspace new-frame
                                           :target anchor
                                           :direction direction
                                           :before before)))
                (:float
                 (let ((rect (workspace-area workspace)))
                   (setf (frame-rect new-frame)
                         (cascade-rect (length frames)
                                       (first rect) (second rect)
                                       (third rect) (fourth rect)
                                       :offset (max 1 (layout-gap layout)))))
                 (workspace-insert-frame workspace new-frame
                                         :target (container-last-frame tree)
                                         :direction :row)))
              (frame-add-client new-frame window)))))))
    (when focus
      (workspace-note-focus workspace window))
    ;; A client added to the current workspace makes the next workspace ready, so the
    ;; user can move on without first creating one by hand.
    (let ((output (workspace-output workspace)))
      (when (and output (eq workspace (output-selection output)))
        (output-ensure-empty-ahead output)))
    window))

(defun workspace-remove-window (workspace window)
  "Remove WINDOW from WORKSPACE and return WINDOW, or NIL when it was not there.

When the removed window had the focus, the window that takes its place in layout order
gets the focus; at the end of the list that is the previous window, and an empty workspace
has no focused window.  A tiled frame left empty is removed from the tree unless it is
the workspace's only frame, so closing a window gives its space back but a workspace always has
a frame to put the next one in; a floating frame left empty is removed altogether,
because it was made for that client and has no slot to keep.  This is the answer to the
keyboard question a closing window raises, made where the layout order is known."
  (let ((was-minimized (member window (workspace-minimized workspace) :test #'eq)))
    (setf (workspace-minimized workspace)
          (remove window (workspace-minimized workspace) :test #'eq))
    (let* ((frame (workspace-frame-of workspace window)))
      (when frame
        (let ((before (workspace-windows workspace))
              (was-focused (eq window (workspace-focused workspace))))
          (frame-remove-client frame window)
          (workspace-forget-empty-frame workspace frame)
          (when was-focused
            (let* ((index (or (position window before :test #'eq) 0))
                   (after (remove window before :test #'eq)))
              (setf (workspace-focused workspace)
                    (if (< index (length after))
                        (nth index after)
                        (car (last after)))
                    (workspace-target-frame workspace)
                    (let ((focus (workspace-focused workspace)))
                      (and focus (workspace-frame-of workspace focus))))))))
      (when (and (or frame was-minimized)
                 (workspace-output workspace)
                 (workspace-empty-p workspace))
        (output-remove-empty-workspace-after
         (workspace-output workspace)
         workspace
         (and (boundp '*compositor*) *compositor*)))
      (and (or frame was-minimized) window))))

(defun workspace-focus-window (workspace window)
  "Make WINDOW the focused window of WORKSPACE and return it.

WINDOW must already be in the workspace; a window that is not there is refused with NIL
rather than silently focused, because a focused window that the layout does not
contain cannot be drawn or typed at.  Focusing a client that lives in a frame with
several shows its tab, so cycling windows and cycling tabs are the same key."
  (let ((frame (workspace-frame-of workspace window)))
    (when frame
      (frame-show-client frame window)
      (workspace-note-focus workspace window))))

(defun workspace-focus-frame (workspace frame)
  "Make FRAME the slot the next client joins, and show and focus its client.

FRAME must be one of the workspace's frames.  An empty frame has no client to focus, so
the workspace's focused client is left alone; the frame is remembered as the target, which
is the point of focusing an empty slot: the next launch fills it.  Returns FRAME, or
NIL when it is not in the workspace."
  (when (member frame (container-frames (workspace-frames workspace)) :test #'eq)
    (setf (workspace-target-frame workspace) frame)
    (let ((client (frame-shown-client frame)))
      (when client
        (setf (workspace-focused workspace) client)))
    frame))

;;; ---------------------------------------------------------------------------
;;; Frames and tabs
;;; ---------------------------------------------------------------------------

(defun workspace-split-frame (workspace &key frame (direction :row))
  "Split the selected frame of WORKSPACE in two and return the new tree.

FRAME defaults to the target frame, else the focused client's frame, else the workspace's
only frame.  An empty frame splits into two empty frames, which is how a user lays out
slots before launching anything; a frame with a client keeps it and gains an empty
neighbour.  DIRECTION is :ROW or :COLUMN.  The target becomes the frame the next
client joins, so the user chooses which of the two to fill."
  (let* ((tree (workspace-frames workspace))
         (frames (container-frames tree))
         (target (workspace-target-frame workspace))
         (focused (and (workspace-focused workspace)
                       (workspace-frame-of workspace (workspace-focused workspace))))
         (frame (or (and frame (member frame frames :test #'eq) frame)
                    (and target (member target frames :test #'eq) target)
                    (and focused (member focused frames :test #'eq) focused)
                    (container-first-frame tree))))
    (setf (workspace-frames workspace)
          (container-split-frame tree frame :direction direction))
    (workspace-frames workspace)))

(defun workspace-rotate-frame (workspace &key frame (direction :next) (wrap t))
  "Show the next (:NEXT) or previous (:PREVIOUS) tab of FRAME and return the client.

FRAME defaults to the frame of the focused client; a client that is not in a frame of
this workspace is refused with NIL.  WRAP defaults to true, so the ends join up; NIL stops at
the first or last tab (SET-TABS :WRAP-FOCUS).  The newly shown client takes the focus, so
rotating a frame also moves the keyboard into it, which is what makes a tab click and a
tab key do the same thing."
  (let* ((frame (or frame
                    (and (workspace-focused workspace)
                         (workspace-frame-of workspace (workspace-focused workspace)))))
         (client (and frame (frame-rotate frame :direction direction :wrap wrap))))
    (when client
      (workspace-note-focus workspace client))
    client))

(defun workspace-tab-count (workspace)
  "How many frames, empty ones included, WORKSPACE has: the tiled ones, then the floating."
  (+ (container-frame-count (workspace-frames workspace))
     (length (workspace-floating-frames workspace))))

;;; ---------------------------------------------------------------------------
;;; Configuring tab behaviour
;;;
;; These are the session-wide [layout.tabs] options.  They live on the compositor
;; rather than on a layout object because they describe how frames join, order and
;; cycle their clients under every layout; BEGIN-CONFIGURATION resets all five before
;; a reload, and a setter call that leaves one out keeps its previous value.
;;; ---------------------------------------------------------------------------

(defun set-tabs (&rest options)
  "Set the session's tab behaviour and return the plist now in force.

OPTIONS are :DEFAULT-DISPLAY (:normal, the default, or :tabbed), :NEW-TAB-POSITION
(:end, the default, or :after-active), :WRAP-FOCUS (true by default),
:SCROLL-SWITCHES-TABS (NIL by default; Umbriel defaults to true) and
:MIDDLE-CLICK-CLOSES (NIL by default).

:DEFAULT-DISPLAY :tabbed makes a new tiled window join the target or focused frame as
a tab instead of starting a new column or tile; an explicitly focused empty slot is
still filled, and a :float rule still makes a floating frame.  :NEW-TAB-POSITION chooses
where a window joins an existing frame's stack: at the end or beside the active tab.
:WRAP-FOCUS makes ROTATE-FRAME and a scrolling strip's cycle buttons wrap at the ends
when true and stop at them when NIL.  :SCROLL-SWITCHES-TABS turns a wheel notch over a
frame's bar into cycling that frame's tabs, one step per gesture.  :MIDDLE-CLICK-CLOSES
asks a tab's client to close when its slot is middle-clicked.

An omitted key keeps its previous value; BEGIN-CONFIGURATION resets all five before a
reload.  An unknown key or value is refused by name.  A DEFINE-WORKSPACE :TABS plist
overrides any of the five for that workspace.

    (set-tabs :default-display :tabbed
              :new-tab-position :after-active
              :middle-click-closes t)"
  (let* ((compositor (config-compositor))
         (changes (normalize-tab-options options)))
    (loop for (key value) on changes by #'cddr
          do (case key
               (:default-display
                (setf (compositor-default-display compositor) value))
               (:new-tab-position
                (setf (compositor-new-tab-position compositor) value))
               (:wrap-focus
                (setf (compositor-wrap-focus compositor) value))
               (:scroll-switches-tabs
                (setf (compositor-scroll-switches-tabs compositor) value))
               (:middle-click-closes
                (setf (compositor-middle-click-closes compositor) value))))
    (list :default-display (compositor-default-display compositor)
          :new-tab-position (compositor-new-tab-position compositor)
          :wrap-focus (compositor-wrap-focus compositor)
          :scroll-switches-tabs (compositor-scroll-switches-tabs compositor)
          :middle-click-closes (compositor-middle-click-closes compositor))))

;;; ---------------------------------------------------------------------------
;;; Configuring workspace behaviour
;;;
;; These are the session-wide [workspaces] options.  They live on the compositor
;; because they describe stepping, leaving and cross-output selection everywhere;
;; BEGIN-CONFIGURATION resets all four before a reload, and a setter call that leaves
;; one out keeps its previous value.
;;; ---------------------------------------------------------------------------

(defun set-workspaces (&rest options)
  "Set the session's workspace behaviour and return the plist now in force.

OPTIONS are :BACK-AND-FORTH (NIL by default; when true, selecting the workspace that
is already shown returns to the one shown before), :EMPTY-ABOVE (NIL by default; an
output holding a dynamic workspace keeps an empty workspace at the front as well as
after the selection), :SKIP-EMPTY (NIL by default; next and previous skip empty
workspaces, while a direct choice by name or number or a move still reaches one) and
:CROSS-OUTPUT-SWITCH (:focus by default, or :pull; switching to a workspace name or
number on another monitor either moves focus there or brings the workspace to the
monitor being used).

Defaults preserve rattoon's previous behaviour: an output whose workspaces all persist
wraps at the ends, while one holding a dynamic workspace grows when stepped past the end
and prunes empty workspaces it no longer needs.  An omitted key keeps its previous value;
a later call in the same load updates only the keys it names; an unknown key or value is
refused by name.

    (set-workspaces :back-and-forth t :skip-empty t :cross-output-switch :pull)"
  (let* ((compositor (config-compositor))
         (back-and-forth (compositor-back-and-forth compositor))
         (empty-above (compositor-empty-above compositor))
         (skip-empty (compositor-skip-empty compositor))
         (cross-output-switch (compositor-cross-output-switch compositor))
         (unknown '()))
    (loop for (key value) on options by #'cddr
          do (case key
               (:back-and-forth (setf back-and-forth (and value t)))
               (:empty-above (setf empty-above (and value t)))
               (:skip-empty (setf skip-empty (and value t)))
               (:cross-output-switch
                (setf cross-output-switch
                      (or (parse-cross-output-switch-value value)
                          (error ":cross-output-switch must be :focus or :pull, not ~S"
                                 value))))
               (otherwise (push key unknown))))
    (when unknown
      (error "unknown workspace option~P ~S; SET-WORKSPACES takes :back-and-forth, :empty-above, :skip-empty and :cross-output-switch"
             (length unknown) (nreverse unknown)))
    (setf (compositor-back-and-forth compositor) back-and-forth
          (compositor-empty-above compositor) empty-above
          (compositor-skip-empty compositor) skip-empty
          (compositor-cross-output-switch compositor) cross-output-switch)
    (when empty-above
      (dolist (output (compositor-outputs compositor))
        (output-ensure-leading-empty-workspace output compositor)))
    (list :back-and-forth back-and-forth
          :empty-above empty-above
          :skip-empty skip-empty
          :cross-output-switch cross-output-switch)))

;;; ---------------------------------------------------------------------------
;;; Applying the geometry
;;; ---------------------------------------------------------------------------

(defun window-geometry-offset (window)
  "Two values: where WINDOW's buffer starts before its window geometry.

A client with client-side decorations draws a shadow around its window and declares the
visible part with xdg_surface.set_window_geometry, so its buffer -- which is what the
scene node draws -- begins OFFSET-X and OFFSET-Y before the window the person sees.  A
surface that set no geometry is its own buffer, and both offsets are zero; so is
anything that is not a surface.  WINDOW is a mapped client."
  (let* ((shell (and (typep window 'srv:surface)
                     (srv:surface-shell-surface window)))
         (geometry (and shell (srv:xdg-surface-window-geometry shell))))
    (if geometry
        (values (first geometry) (second geometry))
        (values 0 0))))

(defun client-visible-position (window)
  "Two values: where WINDOW's window geometry starts, in output space.

This is the position of the window the person sees, which is what a floating frame's
rectangle is in: a buffer drawn with client-side decorations starts one shadow before
it."
  (let ((node (cf:surface-scene-node window)))
    (if node
        (multiple-value-bind (offset-x offset-y) (window-geometry-offset window)
          (values (+ (scene:node-x node) offset-x)
                  (+ (scene:node-y node) offset-y)))
        (values 0 0))))

(defun window-geometry-clip (window)
  "The rectangle of WINDOW's buffer that is the window, or NIL when it is all of it.

A client with client-side decorations declares the window with
xdg_surface.set_window_geometry and draws a shadow around it.  The frame draws the
chrome, so the shadow is not part of the window and is not drawn: the node is clipped
to this rectangle, which is the one the layout placed.  A surface with no geometry is
its own window, and answering NIL leaves its whole buffer drawn."
  (let* ((shell (and (typep window 'srv:surface)
                     (srv:surface-shell-surface window)))
         (geometry (and shell (srv:xdg-surface-window-geometry shell))))
    (and geometry (copy-list geometry))))

(defun window-clip-radii (frame)
  "Four corner radii for FRAME's client clip, as (TL TR BR BL) in layout pixels, or NIL.

The frame's background and border rings are rounded by DECORATION-RADIUS, and the
client's inner rectangle meets the frame's inner border radius, MAX(0 RADIUS minus the
inner and outer border widths).
A bar inside the border (:ATTACH :FRAMED) takes the bar-side corners out of the client's
outline -- the bar's own background is square there -- so only the corners the content
rectangle actually shares with the frame are rounded.  A bar outside the border
(:JOINED or :NONE) leaves the content sharing all four window corners.  A square
decoration answers NIL, leaving the old square clip and its pixels untouched (D257)."
  (let* ((decoration (frame-drawing-decoration frame))
         (border (decoration-total-border-width decoration))
         (radius (max 0 (- (decoration-radius decoration) border))))
    (when (plusp radius)
      (cond
        ((or (not (decoration-bar-drawn-p decoration))
             (decoration-bar-outside-p decoration))
         (list radius radius radius radius))
        ((eq (decoration-bar-position decoration) :bottom)
         (list radius radius 0 0))
        ((eq (decoration-bar-position decoration) :left)
         (list 0 radius radius 0))
        ((eq (decoration-bar-position decoration) :right)
         (list radius 0 0 radius))
        (t (list 0 0 radius radius))))))

(defun sync-window-geometry-clip (window &optional frame)
  "Put WINDOW's scene-node clip and rounded corners back to its current shape.

A client's window geometry is its own declaration and can change on any commit; it is
separate from the node's position, which a layout animation owns until it settles.
Calling this without placing the node keeps the visible window clipped to the right
rectangle during a resize animation (D254).  When FRAME is given its decoration decides
the rounded corner radii tagged on the buffer node, so the client's corners follow the
frame's inner border radius (D257).  A window with no node yet is left alone."
  (let ((node (cf:surface-scene-node window))
        (decoration (and frame (frame-drawing-decoration frame))))
    (when node
      (setf (scene:buffer-node-clip node) (window-geometry-clip window)
            (scene:buffer-node-clip-radii node) (and frame (window-clip-radii frame))
            (scene:buffer-node-clip-corner-shape node)
            (if decoration (decoration-corner-shape decoration) :circular))))
  window)

(defun place-client-node (window x y &optional frame)
  "Put WINDOW's window geometry at X, Y, and return WINDOW.

The node draws the client's buffer, and a client with client-side decorations draws a
shadow outside the window it declared: placing the node at X, Y would draw the visible
window one shadow down and to the right of its slot, and its shadow over the frame's
chrome.  The offset is taken out here and the shadow is clipped away, so every layout,
maximize and overview path inherits the rule.  A surface with no geometry goes exactly
to X, Y with its whole buffer drawn.  FRAME, when given, also supplies the rounded
corner radii of the frame's inner border (D257).  A window with no node yet is left
alone."
  (let ((node (cf:surface-scene-node window)))
    (when node
      (multiple-value-bind (offset-x offset-y) (window-geometry-offset window)
        (scene:set-node-position node (- x offset-x) (- y offset-y)))
      (sync-window-geometry-clip window frame)))
  window)

(defun place-window (window x y width height &key visible frame)
  "Put WINDOW's window geometry at X, Y and ask its client to be WIDTH by HEIGHT.

X and Y are where the window the person sees begins -- its window geometry, which a
client-side decoration sets inside its buffer -- and PLACE-CLIENT-NODE takes the
shadow out, so a client with no decorations and one with a header bar both land in the
same slot.  The position is the compositor's to set, so the node moves at once.  The
size belongs to the client's window, so the compositor asks for it with a configure and
the client answers by committing a buffer around it.  A window whose toplevel already
knows this size is not asked again, which keeps a workspace switch from sending a
configure per window when nothing about the slot changed.  VISIBLE, when given, also
sets the node's visibility, which is how a hidden tab and a hidden workspace are both
expressed.
Returns WINDOW."
  (place-client-node window x y frame)
  (let ((node (cf:surface-scene-node window)))
    (when (and node visible)
      (setf (scene:node-visible-p node) t)))
  (let* ((shell (and window (srv:surface-shell-surface window)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (when (typep toplevel 'srv:xdg-toplevel)
      (unless (and (= width (srv:xdg-toplevel-configure-width toplevel))
                   (= height (srv:xdg-toplevel-configure-height toplevel)))
        (srv:request-toplevel-size toplevel width height))))
  window)

(defun window-content-size (window)
  "WINDOW's own size in layout pixels, as two values, or NIL when it has none.

A client with client-side decorations declares the window inside a buffer that also
holds its shadow, so the declaration is the answer; one that declares nothing is its
whole buffer, which the node already carries."
  (let ((clip (window-geometry-clip window)))
    (cond
      (clip (values (third clip) (fourth clip)))
      ((cf:surface-scene-node window)
       (let ((node (cf:surface-scene-node window)))
         (values (scene:node-width node) (scene:node-height node))))
      (t nil))))

(defun retry-toplevel-size (window frame)
  "Ask WINDOW's client once more for the size its frame gave it, and return true when it
was asked.

A client that maps with a size of its own may drop or clamp the configure that arrives
with the map: Firefox, given one that is nearly the output's width, keeps the window it
started with, and nothing about the window changes again until a person touches it, so
the window sits smaller than its frame and the frame's own fill shows beside it (D241).
The last configure is what was asked for, so the client's own size against it is the
whole question, and asking again is the answer to a disagreement.

The repeat is bounded by the size that was asked: a frame remembers the last size it
repeated a configure for, so a client that cannot take the size at all -- one clamped by
its own maximum, or one holding a fixed size -- is asked once and then left alone. A
commit that disagrees with a *different* size is a different question and is asked
again, because that means the slot has moved and the client has not followed it."
  (let* ((toplevel (window-toplevel window))
         (asked (and toplevel
                     (list (srv:xdg-toplevel-configure-width toplevel)
                           (srv:xdg-toplevel-configure-height toplevel)))))
    (when (and asked (plusp (first asked)) (plusp (second asked)))
      (multiple-value-bind (width height) (window-content-size window)
        (when (and width height
                   (or (/= width (first asked)) (/= height (second asked)))
                   (not (equal asked (frame-configure-retried frame))))
          (setf (frame-configure-retried frame) asked)
          (srv:request-toplevel-size toplevel (first asked) (second asked))
          (srv:log-message
           :debug
           "client ~D: surface ~D took ~Dx~D of the ~Dx~D it was given; asking again"
           (srv:client-id (srv:resource-client window))
           (srv:resource-id window) width height (first asked) (second asked))
          t)))))

(defun window-grabbed-p (node compositor)
  "True when COMPOSITOR's live grab owns NODE.

A grab places the node itself while it runs, by the geometry the client declares now,
so anything that would also move the node has to keep out of its way until it ends."
  (let ((grab (and compositor (cf:compositor-grab compositor))))
    (and grab (eq (cf.grab:grab-node grab) node))))

(defun resync-window-position (window frame compositor)
  "Put WINDOW's node back where FRAME's content was last placed, and return WINDOW.

A client may change its window geometry after it mapped: GTK allocates its shadow a
commit or two late, and a client that set a geometry and then a different one would
otherwise stay drawn by the old offset and clip.  The frame remembers its content
origin, so the node is placed there again with the current offset -- still the same
visible window -- rather than left one shadow away from its slot.  A commit during a
grab is left to the grab, which owns the node's position until it ends.  Does nothing
for a frame that has not been laid out yet."
  (let ((origin (frame-content-origin frame))
        (node (cf:surface-scene-node window)))
    (when (and origin node (not (window-grabbed-p node compositor)))
      (place-client-node window (first origin) (second origin) frame)))
  window)

(defun workspace-fullscreen-frame (workspace)
  "The Frame of WORKSPACE that is shown fullscreen, or NIL when none is.

The focused client's Frame wins when more than one Frame holds a fullscreen client,
so focusing one of them puts that one on the screen; otherwise the first fullscreen
Frame in tiled order and then floating order is the one.  A fullscreen Frame fills the
workspace's area and hides the others (D304)."
  (let* ((frames (append (container-frames (workspace-frames workspace))
                         (workspace-floating-frames workspace)))
         (focused (workspace-focused workspace))
         (focused-frame (and focused
                             (find-if (lambda (frame)
                                        (and (eq (frame-shown-client frame) focused)
                                             (frame-fullscreen-p frame)))
                                      frames))))
    (or focused-frame (find-if #'frame-fullscreen-p frames))))

(defun workspace-visible-clients (workspace)
  "The clients WORKSPACE's layout puts on the screen, in layout order, floating last.

A fullscreen Frame is the only visible one: its shown client fills the workspace's area
and every other Frame is hidden behind it.  Otherwise the layout decides how many
tiled clients: :FRAME shows one client per frame (the frame's tab), :STACK shows every
client of every frame, and :SINGLE shows only the focused frame's tab.  A workspace
whose focused client is gone falls back to its first frame, because a monocle with
nothing to monocle has to show something.  A floating frame is outside the layout, so
its tab is shown whatever the layout says -- a window that floats above the tiles does
not disappear because a monocle is in force.  Returns the clients, and may return
duplicates only if a client is in two frames of one workspace, which the model does not
allow."
  (let* ((layout (workspace-effective-layout workspace))
         (frames (container-frames (workspace-frames workspace)))
         (fullscreen (workspace-fullscreen-frame workspace))
         (maximized (and (null fullscreen)
                         (find-if #'frame-maximized-p
                                  (append frames (workspace-floating-frames workspace)))))
         (tiled (cond
                  (fullscreen
                   (remove nil (list (frame-shown-client fullscreen))))
                  (maximized
                   (remove nil (list (frame-shown-client maximized))))
                  (t
                   (case (layout-display layout)
                     (:stack (container-clients (workspace-frames workspace)))
                     (:single
                      (let* ((focus (workspace-focused workspace))
                             (frame (or (and focus
                                             (find (workspace-frame-of workspace focus)
                                                   frames))
                                        (find (workspace-target-frame workspace) frames)
                                        (container-first-frame (workspace-frames workspace)))))
                        (remove nil (list (and frame (frame-shown-client frame))))))
                     (t (remove nil (mapcar #'frame-shown-client
                                            (container-frames
                                             (workspace-frames workspace))))))))))
    (if (or fullscreen maximized)
        tiled
        (remove nil (append tiled (workspace-floating-shown workspace))))))

(defun workspace-edges-rect (workspace x y width height)
  "The usable area an edges-maximized frame of WORKSPACE fills, as (X Y WIDTH HEIGHT).

A frame maximized to the edges fills the output's usable area without the session's
:STRUTS, gaps or borders, while the layer-shell exclusive zones still keep panels
visible.  OUTPUT-USABLE-AREA keeps that pre-strut area, so it is the answer when the
workspace belongs to an output, and the fallback rectangle otherwise."
  (let* ((output (workspace-output workspace))
         (area (and output (output-usable-area output))))
    (if area
        (copy-list area)
        (list x y width height))))

(defun workspace-frame-rects (workspace x y width height)
  "The rectangle every frame of WORKSPACE gets inside X, Y, WIDTH, HEIGHT.

Returns a list of (FRAME FRAME-X FRAME-Y FRAME-WIDTH FRAME-HEIGHT), the tiled frames in
layout order and the floating ones after them.  A floating frame is not in the tree, so
no policy divides the space for it: it keeps its own rectangle, clamped inside the
workspace area, or is cascaded when it has none yet.  A maximized frame takes the area
inside the layout's margin, and no policy is asked; an edges-maximized frame takes the
output's usable area without the session's struts or the layout's margin.  Empty frames
are included, which is what lets one function draw the screen and another draw an
overview of workspaces that are not on screen."
  (let* ((layout (workspace-effective-layout workspace))
         (fullscreen (workspace-fullscreen-frame workspace))
         (rects (layout-frame-rects layout workspace x y width height))
         (tiled (length rects))
         (floating (loop for frame in (workspace-floating-frames workspace)
                         for index from tiled
                         collect (list* frame
                                        (or (clamp-frame-rect (frame-rect frame)
                                                              x y width height)
                                            (cascade-rect index x y width height
                                                          :offset +floating-cascade-offset+))))))
    ;; A fullscreen frame is the workspace's usable area itself, ignoring the layout's
    ;; gaps and margin and drawing no chrome; the others keep the rectangles the
    ;; layout gave them and are hidden by WORKSPACE-VISIBLE-CLIENTS.  A maximized
    ;; frame is the workspace's area inside the margin; the others keep the rectangles
    ;; the layout gave them, because restoring maximized must be a recomputation and not
    ;; a remembered geometry.  They are hidden until it is.  The maximized area is the
    ;; workspace area inside the layout's margin, exactly as every other arrangement of
    ;; the same workspace is: a maximum that filled the workspace area to the edge would
    ;; be the one frame with no gap around it, which reads as a different window rather
    ;; than the same window larger (D227).
    (multiple-value-bind (area-x area-y area-width area-height)
        (inset-rect x y width height (layout-margin layout))
      (let ((edges-rect (workspace-edges-rect workspace x y width height)))
        (loop for rect in (append rects floating)
              collect (cond
                        ((and fullscreen (eq (first rect) fullscreen))
                         (list (first rect) x y width height))
                        ((and (frame-maximized-p (first rect))
                              (frame-maximize-to-edges-p (first rect)))
                         (list* (first rect) edges-rect))
                        ((frame-maximized-p (first rect))
                         (list (first rect) area-x area-y area-width area-height))
                        (t rect)))))))

(defun window-toplevel (window)
  "WINDOW's xdg_toplevel role, or NIL for a surface that has none."
  (let* ((shell (and (typep window 'srv:surface)
                     (srv:surface-shell-surface window)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (and (typep toplevel 'srv:xdg-toplevel) toplevel)))

(defun sync-frame-maximized-state (frame width height)
  "Make each client's xdg maximized flag agree with FRAME's, configuring a change.

The frame is the layout's unit, so its tabs are maximized together: a client that joins
a maximized frame is told so, and every client of a restored frame is told that the
state has gone.  WIDTH and HEIGHT are the content rectangle the layout just gave the
frame, so the state change and the size the client must occupy arrive together.  A
client whose flag already agrees is left alone, which keeps a layout pass that changed
nothing from sending a configure per window.  Returns FRAME."
  (let ((maximized (frame-maximized-p frame)))
    (dolist (client (frame-stack frame))
      (let ((toplevel (window-toplevel client)))
        (when toplevel
          (cond
            ((and maximized (not (srv:xdg-toplevel-maximized-p toplevel)))
             (srv:set-toplevel-maximized toplevel width height))
            ((and (not maximized) (srv:xdg-toplevel-maximized-p toplevel))
             (srv:unset-toplevel-maximized toplevel width height)))))))
  frame)
