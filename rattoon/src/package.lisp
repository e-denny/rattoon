;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package #:cl-user)

(uiop:define-package #:rattoon.config
  (:use #:cl)
  (:documentation
   "The setters a configuration file calls.

A configuration is Lisp: each setter changes one part of the running compositor, and
DEFINE-KEY binds one key.  The setters are defined in RATTOON and re-exported here, so
a file evaluated in RATTOON-USER gets them without the rest of the compositor's
namespace."))

(in-package #:cl-user)

(uiop:define-package #:rattoon
  (:use #:cl)
  (:documentation
   "The compositor: outputs, workspaces, layouts and the commands that change them.

The exported functions are the control surface.  A REPL attached to the running image
calls them directly, and the eval channel reaches the same functions from a script or
a bar, so there is no second command protocol (docs/config-and-control.md).  Queries
default to *COMPOSITOR*, the running session, and commands take the session as their
last optional argument so a test can drive a session it made itself.

RATTOON-COMPOSITOR extends CF:COMPOSITOR with placement policy.
RATTOON-OUTPUT owns a vector of WORKSPACE objects, each with a LAYOUT; a window that
maps joins the current workspace of the focused output.  A SESSION pairs a compositor
with the backend it draws through -- headless, nested inside another compositor, or
on a VT -- and START/STOP own the lifetime of both.")
  (:export
   ;; the session
   #:*compositor*
   #:*session*
   #:session
   #:session-mode
   #:session-compositor
   #:session-nested
   #:session-vt-output
   #:session-screens
   #:session-drm-lease-device
   #:session-drm-lease-devices
   #:vt-screen
   #:make-vt-screen
   #:vt-screen-vt-output
   #:vt-screen-output
   #:add-vt-screen
   #:remove-vt-screen
   #:sync-screen-cursor-plane
   #:vt-connected-connectors
   #:poll-connectors
   #:session-seat
   #:session-eval-channel
   #:session-input
   #:session-main-thread
   #:compositor-threads-enabled-p
   #:start
   #:run
   ;; crash reports: what a failed session leaves on disk for a bug report
   #:*crash-report-directory*
   #:default-crash-directory
   #:write-crash-report
   #:capture-backtrace
   #:advance
   #:stop
   #:main
   ;; the stall guard: the one thing that runs when the loop does not
   #:*stall-seconds*
   #:session-beat
   #:note-cycle
   #:start-stall-guard
   #:stop-stall-guard
   ;; the eval channel: forms in over a 0600 socket, printed values out
   #:eval-channel
   #:start-eval-channel
   #:stop-eval-channel
   #:eval-channel-path
   #:eval-channel-read-only
   #:eval-channel-deadline
   #:eval-channel-connections
   #:default-eval-socket-path
   #:start-slynk
   #:rattoon-compositor
   #:make-rattoon
   #:initialize-rattoon
   ;; configuration
   #:config-error
   #:config-error-file
   #:config-error-detail
   #:compositor-config-file
   #:compositor-config-bindings
   #:compositor-rules
   #:compositor-layer-rules
   #:compositor-security-rules
   #:compositor-lid-close-command
   #:compositor-lid-open-command
   #:refresh-layer-layout
   #:layer-rule-layer
   #:sync-usable-area
   #:output-usable-area
   #:output-framework
   #:compositor-decoration
   #:window-frame
   #:frame-workspace
   #:tab-at
   #:select-tab
   #:compositor-cursor-shape
   #:set-cursor-shape
   #:cursor-image
   #:cursor-size
   #:cursor-theme
   #:cursor-theme-directories
   #:*cursor-theme-directories*
   #:refresh-cursor
   #:compositor-cursor-size
   #:compositor-cursor-theme
   #:cursor-shape-for-edges
   #:default-config-file
   #:system-config-file
   #:config-file-for-start
   #:*system-config-file*
   #:reload-config
   ;; the setters a configuration file calls
   #:set-default-layout
   #:set-workspace-layout
   #:configure-output
   #:add-virtual-output
   #:remove-virtual-output
   #:set-decoration
   #:set-colors
   #:compositor-colours
   #:colour-palette-background
   #:colour-palette-text-primary
   #:colour-palette-text-muted
   #:colour-palette-accent-primary
   #:colour-palette-accent-secondary
   #:colour-palette-warning
   #:colour-palette-error
   #:colour-palette-insert-hint
   #:colour-palette-backdrop
   #:colour-palette-shadow
   #:colour-palette-border-focused
   #:colour-palette-border-unfocused
   #:colour-palette-border-outer
   #:colour-palette-overview-background-tint
   #:colour-palette-overview-workspace-background
   #:colour-palette-overview-badge
   #:colour-palette-overview-frame
   #:colour-palette-title-bar-background
   #:colour-palette-title-bar-background-unfocused
   #:colour-palette-title-bar-text
   #:colour-palette-title-bar-text-unfocused
   #:colour-palette-title-bar-close
   #:colour-palette-title-bar-close-glyph
   #:colour-palette-title-bar-close-glyph-hover
   #:colour-palette-title-bar-maximize
   #:colour-palette-title-bar-maximize-glyph
   #:colour-palette-title-bar-maximize-glyph-hover
   #:colour-palette-title-bar-minimize
   #:colour-palette-title-bar-minimize-glyph
   #:colour-palette-title-bar-minimize-glyph-hover
   #:colour-palette-tab-bar-background
   #:colour-palette-tab-bar-text
   #:colour-palette-tab-bar-active
   #:colour-palette-tab-bar-active-text
   #:colour-palette-tab-bar-active-unfocused
   #:colour-palette-tab-bar-active-unfocused-text
   #:colour-palette-tab-bar-gap
   #:set-blur
   #:set-overview
   #:set-switcher
   #:compositor-blur-settings
   #:blur-settings-enabled
   #:blur-settings-radius
   #:blur-settings-client-requests
   #:blur-settings-optimized
   #:blur-settings-passes
   #:blur-settings-noise
   #:blur-settings-brightness
   #:blur-settings-contrast
   #:blur-settings-saturation
   #:set-animations
   #:define-curve
   #:define-effect
   #:animation-settings-summary
   #:compositor-animation-settings
   #:animation-event-settings
   #:animation-event-enabled
   #:animation-event-duration
   #:animation-event-curve
   #:animation-event-style
   #:animation-event-scale
   #:animation-event-dim
   #:animation-event-blur
   #:animation-event-physics
   #:animation-event-workspace-curve
   #:animation-event-effect
   #:compositor-workspace-duration
   #:compositor-overview-duration
   #:compositor-animation-easing
   #:set-gaps
   #:set-tabs
   #:set-workspaces
   #:define-workspace
   #:set-idle-policy
   #:set-xwayland
   #:set-session
   #:set-events
   #:set-threads
   #:set-keyboard
   #:set-pointer
   #:set-input
   #:set-hot-corners
   #:set-cursor
   #:set-drag-modifier
   #:set-environment-variables
   #:add-window-rule
   #:add-security-rule
   #:define-security-rule
   #:cast-target-window-p
   #:set-window-cast-target
   #:add-layer-rule
   #:define-key
   #:submap
   ;; outputs and workspaces
   #:rattoon-output
   #:make-rattoon-output
   #:compositor-outputs
   #:focused-output
   #:add-output
   #:remove-output
   #:add-virtual-output
   #:remove-virtual-output
   #:output-virtual-p
   #:relayout-outputs
   #:set-output-geometry
   #:layout-size-for-mode
   #:output-scale
   #:output-screen
   #:output-name
   #:output-named
   #:output-x
   #:output-y
   #:output-width
   #:output-height
   #:output-layout-area
   #:output-workspaces
   #:output-selection
   #:output-previous-selection
   #:output-current-workspace
   #:output-workspace
   #:output-workspace-count
   #:output-workspace-names
   #:output-workspace-index
   #:output-add-workspace
   #:output-remove-workspace
   #:output-prune-workspaces
   #:output-ensure-empty-ahead
   #:output-ensure-leading-empty-workspace
   #:output-select
   #:output-selected-p
   #:output-clients
   #:output-show-workspace
   #:output-cyclic-workspaces
   #:output-cyclic-workspaces-explicit-p
   #:output-workspace-axis
   #:output-default-layout-spec
   #:workspace-number
   #:workspace-type
   #:workspace-output
   #:workspace-area
   #:workspace-designator
   #:surface-app-id
   #:surface-title
   #:matching-rule
   #:decoration-for-window
   #:resize-column
   #:adjust-master-ratio
   #:consume-frame
   #:expel-frame
   #:cycle-extent
   #:set-extent
   #:scroll-layout
   #:end-grab
   #:move-floating
   #:resize-floating
   #:overview-show
   #:overview-hide
   #:overview-toggle
   #:overview-refresh
   #:overview-next
   #:overview-previous
   #:overview-next-tile
   #:overview-previous-tile
   #:overview-choose
   #:compositor-overview
   ;; starting programs in this session, for a startup hook or a binding
   #:spawn
   #:spawn-command
   #:program-found-p
   #:*spawner*
   ;; maximize and minimize: a frame that takes the group's area, a window that leaves
   ;; the arrangement and comes back
   #:maximize-window
   #:unmaximize-window
   #:toggle-maximized-window
   #:minimize-window
   #:minimize-focused-window
   #:unminimize-window
   #:window-context
   #:workspace-holding
   ;; closing, killing and the scratchpads
   #:focused-window
   #:close-window
   #:kill-window
   #:define-scratchpad
   #:scratchpad
   #:scratchpad-named
   #:scratchpad-windows
   #:scratchpad-name
   #:scratchpad-spawn-when-empty
   #:scratchpad-hide-when-empty
   #:scratchpad-proportional-size
   #:scratchpad-modal
   #:scratchpad-sticky
   #:scratchpad-visible-output
   #:move-window-to-scratchpad
   #:restore-window-from-scratchpad
   #:scratchpad-toggle
   #:scratchpad-shown-window
   #:compositor-scratchpad
   ;; the lock client: the program that holds the session, and starting it
   #:lock-now
   #:supervise-lock-client
   #:release-sleep-hold
   #:launch-lock-client
   #:lock-client-environment
   #:lock-client-alive-p
   #:lock-client-exit-code
   #:compositor-lock-command
   #:compositor-lock-launcher
   #:compositor-lock-process
   #:compositor-lock-process-locked-p
   ;; managed Xwayland: the socket, the satellite child and DISPLAY for children
   #:xwayland-display
   #:xwayland-environment
   #:launch-xwayland-program
   #:supervise-xwayland
   #:stop-xwayland
   #:start-xwayland-process
   #:make-xwayland-supervisor
   #:xwayland-process-alive-p
   #:xwayland-process-exit-code
   #:xwayland-terminate-process
   #:compositor-xwayland-enabled
   #:compositor-xwayland-command
   #:compositor-xwayland-native-resolution
   #:compositor-xwayland-xsettings
   #:compositor-xwayland-primary-output
   #:compositor-nvidia-sync-workaround
   #:compositor-focus-on-activate
   #:compositor-attach-modal-dialogs
   #:compositor-blank-colour
   #:compositor-xwayland-launcher
   #:compositor-xwayland-supervisor
   #:compositor-xwayland-display
   ;; logind: the session manager's sleep and lock signals
   #:start-logind-monitor
   #:poll-logind-monitor
   #:stop-logind-monitor
   #:compositor-logind-monitor
   #:overview-view
   #:overview-view-layout
   #:overview-view-index
   #:overview-view-selected
   #:overview-view-ghost
   #:overview-layout
   #:overview-grid
   #:overview-tile-rects
   #:overview-fit
   #:workspace
   #:make-workspace
   #:workspace-name
   #:workspace-layout
   #:workspace-layout-explicit-p
   #:workspace-tab-options
   #:workspace-persistent
   #:workspace-persistent-declared-p
   #:workspace-tab-option
   #:workspace-windows
   #:workspace-shown-windows
   #:workspace-tiled-frames
   #:workspace-floating-frames
   #:workspace-floating-frame-p
   #:window-preferred-size
   #:workspace-focused
   #:workspace-frames
   #:workspace-target-frame
   #:workspace-minimized
   #:workspace-frame-of
   #:workspace-effective-layout
   #:workspace-insert-frame
   #:workspace-split-frame
   #:workspace-rotate-frame
   #:workspace-tab-count
   #:workspace-frame-rects
   #:workspace-visible-clients
   #:workspace-layout-state
   #:workspace-layout-setting
   #:workspace-add-window
   #:workspace-remove-window
   #:workspace-focus-window
   #:workspace-focus-frame
   #:switch-workspace
   #:switch-group-by
   #:apply-layout
   #:prune-workspaces
   #:compositor-drag-modifier
   #:compositor-environment
   #:compositor-client-side-decorations
   #:compositor-prefer-no-csd
   #:compositor-opaque-fullscreen
   #:compositor-gaps
   #:compositor-margin
   #:compositor-new-exits-fullscreen
   #:compositor-client-maximize
   #:compositor-struts
   #:compositor-default-display
   #:compositor-new-tab-position
   #:compositor-wrap-focus
   #:compositor-scroll-switches-tabs
   #:compositor-middle-click-closes
   #:compositor-back-and-forth
   #:compositor-empty-above
   #:compositor-skip-empty
   #:compositor-cross-output-switch
   #:compositor-workspace-rules
   #:set-focus-follows-mouse
   #:set-focus-mode
   #:focus-under-pointer
   #:focus-follow-fired
   #:hover-raise-fired
   #:compositor-focus-mode
   #:compositor-focus-follows-mouse
   #:compositor-follows-mouse-max-scroll
   #:compositor-hover-raises
   #:compositor-hover-raise-delay-ms
   #:compositor-hover-raise-timer
   #:compositor-hover-raise-pending
   #:compositor-refocus-raises
   #:compositor-cursor-follows-focus
   #:compositor-cursor-warp-on-open
   #:compositor-middle-click-paste
   #:compositor-client-window-drag
   #:compositor-window-drag-toggle
   #:compositor-mod-right-double-click
   #:compositor-tiled-edge-resize
   #:compositor-drag-edge-scroll
   #:compositor-drag-edge-scroll-timer
   #:compositor-drag-edge-scroll-state
   #:compositor-drag-toggle-target
   #:compositor-swallowed-pointer-buttons
   #:compositor-last-mod-right-click
   #:compositor-last-tiled-edge-click
   #:drag-edge-scroll-step
   #:drag-edge-scroll-tick
   #:stop-drag-edge-scroll
   #:hot-corner-fired
   #:compositor-hot-corners
   #:compositor-hot-corner-timer
   #:compositor-hot-corner-pending
   #:compositor-hot-corner-fired
   #:compositor-gesture-swipe
   #:compositor-focus-follow-delay
   #:compositor-focus-follow-timer
   #:compositor-scroll-binding-until
   #:compositor-scroll-binding-interval
   #:assign-client
   #:move-client
   #:detach-client
   #:client-slots
   #:client-workspace
   #:client-displayed-p
   ;; the overview
   #:overview
   #:overview-entry
   #:make-overview-entry
   #:overview-entry-client
   #:overview-entry-workspace
   #:overview-entry-frame
   #:overview-entry-rect
   #:overview-entry-displayed
   #:overview-frames
   #:overview-select
   #:overview-move
   #:overview-close
   ;; queries
   #:workspaces
   #:workspace-named
   #:current-workspace
   #:focus-change
   #:reconcile-focus
   #:focus-window
   #:focus-next-window
   #:focus-previous-window
   #:move-window
   ;; filing windows into groups, making and deleting them, and choosing the layout
   #:move-window-to-workspace
   #:move-workspace-to-output
   #:create-workspace
   #:delete-workspace
   #:set-layout
   #:cycle-layout
   #:rotate-frame
   #:quit
   ;; frames
   #:container
   #:frame
   #:frame-split
   #:make-frame
   #:make-frame-split
   #:frame-stack
   #:frame-shown
   #:frame-rect
   #:frame-decoration
   #:frame-decoration-nodes
   #:frame-extent
   #:frame-maximized-p
   #:frame-maximize-to-edges-p
   #:frame-pinned-p
   #:frame-empty-p
   #:frame-client-count
   #:frame-shown-client
   #:frame-add-client
   #:frame-remove-client
   #:sync-frame-maximized-state
   #:frame-show-client
   #:frame-rotate
   #:container-frames
   #:container-clients
   #:container-frame-of
   #:container-frame-count
   #:container-first-frame
   #:container-last-frame
   #:container-depth-direction
   #:container-split-frame
   #:container-without-frame
   #:container-insert-frame
   #:split-direction
   #:split-ratio
   #:split-first
   #:split-second
   ;; decorations: the values a frame draws with, and the geometry they imply
   #:+plain-decoration+
   #:decoration
   #:make-decoration
   #:decoration-plist
   #:decoration-over
   #:parse-colour
   #:decoration-border-width
   #:decoration-outer-border-width
   #:decoration-outer-border-colour
   #:decoration-border-active
   #:decoration-border-inactive
   #:decoration-radius
   #:decoration-corner-shape
   #:decoration-drag-opacity
   #:decoration-blur
   #:decoration-blur-optimized
   #:decoration-dim-behind
   #:decoration-shadow-enabled
   #:decoration-shadow-blur
   #:decoration-shadow-colour
   #:decoration-shadow-x
   #:decoration-shadow-y
   #:decoration-background-active
   #:decoration-background-inactive
   #:decoration-bar
   #:decoration-bar-height
   #:decoration-bar-font
   #:decoration-title-colour-active
   #:decoration-title-colour-inactive
   #:decoration-title-align
   #:decoration-button-position
   #:decoration-buttons
   #:decoration-button-size
   #:decoration-button-gap
   #:decoration-button-padding
   #:decoration-button-corner-radius
   #:decoration-button-glyph
   #:decoration-button-glyph-size
   #:decoration-button-glyph-stroke
   #:decoration-button-background
   #:decoration-title-bar-close
   #:decoration-title-bar-close-glyph
   #:decoration-title-bar-close-glyph-hover
   #:decoration-title-bar-maximize
   #:decoration-title-bar-maximize-glyph
   #:decoration-title-bar-maximize-glyph-hover
   #:decoration-title-bar-minimize
   #:decoration-title-bar-minimize-glyph
   #:decoration-title-bar-minimize-glyph-hover
   #:decoration-title-format
   #:decoration-tab-max-width
   #:decoration-tab-gap
   #:decoration-tab-bar-padding
   #:decoration-tab-bar-corner-radius
   #:decoration-max-tabs
   #:decoration-overflow
   #:decoration-visible
   #:decoration-hide-when-single
   #:decoration-bar-position
   #:decoration-attach
   #:decoration-gap
   #:decoration-tab-bar-background
   #:decoration-tab-bar-text
   #:decoration-tab-bar-active
   #:decoration-tab-bar-active-text
   #:decoration-tab-bar-active-unfocused
   #:decoration-tab-bar-active-unfocused-text
   #:decoration-tab-bar-gap
   #:decoration-bar-drawn-p
   #:frame-title-text
   #:frame-tab-clients
   #:frame-tab-layout
   #:frame-tab-at
   #:frame-decoration-title
   #:frame-drawing-decoration
   #:client-prefers-client-side-decoration-p
   #:sync-frame-decoration
   #:hide-frame-decoration
   #:resync-frame-decoration
   #:remove-frame-decoration
   ;; layouts: the protocol and the registry
   #:layout
   #:layout-name
   #:layout-gap
   #:layout-margin
   #:layout-frame-rects
   #:layout-rectangles
   #:layout-insertion
   #:layout-insertion-index
   #:layout-split-placement
   #:layout-display
   #:layout-boundaries
   #:layout-types
   #:layout-documentation
   #:register-layout
   #:define-layout
   #:make-layout
   #:layout-from-spec
   ;; layouts: geometry a policy builds on
   #:inset-rect
   #:split-rects
   #:tile-sizes
   #:cascade-rect
   #:centred-window-rect
   #:clamp-frame-rect
   #:pair-frames-with-rects
   #:place-window
   ;; layouts: master and stack
   #:master-stack
   #:make-master-stack-layout
   #:master-count
   #:master-ratio
   #:master-position
   #:master-new-on-top
   #:master-new-becomes-master
   ;; layouts: dwindle
   #:dwindle
   #:make-dwindle-layout
   #:dwindle-split-direction
   #:dwindle-preserve-split
   #:dwindle-new-toward-cursor
   ;; layouts: floating
   #:floating
   #:make-floating-layout
   ;; layouts: scrolling
   #:scrolling
   #:make-scrolling-layout
   #:scrolling-column-width
   #:scrolling-share
   #:scrolling-columns
   #:scrolling-set-columns
   #:scrolling-consume-frame
   #:scrolling-expel-frame
   #:scrolling-column-of
   #:scrolling-focus-column
   #:scrolling-column-size
   #:scrolling-column-extent
   #:scrolling-focused-frame
   #:scrolling-extent-presets
   #:scrolling-default-extent
   #:scrolling-center-underfull-strip
   #:scrolling-center-focused
   #:scrolling-center-on-overview-select
   #:scrolling-scroll-step
   #:adjust-column-width
   ;; layouts: monocle
   #:monocle
   #:make-monocle-layout
   ;; layouts: stacking (sway/ion3)
   #:stacking
   #:make-stacking-layout
   #:stacking-step)
  (:local-nicknames
   (:scene :cf.scene)
   (:srv :wayland.server)
   (:reactor :wayland.reactor)
   (:input :cf.input)
   (:font :cf.font)
   (:text :cf.text)
   (:nested :cf.backend.nested)
   (:vt :cf.backend.vt)
   (:drm-lease :cf.drm-lease)
   (:seat :cf.session)
   (:drm :cf.backend.drm)
   (:gles2 :cf.render.gles2)
   (:config :rattoon.config)
   (:render :cf.render)
   (:thread :wayland.thread)
   (:ffi :wayland.ffi)))

;;;; The configuration setters, re-exported for a configuration file.
;;;;
;;;; They are defined in the files they configure -- SET-DEFAULT-LAYOUT in layout.lisp,
;;;; SET-DECORATION in decoration.lisp, DEFINE-WORKSPACE in groups.lisp -- and change the
;;;; running compositor directly.  This package is the narrower namespace a file uses.

(uiop:define-package #:rattoon.config
  (:use #:cl)
  (:import-from #:rattoon
                #:set-default-layout
                #:set-workspace-layout
                                                                    #:configure-output
                #:add-virtual-output
                #:remove-virtual-output
                #:set-decoration
                #:set-colors
                #:set-blur
                #:set-overview
                #:set-switcher
                #:set-animations
                #:define-curve
                #:define-effect
                #:set-gaps
                #:set-tabs
                #:set-workspaces
                #:define-workspace
                #:set-idle-policy
                #:set-xwayland
                #:set-session
                #:set-events
                #:set-threads
                #:set-keyboard
                #:set-pointer
                #:set-input
                #:set-hot-corners
                #:set-cursor
                #:set-drag-modifier
                #:set-environment-variables
                #:add-window-rule
                #:add-layer-rule
                #:add-security-rule
                #:define-security-rule
                #:define-scratchpad
                #:define-key
                #:submap)
  (:export
   #:set-default-layout
   #:set-workspace-layout
   #:configure-output
   #:add-virtual-output
   #:remove-virtual-output
   #:set-decoration
   #:set-colors
   #:set-blur
   #:set-overview
   #:set-switcher
   #:set-animations
   #:define-curve
   #:define-effect
   #:set-gaps
   #:set-tabs
   #:set-workspaces
   #:define-workspace
   #:set-idle-policy
   #:set-xwayland
   #:set-session
   #:set-events
   #:set-threads
   #:set-keyboard
   #:set-pointer
   #:set-input
   #:set-hot-corners
   #:set-cursor
   #:set-drag-modifier
   #:set-environment-variables
   #:add-window-rule
   #:add-layer-rule
   #:add-security-rule
   #:define-security-rule
   #:define-scratchpad
   #:define-key
   #:submap)
  (:documentation
   "The setters a configuration file calls.

A configuration is Lisp: each setter changes one part of the running compositor, and
DEFINE-KEY binds one key.  The setters are defined in RATTOON and re-exported here, so
a file evaluated in RATTOON-USER gets them without the rest of the compositor's
namespace."))

;;;; The evaluated configuration's packages (D141).
;;;;
;;;; RATTOON.INIT holds the hooks, advice and plugin loading; RATTOON-USER is where a
;;;; configuration file is evaluated.  They are defined here, after RATTOON, because
;;;; RATTOON.INIT imports the compositor's own functions and RATTOON-USER uses
;;;; RATTOON.CONFIG for the setters.

(uiop:define-package #:rattoon.init
  (:use #:cl)
  (:import-from #:rattoon
                #:config-error)
  (:documentation
   "The evaluated configuration: RATTOON-USER, its hooks, advice and plugin loading.

LOAD-CONFIG loads a file in RATTOON-USER into the running compositor.  Everything else
here is what a configuration file may call.")
  (:export
   #:load-config
   #:eval-config-file
   #:reload-config-for
   #:check-config
   #:report-config-check
   #:*config-file*
   #:*debug-config*
   #:*startup-hook*
   #:*config-reloaded-hook*
   #:*window-mapped-hook*
   #:*window-closed-hook*
   #:*workspace-switched-hook*
   #:*focus-changed-hook*
   #:add-hook
   #:remove-hook
   #:run-hooks
   #:advise
   #:unadvise
   #:advised-p
   #:load-plugin
   #:plugin-unload
   #:*plugin-path*
   #:plugin-package
   #:plugin-package-name
   ;; starting programs in this session, for a startup hook or a binding
   #:spawn
   #:spawn-command
   #:program-found-p
   #:*spawner*))

(uiop:define-package #:rattoon-user
  (:use #:cl #:rattoon #:rattoon.config)
  (:import-from #:rattoon
                #:spawn #:program-found-p)
  (:import-from #:rattoon.init
                #:add-hook #:remove-hook #:run-hooks
                #:advise #:unadvise #:advised-p
                #:load-plugin #:plugin-unload #:*plugin-path*
                #:*startup-hook* #:*config-reloaded-hook*
                #:*window-mapped-hook* #:*window-closed-hook*
                #:*workspace-switched-hook* #:*focus-changed-hook*)
  (:documentation
   "The package a configuration file is evaluated in.

Setters come from RATTOON.CONFIG; hooks, advice and plugins from RATTOON.INIT.  A file
that needs the compositor's commands writes its own IMPORT-FROM, or calls them with the
package prefix; a function it defines stays here, where the next load can call it."))
