;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The small pieces the configuration setters share.
;;;;
;;;; A configuration is Lisp loaded into the running image: each setter changes the
;;;; compositor directly, and nothing here describes a schema.  What is left is the
;;;; vocabulary several setters happen to use -- how a name becomes a string, how a
;;;; size string becomes two numbers, how a key specification becomes a modifier mask --
;;;; plus the condition a load reports when a form signals.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Conditions
;;; ---------------------------------------------------------------------------

(define-condition config-error (error)
  ((file :initarg :file :initform nil :reader config-error-file)
   (detail :initarg :detail :initform "invalid configuration"
           :reader config-error-detail))
  (:report (lambda (condition stream)
             (format stream "~A: ~A"
                     (or (config-error-file condition) "config")
                     (config-error-detail condition))))
  (:documentation
   "A configuration file that could not be loaded.

FILE is where it came from and DETAIL is the sentence the report prints.  A configuration
is Lisp, so the error is whatever the form that failed actually signalled, reported with
the file it was read from."))

;;; ---------------------------------------------------------------------------
;;; Names and values
;;; ---------------------------------------------------------------------------

(defun config-name-string (value &key downcase)
  "VALUE as a name string, optionally downcased.

Strings keep their spelling, symbols lose their case, and anything else is printed.  A
configuration may write a name as a string or as a symbol where the value is evaluated:
the two mean the same name."
  (let ((name (typecase value
                (string value)
                (symbol (symbol-name value))
                (t (princ-to-string value)))))
    (if downcase (string-downcase name) name)))

(defun config-group-name (value)
  "VALUE as a group name: a string keeps its spelling, a symbol is downcased."
  (if (stringp value) value (config-name-string value :downcase t)))

(defun config-keyword (value)
  "VALUE as a keyword: the spelling a keyword-valued option uses."
  (if (keywordp value)
      value
      (intern (string-upcase (config-name-string value)) :keyword)))

(defun config-proper-list-p (thing)
  "True when THING is a proper list."
  (and (listp thing)
       (loop for tail = thing then (cdr tail)
             while (consp tail)
             finally (return (null tail)))))

(defun plist-without-keys (plist keys)
  "PLIST without the pairs whose key is in KEYS, in order."
  (loop for (key value) on plist by #'cddr
        unless (member key keys)
          append (list key value)))

(defun plist-merged (base override)
  "BASE with OVERRIDE's keys replacing its own, in OVERRIDE's order first."
  (append override
          (loop for (key value) on base by #'cddr
                unless (member key (loop for (k v) on override by #'cddr collect k))
                  append (list key value))))

(defun parse-size-value (value)
  "VALUE as (WIDTH HEIGHT) from a string such as \"800x600\" or a two-element list, or NIL."
  (let ((size (cond
                ((stringp value)
                 (let* ((text (string-trim " " value))
                        (at (position #\x text)))
                   (and at
                        (list (parse-integer text :end at :junk-allowed t)
                              (parse-integer text :start (1+ at) :junk-allowed t)))))
                ((and (config-proper-list-p value) (= 2 (length value)))
                 (copy-list value)))))
    (and size
         (every (lambda (dimension) (and (integerp dimension) (plusp dimension))) size)
         size)))

(defun parse-scale-value (value)
  "VALUE as a positive scale, or NIL when it is not one.

A scale is device pixels per layout coordinate and may be fractional: 2, 3/2, 1.5
and \"1.5\" all mean something, and a float is turned into the simplest exact ratio
it names (1.5 is 3/2) so that one value has one representation in a session and in
the state the model compares.  Zero, a negative number and anything that is not a
number answer NIL, which the setter reports rather than storing."
  (let* ((raw (if (stringp value)
                  (ignore-errors (read-from-string (string-trim " " value)))
                  value))
         (scale (cond ((integerp raw) raw)
                      ((rationalp raw) raw)
                      ((floatp raw) (rationalize raw))
                      (t nil))))
    (and scale (plusp scale) scale)))

(defun parse-opacity-value (value)
  "VALUE as an opacity from 0 to 1, or NIL when it is not one.

An opacity is a real number in that range; anything else answers NIL so the setter
that asked can name the option it refused."
  (and (realp value) (<= 0 value 1) (float value 1d0)))

(defun parse-refresh-value (value)
  "VALUE as a positive refresh rate in hertz, or NIL when it is not one.

A refresh is written in hertz, as a number or a string holding one.  A float is turned
into the simplest exact ratio it names, as a scale is, so \"60\" and 60 mean the same
request whatever spelling the file uses."
  (let ((raw (cond
               ((numberp value) value)
               ((stringp value)
                (let ((text (string-trim " " value)))
                  (when (plusp (length text))
                    (multiple-value-bind (number consumed)
                        (ignore-errors (read-from-string text))
                      (when (and (or (rationalp number) (floatp number))
                                 (= consumed (length text)))
                        number)))))
               (t nil))))
    (let ((refresh (cond ((rationalp raw) raw)
                         ((floatp raw) (rationalize raw))
                         (t nil))))
      (and refresh (plusp refresh) refresh))))

(defun parse-title-bar-mode-value (value)
  "VALUE as a canonical title bar mode keyword, or NIL when it is not one.

Rattoon's own modes are :AUTO, :ALWAYS and :NEVER; Umbriel's title_bar.mode
names :ON, :FORCED and :OFF are accepted as aliases, and :NEGOTIATED names the
mode that draws a bar only when decoration negotiation selected server-side
decorations.  String spellings are accepted too."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((member name '("auto" "on") :test #'string=) :auto)
        ((member name '("always" "forced") :test #'string=) :always)
        ((member name '("never" "off") :test #'string=) :never)
        ((string= name "negotiated") :negotiated)
        (t nil)))))

(defun parse-corner-shape-value (value)
  "VALUE as :SMOOTH or :CIRCULAR, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "smooth") :smooth)
        ((string= name "circular") :circular)
        (t nil)))))

(defun parse-tab-overflow-value (value)
  "VALUE as :SHRINK or :SCROLL, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "shrink") :shrink)
        ((string= name "scroll") :scroll)
        (t nil)))))

