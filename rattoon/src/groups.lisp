;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Workspace commands and declarations: filing a window into another workspace,
;;;; making and deleting one, choosing the layout, and DEFINE-WORKSPACE.
;;;;
;;;; A workspace is a :DESKTOP or a :GROUP.  These commands do not need to know which:
;;;; ASSIGN-CLIENT already reads the workspace's type, so "move this window to
;;;; workspace 3" takes the window out of its old workspace for a desktop and adds the
;;;; third tag for a group.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Moving a window between groups
;;; ---------------------------------------------------------------------------

(defun move-window-to-workspace (target &key (follow t) (compositor *compositor*))
  "Move the focused window to the workspace TARGET and return it, or NIL.

TARGET is anything WORKSPACE-DESIGNATOR accepts: a workspace, a name, a positive number,
or :NEXT or :PREVIOUS relative to the workspace the key was pressed in.  A declared
workspace name that is not live yet is created on the current output.  FOLLOW defaults to
true, so the screen shows the workspace the window went to; in a :GROUP workspace that
also means the window now answers to the new tag as well as the ones it had.  A FOLLOW of
NIL leaves the screen on the workspace the key was pressed in and gives the keyboard back
to that workspace's window, which is the 'file this one away' half of a pair of keys.  A
window in no frame -- minimized, or the scratchpad -- has nothing to file and answers
NIL."
  (let* ((client (focused-window compositor))
         (old (current-workspace compositor))
         (output (or (and old (workspace-output old)) (focused-output compositor)))
         (workspace
           (cond
             ((member target '(:next :previous) :test #'eq)
              (and output (workspace-designator target compositor output)))
             ((or (stringp target) (symbolp target))
              (let ((name (if (stringp target) target (string target))))
                (or (and output (output-workspace output target))
                    (and output (output-create-declared-workspace output name
                                                                  compositor))
                    (workspace-designator target compositor))))
             (t (workspace-designator target compositor)))))
    (when (and output client workspace (not (eq workspace old)))
      (assign-client :client client :workspace workspace
                     :focus follow :compositor compositor)
      (unless follow
        (select-workspace old compositor))
      client)))

;;; ---------------------------------------------------------------------------
;;; Making and deleting a group
;;; ---------------------------------------------------------------------------

(defun create-workspace (&key name number (select t) (compositor *compositor*))
  "Add a workspace to the focused output and return it.

NAME defaults to the number written as a string and must not be a name the output
already uses; NUMBER defaults to the lowest free positive number and must be unique.
SELECT defaults to true, because a key that makes a workspace and leaves the screen where
it was looks like nothing happened.  The output keeps its order.  Returns the WORKSPACE."
  (let* ((output (focused-output compositor))
         (clash (and output
                     (or (and name
                              (workspace-designator name compositor output :errorp nil))
                         (and number
                              (workspace-designator number compositor output
                                                    :errorp nil))))))
    (when clash
      (error "output ~S already has workspace ~S named ~S numbered ~D"
             (output-name output) (workspace-name clash)
             (workspace-name clash) (workspace-number clash)))
    (let ((workspace (and output
                          (output-add-workspace output :name name :number number))))
      (when workspace
        (when select
          (select-workspace workspace compositor))
        (when (compositor-state-file compositor)
          (ignore-errors (save-state compositor))))
      workspace)))

(defun delete-workspace (&key workspace (compositor *compositor*))
  "Remove the empty workspace WORKSPACE and return it, or NIL.

WORKSPACE defaults to the workspace being shown on the focused output and may be a
workspace, a name or a positive number, resolved by WORKSPACE-DESIGNATOR.  A workspace
that still holds clients is refused, and so is an output's last workspace; the caller
that means it moves the windows first.  When the deleted workspace was the one shown, the
workspace before it takes the screen and the keyboard; deleting one that was not shown
leaves the screen alone."
  (let* ((focused (focused-output compositor))
         (target (if workspace
                     (workspace-designator workspace compositor)
                     (and focused (output-selection focused))))
         (output (or (and target (workspace-output target)) focused))
         (shown (and output target (eq target (output-selection output))))
         (removed (and output target (output-remove-workspace output target))))
    (when removed
      ;; The workspace's frames leave the output's set, so nothing will hide their
      ;; chrome for us; an empty frame still has a background and a border drawn.
      (dolist (frame (append (container-frames (workspace-frames removed))
                             (workspace-floating-frames removed)))
        (hide-frame-decoration frame))
      (when shown
        (let ((now (output-selection output)))
          (show-workspace now t)
          (let ((focus (or (workspace-focused now)
                           (first (remove nil (workspace-shown-windows now))))))
            (focus-change now (and (live-window-p focus) focus) compositor)))
        (when (compositor-state-file compositor)
          (ignore-errors (save-state compositor)))))
    removed))

