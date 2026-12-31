;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Closing, killing, and the scratchpad: what a key does to a window besides arranging it.
;;;;
;;;; Closing asks the client, because the protocol says a window's life is its client's:
;;;; xdg_toplevel.close is a request the client may refuse, and a compositor that
;;;; destroyed the surface instead would take a document with it.  Killing is the
;;;; compositor's decision and ends the client's connection, which is the one thing a
;;;; client cannot ignore -- for the window whose client has stopped answering.
;;;;
;;;; The scratchpad is a window kept out of every arrangement until it is asked for: it
;;;; leaves its workspace and lives on a list, and showing it puts it into the selected
;;;; workspace as a floating frame in the middle of the workspace area.  It is not the minimized list: a
;;;; minimized window comes back where the layout puts it, while a scratchpad window is a
;;;; palette that appears over whatever is there and goes away again.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Which window a command means
;;; ---------------------------------------------------------------------------

(defun focused-window (&optional (compositor *compositor*))
  "The client the selected workspace of COMPOSITOR has focused, or NIL.

The focused output's selected workspace is the workspace a key is about; a minimized or
hidden scratchpad window is in no workspace's focus, so it is not the answer here."
  (let ((group (current-workspace compositor)))
    (and group (workspace-focused group))))

;;; ---------------------------------------------------------------------------
;;; Close and kill
;;; ---------------------------------------------------------------------------

(defun close-window (&key window (compositor *compositor*))
  "Ask WINDOW's client to close, and return WINDOW or NIL.

WINDOW defaults to the focused window.  This is xdg_toplevel.close, a request: the
client decides, so a refused close is not an error and nothing is removed here.  It is
the same ask a bar's close box and the overview's close box make."
  (let ((window (or window (focused-window compositor))))
    (when window
      (let ((toplevel (window-toplevel window)))
        (when toplevel (srv:close-toplevel toplevel)))
      window)))

