;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Transport tests: a real AF_UNIX socket pair, real descriptors from
;;;; memfd_create, and the receiver's 28-descriptor window driven to its ceiling
;;;; and past it.  See docs/testing.md §3-4.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.io
  (:use #:cl #:rove)
  (:documentation "Integration tests for wayland.io over real sockets and descriptors."))

(eval-when (:compile-toplevel :load-toplevel :execute)
  #+sbcl (sb-ext:add-package-local-nickname :ffi :wayland.ffi :wayland.test.io)
  #+sbcl (sb-ext:add-package-local-nickname :io :wayland.io :wayland.test.io)
  #+sbcl (sb-ext:add-package-local-nickname :wire :wayland.wire :wayland.test.io)
)

(in-package #:wayland.test.io)

;;; ---------------------------------------------------------------------------
;;; Helpers
;;; ---------------------------------------------------------------------------

;; ENCODE calls WRITER with the buffer between the begin and end of the message
;; to fill the body; a NIL WRITER leaves the body empty.
(defun encode (object-id opcode &optional writer)
  (let ((buffer (wire:make-message-buffer)))
    (let ((start (wire:begin-message buffer object-id opcode)))
      (when writer (funcall writer buffer))
      (wire:end-message buffer start))
    buffer))

;; The copy holds only the octets written so far, so it compares directly with
;; what a socket delivers.
(defun buffer-contents (buffer)
  (wire:buffer-contents buffer))

;; NONBLOCKING defaults to true and is passed to socketpair(2) at creation.  Both
;; descriptors are closed on exit, and the bindings are IGNORABLE so a test may
;; use only one end.
(defmacro with-socket-pair ((writer reader &key (nonblocking t)) &body body)
  (let ((w (gensym "WRITER")) (r (gensym "READER")))
    `(multiple-value-bind (,w ,r) (ffi:make-socket-pair :nonblocking ,nonblocking)
       (let ((,writer ,w) (,reader ,r))
         (declare (ignorable ,writer ,reader))
         (unwind-protect (progn ,@body)
           (ffi:close-fd ,w)
           (ffi:close-fd ,r))))))

;; NAME is only the label visible in /proc/self/fd; the descriptor is closed on
;; exit, whatever BODY does.
(defmacro with-memfd ((var &optional (name "cl-wayland-test")) &body body)
  `(let ((,var (ffi:memfd-create ,name)))
     (unwind-protect (progn ,@body)
       (ffi:close-fd ,var))))

;; The caller owns the descriptors and closes them with CLOSE-DESCRIPTORS, which
;; matters when a test signals before it reaches its own cleanup.
(defun make-descriptors (count)
  (loop repeat count collect (ffi:memfd-create "cl-wayland-test")))

(defun close-descriptors (descriptors)
  (dolist (fd descriptors) (ffi:close-fd fd)))

;; FDS-MAX bounds how many descriptors one receive may collect; 28 is the window
;; this suite's input buffers are sized for.  Returns the four values of
;; WAYLAND.FFI:RECEIVE-WITH-ANCILLARY: octet count, descriptor list, TRUNCATED-P
;; and EOF-P.
(defun receive-all (reader octets &key (fds-max 28))
  (ffi:receive-with-ancillary reader octets 0 (length octets) :fds-max fds-max))

;;; ---------------------------------------------------------------------------
;;; Plain octets
;;; ---------------------------------------------------------------------------

(deftest flush-then-receive
  (with-socket-pair (writer reader)
    (let* ((buffer (encode 1 0 (lambda (b) (wire:put-string b "hello"))))
           (expected (buffer-contents buffer)))
      (ok (eql (length expected) (io:flush-buffer writer buffer)))
      (ok (zerop (wire:buffer-size buffer)) "a completed flush empties the buffer")
      (let ((target (make-array 64 :element-type '(unsigned-byte 8))))
        (multiple-value-bind (count fds truncated eof) (receive-all reader target)
          (ok (eql (length expected) count))
          (ok (equalp expected (subseq target 0 count)))
          (ok (null fds))
          (ok (not truncated))
          (ok (not eof)))))))

(deftest flush-of-an-empty-buffer-is-a-no-op
  (with-socket-pair (writer reader)
    (ok (zerop (io:flush-buffer writer (wire:make-message-buffer))))
    (let ((target (make-array 8 :element-type '(unsigned-byte 8))))
      (multiple-value-bind (count) (receive-all reader target)
        (ok (zerop count) "nothing was written, so nothing is readable")))))

(deftest receive-on-an-empty-socket-reports-would-block
  (with-socket-pair (writer reader)
    (let ((target (make-array 8 :element-type '(unsigned-byte 8))))
      (multiple-value-bind (count fds truncated eof) (receive-all reader target)
        (ok (zerop count))
        (ok (null fds))
        (ok (not truncated))
        (ok (not eof) "EAGAIN is not end of stream")))))

(deftest create-exclusive-file-refuses-an-existing-path
  (let* ((directory (format nil "/tmp/cl-wayland-test-~D-~D/"
                            (get-universal-time) (random 1000000)))
         (path (merge-pathnames "claim" directory)))
    (ensure-directories-exist path)
    (unwind-protect
         (progn
           (ok (ffi:create-exclusive-file (namestring path) "first" :mode #o444)
               "the first caller creates the file")
           (ok (not (ffi:create-exclusive-file (namestring path) "second" :mode #o444))
               "a second caller is refused without changing it")
           (ok (string= "first" (uiop:read-file-string path))
               "and the first caller's contents stand"))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest an-abstract-socket-binds-without-a-file
  (let* ((name (format nil "/tmp/cl-wayland-test-abstract-~D-~D"
                       (get-universal-time) (random 1000000)))
         (fd nil))
    (unwind-protect
         (progn
           (setf fd (ffi:listen-unix-socket name :abstract t :backlog 4))
           (ok (integerp fd) "binding an abstract name returns a descriptor")
           (ok (signals (ffi:listen-unix-socket name :abstract t :backlog 4)
                        'ffi:io-error)
               "a second bind of the same abstract name is refused")
           (ok (not (probe-file name))
               "no filesystem entry is made for an abstract socket"))
      (when fd (ffi:close-fd fd)))))

(deftest dup-fd-can-keep-a-descriptor-inheritable
  (multiple-value-bind (writer reader) (ffi:make-socket-pair)
    (let ((copy (ffi:dup-fd writer :cloexec nil)))
      (unwind-protect
           (progn
             (ok (integerp copy) "the duplicate exists")
             (ok (not (ffi:fd-cloexec-p copy))
                 "and has no close-on-exec flag for a child to inherit")
             (ok (ffi:fd-cloexec-p writer) "while the original keeps its flag"))
        (ffi:close-fd copy)
        (ffi:close-fd reader)
        (ffi:close-fd writer)))))

(deftest pump-dispatches-whole-messages
  (with-socket-pair (writer reader)
    (let ((input (io:make-input-buffer :capacity 256))
          (seen '()))
      (io:flush-buffer writer
                       (encode 1 0 (lambda (b) (wire:put-uint b 42))))
      (ok (eql 1 (io:pump reader input
                          (lambda (object-id opcode message)
                            (push (list object-id opcode
                                        (wire:read-uint message))
                                  seen)))))
      (ok (equal '((1 0 42)) seen))
      (ok (zerop (io:input-buffer-pending-octets input))))))

(deftest pump-keeps-a-partial-message
  (with-socket-pair (writer reader)
    (let* ((buffer (encode 1 0 (lambda (b) (wire:put-uint b 7))))
           (octets (buffer-contents buffer))
           (input (io:make-input-buffer :capacity 256))
           (seen '()))
      ;; Six octets of a twelve-octet message leave the header incomplete.
      (ok (eql 6 (ffi:send-with-ancillary writer octets 0 6 '())))
      (ok (zerop (io:pump reader input
                          (lambda (&rest arguments)
                            (declare (ignore arguments))
                            (push :dispatched seen)))))
      (ok (eql 6 (io:input-buffer-pending-octets input)))
      ;; The remaining six octets complete the message.
      (ok (eql 6 (ffi:send-with-ancillary writer octets 6 12 '())))
      (ok (eql 1 (io:pump reader input
                          (lambda (object-id opcode message)
                            (push (list object-id opcode
                                        (wire:read-uint message))
                                  seen)))))
      (ok (equal '((1 0 7)) seen))
      (ok (zerop (io:input-buffer-pending-octets input))))))

(deftest pump-can-stop-between-messages-and-resume
  ;; A dispatch budget stops the pump before the next whole message.  The message
  ;; stays in the input buffer, its descriptors included, and the next call drains
  ;; it without reading anything from the socket again.
  (with-socket-pair (writer reader)
    (let* ((buffer (wire:make-message-buffer))
           (input (io:make-input-buffer :capacity 512))
           (seen '())
           (stop nil)
           (handler (lambda (object-id opcode message)
                      (declare (ignore object-id opcode))
                      (push (wire:read-uint message) seen)
                      (setf stop t))))
      (let ((start (wire:begin-message buffer 1 0)))
        (wire:put-uint buffer 10)
        (wire:end-message buffer start))
      (let ((start (wire:begin-message buffer 1 0)))
        (wire:put-uint buffer 20)
        (wire:end-message buffer start))
      (io:flush-buffer writer buffer)
      (multiple-value-bind (dispatched stopped)
          (io:pump reader input handler
                   :stop-p (lambda () stop))
        (ok (= 1 dispatched) "only the first whole message is dispatched")
        (ok stopped "the pump reports that it stopped with work left")
        (ok (plusp (io:input-buffer-pending-octets input))
            "the second message stays buffered"))
      (multiple-value-bind (dispatched stopped)
          (io:pump reader input handler)
        (ok (= 1 dispatched) "the next call drains the buffered message")
        (ok (not stopped))
        (ok (equal '(10 20) (nreverse seen)))))))

(deftest pump-can-yield-before-reading-the-socket
  ;; The budget can already be spent by earlier sources in the cycle.  A pump
  ;; asked to stop before reading must leave the bytes in the kernel, not consume
  ;; them into a buffer it has no budget to dispatch.
  (with-socket-pair (writer reader)
    (let* ((buffer (wire:make-message-buffer))
           (input (io:make-input-buffer :capacity 256))
           (seen '())
           (handler (lambda (object-id opcode message)
                      (declare (ignore object-id opcode))
                      (push (wire:read-uint message) seen))))
      (let ((start (wire:begin-message buffer 1 0)))
        (wire:put-uint buffer 7)
        (wire:end-message buffer start))
      (io:flush-buffer writer buffer)
      (multiple-value-bind (dispatched stopped)
          (io:pump reader input handler :stop-p (lambda () t))
        (ok (zerop dispatched))
        (ok stopped "the pump says it yielded")
        (ok (zerop (io:input-buffer-pending-octets input))
            "nothing was read out of the socket"))
      (multiple-value-bind (dispatched stopped)
          (io:pump reader input handler)
        (ok (= 1 dispatched) "the next call reads and dispatches the message")
        (ok (not stopped))
        (ok (equal '(7) seen))))))

(deftest pump-dispatches-several-messages-in-order
  (with-socket-pair (writer reader)
    (let ((buffer (wire:make-message-buffer))
          (input (io:make-input-buffer :capacity 512))
          (seen '()))
      (let ((start (wire:begin-message buffer 1 0)))
        (wire:put-uint buffer 1)
        (wire:end-message buffer start))
      (let ((start (wire:begin-message buffer 2 3)))
        (wire:put-uint buffer 2)
        (wire:end-message buffer start))
      (io:flush-buffer writer buffer)
      (ok (eql 2 (io:pump reader input
                          (lambda (object-id opcode message)
                            (push (list object-id opcode
                                        (wire:read-uint message))
                                  seen)))))
      (ok (equal '((1 0 1) (2 3 2)) (nreverse seen))))))

(deftest large-buffer-pages-through-partial-writes
  ;; Five 60 KB messages are more than an AF_UNIX socket buffer accepts at once,
  ;; so flush-buffer writes a prefix, trims the buffer and must be called again --
  ;; interleaved with pumping, or the writer would spin on EAGAIN forever.
  (with-socket-pair (writer reader)
    (let ((input (io:make-input-buffer :capacity 131072))
          (buffer (wire:make-message-buffer))
          (payload (make-array 60000 :element-type '(unsigned-byte 8)
                                     :initial-element 7))
          (received 0)
          (iterations 0))
      (dotimes (i 5)
        (let ((start (wire:begin-message buffer 1 0)))
          (wire:put-array buffer payload)
          (wire:end-message buffer start)))
      (let ((total (wire:buffer-size buffer)))
        (ok (eql (+ (* 5 60012)) total))
        (loop
          (incf iterations)
          (when (> iterations 100)
            (error "flush/pump loop did not converge"))
          (let ((written (io:flush-buffer writer buffer)))
            (io:pump reader input
                     (lambda (object-id opcode message)
                       (declare (ignore object-id opcode))
                       (incf received)
                       (ok (eql 60000 (length (wire:read-array message))))))
            (when (and (zerop written) (zerop (wire:buffer-size buffer)))
              (return))))
        (ok (eql 5 received) "every message survived the split")
        (ok (> iterations 1) "the socket buffer forced a partial write")))))

(deftest pump-reports-end-of-stream
  (with-socket-pair (writer reader)
    (let ((input (io:make-input-buffer :capacity 256)))
      (ffi:close-fd writer)
      (ok (signals (io:pump reader input (lambda (&rest arguments)
                                (declare (ignore arguments)))) 'ffi:connection-closed)))))

;;; ---------------------------------------------------------------------------
;;; Descriptors
;;; ---------------------------------------------------------------------------

(deftest one-descriptor-roundtrip
  (with-socket-pair (writer reader)
    (with-memfd (fd)
      (let ((buffer (encode 1 0 (lambda (b) (wire:put-fd b fd))))
            (received '())
            (input (io:make-input-buffer :capacity 256)))
        (ok (eql (wire:buffer-size buffer) (io:flush-buffer writer buffer)))
        (ok (null (wire:buffer-fds buffer)) "the queue is consumed by the write")
        (ok (eql 1 (io:pump reader input
                            (lambda (object-id opcode message)
                              (declare (ignore object-id opcode))
                              (push (wire:read-fd message) received)))))
        (ok (eql 1 (length received)))
        (unwind-protect
             (let ((new (first received)))
               (ok (ffi:fd-open-p new))
               (ok (ffi:fd-cloexec-p new) "MSG_CMSG_CLOEXEC must be honoured")
               (ok (/= fd new) "the receiver holds a duplicate, not the sender's fd"))
          (close-descriptors received))))))

(deftest twenty-eight-descriptors-in-one-message
  (with-socket-pair (writer reader)
    (let ((originals (make-descriptors 28))
          (received '())
          (input (io:make-input-buffer :capacity 512)))
      (unwind-protect
           (progn
             (let ((buffer (wire:make-message-buffer)))
               (let ((start (wire:begin-message buffer 1 0)))
                 (dolist (fd originals) (wire:put-fd buffer fd))
                 (wire:end-message buffer start))
               (ok (eql 8 (wire:buffer-size buffer))
                   "descriptors do not appear in the stream at all")
               (ok (eql 28 (wire:buffer-fd-count buffer)))
               (io:flush-buffer writer buffer))
             (ok (eql 1 (io:pump reader input
                                 (lambda (object-id opcode message)
                                   (declare (ignore object-id opcode))
                                   (dotimes (i 28)
                                     (push (wire:read-fd message) received))))))
             (ok (eql 28 (length received)))
             (ok (every #'ffi:fd-open-p received))
             (ok (every #'ffi:fd-cloexec-p received)))
        (close-descriptors originals)
        (close-descriptors received)))))

(deftest descriptors-flush-in-batches-at-the-ceiling
  ;; PUT-FD refuses a twenty-ninth descriptor in one buffer, so the sender
  ;; flushes twice: 28 then 1.  The receiver sees the same order.
  (with-socket-pair (writer reader)
    (let ((originals (make-descriptors 29))
          (received '())
          (input (io:make-input-buffer :capacity 1024)))
      (unwind-protect
           (progn
             (flet ((send-batch (descriptors)
                      (let ((buffer (wire:make-message-buffer)))
                        (let ((start (wire:begin-message buffer 1 0)))
                          (wire:put-uint buffer (length descriptors))
                          (dolist (fd descriptors)
                            (wire:put-fd buffer fd))
                          (wire:end-message buffer start))
                        (io:flush-buffer writer buffer))))
               (send-batch (subseq originals 0 28))
               (send-batch (subseq originals 28)))
             ;; Each message announces its own descriptor count, so the handler
             ;; knows how many to claim from the input buffer.
             (io:pump reader input
                      (lambda (object-id opcode message)
                        (declare (ignore object-id opcode))
                        (dotimes (i (wire:read-uint message))
                          (push (wire:read-fd message) received))))
             (ok (eql 29 (length received)))
             (ok (eql 29 (length (remove-duplicates received))))
             (ok (every #'ffi:fd-open-p received)))
        (close-descriptors originals)
        (close-descriptors received)))))

(defun open-fd-count ()
  (length (uiop:directory-files #p"/proc/self/fd/")))

(deftest surplus-descriptors-are-refused-and-closed
  ;; A message that declares no descriptor still arrived with one.  Keeping it
  ;; queued would hand it to a later message that never asked for it, and
  ;; dropping it would leak it; the transport closes it and refuses the stream.
  (with-socket-pair (writer reader)
    (with-memfd (fd)
      (let ((buffer (encode 1 0 (lambda (b) (wire:put-uint b 42))))
            (input (io:make-input-buffer :capacity 256))
            (before (open-fd-count)))
        (ffi:send-with-ancillary writer
                                 (wire:buffer-octets buffer)
                                 0 (wire:buffer-size buffer)
                                 (list fd))
        (let ((condition
                (handler-case
                    (progn (io:pump reader input (lambda (&rest arguments)
                                                   (declare (ignore arguments))))
                           nil)
                  (io:surplus-descriptors (condition) condition))))
          (ok condition "the unclaimed descriptor is a protocol error")
          (ok (eql 1 (io:surplus-descriptors-count condition)))
          (ok (null (io:input-buffer-pending-fds input))
              "the descriptor was closed, not left queued"))
        (ok (= before (open-fd-count))
            "the receiver's duplicate is closed; only the sender's original remains")
        (ok (ffi:fd-open-p fd) "the sender's descriptor is still its own")))))

(deftest a-descriptor-for-the-next-message-is-not-surplus
  ;; Descriptors travel with the first octets of a write, and one write can carry
  ;; several messages.  A descriptor consumed by the later message is not surplus
  ;; while the earlier message is being dispatched.
  (with-socket-pair (writer reader)
    (with-memfd (fd)
      (let ((buffer (wire:make-message-buffer)))
        (let ((start (wire:begin-message buffer 1 0)))
          (wire:put-uint buffer 1)
          (wire:end-message buffer start))
        (let ((start (wire:begin-message buffer 2 3)))
          (wire:put-fd buffer fd)
          (wire:end-message buffer start))
        (io:flush-buffer writer buffer))
      (let ((input (io:make-input-buffer :capacity 256))
            (received '())
            (claimed nil))
        (ok (eql 2 (io:pump reader input
                            (lambda (object-id opcode message)
                              (if (= object-id 2)
                                  (progn
                                    (setf claimed t)
                                    (push (wire:read-fd message) received))
                                  (progn
                                    (ok (= 1 (wire:read-uint message)))
                                    (ok (not claimed)
                                        "the first message consumed no descriptor")))))))
        (ok (eql 1 (length received)))
        (close-descriptors received)))))

(deftest truncated-descriptors-are-refused
  ;; A control message carrying 29 descriptors is legal, but the receiver made
  ;; room for only 28.  A descriptor dropped without notice would leak where no
  ;; later check could find it, so truncation must be a hard error.
  (with-socket-pair (writer reader)
    (let ((originals (make-descriptors 29))
          (input (io:make-input-buffer :capacity 256)))
      (unwind-protect
           (let ((buffer (wire:make-message-buffer)))
             (let ((start (wire:begin-message buffer 1 0)))
               (dotimes (i 29) (wire:put-uint buffer 0))
               (wire:end-message buffer start))
             (ffi:send-with-ancillary writer
                                      (wire:buffer-octets buffer)
                                      0
                                      (wire:buffer-size buffer)
                                      originals)
             (ok (signals (io:pump reader input (lambda (&rest arguments)
                                       (declare (ignore arguments)))) 'io:truncated-descriptors)))
        (close-descriptors originals)))))

(deftest closed-descriptors-are-not-open
  (with-memfd (fd)
    (ok (ffi:fd-open-p fd))
    (ok (ffi:fd-cloexec-p fd))
    (ffi:close-fd fd)
    (ok (not (ffi:fd-open-p fd)))))
