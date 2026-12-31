;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Layouts: the base class, the protocol, and the registry a policy is named in.
;;;;
;;;; A layout is a rule that turns the frames of one group into rectangles inside a
;;;; region.  It answers three questions:
;;;;
;;;;   LAYOUT-FRAME-RECTS  where each frame goes            (geometry)
;;;;   LAYOUT-INSERTION    where a new client's frame goes   (structure)
;;;;   LAYOUT-DISPLAY      which clients of the group are shown  (visibility)
;;;;
;;;; The geometry is numbers and nothing else: no scene node is moved and no client is
;;;; asked for a size here, so a policy can be tested on arithmetic.  WORKSPACE.lisp
;;;; applies the rectangles.
;;;;
;;;; A policy is one file in src/layouts/, and adding one is subclassing LAYOUT,
;;;; implementing LAYOUT-FRAME-RECTS and -- when it differs -- the other two, then
;;;; registering a name with DEFINE-LAYOUT.  The registry is what a configuration's
;;;; :type is looked up in, so a user's policy is selected by the same `(set-default-layout ...)`
;;;; section the built-in ones are, with no code in the compositor that knows its name.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; The class and the protocol
;;; ---------------------------------------------------------------------------

(defclass layout ()
  ((name :initarg :name :initform nil :accessor layout-name)
   (gap :initarg :gap :initform 0 :accessor layout-gap)
   (margin :initarg :margin :initform 0 :accessor layout-margin)
   ;; Whether the spec that built this layout named the spacing.  A layout that did
   ;; keeps it when SET-GAPS changes the session's; one that did not follows the session.
   (gap-explicit-p :initform nil :accessor layout-gap-explicit-p)
   (margin-explicit-p :initform nil :accessor layout-margin-explicit-p))
  (:documentation
   "A rule that divides a workspace area among the frames of one workspace.

LAYOUT-FRAME-RECTS is the interface every policy implements.  A layout carries its own
parameters as slots, so changing a workspace's layout is changing one object rather than
a global setting, and two workspaces may run different rules at the same time (D342).
GAP is the space between neighbouring frames and MARGIN the space between the outer
frames and the workspace area's edge; both default to 0.  NAME is the registry keyword
the layout was built from, for diagnostics and for the control surface."))

(defgeneric layout-frame-rects (layout group x y width height)
  (:documentation
   "The rectangle each frame of GROUP gets inside X, Y, WIDTH, HEIGHT.

Returns a list of (FRAME X Y WIDTH HEIGHT), one per frame of
(WORKSPACE-FRAMES GROUP), in layout order.  GROUP is passed rather than the frame tree
so a policy can also read what the workspace knows and the tree does not: the focused
client, the frame it lives in, and the workspace's own layout state
(WORKSPACE-LAYOUT-SETTING).  A policy that needs none of it ignores the argument.  The
rectangles are the layout's whole answer; nothing is applied here."))

(defgeneric layout-insertion (layout)
  (:documentation
   "How a client that arrives with no frame named is placed, as a keyword.

:COLUMN appends a new frame in layout order, :SPLIT divides the focused frame's space
with the newcomer, :FLOAT gives the newcomer its own rectangle, and :SCROLL adds a new
column at the right of a scrolling strip.  The default is :COLUMN, which is what most
tiling layouts want."))

(defgeneric layout-insertion-index (layout group)
  (:documentation
   "The position in the frame order a new frame takes, or NIL to append.

Only a layout whose LAYOUT-INSERTION is :COLUMN is asked.  An index is zero-based
among the group's current frames; NIL keeps the layout's ordinary append at the end.
A layout that puts new clients at the top of a stack or among its masters answers
the index that keeps that order, while the frames already there keep their places."))

(defmethod layout-insertion-index ((layout layout) group)
  (declare (ignore group))
  nil)

(defgeneric layout-split-placement (layout group frame)
  (:documentation
   "For a :SPLIT layout, the DIRECTION and BEFORE flag for a new frame beside FRAME.

Returns two values: the split direction (:ROW or :COLUMN) and whether the new frame
goes before FRAME in the frame order rather than after it.  The default answers
(:ROW, NIL), preserving the right/below placement a split policy starts with."))

(defmethod layout-split-placement ((layout layout) group frame)
  (declare (ignore group frame))
  (values :row nil))

(defgeneric layout-display (layout)
  (:documentation
   "Which clients of the group this layout puts on the screen.

:FRAME shows each frame's selected tab, so a frame is one visible client (:TAB and
:FRAME mean the same thing).  :STACK shows every client of every frame, which is what a
stacking layout means by stacking.  :SINGLE shows only the focused frame's tab, which is
what a monocle layout means.  The default is :FRAME."))

(defmethod layout-insertion ((layout layout))
  :column)

(defmethod layout-display ((layout layout))
  :frame)

(defgeneric layout-boundaries (layout group x y width height)
  (:documentation
   "The lines of this group's arrangement a pointer may drag, each as a plist.

X, Y, WIDTH and HEIGHT are the workspace area the workspace is laid out in.  A boundary is
(:KIND :FRAME-SPLIT :TARGET SPLIT :AXIS :X|:Y :ORIGIN N :EXTENT N :POSITION N :START N
:LENGTH N): the kind and target say what a drag writes, AXIS which coordinate it moves
on, ORIGIN and EXTENT are the span whose fraction is the value a drag produces,
POSITION is where the line is now, and START and LENGTH are the line's own extent along
the other axis, which is what makes a press mean one line rather than another.  The
drawing code and the drag both read the model through this, so a policy that arranges
by position and has no lines of its own simply answers NIL -- which is the default.

This is the fourth question a layout answers (D151).  It exists because a frame split
is not a division of the screen: whether it means anything is the policy's answer, and
only a policy that divides by the frame tree can say where its draggable lines are."))

(defmethod layout-boundaries ((layout layout) group x y width height)
  (declare (ignore group x y width height))
  nil)

(defgeneric layout-floats-p (layout)
  (:documentation
   "True when LAYOUT leaves each frame at its own rectangle rather than dividing space.

A tiling layout computes a rectangle per frame and keeps none, so a frame's own RECT
is ignored; the floating layout gives every frame its own RECT and cascades one that has
none.  A drag or a nudge that asks whether a window is free asks this through the group,
because a frame in the tree of a floating layout is as free as one of a group's floating
frames (D156, D158, D249)."))

(defmethod layout-floats-p ((layout layout))
  nil)

;;; ---------------------------------------------------------------------------
;;; Geometry helpers, for policies to build on
;;; ---------------------------------------------------------------------------

(defun inset-rect (x y width height margin)
  "X, Y, WIDTH, HEIGHT shrunk by MARGIN on every side, never below one pixel."
  (values (+ x margin) (+ y margin)
          (max 1 (- width (* 2 margin)))
          (max 1 (- height (* 2 margin)))))

(defun split-rects (x y width height direction ratio gap)
  "Two rectangles sharing X, Y, WIDTH, HEIGHT, divided by DIRECTION at RATIO.

DIRECTION is :ROW for side by side and :COLUMN for one above the other.  GAP is the
space between them, taken from the second rectangle's share so the pair still ends at
the far edge.  Returns eight values: the first rectangle's X, Y, WIDTH, HEIGHT and then
the second's."
  (ecase direction
    (:row
     (let* ((inner (max 2 (- width gap)))
            (first-width (max 1 (min (1- inner) (floor (* inner ratio))))))
       (values x y first-width height
               (+ x first-width gap) y (- inner first-width) height)))
    (:column
     (let* ((inner (max 2 (- height gap)))
            (first-height (max 1 (min (1- inner) (floor (* inner ratio))))))
       (values x y width first-height
               x (+ y first-height gap) width (- inner first-height))))))

(defun tile-sizes (length count gap)
  "COUNT sizes that fill LENGTH with GAP between neighbours.

The sizes are as equal as integer arithmetic allows: every tile but the last gets the
base size, and the last takes what is left, so the tiles end exactly at the far edge
instead of a few pixels short.  Returns a list of COUNT positive integers, or NIL when
COUNT is zero."
  (when (plusp count)
    (let* ((inner (max count (- length (* gap (1- count)))))
           (base (max 1 (floor inner count)))
           (last (max 1 (- inner (* base (1- count))))))
      (loop for index below count
            collect (if (= index (1- count)) last base)))))

(defun cascade-rect (index x y width height &key (offset 32) (share 2/3))
  "The rectangle a floating frame with INDEX gets, inside X, Y, WIDTH, HEIGHT.

Each frame is offset from the last so a cascade of them is visible as a stack of
titles rather than one frame; the size is SHARE of the region, clamped to it so a
frame is never placed outside the region it belongs to.  Returns (X Y WIDTH HEIGHT)."
  (let* ((frame-width (max 1 (min width (floor (* width share)))))
         (frame-height (max 1 (min height (floor (* height share)))))
         (step (* offset index))
         (max-x (max 0 (- width frame-width)))
         (max-y (max 0 (- height frame-height))))
    (list (min (+ x (mod step (1+ max-x))) (+ x max-x))
          (min (+ y (mod step (1+ max-y))) (+ y max-y))
          frame-width frame-height)))

(defun clamp-frame-rect (rect x y width height)
  "RECT clamped inside X, Y, WIDTH, HEIGHT, so a frame cannot be dragged off-screen.

RECT is (X Y WIDTH HEIGHT) or NIL, and NIL answers NIL.  The size shrinks to the
workspace area's when it is bigger, and the origin moves so the frame's far edge is at
the area's."
  (when rect
    (destructuring-bind (frame-x frame-y frame-width frame-height) rect
      (let* ((frame-width (max 1 (min frame-width width)))
             (frame-height (max 1 (min frame-height height)))
             (frame-x (max x (min frame-x (+ x (- width frame-width)))))
             (frame-y (max y (min frame-y (+ y (- height frame-height))))))
        (list frame-x frame-y frame-width frame-height)))))

(defun centred-window-rect (index x y width height window-width window-height
                            &key (offset 32))
  "The rectangle floating window number INDEX gets: centred in X, Y, WIDTH, HEIGHT.

A window floats to be seen, and the middle of the group is where a question is seen: the
first floating window is centred exactly, and each further one steps OFFSET down and
right from that middle so two of them are not one on top of the other, wrapped and clamped
inside the workspace area the way a cascade is.  The size is the window's own, shrunk to the area
when a client asks for more than there is, because a floating window's size is the client's
and not the compositor's.  Returns (X Y WIDTH HEIGHT)."
  (let* ((size-width (max 1 (min window-width width)))
         (size-height (max 1 (min window-height height)))
         (centre-x (+ x (floor (- width size-width) 2)))
         (centre-y (+ y (floor (- height size-height) 2)))
         (step (* offset index))
         (max-x (max 0 (- width size-width)))
         (max-y (max 0 (- height size-height))))
    (list (min (+ centre-x (mod step (1+ max-x))) (+ x max-x))
          (min (+ centre-y (mod step (1+ max-y))) (+ y max-y))
          size-width size-height)))

(defun pair-frames-with-rects (frames rects)
  "FRAMES and RECTS zipped into (FRAME X Y WIDTH HEIGHT), stopping at the shorter one.

A layout that computes a rectangle per frame writes `(loop for frame in frames for
(x y width height) in rects collect (list frame x y width height))` often enough that
this is the one place it is written."
  (loop for frame in frames
        for rect in rects
        collect (list* frame rect)))

;;; ---------------------------------------------------------------------------
;;; The registry
;;; ---------------------------------------------------------------------------

(defvar *layouts* (make-hash-table :test #'eq)
  "The layout policies by name: keyword to (CONSTRUCTOR . DOCUMENTATION).

A name is what a configuration's :type says and what LAYOUT-TYPES reports.  Each
built-in policy registers itself when its file loads, so the registry is the list of
policies this image actually has, not a list maintained by hand somewhere else.")

(defun register-layout (name constructor &key documentation)
  "Make CONSTRUCTOR the policy named NAME and return NAME.

CONSTRUCTOR takes one argument: the option plist a configuration section produced, with
:GAPS and :MARGIN already defaulted.  NAME is a keyword, and registering it again
replaces the old policy, which is what reloading a user's layout file should do."
  (check-type name keyword)
  (unless (functionp constructor)
    (error "the layout ~S needs a function, not ~S" name constructor))
  (setf (gethash name *layouts*) (cons constructor documentation))
  name)

(defmacro define-layout (name (options) &body body)
  "Register BODY as the policy named NAME; OPTIONS is its option plist.

BODY returns a LAYOUT instance.  A string first in BODY is the policy's documentation,
which LAYOUT-TYPES can report.  The name may be a keyword or a symbol, which is made
into one, so `(define-layout master (options) ...)` and `:MASTER` are the same name.

    (define-layout :centred (options)
      \"One frame, centred, at half the workspace area's size.\"
      (make-instance 'centred-layout
                     :gap (getf options :gaps 0)
                     :margin (getf options :margin 0)))"
  (let ((doc (and (stringp (first body)) (first body)))
        (forms (if (stringp (first body)) (rest body) body)))
    `(register-layout (intern (string-upcase (string ',name)) :keyword)
                      (lambda (,options) ,@forms)
                      :documentation ,doc)))

(defun layout-types ()
  "Every registered policy name, sorted, as a list of keywords.

This is what a configuration may name, and it is read from the registry at the moment
it is asked, so a policy a user defined in their init.lisp is included."
  (sort (loop for name being the hash-keys of *layouts* collect name) #'string<))

(defun copy-layout-registry ()
  "A copy of *LAYOUTS*, so a check may add a name without touching the image's registry.

A test or a check that loads a policy into a throwaway image uses this, so a name
registered for a file that is not part of the running session does not become a policy
the image claims to have."
  (let ((copy (make-hash-table :test (hash-table-test *layouts*)
                               :size (hash-table-size *layouts*))))
    (maphash (lambda (name entry) (setf (gethash name copy) entry)) *layouts*)
    copy))

(defun layout-documentation (name)
  "The documentation string of policy NAME, or NIL."
  (cdr (gethash (intern (string-upcase (string name)) :keyword) *layouts*)))

(defun plist-without (plist keys)
  "PLIST without the entries whose key is in KEYS, in order."
  (loop for (key value) on plist by #'cddr
        unless (member key keys)
          append (list key value)))

(defun make-layout (type &optional options)
  "The layout named TYPE, built from OPTIONS, a plist of its settings.

TYPE may be a keyword or a symbol.  OPTIONS is what a configuration section produced;
:GAPS and :MARGIN are defaulted to 0 here so no policy has to ask whether they are
there -- a spec that leaves them out says nothing about spacing, and a session's own
default is added by LAYOUT-FROM-SPEC, which is the call a configuration makes.  Signals
an error naming the registered policies when TYPE is unknown, because a config that asks
for a layout the image does not have has made a mistake worth hearing."
  (let* ((type (intern (string-upcase (string type)) :keyword))
         (entry (gethash type *layouts*))
         (options (list* :gaps (getf options :gaps 0)
                         :margin (getf options :margin 0)
                         (plist-without options '(:gaps :margin)))))
    (unless entry
      (error "no layout named ~S; this image has ~{~S~^, ~}" type (layout-types)))
    (funcall (car entry) options)))

(defun layout-spacing-spec (spec compositor)
  "SPEC with the :GAPS and :MARGIN it leaves out taken from COMPOSITOR, or 0.

A spec that names one of them keeps it, because a workspace that says :gaps 2 means two
pixels even when the session says eight; a spec that names neither inherits the session's
spacing, which is what SET-GAPS is for.  COMPOSITOR may be NIL -- a layout
built outside a session, in a test or on the REPL -- and then silence is zero."
  (list* :gaps (or (getf spec :gaps) (and compositor (compositor-gaps compositor)) 0)
         :margin (or (getf spec :margin) (and compositor (compositor-margin compositor)) 0)
         (plist-without spec '(:gaps :margin))))

(defun layout-from-spec (spec &key compositor)
  "The layout SPEC describes, as an object.

SPEC is a plist whose :TYPE a policy registered itself under and whose other keys are
that policy's options; a spec with no :TYPE asks for MASTER.  There is no case analysis
here: the registry constructs the layout, so a built-in policy and a user's are built by
the same call.  This is the step from what a configuration file said to the object a
group runs, which is also why it is where the session's spacing is filled in: a spec that
names no gaps gets COMPOSITOR's, and one that names them keeps them
(LAYOUT-SPACING-SPEC)."
  (let ((layout (make-layout (or (getf spec :type) :master)
                             (layout-spacing-spec spec compositor))))
    (setf (layout-gap-explicit-p layout) (and (member :gaps spec) t)
          (layout-margin-explicit-p layout) (and (member :margin spec) t))
    layout))

;;; ---------------------------------------------------------------------------
;;; The count-based arithmetic the layouts are tested on
;;; ---------------------------------------------------------------------------

(defgeneric layout-rectangles (layout width height count)
  (:documentation
   "The rectangles LAYOUT gives COUNT windows in a WIDTH by HEIGHT workspace area.

Returns a list of (X Y WIDTH HEIGHT) in window order: the first rectangle is the
first window's slot.  A count of zero returns NIL.  This is the arithmetic on numbers,
which is what a layout can be tested on without a group; a policy that tiles by
position implements it, and one that reads a group's tree answers NIL because there
are no trees here."))

;;; ---------------------------------------------------------------------------
;;; Configuring layouts
;;; ---------------------------------------------------------------------------
;;
;; These are the setters a configuration calls.  They change the running compositor
;; directly: a layout is a value on a group, so "set the default layout" means walking
;; the groups that exist now and making new ones inherit the same spec later.

(defun compositor-groups (compositor)
  "Every workspace of every output of COMPOSITOR, in output order."
  (loop for output in (compositor-outputs compositor)
        append (coerce (output-workspaces output) 'list)))

(defun parse-output-default-layout-value (value compositor)
  "VALUE as a layout spec for CONFIGURE-OUTPUT :DEFAULT-LAYOUT, or an error naming it.

VALUE is a layout name (keyword, symbol or string) or a list `(TYPE :OPTION VALUE ...)`,
the same spec LAYOUT-FROM-SPEC reads, or NIL to clear the output's own default.  Building
the layout once here makes an unknown policy or option fail the configuration load with a
message naming :default-layout rather than waiting for a workspace to appear (D343)."
  (unless (or (null value)
              (symbolp value)
              (stringp value)
              (and (consp value) (symbolp (first value))))
    (error ":default-layout must be a layout name or a list (TYPE :option value ...), not ~S"
           value))
  (when value
    (let ((spec (handler-case (config-layout-spec value nil)
                  (error (condition)
                    (error ":default-layout ~S is not a layout spec: ~A"
                           value (princ-to-string condition))))))
      (handler-case (layout-from-spec spec :compositor compositor)
        (error (condition)
          (error ":default-layout ~S is not a usable layout: ~A"
                 value (princ-to-string condition))))
      spec)))

(defun set-workspace-layout-object (group spec compositor &key explicit)
  "Give GROUP the layout SPEC describes in COMPOSITOR, and return the layout.

EXPLICIT true records that this was a choice for GROUP itself -- a declaration layout,
SET-WORKSPACE-LAYOUT or SET-LAYOUT -- so a session or output default applied later does
not replace it.  A default applied by SET-DEFAULT-LAYOUT or CONFIGURE-OUTPUT leaves the
flag NIL."
  (setf (workspace-layout group)
        (layout-from-spec (or spec (list :type :master)) :compositor compositor)
        (workspace-layout-explicit-p group) (and explicit t)))

(defun apply-global-layout-options (compositor options)
  "Apply the session-wide layout keys in OPTIONS to COMPOSITOR and return the rest.

:NEW-EXITS-FULLSCREEN, :CLIENT-MAXIMIZE and :STRUTS are layout.* keys that do not
belong to a policy object: they change when a fullscreen window gives way to an arrival,
what a client's own maximize request fills, and the area every layout divides.  They
accept the values the configuration writes, are validated here so --check-config fails
naming the option, and are removed from the plist so no layout constructor has to know
them.  A key that is absent keeps its previous value; BEGIN-CONFIGURATION resets all
three before a reload."
  (let ((applied '()))
    (loop for (key value) on options by #'cddr
          do (case key
               (:new-exits-fullscreen
                (push key applied)
                (setf (compositor-new-exits-fullscreen compositor)
                      (parse-new-exits-fullscreen-value value)))
               (:client-maximize
                (push key applied)
                (setf (compositor-client-maximize compositor)
                      (or (parse-client-maximize-value value)
                          (error ":client-maximize must be :column or :edges, not ~S"
                                 value))))
               (:struts
                (push key applied)
                (setf (compositor-struts compositor)
                      (parse-layout-struts-value value)))))
    (plist-without options applied)))

(defun apply-layout-struts (x y width height struts)
  "X, Y, WIDTH, HEIGHT inset by the signed per-edge STRUTS plist.

Positive edges reserve space inside the layer-shell exclusive zones and negative
edges let the layout extend beneath panels or past the output edge.  The answer keeps
at least one pixel in each dimension, because a workspace area is a rectangle a client can be
configured for.  Returns four values X, Y, WIDTH and HEIGHT."
  (let ((left (or (getf struts :left) 0))
        (right (or (getf struts :right) 0))
        (top (or (getf struts :top) 0))
        (bottom (or (getf struts :bottom) 0)))
    (values (+ x left)
            (+ y top)
            (max 1 (- width left right))
            (max 1 (- height top bottom)))))

(defun set-default-layout (type &rest options)
  "Make TYPE, with OPTIONS, the layout every workspace without its own starts with.

    (set-default-layout :master :master-count 1 :master-ratio 0.6)

OPTIONS are TYPE's own layout options plus the session-wide layout keys
:new-exits-fullscreen, :client-maximize and :struts, which apply to every layout and
every workspace rather than to this policy object.  A workspace with its own layout --
from DEFINE-WORKSPACE :layout, SET-WORKSPACE-LAYOUT or SET-LAYOUT -- keeps it.  On an
output whose CONFIGURE-OUTPUT named :default-layout, the output's default wins over this
session default; the session default applies to outputs without one.  Call order among
the defaults does not matter: the most specific setting is in force (D343).  The
session-wide keys stay session-wide."
  (let* ((compositor (config-compositor))
         (options (apply-global-layout-options compositor options))
         (spec (config-layout-spec type options)))
    (setf (compositor-default-layout-spec compositor) spec)
    (dolist (group (compositor-groups compositor))
      (unless (workspace-layout-explicit-p group)
        (let* ((output (workspace-output group))
               (effective (or (and output (output-default-layout-spec output))
                              spec)))
          (set-workspace-layout-object group effective compositor :explicit nil))))
    (sync-usable-area compositor)
    (apply-layout compositor)
    spec))

(defun set-workspace-layout (workspace type &rest options)
  "Give WORKSPACE the layout TYPE with OPTIONS, and return the layout spec.

    (set-workspace-layout \"4\" :scrolling :extent-presets '(1/3 1/2 2/3 1))

WORKSPACE is a workspace, a name, a positive workspace number, or :NEXT/:PREVIOUS,
resolved across the session: a name or number applies to every workspace that carries
it, while an object or a directional selector names one workspace.  The spec is
remembered under the name (a selector's own name, or a resolved workspace's name), so a
workspace created later with that name gets it too.  A non-positive workspace number is
refused."
  (when (and (integerp workspace) (not (plusp workspace)))
    (error "a workspace number must be a positive integer, not ~S" workspace))
  (let* ((compositor (config-compositor))
         (spec (config-layout-spec type options))
         (named (or (and (or (stringp workspace) (symbolp workspace))
                         (config-group-name workspace))
                    (and (integerp workspace)
                         (format nil "~D" workspace))))
         (targets
           (cond
             ((typep workspace 'workspace)
              (list (workspace-designator workspace compositor)))
             ((member workspace '(:next :previous) :test #'eq)
              (list (workspace-designator workspace compositor)))
             ((or (stringp workspace) (symbolp workspace))
              (let ((name (config-group-name workspace)))
                (remove-if-not (lambda (group)
                                 (string= (workspace-name group) name))
                               (compositor-groups compositor))))
             ((integerp workspace)
              (remove-if-not (lambda (group)
                               (eql (workspace-number group) workspace))
                             (compositor-groups compositor)))
             (t
              (list (workspace-designator workspace compositor))))))
    (let ((name (or named (and targets (workspace-name (first targets))))))
      (when name
        (setf (compositor-workspace-layout-specs compositor)
              (acons name spec
                     (remove name (compositor-workspace-layout-specs compositor)
                             :key #'car :test #'string=)))))
    (dolist (group targets)
      (set-workspace-layout-object group spec compositor :explicit t))
    (apply-layout compositor)
    spec))

(defun set-gaps (&rest options)
  "Set the session's spacing: :width between neighbours and :margin at a workspace's edge.

A layout that names its own :gaps or :margin keeps it; this is the default a layout built
after this call inherits.  The layouts already built are not rebuilt, so set the spacing
before the layouts that should use it."
  (let ((compositor (config-compositor))
        (gap (or (getf options :width) 0))
        (margin (or (getf options :margin) 0)))
    (setf (compositor-gaps compositor) gap
          (compositor-margin compositor) margin)
    (dolist (group (compositor-groups compositor))
      (let ((layout (workspace-layout group)))
        (when layout
          (unless (layout-gap-explicit-p layout)
            (setf (layout-gap layout) gap))
          (unless (layout-margin-explicit-p layout)
            (setf (layout-margin layout) margin)))))
    (apply-layout compositor)
    (copy-list options)))

(defun layout-spec-for-group (compositor group-name group-spec)
  "The layout spec a workspace called GROUP-NAME should run, most specific first.

GROUP-SPEC is the workspace's own, then SET-WORKSPACE-LAYOUT's spec for its name, then
SET-DEFAULT-LAYOUT, then the built-in master/stack."
  (or group-spec
      (cdr (assoc group-name (compositor-workspace-layout-specs compositor)
                  :test #'string=))
      (compositor-default-layout-spec compositor)
      (list :type :master)))
