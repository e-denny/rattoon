;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The compositor: its outputs, their regions, and what a new window joins.
;;;;
;;;; The framework owns the protocol, the scene and the frame.  This file owns the
;;;; answer to "where does a window go": an output is divided into regions, a region
;;;; shows one of its groups at a time, and a group arranges its clients in a tree of
;;;; frames.  A window that maps joins the selected group of the region that has the
;;;; focus, which is the whole placement policy.
;;;;
;;;; Two rules make the combinations safe.  A client is a member of groups in exactly
;;;; one region (ASSIGN-CLIENT moves it instead of copying it), and a region shows
;;;; exactly one group, so no client can be displayed twice across any number of
;;;; outputs.  A :TAGS region can hold the same client in several of its groups; a
;;;; :DESKTOPS region may not, and assigning a client to a second group moves it.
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

(defclass rattoon-output ()
  ((name :initarg :name :initform "output-1" :accessor %output-name)
   (x :initarg :x :initform 0 :accessor %output-x)
   (y :initarg :y :initform 0 :accessor %output-y)
   ;; Whether the output is drawn, when there is no framework output to hold the
   ;; answer (D282).  A disabled output keeps its regions, groups and windows.
   (enabled :initarg :enabled :initform t :accessor %output-enabled)
   (width :initarg :width :initform 1280 :accessor %output-width)
   (height :initarg :height :initform 800 :accessor %output-height)
   ;; Device pixels per layout coordinate, as the framework output draws it.  Kept here
   ;; too because a mode is chosen in layout terms and a card's mode is in device pixels.
   (scale :initarg :scale :initform 1 :accessor %output-scale)
   (regions :initarg :regions :initform nil :accessor output-regions)
   ;; The rectangle the layer shells' exclusive zones last left, as (X Y WIDTH HEIGHT),
   ;; or NIL before the first sync.  The region tree's root is this rectangle, so a
   ;; bar's zone reaches the layout rather than drawing over it.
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
   "One output of the compositor and the regions it shows.

NAME is the output's name in queries.  WIDTH and HEIGHT are its size in layout
coordinates, and the region tree is positioned at the output's own place in the
compositor's layout space, so a second output's windows are not at the first one's
coordinates.  REGIONS is a list of top-level REGION-NODEs -- normally one region
covering the screen, or a split of several -- and the first leaf is the primary region,
which is where a window goes when nothing else is asked for.  FRAMEWORK is the framework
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

A disabled output keeps its regions, groups and windows and is still part of the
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
                                 (scale 1) (workspace-count 9) (grouping :desktops)
                                 (lifecycle :fixed) (minimum 1) layout framework screen
                                 virtual-p)
  "An output named NAME at X, Y, WIDTH by HEIGHT, with WORKSPACE-COUNT groups.

X and Y place the output in the compositor's layout space and default to the origin, so
a second output beside the first is at its right-hand edge.  FRAMEWORK is the framework
output this model describes, or NIL for one only this model knows.  The output has one
region covering it, holding WORKSPACE-COUNT groups named \"1\" through the count,
each with the region's LAYOUT.  GROUPING is :DESKTOPS by default, so the output behaves
as a conventional set of virtual desktops; :TAGS makes the groups tags a client may
belong to several of.  LIFECYCLE is :FIXED (the default: every group stays, empty or
not) or :DYNAMIC (a group is created when a launch needs one and removed once its last
client has gone, down to MINIMUM groups).  The two ways to start with empty groups are
the same knob: a :fixed region with a count pre-defines that many, a :dynamic region
with that count as its minimum does the same and then follows the clients.
WORKSPACE-COUNT must be positive.  Returns the output."
  (unless (and (integerp workspace-count) (plusp workspace-count))
    (error "WORKSPACE-COUNT must be a positive integer, not ~S" workspace-count))
  (let ((region (make-region :x x :y y :width width :height height
                             :grouping grouping
                             :lifecycle lifecycle
                             :minimum minimum
                             :layout (or layout (make-master-stack-layout))
                             :workspace-count workspace-count)))
    (let ((output (make-instance 'rattoon-output
                                 :name name :x x :y y :width width :height height
                                 :scale scale
                                 :framework framework
                                 :virtual-p (and virtual-p t)
                                 :regions (list region))))
      (setf (region-output region) output
            (output-screen output) screen)
      output)))

(defclass rattoon-compositor (cf:compositor)
  ((outputs :initform nil :accessor compositor-outputs)
   (focused-output :initform nil :accessor focused-output)
   (state-file :initform nil :accessor compositor-state-file)
   ;; Monotonic time this compositor was created, so a rule's :AT-STARTUP
   ;; selector can mean the session's first sixty seconds.
   (start-time :initform nil :accessor compositor-start-time)
   ;; What a vanished output's windows were doing, keyed by output name: the group each
   ;; window was in and the group the output was showing.  A monitor that comes back gets
   ;; them again (REMEMBER-OUTPUT-WINDOWS, RESTORE-OUTPUT-WINDOWS).  It is memory, not
   ;; state: a client cannot outlive the session, so a restart has nothing to restore.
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
   ;; What the configuration asked for beyond the running state: a screen's settings,
   ;; the region descriptions and splits each output was given, and the group layouts
   ;; named for it.  A screen plugged in later is built from these, and BEGIN-CONFIGURATION
   ;; clears them before the next load.
   (configured-outputs :initform nil :accessor compositor-configured-outputs)
   (region-definitions :initform nil :accessor compositor-region-definitions)
   (region-splits :initform nil :accessor compositor-region-splits)
   (group-layout-specs :initform nil :accessor compositor-group-layout-specs)
   ;; The layout specs a new group inherits: SET-DEFAULT-LAYOUT's and
   ;; SET-WORKSPACE-LAYOUT's.  A layout is an object on a group, so the spec is what
   ;; lets a group made after the setter run still start with the right rule.
   (default-layout-spec :initform nil :accessor compositor-default-layout-spec)
   (workspace-layout-specs :initform nil :accessor compositor-workspace-layout-specs)
  ;; The DEFINE-WORKSPACE declarations in file order: named workspace metadata, layout
  ;; and per-workspace tab overrides, and per-index layout rules (D315).  BEGIN-
  ;; CONFIGURATION clears them; a new region or returning output gets them reapplied.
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
   ;; and MARGIN between the outer frames and the region's edge, both in layout pixels.
   ;; A layout whose spec names neither inherits these (LAYOUT-FROM-SPEC), so the file
   ;; says "8 everywhere" once instead of in every region.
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
   ;; The session's workspace behaviour from SET-WORKSPACES (D315): whether selecting the
   ;; shown workspace returns to the previous one, whether a dynamic region keeps an
   ;; empty group above the first one, whether next/previous skip empty groups, and
   ;; whether switching to a named workspace on another output moves focus there or pulls
   ;; the workspace to this monitor.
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
   ;; Motion: the session's animation settings (the master switch, the default
   ;; duration and curve, and one table per event), the animations in flight, and the
   ;; reactor timer that ticks them.  TRANSITION-GROUPS are groups fading out whose
   ;; windows and chrome are kept visible until the transition finishes; the dim node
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
   ;; The scratchpad: windows kept out of every arrangement until a key asks for them.
   ;; The list is the source of truth; whether a window is showing is whether it has a
   ;; frame, so there is no second state to forget.
   (scratchpad :initform nil :accessor compositor-scratchpad)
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
   (logind-monitor :initform nil :accessor compositor-logind-monitor))
  (:documentation
   "A compositor core whose placement policy is regions, groups and frames.

OUTPUTS is the list of RATTOON-OUTPUT objects, and FOCUSED-OUTPUT is the one that has
the keyboard.  STATE-FILE is the file this session remembers its selections in, or NIL
for a session that should not touch the disk.  The framework's compositor core is one
output; the model here already separates output, region, group and frame so that a
second output or a split screen is another object, not a rewrite."))

(defun initialize-rattoon (compositor &key width height (workspace-count 9)
                                          (grouping :desktops) (lifecycle :fixed)
                                          (minimum 1) state-file restore-workspace
                                          (name "output-1"))
  "Give COMPOSITOR its output, regions, groups, bindings and remembered state.

COMPOSITOR is a RATTOON-COMPOSITOR made by the framework, either directly or by a
backend such as the nested one, which creates the compositor itself.  WIDTH, HEIGHT,
WORKSPACE-COUNT and STATE-FILE have the same meaning as in MAKE-RATTOON, and NAME is
what the output is called -- a backend that knows the connector it programmed passes it,
because that is the name a configuration and the state file use.  When STATE-FILE is
non-NIL and holds a state this build understands, RESTORE-WORKSPACE true shows the group
each output was showing when the file was written; the default is NIL, so a session
starts on the first group of each output unless a caller asks for the remembered one.
Makes COMPOSITOR *COMPOSITOR* and returns it."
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
                                :grouping grouping
                                :lifecycle lifecycle
                                :minimum minimum
                                :framework framework))))
    (setf (compositor-outputs compositor)
          (or outputs
              ;; A compositor made without a framework output -- a test that only
              ;; exercises the model -- still gets the one output it asked for.
              (list (make-rattoon-output :name name :width width :height height
                                         :workspace-count workspace-count
                                         :grouping grouping
                                         :lifecycle lifecycle
                                         :minimum minimum)))
          (focused-output compositor) (first (compositor-outputs compositor))
          (compositor-state-file compositor) state-file)
    (when (and state-file restore-workspace)
      (restore-state compositor))
    (unless (compositor-start-time compositor)
      (setf (compositor-start-time compositor) (ffi:monotonic-seconds)))
    (install-keybindings compositor)
    (sync-blur-capabilities compositor)
    (setf *compositor* compositor)))

