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
;;; Moving a window between workspaces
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
window in no frame -- a minimized window or a hidden scratchpad member -- has nothing to
file and answers NIL.  A shown scratchpad member leaves its pad and keeps the saved
floating state and rectangle it had before entering the scratchpad (D345)."
  (let* ((client (focused-window compositor))
         (old (current-workspace compositor))
         (output (or (and old (workspace-output old)) (focused-output compositor)))
         (workspace
           (cond
             ((member target '(:next :previous) :test #'eq)
              (and output (workspace-designator target compositor output)))
             ((or (stringp target) (symbolp target) (integerp target))
              (let ((name (and (not (integerp target))
                               (if (stringp target) target (string target)))))
                (or (and output (output-workspace output target))
                    (and output (output-create-declared-workspace-for
                                 output target compositor))
                    (and output name (output-create-declared-workspace
                                      output name compositor))
                    (workspace-designator target compositor))))
             (t (workspace-designator target compositor)))))
    (let* ((pad (and client (scratchpad-pad-of-window client compositor)))
           (member (and pad
                        (find client (scratchpad-members pad)
                              :key #'scratchpad-member-window :test #'eq))))
      (when (and output client workspace (or (not (eq workspace old)) member))
        ;; A scratchpad member moved to a workspace leaves its pad and keeps the saved
        ;; floating state and rectangle it had before entering the scratchpad (D345).
        (let ((float (and member (scratchpad-member-floating-p member)))
              (rect (and member (scratchpad-member-frame-rect member))))
          (when member
            (let ((group (nth-value 0 (window-context client compositor))))
              (when group
                (let ((node (cf:surface-scene-node client)))
                  (when node (setf (scene:node-visible-p node) nil)))
                (workspace-remove-window group client)))
            (setf (scratchpad-members pad)
                  (remove member (scratchpad-members pad) :test #'eq))
            (when (and (null (scratchpad-members pad))
                       (scratchpad-visible-output pad))
              (hide-scratchpad-pad pad :compositor compositor :focus nil)))
          (assign-client :client client :workspace workspace
                         :float float
                         :focus follow :compositor compositor)
          (when (and float rect)
            (let ((frame (workspace-frame-of workspace client))
                  (area (workspace-area workspace)))
              (when frame
                (setf (frame-rect frame) (scratchpad-clamp-rect rect area))
                (apply-layout compositor))))
          (refresh-scratchpad-backdrop compositor)
          (unless follow
            (select-workspace old compositor))
          client)))))

;;; ---------------------------------------------------------------------------
;;; Making and deleting a workspace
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
      (when (and workspace select)
        (select-workspace workspace compositor))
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
            (focus-change now (and (live-window-p focus) focus) compositor)))))
    removed))

;;; ---------------------------------------------------------------------------
;;; Choosing a column's extent
;;; ---------------------------------------------------------------------------
;;
;; A strip of equal columns is the default; these two commands are what makes one column
;; wider than another.  The extent is written on the frames of the focused column, so it
;; travels with the column and not with the keyboard, and the presets are the file's.

