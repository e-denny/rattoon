;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; logind: what the session manager asks the compositor to do.
;;;;
;;;; The framework knows how to listen to logind (cf.compositor, LOGIND.lisp);
;;;; this file is the policy a running rattoon puts on top.  Two signals matter and they
;;;; lead to the same place:
;;;;
;;;;   PrepareForSleep(true)  the machine is about to sleep, so lock first
;;;;   Session.Lock           the session has been asked to lock, so lock now
;;;;
;;;; Both go through LOCK-NOW, which is exactly what the idle timeout and the (lock)
;;;; binding use, so there is one lock path and one supervision of the child.  The
;;;; session lock itself belongs to the client that takes it; a compositor cannot
;;;; release it, so Unlock is noted and handed back to the client.
;;;;
;;;; The laptop lid's combined state arrives as logind's Manager.LidClosed property, and
;;;; SET-EVENTS configures the commands to run when it closes and opens (D359).  Like the
;;;; sleep and lock signals, the state hook is read once when the monitor opens (so a
;;;; session started with the lid already closed runs the close command) and then on each
;;;; change.
;;;;
;;;; A sleep that logind is holding waits for the locked frame.  The framework's monitor
;;;; owns the delaying descriptor, and PREPARE-FOR-SLEEP answers whether a frame is coming
;;;; at all; the lock protocol's own moment (lock.lisp's SESSION-LOCK-REQUESTED) is what
;;;; releases the hold.  A lock taken for any other reason releases nothing, because no
;;;; sleep is waiting.
;;;;
;;;; Starting the monitor is best-effort and belongs to the program rather than to
;;;; START: a session built by a test, a --check-config run and a container with no system
;;;; bus all keep working with no monitor at all.

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; The subscription
;;; ---------------------------------------------------------------------------

(defun start-logind-monitor (compositor)
  "Subscribe COMPOSITOR to logind's sleep and lock signals, and return the monitor.

Returns NIL when there is no system bus or no logind session, which is a session without
those signals rather than a failure; the reason is in the log.  Idempotent in the sense
that a second call replaces a monitor that has been closed, and does not open a second
connection while one is live."
  (let ((existing (compositor-logind-monitor compositor)))
    (when (and existing (not (cf:logind-monitor-disabled-p existing)))
      (return-from start-logind-monitor existing))
    (when existing
      (cf:close-logind-monitor existing))
    (setf (compositor-logind-monitor compositor)
          (cf:open-logind-monitor compositor))))

(defun poll-logind-monitor (compositor)
  "Read and act on whatever logind has said since the last cycle; returns COMPOSITOR.

Called once per session cycle with no wait, so a signal that arrived while the compositor
was busy is handled at the end of that cycle.  A session with no monitor does nothing."
  (let ((monitor (compositor-logind-monitor compositor)))
    (when monitor
      (cf:poll-logind-monitor monitor)))
  compositor)

(defun stop-logind-monitor (compositor)
  "Close COMPOSITOR's logind subscription, if it has one, and return COMPOSITOR.

Idempotent, because a session that stops twice must not close a descriptor twice."
  (let ((monitor (compositor-logind-monitor compositor)))
    (when monitor
      (cf:close-logind-monitor monitor)
      (setf (compositor-logind-monitor compositor) nil)))
  compositor)

;;; ---------------------------------------------------------------------------
;;; The policy
;;; ---------------------------------------------------------------------------

(defmethod cf:prepare-for-sleep ((compositor rattoon-compositor) starting-p)
  "Lock the session before the machine sleeps, and say what state it woke into.

Returns true when the sleep is worth holding: a lock client was started, or one is
already on its way and will present its frame.  A session that is already locked is
ready as it stands, and a session with no lock command cannot become ready, so both
answer NIL and the machine is not held for a frame that will not come.  The waking
signal starts nothing and answers NIL; the framework takes a new hold afterwards."
  (if starting-p
      (cond
        ((cf:compositor-locked-p compositor)
         (srv:log-message :info "logind: the machine is going to sleep, and the session is locked")
         nil)
        (t
         (srv:log-message :info "logind: the machine is going to sleep, locking the session")
         (or (lock-now compositor)
             ;; A client that was already starting will lock when it connects, so the
             ;; sleep should wait for it even though nothing new was started here.
             (and (compositor-lock-process compositor) t))))
      (progn
        (srv:log-message :info "logind: the machine woke, and the session is ~:[unlocked~;locked~]"
                         (cf:compositor-locked-p compositor))
        nil)))

