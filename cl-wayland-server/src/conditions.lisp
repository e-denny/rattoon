;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The server's conditions, and the logging they are reported through.
;;;;
;;;; The failure policy is the point: a failure a client causes never reaches
;;;; the debugger and never stops the compositor (docs/architecture.md §6).
;;;; SERVER-ERROR is the root of everything here, in three kinds:
;;;;
;;;;   socket-condition   the listening socket could not be named, locked or
;;;;                      bound, or another process holds the lock
;;;;   wl-protocol-error  the client broke the protocol; it is sent
;;;;                      wl_display.error and then disconnected
;;;;   internal-error     a bug on this side; logged at :error (with a
;;;;                      backtrace at :debug), reported as `implementation'
;;;;                      and disconnected
;;;;
;;;; Everything else a client can do -- EOF, EPIPE, a truncated descriptor set,
;;;; a malformed message -- is a condition already defined in wayland.ffi,
;;;; wayland.io or wayland.wire, and the connection layer re-expresses it as a
;;;; wl-protocol-error or as an orderly teardown (CLIENT.LISP).  The logging
;;;; functions at the end of the file write one line per event, and format
;;;; nothing at all for a level that is off.

(in-package #:wayland.server)

;;; ---------------------------------------------------------------------------
;;; Server conditions
;;; ---------------------------------------------------------------------------

;; The root of every condition this file defines.  DETAIL is the human-readable
;; text the reports below print; SOCKET-CONDITION prints its CAUSE beside it.
(define-condition server-error (error)
  ((detail :initarg :detail :initform nil :reader server-error-detail))
  (:report (lambda (condition stream)
             (format stream "wayland server error~@[: ~A~]"
                     (server-error-detail condition)))))

(define-condition socket-condition (server-error)
  ((path :initarg :path :reader socket-condition-path)
   (cause :initarg :cause :initform nil :reader socket-condition-cause))
  (:report (lambda (condition stream)
             (format stream "socket ~A: ~A~@[ (~A)~]"
                     (socket-condition-path condition)
                     (server-error-detail condition)
                     (socket-condition-cause condition)))))

;; A held lock is worth its own condition and its own wording, because "is a
;; compositor already running?" is the question a user asks when the socket name
;; is taken (SOCKET.LISP).
(define-condition socket-in-use (socket-condition) ()
  (:default-initargs
   :detail "another server holds the lock; is a compositor already running?"))

(define-condition socket-path-condition (socket-condition) ())

;;; ---------------------------------------------------------------------------
;;; The wl_display.error codes (wayland.xml, wl_display.error)
;;; ---------------------------------------------------------------------------

;; The four codes the server sends; the wire takes them as a uint.
(defconstant +error-invalid-object+ 0)
(defconstant +error-invalid-method+ 1)
(defconstant +error-no-memory+ 2)
(defconstant +error-implementation+ 3)

;;; ---------------------------------------------------------------------------
;;; Client-caused failures
;;; ---------------------------------------------------------------------------

;; OBJECT-ID is NIL when the failure belongs to no object in particular; the
;; report and the wire then both fall back to 1, the id a client always knows
;; wl_display by.  MESSAGE is the text the client is told.
(define-condition wl-protocol-error (server-error)
  ((client :initarg :client :reader wl-protocol-error-client)
   (object-id :initarg :object-id :initform nil :reader wl-protocol-error-object-id)
   (code :initarg :code :initform +error-invalid-method+
         :reader wl-protocol-error-code)
   (message :initarg :message :initform "" :reader wl-protocol-error-message))
  (:report (lambda (condition stream)
             (format stream "protocol error on object ~D (code ~D): ~A"
                     (or (wl-protocol-error-object-id condition) 1)
                     (wl-protocol-error-code condition)
                     (wl-protocol-error-message condition)))))

(defun protocol-error (client object-id code control &rest arguments)
  "Signal a protocol error caused by CLIENT.

CLIENT is the peer to disconnect, OBJECT-ID the object the failure is about (NIL
when no object applies, shown as id 1), CODE one of the +ERROR-... constants,
and CONTROL and ARGUMENTS a FORMAT control string and its arguments for the
message the client is told.  The connection layer turns the condition into
wl_display.error, a flush and a disconnect (CLIENT.LISP).  This function
signals, so it does not return."
  (error 'wl-protocol-error
         :client client
         :object-id object-id
         :code code
         :message (apply #'format nil control arguments)))

;; Signalled with ERROR from inside dispatch, so the handlers in CLIENT.LISP are
;; still on the stack and the backtrace is live.  The connection layer logs it
;; at :error, adds a backtrace when :debug is enabled, and reports
;; wl_display.error code `implementation' before it disconnects.
(define-condition internal-error (server-error)
  ((client :initarg :client :initform nil :reader internal-error-client)
   (cause :initarg :cause :initform nil :reader internal-error-cause)))

