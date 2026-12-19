;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; security-context-v1 on the server side: wp_security_context_manager_v1
;;;; and wp_security_context_v1.
;;;;
;;;; A sandbox engine creates a second Wayland socket and asks the compositor
;;;; to accept its sandboxed clients on it.  The manager hands out a context
;;;; object; the context receives the listening descriptor and the descriptor
;;;; whose hangup ends accepting, collects the sandbox metadata, and commits
;;;; atomically.  From that moment the listener belongs to the display, not to
;;;; the context resource: the protocol requires it to keep accepting after the
;;;; Wayland client that created the context disconnects, and closing close_fd
;;;; is what stops it.
;;;;
;;;; Accepted connections carry the immutable context record on their CLIENT,
;;;; which the registry announces globals through: the manager global itself is
;;;; hidden from sandboxed clients and a sandboxed client that binds it by name
;;;; anyway gets the protocol's nested error.

(in-package #:wayland.server)

(defconstant +security-context-version+ 1
  "The only wp_security_context_manager_v1 version there has been.")

;;; ---------------------------------------------------------------------------
;;; The context record
;;; ---------------------------------------------------------------------------

(defun security-context-engine (context)
  "Return CONTEXT's sandbox engine name, or NIL when none was set.

CONTEXT may be NIL, which is what a client on the compositor's own socket
carries; the answer is then NIL."
  (and context (security-context-record-sandbox-engine context)))

(defun security-context-app-id (context)
  "Return CONTEXT's application id, or NIL when none was set."
  (and context (security-context-record-app-id context)))

(defun security-context-instance-id (context)
  "Return CONTEXT's instance id, or NIL when none was set."
  (and context (security-context-record-instance-id context)))

(defun client-sandboxed-p (client)
  "True when CLIENT was accepted through a committed security-context listener."
  (and (client-security-context client) t))

(defun close-received-fd (descriptor)
  "Close DESCRIPTOR when it names a received file descriptor, ignoring errors.

A descriptor the server has taken ownership of is closed on every path; an
already-closed or non-descriptor value is a no-op.  Returns NIL."
  (when (and (integerp descriptor) (>= descriptor 0))
    (ignore-errors (close-fd descriptor)))
  nil)

(defun close-security-context-listener (context)
  "Stop CONTEXT accepting connections and release its descriptors and sources.

Safe to call before commit (there are no sources yet) and idempotent.  The
metadata fields stay readable for clients already accepted under this context.
Returns NIL."
  (unless (security-context-record-closed-p context)
    (setf (security-context-record-closed-p context) t)
    (let ((display (security-context-record-display context))
          (listen-source (security-context-record-listen-source context))
          (close-source (security-context-record-close-source context)))
      (when display
        (when listen-source
          (remove-source (display-reactor display) listen-source))
        (when close-source
          (remove-source (display-reactor display) close-source))
        (setf (display-security-contexts display)
              (remove context (display-security-contexts display) :test #'eq)))
      (setf (security-context-record-listen-source context) nil
            (security-context-record-close-source context) nil)
      (close-received-fd (security-context-record-listen-fd context))
      (close-received-fd (security-context-record-close-fd context))
      (setf (security-context-record-listen-fd context) nil
            (security-context-record-close-fd context) nil)))
  nil)

(defun close-display-security-contexts (display)
  "Stop every committed security-context listener on DISPLAY.

Called while closing a display, before the clients are torn down, because the
listeners are display-owned and must not outlive the reactor they are registered
on.  Returns NIL."
  (dolist (context (copy-list (display-security-contexts display)))
    (close-security-context-listener context))
  (setf (display-security-contexts display) nil)
  nil)

;;; ---------------------------------------------------------------------------
;;; Accepting sandboxed connections
;;; ---------------------------------------------------------------------------

(defun accept-security-context-pending-clients (display context)
  "Accept up to DISPLAY's budget of connections waiting on CONTEXT's listener.

Each accepted client is created with CONTEXT as its security context, which is
what makes its registries hide the manager global and its log lines carry the
metadata.  Returns the number accepted."
  (let ((accepted 0))
    (loop repeat (display-accept-budget display)
          do (multiple-value-bind (fd pid uid gid)
                 (accept-peer display
                              :listening-fd (security-context-record-listen-fd context))
               (unless fd (return))
               (create-client display fd :pid pid :uid uid :gid gid
                              :security-context context)
               (incf accepted)))
    accepted))

(defun service-security-context-listener (display context)
  "Accept what CONTEXT's listener has ready; stop the listener if accepting fails.

The callback runs from the display's reactor.  A transient empty queue is NIL
from ACCEPT-PEER and simply returns; an IO error that escapes the accept loop is
logged and closes the listener rather than spinning on a descriptor that cannot
accept.  Returns NIL."
  (when (and (not (security-context-record-closed-p context))
             (security-context-record-listen-fd context))
    (handler-case
        (accept-security-context-pending-clients display context)
      (error (condition)
        (log-message :warn "security context listener for ~A could not accept: ~A"
                     (or (security-context-record-sandbox-engine context) "?")
                     condition)
        (close-security-context-listener context)))
    nil))

;;; ---------------------------------------------------------------------------
;;; The global and the manager
;;; ---------------------------------------------------------------------------

(defun bind-security-context-manager (resource)
  "Send the protocol's nested error when RESOURCE's client is sandboxed.

The global is hidden from sandboxed clients in their registries, and this check
closes the other way to reach it: a client that guesses the numeric global name
and binds it is disconnected with nested, as the protocol requires.  Returns
RESOURCE for an unsandboxed client."
  (let ((client (resource-client resource)))
    (when (client-sandboxed-p client)
      (protocol-error client (resource-id resource)
                      +wp-security-context-manager-v1-error-nested+
                      "a sandboxed client cannot create a nested security context")))
  resource)

(defun add-security-context-manager-global
    (display &key (version +security-context-version+))
  "Register wp_security_context_manager_v1 on DISPLAY and return its GLOBAL.

The global is visible to every top-level client and hidden from clients that
already have a security context, so a sandbox cannot create a listener of its
own.  VERSION is the protocol version advertised, which has only ever been 1."
  (add-global display
              :interface "wp_security_context_manager_v1"
              :version version
              :resource-class 'wp-security-context-manager-v1
              :visible-filter (lambda (global client)
                                (declare (ignore global))
                                (not (client-sandboxed-p client)))
              :bind #'bind-security-context-manager))

;;; ---------------------------------------------------------------------------
;;; The context object
;;; ---------------------------------------------------------------------------

(defun destroy-security-context-resource (resource)
  "RESOURCE's id is gone: before commit close its descriptors, after commit keep listening.

The protocol requires a committed listener to keep accepting when the Wayland
client that created the context disconnects; destroy or disconnect after commit
therefore only unlinks the resource from its display-owned record.  Returns NIL."
  (let ((context (wp-security-context-v1-context resource)))
    (when context
      (setf (wp-security-context-v1-context resource) nil
            (security-context-record-resource context) nil)
      (unless (security-context-record-committed-p context)
        (close-security-context-listener context))))
  nil)

(defmethod wp-security-context-manager-v1.destroy
    ((manager wp-security-context-manager-v1))
  "Destroy MANAGER; contexts it created stay alive, as the protocol says."
  (destroy-resource manager))

(defmethod wp-security-context-manager-v1.create-listener
    ((manager wp-security-context-manager-v1) listen-descriptor close-descriptor)
  "Create a wp_security_context_v1 holding LISTEN-DESCRIPTOR and CLOSE-DESCRIPTOR.

LISTEN-DESCRIPTOR must already be a listening socket; anything else is
invalid_listen_fd on MANAGER and both received descriptors are closed.  A
sandboxed client is refused with nested.  Returns the new context object;
accepting does not begin until COMMIT."
  (let ((client (resource-client manager)))
    (when (client-sandboxed-p client)
      (close-received-fd listen-descriptor)
      (close-received-fd close-descriptor)
      (protocol-error client (resource-id manager)
                      +wp-security-context-manager-v1-error-nested+
                      "a sandboxed client cannot create a nested security context"))
    (unless (and (integerp listen-descriptor) (>= listen-descriptor 0)
                 (integerp close-descriptor) (>= close-descriptor 0)
                 (listening-socket-p listen-descriptor))
      (close-received-fd listen-descriptor)
      (close-received-fd close-descriptor)
      (protocol-error client (resource-id manager)
                      +wp-security-context-manager-v1-error-invalid-listen-fd+
                      "listen_fd ~S is not a listening socket" listen-descriptor))
    (handler-case (set-fd-nonblocking listen-descriptor)
      (error (condition)
        (close-received-fd listen-descriptor)
        (close-received-fd close-descriptor)
        (protocol-error client (resource-id manager)
                        +wp-security-context-manager-v1-error-invalid-listen-fd+
                        "listen_fd could not be made non-blocking: ~A" condition)))
    (let ((object (allocate-resource client
                                     (resolve-interface "wp_security_context_v1")
                                     :version (resource-version manager)
                                     :class 'wp-security-context-v1
                                     :destroy-function
                                     #'destroy-security-context-resource)))
      (setf (wp-security-context-v1-context object)
            (%make-security-context-record :listen-fd listen-descriptor
                                           :close-fd close-descriptor
                                           :resource object))
      (log-message :debug "client ~D: security context ~D created"
                   (client-id client) (resource-id object))
      object)))

(defun security-context-unused (object)
  "Return OBJECT's context record, or signal already_used once committed.

Every request but destroy is invalid after commit.  Returns the record."
  (let ((context (wp-security-context-v1-context object)))
    (when (and context (security-context-record-committed-p context))
      (protocol-error (resource-client object) (resource-id object)
                      +wp-security-context-v1-error-already-used+
                      "the security context has already been committed"))
    context))

(defun security-context-metadata-valid-p (context)
  "True when CONTEXT has enough metadata to commit.

The sandbox engine is required and must be non-empty; the application and
instance ids are optional by protocol and, when set, must be non-empty.  A
compositor with out-of-band validation can reject more later; this is the part
that needs no policy."
  (flet ((nonempty (value)
           (and (stringp value) (plusp (length value)))))
    (and (nonempty (security-context-record-sandbox-engine context))
         (or (null (security-context-record-app-id context))
             (nonempty (security-context-record-app-id context)))
         (or (null (security-context-record-instance-id context))
             (nonempty (security-context-record-instance-id context))))))

(defmethod wp-security-context-v1.destroy ((object wp-security-context-v1))
  "Destroy OBJECT; a committed listener keeps accepting until close_fd hangs up."
  (destroy-resource object))

(defmethod wp-security-context-v1.set-sandbox-engine
    ((object wp-security-context-v1) name)
  "Set OBJECT's sandbox engine name, refusing a second set with already_set."
  (let ((context (security-context-unused object)))
    (when (security-context-record-sandbox-engine context)
      (protocol-error (resource-client object) (resource-id object)
                      +wp-security-context-v1-error-already-set+
                      "the sandbox engine has already been set"))
    (setf (security-context-record-sandbox-engine context) name))
  nil)

(defmethod wp-security-context-v1.set-app-id ((object wp-security-context-v1) app-id)
  "Set OBJECT's application id, refusing a second set with already_set."
  (let ((context (security-context-unused object)))
    (when (security-context-record-app-id context)
      (protocol-error (resource-client object) (resource-id object)
                      +wp-security-context-v1-error-already-set+
                      "the application id has already been set"))
    (setf (security-context-record-app-id context) app-id))
  nil)

(defmethod wp-security-context-v1.set-instance-id
    ((object wp-security-context-v1) instance-id)
  "Set OBJECT's instance id, refusing a second set with already_set."
  (let ((context (security-context-unused object)))
    (when (security-context-record-instance-id context)
      (protocol-error (resource-client object) (resource-id object)
                      +wp-security-context-v1-error-already-set+
                      "the instance id has already been set"))
    (setf (security-context-record-instance-id context) instance-id))
  nil)

(defmethod wp-security-context-v1.commit ((object wp-security-context-v1))
  "Commit OBJECT: validate metadata and start accepting on its listener.

The display takes ownership of the listener record, registers reactor sources
for listening and for close_fd hangup, and returns OBJECT.  Accepting continues
after this resource is destroyed; closing close_fd stops it."
  (let ((client (resource-client object))
        (context (security-context-unused object)))
    (unless (security-context-metadata-valid-p context)
      (protocol-error client (resource-id object)
                      +wp-security-context-v1-error-invalid-metadata+
                      "security context metadata is incomplete or invalid"))
    (setf (security-context-record-committed-p context) t
          (security-context-record-display context) (client-display client)
          (security-context-record-resource context) object)
    (let* ((display (client-display client))
           (reactor (display-reactor display))
           (listen-fd (security-context-record-listen-fd context))
           (close-fd (security-context-record-close-fd context)))
      (setf (display-security-contexts display)
            (append (display-security-contexts display) (list context)))
      (setf (security-context-record-listen-source context)
            (add-source reactor listen-fd
                        :name "security context listener"
                        :interest :read
                        :on-readable
                        (lambda (source events)
                          (declare (ignore source events))
                          (service-security-context-listener display context))))
      (setf (security-context-record-close-source context)
            (add-source reactor close-fd
                        :name "security context close"
                        :interest :read
                        :on-readable
                        (lambda (source events)
                          (declare (ignore source events))
                          (close-security-context-listener context))))
      (log-message :info "security context: accepting ~A clients (sandbox ~A~@[, app ~A~]~@[, instance ~A~])"
                   (or (security-context-record-sandbox-engine context) "?")
                   (security-context-record-sandbox-engine context)
                   (security-context-record-app-id context)
                   (security-context-record-instance-id context)))
    object))
