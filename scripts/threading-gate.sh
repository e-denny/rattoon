#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Edgar Denny
# SPDX-License-Identifier: GPL-3.0-or-later
#
# The slice-3 threading gate: a real VT session with --threads, a live main
# stall, the cursor-bypass path, worker diagnostics, optional VT switch
# away/back and a clean stop.
#
#   scripts/threading-gate.lisp -> starts rattoon in :drm mode with --threads and
#                                  the eval socket, sends an eval form that queues
#                                  synthetic input and sleeps on main, and checks
#                                  that the KMS worker moved the cursor plane while
#                                  main was blocked
#
# This gate takes a real screen, so it applies the same two-setting rule as the
# DRM gates: a virtual card is taken by default; a real card needs both
# CL_DRM_MODESET_CARD=<path> and CL_DRM_MODESET_ALLOW=1.  It must be run from a
# text console on a seat this user may take: a seat another compositor owns is
# reported as SKIP (77), not failed.
#
#   CL_THREADING_GATE_SWITCH_VT=N  also switch to VT N and back (a manual round
#                                  trip: after switching away, press Ctrl+Alt+F<here>
#                                  if logind refuses the inactive session's return)
#
# Connector hotplug is a physical action; its manual walk is in docs/testing.md §11.
# Requires libseat.so.1, libdrm.so.2, libpixman and the compositor's own systems.

set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

log="$(mktemp "${TMPDIR:-/tmp}/cl-wayland-threading-gate.XXXXXX")"
cleanup() { rm -f "$log"; }
trap cleanup EXIT

sbcl --noinform --non-interactive --no-userinit --no-sysinit \
  "${sbcl_evals[@]}" \
  --load "$repo_root/scripts/threading-gate.lisp" > "$log" 2>&1
status=$?

cat "$log"

case "$status" in
  0)  exit 0 ;;
  77) exit 77 ;;
  *)  printf 'threading-gate: the probe failed\n' >&2
      tail -n 60 "$log" >&2
      exit 1 ;;
esac