(defmethod cf:logind-session-lock-requested ((compositor rattoon-compositor))
  "Lock the session because logind asked it to, through the idle timeout's own path."
  (srv:log-message :info "logind: the session has been asked to lock")
  (lock-now compositor))

(defmethod cf:logind-session-unlock-requested ((compositor rattoon-compositor))
  "Record that logind asked the session to unlock, and leave the lock client to it.

The session lock is the client's under ext-session-lock, so this compositor cannot release
it; a client that listens to logind itself, or a person at the keyboard, is what unlocks.
Killing the running client to obey the signal would turn a session-manager request into a
way past the lock screen, which is not this compositor's policy."
  (declare (ignore compositor))
  (srv:log-message :info
                   "logind: the session has been asked to unlock; the lock client owns the release")
  nil)

;;; ---------------------------------------------------------------------------
;;; Lid events
;;; ---------------------------------------------------------------------------

(defun parse-lid-command (value key)
  "VALUE as a command word list for event KEY, or NIL to run nothing.

A string is split on whitespace, matching Umbriel's command-string configuration; a
non-empty list of non-empty strings is taken as the words already.  Anything else is
refused naming KEY."
  (cond
    ((null value) nil)
    ((stringp value)
     (let ((words (remove ""
                          (uiop:split-string value
                                             :separator '(#\Space #\Tab #\Newline #\Return))
                          :test #'string=)))
       (unless words
         (error "~S must name a command, not an empty string" key))
       words))
    ((and (config-proper-list-p value) value
          (every (lambda (word) (and (stringp word) (plusp (length word)))) value))
     (copy-list value))
    (t
     (error "~S must be a command string or a non-empty list of words, not ~S"
            key value))))

(defun set-events (&rest options)
  "Set the lid event commands and return the plist now in force.

OPTIONS take :LID-CLOSE and :LID-OPEN, each a command string split on whitespace, a
non-empty list of words, or NIL to run nothing.  The commands are started with SPAWN in
this session's environment (WAYLAND_DISPLAY, XDG_RUNTIME_DIR, DISPLAY, and any
SET-ENVIRONMENT-VARIABLES), not supervised, so a missing helper does not keep the lid
state from being recorded.  logind combines every lid switch on the machine: the close
command runs when the combined state becomes closed, the open command when it becomes
open, and the command for the state found when the logind monitor opens runs once at
startup.  An omitted key resets to NIL within the call, BEGIN-CONFIGURATION resets both
before a reload, an unknown key or bad command is refused by name, and the command runs
only if logind exposes a lid property.

    (set-events :lid-close \"notify-send 'The laptop lid is closed!'\"
                :lid-open  '(\"notify-send\" \"The laptop lid is open!\"))"
  (let ((compositor (config-compositor))
        (lid-close nil)
        (lid-open nil)
        (unknown '()))
    (loop for cell on options by #'cddr
          for key = (first cell)
          for value = (second cell)
          do (cond
               ((null (cdr cell))
                (error "set-events: ~S needs a value" key))
               ((eq key :lid-close)
                (setf lid-close (parse-lid-command value :lid-close)))
               ((eq key :lid-open)
                (setf lid-open (parse-lid-command value :lid-open)))
               (t (push key unknown))))
    (when unknown
      (error "unknown event option~P ~S; SET-EVENTS takes :lid-close and :lid-open"
             (length unknown) (nreverse unknown)))
    (setf (compositor-lid-close-command compositor) lid-close
          (compositor-lid-open-command compositor) lid-open)
    (list :lid-close lid-close :lid-open lid-open)))

(defmethod cf:lid-state-changed ((compositor rattoon-compositor) closed-p)
  "Run the configured lid-close or lid-open command through SPAWN.

Returns the started process or NIL when no command is configured or the program could
not start; the state is logged either way so a machine with no command still leaves a
trace of the lid event."
  (let ((command (if closed-p
                     (compositor-lid-close-command compositor)
                     (compositor-lid-open-command compositor))))
    (if command
        (progn
          (srv:log-message :info "events: the laptop lid is ~:[open~;closed~]; running ~{~A~^ ~}"
                           closed-p command)
          (apply #'spawn (first command) (rest command)))
        (progn
          (srv:log-message :info "events: the laptop lid is ~:[open~;closed~]" closed-p)
          nil))))
