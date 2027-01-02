;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Configuration: Lisp loaded into the running image, and the setters it calls.
;;;;
;;;; There is no schema and no configuration object.  A test loads a file into a headless
;;;; compositor and reads the compositor: the key table, the layouts on its workspaces, the
;;;; workspace set, the rules and the session settings.  A load that signals is reported by
;;;; the loader, and a later load replaces what the previous one installed.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.config
  (:use #:cl #:rove)
  (:documentation
   "Tests for rattoon's configuration: loading a Lisp file into a compositor.")
  (:local-nicknames
   (:srv :wayland.server)
   (:scene :cf.scene)
   (:kb :cf.keybindings)
   (:input :cf.input)
   (:cf :cf)
   (:reactor :wayland.reactor)
   (:cfg :rattoon.config)))

(in-package #:wayland.test.config)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *directory-counter* 0)

(defun make-test-directory ()
  (let ((path (format nil "/tmp/cl-wayland-config-test-~D-~D/"
                      (get-universal-time) (incf *directory-counter*))))
    (ensure-directories-exist path)
    (wayland.ffi:chmod-path (string-right-trim "/" path) #o700)
    path))

(defmacro with-directory ((directory) &body body)
  `(let ((,directory (make-test-directory)))
     (unwind-protect (locally ,@body)
       (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                  :validate t)))))

(defun write-config (directory text &key (name "init.lisp"))
  "Write TEXT as a configuration file in DIRECTORY and return its pathname."
  (let ((path (merge-pathnames name directory)))
    (with-open-file (stream path :direction :output :if-exists :supersede
                                 :if-does-not-exist :create)
      (write-string text stream))
    path))

(defun load-text (compositor text)
  "Write TEXT to a private file, load it into COMPOSITOR, and return COMPOSITOR."
  (with-directory (directory)
    (rattoon.init:load-config compositor (write-config directory text))))

(defun load-fails (compositor text)
  "Load TEXT into COMPOSITOR and return the CONFIG-ERROR it signals."
  (with-directory (directory)
    (handler-case
        (progn (rattoon.init:load-config compositor (write-config directory text))
               (error "expected ~S to be refused" text))
      (rattoon:config-error (condition) condition))))

(defmacro with-compositor ((compositor) &body body)
  "Run BODY against a headless rattoon session with no state and no config file."
  (let ((directory (gensym "DIRECTORY"))
        (session (gensym "SESSION")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let* ((,session (rattoon:start :mode :headless
                                            :width 800 :height 600
                                            :workspace-count 3
                                            :display-name "rattoon-config-test"
                                            :runtime-dir ,directory
                                            :config-path nil))
                   (,compositor (rattoon:session-compositor ,session)))
              (unwind-protect (locally ,@body)
                (rattoon:stop ,session)))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defmacro with-default-compositor ((compositor) &body body)
  "Run BODY against a headless session started with the built-in default workspace set."
  (let ((directory (gensym "DIRECTORY"))
        (session (gensym "SESSION")))
    `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let* ((,session (rattoon:start :mode :headless
                                            :width 800 :height 600
                                            :display-name "rattoon-default-test"
                                            :runtime-dir ,directory
                                            :config-path nil))
                   (,compositor (rattoon:session-compositor ,session)))
              (unwind-protect (locally ,@body)
                (rattoon:stop ,session)))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t))))))

(defun binding-for (compositor key modifiers)
  (kb:binding-for (cf:compositor-keybindings compositor) key modifiers))

;;; ---------------------------------------------------------------------------
;;; A file is Lisp
;;; ---------------------------------------------------------------------------

(deftest a-configuration-file-is-evaluated-as-lisp
  (with-compositor (compositor)
    (load-text compositor "
(defun panel-groups () (list \"1\" \"2\"))
(set-default-layout :master :master-count (length (panel-groups)))
(loop for group in (panel-groups)
      do (set-workspace-layout group :dwindle))
(define-key \"Super+q\" (kill-window))")
    (ok (= 2 (rattoon:master-count
              (rattoon:workspace-layout (rattoon:workspace-named "3" compositor))))
        "a computed value reaches the setter")
    (ok (eq :dwindle
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named "1" compositor))))
        "a loop can call a setter more than once")
    (ok (find-symbol "PANEL-GROUPS" :rattoon-user)
        "a definition the file made stays in the image")))

(deftest a-file-may-define-a-function-a-binding-calls
  (with-compositor (compositor)
    (load-text compositor "
(defvar *opened* nil)
(defun open-terminal () (setf *opened* :yes))
(define-key \"Super+Return\" (open-terminal))")
    (let ((binding (binding-for compositor "Return"
                                input:+modifier-mod4+)))
      (ok binding "the key is in the table")
      (ok (functionp (kb:keybinding-function binding)))
      (funcall (kb:keybinding-function binding))
      (ok (eq :yes (symbol-value (find-symbol "*OPENED*" :rattoon-user)))
          "and the function runs when the key does"))))

(deftest a-load-that-signals-is-a-config-error
  (with-compositor (compositor)
    (let ((condition (load-fails compositor
                                 "(set-default-layout :master)
(error \"this form broke\")")))
      (ok (search "this form broke" (rattoon:config-error-detail condition))
          "the condition says what went wrong")
      (ok (search "init.lisp" (rattoon:config-error-file condition))
          "and names the file"))))

(deftest a-check-loads-the-file-without-starting-a-session
  (with-directory (directory)
    (let ((good (write-config directory
                              "(set-default-layout :master :master-count 3)
(define-key \"Super+q\" (quit))"
                              :name "good.lisp"))
          (bad (write-config directory "(set-default-layout)" :name "bad.lisp")))
      (multiple-value-bind (valid compositor) (rattoon.init:check-config good)
        (ok valid "a file that loads is a valid configuration")
        (ok (typep compositor 'rattoon:rattoon-compositor)
            "the check evaluated it against a throwaway compositor"))
      (multiple-value-bind (valid condition) (rattoon.init:check-config bad)
        (ok (not valid) "a file that signals is not valid")
        (ok (typep condition 'rattoon:config-error) "and the error is reported"))
      (ok (null rattoon:*session*) "checking starts no user session"))))

;;; ---------------------------------------------------------------------------
;;; The setters
;;; ---------------------------------------------------------------------------

(deftest the-layout-setters-change-the-workspaces
  (with-compositor (compositor)
    (load-text compositor
               "(set-default-layout :master :master-count 2 :master-ratio 1/2)
(set-workspace-layout \"2\" :scrolling :extent-presets '(1/3 1/2 1))")
    (ok (= 2 (rattoon:master-count
              (rattoon:workspace-layout (rattoon:workspace-named "1" compositor))))
        "the default layout is on the first workspace")
    (ok (eq :scrolling
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named "2" compositor))))
        "and the named workspace has its own")
    (ok (equal '(1/3 1/2 1)
               (rattoon:scrolling-extent-presets
                (rattoon:workspace-layout (rattoon:workspace-named "2" compositor))))
        "with the column presets it named")))

(deftest set-default-layout-supplies-a-new-workspaces-layout
  (with-compositor (compositor)
    (load-text compositor "(set-default-layout :dwindle)")
    (let ((created (rattoon:create-workspace :name "later" :compositor compositor)))
      (ok (eq :dwindle
              (rattoon:layout-name (rattoon:workspace-layout created)))
          "a workspace created after SET-DEFAULT-LAYOUT starts with that layout"))))

(deftest a-workspace-layout-called-again-replaces-the-first
  (with-compositor (compositor)
    (load-text compositor
               "(set-workspace-layout \"2\" :master)
(set-workspace-layout \"2\" :dwindle)")
    (ok (eq :dwindle
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named "2" compositor))))
        "the later call is the one in force")))

(deftest layout-policy-options-reach-the-policy
  (with-compositor (compositor)
    (load-text compositor
               "(set-default-layout :master :position :right :new-on-top t
                                    :new-becomes-master t)
(set-workspace-layout \"2\" :dwindle :preserve-split t :new-toward-cursor t)
(set-workspace-layout \"3\" :scrolling :center-underfull-strip t
                                 :center-focused \"on-overflow\"
                                 :default-extent-fraction 1/3)")
    (let ((master (rattoon:workspace-layout (rattoon:workspace-named "1" compositor)))
          (dwindle (rattoon:workspace-layout (rattoon:workspace-named "2" compositor)))
          (scrolling (rattoon:workspace-layout (rattoon:workspace-named "3" compositor))))
      (ok (eq :right (rattoon:master-position master))
          "the master column can sit on the right")
      (ok (rattoon:master-new-on-top master)
          "new stack frames go on top")
      (ok (rattoon:master-new-becomes-master master)
          "and a newcomer can become a master")
      (ok (rattoon:dwindle-preserve-split dwindle)
          "dwindle can preserve the parent split's axis")
      (ok (rattoon:dwindle-new-toward-cursor dwindle)
          "and split toward the pointer")
      (ok (rattoon:scrolling-center-underfull-strip scrolling)
          "a scrolling strip can centre itself when underfull")
      (ok (eq :on-overflow (rattoon:scrolling-center-focused scrolling))
          "the centring policy accepts its underscore string spelling")
      (ok (= 1/3 (rattoon:scrolling-default-extent scrolling))
          "default-extent-fraction is an alias for default-extent"))))

(deftest a-layout-policy-refuses-an-unknown-choice
  (with-compositor (compositor)
    (let ((condition (load-fails compositor
                                 "(set-default-layout :master :position :middle)")))
      (ok (search ":position" (rattoon:config-error-detail condition))
          "an unknown master position is refused by name"))
    (let ((condition (load-fails compositor
                                 "(set-workspace-layout \"1\" :scrolling :center-focused :sometimes)")))
      (ok (search ":center-focused" (rattoon:config-error-detail condition))
          "an unknown scrolling centring policy is refused by name"))))

(deftest a-virtual-output-is-configured-like-a-screen
  (with-compositor (compositor)
    (load-text compositor
               "(add-virtual-output :name \"virt-1\" :mode \"640x480\" :scale 2)
(define-workspace \"a\" :output \"virt-1\")")
    (let ((output (rattoon:output-named "virt-1" compositor)))
      (ok output "the file declared a virtual output")
      (ok (rattoon:output-virtual-p output))
      (ok (= 640 (rattoon:output-width output)))
      (ok (= 480 (rattoon:output-height output)))
      (ok (= 2 (rattoon:output-scale output)))
      (ok (rattoon:output-workspace output "a")
          "its declared workspace came from the file")
      (ok (= 1 (rattoon:output-workspace-count output))
          "and replaced the built-in default workspace")
      ;; A reload repeats the declaration; it must update rather than duplicate.
      (load-text compositor
                 "(add-virtual-output :name \"virt-1\" :mode \"800x600\" :scale 1)")
      (ok (= 2 (length (rattoon:compositor-outputs compositor)))
          "a reload did not add a second screen")
      (ok (= 800 (rattoon:output-width (rattoon:output-named "virt-1" compositor)))
          "and applied the new mode")
      (rattoon:remove-virtual-output "virt-1" compositor)
      (ok (= 1 (length (rattoon:compositor-outputs compositor)))))))

(deftest decoration-colours-are-converted
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :border-width 3 :border-active \"#ff0000\"
                                :client-side t)")
    (ok (= 3 (rattoon:decoration-border-width (rattoon:compositor-decoration compositor))))
    (ok (= #xFFFF0000 (rattoon:decoration-border-active
                       (rattoon:compositor-decoration compositor)))
        "a colour string becomes the renderer's premultiplied value")
    (ok (eq t (rattoon:compositor-client-side-decorations compositor)))))

(deftest decoration-drag-opacity-is-checked-and-prefer-no-csd-is-stored
  (with-compositor (compositor)
    (load-text compositor "(set-decoration :drag-opacity 0.75 :prefer-no-csd t)")
    (ok (= 0.75d0 (rattoon:decoration-drag-opacity
                   (rattoon:compositor-decoration compositor)))
        "the drag opacity is kept on the decoration")
    (ok (eq t (rattoon:compositor-prefer-no-csd compositor))
        "prefer-no-csd is stored on the session")
    (let ((condition (load-fails compositor
                                 "(set-decoration :drag-opacity 1.5)")))
      (ok (search "drag-opacity" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a drag opacity outside 0 to 1 is refused with a message naming it"))
    (load-text compositor "(set-decoration :border-width 1)")
    (ok (eq nil (rattoon:compositor-prefer-no-csd compositor))
        "a reload that omits :prefer-no-csd goes back to agreeing with clients")
    (ok (= 1d0 (rattoon:decoration-drag-opacity
                (rattoon:compositor-decoration compositor)))
        "and :drag-opacity defaults to one")))

(deftest shadow-title-bar-modes-and-title-align-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :shadow-enabled nil :shadow-softness 14
                                :bar :forced :title-align :center)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq nil (rattoon:decoration-shadow-enabled decoration))
          "the shadow switch is kept on the decoration")
      (ok (= 14 (rattoon:decoration-shadow-blur decoration))
          "and the softness alias sets the shadow blur")
      (ok (eq :always (rattoon:decoration-bar decoration))
          "Umbriel's forced title bar mode is rattoon's always")
      (ok (eq :center (rattoon:decoration-title-align decoration))
          "and the title alignment is kept"))
    (load-text compositor "(set-decoration :bar :negotiated :shadow-enabled t)")
    (ok (eq :negotiated
            (rattoon:decoration-bar (rattoon:compositor-decoration compositor)))
        "negotiated is a title bar mode of its own")
    (load-text compositor "(set-decoration :bar :on :title-align \"right\")")
    (ok (eq :auto (rattoon:decoration-bar (rattoon:compositor-decoration compositor)))
        ":on is the auto mode")
    (ok (eq :right (rattoon:decoration-title-align
                    (rattoon:compositor-decoration compositor)))
        "and a string title alignment is accepted")
    (load-text compositor
               "(set-decoration :bar :off :shadow-softness 6 :shadow-blur 9)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :never (rattoon:decoration-bar decoration))
          ":off is the never mode")
      (ok (= 9 (rattoon:decoration-shadow-blur decoration))
          ":shadow-blur wins when both it and the softness alias are given"))
    (let ((condition (load-fails compositor "(set-decoration :bar :beside)")))
      (ok (search "bar" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown title bar mode is refused with a message naming it"))
    (let ((condition
            (load-fails compositor "(set-decoration :title-align :justified)")))
      (ok (search "title-align" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown title alignment is refused naming the option"))
    (let ((condition
            (load-fails compositor "(set-decoration :shadow-softness -1)")))
      (ok (search "shadow-softness" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a negative shadow softness is refused naming the alias"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:shadow-enabled nil :bar :forced :title-align :right))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor)) :decoration)))
      (ok (eq nil (getf decoration :shadow-enabled))
          "a window rule can turn the shadow off")
      (ok (eq :always (getf decoration :bar))
          "and carries a canonical bar mode")
      (ok (eq :right (getf decoration :title-align))
          "and a title alignment"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq t (rattoon:decoration-shadow-enabled decoration))
          "a reload restores the shadow switch")
      (ok (zerop (rattoon:decoration-shadow-blur decoration))
          "and the shadow softness default")
      (ok (eq :auto (rattoon:decoration-bar decoration))
          "and the auto bar mode")
      (ok (eq :left (rattoon:decoration-title-align decoration))
          "and left title alignment"))))

(deftest outer-border-is-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :border-width 2 :outer-border-width 5
                                :outer-border-colour \"#112233\")")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (= 5 (rattoon:decoration-outer-border-width decoration))
          "the outer border width is kept on the decoration")
      (ok (= #xFF112233 (rattoon:decoration-outer-border-colour decoration))
          "and its colour is parsed as a renderer colour"))
    (let ((condition (load-fails compositor "(set-decoration :outer-border-width -1)")))
      (ok (search "outer-border-width" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a negative outer border width is refused naming the option"))
    (let ((condition (load-fails compositor "(set-decoration :outer-border-width \"wide\")")))
      (ok (search "outer-border-width" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a non-integer outer border width is refused too"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:outer-border-width 7 :outer-border-colour \"#445566\"))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor)) :decoration)))
      (ok (= 7 (getf decoration :outer-border-width))
          "a window rule can override the outer border width")
      (ok (= #xFF445566 (getf decoration :outer-border-colour))
          "and its colour"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (zerop (rattoon:decoration-outer-border-width decoration))
          "a reload restores the zero outer border default")
      (ok (= #xFF2A2A2A (rattoon:decoration-outer-border-colour decoration))
          "and the default outer border colour"))))

(deftest corner-shape-is-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor "(set-decoration :radius 10 :corner-shape :smooth)")
    (ok (eq :smooth
            (rattoon:decoration-corner-shape
             (rattoon:compositor-decoration compositor)))
        "the corner shape is kept on the decoration")
    (load-text compositor "(set-decoration :corner-shape \"circular\")")
    (ok (eq :circular
            (rattoon:decoration-corner-shape
             (rattoon:compositor-decoration compositor)))
        "and its string spelling is accepted")
    (let ((condition
            (load-fails compositor "(set-decoration :corner-shape :sharp)")))
      (ok (search "corner-shape" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown corner shape is refused naming the option"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:corner-shape :smooth))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor))
                            :decoration)))
      (ok (eq :smooth (getf decoration :corner-shape))
          "a window rule can override the corner shape"))
    (load-text compositor "(set-decoration :border-width 1)")
    (ok (eq :circular
            (rattoon:decoration-corner-shape
             (rattoon:compositor-decoration compositor)))
        "a reload restores the circular default")))

(deftest tab-bar-label-and-visibility-settings-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :title-format \"{index}: {app_id}\"
                                :visible nil :hide-when-single t)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (string= "{index}: {app_id}"
                   (rattoon:decoration-title-format decoration))
          "the tab label template is kept on the decoration")
      (ok (eq nil (rattoon:decoration-visible decoration))
          "and :visible is stored")
      (ok (eq t (rattoon:decoration-hide-when-single decoration))
          "and :hide-when-single is stored"))
    (let ((condition
            (load-fails compositor "(set-decoration :title-format :title)")))
      (ok (search "title-format" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a non-string tab label template is refused naming the option"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:title-format \"{title}\" :visible t
                                :hide-when-single nil))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor))
                            :decoration)))
      (ok (equal "{title}" (getf decoration :title-format))
          "a window rule can override the tab label template")
      (ok (eq t (getf decoration :visible))
          "and the bar visibility")
      (ok (eq nil (getf decoration :hide-when-single))
          "and the single-client bar rule"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (string= "{title}" (rattoon:decoration-title-format decoration))
          "a reload restores the default tab label template")
      (ok (eq t (rattoon:decoration-visible decoration))
          "the visible default")
      (ok (eq nil (rattoon:decoration-hide-when-single decoration))
          "and the hide-when-single default"))))

