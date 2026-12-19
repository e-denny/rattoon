;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Crash reports: what a session leaves on disk when its loop signals.
;;;;
;;;; A compositor that ends with an unhandled condition or a stalled loop would
;;;; otherwise leave only a line on the terminal it was started from.  The report
;;;; is a small text file beside the state file, with the time, the reason, the
;;;; condition, a backtrace when the implementation can take one, and the
;;;; framework's state dump.  Writing it is best effort: a crash path must not
;;;; fail because the state directory is unwritable.

(in-package #:cl-user)

(in-package #:rattoon)

(defparameter *crash-report-directory* nil
  "Directory crash reports are written to, or NIL for DEFAULT-CRASH-DIRECTORY.

A test binds this to a private directory rather than writing into a person's
state directory.")

(defvar *crash-report-counter* 0
  "Makes two reports written in one second by one process distinct.")

(defun default-crash-directory (&key (state-home (uiop:getenv "XDG_STATE_HOME")))
  "The directory crash reports go in when none is named.

STATE-HOME defaults to $XDG_STATE_HOME and falls back to ~/.local/state, as the
XDG base directory specification says.  Returns a pathname."
  (merge-pathnames
   "rattoon/crashes/"
   (uiop:ensure-directory-pathname
    (or (and state-home (plusp (length state-home)) state-home)
        (merge-pathnames ".local/state/" (user-homedir-pathname))))))

(defun capture-backtrace (&key (count 30))
  "Return the current Lisp backtrace as a string, or NIL when unavailable.

SBCL can print the live stack while it is still there, so a caller captures
this from a HANDLER-BIND before the stack unwinds.  Other implementations get
NIL; the condition and state dump are still in the report."
  #+sbcl
  (with-output-to-string (stream)
    (let ((*print-right-margin* 120))
      (sb-debug:print-backtrace :stream stream :count count)))
  #-sbcl
  (declare (ignore count))
  #-sbcl
  nil)

(defun crash-timestamp ()
  "The current local time as an ISO-like date and time string."
  (multiple-value-bind (second minute hour day month year)
      (decode-universal-time (get-universal-time))
    (format nil "~4,'0D-~2,'0D-~2,'0D ~2,'0D:~2,'0D:~2,'0D"
            year month day hour minute second)))

(defun write-crash-report (compositor condition
                           &key reason backtrace
                             (directory (or *crash-report-directory*
                                            (default-crash-directory))))
  "Write a crash report for COMPOSITOR and CONDITION into DIRECTORY; return its path.

COMPOSITOR may be NIL when the crash happened before one existed or while its
state cannot safely be walked (a stalled loop writes a report without a state
dump).  CONDITION is a condition or a string; REASON is a short phrase naming
the failure; BACKTRACE is the string CAPTURE-BACKTRACE took while the stack was
live.  The file is created with mode 0600 inside a 0700 directory, and a write
failure is logged and answered with NIL rather than masking the original
failure.  Returns the new pathname, or NIL when no report could be written."
  (handler-case
      (let* ((directory (uiop:ensure-directory-pathname directory))
             (name (format nil "crash-~D-~D-~D.txt"
                           (get-universal-time) (ffi:process-id)
                           (incf *crash-report-counter*)))
             (path (merge-pathnames name directory)))
        (ensure-directories-exist path)
        (ignore-errors
         (ffi:chmod-path (string-right-trim "/" (namestring directory)) #o700))
        (with-open-file (stream path :direction :output
                                     :if-exists :supersede
                                     :if-does-not-exist :create
                                     :element-type 'character)
          (format stream "rattoon crash report~%time: ~A~%reason: ~A~%condition: ~A~%"
                  (crash-timestamp)
                  (or reason "unhandled error")
                  condition)
          (when backtrace
            (format stream "~%backtrace:~%~A~%" backtrace))
          (when compositor
            (format stream "~%state:~%")
            (cf:dump-state compositor stream))
          (finish-output stream))
        (ignore-errors (ffi:chmod-path (namestring path) #o600))
        (srv:log-message :error "rattoon: crash report written to ~A" path)
        path)
    (error (write-error)
      (srv:log-message :warn "rattoon: crash report could not be written: ~A"
                       write-error)
      nil)))
