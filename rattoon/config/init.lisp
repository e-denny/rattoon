;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The configuration rattoon ships as a starting point.
;;;;
;;;; A session reads the user's file, $XDG_CONFIG_HOME/rattoon/init.lisp, when it exists,
;;;; and falls back to this one otherwise (or to the copy installed as
;;;; $XDG_DATA_DIRS/rattoon/init.lisp).  So this is both the typical desktop and the
;;;; example to copy: cp it to ~/.config/rattoon/init.lisp and edit.
;;;;
;;;; It is Lisp (D141, D183): the configuration is set by calling functions --
;;;; SET-DEFAULT-LAYOUT, SET-DECORATION, ADD-WINDOW-RULE, SET-ENVIRONMENT-VARIABLES and the
;;;; rest -- and DEFINE-KEY is the one macro, because a key's action is code that runs when
;;;; the key is pressed.  Everything else is ordinary code, including the commands below:
;;;; LAUNCH takes any number of words, VOLUME one step, and SHOW-GROUP and MOVE-TO-GROUP
;;;; call the compositor's own commands.
;;;;
;;;; Nothing here is required.  The compositor's built-in defaults are smaller still
;;;; (Alt+Escape quits, Alt+j/k focus, Alt+1..9 show a workspace); this file is what
;;;; makes a fresh session feel like a desktop.

;;; The screen and the keyboard.  Both are commented out because the defaults are the
;;; machine's own: the card's preferred mode, and the layout XKB_DEFAULT_LAYOUT names.
;;; :mode is the size in layout coordinates and :scale is how many device pixels each
;;; of them is, so a 4K panel at scale 2 wants the 1920x1080 layout on its 3840x2160 mode.
;;; The scale may be fractional: 3/2 on that panel is a 2560x1440 layout, and the card
;;; still gets its 3840x2160 mode.  Naming only :scale keeps the mode the card prefers.
;;
;; (configure-output "eDP-1" :mode "1920x1200" :scale 1)
;; (configure-output "HDMI-A-1" :scale 3/2 :position '(1920 0))
;; A mode may name a refresh rate, or :highest-refresh / :highest-resolution when the
;; connector advertises modes.  :enabled nil keeps the output's windows and workspaces but
;; draws nothing; :focus-at-startup t moves the pointer there when the session starts.
;; (configure-output "eDP-1" :mode "1920x1200@60" :focus-at-startup t)
;; :vrr is :disabled (default), :always, :fullscreen (the workspaces the output shows) or
;; :fullscreen-any (any workspace on it); :adaptive-sync t/nil still works as an alias.
;; :tearing gates a client's async presentation request (default t); :direct-scanout nil
;; makes the VT backend composite fullscreen clients instead of scanning them directly.
;; (configure-output "eDP-1" :vrr :fullscreen :tearing nil)
;; The keyboard's XKB names are :rules, :model, :layout, :variant and :options (a list
;; or a comma-separated string); :repeat-rate is keys per second and :repeat-delay the
;; milliseconds before the first repeat.  :numlock-toggle t turns Num Lock on for the
;; first keyboard (default nil here, unlike Umbriel's true; lock keys are shared and
;; survive reloads and hotplug).  :track-layout is :global (default, one layout for the
;; session) or :window (each window remembers its own layout; panels and popups keep the
;; current layout, a new window starts on the first layout, and a reload clears them).
;; (set-keyboard :layout "us" :variant "colemak" :repeat-rate 25 :repeat-delay 600)
;; (set-keyboard :layout "us" :options '("compose:ralt" "caps:escape"))
;; (set-keyboard :layout "us,de" :options '("grp:alt_shift_toggle")
;;               :track-layout :window :numlock-toggle t)

;;; The pointer's picture.  The built-in shapes are 16 pixels; a bigger size is crisper on
;;; a large screen, and a theme draws the names X toolkits ask for from the files under
;;; ~/.icons or /usr/share/icons.  A shape the theme does not have falls back to the
;;; built-in one, so a half-installed theme is not a session without a pointer.
;;; :hardware-cursor nil paints the pointer in the scene instead of using the cursor
;;; plane, :hide-when-typing t hides it on a key press until the pointer moves, and
;;; :hide-on-touch t does the same for touch input; :hide-timeout seconds hides it
;;; after that long without input without blanking the screen (nil never).
;;; :follows-focus t moves the pointer to a window focused from the keyboard, a keyboard
;;; window move or a desktop activation (not pointer focus, gestures, new windows or the
;;; replacement focus after a close); :warp-on-open t moves it to a new window that takes
;;; focus as it opens (not when the window opens without focus, is attached, or a button
;;; is held). Both default nil and a warp does not wake a hidden pointer.
;;
;; (set-cursor :size 24 :theme "Adwaita" :hardware-cursor nil :hide-when-typing t
;;             :hide-timeout 5 :hide-on-touch t :follows-focus t :warp-on-open t)

;;; The mouse.  Also commented out, because each device knows its own speed and direction:
;;; a touchpad scrolls with the content and a wheel keeps the wheel's direction unless this
;;; says otherwise.  :accel-speed is libinput's -1 to 1 with 0 the device's own,
;;; :accel-profile is :adaptive or :flat, :natural-scroll chooses the scroll direction,
;;; and :focus-delay is how long the pointer must rest before the keyboard follows it.
;;; :focus-mode is :off (clicks only, the default), :sloppy (the window the pointer enters
;;; takes focus; :focus-follows-mouse t is the old spelling) or :always (same, plus a
;;; settled layout refocuses under a still pointer). :follows-mouse-max-scroll caps how
;;; many viewport widths a scrolling strip may scroll to reveal a hovered window (nil no
;;; limit, 0.0 only fully visible). :hover-raises and :refocus-raises default nil here
;;; (focus-only hovering/refocus, unlike Umbriel's true), and :hover-raise-delay-ms
;;; (0..10000, default 0) holds a hover raise until the pointer rests on the window.
;;
;; (set-pointer :accel-speed 0.2 :accel-profile :adaptive :natural-scroll t
;;              :focus-mode :sloppy :focus-delay 0.15 :follows-mouse-max-scroll 0.5
;;              :hover-raises t :hover-raise-delay-ms 500 :refocus-raises t)

;; The pointer's devices can also be configured by type or by exact libinput device name.
;; The touchpad section takes :enabled, :tap, :tap-and-drag, :drag-lock (:off, :timeout
;; or :sticky), :natural-scroll, :left-handed, :accel-profile (:flat, :adaptive or a
;; custom curve such as (:custom 0.2 0.0 0.5 1.0)), :sensitivity (-1 to 1),
;; :scroll-factor (0.1 to 10, or '(:horizontal 2.0 :vertical 1.5)),
;; :disable-while-typing, :disable-on-external-mouse, :scroll-method (:two-finger,
;; :edge or :none), :click-method (:button-areas, :clickfinger or :none),
;; :tap-button-map (:left-right-middle or :left-middle-right) and :gestures.
;; The mouse section takes the pointer keys plus :scroll-button (:mouse-left,
;; :mouse-right, :mouse-middle, :mouse-back or :mouse-forward) and :scroll-button-lock.
;; The tablet section takes :enabled, :map-to-output, :map-to-focused-output,
;; :map-to-focused-window, :left-handed and :calibration-matrix (six numbers); the touch
;; section takes :enabled and :map-to-output.
;;
;; (set-pointer
;;  :touchpad '(:enabled t :tap t :tap-and-drag t :drag-lock :timeout
;;              :natural-scroll t :left-handed nil :accel-profile :adaptive
;;              :sensitivity 0.2 :scroll-factor '(:horizontal 2.0 :vertical 1.5)
;;              :disable-while-typing t :disable-on-external-mouse nil
;;              :scroll-method :two-finger :click-method :clickfinger
;;              :tap-button-map :left-right-middle)
;;  :mouse '(:natural-scroll nil :left-handed nil :accel-profile :flat
;;           :sensitivity 0.0 :scroll-factor 1.5 :scroll-button :mouse-back
;;           :scroll-button-lock t)
;;  :tablet '(:enabled t :map-to-output "DP-1" :map-to-focused-output nil
;;            :map-to-focused-window nil :left-handed nil
;;            :calibration-matrix (1.0 0.0 0.0 0.0 1.0 0.0))
;;  :touch '(:enabled t :map-to-output "eDP-1"))
;;
;; A :devices override matches libinput's exact device name and layers its flat keys
;; over the type section; two rules for the same name are refused.
;; (set-pointer :devices '((:name "Acme Precision Touchpad" :tap t :natural-scroll nil)
;;                         (:name "Acme Gaming Mouse" :accel-profile :flat :sensitivity 0.0)))
;;
;; A three- or four-finger swipe runs :workspaces, :overview or :none. :none is the
;; default and forwards the gesture to the focused application; :overview-spread is not
;; supported yet because rattoon has no spread overview.
;; (set-pointer
;;  :touchpad '(:gestures (:three-finger (:up :workspaces :down :workspaces
;;                                        :left :workspaces :right :workspaces)
;;                          :four-finger (:up :overview :down :none
;;                                        :left :none :right :none))))
;;
;; Hot corners run their action after the pointer rests within eight logical pixels of
;; an output corner for :delay-ms (0 to 10000, default 500). Each corner takes :enabled,
;; :delay-ms and :action (a function or a Lisp form evaluated when the corner fires);
;; an omitted corner is disabled. Fullscreen focused windows, exclusive-keyboard layers
;; (unless the overview is open), grabs and a locked session suppress them.
;; (set-hot-corners
;;  :top-left '(:enabled t :delay-ms 500 :action (overview-toggle))
;;  :top-right '(:enabled t :delay-ms 0 :action (launch "kitty"))
;;  :bottom-left '(:enabled nil)
;;  :bottom-right '(:enabled t :delay-ms 500 :action (switch-workspace :previous)))

;;; Session pointer behaviours.  SET-INPUT owns the [input] section:
;;; :middle-click-paste t offers primary-selection paste (default t here, unlike Umbriel's
;;; false; nil removes the manager and clears the seat's selection during the session);
;;; :client-window-drag t accepts an application's xdg_toplevel.move request (nil refuses
;;; it); :window-drag-toggle (:none, default, :floating or :pinned) is what the other main
;;; button toggles on a move drag, applied on drop; :mod-right-double-click (:none or
;;; :maximize) gives a second Mod+right click within 300 ms and 8 px the maximize toggle;
;;; :tiled-edge-resize t drags tiled borders and gaps without a modifier and equalises the
;;; two sides on a double click (default nil); :drag-edge-scroll takes a boolean or
;;; '(:enabled BOOL :trigger-zone 1..1000 :delay-ms 0..10000 :max-speed 1..100000) and
;;; scrolls a scrolling layout while a drag is held near its edge (default disabled).
;;; :x11-input-allow t is refused until rattoon has an EIS/X11 desktop input backend.
;;
;; (set-input :middle-click-paste nil :client-window-drag t
;;            :window-drag-toggle :floating :mod-right-double-click :maximize
;;            :tiled-edge-resize t
;;            :drag-edge-scroll '(:enabled t :trigger-zone 30 :delay-ms 100
;;                                :max-speed 1500.0))

