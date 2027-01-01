;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; State dump: one readable snapshot of a compositor for a bug report, an
;;;; interactive session or a crash report.

(in-package #:cf.compositor)

(defun dump-mailbox-line (stream label stats)
  "Write one mailbox stats plist's depth, high-water and counters to STREAM."
  (when stats
    (format stream "      ~A depth ~D/~D high-water ~D coalesced ~D dropped ~D~%"
            label (or (getf stats :depth) 0) (or (getf stats :capacity) 0)
            (or (getf stats :high-water) 0) (or (getf stats :coalesced) 0)
            (or (getf stats :dropped) 0)))
  nil)

(defun dump-worker-diagnostics (compositor stream)
  "Write the thread registry and per-worker stats for COMPOSITOR to STREAM.

Input drivers and KMS cards are read from their lock-protected registries and
main-owned statistics, never by blocking on a worker request, so a stalled or
dead worker still produces a line that names its liveness, mailbox depth and
high-water mark, coalesced/dropped counters and latencies (D350)."
  (thread:dump-thread-registry stream)
  (format stream "workers:~%")
  (let ((drivers (li:list-input-drivers-for-compositor compositor))
        (cards (drm:list-kms-cards)))
    (if (and (null drivers) (null cards))
        (format stream "  none~%")
        (progn
          (dolist (driver drivers)
            (let ((stats (li:input-driver-statistics driver)))
              (format stream
                      "  input ~D threaded ~A worker ~A ~A~@[ beat ~,3Fs~] suspended ~A~%"
                      (getf stats :id) (getf stats :threaded-p)
                      (or (getf stats :worker) "none")
                      (if (getf stats :worker-alive-p) "alive" "exited")
                      (getf stats :worker-liveness)
                      (getf stats :suspended))
              (dump-mailbox-line stream "inbox" (getf stats :inbox))
              (dump-mailbox-line stream "outbox" (getf stats :outbox))
              (format stream
                      "      event-to-apply ~,3Fs max ~,3Fs coalesced ~D dropped ~D events ~D keys ~D motions ~D buttons ~D~%"
                      (or (getf stats :event-to-apply-latency) 0d0)
                      (or (getf stats :max-event-to-apply-latency) 0d0)
                      (or (getf stats :coalesced) 0)
                      (or (getf stats :dropped) 0)
                      (or (getf stats :events) 0)
                      (or (getf stats :keys) 0)
                      (or (getf stats :motions) 0)
                      (or (getf stats :buttons) 0))
              (when (getf stats :worker-failure)
                (format stream "      failure: ~A~%" (getf stats :worker-failure)))))
          (dolist (card cards)
            (let ((stats (drm:kms-card-statistics card)))
              (format stream
                      "  kms ~A worker ~A ~A~@[ beat ~,3Fs~] fallback ~A~%"
                      (drm:kms-card-name card)
                      (or (getf stats :worker) "none")
                      (if (getf stats :worker-alive-p) "alive" "exited")
                      (getf stats :worker-liveness)
                      (getf stats :fallback))
              (dump-mailbox-line stream "inbox" (getf stats :inbox))
              (dump-mailbox-line stream "outbox" (getf stats :outbox))
              (format stream
                      "      event-to-apply ~,3Fs max ~,3Fs flip-queue ~,3Fs max ~,3Fs motion-to-plane ~,3Fs max ~,3Fs~%"
                      (or (getf stats :event-to-apply-latency) 0d0)
                      (or (getf stats :max-event-to-apply-latency) 0d0)
                      (or (getf stats :flip-queue-latency) 0d0)
                      (or (getf stats :max-flip-queue-latency) 0d0)
                      (or (getf stats :motion-to-cursor-plane-latency) 0d0)
                      (or (getf stats :max-motion-to-cursor-plane-latency) 0d0))
              (format stream
                      "      inbox high-water ~D coalesced ~D dropped ~D; outbox high-water ~D dropped ~D; flip queue ~D/~D buffers ~D~%"
                      (or (getf stats :mailbox-high-water) 0)
                      (or (getf stats :coalesced) 0)
                      (or (getf stats :dropped) 0)
                      (or (getf stats :outbox-high-water) 0)
                      (or (getf stats :outbox-dropped) 0)
                      (or (getf stats :flip-queue-depth) 0)
                      (or (getf stats :flip-queue-high-water) 0)
                      (or (getf stats :buffer-references) 0))
              (when (getf stats :worker-failure)
                (format stream "      failure: ~A~%" (getf stats :worker-failure))))))))
  nil)

(defun dump-state (compositor &optional (stream *standard-output*))
  "Write a readable snapshot of COMPOSITOR's display, outputs, surfaces and threads.

The display's clients, resources and globals come from the server; the outputs
add their layout geometry and scale, the surface count is the scene's client
view, and DUMP-WORKER-DIAGNOSTICS adds the thread registry with per-worker
liveness, mailboxes, counters and latencies.  Nothing is mutated and no worker
request is sent.  Returns COMPOSITOR."
  (format stream "compositor: ~A~%" (type-of compositor))
  (let ((display (compositor-display compositor)))
    (when display
      (srv:dump-display-state display stream)))
  (dump-worker-diagnostics compositor stream)
  (let ((outputs (compositor-outputs compositor)))
    (format stream "outputs: ~D~%" (length outputs))
    (dolist (output outputs)
      (format stream "  output ~A: ~Dx~D at ~D,~D scale ~A~A~%"
              (output-name output) (output-width output) (output-height output)
              (output-x output) (output-y output) (output-scale output)
              (if (output-primary-p output) " primary" ""))))
  (format stream "surfaces: ~D~%" (length (compositor-surfaces compositor)))
  compositor)
