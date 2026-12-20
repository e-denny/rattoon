;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; wlr-output-management-unstable-v1 (version 4) on the server side:
;;;; zwlr_output_manager_v1, zwlr_output_head_v1, zwlr_output_mode_v1,
;;;; zwlr_output_configuration_v1 and zwlr_output_configuration_head_v1.
;;;;
;;;; The protocol exposes the compositor's output devices -- including disabled
;;;; ones -- and lets a client describe a new arrangement, test it, or apply it.
;;;; This file owns the wire state machine, validation, serials and the
;;;; configuration lifecycle; what outputs exist, what each looks like and how a
;;;; validated change actually reaches the hardware or headless model are the
;;;; compositor answers in OUTPUT-MANAGEMENT-HEADS, OUTPUT-MANAGEMENT-HEAD-INFO
;;;; and OUTPUT-MANAGEMENT-APPLY below.
;;;;
;;;; A head is a server-allocated object announced by the manager, and a mode is
;;;; a server-allocated object announced by its head, so both use the server's id
;;;; range and remain client-destroyable after `finished' as the protocol says.
;;;; Configuration objects and their heads are client-allocated ids; destroying a
;;;; configuration destroys the configuration heads made through it.
;;;;
;;;; Known basic limits follow from the seam: a mode is a hardware size plus a
;;;; refresh rate, and the framework's headless output currently advertises its
;;;; one current mode (its layout size times scale); output transform is recorded
;;;; and reported but does not rotate rendered pixels yet; and a head that is
;;;; disabled is not rendered until enabled again.

(in-package #:wayland.server)

(defconstant +output-management-version+ 4
  "The newest zwlr_output_manager_v1 version implemented.

Versions 2 and 3 add head make/model/serial number events and the release
requests on head and mode, while version 4 adds adaptive sync.  Release and
adaptive sync are implemented; make/model/serial are optional events a
compositor may choose to send when it knows them, and this basic implementation
sends them only if the compositor's head information carries those keys.")

;;; ---------------------------------------------------------------------------
;;; What a compositor knows and the server does not
;;; ---------------------------------------------------------------------------

(defgeneric output-management-heads (compositor)
  (:documentation
   "The compositor's output keys in advertisement order, or NIL.

KEY is opaque to this layer: an object the compositor can compare with EQ and
pass back to OUTPUT-MANAGEMENT-HEAD-INFO and OUTPUT-MANAGEMENT-APPLY.  The
default is NIL, which is the honest answer for a server with no outputs: a
client binding the manager sees no heads and a done.")
  (:method (compositor)
    (declare (ignore compositor))
    nil))

(defgeneric output-management-head-info (compositor key)
  (:documentation
   "A plist describing the output KEY, or NIL when it no longer exists.

Recognised keys are :NAME and :DESCRIPTION (strings), :ENABLED-P (boolean),
:MODES (a list of mode plists), :CURRENT-MODE (the mode plist in use when
enabled), :POSITION-X and :POSITION-Y (integers), :TRANSFORM (0..7),
:SCALE (a positive fixed-point number), :ADAPTIVE-SYNC-P (boolean), the optional
:PHYSICAL-WIDTH and :PHYSICAL-HEIGHT in millimetres and the optional :MAKE,
:MODEL and :SERIAL-NUMBER strings.

A mode plist has :WIDTH and :HEIGHT in hardware units, :REFRESH in mHz or NIL
for a mode with no fixed rate, and :PREFERRED-P when it is the preferred mode.")
  (:method (compositor key)
    (declare (ignore compositor key))
    nil))

(defgeneric output-management-apply (compositor changes test-p)
  (:documentation
   "Validate (TEST-P true) or apply CHANGES to COMPOSITOR and return true on success.

CHANGES is a list of plists, one per head.  Every one names :HEAD (the opaque
key) and :ENABLED-P; an enabled head may also carry :MODE (a mode plist),
:POSITION (X Y), :TRANSFORM, :SCALE and :ADAPTIVE-SYNC-P, each present only when
the client asked to change it.  A disabled head carries no other keys.

TEST-P true must not modify anything and returns whether the change would be
accepted.  A compositor that cannot apply output configurations refuses with
NIL, which answers the request with failed.  The default refuses.")
  (:method (compositor changes test-p)
    (declare (ignore compositor changes test-p))
    nil))

(defvar *suppress-output-management-notify* nil
  "True while a configuration is being applied, before succeeded is sent.

Framework setters call NOTIFY-OUTPUT-MANAGEMENT-CHANGED as they change an
output.  Applying a client configuration must not emit the resulting head
changes until the configuration's succeeded event is out, so
OUTPUT-MANAGEMENT-APPLY binds this true and the protocol sends the notification
itself afterwards.")

;;; ---------------------------------------------------------------------------
;;; The global and binding a manager
;;; ---------------------------------------------------------------------------

(defun add-output-management-manager-global
    (display &key (version +output-management-version+))
  "Register zwlr_output_manager_v1 on DISPLAY and return the GLOBAL.

VERSION defaults to four.  Binding the global creates a manager and immediately
announces every current head and its modes, followed by done."
  (add-global display
              :interface "zwlr_output_manager_v1"
              :version version
              :resource-class 'zwlr-output-manager-v1
              :bind #'bind-output-manager))

(defun bind-output-manager (manager)
  "Give MANAGER its compositor, register it on its display, and send the initial state."
  (let* ((display (resource-display manager))
         (compositor (display-compositor display)))
    (setf (zwlr-output-manager-v1-compositor manager) compositor
          (display-output-managers display)
          (append (display-output-managers display) (list manager)))
    (log-message :debug "client ~D: output manager ~D bound"
                 (client-id (resource-client manager)) (resource-id manager))
    (update-output-manager manager :initial t))
  manager)

(defun live-output-managers (display)
  "DISPLAY's live output managers, dropping destroyed or stopped ones."
  (let ((live (remove-if (lambda (manager)
                           (or (resource-destroyed-p manager)
                               (zwlr-output-manager-v1-stopped-p manager)))
                         (display-output-managers display))))
    (setf (display-output-managers display) live)
    live))

(defun notify-output-management-changed (display)
  "Tell every manager bound to DISPLAY that an output changed; return NIL.

The framework calls this after any output property changed (resize, scale,
position, transform, adaptive sync, hotplug).  Each manager diffs its head
objects against the compositor's current description and sends only the
properties that changed, then a done with a fresh serial.  Does nothing while
*SUPPRESS-OUTPUT-MANAGEMENT-NOTIFY* is true."
  (unless *suppress-output-management-notify*
    (when display
      (dolist (manager (live-output-managers display))
        (update-output-manager manager))))
  nil)

;;; ---------------------------------------------------------------------------
;;; The manager's view of heads
;;; ---------------------------------------------------------------------------

(defun next-output-manager-serial (manager)
  "Give MANAGER the next 32-bit configuration serial and return it."
  (setf (zwlr-output-manager-v1-serial manager)
        (logand (1+ (zwlr-output-manager-v1-serial manager)) #xFFFFFFFF)))

(defun make-output-head-resource (manager key)
  "Allocate a head object for KEY on MANAGER, send head, and return the head."
  (let* ((client (resource-client manager))
         (head (make-resource client
                              (allocate-server-id (client-objects client))
                              (resolve-interface "zwlr_output_head_v1")
                              :version (min (resource-version manager) 4)
                              :class 'zwlr-output-head-v1
                              :destroy-function #'destroy-output-head)))
    (setf (zwlr-output-head-v1-manager head) manager
          (zwlr-output-head-v1-output head) key)
    (push head (zwlr-output-manager-v1-heads manager))
    (zwlr-output-manager-v1.head manager head)
    head))

(defun make-output-mode-resource (head mode-value)
  "Allocate and announce a mode object for MODE-VALUE on HEAD; return it.

The mode's static events (size, refresh when fixed, preferred) go out here,
once per mode object, as the protocol requires."
  (let* ((client (resource-client head))
         (mode (make-resource client
                              (allocate-server-id (client-objects client))
                              (resolve-interface "zwlr_output_mode_v1")
                              :version (min (resource-version head) 3)
                              :class 'zwlr-output-mode-v1
                              :destroy-function #'destroy-output-mode)))
    (setf (zwlr-output-mode-v1-head mode) head
          (zwlr-output-mode-v1-mode mode) mode-value)
    (zwlr-output-head-v1.mode head mode)
    (zwlr-output-mode-v1.size mode
                              (getf mode-value :width 0)
                              (getf mode-value :height 0))
    (let ((refresh (getf mode-value :refresh)))
      (when (and (integerp refresh) (plusp refresh))
        (zwlr-output-mode-v1.refresh mode refresh)))
    (when (getf mode-value :preferred-p)
      (zwlr-output-mode-v1.preferred mode))
    mode))

(defun finish-output-head (manager head)
  "Send mode finished events and head finished for HEAD and unlink it from MANAGER.

Returns true when the head was live.  The head remains a valid client id for
its release request until the client destroys it."
  (unless (or (resource-destroyed-p head)
              (zwlr-output-head-v1-finished-p head))
    (dolist (pair (zwlr-output-head-v1-modes head))
      (let ((mode (cdr pair)))
        (unless (or (resource-destroyed-p mode)
                    (zwlr-output-mode-v1-finished-p mode))
          (setf (zwlr-output-mode-v1-finished-p mode) t)
          (zwlr-output-mode-v1.finished mode))))
    (setf (zwlr-output-head-v1-modes head) nil)
    (setf (zwlr-output-head-v1-output head) nil
          (zwlr-output-head-v1-finished-p head) t)
    (zwlr-output-head-v1.finished head)
    (setf (zwlr-output-manager-v1-heads manager)
          (remove head (zwlr-output-manager-v1-heads manager) :test #'eq))
    (log-message :debug "output head ~D finished on manager ~D"
                 (resource-id head) (resource-id manager))
    t))

(defun output-head-dynamic-state (info)
  "The comparable dynamic state of INFO, in the keys this module diffs."
  (let ((enabled (not (null (getf info :enabled-p)))))
    (append (list :enabled-p enabled)
            (when enabled
              (list :current-mode (getf info :current-mode)
                    :position-x (or (getf info :position-x) 0)
                    :position-y (or (getf info :position-y) 0)
                    :transform (or (getf info :transform) 0)
                    :scale (or (getf info :scale) 1)))
            (when (member :adaptive-sync-p info)
              (list :adaptive-sync-p (and (getf info :adaptive-sync-p) t))))))

(defun sync-output-head-modes (head modes)
  "Reconcile HEAD's advertised mode objects with MODES; return true when changed.

A mode that disappeared receives finished and a mode new to the head receives a
head.mode event with its static properties.  A mode whose value is unchanged
keeps its existing object, so a client is not handed a new mode id for a state
that did not change."
  (let* ((old (zwlr-output-head-v1-modes head))
         (kept '())
         (changed nil))
    (dolist (pair old)
      (unless (member (car pair) modes :test #'equal)
        (let ((mode (cdr pair)))
          (unless (or (resource-destroyed-p mode)
                      (zwlr-output-mode-v1-finished-p mode))
            (setf (zwlr-output-mode-v1-finished-p mode) t)
            (zwlr-output-mode-v1.finished mode)))
        (setf changed t)))
    (dolist (mode-value modes)
      (let ((existing (find mode-value old :key #'car :test #'equal)))
        (if existing
            (push existing kept)
            (let ((mode (make-output-mode-resource head mode-value)))
              (push (cons mode-value mode) kept)
              (setf changed t)))))
    (setf (zwlr-output-head-v1-modes head) (nreverse kept))
    changed))

(defun send-output-head-properties (head info &key initial)
  "Send HEAD's changed properties from INFO; return true when anything changed.

INITIAL sends the once-per-object events (name, description, physical size and
the optional make/model/serial) and every dynamic property.  On later calls only
properties whose value differs from the last snapshot go out, so a change to one
property does not resend the others.  Modes are reconciled separately because a
mode object is created once and then kept."
  (let* ((modes (copy-list (getf info :modes)))
         (enabled (not (null (getf info :enabled-p))))
         (old (zwlr-output-head-v1-state head))
         (new (output-head-dynamic-state info))
         (changed (sync-output-head-modes
                   head
                   (if (and enabled (getf info :current-mode)
                            (not (member (getf info :current-mode) modes :test #'equal)))
                       (append modes (list (getf info :current-mode)))
                       modes))))
    (when initial
      (zwlr-output-head-v1.name head (or (getf info :name) ""))
      (zwlr-output-head-v1.description head (or (getf info :description) ""))
      (when (and (getf info :physical-width) (getf info :physical-height)
                 (plusp (getf info :physical-width))
                 (plusp (getf info :physical-height)))
        (zwlr-output-head-v1.physical-size head
                                           (getf info :physical-width)
                                           (getf info :physical-height))
        (setf changed t))
      (when (and (getf info :make)
                 (>= (resource-version head) 2))
        (zwlr-output-head-v1.make head (getf info :make))
        (setf changed t))
      (when (and (getf info :model)
                 (>= (resource-version head) 2))
        (zwlr-output-head-v1.model head (getf info :model))
        (setf changed t))
      (when (and (getf info :serial-number)
                 (>= (resource-version head) 2))
        (zwlr-output-head-v1.serial-number head (getf info :serial-number))
        (setf changed t)))
    (unless (and (not initial) (equal old new))
      (let ((old-enabled (getf old :enabled-p)))
        (when (or initial (not (eq old-enabled enabled)))
          (zwlr-output-head-v1.enabled head (if enabled 1 0))
          (setf changed t)))
      (when enabled
        (let ((current (getf new :current-mode)))
          (when (and current
                     (or initial (not (equal (getf old :current-mode) current))))
            (let ((pair (find current (zwlr-output-head-v1-modes head)
                              :key #'car :test #'equal)))
              (when pair
                (zwlr-output-head-v1.current-mode head (cdr pair))
                (setf changed t)))))
        (let ((x (getf new :position-x))
              (y (getf new :position-y)))
          (when (or initial
                    (not (and (eql x (getf old :position-x))
                              (eql y (getf old :position-y)))))
            (zwlr-output-head-v1.position head x y)
            (setf changed t)))
        (let ((transform (getf new :transform)))
          (when (or initial (not (eql transform (getf old :transform))))
            (zwlr-output-head-v1.transform head transform)
            (setf changed t)))
        (let ((scale (getf new :scale)))
          (when (or initial (not (equal scale (getf old :scale))))
            (zwlr-output-head-v1.scale head scale)
            (setf changed t))))
      (when (member :adaptive-sync-p new)
        (let ((sync (getf new :adaptive-sync-p)))
          (when (or initial (not (eq sync (getf old :adaptive-sync-p))))
            (zwlr-output-head-v1.adaptive-sync
             head
             (if sync
                 +zwlr-output-head-v1-adaptive-sync-state-enabled+
                 +zwlr-output-head-v1-adaptive-sync-state-disabled+))
            (setf changed t))))
      (setf (zwlr-output-head-v1-state head) new))
    (when initial
      (setf (zwlr-output-head-v1-state head) new))
    changed))

(defun update-output-manager (manager &key initial)
  "Bring MANAGER's heads in line with its compositor; return true when done was sent.

New heads are introduced with manager.head and their full properties, missing
heads finish, changed heads send only their changed events, and one manager.done
with a fresh serial closes the batch.  A call that changes nothing sends no done."
  (when (or (resource-destroyed-p manager)
            (zwlr-output-manager-v1-stopped-p manager))
    (return-from update-output-manager nil))
  (let* ((compositor (zwlr-output-manager-v1-compositor manager))
         (keys (and compositor (output-management-heads compositor)))
         (old-heads (copy-list (zwlr-output-manager-v1-heads manager)))
         (ordered '())
         (changed (not (null initial))))
    (dolist (head old-heads)
      (unless (member (zwlr-output-head-v1-output head) keys :test #'eq)
        (finish-output-head manager head)
        (setf changed t)))
    (dolist (key keys)
      (let* ((head (find key old-heads :key #'zwlr-output-head-v1-output :test #'eq))
             (new-p (null head)))
        (unless head
          (setf head (make-output-head-resource manager key)))
        (push head ordered)
        (let ((info (and compositor (output-management-head-info compositor key))))
          (when (and info
                     (send-output-head-properties head info :initial new-p))
            (setf changed t)))))
    (setf (zwlr-output-manager-v1-heads manager) (nreverse ordered))
    (when changed
      (let ((serial (next-output-manager-serial manager)))
        (zwlr-output-manager-v1.done manager serial)
        (log-message :debug "output manager ~D: done (serial ~D)"
                     (resource-id manager) serial)))
    changed))

;;; ---------------------------------------------------------------------------
;;; Manager requests and destruction
;;; ---------------------------------------------------------------------------

(defmethod zwlr-output-manager-v1.create-configuration
    ((manager zwlr-output-manager-v1) serial)
  "Create a configuration for SERIAL and return it.

The serial is checked when apply or test arrives: an output change in between
makes the configuration stale and it is answered with cancelled, as the protocol
allows, rather than applying changes based on an outdated snapshot."
  (let* ((client (resource-client manager))
         (config (allocate-resource client
                                    (resolve-interface "zwlr_output_configuration_v1")
                                    :version (resource-version manager)
                                    :class 'zwlr-output-configuration-v1
                                    :destroy-function #'destroy-output-configuration)))
    (setf (zwlr-output-configuration-v1-manager config) manager
          (zwlr-output-configuration-v1-compositor config)
          (zwlr-output-manager-v1-compositor manager)
          (zwlr-output-configuration-v1-serial config) serial)
    (log-message :debug "client ~D: output configuration ~D for serial ~D"
                 (client-id client) (resource-id config) serial)
    config))

(defmethod zwlr-output-manager-v1.stop ((manager zwlr-output-manager-v1))
  "Send finished and destroy MANAGER; existing head objects become inert."
  (unless (zwlr-output-manager-v1-stopped-p manager)
    (setf (zwlr-output-manager-v1-stopped-p manager) t)
    (unless (resource-destroyed-p manager)
      (zwlr-output-manager-v1.finished manager))
    (destroy-resource manager))
  nil)

(defun destroy-output-manager (manager)
  "MANAGER's id is gone: unlink it and make its head/mode resources inert."
  (let ((display (resource-display manager)))
    (when display
      (setf (display-output-managers display)
            (remove manager (display-output-managers display) :test #'eq))))
  (dolist (head (zwlr-output-manager-v1-heads manager))
    (unless (resource-destroyed-p head)
      (setf (zwlr-output-head-v1-manager head) nil
            (zwlr-output-head-v1-output head) nil
            (zwlr-output-head-v1-finished-p head) t)
      (dolist (pair (zwlr-output-head-v1-modes head))
        (let ((mode (cdr pair)))
          (unless (resource-destroyed-p mode)
            (setf (zwlr-output-mode-v1-finished-p mode) t
                  (zwlr-output-mode-v1-head mode) nil))))))
  (setf (zwlr-output-manager-v1-heads manager) nil)
  nil)

;;; ---------------------------------------------------------------------------
;;; Head and mode requests and destruction
;;; ---------------------------------------------------------------------------

(defmethod zwlr-output-head-v1.release ((head zwlr-output-head-v1))
  "Release HEAD; its mode objects, if any, outlive it until their clients release them."
  (destroy-resource head))

(defun destroy-output-head (head)
  "HEAD's id is gone: unlink it from its manager and detach its mode objects."
  (let ((manager (zwlr-output-head-v1-manager head)))
    (when manager
      (setf (zwlr-output-manager-v1-heads manager)
            (remove head (zwlr-output-manager-v1-heads manager) :test #'eq))
      (setf (zwlr-output-head-v1-manager head) nil)))
  (dolist (pair (zwlr-output-head-v1-modes head))
    (let ((mode (cdr pair)))
      (unless (resource-destroyed-p mode)
        (setf (zwlr-output-mode-v1-head mode) nil))))
  (setf (zwlr-output-head-v1-modes head) nil
        (zwlr-output-head-v1-output head) nil
        (zwlr-output-head-v1-finished-p head) t)
  nil)

(defmethod zwlr-output-mode-v1.release ((mode zwlr-output-mode-v1))
  "Release MODE; the head it belonged to is unaffected."
  (destroy-resource mode))

(defun destroy-output-mode (mode)
  "MODE's id is gone: unlink it from its head's mode list."
  (let ((head (zwlr-output-mode-v1-head mode)))
    (when head
      (setf (zwlr-output-head-v1-modes head)
            (remove mode (zwlr-output-head-v1-modes head)
                    :key #'cdr :test #'eq))))
  (setf (zwlr-output-mode-v1-head mode) nil)
  nil)

;;; ---------------------------------------------------------------------------
;;; Configurations
;;; ---------------------------------------------------------------------------

(defun configuration-head-entry (config head)
  "The entry in CONFIG's head list for HEAD, or NIL."
  (find head (zwlr-output-configuration-v1-heads config)
        :key #'car :test #'eq))

(defun check-configuration-used (config)
  "Signal `already_used' on CONFIG when apply or test already answered it."
  (when (zwlr-output-configuration-v1-used-p config)
    (protocol-error (resource-client config) (resource-id config)
                    +zwlr-output-configuration-v1-error-already-used+
                    "this output configuration has already been applied or tested")))

