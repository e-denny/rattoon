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

;;; ---------------------------------------------------------------------------
;;; Small regular expressions for rule matchers
;;;
;;; A configuration is Lisp and this project builds offline, so the rule engine
;;; carries its own small regex reader rather than adding a dependency.  It
;;; covers the syntax window-rule patterns actually use -- literals, `.`, `^`,
;;; `$`, character classes with ranges and negation, `*`, `+`, `?`, grouping
;;; and alternation -- and rejects malformed patterns when the rule is added.
;;; ---------------------------------------------------------------------------

(defstruct (regex-parser (:constructor make-regex-parser (pattern case-insensitive)))
  (pattern "" :type string :read-only t)
  (case-insensitive nil :read-only t)
  (position 0 :type fixnum))

(defun regex-parser-peek (parser)
  "The next character of PARSER's pattern, or NIL at the end."
  (let ((position (regex-parser-position parser)))
    (and (< position (length (regex-parser-pattern parser)))
         (char (regex-parser-pattern parser) position))))

(defun regex-parser-next (parser)
  "Consume and return the next character of PARSER's pattern."
  (let ((character (regex-parser-peek parser)))
    (when character
      (incf (regex-parser-position parser)))
    character))

(defun regex-parser-error (parser message)
  "Signal a configuration error naming MESSAGE and PARSER's pattern."
  (error "invalid regular expression ~S at position ~D: ~A"
         (regex-parser-pattern parser) (regex-parser-position parser) message))

(defun regex-literal-character (parser character)
  "CHARACTER normalized for matching according to PARSER's case setting."
  (if (regex-parser-case-insensitive parser)
      (char-downcase character)
      character))