(defun make-rattoon (&key (width 1280) (height 800) (scale 1) (workspace-count 9)
                          (grouping :desktops) (lifecycle :fixed) (minimum 1)
                          (output-name "output-1")
                          (target t)
                          (background #xFF000000)
                          (display-name "rattoon-1")
                          (runtime-dir (uiop:getenv "XDG_RUNTIME_DIR"))
                          (renderer nil)
                          (scanout-formats nil)
                          (scanout-device nil)
                          (main-device nil)
                          (state-file nil)
                          (restore-workspace nil))
  "A rattoon compositor with one output and WORKSPACE-COUNT groups.

WIDTH and HEIGHT are the output's size in layout coordinates and default to 1280 by
800.  SCALE is device pixels per layout coordinate.  BACKGROUND is the premultiplied
0xAARRGGBB colour the screen is cleared to.  DISPLAY-NAME defaults to \"rattoon-1\"
rather than wayland-0, because a compositor is commonly started inside another
session whose socket already owns wayland-0; RUNTIME-DIR defaults to
$XDG_RUNTIME_DIR, and RENDERER defaults to the reference renderer.  GROUPING is the
output's grouping model: :DESKTOPS (the default) or :TAGS.

SCANOUT-FORMATS, SCANOUT-DEVICE and MAIN-DEVICE describe the primary plane and the
GPU when a session has them; a session that renders into memory passes none of them.
TARGET is the primary output's target: T makes a renderer-allocated memory target,
NIL leaves it for a backend frame hook (the VT path passes NIL), and a render target is
used as given.  STATE-FILE is where the selections are remembered, and NIL keeps a
session from touching the disk; RESTORE-WORKSPACE true starts on the group the file
remembers rather than on the output's first group (D218).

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
   :grouping grouping :lifecycle lifecycle :minimum minimum :state-file state-file
   :restore-workspace restore-workspace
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
  "The REGION, GROUP, FRAME and OUTPUT SURFACE belongs to in COMPOSITOR."
  (multiple-value-bind (group region frame) (window-context surface compositor)
    (if group
        (list :region region
              :group group
              :frame frame
              :output (or (region-output region) (focused-output compositor)))
        (let* ((framework-output (and surface (cf:surface-output surface)))
               (output (or (and framework-output
                                (model-output-for compositor framework-output))
                           (focused-output compositor)))
               (region (current-region compositor))
               (group (and region (region-selection region))))
          (list :region region :group group :frame nil :output output)))))

(defun preview-rule-destination (surface rule compositor)
  "The context RULE's placement keys would give SURFACE when it opens.

This is a preview for matching :OUTPUT, :WORKSPACE and :LAYOUT as Umbriel
documents (a placement rule is matched against where the window lands), without
creating a declared workspace or moving anything."
  (let* ((parent (and rule (getf rule :attach-to-parent)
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
helper runs; here only the rule's output/region/workspace keys decide."
  (let* ((framework-output (and surface (cf:surface-output surface)))
         (default-output (or (and framework-output
                                  (model-output-for compositor framework-output))
                             (focused-output compositor)))
         (wanted-output (and rule (getf rule :output)
                               (output-named (getf rule :output) compositor)))
         (output (or wanted-output default-output))
         (region (or (and rule (getf rule :region)
                         (region-named (getf rule :region) compositor output))
                     (and output (output-primary-region output))
                     (current-region compositor)))
         (named (and rule (option-present-p rule :workspace)
                    (getf rule :workspace)))
         (group (cond
                  ((and region (integerp named))
                   (let ((groups (region-groups region)))
                     (and (<= 1 named (length groups))
                          (aref groups (1- named)))))
                  ((and region named (or (stringp named) (symbolp named))
                        (region-group region named)))
                  (region (region-selection region)))))
    (list :output output :region region :group group :frame nil)))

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
     (let ((group (getf context :group))
           (region (getf context :region)))
       (cond
         ((null wanted) t)
         ((not (and group region)) nil)
         (t
          (some (lambda (entry)
                  (cond
                    ((stringp entry)
                     (string= entry (workspace-name group)))
                    ((integerp entry)
                     (= entry (1+ (or (region-group-index region group) -1))))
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

(defun region-group-at-position (region position)
  "The group at one-based POSITION in REGION, or NIL when out of range."
  (let ((groups (region-groups region)))
    (and (integerp position) (<= 1 position (length groups))
         (aref groups (1- position)))))

(defun rule-destination (compositor rule &key surface)
  "Where RULE sends a window: two values, the REGION and the GROUP.

A rule that names a region sends the window there even when another region has the
focus, which is the point of writing a rule; a name the current tree does not have is
ignored, so a rule that outlives a configuration change places the window where it
would have gone anyway rather than failing the launch.  A rule that names an output sends
the window to that output: the region is then that output's, so a :REGION name is looked
up there rather than on whichever output happens to have the focus.  An output name the
session does not have is ignored for the same reason a region name is.  A rule that names
a workspace uses that group of the destination region (a string name or a one-based
position), and falls back to the group the region is showing when it is not there.  A
rule with :ATTACH-TO-PARENT t puts a window whose parent is live in the parent's region
and group, ignoring the placement destination keys."
  (let ((parent (and rule surface (getf rule :attach-to-parent)
                    (surface-parent-window surface))))
    (if parent
        (multiple-value-bind (parent-group parent-region)
            (window-context parent compositor)
          (if parent-group
              (values parent-region parent-group)
              (call-with-rule-destination compositor rule)))
        (call-with-rule-destination compositor rule))))

(defun call-with-rule-destination (compositor rule)
  "Resolve RULE's placement destination without parent attachment."
  (let* ((output (and rule (getf rule :output)
                      (output-named (getf rule :output) compositor)))
         (region (or (and rule (getf rule :region)
                         (region-named (getf rule :region) compositor output))
                    (and output (output-primary-region output))
                    (current-region compositor)))
         (named (and rule (option-present-p rule :workspace)
                    (getf rule :workspace)))
         (group (or (and region (integerp named)
                         (region-group-at-position region named))
                    (and region named (or (stringp named) (symbolp named))
                         (region-group region named))
                    (and region named (or (stringp named) (symbolp named))
                         (region-create-declared-workspace region named compositor))
                    (and region (region-selection region)))))
    (values region group)))

(defun size-floating-window (client size &optional (compositor *compositor*))
  "Give the floating frame holding CLIENT the SIZE, keeping its place, and return the rect.

A rule that names a size is a rule about a floating window: a tiled window's size is the
arrangement's, which is why the configuration refuses :SIZE without :FLOAT.  The frame keeps
the position the cascade gave it and takes the rule's size, clamped inside the region its
group is on; a client that is not floating, or has gone, answers NIL.  Applying the layout
is what makes the next frame draw at the new size, since the rectangle is the state D156
established."
  (when (and client (live-window-p client))
    (let ((slot (window-floating-slot client compositor)))
      (when slot
        (let* ((leaf (first slot))
               (frame (third slot))
               (current (frame-rect frame))
               (x (or (first current) (region-x leaf)))
               (y (or (second current) (region-y leaf)))
               (rect (clamp-frame-rect (list x y (first size) (second size))
                                       (region-x leaf) (region-y leaf)
                                       (region-width leaf) (region-height leaf))))
          (setf (frame-rect frame) rect)
          (apply-layout compositor)
          rect))))
  nil)

(defun rule-position-rect (region width height position)
  "The (X Y) a floating frame of WIDTH and HEIGHT takes in REGION at POSITION."
  (destructuring-bind (&key (anchor :center) (x 0) (y 0)) position
    (let* ((region-x (region-x region))
           (region-y (region-y region))
           (region-width (region-width region))
           (region-height (region-height region))
           (left region-x)
           (top region-y)
           (right (- (+ region-x region-width) width))
           (bottom (- (+ region-y region-height) height))
           (center-x (+ region-x (floor (- region-width width) 2)))
           (center-y (+ region-y (floor (- region-height height) 2))))
      (case anchor
        (:center (list (+ center-x x) (+ center-y y)))
        (:top-left (list (+ left x) (+ top y)))
        (:top-right (list (- right x) (+ top y)))
        (:bottom-left (list (+ left x) (- bottom y)))
        (:bottom-right (list (- right x) (- bottom y)))
        (:top (list (+ center-x x) (+ top y)))
        (:bottom (list (+ center-x x) (- bottom y)))
        (:left (list (+ left x) (+ center-y y)))
        (:right (list (- right x) (+ center-y y)))))))

(defun apply-floating-placement (client rule compositor)
  "Apply RULE's floating size and position to CLIENT and return true when changed.

Pixel :SIZE wins over a fractional :SIZE-FRACTION, and an omitted axis keeps the
frame's current size.  :POSITION anchors the frame in its region, with the right
and bottom anchors measuring inward from those edges; without :POSITION the frame
keeps the place the cascade gave it."
  (when (and client
             (or (and (option-present-p rule :size) (getf rule :size))
                 (and (option-present-p rule :size-fraction) (getf rule :size-fraction))
                 (option-present-p rule :position)))
    (let ((slot (window-floating-slot client compositor)))
      (when slot
        (let* ((region (first slot))
               (frame (third slot))
               (current (or (frame-rect frame)
                            (list (region-x region) (region-y region)
                                  (max 1 (region-width region))
                                  (max 1 (region-height region)))))
               (current-width (third current))
               (current-height (fourth current))
               (size (and (option-present-p rule :size) (getf rule :size)))
               (fraction (and (option-present-p rule :size-fraction)
                              (getf rule :size-fraction)))
               (width (cond
                        (size (first size))
                        ((and fraction (getf fraction :width))
                         (max 1 (round (* (region-width region)
                                          (getf fraction :width)))))
                        (t current-width)))
               (height (cond
                         (size (second size))
                         ((and fraction (getf fraction :height))
                          (max 1 (round (* (region-height region)
                                           (getf fraction :height)))))
                         (t current-height)))
               (position (and (option-present-p rule :position)
                              (getf rule :position)))
               (xy (if position
                       (rule-position-rect region width height position)
                       (list (first current) (second current))))
               (rect (clamp-frame-rect (list (first xy) (second xy) width height)
                                       (region-x region) (region-y region)
                                       (region-width region) (region-height region))))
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
  (multiple-value-bind (group region frame) (window-context client compositor)
    (declare (ignore region))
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
      (multiple-value-bind (group region frame) (window-context client compositor)
        (declare (ignore region))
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

With no matching rule this is the default policy: the focused region's selected group.
With one, the rule may name another region, another group, a layout for that group,
ask for the window to float, open fullscreen or maximized, size and anchor a
floating window, join a named scrolling column, and choose focus.  The rule's layout
is given to the destination group, which is per-group state (D152), so the next
window the rule sends there is arranged the same way.  Returns SURFACE."
  (let* ((rule (matching-rule surface compositor t))
         (spec (and rule (getf rule :spec))))
    (multiple-value-bind (region group) (rule-destination compositor rule :surface surface)
      (when (and region group spec)
        (setf (workspace-layout group)
              (layout-from-spec spec :compositor compositor)))
      (when region
        (let ((focus (if (and rule (option-present-p rule :focused))
                         (and (getf rule :focused) t)
                         t))
              (display (and rule (option-present-p rule :column-display)
                            (getf rule :column-display))))
          (assign-client :client surface :region region :group group
                         :float (and rule (or (getf rule :float)
                                              (getf rule :pinned)))
                         :focus focus
                         :default-display display
                         :reason :open
                         :compositor compositor)
          (when (and rule (apply-rule-placement-post surface rule compositor))
            (apply-layout compositor)))))
    surface))

(defun output-primary-region (&optional (output (focused-output *compositor*)))
  "The region a window joins when nothing else is asked for: OUTPUT's first leaf.

A single-region output answers that region; a split screen answers its first leaf,
which is the one a binding that does not name a region means."
  (and output (first (region-leaves (first (output-regions output))))))

(defun output-workspaces (&optional (output (focused-output *compositor*)))
  "The groups of OUTPUT's primary region, as a vector, in order.

OUTPUT defaults to the focused output.  A caller that wants every group on the screen
walks the regions (REGION-ALL-GROUPS), because a split output has more than one set."
  (let ((region (output-primary-region output)))
    (if region (region-groups region) #())))

(defun output-current-workspace (&optional (output (focused-output *compositor*)))
  "The group OUTPUT's primary region is showing, or NIL."
  (let ((region (output-primary-region output)))
    (and region (region-selection region))))

(defun current-region (&optional (compositor *compositor*))
  "The region that has the focus, or the focused output's primary region.

The region of the focused client is the one a switch, a launch or a move means when
nothing names a region; a split screen with the pointer in its right half answers the
right half, because the focused window is there."
  (let* ((output (and compositor (focused-output compositor)))
         (focus (and compositor (first (cf:compositor-focus-stack compositor)))))
    (or (and focus
             (loop for region in (and output (region-leaves (first (output-regions output))))
                   when (member focus (region-clients region :all t) :test #'eq)
                     return region))
        (output-primary-region output))))

(defun region-named (name &optional (compositor *compositor*) output)
  "The leaf region of COMPOSITOR called NAME, or NIL.

A region's name is what a configuration calls it; a region made by a command has none.
Names are compared case-insensitively and the search covers every output, so a binding
can name a side of a split without knowing which output it is on.  OUTPUT, when given,
narrows the search to that output, which is what makes (region-named \"main\" c hdmi)
answer HDMI's main rather than the first main there is."
  (and name
       (find name (if output
                      (region-leaves (first (output-regions output)))
                      (screens compositor))
             :key #'region-name :test #'string-equal)))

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

NIL stays NIL, so a caller can write (and output ...) or hand it straight to
REGION-DESIGNATOR.  A name with no output behind it is an error that lists the outputs,
because a binding that names a monitor the session does not have has made a mistake worth
hearing about."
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

(defun region-designator (region &optional (compositor *compositor*) output)
  "REGION as a region object: the object itself, or the name of a leaf.

NIL stays NIL, so a caller can write (or (region-designator ...) (current-region ...)).
A name with no region behind it is an error that names the regions there are, because a
binding that names the wrong side of a split has made a mistake worth hearing about.
OUTPUT, an output or its name, narrows a name to that output's regions: two screens may
both call a side of a split \"main\", and a binding that means the HDMI one says so with
:OUTPUT, which is what makes the name mean one region rather than the first of two."
  (cond
    ((null region) nil)
    ((typep region 'region-node) region)
    (t (let* ((name (typecase region
                      (string region)
                      (symbol (string region))
                      (t (error "~S is not a region or a region name" region))))
              (output (output-designator output compositor)))
         (or (region-named name compositor output)
             (error "no region named ~S~@[ on output ~S~]; the regions are ~{~A~^, ~}"
                    name (and output (output-name output))
                    (loop for leaf in (if output
                                          (region-leaves (first (output-regions output)))
                                          (screens compositor))
                          collect (or (region-name leaf) "unnamed"))))))))

(defun group-designator (group &optional (compositor *compositor*))
  "GROUP as a WORKSPACE: the object itself, or the name of one, or NIL.

A name is looked up in COMPOSITOR's focused region, which is the group a binding
means when it says a name; NIL stays NIL so a caller can write
(or (group-designator ...) (current-workspace ...)).  A name with no group behind it is
an error, because a key that names group 4 on a two-group region has made a mistake."
  (cond
    ((null group) nil)
    ((typep group 'workspace) group)
    (t (or (workspace-named group compositor)
           (error "no group named ~S in the focused region" group)))))

(defun current-workspace (&optional (compositor *compositor*)
                                    (region (current-region compositor)))
  "The group REGION is showing, or NIL when it has none.

COMPOSITOR defaults to *COMPOSITOR* and REGION to the focused region, so
(CURRENT-WORKSPACE) answers for the running session."
  (and region (region-selection region)))

(defun workspaces (&optional (compositor *compositor*))
  "The groups of COMPOSITOR's focused region, in order.

COMPOSITOR defaults to *COMPOSITOR*.  Returns a list of WORKSPACE objects; a caller
that wants names maps WORKSPACE-NAME over it."
  (let ((region (and compositor (current-region compositor))))
    (and region (coerce (region-groups region) 'list))))

(defun workspace-named (name &optional (compositor *compositor*))
  "The group of COMPOSITOR's focused region called NAME, or NIL.

NAME is matched as a string, so both \"2\" and a symbol with that name work.  Returns
the WORKSPACE, or NIL when no group of that region has this name."
  (let ((region (and compositor (current-region compositor))))
    (and region (region-group region name))))

(defun add-output (&key (compositor *compositor*) (name nil) (x nil) (y nil)
                        (width nil) (height nil) (scale 1) (description nil)
                        (target t) screen (restore-windows t) virtual-p
                        (workspace-count 9) (grouping :desktops)
                        (lifecycle :fixed) (minimum 1))
  "Give COMPOSITOR another output, with regions and groups of its own; return it.

The framework output is made first -- it is the thing with a target, a scale and a
wl_output global -- and the model's RATTOON-OUTPUT is built around it, positioned at the
framework output's own place.  NAME defaults to the framework output's name, X to just
right of the last output, and WIDTH, HEIGHT, WORKSPACE-COUNT, GROUPING, LIFECYCLE and
MINIMUM mean what they mean in MAKE-RATTOON-OUTPUT.  DESCRIPTION is what the framework
says the output is, and TARGET is the symbol T for a target the framework makes, an
existing target for a backend that owns one, or NIL for an output whose frames a
backend prepares -- which is what a card driving several connectors needs.  The new
output's usable area is announced like any other's, so a bar that maps on it shrinks
its layout and no other.

Returns the RATTOON-OUTPUT.  A session started with one output can add a second with a
single call, which is what a hotplug announcement will do.

RESTORE-WINDOWS true -- the default -- gives the output back the windows and the shown
group that an output of the same name had when it went away (REMEMBER-OUTPUT-WINDOWS).
A caller that installs a tree of its own first passes NIL and calls RESTORE-OUTPUT-WINDOWS
after it: the region and group names a window goes back to are the installed tree's, and
the default tree a new output starts with may not have them."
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
                  :grouping grouping
                  :lifecycle lifecycle
                  :minimum minimum
                  :framework framework
                  :screen screen
                  :virtual-p virtual-p)))
    (setf (compositor-outputs compositor)
          (append (compositor-outputs compositor) (list output)))
    ;; Named workspaces whose home is this output are created here, before a vanished
    ;; screen's windows are filed back, so the same-named group exists to receive them.
    (apply-workspace-rules-to-tree compositor (first (output-regions output)))
    (sync-usable-area compositor)
    (apply-layout compositor)
    (when restore-windows
      (restore-output-windows compositor output))
    output))

(defun carry-home-workspaces (compositor output target tree)
  "Give TARGET's primary region a same-named group for every home workspace of OUTPUT.

A named workspace with :HOME-OUTPUT equal to OUTPUT's name is carried to the screen the
output's windows move to, preserving its layout, tab overrides and metadata.  The
home-output stays recorded so the workspace can return when OUTPUT does.  Returns the
groups created or found."
  (let ((target-region (output-primary-region target))
        (carried '()))
    (when (and target tree target-region)
      (let ((*applying-workspace-rules* t))
        (dolist (leaf (region-leaves tree))
          (dolist (group (coerce (region-groups leaf) 'list))
            (when (and (workspace-home-output group)
                       (string-equal (workspace-home-output group)
                                     (output-name output)))
              (let ((new (or (region-group target-region (workspace-name group))
                             (region-add-group target-region
                                               :name (workspace-name group)
                                               :layout (workspace-layout group)))))
                (unless (eq new group)
                  (setf (workspace-layout new) (workspace-layout group)
                        (workspace-tab-options new) (workspace-tab-options group)
                        (workspace-persistent-declared-p new)
                        (workspace-persistent-declared-p group)
                        (workspace-persistent new) (workspace-persistent group)
                        (workspace-order new) (workspace-order group)
                        (workspace-home-output new) (workspace-home-output group)))
                (push new carried)))))))
    (nreverse carried)))

(defun prune-returned-home-workspaces (compositor output)
  "Drop empty temporary copies of OUTPUT's home workspaces from other outputs.

After a returning output has taken its windows back, a group another output carries
only because its home output was away is no longer needed when it is empty and its home
output holds a same-named group.  Returns the number removed."
  (let ((removed 0)
        (home-names (loop for leaf in (region-leaves (first (output-regions output)))
                          append (loop for group across (region-groups leaf)
                                       collect (workspace-name group)))))
    (dolist (other (compositor-outputs compositor))
      (unless (eq other output)
        (dolist (leaf (region-leaves (first (output-regions other))))
          (dolist (group (coerce (region-groups leaf) 'list))
            (when (and (workspace-home-output group)
                       (string-equal (workspace-home-output group)
                                     (output-name output))
                       (null (workspace-windows group))
                       (member (workspace-name group) home-names :test #'string=)
                       (> (region-group-count leaf) 1))
              (when (ignore-errors (region-remove-group leaf group))
                (incf removed)))))))
    removed))

(defun remove-output (output &optional (compositor *compositor*))
  "Take OUTPUT off COMPOSITOR, framework output and model together; return it.

The last output is refused: a compositor always has one to draw into.  The framework
moves the surfaces that were on it to the primary output, and this model files the
windows onto the first output that remains by their recorded region and group names;
the discarded tree's frame chrome is removed with it."
  (unless compositor
    (error "REMOVE-OUTPUT needs a running compositor"))
  (when (= 1 (length (compositor-outputs compositor)))
    (error "REMOVE-OUTPUT refused: a compositor keeps at least one output"))
  (let* ((framework (output-framework output))
         (old (first (output-regions output)))
         (target (find-if (lambda (candidate) (not (eq candidate output)))
                          (compositor-outputs compositor))))
    ;; What the screen was doing is remembered before its windows are filed away, so a
    ;; monitor that comes back is the screen it was rather than a fresh one.
    (remember-output-windows compositor output)
    ;; A named workspace whose home is this output keeps its name and group on the
    ;; receiving screen, so a name binding still reaches it and the windows have a
    ;; same-named group to land in; it returns home when the output comes back (D315).
    (carry-home-workspaces compositor output target old)
    ;; A window on a screen that is going away has to arrive somewhere: the first
    ;; remaining screen, where the relocation operation uses the same region and group
    ;; names it would on a returning screen.  The discarded tree's frame chrome leaves
    ;; with it, so no node outlives the region it was drawn for.
    (relocate-clients compositor (and old (region-tree-clients old)) target
                      :discard-tree old)
    (when framework
      (let ((global (cf:output-global framework)))
        (cf:remove-output-global compositor global)))
    (setf (compositor-outputs compositor)
          (remove output (compositor-outputs compositor)))
    (when (eq (focused-output compositor) output)
      (setf (focused-output compositor) (first (compositor-outputs compositor))))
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
                                (workspace-count 9) (grouping :desktops)
                                (lifecycle :fixed) (minimum 1))
  "Add a virtual output to COMPOSITOR and return it.

A virtual output is an ordinary framework output rendered into memory -- the
framework output's target, a wl_output global, its own regions and groups, its
own exclusive zones and cascade -- so it can be placed, split, targeted by rules
and captured like a physical screen, but it is not on any card and no connector
controls its mode.  NAME defaults to the first free \"virtual-N\"; WIDTH and
HEIGHT default to the last output's, or MODE may name them as \"WIDTHxHEIGHT\" or
(WIDTH HEIGHT); SCALE may be fractional.  WORKSPACE-COUNT, GROUPING, LIFECYCLE
and MINIMUM mean what they mean in MAKE-RATTOON-OUTPUT.

The call is idempotent by name so a configuration reload that repeats the same
declaration does not add a second screen: an existing virtual output is resized
or rescaled when the new options ask for it, and a name that belongs to a
physical output is an error.  REGION definitions for the output name apply to
it, as they do to a screen plugged in later."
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
                              :grouping grouping
                              :lifecycle lifecycle
                              :minimum minimum
                              :target t
                              :virtual-p t
                              :restore-windows nil)))
      (install-output-region-tree compositor output)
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
;; same name appears again.  It is memory and not state, because the clients themselves
;; do not survive a restart; the state file keeps only which group an output shows, which
;; is what a new session can honour (D138).
;; ---------------------------------------------------------------------------

(defun remember-output-windows (compositor output)
  "Remember what OUTPUT's windows were doing, under its name, before it goes away.

Every client of every group of OUTPUT's tree is recorded with the names of the region and
the group it was in, and the group the output was showing is recorded beside them.  The
entry replaces an older one of the same name, so a screen removed twice without coming
back describes its last arrangement.  Returns the entry.  Nothing is written to the state
file: a client cannot be given back by a file that outlives it."
  (let ((entry
          (list :workspace (let ((group (output-current-workspace output)))
                             (and group (workspace-name group)))
                :clients (region-tree-clients (first (output-regions output))))))
    (setf (compositor-remembered-outputs compositor)
          (acons (output-name output) entry
                 (remove (output-name output) (compositor-remembered-outputs compositor)
                         :key #'car :test #'string-equal)))
    entry))

(defun restore-output-windows (compositor output)
  "Give OUTPUT back the windows and the shown group it had before it went away.

The entry REMEMBER-OUTPUT-WINDOWS left under OUTPUT's name is used and then forgotten, so
a second call moves nothing.  The group the output was showing is selected first, because
that is where a window whose recorded group is gone lands; each remembered window then
moves to the same-named region and group, or to whatever that region is showing when the
name no longer exists.  A window that closed while the screen was away is skipped, and a
window the person filed somewhere else in the meantime is moved back: coming back is what
the recording was for.  Returns the number of windows moved."
  (let ((entry (cdr (assoc (output-name output) (compositor-remembered-outputs compositor)
                           :test #'string-equal))))
    (when entry
      (setf (compositor-remembered-outputs compositor)
            (remove (output-name output) (compositor-remembered-outputs compositor)
                    :key #'car :test #'string-equal))
      (let* ((primary (output-primary-region output))
             (showing (and primary
                           (region-group primary (getf entry :workspace)))))
        (when showing
          (select-group primary showing compositor))
        (let ((moved (relocate-clients
                      compositor
                      (remove-if-not (lambda (record) (live-window-p (first record)))
                                     (getf entry :clients))
                      output)))
          (prune-returned-home-workspaces compositor output)
          moved)))))

(defun screens (&optional (compositor *compositor*))
  "Every leaf region of every output, in output order, as a list.

This is the answer to 'what is on the screen', which with a split area is more than one
region per output."
  (loop for output in (and compositor (compositor-outputs compositor))
        append (region-leaves (first (output-regions output)))))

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
group.  Visibility is the scene node's, so a hidden group keeps its clients, their state
and their frame arrangement without drawing them.  A group that knows its region is
shown through REGION-SHOW; a group on its own (a test's, or one not yet given a region)
has only its nodes to change.  Neither places the frames: the screen settle pass does
that, so a caller that changes the shown group settles it.  Returns WORKSPACE."
  (let ((region (workspace-region workspace)))
    (if region
        (region-show region workspace visible)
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
  "The live windows whose rule attaches them to PARENT in COMPOSITOR.

A child follows when its own matching rule has :ATTACH-TO-PARENT true; the parent's
rule is not inherited, preserving first-match-wins (D319, D321)."
  (loop for window in (compositor-windows compositor)
        when (and (not (eq window parent))
                  (eq (surface-parent-window window) parent)
                  (let ((rule (matching-rule window compositor)))
                    (and rule (getf rule :attach-to-parent))))
          collect window))

(defun move-attached-children (parent region group compositor)
  "Move PARENT's attached children into REGION and GROUP and return how many moved.

A child that is already in the parent's region and group is left alone; a floating
child keeps its floating frame rectangle and pinned flag when it moves (D321)."
  (let ((moved 0))
    (dolist (child (attached-child-windows parent compositor))
      (when (live-window-p child)
        (multiple-value-bind (child-group child-region child-frame)
            (window-context child compositor)
          (unless (and (eq child-group group) (eq child-region region))
            (let* ((float (and child-group child-frame
                               (workspace-floating-frame-p child-group child-frame)))
                   (rect (and float (frame-rect child-frame)))
                   (pinned (and child-frame (frame-pinned-p child-frame))))
              (assign-client :client child :region region :group group
                             :float float :focus nil :compositor compositor)
              (let ((new-frame (workspace-frame-of group child)))
                (when (and new-frame rect)
                  (setf (frame-rect new-frame) rect))
                (when (and new-frame pinned)
                  (setf (frame-pinned-p new-frame) pinned)))
              (incf moved))))))
    moved))

(defun assign-client (&key client (region nil) group frame (focus t) float
                        default-display (reason :command)
                        (compositor *compositor*))
  "Put CLIENT into a frame of GROUP and keep the one-display rule.

REGION defaults to the focused region and GROUP to its selection -- the frame a launch
means.  The client's memberships in any other region are removed, and in a :DESKTOPS
region its memberships in other groups of the same region are removed too, so the
client is displayed in exactly one place.  In a :TAGS region memberships in other
groups are kept: those are the tags the client also answers to, and only one of them
can be displayed.

FRAME, when given, must be a frame of GROUP and takes the client as a tab; otherwise
WORKSPACE-ADD-WINDOW decides, which fills the selected empty frame or makes a new one.
FLOAT asks for the client to join a new floating frame instead of a tile, which is what
a window rule that floats a dialog means.  GROUP is selected before the client joins,
so a launch into a hidden group shows it.  FOCUS defaults to true and gives the client
the keyboard.  Returns CLIENT."
  (let* ((region (or region (current-region compositor)))
         (group (or group (region-selection region)))
         (tags (eq (region-grouping region) :tags)))
    (unless (region-group-index region group)
      (error "~S is not a group of ~S" (workspace-name group) region))
    (region-select region group)
    (dolist (slot (client-slots client compositor))
      (let ((slot-region (first slot))
            (slot-group (second slot)))
        (unless (and (eq slot-region region)
                     (or tags (eq slot-group group)))
          (workspace-remove-window slot-group client))))
    (when frame
      (unless (or (member frame (container-frames (workspace-frames group)) :test #'eq)
                  (member frame (workspace-floating-frames group) :test #'eq))
        (error "~S is not a frame of group ~S" frame (workspace-name group)))
      ;; A frame holds a client once: a move between frames of the same group takes the
      ;; client out of the frame it was in, and a frame that empties goes as it would
      ;; have if the client had closed.
      (let ((previous (workspace-frame-of group client)))
        (when (and previous (not (eq previous frame)))
          (frame-remove-client previous client)
          (workspace-forget-empty-frame group previous)))
      (frame-add-client frame client
                        :after-active (eq (workspace-tab-option
                                           group :new-tab-position compositor)
                                          :after-active)))
    (unless (workspace-frame-of group client)
      (workspace-add-window group client :focus focus :float float
                            :default-display (or default-display
                                                 (workspace-tab-option
                                                  group :default-display compositor))
                            :new-tab-position (workspace-tab-option
                                               group :new-tab-position compositor)))
    ;; The arriving window is in its frame now, which is what tells a tiled arrival from
    ;; a floating one and whether a scrolling strip is the place for it (D313).
    (maybe-exit-fullscreen-for-arrival group client compositor)
    ;; A move empties the group it left as surely as a close does, so a dynamic region
    ;; prunes first and only then keeps an empty group ahead -- the other order would
    ;; prune away the group that was just created for the next launch.
    (dolist (output (compositor-outputs compositor))
      (dolist (leaf (region-leaves (first (output-regions output))))
        (region-prune-groups leaf compositor)))
    (region-ensure-empty-ahead region)
    (if focus
        (focus-change group client compositor :reason reason)
        (progn
          (setf (focused-output compositor)
                (or (region-output region) (focused-output compositor)))
          (apply-layout compositor)))
    (when (plusp (move-attached-children client region group compositor))
      (apply-layout compositor))
    client))

(defun move-client (client region group &key frame (reason :pointer) (compositor *compositor*))
  "Move CLIENT to GROUP of REGION, which is what an overview drag does.

The client leaves every group it was in that the destination does not allow: always
when the region changes, and every other group of the destination when it is a
:DESKTOPS region.  FRAME is the frame to drop it into, as ASSIGN-CLIENT takes it.
Returns CLIENT."
  (assign-client :client client :region region :group group :frame frame
                 :reason reason :compositor compositor))

(defun detach-client (client &optional (compositor *compositor*))
  "Remove CLIENT from every group it is a member of and return CLIENT.

This is what an unmap does to the model: no region, group or frame keeps a slot for a
client that is gone, and a cast-target mark for its surface is dropped with it."
  (dolist (slot (client-slots client compositor))
    (workspace-remove-window (second slot) client))
  (when compositor
    (setf (compositor-cast-targets compositor)
          (remove client (compositor-cast-targets compositor) :test #'eq)))
  client)

;;; ---------------------------------------------------------------------------
;;; The overview
;;; ---------------------------------------------------------------------------

(defstruct (overview-entry
             (:constructor make-overview-entry (client region group frame rect displayed)))
  "One client as the overview sees it: where it is, and whether it is on screen.

CLIENT is the surface, REGION/GROUP/FRAME say which slot it occupies, RECT is that
slot's (X Y WIDTH HEIGHT) inside its region, and DISPLAYED is true when the client is
the tab of a selected group.  A member of two tags has two entries with different
RECTs, which is the point: the same client, arranged differently."
  client region group frame rect displayed)

;; A DEFSTRUCT has no per-slot documentation, so the accessors' docstrings are attached here.
(setf (documentation 'make-overview-entry 'function)
      "One client as the overview sees it: (CLIENT REGION GROUP FRAME RECT DISPLAYED)."
      (documentation 'overview-entry-client 'function)
      "The client this entry stands for."
      (documentation 'overview-entry-region 'function)
      "The region whose tree holds the client's group."
      (documentation 'overview-entry-group 'function)
      "The group the client is filed in."
      (documentation 'overview-entry-frame 'function)
      "The frame holding the client's tab."
      (documentation 'overview-entry-rect 'function)
      "The tile's (X Y WIDTH HEIGHT) inside its region."
      (documentation 'overview-entry-displayed 'function)
      "True when the group displays the client, rather than merely holding it.")

(defun overview (&optional (compositor *compositor*))
  "Every client in every group of every region, as a list of OVERVIEW-ENTRY.

The rectangles come from running each group's layout over its region, so a group that
is not selected still reports where its clients would be -- which is why the same
client can appear twice under :TAGS, at two different places, and only one of the two
entries is DISPLAYED.  Empty frames place nothing; OVERVIEW-FRAMES reports those.
Returns the list, in output, region, group and frame order."
  (loop for output in (compositor-outputs compositor)
        append (loop for leaf in (region-leaves (first (output-regions output)))
                     append (loop for group across (region-groups leaf)
                                  append (loop for (frame x y width height)
                                                 in (workspace-frame-rects
                                                     group
                                                     (region-x leaf) (region-y leaf)
                                                     (region-width leaf)
                                                     (region-height leaf))
                                               append (loop for client in (frame-stack frame)
                                                            collect (make-overview-entry
                                                                     client leaf group frame
                                                                     (list x y width height)
                                                                     (and (region-selected-p leaf group)
                                                                          (eq client
                                                                              (frame-shown-client frame))))))))))

(defun overview-frames (&optional (compositor *compositor*))
  "Every frame of every group of every region, as a list of (REGION GROUP FRAME RECT).

Empty frames are included, because an empty frame is where a drag or a launch can put
a client; RECT is where the frame is even though nothing is drawn there."
  (loop for output in (compositor-outputs compositor)
        append (loop for leaf in (region-leaves (first (output-regions output)))
                     append (loop for group across (region-groups leaf)
                                  append (loop for (frame x y width height)
                                                 in (workspace-frame-rects
                                                     group
                                                     (region-x leaf) (region-y leaf)
                                                     (region-width leaf)
                                                     (region-height leaf))
                                               collect (list leaf group frame
                                                             (list x y width height)))))))

(defun overview-select (entry &optional (compositor *compositor*))
  "Show ENTRY's group, focus ENTRY's client and return the client.

This is a click in the overview: the region selects the group, the group focuses the
client's tab, the layout is applied and the keyboard moves there.  The group that was shown
is hidden before the new one appears, because selecting is not showing: a region displays
one group, so leaving the old group's windows visible would put two groups on one region.
An entry whose client has gone is a no-op answered with NIL."
  (let ((client (overview-entry-client entry)))
    (when (live-window-p client)
      (let ((region (overview-entry-region entry))
            (group (overview-entry-group entry)))
        (let ((old (region-selection region)))
          (unless (eq old group)
            (when old (show-workspace old nil))
            (region-select region group)
            (show-workspace group t)))
        (focus-change group client compositor :reason :pointer)
        ;; Centring the picked column is a scrolling-layout promise whatever
        ;; :center-focused says; the group remembers the frame so a later layout pass
        ;; while that column stays focused keeps it centred (D313).
        (let* ((layout (workspace-effective-layout group))
               (frame (workspace-frame-of group client)))
          (when (and frame (typep layout 'scrolling)
                     (scrolling-center-on-overview-select layout))
            (setf (workspace-layout-setting group :centered-frame) frame
                  (workspace-layout-setting group :scroll-offset) nil)
            (apply-layout compositor)))
        client))))

(defun overview-move (entry region &key group frame (compositor *compositor*))
  "Drag ENTRY's client to REGION, GROUP and FRAME, and return it.

GROUP defaults to REGION's selection.  The move is ASSIGN-CLIENT, so a client dragged
from one layout to another leaves the groups it may no longer be in -- the one-display
rule is what makes a drag between a :DESKTOPS region's groups a move and not a copy."
  (move-client (overview-entry-client entry) region
               (or group (region-selection region))
               :frame frame :compositor compositor))

(defun overview-close (entry)
  "Ask ENTRY's client to close, the way its title bar's close button would.

The request goes through XDG-TOPLEVEL.CLOSE; the client decides whether to obey, and
the window leaves its group when it unmaps.  Returns the client, or NIL when it is
already gone."
  (let* ((client (overview-entry-client entry))
         (shell (and client (live-window-p client)
                     (srv:surface-shell-surface client)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (when (typep toplevel 'srv:xdg-toplevel)
      (srv:close-toplevel toplevel)
      client)))

;;; ---------------------------------------------------------------------------
;;; Remembered state
;;; ---------------------------------------------------------------------------

(defun compositor-state (compositor)
  "COMPOSITOR's state as a plist the state file can write.

Each output contributes its name and the name of the group its primary region is
showing, so a restart shows the same groups again.  Returns the plist."
  (make-state
   :outputs (loop for output in (compositor-outputs compositor)
                  for workspace = (output-current-workspace output)
                  collect (list (output-name output)
                                (or (and workspace (workspace-name workspace)) "")))))

(defun save-state (&optional (compositor *compositor*) path)
  "Write COMPOSITOR's state to PATH, or to its STATE-FILE, and return the path.

COMPOSITOR defaults to *COMPOSITOR*.  PATH defaults to the compositor's STATE-FILE;
when neither is set, nothing is written and the answer is NIL, which is what a test
session or a session started without a state file wants.  Signals an error when the
write fails; callers that must not stop for a disk problem ignore it."
  (let ((path (or path (and compositor (compositor-state-file compositor)))))
    (when path
      (write-state path (compositor-state compositor)))))

(defun restore-state (&optional (compositor *compositor*) state)
  "Show the groups COMPOSITOR's state file records and return COMPOSITOR.

STATE defaults to the result of reading the compositor's STATE-FILE.  An output whose
recorded group no longer exists keeps the group it has, because a renamed or removed
group is not a reason to refuse to start.  A session start does this only when its
caller asked for it (INITIALIZE-RATTOON's RESTORE-WORKSPACE, the command line's
--restore-workspace), so that a session starts on its first group by default (D218)."
  (let ((state (or state
                   (and compositor
                        (compositor-state-file compositor)
                        (read-state (compositor-state-file compositor))))))
    (when state
      (let ((changed nil))
        (dolist (output (compositor-outputs compositor))
          (let* ((region (output-primary-region output))
                 (name (state-output-workspace state (output-name output)))
                 (group (and region name (region-group region name))))
            (when (and group (not (eq group (region-selection region))))
              (show-workspace (region-selection region) nil)
              (region-select region group)
              (show-workspace group t)
              (setf changed t))))
        ;; SHOW-WORKSPACE only flips visibility; the settle pass places the shown group
        ;; when restore-state runs on a compositor that already has clients.
        (when changed
          (apply-layout compositor))))
    compositor))

(defun output-regions-match-area-p (output x y width height)
  "Whether every top-level region of OUTPUT already has the rectangle X Y WIDTH HEIGHT.

The comparison clamps to at least one pixel because REGION-RESIZE does; a zero-width
usable area and a one-pixel region are the same fitted tree."
  (let ((width (max 1 width))
        (height (max 1 height)))
    (every (lambda (region)
             (and (= (region-x region) x)
                  (= (region-y region) y)
                  (= (region-width region) width)
                  (= (region-height region) height)))
           (output-regions output))))

(defun sync-usable-area (&optional (compositor *compositor*))
  "Fit every output's region tree to the area the layer shells' exclusive zones leave.

The tree's root is the usable rectangle, so a bar's zone shrinks the layout instead of
drawing over it, and every placement inside the tree -- tiling, floating, fullscreen --
inherits the answer.  The session's per-edge :STRUTS are then applied inside that area:
a positive edge reserves more space and a negative edge lets the layout extend beneath a
panel or past the output edge.  OUTPUT-USABLE-AREA keeps the layer-shell area without
the struts, which is what a maximize-to-edges window fills and what the framework's own
record of the area expects.  The comparison is against the region tree itself rather than
the stored usable area, because the framework records its own answer before it notifies
policy of a change (D292).  Returns true when a region tree had to be resized, which is
when the caller has to lay out again; an unchanged tree costs one comparison."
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
            (unless (output-regions-match-area-p output layout-x layout-y
                                                 layout-width layout-height)
              (dolist (region (output-regions output))
                (region-resize region layout-x layout-y layout-width layout-height))
              (setf changed t))))))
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
CF:SET-OUTPUT-GEOMETRY and the framework's OUTPUT-GEOMETRY-CHANGED hook fits the regions
and lays out.  A model-only output writes its fallback slots and fits the compositor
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
recorded on the framework output as metadata.  The owner write, region fit and layout
happen once through WRITE-OUTPUT-GEOMETRY and the framework hook (D292)."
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
owner, then the output events go out and one region fit and layout follow (D292)."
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
  (let ((rule (and (surface-toplevel surface)
                   (matching-rule surface compositor))))
    (if (and rule (option-present-p rule :focus-on-activate))
        (and (getf rule :focus-on-activate) t)
        t)))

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

OUTPUT is a framework output.  Only the groups a region is showing are looked at: a
fullscreen window in a group nobody can see is not what a bar should hide for.  A window
with no output of its own is on the primary one, so it hides the primary output's
smart-hide bar and no other.  A windowed fullscreen keeps an ordinary slot and leaves
panels visible, so it is not a fullscreen window here (D330)."
  (let ((model (model-output-for compositor output)))
    (when model
      (dolist (region (region-leaves (first (output-regions model))))
        (let ((group (region-selection region)))
          (when group
            (dolist (window (workspace-windows group))
              (when (and (client-fullscreen-p window)
                         (srv:surface-mapped-p window)
                         (eq (cf:surface-output window) output))
                (return-from output-fullscreen-window-p t))))))))
  nil)

(defun output-any-fullscreen-window-p (compositor output)
  "Whether any group on OUTPUT, shown or not, holds a mapped real-fullscreen window.

OUTPUT is a framework output, as in OUTPUT-FULLSCREEN-WINDOW-P.  Every group of every
region leaf counts, because :FULLSCREEN-ANY keeps adaptive sync on across a switch away
from the fullscreen window's group and back (D297).  A windowed fullscreen window does
not ask for fullscreen output policy."
  (let ((model (model-output-for compositor output)))
    (when model
      (dolist (region (region-leaves (first (output-regions model))))
        (loop for group across (region-groups region)
              do (dolist (window (workspace-windows group))
                   (when (and (client-fullscreen-p window)
                              (srv:surface-mapped-p window)
                              (eq (cf:surface-output window) output))
                     (return-from output-any-fullscreen-window-p t)))))))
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

(defun fit-output-regions (compositor)
  "Fit COMPOSITOR's region trees to its usable areas and lay out when one changed.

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
exclusive zone can change.  X, Y, WIDTH and HEIGHT are the new area; SYNCHRONISE-AREA
reads the same answer and moves the region tree to it.  Returns true when a layout ran."
  (declare (ignore output x y width height))
  (fit-output-regions compositor))

(defmethod cf:output-geometry-changed ((compositor rattoon-compositor)
                                       (output cf:output))
  "A framework output changed geometry: fit the model's regions and lay out.

OUTPUT is the framework output the writer changed.  The framework calls this once per
change after updating its state, target and output events; a framework output with no
model output yet -- the moment MAKE-COMPOSITOR creates one before RATTOON-OUTPUT
exists -- is ignored.  Returns true when a layout ran."
  (when (model-output-for compositor output)
    (fit-output-regions compositor)))

(defun region-cyclic-policy (region)
  "How REGION steps past its ends: :LEGACY, T or NIL.

:LEGACY is rattoon's previous behaviour -- a :FIXED region wraps and a :DYNAMIC region
grows -- and applies when no :CYCLIC-WORKSPACES was configured.  An explicit T wraps
both ends; an explicit NIL clamps at them."
  (if (region-cyclic-workspaces-explicit-p region)
      (and (region-cyclic-workspaces region) t)
      :legacy))

(defun next-occupied-index (groups index step policy)
  "The index of the next non-empty group from INDEX in STEP direction, or NIL.

POLICY is :LEGACY, T or NIL as REGION-CYCLIC-POLICY answers; a non-cyclic region never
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

(defun switch-group-by (region step &optional (compositor *compositor*))
  "The group STEP groups after REGION's selection, creating one at the end if needed.

STEP is 1 or -1 and normally wraps at both ends, so two keys visit every group without a
separate first or last command.  A :DYNAMIC region that is asked to step past a last
group that holds clients grows one instead of wrapping, because the point of a dynamic
region is that the group after the last one exists as soon as it is wanted; stepping
past an empty last group wraps, since the empty group *is* the one that was wanted.  A
:EXPLICIT :CYCLIC-WORKSPACES T wraps instead of growing, and NIL clamps at the ends.
SET-WORKSPACES :SKIP-EMPTY skips empty groups when there is any occupied group to land
on, and falls back to the ordinary step when every group is empty.  Returns the group
and selects nothing."
  (let* ((groups (region-groups region))
         (count (length groups))
         (index (or (region-group-index region (region-selection region)) 0))
         (policy (region-cyclic-policy region))
         (skip (and compositor (compositor-skip-empty compositor)))
         (selection (region-selection region)))
    (when (and skip (plusp count))
      (let ((candidate (next-occupied-index groups index step policy)))
        (when candidate
          (return-from switch-group-by (aref groups candidate)))))
    (cond
      ((null policy)
       (let ((candidate (+ index step)))
         (if (<= 0 candidate (1- count))
             (aref groups candidate)
             selection)))
      ((eq policy :legacy)
       (let ((target (mod (+ index step) count)))
         (when (and (= step 1) (= index (1- count)) (= target 0)
                    (eq (region-lifecycle region) :dynamic)
                    (workspace-windows (region-selection region)))
           (return-from switch-group-by (region-add-group region)))
         (aref groups target)))
      (t
       (aref groups (mod (+ index step) count))))))

(defun find-workspace-group-elsewhere (compositor region name)
  "The group and region of a leaf other than REGION holding NAME, as a list, or NIL."
  (let ((name (string name)))
    (loop for output in (compositor-outputs compositor)
          do (loop for leaf in (region-leaves (first (output-regions output)))
                   unless (eq leaf region)
                     do (let ((group (region-group leaf name)))
                          (when group
                            (return-from find-workspace-group-elsewhere
                              (list group leaf))))))))

(defun region-detach-group (region group)
  "Remove GROUP from REGION without deleting its clients, and return GROUP.

Unlike REGION-REMOVE-GROUP this is the move half of pulling a workspace onto another
monitor: the group object keeps its frames and windows and simply changes region.  A
region left with no group gets a fresh empty one first, as a monitor whose last
workspace moves away does.  When the detached group was selected the replacement is
selected."
  (let ((index (region-group-index region group)))
    (when index
      (when (= 1 (region-group-count region))
        (region-add-group region))
      (let ((index (region-group-index region group))
            (was-selected (eq group (region-selection region))))
        (setf (region-groups region)
              (concatenate 'vector
                           (subseq (region-groups region) 0 index)
                           (subseq (region-groups region) (1+ index))))
        (setf (workspace-region group) nil)
        (when was-selected
          (setf (region-selection region)
                (aref (region-groups region)
                      (min index (1- (region-group-count region)))))))
      group)))

(defun move-workspace-group-to-region (compositor group target)
  "Move GROUP, windows and all, into TARGET region and return it.

Used by SET-WORKSPACES :CROSS-OUTPUT-SWITCH :PULL: the source region keeps its other
workspaces (or gets an empty one when this was its last), and the group is selected on
TARGET by the caller.  Returns GROUP."
  (let ((source (workspace-region group)))
    (when (and source (not (eq source target)))
      (when (region-group target (workspace-name group))
        (error "the destination region already has a group named ~S"
               (workspace-name group)))
      (let ((was-selected (eq group (region-selection source))))
        (when was-selected (show-workspace group nil))
        (region-detach-group source group)
        (when was-selected
          (when (region-selection source)
            (show-workspace (region-selection source) t)))
        (setf (region-groups target)
              (concatenate 'vector (region-groups target) (vector group)))
        (setf (workspace-region group) target)
        (apply-workspace-rules-to-region compositor target)
        (region-apply-order target)
        (apply-layout compositor)
        group))))

(defun switch-workspace (target &key region output (compositor *compositor*))
  "Show TARGET on REGION of COMPOSITOR and return the group.

TARGET is a WORKSPACE, a name or a symbol naming one, a zero-based index into the
region's groups, or :NEXT or :PREVIOUS to step from the group that is shown.  REGION is
a region or the name of one and defaults to the focused region, so (switch-workspace \"code\" :region :left) is a binding that shows the group
called code on the left of a split.  OUTPUT, an output or its name, says which screen the
region is on -- two outputs may both call a side \"main\" -- and with no REGION it means
that output's primary region, so a two-monitor file can put a group on the second screen
without repeating the region's name; with neither, the focused region is the answer.  A
name the region does not hold but another region does is reached across outputs: with
:focus (the default) that region is shown and focused, and with SET-WORKSPACES
:CROSS-OUTPUT-SWITCH :pull the workspace moves onto this region instead.  With
SET-WORKSPACES :BACK-AND-FORTH true, selecting the group already shown returns to the
previous one.  The clients of the group being left are hidden, the
new ones are shown and laid out, and the new group's remembered window takes the
keyboard; an empty group clears it.  Signals an error for a name or index that does not
exist, because a binding or a script that asks for group 12 on a nine-group region has
made a mistake worth hearing about."
  (let* ((output (output-designator output compositor))
         (region (or (region-designator region compositor output)
                     (and output (output-primary-region output))
                     (current-region compositor)))
         (name (and (or (stringp target)
                        (and (symbolp target) (not (keywordp target))))
                    (if (stringp target) target (string target))))
         (foreign (and name
                       (null (region-group region name))
                       (find-workspace-group-elsewhere compositor region name))))
    (when foreign
      (let ((foreign-group (first foreign))
            (foreign-region (second foreign)))
        (if (eq (compositor-cross-output-switch compositor) :pull)
            (move-workspace-group-to-region compositor foreign-group region)
            (progn
              (select-group foreign-region foreign-group compositor)
              ;; The foreign output may already be showing that group, in which case
              ;; SELECT-GROUP is a no-op; switching to its name still moves focus there.
              (let ((focus (or (workspace-focused foreign-group)
                               (first (remove nil
                                              (workspace-shown-windows foreign-group))))))
                (focus-change foreign-group (and (live-window-p focus) focus)
                              compositor))
              (return-from switch-workspace foreign-group)))))
    (let ((group (region-target-group region target compositor)))
      (when (and (eq group (region-selection region))
                 (compositor-back-and-forth compositor))
        (let ((previous (region-previous-selection region)))
          (when (and previous
                     (not (eq previous group))
                     (region-group-index region previous))
            (setf group previous))))
      (select-group region group compositor))))

(defun region-target-group (region target &optional (compositor *compositor*))
  "The group of REGION that TARGET names, and an error for one it does not have.

TARGET is a WORKSPACE, a name or a symbol naming one, a zero-based index into the
region's groups, or :NEXT or :PREVIOUS to step one group from the selected one, which
wraps at either end (SWITCH-GROUP-BY).  This is the one place a command turns what a
configuration wrote into a group, so switching to a group and moving a window into one
resolve their arguments the same way.  A named workspace declared with DEFINE-WORKSPACE
is created in REGION if it is not there yet.  Returns the WORKSPACE."
  (typecase target
    (workspace target)
    (integer (or (and (<= 0 target (1- (length (region-groups region))))
                      (aref (region-groups region) target))
                 (error "no group at index ~D in ~S" target region)))
    (keyword (ecase target
               (:next (switch-group-by region 1 compositor))
               (:previous (switch-group-by region -1 compositor))))
    (string (or (region-group region target)
                (and compositor (region-create-declared-workspace region target compositor))
                (error "no group named ~S in ~S" target region)))
    (symbol (or (region-group region (string target))
                (and compositor
                     (region-create-declared-workspace region (string target)
                                                       compositor))
                (error "no group named ~S in ~S" target region)))))

(defun select-group (region group &optional (compositor *compositor*))
  "Show GROUP on REGION, lay it out, and give its remembered window the keyboard.

The group that was shown is hidden first, so a switch is one arrangement of the screen
rather than two; the state file is written when the session keeps one.  Naming the group
already shown does nothing and is not an error.  Returns GROUP."
  (let ((old (region-selection region)))
    (unless (eq old group)
      ;; A switch that interrupts a crossfade finishes the old one first, so the
      ;; outgoing group is hidden and its nodes are at full opacity before the new
      ;; transition starts.
      (cancel-animation compositor :workspace)
      (let ((animate-p (and old (plusp (compositor-workspace-duration compositor)))))
        ;; A crossfade keeps the outgoing group's nodes visible until the transition
        ;; ends; an instant switch hides them first, as it always did.
        (when (and old (not animate-p)) (show-workspace old nil))
        (when (and old animate-p)
          (setf (compositor-transition-groups compositor)
                (adjoin old (compositor-transition-groups compositor) :test #'eq)))
        (region-select region group)
        (show-workspace group t)
        (let ((focus (or (workspace-focused group)
                         (first (remove nil (workspace-shown-windows group))))))
          (focus-change group (and (live-window-p focus) focus) compositor
                        :reason :workspace))
        (when animate-p
          (animate-workspace-transition compositor region old group))
        (when (compositor-state-file compositor)
          (ignore-errors (save-state compositor)))))
    group))

(defun split-region (&key region output (direction :row) (ratio 1/2) grouping layout groups
                          (compositor *compositor*))
  "Split REGION in two, give each side its own groups and return the new tree.

REGION defaults to the focused one, which is what a binding means by splitting the screen
when it names no side.  OUTPUT, an output or its name, says which screen REGION is on,
as SWITCH-WORKSPACE's does, and with no REGION it means that output's primary region.
This is the ultra-wide arrangement: a DWINDLE region on the left, a
FLOATING one on the right, each with its own groups and its own selection.  The new side
copies REGION's group names (empty), or takes GROUPS, GROUPING and LAYOUT when given.  The
focused output's region tree is replaced.  Returns the new tree."
  (let* ((screen (output-designator output compositor))
         (region (or (region-designator region compositor screen)
                     (and screen (output-primary-region screen))
                     (current-region compositor)))
         (output (or (region-output region)
                     (and compositor (focused-output compositor))))
         (tree (first (output-regions output)))
         (new-tree (region-split-area tree
                                      :region region
                                      :direction direction :ratio ratio
                                      :grouping grouping :layout layout
                                      :groups groups)))
    (setf (output-regions output) (list new-tree))
    new-tree))

;;; ---------------------------------------------------------------------------
;;; Focus
;;; ---------------------------------------------------------------------------

(defun region-window-list (region)
  "The clients REGION's selected group holds, live ones first, in layout order."
  (let ((selection (region-selection region)))
    (and selection
         (remove-if-not #'live-window-p (workspace-windows selection)))))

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
  (let* ((area (workspace-region-rect group))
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
  (let* ((region (current-region compositor))
         (workspace (and region (region-selection region))))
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
          (let ((windows (region-window-list region)))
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
  (let* ((region (current-region compositor))
         (group (and region (region-selection region)))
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

GROUP is a group, its name, or NIL for the focused region's group, and the frame that
moves is the one holding the focused client.  The screen is laid out again and the frame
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

GROUP is a group, its name, or NIL for the focused region's group.  The focused client's
frame leaves its column and becomes the next one, so a stack walks out to the right; a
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

GROUP is a group, the name of one, or NIL for the focused region's group.  The width is
stored as the group's own :COLUMN-WIDTH setting, so the other groups of the region keep
theirs (D148); the value is clamped by ADJUST-COLUMN-WIDTH, which this is the
binding-shaped name for -- a key passes a delta and the focused group, not a group and a
delta.  Returns the new width."
  (adjust-column-width (or (group-designator group compositor)
                           (current-workspace compositor))
                       delta))

(defun adjust-master-ratio (delta &key group (compositor *compositor*))
  "Change the master share of GROUP's region by DELTA and return the new ratio.

GROUP is a group, the name of one, or NIL for the focused region's group.  The ratio is
stored as the group's own :MASTER-RATIO setting (D152), so a binding that widens the
master column in one group leaves the others alone.  It is clamped to 0.1 to 0.9, the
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
command is a no-op there rather than an error.  Returns NIL when the focused region
has no focused client."
  (let* ((region (current-region compositor))
         (workspace (and region (region-selection region)))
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
Alt along with a digit from 1 to 9 shows that group.  The group bindings stop at the
number of groups the focused region actually has, so a key that would name a group
nobody created is never bound.  Alt+Tab is left to the framework's window switcher;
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
  (loop for index below (length (region-groups (current-region compositor)))
        for key = (format nil "~D" (1+ index))
        do (let ((index index))
             (cf:add-keybinding compositor key
                                (lambda ()
                                  (switch-workspace index :compositor compositor))
                                :modifiers input:+modifier-mod1+
                                :description (format nil "group ~D" (1+ index)))))
  compositor)

;;; ---------------------------------------------------------------------------
;;; The loop
;;; ---------------------------------------------------------------------------

(defun prune-workspaces (&optional (compositor *compositor*))
  "Drop clients that have been destroyed or unmapped from every group.

The framework prunes its scene during the render pass, so a closed window is gone from
the draw list but still in the group that placed it.  This is the matching half: a
group that remembered a dead surface would keep a slot for it, and the layout would
leave a hole where a window used to be.  Every region's every group is checked,
because a :TAGS client may be in several at once.  Returns true when something was
removed."
  (let ((removed nil))
    (map-compositor-regions
     (lambda (region)
       (dolist (workspace (coerce (region-groups region) 'list))
         (dolist (window (copy-list (workspace-windows workspace)))
           (unless (or (live-window-p window) (awaiting-first-frame-p window))
             (workspace-remove-window workspace window)
             (setf removed t)))
         (dolist (window (copy-list (workspace-minimized workspace)))
           (unless (or (live-window-p window) (awaiting-first-frame-p window))
             (setf (workspace-minimized workspace)
                   (remove window (workspace-minimized workspace) :test #'eq)
                   removed t))))
       (when (plusp (region-prune-groups region compositor))
         (setf removed t)))
     compositor)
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
  "Put a newly mapped window where the configuration's rules say, or in the current region.

With no matching rule the window joins the frame the current region's selected group is
set up to fill -- an empty frame the user focused, or a new one by the layout's rule --
is raised and takes the keyboard.  A window that maps while its group is hidden is
placed by that group when it is next shown.  A matching rule may name another region,
group, layout or floating placement (PLACE-NEW-WINDOW).  Returns its scene node."
  (let ((node (call-next-method)))
    ;; The window belongs to the output the framework put it on -- the one under the
    ;; pointer -- so that is the output whose region it joins and whose layout arranges
    ;; it.  A rule may still name another output or region, and does.
    (let ((output (and (cf:surface-output surface)
                       (find (cf:surface-output surface) (compositor-outputs compositor)
                             :key #'output-framework))))
      (when output (setf (focused-output compositor) output)))
    (when (current-region compositor)
      ;; Raised first: placement syncs the frame's chrome, and the border is drawn above
      ;; the client, so a raise afterwards would leave the border behind it.
      (let ((shown (scene-node surface)))
        (when shown (cf:raise-window-with-popups compositor shown)))
      (place-new-window compositor surface)
      (let ((shown (scene-node surface)))
        (when shown (setf (scene:node-visible-p shown) t)))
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
      ;; An in-flight layout animation owns the frame's geometry; re-syncing it to
      ;; the layout's final rectangle on every client commit would jump the window
      ;; for one refresh in the middle of the motion.  The client's window-geometry
      ;; clip is not part of that motion: the commit answering the resize configure
      ;; carries the new geometry, and the node must follow it or the wider buffer is
      ;; clipped to the old width for good after the animation ends (D254).
      (if (find-if (lambda (animation)
                     (equal (slot-value animation 'key)
                            (list :layout-frame frame)))
                   (compositor-animations compositor))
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
;;; Configuring outputs, rules and region trees
;;; ---------------------------------------------------------------------------
;;
;; These setters change the running compositor.  A screen's size, a window rule and a
;; layer rule are values on the compositor or the output; installing a region tree
;; replaces the tree and moves the clients that were in the old one by group name.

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
placement; `:enabled` toggles whether the output is drawn while keeping its regions and
windows; `:focus-at-startup` is read once when the session starts.  `:vrr` chooses the
output's variable refresh policy and programs adaptive sync through the framework
output's backend hook; `:tearing` and `:direct-scanout` set the framework output's
per-frame gates, defaulting to true so a configuration that does not mention them keeps
rattoon's behaviour.  Mode, scale and position go through SET-OUTPUT-GEOMETRY, so a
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
    ;; Per-output workspace policy (D315).  :MIN-WORKSPACES is a floor on a dynamic
    ;; inventory, so it switches the output's leaves to :dynamic and makes the groups
    ;; exist; :CYCLIC-WORKSPACES and :WORKSPACE-AXIS are remembered on the leaves, with
    ;; BEGIN-CONFIGURATION restoring rattoon's defaults when a reload omits them.
    (when (member :min-workspaces options)
      (let ((minimum (getf options :min-workspaces)))
        (dolist (region (region-leaves (first (output-regions output))))
          (unless (and (eql minimum (region-minimum region))
                       (eq (region-lifecycle region) :dynamic))
            (setf (region-lifecycle region) :dynamic
                  (region-minimum region) minimum)
            (region-ensure-minimum-groups region compositor)
            (setf changed t)))))
    (when (member :cyclic-workspaces options)
      (let ((wanted (and (getf options :cyclic-workspaces) t)))
        (dolist (region (region-leaves (first (output-regions output))))
          (unless (and (region-cyclic-workspaces-explicit-p region)
                       (eq wanted (region-cyclic-workspaces region)))
            (setf (region-cyclic-workspaces region) wanted
                  (region-cyclic-workspaces-explicit-p region) t)
            (setf changed t)))))
    (when (member :workspace-axis options)
      (let ((wanted (getf options :workspace-axis)))
        (dolist (region (region-leaves (first (output-regions output))))
          (unless (eq wanted (region-workspace-axis region))
            (setf (region-workspace-axis region) wanted)
            (setf changed t)))))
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
drawing the output while keeping its regions and windows.  :FOCUS-AT-STARTUP t moves the
pointer to that output's centre when the session starts.  :VRR is one of :disabled (the
default), :always, :fullscreen (the groups the output shows) or :fullscreen-any (any
group on the output, shown or not); :ADAPTIVE-SYNC t and NIL are kept as aliases for
:always and :disabled, and :VRR wins when both are given.  :TEARING and :DIRECT-SCANOUT
are booleans, both true by default: :TEARING gates the client's wp_tearing_control
request for this output, and :DIRECT-SCANOUT NIL makes the VT backend composite instead
of scanning a fullscreen client's buffer straight to the plane.  :TRANSFORM is not
accepted yet: the framework records a transform but does not rotate rendered pixels.
Regions for this output pass :output NAME to DEFINE-REGION.  :MIN-WORKSPACES makes the
output's leaves :dynamic with that floor (1 to 64), :CYCLIC-WORKSPACES wraps or clamps
workspace stepping and :WORKSPACE-AXIS is :vertical or :horizontal for the overview.
The settings are remembered for a screen with that name that appears later."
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
      (let ((minimum (getf options :min-workspaces)))
        (unless (and (integerp minimum) (<= 1 minimum 64))
          (error ":min-workspaces must be an integer from 1 to 64, not ~S" minimum))))
    (when (member :cyclic-workspaces options)
      (setf (getf options :cyclic-workspaces)
            (and (getf options :cyclic-workspaces) t)))
    (when (member :workspace-axis options)
      (let ((axis (parse-workspace-axis-value (getf options :workspace-axis))))
        (unless axis
          (error ":workspace-axis must be :vertical or :horizontal, not ~S"
                 (getf options :workspace-axis)))
        (setf (getf options :workspace-axis) axis)))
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
selectors -- and placement keys :output, :region, :workspace, :float, :size,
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
          (multiple-value-bind (region group)
              (rule-destination compositor rule :surface window)
            (when (and region group)
              (let ((spec (getf rule :spec))
                    (display (and (option-present-p rule :column-display)
                                  (getf rule :column-display))))
                (when spec
                  (setf (workspace-layout group)
                        (layout-from-spec spec :compositor compositor)))
                (assign-client :client window :region region :group group
                               :float (or (getf rule :float)
                                          (and (option-present-p rule :pinned)
                                               (getf rule :pinned)))
                               :focus nil
                               :default-display display
                               :compositor compositor)
                ;; A rule that asks for a float and lands on a window that is already
                ;; tiled: ASSIGN-CLIENT leaves it in the tile it was in, because a
                ;; window that is new to the group is a different case from one that
                ;; has been arranged in it (WORKSPACE-ADD-WINDOW).  :reapply is the
                ;; file saying "do it to this window too", so the window leaves the
                ;; tile here, before the size and position keys measure the frame it
                ;; will get.
                (when (or (getf rule :float)
                          (and (option-present-p rule :pinned)
                               (getf rule :pinned)))
                  (workspace-float-window group window))
                (when (apply-rule-placement-post window rule compositor)
                  (apply-layout compositor))
                (incf moved)))))))
    moved))

(defun region-tree-clients (node)
  "Every client of every group of NODE, as (CLIENT REGION-NAME GROUP-NAME)."
  (loop for leaf in (region-leaves node)
        append (loop for group across (region-groups leaf)
                     append (loop for client in (workspace-windows group)
                                  collect (list client (region-name leaf)
                                                (workspace-name group))))))

(defun relocate-clients (compositor clients target &key discard-tree)
  "Move recorded CLIENTS onto TARGET, returning how many moved.

CLIENTS is a list of (CLIENT REGION-NAME GROUP-NAME) records as REGION-TREE-CLIENTS returns
them.  TARGET is an output or a region tree; each record goes to the leaf whose name
matches REGION-NAME (or TARGET's primary leaf) and the group whose name matches GROUP-NAME
(or that leaf's selection), through ASSIGN-CLIENT with the keyboard left alone.  A record
whose destination has no group is skipped.

DISCARD-TREE, when given, is the old tree being thrown away: its frames' decoration nodes
are removed once the moves finish, so the nodes of a discarded tree do not outlive it in
the scene.  They are removed after the moves because an output still in the compositor
settles during each ASSIGN-CLIENT and would draw the old frame's chrome again; the frame
snapshot is taken first so a group pruned by the move cannot hide its chrome from this.
The caller owns selecting the destination group when a restoring screen must show a
remembered group first."
  (let* ((tree (etypecase target
                 (rattoon-output (first (output-regions target)))
                 (region-node target)))
         (leaves (region-leaves tree))
         (primary (first leaves))
         (discarded-frames
           (when discard-tree
             (loop for leaf in (region-leaves discard-tree)
                   append (loop for group across (region-groups leaf)
                                append (group-frames group)))))
         (moved 0))
    (dolist (move clients)
      (destructuring-bind (client region-name group-name) move
        (let* ((leaf (or (and region-name
                              (find region-name leaves
                                    :key #'region-name :test #'string-equal))
                         primary))
               (group (and leaf
                           (or (region-group leaf group-name)
                               (region-selection leaf)))))
          (when group
            (assign-client :client client :region leaf :group group
                           :focus nil :compositor compositor)
            (incf moved)))))
    (dolist (frame discarded-frames)
      (remove-frame-decoration frame))
    moved))

(defun install-region-tree-object (compositor output tree)
  "Give OUTPUT TREE, relocating the clients of the old tree by region and group name.

A client that was in the old tree moves to the group of the same name in the region of
the same name, or to the primary leaf's selection when there is no such name; nothing is
closed and the old frames' chrome is removed.  Returns TREE."
  (let* ((old (first (output-regions output)))
         (clients (and old (region-tree-clients old))))
    (setf (output-regions output) (list tree))
    (dolist (leaf (region-leaves tree))
      (setf (region-output leaf) output))
    (apply-workspace-rules-to-tree compositor tree)
    ;; CONFIGURE-OUTPUT may have named per-output workspace policy (:MIN-WORKSPACES,
    ;; :CYCLIC-WORKSPACES, :WORKSPACE-AXIS) before the file described this tree; a newly
    ;; installed tree has to receive the options that policy remembered (D315).
    (let ((options (cdr (assoc (string-downcase (output-name output))
                               (compositor-configured-outputs compositor)
                               :test #'string-equal))))
      (when options
        (apply-output-settings-to compositor output options)))
    (relocate-clients compositor clients tree :discard-tree old)
    tree))

(defun install-output-region-tree (compositor output)
  "Give OUTPUT the region tree the configuration describes for it, and return it.

An output-specific description wins; otherwise the description for every output
applies.  With no description at all the output keeps a one-region screen with the
groups it already had, which is what a session with no configuration and a screen
plugged into a file that does not name it both get."
  (let* ((name (string-downcase (output-name output)))
         (regions (or (config-region-descriptions compositor name)
                      (config-region-descriptions compositor nil)))
         (split (or (config-region-split compositor name)
                    (config-region-split compositor nil)))
         (tree (cond
                 ((and split regions)
                  (make-region-tree split regions output compositor))
                 (regions
                  (region-from-description (first regions) output compositor))
                 (t (default-region-tree-for-output output)))))
    (install-region-tree-object compositor output tree)
    (apply-layout compositor)
    (sync-usable-area compositor)
    tree))
