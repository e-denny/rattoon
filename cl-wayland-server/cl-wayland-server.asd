;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defsystem "cl-wayland-server"
  :description "Wayland server: socket, clients, globals and resource lifecycle.
Not a libwayland-server binding: the wire format and the object model are ours."
  :license "GPL-3.0-or-later"
  :version "0.0.1"
  ;; The generated WAYLAND package supplies the request and event generic
  ;; functions this system specialises, so the protocol system is a hard
  ;; dependency (docs/protocol-layer.md §4.3).
  :depends-on ("cl-wayland-core" "cl-wayland-protocols")
  :serial t
  :components ((:file "src/package")
               ;; OBJECTS holds the classes and the security-context record that
               ;; the logging and condition policy reads; it depends on neither.
               (:file "src/objects")
               (:file "src/conditions")
               (:file "src/socket")
               (:file "src/resource")
               (:file "src/messages")
               (:file "src/client")
               ;; Globals come before the security-context module, whose bind
               ;; function registers a global, and before DISPLAY, whose close
               ;; stops the display-owned security-context listeners.  DISPLAY
               ;; itself only needs the classes and client teardown.
               (:file "src/global")
               (:file "src/security-context")
               (:file "src/display")
               ;; Text-input focus follows the seat's keyboard focus and its
               ;; version-2 cursor rectangle is applied at wl_surface.commit, so
               ;; the state machine is loaded before SURFACE and SEAT.
               (:file "src/text-input")
               (:file "src/shm")
               (:file "src/surface")
               ;; The input-method contexts are linked to text inputs by the
               ;; framework; the protocol objects only need the surface role
               ;; hooks and the keyboard resource class.
               (:file "src/input-method")
               (:file "src/subcompositor")
               (:file "src/region")
               (:file "src/xdg-shell")
               ;; Paper tablets and their pads: tablet-v2 resources belong to the
               ;; seat, and cursor-shape devices for their tools link to the tool
               ;; objects this file defines.
               (:file "src/tablet")
               (:file "src/xdg-decoration")
               (:file "src/xdg-toplevel-tag")
               (:file "src/content-type")
               (:file "src/layer-shell")
               (:file "src/idle-inhibit")
               (:file "src/keyboard-shortcuts-inhibit")
               (:file "src/xdg-output")
               (:file "src/presentation-time")
               (:file "src/viewporter")
               (:file "src/fractional-scale")
               (:file "src/wlr-screencopy")
               (:file "src/output-management")
               (:file "src/xdg-activation")
               (:file "src/foreign-toplevel")
               (:file "src/session-lock")
               (:file "src/surface-teardown")
               (:file "src/cursor-shape")
               (:file "src/color-management")
               (:file "src/tearing-control")
               (:file "src/background-effect")
               (:file "src/sync-drm")
               ;; DRM lease protocol: one lease device per DRM node, connectors
               ;; offered for lease, the request and lease objects.  The DRM calls
               ;; sit behind a backend contract like SYNC-DRM's.
               (:file "src/drm-lease")
               ;; A lock or confinement over the seat's pointer focus and position,
               ;; and relative motion sharing the pointer's focus.  Before SEAT,
               ;; whose focus and motion paths call in to them.
               (:file "src/pointer-constraints")
               (:file "src/relative-pointer")
               (:file "src/pointer-gestures")
               (:file "src/seat")
               (:file "src/primary-selection")
               (:file "src/events")
               (:file "src/data-device")
               (:file "src/data-control")
               (:file "src/registry")
               (:file "src/dispatch")
               (:file "src/demo")))

(defsystem "cl-wayland-server/demo"
  :description "wayland-server-demo: a Lisp server that wayland-info can talk to
(the phase-1 demo).  Run from source with
  sbcl ... --eval '(wayland.server.demo:toplevel)'
or build it with (asdf:make :cl-wayland-server/demo)."
  :license "GPL-3.0-or-later"
  :version "0.0.1"
  :depends-on ("cl-wayland-server")
  :build-operation program-op
  :build-pathname "wayland-server-demo"
  :entry-point "wayland.server.demo:toplevel"
  :components ((:file "demo/server-demo")))
