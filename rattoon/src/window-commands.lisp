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
;;; The scratchpad
;;; ---------------------------------------------------------------------------

(defun scratchpad-shown-window (&optional (compositor *compositor*))
  "The scratchpad window that is currently in a group, or NIL.

A scratchpad window is on COMPOSITOR's list whether it is showing or not; what tells the
two apart is whether it has a frame, so the answer is looked up rather than remembered."
  (find-if (lambda (window) (window-context window compositor))
           (compositor-scratchpad compositor)))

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

(defun show-scratchpad-window (window workspace area &optional (compositor *compositor*))
  "Put WINDOW into WORKSPACE as a floating frame centred in AREA; returns WINDOW.

A floating frame because a scratchpad is outside the arrangement by definition: the
tiles keep their slots and the palette is laid over them.  The frame's rectangle is the
centred one, so a cascade's offset never moves it off the middle.  Returns WINDOW."
  (workspace-add-window workspace window :float t :focus t)
  (maybe-exit-fullscreen-for-arrival workspace window compositor)
  (let ((frame (workspace-frame-of workspace window)))
    (when frame (setf (frame-rect frame) (scratchpad-rect window area))))
  (let ((node (cf:surface-scene-node window)))
    (when node (setf (scene:node-visible-p node) t)))
  (let ((toplevel (window-toplevel window)))
    (when toplevel (srv:clear-toplevel-minimized toplevel)))
  (focus-change workspace window compositor)
  (show-scratchpad-backdrop compositor window area)
  (cf:request-frame compositor)
  window)

(defun hide-scratchpad-window (window group &optional (compositor *compositor*))
  "Take WINDOW out of GROUP's arrangement, hide it, and return WINDOW.

The window stays on the scratchpad list: hiding is not forgetting.  The keyboard goes to
whatever takes its place, as a close or a minimize would, and the floating frame it was
in goes with it, so the next showing makes a fresh centred one."
  (let ((node (cf:surface-scene-node window)))
    (workspace-remove-window group window)
    (when node (setf (scene:node-visible-p node) nil))
    (hide-scratchpad-backdrop compositor)
    (let ((next (workspace-focused group)))
      (focus-change group (and (live-window-p next) next) compositor))
    (cf:request-frame compositor)
    window))

(defun move-window-to-scratchpad (&optional (compositor *compositor*))
  "Move the focused window to the scratchpad, or hide it if it is already there.

A window that is not a scratchpad window leaves its group -- its space goes back to the
neighbours -- and waits on the list; a scratchpad window that is showing is hidden, which
is what makes the key a toggle for the window it is on.  Returns the window, or NIL when
nothing is focused."
  (let ((window (focused-window compositor)))
    (when window
      (multiple-value-bind (group frame) (window-context window compositor)
        (declare (ignore frame))
        (when group
          (if (scratchpad-window-p window compositor)
              (progn (hide-scratchpad-window window group compositor) window)
              (progn
                (let ((node (cf:surface-scene-node window)))
                  (when node (setf (scene:node-visible-p node) nil)))
                (workspace-remove-window group window)
                (push window (compositor-scratchpad compositor))
                (let ((next (workspace-focused group)))
                  (focus-change group (and (live-window-p next) next) compositor))
                (cf:request-frame compositor)
                window)))))))

(defun scratchpad-toggle (&optional (compositor *compositor*))
  "Show the scratchpad window over the selected workspace, or hide it again.

Showing puts the window into the selected workspace as a floating frame centred in the
workspace area; hiding takes it out and leaves it on the list.  A window that is showing
in another workspace is moved to this one rather than being hidden and shown again, so
the key means the same thing on every workspace.  Returns the window when it is now showing, NIL
when it was hidden or there was nothing to show."
  (let* ((workspace (current-workspace compositor))
         (area (and workspace (workspace-area workspace)))
         (window (scratchpad-shown-window compositor)))
    (when (and workspace area)
      (cond
        ((and window (multiple-value-bind (shown-workspace frame)
                         (window-context window compositor)
                       (declare (ignore frame))
                       (eq shown-workspace workspace)))
         (hide-scratchpad-window window workspace compositor)
         nil)
        (window
         (multiple-value-bind (shown-workspace frame)
             (window-context window compositor)
           (declare (ignore frame))
           (when shown-workspace (hide-scratchpad-window window shown-workspace compositor)))
         (show-scratchpad-window window workspace area compositor))
        (t
         (let ((candidate (first (remove-if-not #'live-window-p
                                                (compositor-scratchpad compositor)))))
           (and candidate (show-scratchpad-window candidate workspace area compositor))))))))
