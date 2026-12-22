;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The headless backend: the memory target and the two constructors that ask the
;;;; compositor core for one (docs/memory-and-rendering.md §8.1).
;;;;
;;;; The shared mechanism lives in CF.COMPOSITOR.  This file is the adapter that
;;;; supplies its memory target: the target a test reads back, a configuration check
;;;; draws into without a display, and a headless session presents as nothing.  A
;;;; backend with a screen installs the frame hooks instead and never comes here.

(in-package #:cf.backend.headless)

(defun make-headless-compositor (&key (width 256) (height 256) (scale 1)
                                      (display-name (uiop:getenv "WAYLAND_DISPLAY"))
                                      (runtime-dir (uiop:getenv "XDG_RUNTIME_DIR"))
                                      (background #xFF000000)
                                      (reactor nil)
                                      (renderer nil)
                                      (scanout-formats nil)
                                      (scanout-device nil)
                                      (main-device nil)
                                      (compositor-class 'cf.compositor:compositor))
  "A compositor core whose first output draws into an in-memory target.

WIDTH and HEIGHT are the output's layout size in layout coordinates, SCALE is device
pixels per layout coordinate, and the target is WIDTH x SCALE by HEIGHT x SCALE device
pixels.  The remaining arguments are CF.COMPOSITOR:MAKE-COMPOSITOR's, with the first
output's target forced to a renderer-allocated memory target and its wl_output name
\"HEADLESS-1\".  Returns the compositor."
  (cf.compositor:make-compositor
   :width width :height height :scale scale
   :target t
   :output-name "HEADLESS-1"
   :output-description "cl-compositor-framework headless output"
   :display-name display-name
   :runtime-dir runtime-dir
   :background background
   :reactor reactor
   :renderer renderer
   :scanout-formats scanout-formats
   :scanout-device scanout-device
   :main-device main-device
   :compositor-class compositor-class))

(defun make-headless-output (compositor &key (name "HEADLESS-1")
                                           (description
                                            "cl-compositor-framework headless output")
                                           (x 0) (y 0) width height (scale 1)
                                           (primary-p nil)
                                           (color-description nil)
                                           (adaptive-sync-p nil)
                                           (physical-width 0) (physical-height 0)
                                           (transform 0) (refresh 60000))
  "Make one memory-target output on COMPOSITOR, announce it, and return it.

NAME, DESCRIPTION, X, Y, WIDTH, HEIGHT, SCALE and the remaining keywords are
CF.COMPOSITOR:MAKE-OUTPUT's; the target is always a renderer-allocated memory target
of the output's device size.  Use MAKE-OUTPUT directly for a backend target or for an
output whose frames a backend prepares."
  (cf.compositor:make-output
   compositor
   :name name :description description
   :x x :y y :width width :height height :scale scale
   :target t
   :primary-p primary-p
   :color-description color-description
   :adaptive-sync-p adaptive-sync-p
   :physical-width physical-width :physical-height physical-height
   :transform transform :refresh refresh))
