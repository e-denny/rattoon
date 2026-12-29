;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; xdg_toplevel_tag_v1 on the server side: xdg_toplevel_tag_manager_v1.
;;;;
;;;; A client may name a toplevel with a stable, untranslated tag and a
;;;; human-readable description.  The protocol has no events and no reply: the
;;;; tag is advisory metadata a compositor may show or use to match a window rule
;;;; across restarts.  Both strings live on the xdg_toplevel, because the window
;;;; outlives any manager and a rule may read them long after the request arrived.

(in-package #:wayland.server)

(defconstant +xdg-toplevel-tag-version+ 1
  "The only xdg_toplevel_tag_manager_v1 version there has been.")

;;; ---------------------------------------------------------------------------
;;; The global
;;; ---------------------------------------------------------------------------

(defun add-xdg-toplevel-tag-manager-global
    (display &key (version +xdg-toplevel-tag-version+))
  "Register xdg_toplevel_tag_manager_v1 on DISPLAY and return the GLOBAL.

VERSION is the version advertised, which is 1.  The global carries no initial
events; binding it lets a client set a tag and description on its toplevels."
  (add-global display
              :interface "xdg_toplevel_tag_manager_v1"
              :version version
              :resource-class 'xdg-toplevel-tag-manager-v1))

;;; ---------------------------------------------------------------------------
;;; The manager
;;; ---------------------------------------------------------------------------

(defmethod xdg-toplevel-tag-manager-v1.destroy
    ((manager xdg-toplevel-tag-manager-v1))
  "Destroy MANAGER; the tags it set on toplevels stay, as the spec says."
  (destroy-resource manager))

(defun check-tagged-toplevel (manager toplevel what)
  "Return TOPLEVEL after checking it belongs to MANAGER's client and is live.

WHAT names the request for the protocol error message.  A destroyed toplevel has
no metadata left to change, so it is invalid_object here rather than silently
accepted."
  (let ((client (resource-client manager)))
    (unless (and (typep toplevel 'xdg-toplevel)
                 (eq client (resource-client toplevel))
                 (not (resource-destroyed-p toplevel)))
      (protocol-error client (resource-id manager) +error-invalid-object+
                      "~A needs a live xdg_toplevel from this connection" what)))
  toplevel)

(defmethod xdg-toplevel-tag-manager-v1.set-toplevel-tag
    ((manager xdg-toplevel-tag-manager-v1) toplevel tag)
  "Record TAG on TOPLEVEL and return NIL.

TAG is the untranslated string a rule can match; an empty string is kept as the
client wrote it rather than turned into NIL."
  (check-tagged-toplevel manager toplevel "set_toplevel_tag")
  (setf (xdg-toplevel-tag toplevel) tag)
  nil)

(defmethod xdg-toplevel-tag-manager-v1.set-toplevel-description
    ((manager xdg-toplevel-tag-manager-v1) toplevel description)
  "Record DESCRIPTION on TOPLEVEL and return NIL."
  (check-tagged-toplevel manager toplevel "set_toplevel_description")
  (setf (xdg-toplevel-description toplevel) description)
  nil)