;;; ---------------------------------------------------------------------------
;;; Choosing a column's extent
;;; ---------------------------------------------------------------------------
;;
;; A strip of equal columns is the default; these two commands are what makes one column
;; wider than another.  The extent is written on the frames of the focused column, so it
;; travels with the column and not with the keyboard, and the presets are the file's.

(defun scrolling-group (group compositor)
  "GROUP, or the group the session is showing, or NIL; and its layout when it scrolls.

Returns two values: the group and its layout, or NIL for both when the group's layout is
not a scrolling one, because widening a column is a question only a strip answers."
  (let* ((group (or (group-designator group compositor)
                    (current-workspace compositor)))
         (layout (and group (workspace-effective-layout group))))
    (values group (and (typep layout 'scrolling) layout))))

(defun cycle-extent (&key (direction :next) group (compositor *compositor*))
  "Step the focused column's extent through the layout's presets; return the new extent.

DIRECTION is :NEXT or :PREVIOUS and wraps, so repeated presses visit every preset once.
GROUP defaults to the shown group of the focused region, and a group whose layout is not
a scrolling one does nothing and answers NIL -- a key that widens a column must be
harmless in a layout that has none.  The presets and the starting point are the
configuration's: a column that has never been given an extent steps from the layout's
default, or from the first preset when it has none either."
  (multiple-value-bind (group layout) (scrolling-group group compositor)
    (let* ((columns (and group (scrolling-columns (workspace-frames group))))
           (frame (and group (scrolling-focused-frame group)))
           (index (and frame (scrolling-column-of columns frame))))
      (when (and layout index)
        (let* ((presets (mapcar (lambda (extent) (coerce extent 'single-float))
                                (scrolling-extent-presets layout)))
               (current (coerce (or (scrolling-column-extent (nth index columns))
                                    (scrolling-default-extent layout)
                                    (first presets))
                                'single-float))
               (extent (ecase direction
                         (:next (or (find-if (lambda (preset) (> preset current)) presets)
                                    (first presets)))
                         (:previous (or (find-if (lambda (preset) (< preset current))
                                                 presets :from-end t)
                                        (car (last presets)))))))
          (setf (scrolling-column-extent (nth index columns)) extent)
          (apply-layout compositor)
          extent)))))

(defun set-extent (extent &key group (compositor *compositor*))
  "Give the focused column EXTENT, a fraction of the region's width, and return it.

EXTENT is a number greater than zero and at most four viewports; anything else is an
error.  An extent above one applies only to the scrolling layout, where the column is
wider than the region and the strip scrolls across it (D321).  GROUP defaults to the
shown group of the focused region, and a group whose layout is not a scrolling one
answers NIL and changes nothing."
  (unless (and (realp extent) (< 0 extent 4.001))
    (error "an extent must be a fraction of the region's width, not ~S" extent))
  (multiple-value-bind (group layout) (scrolling-group group compositor)
    (let* ((columns (and group (scrolling-columns (workspace-frames group))))
           (frame (and group (scrolling-focused-frame group)))
           (index (and frame (scrolling-column-of columns frame))))
      (when (and layout index)
        (let ((extent (coerce extent 'single-float)))
          (setf (scrolling-column-extent (nth index columns)) extent)
          (apply-layout compositor)
          extent)))))

(defun scroll-layout (&key (direction :right) group (compositor *compositor*))
  "Pan GROUP's scrolling strip one step in DIRECTION by the layout's :scroll-step.

DIRECTION is :LEFT or :RIGHT and moves the strip's view that way: :RIGHT reveals columns
to the right by shifting the strip left, and :LEFT reveals columns to the left.  The
step is the layout's :scroll-step in logical pixels (60 by default) and the pan stops at
the strip's own edges, so it never uncovers the region past the strip.  A strip no wider
than the region has nowhere to pan and answers NIL.  GROUP defaults to the shown group of
the focused region; a group whose layout is not scrolling answers NIL.  The pan is kept in
the group's :SCROLL-OFFSET setting until the focused column changes, and returns the new
offset in pixels."
  (ecase direction (:left nil) (:right nil))
  (multiple-value-bind (group layout) (scrolling-group group compositor)
    (when (and group layout)
      (let* ((rect (workspace-area group)))
        (multiple-value-bind (x y width height)
            (inset-rect (first rect) (second rect) (third rect) (fourth rect)
                        (layout-margin layout))
          (declare (ignore x y height))
          (let* ((columns (scrolling-columns (workspace-frames group)))
                 (focus (scrolling-focus-column group columns))
                 (gap (layout-gap layout))
                 (widths (mapcar (lambda (column)
                                   (scrolling-column-size layout group column
                                                          width (length columns)))
                                 columns))
                 (total (scrolling-strip-width widths gap))
                 (maximum (max 0 (- total width))))
            (when (plusp maximum)
              (let* ((current (max 0 (min maximum
                                         (scrolling-effective-offset
                                          layout group widths focus gap width))))
                     (step (round (scrolling-scroll-step layout)))
                     (delta (ecase direction (:left (- step)) (:right step)))
                     (offset (max 0 (min maximum (+ current delta)))))
                (setf (workspace-layout-setting group :scroll-offset) offset
                      (workspace-layout-setting group :centered-frame) nil)
                (apply-layout compositor)
                offset))))))))

;;; ---------------------------------------------------------------------------
;;; Choosing the layout
;;; ---------------------------------------------------------------------------

(defun set-layout (type &key group (compositor *compositor*))
  "Give GROUP the layout policy named TYPE and return the new layout.

GROUP defaults to the group shown in the focused region.  TYPE is a name the registry
has, so the built-in :MASTER, :DWINDLE, :MONOCLE, :SCROLLING, :FLOATING and :STACKING
and any policy a file defined with DEFINE-LAYOUT are all the same call.  The gaps and
the margin in force are kept, because they are the screen's spacing rather than the
policy's; the new policy's own options start at their defaults.  The group is laid out
again, so the change is visible at once.  Signals an error naming the registered
policies when TYPE is not one of them."
  (let* ((group (or (group-designator group compositor)
                    (current-workspace compositor)))
         (current (and group (workspace-effective-layout group)))
         (layout (and group
                      (make-layout type
                                   (list :gaps (or (and current (layout-gap current)) 0)
                                         :margin (or (and current (layout-margin current))
                                                     0))))))
    (when layout
      (setf (workspace-layout group) layout)
      (apply-layout compositor))
    layout))

(defun cycle-layout (&key group (compositor *compositor*))
  "Give GROUP the next layout policy in the registry and return the new layout.

GROUP defaults to the group shown in the focused region.  The order is LAYOUT-TYPES's
own and wraps, so repeated presses visit every policy once.  Two registry names that
build the same policy -- :MASTER and :MASTER-STACK are one -- count as one step, so a
press always changes the geometry.  Gaps and margin are kept, as SET-LAYOUT keeps them."
  (let* ((group (or (group-designator group compositor)
                    (current-workspace compositor)))
         (current (and group (workspace-effective-layout group)))
         (name (and current (layout-name current)))
         (types (layout-types))
         (next (and group
                    (loop for offset from 1 to (length types)
                          for type = (nth (mod (+ (or (position name types) -1)
                                                  offset)
                                               (length types))
                                          types)
                          ;; Two registry names can build one policy -- :MASTER and
                          ;; :MASTER-STACK are the same layout -- and a press that changed
                          ;; nothing on screen would look like a broken key.
                          unless (eq (layout-name (make-layout type)) name)
                            return type))))
    (and next (set-layout next :group group :compositor compositor))))

;;; ---------------------------------------------------------------------------
;;; Named workspace declarations and per-workspace overrides
;;; ---------------------------------------------------------------------------

(defun workspace-declaration-for (name &optional (compositor *compositor*))
  "The named workspace declaration for NAME on COMPOSITOR, or NIL."
  (and compositor
       (find (string name) (compositor-workspace-rules compositor)
             :key (lambda (rule) (and (not (member :index rule))
                                      (getf rule :name)))
             :test #'string-equal)))

(defun workspace-rule-matches-output-p (compositor rule output)
  "Whether RULE applies to OUTPUT in COMPOSITOR."
  (declare (ignore compositor))
  (let ((wanted-home (getf rule :home-output))
        (wanted-output (getf rule :output)))
    (and output
         (or (null wanted-home)
             (string-equal (output-name output) wanted-home))
         (or (null wanted-output)
             (string-equal (output-name output) wanted-output)))))

(defun workspace-rule-default-output-p (compositor output)
  "Whether OUTPUT is the one a named declaration without a home output creates in."
  (let ((focused (focused-output compositor)))
    (eq output (or focused (first (compositor-outputs compositor))))))

(defun apply-workspace-rule-to-output (compositor rule output &key create)
  "Apply RULE to OUTPUT in COMPOSITOR, creating its workspace when CREATE and allowed.

A named rule applies its metadata, layout and tab overrides to the workspace called its
name, and an index rule applies its layout and tab overrides to whichever workspace sits
at that one-based position.  An index rule never creates a workspace, and a named rule
with :persistent NIL does not create one at declaration load.  Returns the workspace or
NIL."
  (when (workspace-rule-matches-output-p compositor rule output)
    (let* ((index-rule (member :index rule))
           (name (getf rule :name))
           (wanted-index (getf rule :index))
           (workspace (cond
                        (index-rule
                         (let ((position (1- wanted-index)))
                           (and (<= 0 position (1- (output-workspace-count output)))
                                (aref (output-workspaces output) position))))
                        ((null name) nil)
                        (t
                         (or (output-workspace output name)
                             (when (and create
                                        (getf rule :persistent)
                                        (not (and (getf rule :output)
                                                  (null (output-named (getf rule :output)
                                                                      compositor)))))
                               (if (or (getf rule :home-output)
                                       (workspace-rule-default-output-p compositor output))
                                   (let ((*applying-workspace-rules* t))
                                     (output-add-workspace output :name name))
                                   nil)))))))
      (when workspace
        (when (not index-rule)
          (setf (workspace-persistent-declared-p workspace) t
                (workspace-persistent workspace)
                (and (getf rule :persistent) t))
          (when (member :home-output rule)
            (setf (workspace-home-output workspace) (getf rule :home-output)))
          (when (member :order rule)
            (setf (workspace-order workspace) (getf rule :order))))
        (when (getf rule :layout-spec)
          (setf (workspace-layout workspace)
                (layout-from-spec (getf rule :layout-spec)
                                   :compositor compositor)))
        (when (member :tabs rule)
          (setf (workspace-tab-options workspace)
                (plist-merged (workspace-tab-options workspace)
                              (getf rule :tabs))))
        workspace))))

(defun apply-workspace-rules-to-output (compositor output &key (create t))
  "Apply every remembered workspace declaration that matches OUTPUT and return OUTPUT."
  (unless *applying-workspace-rules*
    (let ((*applying-workspace-rules* t))
      (dolist (rule (compositor-workspace-rules compositor))
        (apply-workspace-rule-to-output compositor rule output :create create))
      (output-apply-order output)))
  output)

(defun workspace-rule-target-outputs (compositor rule)
  "The outputs a new declaration should touch on COMPOSITOR now."
  (let* ((home (getf rule :home-output))
         (wanted-output (getf rule :output))
         (index-rule (member :index rule)))
    (cond
      ((and index-rule wanted-output)
       (let ((output (output-named wanted-output compositor)))
         (and output (list output))))
      ((and (not index-rule) home)
       (let ((output (output-named home compositor)))
         (and output (list output))))
      (t
       (let* ((outputs (if (and index-rule wanted-output)
                           (let ((o (output-named wanted-output compositor)))
                             (and o (list o)))
                           (compositor-outputs compositor)))
              (existing (remove-if-not
                         (lambda (output)
                           (and (getf rule :name)
                                (output-workspace output (getf rule :name))))
                         outputs)))
         (cond
           (index-rule outputs)
           (existing existing)
           (t
            (let ((output (or (focused-output compositor)
                              (first (compositor-outputs compositor)))))
              (and output (list output))))))))))

(defun apply-workspace-rule (compositor rule)
  "Apply RULE to the outputs it targets on COMPOSITOR and return its targets."
  (let ((outputs (workspace-rule-target-outputs compositor rule))
        (targets '()))
    (let ((*applying-workspace-rules* t))
      (dolist (output outputs)
        (let ((workspace (apply-workspace-rule-to-output compositor rule output
                                                         :create t)))
          (when workspace (push (list output workspace) targets))
          (output-apply-order output))))
    (nreverse targets)))

(defun output-create-declared-workspace (output name compositor)
  "Create the declared workspace NAME on OUTPUT when a selector reaches it, or NIL.

Only a name a DEFINE-WORKSPACE declaration introduced is created on demand; an
undeclared name still fails as a typo.  The workspace is given the declaration's
metadata, layout and tab overrides immediately.  Returns the new workspace."
  (let ((rule (workspace-declaration-for name compositor)))
    (when rule
      (let ((*applying-workspace-rules* t))
        (let ((workspace (output-add-workspace output :name name)))
          (let ((*applying-workspace-rules* nil))
            (apply-workspace-rule-to-output compositor rule output :create nil))
          (output-apply-order output)
          workspace)))))

(defun define-workspace (&rest arguments)
  "Declare a named workspace, or a layout rule for a position, and return its rule.

The first argument is a name, or `:index N` for a positional rule.  Named options are:

  :home-output NAME    tie the workspace to that output (hotplug and unplug move it)
  :persistent BOOL     keep it when empty (default true); NIL creates and prunes on use
  :order N             place it before higher orders in its output's list
  :layout TYPE ...     the layout policy and its options for this workspace
  :tabs PLIST          per-workspace SET-TABS overrides

A positional rule is `(define-workspace :index 4 :output \"DP-1\" :layout :master
:gaps 0)`: it applies its layout and tab overrides to whichever workspace sits at that
one-based position, optionally on one output, and never creates a workspace.  Named and
positional rules apply in declaration order, so a later rule overrides an earlier one.
Unknown keys and values are refused by name, and declaring the same name twice in one
load is an error.  A reload clears the declarations and applies the new file's rules to
the existing workspaces rather than recreating them."
  (let* ((compositor (config-compositor)))
    (when (null arguments)
      (error "DEFINE-WORKSPACE needs a name or :index N"))
    (multiple-value-bind (name index options)
        (cond
          ((eq (first arguments) :index)
           (unless (and (integerp (second arguments))
                        (<= 1 (second arguments) 64))
             (error ":index must be an integer from 1 to 64, not ~S" (second arguments)))
           (values nil (second arguments) (cddr arguments)))
          ((eq (first arguments) :name)
           (unless (second arguments)
             (error "DEFINE-WORKSPACE :name needs a workspace name"))
           (values (config-group-name (second arguments)) nil (cddr arguments)))
          ((keywordp (first arguments))
           (error "unknown DEFINE-WORKSPACE key ~S; write a name first or :index N"
                  (first arguments)))
          (t (values (config-group-name (first arguments)) nil (cdr arguments))))
      (let ((index-rule (not (null index)))
            (wanted-output nil)
            (home-output nil)
            (home-given nil)
            (persistent-given nil)
            (persistent nil)
            (order-given nil)
            (order nil)
            (tabs-given nil)
            (tabs nil))
        (loop for (key value) on options by #'cddr
              do (case key
                   (:output
                    (when (null index-rule)
                      (error ":output is only for an index rule; use :home-output for a named workspace"))
                    (setf wanted-output (and value
                                             (config-name-string value :downcase t))))
                   (:home-output
                    (when index-rule
                      (error ":home-output belongs to a named workspace, not an index rule"))
                    (setf home-given t
                          home-output (and value
                                           (config-name-string value :downcase t))))
                   (:persistent
                    (when index-rule
                      (error ":persistent belongs to a named workspace, not an index rule"))
                    (setf persistent-given t
                          persistent (and value t)))
                   (:order
                    (when index-rule
                      (error ":order belongs to a named workspace, not an index rule"))
                    (unless (integerp value)
                      (error ":order must be an integer, not ~S" value))
                    (setf order-given t
                          order value))
                   (:tabs
                    (unless (config-proper-list-p value)
                      (error ":tabs must be a plist of tab options, not ~S" value))
                    (setf tabs-given t
                          tabs (normalize-tab-options value)))
                   (:layout nil)
                   (otherwise nil)))
        (when (and index-rule (or home-given persistent-given order-given))
          (error "an index rule takes :output, :layout and :tabs only"))
        (let* ((layout-options (plist-without-keys options
                                                   '(:output :home-output
                                                     :persistent :order :tabs :layout)))
               (spec (config-layout-spec (getf options :layout) layout-options)))
          (when spec
            ;; Build once so an unknown layout option fails the load here rather than
            ;; waiting for a matching workspace.
            (layout-from-spec spec :compositor compositor))
          (when (and (not index-rule)
                     (workspace-declaration-for name compositor))
            (error "workspace ~S is declared twice" name))
          (let ((rule
                  (append
                   (if index-rule
                       (list :index index)
                       (list :name name
                             :persistent (if persistent-given
                                             persistent
                                             t)))
                   (when wanted-output (list :output wanted-output))
                   (when home-output (list :home-output home-output))
                   (when order-given (list :order order))
                   (when spec (list :layout-spec spec))
                   (when tabs-given (list :tabs tabs)))))
            (setf (compositor-workspace-rules compositor)
                  (append (compositor-workspace-rules compositor) (list rule)))
            (apply-workspace-rule compositor rule)
            (apply-layout compositor)
            rule))))))
