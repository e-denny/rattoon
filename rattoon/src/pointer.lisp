;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; pointer.lisp: what the pointer asks of the keyboard.
;;;;
;;;; A compositor has one keyboard and one pointer, and who owns the keys is a policy
;;;; question with two honest answers: click-to-focus, where a press decides, and
;;;; follow-the-mouse, where the window under the pointer has them while it rests there.
;;;; The framework's press path is click-to-focus and stays the default; this file adds
;;;; the second answer as a setting, because it is a matter of taste and not of protocol.
;;;;
;;;; The two answers are not exclusive: follow-the-mouse still lets a press focus -- and
;;;; raise -- below, so a session that follows the mouse can click a window that is under
;;;; another without the keyboard moving back to the one on top.  Nothing here focuses a
;;;; window the person did not point at: the pointer is moved by a device, and a window
;;;; that maps under a resting pointer waits for the next motion, which is what a person
;;;; produces before typing anyway.
;;;;
;;;; A delay is a timer, not a poll: the motion arms one, the next motion replaces it,
;;;; and the frame the timer fires in focuses whatever the pointer has settled on.  The
;;;; clock is the reactor's, which is the same clock the idle policy uses.
;;;;
;;;; Scrolling is the pointer's other half.  A scroll with a modifier held may name a
;;;; command -- wheel down for the next group, wheel up for the last -- and is then the
;;;; compositor's, while an ordinary scroll is the client's.  The binding lives in the
;;;; same table a key does, under the names ScrollUp, ScrollDown, ScrollLeft and
;;;; ScrollRight, so a file writes (define-key "Super+ScrollDown" (switch-workspace :next)) and
;;;; a reload diffs it like any other binding; what this file adds is the reading of an
;;;; axis event as one of those names, and the cooldown that turns a stream of them into
;;;; one command per gesture.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Following the mouse
;;; ---------------------------------------------------------------------------