(defun kill-window (&key window (compositor *compositor*))
  "End WINDOW's client connection and return WINDOW, or NIL.

WINDOW defaults to the focused window.  A close ask can be ignored by a client that has
stopped reading its socket, and this is the answer to that: the connection ends, the
client sees its display go, and every window of that connection goes with it -- a
toolkit with several windows shares one.  The disconnection is logged with the client's
process id, because the next question a person asks is which program it was."
  (let ((window (or window (focused-window compositor))))
    (when window
      (let ((client (srv:resource-client window)))
        (when client
          ;; A client whose peer credentials were never recorded (a test's fake one)
          ;; logs without a pid rather than failing to log at all.
          (let ((pid (ignore-errors (srv:client-pid client))))
            (srv:log-message :warn
                             "kill: closing client ~D~@[ (pid ~D)~] at the user's request"
                             (srv:client-id client) pid))
          (srv:disconnect-client client)))
      window)))

;;; ---------------------------------------------------------------------------
;;; The scratchpads
;;; ---------------------------------------------------------------------------
;;
;; A scratchpad is a named collection of windows kept out of every arrangement until a
;; key asks for them (D187, D345).  The implicit "default" pad always exists; named pads
;; are declared by DEFINE-SCRATCHPAD and carry their own SPAWN-WHEN-EMPTY,
;; HIDE-WHEN-EMPTY, PROPORTIONAL-SIZE, MODAL and STICKY options.  A pad is visible on at
;; most one output at a time, its members are drawn as floating frames in that output's
;; selected workspace, and a member remembers the output, workspace and floating state it
;; came from so it can be restored there.

(defun scratchpad-normalized-name (value)
  "VALUE as a scratchpad name string, refusing an empty or non-name value."
  (unless (or (stringp value) (symbolp value))
    (error "a scratchpad name must be a string or symbol, not ~S" value))
  (let ((name (if (stringp value) value (string-downcase (symbol-name value)))))
    (when (zerop (length name))
      (error "a scratchpad name cannot be empty"))
    name))

(defun parse-scratchpad-spawn-command (value)
  "VALUE as a list of command words for :SPAWN-WHEN-EMPTY, or NIL.

A string is split on whitespace into words, matching Umbriel's command-string
configuration; a non-empty list of non-empty strings is taken as the words already."
  (cond
    ((null value) nil)
    ((stringp value)
     (let ((words (remove ""
                          (uiop:split-string value
                                             :separator '(#\Space #\Tab #\Newline #\Return))
                          :test #'string=)))
       (unless words
         (error ":spawn-when-empty must name a command, not an empty string"))
       words))
    ((and (config-proper-list-p value) value
          (every (lambda (word) (and (stringp word) (plusp (length word)))) value))
     (copy-list value))
    (t
     (error ":spawn-when-empty must be a command string or a non-empty list of words, not ~S"
            value))))

(defun define-scratchpad (&rest arguments)
  "Declare or configure a scratchpad and return it.

    (define-scratchpad \"music\"
      :spawn-when-empty \"spotify\"
      :hide-when-empty t
      :proportional-size t
      :modal nil
      :sticky t)

The first argument is the pad name; :NAME may name it instead.  The implicit \"default\"
pad exists without a declaration and may be configured by name too.  Options are:

  :name NAME                the pad's name (positional or keyword, in one place)
  :spawn-when-empty CMD     command string or word list run when toggling an empty pad
  :hide-when-empty BOOL     hide the pad when its last member closes (default NIL)
  :proportional-size BOOL   keep member sizes proportional across usable-area changes
  :modal BOOL               draw the backdrop and own the output (default true)
  :sticky BOOL              stay visible across workspace switches (default NIL)

A declaration set replaces a previous reload's named pads: a reload resets the
declarations, and any named pad the new file no longer declares is dropped and its
windows restored to their remembered destinations after the file loads.  Unknown keys
and bad values are refused by name, and declaring the same pad twice in one load is an
error.  Returns the SCRATCHPAD."
  (let* ((compositor (config-compositor))
         (positional-name nil)
         (keyword-name nil)
         (options nil))
    (when (null arguments)
      (error "DEFINE-SCRATCHPAD needs a name"))
    (if (keywordp (first arguments))
        (setf options arguments)
        (setf positional-name (first arguments)
              options (rest arguments)))
    (let ((spawn-given nil)
          (spawn nil)
          (hide-when-empty nil)
          (proportional-size nil)
          (modal t)
          (sticky nil)
          (unknown '()))
      (loop while options
            for key = (pop options)
            do (when (null options)
                 (error "DEFINE-SCRATCHPAD option ~S needs a value" key))
               (let ((value (pop options)))
                 (case key
                   (:name
                    (when positional-name
                      (error "DEFINE-SCRATCHPAD takes a name in one place, not both ~S and :name"
                             positional-name))
                    (setf keyword-name value))
                   (:spawn-when-empty
                    (setf spawn-given t
                          spawn (parse-scratchpad-spawn-command value)))
                   (:hide-when-empty
                    (setf hide-when-empty (and value t)))
                   (:proportional-size
                    (setf proportional-size (and value t)))
                   (:modal
                    (setf modal (and value t)))
                   (:sticky
                    (setf sticky (and value t)))
                   (otherwise
                    (push key unknown)))))
      (when unknown
        (error "unknown scratchpad option~P ~S; DEFINE-SCRATCHPAD takes :name, :spawn-when-empty, :hide-when-empty, :proportional-size, :modal and :sticky"
               (length unknown) (nreverse unknown)))
      (let* ((raw-name (or positional-name keyword-name))
             (name (scratchpad-normalized-name raw-name))
             (key (scratchpad-name-key name))
             (table (compositor-scratchpad compositor))
             (pad (or (gethash key table)
                      (setf (gethash key table) (make-scratchpad name)))))
        (when (scratchpad-declared-p pad)
          (error "scratchpad ~S is declared more than once in this configuration" name))
        (setf (scratchpad-name pad) name
              (scratchpad-spawn-when-empty pad) (and spawn-given spawn)
              (scratchpad-hide-when-empty pad) hide-when-empty
              (scratchpad-proportional-size pad) proportional-size
              (scratchpad-modal pad) modal
              (scratchpad-sticky pad) sticky
              (scratchpad-declared-p pad) t)
        pad))))

(defun reset-scratchpad-configuration (compositor)
  "Reset scratchpad declarations and options before a configuration reload.

Members and their visibility survive the reset: a named pad the new file still declares
keeps its windows, and one it drops is restored by SYNC-SCRATCHPADS after the file has
loaded.  The implicit default pad keeps existing and returns to its defaults unless the
new file configures it again (D345)."
  (let ((backdrop (compositor-scratchpad-dim compositor)))
    (when backdrop
      (cancel-animation compositor :scratchpad-backdrop)
      (scene:scene-remove-node backdrop)
      (setf (compositor-scratchpad-dim compositor) nil)))
  (maphash (lambda (name pad)
             (declare (ignore name))
             (setf (scratchpad-spawn-when-empty pad) nil
                   (scratchpad-hide-when-empty pad) nil
                   (scratchpad-proportional-size pad) nil
                   (scratchpad-modal pad) t
                   (scratchpad-sticky pad) nil
                   (scratchpad-declared-p pad) nil))
           (compositor-scratchpad compositor))
  (setf (compositor-scratchpad-launches compositor) nil)
  compositor)

;;; ---------------------------------------------------------------------------
;;; Command arguments and lookups
;;; ---------------------------------------------------------------------------

(defun parse-scratchpad-arguments (arguments default-compositor)
  "Parse ARGUMENTS for a scratchpad command, returning a pad name and a compositor.

No arguments means the implicit default pad and DEFAULT-COMPOSITOR.  A first positional
argument may be a compositor (the pre-D345 form of these commands) or a pad name; keyword
options :NAME and :COMPOSITOR are also accepted, alone or after a positional pad name."
  (let ((name nil)
        (compositor default-compositor)
        (rest arguments))
    (when (and rest (not (keywordp (first rest))))
      (let ((first (pop rest)))
        (if (typep first 'rattoon-compositor)
            (setf compositor first)
            (setf name first))))
    (loop while rest
          for key = (pop rest)
          do (when (null rest)
               (error "~S needs a value" key))
             (let ((value (pop rest)))
               (case key
                 (:name (setf name value))
                 (:compositor (setf compositor value))
                 (otherwise
                  (error "unknown scratchpad command option ~S" key)))))
    (values name
            (or compositor *compositor*
                (error "a scratchpad command needs a running compositor")))))

(defun scratchpad-command-target (arguments default-compositor)
  "Resolve ARGUMENTS as the scratchpad a command acts on and return two values: PAD, COMPOSITOR."
  (multiple-value-bind (name compositor)
      (parse-scratchpad-arguments arguments default-compositor)
    (values (scratchpad-named name compositor) compositor)))

(defun scratchpad-live-members (pad)
  "PAD's members whose window is still alive, newest first."
  (remove-if-not (lambda (member) (live-window-p (scratchpad-member-window member)))
                 (scratchpad-members pad)))

(defun scratchpads-visible-on-output (output &optional (compositor *compositor*))
  "The scratchpads shown on OUTPUT in COMPOSITOR."
  (when (and output compositor)
    (let ((pads '()))
      (maphash (lambda (name pad)
                 (declare (ignore name))
                 (when (eq (scratchpad-visible-output pad) output)
                   (push pad pads)))
               (compositor-scratchpad compositor))
      (nreverse pads))))

(defun scratchpad-hidden-window-p (window &optional (compositor *compositor*))
  "True when WINDOW belongs to a scratchpad but is not currently in a frame."
  (let ((pad (scratchpad-pad-of-window window compositor)))
    (and pad (null (window-frame window compositor)))))

;;; ---------------------------------------------------------------------------
;;; Geometry and placement
;;; ---------------------------------------------------------------------------

(defun scratchpad-rect (window area)
  "The rectangle a scratchpad WINDOW takes in AREA: its own size, near the middle.

A scratchpad window is a palette, so it keeps the size its client chose and is placed
centred; AREA's own size bounds it, because a client that asked for more than the
screen would otherwise be put in the middle of somewhere it does not fit."
  (destructuring-bind (area-x area-y area-width area-height) area
    (let* ((preferred (or (window-preferred-size window) '(640 480)))
           (width (max 120 (min (first preferred)
                                (floor (* 4 area-width) 5))))
           (height (max 90 (min (second preferred)
                                (floor (* 4 area-height) 5)))))
      (list (+ area-x (floor (- area-width width) 2))
            (+ area-y (floor (- area-height height) 2))
            width height))))

(defun scratchpad-clamp-rect (rect area)
  "Clamp RECT inside AREA, keeping at least one pixel."
  (destructuring-bind (x y width height) rect
    (destructuring-bind (area-x area-y area-width area-height) area
      (let ((width (max 1 (min width area-width)))
            (height (max 1 (min height area-height))))
        (list (max area-x (min x (+ area-x (- area-width width))))
              (max area-y (min y (+ area-y (- area-height height))))
              width height)))))

(defun scratchpad-centered-rect (width height area)
  "A WIDTH by HEIGHT rectangle centred in AREA."
  (destructuring-bind (area-x area-y area-width area-height) area
    (list (+ area-x (floor (- area-width width) 2))
          (+ area-y (floor (- area-height height) 2))
          width height)))

(defun scratchpad-member-display-rect (member pad area)
  "The rectangle MEMBER takes when shown on PAD in AREA.

A member keeps its remembered rectangle on the same usable area and its logical pixel
size (centred) when it moves without PROPORTIONAL-SIZE.  With PROPORTIONAL-SIZE on PAD
it keeps its width and height as proportions of the usable area instead, scaling its
relative position too, and a member that has never been shown takes the centred
preferred-size rectangle the original scratchpad used (D345)."
  (let ((stored (scratchpad-member-rect member))
        (old-area (scratchpad-member-rect-area member))
        (window (scratchpad-member-window member)))
    (cond
      ((and stored old-area (equal old-area area))
       (scratchpad-clamp-rect stored area))
      ((and stored old-area (scratchpad-proportional-size pad))
       (destructuring-bind (old-x old-y old-width old-height) old-area
         (destructuring-bind (new-x new-y new-width new-height) area
           (destructuring-bind (x y width height) stored
             (let* ((scale-x (/ (float new-width 1d0) (max 1 old-width)))
                    (scale-y (/ (float new-height 1d0) (max 1 old-height)))
                    (scaled (list (round (+ new-x (* (- x old-x) scale-x)))
                                  (round (+ new-y (* (- y old-y) scale-y)))
                                  (max 1 (round (* width scale-x)))
                                  (max 1 (round (* height scale-y))))))
               (scratchpad-clamp-rect scaled area))))))
      (stored
       (scratchpad-centered-rect (third stored) (fourth stored) area))
      (t
       (scratchpad-rect window area)))))

(defun place-scratchpad-member (member pad workspace area compositor)
  "Put MEMBER's window into WORKSPACE as a floating frame in PAD's rectangle.

The frame's rectangle is the remembered or computed display rectangle, so a re-show on
the same output lands where the window was left.  FOCUS is the caller's business so a
multi-member pad focuses its remembered member once.  Returns WINDOW."
  (let* ((window (scratchpad-member-window member))
         (rect (scratchpad-member-display-rect member pad area)))
    (workspace-add-window workspace window :float t :focus nil)
    (maybe-exit-fullscreen-for-arrival workspace window compositor)
    (let ((frame (workspace-frame-of workspace window)))
      (when frame (setf (frame-rect frame) rect)))
    (setf (scratchpad-member-rect member) rect
          (scratchpad-member-rect-area member) area)
    (let ((node (cf:surface-scene-node window)))
      (when node (setf (scene:node-visible-p node) t)))
    (let ((toplevel (window-toplevel window)))
      (when toplevel (srv:clear-toplevel-minimized toplevel)))
    window))

(defun detach-scratchpad-member (member compositor)
  "Take MEMBER's window out of its workspace and hide it, remembering its rectangle.

The member stays on the pad; only where it is drawn changes.  Returns MEMBER."
  (let* ((window (scratchpad-member-window member))
         (workspace (and (live-window-p window)
                         (workspace-holding window compositor))))
    (when workspace
      (let ((frame (workspace-frame-of workspace window)))
        (when frame
          (setf (scratchpad-member-rect member) (frame-rect frame)
                (scratchpad-member-rect-area member) (workspace-area workspace))))
      (workspace-remove-window workspace window))
    (let ((node (and (live-window-p window) (cf:surface-scene-node window))))
      (when node (setf (scene:node-visible-p node) nil)))
    member))

(defun refresh-scratchpad-backdrop (&optional (compositor *compositor*))
  "Draw the focused output's visible modal scratchpad backdrop, or hide it.

Only a modal pad draws the backdrop; an empty modal pad still gets one while its
SPAWN-WHEN-EMPTY command starts.  Returns COMPOSITOR."
  (when compositor
    (let* ((output (focused-output compositor))
           (workspace (and output (output-selection output)))
           (pad (and output workspace
                     (find-if #'scratchpad-modal
                              (scratchpads-visible-on-output output compositor)))))
      (if pad
          (let* ((focused (scratchpad-focused-window pad))
                 (window (or (and focused
                                  (window-context focused compositor)
                                  focused)
                             (find-if (lambda (window)
                                        (window-context window compositor))
                                      (scratchpad-windows pad)))))
            (show-scratchpad-backdrop compositor window (workspace-area workspace)))
          (hide-scratchpad-backdrop compositor))))
  compositor)

(defun show-scratchpad-pad (pad output compositor &key (focus t))
  "Show PAD on OUTPUT and return its focused member window, or NIL.

Only one pad is shown per output: another pad already visible there is hidden.  A pad
visible on another output is moved here, carrying its members across.  PAD's live
members are placed as floating frames in OUTPUT's selected workspace.  With FOCUS true
the pad's remembered window (or newest member) takes the keyboard.  Returns the shown
window, or NIL for an empty pad."
  (let ((workspace (and output (output-selection output))))
    (when (and output workspace)
      (dolist (other (scratchpads-visible-on-output output compositor))
        (unless (eq other pad)
          (hide-scratchpad-pad other :compositor compositor :focus nil)))
      (let ((previous (scratchpad-visible-output pad)))
        (when (and previous (not (eq previous output)))
          (dolist (member (scratchpad-live-members pad))
            (detach-scratchpad-member member compositor))))
      (setf (scratchpad-visible-output pad) output)
      (let* ((area (workspace-area workspace))
             (members (scratchpad-live-members pad))
             (preferred (or (find (scratchpad-focused-window pad) members
                                  :key #'scratchpad-member-window :test #'eq)
                            (first members))))
        (dolist (member (reverse members))
          (let ((window (scratchpad-member-window member)))
            ;; A member still in some workspace (a pad moved mid-show) leaves it first.
            (when (window-context window compositor)
              (detach-scratchpad-member member compositor))
            (place-scratchpad-member member pad workspace area compositor)))
        (when preferred
          (let ((window (scratchpad-member-window preferred)))
            (setf (scratchpad-focused-window pad) window)
            (if focus
                (focus-change workspace window compositor :reason :command)
                (progn
                  (workspace-focus-window workspace window)
                  (apply-layout compositor)))))
        (refresh-scratchpad-backdrop compositor)
        (cf:request-frame compositor)
        (and preferred (scratchpad-member-window preferred))))))

(defun hide-scratchpad-pad (pad &key (compositor *compositor*) (focus t))
  "Hide PAD, taking its members out of any workspace, and return PAD.

The members stay on the pad, with their current rectangles remembered for the next
show.  The backdrop is refreshed and, when the hidden pad had focus on the focused
output and FOCUS is true, the workspace's replacement window takes the keyboard."
  (let ((output (scratchpad-visible-output pad))
        (had-focused nil))
    (dolist (member (scratchpad-live-members pad))
      (let* ((window (scratchpad-member-window member))
             (workspace (workspace-holding window compositor)))
        (when (and workspace (eq window (workspace-focused workspace)))
          (setf had-focused t)))
      (detach-scratchpad-member member compositor))
    (setf (scratchpad-visible-output pad) nil)
    (refresh-scratchpad-backdrop compositor)
    (when (and focus output had-focused (eq output (focused-output compositor)))
      (let* ((workspace (output-selection output))
             (next (and workspace (workspace-focused workspace))))
        (when workspace
          (focus-change workspace (and next (live-window-p next) next)
                        compositor :reason :system))))
    (cf:request-frame compositor)
    pad))

(defun move-scratchpad-pad-to-workspace (pad output workspace compositor)
  "Move PAD's shown members from OUTPUT's old workspace to WORKSPACE for a sticky switch.

The pad's members keep their rectangles because the usable area is the same, and the pad's
remembered window takes WORKSPACE's focus so SELECT-WORKSPACE gives it the keyboard.
Returns PAD."
  (declare (ignore output))
  (let* ((members (scratchpad-live-members pad))
         (old-focused (scratchpad-focused-window pad))
         (area (workspace-area workspace)))
    (dolist (member (reverse members))
      (let* ((window (scratchpad-member-window member))
             (old (workspace-holding window compositor)))
        (when old
          (let ((frame (workspace-frame-of old window)))
            (when frame
              (setf (scratchpad-member-rect member) (frame-rect frame)
                    (scratchpad-member-rect-area member) (workspace-area old))))
          (workspace-remove-window old window))
        (let ((rect (scratchpad-member-display-rect member pad area)))
          (workspace-add-window workspace window :float t :focus nil)
          (let ((frame (workspace-frame-of workspace window)))
            (when frame (setf (frame-rect frame) rect)))
          (setf (scratchpad-member-rect member) rect
                (scratchpad-member-rect-area member) area)
          (let ((node (cf:surface-scene-node window)))
            (when node (setf (scene:node-visible-p node) t))))))
    (let ((focus (or (find old-focused members
                           :key #'scratchpad-member-window :test #'eq)
                     (first members))))
      (when focus
        (setf (scratchpad-focused-window pad) (scratchpad-member-window focus))
        (workspace-focus-window workspace (scratchpad-member-window focus))))
    (refresh-scratchpad-backdrop compositor)
    pad))

(defun scratchpad-retarget-output (old-output new-output compositor)
  "Move scratchpads shown on OLD-OUTPUT to NEW-OUTPUT when the output goes away.

Their windows travel with the workspaces carried to the surviving output, so visibility
simply names the surviving output and only one pad remains shown there.  Returns
COMPOSITOR."
  (let ((pads (scratchpads-visible-on-output old-output compositor)))
    (dolist (pad pads)
      (setf (scratchpad-visible-output pad) nil))
    (dolist (pad pads)
      (dolist (other (scratchpads-visible-on-output new-output compositor))
        (unless (eq other pad)
          (hide-scratchpad-pad other :compositor compositor :focus nil)))
      (setf (scratchpad-visible-output pad) new-output)))
  compositor)

;;; ---------------------------------------------------------------------------
;;; Launching into an empty pad
;;; ---------------------------------------------------------------------------

(defun take-pending-scratchpad-launch (compositor output)
  "Remove and return the scratchpad waiting for a new window on OUTPUT, or NIL.

SYNC-SCRATCHPAD-LAUNCH records one entry per output, so a second toggle before the
window arrives replaces the pending destination rather than spawning into a stale one."
  (let ((entry (assoc output (compositor-scratchpad-launches compositor) :test #'eq)))
    (when entry
      (setf (compositor-scratchpad-launches compositor)
            (remove entry (compositor-scratchpad-launches compositor) :test #'eq))
      (cdr entry))))

(defun record-scratchpad-launch (compositor output pad)
  "Remember that OUTPUT's next spawned window should join PAD."
  (setf (compositor-scratchpad-launches compositor)
        (acons output pad
               (remove output (compositor-scratchpad-launches compositor)
                       :key #'car :test #'eq)))
  pad)

(defun spawn-when-empty-pad (pad output compositor)
  "Run PAD's SPAWN-WHEN-EMPTY command for a window that will join it on OUTPUT, or NIL."
  (let ((command (scratchpad-spawn-when-empty pad)))
    (when command
      (record-scratchpad-launch compositor output pad)
      (apply #'spawn (first command) (rest command)))))

;;; ---------------------------------------------------------------------------
;;; Show, hide, move and restore
;;; ---------------------------------------------------------------------------

(defun attach-scratchpad-member (pad member compositor &key (focus t))
  "Add MEMBER to PAD and draw it when PAD is visible; return MEMBER.

A new member of a visible pad is placed in that pad's output selected workspace and can
take focus when the pad is on the focused output.  A member of a hidden pad stays hidden."
  (push member (scratchpad-members pad))
  (setf (scratchpad-focused-window pad) (scratchpad-member-window member))
  (let* ((output (scratchpad-visible-output pad))
         (workspace (and output (output-selection output))))
    (if (and output workspace (live-window-p (scratchpad-member-window member)))
        (progn
          (place-scratchpad-member member pad workspace (workspace-area workspace) compositor)
          (if (and focus (eq output (focused-output compositor)))
              (focus-change workspace (scratchpad-member-window member) compositor
                            :reason :command)
              (apply-layout compositor))
          (refresh-scratchpad-backdrop compositor)
          (cf:request-frame compositor))
        (let ((node (and (live-window-p (scratchpad-member-window member))
                         (cf:surface-scene-node (scratchpad-member-window member)))))
          (when node (setf (scene:node-visible-p node) nil)))))
  member)

(defun add-window-to-scratchpad (compositor window pad &key source-output source-workspace
                                                          focus)
  "Put a newly placed WINDOW on PAD with its restore metadata and return the member.

WINDOW has no workspace membership yet: a launch whose SPAWN-WHEN-EMPTY command
started while PAD was open arrives here instead of the workspace, drawn immediately when
PAD is visible and hidden when it is not (D345)."
  (let ((member (make-scratchpad-member
                 window
                 :source-output source-output
                 :source-workspace source-workspace)))
    (attach-scratchpad-member pad member compositor :focus focus)))

(defun scratchpad-member-valid-source-workspace (member compositor)
  "MEMBER's remembered source workspace when it still belongs to a live output, or NIL."
  (let ((workspace (scratchpad-member-source-workspace member)))
    (when (and workspace
               (workspace-output workspace)
               (member (workspace-output workspace)
                       (compositor-outputs compositor) :test #'eq)
               (output-workspace-index (workspace-output workspace) workspace))
      workspace)))

(defun restore-scratchpad-member (pad member destination compositor &key (focus t))
  "Restore MEMBER from PAD to DESTINATION (or its remembered workspace) and return its window.

The member leaves PAD and returns to its saved workspace, output and floating state; when
that workspace has gone it lands on DESTINATION, or the pad's visible output selected
workspace, or the current workspace.  A floating window takes its remembered rectangle
clamped to the destination, while a tiled window rejoins the layout.  Restoring the last
member hides the pad.  Returns WINDOW, or NIL when the window is gone."
  (let* ((window (scratchpad-member-window member))
         (remaining (remove member (scratchpad-members pad) :test #'eq)))
    (setf (scratchpad-members pad) remaining)
    (let ((old-workspace (workspace-holding window compositor)))
      (when old-workspace
        (workspace-remove-window old-workspace window)))
    (let ((visible-output (scratchpad-visible-output pad)))
      (when (and (null remaining) visible-output)
        (hide-scratchpad-pad pad :compositor compositor :focus nil))
      (when (live-window-p window)
        (let* ((workspace (or destination
                              (scratchpad-member-valid-source-workspace member compositor)
                              (let ((output (or visible-output (focused-output compositor))))
                                (and output (output-selection output)))
                              (current-workspace compositor)))
               (float (scratchpad-member-floating-p member))
               (rect (scratchpad-member-frame-rect member)))
          (when workspace
            (let ((node (cf:surface-scene-node window)))
              (when node (setf (scene:node-visible-p node) t)))
            (assign-client :client window :workspace workspace
                           :float float :focus focus :reason :command
                           :compositor compositor)
            (when (and float rect)
              (let ((frame (workspace-frame-of workspace window))
                    (area (workspace-area workspace)))
                (when frame
                  (setf (frame-rect frame) (scratchpad-clamp-rect rect area))
                  (apply-layout compositor))))
            (refresh-scratchpad-backdrop compositor)
            (cf:request-frame compositor)
            window))))))

(defun sync-scratchpads (&optional (compositor *compositor*))
  "Drop named scratchpads the loaded configuration no longer declares.

Their windows are restored to their remembered destinations through
RESTORE-SCRATCHPAD-MEMBER, and the pad is removed from the collection.  Called after a
configuration file has loaded; the implicit default pad is never removed.  Returns
COMPOSITOR."
  (when compositor
    (let ((removed '()))
      (maphash (lambda (name pad)
                 (unless (or (string-equal name +default-scratchpad-name+)
                             (scratchpad-declared-p pad))
                   (push (cons name pad) removed)))
               (compositor-scratchpad compositor))
      (dolist (entry removed)
        (let ((pad (cdr entry)))
          (dolist (member (copy-list (scratchpad-members pad)))
            (when (live-window-p (scratchpad-member-window member))
              (restore-scratchpad-member pad member nil compositor :focus nil)))
          (remhash (car entry) (compositor-scratchpad compositor))))
      (refresh-scratchpad-backdrop compositor)
      compositor)))

(defun scratchpad-shown-window (&rest arguments)
  "The member window of the selected scratchpad currently in a workspace, or NIL.

With no argument this asks the implicit \"default\" pad; a pad name or a positional
compositor is accepted as for SCRATCHPAD-TOGGLE.  A stored window that is hidden or on a
pad that is not shown answers NIL, so this is the query for the window a toggle would
hide."
  (multiple-value-bind (pad compositor)
      (scratchpad-command-target arguments *compositor*)
    (let* ((focused (scratchpad-focused-window pad))
           (focused-member
             (and focused
                  (member focused (scratchpad-windows pad) :test #'eq)
                  (window-context focused compositor)
                  focused)))
      (or focused-member
          (find-if (lambda (window) (window-context window compositor))
                   (scratchpad-windows pad))))))

(defun scratchpad-toggle (&rest arguments)
  "Show or hide a scratchpad on the focused output, and return the shown window or NIL.

With no argument the implicit \"default\" pad is toggled; a name toggles that named pad
and a positional compositor is still accepted for commands written before named pads
existed.  Showing a pad on another output moves it here; showing hides any other pad on
this output.  Opening an empty pad runs its :SPAWN-WHEN-EMPTY command when configured and
keeps the pad open so the launched window joins it.  Toggling a pad visible on the
focused output hides it and answers NIL.  Returns the focused shown member when the pad
is now showing, NIL when hidden or still empty."
  (multiple-value-bind (pad compositor)
      (scratchpad-command-target arguments *compositor*)
    (let* ((output (or (focused-output compositor)
                       (first (compositor-outputs compositor))))
           (visible (scratchpad-visible-output pad)))
      (cond
        ((and output (eq visible output))
         (hide-scratchpad-pad pad :compositor compositor)
         nil)
        ((and output visible (not (eq visible output)))
         ;; Visible on another output: move it to the invoking output.
         (if (scratchpad-live-members pad)
             (show-scratchpad-pad pad output compositor)
             (progn
               (dolist (other (scratchpads-visible-on-output output compositor))
                 (unless (eq other pad)
                   (hide-scratchpad-pad other :compositor compositor :focus nil)))
               (setf (scratchpad-visible-output pad) output)
               (refresh-scratchpad-backdrop compositor)
               (cf:request-frame compositor)
               nil)))
        ((null (scratchpad-live-members pad))
         (if (and output (scratchpad-spawn-when-empty pad))
             (progn
               (dolist (other (scratchpads-visible-on-output output compositor))
                 (unless (eq other pad)
                   (hide-scratchpad-pad other :compositor compositor :focus nil)))
               (setf (scratchpad-visible-output pad) output)
               (spawn-when-empty-pad pad output compositor)
               (refresh-scratchpad-backdrop compositor)
               (cf:request-frame compositor)
               nil)
             nil))
        (t
         (show-scratchpad-pad pad output compositor))))))

(defun move-window-to-scratchpad (&rest arguments)
  "Move the focused window to a scratchpad and return it, or NIL.

With no argument this is the implicit \"default\" pad; a name or a positional compositor
is accepted as for SCRATCHPAD-TOGGLE.  A window on the desktop keeps its source output,
workspace, floating state and rectangle as restore metadata, leaves its workspace, and
is hidden on the pad.  A window already on the target pad hides the pad, making the key a
toggle for the focused window; a window on another pad moves to the target pad.  When the
target pad is visible on the focused output the window joins it there immediately.
Returns WINDOW, or NIL when nothing is focused."
  (multiple-value-bind (pad compositor)
      (scratchpad-command-target arguments *compositor*)
    (let ((window (focused-window compositor)))
      (when window
        (let ((existing (scratchpad-pad-of-window window compositor)))
          (cond
            ((eq existing pad)
             (when (scratchpad-visible-output pad)
               (hide-scratchpad-pad pad :compositor compositor))
             window)
            (t
             (multiple-value-bind (group frame) (window-context window compositor)
               (let* ((old-member (and existing
                                       (find window (scratchpad-members existing)
                                             :key #'scratchpad-member-window :test #'eq)))
                      (member (or old-member
                                  (let ((floating (and group frame
                                                       (workspace-floating-frame-p group frame))))
                                    (make-scratchpad-member
                                     window
                                     :source-output (and group (workspace-output group))
                                     :source-workspace group
                                     :floating-p (and floating t)
                                     :frame-rect (and floating (frame-rect frame))
                                     :rect (and floating (frame-rect frame))
                                     :rect-area (and floating (workspace-area group)))))))
                 (when (and (or group old-member) member)
                   (when existing
                     (setf (scratchpad-members existing)
                           (remove old-member (scratchpad-members existing) :test #'eq))
                     (detach-scratchpad-member old-member compositor)
                     (when (and (null (scratchpad-members existing))
                                (scratchpad-visible-output existing)
                                (scratchpad-hide-when-empty existing))
                       (hide-scratchpad-pad existing :compositor compositor :focus nil)))
                   (when group
                     (let ((node (cf:surface-scene-node window)))
                       (when node (setf (scene:node-visible-p node) nil)))
                     (workspace-remove-window group window)
                     (let ((next (workspace-focused group)))
                       (focus-change group (and (live-window-p next) next) compositor)))
                   (attach-scratchpad-member pad member compositor :focus t)
                   (refresh-scratchpad-backdrop compositor)
                   (cf:request-frame compositor)
                   window))))))))))

(defun restore-window-from-scratchpad (&key window pad (compositor *compositor*))
  "Restore WINDOW (or the focused window) from its scratchpad to its workspace; return it.

WINDOW defaults to the focused window.  A PAD, when given, must be the pad holding the
window.  The window returns to the output, workspace and tiled or floating state it came
from when that still exists, and to the current workspace otherwise.  Returns WINDOW, or
NIL when the window is not a scratchpad member or has gone."
  (let* ((compositor (or compositor *compositor*
                          (error "RESTORE-WINDOW-FROM-SCRATCHPAD needs a running compositor")))
         (target (or window (focused-window compositor)))
         (owner (and pad (scratchpad-named pad compositor))))
    (when target
      (let ((owner (or owner (scratchpad-pad-of-window target compositor))))
        (when owner
          (let ((member (find target (scratchpad-members owner)
                              :key #'scratchpad-member-window :test #'eq)))
            (and member (restore-scratchpad-member owner member nil compositor :focus t))))))))