(defun parse-tab-attach-value (value)
  "VALUE as :NONE, :JOINED or :FRAMED, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "none") :none)
        ((string= name "joined") :joined)
        ((string= name "framed") :framed)
        (t nil)))))

(defun parse-default-display-value (value)
  "VALUE as :NORMAL or :TABBED, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "normal") :normal)
        ((string= name "tabbed") :tabbed)
        (t nil)))))

(defun parse-new-tab-position-value (value)
  "VALUE as :END or :AFTER-ACTIVE, or NIL when it is not one.

Accepts the keywords and the lowercase or underscore string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "end") :end)
        ((string= name "after-active") :after-active)
        (t nil)))))

(defun parse-bar-position-value (value)
  "VALUE as :TOP, :BOTTOM, :LEFT or :RIGHT, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "top") :top)
        ((string= name "bottom") :bottom)
        ((string= name "left") :left)
        ((string= name "right") :right)
        (t nil)))))

(defun parse-title-align-value (value)
  "VALUE as :LEFT, :CENTER or :RIGHT, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "left") :left)
        ((string= name "center") :center)
        ((string= name "right") :right)
        (t nil)))))

(defun parse-button-position-value (value)
  "VALUE as :LEFT or :RIGHT, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "left") :left)
        ((string= name "right") :right)
        (t nil)))))

(defun parse-button-glyph-value (value)
  "VALUE as :ALWAYS, :HOVER or :NEVER, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "always") :always)
        ((string= name "hover") :hover)
        ((string= name "never") :never)
        (t nil)))))

(defun parse-title-bar-buttons-value (value)
  "VALUE as a list of button kinds, and true when it is a valid list.

A button list is ordered from the title outward: each entry is :MINIMIZE,
:MAXIMIZE or :CLOSE, as a keyword or a string.  The empty list, including NIL,
is valid and draws no buttons.  Duplicates and unknown kinds make the list
invalid, which the second value reports so the caller can name the option."
  (if (not (listp value))
      (values nil nil)
      (let ((kinds '())
            (valid t))
        (dolist (entry value)
          (let ((kind (and (or (symbolp entry) (stringp entry))
                           (let ((name (string-downcase
                                        (substitute #\- #\_
                                                    (config-name-string entry)))))
                             (cond
                               ((string= name "minimize") :minimize)
                               ((string= name "maximize") :maximize)
                               ((string= name "close") :close)
                               (t nil))))))
            (cond
              ((null kind) (setf valid nil))
              ((member kind kinds :test #'eq) (setf valid nil))
              (t (push kind kinds)))))
        (values (and valid (nreverse kinds)) valid))))

(defun parse-master-position-value (value)
  "VALUE as :LEFT, :CENTER or :RIGHT, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "left") :left)
        ((string= name "center") :center)
        ((string= name "right") :right)
        (t nil)))))

(defun parse-scrolling-center-value (value)
  "VALUE as :NEVER, :ALWAYS or :ON-OVERFLOW, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "never") :never)
        ((string= name "always") :always)
        ((string= name "on-overflow") :on-overflow)
        (t nil)))))

(defun parse-client-maximize-value (value)
  "VALUE as :COLUMN or :EDGES, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped
configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "column") :column)
        ((string= name "edges") :edges)
        (t nil)))))