(defun focus-mode-value (value what)
  "Normalise VALUE to one of :OFF, :SLOPPY or :ALWAYS, or signal an error naming WHAT.

Strings and keywords are both accepted so a configuration may write Umbriel's
\"sloppy\" or rattoon's :sloppy; a boolean is accepted for the old
:focus-follows-mouse key by the caller, not here (D336)."
  (let ((keyword (if (stringp value)
                     (intern (substitute #\- #\_ (string-upcase value)) :keyword)
                     value)))
    (unless (member keyword '(:off :sloppy :always))
      (error "~A must be :off, :sloppy or :always, not ~S" what value))
    keyword))

(defun set-focus-mode (compositor mode &key (delay nil delay-supplied-p))
  "Give COMPOSITOR focus MODE (:OFF, :SLOPPY or :ALWAYS) and return COMPOSITOR.

DELAY keeps the existing follow-the-mouse rest delay when omitted; a supplied NIL
clears it.  Turning the mode off cancels any pending rest or hover raise, and :OFF
keeps FOCUS-FOLLOWS-MOUSE NIL for callers that still read the boolean (D336)."
  (set-focus-follows-mouse
   compositor (focus-mode-value mode "focus mode")
   :delay (if delay-supplied-p delay (compositor-focus-follow-delay compositor))))

(defun focus-under-pointer (compositor)
  "Give the keyboard to the window under the pointer, and return it, or NIL.

The window takes the keys without being raised unless :HOVER-RAISES asks for that,
because moving the mouse is not pressing a button.  A session in :SLOPPY mode focuses
the window the pointer enters; :ALWAYS means the same call is also made when a layout
settles under a still pointer.  Nothing happens when nothing takes the keys: the
pointer over the bare output, a bar or a notification whose role does not want them, a
lock screen, a window that already has them, and a drag-and-drop in flight, where the
window that was dragged from must keep hearing the keys until the drop.

A scrolling layout's :FOLLOWS-MOUSE-MAX-SCROLL caps how many viewport widths the strip
may scroll to reveal a hovered column; a hover that would scroll further changes
nothing.  A dialog attached to the focused window keeps focus while the pointer moves
over its parent, so the pointer can reach the dialog (D336)."
  (let ((seat (cf:compositor-seat compositor)))
    (when (and seat
               (not (eq (compositor-focus-mode compositor) :off))
               (not (srv:data-drag-active-p seat))
               (not (cf:compositor-grab compositor))
               (not (compositor-overview compositor))
               (not (cf:compositor-locked-p compositor)))
      (multiple-value-bind (surface) (cf:surface-under-cursor compositor)
        (cond
          ((null surface)
           (cancel-hover-raise compositor)
           nil)
          ((and (not (eq surface (srv:seat-keyboard-focus seat)))
                (cf:shell-takes-keyboard-focus
                 compositor (srv:surface-shell-surface surface))
                (hover-focus-allowed-p compositor surface)
                (not (hover-parent-protected-p compositor surface)))
           (let ((*hover-focus-in-progress* t))
             (cf:focus-surface compositor surface)
             (reconcile-focus compositor))
           (update-hover-raise compositor surface)
           surface)
          ((eq surface (srv:seat-keyboard-focus seat))
           (update-hover-raise compositor surface)
           surface)
          (t
           (cancel-hover-raise compositor)
           nil))))))

(defun hover-focus-allowed-p (compositor surface)
  "True when revealing SURFACE would scroll at most :FOLLOWS-MOUSE-MAX-SCROLL.

A floating window and a layout that does not scroll have nothing to gate.  A tiled
window in a scrolling strip contributes the horizontal scroll needed to bring its
column fully inside the region, divided by the region width; a limit of 0.0 therefore
allows only columns already fully visible (D336)."
  (let ((limit (compositor-follows-mouse-max-scroll compositor)))
    (or (null limit)
        (let* ((frame (window-frame surface compositor))
               (group (and frame (frame-workspace frame compositor)))
               (area (and group (workspace-area group)))
               (layout (and group (workspace-effective-layout group))))
          (or (null frame) (null group) (null area)
              (not (typep layout 'scrolling))
              (member frame (workspace-floating-frames group) :test #'eq)
              (<= (scrolling-reveal-fraction group area frame) limit))))))

(defun scrolling-reveal-fraction (group area frame)
  "How many viewport widths scrolling is needed to show FRAME fully in AREA.

The frame's current rectangle already carries the strip's offset.  A frame fully inside
the area needs no scroll; one crossing an edge needs the distance to that edge divided
by the area width (D336)."
  (destructuring-bind (area-x area-y area-width area-height) area
    (let ((entry (find frame
                       (workspace-frame-rects group area-x area-y
                                              area-width area-height)
                       :key #'first :test #'eq)))
      (if (null entry)
          0d0
          (let* ((rect (rest entry))
                 (x (first rect))
                 (width (third rect))
                 (left area-x)
                 (right (+ left area-width))
                 (overflow (max 0 (- left x) (- (+ x width) right))))
            (/ (coerce overflow 'double-float)
               (max 1 area-width)))))))

(defun hover-parent-protected-p (compositor surface)
  "True when SURFACE is an ancestor of the currently focused transient window.

Umbriel keeps a dialog focused while the pointer moves over its parent so the person can
reach the dialog; rattoon identifies the relation through the xdg parent window chain
(D336)."
  (let ((focused (srv:seat-keyboard-focus (cf:compositor-seat compositor))))
    (when (and focused surface (not (eq focused surface)))
      (loop for parent = (surface-parent-window focused)
            repeat 16
            while parent
            do (when (eq parent surface)
                 (return-from hover-parent-protected-p t))
               (setf parent (surface-parent-window parent))))
    nil))

(defun cancel-focus-follow-timer (compositor)
  "Forget COMPOSITOR's pending follow-the-mouse step, and return COMPOSITOR.

A timer that has already fired is left to the reactor, which drops it; the slot is what
this clears, so nothing fires twice for one rest."
  (let ((timer (compositor-focus-follow-timer compositor)))
    (when timer
      (reactor:cancel-timer (srv:display-reactor (cf:compositor-display compositor)) timer)
      (setf (compositor-focus-follow-timer compositor) nil)))
  compositor)

(defun arm-focus-follow-timer (compositor delay)
  "Arrange FOCUS-FOLLOW-FIRED after DELAY seconds, replacing one already armed.

DELAY is a positive number of seconds, measured on the monotonic clock.  Replacing rather
than adding a second timer is what makes the delay \"how long the pointer has rested\":
every motion restarts the clock, so a pointer crossing the screen never stops on a window
it merely passed over."
  (cancel-focus-follow-timer compositor)
  (setf (compositor-focus-follow-timer compositor)
        (reactor:add-timer (srv:display-reactor (cf:compositor-display compositor))
                           delay
                           (lambda (timer)
                             (declare (ignore timer))
                             (focus-follow-fired compositor))))
  compositor)

(defun focus-follow-fired (compositor)
  "The pointer has rested for the configured delay: the keyboard follows it.

This is the timer's callback and the function a test calls instead of waiting, so the
decision and the clock stay apart.  Returns what FOCUS-UNDER-POINTER returns."
  (setf (compositor-focus-follow-timer compositor) nil)
  (focus-under-pointer compositor))

(defun set-focus-follows-mouse (compositor follows-p &key delay)
  "Make COMPOSITOR's keyboard follow the pointer, or stop it following; return COMPOSITOR.

FOLLOWS-P is true (or :SLOPPY) to follow the pointer when it enters a window, :ALWAYS
to also refocus under a still pointer after layout settles, or NIL/:OFF to leave the
keyboard where a press put it.  The two keyword modes are the Umbriel focus modes
(D336).  DELAY, when given and positive, is how long the pointer must rest on a window
before the keyboard moves there; NIL or zero is at once.  A delay is kept even while
following is off, so turning it back on does not lose the setting.  Signals an error
for a delay that is negative or not a number, which is a configuration mistake rather
than a policy."
  (when (and delay (not (and (realp delay) (not (minusp delay)))))
    (error "the follow-the-mouse delay must be a non-negative number of seconds or NIL, not ~S"
           delay))
  (let* ((keyword (cond ((member follows-p '(:off :sloppy :always)) follows-p)
                        ((stringp follows-p)
                         (intern (substitute #\- #\_ (string-upcase follows-p)) :keyword))
                        (follows-p :sloppy)
                        (t :off)))
         (mode (focus-mode-value keyword "focus mode")))
    (setf (compositor-focus-mode compositor) mode
          (compositor-focus-follows-mouse compositor) (not (eq mode :off))
          (compositor-focus-follow-delay compositor)
          (and delay (plusp delay) (coerce delay 'double-float)))
    (unless (not (eq mode :off))
      (cancel-focus-follow-timer compositor)
      (cancel-hover-raise compositor)))
  compositor)

;;; ---------------------------------------------------------------------------
;;; Hover raising
;;; ---------------------------------------------------------------------------

(defun cancel-hover-raise (compositor)
  "Cancel COMPOSITOR's pending hover raise and forget the hovered window."
  (let ((timer (compositor-hover-raise-timer compositor)))
    (when timer
      (let ((display (cf:compositor-display compositor)))
        (when display
          (reactor:cancel-timer (srv:display-reactor display) timer)))
      (setf (compositor-hover-raise-timer compositor) nil)))
  (setf (compositor-hover-raise-pending compositor) nil)
  compositor)

(defun hover-raise-fired (compositor)
  "The hover dwell elapsed: raise COMPOSITOR's hovered window if it is still valid.

The timer callback and the function a test calls, keeping the decision and the clock
apart.  Raises the window without replaying focus, and leaves the window recorded as
already hovered until the pointer leaves so staying on it does not arm again (D336)."
  (setf (compositor-hover-raise-timer compositor) nil)
  (let ((surface (compositor-hover-raise-pending compositor)))
    (when surface
      (let ((seat (cf:compositor-seat compositor))
            (hovered (cf:surface-under-cursor compositor)))
        (if (and (compositor-hover-raises compositor)
                 (not (eq (compositor-focus-mode compositor) :off))
                 (eq surface hovered)
                 (eq surface (and seat (srv:seat-keyboard-focus seat)))
                 (live-window-p surface))
            (let ((node (scene-node surface)))
              (when node (cf:raise-window-with-popups compositor node))
              surface)
            (progn
              (cancel-hover-raise compositor)
              nil))))))

(defun update-hover-raise (compositor surface)
  "Record SURFACE as the hovered window and arm or run the hover raise for it.

A move onto a new window replaces any previous pending raise; moving over the window
the timer is already for leaves the clock alone; a window whose raise already fired
stays remembered so a resting pointer does not raise it again until it leaves (D336)."
  (when (and (compositor-hover-raises compositor)
             (not (eq (compositor-focus-mode compositor) :off))
             surface
             (live-window-p surface))
    (unless (eq surface (compositor-hover-raise-pending compositor))
      (cancel-hover-raise compositor)
      (setf (compositor-hover-raise-pending compositor) surface)
      (let ((delay (compositor-hover-raise-delay-ms compositor)))
        (if (<= delay 0)
            (hover-raise-fired compositor)
            (setf (compositor-hover-raise-timer compositor)
                  (reactor:add-timer
                   (srv:display-reactor (cf:compositor-display compositor))
                   (/ delay 1000.0d0)
                   (lambda (timer)
                     (declare (ignore timer))
                     (hover-raise-fired compositor))))))))
  surface)

(defun reset-focus-policy (compositor)
  "Return COMPOSITOR's focus and hover policy to the built-in defaults.

BEGIN-CONFIGURATION calls this before a reload: the focus mode, delay, scroll limit,
hover raise and refocus raise all belong to the file, and any pending timer must not
fire for the previous file (D336)."
  (cancel-focus-follow-timer compositor)
  (cancel-hover-raise compositor)
  (setf (compositor-focus-mode compositor) :off
        (compositor-focus-follows-mouse compositor) nil
        (compositor-focus-follow-delay compositor) nil
        (compositor-follows-mouse-max-scroll compositor) nil
        (compositor-hover-raises compositor) nil
        (compositor-hover-raise-delay-ms compositor) 0
        (compositor-refocus-raises compositor) nil)
  compositor)

(defun maybe-focus-pointer-after-layout (compositor)
  "In :ALWAYS focus mode, let a settled layout move focus to the window under the pointer.

Called from APPLY-LAYOUT; the layout may have put a different window under a stationary
pointer, and :ALWAYS is the mode that promises to follow that (D336)."
  (when (and (eq (compositor-focus-mode compositor) :always)
             (not *pointer-warping*)
             (not (compositor-overview compositor)))
    (focus-under-pointer compositor))
  compositor)

;;; ---------------------------------------------------------------------------
;;; Cursor warping to focused and opened windows
;;; ---------------------------------------------------------------------------

(defun window-warp-target (compositor surface)
  "The point at the centre of SURFACE's visible frame on screen, or NIL.

The frame's drawn rectangle is intersected with its output, so a window partly offscreen
still lands the pointer on a visible part; a fullscreen window covers the whole output
and uses that.  Returns two values X and Y in output space (D336)."
  (let* ((frame (window-frame surface compositor))
         (rect (or (and frame (frame-visual-rect frame compositor))
                   (let ((node (scene-node surface)))
                     (when node
                       (list (scene:node-x node) (scene:node-y node)
                             (scene:node-width node) (scene:node-height node)))))))
    (when rect
      (destructuring-bind (x y width height) rect
        (let* ((output (or (cf:surface-output surface)
                           (cf:compositor-primary-output compositor)))
               (ox (if output (cf:output-x output) 0))
               (oy (if output (cf:output-y output) 0))
               (ow (if output (cf:output-width output) width))
               (oh (if output (cf:output-height output) height))
               (left (max x ox))
               (top (max y oy))
               (right (min (+ x width) (+ ox ow)))
               (bottom (min (+ y height) (+ oy oh)))
               (left (if (< left right) left ox))
               (right (if (< left right) right (+ ox ow)))
               (top (if (< top bottom) top oy))
               (bottom (if (< top bottom) bottom (+ oy oh))))
          (values (round (/ (+ left right) 2))
                  (round (/ (+ top bottom) 2))))))))

(defun warp-to-window (compositor surface)
  "Move COMPOSITOR's pointer to the visible centre of SURFACE and return true, or NIL.

Binds *POINTER-WARPING* so the hover and corner policies do not treat the carried
pointer as a new hover, then calls the framework's warp seam (D336)."
  (multiple-value-bind (x y) (window-warp-target compositor surface)
    (when (and x y)
      (let ((*pointer-warping* t))
        (cf:warp-pointer compositor x y)))))

(defun maybe-warp-focused-window (compositor surface)
  "When :FOLLOWS-FOCUS is on, carry the pointer to SURFACE's centre; returns true if moved.

Called for keyboard focus changes, keyboard window moves and activations from the
desktop shell.  Pointer-driven focus, new-window focus, gestures and replacement focus
after a close do not call this path, matching Umbriel's list of exceptions (D336)."
  (when (and (compositor-cursor-follows-focus compositor)
             surface
             (live-window-p surface)
             (not (cf:compositor-locked-p compositor))
             (not (cf:compositor-grab compositor))
             (not (compositor-overview compositor)))
    (warp-to-window compositor surface)))

(defun maybe-warp-opened-window (compositor surface)
  "When :WARP-ON-OPEN is on and SURFACE took focus as it opened, warp to its centre.

A window that opened without focus, an attached dialog whose focus went to its parent,
and a window that opened while a pointer button is down do not move the pointer (D336)."
  (let ((seat (cf:compositor-seat compositor)))
    (when (and (compositor-cursor-warp-on-open compositor)
               surface
               (live-window-p surface)
               (eq surface (and seat (srv:seat-keyboard-focus seat)))
               (null (and seat (srv:seat-pressed-buttons seat)))
               (null (surface-parent-window surface))
               (not (cf:compositor-locked-p compositor))
               (not (cf:compositor-grab compositor))
               (not (compositor-overview compositor)))
      (warp-to-window compositor surface))))

;;; ---------------------------------------------------------------------------
;;; Scrolls that are commands
;;; ---------------------------------------------------------------------------

(defparameter +scroll-binding-names+
  '(((:vertical . 1) . "ScrollDown")
    ((:vertical . -1) . "ScrollUp")
    ((:horizontal . 1) . "ScrollRight")
    ((:horizontal . -1) . "ScrollLeft"))
  "The binding name a scroll of one axis in one direction is found under.

Positive vertical is down and positive horizontal is right, which is what wl_pointer
means by the sign of an axis value.  A scroll of zero is no direction at all and names
nothing.")

(defun scroll-binding-name (axis value)
  "The binding name a scroll of AXIS by VALUE asks for, or NIL for no movement."
  (and (plusp (abs value))
       (cdr (assoc (cons axis (if (plusp value) 1 -1)) +scroll-binding-names+
                   :test #'equal))))

(defun scroll-binding-cooling-down-p (compositor)
  "Whether COMPOSITOR ran a scroll command too recently to run another.

A wheel reports one event per notch, but a touchpad reports a hundred events for one
flick, and a command run per event would cross the whole group list before the fingers
stopped.  The cooldown makes one gesture one command: an event inside the window is
consumed -- the client must not scroll a window the modifier took the scroll for -- and
changes nothing."
  (< (ffi:monotonic-seconds) (compositor-scroll-binding-until compositor)))

(defun note-scroll-binding (compositor)
  "Start COMPOSITOR's cooldown for the scroll command that just ran."
  (setf (compositor-scroll-binding-until compositor)
        (+ (ffi:monotonic-seconds) (compositor-scroll-binding-interval compositor)))
  compositor)

(defun tab-bar-frame-at (compositor x y)
  "The topmost Shown frame whose drawn bar contains (X, Y), as a record, or NIL.

The topmost frame covering the point is chosen first, so a lower frame's bar behind
another window's client does not swallow the wheel.  The bar is the one FRAME-BAR-RECT
gives for that frame's drawing decoration, so a hidden bar (via :VISIBLE or
:HIDE-WHEN-SINGLE) is not a scroll target; higher scene nodes win when two frames
overlap, the same order tab presses use (D249)."
  (let ((record (topmost-shown-frame compositor (shown-frames compositor)
                                      (lambda (record)
                                        (shown-frame-contains-point-p record x y)))))
    (when record
      (let* ((frame (getf record :frame))
             (rect (getf record :rect))
             (decoration (frame-drawing-decoration frame))
             (bar (frame-bar-rect decoration
                                  (first rect) (second rect)
                                  (third rect) (fourth rect))))
        (when (and bar
                   (destructuring-bind (bx by bw bh) bar
                     (and (<= bx x (+ bx bw))
                          (< x (+ bx bw))
                          (<= by y (+ by bh))
                          (< y (+ by bh)))))
          record)))))

(defun switch-tabs-from-scroll (compositor value)
  "Step through the tabs of the bar under the pointer and return true when over one.

A positive VALUE (wheel down or right) shows the next tab and a negative value the
previous, using the same gesture cooldown as a scroll command so a touchpad flick is one
step.  The frame's group focuses the newly shown client, as a click on its tab does;
:WRAP-FOCUS decides whether the ends join.  Returns true when a drawn bar swallowed the
event, NIL when the pointer is not over one and the client should hear it."
  (let* ((x (cf:compositor-cursor-x compositor))
         (y (cf:compositor-cursor-y compositor))
         (record (and x y (tab-bar-frame-at compositor x y))))
    (when record
      (let ((group (getf record :group)))
        (when (workspace-tab-option group :scroll-switches-tabs compositor)
          (unless (scroll-binding-cooling-down-p compositor)
            (let ((frame (getf record :frame))
                  (direction (if (plusp value) :next :previous)))
              (let ((shown (workspace-rotate-frame
                            group :frame frame :direction direction
                            :wrap (workspace-tab-option group :wrap-focus compositor))))
                (when shown
                  (focus-change group shown compositor :reason :pointer))))
            (note-scroll-binding compositor))
          t)))))

(defmethod cf:on-pointer-axis ((compositor rattoon-compositor) axis value)
  "A scroll with a modifier held is a command; a wheel over a bar may switch tabs.

The name is looked up in the same table the keys use, with the modifier mask depressed
at that moment, so an unbound modifier+scroll is still ordinary scrolling.  A matched
binding consumes the event whether or not the cooldown lets it run, because the picture
and the command belong to the compositor once the modifier says so.  With no binding, a
session or workspace that turned on SET-TABS :SCROLL-SWITCHES-TABS uses a scroll over a
frame's drawn bar to step through its tabs (SWITCH-TABS-FROM-SCROLL) and consumes that
event too.  Any
other scroll is the client's.  Returns true when the event was the compositor's."
  (let* ((name (scroll-binding-name axis value))
         (mask (input:modifiers-depressed (cf:compositor-modifiers compositor)))
         (binding (and name (cf.keybindings:binding-for
                             (cf:compositor-keybindings compositor) name mask))))
    (cond
      (binding
       ;; FIRE-KEYBINDING-PRESS applies the binding's own :COOLDOWN-MS; the scroll
       ;; gesture cooldown below is the session-wide one that turns a touchpad flick
       ;; into one step even for a binding that did not name a cooldown (D337).
       (unless (scroll-binding-cooling-down-p compositor)
         (cf.keybindings:run-keybinding-press
          (cf:compositor-keybindings compositor) binding (ffi:monotonic-seconds))
         (note-scroll-binding compositor))
       t)
      ((and name (switch-tabs-from-scroll compositor value))
       t)
      (t nil))))

(defmethod cf:on-pointer-motion :after ((compositor rattoon-compositor))
  "The pointer moved: the window under it takes the keys, at once or after the delay.

An AFTER method rather than the only method, because the framework's own answer to a
motion -- the picture the pointer has and the surface the seat hears about -- is decided
first; only then is the keyboard's turn.  A motion a grab owns never arrives here: the
grab is driving a drag, and a drag is what the person is doing.  A motion while the
overview is open does not arrive either, because the overview's method answers it: its
tiles are not windows a keyboard belongs in until one is chosen."
  (unless *pointer-warping*
    (cond
      ((not (eq (compositor-focus-mode compositor) :off))
       (let ((delay (compositor-focus-follow-delay compositor)))
         (if delay
             (arm-focus-follow-timer compositor delay)
             (focus-under-pointer compositor))))
      (t (cancel-hover-raise compositor)))
    ;; Hot corners live in GESTURES.lisp, loaded after this file; a pointer motion in a
    ;; corner arms its dwell timer or cancels one it left (D335).
    (when (fboundp 'update-hot-corners)
      (funcall 'update-hot-corners compositor))
    ;; Drag edge scrolling lives in INPUT.lisp, loaded after this file; a data drag
    ;; updates the scroll target through the ordinary motion path (D337).
    (when (fboundp 'note-drag-edge-scroll-motion)
      (funcall 'note-drag-edge-scroll-motion compositor))))

;;; ---------------------------------------------------------------------------
;;; Configuring the pointer
;;; ---------------------------------------------------------------------------

(defun pointer-option-plist-p (value)
  "True when VALUE is a proper plist with keyword keys."
  (and (config-proper-list-p value)
       (loop for rest on value by #'cddr
             always (and (consp (cdr rest)) (keywordp (car rest))))))

(defun pointer-keyword (value)
  "VALUE as a keyword with underscores folded to hyphens, for option spellings.

A configuration may write an Umbriel string such as \"two_finger\" or rattoon's
keyword :two-finger; both normalise to :TWO-FINGER so the setter accepts the
conventional spelling without losing the documentation's names (D334)."
  (intern (substitute #\- #\_ (string-upcase (config-name-string value))) :keyword))

(defun pointer-boolean (value)
  "VALUE as a boolean: true or NIL, preserving explicit NIL."
  (and value t))

(defun pointer-range-number (value low high what)
  "VALUE coerced to a double after checking it lies from LOW to HIGH, inclusive."
  (unless (and (realp value) (<= low value high))
    (error "~A must be a number from ~A to ~A, not ~S" what low high value))
  (coerce value 'double-float))

(defun pointer-custom-profile (value)
  "Normalise a custom acceleration curve VALUE into (:CUSTOM STEP P0 ...), or NIL.

The value is a plist-style list (:CUSTOM STEP P0 P1 ...) with at least two points, or
the string \"custom STEP P0 ...\" copied from Umbriel's documentation.  A curve that
is malformed is a configuration error rather than a device left at its default (D334)."
  (flet ((validate (step points)
           (unless (and (realp step) (plusp step) (>= (length points) 2)
                        (every #'realp points))
             (error "a custom :accel-profile needs a positive step and at least two numbers, not ~S"
                    value))
           (cons :custom (cons (coerce step 'double-float)
                               (mapcar (lambda (point) (coerce point 'double-float))
                                       points)))))
    (cond
      ((and (consp value) (eq (first value) :custom))
       (validate (second value) (cddr value)))
      ((stringp value)
       (let ((parts (uiop:split-string
                     (string-trim '(#\Space #\Tab #\Newline) value)
                     :separator " ")))
         (unless (and parts (string-equal (first parts) "custom"))
           (error ":accel-profile must be :flat, :adaptive or a custom curve, not ~S" value))
         (let ((numbers (loop for part in (rest parts)
                              unless (zerop (length part))
                                collect (let ((*read-eval* nil)
                                              (*read-default-float-format* 'double-float))
                                          (multiple-value-bind (number position)
                                              (read-from-string part)
                                            (unless (and (realp number)
                                                         (= position (length part)))
                                              (error "invalid custom acceleration number ~S"
                                                     part))
                                            number)))))
           (validate (first numbers) (rest numbers)))))
      (t nil))))

(defun pointer-accel-profile (value what)
  "VALUE normalised for :accel-profile, or an error naming WHAT."
  (let ((keyword (pointer-keyword value)))
    (cond
      ((member keyword '(:flat :adaptive)) keyword)
      ((or (and (consp value) (eq (first value) :custom))
           (and (stringp value)
                (let ((trimmed (string-trim '(#\Space #\Tab #\Newline) value)))
                  (and (>= (length trimmed) 6)
                       (string-equal (subseq trimmed 0 6) "custom")))))
       (pointer-custom-profile value))
      (t (error "~A must be :flat, :adaptive or a custom curve, not ~S" what value)))))

(defun pointer-scroll-factor (value what)
  "VALUE normalised for :scroll-factor: a double 0.1..10 or an axis plist.

The axis plist uses :HORIZONTAL and :VERTICAL, each 0.1..10; a missing axis keeps the
multiplier 1.0, so a configuration that only changes one axis says only that axis."
  (cond
    ((realp value)
     (pointer-range-number value 0.1d0 10.0d0 what))
    ((config-proper-list-p value)
     (unless (pointer-option-plist-p value)
       (error "~A must be a number, or a plist of :horizontal and :vertical, not ~S"
              what value))
     (unless value
       (error "~A must name at least one axis" what))
     (let ((result '()))
       (loop for rest on value by #'cddr
             for key = (first rest)
             for axis = (second rest)
             do (unless (member key '(:horizontal :vertical))
                  (error "unknown ~A axis ~S; write :horizontal or :vertical"
                         what key))
                (setf result
                      (append result
                              (list key
                                    (pointer-range-number
                                     axis 0.1d0 10.0d0
                                     (format nil "~A ~(~A~)" what key))))))
       result))
    (t (error "~A must be a number from 0.1 to 10 or an axis plist, not ~S"
              what value))))

(defun pointer-scroll-method-value (value)
  "VALUE normalised to :TWO-FINGER, :EDGE or :NONE."
  (let ((keyword (pointer-keyword value)))
    (unless (member keyword '(:two-finger :edge :none))
      (error ":scroll-method must be :two-finger, :edge or :none, not ~S" value))
    keyword))

(defun pointer-click-method-value (value)
  "VALUE normalised to :BUTTON-AREAS, :CLICKFINGER or :NONE."
  (let ((keyword (pointer-keyword value)))
    (unless (member keyword '(:button-areas :clickfinger :none))
      (error ":click-method must be :button-areas, :clickfinger or :none, not ~S"
             value))
    keyword))

(defun pointer-tap-button-map-value (value)
  "VALUE normalised to :LEFT-RIGHT-MIDDLE or :LEFT-MIDDLE-RIGHT."
  (let ((keyword (pointer-keyword value)))
    (case keyword
      ((:left-right-middle :lrm) :left-right-middle)
      ((:left-middle-right :lmr) :left-middle-right)
      (t (error ":tap-button-map must be :left-right-middle or :left-middle-right, not ~S"
                value)))))

(defun pointer-drag-lock-value (value)
  "VALUE normalised to :OFF, :TIMEOUT or :STICKY."
  (let ((keyword (pointer-keyword value)))
    (unless (member keyword '(:off :timeout :sticky))
      (error ":drag-lock must be :off, :timeout or :sticky, not ~S" value))
    keyword))

(defun pointer-scroll-button-value (value)
  "VALUE normalised to one of the five mouse button keywords, or NIL.

Accepts rattoon's :MOUSE-LEFT spelling and Umbriel's \"MouseLeft\" string; the
canonical keyword is what the backend turns into an evdev button code."
  (cond
    ((null value) nil)
    (t
     (let ((name (string-downcase
                  (remove-if (lambda (character)
                               (member character '(#\- #\_)))
                             (if (symbolp value) (symbol-name value) (string value))))))
       (cond
         ((member name '("mouseleft" "left") :test #'string=) :mouse-left)
         ((member name '("mouseright" "right") :test #'string=) :mouse-right)
         ((member name '("mousemiddle" "middle") :test #'string=) :mouse-middle)
         ((member name '("mouseback" "back" "side") :test #'string=) :mouse-back)
         ((member name '("mouseforward" "forward" "extra") :test #'string=)
          :mouse-forward)
         (t (error ":scroll-button must name MouseLeft, MouseRight, MouseMiddle, MouseBack or MouseForward, not ~S"
                   value)))))))

(defun pointer-map-to-output-value (value)
  "VALUE normalised for a device mapping: a non-empty output name or NIL."
  (cond
    ((null value) nil)
    ((and (stringp value) (zerop (length value))) nil)
    ((stringp value) value)
    (t (error ":map-to-output must be an output name or NIL, not ~S" value))))

(defun pointer-calibration-matrix-value (value)
  "VALUE checked as a six-number calibration matrix, as doubles."
  (unless (and (config-proper-list-p value) (= 6 (length value))
               (every #'realp value))
    (error ":calibration-matrix must be six numbers, not ~S" value))
  (mapcar (lambda (number) (coerce number 'double-float)) value))

(defun pointer-gesture-action-value (value)
  "VALUE normalised to :WORKSPACES, :OVERVIEW or :NONE.

:OVERVIEW-SPREAD is refused by name: rattoon has no spread overview, which is a
separate feature (D335), so accepting the spelling and doing nothing would be a
configuration that looks applied and silently is not."
  (let ((keyword (pointer-keyword value)))
    (when (eq keyword :overview-spread)
      (error ":overview-spread is not supported yet: rattoon has no spread overview"))
    (unless (member keyword '(:workspaces :overview :none))
      (error "a swipe action must be :workspaces, :overview or :none, not ~S" value))
    keyword))

(defun pointer-gesture-directions (value what)
  "Normalise one finger count's direction plist VALUE into four directions.

Every direction is present in the result; an omitted direction is :NONE.  WHAT is
used in error messages and names the finger count (three-finger or four-finger)."
  (unless (or (null value) (pointer-option-plist-p value))
    (error "~A gestures must be a plist of :up, :down, :left and :right, not ~S"
           what value))
  (let ((result (list :up :none :down :none :left :none :right :none)))
    (loop for rest on value by #'cddr
          for key = (first rest)
          for action = (second rest)
          do (unless (member key '(:up :down :left :right))
               (error "unknown ~A gesture direction ~S; write :up, :down, :left or :right"
                      what key))
             (setf (getf result key) (pointer-gesture-action-value action)))
    result))

(defun pointer-gestures-value (value)
  "Normalise a touchpad :gestures plist into both finger-count direction tables.

A nil or omitted value means every direction is :NONE, which is rattoon's default:
touchpad gestures keep reaching the focused application until a configuration claims
a direction, unlike Umbriel's defaults (D335)."
  (when (null value)
    (return-from pointer-gestures-value
      (list :three-finger (pointer-gesture-directions nil "three-finger")
            :four-finger (pointer-gesture-directions nil "four-finger"))))
  (unless (pointer-option-plist-p value)
    (error ":gestures must be a plist of :three-finger and :four-finger, not ~S" value))
  (let ((result (list :three-finger (pointer-gesture-directions nil "three-finger")
                      :four-finger (pointer-gesture-directions nil "four-finger"))))
    (loop for rest on value by #'cddr
          for key = (first rest)
          for directions = (second rest)
          do (case key
               (:three-finger
                (setf (getf result :three-finger)
                      (pointer-gesture-directions directions "three-finger")))
               (:four-finger
                (setf (getf result :four-finger)
                      (pointer-gesture-directions directions "four-finger")))
               (t (error "unknown :gestures key ~S; write :three-finger or :four-finger"
                         key))))
    result))

(defun normalize-pointer-setting-pair (key value context)
  "Normalise one pointer-device setting KEY with VALUE; return KEY and VALUE.

SENSITIVITY is canonicalised to ACCEL-SPEED, the spelling the framework stores, so a
configuration using either name reaches one setting.  CONTEXT names the section in
error messages (pointer, touchpad, mouse, tablet, touch or a device rule) (D334)."
  (let ((what (format nil "~A ~(~A~)" context key)))
    (case key
      (:sensitivity
       (values :accel-speed (pointer-range-number value -1d0 1d0 what)))
      (:accel-speed
       (values :accel-speed (pointer-range-number value -1d0 1d0 what)))
      (:accel-profile
       (values :accel-profile (pointer-accel-profile value what)))
      (:natural-scroll (values :natural-scroll (pointer-boolean value)))
      (:enabled (values :enabled (pointer-boolean value)))
      (:tap (values :tap (pointer-boolean value)))
      (:tap-and-drag (values :tap-and-drag (pointer-boolean value)))
      (:drag-lock (values :drag-lock (pointer-drag-lock-value value)))
      (:left-handed (values :left-handed (pointer-boolean value)))
      (:scroll-factor (values :scroll-factor (pointer-scroll-factor value what)))
      (:disable-while-typing
       (values :disable-while-typing (pointer-boolean value)))
      (:disable-on-external-mouse
       (values :disable-on-external-mouse (pointer-boolean value)))
      (:scroll-method
       (values :scroll-method (pointer-scroll-method-value value)))
      (:click-method
       (values :click-method (pointer-click-method-value value)))
      (:tap-button-map
       (values :tap-button-map (pointer-tap-button-map-value value)))
      (:scroll-button
       (values :scroll-button (pointer-scroll-button-value value)))
      (:scroll-button-lock
       (values :scroll-button-lock (pointer-boolean value)))
      (:map-to-output
       (values :map-to-output (pointer-map-to-output-value value)))
      (:map-to-focused-output
       (values :map-to-focused-output (pointer-boolean value)))
      (:map-to-focused-window
       (values :map-to-focused-window (pointer-boolean value)))
      (:calibration-matrix
       (values :calibration-matrix (pointer-calibration-matrix-value value)))
      (:gestures
       (values :gestures (pointer-gestures-value value)))
      (t (error "unknown ~A option ~S" context key)))))

(defparameter +touchpad-pointer-keys+
  '(:enabled :tap :tap-and-drag :drag-lock :natural-scroll :left-handed
    :accel-profile :sensitivity :accel-speed :scroll-factor
    :disable-while-typing :disable-on-external-mouse :scroll-method
    :click-method :tap-button-map :gestures)
  "Keys accepted in SET-POINTER's :TOUCHPAD plist.")

(defparameter +mouse-pointer-keys+
  '(:enabled :natural-scroll :left-handed :accel-profile :sensitivity
    :accel-speed :scroll-factor :scroll-button :scroll-button-lock)
  "Keys accepted in SET-POINTER's :MOUSE plist.")

(defparameter +tablet-pointer-keys+
  '(:enabled :map-to-output :map-to-focused-output :map-to-focused-window
    :left-handed :calibration-matrix)
  "Keys accepted in SET-POINTER's :TABLET plist.")

(defparameter +touch-pointer-keys+
  '(:enabled :map-to-output)
  "Keys accepted in SET-POINTER's :TOUCH plist.")

(defparameter +device-pointer-keys+
  (remove :gestures
          (remove-duplicates
           (append +touchpad-pointer-keys+ +mouse-pointer-keys+
                   +tablet-pointer-keys+ +touch-pointer-keys+)
           :test #'eq))
  "Flat keys accepted in one :DEVICES override; :GESTURES stays type-wide.")

(defun normalize-pointer-section (section plist)
  "Normalise the nested PLIST for pointer device SECTION (:touchpad, :mouse, :tablet
or :touch), refusing unknown keys by name."
  (unless (or (null plist) (pointer-option-plist-p plist))
    (error "~(~A~) settings must be a plist, not ~S" section plist))
  (let ((allowed (ecase section
                   (:touchpad +touchpad-pointer-keys+)
                   (:mouse +mouse-pointer-keys+)
                   (:tablet +tablet-pointer-keys+)
                   (:touch +touch-pointer-keys+)))
        (result '()))
    (loop for rest on plist by #'cddr
          for key = (first rest)
          for value = (second rest)
          do (unless (member key allowed)
               (error "unknown ~(~A~) option ~S" section key))
             (multiple-value-bind (canonical normalized)
                 (normalize-pointer-setting-pair key value (string-downcase (symbol-name section)))
               (when (loop for (existing nil) on result by #'cddr
                           thereis (eq existing canonical))
                 (error "~(~A~) option ~S appears twice" section key))
               (setf (getf result canonical) normalized)))
    result))

(defun normalize-pointer-devices (devices)
  "Normalise SET-POINTER's :DEVICES list of per-device override plists.

Each entry needs a non-empty :NAME string matching libinput's device name exactly, and
may carry any flat touchpad, mouse, tablet or touch key plus :ENABLED.  Two entries for
the same name are refused, because which one won would depend on rule order rather than
on the device (D334)."
  (unless (config-proper-list-p devices)
    (error ":devices must be a list of plists, not ~S" devices))
  (let ((result '())
        (seen '()))
    (dolist (rule devices)
      (unless (pointer-option-plist-p rule)
        (error "a :devices entry must be a plist with :name, not ~S" rule))
      (let ((name (getf rule :name)))
        (unless (and (stringp name) (plusp (length name)))
          (error "a :devices entry needs a non-empty :name string, not ~S" name))
        (when (member name seen :test #'string=)
          (error "two :devices entries name ~S" name))
        (push name seen))
      (let ((entry (list :name (getf rule :name))))
        (loop for rest on rule by #'cddr
              for key = (first rest)
              for value = (second rest)
              do (unless (member key (cons :name +device-pointer-keys+))
                   (error "unknown device override option ~S" key))
                 (unless (eq key :name)
                   (when (loop for (existing nil) on entry by #'cddr
                               thereis (eq existing key))
                     (error "device option ~S appears twice" key))
                   (multiple-value-bind (canonical normalized)
                       (normalize-pointer-setting-pair key value "device")
                     (when (loop for (existing nil) on entry by #'cddr
                                 thereis (eq existing canonical))
                       (error "device option ~S appears twice" key))
                     (setf entry (append entry (list canonical normalized))))))
        (push entry result)))
    (nreverse result)))

(defun pointer-focus-mode-value (value what)
  "VALUE normalised for a focus mode: :OFF, :SLOPPY or :ALWAYS.

Boolean true and NIL are accepted for the compatibility key :FOCUS-FOLLOWS-MOUSE so a
file written before focus modes keeps meaning after them (D336)."
  (cond
    ((member value '(:off :sloppy :always)) value)
    ((stringp value) (focus-mode-value value what))
    ((null value) :off)
    ((eq value t) :sloppy)
    (t (error "~A must be :off, :sloppy or :always, not ~S" what value))))

(defun pointer-non-negative-number (value what)
  "VALUE as a non-negative double, or NIL when VALUE is NIL."
  (cond
    ((null value) nil)
    ((and (realp value) (not (minusp value)))
     (coerce value 'double-float))
    (t (error "~A must be a non-negative number or NIL, not ~S" what value))))

(defun pointer-integer-range (value low high what)
  "VALUE checked as an integer from LOW to HIGH inclusive."
  (unless (and (integerp value) (<= low value high))
    (error "~A must be an integer from ~D to ~D, not ~S" what low high value))
  value)

(defun set-pointer (&rest options)
  "Set the pointer: its device sections, per-device overrides, and who follows the mouse.

The flat acceleration keys :ACCEL-SPEED, :ACCEL-PROFILE and :NATURAL-SCROLL remain the
session's pointer-wide defaults.  :TOUCHPAD, :MOUSE, :TABLET and :TOUCH each take a
plist named by the device type; :DEVICES takes a list of flat override plists keyed by
libinput's exact device name.  A device's effective settings layer the shared keys,
its type section and its override in that order, so :TAP in a touchpad rule does not
spell out the rest of the touchpad section again (D334).

The touchpad section accepts :ENABLED, :TAP, :TAP-AND-DRAG, :DRAG-LOCK (:OFF,
:TIMEOUT or :STICKY), :NATURAL-SCROLL, :LEFT-HANDED, :ACCEL-PROFILE (:FLAT, :ADAPTIVE or
an Umbriel-style custom curve), :SENSITIVITY (alias of :ACCEL-SPEED, -1 to 1),
:SCROLL-FACTOR (0.1 to 10, or a :HORIZONTAL/:VERTICAL plist), :DISABLE-WHILE-TYPING,
:DISABLE-ON-EXTERNAL-MOUSE, :SCROLL-METHOD (:TWO-FINGER, :EDGE or :NONE), :CLICK-METHOD
(:BUTTON-AREAS, :CLICKFINGER or :NONE), :TAP-BUTTON-MAP (:LEFT-RIGHT-MIDDLE or
:LEFT-MIDDLE-RIGHT) and :GESTURES (the three- and four-finger swipe table described in
GESTURES.lisp).  The mouse section accepts the matching pointer keys plus
:SCROLL-BUTTON and :SCROLL-BUTTON-LOCK.  The tablet section accepts :ENABLED,
:MAP-TO-OUTPUT, :MAP-TO-FOCUSED-OUTPUT, :MAP-TO-FOCUSED-WINDOW, :LEFT-HANDED and
:CALIBRATION-MATRIX (six numbers).  The touch section accepts :ENABLED and
:MAP-TO-OUTPUT.  Unknown keys and invalid values are refused by name.

:ACCEL-PROFILE's custom curve is written either as (:custom STEP P0 P1 ...) or the
string \"custom STEP P0 ...\".  :SCROLL-FACTOR scales application scroll events for the
device; :DISABLE-ON-EXTERNAL-MOUSE uses libinput's own send-events mode; a scroll button
selects libinput's on-button-down scrolling.  A key that is absent leaves that answer
alone, so a later call may change one setting without clearing the others (D334).

The focus keys are :FOCUS-MODE (:OFF, :SLOPPY or :ALWAYS), the compatible
:FOCUS-FOLLOWS-MOUSE boolean or mode keyword, :FOCUS-DELAY (a rest delay in seconds),
:FOLLOWS-MOUSE-MAX-SCROLL (viewport widths, NIL for no limit), :HOVER-RAISES,
:HOVER-RAISE-DELAY-MS (0 to 10000) and :REFOCUS-RAISES (D336).  An absent key leaves
that focus answer alone, and both hover and refocus raising default NIL to preserve
rattoon's focus-only previous behaviour; the setter returns the option plist it was
given."
  (let* ((compositor (config-compositor))
         (plist (copy-list options))
         (device-changed nil)
         (new (copy-list (cf:compositor-pointer-settings compositor))))
    (loop for rest on plist by #'cddr
          for key = (first rest)
          do (when (null (cdr rest))
               (error "set-pointer: ~S has no value" key))
             (unless (member key '(:accel-speed :sensitivity :accel-profile
                                   :natural-scroll :focus-follows-mouse :focus-mode
                                   :focus-delay :follows-mouse-max-scroll
                                   :hover-raises :hover-raise-delay-ms :refocus-raises
                                   :touchpad :mouse :tablet :touch :devices))
               (error "unknown pointer option ~S" key)))
    (when (and (member :focus-mode plist) (member :focus-follows-mouse plist))
      (error "set-pointer: give either :focus-mode or :focus-follows-mouse, not both"))
    (dolist (key '(:accel-speed :sensitivity :accel-profile :natural-scroll))
      (when (member key plist)
        (multiple-value-bind (canonical value)
            (normalize-pointer-setting-pair key (getf plist key) "pointer")
          (setf (getf new canonical) value))
        (setf device-changed t)))
    (dolist (section '(:touchpad :mouse :tablet :touch))
      (when (member section plist)
        (setf (getf new section)
              (normalize-pointer-section section (getf plist section)))
        (setf device-changed t)))
    (when (member :devices plist)
      (setf (getf new :devices) (normalize-pointer-devices (getf plist :devices)))
      (setf device-changed t))
    (when device-changed
      (cf:set-pointer-settings compositor new))
    (when (or (member :focus-mode plist)
              (member :focus-follows-mouse plist)
              (member :focus-delay plist))
      (let ((mode (cond
                    ((member :focus-mode plist)
                     (pointer-focus-mode-value (getf plist :focus-mode) ":focus-mode"))
                    ((member :focus-follows-mouse plist)
                     (pointer-focus-mode-value (getf plist :focus-follows-mouse)
                                               ":focus-follows-mouse"))
                    (t (compositor-focus-mode compositor))))
            (delay (if (member :focus-delay plist)
                       (getf plist :focus-delay)
                       (compositor-focus-follow-delay compositor))))
        (set-focus-follows-mouse compositor mode :delay delay)))
    (when (member :follows-mouse-max-scroll plist)
      (setf (compositor-follows-mouse-max-scroll compositor)
            (pointer-non-negative-number (getf plist :follows-mouse-max-scroll)
                                         ":follows-mouse-max-scroll")))
    (when (member :hover-raises plist)
      (setf (compositor-hover-raises compositor)
            (pointer-boolean (getf plist :hover-raises)))
      (unless (compositor-hover-raises compositor)
        (cancel-hover-raise compositor)))
    (when (member :hover-raise-delay-ms plist)
      (setf (compositor-hover-raise-delay-ms compositor)
            (pointer-integer-range (getf plist :hover-raise-delay-ms) 0 10000
                                   ":hover-raise-delay-ms"))
      (cancel-hover-raise compositor))
    (when (member :refocus-raises plist)
      (setf (compositor-refocus-raises compositor)
            (pointer-boolean (getf plist :refocus-raises))))
    plist))
