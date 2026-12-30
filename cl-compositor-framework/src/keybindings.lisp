;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Keybindings: compositor policy consulted before the client
;;;; (docs/framework.md §5).  A binding pairs a key name and a modifier mask
;;;; with a function, and the key path asks the table first, so a key that a
;;;; binding consumes never reaches the focused window.
;;;;
;;;; Keys are named, not numbered, as in cf.input's tables: the name is what a
;;;; config file contains, and the evdev code -- the number the wire carries
;;;; -- is derived from it in one place.
;;;;
;;;; Matching is exact on the modifier mask at the moment of the press.  A
;;;; binding on Alt+Escape therefore does not fire while Alt+Shift is held,
;;;; which is what makes a binding table predictable; a compositor that wants
;;;; "any of these" adds more bindings.
;;;;
;;;; A binding can also carry a release action, a repeat flag, a cooldown and the
;;;; two policy flags that let it run while the session is locked or a focused
;;;; client inhibits shortcuts.  The press action runs on the press and the
;;;; release action runs when the key comes up; the release is not inferred from
;;;; the table at release time, because the binding that consumed the press may
;;;; have been replaced or unbound while the key was held.

(in-package #:cl-user)

(in-package #:cf.keybindings)

;;; ---------------------------------------------------------------------------
;;; Bindings and the table
;;; ---------------------------------------------------------------------------

(defclass keybinding ()
  ((key :initarg :key :reader keybinding-key)
   (modifiers :initarg :modifiers :initform 0 :reader keybinding-modifiers)
   (function :initarg :function :initform nil :reader keybinding-function)
   (release-function :initarg :release :initform nil
                     :reader keybinding-release-function)
   (description :initarg :description :initform nil :reader keybinding-description)
   (reserved :initarg :reserved :initform nil :reader keybinding-reserved-p)
   (repeat :initarg :repeat :initform nil :reader keybinding-repeat-p)
   (cooldown-ms :initarg :cooldown-ms :initform nil
                :reader keybinding-cooldown-ms)
   (allow-when-locked :initarg :allow-when-locked :initform nil
                      :reader keybinding-allow-when-locked-p)
   (allow-when-inhibited :initarg :allow-when-inhibited :initform nil
                         :reader keybinding-allow-when-inhibited-p)
   (last-press-time :initform nil :accessor keybinding-last-press-time)
   (last-release-time :initform nil :accessor keybinding-last-release-time))
  (:documentation
   "One binding: KEY pressed with exactly MODIFIERS runs FUNCTION.

KEY is a cf.input key name, compared with STRING-EQUAL.  MODIFIERS is the mask
that must be depressed at the press, with no other modifier bits set, and
defaults to 0.  FUNCTION is called with no arguments; whatever it needs it
closes over, which is what makes a config file and a REPL session the same
thing.  RELEASE-FUNCTION, when present, runs once the key comes up if the press
was consumed by this binding.  DESCRIPTION is an optional human-readable label,
so a table can be listed back or checked against what was bound.  RESERVED-P
marks a shortcut the compositor keeps even while a focused client holds a
keyboard-shortcuts inhibitor, such as rattoon's console VT switch chord;
ALLOW-WHEN-INHIBITED-P does the same for one configured binding.  REPEAT-P lets
the press action repeat while the key is held at the seat's repeat rate and
delay; COOLDOWN-MS, when positive, suppresses a repeated press or release
action within that many milliseconds while still consuming the input.
ALLOW-WHEN-LOCKED-P lets the binding run while the session is locked.  The last
fired times are per phase, so a press cooldown and a release cooldown on the
same chord do not share a clock."))

(defclass keybinding-table ()
  ((bindings :initarg :bindings :initform nil :accessor keybinding-table-bindings))
  (:documentation
   "The bindings a compositor consults, most recently added first.

BINDINGS holds the KEYBINDING instances and is read and replaced through
KEYBINDING-TABLE-BINDINGS.  Lookup is exact on the key name and on the modifier
mask, and the first match wins, so the newest binding is the one a press finds
and an older binding for the same pair is unreachable.  MAKE-KEYBINDING-TABLE
builds an empty table, or one over a copy of a supplied binding list."))

(defun make-keybinding-table (&key (bindings nil))
  (make-instance 'keybinding-table :bindings (copy-list bindings)))

(defun add-keybinding (table key function &key (modifiers 0) description reserved
                       release repeat cooldown-ms allow-when-locked
                       allow-when-inhibited)
  "Bind KEY with MODIFIERS to FUNCTION in TABLE, and return TABLE.

KEY is a cf.input key name, MODIFIERS the exact mask that must be depressed
(default 0), and FUNCTION called with no arguments, or NIL when only RELEASE is
given.  RELEASE is called once on release when the press was consumed by this
binding.  DESCRIPTION is an optional human-readable label.  RESERVED and
ALLOW-WHEN-INHIBITED mark the binding as one the compositor keeps while a client
inhibits keyboard shortcuts.  REPEAT lets the press action repeat while held.
COOLDOWN-MS is a non-negative number of milliseconds that suppresses repeated
press or release actions while still consuming the chord.  ALLOW-WHEN-LOCKED
lets the binding run behind a locked session.  At least one of FUNCTION and
RELEASE must be supplied.  A binding for the same KEY and MODIFIERS is replaced;
the new binding goes to the front of the table, which is where lookup starts."
  (unless (or function release)
    (error "a key binding for ~S needs an action or a release action" key))
  (when (and cooldown-ms
             (not (and (realp cooldown-ms) (not (minusp cooldown-ms)))))
    (error "the cooldown for ~S must be a non-negative number of milliseconds or NIL, not ~S"
           key cooldown-ms))
  (setf (keybinding-table-bindings table)
        (cons (make-instance 'keybinding :key key :modifiers modifiers
                                        :function function
                                        :release release
                                        :description description
                                        :reserved reserved
                                        :repeat (and repeat t)
                                        :cooldown-ms cooldown-ms
                                        :allow-when-locked (and allow-when-locked t)
                                        :allow-when-inhibited (and allow-when-inhibited t))
              (remove-if (lambda (binding)
                           (and (string-equal key (keybinding-key binding))
                                (= modifiers (keybinding-modifiers binding))))
                         (keybinding-table-bindings table))))
  table)

(defun remove-keybinding (table key &key (modifiers 0))
  "Drop the binding for KEY with MODIFIERS from TABLE.

KEY is a cf.input key name and MODIFIERS the exact mask, default 0.  Returns
true when a binding was removed and NIL when there was nothing to drop."
  (let ((before (length (keybinding-table-bindings table))))
    (setf (keybinding-table-bindings table)
          (remove-if (lambda (binding)
                       (and (string-equal key (keybinding-key binding))
                            (= modifiers (keybinding-modifiers binding))))
                     (keybinding-table-bindings table)))
    (/= before (length (keybinding-table-bindings table)))))

(defun binding-allowed-p (binding &key locked inhibited)
  "Whether BINDING may run while the session is LOCKED or shortcuts are INHIBITED.

A locked session blocks every binding except one marked ALLOW-WHEN-LOCKED.  A
focused client that inhibits shortcuts blocks ordinary bindings, but a binding
marked RESERVED or ALLOW-WHEN-INHIBITED stays available in either mode."
  (and (or (not locked) (keybinding-allow-when-locked-p binding))
       (or (not inhibited)
           (keybinding-reserved-p binding)
           (keybinding-allow-when-inhibited-p binding))))

(defun binding-for (table key modifiers &key reserved-only locked)
  "Return the binding for KEY pressed with exactly MODIFIERS, or NIL.

KEY is a cf.input key name, compared with STRING-EQUAL, so case does not matter.
MODIFIERS is the exact mask depressed at the press: a binding for Alt+Escape is
not found while Alt+Shift is held.  RESERVED-ONLY restricts the lookup to
bindings available while a client inhibits shortcuts (RESERVED or
ALLOW-WHEN-INHIBITED).  LOCKED restricts it to bindings marked ALLOW-WHEN-LOCKED."
  (find-if (lambda (binding)
             (and (string-equal key (keybinding-key binding))
                  (= modifiers (keybinding-modifiers binding))
                  (binding-allowed-p binding
                                     :locked locked
                                     :inhibited reserved-only)))
           (keybinding-table-bindings table)))

(defun keybinding-cooling-down-p (binding phase time)
  "Whether BINDING's PHASE (:press or :release) is still cooling down at TIME.

The press and release phases have separate clocks: a press cooldown and a
release cooldown on one chord do not suppress each other."
  (let ((cooldown (keybinding-cooldown-ms binding)))
    (and cooldown (plusp cooldown)
         (let ((last (ecase phase
                       (:press (keybinding-last-press-time binding))
                       (:release (keybinding-last-release-time binding)))))
           (and last (< time (+ last (/ cooldown 1000.0d0))))))))

(defun fire-keybinding-press (binding time)
  "Run BINDING's press action at TIME unless its cooldown suppresses it.

Returns true when an action ran.  A binding with no press action (a release-only
binding) is still found and consumed by the caller; this function does nothing
and returns NIL for it.  When the action runs, TIME is recorded as the start of
the press cooldown."
  (let ((function (keybinding-function binding)))
    (when (and function (not (keybinding-cooling-down-p binding :press time)))
      (setf (keybinding-last-press-time binding) time)
      (funcall function)
      t)))

(defun fire-keybinding-release (binding time)
  "Run BINDING's release action at TIME unless its cooldown suppresses it.

Returns true when an action ran, and records TIME as the start of the release
cooldown.  A binding without a release action does nothing and returns NIL."
  (let ((function (keybinding-release-function binding)))
    (when (and function (not (keybinding-cooling-down-p binding :release time)))
      (setf (keybinding-last-release-time binding) time)
      (funcall function)
      t)))

(defun dispatch-keybinding (table key modifiers &key reserved-only locked
                                                   (time (wayland.ffi:monotonic-seconds)))
  "Run the press action for KEY pressed with exactly MODIFIERS, and return true
when a binding consumed it.

KEY is a cf.input key name, MODIFIERS the exact mask at the moment of the
press, and TABLE the table to consult.  RESERVED-ONLY asks for a shortcut
available while a focused surface inhibits keyboard shortcuts; LOCKED asks for a
binding allowed while the session is locked.  TIME is the monotonic time used
for cooldown checks, defaulting to the current monotonic clock.  True means the
key was consumed, so the caller forwards the key to the focused client only
when this returns NIL.  A binding whose function returns NIL, or whose cooldown
suppresses the action, still consumed the key: whether the function did
something and whether the client got the key are different questions, and the
second one is the question here."
  (let ((binding (binding-for table key modifiers
                             :reserved-only reserved-only :locked locked)))
    (when binding
      (fire-keybinding-press binding time)
      t)))
