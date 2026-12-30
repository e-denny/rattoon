;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; gestures.lisp: touchpad swipe actions and hot corners (D335).
;;;;
;;;; Both are pointer-driven configuration actions that reuse the compositor's
;;;; own verbs.  A touchpad swipe claims a three- or four-finger gesture from the
;;;; framework before it reaches a client, follows the accumulated travel, and on
;;;; release runs the direction's configured action: a workspace switch or the
;;;; overview, or nothing (which forwards the gesture as before).  A hot corner is
;;;; a dwell timer armed by pointer motion in an eight-pixel corner of an output;
;;;; leaving the corner cancels it, firing runs a configured Lisp action once per
;;;; dwell, and fullscreen, exclusive-keyboard layers, a grab and a locked session
;;;; suppress it.  The defaults claim and trigger nothing, preserving rattoon's
;;;; previous pass-through behaviour.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Touchpad swipe actions
;;; ---------------------------------------------------------------------------

(defparameter +swipe-gesture-threshold+ 16.0d0
  "How far a swipe must travel, in surface units, before a direction is chosen.

A short travel is still consumed by a finger count the configuration claimed, so a
client never receives a partial gesture, but it runs no action; 16 units is the same
short-travel scale rattoon uses to decide a gesture is meant." )

(defun touchpad-gesture-settings (compositor)
  "COMPOSITOR's normalised touchpad gesture table, or NIL when none is configured."
  (getf (getf (cf:compositor-pointer-settings compositor) :touchpad) :gestures))

(defun gesture-action-for (compositor fingers direction)
  "The action configured for a FINGERS-finger swipe in DIRECTION on COMPOSITOR.

Returns :WORKSPACES, :OVERVIEW or :NONE.  A finger count or direction the configuration
does not name answers :NONE, so an unconfigured gesture keeps reaching the client."
  (let* ((key (case fingers
                (3 :three-finger)
                (4 :four-finger)
                (t nil)))
         (table (and key (getf (touchpad-gesture-settings compositor) key))))
    (or (and table (getf table direction)) :none)))

(defun gesture-fingers-configured-p (compositor fingers)
  "True when any direction of FINGERS (3 or 4) has a non-:NONE swipe action.

A finger count with no action in any direction is not claimed at all, which is how
Umbriel's \"when all four directions are none, swipes go to the focused application\"
rule is kept without losing a claimed :NONE direction that should do nothing."
  (and (member fingers '(3 4))
       (some (lambda (direction)
               (not (eq :none (gesture-action-for compositor fingers direction))))
             '(:up :down :left :right))))

(defun swipe-direction-from-travel (dx dy)
  "The dominant swipe direction of accumulated travel (DX, DY), or NIL when still.

Positive X is :RIGHT and positive Y is :DOWN, matching libinput's surface delta
signs; the larger absolute axis wins and a tie goes to the horizontal axis."
  (when (or (not (zerop dx)) (not (zerop dy)))
    (if (>= (abs dx) (abs dy))
        (if (plusp dx) :right :left)
        (if (plusp dy) :down :up))))

(defun run-swipe-gesture-action (compositor fingers dx dy)
  "Run the configured action for the completed FINGERS-finger swipe (DX, DY).

The action runs once on release and only after the travel passed the short-travel
threshold.  :WORKSPACES steps the focused region's group with the same wrapping and
dynamic-growth rules as SWITCH-WORKSPACE: down/right is next and up/left previous, the
same direction the wheel's ScrollDown/ScrollUp bindings use.  :OVERVIEW toggles the
overview.  :NONE runs nothing (the gesture was consumed because another direction of
this finger count is configured)."
  (let ((direction (when (>= (max (abs dx) (abs dy)) +swipe-gesture-threshold+)
                     (swipe-direction-from-travel dx dy))))
    (when direction
      (let ((*suppress-focus-warp* t))
        (case (gesture-action-for compositor fingers direction)
          (:workspaces
           (switch-workspace (if (member direction '(:down :right)) :next :previous)
                             :compositor compositor))
          (:overview
           (overview-toggle compositor))
          (:none nil))))))

(defmethod cf:on-pointer-gesture ((compositor rattoon-compositor) gesture phase
                                  &key fingers time dx dy scale rotation cancelled)
  "Claim a configured three- or four-finger swipe and run its action on release.

The framework asks this seam before forwarding a gesture to the focused client's
gesture objects.  A swipe whose finger count has at least one configured direction is
claimed from :BEGIN through :END, accumulated as libinput's per-update deltas, and its
direction's action runs on a non-cancelled :END.  A finger count with no action, any
pinch or hold, and a locked session answer NIL so the gesture is forwarded exactly as
before; a cancelled claimed swipe is consumed and runs nothing."
  (declare (ignore time scale rotation))
  (when (and (eq gesture :swipe) (not (cf:compositor-locked-p compositor)))
    (case phase
      (:begin
       (setf (compositor-gesture-swipe compositor) nil)
       (when (and (integerp fingers)
                  (member fingers '(3 4))
                  (gesture-fingers-configured-p compositor fingers))
         (setf (compositor-gesture-swipe compositor)
               (list :fingers fingers :dx 0d0 :dy 0d0))
         t))
      (:update
       (let ((state (compositor-gesture-swipe compositor)))
         (when state
           (setf (getf state :dx) (+ (getf state :dx) (or dx 0d0))
                 (getf state :dy) (+ (getf state :dy) (or dy 0d0)))
           t)))
      (:end
       (let ((state (compositor-gesture-swipe compositor)))
         (when state
           (setf (compositor-gesture-swipe compositor) nil)
           (unless cancelled
             (run-swipe-gesture-action compositor (getf state :fingers)
                                       (getf state :dx) (getf state :dy)))
           t)))
      (t nil))))

(defun reset-touchpad-gestures (compositor)
  "Forget COMPOSITOR's in-flight swipe, returning COMPOSITOR.

Called by BEGIN-CONFIGURATION when the pointer settings are reset, so a reload
during a gesture does not leave a half-accumulated swipe waiting for a release."
  (setf (compositor-gesture-swipe compositor) nil)
  compositor)

;;; ---------------------------------------------------------------------------
;;; Hot corners
;;; ---------------------------------------------------------------------------

(defconstant +hot-corner-extent+ 8
  "Width of each output corner's square trigger zone in logical pixels, as Umbriel uses.")

(defconstant +hot-corner-delay-default-ms+ 500
  "Default dwell before a hot corner runs its action, in milliseconds.")

(defconstant +hot-corner-delay-max-ms+ 10000
  "Largest accepted hot-corner delay, in milliseconds.")

(defparameter +hot-corner-names+
  '(:top-left :top-right :bottom-left :bottom-right)
  "The four corner names SET-HOT-CORNERS accepts, in a stable order.")

(defun hot-corner-name (value)
  "VALUE as one of the four hot-corner keywords, or an error naming the alternatives."
  (let ((keyword (pointer-keyword value)))
    (unless (member keyword +hot-corner-names+)
      (error "unknown hot corner ~S; write :top-left, :top-right, :bottom-left or :bottom-right"
             value))
    keyword))

(defun hot-corner-action-function (action corner)
  "ACTION normalised to a zero-argument function for CORNER, or NIL.

A function is taken as is, a symbol naming a function uses that symbol's function, and a
quoted Lisp form becomes a closure that evaluates it at trigger time.  A form may be a
single call such as (launch \"kitty\") or a (lambda () ...) expression; the symbols in
a quoted form were interned by the reader in the configuration file's package, so the
closure runs in the same package the file used."
  (cond
    ((null action) nil)
    ((functionp action) action)
    ((and (symbolp action) (fboundp action)) (symbol-function action))
    ((consp action)
     (let ((head (and (symbolp (first action)) (symbol-name (first action)))))
       (if (and head (member head '("LAMBDA" "FUNCTION") :test #'string-equal))
           (let ((function (eval action)))
             (unless (functionp function)
               (error "hot corner ~S :action ~S does not name a function" corner action))
             function)
           (compile nil `(lambda () ,action)))))
    (t (error "hot corner ~S :action must be a function, a symbol naming one, or a Lisp form, not ~S"
              corner action))))

(defun normalize-hot-corner (corner value)
  "Normalise one hot corner's VALUE plist for CORNER.

An omitted corner or NIL disables it with the default delay and no action.  :ENABLED
defaults NIL, :DELAY-MS is an integer 0..10000 defaulting to 500, and :ACTION is a
function or quoted Lisp form; an enabled corner without an action is refused because it
would be a corner that does nothing.  The action is compiled even while disabled, as
Umbriel validates disabled corners' actions (D335)."
  (unless (or (null value) (pointer-option-plist-p value))
    (error "hot corner ~S must be a plist of :enabled, :delay-ms and :action, not ~S"
           corner value))
  (let ((enabled nil)
        (delay +hot-corner-delay-default-ms+)
        (action nil)
        (action-present-p nil))
    (loop for rest on value by #'cddr
          for key = (first rest)
          for argument = (second rest)
          do (case key
               (:enabled (setf enabled (pointer-boolean argument)))
               (:delay-ms
                (unless (and (integerp argument)
                             (<= 0 argument +hot-corner-delay-max-ms+))
                  (error "hot corner ~S :delay-ms must be an integer from 0 to ~D, not ~S"
                         corner +hot-corner-delay-max-ms+ argument))
                (setf delay argument))
               (:action
                (setf action-present-p t
                      action (hot-corner-action-function argument corner)))
               (t (error "unknown hot corner option ~S" key))))
    (when (and enabled (not action-present-p))
      (error "hot corner ~S is enabled but has no :action" corner))
    (list :enabled enabled :delay-ms delay :action action)))

(defun clear-hot-corner-timer (compositor)
  "Cancel COMPOSITOR's pending hot-corner timer, if any, and return COMPOSITOR."
  (let ((timer (compositor-hot-corner-timer compositor)))
    (when timer
      (let ((display (cf:compositor-display compositor)))
        (when display
          (reactor:cancel-timer (srv:display-reactor display) timer)))
      (setf (compositor-hot-corner-timer compositor) nil)))
  compositor)

(defun clear-hot-corner-state (compositor)
  "Cancel the hot-corner timer and forget the pending and fired corners."
  (clear-hot-corner-timer compositor)
  (setf (compositor-hot-corner-pending compositor) nil
        (compositor-hot-corner-fired compositor) nil)
  compositor)

(defun reset-hot-corners (compositor)
  "Disable every hot corner on COMPOSITOR and clear its timer state.

Called by BEGIN-CONFIGURATION before a reload evaluates the new file, so a file that
no longer calls SET-HOT-CORNERS leaves no corner armed."
  (clear-hot-corner-state compositor)
  (setf (compositor-hot-corners compositor) nil)
  compositor)

(defun set-hot-corners (&rest options)
  "Set the output hot corners: :TOP-LEFT, :TOP-RIGHT, :BOTTOM-LEFT and :BOTTOM-RIGHT.

Each corner takes a plist with :ENABLED (default NIL), :DELAY-MS (integer 0 to 10000,
default 500) and :ACTION (a function, a symbol naming one, or a quoted Lisp form such
as (overview-toggle), evaluated when the corner fires).  The call owns the whole hot
corner section: an omitted corner is disabled, and a reload starts with every corner
off through BEGIN-CONFIGURATION.  An enabled corner needs an action, and an unknown
corner key is refused by name.

The pointer must rest within eight logical pixels of the corner for the delay, measured
on the reactor's monotonic clock; leaving cancels the pending timer, and a corner runs
once per dwell until the pointer leaves it (D335).  Returns the normalised corner plist."
  (let* ((compositor (config-compositor))
         (plist (copy-list options))
         (normalized '()))
    (loop for rest on plist by #'cddr
          for key = (first rest)
          do (when (null (cdr rest))
               (error "set-hot-corners: ~S has no value" key))
             (hot-corner-name key))
    (dolist (corner +hot-corner-names+)
      (setf (getf normalized corner)
            (normalize-hot-corner corner (getf plist corner))))
    (clear-hot-corner-state compositor)
    (setf (compositor-hot-corners compositor) normalized)
    normalized))

(defun hot-corner-at (compositor x y)
  "The output corner nearest (X, Y), and its output, or NIL and NIL.

A corner claims the point when both its horizontal and vertical distances from the
output's corner are at most +HOT-CORNER-EXTENT+ logical pixels.  The output is the one
whose rectangle contains the point; outside every output answers NIL."
  (let ((output (find-if (lambda (candidate)
                           (and (cf:output-enabled-p candidate)
                                (cf:output-contains-p candidate x y)))
                         (cf:compositor-outputs compositor))))
    (when output
      (let* ((left (- x (cf:output-x output)))
             (right (- (+ (cf:output-x output) (cf:output-width output) -1) x))
             (top (- y (cf:output-y output)))
             (bottom (- (+ (cf:output-y output) (cf:output-height output) -1) y))
             (horizontal (min left right))
             (vertical (min top bottom)))
        (when (and (<= horizontal +hot-corner-extent+)
                   (<= vertical +hot-corner-extent+))
          (values (if (<= left right)
                      (if (<= top bottom) :top-left :bottom-left)
                      (if (<= top bottom) :top-right :bottom-right))
                  output))))))

(defun output-focused-window-fullscreen-p (compositor output)
  "True when OUTPUT's shown group's focused window is in real fullscreen.

The test follows the output containing the corner rather than the globally focused
output, so a fullscreen window on another monitor does not suppress it; a retained
fullscreen window that is not the shown group's focused window does not either.  A
windowed fullscreen keeps an ordinary slot, so it is not a fullscreen view here."
  (let ((model (model-output-for compositor output)))
    (when model
      (dolist (region (region-leaves (first (output-regions model))))
        (let* ((group (region-selection region))
               (window (and group (workspace-focused group))))
          (when (and window
                     (client-fullscreen-p window)
                     (srv:surface-mapped-p window)
                     (eq (cf:surface-output window) output))
            (return-from output-focused-window-fullscreen-p t))))))
  nil)

(defun hot-corner-suppressed-p (compositor output)
  "True when a hot corner on OUTPUT is inactive for COMPOSITOR's current state.

A locked session, an active grab, an exclusive-keyboard layer surface (unless the
overview is open, whose own modal keyboard the layers do not block) and a fullscreen
focused window on OUTPUT all suppress the corner."
  (or (cf:compositor-locked-p compositor)
      (cf:compositor-grab compositor)
      (and (cf:layer-exclusive-focus-held-p compositor)
           (null (compositor-overview compositor)))
      (output-focused-window-fullscreen-p compositor output)))

(defun hot-corner-fired (compositor)
  "The dwell timer for COMPOSITOR's pending corner elapsed: run its action if valid.

This is the timer callback and the function a test calls instead of waiting, keeping the
decision and the clock apart.  The corner must still contain the pointer, be enabled and
not suppressed; the fired corner is latched so staying in it does not trigger again
until the pointer leaves.  Errors from the action are logged rather than propagated out
of the timer.  Returns the action's value or NIL."
  (setf (compositor-hot-corner-timer compositor) nil)
  (let ((pending (compositor-hot-corner-pending compositor)))
    (when pending
      (setf (compositor-hot-corner-pending compositor) nil)
      (multiple-value-bind (corner output)
          (hot-corner-at compositor
                         (cf:compositor-cursor-x compositor)
                         (cf:compositor-cursor-y compositor))
        (let ((entry (and (eq corner pending)
                          (getf (compositor-hot-corners compositor) pending))))
          (when (and entry
                     output
                     (getf entry :enabled)
                     (getf entry :action)
                     (not (hot-corner-suppressed-p compositor output)))
            (setf (compositor-hot-corner-fired compositor) pending)
            (let ((action (getf entry :action)))
              (handler-case (funcall action)
                (error (condition)
                  (srv:log-message :warn
                                   "rattoon: hot corner ~(~A~) action signalled: ~A"
                                   pending condition)
                  nil)))))))))

(defun update-hot-corners (compositor)
  "Arm, keep or cancel COMPOSITOR's hot-corner timer for the pointer's current place.

Called after a pointer motion.  Moving into an enabled corner arms its delay (or fires
immediately for delay 0); staying in the same corner leaves the timer alone and does not
re-arm a corner that already fired; leaving the corner, or moving to a disabled or
suppressed one, cancels the timer and clears the latch.  Returns COMPOSITOR."
  (let ((corner nil)
        (output nil))
    (when (compositor-hot-corners compositor)
      (multiple-value-setq (corner output)
        (hot-corner-at compositor
                       (cf:compositor-cursor-x compositor)
                       (cf:compositor-cursor-y compositor))))
    (if (null corner)
        (clear-hot-corner-state compositor)
        (let ((entry (getf (compositor-hot-corners compositor) corner)))
          (if (or (null entry)
                  (not (getf entry :enabled))
                  (null (getf entry :action))
                  (hot-corner-suppressed-p compositor output))
              (clear-hot-corner-state compositor)
              (let ((pending (compositor-hot-corner-pending compositor))
                    (fired (compositor-hot-corner-fired compositor)))
                (cond
                  ((eq fired corner) nil)
                  ((and (eq pending corner)
                        (compositor-hot-corner-timer compositor))
                   nil)
                  (t
                   (clear-hot-corner-timer compositor)
                   (setf (compositor-hot-corner-pending compositor) corner)
                   (let ((delay (getf entry :delay-ms)))
                     (if (zerop delay)
                         (hot-corner-fired compositor)
                         (setf (compositor-hot-corner-timer compositor)
                               (reactor:add-timer
                                (srv:display-reactor (cf:compositor-display compositor))
                                (/ delay 1000.0d0)
                                (lambda (timer)
                                  (declare (ignore timer))
                                  (hot-corner-fired compositor)))))))))))))
  compositor)