(deftest tab-overflow-settings-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor "(set-decoration :max-tabs 3 :overflow :scroll)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (= 3 (rattoon:decoration-max-tabs decoration))
          "the tab count cap is kept on the decoration")
      (ok (eq :scroll (rattoon:decoration-overflow decoration))
          "and the overflow mode is stored"))
    (load-text compositor "(set-decoration :overflow \"shrink\")")
    (ok (eq :shrink
            (rattoon:decoration-overflow
             (rattoon:compositor-decoration compositor)))
        "the string spelling of shrink is accepted")
    (let ((condition (load-fails compositor "(set-decoration :max-tabs 65)")))
      (ok (search "max-tabs" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a max-tabs above 64 is refused naming the option"))
    (let ((condition (load-fails compositor "(set-decoration :max-tabs -1)")))
      (ok (search "max-tabs" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a negative max-tabs is refused too"))
    (let ((condition (load-fails compositor "(set-decoration :overflow :wrap)")))
      (ok (search "overflow" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown overflow mode is refused naming the option"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:max-tabs 4 :overflow :scroll))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor))
                            :decoration)))
      (ok (= 4 (getf decoration :max-tabs))
          "a window rule can override the tab count cap")
      (ok (eq :scroll (getf decoration :overflow))
          "and the overflow mode"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (zerop (rattoon:decoration-max-tabs decoration))
          "a reload restores the show-every-tab default")
      (ok (eq :shrink (rattoon:decoration-overflow decoration))
          "and the shrink overflow default"))))

(deftest tab-bar-attach-gap-and-colour-settings-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :attach :joined :gap 12
                  :tab-bar-background \"#101010\" :tab-bar-text \"#ffffff\"
                  :tab-bar-active \"#7aa3ff\" :tab-bar-active-text \"#141419\"
                  :tab-bar-active-unfocused \"#292933\"
                  :tab-bar-active-unfocused-text \"#e8e8ea\"
                  :tab-bar-gap \"#0d0d10\")")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :joined (rattoon:decoration-attach decoration))
          "the attach mode is kept on the decoration")
      (ok (= 12 (rattoon:decoration-gap decoration))
          "and the gap beside the bar")
      (ok (= #xFF101010 (rattoon:decoration-tab-bar-background decoration))
          "and the background slot colour")
      (ok (= #xFFFFFFFF (rattoon:decoration-tab-bar-text decoration))
          "the inactive tab text colour")
      (ok (= #xFF7AA3FF (rattoon:decoration-tab-bar-active decoration))
          "the active slot colour")
      (ok (= #xFF141419 (rattoon:decoration-tab-bar-active-text decoration))
          "the active text colour")
      (ok (= #xFF292933 (rattoon:decoration-tab-bar-active-unfocused decoration))
          "the unfocused active slot colour")
      (ok (= #xFFE8E8EA (rattoon:decoration-tab-bar-active-unfocused-text decoration))
          "the unfocused active text colour")
      (ok (= #xFF0D0D10 (rattoon:decoration-tab-bar-gap decoration))
          "and the gap colour between slots"))
    (load-text compositor "(set-decoration :attach \"none\" :gap -1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :none (rattoon:decoration-attach decoration))
          "the string spelling of attach is accepted")
      (ok (= -1 (rattoon:decoration-gap decoration))
          "and -1 means follow the layout gap"))
    (let ((condition (load-fails compositor "(set-decoration :attach :floating)")))
      (ok (search "attach" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown attach mode is refused naming the option"))
    (let ((condition (load-fails compositor "(set-decoration :gap 501)")))
      (ok (search "gap" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a gap above 500 is refused naming the option"))
    (let ((condition (load-fails compositor "(set-decoration :gap -2)")))
      (ok (search "gap" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a gap below -1 is refused too"))
    (let ((condition
            (load-fails compositor "(set-decoration :tab-bar-active \"#12345\")")))
      (ok (search "tab-bar-active" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a malformed tab-bar colour is refused naming the option"))
    (let ((condition
            (load-fails compositor
                        "(set-decoration :tab-bar-urgent \"#ff0000\")")))
      (ok (search "tab-bar-urgent" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an urgent colour is refused by name until urgency is tracked"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:attach :none :gap 6
                                :tab-bar-background \"#202020\"))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor))
                            :decoration)))
      (ok (eq :none (getf decoration :attach))
          "a window rule can override the attach mode")
      (ok (= 6 (getf decoration :gap))
          "and the gap")
      (ok (= #xFF202020 (getf decoration :tab-bar-background))
          "and a tab-bar colour"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :framed (rattoon:decoration-attach decoration))
          "a reload restores the framed default")
      (ok (= -1 (rattoon:decoration-gap decoration))
          "and the follow-layout-gap default")
      (ok (null (rattoon:decoration-tab-bar-background decoration))
          "and clears the background slot colour")
      (ok (null (rattoon:decoration-tab-bar-text decoration))
          "and the inactive tab text colour")
      (ok (null (rattoon:decoration-tab-bar-active decoration))
          "and the active slot colour")
      (ok (null (rattoon:decoration-tab-bar-active-text decoration))
          "and the active text colour")
      (ok (null (rattoon:decoration-tab-bar-active-unfocused decoration))
          "and the unfocused active slot colour")
      (ok (null (rattoon:decoration-tab-bar-active-unfocused-text decoration))
          "and the unfocused active text colour")
      (ok (null (rattoon:decoration-tab-bar-gap decoration))
          "and the gap colour"))))

(deftest tab-bar-padding-radius-and-side-positions-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :bar-position :left :tab-bar-padding 8
                  :tab-bar-corner-radius 6)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :left (rattoon:decoration-bar-position decoration))
          "a side bar position is kept on the decoration")
      (ok (= 8 (rattoon:decoration-tab-bar-padding decoration))
          "and the label padding")
      (ok (= 6 (rattoon:decoration-tab-bar-corner-radius decoration))
          "and the slot corner radius"))
    (load-text compositor
               "(set-decoration :bar-position \"right\" :tab-bar-padding 0
                  :tab-bar-corner-radius -1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :right (rattoon:decoration-bar-position decoration))
          "the string spelling of a side bar is accepted")
      (ok (zerop (rattoon:decoration-tab-bar-padding decoration))
          "zero padding is allowed")
      (ok (= -1 (rattoon:decoration-tab-bar-corner-radius decoration))
          "and -1 means follow the frame radius"))
    (let ((condition
            (load-fails compositor "(set-decoration :bar-position :middle)")))
      (ok (search "bar-position" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown bar position is refused naming the option"))
    (let ((condition
            (load-fails compositor "(set-decoration :tab-bar-padding 65)")))
      (ok (search "tab-bar-padding" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "padding above 64 is refused naming the option"))
    (let ((condition
            (load-fails compositor "(set-decoration :tab-bar-corner-radius 101)")))
      (ok (search "tab-bar-corner-radius" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a corner radius above 100 is refused naming the option"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:bar-position :right :tab-bar-padding 12
                                :tab-bar-corner-radius 4))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor))
                            :decoration)))
      (ok (eq :right (getf decoration :bar-position))
          "a window rule can override the bar side")
      (ok (= 12 (getf decoration :tab-bar-padding))
          "and the padding")
      (ok (= 4 (getf decoration :tab-bar-corner-radius))
          "and the slot corner radius"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :top (rattoon:decoration-bar-position decoration))
          "a reload restores the top bar default")
      (ok (= 4 (rattoon:decoration-tab-bar-padding decoration))
          "and the four-pixel padding default")
      (ok (= -1 (rattoon:decoration-tab-bar-corner-radius decoration))
          "and the follow-radius default"))))

(deftest set-colors-parses-validates-and-feeds-decoration-defaults
  (with-compositor (compositor)
    (load-text compositor
               "(set-colors :background \"#141419\" :text-primary \"#e8e8ea\"
                  :text-muted \"#8a8a92\" :accent-primary \"#7aa3ff\"
                  :accent-secondary \"#f5c96b\" :warning \"#f5c96b\"
                  :error \"#ff6b6b\" :insert-hint \"#7fc8ff80\"
                  :backdrop \"#102030\" :shadow \"#0000007f\"
                  :border-focused \"#ff0000\" :border-unfocused \"#00ff00\"
                  :border-outer \"#0000ff\"
                  :overview-background-tint \"#101014\"
                  :overview-workspace-background \"#202020\"
                  :overview-badge \"#303030\" :overview-frame \"#404040\"
                  :title-bar-background \"#112233\"
                  :title-bar-background-unfocused \"#223344\"
                  :title-bar-text \"#ffffff\"
                  :title-bar-text-unfocused \"#aabbcc\"
                  :title-bar-close \"#ff6b6b\"
                  :title-bar-close-glyph \"#141419\"
                  :title-bar-close-glyph-hover \"#aa0000\"
                  :title-bar-maximize \"#7aa3ff\"
                  :title-bar-maximize-glyph \"#141419\"
                  :title-bar-maximize-glyph-hover \"#0055aa\"
                  :title-bar-minimize \"#ffd166\"
                  :title-bar-minimize-glyph \"#141419\"
                  :title-bar-minimize-glyph-hover \"#aa8800\"
                  :tab-bar-background \"#101010\" :tab-bar-text \"#00ff00\"
                  :tab-bar-active \"#0000ff\" :tab-bar-active-text \"#ffff00\"
                  :tab-bar-active-unfocused \"#333333\"
                  :tab-bar-active-unfocused-text \"#cccccc\"
                  :tab-bar-gap \"#ff00ff\")")
    (let ((palette (rattoon:compositor-colours compositor)))
      (ok (= #xFF141419 (rattoon:colour-palette-background palette))
          "a top-level palette colour is parsed")
      (ok (= #xFFE8E8EA (rattoon:colour-palette-text-primary palette))
          "the primary text colour")
      (ok (= #xFF8A8A92 (rattoon:colour-palette-text-muted palette))
          "the muted text colour")
      (ok (= #xFF7AA3FF (rattoon:colour-palette-accent-primary palette))
          "the primary accent")
      (ok (= #xFFF5C96B (rattoon:colour-palette-accent-secondary palette))
          "the secondary accent")
      (ok (= #xFFF5C96B (rattoon:colour-palette-warning palette))
          "the warning colour")
      (ok (= #xFFFF6B6B (rattoon:colour-palette-error palette))
          "the error colour")
      (ok (= (rattoon::parse-colour "#7fc8ff80")
             (rattoon:colour-palette-insert-hint palette))
          "an alpha colour is premultiplied like any other")
      (ok (= #xFF102030 (rattoon:colour-palette-backdrop palette))
          "the backdrop colour")
      (ok (= (rattoon::parse-colour "#0000007f")
             (rattoon:colour-palette-shadow palette))
          "the shadow colour")
      (ok (= #xFFFF0000 (rattoon:colour-palette-border-focused palette))
          "the focused border colour")
      (ok (= #xFF00FF00 (rattoon:colour-palette-border-unfocused palette))
          "the unfocused border colour")
      (ok (= #xFF0000FF (rattoon:colour-palette-border-outer palette))
          "the outer border colour")
      (ok (= #xFF101014 (rattoon:colour-palette-overview-background-tint palette))
          "the overview sheet colour")
      (ok (= #xFF202020 (rattoon:colour-palette-overview-workspace-background palette))
          "the overview tile colour")
      (ok (= #xFF303030 (rattoon:colour-palette-overview-badge palette))
          "the overview badge colour")
      (ok (= #xFF404040 (rattoon:colour-palette-overview-frame palette))
          "rattoon's overview frame colour")
      (ok (= #xFF112233 (rattoon:colour-palette-title-bar-background palette))
          "the focused title-bar background")
      (ok (= #xFF223344 (rattoon:colour-palette-title-bar-background-unfocused palette))
          "the unfocused title-bar background")
      (ok (= #xFFFFFFFF (rattoon:colour-palette-title-bar-text palette))
          "the focused title-bar text colour")
      (ok (= #xFFAABBCC (rattoon:colour-palette-title-bar-text-unfocused palette))
          "the unfocused title-bar text colour")
      (ok (= #xFFFF6B6B (rattoon:colour-palette-title-bar-close palette))
          "the close button fill colour")
      (ok (= #xFF141419 (rattoon:colour-palette-title-bar-close-glyph palette))
          "the close button resting symbol colour")
      (ok (= #xFFAA0000 (rattoon:colour-palette-title-bar-close-glyph-hover palette))
          "the close button hover symbol colour")
      (ok (= #xFF7AA3FF (rattoon:colour-palette-title-bar-maximize palette))
          "the maximize button fill colour")
      (ok (= #xFF141419 (rattoon:colour-palette-title-bar-maximize-glyph palette))
          "the maximize button resting symbol colour")
      (ok (= #xFF0055AA (rattoon:colour-palette-title-bar-maximize-glyph-hover palette))
          "the maximize button hover symbol colour")
      (ok (= #xFFFFD166 (rattoon:colour-palette-title-bar-minimize palette))
          "the minimize button fill colour")
      (ok (= #xFF141419 (rattoon:colour-palette-title-bar-minimize-glyph palette))
          "the minimize button resting symbol colour")
      (ok (= #xFFAA8800 (rattoon:colour-palette-title-bar-minimize-glyph-hover palette))
          "the minimize button hover symbol colour")
      (ok (= #xFF101010 (rattoon:colour-palette-tab-bar-background palette))
          "the tab-bar background colour")
      (ok (= #xFF00FF00 (rattoon:colour-palette-tab-bar-text palette))
          "the tab-bar text colour")
      (ok (= #xFF0000FF (rattoon:colour-palette-tab-bar-active palette))
          "the focused active tab colour")
      (ok (= #xFFFFFF00 (rattoon:colour-palette-tab-bar-active-text palette))
          "the focused active tab text colour")
      (ok (= #xFF333333 (rattoon:colour-palette-tab-bar-active-unfocused palette))
          "the unfocused active tab colour")
      (ok (= #xFFCCCCCC
             (rattoon:colour-palette-tab-bar-active-unfocused-text palette))
          "the unfocused active tab text colour")
      (ok (= #xFFFF00FF (rattoon:colour-palette-tab-bar-gap palette))
          "and the tab gap colour"))
    (load-text compositor
               "(set-colors :border-focused \"#ff0000\" :border-unfocused \"#00ff00\"
                  :title-bar-background \"#112233\" :tab-bar-active \"#0000ff\")
                (set-decoration :border-width 1 :border-active \"#00ffff\")")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (= #xFF00FFFF (rattoon:decoration-border-active decoration))
          "an explicit SET-DECORATION colour wins over the palette")
      (ok (= #xFF00FF00 (rattoon:decoration-border-inactive decoration))
          "while an omitted border colour follows the palette")
      (ok (= #xFF112233 (rattoon:decoration-background-active decoration))
          "and the title-bar background feeds the frame background")
      (ok (= #xFF0000FF (rattoon:decoration-tab-bar-active decoration))
          "and the tab-bar table feeds the tab-bar defaults"))
    (load-text compositor
               "(set-colors :border-focused \"#ff0000\" :border-unfocused \"#00ff00\"
                  :title-bar-background \"#112233\" :tab-bar-active \"#0000ff\")
                (set-decoration :border-width 1 :border-active \"#00ffff\")
                (set-colors :border-focused \"#0000ff\" :border-unfocused \"#00ffff\"
                  :title-bar-background \"#445566\" :tab-bar-active \"#ff0000\")")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (= #xFF00FFFF (rattoon:decoration-border-active decoration))
          "a later palette change still leaves an explicit decoration key alone")
      (ok (= #xFF00FFFF (rattoon:decoration-border-inactive decoration))
          "while a palette-driven decoration key follows the new palette")
      (ok (= #xFF445566 (rattoon:decoration-background-active decoration))
          "including the title-bar background")
      (ok (= #xFFFF0000 (rattoon:decoration-tab-bar-active decoration))
          "and the tab-bar defaults"))
    (load-text compositor "(set-colors :tab-bar-active nil :backdrop nil)")
    (let ((palette (rattoon:compositor-colours compositor)))
      (ok (null (rattoon:colour-palette-tab-bar-active palette))
          "the tab-bar table and backdrop accept NIL")
      (ok (null (rattoon:colour-palette-backdrop palette))
          "with NIL meaning leave the existing background showing"))
    (let ((condition
            (load-fails compositor "(set-colors :border-focused \"#12345\")")))
      (ok (search "border-focused" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a malformed palette colour is refused naming the option"))
    (let ((condition (load-fails compositor "(set-colors :text-primary nil)")))
      (ok (search "text-primary" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a required palette colour refuses NIL naming the option"))
    (let ((condition (load-fails compositor "(set-colors :nonsense \"#ffffff\")")))
      (ok (search "nonsense" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown palette key is refused by name"))
    (let ((condition (load-fails compositor "(set-colors :tab-bar-urgent \"#ff0000\")")))
      (ok (search "tab-bar-urgent" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "urgent tab-bar colours are refused by name"))
    (let ((condition
            (load-fails compositor "(set-colors :title-bar-close \"#12345\")")))
      (ok (search "title-bar-close" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a malformed title-bar button colour is refused naming the option"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((palette (rattoon:compositor-colours compositor))
          (decoration (rattoon:compositor-decoration compositor)))
      (ok (= #xFF4A90D9 (rattoon:colour-palette-border-focused palette))
          "a reload restores the default focused border colour")
      (ok (= #xFF101010 (rattoon:colour-palette-overview-background-tint palette))
          "and the default overview sheet colour")
      (ok (null (rattoon:colour-palette-tab-bar-active palette))
          "and clears the tab-bar table")
      (ok (null (rattoon:colour-palette-backdrop palette))
          "and the backdrop override")
      (ok (= #xFF4A90D9 (rattoon:decoration-border-active decoration))
          "and the frame decoration follows the restored palette"))))

(deftest title-bar-buttons-and-colours-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-decoration :bar :always :bar-height 30
                  :button-position \"left\"
                  :buttons '(:minimize \"maximize\" :close)
                  :button-size 20 :button-gap 6 :button-padding 4
                  :button-corner-radius 7 :button-glyph :always
                  :button-glyph-size 10 :button-glyph-stroke 1.5
                  :button-background nil
                  :title-bar-close \"#ff0000\"
                  :title-bar-maximize \"#00ff00\"
                  :title-bar-minimize \"#0000ff\")")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq :left (rattoon:decoration-button-position decoration))
          "the button side is kept on the decoration")
      (ok (equal '(:minimize :maximize :close)
                 (rattoon:decoration-buttons decoration))
          "the button list is normalized to keywords in title-outward order")
      (ok (= 20 (rattoon:decoration-button-size decoration))
          "the button size is kept")
      (ok (= 6 (rattoon:decoration-button-gap decoration))
          "the button gap is kept")
      (ok (= 4 (rattoon:decoration-button-padding decoration))
          "the button padding is kept")
      (ok (= 7 (rattoon:decoration-button-corner-radius decoration))
          "the button corner radius is kept")
      (ok (eq :always (rattoon:decoration-button-glyph decoration))
          "the glyph mode is kept")
      (ok (= 10 (rattoon:decoration-button-glyph-size decoration))
          "the glyph size is kept")
      (ok (= 1.5d0 (rattoon:decoration-button-glyph-stroke decoration))
          "the glyph stroke is kept")
      (ok (eq nil (rattoon:decoration-button-background decoration))
          "the background switch is kept")
      (ok (= #xFFFF0000 (rattoon:decoration-title-bar-close decoration))
          "the close fill colour is kept")
      (ok (= #xFF00FF00 (rattoon:decoration-title-bar-maximize decoration))
          "the maximize fill colour is kept")
      (ok (= #xFF0000FF (rattoon:decoration-title-bar-minimize decoration))
          "the minimize fill colour is kept"))
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
                  :decoration '(:buttons (:close) :button-position :right
                                :button-glyph :hover :button-background t))")
    (let ((decoration (getf (first (rattoon:compositor-rules compositor))
                            :decoration)))
      (ok (equal '(:close) (getf decoration :buttons))
          "a window rule can replace the title-bar button list")
      (ok (eq :right (getf decoration :button-position))
          "and the button side")
      (ok (eq :hover (getf decoration :button-glyph))
          "and the glyph mode"))
    (dolist (entry '(("(set-decoration :buttons '(:minimize :minimize))" "buttons")
                     ("(set-decoration :buttons '(:unknown))" "buttons")
                     ("(set-decoration :buttons :close)" "buttons")
                     ("(set-decoration :button-position :middle)" "button-position")
                     ("(set-decoration :button-size 0)" "button-size")
                     ("(set-decoration :button-size 129)" "button-size")
                     ("(set-decoration :button-gap 101)" "button-gap")
                     ("(set-decoration :button-padding -2)" "button-padding")
                     ("(set-decoration :button-corner-radius 101)" "button-corner-radius")
                     ("(set-decoration :button-glyph :sometimes)" "button-glyph")
                     ("(set-decoration :button-glyph-size 0)" "button-glyph-size")
                     ("(set-decoration :button-glyph-stroke 0.4)" "button-glyph-stroke")
                     ("(set-decoration :button-glyph-stroke 17)" "button-glyph-stroke")
                     ("(set-decoration :title-bar-close nil)" "title-bar-close")))
      (destructuring-bind (form option) entry
        (let ((condition (load-fails compositor form)))
          (ok (search option (rattoon:config-error-detail condition)
                      :test #'char-equal)
              (format nil "~A is refused naming the option" form)))))
    (load-text compositor
               "(set-colors :title-bar-close \"#abcdef\"
                            :title-bar-maximize-glyph \"#123456\")
                (set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (= #xFFABCDEF (rattoon:decoration-title-bar-close decoration))
          "a palette button colour feeds the decoration default")
      (ok (= #xFF123456 (rattoon:decoration-title-bar-maximize-glyph decoration))
          "including a resting symbol colour"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (null (rattoon:decoration-buttons decoration))
          "a reload restores the default buttonless bar")
      (ok (eq :right (rattoon:decoration-button-position decoration))
          "and the default button side")
      (ok (= -1 (rattoon:decoration-button-size decoration))
          "and the derived button size")
      (ok (= 8 (rattoon:decoration-button-gap decoration))
          "and the default gap")
      (ok (= -1 (rattoon:decoration-button-padding decoration))
          "and the matched padding")
      (ok (= -1 (rattoon:decoration-button-corner-radius decoration))
          "and the follow-radius default")
      (ok (eq :hover (rattoon:decoration-button-glyph decoration))
          "and the hover-only glyph default")
      (ok (= -1 (rattoon:decoration-button-glyph-size decoration))
          "and the derived glyph size")
      (ok (= -1 (rattoon:decoration-button-glyph-stroke decoration))
          "and the derived glyph stroke")
      (ok (eq t (rattoon:decoration-button-background decoration))
          "and the default background switch")
      (ok (= #xFFFF6B6B (rattoon:decoration-title-bar-close decoration))
          "and the default button colours"))))

(deftest opaque-fullscreen-is-stored-and-reset
  (with-compositor (compositor)
    (load-text compositor "(set-decoration :opaque-fullscreen t)")
    (ok (eq t (rattoon:compositor-opaque-fullscreen compositor))
        ":opaque-fullscreen is stored on the session")
    (ok (eq t (rattoon:compositor-opaque-fullscreen compositor))
        "and its exported accessor answers it")
    (load-text compositor "(set-decoration :opaque-fullscreen nil)")
    (ok (eq nil (rattoon:compositor-opaque-fullscreen compositor))
        "a later call can turn it off")
    (load-text compositor "(set-decoration :opaque-fullscreen t)")
    (load-text compositor "(set-decoration :border-width 1)")
    (ok (eq nil (rattoon:compositor-opaque-fullscreen compositor))
        "a reload that omits it restores the default")))

(deftest blur-policy-is-validated-and-reset
  (with-compositor (compositor)
    (let ((settings (rattoon::blur-settings-of compositor)))
      (ok (eq t (rattoon:blur-settings-enabled settings))
          "the blur master switch defaults on")
      (ok (zerop (rattoon:blur-settings-radius settings))
          "with a zero fallback radius")
      (ok (eq t (rattoon:blur-settings-client-requests settings))
          "client requests default on")
      (ok (eq t (rattoon:blur-settings-optimized settings))
          "the optimized path defaults on")
      (ok (= 1 (rattoon:blur-settings-passes settings))
          "one kernel pass preserves the previous blur")
      (ok (zerop (rattoon:blur-settings-noise settings))
          "no noise by default")
      (ok (and (= 1 (rattoon:blur-settings-brightness settings))
               (= 1 (rattoon:blur-settings-contrast settings))
               (= 1 (rattoon:blur-settings-saturation settings)))
          "and unit colour adjustments"))
    (load-text compositor
               "(set-blur :enabled t :radius 8 :client-requests nil :optimized nil
                          :passes 3 :noise 0.25 :brightness 1.2 :contrast 0.8
                          :saturation 1.5)")
    (let ((settings (rattoon:compositor-blur-settings compositor)))
      (ok (eq t (rattoon:blur-settings-enabled settings))
          "the enabled switch is stored on the session")
      (ok (= 8 (rattoon:blur-settings-radius settings))
          "and so is the fallback radius")
      (ok (eq nil (rattoon:blur-settings-client-requests settings))
          "client-requested blur can be turned off")
      (ok (eq nil (rattoon:blur-settings-optimized settings))
          "optimized blur can be turned off")
      (ok (= 3 (rattoon:blur-settings-passes settings))
          "the pass count is stored")
      (ok (= 0.25d0 (rattoon:blur-settings-noise settings))
          "the noise amount is stored")
      (ok (and (< (abs (- 1.2d0 (rattoon:blur-settings-brightness settings)))
                  1d-5)
               (< (abs (- 0.8d0 (rattoon:blur-settings-contrast settings)))
                  1d-5)
               (= 1.5d0 (rattoon:blur-settings-saturation settings)))
          "and the three colour multipliers are stored"))
    (ok (zerop (srv:display-background-effect-capabilities
                (cf:compositor-display compositor)))
        "with client requests off no blur capability is advertised")
    (load-text compositor "(set-blur :radius 6)(set-blur :enabled nil)")
    (let ((settings (rattoon:compositor-blur-settings compositor)))
      (ok (eq nil (rattoon:blur-settings-enabled settings))
          "a later SET-BLUR can turn the switch off")
      (ok (= 6 (rattoon:blur-settings-radius settings))
          "without losing the radius an earlier call set"))
    (load-text compositor "(set-blur :enabled t :client-requests t)")
    (ok (= srv:+background-effect-capability-blur+
           (srv:display-background-effect-capabilities
            (cf:compositor-display compositor)))
        "enabled plus client-requests advertises the blur capability")
    (flet ((refused (text)
             (load-fails compositor text)))
      (ok (search "radius" (rattoon:config-error-detail
                            (refused "(set-blur :radius -1)"))
                  :test #'char-equal)
          "a negative radius is refused naming the option")
      (ok (search "radius" (rattoon:config-error-detail
                            (refused "(set-blur :radius 101)"))
                  :test #'char-equal)
          "and so is a radius above the Umbriel bound")
      (ok (search "passes" (rattoon:config-error-detail
                            (refused "(set-blur :passes 9)"))
                  :test #'char-equal)
          "a pass count above eight is refused naming the option")
      (ok (search "passes" (rattoon:config-error-detail
                            (refused "(set-blur :passes 1.5)"))
                  :test #'char-equal)
          "and so is a non-integer pass count")
      (ok (search "noise" (rattoon:config-error-detail
                           (refused "(set-blur :noise 1.5)"))
                  :test #'char-equal)
          "noise above one is refused naming the option")
      (ok (search "brightness" (rattoon:config-error-detail
                                (refused "(set-blur :brightness -0.1)"))
                  :test #'char-equal)
          "a negative brightness is refused naming the option")
      (ok (search "contrast" (rattoon:config-error-detail
                              (refused "(set-blur :contrast 2.1)"))
                  :test #'char-equal)
          "contrast above two is refused naming the option")
      (ok (search "saturation" (rattoon:config-error-detail
                                (refused "(set-blur :saturation -1)"))
                  :test #'char-equal)
          "a negative saturation is refused naming the option")
      (ok (search "sparkle" (rattoon:config-error-detail
                             (refused "(set-blur :sparkle 1)"))
                  :test #'char-equal)
          "an unknown blur key is refused by name"))
    (let ((condition (load-fails compositor "(set-decoration :blur -2)")))
      (ok (search "blur" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a negative decoration blur is refused too"))
    (load-text compositor "(set-decoration :border-width 1)")
    (let ((settings (rattoon::blur-settings-of compositor)))
      (ok (eq t (rattoon:blur-settings-enabled settings))
          "a reload that omits SET-BLUR restores the master switch")
      (ok (zerop (rattoon:blur-settings-radius settings))
          "and the zero radius default")
      (ok (eq t (rattoon:blur-settings-client-requests settings))
          "and the client-request switch")
      (ok (eq t (rattoon:blur-settings-optimized settings))
          "and the optimized switch")
      (ok (= 1 (rattoon:blur-settings-passes settings))
          "and the one-pass default")
      (ok (and (zerop (rattoon:blur-settings-noise settings))
               (= 1 (rattoon:blur-settings-brightness settings))
               (= 1 (rattoon:blur-settings-contrast settings))
               (= 1 (rattoon:blur-settings-saturation settings)))
          "and the neutral colour adjustments")
      (ok (= srv:+background-effect-capability-blur+
             (srv:display-background-effect-capabilities
              (cf:compositor-display compositor)))
          "and advertises blur again with the default client-request switch"))))

(deftest the-session-setters-are-kept
  (with-compositor (compositor)
    (load-text compositor
               "(set-gaps :width 8 :margin 12)
(set-idle-policy :timeout 300 :blank 600 :lock-command '(\"swaylock\" \"-c\" \"101010\"))
(set-keyboard :layout \"us\" :variant \"colemak\" :options '(\"compose:ralt\" \"caps:escape\"))
(set-pointer :accel-speed 0.2 :natural-scroll t)
(set-cursor :size 24 :theme \"Adwaita\")
(set-drag-modifier :alt)")
    (ok (= 8 (rattoon:compositor-gaps compositor)))
    (ok (= 12 (rattoon:compositor-margin compositor)))
    (ok (= 300d0 (cf:compositor-idle-timeout compositor)))
    (ok (equal '("swaylock" "-c" "101010")
               (rattoon:compositor-lock-command compositor)))
    (ok (= 0.2 (getf (cf:compositor-pointer-settings compositor) :accel-speed)))
    (ok (= 24 (rattoon:compositor-cursor-size compositor)))
    (ok (string= "Adwaita" (rattoon:compositor-cursor-theme compositor)))
    (ok (= input:+modifier-mod1+ (rattoon:compositor-drag-modifier compositor)))))

(deftest a-cursor-section-sets-the-visibility-policy-and-resets-on-reload
  (with-compositor (compositor)
    (load-text compositor
               "(set-cursor :hardware-cursor nil :hide-when-typing t
                            :hide-timeout 2.5 :hide-on-touch t)")
    (ok (null (cf:compositor-hardware-cursor-p compositor))
        "the hardware cursor switch is stored")
    (ok (eq t (cf:compositor-cursor-hide-when-typing-p compositor))
        "typing hides the pointer")
    (ok (eq t (cf:compositor-cursor-hide-on-touch-p compositor))
        "touch hides the pointer")
    (ok (= 2.5d0 (cf:compositor-cursor-hide-timeout compositor))
        "and the timeout is measured in seconds")
    (ok (cf:compositor-idle-since compositor)
        "a timeout alone starts the idle clock")
    (load-text compositor "(set-cursor :size 20)")
    (ok (eq t (cf:compositor-hardware-cursor-p compositor))
        "a reload that omits it restores the hardware cursor")
    (ok (null (cf:compositor-cursor-hide-when-typing-p compositor)))
    (ok (null (cf:compositor-cursor-hide-on-touch-p compositor)))
    (ok (null (cf:compositor-cursor-hide-timeout compositor)))
    (ok (null (cf:compositor-idle-since compositor))
        "and stops the idle clock it alone started")))

(deftest set-cursor-refuses-unknown-options-and-negative-timeouts
  (with-compositor (compositor)
    (let ((unknown (load-fails compositor "(set-cursor :bogus t)")))
      (ok (search "BOGUS" (rattoon:config-error-detail unknown))
          "the refused key is named"))
    (let ((negative (load-fails compositor "(set-cursor :hide-timeout -1)")))
      (ok (search "hide-timeout" (rattoon:config-error-detail negative))
          "the refused timeout is named"))))

(deftest a-keyboard-section-sets-numlock-and-layout-tracking
  (with-compositor (compositor)
    (let ((numlock (input:key-modifier-mask "Num_Lock")))
      (ok (zerop (logand numlock
                         (input:modifiers-locked (cf:compositor-modifiers compositor))))
          "a session with no keyboard section leaves Num Lock alone")
      (load-text compositor
                 "(set-keyboard :layout \"us,de\" :options '(\"grp:alt_shift_toggle\")
                              :numlock-toggle t :track-layout :window)")
      (ok (eq t (cf:compositor-numlock-toggle-p compositor)))
      (ok (eq :window (cf:compositor-layout-tracking compositor)))
      (ok (= 2 (input:keymap-layout-count (cf:compositor-keymap compositor)))
          "both layouts are in the compiled keymap")
      (ok (plusp (logand numlock
                         (input:modifiers-locked (cf:compositor-modifiers compositor))))
          "Num Lock is turned on for the first keyboard")
      ;; Turning the lock off with its key and reloading must not turn it back on:
      ;; lock keys survive reloads and the toggle only seeds the initial state.
      (cf:inject-key compositor "Num_Lock" :pressed)
      (cf:inject-key compositor "Num_Lock" :released)
      (ok (zerop (logand numlock
                         (input:modifiers-locked (cf:compositor-modifiers compositor)))))
      (load-text compositor
                 "(set-keyboard :layout \"us,de\" :options '(\"grp:alt_shift_toggle\")
                              :numlock-toggle t :track-layout :window)")
      (ok (zerop (logand numlock
                         (input:modifiers-locked (cf:compositor-modifiers compositor))))
          "a reload does not toggle Num Lock back on")
      (load-text compositor "(set-keyboard :layout \"us\")")
      (ok (eq :global (cf:compositor-layout-tracking compositor))
          "omitting :track-layout returns to the session-wide layout")
      (ok (null (cf:compositor-numlock-toggle-p compositor))
          "and omitting :numlock-toggle resets the policy to its NIL default"))))

(deftest a-keyboard-section-after-the-first-keyboard-does-not-change-locks
  (with-compositor (compositor)
    (let ((numlock (input:key-modifier-mask "Num_Lock")))
      (cf:note-keyboard-device compositor)
      (load-text compositor "(set-keyboard :numlock-toggle t)")
      (ok (zerop (logand numlock
                         (input:modifiers-locked (cf:compositor-modifiers compositor))))
          "the initial lock state was already settled by the first keyboard"))))

(deftest set-keyboard-refuses-unknown-options-and-bad-track-layout
  (with-compositor (compositor)
    (let ((unknown (load-fails compositor "(set-keyboard :bogus t)")))
      (ok (search "BOGUS" (rattoon:config-error-detail unknown))
          "the refused key is named"))
    (let ((bad (load-fails compositor "(set-keyboard :track-layout :keyboard)")))
      (ok (search "track-layout" (rattoon:config-error-detail bad))
          "the refused tracking mode names :track-layout"))))

(deftest environment-variables-are-a-session-alist
  (with-compositor (compositor)
    (load-text compositor
               "(set-environment-variables \"MOZ_ENABLE_WAYLAND\" \"1\"
                                           \"GDK_BACKEND\" \"wayland\")")
    (ok (equal '(("MOZ_ENABLE_WAYLAND" . "1") ("GDK_BACKEND" . "wayland"))
               (rattoon:compositor-environment compositor)))))

(deftest window-rules-are-kept-in-order
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"firefox\" :workspace \"2\")
(add-window-rule :title \"Picture-in-Picture\" :float t :size \"640x360\"
                 :decoration '(:border-width 0))")
    (let ((first (first (rattoon:compositor-rules compositor)))
          (second (second (rattoon:compositor-rules compositor))))
      (ok (string= "firefox" (getf first :app-id)))
      (ok (eq t (getf second :float)))
      (ok (equal '(640 360) (getf second :size))
          "a size written as a string becomes two numbers")
      (ok (equal '(:border-width 0) (getf second :decoration))
          "a rule's chrome overrides are their own plist"))))

(deftest window-rule-match-and-placement-keys-validate
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id '((:regex \"^firefox$\") \"chromium\")
  :match '(:title (:regex \"picture\" :case-insensitive t)
           :xdg-tag \"main\" :content-type :video :is-dialog t
           :at-startup t :output \"output-1\" :workspace 2 :layout :dwindle
           :is-focused t :is-floating nil :is-fullscreen t
           :is-maximized t :is-maximized-to-edges nil :is-pinned t
           :is-scratchpad nil :is-alone t :is-only-window nil
           :is-cast-target t)
  :size-fraction '(:width 1/2 :height 3/5)
  :position '(:anchor :bottom-left :x 32 :y 24)
  :fullscreen t :maximize t :maximize-to-edges nil :focused nil
  :pinned t :attach-to-parent t :scrolling-extent 1/2 :scrolling-extent-px 800
  :scrolling-column \"browsers\" :scrolling-column-order 10
  :column-display :tabbed :opacity 0.8
  :decoration '(:radius 0))
(add-window-rule :app-id \"plain\" :workspace 3 :float t)
(add-window-rule :app-id \"wide\" :scrolling-extent 2 :pinned nil)")
    (let ((rule (first (rattoon:compositor-rules compositor)))
          (plain (second (rattoon:compositor-rules compositor)))
          (wide (third (rattoon:compositor-rules compositor))))
      (ok (equal '((:regex "^firefox$" :case-insensitive nil) "chromium")
                 (getf rule :app-id))
          "an app id is an array of exact strings and regex forms")
      (ok (equal :video (first (getf (getf rule :match) :content-type)))
          "a content type selector is canonicalized to a keyword list")
      (ok (equal '(2) (getf (getf rule :match) :workspace))
          "a workspace position selector is a canonical list")
      (ok (equal '(:width 1/2 :height 3/5) (getf rule :size-fraction))
          "a fractional size is kept as a width/height plist")
      (ok (equal '(:anchor :bottom-left :x 32 :y 24) (getf rule :position))
          "a position is a canonical anchor plist")
      (ok (eq nil (getf rule :focused))
          "an explicit :focused nil is preserved")
      (ok (eq t (getf rule :attach-to-parent))
          "and parent attachment is stored as a boolean")
      (ok (eq t (getf rule :pinned))
          "a pinned placement key is stored as a boolean")
      (ok (eq t (getf (getf rule :match) :is-pinned))
          "and the pinned selector is accepted")
      (ok (eq t (getf (getf rule :match) :is-cast-target))
          "and the cast-target selector is accepted")
      (ok (equal '(1/2) (list (getf rule :scrolling-extent)))
          "the scrolling extent fraction is kept")
      (ok (= 800 (getf rule :scrolling-extent-px)))
      (ok (string= "browsers" (getf rule :scrolling-column)))
      (ok (= 10 (getf rule :scrolling-column-order)))
      (ok (eq :tabbed (getf rule :column-display)))
      (ok (string= "plain" (getf plain :app-id))
          "a plain string app id stays a string")
      (ok (= 2 (getf wide :scrolling-extent))
          "a scrolling extent above one viewport is accepted")
      (ok (and (member :pinned wide) (null (getf wide :pinned)))
          "an explicit :pinned nil is preserved"))
    (dolist (text '("(add-window-rule :app-id '(:regex \"[\") :workspace \"2\")"
                    "(add-window-rule :app-id \"demo\" :size-fraction '(0 1))"
                    "(add-window-rule :app-id \"demo\" :position '(:anchor :middle))"
                    "(add-window-rule :app-id \"demo\" :scrolling-column-order 2)"
                    "(add-window-rule :app-id \"demo\" :match '(:content-type :audio))"
                    "(add-window-rule :app-id \"demo\" :match '(:workspace 0))"
                    "(add-window-rule :app-id \"demo\" :match '(:app-id \"other\"))"
                    "(add-window-rule :app-id \"demo\" :scrolling-extent 4.5)"
                    "(add-window-rule :app-id \"demo\" :scrolling-extent 0.05)"
                    "(add-window-rule :app-id \"demo\" :match '(:unknown t))"))
      (let ((condition (load-fails compositor text)))
        (ok condition
            (format nil "~S is refused at load" text))))))

(deftest window-rule-appearance-keys-validate
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"demo\"
  :blur t :blur-popups t :blur-client-requests nil :blur-ignore-alpha 0.4
  :blur-optimized nil :dim-behind 1/2 :block-capture t
  :border-effect :pixelate :window-effect \"wave\" :backdrop-effect :ripple
  :border-effect-unfocused t
  :decoration '(:outer-border-width 3 :shadow-enabled t :shadow-blur 12
                :shadow-colour \"#102030\" :radius 8 :blur 14
                :bar :never :buttons (:close) :button-glyph :always))
(add-window-rule :app-id \"other\" :blur nil :dim-behind 0 :block-capture nil
  :window-effect :off :border-effect nil)")
    (let* ((rule (first (rattoon:compositor-rules compositor)))
           (other (second (rattoon:compositor-rules compositor)))
           (decoration (getf rule :decoration)))
      (ok (eq t (getf rule :blur)))
      (ok (eq t (getf rule :blur-popups)))
      (ok (and (member :blur-client-requests rule)
               (null (getf rule :blur-client-requests)))
          "an explicit :blur-client-requests nil is kept and distinguishable from absent")
      (ok (and (member :blur-optimized rule)
               (null (getf rule :blur-optimized)))
          "and so is :blur-optimized nil")
      (ok (< (abs (- 0.4d0 (getf rule :blur-ignore-alpha))) 1d-6)
          ":blur-ignore-alpha is an alpha threshold from 0 to 1")
      (ok (= 0.5d0 (getf rule :dim-behind))
          "a dim-behind fraction is kept as a real")
      (ok (eq t (getf rule :block-capture))
          ":block-capture t is kept")
      (ok (eq :pixelate (getf rule :border-effect))
          ":border-effect normalises a registered effect name to a keyword")
      (ok (eq :wave (getf rule :window-effect))
          ":window-effect accepts a string spelling of an effect")
      (ok (eq :ripple (getf rule :backdrop-effect))
          ":backdrop-effect is stored")
      (ok (eq t (getf rule :border-effect-unfocused))
          ":border-effect-unfocused is a boolean")
      (ok (and (member :block-capture other)
               (null (getf other :block-capture)))
          "an explicit :block-capture nil is kept and distinguishable from absent")
      (ok (= 3 (getf decoration :outer-border-width)))
      (ok (eq t (getf decoration :shadow-enabled)))
      (ok (= 12 (getf decoration :shadow-blur)))
      (ok (= #xFF102030 (getf decoration :shadow-colour)))
      (ok (= 8 (getf decoration :radius)))
      (ok (= 14 (getf decoration :blur)))
      (ok (eq :never (getf decoration :bar)))
      (ok (equal '(:close) (getf decoration :buttons)))
      (ok (eq :always (getf decoration :button-glyph)))
      (ok (eq nil (getf other :blur)))
      (ok (= 0d0 (getf other :dim-behind)))
      (ok (and (member :window-effect other) (null (getf other :window-effect)))
          ":window-effect :off is kept as an explicit nil")
      (ok (and (member :border-effect other) (null (getf other :border-effect)))
          "and :border-effect nil is distinguishable from absent"))
    (load-text compositor "(set-decoration :blur-optimized nil :dim-behind 0.25)")
    (let ((decoration (rattoon:compositor-decoration compositor)))
      (ok (eq nil (rattoon:decoration-blur-optimized decoration)))
      (ok (= 0.25d0 (rattoon:decoration-dim-behind decoration))))
    (dolist (text '("(add-window-rule :app-id \"demo\" :blur-ignore-alpha 1.5)"
                    "(add-window-rule :app-id \"demo\" :blur-ignore-alpha :none)"
                    "(add-window-rule :app-id \"demo\" :backdrop-effect :no-such-effect)"
                    "(add-window-rule :app-id \"demo\" :border-effect \"glow\")"
                    "(add-window-rule :app-id \"demo\" :window-effect 42)"
                    "(add-window-rule :app-id \"demo\" :dim-behind 1.5)"
                    "(add-window-rule :app-id \"demo\" :dim-behind :half)"
                    "(set-decoration :dim-behind 2)"
                    "(set-decoration :blur-optimized :maybe)"))
      (let ((condition (load-fails compositor text)))
        (ok condition
            (format nil "~S is refused at load" text))))
    (let ((condition (load-fails compositor
                                "(add-window-rule :app-id \"demo\" :dim-behind -0.1)")))
      (ok (search "dim-behind" (rattoon:config-error-detail condition))
          "the refusal names the option"))))

(deftest window-rule-effect-keys-resolve-against-the-registry
  (with-compositor (compositor)
    (load-text compositor
               "(define-effect :rule-glow
                  :pixel (lambda (u v progress width height)
                           (declare (ignore progress width height))
                           (values (- 1d0 u) v)))
(add-window-rule :app-id \"demo\" :window-effect :rule-glow
                 :border-effect \"off\" :backdrop-effect nil)")
    (let* ((rule (first (rattoon:compositor-rules compositor))))
      (ok (eq :rule-glow (getf rule :window-effect))
          "a rule can name an effect the file registered")
      (ok (null (getf rule :border-effect))
          ":border-effect off selects no effect")
      (ok (null (getf rule :backdrop-effect))
          "and :backdrop-effect nil selects no effect"))
    (let ((condition (load-fails compositor
                                "(add-window-rule :app-id \"demo\"
                                    :window-effect :missing-effect)")))
      (ok condition "an unknown effect name is refused at load")
      (ok (search ":WINDOW-EFFECT" (rattoon:config-error-detail condition))
          "the refusal names the key")
      (ok (search ":MISSING-EFFECT" (rattoon:config-error-detail condition))
          "and the unknown name"))
    (load-text compositor
               "(define-effect :kept :pixel (lambda (u v p w h)
                                             (declare (ignore p w h))
                                             (values u v)))
(add-window-rule :app-id \"demo\" :window-effect :kept)")
    (load-text compositor "(add-window-rule :app-id \"demo\" :window-effect :pixelate)")
    (ok (null (cf.render:find-effect :kept))
        "a reload clears effects the previous file registered")
    (ok (eq :pixelate (getf (first (rattoon:compositor-rules compositor))
                            :window-effect))
        "while a shipped preset still resolves")
    (let ((condition (load-fails compositor
                                "(add-window-rule :app-id \"demo\" :window-effect :kept)")))
      (ok condition
          "so a rule naming the cleared custom effect is refused until it is defined"))))

(deftest window-rule-allow-shortcuts-inhibit-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"game\" :allow-shortcuts-inhibit nil)
(add-window-rule :app-id \"viewer\" :allow-shortcuts-inhibit t)")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (and (member :allow-shortcuts-inhibit (first rules))
               (null (getf (first rules) :allow-shortcuts-inhibit)))
          "an explicit :allow-shortcuts-inhibit nil is kept and distinguishable from absent")
      (ok (eq t (getf (second rules) :allow-shortcuts-inhibit))
          ":allow-shortcuts-inhibit t is stored as a boolean"))))

(deftest window-rule-confine-pointer-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"game\" :confine-pointer t)
(add-window-rule :app-id \"other\" :confine-pointer nil)")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (eq t (getf (first rules) :confine-pointer))
          ":confine-pointer t is stored as a boolean")
      (ok (and (member :confine-pointer (second rules))
               (null (getf (second rules) :confine-pointer)))
          "an explicit :confine-pointer nil is kept and distinguishable from absent"))))

(deftest window-rule-focus-on-activate-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"popup\" :focus-on-activate nil)
(add-window-rule :app-id \"editor\" :focus-on-activate t)")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (and (member :focus-on-activate (first rules))
               (null (getf (first rules) :focus-on-activate)))
          "an explicit :focus-on-activate nil is kept and distinguishable from absent")
      (ok (eq t (getf (second rules) :focus-on-activate))
          ":focus-on-activate t is stored as a boolean"))))

(deftest window-rule-tearing-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"game\" :tearing t)
(add-window-rule :app-id \"video\" :tearing nil)")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (eq t (getf (first rules) :tearing))
          ":tearing t is stored as a boolean")
      (ok (and (member :tearing (second rules))
               (null (getf (second rules) :tearing)))
          "an explicit :tearing nil is kept and distinguishable from absent"))))

(deftest window-rule-vrr-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"game\" :vrr :always)
(add-window-rule :app-id \"video\" :vrr \"fullscreen\")
(add-window-rule :app-id \"office\" :vrr :disabled)
(add-window-rule :app-id \"plain\")")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (eq :always (getf (first rules) :vrr))
          ":vrr :always is stored as a keyword")
      (ok (eq :fullscreen (getf (second rules) :vrr))
          "a string VRR policy is normalized")
      (ok (eq :disabled (getf (third rules) :vrr))
          ":vrr :disabled is kept")
      (ok (not (member :vrr (fourth rules)))
          "an omitted :vrr key stays absent so the output policy applies"))
    (dolist (text '("(add-window-rule :app-id \"demo\" :vrr :sometimes)"
                    "(add-window-rule :app-id \"demo\" :vrr :fullscreen-any)"
                    "(add-window-rule :app-id \"demo\" :vrr nil)"))
      (let ((condition (load-fails compositor text)))
        (ok condition
            (format nil "~S is refused at load" text))
        (ok (search "vrr" (rattoon:config-error-detail condition))
            "the refusal names :vrr")))))

(deftest window-rule-windowed-fullscreen-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"browser\" :windowed-fullscreen t)
(add-window-rule :app-id \"video\" :windowed-fullscreen nil)")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (eq t (getf (first rules) :windowed-fullscreen))
          ":windowed-fullscreen t is stored as a boolean")
      (ok (and (member :windowed-fullscreen (second rules))
               (null (getf (second rules) :windowed-fullscreen)))
          "an explicit :windowed-fullscreen nil is kept and distinguishable from absent"))))

(deftest window-rule-touchpad-scroll-factor-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"zathura\" :touchpad-scroll-factor 2.0)
(add-window-rule :app-id \"slow\" :touchpad-scroll-factor 0.1)
(add-window-rule :app-id \"plain\")")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (< (abs (- 2.0d0 (getf (first rules) :touchpad-scroll-factor))) 1d-6)
          ":touchpad-scroll-factor is stored as a number")
      (ok (< (abs (- 0.1d0 (getf (second rules) :touchpad-scroll-factor))) 1d-6)
          "the lower bound is accepted")
      (ok (not (member :touchpad-scroll-factor (third rules)))
          "an omitted factor stays absent"))
    (dolist (text '("(add-window-rule :app-id \"demo\" :touchpad-scroll-factor 0.05)"
                    "(add-window-rule :app-id \"demo\" :touchpad-scroll-factor 10.5)"
                    "(add-window-rule :app-id \"demo\" :touchpad-scroll-factor nil)"))
      (let ((condition (load-fails compositor text)))
        (ok condition
            (format nil "~S is refused at load" text))
        (ok (search "touchpad-scroll-factor" (rattoon:config-error-detail condition))
            "the refusal names :touchpad-scroll-factor")))))

(deftest window-rule-background-render-validates
  (with-compositor (compositor)
    (load-text compositor
               "(add-window-rule :app-id \"obs\" :background-render t)
(add-window-rule :app-id \"plain\" :background-render nil)")
    (let ((rules (rattoon:compositor-rules compositor)))
      (ok (eq t (getf (first rules) :background-render))
          ":background-render t is stored as a boolean")
      (ok (and (member :background-render (second rules))
               (null (getf (second rules) :background-render)))
          "an explicit :background-render nil is kept and distinguishable from absent"))))

(deftest window-rule-hdr-is-refused-by-name
  (with-compositor (compositor)
    (let ((condition (load-fails
                      compositor "(add-window-rule :app-id \"game\" :hdr :on)")))
      (ok condition ":hdr is refused at load")
      (ok (search "hdr" (rattoon:config-error-detail condition))
          "the refusal names :hdr"))))

(deftest layer-rules-are-kept
  (with-compositor (compositor)
    (load-text compositor
               "(add-layer-rule :namespace \"waybar\" :layer :top :hide t)
(add-layer-rule :namespace \"swaybg\" :layer :background)")
    (ok (= 2 (length (rattoon:compositor-layer-rules compositor))))
    (ok (eq :top (rattoon:layer-rule-layer compositor "waybar")))
    (ok (eq :background (rattoon:layer-rule-layer compositor "swaybg")))))

(deftest layer-rule-options-are-normalized-and-validated
  (with-compositor (compositor)
    (load-text compositor "
(add-layer-rule :namespace '((:regex \"^noctalia-(bar|notification)$\") \"waybar\")
                :layer :top :exclusive nil :hide t :dim-behind 0.4
                :blur t :blur-popups t :blur-ignore-alpha 0.25
                :blur-optimized nil :block-capture t)
(add-layer-rule :match '(:layer :overlay :at-startup t) :output \"DP-1\" :blur nil)")
    (let ((rules (rattoon:compositor-layer-rules compositor)))
      (ok (= 2 (length rules)) "both rules are kept")
      (let ((rule (first rules)))
        (ok (equal '((:regex "^noctalia-(bar|notification)$" :case-insensitive nil)
                     "waybar")
                   (getf rule :namespace))
            "a namespace may be a regex or an array of matchers")
        (ok (eq :top (getf rule :layer)))
        (ok (eq :ignore (getf rule :exclusive)) "nil normalizes to ignoring the zone")
        (ok (eq t (getf rule :hide)))
        (ok (< (abs (- 0.4d0 (getf rule :dim-behind))) 1d-6))
        (ok (eq t (getf rule :blur)))
        (ok (eq t (getf rule :blur-popups)))
        (ok (< (abs (- 0.25d0 (getf rule :blur-ignore-alpha))) 1d-6))
        (ok (eq nil (getf rule :blur-optimized)))
        (ok (eq t (getf rule :block-capture))))
      (let ((rule (second rules)))
        (ok (equal '(:layer :overlay :at-startup t) (getf rule :match))
            "the :match plist keeps its layer and startup selectors")
        (ok (string= "DP-1" (getf rule :output)))
        (ok (eq nil (getf rule :blur))))
    (dolist (text (list
                   "(add-layer-rule :namespace \"x\" :dim-behind 1.5)"
                   "(add-layer-rule :namespace \"x\" :dim-behind :half)"
                   "(add-layer-rule :namespace \"x\" :blur-ignore-alpha -0.1)"
                   "(add-layer-rule :namespace \"x\" :layer :middle)"
                   "(add-layer-rule :namespace \"x\" :match '(:layer :middle))"
                   "(add-layer-rule :namespace \"x\" :match '(:not-a-selector t))"
                   "(add-layer-rule :namespace \"x\" :match '(:namespace \"y\"))"
                   "(add-layer-rule :namespace \"x\" :exclusive :sometimes)"
                   "(add-layer-rule :namespace \"x\" :bogus t)"
                   "(add-layer-rule :namespace 42)"))
      (ok (load-fails compositor text)
          (format nil "~S is refused at load" text))))))

;;; ---------------------------------------------------------------------------
;;; Keys
;;; ---------------------------------------------------------------------------

(deftest define-key-records-the-key-and-the-action
  (with-compositor (compositor)
    (load-text compositor "(define-key \"Super+Shift+1\" (switch-workspace \"1\"))")
    (let ((binding (binding-for compositor "1"
                                (logior input:+modifier-mod4+ input:+modifier-shift+))))
      (ok binding "the key and its modifiers are in the table")
      (ok (string= "switch-workspace" (kb:keybinding-description binding))
          "the action's head names the description"))))

(deftest a-later-define-key-replaces-the-same-key
  (with-compositor (compositor)
    (load-text compositor
               "(define-key \"Super+q\" (close-window))
(define-key \"Super+q\" (kill-window))")
    (let ((bindings
            (remove-if-not (lambda (binding)
                             (and (string-equal "q" (kb:keybinding-key binding))
                                  (= input:+modifier-mod4+
                                     (kb:keybinding-modifiers binding))))
                           (kb:keybinding-table-bindings
                            (cf:compositor-keybindings compositor)))))
      (ok (= 1 (length bindings)))
      (ok (string= "kill-window" (kb:keybinding-description (first bindings)))
          "the later binding is the one in force"))))

(deftest an-unknown-modifier-is-refused
  (with-compositor (compositor)
    (let ((condition (load-fails compositor
                                 "(define-key \"Hyper+q\" (close-window))")))
      (ok (search "HYPER" (rattoon:config-error-detail condition) :test #'char-equal)))))

(deftest the-old-section-names-are-gone
  (dolist (name '("BIND" "ENV" "LAYOUT" "WORKSPACE-LAYOUT" "DECORATION"))
    (multiple-value-bind (symbol status) (find-symbol name :rattoon.config)
      (declare (ignore symbol))
      (ok (not (eq status :external))
          (format nil "~A is no longer a configuration form" name)))))

(deftest define-key-table-form-stores-its-options
  (with-compositor (compositor)
    (load-text compositor "
(define-key \"Super+x\"
  :action (close-window)
  :release (kill-window)
  :repeat t
  :cooldown-ms 150
  :allow-when-locked t
  :allow-when-inhibited t)
(define-key \"Super+y\" :release (close-window))")
    (let ((binding (binding-for compositor "x" input:+modifier-mod4+)))
      (ok binding "the table form installs the binding")
      (ok (functionp (kb:keybinding-function binding)) "the press action is a function")
      (ok (functionp (kb:keybinding-release-function binding))
          "and so is the release action")
      (ok (eq t (kb:keybinding-repeat-p binding)) ":repeat is stored")
      (ok (= 150 (kb:keybinding-cooldown-ms binding)) ":cooldown-ms is stored")
      (ok (eq t (kb:keybinding-allow-when-locked-p binding))
          ":allow-when-locked is stored")
      (ok (eq t (kb:keybinding-allow-when-inhibited-p binding))
          ":allow-when-inhibited is stored")
      (ok (string= "close-window" (kb:keybinding-description binding))
          "the press action names the binding"))
    (let ((release-only (binding-for compositor "y" input:+modifier-mod4+)))
      (ok release-only "a release-only binding is installed")
      (ok (null (kb:keybinding-function release-only))
          "it has no press action")
      (ok (functionp (kb:keybinding-release-function release-only))
          "only a release action")
      (ok (string= "close-window" (kb:keybinding-description release-only))))))

(deftest define-key-table-form-runs-press-then-release-and-swallows-both
  (with-compositor (compositor)
    (load-text compositor "
(defvar *key-events* nil)
(define-key \"Super+x\"
  :action (push :pressed *key-events*)
  :release (push :released *key-events*))")
    (cf:inject-key compositor "Super_L" :pressed)
    (ok (eq t (cf:inject-key compositor "x" :pressed))
        "the press is consumed")
    (ok (eq t (cf:inject-key compositor "x" :released))
        "the release is consumed too")
    (cf:inject-key compositor "Super_L" :released)
    (ok (equal '(:released :pressed)
               (symbol-value (find-symbol "*KEY-EVENTS*" :rattoon-user)))
        "the press action ran, then the release action")))

(deftest define-key-unbind-removes-the-binding-and-a-reload-restores-it
  (with-compositor (compositor)
    (let ((calls 0))
      (cf:add-keybinding compositor "F5" (lambda () (incf calls))
                         :modifiers input:+modifier-mod4+)
      (load-text compositor "(define-key \"Super+F5\" :unbind)")
      (ok (null (binding-for compositor "F5" input:+modifier-mod4+))
          "the inherited binding is gone")
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (null (cf:inject-key compositor "F5" :pressed))
          "the key is no longer consumed")
      (cf:inject-key compositor "F5" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (zerop calls) "and its action did not run")
      (load-text compositor "")
      (ok (binding-for compositor "F5" input:+modifier-mod4+)
          "a reload without the :unbind restores the inherited binding")
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (eq t (cf:inject-key compositor "F5" :pressed))
          "and the restored binding intercepts its key again")
      (cf:inject-key compositor "F5" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (= 1 calls) "with its action"))))

(deftest a-scroll-binding-cooldown-suppresses-its-action-while-consuming
  (with-compositor (compositor)
    (load-text compositor "
(defvar *scroll-count* 0)
(define-key \"Super+ScrollDown\"
  :action (incf *scroll-count*)
  :cooldown-ms 500)")
    (setf (rattoon:compositor-scroll-binding-interval compositor) 0d0
          (rattoon:compositor-scroll-binding-until compositor) 0d0)
    (cf:inject-key compositor "Super_L" :pressed)
    (ok (eq t (cf:inject-pointer-axis compositor :vertical 120)))
    (ok (= 1 (symbol-value (find-symbol "*SCROLL-COUNT*" :rattoon-user)))
        "the first notch runs the action")
    (ok (eq t (cf:inject-pointer-axis compositor :vertical 120))
        "a notch inside the cooldown is still consumed")
    (ok (= 1 (symbol-value (find-symbol "*SCROLL-COUNT*" :rattoon-user)))
        "but the action is suppressed")
    (let ((binding (binding-for compositor "ScrollDown" input:+modifier-mod4+)))
      (setf (kb:keybinding-last-press-time binding)
            (- (wayland.ffi:monotonic-seconds) 1)
            (rattoon:compositor-scroll-binding-until compositor) 0d0))
    (ok (eq t (cf:inject-pointer-axis compositor :vertical 120)))
    (ok (= 2 (symbol-value (find-symbol "*SCROLL-COUNT*" :rattoon-user)))
        "once the binding cooldown expires the next notch runs it again")
    (cf:inject-key compositor "Super_L" :released)))

(deftest define-key-unbind-forgets-an-armed-release-action
  (with-compositor (compositor)
    (let ((released 0))
      (cf:add-keybinding compositor "F5" nil
                         :modifiers input:+modifier-mod4+
                         :release (lambda () (incf released)))
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (eq t (cf:inject-key compositor "F5" :pressed)))
      (load-text compositor "(define-key \"Super+F5\" :unbind)")
      (cf:inject-key compositor "F5" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (zerop released)
          "a release action armed before the :unbind does not run"))))

(deftest define-key-unbind-removes-a-binding-from-the-same-file
  (with-compositor (compositor)
    (load-text compositor
               "(define-key \"Super+z\" (close-window))
(define-key \"Super+z\" :unbind)")
    (ok (null (binding-for compositor "z" input:+modifier-mod4+))
        "a later :unbind in the same file removes the binding")
    (ok (null (rattoon:compositor-config-bindings compositor)))))

(deftest define-key-table-form-refuses-invalid-options
  (with-compositor (compositor)
    (dolist (text '("(define-key \"Super+a\" :bogus t)"
                    "(define-key \"Super+a\" :action)"
                    "(define-key \"Super+a\" :action (close-window) :action (kill-window))"
                    "(define-key \"Super+a\" :unbind :repeat t)"
                    "(define-key \"Super+a\" :action (close-window) :cooldown-ms -1)"
                    "(define-key \"Super+a\" :action (close-window) :cooldown-ms 1.5)"
                    "(define-key \"Super+a\" :cooldown-ms 10)"
                    "(define-key \"Super+a\" :action nil)"))
      (ok (load-fails compositor text)
          (format nil "~S is refused at load" text)))))

;;; ---------------------------------------------------------------------------
;;; Submaps, mouse/wheel chords, modifier-only chords and layout fallback (D344)
;;; ---------------------------------------------------------------------------

(deftest define-key-parses-submaps-mouse-wheel-and-modifier-only-chords
  (with-compositor (compositor)
    (load-text compositor "
(define-key \"submap[resize],Super+h\"
  :action (close-window) :submap :reset)
(define-key \"submap[resize]Escape\" (close-window))
(define-key \"Super+MouseBack\"
  :action (close-window) :release (kill-window))
(define-key \"Super+WheelUp\" (close-window))
(define-key \"Super\" (overview-toggle))")
    (let ((table (cf:compositor-keybindings compositor))
          (mod4 input:+modifier-mod4+))
      (let ((binding (kb:binding-for table "h" mod4 :submap "resize")))
        (ok binding "a submap-prefixed chord is bound in that submap")
        (ok (string= "resize" (kb:keybinding-submap binding))
            "the membership is stored on the binding")
        (ok (eq :reset (kb:keybinding-submap-after binding))
            ":submap :reset is stored as the post-action transition"))
      (ok (kb:binding-for table "Escape" 0 :submap "resize")
          "the comma after the submap prefix is optional")
      (let ((mouse (kb:binding-for table "MouseBack" mod4)))
        (ok mouse "MouseBack is a mouse binding name")
        (ok (functionp (kb:keybinding-release-function mouse))
            "a mouse binding can carry a release action"))
      (ok (kb:binding-for table "ScrollUp" mod4)
          "WheelUp is accepted and normalized to rattoon's ScrollUp name")
      (let ((tap (kb:binding-for table "Super" mod4 :modifier-only t)))
        (ok tap "a single modifier names a modifier-only chord")
        (ok (kb:keybinding-modifier-only-p tap)
            "and is marked as modifier-only")
        (ok (null (kb:binding-for table "Super" mod4))
            "ordinary key lookup does not match the modifier-only binding")
        (ok (eq tap (kb:modifier-binding-for table mod4)))
        (ok (eq tap (kb:binding-for table "Super" mod4 :modifier-only t)))))))

(deftest define-key-refuses-bad-submap-and-chord-specs
  (with-compositor (compositor)
    (dolist (text '("(define-key \"MouseLeft\" (close-window))"
                    "(define-key \"WheelUp\" (close-window))"
                    "(define-key \"submap[resize\" (close-window))"
                    "(define-key \"submap[],Super+a\" (close-window))"
                    "(define-key \"submap[resize],\" (close-window))"
                    "(define-key \"submap[disable],Super+a\" (close-window))"
                    "(define-key \"Ctrl+Alt\" (close-window))"
                    "(define-key \"Super\" :action (close-window) :release (kill-window))"
                    "(define-key \"Super+WheelUp\" :action (close-window) :release (kill-window))"
                    "(define-key \"Super+a\" :action (close-window) :submap \"bad]name\")"
                    "(define-key \"Super+a\" :action (close-window) :submap \"disable\")"))
      (ok (load-fails compositor text)
          (format nil "~S is refused at load" text)))))

(deftest submaps-switch-matching-and-reset
  (with-compositor (compositor)
    (load-text compositor "
(defparameter *p62-submap-events* nil)
(define-key \"Super+r\" (progn (push :root *p62-submap-events*) (submap \"resize\")))
(define-key \"Super+q\" (push :root-q *p62-submap-events*))
(define-key \"submap[resize],Super+h\" (push :resize-h *p62-submap-events*))
(define-key \"submap[resize],Super+i\"
  :action (push :resize-i *p62-submap-events*)
  :submap \"inner\")
(define-key \"submap[inner],Super+j\" (push :inner-j *p62-submap-events*))
(define-key \"Escape\" (submap :reset))")
    (let ((table (cf:compositor-keybindings compositor))
          (mod4 input:+modifier-mod4+))
      (labels ((events ()
                 (symbol-value (find-symbol "*P62-SUBMAP-EVENTS*" :rattoon-user)))
               (press (key &optional modifier)
                 (when modifier
                   (cf:inject-key compositor modifier :pressed))
                 (let ((result (cf:inject-key compositor key :pressed)))
                   (cf:inject-key compositor key :released)
                   (when modifier
                     (cf:inject-key compositor modifier :released))
                   result)))
        (ok (eq t (press "r" "Super_L")) "the root chord runs")
        (ok (equal "resize" (kb:active-submap table))
            "its action enters the named submap")
        ;; A default-context binding is not reachable from inside a submap.
        (ok (null (press "q" "Super_L"))
            "a root-only chord is not matched while a submap is active")
        (ok (equal '(:root) (events)))
        (ok (eq t (press "h" "Super_L")) "the submap chord runs")
        (ok (eq t (press "i" "Super_L")) "the post-action transition runs")
        (ok (equal "inner" (kb:active-submap table))
            "and pushes the nested submap")
        (ok (eq t (press "j" "Super_L")) "the nested submap chord runs")
        ;; A default-context (submap :reset) action is an emergency exit from any depth.
        (ok (eq t (press "Escape")) "the root reset chord matches from a submap")
        (ok (equal "resize" (kb:active-submap table))
            "it pops one level")
        (ok (eq t (press "Escape")))
        (ok (null (kb:active-submap table)) "and another pops to the default context")
        (ok (equal '(:inner-j :resize-i :resize-h :root) (events)))))))

(deftest submaps-unbind-and-reload-are-scoped
  (with-compositor (compositor)
    (load-text compositor "
(define-key \"Super+h\" (close-window))
(define-key \"submap[resize],Super+h\" (kill-window))")
    (let ((table (cf:compositor-keybindings compositor))
          (mod4 input:+modifier-mod4+))
      (ok (kb:binding-for table "h" mod4 :submap "resize"))
      (load-text compositor "
(define-key \"Super+h\" (close-window))
(define-key \"submap[resize],Super+h\" :unbind)")
      (ok (kb:binding-for table "h" mod4)
          "unbinding the submap chord leaves the default chord alone")
      (ok (null (kb:binding-for table "h" mod4 :submap "resize"))
          "and removes the submap chord")
      (rattoon:submap "resize")
      (ok (equal "resize" (kb:active-submap table)))
      (load-text compositor "(define-key \"Super+h\" (close-window))")
      (ok (null (kb:active-submap table))
          "a reload returns to the default submap context"))))

(deftest mouse-and-wheel-bindings-run-with-their-modifier
  (with-compositor (compositor)
    (load-text compositor "
(defparameter *p62-pointer-events* nil)
(define-key \"Super+MouseBack\"
  :action (push :mouse-pressed *p62-pointer-events*)
  :release (push :mouse-released *p62-pointer-events*))
(define-key \"Super+WheelUp\" (push :wheel-up *p62-pointer-events*))")
    (labels ((events ()
               (symbol-value (find-symbol "*P62-POINTER-EVENTS*" :rattoon-user))))
      ;; Unmodified pointer input is not captured by mouse/wheel chords.
      (cf:inject-pointer-button compositor :side :pressed)
      (cf:inject-pointer-button compositor :side :released)
      (cf:inject-pointer-axis compositor :vertical -120)
      (ok (null (events)) "unmodified mouse and wheel input stays with the client")
      (cf:inject-key compositor "Super_L" :pressed)
      (ok (eq t (cf:inject-pointer-button compositor :side :pressed))
          "the mouse chord consumes its press")
      (ok (eq t (cf:inject-pointer-button compositor :side :released))
          "and consumes its release")
      (ok (equal '(:mouse-released :mouse-pressed) (events))
          "both phases ran")
      (ok (eq t (cf:inject-pointer-button compositor #x116 :pressed))
          "the BTN_BACK alias matches MouseBack")
      (cf:inject-pointer-button compositor #x116 :released)
      (setf (rattoon:compositor-scroll-binding-interval compositor) 0d0
            (rattoon:compositor-scroll-binding-until compositor) 0d0)
      (ok (eq t (cf:inject-pointer-axis compositor :vertical -120))
          "Super+WheelUp matches the ScrollUp binding")
      (ok (equal '(:wheel-up :mouse-released :mouse-pressed
                   :mouse-released :mouse-pressed)
                 (events)))
      (cf:inject-key compositor "Super_L" :released))))

(deftest modifier-only-chords-fire-on-a-clean-tap
  (with-compositor (compositor)
    (load-text compositor "
(defparameter *p62-tap-events* nil)
(define-key \"Super\" (push :tap *p62-tap-events*))
(define-key \"Super+h\" (push :chord *p62-tap-events*))
(define-key \"submap[resize],Super\" (push :resize-tap *p62-tap-events*))")
    (labels ((events ()
               (symbol-value (find-symbol "*P62-TAP-EVENTS*" :rattoon-user))))
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '(:tap) (events))
          "a clean modifier press and release runs the tap action")
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-key compositor "h" :pressed)
      (cf:inject-key compositor "h" :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '(:chord :tap) (events))
          "a chord using the modifier cancels the tap and runs the chord")
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-pointer-button compositor :left :pressed)
      (cf:inject-pointer-button compositor :left :released)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '(:chord :tap) (events))
          "a pointer press also cancels the tap")
      (rattoon:submap "resize")
      (cf:inject-key compositor "Super_L" :pressed)
      (cf:inject-key compositor "Super_L" :released)
      (ok (equal '(:resize-tap :chord :tap) (events))
          "a modifier-only binding belongs to the active submap"))))

(deftest layout-aware-ascii-fallback-matches-shortcuts
  (with-compositor (compositor)
    (load-text compositor "
(set-keyboard :layout \"us,de,ru\" :options '(\"grp:alt_shift_toggle\"))
(defparameter *p62-layout-events* nil)
(define-key \"Super+z\" (push :z *p62-layout-events*))
(define-key \"Super+y\" (push :y *p62-layout-events*))
(define-key \"Super+a\" (push :a *p62-layout-events*))")
    (labels ((events ()
               (symbol-value (find-symbol "*P62-LAYOUT-EVENTS*" :rattoon-user)))
               (tap-super (name code)
                 (cf:inject-key compositor "Super_L" :pressed)
                 (cf:inject-key compositor name :pressed :code code)
                 (cf:inject-key compositor name :released :code code)
                 (cf:inject-key compositor "Super_L" :released)))
      ;; German layout: evdev 21 is z, not the us layout's y.
      (input:set-modifiers-layout (cf:compositor-modifiers compositor) 1)
      (tap-super "y" 21)
      (ok (equal '(:z) (events))
          "the active layout's ASCII symbol matches, not the us name")
      ;; Russian layout: evdev 30 is Cyrillic_ef, with us layout's a as fallback.
      (input:set-modifiers-layout (cf:compositor-modifiers compositor) 2)
      (tap-super "a" 30)
      (ok (equal '(:a :z) (events))
          "a Cyrillic key falls back to the ASCII symbol from another layout")
      (input:set-modifiers-layout (cf:compositor-modifiers compositor) 0))))

;;; ---------------------------------------------------------------------------
;;; Loading again
;;; ---------------------------------------------------------------------------

(deftest a-later-load-replaces-what-the-previous-one-installed
  (with-compositor (compositor)
    (load-text compositor
               "(define-key \"Super+a\" (quit))
(add-window-rule :app-id \"old\" :workspace \"2\")")
    (ok (binding-for compositor "a" input:+modifier-mod4+))
    (load-text compositor
               "(define-key \"Super+b\" (quit))
(add-window-rule :app-id \"new\" :workspace \"3\")")
    (ok (null (binding-for compositor "a" input:+modifier-mod4+))
        "the key the new file no longer binds is gone")
    (ok (binding-for compositor "b" input:+modifier-mod4+)
        "and the key it does bind is there")
    (ok (equal '("new")
               (mapcar (lambda (rule) (getf rule :app-id))
                       (rattoon:compositor-rules compositor)))
        "the rules are the new file's, not an accumulation")))

(deftest a-session-starts-with-its-config-applied
  (with-directory (directory)
    (let* ((path (write-config directory
                               "(set-default-layout :master :master-count 3)
(set-decoration :border-width 5 :bar :never)"))
           (srv:*log-level* :warn)
           (session (rattoon:start :mode :headless
                                   :width 400 :height 300
                                   :display-name "rattoon-config-start"
                                   :runtime-dir directory
                                   :config-path path)))
      (unwind-protect
           (let ((compositor (rattoon:session-compositor session)))
             (ok (= 3 (rattoon:master-count
                       (rattoon:workspace-layout
                        (rattoon:current-workspace compositor))))
                 "the session's workspaces carry the configured layout")
             (ok (= 5 (rattoon:decoration-border-width
                       (rattoon:compositor-decoration compositor)))
                 "and so does its frame decoration"))
        (rattoon:stop session)))))

(deftest a-session-moves-the-pointer-to-its-startup-focus-output
  (with-directory (directory)
    (let* ((path (write-config directory
                               "(configure-output \"output-1\" :focus-at-startup t)"))
           (srv:*log-level* :warn)
           (session (rattoon:start :mode :headless
                                   :width 400 :height 300
                                   :display-name "rattoon-config-focus"
                                   :runtime-dir directory
                                   :config-path path)))
      (unwind-protect
           (let ((compositor (rattoon:session-compositor session)))
             (ok (= 200 (cf:compositor-cursor-x compositor))
                 "the session start moved the pointer to the output centre")
             (ok (= 150 (cf:compositor-cursor-y compositor))))
        (rattoon:stop session)))))

(deftest a-bad-config-does-not-start-a-session
  (with-directory (directory)
    (let ((path (write-config directory "(set-default-layout)"))
          (srv:*log-level* :warn))
      (ok (signals (rattoon:start :mode :headless
                                  :width 400 :height 300
                                  :display-name "rattoon-config-bad"
                                  :runtime-dir directory
                                  :config-path path)
                   'rattoon:config-error)
          "a file that signals is refused before a session exists")
      (ok (null rattoon:*session*) "and no session was left behind"))))

(deftest check-config-reports-without-starting
  (with-directory (directory)
    (let ((good (write-config directory "(set-default-layout :master)" :name "good.lisp"))
          (bad (write-config directory "(set-default-layout)" :name "bad.lisp")))
      (ok (= 0 (rattoon:main (list "--check-config" (namestring good))))
          "a file that loads checks clean")
      (ok (= 1 (rattoon:main (list "--check-config" (namestring bad))))
          "a file that signals fails the check")
      (ok (= 1 (rattoon:main (list "--check-config"
                                    "/nonexistent/rattoon/init.lisp")))
          "an explicitly named file that does not exist fails the check")
      (ok (null rattoon:*session*) "and checking started no session"))))

(deftest quit-asks-the-loop-to-stop
  (with-compositor (compositor)
    (ok (rattoon:quit compositor) "quit answers true")
    (ok (reactor:stopped-p (srv:display-reactor
                            (cf:compositor-display compositor)))
        "and the reactor has been asked to stop")))

(deftest global-layout-policy-options-reach-the-session
  (with-compositor (compositor)
    (load-text compositor
               "(set-default-layout :master
                                     :new-exits-fullscreen '(\"tiled\" :floating)
                                     :client-maximize \"edges\"
                                     :struts '(:left 4 :top -2))")
    (ok (equal '(:tiled :floating) (rattoon:compositor-new-exits-fullscreen compositor))
        "the kinds of arriving window that exit fullscreen are stored on the session")
    (ok (eq :edges (rattoon:compositor-client-maximize compositor))
        "the client maximize policy accepts Umbriel's string spelling")
    (ok (equal '(:left 4 :right 0 :top -2 :bottom 0)
               (rattoon:compositor-struts compositor))
        "the per-edge struts are normalised with missing edges as zero")
    (load-text compositor "(set-default-layout :master)")
    (ok (null (rattoon:compositor-new-exits-fullscreen compositor))
        "a new load resets the fullscreen-exit kinds")
    (ok (eq :column (rattoon:compositor-client-maximize compositor))
        "and the client maximize policy defaults to :column")
    (ok (null (rattoon:compositor-struts compositor))
        "and the struts are cleared")))

(deftest scrolling-layout-accepts-overview-centring-and-scroll-step
  (with-compositor (compositor)
    (load-text compositor
               "(set-workspace-layout \"3\" :scrolling
                                     :center-on-overview-select t
                                     :scroll-step 45)")
    (let ((layout (rattoon:workspace-layout
                   (rattoon:workspace-named "3" compositor))))
      (ok (rattoon:scrolling-center-on-overview-select layout)
          "a picked overview column can be centred")
      (ok (= 45 (rattoon:scrolling-scroll-step layout))
          "and the pan step is stored"))))

(deftest global-layout-options-refuse-unknown-choices
  (with-compositor (compositor)
    (let ((condition (load-fails compositor
                                 "(set-default-layout :master :client-maximize :middle)")))
      (ok (search ":client-maximize" (rattoon:config-error-detail condition))
          "an unknown client maximize policy is refused by name"))
    (let ((condition (load-fails compositor
                                 "(set-default-layout :master :new-exits-fullscreen '(:pinned))")))
      (ok (search ":new-exits-fullscreen" (rattoon:config-error-detail condition))
          "a pinned arrival is refused by name"))
    (let ((condition (load-fails compositor
                                 "(set-default-layout :master :struts '(:top 1.5))")))
      (ok (search ":struts" (rattoon:config-error-detail condition))
          "a non-integer strut edge is refused by name"))
    (let ((condition (load-fails compositor
                                 "(set-workspace-layout \"1\" :scrolling :scroll-step 1001)")))
      (ok (search ":scroll-step" (rattoon:config-error-detail condition))
          "a scroll step outside 1..1000 is refused by name"))))

(deftest tab-behaviour-settings-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-tabs :default-display \"tabbed\"
                          :new-tab-position \"after_active\"
                          :wrap-focus nil
                          :scroll-switches-tabs t
                          :middle-click-closes t)")
    (ok (eq :tabbed (rattoon:compositor-default-display compositor))
        "the tabbed default display accepts Umbriel's string spelling")
    (ok (eq :after-active (rattoon:compositor-new-tab-position compositor))
        "the after-active tab position accepts the underscore spelling")
    (ok (eq nil (rattoon:compositor-wrap-focus compositor))
        "the wrap-focus switch is stored")
    (ok (eq t (rattoon:compositor-scroll-switches-tabs compositor))
        "the wheel-over-bar switch is stored")
    (ok (eq t (rattoon:compositor-middle-click-closes compositor))
        "the middle-click close switch is stored")
    (load-text compositor
               "(set-tabs :default-display :tabbed
                          :new-tab-position :after-active
                          :wrap-focus nil
                          :scroll-switches-tabs t
                          :middle-click-closes t)
                (set-tabs :default-display :normal)")
    (ok (eq :normal (rattoon:compositor-default-display compositor))
        "a later call in the same load updates the key it names")
    (ok (eq :after-active (rattoon:compositor-new-tab-position compositor))
        "and keeps the previous value of the others")
    (load-text compositor "(set-tabs)")
    (ok (eq :normal (rattoon:compositor-default-display compositor))
        "a reload restores the normal default display")
    (ok (eq :end (rattoon:compositor-new-tab-position compositor))
        "the end tab position")
    (ok (eq t (rattoon:compositor-wrap-focus compositor))
        "wrapping tab cycling on")
    (ok (eq nil (rattoon:compositor-scroll-switches-tabs compositor))
        "the wheel-over-bar switch off (rattoon's previous behaviour)")
    (ok (eq nil (rattoon:compositor-middle-click-closes compositor))
        "and middle-click closing off")))

(deftest tab-behaviour-options-refuse-unknown-values-and-keys
  (with-compositor (compositor)
    (let ((condition (load-fails compositor "(set-tabs :default-display :floating)")))
      (ok (search ":default-display" (rattoon:config-error-detail condition))
          "an unknown default display is refused by name"))
    (let ((condition (load-fails compositor "(set-tabs :new-tab-position :start)")))
      (ok (search ":new-tab-position" (rattoon:config-error-detail condition))
          "an unknown new-tab position is refused by name"))
    (let ((condition (load-fails compositor "(set-tabs :wrap-focus-typo t)")))
      (ok (search "wrap-focus-typo" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown tab option is refused by name"))))

;;; ---------------------------------------------------------------------------
;;; Workspace settings and declarations (D315)
;;; ---------------------------------------------------------------------------

(deftest workspace-settings-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-workspaces :back-and-forth t :empty-above t :skip-empty t
                                 :cross-output-switch \"pull\")
                (set-workspaces :skip-empty nil)")
    (ok (eq t (rattoon:compositor-back-and-forth compositor))
        "the back-and-forth switch is stored")
    (ok (eq t (rattoon:compositor-empty-above compositor))
        "the empty-above switch is stored")
    (ok (eq nil (rattoon:compositor-skip-empty compositor))
        "a later call in the same load updates only the key it names")
    (ok (eq :pull (rattoon:compositor-cross-output-switch compositor))
        "the cross-output policy accepts Umbriel's string spelling")
    (load-text compositor "(set-workspaces)")
    (ok (eq nil (rattoon:compositor-back-and-forth compositor))
        "a reload restores the back-and-forth default")
    (ok (eq nil (rattoon:compositor-empty-above compositor))
        "the empty-above default")
    (ok (eq nil (rattoon:compositor-skip-empty compositor))
        "the skip-empty default")
    (ok (eq :focus (rattoon:compositor-cross-output-switch compositor))
        "and focus as the cross-output default")
    (let ((condition (load-fails compositor
                                 "(set-workspaces :cross-output-switch :sideways)")))
      (ok (search ":cross-output-switch" (rattoon:config-error-detail condition))
          "an unknown cross-output policy is refused by name"))
    (let ((condition (load-fails compositor "(set-workspaces :skip-empties t)")))
      (ok (search "skip-empties" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "an unknown workspace option is refused by name"))))

(deftest define-workspace-declares-metadata-layout-and-tabs
  (with-compositor (compositor)
    (load-text compositor
               "(define-workspace \"2\" :number 2 :output \"output-1\" :type :group
                    :persistent nil :layout :dwindle :preserve-split t
                    :tabs '(:default-display :tabbed :wrap-focus nil))
                (define-workspace :number 4 :output \"output-1\"
                    :layout :scrolling :center-focused :always)")
    (let* ((output (rattoon:focused-output compositor))
           (two (rattoon:output-workspace output "2"))
           (four (rattoon:output-workspace output "4")))
      (ok (rattoon:workspace-persistent-declared-p two)
          "the declaration records that persistence was declared")
      (ok (null (rattoon:workspace-persistent two))
          "with the persistent=false value it named")
      (ok (eq :group (rattoon:workspace-type two))
          "and its declared type")
      (ok (eq :dwindle (rattoon:layout-name (rattoon:workspace-layout two)))
          "the layout override reaches the workspace")
      (ok (rattoon:dwindle-preserve-split (rattoon:workspace-layout two))
          "with its layout option")
      (ok (eq :tabbed (getf (rattoon:workspace-tab-options two) :default-display))
          "the per-workspace tab override is stored")
      (ok (eq nil (getf (rattoon:workspace-tab-options two) :wrap-focus))
          "including a false override")
      (ok four
          "a declaration with only :number defaults its name to that number")
      (ok (= 4 (rattoon:workspace-number four)))
      (ok (eq :scrolling (rattoon:layout-name (rattoon:workspace-layout four)))
          "and carries its layout")
      (ok (eq :always
              (rattoon:scrolling-center-focused (rattoon:workspace-layout four)))
          "with its layout options")
      (ok (= 4 (rattoon:output-workspace-count output))
          "declarations updated the existing workspaces and added the numbered one"))
    ;; A reload updates the same workspace objects instead of recreating them.
    (let ((before (rattoon:output-workspace
                   (rattoon:focused-output compositor) "2")))
      (load-text compositor
                 "(define-workspace \"2\" :number 2 :output \"output-1\"
                      :persistent t :layout :master :master-count 2
                      :tabs '(:wrap-focus t))")
      (let ((after (rattoon:output-workspace
                    (rattoon:focused-output compositor) "2")))
        (ok (eq before after) "a reload keeps the same workspace object")
        (ok (eq t (rattoon:workspace-persistent after))
            "and updates its persistence")
        (ok (eq :desktop (rattoon:workspace-type after))
            "restores the default type when the new declaration names none")
        (ok (eq :master (rattoon:layout-name (rattoon:workspace-layout after)))
            "its layout")
        (ok (= 2 (rattoon:master-count (rattoon:workspace-layout after)))
            "with the new layout option")
        (ok (equal '(:wrap-focus t) (rattoon:workspace-tab-options after))
            "and its tab overrides"))))
  (with-compositor (compositor)
    (let ((condition (load-fails compositor
                                 "(define-workspace \"x\")
                                  (define-workspace \"x\")")))
      (ok (search "declared twice" (rattoon:config-error-detail condition))
          "declaring the same name twice is refused"))
    (let ((condition (load-fails compositor
                                 "(define-workspace \"a\" :number 7)
                                  (define-workspace \"b\" :number 7)")))
      (ok (search "already declared" (rattoon:config-error-detail condition))
          "declaring two workspaces with one number is refused"))
    (let ((condition (load-fails compositor "(define-workspace :number 0)")))
      (ok (search "positive integer" (rattoon:config-error-detail condition))
          "a non-positive workspace number is refused"))
    (let ((condition (load-fails compositor
                                 "(define-workspace \"x\" :home-output \"output-1\")")))
      (ok (search ":home-output" (rattoon:config-error-detail condition))
          "the old :home-output vocabulary is refused by name"))
    (let ((condition (load-fails compositor "(define-workspace :index 2)")))
      (ok (search ":index" (rattoon:config-error-detail condition))
          "the old positional :index rule is refused by name"))
    (let ((condition (load-fails compositor
                                 "(define-workspace \"x\" :tabs '(:default-display :floating))")))
      (ok (search ":default-display" (rattoon:config-error-detail condition))
          "an unknown per-workspace tab value is refused by name"))))

(deftest built-in-default-workspace-is-one-dynamic-workspace
  (with-default-compositor (compositor)
    (let* ((output (rattoon:focused-output compositor))
           (one (rattoon:output-workspace output "1")))
      (ok (= 1 (rattoon:output-workspace-count output))
          "a fresh session starts with one workspace")
      (ok (eq one (rattoon:output-selection output))
          "and shows it")
      (ok (= 1 (rattoon:workspace-number one)))
      (ok (string= "1" (rattoon:workspace-name one)))
      (ok (eq :desktop (rattoon:workspace-type one)))
      (ok (null (rattoon:workspace-persistent one))
          "it is dynamic, not a fixed nine-workspace inventory"))))

(deftest declared-workspaces-replace-default-and-assign-numbers
  (with-default-compositor (compositor)
    (load-text compositor
               "(define-workspace \"chat\" :number 2 :type :group)
                (define-workspace \"web\")")
    (let* ((output (rattoon:focused-output compositor))
           (web (rattoon:output-workspace output "web"))
           (chat (rattoon:output-workspace output "chat")))
      (ok (= 2 (rattoon:output-workspace-count output))
          "the declared set replaced the built-in default")
      (ok (null (rattoon:output-workspace output "1"))
          "the default workspace is gone")
      (ok (equal '("web" "chat") (rattoon:output-workspace-names output))
          "workspaces are ordered by number")
      (ok (= 1 (rattoon:workspace-number web))
          "an omitted :number takes the lowest free positive integer")
      (ok (= 2 (rattoon:workspace-number chat))
          "an explicit :number is kept")
      (ok (eq :group (rattoon:workspace-type chat)))
      (ok (eq web (rattoon:output-selection output))
          "a session starts on the lowest-numbered workspace")
      (ok (rattoon:workspace-persistent web)
          "declared workspaces persist when empty"))))

(deftest declared-persistent-false-workspace-prunes-and-recreates
  (with-default-compositor (compositor)
    (load-text compositor
               "(define-workspace \"work\")
                (define-workspace \"scratch\" :persistent nil)")
    (let* ((output (rattoon:focused-output compositor))
           (scratch (rattoon:output-workspace output "scratch")))
      (ok scratch "a declared dynamic workspace exists when declared")
      (ok (null (rattoon:workspace-persistent scratch)))
      (ok (= 1 (rattoon:output-prune-workspaces output))
          "the empty, unselected dynamic workspace is pruned")
      (ok (null (rattoon:output-workspace output "scratch"))
          "and gone from the output")
      (rattoon:switch-workspace "scratch" :compositor compositor)
      (let ((recreated (rattoon:output-workspace output "scratch")))
        (ok recreated "selecting the declared name creates it again on demand")
        (ok (rattoon:workspace-persistent-declared-p recreated)
            "with its declaration metadata")
        (ok (null (rattoon:workspace-persistent recreated))
            "and its dynamic persistence")))))

(deftest per-output-workspace-options-are-validated-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(configure-output \"output-1\" :cyclic-workspaces t
                                 :workspace-axis \"horizontal\")")
    (let ((output (rattoon:focused-output compositor)))
      (ok (eq t (rattoon:output-cyclic-workspaces output))
          ":cyclic-workspaces is stored on the output")
      (ok (rattoon:output-cyclic-workspaces-explicit-p output)
          "as an explicit choice rather than the legacy default")
      (ok (eq :horizontal (rattoon:output-workspace-axis output))
          "and the workspace axis accepts its string spelling"))
    (load-text compositor "(configure-output \"output-1\" :scale 1)")
    (let ((output (rattoon:focused-output compositor)))
      (ok (null (rattoon:output-cyclic-workspaces output))
          "a reload restores the cyclic default")
      (ok (null (rattoon:output-cyclic-workspaces-explicit-p output))
          "is unset again")
      (ok (eq :unset (rattoon:output-workspace-axis output))
          "and the axis is unset"))
    (let ((condition (load-fails compositor
                                 "(configure-output \"output-1\" :min-workspaces 5)")))
      (ok (search ":min-workspaces" (rattoon:config-error-detail condition))
          ":min-workspaces is refused by name")
      (ok (search "DEFINE-WORKSPACE" (rattoon:config-error-detail condition))
          "and points at workspace declarations instead"))
    (let ((condition (load-fails compositor
                                 "(configure-output \"output-1\" :workspace-axis :diagonal)")))
      (ok (search ":workspace-axis" (rattoon:config-error-detail condition))
          "an unknown workspace axis is refused by name"))))

(deftest configure-output-names-a-default-layout-and-scrolling-extent
  (with-compositor (compositor)
    (load-text compositor
               "(configure-output \"output-1\"
                 :default-layout '(:scrolling :default-extent-fraction 1/3))")
    (let ((output (rattoon:focused-output compositor)))
      (ok (equal '(:type :scrolling :default-extent-fraction 1/3)
                 (rattoon:output-default-layout-spec output))
          ":default-layout is stored on the output as a layout spec")
      (dolist (name '("1" "2" "3"))
        (let ((layout (rattoon:workspace-layout
                       (rattoon:workspace-named name compositor))))
          (ok (eq :scrolling (rattoon:layout-name layout))
              (format nil "workspace ~A on the output takes the output default" name))
          (ok (= 1/3 (rattoon:scrolling-default-extent layout))
              (format nil "workspace ~A carries the scrolling default extent" name))))
      (let ((created (rattoon:create-workspace :name "later" :select nil
                                               :compositor compositor)))
        (ok (eq :scrolling (rattoon:layout-name (rattoon:workspace-layout created)))
            "a workspace created later starts with the output default")
        (ok (= 1/3 (rattoon:scrolling-default-extent
                    (rattoon:workspace-layout created)))
            "including the scrolling default extent")))
    (let ((condition (load-fails compositor
                                 "(configure-output \"output-1\" :default-layout :bogus)")))
      (ok (search ":default-layout" (rattoon:config-error-detail condition))
          "an unknown default layout is refused naming :default-layout"))
    (let ((condition (load-fails compositor
                                 "(configure-output \"output-1\"
                    :default-layout '(:scrolling :default-extent-fraction 2))")))
      (ok (search ":default-layout" (rattoon:config-error-detail condition))
          "a bad layout option is refused naming :default-layout"))))

(deftest output-layout-default-precedence-is-workspace-then-output-then-session
  (with-compositor (compositor)
    (rattoon:add-output :compositor compositor :name "SECOND-1"
                        :width 400 :height 300 :workspace-count 1)
    (load-text compositor
               "(set-default-layout :master :master-count 4)
                (configure-output \"output-1\"
                  :default-layout '(:scrolling :default-extent-fraction 1/2))
                (configure-output \"SECOND-1\" :default-layout :dwindle)
                (set-workspace-layout \"2\" :monocle)
                (define-workspace \"3\" :number 3 :output \"output-1\"
                                  :layout :floating)")
    (let ((first (rattoon:output-named "output-1" compositor)))
      (let ((one (rattoon:workspace-layout (rattoon:output-workspace first "1")))
            (two (rattoon:workspace-layout (rattoon:output-workspace first "2")))
            (three (rattoon:workspace-layout (rattoon:output-workspace first "3"))))
        (ok (eq :scrolling (rattoon:layout-name one))
            "the output default beats the session default")
        (ok (= 1/2 (rattoon:scrolling-default-extent one))
            "with its scrolling extent")
        (ok (eq :monocle (rattoon:layout-name two))
            "a workspace setter beats the output default")
        (ok (eq :floating (rattoon:layout-name three))
            "a declaration layout beats the output default"))
      (ok (eq :dwindle
              (rattoon:layout-name
               (rattoon:workspace-layout
                (rattoon:output-workspace (rattoon:output-named "SECOND-1" compositor)
                                         "1"))))
          "each output has its own default layout"))
    ;; The most specific default does not depend on call order.
    (load-text compositor
               "(configure-output \"output-1\" :default-layout :dwindle)
                (set-default-layout :monocle)")
    (let ((first (rattoon:output-named "output-1" compositor))
          (second (rattoon:output-named "SECOND-1" compositor)))
      (ok (eq :dwindle
              (rattoon:layout-name
               (rattoon:workspace-layout (rattoon:output-workspace first "1"))))
          "a later session default still leaves the output's own default in force")
      (ok (eq :monocle
              (rattoon:layout-name
               (rattoon:workspace-layout (rattoon:output-workspace second "1"))))
          "an output with no default follows the session default"))
    ;; :default-layout NIL hands the output back to the session default.
    (load-text compositor
               "(configure-output \"output-1\" :default-layout :scrolling)
                (set-default-layout :monocle)
                (configure-output \"output-1\" :default-layout nil)")
    (let ((first (rattoon:output-named "output-1" compositor)))
      (ok (null (rattoon:output-default-layout-spec first))
          ":default-layout nil clears the output default")
      (ok (eq :monocle
              (rattoon:layout-name
               (rattoon:workspace-layout (rattoon:output-workspace first "1"))))
          "and hands its workspaces back to the session default"))
    ;; A reload that omits :default-layout returns the output to the session default.
    (load-text compositor "(configure-output \"output-1\" :default-layout :dwindle)")
    (load-text compositor "(set-default-layout :scrolling)")
    (let ((first (rattoon:output-named "output-1" compositor)))
      (ok (null (rattoon:output-default-layout-spec first))
          "a reload clears the output's default layout")
      (ok (eq :scrolling
              (rattoon:layout-name
               (rattoon:workspace-layout (rattoon:output-workspace first "1"))))
          "and its workspaces follow the session default again"))))

(deftest configured-output-layout-default-applies-to-a-hotplugged-output
  (with-default-compositor (compositor)
    (load-text compositor
               "(configure-output \"HDMI-1\"
                  :default-layout '(:scrolling :default-extent-fraction 1/2))
                (define-workspace \"media\" :number 1 :output \"HDMI-1\"
                                  :layout :floating)
                (define-workspace \"work\" :number 2 :output \"HDMI-1\")")
    (let* ((hdmi (rattoon:add-output :compositor compositor :name "HDMI-1"
                                     :width 320 :height 240))
           (media (rattoon:output-workspace hdmi "media"))
           (work (rattoon:output-workspace hdmi "work")))
      (ok (eq :floating (rattoon:layout-name (rattoon:workspace-layout media)))
          "a declared workspace keeps its explicit layout")
      (ok (eq :scrolling (rattoon:layout-name (rattoon:workspace-layout work)))
          "an undeclared layout takes the hotplugged output's default")
      (ok (= 1/2 (rattoon:scrolling-default-extent
                  (rattoon:workspace-layout work)))
          "with the configured scrolling extent"))))

(deftest declared-workspaces-rebuild-on-hotplug
  (with-default-compositor (compositor)
    (load-text compositor
               "(define-workspace \"chat\" :number 4 :output \"HDMI-1\" :type :group
                    :layout :dwindle :tabs '(:wrap-focus nil) :persistent nil)")
    (ok (= 1 (rattoon:output-workspace-count (rattoon:focused-output compositor)))
        "the missing output's declaration left the other output's default alone")
    (let* ((second (rattoon:add-output :compositor compositor :name "HDMI-1"
                                       :width 320 :height 240))
           (chat (rattoon:output-workspace second "chat")))
      (ok chat "a hotplugged output gets the declared workspace")
      (ok (= 1 (rattoon:output-workspace-count second))
          "the declaration replaced the hotplugged output's dynamic default")
      (ok (string= "chat" (rattoon:workspace-name chat)))
      (ok (= 4 (rattoon:workspace-number chat)))
      (ok (eq :group (rattoon:workspace-type chat)))
      (ok (eq :dwindle (rattoon:layout-name (rattoon:workspace-layout chat))))
      (ok (equal '(:wrap-focus nil) (rattoon:workspace-tab-options chat)))
      (ok (rattoon:workspace-persistent-declared-p chat))
      (ok (null (rattoon:workspace-persistent chat)))
      (ok (eq chat (rattoon:output-selection second))
          "and the new output starts on its lowest-numbered workspace"))))

(deftest removed-region-configuration-forms-fail-clearly
  (with-compositor (compositor)
    (dolist (form '("(define-region \"left\" :grouping :desktops)"
                    "(define-split :row 1/2 \"left\" \"right\")"
                    "(split :column 1/2 \"top\" \"bottom\")"
                    "(set-group-layout \"left\" \"web\" :layout :master)"))
      (let ((condition (load-fails compositor form)))
        (ok (search "DEFINE-WORKSPACE" (rattoon:config-error-detail condition))
            (format nil "~A points at DEFINE-WORKSPACE" form))))))

(deftest window-rules-refuse-the-removed-region-selector
  (with-compositor (compositor)
    (dolist (form '("(add-window-rule :app-id \"x\" :region \"left\")"
                    "(add-window-rule :app-id \"x\" :match '(:region \"left\"))"))
      (let ((condition (load-fails compositor form)))
        (ok (search ":workspace" (rattoon:config-error-detail condition))
            (format nil "~A points at :workspace" form))))))

(deftest workspace-layout-selectors-take-name-or-number
  (with-compositor (compositor)
    (load-text compositor
               "(set-workspace-layout 2 :dwindle)
                (set-workspace-layout \"3\" :monocle)")
    (ok (eq :dwindle
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named 2 compositor))))
        "a positive number names the workspace to configure")
    (ok (eq :monocle
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named "3" compositor))))
        "and a name does the same")
    (let ((condition (load-fails compositor
                                 "(set-workspace-layout 0 :master)")))
      (ok (search "positive integer" (rattoon:config-error-detail condition))
          "a non-positive workspace number is refused clearly"))))

(deftest workspace-declaration-layout-precedence-follows-call-order
  (with-compositor (compositor)
    (load-text compositor
               "(set-workspace-layout \"2\" :monocle)
                (define-workspace \"2\" :layout :dwindle)")
    (ok (eq :dwindle
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named "2" compositor))))
        "a declaration after SET-WORKSPACE-LAYOUT wins")
    (load-text compositor
               "(define-workspace \"2\" :layout :dwindle)
                (set-workspace-layout \"2\" :monocle)")
    (ok (eq :monocle
            (rattoon:layout-name
             (rattoon:workspace-layout (rattoon:workspace-named "2" compositor))))
        "a SET-WORKSPACE-LAYOUT after the declaration wins")))

;;; ---------------------------------------------------------------------------
;;; Pointer device sections, per-device overrides and swipe gestures (D334, D335)
;;; ---------------------------------------------------------------------------

(deftest set-pointer-accepts-device-sections-and-normalises-them
  (with-compositor (compositor)
    (load-text compositor
               "(set-pointer
  :touchpad '(:enabled t :tap t :tap-and-drag nil :drag-lock :sticky
              :sensitivity 0.25 :scroll-factor (:vertical 1.5 :horizontal 2.0)
              :disable-while-typing t :scroll-method :two-finger
              :click-method :clickfinger :tap-button-map :left-middle-right
              :gestures (:three-finger (:up :workspaces :down :workspaces)))
  :mouse '(:natural-scroll t :scroll-button \"MouseBack\" :scroll-button-lock t)
  :tablet '(:enabled t :map-to-output \"DP-1\" :map-to-focused-output nil
            :calibration-matrix (1 0 0 0 1 0))
  :touch '(:enabled nil :map-to-output \"eDP-1\")
  :devices '((:name \"Acme Gaming Mouse\" :accel-profile :flat :sensitivity 0.0)
             (:name \"Acme Touchpad\" :tap nil :left-handed t)))")
    (let* ((settings (cf:compositor-pointer-settings compositor))
           (touchpad (getf settings :touchpad))
           (mouse (getf settings :mouse))
           (tablet (getf settings :tablet))
           (touch (getf settings :touch))
           (devices (getf settings :devices))
           (gestures (getf touchpad :gestures)))
      (ok (eq t (getf touchpad :enabled)))
      (ok (eq t (getf touchpad :tap)))
      (ok (eq nil (getf touchpad :tap-and-drag))
          "an explicit NIL is kept in the plist")
      (ok (eq :sticky (getf touchpad :drag-lock)))
      (ok (= 0.25d0 (getf touchpad :accel-speed))
          ":sensitivity is normalised to the framework's :accel-speed")
      (ok (equal '(:vertical 1.5d0 :horizontal 2.0d0)
                 (getf touchpad :scroll-factor)))
      (ok (eq :two-finger (getf touchpad :scroll-method)))
      (ok (eq :clickfinger (getf touchpad :click-method)))
      (ok (eq :left-middle-right (getf touchpad :tap-button-map)))
      (ok (equal '(:three-finger (:up :workspaces :down :workspaces
                                   :left :none :right :none)
                   :four-finger (:up :none :down :none :left :none :right :none))
                 gestures)
          "omitted directions default to :none and the other finger count stays unclaimed")
      (ok (eq :mouse-back (getf mouse :scroll-button)))
      (ok (eq t (getf mouse :scroll-button-lock)))
      (ok (equal "DP-1" (getf tablet :map-to-output)))
      (ok (equal '(1.0d0 0.0d0 0.0d0 0.0d0 1.0d0 0.0d0)
                 (getf tablet :calibration-matrix)))
      (ok (eq nil (getf touch :enabled)))
      (ok (equal "eDP-1" (getf touch :map-to-output)))
      (ok (= 2 (length devices)))
      (ok (equal "Acme Gaming Mouse" (getf (first devices) :name)))
      (ok (= 0.0d0 (getf (first devices) :accel-speed)))
      (ok (eq nil (getf (second devices) :tap))))))

(deftest set-pointer-keeps-absent-keys-on-a-later-call
  (with-compositor (compositor)
    (let ((rattoon:*compositor* compositor))
      (rattoon:set-pointer :touchpad '(:tap t :natural-scroll nil))
      (rattoon:set-pointer :mouse '(:left-handed t))
      (let ((settings (cf:compositor-pointer-settings compositor)))
        (ok (eq t (getf (getf settings :touchpad) :tap))
            "a later set-pointer that names only the mouse leaves the touchpad section alone")
        (ok (eq nil (getf (getf settings :touchpad) :natural-scroll)))
        (ok (eq t (getf (getf settings :mouse) :left-handed)))))))

(deftest set-pointer-refuses-unknown-and-invalid-device-options
  (with-compositor (compositor)
    (dolist (entry '(("(set-pointer :bogus t)" "BOGUS")
                     ("(set-pointer :touchpad '(:bogus t))" "BOGUS")
                     ("(set-pointer :touchpad '(:sensitivity 2.0))" "sensitivity")
                     ("(set-pointer :mouse '(:scroll-factor 20.0))" "scroll-factor")
                     ("(set-pointer :mouse '(:scroll-factor '(:sideways 2.0)))" "sideways")
                     ("(set-pointer :touchpad '(:drag-lock :forever))" "drag-lock")
                     ("(set-pointer :touchpad '(:scroll-method :thumb))" "scroll-method")
                     ("(set-pointer :mouse '(:scroll-button :toe))" "scroll-button")
                     ("(set-pointer :tablet '(:calibration-matrix (1 0 0)))"
                      "calibration-matrix")
                     ("(set-pointer :devices '((:name \"A\" :tap t) (:name \"A\" :left-handed t)))"
                      "A")
                     ("(set-pointer :devices '((:tap t)))" "name")
                     ("(set-pointer :devices '((:name \"A\" :gestures (:three-finger (:up :none)))))"
                      "GESTURES")
                     ("(set-pointer :touchpad '(:gestures (:three-finger (:up :overview-spread))))"
                      "overview-spread")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition) :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest set-hot-corners-validates-and-normalises
  (with-compositor (compositor)
    (load-text compositor
               "(set-hot-corners
  :top-left '(:enabled t :delay-ms 250 :action (overview-toggle))
  :bottom-right '(:enabled nil :action (lambda () nil)))")
    (let ((corners (rattoon:compositor-hot-corners compositor)))
      (ok (eq t (getf (getf corners :top-left) :enabled)))
      (ok (= 250 (getf (getf corners :top-left) :delay-ms)))
      (ok (functionp (getf (getf corners :top-left) :action)))
      (ok (eq nil (getf (getf corners :top-right) :enabled))
          "an omitted corner is disabled with the defaults")
      (ok (= 500 (getf (getf corners :top-right) :delay-ms)))
      (ok (functionp (getf (getf corners :bottom-right) :action))
          "a disabled corner keeps its compiled action")
      (ok (null (getf (getf corners :bottom-left) :action))))
    (dolist (entry '(("(set-hot-corners :top-corner '(:enabled t :action (launch \"x\")))"
                      "top-corner")
                     ("(set-hot-corners :top-left '(:enabled t :delay-ms -1 :action (launch \"x\")))"
                      "delay-ms")
                     ("(set-hot-corners :top-left '(:enabled t :bogus t))" "BOGUS")
                     ("(set-hot-corners :top-left '(:enabled t))" "action")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition) :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest reload-clears-hot-corners-and-pointer-gestures
  (with-compositor (compositor)
    (load-text compositor
               "(set-pointer :touchpad '(:gestures (:three-finger (:up :workspaces))))
(set-hot-corners :top-left '(:enabled t :delay-ms 0 :action (overview-toggle)))")
    (ok (rattoon:compositor-hot-corners compositor))
    (ok (getf (getf (cf:compositor-pointer-settings compositor) :touchpad) :gestures))
    (load-text compositor ";; empty reload")
    (ok (null (rattoon:compositor-hot-corners compositor))
        "a reload that drops SET-HOT-CORNERS disables every corner")
    (ok (null (cf:compositor-pointer-settings compositor))
        "a reload that drops SET-POINTER returns the pointer settings to nil")
    (ok (null (rattoon:compositor-gesture-swipe compositor)))))

;;; ---------------------------------------------------------------------------
;;; Focus modes, cursor warping and session input policy (D336, D337)
;;; ---------------------------------------------------------------------------

(deftest set-pointer-accepts-focus-modes-and-raise-options
  (with-compositor (compositor)
    (load-text compositor
               "(set-pointer :focus-mode :always :follows-mouse-max-scroll 0.5
                             :hover-raises t :hover-raise-delay-ms 250
                             :refocus-raises t)")
    (ok (eq :always (rattoon:compositor-focus-mode compositor)))
    (ok (eq t (rattoon:compositor-focus-follows-mouse compositor))
        "the compatibility boolean reads true for any following mode")
    (ok (= 0.5d0 (rattoon:compositor-follows-mouse-max-scroll compositor)))
    (ok (eq t (rattoon:compositor-hover-raises compositor)))
    (ok (= 250 (rattoon:compositor-hover-raise-delay-ms compositor)))
    (ok (eq t (rattoon:compositor-refocus-raises compositor)))
    (let ((rattoon:*compositor* compositor))
      (rattoon:set-pointer :focus-mode :sloppy)
      (ok (eq :sloppy (rattoon:compositor-focus-mode compositor)))
      (ok (eq t (rattoon:compositor-hover-raises compositor))
          "an absent focus key leaves the other focus answers alone"))
    (load-text compositor "(set-pointer :focus-follows-mouse t)")
    (ok (eq :sloppy (rattoon:compositor-focus-mode compositor))
        "the old boolean spelling maps to sloppy following")
    (load-text compositor "(set-pointer :focus-follows-mouse nil)")
    (ok (eq :off (rattoon:compositor-focus-mode compositor)))
    (ok (null (rattoon:compositor-focus-follows-mouse compositor)))
    (dolist (entry '(("(set-pointer :focus-mode :sometimes)" ":focus-mode")
                     ("(set-pointer :focus-mode :off :focus-follows-mouse t)"
                      "focus-mode")
                     ("(set-pointer :follows-mouse-max-scroll -1)" "follows-mouse-max-scroll")
                     ("(set-pointer :hover-raise-delay-ms 10001)" "hover-raise-delay-ms")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest set-cursor-accepts-follows-focus-and-warp-on-open
  (with-compositor (compositor)
    (load-text compositor "(set-cursor :follows-focus t :warp-on-open t)")
    (ok (eq t (rattoon:compositor-cursor-follows-focus compositor)))
    (ok (eq t (rattoon:compositor-cursor-warp-on-open compositor)))
    (load-text compositor "(set-cursor :size 20)")
    (ok (null (rattoon:compositor-cursor-follows-focus compositor))
        "a cursor section that omits the warping keys resets them")
    (ok (null (rattoon:compositor-cursor-warp-on-open compositor)))))

(deftest set-input-validates-applies-and-resets
  (with-compositor (compositor)
    (load-text compositor
               "(set-input :middle-click-paste nil :client-window-drag nil
                           :window-drag-toggle :floating
                           :mod-right-double-click :maximize
                           :tiled-edge-resize t
                           :drag-edge-scroll '(:enabled t :trigger-zone 40
                                               :delay-ms 50 :max-speed 800.0))")
    (ok (null (rattoon:compositor-middle-click-paste compositor)))
    (ok (null (cf:compositor-primary-selection-enabled-p compositor)))
    (ok (null (srv:seat-primary-selection-enabled-p
               (cf:compositor-seat compositor)))
        "the seat refuses primary selections while paste is off")
    (flet ((primary-global ()
             (find "zwp_primary_selection_device_manager_v1"
                   (srv:display-globals (cf:compositor-display compositor))
                   :key #'srv:global-interface :test #'string=)))
      (ok (null (primary-global))
          "turning middle-click paste off removes the primary-selection global"))
    (ok (null (srv:seat-primary-selection-enabled-p
               (cf:compositor-seat compositor)))
        "and the seat refuses primary selections while paste is off")
    (ok (null (rattoon:compositor-client-window-drag compositor)))
    (ok (eq :floating (rattoon:compositor-window-drag-toggle compositor)))
    (ok (eq :maximize (rattoon:compositor-mod-right-double-click compositor)))
    (ok (eq t (rattoon:compositor-tiled-edge-resize compositor)))
    (let ((scroll (rattoon:compositor-drag-edge-scroll compositor)))
      (ok (eq t (getf scroll :enabled)))
      (ok (= 40 (getf scroll :trigger-zone)))
      (ok (= 50 (getf scroll :delay-ms)))
      (ok (= 800.0d0 (getf scroll :max-speed))))
    (load-text compositor ";; empty reload")
    (ok (eq t (rattoon:compositor-middle-click-paste compositor))
        "a reload that drops SET-INPUT restores the defaults")
    (ok (eq t (cf:compositor-primary-selection-enabled-p compositor)))
    (ok (eq t (srv:seat-primary-selection-enabled-p
               (cf:compositor-seat compositor)))
        "and turns the seat's primary selection back on")
    (flet ((primary-global ()
             (find "zwp_primary_selection_device_manager_v1"
                   (srv:display-globals (cf:compositor-display compositor))
                   :key #'srv:global-interface :test #'string=)))
      (ok (primary-global)
          "and offers primary selection again"))
    (ok (eq t (rattoon:compositor-client-window-drag compositor)))
    (ok (eq :none (rattoon:compositor-window-drag-toggle compositor)))
    (ok (eq :none (rattoon:compositor-mod-right-double-click compositor)))
    (ok (null (rattoon:compositor-tiled-edge-resize compositor)))
    (ok (null (getf (rattoon:compositor-drag-edge-scroll compositor) :enabled))
        "drag edge scrolling stays off by default")
    (dolist (entry '(("(set-input :bogus t)" "BOGUS")
                     ("(set-input :window-drag-toggle :sometimes)" "window-drag-toggle")
                     ("(set-input :mod-right-double-click :close)" "mod-right-double-click")
                     ("(set-input :x11-input-allow t)" "x11-input-allow")
                     ("(set-input :drag-edge-scroll '(:trigger-zone 0))" "trigger-zone")
                     ("(set-input :drag-edge-scroll '(:delay-ms -1))" "delay-ms")
                     ("(set-input :drag-edge-scroll '(:max-speed 0.5))" "max-speed")
                     ("(set-input :drag-edge-scroll '(:bogus t))" "BOGUS")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest define-scratchpad-declares-options-and-validates
  (with-compositor (compositor)
    (load-text compositor
               "(define-scratchpad \"music\"
                    :spawn-when-empty \"spotify --minimized\"
                    :hide-when-empty t
                    :proportional-size t
                    :modal nil
                    :sticky t)
                (define-scratchpad :name \"notes\" :spawn-when-empty '(\"notesapp\" \"-e\"))
                (define-scratchpad \"default\" :sticky t)")
    (let ((music (rattoon:scratchpad-named "music" compositor))
          (notes (rattoon:scratchpad-named "notes" compositor))
          (default (rattoon:scratchpad-named nil compositor)))
      (ok (string= "music" (rattoon:scratchpad-name music)))
      (ok (equal '("spotify" "--minimized")
                 (rattoon:scratchpad-spawn-when-empty music))
          "a string command becomes its words")
      (ok (eq t (rattoon:scratchpad-hide-when-empty music)))
      (ok (eq t (rattoon:scratchpad-proportional-size music)))
      (ok (null (rattoon:scratchpad-modal music))
          ":modal nil is stored")
      (ok (eq t (rattoon:scratchpad-sticky music)))
      (ok (equal '("notesapp" "-e")
                 (rattoon:scratchpad-spawn-when-empty notes))
          "a word list is accepted as the command")
      (ok (eq t (rattoon:scratchpad-modal notes))
          "an omitted :modal keeps the default true")
      (ok (eq t (rattoon:scratchpad-sticky default))
          "the implicit default pad can be configured by name")
      (ok (eq t (rattoon:scratchpad-modal default))
          "with its other options at defaults"))
    ;; A reload keeps the default pad object and drops named pads no longer declared.
    (let ((default-before (rattoon:scratchpad-named nil compositor)))
      (load-text compositor ";; empty reload")
      (ok (eq default-before (rattoon:scratchpad-named nil compositor))
          "the implicit default pad survives a reload")
      (ok (null (rattoon:scratchpad-sticky default-before))
          "with its options reset when the new file drops them")
      (ok (eq t (rattoon:scratchpad-modal default-before)))
      (ok (null (rattoon:scratchpad-named "music" compositor nil))
          "a named pad the new file no longer declares is removed")))
  (with-compositor (compositor)
    (dolist (entry '(("(define-scratchpad \"x\" :bogus t)" ":bogus")
                     ("(define-scratchpad \"\")" "cannot be empty")
                     ("(define-scratchpad 7)" "must be a string or symbol")
                     ("(define-scratchpad \"x\" :spawn-when-empty \"\")"
                      "spawn-when-empty")
                     ("(define-scratchpad \"x\" :spawn-when-empty '(\"\"))"
                      "spawn-when-empty")
                     ("(define-scratchpad \"x\") (define-scratchpad \"x\")"
                      "more than once")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest set-threads-is-recorded-validated-and-reset-on-reload
  (with-compositor (compositor)
    (ok (null (rattoon:compositor-threads-enabled-p compositor))
        "the single-threaded path is the headless default")
    (load-text compositor "(set-threads :enabled t)")
    (ok (eq t (rattoon:compositor-threads-enabled-p compositor)))
    (load-text compositor "(set-threads nil)")
    (ok (null (rattoon:compositor-threads-enabled-p compositor))
        "a bare boolean is accepted as the shorthand")
    (load-text compositor "(set-threads :enabled t)")
    (load-text compositor ";; empty reload")
    (ok (null (rattoon:compositor-threads-enabled-p compositor))
        "a reload that omits SET-THREADS returns to the headless default")
    (dolist (text '("(set-threads :bogus t)" "(set-threads :enabled)"))
      (let ((condition (load-fails compositor text)))
        (ok (search "set-threads" (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A is refused with a SET-THREADS message" text))))))

(deftest set-overview-and-switcher-apply-validate-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(set-overview :zoom 1/2 :titles nil :close-buttons nil)
                (set-overview :titles t)
                (set-switcher :mru t :show-caption nil :show-all-outputs nil
                              :current-workspace-only t)")
    (let ((overview (rattoon::overview-settings-of compositor))
          (switcher (cf:compositor-switcher-settings compositor)))
      (ok (= 0.5d0 (rattoon::overview-settings-zoom overview))
          "SET-OVERVIEW records the zoom cap")
      (ok (eq t (rattoon::overview-settings-titles overview))
          "a later call in the same load updates only the keys it names")
      (ok (null (rattoon::overview-settings-close-buttons overview))
          "and leaves the keys it omits alone")
      (ok (eq t (getf switcher :mru)))
      (ok (null (getf switcher :show-caption)))
      (ok (null (getf switcher :show-all-outputs)))
      (ok (eq t (getf switcher :current-workspace-only))))
    (load-text compositor ";; empty reload")
    (let ((overview (rattoon::overview-settings-of compositor)))
      (ok (null (rattoon::overview-settings-zoom overview))
          "a reload restores the overview zoom default")
      (ok (eq t (rattoon::overview-settings-titles overview)) "and its titles")
      (ok (eq t (rattoon::overview-settings-close-buttons overview))
          "and its close boxes"))
    (ok (null (cf:compositor-switcher-settings compositor))
        "a reload restores the switcher defaults")
    (dolist (entry '(("(set-overview :zoom 0.05)" ":zoom")
                     ("(set-overview :zoom 0.9)" ":zoom")
                     ("(set-overview :background-blur t)" "background-blur")
                     ("(set-overview :workspace-wallpaper t)" "workspace-wallpaper")
                     ("(set-overview :shortcuts t)" ":shortcuts")
                     ("(set-overview :shortcut-keys \"123\")" "shortcut-keys")
                     ("(set-overview :scroll-factor-horizontal 2)" "scroll-factor-horizontal")
                     ("(set-overview :scroll-factor-vertical 0.5)" "scroll-factor-vertical")
                     ("(set-overview :right-button-pan t)" "right-button-pan")
                     ("(set-overview :bogus t)" "BOGUS")
                     ("(set-switcher :style :grid)" ":style")
                     ("(set-switcher :show-count t)" "show-count")
                     ("(set-switcher :show-app-icon t)" "show-app-icon")
                     ("(set-switcher :colorize-icons t)" "colorize-icons")
                     ("(set-switcher :bogus t)" "BOGUS")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))
    (load-text compositor
               "(set-overview :background-blur nil :workspace-wallpaper nil
                              :shortcuts nil :shortcut-keys nil
                              :scroll-factor-horizontal 1.0
                              :scroll-factor-vertical 1 :right-button-pan nil)
                (set-switcher :style nil :show-count nil :show-app-icon nil
                              :colorize-icons nil)")
    (ok t "the unimplemented keys accept their default NIL/1.0 values")))

(deftest set-session-and-xwayland-capabilities-validate-and-reset
  (with-compositor (compositor)
    (setf (rattoon:compositor-xwayland-native-resolution compositor) nil
          (rattoon:compositor-xwayland-xsettings compositor) nil
          (rattoon:compositor-xwayland-primary-output compositor) "DP-1"
          (rattoon:compositor-nvidia-sync-workaround compositor) nil
          (rattoon:compositor-focus-on-activate compositor) nil
          (rattoon:compositor-attach-modal-dialogs compositor) t)
    (load-text compositor
               "(set-session :nvidia-sync-workaround t :focus-on-activate nil
                             :attach-modal-dialogs t)
                (set-xwayland :native-resolution t :xsettings t :primary-output nil)")
    (ok (eq t (rattoon:compositor-nvidia-sync-workaround compositor))
        "SET-SESSION records the current NVIDIA wait policy")
    (ok (null (rattoon:compositor-focus-on-activate compositor))
        "SET-SESSION records the activation-request default")
    (ok (eq t (rattoon:compositor-attach-modal-dialogs compositor))
        "and the parented-dialog attachment default")
    (ok (eq t (rattoon:compositor-xwayland-native-resolution compositor))
        "SET-XWAYLAND records the native-resolution capability")
    (ok (eq t (rattoon:compositor-xwayland-xsettings compositor))
        "and the XSETTINGS capability")
    (ok (null (rattoon:compositor-xwayland-primary-output compositor))
        "and the unmanaged primary default")
    (ok (not (rattoon:compositor-xwayland-enabled compositor))
        "naming only capabilities leaves managed Xwayland disabled")
    (setf (rattoon:compositor-xwayland-native-resolution compositor) nil
          (rattoon:compositor-xwayland-xsettings compositor) nil
          (rattoon:compositor-xwayland-primary-output compositor) "DP-1"
          (rattoon:compositor-nvidia-sync-workaround compositor) nil
          (rattoon:compositor-focus-on-activate compositor) nil
          (rattoon:compositor-attach-modal-dialogs compositor) t)
    (load-text compositor ";; empty reload")
    (ok (eq t (rattoon:compositor-nvidia-sync-workaround compositor))
        "a reload restores the NVIDIA wait policy")
    (ok (eq t (rattoon:compositor-focus-on-activate compositor))
        "a reload restores the activation-request default")
    (ok (null (rattoon:compositor-attach-modal-dialogs compositor))
        "and the parented-dialog attachment default")
    (ok (eq t (rattoon:compositor-xwayland-native-resolution compositor)))
    (ok (eq t (rattoon:compositor-xwayland-xsettings compositor)))
    (ok (null (rattoon:compositor-xwayland-primary-output compositor)))
    (dolist (entry '(("(set-session :nvidia-sync-workaround nil)" "nvidia-sync-workaround")
                     ("(set-session :nvidia-sync-workaround :sometimes)" "nvidia-sync-workaround")
                     ("(set-session :focus-on-activate :sometimes)" "focus-on-activate")
                     ("(set-session :attach-modal-dialogs :sometimes)" "attach-modal-dialogs")
                     ("(set-session :bogus t)" "BOGUS")
                     ("(set-xwayland :native-resolution nil)" "native-resolution")
                     ("(set-xwayland :xsettings nil)" "xsettings")
                     ("(set-xwayland :primary-output \"DP-1\")" "primary-output")
                     ("(set-xwayland :bogus t)" "BOGUS")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest idle-blank-colour-follows-palette-or-explicit-colour
  (with-compositor (compositor)
    (load-text compositor "(set-colors :background \"#101014\")")
    (ok (= #xFF101014 (cf:compositor-blank-background compositor))
        "the blank follows the palette background when no colour is named")
    (load-text compositor "(set-idle-policy :timeout 300 :blank 600
                                           :blank-colour \"#223344\")")
    (ok (= #xFF223344 (cf:compositor-blank-background compositor))
        "an explicit blank colour wins over the palette")
    (load-text compositor "(set-colors :background \"#101014\")
                            (set-idle-policy :blank-colour nil)")
    (ok (= #xFF101014 (cf:compositor-blank-background compositor))
        "a nil blank colour returns to the palette background")
    (load-text compositor ";; an empty reload")
    (ok (= #xFF141419 (cf:compositor-blank-background compositor))
        "a reload that omits the idle colour returns to the default palette background")
    (let ((condition
            (load-fails compositor "(set-idle-policy :blank-colour \"#12345\")")))
      (ok (search "blank-colour" (rattoon:config-error-detail condition)
                  :test #'char-equal)
          "a malformed blank colour is refused naming the option"))))

(deftest a-vt-threads-default-survives-reload-and-can-be-disabled
  (with-compositor (compositor)
    (setf (rattoon::compositor-threads-default-enabled-p compositor) t
          (rattoon:compositor-threads-enabled-p compositor) t)
    (load-text compositor ";; a VT file that omits SET-THREADS")
    (ok (eq t (rattoon:compositor-threads-enabled-p compositor))
        "a VT reload that omits SET-THREADS keeps the threaded default")
    (load-text compositor "(set-threads :enabled nil)")
    (ok (null (rattoon:compositor-threads-enabled-p compositor))
        "an explicit NIL selects the single-threaded fallback")
    (load-text compositor ";; omitted again")
    (ok (eq t (rattoon:compositor-threads-enabled-p compositor))
        "a later reload returns to the VT default")
    (load-text compositor "(set-threads t)")
    (ok (eq t (rattoon:compositor-threads-enabled-p compositor)))))

(deftest set-events-configures-lid-commands-and-resets
  (with-compositor (compositor)
    (load-text compositor
               "(set-events :lid-close \"notify-send closed\"
                            :lid-open '(\"notify-send\" \"open\"))")
    (ok (equal '("notify-send" "closed")
               (rattoon:compositor-lid-close-command compositor)))
    (ok (equal '("notify-send" "open")
               (rattoon:compositor-lid-open-command compositor)))
    (let* ((launched '())
           (rattoon:*spawner* (lambda (&rest arguments)
                                (push arguments launched) :fake-process)))
      (ok (eq :fake-process (cf:lid-state-changed compositor t))
          "a closed lid runs the close command")
      (ok (equal '("notify-send" "closed")
                 (member "notify-send" (first (first launched)) :test #'string=))
          "with the configured words")
      (ok (eq :fake-process (cf:lid-state-changed compositor nil))
          "an open lid runs the open command")
      (ok (= 2 (length launched)) "one command per state"))
    (load-text compositor "(set-events :lid-close \"only-close\")")
    (ok (equal '("only-close") (rattoon:compositor-lid-close-command compositor)))
    (ok (null (rattoon:compositor-lid-open-command compositor))
        "an omitted key resets to no command")
    (load-text compositor ";; an empty reload")
    (ok (null (rattoon:compositor-lid-close-command compositor)))
    (dolist (entry '(("(set-events :lid-close \"\")" "lid-close")
                     ("(set-events :lid-close '(\"\"))" "lid-close")
                     ("(set-events :lid-open :sometimes)" "lid-open")
                     ("(set-events :bogus t)" "BOGUS")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))

(deftest security-context-rules-grant-globals-and-reset
  (with-compositor (compositor)
    (load-text compositor
               "(add-security-rule :sandbox-engine \"org.flatpak\"
                                   :app-id '(:regex \"^org[.]example[.]Clipboard$\")
                                   :allow-globals '(\"ext_data_control_manager_v1\" \"zwlr_layer_shell_v1\"))
                (define-security-rule :app-id \"org.example.Other\"
                                      :allow-globals \"zwlr_screencopy_manager_v1\")")
    (ok (= 2 (length (rattoon:compositor-security-rules compositor)))
        "both rule spellings add a rule")
    (let ((match (srv::%make-security-context-record
                  :sandbox-engine "org.flatpak"
                  :app-id "org.example.Clipboard"))
          (engine-mismatch (srv::%make-security-context-record
                            :sandbox-engine "org.flatpak.extra"
                            :app-id "org.example.Clipboard"))
          (other (srv::%make-security-context-record
                  :sandbox-engine "org.flatpak"
                  :app-id "org.example.Other")))
      (ok (cf:security-context-allowed-global-p compositor match "wl_compositor")
          "the baseline globals are allowed without a grant")
      (ok (cf:security-context-allowed-global-p
           compositor match "ext_data_control_manager_v1")
          "a matching rule grants its globals")
      (ok (cf:security-context-allowed-global-p
           compositor match "zwlr_layer_shell_v1")
          "and every global in the rule's list")
      (ok (not (cf:security-context-allowed-global-p
                compositor match "zwlr_screencopy_manager_v1"))
          "a global not listed stays hidden")
      (ok (not (cf:security-context-allowed-global-p
                compositor engine-mismatch "ext_data_control_manager_v1"))
          "the whole-value selector does not match a longer engine name")
      (ok (cf:security-context-allowed-global-p
           compositor other "zwlr_screencopy_manager_v1")
          "another rule grants its own global")
      (ok (not (cf:security-context-allowed-global-p
                compositor other "ext_data_control_manager_v1"))
          "and does not inherit a non-matching rule's grant")
      (ok (cf:security-context-allowed-global-p compositor nil "zwlr_layer_shell_v1")
          "an ordinary connection is unrestricted"))
    (load-text compositor ";; an empty reload")
    (ok (null (rattoon:compositor-security-rules compositor))
        "a reload clears the rules")
    (dolist (entry '(("(add-security-rule :sandbox-engine \"org.flatpak\")"
                      "allow-globals")
                     ("(add-security-rule :sandbox-engine \"org.flatpak\" :allow-globals '())"
                      "allow-globals")
                     ("(add-security-rule :sandbox-engine \"org.flatpak\" :allow-globals 42)"
                      "allow-globals")
                     ("(add-security-rule :allow-globals \"ext_data_control_manager_v1\" :bogus t)"
                      "BOGUS")
                     ("(add-security-rule :sandbox-engine '(:regex \"[\") :allow-globals \"x\")"
                      "regular expression")))
      (let ((condition (load-fails compositor (first entry))))
        (ok (search (second entry) (rattoon:config-error-detail condition)
                    :test #'char-equal)
            (format nil "~A names ~A" (first entry) (second entry)))))))
