;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The compositor: its outputs, their workspaces, and what a new window joins.
;;;;
;;;; The framework owns the protocol, the scene and the frame.  This file owns the
;;;; answer to "where does a window go": an output owns an ordered set of workspaces,
;;;; shows one at a time, and each workspace arranges its clients in a tree of frames.
;;;; A window that maps joins the selected workspace of the output that has the focus,
;;;; which is the whole placement policy.
;;;;
;;;; A client is a member of one or more workspaces on one output (ASSIGN-CLIENT moves
;;;; it instead of copying it), and an output shows exactly one workspace, so no client
;;;; can be displayed twice across any number of outputs.  A :GROUP workspace can hold
;;;; the same client in several workspaces; a :DESKTOP workspace is exclusive.
;;;;
;;;; The exported query functions read this model without a message layer: a REPL
;;;; attached to the running image calls WORKSPACES, and a script calls the same
;;;; function through the image.  *COMPOSITOR* is the running one, so the common
;;;; case needs no argument.

(in-package #:cl-user)

(in-package #:rattoon)

(defvar *compositor* nil
  "The running compositor, or NIL outside a session.

The control functions default to it, so a REPL or a script asks about the session
that is running rather than naming it on every call.")

;;; ---------------------------------------------------------------------------
;;; Scratchpad model
;;; ---------------------------------------------------------------------------
;;
;; A scratchpad is a named collection of windows kept out of every arrangement until a
;; key asks for them (D187, D345).  The collection on the compositor is keyed by pad
;; name and always holds the implicit "default" pad, so the commands written before
;; named pads existed keep working.  Each member remembers the output, workspace and
;; floating state it came from, which is what restoring it to the desktop uses.

(defparameter +default-scratchpad-name+ "default"
  "The name of the implicit scratchpad that exists without a declaration.")

(defstruct (scratchpad-member
             (:constructor make-scratchpad-member
                 (window &key source-output source-workspace floating-p
                               frame-rect rect rect-area)))
  window source-output source-workspace floating-p frame-rect rect rect-area)

(defstruct (scratchpad
             (:constructor make-scratchpad (name))
             (:copier nil))
  name
  (members nil)
  (spawn-when-empty nil)
  (hide-when-empty nil)
  (proportional-size nil)
  (modal t)
  (sticky nil)
  (declared-p nil)
  (visible-output nil)
  (focused-window nil))

(defun make-scratchpad-collection ()
  "Make the scratchpad table with the implicit default pad already in it."
  (let ((table (make-hash-table :test #'equalp)))
    (setf (gethash +default-scratchpad-name+ table)
          (make-scratchpad +default-scratchpad-name+))
    table))

(defun scratchpad-name-key (name)
  "NAME as the string key of a scratchpad collection; NIL means the default pad.

Strings keep their spelling, symbols are downcased, and NIL is the implicit default.
A value that is neither names no pad and is refused by the caller."
  (cond
    ((null name) +default-scratchpad-name+)
    ((stringp name) name)
    ((symbolp name) (string-downcase (symbol-name name)))
    (t nil)))

(defclass rattoon-output ()
  ((name :initarg :name :initform "output-1" :accessor %output-name)
   (x :initarg :x :initform 0 :accessor %output-x)
   (y :initarg :y :initform 0 :accessor %output-y)
   ;; Whether the output is drawn, when there is no framework output to hold the
   ;; answer (D282).  A disabled output keeps its workspaces and windows.
   (enabled :initarg :enabled :initform t :accessor %output-enabled)
   (width :initarg :width :initform 1280 :accessor %output-width)
   (height :initarg :height :initform 800 :accessor %output-height)
   ;; Device pixels per layout coordinate, as the framework output draws it.  Kept here
   ;; too because a mode is chosen in layout terms and a card's mode is in device pixels.
   (scale :initarg :scale :initform 1 :accessor %output-scale)
   ;; The output's workspaces and the one it is showing.  These belong directly to the
   ;; output: there are no regions or splits between an output and its workspaces.
   (workspaces :initarg :workspaces :initform #() :accessor output-workspaces)
   (selection :initform nil :accessor output-selection)
   (previous-selection :initform nil :accessor output-previous-selection)
   ;; Per-output workspace stepping and overview policy.  Workspace persistence and
   ;; type live on each workspace, not on the output.
   (cyclic-workspaces :initarg :cyclic-workspaces :initform nil
                      :accessor output-cyclic-workspaces)
   (cyclic-workspaces-explicit-p :initarg :cyclic-workspaces-explicit-p
                                 :initform nil
                                 :accessor output-cyclic-workspaces-explicit-p)
   (workspace-axis :initarg :workspace-axis :initform :unset
                   :accessor output-workspace-axis)
   ;; The output-wide default layout spec from CONFIGURE-OUTPUT :DEFAULT-LAYOUT, or NIL
   ;; to follow the session's SET-DEFAULT-LAYOUT.  A workspace's own layout still wins
   ;; over it (D343).
   (default-layout-spec :initform nil :accessor output-default-layout-spec)
   ;; The usable rectangle the layout fills, as (X Y WIDTH HEIGHT), kept up to date by
   ;; SYNC-USABLE-AREA from the layer-shell area and the session's struts.
   (layout-area :initarg :layout-area :initform nil :accessor output-layout-area)
   ;; The rectangle the layer shells' exclusive zones last left, as (X Y WIDTH HEIGHT),
   ;; or NIL before the first sync.
   (usable-area :initform nil :accessor %output-usable-area)
   ;; The framework output this model describes: its target, its scale and its
   ;; exclusive zones.  NIL for an output this compositor only models, which a test
   ;; that wants a second screen without a backend uses.
   (framework :initarg :framework :initform nil :accessor output-framework)
   ;; The card's screen behind it, when a VT session drives this output: the object whose
   ;; connector is programmed and whose mode a configuration may change.  NIL for a
   ;; memory or nested output, which has no connector.
   (screen :initform nil :accessor output-screen)
   ;; True for an output this compositor made of memory rather than found on a card:
   ;; ADD-VIRTUAL-OUTPUT's, so REMOVE-VIRTUAL-OUTPUT can tell one it may take away from
   ;; a connector's screen it must not, and a reload leaves it out of a physical setup.
   (virtual-p :initarg :virtual-p :initform nil :accessor output-virtual-p))
  (:documentation
   "One output of the compositor and the workspaces it shows.

NAME is the output's name in queries.  WIDTH and HEIGHT are its size in layout
coordinates, and the layout area is positioned at the output's own place in the
compositor's layout space, so a second output's windows are not at the first one's
coordinates.  WORKSPACES is the output's ordered workspace vector and SELECTION is the
workspace being shown.  DEFAULT-LAYOUT-SPEC is the output's own layout default from
CONFIGURE-OUTPUT, ahead of the session's SET-DEFAULT-LAYOUT.  FRAMEWORK is the framework
output behind it, or NIL for one only this model knows."))

;;; The owned geometry (D292).  A framework output owns the scalars whenever there is
;;; one; the slots above are only the fallback a model-only output uses.  Every reader
;;; and writer in rattoon goes through these accessors, so no caller copies a rectangle
;;; between the two records or has to know which record holds it.

(defun output-name (output)
  "OUTPUT's name: the framework output's when it has one, else the fallback."
  (let ((framework (output-framework output)))
    (if framework (cf:output-name framework) (%output-name output))))

(defun (setf output-name) (value output)
  "Set OUTPUT's name on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-name framework) value)
        (setf (%output-name output) value)))
  value)

(defun output-x (output)
  "OUTPUT's layout-space X: the framework output's when it has one, else the fallback."
  (let ((framework (output-framework output)))
    (if framework (cf:output-x framework) (%output-x output))))

(defun (setf output-x) (value output)
  "Set OUTPUT's layout-space X on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-x framework) value)
        (setf (%output-x output) value)))
  value)

(defun output-y (output)
  "OUTPUT's layout-space Y: the framework output's when it has one, else the fallback."
  (let ((framework (output-framework output)))
    (if framework (cf:output-y framework) (%output-y output))))

(defun (setf output-y) (value output)
  "Set OUTPUT's layout-space Y on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-y framework) value)
        (setf (%output-y output) value)))
  value)

(defun output-width (output)
  "OUTPUT's layout width: the framework output's when it has one, else the fallback."
  (let ((framework (output-framework output)))
    (if framework (cf:output-width framework) (%output-width output))))

(defun (setf output-width) (value output)
  "Set OUTPUT's layout width on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-width framework) value)
        (setf (%output-width output) value)))
  value)

(defun output-height (output)
  "OUTPUT's layout height: the framework output's when it has one, else the fallback."
  (let ((framework (output-framework output)))
    (if framework (cf:output-height framework) (%output-height output))))

(defun (setf output-height) (value output)
  "Set OUTPUT's layout height on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-height framework) value)
        (setf (%output-height output) value)))
  value)

(defun output-scale (output)
  "OUTPUT's device-pixels-per-layout-coordinate ratio on its owner."
  (let ((framework (output-framework output)))
    (if framework (cf:output-scale framework) (%output-scale output))))

(defun (setf output-scale) (value output)
  "Set OUTPUT's scale on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-scale framework) value)
        (setf (%output-scale output) value)))
  value)

(defun output-enabled-p (output)
  "Whether OUTPUT is drawn: the framework output's when it has one, else the fallback.

A disabled output keeps its workspaces and windows and is still part of the
layout; it merely draws no frames and takes no pointer, as the framework's
output-management seam already does (D282)."
  (let ((framework (output-framework output)))
    (if framework (cf:output-enabled-p framework) (%output-enabled output))))

(defun (setf output-enabled-p) (value output)
  "Set OUTPUT's enabled state on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-enabled-p framework) value)
        (setf (%output-enabled output) value)))
  value)

(defun output-usable-area (output)
  "OUTPUT's usable area on its owner: the framework output's when it has one."
  (let ((framework (output-framework output)))
    (if framework (cf:output-usable-area framework) (%output-usable-area output))))

(defun (setf output-usable-area) (value output)
  "Set OUTPUT's usable area on its owner and return VALUE."
  (let ((framework (output-framework output)))
    (if framework
        (setf (cf:output-usable-area framework) value)
        (setf (%output-usable-area output) value)))
  value)

(defun make-rattoon-output (&key (name "output-1") (x 0) (y 0) (width 1280) (height 800)
                                 (scale 1) (workspace-count nil) layout framework screen
                                 virtual-p)
  "An output named NAME at X, Y, WIDTH by HEIGHT, with WORKSPACE-COUNT workspaces.

X and Y place the output in the compositor's layout space and default to the origin, so
a second output beside the first is at its right-hand edge.  FRAMEWORK is the framework
output this model describes, or NIL for one only this model knows.  With no
WORKSPACE-COUNT the output starts with one empty dynamic :DESKTOP workspace, numbered 1
and named \"1\"; a positive WORKSPACE-COUNT instead makes that many persistent
:DESKTOP workspaces named \"1\" through the count, numbered 1 through the count.  Each
workspace owns its LAYOUT (master-and-stack when NIL).  A workspace's type and
persistence are per workspace: a declaration or command may make a workspace :GROUP, or
dynamic by clearing its persistence.  Returns the output."
  (when (and workspace-count
             (not (and (integerp workspace-count) (plusp workspace-count))))
    (error "WORKSPACE-COUNT must be a positive integer, not ~S" workspace-count))
  (let ((output (make-instance 'rattoon-output
                               :name name :x x :y y :width width :height height
                               :scale scale
                               :framework framework
                               :virtual-p (and virtual-p t)
                               :layout-area (list x y width height))))
    (setf (output-screen output) screen)
    (if workspace-count
        (loop for index below workspace-count
              do (output-add-workspace output
                                       :name (format nil "~D" (1+ index))
                                       :number (1+ index)
                                       :type :desktop
                                       :persistent t
                                       ;; Each workspace owns its layout object; a shared
                                       ;; object would make changing one workspace's
                                       ;; policy change every workspace.
                                       :layout layout
                                       :select (zerop index)))
        (let ((workspace (output-add-workspace
                          output
                          :name "1" :number 1 :type :desktop
                          :persistent nil
                          :layout layout
                          :select t)))
          ;; The built-in default stays marked until a declaration set replaces it;
          ;; an explicit workspace-count is a fixed inventory, not the default.
          (setf (workspace-built-in-default-p workspace) t)))
    output))

