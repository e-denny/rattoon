;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The compositor core, built and driven without the headless backend.
;;;;
;;;; CF.COMPOSITOR owns the display, outputs, scene, seat, focus stack, frame loop
;;;; and the input and readback seams.  A backend only supplies where a frame goes;
;;;; these tests build the core through CF:MAKE-COMPOSITOR with an explicit target
;;;; or with none, exercise input injection and readback, and never call
;;;; CF.BACKEND.HEADLESS.  The headless adapter itself is checked separately.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.compositor
  (:use #:cl #:rove)
  (:documentation
   "Tests for the shared compositor core and the headless adapter over it.")
  (:local-nicknames
   (:cf :cf)
   (:compositor :cf.compositor)
   (:srv :wayland.server)
   (:render :cf.render)))

(in-package #:wayland.test.compositor)

(defvar *directory-counter* 0)

(defun make-test-directory ()
  "Create a private runtime directory for one compositor fixture; return its path."
  (let ((path (format nil "/tmp/cl-wayland-compositor-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (wayland.ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-core-compositor ((compositor &key (target t) (renderer nil)) &body body)
  "Run BODY with COMPOSITOR built by CF:MAKE-COMPOSITOR on a private socket.

TARGET is passed straight to CF:MAKE-COMPOSITOR; T is a renderer-allocated memory
target, NIL is no target, and an object is used as given.  RENDERER, when non-NIL,
is passed as well.  The display is closed and the runtime directory removed after
BODY, whatever it does."
  (let ((directory (gensym "DIRECTORY")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let ((,compositor (cf:make-compositor
                                :width 32 :height 24 :target ,target
                                :renderer ,renderer
                                :display-name "compositor-0"
                                :runtime-dir ,directory)))
              (unwind-protect (locally ,@body)
                (srv:close-display (cf:compositor-display ,compositor))))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(deftest the-tag-and-content-type-managers-are-offered
  ;; Window rules read both pieces of metadata, so every framework compositor
  ;; advertises the two eventless manager globals.
  (with-core-compositor (compositor)
    (let ((globals (mapcar #'srv:global-interface
                           (srv:display-globals
                            (cf:compositor-display compositor)))))
      (ok (member "xdg_toplevel_tag_manager_v1" globals :test #'string=)
          "xdg_toplevel_tag_manager_v1 is a global")
      (ok (member "wp_content_type_manager_v1" globals :test #'string=)
          "wp_content_type_manager_v1 is a global"))))

(deftest a-compositor-is-built-with-an-explicit-memory-target
  (with-core-compositor (compositor :target t)
    (ok (typep compositor 'cf:compositor))
    (ok (typep (cf:compositor-primary-output compositor) 'cf:output))
    (ok (typep (cf:compositor-display compositor) 'srv:display))
    (ok (typep (compositor:compositor-target compositor) 'render:render-target))
    (ok (eql #xFF000000 (cf:frame-pixel compositor 0 0))
        "an explicit :TARGET T starts as the cleared background")
    (ok (= (* 4 32 24) (length (cf:frame-octets compositor)))
        "readback copies the whole device target")))

(deftest a-compositor-accepts-a-caller-supplied-render-target
  (let* ((renderer (render:reference-renderer))
         (target (render:make-render-target renderer 40 30))
         (directory (make-test-directory))
         (srv:*log-level* :warn)
         (compositor (cf:make-compositor
                      :width 40 :height 30 :renderer renderer :target target
                      :display-name "compositor-target-0"
                      :runtime-dir directory)))
    (unwind-protect
         (progn
           (ok (eq target (compositor:compositor-target compositor))
               "the caller's target is used, not replaced")
           (ok (eql #xFF000000 (cf:frame-pixel compositor 39 29))))
      (srv:close-display (cf:compositor-display compositor))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))

(deftest a-compositor-can-start-without-a-target
  (with-core-compositor (compositor :target nil)
    (ok (null (compositor:compositor-target compositor))
        "no target is allocated when the caller supplies none")
    (ok (null (cf:render-frame compositor))
        "a frame with no target draws nothing and leaves the compositor usable")
    (let ((second (cf:make-output compositor :target nil :name "SECOND-0"
                                  :x 32 :y 0 :width 16 :height 12)))
      (ok (typep second 'cf:output))
      (ok (null (cf:output-target second)))
      (ok (null (compositor:render-output-frame compositor second))))))

(deftest synthetic-input-reaches-a-compositor-without-the-headless-backend
  (with-core-compositor (compositor :target t)
    (let ((fired nil))
      (cf:add-keybinding compositor "a" (lambda () (setf fired t)))
      (cf:inject-key compositor "a" :pressed)
      (cf:inject-key compositor "a" :released)
      (ok fired "INJECT-KEY dispatches through the shared input seam"))))

(deftest the-headless-adapter-supplies-a-memory-target
  (let* ((directory (make-test-directory))
         (srv:*log-level* :warn)
         (compositor (cf:make-headless-compositor
                      :width 16 :height 12
                      :display-name "compositor-headless-0"
                      :runtime-dir directory)))
    (unwind-protect
         (progn
           (ok (typep compositor 'cf:compositor))
           (ok (typep (compositor:compositor-target compositor) 'render:render-target))
           (ok (equal "HEADLESS-1"
                      (cf:output-name (cf:compositor-primary-output compositor))))
           (ok (eql #xFF000000 (cf:frame-pixel compositor 0 0))))
      (srv:close-display (cf:compositor-display compositor))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))