(defun parse-new-exits-fullscreen-value (value)
  "VALUE as the list of window kinds :TILED, :FLOATING or :ALL.

NIL and an empty list disable the behaviour.  A single kind or a list of kinds is
accepted, each as a keyword or a lowercase string; :PINNED is refused because rattoon
has no pinned windows, and any other kind is refused by name."
  (labels ((kind (item)
             (let ((name (and (or (keywordp item) (stringp item))
                              (string-downcase
                               (substitute #\- #\_ (config-name-string item))))))
               (cond
                 ((and name (string= name "tiled")) :tiled)
                 ((and name (string= name "floating")) :floating)
                 ((and name (string= name "all")) :all)
                 ((and name (string= name "pinned"))
                  (error ":new-exits-fullscreen cannot select :pinned: rattoon has no pinned windows"))
                 (t (error ":new-exits-fullscreen accepts :tiled, :floating or :all, not ~S"
                           item))))))
    (let ((items (cond ((null value) nil)
                       ((or (keywordp value) (stringp value)) (list value))
                       ((config-proper-list-p value) value)
                       (t (error ":new-exits-fullscreen accepts a kind or a list of kinds, not ~S"
                                 value)))))
      (remove-duplicates (mapcar #'kind items)))))

(defun parse-layout-struts-value (value)
  "VALUE as a canonical struts plist (:LEFT :RIGHT :TOP :BOTTOM).

Each edge is a signed integer in logical pixels: positive reserves space inside the
layer-shell exclusive zones, negative lets tiled windows extend beneath panels or
beyond the output edge.  A missing edge is zero and an unknown edge is refused by name."
  (unless (or (null value) (config-proper-list-p value))
    (error ":struts must be a plist of :left, :right, :top and :bottom, not ~S" value))
  (let ((left 0) (right 0) (top 0) (bottom 0))
    (loop for (key edge) on value by #'cddr
          do (unless (integerp edge)
               (error ":struts ~S must be an integer, not ~S" key edge))
             (case key
               (:left (setf left edge))
               (:right (setf right edge))
               (:top (setf top edge))
               (:bottom (setf bottom edge))
               (otherwise
                (error ":struts accepts :left, :right, :top and :bottom, not ~S" key))))
    (list :left left :right right :top top :bottom bottom)))

(defun output-mode-keyword (value)
  "VALUE as an output mode keyword, or NIL when it is not one.

Accepts `:highest-refresh` and `:highest-resolution`, and the underscore spelling
\"highest_refresh\" / \"highest_resolution\" a TOML-shaped configuration might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "highest-refresh") :highest-refresh)
        ((string= name "highest-resolution") :highest-resolution)
        (t nil)))))

(defun parse-output-mode-value (value)
  "VALUE as an output mode spec, or NIL when it is not one.

A spec is a plist: `(:kind :size :width W :height H [:refresh R])` for a size, or
`(:kind :highest-refresh)` / `(:kind :highest-resolution)` for a mode keyword.  VALUE
may be `\"WIDTHxHEIGHT\"`, `\"WIDTHxHEIGHT@REFRESH\"`, a two-element list
`(WIDTH HEIGHT)`, or one of the mode keywords; a refresh must be a positive number of
hertz."
  (let ((keyword (output-mode-keyword value)))
    (cond
      (keyword
       (if (eq keyword :highest-refresh)
           (list :kind :highest-refresh)
           (list :kind :highest-resolution)))
      ((stringp value)
       (let* ((text (string-trim " " value))
              (at (position #\@ text)))
         (if at
             (let ((size (parse-size-value (subseq text 0 at)))
                   (refresh (parse-refresh-value (subseq text (1+ at)))))
               (when (and size refresh)
                 (list :kind :size
                       :width (first size) :height (second size)
                       :refresh refresh)))
             (let ((size (parse-size-value text)))
               (when size
                 (list :kind :size
                       :width (first size) :height (second size)))))))
      (t
       (let ((size (parse-size-value value)))
         (when size
           (list :kind :size
                 :width (first size) :height (second size))))))))

(defun parse-vrr-policy-value (value)
  "VALUE as a VRR policy keyword, or NIL when it is not one.

Accepts `:disabled', `:always', `:fullscreen' and `:fullscreen-any', plus the string
spelling a TOML-shaped configuration might use ("disabled", "always", "fullscreen",
"fullscreen_any")."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "disabled") :disabled)
        ((string= name "always") :always)
        ((string= name "fullscreen") :fullscreen)
        ((string= name "fullscreen-any") :fullscreen-any)
        (t nil)))))

(defun parse-scroll-step-value (value)
  "VALUE as a scrolling strip step in logical pixels, or NIL when it is not one.

A scroll step is a real number from 1 to 1000; anything else answers NIL so the layout
constructor can name :scroll-step in its refusal."
  (and (realp value) (<= 1 value 1000) (round value)))

(defun parse-workspace-axis-value (value)
  "VALUE as :VERTICAL or :HORIZONTAL, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped configuration
might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "vertical") :vertical)
        ((string= name "horizontal") :horizontal)
        (t nil)))))

(defun parse-cross-output-switch-value (value)
  "VALUE as :FOCUS or :PULL, or NIL when it is not one.

Accepts the keywords and the lowercase string spellings a TOML-shaped configuration
might use."
  (when (or (symbolp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond
        ((string= name "focus") :focus)
        ((string= name "pull") :pull)
        (t nil)))))

(defun normalize-tab-options (options)
  "OPTIONS as a canonical tab-options plist, refusing unknown keys and values.

Used by SET-TABS and by a workspace declaration's :TABS plist so the two accept and
validate the same five keys.  Every key present in OPTIONS is checked and returned in
the order written; an unknown key or value is refused by name."
  (let ((unknown '())
        (result '()))
    (flet ((add (key value)
             (setf result (append result (list key value)))))
      (loop for (key value) on options by #'cddr
            do (case key
                 (:default-display
                  (add key (or (parse-default-display-value value)
                               (error ":default-display must be :normal or :tabbed, not ~S"
                                      value))))
                 (:new-tab-position
                  (add key (or (parse-new-tab-position-value value)
                               (error ":new-tab-position must be :end or :after-active, not ~S"
                                      value))))
                 (:wrap-focus (add key (and value t)))
                 (:scroll-switches-tabs (add key (and value t)))
                 (:middle-click-closes (add key (and value t)))
                 (otherwise (push key unknown)))))
    (when unknown
      (error "unknown tab option~P ~S; SET-TABS takes :default-display, :new-tab-position, :wrap-focus, :scroll-switches-tabs and :middle-click-closes"
             (length unknown) (nreverse unknown)))
    result))

(defun config-layout-spec (type options)
  "The layout spec TYPE and OPTIONS describe, or NIL when neither is given.

TYPE is a layout name, or a list whose first element is the name and whose rest is the
options; OPTIONS are the extra keys written beside it and win over the list's own.  A
spec is a plist with :TYPE, the form LAYOUT-FROM-SPEC reads."
  (let* ((list-options (cond
                         ((null type) nil)
                         ((consp type) (rest type))
                         (t nil)))
         (name (cond
                 ((null type) nil)
                 ((consp type) (first type))
                 (t type)))
         (options (plist-merged list-options options)))
    (cond
      ((and (null name) options)
       (error "layout options need a layout name: pass :layout :master, or a type first"))
      ((null name) nil)
      (t (list* :type (config-keyword name) options)))))

(defun config-compositor ()
  "The compositor a configuration setter changes, or an error outside a load."
  (or *compositor*
      (error "a configuration setter was called outside a session")))

;;; ---------------------------------------------------------------------------
;;; Keys
;;; ---------------------------------------------------------------------------

(defparameter *modifier-names*
  `(("ALT" . ,input:+modifier-mod1+)
    ("META" . ,input:+modifier-mod1+)
    ("MOD1" . ,input:+modifier-mod1+)
    ("SUPER" . ,input:+modifier-mod4+)
    ("LOGO" . ,input:+modifier-mod4+)
    ("MOD4" . ,input:+modifier-mod4+)
    ("CTRL" . ,input:+modifier-control+)
    ("CONTROL" . ,input:+modifier-control+)
    ("SHIFT" . ,input:+modifier-shift+))
  "Modifier names a key specification may use, and the mask each sets.

Matching in the compositor is exact on the modifier mask, so the order names appear in
does not matter; the last name in a key specification is the key itself.")

(defun parse-key-spec (spec)
  "Parse SPEC, a key specification such as \"Super+Shift+1\".

Returns two values, the modifier mask and the key name.  Signals an error for a name
that is not a string, an unknown modifier, a repeated modifier or an empty key."
  (unless (and (stringp spec) (plusp (length spec)))
    (error "a key binding needs a non-empty string such as \"Super+Return\""))
  (let* ((parts (uiop:split-string spec :separator "+"))
         (key (string-trim " " (first (last parts))))
         (modifiers (butlast parts))
         (mask 0)
         (seen '()))
    (when (zerop (length key))
      (error "the key in ~S is empty" spec))
    (dolist (name modifiers)
      (let* ((name (string-upcase (string-trim " " name)))
             (entry (assoc name *modifier-names* :test #'string=)))
        (unless entry
          (error "unknown modifier ~S in ~S" name spec))
        (when (member name seen :test #'string=)
          (error "the modifier ~S appears twice in ~S" name spec))
        (push name seen)
        (setf mask (logior mask (cdr entry)))))
    (values mask key)))
