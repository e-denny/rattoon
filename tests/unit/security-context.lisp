;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; security-context-v1: the manager global, context metadata and errors,
;;;; display-owned listeners that outlive their creator, accepted clients tagged
;;;; with the context, and the manager global hidden from sandboxed clients.

(in-package #:cl-user)

(uiop:define-package #:wayland.test.security-context
  (:use #:cl #:rove)
  (:import-from #:wayland.test.server
                #:make-test-directory
                #:run-server
                #:raw-connect
                #:send-message
                #:send-bind
                #:send-get-registry
                #:read-events
                #:error-reply)
  (:documentation
   "Tests for wp_security_context_manager_v1 and its sandboxed listeners.")
  (:local-nicknames
   (:srv :wayland.server)
   (:wire :wayland.wire)
   (:ffi :wayland.ffi)))

(in-package #:wayland.test.security-context)

;;; ---------------------------------------------------------------------------
;;; Fixtures
;;; ---------------------------------------------------------------------------

(defvar *listener-counter* 0)

(defun manager-global-name (display)
  "The numeric name DISPLAY registered wp_security_context_manager_v1 under."
  (srv:global-name
   (find "wp_security_context_manager_v1" (srv:display-globals display)
         :key #'srv:global-interface :test #'string=)))

(defun registry-entries (events &optional (registry-id 2))
  "Decode the wl_registry.global events in EVENTS as (NAME INTERFACE VERSION)."
  (loop for (object-id opcode reader) in events
        when (and (= object-id registry-id) (= opcode 0))
          collect (list (wire:read-uint reader)
                        (wire:read-string reader)
                        (wire:read-uint reader))))

(defun global-offered-p (entries interface)
  "True when ENTRIES contains INTERFACE."
  (and (find interface entries :key #'second :test #'string=) t))

(defmacro with-security-display ((display directory) &body body)
  "Run BODY on a bare display with the security-context manager and a dummy global."
  `(let ((,directory (make-test-directory))
           (srv:*log-level* :warn))
       (unwind-protect
            (let ((,display (srv:make-display :display-name "security-test-0"
                                              :runtime-dir ,directory)))
              (unwind-protect
                   (progn
                     (srv:add-global ,display :interface "wl_compositor" :version 4)
                     (srv:add-security-context-manager-global ,display)
                     (locally ,@body))
                (srv:close-display ,display)))
         (ignore-errors (uiop:delete-directory-tree (pathname ,directory)
                                                    :validate t)))))

(defun bind-manager (display socket &key (manager-id 5))
  "Get a registry on SOCKET, verify the manager is offered, and bind it."
  (send-get-registry socket 2)
  (run-server display)
  (let ((entries (registry-entries (read-events socket))))
    (ok (global-offered-p entries "wp_security_context_manager_v1")
        "the manager global is offered to an unsandboxed client"))
  (send-bind socket 2 (manager-global-name display)
             "wp_security_context_manager_v1" 1 manager-id)
  (run-server display)
  socket)

(defun create-context (display socket directory &key (manager-id 5) (context-id 10))
  "Ask manager MANAGER-ID for a context listening at a fresh path.

Returns (values PATH CLOSE-OTHER): the path a sandboxed client connects to and
the peer of the close_fd the server watches.  The caller closes CLOSE-OTHER to
stop accepting, and the fixture removes the directory afterwards."
  (let* ((path (namestring
                (merge-pathnames
                 (format nil "sandbox-~D.sock" (incf *listener-counter*))
                 directory)))
         (listen-fd (ffi:listen-unix-socket path :backlog 4)))
    (multiple-value-bind (close-fd close-other) (ffi:make-socket-pair)
      (send-message socket manager-id 1
                    (lambda (buffer)
                      (wire:put-new-id buffer context-id)
                      (wire:put-fd buffer listen-fd)
                      (wire:put-fd buffer close-fd)))
      (ffi:close-fd listen-fd)
      (ffi:close-fd close-fd)
      (run-server display)
      (values path close-other))))

(defun set-metadata (display socket context-id &key engine app-id instance-id)
  "Send the metadata setters given for CONTEXT-ID and run the server."
  (when engine
    (send-message socket context-id 1 (lambda (buffer) (wire:put-string buffer engine))))
  (when app-id
    (send-message socket context-id 2 (lambda (buffer) (wire:put-string buffer app-id))))
  (when instance-id
    (send-message socket context-id 3
                  (lambda (buffer) (wire:put-string buffer instance-id))))
  (run-server display))

(defun commit-context (display socket &key (context-id 10))
  "Commit CONTEXT-ID and run the server."
  (send-message socket context-id 4 nil)
  (run-server display))

(defun connect-sandboxed (display path)
  "Connect to a context listener at PATH, let DISPLAY accept it, return the fd."
  (let ((fd (ffi:connect-unix-socket path)))
    (run-server display)
    fd))

(defun sandboxed-client (display)
  "The first client DISPLAY accepted under a security context, or NIL."
  (find-if #'srv:client-sandboxed-p (srv:display-clients display)))

;;; ---------------------------------------------------------------------------
;;; Context creation, commit and accepted clients
;;; ---------------------------------------------------------------------------

(deftest a-committed-context-tags-accepted-clients-and-hides-the-manager
  (with-security-display (display directory)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display socket)
             (multiple-value-bind (path close-other)
                 (create-context display socket directory)
               (unwind-protect
                    (progn
                      (set-metadata display socket 10
                                    :engine "org.flatpak"
                                    :app-id "org.example.App"
                                    :instance-id "instance-7")
                      (commit-context display socket)
                      (ok (= 1 (length (srv:display-security-contexts display)))
                          "a committed context is owned by the display")
                      (let ((sandbox (let ((log (make-string-output-stream)))
                                       (let ((srv:*log-stream* log)
                                             (srv:*log-level* :info))
                                         (let ((fd (connect-sandboxed display path)))
                                           (let ((text (get-output-stream-string log)))
                                             (ok (search "sandbox org.flatpak" text)
                                                 "a sandboxed client's log line names its engine")
                                             (ok (search "app org.example.App" text)
                                                 "and its application id")
                                             (ok (search "instance instance-7" text)
                                                 "and its instance id")
                                             fd))))))
                        (unwind-protect
                             (let ((client (sandboxed-client display)))
                               (ok client "a connection on the listener is tagged")
                               (ok (equal "org.flatpak"
                                          (srv:security-context-engine
                                           (srv:client-security-context client))))
                               (ok (equal "org.example.App"
                                          (srv:security-context-app-id
                                           (srv:client-security-context client))))
                               (ok (equal "instance-7"
                                          (srv:security-context-instance-id
                                           (srv:client-security-context client))))
                               (send-get-registry sandbox 2)
                               (run-server display)
                               (let ((entries (registry-entries (read-events sandbox))))
                                 (ok (global-offered-p entries "wl_compositor")
                                     "an ordinary global is still offered")
                                 (ok (not (global-offered-p
                                           entries "wp_security_context_manager_v1"))
                                     "the manager global is hidden from a sandboxed client")))
                          (ignore-errors (ffi:close-fd sandbox)))
                        (ffi:close-fd close-other)
                        (run-server display)
                        (ok (null (srv:display-security-contexts display))
                            "close_fd hangup closes the listener")
                        (ok (signals (ffi:connect-unix-socket path) 'ffi:io-error)
                            "and no later client can connect to it")))
                 (ignore-errors (ffi:close-fd close-other)))))
        (ignore-errors (ffi:close-fd socket))))))

(deftest a-committed-listener-survives-its-creator-disconnecting
  (with-security-display (display directory)
    (let ((creator (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display creator)
             (multiple-value-bind (path close-other)
                 (create-context display creator directory)
               (unwind-protect
                    (progn
                      (set-metadata display creator 10
                                    :engine "org.flatpak" :app-id "app.one")
                      (commit-context display creator)
                      (ffi:close-fd creator)
                      (run-server display)
                      (ok (null (srv:display-clients display))
                          "the creating connection is gone")
                      (ok (= 1 (length (srv:display-security-contexts display)))
                          "but the committed listener stays on the display")
                      (let ((sandbox (connect-sandboxed display path)))
                        (unwind-protect
                             (let ((client (sandboxed-client display)))
                               (ok client "a sandboxed client is accepted after the creator left")
                               (ok (equal "app.one"
                                          (srv:security-context-app-id
                                           (srv:client-security-context client)))))
                          (ignore-errors (ffi:close-fd sandbox)))))
                 (ignore-errors (ffi:close-fd close-other)))))
        (setf creator nil)))))

(deftest destroying-a-context-before-commit-closes-its-listener
  (with-security-display (display directory)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display socket)
             (multiple-value-bind (path close-other)
                 (create-context display socket directory)
               (unwind-protect
                    (progn
                      (send-message socket 10 0 nil)
                      (run-server display)
                      (ok (signals (ffi:connect-unix-socket path) 'ffi:io-error)
                          "a destroyed context no longer listens"))
                 (ignore-errors (ffi:close-fd close-other)))))
        (ignore-errors (ffi:close-fd socket))))))

;;; ---------------------------------------------------------------------------
;;; Protocol errors
;;; ---------------------------------------------------------------------------

(deftest create-listener-rejects-a-descriptor-that-is-not-listening
  (with-security-display (display directory)
    (declare (ignore directory))
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display socket)
             (let ((listen-fd (ffi:memfd-create "not-a-listener"))
                   (close-fd (ffi:memfd-create "close")))
               (send-message socket 5 1
                             (lambda (buffer)
                               (wire:put-new-id buffer 10)
                               (wire:put-fd buffer listen-fd)
                               (wire:put-fd buffer close-fd)))
               (ffi:close-fd listen-fd)
               (ffi:close-fd close-fd))
             (run-server display)
             (destructuring-bind (object-id code message)
                 (error-reply (read-events socket))
               (declare (ignore message))
               (ok (= 5 object-id) "the error names the manager")
               (ok (= 1 code) "invalid_listen_fd")))
        (ignore-errors (ffi:close-fd socket))))))

(deftest a-context-refuses-invalid-metadata-and-repeated-metadata
  (with-security-display (display directory)
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display socket)
             (multiple-value-bind (path close-other)
                 (create-context display socket directory)
               (unwind-protect
                    (progn
                      ;; No sandbox engine at commit -> invalid_metadata (3).
                      (commit-context display socket)
                      (destructuring-bind (object-id code message)
                          (error-reply (read-events socket))
                        (declare (ignore message))
                        (ok (= 10 object-id) "the error names the context")
                        (ok (= 3 code) "invalid_metadata"))
                      ;; The connection was disconnected by the protocol error.
                      (ok (signals (ffi:connect-unix-socket path) 'ffi:io-error)
                          "the uncommitted context can never listen"))
                 (ignore-errors (ffi:close-fd close-other)))))
        (ignore-errors (ffi:close-fd socket))))
    ;; A second set of the same metadata is already_set (2).
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display socket)
             (multiple-value-bind (path close-other)
                 (create-context display socket directory)
               (unwind-protect
                    (progn
                      (set-metadata display socket 10 :engine "org.flatpak")
                      (set-metadata display socket 10 :engine "org.flatpak")
                      (destructuring-bind (object-id code message)
                          (error-reply (read-events socket))
                        (declare (ignore path message))
                        (ok (= 10 object-id) "the error names the context")
                        (ok (= 2 code) "already_set")))
                 (ignore-errors (ffi:close-fd close-other)))))
        (ignore-errors (ffi:close-fd socket))))
    ;; A request after commit is already_used (1).
    (let ((socket (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display socket)
             (multiple-value-bind (path close-other)
                 (create-context display socket directory)
               (unwind-protect
                    (progn
                      (set-metadata display socket 10 :engine "org.flatpak")
                      (commit-context display socket)
                      (set-metadata display socket 10 :app-id "too.late")
                      (destructuring-bind (object-id code message)
                          (error-reply (read-events socket))
                        (declare (ignore path message))
                        (ok (= 10 object-id) "the error names the context")
                        (ok (= 1 code) "already_used")))
                 (ignore-errors (ffi:close-fd close-other)))))
        (ignore-errors (ffi:close-fd socket))))))

(deftest a-sandboxed-client-binding-the-manager-gets-the-nested-error
  (with-security-display (display directory)
    (let ((creator (raw-connect display)))
      (unwind-protect
           (progn
             (bind-manager display creator)
             (multiple-value-bind (path close-other)
                 (create-context display creator directory)
               (unwind-protect
                    (progn
                      (set-metadata display creator 10 :engine "org.flatpak")
                      (commit-context display creator)
                      (let ((sandbox (connect-sandboxed display path)))
                        (unwind-protect
                             (progn
                               (send-get-registry sandbox 2)
                               (run-server display)
                               (read-events sandbox)
                               ;; Guess the manager's global name even though the
                               ;; registry hid it: the bind itself must refuse.
                               (send-bind sandbox 2 (manager-global-name display)
                                          "wp_security_context_manager_v1" 1 7)
                               (run-server display)
                               (destructuring-bind (object-id code message)
                                   (error-reply (read-events sandbox))
                                 (declare (ignore message))
                                 (ok (= 7 object-id)
                                     "the error names the manager object that was created")
                                 (ok (= 2 code) "nested")))
                          (ignore-errors (ffi:close-fd sandbox)))))
                 (ignore-errors (ffi:close-fd close-other)))))
        (ignore-errors (ffi:close-fd creator))))))

;;; ---------------------------------------------------------------------------
;;; Display policy and rattoon's security-context grant rules
;;; ---------------------------------------------------------------------------

(deftest a-display-global-filter-hides-and-refuses-a-guessed-bind
  (with-security-display (display directory)
    (declare (ignore directory))
    (srv:add-global display :interface "zwlr_layer_shell_v1" :version 4)
    (let ((hidden-name (srv:global-name
                        (find "zwlr_layer_shell_v1" (srv:display-globals display)
                              :key #'srv:global-interface :test #'string=))))
      (setf (srv:display-global-filter display)
            (lambda (global client)
              (declare (ignore client))
              (string/= (srv:global-interface global) "zwlr_layer_shell_v1")))
      (let ((socket (raw-connect display)))
        (unwind-protect
             (progn
               (send-get-registry socket 2)
               (run-server display)
               (let ((entries (registry-entries (read-events socket))))
                 (ok (global-offered-p entries "wl_compositor")
                     "a global the filter allows is still announced")
                 (ok (not (global-offered-p entries "zwlr_layer_shell_v1"))
                     "the filtered global is hidden from the registry"))
               (send-bind socket 2 hidden-name "zwlr_layer_shell_v1" 4 7)
               (run-server display)
               (destructuring-bind (object-id code message)
                   (error-reply (read-events socket))
                 (declare (ignore message))
                 (ok (= 2 object-id) "the error names the registry")
                 (ok (= 0 code)
                     "guessing the hidden global's name is refused as invalid_object")))
          (ignore-errors (ffi:close-fd socket)))))))

(deftest a-sandboxed-rattoon-client-gets-the-baseline-and-a-rule-grant
  (let ((directory (make-test-directory))
        (session nil))
    (unwind-protect
         (progn
           (setf session
                 (rattoon:start :mode :headless :width 400 :height 300
                                :display-name "security-rules-test-0"
                                :runtime-dir directory :config-path nil))
           (let* ((compositor (rattoon:session-compositor session))
                  (display (cf:compositor-display compositor)))
             (let ((rattoon:*compositor* compositor))
               (rattoon:add-security-rule
                :sandbox-engine "org.flatpak"
                :app-id "org.example.App"
                :allow-globals '("ext_data_control_manager_v1")))
             (let ((creator (raw-connect display)))
               (unwind-protect
                    (progn
                      (bind-manager display creator)
                      (multiple-value-bind (path close-other)
                          (create-context display creator directory)
                        (unwind-protect
                             (progn
                               (set-metadata display creator 10
                                             :engine "org.flatpak"
                                             :app-id "org.example.App")
                               (commit-context display creator)
                               (let ((sandbox (connect-sandboxed display path)))
                                 (unwind-protect
                                      (progn
                                        (send-get-registry sandbox 2)
                                        (run-server display)
                                        (let ((entries (registry-entries
                                                        (read-events sandbox))))
                                          (ok (global-offered-p entries "wl_compositor")
                                              "the baseline keeps ordinary protocol")
                                          (ok (global-offered-p entries "wl_shm")
                                              "including shared memory")
                                          (ok (global-offered-p
                                               entries "ext_data_control_manager_v1")
                                              "the rule's grant is offered")
                                          (ok (not (global-offered-p
                                                    entries "zwlr_layer_shell_v1"))
                                              "layer shell is restricted")
                                          (ok (not (global-offered-p
                                                    entries "zwlr_screencopy_manager_v1"))
                                              "capture is restricted")
                                          (ok (not (global-offered-p
                                                    entries
                                                    "wp_security_context_manager_v1"))
                                              "the manager stays hidden"))
                                        (let ((layer-name
                                                (srv:global-name
                                                 (find "zwlr_layer_shell_v1"
                                                       (srv:display-globals display)
                                                       :key #'srv:global-interface
                                                       :test #'string=))))
                                          (send-bind sandbox 2 layer-name
                                                     "zwlr_layer_shell_v1" 4 7)
                                          (run-server display)
                                          (destructuring-bind (object-id code message)
                                              (error-reply (read-events sandbox))
                                            (declare (ignore message))
                                            (ok (= 2 object-id)
                                                "the error names the registry")
                                            (ok (= 0 code)
                                                "binding a restricted global by name is refused"))))
                                 (ignore-errors (ffi:close-fd sandbox)))))
                          (ignore-errors (ffi:close-fd close-other)))))
                 (ignore-errors (ffi:close-fd creator))))))
      (when session (ignore-errors (rattoon:stop session)))
      (ignore-errors (uiop:delete-directory-tree (pathname directory) :validate t)))))
