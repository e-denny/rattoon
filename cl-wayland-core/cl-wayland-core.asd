;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defsystem "cl-wayland-core"
  :description "Wayland wire format, protocol schema and reactor: a replacement
for libwayland, written from the socket up."
  :license "GPL-3.0-or-later"
  :version "0.0.1"
  ;; CFFI is for libc: sockets, sendmsg/recvmsg, memfd.  It never touches
  ;; libwayland or wlroots (D1).  bordeaux-threads is the portable thread and
  ;; lock layer (D346); it is not libwayland or wlroots either.
  :depends-on ("cffi" "bordeaux-threads")
  :serial t
  :components ((:module "src"
                :serial t
                :components ((:file "packages")
                             (:file "ffi-util")
                             (:file "wire")
                             (:file "object")
                             (:file "io")
                             (:file "epoll")
                             (:file "reactor")
                             (:file "thread")
                             (:file "schema")
                             (:file "codegen")))))