(defun regex-parse-class-character (parser)
  "Read one character inside a character class."
  (let ((character (regex-parser-next parser)))
    (unless character
      (regex-parser-error parser "unterminated character class"))
    (when (eql character #\\)
      (setf character (regex-parser-next parser))
      (unless character
        (regex-parser-error parser "escape at end of pattern")))
    (regex-literal-character parser character)))

(defun regex-parse-class (parser)
  "Parse a `[...]` character class into a class node."
  (let ((negated nil)
        (ranges '()))
    (when (eql (regex-parser-peek parser) #\^)
      (regex-parser-next parser)
      (setf negated t))
    (loop
      (let ((character (regex-parser-peek parser)))
        (cond
          ((null character)
           (regex-parser-error parser "unterminated character class"))
          ((eql character #\])
           (regex-parser-next parser)
           (return))
          (t
           (let ((start (regex-parse-class-character parser)))
             (if (and (eql (regex-parser-peek parser) #\-)
                      (let ((after (subseq (regex-parser-pattern parser)
                                           (1+ (regex-parser-position parser)))))
                        (and (plusp (length after))
                             (not (eql (char after 0) #\])))))
                 (progn
                   (regex-parser-next parser)
                   (let ((end (regex-parse-class-character parser)))
                     (when (char> start end)
                       (regex-parser-error parser
                                           "character class range is reversed"))
                     (push (cons start end) ranges)))
                 (push (cons start start) ranges)))))))
    (list :class negated (nreverse ranges))))

(defun regex-parse-atom (parser)
  "Parse one atom of a pattern."
  (let ((character (regex-parser-next parser)))
    (unless character
      (regex-parser-error parser "unexpected end of pattern"))
    (case character
      (#\( (let ((inner (regex-parse-alternation parser)))
              (unless (eql (regex-parser-next parser) #\))
                (regex-parser-error parser "unclosed group"))
              inner))
      (#\[ (regex-parse-class parser))
      (#\. (list :any))
      (#\^ (list :anchor-start))
      (#\$ (list :anchor-end))
      (#\\(let ((escaped (regex-parser-next parser)))
              (unless escaped
                (regex-parser-error parser "escape at end of pattern"))
              (list :literal (regex-literal-character parser escaped))))
      ((#\* #\+ #\?)
       (regex-parser-error parser "nothing to repeat"))
      (t (list :literal (regex-literal-character parser character))))))

(defun regex-parse-term (parser)
  "Parse an atom with an optional quantifier."
  (let ((atom (regex-parse-atom parser)))
    (case (regex-parser-peek parser)
      (#\* (regex-parser-next parser) (list :repeat atom 0 nil))
      (#\+ (regex-parser-next parser) (list :repeat atom 1 nil))
      (#\? (regex-parser-next parser) (list :repeat atom 0 1))
      (t atom))))

(defun regex-parse-sequence (parser)
  "Parse a sequence of terms up to a closing parenthesis, bar or the end."
  (let ((nodes '()))
    (loop for character = (regex-parser-peek parser)
          while (and character (not (member character '(#\) #\|))))
          do (push (regex-parse-term parser) nodes))
    (list :seq (nreverse nodes))))

(defun regex-parse-alternation (parser)
  "Parse alternation (`a|b|c`) into a node."
  (let ((branches (list (regex-parse-sequence parser))))
    (loop while (eql (regex-parser-peek parser) #\|)
          do (regex-parser-next parser)
             (push (regex-parse-sequence parser) branches))
    (if (null (rest branches))
        (first branches)
        (list :alt (nreverse branches)))))

(defun regex-compile-pattern (pattern case-insensitive)
  "Compile PATTERN into the rule engine's node tree."
  (unless (stringp pattern)
    (error "a regular expression must be a string, not ~S" pattern))
  (let* ((parser (make-regex-parser pattern case-insensitive))
         (node (regex-parse-alternation parser)))
    (when (regex-parser-peek parser)
      (regex-parser-error parser "unexpected character"))
    node))

(defvar *regex-program-cache* (make-hash-table :test #'equal)
  "Compiled regular expressions keyed by (PATTERN . CASE-INSENSITIVE).")

(defun regex-program (pattern &key case-insensitive)
  "The cached compiled PROGRAM for PATTERN."
  (let ((key (cons pattern (and case-insensitive t))))
    (or (gethash key *regex-program-cache*)
        (setf (gethash key *regex-program-cache*)
              (list :program (regex-compile-pattern pattern case-insensitive)
                    case-insensitive)))))

(defun regex-node-step (node text positions case-insensitive)
  "The positions reachable by matching NODE from every position in POSITIONS."
  (remove-duplicates
   (loop for position in positions
         nconc (regex-node-ends node text position case-insensitive))))

(defun regex-node-ends (node text position case-insensitive)
  "Every position NODE can end at when it starts at POSITION in TEXT."
  (flet ((match-one (predicate)
           (and (< position (length text))
                (funcall predicate (aref text position))
                (list (1+ position)))))
    (case (first node)
      (:literal
       (let ((wanted (second node)))
         (match-one (lambda (actual)
                      (char= wanted (if case-insensitive
                                        (char-downcase actual)
                                        actual))))))
      (:any (match-one (lambda (character) (declare (ignore character)) t)))
      (:class
       (let ((negated (second node))
             (ranges (third node)))
         (match-one
          (lambda (actual)
            (let* ((character (if case-insensitive (char-downcase actual) actual))
                   (inside (some (lambda (range)
                                   (and (char<= (car range) character)
                                        (char<= character (cdr range))))
                                 ranges)))
              (if negated (not inside) inside))))))
      (:anchor-start (and (zerop position) (list position)))
      (:anchor-end (and (= position (length text)) (list position)))
      (:seq
       (let ((positions (list position)))
         (dolist (child (second node) positions)
           (setf positions (regex-node-step child text positions case-insensitive))
           (unless positions (return-from regex-node-ends nil)))))
      (:alt
       (remove-duplicates
        (loop for branch in (second node)
              nconc (regex-node-ends branch text position case-insensitive))))
      (:repeat
       (let* ((child (second node))
              (minimum (third node))
              (maximum (fourth node))
              (current (list position)))
         (dotimes (index minimum)
           (declare (ignore index))
           (setf current (regex-node-step child text current case-insensitive))
           (unless current (return-from regex-node-ends nil)))
         (if (null maximum)
             (let ((all (copy-list current))
                   (frontier current))
               (loop while frontier
                     for next = (regex-node-step child text frontier case-insensitive)
                     do (setf next (set-difference next all))
                        (when next
                          (setf all (append all next)
                                frontier next))
                        (unless next (return)))
               all)
             (let ((all (copy-list current)))
               (loop for count from minimum below maximum
                     do (setf current (regex-node-step child text current case-insensitive))
                        (unless current (return))
                        (setf all (append all current)))
               all)))))))

(defun regex-matches-p (pattern text &key case-insensitive)
  "True when TEXT contains a match for regex PATTERN.

PATTERN is a string; the match may start anywhere unless the pattern anchors it."
  (when (stringp text)
    (let* ((program (regex-program pattern :case-insensitive case-insensitive))
           (node (second program))
           (flag (third program))
           (subject (if flag (map 'string #'char-downcase text) text)))
      (loop for start from 0 to (length subject)
            when (regex-node-ends node subject start flag)
              do (return-from regex-matches-p t))
      nil)))

(defun regex-full-matches-p (pattern text &key case-insensitive)
  "True when the whole of TEXT matches regex PATTERN, not merely a part.

The security-context selectors use whole-value matching, as Umbriel's do, so a
pattern such as \"org.flatpak\" does not also match \"org.flatpak.extra\".  PATTERN
is compiled and matched by the same small engine REGEX-MATCHES-P uses."
  (when (stringp text)
    (let* ((program (regex-program pattern :case-insensitive case-insensitive))
           (node (second program))
           (flag (third program))
           (subject (if flag (map 'string #'char-downcase text) text)))
      (member (length subject) (regex-node-ends node subject 0 flag) :test #'=))))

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
accepted, each as a keyword or a lowercase string; :PINNED is refused because the
pinned arrival policy is not implemented, and any other kind is refused by name."
  (labels ((kind (item)
             (let ((name (and (or (keywordp item) (stringp item))
                              (string-downcase
                               (substitute #\- #\_ (config-name-string item))))))
               (cond
                 ((and name (string= name "tiled")) :tiled)
                 ((and name (string= name "floating")) :floating)
                 ((and name (string= name "all")) :all)
                 ((and name (string= name "pinned"))
                  (error ":new-exits-fullscreen cannot select :pinned: the pinned arrival policy is not implemented"))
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

;;; ---------------------------------------------------------------------------
;;; Window-rule vocabulary
;;; ---------------------------------------------------------------------------

(defparameter +window-rule-match-keys+
  '(:app-id :title :xdg-tag :content-type :is-dialog :at-startup :output
    :workspace :layout :is-focused :is-floating :is-fullscreen :is-maximized
    :is-maximized-to-edges :is-pinned :is-scratchpad :is-alone :is-only-window
    :is-cast-target)
  "The selectors a window rule's :MATCH plist accepts.")

(defparameter +window-rule-placement-keys+
  '(:output :workspace :float :size :size-fraction :position :layout
    :reapply :opacity :decoration :fullscreen :maximize :maximize-to-edges :focused
    :pinned :attach-to-parent :scrolling-extent :scrolling-extent-px
    :scrolling-column :scrolling-column-order :column-display
    :blur :blur-popups :blur-client-requests :blur-ignore-alpha :blur-optimized
    :dim-behind :block-capture :allow-shortcuts-inhibit :confine-pointer
    :focus-on-activate :tearing :vrr :windowed-fullscreen :touchpad-scroll-factor
    :background-render
    :backdrop-effect :border-effect :window-effect :border-effect-unfocused)
  "The placement, live and appearance keys a window rule accepts outside :MATCH.")

(defun regex-form-p (value)
  "True when VALUE is the rule engine's `(:regex PATTERN ...)` form."
  (and (config-proper-list-p value) (eq (first value) :regex)))

(defun normalize-regex-form (value key)
  "Validate and canonicalize the regex form VALUE for selector KEY."
  (unless (and (consp value) (stringp (second value)))
    (error "~S :regex needs a pattern string, not ~S" key value))
  (let ((pattern (second value))
        (options (cddr value))
        (case-insensitive nil))
    (unless (config-proper-list-p options)
      (error "~S :regex options must be a plist, not ~S" key options))
    (loop for (option option-value) on options by #'cddr
          do (case option
               (:case-insensitive (setf case-insensitive (and option-value t)))
               (otherwise
                (error "~S :regex does not accept option ~S; only :case-insensitive is supported"
                       key option))))
    (regex-program pattern :case-insensitive case-insensitive)
    (list :regex pattern :case-insensitive case-insensitive)))

(defun normalize-rule-matcher-value (value key)
  "Validate VALUE as a string matcher for selector KEY and return it canonicalized.

A string is an exact matcher, `(:regex PATTERN [:case-insensitive BOOL])` is a
regular expression, and a proper list is an array of either, any of which matches."
  (cond
    ((stringp value) value)
    ((regex-form-p value) (normalize-regex-form value key))
    ((config-proper-list-p value)
     (mapcar (lambda (entry)
               (cond ((stringp entry) entry)
                     ((regex-form-p entry) (normalize-regex-form entry key))
                     (t (error "~S entries must be strings or :regex forms, not ~S"
                               key entry))))
             value))
    (t (error "~S must be a string, a :regex form or a list of them, not ~S"
              key value))))

(defun normalize-rule-keyword-list (value key allowed)
  "Validate VALUE as one keyword or a list of keywords from ALLOWED.

ALLOWED NIL accepts any keyword, which is what a selector for a layout name
registered by the configuration needs."
  (labels ((one (entry)
             (unless (or (keywordp entry) (stringp entry) (symbolp entry))
               (error "~S must be a keyword or layout name, not ~S" key entry))
             (let ((keyword (config-keyword entry)))
               (if (or (null allowed) (member keyword allowed))
                   keyword
                   (error "~S must be one of ~{~S~^, ~}, not ~S"
                          key allowed entry)))))
    (cond
      ((null value) nil)
      ((or (keywordp value) (stringp value) (symbolp value)) (one value))
      ((config-proper-list-p value) (mapcar #'one value))
      (t (error "~S must be a keyword or list of keywords, not ~S" key value)))))

(defun parse-content-type-value (value)
  "VALUE as :NONE, :PHOTO, :VIDEO or :GAME, or NIL when it is not one."
  (when (or (keywordp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond ((string= name "none") :none)
            ((string= name "photo") :photo)
            ((string= name "video") :video)
            ((string= name "game") :game)
            (t nil)))))

(defun parse-anchor-value (value)
  "VALUE as an anchor keyword for a rule's :POSITION plist, or NIL."
  (when (or (keywordp value) (stringp value))
    (let ((name (string-downcase (substitute #\- #\_ (config-name-string value)))))
      (cond ((string= name "center") :center)
            ((string= name "top-left") :top-left)
            ((string= name "top-right") :top-right)
            ((string= name "bottom-left") :bottom-left)
            ((string= name "bottom-right") :bottom-right)
            ((string= name "top") :top)
            ((string= name "bottom") :bottom)
            ((string= name "left") :left)
            ((string= name "right") :right)
            (t nil)))))

(defun normalize-rule-position-value (value)
  "Validate VALUE as a rule :POSITION plist and return it canonicalized.

The keys are :ANCHOR (one of the nine named anchors), :X and :Y (integer
offsets in logical pixels); omitted values default to :CENTER, 0 and 0."
  (unless (and (config-proper-list-p value) (evenp (length value)))
    (error ":position must be a plist (:anchor :center :x 0 :y 0), not ~S" value))
  (let ((anchor :center) (x 0) (y 0))
    (loop for (key option) on value by #'cddr
          do (case key
               (:anchor
                (setf anchor (or (parse-anchor-value option)
                                 (error ":position :anchor must be one of :center, :top-left, :top-right, :bottom-left, :bottom-right, :top, :bottom, :left or :right, not ~S"
                                                  option))))
               (:x (unless (integerp option)
                     (error ":position :x must be an integer, not ~S" option))
                   (setf x option))
               (:y (unless (integerp option)
                     (error ":position :y must be an integer, not ~S" option))
                   (setf y option))
               (otherwise
                (error ":position accepts :anchor, :x and :y, not ~S" key))))
    (list :anchor anchor :x x :y y)))

(defun normalize-rule-fraction-pair (value key)
  "Validate a fractional width/height spec for KEY and return a plist.

VALUE is a two-element list or a plist with :WIDTH and :HEIGHT; each given
fraction must be greater than zero and no more than one."
  (let ((width nil) (height nil))
    (cond
      ((and (config-proper-list-p value) (= 2 (length value)))
       (setf width (first value) height (second value)))
      ((and (config-proper-list-p value) (evenp (length value)))
       (loop for (key option) on value by #'cddr
             do (case key
                  (:width (setf width option))
                  (:height (setf height option))
                  (otherwise
                   (error "~S accepts :width and :height, not ~S" key key)))))
      (t (error "~S must be a pair (WIDTH HEIGHT) or a plist (:width W :height H), not ~S"
                key value)))
    (unless (or width height)
      (error "~S needs a width or a height fraction" key))
    (dolist (pair (list (cons :width width) (cons :height height)))
      (let ((name (car pair)) (fraction (cdr pair)))
        (when (and fraction (not (and (realp fraction) (< 0 fraction) (<= fraction 1))))
          (error "~S ~S must be a fraction between 0 and 1, not ~S"
                 key name fraction))))
    (list :width width :height height)))

(defun normalize-window-rule-match (value)
  "Validate VALUE as a rule :MATCH plist and return it canonicalized."
  (unless (and (config-proper-list-p value) (evenp (length value)))
    (error ":match must be a plist of selectors, not ~S" value))
  (let ((result '()))
    (loop for (key selector) on value by #'cddr
          do (cond
               ((eq key :region)
                (error ":region was removed from window rules; use :workspace with a workspace name or positive number instead"))
               ((not (member key +window-rule-match-keys+))
                (error "unknown window-rule selector ~S; :match accepts ~{~S~^, ~}"
                       key +window-rule-match-keys+))
               ((member key '(:app-id :title :xdg-tag :output))
                (setf result (append result (list key (normalize-rule-matcher-value selector key)))))
               ((eq key :content-type)
                (let ((types (cond ((or (keywordp selector) (stringp selector))
                                    (list selector))
                                   ((config-proper-list-p selector) selector)
                                   (t (error ":content-type must be :none, :photo, :video or :game, or a list, not ~S"
                                             selector)))))
                  (setf result
                        (append result
                                (list key
                                      (mapcar (lambda (entry)
                                                (or (parse-content-type-value entry)
                                                    (error ":content-type must be :none, :photo, :video or :game, not ~S"
                                                           entry)))
                                              types))))))
               ((member key '(:is-dialog :at-startup :is-focused :is-floating
                              :is-fullscreen :is-maximized :is-maximized-to-edges
                              :is-pinned :is-scratchpad :is-alone :is-only-window
                              :is-cast-target))
                (setf result (append result (list key (and selector t)))))
               ((eq key :workspace)
                (let ((entries (if (config-proper-list-p selector) selector (list selector))))
                  (setf result
                        (append result
                                (list key
                                      (mapcar (lambda (entry)
                                                (cond ((stringp entry) entry)
                                                      ((symbolp entry) (config-group-name entry))
                                                      ((and (integerp entry) (plusp entry)) entry)
                                                      (t (error ":workspace selector must be a name or a positive position, not ~S"
                                                                entry))))
                                              entries))))))
               ((eq key :layout)
                (setf result
                      (append result
                              (list key
                                    (normalize-rule-keyword-list selector key nil)))))
               (t (error "~S is not a selector :match understands" key))))
    result))

(defun normalize-rule-effect-value (value key)
  "Canonicalize VALUE for window-rule effect KEY and return it.

NIL, :OFF, \"off\", :NONE and \"none\" select no effect and normalise to NIL.  Any
other symbol or string must name a registered effect in the renderer's registry and
is normalised to that keyword, so a typo is refused when the rule is added rather
than silently drawing nothing.  An unknown name names KEY and the registered effects
in its refusal."
  (cond
    ((or (null value)
         (eq value :off) (and (stringp value) (string-equal value "off"))
         (eq value :none) (and (stringp value) (string-equal value "none")))
     nil)
    ((or (symbolp value) (stringp value))
     (let ((effect (render:find-effect value)))
       (unless effect
         (error "~S names effect ~S, which is not registered; DEFINE-EFFECT registers one, and the shipped effects are ~{~S~^, ~}"
                key value (render:effect-names)))
       (render:effect-name effect)))
    (t
     (error "~S must name a registered effect, :off or NIL, not ~S" key value))))

(defun normalize-window-rule-options (options)
  "Validate and canonicalize the OPTIONS plist of ADD-WINDOW-RULE.

Returns the option plist with parsed sizes, positions, selector plists and
booleans; the caller splits layout options away first."
  (let ((rule (copy-list options))
        (seen-match nil)
        (top-app-id nil) (top-title nil))
    (loop for (key value) on options by #'cddr
          do (case key
               (:region
                (error ":region was removed from window rules; use :workspace with a workspace name or positive number instead"))
               ((:reapply :float :fullscreen :maximize :maximize-to-edges :focused
                 :pinned :attach-to-parent :blur :blur-popups :blur-client-requests
                 :blur-optimized :block-capture :allow-shortcuts-inhibit
                 :confine-pointer :focus-on-activate :tearing :windowed-fullscreen
                 :background-render :border-effect-unfocused)
                (setf (getf rule key) (and value t)))
               (:blur-ignore-alpha
                (unless (and (realp value) (<= 0 value 1))
                  (error ":blur-ignore-alpha must be a number from 0 to 1, not ~S"
                         value))
                (setf (getf rule :blur-ignore-alpha) (float value 1d0)))
               (:touchpad-scroll-factor
                (unless (and (realp value) (<= 0.1 value 10))
                  (error ":touchpad-scroll-factor must be a number from 0.1 to 10, not ~S"
                         value))
                (setf (getf rule :touchpad-scroll-factor) (float value 1d0)))
               (:vrr
                (let ((parsed (parse-vrr-policy-value value)))
                  (unless (member parsed '(:disabled :always :fullscreen))
                    (error ":vrr must be :disabled, :always or :fullscreen, not ~S"
                           value))
                  (setf (getf rule :vrr) parsed)))
               ((:backdrop-effect :border-effect :window-effect)
                (setf (getf rule key) (normalize-rule-effect-value value key)))
               (:hdr
                (error ":hdr is not supported yet: rattoon has no HDR output policy (HDR/colour is a Phase 9 subsystem)"))
               (:dim-behind
                (unless (and (realp value) (<= 0 value 1))
                  (error ":dim-behind must be a number from 0 to 1, not ~S" value))
                (setf (getf rule :dim-behind) (float value 1d0)))
               ((:app-id :title)
                (let ((normalized (normalize-rule-matcher-value value key)))
                  (setf (getf rule key) normalized)
                  (if (eq key :app-id) (setf top-app-id normalized) (setf top-title normalized))))
               (:match
                (setf (getf rule :match) (normalize-window-rule-match value)
                      seen-match t))
               (:size
                (setf (getf rule :size) (or (parse-size-value value)
                                             (error ":size must be WIDTHxHEIGHT or (WIDTH HEIGHT) positive integers, not ~S"
                                                    value))))
               (:size-fraction
                (setf (getf rule :size-fraction) (normalize-rule-fraction-pair value :size-fraction)))
               (:position
                (setf (getf rule :position) (normalize-rule-position-value value)))
               (:scrolling-extent
                (unless (and (realp value) (<= 0.1 value 4))
                  (error ":scrolling-extent must be between 0.1 and 4, not ~S" value))
                (setf (getf rule :scrolling-extent) value))
               (:scrolling-extent-px
                (unless (and (integerp value) (plusp value))
                  (error ":scrolling-extent-px must be a positive integer, not ~S" value))
                (setf (getf rule :scrolling-extent-px) value))
               (:scrolling-column
                (let ((name (and (or (stringp value) (symbolp value))
                                 (config-group-name value))))
                  (unless (and name (plusp (length name)))
                    (error ":scrolling-column must be a non-empty name, not ~S" value))
                  (setf (getf rule :scrolling-column) name)))
               (:scrolling-column-order
                (unless (integerp value)
                  (error ":scrolling-column-order must be an integer, not ~S" value))
                (setf (getf rule :scrolling-column-order) value))
               (:column-display
                (setf (getf rule :column-display)
                      (or (parse-default-display-value value)
                          (error ":column-display must be :normal or :tabbed, not ~S" value))))
               (:opacity
                (unless (and (realp value) (<= 0 value 1))
                  (error ":opacity must be between 0 and 1, not ~S" value)))
               (otherwise nil)))
    (when (and (option-present-p rule :scrolling-column-order)
               (not (option-present-p rule :scrolling-column)))
      (error ":scrolling-column-order needs :scrolling-column"))
    (when (and seen-match
               (or (and top-app-id (option-present-p (getf rule :match) :app-id))
                   (and top-title (option-present-p (getf rule :match) :title))))
      (error ":app-id/:title cannot be given both at the top level and inside :match"))
    rule))

(defun option-present-p (plist key)
  "True when KEY is present in PLIST, even with a NIL value."
  (loop for (option value) on plist by #'cddr
        when (eq option key) return t))

;;; ---------------------------------------------------------------------------
;;; Layer-rule vocabulary
;;; ---------------------------------------------------------------------------

(defparameter +layer-rule-match-keys+
  '(:namespace :layer :output :at-startup)
  "The selectors a layer rule's :MATCH plist accepts.")

(defun parse-layer-value (value key)
  "VALUE as one of the four layer-shell layers for KEY, or NIL."
  (when (or (keywordp value) (stringp value) (symbolp value))
    (let ((keyword (config-keyword value)))
      (and (member keyword '(:background :bottom :top :overlay))
           keyword))))

(defun normalize-layer-rule-match (value)
  "Validate VALUE as a layer rule :MATCH plist and return it canonicalized."
  (unless (and (config-proper-list-p value) (evenp (length value)))
    (error ":match must be a plist of layer-rule selectors, not ~S" value))
  (let ((result '()))
    (loop for (key selector) on value by #'cddr
          do (case key
               ((:namespace :output)
                (setf result (append result
                                     (list key (normalize-rule-matcher-value selector key)))))
               (:layer
                (setf result
                      (append result
                              (list key
                                    (or (parse-layer-value selector key)
                                        (error ":match :layer must be :background, :bottom, :top or :overlay, not ~S"
                                               selector))))))
               (:at-startup
                (setf result (append result (list key (and selector t)))))
               (otherwise
                (error "unknown layer-rule selector ~S; :match accepts ~{~S~^, ~}"
                       key +layer-rule-match-keys+))))
    result))

(defun normalize-layer-rule-options (options)
  "Validate and canonicalize the OPTIONS plist of ADD-LAYER-RULE."
  (let ((rule (copy-list options)))
    (loop for (key value) on options by #'cddr
          do (case key
               ((:namespace :output)
                (setf (getf rule key) (normalize-rule-matcher-value value key)))
               (:match
                (setf (getf rule :match) (normalize-layer-rule-match value)))
               (:layer
                (setf (getf rule :layer)
                      (or (parse-layer-value value key)
                          (error ":layer must be :background, :bottom, :top or :overlay, not ~S"
                                 value))))
               (:exclusive
                (setf (getf rule :exclusive)
                      (let ((keyword (cond ((null value) :ignore)
                                           ((eq value t) :client)
                                           ((or (keywordp value) (stringp value)
                                                (symbolp value))
                                            (config-keyword value))
                                           (t nil))))
                        (cond ((eq keyword :client) :client)
                              ((eq keyword :ignore) :ignore)
                              (t (error ":exclusive must be :client or :ignore, not ~S"
                                        value))))))
               ((:hide :blur :blur-popups :blur-optimized :block-capture :at-startup)
                (setf (getf rule key) (and value t)))
               ((:dim-behind :blur-ignore-alpha)
                (unless (and (realp value) (<= 0 value 1))
                  (error "~S must be a number from 0 to 1, not ~S" key value))
                (setf (getf rule key) (float value 1d0)))
               (otherwise
                (error "unknown layer-rule option ~S; ADD-LAYER-RULE takes :namespace, :match, :layer, :output, :exclusive, :hide, :dim-behind, :blur, :blur-popups, :blur-ignore-alpha, :blur-optimized, :block-capture and :at-startup"
                       key))))
    (let ((match (getf rule :match)))
      (when match
        (dolist (key '(:namespace :output :at-startup))
          (when (and (option-present-p rule key)
                     (option-present-p match key))
            (error "~S cannot be given both at the top level and inside :match" key)))))
    rule))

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

(defparameter *canonical-modifier-keys*
  `((,input:+modifier-shift+ . "Shift")
    (,input:+modifier-control+ . "Ctrl")
    (,input:+modifier-mod1+ . "Alt")
    (,input:+modifier-mod4+ . "Super"))
  "Canonical key name for a modifier-only chord, one per modifier bit.")

(defparameter *wheel-key-names*
  '(("SCROLLUP" . "ScrollUp") ("SCROLLDOWN" . "ScrollDown")
    ("SCROLLLEFT" . "ScrollLeft") ("SCROLLRIGHT" . "ScrollRight")
    ("WHEELUP" . "ScrollUp") ("WHEELDOWN" . "ScrollDown")
    ("WHEELLEFT" . "ScrollLeft") ("WHEELRIGHT" . "ScrollRight"))
  "Wheel chord names and the canonical binding name each spells.

The Wheel* spellings are accepted as aliases for the Scroll* names rattoon's pointer
path has always used, so both Umbriel's vocabulary and an existing configuration refer
to the same binding (D344).")

(defparameter *mouse-key-names*
  '(("MOUSELEFT" . "MouseLeft") ("MOUSERIGHT" . "MouseRight")
    ("MOUSEMIDDLE" . "MouseMiddle") ("MOUSEBACK" . "MouseBack")
    ("MOUSEFORWARD" . "MouseForward") ("MOUSESIDE" . "MouseBack")
    ("MOUSEEXTRA" . "MouseForward"))
  "Mouse-button chord names and the canonical binding name each spells.")

(defun submap-name-valid-p (name)
  "Whether NAME is a usable submap name: non-empty, without \"]\", not \"disable\"."
  (and (stringp name)
       (plusp (length name))
       (not (string-equal name "disable"))
       (null (search "]" name))))

(defun normalize-submap-name (value &key allow-reset)
  "Normalize VALUE as a submap name or, when ALLOW-RESET, the :RESET transition.

Strings and symbols are accepted for a name; :RESET or \"reset\" mean popping one
level when ALLOW-RESET is true.  Signals an error for an invalid name."
  (cond
    ((and allow-reset
          (or (eq value :reset)
              (and (stringp value) (string-equal value "reset"))))
     :reset)
    ((or (stringp value) (symbolp value))
     (let ((name (if (stringp value) value (string-downcase (symbol-name value)))))
       (unless (submap-name-valid-p name)
         (error "~S is not a valid submap name: a name must be non-empty, contain no \"]\" and not be \"disable\""
                value))
       name))
    (t (error "a submap must be a non-empty name or :reset, not ~S" value))))

(defun split-submap-prefix (spec)
  "Split a leading submap[NAME] prefix off SPEC.

Returns two values, the remaining chord and the submap membership (NIL when SPEC has
no prefix).  The comma after the bracket is optional, matching Umbriel's syntax
(D344).  Signals an error for an unterminated prefix, an empty or invalid name, or
nothing left to bind."
  (let ((prefix "submap["))
    (if (and (>= (length spec) (length prefix))
             (string-equal prefix (subseq spec 0 (length prefix))))
        (let ((close (position #\] spec :start (length prefix))))
          (unless close
            (error "the submap prefix in ~S is not closed with \"]\"" spec))
          (let* ((name (string-trim " " (subseq spec (length prefix) close)))
                 (rest (subseq spec (1+ close))))
            (unless (submap-name-valid-p name)
              (error "~S is not a valid submap name in ~S" name spec))
            (when (and (plusp (length rest)) (char= (char rest 0) #\,))
              (setf rest (subseq rest 1)))
            (when (zerop (length rest))
              (error "the key in ~S is empty" spec))
            (values rest name)))
        (values spec nil))))

(defun parse-key-spec (spec)
  "Parse SPEC, a key specification such as \"Super+Shift+1\".

Returns five values: the modifier mask, the key name, the submap membership (NIL for
the default context), whether the chord is modifier-only, and its kind (:KEY, :WHEEL,
:MOUSE or :MODIFIER).  A leading submap[NAME] selects the membership, and mouse or
wheel chords require at least one modifier so a configuration cannot swallow ordinary
pointer input (D344).  Signals an error for a name that is not a string, an unknown
modifier, a repeated modifier, an empty key or a malformed submap prefix."
  (unless (and (stringp spec) (plusp (length spec)))
    (error "a key binding needs a non-empty string such as \"Super+Return\""))
  (multiple-value-bind (chord submap) (split-submap-prefix spec)
    (let* ((parts (uiop:split-string chord :separator "+"))
           (tokens (mapcar (lambda (part) (string-trim " " part)) parts))
           (key (first (last tokens)))
           (modifiers (butlast tokens))
           (mask 0)
           (seen '())
           (kind :key))
      (when (or (null tokens) (some (lambda (token) (zerop (length token))) tokens))
        (error "the key in ~S is empty" spec))
      ;; A single modifier name is a modifier-only chord (tap the modifier alone).
      (when (= 1 (length tokens))
        (let ((entry (assoc (string-upcase key) *modifier-names* :test #'string=)))
          (when entry
            (return-from parse-key-spec
              (values (cdr entry)
                      (cdr (assoc (cdr entry) *canonical-modifier-keys*))
                      submap t :modifier)))))
      (dolist (name modifiers)
        (let* ((name (string-upcase (string-trim " " name)))
               (entry (assoc name *modifier-names* :test #'string=)))
          (unless entry
            (error "unknown modifier ~S in ~S" name spec))
          (when (member name seen :test #'string=)
            (error "the modifier ~S appears twice in ~S" name spec))
          (push name seen)
          (setf mask (logior mask (cdr entry)))))
      ;; A second modifier in the key position is not a key; reject combinations
      ;; such as Ctrl+Alt rather than binding a nonexistent keysym.
      (when (assoc (string-upcase key) *modifier-names* :test #'string=)
        (error "a modifier-only chord names one modifier, not ~S" spec))
      (let ((upper (string-upcase key)))
        (cond
          ((cdr (assoc upper *wheel-key-names* :test #'string=))
           (setf key (cdr (assoc upper *wheel-key-names* :test #'string=))
                 kind :wheel)
           (when (zerop mask)
             (error "a wheel binding needs a modifier, such as \"Super+~A\"" key)))
          ((cdr (assoc upper *mouse-key-names* :test #'string=))
           (setf key (cdr (assoc upper *mouse-key-names* :test #'string=))
                 kind :mouse)
           (when (zerop mask)
             (error "a mouse binding needs a modifier, such as \"Super+~A\"" key)))))
      (values mask key submap nil kind))))