;;; ---------------------------------------------------------------------------
;;; Logging
;;; ---------------------------------------------------------------------------

(defparameter *log-level* :info
  "The lowest level that is logged: one of :DEBUG, :INFO, :WARN, :ERROR.

Defaults to :INFO.  Nothing below this level is formatted at all, so a hot path
can call LOG-MESSAGE at :DEBUG without paying for a string it discards.")

;; Dynamic, so a test or a demo can capture the log by rebinding it.
(defparameter *log-stream* *error-output*)

;; The level names in order, and the table LOG-ENABLED-P compares through.  A
;; name missing from this list counts as :INFO.
(defparameter +log-levels+ '((:debug . 0) (:info . 1) (:warn . 2) (:error . 3)))

;; True when a line at LEVEL would be written.  Callers also use it to skip work
;; done only for a log line, such as collecting a backtrace (CLIENT.LISP).
(defun log-enabled-p (level)
  (>= (or (cdr (assoc level +log-levels+)) 1)
      (or (cdr (assoc *log-level* +log-levels+)) 1)))

(defun log-message (level control &rest arguments)
  "Write one line for an event, if LEVEL is enabled.

LEVEL is one of :DEBUG, :INFO, :WARN or :ERROR, CONTROL and ARGUMENTS a FORMAT
control string and its arguments, and the line goes to *LOG-STREAM*.  It is
formatted only when the level is enabled: a compositor running at :INFO must not
pay to build strings for the :DEBUG messages it would throw away
(docs/protocol-layer.md §10).  Returns NIL."
  (when (log-enabled-p level)
    (format *log-stream* "~&wayland-server [~(~A~)] ~?~%"
            level control arguments)
    (finish-output *log-stream*))
  nil)

(defun client-log (client level control &rest arguments)
  "Write a log line attributed to CLIENT.

The client's connection number and its peer pid prefix the message; a client
accepted under a security context also carries its sandbox engine and, when set,
its application and instance ids, so a line from a sandboxed client is still
identifiable after the creator has gone.  LEVEL, CONTROL and ARGUMENTS mean what
they do in LOG-MESSAGE, and the line is written under the same level check.
Returns NIL."
  (when (log-enabled-p level)
    (let ((context (client-security-context client)))
      (if context
          (apply #'log-message level
                 (concatenate
                  'string
                  "client ~D (pid ~D, sandbox ~A~@[, app ~A~]~@[, instance ~A~]): "
                  control)
                 (client-id client) (client-pid client)
                 (or (security-context-record-sandbox-engine context) "?")
                 (security-context-record-app-id context)
                 (security-context-record-instance-id context)
                 arguments)
          (apply #'log-message level
                 (concatenate 'string "client ~D (pid ~D): " control)
                 (client-id client) (client-pid client) arguments))))
  nil)

(defun dump-display-state (display &optional (stream *log-stream*))
  "Write a readable snapshot of DISPLAY's clients, resources and globals.

This is the server-side state a crash report, a bug report or a debugging REPL
wants: the clients with their ids, peer credentials and security-context
metadata, each client's live resources with ids and versions, and the globals the
display currently offers.  Nothing is mutated.  Returns NIL."
  (format stream "display ~A (~A): ~D client~:P, ~D global~:P, ~D security context~:P~%"
          (display-name display)
          (display-socket-path display)
          (length (display-clients display))
          (length (display-globals display))
          (length (display-security-contexts display)))
  (dolist (client (display-clients display))
    (let ((context (client-security-context client)))
      (if context
          (format stream "  client ~D pid=~D uid=~D gid=~D resources=~D sandbox=~A~@[ app=~A~]~@[ instance=~A~]~%"
                  (client-id client) (client-pid client)
                  (client-uid client) (client-gid client)
                  (length (client-resources client))
                  (or (security-context-record-sandbox-engine context) "?")
                  (security-context-record-app-id context)
                  (security-context-record-instance-id context))
          (format stream "  client ~D pid=~D uid=~D gid=~D resources=~D~%"
                  (client-id client) (client-pid client)
                  (client-uid client) (client-gid client)
                  (length (client-resources client)))))
    (dolist (resource (reverse (client-resources client)))
      (unless (resource-destroyed-p resource)
        (format stream "    resource ~D ~A v~D~%"
                (resource-id resource)
                (interface-name (resource-interface resource))
                (resource-version resource)))))
  (dolist (global (display-globals display))
    (format stream "  global ~D ~A v~D~%"
            (global-name global)
            (global-interface global)
            (global-version global)))
  nil)