;;; What to start.  Each entry is a program and its arguments; change them to what the
;;; machine has.  SPAWN looks the program up on PATH and logs, without failing the rest
;;; of the hook, when it is not installed.
(defvar *terminal* '("kitty"))
;;; SPAWN execs the command without a shell, so ~ does not expand; build the wallpaper's
;;; absolute path from HOME instead.
(defvar *wallpaper*
  (namestring (merge-pathnames "Pictures/Wallpapers/japan-street-Dark.png"
                               (user-homedir-pathname))))
(defvar *startup-programs*
  `(("waybar")
    ("swaybg" "-c" "1a1a1a" "-i" ,*wallpaper* "-m" "fill")
    ;; The policy-kit agent, so pkexec, a package manager asking for the superuser and
    ;; an udisks mount ask on this screen instead of answering "no agent is available".
    ;; A passphrase for an SSH key is not one of those: SSH never asks polkit.  It asks
    ;; SSH_AUTH_SOCK's agent (gcr-ssh-agent here, whose own dialog is what pops up) and,
    ;; having no terminal, SSH_ASKPASS.  The socket comes from the session environment,
    ;; which scripts/rattoon.sh takes back from the user manager (D233).
    ("/usr/lib/mate-polkit/polkit-mate-authentication-agent-1")))

(defun launch (&rest words)
  "Start WORDS as a program in this session; (launch \"kitty\") opens a terminal."
  (apply 'spawn words))

(defun volume (change)
  "Change the default sink's volume by CHANGE, a wpctl step such as \"5%+\"."
  (spawn "wpctl" "set-volume" "@DEFAULT_AUDIO_SINK@" change))

;;; The two workspace helpers the key map below needs.  A fresh session starts with one
;;; dynamic workspace, and later workspaces are created on demand or declared with
;;; DEFINE-WORKSPACE, so a key that names workspace 7 must do nothing when it does not
;;; exist rather than fail: these look the workspace up first.  A user file that knows
;;; its own workspaces can call SWITCH-WORKSPACE and MOVE-WINDOW-TO-WORKSPACE directly,
;;; which also checks the name when the file is read.
(defun show-group (name)
  "Show the workspace called NAME; do nothing when this session has no such workspace."
  (let ((workspace (workspace-named name)))
    (when workspace (switch-workspace workspace))))

(defun move-to-group (name)
  "Move the focused window to the workspace called NAME, and follow it there."
  (let ((workspace (workspace-named name)))
    (when workspace (move-window-to-workspace workspace))))

(add-hook *startup-hook*
          (lambda (compositor)
            (declare (ignore compositor))
            (dolist (words *startup-programs*)
              (when (program-found-p (first words))
                (apply 'spawn words)))))

;;; Keys.
;;;
;;; This is the whole map a fresh session has, because this file is also what a session
;;; with no user file reads: the built-in Alt keys stay, and a later define-key for the
;;; same key replaces what was there.  A binding's action is Lisp, evaluated when the key
;;; is pressed; the function it calls is the same one the REPL and a script call.
;;;
;;; Focus moves by screen direction (arrows and the vim row), and so does moving a
;;; window: the window trades places with the neighbour in that direction.  Tab walks
;;; the windows in layout order, which is also how a frame's tabs are cycled.

;;; The modifier every binding below starts with.  A nested session runs inside a
;;; compositor that already holds Super: the parent takes it for its own bindings and
;;; does not pass it down, so Alt is the only prefix the window can see.  A session on
;;; its own TTY owns the keyboard and takes Super, which is the desktop convention and
;;; leaves Alt to the programs.  The mode is read once, when this file is loaded; a
;;; running session's mode cannot change, so a reload reads the same answer.
(defparameter *prefix*
  (if (and *session* (eq (session-mode *session*) :drm))
      "Super"
      "Alt")
  "The modifier a binding starts with: Super on a TTY session, Alt when nested.")

(defun key (chord)
  "CHORD under this session's modifier, such as (key \"Shift+q\")."
  (format nil "~A+~A" *prefix* chord))

(defparameter *floating*
  (if (equal *prefix* "Super") "Alt" "Ctrl")
  "The second modifier of the floating-window layer: Alt with Super, Ctrl with Alt.

Alt+Alt is not a chord, and Alt+arrow already focuses, so a nested session cannot use
Alt for both.  Ctrl is the layer the nested map has always used for a nudge.")

(defun key2 (chord)
  "CHORD under this session's prefix and the floating layer's second modifier."
  (format nil "~A+~A+~A" *prefix* *floating* chord))

(define-key (key "Left")  (focus-window :direction :left))
(define-key (key "Down")  (focus-window :direction :down))
(define-key (key "Up")    (focus-window :direction :up))
(define-key (key "Right") (focus-window :direction :right))
(define-key (key "h") (focus-window :direction :left))
(define-key (key "j") (focus-window :direction :down))
(define-key (key "k") (focus-window :direction :up))
(define-key (key "l") (focus-window :direction :right))
(define-key (key "Tab")       (focus-next-window))
(define-key (key "Shift+Tab") (focus-previous-window))

(define-key (key "Shift+Left")  (move-window :direction :left))
(define-key (key "Shift+Down")  (move-window :direction :down))
(define-key (key "Shift+Up")    (move-window :direction :up))
(define-key (key "Shift+Right") (move-window :direction :right))
(define-key (key "Shift+h") (move-window :direction :left))
(define-key (key "Shift+j") (move-window :direction :down))
(define-key (key "Shift+k") (move-window :direction :up))
(define-key (key "Shift+l") (move-window :direction :right))

;;; Workspaces.  An output owns an ordered set of workspaces; a workspace is either a
;;; desktop (a client may be in one workspace) or a group (a client may be tagged into
;;; several groups).  A digit shows that workspace, and the digit with Shift files the
;;; focused window into it, which in a group workspace adds a tag rather than moving
;;; house.  The brackets step one workspace at a time and wrap.
(define-key (key "1") (show-group "1"))
(define-key (key "2") (show-group "2"))
(define-key (key "3") (show-group "3"))
(define-key (key "4") (show-group "4"))
(define-key (key "5") (show-group "5"))
(define-key (key "6") (show-group "6"))
(define-key (key "7") (show-group "7"))
(define-key (key "8") (show-group "8"))
(define-key (key "9") (show-group "9"))
(define-key (key "Shift+1") (move-to-group "1"))
(define-key (key "Shift+2") (move-to-group "2"))
(define-key (key "Shift+3") (move-to-group "3"))
(define-key (key "Shift+4") (move-to-group "4"))
(define-key (key "Shift+5") (move-to-group "5"))
(define-key (key "Shift+6") (move-to-group "6"))
(define-key (key "Shift+7") (move-to-group "7"))
(define-key (key "Shift+8") (move-to-group "8"))
(define-key (key "Shift+9") (move-to-group "9"))
(define-key (key "bracketleft")  (switch-workspace :previous))
(define-key (key "bracketright") (switch-workspace :next))
(define-key (key "Shift+bracketleft")  (move-window-to-workspace :previous))
(define-key (key "Shift+bracketright") (move-window-to-workspace :next))

;;; Making and deleting a workspace, and the layout that divides one.  A workspace with
;;; windows in it is not deleted: the command refuses it and the log says why.
(define-key (key "Shift+n") (create-workspace))
(define-key (key "Shift+c") (delete-workspace))
(define-key (key "t")       (cycle-layout))
(define-key (key "Shift+t") (set-layout :master))
(define-key (key "r")       (cycle-extent))
(define-key (key "Shift+r") (cycle-extent :direction :previous))
(define-key (key "Shift+f") (set-layout :floating))
(define-key (key "Ctrl+h") (adjust-master-ratio -0.05))
(define-key (key "Ctrl+l") (adjust-master-ratio 0.05))

;;; A floating window, nudged by key: PREFIX+Alt and an arrow moves the focused one
;;; eight pixels (PREFIX+Ctrl when nested, because Alt is the prefix there), and Shift
;;; with those resizes from that edge.  A nudge that reaches the
;;; output's edge or another window's edge lands on it, so a small window is put
;;; against a neighbour without counting pixels; a binding that wants a grid too says
;;; :grid, as (move-floating :left :grid 16) does.
(define-key (key2 "Left")  (move-floating :left))
(define-key (key2 "Right") (move-floating :right))
(define-key (key2 "Up")    (move-floating :up))
(define-key (key2 "Down")  (move-floating :down))
(define-key (key2 "Shift+Left")  (resize-floating :left))
(define-key (key2 "Shift+Right") (resize-floating :right))
(define-key (key2 "Shift+Up")    (resize-floating :up))
(define-key (key2 "Shift+Down")  (resize-floating :down))

;;; The environment every program this session starts is given.  A toolkit that would still
;;; rather speak X11 is told to speak Wayland -- which on a compositor with no Xwayland is
;;; the only way the program can run at all -- and a bar's own children inherit it, because
;;; the bar inherited it first.  Only programs this session starts are affected; nothing
;;; outside it changes.  Remove a line whose program crashes with the variable rather than
;;; without it; the value "wayland;xcb" lets Qt fall back to X11 when a plugin is missing.
(set-environment-variables "MOZ_ENABLE_WAYLAND" "1"                 ; Firefox and Thunderbird
     "GDK_BACKEND" "wayland"                  ; GTK 3 and GTK 4
     "QT_QPA_PLATFORM" "wayland;xcb"          ; Qt 5 and Qt 6, with a fallback
     "SDL_VIDEODRIVER" "wayland"              ; SDL2 games and emulators
     "CLUTTER_BACKEND" "wayland"              ; the GNOME-era toolkits
     "ELECTRON_OZONE_PLATFORM_HINT" "auto")   ; Electron's own way of saying "prefer Wayland"

;;; Xwayland.  When xwayland-satellite is installed, the compositor owns the X11 socket,
;;; starts the satellite only when an X client first connects, and gives children DISPLAY;
;;; a crash is restarted without a key or a manual launch.  Remove this block to leave X11
;;; to the environment the session inherited.
(when (program-found-p "xwayland-satellite")
  (set-xwayland :enabled t))
;; :command replaces the satellite program and its arguments.
;; (set-xwayland :enabled t :command '("/usr/local/bin/xwayland-satellite"))
;; The satellite bridge always draws X11 at physical resolution and owns XSETTINGS, so
;; true is the only supported spelling; false and a named primary output are refused by name.
;; (set-xwayland :enabled t :native-resolution t :xsettings t :primary-output nil)
;; The GPU renderer waits with glFinish before every scanout flip; true describes that
;; policy and false is refused until an explicit-sync renderer fence exists.
;; (set-session :nvidia-sync-workaround t)
;; The session defaults for activation requests and parented dialogs.  A window rule's
;; :focus-on-activate or :attach-to-parent still wins for the window it matches, and
;; these defaults keep rattoon's previous behaviour: activation focuses the window and
;; parented dialogs attach only when a rule asks.
;; (set-session :focus-on-activate t :attach-modal-dialogs nil)

;;; The logind lid state's commands: a string is split on whitespace or a list is run
;;; through SPAWN with this session's environment, once for the state found when the
;;; logind monitor opens and again on each change.  No command is the default.
;; (set-events :lid-close "notify-send 'The laptop lid is closed!'")
;; (set-events :lid-open '("notify-send" "The laptop lid is open!"))

;;; Threading.  VT sessions use the threaded input and KMS workers by default
;;; (D351); headless and nested sessions stay single-threaded, and --no-threads is
;;; the diagnostic fallback.  This is how a configuration names the single-threaded
;;; path explicitly:
;; (set-threads :enabled nil)

;;; The pointer gesture.  A modifier and the left button drag a floating window, resize it
;;; from an edge or corner, or move a layout boundary; Super is the default, and a
;;; session nested inside a compositor that takes Super names another one instead.
;;
;; (set-drag-modifier :alt)

;;; A modifier and the wheel are keys too: one gesture moves one workspace, whether it is a
;;; notch of a wheel or a flick on a touchpad, and an ordinary scroll still goes to the
;;; window under the pointer.  ScrollLeft and ScrollRight are the horizontal axis.
(define-key (key "ScrollDown") (switch-workspace :next))
(define-key (key "ScrollUp") (switch-workspace :previous))

;;; Windows, the session and the chrome.  These restate the built-in defaults so the
;;; file shows one map rather than half a one; the unminimize key moves, because Shift
;;; with n is new workspace here.
(define-key (key "Return") (launch "kitty"))
(define-key (key "q") (close-window))
(define-key (key "Shift+q") (kill-window))
(define-key (key "m") (toggle-maximized-window))
(define-key (key "n") (minimize-focused-window))
(define-key (key "Shift+m") (unminimize-window))
(define-key (key "minus") (scratchpad-toggle))
(define-key (key "Shift+minus") (move-window-to-scratchpad))
;;; Scratchpads are named pads; the implicit "default" pad is what the two keys above
;;; toggle.  DEFINE-SCRATCHPAD adds a named pad with its own options: an application to
;;; start when the pad is opened empty (:spawn-when-empty, a command string or word
;;; list), hiding when its last window closes (:hide-when-empty), keeping member sizes
;;; proportional across monitors (:proportional-size), whether the pad draws the modal
;;; backdrop (:modal, true by default) and whether it stays up across workspace changes
;;; (:sticky).  The commands take the pad name; a member restored with
;;; RESTORE-WINDOW-FROM-SCRATCHPAD returns to the output, workspace and floating state it
;;; left.  A reload that drops a named pad restores its windows.
;; (define-scratchpad "music" :spawn-when-empty "spotify" :hide-when-empty t
;;                    :proportional-size t :modal nil :sticky t)
;; (define-scratchpad :name "notes" :spawn-when-empty '("notesapp" "-e"))
;; (define-key (key "F12") (scratchpad-toggle "music"))
;; (define-key (key "Shift+F12") (move-window-to-scratchpad "music"))
(define-key (key "o") (overview-toggle))
(define-key (key "Escape") (lock-now))
;; Quit on a chord of the map's own.  The built-in Alt+Escape quits too, but when the
;; prefix is Alt (a nested session) this file's lock takes that key, so the map has to
;; say which chord ends the session or a nested window would have none.
(define-key (key "Shift+Escape") (quit))
(define-key "XF86AudioRaiseVolume" (volume "5%+"))
(define-key "XF86AudioLowerVolume" (volume "5%-"))

;;; A binding can be a table instead of a plain body: :ACTION and :RELEASE are single
;;; Lisp forms (use PROGN for several), :REPEAT t lets the press action repeat while
;;; the key is held (the default nil keeps one action per press, unlike Umbriel),
;;; :COOLDOWN-MS suppresses repeated actions for that many milliseconds while still
;;; consuming the chord, :ALLOW-WHEN-LOCKED runs it while the session is locked, and
;;; :ALLOW-WHEN-INHIBITED keeps it available while a focused client inhibits shortcuts.
;;; :UNBIND on its own removes an inherited chord without intercepting it.
;; (define-key (key "Shift+Escape") :action (quit) :cooldown-ms 500)
;; (define-key (key "bracketleft") :action (switch-workspace :previous)
;;           :repeat t :cooldown-ms 100)
;; (define-key "XF86AudioRaiseVolume" :action (volume "5%+") :allow-when-locked t)
;; (define-key (key "Shift+x") :action (kill-window) :allow-when-inhibited t)
;; (define-key (key "F13") :action (spawn "wpctl" "set-mute" "@DEFAULT_AUDIO_SOURCE@" "0")
;;                          :release (spawn "wpctl" "set-mute" "@DEFAULT_AUDIO_SOURCE@" "1")
;;                          :repeat nil)
;; (define-key "Super+space" :unbind)
;;;
;;; A chord spec may start with SUBMAP[NAME], (the comma is optional) to bind it only
;;; inside that named submap, and the table form's :SUBMAP option gives a post-action
;;; transition (:RESET pops one level).  A command binding can call (SUBMAP "name") or
;;; (SUBMAP :RESET) directly; a default-context binding whose action is literally
;;; (SUBMAP :RESET) still works from inside any submap.  MouseLeft, MouseRight,
;;; MouseMiddle, MouseBack, MouseForward and WheelUp/WheelDown/WheelLeft/WheelRight
;;; (aliases for rattoon's ScrollUp/Down/Left/Right names) are chords too and require a
;;; modifier.  A single modifier such as "Super" or "Alt" is a modifier-only tap, fired
;;; on release when no other key, button or scroll intervened.  With a multi-layout
;;; keyboard map a non-ASCII active symbol falls back to a printable ASCII symbol from
;;; another configured layout, so Super+a still works on a Cyrillic layout.
;; (define-key "Super+r" (submap "resize"))
;; (define-key "submap[resize],Super+h" (move-window :direction :left))
;; (define-key "submap[resize],Escape" (submap :reset))
;; (define-key "submap[resize],Super+Return"
;;           :action (push-window :right) :submap :reset)
;; (define-key "Super+MouseBack" :action (focus-next-window))
;; (define-key "Super+WheelUp" (switch-workspace :previous))
;; (define-key "Super" (overview-toggle))

;;; Workspaces.  A fresh session starts with one empty dynamic workspace and grows on
;;; demand as you step past it or launch into it; declare a fixed set with
;;; DEFINE-WORKSPACE below to replace that default.  SET-DEFAULT-LAYOUT is the rule for
;;; every workspace that does not say otherwise, and SET-WORKSPACE-LAYOUT gives one
;;; workspace its own rule.  The gaps are the session's, so one line spaces every
;;; workspace that names none; a workspace that wants its own says :gaps and :margin on
;;; its layout.
;;; The six layouts are :master (:master-stack), :dwindle, :scrolling, :monocle,
;;; :stacking (:tabbed) and :floating.  Every policy takes :gaps and :margin; master
;;; also takes :master-count, :master-ratio, :position (:left, :right or :center),
;;; :new-on-top and :new-becomes-master; dwindle takes :preserve-split and
;;; :new-toward-cursor; scrolling takes :column-width, :extent-presets, :default-extent
;;; (alias :default-extent-fraction), :center-underfull-strip, :center-focused
;;; (:never, :always or :on-overflow), :center-on-overview-select and :scroll-step;
;;; stacking takes :step.
(set-gaps :width 8 :margin 8)
(set-default-layout :master :master-count 1 :master-ratio 0.6)
;; The options above, and the session-wide layout policy keys that ride on
;; SET-DEFAULT-LAYOUT whatever layout a workspace runs: :new-exits-fullscreen (:tiled,
;; :floating or :all, or a list of them, with nil off), :client-maximize (:column keeps
;; the layout maximize, :edges fills the output's usable area) and :struts (signed
;; :left :right :top :bottom logical pixels inside the layer-shell exclusive zones).
;; (set-default-layout :master :position :center :new-on-top t :new-becomes-master t)
;; (set-default-layout :dwindle :preserve-split t :new-toward-cursor t)
;; (set-default-layout :scrolling :center-underfull-strip t :center-focused :on-overflow
;;                     :center-on-overview-select t :scroll-step 60)
;; (set-default-layout :master :new-exits-fullscreen :all :client-maximize :edges
;;                     :struts '(:top 4 :bottom 4))
;;; Workspace 4 is a strip: a new column takes half the screen, and the extent key
;;; steps the focused one through a third, a half, two thirds and the whole of it.  A
;;; fixed :column-width in pixels is the other way to say how wide a column is.  These
;;; layout rules are remembered by name, so they apply whenever workspace 4 or 5 exists.
(set-workspace-layout "4" :scrolling :extent-presets '(1/3 1/2 2/3 1) :default-extent 1/2)
(set-workspace-layout "5" :monocle)
;;; SET-WORKSPACE-LAYOUT accepts a workspace name or positive number and the same policy
;;; options for the one workspace it names.
;; (set-workspace-layout "1" :master :position :right :new-on-top t)
;; (set-workspace-layout 2 :dwindle :preserve-split t :new-toward-cursor t)
;; (set-workspace-layout "3" :scrolling :center-focused :always :scroll-step 80)
;; (set-workspace-layout "6" :stacking :step 32)
;;; DEFINE-WORKSPACE declares named workspaces, replacing the built-in empty dynamic
;;; workspace, and sets their identity, type, layout and tabs.  The name may be omitted
;;; when :number is given; an omitted number takes the lowest free positive integer.
;;; Declared workspaces persist when empty unless declared :persistent nil.  The keys are
;;; :number, :output (:output is the connector name; omitted means the focused output),
;;; :type (:desktop or :group), :persistent, :layout (with layout options) and :tabs.
;; (define-workspace "chat" :number 10 :output "HDMI-A-1" :type :group
;;                   :persistent nil
;;                   :layout :master :master-count 2
;;                   :tabs '(:default-display :tabbed :wrap-focus nil))
;; (define-workspace :number 4 :output "eDP-1" :layout :master :gaps 0)
;; (define-workspace :name "notes" :number 5 :output "eDP-1" :layout :dwindle)
;;; Tab behaviour: :default-display :normal (the default) opens each window in its own
;;; frame, :tabbed joins the focused frame as a tab; :new-tab-position :end (the default)
;;; or :after-active places a joined tab in the stack; :wrap-focus defaults t and nil
;;; stops tab cycling at the ends; :scroll-switches-tabs (default nil) cycles tabs with
;;; a wheel notch over a frame's drawn bar; :middle-click-closes (default nil) asks a
;;; tab's client to close when its slot is middle-clicked.
;; (set-tabs :default-display :tabbed :new-tab-position :after-active
;;           :wrap-focus nil :scroll-switches-tabs t :middle-click-closes t)
;;; Workspace policy: :back-and-forth returns to the previous workspace when the
;;; current one is selected again, :empty-above keeps an empty dynamic workspace at the
;;; front, :skip-empty skips empty ones when stepping, and :cross-output-switch is
;;; :focus (show the other monitor) or :pull (bring the workspace here).  Workspace
;;; selectors take either the name or the positive number.
;; (set-workspaces :back-and-forth t :empty-above t :skip-empty t
;;                 :cross-output-switch :focus)
;;; Per output: :cyclic-workspaces wraps or clamps stepping, :workspace-axis orders the
;;; overview; the workspace set itself comes from DEFINE-WORKSPACE declarations.
;;; :default-layout names the layout workspaces on that output start with, ahead of
;;; SET-DEFAULT-LAYOUT; a workspace's own :layout still wins.  A list carries the layout's
;;; options, for example scrolling's default extent.
;; (configure-output "eDP-1" :cyclic-workspaces t :workspace-axis :vertical
;;                   :default-layout '(:scrolling :default-extent-fraction 1/2))

;;; The overview and window switcher.  SET-OVERVIEW accepts :zoom (NIL to fit each
;;; workspace into its tile, or 0.1 to 0.75 capping the preview scale), :titles (default
;;; t) and :close-buttons (default t).  SET-SWITCHER accepts :mru, :show-caption,
;;; :show-all-outputs and :current-workspace-only; its :style modes, position counter and
;;; application-icon keys are refused until those views exist.  The unsupported overview
;;; keys (background blur, wallpaper mirroring, shortcut badges, wheel/pan navigation)
;;; are refused by name as well.
;; (set-overview :zoom 0.5 :titles t :close-buttons t)
;; (set-switcher :mru t :show-caption t :show-all-outputs t :current-workspace-only nil)

;;; Chrome: two-pixel rounded borders, a title bar that asks the client whether it draws
;;; its own, and the colours the active and inactive frames use.  :prefer-no-csd t asks
;;; clients to leave decorations to the compositor instead; :client-side t would say the
;;; opposite for the whole session -- every window is told to draw its own decorations
;;; and none gets a bar -- which is what a desktop built from toolkits with header bars
;;; wants.  :drag-opacity is the opacity while a move grab drags a floating window (one,
;;; the default, leaves it unchanged).
(set-decoration :border-width 2
            ;; :outer-border-width 2            ; second ring outside the border, part of the inset
            ;; :outer-border-colour "#2a2a2a"   ; its colour for focused and unfocused frames
            :radius 6
            ;; :corner-shape :smooth            ; smooth corners; :circular is the default
            ;; :opaque-fullscreen t             ; fullscreen backdrop + ignore rule opacity
            ;; :client-side t                   ; expect clients to draw their own decorations
            ;; :prefer-no-csd t                 ; ask clients to leave decorations to the compositor
            :border-active "#4c7899"
            :border-inactive "#2f343f"
            :background-active "#1e1e1e33"   ; translucent enough for the wallpaper to show
            :background-inactive "#18181833"
            ;; :blur 12                         ; per-frame radius; nil follows SET-BLUR, 0 turns off
            ;; :drag-opacity 0.75               ; opacity while a move grab drags a floating window
            ;; :shadow-enabled t                ; nil hides the shadow (default t)
            :shadow-blur 20                   ; soft shadow under a frame with a client
            ;; :shadow-softness 20              ; alias for :shadow-blur; :shadow-blur wins
            :shadow-colour "#00000080"
            :shadow-x 0
            :shadow-y 4
            ;; :title-format "{index}: {title}"  ; tab labels: {title}, {app_id}, {index}
            ;; :title-align :left                ; :left, :center or :right
            ;; :title-colour-active "#ffffff"
            ;; :title-colour-inactive "#a0a0a0"
            ;; :button-position :right           ; :right or :left on horizontal bars
            :buttons '(:minimize :maximize :close) ; from title outward; nil draws none
            ;; :button-size -1                   ; -1 derives from the bar height
            ;; :button-gap 8                     ; space between buttons
            ;; :button-padding -1                ; -1 matches the centring space
            ;; :button-corner-radius -1          ; -1 follows :radius
            ;; :button-glyph :hover              ; :always, :hover or :never
            ;; :button-glyph-size -1             ; -1 is half the button
            ;; :button-glyph-stroke -1           ; -1 is a twelfth of the button
            ;; :button-background t              ; nil leaves only the symbols
            ;; :bar-font "Inter 10"              ; a Pango font description
            ;; :bar-position :top                ; :top, :bottom, :left or :right
            ;; :tab-bar-padding 4                ; label space at either end of a slot
            ;; :tab-bar-corner-radius -1         ; detached slot radius; -1 follows :radius
            ;; :tab-max-width 220                ; widest a tab slot gets
            ;; :tab-gap 2                        ; space between tab slots
            ;; :max-tabs 0                       ; scrolling strip shows at most N tabs
            ;; :overflow :shrink                 ; :shrink narrows slots, :scroll cycles
            ;; :visible nil                      ; hide every bar; tabs keep switching
            ;; :hide-when-single t               ; hide the bar while a frame holds one window
            ;; :attach :framed                   ; :framed inside the border, :joined at it, :none apart
            ;; :gap -1                           ; space for :attach :none; -1 follows the layout gap
            ;; :tab-bar-background "#1a1a1f"     ; slot of a tab that is not shown
            ;; :tab-bar-text "#8a8a92"           ; its label
            ;; :tab-bar-active "#7aa3ff"         ; shown tab's slot in the focused frame
            ;; :tab-bar-active-text "#141419"    ; its label
            ;; :tab-bar-active-unfocused "#292933"       ; shown slot in an unfocused frame
            ;; :tab-bar-active-unfocused-text "#e8e8ea"  ; its label
            ;; :tab-bar-gap "#0d0d10"            ; between slots of a joined or framed bar
            :bar :auto
            :bar-height 26)

;;; The shared colour palette, named after Umbriel's [colors] tables.  Border, shadow,
;;; title-bar and tab-bar entries are the defaults SET-DECORATION starts from (an
;;; explicit key or a window rule still wins); the overview reads its colours from it;
;;; and :backdrop paints behind an opaque fullscreen window.  Values are colour strings
;;; (CSS order: #RRGGBB or #RRGGBBAA); :backdrop and the tab-bar entries also take nil.
;;; :background, :accent-primary and :accent-secondary are kept for surfaces rattoon
;;; does not draw yet.  Unknown keys and the urgent colours are refused by name.
;; (set-colors :background "#101014" :text-primary "#e8e8ea" :text-muted "#8a8a92"
;;             :accent-primary "#7aa3ff" :accent-secondary "#4c7899"
;;             :warning "#ffb000" :error "#ff5555" :insert-hint "#7aa3ff"
;;             :backdrop "#00000080" :shadow "#00000080"
;;             :border-focused "#7aa3ff" :border-unfocused "#292933"
;;             :border-outer "#2a2a2a"
;;             :overview-background-tint "#101010"
;;             :overview-workspace-background "#1c1c1c"
;;             :overview-frame "#4a4a4a" :overview-badge "#3a5f8a"
;;             :title-bar-background "#1e1e24" :title-bar-text "#e8e8ea"
;;             :title-bar-background-unfocused "#18181d"
;;             :title-bar-text-unfocused "#8a8a92"
;;             :title-bar-close "#ff6b6b" :title-bar-close-glyph "#141419"
;;             :title-bar-close-glyph-hover "#141419"
;;             :title-bar-maximize "#7aa3ff" :title-bar-maximize-glyph "#141419"
;;             :title-bar-maximize-glyph-hover "#141419"
;;             :title-bar-minimize "#ffd166" :title-bar-minimize-glyph "#141419"
;;             :title-bar-minimize-glyph-hover "#141419""
;;             :tab-bar-background "#1a1a1f" :tab-bar-text "#8a8a92"
;;             :tab-bar-active "#7aa3ff" :tab-bar-active-text "#141419"
;;             :tab-bar-active-unfocused "#292933"
;;             :tab-bar-active-unfocused-text "#e8e8ea"
;;             :tab-bar-gap "#0d0d10")

;;; Blur is a session policy: ENABLED is a master switch for every backdrop blur, and
;;; RADIUS is the radius a frame uses when its decoration does not name :blur (so
;;; SET-DECORATION :blur is still the per-frame override).  CLIENT-REQUESTS honors
;;; ext_background_effect_v1 regions, OPTIMIZED asks for the shared cached path,
;;; PASSES (0..8) is the separable kernel pass count, NOISE (0..1) adds deterministic
;;; grain, and BRIGHTNESS, CONTRAST and SATURATION (0..2) adjust the blurred colour.
;;; The defaults preserve the previous single-pass unadjusted blur:
;;;   :client-requests t :optimized t :passes 1 :noise 0
;;;   :brightness 1 :contrast 1 :saturation 1
(set-blur :enabled t :radius 12)
;;; Tune the renderer or ignore client blur requests:
;;; (set-blur :passes 2 :noise 0.02 :brightness 0.9 :contrast 0.9 :saturation 1.1)
;;; (set-blur :client-requests nil)

;;; Motion: every event has its own table, inheriting :duration and :curve from the
;;; top level.  Curves are a built-in name, a cubic Bézier (four numbers), a spring
;;; (:spring damping stiffness), or a name DEFINE-CURVE registered.  Built-in
;;; defaults are instant; this block is the starting point for a desktop.  Every event
;;; table takes :enabled, :duration and :curve plus its own extras: :style (:popin,
;;; :zoom, :slide, :fade or :none; :workspaces also :reveal), :scale for :windows-in
;;; and :windows-out, :workspace-curve for :overview, :dim and :blur for :scratchpad
;;; and :dialogs, and :effect.  :easing is an alias for :curve; :workspace-duration
;;; and :overview-duration are shortcuts for those tables' :duration.
;;;
;;; A transition can also name a shader effect with :effect on its table.  The shipped
;;; presets are :pixelate, :wave, :ripple and :swirl; a custom one is a GLES2
;;; fragment shader, optionally with the matching CPU warp for the reference renderer:
;;;
;;; Named curves can be registered for :curve (a cubic Bézier or a spring):
;; (define-curve :my-bezier '(0.05 0.9 0.1 1.0))
;; (define-curve :my-spring '(:spring 0.5 200))
;; (define-effect :mirror
;;   :glsl "precision mediump float; varying vec2 v_texcoord;
;;          uniform sampler2D texture_sampler; uniform vec2 uv_origin;
;;          uniform vec2 uv_scale;
;;          void main() {
;;              vec2 uv = vec2(1.0 - v_texcoord.x, v_texcoord.y);
;;              gl_FragColor = texture2D(texture_sampler, uv_origin + uv * uv_scale);
;;          }"
;;   :description "mirror the picture horizontally"
;;   :pixel (lambda (u v progress width height)
;;            (declare (ignore progress width height))
;;            (values (- 1d0 u) v)))
(set-animations :enabled t
                :duration 0.25
                :curve :ease-out
                ;; :easing :ease-out                 ; alias for :curve
                ;; :workspace-duration 0.2           ; shortcut for :workspaces :duration
                ;; :overview-duration 0.2            ; shortcut for :overview :duration
                :windows-in '(:enabled t :style :popin :scale 0.5
                              :curve (:spring 1.0 900.0))
                :windows-out '(:enabled t :style :popin :scale 0.8
                               :curve (:spring 1.0 1400.0))
                :windows-minimize '(:enabled t :scale 0.8
                                    :curve (:spring 1.0 900.0))
                :windows-move '(:enabled t :curve (:spring 1.0 800.0))
                :windows-resize '(:enabled t :curve (:spring 1.0 900.0))
                :windows-opacity '(:enabled t :curve (:spring 1.0 900.0))
                :workspaces '(:enabled t :style :slide :curve (:spring 1.0 800.0))
                :overview '(:enabled t :curve (:spring 1.0 800.0)
                            :workspace-curve (:spring 1.0 1000.0))
                :scratchpad '(:enabled t :curve (:spring 1.0 800.0)
                              :dim 0.8 :blur nil)
                :dialogs '(:enabled t :dim 0.3)
                :border '(:enabled t :curve (:spring 1.0 900.0))
                :dim-unfocused '(:enabled t :dim 0.0)
                :layers '(:enabled nil)
                :windows-drag '(:physics t
                                :stiffness 36.0 :damping 6.5 :coupling 100.0
                                :pointer-response 2.0 :max-displacement-px 200.0
                                :settle-after-pause-s 0.25))

;;; Where a few known programs belong.  A rule matches the application id or the title,
;;; the first match wins, and a rule is about the next window unless it says :reapply t.
;;; A rule takes :app-id, :title, :output, :workspace, :float, :size,
;;; :size-fraction, :position, :fullscreen, :maximize, :maximize-to-edges, :focused,
;;; :pinned, :attach-to-parent, :scrolling-extent, :scrolling-extent-px,
;;; :scrolling-column, :scrolling-column-order, :column-display, :reapply, :decoration,
;;; :layout (a layout name or a list with options), :opacity and any layout option.  A
;;; :match plist adds selectors such as :layout, :is-focused, :is-alone, :is-dialog,
;;; :xdg-tag, :content-type, :is-pinned, :is-cast-target and :at-startup; app id and
;;; title also take arrays and (:regex ...).  :size is "800x600" or (800 600),
;;; :size-fraction a fraction pair, and :position an (:anchor NAME :x N :y N) plist;
;;; they belong with :float t.  :scrolling-extent runs from 0.1 to 4 (a wide column
;;; scrolls); :pinned t opens the window floating and pinned above normal windows; a
;;; child rule's :attach-to-parent t follows later parent moves across workspaces and
;;; outputs.  :reapply t moves the windows the rule already matches.
;;; Appearance keys follow the window live: :blur t/nil turns backdrop blur on or off
;;; (the radius comes from SET-BLUR or :decoration :blur), :blur-client-requests
;;; overrides SET-BLUR's client-request policy for the window and its popups,
;;; :blur-popups blurs popups over their whole rectangle, :blur-optimized overrides the
;;; renderer path, :blur-ignore-alpha (0..1; 0 disables the mask) skips blur where the
;;; client content is more transparent than the threshold, :dim-behind (0..1)
;;; darkens content below the window on its output, :block-capture t leaves the
;;; window, its sub-surfaces, popups and frame chrome out of screenshots and
;;; recordings while the screen still shows it, :allow-shortcuts-inhibit nil
;;; makes the window's keyboard-shortcuts inhibitor not suppress bindings (default
;;; t), :confine-pointer t keeps the pointer inside the window's frame while it
;;; has keyboard focus and the pointer is already inside (the overview, a move or
;;; resize grab, a client lock and the lock screen suspend it), and
;;; :focus-on-activate nil refuses an application's activation request so the window
;;; is not focused or revealed (a taskbar's activate still brings it forward; default
;;; t), and :tearing t requests asynchronous presentation while the window has
;;; keyboard focus (nil vetoes the client's async request; omitted follows the
;;; client, and the output's :tearing gate still applies), and :vrr :disabled,
;;; :always or :fullscreen overrides the output's VRR policy while the window has
;;; keyboard focus (:fullscreen follows the window's own fullscreen state).
;;; :windowed-fullscreen t keeps a client's fullscreen request inside the window's
;;; ordinary slot, size and chrome (the client sees fullscreen state; a placement
;;; :fullscreen still selects real fullscreen); :touchpad-scroll-factor (0.1..10)
;;; multiplies touchpad scroll speed for the window (mouse wheels are unaffected);
;;; :background-render t keeps a hidden or covered window drawing instead of telling
;;; it its repaint is suspended.  :decoration carries
;;; the rest of
;;; the chrome (outer border, shadow, radius, title bar).  The shader-effect keys
;;; select a registered effect from DEFINE-EFFECT (or a shipped preset): :window-effect
;;; warps the window's client content, :backdrop-effect warps the pixels behind the
;;; window and its popups in place of the blur, :border-effect warps the focused
;;; window's border ring, and :border-effect-unfocused t keeps that border effect on an
;;; unfocused window; :off or nil selects none, and :hdr is refused until rattoon has
;;; an HDR output policy.
;;; A toolkit window that draws its own header bar and never negotiates
;;; zxdg_decoration_manager_v1 -- GTK does not -- shows that bar *and* this file's bar.
;;; :bar :never gives it the frame's border alone, so the window wears one title bar.
;;
;; (add-window-rule :app-id "pavucontrol" :decoration '(:bar :never))
;; (add-window-rule :app-id "firefox" :workspace "2" :layout :master)
;; (add-window-rule :title "Picture-in-Picture" :float t :size '(640 360))
;; (add-window-rule :app-id "mpv" :output "HDMI-A-1" :opacity 0.9)
;; (add-window-rule :app-id "spotify" :workspace "3" :reapply t)
;; (add-window-rule :app-id '((:regex "^mpv$") "celluloid") :float t
;;                  :size-fraction '(:width 1/2 :height 3/5)
;;                  :position '(:anchor :bottom-right :x 20 :y 20))
;; (add-window-rule :match '(:is-dialog t) :float t)
;; (add-window-rule :match '(:layout :scrolling :is-alone t) :maximize t)
;; (add-window-rule :app-id "mpv" :blur nil :dim-behind 1/2)
;; (add-window-rule :app-id "menu-app" :blur-popups t)
;; (add-window-rule :app-id "kitty" :blur-client-requests nil :blur-optimized nil)
;; (add-window-rule :app-id "mpv" :blur t :blur-ignore-alpha 0.01)
;; (add-window-rule :app-id "mpv" :window-effect :pixelate)
;; (add-window-rule :app-id "kitty" :backdrop-effect :wave)
;; (add-window-rule :app-id "firefox" :border-effect :ripple)
;; (add-window-rule :app-id "browser" :border-effect :ripple :border-effect-unfocused t)
;; (add-window-rule :app-id "secret-app" :block-capture t)
;; (add-window-rule :app-id "game" :allow-shortcuts-inhibit nil)
;; (add-window-rule :app-id "steam_app_123" :confine-pointer t :tearing t)
;; (add-window-rule :app-id "steam_app_123" :vrr :always :tearing t)
;; (add-window-rule :app-id "firefox" :windowed-fullscreen t)
;; (add-window-rule :app-id "org.pwmt.zathura" :touchpad-scroll-factor 2)
;; (add-window-rule :app-id "obs" :background-render t)
;; (add-window-rule :title "Picture-in-Picture" :focus-on-activate nil)
;; (add-window-rule :app-id "pin" :pinned t :size '(480 320))
;; (add-window-rule :match '(:is-pinned t) :opacity 0.95)
;; (add-window-rule :match '(:is-cast-target t) :decoration '(:border-width 5))
;; (add-window-rule :app-id "wide" :scrolling-extent 2)
;; (add-window-rule :match '(:is-dialog t) :attach-to-parent t)
;; Live state selectors and a regex matcher with :case-insensitive t:
;; (add-window-rule :match '(:is-focused t :is-floating t :is-only-window t) :float t)
;; (add-window-rule :match '(:is-fullscreen t :is-maximized t
;;                          :is-maximized-to-edges t) :opacity 1)
;; (add-window-rule :match '(:is-scratchpad t) :float t)
;; (add-window-rule :app-id '(:regex "^mpv$" :case-insensitive t) :float t)
;; Placement keys only in prose above, with their accepted shapes:
;; (add-window-rule :app-id "sidebar" :float t :scrolling-extent 0.5
;;                  :scrolling-extent-px 400 :scrolling-column "main"
;;                  :scrolling-column-order 1 :column-display :tabbed)

;;; Sandboxed connections (wp_security_context_manager_v1) keep the baseline protocols
;;; for ordinary windows, rendering, focused input, clipboard use, output discovery,
;;; idle inhibition and activation.  Extend them for a matching sandbox engine and/or
;;; application id; every matching rule contributes globals, and the manager global is
;;; never granted.
;; (add-security-rule :sandbox-engine "org.flatpak"
;;                    :app-id "org.example.ClipboardManager"
;;                    :allow-globals '("ext_data_control_manager_v1"))
;; (define-security-rule :sandbox-engine "org.flatpak"
;;                       :allow-globals "zwlr_screencopy_manager_v1")

;; kitty's translucent background comes from background_opacity in kitty.conf; the rule
;; frosts the wallpaper more strongly behind it than SET-BLUR's fallback radius does.
(add-window-rule :app-id "kitty" :decoration '(:blur 20))
(add-window-rule :app-id "firefox" :workspace "2")
(add-window-rule :app-id "pavucontrol" :float t)
(add-window-rule :title "Picture-in-Picture" :float t)
;; The policy-kit agent's dialog is a modal question, not a window to tile: floated at its
;; own size with nothing rearranging around it while it waits for a password.  The app id
;; is mate-polkit's agent and the title is the dialog's; POLKIT-GNOME's dialog carries the
;; same title with its own app id, which is why the title rule is there as well.
(add-window-rule :app-id "polkit-mate-authentication-agent-1" :float t)
(add-window-rule :title "Authenticate" :float t)
;; The password dialogs that belong to no window of their own -- a zenity askpass shim, gcr's
;; prompter for an SSH key -- are questions too, and they set no parent for a compositor to
;; recognise them by, so each program needs its line.  They float centred, like every window
;; a rule floats.
(add-window-rule :app-id "zenity" :float t)
(add-window-rule :app-id "gcr-prompter" :float t)

;;; Layers: the bar on top and smart-hidden for a fullscreen window, the wallpaper behind
;;; everything.  A layer rule takes :namespace (exact string, (:regex PATTERN) or an array
;;; of matchers), :match '(:layer :top :at-startup t), :layer (:background, :bottom, :top
;;; or :overlay), :output (a connector name, matcher, or omitted/"*" for every output),
;;; :exclusive (:client honours the client's zone, :ignore draws over the layout),
;;; :hide t, :dim-behind (0..1 darkening beneath the layer), :blur t, :blur-popups t,
;;; :blur-ignore-alpha (0..1), :blur-optimized and :block-capture t (leave the layer and
;;; its descendants out of screenshots and recordings).
(add-layer-rule :namespace "waybar" :layer :top :hide t)
(add-layer-rule :namespace "swaybg" :layer :background)
;; (add-layer-rule :namespace "waybar" :layer :top :output "eDP-1" :exclusive :client)
;; (add-layer-rule :namespace "waybar" :layer :top :exclusive :ignore)
;; (add-layer-rule :namespace '((:regex "^noctalia-(bar|notification)$") "waybar")
;;                 :layer :top :blur t :blur-popups t :blur-ignore-alpha 0.4
;;                 :blur-optimized nil)
;; (add-layer-rule :match '(:namespace (:regex "^noctalia-bar-") :layer :top
;;                          :output "DP-1" :at-startup t)
;;                 :dim-behind 1/3)
;; (add-layer-rule :namespace "notification" :layer :overlay :block-capture t)

;;; The idle policy: ask for a lock after five minutes and blank the screen after ten,
;;; the delays measured from the last input.  The lock program is an ext-session-lock
;;; client of your choosing; swaylock is the one this tree's documentation walks through.
(set-idle-policy :timeout 300 :blank 600 :lock-command '("swaylock" "-c" "101010"))
;; :blank-colour nil uses the shared palette's :background, and a colour string overrides
;; it; the screen blank still follows the palette when neither names one.
;; (set-idle-policy :timeout 300 :blank 600 :blank-colour "#141419"
;;                  :lock-command '("swaylock" "-c" "101010"))

;;; A plugin is a file in ~/.config/rattoon/plugins/, loaded into its own package.  The
;;; tree ships an example at rattoon/config/plugins/example.lisp; copy it there and:
;;
;; (load-plugin "example")