(defclass rattoon-compositor (cf:compositor)
  ((outputs :initform nil :accessor compositor-outputs)
   (focused-output :initform nil :accessor focused-output)
   ;; Monotonic time this compositor was created, so a rule's :AT-STARTUP
   ;; selector can mean the session's first sixty seconds.
   (start-time :initform nil :accessor compositor-start-time)
   ;; What a vanished output's windows were doing, keyed by output name: the group each
   ;; window was in and the group the output was showing.  A monitor that comes back gets
   ;; them again (REMEMBER-OUTPUT-WINDOWS, RESTORE-OUTPUT-WINDOWS).  It is memory, not
   ;; persistence: a client cannot outlive the session, so a restart has nothing to restore.
   (remembered-outputs :initform nil :accessor compositor-remembered-outputs)
   ;; The file the running configuration came from, and the (KEY . MODIFIERS) pairs
   ;; DEFINE-KEY installed.  The file is what a reload reads and what the watch polls;
   ;; the pairs let the next load remove exactly the keys the previous one added.
   (config-file :initform nil :accessor compositor-config-file)
   (config-bindings :initform nil :accessor compositor-config-bindings)
   ;; Bindings a previous load removed with :UNBIND that did not come from the file
   ;; itself (a built-in or runtime binding).  BEGIN-CONFIGURATION restores these before
   ;; the next file runs, so a reload that drops an :UNBIND brings the inherited chord
   ;; back instead of leaving it unbindable for the rest of the session.
   (config-unbound-bindings :initform nil :accessor compositor-config-unbound-bindings)
   ;; What the configuration asked for beyond the running state: a screen's settings.
   ;; A screen plugged in later is built from these, and BEGIN-CONFIGURATION clears them
   ;; before the next load.
   (configured-outputs :initform nil :accessor compositor-configured-outputs)
   ;; The layout specs a new workspace inherits: SET-DEFAULT-LAYOUT's and
   ;; SET-WORKSPACE-LAYOUT's.  A layout is an object on a workspace, so the spec is what
   ;; lets a workspace made after the setter run still start with the right rule.
   (default-layout-spec :initform nil :accessor compositor-default-layout-spec)
   (workspace-layout-specs :initform nil :accessor compositor-workspace-layout-specs)
  ;; The DEFINE-WORKSPACE declarations in file order: workspace identity, output, type,
  ;; persistence, layout and per-workspace tab overrides (D315, D342).  BEGIN-
  ;; CONFIGURATION clears them; a new or returning output gets them reapplied.
  (workspace-rules :initform nil :accessor compositor-workspace-rules)
   ;; The window rules the configuration added, in file order.  A rule is a plist
   ;; naming a match and a destination; ON-NEW-TOPLEVEL is what reads them.  They live on
   ;; the compositor because placement is the compositor's question, not a file's.
   (rules :initform nil :accessor compositor-rules)
   ;; The adaptive-sync state a focused-window :VRR rule overrode on an output whose
   ;; configuration names no :VRR policy, as an alist keyed by framework output.  The
   ;; override lasts only while the window has keyboard focus, so the base is what the
   ;; output returns to when the rule stops applying (D329).
   (vrr-rule-bases :initform nil :accessor compositor-vrr-rule-bases)
   ;; Window surfaces currently captured by a window share or window screenshot,
   ;; as a list of surfaces (D321).  Whole-output and region screencopy never add
   ;; to it; a future window-capture protocol marks the window it captures through
   ;; SET-WINDOW-CAST-TARGET, and :IS-CAST-TARGET reads this live.
   (cast-targets :initform nil :accessor compositor-cast-targets)
   ;; The layer rules the configuration added, in file order: a namespace
   ;; matched against the layer a layer surface is drawn in.  EFFECTIVE-LAYER reads
   ;; them, so the stacking and the usable area follow the rule as well as the client's
   ;; own request.
   (layer-rules :initform nil :accessor compositor-layer-rules)
   ;; The decoration every frame starts from, resolved from the configuration's
   ;; SET-DECORATION or the built-in plain default.  A frame's own
   ;; DECORATION is this value, or this value with a window rule's overrides applied.
   (decoration :initform +plain-decoration+ :accessor compositor-decoration)
   ;; The decoration keys SET-DECORATION named explicitly, so a later SET-COLORS can
   ;; rebuild the base over the new palette while an explicit key keeps winning (D309).
   (decoration-options :initform nil :accessor compositor-decoration-options)
   ;; The shared colour palette from SET-COLORS; NIL means the built-in defaults, which
   ;; preserve the colours rattoon drew before the setter existed (D309).
   (colours :initform nil :accessor compositor-colours)
   ;; Whether this session expects its clients to draw their own decorations, from the
   ;; SET-DECORATION's :CLIENT-SIDE.  A true answer changes what the protocol
   ;; negotiation is told and therefore which frames draw a bar (DECORATION.lisp).
   (client-side-decorations :initform nil
                            :accessor compositor-client-side-decorations)
   ;; Whether SET-DECORATION's :PREFER-NO-CSD asks every client to leave its decorations
   ;; to the compositor.  :CLIENT-SIDE wins when both are set (DECORATION.lisp).
   (prefer-no-csd :initform nil :accessor compositor-prefer-no-csd)
   ;; Whether SET-DECORATION's :OPAQUE-FULLSCREEN draws fullscreen windows over an opaque
   ;; backdrop, ignores their window-rule opacity and skips blur (D304).  NIL preserves
   ;; rattoon's previous fullscreen opacity/blur behaviour.
   (opaque-fullscreen :initform nil :accessor compositor-opaque-fullscreen)
   ;; The title-bar button under the pointer and the one held by a press, each as
   ;; (FRAME . KIND), or NIL.  The drawing reads them for :BUTTON-GLYPH :HOVER and the
   ;; hover symbol colour, and a release over the same button runs its action (D316).
   (hovered-title-bar-button :initform nil :accessor compositor-hovered-title-bar-button)
   (pressed-title-bar-button :initform nil :accessor compositor-pressed-title-bar-button)
   ;; The session blur policy from SET-BLUR: the enabled master switch and the radius
   ;; a frame draws its backdrop blur with when its decoration does not name :BLUR
   ;; (DECORATION.lisp).  NIL means the defaults: enabled, radius zero.
   (blur-settings :initform nil :accessor compositor-blur-settings)
   ;; The session's spacing, from SET-GAPS: GAPS between neighbouring frames
   ;; and MARGIN between the outer frames and the workspace area's edge, both in layout
   ;; pixels.  A layout whose spec names neither inherits these (LAYOUT-FROM-SPEC), so
   ;; the file says "8 everywhere" once instead of in every workspace.
   (gaps :initform 0 :accessor compositor-gaps)
   (margin :initform 0 :accessor compositor-margin)
   ;; The session-wide layout policy from SET-DEFAULT-LAYOUT's global keys: which kinds
   ;; of arriving window make a fullscreen window leave fullscreen, what a client's own
   ;; maximize request fills (:column inside the layout margin or :edges over the usable
   ;; area without struts or gaps), and the signed per-edge struts the layout area leaves
   ;; inside the layer-shell exclusive zones (LAYOUT.lisp, D313).
   (new-exits-fullscreen :initform nil :accessor compositor-new-exits-fullscreen)
   (client-maximize :initform :column :accessor compositor-client-maximize)
   (struts :initform nil :accessor compositor-struts)
   ;; The session's tab behaviour from SET-TABS: how an arriving window joins the anchor
   ;; frame (:NORMAL starts a new frame, :TABBED joins as a tab), where a tab goes in a
   ;; frame's stack (:END or :AFTER-ACTIVE), whether tab cycling wraps at the ends,
   ;; whether the wheel over a bar steps through its tabs, and whether a middle click on
   ;; a tab slot asks that client to close (TABS, D314).
   (default-display :initform :normal :accessor compositor-default-display)
   (new-tab-position :initform :end :accessor compositor-new-tab-position)
   (wrap-focus :initform t :accessor compositor-wrap-focus)
   (scroll-switches-tabs :initform nil :accessor compositor-scroll-switches-tabs)
   (middle-click-closes :initform nil :accessor compositor-middle-click-closes)
   ;; The session's workspace behaviour from SET-WORKSPACES (D315, D342): whether
   ;; selecting the shown workspace returns to the previous one, whether an output holding
   ;; a dynamic workspace keeps an empty workspace above the first one, whether
   ;; next/previous skip empty workspaces, and whether switching to a named workspace on
   ;; another output moves focus there or pulls the workspace to this monitor.
   (back-and-forth :initform nil :accessor compositor-back-and-forth)
   (empty-above :initform nil :accessor compositor-empty-above)
   (skip-empty :initform nil :accessor compositor-skip-empty)
   (cross-output-switch :initform :focus :accessor compositor-cross-output-switch)
   ;; What the session asked of its pointer's picture: its side in layout pixels (16 when
   ;; it says nothing) and an X cursor theme name, or NIL for the built-in shapes
   ;; (CURSOR.lisp).
   (cursor-size :initform 16 :initarg :cursor-size :accessor compositor-cursor-size)
   (cursor-theme :initform nil :initarg :cursor-theme :accessor compositor-cursor-theme)
   ;; The pointer picture this compositor is drawing, as a shape keyword: :ARROW when it
   ;; leaves the pointer to the client's image or to the scene's own arrow (CURSOR.lisp).
   (cursor-shape :initform :arrow :accessor compositor-cursor-shape)
   ;; The modifier that turns a press into a drag of a window or a boundary, as a mask,
   ;; from SET-DRAG-MODIFIER.  Super when the file says nothing,
   ;; because the built-in key map uses Alt and a pointer gesture should not share a
   ;; modifier with the keys that walk windows and groups (DRAG.lisp).
   (drag-modifier :initform input:+modifier-mod4+ :accessor compositor-drag-modifier)
   ;; The variables every program this session starts is given, from
   ;; SET-ENVIRONMENT-VARIABLES, as an alist of (NAME . VALUE).  SPAWN and the lock launcher put them in a
   ;; child's environment, so a toolkit that would rather speak X11 is told to speak
   ;; Wayland without this image's own environment being rewritten under it (SPAWN.lisp,
   ;; SET-ENVIRONMENT-VARIABLES).
   (environment :initform nil :accessor compositor-environment)
   ;; The rendered overview while it is up, or NIL: the tiles, their scene nodes and the
   ;; selection.  It exists only between OVERVIEW-SHOW and OVERVIEW-HIDE, and the keyboard
   ;; and pointer are its while it does (OVERVIEW.lisp).
   (overview :initform nil :accessor compositor-overview)
   ;; The overview's look and behaviour from SET-OVERVIEW: the preview scale cap, window
   ;; titles and close boxes (D354).  NIL means the defaults that preserve the overview
   ;; drawn before the setter existed.
   (overview-settings :initform nil :accessor compositor-overview-settings)
   ;; Motion: the session's animation settings (the master switch, the default
   ;; duration and curve, and one table per event), the animations in flight, and the
   ;; reactor timer that ticks them.  TRANSITION-GROUPS are the workspaces a workspace
   ;; transition owns -- the outgoing one whose windows and chrome stay visible and the
   ;; incoming one whose nodes are moving -- until the transition finishes; the dim node
   ;; is the scratchpad's backdrop and SHADES are dialog shades attached to windows
   ;; (ANIMATION.lisp).
   (animation-settings :initform nil :accessor compositor-animation-settings)
   (animations :initform nil :accessor compositor-animations)
   (animation-timer :initform nil :accessor compositor-animation-timer)
   (transition-groups :initform nil :accessor compositor-transition-groups)
   (scratchpad-dim :initform nil :accessor compositor-scratchpad-dim)
   (dialog-shades :initform nil :accessor compositor-dialog-shades)
   ;; The program that locks the session, as a list of words, or NIL for a compositor that
   ;; never locks (LOCK.lisp).  The launcher is the seam a test replaces with a recorder:
   ;; the real one starts a child, which a unit-test image must not do.
   (lock-command :initform nil :accessor compositor-lock-command)
   (lock-launcher :initform nil :accessor compositor-lock-launcher)
   ;; Managed Xwayland: whether the configuration asked for it, the satellite command,
   ;; the launcher seam and the running supervisor with its sockets and child
   ;; (XWAYLAND.lisp).  The DISPLAY value is kept separately because every child's
   ;; environment and the published session environment read it without reaching into
   ;; the supervisor.
   (xwayland-enabled :initform nil :accessor compositor-xwayland-enabled)
   (xwayland-command :initform nil :accessor compositor-xwayland-command)
   ;; The satellite capabilities CONFIGURE-XWAYLAND can name without changing the
   ;; bridge: xwayland-satellite always draws X11 at the outputs' physical resolution
   ;; and always claims the XSETTINGS selection, and its RandR primary follows the
   ;; focused X11 window, so only those values are accepted (D355).
   (xwayland-native-resolution :initform t
                               :accessor compositor-xwayland-native-resolution)
   (xwayland-xsettings :initform t :accessor compositor-xwayland-xsettings)
   (xwayland-primary-output :initform nil :accessor compositor-xwayland-primary-output)
   ;; Whether the session's GPU wait policy is in force.  Rattoon's GPU renderer waits
   ;; with glFinish before every scanout flip, so SET-SESSION accepts only true here;
   ;; NIL would need an explicit-sync renderer fence (D355).
   (nvidia-sync-workaround :initform t
                           :accessor compositor-nvidia-sync-workaround)
   ;; The general session policy for activation requests and parented dialogs.  A
   ;; window rule's explicit key still wins; these are the defaults when no rule speaks.
   ;; Both preserve rattoon's previous behaviour: activation requests focus the window
   ;; and dialogs only attach when a rule asks (D327, D319; D357).
   (focus-on-activate :initform t :accessor compositor-focus-on-activate)
   (attach-modal-dialogs :initform nil :accessor compositor-attach-modal-dialogs)
   ;; The optional colour a blanked screen clears to, from SET-IDLE-POLICY
   ;; :BLANK-COLOUR.  NIL follows the shared palette's :BACKGROUND so SET-COLORS
   ;; stays the one place the session's background is named (D357).
   (blank-colour :initform nil :accessor compositor-blank-colour)
   ;; Whether this session runs the threaded input/KMS path (SET-THREADS,
   ;; --threads/--no-threads, docs/threading.md).  D351 makes the VT session's
   ;; default threaded and keeps headless/nested single-threaded; the default is
   ;; kept separately so a reload that omits SET-THREADS returns to the mode's
   ;; own answer rather than always to the single-threaded path.
   (threads-default-enabled-p :initform nil
                              :accessor compositor-threads-default-enabled-p)
   (threads-enabled-p :initform nil :accessor compositor-threads-enabled-p)
   (xwayland-launcher :initform nil :accessor compositor-xwayland-launcher)
   (xwayland-supervisor :initform nil :accessor compositor-xwayland-supervisor)
   (xwayland-display :initform nil :accessor compositor-xwayland-display)
   ;; The running lock client, or NIL.  Kept so that a second request while the first is
   ;; starting is refused, and so that an exit is noticed exactly once.
   (lock-process :initform nil :accessor compositor-lock-process)
   ;; Whether the running client ever got the lock.  A client that locks and then unlocks
   ;; has done its job, and saying it "exited without locking" when it does would be a
   ;; lie in the log; this is the difference between that and a client that failed.
   (lock-process-locked-p :initform nil
                          :accessor compositor-lock-process-locked-p)
   ;; The scratchpads, keyed by name: the implicit default pad plus any named pads
   ;; DEFINE-SCRATCHPAD declared (D345).  Each pad holds its members and remembers the
   ;; output it is visible on; whether one member is drawing is still whether it has a
   ;; frame in that output's selected workspace.
   (scratchpad :initform (make-scratchpad-collection)
               :accessor compositor-scratchpad)
   ;; Pads waiting for the next window an empty-pad launch spawns on an output, as
   ;; (OUTPUT . PAD) entries; PLACE-NEW-WINDOW consumes one when the window arrives.
   (scratchpad-launches :initform nil :accessor compositor-scratchpad-launches)
   ;; Who the keyboard follows: :OFF (clicks only), :SLOPPY (moving onto a window focuses
   ;; it) or :ALWAYS (every motion and a settled layout refocus the window under the
   ;; pointer).  FOCUS-FOLLOWS-MOUSE is kept in step as the old boolean answer so a
   ;; caller written against it still reads true whenever the mode is not :OFF (D336).
   (focus-mode :initform :off :accessor compositor-focus-mode)
   (focus-follows-mouse :initform nil :accessor compositor-focus-follows-mouse)
   (focus-follow-delay :initform nil :accessor compositor-focus-follow-delay)
   (focus-follow-timer :initform nil :accessor compositor-focus-follow-timer)
   ;; How far, in viewport widths, a scrolling layout may scroll to reveal a hovered
   ;; window; NIL is no limit, 0.0 only fully visible windows (D336).
   (follows-mouse-max-scroll :initform nil
                             :accessor compositor-follows-mouse-max-scroll)
   ;; Hover raising: NIL keeps focus-only hovering (rattoon's previous behaviour);
   ;; true raises the hovered window now or after HOVER-RAISE-DELAY-MS milliseconds,
   ;; with HOVER-RAISE-PENDING holding the window the timer is for (D336).
   (hover-raises :initform nil :accessor compositor-hover-raises)
   (hover-raise-delay-ms :initform 0 :accessor compositor-hover-raise-delay-ms)
   (hover-raise-timer :initform nil :accessor compositor-hover-raise-timer)
   (hover-raise-pending :initform nil :accessor compositor-hover-raise-pending)
   ;; Whether a keyboard or workspace refocus raises its window; NIL keeps the old
   ;; focus-without-raising behaviour outside clicks and hover (D336).
   (refocus-raises :initform nil :accessor compositor-refocus-raises)
   ;; Cursor warping policy from SET-CURSOR: move the pointer to a window focused from
   ;; the keyboard or to a new window that takes focus as it opens (D336).
   (cursor-follows-focus :initform nil :accessor compositor-cursor-follows-focus)
   (cursor-warp-on-open :initform nil :accessor compositor-cursor-warp-on-open)
   ;; Session input policy from SET-INPUT (D337): primary-selection paste, whether a
   ;; client may ask to move itself, what the other button does during a move drag,
   ;; what a second Mod+right click does, modifier-free tiled edge resizing and drag
   ;; edge scrolling.
   (middle-click-paste :initform t :accessor compositor-middle-click-paste)
   (client-window-drag :initform t :accessor compositor-client-window-drag)
   (window-drag-toggle :initform :none :accessor compositor-window-drag-toggle)
   (mod-right-double-click :initform :none
                           :accessor compositor-mod-right-double-click)
   (tiled-edge-resize :initform nil :accessor compositor-tiled-edge-resize)
   (drag-edge-scroll :initform '(:enabled nil :trigger-zone 30 :delay-ms 100
                                 :max-speed 1500.0d0)
                     :accessor compositor-drag-edge-scroll)
   (drag-edge-scroll-timer :initform nil
                           :accessor compositor-drag-edge-scroll-timer)
   (drag-edge-scroll-state :initform nil
                           :accessor compositor-drag-edge-scroll-state)
   ;; Pointer buttons whose press a policy consumed without a grab, so their release
   ;; must be swallowed too (title-bar/tab clicks already have their own state).
   (swallowed-pointer-buttons :initform nil
                              :accessor compositor-swallowed-pointer-buttons)
   ;; The last Mod+right click and tiled-edge click, as (TIME X Y WINDOW FRAME...)
   ;; for the double-click actions in DRAG.lisp (D337).
   (last-mod-right-click :initform nil :accessor compositor-last-mod-right-click)
   (last-tiled-edge-click :initform nil :accessor compositor-last-tiled-edge-click)
   ;; The drop target a window-drag toggle selected for the drag in flight, and the
   ;; buttons a policy consumed without a grab so their releases are swallowed too.
   (drag-toggle-target :initform nil :accessor compositor-drag-toggle-target)
   (drag-toggle-buttons :initform nil :accessor compositor-drag-toggle-buttons)
   ;; A claimed touchpad swipe in flight: (:fingers N :dx DX :dy DY) while a
   ;; three- or four-finger swipe with a configured action is being accumulated, or
   ;; NIL when the next gesture belongs to the client (GESTURES.lisp, D335).
   (gesture-swipe :initform nil :accessor compositor-gesture-swipe)
   ;; Hot corners: the normalised corner plist from SET-HOT-CORNERS, the pending
   ;; dwell timer, the corner it is for and the corner that already fired during the
   ;; current dwell, so staying in one corner runs its action once (D335).
   (hot-corners :initform nil :accessor compositor-hot-corners)
   (hot-corner-timer :initform nil :accessor compositor-hot-corner-timer)
   (hot-corner-pending :initform nil :accessor compositor-hot-corner-pending)
   (hot-corner-fired :initform nil :accessor compositor-hot-corner-fired)
   ;; When the last scroll command ran and how long one gesture lasts.  A scroll binding
   ;; is fired once per gesture rather than once per axis event, because a touchpad sends
   ;; a stream of them for one flick (POINTER.lisp).
   (scroll-binding-until :initform 0d0 :accessor compositor-scroll-binding-until)
   (scroll-binding-interval :initform 0.15d0
                            :accessor compositor-scroll-binding-interval)
   ;; The configuration watcher: the write date the last look saw, and the timer that
   ;; looks.  Both NIL for a session with no configuration file.
   (config-watch-date :initform nil :accessor compositor-config-watch-date)
   (config-watch-timer :initform nil :accessor compositor-config-watch-timer)
   ;; The logind subscription: sleep and lock signals from the session manager, or NIL
   ;; when this session has no system bus or no logind session (LOGIND.lisp).
   (logind-monitor :initform nil :accessor compositor-logind-monitor)
   ;; The commands SET-EVENTS configures for logind's laptop lid state, as word lists
   ;; or NIL to run nothing (LOGIND.lisp, D359).
   (lid-close-command :initform nil :accessor compositor-lid-close-command)
   (lid-open-command :initform nil :accessor compositor-lid-open-command)
   ;; The security-context grant rules ADD-SECURITY-RULE declared, in file order.
   ;; CF:SECURITY-CONTEXT-ALLOWED-GLOBAL-P consults them on top of the framework's
   ;; baseline restricted set (SECURITY.lisp, D359).
   (security-rules :initform nil :accessor compositor-security-rules))
  (:documentation
   "A compositor core whose placement policy is outputs, workspaces and frames.

OUTPUTS is the list of RATTOON-OUTPUT objects, and FOCUSED-OUTPUT is the one that has
the keyboard.  The framework's compositor core is one output; the model here separates
output, workspace and frame so that a second output is another object, not a rewrite."))

;;; Scratchpad collection queries and the docstrings the exported structure accessors
;;; carry (a DEFSTRUCT has no per-slot documentation).

(defun sync-blank-background (compositor)
  "Put COMPOSITOR's blank background in step with its configured colour or palette.

An explicit SET-IDLE-POLICY :BLANK-COLOUR wins; otherwise the shared palette's
:BACKGROUND is the blank, so SET-COLORS keeps owning the session background and a
reload that omits the idle colour returns to it (D357)."
  (setf (cf:compositor-blank-background compositor)
        (or (compositor-blank-colour compositor)
            (colour-palette-background (colour-palette-of compositor))))
  compositor)

(defun scratchpad-named (name &optional (compositor *compositor*) (errorp t))
  "The scratchpad called NAME in COMPOSITOR, or NIL when there is none.

NAME is a string or symbol; NIL means the implicit \"default\" pad.  When ERRORP is
true an unknown name is refused with the configured names."
  (let* ((key (scratchpad-name-key name))
         (table (and compositor (compositor-scratchpad compositor)))
         (pad (and key table (gethash key table))))
    (or pad
        (if errorp
            (error "no scratchpad named ~S; configured scratchpads are ~{~A~^, ~}"
                   (or key name)
                   (sort (loop for candidate being the hash-keys of table collect candidate)
                         #'string<))
            nil))))

(defun scratchpad-windows (pad)
  "The member windows of scratchpad PAD, newest first."
  (mapcar #'scratchpad-member-window (scratchpad-members pad)))

(defun scratchpad-pad-of-window (window &optional (compositor *compositor*))
  "The scratchpad PAD holding WINDOW, or NIL when WINDOW is on no pad."
  (when (and window compositor)
    (block found
      (maphash (lambda (name pad)
                 (declare (ignore name))
                 (when (find window (scratchpad-members pad)
                             :key #'scratchpad-member-window :test #'eq)
                   (return-from found pad)))
               (compositor-scratchpad compositor))
      nil)))

(setf (documentation 'scratchpad-name 'function)
      "The scratchpad's name string."
      (documentation 'scratchpad-spawn-when-empty 'function)
      "The command words run when the pad is opened empty, or NIL."
      (documentation 'scratchpad-hide-when-empty 'function)
      "True when losing the pad's last window hides the pad."
      (documentation 'scratchpad-proportional-size 'function)
      "True when a member keeps its width and height as proportions of the usable area."
      (documentation 'scratchpad-modal 'function)
      "True when a visible pad owns its output and draws the backdrop."
      (documentation 'scratchpad-sticky 'function)
      "True when the pad stays visible across workspace switches on its output."
      (documentation 'scratchpad-visible-output 'function)
      "The output showing the pad, or NIL when the pad is hidden.")

(defun initialize-rattoon (compositor &key width height (workspace-count nil)
                                          (name "output-1"))
  "Give COMPOSITOR its output, workspaces, bindings and remembered state.

COMPOSITOR is a RATTOON-COMPOSITOR made by the framework, either directly or by a
backend such as the nested one, which creates the compositor itself.  WIDTH, HEIGHT and
WORKSPACE-COUNT have the same meaning as in MAKE-RATTOON, and NAME is what the output is
called -- a backend that knows the connector it programmed passes it, because that is
the name a configuration uses.  With no WORKSPACE-COUNT each output starts with one
empty dynamic workspace.  Makes COMPOSITOR *COMPOSITOR* and returns it."
  (let ((outputs (loop for framework in (cf:compositor-outputs compositor)
                       for index from 0
                       collect (make-rattoon-output
                                :name (if (zerop index)
                                          name
                                          (cf:output-name framework))
                                :x (cf:output-x framework)
                                :y (cf:output-y framework)
                                :width (cf:output-width framework)
                                :height (cf:output-height framework)
                                :scale (cf:output-scale framework)
                                :workspace-count workspace-count
                                :framework framework))))
    (setf (compositor-outputs compositor)
          (or outputs
              ;; A compositor made without a framework output -- a test that only
              ;; exercises the model -- still gets the one output it asked for.
              (list (make-rattoon-output :name name :width width :height height
                                         :workspace-count workspace-count)))
          (focused-output compositor) (first (compositor-outputs compositor)))
    (unless (compositor-start-time compositor)
      (setf (compositor-start-time compositor) (ffi:monotonic-seconds)))
    (install-keybindings compositor)
    (sync-blur-capabilities compositor)
    (setf *compositor* compositor)))

(defun make-rattoon (&key (width 1280) (height 800) (scale 1) (workspace-count nil)
                          (output-name "output-1")
                          (target t)
                          (background #xFF000000)
                          (display-name "rattoon-1")
                          (runtime-dir (uiop:getenv "XDG_RUNTIME_DIR"))
                          (renderer nil)
                          (scanout-formats nil)
                          (scanout-device nil)
                          (main-device nil))
  "A rattoon compositor with one output and WORKSPACE-COUNT groups.

WIDTH and HEIGHT are the output's size in layout coordinates and default to 1280 by
800.  SCALE is device pixels per layout coordinate.  BACKGROUND is the premultiplied
0xAARRGGBB colour the screen is cleared to.  DISPLAY-NAME defaults to \"rattoon-1\"
rather than wayland-0, because a compositor is commonly started inside another
session whose socket already owns wayland-0; RUNTIME-DIR defaults to
$XDG_RUNTIME_DIR, and RENDERER defaults to the reference renderer.  With no
WORKSPACE-COUNT the output starts with one empty dynamic :DESKTOP workspace; a positive
count starts with that many persistent :DESKTOP workspaces.

SCANOUT-FORMATS, SCANOUT-DEVICE and MAIN-DEVICE describe the primary plane and the
GPU when a session has them; a session that renders into memory passes none of them.
TARGET is the primary output's target: T makes a renderer-allocated memory target,
NIL leaves it for a backend frame hook (the VT path passes NIL), and a render target is
used as given.

Installs the default keybindings and makes the new compositor *COMPOSITOR*.  Returns
the compositor."
  (initialize-rattoon
   (cf:make-compositor
    :width width :height height :scale scale
    :target target
    :output-name output-name
    :background background
    :display-name display-name
    :runtime-dir (or runtime-dir (uiop:getenv "XDG_RUNTIME_DIR"))
    :renderer renderer
    :scanout-formats scanout-formats
    :scanout-device scanout-device
    :main-device main-device
    :compositor-class 'rattoon-compositor)
   :width width :height height :workspace-count workspace-count
   :name output-name))

;;; ---------------------------------------------------------------------------
;;; Queries
;;; ---------------------------------------------------------------------------

(defun surface-toplevel (surface)
  "SURFACE's xdg_toplevel role, or NIL when it is not a toplevel."
  (let* ((shell (and surface (srv:surface-shell-surface surface)))
         (role (and shell (srv:xdg-surface-role shell))))
    (and (typep role 'srv:xdg-toplevel) role)))

(defun surface-app-id (surface)
  "The application id SURFACE's client set, or NIL.

This is what a client says it is -- \"firefox\", \"org.gnome.Nautilus\" -- and it is
what a window rule is usually written against.  A client that sets none answers NIL,
which matches no rule, rather than the empty string, which would look like a name."
  (let ((toplevel (surface-toplevel surface))
        (app-id (and (surface-toplevel surface)
                     (srv:xdg-toplevel-app-id (surface-toplevel surface)))))
    (and toplevel (stringp app-id) (plusp (length app-id)) app-id)))

(defun surface-title (surface)
  "The title SURFACE's client set, or NIL.

Unlike CF:WINDOW-TITLE this answers only what the client called itself, because a rule
that matches a title must not accidentally match the app id the framework falls back
to when a window has no title."
  (let ((toplevel (surface-toplevel surface))
        (title (and (surface-toplevel surface)
                    (srv:xdg-toplevel-title (surface-toplevel surface)))))
    (and toplevel (stringp title) (plusp (length title)) title)))

(defparameter *at-startup-seconds* 60
  "How long a session counts as starting up for a rule's :AT-STARTUP selector.")

(defun startup-period-p (compositor)
  "True while COMPOSITOR is inside its first *AT-STARTUP-SECONDS* seconds."
  (let ((start (and compositor (compositor-start-time compositor))))
    (and start (< (- (ffi:monotonic-seconds) start) *at-startup-seconds*))))

(defun surface-xdg-tag (surface)
  "The xdg_toplevel_tag_v1 tag SURFACE's client set, or NIL."
  (let ((toplevel (surface-toplevel surface)))
    (and toplevel (srv:xdg-toplevel-tag toplevel))))

(defun surface-parent-window (surface)
  "SURFACE's parent toplevel's wl_surface, or NIL when it has no parent toplevel."
  (let* ((toplevel (surface-toplevel surface))
         (parent (and toplevel (srv:xdg-toplevel-parent toplevel)))
         (parent-shell (and parent (srv:xdg-toplevel-shell-surface parent))))
    (and parent-shell (srv:xdg-surface-surface parent-shell))))

(defun window-attaches-to-parent-p (surface rule compositor)
  "Whether SURFACE attaches to its parent toplevel using RULE and COMPOSITOR's policy.

A rule that explicitly names :ATTACH-TO-PARENT answers for a child, so NIL opts out
even when the session asks for attachment.  With no explicit rule key, the session's
:ATTACH-MODAL-DIALOGS decides for a parented toplevel; a window with no parent never
attaches.  Rattoon has no xdg-dialog modal hint, so a parented toplevel is what counts
as a dialog here (D319, D321, D357)."
  (let ((parent (and surface (surface-parent-window surface))))
    (and parent
         (if (and rule (option-present-p rule :attach-to-parent))
             (and (getf rule :attach-to-parent) t)
             (and (compositor-attach-modal-dialogs compositor) t)))))

(defun cast-target-window-p (window &optional (compositor *compositor*))
  "True when WINDOW is currently a cast target in COMPOSITOR.

A window is a cast target while a window share or window screenshot captures it; a
whole-output or region screencopy never marks one (D321).  This is the state the
:IS-CAST-TARGET selector reads live; no protocol in rattoon reports window captures
yet, so a future capture subsystem marks its frames through SET-WINDOW-CAST-TARGET."
  (and window compositor
       (member window (compositor-cast-targets compositor) :test #'eq)
       t))

(defun set-window-cast-target (window active &optional (compositor *compositor*))
  "Mark WINDOW as a cast target while ACTIVE, and return WINDOW.

Adding or removing the mark re-settles COMPOSITOR so a rule whose :IS-CAST-TARGET
selector changed re-resolves its decoration and opacity live (D321).  A NIL window
or compositor changes nothing."
  (when (and window compositor)
    (let* ((targets (compositor-cast-targets compositor))
           (was (member window targets :test #'eq))
           (now (and active t)))
      (cond
        ((and now (not was))
         (setf (compositor-cast-targets compositor) (cons window targets))
         (apply-layout compositor))
        ((and (not now) was)
         (setf (compositor-cast-targets compositor)
               (remove window targets :test #'eq))
         (apply-layout compositor))))
    window))

(defun rule-match-selectors (rule)
  "RULE's selector plist, combining top-level :APP-ID/:TITLE with :MATCH."
  (append (when (option-present-p rule :app-id)
            (list :app-id (getf rule :app-id)))
          (when (option-present-p rule :title)
            (list :title (getf rule :title)))
          (copy-list (getf rule :match))))

(defun matcher-matches-p (matcher actual &key (case-insensitive nil))
  "True when string ACTUAL matches MATCHER.

A string is an exact comparison, a `(:regex PATTERN ...)` form is a regular
expression, and a list is an array of matchers of which any one may match.  An
empty array places no constraint.  CASE-INSENSITIVE applies to plain strings; a
regex carries its own :CASE-INSENSITIVE option."
  (cond
    ((null matcher) t)
    ((stringp matcher)
     (and (stringp actual)
          (if case-insensitive (string-equal matcher actual) (string= matcher actual))))
    ((regex-form-p matcher)
     (and (stringp actual)
          (regex-matches-p (second matcher) actual
                           :case-insensitive (getf (cddr matcher) :case-insensitive))))
    ((config-proper-list-p matcher)
     (some (lambda (entry) (matcher-matches-p entry actual
                                              :case-insensitive case-insensitive))
           matcher))
    (t nil)))

(defun rule-keyword-list-matches-p (wanted actual)
  "True when WANTED, a keyword or list of keywords, contains ACTUAL."
  (cond ((null wanted) t)
        ((listp wanted) (member actual wanted :test #'eq))
        (t (eq wanted actual))))

(defun window-membership-context (surface compositor)
  "The WORKSPACE, GROUP alias, FRAME and OUTPUT SURFACE belongs to in COMPOSITOR."
  (multiple-value-bind (workspace frame) (window-context surface compositor)
    (if workspace
        (list :workspace workspace
              :group workspace
              :frame frame
              :output (or (workspace-output workspace) (focused-output compositor)))
        (let* ((framework-output (and surface (cf:surface-output surface)))
               (output (or (and framework-output
                                (model-output-for compositor framework-output))
                           (focused-output compositor)))
               (workspace (and output (output-selection output))))
          (list :workspace workspace :group workspace :frame nil
                :output output)))))

(defun preview-rule-destination (surface rule compositor)
  "The context RULE's placement keys would give SURFACE when it opens.

This is a preview for matching :OUTPUT, :WORKSPACE and :LAYOUT as Umbriel
documents (a placement rule is matched against where the window lands), without
creating a declared workspace or moving anything."
  (let* ((parent (and (window-attaches-to-parent-p surface rule compositor)
                      (surface-parent-window surface))))
    (if parent
        (let ((parent-context (window-membership-context parent compositor)))
          (if (getf parent-context :group)
              parent-context
              (preview-placement-context surface rule compositor)))
        (preview-placement-context surface rule compositor))))

(defun preview-placement-context (surface rule compositor)
  "The placement keys' destination context for SURFACE in COMPOSITOR.

The :ATTACH-TO-PARENT case is handled by PREVIEW-RULE-DESTINATION before this
helper runs; here only the rule's output and workspace keys decide."
  (let* ((framework-output (and surface (cf:surface-output surface)))
         (default-output (or (and framework-output
                                  (model-output-for compositor framework-output))
                             (focused-output compositor)))
         (wanted-output (and rule (getf rule :output)
                               (output-named (getf rule :output) compositor)))
         (output (or wanted-output default-output))
         (named (and rule (option-present-p rule :workspace)
                    (getf rule :workspace)))
         (workspace (or (and output named
                             (workspace-designator named compositor output
                                                   :errorp nil))
                        (and output (output-selection output)))))
    (list :output output :workspace workspace :group workspace :frame nil)))

(defun rule-live-state-p (key surface compositor context)
  "The live truth of state selector KEY for SURFACE in COMPOSITOR."
  (let ((group (getf context :group))
        (frame (getf context :frame)))
    (case key
      (:is-dialog (not (null (surface-parent-window surface))))
      (:at-startup (startup-period-p compositor))
      (:is-focused
       (eq surface (first (cf:compositor-focus-stack compositor))))
      (:is-floating
       (and group frame (workspace-floating-frame-p group frame)))
      (:is-fullscreen
       (and frame (frame-fullscreen-p frame)))
      (:is-maximized
       (and frame (frame-maximized-p frame)))
      (:is-maximized-to-edges
       (and frame (frame-maximized-p frame) (frame-maximize-to-edges-p frame)))
      (:is-pinned
       (and group frame (frame-pinned-p frame)))
      (:is-cast-target (cast-target-window-p surface compositor))
      (:is-scratchpad (scratchpad-window-p surface compositor))
      (:is-alone
       (and group frame
            (not (workspace-floating-frame-p group frame))
            (let ((layout (workspace-effective-layout group)))
              (if (typep layout 'scrolling)
                  (= 1 (length (scrolling-columns (workspace-frames group))))
                  (= 1 (loop for candidate in (container-frames (workspace-frames group))
                             sum (length (frame-stack candidate))))))))
      (:is-only-window
       ;; A pinned or scratchpad window is chrome over the workspace rather than a
       ;; window counted for "only window on its workspace" (D321).
       (and group
            (not (scratchpad-window-p surface compositor))
            (not (and frame (frame-pinned-p frame)))
            (= 1 (length
                  (remove-if
                   (lambda (window)
                     (or (scratchpad-window-p window compositor)
                         (let ((candidate-frame (workspace-frame-of group window)))
                           (and candidate-frame (frame-pinned-p candidate-frame)))))
                   (workspace-windows group))))))
      (otherwise nil))))

(defun rule-selector-matches-p (key wanted surface compositor context)
  "True when selector KEY with WANTED matches SURFACE in CONTEXT."
  (case key
    (:app-id
     (matcher-matches-p wanted (surface-app-id surface) :case-insensitive t))
    (:title
     (matcher-matches-p wanted (surface-title surface) :case-insensitive t))
    (:xdg-tag
     (matcher-matches-p wanted (surface-xdg-tag surface)))
    (:output
     (let* ((output (getf context :output))
            (framework (and output (output-framework output))))
       (or (matcher-matches-p wanted (and output (output-name output))
                              :case-insensitive t)
           (and framework
                (matcher-matches-p wanted (cf:output-description framework)
                                   :case-insensitive t)))))
    (:workspace
     (let ((workspace (getf context :workspace)))
       (cond
         ((null wanted) t)
         ((null workspace) nil)
         (t
          (some (lambda (entry)
                  (cond
                    ((stringp entry)
                     (string= entry (workspace-name workspace)))
                    ((integerp entry)
                     (= entry (workspace-number workspace)))
                    (t nil)))
                wanted)))))
    (:layout
     (let* ((group (getf context :group))
            (layout (and group (workspace-effective-layout group))))
       (if (null wanted)
           t
           (if layout
               (rule-keyword-list-matches-p wanted (layout-name layout))
               nil))))
    (:content-type
     (let ((actual (and (typep surface 'srv:surface)
                        (srv:surface-content-type surface))))
       (cond ((null wanted) t)
             (t (member (or actual :none) wanted :test #'eq)))))
    ((:is-dialog :at-startup :is-focused :is-floating :is-fullscreen
      :is-maximized :is-maximized-to-edges :is-pinned :is-scratchpad :is-alone
      :is-only-window :is-cast-target)
     (eq (and wanted t)
         (and (rule-live-state-p key surface compositor context) t)))
    (otherwise nil)))

(defun rule-matches-p (rule surface &key compositor (context nil))
  "True when RULE names SURFACE.

A rule matches on the selectors it gives: :APP-ID and :TITLE top-level or in its
:MATCH plist.  A selector omitted puts no constraint; a rule with no selector
matches nothing, preserving rattoon's not-capture-everything default."
  (let ((selectors (rule-match-selectors rule)))
    (and selectors
         (loop for (key value) on selectors by #'cddr
               always (rule-selector-matches-p key value surface
                                               (or compositor *compositor*)
                                               (or context
                                                   (window-membership-context
                                                    surface (or compositor *compositor*))))))))

(defun matching-rule (surface &optional (compositor *compositor*) (opening nil))
  "The first rule COMPOSITOR declares that names SURFACE, or NIL.

Rules are tried in the order the file wrote them, so the first match is the answer and
a later rule never overrides an earlier one; a specific rule belongs above a general
one.  OPENING is true for a window being placed, so :OUTPUT, :WORKSPACE and :LAYOUT
selectors see the destination its placement keys would give it."
  (and compositor
       (find-if (lambda (rule)
                  (rule-matches-p rule surface
                                  :compositor compositor
                                  :context (if opening
                                               (preview-rule-destination surface rule compositor)
                                               (window-membership-context surface compositor))))
                (compositor-rules compositor))))

(defun decoration-for-window (window &optional (compositor *compositor*))
  "The decoration WINDOW's frame draws with in COMPOSITOR.

The compositor's decoration is the base -- what SET-DECORATION
section says -- and the first window rule that names WINDOW may replace any of its keys.
A rule's top-level appearance keys are applied after its :DECORATION plist: :BLUR NIL
sets the frame radius to zero, :BLUR T clears any inherited explicit radius so
SET-BLUR's radius applies unless this rule names :DECORATION :BLUR, :BLUR-OPTIMIZED
overrides the renderer path and :DIM-BEHIND sets the darkening behind the frame (D320).
A frame holds one decoration, so a tab group draws with the decoration of the tab it is
showing: a frame resolves this again whenever it draws, which is when the shown tab can
have changed.  Returns a DECORATION."
  (let* ((base (or (and compositor (compositor-decoration compositor))
                   +plain-decoration+))
         (rule (and compositor window (matching-rule window compositor)))
         (overrides (and rule (getf rule :decoration)))
         (decoration (if overrides
                         (decoration-over base overrides)
                         base)))
    (when rule
      (when (option-present-p rule :blur)
        (if (getf rule :blur)
            (unless (and overrides (option-present-p overrides :blur))
              (setf decoration (decoration-over decoration (list :blur nil))))
            (setf decoration (decoration-over decoration (list :blur 0)))))
      (when (option-present-p rule :blur-optimized)
        (setf decoration
              (decoration-over decoration
                               (list :blur-optimized (getf rule :blur-optimized)))))
      (when (option-present-p rule :blur-ignore-alpha)
        (setf decoration
              (decoration-over decoration
                               (list :blur-ignore-alpha
                                     (getf rule :blur-ignore-alpha)))))
      (when (option-present-p rule :dim-behind)
        (setf decoration
              (decoration-over decoration
                               (list :dim-behind (getf rule :dim-behind))))))
    decoration))

(defun surface-rule-window (surface)
  "The window a window rule matches for SURFACE, or NIL when it has none.

A toplevel surface is its own window; a popup resolves to the toplevel it belongs to,
so a rule's :BLUR-CLIENT-REQUESTS and :BLUR-POPUPS reach the menu with its window
(D320).  A layer popup or a roleless surface answers NIL."
  (let* ((shell (and surface (srv:surface-shell-surface surface)))
         (role (and shell (srv:xdg-surface-role shell))))
    (cond
      ((typep role 'srv:xdg-toplevel) surface)
      ((typep role 'srv:xdg-popup)
       (let* ((toplevel (srv:xdg-popup-toplevel role))
              (toplevel-shell (and toplevel
                                   (srv:xdg-toplevel-shell-surface toplevel))))
         (and toplevel-shell (srv:xdg-surface-surface toplevel-shell))))
      (t nil))))

(defun rule-window-for-surface (surface)
  "The toplevel window a rule matches for SURFACE, walking subsurfaces and popups.

A toplevel is its own window; a subsurface resolves through its parent chain and a
popup to the toplevel it belongs to, so a focused popup or subsurface follows the
same rule as the window it belongs to (D320, D328).  A layer popup or a roleless
surface answers NIL."
  (loop with current = surface
        while current
        do (let ((window (surface-rule-window current)))
             (when window (return window)))
           (let* ((subsurface (srv:surface-subsurface current))
                  (parent (and subsurface
                               (srv:subsurface-parent subsurface))))
             (setf current parent))))

(defun window-blur-options (compositor window &key rule)
  "COMPOSITOR's blur renderer controls with WINDOW's rule override, if any.

RULE, when supplied, is WINDOW's matching rule; otherwise it is looked up.  A rule's
:BLUR-OPTIMIZED override is forwarded in the :OPTIMIZED entry (D320); the renderer
currently takes the live path for either value, as SET-BLUR's own :OPTIMIZED does."
  (let* ((options (blur-render-options compositor))
         (rule (if rule rule (and window (matching-rule window compositor)))))
    (if (and rule (option-present-p rule :blur-optimized))
        (let ((copy (copy-list options)))
          (setf (getf copy :optimized) (getf rule :blur-optimized))
          copy)
        options)))

(defun window-client-blur-requests (compositor rule)
  "Whether client blur requests are honored for RULE's window in COMPOSITOR.

A rule's :BLUR-CLIENT-REQUESTS overrides the session :CLIENT-REQUESTS policy; an
absent key inherits the session value (D320)."
  (let ((settings (blur-settings-of compositor)))
    (if (and rule (option-present-p rule :blur-client-requests))
        (getf rule :blur-client-requests)
        (if settings (blur-settings-client-requests settings) t))))

(defun blur-client-capabilities (compositor)
  "The ext_background_effect capability bits COMPOSITOR's policy advertises.

The blur capability is offered while the master switch is on and either the session
:CLIENT-REQUESTS policy or some window rule's :BLUR-CLIENT-REQUESTS allows client
regions (D317, D320)."
  (let ((settings (blur-settings-of compositor)))
    (if (and settings
             (blur-settings-enabled settings)
             (or (blur-settings-client-requests settings)
                 (and (typep compositor 'rattoon-compositor)
                      (some (lambda (rule)
                              (and (option-present-p rule :blur-client-requests)
                                   (getf rule :blur-client-requests)))
                            (compositor-rules compositor)))))
        srv:+background-effect-capability-blur+
        0)))

(defun sync-blur-capabilities (compositor)
  "Tell COMPOSITOR's display whether client-requested blur is currently allowed."
  (when (and compositor (typep compositor 'cf:compositor))
    (let ((display (cf:compositor-display compositor)))
      (when display
        (srv:set-background-effect-capabilities display
                                                 (blur-client-capabilities compositor)))))
  compositor)

(defun window-blur-alpha-threshold (rule)
  "The alpha threshold RULE sets for blur, or 0 when it names none.

A rule's :BLUR-IGNORE-ALPHA skips blur where the content is more transparent than its
value; zero leaves every blur unmasked, preserving rattoon's pre-D321 picture (D321)."
  (if (and rule (option-present-p rule :blur-ignore-alpha))
      (getf rule :blur-ignore-alpha)
      0.0d0))

(defun layer-shell-surface-p (surface)
  "SURFACE's layer-shell object when SURFACE is a layer surface, else NIL."
  (let ((shell (and surface (srv:surface-shell-surface surface))))
    (and (typep shell 'srv:zwlr-layer-surface-v1) shell)))

(defun popup-layer-surface (popup)
  "The layer surface POPUP belongs to, through nested popups, or NIL."
  (loop with current = popup
        with limit = 16
        while (and current (plusp limit))
        do (let ((layer (srv:xdg-popup-layer-parent current)))
             (when layer (return-from popup-layer-surface layer)))
           (let* ((parent (srv:xdg-popup-parent current))
                  (role (and parent (srv:xdg-surface-role parent))))
             (if (typep role 'srv:xdg-popup)
                 (setf current role)
                 (return-from popup-layer-surface nil)))
           (decf limit))
  nil)

(defun surface-rule-layer-surface (surface)
  "The layer surface a layer rule matches for SURFACE, or NIL when it has none.

A layer surface is itself; a popup resolves through its parent chain to the layer
surface that owns it, so a rule's :BLUR-POPUPS and :BLOCK-CAPTURE reach a bar's
menu; a window or roleless surface answers NIL (D322)."
  (or (layer-shell-surface-p surface)
      (let* ((shell (and surface (srv:surface-shell-surface surface)))
             (role (and shell (srv:xdg-surface-role shell))))
        (when (typep role 'srv:xdg-popup)
          (popup-layer-surface role)))))

(defun layer-blur-radius (compositor)
  "The backdrop blur radius COMPOSITOR draws a rule-blurred layer surface with.

The session master switch and SET-BLUR's radius decide it; a layer surface has no
decoration of its own, so SET-DECORATION's :BLUR frame override does not apply here
(D322)."
  (if (not (blur-enabled-p compositor))
      0
      (let ((settings (blur-settings-of compositor)))
        (max 0 (if settings (blur-settings-radius settings) 0)))))

(defun layer-blur-options (compositor rule)
  "COMPOSITOR's blur renderer controls with layer RULE's :BLUR-OPTIMIZED override."
  (let ((options (blur-render-options compositor)))
    (if (and rule (option-present-p rule :blur-optimized))
        (let ((copy (copy-list options)))
          (setf (getf copy :optimized) (getf rule :blur-optimized))
          copy)
        options)))

(defun layer-blur-alpha-threshold (rule)
  "The alpha threshold layer RULE sets for its blur, or 0 when it names none."
  (if (and rule (option-present-p rule :blur-ignore-alpha))
      (getf rule :blur-ignore-alpha)
      0.0d0))

(defun set-buffer-node-blur (node radius options threshold whole-p)
  "Write the four blur slots of buffer NODE in one place."
  (setf (scene:buffer-node-blur node) radius
        (scene:buffer-node-blur-options node) (and (plusp radius) options)
        (scene:buffer-node-blur-whole-p node) (and (plusp radius) whole-p)
        (scene:buffer-node-blur-alpha-threshold node)
        (if (plusp radius) threshold 0.0d0)))

(defun sync-layer-surface-blur (compositor surface layer-surface node)
  "Apply a layer rule's blur to SURFACE's buffer NODE.

A layer rule's :BLUR T blurs the whole surface rectangle with the session radius
and the rule's :BLUR-IGNORE-ALPHA threshold; :BLUR NIL turns blur off.  With no
:BLUR key the surface keeps the client-requested region path and the session
:CLIENT-REQUESTS policy, as it did before layer rules had blur keys.  A descendant
popup follows the same rule's :BLUR-POPUPS (D322)."
  (let* ((settings (blur-settings-of compositor))
         (enabled (and settings (blur-settings-enabled settings)))
         (direct-p (not (null (layer-shell-surface-p surface))))
         (rule (layer-rule-for-surface compositor layer-surface))
         (key (if direct-p :blur :blur-popups))
         (options (layer-blur-options compositor rule))
         (radius (layer-blur-radius compositor))
         (threshold (layer-blur-alpha-threshold rule)))
    (cond
      ((not enabled)
       (set-buffer-node-blur node 0 nil 0.0d0 nil))
      ((and rule (option-present-p rule key))
       (if (getf rule key)
           (if (plusp radius)
               (set-buffer-node-blur node radius options threshold t)
               (set-buffer-node-blur node 0 nil 0.0d0 nil))
           (set-buffer-node-blur node 0 nil 0.0d0 nil)))
      ((window-client-blur-requests compositor rule)
       (let ((client-radius (max 0 (if settings (blur-settings-radius settings) 0))))
         (set-buffer-node-blur node client-radius options 0.0d0 nil)))
      (t
       (set-buffer-node-blur node 0 nil 0.0d0 nil))))
  surface)

(defun sync-surface-rule-effect (compositor surface)
  "Apply COMPOSITOR's visual effect rules to SURFACE's scene node and return SURFACE.

A matching window rule's :WINDOW-EFFECT is stored on the buffer node as its resting
effect, so a transition's own effect wins while it runs and the rule's effect returns
afterwards.  A popup of that window takes the rule's :BACKDROP-EFFECT on its own
buffer node so the pixels behind the popup are warped before it is composited.  A
surface with no node yet is left alone (D338)."
  (let ((node (and surface (cf:surface-scene-node surface))))
    (when (typep node 'scene:buffer-node)
      (let* ((window (rule-window-for-surface surface))
             (rule (and window (matching-rule window compositor)))
             (effect (and rule (option-present-p rule :window-effect)
                          (getf rule :window-effect)))
             (own-rule-window (and surface (surface-rule-window surface)))
             (popup-p (and own-rule-window (not (eq own-rule-window surface))))
             (backdrop (and popup-p rule
                            (option-present-p rule :backdrop-effect)
                            (getf rule :backdrop-effect))))
        (setf (scene:node-rule-effect node) effect
              (scene:buffer-node-backdrop-effect node) backdrop)))
    surface))

(defun sync-all-surface-rule-effects (compositor)
  "Refresh every surface's window-rule effect state from COMPOSITOR's rules.

Called from APPLY-LAYOUT so a rule change or reload updates windows already mapped,
not only future commits (D338).  Returns COMPOSITOR."
  (when (and compositor (typep compositor 'cf:compositor))
    (dolist (surface (cf:compositor-surfaces compositor))
      (sync-surface-rule-effect compositor surface)))
  compositor)

(defun sync-surface-client-blur (compositor surface)
  "Apply COMPOSITOR's blur policy and window or layer rule to SURFACE's scene node.

The server owns the surface's committed ext_background_effect_v1 region; this puts
the session radius and renderer options on the buffer node when the master switch and
the surface's window rule allow it, and zero otherwise (D317, D320).  A popup whose
window rule sets :BLUR-POPUPS blurs its whole rectangle with the window's effective
blur radius instead, and a rule's :BLUR-CLIENT-REQUESTS overrides the session policy
for the window and its popups.  A layer surface and its descendant popups follow the
layer rule's :BLUR, :BLUR-POPUPS, :BLUR-IGNORE-ALPHA and :BLUR-OPTIMIZED keys (D322).
A surface with no node yet is left alone.  Returns SURFACE."
  (let ((node (and surface (cf:surface-scene-node surface))))
    (when (typep node 'scene:buffer-node)
      (let ((layer-surface (surface-rule-layer-surface surface)))
        (if layer-surface
            (sync-layer-surface-blur compositor surface layer-surface node)
            (let* ((settings (blur-settings-of compositor))
                   (enabled (and settings (blur-settings-enabled settings)))
                   (rule-surface (surface-rule-window surface))
                   (rule (and rule-surface (matching-rule rule-surface compositor)))
                   (popup-p (and rule-surface (not (eq rule-surface surface))))
                   (popup-blur (and popup-p rule
                                    (option-present-p rule :blur-popups)
                                    (getf rule :blur-popups)))
                   (threshold (window-blur-alpha-threshold rule))
                   (options (and rule-surface
                                 (window-blur-options compositor rule-surface :rule rule))))
              (cond
                ((not enabled)
                 (setf (scene:buffer-node-blur node) 0
                       (scene:buffer-node-blur-options node) nil
                       (scene:buffer-node-blur-whole-p node) nil
                       (scene:buffer-node-blur-alpha-threshold node) 0.0d0))
                (popup-blur
                 (let* ((decoration (decoration-for-window rule-surface compositor))
                        (radius (effective-blur-radius compositor decoration)))
                   (if (plusp radius)
                       (setf (scene:buffer-node-blur node) radius
                             (scene:buffer-node-blur-options node) options
                             (scene:buffer-node-blur-whole-p node) t
                             (scene:buffer-node-blur-alpha-threshold node) threshold)
                       (setf (scene:buffer-node-blur node) 0
                             (scene:buffer-node-blur-options node) nil
                             (scene:buffer-node-blur-whole-p node) nil
                             (scene:buffer-node-blur-alpha-threshold node) 0.0d0))))
                ((window-client-blur-requests compositor rule)
                 (let ((radius (max 0 (if settings (blur-settings-radius settings) 0))))
                   (setf (scene:buffer-node-blur node) radius
                         (scene:buffer-node-blur-options node)
                         (and (plusp radius) options)
                         (scene:buffer-node-blur-whole-p node) nil
                         (scene:buffer-node-blur-alpha-threshold node)
                         (if (plusp radius) threshold 0.0d0))))
                (t
                 (setf (scene:buffer-node-blur node) 0
                       (scene:buffer-node-blur-options node) nil
                       (scene:buffer-node-blur-whole-p node) nil
                       (scene:buffer-node-blur-alpha-threshold node) 0.0d0)))))))
    (sync-surface-rule-effect compositor surface)
    surface))

(defun sync-all-surface-client-blur (compositor)
  "Refresh every surface's client blur state from COMPOSITOR's policy and rules.

Called from APPLY-LAYOUT so a SET-BLUR change, a rule change or a reload re-evaluates
regions already committed by clients, not only future commits (D317, D320)."
  (when (and compositor (typep compositor 'cf:compositor))
    (dolist (surface (cf:compositor-surfaces compositor))
      (sync-surface-client-blur compositor surface)))
  compositor)

(defun tab-at (compositor x y &key frames slots-only)
  "The frame and client whose tab in COMPOSITOR contains X, Y; two values or NIL.

Only the Shown frames are tested, because a hidden group's bar is hidden and a press
there is a press on whatever is actually drawn.  FRAMES, when given, is the list
SHOWN-FRAMES returned for the caller's event so one press computes it once.  The tab
rectangles are the ones the bar was drawn with, so a tab cannot look one width and be
clicked at another; when frames overlap the topmost frame's tab wins (D249).
SLOTS-ONLY skips a scrolling strip's cycle buttons, so a middle click can tell a tab
slot from the button beside it.  The compositor's :WRAP-FOCUS setting reaches the cycle
button's neighbour choice."
  (let* ((frames (or frames (shown-frames compositor)))
         (record (topmost-shown-frame
                  compositor frames
                  (lambda (record)
                    (frame-tab-at (getf record :frame) x y
                                  :wrap (workspace-tab-option
                                         (getf record :group) :wrap-focus compositor)
                                  :slots-only slots-only)))))
    (when record
      (let* ((frame (getf record :frame))
             (client (frame-tab-at
                      frame x y
                      :wrap (workspace-tab-option (getf record :group)
                                                  :wrap-focus compositor)
                      :slots-only slots-only)))
        (values frame client)))))

(defun select-tab (frame client &optional (compositor *compositor*) &key (reason :command))
  "Show CLIENT's tab in FRAME, give it the keyboard and return CLIENT.

This is the operation ROTATE-FRAME performs, chosen by the tab a press landed on: the
frame shows that client, the group remembers it as focused, the client is told it is
activated, and the screen is laid out again so the bar's colours follow.  REASON is
passed to FOCUS-CHANGE: a pointer press passes :POINTER so the cursor is not warped
(D336).  Returns NIL when CLIENT is not one of FRAME's tabs."
  (let ((group (frame-workspace frame compositor)))
    (when (and group client (member client (frame-stack frame) :test #'eq))
      (focus-change group client compositor :reason reason)
      client)))

(defun rule-destination (compositor rule &key surface)
  "Where RULE sends a window: the WORKSPACE, or NIL.

A rule that names an output sends the window to that output, and a :WORKSPACE selector
resolves a name or a positive workspace number there; when no output is named the focused
output is the destination.  A name the session does not have is ignored, so a rule that
outlives a configuration change places the window where it would have gone anyway rather
than failing the launch.  A rule with :ATTACH-TO-PARENT t puts a window whose parent is
live in the parent's workspace, ignoring the placement destination keys."
  (let ((parent (and (window-attaches-to-parent-p surface rule compositor)
                    (surface-parent-window surface))))
    (if parent
        (let ((parent-workspace (window-context parent compositor)))
          (if parent-workspace
              parent-workspace
              (call-with-rule-destination compositor rule)))
        (call-with-rule-destination compositor rule))))

(defun call-with-rule-destination (compositor rule)
  "Resolve RULE's placement destination without parent attachment."
  (let* ((named-output (and rule (getf rule :output)
                            (output-named (getf rule :output) compositor)))
         (output (or named-output
                     (focused-output compositor)
                     (first (compositor-outputs compositor))))
         (named (and rule (option-present-p rule :workspace)
                    (getf rule :workspace)))
         (workspace (or (and output named
                             (workspace-designator named compositor output
                                                   :errorp nil))
                        (and output named
                             (or (stringp named) (symbolp named) (integerp named))
                             (output-create-declared-workspace-for
                              output named compositor))
                        (and output (output-selection output)))))
    workspace))

(defun size-floating-window (client size &optional (compositor *compositor*))
  "Give the floating frame holding CLIENT the SIZE, keeping its place, and return the rect.

A rule that names a size is a rule about a floating window: a tiled window's size is the
arrangement's, which is why the configuration refuses :SIZE without :FLOAT.  The frame keeps
the position the cascade gave it and takes the rule's size, clamped inside the workspace
area it occupies; a client that is not floating, or has gone, answers NIL.  Applying the layout
is what makes the next frame draw at the new size, since the rectangle is the state D156
established."
  (when (and client (live-window-p client))
    (let ((slot (window-floating-slot client compositor)))
      (when slot
        (let* ((workspace (first slot))
               (frame (second slot))
               (area (workspace-area workspace))
               (current (frame-rect frame))
               (x (or (first current) (first area)))
               (y (or (second current) (second area)))
               (rect (clamp-frame-rect (list x y (first size) (second size))
                                       (first area) (second area)
                                       (third area) (fourth area))))
          (setf (frame-rect frame) rect)
          (apply-layout compositor)
          rect))))
  nil)

(defun rule-position-rect (area width height position)
  "The (X Y) a floating frame of WIDTH and HEIGHT takes in AREA at POSITION."
  (destructuring-bind (area-x area-y area-width area-height) area
    (destructuring-bind (&key (anchor :center) (x 0) (y 0)) position
      (let* ((left area-x)
             (top area-y)
             (right (- (+ area-x area-width) width))
             (bottom (- (+ area-y area-height) height))
             (center-x (+ area-x (floor (- area-width width) 2)))
             (center-y (+ area-y (floor (- area-height height) 2))))
        (case anchor
          (:center (list (+ center-x x) (+ center-y y)))
          (:top-left (list (+ left x) (+ top y)))
          (:top-right (list (- right x) (+ top y)))
          (:bottom-left (list (+ left x) (- bottom y)))
          (:bottom-right (list (- right x) (- bottom y)))
          (:top (list (+ center-x x) (+ top y)))
          (:bottom (list (+ center-x x) (- bottom y)))
          (:left (list (+ left x) (+ center-y y)))
          (:right (list (- right x) (+ center-y y))))))))

(defun apply-floating-placement (client rule compositor)
  "Apply RULE's floating size and position to CLIENT and return true when changed.

Pixel :SIZE wins over a fractional :SIZE-FRACTION, and an omitted axis keeps the
frame's current size.  :POSITION anchors the frame in its workspace area, with the right
and bottom anchors measuring inward from those edges; without :POSITION the frame
keeps the place the cascade gave it."
  (when (and client
             (or (and (option-present-p rule :size) (getf rule :size))
                 (and (option-present-p rule :size-fraction) (getf rule :size-fraction))
                 (option-present-p rule :position)))
    (let ((slot (window-floating-slot client compositor)))
      (when slot
        (let* ((workspace (first slot))
               (frame (second slot))
               (area (workspace-area workspace))
               (area-x (first area)) (area-y (second area))
               (area-width (third area)) (area-height (fourth area))
               (current (or (frame-rect frame)
                            (list area-x area-y
                                  (max 1 area-width)
                                  (max 1 area-height))))
               (current-width (third current))
               (current-height (fourth current))
               (size (and (option-present-p rule :size) (getf rule :size)))
               (fraction (and (option-present-p rule :size-fraction)
                              (getf rule :size-fraction)))
               (width (cond
                        (size (first size))
                        ((and fraction (getf fraction :width))
                         (max 1 (round (* area-width (getf fraction :width)))))
                        (t current-width)))
               (height (cond
                         (size (second size))
                         ((and fraction (getf fraction :height))
                          (max 1 (round (* area-height (getf fraction :height)))))
                         (t current-height)))
               (position (and (option-present-p rule :position)
                              (getf rule :position)))
               (xy (if position
                       (rule-position-rect area width height position)
                       (list (first current) (second current))))
               (rect (clamp-frame-rect (list (first xy) (second xy) width height)
                                       area-x area-y area-width area-height)))
          (unless (equal rect (frame-rect frame))
            (setf (frame-rect frame) rect)
            t))))))

(defun scrolling-column-of-frame (columns frame)
  "The index of the column in COLUMNS that contains FRAME, or NIL."
  (position-if (lambda (column) (member frame column :test #'eq)) columns))

(defun scrolling-column-name-p (column name)
  "True when any frame of COLUMN carries the named scrolling column NAME."
  (some (lambda (frame)
          (and (frame-column-name frame)
               (string= name (frame-column-name frame))))
        column))

(defun scrolling-column-order-key (frame)
  "The sort key a frame's rule-given column order contributes."
  (or (frame-column-order frame) 0))

(defun apply-named-scrolling-column (client group frame rule)
  "Put CLIENT's FRAME into RULE's named scrolling column in GROUP.

Returns two values: the frame now holding CLIENT and whether the tree changed.
With :COLUMN-DISPLAY :TABBED and an existing named column, CLIENT joins that
column's first frame as a tab instead of stacking a new frame beside it."
  (let* ((name (getf rule :scrolling-column))
         (order (and (option-present-p rule :scrolling-column-order)
                     (getf rule :scrolling-column-order)))
         (columns (scrolling-columns (workspace-frames group)))
         (source-index (scrolling-column-of-frame columns frame))
         (target-index (position-if (lambda (column)
                                      (scrolling-column-name-p column name))
                                    columns)))
    (cond
      ((null source-index) (values frame nil))
      ((and target-index (not (= source-index target-index))
            (eq (getf rule :column-display) :tabbed))
       (let ((target-frame (first (nth target-index columns))))
         (frame-remove-client frame client)
         (workspace-forget-empty-frame group frame)
         (frame-add-client target-frame client)
         (setf (frame-column-name target-frame) name)
         (values target-frame t)))
      ((and target-index (= source-index target-index))
       (let ((changed nil))
         (unless (equal (frame-column-name frame) name)
           (setf (frame-column-name frame) name)
           (setf changed t))
         (when (and (option-present-p rule :scrolling-column-order)
                    (not (eql (frame-column-order frame) order)))
           (setf (frame-column-order frame) order)
           (setf changed t))
         (when changed
           (let* ((new-columns (copy-list columns))
                  (sorted (stable-sort (copy-list (nth source-index columns))
                                       #'< :key #'scrolling-column-order-key)))
             (setf (nth source-index new-columns) sorted)
             (scrolling-set-columns group new-columns))
           (values frame t))
         (values frame nil)))
      (target-index
       (let* ((new-columns (copy-list columns))
              (target (append (nth target-index columns) (list frame)))
              (remaining (remove frame (nth source-index columns) :test #'eq)))
         (setf (frame-column-name frame) name
               (frame-column-order frame) order)
         (let ((sorted (stable-sort target #'< :key #'scrolling-column-order-key)))
           (setf (nth target-index new-columns) sorted))
         (if remaining
             (setf (nth source-index new-columns) remaining)
             (setf new-columns
                   (append (subseq new-columns 0 source-index)
                           (nthcdr (1+ source-index) new-columns))))
         (scrolling-set-columns group new-columns)
         (values frame t)))
      (t
       (unless (and (equal (frame-column-name frame) name)
                    (eql (frame-column-order frame) order))
         (setf (frame-column-name frame) name
               (frame-column-order frame) order)
         (values frame t))
       (values frame nil)))))

(defun apply-scrolling-rule (client rule compositor)
  "Apply RULE's scrolling extent and column keys to CLIENT and return true when changed."
  (multiple-value-bind (group frame) (window-context client compositor)
    (when (and group frame
               (typep (workspace-effective-layout group) 'scrolling)
               (not (workspace-floating-frame-p group frame)))
      (let ((changed nil))
        (when (and (option-present-p rule :scrolling-column)
                   (getf rule :scrolling-column))
          (multiple-value-bind (new-frame moved)
              (apply-named-scrolling-column client group frame rule)
            (setf frame new-frame)
            (when moved (setf changed t))))
        (let* ((columns (scrolling-columns (workspace-frames group)))
               (column (and frame (find-if (lambda (candidate)
                                             (member frame candidate :test #'eq))
                                           columns))))
          (when column
            (when (option-present-p rule :scrolling-extent)
              (let ((extent (getf rule :scrolling-extent)))
                (unless (equal (scrolling-column-extent column) extent)
                  (setf (scrolling-column-extent column) extent)
                  (setf changed t))))
            (when (option-present-p rule :scrolling-extent-px)
              (let ((pixels (getf rule :scrolling-extent-px)))
                (unless (eql (scrolling-column-extent-pixels column) pixels)
                  (setf (scrolling-column-extent-pixels column) pixels)
                  (setf changed t))))))
        changed))))

(defun apply-maximize-rule (frame rule)
  "Apply RULE's maximize keys to FRAME and return true when the frame changed."
  (when frame
    (let ((maximize (or (and (option-present-p rule :maximize) (getf rule :maximize))
                        (and (option-present-p rule :maximize-to-edges)
                             (getf rule :maximize-to-edges)))))
      (when maximize
        (let ((edges (and (option-present-p rule :maximize-to-edges)
                          (getf rule :maximize-to-edges))))
          (unless (and (eq (frame-maximized-p frame) t)
                       (eq (eq (frame-maximize-to-edges-p frame) t) (eq edges t)))
            (setf (frame-maximized-p frame) t
                  (frame-maximize-to-edges-p frame) (and edges t))
            (dolist (client (frame-stack frame))
              (let ((toplevel (window-toplevel client)))
                (when toplevel
                  (srv:notify-foreign-toplevel-state toplevel))))
            t))))))

(defun apply-fullscreen-rule (client rule)
  "Put CLIENT in real fullscreen when RULE asks for it, and return true when it changed.

A placement rule's :FULLSCREEN selects real fullscreen even when the window's rule
also asks for :WINDOWED-FULLSCREEN, which only shapes the client's own requests
(D330)."
  (when (and (option-present-p rule :fullscreen) (getf rule :fullscreen))
    (let ((toplevel (window-toplevel client)))
      (when (and toplevel (not (client-fullscreen-p client)))
        (cf:enter-toplevel-fullscreen client toplevel nil)
        t))))

(defun apply-pinned-rule (client rule compositor)
  "Apply RULE's :PINNED key to CLIENT and return true when the state changed.

A pinned window floats in a frame of its own and draws above normal windows.  :PINNED
true floats a tiled client out of its frame and marks the frame pinned; an explicit NIL
clears the mark without unfloating it (D321)."
  (when (and client rule (option-present-p rule :pinned))
    (let ((wanted (and (getf rule :pinned) t)))
      (multiple-value-bind (group frame) (window-context client compositor)
        (when (and group frame)
          (if wanted
              (let ((pinned-frame frame))
                (when (or (not (workspace-floating-frame-p group frame))
                          (> (length (frame-stack frame)) 1))
                  (if (workspace-floating-frame-p group frame)
                      (let ((previous frame))
                        (frame-remove-client previous client)
                        (setf pinned-frame (workspace-add-floating-window group client)))
                      (setf pinned-frame (workspace-float-window group client))))
                (unless (frame-pinned-p pinned-frame)
                  (setf (frame-pinned-p pinned-frame) t)
                  t))
              (when (frame-pinned-p frame)
                (setf (frame-pinned-p frame) nil)
                t)))))))

(defun apply-rule-placement-post (client rule compositor)
  "Apply RULE's non-destination placement keys to CLIENT and return true when changed."
  (when (and rule client (live-window-p client))
    (let ((changed nil))
      (when (or (option-present-p rule :size)
                (option-present-p rule :size-fraction)
                (option-present-p rule :position))
        (when (apply-floating-placement client rule compositor)
          (setf changed t)))
      (when (apply-scrolling-rule client rule compositor)
        (setf changed t))
      (let ((frame (window-frame client compositor)))
        (when (apply-maximize-rule frame rule)
          (setf changed t)))
      (when (apply-fullscreen-rule client rule)
        (setf changed t))
      (when (apply-pinned-rule client rule compositor)
        (setf changed t))
      changed)))

(defun place-new-window (compositor surface)
  "Put SURFACE where COMPOSITOR's rules say, and return it.

With no matching rule this is the default policy: the focused output's selected workspace.
With one, the rule may name another output or workspace, a layout for that workspace, ask
for the window to float, open fullscreen or maximized, size and anchor a floating window,
join a named scrolling column, and choose focus.  The rule's layout is given to the
destination workspace, which is per-workspace state (D152), so the next window the rule
sends there is arranged the same way.  A window launched by a scratchpad's
SPAWN-WHEN-EMPTY joins that pad on the launching output unless a rule names an explicit
output or workspace destination, because an explicit placement rule still wins (D345).
Returns SURFACE."
  (let* ((rule (matching-rule surface compositor t))
         (spec (and rule (getf rule :spec)))
         (output (or (focused-output compositor) (first (compositor-outputs compositor))))
         (launch (take-pending-scratchpad-launch compositor output))
         (explicit-destination
           (and rule (or (getf rule :output)
                         (option-present-p rule :workspace)))))
    (if (and launch (not explicit-destination))
        (progn
          (add-window-to-scratchpad compositor surface launch
                                    :source-output output
                                    :source-workspace (and output (output-selection output))
                                    :focus t)
          (when (and rule (apply-rule-placement-post surface rule compositor))
            (apply-layout compositor)))
        (let ((workspace (rule-destination compositor rule :surface surface)))
          (when (and workspace spec)
            (setf (workspace-layout workspace)
                  (layout-from-spec spec :compositor compositor)
                  (workspace-layout-explicit-p workspace) t))
          (when workspace
            (let ((focus (if (and rule (option-present-p rule :focused))
                             (and (getf rule :focused) t)
                             t))
                  (display (and rule (option-present-p rule :column-display)
                                (getf rule :column-display))))
              (assign-client :client surface :workspace workspace
                             :float (and rule (or (getf rule :float)
                                                  (getf rule :pinned)))
                             :focus focus
                             :default-display display
                             :reason :open
                             :compositor compositor)
              (when (and rule (apply-rule-placement-post surface rule compositor))
                (apply-layout compositor))))))
    surface))

(defun output-current-workspace (&optional (output (focused-output *compositor*)))
  "The workspace OUTPUT is showing, or NIL."
  (and output (output-selection output)))

(defun current-workspace (&optional (compositor *compositor*))
  "The workspace COMPOSITOR's focused output is showing, or NIL."
  (let ((output (and compositor (focused-output compositor))))
    (and output (output-selection output))))

(defun workspaces (&optional (compositor *compositor*))
  "The workspaces of COMPOSITOR's focused output, in order.

COMPOSITOR defaults to *COMPOSITOR*.  Returns a list of WORKSPACE objects; a caller
that wants names maps WORKSPACE-NAME over it."
  (let ((output (and compositor (focused-output compositor))))
    (and output (coerce (output-workspaces output) 'list))))

(defun workspace-named (name &optional (compositor *compositor*))
  "The workspace of COMPOSITOR's focused output called NAME or numbered NAME, or NIL.

NAME is matched as a string or a positive number.  Returns the WORKSPACE, or NIL when
no workspace of that output has this name or number."
  (let ((output (and compositor (focused-output compositor))))
    (and output (output-workspace output name))))

(defun output-named (name &optional (compositor *compositor*))
  "COMPOSITOR's output called NAME, or NIL.

An output's name comes from the backend -- a DRM session names it after the connector it
programmed, and a memory or nested session calls it \"output-1\" -- and it is what a
configuration's (output ...) section and a rule's :OUTPUT key mean.  Compared
case-insensitively, because a connector name is a label rather than a symbol."
  (and name
       (find name (compositor-outputs compositor)
             :key #'output-name :test #'string-equal)))

(defun output-designator (output &optional (compositor *compositor*))
  "OUTPUT as a RATTOON-OUTPUT: the object itself, or its name.

NIL stays NIL, so a caller can write (and output ...) or hand it straight to a workspace
selector.  A name with no output behind it is an error that lists the outputs, because a
binding that names a monitor the session does not have has made a mistake worth hearing
about."
  (cond
    ((null output) nil)
    ((typep output 'rattoon-output) output)
    (t (let ((name (typecase output
                     (string output)
                     (symbol (string output))
                     (t (error "~S is not an output or an output name" output)))))
         (or (output-named name compositor)
             (error "no output named ~S; the outputs are ~{~A~^, ~}"
                    name (mapcar #'output-name (compositor-outputs compositor))))))))

(defun workspace-designator (workspace &optional (compositor *compositor*) output
                                       &key (errorp t))
  "WORKSPACE as a workspace object: the object itself, its name, or its number.

NIL stays NIL.  :NEXT and :PREVIOUS step from the selected workspace of OUTPUT, or the
focused output when OUTPUT is omitted.  OUTPUT, an output or its name, narrows a name
or number to that output; when it is omitted the focused output is searched, then
every output.  A selector with no workspace behind it is an error naming the
workspaces there are, unless ERRORP is NIL, which answers NIL so a rule can fall back
to the selected workspace."
  (cond
    ((null workspace) nil)
    ((typep workspace 'workspace)
     (let ((wanted (and output (output-designator output compositor))))
       (cond ((or (null wanted) (eq (workspace-output workspace) wanted))
              workspace)
             (errorp
              (error "workspace ~S is not on output ~S"
                     (workspace-name workspace) (output-name wanted)))
             (t nil))))
    ((member workspace '(:next :previous) :test #'eq)
     (let* ((wanted (or (and output (output-designator output compositor))
                        (focused-output compositor)))
            (found (and wanted
                        (switch-workspace-by wanted
                                             (if (eq workspace :next) 1 -1)
                                             compositor))))
       (or found
           (when errorp
             (error "output ~S has no workspace to step to"
                    (and wanted (output-name wanted)))))))
    ((and (integerp workspace) (not (plusp workspace)))
     (if errorp
         (error "a workspace number must be a positive integer, not ~S" workspace)
         nil))
    (t
     (let* ((wanted (and output (output-designator output compositor)))
            (found (or (and wanted (output-workspace wanted workspace))
                       (and (null wanted)
                            (or (and (focused-output compositor)
                                     (output-workspace (focused-output compositor)
                                                       workspace))
                                (loop for candidate in (compositor-outputs compositor)
                                      thereis (output-workspace candidate workspace)))))))
       (cond
         (found found)
         ((not errorp) nil)
         (t
          (error "no workspace named or numbered ~S~@[ on output ~S~]; the workspaces are ~{~A~^, ~}"
                 workspace (and wanted (output-name wanted))
                 (loop for candidate in (if wanted
                                            (list wanted)
                                            (compositor-outputs compositor))
                       append (output-workspace-names candidate)))))))))

(defun group-designator (group &optional (compositor *compositor*))
  "GROUP as a WORKSPACE: the object itself, a name, a number, or NIL.

A name or positive number is looked up in COMPOSITOR's focused workspace; NIL stays NIL
so a caller can write (or (group-designator ...) (current-workspace ...)).  A selector
with no workspace behind it is an error."
  (cond
    ((null group) nil)
    ((typep group 'workspace) group)
    (t (or (and compositor (workspace-designator group compositor))
           (error "no workspace named or numbered ~S" group)))))

(defun add-output (&key (compositor *compositor*) (name nil) (x nil) (y nil)
                        (width nil) (height nil) (scale 1) (description nil)
                        (target t) screen (restore-windows t) virtual-p
                        (workspace-count nil))
  "Give COMPOSITOR another output, with workspaces of its own; return it.

The framework output is made first -- it is the thing with a target, a scale and a
wl_output global -- and the model's RATTOON-OUTPUT is built around it, positioned at the
framework output's own place.  NAME defaults to the framework output's name, X to just
right of the last output, and WIDTH, HEIGHT and WORKSPACE-COUNT mean what they mean in
MAKE-RATTOON-OUTPUT.  DESCRIPTION is what the framework says the output is, and TARGET
is the symbol T for a target the framework makes, an existing target for a backend that
owns one, or NIL for an output whose frames a backend prepares -- which is what a card
driving several connectors needs.  The new output's usable area is announced like any
other's, so a bar that maps on it shrinks its layout and no other.

Returns the RATTOON-OUTPUT.  A session started with one output can add a second with a
single call, which is what a hotplug announcement will do.

RESTORE-WINDOWS true -- the default -- gives the output back the windows and the shown
workspace that an output of the same name had when it went away (REMEMBER-OUTPUT-WINDOWS)."
  (unless compositor
    (error "ADD-OUTPUT needs a running compositor"))
  (let* ((last (car (last (compositor-outputs compositor))))
         (state (cf:add-output-global
                 compositor
                 :name (or name (format nil "output-~D"
                                        (1+ (length (cf:compositor-outputs compositor)))))
                 :description (or description "rattoon output")
                 :target target
                 :x x
                 :y (or y 0)
                 :width (or width (and last (output-width last)))
                 :height (or height (and last (output-height last)))
                 :scale scale))
         (framework (find state (cf:compositor-outputs compositor)
                         :key #'cf:output-global :test #'eql))
         (output (make-rattoon-output
                  :name (cf:output-name framework)
                  :x (cf:output-x framework)
                  :y (cf:output-y framework)
                  :width (cf:output-width framework)
                  :height (cf:output-height framework)
                  :scale (cf:output-scale framework)
                  :workspace-count workspace-count
                  :framework framework
                  :screen screen
                  :virtual-p virtual-p)))
    (setf (compositor-outputs compositor)
          (append (compositor-outputs compositor) (list output)))
    ;; Named workspaces whose home is this output are created here, before a vanished
    ;; screen's windows are filed back, so the same-named workspace exists to receive them.
    (apply-workspace-rules-to-output compositor output)
    (output-select-lowest-workspace output)
    (let ((options (cdr (assoc (string-downcase (output-name output))
                               (compositor-configured-outputs compositor)
                               :test #'string-equal))))
      (when options
        (apply-output-settings-to compositor output options)))
    (sync-usable-area compositor)
    (apply-layout compositor)
    (when restore-windows
      (restore-output-windows compositor output))
    output))

(defun merge-workspace-into (target source)
  "Fold SOURCE workspace into TARGET workspace and return TARGET.

Used when an output disappears and a workspace of the removed output has the same name
or number as one already on the surviving output: two workspaces cannot share a name or
number on one output, so the removed workspace's clients, type, layout, tabs and
persistence are carried into the existing workspace.  Clients are moved directly rather
than through ASSIGN-CLIENT so every group membership the removed workspace held stays a
membership of TARGET too.  SOURCE's frames and chrome are discarded."
  (let ((clients (copy-list (workspace-windows source))))
    (dolist (client clients)
      (let* ((frame (workspace-frame-of source client))
             (float (and frame (workspace-floating-frame-p source frame))))
        (workspace-remove-window source client)
        (unless (workspace-frame-of target client)
          (workspace-add-window target client :focus nil :float float)))))
  (dolist (client (copy-list (workspace-minimized source)))
    (setf (workspace-minimized source)
          (remove client (workspace-minimized source) :test #'eq))
    (pushnew client (workspace-minimized target) :test #'eq))
  (setf (workspace-type target) (workspace-type source)
        (workspace-layout target) (workspace-layout source)
        (workspace-layout-explicit-p target) (workspace-layout-explicit-p source)
        (workspace-layout-state target) (workspace-layout-state source)
        (workspace-tab-options target) (workspace-tab-options source)
        (workspace-persistent-declared-p target)
        (workspace-persistent-declared-p source)
        (workspace-persistent target) (workspace-persistent source)
        (workspace-declared-output target) (or (workspace-declared-output source)
                                               (workspace-declared-output target))
        (workspace-built-in-default-p target) nil)
  (dolist (frame (append (container-frames (workspace-frames source))
                         (workspace-floating-frames source)))
    (remove-frame-decoration frame))
  (setf (workspace-output source) nil)
  target)

(defun carry-workspaces-to-output (old-workspaces target)
  "Move every workspace of a removed output onto TARGET and return the discarded ones.

A workspace whose name and number are free on TARGET moves as the same object, keeping
its clients, type, layout, name and number.  A workspace that collides with a workspace
already on TARGET is folded into that workspace by MERGE-WORKSPACE-INTO, because one
output cannot hold two workspaces of the same name or number.  The returned workspaces
are the merged source objects whose chrome has been discarded."
  (let ((discarded '()))
    (dolist (workspace old-workspaces)
      (let ((conflict (or (output-workspace target (workspace-name workspace))
                          (output-workspace target (workspace-number workspace)))))
        (if conflict
            (progn
              (merge-workspace-into conflict workspace)
              (push workspace discarded))
            (progn
              (setf (workspace-output workspace) target)
              (output-insert-workspace target workspace)))))
    (let ((selection (output-selection target)))
      (when (and (null selection) (plusp (output-workspace-count target)))
        (setf (output-selection target) (aref (output-workspaces target) 0))))
    (dolist (workspace (coerce (output-workspaces target) 'list))
      (output-show-workspace target workspace (output-selected-p target workspace)))
    (nreverse discarded)))

(defun prune-returned-declared-workspaces (compositor output)
  "Drop empty temporary copies of OUTPUT's declared workspaces from other outputs.

After a returning output has taken its windows back, a workspace another output carries
only because its declared output was away is no longer needed when it is empty and its
declared output holds a same-named workspace.  Returns the number removed."
  (let ((removed 0)
        (declared-names (output-workspace-names output)))
    (dolist (other (compositor-outputs compositor))
      (unless (eq other output)
        (dolist (workspace (coerce (output-workspaces other) 'list))
          (when (and (workspace-declared-output workspace)
                     (string-equal (workspace-declared-output workspace)
                                   (output-name output))
                     (workspace-empty-p workspace)
                     (member (workspace-name workspace) declared-names :test #'string=)
                     (> (output-workspace-count other) 1))
            (when (ignore-errors (output-remove-workspace other workspace))
              (incf removed))))))
    removed))

(defun remove-output (output &optional (compositor *compositor*))
  "Take OUTPUT off COMPOSITOR, framework output and model together; return it.

The last output is refused: a compositor always has one to draw into.  Every workspace of
OUTPUT is carried to the first remaining output together, preserving clients, types,
layouts, names and numbers; a workspace that collides with one already there is merged
into it.  What the removed output's windows were doing is remembered so a screen of the
same name that returns gets its declared workspaces and windows back."
  (unless compositor
    (error "REMOVE-OUTPUT needs a running compositor"))
  (when (= 1 (length (compositor-outputs compositor)))
    (error "REMOVE-OUTPUT refused: a compositor keeps at least one output"))
  (let* ((framework (output-framework output))
         (old-workspaces (coerce (output-workspaces output) 'list))
         (target (find-if (lambda (candidate) (not (eq candidate output)))
                          (compositor-outputs compositor))))
    ;; What the screen was doing is remembered before its workspaces move, so a
    ;; monitor that comes back is the screen it was rather than a fresh one.
    (remember-output-windows compositor output)
    (when framework
      (let ((global (cf:output-global framework)))
        (cf:remove-output-global compositor global)))
    (setf (compositor-outputs compositor)
          (remove output (compositor-outputs compositor)))
    (when (eq (focused-output compositor) output)
      (setf (focused-output compositor) (first (compositor-outputs compositor))))
    ;; A scratchpad shown on the departing output keeps its windows in the workspaces
    ;; being carried over; its visibility now belongs to the surviving output so a
    ;; toggle there sees the same pad instead of one stranded on a dead monitor (D345).
    (scratchpad-retarget-output output target compositor)
    (carry-workspaces-to-output old-workspaces target)
    (sync-usable-area compositor)
    (apply-layout compositor)
    output))

(defun next-virtual-output-name (&optional (compositor *compositor*))
  "The first free \"virtual-N\" name on COMPOSITOR, starting at 1."
  (loop for index from 1
        for name = (format nil "virtual-~D" index)
        unless (output-named name compositor)
          return name))

(defun add-virtual-output (&key (compositor (config-compositor)) name
                                width height mode scale
                                (workspace-count nil))
  "Add a virtual output to COMPOSITOR and return it.

A virtual output is an ordinary framework output rendered into memory -- the
framework output's target, a wl_output global, its own workspaces, its
own exclusive zones and cascade -- so it can be placed, targeted by rules
and captured like a physical screen, but it is not on any card and no connector
controls its mode.  NAME defaults to the first free \"virtual-N\"; WIDTH and
HEIGHT default to the last output's, or MODE may name them as \"WIDTHxHEIGHT\" or
(WIDTH HEIGHT); SCALE may be fractional.  WORKSPACE-COUNT means what it means in
MAKE-RATTOON-OUTPUT.

The call is idempotent by name so a configuration reload that repeats the same
declaration does not add a second screen: an existing virtual output is resized
or rescaled when the new options ask for it, and a name that belongs to a
physical output is an error.  Workspace declarations for the output name apply
to it, as they do to a screen plugged in later."
  (let* ((compositor (or compositor (config-compositor)))
         (name (if name
                   (config-name-string name)
                   (next-virtual-output-name compositor)))
         (existing (output-named name compositor))
         (mode-size (and mode (or (parse-size-value mode)
                                  (error "~S is not an output mode; write WIDTHxHEIGHT or (WIDTH HEIGHT)"
                                         mode))))
         (parsed-scale (and scale (or (parse-scale-value scale)
                                      (error "~S is not a scale; write a positive number such as 2, 3/2 or 1.5"
                                             scale))))
         (width (or (first mode-size) width))
         (height (or (second mode-size) height)))
    (when existing
      (unless (output-virtual-p existing)
        (error "~A is a physical output, not a virtual one" name))
      (when (or width height parsed-scale)
        (set-output-geometry existing :width width :height height :scale parsed-scale))
      (relayout-outputs compositor)
      (return-from add-virtual-output existing))
    (let ((output (add-output :compositor compositor
                              :name name
                              :width width :height height
                              :scale (or parsed-scale 1)
                              :workspace-count workspace-count
                              :target t
                              :virtual-p t
                              :restore-windows nil)))
      (restore-output-windows compositor output)
      (relayout-outputs compositor)
      output)))

(defun remove-virtual-output (name &optional (compositor *compositor*))
  "Remove the virtual output called NAME from COMPOSITOR and return it.

The last output is refused, as REMOVE-OUTPUT does, and a physical output (a
connector's screen or the compositor's own) is refused too: a cable's screen is
the connector poll's to remove.  Its windows are filed onto the first output as
any removed output's are, and an output added again under the same name later
gets them back."
  (let ((output (output-designator name compositor)))
    (unless (output-virtual-p output)
      (error "~A is not a virtual output" (output-name output)))
    (remove-output output compositor)))

;;; ---------------------------------------------------------------------------
;;; A screen that comes back
;;
;; A cable going out is not a session ending: D192 files a vanished output's windows onto
;; the first screen so nothing is lost, and this is the other half -- the mapping from a
;; group to the screen it was on is remembered and given back when a monitor with the
;; same name appears again.  It is memory and not persistence, because the clients
;; themselves do not survive a restart; a new session starts from its configuration.
;; ---------------------------------------------------------------------------

(defun output-workspace-clients (output)
  "Every client of every workspace of OUTPUT, as (CLIENT WORKSPACE-NAME)."
  (loop for workspace across (output-workspaces output)
        append (loop for client in (workspace-windows workspace)
                     collect (list client (workspace-name workspace)))))

(defun remember-output-windows (compositor output)
  "Remember what OUTPUT's windows were doing, under its name, before it goes away.

Every client of every workspace of OUTPUT is recorded with the workspace name it was in,
and the workspace the output was showing is recorded beside them.  The entry replaces an
older one of the same name, so a screen removed twice without coming back describes its
last arrangement.  Returns the entry.  Nothing is written to disk: a client cannot be
given back by a file that outlives it."
  (let ((entry
          (list :workspace (let ((workspace (output-current-workspace output)))
                             (and workspace (workspace-name workspace)))
                :clients (output-workspace-clients output))))
    (setf (compositor-remembered-outputs compositor)
          (acons (output-name output) entry
                 (remove (output-name output) (compositor-remembered-outputs compositor)
                         :key #'car :test #'string-equal)))
    entry))

(defun restore-output-windows (compositor output)
  "Give OUTPUT back the windows and the shown workspace it had before it went away.

The entry REMEMBER-OUTPUT-WINDOWS left under OUTPUT's name is used and then forgotten, so
a second call moves nothing.  The workspace the output was showing is selected first,
because that is where a window whose recorded workspace is gone lands; each remembered
window then moves to the same-named workspace, or to whatever the output is showing when
the name no longer exists.  A window that closed while the screen was away is skipped, and
a window the person filed somewhere else in the meantime is moved back: coming back is what
the recording was for.  Returns the number of windows moved."
  (let ((entry (cdr (assoc (output-name output) (compositor-remembered-outputs compositor)
                           :test #'string-equal))))
    (when entry
      (setf (compositor-remembered-outputs compositor)
            (remove (output-name output) (compositor-remembered-outputs compositor)
                    :key #'car :test #'string-equal))
      (let ((showing (output-workspace output (getf entry :workspace))))
        (when showing
          (select-workspace showing compositor))
        (let ((moved (relocate-clients
                      compositor
                      (remove-if-not (lambda (record) (live-window-p (first record)))
                                     (getf entry :clients))
                      output)))
          (prune-returned-declared-workspaces compositor output)
          moved)))))

;;; ---------------------------------------------------------------------------
;;; Placement
;;; ---------------------------------------------------------------------------

(defun live-window-p (window)
  "True when WINDOW is a surface that is still alive and mapped."
  (and window
       (not (srv:resource-destroyed-p window))
       (srv:surface-mapped-p window)))

(defun awaiting-first-frame-p (window)
  "True when WINDOW has been given a slot and has not drawn its first buffer.

A window enters the model at the commit that asks for a size, which is before the client
has committed anything (D246): for one round trip it is in a group with no pixels, and
that is not the same thing as a window that has gone.  PRUNE-WORKSPACES keeps it for that
reason, and PLACE-WINDOW's configure is what the client is about to answer.

A window that has mapped and unmapped is not awaiting anything -- it has been on the
screen, and the group must not keep a slot for it.  A destroyed surface is gone either
way, so a client that asks for a size and then exits empties its slot."
  (and window
       (typep window 'srv:surface)
       (not (srv:resource-destroyed-p window))
       (not (cf:surface-ever-mapped-p window))))

(defun show-workspace (workspace visible)
  "Show or hide the clients of WORKSPACE, one per frame.

VISIBLE true shows each frame's tab and hides the frame's other clients; NIL hides the
workspace.  Visibility is the scene node's, so a hidden workspace keeps its clients,
their state and their frame arrangement without drawing them.  When WORKSPACE belongs to
an output its selection decides whether it is shown; a workspace on its own (a test's, or
one not yet given an output) has only its nodes to change.  Neither places the frames:
the screen settle pass does that, so a caller that changes the shown workspace settles it.
Returns WORKSPACE."
  (let ((output (workspace-output workspace)))
    (if output
        (output-show-workspace output workspace visible)
        (let ((clients (and visible (workspace-visible-clients workspace))))
          (dolist (frame (append (container-frames (workspace-frames workspace))
                                 (workspace-floating-frames workspace)))
            (dolist (client (frame-stack frame))
              (let ((node (cf:surface-scene-node client)))
                (when node
                  (setf (scene:node-visible-p node)
                        (and clients (member client clients :test #'eq) t)))))))))
  workspace)

(defun scene-node (window)
  "WINDOW's scene node, tolerating a client that is gone or has none."
  (and window (cf:surface-scene-node window)))

;;; ---------------------------------------------------------------------------
;;; Filing: the one-display rule
;;; ---------------------------------------------------------------------------
;;
;; Where a window is lives in MEMBERSHIP.lisp; this section changes the memberships
;; and keeps the single-display invariant.

(defun arriving-window-kind (group client)
  "How CLIENT has arrived in GROUP for :NEW-EXITS-FULLSCREEN, or NIL when it never exits.

Returns :FLOATING for a floating frame (including a group whose layout floats), :TILED
for a tiled frame in a layout that tiles, and NIL for a tiled frame in a scrolling strip:
in a scrolling layout a tile opens as a new column beside the fullscreen one, which is
the one case Umbriel documents as never leaving fullscreen.  CLIENT must already be in
GROUP."
  (let* ((layout (workspace-effective-layout group))
         (frame (workspace-frame-of group client)))
    (cond
      ((null frame) nil)
      ((workspace-floating-frame-p group frame) :floating)
      ((typep layout 'scrolling) nil)
      (t :tiled))))

(defun maybe-exit-fullscreen-for-arrival (group client compositor)
  "Make GROUP's fullscreen window leave fullscreen for arriving CLIENT, when configured.

COMPOSITOR's :NEW-EXITS-FULLSCREEN is the list of arriving-window kinds that end a
fullscreen window on the workspace -- :TILED, :FLOATING or :ALL -- and NIL disables the
behaviour.  The fullscreen client is taken out of fullscreen through the same protocol
state and hook a client's unset_fullscreen request reaches, so the layout pass that
follows puts it back in its tile and makes both windows visible.  Returns true when a
fullscreen window was exited."
  (when (and compositor group client)
    (let ((kinds (compositor-new-exits-fullscreen compositor))
          (kind (arriving-window-kind group client)))
      (when (and kinds kind
                 (or (member :all kinds) (member kind kinds)))
        (let* ((fullscreen (workspace-fullscreen-frame group))
               (frame (workspace-frame-of group client)))
          (when (and fullscreen (not (eq fullscreen frame)))
            (let* ((shown (frame-shown-client fullscreen))
                   (toplevel (and shown (window-toplevel shown))))
              (when (and toplevel (srv:xdg-toplevel-fullscreen-p toplevel))
                (when (srv:unset-toplevel-fullscreen toplevel)
                  (srv:toplevel-fullscreen-ended shown toplevel)
                  t)))))))))

(defun attached-child-windows (parent compositor)
  "The live windows attached to PARENT in COMPOSITOR.

A child follows when its own matching rule sets :ATTACH-TO-PARENT true, or when the
rule omits the key and the session's :ATTACH-MODAL-DIALOGS is true; a rule that sets
:ATTACH-TO-PARENT nil opts out.  The parent's rule is not inherited, preserving
first-match-wins (D319, D321, D357)."
  (loop for window in (compositor-windows compositor)
        when (and (not (eq window parent))
                  (eq (surface-parent-window window) parent)
                  (window-attaches-to-parent-p
                   window (matching-rule window compositor) compositor))
          collect window))

(defun move-attached-children (parent workspace compositor)
  "Move PARENT's attached children into WORKSPACE and return how many moved.

A child that is already in the parent's workspace is left alone; a floating child keeps
its floating frame rectangle and pinned flag when it moves (D321)."
  (let ((moved 0))
    (dolist (child (attached-child-windows parent compositor))
      (when (live-window-p child)
        (multiple-value-bind (child-workspace child-frame)
            (window-context child compositor)
          (unless (eq child-workspace workspace)
            (let* ((float (and child-workspace child-frame
                               (workspace-floating-frame-p child-workspace child-frame)))
                   (rect (and float (frame-rect child-frame)))
                   (pinned (and child-frame (frame-pinned-p child-frame))))
              (assign-client :client child :workspace workspace
                             :float float :focus nil :compositor compositor)
              (let ((new-frame (workspace-frame-of workspace child)))
                (when (and new-frame rect)
                  (setf (frame-rect new-frame) rect))
                (when (and new-frame pinned)
                  (setf (frame-pinned-p new-frame) pinned)))
              (incf moved))))))
    moved))

(defun client-label (client)
  "A short readable name for CLIENT in an error message.

A protocol surface is named by its client, resource and id so an error about output
ownership can be matched against a log; anything a test passes as a pseudo-client falls
back to its printed form."
  (cond
    ((and (typep client 'srv:surface)
          (srv:resource-client client))
     (format nil "client ~D surface ~D"
             (srv:client-id (srv:resource-client client))
             (srv:resource-id client)))
    (t (format nil "~S" client))))

(defun assign-client (&key client (workspace nil) frame (focus t) float
                        default-display (reason :command)
                        (compositor *compositor*))
  "Put CLIENT into a frame of WORKSPACE and keep the membership rules.

WORKSPACE defaults to the focused output's selected workspace -- the frame a launch
means.  A :DESKTOP workspace is exclusive: assigning CLIENT there removes it from every
other workspace.  A :GROUP workspace is a tag: CLIENT keeps its other group memberships
on that workspace's output, while any desktop membership is removed.  Because every
workspace holding a client must be on one output, assigning to a :GROUP workspace while
CLIENT still belongs to a group workspace on another output is refused with an error
naming the client and that workspace, leaving every membership unchanged.

FRAME, when given, must be a frame of WORKSPACE and takes the client as a tab; otherwise
WORKSPACE-ADD-WINDOW decides, which fills the selected empty frame or makes a new one.
FLOAT asks for the client to join a new floating frame instead of a tile, which is what
a window rule that floats a dialog means.  WORKSPACE is selected before the client joins,
so a launch into a hidden workspace shows it.  FOCUS defaults to true and gives the client
the keyboard.  Returns CLIENT."
  (let* ((workspace (or workspace (current-workspace compositor)))
         (output (and workspace (workspace-output workspace)))
         (desktop-p (eq (and workspace (workspace-type workspace)) :desktop)))
    (unless (and workspace output (output-workspace-index output workspace))
      (error "~S is not a workspace of the focused output" workspace))
    (when frame
      (unless (or (member frame (container-frames (workspace-frames workspace)) :test #'eq)
                  (member frame (workspace-floating-frames workspace) :test #'eq))
        (error "~S is not a frame of workspace ~S" frame (workspace-name workspace))))
    ;; Check the cross-output invariant before touching the screen or any membership:
    ;; a group assignment keeps the client's other groups, so one on another output
    ;; would leave the client shown on two outputs.
    (when (and client (not desktop-p))
      (let ((conflict (find-if (lambda (held)
                                 (and (not (eq held workspace))
                                      (not (eq (workspace-type held) :desktop))
                                      (not (eq (workspace-output held) output))))
                               (client-held-workspaces client compositor))))
        (when conflict
          (error "refusing to put ~A into group workspace ~S on output ~S: it still belongs to workspace ~S~@[ on output ~S~]"
                 (client-label client)
                 (workspace-name workspace) (output-name output)
                 (workspace-name conflict)
                 (and (workspace-output conflict)
                      (output-name (workspace-output conflict)))))))
    ;; Changing the selected workspace hides the old one's windows even outside
    ;; SWITCH-WORKSPACE: a following move or a rule placing a window on another
    ;; workspace selects that workspace, and the old clients would otherwise stay in
    ;; the scene underneath it (D358).
    (let ((previous (and output (output-selection output))))
      (when (and previous (not (eq previous workspace)))
        (show-workspace previous nil)))
    (output-select output workspace)
    (dolist (held (client-held-workspaces client compositor))
      (unless (eq held workspace)
        (when (or desktop-p
                  (eq (workspace-type held) :desktop)
                  (not (eq (workspace-output held) output)))
          (workspace-remove-window held client))))
    ;; A move empties the workspace it left as surely as a close does, so a dynamic
    ;; output prunes the emptied workspaces before the destination joins the client.
    ;; The destination is selected and therefore protected, and the ahead workspace
    ;; WORKSPACE-ADD-WINDOW creates afterwards is not pruned away before use.
    (dolist (candidate (compositor-outputs compositor))
      (output-prune-workspaces candidate compositor))
    (when frame
      ;; A frame holds a client once: a move between frames of the same workspace takes
      ;; the client out of the frame it was in, and a frame that empties goes as it would
      ;; have if the client had closed.
      (let ((previous (workspace-frame-of workspace client)))
        (when (and previous (not (eq previous frame)))
          (frame-remove-client previous client)
          (workspace-forget-empty-frame workspace previous)))
      (frame-add-client frame client
                        :after-active (eq (workspace-tab-option
                                           workspace :new-tab-position compositor)
                                          :after-active)))
    (unless (workspace-frame-of workspace client)
      (workspace-add-window workspace client :focus focus :float float
                            :default-display (or default-display
                                                 (workspace-tab-option
                                                  workspace :default-display compositor))
                            :new-tab-position (workspace-tab-option
                                               workspace :new-tab-position compositor)))
    ;; The arriving window is in its frame now, which is what tells a tiled arrival from
    ;; a floating one and whether a scrolling strip is the place for it (D313).
    (maybe-exit-fullscreen-for-arrival workspace client compositor)
    ;; WORKSPACE-ADD-WINDOW already created the ahead workspace for a normal arrival;
    ;; a frame-targeted addition bypasses it, so this keeps the same invariant there and
    ;; is a no-op when the ahead workspace is already there.
    (output-ensure-empty-ahead output)
    (if focus
        (focus-change workspace client compositor :reason reason)
        (progn
          (setf (focused-output compositor)
                (or output (focused-output compositor)))
          (apply-layout compositor)))
    (when (plusp (move-attached-children client workspace compositor))
      (apply-layout compositor))
    client))

(defun move-client (client workspace &key frame (reason :pointer) (compositor *compositor*))
  "Move CLIENT to WORKSPACE, which is what an overview drag does.

The client leaves every workspace it was in that the destination does not allow:
everything when WORKSPACE is a desktop, and every desktop workspace when WORKSPACE is a
group.  A group move that would leave the client also in a group workspace on another
output is refused by ASSIGN-CLIENT, naming the conflict, with state unchanged.  FRAME is
the frame to drop it into, as ASSIGN-CLIENT takes it.  Returns CLIENT."
  (assign-client :client client :workspace workspace :frame frame
                 :reason reason :compositor compositor))

(defun detach-client (client &optional (compositor *compositor*))
  "Remove CLIENT from every workspace it is a member of and return CLIENT.

This is what an unmap does to the model: no workspace or frame keeps a slot for a client
that is gone, and a cast-target mark for its surface is dropped with it."
  (dolist (slot (client-slots client compositor))
    (workspace-remove-window (first slot) client))
  (when compositor
    (setf (compositor-cast-targets compositor)
          (remove client (compositor-cast-targets compositor) :test #'eq)))
  client)

;;; ---------------------------------------------------------------------------
;;; The overview
;;; ---------------------------------------------------------------------------

(defstruct (overview-entry
             (:constructor make-overview-entry (client workspace frame rect displayed)))
  "One client as the overview sees it: where it is, and whether it is on screen.

CLIENT is the surface, WORKSPACE and FRAME say which slot it occupies, RECT is that
slot's (X Y WIDTH HEIGHT) inside its workspace, and DISPLAYED is true when the client is
the tab of its output's selected workspace.  A member of two group workspaces has two
entries with different RECTs, which is the point: the same client, arranged differently."
  client workspace frame rect displayed)

;; A DEFSTRUCT has no per-slot documentation, so the accessors' docstrings are attached here.
(setf (documentation 'make-overview-entry 'function)
      "One client as the overview sees it: (CLIENT WORKSPACE FRAME RECT DISPLAYED)."
      (documentation 'overview-entry-client 'function)
      "The client this entry stands for."
      (documentation 'overview-entry-workspace 'function)
      "The workspace that holds the client's frame."
      (documentation 'overview-entry-frame 'function)
      "The frame holding the client's tab."
      (documentation 'overview-entry-rect 'function)
      "The tile's (X Y WIDTH HEIGHT) inside its workspace."
      (documentation 'overview-entry-displayed 'function)
      "True when the workspace displays the client, rather than merely holding it.")

(defun overview (&optional (compositor *compositor*))
  "Every client in every workspace of every output, as a list of OVERVIEW-ENTRY.

The rectangles come from running each workspace's layout over its output area, so a
workspace that is not selected still reports where its clients would be -- which is why
the same client can appear twice under group workspaces, at two different places, and only
one of the two entries is DISPLAYED.  Empty frames place nothing; OVERVIEW-FRAMES reports
those.  Returns the list, in output, workspace and frame order."
  (loop for output in (compositor-outputs compositor)
        append (loop for workspace across (output-workspaces output)
                     for area = (workspace-area workspace)
                     append (loop for (frame x y width height)
                                    in (workspace-frame-rects
                                        workspace
                                        (first area) (second area)
                                        (third area) (fourth area))
                                  append (loop for client in (frame-stack frame)
                                               collect (make-overview-entry
                                                        client workspace frame
                                                        (list x y width height)
                                                        (and (output-selected-p output workspace)
                                                             (eq client
                                                                 (frame-shown-client frame)))))))))

(defun overview-frames (&optional (compositor *compositor*))
  "Every frame of every workspace of every output, as a list of (WORKSPACE FRAME RECT).

Empty frames are included, because an empty frame is where a drag or a launch can put
a client; RECT is where the frame is even though nothing is drawn there."
  (loop for output in (compositor-outputs compositor)
        append (loop for workspace across (output-workspaces output)
                     for area = (workspace-area workspace)
                     append (loop for (frame x y width height)
                                    in (workspace-frame-rects
                                        workspace
                                        (first area) (second area)
                                        (third area) (fourth area))
                                  collect (list workspace frame
                                                (list x y width height))))))

(defun overview-select (entry &optional (compositor *compositor*))
  "Show ENTRY's workspace, focus ENTRY's client and return the client.

This is a click in the overview: the output selects the workspace, the workspace focuses
the client's tab, the layout is applied and the keyboard moves there.  The workspace that
was shown is hidden before the new one appears, because selecting is not showing: an output
displays one workspace, so leaving the old workspace's windows visible would put two
workspaces on one output.  An entry whose client has gone is a no-op answered with NIL."
  (let ((client (overview-entry-client entry)))
    (when (live-window-p client)
      (let ((workspace (overview-entry-workspace entry))
            (output (workspace-output (overview-entry-workspace entry))))
        (let ((old (output-selection output)))
          (unless (eq old workspace)
            (when old (show-workspace old nil))
            (output-select output workspace)
            (show-workspace workspace t)))
        (focus-change workspace client compositor :reason :pointer)
        ;; Centring the picked column is a scrolling-layout promise whatever
        ;; :center-focused says; the workspace remembers the frame so a later layout pass
        ;; while that column stays focused keeps it centred (D313).
        (let* ((layout (workspace-effective-layout workspace))
               (frame (workspace-frame-of workspace client)))
          (when (and frame (typep layout 'scrolling)
                     (scrolling-center-on-overview-select layout))
            (setf (workspace-layout-setting workspace :centered-frame) frame
                  (workspace-layout-setting workspace :scroll-offset) nil)
            (apply-layout compositor)))
        client))))

(defun overview-move (entry workspace &key frame (compositor *compositor*))
  "Drag ENTRY's client to WORKSPACE and FRAME, and return it.

WORKSPACE may be a workspace object, its name or its number.  The move is ASSIGN-CLIENT,
so a client dragged to a desktop leaves every other workspace, while a drag to a group
keeps its other groups on the same output."
  (let ((target (or (and (typep workspace 'workspace) workspace)
                    (and workspace
                         (or (output-workspace (overview-entry-workspace entry) workspace)
                             (workspace-designator workspace compositor))))))
    (move-client (overview-entry-client entry) target
                 :frame frame :compositor compositor)))

(defun overview-close (entry)
  "Ask ENTRY's client to close, the way its title bar's close button would.

The request goes through XDG-TOPLEVEL.CLOSE; the client decides whether to obey, and
the window leaves its workspace when it unmaps.  Returns the client, or NIL when it is
already gone."
  (let* ((client (overview-entry-client entry))
         (shell (and client (live-window-p client)
                     (srv:surface-shell-surface client)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (when (typep toplevel 'srv:xdg-toplevel)
      (srv:close-toplevel toplevel)
      client)))

(defun sync-usable-area (&optional (compositor *compositor*))
  "Fit every output's layout area to the area the layer shells' exclusive zones leave.

The output's layout area is the usable rectangle, so a bar's zone shrinks the layout
instead of drawing over it, and every placement -- tiling, floating, fullscreen -- inherits
the answer.  The session's per-edge :STRUTS are then applied inside that area: a positive
edge reserves more space and a negative edge lets the layout extend beneath a panel or
past the output edge.  OUTPUT-USABLE-AREA keeps the layer-shell area without the struts,
which is what a maximize-to-edges window fills and what the framework's own record of the
area expects.  Returns true when an output's layout area had to change, which is when the
caller has to lay out again."
  (let ((changed nil)
        (struts (compositor-struts compositor)))
    (dolist (output (compositor-outputs compositor))
      (multiple-value-bind (x y width height)
          (if (output-framework output)
              (cf:layer-usable-area compositor :output (output-framework output))
              (values (output-x output) (output-y output)
                      (output-width output) (output-height output)))
        (let ((area (list x y width height)))
          (unless (equal area (output-usable-area output))
            (setf (output-usable-area output) area))
          (multiple-value-bind (layout-x layout-y layout-width layout-height)
              (apply-layout-struts x y width height struts)
            (let ((layout-area (list layout-x layout-y layout-width layout-height)))
              (unless (equal (output-layout-area output) layout-area)
                (setf (output-layout-area output) layout-area)
                (setf changed t)))))))
    changed))

(defun layout-size-for-mode (width height scale)
  "Return the layout size a WIDTH by HEIGHT device mode gives at SCALE; two values.

A card's mode is whole device pixels and a layout coordinate may be a fraction of one, so
the mode is divided by the scale and rounded *up*: a screen one device pixel past a whole
multiple still has a layout column for its last pixel, and 3840x2160 at 3/2 is the
2560x1440 desktop a configuration writes.  One answer for every caller, because the
callers that have to ask -- a session starting, a scale being set, a connector coming back
-- are answering the same question, and the one that passed the device size into the
layout space drew a whole session one scale too large (D235)."
  (values (max 1 (ceiling width scale))
          (max 1 (ceiling height scale))))

(defun write-output-geometry (output &key x y width height scale)
  "Write OUTPUT's geometry to its owner and fit its screen; return OUTPUT.

A framework output is the owner when one is behind OUTPUT, so the write goes through
CF:SET-OUTPUT-GEOMETRY and the framework's OUTPUT-GEOMETRY-CHANGED hook fits the layout
area and lays out.  A model-only output writes its fallback slots and fits the compositor
that holds it directly."
  (let ((framework (output-framework output)))
    (if framework
        (progn
          (cf:set-output-geometry framework
                                  :x x :y y
                                  :width width :height height :scale scale)
          output)
        (progn
          (when scale (setf (%output-scale output) scale))
          (when width (setf (%output-width output) width))
          (when height (setf (%output-height output) height))
          (when x (setf (%output-x output) x))
          (when y (setf (%output-y output) y))
          (let ((compositor (and *compositor*
                                 (member output (compositor-outputs *compositor*))
                                 *compositor*)))
            (when compositor
              (when (sync-usable-area compositor)
                (apply-layout compositor))))
          output))))

(defun set-output-geometry (output &key x y width height scale refresh)
  "Give OUTPUT a new geometry and fit its screen; return OUTPUT, or NIL when refused.

X and Y place OUTPUT in layout space, WIDTH and HEIGHT are its layout size and SCALE is
device pixels per layout coordinate, a positive number that may be fractional.  REFRESH,
when given, is a positive refresh rate in hertz and chooses the card connector's mode of
that refresh (within one hertz) rather than the first mode of the size.  Any key may be
omitted, and SCALE applies before the size so a caller naming both gets the mode it asked
for.  A VT output asks its connector for the mode WIDTH by HEIGHT times SCALE in device
pixels whenever a size or refresh is named, unless the connector's current mode already
lays out at that rectangle (the replug path, which has just programmed it) and no refresh
was requested; a mode the monitor does not offer leaves the size as it was and answers
NIL, because naming a mode that cannot be shown is a mistake to report rather than a
reason to refuse the session.  A scale applied before the refused mode stays.  A memory or
nested output has no connector, so the size is simply the output's and a named refresh is
recorded on the framework output as metadata.  The owner write, layout-area fit and
layout happen once through WRITE-OUTPUT-GEOMETRY and the framework hook (D292)."
  (when scale
    (unless (and (realp scale) (plusp scale))
      (error "SCALE must be a positive number, not ~S" scale)))
  (when refresh
    (unless (and (realp refresh) (plusp refresh))
      (error "REFRESH must be a positive number of hertz, not ~S" refresh)))
  (when width
    (unless (and (integerp width) (plusp width))
      (error "WIDTH must be a positive integer, not ~S" width)))
  (when height
    (unless (and (integerp height) (plusp height))
      (error "HEIGHT must be a positive integer, not ~S" height)))
  (let* ((screen (output-screen output))
         (framework (output-framework output))
         (old-width (output-width output))
         (old-height (output-height output))
         (old-scale (output-scale output))
         (new-scale (or scale old-scale))
         (scale-changed (and scale (/= scale old-scale)))
         (base-width old-width)
         (base-height old-height))
    ;; A card's mode is device pixels and a layout coordinate may be fractional, so a
    ;; new scale on a VT output gives the layout size its current mode rounds to.  That
    ;; is the one arithmetic (LAYOUT-SIZE-FOR-MODE), not a second rounding here (D235).
    (when (and scale-changed screen)
      (multiple-value-bind (layout-width layout-height)
          (layout-size-for-mode (vt:vt-output-width screen)
                                (vt:vt-output-height screen)
                                new-scale)
        (setf base-width layout-width
              base-height layout-height)))
    (let* ((target-width (or width base-width))
           (target-height (or height base-height)))
      (when (and screen (or width height refresh))
        ;; A connector whose current mode already gives this layout rectangle does not
        ;; need programming again: the cable-change path has just set the mode, and
        ;; rounding a fractional scale back to device pixels can miss the mode by one
        ;; pixel.  A refresh request is the exception: only asking the connector for it
        ;; can tell whether the mode of that refresh is already the one programmed.  Every
        ;; other request asks the card for exactly WIDTH x SCALE by HEIGHT x SCALE device
        ;; pixels.
        (multiple-value-bind (current-width current-height)
            (layout-size-for-mode (vt:vt-output-width screen)
                                  (vt:vt-output-height screen)
                                  new-scale)
          (unless (and (null refresh)
                       (= target-width current-width)
                       (= target-height current-height))
            (unless (vt:set-vt-output-mode
                     screen
                     (round (* target-width new-scale))
                     (round (* target-height new-scale))
                     :refresh refresh)
              (when scale-changed
                (write-output-geometry output
                                       :scale new-scale
                                       :width base-width
                                       :height base-height))
              (return-from set-output-geometry nil)))))
      (when framework
        (let ((mode (and screen (vt:vt-output-mode screen))))
          (cond
            ((and mode (plusp (drm:drm-mode-refresh-milli-hz mode)))
             (setf (cf:output-refresh framework)
                   (drm:drm-mode-refresh-milli-hz mode)))
            (refresh
             (setf (cf:output-refresh framework) (round (* refresh 1000)))))))
      (write-output-geometry output
                             :x x :y y
                             :width target-width
                             :height target-height
                             :scale new-scale)
      output)))

(defun configured-output-options (compositor output)
  "The configuration options remembered for OUTPUT's name, or NIL."
  (let ((name (and output (output-name output))))
    (and name
         (cdr (assoc name (compositor-configured-outputs compositor)
                     :test #'string-equal)))))

(defun configured-output-position (compositor output)
  "The (X Y) position configured for OUTPUT, or NIL when none was named."
  (let ((options (configured-output-options compositor output)))
    (when (member :position options)
      (getf options :position))))

(defun relayout-outputs (&optional (compositor *compositor*))
  "Place COMPOSITOR's outputs in draw order, and re-fit them; return it.

An output with a configured `:position` stays at that place in logical coordinates;
every other output starts where the previous one ends, beginning at the origin, which
is where a screen plugged in beside another goes.  The model's position and the
framework output's position are the same number, so a window placed on the second output
is at its own coordinates instead of over the first.  Positions are written through the
owner, then the output events go out and one layout-area fit and layout follow (D292)."
  (let ((x 0))
    (dolist (output (compositor-outputs compositor))
      (let ((position (configured-output-position compositor output)))
        (if position
            (setf (output-x output) (first position)
                  (output-y output) (second position))
            (setf (output-x output) x
                  (output-y output) 0)))
      (setf x (+ (output-x output) (output-width output))))
    (when (compositor-outputs compositor)
      (cf:update-output-events compositor))
    (sync-usable-area compositor)
    (apply-layout compositor)
    compositor))

(defun layer-output-matcher-matches-p (wanted actual)
  "True when layer-rule output matcher WANTED matches output name ACTUAL.

A string compares case-insensitively, `\"*\"` matches every output, a regex form
searches and a list is an array whose entries may match.  This keeps the older
:OUTPUT \"*\" spelling while accepting the same matcher vocabulary as namespaces."
  (cond
    ((null wanted) t)
    ((stringp wanted)
     (if (string= wanted "*")
         t
         (and actual (string-equal wanted actual))))
    ((regex-form-p wanted)
     (and actual
          (regex-matches-p (second wanted) actual
                           :case-insensitive (getf (cddr wanted) :case-insensitive))))
    ((config-proper-list-p wanted)
     (some (lambda (entry) (layer-output-matcher-matches-p entry actual)) wanted))
    (t nil)))

(defun layer-rule-match-selectors (rule)
  "RULE's selector plist, combining top-level keys with its :MATCH plist."
  (append (when (option-present-p rule :namespace)
            (list :namespace (getf rule :namespace)))
          (when (option-present-p rule :output)
            (list :output (getf rule :output)))
          (when (option-present-p rule :at-startup)
            (list :at-startup (getf rule :at-startup)))
          (copy-list (getf rule :match))))

(defun layer-rule-matches-p (rule compositor namespace output layer)
  "True when layer RULE names NAMESPACE on OUTPUT with client layer LAYER."
  (let ((selectors (layer-rule-match-selectors rule)))
    (and selectors
         (loop for (key value) on selectors by #'cddr
               always (case key
                        (:namespace
                         (and (stringp namespace)
                              (matcher-matches-p value namespace
                                                 :case-insensitive nil)))
                        (:output
                         (layer-output-matcher-matches-p
                          value (and output (cf:output-name output))))
                        (:layer
                         (rule-keyword-list-matches-p value layer))
                        (:at-startup
                         (eq (and value t)
                             (and (startup-period-p compositor) t)))
                        (otherwise nil))))))

(defun layer-rule-for (compositor namespace &optional output layer)
  "The first layer rule of COMPOSITOR matching NAMESPACE on OUTPUT, or NIL.

NAMESPACE is the string the client asked the layer shell for: a plain string is
exact and case-sensitive, `(:regex PATTERN ...)` searches, and a list is an array
whose entries may match.  A rule's :OUTPUT is a connector label, a matcher, or
NIL/\"*\" for every output.  LAYER is the layer the client asked for, which a
:MATCH '(:LAYER ...) selector compares; the rule's own :LAYER key is the layer
override, not a selector.  :AT-STARTUP matches inside the first sixty seconds, as
window rules do.  A rule with no selector matches nothing, and the first matching
rule wins -- unlike Umbriel, whose layer rules accumulate."
  (when namespace
    (find-if (lambda (rule)
               (layer-rule-matches-p rule compositor namespace output layer))
             (compositor-layer-rules compositor))))

(defun layer-rule-layer (compositor namespace &optional output layer)
  "The layer a layer rule gives NAMESPACE on OUTPUT, or NIL when no rule names it."
  (let ((rule (layer-rule-for compositor namespace output layer)))
    (and rule (getf rule :layer))))

(defun layer-rule-output (compositor layer-surface)
  "The output LAYER-SURFACE is on, or NIL when its surface is gone."
  (declare (ignore compositor))
  (let ((surface (srv:zwlr-layer-surface-v1-surface layer-surface)))
    (and surface (cf:surface-output surface))))

(defun layer-rule-for-surface (compositor layer-surface)
  "The first layer rule of COMPOSITOR that names LAYER-SURFACE, or NIL."
  (layer-rule-for compositor
                  (srv:zwlr-layer-surface-v1-namespace layer-surface)
                  (layer-rule-output compositor layer-surface)
                  (srv:layer-surface-layer layer-surface)))

(defmethod cf:layer-surface-dim-behind ((compositor rattoon-compositor)
                                        (layer-surface srv:zwlr-layer-surface-v1))
  "The darkening a layer rule asks for beneath this surface, 0 to 1."
  (let ((rule (layer-rule-for-surface compositor layer-surface)))
    (if (and rule (option-present-p rule :dim-behind))
        (max 0d0 (min 1d0 (float (getf rule :dim-behind) 1d0)))
        0d0)))

(defmethod cf:layer-surface-block-capture-p
    ((compositor rattoon-compositor) (layer-surface srv:zwlr-layer-surface-v1))
  "Whether a layer rule leaves this surface out of captures."
  (let ((rule (layer-rule-for-surface compositor layer-surface)))
    (and rule (option-present-p rule :block-capture)
         (getf rule :block-capture) t)))

(defmethod cf:window-surface-block-capture-p ((compositor rattoon-compositor)
                                              (surface cf:cf-surface))
  "Whether a window rule leaves this window out of captures.

The rule is resolved live, as the appearance keys are, so a rule whose selectors
depend on focus, pinning or the configuration reload updates the window's
capture-exclusion mark on the next frame (D323)."
  (let ((rule (matching-rule surface compositor)))
    (and rule (option-present-p rule :block-capture)
         (getf rule :block-capture) t)))

(defmethod cf:window-surface-allow-shortcuts-inhibit-p
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "Whether a window rule allows this window to inhibit keyboard shortcuts.

A window with no matching rule, or a rule that omits :ALLOW-SHORTCUTS-INHIBIT,
keeps the ordinary yes, preserving rattoon's previous behaviour.  The rule is
resolved live at the next key press, so a focus selector or a reload changes
whether the window's live inhibitor is honoured without destroying it (D325)."
  (let ((rule (and (surface-toplevel surface)
                   (matching-rule surface compositor))))
    (if (and rule (option-present-p rule :allow-shortcuts-inhibit))
        (and (getf rule :allow-shortcuts-inhibit) t)
        t)))

(defmethod cf:window-surface-presentation-hint
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "The presentation hint for SURFACE, with a focused window's :TEARING rule applied.

A matching rule's :TEARING true asks for asynchronous presentation while the window
has keyboard focus, and an explicit NIL vetoes a client's own async request for that
window.  A window whose rule omits the key, is not focused or is not a toplevel keeps
the client's committed hint.  The rule resolves live, so a selector change or a
reload changes the next frame, and the output's own :TEARING gate still has the final
say in the framework (D328)."
  (let* ((window (rule-window-for-surface surface))
         (seat (cf:compositor-seat compositor))
         (focused (and seat (srv:seat-keyboard-focus seat)))
         (focused-window (and focused (rule-window-for-surface focused)))
         (rule (and window (matching-rule window compositor))))
    (if (and window focused-window (eq window focused-window)
             rule (option-present-p rule :tearing))
        (if (getf rule :tearing) :async :vsync)
        (call-next-method))))

(defmethod cf:window-surface-background-render-p
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "Whether a window rule keeps SURFACE's window drawing while hidden.

A matching rule's :BACKGROUND-RENDER true keeps the window out of the suspended state
while the compositor hides it on another workspace, behind another tab, in the
scratchpad or under an opaque window, so its frame callbacks keep running.  The rule
resolves live on the frame that notices the visibility, and a reload adopts or drops
the state (D332)."
  (let ((rule (and (surface-toplevel surface)
                   (matching-rule surface compositor))))
    (and rule (option-present-p rule :background-render)
         (getf rule :background-render) t)))

(defmethod cf:window-surface-windowed-fullscreen-p
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "Whether a client's fullscreen request for SURFACE should be windowed.

A matching rule's :WINDOWED-FULLSCREEN true keeps the client's fullscreen state in its
ordinary slot, size and chrome, leaving panels and neighbouring windows in place.  The
policy is asked when a request arrives and resolves the rule live then, so a reload
changes the next request rather than an active fullscreen mode; a placement rule's
:FULLSCREEN and an already active real fullscreen still select real fullscreen.  A
window without the key, a non-toplevel surface or a rule that omits the key keeps the
ordinary request path (D330)."
  (let ((rule (and (surface-toplevel surface)
                   (matching-rule surface compositor))))
    (and rule (option-present-p rule :windowed-fullscreen)
         (getf rule :windowed-fullscreen) t)))

(defmethod cf:window-surface-touchpad-scroll-factor
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "The touchpad scroll multiplier for the window behind SURFACE.

A matching rule's :TOUCHPAD-SCROLL-FACTOR multiplies touchpad scroll events delivered
to the window, including a popup or sub-surface resolved through its parent chain.  It
is asked live at each scroll event, so a selector change or reload changes the next
event; a window with no matching rule or no key keeps one, and the framework leaves
mouse wheels and continuous scrolling alone (D331)."
  (let* ((window (rule-window-for-surface surface))
         (rule (and window (matching-rule window compositor))))
    (if (and rule (option-present-p rule :touchpad-scroll-factor))
        (float (getf rule :touchpad-scroll-factor) 1d0)
        1.0d0)))

(defmethod cf:window-surface-focus-on-activate-p
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "Whether a matching window rule lets an activation request focus and reveal this window.

A window with no matching rule, or a rule that omits :FOCUS-ON-ACTIVATE, keeps
rattoon's previous behaviour of honouring activation.  An explicit NIL leaves the
window where it is: the client is not focused and its group is not shown.  Only a
toplevel takes the rule; a taskbar's activate is a user action and does not ask
this policy.  The rule is resolved live, so a selector change or a reload changes
the next activation request (D327)."
  (let* ((toplevel (surface-toplevel surface))
         (rule (and toplevel (matching-rule surface compositor))))
    (if (and rule (option-present-p rule :focus-on-activate))
        (and (getf rule :focus-on-activate) t)
        (if toplevel
            (and (compositor-focus-on-activate compositor) t)
            t))))

(defmethod cf:window-surface-confinement-rect
    ((compositor rattoon-compositor) (surface cf:cf-surface))
  "The frame rectangle confining the pointer while this window has keyboard focus.

A matching rule's :CONFINE-POINTER true keeps the pointer inside the frame's outer
rectangle -- rattoon's chrome included, so the title bar stays reachable -- while
the window has the keyboard and the pointer is already inside it.  The rule is
resolved live like the other behaviour keys, and the overview suspends it so the
pointer can pick a tile; the framework skips it during session lock and grabs, and
a locked pointer or the client's own confine region still decides motion (D326).
A non-toplevel surface or a frame not yet drawn falls back to the client
rectangle, and a window without the key answers NIL."
  (let ((rule (and (surface-toplevel surface)
                   (not (compositor-overview compositor))
                   (matching-rule surface compositor))))
    (when (and rule (option-present-p rule :confine-pointer)
               (getf rule :confine-pointer))
      (let* ((frame (window-frame surface compositor))
             (nodes (and frame (frame-decoration-nodes frame)))
             (rect (and nodes (frame-decoration-nodes-rect nodes))))
        (or rect (call-next-method))))))

(defmethod cf:surface-capture-nodes ((compositor rattoon-compositor)
                                     (surface cf:cf-surface))
  "The scene nodes a capture drops when SURFACE is excluded.

A window is its client node plus the frame chrome rattoon draws for it, because the
background, border, title and buttons are separate scene nodes and leaving them in a
capture would outline a window that is meant to be gone.  A popup or sub-surface has
only its own node here; both inherit the exclusion from the surface or window they
belong to (D323)."
  (let ((node (cf:surface-scene-node surface)))
    (append (and node (list node))
            (let ((frame (and (surface-toplevel surface)
                              (window-frame surface compositor))))
              (and frame (frame-decoration-node-list frame))))))

(defun model-output-for (compositor framework-output)
  "COMPOSITOR's model output for the framework output FRAMEWORK-OUTPUT, or NIL."
  (find framework-output (compositor-outputs compositor)
        :key #'output-framework :test #'eq))

(defun output-fullscreen-window-p (compositor output)
  "Whether a visible window on OUTPUT is in real fullscreen.

OUTPUT is a framework output.  Only the workspace the output is showing is looked at: a
fullscreen window in a workspace nobody can see is not what a bar should hide for.  A window
with no output of its own is on the primary one, so it hides the primary output's
smart-hide bar and no other.  A windowed fullscreen keeps an ordinary slot and leaves
panels visible, so it is not a fullscreen window here (D330)."
  (let ((model (model-output-for compositor output)))
    (when model
      (let ((workspace (output-selection model)))
        (when workspace
          (dolist (window (workspace-windows workspace))
            (when (and (client-fullscreen-p window)
                       (srv:surface-mapped-p window)
                       (eq (cf:surface-output window) output))
              (return-from output-fullscreen-window-p t)))))))
  nil)

(defun output-any-fullscreen-window-p (compositor output)
  "Whether any workspace on OUTPUT, shown or not, holds a mapped real-fullscreen window.

OUTPUT is a framework output, as in OUTPUT-FULLSCREEN-WINDOW-P.  Every workspace of the
output counts, because :FULLSCREEN-ANY keeps adaptive sync on across a switch away from
the fullscreen window's workspace and back (D297).  A windowed fullscreen window does
not ask for fullscreen output policy."
  (let ((model (model-output-for compositor output)))
    (when model
      (dolist (workspace (coerce (output-workspaces model) 'list))
        (dolist (window (workspace-windows workspace))
          (when (and (client-fullscreen-p window)
                     (srv:surface-mapped-p window)
                     (eq (cf:surface-output window) output))
            (return-from output-any-fullscreen-window-p t))))))
  nil)

(defun output-vrr-enabled-p (compositor output policy)
  "Whether VRR POLICY wants variable refresh on OUTPUT right now.

OUTPUT is a framework output.  :ALWAYS and :DISABLED do not depend on the scene;
:FULLSCREEN asks only the groups the output is showing (the same basis as the
smart-hide bar), while :FULLSCREEN-ANY asks every group on the output (D297)."
  (case policy
    (:always t)
    (:fullscreen (output-fullscreen-window-p compositor output))
    (:fullscreen-any (output-any-fullscreen-window-p compositor output))
    (t nil)))

(defun focused-window-rule-vrr (compositor output)
  "Return (values POLICY WINDOW) for a focused window's :VRR rule on OUTPUT.

OUTPUT is a framework output.  The focused surface resolves through a popup or
subsurface chain to its toplevel window; a rule's :VRR applies only while that window
has keyboard focus and its surface belongs to OUTPUT.  Returns NIL when no focused
window, no matching rule or no rule :VRR key applies (D329)."
  (let* ((seat (cf:compositor-seat compositor))
         (focused (and seat (srv:seat-keyboard-focus seat)))
         (window (and focused (rule-window-for-surface focused))))
    (when (and window (eq (cf:surface-output window) output))
      (let ((rule (matching-rule window compositor)))
        (when (and rule (option-present-p rule :vrr))
          (values (getf rule :vrr) window))))))

(defun rule-vrr-enabled-p (window policy)
  "Whether the rule :VRR POLICY wants variable refresh for WINDOW.

Unlike the output's :FULLSCREEN policy, a window rule's :FULLSCREEN follows the
focused window's own real fullscreen state (D329); a windowed fullscreen window keeps
its ordinary slot and does not count (D330)."
  (case policy
    (:always t)
    (:disabled nil)
    (:fullscreen (and (client-fullscreen-p window) t))
    (t nil)))

(defun update-output-vrr-policy (compositor output)
  "Bring OUTPUT's adaptive sync in line with its focused-window rule or :VRR option.

A focused window's matching :VRR rule overrides OUTPUT's configured policy while the
window has keyboard focus.  An output whose configuration names no :VRR policy but a
rule takes over remembers its previous adaptive-sync request as a base, so losing
focus, unfocusing via reload or removing the rule restores the backend or output-
management state rather than forcing it off; a configured output recomputes its own
policy.  An output with neither a rule nor a :VRR option is left untouched.  Returns
true when the framework output's adaptive-sync request changed (D297, D329)."
  (let ((framework (output-framework output)))
    (when framework
      (let* ((options (configured-output-options compositor output))
             (configured-p (and (member :vrr options) t)))
        (when configured-p
          (setf (compositor-vrr-rule-bases compositor)
                (remove framework (compositor-vrr-rule-bases compositor)
                        :key #'car :test #'eq)))
        (multiple-value-bind (rule-policy window)
            (focused-window-rule-vrr compositor framework)
          (let ((wanted nil) (managed nil))
            (cond
              (rule-policy
               (setf wanted (and (rule-vrr-enabled-p window rule-policy) t)
                     managed t)
               (unless configured-p
                 (unless (assoc framework (compositor-vrr-rule-bases compositor)
                                :test #'eq)
                   (push (cons framework
                               (and (cf:output-adaptive-sync-p framework) t))
                         (compositor-vrr-rule-bases compositor)))))
              (t
               (let ((entry (assoc framework (compositor-vrr-rule-bases compositor)
                                   :test #'eq)))
                 (when entry
                   (setf wanted (cdr entry)
                         managed t)
                   (setf (compositor-vrr-rule-bases compositor)
                         (remove framework (compositor-vrr-rule-bases compositor)
                                 :key #'car :test #'eq))))
               (when configured-p
                 (setf wanted (and (output-vrr-enabled-p
                                    compositor framework (getf options :vrr))
                                   t)
                       managed t))))
            (when managed
              (unless (eq wanted (and (cf:output-adaptive-sync-p framework) t))
                (cf:set-output-adaptive-sync framework wanted)
                t))))))))

(defun refresh-output-vrr-policy (&optional (compositor *compositor*))
  "Re-evaluate each output's VRR policy and program its adaptive sync.

A configured output's :VRR policy (directly or through :ADAPTIVE-SYNC) is applied,
and a focused window's matching :VRR rule overrides it while the window has keyboard
focus; an output nobody configured is touched only while a rule applies, with its
previous adaptive-sync request restored afterwards.  Called when the configuration is
applied, when a window maps or leaves a group, when focus, fullscreen or a workspace
changes, which are the moments a fullscreen or focused window can enter or leave an
output's groups.  Returns COMPOSITOR."
  (when (typep compositor 'rattoon-compositor)
    (dolist (output (compositor-outputs compositor))
      (update-output-vrr-policy compositor output)))
  compositor)

(defmethod cf:effective-layer ((compositor rattoon-compositor)
                               (layer-surface srv:zwlr-layer-surface-v1))
  "The layer a configured rule puts this surface's namespace in, else the client's.

A bar written for one arrangement can then be put where this session wants it -- a
wallpaper forced to the background, a panel to the top -- without patching the client,
and stacking, the usable area and keyboard interactivity all follow the answer.  A rule
that names an output applies only on that output."
  (or (layer-rule-layer compositor
                        (srv:zwlr-layer-surface-v1-namespace layer-surface)
                        (layer-rule-output compositor layer-surface)
                        (srv:layer-surface-layer layer-surface))
      (call-next-method)))

(defmethod cf:effective-exclusive-zone ((compositor rattoon-compositor)
                                        (layer-surface srv:zwlr-layer-surface-v1))
  "The zone this surface reserves, as its rule says and not while it is hidden.

A rule with :EXCLUSIVE NIL draws the surface over the layout rather than beside it -- an
auto-hiding panel's own choice of zone cannot be trusted to describe a session's policy --
and a smart-hidden bar reserves nothing, because the space it would take is the space a
fullscreen window is using."
  (let* ((rule (layer-rule-for-surface compositor layer-surface))
         (hidden (cf:layer-surface-hidden-p compositor layer-surface)))
    (cond
      (hidden 0)
      ((and rule (eq (getf rule :exclusive) :ignore)) 0)
      (t (call-next-method)))))

(defmethod cf:layer-surface-hidden-p ((compositor rattoon-compositor)
                                      (layer-surface srv:zwlr-layer-surface-v1))
  "Whether a smart-hide rule hides this surface: a fullscreen window is on its output.

The rule that says :HIDE T is the compositor's decision, not the client's: the client is
still configured and still owns its buffer, and the bar comes back when fullscreen ends."
  (let* ((output (layer-rule-output compositor layer-surface))
         (rule (layer-rule-for-surface compositor layer-surface)))
    (and rule (getf rule :hide) output
         (output-fullscreen-window-p compositor output))))

(defun fit-output-layout (compositor)
  "Fit COMPOSITOR's output layout areas and lay out when one changed.

Returns true when a layout ran.  Both hooks that follow an output change -- a layer
surface's exclusive zone and a framework geometry change -- end here so there is one
answer to whether the screen moved (D292)."
  (when (sync-usable-area compositor)
    (apply-layout compositor)
    t))

(defun refresh-layer-layout (&optional (compositor *compositor*))
  "Re-arrange the layers and the area after a policy change, and lay the windows out.

A smart-hide bar appears or disappears with a fullscreen window, and both its pixels and
the space it reserves change together; the layers are arranged, the usable area is
recomputed and the windows are placed again.  Returns COMPOSITOR."
  (when compositor
    (cf:arrange-layer-surfaces compositor)
    (sync-usable-area compositor)
    (apply-layout compositor))
  compositor)

(defmethod cf:usable-area-changed ((compositor rattoon-compositor) output
                                   x y width height)
  "A bar on OUTPUT appeared, grew, shrank or went away: lay that output out again.

The framework calls this from an arrangement, which is the only moment a layer surface's
exclusive zone can change.  X, Y, WIDTH and HEIGHT are the new area; SYNCHRONOUS-AREA
reads the same answer and moves the layout area to it.  Returns true when a layout ran."
  (declare (ignore output x y width height))
  (fit-output-layout compositor))

(defmethod cf:output-geometry-changed ((compositor rattoon-compositor)
                                       (output cf:output))
  "A framework output changed geometry: fit the model's layout areas and lay out.

OUTPUT is the framework output the writer changed.  The framework calls this once per
change after updating its state, target and output events; a framework output with no
model output yet -- the moment MAKE-COMPOSITOR creates one before RATTOON-OUTPUT
exists -- is ignored.  Returns true when a layout ran."
  (when (model-output-for compositor output)
    (fit-output-layout compositor)))

(defun output-cyclic-policy (output)
  "How OUTPUT steps past its ends: :LEGACY, T or NIL.

:LEGACY is rattoon's previous behaviour -- a :FIXED output wraps and a :DYNAMIC output
grows -- and applies when no :CYCLIC-WORKSPACES was configured.  An explicit T wraps
both ends; an explicit NIL clamps at them."
  (if (output-cyclic-workspaces-explicit-p output)
      (and (output-cyclic-workspaces output) t)
      :legacy))

(defun next-occupied-index (groups index step policy)
  "The index of the next non-empty workspace from INDEX in STEP direction, or NIL.

POLICY is :LEGACY, T or NIL as OUTPUT-CYCLIC-POLICY answers; a non-cyclic output never
walks past its ends while a cyclic or legacy one wraps through the inventory."
  (let ((count (length groups)))
    (labels ((occupied-p (candidate)
               (not (null (workspace-windows (aref groups candidate))))))
      (cond
        ((eq policy :legacy)
         (loop for offset from 1 to count
               for candidate = (mod (+ index (* step offset)) count)
               when (occupied-p candidate) return candidate))
        (policy
         (loop for offset from 1 to count
               for candidate = (mod (+ index (* step offset)) count)
               when (occupied-p candidate) return candidate))
        (t
         (loop for offset from 1 to count
               for candidate = (+ index (* step offset))
               while (<= 0 candidate (1- count))
               when (occupied-p candidate) return candidate))))))

(defun switch-workspace-by (output step &optional (compositor *compositor*))
  "The workspace STEP workspaces after OUTPUT's selection, creating one if needed.

STEP is 1 or -1 and normally wraps at both ends, so two keys visit every workspace
without a separate first or last command.  A :DYNAMIC output asked to step past a last
workspace that holds clients grows one instead of wrapping, because the point of a
dynamic output is that the workspace after the last one exists as soon as it is wanted;
stepping past an empty last workspace wraps, since the empty workspace *is* the one that
was wanted.  An explicit :CYCLIC-WORKSPACES T wraps instead of growing, and NIL clamps
at the ends.  SET-WORKSPACES :SKIP-EMPTY skips empty workspaces when there is any
occupied workspace to land on.  Returns the workspace and selects nothing."
  (let* ((groups (output-workspaces output))
         (count (length groups))
         (index (or (output-workspace-index output (output-selection output)) 0))
         (policy (output-cyclic-policy output))
         (skip (and compositor (compositor-skip-empty compositor)))
         (selection (output-selection output)))
    (when (and skip (plusp count))
      (let ((candidate (next-occupied-index groups index step policy)))
        (when candidate
          (return-from switch-workspace-by (aref groups candidate)))))
    (cond
      ((null policy)
       (let ((candidate (+ index step)))
         (if (<= 0 candidate (1- count))
             (aref groups candidate)
             selection)))
      ((eq policy :legacy)
       (let ((target (mod (+ index step) count)))
         (when (and (= step 1) (= index (1- count)) (= target 0)
                    (output-dynamic-p output)
                    (workspace-windows (output-selection output)))
           (return-from switch-workspace-by (output-add-workspace output)))
         (aref groups target)))
      (t
       (aref groups (mod (+ index step) count))))))

(defun find-workspace-elsewhere (compositor output target)
  "The workspace of an output other than OUTPUT matching TARGET by name or number.

A declared workspace whose declaration targets another output is created there when
the selector reaches it, so a pruned dynamic declared workspace comes back on the
monitor it belongs to."
  (let ((name (and (or (stringp target) (symbolp target))
                   (if (stringp target) target (string target)))))
    (loop for candidate in (compositor-outputs compositor)
          unless (eq candidate output)
            do (let ((workspace (or (and (integerp target)
                                         (output-workspace candidate target))
                                    (and name (output-workspace candidate name)))))
                 (when workspace
                   (return-from find-workspace-elsewhere workspace))))
    (loop for candidate in (compositor-outputs compositor)
          unless (eq candidate output)
            do (let ((workspace (output-create-declared-workspace-for
                                 candidate target compositor)))
                 (when workspace
                   (return-from find-workspace-elsewhere workspace))))))

(defun output-insert-workspace (output workspace)
  "Insert WORKSPACE into OUTPUT's ordered workspace set and return it.

The workspace is already owned by OUTPUT.  It goes where its number belongs, so the
output's workspace collection is ordered by number."
  (let* ((workspaces (output-workspaces output))
         (slot (output-workspace-slot output (workspace-number workspace))))
    (setf (output-workspaces output)
          (concatenate 'vector
                       (subseq workspaces 0 slot)
                       (vector workspace)
                       (subseq workspaces slot)))
    workspace))

(defun move-workspace-to-output (workspace target-output &key (compositor *compositor*))
  "Move WORKSPACE, its clients and its layout, to TARGET-OUTPUT and return it.

WORKSPACE is a workspace, a name or a positive number, resolved by WORKSPACE-DESIGNATOR;
TARGET-OUTPUT is an output or its name.  The move is refused when any client in WORKSPACE
also belongs to another workspace, because that would put one client on two outputs at
once; the error names the client and the conflicting workspace and leaves every
membership unchanged.  A destination that already has a workspace with the same name or
number refuses the move too.  The source output keeps at least one workspace (it gets an
empty one when this was its last), and a workspace that was shown on the source is shown
on the destination.  Returns the moved workspace."
  (let* ((workspace (workspace-designator workspace compositor))
         (target (output-designator target-output compositor))
         (source (workspace-output workspace)))
    (unless source
      (error "workspace ~S has no output" (workspace-name workspace)))
    (when (eq source target)
      (return-from move-workspace-to-output workspace))
    (let ((clash (or (output-workspace target (workspace-name workspace))
                     (output-workspace target (workspace-number workspace)))))
      (when clash
        (error "cannot move workspace ~S to output ~S: it already has workspace ~S numbered ~D"
               (workspace-name workspace) (output-name target)
               (workspace-name clash) (workspace-number clash))))
    (dolist (client (remove-duplicates
                     (append (workspace-windows workspace)
                             (workspace-minimized workspace))
                     :test #'eq))
      (let ((conflict (find-if (lambda (other) (not (eq other workspace)))
                               (client-held-workspaces client compositor))))
        (when conflict
          (error "cannot move workspace ~S to output ~S: ~A still belongs to workspace ~S~@[ on output ~S~]"
                 (workspace-name workspace) (output-name target)
                 (client-label client)
                 (workspace-name conflict)
                 (and (workspace-output conflict)
                      (output-name (workspace-output conflict)))))))
    (let* ((was-selected (eq workspace (output-selection source)))
           (index (output-workspace-index source workspace)))
      (when was-selected (show-workspace workspace nil))
      (when (= 1 (output-workspace-count source))
        (output-add-workspace source))
      (setf (output-workspaces source)
            (remove workspace (output-workspaces source) :test #'eq))
      (when (eq workspace (output-previous-selection source))
        (setf (output-previous-selection source) nil))
      (when was-selected
        (let* ((remaining (output-workspaces source))
               (new-selection (aref remaining
                                    (max 0 (min (or index 0)
                                                (1- (length remaining)))))))
          (setf (output-selection source) new-selection)
          (show-workspace new-selection t)))
      (setf (workspace-output workspace) target)
      (output-insert-workspace target workspace)
      (if was-selected
          (select-workspace workspace compositor)
          (output-show-workspace target workspace nil))
      (apply-layout compositor)
      workspace)))

(defun switch-workspace (target &key output (compositor *compositor*))
  "Show TARGET on OUTPUT of COMPOSITOR and return the workspace.

TARGET is a WORKSPACE, a name or symbol naming one, a positive workspace number, or
:NEXT or :PREVIOUS to step from the workspace that is shown.  OUTPUT is an output or its
name and defaults to the focused output.  A name or number not on OUTPUT but on another
output is reached across outputs: with :focus (the default) that workspace is shown and its
output focused, and with SET-WORKSPACES :CROSS-OUTPUT-SWITCH :pull the workspace moves to
OUTPUT instead.  With SET-WORKSPACES :BACK-AND-FORTH true, selecting the workspace already
shown returns to the previous one.  The clients of the workspace being left are hidden, the
new ones are shown and laid out, and the new workspace's remembered window takes the
keyboard; an empty workspace clears it.  Signals an error for a name or number that does
not exist."
  (let* ((target-output (or (output-designator output compositor)
                            (focused-output compositor)))
         (foreign (and (or (stringp target)
                           (and (symbolp target) (not (keywordp target)))
                           (integerp target))
                       (null (output-workspace target-output target))
                       (find-workspace-elsewhere compositor target-output target))))
    (when foreign
      (if (eq (compositor-cross-output-switch compositor) :pull)
          (move-workspace-to-output foreign target-output :compositor compositor)
          (let ((foreign-output (workspace-output foreign)))
            (setf (focused-output compositor) foreign-output)
            (if (eq foreign (output-selection foreign-output))
                (let ((focus (or (workspace-focused foreign)
                                 (first (remove nil (workspace-shown-windows foreign))))))
                  (focus-change foreign (and (live-window-p focus) focus) compositor))
                (select-workspace foreign compositor))
            (return-from switch-workspace foreign))))
    (let ((workspace (workspace-target target-output target compositor)))
      (when (and (eq workspace (output-selection target-output))
                 (compositor-back-and-forth compositor))
        (let ((previous (output-previous-selection target-output)))
          (when (and previous
                     (not (eq previous workspace))
                     (output-workspace-index target-output previous))
            (setf workspace previous))))
      (select-workspace workspace compositor))))

(defun workspace-target (output target &optional (compositor *compositor*))
  "The workspace of OUTPUT that TARGET names, or an error for one it does not have.

TARGET is a WORKSPACE, a name or symbol naming one, a positive workspace number, or :NEXT
or :PREVIOUS to step from the selected workspace.  The workspace selectors are resolved
by WORKSPACE-DESIGNATOR for OUTPUT, so this and a cross-output switch agree on what a
name, number or direction means.  A named workspace declared with DEFINE-WORKSPACE is
created on OUTPUT if it is not there yet.  Returns the WORKSPACE."
  (cond
    ((typep target 'workspace)
     (or (and (eq (workspace-output target) output) target)
         (error "workspace ~S is not on output ~S"
                (workspace-name target) (output-name output))))
    ((member target '(:next :previous) :test #'eq)
     (workspace-designator target compositor output))
    ((integerp target)
     (or (output-workspace output target)
         (and compositor
              (output-create-declared-workspace-for output target compositor))
         (workspace-designator target compositor output)))
    ((or (stringp target) (symbolp target))
     (let ((name (if (stringp target) target (string target))))
       (or (output-workspace output target)
           (and compositor
                (output-create-declared-workspace-for output target compositor))
           (workspace-designator target compositor output))))
    (t (workspace-designator target compositor output))))

(defun select-workspace (workspace &optional (compositor *compositor*))
  "Show WORKSPACE, lay it out, and give its remembered window the keyboard.

The workspace that was shown is hidden first, so a switch is one arrangement of the screen
rather than two.  Naming the workspace already shown does nothing and is not an error.
Returns WORKSPACE."
  (let* ((output (workspace-output workspace))
         (old (and output (output-selection output))))
    (unless (eq old workspace)
      ;; A scratchpad shown on this output that is not sticky hides with the workspace it
      ;; was over; a sticky one follows into the new workspace after the switch (D345).
      (when output
        (dolist (pad (scratchpads-visible-on-output output compositor))
          (unless (scratchpad-sticky pad)
            (hide-scratchpad-pad pad :compositor compositor :focus nil))))
      ;; A switch that interrupts a crossfade finishes the old one first, so the
      ;; outgoing workspace is hidden and its nodes are at full opacity before the new
      ;; transition starts.
      (cancel-animation compositor :workspace)
      (let ((animate-p (and old
                            (plusp (compositor-workspace-duration compositor))
                            ;; An empty destination has no picture to transition to; keeping
                            ;; the outgoing workspace visible for a slide would only flash it
                            ;; over the blank workspace, so hide it at once.
                            (not (null (workspace-visible-clients workspace))))))
        ;; A crossfade keeps the outgoing workspace's nodes visible until the transition
        ;; ends; an instant switch hides them first, as it always did.  Both workspaces
        ;; are marked as owned by the motion, so a client commit arriving while the slide
        ;; runs does not snap either one's nodes back to its rest rectangle (D356).
        (when (and old (not animate-p)) (show-workspace old nil))
        (when (and old animate-p)
          (setf (compositor-transition-groups compositor)
                (adjoin old (adjoin workspace
                                    (compositor-transition-groups compositor)
                                    :test #'eq)
                        :test #'eq)))
        (when output (output-select output workspace))
        (show-workspace workspace t)
        (when output
          (dolist (pad (scratchpads-visible-on-output output compositor))
            (when (scratchpad-sticky pad)
              (move-scratchpad-pad-to-workspace pad output workspace compositor))))
        (let ((focus (or (workspace-focused workspace)
                         (first (remove nil (workspace-shown-windows workspace))))))
          (focus-change workspace (and (live-window-p focus) focus) compositor
                        :reason :workspace))
        (when output (refresh-scratchpad-backdrop compositor))
        (when (and animate-p output)
          (animate-workspace-transition compositor output old workspace))))
    workspace))

;;; ---------------------------------------------------------------------------
;;; Focus
;;; ---------------------------------------------------------------------------

(defun workspace-live-windows (workspace)
  "The clients WORKSPACE holds, live ones first, in layout order."
  (and workspace
       (remove-if-not #'live-window-p (workspace-windows workspace))))

(defun frame-in-direction (group frame direction &key tiled)
  "The frame of GROUP nearest FRAME in DIRECTION, or NIL when nothing is that way.

DIRECTION is :LEFT, :RIGHT, :UP or :DOWN and the rectangles come from the group's own
layout, so the answer follows what is on screen rather than the order the frames were
made in.  Only a frame that lies beyond FRAME along that axis and overlaps it across it
is a neighbour: the window above a stack is the one in the same column, not the tall
master whose middle happens to be nearer.  Of those, the nearest along the axis wins and
among equals the nearest across.  TILED true considers only the frames of the group's
tree, which is what a swap needs: a floating frame has no slot to give.  Returns the
frame, or NIL."
  (let* ((area (workspace-area group))
         (rects (workspace-frame-rects group (first area) (second area)
                                       (third area) (fourth area)))
         (origin (find frame rects :key #'first :test #'eq)))
    (when origin
      (let* ((ox (second origin)) (oy (third origin))
             (ow (fourth origin)) (oh (fifth origin))
             (centre-x (+ ox (floor ow 2)))
             (centre-y (+ oy (floor oh 2)))
             (best nil) (best-along nil) (best-across nil))
        (dolist (entry rects)
          (unless (eq (first entry) frame)
            (when (or (not tiled)
                      (member (first entry) (workspace-tiled-frames group) :test #'eq))
              (let* ((x (second entry)) (y (third entry))
                     (width (fourth entry)) (height (fifth entry))
                     (other-x (+ x (floor width 2)))
                     (other-y (+ y (floor height 2)))
                     (along (ecase direction
                              (:left (- centre-x other-x))
                              (:right (- other-x centre-x))
                              (:up (- centre-y other-y))
                              (:down (- other-y centre-y))))
                     (across (if (member direction '(:left :right))
                                 (abs (- centre-y other-y))
                                 (abs (- centre-x other-x))))
                     (overlaps
                       (if (member direction '(:left :right))
                           (> (min (+ oy oh) (+ y height)) (max oy y))
                           (> (min (+ ox ow) (+ x width)) (max ox x)))))
                (when (and (plusp along) overlaps
                           (or (null best)
                               (< along best-along)
                               (and (= along best-along) (< across best-across))))
                  (setf best (first entry)
                        best-along along
                        best-across across))))))
        best))))

(defun focus-window (&key (direction :next) (compositor *compositor*))
  "Focus a neighbouring client of the current group and return it.

DIRECTION is :NEXT (the default) or :PREVIOUS, which walks the group's windows in
layout order and wraps at either end, so two keys visit every window without a separate
first or last command; or it is :LEFT, :RIGHT, :UP or :DOWN, which picks the window
whose frame is nearest in that direction on screen, and answers NIL when there is
nothing that way.  A client that is a tab beside the focused one becomes the frame's
shown tab, so the order forms are also how tabs are cycled.  The window is raised with
its popups, takes the keyboard, and a frame is requested.  Returns the focused window, or
NIL when the group has none."
  (let ((workspace (current-workspace compositor)))
    (when workspace
      (if (member direction '(:left :right :up :down))
          (let* ((current (workspace-focused workspace))
                 (frame (and current (workspace-frame-of workspace current)))
                 (other (and frame (frame-in-direction workspace frame direction)))
                 (target (and other (or (frame-shown-client other)
                                        (first (frame-stack other))))))
            (and target
                 (let ((node (scene-node target)))
                   (when node (cf:raise-window-with-popups compositor node)))
                 (focus-change workspace target compositor)))
          (let ((windows (workspace-live-windows workspace)))
            (when windows
              (let* ((current (workspace-focused workspace))
                     (index (or (position current windows :test #'eq) 0))
                     (step (ecase direction (:next 1) (:previous -1)))
                     (target (nth (mod (+ index step) (length windows)) windows)))
                (let ((node (scene-node target)))
                  (when node (cf:raise-window-with-popups compositor node)))
                (focus-change workspace target compositor))))))))

(defun focus-next-window (&optional (compositor *compositor*))
  "Focus the next window of the current group and return it.

COMPOSITOR defaults to *COMPOSITOR*.  This is the command a binding calls; it is the
same path as FOCUS-WINDOW with :DIRECTION :NEXT."
  (focus-window :direction :next :compositor compositor))

(defun focus-previous-window (&optional (compositor *compositor*))
  "Focus the previous window of the current group and return it.

COMPOSITOR defaults to *COMPOSITOR*.  This is the command a binding calls; it is the
same path as FOCUS-WINDOW with :DIRECTION :PREVIOUS."
  (focus-window :direction :previous :compositor compositor))

(defun move-window (&key (direction :left) (compositor *compositor*))
  "Swap the focused window's frame with the neighbouring frame in DIRECTION; return it.

DIRECTION is :LEFT, :RIGHT, :UP or :DOWN.  Only the tiled frames of the current group
take part: a floating frame has no slot in the tree to exchange -- MOVE-FLOATING moves
one by pixels -- and a window that is minimized or in the scratchpad is in no frame at
all.  The two frames trade places, so tabs and a maximized state travel with the window,
and the keyboard stays where it was, so pressing the key again moves the same window
further.  Returns the window, or NIL when there was nothing that way to swap with."
  (let* ((group (current-workspace compositor))
         (window (and group (workspace-focused group)))
         (frame (and window (workspace-frame-of group window))))
    (when (and frame (member frame (workspace-tiled-frames group) :test #'eq))
      (let ((other (frame-in-direction group frame direction :tiled t)))
        (when other
          (setf (workspace-frames group)
                (container-swap-frames (workspace-frames group) frame other))
          (apply-layout compositor)
          (when (fboundp 'maybe-warp-focused-window)
            (funcall 'maybe-warp-focused-window compositor window))
          window)))))

(defun consume-frame (&key group (compositor *compositor*))
  "Move the focused frame into the column before it, in a scrolling group.

GROUP is a workspace, its name or number, or NIL for the focused output's workspace, and
the frame that moves is the one holding the focused client.  The screen is laid out again and the frame
is returned, or NIL when the frame is already in the first column (there is nothing to
consume into) or the group's layout is not scrolling.  Expelling is the other direction;
together they are how a stack of windows becomes a row of columns and back."
  (let ((group (or (group-designator group compositor)
                   (current-workspace compositor))))
    (when (and group (typep (workspace-effective-layout group) 'scrolling))
      (let ((frame (scrolling-consume-frame group)))
        (when frame
          (apply-layout compositor))
        frame))))

(defun expel-frame (&key group (compositor *compositor*))
  "Give the focused frame a column of its own, after its column, in a scrolling group.

GROUP is a workspace, its name or number, or NIL for the focused output's workspace.  The
focused client's frame leaves its column and becomes the next one, so a stack walks out
to the right; a
frame already alone in its column is left alone and NIL is returned.  The screen is laid
out again and the frame is returned, or NIL when nothing moved."
  (let ((group (or (group-designator group compositor)
                   (current-workspace compositor))))
    (when (and group (typep (workspace-effective-layout group) 'scrolling))
      (let ((frame (scrolling-expel-frame group)))
        (when frame
          (apply-layout compositor))
        frame))))

(defun resize-column (delta &key group (compositor *compositor*))
  "Widen (positive DELTA pixels) or narrow GROUP's scrolling columns.

GROUP is a workspace, its name or number, or NIL for the focused output's workspace.  The
width is stored as the workspace's own :COLUMN-WIDTH setting, so the other workspaces of
the output keep theirs (D148); the value is clamped by ADJUST-COLUMN-WIDTH, which this is
the binding-shaped name for -- a key passes a delta and the focused workspace, not a
workspace and a delta.  Returns the new width."
  (adjust-column-width (or (group-designator group compositor)
                           (current-workspace compositor))
                       delta))

(defun adjust-master-ratio (delta &key group (compositor *compositor*))
  "Change the master share of GROUP's workspace by DELTA and return the new ratio.

GROUP is a workspace, its name or number, or NIL for the focused output's workspace.
The ratio is stored as the workspace's own :MASTER-RATIO setting (D152), so a binding that
widens the master column in one workspace leaves the others alone.  It is clamped to 0.1 to 0.9, the
range a master-and-stack layout accepts, and takes effect on the next layout, which a
command that has just run is about to do.  Returns the new ratio."
  (let* ((group (or (group-designator group compositor)
                    (current-workspace compositor)))
         (layout (workspace-effective-layout group))
         (current (or (workspace-layout-setting group :master-ratio)
                      (and (typep layout 'master-stack) (master-ratio layout))
                      0.55))
         (new (coerce (max 0.1 (min 0.9 (+ current delta))) 'single-float)))
    (setf (workspace-layout-setting group :master-ratio) new)
    (apply-layout compositor)
    new))

(defun rotate-frame (&key (direction :next) (compositor *compositor*))
  "Show the next or previous tab of the focused client's frame and return the client.

DIRECTION is :NEXT or :PREVIOUS.  A frame with one client rotates to itself, so the
command is a no-op there rather than an error.  Returns NIL when the focused workspace
has no focused client."
  (let* ((workspace (current-workspace compositor))
         (client (and workspace (workspace-focused workspace))))
    (when (and client workspace)
      (let ((shown (workspace-rotate-frame
                    workspace :direction direction
                    :wrap (workspace-tab-option workspace :wrap-focus compositor))))
        (when shown
          (focus-change workspace (and (live-window-p shown) shown) compositor)
          shown)))))

(defun quit (&optional (compositor *compositor*))
  "Ask COMPOSITOR to stop at the end of the current cycle.

COMPOSITOR defaults to *COMPOSITOR*.  Returns true: the stop is a request queued for
the reactor, not a synchronous teardown, so the loop unwinds through the same path a
signal takes."
  (when compositor
    (cf:stop-compositor compositor))
  t)

;;; ---------------------------------------------------------------------------
;;; Keys
;;; ---------------------------------------------------------------------------

(defun install-keybindings (compositor)
  "Install rattoon's default bindings and return COMPOSITOR.

Alt+Escape stops the compositor.  Alt+j and Alt+k focus the next and previous window.
Alt along with a digit from 1 to 9 shows that workspace.  The workspace bindings stop at
the number of workspaces the focused output actually has, so a key that would name a
workspace nobody created is never bound.  Alt+Tab is left to the framework's window
switcher;
the tab command (ROTATE-FRAME) is a function a configuration binds, not a default,
because which frames are tabbed is a user's structure and not a policy this file can
guess."
  (cf:add-keybinding compositor "Escape"
                     (lambda () (cf:stop-compositor compositor))
                     :modifiers input:+modifier-mod1+
                     :description "quit")
  (cf:add-keybinding compositor "j"
                     (lambda () (focus-window :direction :next :compositor compositor))
                     :modifiers input:+modifier-mod1+
                     :description "focus next window")
  (cf:add-keybinding compositor "k"
                     (lambda () (focus-window :direction :previous :compositor compositor))
                     :modifiers input:+modifier-mod1+
                     :description "focus previous window")
  ;; Maximize is a frame's state and minimize takes a window out of the arrangement;
  ;; both need a default way in and out, because a key that hides a window with no key
  ;; to bring it back is worse than no key at all.
  (cf:add-keybinding compositor "m"
                     (lambda () (toggle-maximized-window compositor))
                     :modifiers input:+modifier-mod4+
                     :description "maximize or restore the frame")
  (cf:add-keybinding compositor "n"
                     (lambda () (minimize-focused-window compositor))
                     :modifiers input:+modifier-mod4+
                     :description "minimize the focused window")
  (cf:add-keybinding compositor "n"
                     (lambda () (unminimize-window :compositor compositor))
                     :modifiers (logior input:+modifier-mod4+ input:+modifier-shift+)
                     :description "bring back the last minimized window")
  ;; Closing asks and killing ends the connection; the second is on a chord of its own
  ;; because it takes every window the client owns, not only the one that was focused.
  (cf:add-keybinding compositor "q"
                     (lambda () (close-window :compositor compositor))
                     :modifiers (logior input:+modifier-mod4+ input:+modifier-shift+)
                     :description "close the focused window")
  (cf:add-keybinding compositor "x"
                     (lambda () (kill-window :compositor compositor))
                     :modifiers (logior input:+modifier-mod4+ input:+modifier-shift+)
                     :description "kill the focused window's client")
  (cf:add-keybinding compositor "minus"
                     (lambda () (scratchpad-toggle compositor))
                     :modifiers input:+modifier-mod4+
                     :description "show or hide the scratchpad")
  (cf:add-keybinding compositor "minus"
                     (lambda () (move-window-to-scratchpad compositor))
                     :modifiers (logior input:+modifier-mod4+ input:+modifier-shift+)
                     :description "move the focused window to the scratchpad")
  (let ((output (or (focused-output compositor)
                    (first (compositor-outputs compositor)))))
    (loop for workspace across (and output (output-workspaces output))
          for number = (workspace-number workspace)
          when (and number (<= 1 number 9))
            do (let ((workspace workspace))
                 (cf:add-keybinding compositor (format nil "~D" number)
                                    (lambda ()
                                      (switch-workspace workspace :compositor compositor))
                                    :modifiers input:+modifier-mod1+
                                    :description (format nil "workspace ~D" number)))))
  compositor)

;;; ---------------------------------------------------------------------------
;;; The loop
;;; ---------------------------------------------------------------------------

(defun prune-workspaces (&optional (compositor *compositor*))
  "Drop clients that have been destroyed or unmapped from every workspace.

The framework prunes its scene during the render pass, so a closed window is gone from
the draw list but still in the workspace that placed it.  This is the matching half: a
workspace that remembered a dead surface would keep a slot for it, and the layout would
leave a hole where a window used to be.  Every workspace is checked, because a group
client may be in several at once.  Returns true when something was removed."
  (let ((removed nil))
    (dolist (output (compositor-outputs compositor))
      (dolist (workspace (coerce (output-workspaces output) 'list))
        (dolist (window (copy-list (workspace-windows workspace)))
          (unless (or (live-window-p window) (awaiting-first-frame-p window))
            (workspace-remove-window workspace window)
            (setf removed t)))
        (dolist (window (copy-list (workspace-minimized workspace)))
          (unless (or (live-window-p window) (awaiting-first-frame-p window))
            (setf (workspace-minimized workspace)
                  (remove window (workspace-minimized workspace) :test #'eq)
                  removed t))))
      (when (plusp (output-prune-workspaces output compositor))
        (setf removed t)))
    ;; A scratchpad window is in no group, so the loop above never sees it; a closed one
    ;; would otherwise stay on the list and be offered again.
    (when (prune-dead-scratchpad-windows compositor)
      (setf removed t))
    (prune-dialog-shades compositor)
    removed))

;;; ---------------------------------------------------------------------------
;;; The framework's placement question
;;; ---------------------------------------------------------------------------

(defmethod cf:initial-window-size ((compositor rattoon-compositor) surface)
  "The size SURFACE's window is about to be given, so its first buffer is that size.

The window is placed here, before the client has drawn: ON-NEW-TOPLEVEL puts it in a frame
and the layout asks its client for the slot's content size, so the pending configure *is*
the answer -- the same number the window would be resized to one round trip later (D246).
Placing it first is what makes this the truth rather than a prediction; answering it is
what makes a terminal appear once, at its slot, instead of at 1011x663 and then at its
slot.

The size is read from the configure rather than recomputed from the frame: a frame's
content rectangle is the decoration's answer and the configure is what the client was
told, and a second derivation here would be a second truth about the same number.
Answers NIL -- \"no opinion\", so the client chooses and the window is placed when it maps
-- for a window that has no toplevel and for one the layout did not place."
  (when (null (cf:surface-scene-node surface))
    (cf:ensure-scene-node compositor surface))
  (let ((toplevel (window-toplevel surface)))
    (when toplevel
      (srv:toplevel-wanted-size toplevel))))

(defmethod cf:on-new-toplevel ((compositor rattoon-compositor) surface)
  "Put a newly mapped window where the configuration's rules say, or in the current workspace.

With no matching rule the window joins the frame the current workspace is set up to
fill -- an empty frame the user focused, or a new one by the layout's rule -- is raised
and takes the keyboard.  A window that maps while its workspace is hidden is placed by
that workspace when it is next shown.  A matching rule may name another output,
workspace, layout or floating placement (PLACE-NEW-WINDOW).  Returns its scene node."
  (let ((node (call-next-method)))
    ;; The window belongs to the output the framework put it on -- the one under the
    ;; pointer -- so that is the output whose workspace it joins and whose layout
    ;; arranges it.  A rule may still name another output or workspace, and does.
    (let ((output (and (cf:surface-output surface)
                       (find (cf:surface-output surface) (compositor-outputs compositor)
                             :key #'output-framework))))
      (when output (setf (focused-output compositor) output)))
    (when (current-workspace compositor)
      ;; Raised first: placement syncs the frame's chrome, and the border is drawn above
      ;; the client, so a raise afterwards would leave the border behind it.
      (let ((shown (scene-node surface)))
        (when shown (cf:raise-window-with-popups compositor shown)))
      (place-new-window compositor surface)
      (let ((shown (scene-node surface)))
        (when shown
          (setf (scene:node-visible-p shown)
                (not (scratchpad-hidden-window-p surface compositor)))))
      (maybe-animate-window-open compositor surface)
      (attach-dialog-shade compositor surface)
      (cf:request-frame compositor)
      (when (fboundp 'maybe-warp-opened-window)
        (funcall 'maybe-warp-opened-window compositor surface)))
    node))

(defmethod srv:toplevel-decoration-mode-answer ((surface cf:cf-surface) toplevel requested)
  "Answer a decoration negotiation from COMPOSITOR's session, not from the request.

A session whose decoration section says :CLIENT-SIDE expects its clients to draw their own
chrome, so every window is told :CLIENT-SIDE whatever it asked for -- the protocol allows
the compositor to answer something else, and a client that asked for server-side
decorations and was answered client-side draws them, because every toolkit that asks also
knows how.  A session that says :PREFER-NO-CSD asks every window for server-side
decorations instead unless :CLIENT-SIDE was also set, which keeps precedence.  Otherwise
the default applies: agree with the client.  Returns the mode to configure."
  (declare (ignore toplevel))
  (let ((compositor (cf:surface-compositor surface)))
    (cond
      ((and compositor (compositor-client-side-decorations compositor)) :client-side)
      ((and compositor (compositor-prefer-no-csd compositor)) :server-side)
      (t (call-next-method)))))

(defun answer-decoration-modes (compositor)
  "Configure every negotiated decoration again from COMPOSITOR's current policy.

Applying a configuration that changes the session's decoration expectation has to reach
the windows already on screen: their clients negotiated once, and a client keeps drawing
what it was told.  Each decoration is answered through the same policy the protocol asks,
which also lays its frame out again, so a window that gains or loses the compositor's bar
gets the row back or gives it up.  Returns how many windows were answered."
  (let ((answered 0))
    (dolist (surface (cf:compositor-surfaces compositor))
      (let* ((shell (srv:surface-shell-surface surface))
             (toplevel (and shell (srv:xdg-surface-role shell))))
        (when (typep toplevel 'srv:xdg-toplevel)
          (let ((decoration (srv:xdg-toplevel-decoration toplevel)))
            (when (and decoration (not (srv:resource-destroyed-p decoration)))
              (srv:configure-decoration
               decoration
               (srv:toplevel-decoration-mode-answer
                surface toplevel (srv:xdg-toplevel-decoration-mode toplevel)))
              (incf answered))))))
    answered))

(defmethod srv:toplevel-decoration-mode-changed ((surface cf:cf-surface) toplevel mode)
  "A client has asked for server-side or client-side decorations: lay the frame out again.

The bar the frame draws and the rectangle its client occupies both depend on the answer,
so the screen is laid out again rather than only redrawn: a client that switches to its
own header bar gains the row the compositor's bar was using, and a client that switches
back loses it.  The client sees the new size in the configure that layout sends.  TOPLEVEL
and MODE describe what changed; the window is what identifies the frame."
  (declare (ignore toplevel mode))
  (prog1 (call-next-method)
    (let ((compositor *compositor*))
      (when compositor
        (let ((frame (window-frame surface compositor)))
          (when frame
            (setf (frame-decoration frame) (decoration-for-window surface compositor))
            (apply-layout compositor)))))))

(defmethod cf:on-surface-commit ((compositor rattoon-compositor) surface)
  "Redraw the bar of SURFACE's frame, and put the window back if its geometry moved.

A title or an application id is set on the toplevel and arrives with a commit, and the
bar is the thing that says it.  A client's window geometry can arrive with a commit too,
and the node was placed from the geometry the client had then, so the position is
reconciled with the frame's content origin as well.  Only the window's own frame is
drawn again; whether the rest of the screen changed is the scene's diff to decide.

A window's first mapped commit is also where the framework gives the newly mapped window
the keyboard when its role asks for it, and that is a focus change no command makes: the
group's model and the chrome follow it here, so the frame the keyboard has just entered
wears the active colours and, in a scrolling strip, the columns are laid out around it
(D247).  Returns the framework's answer."
  (let* ((seat (cf:compositor-seat compositor))
         (keyboard (and seat (srv:seat-keyboard-focus seat)))
         (front (first (cf:compositor-focus-stack compositor)))
         (result (progn
                   (sync-surface-client-blur compositor surface)
                   (call-next-method)))
         (frame (window-frame surface compositor))
         (group (and frame (frame-workspace frame compositor)))
         (nodes (and frame (frame-decoration-nodes frame)))
         (drawn-active (and nodes (frame-decoration-nodes-active nodes))))
    (when frame
      ;; An in-flight layout or workspace animation owns the frame's geometry;
      ;; re-syncing it to the layout's final rectangle on every client commit would jump
      ;; the window for one refresh in the middle of the motion (D254, D356).  A
      ;; workspace transition owns both the outgoing and incoming workspaces' nodes and
      ;; chrome until its finish, so a commit from a terminal redrawing on focus or on a
      ;; suspension change cannot snap the old workspace back to its rest rectangle and
      ;; flash it over the new one.  The client's window-geometry clip is not part of
      ;; that motion: the commit answering the resize configure carries the new
      ;; geometry, and the node must follow it or the wider buffer is clipped to the old
      ;; width for good after the animation ends (D254).
      (if (or (and group
                   (member group (compositor-transition-groups compositor)
                           :test #'eq))
              (find-if (lambda (animation)
                         (equal (slot-value animation 'key)
                                (list :layout-frame frame)))
                       (compositor-animations compositor)))
          (sync-window-geometry-clip surface frame)
          (progn
            (resync-frame-decoration frame compositor)
            (resync-window-position surface frame compositor)))
      ;; The commit is the client's answer to the last configure, and it is the only
      ;; moment the two sizes can be compared.  A client that has not taken the size
      ;; is asked once more (RETRY-TOPLEVEL-SIZE says why, and what bounds it).
      (retry-toplevel-size surface frame)
      (maybe-animate-window-open compositor surface))
    ;; A window that maps takes the keyboard inside SURFACE-COMMITTED, before this
    ;; method runs, and that is a focus change no command makes: the group's model and
    ;; the chrome follow it here -- the newly mapped window's frame wears the active
    ;; colours and, in a scrolling strip, the columns are laid out around the focus
    ;; (D247).  A commit that leaves everything in step costs nothing: the chrome's
    ;; recorded ACTIVE and the focus stack's front already agree.
    (when (and frame (eq keyboard surface)
               (or (not (and group (eq (workspace-focused group) surface)))
                   (not (eq (eq surface front) (and drawn-active t)))))
      (reconcile-focus compositor))
    result))

;;; ---------------------------------------------------------------------------
;;; Configuring outputs, rules and workspace declarations
;;; ---------------------------------------------------------------------------
;;
;; These setters change the running compositor.  A screen's size, a window rule, a
;; layer rule and a workspace declaration are values on the compositor or the output;
;; declarations replace the built-in default and update existing workspace objects.

(defun output-connector-modes (output)
  "The modes OUTPUT's connector advertises, or NIL when it has no card connector."
  (let* ((screen (output-screen output))
         (device (and screen (vt:vt-output-device screen)))
         (name (and screen (vt:vt-output-connector-name screen)))
         (inventory (and device (ignore-errors (drm:drm-inventory device))))
         (connector (and inventory name (drm:drm-inventory-connector inventory name))))
    (and connector (copy-list (drm:drm-connector-modes connector)))))

(defun output-mode-choice (modes kind)
  "The advertised mode of MODES KIND asks for, or NIL.

`:highest-refresh` picks the highest refresh rate, then the most pixels, then the name;
`:highest-resolution` picks the most pixels, then the highest refresh, then the name."
  (let ((best nil))
    (dolist (mode modes best)
      (when (or (null best)
                (let ((area-a (* (drm:drm-mode-hdisplay mode)
                                 (drm:drm-mode-vdisplay mode)))
                      (area-b (* (drm:drm-mode-hdisplay best)
                                 (drm:drm-mode-vdisplay best)))
                      (refresh-a (drm:drm-mode-refresh-milli-hz mode))
                      (refresh-b (drm:drm-mode-refresh-milli-hz best)))
                  (cond
                    ((eq kind :highest-refresh)
                     (cond ((/= refresh-a refresh-b) (> refresh-a refresh-b))
                           ((/= area-a area-b) (> area-a area-b))
                           (t (string< (drm:drm-mode-name mode)
                                       (drm:drm-mode-name best)))))
                    (t
                     (cond ((/= area-a area-b) (> area-a area-b))
                           ((/= refresh-a refresh-b) (> refresh-a refresh-b))
                           (t (string< (drm:drm-mode-name mode)
                                       (drm:drm-mode-name best))))))))
        (setf best mode)))))

(defun output-refresh-in-hz (mode)
  "MODE's refresh rate in hertz as an exact rational, or NIL when unknown."
  (let ((milli (drm:drm-mode-refresh-milli-hz mode)))
    (and (plusp milli) (/ milli 1000))))

(defun resolve-output-mode-spec (output spec scale)
  "Resolve output mode SPEC for OUTPUT at SCALE to a plist, or NIL.

A `:size` spec is already in layout coordinates and keeps its optional refresh.  A
`:highest-refresh` or `:highest-resolution` spec asks OUTPUT's card connector for its
advertised modes and turns the chosen physical mode into a layout size at SCALE; an
output with no connector or no advertised modes keeps its current mode and answers NIL."
  (case (getf spec :kind)
    (:size
     (list :width (getf spec :width) :height (getf spec :height)
           :refresh (getf spec :refresh)))
    ((:highest-refresh :highest-resolution)
     (let ((modes (output-connector-modes output))
           (kind (getf spec :kind)))
       (when modes
         (let ((mode (output-mode-choice modes kind)))
           (when mode
             (multiple-value-bind (width height)
                 (layout-size-for-mode (drm:drm-mode-hdisplay mode)
                                       (drm:drm-mode-vdisplay mode)
                                       scale)
               (list :width width :height height
                     :refresh (output-refresh-in-hz mode))))))))))

(defun output-mode-spec-text (spec)
  "SPEC as a short human-readable description for a log line."
  (case (getf spec :kind)
    (:size
     (let ((refresh (getf spec :refresh)))
       (if refresh
           (format nil "~Dx~D@~A" (getf spec :width) (getf spec :height)
                   (if (integerp refresh) refresh (float refresh 1d0)))
           (format nil "~Dx~D" (getf spec :width) (getf spec :height)))))
    (:highest-refresh ":highest-refresh")
    (:highest-resolution ":highest-resolution")
    (t (format nil "~S" spec))))

(defun apply-output-settings-to (compositor output options)
  "Give OUTPUT the mode, scale, position, enabled and display-feature OPTIONS name.

Returns true when something changed.  A mode is the size in layout coordinates and the
scale how many device pixels each of them is, so a 4K panel at scale 2 asks for the
1920x1080 layout on its own 3840x2160 mode.  `:mode` may also carry a refresh rate or
name `:highest-refresh` / `:highest-resolution` when the connector advertises modes.  A
mode the card does not offer is logged and the screen keeps the one it has.  `:position`
is an `(X Y)` pair in logical coordinates and wins over the automatic left-to-right
placement; `:enabled` toggles whether the output is drawn while keeping its workspaces
and windows; `:focus-at-startup` is read once when the session starts.  `:vrr` chooses the
output's variable refresh policy and programs adaptive sync through the framework
output's backend hook; `:tearing` and `:direct-scanout` set the framework output's
per-frame gates, defaulting to true so a configuration that does not mention them keeps
rattoon's behaviour.  :default-layout sets the output's own layout default (the spec
OUTPUT-EFFECTIVE-DEFAULT-LAYOUT-SPEC reads) and re-gives it to workspaces without an
explicit layout (D343).  Mode, scale and position go through SET-OUTPUT-GEOMETRY, so a
configured output and a screen that just came back from a cable share the one geometry
path (D292)."
  (let ((changed nil)
        (scale (getf options :scale))
        (mode (getf options :mode))
        (position (and (member :position options) (getf options :position))))
    (when (member :enabled options)
      (let ((wanted (and (getf options :enabled) t)))
        (unless (eq wanted (output-enabled-p output))
          (setf (output-enabled-p output) wanted)
          (setf changed t)
          (when (output-framework output)
            (cf:request-frame compositor)))))
    (let* ((current-scale (output-scale output))
           (scale-changed (and scale (/= scale current-scale)))
           (target-scale (or scale current-scale))
           (resolved (when mode
                       (resolve-output-mode-spec output mode target-scale)))
           (wants-geometry (or resolved scale-changed)))
      (when (and mode (null resolved))
        (srv:log-message
         :info "config: ~A has no advertised mode for ~A; the screen keeps its mode"
         (output-name output) (output-mode-spec-text mode)))
      (cond
        (wants-geometry
         (unless (set-output-geometry output
                                      :x (first position)
                                      :y (second position)
                                      :scale scale
                                      :width (and resolved (getf resolved :width))
                                      :height (and resolved (getf resolved :height))
                                      :refresh (and resolved (getf resolved :refresh)))
           (srv:log-message
            :warn "config: ~A offers no ~A mode; the screen keeps the one it has"
            (output-name output) (output-mode-spec-text mode)))
         (setf changed t))
        (position
         (let ((new-x (first position))
               (new-y (second position)))
           (unless (and (= new-x (output-x output))
                        (= new-y (output-y output)))
             (set-output-geometry output :x new-x :y new-y)
             (setf changed t))))))
    (let ((framework (output-framework output)))
      (when framework
        (let ((tearing (if (member :tearing options)
                           (and (getf options :tearing) t)
                           t)))
          (unless (eq tearing (cf:output-tearing-allowed-p framework))
            (setf (cf:output-tearing-allowed-p framework) tearing)
            (setf changed t)))
        (let ((scanout (if (member :direct-scanout options)
                           (and (getf options :direct-scanout) t)
                           t)))
          (unless (eq scanout (cf:output-direct-scanout-allowed-p framework))
            (setf (cf:output-direct-scanout-allowed-p framework) scanout)
            (setf changed t)))
        (when (update-output-vrr-policy compositor output)
          (setf changed t))))
    ;; Per-output workspace stepping and overview policy.  :CYCLIC-WORKSPACES and
    ;; :WORKSPACE-AXIS are remembered on the output, with BEGIN-CONFIGURATION restoring
    ;; rattoon's defaults when a reload omits them.  The workspace set itself is declared
    ;; with DEFINE-WORKSPACE rather than an output-level floor.
    (when (member :cyclic-workspaces options)
      (let ((wanted (and (getf options :cyclic-workspaces) t)))
        (unless (and (output-cyclic-workspaces-explicit-p output)
                     (eq wanted (output-cyclic-workspaces output)))
          (setf (output-cyclic-workspaces output) wanted
                (output-cyclic-workspaces-explicit-p output) t)
          (setf changed t))))
    (when (member :workspace-axis options)
      (let ((wanted (getf options :workspace-axis)))
        (unless (eq wanted (output-workspace-axis output))
          (setf (output-workspace-axis output) wanted)
          (setf changed t))))
    ;; Per-output default layout (D343).  A later session default keeps the output's own
    ;; default in force, and a workspace's explicit layout is left alone by both.
    (when (member :default-layout options)
      (let ((wanted (getf options :default-layout)))
        (unless (equal wanted (output-default-layout-spec output))
          (setf (output-default-layout-spec output)
                (and wanted (copy-list wanted)))
          (setf changed t)
          (apply-default-layout-to-output output compositor))))
    (when changed
      (relayout-outputs compositor))
    changed))

(defun configure-output (name &rest options)
  "Set the screen called NAME's options: geometry, enabled state and display features.

    (configure-output \"eDP-1\" :mode \"1920x1200\" :scale 1)
    (configure-output \"HDMI-A-1\" :scale 3/2)
    (configure-output \"HDMI-A-1\" :mode \"1920x1080@144\" :position '(0 0))
    (configure-output \"eDP-1\" :mode :highest-refresh :enabled nil)

MODE may be a string such as \"1920x1200\" or \"1920x1200@60\", a list such as
(1920 1200), or a mode keyword: :highest-refresh or :highest-resolution picks from the
modes a card connector advertises.  SCALE may be fractional (3/2, 1.5, or a string of
either), which is how a 4K panel gets a 2560x1440 layout: :mode is then the layout size,
and the card's mode is what that multiplies out to.  :POSITION is an (X Y) pair in
logical coordinates; an output without one is placed left to right.  :ENABLED NIL stops
drawing the output while keeping its workspaces and windows.  :FOCUS-AT-STARTUP t moves the
pointer to that output's centre when the session starts.  :VRR is one of :disabled (the
default), :always, :fullscreen (the groups the output shows) or :fullscreen-any (any
group on the output, shown or not); :ADAPTIVE-SYNC t and NIL are kept as aliases for
:always and :disabled, and :VRR wins when both are given.  :TEARING and :DIRECT-SCANOUT
are booleans, both true by default: :TEARING gates the client's wp_tearing_control
request for this output, and :DIRECT-SCANOUT NIL makes the VT backend composite instead
of scanning a fullscreen client's buffer straight to the plane.  :TRANSFORM is not
accepted yet: the framework records a transform but does not rotate rendered pixels.
Workspace declarations for this output pass :output NAME to DEFINE-WORKSPACE;
there is no output-level workspace floor.  :CYCLIC-WORKSPACES wraps or clamps workspace
stepping and :WORKSPACE-AXIS is :vertical or :horizontal for the overview.  The
settings are remembered for a screen with that name that appears later.
:DEFAULT-LAYOUT names the layout workspaces on this output start with, ahead of the
session's SET-DEFAULT-LAYOUT: a layout name such as :dwindle, or a list
`(:scrolling :default-extent-fraction 1/2)` carrying its options (D343).  A workspace's
own :layout declaration, SET-WORKSPACE-LAYOUT or SET-LAYOUT always wins over both
defaults; NIL clears the output's default and returns its workspaces to the session
default."
  (let* ((compositor (config-compositor))
         (name (config-name-string name :downcase t))
         (options (copy-list options))
         (mode (getf options :mode))
         (scale (getf options :scale)))
    (let ((vrr-given (member :vrr options))
          (alias-given (or (member :adaptive-sync options)
                           (member :adaptive-sync-p options))))
      (when alias-given
        (let ((value (if (member :adaptive-sync options)
                         (getf options :adaptive-sync)
                         (getf options :adaptive-sync-p))))
          (remf options :adaptive-sync-p)
          (remf options :adaptive-sync)
          (unless vrr-given
            (setf (getf options :vrr) (if value :always :disabled)))))
      (when vrr-given
        (let ((parsed (parse-vrr-policy-value (getf options :vrr))))
          (unless parsed
            (error "~S is not a VRR policy; write :disabled, :always, :fullscreen or :fullscreen-any"
                   (getf options :vrr)))
          (setf (getf options :vrr) parsed))))
    (when mode
      (let ((parsed (parse-output-mode-value mode)))
        (unless parsed
          (error "~S is not an output mode; write WIDTHxHEIGHT[@HZ], (WIDTH HEIGHT), :highest-refresh or :highest-resolution"
                 mode))
        (setf (getf options :mode) parsed)))
    (when scale
      (let ((parsed (parse-scale-value scale)))
        (unless parsed
          (error "~S is not a scale; write a positive number such as 2, 3/2 or 1.5"
                 scale))
        (setf (getf options :scale) parsed)))
    (when (member :position options)
      (let ((position (getf options :position)))
        (unless (and (config-proper-list-p position)
                     (= (length position) 2)
                     (every #'integerp position))
          (error ":position must be a list of two integers (X Y), not ~S" position))
        (setf (getf options :position) (copy-list position))))
    (when (member :enabled options)
      (setf (getf options :enabled) (and (getf options :enabled) t)))
    (when (member :focus-at-startup options)
      (setf (getf options :focus-at-startup)
            (and (getf options :focus-at-startup) t)))
    (when (member :tearing options)
      (setf (getf options :tearing) (and (getf options :tearing) t)))
    (when (member :direct-scanout options)
      (setf (getf options :direct-scanout)
            (and (getf options :direct-scanout) t)))
    (when (member :min-workspaces options)
      (error ":min-workspaces was removed; declare persistent workspaces with DEFINE-WORKSPACE instead"))
    (when (member :cyclic-workspaces options)
      (setf (getf options :cyclic-workspaces)
            (and (getf options :cyclic-workspaces) t)))
    (when (member :workspace-axis options)
      (let ((axis (parse-workspace-axis-value (getf options :workspace-axis))))
        (unless axis
          (error ":workspace-axis must be :vertical or :horizontal, not ~S"
                 (getf options :workspace-axis)))
        (setf (getf options :workspace-axis) axis)))
    (when (member :default-layout options)
      (setf (getf options :default-layout)
            (parse-output-default-layout-value (getf options :default-layout)
                                               compositor)))
    (when (member :transform options)
      (error ":transform is not supported yet: the framework records a transform but does not rotate rendered pixels"))
    (let ((previous (cdr (assoc name (compositor-configured-outputs compositor)
                                :test #'string-equal))))
      (setf (compositor-configured-outputs compositor)
            (acons name (plist-merged previous options)
                   (remove name (compositor-configured-outputs compositor)
                           :key #'car :test #'string-equal))))
    (let ((output (output-named name compositor)))
      (when output
        (apply-output-settings-to compositor output
                                  (configured-output-options compositor output))))
    options))

(defun apply-startup-focus (&optional (compositor *compositor*))
  "Move the pointer to the output the configuration marked :FOCUS-AT-STARTUP, and return it.

Called once when a session's configuration has loaded, so a reload does not move the
pointer.  The first enabled output whose remembered options say :FOCUS-AT-STARTUP true
wins, and the pointer goes to its centre; no output saying so leaves the pointer where it
is.  COMPOSITOR defaults to *COMPOSITOR*."
  (let ((target (and compositor
                     (find-if (lambda (output)
                                (let ((options (configured-output-options compositor
                                                                           output)))
                                  (and (member :focus-at-startup options)
                                       (getf options :focus-at-startup)
                                       (output-enabled-p output))))
                              (compositor-outputs compositor)))))
    (when target
      (cf:inject-pointer-motion compositor
                                (+ (output-x target)
                                   (floor (output-width target) 2))
                                (+ (output-y target)
                                   (floor (output-height target) 2))))
    compositor))

(defun config-decoration-colour (value option)
  "VALUE as a decoration colour, or an error naming OPTION.

NIL means the colour is not set (the option falls back to an existing decoration
colour or draws no fill), an integer is an already-premultiplied renderer colour,
and a string must be a CSS-order colour as PARSE-COLOUR reads it."
  (cond
    ((null value) nil)
    ((integerp value) value)
    ((stringp value)
     (or (parse-colour value)
         (error "~A must be a colour string such as \"#RRGGBB\" or NIL, not ~S"
                option value)))
    (t
     (error "~A must be a colour string such as \"#RRGGBB\" or NIL, not ~S"
            option value))))

(defun config-title-bar-buttons (value)
  "VALUE as a validated title-bar button list, or an error naming :BUTTONS."
  (multiple-value-bind (buttons valid)
      (parse-title-bar-buttons-value value)
    (if valid
        buttons
        (error ":buttons must be a list of :minimize, :maximize and :close without duplicates, not ~S"
               value))))

(defun config-decoration-required-colour (value key)
  "VALUE as a required decoration colour for KEY, or an error naming KEY."
  (or (config-decoration-colour value key)
      (error ":~(~A~) must be a colour string such as \"#RRGGBB\", not ~S" key value)))

(defun config-decoration-plist (plist)
  "PLIST with a colour written as a string converted to the renderer's value.

The decoration aliases -- :SHADOW-SOFTNESS for :SHADOW-BLUR and Umbriel's :ON, :FORCED
and :OFF title bar modes -- are normalized first.  A :DRAG-OPACITY value is checked
here, so SET-DECORATION and a window rule's :DECORATION plist both refuse a value
outside 0..1 before the frame draws with it.  A :BLUR value is a non-negative radius in
layout pixels, or NIL to inherit SET-BLUR; a :SHADOW-BLUR is a non-negative softness; an
:OUTER-BORDER-WIDTH is a non-negative integer; :BAR must be a known mode,
:TITLE-ALIGN one of :LEFT, :CENTER or :RIGHT, :BUTTON-POSITION :LEFT or :RIGHT,
:BUTTONS a duplicate-free list of :MINIMIZE, :MAXIMIZE and :CLOSE,
:BUTTON-SIZE -1 or 1..128, :BUTTON-GAP 0..100, :BUTTON-PADDING -1 or 0..100,
:BUTTON-CORNER-RADIUS -1 or 0..100, :BUTTON-GLYPH :ALWAYS, :HOVER or :NEVER,
:BUTTON-GLYPH-SIZE -1 or 1..128, :BUTTON-GLYPH-STROKE -1 or 0.5..16,
:TITLE-FORMAT a string, :MAX-TABS an integer from 0 to 64, :OVERFLOW :SHRINK or :SCROLL,
:ATTACH :FRAMED, :JOINED or :NONE, :GAP an integer from -1 to 500, :BAR-POSITION :TOP,
:BOTTOM, :LEFT or :RIGHT, :TAB-BAR-PADDING an integer from 0 to 64,
:TAB-BAR-CORNER-RADIUS an integer from -1 to 100, and :CORNER-SHAPE :SMOOTH or
:CIRCULAR.  The :TAB-BAR-* colour table accepts a colour string, an integer or NIL; its
urgent entries are refused until rattoon tracks an urgency state for hidden tabs.  The
title-bar button colour keys accept colour strings or premultiplied integers."
  (let ((plist (canonical-decoration-plist plist)))
    (loop for (key value) on plist by #'cddr
          append (list key
                       (case key
                         (:drag-opacity
                          (or (parse-opacity-value value)
                              (error ":drag-opacity must be a number between 0 and 1, not ~S"
                                     value)))
                         (:blur
                          (cond ((null value) nil)
                                ((and (realp value) (not (minusp value))) value)
                                (t
                                 (error ":blur must be a non-negative number of layout pixels, not ~S"
                                        value))))
                         (:blur-optimized
                          (cond ((eq value :session) :session)
                                ((or (eq value t) (null value)) (and value t))
                                (t
                                 (error ":blur-optimized must be T, NIL or :session, not ~S"
                                        value))))
                         (:dim-behind
                          (if (and (realp value) (<= 0 value 1))
                              (float value 1d0)
                              (error ":dim-behind must be a number from 0 to 1, not ~S"
                                     value)))
                         (:outer-border-width
                          (if (and (integerp value) (not (minusp value)))
                              value
                              (error ":outer-border-width must be a non-negative integer number of layout pixels, not ~S"
                                     value)))
                         (:shadow-enabled (and value t))
                         (:shadow-blur
                          (if (and (realp value) (not (minusp value)))
                              value
                              (error ":shadow-blur (:shadow-softness alias) must be a non-negative number of layout pixels, not ~S"
                                     value)))
                         (:bar
                          (or (parse-title-bar-mode-value value)
                              (error ":bar must be one of :auto (:on), :negotiated, :always (:forced) or :never (:off), not ~S"
                                     value)))
                         (:title-align
                          (or (parse-title-align-value value)
                              (error ":title-align must be :left, :center or :right, not ~S"
                                     value)))
                         (:button-position
                          (or (parse-button-position-value value)
                              (error ":button-position must be :left or :right, not ~S"
                                     value)))
                         (:buttons (config-title-bar-buttons value))
                         (:button-size
                          (if (and (integerp value)
                                   (or (= value -1) (<= 1 value 128)))
                              value
                              (error ":button-size must be -1 or an integer from 1 to 128, not ~S"
                                     value)))
                         (:button-gap
                          (if (and (integerp value) (<= 0 value 100))
                              value
                              (error ":button-gap must be an integer from 0 to 100, not ~S"
                                     value)))
                         (:button-padding
                          (if (and (integerp value)
                                   (or (= value -1) (<= 0 value 100)))
                              value
                              (error ":button-padding must be -1 or an integer from 0 to 100, not ~S"
                                     value)))
                         (:button-corner-radius
                          (if (and (integerp value)
                                   (or (= value -1) (<= 0 value 100)))
                              value
                              (error ":button-corner-radius must be -1 or an integer from 0 to 100, not ~S"
                                     value)))
                         (:button-glyph
                          (or (parse-button-glyph-value value)
                              (error ":button-glyph must be :always, :hover or :never, not ~S"
                                     value)))
                         (:button-glyph-size
                          (if (and (integerp value)
                                   (or (= value -1) (<= 1 value 128)))
                              value
                              (error ":button-glyph-size must be -1 or an integer from 1 to 128, not ~S"
                                     value)))
                         (:button-glyph-stroke
                          (if (and (realp value)
                                   (or (= value -1) (<= 0.5 value 16)))
                              value
                              (error ":button-glyph-stroke must be -1 or a number from 0.5 to 16, not ~S"
                                     value)))
                         (:button-background (and value t))
                         (:title-bar-close
                          (config-decoration-required-colour value :title-bar-close))
                         (:title-bar-close-glyph
                          (config-decoration-required-colour value :title-bar-close-glyph))
                         (:title-bar-close-glyph-hover
                          (config-decoration-required-colour value :title-bar-close-glyph-hover))
                         (:title-bar-maximize
                          (config-decoration-required-colour value :title-bar-maximize))
                         (:title-bar-maximize-glyph
                          (config-decoration-required-colour value :title-bar-maximize-glyph))
                         (:title-bar-maximize-glyph-hover
                          (config-decoration-required-colour value :title-bar-maximize-glyph-hover))
                         (:title-bar-minimize
                          (config-decoration-required-colour value :title-bar-minimize))
                         (:title-bar-minimize-glyph
                          (config-decoration-required-colour value :title-bar-minimize-glyph))
                         (:title-bar-minimize-glyph-hover
                          (config-decoration-required-colour value :title-bar-minimize-glyph-hover))
                         (:title-format
                          (if (stringp value)
                              value
                              (error ":title-format must be a string, not ~S" value)))
                         (:max-tabs
                          (if (and (integerp value) (<= 0 value 64))
                              value
                              (error ":max-tabs must be an integer from 0 to 64, not ~S"
                                     value)))
                         (:overflow
                          (or (parse-tab-overflow-value value)
                              (error ":overflow must be :shrink or :scroll, not ~S"
                                     value)))
                         (:attach
                          (or (parse-tab-attach-value value)
                              (error ":attach must be :framed, :joined or :none, not ~S"
                                     value)))
                         (:gap
                          (if (and (integerp value) (<= -1 value 500))
                              value
                              (error ":gap must be an integer from -1 to 500, not ~S"
                                     value)))
                         (:bar-position
                          (or (parse-bar-position-value value)
                              (error ":bar-position must be :top, :bottom, :left or :right, not ~S"
                                     value)))
                         (:tab-bar-padding
                          (if (and (integerp value) (<= 0 value 64))
                              value
                              (error ":tab-bar-padding must be an integer from 0 to 64, not ~S"
                                     value)))
                         (:tab-bar-corner-radius
                          (if (and (integerp value) (<= -1 value 100))
                              value
                              (error ":tab-bar-corner-radius must be an integer from -1 to 100, not ~S"
                                     value)))
                         (:tab-bar-background
                          (config-decoration-colour value :tab-bar-background))
                         (:tab-bar-text
                          (config-decoration-colour value :tab-bar-text))
                         (:tab-bar-active
                          (config-decoration-colour value :tab-bar-active))
                         (:tab-bar-active-text
                          (config-decoration-colour value :tab-bar-active-text))
                         (:tab-bar-active-unfocused
                          (config-decoration-colour value :tab-bar-active-unfocused))
                         (:tab-bar-active-unfocused-text
                          (config-decoration-colour value :tab-bar-active-unfocused-text))
                         (:tab-bar-gap
                          (config-decoration-colour value :tab-bar-gap))
                         (:tab-bar-urgent
                          (error ":tab-bar-urgent is not supported yet: rattoon has no urgency state for hidden tabs"))
                         (:tab-bar-urgent-text
                          (error ":tab-bar-urgent-text is not supported yet: rattoon has no urgency state for hidden tabs"))
                         (:visible (and value t))
                         (:hide-when-single (and value t))
                         (:corner-shape
                          (or (parse-corner-shape-value value)
                              (error ":corner-shape must be :smooth or :circular, not ~S"
                                     value)))
                         (t
                          (if (and (stringp value) (plusp (length value))
                                   (char= (char value 0) #\#))
                              (or (parse-colour value) value)
                              value)))))))

(defun add-window-rule (&rest options)
  "Add a rule for the windows it names, and return the rule.

OPTIONS take selectors -- :app-id, :title and a :match plist with the remaining
selectors -- and placement keys :output, :workspace (a name or positive number), :float, :size,
:size-fraction, :position, :layout, :fullscreen, :maximize, :maximize-to-edges,
:focused, :pinned, :attach-to-parent, :scrolling-extent (0.1 to 4),
:scrolling-extent-px, :scrolling-column, :scrolling-column-order and
:column-display; appearance keys :opacity, :decoration, :blur, :blur-popups,
:blur-client-requests, :blur-ignore-alpha (0 to 1), :blur-optimized, :dim-behind and the
shader-effect keys :backdrop-effect, :border-effect and :window-effect (a registered
DEFINE-EFFECT name, or :off/NIL to select none) plus :border-effect-unfocused t (let the
border effect draw without focus); :block-capture t (leave the window, its sub-surfaces
and its popups out of screenshots and recordings while the screen still shows them),
:allow-shortcuts-inhibit nil (do not honour this window's keyboard-shortcuts inhibitor,
default t), :confine-pointer t (keep the pointer inside the window while it has keyboard
focus), :focus-on-activate nil (do not let an activation request focus and reveal the
window; default t), :tearing t (ask for asynchronous presentation while the window has
keyboard focus; nil vetoes the client's async request), :vrr
:disabled/:always/:fullscreen (override the output's VRR policy while the window has
keyboard focus; :fullscreen follows the window's own fullscreen state),
:windowed-fullscreen t (a client's fullscreen request keeps its ordinary slot, size and
chrome; placement :fullscreen still selects real fullscreen), :touchpad-scroll-factor
0.1..10 (multiply touchpad scrolls delivered to the window; mouse wheels are unaffected)
and :background-render t (keep drawing while hidden instead of being told its repaint is
suspended), :reapply; every other key is a layout option.  Rules are tried in the order
they were added and the first match wins, so a specific rule belongs above a general one.
A rule with :reapply t re-applies its placement keys to windows already on screen now.
A :pinned t window opens floating and pinned above normal windows; a child whose rule
sets :attach-to-parent t follows later moves of its parent.  :hdr is refused by name
until rattoon has an HDR output policy and colour subsystem (D332, D338).

    (add-window-rule :app-id \"firefox\" :workspace \"2\")
    (add-window-rule :title \"Picture-in-Picture\" :float t :size '(640 360))
    (add-window-rule :match '(:layout :scrolling :is-focused t) :opacity 0.8)
    (add-window-rule :app-id \"mpv\" :blur nil :dim-behind 1/2)
    (add-window-rule :app-id \"secret\" :block-capture t)
    (add-window-rule :app-id \"game\" :confine-pointer t :tearing t)
    (add-window-rule :app-id \"steam_app_123\" :vrr :always)
    (add-window-rule :title \"Picture-in-Picture\" :focus-on-activate nil)"
  (let* ((compositor (config-compositor))
         (normalized (normalize-window-rule-options options))
         (layout-options
           (plist-without-keys normalized
                               (append '(:app-id :title :match)
                                       +window-rule-placement-keys+)))
         (spec (config-layout-spec (getf normalized :layout) layout-options))
         (rule (copy-list normalized))
         (decoration (getf rule :decoration)))
    (when decoration
      (setf (getf rule :decoration) (config-decoration-plist decoration)))
    (when spec
      (setf (getf rule :spec) spec))
    (setf (compositor-rules compositor)
          (append (compositor-rules compositor) (list rule)))
    (reapply-window-rules compositor)
    (refresh-output-vrr-policy compositor)
    ;; A :BACKGROUND-RENDER rule changes suspension on the next frame, so ask for one.
    (cf:request-frame compositor)
    rule))

(defun add-layer-rule (&rest options)
  "Add a rule for layer surfaces and return the rule.

OPTIONS take selectors :namespace (exact string, `(:regex PATTERN ...)` or an
array of matchers), :output (connector name, matcher, or \"*\"), and a :match
plist with :namespace, :layer (the client's requested layer), :output and
:at-startup.  A rule with no selector matches nothing.  The action keys are :layer
(:background, :bottom, :top or :overlay), :exclusive (:client honors the client's
zone, :ignore draws over the layout), :hide (smart-hide for a fullscreen window),
:dim-behind (0 to 1 darkening beneath the layer on its output), :blur (whole-surface
backdrop blur), :blur-popups (descendant popups), :blur-ignore-alpha (0 to 1 alpha
threshold for rule blur), :blur-optimized and :block-capture (leave the layer and
its descendants out of screenshots and recordings).  The first matching rule wins,
as a window rule does; later rules do not merge into it (D322).

    (add-layer-rule :namespace '(:regex \"^noctalia-(bar|notification)\") :blur t)
    (add-layer-rule :match '(:layer :overlay :at-startup t) :dim-behind 1/3)
    (add-layer-rule :namespace \"notification\" :block-capture t)"
  (let* ((compositor (config-compositor))
         (rule (normalize-layer-rule-options options)))
    (setf (compositor-layer-rules compositor)
          (append (compositor-layer-rules compositor) (list rule)))
    (cf:arrange-layer-surfaces compositor)
    (refresh-layer-layout compositor)
    rule))

(defun reapply-window-rules (&optional (compositor *compositor*))
  "Move existing windows where a rule with :reapply t says they belong.

A rule is about where a new window goes, which is why adding one does not move the
windows already on screen; :reapply is the exception the file asks for.  Minimized and
hidden windows are not in a group's window list and are left where they are.  Every
placement key is re-applied with focus left alone, including floating size and
anchor, scrolling column and extent, maximize and fullscreen.  Returns how many
windows were moved."
  (let ((moved 0))
    (dolist (window (compositor-windows compositor))
      (let ((rule (matching-rule window compositor t)))
        (when (and rule (getf rule :reapply))
          (let ((workspace (rule-destination compositor rule :surface window)))
            (when workspace
              (let ((spec (getf rule :spec))
                    (display (and (option-present-p rule :column-display)
                                  (getf rule :column-display))))
                (when spec
                  (setf (workspace-layout workspace)
                        (layout-from-spec spec :compositor compositor)
                        (workspace-layout-explicit-p workspace) t))
                (assign-client :client window :workspace workspace
                               :float (or (getf rule :float)
                                          (and (option-present-p rule :pinned)
                                               (getf rule :pinned)))
                               :focus nil
                               :default-display display
                               :compositor compositor)
                ;; A rule that asks for a float and lands on a window that is already
                ;; tiled: ASSIGN-CLIENT leaves it in the tile it was in, because a
                ;; window that is new to the workspace is a different case from one that
                ;; has been arranged in it (WORKSPACE-ADD-WINDOW).  :reapply is the
                ;; file saying "do it to this window too", so the window leaves the
                ;; tile here, before the size and position keys measure the frame it
                ;; will get.
                (when (or (getf rule :float)
                          (and (option-present-p rule :pinned)
                               (getf rule :pinned)))
                  (workspace-float-window workspace window))
                (when (apply-rule-placement-post window rule compositor)
                  (apply-layout compositor))
                (incf moved)))))))
    moved))

(defun relocate-clients (compositor clients target &key discard-workspaces)
  "Move recorded CLIENTS onto TARGET output, returning how many moved.

CLIENTS is a list of (CLIENT WORKSPACE-NAME) records as OUTPUT-WORKSPACE-CLIENTS
returns them.  Each record goes to the workspace of TARGET whose name matches
WORKSPACE-NAME (or TARGET's selected workspace), through ASSIGN-CLIENT with the keyboard
left alone.  A record whose destination has no workspace is skipped.

DISCARD-WORKSPACES, when given, are the old workspaces being thrown away: their frames'
decoration nodes are removed once the moves finish, so the nodes of a discarded workspace
do not outlive it in the scene.  They are removed after the moves because an output still
in the compositor settles during each ASSIGN-CLIENT and would draw the old frame's chrome
again; the frame snapshot is taken first so a workspace pruned by the move cannot hide
its chrome from this."
  (let* ((discarded-frames
           (when discard-workspaces
             (loop for workspace in discard-workspaces
                   append (group-frames workspace))))
         (moved 0))
    (dolist (move clients)
      (destructuring-bind (client workspace-name) move
        (let ((workspace (or (and workspace-name
                                  (output-workspace target workspace-name))
                             (output-selection target))))
          (when workspace
            (assign-client :client client :workspace workspace
                           :focus nil :compositor compositor)
            (incf moved)))))
    (dolist (frame discarded-frames)
      (remove-frame-decoration frame))
    moved))