(defun scrolling-group (group compositor)
  "GROUP, or the workspace the session is showing, or NIL; and its layout when it scrolls.

Returns two values: the workspace and its layout, or NIL for both when the layout is not a
scrolling one, because widening a column is a question only a strip answers."
  (let* ((group (or (group-designator group compositor)
                    (current-workspace compositor)))
         (layout (and group (workspace-effective-layout group))))
    (values group (and (typep layout 'scrolling) layout))))

(defun cycle-extent (&key (direction :next) group (compositor *compositor*))
  "Step the focused column's extent through the layout's presets; return the new extent.

DIRECTION is :NEXT or :PREVIOUS and wraps, so repeated presses visit every preset once.
GROUP defaults to the workspace shown on the focused output, and a workspace whose layout
is not a scrolling one does nothing and answers NIL -- a key that widens a column must be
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
  "Give the focused column EXTENT, a fraction of the workspace's width, and return it.

EXTENT is a number greater than zero and at most four viewports; anything else is an
error.  An extent above one applies only to the scrolling layout, where the column is
wider than the workspace and the strip scrolls across it (D321).  GROUP defaults to the
workspace shown on the focused output, and a layout that is not a scrolling one answers
NIL and changes nothing."
  (unless (and (realp extent) (< 0 extent 4.001))
    (error "an extent must be a fraction of the workspace's width, not ~S" extent))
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
the strip's own edges, so it never uncovers the workspace past the strip.  A strip no wider
than the workspace has nowhere to pan and answers NIL.  GROUP defaults to the workspace
shown on the focused output; a layout that is not scrolling answers NIL.  The pan is kept
in the workspace's :SCROLL-OFFSET setting until the focused column changes, and returns
the new offset in pixels."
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

GROUP defaults to the workspace shown on the focused output.  TYPE is a name the registry
has, so the built-in :MASTER, :DWINDLE, :MONOCLE, :SCROLLING, :FLOATING and :STACKING
and any policy a file defined with DEFINE-LAYOUT are all the same call.  The gaps and
the margin in force are kept, because they are the screen's spacing rather than the
policy's; the new policy's own options start at their defaults.  The workspace is laid
out again, so the change is visible at once.  Signals an error naming the registered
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
      (setf (workspace-layout group) layout
            (workspace-layout-explicit-p group) t)
      (apply-layout compositor))
    layout))

(defun cycle-layout (&key group (compositor *compositor*))
  "Give GROUP the next layout policy in the registry and return the new layout.

GROUP defaults to the workspace shown on the focused output.  The order is LAYOUT-TYPES's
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
  "The workspace declaration for NAME on COMPOSITOR, or NIL."
  (and compositor
       (find (string name) (compositor-workspace-rules compositor)
             :key (lambda (rule) (getf rule :name))
             :test #'string-equal)))

(defun workspace-rule-matches-output-p (compositor rule output)
  "Whether RULE declares workspaces on OUTPUT in COMPOSITOR."
  (declare (ignore compositor))
  (let ((wanted (getf rule :output)))
    (and output
         (or (null wanted)
             (string-equal (output-name output) wanted)))))

(defun apply-workspace-rule-to-output (compositor rule output &key (create t))
  "Apply RULE to OUTPUT in COMPOSITOR, creating its workspace when CREATE.

A declaration is a workspace with a name, optional number, output, type, layout, tab
overrides and persistence.  A named rule with :PERSISTENT NIL still creates its
workspace when a selector reaches it; on a fresh load its dynamic workspace exists
until it is empty and left, then prunes like any other.  When OUTPUT still holds the
built-in default workspace and RULE declares another identity, the default is dropped
so the declared set replaces it.  Returns the workspace or NIL."
  (when (workspace-rule-matches-output-p compositor rule output)
    (let* ((name (getf rule :name))
           (number (getf rule :number))
           (workspace (output-workspace output name)))
      ;; The built-in default is adopted when the declaration names the same
      ;; workspace; otherwise an empty default is removed so the declared set
      ;; replaces it and its number can be reused.
      (when (null workspace)
        (let ((default (find-if #'workspace-built-in-default-p
                                (coerce (output-workspaces output) 'list))))
          (when default
            (setf (workspace-built-in-default-p default) nil
                  *declaration-replaced-default* t)
            (if (and (string= (workspace-name default) name)
                     (or (null number) (= number (workspace-number default))))
                (setf workspace default)
                (when (workspace-empty-p default)
                  (output-remove-workspace-raw output default))))))
      (when (and workspace number (/= number (workspace-number workspace)))
        (if (workspace-built-in-default-p workspace)
            (progn
              (output-remove-workspace-raw output workspace)
              (setf workspace nil))
            (error "workspace ~S is numbered ~D and cannot be declared as ~D"
                   (workspace-name workspace) (workspace-number workspace) number)))
      (when (and (null workspace) create)
        (when number
          (let ((clash (find number (output-workspaces output)
                             :key #'workspace-number :test #'=)))
            (when clash
              (error "output ~S already has workspace ~S numbered ~D; cannot declare ~S with that number"
                     (output-name output) (workspace-name clash)
                     (workspace-number clash) name))))
        (let ((layout (and (getf rule :layout-spec)
                           (layout-from-spec (getf rule :layout-spec)
                                             :compositor compositor))))
          (setf workspace
                (output-add-workspace
                 output
                 :name name
                 :number number
                 :type (or (getf rule :type) :desktop)
                 :layout layout
                 :layout-explicit (and layout t)
                 :persistent (and (getf rule :persistent) t)))))
      (when workspace
        (setf (workspace-persistent-declared-p workspace) t
              (workspace-persistent workspace) (and (getf rule :persistent) t)
              (workspace-declared-output workspace) (getf rule :output)
              (workspace-type workspace) (or (getf rule :type) :desktop)
              (workspace-built-in-default-p workspace) nil)
        (when (getf rule :layout-spec)
          (setf (workspace-layout workspace)
                (layout-from-spec (getf rule :layout-spec)
                                  :compositor compositor)
                (workspace-layout-explicit-p workspace) t))
        (when (member :tabs rule)
          (setf (workspace-tab-options workspace)
                (copy-list (getf rule :tabs))))
        workspace))))

(defun apply-workspace-rules-to-output (compositor output &key (create t))
  "Apply every remembered workspace declaration that matches OUTPUT and return OUTPUT.

A newly added or returning output is rebuilt from the declarations that name it, so
its declared workspaces carry the same names, numbers, types, layouts, tabs and
persistence they were declared with, rather than being copied from another output."
  (unless *applying-workspace-rules*
    (let ((*applying-workspace-rules* t))
      (dolist (rule (compositor-workspace-rules compositor))
        (apply-workspace-rule-to-output compositor rule output :create create))))
  output)

(defun workspace-rule-target-outputs (compositor rule)
  "The outputs a new declaration should touch on COMPOSITOR now."
  (let ((wanted (getf rule :output)))
    (cond
      ((null wanted) (compositor-outputs compositor))
      (t
       (let ((output (output-named wanted compositor)))
         (and output (list output)))))))

(defun apply-workspace-rule (compositor rule)
  "Apply RULE to the outputs it targets on COMPOSITOR and return its targets."
  (let ((outputs (workspace-rule-target-outputs compositor rule))
        (targets '()))
    (let ((*applying-workspace-rules* t))
      (dolist (output outputs)
        (let ((workspace (apply-workspace-rule-to-output compositor rule output
                                                         :create t)))
          (when workspace (push (list output workspace) targets)))))
    (nreverse targets)))

(defun output-create-declared-workspace (output name compositor)
  "Create the declared workspace NAME on OUTPUT when a selector reaches it, or NIL.

Only a name a DEFINE-WORKSPACE declaration introduced for this output is created on
demand; a name that belongs to another output or is not declared still fails as a
typo.  The workspace is given the declaration's metadata, layout and tab overrides
immediately.  Returns the new workspace."
  (let ((rule (workspace-declaration-for name compositor)))
    (when (and rule (workspace-rule-matches-output-p compositor rule output))
      (let ((*applying-workspace-rules* t))
        (apply-workspace-rule-to-output compositor rule output :create t))
      (output-workspace output name))))

(defun output-create-declared-workspace-for (output designator compositor)
  "Create the declared workspace DESIGNATOR names or numbers on OUTPUT, or NIL.

DESIGNATOR is a workspace name or a positive number; only a declaration targeting
OUTPUT creates anything, so a typo or a name that belongs to another output still
fails at the caller."
  (let ((rule
          (if (integerp designator)
              (find-if (lambda (rule)
                         (and (eql designator (getf rule :number))
                              (workspace-rule-matches-output-p compositor rule output)))
                       (compositor-workspace-rules compositor))
              (let ((name (if (stringp designator)
                              designator
                              (string designator))))
                (let ((rule (workspace-declaration-for name compositor)))
                  (and rule
                       (workspace-rule-matches-output-p compositor rule output)
                       rule))))))
    (when rule
      (output-create-declared-workspace output (getf rule :name) compositor))))

(defun define-workspace (&rest arguments)
  "Declare a workspace and return its rule.

    (define-workspace \"chat\" :number 2 :output \"HDMI-A-1\" :type :group
                      :layout :master :master-count 2
                      :tabs '(:default-display :tabbed) :persistent t)

The first argument is the workspace name; it may be omitted when :NUMBER is given,
in which case the name defaults to the number written as a string.  Options are:

  :number N        positive integer identity; omitted takes the lowest free number
  :output NAME     the output the declaration belongs to (focused output when omitted)
  :type TYPE       :desktop (default) or :group
  :persistent BOOL keep the workspace when empty (default true); NIL makes it dynamic
  :layout TYPE ... the layout policy and its own options for this workspace
  :tabs PLIST      per-workspace SET-TABS overrides

A declaration set replaces an output's built-in empty dynamic workspace.  Declared
workspaces keep their names and numbers across reloads and returning outputs; the
rules are remembered so a hotplugged output declared here is rebuilt.  Unknown keys,
non-positive numbers, duplicate names, duplicate numbers on one output and unknown
tab or layout values are refused by name.  Declaring the same name twice in one load
is an error.  A reload clears the declarations and updates existing workspace objects
rather than recreating them."
  (let* ((compositor (config-compositor))
         (positional-name nil)
         (keyword-name nil)
         (keyword-name-given nil)
         (options nil))
    (when (null arguments)
      (error "DEFINE-WORKSPACE needs a name or :number"))
    (if (keywordp (first arguments))
        (setf options arguments)
        (setf positional-name (config-group-name (first arguments))
              options (rest arguments)))
    (let ((number-given nil)
          (number nil)
          (output-given nil)
          (output-name nil)
          (type :desktop)
          (persistent t)
          (tabs-given nil)
          (tabs nil)
          (layout-type nil)
          (layout-options '()))
      (loop while options
            for key = (pop options)
            do (when (null options)
                 (error "DEFINE-WORKSPACE option ~S needs a value" key))
               (let ((value (pop options)))
                 (case key
                   (:number
                    (unless (and (integerp value) (plusp value))
                      (error "a workspace number must be a positive integer, not ~S"
                             value))
                    (setf number-given t
                          number value))
                   (:name
                    (when positional-name
                      (error "DEFINE-WORKSPACE takes a name in one place, not both ~S and :name"
                             positional-name))
                    (unless value
                      (error "DEFINE-WORKSPACE :name needs a workspace name"))
                    (setf keyword-name (config-group-name value)
                          keyword-name-given t))
                   (:output
                    (unless value
                      (error "DEFINE-WORKSPACE :output needs an output name"))
                    (setf output-given t
                          output-name (config-name-string value)))
                   (:type
                    (let ((wanted (config-keyword value)))
                      (unless (member wanted '(:desktop :group))
                        (error "a workspace type must be :desktop or :group, not ~S"
                               value))
                      (setf type wanted)))
                   (:persistent
                    (setf persistent (and value t)))
                   (:tabs
                    (unless (config-proper-list-p value)
                      (error ":tabs must be a plist of tab options, not ~S" value))
                    (setf tabs-given t
                          tabs (normalize-tab-options value)))
                   (:layout
                    (setf layout-type value))
                   ((:index :region :home-output :order)
                    (error "DEFINE-WORKSPACE no longer accepts :~(~A~); declare the workspace with :number, :output, :type, :layout, :tabs and :persistent"
                           key))
                   (otherwise
                    (setf layout-options
                          (append layout-options (list key value)))))))
      (let* ((name (or positional-name
                       (and keyword-name-given keyword-name)
                       (and number-given (format nil "~D" number))))
             (number (or (and number-given number)
                         (and name (workspace-name-number name)))))
        (unless name
          (error "DEFINE-WORKSPACE needs a name or :number"))
        (unless output-given
          (let ((target (or (focused-output compositor)
                            (first (compositor-outputs compositor)))))
            (unless target
              (error "DEFINE-WORKSPACE has no output to declare workspace ~S on"
                     name))
            (setf output-name (output-name target))))
        (let* ((spec (config-layout-spec layout-type layout-options)))
          (when spec
            ;; Build once so an unknown layout or option fails the load here rather
            ;; than waiting for a matching workspace.
            (layout-from-spec spec :compositor compositor))
          (when (workspace-declaration-for name compositor)
            (error "workspace ~S is declared twice" name))
          (when number
            (let ((clash (find-if
                          (lambda (rule)
                            (and (eql number (getf rule :number))
                                 (string-equal output-name (getf rule :output))))
                          (compositor-workspace-rules compositor))))
              (when clash
                (error "workspace number ~D on output ~S is already declared for workspace ~S"
                       number output-name (getf clash :name)))))
          (let ((target (output-named output-name compositor)))
            (when target
              (let* ((existing (output-workspace target name))
                     (default (find-if #'workspace-built-in-default-p
                                       (coerce (output-workspaces target) 'list))))
                (when (and existing (not (eq existing default)) number
                           (/= number (workspace-number existing)))
                  (error "workspace ~S is numbered ~D and cannot be declared as ~D"
                         (workspace-name existing)
                         (workspace-number existing) number))
                (when number
                  (let ((other (find-if
                                (lambda (workspace)
                                  (and (= number (workspace-number workspace))
                                       (not (eq workspace existing))
                                       (not (eq workspace default))))
                                (coerce (output-workspaces target) 'list))))
                    (when other
                      (error "output ~S already has workspace ~S numbered ~D; cannot declare ~S with that number"
                             (output-name target) (workspace-name other)
                             (workspace-number other) name)))))))
          (let ((rule
                  (append
                   (list :name name)
                   (when number (list :number number))
                   (list :output output-name
                         :type type
                         :persistent persistent)
                   (when spec (list :layout-spec spec))
                   (when tabs-given (list :tabs tabs)))))
            (setf (compositor-workspace-rules compositor)
                  (append (compositor-workspace-rules compositor) (list rule)))
            (apply-workspace-rule compositor rule)
            (apply-layout compositor)
            rule))))))
