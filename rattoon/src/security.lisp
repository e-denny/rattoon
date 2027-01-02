;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Security-context grant rules: which extra Wayland globals a sandboxed connection
;;;; may see, on top of the framework's baseline restricted set (D359).
;;;;
;;;; A rule names a sandboxed application by its sandbox engine and/or application id and
;;;; lists the globals to expose to it.  Every matching rule contributes its globals; the
;;;; rules are additive and cannot remove the baseline or the manager's own refusal.  A
;;;; rule with no selector applies to every restricted client, as Umbriel's does.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Matching
;;; ---------------------------------------------------------------------------

(defun security-matcher-matches-p (matcher actual)
  "True when sandbox metadata ACTUAL matches MATCHER.

A string compares the whole value exactly, a `(:regex PATTERN ...)` form matches the
whole value with the rule engine's regex (carrying :case-insensitive when written), and
a proper list matches when any of its entries does.  This is tighter than a window
rule's substring regex, matching Umbriel's security-context selectors: a selector that
says \"org.flatpak\" does not also match \"org.flatpak.extra\"."
  (cond
    ((stringp matcher)
     (and (stringp actual) (string= matcher actual)))
    ((regex-form-p matcher)
     (and (stringp actual)
          (regex-full-matches-p (second matcher) actual
                                :case-insensitive
                                (getf (cddr matcher) :case-insensitive))))
    ((config-proper-list-p matcher)
     (some (lambda (entry) (security-matcher-matches-p entry actual)) matcher))
    (t nil)))

(defun security-rule-matches-p (rule context)
  "True when security-context grant RULE selects CONTEXT.

CONTEXT is the client's SECURITY-CONTEXT-RECORD.  A selector the rule omits places no
constraint; a rule with neither :sandbox-engine nor :app-id matches every restricted
client, which is why the documentation warns against broad grants."
  (and context
       (let ((engine (srv:security-context-engine context))
             (app-id (srv:security-context-app-id context)))
         (and (if (option-present-p rule :sandbox-engine)
                  (security-matcher-matches-p (getf rule :sandbox-engine) engine)
                  t)
              (if (option-present-p rule :app-id)
                  (security-matcher-matches-p (getf rule :app-id) app-id)
                  t)))))

;;; ---------------------------------------------------------------------------
;;; Declaring one
;;; ---------------------------------------------------------------------------

(defun normalize-security-rule-options (options)
  "Validate and canonicalize the OPTIONS plist of ADD-SECURITY-RULE."
  (unless (config-proper-list-p options)
    (error "ADD-SECURITY-RULE takes a plist of options, not ~S" options))
  (let ((rule '())
        (unknown '())
        (allow-given nil))
    (loop for cell on options by #'cddr
          for key = (first cell)
          for value = (second cell)
          do (cond
               ((null (cdr cell))
                (error "ADD-SECURITY-RULE option ~S needs a value" key))
               ((member key '(:sandbox-engine :app-id))
                (setf rule (append rule
                                   (list key (normalize-rule-matcher-value value key)))))
               ((eq key :allow-globals)
                (let ((names (cond
                               ((stringp value) (list value))
                               ((config-proper-list-p value) value)
                               (t (error ":allow-globals must be a list of Wayland global interface names, not ~S"
                                         value)))))
                  (unless (and names (every (lambda (name)
                                              (and (stringp name) (plusp (length name))))
                                            names))
                    (error ":allow-globals must name at least one Wayland global interface"))
                  (setf allow-given t
                        rule (append rule (list key (copy-list names))))))
               (t (push key unknown))))
    (when unknown
      (error "unknown security-rule option~P ~S; ADD-SECURITY-RULE takes :sandbox-engine, :app-id and :allow-globals"
             (length unknown) (nreverse unknown)))
    (unless allow-given
      (error "ADD-SECURITY-RULE needs :allow-globals naming the Wayland global interfaces to grant"))
    rule))

(defun add-security-rule (&rest options)
  "Add a security-context grant rule and return it.

OPTIONS take selectors :SANDBOX-ENGINE and :APP-ID (the same string, `(:regex ...)` or
list-of-matchers vocabulary window rules use, matched against the whole value) and
:ALLOW-GLOBALS, the Wayland global interface names a matching restricted client may
bind.  Selectors are optional, so a rule without one grants to every restricted client;
avoid broad grants.  Rules are additive: every matching rule contributes its globals on
top of the framework's baseline restricted set, and the manager global is still hidden
and refuses a bind.  A selector omitted grants only to matching contexts, an unknown key
or invalid value is refused by name, and a reload clears the rules.  Grants apply when
a client asks for its registry or binds a global, so restart a sandboxed application
after changing its grants.

    (add-security-rule :sandbox-engine \"org.flatpak\"
                       :app-id \"org.example.ClipboardManager\"
                       :allow-globals '(\"ext_data_control_manager_v1\"))"
  (let* ((compositor (config-compositor))
         (rule (normalize-security-rule-options options)))
    (setf (compositor-security-rules compositor)
          (append (compositor-security-rules compositor) (list rule)))
    rule))

(defun define-security-rule (&rest options)
  "Declare a security-context grant rule; equivalent to ADD-SECURITY-RULE.

Both names are accepted so a configuration can read like Umbriel's declaration or like
rattoon's other rule setters.  Returns the rule."
  (apply #'add-security-rule options))

(defmethod cf:security-context-allowed-global-p
    ((compositor rattoon-compositor) context interface)
  "True when COMPOSITOR's security-context policy allows INTERFACE to CONTEXT.

The framework method answers for an ordinary connection, the baseline restricted set,
and the manager global's protocol-specific refusal; a matching ADD-SECURITY-RULE adds
its :ALLOW-GLOBALS on top.  A rule cannot expose the manager, because the framework
method allows it only to reach its bind function, which answers nested to a sandboxed
client, while its registration hides it from their registries."
  (or (call-next-method)
      (and context
           (some (lambda (rule)
                   (and (security-rule-matches-p rule context)
                        (member interface (getf rule :allow-globals) :test #'string=)))
                 (compositor-security-rules compositor)))))
