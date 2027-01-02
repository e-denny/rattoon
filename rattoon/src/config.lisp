;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The configuration file: where it comes from, what a load resets, and DEFINE-KEY.
;;;;
;;;; A configuration is Lisp loaded into the running image.  There is no schema, no
;;;; parsing and no second representation: the setters in the files they configure
;;;; change the compositor directly, and this file holds the few things that belong to
;;;; the load as a whole -- the paths a session reads, the reset before a load, and the
;;;; one macro (DEFINE-KEY) whose body must run at key-press time rather than at load.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Where the file comes from
;;; ---------------------------------------------------------------------------

(defun default-config-file (&key (config-home (uiop:getenv "XDG_CONFIG_HOME")))
  "The configuration file to use when none is named.

CONFIG-HOME defaults to $XDG_CONFIG_HOME and falls back to ~/.config, as the XDG base
directory specification says.  Returns a pathname, whether or not it exists."
  (merge-pathnames
   "rattoon/init.lisp"
   (uiop:ensure-directory-pathname
    (or (and config-home (plusp (length config-home)) config-home)
        (merge-pathnames ".config/" (user-homedir-pathname))))))

(defparameter *system-config-file* nil
  "The system-wide configuration to fall back on, or NIL to search for one.

NIL means the search SYSTEM-CONFIG-FILE performs: the first rattoon/init.lisp under
$XDG_DATA_DIRS, then this tree's own config/init.lisp, which is what a checkout has
before anything is installed.  A packaged build may set this to the file it installed.")

(defun system-config-file (&key (data-dirs (uiop:getenv "XDG_DATA_DIRS")))
  "The system-wide default configuration, or NIL when the tree has none.

DATA-DIRS defaults to $XDG_DATA_DIRS, and to the specification's default when that is
unset.  A directory that has rattoon/init.lisp wins in order; with none, the file shipped
in this checkout answers, so a session started from the source tree has the same starting
point an installed one would."
  (or *system-config-file*
      (loop for directory in (uiop:split-string (or data-dirs "/usr/local/share:/usr/share")
                                                :separator ":")
            for path = (and (plusp (length directory))
                            (merge-pathnames "rattoon/init.lisp"
                                             (uiop:ensure-directory-pathname directory)))
            when (and path (probe-file path))
              return path)
      (ignore-errors (asdf:system-relative-pathname "rattoon" "config/init.lisp"))))

(defun config-file-for-start (&key (config-home (uiop:getenv "XDG_CONFIG_HOME")))
  "The file a session with no --config reads: the user's, else the system one.

Returns NIL only when neither exists -- a tree with no home configuration and no shipped
default -- which means the built-in defaults.  This is the difference between the
*bare* built-in behaviour and the *typical* configuration rattoon ships: a fresh user gets
keybindings, layouts, a decoration and an idle policy without writing a file first."
  (let ((user (default-config-file :config-home config-home)))
    (or (and (probe-file user) user)
        (let ((system (system-config-file)))
          (and system (probe-file system) system)))))

;;; ---------------------------------------------------------------------------
;;; Starting a load
;;; ---------------------------------------------------------------------------

(defun config-binding-entry-p (entry key modifiers submap modifier-only)
  "Whether ENTRY is the recorded chord for KEY/MODIFIERS in SUBMAP.

The entry is the list (KEY MODIFIERS SUBMAP MODIFIER-ONLY); the submap membership and
modifier-only kind are part of the identity so reloading removes the right phase of a
chord bound in more than one context (D344)."
  (and (listp entry)
       (= (length entry) 4)
       (string-equal key (first entry))
       (= modifiers (second entry))
       (equal submap (third entry))
       (eq (and modifier-only t) (and (fourth entry) t))))

(defun restore-config-unbound-bindings (compositor)
  "Put back the inherited bindings a previous file removed with :UNBIND.

A binding the file itself defined and then unbound is not in this list: the reload
will remove the file's bindings anyway.  A built-in or runtime binding unbind removed
is restored so a reload that omits the :UNBIND returns to the state before the file.
The list is cleared after restoring, ready for this load's :UNBIND forms."
  (dolist (binding (reverse (compositor-config-unbound-bindings compositor)))
    (cf:add-keybinding compositor
                       (cf.keybindings:keybinding-key binding)
                       (cf.keybindings:keybinding-function binding)
                       :modifiers (cf.keybindings:keybinding-modifiers binding)
                       :description (cf.keybindings:keybinding-description binding)
                       :reserved (cf.keybindings:keybinding-reserved-p binding)
                       :release (cf.keybindings:keybinding-release-function binding)
                       :repeat (cf.keybindings:keybinding-repeat-p binding)
                       :cooldown-ms (cf.keybindings:keybinding-cooldown-ms binding)
                       :allow-when-locked
                       (cf.keybindings:keybinding-allow-when-locked-p binding)
                       :allow-when-inhibited
                       (cf.keybindings:keybinding-allow-when-inhibited-p binding)
                       :submap (cf.keybindings:keybinding-submap binding)
                       :submap-after (cf.keybindings:keybinding-submap-after binding)
                       :modifier-only (cf.keybindings:keybinding-modifier-only-p binding)
                       :submap-reset (cf.keybindings:keybinding-submap-reset-p binding)))
  (setf (compositor-config-unbound-bindings compositor) nil))

(defun begin-configuration (compositor)
  "Put COMPOSITOR back to the state a fresh configuration file starts from.

A reload evaluates a file into the session that is already running, so what the previous
file installed has to go first: the keys it bound, its window and layer rules, its
templates for workspaces, and the session settings a file sets.  What is not
reset is structure: an output keeps its workspaces and its clients, which is what makes
a reload that edits one binding leave every window where it was.

The reset is not a validation pass.  A file that fails part-way leaves the state it had
already changed, because loading code is applying it; the caller reports the condition
and the session keeps running."
  (let ((vrr-outputs
          (loop for (name . options) in (compositor-configured-outputs compositor)
                when (member :vrr options)
                  collect name)))
    (dolist (entry (compositor-config-bindings compositor))
      (cf:remove-keybinding compositor (first entry)
                            :modifiers (second entry)
                            :submap (third entry)
                            :modifier-only (fourth entry)))
    (restore-config-unbound-bindings compositor)
    (cf.keybindings:clear-submaps (cf:compositor-keybindings compositor))
    (cf:cancel-modifier-taps compositor)
    (reset-scratchpad-configuration compositor)
    (setf (compositor-config-bindings compositor) nil
          (compositor-rules compositor) nil
          (compositor-layer-rules compositor) nil
          (compositor-decoration compositor) +plain-decoration+
          (compositor-decoration-options compositor) nil
          (compositor-colours compositor) nil
          (compositor-client-side-decorations compositor) nil
          (compositor-prefer-no-csd compositor) nil
          (compositor-opaque-fullscreen compositor) nil
          (compositor-hovered-title-bar-button compositor) nil
          (compositor-pressed-title-bar-button compositor) nil
          (compositor-blur-settings compositor) nil
          (compositor-overview-settings compositor) nil
          (cf:compositor-switcher-settings compositor) nil
          (compositor-animation-settings compositor) nil
          (compositor-gaps compositor) 0
          (compositor-margin compositor) 0
          (compositor-new-exits-fullscreen compositor) nil
          (compositor-client-maximize compositor) :column
          (compositor-struts compositor) nil
          (compositor-default-display compositor) :normal
          (compositor-new-tab-position compositor) :end
          (compositor-wrap-focus compositor) t
          (compositor-scroll-switches-tabs compositor) nil
          (compositor-middle-click-closes compositor) nil
          (compositor-back-and-forth compositor) nil
          (compositor-empty-above compositor) nil
          (compositor-skip-empty compositor) nil
          (compositor-cross-output-switch compositor) :focus
          (compositor-environment compositor) nil
          (compositor-drag-modifier compositor) input:+modifier-mod4+
          (compositor-cursor-size compositor) +cursor-size+
          (compositor-cursor-theme compositor) nil
          (compositor-lock-command compositor) nil
          (compositor-xwayland-enabled compositor) nil
          (compositor-xwayland-command compositor) nil
          (compositor-xwayland-native-resolution compositor) t
          (compositor-xwayland-xsettings compositor) t
          (compositor-xwayland-primary-output compositor) nil
          (compositor-nvidia-sync-workaround compositor) t
          (compositor-focus-on-activate compositor) t
          (compositor-attach-modal-dialogs compositor) nil
          (compositor-blank-colour compositor) nil
          (compositor-lid-close-command compositor) nil
          (compositor-lid-open-command compositor) nil
          (compositor-security-rules compositor) nil
          (compositor-configured-outputs compositor) nil
          (compositor-default-layout-spec compositor) nil
          (compositor-workspace-layout-specs compositor) nil
          (compositor-workspace-rules compositor) nil
          (compositor-threads-enabled-p compositor)
          (compositor-threads-default-enabled-p compositor))
    ;; Display-feature policy is configuration state like enabled: a reload that drops
    ;; :VRR or names an output without :TEARING/:DIRECT-SCANOUT starts from the
    ;; framework defaults before the new file's CONFIGURE-OUTPUT forms run (D297).
    (dolist (output (compositor-outputs compositor))
      (let ((framework (output-framework output)))
        (when framework
          (let ((rule-entry (assoc framework (compositor-vrr-rule-bases compositor)
                                   :test #'eq)))
            (if rule-entry
                ;; A :VRR window rule took an unconfigured output over; restoring its
                ;; captured base before the next file runs keeps a reload that drops
                ;; the rule from stranding the output at the rule's request (D329).
                (let ((base (and (cdr rule-entry) t)))
                  (unless (eq base (and (cf:output-adaptive-sync-p framework) t))
                    (cf:set-output-adaptive-sync framework base)))
                (when (and (member (output-name output) vrr-outputs :test #'string-equal)
                           (cf:output-adaptive-sync-p framework))
                  (cf:set-output-adaptive-sync framework nil))))
          (unless (cf:output-tearing-allowed-p framework)
            (setf (cf:output-tearing-allowed-p framework) t))
          (unless (cf:output-direct-scanout-allowed-p framework)
            (setf (cf:output-direct-scanout-allowed-p framework) t)))))
    (setf (compositor-vrr-rule-bases compositor) nil)
    ;; Enabled is a configuration policy like the pointer picture: a reload that no
    ;; longer disables an output brings it back, and one that still does disables it
    ;; again when its CONFIGURE-OUTPUT form runs.
    (let ((enabled-changed nil))
      (dolist (output (compositor-outputs compositor))
        (when (not (output-enabled-p output))
          (setf (output-enabled-p output) t)
          (setf enabled-changed t)))
      (when enabled-changed
        (cf:update-output-events compositor)
        (cf:request-frame compositor))))
  (cancel-all-animations compositor)
  (clear-custom-curves)
  (cf.render:clear-custom-effects)
  (setf (compositor-transition-groups compositor) nil
        (compositor-scratchpad-dim compositor) nil
        (compositor-dialog-shades compositor) nil)
  (cf:set-idle-policy compositor :timeout nil :blank nil)
  ;; The idle blank's colour belongs to the file too: a reload that omits :BLANK-COLOUR
  ;; returns to the palette's :BACKGROUND, and SET-COLORS below may change it again
  ;; (D357).
  (sync-blank-background compositor)
  (cf:set-pointer-settings compositor nil)
  ;; The pointer sections include gestures and hot corners, so their runtime state
  ;; goes with the settings before the new file runs (D334, D335).
  (reset-touchpad-gestures compositor)
  (reset-hot-corners compositor)
  ;; The cursor policy belongs to the file too: a reload that drops :HARDWARE-CURSOR
  ;; or one of the hide keys returns the pointer to its defaults before the new file
  ;; runs, just as the size and theme above do (D324).
  (cf:set-cursor-policy compositor)
  ;; Cursor warping belongs to the cursor section too (D336).
  (setf (compositor-cursor-follows-focus compositor) nil
        (compositor-cursor-warp-on-open compositor) nil)
  ;; The keyboard's layout tracking belongs to the file too: a reload that omits
  ;; :TRACK-LAYOUT returns to the global layout and forgets remembered window layouts
  ;; without touching the shared lock state or the installed keymap (D333).
  (cf:set-keyboard-policy compositor)
  ;; Focus mode, hover raising and scroll limits belong to the file (D336).
  (reset-focus-policy compositor)
  ;; Session input policy and primary selection belong to the file (D337).
  (reset-input-policy compositor)
  (dolist (group (compositor-groups compositor))
    ;; A workspace that was declared and is no longer declared returns to the
    ;; undeclared default: dynamic and desktop.  An explicit persistent inventory
    ;; (one made with WORKSPACE-COUNT rather than a declaration) is untouched.
    (when (workspace-persistent-declared-p group)
      (setf (workspace-persistent group) nil
            (workspace-type group) :desktop))
    (setf (workspace-layout group)
          (layout-from-spec (list :type :master) :compositor compositor)
          (workspace-layout-explicit-p group) nil
          (workspace-tab-options group) nil
          (workspace-persistent-declared-p group) nil
          (workspace-declared-output group) nil))
  (dolist (output (compositor-outputs compositor))
    (setf (output-cyclic-workspaces output) nil
          (output-cyclic-workspaces-explicit-p output) nil
          (output-workspace-axis output) :unset
          (output-default-layout-spec output) nil
          (output-previous-selection output) nil))
  (answer-decoration-modes compositor)
  (refresh-cursor compositor)
  (refresh-layer-layout compositor)
  (sync-usable-area compositor)
  (apply-layout compositor)
  compositor)

;;; ---------------------------------------------------------------------------
;;; Threading
;;; ---------------------------------------------------------------------------

(defvar *in-config-load* nil
  "True while LOAD-CONFIG is evaluating a file, so SET-THREADS defers driver swap.")

(defun set-session (&rest options)
  "Set the session's general policy and return the plist now in force.

OPTIONS take three boolean keys that default to rattoon's previous behaviour.  A
:window-rule key still wins for the window it matches; these are the session defaults
when a rule does not speak.

:NVIDIA-SYNC-WORKAROUND (default true) describes the GPU renderer's wait: it always
waits with glFinish before every scanout flip, so true is accepted and NIL is refused
by name because skipping the wait would need an explicit-sync renderer fence (D355).
:FOCUS-ON-ACTIVATE (default true) is the session policy for xdg_activation_v1 requests
when no matching rule sets the key; NIL keeps application activation requests from
taking the keyboard and reveal, while a taskbar's explicit activate still works
(D327, D357).  :ATTACH-MODAL-DIALOGS (default NIL) attaches parented toplevels to their
parent's workspace and moves them with the parent when no matching rule sets
:ATTACH-TO-PARENT; a tooltip-like parented toplevel follows too because rattoon has no
xdg-dialog modal hint (D357).

An omitted key resets to the default because the call owns the section, and
BEGIN-CONFIGURATION resets all three before a reload; a refusal leaves the previous
settings untouched."
  (let ((compositor (config-compositor))
        (nvidia-sync-workaround t)
        (focus-on-activate t)
        (attach-modal-dialogs nil)
        (unknown '()))
    (loop for cell on options by #'cddr
          for key = (first cell)
          for value = (second cell)
          do (cond
               ((null (cdr cell))
                (error "set-session: ~S needs a value" key))
               ((eq key :nvidia-sync-workaround)
                (unless (member value '(t nil))
                  (error ":nvidia-sync-workaround must be true or false, not ~S" value))
                (unless value
                  (error ":nvidia-sync-workaround false is not supported yet: rattoon's GPU renderer waits with glFinish before every scanout flip; skipping the wait would need an explicit-sync renderer fence"))
                (setf nvidia-sync-workaround t))
               ((eq key :focus-on-activate)
                (unless (member value '(t nil))
                  (error ":focus-on-activate must be true or false, not ~S" value))
                (setf focus-on-activate (and value t)))
               ((eq key :attach-modal-dialogs)
                (unless (member value '(t nil))
                  (error ":attach-modal-dialogs must be true or false, not ~S" value))
                (setf attach-modal-dialogs (and value t)))
               (t (push key unknown))))
    (when unknown
      (error "unknown session option~P ~S; SET-SESSION takes :nvidia-sync-workaround, :focus-on-activate and :attach-modal-dialogs"
             (length unknown) (nreverse unknown)))
    (setf (compositor-nvidia-sync-workaround compositor) nvidia-sync-workaround
          (compositor-focus-on-activate compositor) focus-on-activate
          (compositor-attach-modal-dialogs compositor) attach-modal-dialogs)
    (list :nvidia-sync-workaround nvidia-sync-workaround
          :focus-on-activate focus-on-activate
          :attach-modal-dialogs attach-modal-dialogs)))

(defun set-threads (&rest options)
  "Ask for the threaded input/KMS path, or the single-threaded one; return the setting.

OPTIONS take :ENABLED with true to opt in or NIL to keep the single-threaded
path, and may also be a single boolean as a shorthand.  A VT session's default is
the threaded input and KMS path (D351); headless and nested sessions stay
single-threaded.  The setting is recorded on the compositor and a reload whose
file omits SET-THREADS returns to the session mode's default; the command line
--threads/--no-threads sets the same initial value and --no-threads is the
diagnostic fallback."
  (let ((compositor (config-compositor))
        (enabled nil))
    (cond
      ((and (= 1 (length options))
            (member (first options) '(t nil)))
       (setf enabled (first options)))
      (t
       (let ((plist (copy-list options)))
         (loop for cell on plist by #'cddr
               for key = (first cell)
               for value = (second cell)
               do (cond
                    ((null (cdr cell))
                     (error "set-threads: ~S needs a value" key))
                    ((eq key :enabled)
                     (setf enabled (and value t)))
                    (t
                     (error "unknown set-threads option ~S; SET-THREADS takes :enabled"
                            key)))))))
    (setf (compositor-threads-enabled-p compositor) enabled)
    ;; Outside a running file, a direct SET-THREADS on a live VT session should take
    ;; effect now; a load waits until the whole file has run and then syncs once.
    (unless *in-config-load*
      (when (fboundp 'rattoon::sync-session-input-threading-for)
        (funcall 'rattoon::sync-session-input-threading-for compositor)))
    (list :enabled enabled)))

;;; ---------------------------------------------------------------------------
;;; Keys
;;; ---------------------------------------------------------------------------

(defparameter +define-key-option-keys+
  '(:action :release :repeat :cooldown-ms :allow-when-locked :allow-when-inhibited
    :submap)
  "Options the table form of DEFINE-KEY accepts, besides :UNBIND on its own.")

(defun define-key-description (source spec)
  "The human-readable DESCRIPTION for a DEFINE-KEY with written SOURCE.

The action's head symbol names the binding, matching the plain body form; a table form
with only a release action is named after that action, and an expression with no symbol
head falls back to SPEC."
  (let* ((forms (if (keywordp (first source))
                    (let ((action (getf source :action))
                          (release (getf source :release)))
                      (cond (action (list action))
                            (release (list release))
                            (t nil)))
                    source))
         (action (first forms)))
    (or (cond
          ((and (consp action) (symbolp (first action)))
           (string-downcase (symbol-name (first action))))
          ((symbolp action) (string-downcase (symbol-name action)))
          (t nil))
        spec)))

(defun define-key-binding (spec &key action release repeat cooldown-ms
                                    allow-when-locked allow-when-inhibited
                                    submap-after submap-reset source)
  "Record a key binding for SPEC from the expanded DEFINE-KEY form.

ACTION and RELEASE are the press and release functions made by the macro; at least one
must be present.  REPEAT, COOLDOWN-MS, ALLOW-WHEN-LOCKED and ALLOW-WHEN-INHIBITED are
the table-form options, and SUBMAP-AFTER is the post-action submap transition, validated
here so a bad value fails the config load with a clear message.  A modifier-only or
wheel chord cannot carry a release action, and repeat is disabled for modifier-only,
wheel and submap-transition bindings (D344).  SOURCE is the written form, used only to
name the binding in a listing.  The recorded chord is remembered so the next load can
remove exactly what this one added."
  (let* ((compositor (config-compositor))
         (description (define-key-description source spec)))
    (multiple-value-bind (modifiers key membership modifier-only kind)
        (parse-key-spec spec)
      (unless (or action release)
        (error "DEFINE-KEY for ~S needs an action or a :RELEASE action" spec))
      (unless (or (null action) (functionp action))
        (error "DEFINE-KEY action for ~S must be a function, not ~S" spec action))
      (unless (or (null release) (functionp release))
        (error "DEFINE-KEY :RELEASE for ~S must be a function, not ~S" spec release))
      (when (and cooldown-ms
                 (not (and (integerp cooldown-ms) (not (minusp cooldown-ms)))))
        (error ":COOLDOWN-MS for ~S must be a non-negative integer, not ~S"
               spec cooldown-ms))
      (when (and release (member kind '(:wheel :modifier)))
        (error "DEFINE-KEY :RELEASE for ~S is only supported for keys and mouse buttons"
               spec))
      (let ((transition (when submap-after
                          (normalize-submap-name submap-after :allow-reset t))))
        (cf:add-keybinding compositor key action
                           :modifiers modifiers
                           :description description
                           :release release
                           :repeat (and repeat
                                        (not modifier-only)
                                        (not (eq kind :wheel))
                                        (null transition))
                           :cooldown-ms cooldown-ms
                           :allow-when-locked (and allow-when-locked t)
                           :allow-when-inhibited (and allow-when-inhibited t)
                           :submap membership
                           :submap-after transition
                           :modifier-only modifier-only
                           :submap-reset (and submap-reset t))
        (setf (compositor-config-bindings compositor)
              (cons (list key modifiers membership modifier-only)
                    (remove-if (lambda (entry)
                                 (config-binding-entry-p entry key modifiers membership
                                                         modifier-only))
                               (compositor-config-bindings compositor))))
        key))))

(defun define-key-unbind (spec)
  "Remove the binding for SPEC at config load time and return its key name.

An inherited binding (built-in or runtime) that this removes is remembered so the next
BEGIN-CONFIGURATION restores it; a binding the same file defined is not restored because
the reload removes the file's own bindings anyway.  The submap membership is part of
the chord, so unbinding submap[resize],Super+space leaves a default-context binding of
Super+space alone (D344).  Unbinding a chord that is not bound is a no-op, and a later
DEFINE-KEY in the same file can bind the chord again."
  (let ((compositor (config-compositor)))
    (multiple-value-bind (modifiers key membership modifier-only kind)
        (parse-key-spec spec)
      (declare (ignore kind))
      (let ((binding (cf.keybindings:binding-for
                      (cf:compositor-keybindings compositor) key modifiers
                      :submap membership :modifier-only modifier-only)))
        (when binding
          (unless (some (lambda (entry)
                          (config-binding-entry-p entry key modifiers membership
                                                  modifier-only))
                        (compositor-config-bindings compositor))
            (push binding (compositor-config-unbound-bindings compositor)))
          (cf:remove-keybinding compositor key :modifiers modifiers
                                :submap membership :modifier-only modifier-only))
        ;; Even a chord whose binding was already removed (for example by the
        ;; begin-of-load reset of the previous file's bindings) may have an armed
        ;; release or a held repeat from before this load.
        (cf:forget-key-release compositor key)
        (setf (compositor-config-bindings compositor)
              (remove-if (lambda (entry)
                           (config-binding-entry-p entry key modifiers membership
                                                   modifier-only))
                         (compositor-config-bindings compositor))))
      key)))

(defun submap (name)
  "Enter the named keybinding submap, or pop one level with :RESET or \"reset\".

Returns the name entered or :RESET.  A binding can call this directly:
(define-key \"Super+r\" (submap \"resize\")).  A default-context binding whose action
is literally (submap :reset) remains reachable from inside a submap as an emergency
exit, matching Umbriel (D344)."
  (let* ((compositor (config-compositor))
         (target (normalize-submap-name name :allow-reset t))
         (table (cf:compositor-keybindings compositor)))
    (if (eq target :reset)
        (cf.keybindings:reset-submap table)
        (cf.keybindings:enter-submap table target))
    target))

(defun submap-reset-form-p (form)
  "Whether FORM is the literal call (submap :reset) or (submap \"reset\")."
  (and (consp form)
       (symbolp (first form))
       (string-equal (symbol-name (first form)) "SUBMAP")
       (= (length form) 2)
       (let ((argument (second form)))
         (or (eq argument :reset)
             (and (stringp argument) (string-equal argument "reset"))))))

(defun define-key-reset-action-p (source)
  "Whether SOURCE, the written DEFINE-KEY body, has a literal submap-reset action.

A default-context chord with this action is marked as an emergency submap exit so it
still matches from inside any submap (D344).  The check is syntactic: a helper function
that calls SUBMAP later cannot be recognized as the exit by the matcher."
  (if (keywordp (first source))
      (submap-reset-form-p (getf source :action))
      (and (= (length source) 1)
           (submap-reset-form-p (first source)))))

(defun expand-define-key-table (spec options)
  "Expand the table form of DEFINE-KEY for SPEC with OPTIONS.

OPTIONS is a plist of options and Lisp action forms.  The action and release forms are
wrapped in lambdas here so they evaluate when the key is pressed or released, in the
package the file is loaded into; the flags and cooldown are evaluated at load time like
any other setter argument."
  (when (and (eq (first options) :unbind) (null (rest options)))
    (return-from expand-define-key-table `(define-key-unbind ,spec)))
  (when (member :unbind options)
    (error "DEFINE-KEY :UNBIND cannot be combined with other options"))
  (unless (config-proper-list-p options)
    (error "DEFINE-KEY options must be a proper list"))
  (unless (evenp (length options))
    (error "DEFINE-KEY options must be keyword-value pairs: ~S" options))
  (let ((seen '())
        (arguments nil))
    (loop for (option value) on options by #'cddr
          do (unless (keywordp option)
               (error "DEFINE-KEY option name must be a keyword, not ~S" option))
             (unless (member option +define-key-option-keys+)
               (error "unknown DEFINE-KEY option ~S" option))
             (when (member option seen)
               (error "DEFINE-KEY option ~S appears twice" option))
             (push option seen)
             (case option
               (:action
                (setf arguments
                      (append arguments
                              (list option (and value `(lambda () ,value))))))
               (:release
                (setf arguments
                      (append arguments
                              (list option (and value `(lambda () ,value))))))
               (:submap
                (setf arguments
                      (append arguments (list :submap-after value))))
               (t (setf arguments (append arguments (list option value))))))
    `(define-key-binding ,spec ,@arguments :source ',options
                         :submap-reset ,(if (define-key-reset-action-p options) t nil))))

(defmacro define-key (spec &rest body)
  "Bind the key SPEC to BODY, or configure it with a table-form plist.

    (define-key \"Super+Return\" (launch \"kitty\"))
    (define-key \"Super+q\" (close-window))
    (define-key \"Super+Space\" :unbind)
    (define-key \"Super+Space\"
      :action (overview-open)
      :release (overview-close)
      :repeat nil
      :cooldown-ms 150
      :allow-when-locked t
      :allow-when-inhibited t)

In the plain form BODY is Lisp evaluated at key-press time in the package the file is
loaded into.  A table form starts with a keyword and takes :action and :release forms
(each a single form; use PROGN for several), plus the boolean flags :repeat,
:allow-when-locked and :allow-when-inhibited and the non-negative integer :cooldown-ms.
:unbind on its own removes the binding for SPEC without intercepting the key.  A later
DEFINE-KEY for the same key replaces this one."
  (if (keywordp (first body))
      (expand-define-key-table spec body)
      `(define-key-binding ,spec :action (lambda () ,@body) :source ',body
                           :submap-reset ,(if (define-key-reset-action-p body) t nil))))