(defun validate-configuration-head (config head)
  "Check that HEAD is a live head of CONFIG's manager from the same client."
  (let ((client (resource-client config))
        (manager (zwlr-output-configuration-v1-manager config)))
    (unless (and (typep head 'zwlr-output-head-v1)
                 (eq client (resource-client head))
                 (eq manager (zwlr-output-head-v1-manager head))
                 (not (zwlr-output-head-v1-finished-p head))
                 (not (resource-destroyed-p head)))
      (protocol-error client (resource-id config) +error-invalid-object+
                      "the configuration needs a live head from its manager"))))

(defun add-configuration-head (config head value)
  "Record HEAD as configured in CONFIG with VALUE and return VALUE."
  (let ((entry (configuration-head-entry config head)))
    (when entry
      (protocol-error (resource-client config) (resource-id config)
                      +zwlr-output-configuration-v1-error-already-configured-head+
                      "head ~D is already configured" (resource-id head)))
    (setf (zwlr-output-configuration-v1-heads config)
          (append (zwlr-output-configuration-v1-heads config)
                  (list (cons head value))))
    value))

(defmethod zwlr-output-configuration-v1.enable-head
    ((config zwlr-output-configuration-v1) head)
  "Create and return the configuration head for HEAD on CONFIG."
  (check-configuration-used config)
  (validate-configuration-head config head)
  (let ((client (resource-client config))
        (configuration-head
          (allocate-resource
           (resource-client config)
           (resolve-interface "zwlr_output_configuration_head_v1")
           :version (min (resource-version config) 4)
           :class 'zwlr-output-configuration-head-v1)))
    (setf (zwlr-output-configuration-head-v1-configuration configuration-head) config
          (zwlr-output-configuration-head-v1-head configuration-head) head)
    (add-configuration-head config head configuration-head)
    (log-message :debug "client ~D: configuration ~D enables head ~D"
                 (client-id client) (resource-id config) (resource-id head))
    configuration-head))

(defmethod zwlr-output-configuration-v1.disable-head
    ((config zwlr-output-configuration-v1) head)
  "Mark HEAD disabled in CONFIG; return NIL."
  (check-configuration-used config)
  (validate-configuration-head config head)
  (add-configuration-head config head :disabled)
  (log-message :debug "client ~D: configuration ~D disables head ~D"
               (client-id (resource-client config))
               (resource-id config) (resource-id head))
  nil)

(defun configuration-change-plist (entry)
  "Turn one configuration head ENTRY into the plist handed to the compositor."
  (let* ((head (car entry))
         (value (cdr entry))
         (key (zwlr-output-head-v1-output head)))
    (if (eq value :disabled)
        (list :head key :enabled-p nil)
        (let ((change (list :head key :enabled-p t)))
          (when (zwlr-output-configuration-head-v1-mode-set-p value)
            (setf (getf change :mode)
                  (copy-list (zwlr-output-configuration-head-v1-mode value))))
          (when (zwlr-output-configuration-head-v1-position-set-p value)
            (setf (getf change :position)
                  (copy-list (zwlr-output-configuration-head-v1-position value))))
          (when (zwlr-output-configuration-head-v1-transform-set-p value)
            (setf (getf change :transform)
                  (zwlr-output-configuration-head-v1-transform value)))
          (when (zwlr-output-configuration-head-v1-scale-set-p value)
            (setf (getf change :scale)
                  (zwlr-output-configuration-head-v1-scale value)))
          (when (zwlr-output-configuration-head-v1-adaptive-sync-set-p value)
            (setf (getf change :adaptive-sync-p)
                  (zwlr-output-configuration-head-v1-adaptive-sync-p value)))
          change))))

(defun configuration-plan (config)
  "Build the compositor change list for CONFIG, or :STALE when it is outdated.

The manager's serial and its current live heads are checked first; a head that
disappeared or a new head created after the configuration was made bumps the
serial, which makes the client's snapshot outdated.  The empty list is a valid
plan (a compositor with no heads), which is why staleness is a distinct
sentinel."
  (let ((manager (zwlr-output-configuration-v1-manager config))
        (compositor (zwlr-output-configuration-v1-compositor config)))
    (declare (ignore compositor))
    (unless (and manager
                 (not (resource-destroyed-p manager))
                 (not (zwlr-output-manager-v1-stopped-p manager))
                 (eql (zwlr-output-configuration-v1-serial config)
                      (zwlr-output-manager-v1-serial manager)))
      (return-from configuration-plan :stale))
    ;; Every current head must be named: omitting one is unconfigured_head.
    (dolist (head (zwlr-output-manager-v1-heads manager))
      (unless (and (not (resource-destroyed-p head))
                   (not (zwlr-output-head-v1-finished-p head))
                   (configuration-head-entry config head))
        (if (or (resource-destroyed-p head)
                (zwlr-output-head-v1-finished-p head))
            (return-from configuration-plan :stale)
            (protocol-error (resource-client config) (resource-id config)
                            +zwlr-output-configuration-v1-error-unconfigured-head+
                            "head ~D was not configured" (resource-id head)))))
    ;; A configured head that has gone away also makes the snapshot stale.
    (dolist (entry (zwlr-output-configuration-v1-heads config))
      (let ((head (car entry)))
        (when (or (resource-destroyed-p head)
                  (zwlr-output-head-v1-finished-p head))
          (return-from configuration-plan :stale))))
    (mapcar #'configuration-change-plist
            (zwlr-output-configuration-v1-heads config))))

(defun run-output-configuration (config test-p)
  "Validate or apply CONFIG and send exactly one answer; return the answer keyword."
  (check-configuration-used config)
  (let ((plan (configuration-plan config))
        (client (resource-client config))
        (compositor (zwlr-output-configuration-v1-compositor config)))
    (setf (zwlr-output-configuration-v1-used-p config) t)
    (cond
      ((eq plan :stale)
       (zwlr-output-configuration-v1.cancelled config)
       (log-message :debug "client ~D: output configuration ~D cancelled (stale)"
                    (client-id client) (resource-id config))
       :cancelled)
      (test-p
       (if (and compositor (output-management-apply compositor plan t))
           (progn (zwlr-output-configuration-v1.succeeded config) :succeeded)
           (progn (zwlr-output-configuration-v1.failed config) :failed)))
      (t
       (let ((ok (and compositor
                      (let ((*suppress-output-management-notify* t))
                        (output-management-apply compositor plan nil)))))
         (if ok
             (progn
               (zwlr-output-configuration-v1.succeeded config)
               (notify-output-management-changed (resource-display config))
               (log-message :info "client ~D: applied output configuration ~D"
                            (client-id client) (resource-id config))
               :succeeded)
             (progn
               (zwlr-output-configuration-v1.failed config)
               (log-message :info "client ~D: output configuration ~D failed"
                            (client-id client) (resource-id config))
               :failed)))))))

(defmethod zwlr-output-configuration-v1.apply ((config zwlr-output-configuration-v1))
  "Apply CONFIG and answer succeeded, failed or cancelled; return the keyword."
  (run-output-configuration config nil))

(defmethod zwlr-output-configuration-v1.test ((config zwlr-output-configuration-v1))
  "Test CONFIG without changing outputs and answer succeeded, failed or cancelled."
  (run-output-configuration config t))

(defmethod zwlr-output-configuration-v1.destroy ((config zwlr-output-configuration-v1))
  "Destroy CONFIG and every configuration head object made through it."
  (destroy-resource config))

(defun destroy-output-configuration (config)
  "CONFIG's id is gone: destroy the configuration head objects it owns."
  (dolist (entry (zwlr-output-configuration-v1-heads config))
    (let ((value (cdr entry)))
      (unless (or (eq value :disabled)
                  (null value)
                  (resource-destroyed-p value))
        (destroy-resource value))))
  (setf (zwlr-output-configuration-v1-heads config) nil)
  nil)

;;; ---------------------------------------------------------------------------
;;; Configuration head requests
;;; ---------------------------------------------------------------------------

(defun configuration-head-mutable-p (head)
  "True when HEAD's configuration has not been applied or tested yet."
  (let ((config (zwlr-output-configuration-head-v1-configuration head)))
    (or (null config)
        (not (zwlr-output-configuration-v1-used-p config)))))

(defun check-property-once (head accessor property-name)
  "Signal `already_set' on HEAD when its property has already been set."
  (when (funcall accessor head)
    (protocol-error (resource-client head) (resource-id head)
                    +zwlr-output-configuration-head-v1-error-already-set+
                    "~A has already been set" property-name)))

(defmethod zwlr-output-configuration-head-v1.set-mode
    ((head zwlr-output-configuration-head-v1) mode)
  "Choose MODE for HEAD, refusing a repeated mode property or a foreign mode."
  (unless (configuration-head-mutable-p head)
    (return-from zwlr-output-configuration-head-v1.set-mode nil))
  (check-property-once head
                       #'zwlr-output-configuration-head-v1-mode-set-p "mode")
  (let ((client (resource-client head)))
    (unless (and (typep mode 'zwlr-output-mode-v1)
                 (eq client (resource-client mode)))
      (protocol-error client (resource-id head) +error-invalid-object+
                      "set_mode needs a zwlr_output_mode_v1 from this connection"))
    (unless (and (not (resource-destroyed-p mode))
                 (not (zwlr-output-mode-v1-finished-p mode))
                 (eq (zwlr-output-configuration-head-v1-head head)
                     (zwlr-output-mode-v1-head mode)))
      (protocol-error client (resource-id head)
                      +zwlr-output-configuration-head-v1-error-invalid-mode+
                      "mode ~D does not belong to this head" (resource-id mode)))
    (setf (zwlr-output-configuration-head-v1-mode-set-p head) t
          (zwlr-output-configuration-head-v1-mode head)
          (copy-list (zwlr-output-mode-v1-mode mode))))
  nil)

(defmethod zwlr-output-configuration-head-v1.set-custom-mode
    ((head zwlr-output-configuration-head-v1) width height refresh)
  "Choose a custom WIDTH x HEIGHT mode at REFRESH mHz (zero meaning unspecified)."
  (unless (configuration-head-mutable-p head)
    (return-from zwlr-output-configuration-head-v1.set-custom-mode nil))
  (check-property-once head
                       #'zwlr-output-configuration-head-v1-mode-set-p "mode")
  (when (or (<= width 0) (<= height 0) (< refresh 0))
    (protocol-error (resource-client head) (resource-id head)
                    +zwlr-output-configuration-head-v1-error-invalid-custom-mode+
                    "custom mode ~Dx~D@~D is not valid" width height refresh))
  (setf (zwlr-output-configuration-head-v1-mode-set-p head) t
        (zwlr-output-configuration-head-v1-mode head)
        (list :width width :height height
              :refresh (and (plusp refresh) refresh)
              :preferred-p nil))
  nil)

(defmethod zwlr-output-configuration-head-v1.set-position
    ((head zwlr-output-configuration-head-v1) x y)
  "Set HEAD's requested output position to (X, Y)."
  (unless (configuration-head-mutable-p head)
    (return-from zwlr-output-configuration-head-v1.set-position nil))
  (check-property-once head
                       #'zwlr-output-configuration-head-v1-position-set-p "position")
  (setf (zwlr-output-configuration-head-v1-position-set-p head) t
        (zwlr-output-configuration-head-v1-position head) (list x y))
  nil)

(defmethod zwlr-output-configuration-head-v1.set-transform
    ((head zwlr-output-configuration-head-v1) transform)
  "Set HEAD's requested wl_output.transform, refusing a value outside 0..7."
  (unless (configuration-head-mutable-p head)
    (return-from zwlr-output-configuration-head-v1.set-transform nil))
  (check-property-once head
                       #'zwlr-output-configuration-head-v1-transform-set-p "transform")
  (unless (<= 0 transform 7)
    (protocol-error (resource-client head) (resource-id head)
                    +zwlr-output-configuration-head-v1-error-invalid-transform+
                    "transform ~D is not a wl_output.transform value" transform))
  (setf (zwlr-output-configuration-head-v1-transform-set-p head) t
        (zwlr-output-configuration-head-v1-transform head) transform)
  nil)

(defmethod zwlr-output-configuration-head-v1.set-scale
    ((head zwlr-output-configuration-head-v1) scale)
  "Set HEAD's requested positive fixed-point scale."
  (unless (configuration-head-mutable-p head)
    (return-from zwlr-output-configuration-head-v1.set-scale nil))
  (check-property-once head
                       #'zwlr-output-configuration-head-v1-scale-set-p "scale")
  (unless (and (realp scale) (plusp scale))
    (protocol-error (resource-client head) (resource-id head)
                    +zwlr-output-configuration-head-v1-error-invalid-scale+
                    "scale ~S must be a positive number" scale))
  (setf (zwlr-output-configuration-head-v1-scale-set-p head) t
        (zwlr-output-configuration-head-v1-scale head) scale)
  nil)

(defmethod zwlr-output-configuration-head-v1.set-adaptive-sync
    ((head zwlr-output-configuration-head-v1) state)
  "Set HEAD's requested adaptive sync state, accepting only disabled or enabled."
  (unless (configuration-head-mutable-p head)
    (return-from zwlr-output-configuration-head-v1.set-adaptive-sync nil))
  (check-property-once
   head #'zwlr-output-configuration-head-v1-adaptive-sync-set-p "adaptive sync")
  (unless (or (= state +zwlr-output-head-v1-adaptive-sync-state-disabled+)
              (= state +zwlr-output-head-v1-adaptive-sync-state-enabled+))
    (protocol-error
     (resource-client head) (resource-id head)
     +zwlr-output-configuration-head-v1-error-invalid-adaptive-sync-state+
     "adaptive sync state ~D is neither disabled nor enabled" state))
  (setf (zwlr-output-configuration-head-v1-adaptive-sync-set-p head) t
        (zwlr-output-configuration-head-v1-adaptive-sync-p head)
        (= state +zwlr-output-head-v1-adaptive-sync-state-enabled+))
  nil)
