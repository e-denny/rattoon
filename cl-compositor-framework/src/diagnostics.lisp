;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; State dump: one readable snapshot of a compositor for a bug report, an
;;;; interactive session or a crash report.

(in-package #:cf.backend.headless)

(defun dump-state (compositor &optional (stream *standard-output*))
  "Write a readable snapshot of COMPOSITOR's display, outputs and surfaces.

The display's clients, resources and globals come from the server; the outputs
add their layout geometry and scale, and the surface count is the scene's client
view.  Nothing is mutated.  Returns COMPOSITOR."
  (format stream "compositor: ~A~%" (type-of compositor))
  (let ((display (compositor-display compositor)))
    (when display
      (srv:dump-display-state display stream)))
  (let ((outputs (compositor-outputs compositor)))
    (format stream "outputs: ~D~%" (length outputs))
    (dolist (output outputs)
      (format stream "  output ~A: ~Dx~D at ~D,~D scale ~A~A~%"
              (output-name output) (output-width output) (output-height output)
              (output-x output) (output-y output) (output-scale output)
              (if (output-primary-p output) " primary" ""))))
  (format stream "surfaces: ~D~%" (length (compositor-surfaces compositor)))
  compositor)
