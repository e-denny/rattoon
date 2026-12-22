;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; wl_touch: the seat's per-point state machine, the framework's synthetic
;;;; injection and hit testing, and libinput's touch decode path.
;;;;
;;;; There is no touch hardware on this machine, so the wire tests drive the
;;;; protocol with a direct seat injector and the framework tests drive the same
;;;; seam through CF:INJECT-TOUCH-*; the last test constructs the raw events a
;;;; libinput device would produce.  A real device remains a later hardware walk.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.touch
  (:use #:cl #:rove)
  (:import-from #:wayland.test.server
                #:with-display
                #:run-server
                #:raw-connect
                #:send-message
                #:send-bind
                #:send-get-registry
                #:read-events
                #:error-reply
                #:make-client-pool
                #:send-create-pool
                #:send-create-buffer
                #:attach-buffer)
  (:documentation
   "Tests for wl_touch on the server, framework and libinput layers."))

(eval-when (:compile-toplevel :load-toplevel :execute)
  #+sbcl (sb-ext:add-package-local-nickname :srv :wayland.server :wayland.test.touch)
  #+sbcl (sb-ext:add-package-local-nickname :cf :cf :wayland.test.touch)
  #+sbcl (sb-ext:add-package-local-nickname :li :cf.backend.libinput :wayland.test.touch)
  #+sbcl (sb-ext:add-package-local-nickname :wire :wayland.wire :wayland.test.touch)
  #+sbcl (sb-ext:add-package-local-nickname :ffi :wayland.ffi :wayland.test.touch)
  #+sbcl (sb-ext:add-package-local-nickname :object :wayland.object :wayland.test.touch)
)

(in-package #:wayland.test.touch)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  "Create a private runtime directory for a compositor fixture."
  (let ((path (format nil "/tmp/cl-wayland-touch-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-touch-display ((display) &body body)
  "Run BODY on a bare display offering wl_compositor and a touch-capable wl_seat."
  `(with-display (,display)
     (srv:add-global ,display
                     :interface "wl_compositor"
                     :version 1
                     :resource-class 'srv:compositor)
     (let ((seat (srv:make-seat ,display :name "seat0"
                                        :capabilities srv:+wl-seat-capability-touch+)))
       (srv:add-seat-global ,display seat)
       (locally ,@body))))

(defmacro with-touch-compositor ((compositor &key (width 64) (height 64)) &body body)
  "Run BODY with COMPOSITOR bound to a headless compositor on a private socket."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let ((,compositor (cf:make-compositor :target t
                                :width ,width :height ,height
                                :display-name "touch-test-0"
                                :runtime-dir ,directory)))
              (unwind-protect (locally ,@body)
                (srv:close-display (cf:compositor-display ,compositor))))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defun global-named (display interface)
  "Return the global DISPLAY advertises for INTERFACE, or NIL."
  (find interface (srv:display-globals display)
        :key #'srv:global-interface :test #'string=))

(defun object-in-client (client id)
  "The server resource ID on CLIENT, or NIL."
  (object:object-table-ref (srv:client-objects client) id))

(defun bind-touch-client (display socket &key (seat-id 4) (touch-id 5) (surface-id 6))
  "Bind wl_compositor and wl_seat, create SURFACE-ID and a touch object; return events.

The client-side ids are fixed: registry 2, compositor 30, seat 4, surface 6 and
touch 5 unless overridden.  The seat is bound at version 5 so a frame event is
available.  Returns the initial seat events (name and capabilities) after the
registry and bind batch has been drained."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)
  (send-bind socket 2 (srv:global-name (global-named display "wl_compositor"))
             "wl_compositor" 1 30)
  (send-bind socket 2 (srv:global-name (global-named display "wl_seat"))
             "wl_seat" 5 seat-id)
  (send-message socket 30 0 (lambda (buffer) (wire:put-new-id buffer surface-id)))
  (send-message socket seat-id 2 (lambda (buffer) (wire:put-new-id buffer touch-id)))
  (run-server display)
  (read-events socket))

(defun events-on (events object-id)
  "The events in EVENTS whose target is OBJECT-ID."
  (remove-if-not (lambda (event) (= object-id (first event))) events))

(defun event-opcodes (events object-id)
  "The opcodes of the events in EVENTS whose target is OBJECT-ID."
  (mapcar #'second (events-on events object-id)))

(defun seat-touch-count (seat)
  "How many active touch points SEAT holds."
  (length (srv:seat-touch-points seat)))

;;; ---------------------------------------------------------------------------
;;; The server state machine
;;; ---------------------------------------------------------------------------

(deftest a-touch-capable-seat-answers-get-touch-and-advertises-the-bit
  (with-touch-display (display)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (let* ((events (bind-touch-client display socket))
                  (capabilities (find 0 (events-on events 4) :key #'second))
                  (client (first (srv:display-clients display))))
             (ok capabilities "the seat sent capabilities")
             (ok (= srv:+wl-seat-capability-touch+
                    (wire:read-uint (third capabilities)))
                 "the touch capability bit is advertised")
             (ok (typep (object-in-client client 5) 'srv:touch)
                 "get_touch created a wl_touch resource")
             (ok (eq (srv:global-data (global-named display "wl_seat"))
                     (srv:touch-seat (object-in-client client 5)))
                 "the touch object belongs to the seat"))
        (ffi:close-fd socket)))))

(deftest a-seat-without-touch-refuses-get-touch
  (with-touch-display (display)
    (srv:set-seat-capabilities (srv:global-data (global-named display "wl_seat")) 0)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (send-get-registry socket 2)
             (run-server display)
             (read-events socket)
             (send-bind socket 2 (srv:global-name (global-named display "wl_seat"))
                        "wl_seat" 5 4)
             (run-server display)
             (read-events socket)
             (send-message socket 4 2 (lambda (buffer) (wire:put-new-id buffer 5)))
             (run-server display)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (declare (ignore object-id))
               (ok (= srv:+wl-seat-error-missing-capability+ code))
               (ok (search "touch capability" message))))
        (ffi:close-fd socket)))))

(deftest touch-down-motion-up-and-frame-reach-the-touch-object
  (with-touch-display (display)
    (let* ((socket (raw-connect display))
           (seat (srv:global-data (global-named display "wl_seat"))))
      (unwind-protect
           (progn
             (bind-touch-client display socket)
             (let* ((client (first (srv:display-clients display)))
                    (surface (object-in-client client 6)))
               (let ((serial (srv:send-touch-down seat surface 7 10 20 :time 100)))
                 (ok (and (integerp serial) (plusp serial)) "down returns a serial")
                 (ok (= 1 (seat-touch-count seat)) "the point is active")
                 (let ((point (srv:seat-touch-point seat 7)))
                   (ok (eq surface (srv:touch-point-surface point)))
                   (ok (= 10 (srv:touch-point-x point)))
                   (ok (= 20 (srv:touch-point-y point)))))
               (ok (null (srv:send-touch-down seat surface 7 1 1))
                   "an active id cannot be started again")
               (srv:send-touch-motion seat 7 30 40 :time 110)
               (let ((up-serial (srv:send-touch-up seat 7 :time 120)))
                 (ok (and (integerp up-serial) (plusp up-serial)))
                 (ok (= 0 (seat-touch-count seat)) "up released the point"))
               (ok (= 1 (srv:send-touch-frame seat)) "one touch object owes a frame")
               (ok (= 0 (srv:send-touch-frame seat)) "a second frame sends nothing")
               (run-server display)
               (let ((events (events-on (read-events socket) 5)))
                 (ok (equal '(0 2 1 3) (mapcar #'second events))
                     "down, motion, up, frame in order")
                 (let ((reader (third (first events))))
                   (ok (integerp (wire:read-uint reader)) "down serial")
                   (ok (= 100 (wire:read-uint reader)) "down time")
                   (ok (= 6 (wire:read-uint reader)) "down names the surface")
                   (ok (= 7 (wire:read-int reader)) "down names the point id")
                   (ok (= 10 (wire:read-fixed reader)) "surface-local x")
                   (ok (= 20 (wire:read-fixed reader)) "surface-local y"))
                 (let ((reader (third (second events))))
                   (ok (= 110 (wire:read-uint reader)) "motion time")
                   (ok (= 7 (wire:read-int reader)) "motion id")
                   (ok (= 30 (wire:read-fixed reader)) "motion x")
                   (ok (= 40 (wire:read-fixed reader)) "motion y"))
                 (ok (integerp (wire:read-uint (third (third events))))
                     "up carries a serial"))))
        (ffi:close-fd socket)))))

(deftest touch-cancel-and-surface-destruction-clear-the-points
  (with-touch-display (display)
    (let* ((socket (raw-connect display))
           (seat (srv:global-data (global-named display "wl_seat"))))
      (unwind-protect
           (progn
             (bind-touch-client display socket)
             (let* ((client (first (srv:display-clients display)))
                    (surface (object-in-client client 6)))
               (srv:send-touch-down seat surface 1 1 2 :time 10)
               (ok (= 1 (srv:send-touch-cancel seat)) "cancel reaches the touch object")
               (ok (= 0 (seat-touch-count seat)) "cancel forgets the points")
               (ok (= 0 (srv:send-touch-frame seat)) "cancel clears the frame flag")
               (run-server display)
               (ok (find 4 (event-opcodes (read-events socket) 5))
                   "wl_touch.cancel is opcode 4")
               ;; A fresh sequence on the same surface, ended by destroying the
               ;; surface: the client hears cancel and no point remains.
               (srv:send-touch-down seat surface 2 3 4 :time 20)
               (run-server display)
               (read-events socket)
               ;; Destroy the surface itself: wl_surface.destroy is opcode 0 on id 6.
               (send-message socket 6 0 nil)
               (run-server display)
               (ok (= 0 (seat-touch-count seat))
                   "surface destruction forgets every point it grabbed")
               (ok (find 4 (event-opcodes (read-events socket) 5))
                   "the client is told the sequence was cancelled")))
        (ffi:close-fd socket)))))

(deftest a-touch-object-created-mid-sequence-does-not-hear-that-point
  (with-touch-display (display)
    (let* ((socket (raw-connect display))
           (seat (srv:global-data (global-named display "wl_seat"))))
      (unwind-protect
           (progn
             (bind-touch-client display socket)
             (let* ((client (first (srv:display-clients display)))
                    (surface (object-in-client client 6)))
               (srv:send-touch-down seat surface 1 3 4 :time 10)
               (run-server display)
               (read-events socket)             ; the down on the first object
               ;; The client asks for a second wl_touch after the point began.
               (send-message socket 4 2 (lambda (buffer) (wire:put-new-id buffer 8)))
               (run-server display)
               (srv:send-touch-motion seat 1 5 6 :time 11)
               (srv:send-touch-up seat 1 :time 12)
               (srv:send-touch-frame seat)
               (run-server display)
               (let ((events (read-events socket)))
                 (ok (equal '(2 1 3) (event-opcodes events 5))
                     "the first touch object hears the rest of the sequence")
                 (ok (null (events-on events 8))
                     "a touch object created after down does not hear that point"))))
        (ffi:close-fd socket)))))

(deftest each-client-and-point-keeps-its-own-implicit-grab
  (with-touch-display (display)
    (let ((socket-a (raw-connect display))
          (socket-b (raw-connect display))
          (seat (srv:global-data (global-named display "wl_seat"))))
      (unwind-protect
           (progn
             (bind-touch-client display socket-a)
             (bind-touch-client display socket-b)
             (let* ((clients (srv:display-clients display))
                    (client-a (first clients))
                    (client-b (second clients))
                    (surface-a (object-in-client client-a 6))
                    (surface-b (object-in-client client-b 6)))
               (ok (not (eq surface-a surface-b)))
               (srv:send-touch-down seat surface-a 1 5 6 :time 10)
               (srv:send-touch-down seat surface-b 2 7 8 :time 11)
               (srv:send-touch-frame seat)
               (run-server display)
               (ok (equal '(0 3) (event-opcodes (read-events socket-a) 5))
                   "client A heard its down and one frame")
               (ok (equal '(0 3) (event-opcodes (read-events socket-b) 5))
                   "client B heard its own down and one frame")
               (ok (= 1 (srv:send-touch-motion seat 1 50 60 :time 12))
                   "motion reaches only the grabbed client")
               (ok (integerp (srv:send-touch-up seat 1 :time 13))
                   "up returns a serial for point 1")
               (ok (= 0 (srv:send-touch-motion seat 1 1 1))
                   "an ended point has no motion")
               (ok (= 1 (seat-touch-count seat)) "point 2 is still active")
               (srv:send-touch-frame seat)
               (run-server display)
               (ok (equal '(2 1 3) (event-opcodes (read-events socket-a) 5))
                   "client A heard motion, up, frame")
               (ok (null (events-on (read-events socket-b :timeout 0.05) 5))
                   "client B heard nothing about client A's point")
               (ok (= 1 (srv:send-touch-cancel seat)))
               (ok (= 0 (seat-touch-count seat)))
               (run-server display)
               (ok (find 4 (event-opcodes (read-events socket-b) 5))
                   "client B heard the cancel")))
        (ffi:close-fd socket-a)
        (ffi:close-fd socket-b)))))

;;; ---------------------------------------------------------------------------
;;; The framework seam
;;; ---------------------------------------------------------------------------

(defun map-touch-surface (display socket &key (surface-id 31) (shm-id 33))
  "Bind shm and compositor, create SURFACE-ID with an 8x4 buffer and map it.

The surface has no shell role, so the framework places it at the output origin
with its buffer as its hit area.  Returns the server surface resource."
  (send-get-registry socket 2)
  (run-server display)
  (read-events socket)
  (send-bind socket 2 (srv:global-name (global-named display "wl_shm"))
             "wl_shm" 1 shm-id)
  (send-bind socket 2 (srv:global-name (global-named display "wl_compositor"))
             "wl_compositor" 1 30)
  (send-bind socket 2 (srv:global-name (global-named display "wl_seat"))
             "wl_seat" 5 34)
  (send-message socket 30 0 (lambda (buffer) (wire:put-new-id buffer surface-id)))
  (send-message socket 34 2 (lambda (buffer) (wire:put-new-id buffer 35)))
  (run-server display)
  (read-events socket)
  (multiple-value-bind (fd size) (make-client-pool 8 4 #xFF00FF00)
    (unwind-protect
         (progn
           (send-create-pool socket 20 fd size :shm-id shm-id)
           (run-server display)
           (send-create-buffer socket 20 21 0 8 4 32 srv:+wl-shm-format-argb8888+)
           (run-server display))
      (ffi:close-fd fd)))
  (attach-buffer socket 21 surface-id)
  (send-message socket surface-id 6 nil)        ; wl_surface.commit
  (run-server display)
  (object-in-client (first (srv:display-clients display)) surface-id))

(deftest headless-touch-injection-hit-tests-and-keeps-the-grab
  (with-touch-compositor (compositor)
    (let* ((display (cf:compositor-display compositor))
           (socket (raw-connect display))
           (seat (cf:compositor-seat compositor)))
      (unwind-protect
           (progn
             (let ((surface (map-touch-surface display socket)))
               (ok (srv:surface-mapped-p surface))
               (ok (find srv:+wl-seat-capability-touch+
                         (list (logand (srv:seat-capabilities seat)
                                       srv:+wl-seat-capability-touch+)))
                   "the headless seat advertises touch")
               (let ((serial (cf:inject-touch-down compositor 3 2 1 :time 100)))
                 (ok (integerp serial) "a touch down inside the surface is accepted")
                 (ok (null (srv:seat-pointer-focus seat))
                     "touch does not move or set pointer focus"))
               ;; Move beyond the 8x4 surface: the point still belongs to it and
               ;; the coordinates are surface-local, not a new hit test.
               (ok (= 1 (cf:inject-touch-motion compositor 3 12 5 :time 110)))
               (ok (integerp (cf:inject-touch-up compositor 3 :time 120)))
               (ok (= 1 (cf:inject-touch-frame compositor)))
               (ok (null (cf:inject-touch-down compositor 4 40 40))
                   "a touch on empty output has no target")
               (run-server display)
               (let ((events (events-on (read-events socket) 35)))
                 (ok (equal '(0 2 1 3) (mapcar #'second events))
                     "down, motion, up, frame")
                 (let ((reader (third (first events))))
                   (ok (integerp (wire:read-uint reader)) "serial")
                   (ok (= 100 (wire:read-uint reader)) "time")
                   (ok (= 31 (wire:read-uint reader)) "the touched surface")
                   (ok (= 3 (wire:read-int reader)) "the point id")
                   (ok (= 2 (wire:read-fixed reader)) "surface-local x")
                   (ok (= 1 (wire:read-fixed reader)) "surface-local y"))
                 (let ((reader (third (second events))))
                   (ok (= 110 (wire:read-uint reader)))
                   (ok (= 3 (wire:read-int reader)))
                   (ok (= 12 (wire:read-fixed reader))
                       "motion stays in the grabbed surface's coordinates")
                   (ok (= 5 (wire:read-fixed reader))))))
        (ffi:close-fd socket))))))

;;; ---------------------------------------------------------------------------
;;; libinput touch decode
;;; ---------------------------------------------------------------------------

(deftest libinput-touch-events-reach-the-sink-with-their-seat-slot
  (let* ((events '())
         (driver (li:make-input-driver
                  :width 800 :height 600
                  :sink (lambda (kind payload) (push (cons kind payload) events)))))
    (unwind-protect
         (progn
           (li:apply-raw-event
            driver
            (li:make-raw-event :kind :touch-down :time 10 :touch-id 4
                               :absolute-x 100d0 :absolute-y 200d0))
           (li:apply-raw-event
            driver
            (li:make-raw-event :kind :touch-motion :time 20 :touch-id 4
                               :absolute-x 120d0 :absolute-y 220d0))
           (li:apply-raw-event
            driver
            (li:make-raw-event :kind :touch-up :time 30 :touch-id 4))
           (li:apply-raw-event
            driver
            (li:make-raw-event :kind :touch-frame :time 30))
           (li:apply-raw-event
            driver
            (li:make-raw-event :kind :touch-cancel :time 40 :touch-id 5))
           (ok (= 5 (li:input-driver-touch-count driver)))
           (ok (equal '(:touch-down :touch-motion :touch-up :touch-frame :touch-cancel)
                      (mapcar #'car (reverse events))))
           (let ((down (cdr (first (reverse events))))
                 (motion (cdr (second (reverse events))))
                 (cancel (cdr (car (last (reverse events))))))
             (ok (= 10 (getf down :time)))
             (ok (= 4 (getf down :id)) "the point id is libinput's seat slot")
             (ok (= 100d0 (getf down :x)))
             (ok (= 200d0 (getf down :y)))
             (ok (= 120d0 (getf motion :x)))
             (ok (= 5 (getf cancel :id)))))
      (li:close-input driver))))

(deftest libinput-touch-cffi-symbols-resolve
  (dolist (name '("libinput_event_get_touch_event"
                  "libinput_event_touch_get_time"
                  "libinput_event_touch_get_slot"
                  "libinput_event_touch_get_seat_slot"
                  "libinput_event_touch_get_x_transformed"
                  "libinput_event_touch_get_y_transformed"))
    (ok (cffi:foreign-symbol-pointer name) name)))
