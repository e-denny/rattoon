;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; rattoon's model: layout arithmetic, workspaces, and where a window lands.
;;;;
;;;; The geometry is checked on numbers, because a wrong ratio or a missing gap is
;;;; arithmetic and not a picture.  Placement is checked on a headless compositor
;;;; with faked toplevels: the scene node's position is the compositor's answer, and
;;;; a recording toplevel is the client's view of the configure it was sent.  The
;;;; case of two clients -- typing in one window while another is visible -- needs
;;;; real clients and belongs to a gate.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.rattoon
  (:use #:cl #:rove)
  (:import-from #:wayland.protocol #:resolve-interface)
  (:documentation "Tests for rattoon: layouts, workspaces and placement.")
  (:local-nicknames
   (:srv :wayland.server)
   (:cf :cf)
   (:input :cf.input)
   (:scene :cf.scene)
   (:text :cf.text)
   (:xdg :xdg-shell)
   (:ffi :wayland.ffi)))

(in-package #:wayland.test.rattoon)

(defun layout-area-of (thing)
  "The layout rectangle of THING: an output's area or a workspace's area."
  (if (typep thing 'rattoon:workspace)
      (rattoon:workspace-area thing)
      (rattoon:output-layout-area thing)))

(defun layout-x (thing) (first (layout-area-of thing)))
(defun layout-y (thing) (second (layout-area-of thing)))
(defun layout-width (thing) (third (layout-area-of thing)))
(defun layout-height (thing) (fourth (layout-area-of thing)))

(defun set-workspaces-type (output type)
  "Give every workspace of OUTPUT TYPE."
  (dolist (workspace (coerce (rattoon:output-workspaces output) 'list))
    (setf (rattoon:workspace-type workspace) type))
  output)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  (let ((path (format nil "/tmp/cl-wayland-rattoon-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (wayland.ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-rattoon ((compositor &key (width 1000) (height 600)
                                      (workspace-count 3))
                        &body body)
  "A headless rattoon session on a private socket, with a quiet server.

No configuration file is read.  COMPOSITOR is bound to the session's compositor, which is
what BODY exercises; stopping the session and removing the directory are the
macro's business.  WIDTH and HEIGHT are the output's size and WORKSPACE-COUNT the
workspaces the output starts with; each workspace's type and persistence are per
workspace.  Shaped text is off for the whole body, so a title is drawn in the 5x7
bitmap font and a pixel assertion does not depend on the fonts installed on the
machine running the tests; the shaped path has its own tests."
  (let ((directory (gensym "DIRECTORY"))
        (session (gensym "SESSION")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn)
           (text:*pango-enabled* nil))
       (unwind-protect
            (let* ((,session (rattoon:start
                              :mode :headless
                              :width ,width :height ,height
                              :workspace-count ,workspace-count
                              :display-name "rattoon-test-0"
                              :runtime-dir ,directory
                              :config-path nil))
                   (,compositor (rattoon:session-compositor ,session)))
              (unwind-protect (locally ,@body)
                (rattoon:stop ,session)))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defclass recording-toplevel (srv:xdg-toplevel)
  ((configures :initform nil :accessor recording-toplevel-configures)
   (closed :initform nil :accessor recording-toplevel-closed))
  (:documentation "An xdg_toplevel that keeps its configures, newest first, and its close."))

(defclass recording-shell (srv:xdg-surface)
  ((configures :initform nil :accessor recording-shell-configures))
  (:documentation "An xdg_surface that keeps the serials it was configured with."))

(defmethod xdg:xdg-toplevel.configure ((toplevel recording-toplevel)
                                       width height states)
  (push (list width height states) (recording-toplevel-configures toplevel)))

(defmethod xdg:xdg-toplevel.close ((toplevel recording-toplevel))
  "Record the close request instead of writing to a socket no client is reading."
  (setf (recording-toplevel-closed toplevel) t))

(defmethod xdg:xdg-surface.configure ((shell recording-shell) serial)
  (push serial (recording-shell-configures shell)))

(defmethod xdg:xdg-toplevel.wm-capabilities ((toplevel recording-toplevel) capabilities)
  (declare (ignore toplevel capabilities))
  nil)

(defclass recording-callback (srv:callback) ()
  (:documentation "A wl_callback that records nothing instead of writing to a socket."))

(defmethod srv::wl-callback.done ((callback recording-callback) data)
  (declare (ignore callback data))
  nil)

(defun configure-shapes (toplevel)
  "The configures TOPLEVEL recorded, newest first.

Each is (WIDTH HEIGHT STATES), with STATES expanded from the four-byte words the
protocol carries."
  (loop for (width height states) in (recording-toplevel-configures toplevel)
        collect (list width height
                      (loop for i from 0 below (length states) by 4
                            collect (+ (aref states i)
                                       (ash (aref states (+ i 1)) 8)
                                       (ash (aref states (+ i 2)) 16)
                                       (ash (aref states (+ i 3)) 24))))))

(defclass recording-pointer (srv:pointer)
  ((axes :initform nil :accessor recording-pointer-axes))
  (:documentation "A wl_pointer that records axis events instead of writing to a socket."))

(defmethod srv::wl-pointer.axis ((pointer recording-pointer) time axis value)
  (declare (ignore time))
  (push (list axis value) (recording-pointer-axes pointer)))

(defmethod srv::wl-pointer.axis-source ((pointer recording-pointer) source)
  (declare (ignore pointer source))
  nil)

(defmethod srv::wl-pointer.axis-stop ((pointer recording-pointer) time axis)
  (declare (ignore pointer time axis))
  nil)

(defmethod srv::wl-pointer.axis-discrete ((pointer recording-pointer) axis discrete)
  (declare (ignore pointer axis discrete))
  nil)

(defmethod srv::wl-pointer.frame ((pointer recording-pointer))
  (declare (ignore pointer))
  nil)

(defun record-pointer-for (compositor surface)
  "Point COMPOSITOR's seat at SURFACE and return a pointer that records its axes.

The pointer and its seat binding belong to SURFACE's client and the pointer's
surface slot names SURFACE, which is the seat's delivery condition in
SEND-POINTER-AXIS.  No enter or leave is sent, because the recording pointer has no
socket to write them to."
  (let* ((seat (cf:compositor-seat compositor))
         (client (srv:resource-client surface))
         (binding (make-instance 'srv:seat-resource
                                 :client client :id 60 :interface nil :version 5))
         (pointer (make-instance 'recording-pointer
                                 :client client :id 61 :interface nil :version 5)))
    (setf (srv:pointer-surface pointer) surface
          (srv:seat-resource-pointers binding) (list pointer)
          (srv:seat-bindings seat) (list binding)
          (srv:seat-pointer-focus seat) surface)
    pointer))

(defun make-mapped-buffer (width height)
  "A wl_shm buffer whose pool is mapped, so a frame can be drawn from it.

WIDTH and HEIGHT are the buffer's size in pixels, with a stride of four bytes per
pixel.  The pixels are zeroes: the compositor only has to composite them, and a test
that reads them back is the renderer's, not this file's."
  (let* ((stride (* 4 width))
         (size (* stride height))
         (fd (ffi:memfd-create "cl-wayland-rattoon-test")))
    (ffi:set-file-size fd size)
    (let* ((mapping (ffi:map-file fd size
                                  :protection (logior ffi:+prot-read+
                                                      ffi:+prot-write+)))
           (pool (make-instance 'srv:shm-pool :client nil :id 20 :interface nil
                                             :version 1 :fd fd :size size))
           (buffer (make-instance 'srv:shm-buffer :pool pool :offset 0
                                                  :width width :height height
                                                  :stride stride :format 0)))
      (setf (srv:shm-pool-mapping pool) mapping
            (srv::shm-pool-mapping-length pool) size)
      buffer)))

(defun fill-mapped-buffer-rect (buffer x y width height argb)
  "Fill a rectangle of BUFFER with premultiplied ARGB, for alpha-mask checks."
  (let ((pointer (srv:shm-buffer-pointer buffer))
        (stride (srv:shm-buffer-stride buffer))
        (bw (srv:shm-buffer-width buffer))
        (bh (srv:shm-buffer-height buffer)))
    (loop for row from (max 0 y) below (min bh (+ y height))
          do (loop for column from (max 0 x) below (min bw (+ x width))
                   for offset = (+ (* row stride) (* column 4))
                   do (setf (cffi:mem-aref pointer :unsigned-char offset)
                            (ldb (byte 8 0) argb)
                            (cffi:mem-aref pointer :unsigned-char (+ offset 1))
                            (ldb (byte 8 8) argb)
                            (cffi:mem-aref pointer :unsigned-char (+ offset 2))
                            (ldb (byte 8 16) argb)
                            (cffi:mem-aref pointer :unsigned-char (+ offset 3))
                            (ldb (byte 8 24) argb)))))
  buffer)

(defun octets-pixel (octets stride x y)
  "Return the premultiplied 0xAARRGGBB pixel at (X, Y) of packed BGRA OCTETS."
  (let ((offset (+ (* y stride) (* x 4))))
    (logior (ash (aref octets (+ offset 3)) 24)
            (ash (aref octets (+ offset 2)) 16)
            (ash (aref octets (+ offset 1)) 8)
            (aref octets offset))))

(defun fake-window (compositor &key (width 200) (height 150) app-id title (version 1))
  "A mapped toplevel given to COMPOSITOR's placement policy.

Returns (values surface node toplevel shell).  The surface carries a buffer of WIDTH
by HEIGHT, an xdg_surface and a toplevel, and the recording classes are what a client
would have read.  APP-ID and TITLE are what the client says it is and calls itself,
which is what a window rule matches.  The surface's owner points back at COMPOSITOR,
which is the link WL_COMPOSITOR.CREATE_SURFACE makes in a real session."
  (let* ((display (cf:compositor-display compositor))
         (client (make-instance 'srv:client :id 99 :display display :fd -1))
         (surface (make-instance 'cf:cf-surface
                                 :client client :id 9 :interface nil :version 1))
         (buffer (make-mapped-buffer width height))
         (owner (make-instance 'cf.compositor:cf-compositor
                               :client client :id 3 :interface nil :version 3
                               :surface-class 'cf.compositor:cf-surface
                               :core compositor))
         (shell (make-instance 'recording-shell
                               :client client :id 11 :interface nil :version version))
         (toplevel (make-instance 'recording-toplevel
                                  :client client :id 12 :interface nil :version version)))
    (setf (srv:surface-owner surface) owner
          (srv:surface-current-buffer surface) buffer
          (srv:surface-mapped-p surface) t
          ;; A window that is mapped has been on the screen: PRUNE-WORKSPACES keeps a
          ;; window that has never mapped, because that is a window placed before it
          ;; draws (D246), and the two facts are different.
          (cf:surface-ever-mapped-p surface) t
          (srv:xdg-surface-surface shell) surface
          (srv:surface-shell-surface surface) shell
          (srv:xdg-surface-role-name shell) :toplevel
          (srv:xdg-surface-role shell) toplevel
          (srv:xdg-toplevel-shell-surface toplevel) shell
          (srv:xdg-toplevel-app-id toplevel) app-id
          (srv:xdg-toplevel-title toplevel) title)
    (let ((node (cf:on-new-toplevel compositor surface)))
      (values surface node toplevel shell))))

(defun pending-window (compositor &key app-id title)
  "A toplevel that has asked for its size and has not committed a buffer.

That is the state a real client is in at its first commit -- the one that means \"tell me
my size\" -- so the surface is unmapped, has no current buffer, and no scene node: the
window exists in the protocol and nowhere else yet.  Returns (values surface shell
toplevel) for a caller that is about to ask INITIAL-TOPLEVEL-SIZE, which is what places
it in the model and tells the client its slot."
  (let* ((display (cf:compositor-display compositor))
         (client (make-instance 'srv:client :id 99 :display display :fd -1))
         (surface (make-instance 'cf:cf-surface
                                 :client client :id 9 :interface nil :version 1))
         (owner (make-instance 'cf.compositor:cf-compositor
                               :client client :id 3 :interface nil :version 3
                               :surface-class 'cf.compositor:cf-surface
                               :core compositor))
         (shell (make-instance 'recording-shell
                               :client client :id 11 :interface nil :version 1))
         (toplevel (make-instance 'recording-toplevel
                                  :client client :id 12 :interface nil :version 1)))
    (setf (srv:surface-owner surface) owner
          (srv:surface-mapped-p surface) nil
          (srv:surface-current-buffer surface) nil
          (srv:xdg-surface-surface shell) surface
          (srv:surface-shell-surface surface) shell
          (srv:xdg-surface-role-name shell) :toplevel
          (srv:xdg-surface-role shell) toplevel
          (srv:xdg-toplevel-shell-surface toplevel) shell
          (srv:xdg-toplevel-app-id toplevel) app-id
          (srv:xdg-toplevel-title toplevel) title)
    (values surface shell toplevel)))

(defun fake-popup (compositor parent-surface)
  "A popup surface and its scene node whose parent is PARENT-SURFACE's toplevel.

No protocol handshake runs: the roles, scene node and parent chain are set to what a
window rule's :BLUR-POPUPS and :BLUR-CLIENT-REQUESTS resolution reads.  Returns
(values popup-surface popup-node)."
  (let* ((parent-shell (srv:surface-shell-surface parent-surface))
         (popup-shell (make-instance 'srv:xdg-surface
                                     :client nil :id 31 :interface nil :version 1))
         (popup (make-instance 'srv:xdg-popup
                               :client nil :id 32 :interface nil :version 1))
         (popup-surface (make-instance 'cf:cf-surface
                                       :client nil :id 33 :interface nil :version 1))
         (popup-node (scene:make-buffer-node popup-surface)))
    (setf (srv:xdg-surface-role-name popup-shell) :popup
          (srv:xdg-surface-role popup-shell) popup
          (srv:xdg-surface-surface popup-shell) popup-surface
          (srv:xdg-popup-shell-surface popup) popup-shell
          (srv:xdg-popup-parent popup) parent-shell
          (srv:surface-shell-surface popup-surface) popup-shell
          (srv:surface-mapped-p popup-surface) t
          (cf:surface-scene-node popup-surface) popup-node)
    (values popup-surface popup-node)))

(defun run-idles (compositor)
  "Run one cycle of COMPOSITOR with no wait, which is enough for a queued configure
to go out."
  (srv:run-once (cf:compositor-display compositor) :timeout 0))

(defun node-position (surface)
  (multiple-value-list (scene:node-position (cf:surface-scene-node surface))))

;;; ---------------------------------------------------------------------------
;;; Layout arithmetic
;;; ---------------------------------------------------------------------------

(deftest one-window-fills-the-output
  (let ((rectangles (rattoon:layout-rectangles
                     (rattoon:make-master-stack-layout) 1280 800 1)))
    (ok (equal '((0 0 1280 800)) rectangles)
        (format nil "one window is the whole output, got ~S" rectangles))))

(deftest a-master-and-a-stack-share-the-width
  (let ((rectangles (rattoon:layout-rectangles
                     (rattoon:make-master-stack-layout :master-ratio 0.55)
                     1000 600 3)))
    (ok (= 3 (length rectangles)) "three windows get three rectangles")
    (destructuring-bind ((mx my mw mh) (sx sy sw sh) (sx2 sy2 sw2 sh2)) rectangles
      (ok (equal (list 0 0 550 600) (list mx my mw mh))
          (format nil "the master fills the left 55% at full height, got ~S"
                  (list mx my mw mh)))
      (ok (equal (list 550 0 450 300) (list sx sy sw sh))
          (format nil "the first stack window is the top right half, got ~S"
                  (list sx sy sw sh)))
      (ok (equal (list 550 300 450 300) (list sx2 sy2 sw2 sh2))
          (format nil "the second stack window is the bottom right half, got ~S"
                  (list sx2 sy2 sw2 sh2))))))

(deftest a-master-count-two-makes-two-master-tiles
  (let ((rectangles (rattoon:layout-rectangles
                     (rattoon:make-master-stack-layout :master-count 2)
                     1000 600 3)))
    (destructuring-bind ((mx my mw mh) (mx2 my2 mw2 mh2) (sx sy sw sh)) rectangles
      (ok (equal (list 0 0 550 300) (list mx my mw mh))
          (format nil "the first master is the top left tile, got ~S"
                  (list mx my mw mh)))
      (ok (equal (list 0 300 550 300) (list mx2 my2 mw2 mh2))
          (format nil "the second master is below it, got ~S"
                  (list mx2 my2 mw2 mh2)))
      (ok (equal (list 550 0 450 600) (list sx sy sw sh))
          (format nil "the stack is one full-height window, got ~S"
                  (list sx sy sw sh))))))

(deftest a-master-count-beyond-the-windows-uses-what-there-is
  (let ((rectangles (rattoon:layout-rectangles
                     (rattoon:make-master-stack-layout :master-count 5)
                     800 400 2)))
    (ok (= 2 (length rectangles))
        "two windows stay two rectangles however many masters were asked for")
    (ok (equal '(0 0 800 200) (first rectangles))
        "with no stack the masters split the full width, not a fifth of it")))

(deftest gaps-and-margins-are-outside-the-tiles
  (let ((rectangles (rattoon:layout-rectangles
                     (rattoon:make-master-stack-layout :gap 10 :margin 20
                                                       :master-ratio 0.5)
                     100 100 2)))
    (destructuring-bind ((mx my mw mh) (sx sy sw sh)) rectangles
      (ok (equal (list 20 20 25 60) (list mx my mw mh))
          (format nil "the master starts at the margin and ends at the gap, got ~S"
                  (list mx my mw mh)))
      (ok (equal (list 55 20 25 60) (list sx sy sw sh))
          (format nil "the stack starts after the gap and ends at the margin, got ~S"
                  (list sx sy sw sh))))))

(deftest no-windows-no-rectangles
  (ok (null (rattoon:layout-rectangles (rattoon:make-master-stack-layout) 800 600 0))
      "an empty workspace has no slots"))

(deftest a-master-column-can-sit-on-the-right-or-in-the-centre
  (let ((right (rattoon:layout-rectangles
                (rattoon:make-master-stack-layout :master-ratio 1/2 :position :right)
                1000 600 3))
        (centre (rattoon:layout-rectangles
                 (rattoon:make-master-stack-layout :master-ratio 1/2 :position :center)
                 1000 600 3)))
    (ok (equal '((500 0 500 600) (0 0 500 300) (0 300 500 300)) right)
        "on the right, the stack is on the left and the master keeps the right half")
    (ok (equal '((250 0 500 600) (0 0 250 600) (750 0 250 600)) centre)
        "centred, the master has a quarter-width stack on each side")))

(deftest a-centred-master-with-one-stack-frame-puts-it-on-the-right
  (ok (equal '((250 0 500 600) (750 0 250 600))
             (rattoon:layout-rectangles
              (rattoon:make-master-stack-layout :master-ratio 1/2 :position :center)
              1000 600 2))
      "the single stack frame goes to the right, keeping the master centred"))

(deftest a-centred-master-has-a-divider-on-both-sides
  (let* ((layout (rattoon:make-master-stack-layout :position :center
                                                   :master-ratio 1/2))
         (group (rattoon:make-workspace :name "1" :layout layout)))
    (dolist (client '(a b c))
      (rattoon:workspace-add-window group client))
    (let ((lines (rattoon:layout-boundaries layout group 0 0 800 600)))
      (ok (= 2 (length lines)) "a centred master has a divider on each side")
      (ok (equal '(200 600)
                 (mapcar (lambda (line) (getf line :position)) lines))
          "the dividers sit at the two edges of its side stacks"))))

(deftest a-right-master-divider-drags-the-master-column
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-master-stack-layout :position :right :master-ratio 0.5))
      (fake-window compositor)
      (fake-window compositor)
      (let ((line (first (rattoon:layout-boundaries
                          (rattoon:workspace-layout group) group 0 0 800 600))))
        (ok (= 400 (getf line :position))
            "the divider is between the left stack and the right master")
        (cf:inject-key compositor "Super_L" :pressed)
        (cf:inject-pointer-motion compositor 400 300)
        (ok (eq t (cf:inject-pointer-button compositor :left :pressed)))
        (cf:inject-pointer-motion compositor 300 300)
        (let ((rects (rattoon:workspace-frame-rects group 0 0 800 600)))
          (ok (= 500 (fourth (first rects)))
              "dragging the divider left widens the master column")
          (ok (= 300 (second (first rects)))
              "and the master's left edge follows the pointer"))
        (cf:inject-pointer-button compositor :left :released)
        (cf:inject-key compositor "Super_L" :released)))))

(deftest a-dwindle-opens-new-frames-toward-the-cursor
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-layout :dwindle '(:new-toward-cursor t)))
      (multiple-value-bind (first) (fake-window compositor)
        (cf:inject-pointer-motion compositor 100 100)
        (multiple-value-bind (second) (fake-window compositor)
          (ok (= 400 (first (node-position first)))
              "a pointer in the left half splits the frame to the left")
          (ok (= 0 (first (node-position second)))
              "so the new frame is the left half")
          (cf:inject-pointer-motion compositor 100 100)
          (multiple-value-bind (third) (fake-window compositor)
            (ok (= 0 (first (node-position third)))
                "the third frame opens above the focused left column")
            (ok (= 300 (second (node-position second)))
                "and the second frame moves to the lower half")))))))

(deftest a-layout-refuses-parameters-it-cannot-honour
  (ok (signals (rattoon:make-master-stack-layout :master-count 0))
      "a master count of zero is a mistake, not a layout")
  (ok (signals (rattoon:make-master-stack-layout :gap -1))
      "a negative gap is a mistake")
  (ok (signals (rattoon:make-master-stack-layout :margin -1))
      "a negative margin is a mistake")
  (ok (signals (rattoon:make-master-stack-layout :position :middle))
      "a master position outside left/right/centre is refused")
  (ok (signals (rattoon:make-scrolling-layout :center-focused :sometimes))
      "a scrolling centre policy outside never/always/on-overflow is refused"))

;;; ---------------------------------------------------------------------------
;;; Workspaces
;;; ---------------------------------------------------------------------------

(deftest a-workspace-keeps-its-windows-in-layout-order
  (let* ((workspace (rattoon:make-workspace :name "1"))
         (a 'a) (b 'b) (c 'c))
    (rattoon:workspace-add-window workspace a)
    (rattoon:workspace-add-window workspace b)
    (rattoon:workspace-add-window workspace c)
    (ok (equal (list a b c) (rattoon:workspace-windows workspace))
        "windows are appended in the order they arrive")
    (ok (eq c (rattoon:workspace-focused workspace))
        "the newest window is the focused one")
    (rattoon:workspace-add-window workspace a)
    (ok (equal (list a b c) (rattoon:workspace-windows workspace))
        "adding a window twice does not duplicate it")))

(deftest removing-the-focused-window-hands-the-focus-on
  (let* ((workspace (rattoon:make-workspace :name "1"))
         (a 'a) (b 'b) (c 'c))
    (dolist (window (list a b c))
      (rattoon:workspace-add-window workspace window))
    (rattoon:workspace-focus-window workspace b)
    (rattoon:workspace-remove-window workspace b)
    (ok (eq c (rattoon:workspace-focused workspace))
        "the window after the removed one takes the focus")
    (rattoon:workspace-focus-window workspace c)
    (rattoon:workspace-remove-window workspace c)
    (ok (eq a (rattoon:workspace-focused workspace))
        "at the end of the list the focus moves backwards")
    (rattoon:workspace-remove-window workspace a)
    (ok (null (rattoon:workspace-focused workspace))
        "an empty workspace has no focused window")))

(deftest a-window-not-in-the-workspace-cannot-be-focused
  (let ((workspace (rattoon:make-workspace :name "1")))
    (ok (null (rattoon:workspace-focus-window workspace 'stray))
        "focusing a window the layout does not contain is refused")))

(deftest removing-a-window-that-was-never-there-is-nil
  (let ((workspace (rattoon:make-workspace :name "1")))
    (ok (null (rattoon:workspace-remove-window workspace 'stray))
        "removing an absent window reports that it was absent")))

;;; ---------------------------------------------------------------------------
;;; Placement on a compositor
;;; ---------------------------------------------------------------------------

(deftest a-new-window-joins-the-current-workspace
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (let ((workspace (rattoon:current-workspace compositor)))
        (ok (equal (list surface) (rattoon:workspace-windows workspace))
            "the mapped window is in workspace 1, where the session started")
        (ok (eq surface (rattoon:workspace-focused workspace))
            "and it has the keyboard")
        (ok (equal '(0 0) (node-position surface))
            "a single window is placed at the output's origin")))))

(deftest a-client-with-client-side-decorations-is-placed-by-its-window-geometry
  ;; A client that draws its own chrome declares the visible window with
  ;; xdg_surface.set_window_geometry and draws a shadow outside it, so its buffer --
  ;; what the scene node draws -- starts before the window.  The slot is where the
  ;; window goes, not where the shadow does: a node placed at the slot must have the
  ;; shadow's offset taken out, or the window is drawn one shadow down and to the right.
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node toplevel shell) (fake-window compositor :width 232 :height 249)
      (declare (ignore toplevel))
      (setf (srv:xdg-surface-window-geometry shell) (list 16 25 200 200))
      (rattoon:apply-layout compositor)
      (ok (equal '(-16 -25) (node-position surface))
          "the buffer starts one shadow up and to the left of the window's slot")
      (ok (equal '(0 0)
                 (multiple-value-list
                  (rattoon::client-visible-position surface)))
          "and the window itself is at the tile's origin")
      (ok (equal '(16 25 200 200) (scene:buffer-node-clip node))
          "the shadow outside it is clipped away, so no chrome is painted over"))))

(deftest a-second-window-is-configured-for-its-slot
  (with-rattoon (compositor :width 1000 :height 600)
    (fake-window compositor)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (run-idles compositor)
      (ok (equal '(550 0) (node-position surface))
          "the stack window is moved to the right column at once")
      (ok (some (lambda (configure)
                  (and (= 450 (first configure)) (= 600 (second configure))))
                (configure-shapes toplevel))
          (format nil "the client was asked for its slot's size, got ~S"
                  (configure-shapes toplevel))))))

(deftest a-window-is-given-its-slot-before-it-draws
  ;; A client's first commit says "tell me my size".  Answering "you choose" is what made
  ;; a terminal appear at its own 1011x663 for a round trip and then snap to its slot
  ;; (D246): the answer here is the slot, and it is the size the client is then asked for.
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (surface shell toplevel) (pending-window compositor :app-id "demo")
      (multiple-value-bind (width height) (srv:initial-toplevel-size shell surface)
        (ok (equal (list 1000 600) (list width height))
            (format nil "the initial configure carries the window's slot, got ~S"
                    (list width height)))
        (ok (equal (list width height)
                   (multiple-value-list (srv:toplevel-wanted-size toplevel)))
            "and the size the client was asked for is the same number")
        (ok (member surface
                    (rattoon:workspace-windows (rattoon:current-workspace compositor))
                    :test #'eq)
            "the window is in its group before it has drawn anything")
        (ok (not (rattoon:prune-workspaces compositor))
            "and a layout pass does not take it for a window that has gone")
        (ok (null (cf:surface-ever-mapped-p surface))
            "while it is still a window that has never been on the screen")))))

(deftest a-frame-is-not-drawn-before-its-window-draws
  ;; Chrome around a content rectangle with no pixels is a flash, which is what the
  ;; window opening used to look like.  The frame waits for the client's first buffer,
  ;; and appears with it, in the same frame (D246).
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :bar-height 20)")
    (multiple-value-bind (surface shell toplevel) (pending-window compositor :app-id "demo")
      (declare (ignore toplevel))
      (srv:initial-toplevel-size shell surface)
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (nodes (rattoon::frame-decoration-nodes frame))
             (background (rattoon::frame-decoration-nodes-background nodes))
             (title (rattoon::frame-decoration-nodes-title nodes)))
        (ok (not (scene:node-visible-p background)) "no frame is drawn yet")
        (ok (not (scene:node-visible-p title)) "and no title with it")
        ;; The client commits its first buffer: the frame, its bar and the window are
        ;; drawn together, and the window takes the keyboard.
        (setf (srv:surface-current-buffer surface) (make-mapped-buffer 796 576)
              (srv:surface-mapped-p surface) t)
        (srv:surface-committed surface nil)
        (ok (scene:node-visible-p background) "the first buffer brings the frame with it")
        (ok (eq surface (srv:seat-keyboard-focus (cf:compositor-seat compositor)))
            "and the window that was placed before it drew takes the keyboard when it does")
        (ok (rattoon::frame-decoration-nodes-active nodes)
            "so its frame wears the active colours without any command running")))))

(deftest closing-a-window-leaves-the-rest-tiled
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (multiple-value-bind (second-surface) (fake-window compositor)
        (declare (ignore second-surface))
        (setf (srv:surface-mapped-p first-surface) nil)
        (ok (rattoon:prune-workspaces compositor)
            "the unmapped window is noticed")
        (rattoon:apply-layout compositor)
        (let* ((workspace (rattoon:current-workspace compositor))
               (windows (rattoon:workspace-windows workspace)))
          (ok (= 1 (length windows)) "one window is left in the workspace")
          (ok (eq (first windows) second-surface) "and it is the one still mapped")
          (ok (equal '(0 0) (node-position second-surface))
              "the survivor takes the full output again"))))))

(deftest switching-a-workspace-hides-and-shows-its-windows
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (let* ((first (rattoon:current-workspace compositor))
             (second (rattoon:switch-workspace "2" :compositor compositor)))
        (ok (eq second (rattoon:current-workspace compositor))
            "workspace 2 is current after the switch")
        (ok (null (scene:node-visible-p (cf:surface-scene-node surface)))
            "the window of workspace 1 is hidden")
        (ok (member surface (rattoon:workspace-windows first))
            "but it is still in workspace 1")
        (rattoon:switch-workspace "1" :compositor compositor)
        (ok (scene:node-visible-p (cf:surface-scene-node surface))
            "switching back shows it again")
        (ok (eq surface (rattoon:workspace-focused first))
            "and it gets the keyboard back")))))

(deftest showing-a-workspace-only-toggles-visibility-until-settle-places
  ;; D291: SHOW-WORKSPACE flips client nodes; the screen settle pass is
  ;; the one place that places and configures them.  A hidden workspace whose layout changed
  ;; keeps its old node position until APPLY-LAYOUT runs.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((region (rattoon:focused-output compositor))
          (group (rattoon:current-workspace compositor)))
      (fake-window compositor)
      (fake-window compositor)
      (let* ((windows (rattoon:workspace-windows group))
             (first (first windows))
             (second (second windows)))
        (rattoon:focus-change group second compositor)
        (let ((old-position (node-position second)))
          (rattoon:switch-workspace "2" :compositor compositor)
          (rattoon:set-layout :monocle :group group :compositor compositor)
          (rattoon:output-select region group)
          (rattoon:output-show-workspace region group t)
          (ok (scene:node-visible-p (cf:surface-scene-node second))
              "the focused frame's client is shown")
          (ok (not (scene:node-visible-p (cf:surface-scene-node first)))
              "the frame monocle hides is not shown")
          (ok (equal old-position (node-position second))
              "showing the group moves no client")
          (rattoon:apply-layout compositor)
          (ok (equal '(0 0) (node-position second))
              "the settle pass places the client in the monocle slot"))))))

(deftest a-workspace-can-be-chosen-by-name-or-number
  (with-rattoon (compositor :workspace-count 3)
    (ok (eq (rattoon:workspace-named "3" compositor)
            (rattoon:switch-workspace 3 :compositor compositor))
        "number 3 is workspace 3")
    (ok (eq (rattoon:workspace-named "1" compositor)
            (rattoon:switch-workspace "1" :compositor compositor))
        "a name switches back")
    (ok (signals (rattoon:switch-workspace "12" :compositor compositor))
        "a workspace that does not exist is an error worth hearing about")
    (ok (signals (rattoon:switch-workspace 7 :compositor compositor))
        "so is a number past the end")))

(deftest switching-to-an-empty-workspace-clears-the-keyboard
  (with-rattoon (compositor)
    (fake-window compositor)
    (rattoon:switch-workspace "2" :compositor compositor)
    (ok (null (srv:seat-keyboard-focus
               (cf:compositor-seat compositor)))
        "an empty workspace focuses nothing")))

;;; ---------------------------------------------------------------------------
;;; Filing a window into a group, making and deleting groups, choosing a layout
;;; ---------------------------------------------------------------------------

(deftest moving-a-window-to-a-workspace-follows-it
  (with-rattoon (compositor :workspace-count 3)
    (let ((window (fake-window compositor)))
      (ok (eq window (rattoon:move-window-to-workspace "2" :compositor compositor))
          "the focused window is filed into group 2")
      (ok (member window (rattoon:workspace-windows
                          (rattoon:workspace-named "2" compositor)))
          "and is a member of it")
      (ok (not (member window (rattoon:workspace-windows
                               (rattoon:workspace-named "1" compositor))))
          "and no longer of the group it left")
      (ok (eq (rattoon:workspace-named "2" compositor)
              (rattoon:current-workspace compositor))
          "the screen shows the group the window went to")
      (ok (eq window (rattoon:workspace-focused
                      (rattoon:current-workspace compositor)))
          "with the keyboard on it"))))

(deftest filing-a-window-away-can-leave-the-screen-alone
  (with-rattoon (compositor :workspace-count 3)
    (multiple-value-bind (left-behind) (fake-window compositor)
      (multiple-value-bind (filed) (fake-window compositor)
        (ok (eq filed (rattoon:move-window-to-workspace "2" :follow nil
                                                        :compositor compositor))
            "the focused window goes to group 2")
        (ok (eq (rattoon:workspace-named "1" compositor)
                (rattoon:current-workspace compositor))
            "and the screen stays on the group the key was pressed in")
        (ok (eq left-behind (rattoon:workspace-focused
                             (rattoon:current-workspace compositor)))
            "with the keyboard back on the window that stayed")
        (ok (member filed (rattoon:workspace-windows
                           (rattoon:workspace-named "2" compositor)))
            "while the filed window is in workspace 2")))))

(deftest filing-a-window-into-a-group-workspace-adds-a-tag
  (with-rattoon (compositor :workspace-count 3)
    (set-workspaces-type (rattoon:focused-output compositor) :group)
    (let ((window (fake-window compositor)))
      (rattoon:move-window-to-workspace "2" :follow nil :compositor compositor)
      (ok (member window (rattoon:workspace-windows
                          (rattoon:workspace-named "1" compositor)))
          "the window keeps the tag it had")
      (ok (member window (rattoon:workspace-windows
                          (rattoon:workspace-named "2" compositor)))
          "and answers to the new one")
      (ok (= 2 (length (rattoon:client-slots window compositor)))
          "so it is a member of two groups at once"))))

(deftest creating-a-workspace-shows-it
  (with-rattoon (compositor :workspace-count 3)
    (let ((group (rattoon:create-workspace :compositor compositor)))
      (ok group "a workspace is made")
      (ok (string= "4" (rattoon:workspace-name group))
          "named with the first number nobody has")
      (ok (= 4 (length (rattoon:workspaces compositor)))
          "the output has four workspaces")
      (ok (eq group (rattoon:current-workspace compositor))
          "and the new one is shown"))))

(deftest a-workspace-made-ahead-of-a-launch-does-not-steal-the-screen
  (with-rattoon (compositor :workspace-count 3)
    (let ((group (rattoon:create-workspace :name "code" :select nil
                                          :compositor compositor)))
      (ok (string= "code" (rattoon:workspace-name group))
          "a workspace may be given a name")
      (ok (eq (rattoon:workspace-named "1" compositor)
              (rattoon:current-workspace compositor))
          "and is not shown when the file says not to")
      (ok (signals (rattoon:create-workspace :name "code" :compositor compositor))
          "a name already in use is refused"))))

(deftest deleting-a-workspace-returns-to-the-one-before-it
  (with-rattoon (compositor :workspace-count 3 :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (multiple-value-bind (window) (fake-window compositor)
      (rattoon:move-window-to-workspace "3" :compositor compositor)
      (let ((group (rattoon:create-workspace :compositor compositor)))
        (declare (ignore group))
        (ok (not (scene:node-visible-p (cf:surface-scene-node window)))
            "the window of workspace 3 is hidden while workspace 4 is shown")
        (ok (rattoon:delete-workspace :compositor compositor)
            "the empty workspace is deleted")
        (ok (= 3 (length (rattoon:workspaces compositor)))
            "the output is back to three workspaces")
        (ok (string= "3" (rattoon:workspace-name
                           (rattoon:current-workspace compositor)))
            "the workspace before it takes the screen")
        (ok (scene:node-visible-p (cf:surface-scene-node window))
            "and its windows are drawn again")
        ;; The chrome is resolved from the focus stack, and the keyboard moved after the
        ;; layout; the window that comes back has to be coloured active (D226).
        (cf:inject-pointer-motion compositor 750 550)
        (cf:render-frame compositor)
        (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
            "and the frame that takes the keyboard wears the active colours")))))

(deftest deleting-the-shown-workspace-colours-the-one-it-reveals
  ;; The revealed workspace's remembered window is not the front of the focus stack: the
  ;; keyboard was left on a window of an earlier workspace before the empty workspace was shown.
  ;; The chrome is drawn before the keyboard moves back, so without a sync the revealed
  ;; frame is coloured inactive (D226).
  (with-rattoon (compositor :workspace-count 3 :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (multiple-value-bind (one) (fake-window compositor)
      (rattoon:switch-workspace "2" :compositor compositor)
      (multiple-value-bind (two) (fake-window compositor)
        (rattoon:switch-workspace "1" :compositor compositor)
        (ok (eq one (rattoon:workspace-focused
                     (rattoon:workspace-named "1" compositor))))
        (rattoon:switch-workspace "3" :compositor compositor)
        (ok (rattoon:delete-workspace :compositor compositor)
            "the empty workspace is deleted")
        (ok (eq two (rattoon:workspace-focused
                     (rattoon:current-workspace compositor)))
            "so the workspace before it, and its window, come back")
        (cf:inject-pointer-motion compositor 750 550)
        (cf:render-frame compositor)
        (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
            "and its frame is coloured active")))))

(deftest a-workspace-with-windows-is-not-deleted
  (with-rattoon (compositor :workspace-count 3)
    (fake-window compositor)
    (ok (signals (rattoon:delete-workspace :compositor compositor))
        "the workspace holding a window is refused")
    (ok (= 3 (length (rattoon:workspaces compositor))) "and stays")))

(deftest an-output-keeps-its-last-workspace
  (with-rattoon (compositor :workspace-count 1)
    (ok (signals (rattoon:delete-workspace :compositor compositor))
        "the last workspace cannot be deleted")))

(deftest choosing-a-layout-keeps-the-screen-s-spacing
  (with-rattoon (compositor :width 1000 :height 600)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-layout :master (list :gaps 12 :margin 6)))
      (let ((layout (rattoon:set-layout :dwindle :compositor compositor)))
        (ok (eq :dwindle (rattoon:layout-name layout))
            "the group now runs the policy it named")
        (ok (eq layout (rattoon:workspace-layout group))
            "as the group's own rule")
        (ok (= 12 (rattoon:layout-gap layout)) "the gaps are the screen's")
        (ok (= 6 (rattoon:layout-margin layout)) "and so is the margin")))))

(deftest an-unknown-layout-is-refused
  (with-rattoon (compositor)
    (ok (signals (rattoon:set-layout :nope :compositor compositor))
        "a policy the image does not have is an error")))

(deftest cycling-visits-each-policy-once
  (with-rattoon (compositor)
    (rattoon:set-layout :master :compositor compositor)
    (ok (eq :monocle (rattoon:layout-name
                      (rattoon:cycle-layout :compositor compositor)))
        "a registry name that builds the same policy is not a step")
    (rattoon:set-layout :stacking :compositor compositor)
    (ok (eq :dwindle (rattoon:layout-name
                      (rattoon:cycle-layout :compositor compositor)))
        "and the last one wraps to the first")))

(deftest focus-window-cycles-through-the-current-workspace
  (with-rattoon (compositor)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (multiple-value-bind (second-surface) (fake-window compositor)
        (ok (eq second-surface (rattoon:workspace-focused
                                (rattoon:current-workspace compositor)))
            "the newest window starts focused")
        (ok (eq first-surface (rattoon:focus-window :direction :next
                                                    :compositor compositor))
            "next wraps forward to the first window")
        (ok (eq second-surface (rattoon:focus-window :direction :next
                                                     :compositor compositor))
            "and forward again to the second")
        (ok (eq first-surface (rattoon:focus-window :direction :previous
                                                    :compositor compositor))
            "previous goes back")))))

(deftest focusing-by-direction-reads-the-layout-s-geometry
  ;; Three windows in a master-and-stack layout: the first is the master on the left,
  ;; the second and third are the top and bottom of the stack.  What a direction key
  ;; means is read from where the frames are, not from the order they were made in.
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (master) (fake-window compositor)
      (multiple-value-bind (top-stack) (fake-window compositor)
        (multiple-value-bind (bottom-stack) (fake-window compositor)
          (ok (eq bottom-stack (rattoon:workspace-focused
                                (rattoon:current-workspace compositor)))
              "the newest stack window starts focused")
          (ok (eq top-stack (rattoon:focus-window :direction :up
                                                  :compositor compositor))
              "up goes to the window above it")
          (ok (eq bottom-stack (rattoon:focus-window :direction :down
                                                     :compositor compositor))
              "and down comes back")
          (ok (eq master (rattoon:focus-window :direction :left
                                               :compositor compositor))
              "left crosses to the master column")
          (ok (eq top-stack (rattoon:focus-window :direction :right
                                                  :compositor compositor))
              "and right returns to the nearer stack window")
          (ok (eq master (rattoon:focus-window :direction :left
                                               :compositor compositor))
              "left crosses back to the master")
          (ok (null (rattoon:focus-window :direction :left :compositor compositor))
              "the master has nothing to its left")
          (ok (null (rattoon:focus-window :direction :up :compositor compositor))
              "nothing above it")
          (ok (null (rattoon:focus-window :direction :down :compositor compositor))
              "and nothing below it, because the stack is beside it, not under it"))))))

(deftest moving-a-window-swaps-it-with-its-neighbour
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (master) (fake-window compositor)
      (multiple-value-bind (stacked) (fake-window compositor)
        (let ((region (rattoon:focused-output compositor)))
          (ok (eq stacked (rattoon:move-window :direction :left :compositor compositor))
              "the focused stack window moves left")
          (ok (= (layout-x region) (first (node-position stacked)))
              "and now starts at the region's left edge")
          (ok (> (first (node-position master)) (layout-x region))
              "while the window it traded places with is on the other side")
          (ok (eq stacked (rattoon:workspace-focused
                           (rattoon:current-workspace compositor)))
              "the keyboard stays with the window that moved")
          (ok (eq stacked (rattoon:move-window :direction :right
                                               :compositor compositor))
              "moving right puts it back")
          (ok (> (first (node-position stacked)) (layout-x region))
              "and it is on the right once more")
          (ok (null (rattoon:move-window :direction :right :compositor compositor))
              "a window at the edge has nothing to swap with"))))))
(deftest a-new-window-goes-to-the-workspace-that-is-showing
  (with-rattoon (compositor :workspace-count 3)
    (rattoon:switch-workspace "2" :compositor compositor)
    (multiple-value-bind (surface) (fake-window compositor)
      (ok (member surface (rattoon:workspace-windows
                           (rattoon:workspace-named "2" compositor)))
          "it joins workspace 2, the current one")
      (ok (not (member surface (rattoon:workspace-windows
                                (rattoon:workspace-named "1" compositor))))
          "and not the one that started current"))))

(deftest alt-with-a-digit-switches-workspaces
  (with-rattoon (compositor :workspace-count 3)
    (cf:inject-key compositor "Alt_L" :pressed)
    (ok (cf:handle-key compositor "2" :pressed)
        "Alt+2 belongs to the compositor")
    (cf:handle-key compositor "2" :released)
    (ok (eq (rattoon:workspace-named "2" compositor)
            (rattoon:current-workspace compositor))
        "and it shows workspace 2")
    (ok (null (cf:handle-key compositor "4" :pressed))
        "a digit past the last workspace is not a binding")
    (cf:inject-key compositor "Alt_L" :released)))

;;; ---------------------------------------------------------------------------
;;; Sessions
;;; ---------------------------------------------------------------------------

(deftest a-headless-session-owns-the-running-compositor
  (let* ((directory (make-test-directory))
         (srv:*log-level* :warn)
         (session nil))
    (unwind-protect
         (progn
           (setf session (rattoon:start :mode :headless :width 320 :height 200
                                        :workspace-count 3
                                        :display-name "rattoon-session-test"
                                        :runtime-dir directory
                                        :config-path nil))
           (ok (eq :headless (rattoon:session-mode session))
               "the session says where it draws")
           (ok (eq session rattoon:*session*)
               "and it is the running session")
           (ok (eq (rattoon:session-compositor session) rattoon:*compositor*)
               "the compositor is the running one too")
           (ok (equal (list "1" "2" "3")
                      (mapcar #'rattoon:workspace-name
                              (rattoon:workspaces (rattoon:session-compositor session))))
               "the default three workspaces are named for their digits")
           (rattoon:advance session :timeout 0)
           (ok t "a cycle runs")
           (rattoon:stop session)
           (ok (null rattoon:*session*) "stopping clears the running session")
           (ok (null rattoon:*compositor*) "and the running compositor"))
      (when session (ignore-errors (rattoon:stop session)))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest a-framework-resize-fits-the-model-and-the-workspace
  (with-rattoon (compositor :width 800 :height 600)
    (let ((output (rattoon:focused-output compositor)))
      (cf:resize-compositor compositor 640 480)
      (ok (= 640 (rattoon:output-width output))
          "the model reads the framework's new width through the owner")
      (ok (= 480 (rattoon:output-height output))
          "and its height")
      (let ((region output))
        (ok (= 640 (layout-width region))
            "the framework geometry change fits the workspace area without a poll")
        (ok (= 480 (layout-height region))))
      (cf:resize-output (rattoon:output-framework output) 500 400)
      (ok (= 500 (rattoon:output-width output)))
      (ok (= 500 (layout-width output))
          "and a framework output resize notifies rattoon too"))))

(deftest a-second-output-gets-its-own-workspaces-and-place
  (with-rattoon (compositor :width 400 :height 300)
    (let ((second (rattoon:add-output :compositor compositor
                                      :name "output-2" :x 400 :width 320 :height 240
                                      :workspace-count 2)))
      (ok (= 2 (length (rattoon:compositor-outputs compositor)))
          "the model has both outputs")
      (ok (eq second (second (rattoon:compositor-outputs compositor))))
      (ok (= 400 (rattoon:output-x second))
          "the second output starts where the first one ends")
      (let ((region second))
        (ok (= 400 (layout-x region))
            "its area is at its own place, not the first output's")
        (ok (= 240 (layout-height region)))
        (ok (= 2 (length (rattoon:output-workspaces region)))
            "and it has the workspaces it asked for"))
      (ok (equal (list (list 400 0 320 240))
                 (loop for output in (rest (rattoon:compositor-outputs compositor))
                       collect (multiple-value-list
                                (cf:layer-usable-area compositor
                                                      :output (rattoon:output-framework
                                                               output)))))
          "its usable area is its own rectangle")
      (rattoon:remove-output second compositor)
      (ok (= 1 (length (rattoon:compositor-outputs compositor)))
          "removing it leaves the first output alone"))))

(deftest a-virtual-output-is-a-memory-screen-of-its-own
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((display (cf:compositor-display compositor))
           (outputs-before (count "wl_output" (srv:display-globals display)
                                  :key #'srv:global-interface :test #'string=))
           (virtual (rattoon:add-virtual-output :compositor compositor
                                                :name "virtual-1"
                                                :workspace-count 2)))
      (ok (= 2 (length (rattoon:compositor-outputs compositor)))
          "the model has the virtual output beside the first")
      (ok (rattoon:output-virtual-p virtual)
          "and knows it is virtual")
      (ok (string= "virtual-1" (rattoon:output-name virtual)))
      (ok (= 400 (rattoon:output-width virtual))
          "it starts the size of the last screen")
      (ok (= 400 (rattoon:output-x virtual))
          "placed beside the first one")
      (ok (cf:output-target (rattoon:output-framework virtual))
          "it renders into a memory target of its own")
      (ok (= (1+ outputs-before)
             (count "wl_output" (srv:display-globals display)
                    :key #'srv:global-interface :test #'string=))
          "and is advertised as a wl_output")
      (ok (= 2 (length (rattoon:output-workspaces
                        virtual)))
          "with workspaces to arrange windows in")
      (rattoon:remove-virtual-output "virtual-1" compositor)
      (ok (= 1 (length (rattoon:compositor-outputs compositor)))
          "removing it leaves the first screen alone")
      (ok (= outputs-before
             (count "wl_output" (srv:display-globals display)
                    :key #'srv:global-interface :test #'string=))
          "and withdraws its global"))))

(deftest adding-a-virtual-output-twice-updates-it
  (with-rattoon (compositor :width 400 :height 300)
    (let ((first (rattoon:add-virtual-output :compositor compositor
                                             :name "virtual-1"))
          (second (rattoon:add-virtual-output :compositor compositor
                                              :name "virtual-1"
                                              :mode "640x480" :scale 2)))
      (ok (eq first second) "the same declaration returns the same output")
      (ok (= 2 (length (rattoon:compositor-outputs compositor)))
          "and does not add a second one")
      (ok (= 640 (rattoon:output-width second)) "the new mode took")
      (ok (= 480 (rattoon:output-height second)))
      (ok (= 2 (rattoon:output-scale second)) "and the new scale"))))

(deftest a-physical-output-is-not-a-virtual-one
  (with-rattoon (compositor :width 400 :height 300)
    (rattoon:add-virtual-output :compositor compositor :name "virtual-1")
    (ok (signals (rattoon:remove-virtual-output "output-1" compositor) 'error)
        "removing a connector's screen by the virtual command is refused")
    (ok (signals (rattoon:add-virtual-output :compositor compositor
                                             :name "output-1")
                 'error)
        "and adding a virtual output over a physical name is refused")))

;;; ---------------------------------------------------------------------------
;;; Session state is gone
;;;
;;; There is no state file, no remembered selection and no restore at startup: the
;;; configuration (or the built-in default) is the whole workspace setup.  A session still
;;; keeps the in-memory mapping a returning output uses, which is not a file on disk.
;;; ---------------------------------------------------------------------------

(deftest a-session-writes-no-state-file
  (let* ((directory (make-test-directory))
         (srv:*log-level* :warn)
         (session nil))
    (unwind-protect
         (progn
           (setf session (rattoon:start :mode :headless :width 400 :height 300
                                        :workspace-count 3
                                        :display-name "rattoon-no-state-test"
                                        :runtime-dir directory
                                        :config-path nil))
           (rattoon:switch-workspace "3" :compositor (rattoon:session-compositor session))
           (rattoon:stop session)
           (setf session nil)
           (ok (notany (lambda (path) (equal "sexp" (pathname-type path)))
                       (uiop:directory-files directory))
               "switching and stopping a session writes no state file (D138 removed)")
           (ok (null (getf (rattoon::parse-arguments '()) :state-file))
               "there is no state-file option to set")
           (dolist (name '("COMPOSITOR-STATE-FILE" "COMPOSITOR-STATE" "SAVE-STATE"
                           "RESTORE-STATE" "DEFAULT-STATE-FILE" "MAKE-STATE"
                           "READ-STATE" "WRITE-STATE" "STATE-OUTPUT-WORKSPACE"
                           "+STATE-VERSION+"))
             (ok (null (find-symbol name :rattoon))
                 (format nil "~A is not part of the rattoon package" name))))
      (when session (ignore-errors (rattoon:stop session)))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest startup-ignores-and-never-rewrites-a-legacy-state-file
  (let* ((directory (make-test-directory))
         (state-home (merge-pathnames "state/" directory))
         (state-file (merge-pathnames "rattoon/state.sexp" state-home))
         (legacy "(:version 1 :outputs ((\"output-1\" \"3\")))")
         (previous (uiop:getenv "XDG_STATE_HOME"))
         (session nil)
         (srv:*log-level* :warn))
    (ensure-directories-exist state-file)
    (with-open-file (stream state-file :direction :output :if-exists :supersede
                                         :if-does-not-exist :create)
      (write-string legacy stream))
    (unwind-protect
         (progn
           #+sbcl (sb-posix:setenv "XDG_STATE_HOME" (namestring state-home) 1)
           #-sbcl (setf (uiop:getenv "XDG_STATE_HOME") (namestring state-home))
           (setf session (rattoon:start :mode :headless :width 400 :height 300
                                        :workspace-count 3
                                        :display-name "rattoon-legacy-state-test"
                                        :runtime-dir directory
                                        :config-path nil))
           (let* ((compositor (rattoon:session-compositor session))
                  (output (rattoon:focused-output compositor)))
             (ok (string= "1" (rattoon:workspace-name (rattoon:output-selection output)))
                 "startup selects the lowest-numbered workspace, not the legacy file's")
             (rattoon:switch-workspace "3" :compositor compositor)
             (rattoon:stop session)
             (setf session nil))
           (ok (string= legacy (uiop:read-file-string state-file))
               "switching and stopping leave the legacy file untouched"))
      (when session (ignore-errors (rattoon:stop session)))
      (if previous
          #+sbcl (sb-posix:setenv "XDG_STATE_HOME" previous 1)
          #+sbcl (sb-posix:unsetenv "XDG_STATE_HOME"))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest package-exports-the-workspace-identity-api
  (dolist (name '("WORKSPACE" "MAKE-WORKSPACE" "WORKSPACE-NAME" "WORKSPACE-NUMBER"
                  "WORKSPACE-TYPE" "WORKSPACE-OUTPUT" "WORKSPACE-PERSISTENT"
                  "WORKSPACE-PERSISTENT-DECLARED-P" "WORKSPACE-DESIGNATOR"
                  "WORKSPACE-NAMED" "OUTPUT-WORKSPACES" "OUTPUT-WORKSPACE"
                  "OUTPUT-DEFAULT-LAYOUT-SPEC" "WORKSPACE-LAYOUT-EXPLICIT-P"
                  "OUTPUT-ADD-WORKSPACE" "OUTPUT-REMOVE-WORKSPACE"
                  "MOVE-WORKSPACE-TO-OUTPUT" "DEFINE-WORKSPACE"
                  "CREATE-WORKSPACE" "DELETE-WORKSPACE" "SWITCH-WORKSPACE"))
    (multiple-value-bind (symbol status) (find-symbol name :rattoon)
      (ok (and symbol (eq status :external))
          (format nil "~A is exported from RATTOON" name))))
  (dolist (name '("REGION" "REGION-NODE" "REGION-SPLIT" "DEFINE-REGION"
                  "DEFINE-SPLIT" "SET-GROUP-LAYOUT" "SPLIT-REGION"
                  "WORKSPACE-REGION" "REGION-DESIGNATOR" "REGION-ADD-GROUP"
                  "REGION-REMOVE-GROUP" "REGION-PRUNE-GROUPS"
                  "REGION-ENSURE-EMPTY-AHEAD" "OUTPUT-LIFECYCLE" "OUTPUT-MINIMUM"
                  "OUTPUT-DEFAULT-WORKSPACE-TYPE" "COMPOSITOR-STATE-FILE"
                  "SAVE-STATE" "RESTORE-STATE" "DEFAULT-STATE-FILE"
                  "STATE-OUTPUT-WORKSPACE"))
    (ok (not (eq :external (nth-value 1 (find-symbol name :rattoon))))
        (format nil "~A is not exported from RATTOON" name))))

(deftest the-command-line-refuses-the-removed-state-flags
  (ok (signals (rattoon::parse-arguments '("--state-file" "state.sexp")) 'error)
      "--state-file is an unknown option now")
  (ok (signals (rattoon::parse-arguments '("--restore-workspace")) 'error)
      "--restore-workspace is an unknown option now"))

(deftest the-command-line-takes-the-screen-when-there-is-no-parent
  ;; A command line that names no mode is a person starting a compositor, so it means one
  ;; of the two things that draws: a window inside the session it was started from, or the
  ;; screen it was started on (D230).  Headless -- the test backend -- used to be the
  ;; answer here, and a session started that way ran perfectly while drawing nothing.
  (ok (eq :nested (rattoon::default-mode t))
      "a live parent is a nested session")
  (ok (eq :drm (rattoon::default-mode nil))
      "no parent is a VT session, not a session in memory")
  (ok (member (getf (rattoon::parse-arguments '()) :mode) '(:nested :drm))
      (format nil "and a bare command line never starts headless, got ~S"
              (rattoon::parse-arguments '())))
  (ok (eq :drm (rattoon::default-mode (rattoon::parent-socket-p "/nonexistent/parent")))
      "a WAYLAND_DISPLAY naming a socket that is not there is not a parent"))

(deftest the-command-line-runs-on-the-gpu
  ;; A compositor draws with the GPU unless it is told not to (D229): the default is the
  ;; one the command line writes down, and --no-gl is the only way out of it.  --gl is
  ;; still accepted, because a script that names the default it already has is not a
  ;; mistake and should not start failing on an option nobody removed from it.
  (ok (eq t (getf (rattoon::parse-arguments '()) :gl))
      "a session asks for the GPU when the command line says nothing")
  (ok (eq t (getf (rattoon::parse-arguments '("--drm")) :gl))
      "and a VT session asks for it too")
  (ok (null (getf (rattoon::parse-arguments '("--no-gl")) :gl))
      "--no-gl is the reference renderer")
  (ok (eq t (getf (rattoon::parse-arguments '("--gl")) :gl))
      "while --gl, the spelling from before the default, is still accepted")
  (ok (null (getf (rattoon::parse-arguments '("--gl" "--no-gl")) :gl))
      "and the last of the two wins, as every option here works"))

(deftest a-session-takes-the-card-that-has-a-screen
  ;; --card's default used to be /dev/dri/card0, which is a guess: the machine this was
  ;; written on enumerates its only GPU as card1 and has no card0 at all, so the session
  ;; refused to start on the card the person was looking at (D231).  The default asks the
  ;; cards which of them has something plugged in, preferring a real card over a virtual
  ;; one, and falls back to the first card so that a refusal names a device that exists.
  (let* ((directory (make-test-directory))
         (name #'file-namestring))
    (unwind-protect
         (progn
           (dolist (card '("card0" "card1" "card2"))
             (with-open-file (stream (merge-pathnames card directory)
                                     :direction :output :if-exists :supersede
                                     :if-does-not-exist :create)
               (declare (ignore stream))))
           (flet ((choose (&key screens virtuals)
                    (cf.backend.vt:choose-card
                     :directory (namestring directory)
                     :screen-p (lambda (path)
                                 (member (funcall name path) screens :test #'string=))
                     :virtual-p (lambda (path)
                                  (member (funcall name path) virtuals :test #'string=)))))
             (ok (string= "card0" (funcall name (choose :screens '("card0" "card2")
                                                        :virtuals '("card2"))))
                 "a real card with a screen wins over a virtual one")
             (ok (string= "card2" (funcall name (choose :screens '("card2")
                                                        :virtuals '("card2"))))
                 "and a virtual card is better than no screen at all")
             (ok (string= "card1" (funcall name (choose :screens '("card1"))))
                 "a card with a screen wins over the cards without one")
             (ok (string= "card0" (funcall name (choose)))
                 "no screen anywhere leaves the first card, which exists")
             (ok (null (cf.backend.vt:choose-card
                        :directory (namestring (make-test-directory))
                        :screen-p (constantly nil) :virtual-p (constantly nil)))
                 "and a machine with no card at all answers NIL rather than a path")))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest card-choice-honours-excluded-devices-and-pci-addresses
  ;; DRM exclusions are a filter on the card-selection seam before any fallback: an
  ;; excluded card is not merely ranked lower, it must not come back as the "no screen
  ;; anywhere" choice either (D355).
  (let* ((directory (make-test-directory))
         (name #'file-namestring)
         (card0 (namestring (merge-pathnames "card0" directory)))
         (card1 (namestring (merge-pathnames "card1" directory)))
         (card2 (namestring (merge-pathnames "card2" directory))))
    (unwind-protect
         (progn
           (dolist (card '("card0" "card1" "card2"))
             (with-open-file (stream (merge-pathnames card directory)
                                     :direction :output :if-exists :supersede
                                     :if-does-not-exist :create)
               (declare (ignore stream))))
           (let ((alias (namestring (merge-pathnames "by-path-card1" directory))))
             (sb-posix:symlink card1 alias)
             (flet ((choose (&rest options)
                      (mapcar name
                              (apply #'cf.backend.vt:choose-cards
                                     :directory (namestring directory)
                                     :screen-p (constantly t)
                                     :virtual-p (constantly nil)
                                     :pci-address
                                     (lambda (path)
                                       (cond ((string= (funcall name path) "card0")
                                              "0000:00:02.0")
                                             ((string= (funcall name path) "card1")
                                              "0000:01:00.0")
                                             ((string= (funcall name path) "card2")
                                              "0000:02:00.0")))
                                     options))))
               (ok (equal '("card0" "card2") (choose :excluded-devices (list card1)))
                   "an excluded device path is left out")
               (ok (equal '("card0" "card2") (choose :excluded-devices (list alias)))
                   "and a by-path symlink names the same card")
               (ok (equal '("card0" "card2")
                          (choose :excluded-pci-addresses '("0000:01:00.0")))
                   "an excluded PCI address is left out")
               (ok (equal '("card2") (choose :excluded-devices (list card0 card1)))
                   "both forms combine in the remaining order")
               (ok (null (choose :excluded-devices (list card0 card1 card2)))
                   "excluding every card answers NIL, not a fallback")
               (ok (equal "card1"
                          (funcall name
                                   (cf.backend.vt:choose-card
                                    :directory (namestring directory)
                                    :screen-p (constantly t) :virtual-p (constantly nil)
                                    :pci-address (lambda (path)
                                                   (and (string= (funcall name path) "card0")
                                                        "0000:00:02.0"))
                                    :excluded-pci-addresses '("0000:00:02.0"))))
                   "and choose-card passes the exclusion through"))))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest a-session-with-two-cards-takes-both-with-a-screen
  ;; A machine with two GPUs has a screen on each, and a session that took only the
  ;; first would leave the second dark.  CHOOSE-CARDS returns every card with a
  ;; connected connector, still preferring real cards over a virtual one (D275).
  (let* ((directory (make-test-directory))
         (name #'file-namestring))
    (unwind-protect
         (progn
           (dolist (card '("card0" "card1" "card2"))
             (with-open-file (stream (merge-pathnames card directory)
                                     :direction :output :if-exists :supersede
                                     :if-does-not-exist :create)
               (declare (ignore stream))))
           (flet ((choose (&key screens virtuals)
                    (mapcar name
                            (cf.backend.vt:choose-cards
                             :directory (namestring directory)
                             :screen-p (lambda (path)
                                         (member (funcall name path) screens
                                                 :test #'string=))
                             :virtual-p (lambda (path)
                                          (member (funcall name path) virtuals
                                                  :test #'string=))))))
             (ok (equal '("card0" "card1")
                        (choose :screens '("card0" "card1" "card2")
                                :virtuals '("card2")))
                 "both real cards with a screen, and the virtual one left out")
             (ok (equal '("card1" "card2")
                        (choose :screens '("card1" "card2")
                                :virtuals '("card1" "card2")))
                 "with only virtual screens, every virtual card is taken")
             (ok (equal '("card0")
                        (choose :virtuals '("card0" "card1" "card2")))
                 "a machine with no screen anywhere still names the first card")
             (ok (null (cf.backend.vt:choose-cards
                        :directory (namestring (make-test-directory))
                        :screen-p (constantly nil) :virtual-p (constantly nil)))
                 "and a machine with no card at all answers NIL")))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

;;; ---------------------------------------------------------------------------
;;; Workspace types: desktops and groups
;;; ---------------------------------------------------------------------------

(deftest a-desktop-workspace-moves-a-client-between-workspaces
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface) (fake-window compositor)
      (let* ((region (rattoon:focused-output compositor))
             (one (rattoon:output-workspace region "1"))
             (two (rattoon:output-workspace region "2")))
        (ok (eq :desktop (rattoon:workspace-type (rattoon:output-selection region)))
            "an output starts as a set of virtual desktops")
        (ok (equal (list surface) (rattoon:workspace-windows one))
            "the first window is in desktop 1")
        (rattoon:assign-client :client surface :workspace two
                               :compositor compositor)
        (ok (equal (list surface) (rattoon:workspace-windows two))
            "assigning it to desktop 2 puts it there")
        (ok (null (rattoon:workspace-windows one))
            "and desktop 1 does not keep a copy")
        (ok (= 1 (length (rattoon:client-slots surface compositor)))
            "a client in a desktop workspace has one membership")))))

(deftest a-group-workspace-keeps-a-client-in-two-workspaces
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface) (fake-window compositor)
      (let* ((region (rattoon:focused-output compositor))
             (one (rattoon:output-workspace region "1"))
             (two (rattoon:output-workspace region "2")))
        (set-workspaces-type region :group)
        (rattoon:assign-client :client surface :workspace two
                               :compositor compositor)
        (ok (= 2 (length (rattoon:client-slots surface compositor)))
            "the client answers to both tags")
        (ok (equal (list surface) (rattoon:workspace-windows one))
            "tag 1 still arranges it")
        (ok (equal (list surface) (rattoon:workspace-windows two))
            "and tag 2 arranges it too")
        (ok (rattoon:client-displayed-p surface compositor)
            "it is displayed once, in the selected tag")
        (rattoon:switch-workspace one :compositor compositor)
        (ok (rattoon:client-displayed-p surface compositor)
            "and switching tags keeps it displayed once")))))

(deftest mixed-desktop-and-group-workspaces-enforce-type-rules
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (let* ((output (rattoon:focused-output compositor))
           (desktop (rattoon:output-workspace output "1"))
           (group (rattoon:output-workspace output "2"))
           (other-group (rattoon:output-workspace output "3")))
      (setf (rattoon:workspace-type desktop) :desktop
            (rattoon:workspace-type group) :group
            (rattoon:workspace-type other-group) :group)
      (let ((window (fake-window compositor)))
        (ok (equal (list desktop)
                   (mapcar #'first (rattoon:client-slots window compositor)))
            "a launch into a desktop starts with exactly that membership")
        (rattoon:assign-client :client window :workspace group :focus nil
                               :compositor compositor)
        (ok (equal (list group)
                   (mapcar #'first (rattoon:client-slots window compositor)))
            "assigning to a group removes the desktop membership")
        (rattoon:assign-client :client window :workspace other-group :focus nil
                               :compositor compositor)
        (ok (= 2 (length (rattoon:client-slots window compositor)))
            "assigning to a second group keeps the first group membership")
        (ok (member group (mapcar #'first (rattoon:client-slots window compositor))
                    :test #'eq)
            "so the client is arranged in both groups")
        (rattoon:assign-client :client window :workspace desktop :focus nil
                               :compositor compositor)
        (ok (equal (list desktop)
                   (mapcar #'first (rattoon:client-slots window compositor)))
            "assigning back to a desktop clears every group membership")))))

(deftest workspace-designator-resolves-directions-and-missing-selectors
  (with-rattoon (compositor :workspace-count 3)
    (let* ((output (rattoon:focused-output compositor))
           (one (rattoon:output-workspace output "1"))
           (two (rattoon:output-workspace output "2"))
           (three (rattoon:output-workspace output "3")))
      (rattoon:output-select output one)
      (ok (eq two (rattoon:workspace-designator :next compositor))
          ":next steps from the selected workspace")
      (ok (eq three (rattoon:workspace-designator :previous compositor))
          ":previous wraps to the workspace before the first")
      (ok (eq three (rattoon:workspace-designator 3 compositor))
          "a positive number resolves to that workspace")
      (ok (eq two (rattoon:workspace-designator "2" compositor))
          "a name resolves to that workspace")
      (ok (null (rattoon:workspace-designator "missing" compositor nil :errorp nil))
          "a missing selector answers NIL when asked not to signal")
      (rattoon:set-workspace-layout 2 :monocle)
      (ok (eq :monocle (rattoon:layout-name (rattoon:workspace-layout two)))
          "SET-WORKSPACE-LAYOUT accepts a positive number"))))

(deftest workspace-commands-resolve-names-and-numbers
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(define-workspace \"chat\" :number 9 :output \"output-1\")")
    (let ((window (fake-window compositor)))
      (rattoon:move-window-to-workspace 2 :compositor compositor)
      (ok (member window
                  (rattoon:workspace-windows (rattoon:workspace-named 2 compositor)))
          "MOVE-WINDOW-TO-WORKSPACE accepts a positive number")
      (rattoon:move-window-to-workspace "chat" :compositor compositor)
      (ok (member window
                  (rattoon:workspace-windows (rattoon:workspace-named "chat" compositor)))
          "and a workspace name")
      (ok (= 9 (rattoon:workspace-number (rattoon:current-workspace compositor)))
          "switching or moving by name selects the same workspace"))
    (let ((created (rattoon:create-workspace :number 11 :select nil
                                             :compositor compositor)))
      (ok (= 11 (rattoon:workspace-number created))
          "CREATE-WORKSPACE accepts a positive number")
      (rattoon:switch-workspace 11 :compositor compositor)
      (ok (eq created (rattoon:current-workspace compositor))
          "SWITCH-WORKSPACE accepts a positive number")
      (rattoon:delete-workspace :workspace 11 :compositor compositor)
      (ok (null (rattoon:output-workspace (rattoon:focused-output compositor) 11))
          "DELETE-WORKSPACE accepts a positive number"))))

(deftest one-membership-lookup-answers-tags-and-floating-together
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (set-workspaces-type (rattoon:focused-output compositor) :group)
    (multiple-value-bind (surface node) (fake-window compositor :width 200 :height 150)
      (declare (ignore node))
      (let* ((region (rattoon:focused-output compositor))
             (one (rattoon:output-workspace region "1"))
             (two (rattoon:output-workspace region "2")))
        (rattoon:assign-client :client surface :workspace two
                               :float t :compositor compositor)
        (let ((slots (rattoon:client-slots surface compositor))
              (floating-frame (first (rattoon:workspace-floating-frames two))))
          (ok (= 2 (length slots))
              "the tag client has a tiled slot and a floating slot")
          (ok (eq one (first (first slots)))
              "the first slot is the tag it started in")
          (ok (eq (second (first slots))
                  (rattoon:window-frame surface compositor))
              "window-frame is the first slot's frame")
          (ok (eq one (rattoon:client-workspace surface compositor))
              "client-workspace is the shared workspace")
          (multiple-value-bind (group frame)
              (rattoon:window-context surface compositor)
            (ok (eq one group) "window-context uses the same first slot")
            (ok (eq frame (rattoon:window-frame surface compositor))))
          (ok (eq one (rattoon:workspace-holding surface compositor))
              "workspace-holding uses the same first holding group")
          (ok (eq surface (rattoon:frame-shown-client floating-frame))
              "the second slot is the floating membership")
          (ok (equal (rattoon::window-floating-slot surface compositor)
                     (rattoon::window-movable-floating-slot surface compositor))
              "the floating membership is movable too")
          (ok (not (rattoon::tiled-window-p surface compositor))
              "so a tag client with a floating slot is not tiled")
          (rattoon::size-floating-window surface '(230 180) compositor)
          (ok (equal '(230 180) (subseq (rattoon:frame-rect floating-frame) 2))
              "the floating slot is found behind the tiled one and resized"))))))

(deftest a-floating-layout-frame-is-a-floating-membership
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (multiple-value-bind (surface) (fake-window compositor)
        (let ((frame (rattoon:window-frame surface compositor)))
          (rattoon:set-layout :floating :group group :compositor compositor)
          (let ((slot (rattoon::window-floating-slot surface compositor)))
            (ok (equal (list group frame) slot)
                "a frame held by the floating layout is a floating membership")
            (ok (equal slot (rattoon::window-movable-floating-slot surface compositor))
                "and the movable query finds the same slot")
            (ok (not (rattoon::tiled-window-p surface compositor))
                "so the arrangement does not claim it as a tile")))))))

(deftest a-maximized-floating-frame-is-not-movable
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (tiled) (fake-window compositor)
      (ok (rattoon::tiled-window-p tiled compositor)
          "a framed tile is arrangement-owned")
      (ok (null (rattoon::window-movable-floating-slot tiled compositor))
          "and has no movable floating slot"))
    (multiple-value-bind (surface) (fake-window compositor)
      (let* ((group (rattoon:current-workspace compositor))
             (frame (rattoon::workspace-float-window group surface)))
        (ok frame "the window floats in its own frame")
        (let ((slot (rattoon::window-floating-slot surface compositor)))
          (ok (eq frame (second slot))
              "the floating slot names the frame")
          (ok (equal slot (rattoon::window-movable-floating-slot surface compositor))
              "an ordinary floating frame is movable")
          (ok (not (rattoon::tiled-window-p surface compositor))
              "so the arrangement does not claim it as a tile"))
        (rattoon::set-frame-maximized frame t compositor)
        (ok (rattoon:frame-maximized-p frame) "the floating frame is maximized")
        (ok (eq frame (second (rattoon::window-floating-slot surface compositor)))
            "the maximized frame is still the floating slot")
        (ok (null (rattoon::window-movable-floating-slot surface compositor))
            "but it has nowhere to move, so no movable floating slot")
        (ok (rattoon::tiled-window-p surface compositor)
            "and the arrangement owns its rectangle as it does a tile")))
    (multiple-value-bind (unplaced) (pending-window compositor)
      (ok (null (rattoon::window-movable-floating-slot unplaced compositor))
          "a window the model does not hold yet has no floating slot")
      (ok (not (rattoon::tiled-window-p unplaced compositor))
          "and is not tiled until the arrangement claims it"))))

(deftest shown-frames-answer-selected-workspaces-and-maximize-visibility
  ;; The Shown-frame query is the one answer to what is on screen: only the selected
  ;; workspace, every frame with its Layout rectangle, and a visible flag that follows
  ;; maximize.
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"hidden\" :workspace \"2\")
(add-window-rule :app-id \"dialog\" :float t)")
    (let* ((hidden-surface (fake-window compositor :app-id "hidden"))
           (hidden-frame (rattoon:window-frame hidden-surface compositor)))
      (rattoon:switch-workspace "1" :compositor compositor)
      (let* ((output (rattoon:focused-output compositor))
             (group (rattoon:current-workspace compositor))
             (tiled-surface (fake-window compositor :app-id "tiled"))
             (tiled-frame (rattoon:window-frame tiled-surface compositor))
             (floating-surface (fake-window compositor :app-id "dialog"))
             (floating-frame (first (rattoon:workspace-floating-frames group))))
        (rattoon:apply-layout compositor)
        (let* ((records (rattoon::shown-frames compositor))
               (frames (mapcar (lambda (record) (getf record :frame)) records))
               (rects (rattoon:workspace-frame-rects
                       group (layout-x output) (layout-y output)
                       (layout-width output) (layout-height output))))
          (ok (= 2 (length records))
              "the selected workspace's tiled and floating frames are both Shown frames")
          (ok (equal (list tiled-frame floating-frame) frames)
              "they come in layout order, tiled before floating")
          (ok (every (lambda (record)
                       (and (eq group (getf record :group))
                            (eq t (getf record :visible))))
                     records)
              "each record names the selected workspace and is visible")
          (ok (not (member hidden-frame frames :test #'eq))
              "a frame of an unselected workspace is not a Shown frame")
          (ok (= (length frames) (length (remove-duplicates frames :test #'eq)))
              "each frame appears once")
          (dolist (record records)
            (ok (equal (getf record :rect)
                       (rest (find (getf record :frame) rects
                                   :key #'first :test #'eq)))
                "each record carries the Layout rectangle WORKSPACE-FRAME-RECTS reports"))
          (ok (rattoon::movable-floating-frame-p group floating-frame)
              "the floating frame is movable floating")
          (ok (not (rattoon::movable-floating-frame-p group tiled-frame))
              "a tiled frame is not"))
        (rattoon::set-frame-maximized tiled-frame t compositor)
        (let* ((records (rattoon::shown-frames compositor))
               (tiled-record (find tiled-frame records
                                   :key (lambda (record) (getf record :frame))))
               (floating-record (find floating-frame records
                                      :key (lambda (record) (getf record :frame)))))
          (ok (eq t (getf tiled-record :visible)) "the maximized frame is visible")
          (ok (null (getf floating-record :visible))
              "its sibling is still a Shown frame, with VISIBLE NIL"))
        (rattoon::set-frame-maximized tiled-frame nil compositor)))))

;;; ---------------------------------------------------------------------------
;;; The overview
;;; ---------------------------------------------------------------------------

(deftest the-overview-reports-where-every-client-is
  (with-rattoon (compositor :width 1000 :height 600)
    (fake-window compositor)
    (multiple-value-bind (second-surface) (fake-window compositor)
      (let ((entries (rattoon:overview compositor)))
        (ok (= 2 (length entries))
            "every client on the screen has an entry")
        (ok (rattoon:overview-entry-displayed (first entries))
            "a client in the selected group is displayed")
        (ok (equal '(550 0 450 600)
                   (rattoon:overview-entry-rect (second entries)))
            "the stack slot is the rectangle the overview shows")
        (ok (eq second-surface (rattoon:overview-entry-client (second entries)))
            "and it is that client's rectangle")))))

(deftest the-overview-shows-a-tag-client-twice-with-two-rectangles
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface) (fake-window compositor)
      (let* ((region (rattoon:focused-output compositor))
             (one (rattoon:output-workspace region "1"))
             (two (rattoon:output-workspace region "2")))
        (set-workspaces-type region :group)
        (rattoon:assign-client :client surface :workspace two
                               :compositor compositor)
        (fake-window compositor)
        (rattoon:switch-workspace one :compositor compositor)
        (let ((entries (remove-if-not (lambda (entry)
                                        (eq surface (rattoon:overview-entry-client entry)))
                                      (rattoon:overview compositor))))
          (ok (= 2 (length entries))
              "the client appears once per tag it answers to")
          (ok (= 1 (count-if #'rattoon:overview-entry-displayed entries))
              "exactly one of the entries is the one on screen")
          (ok (not (equal (rattoon:overview-entry-rect (first entries))
                          (rattoon:overview-entry-rect (second entries))))
              "the two tags arrange it in different places"))))))

(deftest clicking-the-overview-shows-the-workspace-and-focuses-the-client
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface) (fake-window compositor)
      (let* ((region (rattoon:focused-output compositor))
             (two (rattoon:output-workspace region "2")))
        (rattoon:assign-client :client surface :workspace two
                               :compositor compositor)
        (rattoon:switch-workspace (rattoon:output-workspace region "1") :compositor compositor)
        (let ((entry (find-if (lambda (entry)
                                (eq surface (rattoon:overview-entry-client entry)))
                              (rattoon:overview compositor))))
          (ok (eq surface (rattoon:overview-select entry compositor))
              "selecting the entry returns the client")
          (ok (eq two (rattoon:current-workspace compositor))
              "the group that holds it is shown")
          (ok (rattoon:client-displayed-p surface compositor)
              "and the client is displayed"))))))

(deftest clicking-the-overview-colours-the-client-it-focuses
  ;; The chrome is resolved from the focus stack, and OVERVIEW-SELECT ran the layout
  ;; before giving the client the keyboard.  The window of the group it leaves is still
  ;; at the front of the stack, so without a sync the frame the click chose is drawn
  ;; inactive (D226).
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (multiple-value-bind (left) (fake-window compositor)
      (multiple-value-bind (surface) (fake-window compositor)
        (let* ((region (rattoon:focused-output compositor))
               (one (rattoon:output-workspace region "1"))
               (two (rattoon:output-workspace region "2")))
          ;; LEFT stays in group 1 and takes the keyboard back there, so the stack's front
          ;; is group 1's window when the overview selects group 2's.
          (rattoon:assign-client :client surface :workspace two
                                :compositor compositor)
          (rattoon:switch-workspace one :compositor compositor)
          (ok (eq left (rattoon:workspace-focused one)))
          (let ((entry (find-if (lambda (entry)
                                  (eq surface (rattoon:overview-entry-client entry)))
                                (rattoon:overview compositor))))
            (ok (eq surface (rattoon:overview-select entry compositor)))
            (cf:inject-pointer-motion compositor 750 550)
            (cf:render-frame compositor)
            (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
                "the frame the click chose is coloured active")))))))


(deftest dragging-in-the-overview-moves-a-client-between-workspaces
  (with-rattoon (compositor :width 1200 :height 600 :workspace-count 2)
    (multiple-value-bind (surface) (fake-window compositor)
      (let* ((output (rattoon:focused-output compositor))
             (one (rattoon:output-workspace output "1"))
             (two (rattoon:output-workspace output "2"))
             (entry (find-if (lambda (entry)
                               (eq surface (rattoon:overview-entry-client entry)))
                             (rattoon:overview compositor))))
        (ok (eq one (rattoon:overview-entry-workspace entry))
            "the drag starts in the workspace that holds the client")
        (ok (eq surface (rattoon:overview-move entry two :compositor compositor))
            "the drop returns the client")
        (ok (eq two (rattoon:client-workspace surface compositor))
            "and it now lives in the other workspace")
        (ok (null (rattoon:workspace-windows one))
            "the workspace it left has no slot for it")))))

(deftest an-empty-frame-is-a-slot-the-overview-reports
  (with-rattoon (compositor :width 800 :height 600)
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:output-selection region)))
      (rattoon:workspace-split-frame group :direction :row)
      (ok (= 2 (count-if (lambda (entry) (eq group (first entry)))
                         (rattoon:overview-frames compositor)))
          "both frames of the group are reported, the empty one included")
      (ok (null (rattoon:overview compositor))
          "and no client entry is invented for the empty one"))))

(deftest a-launch-fills-the-frame-the-user-focused
  (with-rattoon (compositor :width 800 :height 600)
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:output-selection region)))
      (rattoon:workspace-split-frame group :direction :row)
      (let* ((frames (rattoon:container-frames (rattoon:workspace-frames group)))
             (right (second frames)))
        (rattoon:workspace-focus-frame group right)
        (multiple-value-bind (surface) (fake-window compositor)
          (declare (ignore surface))
          (let ((frames (rattoon:container-frames (rattoon:workspace-frames group))))
            (ok (rattoon:frame-empty-p (first frames))
                "the left slot is still empty")
            (ok (not (rattoon:frame-empty-p (second frames)))
                "the launched client landed in the slot that was chosen")
            (ok (equal '(440 0 360 600)
                       (rest (second (rattoon:workspace-frame-rects
                                      group 0 0 800 600))))
                "and it takes that slot's rectangle")))))))

(deftest a-desktop-switch-hides-one-workspace-and-shows-the-other
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (let ((region (rattoon:focused-output compositor)))
        (rattoon:switch-workspace (rattoon:output-workspace region "2") :compositor compositor)
        (ok (not (scene:node-visible-p (cf:surface-scene-node surface)))
            "the left group's window is hidden")
        (rattoon:switch-workspace (rattoon:output-workspace region "1") :compositor compositor)
        (ok (scene:node-visible-p (cf:surface-scene-node surface))
            "and shown again when its group comes back")))))

;;; ---------------------------------------------------------------------------
;;; Group lifecycle on a live compositor
;;; ---------------------------------------------------------------------------

(deftest a-launch-into-the-last-dynamic-workspace-keeps-one-empty-ahead
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((region (rattoon:focused-output compositor)))
      (setf (rattoon:workspace-persistent (rattoon:output-selection region)) nil)
      (multiple-value-bind (surface) (fake-window compositor)
        (ok (member surface
                    (rattoon:workspace-windows (rattoon:output-workspace region "1"))
                    :test #'eq)
            "the launch went into the group that was selected")
        (ok (= 2 (rattoon:output-workspace-count region))
            "and the region put an empty group after it")
        (ok (null (rattoon:workspace-windows (rattoon:output-workspace region "2")))
            "the group ahead is empty, waiting")))))

(deftest closing-the-last-client-of-a-dynamic-workspace-removes-it
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((region (rattoon:focused-output compositor)))
      (setf (rattoon:workspace-persistent (rattoon:output-selection region)) nil)
      (multiple-value-bind (surface) (fake-window compositor)
        ;; The client moves to the group created ahead; the group it leaves is empty and
        ;; is not on screen, so a dynamic region drops it, while the selected group 2 gets
        ;; the next-numbered workspace 3 ahead rather than reusing the freed number 1.
        (rattoon:move-client surface (rattoon:output-workspace region "2")
                             :compositor compositor)
        (ok (equal '("2" "3") (rattoon:output-workspace-names region))
            "the emptied group 1 is gone and workspace 3 is ahead of workspace 2")
        (ok (member surface
                    (rattoon:workspace-windows (rattoon:output-workspace region "2"))
                    :test #'eq)
            "the client is in the group it moved to")
        (setf (srv:surface-mapped-p surface) nil)
        (ok (rattoon:prune-workspaces compositor)
            "the closed window is noticed")
        (ok (= 1 (rattoon:output-workspace-count region))
            "and a dynamic region is back to its minimum")
        (ok (null (rattoon:output-workspace region "3"))
            "the empty workspace 3 after the emptied workspace 2 is gone")
        (ok (rattoon:output-workspace region "2")
            "while the selected workspace 2 stays")))))

(deftest adding-a-client-creates-the-next-dynamic-workspace-ahead
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let* ((region (rattoon:focused-output compositor))
           (one (rattoon:output-selection region)))
      (setf (rattoon:workspace-persistent one) nil)
      (multiple-value-bind (first-surface) (fake-window compositor)
        (declare (ignore first-surface))
        (ok (equal '("1" "2") (rattoon:output-workspace-names region))
            "a client on workspace 1 adds empty workspace 2 ahead")
        (rattoon:prune-workspaces compositor)
        (ok (equal '("1" "2") (rattoon:output-workspace-names region))
            "a cycle's prune keeps the open ahead workspace while workspace 1 has a client")
        (rattoon:switch-workspace "2" :compositor compositor)
        (multiple-value-bind (second-surface) (fake-window compositor)
          (ok (equal '("1" "2" "3") (rattoon:output-workspace-names region))
              "a client on workspace 2 adds empty workspace 3 ahead")
          (rattoon:prune-workspaces compositor)
          (ok (equal '("1" "2" "3") (rattoon:output-workspace-names region))
              "and a cycle's prune keeps it while workspace 2 has a client")
          (setf (srv:surface-mapped-p second-surface) nil)
          (ok (rattoon:prune-workspaces compositor)
              "closing the last client of workspace 2 is noticed")
          (ok (equal '("1" "2") (rattoon:output-workspace-names region))
              "workspace 3 is removed when workspace 2 becomes empty"))))))

(deftest a-fixed-output-keeps-a-workspace-that-lost-its-last-client
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((region (rattoon:focused-output compositor))
           (two (rattoon:output-workspace region "2")))
      (multiple-value-bind (surface) (fake-window compositor)
        (rattoon:assign-client :client surface :workspace two
                               :compositor compositor)
        (rattoon:switch-workspace (rattoon:output-workspace region "1") :compositor compositor)
        (setf (srv:surface-mapped-p surface) nil)
        (rattoon:prune-workspaces compositor)
        (ok (= 2 (rattoon:output-workspace-count region))
            "a fixed region keeps the group it was made with even when empty")))))

(deftest moving-the-last-client-out-of-a-dynamic-workspace-removes-it
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let* ((region (rattoon:focused-output compositor))
           (one (rattoon:output-workspace region "1")))
      (setf (rattoon:workspace-persistent one) nil)
      (multiple-value-bind (surface) (fake-window compositor)
        (ok (= 2 (rattoon:output-workspace-count region))
            "the launch left an empty group ahead")
        (rattoon:move-client surface (rattoon:output-workspace region "2")
                             :compositor compositor)
        (ok (notany (lambda (group) (eq group one))
                    (coerce (rattoon:output-workspaces region) 'list))
            "the group it emptied is gone")
        (ok (member surface
                    (rattoon:workspace-windows (rattoon:output-workspace region "2"))
                    :test #'eq)
            "the client is where it was dragged")
        (ok (= 2 (rattoon:output-workspace-count region))
            "a fresh empty group is waiting ahead of the one that is showing")))))

;;; ---------------------------------------------------------------------------
;;; Dragging a frame split, where the policy says a line exists
;;; ---------------------------------------------------------------------------

(defun dwindle-group (tree layout)
  "A group whose frames are TREE, laid out by LAYOUT, for the arithmetic tests."
  (let ((group (rattoon:make-workspace :name "1" :layout layout)))
    (setf (rattoon:workspace-frames group) tree)
    group))

(deftest a-layout-says-which-lines-a-pointer-may-drag
  (let* ((group (dwindle-group nil (rattoon:make-layout :dwindle)))
         (first (rattoon:make-frame))
         (second (rattoon:make-frame))
         (tree (rattoon:make-frame-split first second :direction :row :ratio 1/2)))
    (setf (rattoon:workspace-frames group) tree)
    (let ((lines (rattoon:layout-boundaries (rattoon:workspace-layout group)
                                            group 0 0 800 600)))
      (ok (= 1 (length lines)) "one split, one line")
      (ok (eq tree (getf (first lines) :target)) "the split the drag writes")
      (ok (eq :x (getf (first lines) :axis)) "a row split's line is vertical")
      (ok (= 400 (getf (first lines) :position)) "it is where the halves meet")
      (ok (= 600 (getf (first lines) :length)) "and runs the region's height")
      (ok (= 800 (getf (first lines) :extent)) "the span a drag divides"))))

(deftest a-layout-with-a-gap-puts-the-line-in-the-middle-of-it
  (let* ((group (dwindle-group nil (rattoon:make-layout :dwindle '(:gaps 10 :margin 0))))
         (tree (rattoon:make-frame-split (rattoon:make-frame) (rattoon:make-frame)
                                         :direction :row :ratio 1/2)))
    (setf (rattoon:workspace-frames group) tree)
    (let ((line (first (rattoon:layout-boundaries (rattoon:workspace-layout group)
                                                  group 0 0 800 600))))
      (ok (= 400 (getf line :position))
          "395 pixels of frame, 5 of gap, then the line")
      (ok (= 790 (getf line :extent))
          "the gap is not part of the space a ratio divides"))))

(deftest a-layout-that-does-not-divide-by-the-tree-has-no-lines
  (let ((group (dwindle-group (rattoon:make-frame) (rattoon:make-layout :master))))
    (ok (null (rattoon:layout-boundaries (rattoon:workspace-layout group)
                                         group 0 0 800 600))
        "master and stack tile by position, so there is no line to drag")))

(deftest super-drag-moves-a-dwindle-split
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-layout :dwindle))
      (multiple-value-bind (first-surface) (fake-window compositor)
        (multiple-value-bind (second-surface) (fake-window compositor)
          (declare (ignore second-surface))
          (let ((tree (rattoon:workspace-frames group)))
            (ok (typep tree 'rattoon:frame-split)
                "two windows under dwindle make a split")
            (ok (= 1/2 (rattoon:split-ratio tree))
                "and start an even one")
            (cf:inject-key compositor "Super_L" :pressed)
            (cf:inject-pointer-motion compositor 400 300)
            (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
                "the press on the line is the compositor's")
            (ok (cf:compositor-grab compositor) "a grab owns the pointer")
            (cf:inject-pointer-motion compositor 500 300)
            (ok (<= 0.62 (rattoon:split-ratio tree) 0.63)
                "the tree's ratio followed the pointer")
            (let ((rects (rattoon:workspace-frame-rects group 0 0 800 600)))
              (ok (equal '(0 0) (node-position first-surface))
                  "the first window stayed at the origin")
              (ok (= 500 (fourth (first rects)))
                  "and its slot is as wide as the new ratio says")
              (ok (= 300 (fourth (second rects)))
                  "the other side takes what is left"))
            (cf:inject-pointer-button compositor :left :released)
            (ok (null (cf:compositor-grab compositor)) "the release ends the drag")
            (cf:inject-key compositor "Super_L" :released)))))))

(deftest a-press-on-a-divider-that-is-not-a-line-is-the-client-s
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (setf (rattoon:workspace-layout (rattoon:current-workspace compositor))
          (rattoon:make-layout :monocle))
    (fake-window compositor)
    (fake-window compositor)
    (cf:inject-key compositor "Super_L" :pressed)
    (cf:inject-pointer-motion compositor 400 300)
    (cf:inject-pointer-button compositor :left :pressed)
    (ok (null (cf:compositor-grab compositor))
        "a policy that shows one frame has no line, so the press is the client's")
    (cf:inject-pointer-button compositor :left :released)
    (cf:inject-key compositor "Super_L" :released)))

;;; ---------------------------------------------------------------------------
;;; A master ratio and a column width are the group's own
;;; ---------------------------------------------------------------------------

(defun three-frame-group (layout name)
  "A group of three empty frames, laid out by LAYOUT, for the arithmetic tests."
  (let ((group (rattoon:make-workspace :name name :layout layout)))
    (setf (rattoon:workspace-frames group)
          (rattoon:make-frame-split
           (rattoon:make-frame)
           (rattoon:make-frame-split (rattoon:make-frame) (rattoon:make-frame)
                                     :direction :column :ratio 1/2)
           :direction :row :ratio 1/2))
    group))

(deftest a-master-ratio-and-count-are-a-workspaces-own
  (let* ((layout (rattoon:make-layout :master))
         (one (three-frame-group layout "1"))
         (two (three-frame-group layout "2")))
    (setf (rattoon:workspace-layout-setting one :master-ratio) 0.7)
    (setf (rattoon:workspace-layout-setting one :master-count) 2)
    (let ((one-rects (rattoon:layout-frame-rects layout one 0 0 800 600))
          (two-rects (rattoon:layout-frame-rects layout two 0 0 800 600)))
      (ok (= 560 (fourth (first one-rects)))
          "the group with a setting uses its own master ratio")
      (ok (= 300 (fifth (first one-rects)))
          "and its own count, which stacks two masters")
      (ok (= 440 (fourth (first two-rects)))
          "the other group of the same region keeps the layout's ratio")
      (ok (= 600 (fifth (first two-rects)))
          "and its single master"))))

(deftest the-master-divider-is-a-line-only-when-there-is-a-stack
  (let* ((layout (rattoon:make-layout :master))
         (group (three-frame-group layout "1"))
         (line (first (rattoon:layout-boundaries layout group 0 0 800 600))))
    (ok line "a master column and a stack are divided by one line")
    (ok (eq :master-ratio (getf line :kind)) "the drag writes the master ratio")
    (ok (eq group (getf line :target)) "on this group")
    (ok (= 440 (getf line :position)) "where the master column ends")
    (ok (= 800 (getf line :extent)) "across the region's width")
    (let ((single (rattoon:make-workspace :name "single" :layout layout)))
      (ok (null (rattoon:layout-boundaries layout single 0 0 800 600))
          "one frame has no stack, so there is nothing to divide"))))

(deftest a-scrolling-column-edge-is-a-line-only-when-two-columns-share-the-strip
  (let* ((layout (rattoon:make-layout :scrolling))
         (group (rattoon:make-workspace :name "1" :layout layout))
         (one (rattoon:make-frame))
         (two (rattoon:make-frame)))
    (setf (rattoon:workspace-frames group)
          (rattoon:make-frame-split one two :direction :row :ratio 1/2))
    (let ((line (first (rattoon:layout-boundaries layout group 0 0 800 600))))
      (ok line "two columns are divided by the first one's right edge")
      (ok (eq :column-width (getf line :kind)) "the drag writes the column width")
      (ok (eq group (getf line :target)) "on this group")
      (ok (= 400 (getf line :position)) "half the region, the default share"))
    (setf (rattoon:workspace-frames group)
          (rattoon:make-frame-split one two :direction :column :ratio 1/2))
    (ok (null (rattoon:layout-boundaries layout group 0 0 800 600))
        "a column split is one column, so the strip is not divided")))

(deftest super-drag-moves-the-master-divider
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group) (rattoon:make-layout :master))
      (fake-window compositor)
      (fake-window compositor)
      (ok (= 440 (fourth (first (rattoon:workspace-frame-rects group 0 0 800 600))))
          "the master column is 55% of the region to start with")
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 440 300)
      (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
          "the press on the master divider is the compositor's")
      (cf:inject-pointer-motion compositor 560 300)
      (let ((rects (rattoon:workspace-frame-rects group 0 0 800 600)))
        (ok (= 560 (fourth (first rects))) "the master column follows the pointer")
        (ok (= 240 (fourth (second rects))) "and the stack takes what is left"))
      (ok (<= 0.69 (rattoon:workspace-layout-setting group :master-ratio) 0.71)
          "the drag wrote the group's own setting, not the layout's")
      (cf:inject-pointer-button compositor :left :released)
      (ok (null (cf:compositor-grab compositor)) "the release ends the drag")
      (cf:inject-key compositor "Super_L" :released))))

(deftest super-drag-sets-a-scrolling-column-width
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group) (rattoon:make-layout :scrolling))
      (fake-window compositor)
      (fake-window compositor)
      (ok (= 2 (length (rattoon:scrolling-columns (rattoon:workspace-frames group))))
          "two windows are two columns")
      (ok (= 400 (fourth (first (rattoon:workspace-frame-rects group 0 0 800 600))))
          "each column takes the default share")
      (cf:inject-key compositor "Super_L" :pressed)
      ;; The focused column is the second, at the right half; the line between the two
      ;; columns is its left edge, at 400, and dragging it left widens the column.
      (cf:inject-pointer-motion compositor 400 300)
      (ok (eq t (cf:inject-pointer-button compositor :left :pressed)))
      (cf:inject-pointer-motion compositor 300 300)
      (ok (= 500 (rattoon:workspace-layout-setting group :column-width))
          "the drag wrote the width in pixels")
      (ok (= 500 (fourth (first (rattoon:workspace-frame-rects group 0 0 800 600))))
          "and the column is that wide")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released))))

;;; ---------------------------------------------------------------------------
;;; Column extents: a strip where a column is worth a third, or all of it
;;;
;;; The fractions are the configuration's (EXTENT-PRESETS, DEFAULT-EXTENT) and the choice
;;; is the columns', stored on its frames so it stays with the window the focus leaves.

(defun two-scrolling-columns (compositor &rest layout-options)
  "Give the current group a scrolling layout and map two windows as two columns.

COMPOSITOR is a headless session, and LAYOUT-OPTIONS are the layout's options.  Returns
the group and the frame of each column."
  (let ((group (rattoon:current-workspace compositor)))
    (setf (rattoon:workspace-layout group)
          (rattoon:make-layout :scrolling layout-options))
    (fake-window compositor)
    (fake-window compositor)
    (let ((frames (rattoon:container-frames (rattoon:workspace-frames group))))
      (values group (first frames) (second frames)))))

(deftest a-column-takes-the-extent-the-layout-names
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (multiple-value-bind (group) (two-scrolling-columns compositor :default-extent 1/3)
      (let ((rects (rattoon:workspace-frame-rects group 0 0 900 600)))
        (ok (= 2 (length rects)) "two windows are two columns")
        (ok (= 300 (fourth (first rects)))
            "a new column takes the default extent, a third of the region")
        (ok (= 300 (fourth (second rects))) "for every column that names none")
        (ok (and (= 0 (second (first rects)))
                 (= 300 (second (second rects))))
            "and both columns fit, so they lay out left to right from the edge")))))

(deftest a-column-s-own-extent-outranks-the-layout-s-default
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (multiple-value-bind (group first) (two-scrolling-columns compositor :default-extent 1/3)
      (setf (rattoon:frame-extent first) 2/3)
      (let ((rects (rattoon:workspace-frame-rects group 0 0 900 600)))
        (ok (= 600 (fourth (first rects)))
            "the column that chose two thirds keeps them")
        (ok (= 300 (fourth (second rects)))
            "while its neighbour still takes the default")
        (ok (= 600 (second (second rects)))
            "and the wide column is on the left, with the focused one beside it")))))

(deftest a-new-scrolling-column-opens-beside-the-one-before-it
  ;; A half-width column's strip fills the screen from the left: the first window takes
  ;; the left half, the second the right, and a third pushes the second left while the
  ;; first goes off the left edge (D248).
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-layout :scrolling (list :default-extent 1/2)))
      (multiple-value-bind (first) (fake-window compositor)
        (ok (= 0 (first (node-position first)))
            "the first window takes the left half")
        (multiple-value-bind (second) (fake-window compositor)
          (ok (and (= 0 (first (node-position first)))
                   (= 450 (first (node-position second))))
              "the second opens in the right half, beside the first")
          (multiple-value-bind (third) (fake-window compositor)
            (ok (and (= 0 (first (node-position second)))
                     (= 450 (first (node-position third))))
                "a third pushes the second to the left half and takes the right")
            (ok (= -450 (first (node-position first)))
                "and the first goes off the left edge")))))))

(deftest a-focus-change-scrolls-a-scrolling-strip
  ;; The strip's geometry follows the focus, so a focus change has to lay the group out:
  ;; the chrome is drawn from the layout's rectangles, so without the layout a new focus
  ;; moved the frames to the new offset and left the clients at the old one -- the
  ;; unfocused window drawn inside the focused frame, and an empty frame beside it (D247).
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (multiple-value-bind (group first-frame second-frame)
        (two-scrolling-columns compositor :default-extent 2/3)
      (let ((first (rattoon:frame-shown-client first-frame))
            (second (rattoon:frame-shown-client second-frame)))
        (ok (eq second (rattoon:workspace-focused group))
            "the second column starts focused")
        (ok (and (= 300 (first (node-position second)))
                 (= -300 (first (node-position first))))
            "so the strip is scrolled to put the second column at the right edge")
        (ok (eq first (rattoon:focus-window :direction :previous
                                            :compositor compositor))
            "moving the focus left lands on the first column")
        (ok (and (= 0 (first (node-position first)))
                 (= 600 (first (node-position second))))
            "and the windows move with the strip, not only their frames")))))

(deftest a-click-scrolls-a-scrolling-strip
  ;; A click focuses through the framework's click-to-focus, not a command, so the strip
  ;; is laid out where every press passes: the clicked column scrolls to the right edge
  ;; and its neighbour's window goes with it (D247).
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (multiple-value-bind (group first-frame second-frame)
        (two-scrolling-columns compositor :default-extent 2/3)
      (let ((first (rattoon:frame-shown-client first-frame))
            (second (rattoon:frame-shown-client second-frame)))
        (rattoon:focus-window :direction :previous :compositor compositor)
        (ok (and (= 0 (first (node-position first)))
                 (= 600 (first (node-position second))))
            "the first column is at the edge and the second is beside it")
        ;; The fake windows carry a 200x150 buffer, so the press lands inside the
        ;; second column's own pixels (600..800 x 0..150).
        (cf:inject-pointer-motion compositor 650 50)
        (cf:inject-pointer-button compositor :left :pressed)
        (cf:inject-pointer-button compositor :left :released)
        (ok (eq second (rattoon:workspace-focused group))
            "a click on the second column focuses it")
        (ok (and (= 300 (first (node-position second)))
                 (= -300 (first (node-position first))))
            "and the strip scrolls to put the clicked column at the right edge")))))

(deftest switching-a-workspace-to-floating-leaves-its-windows-where-they-are
  ;; Converting a tiling group into a floating one frees the windows; it must not move
  ;; them.  A tiling layout keeps no FRAME-RECT, so without recording the rectangles in
  ;; force the floating layout cascades every window from the corner (D249).
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (rattoon:set-layout :master :group group :compositor compositor)
      (fake-window compositor)
      (fake-window compositor)
      (fake-window compositor)
      (let ((before (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 1000 600))))
        (ok (eq :floating (rattoon:layout-name
                           (rattoon:set-layout :floating :group group
                                               :compositor compositor)))
            "the group now runs the floating layout")
        (ok (equal before
                   (mapcar #'rest (rattoon:workspace-frame-rects group 0 0 1000 600)))
            "and each window is still in the rectangle the master layout gave it")))))

(deftest a-raised-window-carries-its-decoration-with-it
  ;; Focusing a window raises its client node to the top of the stack.  Its background,
  ;; title and border have to travel with it: left behind, overlapping windows show one
  ;; frame's chrome around another frame's pixels (D249).
  (with-rattoon (compositor :width 1000 :height 600)
    (fake-window compositor)
    (let ((middle (fake-window compositor)))
      (fake-window compositor)
      (rattoon:apply-layout compositor)
      (let* ((group (rattoon:current-workspace compositor))
             (focused (rattoon:focus-window :direction :previous
                                            :compositor compositor)))
        (ok (eq middle focused) "the middle window takes the keyboard")
        (let* ((scene (cf:compositor-scene compositor))
               (children (scene:node-children (scene:scene-root scene)))
               (block-of
                 (lambda (frame)
                   (let* ((deco (rattoon::frame-decoration-nodes frame))
                          (client (rattoon::frame-shown-client frame)))
                     (mapcar (lambda (node) (position node children))
                             (append
                              (list (rattoon::frame-decoration-nodes-background deco)
                                    (rattoon::frame-decoration-nodes-bar-fill deco)
                                    (rattoon::frame-decoration-nodes-title deco)
                                    (rattoon::frame-decoration-nodes-previous-button deco)
                                    (rattoon::frame-decoration-nodes-next-button deco)
                                    (rattoon::frame-decoration-nodes-highlight deco))
                              (mapcar #'cdr (rattoon::frame-decoration-nodes-button-fills deco))
                              (mapcar #'cdr (rattoon::frame-decoration-nodes-button-glyphs deco))
                              (list (cf:surface-scene-node client)
                                    (rattoon::frame-decoration-nodes-outer-border deco)
                                    (rattoon::frame-decoration-nodes-border deco))))))))
          (dolist (frame (rattoon:container-frames
                          (rattoon:workspace-frames group)))
            (let ((block (funcall block-of frame)))
              (ok (and (every #'identity block)
                       (equal block
                              (loop for i from (first block) below (+ (first block) 15)
                                    collect i)))
                  "every frame's chrome and both border rings surround its client in the stack")))
          (let ((middle-client (cf:surface-scene-node middle)))
            (ok (> (position middle-client children)
                   (apply #'max
                          (loop for window in (rattoon:workspace-windows group)
                                unless (eq window middle)
                                  collect (position (cf:surface-scene-node window)
                                                    children))))
                "and the focused window's client is above the other clients")))))))

(deftest cycling-the-extent-steps-through-the-presets
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (multiple-value-bind (group first second)
        (two-scrolling-columns compositor :default-extent 1/3)
      (declare (ignore first))
      (ok (eq second (rattoon:scrolling-focused-frame group))
          "the second column has the focus, so it is the one that changes")
      (ok (= 0.5 (rattoon:cycle-extent :compositor compositor))
          "the next preset after the default third")
      (ok (= 450 (fourth (second (rattoon:workspace-frame-rects group 0 0 900 600))))
          "the column is half the region now")
      (ok (= (float 2/3) (rattoon:cycle-extent :compositor compositor)))
      (ok (= 1.0 (rattoon:cycle-extent :compositor compositor))
          "the whole region is the last preset")
      (ok (= 900 (fourth (second (rattoon:workspace-frame-rects group 0 0 900 600))))
          "and the column is as wide as the region")
      (ok (= (float 1/3) (rattoon:cycle-extent :compositor compositor))
          "and the next press wraps to the first")
      (ok (= (float 1) (rattoon:cycle-extent :direction :previous :compositor compositor))
          "stepping back from the first preset wraps to the last"))))

(deftest an-extent-can-be-chosen-outright
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (multiple-value-bind (group) (two-scrolling-columns compositor)
      (ok (= 0.25 (rattoon:set-extent 1/4 :compositor compositor)))
      (ok (= 225 (fourth (second (rattoon:workspace-frame-rects group 0 0 900 600))))
          "the focused column is the fraction it was given")
      (ok (= 2 (rattoon:set-extent 2 :compositor compositor)))
      (ok (= 1800 (fourth (second (rattoon:workspace-frame-rects group 0 0 900 600))))
          "a column may be wider than its region, up to four viewports")
      (ok (handler-case (progn (rattoon:set-extent 4.5 :compositor compositor) nil)
            (error () t))
          "a column wider than four viewports is refused")
      (ok (handler-case (progn (rattoon:set-extent 0 :compositor compositor) nil)
            (error () t))
          "and so is a column with no width at all"))))

(deftest a-layout-that-does-not-scroll-has-no-extent-to-cycle
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group) (rattoon:make-layout :master))
      (fake-window compositor)
      (ok (null (rattoon:cycle-extent :compositor compositor))
          "a master layout answers nothing rather than failing a key"))))

;;; ---------------------------------------------------------------------------
;;; A modifier and the wheel
;;;
;;; The binding is a key binding under a scroll's name, so the table, the reload diff and
;;; the command checker are the ones the key map already uses; what is new is that one
;;; gesture is one command, and that an ordinary scroll is still the client's.

(deftest a-modifier-and-the-wheel-is-a-command
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (let ((calls 0))
      (cf:add-keybinding compositor "ScrollDown" (lambda () (incf calls))
                         :modifiers input:+modifier-mod4+)
      (ok (null (cf:inject-pointer-axis compositor :vertical 120))
          "with no modifier the scroll belongs to the window")
      (ok (zerop calls))
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (eq t (cf:inject-pointer-axis compositor :vertical 120))
          "with the modifier it is the compositor's")
      (ok (= 1 calls) "and the command ran")
      (ok (eq t (cf:inject-pointer-axis compositor :vertical 120))
          "a second event in the same gesture is still consumed")
      (ok (= 1 calls) "but the command runs once per gesture")
      (setf (rattoon:compositor-scroll-binding-until compositor) 0d0)
      (ok (eq t (cf:inject-pointer-axis compositor :vertical 120)))
      (ok (= 2 calls) "once the cooldown is over, the next event is another step")
      (cf:inject-key compositor "Super_L" :released)
      (ok (null (cf:inject-pointer-axis compositor :horizontal 120))
          "a direction nothing is bound to is the client's"))))

(deftest the-wheel-s-direction-picks-the-binding
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (let ((seen '()))
      (setf (rattoon:compositor-scroll-binding-interval compositor) 0d0)
      (dolist (name '("ScrollUp" "ScrollDown" "ScrollLeft" "ScrollRight"))
        (cf:add-keybinding compositor name (lambda () (push name seen))
                           :modifiers input:+modifier-mod4+))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-axis compositor :vertical -120)
      (cf:inject-pointer-axis compositor :vertical 120)
      (cf:inject-pointer-axis compositor :horizontal -120)
      (cf:inject-pointer-axis compositor :horizontal 120)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '("ScrollRight" "ScrollLeft" "ScrollDown" "ScrollUp")
                 seen)
          "down and right are the positive axis values, as wl_pointer means them"))))

(deftest a-scroll-binding-can-switch-the-workspaces
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(define-key \"Super+ScrollDown\" (switch-workspace :next))
(define-key \"Super+ScrollUp\" (switch-workspace :previous))")
    (setf (rattoon:compositor-scroll-binding-interval compositor) 0d0)
    (ok (string= "1" (current-group-name compositor)))
    (cf:inject-key compositor "Super_L" :pressed)
    (cf:inject-pointer-axis compositor :vertical 120)
    (ok (string= "2" (current-group-name compositor))
        "a notch down shows the next group")
    (cf:inject-pointer-axis compositor :vertical -120)
    (ok (string= "1" (current-group-name compositor))
        "and a notch up the one before it")
    (cf:inject-key compositor "Super_L" :released)
    (cf:inject-pointer-axis compositor :vertical 120)
    (ok (string= "1" (current-group-name compositor))
        "while an ordinary scroll leaves the groups alone")))

(deftest a-config-binding-can-walk-the-windows
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((directory (make-test-directory))
           (path (merge-pathnames "bindings.lisp" directory)))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output :if-exists :supersede
                                          :if-does-not-exist :create)
               (write-string "(define-key \"Super+n\" (focus-window :direction :next))" stream))
             (multiple-value-bind (first-surface) (fake-window compositor)
               (multiple-value-bind (second-surface) (fake-window compositor)
                 (let ((group (rattoon:current-workspace compositor)))
                   (rattoon.init:load-config compositor path)
                   (ok (eq second-surface (rattoon:workspace-focused group))
                       "the second window has the keyboard")
                   (cf:inject-key compositor "Super_L" :pressed)
                   (ok (eq t (cf:inject-key compositor "n" :pressed))
                       "the binding consumed the key")
                   (cf:inject-key compositor "n" :released)
                   (cf:inject-key compositor "Super_L" :released)
                   (ok (eq first-surface (rattoon:workspace-focused group))
                       "and the command moved the focus to the other window")))))
        (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t))))))

(deftest a-key-can-widen-the-master-column
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group) (rattoon:make-layout :master))
      (fake-window compositor)
      (fake-window compositor)
      (ok (<= 0.54 (rattoon:adjust-master-ratio 0.1 :compositor compositor) 0.66)
          "the ratio moves by the delta")
      (ok (= 520 (fourth (first (rattoon:workspace-frame-rects group 0 0 800 600))))
          "and the master column is laid out wider")
      (ok (<= 0.09 (rattoon:adjust-master-ratio -0.9 :compositor compositor) 0.11)
          "a delta past the range clamps at 0.1")
      (ok (<= 0.09 (rattoon:workspace-layout-setting group :master-ratio) 0.11)
          "the value is the group's own setting"))))

(deftest a-key-can-widen-a-scrolling-column
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group) (rattoon:make-layout :scrolling))
      (fake-window compositor)
      (fake-window compositor)
      (ok (= 500 (rattoon:resize-column 100 :compositor compositor))
          "the default column width is half the region, plus the delta")
      (ok (= 500 (rattoon:workspace-layout-setting group :column-width))
          "stored as the group's own setting")
      (ok (= 100 (rattoon:resize-column -400 :compositor compositor))
          "and a narrow drag stops at a tenth of the region"))))

(deftest a-key-can-consume-and-expel-a-scrolling-column
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group) (rattoon:make-layout :scrolling))
      (fake-window compositor)
      (fake-window compositor)
      (ok (= 2 (length (rattoon:scrolling-columns (rattoon:workspace-frames group))))
          "two windows are two columns")
      (ok (rattoon:consume-frame :compositor compositor)
          "the focused column is consumed into the one before it")
      (let ((columns (rattoon:scrolling-columns (rattoon:workspace-frames group))))
        (ok (= 1 (length columns)) "the strip is one column now")
        (ok (= 2 (length (first columns))) "with both frames stacked in it"))
      (ok (rattoon:expel-frame :compositor compositor)
          "and the focused frame is expelled again")
      (ok (= 2 (length (rattoon:scrolling-columns (rattoon:workspace-frames group))))
          "back to two columns"))))

;;; ---------------------------------------------------------------------------
;;; Window rules, and a window that floats over its group
;;; ---------------------------------------------------------------------------
;;
;; A rule is matched when a window maps, and it decides where the window goes.  The
;; tests use the same faked toplevels as the placement tests, with the app id and title
;; a real client would set, because a rule that matches nothing is invisible and a rule
;; that matches the wrong window is the failure worth catching.

(defun apply-rule-config (compositor text)
  "Load TEXT as a configuration into COMPOSITOR and return COMPOSITOR."
  (let* ((directory (make-test-directory))
         (path (merge-pathnames "init.lisp" directory)))
    (unwind-protect
         (progn
           (with-open-file (stream path :direction :output :if-exists :supersede
                                        :if-does-not-exist :create)
             (write-string text stream))
           (rattoon.init:load-config compositor path))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(defun current-group-name (compositor)
  "The name of the workspace the focused output is showing."
  (and (rattoon:current-workspace compositor)
       (rattoon:workspace-name (rattoon:current-workspace compositor))))

(deftest a-rule-sends-a-window-to-the-workspace-it-names
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(define-workspace \"chat\" :output \"output-1\")
(add-window-rule :app-id \"chatty\" :workspace \"chat\")")
    (let ((output (rattoon:focused-output compositor)))
      (ok (eq (rattoon:output-workspace output "1")
              (rattoon:output-selection output))
          "workspace 1 has the keyboard before the launch")
      (multiple-value-bind (surface) (fake-window compositor :app-id "chatty")
        (ok (eq (rattoon:output-workspace output "chat")
                (rattoon:output-selection output))
            "the rule moved the window to the workspace it names")
        (ok (equal (list surface)
                   (rattoon:workspace-windows (rattoon:output-workspace output "chat")))
            "and into that named workspace")
        (ok (null (rattoon:workspace-windows (rattoon:output-workspace output "1")))
            "while the workspace that had the focus stayed empty")))))

(deftest a-rule-selects-a-workspace-by-positive-number
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"numbered\" :workspace 2)")
    (multiple-value-bind (surface) (fake-window compositor :app-id "numbered")
      (ok (string= "2" (current-group-name compositor))
          "the rule selects the workspace by its positive number")
      (ok (member surface
                  (rattoon:workspace-windows
                   (rattoon:workspace-named "2" compositor))
                  :test #'eq)
          "and puts the window there"))))

(deftest a-rule-names-the-workspace-a-window-joins
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor "(add-window-rule :app-id \"editor\" :workspace \"2\")")
    (multiple-value-bind (surface) (fake-window compositor :app-id "editor")
      (ok (string= "2" (current-group-name compositor))
          "the group the rule names is shown")
      (ok (member surface
                  (rattoon:workspace-windows
                   (rattoon:workspace-named "2" compositor))
                  :test #'eq)
          "and holds the window"))))

(deftest the-first-matching-rule-wins
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"editor\" :workspace \"2\")
(add-window-rule :title \"Save\" :workspace \"3\")")
    (fake-window compositor :app-id "editor" :title "Save")
    (ok (string= "2" (current-group-name compositor))
        "a window both rules name goes where the earlier one says")))

(deftest window-rules-match-regex-arrays-and-workspace-positions
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(add-window-rule :app-id '((:regex \"^firefox$\") \"chromium\" (:regex \"^steam_app_[0-9]+$\")) :workspace 2)
(add-window-rule :title '(:regex \"^save$\" :case-insensitive t) :workspace 3)")
    (fake-window compositor :app-id "firefox")
    (ok (string= "2" (current-group-name compositor))
        "a regex form in an app-id array sends the window to the integer workspace")
    (rattoon:switch-workspace "1" :compositor compositor)
    (fake-window compositor :app-id "firefox-esr")
    (ok (string= "1" (current-group-name compositor))
        "an anchored regex does not match a longer app id")
    (fake-window compositor :app-id "chromium")
    (ok (string= "2" (current-group-name compositor))
        "another array entry matches exactly")
    (rattoon:switch-workspace "1" :compositor compositor)
    (fake-window compositor :app-id "steam_app_42")
    (ok (string= "2" (current-group-name compositor))
        "a character class and plus quantifier match a numeric suffix")
    (rattoon:switch-workspace "1" :compositor compositor)
    (fake-window compositor :title "SAVE")
    (ok (string= "3" (current-group-name compositor))
        "a case-insensitive title regex matches across case")))

(deftest window-rules-match-tag-content-type-and-dialog-selectors
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (multiple-value-bind (parent parent-node parent-toplevel)
        (fake-window compositor :app-id "parent")
      (declare (ignore parent parent-node))
      (apply-rule-config compositor
                         "(add-window-rule :match '(:xdg-tag \"main\") :workspace \"2\")
(add-window-rule :match '(:content-type :video :is-dialog t) :workspace \"3\")
(add-window-rule :match '(:is-dialog t) :float t)")
      (multiple-value-bind (surface shell toplevel)
          (pending-window compositor :app-id "tagged")
        (declare (ignore surface))
        (setf (srv:xdg-toplevel-tag toplevel) "main")
        (srv:initial-toplevel-size shell surface)
        (ok (string= "2" (current-group-name compositor))
            "an xdg-toplevel-tag selector follows the client-set tag"))
      (rattoon:switch-workspace "1" :compositor compositor)
      (multiple-value-bind (surface shell toplevel)
          (pending-window compositor :app-id "video")
        (setf (srv:surface-content-type surface) :video
              (srv:xdg-toplevel-parent toplevel) parent-toplevel)
        (srv:initial-toplevel-size shell surface)
        (ok (string= "3" (current-group-name compositor))
            "a content-type and is-dialog selector place the window together"))
      (rattoon:switch-workspace "1" :compositor compositor)
      (let* ((group (rattoon:current-workspace compositor))
             (floating (length (rattoon:workspace-floating-frames group))))
        (multiple-value-bind (surface shell toplevel)
            (pending-window compositor :app-id "plain-dialog")
          (declare (ignore surface))
          (setf (srv:xdg-toplevel-parent toplevel) parent-toplevel)
          (srv:initial-toplevel-size shell surface)
          (ok (= (1+ floating)
                 (length (rattoon:workspace-floating-frames group)))
              "a parented toplevel matches is-dialog and floats")
          (ok (string= "1" (current-group-name compositor))
              "in the current workspace"))))))

(deftest window-rules-match-at-startup-and-previews-placement-destinations
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(add-window-rule :match '(:at-startup t) :workspace \"2\")")
    (fake-window compositor :app-id "early")
    (ok (string= "2" (current-group-name compositor))
        "at-startup matches during the session's first sixty seconds")
    (setf (rattoon::compositor-start-time compositor)
          (- (ffi:monotonic-seconds) 100))
    (rattoon:switch-workspace "1" :compositor compositor)
    (fake-window compositor :app-id "late")
    (ok (string= "1" (current-group-name compositor))
        "and stops matching once the first minute is past"))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(set-workspace-layout \"2\" :dwindle)
(add-window-rule :match '(:output \"output-1\" :workspace 2 :layout :dwindle)
                 :workspace \"2\" :float t)")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "matched")
      (declare (ignore node))
      (let ((group (rattoon:workspace-named "2" compositor)))
        (ok (string= "2" (current-group-name compositor))
            "the rule's destination is matched as workspace position 2")
        (ok (eq surface
                (rattoon:frame-shown-client
                 (first (rattoon:workspace-floating-frames group))))
            "and the rule's float key takes effect there")))))

(deftest window-rules-match-live-state-selectors
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "demo")
      (declare (ignore node))
      (labels ((matches-p (target match)
                 (let ((rule (rattoon::normalize-window-rule-options
                              (list :match match))))
                   (rattoon::rule-matches-p rule target :compositor compositor)))
               (frame-of (target)
                 (rattoon:window-frame target compositor)))
        (ok (matches-p surface '(:is-focused t))
            "the focused window matches :is-focused")
        (ok (matches-p surface '(:is-alone t))
            "a lone tiled window matches :is-alone")
        (ok (matches-p surface '(:is-only-window t))
            "and :is-only-window when nothing else is on its workspace")
        (let ((frame (frame-of surface)))
          (rattoon::set-frame-maximized frame t compositor)
          (ok (matches-p surface '(:is-maximized t))
              "maximized matches :is-maximized")
          (ok (not (matches-p surface '(:is-maximized-to-edges t)))
              "and not :is-maximized-to-edges until edges are chosen")
          (rattoon::set-frame-maximized frame t compositor t)
          (ok (matches-p surface '(:is-maximized-to-edges t))
              "edges maximize matches :is-maximized-to-edges")
          (rattoon::set-frame-maximized frame nil compositor)
          (ok (not (matches-p surface '(:is-maximized t)))
              "restoring clears :is-maximized"))
        (ok (srv:toplevel-fullscreen-requested surface toplevel nil)
            "the window can go fullscreen")
        (ok (matches-p surface '(:is-fullscreen t))
            "fullscreen matches :is-fullscreen")
        (srv:unset-toplevel-fullscreen toplevel)
        (srv:toplevel-fullscreen-ended surface toplevel)
        (ok (not (matches-p surface '(:is-fullscreen t)))
            "leaving fullscreen clears :is-fullscreen")
        (apply-rule-config compositor "(add-window-rule :app-id \"float\" :float t)")
        (multiple-value-bind (floating floating-node)
            (fake-window compositor :app-id "float")
          (declare (ignore floating-node))
          (ok (matches-p floating '(:is-floating t))
              "a floating window matches :is-floating")
          (ok (matches-p floating '(:is-focused t))
              "the new floating window is focused")
          (ok (not (matches-p surface '(:is-focused t)))
              "while the previous window is no longer focused")
          (ok (matches-p surface '(:is-alone t))
              "floating windows do not stop the tiled window being alone")
          (ok (not (matches-p surface '(:is-only-window t)))
              "but do mean it is no longer the only window")
          (rattoon:move-window-to-scratchpad compositor)
          (ok (matches-p floating '(:is-scratchpad t))
              "moving the focused window to the scratchpad matches :is-scratchpad"))))))

(deftest window-rule-live-selectors-follow-focus-change
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (first first-node)
        (fake-window compositor :app-id "one")
      (declare (ignore first-node))
      (apply-rule-config compositor
                         "(add-window-rule :match '(:is-focused t) :opacity 0.5)")
      (ok (= 0.5d0 (rattoon::window-rule-opacity first compositor))
          "the focused window gets the rule's opacity")
      (multiple-value-bind (second second-node)
          (fake-window compositor :app-id "two")
        (declare (ignore second-node))
        (ok (= 1d0 (rattoon::window-rule-opacity first compositor))
            "after focus moves the old window no longer matches")
        (ok (= 0.5d0 (rattoon::window-rule-opacity second compositor))
            "and the new focused window does")))))

(deftest window-rule-floating-fraction-anchor-and-parent-attachment
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"frac\" :float t
  :size-fraction '(:width 1/2 :height 3/5) :position '(:anchor :center))")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "frac")
      (declare (ignore surface node))
      (let ((frame (first (rattoon:workspace-floating-frames
                           (rattoon:current-workspace compositor)))))
        (ok (equal '(200 120 400 360) (rattoon:frame-rect frame))
            "a fractional size is centred in the region")))
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"anchor\" :float t :size '(200 100)
  :size-fraction '(:width 1/2 :height 3/5)
  :position '(:anchor :bottom-right :x 10 :y 20))")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "anchor")
      (declare (ignore node))
      (let ((frame (find-if (lambda (candidate)
                              (eq surface
                                  (rattoon:frame-shown-client candidate)))
                            (rattoon:workspace-floating-frames
                             (rattoon:current-workspace compositor)))))
        (ok (equal '(590 480 200 100) (rattoon:frame-rect frame))
            "pixel size wins over the fraction and bottom-right anchors inward")))
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"parent\" :workspace \"2\")
(add-window-rule :app-id \"child\" :attach-to-parent t :workspace \"3\")")
    (multiple-value-bind (parent parent-node parent-toplevel)
        (fake-window compositor :app-id "parent")
      (declare (ignore parent parent-node))
      (multiple-value-bind (child shell child-toplevel)
          (pending-window compositor :app-id "child")
        (setf (srv:xdg-toplevel-parent child-toplevel) parent-toplevel)
        (srv:initial-toplevel-size shell child)
        (multiple-value-bind (group frame)
            (rattoon::window-context child compositor)
          (declare (ignore frame))
          (ok (string= "2" (rattoon:workspace-name group))
              "a child attaches to its parent's workspace instead of the rule's workspace"))))))

(deftest window-rule-placement-opens-maximized-fullscreen-and-unfocused
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (first first-node first-toplevel)
        (fake-window compositor :app-id "first")
      (declare (ignore first-node first-toplevel))
      (rattoon:apply-layout compositor)
      (let ((group (rattoon:current-workspace compositor)))
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"quiet\" :focused nil)
(add-window-rule :app-id \"big\" :maximize t)
(add-window-rule :app-id \"edge\" :maximize-to-edges t)
(add-window-rule :app-id \"full\" :fullscreen t)")
        (fake-window compositor :app-id "quiet")
        (ok (eq first (rattoon:workspace-focused group))
            ":focused nil leaves the keyboard where it was")
        (multiple-value-bind (big big-node big-toplevel)
            (fake-window compositor :app-id "big")
          (declare (ignore big-node))
          (let ((frame (rattoon:window-frame big compositor)))
            (ok (rattoon:frame-maximized-p frame)
                "a maximize rule maximizes the frame")
            (ok (not (rattoon:frame-maximize-to-edges-p frame))
                "in the layout's column, not to the edges")
            (ok (member xdg:+xdg-toplevel-state-maximized+
                        (third (first (configure-shapes big-toplevel))))
                "and configures the client maximized")))
        (multiple-value-bind (edge edge-node)
            (fake-window compositor :app-id "edge")
          (declare (ignore edge-node))
          (let ((frame (rattoon:window-frame edge compositor)))
            (ok (and (rattoon:frame-maximized-p frame)
                     (rattoon:frame-maximize-to-edges-p frame))
                "maximize-to-edges sets both flags")))
        (multiple-value-bind (full full-node full-toplevel)
            (fake-window compositor :app-id "full")
          (declare (ignore full-node))
          (ok (srv:xdg-toplevel-fullscreen-p full-toplevel)
              "a fullscreen rule configures the client fullscreen")
          (ok (rattoon::frame-fullscreen-p
               (rattoon:window-frame full compositor))
              "and the frame is fullscreen for the layout")
          (ok (member xdg:+xdg-toplevel-state-fullscreen+
                      (third (first (configure-shapes full-toplevel))))
              "with the fullscreen state in its newest configure"))))))

(deftest window-rule-reapply-applies-new-placement-keys
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (editor editor-node editor-toplevel)
        (fake-window compositor :app-id "editor")
      (declare (ignore editor-node editor-toplevel))
      (let* ((group (rattoon:current-workspace compositor))
             (frame (rattoon:window-frame editor compositor)))
        (ok (not (member frame (rattoon:workspace-floating-frames group)
                         :test #'eq))
            "the window starts tiled")
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"editor\" :float t
  :size-fraction '(1/3 1/4) :maximize t :reapply t)")
        (let ((new-frame (rattoon:window-frame editor compositor)))
          (ok (member new-frame (rattoon:workspace-floating-frames group)
                      :test #'eq)
              ":reapply floats the existing window")
          (ok (equal '(267 150)
                     (list (third (rattoon:frame-rect new-frame))
                           (fourth (rattoon:frame-rect new-frame))))
              "applies the fractional size")
          (ok (rattoon:frame-maximized-p new-frame)
              "and applies the maximize flag"))))))

(deftest window-rule-scrolling-extent-column-and-display
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-default-layout :scrolling)
(add-window-rule :app-id \"wide\" :scrolling-extent 1/2)
(add-window-rule :app-id \"double\" :scrolling-extent 2)
(add-window-rule :app-id \"pixel\" :scrolling-extent-px 300)
(add-window-rule :app-id \"low\" :scrolling-column \"web\" :scrolling-column-order 20)
(add-window-rule :app-id \"high\" :scrolling-column \"web\" :scrolling-column-order 10)
(add-window-rule :app-id \"tabs\" :scrolling-column \"web\" :column-display :tabbed)")
    (flet ((spawn-window (id)
             (multiple-value-bind (surface node)
                 (fake-window compositor :app-id id)
               (declare (ignore node))
               (values surface (rattoon:window-frame surface compositor)))))
      (multiple-value-bind (wide wide-frame)
          (spawn-window "wide")
        (declare (ignore wide))
        (ok (= 1/2 (rattoon:frame-extent wide-frame))
            "a scrolling-extent rule sets the column fraction")
        (let ((rect (find wide-frame
                          (rattoon:workspace-frame-rects
                           (rattoon:current-workspace compositor) 0 0 800 600)
                          :key #'first)))
          (ok (= 400 (fourth rect))
              "which gives the column half the region")))
      (multiple-value-bind (double double-frame)
          (spawn-window "double")
        (declare (ignore double))
        (ok (= 2 (rattoon:frame-extent double-frame))
            "a scrolling extent above one is kept on the column")
        (let ((rect (find double-frame
                          (rattoon:workspace-frame-rects
                           (rattoon:current-workspace compositor) 0 0 800 600)
                          :key #'first)))
          (ok (= 1600 (fourth rect))
              "and the scrolling layout lets the column span two viewports")))
      (multiple-value-bind (pixel pixel-frame)
          (spawn-window "pixel")
        (declare (ignore pixel))
        (ok (= 300 (rattoon::frame-extent-pixels pixel-frame))
            "a scrolling-extent-px rule sets the pixel width")
        (let ((rect (find pixel-frame
                          (rattoon:workspace-frame-rects
                           (rattoon:current-workspace compositor) 0 0 800 600)
                          :key #'first)))
          (ok (= 300 (fourth rect))
              "and the layout uses it")))
      (multiple-value-bind (low low-frame)
          (spawn-window "low")
        (declare (ignore low low-frame))
        (multiple-value-bind (high high-frame)
            (spawn-window "high")
          (declare (ignore high high-frame))
          (let* ((group (rattoon:current-workspace compositor))
                 (columns (rattoon::scrolling-columns (rattoon:workspace-frames group)))
                 (web (find-if (lambda (column)
                                 (rattoon::scrolling-column-name-p column "web"))
                               columns)))
            (ok (= 4 (length columns))
                "windows naming one scrolling column share a column")
            (ok (= 2 (length web))
                "which holds both frames")
            (ok (equal '(10 20)
                       (mapcar #'rattoon::frame-column-order web))
                "ordered by the column-order key")
            (multiple-value-bind (tabs tabs-frame)
                (spawn-window "tabs")
              (declare (ignore tabs-frame))
              (let* ((web (find-if (lambda (column)
                                     (rattoon::scrolling-column-name-p column "web"))
                                   (rattoon::scrolling-columns
                                    (rattoon:workspace-frames group))))
                     (target (first web)))
                (ok (= 2 (length web))
                    "a tabbed column still has one frame")
                (ok (member tabs (rattoon:frame-stack target) :test #'eq)
                    "and the new window is a tab in it")))))))))

(deftest window-rule-appearance-controls-blur-optimized-and-dim-behind
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-add-node scene (scene:make-rect-node 800 600 #xFFFFFFFF)
                            :x 0 :y 0))
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-blur :enabled t :radius 8 :optimized t)
(set-decoration :border-width 0 :bar :never :radius 0 :blur 0)
(add-window-rule :app-id \"dim\" :float t :size '(200 100)
  :position '(:anchor :top-left :x 0 :y 0)
  :blur t :blur-optimized nil :dim-behind 1/2
  :decoration '(:background-active \"#ff0000\" :background-inactive \"#ff0000\"))
(add-window-rule :app-id \"dim2\" :float t :size '(100 80)
  :position '(:anchor :top-left :x 600 :y 400)
  :dim-behind 1/2)
(add-window-rule :app-id \"sharp\" :float t :size '(100 80)
  :position '(:anchor :top-left :x 650 :y 450)
  :blur nil)")
    (multiple-value-bind (dim-surface dim-node)
        (fake-window compositor :app-id "dim" :width 200 :height 100)
      (declare (ignore dim-node))
      (let* ((frame (rattoon:window-frame dim-surface compositor))
             (nodes (rattoon:frame-decoration-nodes frame))
             (dim-node (rattoon::frame-decoration-nodes-dim-behind nodes))
             (background (rattoon::frame-decoration-nodes-background nodes))
             (scene (cf:compositor-scene compositor))
             (one-dim 0))
        (ok (scene:node-visible-p dim-node)
            "a :dim-behind rule shows the frame's dim rect")
        (ok (equal '(0 0 800 600)
                   (list (scene:node-x dim-node) (scene:node-y dim-node)
                         (scene:node-width dim-node) (scene:node-height dim-node)))
            "the rect covers the frame's whole output")
        (ok (not (scene:node-hit-test-p dim-node))
            "and does not take pointer input")
        (ok (= #x80000000 (scene:rect-node-color dim-node))
            "half dimming is a half-alpha black rect")
        (let ((children (scene:node-children (scene:scene-root scene))))
          (ok (< (position dim-node children) (position background children))
              "the dim rect draws below the frame background"))
        (ok (= 8 (scene:rect-node-blur background))
            ":blur t restores the session radius over the decoration's zero")
        (ok (eq nil (getf (scene:rect-node-blur-options background) :optimized))
            ":blur-optimized nil is forwarded in the background blur options")
        (cf:inject-pointer-motion compositor 750 550)
        (cf:render-frame compositor)
        (let ((inside (cf:frame-pixel compositor 100 50))
              (outside (cf:frame-pixel compositor 300 200)))
          (ok (= #xFFFF0000 inside)
              "the window's own background draws at full colour over the dim rect")
          (setf one-dim (ldb (byte 8 16) outside))
          (ok (< 100 one-dim 160)
              "content below the window is darkened"))
        (multiple-value-bind (dim2-surface dim2-node)
            (fake-window compositor :app-id "dim2" :width 100 :height 80)
          (declare (ignore dim2-surface dim2-node))
          (rattoon:apply-layout compositor)
          (cf:render-frame compositor)
          (let ((stacked (ldb (byte 8 16) (cf:frame-pixel compositor 300 200))))
            (ok (< stacked one-dim)
                "two dim-behind windows stack their darkening")))
        (rattoon:overview-show compositor)
        (ok (not (scene:node-visible-p dim-node))
            "the overview suppresses :dim-behind")
        (rattoon:overview-hide compositor)
        (ok (scene:node-visible-p dim-node)
            "and closing it restores the dim rect")
        (multiple-value-bind (sharp-surface sharp-node)
            (fake-window compositor :app-id "sharp" :width 100 :height 80)
          (declare (ignore sharp-surface sharp-node))
          (rattoon:apply-layout compositor)
          (let* ((sharp-frame (rattoon:window-frame sharp-surface compositor))
                 (sharp-nodes (rattoon:frame-decoration-nodes sharp-frame))
                 (sharp-bg (rattoon::frame-decoration-nodes-background sharp-nodes)))
            (ok (zerop (scene:rect-node-blur sharp-bg))
                "a rule's :blur nil turns backdrop blur off")))
        (apply-rule-config compositor
                           "(set-blur :enabled t :radius 8)
(set-decoration :border-width 0 :bar :never)")
        (rattoon:apply-layout compositor)
        (ok (not (scene:node-visible-p dim-node))
            "a reload without the rule hides the dim rect")))))

(deftest window-rule-blur-client-requests-and-popups
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-blur :enabled t :radius 8 :client-requests t :optimized t)
(set-decoration :border-width 0 :bar :never :blur 0)
(add-window-rule :app-id \"menu\" :blur-popups t :blur-optimized nil
  :blur-ignore-alpha 0.25 :decoration '(:blur 6))
(add-window-rule :app-id \"quiet\" :blur-client-requests nil)")
    (multiple-value-bind (menu-surface menu-node)
        (fake-window compositor :app-id "menu")
      (declare (ignore menu-node))
      (multiple-value-bind (popup-surface popup-node)
          (fake-popup compositor menu-surface)
        (rattoon::sync-surface-client-blur compositor popup-surface)
        (ok (= 6 (scene:buffer-node-blur popup-node))
            "a :blur-popups rule blurs the popup with the window's radius")
        (ok (scene:buffer-node-blur-whole-p popup-node)
            "over the popup's whole rectangle")
        (ok (eq nil (getf (scene:buffer-node-blur-options popup-node) :optimized))
            "with the rule's :blur-optimized override")
        (ok (< (abs (- 0.25d0 (scene:buffer-node-blur-alpha-threshold popup-node)))
               1d-6)
            "and the rule's :blur-ignore-alpha threshold")))
    (multiple-value-bind (quiet-surface quiet-node)
        (fake-window compositor :app-id "quiet")
      (setf (srv:surface-background-effect-region quiet-surface) '((0 0 200 150)))
      (rattoon::sync-surface-client-blur compositor quiet-surface)
      (ok (zerop (scene:buffer-node-blur quiet-node))
          ":blur-client-requests nil ignores the window's client blur request")
      (ok (not (scene:buffer-node-blur-whole-p quiet-node)))
      (ok (zerop (scene:buffer-node-blur-alpha-threshold quiet-node))
          "and a window without the key has no alpha threshold")
      (multiple-value-bind (quiet-popup quiet-popup-node)
          (fake-popup compositor quiet-surface)
        (setf (srv:surface-background-effect-region quiet-popup) '((0 0 50 50)))
        (rattoon::sync-surface-client-blur compositor quiet-popup)
        (ok (zerop (scene:buffer-node-blur quiet-popup-node))
            "and its popup inherits the window's refusal")))
    (apply-rule-config compositor
                       "(set-blur :enabled t :radius 8 :client-requests nil :optimized t)
(set-decoration :border-width 0 :bar :never :blur 0)
(add-window-rule :app-id \"allowed\" :blur-client-requests t
                 :blur-optimized nil)")
    (ok (= srv:+background-effect-capability-blur+
           (srv:display-background-effect-capabilities
            (cf:compositor-display compositor)))
        "a rule allowing client requests advertises the blur capability")
    (multiple-value-bind (allowed-surface allowed-node)
        (fake-window compositor :app-id "allowed")
      (setf (srv:surface-background-effect-region allowed-surface) '((0 0 200 150)))
      (rattoon::sync-surface-client-blur compositor allowed-surface)
      (ok (= 8 (scene:buffer-node-blur allowed-node))
          "the rule re-enables client blur requests against the global policy")
      (ok (eq nil (getf (scene:buffer-node-blur-options allowed-node) :optimized))
          "and forwards the rule's optimized override"))))

(deftest window-rule-blur-ignore-alpha-masks-frame-blur
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFFFFFFFF))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFF000000)
                                    :x 400 :y 0))
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-blur :enabled t :radius 8 :client-requests t)
(set-decoration :border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0)
(add-window-rule :app-id \"alpha\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 300 :y 200)
  :blur t :blur-ignore-alpha 0.2)")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "alpha" :width 200 :height 150)
      (declare (ignore node))
      (let ((buffer (srv:surface-current-buffer surface)))
        (fill-mapped-buffer-rect buffer 0 0 200 75 #x40000000))
      (rattoon:apply-layout compositor)
      (cf:inject-pointer-motion compositor 750 550)
      (cf:render-frame compositor)
      (let ((blurred (cf:frame-pixel compositor 395 230))
            (sharp (cf:frame-pixel compositor 395 320)))
        (ok (not (= #xFFFFFFFF blurred))
            "where the content is opaque enough the backdrop edge is blurred")
        (ok (not (= #xFF000000 blurred))
            "and the black side bleeds into it")
        (ok (= #xFFFFFFFF sharp)
            "where the content is more transparent than the threshold blur is skipped"))
      (let* ((frame (rattoon:window-frame surface compositor))
             (background (rattoon::frame-decoration-nodes-background
                          (rattoon:frame-decoration-nodes frame)))
             (scene (cf:compositor-scene compositor))
             (item (find background (scene:scene-draw-list scene)
                         :key #'scene:draw-item-node)))
        (ok (< (abs (- 0.2d0 (scene:rect-node-blur-mask-threshold background)))
               1d-6)
            "the frame background carries the rule's alpha threshold")
        (ok (scene:draw-item-blur-mask item)
            "and its draw item carries a blur mask")
        (when (scene:draw-item-blur-mask item)
          (let* ((mask (scene:draw-item-blur-mask item))
                 (octets (cf.render.pixman::blur-mask-coverage-octets
                          mask 300 200 200 150)))
            (ok (equal '(300 200 200 150)
                       (list (cf.render:blur-mask-x mask)
                             (cf.render:blur-mask-y mask)
                             (cf.render:blur-mask-width mask)
                             (cf.render:blur-mask-height mask)))
                (format nil "the mask maps the client buffer, got ~S"
                        (list (cf.render:blur-mask-x mask)
                              (cf.render:blur-mask-y mask)
                              (cf.render:blur-mask-width mask)
                              (cf.render:blur-mask-height mask))))
            (ok octets "the mask octets exist")
            (when octets
              (ok (plusp (aref octets (+ (* 30 200) 95)))
                  "content above the threshold keeps the blur")
              (ok (zerop (aref octets (+ (* 120 200) 95)))
                  "content below the threshold skips the blur"))))))))
(deftest window-rule-backdrop-effect-warps-the-backdrop-and-popups
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFFFFFFFF))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFF000000)
                                    :x 400 :y 0))
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :outer-border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0)
(define-effect :test-shift-right
  :pixel (lambda (u v progress width height)
           (declare (ignore progress width height))
           (values (+ u 0.25d0) v)))
(add-window-rule :app-id \"back\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 300 :y 200)
  :blur nil :backdrop-effect :test-shift-right)")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "back" :width 200 :height 150)
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (background (rattoon::frame-decoration-nodes-background
                          (rattoon:frame-decoration-nodes frame))))
        (ok (eq :test-shift-right (scene:rect-node-backdrop-effect background))
            "a backdrop-effect rule marks the frame background with the effect"))
      (multiple-value-bind (popup popup-node)
          (fake-popup compositor surface)
        (rattoon::sync-surface-rule-effect compositor popup)
        (ok (eq :test-shift-right (scene:buffer-node-backdrop-effect popup-node))
            "a popup inherits the window's backdrop effect behind its rectangle")))
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 750 550)
    (cf:render-frame compositor)
    (ok (= #xFFFFFFFF (cf:frame-pixel compositor 250 250))
        "the backdrop outside the window is unchanged")
    (ok (= #xFF000000 (cf:frame-pixel compositor 380 250))
        "the window backdrop is warped (white area samples the black side)")
    (ok (= #xFF000000 (cf:frame-pixel compositor 450 250))
        "the black side stays black after the warp")
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :outer-border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0)
(define-effect :test-shift-right
  :pixel (lambda (u v progress width height)
           (declare (ignore progress width height))
           (values (+ u 0.25d0) v)))
(add-window-rule :app-id \"back\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 300 :y 200)
  :blur nil :backdrop-effect :off)")
    (rattoon:apply-layout compositor)
    (let* ((surface (find-if (lambda (window)
                               (string= "back" (or (srv:xdg-toplevel-app-id
                                                    (srv:xdg-surface-role
                                                     (srv:surface-shell-surface window)))
                                                   "")))
                             (rattoon::compositor-windows compositor)))
           (frame (rattoon:window-frame surface compositor))
           (background (rattoon::frame-decoration-nodes-background
                        (rattoon:frame-decoration-nodes frame))))
      (ok (null (scene:rect-node-backdrop-effect background))
          "a reload with :backdrop-effect :off clears the background effect"))
    (cf:render-frame compositor)
    (ok (= #xFFFFFFFF (cf:frame-pixel compositor 380 250))
        "with the effect off the white backdrop shows again")))

(deftest window-rule-window-effect-warps-client-content
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-place-node-below scene (scene:make-rect-node 800 600 #xFF202020)))
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :outer-border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0)
(define-effect :test-shift-right
  :pixel (lambda (u v progress width height)
           (declare (ignore progress width height))
           (values (+ u 0.25d0) v)))
(add-window-rule :app-id \"fx\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 300 :y 200)
  :window-effect :test-shift-right)")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "fx" :width 200 :height 150)
      (let ((buffer (srv:surface-current-buffer surface)))
        (fill-mapped-buffer-rect buffer 0 0 100 150 #xFFFFFFFF)
        (fill-mapped-buffer-rect buffer 100 0 100 150 #xFF000000))
      (rattoon:apply-layout compositor)
      (ok (eq :test-shift-right (scene:node-rule-effect node))
          "a window-effect rule sets the client node's resting effect")
      (let* ((item (find node (scene:scene-draw-list
                               (cf:compositor-scene compositor))
                         :key #'scene:draw-item-node)))
        (ok (eq :test-shift-right (scene:draw-item-effect item))
            "and the draw item carries it"))
      (cf:inject-pointer-motion compositor 750 550)
      (cf:render-frame compositor)
      (ok (= #xFF000000 (cf:frame-pixel compositor 380 275))
          "the client picture is warped (white left side samples the black side)")
      (ok (= #xFF202020 (cf:frame-pixel compositor 250 275))
          "the area outside the window is untouched"))))

(deftest window-rule-window-effect-yields-to-a-transition-and-returns
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :outer-border-width 0 :bar :never :radius 0)
(set-animations :windows-in '(:style :fade :effect :wave :duration 0.2
                              :curve :linear))
(add-window-rule :app-id \"fx\" :float t :window-effect :pixelate)")
        (multiple-value-bind (surface node)
            (fake-window compositor :app-id "fx")
          (declare (ignore surface))
          (ok (eq :wave (scene:node-effect node))
              "the opening transition owns the node's effect while it runs")
          (let ((item (find node (scene:scene-draw-list
                                  (cf:compositor-scene compositor))
                            :key #'scene:draw-item-node)))
            (ok (eq :wave (scene:draw-item-effect item))
                "so the transition effect draws instead of the rule's"))
          (setf now 0.1d0)
          (rattoon::tick-animations compositor :now now)
          (ok (eq :wave (scene:node-effect node))
              "mid transition the animation effect is still active")
          (setf now 0.3d0)
          (rattoon::tick-animations compositor :now now)
          (ok (null (scene:node-effect node))
              "when the transition ends its effect slot is clear")
          (ok (eq :pixelate (scene:node-rule-effect node))
              "and the rule's resting effect is still set")
          (let ((item (find node (scene:scene-draw-list
                                  (cf:compositor-scene compositor))
                            :key #'scene:draw-item-node)))
            (ok (eq :pixelate (scene:draw-item-effect item))
                "so the rule's effect draws again")))))))

(deftest window-rule-border-effect-follows-focus-and-decorations
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-place-node-below scene (scene:make-rect-node 800 600 #xFFFFFFFF)))
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 4 :outer-border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0
  :border-active \"#ff0000\" :border-inactive \"#00ff00\")
(define-effect :test-centre
  :pixel (lambda (u v progress width height)
           (declare (ignore u v progress width height))
           (values 0.5d0 0.5d0)))
(add-window-rule :app-id \"border\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 100 :y 100)
  :border-effect :test-centre)
(add-window-rule :app-id \"other\" :float t :size '(100 100)
  :position '(:anchor :top-left :x 500 :y 100))")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "border" :width 200 :height 150)
      (declare (ignore node))
      (rattoon:focus-change (rattoon:current-workspace compositor)
                            surface compositor)
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (border (rattoon::frame-decoration-nodes-border
                      (rattoon:frame-decoration-nodes frame))))
        (ok (eq :test-centre (scene:rect-node-shape-effect border))
            "a focused window's border carries the rule's effect"))
      (cf:render-frame compositor)
      (ok (= #xFFFFFFFF (cf:frame-pixel compositor 150 102))
          "the border ring is warped away to transparent (background shows through)")
      (multiple-value-bind (other other-node)
          (fake-window compositor :app-id "other" :width 100 :height 100)
        (declare (ignore other-node))
        (rattoon:focus-change (rattoon:current-workspace compositor)
                              other compositor)
        (rattoon:apply-layout compositor)
        (let* ((frame (rattoon:window-frame surface compositor))
               (border (rattoon::frame-decoration-nodes-border
                        (rattoon:frame-decoration-nodes frame))))
          (ok (not (rattoon::frame-decoration-nodes-active
                    (rattoon:frame-decoration-nodes frame)))
              "focus has moved to the other window")
          (ok (null (scene:rect-node-shape-effect border))
              "an unfocused window does not get the border effect by default"))
        (cf:render-frame compositor)
        (ok (= #xFF00FF00 (cf:frame-pixel compositor 150 102))
            "so the unfocused border draws its plain colour"))
      (apply-rule-config compositor
                         "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 4 :outer-border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0
  :border-active \"#ff0000\" :border-inactive \"#00ff00\")
(define-effect :test-centre
  :pixel (lambda (u v progress width height)
           (declare (ignore u v progress width height))
           (values 0.5d0 0.5d0)))
(add-window-rule :app-id \"border\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 100 :y 100)
  :border-effect :test-centre :border-effect-unfocused t)
(add-window-rule :app-id \"other\" :float t :size '(100 100)
  :position '(:anchor :top-left :x 500 :y 100))")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (border (rattoon::frame-decoration-nodes-border
                      (rattoon:frame-decoration-nodes frame))))
        (ok (eq :test-centre (scene:rect-node-shape-effect border))
            ":border-effect-unfocused t keeps the effect on an unfocused border"))
      (cf:render-frame compositor)
      (ok (= #xFFFFFFFF (cf:frame-pixel compositor 150 102))
          "and the unfocused border draws the warped ring")
      (apply-rule-config compositor
                         "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 4 :outer-border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\" :blur 0
  :border-active \"#ff0000\" :border-inactive \"#00ff00\")
(add-window-rule :app-id \"border\" :float t :size '(200 150)
  :position '(:anchor :top-left :x 100 :y 100)
  :border-effect :off)
(add-window-rule :app-id \"other\" :float t :size '(100 100)
  :position '(:anchor :top-left :x 500 :y 100))")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (border (rattoon::frame-decoration-nodes-border
                      (rattoon:frame-decoration-nodes frame))))
        (ok (null (scene:rect-node-shape-effect border))
            "a reload with :border-effect :off clears the border effect")))))

(deftest window-rule-pinned-floats-and-stays-above-normal-windows
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :match '(:is-pinned t) :opacity 0.5)
(add-window-rule :app-id \"pin\" :pinned t :size '(300 300)
  :position '(:anchor :top-left :x 100 :y 100))
(add-window-rule :app-id \"normal\" :float t :size '(300 300)
  :position '(:anchor :top-left :x 150 :y 150))")
    (multiple-value-bind (normal normal-node)
        (fake-window compositor :app-id "normal" :width 300 :height 300)
      (multiple-value-bind (pin pin-node)
          (fake-window compositor :app-id "pin" :width 300 :height 300)
        (let* ((group (rattoon:current-workspace compositor))
               (normal-frame (rattoon:window-frame normal compositor))
               (pin-frame (rattoon:window-frame pin compositor)))
          (ok (member pin-frame (rattoon:workspace-floating-frames group) :test #'eq)
              "a :pinned t rule opens the window floating")
          (ok (rattoon:frame-pinned-p pin-frame)
              "and marks its frame pinned")
          (ok (not (eq normal-frame pin-frame))
              "the pinned window has its own frame")
          (ok (< (abs (- 0.5d0 (rattoon::window-rule-opacity pin compositor)))
                 1d-6)
              "the live :is-pinned selector matches the pinned window")
          (ok (= 1d0 (rattoon::window-rule-opacity normal compositor))
              "and does not match a normal window")
          (ok (rattoon::rule-live-state-p
               :is-only-window normal compositor
               (rattoon::window-membership-context normal compositor))
              "a pinned sibling does not count for :is-only-window")
          (ok (not (rattoon::rule-live-state-p
                    :is-only-window pin compositor
                    (rattoon::window-membership-context pin compositor)))
              "and a pinned window is not itself the only window")
          ;; Raise the normal window and settle; the pinned window must come back on top
          ;; with its chrome, not stay buried under the window just focused.
          (let ((node (cf:surface-scene-node normal)))
            (when node (cf:raise-window-with-popups compositor node)))
          (rattoon:apply-layout compositor)
          (let* ((scene (cf:compositor-scene compositor))
                 (children (scene:node-children (scene:scene-root scene)))
                 (normal-bg (rattoon::frame-decoration-nodes-background
                             (rattoon:frame-decoration-nodes normal-frame)))
                 (pin-bg (rattoon::frame-decoration-nodes-background
                          (rattoon:frame-decoration-nodes pin-frame))))
            (ok (> (position pin-node children) (position normal-node children))
                "the pinned client node stays above a raised normal window")
            (ok (> (position pin-bg children) (position normal-bg children))
                "and its frame background is above the normal frame's chrome")))))))

(deftest window-rule-cast-target-selector-follows-state
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :match '(:is-cast-target t) :opacity 0.5)")
    (multiple-value-bind (surface node) (fake-window compositor :app-id "shared")
      (declare (ignore node))
      (ok (not (rattoon:cast-target-window-p surface compositor))
          "a window is not a cast target by default")
      (ok (= 1d0 (rattoon::window-rule-opacity surface compositor))
          "so the cast-target rule does not match")
      (rattoon:set-window-cast-target surface t compositor)
      (ok (rattoon:cast-target-window-p surface compositor)
          "marking the window makes it a cast target")
      (ok (< (abs (- 0.5d0 (rattoon::window-rule-opacity surface compositor)))
             1d-6)
          "and the selector re-resolves live")
      (rattoon:set-window-cast-target surface nil compositor)
      (ok (not (rattoon:cast-target-window-p surface compositor))
          "clearing the mark removes it")
      (ok (= 1d0 (rattoon::window-rule-opacity surface compositor))
          "and the rule stops matching"))))

(deftest window-rule-child-follows-parent-move
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 4)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"parent\" :workspace \"2\")
(add-window-rule :app-id \"child\" :attach-to-parent t :workspace \"3\")")
    (multiple-value-bind (parent parent-node parent-toplevel)
        (fake-window compositor :app-id "parent")
      (declare (ignore parent-node))
      (multiple-value-bind (child child-node child-toplevel)
          (fake-window compositor :app-id "child")
        (declare (ignore child-node))
        (setf (srv:xdg-toplevel-parent child-toplevel) parent-toplevel)
        (ok (string= "3" (rattoon:workspace-name
                          (rattoon::window-context child compositor)))
            "the child starts where its own placement rule sends it")
        (let ((region (rattoon:focused-output compositor))
              (four (rattoon:workspace-named "4" compositor)))
          (rattoon:assign-client :client parent :workspace four
                                 :focus nil :compositor compositor)
          (ok (string= "4" (rattoon:workspace-name
                            (rattoon::window-context child compositor)))
              "the attached child follows the parent to its new group"))))))

(deftest a-window-no-rule-names-goes-where-it-always-did
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor "(add-window-rule :app-id \"other\" :workspace \"3\")")
    (fake-window compositor :app-id "editor")
    (ok (string= "1" (current-group-name compositor))
        "a window no rule names lands in the group that had the focus")))

(deftest a-rule-can-float-a-window-over-the-workspace
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (fake-window compositor :app-id "editor")
    (multiple-value-bind (surface) (fake-window compositor :app-id "dialog")
      (let* ((group (rattoon:current-workspace compositor))
             (floating (rattoon:workspace-floating-frames group)))
        (ok (= 1 (length floating)) "the rule made one floating frame")
        (ok (eq surface (rattoon:frame-shown-client (first floating)))
            "holding the window the rule named")
        (ok (= 1 (length (rattoon:workspace-tiled-frames group)))
            "beside the one tile the group already had")
        (ok (equal '(300 225) (node-position surface))
            "in the middle of the region, over the tile rather than given a share of it")
        (ok (equal '(300 225 200 150) (rattoon:frame-rect (first floating)))
            "sized to what the client asked for, in the middle of the region")
        (ok (scene:node-visible-p (cf:surface-scene-node surface))
            "and on screen")))))

(deftest a-second-floating-window-steps-away-from-the-middle
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (fake-window compositor :app-id "dialog" :width 200 :height 150)
    (fake-window compositor :app-id "dialog" :width 200 :height 150)
    (let ((frames (rattoon:workspace-floating-frames
                   (rattoon:current-workspace compositor))))
      (ok (= 2 (length frames)) "both dialogs float over the group")
      (ok (equal '(300 225 200 150) (rattoon:frame-rect (first frames)))
          "the first is centred")
      (ok (equal '(332 257 200 150) (rattoon:frame-rect (second frames)))
          "and the second steps away from the middle, so neither hides the other"))))

(deftest a-rule-that-floats-an-open-window-takes-it-out-of-the-stack
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface) (fake-window compositor :app-id "editor")
      (let ((group (rattoon:current-workspace compositor)))
        (ok (= 1 (length (rattoon:workspace-tiled-frames group)))
            "the window is in a tile to begin with")
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"editor\" :float t :reapply t)")
        (let ((floating (rattoon:workspace-floating-frames group)))
          (ok (= 1 (length floating)) "the reapply rule made a floating frame")
          (ok (eq surface (rattoon:frame-shown-client (first floating)))
              "holding the window that was already on screen")
          (ok (= 1 (length (rattoon:workspace-tiled-frames group)))
              "and the tile it left is the empty one the group keeps")
          (ok (equal (list surface) (rattoon:workspace-windows group))
              "the group holds it once, not once in each"))))))

(deftest a-rule-gives-its-layout-to-the-destination-workspace
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"pic\" :workspace \"2\" :layout :dwindle)")
    (multiple-value-bind (surface) (fake-window compositor :app-id "pic")
      (let ((group (rattoon:workspace-named "2" compositor)))
        (ok (eq :dwindle (rattoon:layout-name (rattoon:workspace-layout group)))
            "the group the rule names got the rule's layout")
        (ok (member surface (rattoon:workspace-windows group) :test #'eq)
            "and the window is arranged by it")))))

(deftest a-rule-that-names-no-known-workspace-still-places-the-window
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"lost\" :workspace \"nowhere\")")
    (fake-window compositor :app-id "lost")
    (ok (string= "1" (current-group-name compositor))
        "the window falls back to the workspace that had the focus")))

(deftest applying-a-configuration-replaces-the-rules
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config compositor "(add-window-rule :app-id \"editor\" :workspace \"2\")")
    (ok (= 1 (length (rattoon:compositor-rules compositor)))
        "the applied rule is remembered on the compositor")
    (rattoon::begin-configuration compositor)
    (ok (null (rattoon:compositor-rules compositor))
        "a configuration with no rules leaves none behind")
    (fake-window compositor :app-id "editor")
    (ok (string= "1" (current-group-name compositor))
        "so the window goes where it did before the rule existed")))

(deftest a-client-moved-between-frames-keeps-one-slot
  (with-rattoon (compositor :width 800 :height 600)
    (let ((group (rattoon:current-workspace compositor))
          (region (rattoon:focused-output compositor)))
      (multiple-value-bind (first) (fake-window compositor)
        (multiple-value-bind (second) (fake-window compositor)
          (let ((first-frame (rattoon:workspace-frame-of group first))
                (second-frame (rattoon:workspace-frame-of group second)))
            (ok (not (eq first-frame second-frame)) "two windows, two frames")
            (rattoon:assign-client :client first :workspace group
                                   :frame second-frame :compositor compositor)
            (ok (eq second-frame (rattoon:workspace-frame-of group first))
                "the moved window is in the frame it was dropped in")
            (ok (null (rattoon:frame-stack first-frame))
                "the frame it left is empty")
            (ok (null (member first-frame
                              (rattoon:container-frames
                               (rattoon:workspace-frames group))
                              :test #'eq))
                "and it is not left behind in the tree")))))))

(deftest a-client-can-be-dropped-into-a-floating-frame
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (let ((group (rattoon:current-workspace compositor))
          (region (rattoon:focused-output compositor)))
      (multiple-value-bind (tiled) (fake-window compositor :app-id "editor")
        (multiple-value-bind (dialog) (fake-window compositor :app-id "dialog")
          (let ((floating (first (rattoon:workspace-floating-frames group))))
            (ok (eq dialog (rattoon:frame-shown-client floating))
                "the floating frame holds the window that floated")
            (rattoon:assign-client :client tiled :workspace group
                                   :frame floating :compositor compositor)
            (ok (equal (list dialog tiled) (rattoon:frame-stack floating))
                "a client dropped on it joins as a tab")
            (ok (null (rattoon:container-frame-of
                       (rattoon:workspace-frames group) tiled))
                "and leaves the tiled tree")
            (ok (= 1 (length (rattoon:workspace-tiled-frames group)))
                "which keeps its one empty frame for the next launch")))))))

;;; ---------------------------------------------------------------------------
;;; Moving and resizing a floating window
;;; ---------------------------------------------------------------------------
;;
;; Super and the left button make the same gesture that drags a boundary; on a
;; floating window the press lands inside the rectangle rather than on a line, so the
;; window moves, and on an edge or corner it resizes.  The floating window's size is
;; the client's, so the first rectangle comes from the buffer it committed.

(defun launch-a-floating-window (compositor &key (width 200) (height 150))
  "Launch a window the rules float, and return (values SURFACE FRAME TOPLEVEL).

WIDTH and HEIGHT are the size the client asks for."
  (multiple-value-bind (surface node toplevel) (fake-window compositor :app-id "dialog"
                                                             :width width
                                                             :height height)
    (declare (ignore node))
    (values surface
            (first (rattoon:workspace-floating-frames
                    (rattoon:current-workspace compositor)))
            toplevel)))

(deftest a-floating-window-starts-at-the-size-its-client-asked-for
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor
                                                                    :width 320 :height 240)
      (ok (equal '(240 180 320 240) (rattoon:frame-rect frame))
          "the frame is the client's own size, centred in the region")
      (ok (equal '(240 180) (node-position surface))
          "and the window is drawn there"))))

(deftest a-floating-window-is-dragged-with-super-and-the-left-button
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
          "a press inside the window starts a drag")
      (cf:inject-pointer-motion compositor 450 325)
      (ok (equal '(350 250 200 150) (rattoon:frame-rect frame))
          "the rectangle follows the pointer's movement")
      (ok (equal '(350 250) (node-position surface))
          "and the window is drawn where the rectangle says")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (null (cf:compositor-grab compositor)) "the release ends the drag")
      (cf:inject-pointer-motion compositor 400 400)
      (ok (equal '(350 250 200 150) (rattoon:frame-rect frame))
          "and a later motion does not move it"))))

(deftest a-floating-window-is-resized-from-its-corner
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 498 373)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-motion compositor 600 475)
      (ok (equal '(300 225 302 252) (rattoon:frame-rect frame))
          "the bottom-right corner follows the pointer")
      (ok (equal '(300 225) (node-position surface)) "the opposite corner stayed put")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released))))

(deftest a-floating-window-resized-from-the-left-edge-keeps-its-right-edge
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 302 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-motion compositor 350 300)
      (ok (equal '(348 225 152 150) (rattoon:frame-rect frame))
          "the left edge moves while the right edge stays where it was")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released))))

(deftest a-floating-window-cannot-be-dragged-out-of-the-workspace
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-motion compositor 900 700)
      (ok (equal '(600 450 200 150) (rattoon:frame-rect frame))
          "the far edge stops at the region's")
      (cf:inject-pointer-motion compositor 0 0)
      (ok (equal '(0 0 200 150) (rattoon:frame-rect frame))
          "and the near corner at the region's origin")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released))))

(deftest a-press-on-a-floating-window-without-the-modifier-is-the-clients
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (null (cf:compositor-grab compositor)) "no drag started")
      (cf:inject-pointer-motion compositor 450 325)
      (ok (equal '(300 225 200 150) (rattoon:frame-rect frame))
          "the window did not move")
      (ok (eq surface (first (cf:compositor-focus-stack compositor)))
          "the click focused the window, as before")
      (cf:inject-pointer-button compositor :left :released))))

(deftest a-window-in-a-floating-layout-is-dragged-with-super-and-the-left-button
  ;; The :floating layout leaves frames in the group's tree but draws each at its own
  ;; rectangle.  Dragging one has to treat those frames as free too, not only the frames
  ;; in WORKSPACE-FLOATING-FRAMES, or switching a workspace to floating gives windows
  ;; that look loose and cannot be moved (D249's walk).
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (fake-window compositor)
      (multiple-value-bind (second) (fake-window compositor)
        (declare (ignore second))
        (rattoon:set-layout :floating :group group :compositor compositor)
        (let* ((frame (rattoon:window-frame (first (rattoon:workspace-windows group))
                                            compositor))
               (rect (rest (find frame (rattoon:workspace-frame-rects group 0 0 1000 600)
                                 :key #'first :test #'eq))))
          (cf:inject-key compositor "Super_L" :pressed)
          (cf:inject-pointer-motion compositor
                                    (+ (first rect) (floor (third rect) 2))
                                    (+ (second rect) (floor (fourth rect) 2)))
          (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
              "a press inside a floating-layout window starts a drag")
          (cf:inject-pointer-motion compositor
                                    (+ (first rect) (floor (third rect) 2) 50)
                                    (+ (second rect) (floor (fourth rect) 2)))
          (ok (equal (list (+ (first rect) 50) (second rect)
                           (third rect) (fourth rect))
                     (rattoon:frame-rect frame))
              "and the window follows the pointer")
          (cf:inject-pointer-button compositor :left :released)
          (cf:inject-key compositor "Super_L" :released)
          (ok (null (cf:compositor-grab compositor)) "the release ends the drag"))))))

(deftest a-floating-layout-window-is-nudged-from-where-it-is-drawn
  ;; A frame that joined a :floating layout with no remembered rectangle is cascaded on
  ;; screen.  A key nudge has to start from that drawn rectangle instead of doing nothing
  ;; because FRAME-RECT is still NIL.
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (rattoon:set-layout :floating :group group :compositor compositor)
      (fake-window compositor)
      (let* ((frame (first (rattoon:container-frames (rattoon:workspace-frames group))))
             (drawn (rest (find frame (rattoon:workspace-frame-rects group 0 0 1000 600)
                                :key #'first :test #'eq))))
        (ok (null (rattoon:frame-rect frame)) "the frame starts with no rectangle of its own")
        (ok (equal (list (+ (first drawn) 10) (second drawn)
                         (third drawn) (fourth drawn))
                   (rattoon:move-floating :right :step 10 :snap nil
                                          :compositor compositor))
            "the nudge moves it from the rectangle the layout draws")))))

(deftest a-floating-window-is-dragged-by-its-title-bar-without-the-modifier
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :bar :always :bar-height 26)
(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      ;; The frame is (300 225 200 150); its bar is (302 227 196 26).
      (cf:inject-pointer-motion compositor 400 240)
      (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
          "a bare press on the title bar is the compositor's")
      (ok (not (null (cf:compositor-grab compositor))) "and starts a move grab")
      (cf:inject-pointer-motion compositor 450 265)
      (ok (equal '(350 250 200 150) (rattoon:frame-rect frame))
          "the window follows the pointer from its bar")
      (cf:inject-pointer-button compositor :left :released)
      (ok (null (cf:compositor-grab compositor)) "the release ends the drag"))))

(deftest drag-opacity-fades-a-floating-window-while-it-moves
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 26
                                        :drag-opacity 0.75)
(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (let* ((client-node (cf:surface-scene-node surface))
             (nodes (rattoon::frame-decoration-nodes frame))
             (border (rattoon::frame-decoration-nodes-border nodes)))
        (ok (= 1.0d0 (scene:node-opacity client-node))
            "a floating window starts at full opacity")
        ;; The frame is (300 225 200 150); its bar is (302 227 196 26).
        (cf:inject-pointer-motion compositor 400 240)
        (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
            "a press on the bar starts a move grab")
        (ok (= 0.75d0 (scene:node-opacity client-node))
            "the move grab fades the client")
        (ok (= 0.75d0 (scene:node-opacity border))
            "and the frame's border with it")
        (cf:inject-pointer-motion compositor 450 265)
        (ok (= 0.75d0 (scene:node-opacity client-node))
            "the fade stays while the pointer moves")
        (cf:inject-pointer-button compositor :left :released)
        (ok (= 1.0d0 (scene:node-opacity client-node))
            "the release restores full opacity")
        (ok (= 1.0d0 (scene:node-opacity border)))
        ;; The frame moved to (350 250 200 150); its left border is at x=350.
        (cf:inject-pointer-motion compositor 350 300)
        (cf:inject-pointer-button compositor :left :pressed)
        (ok (= 1.0d0 (scene:node-opacity client-node))
            "a resize drag keeps the window at full opacity")
        (cf:inject-pointer-button compositor :left :released)))))

(deftest drag-opacity-multiplies-the-rule-opacity-and-restores-after-a-client-move
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :drag-opacity 0.5)
(add-window-rule :app-id \"dialog\" :float t :opacity 0.8)")
    (multiple-value-bind (surface frame toplevel) (launch-a-floating-window compositor)
      (declare (ignore frame))
      (rattoon:apply-layout compositor)
      (let ((node (cf:surface-scene-node surface)))
        (ok (< (abs (- (scene:node-opacity node) 0.8d0)) 1d-5)
            "the window rule sets the resting opacity")
        (cf:inject-pointer-motion compositor 400 300)
        (cf:inject-pointer-button compositor :left :pressed)
        (ok (srv:toplevel-move-requested surface toplevel 1
                                         (cf:compositor-seat compositor))
            "the client's own title bar starts a move grab")
        (ok (< (abs (- (scene:node-opacity node) 0.4d0)) 1d-5)
            "the drag opacity multiplies the rule opacity")
        (cf:inject-pointer-button compositor :left :released)
        (ok (< (abs (- (scene:node-opacity node) 0.8d0)) 1d-5)
            "the release restores the rule opacity, not full opacity")))))

(deftest a-floating-window-resizes-from-its-border-without-the-modifier
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :bar :always :bar-height 26)
(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      ;; The frame is (300 225 200 150); its left border is at x = 300, below the bar.
      (cf:inject-pointer-motion compositor 300 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-motion compositor 350 300)
      (ok (equal '(350 225 150 150) (rattoon:frame-rect frame))
          "the left border moves while the right edge stays put")
      (cf:inject-pointer-button compositor :left :released))))

(deftest clicking-a-title-bar-focuses-and-raises-the-window
  ;; The bar is chrome the compositor drew, but its nodes are not hit-testable, so the
  ;; framework's press path found no surface there and the click did nothing.  A bar
  ;; press has to choose its frame the way a tab does.
  (with-rattoon (compositor :width 1000 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :bar :always :bar-height 26)")
    (let* ((group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "first")))
      (multiple-value-bind (second) (fake-window compositor :title "second")
        (declare (ignore second))
        (rattoon:apply-layout compositor)
        (let* ((frame (rattoon:window-frame first compositor))
               (rect (rest (find frame (rattoon:workspace-frame-rects group 0 0 1000 600)
                                 :key #'first :test #'eq)))
               (x (+ (first rect) (floor (third rect) 2)))
               (y (+ (second rect) 2 (floor 26 2))))
          (ok (eq second (rattoon:workspace-focused group))
              "the second window starts with the keyboard")
          (cf:inject-pointer-motion compositor x y)
          (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
              "a press on the title bar is the compositor's")
          (cf:inject-pointer-button compositor :left :released)
          (ok (eq first (rattoon:workspace-focused group))
              "the frame whose bar was pressed takes the model's focus")
          (ok (eq first (first (cf:compositor-focus-stack compositor)))
              "and the seat's keyboard focus"))))))

(deftest a-client-move-request-of-a-floating-window-becomes-its-rectangle
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame toplevel) (launch-a-floating-window compositor)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (srv:toplevel-move-requested surface toplevel 1
                                       (cf:compositor-seat compositor))
          "the client's xdg_toplevel.move starts a drag")
      (cf:inject-pointer-motion compositor 500 375)
      (cf:inject-pointer-button compositor :left :released)
      (ok (equal '(400 300 200 150) (rattoon:frame-rect frame))
          "the release writes the drag into the frame's rectangle")
      (rattoon:apply-layout compositor)
      (ok (equal '(400 300) (node-position surface))
          "so a later layout pass leaves the window where it was dragged"))))

(deftest a-client-move-of-a-decorated-window-writes-the-window-s-rectangle
  ;; The grab moves the scene node, which draws the buffer, and a floating frame's
  ;; rectangle is the visible window plus the frame's own border and bar.  A
  ;; client-side decoration's shadow is outside both, so neither may be counted as
  ;; part of the drag: the window lands where the pointer put it, and the next layout
  ;; pass leaves it there rather than moving it by the chrome and the shadow again.
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar-height 26)
(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface node toplevel shell)
        (fake-window compositor :app-id "dialog" :width 232 :height 249)
      (declare (ignore node))
      (setf (srv:xdg-surface-window-geometry shell) (list 16 25 200 200))
      (rattoon:apply-layout compositor)
      (let* ((frame (first (rattoon:workspace-floating-frames
                            (rattoon:current-workspace compositor)))))
        (ok (equal '(270 178) (node-position surface))
            "the buffer sits above and left of the frame's content")
        (cf:inject-pointer-motion compositor 400 300)
        (cf:inject-pointer-button compositor :left :pressed)
        (ok (srv:toplevel-move-requested surface toplevel 1
                                         (cf:compositor-seat compositor))
            "the client's own title bar starts a drag")
        (cf:inject-pointer-motion compositor 500 375)
        (cf:inject-pointer-button compositor :left :released)
        (ok (equal '(384 250 232 249) (rattoon:frame-rect frame))
            "the frame's rectangle follows the pointer, not the buffer")
        (rattoon:apply-layout compositor)
        (ok (equal '(370 253) (node-position surface))
            "and a layout pass leaves the window exactly where it was dragged")
        (ok (equal '(386 278) (rattoon::frame-content-origin frame))
            "which is the content origin the frame remembers")))))

(deftest a-client-that-changes-its-window-geometry-is-put-back-at-its-slot
  ;; A client can change the window geometry after it mapped: GTK allocates its
  ;; shadow a commit or two late, and a state change can drop it.  The node was placed
  ;; from the old offset, so the commit puts it back at the frame's content origin with
  ;; the new one -- the window stays in its slot instead of jumping by the difference.
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar-height 26)
(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface node toplevel shell)
        (fake-window compositor :app-id "dialog" :width 232 :height 249)
      (declare (ignore node toplevel))
      (setf (srv:xdg-surface-window-geometry shell) (list 16 25 200 200))
      (rattoon:apply-layout compositor)
      (ok (equal '(270 178) (node-position surface))
          "placed by the window geometry the client first declared")
      ;; The shadow goes away: the whole buffer is now the window.
      (setf (srv:xdg-surface-window-geometry shell) (list 0 0 232 249))
      (cf:on-surface-commit compositor surface)
      (ok (equal '(286 203) (node-position surface))
          "the commit puts the buffer where the whole window is the slot")
      (ok (equal '(0 0 232 249) (scene:buffer-node-clip
                                 (cf:surface-scene-node surface)))
          "and its clip follows the geometry it declared"))))

(deftest a-client-resize-request-of-a-floating-window-becomes-its-rectangle
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame toplevel) (launch-a-floating-window compositor)
      (cf:inject-pointer-motion compositor 498 373)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (srv:toplevel-resize-requested
           surface toplevel 1
           (cf:compositor-seat compositor)
           (logior cf.grab:+edge-right+ cf.grab:+edge-bottom+))
          "the client's xdg_toplevel.resize starts a resize")
      (cf:inject-pointer-motion compositor 600 475)
      (cf:inject-pointer-button compositor :left :released)
      (ok (equal '(300 225 302 252) (rattoon:frame-rect frame))
          "the size the drag asked for is the frame's rectangle"))))

(deftest a-client-move-request-of-a-tiled-window-is-refused
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (cf:inject-pointer-motion compositor 100 75)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (null (srv:toplevel-move-requested surface toplevel 1
                                             (cf:compositor-seat compositor)))
          "a tiled client's own move request starts no drag")
      (ok (null (cf:compositor-grab compositor)) "the compositor is in no grab")
      (cf:inject-pointer-motion compositor 300 300)
      (ok (equal '(0 0) (node-position surface))
          "the window stayed in its tile rather than sliding out of its frame")
      (cf:inject-pointer-button compositor :left :released))))

(deftest a-client-resize-request-of-a-tiled-window-is-refused
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (cf:inject-pointer-motion compositor 398 298)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (null (srv:toplevel-resize-requested
                 surface toplevel 1
                 (cf:compositor-seat compositor)
                 (logior cf.grab:+edge-right+ cf.grab:+edge-bottom+)))
          "a tiled client's own resize request starts no drag either")
      (cf:inject-pointer-motion compositor 500 400)
      (cf:inject-pointer-button compositor :left :released)
      (ok (null (cf:compositor-grab compositor)) "and no grab was left behind"))))

(deftest a-drag-modifier-section-moves-the-gesture-to-another-modifier
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)
(set-drag-modifier :alt)")
    (ok (= 8 (rattoon:compositor-drag-modifier compositor))
        "the section puts Alt (Mod1) on the gesture")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (null (cf:compositor-grab compositor))
          "a press with Super no longer starts a drag")
      (cf:inject-pointer-motion compositor 450 325)
      (ok (equal '(300 225 200 150) (rattoon:frame-rect frame))
          "so the window stays where it was")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released)
      (cf:inject-key compositor "Alt_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
          "and a press with Alt starts one")
      (cf:inject-pointer-motion compositor 450 325)
      (ok (equal '(350 250 200 150) (rattoon:frame-rect frame))
          "the rectangle follows the pointer")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Alt_L" :released))))

;;; ---------------------------------------------------------------------------
;;; Nudging a floating window from the keyboard
;;;
;; A key is a direction and a step, and the step is the pointer's own tolerance, so a nudge
;; that lands within reach of the region's edge lands on it.  The window is the focused
;; one, because that is what a person means by "this window".

(deftest a-key-moves-the-focused-floating-window
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (ok (equal '(308 225 200 150)
                 (rattoon:move-floating :right :compositor compositor))
          "one press moves the window by the default step")
      (ok (equal '(308 225) (node-position surface))
          "and the window is drawn where the rectangle says")
      (ok (equal '(308 265 200 150)
                 (rattoon:move-floating :down :step 40 :compositor compositor))
          "a press may name its step, and the size is untouched")
      (ok (equal '(308 265 200 150) (rattoon:frame-rect frame))
          "the rectangle is the state, so the next layout pass agrees"))))

(deftest a-key-nudge-snaps-to-the-workspace-edge
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (ok (equal '(600 225 200 150)
                 (rattoon:move-floating :right :step 595 :compositor compositor))
          "five pixels short of the edge is the edge")
      (ok (equal '(592 225 200 150)
                 (rattoon:move-floating :left :compositor compositor))
          "a step away from the edge is a step, not a snap")
      (ok (equal '(596 225 200 150)
                 (rattoon:move-floating :right :step 4 :snap nil :compositor compositor))
          "with snapping off the window stops where the arithmetic puts it")
      (ok (equal '(600 225 200 150)
                 (rattoon:move-floating :right :step 4 :compositor compositor))
          "and with it on that same nudge is the edge")
      (ok (equal '(200 150) (cddr (rattoon:frame-rect frame)))
          "no nudge changes the size"))))

(deftest a-key-resize-moves-the-edge-it-names-and-holds-the-other
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (rattoon:move-floating :right :step 100 :snap nil :compositor compositor)
      (ok (equal '(400 225 200 150) (rattoon:frame-rect frame))
          "the window starts a hundred pixels in")
      (ok (equal '(360 225 240 150)
                 (rattoon:resize-floating :left :step 40 :compositor compositor))
          "the left edge moves and the right edge stays")
      (ok (equal '(360 225 300 150)
                 (rattoon:resize-floating :right :step 60 :snap nil
                                          :compositor compositor))
          "the right edge moves and the left edge stays"))))

(deftest a-key-resize-snaps-to-the-edge-and-can-leave-it-again
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (ok (equal '(300 225 500 150)
                 (rattoon:resize-floating :right :step 1000 :compositor compositor))
          "a step past the edge stops at it")
      (ok (equal '(300 225 492 150)
                 (rattoon:resize-floating :right :step -8 :compositor compositor))
          "shrinking from the edge moves by the step, not back onto it")
      (ok (equal '(300 225 64 150)
                 (rattoon:resize-floating :right :step -1000 :compositor compositor))
          "and a step in stops at the smallest window")
      (ok (equal '(300 225 64 150) (rattoon:frame-rect frame))
          "the frame's rectangle is what the next layout pass reads"))))

(deftest a-key-nudge-leaves-a-tiled-window-alone
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore surface node toplevel))
      (let ((frame (first (rattoon:workspace-tiled-frames
                           (rattoon:current-workspace compositor)))))
        (let ((before (rattoon:frame-rect frame)))
          (ok (null (rattoon:move-floating :left :compositor compositor))
              "a key that moves a floating window does nothing to a tile")
          (ok (null (rattoon:resize-floating :right :compositor compositor)))
          (ok (equal before (rattoon:frame-rect frame))
              "and the tiled frame keeps its rectangle"))))))

(deftest a-binding-can-nudge-a-floating-window
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config
     compositor
     "(add-window-rule :app-id \"dialog\" :float t)
(define-key \"Super+Left\" (move-floating :left :step 24))
(define-key \"Super+Shift+Right\" (resize-floating :right :step 40 :snap nil))")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (rattoon:move-floating :right :step 100 :snap nil :compositor compositor)
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (eq t (cf:inject-key compositor "Left" :pressed))
          "the binding consumed the key")
      (cf:inject-key compositor "Left" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '(376 225 200 150) (rattoon:frame-rect frame))
          "the window moved by the step the binding names")
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-key compositor "Shift_L" :pressed)
      (cf:inject-key compositor "Right" :pressed)
      (cf:inject-key compositor "Right" :released)
      (cf:inject-key compositor "Shift_L" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '(376 225 240 150) (rattoon:frame-rect frame))
          "and a resize binding grows the edge it names"))))

(defun launch-another-floating-window (compositor &key (width 200) (height 150))
  "Launch a window the rules float and return the frame made for it.

LAUNCH-A-FLOATING-WINDOW answers the group's first floating frame, which is what a test
with one window wants; a test with a neighbour needs the frame the new window got."
  (let ((count (length (rattoon:workspace-floating-frames
                        (rattoon:current-workspace compositor)))))
    (fake-window compositor :app-id "dialog" :width width :height height)
    (nth count (rattoon:workspace-floating-frames
                (rattoon:current-workspace compositor)))))

;;; ---------------------------------------------------------------------------
;;; The lines a nudge may land on
;;
;; The region's edge is one line; another window is two more -- flush against it, or in
;; line with it -- and a grid is what a binding adds when it names one.  A window's edge
;; beats the grid, because the window is what the person is looking at.

(deftest a-nudge-lands-flush-against-another-window
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (let ((neighbour (launch-another-floating-window compositor)))
      (setf (rattoon:frame-rect neighbour) '(400 100 200 150))
      (let ((moving (launch-another-floating-window compositor)))
        (setf (rattoon:frame-rect moving) '(0 0 200 150))
        (ok (equal '(200 0 200 150)
                   (rattoon:move-floating :right :step 195 :compositor compositor))
            "five pixels short of the neighbour's left edge is that edge")
        (ok (equal '(200 0 200 150) (rattoon:frame-rect moving))
            "and the rectangle the frame keeps is the snapped one")
        (ok (equal '(200 40 200 150)
                   (rattoon:move-floating :down :step 40 :compositor compositor))
            "a step that reaches no line is just a step")))))

(deftest a-nudge-lines-up-with-another-window-s-edge
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (let ((narrow (launch-another-floating-window compositor :width 100)))
      (setf (rattoon:frame-rect narrow) '(400 0 100 150))
      (let ((moving (launch-another-floating-window compositor)))
        (setf (rattoon:frame-rect moving) '(0 0 200 150))
        (ok (equal '(300 0 200 150)
                   (rattoon:move-floating :right :step 295 :compositor compositor))
            "the moving window's right edge lines up with the narrow one's right")))))

(deftest a-nudge-lands-on-a-grid-when-the-binding-asks-for-one
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (let ((neighbour (launch-another-floating-window compositor)))
      ;; A neighbour is present from the start, so the checks read the same way they do
      ;; with one: far away it offers no line within reach, and it is moved into reach
      ;; for the one check that is about which line wins.
      (setf (rattoon:frame-rect neighbour) '(600 400 100 150))
      (let ((frame (launch-another-floating-window compositor)))
        (setf (rattoon:frame-rect frame) '(0 0 200 150))
        (ok (equal '(13 0 200 150)
                   (rattoon:move-floating :right :step 13 :compositor compositor))
            "with no grid a nudge is exactly the step")
        (setf (rattoon:frame-rect frame) '(0 0 200 150))
        (ok (equal '(8 0 200 150)
                   (rattoon:move-floating :right :step 13 :grid 16
                                          :compositor compositor))
            "with a grid the edge lands on the nearest line")
        (setf (rattoon:frame-rect neighbour) '(216 0 100 150))
        (ok (equal '(16 0 200 150)
                   (rattoon:move-floating :right :step 8 :grid 16
                                          :compositor compositor))
            "a neighbour's edge beats a grid line that is further away")
        (setf (rattoon:frame-rect neighbour) '(600 400 100 150))
        (setf (rattoon:frame-rect frame) '(0 0 200 150))
        (ok (equal '(0 0 208 150)
                   (rattoon:resize-floating :right :step 10 :grid 16
                                            :compositor compositor))
            "a resize lands its moving edge on the grid too")))))

(deftest a-resize-lands-flush-against-another-window
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (let ((neighbour (launch-another-floating-window compositor)))
      (setf (rattoon:frame-rect neighbour) '(400 0 200 150))
      (let ((moving (launch-another-floating-window compositor)))
        (setf (rattoon:frame-rect moving) '(0 0 200 150))
        (ok (equal '(0 0 400 150)
                   (rattoon:resize-floating :right :step 195 :compositor compositor))
            "a right edge five pixels short of a neighbour's left lands on it")
        (ok (equal '(400 0 200 150) (rattoon:frame-rect neighbour))
            "and the neighbour itself did not move")))))

;;; ---------------------------------------------------------------------------
;;; What the pointer looks like
;;; ---------------------------------------------------------------------------
;;
;; The shapes themselves are images, so a test checks their size and hotspot; what
;; matters more is which one is chosen, and that the choice appears only while the
;; gesture it announces would actually take place.

(deftest every-resize-shape-is-a-sixteen-pixel-image-centred-on-the-pointer
  (dolist (shape '(:ew :ns :nw :ne :sw :se :nwse :nesw :move))
    (multiple-value-bind (octets width height hotspot-x hotspot-y)
        (rattoon:cursor-image shape)
      (ok (= (* 4 16 16) (length octets))
          (format nil "~S is 16 by 16 pixels of four bytes" shape))
      (ok (and (= 16 width) (= 16 height)) (format nil "~S is 16 by 16" shape))
      (ok (and (= 8 hotspot-x) (= 8 hotspot-y))
          (format nil "~S is centred on the pointer" shape))
      (ok (some #'plusp octets) (format nil "~S has opaque pixels" shape))))
  (multiple-value-bind (octets width height hotspot-x hotspot-y)
      (rattoon:cursor-image :arrow)
    (ok (and (= 16 width) (= 16 height) (= 0 hotspot-x) (= 0 hotspot-y))
        "the arrow points with its corner, as the framework draws it")
    (ok (some #'plusp octets) "and has opaque pixels")))

(deftest two-different-shapes-are-two-different-pictures
  (ok (not (equalp (rattoon:cursor-image :ew) (rattoon:cursor-image :ns)))
      "the horizontal and vertical arrows differ")
  (ok (not (equalp (rattoon:cursor-image :nwse) (rattoon:cursor-image :nesw)))
      "and the two diagonals differ")
  (ok (not (equalp (rattoon:cursor-image :sw) (rattoon:cursor-image :se)))
      "the bottom corners use the two diagonal directions, not the same picture")
  (ok (equalp (rattoon:cursor-image :nw) (rattoon:cursor-image :se))
      "the built-in NW and SE corners share the symmetric diagonal")
  (ok (equalp (rattoon:cursor-image :ne) (rattoon:cursor-image :sw))
      "and NE and SW share the other one")
  (ok (eq (nth-value 0 (rattoon:cursor-image :ew))
          (nth-value 0 (rattoon:cursor-image :ew)))
      "a shape is built once and kept"))

(deftest the-pointer-shows-a-shape-for-each-edge-and-corner-of-a-floating-window
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (launch-a-floating-window compositor)
    (cf:inject-key compositor "Super_L" :pressed)
    (flet ((shape-at (x y)
             (cf:inject-pointer-motion compositor x y)
             (rattoon:compositor-cursor-shape compositor)))
      (ok (eq :ew (shape-at 301 300)) "the left edge resizes horizontally")
      (ok (eq :ew (shape-at 499 300)) "the right edge too")
      (ok (eq :ns (shape-at 400 226)) "the top edge resizes vertically")
      (ok (eq :ns (shape-at 400 374)) "the bottom edge too")
      (ok (eq :nw (shape-at 301 226)) "the top-left corner resizes both ways")
      (ok (eq :ne (shape-at 499 226)) "so does the top-right")
      (ok (eq :sw (shape-at 301 374)) "and the bottom-left points the other way")
      (ok (eq :se (shape-at 499 374)) "and the bottom-right points the other way")
      (ok (eq :move (shape-at 400 300)) "and the body of the window moves it")
      (ok (eq :arrow (shape-at 600 500)) "the bare region has no gesture"))
    (cf:inject-key compositor "Super_L" :released)))

(deftest the-pointer-has-no-shape-without-the-modifier
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"dialog\" :float t)")
    (launch-a-floating-window compositor)
    (cf:inject-pointer-motion compositor 301 300)
    (ok (eq :arrow (rattoon:compositor-cursor-shape compositor))
        "over a floating window's edge, without Super, the pointer is the client's")))

;;; ---------------------------------------------------------------------------
;;; The rendered overview
;;;
;;; The grid arithmetic is checked on numbers, because a tile's shape is arithmetic;
;;; what a press does is checked through injected pointer and key events, because the
;;; overview is modal -- the press that lands on it must not reach a client and the
;;; key that walks it must not reach a binding.  The pixels are a gate's business;
;;; here the overlay is walked as nodes.
;;; ---------------------------------------------------------------------------

(defun overlay-children (compositor)
  "The nodes the compositor's overlay currently holds, in draw order."
  (scene:node-children (scene:scene-overlay (cf:compositor-scene compositor))))

(defun overlay-texts (compositor)
  "The text the overlay is drawing, in draw order."
  (loop for node in (overlay-children compositor)
        when (typep node 'scene:text-node)
          collect (scene:text-node-text node)))

(defun rect-centre (rect)
  "The (X, Y) in the middle of RECT, as two values."
  (values (+ (first rect) (floor (third rect) 2))
          (+ (second rect) (floor (fourth rect) 2))))

(defun rectangles-overlap-p (a b)
  "True when rectangles A and B share any area."
  (destructuring-bind (ax ay aw ah) a
    (destructuring-bind (bx by bw bh) b
      (and (< ax (+ bx bw)) (< bx (+ ax aw))
           (< ay (+ by bh)) (< by (+ ay ah))))))

(defun press-at (compositor rect)
  "Move the pointer to the middle of RECT and press the left button there."
  (multiple-value-bind (x y) (rect-centre rect)
    (cf:inject-pointer-motion compositor x y)
    (cf:inject-pointer-button compositor :left :pressed)))

(defun release-at (compositor rect)
  "Move the pointer to the middle of RECT and release the left button there."
  (multiple-value-bind (x y) (rect-centre rect)
    (cf:inject-pointer-motion compositor x y)
    (cf:inject-pointer-button compositor :left :released)))

(defun entry-of-client (view client)
  "The overview entry of VIEW whose client is CLIENT, or NIL."
  (find client (getf (rattoon:overview-view-layout view) :entries)
        :key (lambda (entry) (getf entry :client)) :test #'eq))

(defun tile-of-group (view group)
  "The overview tile of VIEW that shows GROUP, or NIL."
  (find group (getf (rattoon:overview-view-layout view) :tiles)
        :key (lambda (tile) (getf tile :group)) :test #'eq))

(deftest the-overview-grid-follows-the-screens-shape
  (multiple-value-bind (columns rows) (rattoon:overview-grid 4 800 600)
    (ok (= 2 columns) "four groups on a 16:9 screen are two columns")
    (ok (= 2 rows) "and two rows"))
  (multiple-value-bind (columns rows) (rattoon:overview-grid 9 800 600)
    (ok (= 3 columns) "nine groups are a three-by-three grid")
    (ok (= 3 rows)))
  (multiple-value-bind (columns rows) (rattoon:overview-grid 2 1600 400)
    (ok (= 2 columns) "a wide screen puts two groups side by side")
    (ok (= 1 rows) "rather than stacked"))
  (multiple-value-bind (columns rows) (rattoon:overview-grid 1 800 600)
    (ok (= 1 columns)) (ok (= 1 rows)))
  (multiple-value-bind (columns rows) (rattoon:overview-grid 0 800 600)
    (ok (= 1 columns) "a grid with nothing in it is still a grid")
    (ok (= 1 rows))))

(deftest overview-tiles-are-equal-on-the-screen-and-apart
  (let ((rects (rattoon:overview-tile-rects 4 800 600)))
    (ok (= 4 (length rects)) "one rectangle per tile")
    (ok (= 1 (length (remove-duplicates
                      (mapcar (lambda (rect) (list (third rect) (fourth rect))) rects)
                      :test #'equal)))
        "every tile is the same size")
    (ok (every (lambda (rect)
                 (and (plusp (third rect)) (plusp (fourth rect))
                      (<= 0 (first rect))
                      (<= (+ (first rect) (third rect)) 800)
                      (<= (+ (second rect) (fourth rect)) 600)))
               rects)
        "and every tile is on the screen")
    (ok (loop for (rect . rest) on rects
              always (loop for other in rest
                           never (rectangles-overlap-p rect other)))
        "no two tiles overlap")))

(deftest a-workspace-is-fitted-inside-its-tile
  (multiple-value-bind (scale x y) (rattoon:overview-fit 800 600 100 100)
    (ok (< (abs (- scale 1/8)) 1d-6)
        "an 800x600 region in a 100x100 box is scaled by an eighth")
    (ok (= 0 x) "the box is filled across")
    (ok (= 12 y) "and the region is centred down it"))
  (multiple-value-bind (scale x y) (rattoon:overview-fit 100 100 400 400)
    (ok (= 1 scale) "a region smaller than its box is not blown up")
    (ok (and (= 150 x) (= 150 y)) "it is centred instead")))

(deftest the-overview-draws-a-tile-for-every-workspace
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (let ((view (rattoon:overview-show compositor)))
      (ok (= 3 (length (getf (rattoon:overview-view-layout view) :tiles)))
          "one tile for each workspace of the output")
      (let ((labels (overlay-texts compositor)))
        (ok (member "1" labels :test #'string=)
            "a tile is labelled with its workspace name")
        (ok (member "2" labels :test #'string=))
        (ok (member "3" labels :test #'string=)))
      (ok (plusp (length (overlay-children compositor)))
          "and the overlay is drawing something")
      (rattoon:overview-hide compositor)
      (ok (null (overlay-children compositor))
          "hiding it leaves nothing of it in the scene"))))

(deftest the-overview-lists-every-client-of-every-workspace
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (multiple-value-bind (shown) (fake-window compositor)
      (rattoon:switch-workspace "2" :compositor compositor)
      (multiple-value-bind (hidden) (fake-window compositor)
        (rattoon:switch-workspace "1" :compositor compositor)
        (let* ((view (rattoon:overview-show compositor))
               (entries (getf (rattoon:overview-view-layout view) :entries)))
          (ok (= 2 (length entries))
              "a window of a group that is not shown is still an entry")
          (ok (entry-of-client view shown))
          (ok (entry-of-client view hidden))
          (ok (= 0 (rattoon:overview-view-index view)) "the ring starts on the first entry")
          (rattoon:overview-next compositor)
          (ok (= 1 (rattoon:overview-view-index view)) "a step forward moves it")
          (rattoon:overview-next compositor)
          (ok (= 0 (rattoon:overview-view-index view)) "and it wraps at the end")
          (rattoon:overview-previous compositor)
          (ok (= 1 (rattoon:overview-view-index view)) "backwards from the first is the last"))))))

(deftest a-key-chooses-the-window-under-the-overview-ring
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (multiple-value-bind (shown) (fake-window compositor)
      (rattoon:switch-workspace "2" :compositor compositor)
      (multiple-value-bind (hidden) (fake-window compositor)
        (rattoon:switch-workspace "1" :compositor compositor)
        (rattoon:overview-show compositor)
        (ok (eq t (cf:inject-key compositor "Tab" :pressed))
            "the overview takes the Tab, so no binding or client sees it")
        (cf:inject-key compositor "Tab" :released)
        (ok (eq t (cf:inject-key compositor "Return" :pressed)))
        (cf:inject-key compositor "Return" :released)
        (ok (null (rattoon:compositor-overview compositor))
            "choosing takes the overview away")
        (ok (string= "2" (rattoon:workspace-name
                          (rattoon:current-workspace compositor)))
            "the chosen window's group is shown")
        (ok (eq hidden (first (cf:compositor-focus-stack compositor)))
            "and its window has the keyboard")
        (ok (not (scene:node-visible-p (cf:surface-scene-node shown)))
            "the group that was showing is hidden")))))

(deftest a-tile-key-walks-the-workspaces-of-an-output
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (fake-window compositor)
    (rattoon:switch-workspace "2" :compositor compositor)
    (fake-window compositor)
    (rattoon:switch-workspace "1" :compositor compositor)
    (let ((view (rattoon:overview-show compositor)))
      (ok (= 0 (getf (rattoon:overview-view-selected view) :tile))
          "the ring starts in the tile of the group on screen")
      (ok (eq t (cf:inject-key compositor "l" :pressed)))
      (cf:inject-key compositor "l" :released)
      (ok (= 1 (getf (rattoon:overview-view-selected view) :tile))
          "l moves to the next tile that has a client")
      (cf:inject-key compositor "h" :pressed)
      (cf:inject-key compositor "h" :released)
      (ok (= 0 (getf (rattoon:overview-view-selected view) :tile))
          "and h moves back"))))

(deftest a-click-chooses-the-entry-it-lands-on
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (multiple-value-bind (shown) (fake-window compositor)
      (rattoon:switch-workspace "2" :compositor compositor)
      (multiple-value-bind (hidden) (fake-window compositor)
        (rattoon:switch-workspace "1" :compositor compositor)
        (let* ((view (rattoon:overview-show compositor))
               (entry (entry-of-client view hidden)))
          (press-at compositor (getf entry :rect))
          (cf:inject-pointer-button compositor :left :released)
          (ok (null (rattoon:compositor-overview compositor))
              "the click takes the overview away")
          (ok (string= "2" (rattoon:workspace-name
                            (rattoon:current-workspace compositor)))
              "and shows the group of the picture that was clicked")
          (ok (eq hidden (first (cf:compositor-focus-stack compositor)))
              "with the window under the keyboard")
          (ok (not (scene:node-visible-p (cf:surface-scene-node shown)))
              "the group it replaced is hidden"))))))

(deftest a-drag-moves-a-window-into-another-workspaces-frame
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (multiple-value-bind (moving) (fake-window compositor)
      (let ((source (rattoon:current-workspace compositor)))
        (rattoon:switch-workspace "2" :compositor compositor)
        (let* ((target (rattoon:current-workspace compositor))
               (view (progn (rattoon:switch-workspace "1" :compositor compositor)
                            (rattoon:overview-show compositor)))
               (entry (entry-of-client view moving))
               (tile (tile-of-group view target))
               (target-frame (first (getf tile :frames))))
          (press-at compositor (getf entry :rect))
          (cf:inject-pointer-motion compositor 100 100)
          (release-at compositor (getf target-frame :rect))
          (ok (null (rattoon:compositor-overview compositor))
              "dropping takes the overview away")
          (ok (eq (getf target-frame :frame)
                  (rattoon:workspace-frame-of target moving))
              "the window is in the frame it was dropped on")
          (ok (null (rattoon:workspace-frame-of source moving))
              "and has left the group it came from"))))))

(deftest a-close-box-asks-the-window-to-close
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (let* ((view (rattoon:overview-show compositor))
             (tile (first (getf (rattoon:overview-view-layout view) :tiles)))
             (close (getf (first (getf tile :frames)) :close)))
        (ok close "a frame wide enough carries a close box")
        (press-at compositor close)
        (cf:inject-pointer-button compositor :left :released)
        (ok (recording-toplevel-closed toplevel)
            "the press asked the window to close")
        (ok (rattoon:compositor-overview compositor)
            "the overview stays up while the client decides")
        (rattoon:workspace-remove-window (rattoon:current-workspace compositor) surface)
        (let ((fresh (rattoon:compositor-overview compositor)))
          (ok fresh "and follows the window when it goes")
          (ok (null (entry-of-client fresh surface))
              "the picture of the window that closed is gone"))))))

(deftest an-overview-tile-shows-a-strip-for-a-stacked-frame
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (one) (fake-window compositor :title "one")
      (let* ((group (rattoon:current-workspace compositor))
             (region (rattoon:focused-output compositor))
             (frame (rattoon:workspace-frame-of group one)))
        (multiple-value-bind (two) (fake-window compositor :title "two")
          (rattoon:assign-client :client two :workspace group :frame frame
                                 :compositor compositor)
          (rattoon:frame-show-client frame one)
          (let* ((view (rattoon:overview-show compositor))
                 (tile (first (getf (rattoon:overview-view-layout view) :tiles)))
                 (tabs (getf (first (getf tile :frames)) :tabs)))
            (ok (= 2 (length tabs))
                "a frame with two windows is drawn with a strip of two tabs")
            (ok (getf (first tabs) :shown) "the shown tab is the marked one")
            (ok (not (getf (second tabs) :shown)))
            (ok (member "one" (overlay-texts compositor) :test #'string=)
                "each tab carries the title of the window it stands for")
            (ok (member "two" (overlay-texts compositor) :test #'string=))
            (press-at compositor (getf (second tabs) :rect))
            (cf:inject-pointer-button compositor :left :released)
            (ok (eq two (rattoon:frame-shown-client frame))
                "the tab chosen becomes the frame's shown client")
            (ok (null (rattoon:compositor-overview compositor))
                "and choosing a tab is choosing a window")))))))

(deftest a-drag-carries-a-ghost-of-the-window
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (multiple-value-bind (moving) (fake-window compositor)
      (rattoon:switch-workspace "2" :compositor compositor)
      (let* ((view (progn (rattoon:switch-workspace "1" :compositor compositor)
                          (rattoon:overview-show compositor)))
             (entry (entry-of-client view moving))
             (ghost (rattoon:overview-view-ghost view)))
        (ok ghost "the view draws a ghost node")
        (ok (not (scene:node-visible-p ghost)) "hidden while nothing is being dragged")
        (press-at compositor (getf entry :rect))
        (cf:inject-pointer-motion compositor 100 100)
        (ok (scene:node-visible-p ghost) "a drag shows the window's footprint")
        (ok (= (third (getf entry :rect)) (scene:node-width ghost))
            "at the size the window occupies in the grid")
        (ok (= (fourth (getf entry :rect)) (scene:node-height ghost)))
        (cf:inject-pointer-button compositor :left :released)
        (ok (not (scene:node-visible-p ghost)) "and a release puts it down")))))

(deftest escape-takes-the-overview-away
  (with-rattoon (compositor :width 800 :height 600)
    (let ((view (rattoon:overview-show compositor)))
      (ok (typep view 'rattoon:overview-view) "the command answers the view it made")
      (ok (eq t (cf:inject-key compositor "Escape" :pressed)))
      (cf:inject-key compositor "Escape" :released)
      (ok (null (rattoon:compositor-overview compositor)) "Escape hides it")
      (ok (null (overlay-children compositor)) "and takes its nodes away")
      (ok (null (rattoon:overview-next compositor))
          "with nothing to walk, the walking commands answer NIL"))))

(deftest a-press-with-the-overview-down-does-not-reach-the-client
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (fake-window compositor)
    (rattoon:switch-workspace "2" :compositor compositor)
    (multiple-value-bind (hidden) (fake-window compositor)
      (rattoon:switch-workspace "1" :compositor compositor)
      (let* ((view (rattoon:overview-show compositor))
             (entry (entry-of-client view hidden))
             (before (first (cf:compositor-focus-stack compositor)))
             (group (rattoon:current-workspace compositor)))
        (press-at compositor (getf entry :rect))
        (ok (eq before (first (cf:compositor-focus-stack compositor)))
            "a press on a picture is not a press on the window: the keyboard does not move")
        (ok (rattoon:compositor-overview compositor)
            "and the press keeps the overview up")
        (cf:inject-key compositor "Escape" :pressed)
        (cf:inject-key compositor "Escape" :released)
        (ok (null (rattoon:compositor-overview compositor)) "Escape hides it")
        (ok (eq group (rattoon:current-workspace compositor))
            "and cancelling leaves the group it was showing alone")))))

(deftest the-overview-toggle-shows-and-hides-it
  (with-rattoon (compositor :width 800 :height 600)
    (ok (typep (rattoon:overview-toggle compositor) 'rattoon:overview-view)
        "the first call shows it")
    (ok (null (rattoon:overview-toggle compositor)) "the second hides it")
    (ok (null (rattoon:compositor-overview compositor)))))

(deftest a-tile-draws-a-picture-of-the-window-it-holds
  (with-rattoon (compositor :width 800 :height 600)
    (fake-window compositor :width 200 :height 150)
    (rattoon:overview-show compositor)
    (let ((pictures (remove-if-not (lambda (node) (typep node 'scene:snapshot-node))
                                   (overlay-children compositor))))
      (ok (= 1 (length pictures)) "the window is drawn as a snapshot, not as itself")
      (ok (plusp (scene:node-width (first pictures)))
          "and the picture has the size of the frame it sits in"))))

(deftest a-frame-without-a-bar-draws-no-title-in-an-overview
  ;; The overview shows what the screen shows.  A decoration that draws no bar has no band
  ;; for a title, so the window's name appears nowhere -- and the picture is the whole
  ;; frame, because the client's pixels are the whole frame.
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :bar :never :border-width 0)")
    (fake-window compositor :title "not on screen" :width 200 :height 150)
    (let* ((view (rattoon:overview-show compositor))
           (tile (first (getf (rattoon:overview-view-layout view) :tiles)))
           (frame (first (getf tile :frames))))
      (ok (not (member "not on screen" (overlay-texts compositor) :test #'string=))
          "the window's title is nowhere in the overlay")
      (ok (null (getf frame :bar)) "the frame has no bar to put one in")
      (ok (equal (getf frame :content) (getf frame :rect))
          "and its picture is the whole frame, as the client's pixels are"))))

(deftest a-frame-with-a-bar-puts-the-title-in-the-bar
  ;; A frame that draws a bar draws its title inside it and the picture below: the bar is
  ;; part of the frame, so it is scaled with the frame instead of being laid over the
  ;; client's pixels at the overlay's own font size.
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :bar :always :bar-height 26 :border-width 0)")
    (fake-window compositor :title "in the bar" :width 200 :height 150)
    (let* ((view (rattoon:overview-show compositor))
           (tile (first (getf (rattoon:overview-view-layout view) :tiles)))
           (frame (first (getf tile :frames)))
           (bar (getf frame :bar))
           (content (getf frame :content)))
      (ok (member "in the bar" (overlay-texts compositor) :test #'string=)
          "the title is drawn")
      (ok bar "because the frame has a bar")
      (ok (> (second content) (second (getf frame :rect)))
          "the picture starts below the frame's top")
      (ok (<= (+ (second bar) (fourth bar)) (second content))
          "and where the bar ends: no pixel of the client is under the title")
      (let* ((title (find-if (lambda (node)
                               (and (typep node 'scene:text-node)
                                    (string= "in the bar" (scene:text-node-text node))))
                             (overlay-children compositor)))
             (font (scene:text-node-font title))
             (size (and font
                        (parse-integer font :start (1+ (position #\Space font
                                                                 :from-end t))
                                            :junk-allowed t))))
        (ok (< (scene:node-y title) (second content))
            "the title is in the bar, not over the picture")
        (ok font "and it is shaped, so its size is the picture's")
        (ok (and size (< size 10))
            "at the scaled bar's height, not at the screen font's 10")))))

(deftest an-overview-s-close-box-is-sized-to-its-frame
  ;; The close box is the frame's scale, not eight layout pixels: an eight-pixel square in
  ;; an eight-pixel bar is a red block the width of the bar, and one press target does not
  ;; need to be drawn as though the picture were life size.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 9)
    (apply-rule-config compositor
                       "(set-decoration :bar :always :bar-height 26 :border-width 0)")
    (fake-window compositor :title "close me" :width 200 :height 150)
    (let* ((view (rattoon:overview-show compositor))
           (tile (first (getf (rattoon:overview-view-layout view) :tiles)))
           (frame (first (getf tile :frames)))
           (bar (getf frame :bar))
           (close (getf frame :close)))
      (ok close "the frame has a close box")
      (ok (< (third close) 8) "smaller than the eight-pixel box it used to be")
      (ok (>= (third close) 2) "and still something to press")
      (ok (and bar (>= (second close) (second bar))
               (<= (+ (second close) (fourth close))
                   (+ (second bar) (fourth bar))))
          "drawn inside the bar, where a title bar's own control is"))))

(deftest set-overview-toggles-overview-titles-and-close-boxes
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(set-decoration :bar :always :bar-height 26 :border-width 0)
                        (set-overview :titles nil :close-buttons nil)")
    (fake-window compositor :title "hidden title" :width 200 :height 150)
    (let* ((view (rattoon:overview-show compositor))
           (tile (first (getf (rattoon:overview-view-layout view) :tiles)))
           (frame (first (getf tile :frames))))
      (ok (not (member "hidden title" (overlay-texts compositor) :test #'string=))
          "titles off removes window titles from the overview")
      (ok (member "1" (overlay-texts compositor) :test #'string=)
          "but the workspace label remains")
      (ok (null (getf frame :close))
          "close buttons off removes the frame's close box")
      ;; A live setter refreshes an overview that is already open.
      (rattoon.config:set-overview :titles t :close-buttons t)
      (let* ((fresh (rattoon:compositor-overview compositor))
             (new-frame (first (getf (first (getf (rattoon:overview-view-layout fresh)
                                                 :tiles))
                                     :frames))))
        (ok (member "hidden title" (overlay-texts compositor) :test #'string=)
            "turning titles back on refreshes the open overview")
        (ok (getf new-frame :close)
            "and gives the frame its close box back")))
    (rattoon:overview-hide compositor)))

(deftest set-overview-zoom-caps-the-preview-scale
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (fake-window compositor :width 800 :height 600)
    (let* ((default-view (rattoon:overview-show compositor))
           (default-frame (first (getf (first (getf (rattoon:overview-view-layout
                                                     default-view)
                                                    :tiles))
                                       :frames)))
           (default-width (third (getf default-frame :rect))))
      (rattoon:overview-hide compositor)
      (apply-rule-config compositor "(set-overview :zoom 0.5)")
      (let* ((view (rattoon:overview-show compositor))
             (frame (first (getf (first (getf (rattoon:overview-view-layout view)
                                              :tiles))
                                 :frames)))
             (zoomed-width (third (getf frame :rect))))
        (ok (< zoomed-width default-width)
            "a zoom cap makes the workspace preview smaller")
        (ok (< (abs (- (/ zoomed-width default-width) 0.5)) 0.1)
            "a 0.5 zoom roughly halves the preview"))
      (rattoon:overview-hide compositor))))

(deftest set-switcher-current-workspace-only-filters-the-list
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (multiple-value-bind (elsewhere) (fake-window compositor :title "elsewhere")
      (rattoon:switch-workspace "2" :compositor compositor)
      (multiple-value-bind (one) (fake-window compositor :title "one")
        (multiple-value-bind (two) (fake-window compositor :title "two")
          (declare (ignore elsewhere))
          (apply-rule-config compositor "(set-switcher :current-workspace-only t)")
          (let ((switcher (cf:start-switcher compositor)))
            (ok switcher "the current workspace has two windows to choose between")
            (ok (equal (list one two) (cf:switcher-entries switcher))
                "only the active workspace's windows are listed"))
          (cf:cancel-switcher compositor))))))

(deftest a-bound-key-still-runs-behind-the-overview
  ;; The overlay covers the screen, and the configuration's own keys are not its to eat:
  ;; the console chord is the way out of a session whose keyboard is grabbed (D240), and
  ;; a screenshot binding is how a person shows what the overlay looks like.  Both are
  ;; bindings, and an overlay that swallowed them would trap the person behind it.
  (with-rattoon (compositor :width 800 :height 600)
    (fake-window compositor :width 200 :height 150)
    (let ((calls 0)
          (vt (logior input:+modifier-control+ input:+modifier-mod1+)))
      (cf:add-keybinding compositor "F1" (lambda () (incf calls)) :modifiers vt)
      (rattoon:overview-show compositor)
      (cf:inject-key compositor "Control_L" :pressed)
      (cf:inject-key compositor "Alt_L" :pressed)
      (ok (eq t (cf:inject-key compositor "F1" :pressed))
          "the chord is consumed, by its binding")
      (ok (= 1 calls) "Ctrl+Alt+F1 still runs its command")
      (ok (rattoon:compositor-overview compositor) "and the overview stays up")
      (cf:inject-key compositor "F1" :released)
      (cf:inject-key compositor "Alt_L" :released)
      (cf:inject-key compositor "Control_L" :released)
      (ok (eq t (cf:inject-key compositor "j" :pressed))
          "a key the overview answers itself is still its own")
      (cf:inject-key compositor "j" :released)
      (ok (eq t (cf:inject-key compositor "Escape" :pressed)) "Escape is the overview's")
      (ok (null (rattoon:compositor-overview compositor)) "and closes it")
      (cf:inject-key compositor "Escape" :released))))

(deftest the-overview-paints-the-screen-under-it
  ;; The nodes are what the overview builds; this is what reaches a pixel.  The
  ;; pointer is moved off the corner first, because the arrow is drawn over everything
  ;; and a 16x16 arrow at the origin would be the thing being read.
  (with-rattoon (compositor :width 320 :height 240 :workspace-count 2)
    (fake-window compositor :width 100 :height 80)
    (rattoon:overview-show compositor)
    (cf:inject-pointer-motion compositor 300 220)
    (cf:render-frame compositor)
    (ok (= #xFF101010 (cf:frame-pixel compositor 2 220))
        "the gap between tiles is the overview's own sheet, not the desktop")
    (ok (= #xFF4A4A4A (cf:frame-pixel compositor 100 100))
        "and a frame with a window in it is the frame's rectangle")
    (rattoon:overview-hide compositor)
    (cf:render-frame compositor)
    (ok (not (= #xFF101010 (cf:frame-pixel compositor 2 220)))
        "hiding it gives the screen back")))

;;; ---------------------------------------------------------------------------
;;; Outputs and their workspaces
;;;
;; A session here has one output, because a headless compositor has one screen; a second
;; output is a RATTOON-OUTPUT added to the session's list, which is what a docked machine
;; adds.  Its workspaces are model objects with no scene of their own, so these tests read
;; the model -- which workspace a window joined -- and not pixels.

(defun add-second-output (compositor &key (name "HDMI-A-1") (width 800) (height 600)
                                       (workspace-count 3))
  "Give COMPOSITOR a second output with WORKSPACE-COUNT workspaces, and return it.

NAME is the output's connector name, WIDTH and HEIGHT its size, and WORKSPACE-COUNT
the workspaces it starts with."
  (let ((output (rattoon:make-rattoon-output :name name :width width :height height
                                             :workspace-count workspace-count)))
    (setf (rattoon:compositor-outputs compositor)
          (append (rattoon:compositor-outputs compositor) (list output)))
    output))

;;; ---------------------------------------------------------------------------
;;; A second screen: where it goes, and what happens to its windows
;;;
;;; A card with two connectors gives the session two outputs, the second beside the
;;; first in the shared layout space.  These tests are the model's half: the positions,
;;; the windows a vanished screen leaves behind, and the tree a screen that appears
;;; gets from the file.

(deftest a-relayout-puts-the-outputs-side-by-side
  (with-rattoon (compositor :width 400 :height 300)
    (let ((first (first (rattoon:compositor-outputs compositor)))
          (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                      :x 0 :y 0 :width 320 :height 240
                                      :workspace-count 2)))
      (rattoon:relayout-outputs compositor)
      (ok (= 0 (rattoon:output-x first)) "the first output is at the origin")
      (ok (= 400 (rattoon:output-x second))
          "the second starts where the first one ends")
      (ok (= 400 (cf:output-x (rattoon:output-framework second)))
          "and the framework draws it there, in the shared layout space")
      (ok (equal (list 400 0 320 240)
                 (multiple-value-list
                  (cf:layer-usable-area compositor
                                        :output (rattoon:output-framework second))))
          "its usable area moved with it")
      (ok (= 400 (layout-x second))
          "and its region tree is where its pixels are"))))

(deftest removing-an-output-files-its-windows-onto-the-first
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 320 :height 240 :workspace-count 3)))
      (multiple-value-bind (surface node toplevel) (fake-window compositor)
        (declare (ignore node toplevel))
        (rattoon:assign-client :client surface
                               :workspace (rattoon:output-workspace second "2")
                               :compositor compositor)
        (ok (= 1 (length (rattoon:workspace-windows
                          (rattoon:output-workspace second "2"))))
            "the window is on the second screen's workspace 2")
        (rattoon:remove-output second compositor)
        (let ((slots (rattoon:client-slots surface compositor))
              (remaining (rattoon:output-workspace
                          (first (rattoon:compositor-outputs compositor)) "2")))
          (ok (= 1 (length slots))
              "it has exactly one membership left")
          (ok (eq remaining (first (first slots)))
              "and that membership is on the screen that is left")
          (ok (string= "2" (rattoon:workspace-name (first (first slots))))
              "in the workspace of the same name"))))))

(deftest relocating-recorded-clients-uses-workspace-name-and-selection-fallbacks
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (let ((output (rattoon:focused-output compositor)))
      (multiple-value-bind (first-window) (fake-window compositor)
        (multiple-value-bind (second-window) (fake-window compositor)
          (ok (= 2 (rattoon::relocate-clients
                    compositor
                    (list (list first-window "2")
                          (list second-window "missing"))
                    output))
              "both recorded clients moved")
          (ok (member first-window
                      (rattoon:workspace-windows (rattoon:output-workspace output "2")))
              "a recorded workspace name finds its workspace")
          (ok (member second-window
                      (rattoon:workspace-windows (rattoon:output-selection output)))
              "a missing workspace name falls back to the selected workspace")
          (ok (and (eq output (rattoon:workspace-output
                               (first (first (rattoon:client-slots first-window compositor)))))
                   (eq output (rattoon:workspace-output
                               (first (first (rattoon:client-slots second-window compositor))))))
              "both clients stayed on the target output"))))))

(deftest removing-the-first-output-files-its-windows-onto-the-next
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((first-output (first (rattoon:compositor-outputs compositor))))
      (rattoon:add-output :compositor compositor :name "SECOND-1"
                          :width 320 :height 240 :workspace-count 3)
      (multiple-value-bind (surface) (fake-window compositor)
        (rattoon:assign-client :client surface
                               :workspace (rattoon:output-workspace first-output "2")
                               :compositor compositor)
        (rattoon:remove-output first-output compositor)
        (let ((slots (rattoon:client-slots surface compositor))
              (remaining (rattoon:output-workspace
                          (first (rattoon:compositor-outputs compositor)) "2")))
          (ok (= 1 (length slots)) "the window keeps one membership")
          (ok (eq remaining (first (first slots)))
              "it is filed onto the output that remains")
          (ok (string= "2" (rattoon:workspace-name (first (first slots))))
              "in the workspace of the same name"))))))

(deftest removing-an-output-removes-the-discarded-chromes-nodes
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 320 :height 240 :workspace-count 2))
           (region second))
      (multiple-value-bind (surface) (fake-window compositor)
        (rattoon:assign-client :client surface :workspace (rattoon:output-selection region)
                               :compositor compositor)
        (let ((frame (rattoon:window-frame surface compositor)))
          (ok (not (null (rattoon::frame-decoration-nodes frame)))
              "the frame has chrome before its output goes")
          (rattoon:remove-output second compositor)
          (ok (null (rattoon::frame-decoration-nodes frame))
              "removing the output takes the old frame's nodes out of the scene"))))))

(deftest a-vanished-output-gives-its-windows-back-when-it-returns
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((second (rattoon:add-output :compositor compositor :name "HDMI-A-1"
                                       :width 320 :height 240 :workspace-count 3)))
      (multiple-value-bind (surface node toplevel) (fake-window compositor)
        (declare (ignore node toplevel))
        (rattoon:assign-client :client surface
                               :workspace (rattoon:output-workspace second "2")
                               :compositor compositor)
        (rattoon:remove-output second compositor)
        (ok (string= "2" (rattoon:workspace-name
                           (first (first (rattoon:client-slots surface compositor)))))
            "a vanished output files its window into the same-named workspace of the first")
        (let ((returned (rattoon:add-output :compositor compositor :name "HDMI-A-1"
                                            :width 320 :height 240
                                            :workspace-count 3)))
          (destructuring-bind (workspace frame)
              (first (rattoon:client-slots surface compositor))
            (declare (ignore frame))
            (ok (eq returned (rattoon:workspace-output workspace))
                "the window is back in the returning output")
            (ok (string= "2" (rattoon:workspace-name workspace))
                "and in the workspace it was in")))))))

(deftest a-returning-output-shows-the-workspace-it-was-showing
  (with-rattoon (compositor :width 400 :height 300)
    (let ((second (rattoon:add-output :compositor compositor :name "HDMI-A-1"
                                      :width 320 :height 240 :workspace-count 3)))
      (rattoon:switch-workspace "3" :output second :compositor compositor)
      (rattoon:remove-output second compositor)
      (let ((returned (rattoon:add-output :compositor compositor :name "HDMI-A-1"
                                          :width 320 :height 240 :workspace-count 3)))
        (ok (string= "3" (rattoon:workspace-name (rattoon:output-selection returned)))
            "the output shows the workspace it was showing when it went away")))))

(deftest a-connector-becomes-a-screen-of-its-own
  (with-rattoon (compositor :width 400 :height 300)
    (let ((vt-output (make-instance 'cf.backend.vt:vt-output :path "/dev/dri/card0")))
      (setf (cf.backend.vt:vt-output-connector-name vt-output) "DP-1"
            (cf.backend.vt:vt-output-width vt-output) 640
            (cf.backend.vt:vt-output-height vt-output) 480)
      ;; A VT session always has its first screen; a headless one has none, so the
      ;; test gives the session the screen it would have had on a card.
      (setf (rattoon:session-screens rattoon:*session*)
            (list (rattoon:make-vt-screen
                   :output (first (rattoon:compositor-outputs compositor)))))
      (let* ((screen (rattoon:add-vt-screen rattoon:*session* vt-output))
             (output (rattoon:vt-screen-output screen))
             (state (rattoon:output-framework output)))
        (ok (= 2 (length (rattoon:compositor-outputs compositor)))
            "the session has a second output")
        (ok (= 2 (length (rattoon:session-screens rattoon:*session*)))
            "and a second screen behind it")
        (ok (string= "DP-1" (rattoon:output-name output))
            "named after its connector")
        (ok (= 640 (rattoon:output-width output)))
        (ok (= 400 (rattoon:output-x output))
            "placed beside the first screen")
        (ok (null (cf:output-target state))
            "the framework makes no target: the card prepares every frame")
        (ok (functionp (cf.compositor:output-frame-preparer state))
            "the screen has its own frame seam")
        (ok (functionp (cf.compositor:output-power-hook state))
            "and its own signal switch")
        (ok (null (cf.compositor:compositor-frame-preparer compositor))
            "the compositor's seam was not overwritten by the second screen")
        (multiple-value-bind (surface node toplevel) (fake-window compositor)
          (declare (ignore node toplevel))
          (rattoon:assign-client :client surface
                                 :workspace (rattoon:output-selection output)
                                 :compositor compositor)
          (rattoon:remove-vt-screen rattoon:*session* screen)
          (ok (= 1 (length (rattoon:compositor-outputs compositor)))
              "the screen is gone from the model")
          (ok (= 1 (length (rattoon:session-screens rattoon:*session*)))
              "and from the session")
          (ok (eq (rattoon:output-workspace
                   (first (rattoon:compositor-outputs compositor)) "1")
                  (first (first (rattoon:client-slots surface compositor))))
              "its window came with it, filed onto the first screen"))))))

(deftest screens-on-a-second-card-are-named-with-their-card
  ;; Two cards can each report a connector called HDMI-A-1, while an output name is what
  ;; a configuration and a rule key on.  The first card keeps the
  ;; plain connector name every single-card configuration already uses; a screen on a
  ;; later card is prefixed with its card node (D275).
  (with-rattoon (compositor :width 400 :height 300)
    (let ((session rattoon:*session*))
      (setf (rattoon:session-screens session)
            (list (rattoon:make-vt-screen
                   :vt-output (make-instance 'cf.backend.vt:vt-output
                                             :path "/dev/dri/card1")
                   :output (first (rattoon:compositor-outputs compositor)))))
      (let* ((second-vt (make-instance 'cf.backend.vt:vt-output
                                       :path "/dev/dri/card2"))
             (first-vt (make-instance 'cf.backend.vt:vt-output
                                      :path "/dev/dri/card1")))
        (setf (cf.backend.vt:vt-output-connector-name second-vt) "HDMI-A-1"
              (cf.backend.vt:vt-output-width second-vt) 640
              (cf.backend.vt:vt-output-height second-vt) 480
              (cf.backend.vt:vt-output-connector-name first-vt) "DP-1"
              (cf.backend.vt:vt-output-width first-vt) 800
              (cf.backend.vt:vt-output-height first-vt) 600)
        (let ((second (rattoon:add-vt-screen session second-vt))
              (same (rattoon:add-vt-screen session first-vt)))
          (ok (string= "card2-HDMI-A-1" (rattoon:output-name (rattoon:vt-screen-output second)))
              "a screen on the second card carries the card node in its name")
          (ok (string= "DP-1" (rattoon:output-name (rattoon:vt-screen-output same)))
              "a second connector on the first card keeps its connector name"))))))

(deftest removing-a-cards-root-hands-its-descriptor-to-a-sharer
  ;; A card's root screen owns the seat descriptor while every other connector on that
  ;; card borrows it.  Removing the owner while a borrower is still showing has to move
  ;; the descriptor, not close the card underneath a working screen (D275).
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((session rattoon:*session*)
           (root-vt (make-instance 'cf.backend.vt:vt-output :path "/dev/dri/card1"))
           (device (list :card-device)))
      (setf (cf.backend.vt:vt-output-device root-vt) device
            (cf.backend.vt:vt-output-device-id root-vt) 41
            (rattoon:session-screens session)
            (list (rattoon:make-vt-screen
                   :vt-output root-vt
                   :output (first (rattoon:compositor-outputs compositor)))))
      (let* ((shared-vt (make-instance 'cf.backend.vt:vt-output
                                       :path "/dev/dri/card1" :share root-vt))
             (other-vt (make-instance 'cf.backend.vt:vt-output
                                      :path "/dev/dri/card1" :share root-vt)))
        (setf (cf.backend.vt:vt-output-connector-name shared-vt) "DP-1"
              (cf.backend.vt:vt-output-connector-name other-vt) "DP-2")
        (rattoon:add-vt-screen session shared-vt)
        (rattoon:add-vt-screen session other-vt)
        (rattoon:remove-vt-screen session (first (rattoon:session-screens session)))
        (ok (null (cf.backend.vt:vt-output-device root-vt))
            "the removed root no longer owns the card")
        (ok (eq device (cf.backend.vt:vt-output-device shared-vt))
            "the earliest sharer now owns the card's descriptor")
        (ok (= 41 (cf.backend.vt:vt-output-device-id shared-vt))
            "and its seat device id")
        (ok (null (cf.backend.vt:vt-output-share-source shared-vt))
            "so it is a root instead of a sharer")
        (ok (eq shared-vt (cf.backend.vt:vt-output-share-source other-vt))
            "and the other sharer now borrows from it")
        (ok (= 2 (length (rattoon:session-screens session)))
            "both remaining screens are still on the session")))))

(defclass fake-card ()
  ((connectors :initarg :connectors :initform nil :accessor fake-card-connectors)
   (modes :initarg :modes :initform nil :accessor fake-card-modes))
  (:documentation "A card whose connector list and modes a test decides."))

(defmethod cf.backend.drm:drm-inventory ((device fake-card) &key (probe t))
  (declare (ignore probe))
  (cf.backend.drm::%make-drm-inventory
   :connectors (loop for name in (fake-card-connectors device)
                     collect (cf.backend.drm::%make-drm-connector
                              :name name :status :connected
                              :encoder-id 5 :encoders '(5)
                              :modes (fake-card-modes device)))))

(defun make-test-mode (name width height refresh)
  "A DRM mode NAME of WIDTH x HEIGHT and REFRESH hertz for mode-selection tests."
  (let* ((pixels (* width height))
         (milli (round (* refresh 1000)))
         (clock (max 1 (round (/ (* milli pixels) 1000000)))))
    (cf.backend.drm::%make-drm-mode
     :name name :clock clock
     :hdisplay width :hsync-start width :hsync-end width :htotal width :hskew 0
     :vdisplay height :vsync-start height :vsync-end height :vtotal height
     :vscan 0 :vrefresh (round refresh) :flags 0 :type 0)))

(deftest a-plugged-in-connector-is-found-by-its-name
  (let* ((vt-output (make-instance 'cf.backend.vt:vt-output :path "/dev/dri/card0"))
         (card (make-instance 'fake-card :connectors '("HDMI-A-1" "DP-1"))))
    (setf (cf.backend.vt:vt-output-device vt-output) card)
    (ok (equal '("HDMI-A-1" "DP-1") (rattoon:vt-connected-connectors vt-output))
        "the card's connected connectors, in its own order")
    (setf (fake-card-connectors card) '("HDMI-A-1"))
    (ok (equal '("HDMI-A-1") (rattoon:vt-connected-connectors vt-output))
        "and a cable that went is no longer listed")))

(deftest a-connector-poll-with-no-card-changes-nothing
  (with-rattoon (compositor :width 400 :height 300)
    (setf (rattoon:session-screens rattoon:*session*)
          (list (rattoon:make-vt-screen
                 :vt-output (make-instance 'cf.backend.vt:vt-output
                                           :path "/dev/dri/card0"
                                           :device (make-instance
                                                    'fake-card :connectors '()))
                 :output (first (rattoon:compositor-outputs compositor)))))
    (ok (null (rattoon:poll-connectors rattoon:*session*))
        "a card with no connector answers no change")
    (ok (null (rattoon:poll-connectors rattoon:*session*))
        "and so does the next poll, however soon it comes")))

(deftest two-screens-do-not-share-one-cursor-plane
  (with-rattoon (compositor :width 400 :height 300)
    (let ((session rattoon:*session*)
          (output (first (rattoon:compositor-outputs compositor))))
      (setf (rattoon:session-screens session)
            (list (rattoon:make-vt-screen
                   :vt-output (make-instance 'cf.backend.vt:vt-output :path "one")
                   :output output)))
      (rattoon:sync-screen-cursor-plane session)
      (ok (functionp (cf:compositor-cursor-mover compositor))
          "one screen gets the card's cursor plane")
      (setf (rattoon:session-screens session)
            (append (rattoon:session-screens session)
                    (list (rattoon:make-vt-screen
                           :vt-output (make-instance 'cf.backend.vt:vt-output :path "two")
                           :output output))))
      (rattoon:sync-screen-cursor-plane session)
      (ok (null (cf:compositor-cursor-mover compositor))
          "two screens have no one plane to share, so the frames paint the pointer")
      (setf (rattoon:session-screens session)
            (list (first (rattoon:session-screens session))))
      (rattoon:sync-screen-cursor-plane session)
      (ok (functionp (cf:compositor-cursor-mover compositor))
          "and the plane comes back when one screen is left"))))

;;; ---------------------------------------------------------------------------
;;; Session settings: an output's mode and scale, and the keyboard
;;;
;;; Both are session-wide facts a file may name: the screen's size and the layout the
;;; keyboard produces.  A headless session is the test's screen, so a mode is a resize
;;; and a scale is a bigger target; the card's half is the VT backend's own tests.

(deftest applying-an-output-setting-resizes-the-screen
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(configure-output \"output-1\" :mode \"640x480\")")
    (let ((output (first (rattoon:compositor-outputs compositor))))
      (ok (= 640 (rattoon:output-width output)))
      (ok (= 480 (rattoon:output-height output)))
      (ok (= 640 (cf:output-width (rattoon:output-framework output)))
          "the framework output is the same size")
      (ok (= 640 (layout-width output))
          "and the region tree fits the new screen"))))

(deftest set-output-geometry-writes-the-owner-and-fits-the-screen
  (with-rattoon (compositor :width 800 :height 600)
    (let ((output (rattoon:focused-output compositor)))
      (ok (eq output (rattoon:set-output-geometry output
                                                  :x 10 :y 20
                                                  :width 640 :height 480))
          "the command returns the output")
      (ok (and (= 10 (rattoon:output-x output))
               (= 20 (rattoon:output-y output))
               (= 640 (rattoon:output-width output))
               (= 480 (rattoon:output-height output)))
          "the accessors read the new rectangle")
      (ok (and (= 10 (cf:output-x (rattoon:output-framework output)))
               (= 20 (cf:output-y (rattoon:output-framework output)))
               (= 640 (cf:output-width (rattoon:output-framework output)))
               (= 480 (cf:output-height (rattoon:output-framework output))))
          "and the framework output is the owner that changed")
      (let ((region output))
        (ok (and (= 10 (layout-x region))
                 (= 20 (layout-y region))
                 (= 640 (layout-width region))
                 (= 480 (layout-height region)))
            "the region tree follows without a copy pass"))
      (ok (eq output (rattoon:set-output-geometry output :scale 2))
          "a scale alone is accepted")
      (ok (= 2 (rattoon:output-scale output)))
      (ok (= 2 (cf:output-scale (rattoon:output-framework output))))
      (ok (= 640 (rattoon:output-width output))
          "and a memory output keeps its layout size")
      (ok (signals (rattoon:set-output-geometry output :scale 0) 'error)
          "a non-positive scale is refused"))))

(deftest set-output-geometry-updates-a-model-only-output
  (with-rattoon (compositor :width 400 :height 300)
    (let ((output (add-second-output compositor :name "HDMI-A-1"
                                                :width 320 :height 240)))
      (ok (null (rattoon:output-framework output))
          "the second output here has no framework behind it")
      (ok (eq output (rattoon:set-output-geometry output
                                                  :x 400 :y 0
                                                  :width 640 :height 480))
          "the fallback owner takes the new geometry")
      (ok (and (= 400 (rattoon:output-x output))
               (= 640 (rattoon:output-width output))
               (= 480 (rattoon:output-height output)))
          "the model accessors read the fallback slots")
      (let ((region output))
        (ok (and (= 400 (layout-x region))
                 (= 640 (layout-width region))
                 (= 480 (layout-height region)))
            "and its region tree is fitted without a framework callback")))))

(deftest a-vt-mode-the-connector-refuses-leaves-the-size-and-keeps-its-scale
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((output (rattoon:focused-output compositor))
           (vt-output (make-instance 'cf.backend.vt:vt-output
                                     :path "/dev/dri/card0"))
           (card (make-instance 'fake-card :connectors '("HDMI-A-1"))))
      (setf (cf.backend.vt:vt-output-device vt-output) card
            (cf.backend.vt:vt-output-connector-name vt-output) "HDMI-A-1"
            (cf.backend.vt:vt-output-width vt-output) 400
            (cf.backend.vt:vt-output-height vt-output) 300)
      (setf (rattoon:output-screen output) vt-output)
      (ok (null (rattoon:set-output-geometry output :width 640 :height 480))
          "a mode the connector does not offer is refused")
      (ok (and (= 400 (rattoon:output-width output))
               (= 300 (rattoon:output-height output)))
          "the screen keeps the size it had")
      (ok (null (rattoon:set-output-geometry output
                                             :scale 2
                                             :width 640 :height 480))
          "the mode is still refused when a scale came with it")
      (ok (= 2 (rattoon:output-scale output))
          "the scale applied before the refusal stays")
      (ok (and (= 200 (rattoon:output-width output))
               (= 150 (rattoon:output-height output)))
          "and the VT layout follows the current mode at the new scale"))))

(deftest configure-output-can-turn-adaptive-sync-on-and-off
  (with-rattoon (compositor :width 400 :height 300)
    (let ((output (first (cf:compositor-outputs compositor))))
      (ok (not (cf:output-adaptive-sync-p output))
          "adaptive sync is off unless asked for")
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :adaptive-sync t)")
      (ok (cf:output-adaptive-sync-p output)
          ":adaptive-sync t records the request on the output")
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :adaptive-sync nil)")
      (ok (not (cf:output-adaptive-sync-p output))
          ":adaptive-sync nil turns it back off")
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :adaptive-sync-p t)")
      (ok (cf:output-adaptive-sync-p output)
          "the -p spelling is accepted too"))))

(deftest configure-output-parses-vrr-tearing-and-direct-scanout
  (ok (eq :disabled (rattoon::parse-vrr-policy-value "disabled"))
      "a string policy is accepted")
  (ok (eq :fullscreen-any (rattoon::parse-vrr-policy-value "fullscreen_any"))
      "the underscore spelling maps to :fullscreen-any")
  (dolist (bad '(:sometimes "sometimes" 3))
    (ok (null (rattoon::parse-vrr-policy-value bad))
        (format nil "~S is not a VRR policy" bad)))
  (with-rattoon (compositor :width 400 :height 300)
    (let ((output (first (cf:compositor-outputs compositor))))
      (ok (cf:output-tearing-allowed-p output)
          "tearing is allowed by default")
      (ok (cf:output-direct-scanout-allowed-p output)
          "direct scanout is allowed by default")
      (apply-rule-config compositor "(configure-output \"output-1\" :vrr :always)")
      (ok (cf:output-adaptive-sync-p output)
          ":vrr :always turns adaptive sync on")
      (apply-rule-config compositor "(configure-output \"output-1\" :adaptive-sync nil)")
      (ok (not (cf:output-adaptive-sync-p output))
          ":adaptive-sync nil is a :disabled alias")
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :adaptive-sync nil :vrr :always)")
      (ok (cf:output-adaptive-sync-p output)
          ":vrr wins when both :vrr and :adaptive-sync are given")
      (ok (handler-case
              (progn (apply-rule-config
                      compositor "(configure-output \"output-1\" :vrr :sometimes)")
                     nil)
            (error () t))
          "an unknown VRR policy is refused")
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :tearing nil :direct-scanout nil)")
      (ok (not (cf:output-tearing-allowed-p output))
          ":tearing nil closes the gate on the framework output")
      (ok (not (cf:output-direct-scanout-allowed-p output))
          ":direct-scanout nil closes the scanout gate on the framework output"))))

(deftest configure-output-display-features-reset-on-reload
  (with-rattoon (compositor :width 400 :height 300)
    (let ((output (first (cf:compositor-outputs compositor))))
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :vrr :always :tearing nil :direct-scanout nil)")
      (ok (cf:output-adaptive-sync-p output) "the first file turns adaptive sync on")
      (ok (not (cf:output-tearing-allowed-p output))
          "and closes the tearing gate")
      (ok (not (cf:output-direct-scanout-allowed-p output))
          "and closes the direct-scanout gate")
      (apply-rule-config compositor "(configure-output \"output-1\" :scale 1)")
      (ok (not (cf:output-adaptive-sync-p output))
          "a reload omitting :vrr turns adaptive sync back off")
      (ok (cf:output-tearing-allowed-p output)
          "a reload omitting :tearing restores the default")
      (ok (cf:output-direct-scanout-allowed-p output)
          "a reload omitting :direct-scanout restores the default"))))

(deftest configure-output-vrr-policies-follow-fullscreen-and-workspaces
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (let ((output (first (cf:compositor-outputs compositor))))
      (apply-rule-config compositor "(configure-output \"output-1\" :vrr :fullscreen)")
      (ok (not (cf:output-adaptive-sync-p output))
          ":fullscreen keeps adaptive sync off with no fullscreen window")
      (multiple-value-bind (surface node toplevel shell)
          (fake-window compositor)
        (declare (ignore node shell))
        (ok (srv:toplevel-fullscreen-requested surface toplevel nil)
            "the window goes fullscreen on output-1")
        (ok (cf:output-adaptive-sync-p output)
            ":fullscreen turns adaptive sync on for a shown fullscreen window")
        (rattoon:switch-workspace 2 :compositor compositor)
        (ok (not (cf:output-adaptive-sync-p output))
            "leaving the fullscreen workspace turns it off")
        (rattoon:switch-workspace 1 :compositor compositor)
        (ok (cf:output-adaptive-sync-p output)
            "coming back turns it on again")
        (srv:unset-toplevel-fullscreen toplevel)
        (srv:toplevel-fullscreen-ended surface toplevel)
        (ok (not (cf:output-adaptive-sync-p output))
            "leaving fullscreen turns it off"))
      (apply-rule-config compositor "(configure-output \"output-1\" :vrr :fullscreen-any)")
      (multiple-value-bind (surface node toplevel shell)
          (fake-window compositor)
        (declare (ignore node shell))
        (srv:toplevel-fullscreen-requested surface toplevel nil)
        (ok (cf:output-adaptive-sync-p output)
            ":fullscreen-any turns adaptive sync on with a fullscreen window")
        (rattoon:switch-workspace 2 :compositor compositor)
        (ok (cf:output-adaptive-sync-p output)
            ":fullscreen-any keeps it on after switching away")
        (srv:unset-toplevel-fullscreen toplevel)
        (srv:toplevel-fullscreen-ended surface toplevel)
        (ok (not (cf:output-adaptive-sync-p output))
            "leaving fullscreen turns it off even from another group")))))

(deftest a-fullscreen-window-fills-the-usable-area-without-chrome
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 8 :margin 12)
                        (set-decoration :border-width 2 :outer-border-width 2 :radius 8
                                        :bar :always :bar-height 20
                                        :shadow-enabled t :shadow-blur 8
                                        :shadow-colour \"#00000080\")
                        (add-window-rule :app-id \"other\" :float t)")
    (multiple-value-bind (other-surface) (fake-window compositor :app-id "other")
      (declare (ignore other-surface))
      (multiple-value-bind (surface node toplevel)
          (fake-window compositor :app-id "game" :width 200 :height 150)
        (declare (ignore node))
        (ok (srv:toplevel-fullscreen-requested surface toplevel nil)
            "the window goes fullscreen")
        (let* ((frame (rattoon:window-frame surface compositor))
               (drawing (rattoon:frame-drawing-decoration frame))
               (nodes (rattoon:frame-decoration-nodes frame)))
          (ok (equal '(0 0 800 600) (rattoon::frame-decoration-nodes-rect nodes))
              "the fullscreen frame fills the usable area, ignoring gaps and margin")
          (ok (= 0 (rattoon:decoration-border-width drawing))
              "and draws no inner border")
          (ok (= 0 (rattoon:decoration-outer-border-width drawing))
              "no outer border")
          (ok (eq :never (rattoon:decoration-bar drawing))
              "no title bar")
          (ok (= 0 (rattoon:decoration-radius drawing))
              "no corner radius")
          (ok (eq nil (rattoon:decoration-shadow-enabled drawing))
              "and no shadow")
          (ok (equal '(0 0) (node-position surface))
              "the client sits at the fullscreen origin")
          (ok (not (scene:node-visible-p (cf:surface-scene-node other-surface)))
              "the other frame's window is hidden")
          (ok (not (scene:node-visible-p
                    (rattoon::frame-decoration-nodes-border nodes)))
              "the border node is hidden")
          (ok (not (scene:node-visible-p
                    (rattoon::frame-decoration-nodes-title nodes)))
              "the title node is hidden")
          (ok (not (scene:node-visible-p
                    (rattoon::frame-decoration-nodes-shadow nodes)))
              "and the shadow node is hidden")
          (destructuring-bind (width height states) (first (configure-shapes toplevel))
            (ok (= 800 width) "the client is configured for the fullscreen width")
            (ok (= 600 height) "and height")
            (ok (member xdg:+xdg-toplevel-state-fullscreen+ states)
                "with the fullscreen state")))
        (srv:unset-toplevel-fullscreen toplevel)
        (srv:toplevel-fullscreen-ended surface toplevel)
        (let* ((frame (rattoon:window-frame surface compositor))
               (drawing (rattoon:frame-drawing-decoration frame)))
          (ok (= 2 (rattoon:decoration-border-width drawing))
              "leaving fullscreen brings the border back")
          (ok (eq :always (rattoon:decoration-bar drawing))
              "and the title bar")
          (ok (scene:node-visible-p (cf:surface-scene-node other-surface))
              "and the other frame is visible again"))))))

(deftest opaque-fullscreen-covers-the-desktop-and-ignores-rule-opacity
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((wallpaper (scene:make-rect-node 400 300 #xFF00FF00))
          (stripe (scene:make-rect-node 8 300 #xFF0000FF)))
      (scene:scene-add-node (cf:compositor-scene compositor) wallpaper :x 0 :y 0)
      (scene:scene-add-node (cf:compositor-scene compositor) stripe :x 196 :y 0))
    (apply-rule-config compositor
                       "(set-blur :enabled t :radius 8)
                        (set-decoration :border-width 0 :bar :never
                          :background-active \"#00000000\"
                          :background-inactive \"#00000000\")
                        (add-window-rule :app-id \"movie\" :opacity 0.5)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "movie" :width 400 :height 300)
      (declare (ignore node))
      (srv:toplevel-fullscreen-requested surface toplevel nil)
      (ok (< (abs (- (scene:node-opacity (cf:surface-scene-node surface)) 0.5d0))
             1d-5)
          "without the option the fullscreen window keeps its rule opacity")
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (ok (= #xFF00FF00 (cf:frame-pixel compositor 100 150))
          "and a translucent fullscreen window shows the desktop behind it")
      (let ((blurred (cf:frame-pixel compositor 196 150)))
        (ok (and (not (= #xFF00FF00 blurred))
                 (not (= #xFF0000FF blurred)))
            (format nil "and the configured blur softens that desktop, got ~8,'0X"
                    blurred)))
      (apply-rule-config compositor
                         "(set-decoration :opaque-fullscreen t :border-width 0
                            :bar :never
                            :background-active \"#00000000\"
                            :background-inactive \"#00000000\")
                          (add-window-rule :app-id \"movie\" :opacity 0.5)")
      (rattoon:apply-layout compositor)
      (ok (eq t (rattoon:compositor-opaque-fullscreen compositor))
          "the option is in force after the reload")
      (ok (= 1d0 (scene:node-opacity (cf:surface-scene-node surface)))
          "with :opaque-fullscreen the fullscreen window ignores its rule opacity")
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (ok (= #xFF000000 (cf:frame-pixel compositor 100 150))
          "and the opaque backdrop covers the desktop behind the translucent client")
      (setf (srv:shm-buffer-format (srv:surface-current-buffer surface)) 1)
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (nodes (rattoon:frame-decoration-nodes frame)))
        (ok (not (scene:node-visible-p
                  (rattoon::frame-decoration-nodes-background nodes)))
            "an opaque fullscreen client needs no backdrop item")))))

(deftest applying-a-scale-makes-the-target-bigger
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor "(configure-output \"output-1\" :scale 2)")
    (let ((output (first (rattoon:compositor-outputs compositor))))
      (ok (= 2 (rattoon:output-scale output)))
      (ok (= 2 (cf:output-scale (rattoon:output-framework output))))
      (ok (= 400 (rattoon:output-width output))
          "the layout size is unchanged")
      (ok (= 800 (cf.render:target-width
                  (cf:output-target (rattoon:output-framework output))))
          "while the target is twice as many device pixels"))))

(deftest a-fractional-scale-is-a-positive-ratio-the-model-keeps-exactly
  ;; 1.5 read by the Lisp reader is a single float; the setter stores the ratio it names
  ;; so that a configuration and a query both say 3/2 rather than two
  ;; slightly different numbers.  The layout size is unchanged and the target is the
  ;; layout times the ratio, rounded.
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor "(configure-output \"output-1\" :scale 1.5)")
    (let ((output (first (rattoon:compositor-outputs compositor))))
      (ok (= 3/2 (rattoon:output-scale output))
          "1.5 is the ratio 3/2 in the model")
      (ok (= 3/2 (cf:output-scale (rattoon:output-framework output)))
          "and the framework output draws at it")
      (ok (= 400 (rattoon:output-width output))
          "the layout size is unchanged")
      (ok (= 600 (cf.render:target-width
                  (cf:output-target (rattoon:output-framework output))))
          "while the target is 400 times 3/2 device pixels")
      (ok (= 450 (cf.render:target-height
                  (cf:output-target (rattoon:output-framework output))))))
    (apply-rule-config compositor "(configure-output \"output-1\" :scale 3/2)")
    (ok (= 3/2 (rattoon:output-scale (first (rattoon:compositor-outputs compositor))))
        "a ratio written as a ratio is the same scale")))

(deftest a-mode-becomes-a-layout-size-by-dividing-by-the-scale
  ;; A card's mode is device pixels; a layout, a region tree and a configuration work in
  ;; layout coordinates, so every caller that turns one into the other divides by the
  ;; scale, and rounds up: a screen one device pixel past a whole multiple keeps a layout
  ;; column for that pixel.  A caller that skipped the division -- the branch a VT switch
  ;; takes when the screen comes back -- laid a 3840x2160 panel out as 3840x2160 at 3/2
  ;; and drew a 5760x3240 desktop into it (D235).
  (multiple-value-bind (width height) (rattoon:layout-size-for-mode 3840 2160 3/2)
    (ok (= 2560 width) "3840x2160 at 3/2 is a 2560-wide layout")
    (ok (= 1440 height) "and 1440 tall"))
  (multiple-value-bind (width height) (rattoon:layout-size-for-mode 3840 2160 2)
    (ok (= 1920 width) "the same panel at 2 is 1920 wide")
    (ok (= 1080 height) "and 1080 tall"))
  (multiple-value-bind (width height) (rattoon:layout-size-for-mode 1001 667 3/2)
    (ok (= 668 width) "a mode one pixel past a whole multiple rounds up, not down")
    (ok (= 445 height) "and so does the other axis")))

(deftest a-scale-that-is-not-positive-is-refused
  (with-rattoon (compositor :width 400 :height 300)
    (dolist (text '("(configure-output \"output-1\" :scale 0)"
                    "(configure-output \"output-1\" :scale -2)"
                    "(configure-output \"output-1\" :scale \"big\")"))
      (ok (handler-case (progn (apply-rule-config compositor text) nil)
            (error () t))
          (format nil "~A is not a scale" text)))
    (ok (= 1 (rattoon:output-scale (first (rattoon:compositor-outputs compositor))))
        "and the session keeps the scale it had")))

(deftest configure-output-parses-modes-refreshes-and-keywords
  (ok (equal '(:kind :size :width 640 :height 480)
             (rattoon::parse-output-mode-value "640x480"))
      "a plain size keeps its historical form")
  (ok (equal '(:kind :size :width 640 :height 480 :refresh 60)
             (rattoon::parse-output-mode-value "640x480@60"))
      "an @rate adds a refresh request")
  (ok (equal '(:kind :size :width 640 :height 480 :refresh 2997/50)
             (rattoon::parse-output-mode-value "640x480@59.94"))
      "a fractional refresh is stored as the exact ratio it names")
  (ok (equal '(:kind :highest-refresh)
             (rattoon::parse-output-mode-value :highest-refresh))
      ":highest-refresh is a mode keyword")
  (ok (equal '(:kind :highest-resolution)
             (rattoon::parse-output-mode-value "highest_resolution"))
      "the underscore spelling is accepted too")
  (dolist (bad '("640x480@" "640x480@0" "640x480@fast" "highest" "640x480@-60"))
    (ok (null (rattoon::parse-output-mode-value bad))
        (format nil "~S is not an output mode" bad))))

(deftest configure-output-records-a-refresh-and-a-request-only-mode
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor "(configure-output \"output-1\" :mode \"640x480@75\")")
    (let ((output (first (rattoon:compositor-outputs compositor))))
      (ok (and (= 640 (rattoon:output-width output))
               (= 480 (rattoon:output-height output)))
          "the size applied")
      (ok (= 75000 (cf:output-refresh (rattoon:output-framework output)))
          "and the refresh is recorded on the framework output")
      (ok (equal '(:kind :size :width 640 :height 480 :refresh 75)
                 (getf (rattoon::configured-output-options compositor output) :mode))
          "the remembered spec keeps the refresh for a screen that appears later"))
    (apply-rule-config compositor "(configure-output \"output-1\" :mode :highest-refresh)")
    (ok (and (= 640 (rattoon:output-width (first (rattoon:compositor-outputs compositor))))
             (= 480 (rattoon:output-height (first (rattoon:compositor-outputs compositor)))))
        "a keyword on an output with no advertised modes keeps the mode it has")
    (dolist (bad '("(configure-output \"output-1\" :mode \"640x480@0\")"
                   "(configure-output \"output-1\" :mode \"640x480@fast\")"
                   "(configure-output \"output-1\" :mode :fastest)"
                   "(configure-output \"output-1\" :transform :90)"))
      (ok (handler-case (progn (apply-rule-config compositor bad) nil)
            (error () t))
          (format nil "~A is refused" bad)))
    (ok (= 640 (rattoon:output-width (first (rattoon:compositor-outputs compositor))))
        "a refused mode leaves the screen as it was")))

(deftest output-mode-keywords-and-refresh-choose-connector-modes
  (let* ((m4k (make-test-mode "3840x2160@60" 3840 2160 60))
         (m144 (make-test-mode "1920x1080@144" 1920 1080 144))
         (m60 (make-test-mode "1920x1080@60" 1920 1080 60))
         (m5994 (make-test-mode "1920x1080@59.94" 1920 1080 5994/100))
         (modes (list m60 m5994 m144 m4k)))
    (ok (eq m144 (rattoon::output-mode-choice modes :highest-refresh))
        ":highest-refresh takes the highest refresh first")
    (ok (eq m4k (rattoon::output-mode-choice modes :highest-resolution))
        ":highest-resolution takes the most pixels first")
    (ok (eq m60 (cf.backend.vt::vt-mode-for modes 1920 1080 :refresh 60))
        "a refresh of 60 picks the 60 Hz mode over 59.94")
    (ok (eq m5994 (cf.backend.vt::vt-mode-for (list m60 m5994) 1920 1080
                                             :refresh 5994/100))
        "and 59.94 picks the 59.94 Hz mode")
    (ok (null (cf.backend.vt::vt-mode-for (list m60) 1920 1080 :refresh 120))
        "a refresh the monitor does not offer is refused")
    (ok (eq m60 (cf.backend.vt::vt-mode-for modes 1920 1080))
        "without a refresh the first mode of that size is kept"))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((output (first (rattoon:compositor-outputs compositor)))
           (vt-output (make-instance 'cf.backend.vt:vt-output :path "/dev/dri/card0"))
           (card (make-instance 'fake-card
                                :connectors '("HDMI-A-1")
                                :modes (list (make-test-mode "1920x1080@144" 1920 1080 144)
                                             (make-test-mode "1280x720@60" 1280 720 60)))))
      (setf (cf.backend.vt:vt-output-device vt-output) card
            (cf.backend.vt:vt-output-connector-name vt-output) "HDMI-A-1"
            (rattoon:output-screen output) vt-output)
      (let ((resolved (rattoon::resolve-output-mode-spec
                       output '(:kind :highest-refresh) 2)))
        (ok (and (= 960 (getf resolved :width))
                 (= 540 (getf resolved :height)))
            "a keyword turns the chosen physical mode into a layout size at the scale")
        (ok (= 144 (getf resolved :refresh))
            "and carries the chosen mode's refresh"))
      (let ((resolved (rattoon::resolve-output-mode-spec
                       output '(:kind :highest-resolution) 1)))
        (ok (and (= 1920 (getf resolved :width))
                 (= 1080 (getf resolved :height))))
        (ok (= 144 (getf resolved :refresh)))))))

(deftest configure-output-position-wins-over-the-automatic-layout
  (with-rattoon (compositor :width 400 :height 300)
    (let ((second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                      :width 320 :height 240 :workspace-count 2)))
      (apply-rule-config
       compositor
       "(configure-output \"SECOND-1\" :position '(430 20))
(configure-output \"output-1\" :position '(0 0))")
      (ok (and (= 430 (rattoon:output-x second))
               (= 20 (rattoon:output-y second)))
          "the configured position is the output's place in logical coordinates")
      (ok (and (= 430 (cf:output-x (rattoon:output-framework second)))
               (= 20 (cf:output-y (rattoon:output-framework second))))
          "the framework output is the owner that moved")
      (ok (and (= 430 (layout-x second))
               (= 20 (layout-y second)))
          "and its region tree followed")
      (rattoon:relayout-outputs compositor)
      (ok (= 430 (rattoon:output-x second))
          "a later relayout keeps the explicit position")
      (ok (= 0 (rattoon:output-x (first (rattoon:compositor-outputs compositor))))
          "while the other output keeps its own explicit position"))
    (let ((second (rattoon:add-output :compositor compositor :name "AUTO-1"
                                      :width 320 :height 240 :workspace-count 2)))
      (rattoon:relayout-outputs compositor)
      (ok (= 750 (rattoon:output-x second))
          "an output with no position still goes after the previous one"))
    (dolist (bad '("(configure-output \"output-1\" :position '(1))"
                   "(configure-output \"output-1\" :position \"0,0\")"
                   "(configure-output \"output-1\" :position '(1 2 3))"
                   "(configure-output \"output-1\" :position '(1 a))"))
      (ok (handler-case (progn (apply-rule-config compositor bad) nil)
            (error () t))
          (format nil "~A is refused" bad)))))

(deftest configure-output-can-disable-and-re-enable-an-output
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((output (first (rattoon:compositor-outputs compositor)))
           (framework (rattoon:output-framework output)))
      (apply-rule-config compositor "(configure-output \"output-1\" :enabled nil)")
      (ok (not (rattoon::output-enabled-p output))
          "the model records the output disabled")
      (ok (not (cf:output-enabled-p framework))
          "and the framework output is the owner that changed")
      (ok (= 1 (length (rattoon:compositor-outputs compositor)))
          "the output stays in the model with its regions")
      (apply-rule-config compositor "(configure-output \"output-1\" :enabled t)")
      (ok (cf:output-enabled-p framework) "it can be enabled again")
      (apply-rule-config compositor "(configure-output \"output-1\" :enabled nil)")
      (apply-rule-config compositor "(set-decoration :border-width 1)")
      (ok (cf:output-enabled-p framework)
          "a reload that no longer disables the output brings it back"))
    (let ((second (add-second-output compositor :name "MODEL-1")))
      (apply-rule-config compositor "(configure-output \"MODEL-1\" :enabled nil)")
      (ok (not (rattoon::output-enabled-p second))
          "a framework-less output keeps the enabled state in its fallback slot"))))

(deftest configure-output-focus-at-startup-moves-the-pointer
  (with-rattoon (compositor :width 400 :height 300)
    (let ((second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                      :width 320 :height 240 :workspace-count 2)))
      (apply-rule-config
       compositor
       "(configure-output \"SECOND-1\" :position '(400 10) :focus-at-startup t)")
      (rattoon::apply-startup-focus compositor)
      (ok (= 560 (cf:compositor-cursor-x compositor))
          "the pointer moves to the output centre horizontally")
      (ok (= 130 (cf:compositor-cursor-y compositor))
          "and vertically")
      (cf:inject-pointer-motion compositor 10 10)
      (apply-rule-config
       compositor
       "(configure-output \"SECOND-1\" :position '(400 10) :focus-at-startup t)")
      (ok (and (= 10 (cf:compositor-cursor-x compositor))
               (= 10 (cf:compositor-cursor-y compositor)))
          "a reload does not repeat the startup move"))
    (apply-rule-config compositor "(configure-output \"output-1\" :enabled nil :focus-at-startup t)")
    (rattoon::apply-startup-focus compositor)
    (ok (and (= 10 (cf:compositor-cursor-x compositor))
             (= 10 (cf:compositor-cursor-y compositor)))
        "a disabled output is not chosen for startup focus")))

(deftest set-output-geometry-takes-a-refresh-rate
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((output (first (rattoon:compositor-outputs compositor)))
           (framework (rattoon:output-framework output)))
      (ok (eq output (rattoon:set-output-geometry output :refresh 59.94))
          "a headless output accepts a refresh rate as metadata")
      (ok (= 59940 (cf:output-refresh framework)))
      (ok (signals (rattoon:set-output-geometry output :refresh 0) 'error)
          "a non-positive refresh is refused")
      (let* ((vt-output (make-instance 'cf.backend.vt:vt-output
                                       :path "/dev/dri/card0"))
             (card (make-instance 'fake-card
                                  :connectors '("HDMI-A-1")
                                  :modes (list (make-test-mode
                                                "640x480@60" 640 480 60)))))
        (setf (cf.backend.vt:vt-output-device vt-output) card
              (cf.backend.vt:vt-output-connector-name vt-output) "HDMI-A-1"
              (rattoon:output-screen output) vt-output)
        (ok (null (rattoon:set-output-geometry output :width 640 :height 480
                                                      :refresh 120))
            "a refresh the connector does not advertise refuses the geometry")
        (ok (= 400 (rattoon:output-width output))
            "and leaves the size it had")))))

(deftest applying-a-keyboard-section-installs-the-layout
  (with-rattoon (compositor :width 400 :height 300)
    (ok (eq (cf:compositor-keymap compositor) (input:default-keymap))
        "a session with no keyboard section reads the environment's layout")
    (apply-rule-config compositor "(set-keyboard :layout \"de\")")
    (let ((keymap (cf:compositor-keymap compositor)))
      (ok (equal "de" (input:keymap-layout keymap)))
      (ok (string= (input:keymap-text keymap)
                   (srv:seat-keymap (cf:compositor-seat compositor)))
          "clients are handed the keymap the compositor reads")
      (ok (equal "z" (input:key-name-for-code 21 keymap))
          "and a key is named by this layout: evdev 21 is z on a German keyboard"))))

(deftest a-layout-that-does-not-compile-leaves-the-keyboard-alone
  (with-rattoon (compositor :width 400 :height 300)
    (let ((before (cf:compositor-keymap compositor)))
      (apply-rule-config compositor "(set-keyboard :layout \"zz\")")
      (ok (eq before (cf:compositor-keymap compositor))
          "a typo in a layout is logged, and the working keymap stays"))))

(defun toggle-keyboard-layout (compositor)
  "Toggle COMPOSITOR's XKB layout group with the configured Alt+Shift option."
  (cf:inject-key compositor "Alt_L" :pressed)
  (cf:inject-key compositor "Shift_L" :pressed)
  (cf:inject-key compositor "Alt_L" :released)
  (cf:inject-key compositor "Shift_L" :released))

(deftest per-window-layout-tracking-restores-each-window
  (with-rattoon (compositor :width 800 :height 600)
    (let* ((first (fake-window compositor :width 300 :height 200))
           (second (fake-window compositor :width 300 :height 200))
           (seat (cf:compositor-seat compositor)))
      (apply-rule-config
       compositor
       "(set-keyboard :layout \"us,de\" :options '(\"grp:alt_shift_toggle\")
                      :track-layout :window)")
      (cf:focus-surface compositor first)
      (ok (= 0 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "a window that has never had focus starts on the first layout")
      (toggle-keyboard-layout compositor)
      (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "the focused window can change its layout")
      (cf:focus-surface compositor second)
      (ok (= 0 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "another window starts on the first layout")
      (ok (= 0 (srv:seat-group seat))
          "and its enter carries that layout")
      (toggle-keyboard-layout compositor)
      (cf:focus-surface compositor first)
      (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "the first window gets its remembered layout back")
      (ok (= 1 (srv:seat-group seat))
          "and the seat goes with it")
      (cf:focus-surface compositor second)
      (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "the second window remembers its own too")
      ;; A popup or panel taking focus keeps the current layout rather than starting
      ;; on layout 0 or being remembered as a window.
      (multiple-value-bind (popup) (fake-popup compositor second)
        (cf:focus-surface compositor popup)
        (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
            "a popup keeps the current layout"))
      (let ((layer (add-fake-layer-surface compositor :namespace "waybar")))
        (cf:focus-surface compositor (srv:zwlr-layer-surface-v1-surface layer))
        (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
            "a panel keeps the current layout"))
      (cf:focus-surface compositor second)
      (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "and the window's own layout is unchanged")
      ;; A reload clears the remembered layouts and starts again on the first one.
      (apply-rule-config
       compositor
       "(set-keyboard :layout \"us,de\" :options '(\"grp:alt_shift_toggle\")
                      :track-layout :window)")
      (ok (= 0 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "a reload resets the active layout to the first one")
      (cf:focus-surface compositor first)
      (ok (= 0 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "and forgets the first window's remembered layout")
      (cf:focus-surface compositor second)
      (ok (= 0 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "and the second window's too")
      ;; Omitting :track-layout returns to one layout for the session.
      (apply-rule-config
       compositor
       "(set-keyboard :layout \"us,de\" :options '(\"grp:alt_shift_toggle\"))")
      (ok (eq :global (cf:compositor-layout-tracking compositor)))
      (cf:focus-surface compositor first)
      (toggle-keyboard-layout compositor)
      (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor))))
      (cf:focus-surface compositor second)
      (ok (= 1 (input:modifiers-group (cf:compositor-modifiers compositor)))
          "in global mode every window shares the layout"))))

;;; ---------------------------------------------------------------------------
;;; The pointer: what the mice are told, and who the keyboard follows
;;;
;; The device half of these settings is libinput's and is tested where the decisions are
;; (tests/unit/libinput.lisp); here the claim is that a file's section becomes the
;; settings the compositor holds and the policy it follows.

(deftest applying-a-pointer-section-sets-the-mouse-and-the-focus-policy
  (with-rattoon (compositor :width 800 :height 600)
    (ok (null (cf:compositor-pointer-settings compositor))
        "a session with no pointer section asks each device for its own answer")
    (ok (null (rattoon:compositor-focus-follows-mouse compositor))
        "and click-to-focus is the built-in policy")
    (apply-rule-config compositor
                       "(set-pointer :accel-speed 0.3 :accel-profile :flat
                                 :natural-scroll t :focus-follows-mouse t :focus-delay 0.2)")
    (let ((settings (cf:compositor-pointer-settings compositor)))
      (ok (= 0.3 (getf settings :accel-speed))
          "the speed the file names is what the devices are told")
      (ok (eq :flat (getf settings :accel-profile)))
      (ok (eq t (getf settings :natural-scroll))
          "including a scrolling direction a device would not choose itself"))
    (ok (eq t (rattoon:compositor-focus-follows-mouse compositor))
        "and the keyboard now follows the pointer")
    (ok (= 0.2 (rattoon:compositor-focus-follow-delay compositor))
        "after the delay the file names")))

(deftest a-pointer-section-may-turn-follow-the-mouse-off-again
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-pointer :focus-follows-mouse t)")
    (ok (eq t (rattoon:compositor-focus-follows-mouse compositor)))
    (apply-rule-config compositor "(set-pointer :focus-follows-mouse nil)")
    (ok (null (rattoon:compositor-focus-follows-mouse compositor))
        "a later file says no, and that is a setting rather than a silence")))

(defun window-at (compositor surface x y)
  "Put SURFACE's scene node at (X, Y) so a test knows where the pointer will find it.

Returns the node."
  (declare (ignore compositor))
  (let ((node (cf:surface-scene-node surface)))
    (scene:set-node-position node x y)
    node))

(deftest a-motion-does-not-steal-the-keyboard-unless-the-file-asks
  (with-rattoon (compositor :width 800 :height 600)
    (let ((left (fake-window compositor :width 300 :height 200))
          (right (fake-window compositor :width 300 :height 200)))
      (window-at compositor left 0 0)
      (window-at compositor right 400 0)
      (let ((seat (cf:compositor-seat compositor)))
        (ok (eq right (srv:seat-keyboard-focus seat))
            "the newest window has the keyboard")
        (cf:inject-pointer-motion compositor 100 100)
        (ok (eq right (srv:seat-keyboard-focus seat))
            "hovering the other window changes the pointer's focus, not the keyboard's")))))

(deftest the-keyboard-follows-the-pointer
  (with-rattoon (compositor :width 800 :height 600)
    (let ((left (fake-window compositor :width 300 :height 200))
          (right (fake-window compositor :width 300 :height 200)))
      (window-at compositor left 0 0)
      (window-at compositor right 400 0)
      (apply-rule-config compositor "(set-pointer :focus-follows-mouse t)")
      (let ((seat (cf:compositor-seat compositor)))
        (cf:inject-pointer-motion compositor 100 100)
        (ok (eq left (srv:seat-keyboard-focus seat))
            "the window under the pointer takes the keys")
        (ok (null (rattoon:compositor-focus-follow-timer compositor))
            "with no delay, nothing is waiting")
        (cf:inject-pointer-motion compositor 500 100)
        (ok (eq right (srv:seat-keyboard-focus seat))
            "and moving across the screen moves them again")
        (cf:inject-pointer-leave compositor)
        (ok (eq right (srv:seat-keyboard-focus seat))
            "a pointer that leaves the output leaves the keyboard where it was")))))

(deftest a-delay-waits-for-the-pointer-to-rest
  (with-rattoon (compositor :width 800 :height 600)
    (let ((left (fake-window compositor :width 300 :height 200))
          (right (fake-window compositor :width 300 :height 200)))
      (window-at compositor left 0 0)
      (window-at compositor right 400 0)
      (apply-rule-config compositor
                         "(set-pointer :focus-follows-mouse t :focus-delay 0.2)")
      (let ((seat (cf:compositor-seat compositor)))
        (cf:inject-pointer-motion compositor 100 100)
        (ok (eq right (srv:seat-keyboard-focus seat))
            "a pointer on its way somewhere does not take the keyboard with it")
        (let ((first-timer (rattoon:compositor-focus-follow-timer compositor)))
          (ok first-timer "the rest is being timed")
          (cf:inject-pointer-motion compositor 120 100)
          (ok (not (eq first-timer (rattoon:compositor-focus-follow-timer compositor)))
              "and another motion restarts the clock, so passing over a window is free")
          (rattoon:focus-follow-fired compositor)
          (ok (eq left (srv:seat-keyboard-focus seat))
              "when the pointer has rested, the keys arrive")
          (ok (null (rattoon:compositor-focus-follow-timer compositor))
              "and nothing is left armed"))))))

(deftest a-delay-alone-does-not-turn-following-on
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-pointer :focus-delay 0.2)")
    (ok (null (rattoon:compositor-focus-follows-mouse compositor))
        "a section that gives no :focus-follows-mouse is not a request to follow")
    (ok (= 0.2 (rattoon:compositor-focus-follow-delay compositor))
        "but the delay is remembered for when it is")))

(deftest a-hidden-window-does-not-take-the-keyboard-by-hovering
  ;; A window in another group, or on the scratchpad, keeps its scene node, so "what is
  ;; under the pointer" has to mean "what is drawn there": hovering where a hidden window
  ;; was must not move the keys off the window the person can see.
  (with-rattoon (compositor :width 800 :height 600)
    (let ((left (fake-window compositor :width 300 :height 200))
          (right (fake-window compositor :width 300 :height 200)))
      (window-at compositor left 0 0)
      (window-at compositor right 400 0)
      (apply-rule-config compositor "(set-pointer :focus-follows-mouse t)")
      (rattoon:move-window-to-scratchpad compositor)
      (ok (not (scene:node-visible-p (cf:surface-scene-node right)))
          "the window left the arrangement")
      (let ((seat (cf:compositor-seat compositor)))
        (ok (eq left (srv:seat-keyboard-focus seat))
            "and the keys went to the window that stayed")
        (cf:inject-pointer-motion compositor 500 100)
        (ok (eq left (srv:seat-keyboard-focus seat))
            "hovering where it was does not take them back")))))

(deftest the-delay-must-be-a-number-of-seconds
  (with-rattoon (compositor :width 400 :height 300)
    (ok (handler-case (progn (rattoon:set-focus-follows-mouse compositor t :delay -1)
                             nil)
          (error () t))
        "a negative delay is refused rather than treated as no delay")
    (ok (null (rattoon:compositor-focus-follows-mouse compositor))
        "and a refused setting changes nothing")))

;;; ---------------------------------------------------------------------------
;;; The session's spacing, and who draws the chrome
;;;
;;; A (gaps ...) section is the one place a file says "eight everywhere"; a layout that
;;; names gaps of its own keeps them.  A (decoration ... :client-side t) section changes
;;; what the protocol negotiation is told, and the frame follows the answer.

(deftest a-gaps-section-spaces-every-layout-that-names-none
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-gaps :width 8 :margin 12)")
    (ok (= 8 (rattoon:compositor-gaps compositor))
        "the session keeps the width the file named")
    (ok (= 12 (rattoon:compositor-margin compositor)))
    (let ((layout (rattoon:workspace-layout (rattoon:workspace-named "1" compositor))))
      (ok (= 8 (rattoon:layout-gap layout))
          "and a group whose layout names none inherits it")
      (ok (= 12 (rattoon:layout-margin layout))))
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :width 100 :height 100)
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (run-idles compositor)
      (ok (equal '(12 12) (node-position surface))
          "the first frame sits a margin in from the region's edge")
      (ok (some (lambda (configure)
                  (and (= 776 (first configure)) (= 576 (second configure))))
                (configure-shapes toplevel))
          (format nil "the client is asked for the space the margin leaves, got ~S"
                  (configure-shapes toplevel))))))

(deftest a-layout-that-names-its-gaps-keeps-them
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-gaps :width 8 :margin 12)
(define-workspace \"1\" :output \"output-1\" :layout :master :gaps 2 :margin 0)")
    (let ((layout (rattoon:workspace-layout (rattoon:workspace-named "1" compositor))))
      (ok (= 2 (rattoon:layout-gap layout))
          "a workspace that says two means two, not the session's eight")
      (ok (= 0 (rattoon:layout-margin layout))
          "and a zero it wrote is a statement, not silence"))))

(deftest editing-the-gaps-section-re-spaces-the-screen
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-gaps :width 8)")
    (let ((first (rattoon:workspace-layout (rattoon:workspace-named "1" compositor))))
      (ok (= 8 (rattoon:layout-gap first)))
      (apply-rule-config compositor "(set-gaps :width 3)")
      (let ((second (rattoon:workspace-layout (rattoon:workspace-named "1" compositor))))
        (ok (= 3 (rattoon:layout-gap second))
            "a reload that edits only the spacing rebuilds the layouts")))))

(deftest a-client-side-decorations-session-answers-the-negotiation
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (multiple-value-bind (surface node toplevel shell)
        (fake-window compositor :title "its own bar")
      (declare (ignore node shell))
      (ok (eq :server-side
              (srv:toplevel-decoration-mode-answer surface toplevel :server-side))
          "with no section the compositor agrees with the client")
      (apply-rule-config compositor
                         "(set-decoration :bar :auto :bar-height 20 :client-side t)")
      (ok (eq :client-side
              (srv:toplevel-decoration-mode-answer surface toplevel :server-side))
          "a session that expects client-side decorations answers that instead")
      (apply-rule-config compositor "(set-decoration :bar :auto :bar-height 20)")
      (ok (eq :server-side
              (srv:toplevel-decoration-mode-answer surface toplevel :server-side))
          "and takes the policy back when the section stops asking"))))

(deftest prefer-no-csd-asks-clients-for-server-side-decorations
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (multiple-value-bind (surface node toplevel shell)
        (fake-window compositor :title "its own bar")
      (declare (ignore node shell))
      (ok (eq :client-side
              (srv:toplevel-decoration-mode-answer surface toplevel :client-side))
          "with no section the compositor agrees with the client")
      (apply-rule-config compositor
                         "(set-decoration :bar :auto :bar-height 20 :prefer-no-csd t)")
      (ok (eq :server-side
              (srv:toplevel-decoration-mode-answer surface toplevel :client-side))
          "a session that asks clients to leave decorations to it answers server-side")
      (apply-rule-config compositor
                         "(set-decoration :bar :auto :bar-height 20 :prefer-no-csd t :client-side t)")
      (ok (eq :client-side
              (srv:toplevel-decoration-mode-answer surface toplevel :server-side))
          ":client-side keeps precedence when a file sets both")
      (apply-rule-config compositor "(set-decoration :bar :auto :bar-height 20)")
      (ok (eq :client-side
              (srv:toplevel-decoration-mode-answer surface toplevel :client-side))
          "a reload that omits both returns to agreeing with the client"))))

(deftest the-mode-in-force-decides-the-bar
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor "(set-decoration :border-width 0 :bar :auto :bar-height 20)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :title "its own")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (ok (equal '(0 20) (node-position surface))
          "a window nobody has answered for gets the compositor's bar")
      (setf (srv:xdg-toplevel-decoration-mode-in-force toplevel) :client-side)
      (rattoon:apply-layout compositor)
      (ok (equal '(0 0) (node-position surface))
          "the mode the compositor configured decides, even with no request from the client"))))

;;; ---------------------------------------------------------------------------
;;; The pointer's picture: its size, and a theme's files
;;;
;;; The art is data, so what is checked is the size a session asked for, which file a
;;; theme answered with, and that a theme which does not have a shape -- or has a broken
;;; file -- falls back to the built-in picture instead of failing the session.

(defun write-test-xcursor (path size hotspot-x hotspot-y &key (pixel #xFF112233))
  "Write a one-picture Xcursor file at PATH, SIZE pixels square, and return PATH.

The picture is one solid colour, so a test can tell it from the built-in tables by its
pixels as well as by its size.  HOTSPOT-X and HOTSPOT-Y are in pixels."
  (let ((bytes (make-array (+ 16 12 36 (* 4 size size))
                           :element-type '(unsigned-byte 8))))
    (flet ((put (offset value)
             (setf (aref bytes offset) (ldb (byte 8 0) value)
                   (aref bytes (+ offset 1)) (ldb (byte 8 8) value)
                   (aref bytes (+ offset 2)) (ldb (byte 8 16) value)
                   (aref bytes (+ offset 3)) (ldb (byte 8 24) value))))
      (put 0 #x72756358)
      (put 4 16)
      (put 8 #x00010000)
      (put 12 1)
      (put 16 #xfffd0002)
      (put 20 size)
      (put 24 28)
      (put 28 36)
      (put 32 #xfffd0002)
      (put 36 size)
      (put 40 1)
      (put 44 size)
      (put 48 size)
      (put 52 hotspot-x)
      (put 56 hotspot-y)
      (put 60 0)
      (loop for offset from 64 below (length bytes) by 4
            do (put offset pixel)))
    (with-open-file (stream path :direction :output :if-exists :supersede
                                 :if-does-not-exist :create
                                 :element-type '(unsigned-byte 8))
      (write-sequence bytes stream))
    path))

(defun test-theme-directory (directory theme &rest names)
  "Make DIRECTORY/THEME/cursors with one file per entry of NAMES, each 24 pixels.

NAMES is a list of (NAME SIZE HOTSPOT-X HOTSPOT-Y).  Returns the directory to hand to
RATTOON:*CURSOR-THEME-DIRECTORIES*."
  (let ((cursors (merge-pathnames (format nil "~A/cursors/" theme) directory)))
    (ensure-directories-exist cursors)
    (dolist (entry names)
      (destructuring-bind (name size hotspot-x hotspot-y) entry
        (write-test-xcursor (merge-pathnames name cursors) size hotspot-x hotspot-y)))
    (list (namestring directory))))

(deftest a-cursor-size-is-the-session-s
  (with-rattoon (compositor :width 400 :height 300)
    (ok (= 16 (rattoon:cursor-size compositor))
        "a session with no cursor section draws the built-in 16-pixel pictures")
    (apply-rule-config compositor "(set-cursor :size 32)")
    (ok (= 32 (rattoon:compositor-cursor-size compositor))
        "and one that names a size draws at it")
    (multiple-value-bind (octets width height hotspot-x hotspot-y)
        (rattoon:cursor-image :ew compositor)
      (ok (= (* 4 32 32) (length octets)) "the shape is 32 by 32 pixels")
      (ok (and (= 32 width) (= 32 height)))
      (ok (and (= 16 hotspot-x) (= 16 hotspot-y))
          "and still centred on the pointer"))
    (multiple-value-bind (octets width height hotspot-x hotspot-y)
        (rattoon:cursor-image :arrow compositor)
      (ok (= (* 4 32 32) (length octets)) "the arrow is resized too")
      (ok (and (= 32 width) (= 32 height)))
      (ok (and (= 0 hotspot-x) (= 0 hotspot-y))
          "and still points with its corner"))))

(deftest the-cursor-visibility-policy-is-configured
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor
                       "(set-cursor :hardware-cursor nil :hide-when-typing t
                                    :hide-on-touch t :hide-timeout 5)")
    (ok (null (cf:compositor-hardware-cursor-p compositor)))
    (ok (eq t (cf:compositor-cursor-hide-when-typing-p compositor)))
    (ok (eq t (cf:compositor-cursor-hide-on-touch-p compositor)))
    (ok (= 5d0 (cf:compositor-cursor-hide-timeout compositor)))
    (setf (cf:compositor-cursor-visible-p compositor) t)
    (cf:inject-key compositor "a" :pressed)
    (ok (not (cf:compositor-cursor-visible-p compositor))
        "a key press hides the pointer under the configured policy")
    (cf:inject-key compositor "a" :released)
    (cf:inject-pointer-motion compositor 100 100)
    (ok (cf:compositor-cursor-visible-p compositor)
        "pointer motion brings it back")
    (apply-rule-config compositor "(set-cursor :size 18)")
    (ok (eq t (cf:compositor-hardware-cursor-p compositor))
        "a reload that drops the section restores the defaults")
    (ok (null (cf:compositor-cursor-hide-when-typing-p compositor)))
    (ok (null (cf:compositor-cursor-hide-timeout compositor)))))

(deftest a-theme-supplies-the-pictures-when-it-has-the-name
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((directory (make-test-directory))
           (rattoon:*cursor-theme-directories*
             (test-theme-directory directory "Test" '("sb_h_double_arrow" 24 3 4))))
      (unwind-protect
           (progn
             (apply-rule-config compositor "(set-cursor :size 24 :theme \"Test\")")
             (multiple-value-bind (octets width height hotspot-x hotspot-y)
                 (rattoon:cursor-image :ew compositor)
               (ok (and (= 24 width) (= 24 height))
                   "the theme's picture is presented at the size the session asked for")
               (ok (= #x11 (aref octets 2))
                   "and its pixels are the file's, premultiplied")
               (ok (and (= 3 hotspot-x) (= 4 hotspot-y))
                   "with the hotspot the file states"))
             (multiple-value-bind (octets width height)
                 (rattoon:cursor-image :ns compositor)
               (ok (and (= 24 width) (= 24 height))
                   "a shape the theme does not have comes from the built-in table")
               (ok (not (= #x11 (aref octets 2)))
                   "and is not the theme's picture"))
             (ok (= 24 (nth-value 1 (rattoon:cursor-image :ew compositor)))
                 "a picture is built once per shape, size and theme"))
        (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t))))))

(deftest a-theme-s-distinct-corner-files-are-used-for-the-four-corners
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((directory (make-test-directory))
           (cursors (merge-pathnames "Corners/cursors/" directory))
           (rattoon:*cursor-theme-directories* (list (namestring directory))))
      (unwind-protect
           (progn
             (ensure-directories-exist cursors)
             (write-test-xcursor (merge-pathnames "top_left_corner" cursors)
                                 24 2 2 :pixel #xFF110000)
             (write-test-xcursor (merge-pathnames "top_right_corner" cursors)
                                 24 2 2 :pixel #xFF220000)
             (write-test-xcursor (merge-pathnames "bottom_left_corner" cursors)
                                 24 2 2 :pixel #xFF330000)
             (write-test-xcursor (merge-pathnames "bottom_right_corner" cursors)
                                 24 2 2 :pixel #xFF440000)
             (apply-rule-config compositor "(set-cursor :size 24 :theme \"Corners\")")
             (flet ((red (shape)
                      (aref (nth-value 0 (rattoon:cursor-image shape compositor)) 2)))
               (ok (= #x11 (red :nw)) "top-left uses top_left_corner")
               (ok (= #x22 (red :ne)) "top-right uses top_right_corner")
               (ok (= #x33 (red :sw)) "bottom-left uses bottom_left_corner")
               (ok (= #x44 (red :se)) "bottom-right uses bottom_right_corner")))
        (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t))))))

(deftest a-theme-with-a-broken-file-is-a-fallback
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((directory (make-test-directory))
           (cursors (merge-pathnames "Broken/cursors/" directory)))
      (unwind-protect
           (progn
             (ensure-directories-exist cursors)
             (with-open-file (stream (merge-pathnames "sb_h_double_arrow" cursors)
                                     :direction :output :if-exists :supersede
                                     :if-does-not-exist :create)
               (write-string "not a cursor at all" stream))
             (let ((rattoon:*cursor-theme-directories* (list (namestring directory))))
               (apply-rule-config compositor "(set-cursor :size 24 :theme \"Broken\")")
               (multiple-value-bind (octets width height)
                   (rattoon:cursor-image :ew compositor)
                 (declare (ignore octets))
                 (ok (and (= 24 width) (= 24 height))
                     "a file that cannot be read leaves the built-in picture, at the size asked for"))))
        (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t))))))

(deftest a-named-client-shape-comes-from-the-theme-too
  (with-rattoon (compositor :width 400 :height 300)
    (let* ((directory (make-test-directory))
           (rattoon:*cursor-theme-directories*
             (test-theme-directory directory "Test" '("sb_h_double_arrow" 24 2 2))))
      (unwind-protect
           (progn
             (apply-rule-config compositor "(set-cursor :size 24 :theme \"Test\")")
             (ok (= 24 (nth-value 1 (cf:cursor-shape-image-for compositor :ew-resize)))
                 "cursor-shape-v1's name is answered by the theme's file")
             (ok (= 24 (nth-value 1 (cf:cursor-shape-image-for compositor :text)))
                 "and a name the theme lacks by the framework's table, at the session's size"))
        (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t))))))

(deftest a-cursor-section-reaches-the-scene
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (apply-rule-config compositor
                         "(set-default-layout :master :master-ratio 1/2)
                           (set-cursor :size 32)")
      (fake-window compositor)
      (fake-window compositor)
      (rattoon:apply-layout compositor)
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (ok (eq :ew (rattoon:compositor-cursor-shape compositor))
          "the pointer is over a boundary, so the resize arrow is the picture")
      (ok (= 32 (scene:node-width (scene:scene-cursor scene)))
          "and the scene's cursor is the size the file asked for")
      (cf:inject-key compositor "Super_L" :released))))

(deftest a-rule-sends-a-window-to-the-output-it-names
  (with-rattoon (compositor :width 800 :height 600)
    (let ((second (add-second-output compositor)))
      (apply-rule-config
       compositor
       "(configure-output \"output-1\")
(configure-output \"HDMI-A-1\")
(add-window-rule :app-id \"video\" :output \"HDMI-A-1\")")
      (multiple-value-bind (window) (fake-window compositor :app-id "video")
        (ok (rattoon:workspace-frame-of (rattoon:output-selection second) window)
            "the window joined a workspace of the output the rule names")
        (ok (eq second (rattoon:workspace-output
                        (rattoon:output-selection second)))
            "which is the output's own workspace")))))

(deftest a-binding-switches-a-workspace-on-the-output-it-names
  (with-rattoon (compositor :width 800 :height 600)
    (let ((second (add-second-output compositor)))
      (apply-rule-config
       compositor
       "(configure-output \"output-1\")
(configure-output \"HDMI-A-1\")
(define-key \"Super+F1\" (switch-workspace \"2\" :output \"HDMI-A-1\"))
(define-key \"Super+F2\" (switch-workspace \"2\" :output \"output-1\"))")
      (let ((first (first (rattoon:compositor-outputs compositor)))
            (hdmi second))
        (flet ((shown (output)
                 (rattoon:workspace-name (rattoon:output-selection output))))
          (ok (string= "1" (shown first)) "both screens start on workspace 1")
          (ok (string= "1" (shown hdmi)))
          (cf:inject-key compositor "Super_L" :pressed)
          (ok (eq t (cf:inject-key compositor "F1" :pressed))
              "the binding consumed the key")
          (cf:inject-key compositor "F1" :released)
          (cf:inject-key compositor "Super_L" :released)
          (ok (string= "2" (shown hdmi))
              "the output name is looked up for the binding")
          (ok (string= "1" (shown first))
              "and the first screen is left alone")
          (cf:inject-key compositor "Super_L" :pressed)
          (cf:inject-key compositor "F2" :pressed)
          (cf:inject-key compositor "F2" :released)
          (cf:inject-key compositor "Super_L" :released)
          (ok (string= "2" (shown first))
              "an output with no workspace name switches its selected workspace"))))))

(deftest a-rule-that-names-an-output-nobody-has-goes-where-it-would-have
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(add-window-rule :app-id \"video\" :output \"DP-9\")")
    (multiple-value-bind (window) (fake-window compositor :app-id "video")
      (ok (rattoon:workspace-frame-of (rattoon:current-workspace compositor) window)
          "an output name the session does not have is ignored, like a region name"))))

(deftest a-session-names-its-output
  (let* ((directory (make-test-directory))
         (session (rattoon:start :mode :headless :width 320 :height 240
                                 :workspace-count 2
                                 :display-name "rattoon-output-name-test"
                                 :runtime-dir directory
                                 :config-path nil
                                 :output-name "eDP-1")))
    (unwind-protect
         (ok (string= "eDP-1"
                      (rattoon:output-name
                       (first (rattoon:compositor-outputs
                               (rattoon:session-compositor session)))))
             "the output is called what the session was told")
      (rattoon:stop session)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

;;; ---------------------------------------------------------------------------
;;; Frame decorations
;;;
;;; The geometry is checked on numbers, because an inset is arithmetic.  The drawing is
;;; checked on pixels, because "the border is drawn in the active colour" is a claim
;;; about a picture, and the scene's own diff is what turns node changes into one.

(defun find-title-node (frame)
  "The text node FRAME's bar draws, or NIL."
  (rattoon:frame-decoration-title frame))

(deftest a-plain-frame-has-no-chrome
  (let ((decoration rattoon:+plain-decoration+))
    (ok (zerop (rattoon:decoration-border-width decoration))
        "a session that asks for nothing draws no border")
    (ok (not (rattoon:decoration-bar-drawn-p decoration))
        "and no bar")
    (ok (equal '(10 20 300 200)
               (multiple-value-list
                (rattoon::frame-content-rect decoration 10 20 300 200)))
        "so its content is the whole frame")))

(deftest an-unconfigured-frame-leaves-the-output-alone
  ;; A session that asks for no chrome draws the compositor's background and no frame
  ;; chrome, so an empty plain frame must paint nothing.
  (with-rattoon (compositor :width 200 :height 200 :workspace-count 1)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 190 190)
    (cf:render-frame compositor)
    (ok (= #xFF000000 (cf:frame-pixel compositor 100 100))
        "an empty frame with the plain decoration paints nothing")))

(deftest a-border-and-a-bar-inset-the-content
  (let ((decoration (rattoon:make-decoration :border-width 2 :bar :always
                                             :bar-height 26)))
    (ok (equal '(2 28 996 570)
               (multiple-value-list
                (rattoon::frame-content-rect decoration 0 0 1000 600)))
        "the client starts inside the border and below the top bar")
    (let ((bottom (rattoon:make-decoration :border-width 2 :bar :always
                                           :bar-height 26 :bar-position :bottom)))
      (ok (equal '(2 2 996 570)
                 (multiple-value-list
                  (rattoon::frame-content-rect bottom 0 0 1000 600)))
          "a bottom bar is taken from the bottom instead"))))

(deftest apply-layout-returns-the-arrangement-it-settled
  ;; The settle pass computes a frame's outer and inner rectangles once; the arrangement
  ;; is its answer, so a test can check geometry and chrome without recomputing either.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 26)")
    (multiple-value-bind (surface) (fake-window compositor)
      (multiple-value-bind (result arrangement)
          (rattoon:apply-layout compositor)
        (ok (eq result compositor) "the first value is still the compositor")
        (ok (= 1 (length arrangement)) "one visible frame gives one arrangement entry")
        (let* ((entry (first arrangement))
               (frame (getf entry :frame))
               (decoration (rattoon:frame-drawing-decoration frame)))
          (ok (eq frame (rattoon:window-frame surface compositor)))
          (ok (equal (getf entry :rect) (list 0 0 800 600)))
          (ok (equal (getf entry :content) (list 2 28 796 570)))
          (ok (equal (getf entry :bar) (list 2 2 796 26)))
          (ok (eq t (getf entry :active)))
          (ok (eq t (getf entry :visible)))
          (ok (equal (getf entry :content)
                     (multiple-value-list
                      (rattoon::frame-content-rect decoration 0 0 800 600)))
              "the content rectangle is the one the decoration resolves to")
          (ok (equal (node-position surface) (list 2 28))
              "the client is placed inside that content rectangle"))))))

(deftest a-bar-mode-decides-whether-the-bar-is-reserved
  (let ((never (rattoon:make-decoration :border-width 2 :bar :never :bar-height 26)))
    (ok (equal '(2 2 996 596)
               (multiple-value-list
                (rattoon::frame-content-rect never 0 0 1000 600)))
        "a bar that is never drawn takes no room")
    (ok (null (rattoon::frame-bar-rect never 0 0 1000 600))
        "and has no rectangle")
    (let ((always (rattoon:make-decoration :border-width 2 :bar :always :bar-height 26)))
      (ok (equal '(2 2 996 26) (rattoon::frame-bar-rect always 0 0 1000 600))
          "the bar spans the frame's inner width, inside the border"))))

(deftest a-decoration-section-is-the-frame-default
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 3 :bar :never)")
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (ok (equal '(3 3) (node-position surface))
          "the client is placed inside the border")
      (run-idles compositor)
      (ok (some (lambda (configure)
                  (and (= 794 (first configure)) (= 594 (second configure))))
                (configure-shapes toplevel))
          (format nil "and is asked for the inner size, got ~S"
                  (configure-shapes toplevel))))))

(deftest a-new-window-is-placed-inside-its-chrome-at-once
  ;; The frame's decoration is the client's inset, so the map path has to resolve it
  ;; before the layout that places the client: otherwise the new window is given the whole
  ;; frame rectangle, covers the border the compositor then draws, and shows square
  ;; corners until the *next* layout -- which is a second window's map, so the window
  ;; that was already there got its chrome and the new one never did (D214).
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :radius 6 :bar :never)")
    (multiple-value-bind (surface) (fake-window compositor)
      (let ((frame (rattoon:window-frame surface compositor)))
        (ok (eq :never (rattoon:decoration-bar (rattoon:frame-decoration frame)))
            "the frame's decoration is resolved when the client joins it")
        (ok (= 2 (rattoon:decoration-border-width (rattoon:frame-decoration frame)))
            "with the session's border width")
        (ok (equal '(2 2) (node-position surface))
            "so the client is inset by the border on the very first layout")))))

(deftest a-rule-overrides-the-decoration-of-the-window-it-names
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :bar :never)
(add-window-rule :app-id \"firefox\" :decoration '(:border-width 6))")
    (multiple-value-bind (surface) (fake-window compositor :app-id "firefox")
      (rattoon:apply-layout compositor)
      (let ((frame (rattoon:window-frame surface compositor)))
        (ok (= 6 (rattoon:decoration-border-width
                  (rattoon:frame-decoration frame)))
            "the rule's width is the frame's")
        (ok (equal '(6 6) (node-position surface))
            "and the client is inset by it")))))

(deftest a-rule-can-take-a-window-s-title-bar-away
  ;; GTK draws its own header bar and never negotiates zxdg-decoration, so :bar :auto has
  ;; nothing to agree with and draws a second title bar; the rule is the answer (D209).
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 2 :bar :always :bar-height 26)
(add-window-rule :app-id \"pavucontrol\" :decoration '(:bar :never))")
    (multiple-value-bind (plain) (fake-window compositor :app-id "kitty")
      (multiple-value-bind (ruled) (fake-window compositor :app-id "pavucontrol")
        (rattoon:apply-layout compositor)
        (let ((plain-frame (rattoon:window-frame plain compositor))
              (ruled-frame (rattoon:window-frame ruled compositor)))
          (ok (eq :never (rattoon:decoration-bar
                          (rattoon:frame-decoration ruled-frame)))
              "the rule's bar mode is the frame's")
          (ok (eq :always (rattoon:decoration-bar
                           (rattoon:frame-decoration plain-frame)))
              "and a window the rule does not name keeps the session's")
          (ok (= 2 (second (node-position ruled)))
              "so the ruled client is inset by the border alone")
          (ok (= 28 (second (node-position plain)))
              "while the other keeps the bar's row above it"))))))

(deftest clicking-a-window-colours-its-border-active
  ;; A click focuses through the framework's own path, not a command, so the chrome has to
  ;; be resolved where every press passes: without that the clicked window keeps the
  ;; inactive colours until some other event lays the screen out (D215).
  (with-rattoon (compositor :width 1000 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (fake-window compositor)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (declare (ignore first-surface))
      (rattoon:apply-layout compositor)
      ;; The pointer starts at the origin and its own picture is drawn over the corner
      ;; pixel; park it away from both frames before reading pixels.
      (cf:inject-pointer-motion compositor 950 550)
      (cf:render-frame compositor)
      (ok (= #xFFFF0000 (cf:frame-pixel compositor 550 0))
          "the window that mapped last starts with the active border")
      (ok (= #xFF0000FF (cf:frame-pixel compositor 0 0))
          "and the other is inactive")
      ;; A press on the first window, with no modifier: the framework focuses it.
      (cf:inject-pointer-motion compositor 100 100)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-button compositor :left :released)
      (cf:render-frame compositor)
      (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
          "the clicked window's border is the active colour")
      (ok (= #xFF0000FF (cf:frame-pixel compositor 550 0))
          "while the one it left is inactive"))))

(deftest the-focused-frame-uses-the-active-colours
  (with-rattoon (compositor :width 1000 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (fake-window compositor)
    (fake-window compositor)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 950 550)
    (cf:render-frame compositor)
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 550 0))
        "the focused frame's border is the active colour")
    (ok (= #xFF0000FF (cf:frame-pixel compositor 0 0))
        "the other frame's border is the inactive one")
    (rattoon:focus-window :direction :previous :compositor compositor)
    (cf:render-frame compositor)
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
        "focusing a frame colours its border active")
    (ok (= #xFF0000FF (cf:frame-pixel compositor 550 0))
        "and colours the frame it left inactive")))

(deftest a-workspace-switch-colours-the-workspace-it-returns-to
  ;; The bug this covers: SELECT-GROUP laid the screen out and gave the remembered window
  ;; the keyboard afterwards, and the chrome asks the focus stack which frame is active --
  ;; so the frame holding the keys was drawn with the inactive colours and stayed that way
  ;; until some other event redrew the chrome.  The keys went to the right window; every
  ;; border said none did, which reads as "no window is focused".
  (with-rattoon (compositor :width 1000 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (fake-window compositor)
    (fake-window compositor)
    (rattoon:apply-layout compositor)
    (rattoon:switch-workspace "2" :compositor compositor)
    (fake-window compositor)
    (rattoon:switch-workspace "1" :compositor compositor)
    (cf:inject-pointer-motion compositor 950 550)
    (cf:render-frame compositor)
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 550 0))
        "the frame holding the keyboard is coloured active again")
    (ok (= #xFF0000FF (cf:frame-pixel compositor 0 0))
        "and the other frame is inactive")))

;;; Tabs

(defun two-tabs-in-one-frame (compositor)
  "Two fake windows in one frame, the second shown; returns the frame."
  (multiple-value-bind (first) (fake-window compositor :app-id "one" :title "first")
    (multiple-value-bind (second) (fake-window compositor :app-id "two" :title "second")
      (let* ((group (rattoon:current-workspace compositor))
             (frame (rattoon:workspace-frame-of group first)))
        (rattoon:workspace-add-window group second :frame frame)
        frame))))

(defun tab-titles (frame)
  (let ((tabs (rattoon:frame-tab-layout frame (rattoon:frame-decoration frame)
                                       0 0 400 300)))
    (mapcar #'sixth tabs)))

(deftest a-frame-with-several-clients-lays-out-tabs
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4 :title-colour-active \"#ffffff\"
  :title-colour-inactive \"#a0a0a0\" :border-active \"#ff0000\")")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (let* ((tabs (rattoon:frame-tab-layout frame (rattoon:frame-decoration frame)
                                             0 0 400 300))
             (shown-tab (find (rattoon:frame-shown-client frame) tabs
                              :key #'first :test #'eq))
             (other-tab (first (remove shown-tab tabs :test #'eq))))
        (ok (= 2 (length tabs)) "two clients are two tabs")
        (destructuring-bind ((a ax ay aw ah atext) (b bx by bw bh btext)) tabs
          (ok (equal '("first" "second") (list atext btext))
              (format nil "each tab says its client's title, got ~S" (list atext btext)))
          (ok (and (= 4 ax) (= 0 ay)) "the strip starts at the bar's padding")
          (ok (= (+ ax aw 4) bx) "and the gap separates the two tabs")
          (ok (and (= aw 100) (= bw 100)) "a tab is capped by :tab-max-width"))
        (cf:inject-pointer-motion compositor 390 250)
        (cf:render-frame compositor)
        (destructuring-bind (client sx sy sw sh stext) shown-tab
          (declare (ignore client stext))
          (ok (loop for x from sx below (+ sx sw)
                    thereis (= #xFFFF0000 (cf:frame-pixel compositor x (- (+ sy sh) 2))))
              "the shown tab's accent runs under it")
          (ok (loop for x from sx below (+ sx sw)
                    thereis (= #xFFFFFFFF (cf:frame-pixel compositor x 8)))
              "the shown tab's title is drawn in the active colour"))
        (destructuring-bind (client ox oy ow oh otext) other-tab
          (declare (ignore client oy oh otext))
          (ok (loop for x from ox below (+ ox ow)
                    thereis (= #xFFA0A0A0 (cf:frame-pixel compositor x 8)))
              "the other tab's title is in the inactive colour"))))))

(deftest a-press-on-a-tab-chooses-it
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4)")
    (let* ((frame (two-tabs-in-one-frame compositor))
           (shown (rattoon:frame-shown-client frame)))
      (rattoon:apply-layout compositor)
      (let* ((tabs (rattoon:frame-tab-layout frame (rattoon:frame-decoration frame)
                                             0 0 400 300))
             (other (first (remove shown tabs :key #'first))))
        (destructuring-bind (client tab-x tab-y tab-width tab-height text) other
          (declare (ignore text))
          (cf:inject-pointer-motion compositor (+ tab-x 10) (+ tab-y 8))
          (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
              "the press is the bar's, not the client's")
          (cf:inject-pointer-button compositor :left :released)
          (ok (eq client (rattoon:frame-shown-client frame))
              "the tab the press landed on is shown")
          (ok (eq client (rattoon:workspace-focused
                          (rattoon:current-workspace compositor)))
              "and the group focuses that client")
          (ok (eq client (first (cf:compositor-focus-stack compositor)))
              "and the keyboard is on it"))))))

(deftest shown-frames-match-the-settle-arrangement-and-hit-tests
  ;; The settle pass and the pointer hit tests read one Shown-frame answer: the same
  ;; frames, rectangles and visibility, and the hit tests take it as an optional list so
  ;; one press or motion computes it once.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 26
  :tab-max-width 100 :tab-gap 4)
(add-window-rule :app-id \"dialog\" :float t)")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (multiple-value-bind (floating-surface floating-frame)
          (launch-a-floating-window compositor)
        (declare (ignore floating-surface))
        (multiple-value-bind (result arrangement)
            (rattoon:apply-layout compositor)
          (declare (ignore result))
          (let* ((records (rattoon::shown-frames compositor))
                 (frames (mapcar (lambda (record) (getf record :frame)) records)))
            (ok (equal frames
                       (mapcar (lambda (entry) (getf entry :frame)) arrangement))
                "the query and the settle arrangement name the same frames in order")
            (dolist (record records)
              (let ((entry (find (getf record :frame) arrangement
                                 :key (lambda (item) (getf item :frame)))))
                (ok (equal (getf record :rect) (getf entry :rect))
                    "each record carries the rectangle the settle pass placed")
                (ok (eq (getf record :visible) (getf entry :visible))
                    "and the visibility the settle pass decided")))
            (let* ((record (find floating-frame records
                                 :key (lambda (item) (getf item :frame))))
                   (rect (getf record :rect))
                   (cx (+ (first rect) (floor (third rect) 2)))
                   (cy (+ (second rect) (floor (fourth rect) 2)))
                   (hit (rattoon::floating-frame-at compositor cx cy :frames records)))
              (ok (eq floating-frame (getf hit :frame))
                  "the floating hit test reads the Shown frame list")
              (ok (equal rect (getf hit :rect))
                  "and keeps its Layout rectangle")
              (ok (eq floating-frame
                      (getf (rattoon::floating-frame-at compositor cx cy) :frame))
                  "and also answers when it computes the list itself")
              (let* ((decoration (rattoon:frame-drawing-decoration floating-frame))
                     (bar (rattoon::frame-bar-rect decoration
                                                  (first rect) (second rect)
                                                  (third rect) (fourth rect)))
                     (chrome (rattoon::frame-chrome-hit
                              compositor
                              (+ (first bar) (floor (third bar) 2))
                              (+ (second bar) (floor (fourth bar) 2))
                              :frames records)))
                (ok (eq floating-frame (getf chrome :frame))
                    "the chrome hit test answers the floating frame")
                (ok (eq :move (getf chrome :mode))
                    "over its bar the floating frame moves")))
            (let* ((entry (find frame arrangement
                                :key (lambda (item) (getf item :frame))))
                   (rect (getf entry :rect))
                   (tabs (rattoon:frame-tab-layout
                          frame (rattoon:frame-decoration frame)
                          (first rect) (second rect) (third rect) (fourth rect)))
                   (tab (first tabs)))
              (multiple-value-bind (hit-frame hit-client)
                  (rattoon:tab-at compositor
                                  (+ (second tab) 5) (+ (third tab) 5)
                                  :frames records)
                (ok (eq frame hit-frame) "the tab hit test reads the Shown frames")
                (ok (eq (first tab) hit-client) "and answers the tab's client")))))))))

(deftest tab-hit-prefers-the-topmost-shown-frame
  ;; Overlapping frames with the same tabs must let the topmost frame's tab take the
  ;; press; the first frame in group order is not what the person sees.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor)))
      (labels ((make-floating-frame ()
                 (let* ((first (fake-window compositor :title "alpha"))
                        (frame (rattoon::workspace-float-window group first))
                        (second (fake-window compositor :title "beta")))
                   (rattoon:assign-client :client second :workspace group
                                          :frame frame :focus nil :compositor compositor)
                   frame)))
        (let ((frame1 (make-floating-frame))
              (frame2 (make-floating-frame)))
          (setf (rattoon:frame-rect frame1) '(200 150 300 200)
                (rattoon:frame-rect frame2) '(200 150 300 200))
          (rattoon:apply-layout compositor)
          (cf:raise-window-with-popups
           compositor (cf:surface-scene-node (rattoon:frame-shown-client frame2)))
          (ok (> (rattoon::frame-stack-index compositor frame2)
                 (rattoon::frame-stack-index compositor frame1))
              "the raised frame is above the other")
          (let* ((rect (getf (find frame2 (rattoon::shown-frames compositor)
                                  :key (lambda (record) (getf record :frame)))
                             :rect))
                 (tabs (rattoon:frame-tab-layout
                        frame2 (rattoon:frame-decoration frame2)
                        (first rect) (second rect) (third rect) (fourth rect)))
                 (tab (first tabs)))
            (multiple-value-bind (hit-frame hit-client)
                (rattoon:tab-at compositor (+ (second tab) 5) (+ (third tab) 5))
              (ok (eq frame2 hit-frame)
                  "the topmost frame's tab wins over an overlapping frame's")
              (ok (eq (first tab) hit-client)
                  "and its client is the one returned"))))))))

(deftest tabs-narrow-so-that-all-of-them-fit
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 200 :tab-gap 2)")
    (let* ((group (rattoon:current-workspace compositor)))
      (fake-window compositor)
      (let ((frame (rattoon:workspace-frame-of
                    group (first (rattoon:workspace-windows group)))))
      (dotimes (index 5)
        (fake-window compositor :title (format nil "window ~D" (1+ index))))
      ;; Every window goes into the one frame, so the test reads a tab strip rather than
      ;; six tiles.
      (dolist (window (rattoon:workspace-windows group))
        (unless (member window (rattoon:frame-stack frame) :test #'eq)
          (rattoon:workspace-add-window group window :frame frame)))
      (rattoon:apply-layout compositor)
      (let* ((tabs (rattoon:frame-tab-layout frame (rattoon:frame-decoration frame)
                                             0 0 400 300))
             (last (car (last tabs))))
        (ok (= 6 (length tabs)) "six clients are six tabs")
        (ok (= 1 (length (remove-duplicates (mapcar #'fourth tabs))))
            "they are all the same width")
        (ok (<= (+ (second last) (fourth last)) 400)
            "and the last one ends inside the bar"))))))

(deftest a-client-that-decorates-itself-loses-the-bar
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :auto :bar-height 20)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "csd" :title "its own bar")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (ok (equal '(0 20) (node-position surface))
          "a client with no preference gets the bar and is placed below it")
      (ok (loop for x below 200
                thereis (= #xFFFFFFFF (cf:frame-pixel compositor x 8)))
          "and the bar says its title")
      (setf (srv:xdg-toplevel-decoration-mode toplevel) :client-side)
      (srv:toplevel-decoration-mode-changed surface toplevel :client-side)
      (cf:render-frame compositor)
      (ok (equal '(0 0) (node-position surface))
          "a client that draws its own decorations gets the row back")
      (ok (not (loop for x below 200
                     thereis (= #xFFFFFFFF (cf:frame-pixel compositor x 8))))
          "and the compositor's bar, title and all, is gone")
      (setf (srv:xdg-toplevel-decoration-mode toplevel) :server-side)
      (srv:toplevel-decoration-mode-changed surface toplevel :server-side)
      (cf:render-frame compositor)
      (ok (equal '(0 20) (node-position surface))
          "asking for server-side decorations brings the bar back"))))

(deftest the-bar-mode-outranks-the-clients-preference
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "csd" :title "mine")
      (declare (ignore node))
      (setf (srv:xdg-toplevel-decoration-mode toplevel) :client-side)
      (rattoon:apply-layout compositor)
      (ok (equal '(0 20) (node-position surface))
          ":always draws the bar even for a client that decorates itself")))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :never :bar-height 20)")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "ssd" :title "theirs")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (ok (equal '(0 0) (node-position surface))
          ":never leaves even a server-side client the whole frame"))))

(deftest the-compositor-offers-decoration-negotiation
  (with-rattoon (compositor :width 320 :height 240 :workspace-count 1)
    (let ((global (find "zxdg_decoration_manager_v1"
                        (srv:display-globals (cf:compositor-display compositor))
                        :key #'srv:global-interface :test #'string=)))
      (ok global "the decoration manager is a global")
      (ok (= 1 (srv:global-version global)) "advertised at version 1"))))

(deftest a-configured-radius-rounds-the-frame-corners
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :radius 12 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#ff0000\"
  :background-active \"#101010\" :background-inactive \"#101010\")")
    ;; Split the empty group so the first slot draws its chrome (D310).
    (rattoon:workspace-split-frame (rattoon:current-workspace compositor)
                                   :direction :row)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFF000000 (cf:frame-pixel compositor 0 0))
        "the corner is outside the rounded frame")
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 200 0))
        "the middle of the top border is still drawn")
    (ok (= #xFF101010 (cf:frame-pixel compositor 200 100))
        "and the frame's background is inside")))

(deftest a-smooth-corner-shape-changes-the-corner-and-follows-a-rule
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :radius 12 :corner-shape :circular
  :bar :never :background-active \"#ff0000\" :background-inactive \"#ff0000\")")
    ;; Split the empty group so the first slot draws its chrome (D310).
    (rattoon:workspace-split-frame (rattoon:current-workspace compositor)
                                   :direction :row)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (let ((circular (ldb (byte 8 16) (cf:frame-pixel compositor 0 8))))
      (apply-rule-config compositor
                         "(set-decoration :border-width 0 :radius 12 :corner-shape :smooth
  :bar :never :background-active \"#ff0000\" :background-inactive \"#ff0000\")")
      (rattoon:apply-layout compositor)
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (let ((smooth (ldb (byte 8 16) (cf:frame-pixel compositor 0 8))))
        (ok (plusp circular)
            "the circular corner draws part of the pixel")
        (ok (plusp smooth)
            "the smooth corner draws its own edge there")
        (ok (< smooth circular)
            "while covering less of the corner pixel than the circular arc")))
    (multiple-value-bind (surface) (fake-window compositor :app-id "demo")
      (apply-rule-config compositor
                         "(set-decoration :border-width 0 :radius 12 :corner-shape :circular
  :bar :never :background-active \"#ff0000\" :background-inactive \"#ff0000\")
(add-window-rule :app-id \"demo\" :decoration '(:corner-shape :smooth))")
      (rattoon:apply-layout compositor)
      (let ((frame (rattoon:window-frame surface compositor)))
        (ok (eq :smooth
                (rattoon:decoration-corner-shape (rattoon:frame-decoration frame)))
            "a window rule overrides the corner shape")
        (ok (eq :smooth
                (scene:buffer-node-clip-corner-shape
                 (cf:surface-scene-node surface)))
            "and the client clip follows the smooth shape")))))

(deftest a-configured-outer-border-is-a-second-ring
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :outer-border-width 3 :radius 0
  :bar :never :border-active \"#ff0000\" :border-inactive \"#ff0000\"
  :outer-border-colour \"#00ff00\"
  :background-active \"#101010\" :background-inactive \"#101010\")")
    ;; Split the empty group so the first slot draws its chrome (D310).
    (rattoon:workspace-split-frame (rattoon:current-workspace compositor)
                                   :direction :row)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFF00FF00 (cf:frame-pixel compositor 0 100))
        "the outer ring is drawn at the frame's edge")
    (ok (= #xFF00FF00 (cf:frame-pixel compositor 2 100))
        "and is three pixels wide")
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 3 100))
        "the inner border ring starts inside it")
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 4 100))
        "and is two pixels wide")
    (ok (= #xFF101010 (cf:frame-pixel compositor 5 100))
        "the background is inside both rings")))

(deftest an-outer-border-insets-the-content-and-a-rule-overrides-it
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :outer-border-width 3
  :bar :always :bar-height 20 :bar-position :top)
(add-window-rule :app-id \"demo\"
  :decoration '(:outer-border-width 4 :outer-border-colour \"#0000ff\"))")
    (multiple-value-bind (surface) (fake-window compositor :app-id "demo")
      (rattoon:apply-layout compositor)
      (let ((decoration (rattoon:frame-decoration
                         (rattoon:window-frame surface compositor))))
        (ok (= 4 (rattoon:decoration-outer-border-width decoration))
            "a window rule overrides the outer border width")
        (ok (= #xFF0000FF (rattoon:decoration-outer-border-colour decoration))
            "and its colour")
        (ok (equal '(6 26) (node-position surface))
            "the client is inset by both rings and the bar")
        (let ((bar (rattoon::frame-bar-rect decoration 0 0 400 300)))
          (ok (equal '(6 6 388 20) bar)
              "the bar spans the frame's width inside both rings"))))))

(deftest a-hidden-workspace-takes-its-chrome-with-it
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#00ff00\" :border-inactive \"#0000ff\")")
    (fake-window compositor)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFF00FF00 (cf:frame-pixel compositor 0 0))
        "the shown group's frame is active and green")
    (rattoon:switch-workspace "2" :compositor compositor)
    (cf:render-frame compositor)
    (ok (= #xFF000000 (cf:frame-pixel compositor 0 0))
        "the empty group's placeholder draws no frame, so the green border is gone")
    (rattoon:switch-workspace "1" :compositor compositor)
    (cf:render-frame compositor)
    (ok (= #xFF00FF00 (cf:frame-pixel compositor 0 0))
        "switching back draws the active border again")))

(deftest a-commit-in-a-hidden-workspace-does-not-bring-its-chrome-back
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :always :bar-height 20
  :border-active \"#00ff00\" :border-inactive \"#0000ff\"
  :background-active \"#101010\" :background-inactive \"#202020\")")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "demo" :title "a demo window")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (rattoon:switch-workspace "2" :compositor compositor)
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (ok (= #xFF000000 (cf:frame-pixel compositor 0 0))
          "the shown group's empty placeholder draws no frame")
      ;; A terminal renames itself with every prompt, so a commit from a window in a
      ;; group nobody is looking at is the common case.  The frame it commits in is
      ;; still there, and its bar has to be updated -- without the frame's border,
      ;; background and old title coming back over the shown group (D216).
      (setf (srv:xdg-toplevel-title toplevel) "a prompt, renamed")
      (cf:on-surface-commit compositor surface)
      (cf:render-frame compositor)
      (ok (= #xFF000000 (cf:frame-pixel compositor 0 0))
          "a commit in a hidden group leaves the desktop alone")
      (ok (= #xFF000000 (cf:frame-pixel compositor 200 100))
          "and does not paint the hidden frame's background over it")
      (rattoon:switch-workspace "1" :compositor compositor)
      (cf:render-frame compositor)
      (ok (= #xFF00FF00 (cf:frame-pixel compositor 0 0))
          "showing the group again draws its own chrome, not a leftover")
      (ok (equal "a prompt, renamed"
                 (scene:text-node-text
                  (find-title-node (rattoon:window-frame surface compositor))))
          "and the bar says the title the client last committed"))))

(deftest a-workspace-drawn-for-the-first-time-puts-its-frame-at-the-margin
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (apply-rule-config compositor
                       "(set-gaps :width 8 :margin 12)
(set-decoration :border-width 4 :bar :never
  :border-inactive \"#0000ff\" :background-inactive \"#202020\")")
    ;; Group 2 has never been on screen, so this is the first drawing of its frames'
    ;; chrome: placing the block beneath a client that does not exist is what puts it at
    ;; the origin, and the rectangle has to be written after that, not before (D217).
    ;; Split the empty group first so these are real slots rather than its lone
    ;; placeholder, which draws no chrome (D310).
    (rattoon:workspace-split-frame (rattoon:output-workspace
                                    (rattoon:focused-output compositor) "2")
                                   :direction :row)
    (rattoon:switch-workspace "2" :compositor compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFF0000FF (cf:frame-pixel compositor 12 100))
        "the empty frame's border is a margin in from the region's edge")
    (ok (= #xFF202020 (cf:frame-pixel compositor 30 100))
        "with the frame's background inside it")
    (ok (not (= #xFF0000FF (cf:frame-pixel compositor 2 100)))
        "and nothing of the frame at the output's own origin")))

(deftest a-placeholder-empty-frame-draws-no-chrome
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :always :bar-height 20
  :border-inactive \"#445566\" :background-inactive \"#112233\")")
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFF000000 (cf:frame-pixel compositor 0 0))
        "a fresh group's lone empty frame paints no border over the desktop")
    (ok (= #xFF000000 (cf:frame-pixel compositor 100 100))
        "and no background either")))

(deftest a-split-empty-frame-still-shows-its-bar
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 20
  :border-inactive \"#445566\" :background-inactive \"#112233\")")
    (rattoon:workspace-split-frame (rattoon:current-workspace compositor)
                                   :direction :row)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFF445566 (cf:frame-pixel compositor 0 0))
        "a slot with no client still draws its border")
    (ok (= #xFF112233 (cf:frame-pixel compositor 10 10))
        "and its bar, so an empty slot is visible before it is filled")))

(deftest the-bar-shows-the-window-name
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :title-colour-active \"#ffffff\" :background-active \"#000000\")")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "demo" :title "a demo window")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (let* ((window (first (rattoon:workspace-windows
                             (rattoon:current-workspace compositor))))
             (frame (rattoon:window-frame window compositor))
             (title (find-title-node frame)))
        (ok (typep title 'scene:text-node) "the frame owns a title node")
        (ok (equal "a demo window" (scene:text-node-text title))
            "the bar says the client's title")
        (cf:inject-pointer-motion compositor 350 250)
        (cf:render-frame compositor)
        (ok (loop for y from 0 below 20
                  thereis (loop for x from 0 below 200
                                thereis (= #xFFFFFFFF
                                           (cf:frame-pixel compositor x y))))
            "and the title's pixels reach the frame")
        (setf (srv:xdg-toplevel-title toplevel) "renamed")
        (cf:on-surface-commit compositor surface)
        (ok (equal "renamed" (scene:text-node-text title))
            "a commit after a title change renames the bar")
        (setf (srv:xdg-toplevel-title toplevel) nil)
        (cf:on-surface-commit compositor surface)
        (ok (equal "demo" (scene:text-node-text title))
            "a client with no title is named by its application id")))))

(deftest a-frame-s-border-is-drawn-over-the-client-s-square-corners
  ;; The content rectangle is square at its corners and the border is a rounded ring;
  ;; drawn beneath the client, the ring's corner would be covered by the client's own
  ;; pixels.  The border is therefore drawn after the client, and the chrome that is
  ;; behind it -- background, bar, tabs -- stays beneath.
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :radius 6 :bar-height 20)")
    (multiple-value-bind (surface) (fake-window compositor :app-id "demo")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (nodes (rattoon::frame-decoration-nodes frame))
             (border (rattoon::frame-decoration-nodes-border nodes))
             (background (rattoon::frame-decoration-nodes-background nodes))
             (client (cf:surface-scene-node surface))
             (children (scene:node-children
                        (scene:scene-root (cf:compositor-scene compositor)))))
        (ok (> (position border children :test #'eq)
               (position client children :test #'eq))
            "the border draws after the client it surrounds")
        (ok (< (position background children :test #'eq)
               (position client children :test #'eq))
            "and the background stays behind it")))))

(deftest a-frame-with-no-rule-uses-the-section
  (with-rattoon (compositor :width 800 :height 600)
    (apply-rule-config compositor "(set-decoration :border-width 5 :bar :never)")
    (multiple-value-bind (surface) (fake-window compositor :app-id "other")
      (rattoon:apply-layout compositor)
      (ok (= 5 (rattoon:decoration-border-width
                (rattoon:frame-decoration
                 (rattoon:window-frame surface compositor))))
          "a window no rule names keeps the section's decoration"))))

;;; ---------------------------------------------------------------------------
;;; Floating chrome effects and motion
;;; ---------------------------------------------------------------------------

(deftest a-floating-frame-draws-a-configured-shadow
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :never
  :background-active \"#00000000\" :background-inactive \"#00000000\"
  :shadow-blur 12 :shadow-colour \"#ffffffff\" :shadow-x 0 :shadow-y 0)
(add-window-rule :app-id \"dialog\" :float t
  :decoration '(:background-active \"#ff0000\" :background-inactive \"#ff0000\"))")
    (launch-a-floating-window compositor)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 750 550)
    (cf:render-frame compositor)
    ;; The frame is (300 225 200 150); its shadow's white falloff reaches 12 pixels
    ;; outside the shape.
    (let ((near (cf:frame-pixel compositor 297 300))
          (far (cf:frame-pixel compositor 280 300))
          (inside (cf:frame-pixel compositor 400 300)))
      (ok (= #xFF000000 far) "beyond the blur the background is untouched")
      (ok (not (= #xFF000000 near)) "just outside the frame the shadow is drawn")
      (ok (not (= #xFFFFFFFF near)) "and it fades rather than being a hard white edge")
      (ok (= #xFFFF0000 inside) "the frame's own background covers the shadow inside it"))))

(deftest shadow-enabled-gates-the-shadow-and-softness-is-an-alias
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-decoration :border-width 0 :bar :never
  :background-active \"#00000000\" :background-inactive \"#00000000\"
  :shadow-enabled t :shadow-softness 12 :shadow-colour \"#ffffffff\"
  :shadow-x 0 :shadow-y 0)")
    (launch-a-floating-window compositor)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 750 550)
    (cf:render-frame compositor)
    (ok (not (= #xFF000000 (cf:frame-pixel compositor 297 300)))
        "the softness alias configures a shadow that is drawn")
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-decoration :border-width 0 :bar :never
  :background-active \"#00000000\" :background-inactive \"#00000000\"
  :shadow-enabled nil :shadow-blur 12 :shadow-colour \"#ffffffff\"
  :shadow-x 0 :shadow-y 0)")
    (rattoon:apply-layout compositor)
    (cf:render-frame compositor)
    (ok (= #xFF000000 (cf:frame-pixel compositor 297 300))
        ":shadow-enabled nil hides the shadow the blur would draw")))

(deftest title-bar-modes-follow-negotiation-and-force-a-bar
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :negotiated :bar-height 20)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :title "demo")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (ok (equal '(0 0) (node-position surface))
          ":negotiated draws no bar for a window that never negotiated")
      (setf (srv:xdg-toplevel-decoration-mode-in-force toplevel) :server-side)
      (rattoon:apply-layout compositor)
      (ok (equal '(0 20) (node-position surface))
          "and draws one once negotiation selected server-side decorations")
      (apply-rule-config compositor
                         "(set-decoration :border-width 0 :bar :forced :bar-height 20)")
      (rattoon:apply-layout compositor)
      (setf (srv:xdg-toplevel-decoration-mode-in-force toplevel) :client-side)
      (rattoon:apply-layout compositor)
      (ok (equal '(0 20) (node-position surface))
          ":forced keeps the bar even when the client asked for client-side")
      (apply-rule-config compositor
                         "(set-decoration :border-width 0 :bar :on :bar-height 20)")
      (rattoon:apply-layout compositor)
      (ok (equal '(0 0) (node-position surface))
          ":on follows the client's client-side request")
      (setf (srv:xdg-toplevel-decoration-mode-in-force toplevel) nil)
      (rattoon:apply-layout compositor)
      (ok (equal '(0 20) (node-position surface))
          "and draws the bar when the client has no known preference"))))

(deftest title-align-places-the-bar-title-and-tab-text
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20 :title-align :left)")
    (multiple-value-bind (surface) (fake-window compositor :title "abc")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (title (find-title-node frame))
             (left (scene:node-x title))
             (width (scene:node-width title)))
        (ok (= left 4) "a left-aligned title starts at the bar's padding")
        (apply-rule-config compositor
                           "(set-decoration :border-width 0 :bar :always :bar-height 20 :title-align :center)")
        (rattoon:apply-layout compositor)
        (let ((center (scene:node-x title)))
          (ok (> center left) "centering moves the title right")
          (apply-rule-config compositor
                             "(set-decoration :border-width 0 :bar :always :bar-height 20 :title-align :right)")
          (rattoon:apply-layout compositor)
          (ok (> (scene:node-x title) center)
              "right alignment is further right than center")
          (ok (= (+ (scene:node-x title) width) (- 400 4))
              "and ends the title at the bar's right padding")))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :title-align :right :tab-max-width 100 :tab-gap 4)")
    (let* ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (let* ((tab (first (rattoon:frame-tab-layout
                          frame (rattoon:frame-decoration frame) 0 0 400 300)))
             (nodes (rattoon::frame-decoration-nodes frame))
             (node (cdr (assoc (first tab)
                               (rattoon::frame-decoration-nodes-tabs nodes)))))
        (destructuring-bind (client tab-x tab-y tab-width tab-height text) tab
          (declare (ignore client tab-y tab-height text))
          (ok (= (+ (scene:node-x node) (scene:node-width node))
                 (- (+ tab-x tab-width) 4))
              "a right-aligned tab title ends at the tab's right padding"))))))

(defun title-bar-button-rect (frame kind)
  "FRAME's drawn title-bar button KIND as (KIND X Y WIDTH HEIGHT), or NIL."
  (let* ((nodes (rattoon::frame-decoration-nodes frame))
         (rect (and nodes (rattoon::frame-decoration-nodes-rect nodes)))
         (decoration (and nodes (rattoon::frame-decoration-nodes-decoration nodes))))
    (when (and rect decoration)
      (destructuring-bind (rx ry rw rh) rect
        (find kind (rattoon::frame-bar-button-layout
                    frame decoration rx ry rw rh)
              :key #'first)))))

(defun click-title-bar-button (compositor frame kind)
  "Press and release the title-bar button KIND of FRAME through COMPOSITOR."
  (let ((button (title-bar-button-rect frame kind)))
    (unless button (error "no title-bar button ~S on frame" kind))
    (destructuring-bind (button-kind button-x button-y button-width button-height)
        button
      (declare (ignore button-kind))
      (let ((x (+ button-x (floor button-width 2)))
            (y (+ button-y (floor button-height 2))))
        (cf:inject-pointer-motion compositor x y)
        (cf:inject-pointer-button compositor :left :pressed)
        (cf:inject-pointer-button compositor :left :released)))))

(deftest title-bar-buttons-lay-out-fit-and-yield-to-tab-strips
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :radius 8 :bar :always
  :bar-height 30 :buttons '(:minimize :maximize :close)
  :button-position :right :button-size 20 :button-gap 4 :button-padding 5
  :button-corner-radius -1)")
    (multiple-value-bind (surface) (fake-window compositor :title "demo")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (decoration (rattoon:frame-drawing-decoration frame))
             (buttons (rattoon::frame-bar-button-layout
                       frame decoration 0 0 400 300))
             (title (find-title-node frame)))
        (ok (equal '((:minimize 327 5 20 20)
                     (:maximize 351 5 20 20)
                     (:close 375 5 20 20))
                   buttons)
            (format nil "the buttons sit from the title outward at the right edge, got ~S"
                    buttons))
        (ok (= 319 (scene:text-node-max-width title))
            "the title keeps the room clear of the buttons")
        (ok (= 4 (scene:node-x title))
            "and starts at its left padding")
        (apply-rule-config compositor
                          "(set-decoration :border-width 0 :bar :always :bar-height 30
  :buttons '(:minimize :maximize :close) :button-position :left
  :button-size 20 :button-gap 4 :button-padding 5)")
        (let ((left-buttons (rattoon::frame-bar-button-layout
                             frame (rattoon:frame-drawing-decoration frame)
                             0 0 400 300)))
          (ok (equal '((:minimize 53 5 20 20)
                       (:maximize 29 5 20 20)
                       (:close 5 5 20 20))
                     left-buttons)
              (format nil "on the left the last button sits at the left edge, got ~S"
                      left-buttons))
          ;; At ten pixels from the title side, the title still clears the row.
          (ok (= 77 (scene:node-x title))
              "the left-aligned title clears the button block")
          (ok (= 319 (scene:text-node-max-width title))
              "with the button block taken from its room")))))
  (with-rattoon (compositor :width 40 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 30
  :buttons '(:minimize :maximize :close) :button-position :right
  :button-size 20 :button-gap 4 :button-padding 5)")
    (multiple-value-bind (surface) (fake-window compositor :title "narrow")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (decoration (rattoon:frame-drawing-decoration frame))
             (buttons (rattoon::frame-bar-button-layout
                       frame decoration 0 0 40 300)))
        (ok (equal '((:maximize 0 5 20 20) (:close 20 5 20 20)) buttons)
            (format nil "a narrow bar shrinks padding and gap and drops the innermost button, got ~S"
                    buttons)))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :buttons '(:minimize :maximize :close) :button-glyph :always)")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (ok (null (rattoon::frame-bar-button-layout
                 frame (rattoon:frame-drawing-decoration frame) 0 0 400 300))
          "a tab group draws its tab strip instead of window buttons")))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :buttons '(:close) :button-glyph :never :button-background nil)")
    (multiple-value-bind (surface) (fake-window compositor :title "hidden")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (title (find-title-node frame)))
        (ok (null (rattoon::frame-bar-button-layout
                   frame (rattoon:frame-drawing-decoration frame) 0 0 400 300))
            "hidden symbols and no background leave no button row")
        (ok (= 392 (scene:text-node-max-width title))
            "and give the title its whole room")))))

(deftest title-bar-buttons-draw-hover-colours-and-palette
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :radius 8 :bar :always
  :bar-height 30 :buttons '(:minimize :maximize :close)
  :button-size 20 :button-gap 4 :button-padding 5
  :button-glyph :hover :button-glyph-size 10 :button-glyph-stroke 2
  :button-background t
  :title-bar-close \"#ff0000\" :title-bar-close-glyph \"#00ff00\"
  :title-bar-close-glyph-hover \"#0000ff\")
  (set-colors :title-bar-maximize \"#123456\")")
    (multiple-value-bind (surface) (fake-window compositor :title "demo")
      (rattoon:apply-layout compositor)
      (let* ((frame (rattoon:window-frame surface compositor))
             (nodes (rattoon::frame-decoration-nodes frame))
             (close-fill (cdr (assoc :close (rattoon::frame-decoration-nodes-button-fills nodes))))
             (maximize-fill (cdr (assoc :maximize (rattoon::frame-decoration-nodes-button-fills nodes))))
             (close-glyph (cdr (assoc :close (rattoon::frame-decoration-nodes-button-glyphs nodes)))))
        (ok (scene:node-visible-p close-fill)
            "a button with a background fill is drawn")
        (ok (= #xFFFF0000 (scene:rect-node-color close-fill))
            "the close fill uses its configured colour")
        (ok (= #xFF123456 (scene:rect-node-color maximize-fill))
            "and the palette feeds a button fill the decoration did not name")
        (ok (= 8 (scene:rect-node-radius close-fill))
            "a -1 corner radius follows the frame's radius")
        (ok (not (scene:node-visible-p close-glyph))
            ":button-glyph :hover hides the symbol while the pointer is elsewhere")
        (cf:inject-pointer-motion compositor 385 15)
        (ok (scene:node-visible-p close-glyph)
            "hovering the button shows its symbol")
        (let ((octets (scene:bitmap-node-octets close-glyph)))
          (ok (loop for offset from 0 below (length octets) by 4
                    thereis (and (plusp (aref octets (+ offset 3)))
                                 (= 255 (aref octets offset))
                                 (zerop (aref octets (+ offset 1)))
                                 (zerop (aref octets (+ offset 2)))))
              "the hovered symbol uses the hover symbol colour"))
        (cf:inject-pointer-motion compositor 350 15)
        (ok (not (scene:node-visible-p close-glyph))
            "moving off the button hides a hover-only symbol again")
        (cf:inject-pointer-motion compositor 385 15)
        (cf:render-frame compositor)
        (ok (= #xFFFF0000 (cf:frame-pixel compositor 379 15))
            "the button fill paints its colour on screen")))))

(deftest title-bar-buttons-maximize-minimize-close-and-cancel
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 30
  :buttons '(:minimize :maximize :close) :button-position :right
  :button-size 20 :button-gap 4 :button-padding 5 :button-glyph :always)")
    (multiple-value-bind (surface) (fake-window compositor :title "actions")
      (rattoon:apply-layout compositor)
      (let ((frame (rattoon:window-frame surface compositor)))
        (click-title-bar-button compositor frame :maximize)
        (ok (eq t (rattoon:frame-maximized-p frame))
            "the maximize button maximizes the frame")
        (rattoon:apply-layout compositor)
        (click-title-bar-button compositor frame :maximize)
        (ok (eq nil (rattoon:frame-maximized-p frame))
            "clicking it again restores the frame")
        (let ((button (title-bar-button-rect frame :maximize)))
          (destructuring-bind (kind bx by bw bh) button
            (declare (ignore kind))
            (cf:inject-pointer-motion compositor (+ bx (floor bw 2))
                                      (+ by (floor bh 2)))
            (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
                "a press on a button is consumed")
            (cf:inject-pointer-motion compositor 390 280)
            (ok (eq t (cf:inject-pointer-button compositor :left :released))
                "a release after leaving the button is consumed too")
            (ok (eq nil (rattoon:frame-maximized-p frame))
                "but does not run the action")))
        (click-title-bar-button compositor frame :minimize)
        (ok (member surface
                    (rattoon:workspace-minimized (rattoon:current-workspace compositor))
                    :test #'eq)
            "the minimize button removes the window into the minimized list"))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 30
  :buttons '(:minimize :maximize :close) :button-position :right
  :button-size 20 :button-gap 4 :button-padding 5 :button-glyph :always)")
    (multiple-value-bind (surface node toplevel) (fake-window compositor :title "closing")
      (declare (ignore node))
      (rattoon:apply-layout compositor)
      (let ((frame (rattoon:window-frame surface compositor)))
        (click-title-bar-button compositor frame :close)
        (ok (eq t (recording-toplevel-closed toplevel))
            "the close button asks the client to close"))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 30
  :buttons '(:maximize :close) :button-position :right
  :button-size 20 :button-gap 4 :button-padding 5 :button-glyph :always)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :title "fixed")
      (declare (ignore node))
      (setf (srv:xdg-toplevel-max-width toplevel) 100
            (srv:xdg-toplevel-max-height toplevel) 100)
      (rattoon:apply-layout compositor)
      (let ((frame (rattoon:window-frame surface compositor)))
        (click-title-bar-button compositor frame :maximize)
        (ok (eq nil (rattoon:frame-maximized-p frame))
            "a fixed-size window's maximize button is disabled")))))

(deftest a-title-bar-maximize-button-configures-the-client-at-the-maximized-size
  ;; A title-bar button press does not focus its frame.  When the release maximizes an
  ;; unfocused frame, the keyboard focus moves to the client and queues an activation
  ;; configure with the old slot size; the layout's maximized configure must not be
  ;; overtaken by that older request when the cycle ends, or the frame fills the group
  ;; while the client stays at its original size.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 30
  :buttons '(:maximize) :button-position :right :button-size 20
  :button-gap 4 :button-padding 5)")
    (multiple-value-bind (first first-node first-toplevel)
        (fake-window compositor :title "first")
      (declare (ignore first-node))
      (multiple-value-bind (second)
          (fake-window compositor :title "second")
        (declare (ignore second))
        (rattoon:apply-layout compositor)
        (run-idles compositor)
        (let* ((frame (rattoon:window-frame first compositor))
               (before-width (srv:xdg-toplevel-configure-width first-toplevel)))
          (click-title-bar-button compositor frame :maximize)
          (run-idles compositor)
          (ok (rattoon:frame-maximized-p frame)
              "the maximize button maximizes the frame")
          (ok (< before-width 800)
              (format nil "the unfocused window started at a narrower slot, got ~D"
                      before-width))
          (destructuring-bind (width height states)
              (first (configure-shapes first-toplevel))
            (ok (= 800 width)
                (format nil "the newest configure asks for the maximized content width, got ~D"
                        width))
            (ok (= 570 height)
                (format nil "and its height, got ~D" height))
            (ok (member xdg:+xdg-toplevel-state-maximized+ states)
                "with the maximized state"))
          (ok (= 800 (srv:xdg-toplevel-configure-width first-toplevel))
              "and the toplevel remembers that size as its latest configure"))))))

(deftest title-format-renders-tab-labels
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4 :title-format \"{index}: {title} [{app_id}]\")")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (ok (equal '("1: first [one]" "2: second [two]") (tab-titles frame))
          (format nil "the template fills {index}, {title} and {app_id}, got ~S"
                  (tab-titles frame)))
      (let* ((nodes (rattoon::frame-decoration-nodes frame))
             (shown-node (cdr (assoc (rattoon:frame-shown-client frame)
                                     (rattoon::frame-decoration-nodes-tabs nodes)))))
        (ok (string= "2: second [two]" (scene:text-node-text shown-node))
            "the shown tab's text node carries the formatted label"))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 120 :tab-gap 4 :title-format \"{index}.{title}/{app_id}\")")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :app-id "nameless"))
           (second (fake-window compositor :app-id "namedapp" :title "named"))
           (frame (rattoon:workspace-frame-of group first)))
      (rattoon:assign-client :client second :workspace group
                             :frame frame :focus nil :compositor compositor)
      (rattoon:apply-layout compositor)
      (let ((labels (tab-titles frame)))
        (ok (equal '("1.nameless/nameless" "2.named/namedapp") labels)
            (format nil "a window with no title shows its app id, got ~S" labels)))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4 :title-format \"\")")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (ok (equal '("" "") (tab-titles frame))
          "an empty template draws the slots alone")
      (let ((nodes (rattoon::frame-decoration-nodes frame)))
        (ok (not (loop for (nil . node) in (rattoon::frame-decoration-nodes-tabs nodes)
                       thereis (scene:node-visible-p node)))
            "and no tab text is drawn")))))

(deftest visible-and-hide-when-single-gate-the-bar
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 20
                                        :hide-when-single t)")
    (multiple-value-bind (surface) (fake-window compositor :title "alone")
      (rattoon:apply-layout compositor)
      (let ((frame (rattoon:window-frame surface compositor))
            (group (rattoon:current-workspace compositor)))
        (ok (equal '(2 2) (node-position surface))
            "a single-client frame with :hide-when-single has no bar and keeps its space")
        (ok (null (rattoon:frame-tab-layout
                   frame (rattoon:frame-drawing-decoration frame) 0 0 400 300))
            "and has no tab strip")
        (ok (= 2 (second (node-position surface)))
            "the client starts at the border's top edge, not below a bar")
        (multiple-value-bind (second) (fake-window compositor :title "second")
          (rattoon:assign-client :client second
                                 :workspace group :frame frame :focus t
                                 :compositor compositor)
          (rattoon:apply-layout compositor)
          (ok (= 2 (length (rattoon:frame-tab-layout
                            frame (rattoon:frame-drawing-decoration frame)
                            0 0 400 300)))
              "a joined window brings the tab strip back")
          (ok (= 22 (second (node-position second)))
              "and the content is inset below the bar again")
          (rattoon:workspace-remove-window group second)
          (rattoon:apply-layout compositor)
          (ok (equal '(2 2) (node-position surface))
              "leaving one window hides the bar and its space again")))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4 :visible nil)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "alpha"))
           (second (fake-window compositor :title "beta"))
           (frame (rattoon:workspace-frame-of group first))
           (before second))
      (declare (ignore first))
      (rattoon:assign-client :client second :workspace group
                             :frame frame :focus t :compositor compositor)
      (rattoon:apply-layout compositor)
      (ok (equal '(2 2) (node-position (rattoon:frame-shown-client frame)))
          ":visible nil hides the bar and lets the client take its space")
      (ok (null (rattoon:frame-tab-layout
                 frame (rattoon:frame-drawing-decoration frame) 0 0 400 300))
          "and no tab strip is drawn")
      (ok (null (rattoon:frame-tab-at frame 5 8))
          "a press cannot land on a hidden tab strip")
      (rattoon:rotate-frame :compositor compositor)
      (ok (not (eq before (rattoon:frame-shown-client frame)))
          "tabs still switch from the keyboard when the bar is hidden"))))

(deftest max-tabs-scrolls-or-shrinks-the-strip
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4 :title-format \"{index}\"
  :max-tabs 2 :overflow :scroll)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one"))
           (frame (rattoon:workspace-frame-of group first)))
      (dolist (title '("two" "three" "four"))
        (let ((window (fake-window compositor :title title)))
          (rattoon:assign-client :client window :workspace group
                                 :frame frame :focus t :compositor compositor)))
      (rattoon:apply-layout compositor)
      (let* ((decoration (rattoon:frame-drawing-decoration frame))
             (tabs (rattoon:frame-tab-layout frame decoration 0 0 400 300)))
        (ok (= 2 (length tabs))
            "a scrolling strip shows only :max-tabs slots")
        (ok (equal '("3" "4") (mapcar #'sixth tabs))
            (format nil "and starts on a run ending at the shown tab, got ~S"
                    (mapcar #'sixth tabs)))
        (let ((nodes (rattoon::frame-decoration-nodes frame)))
          (ok (string= "‹"
                       (scene:text-node-text
                        (rattoon::frame-decoration-nodes-previous-button nodes)))
              "the previous cycle button is drawn")
          (ok (string= "›"
                       (scene:text-node-text
                        (rattoon::frame-decoration-nodes-next-button nodes)))
              "and so is the next button"))
        (ok (eq (nth 2 (rattoon:frame-stack frame))
                (rattoon:frame-tab-at frame 5 10))
            "the previous button answers the previous tab")
        (ok (eq (first (rattoon:frame-stack frame))
                (rattoon:frame-tab-at frame 390 10))
            "and the next button wraps to the first tab")
        (cf:inject-pointer-motion compositor 5 10)
        (cf:inject-pointer-button compositor :left :pressed)
        (cf:inject-pointer-button compositor :left :released)
        (rattoon:apply-layout compositor)
        (ok (eq (nth 2 (rattoon:frame-stack frame))
                (rattoon:frame-shown-client frame))
            "a press on the previous button selects the previous tab")
        (let ((shifted (rattoon:frame-tab-layout
                        frame (rattoon:frame-drawing-decoration frame) 0 0 400 300
                        :strip-first
                        (rattoon::frame-decoration-nodes-tab-strip-first
                         (rattoon::frame-decoration-nodes frame)))))
          (ok (equal '("3" "4") (mapcar #'sixth shifted))
              "the run stays while the selected tab is already visible"))
        ;; Select the unseen tab before the run: the strip moves to include it.
        (rattoon:select-tab frame (nth 1 (rattoon:frame-stack frame)) compositor)
        (rattoon:apply-layout compositor)
        (let ((scrolled (rattoon:frame-tab-layout
                         frame (rattoon:frame-drawing-decoration frame) 0 0 400 300
                         :strip-first
                         (rattoon::frame-decoration-nodes-tab-strip-first
                          (rattoon::frame-decoration-nodes frame)))))
          (ok (equal '("2" "3") (mapcar #'sixth scrolled))
              "stepping before the run shifts it one slot back")))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4 :title-format \"{index}\"
  :max-tabs 2 :overflow :shrink)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one"))
           (frame (rattoon:workspace-frame-of group first)))
      (dolist (title '("two" "three"))
        (let ((window (fake-window compositor :title title)))
          (rattoon:assign-client :client window :workspace group
                                 :frame frame :focus t :compositor compositor)))
      (rattoon:apply-layout compositor)
      (ok (equal '("1" "2" "3")
                 (mapcar #'sixth
                         (rattoon:frame-tab-layout
                          frame (rattoon:frame-drawing-decoration frame)
                          0 0 400 300)))
          "shrink narrows every tab instead of scrolling at :max-tabs")
      (ok (null (rattoon::frame-tab-controls
                 frame (rattoon:frame-drawing-decoration frame) 0 0 400 300))
          "and draws no cycle buttons"))))

(deftest tab-bar-attach-and-gap-place-the-bar-and-window
  (let* ((framed (rattoon:make-decoration :border-width 2 :bar :always :bar-height 26))
         (joined (rattoon:make-decoration :border-width 2 :bar :always :bar-height 26
                                           :attach :joined))
         (apart (rattoon:make-decoration :border-width 2 :bar :always :bar-height 26
                                          :attach :none :gap 12))
         (bottom (rattoon:make-decoration :border-width 2 :bar :always :bar-height 26
                                           :bar-position :bottom
                                           :attach :none :gap 12)))
    (ok (equal '(2 2 796 26) (rattoon::frame-bar-rect framed 0 0 800 600))
        "a framed bar stays inside the border")
    (ok (equal '(0 0 800 600) (rattoon::frame-window-rect framed 0 0 800 600))
        "and the window fills the frame")
    (ok (equal '(0 0 800 26) (rattoon::frame-bar-rect joined 0 0 800 600))
        "a joined bar sits outside the border and spans the frame's width")
    (ok (equal '(0 26 800 574) (rattoon::frame-window-rect joined 0 0 800 600))
        "touching the window without a gap")
    (ok (equal '(2 28 796 570)
               (multiple-value-list
                (rattoon::frame-content-rect joined 0 0 800 600)))
        "with the content still inset by the border")
    (ok (equal '(0 0 800 26) (rattoon::frame-bar-rect apart 0 0 800 600))
        "an unattached top bar sits at the frame's outer edge")
    (ok (equal '(0 38 800 562) (rattoon::frame-window-rect apart 0 0 800 600))
        "leaving the gap between the bar and the window")
    (ok (equal '(2 40 796 558)
               (multiple-value-list
                (rattoon::frame-content-rect apart 0 0 800 600)))
        "so the content also gives up the gap")
    (ok (equal '(0 574 800 26) (rattoon::frame-bar-rect bottom 0 0 800 600))
        "a bottom bar sits at the bottom outer edge")
    (ok (equal '(0 0 800 562) (rattoon::frame-window-rect bottom 0 0 800 600))
        "with its gap taken from the top side")
    (ok (equal '(2 2 796 558)
               (multiple-value-list
                (rattoon::frame-content-rect bottom 0 0 800 600)))
        "and the content above the bar"))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 10 :margin 10)
                        (set-decoration :border-width 2 :bar :always :bar-height 20
                                        :attach :none :gap -1
                                        :background-active \"#112233\"
                                        :background-inactive \"#112233\")
                        (add-window-rule :app-id \"demo\"
                          :decoration '(:attach :joined :gap 12))")
    (multiple-value-bind (plain) (fake-window compositor :app-id "plain")
      (multiple-value-bind (demo) (fake-window compositor :app-id "demo")
        (rattoon:apply-layout compositor)
        (let* ((group (rattoon:current-workspace compositor))
               (rects (rattoon::workspace-frame-rects group 0 0 800 600))
               (plain-frame (rattoon:window-frame plain compositor))
               (demo-frame (rattoon:window-frame demo compositor))
               (plain-rect (rest (assoc plain-frame rects)))
               (demo-rect (rest (assoc demo-frame rects))))
          (ok (= 10 (rattoon:decoration-gap (rattoon:frame-decoration plain-frame)))
              "a -1 gap resolves to the group layout's gap")
          (ok (= (+ (second plain-rect) 2 20 10) (second (node-position plain)))
              "so the client starts below the bar, gap and border")
          (ok (eq :joined
                  (rattoon:decoration-attach (rattoon:frame-decoration demo-frame)))
              "a window rule can override the attach mode")
          (ok (= (+ (second demo-rect) 2 20) (second (node-position demo)))
              "and a joined bar leaves no gap")
          (let* ((nodes (rattoon::frame-decoration-nodes plain-frame))
                 (bar-fill (rattoon::frame-decoration-nodes-bar-fill nodes)))
            (ok (scene:node-visible-p bar-fill)
                "a bar outside the window background draws its own fill")
            (ok (= #xFF112233 (scene:rect-node-color bar-fill))
                "in the frame background colour when no gap colour is set")
            (ok (equal (list (first plain-rect) (second plain-rect)
                             (third plain-rect) 20)
                       (list (scene:node-x bar-fill) (scene:node-y bar-fill)
                             (scene:node-width bar-fill)
                             (scene:node-height bar-fill)))
                "spanning the frame's full width at its outer edge")))))))

(deftest side-bars-place-the-bar-window-and-content-on-their-edge
  (let* ((left-framed (rattoon:make-decoration :border-width 2 :bar :always
                                                :bar-height 60 :bar-position :left))
         (left-joined (rattoon:make-decoration :border-width 2 :bar :always
                                                :bar-height 60 :bar-position :left
                                                :attach :joined))
         (left-apart (rattoon:make-decoration :border-width 2 :bar :always
                                               :bar-height 60 :bar-position :left
                                               :attach :none :gap 12))
         (right-framed (rattoon:make-decoration :border-width 2 :bar :always
                                                 :bar-height 60 :bar-position :right))
         (right-apart (rattoon:make-decoration :border-width 2 :bar :always
                                                :bar-height 60 :bar-position :right
                                                :attach :none :gap 12)))
    (ok (equal '(2 2 60 596) (rattoon::frame-bar-rect left-framed 0 0 800 600))
        "a framed left bar spans the frame's inner height")
    (ok (equal '(0 0 800 600) (rattoon::frame-window-rect left-framed 0 0 800 600))
        "a framed bar leaves the window the whole frame")
    (ok (equal '(62 2 736 596)
               (multiple-value-list
                (rattoon::frame-content-rect left-framed 0 0 800 600)))
        "the content sits right of the bar and border")
    (ok (equal '(0 0 60 600) (rattoon::frame-bar-rect left-joined 0 0 800 600))
        "a joined left bar sits outside the border at the outer edge")
    (ok (equal '(60 0 740 600) (rattoon::frame-window-rect left-joined 0 0 800 600))
        "touching the window")
    (ok (equal '(62 2 736 596)
               (multiple-value-list
                (rattoon::frame-content-rect left-joined 0 0 800 600)))
        "and the content is inset by the bar and border")
    (ok (equal '(0 0 60 600) (rattoon::frame-bar-rect left-apart 0 0 800 600))
        "an unattached left bar stays at the frame edge")
    (ok (equal '(72 0 728 600) (rattoon::frame-window-rect left-apart 0 0 800 600))
        "leaving the gap between the bar and the window")
    (ok (equal '(74 2 724 596)
               (multiple-value-list
                (rattoon::frame-content-rect left-apart 0 0 800 600)))
        "so the content gives up the bar and gap on the left")
    (ok (equal '(738 2 60 596)
               (rattoon::frame-bar-rect right-framed 0 0 800 600))
        "a framed right bar sits inside the right border")
    (ok (equal '(2 2 736 596)
               (multiple-value-list
                (rattoon::frame-content-rect right-framed 0 0 800 600)))
        "with the content left of the bar")
    (ok (equal '(740 0 60 600) (rattoon::frame-bar-rect right-apart 0 0 800 600))
        "a right unattached bar sits at the right edge")
    (ok (equal '(0 0 728 600) (rattoon::frame-window-rect right-apart 0 0 800 600))
        "with its gap on the right")
    (ok (equal '(2 2 724 596)
               (multiple-value-list
                (rattoon::frame-content-rect right-apart 0 0 800 600)))
        "and the content inset from that side"))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :bar :always :bar-height 60
  :bar-position :left :attach :none :gap 10)")
    (multiple-value-bind (surface) (fake-window compositor :title "side")
      (rattoon:apply-layout compositor)
      (ok (equal '(72 2) (node-position surface))
          "the client is placed right of a left bar, gap and border"))))

(deftest side-bar-clip-radii-keep-the-bar-side-square
  (let ((frame (rattoon:make-frame))
        (entries
          (list
           (list "left framed"
                 (rattoon:make-decoration :radius 12 :border-width 2
                                          :bar :always :bar-height 20
                                          :bar-position :left)
                 '(0 10 10 0))
           (list "right framed"
                 (rattoon:make-decoration :radius 12 :border-width 2
                                          :bar :always :bar-height 20
                                          :bar-position :right)
                 '(10 0 0 10))
           (list "left outside"
                 (rattoon:make-decoration :radius 12 :border-width 2
                                          :bar :always :bar-height 20
                                          :bar-position :left :attach :none)
                 '(10 10 10 10)))))
    (dolist (entry entries)
      (destructuring-bind (name decoration radii) entry
        (setf (rattoon:frame-decoration frame) decoration)
        (ok (equal radii (rattoon::window-clip-radii frame))
            (format nil "~A corners are ~S, got ~S" name radii
                    (rattoon::window-clip-radii frame)))))))

(deftest a-side-tab-strip-stacks-slots-with-padding-and-accent
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 80
  :bar-position :left :tab-max-width 50 :tab-gap 4 :tab-bar-padding 8)")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (let* ((decoration (rattoon:frame-drawing-decoration frame))
             (tabs (rattoon:frame-tab-layout frame decoration 0 0 400 300)))
        (destructuring-bind ((first-client fx fy fw fh first-text)
                             (second-client sx sy sw sh second-text))
            tabs
          (declare (ignore sw sh second-text))
          (ok (equal (list first-text second-text)
                     '("first" "second"))
              "the side strip labels both tabs")
          (ok (and (zerop fx) (= 8 fy) (= 80 fw) (= 50 fh))
              (format nil "the first slot starts after the 8px padding, got ~S"
                      (list fx fy fw fh)))
          (ok (and (zerop sx) (= (+ 8 50 4) sy))
              (format nil "the second slot stacks below with the tab gap, got ~S"
                      (list sx sy)))
          (ok (eq first-client (rattoon::frame-tab-at frame 40 30))
              "a press in the first slot hits the first tab")
          (cf:inject-pointer-motion compositor 40 30)
          (cf:inject-pointer-button compositor :left :pressed)
          (cf:inject-pointer-button compositor :left :released)
          (rattoon:apply-layout compositor)
          (ok (eq first-client (rattoon:frame-shown-client frame))
              "and selects it")
          (let* ((nodes (rattoon::frame-decoration-nodes frame))
                 (highlight (rattoon::frame-decoration-nodes-highlight nodes)))
            (ok (and (= (- (+ fx fw) 2) (scene:node-x highlight))
                     (= fy (scene:node-y highlight))
                     (= 2 (scene:node-width highlight))
                     (= fh (scene:node-height highlight)))
                "the accent strip runs along the right edge of a left-bar slot")))))))

(deftest a-side-scrolling-strip-cycles-with-up-and-down-glyphs
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 80
  :bar-position :right :title-format \"{index}\" :max-tabs 1 :overflow :scroll
  :tab-gap 4)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one"))
           (frame (rattoon:workspace-frame-of group first)))
      (dolist (title '("two" "three"))
        (let ((window (fake-window compositor :title title)))
          (rattoon:assign-client :client window :workspace group
                                 :frame frame :focus t :compositor compositor)))
      (rattoon:apply-layout compositor)
      (let* ((decoration (rattoon:frame-drawing-decoration frame))
             (controls (rattoon::frame-tab-controls frame decoration 0 0 400 300))
             (tabs (rattoon:frame-tab-layout frame decoration 0 0 400 300))
             (nodes (rattoon::frame-decoration-nodes frame)))
        (ok (equal '((:previous 320 0 80 32) (:next 320 268 80 32)) controls)
            (format nil "the side cycle buttons sit top and bottom, got ~S" controls))
        (ok (string= "▴"
                     (scene:text-node-text
                      (rattoon::frame-decoration-nodes-previous-button nodes)))
            "the previous button points up")
        (ok (string= "▾"
                     (scene:text-node-text
                      (rattoon::frame-decoration-nodes-next-button nodes)))
            "and the next button points down")
        (ok (equal '(320 40 80 220 "3")
                   (list (second (first tabs)) (third (first tabs))
                         (fourth (first tabs)) (fifth (first tabs))
                         (sixth (first tabs))))
            (format nil "the one visible slot sits between the buttons, got ~S"
                    (first tabs)))
        (ok (eq (nth 1 (rattoon:frame-stack frame))
                (rattoon::frame-tab-at frame 360 10))
            "the top button answers the previous tab")
        (ok (eq first (rattoon::frame-tab-at frame 360 290))
            "and the bottom button cycles forward")))))

(deftest a-detached-tab-bar-honours-padding-and-slot-corner-radius
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 40
  :attach :none :gap 10 :tab-max-width 100 :tab-gap 4 :tab-bar-padding 8
  :tab-bar-background \"#ff0000\" :tab-bar-active \"#00ff00\"
  :tab-bar-corner-radius 8)")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (let* ((decoration (rattoon:frame-drawing-decoration frame))
             (tabs (rattoon:frame-tab-layout frame decoration 0 0 400 300))
             (nodes (rattoon::frame-decoration-nodes frame))
             (shown (rattoon:frame-shown-client frame))
             (fill (cdr (assoc shown (rattoon::frame-decoration-nodes-tab-fills nodes))))
             (bar-fill (rattoon::frame-decoration-nodes-bar-fill nodes)))
        (ok (= 8 (second (first tabs)))
            "the first detached slot starts after the configured padding")
        (ok (= 8 (scene:rect-node-radius fill))
            "a detached slot fill uses the tab-bar corner radius")
        (ok (= 8 (scene:rect-node-radius bar-fill))
            "and the bar strip follows the same resolved radius")))))

(deftest the-palette-colours-the-overview
  (with-rattoon (compositor :width 320 :height 240 :workspace-count 2)
    (fake-window compositor :title "alpha" :width 100 :height 80)
    (apply-rule-config compositor
                       "(set-colors :overview-background-tint \"#202020\"
                          :overview-workspace-background \"#303030\"
                          :overview-frame \"#505050\" :overview-badge \"#606060\"
                          :text-primary \"#707070\" :text-muted \"#808080\"
                          :warning \"#909090\" :error \"#a0a0a0\"
                          :insert-hint \"#b0b0b0\")
                        (set-decoration :bar :always :bar-height 20 :border-width 0)")
    (let* ((view (rattoon:overview-show compositor))
           (children (overlay-children compositor))
           (rect-colours (loop for node in children
                               when (typep node 'scene:rect-node)
                                 collect (scene:rect-node-color node)))
           (text-colours (loop for node in children
                               when (typep node 'scene:text-node)
                                 collect (scene:text-node-colour node))))
      (declare (ignore view))
      (ok (member #xFF202020 rect-colours)
          "the overview sheet uses :overview-background-tint")
      (ok (member #xFF303030 rect-colours)
          "a tile uses :overview-workspace-background")
      (ok (member #xFF505050 rect-colours)
          "a frame outline uses :overview-frame")
      (ok (member #xFF606060 rect-colours)
          "the selection ring uses :overview-badge")
      (ok (member #xFF909090 rect-colours)
          "the drop ring uses :warning")
      (ok (member #xFFA0A0A0 rect-colours)
          "a close box uses :error")
      (ok (member #xFFB0B0B0 rect-colours)
          "the drag ghost uses :insert-hint")
      (ok (member #xFF707070 text-colours)
          "a frame title uses :text-primary")
      (ok (member #xFF808080 text-colours)
          "a tile label uses :text-muted")
      (cf:inject-pointer-motion compositor 300 220)
      (cf:render-frame compositor)
      (ok (= #xFF202020 (cf:frame-pixel compositor 2 220))
          "the palette's sheet colour reaches the screen"))
    (rattoon:overview-hide compositor)))

(deftest the-palette-feeds-decoration-defaults-and-a-rule-wins
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-colors :border-focused \"#ff0000\"
                          :border-unfocused \"#00ff00\"
                          :title-bar-background \"#112233\"
                          :tab-bar-active \"#0000ff\")
                        (set-decoration :border-width 2
                          :border-inactive \"#00ffff\" :bar :never)
                        (add-window-rule :app-id \"demo\"
                          :decoration '(:border-active \"#0000ff\"))")
    (multiple-value-bind (plain) (fake-window compositor :app-id "plain")
      (multiple-value-bind (demo) (fake-window compositor :app-id "demo")
        (rattoon:apply-layout compositor)
        (let ((base (rattoon:decoration-for-window plain compositor))
              (ruled (rattoon:decoration-for-window demo compositor)))
          (ok (= #xFFFF0000 (rattoon:decoration-border-active base))
              "an omitted focused border colour follows the palette")
          (ok (= #xFF00FFFF (rattoon:decoration-border-inactive base))
              "an explicit SET-DECORATION colour wins over the palette")
          (ok (= #xFF112233 (rattoon:decoration-background-active base))
              "the title-bar background feeds the frame background")
          (ok (= #xFF0000FF (rattoon:decoration-tab-bar-active base))
              "and the tab-bar table feeds the tab-bar defaults")
          (ok (= #xFF0000FF (rattoon:decoration-border-active ruled))
              "a window rule's decoration colour wins over the palette")
          (ok (= #xFF00FFFF (rattoon:decoration-border-inactive ruled))
              "while the rest of the rule's decoration is inherited"))))))

(deftest set-colors-repaints-an-existing-frame-and-paints-the-backdrop
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-colors :border-focused \"#ff0000\")
                        (set-decoration :border-width 2 :bar :never :radius 0
                          :border-inactive \"#00ff00\"
                          :background-active \"#00000000\"
                          :background-inactive \"#00000000\")")
    (fake-window compositor :app-id "plain" :width 200 :height 100)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 350 250)
    (cf:render-frame compositor)
    (ok (= #xFFFF0000 (cf:frame-pixel compositor 200 0))
        "the palette's focused border colour is drawn")
    (rattoon:set-colors :border-focused "#0000ff")
    (cf:render-frame compositor)
    (ok (= #xFF0000FF (cf:frame-pixel compositor 200 0))
        "SET-COLORS repaints a frame that is already on screen"))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-colors :backdrop \"#112233\")
                        (set-decoration :opaque-fullscreen t :border-width 0
                          :bar :never
                          :background-active \"#00000000\"
                          :background-inactive \"#00000000\")
                        (add-window-rule :app-id \"movie\" :opacity 0.5)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :app-id "movie" :width 400 :height 300)
      (declare (ignore node))
      (srv:toplevel-fullscreen-requested surface toplevel nil)
      (rattoon:apply-layout compositor)
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (ok (= #xFF112233 (cf:frame-pixel compositor 100 150))
          "the palette's backdrop paints behind an opaque fullscreen window"))))

(deftest tab-bar-colours-fill-slots-and-colour-labels
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
  :tab-max-width 100 :tab-gap 4
  :tab-bar-background \"#101010\" :tab-bar-text \"#00ff00\"
  :tab-bar-active \"#0000ff\" :tab-bar-active-text \"#ffff00\"
  :tab-bar-active-unfocused \"#333333\"
  :tab-bar-active-unfocused-text \"#cccccc\"
  :tab-bar-gap \"#ff00ff\")")
    (let ((frame (two-tabs-in-one-frame compositor)))
      (rattoon:apply-layout compositor)
      (cf:inject-pointer-motion compositor 390 250)
      (cf:render-frame compositor)
      (let* ((decoration (rattoon:frame-drawing-decoration frame))
             (tabs (rattoon:frame-tab-layout frame decoration 0 0 400 300))
             (nodes (rattoon::frame-decoration-nodes frame))
             (shown (rattoon:frame-shown-client frame))
             (shown-tab (find shown tabs :key #'first :test #'eq))
             (other-tab (first (remove shown-tab tabs :test #'eq)))
             (shown-text (cdr (assoc shown
                                     (rattoon::frame-decoration-nodes-tabs nodes))))
             (other-text (cdr (assoc (first other-tab)
                                     (rattoon::frame-decoration-nodes-tabs nodes))))
             (shown-fill (cdr (assoc shown
                                     (rattoon::frame-decoration-nodes-tab-fills nodes)))))
        (ok (= #xFFFF00FF (cf:frame-pixel compositor 106 2))
            "the gap between slots is painted in the tab-bar gap colour")
        (ok (= #xFF0000FF
               (cf:frame-pixel compositor (+ (second shown-tab) 2) 2))
            "the shown tab's slot uses the active colour")
        (ok (= #xFF101010
               (cf:frame-pixel compositor (+ (second other-tab) 2) 2))
            "the other tab's slot uses the background colour")
        (ok (= #xFFFFFF00 (scene:text-node-colour shown-text))
            "the shown label uses the active text colour")
        (ok (= #xFF00FF00 (scene:text-node-colour other-text))
            "the other label uses the tab text colour")
        (ok (and (scene:node-visible-p shown-fill)
                 (= (second shown-tab) (scene:node-x shown-fill)))
            "the slot fill rectangle matches the tab it fills")
        (ok (not (scene:node-visible-p
                  (rattoon::frame-decoration-nodes-highlight nodes)))
            "the slot fill replaces the accent line under the shown tab")
        (let* ((rect (rattoon::frame-decoration-nodes-rect nodes))
               (rect-x (first rect))
               (rect-y (second rect))
               (rect-width (third rect))
               (rect-height (fourth rect)))
          (rattoon::sync-frame-decoration
           (cf:compositor-scene compositor) frame
           rect-x rect-y rect-width rect-height
           :decoration decoration
           :content-rect (multiple-value-list
                          (rattoon::frame-content-rect decoration
                                                       rect-x rect-y
                                                       rect-width rect-height))
           :active nil :visible t :compositor compositor)
          (ok (= #xFF333333
                 (scene:rect-node-color
                  (cdr (assoc shown
                              (rattoon::frame-decoration-nodes-tab-fills nodes)))))
              "an unfocused frame's shown slot uses the active-unfocused colour")
          (ok (= #xFFCCCCCC
                 (scene:text-node-colour
                  (cdr (assoc shown
                              (rattoon::frame-decoration-nodes-tabs nodes)))))
              "and its label uses the active-unfocused text colour")
          (ok (= #xFF101010
                 (scene:rect-node-color
                  (cdr (assoc (first other-tab)
                              (rattoon::frame-decoration-nodes-tab-fills nodes)))))
              "while the other slot keeps the background colour"))))))

(deftest a-floating-frame-blurs-the-backdrop-under-a-configured-blur
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-decoration :border-width 0 :bar :never
  :background-active \"#00000000\" :background-inactive \"#00000000\"
  :blur 8)")
    (let ((scene (cf:compositor-scene compositor)))
      ;; A sharp vertical edge behind the floating frame: white on the left, black on the
      ;; right, with the frame centred over the boundary.
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFFFFFFFF))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFF000000)
                                    :x 400 :y 0))
    (launch-a-floating-window compositor)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 750 550)
    (cf:render-frame compositor)
    (let ((inside (cf:frame-pixel compositor 400 300))
          (outside (cf:frame-pixel compositor 400 100)))
      (ok (= #xFF000000 outside) "outside the frame the backdrop edge is still sharp")
      (ok (not (= #xFFFFFFFF inside)) "inside the frame the white side is blurred")
      (ok (not (= #xFF000000 inside)) "and so is the black side")
      (ok (< 40 (ldb (byte 8 16) inside) 220) "leaving a mid-grey transition"))))

(deftest a-global-blur-radius-frosts-a-frame-that-names-none
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-blur :enabled t :radius 8)
(set-decoration :border-width 0 :bar :never
  :background-active \"#00000000\" :background-inactive \"#00000000\")")
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFFFFFFFF))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFF000000)
                                    :x 400 :y 0))
    (launch-a-floating-window compositor)
    (rattoon:apply-layout compositor)
    (cf:inject-pointer-motion compositor 750 550)
    (cf:render-frame compositor)
    (let ((inside (cf:frame-pixel compositor 400 300))
          (outside (cf:frame-pixel compositor 400 100)))
      (ok (= #xFF000000 outside) "outside the frame the backdrop edge is still sharp")
      (ok (not (= #xFFFFFFFF inside)) "inside the frame the white side is blurred")
      (ok (not (= #xFF000000 inside)) "and so is the black side")
      (ok (< 40 (ldb (byte 8 16) inside) 220)
          "because SET-BLUR supplied the radius the decoration did not name"))))

(deftest blur-policy-gates-and-decoration-overrides-the-global-radius
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-blur :radius 8)
(set-decoration :border-width 0 :bar :never)")
    (fake-window compositor :app-id "one")
    (rattoon:apply-layout compositor)
    (let ((nodes (rattoon::frame-decoration-nodes
                  (rattoon:window-frame
                   (first (rattoon:workspace-windows (rattoon:current-workspace
                                                     compositor)))
                   compositor))))
      (ok (= 8 (scene:rect-node-blur
                (rattoon::frame-decoration-nodes-background nodes)))
          "the policy radius reaches a frame whose decoration names none"))
    (apply-rule-config compositor
                       "(set-blur :radius 8)
(add-window-rule :app-id \"sharp\" :decoration '(:blur 0))
(set-decoration :border-width 0 :bar :never)")
    (multiple-value-bind (surface) (fake-window compositor :app-id "sharp")
      (rattoon:apply-layout compositor)
      (let ((nodes (rattoon::frame-decoration-nodes
                    (rattoon:window-frame surface compositor))))
        (ok (zerop (scene:rect-node-blur
                    (rattoon::frame-decoration-nodes-background nodes)))
            "an explicit :blur 0 on a rule turns the global radius off")))
    (apply-rule-config compositor
                       "(set-blur :enabled nil :radius 8)
(set-decoration :border-width 0 :bar :never :blur 6)")
    (multiple-value-bind (surface) (fake-window compositor :app-id "off")
      (rattoon:apply-layout compositor)
      (let ((nodes (rattoon::frame-decoration-nodes
                    (rattoon:window-frame surface compositor))))
        (ok (zerop (scene:rect-node-blur
                    (rattoon::frame-decoration-nodes-background nodes)))
            ":enabled nil turns off even a decoration's explicit :blur")))
    (apply-rule-config compositor
                       "(set-animations :scratchpad '(:dim 0.5 :blur t))
(set-blur :enabled t :radius 8)")
    (ok (= 8 (rattoon::scratchpad-backdrop-blur compositor))
        "the scratchpad backdrop uses the policy radius")
    (apply-rule-config compositor
                       "(set-animations :scratchpad '(:dim 0.5 :blur t))
(set-blur :enabled nil :radius 8)")
    (ok (zerop (rattoon::scratchpad-backdrop-blur compositor))
        "and the master switch gates it too")))

(deftest client-requested-blur-follows-the-workspace-and-session-policy
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-blur :enabled t :radius 8 :client-requests t :optimized t
          :passes 2 :noise 0.05 :brightness 1.1 :contrast 0.9 :saturation 1.2)
(set-decoration :border-width 0 :bar :never :radius 0
  :background-active \"#00000000\" :background-inactive \"#00000000\")")
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFFFFFFFF))
      (scene:scene-place-node-below scene (scene:make-rect-node 400 600 #xFF000000)
                                    :x 400 :y 0))
    (multiple-value-bind (surface frame)
        (launch-a-floating-window compositor :width 200 :height 150)
      (declare (ignore frame))
      (setf (cf:compositor-surfaces compositor)
            (adjoin surface (cf:compositor-surfaces compositor)))
      (setf (srv:surface-background-effect-region surface)
            '((0 0 200 150)))
      (rattoon:apply-layout compositor)
      (flet ((matches-p (options)
               (and (= 2 (getf options :passes))
                    (< (abs (- 0.05d0 (getf options :noise))) 1d-5)
                    (< (abs (- 1.1d0 (getf options :brightness))) 1d-5)
                    (< (abs (- 0.9d0 (getf options :contrast))) 1d-5)
                    (< (abs (- 1.2d0 (getf options :saturation))) 1d-5)
                    (eq t (getf options :optimized)))))
        (let ((node (cf:surface-scene-node surface)))
          (ok (= 8 (scene:buffer-node-blur node))
              "the session radius reaches the client node")
          (ok (matches-p (scene:buffer-node-blur-options node))
              "and the renderer controls are handed to the node"))
        (let* ((frame (rattoon:window-frame surface compositor))
               (background (rattoon::frame-decoration-nodes-background
                            (rattoon:frame-decoration-nodes frame))))
          (ok (matches-p (scene:rect-node-blur-options background))
              "the frame background carries the same renderer controls")))
      (cf:render-frame compositor)
      (let ((inside (cf:frame-pixel compositor 390 300))
            (outside (cf:frame-pixel compositor 400 100)))
        (ok (= #xFF000000 outside)
            "outside the window the desktop edge is still sharp")
        (ok (not (= #xFFFFFFFF inside))
            "the white side behind the blurred region is frosted")
        (ok (not (= #xFF000000 inside))
            "and the black side bleeds into it"))
      (setf (srv:surface-background-effect-region surface) '((0 0 80 150)))
      (rattoon:apply-layout compositor)
      (cf:render-frame compositor)
      (ok (= #xFFFFFFFF (cf:frame-pixel compositor 390 300))
          "a region that stops before the edge leaves that pixel sharp")
      (setf (srv:surface-background-effect-region surface) nil)
      (rattoon:apply-layout compositor)
      (cf:render-frame compositor)
      (ok (= #xFFFFFFFF (cf:frame-pixel compositor 390 300))
          "removing the region removes the client blur"))))

(deftest a-workspace-switch-crossfades-when-animations-are-configured
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first node1) (fake-window compositor :title "one")
          (multiple-value-bind (second node2) (fake-window compositor :title "two")
            (declare (ignore first))
            (let* ((region (rattoon:focused-output compositor))
                   (one (rattoon:current-workspace compositor))
                   (two (rattoon:output-workspace region "2")))
              (rattoon:assign-client :client second
                                     :workspace two :focus nil
                                     :compositor compositor)
              (rattoon:switch-workspace one :compositor compositor)
              (apply-rule-config compositor
                                 "(set-animations :workspace-duration 0.2 :easing :linear)")
              (ok (scene:node-visible-p node1) "the first group is shown")
              (ok (not (scene:node-visible-p node2)) "the second group is hidden")
              (rattoon:switch-workspace two :compositor compositor)
              (ok (scene:node-visible-p node1)
                  "the outgoing window stays visible while the crossfade runs")
              (ok (scene:node-visible-p node2) "and the incoming one is visible")
              (ok (= 1d0 (scene:node-opacity node1)) "the outgoing starts fully opaque")
              (ok (= 0d0 (scene:node-opacity node2)) "the incoming starts transparent")
              (setf now 0.1d0)
              (rattoon::tick-animations compositor :now now)
              (ok (< (abs (- (scene:node-opacity node1) 0.5d0)) 1d-5)
                  "half way the outgoing is half faded")
              (ok (< (abs (- (scene:node-opacity node2) 0.5d0)) 1d-5)
                  "and the incoming is half shown")
              (setf now 0.3d0)
              (rattoon::tick-animations compositor :now now)
              (ok (not (scene:node-visible-p node1))
                  "when the transition ends the outgoing window is hidden")
              (ok (scene:node-visible-p node2)
                  "and the incoming one is shown")
              (ok (= 1d0 (scene:node-opacity node2))
                  "at full opacity")
              (ok (null (rattoon::compositor-transition-groups compositor))
                  "and no outgoing group is left in the transition list"))))))))

(deftest switching-back-after-moving-a-window-out-snaps-the-new-layout
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(set-gaps :width 8 :margin 8)
(set-default-layout :master :master-count 1 :master-ratio 0.6)
(set-animations :duration 0.2 :curve :linear :workspace-duration 0.2
                :workspaces '(:enabled t :duration 0.2 :style :slide :curve :linear))")
        (loop repeat 4 do (fake-window compositor :app-id "term"))
        (setf now 1d0)
        (rattoon::tick-animations compositor :now now)
        (rattoon:move-window-to-workspace "2" :compositor compositor)
        (setf now 2d0)
        (rattoon::tick-animations compositor :now now)
        (let ((left (rattoon:workspace-windows
                     (rattoon:workspace-named "1" compositor))))
          (ok (= 3 (length left))
              "the moved window left three terminals on workspace 1")
          (ok (notany (lambda (window)
                        (scene:node-visible-p (cf:surface-scene-node window)))
                      left)
              "following the moved window hides the workspace it left"))
        (rattoon:switch-workspace "1" :compositor compositor)
        (ok (notany (lambda (animation)
                      (let ((key (rattoon::animation-key animation)))
                        (and (consp key) (eq (first key) :layout-frame))))
                    (rattoon::compositor-animations compositor))
            "switching back does not start layout animations from hidden-workspace rectangles")
        (dolist (window (rattoon:workspace-windows
                         (rattoon:workspace-named "1" compositor)))
          (let* ((frame (rattoon:window-frame window compositor))
                 (origin (rattoon::frame-content-origin frame)))
            (ok (= (second (node-position window)) (second origin))
                "every returned window starts on its new layout row, not its old one")))
        ;; Finish the workspace slide and confirm the snap survives the transition finish.
        (setf now 3d0)
        (rattoon::tick-animations compositor :now now)
        (dolist (window (rattoon:workspace-windows
                         (rattoon:workspace-named "1" compositor)))
          (let* ((frame (rattoon:window-frame window compositor))
                 (origin (rattoon::frame-content-origin frame)))
            (ok (= (second (node-position window)) (second origin))
                "and keeps the new layout after the workspace transition finishes")))))))

(deftest a-switch-to-an-empty-workspace-skips-the-outgoing-transition
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (surface node) (fake-window compositor :title "one")
          (declare (ignore surface))
          (apply-rule-config compositor
                             "(set-animations :workspace-duration 0.2 :easing :linear)")
          (setf now 0.3d0)
          (rattoon::tick-animations compositor :now now)
          (ok (scene:node-visible-p node) "the first workspace shows its client")
          (rattoon:switch-workspace "2" :compositor compositor)
          (ok (not (scene:node-visible-p node))
              "moving to an empty workspace hides the outgoing one at once")
          (ok (null (find :workspace (rattoon::compositor-animations compositor)
                          :key #'rattoon::animation-key))
              "and starts no transition that could flash it over the blank workspace")
          (ok (null (rattoon::compositor-transition-groups compositor))
              "with no outgoing group left in the transition list"))))))

(deftest a-workspace-reveal-wipes-the-new-workspace-over-the-old
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first node1) (fake-window compositor :title "one")
          (multiple-value-bind (second node2) (fake-window compositor :title "two")
            (declare (ignore first second))
            (let* ((region (rattoon:focused-output compositor))
                   (one (rattoon:current-workspace compositor))
                   (two (rattoon:output-workspace region "2")))
              (rattoon:assign-client :client second :workspace two
                                     :focus nil :compositor compositor)
              (rattoon:switch-workspace one :compositor compositor)
              (apply-rule-config compositor
                                 "(set-animations :workspace-duration 0.2 :curve :linear
                                                  :workspaces '(:style :reveal))")
              (rattoon:switch-workspace two :compositor compositor)
              (ok (scene:node-visible-p node1) "the old group stays visible")
              (ok (scene:node-visible-p node2) "the new group is in the scene")
              (ok (= 1d0 (scene:node-opacity node1))
                  "not fading: the reveal is spatial")
              (ok (equal '(0 0 0 600) (scene:node-clip-rect node2))
                  "the incoming group starts fully clipped")
              (setf now 0.1d0)
              (rattoon::tick-animations compositor :now now)
              (ok (equal '(0 0 400 600) (scene:node-clip-rect node2))
                  "half way the new group is uncovered left to right")
              (ok (= 1d0 (scene:node-opacity node2))
                  "and stays fully opaque")
              (setf now 0.3d0)
              (rattoon::tick-animations compositor :now now)
              (ok (not (scene:node-visible-p node1))
                  "the transition ends by hiding the old group")
              (ok (null (scene:node-clip-rect node2))
                  "and clears the reveal clip")
              (ok (scene:node-visible-p node2)))))))))

(deftest a-client-commit-during-a-workspace-slide-keeps-the-node-on-its-path
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (surface1 node1) (fake-window compositor :title "one")
          (rattoon:switch-workspace "2" :compositor compositor)
          (multiple-value-bind (surface2 node2) (fake-window compositor :title "two")
            (rattoon:apply-layout compositor)
            (rattoon:switch-workspace "1" :compositor compositor)
            (apply-rule-config compositor
                               "(set-animations :workspace-duration 0.2 :easing :linear
                                  :workspaces '(:enabled t :style :slide))")
            (let ((old-rest (scene:node-x node1))
                  (new-rest (scene:node-x node2)))
              (rattoon:switch-workspace "2" :compositor compositor)
              (ok (member (rattoon:current-workspace compositor)
                          (rattoon::compositor-transition-groups compositor))
                  "the incoming workspace is owned by the transition too")
              (setf now 0.1d0)
              (rattoon::tick-animations compositor :now now)
              (let ((old-path (scene:node-x node1))
                    (new-path (scene:node-x node2)))
                (ok (< (abs (- old-path (- old-rest 400))) 1d-4)
                    "the outgoing node is half way out")
                (ok (< (abs (- new-path (+ new-rest 400))) 1d-4)
                    "and the incoming node is half way in")
                (cf:on-surface-commit compositor surface1)
                (ok (< (abs (- (scene:node-x node1) old-path)) 1d-4)
                    "a commit from the outgoing window does not snap it back to rest")
                (cf:on-surface-commit compositor surface2)
                (ok (< (abs (- (scene:node-x node2) new-path)) 1d-4)
                    "a commit from the incoming window does not snap it to rest either"))
              (setf now 0.3d0)
              (rattoon::tick-animations compositor :now now)
              (ok (not (scene:node-visible-p node1))
                  "the outgoing window is hidden when the slide finishes")
              (ok (scene:node-visible-p node2)
                  "and the incoming window is shown")
              (ok (null (rattoon::compositor-transition-groups compositor))
                  "with both workspaces released from the transition"))))))))

(deftest an-overview-opens-and-closes-with-animation
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (fake-window compositor :title "a window")
        (apply-rule-config compositor
                           "(set-animations :overview-duration 0.2 :easing :linear)")
        (let* ((view (rattoon:overview-show compositor))
               (scene (cf:compositor-scene compositor))
               (overlay (scene:scene-overlay scene))
               (tile (first (first (rattoon::overview-view-tile-nodes view))))
               (tile-rect (getf (first (getf (rattoon::overview-view-layout view) :tiles))
                                :rect))
               (base-y (+ (second tile-rect) rattoon::+overview-animation-offset+)))
          (ok (= 0d0 (scene:node-opacity tile))
              "the overview starts transparent")
          (ok (= base-y (scene:node-y tile))
              "and its tiles start below their place")
          (setf now 0.1d0)
          (rattoon::tick-animations compositor :now now)
          (ok (< (abs (- (scene:node-opacity tile) 0.5d0)) 1d-5)
              "half way the fade is half done")
          (ok (< (abs (- (scene:node-y tile)
                         (+ (second tile-rect)
                            (/ rattoon::+overview-animation-offset+ 2))))
                 1d0)
              "and the tile slide is half done")
          (setf now 0.3d0)
          (rattoon::tick-animations compositor :now now)
          (ok (= 1d0 (scene:node-opacity tile)) "the open animation ends opaque")
          (ok (= (second tile-rect) (scene:node-y tile))
              "at the tile's real place")
          (ok (rattoon:overview-hide compositor) "hiding starts the close animation")
          (ok (null (rattoon:compositor-overview compositor))
              "the overview is detached from input at once")
          (ok (plusp (length (scene:node-children overlay)))
              "but its pixels remain for the closing fade")
          (setf now 0.4d0)
          (rattoon::tick-animations compositor :now now)
          (ok (< (abs (- (scene:node-opacity tile) 0.5d0)) 1d-5)
              "the close fades the overlay")
          (setf now 0.6d0)
          (rattoon::tick-animations compositor :now now)
          (ok (null (scene:node-children overlay))
              "and clears the overlay when the animation finishes"))))))

(deftest animation-settings-are-configured-and-reset
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor
                       "(set-animations :workspace-duration 0.18 :overview-duration 0.16
                                        :easing :ease-out-cubic)")
    (ok (< (abs (- (rattoon:compositor-workspace-duration compositor) 0.18d0)) 1d-6))
    (ok (< (abs (- (rattoon:compositor-overview-duration compositor) 0.16d0)) 1d-6))
    (ok (eq :ease-out-cubic (rattoon:compositor-animation-easing compositor)))
    (ok (signals (rattoon:set-animations :easing :not-a-curve))
        "an unknown easing is refused rather than silently ignored")
    (rattoon::begin-configuration compositor)
    (ok (zerop (rattoon:compositor-workspace-duration compositor)))
    (ok (zerop (rattoon:compositor-overview-duration compositor)))
    (ok (eq :ease-out-cubic (rattoon:compositor-animation-easing compositor))
        "a reload puts animation settings back to instant")))

;;; ---------------------------------------------------------------------------
;;; The lock client
;;; ---------------------------------------------------------------------------

(defclass fake-lock-process ()
  ((alive :initarg :alive :initform t :accessor fake-lock-alive)
   (code :initarg :code :initform 0 :accessor fake-lock-code))
  (:documentation
   "A started lock client that never forked, so a test can say when it died.

The supervisor asks two questions of a child, and this answers them without an image
in the process table."))

(defmethod rattoon:lock-client-alive-p ((process fake-lock-process))
  (fake-lock-alive process))

(defmethod rattoon:lock-client-exit-code ((process fake-lock-process))
  (fake-lock-code process))

(deftest the-lock-client-gets-this-sessions-environment
  (with-rattoon (compositor)
    (let* ((display (cf:compositor-display compositor))
           (environment (rattoon:lock-client-environment compositor))
           (socket (srv:display-socket-path display)))
      (ok (member (format nil "WAYLAND_DISPLAY=~A" (srv:display-name display))
                  environment :test #'string=)
          "the client is pointed at this compositor's socket")
      (ok (find-if (lambda (word)
                     (and (uiop:string-prefix-p "XDG_RUNTIME_DIR=" word)
                          (search (string-right-trim
                                   "/" (namestring
                                        (uiop:pathname-directory-pathname socket)))
                                  word)))
                   environment)
          "and at the directory that socket lives in"))))

(deftest a-lock-request-starts-the-command-once
  (with-rattoon (compositor)
    (let ((launched '()))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock" "-f")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (compositor command)
              (declare (ignore compositor))
              (push command launched)
              (make-instance 'fake-lock-process)))
      (ok (cf:lock-session compositor) "the first request starts a client")
      (ok (equal '(("swaylock" "-f")) launched) "with the configured words")
      (ok (null (cf:lock-session compositor))
          "a second request while it is starting does nothing")
      (ok (= 1 (length launched)) "and no second client is started"))))

(deftest a-lock-request-with-no-command-does-nothing
  (with-rattoon (compositor)
    (let ((called nil))
      (setf (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              (setf called t)))
      (ok (null (cf:lock-session compositor))
          "a session with no lock command stays unlocked")
      (ok (not called) "and starts nothing"))))

(deftest a-lock-client-that-cannot-start-is-forgotten
  (with-rattoon (compositor)
    (setf (rattoon:compositor-lock-command compositor) '("no-such-lock-client")
          (rattoon:compositor-lock-launcher compositor)
          (lambda (&rest arguments)
            (declare (ignore arguments))
            (error "no such program")))
    (ok (null (cf:lock-session compositor)) "a program that will not start is refused")
    (ok (null (rattoon:compositor-lock-process compositor))
        "and nothing is left running")))

(deftest a-lock-client-that-died-is-noticed-once
  (with-rattoon (compositor)
    (let ((process (make-instance 'fake-lock-process :alive nil :code 3)))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              process))
      (cf:lock-session compositor)
      (ok (eq process (rattoon:compositor-lock-process compositor)))
      (ok (rattoon:supervise-lock-client compositor) "the exit is noticed")
      (ok (null (rattoon:compositor-lock-process compositor)) "and the slot is freed")
      (ok (not (rattoon:supervise-lock-client compositor))
          "a second cycle has nothing left to notice")
      (ok (not (cf:compositor-locked-p compositor))
          "an attempt that never locked leaves the session unlocked"))))

(deftest a-lock-client-that-died-while-locked-keeps-the-session-locked
  (with-rattoon (compositor)
    (let ((process (make-instance 'fake-lock-process :alive nil :code 1)))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              process))
      (cf:lock-session compositor)
      ;; The lock protocol is tested elsewhere; this is the supervisor's reading of it.
      (setf (cf:compositor-locked-p compositor) t)
      (ok (rattoon:supervise-lock-client compositor) "the exit is noticed")
      (ok (cf:compositor-locked-p compositor)
          "and the session stays locked, which is the protocol's safe default"))))

(deftest a-locked-session-starts-nothing
  (with-rattoon (compositor)
    (let ((launched nil))
      (setf (cf:compositor-locked-p compositor) t
            (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              (setf launched t)))
      (ok (null (cf:lock-session compositor)) "a locked session is not locked again")
      (ok (not launched)))))

;;; ---------------------------------------------------------------------------
;;; The session manager's signals
;;;
;;; cf.compositor gets the signal off the bus and calls a hook; what this compositor
;;; does with it is here.  Sleep and Lock both go through LOCK-NOW, so they are the idle
;;; timeout's own path and are supervised the same way.

(deftest going-to-sleep-locks-the-session-and-waking-does-not
  (with-rattoon (compositor)
    (let ((launched '()))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (compositor command)
              (declare (ignore compositor))
              (push command launched)
              (make-instance 'fake-lock-process)))
      (cf:prepare-for-sleep compositor t)
      (ok (equal '(("swaylock")) launched)
          "the sleep signal starts the lock client before the machine goes down")
      (cf:prepare-for-sleep compositor nil)
      (ok (equal '(("swaylock")) launched)
          "and waking starts nothing more"))))

(deftest a-sleep-is-only-held-when-a-lock-is-coming
  (with-rattoon (compositor)
    (ok (null (cf:prepare-for-sleep compositor t))
        "a session with no lock command cannot become ready, so nothing waits")
    (let ((process (make-instance 'fake-lock-process)))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              process))
      (ok (cf:prepare-for-sleep compositor t)
          "a client that starts will present a frame, so the sleep waits for it")
      (ok (cf:prepare-for-sleep compositor t)
          "and a client that is already starting is waited for too")
      (setf (cf:compositor-locked-p compositor) t)
      (ok (null (cf:prepare-for-sleep compositor t))
          "a session that is already locked needs no frame"))))

(deftest a-locked-frame-releases-a-waiting-sleep
  (with-rattoon (compositor)
    (multiple-value-bind (held held-other) (ffi:make-socket-pair)
      (unwind-protect
           (let ((monitor (make-instance 'cf:logind-monitor
                                         :connection nil :compositor compositor)))
             (setf (cf:logind-monitor-inhibit-fd monitor) held
                   (cf:logind-monitor-sleep-held-until monitor)
                   (+ (ffi:monotonic-seconds) 10)
                   (rattoon:compositor-logind-monitor compositor) monitor)
             (ok (rattoon:release-sleep-hold compositor) "a waiting sleep is released")
             (ok (not (ffi:fd-open-p held)) "with its descriptor closed"))
        (ignore-errors (ffi:close-fd held-other))))))

(deftest a-lock-taken-for-its-own-sake-leaves-the-hold-alone
  (with-rattoon (compositor)
    (multiple-value-bind (held held-other) (ffi:make-socket-pair)
      (unwind-protect
           (let ((monitor (make-instance 'cf:logind-monitor
                                         :connection nil :compositor compositor)))
             (setf (cf:logind-monitor-inhibit-fd monitor) held
                   (rattoon:compositor-logind-monitor compositor) monitor)
             (ok (null (rattoon:release-sleep-hold compositor))
                 "a lock taken because the session was left alone releases nothing")
             (ok (ffi:fd-open-p held)
                 "and the descriptor stays for the next sleep"))
        (ignore-errors (ffi:close-fd held))
        (ignore-errors (ffi:close-fd held-other))))))

(deftest a-logind-lock-request-uses-the-idle-lock-path
  (with-rattoon (compositor)
    (let ((launched 0))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              (incf launched)
              (make-instance 'fake-lock-process)))
      (cf:logind-session-lock-requested compositor)
      (ok (= 1 launched) "Session.Lock starts the same client the timeout would")
      (ok (cf:compositor-idle-lock-requested-p compositor)
          "and sets the idle attempt flag, so the timeout does not ask again"))))

(deftest a-logind-unlock-request-does-not-go-behind-the-client
  (with-rattoon (compositor)
    (let ((process (make-instance 'fake-lock-process)))
      (setf (rattoon:compositor-lock-command compositor) '("swaylock")
            (rattoon:compositor-lock-launcher compositor)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              process))
      (cf:lock-session compositor)
      (ok (null (cf:logind-session-unlock-requested compositor))
          "the signal is noted and nothing is returned")
      (ok (eq process (rattoon:compositor-lock-process compositor))
          "the running client is left holding the session; the release is its own"))))

(deftest a-session-without-a-logind-monitor-still-runs
  (with-rattoon (compositor)
    (ok (null (rattoon:compositor-logind-monitor compositor))
        "START does not open the system bus; the program does")
    (ok (eq compositor (rattoon:poll-logind-monitor compositor))
        "a cycle with no monitor is a cycle with nothing to read")
    (ok (eq compositor (rattoon:stop-logind-monitor compositor))
        "and stopping a monitor that was never opened is harmless")))

;;; ---------------------------------------------------------------------------
;;; Layer rules and the usable area
;;;
;;; A layer surface's exclusive zone is what a bar reserves, and the region tree's root
;;; is the area the layout works in; these tests check the join between the two.  A
;;; fake layer surface is enough, because the zone is protocol state and nothing here
;;; configures a client.

(defvar *fake-layer-id* 9000)

(defun add-fake-layer-surface (compositor &key (namespace "waybar") (layer :top)
                                             (zone 30) (anchor 13)
                                             (width 0) (height 30))
  "A mapped layer surface on COMPOSITOR with committed state; returns it.

NAMESPACE, LAYER, ZONE, ANCHOR, WIDTH and HEIGHT are the protocol state a client
would have committed."
  (let* ((display (cf:compositor-display compositor))
         (client (make-instance 'srv:client :id 90 :display display :fd -1))
         (surface (make-instance 'cf:cf-surface
                                 :client client :id (incf *fake-layer-id*)
                                 :interface nil :version 1))
         (layer-surface (make-instance 'srv:zwlr-layer-surface-v1
                                       :client client :id (incf *fake-layer-id*)
                                       :interface (resolve-interface
                                                   "zwlr_layer_surface_v1")
                                       :version 4))
         (state (srv:make-layer-surface-state)))
    (setf (srv:layer-surface-state-layer state) layer
          (srv:layer-surface-state-width state) width
          (srv:layer-surface-state-height state) height
          (srv:layer-surface-state-anchor state) anchor
          (srv:layer-surface-state-exclusive-zone state) zone
          (srv:layer-surface-state-margin-top state) 0
          (srv:layer-surface-state-margin-right state) 0
          (srv:layer-surface-state-margin-bottom state) 0
          (srv:layer-surface-state-margin-left state) 0)
    (setf (srv:zwlr-layer-surface-v1-state layer-surface) state
          (srv:zwlr-layer-surface-v1-pending layer-surface) state
          (srv:zwlr-layer-surface-v1-namespace layer-surface) namespace
          (srv:zwlr-layer-surface-v1-surface layer-surface) surface
          (srv:surface-shell-surface surface) layer-surface
          (srv:surface-owner surface)
          (make-instance 'cf:cf-compositor
                         :client client :id (incf *fake-layer-id*)
                         :interface nil :version 1 :core compositor)
          (srv:surface-committed-p surface) t
          (srv:surface-mapped-p surface) t
          (srv:zwlr-layer-surface-v1-mapped-p layer-surface) t)
    (setf (cf:compositor-surfaces compositor)
          (append (cf:compositor-surfaces compositor) (list surface)))
    (setf (cf:surface-scene-node surface)
          (scene:scene-add-node (cf:compositor-scene compositor)
                                (scene:make-buffer-node surface)))
    layer-surface))

(deftest a-layer-rule-decides-the-layer-a-surface-is-drawn-in
  (with-rattoon (compositor)
    (let ((layer-surface (add-fake-layer-surface compositor :namespace "waybar"
                                                           :layer :bottom)))
      (ok (eq :bottom (cf:effective-layer compositor layer-surface))
          "with no rule the client's own layer is used")
      (setf (rattoon:compositor-layer-rules compositor)
            '((:namespace "waybar" :layer :top)))
      (ok (eq :top (cf:effective-layer compositor layer-surface))
          "a rule puts the bar in the top layer")
      (ok (eq :background (cf:effective-layer compositor
                                               (add-fake-layer-surface
                                                compositor :namespace "swaybg"
                                                           :layer :background)))
          "and a namespace the rule does not name keeps its own"))))

(deftest a-bar-reserves-space-from-the-layout
  (with-rattoon (compositor :width 800 :height 600)
    (add-fake-layer-surface compositor :zone 30)
    (ok (rattoon:sync-usable-area compositor) "the area changed")
    (let ((output (rattoon:focused-output compositor)))
      (ok (equal '(0 30 800 570) (rattoon:output-layout-area output))
          "the output's layout area is what the bar leaves")
      (ok (not (rattoon:sync-usable-area compositor))
          "and an unchanged area costs no second layout"))))

;;; ---------------------------------------------------------------------------
;;; Maximize and minimize
;;;
;;; Maximize is a frame's state: the group's area, everything else hidden behind it,
;;; and a recomputed layout on the way back.  Minimize takes a client out of the
;;; arrangement and keeps it, so the way back matters as much as the hiding.

(deftest maximizing-a-frame-fills-the-workspace-area
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (multiple-value-bind (second-surface node toplevel) (fake-window compositor)
        (declare (ignore node))
        (let* ((workspace (rattoon:current-workspace compositor))
               (region (rattoon:focused-output compositor))
               (frame (rattoon:workspace-frame-of workspace second-surface)))
          (ok (rattoon:toggle-maximized-window compositor)
              "the focused frame is maximized")
          (ok (rattoon:frame-maximized-p frame))
          (ok (equal (list (layout-x region) (layout-y region))
                     (node-position second-surface))
              "the maximized window sits at the group's origin")
          (ok (equal (list second-surface)
                     (rattoon:workspace-visible-clients workspace))
              "and is the only window the layout shows")
          (ok (not (scene:node-visible-p (cf:surface-scene-node first-surface)))
              "while the other frame's window is hidden")
          (destructuring-bind (width height states) (first (configure-shapes toplevel))
            (ok (= (layout-width region) width)
                "the client is asked for the group's width")
            (ok (= (layout-height region) height)
                "and its height")
            (ok (member xdg:+xdg-toplevel-state-maximized+ states)
                "and told it is maximized"))
          (ok (rattoon:toggle-maximized-window compositor) "and restored")
          (ok (not (rattoon:frame-maximized-p frame)))
          (ok (scene:node-visible-p (cf:surface-scene-node first-surface))
              "the other frame is back on screen")
          (ok (equal (list first-surface second-surface)
                     (rattoon:workspace-visible-clients workspace))
              "both tabs are shown again")
          (ok (not (member xdg:+xdg-toplevel-state-maximized+
                           (third (first (configure-shapes toplevel)))))
              "and the client is told the state has gone"))))))

(deftest maximizing-a-frame-keeps-the-layouts-margin
  ;; A maximized frame is the group's area, and the group's area is the region inside the
  ;; margin the layout keeps between the outer frames and the edge.  Maximum that ignored
  ;; the margin glued the window to the screen while every other arrangement left a gap,
  ;; which is one arrangement contradicting the other (D227).
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-gaps :width 8 :margin 12)")
    (multiple-value-bind (surface node toplevel)
        (fake-window compositor :width 100 :height 100)
      (declare (ignore node))
      (let ((region (rattoon:focused-output compositor))
            (frame (rattoon:workspace-frame-of (rattoon:current-workspace compositor)
                                               surface)))
        (ok (rattoon:toggle-maximized-window compositor) "the focused frame maximizes")
        (ok (rattoon:frame-maximized-p frame))
        (ok (equal (list (+ 12 (layout-x region))
                         (+ 12 (layout-y region)))
                   (node-position surface))
            (format nil "the maximized window is a margin in from the edge, got ~S"
                    (node-position surface)))
        (destructuring-bind (width height states) (first (configure-shapes toplevel))
          (ok (= (- (layout-width region) 24) width)
              (format nil "and is asked for the width the margin leaves, got ~D" width))
          (ok (= (- (layout-height region) 24) height)
              (format nil "and its height, got ~D" height))
          (ok (member xdg:+xdg-toplevel-state-maximized+ states)
              "while still being told it is maximized"))
        (ok (rattoon:toggle-maximized-window compositor) "and restored")
        (ok (equal '(12 12) (node-position surface))
            "the frame is back where the layout puts it")))))

(deftest a-client-s-maximize-request-goes-through-the-layout
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (let ((frame (rattoon:workspace-frame-of (rattoon:current-workspace compositor)
                                               surface)))
        (xdg:xdg-toplevel.set-maximized toplevel)
        (ok (rattoon:frame-maximized-p frame) "set_maximized maximizes the frame")
        (destructuring-bind (width height states) (first (configure-shapes toplevel))
          (declare (ignore height))
          (ok (= 1000 width) "the configure carries the group's width")
          (ok (member xdg:+xdg-toplevel-state-maximized+ states)))
        (xdg:xdg-toplevel.unset-maximized toplevel)
        (ok (not (rattoon:frame-maximized-p frame))
            "unset_maximized restores it")
        (ok (not (member xdg:+xdg-toplevel-state-maximized+
                         (third (first (configure-shapes toplevel)))))
            "and the newest configure has dropped the state")))))

(deftest a-taskbar-s-maximize-request-is-the-same-layout
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (let ((frame (rattoon:workspace-frame-of (rattoon:current-workspace compositor)
                                               surface)))
        (srv:foreign-toplevel-maximize-requested toplevel t)
        (ok (rattoon:frame-maximized-p frame)
            "a handle's set_maximized maximizes the same frame")
        (srv:foreign-toplevel-maximize-requested toplevel nil)
        (ok (not (rattoon:frame-maximized-p frame)) "and unset restores it")))))

(deftest minimizing-takes-a-window-out-of-the-layout-and-back
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (multiple-value-bind (second-surface node toplevel) (fake-window compositor)
        (declare (ignore node))
        (let ((workspace (rattoon:current-workspace compositor)))
          (ok (eq second-surface (rattoon:minimize-focused-window compositor))
              "the focused window is minimized")
          (ok (not (member second-surface (rattoon:workspace-windows workspace)))
              "it leaves the arrangement")
          (ok (eq second-surface (first (rattoon:workspace-minimized workspace)))
              "and is remembered in the group's minimized list")
          (ok (not (scene:node-visible-p (cf:surface-scene-node second-surface)))
              "its pixels are hidden")
          (ok (srv:xdg-toplevel-minimized-p toplevel)
              "and a taskbar is told it is minimized")
          (ok (eq first-surface (rattoon:workspace-focused workspace))
              "the keyboard goes to the window that took its place")
          (ok (equal (list first-surface)
                     (rattoon:workspace-visible-clients workspace))
              "which is now the only tiled window")
          (ok (equal '(0 0) (node-position first-surface))
              "so it takes the whole group again")
          (ok (eq second-surface (rattoon:unminimize-window :compositor compositor))
              "the way back brings it into a frame")
          (ok (member second-surface (rattoon:workspace-windows workspace)))
          (ok (scene:node-visible-p (cf:surface-scene-node second-surface)))
          (ok (not (srv:xdg-toplevel-minimized-p toplevel))
              "and the taskbar state is cleared")
          (ok (eq second-surface (rattoon:workspace-focused workspace))
              "the restored window takes the keyboard"))))))

(deftest unminimize-search-finds-a-minimized-window-in-another-workspace
  (with-rattoon (compositor :workspace-count 2)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (let ((one (rattoon:current-workspace compositor))
            (two (rattoon:switch-workspace "2" :compositor compositor)))
        (declare (ignore two))
        (ok (eq surface (rattoon:minimize-window surface compositor))
            "a window of group 1 is minimized while group 2 is shown")
        (ok (eq one (rattoon:workspace-holding surface compositor))
            "the lookup still finds the group holding it minimized")
        (ok (null (rattoon:window-frame surface compositor))
            "and no frame holds it")
        (ok (null (rattoon:window-context surface compositor))
            "so window-context refuses it")
        (ok (eq surface (rattoon:unminimize-window :compositor compositor))
            "unminimize searches the other groups for one")
        (ok (eq one (rattoon:current-workspace compositor))
            "the group holding it is shown")
        (ok (member surface (rattoon:workspace-windows one))
            "and the window is back in a frame of it")))))

(deftest activating-a-minimized-window-brings-it-back
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (declare (ignore first-surface))
      (multiple-value-bind (second-surface node) (fake-window compositor)
        (declare (ignore node))
        (let ((workspace (rattoon:current-workspace compositor)))
          (rattoon:minimize-focused-window compositor)
          (ok (cf:show-and-focus-surface compositor second-surface)
              "an activation of a minimized window answers true")
          (ok (member second-surface (rattoon:workspace-windows workspace))
              "and puts it back into the layout")
          (ok (null (rattoon:workspace-minimized workspace))
              "with nothing left in the minimized list")
          (ok (eq second-surface (rattoon:workspace-focused workspace))
              "and the keyboard on it"))))))

(deftest a-taskbar-can-hide-and-bring-back-a-window
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (let ((workspace (rattoon:current-workspace compositor)))
        (srv:foreign-toplevel-minimize-requested toplevel t)
        (ok (not (member surface (rattoon:workspace-windows workspace))))
        (ok (member surface (rattoon:workspace-minimized workspace)))
        (srv:foreign-toplevel-minimize-requested toplevel nil)
        (ok (member surface (rattoon:workspace-windows workspace))
            "a bar that can hide a window can bring it back")
        (ok (null (rattoon:workspace-minimized workspace)))))))

(deftest super-m-maximizes-the-focused-frame
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (cf:handle-key compositor "m" :pressed)
          "Super+m belongs to the compositor")
      (cf:handle-key compositor "m" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (rattoon:frame-maximized-p
           (rattoon:workspace-frame-of (rattoon:current-workspace compositor)
                                       surface))
          "and it maximizes the focused frame"))))

(deftest a-click-moves-the-focus-model-with-the-keyboard
  ;; The bug this covers: a press focuses the window through the framework's
  ;; click-to-focus, which is not a command, and the group's focused client stayed on
  ;; the window the person had just left.  Super+m then maximized the other window.
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (multiple-value-bind (second-surface) (fake-window compositor)
        (let ((workspace (rattoon:current-workspace compositor))
              (seat (cf:compositor-seat compositor)))
          (ok (eq second-surface (rattoon:workspace-focused workspace))
              "the last-mapped window is the focused one")
          (cf:inject-pointer-motion compositor 50 50)
          (cf:inject-pointer-button compositor :left :pressed)
          (cf:inject-pointer-button compositor :left :released)
          (ok (eq first-surface (srv:seat-keyboard-focus seat))
              "a press gives the clicked window the keyboard")
          (ok (eq first-surface (rattoon:workspace-focused workspace))
              "and the group's focused client follows it")
          (ok (rattoon:toggle-maximized-window compositor)
              "maximizing the focused window answers with a frame")
          (ok (rattoon:frame-maximized-p
               (rattoon:workspace-frame-of workspace first-surface))
              "the clicked window's frame is the one that maximizes")
          (ok (not (rattoon:frame-maximized-p
                    (rattoon:workspace-frame-of workspace second-surface)))
              "and the window it replaced is left alone"))))))

(deftest following-the-mouse-moves-the-focus-model-with-the-keyboard
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (first-surface) (fake-window compositor)
      (multiple-value-bind (second-surface) (fake-window compositor)
        (let ((workspace (rattoon:current-workspace compositor)))
          (ok (eq second-surface (rattoon:workspace-focused workspace))
              "the last-mapped window is the focused one")
          (rattoon:set-focus-follows-mouse compositor t)
          (cf:inject-pointer-motion compositor 50 50)
          (ok (eq first-surface
                  (srv:seat-keyboard-focus (cf:compositor-seat compositor)))
              "resting the pointer over a window gives it the keyboard")
          (ok (eq first-surface (rattoon:workspace-focused workspace))
              "and the group's focused client follows it"))))))

(deftest activating-a-window-shows-its-workspace-and-focuses-it
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (window node) (fake-window compositor)
      (declare (ignore node))
      (let* ((first (rattoon:current-workspace compositor))
             (second (rattoon:workspace-named "2")))
        (rattoon:assign-client :client window
                               :workspace second :compositor compositor)
        (rattoon:switch-workspace "1" :compositor compositor)
        (ok (eq first (rattoon:current-workspace compositor))
            "group one is the one on screen")
        (ok (cf:show-and-focus-surface compositor window)
            "an activation of a window in group two is answered")
        (ok (eq second (rattoon:current-workspace compositor))
            "and the group it belongs to is shown")
        (ok (eq window (rattoon:workspace-focused second))
            "with the window as its focused client")
        (ok (eq window (srv:seat-keyboard-focus (cf:compositor-seat compositor)))
            "and the keyboard on it")))))

(deftest a-click-on-another-screen-makes-it-the-focused-one
  (with-rattoon (compositor :width 400 :height 300)
    (let ((second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                     :x 0 :y 0 :width 320 :height 240
                                     :workspace-count 2)))
      (rattoon:relayout-outputs compositor)
      (let* ((first (first (rattoon:compositor-outputs compositor)))
             (region second))
        (multiple-value-bind (window node) (fake-window compositor)
          (declare (ignore node))
          (rattoon:assign-client :client window :workspace (rattoon:output-workspace region "1")
                                 :compositor compositor)
          (setf (rattoon:focused-output compositor) first)
          (cf:inject-pointer-motion compositor 450 50)
          (ok (eq window (nth-value 0 (cf:surface-under-cursor compositor)))
              "the pointer is over the window on the second screen")
          (cf:inject-pointer-button compositor :left :pressed)
          (cf:inject-pointer-button compositor :left :released)
          (ok (eq window (srv:seat-keyboard-focus (cf:compositor-seat compositor)))
              "the press gives that window the keyboard")
          (ok (eq second (rattoon:focused-output compositor))
              "and the screen it is on becomes the focused one")
          (ok (rattoon:toggle-maximized-window compositor)
              "maximizing the focused window answers with a frame")
          (ok (rattoon:frame-maximized-p
               (rattoon:workspace-frame-of (rattoon:output-selection region)
                                           window))
              "which is that window's frame"))))))

;;; ---------------------------------------------------------------------------
;;; Focus changes
;;;
;;; A Focus change brings the Group's focused Window, the focused Output, the seat's
;;; Keyboard focus, the Layout and the Decoration into agreement (D226, D247).

(deftest a-requested-focus-change-moves-the-model-seat-and-screen
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (multiple-value-bind (group first-frame second-frame)
        (two-scrolling-columns compositor :default-extent 2/3)
      (let ((first (rattoon:frame-shown-client first-frame))
            (second (rattoon:frame-shown-client second-frame))
            (seat (cf:compositor-seat compositor)))
        (ok (eq first (rattoon:focus-change group first compositor))
            "requested focus returns the focused Window")
        (ok (eq first (rattoon:workspace-focused group))
            "the Group's focused Window follows")
        (ok (eq first (srv:seat-keyboard-focus seat))
            "the seat's Keyboard focus follows")
        (ok (eq (rattoon:workspace-output (rattoon:current-workspace compositor))
                (rattoon:focused-output compositor))
            "and its Output becomes the focused Output")
        (multiple-value-bind (first-x)
            (rattoon::frame-content-rect
             (rattoon:frame-decoration first-frame) 0 0 600 600)
          (multiple-value-bind (second-x)
              (rattoon::frame-content-rect
               (rattoon:frame-decoration second-frame) 600 0 300 600)
            (ok (and (= first-x (first (node-position first)))
                     (= second-x (first (node-position second))))
                "the Layout runs after the focus moves")))
        (cf:inject-pointer-motion compositor 899 599)
        (cf:render-frame compositor)
        (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
            "the focused Frame wears the active Decoration")
        (ok (= #xFF0000FF (cf:frame-pixel compositor 600 0))
            "and the Frame it left wears the inactive one")))))

(deftest a-requested-focus-change-with-nil-clears-an-empty-workspace
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (multiple-value-bind (window) (fake-window compositor)
      (let* ((region (rattoon:focused-output compositor))
             (two (rattoon:output-workspace region "2"))
             (seat (cf:compositor-seat compositor)))
        ;; Split the empty group so its frames are visible slots, not its lone
        ;; placeholder (D310); the inactive border proves the chrome was redrawn.
        (rattoon:workspace-split-frame two :direction :row)
        (rattoon:switch-workspace "2" :compositor compositor)
        (cf:focus-surface compositor window)
        (let* ((frame (first (rattoon:container-frames
                              (rattoon:workspace-frames two)))))
          (setf (rattoon:frame-decoration-nodes frame) nil)
          (ok (null (rattoon:focus-change two nil compositor))
              "requested focus with NIL returns NIL")
          (ok (null (srv:seat-keyboard-focus seat))
              "the Keyboard focus is cleared")
          (ok (eq (rattoon:workspace-output two)
                  (rattoon:focused-output compositor))
              "the Workspace's Output stays the focused Output")
          (ok (null (rattoon:workspace-focused two))
              "and an empty Group has no focused Window")
          (ok (not (null (rattoon:frame-decoration-nodes frame)))
              "its empty Frame's Decoration is resolved")
          (cf:inject-pointer-motion compositor 799 599)
          (cf:render-frame compositor)
          (ok (= #xFF0000FF (cf:frame-pixel compositor 0 0))
              "and drawn inactive"))))))

(deftest a-reconciled-focus-follows-the-seat-s-window
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 4 :bar :never
  :border-active \"#ff0000\" :border-inactive \"#0000ff\")")
    (multiple-value-bind (first) (fake-window compositor)
      (multiple-value-bind (second) (fake-window compositor)
        (let ((workspace (rattoon:current-workspace compositor))
              (seat (cf:compositor-seat compositor)))
          (rattoon:apply-layout compositor)
          (ok (eq second (rattoon:workspace-focused workspace))
              "the last-mapped Window starts focused")
          (cf:focus-surface compositor first)
          (ok (eq first (rattoon:reconcile-focus compositor))
              "reconcile returns the Window the seat holds")
          (ok (eq first (rattoon:workspace-focused workspace))
              "the Group's focused Window follows the seat")
          (ok (eq first (srv:seat-keyboard-focus seat))
              "the seat keeps its Keyboard focus")
          (ok (eq (rattoon:workspace-output (rattoon:current-workspace compositor))
                  (rattoon:focused-output compositor))
              "and its Output becomes the focused Output")
          (cf:inject-pointer-motion compositor 950 550)
          (cf:render-frame compositor)
          (ok (= #xFFFF0000 (cf:frame-pixel compositor 0 0))
              "the reconciled Frame wears the active Decoration")
          (ok (= #xFF0000FF (cf:frame-pixel compositor 550 0))
              "and the Frame it left wears the inactive one"))))))

(deftest a-reconciled-focus-leaves-the-model-alone-for-a-non-window
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (window) (fake-window compositor)
      (let* ((workspace (rattoon:current-workspace compositor))
             (seat (cf:compositor-seat compositor))
             (output (rattoon:focused-output compositor))
             (focus-stack (cf:compositor-focus-stack compositor))
             (frame (rattoon:workspace-frame-of workspace window))
             (bare (make-instance 'cf:cf-surface :client nil :id 31
                                                   :interface nil :version 1)))
        (setf (srv:surface-current-buffer bare)
              (make-instance 'srv:shm-buffer :pool nil :offset 0 :width 8 :height 8
                                             :stride 32 :format 0)
              (srv:surface-mapped-p bare) t)
        (cf:focus-surface compositor bare)
        (setf (rattoon:frame-decoration-nodes frame) nil)
        (ok (null (rattoon:reconcile-focus compositor))
            "reconcile returns NIL for a non-Window Surface")
        (ok (eq window (rattoon:workspace-focused workspace))
            "the Group keeps its focused Window")
        (ok (eq output (rattoon:focused-output compositor))
            "and the focused Output is unchanged")
        (ok (eq bare (srv:seat-keyboard-focus seat))
            "while the seat still holds the non-Window Keyboard focus")
        (ok (equal focus-stack (cf:compositor-focus-stack compositor))
            "the focus stack is unchanged")
        (ok (not (null (rattoon:frame-decoration-nodes frame)))
            "and the Decoration is resolved")))))

;;; ---------------------------------------------------------------------------
;;; Closing, killing and the scratchpad
;;;
;;; A close is a request a client may refuse, so the test checks the request; a kill
;;; ends the connection, which is the only thing a client cannot ignore.  The
;;; scratchpad keeps a window out of every arrangement and puts it back over one.

(deftest closing-a-window-asks-its-client
  (with-rattoon (compositor)
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (ok (eq surface (rattoon:close-window :compositor compositor))
          "the focused window is the one asked to close")
      (ok (recording-toplevel-closed toplevel)
          "and its client receives xdg_toplevel.close")
      (ok (eq surface (rattoon:close-window :compositor compositor))
          "asking a second time is harmless")
      (setf (rattoon:workspace-focused (rattoon:current-workspace compositor)) nil)
      (ok (null (rattoon:close-window :compositor compositor))
          "with nothing focused there is nothing to close"))))

(deftest killing-a-window-ends-its-client
  (with-rattoon (compositor)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (let ((client (srv:resource-client surface)))
        (ok (eq surface (rattoon:kill-window :compositor compositor))
            "the focused window's client is the one killed")
        (ok (srv:client-closed-p client)
            "and its connection is over, which no client can ignore")))))

(deftest the-scratchpad-hides-a-window-and-shows-it-over-the-workspace
  (with-rattoon (compositor :width 1000 :height 600)
    (multiple-value-bind (surface node) (fake-window compositor :width 300 :height 200)
      (declare (ignore node))
      (let* ((workspace (rattoon:current-workspace compositor))
             (region (rattoon:focused-output compositor)))
        (ok (eq surface (rattoon:move-window-to-scratchpad compositor))
            "the focused window moves to the scratchpad")
        (ok (member surface (rattoon:scratchpad-windows
                             (rattoon:scratchpad-named nil compositor))))
        (ok (not (member surface (rattoon:workspace-windows workspace)))
            "and leaves the arrangement")
        (ok (not (scene:node-visible-p (cf:surface-scene-node surface))))
        (ok (eq surface (rattoon:scratchpad-toggle compositor))
            "the toggle shows it")
        (ok (member surface (rattoon:workspace-windows workspace)))
        (let ((frame (rattoon:workspace-frame-of workspace surface)))
          (ok (member frame (rattoon:workspace-floating-frames workspace))
              "as a floating frame, outside the tiling")
          (ok (equal (list (floor (- (layout-width region) 300) 2)
                           (floor (- (layout-height region) 200) 2)
                           300 200)
                     (rattoon:frame-rect frame))
              "centred in the region at the size the client chose"))
        (ok (scene:node-visible-p (cf:surface-scene-node surface)))
        (ok (null (rattoon:scratchpad-toggle compositor))
            "the toggle hides it again")
        (ok (not (member surface (rattoon:workspace-windows workspace))))
        (ok (not (scene:node-visible-p (cf:surface-scene-node surface))))
        (ok (member surface (rattoon:scratchpad-windows
                             (rattoon:scratchpad-named nil compositor)))
            "and it waits on the scratchpad for the next show")))))

(deftest the-scratchpad-shows-over-whichever-workspace-is-selected
  (with-rattoon (compositor :workspace-count 3)
    (multiple-value-bind (surface node) (fake-window compositor)
      (declare (ignore node))
      (let ((first (rattoon:current-workspace compositor)))
        (rattoon:move-window-to-scratchpad compositor)
        (let ((second (rattoon:switch-workspace "2" :compositor compositor)))
          (ok (eq surface (rattoon:scratchpad-toggle compositor))
              "the scratchpad shows on the group that is selected")
          (ok (member surface (rattoon:workspace-windows second)))
          (ok (not (member surface (rattoon:workspace-windows first)))
              "and not on the group it was moved from")
          (ok (null (rattoon:scratchpad-toggle compositor))
              "the toggle hides it")
          (rattoon:switch-workspace "1" :compositor compositor)
          (ok (eq surface (rattoon:scratchpad-toggle compositor))
              "and it comes back on whichever group is showing now")
          (ok (member surface (rattoon:workspace-windows first))))))))

(deftest named-scratchpads-keep-their-own-windows-and-toggles
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(define-scratchpad \"music\")
                        (define-scratchpad \"notes\")")
    (multiple-value-bind (first-window) (fake-window compositor :title "player")
      (rattoon:move-window-to-scratchpad "music" :compositor compositor)
      (multiple-value-bind (second-window) (fake-window compositor :title "editor")
        (rattoon:move-window-to-scratchpad "notes" :compositor compositor)
        (let ((music (rattoon:scratchpad-named "music" compositor))
              (notes (rattoon:scratchpad-named "notes" compositor))
              (default (rattoon:scratchpad-named nil compositor)))
          (ok (equal (list first-window) (rattoon:scratchpad-windows music))
              "the music pad holds its own window")
          (ok (equal (list second-window) (rattoon:scratchpad-windows notes))
              "the notes pad holds its own window")
          (ok (null (rattoon:scratchpad-windows default))
              "the implicit default pad is separate")
          (ok (not (member first-window (rattoon:workspace-windows
                                         (rattoon:current-workspace compositor))))
              "a stored window leaves the arrangement")
          (ok (eq first-window (rattoon:scratchpad-toggle "music"
                                                          :compositor compositor))
              "toggling music shows its window")
          (ok (eq first-window (rattoon:scratchpad-shown-window
                                "music" :compositor compositor))
              "the shown-window query answers for the named pad")
          (ok (eq notes (rattoon:scratchpad-named "notes" compositor))
              "the other pad is still there")
          (ok (eq second-window (rattoon:scratchpad-toggle "notes"
                                                           :compositor compositor))
              "showing notes replaces music as the visible pad on the output")
          (ok (null (rattoon:scratchpad-visible-output music))
              "so music is hidden")
          (ok (not (member first-window (rattoon:workspace-windows
                                         (rattoon:current-workspace compositor))))
              "and its window is out of the arrangement")
          (ok (member second-window (rattoon:workspace-windows
                                     (rattoon:current-workspace compositor)))
              "while notes' window is shown")
          (ok (null (rattoon:scratchpad-toggle "notes" :compositor compositor))
              "toggling notes hides it")
          (ok (member second-window (rattoon:scratchpad-windows notes))
              "and it stays stored on its pad"))))))

(deftest named-scratchpad-options-hide-when-empty-and-sticky
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(define-scratchpad \"term\" :hide-when-empty t)
                        (define-scratchpad \"sticky\" :sticky t)
                        (define-scratchpad \"loose\" :modal nil)")
    (let ((output (rattoon:focused-output compositor)))
      (multiple-value-bind (surface) (fake-window compositor :title "term")
        (rattoon:move-window-to-scratchpad "term" :compositor compositor)
        (rattoon:scratchpad-toggle "term" :compositor compositor)
        (ok (eq output (rattoon:scratchpad-visible-output
                        (rattoon:scratchpad-named "term" compositor)))
            "the pad is visible on its output")
        (setf (srv:surface-mapped-p surface) nil)
        (rattoon:prune-workspaces compositor)
        (ok (null (rattoon:scratchpad-visible-output
                   (rattoon:scratchpad-named "term" compositor)))
            "closing the last member hides a hide-when-empty pad")
        (ok (null (rattoon:scratchpad-windows
                   (rattoon:scratchpad-named "term" compositor)))
            "and the dead window is dropped from the pad"))
      (multiple-value-bind (surface) (fake-window compositor :title "sticky")
        (rattoon:move-window-to-scratchpad "sticky" :compositor compositor)
        (rattoon:scratchpad-toggle "sticky" :compositor compositor)
        (let ((second (rattoon:switch-workspace "2" :compositor compositor)))
          (ok (eq output (rattoon:scratchpad-visible-output
                          (rattoon:scratchpad-named "sticky" compositor)))
              "a sticky pad stays visible across a workspace switch")
          (ok (member surface (rattoon:workspace-windows second))
              "and its window moves into the new workspace")
          (ok (scene:node-visible-p (cf:surface-scene-node surface))
              "drawn there")
          (rattoon:switch-workspace "1" :compositor compositor)
          (ok (member surface (rattoon:workspace-windows
                               (rattoon:current-workspace compositor)))
              "it follows back too")))
      (multiple-value-bind (surface) (fake-window compositor :title "loose")
        (rattoon:move-window-to-scratchpad "loose" :compositor compositor)
        (rattoon:scratchpad-toggle "loose" :compositor compositor)
        (ok (null (rattoon::compositor-scratchpad-dim compositor))
            "a non-modal pad draws no backdrop")
        (ok (scene:node-visible-p (cf:surface-scene-node surface))
            "but its window is shown")
        (rattoon:switch-workspace "2" :compositor compositor)
        (ok (null (rattoon:scratchpad-visible-output
                   (rattoon:scratchpad-named "loose" compositor)))
            "a non-sticky non-modal pad still hides on a workspace switch")))))

(deftest scratchpad-spawn-when-empty-launches-and-joins-pad
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(define-scratchpad \"music\" :spawn-when-empty \"spotify --minimized\")
                        (define-scratchpad \"notes\" :spawn-when-empty '(\"notesapp\"))
                        (set-animations :scratchpad '(:dim 0.5))")
    (let* ((launched '())
           (rattoon:*spawner* (lambda (&rest arguments)
                                (push arguments launched)
                                :fake-process)))
      (ok (null (rattoon:scratchpad-toggle "music" :compositor compositor))
          "toggling an empty pad answers no window yet")
      (ok (= 1 (length launched)) "its spawn-when-empty command ran")
      (let ((command (first (first launched))))
        (ok (equal '("spotify" "--minimized")
                   (member "spotify" command :test #'string=))
            "with the configured words in order"))
      (ok (eq (rattoon:focused-output compositor)
              (rattoon:scratchpad-visible-output
               (rattoon:scratchpad-named "music" compositor)))
          "the empty pad is open while the program starts")
      (ok (rattoon::compositor-scratchpad-dim compositor)
          "and draws its backdrop while empty")
      (multiple-value-bind (surface) (fake-window compositor :app-id "spotify")
        (ok (member surface (rattoon:scratchpad-windows
                             (rattoon:scratchpad-named "music" compositor)))
            "the launched window joins the open pad")
        (ok (member surface (rattoon:workspace-windows
                             (rattoon:current-workspace compositor)))
            "and is shown over the workspace")
        (ok (scene:node-visible-p (cf:surface-scene-node surface)))
        (rattoon:scratchpad-toggle "music" :compositor compositor)
        (ok (null (rattoon:scratchpad-visible-output
                   (rattoon:scratchpad-named "music" compositor)))
            "toggling hides the pad")
        (rattoon:scratchpad-toggle "music" :compositor compositor)
        (ok (= 1 (length launched))
            "and showing a populated pad does not spawn again"))
      ;; A launch whose pad is hidden before the window arrives still stores the window,
      ;; with the window staying hidden until the next toggle.
      (rattoon:scratchpad-toggle "notes" :compositor compositor)
      (ok (= 2 (length launched)) "the second empty pad spawns its command")
      (rattoon:scratchpad-toggle "notes" :compositor compositor)
      (ok (null (rattoon:scratchpad-visible-output
                 (rattoon:scratchpad-named "notes" compositor)))
          "toggling again closes the pending pad")
      (multiple-value-bind (surface) (fake-window compositor :app-id "notesapp")
        (ok (member surface (rattoon:scratchpad-windows
                             (rattoon:scratchpad-named "notes" compositor)))
            "the arriving window still joins the pad")
        (ok (not (member surface (rattoon:workspace-windows
                                  (rattoon:current-workspace compositor))))
            "but it is not in the arrangement while the pad is hidden")
        (ok (not (scene:node-visible-p (cf:surface-scene-node surface)))
            "so it is not drawn")
        (ok (eq surface (rattoon:scratchpad-toggle "notes" :compositor compositor))
            "the next toggle shows it")
        (ok (member surface (rattoon:workspace-windows
                             (rattoon:current-workspace compositor))))))))

(deftest scratchpad-proportional-size-scales-across-outputs
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(define-scratchpad \"prop\" :proportional-size t)
                        (define-scratchpad \"fixed\")")
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor
                                       :name "SECOND-1" :x 0 :y 0
                                       :width 1600 :height 900
                                       :workspace-count 1))
           (width (layout-width first))
           (height (layout-height first))
           (second-width (layout-width second))
           (second-height (layout-height second)))
      (multiple-value-bind (prop-window) (fake-window compositor :width 300 :height 200)
        (rattoon:move-window-to-scratchpad "prop" :compositor compositor)
        (rattoon:scratchpad-toggle "prop" :compositor compositor)
        (let* ((workspace (rattoon:current-workspace compositor))
               (frame (rattoon:workspace-frame-of workspace prop-window)))
          (ok (equal (list (floor (- width 300) 2)
                           (floor (- height 200) 2)
                           300 200)
                     (rattoon:frame-rect frame))
              "the first show centres the client's preferred size")
          (setf (rattoon:focused-output compositor) second)
          (ok (eq prop-window (rattoon:scratchpad-toggle "prop" :compositor compositor))
              "toggling on another output moves the pad there")
          (let* ((second-workspace (rattoon:current-workspace compositor))
                 (second-frame (rattoon:workspace-frame-of second-workspace prop-window)))
            (ok (equal (list (round (* (floor (- width 300) 2) second-width) width)
                             (round (* (floor (- height 200) 2) second-height) height)
                             (round (* 300 second-width) width)
                             (round (* 200 second-height) height))
                       (rattoon:frame-rect second-frame))
                "a proportional pad scales size and relative position to the new area"))))
      (multiple-value-bind (fixed-window) (fake-window compositor :width 300 :height 200)
        (rattoon:move-window-to-scratchpad "fixed" :compositor compositor)
        (setf (rattoon:focused-output compositor) first)
        (rattoon:scratchpad-toggle "fixed" :compositor compositor)
        (setf (rattoon:focused-output compositor) second)
        (rattoon:scratchpad-toggle "fixed" :compositor compositor)
        (let* ((workspace (rattoon:current-workspace compositor))
               (frame (rattoon:workspace-frame-of workspace fixed-window)))
          (ok (equal (list (floor (- (layout-width second) 300) 2)
                           (floor (- (layout-height second) 200) 2)
                           300 200)
                     (rattoon:frame-rect frame))
              "a non-proportional pad keeps the logical pixel size and recentres"))))))

(deftest scratchpad-restores-to-remembered-workspace-state-and-reload
  (with-rattoon (compositor :width 1000 :height 600 :workspace-count 3)
    (apply-rule-config compositor
                       "(define-scratchpad \"work\")
                        (define-scratchpad \"temp\")
                        (add-window-rule :app-id \"floaty\" :float t :size '(400 300))")
    (let ((second (rattoon:switch-workspace "2" :compositor compositor)))
      (multiple-value-bind (tiled) (fake-window compositor :title "tiled")
        (rattoon:move-window-to-scratchpad "work" :compositor compositor)
        (rattoon:switch-workspace "3" :compositor compositor)
        (rattoon:scratchpad-toggle "work" :compositor compositor)
        (ok (member tiled (rattoon:workspace-windows
                           (rattoon:current-workspace compositor)))
            "showing the pad puts the member over the current workspace")
        (ok (eq tiled (rattoon:restore-window-from-scratchpad
                       :window tiled :compositor compositor))
            "restoring returns the window")
        (ok (member tiled (rattoon:workspace-windows second))
            "to the workspace it was stored from")
        (ok (null (rattoon:scratchpad-windows
                   (rattoon:scratchpad-named "work" compositor)))
            "and removes it from the pad")
        (ok (null (rattoon:scratchpad-visible-output
                   (rattoon:scratchpad-named "work" compositor)))
            "restoring the last member hides the pad"))
      (rattoon:switch-workspace "2" :compositor compositor)
      (multiple-value-bind (floating) (fake-window compositor :app-id "floaty")
        (let ((frame (rattoon:window-frame floating compositor)))
          (setf (rattoon:frame-rect frame) '(120 80 400 300))
          (rattoon:apply-layout compositor))
        (rattoon:move-window-to-scratchpad "work" :compositor compositor)
        (rattoon:switch-workspace "3" :compositor compositor)
        (rattoon:scratchpad-toggle "work" :compositor compositor)
        (rattoon:restore-window-from-scratchpad :window floating :compositor compositor)
        (let ((frame (rattoon:workspace-frame-of second floating)))
          (ok (and frame (rattoon:workspace-floating-frame-p second frame))
              "a floating member returns as a floating frame")
          (ok (and frame (equal '(120 80 400 300) (rattoon:frame-rect frame)))
              "at the rectangle it had before entering the pad")))
      (multiple-value-bind (removable) (fake-window compositor :title "removable")
        (rattoon:move-window-to-scratchpad "temp" :compositor compositor)
        (apply-rule-config compositor ";; empty reload")
        (ok (null (rattoon:scratchpad-named "temp" compositor nil))
            "a reload drops a named pad the new file no longer declares")
        (ok (member removable (rattoon:workspace-windows second))
            "and restores its window to the remembered workspace")
        (ok (scene:node-visible-p (cf:surface-scene-node removable))
            "drawn again")))))

(deftest scratchpad-visibility-is-per-output
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((first (rattoon:focused-output compositor))
          (second (rattoon:add-output :compositor compositor
                                      :name "SECOND-1" :x 0 :y 0
                                      :width 800 :height 600
                                      :workspace-count 1)))
      (apply-rule-config compositor
                         "(define-scratchpad \"one\")
                          (define-scratchpad \"two\")")
      (multiple-value-bind (one-window) (fake-window compositor :title "one")
        (rattoon:move-window-to-scratchpad "one" :compositor compositor)
        (multiple-value-bind (two-window) (fake-window compositor :title "two")
          (rattoon:move-window-to-scratchpad "two" :compositor compositor)
          (setf (rattoon:focused-output compositor) first)
          (rattoon:scratchpad-toggle "one" :compositor compositor)
          (setf (rattoon:focused-output compositor) second)
          (rattoon:scratchpad-toggle "two" :compositor compositor)
          (let ((one (rattoon:scratchpad-named "one" compositor))
                (two (rattoon:scratchpad-named "two" compositor)))
            (ok (eq first (rattoon:scratchpad-visible-output one))
                "one pad stays visible on the first output")
            (ok (eq second (rattoon:scratchpad-visible-output two))
                "while another pad is visible on the second output")
            (ok (member one-window (rattoon:workspace-windows
                                    (rattoon:output-selection first)))
                "their windows are drawn on their own outputs")
            (ok (member two-window (rattoon:workspace-windows
                                    (rattoon:output-selection second))))
            (setf (rattoon:focused-output compositor) second)
            (rattoon:scratchpad-toggle "one" :compositor compositor)
            (ok (eq second (rattoon:scratchpad-visible-output one))
                "toggling one on the second output moves it there")
            (ok (null (rattoon:scratchpad-visible-output two))
                "and hides the other pad there, since one output shows one pad")))))))

;;; ---------------------------------------------------------------------------
;;; Rules that reapply
;;;
;;; A rule is about where a new window goes; :REAPPLY is the file asking for the windows
;;; that are already there to be put where the rule says, which is what reloading a
;;; stricter rule requires.

(defun load-config-text (compositor text)
  "Load TEXT as a configuration into COMPOSITOR and return COMPOSITOR."
  (let* ((directory (make-test-directory))
         (path (merge-pathnames "init.lisp" directory)))
    (with-open-file (out path :direction :output :if-exists :supersede
                              :if-does-not-exist :create)
      (write-string text out))
    (unwind-protect
         (rattoon.init:load-config compositor path)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest a-rule-with-reapply-moves-a-window-that-is-already-there
  (with-rattoon (compositor :workspace-count 3)
    (multiple-value-bind (surface node) (fake-window compositor :app-id "editor")
      (declare (ignore node))
      (load-config-text compositor
                         "(add-window-rule :app-id \"editor\" :workspace \"2\" :reapply t)")
      (ok (member surface (rattoon:workspace-windows
                           (rattoon:workspace-named "2" compositor)))
          "the rule moved the window that was already on screen")
      (ok (not (member surface (rattoon:workspace-windows
                                (rattoon:workspace-named "1" compositor))))
          "and it is no longer in the group it started in"))))

(deftest a-rule-without-reapply-leaves-the-window-alone
  (with-rattoon (compositor :workspace-count 3)
    (multiple-value-bind (surface node) (fake-window compositor :app-id "editor")
      (declare (ignore node))
      (load-config-text compositor "(add-window-rule :app-id \"editor\" :workspace \"2\")")
      (ok (member surface (rattoon:workspace-windows
                           (rattoon:workspace-named "1" compositor)))
          "the window stays where it was")
      (ok (not (member surface (rattoon:workspace-windows
                                (rattoon:workspace-named "2" compositor))))
          "because the rule is about the next window, not this one"))))

(deftest a-rule-gives-a-floating-window-the-size-it-names
  (with-rattoon (compositor :width 800 :height 600)
    (load-config-text compositor "(add-window-rule :app-id \"player\" :float t :size \"320x200\")")
    (multiple-value-bind (surface node) (fake-window compositor :app-id "player"
                                                       :width 640 :height 480)
      (declare (ignore node surface))
      (let ((frame (first (rattoon:workspace-floating-frames
                           (rattoon:current-workspace compositor)))))
        (ok (equal '(320 200) (cddr (rattoon:frame-rect frame)))
            "the floating frame is the size the rule names, not the client's request")))))

(deftest a-reapply-rule-resizes-a-window-already-floating
  (with-rattoon (compositor :width 800 :height 600)
    (load-config-text compositor "(add-window-rule :app-id \"player\" :float t)")
    (fake-window compositor :app-id "player" :width 640 :height 480)
    (load-config-text
     compositor
     "(add-window-rule :app-id \"player\" :float t :size '(400 300) :reapply t)")
    (let ((frame (first (rattoon:workspace-floating-frames
                         (rattoon:current-workspace compositor)))))
      (ok (equal '(400 300) (cddr (rattoon:frame-rect frame)))
          "a reapply rule resizes the window that is already floating"))))

(deftest a-size-rule-resizes-a-window-in-a-floating-layout
  ;; A :FLOATING layout keeps its frames in the group's tree, so the floating membership
  ;; has to include them for a rule's size to reach the rectangle the layout draws.
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (surface) (fake-window compositor :app-id "player"
                                                   :width 640 :height 480)
      (let ((frame (rattoon:window-frame surface compositor)))
        (load-config-text
         compositor
         "(add-window-rule :app-id \"player\" :layout :floating :size '(320 200) :reapply t)")
        (ok (equal '(320 200) (cddr (rattoon:frame-rect frame)))
            "the size rule reaches the frame held by the floating layout")))))

;;; ---------------------------------------------------------------------------
;;; Layer rules that name an output, refuse a zone, or hide the bar
;;;
;;; A rule is the compositor's answer for a namespace: it can name one output, it can
;;; decide that the client's exclusive zone is not honoured, and it can get the bar out
;;; of a fullscreen window's way.

(deftest a-layer-rule-may-name-one-output
  (with-rattoon (compositor :width 800 :height 600)
    (let* ((second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :x 800 :y 0 :width 640 :height 480))
           (second-state (rattoon:output-framework second))
           (bar (add-fake-layer-surface compositor :namespace "bar" :layer :top))
           (surface (srv:zwlr-layer-surface-v1-surface bar)))
      (setf (rattoon:compositor-layer-rules compositor)
            (list (list :namespace "bar" :layer :background :output "SECOND-1"
                        :exclusive :client :hide nil)))
      (setf (cf:surface-output surface) second-state)
      (ok (eq :background (cf:effective-layer compositor bar))
          "the rule applies on the output it names")
      (setf (cf:surface-output surface) (cf:compositor-primary-output compositor))
      (ok (eq :top (cf:effective-layer compositor bar))
          "and the same bar keeps its own layer on another"))))

(deftest a-layer-rule-can-refuse-an-exclusive-zone
  (with-rattoon (compositor :width 800 :height 600)
    (let ((bar (add-fake-layer-surface compositor :zone 30)))
      (setf (rattoon:compositor-layer-rules compositor)
            (list (list :namespace "waybar" :layer :top :exclusive :ignore :hide nil)))
      (multiple-value-bind (x y width height)
          (cf:layer-usable-area compositor
                                :output (cf:compositor-primary-output compositor))
        (declare (ignore x y))
        (ok (= 800 width) "an ignored zone reserves no width")
        (ok (= 600 height) "and no height"))
      (ok (= 30 (srv:layer-surface-exclusive-zone bar))
          "although the client still asked for one"))))

(deftest a-smart-hidden-bar-makes-room-for-a-fullscreen-window
  (with-rattoon (compositor :width 800 :height 600)
    (let* ((bar (add-fake-layer-surface compositor :zone 30))
           (bar-surface (srv:zwlr-layer-surface-v1-surface bar)))
      (setf (rattoon:compositor-layer-rules compositor)
            (list (list :namespace "waybar" :layer :top :exclusive :client :hide t)))
      (cf:arrange-layer-surfaces compositor)
      (multiple-value-bind (x y width height)
          (cf:layer-usable-area compositor
                                :output (cf:compositor-primary-output compositor))
        (declare (ignore x y width))
        (ok (= 570 height)
            "the bar reserves its zone while nothing is fullscreen"))
      (ok (scene:node-visible-p (cf:surface-scene-node bar-surface))
          "and it is drawn")
      (multiple-value-bind (window node toplevel) (fake-window compositor)
        (declare (ignore window node))
        (srv:set-toplevel-fullscreen toplevel 800 600)
        (cf:arrange-layer-surfaces compositor)
        (ok (not (scene:node-visible-p (cf:surface-scene-node bar-surface)))
            "a fullscreen window hides the smart-hide bar")
        (multiple-value-bind (x y width height)
            (cf:layer-usable-area compositor
                                  :output (cf:compositor-primary-output compositor))
          (declare (ignore x y width))
          (ok (= 600 height)
              "and its zone stops counting, so the window has the whole output"))
        (srv:unset-toplevel-fullscreen toplevel)
        (cf:arrange-layer-surfaces compositor)
        (ok (scene:node-visible-p (cf:surface-scene-node bar-surface))
            "the bar comes back when fullscreen ends")))))

(deftest layer-rule-selectors-match-namespace-layer-and-startup
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((bar (add-fake-layer-surface compositor :namespace "noctalia-bar-1"
                                                 :layer :top))
          (dock (add-fake-layer-surface compositor :namespace "noctalia-dock"
                                                  :layer :bottom)))
      (apply-rule-config compositor "
(add-layer-rule :namespace '((:regex \"^noctalia-bar-\") \"other\")
                :layer :bottom)
(add-layer-rule :match '(:layer :bottom :at-startup t) :layer :overlay)")
      (ok (eq :bottom (cf:effective-layer compositor bar))
          "a regex in an array matches the namespace and applies the rule's layer")
      (ok (eq :overlay (cf:effective-layer compositor dock))
          "match.layer and at-startup select a rule by the client's layer")
      (setf (rattoon::compositor-start-time compositor)
            (- (ffi:monotonic-seconds) 120))
      (ok (eq :bottom (cf:effective-layer compositor dock))
          "after the startup window the at-startup rule no longer matches"))))

(deftest layer-rule-dim-behind-darkens-the-output-and-clears-on-reload
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-add-node scene (scene:make-rect-node 400 300 #xFFFFFFFF)
                            :x 0 :y 0)
      (let* ((layer (add-fake-layer-surface compositor :namespace "panel"
                                                     :layer :top :zone 0
                                                     :anchor 9 :width 100 :height 100))
             (surface (srv:zwlr-layer-surface-v1-surface layer)))
        (cf:arrange-layer-surfaces compositor)
        (cf:render-frame compositor)
        (let ((baseline (cf:frame-pixel compositor 300 200)))
          (apply-rule-config compositor
                             "(add-layer-rule :namespace \"panel\" :layer :top :dim-behind 1/2)")
          (cf:arrange-layer-surfaces compositor)
          (let* ((node (cf:surface-scene-node surface))
                 (children (scene:node-children (scene:scene-root scene)))
                 (dim-node (nth (1- (position node children)) children)))
            (ok (typep dim-node 'scene:rect-node)
                "a dim rect sits directly beneath the layer node")
            (ok (= #x80000000 (scene:rect-node-color dim-node))
                "half dimming is a half-alpha black rect")
            (ok (equal '(0 0 400 300)
                       (list (scene:node-x dim-node) (scene:node-y dim-node)
                             (scene:node-width dim-node) (scene:node-height dim-node)))
                "and it covers the layer's output")
            (ok (not (scene:node-hit-test-p dim-node))
                "it does not take pointer input")
            (cf:render-frame compositor)
            (let ((dark (cf:frame-pixel compositor 300 200)))
              (ok (< (ldb (byte 8 16) dark) (ldb (byte 8 16) baseline))
                  "the area below the layer darkens")))
          (apply-rule-config compositor "")
          (cf:arrange-layer-surfaces compositor)
          (cf:render-frame compositor)
          (ok (= baseline (cf:frame-pixel compositor 300 200))
              "a reload without the rule restores the output")
          (ok (null (find-if (lambda (child)
                               (and (typep child 'scene:rect-node)
                                    (= #x80000000 (scene:rect-node-color child))))
                             (scene:node-children (scene:scene-root scene))))
              "and removes the dim rect from the scene"))))))

(deftest layer-rule-blur-keys-reach-the-surface-and-its-popups
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((scene (cf:compositor-scene compositor)))
      (scene:scene-add-node scene (scene:make-rect-node 100 300 #xFFFFFFFF)
                            :x 0 :y 0)
      (scene:scene-add-node scene (scene:make-rect-node 300 300 #xFF000000)
                            :x 100 :y 0))
    (apply-rule-config compositor "
(set-blur :enabled t :radius 8 :optimized t)
(set-decoration :border-width 0 :bar :never :blur 0)
(add-layer-rule :namespace \"blurbar\" :layer :top :blur t :blur-popups t
                :blur-ignore-alpha 0.25 :blur-optimized nil)")
    (let* ((layer (add-fake-layer-surface compositor :namespace "blurbar"
                                                   :layer :top :zone 0
                                                   :anchor 9 :width 200 :height 150))
           (surface (srv:zwlr-layer-surface-v1-surface layer))
           (buffer (make-mapped-buffer 200 150))
           (node (cf:surface-scene-node surface)))
      (fill-mapped-buffer-rect buffer 0 0 200 150 #x80000000)
      (setf (srv:surface-current-buffer surface) buffer)
      (cf:arrange-layer-surfaces compositor)
      (rattoon:apply-layout compositor)
      (ok (= 8 (scene:buffer-node-blur node))
          ":blur t uses the session blur radius")
      (ok (scene:buffer-node-blur-whole-p node)
          "over the layer surface's whole rectangle")
      (ok (eq nil (getf (scene:buffer-node-blur-options node) :optimized))
          "with the rule's :blur-optimized override")
      (ok (< (abs (- 0.25d0 (scene:buffer-node-blur-alpha-threshold node))) 1d-6)
          "and the rule's :blur-ignore-alpha threshold")
      (multiple-value-bind (popup-surface popup-node)
          (fake-popup compositor surface)
        (let ((popup (srv:xdg-surface-role (srv:surface-shell-surface popup-surface))))
          (setf (srv:xdg-popup-layer-parent popup) layer))
        (rattoon::sync-surface-client-blur compositor popup-surface)
        (ok (= 8 (scene:buffer-node-blur popup-node))
            ":blur-popups t blurs the layer's descendant popup")
        (ok (scene:buffer-node-blur-whole-p popup-node))
        (ok (< (abs (- 0.25d0 (scene:buffer-node-blur-alpha-threshold popup-node)))
               1d-6)))
      (cf:inject-pointer-motion compositor 350 250)
      (cf:render-frame compositor)
      (let ((blurred (cf:frame-pixel compositor 96 75)))
        (ok (not (= #xFF000000 blurred))
            "the blurred backdrop shows the bright side through the layer")
        (ok (not (= #xFF7F7F7F blurred))
            "and the sharp edge is softened")))
    (apply-rule-config compositor "
(set-blur :enabled t :radius 8)
(set-decoration :border-width 0 :bar :never :blur 0)
(add-layer-rule :namespace \"blurbar\" :layer :top :blur nil)")
    (let ((layer (find "blurbar" (cf:compositor-surfaces compositor)
                       :key (lambda (surface)
                              (let ((shell (srv:surface-shell-surface surface)))
                                (and (typep shell 'srv:zwlr-layer-surface-v1)
                                     (srv:zwlr-layer-surface-v1-namespace shell))))
                       :test #'string=)))
      (rattoon:apply-layout compositor)
      (ok (zerop (scene:buffer-node-blur (cf:surface-scene-node layer)))
          ":blur nil turns the layer's backdrop blur off"))))

(deftest layer-rule-block-capture-hides-the-layer-from-captures-only
  (with-rattoon (compositor :width 200 :height 100 :workspace-count 1)
    (let* ((layer (add-fake-layer-surface compositor :namespace "secret"
                                                   :layer :overlay :zone -1
                                                   :anchor 15 :width 0 :height 0))
           (surface (srv:zwlr-layer-surface-v1-surface layer))
           (buffer (make-mapped-buffer 200 100))
           (output (make-instance 'cf:cf-output :client nil :id 777
                                               :interface nil :version 1
                                               :compositor compositor
                                               :state (rattoon:output-framework
                                                       (rattoon:focused-output compositor)))))
      (fill-mapped-buffer-rect buffer 0 0 200 100 #xFF00FF00)
      (setf (srv:surface-current-buffer surface) buffer)
      (cf:arrange-layer-surfaces compositor)
      (rattoon:apply-layout compositor)
      (cf:render-frame compositor)
      (ok (= #xFF00FF00 (cf:frame-pixel compositor 100 50))
          "the layer is visible on screen")
      (multiple-value-bind (octets width height stride)
          (srv:screencopy-frame-octets output)
        (declare (ignore width height))
        (ok (= #xFF00FF00 (octets-pixel octets stride 100 50))
            "and in a capture when no rule blocks it"))
      (apply-rule-config compositor
                         "(add-layer-rule :namespace \"secret\" :layer :overlay :block-capture t)")
      (cf:arrange-layer-surfaces compositor)
      (rattoon:apply-layout compositor)
      (cf:render-frame compositor)
      (ok (= #xFF00FF00 (cf:frame-pixel compositor 100 50))
          "with :block-capture the screen still shows the layer")
      (ok (scene:node-capture-excluded-p (cf:surface-scene-node surface))
          "the layer node is marked capture-excluded")
      (multiple-value-bind (octets width height stride)
          (srv:screencopy-frame-octets output)
        (declare (ignore width height))
        (ok (= #xFF000000 (octets-pixel octets stride 100 50))
            "but a capture shows what is underneath"))
      (multiple-value-bind (popup-surface popup-node)
          (fake-popup compositor surface)
        (let ((popup (srv:xdg-surface-role (srv:surface-shell-surface popup-surface))))
          (setf (srv:xdg-popup-layer-parent popup) layer
                (cf:compositor-surfaces compositor)
                (append (cf:compositor-surfaces compositor) (list popup-surface))))
        (cf:arrange-layer-surfaces compositor)
        (ok (scene:node-capture-excluded-p popup-node)
            "and the layer's popup inherits the exclusion"))
      (apply-rule-config compositor "")
      (cf:arrange-layer-surfaces compositor)
      (rattoon:apply-layout compositor)
      (cf:render-frame compositor)
      (multiple-value-bind (octets width height stride)
          (srv:screencopy-frame-octets output)
        (declare (ignore width height))
        (ok (= #xFF00FF00 (octets-pixel octets stride 100 50))
            "a reload without the rule restores the capture")))))

(deftest window-rule-block-capture-hides-the-window-from-captures-only
  (with-rattoon (compositor :width 200 :height 100 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-blur :enabled nil)
(set-decoration :border-width 0 :bar :never)")
    (multiple-value-bind (surface node)
        (fake-window compositor :app-id "secret" :width 200 :height 100)
      (declare (ignore node))
      (setf (cf:compositor-surfaces compositor)
            (append (cf:compositor-surfaces compositor) (list surface)))
      (let ((buffer (srv:surface-current-buffer surface))
            (output (make-instance 'cf:cf-output :client nil :id 777
                                                :interface nil :version 1
                                                :compositor compositor
                                                :state (rattoon:output-framework
                                                        (rattoon:focused-output compositor)))))
        (fill-mapped-buffer-rect buffer 0 0 200 100 #xFF00FF00)
        (rattoon:apply-layout compositor)
        (cf:render-frame compositor)
        (ok (= #xFF00FF00 (cf:frame-pixel compositor 100 50))
            "the window is visible on screen")
        (multiple-value-bind (octets width height stride)
            (srv:screencopy-frame-octets output)
          (declare (ignore width height))
          (ok (= #xFF00FF00 (octets-pixel octets stride 100 50))
              "and in a capture when no rule blocks it"))
        (apply-rule-config compositor
                           "(set-gaps :width 0 :margin 0)
(set-blur :enabled nil)
(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"secret\" :block-capture t)")
        (rattoon:apply-layout compositor)
        (cf:render-frame compositor)
        (ok (= #xFF00FF00 (cf:frame-pixel compositor 100 50))
            "with :block-capture the screen still shows the window")
        (ok (scene:node-capture-excluded-p (cf:surface-scene-node surface))
            "the window node is marked capture-excluded")
        (multiple-value-bind (octets width height stride)
            (srv:screencopy-frame-octets output)
          (declare (ignore width height))
          (ok (= #xFF000000 (octets-pixel octets stride 100 50))
              "but a capture shows what is underneath"))
        (multiple-value-bind (popup-surface popup-node)
            (fake-popup compositor surface)
          (setf (cf:compositor-surfaces compositor)
                (append (cf:compositor-surfaces compositor) (list popup-surface)))
          (cf:arrange-layer-surfaces compositor)
          (ok (scene:node-capture-excluded-p popup-node)
              "and the window's popup inherits the exclusion"))
        (apply-rule-config compositor
                           "(set-gaps :width 0 :margin 0)
(set-blur :enabled nil)
(set-decoration :border-width 0 :bar :never)")
        (rattoon:apply-layout compositor)
        (cf:render-frame compositor)
        (multiple-value-bind (octets width height stride)
            (srv:screencopy-frame-octets output)
          (declare (ignore width height))
          (ok (= #xFF00FF00 (octets-pixel octets stride 100 50))
              "a reload without the rule restores the capture"))))))

(deftest window-rule-allow-shortcuts-inhibit-controls-inhibitor-policy
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"game\" :allow-shortcuts-inhibit nil)")
    (multiple-value-bind (game) (fake-window compositor :app-id "game")
      (multiple-value-bind (other) (fake-window compositor :app-id "other")
        (ok (not (cf:window-surface-allow-shortcuts-inhibit-p compositor game))
            "the rule forbids this window's inhibitor")
        (ok (cf:window-surface-allow-shortcuts-inhibit-p compositor other)
            "a window without the key keeps the default allow")
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"game\" :allow-shortcuts-inhibit t)")
        (ok (cf:window-surface-allow-shortcuts-inhibit-p compositor game)
            "a later configuration can allow it again")
        (apply-rule-config compositor "")
        (ok (cf:window-surface-allow-shortcuts-inhibit-p compositor game)
            "a reload without the rule restores the default")))))

(deftest window-rule-confine-pointer-confines-the-focused-frame
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"game\" :confine-pointer t)")
    (multiple-value-bind (game) (fake-window compositor :app-id "game")
      (multiple-value-bind (other) (fake-window compositor :app-id "other")
        (let ((rect (cf:window-surface-confinement-rect compositor game)))
          (ok rect "the rule confines this window's pointer")
          (ok (equal rect
                     (rattoon::frame-visual-rect (rattoon::window-frame game compositor)
                                                 compositor))
              "the confine rectangle is the frame's outer rectangle, chrome included"))
        (ok (null (cf:window-surface-confinement-rect compositor other))
            "a window without the key is not confined")
        (setf (rattoon::compositor-overview compositor) :test-overview)
        (ok (null (cf:window-surface-confinement-rect compositor game))
            "the overview suspends confinement")
        (setf (rattoon::compositor-overview compositor) nil)
        (apply-rule-config compositor "")
        (ok (null (cf:window-surface-confinement-rect compositor game))
            "a reload without the rule restores the unconfined default")))))

(deftest window-rule-focus-on-activate-controls-activation-policy
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"popup\" :focus-on-activate nil)")
    (multiple-value-bind (popup) (fake-window compositor :app-id "popup")
      (multiple-value-bind (other) (fake-window compositor :app-id "other")
        (ok (not (cf:window-surface-focus-on-activate-p compositor popup))
            "the rule refuses activation focus for this window")
        (ok (cf:window-surface-focus-on-activate-p compositor other)
            "a window without the key keeps the default honour")
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"popup\" :focus-on-activate t)")
        (ok (cf:window-surface-focus-on-activate-p compositor popup)
            "a later configuration can allow it again")
        (apply-rule-config compositor "")
        (ok (cf:window-surface-focus-on-activate-p compositor popup)
            "a reload without the rule restores the default")))))

(deftest session-focus-on-activate-and-attach-modal-dialogs-policy
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 4)
    (apply-rule-config compositor
                       "(set-session :focus-on-activate nil :attach-modal-dialogs t)
(add-window-rule :app-id \"parent\" :workspace \"2\")
(add-window-rule :app-id \"rule-allows\" :focus-on-activate t)
(add-window-rule :app-id \"opted-out\" :attach-to-parent nil)")
    (multiple-value-bind (blocked) (fake-window compositor :app-id "popup")
      (multiple-value-bind (allowed) (fake-window compositor :app-id "rule-allows")
        (ok (not (cf:window-surface-focus-on-activate-p compositor blocked))
            "the session default refuses an activation request")
        (ok (cf:window-surface-focus-on-activate-p compositor allowed)
            "a matching rule's explicit true still allows the request")))
    (multiple-value-bind (parent parent-node parent-toplevel)
        (fake-window compositor :app-id "parent")
      (declare (ignore parent-node))
      (ok (string= "2" (rattoon:workspace-name
                        (rattoon::window-context parent compositor)))
          "the parent opens on the workspace its rule names")
      (multiple-value-bind (surface shell toplevel)
          (pending-window compositor :app-id "dialog")
        (setf (srv:xdg-toplevel-parent toplevel) parent-toplevel)
        (srv:initial-toplevel-size shell surface)
        (ok (string= "2" (rattoon:workspace-name
                          (rattoon::window-context surface compositor)))
            "a parented toplevel opens in the parent's workspace under the session policy"))
      (multiple-value-bind (child child-node child-toplevel)
          (fake-window compositor :app-id "dialog-follow")
        (declare (ignore child-node))
        (setf (srv:xdg-toplevel-parent child-toplevel) parent-toplevel)
        (let ((four (rattoon:workspace-named "4" compositor)))
          (rattoon:assign-client :client parent :workspace four
                                 :focus nil :compositor compositor)
          (ok (string= "4" (rattoon:workspace-name
                            (rattoon::window-context child compositor)))
              "a session-attached dialog follows the parent's later workspace move")))
      (rattoon:switch-workspace "1" :compositor compositor)
      (multiple-value-bind (surface shell toplevel)
          (pending-window compositor :app-id "opted-out")
        (setf (srv:xdg-toplevel-parent toplevel) parent-toplevel)
        (srv:initial-toplevel-size shell surface)
        (ok (string= "1" (rattoon:workspace-name
                          (rattoon::window-context surface compositor)))
            "a rule's explicit :attach-to-parent nil opts out of the session policy"))))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"parent\" :workspace \"2\")
(add-window-rule :app-id \"rule-attaches\" :attach-to-parent t)")
    (multiple-value-bind (parent parent-node parent-toplevel)
        (fake-window compositor :app-id "parent")
      (declare (ignore parent-node))
      (rattoon:switch-workspace "1" :compositor compositor)
      (multiple-value-bind (surface shell toplevel)
          (pending-window compositor :app-id "rule-attaches")
        (setf (srv:xdg-toplevel-parent toplevel) parent-toplevel)
        (srv:initial-toplevel-size shell surface)
        (ok (string= "2" (rattoon:workspace-name
                          (rattoon::window-context surface compositor)))
            "an explicit rule attaches even when the session policy is off")))))

(deftest window-rule-tearing-controls-presentation-hint
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"game\" :tearing t)")
    (multiple-value-bind (game) (fake-window compositor :app-id "game")
      (multiple-value-bind (other) (fake-window compositor :app-id "other")
        (setf (srv:surface-presentation-hint game) :vsync
              (srv:surface-presentation-hint other) :vsync)
        (cf:focus-surface compositor game)
        (ok (eq :async (cf:window-surface-presentation-hint compositor game))
            "a focused window's :tearing t requests async presentation")
        (multiple-value-bind (popup) (fake-popup compositor game)
          (ok (eq :async (cf:window-surface-presentation-hint compositor popup))
              "a popup of the focused window uses the same rule"))
        (ok (eq :vsync (cf:window-surface-presentation-hint compositor other))
            "an unfocused window keeps the client's hint")
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"game\" :tearing nil)")
        (setf (srv:surface-presentation-hint game) :async)
        (ok (eq :vsync (cf:window-surface-presentation-hint compositor game))
            "a focused window's :tearing nil vetoes the client's async request")
        (cf:focus-surface compositor other)
        (ok (eq :async (cf:window-surface-presentation-hint compositor game))
            "the veto only applies while the window has keyboard focus")
        (apply-rule-config compositor "")
        (cf:focus-surface compositor game)
        (ok (eq :async (cf:window-surface-presentation-hint compositor game))
            "a reload without the rule restores the client's hint")))))

(deftest window-rule-vrr-overrides-the-output-policy-while-focused
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((output (first (cf:compositor-outputs compositor))))
      ;; An output with no :vrr configuration has its previous adaptive-sync request
      ;; captured while a rule overrides it, so losing focus restores that state.
      (cf:set-output-adaptive-sync output t)
      (apply-rule-config compositor
                         "(add-window-rule :app-id \"game\" :vrr :disabled)")
      (multiple-value-bind (game node toplevel) (fake-window compositor :app-id "game")
        (declare (ignore node toplevel))
        (multiple-value-bind (other) (fake-window compositor :app-id "other")
          (cf:focus-surface compositor game)
          (ok (not (cf:output-adaptive-sync-p output))
              "a focused window's :vrr :disabled overrides an unconfigured output")
          (cf:focus-surface compositor other)
          (ok (cf:output-adaptive-sync-p output)
              "losing focus restores the output's previous adaptive-sync state")
          (cf:focus-surface compositor game)
          (apply-rule-config compositor
                             "(add-window-rule :app-id \"game\" :vrr :always)")
          (ok (cf:output-adaptive-sync-p output)
              "a focused window's :vrr :always turns adaptive sync on")
          (cf:focus-surface compositor other)
          (ok (cf:output-adaptive-sync-p output)
              "off-focus returns to the pre-rule state, not off")
          (apply-rule-config compositor
                             "(configure-output \"output-1\" :vrr :disabled)
(add-window-rule :app-id \"game\" :vrr :always)")
          (cf:focus-surface compositor game)
          (ok (cf:output-adaptive-sync-p output)
              "the rule wins over the output's :disabled policy while focused")
          (cf:focus-surface compositor other)
          (ok (not (cf:output-adaptive-sync-p output))
              "an unfocused window leaves the configured :disabled policy")
          (apply-rule-config compositor
                             "(configure-output \"output-1\" :vrr :always)
(add-window-rule :app-id \"game\" :vrr :disabled)")
          (cf:focus-surface compositor game)
          (ok (not (cf:output-adaptive-sync-p output))
              "the rule's :disabled wins over the output's :always policy while focused")
          (cf:focus-surface compositor other)
          (ok (cf:output-adaptive-sync-p output)
              "the configured :always policy returns when focus leaves")
          (apply-rule-config compositor
                             "(configure-output \"output-1\" :vrr :disabled)
(add-window-rule :app-id \"game\" :vrr :always)")
          (cf:focus-surface compositor game)
          (multiple-value-bind (popup popup-node) (fake-popup compositor game)
            (declare (ignore popup-node))
            (cf:focus-surface compositor popup)
            (ok (cf:output-adaptive-sync-p output)
                "a focused popup resolves to its toplevel window's rule")))))))

(deftest window-rule-vrr-fullscreen-follows-the-focused-window
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let ((output (first (cf:compositor-outputs compositor))))
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :vrr :always)
(add-window-rule :app-id \"game\" :vrr :fullscreen)")
      (multiple-value-bind (game game-node game-toplevel)
          (fake-window compositor :app-id "game")
        (declare (ignore game-node))
        (multiple-value-bind (other other-node other-toplevel)
            (fake-window compositor :app-id "other")
          (declare (ignore other-node))
          (cf:focus-surface compositor game)
          (ok (not (cf:output-adaptive-sync-p output))
              "a focused non-fullscreen window's :vrr :fullscreen turns adaptive sync off")
          (srv:toplevel-fullscreen-requested other other-toplevel nil)
          (ok (not (cf:output-adaptive-sync-p output))
              "another fullscreen window does not satisfy the focused window's rule")
          (srv:toplevel-fullscreen-requested game game-toplevel nil)
          (ok (cf:output-adaptive-sync-p output)
              "the rule's :fullscreen follows the focused window into fullscreen")
          (srv:unset-toplevel-fullscreen game-toplevel)
          (srv:toplevel-fullscreen-ended game game-toplevel)
          (ok (not (cf:output-adaptive-sync-p output))
              "leaving fullscreen turns it off again")
          (cf:focus-surface compositor other)
          (ok (cf:output-adaptive-sync-p output)
              "a window without the key resumes the configured :always policy"))))))

(deftest window-rule-windowed-fullscreen-keeps-the-window-in-its-slot
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"browser\" :windowed-fullscreen t)")
    (multiple-value-bind (browser browser-node browser-toplevel)
        (fake-window compositor :app-id "browser")
      (declare (ignore browser-node))
      (multiple-value-bind (other other-node other-toplevel)
          (fake-window compositor :app-id "other")
        (declare (ignore other other-toplevel))
        (rattoon:apply-layout compositor)
        (let* ((frame (rattoon:window-frame browser compositor))
               (rect-before (rattoon:frame-rect frame))
               (configures-before (length (recording-toplevel-configures
                                           browser-toplevel))))
          (ok (cf:window-surface-windowed-fullscreen-p compositor browser)
              "the rule asks for windowed fullscreen")
          (ok (srv:toplevel-fullscreen-requested browser browser-toplevel nil)
              "the client's fullscreen request is honoured")
          (ok (srv:xdg-toplevel-fullscreen-p browser-toplevel)
              "the client is told fullscreen")
          (ok (cf:surface-windowed-fullscreen-p browser)
              "the surface records windowed fullscreen")
          (ok (not (rattoon::client-fullscreen-p browser))
              "the compositor does not treat the window as real fullscreen")
          (ok (> (length (recording-toplevel-configures browser-toplevel))
                 configures-before)
              "a configure is sent")
          (destructuring-bind (width height states)
              (first (configure-shapes browser-toplevel))
            (ok (member xdg:+xdg-toplevel-state-fullscreen+ states)
                "the configure carries the fullscreen state")
            (ok (not (and (= 800 width) (= 600 height)))
                "at the window's ordinary size, not the output's"))
          (ok (not (rattoon::frame-fullscreen-p frame))
              "the frame stays in the layout")
          (ok (equal rect-before (rattoon:frame-rect frame))
              "and keeps its slot rectangle")
          (ok (null (rattoon::workspace-fullscreen-frame
                     (rattoon:current-workspace compositor)))
              "no fullscreen frame is shown")
          (ok (scene:node-visible-p other-node)
              "neighbouring windows stay visible")
          (apply-rule-config compositor
                             "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :bar :never)")
          (ok (cf:surface-windowed-fullscreen-p browser)
              "a reload that drops the rule leaves the active mode alone")
          (srv:unset-toplevel-fullscreen browser-toplevel)
          (srv:toplevel-fullscreen-ended browser browser-toplevel)
          (ok (not (srv:xdg-toplevel-fullscreen-p browser-toplevel))
              "the client's unset_fullscreen leaves fullscreen")
          (ok (not (cf:surface-windowed-fullscreen-p browser))
              "and clears the windowed mode")
          (ok (srv:toplevel-fullscreen-requested browser browser-toplevel nil)
              "the next request is handled again")
          (ok (and (srv:xdg-toplevel-fullscreen-p browser-toplevel)
                   (not (cf:surface-windowed-fullscreen-p browser)))
              "with the rule dropped it selects ordinary real fullscreen")
          (ok (rattoon::frame-fullscreen-p
               (rattoon:window-frame browser compositor))
              "and the frame fills the output")
          (srv:unset-toplevel-fullscreen browser-toplevel)
          (srv:toplevel-fullscreen-ended browser browser-toplevel))))
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"forced\" :windowed-fullscreen t :fullscreen t)")
    (multiple-value-bind (forced forced-node forced-toplevel)
        (fake-window compositor :app-id "forced")
      (declare (ignore forced-node))
      (ok (srv:xdg-toplevel-fullscreen-p forced-toplevel)
          "a placement rule's :fullscreen opens the client fullscreen")
      (ok (not (cf:surface-windowed-fullscreen-p forced))
          "as real fullscreen even when the same rule asks for windowed")
      (ok (rattoon::frame-fullscreen-p (rattoon:window-frame forced compositor))
          "and the frame fills the output")
      (ok (srv:toplevel-fullscreen-requested forced forced-toplevel nil)
          "a repeated client request is answered")
      (ok (not (cf:surface-windowed-fullscreen-p forced))
          "and keeps an already real-fullscreen window real"))))

(deftest window-rule-touchpad-scroll-factor-multiplies-touchpad-axis
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 40 :margin 40)
(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"zathura\" :touchpad-scroll-factor 2)")
    (multiple-value-bind (zathura zathura-node) (fake-window compositor :app-id "zathura")
      (declare (ignore zathura-node))
      (multiple-value-bind (other other-node) (fake-window compositor :app-id "other")
        (declare (ignore other-node))
        (rattoon:apply-layout compositor)
        (scene:set-node-position (scene:scene-cursor (cf:compositor-scene compositor))
                                 20 150)
        (ok (= 2.0d0 (cf:window-surface-touchpad-scroll-factor compositor zathura))
            "the rule's factor applies to the matching window")
        (ok (= 1.0d0 (cf:window-surface-touchpad-scroll-factor compositor other))
            "a window without the key keeps one")
        (multiple-value-bind (popup popup-node) (fake-popup compositor zathura)
          (declare (ignore popup-node))
          (ok (= 2.0d0 (cf:window-surface-touchpad-scroll-factor compositor popup))
              "a popup resolves to its toplevel's rule"))
        (let ((pointer (record-pointer-for compositor zathura)))
          (cf:inject-pointer-axis compositor :vertical 30 :source :finger)
          (ok (= 60 (second (first (recording-pointer-axes pointer))))
              "the touchpad scroll is delivered to the client multiplied by the window's factor")
          (setf (recording-pointer-axes pointer) nil)
          (cf:inject-pointer-axis compositor :horizontal -20 :source :finger)
          (ok (= -40 (second (first (recording-pointer-axes pointer))))
              "horizontal and negative amounts scale too")
          (setf (recording-pointer-axes pointer) nil)
          (cf:inject-pointer-axis compositor :vertical 15 :source :wheel)
          (ok (= 15 (second (first (recording-pointer-axes pointer))))
              "a mouse wheel is unaffected")
          (setf (recording-pointer-axes pointer) nil)
          (cf:inject-pointer-axis compositor :vertical 30 :source :continuous)
          (ok (= 30 (second (first (recording-pointer-axes pointer))))
              "and a continuous source is unaffected")
          (let ((other-pointer (record-pointer-for compositor other)))
            (setf (recording-pointer-axes other-pointer) nil)
            (cf:inject-pointer-axis compositor :vertical 30 :source :finger)
            (ok (= 30 (second (first (recording-pointer-axes other-pointer))))
                "another window's touchpad scroll keeps the device amount"))
          (apply-rule-config compositor
                             "(set-gaps :width 40 :margin 40)
(set-decoration :border-width 0 :bar :never)")
          (setf (srv:seat-pointer-focus (cf:compositor-seat compositor)) zathura
                (srv:seat-bindings (cf:compositor-seat compositor)) nil)
          (let ((pointer (record-pointer-for compositor zathura)))
            (setf (recording-pointer-axes pointer) nil)
            (cf:inject-pointer-axis compositor :vertical 30 :source :finger)
            (ok (= 30 (second (first (recording-pointer-axes pointer))))
                "a reload without the rule restores factor one")))))))

(deftest window-rule-background-render-keeps-hidden-windows-drawing
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (multiple-value-bind (obs obs-node obs-toplevel obs-shell)
        (fake-window compositor :app-id "obs" :version 6)
      (declare (ignore obs-node))
      (setf (srv:xdg-surface-mapped-p obs-shell) t
            (cf:compositor-surfaces compositor)
            (append (cf:compositor-surfaces compositor) (list obs)))
      (rattoon:apply-layout compositor)
      (cf:render-frame compositor)
      (ok (not (srv:xdg-toplevel-suspended-p obs-toplevel))
          "a visible window is not suspended")
      (setf (srv:surface-committed-callbacks obs)
            (list (make-instance 'recording-callback
                                 :client (srv:resource-client obs)
                                 :id 70
                                 :interface (resolve-interface "wl_callback")
                                 :version 1)))
      (rattoon:switch-workspace 2 :compositor compositor)
      (cf:render-frame compositor)
      (ok (srv:xdg-toplevel-suspended-p obs-toplevel)
          "a hidden window is told its repaint is suspended")
      (ok (member xdg:+xdg-toplevel-state-suspended+
                  (third (first (configure-shapes obs-toplevel))))
          "the configure carries the suspended state")
      (ok (srv:surface-committed-callbacks obs)
          "and its frame callback waits while suspended")
      (apply-rule-config compositor
                         "(add-window-rule :app-id \"obs\" :background-render t)")
      (cf:render-frame compositor)
      (ok (not (srv:xdg-toplevel-suspended-p obs-toplevel))
          "with :background-render the hidden window is not suspended")
      (ok (not (member xdg:+xdg-toplevel-state-suspended+
                       (third (first (configure-shapes obs-toplevel)))))
          "and its configure clears the suspended state")
      (ok (null (srv:surface-committed-callbacks obs))
          "the hidden window's frame callback fires so it keeps drawing")
      (apply-rule-config compositor "")
      (cf:render-frame compositor)
      (ok (srv:xdg-toplevel-suspended-p obs-toplevel)
          "a reload without the rule suspends the hidden window again")
      (rattoon:switch-workspace 1 :compositor compositor)
      (cf:render-frame compositor)
      (ok (not (srv:xdg-toplevel-suspended-p obs-toplevel))
          "showing the window again clears the suspended state"))))

(deftest a-covered-window-is-suspended-until-background-render-asks-otherwise
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"lower\" :float t :size '(300 200)
  :position '(:anchor :center))
(add-window-rule :app-id \"cover\" :float t :size '(300 200)
  :position '(:anchor :center))")
    (multiple-value-bind (lower lower-node lower-toplevel lower-shell)
        (fake-window compositor :app-id "lower" :width 300 :height 200 :version 6)
      (declare (ignore lower-node))
      (multiple-value-bind (cover cover-node cover-toplevel cover-shell)
          (fake-window compositor :app-id "cover" :width 300 :height 200 :version 6)
        (declare (ignore cover cover-node cover-toplevel))
        (setf (srv:xdg-surface-mapped-p lower-shell) t
              (srv:xdg-surface-mapped-p cover-shell) t
              (cf:compositor-surfaces compositor)
              (append (cf:compositor-surfaces compositor) (list lower cover)))
        ;; Both buffers are full opaque regions, so the later window hides the first.
        (setf (srv:surface-opaque-region lower) '((0 0 300 200))
              (srv:surface-opaque-region cover) '((0 0 300 200)))
        (rattoon:apply-layout compositor)
        (cf:render-frame compositor)
        (ok (srv:xdg-toplevel-suspended-p lower-toplevel)
            "a window completely covered by an opaque window is suspended")
        (apply-rule-config compositor
                           "(set-gaps :width 0 :margin 0)
(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"lower\" :background-render t :float t
  :size '(300 200) :position '(:anchor :center))
(add-window-rule :app-id \"cover\" :float t :size '(300 200)
  :position '(:anchor :center))")
        (setf (srv:surface-opaque-region lower) '((0 0 300 200))
              (srv:surface-opaque-region cover) '((0 0 300 200)))
        (cf:render-frame compositor)
        (ok (not (srv:xdg-toplevel-suspended-p lower-toplevel))
            ":background-render keeps a covered window running")))))

;;; ---------------------------------------------------------------------------
;;; Publishing the display
;;;
;; What matters is not the fork but the pair of assignments the two commands carry: a
;; compositor that publishes to only one of systemd and D-Bus activation leaves half its
;; services addressing the previous session.  The commands are faked on PATH and their
;; words appended to a log, so the assertions are on the exact argv git would not show.

(defun write-fake-command (directory program log)
  "Write a PROGRAM in DIRECTORY that appends its arguments to LOG, and return its path.

The fake is a two-line shell script: `/bin/sh` is the one interpreter this machine is
certain to have, and the log's path is written into the script rather than passed, because
the point of the fake is that nobody has to remember to pass anything."
  (let ((path (merge-pathnames program directory)))
    (with-open-file (out path :direction :output :if-exists :supersede)
      (format out "#!/bin/sh~%printf '%s\\n' \"$*\" >> '~A'~%" log))
    (wayland.ffi:chmod-path (string-right-trim "/" (namestring path)) #o700)
    path))

(defun call-log (directory)
  "The words every fake in DIRECTORY was given, one line per call, or NIL."
  (let ((path (merge-pathnames "calls.log" directory)))
    (when (probe-file path)
      (uiop:read-file-string path))))

(deftest publishing-tells-both-the-user-manager-and-d-bus
  (let* ((directory (make-test-directory))
         (path (string-right-trim "/" directory))
         (log (namestring (merge-pathnames "calls.log" directory)))
         (saved (uiop:getenv "PATH")))
    (unwind-protect
         (progn
           (write-fake-command directory "systemctl" log)
           (write-fake-command directory "dbus-update-activation-environment" log)
           (setf (uiop:getenv "PATH") path)
           (ok (equal "rattoon-3" (rattoon::publish-display-name "rattoon-3"))
               "the name is answered back")
           (let ((calls (call-log directory)))
             (ok (search "--user set-environment WAYLAND_DISPLAY=rattoon-3" calls)
                 "the user manager is given the session's display")
             (ok (search "--systemd WAYLAND_DISPLAY=rattoon-3" calls)
                 "and so is the D-Bus activation environment")))
      (setf (uiop:getenv "PATH") saved)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest publishing-includes-the-x-display-when-given
  (let* ((directory (make-test-directory))
         (path (string-right-trim "/" directory))
         (log (namestring (merge-pathnames "calls.log" directory)))
         (saved (uiop:getenv "PATH")))
    (unwind-protect
         (progn
           (write-fake-command directory "systemctl" log)
           (write-fake-command directory "dbus-update-activation-environment" log)
           (setf (uiop:getenv "PATH") path)
           (ok (equal "rattoon-5" (rattoon::publish-display-name "rattoon-5" ":7"))
               "the name is answered back")
           (let ((calls (call-log directory)))
             (ok (search "--user set-environment WAYLAND_DISPLAY=rattoon-5 DISPLAY=:7" calls)
                 "the user manager learns both this session's Wayland and X display")
             (ok (search "--systemd WAYLAND_DISPLAY=rattoon-5 DISPLAY=:7" calls)
                 "and so does the D-Bus activation environment")))
      (setf (uiop:getenv "PATH") saved)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest restoring-display-name-puts-back-the-environment-the-session-inherited
  (let* ((directory (make-test-directory))
         (path (string-right-trim "/" directory))
         (log (namestring (merge-pathnames "calls.log" directory)))
         (saved (uiop:getenv "PATH")))
    (unwind-protect
         (progn
           (write-fake-command directory "systemctl" log)
           (write-fake-command directory "dbus-update-activation-environment" log)
           (setf (uiop:getenv "PATH") path)
           (multiple-value-bind (wayland display)
               (rattoon::restore-display-name "wayland-0" ":0" :published-display t)
             (ok (equal "wayland-0" wayland) "the inherited Wayland display is answered")
             (ok (equal ":0" display) "and the inherited X display is answered"))
           (let ((calls (call-log directory)))
             (ok (search "--user set-environment WAYLAND_DISPLAY=wayland-0 DISPLAY=:0" calls)
                 "the user manager gets the inherited Wayland and X display back")
             (ok (search "--systemd WAYLAND_DISPLAY=wayland-0 DISPLAY=:0" calls)
                 "and so does the D-Bus activation environment")
             (ok (null (search "unset-environment" calls))
                 "nothing is unset when the session inherited both values")))
      (setf (uiop:getenv "PATH") saved)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest restoring-display-name-unsets-what-the-session-did-not-inherit
  (let* ((directory (make-test-directory))
         (path (string-right-trim "/" directory))
         (log (namestring (merge-pathnames "calls.log" directory)))
         (saved (uiop:getenv "PATH")))
    (unwind-protect
         (progn
           (write-fake-command directory "systemctl" log)
           (write-fake-command directory "dbus-update-activation-environment" log)
           (setf (uiop:getenv "PATH") path)
           (rattoon::restore-display-name nil nil :published-display t)
           (let ((calls (call-log directory)))
             (ok (search "--user unset-environment WAYLAND_DISPLAY DISPLAY" calls)
                 "systemd removes both displays the session did not inherit")
             (ok (null (search "--user set-environment" calls))
                 "nothing is set to a value that was not inherited")
             (ok (null (search "dbus-update-activation-environment" calls))
                 "and the D-Bus environment has no unset operation to call"))
           (rattoon::restore-display-name "wayland-0" ":0")
           (let ((calls (call-log directory)))
             (ok (search "--user set-environment WAYLAND_DISPLAY=wayland-0"
                         calls)
                 "a session that never published X still restores its Wayland display")
             (ok (null (search "DISPLAY=:0" calls))
                 "and leaves DISPLAY alone")))
      (setf (uiop:getenv "PATH") saved)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest publishing-skips-commands-that-are-not-there
  (let* ((directory (make-test-directory))
         (path (string-right-trim "/" directory))
         (saved (uiop:getenv "PATH")))
    (unwind-protect
         (progn
           (setf (uiop:getenv "PATH") path)
           (ok (equal "rattoon-4" (rattoon::publish-display-name "rattoon-4"))
               "a machine with neither command still answers the name")
           (ok (null (call-log directory))
               "and nothing was run"))
      (setf (uiop:getenv "PATH") saved)
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

;;; ---------------------------------------------------------------------------
;;; The control surface documents itself
;;;
;;; Package RATTOON's exports are the API (D14): one path for a binding, a script and the
;;; REPL.  A name a person can call but cannot read about is not an API, so every exported
;;; function answers (DOCUMENTATION ... 'FUNCTION) -- the slot accessors through the
;;; docstrings their classes' files attach, the commands through the registry entry
;;; (COMMANDS) prints.

(defun package-slot-accessors ()
  "Every slot reader and writer of a class named in package RATTOON."
  (let ((accessors '()))
    (do-symbols (symbol :rattoon)
      (let ((class (find-class symbol nil)))
        (when (and class (not (typep class 'sb-mop:built-in-class)))
          (ignore-errors (sb-mop:finalize-inheritance class))
          (dolist (slot (or (ignore-errors (sb-mop:class-direct-slots class)) '()))
            ;; A structure slot definition answers no readers on SBCL, which is why a
            ;; DEFSTRUCT accessor's docstring is attached to the name in its file.
            (dolist (reader (ignore-errors
                              (sb-mop:slot-definition-readers slot)))
              (pushnew reader accessors))
            (dolist (writer (ignore-errors
                              (sb-mop:slot-definition-writers slot)))
              (pushnew writer accessors))))))
    accessors))

(deftest every-exported-function-documents-itself
  (let ((accessors (package-slot-accessors))
        (undocumented '()))
    (do-external-symbols (symbol :rattoon)
      (when (and (fboundp symbol)
                 (not (member symbol accessors))
                 (not (documentation symbol 'function)))
        (push symbol undocumented)))
    (ok (null undocumented)
        (format nil "exported with no docstring: ~{~A~^, ~}"
                (mapcar #'symbol-name undocumented)))))

;;; ---------------------------------------------------------------------------
;;; The stall guard
;;; ---------------------------------------------------------------------------
;;
;; The guard is the only thing that runs when the reactor does not, and it is the only
;; way out of a session whose cycle wedged: the keyboard is grabbed by the process, so a
;; hang is a VT nothing can leave (rattoon/src/session.lisp, "The stall guard").  Its
;; two answers are checked without a process and without a wedged thread: the test
;; supplies ON-STALL instead of the exit, and drives the heartbeat itself.

(deftest a-cycle-moves-the-heartbeat
  (let ((session (make-instance 'rattoon:session :mode :headless :compositor nil)))
    (ok (null (rattoon:session-beat session)) "nothing has cycled yet")
    (let ((first (rattoon:note-cycle session)))
      (ok (numberp first) "a finished cycle is a timestamp")
      (ok (>= (rattoon:note-cycle session) first)
          "the beat does not go backwards"))))

(deftest a-stalled-loop-is-ended-once-and-a-live-one-is-not
  (let* ((session (make-instance 'rattoon:session :mode :headless :compositor nil))
         (fired '()))
    (unwind-protect
         (progn
           (rattoon:start-stall-guard
            session :seconds 0.5
            :on-stall (lambda (session seconds)
                        (declare (ignore session))
                        (push seconds fired)))
           ;; A loop that keeps finishing cycles is not a hang, however slow the cycles
           ;; are: the guard is measuring the gap between two of them.
           (loop repeat 6
                 do (sleep 0.1)
                    (rattoon:note-cycle session))
           (ok (null fired) "a loop that finishes cycles is left alone")
           ;; Nothing moves the beat now, so the answer comes within the limit plus one
           ;; turn of the guard's quarter-second check.
           (let ((deadline (+ (get-internal-real-time)
                              (* 5 internal-time-units-per-second))))
             (loop while (and (null fired) (< (get-internal-real-time) deadline))
                   do (sleep 0.02)))
           (ok (= 1 (length fired)) "a stalled loop is reported exactly once")
           (ok (and (first fired) (>= (first fired) 0.5))
               "the report carries how long the loop was silent"))
      (rattoon:stop-stall-guard session))))

(deftest the-stall-guard-reports-a-stalled-worker-once-without-stopping-main
  (let* ((session (make-instance 'rattoon:session :mode :headless :compositor nil))
         (fired '())
         (worker nil))
    (unwind-protect
         (progn
           (setf worker
                 (wayland.test.thread-harness:start-scripted-worker
                  "rattoon-input-stall-test"
                  (lambda (worker)
                    (wayland.test.thread-harness:scripted-worker-point worker :parked))
                  :kind :input))
           (ok (wayland.test.thread-harness:scripted-worker-wait-point worker :parked))
           (rattoon:start-stall-guard
            session :seconds 5.0 :worker-seconds 0.3
            :on-worker-stall
            (lambda (entry seconds)
              (push (list (wayland.thread:thread-entry-name entry) seconds) fired)))
           (let ((deadline (+ (get-internal-real-time)
                              (* 3 internal-time-units-per-second))))
             (loop while (and (null fired) (< (get-internal-real-time) deadline))
                   do (rattoon:note-cycle session)
                      (sleep 0.05)))
           (ok (= 1 (length fired))
               "a worker that misses its heartbeat while main is healthy is reported")
           (ok (string= "rattoon-input-stall-test" (first (first fired))))
           (ok (and (second (first fired)) (>= (second (first fired)) 0.3)))
           (loop repeat 8
                 do (rattoon:note-cycle session)
                    (sleep 0.05))
           (ok (= 1 (length fired)) "one stalled worker is reported once")
           (ok (not (null (rattoon::session-stall-guard session)))
               "the guard keeps watching without ending the session"))
      (rattoon:stop-stall-guard session)
      (when worker
        (ignore-errors
          (wayland.test.thread-harness:scripted-worker-resume worker))
        (ignore-errors
          (wayland.test.thread-harness:scripted-worker-join worker :timeout 1.0))
        (ignore-errors
          (wayland.thread:unregister-thread
           (wayland.test.thread-harness:scripted-worker-entry worker)))))))

(deftest the-stall-guard-leaves-a-heartbeating-worker-alone
  (let* ((session (make-instance 'rattoon:session :mode :headless :compositor nil))
         (fired '())
         (stop nil)
         (entry nil))
    (unwind-protect
         (progn
           (setf entry
                 (wayland.thread:start-thread
                  "rattoon-input-live-test"
                  (lambda (entry)
                    (loop until stop
                          do (wayland.thread:touch-thread entry)
                             (sleep 0.05)))
                  :kind :input))
           (rattoon:start-stall-guard
            session :seconds 5.0 :worker-seconds 0.25
            :on-worker-stall (lambda (entry seconds)
                               (declare (ignore entry))
                               (push seconds fired)))
           (loop repeat 12
                 do (rattoon:note-cycle session)
                    (sleep 0.05))
           (ok (null fired) "a worker beating inside its limit is left alone"))
      (rattoon:stop-stall-guard session)
      (setf stop t)
      (when entry
        (ignore-errors (wayland.thread:join-thread entry :timeout 1.0))
        (ignore-errors (wayland.thread:unregister-thread entry))))))

(deftest a-stalled-input-worker-asks-main-to-stop-cleanly
  (with-rattoon (compositor :width 320 :height 240)
    (let ((worker nil))
      (unwind-protect
           (progn
             (setf worker
                   (wayland.test.thread-harness:start-scripted-worker
                    "rattoon-input-stop-test"
                    (lambda (worker)
                      (wayland.test.thread-harness:scripted-worker-point worker :parked))
                    :kind :input))
             (ok (wayland.test.thread-harness:scripted-worker-wait-point worker :parked))
             (rattoon::handle-worker-stall
              rattoon:*session*
              (wayland.test.thread-harness:scripted-worker-entry worker)
              1.5)
             (ok (wayland.reactor:stopped-p
                  (srv:display-reactor (cf:compositor-display compositor)))
                 "the session loop is asked to stop rather than run without input"))
        (when worker
          (ignore-errors
            (wayland.test.thread-harness:scripted-worker-resume worker))
          (ignore-errors
            (wayland.test.thread-harness:scripted-worker-join worker :timeout 1.0))
          (ignore-errors
            (wayland.thread:unregister-thread
             (wayland.test.thread-harness:scripted-worker-entry worker))))))))

;;; ---------------------------------------------------------------------------
;;; A client that does not take the size it was given
;;; ---------------------------------------------------------------------------
;;
;; The configure that arrives with a map is the one a client is least likely to take:
;; Firefox, given a size that is nearly the output's width, keeps the window it started
;; with and shows no sign of it until something else asks (D241).  The compositor asks
;; again on the commit that disagrees, and exactly once per size, so a client clamped by
;; its own maximum is not fought over every frame.

(deftest a-disagreeing-commit-is-asked-once-and-a-taken-size-is-not
  (with-rattoon (compositor :width 800 :height 600)
    (multiple-value-bind (surface node toplevel shell)
        (fake-window compositor :width 200 :height 150 :app-id "a-client")
      (declare (ignore node))
      ;; The map's own layout asks for the slot, and the idle sends it.
      (run-idles compositor)
      (let ((asked-width (srv:xdg-toplevel-configure-width toplevel))
            (asked-height (srv:xdg-toplevel-configure-height toplevel)))
        (ok (and (plusp asked-width) (plusp asked-height))
            "the window was asked for its slot's size")
        (let ((asked (length (recording-toplevel-configures toplevel))))
          ;; The client answers with a window one pixel narrower, which is the shape of
          ;; the bug: a client that took the height and not the width of what it was
          ;; given.
          (setf (srv:xdg-surface-window-geometry shell)
                (list 0 0 (1- asked-width) asked-height))
          (cf:on-surface-commit compositor surface)
          (run-idles compositor)
          (ok (= (1+ asked) (length (recording-toplevel-configures toplevel)))
              "a commit smaller than the slot asks for the slot again")
          ;; The client answers the same way again.  One repeat is the whole policy: a
          ;; client whose maximum is smaller than its slot would otherwise be asked on
          ;; every frame.
          (cf:on-surface-commit compositor surface)
          (run-idles compositor)
          (ok (= (1+ asked) (length (recording-toplevel-configures toplevel)))
              "the repeat is not repeated")
          ;; And a client that took what it was given is left alone.
          (setf (srv:xdg-surface-window-geometry shell)
                (list 0 0 asked-width asked-height))
          (let ((settled (length (recording-toplevel-configures toplevel))))
            (cf:on-surface-commit compositor surface)
            (run-idles compositor)
            (ok (= settled (length (recording-toplevel-configures toplevel)))
                "a client that took its size is not asked again")))))))

;;; ---------------------------------------------------------------------------
;;; Motion: curves, event tables, window transitions and drag physics (D252)
;;; ---------------------------------------------------------------------------

(deftest animation-curves-cover-bezier-springs-and-named-curves
  (let ((linear (rattoon::resolve-animation-curve :linear))
        (bezier (rattoon::resolve-animation-curve '(0.25 0.1 0.25 1.0)))
        (spring (rattoon::resolve-animation-curve '(:spring 1.0 900.0)))
        (elastic (rattoon::resolve-animation-curve :elastic)))
    (ok (= 0.4d0 (funcall (rattoon::animation-curve-function linear) 0.4d0))
        "a linear curve is the identity")
    (ok (= 0d0 (funcall (rattoon::animation-curve-function bezier) 0d0))
        "a Bezier starts at zero")
    (ok (= 1d0 (funcall (rattoon::animation-curve-function bezier) 1d0))
        "and ends at one")
    (ok (< (funcall (rattoon::animation-curve-function bezier) 0.25d0)
           (funcall (rattoon::animation-curve-function bezier) 0.75d0))
        "and rises between them")
    (ok (rattoon::animation-curve-spring-p spring)
        "a spring is marked as its own timeline")
    (ok (< (abs (- (rattoon::spring-value-at 1.0d0 900.0d0 0.5d0) 1d0)) 0.01d0)
        "a critically damped spring reaches its target without overshoot")
    (ok (> (rattoon::spring-value-at 0.25d0 700.0d0 0.15d0) 1.0d0)
        "an underdamped spring overshoots")
    (ok (rattoon::animation-curve-spring-p elastic)
        "the built-in elastic curve is a spring")
    (ok (rattoon::animation-curve-p
         (progn (rattoon:define-curve :test-curve '(0 0 1 1))
                (rattoon::resolve-animation-curve :test-curve)))
        "a named curve resolves by its registered name")
    (rattoon::clear-custom-curves)
    (ok (signals (rattoon::resolve-animation-curve :test-curve))
        "clearing the registry forgets the name")
    (ok (signals (rattoon::resolve-animation-curve :no-such-curve))
        "an unknown curve is refused")))

(deftest animation-event-tables-are-configured-independently
  (with-rattoon (compositor :width 400 :height 300)
    (apply-rule-config compositor
                       "(set-animations :enabled t :duration 0.2 :curve :linear
                          :windows-in '(:enabled t :duration 0.3 :curve :ease-out
                                        :style :popin :scale 0.4)
                          :workspaces '(:enabled nil :style :slide)
                          :windows-drag '(:physics t :stiffness 0 :damping 999))")
    (ok (rattoon::animation-settings-enabled
         (rattoon::animation-settings-of compositor)))
    (ok (< (abs (- 0.2d0 (rattoon::animation-settings-duration
                          (rattoon::animation-settings-of compositor))))
           1d-5))
    (ok (eq :linear (rattoon::animation-settings-curve
                     (rattoon::animation-settings-of compositor))))
    (multiple-value-bind (active duration curve)
        (rattoon::event-animation-timing compositor :windows-in)
      (ok active)
      (ok (< (abs (- 0.3d0 duration)) 1d-5)
          "the event overrides the top-level duration")
      (ok (eq :ease-out (rattoon::animation-event-curve
                         (rattoon::animation-event-settings compositor :windows-in))))
      (ok curve "the event's curve resolves")
      (ok (eq :popin (rattoon::event-style compositor :windows-in)))
      (ok (< (abs (- 0.4d0 (rattoon::event-scale compositor :windows-in))) 1d-5)))
    (ok (not (nth-value 0 (rattoon::event-animation-timing compositor :workspaces)))
        "an event can switch its own transition off")
    (ok (eq :slide (rattoon::event-style compositor :workspaces)))
    (let ((drag (rattoon::animation-event-settings compositor :windows-drag)))
      (ok (rattoon::animation-event-physics drag) "drag physics is switched on")
      (ok (= 1d0 (rattoon::animation-event-stiffness drag))
          "a below-range stiffness is clamped to its floor")
      (ok (= 100d0 (rattoon::animation-event-damping drag))
          "an above-range damping is clamped to its ceiling"))
    (rattoon::begin-configuration compositor)
    (let ((settings (rattoon::animation-settings-of compositor)))
      (ok (rattoon::animation-settings-enabled settings) "a reload leaves the master on")
      (ok (zerop (rattoon::animation-settings-duration settings))
          "and resets the default duration to instant")
      (ok (eq :ease-out-cubic (rattoon::animation-settings-curve settings))
          "and the default curve"))))

(deftest a-new-window-popin-opens-from-a-scaled-transparent-state
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(set-animations :windows-in '(:style :popin :scale 0.5
                                             :duration 0.2 :curve :linear))")
        (multiple-value-bind (surface node) (fake-window compositor :title "one")
          (declare (ignore surface))
          (let ((start-x (scene:node-x node))
                (start-y (scene:node-y node)))
            (ok (= 0d0 (scene:node-opacity node))
                "the window starts transparent")
            (ok (< (scene:node-scale-x node) 0.6d0)
                "and scaled down from its slot")
            (ok (not (= start-x 0))
                "the popin is centred rather than anchored at its top-left")
            (ok (= (scene:node-scale-x node) (scene:node-scale-y node))
                "both axes scale together")
            (setf now 0.1d0)
            (rattoon::tick-animations compositor :now now)
            (ok (< (abs (- (scene:node-opacity node) 0.5d0)) 1d-5)
                "half way the fade is half done")
            (ok (< 0.5d0 (scene:node-scale-x node) 1d0)
                "and the window is growing back")
            (setf now 0.3d0)
            (rattoon::tick-animations compositor :now now)
            (ok (= 1d0 (scene:node-opacity node)) "the transition ends opaque")
            (ok (= 1d0 (scene:node-scale-x node))
                "at its full size")
            (ok (= 0 (scene:node-x node))
                "and at the slot the layout gave it")
            (ok (= 0 (scene:node-y node)))
            (ok (not (= start-x (scene:node-x node)))
                "returned from its popin offset")
            (ok (not (= start-y (scene:node-y node))))))))))

(deftest moving-a-window-animates-between-its-old-and-new-slots
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first node1) (fake-window compositor :title "one")
          (declare (ignore first node1))
          (multiple-value-bind (second node2) (fake-window compositor :title "two")
            (declare (ignore second))
            (apply-rule-config compositor
                               "(set-animations :windows-move '(:duration 0.2 :curve :linear)
                                               :windows-resize '(:enabled nil))")
            (let* ((group (rattoon:current-workspace compositor))
                   (old-x (scene:node-x node2)))
              (setf (rattoon:workspace-layout-setting group :master-ratio) 0.35d0)
              (rattoon:apply-layout compositor)
              (ok (= old-x (scene:node-x node2))
                  "the transition starts from the old slot")
              (setf now 0.1d0)
              (rattoon::tick-animations compositor :now now)
              (let ((mid-x (scene:node-x node2)))
                (ok (= 1d0 (scene:node-scale-x node2))
                    "with resizing disabled the frame keeps its new width")
                (setf now 0.3d0)
                (rattoon::tick-animations compositor :now now)
                (ok (not (= mid-x (scene:node-x node2)))
                    "the halfway position differs from the final one")
                (ok (or (< old-x mid-x (scene:node-x node2))
                        (> old-x mid-x (scene:node-x node2)))
                    "the halfway position lies between the old and new slots")))))))))

(deftest resizing-a-window-stretches-its-frame-between-sizes
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first node1) (fake-window compositor :title "one")
          (declare (ignore first))
          (fake-window compositor :title "two")
          (apply-rule-config compositor
                             "(set-animations :windows-move '(:enabled nil)
                                             :windows-resize '(:duration 0.2 :curve :linear))")
          (let ((group (rattoon:current-workspace compositor)))
            (setf (rattoon:workspace-layout-setting group :master-ratio) 0.35d0)
            (rattoon:apply-layout compositor)
            (ok (= 1d0 (scene:node-scale-x node1))
                "the client's own pixels are not stretched by a resize animation")
            (ok (scene:node-clip-rect node1)
                "the client is clipped to the animating content rectangle")
            (setf now 0.1d0)
            (rattoon::tick-animations compositor :now now)
            (ok (= 1d0 (scene:node-scale-x node1))
                "still unstretched half way")
            (let ((clip (scene:node-clip-rect node1)))
              (ok (and clip (< 0 (third clip)))
                  "the clip is still a live content rectangle"))
            (setf now 0.3d0)
            (rattoon::tick-animations compositor :now now)
            (ok (null (scene:node-clip-rect node1))
                "and the clip is released when the animation settles")
            (ok (= 1d0 (scene:node-scale-x node1)))))))))

(deftest cancelling-an-animation-matches-list-keys-by-value
  ;; List keys such as `(:BORDER FRAME)` are built fresh at every call, so a cancel
  ;; has to compare the key's contents rather than the cons itself.  Missing that leaves
  ;; the old animation running beside its replacement, and its later finish restores a
  ;; stale state over the new one (D254).
  (with-rattoon (compositor)
    (let ((finished nil))
      (let ((key (list :probe 7)))
        (ok (rattoon::start-animation compositor
                                      :key key
                                      :duration 1d0
                                      :curve :linear
                                      :update (lambda (progress) (declare (ignore progress)))
                                      :finish (lambda () (setf finished t)))
            "the animation starts")
        (ok (rattoon::cancel-animation compositor (copy-list key))
          "a fresh equal key cancels it")
        (ok finished "and its finish restores the scene")
        (ok (null (rattoon::compositor-animations compositor))
            "with the animation removed from the clock")))))

(deftest a-client-commit-during-a-resize-animation-refreshes-its-geometry-clip
  ;; A layout animation owns the client's visual position and clip, so ON-SURFACE-COMMIT
  ;; skips the position resync.  The client's window-geometry clip is a different
  ;; thing: it changes with the buffer the client commits in answer to the resize
  ;; configure.  Left stale, the new wider buffer is clipped to the old width forever --
  ;; a stack terminal that got wider showed its old width with frame background beside
  ;; it (D254).
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (surface node toplevel shell)
            (fake-window compositor :width 400 :height 300 :title "one")
          (declare (ignore node toplevel))
          (fake-window compositor :width 400 :height 300 :title "two")
          (setf (srv:xdg-surface-window-geometry shell) (list 0 0 400 300))
          (apply-rule-config compositor
                             "(set-animations :windows-move '(:enabled nil)
                                             :windows-resize '(:duration 0.2 :curve :linear))")
          (let ((group (rattoon:current-workspace compositor)))
            (rattoon:apply-layout compositor)
            (setf (rattoon:workspace-layout-setting group :master-ratio) 0.35d0)
            (rattoon:apply-layout compositor)
            (let* ((frame (rattoon:window-frame surface compositor))
                   (rect (rest (find frame
                                     (rattoon:workspace-frame-rects group 0 0 800 600)
                                     :key #'first :test #'eq))))
              (destructuring-bind (frame-x frame-y frame-width frame-height) rect
                (multiple-value-bind (content-x content-y new-width new-height)
                    (rattoon::frame-content-rect
                     (rattoon::frame-drawing-decoration frame)
                     frame-x frame-y frame-width frame-height)
                  (declare (ignore content-x content-y))
                  (ok (not (= new-width 400))
                      "the layout gave the frame a new content width")
                  ;; The client answers the configure with a buffer of its new slot.
                  (setf (srv:surface-current-buffer surface)
                        (make-mapped-buffer new-width new-height)
                        (srv:xdg-surface-window-geometry shell)
                        (list 0 0 new-width new-height))
                  (cf:on-surface-commit compositor surface)
                  (ok (equal (list 0 0 new-width new-height)
                             (scene:buffer-node-clip (cf:surface-scene-node surface)))
                      "the geometry clip follows the client's new window geometry")
                  (setf now 0.3d0)
                  (rattoon::tick-animations compositor :now now)
                  (ok (null (scene:node-clip-rect (cf:surface-scene-node surface)))
                      "and the animation releases its own clip when it settles"))))))))))

(deftest a-new-layout-animation-cancels-the-one-it-replaces
  ;; Two layout changes inside one transition's settle time must not leave both
  ;; timelines running: the old one ends earlier, and the second would restore a clip
  ;; it captured while the first was still painting (D254).
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first node1) (fake-window compositor :title "one")
          (declare (ignore first))
          (fake-window compositor :title "two")
          (apply-rule-config compositor
                             "(set-animations :windows-move '(:enabled nil)
                                             :windows-resize '(:duration 0.2 :curve :linear))")
          (let* ((group (rattoon:current-workspace compositor))
                 (frame (rattoon:window-frame first compositor)))
            (setf (rattoon:workspace-layout-setting group :master-ratio) 0.35d0)
            (rattoon:apply-layout compositor)
            (setf now 0.1d0)
            (rattoon::tick-animations compositor :now now)
            (setf (rattoon:workspace-layout-setting group :master-ratio) 0.45d0)
            (rattoon:apply-layout compositor)
            (ok (= 1 (count-if (lambda (animation)
                                 (equal (rattoon::animation-key animation)
                                        (list :layout-frame frame)))
                               (rattoon::compositor-animations compositor)))
                "the second layout change replaces the frame's animation")
            (setf now 0.25d0)
            (rattoon::tick-animations compositor :now now)
            (setf now 0.4d0)
            (rattoon::tick-animations compositor :now now)
            (ok (null (scene:node-clip-rect node1))
                "the client's clip is released once the last animation settles")))))))

(deftest unfocused-windows-are-shaded-and-focus-fades-the-shade
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first surface1) (fake-window compositor :title "one")
          (declare (ignore surface1))
          (fake-window compositor :title "two")
          (apply-rule-config compositor
                             "(set-animations :dim-unfocused '(:dim 0.3 :duration 0.2
                                                              :curve :linear)
                                              :border '(:enabled nil))")
          (rattoon:apply-layout compositor)
          (let* ((frame1 (rattoon:window-frame first compositor))
                 (nodes1 (rattoon:frame-decoration-nodes frame1))
                 (shade1 (rattoon::frame-decoration-nodes-shade nodes1)))
            (ok shade1 "the frame has a shade node")
            (ok (scene:node-visible-p shade1) "an unfocused window's shade is shown")
            (ok (<= 75 (ldb (byte 8 24) (scene:rect-node-color shade1)) 78)
                "the shade has the configured dim")
            (ok (= 0d0 (scene:node-opacity shade1))
                "the fade starts at zero")
            (setf now 0.1d0)
            (rattoon::tick-animations compositor :now now)
            (ok (< (abs (- (scene:node-opacity shade1) 0.5d0)) 1d-5)
                "half way the shade is half faded in")
            (setf now 0.3d0)
            (rattoon::tick-animations compositor :now now)
            (ok (= 1d0 (scene:node-opacity shade1))
                "and settles at full dim")
            (rattoon:focus-window :direction :next :compositor compositor)
            (setf now 0.4d0)
            (rattoon::tick-animations compositor :now now)
            (ok (< (scene:node-opacity shade1) 1d0)
                "focusing the window fades its shade out")))))))

(deftest a-window-rule-opacity-fades-in
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"dialog\" :opacity 0.5)
                            (set-animations :windows-opacity '(:duration 0.2 :curve :linear))")
        (multiple-value-bind (surface node) (fake-window compositor :app-id "dialog")
          (declare (ignore surface))
          (ok (= 1d0 (scene:node-opacity node))
              "the fade starts from the current appearance")
          (setf now 0.1d0)
          (rattoon::tick-animations compositor :now now)
          (ok (< (abs (- (scene:node-opacity node) 0.75d0)) 1d-5)
              "half way the window is half faded")
          (setf now 0.3d0)
          (rattoon::tick-animations compositor :now now)
          (ok (< (abs (- (scene:node-opacity node) 0.5d0)) 1d-5)
              "and settles at the rule's opacity"))))))

(deftest minimizing-a-floating-window-shrinks-and-fades-it
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"dialog\" :float t)
                            (set-animations :windows-minimize '(:scale 0.5 :duration 0.2
                                                               :curve :linear))")
        (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
          (declare (ignore frame))
          (let ((node (cf:surface-scene-node surface)))
            (rattoon:minimize-window surface compositor)
            (ok (scene:node-visible-p node)
                "the minimizing window stays visible while it fades")
            (ok (= 1d0 (scene:node-opacity node))
                "starting fully opaque")
            (setf now 0.1d0)
            (rattoon::tick-animations compositor :now now)
            (ok (< (abs (- (scene:node-opacity node) 0.5d0)) 1d-5)
                "half way it is half faded")
            (ok (< (scene:node-scale-x node) 1d0)
                "and shrinking")
            (setf now 0.3d0)
            (rattoon::tick-animations compositor :now now)
            (ok (not (scene:node-visible-p node))
                "when the transition ends the window is hidden")
            (ok (eq surface (rattoon:unminimize-window :window surface
                                                       :compositor compositor))
                "it can be restored")
            (ok (scene:node-visible-p node) "the restore shows it again")
            (setf now 0.4d0)
            (rattoon::tick-animations compositor :now now)
            (ok (< (scene:node-opacity node) 1d0)
                "playing the timeline back from a faded state")
            (setf now 0.6d0)
            (rattoon::tick-animations compositor :now now)
            (ok (= 1d0 (scene:node-opacity node))
                "and settling at full opacity")
            (ok (= 1d0 (scene:node-scale-x node)))))))))

(deftest a-closing-window-fades-out-before-its-nodes-are-removed
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (surface node) (fake-window compositor :title "one")
          (apply-rule-config compositor
                             "(set-animations :windows-out '(:style :fade :duration 0.2
                                             :curve :linear))")
          (cf:on-surface-pruned compositor surface)
          (ok (null (cf:surface-scene-node surface))
              "the animation takes the client node over from the surface")
          (ok (scene:node-parent node) "and keeps it in the scene")
          (ok (= 1d0 (scene:node-opacity node)) "starting fully visible")
          (setf now 0.1d0)
          (rattoon::tick-animations compositor :now now)
          (ok (< (abs (- (scene:node-opacity node) 0.5d0)) 1d-5)
              "half way it is half faded")
          (setf now 0.3d0)
          (rattoon::tick-animations compositor :now now)
          (ok (null (scene:node-parent node))
              "when the transition ends the node is removed"))))))

(deftest the-scratchpad-shows-a-dimmed-backdrop-which-fades
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(set-animations :scratchpad '(:dim 0.5 :blur t :duration 0.2
                                                         :curve :linear))")
        (multiple-value-bind (surface) (fake-window compositor :title "palette")
          (rattoon:move-window-to-scratchpad compositor)
          (rattoon:scratchpad-toggle compositor)
          (let ((backdrop (rattoon::compositor-scratchpad-dim compositor)))
            (ok backdrop "showing the scratchpad creates a backdrop")
            (ok (= (round (* 255 0.5d0))
                   (ldb (byte 8 24) (scene:rect-node-color backdrop)))
                "with the configured dim")
            (ok (plusp (scene:rect-node-blur backdrop))
                "and blur when asked")
            (ok (= 0d0 (scene:node-opacity backdrop))
                "the backdrop fades in from transparent")
            (setf now 0.1d0)
            (rattoon::tick-animations compositor :now now)
            (ok (< (abs (- (scene:node-opacity backdrop) 0.5d0)) 1d-5)
                "half way it is half faded in")
            (setf now 0.3d0)
            (rattoon::tick-animations compositor :now now)
            (ok (= 1d0 (scene:node-opacity backdrop)))
            (rattoon:scratchpad-toggle compositor)
            (ok (rattoon::compositor-scratchpad-dim compositor)
                "hiding fades the backdrop out rather than dropping it at once")
            (setf now 0.6d0)
            (rattoon::tick-animations compositor :now now)
            (ok (null (rattoon::compositor-scratchpad-dim compositor))
                "and removes it when the fade ends")))))))

(deftest a-clients-rounded-clip-follows-the-frames-decoration
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 2 :radius 8 :bar :always
                                        :bar-height 20)")
    (multiple-value-bind (surface) (fake-window compositor :title "rounded")
      (rattoon:apply-layout compositor)
      (let ((node (cf:surface-scene-node surface)))
        (ok (equal '(0 0 6 6) (scene:buffer-node-clip-radii node))
            "a top bar leaves only the bottom client corners rounded")
        (apply-rule-config compositor
                           "(set-decoration :border-width 2 :radius 8 :bar :always
                                            :bar-height 20 :bar-position :bottom)")
        (ok (equal '(6 6 0 0) (scene:buffer-node-clip-radii node))
            "a bottom bar rounds the top corners instead")
        (apply-rule-config compositor
                           "(set-decoration :border-width 2 :radius 8 :bar :never)")
        (ok (equal '(6 6 6 6) (scene:buffer-node-clip-radii node))
            "with no bar all four client corners follow the inner border radius")
        (apply-rule-config compositor
                           "(set-decoration :border-width 2 :radius 0 :bar :always
                                            :bar-height 20)")
        (ok (null (scene:buffer-node-clip-radii node))
            "a square frame leaves the client's clip square")))))

(deftest dragging-with-physics-deforms-the-window-and-settles
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(add-window-rule :app-id \"dialog\" :float t)
                            (set-animations :windows-drag '(:physics t :stiffness 36.0
                                                              :damping 6.5 :coupling 100.0
                                                              :pointer-response 2.0
                                                              :max-displacement-px 200.0
                                                              :settle-after-pause-s 0.25))")
        (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
          (let ((node (cf:surface-scene-node surface))
                (root (scene:scene-root (cf:compositor-scene compositor)))
                (background (rattoon::frame-decoration-nodes-background
                             (rattoon::frame-decoration-nodes frame)))
                (border (rattoon::frame-decoration-nodes-border
                         (rattoon::frame-decoration-nodes frame))))
            (cf:inject-key compositor "Super_L" :pressed)
            (cf:inject-pointer-motion compositor 400 300)
            (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
                "the press starts the physics drag")
            (cf:inject-pointer-motion compositor 450 325)
            (ok (not (scene:node-visible-p node))
                "the live client node is replaced by the deformed tiles")
            (let ((pictures (remove-if-not (lambda (child)
                                              (typep child 'scene:snapshot-node))
                                            (scene:node-children root))))
              (ok (= 1 (length pictures))
                  "one snapshot node is drawn for the warped sheet")
              (let ((children (scene:node-children root)))
                (ok (> (position (first pictures) children)
                       (position background children))
                    "the snapshot stays above the frame's background after the drag motion"))
              (ok (scene:node-mesh (first pictures))
                  "the picture carries a mesh")
              (ok (and (scene:node-mesh background) (scene:node-mesh border))
                  "the frame's background and border carry meshes too")
              (setf now (/ 1d0 60d0))
              (rattoon::tick-animations compositor :now now)
              (flet ((deformed-p (node)
                       (let ((mesh (scene:node-mesh node)))
                         (and mesh
                              (some (lambda (index)
                                      (let ((point (elt (scene:mesh-points mesh) index)))
                                        (or (not (= 0 (first point)))
                                            (not (= 0 (second point))))))
                                    '(0 1 2 3))))))
                (ok (deformed-p (first pictures))
                    "the lattice deformation moves the picture's mesh points off their rest grid")
                (ok (deformed-p background)
                    "and the frame background deforms with the client")
                (ok (deformed-p border)
                    "and so does its border")))
            (cf:inject-pointer-button compositor :left :released)
            (cf:inject-key compositor "Super_L" :released)
            (ok (null (cf:compositor-grab compositor)) "the release ends the drag")
            (loop for frame-index from 1 to 240
                  do (setf now (* frame-index (/ 1d0 60d0)))
                     (rattoon::tick-animations compositor :now now)
                     (unless (rattoon::compositor-animations compositor)
                       (return)))
            (ok (null (rattoon::compositor-animations compositor))
                "the sheet settles after release")
            (ok (scene:node-visible-p node)
                "and the live client node is shown again")
            (ok (null (remove-if-not (lambda (child)
                                       (typep child 'scene:snapshot-node))
                                     (scene:node-children root)))
                "with the snapshot tiles removed")
            (ok (null (scene:node-mesh background))
                "and the frame chrome's temporary meshes removed")
            (ok (null (scene:node-mesh border))
                "including the border's")))))))

;;; ---------------------------------------------------------------------------
;;; Named shader effects in transitions
;;; ---------------------------------------------------------------------------

(deftest named-effects-are-validated-configured-and-cleared-on-reload
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(define-effect :test-glow
                          :pixel (lambda (u v progress width height)
                                   (declare (ignore progress width height))
                                   (values u v)))
                        (set-animations :windows-in '(:effect :test-glow :duration 0.2
                                                       :curve :linear))")
    (ok (cf.render:find-effect :test-glow)
        "a configuration can define an effect by name")
    (ok (eq :test-glow (rattoon::event-effect compositor :windows-in))
        "and a transition table can name it")
    (ok (signals (rattoon:set-animations :windows-out '(:effect :no-such-effect)))
        "an unknown effect is refused rather than silently ignored")
    (ok (find :test-glow
              (getf (rattoon:animation-settings-summary compositor) :events)
              :key (lambda (plist) (getf plist :effect)))
        "the summary reports the configured effect")
    (rattoon::begin-configuration compositor)
    (ok (null (cf.render:find-effect :test-glow))
        "a reload clears the effect the file registered")
    (ok (cf.render:find-effect :wave)
        "leaving the shipped presets available")
    (ok (null (rattoon::event-effect compositor :windows-in))
        "and resets the event table")))

(deftest a-window-open-effect-fades-to-identity
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (apply-rule-config compositor
                           "(set-animations :windows-in '(:style :fade :effect :wave
                                                          :duration 0.2 :curve :linear))")
        (multiple-value-bind (surface node) (fake-window compositor :title "one")
          (declare (ignore surface))
          (ok (eq :wave (scene:node-effect node))
              "the opening window starts with the configured effect")
          (ok (= 1d0 (scene:node-effect-progress node))
              "at full strength")
          (setf now 0.1d0)
          (rattoon::tick-animations compositor :now now)
          (ok (< (abs (- (scene:node-effect-progress node) 0.5d0)) 1d-5)
              "half way the effect is half strength")
          (setf now 0.3d0)
          (rattoon::tick-animations compositor :now now)
          (ok (null (scene:node-effect node))
              "when the transition ends the effect is removed")
          (ok (= 1d0 (scene:node-effect-progress node))
              "and the progress restored to the default"))))))

(deftest a-workspace-effect-fades-across-the-switch
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let ((now 0d0))
      (let ((rattoon::*animation-clock* (lambda () now)))
        (multiple-value-bind (first node1) (fake-window compositor :title "one")
          (multiple-value-bind (second node2) (fake-window compositor :title "two")
            (declare (ignore first))
            (let* ((region (rattoon:focused-output compositor))
                   (one (rattoon:current-workspace compositor))
                   (two (rattoon:output-workspace region "2")))
              (rattoon:assign-client :client second
                                     :workspace two :focus nil
                                     :compositor compositor)
              (rattoon:switch-workspace one :compositor compositor)
              (apply-rule-config compositor
                                 "(set-animations :workspace-duration 0.2 :curve :linear
                                                  :workspaces '(:style :fade :effect :ripple))")
              (rattoon:switch-workspace two :compositor compositor)
              (ok (eq :ripple (scene:node-effect node1))
                  "both groups start with the configured effect")
              (ok (eq :ripple (scene:node-effect node2)))
              (ok (= 1d0 (scene:node-effect-progress node1)))
              (setf now 0.1d0)
              (rattoon::tick-animations compositor :now now)
              (ok (< (abs (- (scene:node-effect-progress node1) 0.5d0)) 1d-5)
                  "half way the effect has faded half way")
              (setf now 0.3d0)
              (rattoon::tick-animations compositor :now now)
              (ok (null (scene:node-effect node1))
                  "when the switch ends the effect is cleared")
              (ok (null (scene:node-effect node2))))))))))


;;; ---------------------------------------------------------------------------
;;; State dumps and crash reports
;;;
;;; A compositor that ends with an unhandled condition should leave more than a
;;; line on a terminal; these tests pin the state dump, the report contents and
;;; the loop's automatic report on the way out.

(deftest a-state-dump-includes-clients-outputs-and-surfaces
  (with-rattoon (compositor :width 320 :height 240)
    (let* ((display (cf:compositor-display compositor))
           (peer (wayland.ffi:connect-unix-socket (srv:display-socket-path display))))
      (unwind-protect
           (progn
             (srv:run-once display :timeout 0)
             (let ((text (with-output-to-string (stream)
                           (cf:dump-state compositor stream))))
               (ok (search "compositor: RATTOON-COMPOSITOR" text)
                   "the dump names the compositor class")
               (ok (search "display " text) "and includes the server display")
               (ok (search "client " text) "and its connected clients")
               (ok (search "output output-1:" text)
                   "and each output with its geometry")
               (ok (search "surfaces:" text) "and the surface count")
               (ok (search "threads:" text)
                   "and the thread registry")
               (ok (search "workers:" text)
                   "and the per-worker diagnostics section")))
        (ignore-errors (wayland.ffi:close-fd peer))
        (srv:run-once display :timeout 0)))))

(deftest a-crash-report-carries-condition-reason-backtrace-and-state
  (let ((directory (make-test-directory)))
    (unwind-protect
         (with-rattoon (compositor :width 320 :height 240)
           (let ((target (merge-pathnames "crashes/" directory)))
             (let ((path (rattoon:write-crash-report
                          compositor "synthetic failure"
                          :reason "unit test"
                          :backtrace (format nil "frame one~%frame two")
                          :directory target)))
               (ok (pathnamep path) "a report path is returned")
               (ok (probe-file path) "and the report exists")
               (let ((text (uiop:read-file-string path)))
                 (ok (search "reason: unit test" text)
                     "the report carries the reason")
                 (ok (search "condition: synthetic failure" text)
                     "and the condition")
                 (ok (search "frame one" text)
                     "and the captured backtrace")
                 (ok (search "compositor: RATTOON-COMPOSITOR" text)
                     "and the framework state dump")
                 (ok (search "output output-1:" text)
                     "which includes the outputs")
                 (ok (search "threads:" text)
                     "and the thread registry")))))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest a-session-loop-error-writes-a-crash-report-and-resignals
  (let ((directory (make-test-directory)))
    (unwind-protect
         (let ((rattoon:*crash-report-directory*
                 (merge-pathnames "crashes/" directory)))
           (with-rattoon (compositor :width 320 :height 240)
             (let ((session rattoon:*session*)
                   (display (cf:compositor-display compositor)))
               (srv:close-display display)
               (ok (signals (rattoon:run session :timeout 0.01) 'error)
                   "the failed cycle is signalled again")
               (let ((reports (directory (merge-pathnames "*.txt"
                                                          (merge-pathnames "crashes/" directory)))))
                 (ok (= 1 (length reports)) "exactly one crash report was written")
                 (let ((text (uiop:read-file-string (first reports))))
                   (ok (search "reason: unhandled error in the session loop" text)
                       "the report names the session loop")
                   (ok (search "compositor: RATTOON-COMPOSITOR" text)
                       "and includes the state dump"))))))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

;;; ---------------------------------------------------------------------------
;;; Global layout policy (D313)
;;; ---------------------------------------------------------------------------

(deftest layout-struts-inset-the-usable-area
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-default-layout :master :struts '(:left 10 :top 20 :right 30 :bottom 40))")
    (ok (equal '(10 20 760 540)
               (rattoon:output-layout-area (rattoon:focused-output compositor)))
        "positive struts inset the region on every edge")
    (apply-rule-config compositor
                       "(set-default-layout :master :struts '(:left -5))")
    (ok (equal '(-5 0 805 600)
               (rattoon:output-layout-area (rattoon:focused-output compositor)))
        "a negative strut lets the layout extend past the output edge")))

(deftest layout-struts-reserve-space-inside-layer-exclusive-zones
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (add-fake-layer-surface compositor :zone 30)
    (cf:arrange-layer-surfaces compositor)
    (apply-rule-config compositor
                       "(set-default-layout :master :struts '(:top 10))")
    (ok (equal '(0 40 800 560)
               (rattoon:output-layout-area (rattoon:focused-output compositor)))
        "a positive strut is reserved inside the bar's exclusive zone")))

(deftest a-new-window-can-exit-a-fullscreen-window
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (multiple-value-bind (video vnode vtoplevel) (fake-window compositor :app-id "video")
      (declare (ignore vnode))
      (ok (srv:toplevel-fullscreen-requested video vtoplevel nil)
          "the first window goes fullscreen")
      (fake-window compositor :app-id "other")
      (ok (srv:xdg-toplevel-fullscreen-p vtoplevel)
          "with the default setting a new window leaves it fullscreen")))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-default-layout :master :new-exits-fullscreen '(:tiled))")
    (multiple-value-bind (video vnode vtoplevel) (fake-window compositor :app-id "video")
      (declare (ignore vnode))
      (ok (srv:toplevel-fullscreen-requested video vtoplevel nil)
          "the first window goes fullscreen")
      (multiple-value-bind (other onode) (fake-window compositor :app-id "other")
        (declare (ignore other))
        (ok (not (srv:xdg-toplevel-fullscreen-p vtoplevel))
            "a tiled arrival makes the fullscreen window leave fullscreen")
        (ok (scene:node-visible-p (cf:surface-scene-node video))
            "the old window is visible in its tile again")
        (ok (scene:node-visible-p onode)
            "and the new window is visible beside it")))))

(deftest a-scrolling-tiled-arrival-does-not-exit-fullscreen
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-default-layout :master :new-exits-fullscreen '(:tiled))
                        (set-workspace-layout \"1\" :scrolling :default-extent 1/2)")
    (multiple-value-bind (video vnode vtoplevel) (fake-window compositor :app-id "video")
      (declare (ignore vnode))
      (srv:toplevel-fullscreen-requested video vtoplevel nil)
      (fake-window compositor :app-id "other")
      (ok (srv:xdg-toplevel-fullscreen-p vtoplevel)
          "a tiled arrival in a scrolling strip never exits fullscreen"))))

(deftest client-maximize-edges-fills-the-usable-area-without-chrome
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-gaps :width 8 :margin 12)
                        (set-decoration :border-width 2 :bar :always :bar-height 20)
                        (set-default-layout :master :client-maximize :edges
                                            :struts '(:top 10))")
    (multiple-value-bind (surface node toplevel) (fake-window compositor)
      (declare (ignore node))
      (xdg:xdg-toplevel.set-maximized toplevel)
      (let* ((frame (rattoon:window-frame surface compositor))
             (drawing (rattoon:frame-drawing-decoration frame))
             (nodes (rattoon:frame-decoration-nodes frame)))
        (ok (rattoon:frame-maximized-p frame)
            "the client's maximize request maximized the frame")
        (ok (rattoon:frame-maximize-to-edges-p frame)
            "in edges mode")
        (ok (equal '(0 0 800 600) (rattoon::frame-decoration-nodes-rect nodes))
            "the frame fills the usable area without struts or the layout margin")
        (ok (= 0 (rattoon:decoration-border-width drawing))
            "and draws no border")
        (ok (eq :always (rattoon:decoration-bar drawing))
            "while keeping the title bar it was configured with")
        (ok (equal '(0 20) (node-position surface))
            "the title bar reserves its height above the content")
        (destructuring-bind (width height states) (first (configure-shapes toplevel))
          (ok (= 800 width) "the client is configured for the edges width")
          (ok (= 580 height) "and the height below the title bar")
          (ok (member xdg:+xdg-toplevel-state-maximized+ states)
              "with the maximized state"))
        (xdg:xdg-toplevel.unset-maximized toplevel)
        (ok (not (rattoon:frame-maximize-to-edges-p frame))
            "unmaximizing clears the edges state")
        (rattoon:toggle-maximized-window compositor)
        (ok (rattoon:frame-maximized-p frame)
            "the compositor's own maximize key still maximizes")
        (ok (not (rattoon:frame-maximize-to-edges-p frame))
            "but keeps normal layout maximize even in edges mode")
        (ok (equal '(12 22 776 566) (rattoon::frame-decoration-nodes-rect nodes))
            "so the normal maximize keeps struts and layout margin")))))

(deftest scrolling-strip-pans-by-the-scroll-step
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-workspace-layout \"1\" :scrolling :default-extent 1/2
                                              :scroll-step 100)")
    (fake-window compositor)
    (fake-window compositor)
    (let ((group (rattoon:current-workspace compositor)))
      (fake-window compositor)
      (flet ((xs ()
               (mapcar #'second (rattoon:workspace-frame-rects group 0 0 900 600))))
        (ok (equal '(-450 0 450) (xs))
            "three half-width columns overflow the region and follow the focus")
        (ok (= 350 (rattoon:scroll-layout :direction :left :compositor compositor))
            "scrolling left moves the strip right by the configured step")
        (ok (equal '(-350 100 550) (xs))
            "the columns move by 100 pixels")
        (ok (= 450 (rattoon:scroll-layout :direction :right :compositor compositor))
            "scrolling right moves back to the far edge")
        (ok (= 450 (rattoon:scroll-layout :direction :right :compositor compositor))
            "and stops at the strip's edge")))))

(deftest overview-select-centres-a-scrolling-column-when-configured
  (with-rattoon (compositor :width 900 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-workspace-layout \"1\" :scrolling :default-extent 1/3
                                              :center-on-overview-select t)")
    (multiple-value-bind (first-surface) (fake-window compositor)
      (fake-window compositor)
      (let ((group (rattoon:current-workspace compositor)))
        (fake-window compositor)
        (flet ((xs ()
                 (mapcar #'second (rattoon:workspace-frame-rects group 0 0 900 600))))
          (ok (equal '(0 300 600) (xs))
              "three third-width columns fit edge to edge")
          (let ((entry (find-if (lambda (entry)
                                  (eq first-surface
                                      (rattoon:overview-entry-client entry)))
                                (rattoon:overview compositor))))
            (ok (eq first-surface (rattoon:overview-select entry compositor))
                "selecting the first window focuses it")
            (ok (equal '(300 600 900) (xs))
                "its column is centred whatever :center-focused says")
            (rattoon:apply-layout compositor)
            (ok (equal '(300 600 900) (xs))
                "and stays centred while the same column is focused")
            (rattoon:focus-change group (second (rattoon:workspace-shown-windows group))
                                  compositor)
            (ok (equal '(0 300 600) (xs))
                "moving focus to another column returns to the normal rule")))))))

;;; ---------------------------------------------------------------------------
;;; Tab behaviour (D314)
;;; ---------------------------------------------------------------------------

(deftest default-display-tabbed-joins-new-windows-as-tabs
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((group (rattoon:current-workspace compositor)))
      (fake-window compositor :title "one")
      (fake-window compositor :title "two")
      (ok (= 2 (rattoon:workspace-tab-count group))
          "by default a second window opens its own frame")))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-tabs :default-display :tabbed)")
    (let* ((group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one")))
      (declare (ignore first))
      (fake-window compositor :title "two")
      (let ((frames (rattoon:workspace-tiled-frames group)))
        (ok (= 1 (length frames))
            "the tabbed default keeps new windows in one frame")
        (ok (= 2 (length (rattoon:frame-stack (first frames))))
            "the second window becomes a tab in the focused frame"))
      (let* ((empty (car (last (progn (rattoon:workspace-split-frame group :direction :row)
                                      (rattoon:workspace-tiled-frames group))))))
        (rattoon:workspace-focus-frame group empty)
        (fake-window compositor :title "three")
        (ok (= 2 (length (rattoon:workspace-tiled-frames group)))
            "an explicitly focused empty slot still opens a new frame")
        (ok (= 1 (length (rattoon:frame-stack empty)))
            "which the new window fills")))))

(deftest new-tab-position-places-a-joined-tab-after-the-active-one
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "a"))
           (frame (rattoon:workspace-frame-of group first)))
      (let ((second (fake-window compositor :title "b")))
        (rattoon:assign-client :client second :workspace group
                               :frame frame :focus nil :compositor compositor)
        (let ((third (fake-window compositor :title "c")))
          (rattoon:assign-client :client third :workspace group
                                 :frame frame :focus nil :compositor compositor)
          (ok (equal (list first second third) (rattoon:frame-stack frame))
              "by default a joined tab is appended at the end")))))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-tabs :new-tab-position :after-active)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "a"))
           (frame (rattoon:workspace-frame-of group first)))
      (let ((second (fake-window compositor :title "b")))
        (rattoon:assign-client :client second :workspace group
                               :frame frame :focus nil :compositor compositor)
        (rattoon:frame-show-client frame first)
        (let ((third (fake-window compositor :title "c")))
          (rattoon:assign-client :client third :workspace group
                                 :frame frame :focus nil :compositor compositor)
          (ok (equal (list first third second) (rattoon:frame-stack frame))
              "the new tab lands beside the active tab, not at the end")
          (ok (eq third (rattoon:frame-shown-client frame))
              "and becomes the shown tab"))))))

(deftest wrap-focus-stops-tab-cycling-at-the-ends
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (let* ((frame (two-tabs-in-one-frame compositor))
           (stack (rattoon:frame-stack frame)))
      (ok (eq (first stack) (rattoon:rotate-frame :direction :next :compositor compositor))
          "by default the next tab wraps to the first")
      (ok (eq (second stack) (rattoon:rotate-frame :direction :previous :compositor compositor))
          "and the previous tab wraps back to the last")))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-tabs :wrap-focus nil)
                        (set-decoration :border-width 0 :bar :always :bar-height 20
                          :tab-max-width 100 :tab-gap 4 :title-format \"{index}\"
                          :max-tabs 2 :overflow :scroll)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one"))
           (frame (rattoon:workspace-frame-of group first)))
      (dolist (title '("two" "three"))
        (let ((window (fake-window compositor :title title)))
          (rattoon:assign-client :client window :workspace group
                                 :frame frame :focus t :compositor compositor)))
      (rattoon:apply-layout compositor)
      (let ((first-tab (first (rattoon:frame-stack frame)))
            (last-tab (third (rattoon:frame-stack frame))))
        (rattoon:select-tab frame last-tab compositor)
        (ok (eq last-tab (rattoon:rotate-frame :direction :next :compositor compositor))
            "with :wrap-focus nil the next tab at the end stays put")
        (multiple-value-bind (hit-frame hit-client) (rattoon:tab-at compositor 390 10)
          (ok (eq frame hit-frame) "the cycle button belongs to the frame")
          (ok (eq last-tab hit-client)
              "and at the end of the strip selects the shown tab instead of wrapping"))
        (rattoon:select-tab frame first-tab compositor)
        (ok (eq first-tab (rattoon:rotate-frame :direction :previous :compositor compositor))
            "previous at the first tab stays put too")))))

(deftest scroll-over-a-bar-switches-tabs-when-configured
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-tabs :scroll-switches-tabs t)
                        (set-decoration :border-width 0 :bar :always :bar-height 20
                          :tab-max-width 100 :tab-gap 4)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one"))
           (frame (rattoon:workspace-frame-of group first)))
      (let ((second (fake-window compositor :title "two")))
        (rattoon:assign-client :client second :workspace group
                               :frame frame :focus t :compositor compositor)
        (rattoon:apply-layout compositor)
        (setf (rattoon:compositor-scroll-binding-until compositor) 0d0)
        (cf:inject-pointer-motion compositor 50 10)
        (ok (eq t (cf:inject-pointer-axis compositor :vertical 120))
            "the wheel over the bar is the bar's")
        (ok (eq first (rattoon:frame-shown-client frame))
            "a notch down shows the next tab")
        (ok (eq first (rattoon:workspace-focused group))
            "and its client takes the keyboard")
        (ok (eq t (cf:inject-pointer-axis compositor :vertical 120))
            "a second event in the same gesture is consumed")
        (ok (eq first (rattoon:frame-shown-client frame))
            "without stepping again")
        (setf (rattoon:compositor-scroll-binding-until compositor) 0d0)
        (ok (eq t (cf:inject-pointer-axis compositor :vertical -120))
            "once the cooldown is over the next notch goes back")
        (ok (eq second (rattoon:frame-shown-client frame))
            "up shows the previous tab"))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor))
           (first (fake-window compositor :title "one"))
           (frame (rattoon:workspace-frame-of group first)))
      (let ((second (fake-window compositor :title "two")))
        (rattoon:assign-client :client second :workspace group
                               :frame frame :focus t :compositor compositor)
        (rattoon:apply-layout compositor)
        (cf:inject-pointer-motion compositor 50 10)
        (ok (null (cf:inject-pointer-axis compositor :vertical 120))
            "without :scroll-switches-tabs the bar does not swallow the wheel")
        (ok (eq second (rattoon:frame-shown-client frame))
            "and the shown tab does not move")))))

(deftest middle-click-on-a-tab-closes-when-configured
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-tabs :middle-click-closes t)
                        (set-decoration :border-width 0 :bar :always :bar-height 20
                          :tab-max-width 100 :tab-gap 4)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor)))
      (multiple-value-bind (first first-node first-toplevel)
          (fake-window compositor :title "one")
        (declare (ignore first-node))
        (let* ((frame (rattoon:workspace-frame-of group first)))
          (multiple-value-bind (second second-node second-toplevel)
              (fake-window compositor :title "two")
            (declare (ignore second-node))
            (rattoon:assign-client :client second :workspace group
                                   :frame frame :focus nil :compositor compositor)
            (rattoon:apply-layout compositor)
            (let* ((tabs (rattoon:frame-tab-layout
                          frame (rattoon:frame-drawing-decoration frame)
                          0 0 400 300))
                   (second-tab (find second tabs :key #'first)))
              (destructuring-bind (client tab-x tab-y tab-width tab-height text)
                  second-tab
                (declare (ignore client tab-width tab-height text))
                (cf:inject-pointer-motion compositor (+ tab-x 10) (+ tab-y 8))
                (ok (eq t (cf:inject-pointer-button compositor :middle :pressed))
                    "a middle press on a tab slot is consumed when closing is on")
                (cf:inject-pointer-button compositor :middle :released)
                (ok (recording-toplevel-closed second-toplevel)
                    "the middle-clicked tab's client is asked to close")
                (ok (not (recording-toplevel-closed first-toplevel))
                    "the other tab's client is left alone"))))))))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :always :bar-height 20
                          :tab-max-width 100 :tab-gap 4)")
    (let* ((region (rattoon:focused-output compositor))
           (group (rattoon:current-workspace compositor)))
      (multiple-value-bind (first first-node first-toplevel)
          (fake-window compositor :title "one")
        (declare (ignore first-node first-toplevel))
        (let* ((frame (rattoon:workspace-frame-of group first)))
          (multiple-value-bind (second second-node second-toplevel)
              (fake-window compositor :title "two")
            (declare (ignore second-node))
            (rattoon:assign-client :client second :workspace group
                                   :frame frame :focus nil :compositor compositor)
            (rattoon:apply-layout compositor)
            (let* ((tabs (rattoon:frame-tab-layout
                          frame (rattoon:frame-drawing-decoration frame)
                          0 0 400 300))
                   (second-tab (find second tabs :key #'first)))
              (destructuring-bind (client tab-x tab-y tab-width tab-height text)
                  second-tab
                (declare (ignore client tab-width tab-height text))
                (cf:inject-pointer-motion compositor (+ tab-x 10) (+ tab-y 8))
                (cf:inject-pointer-button compositor :middle :pressed)
                (cf:inject-pointer-button compositor :middle :released)
                (ok (not (recording-toplevel-closed second-toplevel))
                    "without :middle-click-closes the tab's client is not asked to close")))))))))

;;; ---------------------------------------------------------------------------
;;; Workspace behaviour and declarations (D315)
;;; ---------------------------------------------------------------------------

(deftest workspace-stepping-honours-skip-back-and-forth-and-cyclic
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 3)
    (let* ((region (rattoon:focused-output compositor))
           (one (rattoon:output-workspace region "1"))
           (two (rattoon:output-workspace region "2"))
           (three (rattoon:output-workspace region "3")))
      (multiple-value-bind (first-window) (fake-window compositor :title "one")
        (multiple-value-bind (third-window) (fake-window compositor :title "three")
          (rattoon:assign-client :client first-window :workspace one
                                 :focus nil :compositor compositor)
          (rattoon:assign-client :client third-window :workspace three
                                 :focus nil :compositor compositor)))
      (apply-rule-config compositor
                         "(set-workspaces :skip-empty t :back-and-forth t)")
      (rattoon:switch-workspace "1" :compositor compositor)
      (ok (eq three (rattoon:switch-workspace :next :compositor compositor))
          "next skips the empty middle workspace")
      (ok (eq one (rattoon:switch-workspace :next :compositor compositor))
          "and wraps past the last occupied one")
      (ok (eq two (rattoon:switch-workspace "2" :compositor compositor))
          "a direct choice still reaches an empty workspace")
      (rattoon:switch-workspace "1" :compositor compositor)
      (ok (eq two (rattoon:switch-workspace "2" :compositor compositor)))
      (ok (eq one (rattoon:switch-workspace "1" :compositor compositor))
          "selecting the workspace already shown goes back to the previous one")))
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 3)
    (let* ((region (rattoon:focused-output compositor))
           (three (rattoon:output-workspace region "3")))
      (ok (eq (rattoon:output-workspace region "1")
              (progn (rattoon:switch-workspace "3" :compositor compositor)
                     (rattoon:switch-workspace :next :compositor compositor)))
          "without :cyclic-workspaces a fixed region keeps rattoon's wrapping default")
      (apply-rule-config compositor
                         "(configure-output \"output-1\" :cyclic-workspaces nil)")
      (rattoon:switch-workspace three :compositor compositor)
      (ok (eq three (rattoon:switch-workspace :next :compositor compositor))
          ":cyclic-workspaces nil clamps next at the last workspace")
      (rattoon:switch-workspace "1" :compositor compositor)
      (ok (eq (rattoon:output-workspace region "1")
              (rattoon:switch-workspace :previous :compositor compositor))
          "and previous clamps at the first"))))

(deftest empty-above-keeps-a-leading-empty-dynamic-workspace
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (dolist (workspace (coerce (rattoon:output-workspaces
                                (rattoon:focused-output compositor)) 'list))
      (setf (rattoon:workspace-persistent workspace) nil))
    (apply-rule-config compositor "(set-workspaces :empty-above t)")
    (let ((occupied (rattoon:current-workspace compositor)))
      (fake-window compositor :title "one")
      (let* ((region (rattoon:focused-output compositor))
             (groups (coerce (rattoon:output-workspaces region) 'list)))
        (ok (member occupied groups)
            "the occupied workspace the window joined is still there")
        (ok (> (length groups) 1)
            "the dynamic region has more than the occupied group")
        (ok (null (rattoon:workspace-windows (first groups)))
            "and the first group is an empty leader")
        (ok (not (eq occupied (first groups)))
            "which is a workspace of its own, before the occupied one")))))

(deftest a-workspace-override-applies-only-to-that-workspace
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (apply-rule-config compositor
                       "(define-workspace \"1\" :tabs '(:default-display :tabbed))")
    (let ((one (rattoon:workspace-named "1" compositor)))
      (fake-window compositor :title "one")
      (fake-window compositor :title "two")
      (ok (= 1 (length (rattoon:workspace-tiled-frames one)))
          "the declared workspace tabs newcomers by default"))
    (let ((two (rattoon:workspace-named "2" compositor)))
      (rattoon:switch-workspace two :compositor compositor)
      (fake-window compositor :title "three")
      (fake-window compositor :title "four")
      (ok (= 2 (length (rattoon:workspace-tiled-frames two)))
          "another workspace keeps the session's default display"))))

(deftest cross-output-switch-focuses-or-pulls-a-named-workspace
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 320 :height 240 :workspace-count 2)))
      (apply-rule-config compositor
                         "(define-workspace \"chat\" :output \"SECOND-1\")
                          (set-workspaces :cross-output-switch :focus)")
      (let ((chat (rattoon:output-workspace second "chat")))
        (multiple-value-bind (surface) (fake-window compositor :title "chat")
          (rattoon:assign-client :client surface :workspace chat
                                 :compositor compositor))
        (setf (rattoon:focused-output compositor) first)
        (rattoon:switch-workspace "chat" :compositor compositor)
        (ok (eq second (rattoon:focused-output compositor))
            ":focus moves the focused output to the workspace's monitor")
        (ok (string= "chat" (rattoon:workspace-name
                             (rattoon:output-selection second)))
            "and shows the workspace there"))
      (apply-rule-config compositor
                         "(define-workspace \"chat\" :output \"SECOND-1\")
                          (set-workspaces :cross-output-switch \"pull\")")
      (let ((second (rattoon:output-named "SECOND-1" compositor)))
        (setf (rattoon:focused-output compositor) first)
        (rattoon:switch-workspace "chat" :compositor compositor)
        (ok (string= "chat" (rattoon:workspace-name
                             (rattoon:output-selection first)))
            ":pull moves the workspace onto the current monitor")
        (ok (null (rattoon:output-workspace second "chat"))
            "and leaves no copy behind on the other monitor")))))

(deftest a-group-assignment-refuses-to-split-a-client-across-outputs
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 2))
           (first-group (rattoon:output-workspace first "1"))
           (second-group (rattoon:output-workspace second "1")))
      (setf (rattoon:workspace-type first-group) :group
            (rattoon:workspace-type second-group) :group)
      (let ((window (fake-window compositor)))
        (let ((message (handler-case
                           (progn
                             (rattoon:assign-client :client window :workspace second-group
                                                    :focus nil :compositor compositor)
                             nil)
                         (error (condition) (princ-to-string condition)))))
          (ok message "a group assignment on another output is refused")
          (ok (search (rattoon:workspace-name first-group) message)
              "the error names the conflicting workspace")
          (ok (search (format nil "surface ~D" (srv:resource-id window)) message)
              "and names the client")
          (ok (equal (list first-group)
                     (mapcar #'first (rattoon:client-slots window compositor)))
              "the client's memberships are unchanged")
          (ok (eq first (rattoon:workspace-output
                         (first (first (rattoon:client-slots window compositor)))))
              "and it is still on its original output"))))))

(deftest a-desktop-move-across-outputs-clears-the-old-memberships
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 2))
           (first-group (rattoon:output-workspace first "1"))
           (second-desktop (rattoon:output-workspace second "2")))
      (setf (rattoon:workspace-type first-group) :group
            (rattoon:workspace-type second-desktop) :desktop)
      (let ((window (fake-window compositor)))
        (rattoon:assign-client :client window :workspace second-desktop :focus nil
                               :compositor compositor)
        (ok (equal (list second-desktop)
                   (mapcar #'first (rattoon:client-slots window compositor)))
            "moving to a desktop on another output clears the old group membership")
        (ok (eq second (rattoon:workspace-output second-desktop))
            "and lands the client on the destination output's workspace")))))

(deftest moving-a-workspace-with-a-shared-client-is-refused
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 1))
           (one (rattoon:output-add-workspace first :name "shared" :number 10
                                              :type :group :persistent t))
           (two (rattoon:output-add-workspace first :name "other" :number 11
                                              :type :group :persistent t)))
      (let ((window (fake-window compositor)))
        (rattoon:assign-client :client window :workspace one :focus nil
                               :compositor compositor)
        (rattoon:assign-client :client window :workspace two :focus nil
                               :compositor compositor)
        (let ((message (handler-case
                           (progn
                             (rattoon:move-workspace-to-output one second
                                                               :compositor compositor)
                             nil)
                         (error (condition) (princ-to-string condition)))))
          (ok message "moving a workspace whose client is shared is refused")
          (ok (search "other" message) "the error names the conflicting workspace")
          (ok (search (format nil "surface ~D" (srv:resource-id window)) message)
              "and names the client")
          (ok (eq first (rattoon:workspace-output one))
              "the workspace stays on its source output")
          (ok (= 2 (length (rattoon:client-slots window compositor)))
              "the client keeps both memberships"))))))

(deftest an-explicit-workspace-move-carries-clients-type-layout-name-and-number
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 1))
           (workspace (rattoon:output-add-workspace
                       first :name "moved" :number 10 :type :group
                       :layout (rattoon:make-dwindle-layout) :persistent t)))
      (let ((window (fake-window compositor)))
        (rattoon:assign-client :client window :workspace workspace :focus nil
                               :compositor compositor)
        (ok (eq workspace
                (rattoon:move-workspace-to-output "moved" "SECOND-1"
                                                  :compositor compositor))
            "the explicit move returns the same workspace object")
        (ok (eq second (rattoon:workspace-output workspace))
            "it now belongs to the destination output")
        (ok (eq workspace (rattoon:output-workspace second "moved"))
            "with the same name it is found on the destination")
        (ok (= 10 (rattoon:workspace-number workspace))
            "its number is preserved")
        (ok (eq :group (rattoon:workspace-type workspace))
            "its type is preserved")
        (ok (eq :dwindle (rattoon:layout-name (rattoon:workspace-layout workspace)))
            "its layout is preserved")
        (ok (member window (rattoon:workspace-windows workspace))
            "its client came with it")
        (ok (null (rattoon:output-workspace first "moved"))
            "the source output no longer has it")
        (ok (>= (rattoon:output-workspace-count first) 1)
            "and the source output keeps at least one workspace")))))

(deftest moving-a-workspace-onto-a-destination-clash-is-refused
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 2))
           (one (rattoon:output-workspace first "1")))
      (let ((message (handler-case
                         (progn
                           (rattoon:move-workspace-to-output one second :compositor compositor)
                           nil)
                       (error (condition) (princ-to-string condition)))))
        (ok (search "already has workspace" message)
            "a destination with the same name or number refuses the move")
        (ok (eq first (rattoon:workspace-output one))
            "and the source keeps the workspace")))))

(deftest cross-output-pull-refuses-a-workspace-with-a-shared-client
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 1))
           (chat (rattoon:output-add-workspace second :name "chat" :number 10
                                                :type :group :persistent t))
           (tag (rattoon:output-add-workspace second :name "tag" :number 11
                                               :type :group :persistent t)))
      (let ((window (fake-window compositor)))
        (rattoon:assign-client :client window :workspace chat :focus nil
                               :compositor compositor)
        (rattoon:assign-client :client window :workspace tag :focus nil
                               :compositor compositor)
        (apply-rule-config compositor "(set-workspaces :cross-output-switch :pull)")
        (setf (rattoon:focused-output compositor) first)
        (let ((message (handler-case
                           (progn
                             (rattoon:switch-workspace "chat" :compositor compositor)
                             nil)
                         (error (condition) (princ-to-string condition)))))
          (ok message ":pull refuses a workspace whose client is shared")
          (ok (eq second (rattoon:workspace-output chat))
              "the workspace stays on its original output")
          (ok (= 2 (length (rattoon:client-slots window compositor)))
              "and the client keeps every membership"))))))

(deftest removing-an-output-carries-all-its-workspaces-together
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let* ((first (rattoon:focused-output compositor))
           (second (rattoon:add-output :compositor compositor :name "SECOND-1"
                                       :width 400 :height 300 :workspace-count 1))
           (one (rattoon:output-add-workspace
                 second :name "g1" :number 20 :type :group
                 :layout (rattoon:make-dwindle-layout) :persistent t))
           (two (rattoon:output-add-workspace
                 second :name "g2" :number 21 :type :group :persistent t)))
      (let ((window (fake-window compositor)))
        (rattoon:assign-client :client window :workspace one :focus nil
                               :compositor compositor)
        (rattoon:assign-client :client window :workspace two :focus nil
                               :compositor compositor)
        (ok (= 2 (length (rattoon:client-slots window compositor)))
            "the client starts in both group workspaces of the removed output")
        (rattoon:remove-output second compositor)
        (ok (eq first (rattoon:workspace-output one))
            "the first workspace moved to the surviving output")
        (ok (eq first (rattoon:workspace-output two))
            "the second workspace moved with it")
        (ok (eq one (rattoon:output-workspace first "g1"))
            "with its name preserved")
        (ok (eq two (rattoon:output-workspace first "g2")))
        (ok (= 20 (rattoon:workspace-number one))
            "and its number preserved")
        (ok (eq :group (rattoon:workspace-type one))
            "and its type preserved")
        (ok (eq :dwindle (rattoon:layout-name (rattoon:workspace-layout one)))
            "and its layout preserved")
        (ok (= 2 (length (rattoon:client-slots window compositor)))
            "the client keeps both memberships together")
        (ok (and (member one (mapcar #'first (rattoon:client-slots window compositor))
                         :test #'eq)
                 (member two (mapcar #'first (rattoon:client-slots window compositor))
                         :test #'eq))
            "in the carried workspaces")))))

(deftest a-home-workspace-follows-its-output-when-it-leaves-and-returns
  (with-rattoon (compositor :width 400 :height 300 :workspace-count 2)
    (let* ((second (rattoon:add-output :compositor compositor :name "HDMI-1"
                                       :width 320 :height 240 :workspace-count 2))
           (second-region second))
      (apply-rule-config compositor
                         "(define-workspace \"chat\" :output \"HDMI-1\"
                              :layout :dwindle)")
      (ok (rattoon:output-workspace second-region "chat")
          "the declaration creates the workspace on its home output")
      (multiple-value-bind (surface) (fake-window compositor :title "chat")
        (rattoon:assign-client :client surface :workspace (rattoon:output-workspace second-region "chat")
                               :compositor compositor)
        (rattoon:remove-output second compositor)
        (let* ((first (first (rattoon:compositor-outputs compositor)))
               (first-region first)
               (carried (rattoon:output-workspace first-region "chat")))
          (ok carried "the home workspace is carried to the remaining output")
          (ok (member surface (rattoon:workspace-windows carried))
              "with its window")
          (let* ((returned (rattoon:add-output :compositor compositor :name "HDMI-1"
                                               :width 320 :height 240
                                               :workspace-count 2))
                 (returned-region returned)
                 (home (rattoon:output-workspace returned-region "chat")))
            (ok home "the returning output gets its home workspace back")
            (ok (member surface (rattoon:workspace-windows home))
                "and its window with it")
            (ok (null (rattoon:output-workspace first-region "chat"))
                "the temporary copy on the other output is removed")))))))

;;; ---------------------------------------------------------------------------
;;; Swipe gestures, hot corners and device coordinate mapping (D334, D335)
;;; ---------------------------------------------------------------------------

(deftest swipe-gestures-claim-only-configured-finger-counts
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (ok (equal "1" (current-group-name compositor)))
    (ok (null (cf:on-pointer-gesture compositor :swipe :begin :fingers 3))
        "with no gesture configuration, a three-finger swipe stays the client's")
    (apply-rule-config
     compositor
     "(set-pointer :touchpad '(:gestures (:three-finger (:up :workspaces :down :workspaces
                                                          :left :workspaces :right :workspaces)
                                           :four-finger (:up :overview))))")
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :begin :fingers 3))
        "a configured finger count is claimed from BEGIN")
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :update
                                       :fingers 3 :dx 0d0 :dy 40d0)))
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :end :fingers 3)))
    (ok (equal "2" (current-group-name compositor))
        "a downward swipe steps to the next group")
    (cf:inject-pointer-gesture compositor :swipe :begin :fingers 3)
    (cf:inject-pointer-gesture compositor :swipe :update :fingers 3
                              :dx 0d0 :dy -40d0)
    (cf:inject-pointer-gesture compositor :swipe :end :fingers 3)
    (ok (equal "1" (current-group-name compositor))
        "an upward swipe steps back")
    (cf:inject-pointer-gesture compositor :swipe :begin :fingers 3)
    (cf:inject-pointer-gesture compositor :swipe :update :fingers 3
                              :dx 4d0 :dy 0d0)
    (cf:inject-pointer-gesture compositor :swipe :end :fingers 3)
    (ok (equal "1" (current-group-name compositor))
        "a swipe shorter than the threshold is consumed but runs nothing")
    (cf:inject-pointer-gesture compositor :swipe :begin :fingers 3)
    (cf:inject-pointer-gesture compositor :swipe :update :fingers 3
                              :dx 0d0 :dy 40d0)
    (cf:inject-pointer-gesture compositor :swipe :end :fingers 3 :cancelled t)
    (ok (equal "1" (current-group-name compositor))
        "a cancelled swipe runs nothing")
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :begin :fingers 4)))
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :update
                                       :fingers 4 :dx 0d0 :dy -40d0)))
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :end :fingers 4)))
    (ok (rattoon:compositor-overview compositor)
        "a four-finger upward swipe opens the overview")
    (cf:inject-pointer-gesture compositor :swipe :begin :fingers 4)
    (cf:inject-pointer-gesture compositor :swipe :update :fingers 4
                              :dx 0d0 :dy -40d0)
    (cf:inject-pointer-gesture compositor :swipe :end :fingers 4)
    (ok (null (rattoon:compositor-overview compositor))
        "the same swipe toggles it closed")))

(deftest a-none-direction-is-consumed-without-an-action
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 3)
    (apply-rule-config
     compositor
     "(set-pointer :touchpad '(:gestures (:three-finger (:up :workspaces :down :none))))")
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :begin :fingers 3)))
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :update
                                       :fingers 3 :dx 0d0 :dy 40d0)))
    (ok (eq t (cf:on-pointer-gesture compositor :swipe :end :fingers 3)))
    (ok (equal "1" (current-group-name compositor))
        "the configured :none direction is consumed but does not switch")
    (ok (null (cf:on-pointer-gesture compositor :pinch :begin :fingers 2))
        "a pinch is not a swipe and stays the client's")
    (ok (null (cf:on-pointer-gesture compositor :swipe :begin :fingers 2))
        "a two-finger swipe stays the client's")))

(deftest hot-corners-run-after-a-dwell-and-once-per-visit
  (with-rattoon (compositor :width 800 :height 600)
    (let ((fired 0))
      (rattoon:set-hot-corners
       :top-left (list :enabled t :delay-ms 500 :action (lambda () (incf fired))))
      (cf:inject-pointer-motion compositor 0 0)
      (ok (eq :top-left (rattoon:compositor-hot-corner-pending compositor)))
      (ok (rattoon:compositor-hot-corner-timer compositor)
          "the pointer resting in an enabled corner arms its delay")
      (ok (= 0 fired) "and the action waits for the delay")
      (cf:inject-pointer-motion compositor 100 100)
      (ok (null (rattoon:compositor-hot-corner-pending compositor)))
      (ok (null (rattoon:compositor-hot-corner-timer compositor)))
      (ok (= 0 fired) "leaving the corner cancels the pending action")
      (cf:inject-pointer-motion compositor 0 0)
      (rattoon:hot-corner-fired compositor)
      (ok (= 1 fired) "the dwell runs the action")
      (ok (eq :top-left (rattoon:compositor-hot-corner-fired compositor)))
      (ok (null (rattoon:compositor-hot-corner-pending compositor)))
      (cf:inject-pointer-motion compositor 3 3)
      (ok (null (rattoon:compositor-hot-corner-timer compositor))
          "staying in the corner does not arm the action again")
      (rattoon:hot-corner-fired compositor)
      (ok (= 1 fired) "and it runs once per dwell")
      (cf:inject-pointer-motion compositor 100 100)
      (cf:inject-pointer-motion compositor 0 0)
      (rattoon:hot-corner-fired compositor)
      (ok (= 2 fired) "leaving and returning re-arms the corner")
      (rattoon:set-hot-corners
       :bottom-right (list :enabled t :delay-ms 0 :action (lambda () (incf fired))))
      (cf:inject-pointer-motion compositor 799 599)
      (ok (= 3 fired) "a zero delay fires immediately on entering the corner")
      (ok (eq :bottom-right (rattoon:compositor-hot-corner-fired compositor))))))

(deftest a-fullscreen-focused-window-suppresses-hot-corners
  (with-rattoon (compositor :width 800 :height 600)
    (let ((fired 0))
      (rattoon:set-hot-corners
       :top-left (list :enabled t :delay-ms 0 :action (lambda () (incf fired))))
      (multiple-value-bind (surface node toplevel shell)
          (fake-window compositor :width 300 :height 200)
        (declare (ignore node shell))
        (ok (srv:toplevel-fullscreen-requested surface toplevel nil))
        (ok (cf:focus-surface compositor surface))
        (ok (rattoon::output-focused-window-fullscreen-p
             compositor (cf:compositor-primary-output compositor))
            "the corner output's focused window is fullscreen")
        (cf:inject-pointer-motion compositor 0 0)
        (ok (null (rattoon:compositor-hot-corner-timer compositor))
            "a fullscreen window suppresses the corner before its timer arms")
        (ok (= 0 fired))
        (srv:unset-toplevel-fullscreen toplevel)
        (srv:toplevel-fullscreen-ended surface toplevel)
        (cf:inject-pointer-motion compositor 100 100)
        (cf:inject-pointer-motion compositor 0 0)
        (ok (= 1 fired)
            "leaving fullscreen makes the corner active again")))))

(deftest device-mapping-projects-touch-and-tablet-coordinates
  (with-rattoon (compositor :width 800 :height 600)
    (rattoon:add-output :compositor compositor :name "SECOND-1"
                       :x 800 :y 0 :width 800 :height 600 :target t)
    (apply-rule-config
     compositor
     "(set-pointer :touch '(:map-to-output \"SECOND-1\")
                   :tablet '(:map-to-focused-window t))")
    (let ((touch-device '(:name "Touch" :sysname "event5" :caps (:touch)))
          (tablet-device '(:name "Pen" :sysname "event6" :caps (:tablet-tool))))
      (multiple-value-bind (x y)
          (cf.compositor::touch-device-layout-point compositor touch-device 400d0 300d0)
        (ok (= 1200d0 x)
            "touch mapped to the second output lands in its rectangle")
        (ok (= 300d0 y)))
      (multiple-value-bind (surface node toplevel shell)
          (fake-window compositor :width 300 :height 200)
        (declare (ignore node toplevel shell))
        (cf:focus-surface compositor surface)
        (let ((node (cf:surface-scene-node surface)))
          (multiple-value-bind (x y)
              (cf.compositor::tablet-device-layout-point
               compositor tablet-device surface 400d0 300d0)
            (ok (< (abs (- x (/ (scene:node-width node) 2))) 0.01d0))
            (ok (< (abs (- y (/ (scene:node-height node) 2))) 0.01d0))
            (ok (< x (scene:node-width node))
                "focused-window mapping converts the layout point to surface-local")))))))

;;; ---------------------------------------------------------------------------
;;; Focus modes, hover raise, cursor warping and pointer behaviours (D336, D337)
;;; ---------------------------------------------------------------------------

(deftest focus-modes-sloppy-always-and-scroll-limit
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((left (fake-window compositor :width 300 :height 200))
          (right (fake-window compositor :width 300 :height 200)))
      (window-at compositor left 0 0)
      (window-at compositor right 400 0)
      (apply-rule-config compositor "(set-pointer :focus-mode :sloppy)")
      (let ((seat (cf:compositor-seat compositor)))
        (cf:inject-pointer-motion compositor 100 100)
        (ok (eq left (srv:seat-keyboard-focus seat))
            "sloppy following focuses the window the pointer enters")
        (cf:focus-surface compositor right)
        (ok (eq right (srv:seat-keyboard-focus seat))
            "focus given elsewhere stays while the pointer rests")
        (cf:inject-pointer-motion compositor 110 100)
        (ok (eq left (srv:seat-keyboard-focus seat))
            "the next motion over the window takes it back")
        (apply-rule-config compositor "(set-pointer :focus-mode :always)")
        (cf:focus-surface compositor right)
        (ok (eq right (srv:seat-keyboard-focus seat)))
        (rattoon:apply-layout compositor)
        (ok (eq left (srv:seat-keyboard-focus seat))
            ":always refocuses the window under a still pointer when layout settles")
        (apply-rule-config compositor "(set-pointer :focus-mode :off)")
        (cf:focus-surface compositor right)
        (cf:inject-pointer-motion compositor 100 100)
        (ok (eq right (srv:seat-keyboard-focus seat))
            ":off leaves the keyboard where a press or command put it"))))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config
     compositor
     "(set-pointer :focus-mode :sloppy :follows-mouse-max-scroll 0.1)")
    (let ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-layout :scrolling (list :column-width 300)))
      (let ((columns nil))
        (dotimes (i 4)
          (push (fake-window compositor :width 200 :height 150) columns))
        (setf columns (nreverse columns))
        (rattoon:apply-layout compositor)
        ;; The newest (4th) column is focused, so the strip is scrolled to the right
        ;; and the second column is only partly visible under the pointer.
        (cf:inject-pointer-motion compositor 50 75)
        (ok (eq (fourth columns) (srv:seat-keyboard-focus (cf:compositor-seat compositor)))
            "a hover that would scroll more than the limit changes nothing")
        (let ((rattoon:*compositor* compositor))
          (rattoon:set-pointer :follows-mouse-max-scroll 0.2))
        (cf:inject-pointer-motion compositor 60 75)
        (ok (eq (second columns) (srv:seat-keyboard-focus (cf:compositor-seat compositor)))
            "allowing the scroll fraction lets the hovered column take focus")))))

(deftest hover-raise-waits-for-the-dwell-and-cancels-on-leave
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let* ((first (fake-window compositor :width 300 :height 200))
           (second (fake-window compositor :width 300 :height 200)))
      (window-at compositor first 0 0)
      (window-at compositor second 400 0)
      (apply-rule-config
       compositor
       "(set-pointer :focus-mode :sloppy :hover-raises t :hover-raise-delay-ms 500)")
      (cf:inject-pointer-motion compositor 100 100)
      (ok (eq first (rattoon:compositor-hover-raise-pending compositor)))
      (ok (rattoon:compositor-hover-raise-timer compositor)
          "hovering arms the raise after the configured delay")
      ;; Raise the other window above the first while the timer holds the first;
      ;; the pointer still rests on the first because the two do not overlap.
      (cf:raise-window-with-popups compositor (cf:surface-scene-node second))
      (let ((children (scene:node-children (scene:scene-root (cf:compositor-scene compositor)))))
        (ok (> (position (cf:surface-scene-node second) children)
               (position (cf:surface-scene-node first) children))
            "the second window is above the first before the dwell ends"))
      (rattoon:hover-raise-fired compositor)
      (let ((children (scene:node-children (scene:scene-root (cf:compositor-scene compositor)))))
        (ok (> (position (cf:surface-scene-node first) children)
               (position (cf:surface-scene-node second) children))
            "the dwell raises the hovered window above its neighbour"))
      (cf:inject-pointer-motion compositor 110 100)
      (ok (null (rattoon:compositor-hover-raise-timer compositor))
          "staying on the raised window does not arm it again")
      (cf:inject-pointer-motion compositor 600 500)
      (ok (null (rattoon:compositor-hover-raise-pending compositor))
          "leaving the window forgets it"))
    (apply-rule-config compositor "(set-pointer :hover-raises nil)")
    (ok (null (rattoon:compositor-hover-raise-timer compositor))
        "disabling hover raising cancels a pending dwell")))

(deftest refocus-raises-on-a-workspace-switch
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 2)
    (let* ((group1 (rattoon:current-workspace compositor))
           (first (fake-window compositor :app-id "one")))
      (declare (ignore group1))
      (rattoon:switch-workspace "2" :compositor compositor)
      (let ((second (fake-window compositor :app-id "two")))
        (rattoon:switch-workspace "1" :compositor compositor)
        (let ((children (scene:node-children (scene:scene-root (cf:compositor-scene compositor)))))
          (ok (< (position (cf:surface-scene-node first) children)
                 (position (cf:surface-scene-node second) children))
              "without :refocus-raises a workspace switch leaves stacking alone"))
        (apply-rule-config compositor "(set-pointer :refocus-raises t)")
        (rattoon:switch-workspace "2" :compositor compositor)
        (rattoon:switch-workspace "1" :compositor compositor)
        (let ((children (scene:node-children (scene:scene-root (cf:compositor-scene compositor)))))
          (ok (> (position (cf:surface-scene-node first) children)
                 (position (cf:surface-scene-node second) children))
              "with :refocus-raises the refocused workspace window is raised"))))))

(deftest cursor-follows-focus-and-warps-on-open
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (let ((left (fake-window compositor :app-id "left" :width 300 :height 200))
          (right (fake-window compositor :app-id "right" :width 300 :height 200)))
      (window-at compositor left 0 0)
      (window-at compositor right 400 0)
      (apply-rule-config compositor "(set-cursor :follows-focus t)")
      (cf:inject-pointer-motion compositor 700 500)
      (cf:focus-surface compositor left)
      (rattoon:focus-change (rattoon:current-workspace compositor) left compositor)
      (let* ((frame (rattoon:window-frame left compositor))
             (rect (rest (find frame (rattoon:workspace-frame-rects
                                      (rattoon:current-workspace compositor)
                                      0 0 800 600)
                               :key #'first :test #'eq))))
        (ok (= (+ (first rect) (floor (third rect) 2))
               (cf:compositor-cursor-x compositor))
            "keyboard focus carries the pointer to the window's centre")
        (ok (= (+ (second rect) (floor (fourth rect) 2))
               (cf:compositor-cursor-y compositor))))
      ;; A pointer click focuses without warping: the pointer is already where the
      ;; person pressed, and moving it to the centre would fight the hand.
      (cf:inject-pointer-motion compositor 450 50)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-button compositor :left :released)
      (ok (eq right (srv:seat-keyboard-focus (cf:compositor-seat compositor))))
      (ok (= 450 (cf:compositor-cursor-x compositor))
          "pointer-driven focus does not move the pointer")))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor "(set-cursor :warp-on-open t)")
    (cf:inject-pointer-motion compositor 10 10)
    (multiple-value-bind (surface) (fake-window compositor :width 300 :height 200)
      (let ((rect (rattoon::frame-visual-rect
                   (rattoon:window-frame surface compositor) compositor)))
        (destructuring-bind (ox oy width height) rect
          (ok (= (+ ox (floor width 2))
                 (cf:compositor-cursor-x compositor))
              "a new focused window takes the pointer to its centre")
          (ok (= (+ oy (floor height 2))
                 (cf:compositor-cursor-y compositor))))))
    (apply-rule-config compositor "(add-window-rule :app-id \"unfocused\" :focused nil)")
    (let ((x (cf:compositor-cursor-x compositor))
          (y (cf:compositor-cursor-y compositor)))
      (fake-window compositor :app-id "unfocused" :width 200 :height 150)
      (ok (and (= x (cf:compositor-cursor-x compositor))
               (= y (cf:compositor-cursor-y compositor)))
          "a window that opens without focus does not warp the pointer"))))

(deftest set-input-configures-client-drag-and-toggle
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-input :client-window-drag nil)")
    (multiple-value-bind (surface frame toplevel) (launch-a-floating-window compositor)
      (declare (ignore frame))
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (null (srv:toplevel-move-requested surface toplevel 1
                                             (cf:compositor-seat compositor)))
          ":client-window-drag nil refuses an application move request")
      (ok (null (cf:compositor-grab compositor)))
      (cf:inject-pointer-button compositor :left :released)))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-input :window-drag-toggle :floating)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore frame))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (cf:compositor-grab compositor) "Super+drag starts a move drag")
      (cf:inject-pointer-motion compositor 420 320)
      (cf:inject-pointer-button compositor :right :pressed)
      (cf:inject-pointer-button compositor :right :released)
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released)
      (let ((group (rattoon:current-workspace compositor)))
        (ok (null (rattoon:workspace-floating-frames group))
            "a toggled floating drag drops the window into the tiling")
        (ok (member (rattoon:window-frame surface compositor)
                    (rattoon:container-frames (rattoon:workspace-frames group))
                    :test #'eq)))))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-input :window-drag-toggle :pinned)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-button compositor :right :pressed)
      (cf:inject-pointer-button compositor :right :released)
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (rattoon:frame-pinned-p frame)
          "a toggled pinned drag pins the dropped window"))))

(deftest mod-right-double-click-maximizes-and-drag-resizes
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-input :mod-right-double-click :maximize)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :right :pressed)
      (cf:inject-pointer-button compositor :right :released)
      (ok (not (rattoon:frame-maximized-p frame))
          "the first Mod+right click does not maximize")
      (cf:inject-pointer-button compositor :right :pressed)
      (cf:inject-pointer-button compositor :right :released)
      (ok (rattoon:frame-maximized-p frame)
          "a second click within the double-click window maximizes")
      (cf:inject-key compositor "Super_L" :released)))
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-input :mod-right-double-click :none)")
    (multiple-value-bind (surface frame) (launch-a-floating-window compositor)
      (declare (ignore surface))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-motion compositor 480 300)
      (let ((before (rattoon:frame-rect frame)))
        (cf:inject-pointer-button compositor :right :pressed)
        (cf:inject-pointer-motion compositor 540 300)
        (cf:inject-pointer-button compositor :right :released)
        (ok (not (equal before (rattoon:frame-rect frame)))
            "with :none Mod+right-drag resizes the window"))
      (cf:inject-key compositor "Super_L" :released))))

(deftest tiled-edge-resize-drags-and-double-click-equalises
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(set-decoration :border-width 0 :bar :never)
(add-window-rule :app-id \"dialog\" :float t)
(set-input :tiled-edge-resize t)")
    (fake-window compositor :width 200 :height 150)
    (fake-window compositor :width 200 :height 150)
    (rattoon:apply-layout compositor)
    (let* ((group (rattoon:current-workspace compositor))
           (line (rattoon::boundary-at compositor 440 300)))
      (ok line "the master divider is a draggable tiled edge")
      (let ((x (getf line :position)))
        (cf:inject-pointer-motion compositor x 300)
        (ok (eq (rattoon::cursor-shape-for-axis (getf line :axis))
                (rattoon:compositor-cursor-shape compositor))
            "the cursor shows the resize arrow at the tiled edge")
        (ok (eq t (cf:inject-pointer-button compositor :left :pressed))
            "a modifier-free press on the edge is the compositor's")
        (ok (cf:compositor-grab compositor) "and starts a boundary drag")
        (cf:inject-pointer-motion compositor (+ x 30) 300)
        (cf:inject-pointer-button compositor :left :released)
        (let ((ratio (rattoon:workspace-layout-setting group :master-ratio)))
          (ok (and ratio (> ratio 0.5))
              "dragging the divider widens the master column")))
      (let* ((current (find :master-ratio
                            (rattoon::layout-boundaries-of
                             (rattoon:focused-output compositor))
                            :key (lambda (boundary) (getf boundary :kind))))
             (cx (getf current :position)))
        (cf:inject-pointer-motion compositor cx 300)
        (cf:inject-pointer-button compositor :left :pressed)
        (cf:inject-pointer-button compositor :left :released)
        (cf:inject-pointer-motion compositor cx 300)
        (cf:inject-pointer-button compositor :left :pressed)
        (cf:inject-pointer-button compositor :left :released)
        (ok (= 0.5 (rattoon:workspace-layout-setting group :master-ratio))
            "double-clicking the gap gives the two sides equal sizes")))))

(deftest drag-edge-scroll-pans-a-scrolling-strip-and-stops-on-release
  (with-rattoon (compositor :width 800 :height 600 :workspace-count 1)
    (apply-rule-config compositor
                       "(add-window-rule :app-id \"dialog\" :float t)
(set-input :drag-edge-scroll '(:enabled t :trigger-zone 30 :delay-ms 0
                               :max-speed 1000.0))")
    (let* ((group (rattoon:current-workspace compositor)))
      (setf (rattoon:workspace-layout group)
            (rattoon:make-layout :scrolling (list :column-width 300)))
      (dotimes (i 4) (fake-window compositor :width 200 :height 150))
      (launch-a-floating-window compositor)
      (setf (rattoon:workspace-layout-setting group :scroll-offset) 0)
      (rattoon:apply-layout compositor)
      (cf:inject-key compositor "Super_L" :pressed)
      ;; Start the floating move drag in the middle, then hold it at the right edge.
      (cf:inject-pointer-motion compositor 400 300)
      (cf:inject-pointer-button compositor :left :pressed)
      (ok (cf:compositor-grab compositor))
      (cf:inject-pointer-motion compositor 795 300)
      (ok (rattoon:compositor-drag-edge-scroll-state compositor)
          "holding a drag in the edge zone arms the scroll")
      (ok (rattoon:compositor-drag-edge-scroll-timer compositor)
          "and its timer is running")
      (let ((before (rattoon:workspace-layout-setting group :scroll-offset)))
        (rattoon:drag-edge-scroll-step compositor 0.2d0)
        (let ((after (rattoon:workspace-layout-setting group :scroll-offset)))
          (ok (and after (> after before))
              "a scroll tick moves the strip's scroll offset")))
      (cf:inject-pointer-motion compositor 400 300)
      (ok (null (rattoon:compositor-drag-edge-scroll-state compositor))
          "leaving the edge zone stops the scroll immediately")
      (ok (null (rattoon:compositor-drag-edge-scroll-timer compositor))
          "and cancels its timer")
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released))))

(deftest the-command-line-takes-the-threads-switch
  (ok (rattoon::session-default-threads-enabled-p :drm)
      "a VT session defaults to the threaded path (D351)")
  (ok (not (rattoon::session-default-threads-enabled-p :headless)))
  (ok (not (rattoon::session-default-threads-enabled-p :nested)))
  (ok (null (getf (rattoon::parse-arguments '()) :threads)))
  (ok (not (member :threads (rattoon::parse-arguments '()) :test #'eq))
      "a bare command line leaves the setting to the session default and configuration")
  (ok (eq t (getf (rattoon::parse-arguments '("--threads")) :threads)))
  (ok (and (member :threads (rattoon::parse-arguments '("--no-threads")) :test #'eq)
           (null (getf (rattoon::parse-arguments '("--no-threads")) :threads)))
      "--no-threads is explicit even though its value is NIL")
  (ok (null (getf (rattoon::parse-arguments '("--threads" "--no-threads")) :threads))
      "the last of the two wins, as every option here works")
  (ok (eq t (getf (rattoon::parse-arguments '("--no-threads" "--threads")) :threads)))
  (ok (search "--threads" rattoon::+usage+))
  (ok (search "--no-threads" rattoon::+usage+)))

(deftest a-session-registers-the-main-thread-and-honours-threads
  (let* ((directory (make-test-directory))
         (session nil))
    (unwind-protect
         (progn
           (setf session (rattoon:start :mode :headless :width 320 :height 200
                                        :display-name "rattoon-threads-test"
                                        :runtime-dir directory
                                        :config-path nil
                                        :threads t))
           (let ((compositor (rattoon:session-compositor session)))
             (ok (eq t (rattoon:compositor-threads-enabled-p compositor)))
             (let ((entry (rattoon:session-main-thread session)))
               (ok entry)
               (ok (string= "rattoon-main" (wayland.thread:thread-entry-name entry)))
               (ok (eq :main (wayland.thread:thread-entry-kind entry)))
               (ok (wayland.thread:thread-entry-alive-p entry))
               (ok (eq entry (wayland.thread:find-thread-entry "rattoon-main")))
               (rattoon:note-cycle session)
               (ok (numberp (wayland.thread:thread-liveness entry)))))
           (rattoon:stop session)
           (setf session nil)
           (ok (null (wayland.thread:find-thread-entry "rattoon-main"))
               "STOP unregisters the session's main thread"))
      (when session (ignore-errors (rattoon:stop session)))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))
