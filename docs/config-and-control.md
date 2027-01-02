# Configuration and control (`rattoon`)

Two subjects: how the compositor is **configured** (declarative, s-expression, reloadable —
D11) and how it is **controlled at runtime** (D14). The second is where Lisp changes the
architecture of a compositor, so it comes first: **`rattoon` has no IPC message layer.**

---

## 1. No message layer

Compositors grow message layers — `swaymsg`, `riverctl`, Umbriel's JSON socket, i3's IPC —
because their running state is not addressable from outside the process. A C or Rust
compositor cannot be asked "what is focused?"; it can only be sent a request that some
dispatch table knows how to answer. So the layer accumulates: a command registry, a wire
format, request/reply framing, an event stream, subscriptions, schema versioning, a client
library, and tests for all of it.

In Lisp the state *is* addressable, from any thread, at any time, by any process that can
open a socket:

```lisp
(rattoon:focus :direction :down)
(rattoon:workspace-windows "2")
(rattoon:dispatch :spawn "kitty")
```

That is the message layer, and it is already in the language. Consequently `rattoon` does
**not** build:

| Not built | Because |
|---|---|
| command registry + argument schemas | functions have lambda lists, docstrings and `check-type` |
| JSON request/reply protocol | `read` and `print` are the protocol |
| event bus and subscriptions | `(push fn *hooks*)` is the subscription |
| schema versioning | the image has one version, and redefinition is how you upgrade |
| client library | `socat` is the client |
| IPC conformance tests | the tests are the ordinary function tests |

What is *kept* is a transport for processes that are not the image — a script, a bar, a
test harness — because those cannot call a function directly. That transport evaluates
forms; it does not define a second protocol on top of Lisp.

## 2. The three ways to talk to a running compositor

### 2.1 The image (canonical)

This is not a theory: StumpWM has shipped it for X11 for two decades. `C-t :` in a running
StumpWM is `eval` — an input box whose text is read and evaluated on the spot, in
`STUMPWM-USER` — and its rc file is Lisp loaded at startup, so a keystroke, a file and a
REPL form are the same mechanism (`docs/prior-art.md`). What that precedent also shows is
where the wire creeps back in: for a real REPL a StumpWM user starts Swank from their rc and
connects an editor to *that*, and `stumpish` is the shell client for it. §2.2 is the same
transport without the server vocabulary — Lisp text in, printed values out.

Attach SLY/SLIME to the compositor's SLYNK server and use it like any other Lisp process:
inspect the scene tree, redefine a layout function, look at a client's surface state, fix a
bug in a running session.

```lisp
(rattoon:workspaces)                          ; the workspaces of the focused output
(mapcar #'rattoon:workspace-name *)           ; CLOS readers, not string keys
(describe (rattoon:focused-window))
(rattoon:reload-config)
```

Discipline (because a compositor is a real-time-ish server):

- Evaluations run **between dispatches**, not inside a protocol handler (D9).
- Long work is posted to the reactor (`reactor:post`), which runs it at the top of a
  cycle and returns immediately, rather than blocking the loop.
- The debugger is available to a human who asked for it.  Sitting in a debugger prompt stops
  all clients — that is a property of the architecture, not a bug, and it is why the eval
  channel below never enters one.

### 2.2 The eval channel (scripts, tools, tests)

A Unix socket that reads s-expressions and returns the values of the evaluations.  It is
opt-in: `rattoon --eval-socket [PATH]` opens it, and with no path it is
`$RATTOON_SOCKET` or `rattoon-eval.sock` beside the Wayland socket.

```sh
$ printf '(rattoon:focus-window :direction :down)' | socat - UNIX-CONNECT:$RATTOON_SOCKET
NIL

$ printf '(mapcar (function rattoon:workspace-name) (rattoon:workspaces))' | socat - UNIX-CONNECT:$RATTOON_SOCKET
("1" "2" "3")

$ printf '(rattoon:switch-workspace "12")' | socat - UNIX-CONNECT:$RATTOON_SOCKET
;;; error: no workspace named or numbered "12" on output "output-1"; the workspaces are 1, 2, 3
```

- **Wire format:** forms in, printed values out; every value of a form is `PRIN1`ed on one
  line, and several forms in one write are answered in order.  Errors are printed as
  `;;; error: <condition>` comments so a shell script sees them without a parser.  Multi-line
  forms and a form split across two reads work because the reader, not a line splitter,
  delimits them.
- **Execution:** the read handler only reads.  A form is evaluated from a reactor command, at
  the top of a cycle where no protocol handler is on the stack (D9), with a wall-clock
  deadline (`--eval-deadline`, default 5 s) that interrupts a runaway form.  Interrupting Lisp
  is a blunt instrument: the state the form already changed stands.  The session is otherwise
  untouched -- the test suite runs `(loop)` past the deadline and then asks for `(+ 2 2)`.
  The deadline is deliberately below the stall guard's limit (`*stall-seconds*`, 10 s), so a
  form that overstays is reported by the channel rather than counted against the session; a
  deadline raised past the limit makes the form a stalled cycle, and the guard ends the
  session (D240).
- **No debugger, no thread control, no interruption of live handlers.**  Errors are values.
- **Auth:** the socket file is mode 0600 in the per-user runtime directory, and the peer's
  uid is read with `SO_PEERCRED` and must be this process's; a peer of another uid is
  logged and closed before it reaches a connection object.  There is no token file: the
  directory's mode and the uid check are the whole answer, and both are checked.
- **Read-only (`--eval-read-only`):** a form whose head is a definition, assignment or load
  (`setf`, `defun`, `load`, …) is refused with `;;; error: the channel is read-only`.  It is
  a guard against a script that meant to query, not a sandbox: a mutation reached through
  a function call is not seen, and there is no command registry to consult.
- **Logging:** every evaluation logs the peer pid and the form at `:debug`, a connection and
  a refusal at `:debug`/`:warn`, and the channel's opening and closing at `:info`.
- **Lifetime:** the channel belongs to the session -- `stop` closes its connections and
  removes the socket file -- and `(rattoon:session-eval-channel session)` is the object.
  A stale socket left by a session that crashed is replaced; one somebody is listening on is
  refused rather than taken over.

Since the transport is just Lisp text, there is no client library to write or version:
`socat`, `nc`, `emacsclient --eval`, or a five-line Lisp script all work. There is no
wrapper program: a script writes `(rattoon:focus-window :direction :down)` as one line and
reads the printed value.

**The human REPL** is separate and equally opt-in: `rattoon --slynk [PORT]` starts a SLYNK
server on 127.0.0.1 (port 4005 by default) and an editor attaches to it.  SLYNK is not a
dependency of the system -- it is loaded on demand -- so a session that does not ask never
pays for it, and one that asks on a machine without it logs what to install and keeps
running.  The two are different contracts: SLYNK is a full Lisp session for a person and its
debugger is available; the eval channel never enters one.

### 2.3 Wayland clients (bars, launchers, lockers)

Panels, notification daemons, launchers and lock screens stay **separate Wayland clients**,
not in-image code, so a crash in a bar does not take the session with it. They talk to the
compositor through protocols, not IPC: `wlr-layer-shell`, `wlr-foreign-toplevel` (window
list and activation), `xdg-activation`, `ext-session-lock`, `wlr-screencopy`.

A bar written in Lisp may use the eval channel to ask for workspace state, or simply keep its
own connection and subscribe by evaluating one form:

```lisp
;; sent once over the eval channel; the closure lives in the compositor and writes
;; events to the caller's stream
(rattoon:subscribe
 (lambda (event)
   (print-event-to-my-socket event)))
```

That is the entire "event bus": a closure and a stream. It has no schema, no version, no
subscription registry, and no backpressure logic beyond what the stream itself does.

### 2.4 Compatibility, only where someone actually needs it

If a third-party bar requires a foreign protocol (`swaymsg`'s IPC, say), the answer is a
small compatibility *adapter* maintained outside the compositor's core — phase 7, only on
request, only as far as a real tool needs. It is not the architecture.

## 3. Stability surface

Functions are the API, so the API is discoverable and documented in the ordinary way:

- Package `rattoon` exports the stable commands, queries and layout protocol, each with a
  docstring and a real lambda list: the session (`start`, `run`, `advance`, `stop`), the
  model (`workspaces`, `workspace-windows`, `workspace-frames`, `workspace-designator`,
  `workspace-name`, `workspace-number`, `workspace-type`, `outputs`, the frame accessors),
  the commands a key calls (`focus-window`, `move-window`,
  `switch-workspace`, `set-layout`, `move-window-to-workspace`, `close-window`,
  `maximize-window`, `overview-toggle`), the configuration surface (the setters,
  `compositor-config-file`, `reload-config`), and the four layout generics with the
  geometry helpers a policy builds on.  §5.5 is the table of which package holds what.
- `(documentation 'rattoon:focus-window 'function)` and `(apropos "WORKSPACE")` answer
  "what can I call?" without reading a protocol document.  A test holds the promise: every
  exported function answers `DOCUMENTATION` (slot accessors included -- a `DEFSTRUCT`
  accessor's docstring is attached to its name by the file that defines it), a documented
  command has a docstring, and an advised command keeps the docstring advice would
  otherwise cover with its dispatcher.
- Internal functions and modules are not exported; a script that reaches into them with
  `::` is on its own, which is a much smaller promise than a versioned IPC schema and
  costs nothing to make.
- Deprecation is a warning from a function, not a protocol version bump.

## 4. Safety, honestly

Evaluating a form in the compositor is exactly as powerful as running a shell as that user.
That is the trade: no schema, no sandbox, full power.

- The channel is **opt-in** (`--eval-socket` on the command line) and off unless asked
  for, so a default session has no listener at all.
- Mode 0600 + peer-credential check means sandboxed applications (Flatpak, etc.), which get
  a private `$XDG_RUNTIME_DIR`, cannot reach it.
- `--eval-read-only` refuses a form whose head is a definition, assignment or load; it is
  advisory (documented as such) and exists to protect against accidents, not attackers.
- The deadline protects the loop from `(loop)`; it cannot make an interrupted mutation safe,
  so forms are expected to be short.  A form that runs long is interrupted and answered with
  the error, and the session keeps its state -- including whatever the form had changed.

**Sandboxed Wayland sockets.**  A sandbox engine (Flatpak, a portal wrapper, a test) can use
`wp_security_context_manager_v1` to hand the compositor a separate listening socket.  The
listener is validated and then owned by the display, so clients accepted on it are tagged
with the sandbox engine, application id and instance id even after the creating client
disconnects; `close_fd` hangup ends accepting.  Those clients do not see the
security-context manager global and cannot create a nested context (the bind request
answers `nested`).  Their log lines carry `sandbox <engine>, app <id>, instance <id>` beside
the connection id and pid.

A sandboxed connection is restricted to a baseline set of ordinary capabilities -- window
and rendering protocols, focused input, `wl_data_device_manager` clipboard use, output
discovery, idle inhibition and activation -- while compositor-wide authority (screen
capture, layer shell, session lock, input-method and virtual-input ownership, data-control
clipboard managers, output management, DRM leasing and the security-context manager itself)
stays hidden.  The baseline is an allowlist, so a protocol added later remains hidden until
reviewed.  A display's global policy is consulted both when registries are announced and
when a client guesses a hidden numeric name to bind it (refused as `invalid_object`).
`ADD-SECURITY-RULE` / `DEFINE-SECURITY-RULE` grants extra globals to matching sandbox
contexts (D359), as described in §5.6.

**Crash reports and state dumps.**  An unhandled error in the session loop writes a crash
report to `$XDG_STATE_HOME/rattoon/crashes/` (mode 0600) before the condition is signalled
again, and the process exits 70 rather than printing the command-line usage as if the
arguments were wrong.  The report names the time, reason, condition, backtrace and a state
dump of the clients, resources, globals, outputs and surfaces; a stalled loop writes a
reason-only report before its emergency exit.  From a live REPL, `(cf:dump-state
*compositor*)` prints the same snapshot.  The report directory is independent of the
configuration, and tests or embedders can bind `rattoon:*crash-report-directory*`.

## 5. Configuration (D11, D141)

**Status (D139, D141, D183, D188, D222).**  Implemented and tested: the evaluated Lisp
config in `RATTOON-USER`, the setters that change the running compositor, hooks, advice,
the plugin loader and `plugin-unload`, `reload-config` with SIGHUP and a file-watch
trigger, and `:reapply t`-style reapplying through `ADD-WINDOW-RULE`.  What is not done is
listed in §5.5.  The gap analysis against Umbriel's configuration options and the staged
plan to close it are in `docs/umbriel-config-plan.md` (Phase 1.1 landed in D296, Phase
1.2 in D297).

### 5.1 The file is Lisp, and loading it is the configuration

**Which file.**  A session with no `--config` reads, in order: `$XDG_CONFIG_HOME/rattoon/init.lisp` (usually `~/.config/rattoon/init.lisp`); the first `rattoon/init.lisp` under `$XDG_DATA_DIRS` (`/usr/local/share:/usr/share` by default); and then the configuration shipped in this tree, `rattoon/config/init.lisp` (D190).  The last is a *typical* starting point, not a minimum: a full key map, a dynamic workspace set with layouts, gaps and rounded borders, window and layer rules, a bar and wallpaper at startup, and an idle policy that locks.  Copy it to `~/.config/rattoon/init.lisp` and edit; the built-in defaults (Alt+Escape, Alt+j/k, Alt+1..9) remain underneath whatever the file says.

`init.lisp` is loaded into the image and evaluated.  That is the whole configuration model: whatever the image can do, the file can do -- define a function, redefine one, add a hook, advise a command, load a plugin, compute a value.  This is the Emacs arrangement, chosen for the same reason: a configuration language with an escape hatch has the syntax of code and the power of neither.

There is no schema, no reader and no checker.  Each component has a setter, and the setter changes the running compositor as it runs:

| Component | Setter |
|---|---|
| the default layout, and the session-wide layout policy | `(set-default-layout TYPE &rest OPTIONS)` |
| a workspace's layout | `(set-workspace-layout WORKSPACE TYPE &rest OPTIONS)` |
| a workspace declaration | `(define-workspace NAME-OR-:number &rest OPTIONS)` |
| a named scratchpad | `(define-scratchpad NAME-OR-:name &rest OPTIONS)` |
| an output's default layout, enabled state, position, mode and refresh, scale, startup focus, VRR policy, tearing and direct-scanout gates (scale may be fractional) | `(configure-output NAME &rest OPTIONS)` |
| a virtual output | `(add-virtual-output &rest OPTIONS)`, `(remove-virtual-output NAME)` |
| the session's chrome | `(set-decoration &rest OPTIONS)` |
| the shared colour palette | `(set-colors &rest OPTIONS)` |
| the session's blur policy | `(set-blur &rest OPTIONS)` |
| motion: curve names, effect names, defaults and per-event tables | `(set-animations &rest OPTIONS)`, `(define-curve NAME SPEC)`, `(define-effect NAME &rest OPTIONS)` |
| the session's spacing | `(set-gaps &rest OPTIONS)` |
| the session's tab behaviour | `(set-tabs &rest OPTIONS)` |
| the session's workspace behaviour | `(set-workspaces &rest OPTIONS)` |
| the overview and the window switcher | `(set-overview &rest OPTIONS)`, `(set-switcher &rest OPTIONS)` |
| the idle policy | `(set-idle-policy &rest OPTIONS)` |
| the session's lid event commands | `(set-events &rest OPTIONS)` |
| managed Xwayland | `(set-xwayland &rest OPTIONS)` |
| the threaded input/KMS path | `(set-threads :enabled t)` / `(set-threads :enabled nil)` (VT default threaded; input swaps live, KMS falls back live or opens threaded) |
| the keyboard | `(set-keyboard &rest OPTIONS)` |
| the pointer and its devices | `(set-pointer &rest OPTIONS)` |
| the session's pointer behaviours | `(set-input &rest OPTIONS)` |
| the pointer's picture | `(set-cursor &rest OPTIONS)` |
| the output hot corners | `(set-hot-corners &rest OPTIONS)` |
| the drag modifier | `(set-drag-modifier :super)` |
| the environment of started programs | `(set-environment-variables NAME VALUE ...)` |
| a window rule | `(add-window-rule &rest OPTIONS)` |
| a layer rule | `(add-layer-rule &rest OPTIONS)` |
| a security-context grant rule | `(add-security-rule &rest OPTIONS)`, `(define-security-rule &rest OPTIONS)` |
| a key | `(define-key KEY &body BODY)` or the table-form plist below |

`SET-THREADS` (or `--threads` / `--no-threads`) selects the threaded input/KMS path
(D347, D348, D351).  A VT session uses the threaded path by default; headless and nested
sessions stay single-threaded.  An explicit flag is present in the parsed command line
only when given; `--no-threads` is the diagnostic fallback that starts a VT session
without either worker, and `--threads` spells the VT default out.  The session mode's
default is stored separately, so a reload whose file omits `SET-THREADS` returns to that
default (threaded on a VT, single-threaded for headless/nested), while
`(set-threads :enabled nil)` selects the single-threaded fallback and
`(set-threads :enabled t)`/`(set-threads t)` requests threaded.  A reload or direct
setter that changes the request replaces the live input driver once after the file has
run; on a VT it also moves every screen on every live KMS card back to the single-thread
presenter through the fallback path when the request is NIL (D351).  A card opened
single-threaded is not promoted live; turning the request back on after a fallback takes
effect for the KMS worker at the next VT start (D348 point 11).  Diagnostics for both
workers are visible in `(cf:dump-state)` and over the eval channel (`threads:`/`workers:`
sections), and the stall guard watches the main and worker heartbeats (D350).

`SET-DEFAULT-LAYOUT` also takes the session-wide layout keys `:new-exits-fullscreen`,
`:client-maximize` and `:struts`, which apply to every layout and every workspace rather than
to the policy object (D313); a later `SET-DEFAULT-LAYOUT` that omits one keeps its
previous value, and a reload resets all three before the file runs.  `SET-TABS` takes the
five session-wide tab choices `:default-display`, `:new-tab-position`, `:wrap-focus`,
`:scroll-switches-tabs` and `:middle-click-closes`, which are reset before a reload too
(D314).  `SET-WORKSPACES` takes the four session-wide workspace choices
`:back-and-forth`, `:empty-above`, `:skip-empty` and `:cross-output-switch`
(`:focus`, the default, or `:pull`), reset before a reload; `CONFIGURE-OUTPUT` takes the
per-output workspace keys `:cyclic-workspaces` and `:workspace-axis`, and the output-wide
`:default-layout` (a layout name or a list `(TYPE :option value ...)` carrying its options,
such as scrolling's `:default-extent-fraction`) (D315, D342, D343).
`DEFINE-WORKSPACE` declares a workspace's name, optional number, output, type
(`:desktop` or `:group`), persistence, layout and per-workspace `:tabs` overrides;
declarations replace the built-in empty dynamic workspace and are remembered for
hotplugged and returning outputs (D342).

Every setter is an ordinary function except `DEFINE-KEY`, which is a macro because its body is code that runs when the key is pressed.  A binding's action is Lisp, so it can call any function the image has:

```lisp
(define-key "Super+Return" (launch "kitty"))
(define-key "Super+q"      (close-window))
(define-key "Super+Ctrl+l" (adjust-master-ratio 0.05))
```

A binding may instead be a table form when the form after the spec starts with a
keyword (D339):

```lisp
(define-key "Super+Escape" :unbind)
(define-key "XF86AudioRaiseVolume"
  :action (volume "5%+") :allow-when-locked t)
(define-key "F13"
  :action (spawn "wpctl" "set-mute" "@DEFAULT_AUDIO_SOURCE@" "0")
  :release (spawn "wpctl" "set-mute" "@DEFAULT_AUDIO_SOURCE@" "1")
  :repeat nil)
(define-key "Super+Space"
  :action (overview-toggle) :cooldown-ms 150 :allow-when-inhibited t)
```

`:action` and `:release` each take one Lisp form evaluated when the key is pressed or
released; wrap several forms in `progn`.  A `:release` binding consumes the press,
remembers the binding, runs the release form when the key comes up and consumes that
release too; `:action` may be omitted when only `:release` is wanted.  The release action
runs only if the binding is still allowed in the state at release time, so a locked
session skips it unless `:allow-when-locked` is set; the release stays consumed either
way because the client never saw the press.  `:repeat t` runs the press action again at
the seat's repeat rate after its repeat delay while the key is held, subject to
`:cooldown-ms` (a non-negative integer) suppressing repeated press or release actions
while still consuming the chord; press and release have separate cooldown clocks.
Omitting `:repeat` means NIL — one action per press, preserving rattoon's earlier
behaviour and unlike Umbriel's default of repeating.  `:allow-when-locked t` lets the
binding run while the session is locked (respecting any cooldown), and
`:allow-when-inhibited t` keeps it available while a focused client inhibits keyboard
shortcuts; ordinary bindings still go to the client in that state.  A `:release`
binding armed before a reload keeps its release action until the key is released, even
if the binding was replaced or removed, unless the new file explicitly `:unbind`s the
chord.  `:unbind` on its own removes the press and release phases of that chord at load
time without intercepting future keys; unbinding an inherited (built-in or runtime)
binding restores it at the next reload unless that file still unbinds it.  A scroll
binding (`ScrollUp` etc.) honours `:cooldown-ms` on top of the session's 150 ms
one-gesture cooldown.

Submaps, mouse and wheel chords, modifier-only chords and layout-aware matching extend
the same table (D344):

```lisp
(define-key "Super+r" (submap "resize"))          ; enter a named submap
(define-key "submap[resize],Super+h" (move-window :direction :left))
(define-key "submap[resize],Escape" (submap :reset))
(define-key "submap[resize],Super+Return"         ; post-action transition
  :action (close-window) :submap :reset)
(define-key "Super+MouseBack"
  :action (focus-next-window) :release (focus-previous-window))
(define-key "Super+WheelUp" (switch-workspace :previous))
(define-key "Super" (overview-toggle))            ; tap Super alone
```

A leading `submap[NAME]` (with an optional comma after the bracket) binds a chord only
while NAME is the active submap; the table form's `:submap NAME` or `:submap :reset`
applies a transition after its action runs. The `SUBMAP` function is also an ordinary
command a binding body can call, and a default-context binding whose action is literally
`(submap :reset)` keeps matching from inside a submap as an emergency exit. Submaps form
a stack: entering a name pushes onto it and `:reset` pops one level; bindings in the
default context do not match inside a submap except that reset exit. `:unbind` is scoped
to the submap named in its chord, and a reload returns to the default context before the
new file runs.

Mouse chords are named `MouseLeft`, `MouseRight`, `MouseMiddle`, `MouseBack` and
`MouseForward`; wheel chords are `WheelUp`, `WheelDown`, `WheelLeft` and `WheelRight`,
accepted as aliases for rattoon's `ScrollUp`, `ScrollDown`, `ScrollLeft` and
`ScrollRight` names. Both require a modifier, so a file cannot swallow ordinary pointer
input; a mouse press consumes its press and release, supports `:release`, and is matched
before the switcher, grabs and pointer policy (while the session is locked only
`:allow-when-locked` matches; keyboard-shortcuts inhibition does not suppress mouse
chords). A modifier-only chord names one modifier alone, such as `Super`, `Alt`, `Ctrl`
or `Shift`: its action runs on the modifier's release only if no other key, pointer
button or scroll intervened, it cannot carry `:release`, and repeat is disabled. Repeat
is likewise disabled for wheel chords and bindings with a post-action submap transition,
matching Umbriel; a mouse chord may still ask for `:repeat t`.

Shortcut matching with a real device code consults the effective layout's level-zero
symbol and, when that symbol is not printable ASCII, the first printable ASCII symbol
for the same physical key in another configured layout; an ASCII symbol from the active
layout is authoritative and no unconfigured Latin layout is invented. A test or script
that calls `CF:INJECT-KEY` with no code matches the explicit keysym name it names.

Nothing evaluates a value at a different time from ordinary Lisp: `(set-default-layout :master :master-count (if wide-screen-p 2 1))` passes the result of the expression.  A list-valued option is a list, so a `:tabs` option is written `'(:default-display :tabbed)` or `(list :default-display :tabbed)`, the way any other function call takes a list.

### 5.2 Shape

```lisp
;; ~/.config/rattoon/init.lisp

(configure-output "eDP-1" :mode "1920x1200" :scale 1)
(configure-output "HDMI-A-1" :mode (list 1920 1080) :scale 1 :position '(1920 0))

(set-default-layout :master :master-count 1 :master-ratio 0.6)
(set-workspace-layout "3" :scrolling
                      :extent-presets '(1/3 1/2 2/3 1) :default-extent 1/2)
(set-gaps :width 8 :margin 12)

(define-workspace "1" :output "eDP-1" :layout :dwindle)
(define-workspace "chat" :number 10 :output "HDMI-A-1" :type :group
                  :layout :master :master-count 2
                  :tabs '(:default-display :tabbed))
(define-workspace :number 4 :output "eDP-1" :layout :master :gaps 0)

(set-colors :text-primary "#e8e8ea" :text-muted "#8a8a92"
            :border-focused "#7aa3ff" :border-unfocused "#292933")
(set-decoration :border-width 2 :radius 6
                :border-active "#4c7899" :border-inactive "#2f343f"
                :bar :auto :bar-height 26)
(add-window-rule :app-id "firefox" :workspace "2")
(add-window-rule :title "Picture-in-Picture" :float t :size "640x360")
(add-window-rule :app-id "pavucontrol" :decoration '(:bar :never))
(add-layer-rule :namespace "waybar" :layer :top :hide t)
(add-layer-rule :namespace "swaybg" :layer :background)

(set-idle-policy :timeout 300 :blank 600
                 :lock-command '("swaylock" "-c" "101010"))
(set-xwayland :enabled t)
;; (set-threads :enabled nil) ; VT sessions are threaded by default (D351); --no-threads is the fallback
(set-keyboard :layout "us" :variant "colemak" :repeat-rate 25 :repeat-delay 600)
(set-pointer :accel-speed 0.2 :accel-profile :adaptive :natural-scroll t
             :focus-mode :sloppy :focus-delay 0.15)
(set-input :middle-click-paste t :client-window-drag t :tiled-edge-resize t)
(set-cursor :size 24 :theme "Adwaita" :follows-focus t)
(set-drag-modifier :super)
(set-environment-variables "MOZ_ENABLE_WAYLAND" "1"
                           "GDK_BACKEND" "wayland"
                           "QT_QPA_PLATFORM" "wayland;xcb")

(define-key "Super+Return"  (launch "kitty"))
(define-key "Super+q"       (close-window))
(define-key "Super+j"       (focus-window :direction :down))
(define-key "Super+Shift+j" (move-window :direction :down))
(define-key "Super+1"       (switch-workspace "1"))
(define-key "Super+Escape"  (lock-now))
```

A workspace is declared with `DEFINE-WORKSPACE`: its name (or `:number`, which defaults
the name to the number written as a string), `:output`, `:type` (`:desktop` or `:group`),
`:layout` with its options, `:tabs` overrides and `:persistent` (true by default;
`:persistent nil` makes it dynamic).  An omitted `:number` takes the lowest free positive
number.  Declaring workspaces replaces the built-in single empty dynamic workspace;
undeclared workspaces are created on demand and pruned when empty while one workspace per
output is always kept.  A workspace belongs to exactly one output (D342):

```lisp
(define-workspace "web"  :number 1 :output "HDMI-A-1" :layout :dwindle)
(define-workspace "chat" :number 2 :output "HDMI-A-1" :type :group)
(define-workspace "code" :number 1 :output "eDP-1"   :type :group)
```

The file is evaluated in `RATTOON-USER`, which uses `RATTOON`, `RATTOON.CONFIG` and
`RATTOON.INIT`, so a definition, a setter, a compositor command, a hook and a plugin call
all read without a package prefix.  A file may be nothing but setters, or it may do more:

```lisp
(load-plugin "media-keys")

(defun workspace-name (index)
  (if (zerop index) "main" (format nil "~D" index)))

(set-default-layout :master :master-count (if (wide-screen-p) 2 1))
(define-key "Super+1" (switch-workspace (workspace-name 0)))

(add-hook *startup-hook*
          (lambda (compositor)
            (declare (ignore compositor))
            (spawn "waybar")))
```

### 5.3 Loading and reloading

```
reset the session to a fresh file's state → evaluate the file → run config-reloaded-hook
```

- **There is no configuration object.**  `BEGIN-CONFIGURATION` removes what the previous
  file installed -- its keys, rules, layer rules, templates and session settings -- and
  puts the layouts back to the built-in default.  It does not replace existing workspaces
  or move a client; a reload updates workspace declarations in place and adds or removes
  what the new file declares.  Then the file is evaluated, and each setter changes the
  compositor as it runs.
- **A form that signals stops the load.**  The forms before it have already done what they
  did, exactly as at a REPL; the loader reports the condition with the file, and the
  session keeps running.  There is no rollback, because there is no second state to roll
  back to.
- **Rules apply to new windows** unless `:reapply t` says otherwise, in which case adding
  the rule moves the windows it names to where it says they belong.
- **Triggers:** `SIGHUP` (reload), `(rattoon:reload-config)`, and an edit on disk, which a
  one-second poll of the file's write date notices.  A file that fails to load is reported
  once (the date is recorded before the attempt) rather than every second.
- **Failure at startup:** the session was already created, so `START` tears it down and
  signals the condition.  A reload leaves the session running with the changes made so far
  unless `--debug-config` asked for the debugger.

### 5.4 Diagnostics

- `rattoon --check-config [path]` evaluates the file against a throwaway headless
  compositor, exit 1 when it signals.  Because a configuration is code and its setters
  change a session, that throwaway session is the only honest check; the hooks it
  installed are removed before it returns.
- A load failure names the file and the condition that was signalled.  With
  `--debug-config` the condition reaches the debugger instead, which is what a terminal
  wants and what a session manager must not have.
- Warnings (a theme without a file, an output that is not connected, an XKB layout that does
  not compile) are logged and do not abort.
- `(rattoon:compositor-config-file)` names the file the running session is on, and the
  running image is the source of truth: `(rattoon:workspaces)`, `(rattoon:screens)` and the
  key table are ordinary readers.

### 5.5 Extending rattoon: functions, redefinition, hooks and plugins

**Status:** implemented (D141, D183, D188, D222; supersedes D140's opt-in default and
D11's read-as-data default).  What exists: evaluation in `RATTOON-USER`, the setters in the
files they configure, the six hooks with `add-hook`, `remove-hook` and `run-hooks`, advice
with `advise`/`unadvise`, `load-plugin` and `plugin-unload`, and
`(rattoon:reload-config)` with SIGHUP and a file-watch trigger.  What does not: an ASDF
system offered from the plugin directory, a sandbox, an early-init file, a package manager
and code rollback.

**One language, a few conventions.**  The file is Lisp.  The setters are functions in
`RATTOON.CONFIG`, and `RATTOON-USER` uses `RATTOON`, `RATTOON.CONFIG` and `RATTOON.INIT`, so a
file may be any mix of:

- setters: `set-default-layout`, `define-workspace`, `define-key` and the rest of §5.1;
- `defun`, `defmacro`, `defmethod`, `setf`, loops and condition handling, with definitions
  living in `RATTOON-USER`;
- `(load-plugin "name")`, which loads `$XDG_CONFIG_HOME/rattoon/plugins/name.lisp` into
  `RATTOON.PLUGIN/NAME`.  `*plugin-path*` is the load path; `load` and `require` are the
  other ways in, and an ASDF system placed in the plugin directory loads with
  `(asdf:load-system ...)`.  There is no package manager: a plugin is a file, a package and
  a contract, not an archive entry.

**Hooks.**  Events the compositor raises have hook variables, named with a `-hook` suffix,
and `add-hook` (`:append` for order), `remove-hook` and `run-hooks` work on them.  The hooks
are `*startup-hook*`, `*config-reloaded-hook*`, `*window-mapped-hook*`,
`*window-closed-hook*`, `*workspace-switched-hook*` and `*focus-changed-hook*`.  A hook is
how a plugin reacts to a window without redefining the function that placed it.

**Advice.**  `(advise 'rattoon:switch-workspace :around ...)` wraps a named function with
`:before`, `:after` or `:around` code, and `unadvise` removes it.  One piece of advice per
position, which is what makes a reload idempotent.  A documented generic is still better
served by a method; advice is for the plain functions and commands that have no method
dispatch.

**What an extension may do.**

- **Define a command.**  `(defun volume-up (&optional (step 5)) "Raise the volume by STEP."
  ...)` defines an ordinary function in `RATTOON-USER` (or a plugin's package).  A binding
  calls it like any other function; the function's lambda list is the only check, because
  there is no registry or schema between the key and the call.
- **Define a layout.**  Subclass `rattoon:layout`, specialize `layout-frame-rects` (and,
  when it differs, `layout-insertion`, `layout-display` or `layout-boundaries`), and
  register a name with `rattoon:define-layout`; the name is then a `:layout` option.  The
  geometry is arithmetic, so it is testable without a screen.  §5.7 is the whole story.
- **React through hooks and advice** instead of patching a function that already has a name.
- **Redefine a built-in function or method**, including `rattoon:focus-window` or a layout
  method.  It is supported and it is how the compositor itself is developed.

**The extension API, in one table.**  Everything a configuration or a plugin may rely on is
exported from one of three packages: `RATTOON.CONFIG` holds the setters, `RATTOON.INIT` the
hooks, advice and plugin loader, and `RATTOON` the compositor -- its queries, its commands,
its setters and the layout protocol.  A plugin's package uses `CL`, `RATTOON.CONFIG` and
`RATTOON.INIT`.

| To | Call | Package |
|---|---|---|
| set the session | `set-default-layout`, `set-workspace-layout`, `define-workspace`, `define-scratchpad`, `configure-output`, `add-virtual-output`, `remove-virtual-output`, `set-decoration`, `set-colors`, `set-blur`, `set-animations`, `define-curve`, `define-effect`, `set-gaps`, `set-tabs`, `set-workspaces`, `set-overview`, `set-switcher`, `set-idle-policy`, `set-session`, `set-events`, `set-xwayland`, `set-keyboard`, `set-pointer`, `set-input`, `set-hot-corners`, `set-cursor`, `set-drag-modifier`, `set-environment-variables`, `add-window-rule`, `add-layer-rule`, `add-security-rule`, `define-security-rule`, `define-key` | `rattoon.config`, `rattoon` |
| react to an event | `add-hook`, `remove-hook`, `run-hooks`, and the six `*...-hook*` variables | `rattoon.init` |
| change a function you do not own | `advise`, `unadvise`, `advised-p` | `rattoon.init` |
| load another file | `load-plugin`, `plugin-unload`, `*plugin-path*` | `rattoon.init` |
| define a layout | `layout` (the class), `layout-frame-rects`, `layout-insertion`, `layout-display`, `layout-boundaries`, `define-layout`, `register-layout`, `layout-types`, `layout-documentation`, `make-layout` | `rattoon` |
| build geometry for a layout | `inset-rect`, `split-rects`, `tile-sizes`, `cascade-rect`, `centred-window-rect`, `clamp-frame-rect`, `pair-frames-with-rects` | `rattoon` |
| read the model | `workspaces`, `workspace-named`, `workspace-name`, `workspace-number`, `workspace-type`, `workspace-output`, `workspace-persistent`, `workspace-designator`, `workspace-windows`, `workspace-frames`, `workspace-shown-windows`, `workspace-layout-setting`, `workspace-focused`, `focused-window`, `window-context`, `compositor-config-file` | `rattoon` |
| drive the session | `focus-window`, `move-window`, `switch-workspace`, `move-window-to-workspace`, `move-workspace-to-output`, `create-workspace`, `delete-workspace`, `set-layout`, `cycle-layout`, `adjust-master-ratio`, `cycle-extent`, `scroll-layout`, `maximize-window`, `minimize-window`, `close-window`, `overview-toggle` | `rattoon` |
| change focus | `focus-change`, `reconcile-focus` | `rattoon` |
| start a program | `spawn`, `spawn-command`, `program-found-p` | `rattoon.init` |

**When it runs.**  Command-line flags choose what must exist before anything else -- the
output, its size, the workspace count -- and the session is created first.  The file is then
loaded into that session; `startup-hook` runs once the session can draw and the
configuration has been evaluated.  A definition takes effect on the next dispatch.

**Errors and reload.**  A form that signals is reported with its file; the forms before it
have already changed the session, and the session keeps running.  `reload-config` resets
what the previous file installed, then evaluates the file afresh: definitions are
redefined, a definition the new file no longer contains stays in the image until restart,
and the workspace declaration set changes only when the new file installs declarations.  A reload evaluates under a
fresh generation and removes the previous load's hooks and advice, so a file that repeats
`(add-hook ...)` has one copy of it.  There is no rollback of definitions or of a partial
load: code applies as it is evaluated (D140, D222).

**Security.**  The config is trusted local code with the compositor's authority, the way
`init.el` is.  The boundary is the file's ownership and the user's own home directory, not a
sandbox.  The eval channel remains separately opt-in and authenticated (§2.2).  A file
pasted from a wiki is code; the answer to that is a recoverable startup, not a different
language.

**Not built.**  No sandbox, no early-init file, no package manager, no code rollback.

### 5.6 The window model: workspaces, frames and tabs (D142-D157, D342)

Four objects decide where a window goes, and each one owns one question.  They are worth
knowing before writing a configuration, because every binding eventually names one of them.

**An output owns an ordered workspace set.**  An output holds workspaces directly; there
is no region tree and no split.  Each workspace has a unique positive-integer number that
stays stable while it lives, a unique name defaulting to the number written as a string, a
type (`:desktop` or `:group`), one layout, its frames, floating frames, focus and memory.
The output shows one selected workspace at a time.  A workspace can be referenced by its
object, its name, its positive number or `:next`/`:previous`, in rules, bindings, setters
and commands (D342).

**Workspace type.**  A workspace is one of two kinds (D142, D342):

- `:desktop` -- conventional virtual desktops.  A client is in one workspace; selecting
  another workspace hides it, and assigning it to a second workspace moves it.
- `:group` -- a tag set, in the StumpWM / `dwl` / `mango` sense.  A client may be in
  several group workspaces on one output at once and is arranged differently in each;
  selecting a group workspace shows every client that carries it.

A client is either in exactly one desktop workspace and no group, or in one or more group
workspaces and no desktop: assigning to a desktop clears every membership, assigning to a
group clears any desktop membership and keeps the other group memberships on that output.
The frames, layouts, overview and single-display rule are shared code, and a client's
memberships all live on one output (D145, D342).

**Workspace persistence and the default set.**  With no workspace declarations a session
starts with one empty dynamic `:desktop` workspace (number 1), not a fixed nine-workspace
inventory.  Undeclared workspaces are dynamic: adding a client to the selected dynamic
workspace ensures an empty workspace after it, numbered after the selected workspace even
if a lower number was freed; emptying a dynamic workspace removes the empty dynamic
workspace immediately after it; empty dynamic workspaces are pruned while the selected
workspace, the last workspace on an output and the ahead workspace are kept (D340).
Switching to an empty workspace changes instantly with no outgoing transition (D341).
While a slide, fade or reveal runs, client commits from focus redraws or suspension
changes keep both workspaces on the animation's path instead of snapping a node back to
its rest rectangle (D356).  Returning to a workspace snaps its frames to the layout they
have now rather than animating from the geometry they were last drawn at before the
workspace was hidden, and a following `move-window-to-workspace` hides the workspace it
leaves (D358).
`DEFINE-WORKSPACE` declarations replace that default; declared workspaces persist when
empty unless declared `:persistent nil`, and each output always keeps at least one
workspace (D342).

**A workspace arranges frames.**  A frame holds a stack of clients with one shown: one
client is an ordinary window, two or more are tabs, and zero is an **empty slot** (D144).
An empty frame is real: a user splits an empty frame into two, chooses one, and the next
launch fills it instead of going wherever the layout would have put it.  A workspace's lone
empty frame is the placeholder for its first client and draws no chrome, so a fresh desktop
shows the wallpaper rather than a full-screen frame; empty leaves created by splitting keep
their chrome so the slots stay visible (D310).  Where a client goes with no chosen frame is
the layout's answer -- appended in layout order for master/stack, split off the focused
frame with alternating axis for dwindle, cascaded for floating.

**Tabs join, order, wrap, switch and close.**  `SET-TABS` sets the session's tab
behaviour.  `:default-display` is `:normal` (the default) or `:tabbed`, which makes an
arriving tiled window join the target or focused frame as a tab instead of starting a new
frame; an explicitly focused empty slot is still filled and a `:float` rule still makes a
floating frame.  `:new-tab-position` is `:end` (the default) or `:after-active`, which
inserts a window joining an existing frame's stack beside the shown tab rather than at the
end.  `:wrap-focus` defaults true; NIL stops `ROTATE-FRAME` and a scrolling strip's cycle
buttons at the ends.  `:scroll-switches-tabs` defaults NIL (Umbriel defaults it true);
true uses a wheel notch over a frame's drawn bar to step through that frame's tabs, one
step per gesture, and focus the shown client.  `:middle-click-closes` defaults NIL; true
asks a tab's client to close on a middle click on its slot.  An omitted key keeps its
previous value while a file loads, and a reload resets all five.  A `DEFINE-WORKSPACE`
`:tabs` plist overrides any of the five for that workspace alone (D315, D342).

**Workspace behaviour.**  `SET-WORKSPACES` sets the session's workspace behaviour
(D315): `:back-and-forth` (NIL by default) makes selecting the workspace already shown
return to the previous one; `:empty-above` (NIL) makes an output holding a dynamic
workspace keep an empty workspace at the front as well as after the selected one;
`:skip-empty` (NIL) skips empty workspaces with `:next`/`:previous` while a direct choice
or a move still reaches one; and `:cross-output-switch` is `:focus` (the default) or
`:pull`, which decides whether switching by name to a workspace on another output moves
focus there or moves that workspace onto the current output (refusing a workspace whose
client is shared with another workspace).  Per output, `CONFIGURE-OUTPUT` takes
`:cyclic-workspaces` (an explicit NIL clamps at the ends, an explicit T wraps instead of
growing, and omitting it keeps the legacy fixed-wrap/dynamic-grow behaviour) and
`:workspace-axis` (`:vertical` or `:horizontal` for the overview tile order).

**Declared workspaces keep their own layout and tabs.**  `DEFINE-WORKSPACE` is the one
workspace declaration form (D342).  It records the workspace's name, optional `:number`,
`:output`, `:type`, `:persistent`, `:layout` with its options and a `:tabs` plist of the
five `SET-TABS` keys.  Declarations replace an output's built-in empty dynamic workspace
and are remembered as configuration rules, so a reload updates the same workspace objects
and a hotplugged or returning output rebuilds its declared workspaces with the same
names, numbers, types, layouts, tabs and persistence.

**A client is displayed once.**  Every client's memberships live in workspaces of one
output, and an output selects one workspace, so a client cannot appear twice across any
number of outputs; the rule is kept in the one function that changes membership rather than
checked afterwards (D145, D342).  Assigning a client to a `:desktop` workspace clears every
other membership; assigning it to a `:group` workspace clears any desktop membership and
keeps its other group memberships on that output.  A cross-output group assignment or
workspace move that would split a client's memberships is refused with an error naming the
client and the conflicting workspace, leaving state unchanged.

**The overview is a view.**  `(overview)` returns one entry per client per workspace it is
in: client, workspace, frame, rectangle, and whether it is the displayed one.  The
rectangles come from running each workspace's layout over its output area, so a client in
two group workspaces appears twice at two different places with exactly one entry
displayed, and a workspace that is not selected still reports where its clients would be.
`(overview-frames)` adds the empty frames, which are the drop targets.
`(overview-select entry)`, `(overview-move entry workspace :frame f)` and
`(overview-close entry)` are the click, the drag and the close; the drag is
`ASSIGN-CLIENT`, so the single-display rule and workspace type rules are what a drag obeys
(D146).

**The overview is drawn, and it is modal while it is up.**  `(overview-toggle)` -- or
`(overview-show)` and `(overview-hide)` -- covers the screen with a grid of tiles, one tile for
every workspace of every output, including the workspaces that are not on screen: that is the
point of opening it, since the output's other workspace is otherwise a switch away.  Inside a
tile the workspace's own arrangement is scaled to fit, each frame is a rectangle, an empty
frame is a rectangle and nothing else, and a window's frame carries a snapshot of its picture
with a label strip above it naming the workspace and, on a multi-output session, its output.  A frame with several windows draws a strip of tabs along its
bottom, one segment per window with that window's title, the shown one marked -- and a press
on a segment chooses that window, so a stack's other tabs are visible choices rather than
keyboard-only ones.  A frame with one window draws its title in the frame's own bar and
nowhere else, so what the overview shows is the frame's chrome scaled with the frame: a
decoration that draws no bar (titles switched off) gets no title in the overview either, and
the picture is the client's rectangle -- inside the border and the bar -- rather than the
frame's.  A bar's title is shaped at the bar's scaled size -- the decoration's own family and a
size proportional to the bar -- so the tile's title is the picture's, not the overlay's;
a strip scaled too short for the font gets none, because an ellipsis is not a name.  A
frame's close box is scaled with the frame too, and sits in the bar.  The overview's
colours come from the shared palette (`SET-COLORS`, D309) rather than fixed constants.
While it is up the overview owns the keyboard and
the pointer: Tab and j/k walk every client, h/l jump to the next tile with a client, Return
chooses the window under the ring, `c` closes it, Escape hides the overview, and a key it does
not use is swallowed rather than typed into a window the person cannot see.  The one press it
does not take is one the configuration has bound: a binding is the compositor's own key, so
the console chord (Ctrl+Alt+F1..F12) and a screenshot binding still run behind the overlay.
The console chord is also `:reserved` in the binding table, so it keeps working while a focused
client holds a `zwp_keyboard_shortcuts_inhibitor_v1` (D280).  The pointer
presses and releases are its too: a click chooses the picture it landed on, a drag of more than
four pixels carries the window to the frame under the pointer (a drop into another workspace is a
membership change, so the single-display rule and workspace type rules apply), and a drag also carries the window's
footprint under the pointer, while the drop ring says where it would land.  A press on a
frame's close box asks the window to close, and a click on the background closes the overview.
Every tile is built from the model when the overview opens, so it cannot disagree with the
screen, and the pictures are snapshots taken then -- a window dragged to another tile is the
picture the person picked up.  A window that closes while the overview is up rebuilds it
instead of taking it away: the picture of the window that has gone is removed, and the ring
stays on the window it was on or on the same position when that one has gone (D161, D206).

**Overview and switcher settings.**  `SET-OVERVIEW` names the overview's look: `:zoom`
(NIL, the default, fits each workspace into its tile as large as the tile allows; a
number from 0.1 to 0.75 caps the preview scale), `:titles` (default true; window titles
and tab labels in the tiles, while workspace labels remain) and `:close-buttons` (default
true; the close box drawn and hit-tested on each frame).  A setting updates an overview
already on screen, an omitted key keeps its previous value within a load, and a reload
restores the defaults.  Umbriel's `:background-blur`, `:workspace-wallpaper`,
`:shortcuts` and `:shortcut-keys`, nonzero scroll factors and `:right-button-pan` are
refused by name until the overview has a blurred backdrop, wallpaper mirroring, shortcut
badges or wheel/touchpad/pan navigation; the no-op values (NIL and 1.0) are accepted and
the refusal says which behaviour is missing (D354).  `SET-SWITCHER` configures the
framework's window switcher: `:mru` (default NIL, the focus-stack cycle order so one tab
chooses the next window; true lists the most recently focused first), `:show-caption`
(default true; each row's title), `:show-all-outputs` (default true; NIL limits the list
to the output under the pointer, falling back to the primary one) and
`:current-workspace-only` (default NIL; true limits it to each output's active workspace
through the framework's workspace seam, which rattoon answers from its model).  Its
`:style` modes, `:show-count`, `:show-app-icon` and `:colorize-icons` are refused by name
until those presentations and icons exist, their default NIL values accepted; a reload
restores the switcher defaults (D354).

A configuration describes the workspace set with `DEFINE-WORKSPACE`, and gives one
workspace its own layout with `SET-WORKSPACE-LAYOUT` (which takes an object, name, positive
number or `:next`/`:previous`).  Declarations may be called in any order and replace the
built-in empty dynamic workspace; later declarations and setters update the same workspace
objects rather than recreating them on a reload (D342).

Each workspace belongs to exactly one output, named by its `:output`.  The name is the
output's -- a DRM session names its output after the connector it programmed, `eDP-1` or
`HDMI-A-1` (on a later card, `<card>-<connector>` such as `card1-HDMI-A-1`, because two
cards can report one connector name), and a headless or nested session calls it
`output-1`.  `CONFIGURE-OUTPUT` names the screen's own mode and scale; `DEFINE-WORKSPACE`
takes `:output` and declares its workspaces on that output (an omitted `:output` uses the
focused output at load time, or the first output if none is focused):

```lisp
(configure-output "eDP-1")                        ; the laptop panel
(define-workspace "main" :number 1 :output "eDP-1" :layout :dwindle)
(define-workspace "chat" :number 2 :output "eDP-1" :type :group)

(configure-output "HDMI-A-1")
(define-workspace "media" :number 1 :output "HDMI-A-1" :layout :scrolling)
```

`CONFIGURE-OUTPUT` also names the screen itself: `:mode` is the output's size in layout
coordinates and `:scale` is how many device pixels each of them is, so `:mode "1920x1080"
:scale 2` asks a 4K panel for its own 3840x2160 mode and lays it out as 1920 by 1080.  The
scale may be fractional -- `3/2`, `1.5` or `"1.5"`, all stored as 3/2 -- and that is the
useful setting for a 4K panel that wants 2560x1440 rather than 1920x1080: the card still
gets its 3840x2160 mode, and naming only `:scale` keeps whatever mode the card prefers.
`:mode` may also carry a refresh rate, `"1920x1080@144"`, or name `:highest-refresh` or
`:highest-resolution`; a keyword asks the connector for its advertised modes and turns the
chosen physical mode into a layout size at the scale, while a connector without advertised
modes keeps the mode it has.  The refresh selects the offered mode nearest the requested
rate within one hertz.  `:position` is an `(X Y)` pair in logical coordinates; an output
without one is placed left to right after the previous output, and a configured position
survives later relayouts.  `:enabled NIL` stops drawing the output and gives it no pointer
while keeping its workspaces and windows; re-enabling starts drawing it again, and a
reload that omits the option re-enables it.  `:focus-at-startup t` moves the pointer to
that output's centre once, when the session starts; a reload does not repeat the move.
`:vrr` chooses variable refresh: `:disabled` (the default), `:always`, `:fullscreen` (while
the workspace the output shows holds a fullscreen window) or `:fullscreen-any` (while any
workspace on that output does); `:adaptive-sync t` and `NIL` remain aliases for `:always` and
`:disabled`, and `:vrr` wins if both are given.  A card without the `VRR_ENABLED` property
keeps its screen and logs why.  `:tearing` (default true) gates clients' `wp_tearing_control_v1`
request for this output, and `:direct-scanout` (default true) allows the VT backend to scan a
fullscreen client's buffer straight to the plane; `:direct-scanout NIL` makes it composite
and logs the scanout refusal as `:disabled`.  A reload that omits these options restores
the defaults.  `:default-layout` is the layout workspaces on this output start with, either
a name such as `:dwindle` or a spec list carrying options:

```lisp
(configure-output "HDMI-A-1"
  :default-layout '(:scrolling :default-extent-fraction 1/2))
```

A workspace's own `DEFINE-WORKSPACE :layout`, `SET-WORKSPACE-LAYOUT` or `SET-LAYOUT` wins
over the output default, which wins over the session's `SET-DEFAULT-LAYOUT`; the precedence
does not depend on which default was called first.  `:default-layout NIL` clears the
output's default, and a reload that omits the key does the same, returning its workspaces to
the session default (D343).
A call with settings and no workspace declarations names only that, which is how one file can
set a laptop panel's mode without also declaring its workspaces.  The mode is programmed when the file is
applied, which for a panel means one more modeset after the session's first; a mode the
monitor does not offer is logged and the screen keeps the one it has.  `:transform` is not
accepted yet: the framework records a transform and reports it but does not rotate rendered
pixels, so a configuration that named one would mislead clients.

A fractional scale is one number for the compositor and two answers for clients: `wl_output`
carries its ceiling (2 for 3/2), so a client that cannot draw fractionally renders at that
density and is sampled down rather than upscaled, while a client that speaks
`wp_fractional_scale_v1` is told 180/120 and draws at 1.5 times its layout size through a
viewport.  `wl_output.mode` is the device size, the layout size times the scale, rounded.

**Colour management and HDR** (D259) are framework seams today rather than a
`CONFIGURE-OUTPUT` option: an output carries a `cf:output-color-description` (sRGB by
default), `cf:set-output-color-description` changes it live, and clients using
`wp_color_manager_v1` can read it and declare their own surface encodings. The renderer
tone-maps a differing surface description into the output's description; `rattoon` does not
yet expose a setter for the HDR encodings, and the DRM backend does not yet program the
connector's HDR metadata blob.

**VRR and tearing control** (D260, D297): `:vrr` on `CONFIGURE-OUTPUT` chooses the display
feature policy, and `:adaptive-sync t|nil` is still accepted as the `:always`/`:disabled`
alias; the output records `cf:output-adaptive-sync-p` and the VT backend programs the
connector's `VRR_ENABLED` property, remembering the request across a VT switch.  `:fullscreen`
evaluates against the workspace the output is showing and `:fullscreen-any` against every
workspace on it, updated on config apply, window map/close, focus, fullscreen entry/exit and
workspace switches.  A windowed-fullscreen window keeps its ordinary slot and does not trigger the
output's `:fullscreen` policy (D330).  A focused window's matching `:vrr` rule overrides that output policy while the
window has keyboard focus: `:always` forces adaptive sync on, `:disabled` turns it off, and
`:fullscreen` follows the focused window's own fullscreen state rather than the output's
shown workspace.  An unconfigured output restores its previous adaptive-sync request when the
rule stops applying or a reload drops it; a configured output recomputes its `:vrr` policy
(D329).  Clients using `wp_tearing_control_v1` mark a surface as suitable for asynchronous
presentation; a frame is flipped asynchronously when the output's `:tearing` gate (default
true) allows it, every surface drawn on the output asks for it, and the card advertises the
async-flip capability, with a refused async flip falling back to a normal one.  A focused
window's `:tearing` rule can request or veto that ask through
`cf:window-surface-presentation-hint` without rewriting the client's committed hint (D328);
the output gate still has the final say.  `:direct-scanout`
NIL turns off VT direct scanout for that output through the framework's
`cf:output-direct-scanout-allowed-p` gate; the `:tearing` gate is
`cf:output-tearing-allowed-p`.

**`SET-CURSOR` names the pointer's picture and visibility.**  `:size` is the picture's
side in layout pixels and `:theme` an X cursor theme -- a directory under `$XCURSOR_PATH`,
`~/.icons`, `$XDG_DATA_HOME/icons` or a directory in `$XDG_DATA_DIRS/icons`.  The files are
the Xcursor ones a toolkit asks for (`left_ptr`, `sb_h_double_arrow`, `xterm`), read by
`cf.backend.xcursor` without a library, and the picture is chosen for the output's scale: a
24-pixel cursor on a 2x screen uses the theme's 48-pixel art, so the renderer is never asked
to enlarge a cursor.  A name the theme does not carry, or a file that cannot be read, falls
back to the compositor's own 16-pixel tables, scaled to `:size` -- a missing cursor file is
a preference not met, not an error the session has to survive.  The size applies to every
picture the compositor draws: the arrow, the resize arrows, and the shapes `cursor-shape-v1`
lets a client name.

`:hardware-cursor` defaults true: a card cursor plane draws the pointer when one exists,
and NIL leaves the plane hidden so the scene paints the pointer instead.  `:hide-when-typing`
hides the pointer on a key press and `:hide-on-touch` hides it when touch input arrives;
both come back on pointer motion, button or scroll and default NIL because a visible pointer
is the compositor's own behaviour.  `:hide-timeout` is seconds without input before the idle
clock hides the pointer without blanking the screen (`nil` never); it is measured on the
idle clock's one-second tick, so fractions round to that tick, and it starts the idle timer
on its own.  These hides compose with a blank and a lock, so a pointer hidden for one reason
returns only when every hiding reason has ended.  `:follows-focus t` moves the pointer to
the visible centre of a window when the keyboard focuses it, when a window is moved by a
keyboard command, and when the desktop shell activates it; pointer-driven focus, gestures,
new windows and replacement focus after a close do not move it.  `:warp-on-open t` moves
the pointer to a newly opened window that takes focus, but not to a window that opens
without focus, an attached dialog, or a window opened while a button is held.  Both
default NIL; a compositor warp is not device activity, so it does not wake a pointer
hidden by typing or idle and sends no relative-pointer delta (D336).  An omitted key
resets to its default -- the call is the session's whole cursor section -- and a reload
begins from the defaults before the file runs.  Unknown keys and a negative timeout are
refused by name.

```lisp
(set-cursor :size 24 :theme "Adwaita" :hardware-cursor nil :hide-when-typing t
            :hide-timeout 5 :hide-on-touch t :follows-focus t :warp-on-open t)
```

**`SET-DRAG-MODIFIER` names the modifier a press drags with.**  The gesture is a
modifier and the left button: inside a floating window it moves it, on its edge or corner it
resizes it, and on a layout boundary it moves that boundary.  A
frame's own chrome needs no modifier: the title bar focuses the window and, when the window
floats, dragging the bar moves it; a floating window's border or edge resizes it.  The
modifier is Super unless the file says otherwise, because the built-in key map uses Alt
and a pointer gesture should not share a modifier with the keys that walk windows and
workspaces.  A session nested inside a compositor that takes Super -- or on a keyboard with no
Super key -- names another one instead of losing the gesture, and can still move and resize
a floating window from its title bar and border.  The same modifier draws the resize arrow
while it is held over a line or an edge, and without it the pointer shows the move or resize
shape only over the chrome a bare press would use, so what the pointer says and what the
press does cannot disagree (D250).

```lisp
(set-drag-modifier :alt)   ; :super (the default), :alt or :ctrl
```

**`SET-ENVIRONMENT-VARIABLES` names the environment every program the session starts is
given.**  It is a list of NAME VALUE pairs; a name is a string, each name appears once, and a
value is any string (an alist of pairs is accepted too).  The variables are the *session's*, not the process's -- `spawn`, the lock launcher
and everything they start (a bar's own children included) get them, and `rattoon`'s own
environment is left alone.  It exists because a toolkit that would rather speak X11 has to
be told otherwise, and a compositor with no Xwayland is a session where the wrong default
means the program cannot run:

```lisp
(set-environment-variables "MOZ_ENABLE_WAYLAND" "1"
                           "GDK_BACKEND" "wayland"
                           "QT_QPA_PLATFORM" "wayland;xcb"
                           "SDL_VIDEODRIVER" "wayland")
```

The session's own `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` are set last, so a file cannot
point a child at the wrong socket by accident; when managed Xwayland is enabled the session's
`DISPLAY` is appended after them too.  A program started from another terminal -- not by this
session -- does not see them.

**`SET-XWAYLAND` runs X11 through `xwayland-satellite` on demand (D12, D262, D355).**  `:ENABLED t`
creates the X11 listening socket and display lock, gives every program this session starts
`DISPLAY=:N`, and starts `xwayland-satellite` only when an X client first connects; the
satellite receives the listening descriptors as `-listenfd` arguments.  `:COMMAND` replaces the
program and arguments as a list of words, defaulting to `("xwayland-satellite")`.  A satellite
that exits is logged and restarted with an exponential backoff, so a broken installation does
not become a fork loop; turning the setting off, omitting it on a reload, or stopping the
session terminates the child and removes the socket and lock.  The built-in defaults leave it
off; the shipped configuration enables it when `xwayland-satellite` is found on `PATH`.  A
configuration check evaluates the setter without opening a socket or claiming a display.

`:NATIVE-RESOLUTION`, `:XSETTINGS` and `:PRIMARY-OUTPUT` mirror Umbriel's `[general]` X11
keys as capabilities of the satellite bridge.  xwayland-satellite 0.8.3 always draws X11 at
the outputs' physical resolution, always claims the XSETTINGS selection and reacquires it,
and chooses the RandR primary from the focused X11 window's output; rattoon has no built-in
Xwayland to offer the alternatives.  The defaults `:native-resolution t`, `:xsettings t` and
`:primary-output nil` (or `""`) are therefore accepted, while `:native-resolution nil`,
`:xsettings nil` or a named `:primary-output` are refused by name until those behaviours can
be configured.  An omitted key keeps its default within a load and a reload resets all three;
a refusal leaves the previous settings untouched.

```lisp
(set-xwayland :enabled t)                     ; or :enabled nil to turn it off
(set-xwayland :enabled t :command '("/usr/local/bin/xwayland-satellite"))
(set-xwayland :enabled t :native-resolution t :xsettings t :primary-output nil)
```

**`SET-SESSION` sets the session's general policy (D355, D357).**  `:NVIDIA-SYNC-WORKAROUND`
accepted as true describes what rattoon's GPU renderer already does: it waits with `glFinish`
before every scanout flip, including on NVIDIA outputs without an explicit-sync timeline.
`:nvidia-sync-workaround nil` is refused by name because skipping that wait would need an
explicit-sync renderer fence, which the render path does not have yet.  `:FOCUS-ON-ACTIVATE`
is the session default for `xdg_activation_v1` requests when no matching window rule sets
`:focus-on-activate`; true (the default) honours an application's activation request, while
nil focuses nothing and reveals nothing, although a taskbar's explicit `activate` still
works.  `:ATTACH-MODAL-DIALOGS` attaches parented toplevels to their parent's workspace when
no matching window rule sets `:attach-to-parent`: true opens a parented dialog in its
parent's workspace and moves it with the parent later, and nil (the default) keeps the
previous behaviour; a rule's explicit `:attach-to-parent t` or `nil` still wins for its
window.  Rattoon has no xdg-dialog modal hint, so every parented toplevel counts as a
dialog.  An omitted key resets to its default, a reload restores all three defaults, and a
refusal leaves the previous settings untouched.

```lisp
(set-session :nvidia-sync-workaround t)
(set-session :focus-on-activate nil :attach-modal-dialogs t)
```

**`SET-EVENTS` runs lid commands from logind (D359).**  `:LID-CLOSE` and `:LID-OPEN` each
take a command string split on whitespace, a non-empty list of words, or NIL to run
nothing; both are started through `SPAWN` in this session's environment and are not
supervised.  logind reports its combined `Manager.LidClosed` property, so a machine with
more than one lid switch stays closed while any is closed.  The monitor reads the property
once when it opens -- running the command for a machine already closed or open at startup
-- and then again on each change, and a repeated value from the bus is ignored.  An
omitted key resets to NIL within the call, a reload resets both before the new file runs,
and an unknown key or bad command is refused by name.  A session with no logind session or
no system bus has no lid events and says so once in the log.

```lisp
(set-events :lid-close "notify-send 'The laptop lid is closed!'"
            :lid-open '("notify-send" "The laptop lid is open!"))
```

**The session's own environment is inherited, and it is smaller on a VT (D233, D300).**  A session
started by a login manager gets what the session manager arranged; one started from a text
console gets the login environment and nothing more, and in particular no `SSH_AUTH_SOCK`,
although the socket is published to the user manager at login by whichever agent runs there
(`gcr-ssh-agent`, whose `gcr-prompter` dialog is the password box, or `ssh-agent` under a
user unit).  `scripts/rattoon.sh` therefore takes `SSH_AUTH_SOCK` back from
`systemctl --user show-environment` when it has none, which is one command and no policy:
a program in this session reaches the agent it is entitled to, and a git push from a window
asks with a dialog instead of "no askpass program".  Nothing else is imported -- `PATH`,
`EDITOR` and the like belong to the shell that started the session, not to the session
manager.

The same variable a session *is* travels the other way.  Once the Wayland socket is bound,
the session tells the user manager and the D-Bus activation environment that
`WAYLAND_DISPLAY` is its own name (and, when managed Xwayland is enabled, also
`DISPLAY=:N`), because the services on the other side -- a portal, a passphrase prompter, any
bus-activated program -- read *that* copy, not the session's.  The
launcher cannot do it, since rattoon chooses the socket name; a session that skips it
leaves those services addressing the compositor it was nested in, or the one on the VT it
was started from, which is how a dialog belonging to this session opens on the other one.
Both directions are best effort: no user manager, no session bus or no agent is a session
with a smaller environment, not a session that refuses to start.  When a session stops it
puts the user manager and D-Bus activation environment back to the values it inherited --
`WAYLAND_DISPLAY` is restored to the parent compositor's name (or unset by systemd when it
inherited none) and `DISPLAY` is restored only if managed Xwayland had published one
(D300).  This is what keeps a stopped rattoon session from leaving a dead
`WAYLAND_DISPLAY=rattoon-1` and `DISPLAY=:1` behind, which otherwise makes a later
passphrase dialog or portal started by the user manager fail to open on the compositor
still on screen.  The D-Bus activation environment has no unset operation, so a variable
the session inherited no value for is only removed from systemd; restoring an inherited
value works for both.

A tiled window's rectangle is the layout's, so a client that asks to move or resize itself
while it is tiled is refused rather than dragged out of its frame: the request is logged and
the arrangement keeps the geometry.  A floating window is unaffected -- the drag is written
into the frame's rectangle on release -- and a drag of the compositor's own bar or a
boundary is the same gesture.

A workspace declaration with no `:output` targets the focused output at load time (or the
first output); one that names an output is applied when that output exists or is
hotplugged, so a file written for a docked machine still starts on a laptop.  An output
the file does not declare keeps the workspaces it already has.  A rule may name an output
and a workspace on it (the workspace name or number is resolved on the chosen output):

```lisp
(add-window-rule :app-id "mpv" :output "HDMI-A-1")             ; play on the big screen
(add-window-rule :app-id "org.gnome.Nautilus" :output "eDP-1" :workspace "files")
```

**`SET-KEYBOARD` names the layout and how it follows focus.**  Its XKB keys are
`:rules`, `:model`, `:layout`, `:variant` and `:options` (a list or a comma-separated
string), with `:repeat-rate` in keys per second and `:repeat-delay` in milliseconds;
`:layout` may name several layouts (`"us,de"`) switched by an XKB option such as
`grp:alt_shift_toggle`.  `:numlock-toggle t` turns Num Lock on for the first keyboard:
lock keys are shared by every keyboard and survive reloads and hotplug, so the toggle
only seeds the initial state (the default is `nil` here, unlike Umbriel's `true`).
`:track-layout` is `:global` (the default: one layout for the session) or `:window`
(each window remembers its own layout when focus moves; panels and popups keep the
current layout, a window that has never had focus starts on the first layout, and a
reload clears the remembered layouts).  A keymap that does not compile is logged and
leaves the previous keyboard in place (D333).

```lisp
(set-keyboard :layout "us,de" :options '("grp:alt_shift_toggle")
              :track-layout :window :numlock-toggle t)
```

**`SET-POINTER` names what the mouse does.**  Its device keys are libinput's
own: `:accel-speed` is a number from -1 to 1 with 0 the device's speed, `:accel-profile` is
`:flat` or `:adaptive`, and `:natural-scroll` decides the scrolling direction for every
pointer that can scroll -- without that key a touchpad scrolls with the content and a wheel
keeps libinput's direction, so a mouse is not inverted just because the laptop has a
touchpad.  The settings reach the mice open now and the ones plugged in later.  A fresh
configuration that omits a key leaves each device's own answer, which is why
`:natural-scroll NIL` means "the other way" rather than "whatever the device does".

```lisp
(set-pointer :accel-speed 0.2 :accel-profile :adaptive :natural-scroll t
             :focus-follows-mouse t :focus-delay 0.15)
```

`:focus-mode` chooses how the keyboard follows the pointer (D336): `:off` is clicks and
commands only (the default), `:sloppy` focuses the window the pointer enters and leaves
focus given elsewhere alone while the pointer rests, and `:always` also refocuses the
window under a stationary pointer when a layout settles.  `:focus-follows-mouse t` and
`NIL` remain accepted as the old boolean spelling (`:sloppy` and `:off`), and
`compositor-focus-follows-mouse` still reads true for either following mode.  `:focus-delay`
is how long the pointer must rest before the keyboard follows it, so a pointer crossing the
screen does not collect every window on the way.  `:follows-mouse-max-scroll` caps how many
viewport widths a scrolling strip may scroll to reveal a hovered column; `nil` is no limit
and `0.0` allows only fully visible columns.  A hover that would exceed the limit changes
nothing.  `:hover-raises` (default NIL, unlike Umbriel's true) raises a hovered window after
`:hover-raise-delay-ms` (0 to 10000, default 0), cancelling on leave and once per dwell;
`:refocus-raises` (default NIL here) raises a window focused by a command, workspace/output
switch, activation or system relayout, while pointer clicks and hover have their own raise
paths.  A pointer over a dialog's parent keeps the dialog focused, and a locked session,
grab, data drag or overview suspends pointer-following.

The same call owns device-type sections and per-device overrides (D334).  `:touchpad`
accepts `:enabled`, `:tap`, `:tap-and-drag`, `:drag-lock` (`:off`, `:timeout` or
`:sticky`), `:natural-scroll`, `:left-handed`, `:accel-profile` (`:flat`, `:adaptive` or
a custom curve written `(:custom STEP P0 P1 ...)` or the string `"custom STEP P0 ..."`),
`:sensitivity` (an alias of `:accel-speed`, -1 to 1), `:scroll-factor` (0.1 to 10, or a
`:horizontal`/`:vertical` plist), `:disable-while-typing`, `:disable-on-external-mouse`,
`:scroll-method` (`:two-finger`, `:edge` or `:none`), `:click-method` (`:button-areas`,
`:clickfinger` or `:none`), `:tap-button-map` (`:left-right-middle` or
`:left-middle-right`) and `:gestures`.  `:mouse` takes the pointer keys plus
`:scroll-button` (`:mouse-left`, `:mouse-right`, `:mouse-middle`, `:mouse-back` or
`:mouse-forward`, or Umbriel's `"MouseBack"` spelling) and `:scroll-button-lock`; naming
a scroll button selects libinput's on-button-down scrolling.  `:tablet` takes `:enabled`,
`:map-to-output`, `:map-to-focused-output`, `:map-to-focused-window`, `:left-handed` and
`:calibration-matrix` (six numbers); `:touch` takes `:enabled` and `:map-to-output`.
Tablet mapping precedence is focused window, then focused output, then a named output;
touch and tablet coordinates are projected from the driver's primary-output space into
the target rectangle, and a tablet's point is converted to the focused surface's own
coordinates.  `:devices` is a list of flat override plists, each with a non-empty
`:name` string matching libinput's exact device name, layered over the shared keys and
the device's type section; two entries for one name are refused.  A device's scroll
factor scales application scroll events for that device, and a disabled device drops its
touch, tablet and pad events.  A key that is absent keeps the previous value, a reload
resets every pointer setting, and unknown keys and invalid values are refused by name.

```lisp
(set-pointer
 :touchpad '(:tap t :drag-lock :timeout :scroll-factor (:horizontal 2.0 :vertical 1.5)
             :disable-while-typing t :scroll-method :two-finger :click-method :clickfinger)
 :mouse '(:accel-profile :flat :sensitivity 0.0 :scroll-button :mouse-back)
 :tablet '(:map-to-focused-window t :calibration-matrix (1 0 0 0 1 0))
 :touch '(:map-to-output "eDP-1")
 :devices '((:name "Acme Precision Touchpad" :tap t :natural-scroll nil)
            (:name "Acme Gaming Mouse" :accel-profile :flat :sensitivity 0.0)))
```

**Touchpad swipes and hot corners are configured actions.**  A touchpad section's
`:gestures` plist names `:three-finger` and `:four-finger` swipe tables, each mapping
`:up`, `:down`, `:left` and `:right` to `:workspaces`, `:overview` or `:none` (D335).
Omitted directions are `:none`.  A finger count with at least one non-`none` direction is
claimed from the gesture's begin and consumed through its end; its direction is chosen
from the accumulated travel once it passes a short threshold, and a cancelled swipe runs
nothing.  `:workspaces` steps the focused output's selected workspace with the same wrapping
as `SWITCH-WORKSPACE` -- down/right next, up/left previous -- and `:overview` toggles the
overview.  A finger count whose four directions are all `:none` leaves every swipe to
the focused application, which is rattoon's default unlike Umbriel's preset gestures;
pinch and hold are never claimed, and `:overview-spread` is refused by name because
rattoon has no spread overview yet.

```lisp
(set-pointer :touchpad '(:gestures (:three-finger (:up :workspaces :down :workspaces
                                                   :left :workspaces :right :workspaces)
                                    :four-finger (:up :overview :down :none
                                                  :left :none :right :none))))
```

`SET-HOT-CORNERS` configures `:top-left`, `:top-right`, `:bottom-left` and `:bottom-right`.
Each takes `:enabled` (default NIL), `:delay-ms` (integer 0 to 10000, default 500) and
`:action`, a function, a symbol naming one, or a quoted Lisp form evaluated when the
corner fires.  The call owns the whole section: an omitted corner is disabled, and
`BEGIN-CONFIGURATION` turns every corner off on a reload.  The pointer must rest within
eight logical pixels of an output corner for the delay; leaving cancels the timer, and a
corner runs once per dwell until the pointer leaves it.  A locked session, an active
grab, a mapped exclusive-keyboard layer surface (unless the overview is open) and a real
fullscreen focused window on the corner's own output all suppress the corner; a
fullscreen window on another output or a retained fullscreen window that is no longer
the shown workspace's focused window does not.

```lisp
(set-hot-corners
 :top-left '(:enabled t :delay-ms 500 :action (overview-toggle))
 :top-right '(:enabled t :delay-ms 0 :action (launch "kitty")))
```

**`SET-INPUT` owns the session's pointer and clipboard behaviours (D337).**  It mirrors
Umbriel's top-level `[input]` table and owns the whole section, so an omitted key resets
to its default and `BEGIN-CONFIGURATION` resets before a reload.  `:middle-click-paste`
(default T here, unlike Umbriel's false) offers primary-selection paste; NIL removes
`zwp_primary_selection_device_manager_v1` and clears the seat's selection, and the seat
refuses new selections and sends no offers while it is off.  `:client-window-drag` (default
T) controls whether an application's `xdg_toplevel.move` request starts a move grab.
`:window-drag-toggle` (`:none`, `:floating` or `:pinned`, default `:none`) is what the
other main button does during a move drag, applied on drop; a floating window can drop into
the tiling, and pinning a fullscreen window is skipped.  `:mod-right-double-click` (`:none`
or `:maximize`) makes a second Mod+right click within 300 ms and eight pixels toggle
maximize; with `:maximize` the first press waits eight pixels of motion before the resize
begins.  `:tiled-edge-resize` (default NIL) lets a modifier-free press on a tiled border or
gap start a boundary drag, with resize arrows on hover and a double click equalising the
two sides (frame split, master ratio or scrolling column width).  A tiled
edge over a floating window or an exclusive layer is not used, and edges with no layout
boundary do nothing.  `:drag-edge-scroll` takes a boolean or a plist
`(:enabled BOOL :trigger-zone 1..1000 :delay-ms 0..10000 :max-speed 1.0..100000.0)` (default
disabled) and scrolls a scrolling layout while a grab or data drag is held in either edge
zone; leaving the zone or releasing ends it.  `:x11-input-allow t` is refused by name until
rattoon has an EIS/X11 desktop input backend; `nil` is the default.

```lisp
(set-input :middle-click-paste nil :client-window-drag t
           :window-drag-toggle :floating :mod-right-double-click :maximize
           :tiled-edge-resize t
           :drag-edge-scroll '(:enabled t :trigger-zone 30 :delay-ms 100
                               :max-speed 1500.0))
```

```lisp
;; Two workspaces on one screen: a dwindle desktop and a tag-like group over it.
(define-workspace "web"  :number 1 :output "HDMI-A-1" :layout :dwindle)
(define-workspace "chat" :number 2 :output "HDMI-A-1" :type :group
                  :layout :master :master-count 2)

;; A declared workspace may be dynamic when empty and override tab behaviour.
(define-workspace "scratch" :number 3 :output "HDMI-A-1" :persistent nil
                  :layout :floating :tabs '(:wrap-focus nil))

(set-default-layout :scrolling)                        ; current and new workspaces
(set-workspace-layout "web" :master :master-count 2)   ; by name or positive number
(define-key "Super+o" (rotate-frame))
```

- A workspace name is a string (or keyword/symbol converted to one), matched exactly in
  `:workspace` selectors and case-insensitively by commands where a name is searched; a
  positive integer selects the workspace's number.  An omitted name defaults to the number
  as a string; an omitted `:number` takes the lowest free positive integer.
- Declarations replace the built-in empty dynamic workspace.  A declared workspace
  persists when empty unless declared `:persistent nil`; undeclared workspaces are created
  on demand and pruned when empty, while the selected workspace, the last workspace on an
  output and the ahead workspace are kept (D340, D342).
- A workspace's layout is `:layout` -- a type with its options written beside it.  Layout
  options without a `:layout` are refused rather than guessed at.  `CONFIGURE-OUTPUT
  :default-layout` gives one output's workspaces their starting spec, and
  `SET-DEFAULT-LAYOUT` is the session-wide fallback for any workspace that names neither.
  A workspace's `DEFINE-WORKSPACE :layout` or `SET-WORKSPACE-LAYOUT` beats both defaults,
  and the output default beats the session default; the most specific choice is in force
  regardless of call order (D343).  Call order still decides between `DEFINE-WORKSPACE
  :layout` and `SET-WORKSPACE-LAYOUT` for the same workspace.
- `SET-GAPS` is the session's spacing: `:width` is the space between neighbouring frames
  and `:margin` the space between the outer frames and the workspace area's edge, and
  every layout that names neither takes them.  A layout that names one --
  `(define-workspace "web" :layout :dwindle :gaps 2)` -- keeps it, so one line spaces the
  screen and the exceptions stay exceptions.  Changing the setter re-spaces the workspaces
  already arranged; a workspace added later inherits the settings in force.
- Workspace names are unique among declarations, and numbers are unique per output;
  duplicate names, duplicate numbers on one output, non-positive numbers and unknown
  workspace references are refused at load or command time with clear errors (D342).
- A reload clears and re-evaluates the declarations and updates existing workspace objects
  of the same name instead of recreating them, so focus and clients stay put.  A
  hotplugged or returning output rebuilds its declared workspaces with the same names,
  numbers, types, layouts, tabs and persistence.
- A workspace belongs to exactly one output.  `MOVE-WORKSPACE-TO-OUTPUT` moves a workspace,
  its clients and its layout to another output, refusing a name/number clash or a client
  whose memberships would be split across outputs; when an output disappears, all its
  workspaces move to the remaining output together (D342).

**`ADD-WINDOW-RULE` names a window and where it goes.**  A rule matches a new
window on selectors and says where it belongs.  Top-level `:app-id` and `:title` are
shorthand for the identity selectors; all the other selectors live in a `:match` plist,
which keeps them distinct from the placement keys of the same names (`:output`,
`:workspace`, `:layout`):

```lisp
(add-window-rule :app-id "firefox" :workspace "2" :layout :master)
(add-window-rule :title "Picture-in-Picture" :workspace "media" :float t)
(add-window-rule :app-id "org.gnome.Nautilus" :workspace "files")
(add-window-rule :app-id "org.gnome.Software" :workspace 2)

(add-window-rule :app-id '((:regex "^mpv$") "celluloid") :float t
                 :size-fraction '(:width 1/2 :height 3/5)
                 :position '(:anchor :bottom-right :x 20 :y 20))
(add-window-rule :match '(:layout :scrolling :is-alone t)
                 :maximize t)
(add-window-rule :match '(:is-focused t) :opacity 0.9)
(add-window-rule :app-id "mpv" :blur nil :dim-behind 1/2)
(add-window-rule :app-id "menu-app" :blur-popups t)
(add-window-rule :app-id "secret-app" :block-capture t)
(add-window-rule :app-id "game" :allow-shortcuts-inhibit nil :tearing t)
(add-window-rule :app-id "steam_app_123" :confine-pointer t)
(add-window-rule :app-id "steam_app_123" :vrr :always :tearing t)
(add-window-rule :title "Picture-in-Picture" :focus-on-activate nil)
(add-window-rule :app-id "firefox" :windowed-fullscreen t)
(add-window-rule :app-id "org.pwmt.zathura" :touchpad-scroll-factor 2)
(add-window-rule :app-id "obs" :background-render t)
```

A string matcher compares the value exactly, case-insensitively for `:app-id`, `:title`
and `:output` and case-sensitively for `:xdg-tag` and `:workspace`.  A list is an array
whose entries are strings or regex forms and any entry matching is enough; an empty array
places no constraint.  `(:regex PATTERN [:case-insensitive t])` uses the built-in regex
reader: literals, `.`, `^`, `$`, character classes with ranges and negation, `*`, `+`,
`?`, grouping and alternation; a pattern matches any part unless it anchors itself with
`^`/`$`.  Plain `:app-id "firefox"` keeps rattoon's exact-string behaviour;
`(:regex "firefox")` matches any app id containing it and `(:regex "^firefox$")` matches
only that app id.  A rule with no selector still matches nothing -- the deliberate
difference from Umbriel's match-all rule -- and the first matching rule in file order
decides; later rules never merge into it.

Selectors are:

- `:output` matches the output's connector name or description; `:workspace` matches a
workspace's exact name or positive number on its output (a string or an integer); `:layout`
matches the layout name (`:master`, `:dwindle`, `:scrolling`, `:stacking`, `:monocle`,
`:floating` or a configured layout) or a list of names.
- `:xdg-tag` (from `xdg_toplevel_tag_v1`), `:content-type` (`:none`, `:photo`, `:video`,
`:game` from `content_type_v1` or a list of them), `:is-dialog` (the toplevel named a
parent), and `:at-startup` (the session's first sixty seconds).
- `:is-focused`, `:is-floating`, `:is-fullscreen`, `:is-maximized`,
`:is-maximized-to-edges`, `:is-pinned`, `:is-scratchpad`, `:is-alone`,
`:is-only-window` and `:is-cast-target`.  The state selectors are read live: a window
rule's `:decoration` and `:opacity` resolve again whenever focus,
maximize/fullscreen, floating, pinned, scratchpad, capture or workspace changes settle
the screen.  `:is-alone` counts tiled windows (in a scrolling workspace, every window in
the one column matches); `:is-only-window` includes floating windows but excludes
pinned and scratchpad windows.  `:is-cast-target` matches while a window share or
window screenshot captures the window (not a whole-output or region screencopy); the
tracking seam is `SET-WINDOW-CAST-TARGET` and `CAST-TARGET-WINDOW-P` (D321).  A rule
cannot select the floating or pinned state its own placement key creates, because
opening selectors see the preview before placement.

For an opening window, the destination its placement keys would give it is previewed
before `:output`, `:workspace` and `:layout` selectors are tested, so a rule that also
moves the window matches where it lands.  Placement keys are:

- `:output`, name or positive number `:workspace`, `:layout` (and layout options) and
  `:float` as before; a workspace name or number the running set does not have is ignored
  rather than refusing the launch (a declared workspace for that output is created on
  demand).
- `:size` in logical pixels ("800x600" or `(800 600)`) and `:size-fraction` as a pair
  `(1/2 3/5)` or plist `(:width 1/2 :height 3/5)`; pixel size wins when both are given,
  and an omitted fraction axis keeps the frame's current size.  `:position` anchors a
  floating frame with `(:anchor NAME :x DX :y DY)`, where the nine anchors are `:center`,
  `:top-left`, `:top-right`, `:bottom-left`, `:bottom-right`, `:top`, `:bottom`, `:left`
  and `:right`, and right/bottom anchors measure inward from those edges.  A size rule
  belongs with `:float t`: a tiled window's size is the arrangement's.
- `:scrolling-extent` (0.1 to 4 viewports; above one the scrolling layout lets the
  column exceed the workspace area and the strip scroll across it, while other layouts ignore
  frame extents), `:scrolling-extent-px` (logical pixels, clamped by the layout),
  `:scrolling-column` (a name local to the workspace that stacks matching windows in one
  column), `:scrolling-column-order` (sort key inside that column) and `:column-display`
  (`:normal` or `:tabbed` for the column the window opens in).  `SET-EXTENT` accepts
  the same 0..4 range.
- `:fullscreen t`, `:maximize t` and `:maximize-to-edges t` open the window in that state;
  `:focused nil` leaves the keyboard where it was; `:attach-to-parent t` puts a child
  with a live parent toplevel in its parent's workspace instead of the rule's destination
  and moves the child with the parent when the parent later changes workspace or output.
  A rule's explicit key wins over `SET-SESSION :attach-modal-dialogs`, whose default nil
  keeps the previous behaviour (no attachment unless the rule asks); rattoon has no
  xdg-dialog modal hint, so a parented toplevel counts as a dialog (D319, D321, D357).  `:pinned t` opens the window floating and
  pinned above normal windows in a frame of its own; `:pinned nil` clears a pinned frame
  on `:reapply` (D321).
- `:reapply t` re-applies every placement key to the windows already on screen with the
  keyboard left where it was, exactly as a launch gets them (D157, D188, D207).

Appearance keys follow the window live and are resolved again whenever the screen
settles (D320).  The rule's `:decoration` plist is the full chrome vocabulary -- border
and outer border, corners and corner shape, colours, shadow, backdrop blur radius,
title bar and button keys, tab bar keys -- with first-match-wins and the same defaults
as `SET-DECORATION`.  The top-level appearance keys sit beside `:opacity`:

- `:blur` is a boolean switch: `t` makes the window use the session blur radius unless
  this rule's `:decoration` names a `:blur` radius (overriding a session decoration
  `:blur 0`), and `nil` turns backdrop blur off for the window.  The radius itself still
  comes from `SET-BLUR` or `:decoration '(:blur N)`.
- `:blur-client-requests` (`t`/`nil`) overrides `SET-BLUR`'s `:client-requests` policy
  for this window and its popups.  The blur capability is advertised while the global
  policy or any rule allows client requests, and the master `:enabled` switch still
  gates every blur.
- `:blur-popups t` blurs a popup belonging to this window over its whole rectangle with
  the window's effective blur radius; a popup is not hit-tested as a window, and without
  the key a popup still follows the client-request region policy.
- `:blur-optimized` (`t`/`nil`) overrides the `:optimized` entry of the blur renderer
  options for the window and its popups; as with `SET-BLUR`, the current single-scene
  renderer takes the live backdrop path for either value.
- `:blur-ignore-alpha` (0 to 1, default 0) skips backdrop blur where the client
  content is more transparent than this threshold.  Both pixman and GLES2 mask the
  frame's background blur by the client content alpha inside the content rectangle
  (a title bar keeps its blur) and mask a window or popup buffer's blur by its own
  content alpha.  Zero disables the mask and preserves the pre-D321 picture; Umbriel
  ships a default of 0.4 (D321).
- `:dim-behind` (0 to 1, default 0) draws a black rectangle over the frame's output
  below everything the frame owns: content below the window darkens, several dimming
  windows stack, and the window, its popups and anything above it stay undimmed.  The
  shade takes no pointer input and is hidden in the overview; it is not part of the
  frame's visual nodes, so window opacity, drag opacity and move/scale transitions do
  not fade or stretch it.
- `:window-effect` names an effect registered with `DEFINE-EFFECT` (or one of the
  shipped `:pixelate`, `:wave`, `:ripple` and `:swirl` presets; `:off` or `nil` selects
  none) and applies it to the window's client content at full strength, including an
  undecorated or fullscreen window and its sub-surfaces and popups.  The effect is the
  node's resting effect: an opening, closing, minimize or workspace transition keeps
  its own effect while it runs and the rule's effect returns when the transition ends.
  The name is checked against the registry when the rule is added, so a custom effect
  must be defined before the rule that names it; a reload clears custom effects and
  rules together (D338).
- `:backdrop-effect` names an effect applied to the pixels behind the window's frame
  background -- the client area and any compositor title bar -- before the background
  fill, clipped to its rounded corners.  It replaces the built-in blur pass (a rule
  with `:blur` and `:backdrop-effect` warps the backdrop instead of blurring it; if the
  effect cannot run on the renderer the blur is used instead), and a matching window's
  descendant XDG popups inherit it behind their own rectangles.  `:off` or `nil`
  restores the blur path (D338).
- `:border-effect` names an effect applied to the window's visible border rings when
  the window is decorated, not fullscreen and focused.  The ring is rendered to an
  offscreen target, warped at full strength and composited back, so the warp moves the
  ring's own pixels rather than the window content or the backdrop.  With
  `:border-effect-unfocused t` the effect also draws while the window is unfocused;
  the default `nil` keeps it focused-only.  `:off` or `nil` selects no border effect
  and the rings draw their plain colours (D338).  An effect without a CPU pixel function
  draws on GLES2 and leaves the ring unchanged on the reference pixman renderer, like
  every other named effect.
- `:block-capture t` leaves the window, its sub-surfaces, its popups and the frame
  chrome rattoon draws for it (background, border, title, tabs, buttons, shadow and dim
  shade) out of `wlr_screencopy` screenshots and recordings while the screen still shows
  the window.  Captures render a scratch pass without the marked nodes, so what is
  underneath shows through; the rule resolves live like the other appearance keys, and a
  reload without it restores the window to captures (D323).
- `:allow-shortcuts-inhibit` (`t`/`nil`, default `t`) decides whether rattoon honours a
  keyboard-shortcuts inhibitor held by the focused window.  With `nil` the client's
  inhibitor stays alive and the protocol is not told, but its keys take the ordinary
  binding path instead of suppressing rattoon's shortcuts; the rule resolves live, so a
  selector change or a reload takes effect on the next key press and a later `t` or
  reload restores the inhibitor (D325).
- `:confine-pointer` (`t`/`nil`, default `nil`) keeps the pointer inside the window's
  outer frame rectangle while the window has keyboard focus and the pointer is already
  inside it; a pointer that starts outside is not pulled in, and once inside, motion
  stops at the frame edge.  A client's own pointer lock still freezes the pointer and
  resumes confinement when destroyed, and a client confine region still clamps inside
  its region; compositor move/resize grabs, the overview and a locked session suspend
  the policy.  The rule resolves live, so a focus selector or reload changes the next
  motion, and a reload without the key restores the unconfined default (D326).
- `:focus-on-activate` (`t`/`nil`, default `t`) controls whether an application's
  activation request focuses and reveals a matching window.  With `nil` a redeemed
  `xdg_activation_v1` token leaves the window where it is and its workspace hidden; a
  taskbar's activate is a direct user command and still brings the window forward.  The
  rule resolves live, so a selector change or reload affects the next activation request,
  and a reload without the key restores activation honouring (D327).  Rattoon honours
  activation by default, unlike Umbriel's session-wide `focus_on_activate = false`; a
  session-wide setter is not implemented yet.
- `:tearing` (`t`/`nil`, default unset) controls whether a matching focused window asks
  for asynchronous presentation.  With `t` its surfaces count as requesting tearing even
  when the client did not set an async presentation hint; with `nil` they do not tear even
  when the client asked.  The rule resolves live while the window has keyboard focus
  (including a focused popup of the window), and an omitted key keeps the client's own
  `wp_tearing_control_v1` hint.  The output's `:tearing` gate and the rule that every
  drawn surface asks still apply, so a panel or another synchronised surface keeps the
  frame synchronous; this is a policy override, not a promise that hardware will accept
  an async flip (D328).
- `:vrr` (`:disabled`/`:always`/`:fullscreen`, default unset) overrides the output's
  VRR policy while a matching window has keyboard focus, including a focused popup of
  the window.  `:always` requests adaptive sync and `:disabled` turns it off; `:fullscreen`
  follows that window's own fullscreen state, not the output's shown workspace, so an
  unfocused or non-fullscreen focused window with `:fullscreen` turns adaptive sync off
  even when the output's policy is `:always`.  A windowed fullscreen window keeps its
  ordinary slot and does not count as fullscreen here (D330).  The rule resolves live; an
  output whose configuration names no `:vrr` policy has its previous adaptive-sync request
  restored when focus leaves or a reload drops the rule, while a configured output
  recomputes its own policy.  The string spellings are accepted and `:fullscreen-any` is
  not a rule policy (D329).
- `:windowed-fullscreen` (`t`/`nil`, default `nil`) makes a matching window's client
  fullscreen request -- including one made while opening -- receive fullscreen state
  while the window keeps its ordinary slot, size, position, border and chrome, so panels
  and neighbours stay visible.  The policy is resolved when the request arrives, so a
  selector change or reload affects the next request and leaves an active mode alone;
  leaving fullscreen from the client clears the mode.  The compositor's placement
  `:fullscreen t` and an already real-fullscreen window still select real fullscreen, and
  a repeated request keeps an active windowed or real mode as it is (D330).  Rattoon has
  no manual windowed-fullscreen toggle action.
- `:touchpad-scroll-factor` (0.1 to 10, default unset) multiplies touchpad scroll events
  delivered to the matching window, including a popup or sub-surface resolved through
  its parent chain; mouse wheels and continuous scrolling sources are unaffected, and the
  factor resolves live on each event.  Umbriel also multiplies this with a session
  `input.touchpad.scroll_factor`; rattoon has no session setter yet, so this is the whole
  multiplier until Phase 5.2 (D331).
- `:background-render` (`t`/`nil`, default `nil`) keeps a matching window drawing while it
  is hidden on another workspace, behind a hidden tab, in a hidden scratchpad, scrolled
  out of view or fully covered by an opaque window.  Normally such a window is configured
  with the xdg-shell v6 `suspended` state and may stop drawing; with `t` it is not
  suspended and the compositor keeps releasing its buffers and firing its frame callbacks
  while it stays hidden.  A locked or blanked session and a powered-off output leave
  windows unsuspended, and the rule resolves live on the next frame (D332).

`:backdrop-effect`, `:border-effect`, `:window-effect` and
`:border-effect-unfocused` resolve against the named-effect registry in both renderers,
while `:hdr` is refused by name until rattoon has an HDR output policy and colour
subsystem (Phase 9) (D338).  Phase 4.4's other behaviour keys are implemented:
`:block-capture` in D323, `:allow-shortcuts-inhibit` in D325,
`:confine-pointer` in D326, `:focus-on-activate` in D327, `:tearing` in D328,
`:vrr` in D329, `:windowed-fullscreen` in D330, `:touchpad-scroll-factor` in D331 and
`:background-render` in D332.

`:workspace` sends the window to a named or numbered workspace on the target output, and
`:output` sends it to another screen; both may be combined, and the workspace is then
looked up on the chosen output.  Placement keys apply once when the window opens;
appearance, decoration and opacity keys follow the window live.  The
`xdg_toplevel_tag_manager_v1` and `wp_content_type_manager_v1` globals are always
offered for the tag and content-type metadata (D319).

**`ADD-LAYER-RULE` names a layer surface, the layer it is drawn in, and its visual and
capture policy.**  Layers are not windows and do not map, so their policy has its own
setter: a rule matches the namespace a client asked the layer shell for and puts it in one
of the four layers the protocol defines, or configures that layer's dimming, blur or
capture exclusion (D180, D189, D322):

```lisp
(add-layer-rule :namespace "waybar" :layer :top)
(add-layer-rule :namespace "swaybg" :layer :background)

(add-layer-rule :namespace '((:regex "^noctalia-(bar|notification)$") "waybar")
                :layer :top :blur t :blur-popups t :blur-ignore-alpha 0.4)
(add-layer-rule :match '(:layer :overlay :at-startup t) :dim-behind 1/3)
(add-layer-rule :namespace "notification" :layer :overlay :block-capture t)
```

A `:namespace` matcher is an exact, case-sensitive string, a `(:regex PATTERN
[:case-insensitive t])` form searching any part of the namespace, or an array of either
whose entries may match.  `:output` is a connector name (`"DP-1"`, case-insensitive), a
matcher, or omitted/`"*"` for every output.  The optional `:match` plist carries the same
`:namespace` and `:output` selectors plus `:layer` (the layer the client asked for) and
`:at-startup` (the session's first sixty seconds); a rule with no selector matches nothing.
The first matching rule in file order decides and later rules never merge into it, keeping
rattoon's first-match-wins rule rather than Umbriel's accumulating layer rules.  A surface
no rule names keeps the layer it asked for.  The layer is read at the moment of stacking
and of the usable-area arithmetic, so a rule also decides which side of an ordinary window
the surface is on (D180).

Selectors aside, the keys are:

- `:layer` overrides the client's layer (`:background`, `:bottom`, `:top` or `:overlay`).
- `:exclusive` decides whether the client's exclusive zone counts: absent or `t` (or
  `:client`) honours it, `nil` or `:ignore` ignores it, so a panel that draws over the
  layout instead of beside it reserves nothing.
- `:hide t` is smart hide: while a visible window on the surface's output is fullscreen,
  the bar is hidden and its zone stops counting, so the fullscreen window gets the whole
  output; the bar returns when fullscreen ends.  A fullscreen window in a hidden workspace
  hides nothing.
- `:dim-behind` (0 to 1, default 0) puts an input-transparent black rect with that alpha
  directly beneath the layer's node, covering the layer's output; the layer, its popups
  and surfaces above it keep their brightness, and several dimming layers stack.
- `:blur` (`t`/`nil`) blurs the layer surface's whole rectangle with the session blur
  radius (`SET-BLUR :RADIUS`, subject to `:enabled`); with no `:blur` key the surface
  keeps the client-requested region path and `:client-requests` policy it had before.
  `:blur-popups` does the same for descendant XDG popups, `:blur-ignore-alpha` (0 to 1,
  default 0) masks the rule-based blur where the layer's content is more transparent than
  the threshold, and `:blur-optimized` overrides the renderer's `:optimized` entry.
- `:block-capture t` leaves the layer surface, its sub-surfaces and its popups out of
  `wlr_screencopy` screenshots and recordings while the screen still shows them; captures
  render a scratch pass without the excluded nodes so what is underneath shows through.
- `:hide`, `:blur t`, `:blur nil`, `:block-capture` and `:dim-behind` are validated by
  `ADD-LAYER-RULE` and reach `--check-config`; reload resets all rules.

The policy answers are framework generics (`effective-layer`, `effective-exclusive-zone`,
`layer-surface-hidden-p`, `layer-surface-dim-behind`, `layer-surface-block-capture-p`,
`window-surface-block-capture-p` and `surface-capture-nodes`) that the usable area, the
placement, the arrangement, the blur sync and the capture path all read, so a hidden,
dimmed or capture-excluded surface's pixels, chrome and reserved space change together
(D322, D323).

**A bar's exclusive zone shrinks the layout.**  An `exclusive` layer surface anchored to an
edge reserves that edge, and this compositor's workspace area is recomputed around the area
that is left: tiling, the floating cascade and a fullscreen window all stop at the bar instead of
going under it.  A window that is fullscreen therefore fills the usable area -- the bar stays
visible -- which is a policy choice and not the protocol's (D180).  The zone is the
protocol's number plus its margin, and a corner-anchored surface reserves nothing, as the
spec says.

**A floating frame is outside the tiled tree.**  A workspace's frames are the tree a layout
divides plus any floating frames, which the layout never sees: a floating frame keeps its own
rectangle and sits over the tiles.  A workspace running the `:floating` layout is the same
gesture from the other direction -- its frames stay leaves of the tree, but the layout gives
each its own rectangle, so they are free to move and resize exactly like floating frames
(D249, D250).  A floating window opens in the middle of its workspace's area, at the size
its client asked for -- the buffer it committed, bounded by its
`min`/`max` size hints -- and each one after that steps a little further down and right, so
two dialogs are not one on top of the other.  A rule that names a window `:float t` gives
an open, already-tiled window a floating frame of its own when the rule also says
`:reapply t`.  Super and the left button inside a floating window moves it; within eight
pixels of an edge or a corner it resizes from there, with the opposite
edges held still, the rectangle clamped inside the workspace area and no side below 64 pixels.  A
press on a frame's title bar focuses and raises its window, and on a floating window starts
the same move without a modifier; a press on a floating window's border or within its edge
tolerance resizes it without one too, because the bar and border are the compositor's own
chrome rather than the client's pixels.  The window keeps the keyboard, but the slot the
next tiled launch fills stays where the user was working, so a monocle keeps showing its
tile with the dialog above it.  A client that moves itself from a title bar it drew
(`xdg_toplevel.move`) or asks to be resized ends as the same rectangle, so the drag is not
undone by the next layout pass.  Closing the floating window takes its frame with it, because
the frame was made for that client and has no slot to keep (D156, D158, D234, D250).

**Dragging a boundary.**  Super and the left button within five pixels of a line starts a
drag: motion writes the line's ratio and the screen follows, and the release leaves the
line where it is.  A line **inside a workspace** belongs to that workspace, so the policy
says where its lines are (`LAYOUT-BOUNDARIES`): dwindle's frame splits, master/stack's
column divider while a stack exists, and the line between the focused column and its
neighbour in scrolling (its right edge when it is the first column, its left edge
otherwise).  A policy with nothing to divide answers nothing, so a press on its boundary
stays the client's.  The modifier is required so a bare press on a tile edge belongs to
the client.  The same gesture on a **floating window** -- a floating frame, or a frame the
`:floating` layout keeps at its own rectangle -- moves it, or resizes it when the press is
on an edge or a corner; a floating window is drawn over the tiles, so it hears the press
before a line behind it.  The pointer says so while Super is held: a double arrow on a
line's axis, the diagonal at a floating window's corner, a four-way arrow on its body, and
an arrow everywhere else.  Without Super the pointer still shows that shape over chrome a
bare press can take -- a floating window's bar or border -- and stays the arrow over the
client's own pixels, because a shape only appears where the gesture would happen (D159,
D250).  Layout boundary values are live workspace state, not configuration written to
disk: a restart rebuilds the arrangement from the configuration (D150-D152).

The keyboard does the same two things, with the drag's own arithmetic.  `move-floating` and
`resize-floating` act on the focused window when it is floating: a move translates it, and a
resize moves the edge the direction names (`:up` is the top edge) while the opposite edges stay
put, so a negative step pulls that edge in.  The step is eight pixels by default -- the distance
at which the pointer would be said to be on the edge -- and a nudge that brings the moving
edge within that distance of the workspace area's edge, another window's edge or a grid line
lands on it while moving towards it: the edge ends flush against a neighbour, in line with
one, or on the grid, so one press reaches the line without counting pixels.  A window's edge
and the workspace area's edge win over the grid, so a window that has a neighbour to line up
with does that first.  `:grid` names the grid's step, `:step` the distance, and `:snap nil`
moves by exactly the step every time.  A tiled window is left alone rather than refused, so
the same keys are harmless in a workspace of tiles.  A pointer drag does not snap: a continuous gesture that jumps
fights the hand, while a discrete one that lands helps it (D160, D202).

```lisp
(define-key "Super+Escape" (end-grab))   ; the drag's own way out; not bound by default
```

A binding names a command and its arguments, positionally and by keyword:
`(rotate-frame :direction :next)`, `(focus-window :direction :previous)`,
`(switch-workspace "3")`, `(quit)`.  A workspace and a step are how a key says where and
how much: `(switch-workspace "code")`, `(switch-workspace 3)`,
`(switch-workspace :next)` and `(switch-workspace "code" :output "HDMI-A-1")` show a
workspace, its number or a direction on a named output.  `SET-WORKSPACES` controls whether
a cross-output switch focuses that output or pulls the workspace to the current one; a
selector that resolves to no workspace is an error naming the workspaces that exist.
`(adjust-master-ratio -0.05)` or `(resize-column 40)` move a divider's value by a step,
clamped to the range the layout accepts, and `(move-floating :left :step 24)`,
`(resize-floating :right :snap nil)` or `(move-floating :left :grid 16)` nudge a floating
window (D160, D202).  The workspace commands a binding may call are `switch-workspace`,
`move-window-to-workspace`, `move-workspace-to-output`, `create-workspace`,
`delete-workspace`, `set-workspace-layout`, beside `quit`, `focus-next-window`,
`focus-previous-window`, `focus-window`, `move-window`, `set-layout`, `cycle-layout`,
`rotate-frame`, `resize-column`, `adjust-master-ratio`, `consume-frame`, `expel-frame`,
`scroll-layout`, `end-grab`, `move-floating`, `resize-floating`, `overview-toggle`,
`toggle-maximized`, `minimize`, `unminimize`, `close-window`, `kill-window`,
`move-window-to-scratchpad`, `restore-window-from-scratchpad`, `scratchpad-toggle` and
`spawn`; their arguments are ordinary function arguments, and a workspace selector takes
the object, its name, its positive number or `:next`/`:previous` (declared workspace names
and numbers are checked at load or resolved on demand) (D342).  The scratchpad commands
take an optional pad name (`(scratchpad-toggle "music")`), and still accept a positional
compositor for the pre-D345 form (D345).

`(focus-window :direction :left)` focuses the window whose frame is nearest that way on
screen -- the window above a stack, not the tall master beside it, because the neighbour
has to overlap the focused window across the direction as well as lie beyond it -- and
answers nothing when there is nothing there.  `(move-window :direction :left)` swaps the
focused window's frame with that neighbour, so the window travels with its tabs and its
maximized state and the keyboard stays on it; a floating frame has no slot in the tree and
is moved by `move-floating` instead.  `(move-window-to-workspace "2")` files the focused
window into workspace 2 and follows it, `:follow nil` leaves the screen where it was, and
in a `:group` workspace the command adds a tag rather than moving the window out of one.
`(create-workspace :name "code" :number 4)` adds a workspace -- named with the first free
number unless `:name` or `:number` says otherwise -- and shows it, `:select nil` makes one
without stealing the screen, and `(delete-workspace)` removes an empty workspace and
refuses one that still holds windows.  `(move-workspace-to-output "code" "HDMI-A-1")`
moves a workspace, its clients and layout to another output, refusing a name/number clash
or a client shared with another workspace on the source output (D342).
`(set-layout :dwindle)` gives the workspace a policy and keeps the gaps and margin in
force; `(cycle-layout)` steps through the registry and skips a name that builds the policy
already running, so a key press always changes the geometry.  `(toggle-maximized)` fills
the focused frame's workspace area with the window and hides the rest -- the area being
the workspace inside the layout's `:margin`, so a maximized window keeps the gap every
other arrangement of the same workspace has (D227) -- `(minimize)` takes the
focused window out of the arrangement without closing it, and `(unminimize)` puts the most
recently minimized window of the workspace back -- a bar's activate does the same for the
window it names.  The focused window is the one with the keyboard, so a click, a rest of
the pointer in a follow-the-mouse session, or a bar's activate changes what the next key
acts on, and makes the screen that window is on the focused output (D225).
`(close-window)` asks the focused window's client to close and
`(kill-window)` ends that client's connection, which no client can ignore.
`(move-window-to-scratchpad)` keeps the focused window out of every arrangement and
`(scratchpad-toggle)` shows it as a floating frame over the selected workspace, or hides
it again; `(restore-window-from-scratchpad)` returns a member to where it came from.
Everything else in the image is still reachable from the REPL, which is the same call
without the binding in front of it.

**`ADD-SECURITY-RULE` grants globals to sandboxed connections (D359).**  A security-context
rule selects a sandbox by `:SANDBOX-ENGINE` and/or `:APP-ID` and lists the Wayland global
interface names in `:ALLOW-GLOBALS`; `DEFINE-SECURITY-RULE` is the same setter under the
declarative spelling.  The selectors take the window-rule matcher vocabulary -- a string
matches the whole value exactly, `(:regex PATTERN ...)` matches the whole value with the
rule engine's regex (honouring `:case-insensitive`), and a list matches any entry -- which
is stricter than a window rule's substring regex, matching Umbriel's security-context
selectors.  A rule with neither selector grants to every restricted client, so prefer a
narrow engine and application id.  Rules are additive: every matching rule contributes its
globals on top of the framework's baseline restricted set, and a rule cannot expose the
security-context manager, which stays hidden and refuses a bind with `nested`.  An empty or
malformed `:ALLOW-GLOBALS`, an unknown key or an invalid regex is refused by name when the
file loads; a reload clears all rules.  Grants are checked when a client asks for its
registry or binds a global, so restart a sandboxed application after changing its rules.

```lisp
(add-security-rule :sandbox-engine "org.flatpak"
                   :app-id "org.example.ClipboardManager"
                   :allow-globals '("ext_data_control_manager_v1"))
(define-security-rule :sandbox-engine "org.flatpak"
                      :allow-globals "zwlr_screencopy_manager_v1")
```

### 5.6.1 Scratchpads: named pads and their options (D187, D345)

A scratchpad is a named set of windows kept off every arrangement and shown together as
floating frames on the selected workspace of one output.  The implicit `"default"` pad
always exists, so a configuration that never mentions scratchpads behaves as before and
`(scratchpad-toggle)` / `(move-window-to-scratchpad)` act on it.  `DEFINE-SCRATCHPAD`
declares a named pad (or configures `"default"` by that name):

```lisp
(define-scratchpad "music"
  :spawn-when-empty "spotify --minimized" ; command string or word list
  :hide-when-empty t                      ; hide when the last member closes
  :proportional-size t                    ; keep sizes proportional across areas
  :modal nil                              ; no backdrop; use the windows behind
  :sticky t)                              ; stay up across workspace switches
(define-key (key "F12") (scratchpad-toggle "music"))
(define-key (key "Shift+F12") (move-window-to-scratchpad "music"))
```

`:spawn-when-empty` runs its command when an empty pad is toggled open and records that
pad as the destination for the first new window on that output, so the application joins
the pad (an explicit `:output`/`:workspace` window rule still wins).  `:hide-when-empty`
hides the pad when its last member closes; without it an emptied open pad stays open
until toggled shut.  `:proportional-size` scales a member's width, height and relative
position when the usable area changes (a move to another output); without it the member
keeps its logical pixel size and is recentred.  `:modal` (true by default) draws the
scratchpad dim/blur backdrop and owns the output; `:modal nil` draws no backdrop and
leaves focus on windows behind while the pad stays shown.  `:sticky` keeps a shown pad
over the new workspace when the output switches workspace, moving its members with it; a
non-sticky pad hides on the switch.  Only one pad is shown per output at a time (another
pad already visible there is hidden), different outputs can show different pads, and
toggling a pad visible on another output moves it to the invoking output.

`(scratchpad-toggle NAME)`, `(move-window-to-scratchpad NAME)`,
`(scratchpad-shown-window NAME)` and `(restore-window-from-scratchpad :window ... :pad ...)`
accept the pad name; the commands still accept a positional compositor for old callers.
A member remembers its source output, workspace and tiled or floating state (and floating
rectangle) when moved to a pad, and restoring it — through
`RESTORE-WINDOW-FROM-SCRATCHPAD` or `MOVE-WINDOW-TO-WORKSPACE` — puts it back there, or on
the current workspace when that workspace no longer exists.  A reload clears pad
declarations and options; a named pad the new file no longer declares is dropped after the
load and its windows restored to their remembered destinations.  The collection is
`COMPOSITOR-SCRATCHPAD`, a table keyed by pad name (`SCRATCHPAD-NAMED`,
`SCRATCHPAD-WINDOWS`), and `:is-scratchpad` matches any pad member.

**The default key map.**  `rattoon/config/init.lisp` is the fallback configuration, so its
bindings are what a session has out of the box when no user file exists (D190, D191).  The
built-in Alt map (Alt+Escape quits, Alt+j/k focus, Alt+1..9 show a workspace) stays
underneath it, and a bind for the same key replaces the built-in one.

The shipped file's modifier is a variable, not a literal: `PREFIX` below is `Super` when
rattoon has the machine's keyboard (a TTY session), and `Alt` when it runs nested inside a
compositor that already holds Super -- Umbriel or any other -- because that parent uses
Super for its own bindings and never passes it down.  The file computes it once from the
session it is being loaded into:

```lisp
(defparameter *prefix*
  (if (and *session* (eq (session-mode *session*) :drm)) "Super" "Alt"))

(defun key (chord) (format nil "~A+~A" *prefix* chord))
(define-key (key "Return") (launch "kitty"))     ; Super+Return, or Alt+Return nested
```

A configuration copied from the file inherits the rule by keeping `(key ...)`; a session
on its own TTY gets the desktop convention, one nested in another compositor gets a prefix
that reaches it.  A headless session has no keyboard, so it takes Alt too.

The floating-window layer takes a second modifier, `FLOAT` below: Alt when PREFIX is
Super, and the file's `(key2 ...)` helper.  When PREFIX is Alt that layer uses Ctrl
instead, because Alt+Alt is not a chord and Alt+arrow already focuses; the nested map has
always used Alt+Ctrl for a nudge.

| Keys | Command | What it does |
|---|---|---|
| `PREFIX+Return` | `(launch "kitty")` | the terminal the file names |
| `PREFIX+q` / `PREFIX+Shift+q` | `close-window` / `kill-window` | ask a client to close / end its connection |
| `PREFIX+Left` `Down` `Up` `Right`, `PREFIX+h` `j` `k` `l` | `(focus-window :direction ...)` | focus the window that way on screen |
| `PREFIX+Tab` / `PREFIX+Shift+Tab` | `focus-next-window` / `focus-previous-window` | walk the workspace's windows in layout order; on a frame's tabs, that cycles them |
| `PREFIX+Shift+Left` `Down` `Up` `Right`, `PREFIX+Shift+h` `j` `k` `l` | `(move-window :direction ...)` | swap the focused window's frame with its neighbour that way |
| `PREFIX+FLOAT+Left` `Right` `Up` `Down` | `(move-floating :direction ...)` | nudge the focused floating window; a nudge that reaches another window's edge or the workspace area's edge lands on it |
| `PREFIX+FLOAT+Shift+Left` `Right` `Up` `Down` | `(resize-floating :direction ...)` | resize the focused floating window from that edge, with the same snapping |
| `PREFIX+1` ... `PREFIX+9` | `(show-group "N")` | show workspace (or tag) N |
| `PREFIX+Shift+1` ... `PREFIX+9` | `(move-to-group "N")` | file the focused window there; in a group workspace it adds a tag |
| `PREFIX+bracketleft` / `PREFIX+bracketright` | `(switch-workspace :previous)` / `:next` | step a workspace, wrapping |
| `PREFIX+Shift+bracketleft` / `bracketright` | `(move-window-to-workspace :previous)` / `:next` | take the focused window a workspace back or forward |
| `PREFIX+Shift+n` / `PREFIX+Shift+c` | `create-workspace` / `delete-workspace` | a workspace in / an empty workspace out |
| `PREFIX+t` / `PREFIX+Shift+t` / `PREFIX+Shift+f` | `cycle-layout` / `(set-layout :master)` / `(set-layout :floating)` | the workspace's layout |
| `PREFIX+r` / `PREFIX+Shift+r` | `cycle-extent` / `(cycle-extent :direction :previous)` | a scrolling column's width, one preset forward or back |
| `PREFIX+Ctrl+h` / `PREFIX+Ctrl+l` | `(adjust-master-ratio -0.05)` / `0.05` | move the divider |
| `PREFIX+m` / `PREFIX+n` / `PREFIX+Shift+m` | `toggle-maximized` / `minimize` / `unminimize` | a frame fills the area / a window leaves it / comes back |
| `PREFIX+minus` / `PREFIX+Shift+minus` | `scratchpad-toggle` / `move-window-to-scratchpad` | the default scratchpad (named pads take their name argument) |
| `PREFIX+o` | `overview-toggle` | the grid of workspaces |
| `PREFIX+Escape` / `PREFIX+Shift+Escape` | `lock` / `(quit)` | start the lock client now / end the session |
| `XF86AudioRaiseVolume` / `XF86AudioLowerVolume` | the file's `volume` command | `wpctl` by one step |
| `PREFIX+ScrollDown` / `PREFIX+ScrollUp` (and `ScrollLeft`/`ScrollRight`) | `(switch-workspace :next)` / `:previous` | the wheel with a modifier is a key |

**A scroll is a binding too.**  A wheel notch or a touchpad flick is named `ScrollUp`,
`ScrollDown`, `ScrollLeft` or `ScrollRight`, and `(define-key (key "ScrollDown") ...)` puts
a command under it in the same table the keys use -- so it is checked, reloaded and replaced
like any other binding.  One gesture is one command: the first event runs it and the ones
that follow inside 150 ms are consumed without running it again, which is what makes one
flick one step through the workspaces instead of thirty.  A scroll with no modifier held, or
one whose modifiers match no binding, is the focused client's, so ordinary scrolling is
untouched.

The digits are tolerant on purpose: the number of workspaces is a command-line choice
(`--workspaces N`, explicit persistent workspaces) or a configuration declaration, so the
file's `show-group` and `move-to-group` look the workspace up and do nothing when the
session has fewer.  A session that starts with fewer workspaces therefore starts -- a
shipped file that refused to load because workspace 9 was missing would be a worse
default than a key that does nothing.  `PREFIX+Shift+n` also replaces the built-in
unminimize binding, which the file moves to `PREFIX+Shift+m`; the prefix and FLOAT
together are left for a floating window, because the prefix with an arrow already moves
the tiled one.

What exists today (D142-D162, D342): the model, the commands and the configuration.
`(screens)`, `(workspaces)`, `(workspace-named ...)`, `(workspace-designator ...)`,
`(output-workspace ...)`, `(overview)`, `(overview-frames)`, `(workspace-split-frame ...)`,
`(workspace-focus-frame ...)`, `(workspace-add-window workspace client :frame frame :float t)`,
`(workspace-tiled-frames ...)`, `(workspace-floating-frames ...)`, `(rotate-frame)`,
`(assign-client ...)`, `(move-client ...)`, `(matching-rule ...)`, `(end-grab)`, the
dynamic-workspace helpers (`(output-add-workspace ...)`, `(output-remove-workspace ...)`,
`(output-prune-workspaces ...)`, `(output-ensure-empty-ahead ...)`,
`(output-remove-empty-workspace-after ...)`, `(switch-workspace :next)`), every layout type
in the registry as a layout name, the `define-workspace`, `define-key`, `configure-output`,
`set-workspace-layout`, `set-default-layout` and `add-window-rule` setters, the pointer drag
of a workspace's layout boundary lines under dwindle, master/stack and scrolling (D150-D154),
the floating frame, the rules that fill it, the drag that moves and resizes it (D156-D158),
the keys that nudge and resize it with snapping to the workspace area's edge, another
window's edge or a grid (D160, D202), and the overview, drawn as a grid of every workspace
with pictures and drop targets and chosen by keys, click, drag or a close box (D161), with
per-output workspaces named after the connector the session programmed (D162).
`(add-output :name "HDMI-A-1" ...)` gives a running session another output -- a framework
output with a target and a `wl_output` global, and its own workspaces, layouts, exclusive
zones and cascade -- and `(remove-output output)` takes it away again, carrying all its
workspaces together to the output that is left; a window maps on the output under the
pointer (D181, D342).
`(add-virtual-output :name "virt-1" :mode "640x480" :scale 2)` is the same output into
memory, with no card behind it: a configuration may declare it, a reload updates it
instead of adding a duplicate, and `(remove-virtual-output "virt-1")` takes it away while
refusing a physical output or the last screen (D273).
The windows and the shown workspace are remembered under the output's name, so an output
added again with that name is the screen it was: declared workspaces are rebuilt, each
window goes back to its workspace, and the workspace the output showed is shown again
(D205).  `:restore-windows nil` asks for a fresh screen instead, which is what a caller
that installs its own declarations first wants.
A VT session drives every card with a screen and every connected connector on it by
itself: with no `--connector` each connector becomes a screen of its own, named after the
connector on the first card (and `<card>-<connector>` on later cards) and placed side by
side left to right.  A cable plugged in or pulled out is noticed within a second -- a new
screen is added with the declared workspaces for it, a vanished one is removed with all
its workspaces carried to the remaining output, and a monitor that comes back gets its
declared workspaces and windows again, showing the workspace it showed before (D192,
D205, D275, D342).  The remembering lasts one session: a client cannot be given back by a
file it does not outlive.
Session workspace state persistence is deliberately absent: the configuration (or the
built-in default) is the only workspace setup, a session starts on each output's
lowest-numbered workspace, and startup neither reads nor writes a state file (D342).
Crash reports are separate files and the windows a vanished output held are remembered in
the image rather than on disk, because they last only as long as their clients (D205,
D277).
A second screen on a card has its own target, its own frame and its own workspaces, but
the pointer is drawn into its frames rather than moved by a cursor plane of its own, and
its dmabuf formats are the first screen's.

### 5.7 Layouts: the six built in, and writing your own (D148)

A layout is a file in `src/layouts/` and a name in a registry.  Six ship: `:master`
(`:master-stack` is the same policy), `:dwindle`, `:floating`, `:scrolling`, `:monocle`
and `:stacking` (`:tabbed` is sway's name for it).  Each answers three questions, and the
defaults are the common case, so a policy that only tiles implements one of the three
generic functions:

| Generic | Answers | Default |
|---|---|---|
| `LAYOUT-FRAME-RECTS` | where each frame goes: one rectangle per frame | required |
| `LAYOUT-INSERTION` | where a new client's frame goes | `:column` |
| `LAYOUT-DISPLAY` | which clients of the workspace are on screen | `:frame` |
| `LAYOUT-BOUNDARIES` | the lines of the arrangement a pointer may drag | none (D151) |
| `LAYOUT-FLOATS-P` | whether every frame keeps its own rectangle and can be dragged | `nil` (D250) |

`LAYOUT-INSERTION` is `:column` (append a frame), `:split` (divide the focused frame, as
dwindle does), `:float` (give it its own rectangle) or `:scroll` (a new column at the
right).  A `:column` layout can refine the position with `LAYOUT-INSERTION-INDEX`:
`:master` answers 0 for `:new-becomes-master` (the newcomer becomes the first master and
the old last master drops into the stack) or the end of the master column for
`:new-on-top` (top of the stack), and the default appends.  A `:split` layout answers
both the direction and the side with `LAYOUT-SPLIT-PLACEMENT`: `:dwindle` takes
`:preserve-split t` to keep the parent split's axis instead of alternating, and
`:new-toward-cursor t` to put the newcomer on the pointer's side of the focused frame --
left/right for a row split and above/below for a column split.  `LAYOUT-DISPLAY` is `:frame`
(one client per frame, the frame's tab), `:stack`
(every client of every frame, which is what a pile is) or `:single` (only the focused
frame, which is what a monocle is).  `LAYOUT-BOUNDARIES` is the fourth question and the
one that decides whether a line inside a workspace can be dragged: it returns the lines the
arrangement is divided by, and a policy with nothing to divide returns nothing, because a
line it would ignore is not a control worth offering.  `:dwindle` returns its frame
splits, `:master` returns the column divider while a stack exists (`:master-count` and
`:master-ratio` are the workspace's own settings; `:position` places the master column
`:left` (the default), `:right` or `:center`, where `:center` splits the stack into two
equal side columns with the extra frame on the right), and `:scrolling` returns the line between
the focused column and its neighbour, which writes the workspace's `:column-width` in pixels
(D151, D152).  A
scrolling column's width is, most specific first: the workspace's `:column-width` in pixels, the
column's own **extent** (a fraction of the workspace area the column carries with it), the layout's
`:column-width`, the layout's `:default-extent` (or its alias `:default-extent-fraction`), and then the share
of the workspace area a strip uses when a column has said nothing.  `:extent-presets` are the
fractions `(cycle-extent)` steps a column through and `(set-extent 2/3)` picks one
outright, so a strip can hold a window worth a third of the screen and another worth all
of it; an extent up to four viewports (`(set-extent 2)`, a rule's `:scrolling-extent 2`)
makes the column wider than the workspace area and scrolls the strip across it (D321).  A strip starts at the workspace area's left edge while its columns fit -- the first
half-width window takes the left half and the second opens beside it on the right -- and
is shifted left by the focused column's overflow once they do not fit, so a third
half-width column puts the second on the left, takes the right, and pushes the first off
the edge (D248).  `:center-underfull-strip t` centres a strip narrower than the workspace area,
and `:center-focused` chooses the alignment around the focused column: `:never` (the
default, the left-then-right-edge rule above), `:always` (centre the focused column even
when the strip fits) or `:on-overflow` (centre it only once the strip is wider than the
workspace area, clamped so the strip still covers it).  `:center-on-overview-select t`
centres the column picked in the overview whatever `:center-focused` says, until the
focused column changes; `:scroll-step` is 1 to 1000 logical pixels (60 by default) and
`(scroll-layout :direction :left)` or `:right` pans the strip by that much, stopping at
the strip's edges and clearing the overview centring.  A strip no wider than the workspace area
has nowhere to pan, and a focus change to another column returns to the normal focus
rule.  Because a scrolling
strip lays its columns out from the focused one, a focus change runs the layout for every
way the focus moves -- a key, a click, follow-the-mouse, an activation, a window taking
the keyboard when it maps -- so the windows move with the strip and not only the chrome
(D247).  Replacing a workspace's layout records the rectangles in force as each frame's own
first, so converting a workspace from a tiling layout to `:floating` leaves its windows where
they are -- the key frees them to be moved rather than rearranging them (D249), and the
layout answers `LAYOUT-FLOATS-P` so a drag, a key nudge and the pointer shape treat those
frames as floating too (D250).  The workspace
is handed to the geometry function, not
just its frame tree, so a policy can read the focused client and the workspace's own
settings -- `(workspace-layout-setting workspace :column-width)`, which is where per-workspace
state goes, because each workspace owns its layout object (D148, D342).

Here is a policy in full, the way a user writes one -- the shipped example plugin carries
exactly this class in `rattoon/config/plugins/example.lisp`, so it is a file to copy rather
than code to reconstruct:

```lisp
;; ~/.config/rattoon/plugins/centred.lisp, after (load-plugin "centred") or straight in
;; init.lisp.  A file dropped there is read into RATTOON.PLUGIN/CENTRED.
(defclass centred (rattoon:layout) ())

(defmethod rattoon:layout-frame-rects ((layout centred) workspace x y width height)
  "The first frame two thirds of the workspace area, the others sharing the strip below it."
  (multiple-value-bind (x y width height)
      (rattoon:inset-rect x y width height (rattoon:layout-margin layout))
    (let* ((frames (rattoon:container-frames (rattoon:workspace-frames workspace)))
           (main (first frames))
           (rest (rest frames))
           (gap (rattoon:layout-gap layout))
           (main-height (if rest (max 1 (- height (floor height 3))) height))
           (strip-y (+ y main-height (if rest gap 0)))
           (strip-height (max 1 (- height main-height (if rest gap 0))))
           (strip (when rest (rattoon:tile-sizes width (length rest) gap))))
      (rattoon:pair-frames-with-rects
       frames
       (append (when main (list (list x y width main-height)))
               (loop for column in strip
                     for offset = 0 then (+ offset column gap)
                     collect (list (+ x offset) strip-y column strip-height)))))))

(rattoon:define-layout :centred (options)
  "One big frame, the rest in a row under it."
  (make-instance 'centred
                 :name :centred
                 :gap (getf options :gaps 0)
                 :margin (getf options :margin 0)))
```

`define-layout` registers the name, and the name is immediately legal in a configuration:

```lisp
(set-default-layout :centred :margin 8)
```

`--check-config` evaluates the file against a throwaway compositor, so the
`(rattoon:define-layout :centred ...)` form registers the name before a setter below it
names it.  A layout that arrives from a plugin loaded at runtime is in the image by the
time the setter that names it runs, because loading is evaluation and the order in the
file is the order of the calls.

The options every policy accepts are `:gaps` and `:margin`.  A policy reads the ones it
knows and ignores the rest, which is what lets a user switch `:type` without editing the
rest of the call: `:master` reads `:master-count`, `:master-ratio`, `:position`,
`:new-on-top` and `:new-becomes-master`; `:dwindle` reads `:preserve-split` and
`:new-toward-cursor`; `:scrolling` reads `:column-width`, `:extent-presets`,
`:default-extent` (alias `:default-extent-fraction`), `:center-underfull-strip`,
`:center-focused`, `:center-on-overview-select` and `:scroll-step`; `:stacking` reads
`:step`.  `(layout-types)` lists what the image has, and
`(layout-documentation :centred)` is the docstring the file gave.

Three session-wide layout keys ride on `(set-default-layout ...)` and apply whatever
policy a workspace runs (D313).  `:new-exits-fullscreen` names the kinds of arriving window
that make a workspace's fullscreen window leave fullscreen -- `:tiled`, `:floating` or
`:all`, or a list of them, with `nil` (the default) disabling the behaviour; a tiled
arrival in a scrolling strip never exits fullscreen, and `:pinned` is still refused
because the pinned arrival policy is not implemented.  `:client-maximize` chooses what a client's own maximize
request does: `:column` (the default) is the normal layout maximize inside the layout
margin, and `:edges` fills the output's usable area without the session's struts, the
layout margin, border, rounding or shadow while keeping an enabled title bar.  A floating
window keeps normal floating maximize, and the compositor's own `(toggle-maximized-window)`
key always does normal layout maximize.  `:struts` is a plist of signed `:left`, `:right`,
`:top` and `:bottom` logical pixels applied inside the layer-shell exclusive zones:
positive edges reserve space and negative edges let the layout extend beneath a panel or
past the output edge; an omitted edge is zero, and a non-integer edge, an unknown edge, a
pinned fullscreen-exit kind or an unknown client-maximize policy is refused by name.

`LAYOUT-BOUNDARIES`, described above, is the fourth question; the classes in
`src/layouts/` are the answers, and a policy that needs neither lines nor insertion can
implement only the geometry.  `:scrolling` also answers with two whole-column operations
that are not boundaries: `CONSUME-FRAME` moves the focused frame into the column before it
and `EXPEL-FRAME` gives it a column of its own after the one it is in, both binding-shaped
with an optional `:group` and both no-ops where there is nothing to merge or split (D155).

**What is not there yet.**  Layout changes between frames are still instant and moving a
scrolling column is not animated; workspace switches crossfade and the overview animates,
which is `SET-ANIMATIONS` (D251).

### 5.8 Decorations: borders, titles and tabs (D163, D164, D298, D299, D302, D303, D304, D305, D306, D307, D308, D309, D316)

**Status:** design accepted and implemented.  `SET-DECORATION` and `ADD-WINDOW-RULE`'s
`:decoration` plist are the chrome and its per-window overrides; the content inset, the rounded
border in the active or inactive colour, the rounded background and the title bar are
drawn; a frame with several clients draws a tab strip whose tabs are clicked to select
the client they name; and `zxdg_decoration_manager_v1` is negotiated, so `:bar :auto`
follows the client's answer.  Title and tab text is shaped by Pango and drawn from a
cached image, at the space each is given, with the bitmap font as the no-Pango fallback.

A frame is the unit of decoration, because it is the unit of arrangement: one client is a
window, several are tabs, and empty is a slot.  Its outer rectangle comes from the layout;
`FRAME-CONTENT-RECT` insets it by the border and the bar, and that inner rectangle is what
the shown client is configured to.  Floating frames, drag clamping and the overview use the
same helper, so the border is part of where a window is.

The inner rectangle is also what a client is told *before* it has drawn: a window joins its
frame at the commit that asks for its size, its initial configure carries that size, and the
frame -- border, bar and background -- is not drawn until the client's first buffer arrives,
so a window opening is one window appearing rather than a box with nothing in it (D246).

The frame's block travels with its client in the stack.  A window that is focused, clicked or
mapped has its client node raised, and the background, title, tabs and accent are re-placed
directly beneath the client and the border directly above it on every sync, so overlapping
windows show each window's own chrome and border (D249).

```lisp
(set-decoration :border-width 2
            :outer-border-width 2           ; optional second ring, part of the inset
            :outer-border-colour "#1a1a1f"
            :border-active "#4a90d9"        ; CSS order: #RRGGBB or #RRGGBBAA
            :border-inactive "#2a2a2a"
            :radius 8
            :corner-shape :circular         ; or :smooth for continuous-curvature corners
            :opaque-fullscreen nil          ; t: opaque backdrop, ignore rule opacity in fullscreen
            :background-active "#1e1e1e33"  ; translucent, so the blur has a backdrop
            :background-inactive "#18181833"
            :blur 12                        ; per-frame override of SET-BLUR's radius
            :drag-opacity 0.75              ; opacity while a move grab drags it
            :shadow-enabled t               ; NIL hides the shadow
            :shadow-blur 20                 ; 0 turns the shadow off; :shadow-softness is an alias
            :shadow-colour "#00000080"
            :shadow-x 0
            :shadow-y 4
            :bar :auto                      ; :auto (:on), :negotiated, :always (:forced), :never (:off)
            :bar-height 26
            :bar-position :top              ; :top, :bottom, :left or :right
            :bar-font "Inter 10"            ; a Pango description
            :title-colour-active "#ffffff"
            :title-colour-inactive "#a0a0a0"
            :title-align :left              ; :left, :center or :right
            :button-position :right         ; :right or :left; horizontal bars only
            :buttons '(:minimize :maximize :close) ; nil (default) draws none
            :button-size -1                 ; -1 derives from the bar; 1..128
            :button-gap 8                   ; 0..100
            :button-padding -1              ; -1 matches centring space; 0..100
            :button-corner-radius -1        ; -1 follows :radius; 0..100
            :button-glyph :hover            ; :always, :hover or :never
            :button-glyph-size -1           ; -1 is half the button; 1..128
            :button-glyph-stroke -1         ; -1 is a twelfth of the button; 0.5..16
            :button-background t            ; nil leaves only the symbols
            :title-format "{title}"         ; tab label: {title}, {app_id}, {index}
            :tab-max-width 220
            :tab-gap 2
            :tab-bar-padding 4              ; label space at either end of a slot (0..64)
            :tab-bar-corner-radius -1       ; detached slot radius; -1 follows :radius
            :max-tabs 0                     ; scrolling strip shows at most this many tabs
            :overflow :shrink               ; :shrink narrows slots, :scroll cycles a run
            :visible t                      ; nil hides every bar, reserving no space
            :hide-when-single nil           ; t hides the bar while a frame holds one window
            :attach :framed                 ; :framed inside the border, :joined at it, :none apart
            :gap -1                         ; space for :attach :none; -1 follows the layout gap
            :tab-bar-background "#1a1a1f"    ; slot of a tab that is not shown
            :tab-bar-text "#8a8a92"          ; its label
            :tab-bar-active "#7aa3ff"        ; shown tab's slot in the focused frame
            :tab-bar-active-text "#141419"   ; its label
            :tab-bar-active-unfocused "#292933"      ; shown tab's slot in an unfocused frame
            :tab-bar-active-unfocused-text "#e8e8ea" ; its label
            :tab-bar-gap "#0d0d10")           ; between slots in a joined or framed bar

(set-blur :enabled t :radius 12         ; master switch and fallback frame radius
          :client-requests t            ; honor ext_background_effect_v1 regions
          :optimized t                  ; request the shared cached path (currently live)
          :passes 2                     ; 0..8 separable kernel passes
          :noise 0.02                   ; 0..1 deterministic grain
          :brightness 0.9               ; 0..2 colour multipliers
          :contrast 0.9
          :saturation 1.1)
(set-colors :overview-background-tint "#101010"
            :overview-workspace-background "#1c1c1c"
            :overview-frame "#4a4a4a"
            :overview-badge "#3a5f8a"
            :text-primary "#e8e8e8" :text-muted "#b8b8b8")
(add-window-rule :app-id "firefox" :decoration '(:bar :never :radius 0))
```

- **One bar, two readings.**  A frame with one client shows its title; a frame with several
  shows one tab per client, the shown one highlighted.  A press on a tab selects that
  client, the same operation as `ROTATE-FRAME` with an index.
- **Active and inactive.**  A frame containing the focused client uses the active colours;
  the rest use the inactive ones.  A focus change damages two borders and two bars, not the
  screen.  The colours are resolved after the keyboard moves, so a workspace switch colours the
  frame it returns to rather than the one it left (D226).
- **Title bar modes.**  `:bar :auto` (Umbriel's `:on`) follows the client's decoration
  preference: it hides the bar for a client whose preference is client-side, draws one
  for a client that asks for server-side decoration, and draws one for a client that
  never binds the manager and so has no preference.  `:bar :negotiated` is stricter: it
  draws a bar only when the client actually negotiated server-side decorations, so a
  window that never created a decoration object, or was answered client-side, gets none.
  `:bar :always` (Umbriel's `:forced`) draws a bar regardless of client preference, and
  `:bar :never` (Umbriel's `:off`) hides it.  The compositor agrees with the mode a
  client requests rather than overriding it, because decorating a client that has drawn
  its own header bar draws two.  The border is independent: a client-side decoration
  still gets the frame's border unless its width is 0.
- **`:title-align`** places a bar's title -- or each tab's title -- within its slot:
  `:left` (the default, preserving rattoon's previous drawing), `:center` or `:right`.
  Umbriel's tab bar defaults to center alignment; rattoon keeps `:left` when the key is
  omitted and the docs call out the difference.  On a single-client bar with buttons the
  title area clears the button row, and a centered title centers in the remaining room.
- **Title-bar buttons (D316).** `:button-position` puts window buttons on the `:right`
  (the default) or `:left` of a single-client horizontal bar; `:buttons` lists the
  kinds from the title outward (`:minimize`, `:maximize`, `:close`; strings accepted,
  no duplicates, `[]` for none) and defaults to NIL so an omitted setting keeps
  rattoon's previous buttonless bar, where Umbriel draws all three; the shipped
  `rattoon/config/init.lisp` enables all three explicitly.  The last list entry sits at
  the bar's outer edge.  `:button-size` (-1 derives from the bar's thickness;
  1..128), `:button-gap` (0..100), `:button-padding` (-1 matches the vertical centring
  space; 0..100) and `:button-corner-radius` (-1 follows `:radius`; 0..100) shape the row.
  On a narrow bar the padding shrinks first, then the gap, and the innermost buttons that
  still do not fit are left out.  `:button-glyph` draws the symbols `:always`, on
  `:hover` (the default; while hovered or pressed) or `:never`; `:button-glyph-size` (-1
  is half the button; 1..128) and `:button-glyph-stroke` (-1 is a twelfth of the button;
  0.5..16) size the drawn X, outlined square and underscore; `:button-background NIL`
  leaves only the symbols, and `:never` with no background hides the buttons and returns
  their space to the title.  A press on a button is consumed; its action runs on release
  over the same button (close, minimize, or maximize/restore, with maximize disabled for
  a fixed-size window).  A tab group draws its tab strip instead, and side bars draw no
  window buttons.  The nine `SET-COLORS` keys `:title-bar-close`, `:title-bar-close-glyph`,
  `:title-bar-close-glyph-hover`, `:title-bar-maximize`, `:title-bar-maximize-glyph`,
  `:title-bar-maximize-glyph-hover`, `:title-bar-minimize`, `:title-bar-minimize-glyph`
  and `:title-bar-minimize-glyph-hover` colour the fills and resting/hover symbols; they
  are decoration defaults that `SET-DECORATION` and window rules can override.  Every
  key is a decoration key a window rule can override and a reload restores the defaults.
- **`:title-format`** composes the label of each tab on a frame with several clients.
  `{title}` is the client's title, falling back to its application id when it has none;
  `{app_id}` is the application id and `{index}` the tab's 1-based position.  The
  default `"{title}"` preserves the previous labels, an empty template draws the slots
  alone, and any other text or braces are copied through unchanged.  A single-client
  frame's bar is the title bar and still shows the window title rather than a tab label.
  A non-string template is refused with a message naming the option (D305).
- **`:max-tabs` and `:overflow`** decide what a strip does when a frame holds more tabs.
  `:overflow :shrink` (the default, preserving rattoon's previous narrowed slots) fits
  every tab by narrowing them and ignores `:max-tabs`.  `:overflow :scroll` with
  `:max-tabs` from 0 to 64 shows at most that many slots at once (0 shows every tab as
  before): the run follows the shown tab, moving one slot at a time as focus steps
  through tabs, and the bar draws `‹` and `›` cycle buttons at its ends that select the
  previous and next tab, wrapping at the ends unless `SET-TABS` `:wrap-focus` is NIL.  A
  press on a button cycles the tabs and never reaches a client; the press hit test reads
  the same run geometry the drawing used.  Both keys are decoration keys a rule can override; an out-of-range `:max-tabs`
  or unknown `:overflow` is refused naming the option.  Umbriel defaults to `:scroll`;
  rattoon keeps `:shrink` when the key is omitted (D306).
- **`:visible` and `:hide-when-single`** gate whether a frame draws its bar at all.
  `:visible` defaults true; nil hides every frame's bar and reserves no space for it,
  winning over `:bar` and per-frame bar modes.  `:hide-when-single` defaults nil; true
  hides the bar and its space while the frame holds fewer than two clients (an empty
  slot or one window) and leaves a multi-client tab strip drawn.  Rattoon keeps no
  persistent tab-group flag and draws one bar for both a single window's title and a
  tab strip, so these switches gate the whole bar -- a one-window frame loses its title
  bar too -- and both are decoration keys a rule can override.  Hidden tabs still cycle
  from the keyboard and commands, but their strip cannot be pressed (D305).
- **`:attach` and `:gap`** decide how the bar meets the window.  `:framed` (the
  default, preserving rattoon's previous picture) keeps the bar inside the frame's
  border; `:joined` sets the bar against the border's outer edge with no gap; `:none`
  sets it apart by `:gap`, an integer from -1 to 500 where -1 follows the workspace
  layout's gap.  `:joined` and `:none` put the bar outside the border rings and span
  the frame's full width, with the window background, border rings and shadow around
  the window alone; `:none` takes the gap from the content as well.  A `-1` gap is
  resolved to the layout gap when a frame's decoration is settled.  Umbriel defaults
  to `:attach :none`; rattoon keeps `:framed` when the key is omitted and an unknown
  attach mode or out-of-range gap is refused naming the option (D307).
- **Tab-bar colours.**  `:tab-bar-background`, `:tab-bar-text`, `:tab-bar-active`,
  `:tab-bar-active-text`, `:tab-bar-active-unfocused`,
  `:tab-bar-active-unfocused-text` and `:tab-bar-gap` colour a multi-client strip's slots
  and labels: the shown tab uses the active colours in the focused frame and the
  active-unfocused colours in any other frame, and the remaining tabs use the background
  and text colours.  Each defaults to NIL, which draws no slot fill and falls back to
  the frame background or existing title colours, so an omitted table preserves the
  previous picture; a coloured active slot replaces the two-pixel accent line under the
  shown tab.  The gap colour paints the strip between slots in a joined or framed bar;
  a bar outside the window background always paints a strip fill, in the gap colour
  when set and the frame's active or inactive background otherwise.  A single-client
  title bar keeps the title colours and frame background.  `:tab-bar-urgent` and
  `:tab-bar-urgent-text` are refused by name until rattoon tracks urgency for hidden
  tabs, and a malformed colour, attach mode or gap is refused naming the option (D307).
- **`:bar-position`, `:tab-bar-padding` and `:tab-bar-corner-radius`** complete the
  tab-bar matrix. `:bar-position` accepts `:top`, `:bottom`, `:left` or `:right`
  (strings too); a left or right bar runs down the frame's side with its slots stacked
  vertically and titles still reading across, its cycle buttons at the top and bottom
  with `▴`/`▾` glyphs, and its accent strip on the edge facing the window. A framed side
  bar sits inside the border rings and takes the bar-side client corners out of the
  rounded clip; a joined or unattached one sits outside the border and leaves all four
  window corners rounded. `:tab-bar-padding` (0 to 64, default 4 preserving rattoon's
  previous padding; Umbriel defaults to 8) is the space a label keeps from either end
  of its slot and applies to the single-client title as well. `:tab-bar-corner-radius`
  (-1 to 100, default -1 following the frame's `:radius`) rounds each detached
  (`:attach :none`) slot fill and its strip; a joined or framed bar keeps square slot
  fills because its outer corners follow the window's. Both keys are rule-overridable,
  an unknown position or out-of-range value is refused naming the option, and a reload
  restores the defaults (D308).
- **Per-rule overrides.**  Every key above may also appear in a rule's `:decoration` plist, and the first matching
  rule wins (D157; D320 adds the top-level `:blur`, `:blur-popups`,
  `:blur-client-requests`, `:blur-optimized` and `:dim-behind` switches described in the
  rules section).  A rule with `:border-width 0` and `:radius 0` is a borderless window.
- **`:outer-border-width` and `:outer-border-colour`** draw a second ring outside the
  inner border with its own colour, following the frame's rectangle and corner radius
  (D302).  The outer ring is one colour for focused and unfocused frames; the inner
  ring keeps `:border-active` and `:border-inactive`.  Both rings are the client's
  inset, so the content rectangle and bar sit inside their total width, and a window
  rule's `:decoration` plist can override either key.  The width defaults to 0 (no outer
  ring) and a negative or non-integer width is refused; the colour defaults to
  `#2a2a2a`.
- **Rounded corners** apply to the frame's background, its border and the client inside it:
  the background is a rounded rectangle, the border is the same shape stroked, and the
  client is clipped to the frame's inner radius (radius minus border width) on the corners
  its content rectangle shares with the frame.  A top bar leaves the bottom client corners
  rounded, a bottom bar leaves the top ones, and a barless frame rounds all four (D257).  A
  radius of zero takes the rectangle path, so little or no rounding costs no more than before.
- **`:corner-shape`** selects how the corner meets the straight edges: `:circular` uses plain
  circular arcs and `:smooth` uses a gradient-normalised Lp superellipse that eases out of
  the edges and blends to a circle as the radius reaches half the shorter side, so
  full-radius corners and pills stay circles either way (D303).  The shape applies to the
  frame's background, both border rings, its shadow, the backdrop blur mask and the client's
  rounded clip, and a window rule's `:decoration` plist can override it.  It defaults to
  `:circular`, preserving rattoon's previous corners when the key is omitted; Umbriel
  defaults to `smooth`.  An unknown value is refused with a message naming the option.
  Both renderers share the signed-distance geometry in `cf.render:rounded-rect-distance`
  and `cf.render:corner-shape-extent`, so the CPU masks and GLES2 shaders agree.
- **Server-side decoration** is negotiated with `zxdg_decoration_manager_v1`; a client that
  never binds it is treated as "no preference" and gets the bar in `:auto`.  With no
  option the compositor agrees with the client's request.
- **`:prefer-no-csd t`** answers `server-side` to every decoration negotiation, asking
  clients that support it to leave their decorations to the compositor instead of
  drawing their own header bars.  It is a `SET-DECORATION` key and not a rule key; a
  reload that changes it answers the windows already on screen again (D298).
- **Fullscreen windows and `:opaque-fullscreen`.**  A fullscreen frame fills its workspace's
  usable area, ignoring the layout's gaps and margin; it draws no border rings, title
  bar, corner radius or shadow, and the workspace's other frames are hidden behind it
  (D304).  `:opaque-fullscreen` is a `SET-DECORATION` session key, not a per-window
  rule key, deciding the backdrop: with `t` the frame paints the screen background
  colour (`cf:compositor-background`) behind the client, ignores a window rule's
  `:opacity` on that window, and keeps fullscreen blur off; an opaque client then
  draws no extra backdrop item, leaving one opaque fullscreen buffer eligible for
  direct scanout.  With `nil` (the default, preserving rattoon's previous opacity and
  desktop show-through behaviour, unlike Umbriel's `true`) a translucent fullscreen
  window shows the desktop behind it, and a configured blur frosts that desktop
  without tinting it.  A reload that omits the key restores the false default.
- **`:client-side t`** says the session expects its clients to draw their own decorations:
  every negotiation is answered `client-side`, whatever the client asked for, and the frame
  follows that answer, so with `:bar :auto` no window gets a title bar.  It is a
  `SET-DECORATION` key and not a rule key, because it is about the protocol answer every client receives
  rather than one window's chrome; `:bar :always` still draws a bar, and a client that
  cannot negotiate decorations keeps one, since only the compositor can give it a title.
  It keeps precedence when a file sets both `:client-side t` and `:prefer-no-csd t`, and a
  reload that changes it answers the windows already on screen again.
- **`:drag-opacity`** multiplies a frame's opacity while a move grab carries it: dragging
  a floating window by its bar, with the drag modifier, or through a client-requested
  move.  The window and its chrome nodes fade together; a resize drag keeps the resting
  opacity.  The value is between 0 and 1 and defaults to 1, so omitting it preserves the
  previous behaviour (D298).  A window rule's `:opacity` is the resting value the fade
  multiplies, and release restores that resting value.
- **Text** is laid out by Pango and drawn from a cached image (`cf.text`, D164), at the
  output's scale, with an ellipsis at the space the bar or tab gives it; the 5x7 bitmap
  font remains the fallback when Pango is absent.  A client with no title shows its
  application id.  A workspace's lone empty placeholder frame draws no chrome at all
  (D310); a split empty slot still draws its bar and border, so it is visible before it
  is filled.
- **`:blur`** frosts what is already on the screen under the frame's rounded background
  before the translucent `:background-*` colour is painted over it (D251).  It is a
  radius in layout pixels; NIL (the default) inherits `SET-BLUR`'s radius, while zero
  turns blur off for that frame.  A window rule's `:decoration` plist overrides it like
  any other chrome key.  The frame needs a translucent background for the blur to be
  visible, and a translucent client multiplies its own alpha with the frame's: the
  shipped file uses `#1e1e1e33` so a kitty with `background_opacity 0.70` still shows
  the wallpaper through both layers.  Both renderers run the same separable nine-tap
  kernel on the CPU and in GLES2, so a blur is defined in pixels rather than per
  renderer; the kernel can be repeated `:passes` times and the result adjusted before
  compositing (D317).
- **Blur policy.** `SET-BLUR` owns the session-wide settings: `:enabled` (default
  true) is a master switch that NIL turns every backdrop blur off, including one a
  frame's decoration names, the scratchpad backdrop and client requests, and `:radius`
  (default 0, off; 0..100) is the layout-pixel radius a frame uses when its decoration
  does not name `:blur` (D299).  `:client-requests` (default true) honors
  `ext_background_effect_v1` regions; the manager global is always advertised and its
  blur capability is sent only while both `:enabled` and `:client-requests` allow it,
  and reloads or `SET-BLUR` updates the capability for bound managers (D317).
  `:passes` (0..8, default 1; zero disables blur), `:noise` (0..1, default 0),
  `:brightness`, `:contrast` and `:saturation` (0..2, default 1) are the renderer
  controls shared by frame backgrounds, the scratchpad backdrop and client-requested
  regions; identity defaults reproduce the previous single-pass blur (D317).
  `:optimized` (default true) is accepted and stored as the shared-cached-path request;
  the current single-scene renderer draws the live backdrop for either value, because
  it has no separate wallpaper-only source.  An explicit `:blur` on `SET-DECORATION` or
  a rule still overrides the radius, including zero.  A rule can also override the
  client-request policy and optimized entry for its window and popups, turn popup blur
  on over their whole rectangle, and draw a dim-behind shade under its output rectangle
  (D320); a rule's `:blur-ignore-alpha` threshold masks blur by client content alpha in
  both renderers (D321).  A reload that omits `SET-BLUR` restores every default.  A client's blur region
  is clipped to its surface and rounded clip, and a region removed with a null wl_region
  or by destroying the effect object takes effect at the next commit.
- **`:shadow-enabled`, `:shadow-blur` (`:shadow-softness`), `:shadow-colour`,
  `:shadow-x`, `:shadow-y`** draw a soft shadow under a frame that has a shown client,
  following the frame's rectangle and corner radius (D251).  `:shadow-enabled` defaults
  to true and NIL hides the shadow even when its blur is positive; `:shadow-softness` is
  an accepted alias for `:shadow-blur` and `:shadow-blur` wins when both are written.  A
  zero `:shadow-blur` (the default) draws none; an empty frame slot never draws a shadow,
  because there is no window to lift off the desktop.  Both keys work on
  `SET-DECORATION` and in a window rule's `:decoration` plist, and a negative softness is
  refused with a message naming the option.

- **Shared palette (`SET-COLORS`).**  One setter names Umbriel's `[colors]` vocabulary as
  a property list and stores a `COLOUR-PALETTE` on the compositor (`COMPOSITOR-COLOURS`).
  Top-level keys are `:background`, `:text-primary`, `:text-muted`, `:accent-primary`,
  `:accent-secondary`, `:warning`, `:error`, `:insert-hint`, `:backdrop` and `:shadow`;
  border keys `:border-focused`, `:border-unfocused` and `:border-outer`; overview keys
  `:overview-background-tint`, `:overview-workspace-background`, `:overview-badge` and
  rattoon's own `:overview-frame`; title-bar keys `:title-bar-background`,
  `:title-bar-background-unfocused`, `:title-bar-text`, `:title-bar-text-unfocused`,
  the button fills `:title-bar-close`, `:title-bar-maximize`, `:title-bar-minimize`,
  and their symbol colours `:title-bar-close-glyph`, `:title-bar-close-glyph-hover`,
  `:title-bar-maximize-glyph`, `:title-bar-maximize-glyph-hover`,
  `:title-bar-minimize-glyph` and `:title-bar-minimize-glyph-hover`; and tab-bar keys
  `:tab-bar-background`, `:tab-bar-text`, `:tab-bar-active`, `:tab-bar-active-text`,
  `:tab-bar-active-unfocused`, `:tab-bar-active-unfocused-text` and `:tab-bar-gap`.  A
  colour is a CSS-order string or a premultiplied integer; `:backdrop` and the tab-bar
  keys also accept NIL.  The border,
  shadow, title-bar and tab-bar entries are the defaults `SET-DECORATION` starts from, so
  an explicit `SET-DECORATION` key wins over the palette and a window rule's `:decoration`
  plist wins over both, whatever order the file calls `SET-COLORS` and `SET-DECORATION`;
  a file that calls neither keeps the previous built-in picture.  The overview reads the
  text, warning, error, insert-hint and overview entries for its sheet, tiles, frame
  outlines, labels, titles, selection and drop rings, close boxes and drag ghost, and
  `:backdrop`, when set, paints behind an opaque fullscreen window instead of
  `cf:compositor-background`.  `:background`, `:accent-primary` and `:accent-secondary`
  are stored for panels and emphasis rattoon does not draw yet.  A malformed colour,
  NIL on a required key, an unknown key and the urgent tab-bar colours are all refused by
  name; an omitted key keeps its previous value, a `SET-COLORS` while the overview is
  open refreshes it, and a reload restores every default (D309, D316).

What is not in the slice: the urgent tab-bar colours (until hidden tabs can be urgent),
dragging a tab out of a frame, and rich text in a title.

### 5.8.1 Motion: curves, event tables, window transitions and drag physics (D251, D252, D253, D254, D258)

```lisp
(set-animations :enabled t                 ; master switch for every transition
                :duration 0.25             ; seconds; 0 (the built-in default) is instant
                :curve :ease-out           ; default for every event
                :windows-in '(:style :popin :scale 0.5
                              :curve (:spring 1.0 900.0))
                :windows-out '(:style :popin :scale 0.8
                               :curve (:spring 1.0 1400.0))
                :windows-minimize '(:scale 0.8 :curve (:spring 1.0 900.0))
                :windows-move '(:curve (:spring 1.0 800.0))
                :windows-resize '(:curve (:spring 1.0 900.0))
                :windows-opacity '(:curve (:spring 1.0 900.0))
                :workspaces '(:style :slide :curve (:spring 1.0 800.0))
                :overview '(:curve (:spring 1.0 800.0)
                            :workspace-curve (:spring 1.0 1000.0))
                :scratchpad '(:dim 0.8 :blur nil)
                :dialogs '(:dim 0.3)
                :border '(:curve (:spring 1.0 900.0))
                :dim-unfocused '(:dim 0.0)
                :layers '(:enabled nil)
                :windows-drag '(:physics t :stiffness 36.0 :damping 6.5
                                :coupling 100.0 :pointer-response 2.0
                                :max-displacement-px 200.0
                                :settle-after-pause-s 0.25))
```

Every event table takes `:enabled`, `:duration` and `:curve`, inheriting the top-level
values when it names none.  Its own extras:

| Event | Extras | What it animates |
| --- | --- | --- |
| `:windows-in` | `:style`, `:scale`, `:effect` | a window opening: `:popin`, `:zoom`, `:slide`, `:fade`, `:none` |
| `:windows-out` | `:style`, `:scale`, `:effect` | a window closing, keeping its last frame until the end |
| `:windows-minimize` | `:scale`, `:effect` | floating minimize and restore toward the bottom centre |
| `:windows-move` | none | a window's position during reflow, maximize and restore |
| `:windows-resize` | none | its frame size while the client stays at native pixel scale and is clipped |
| `:windows-opacity` | none | focus/target changes to a window rule's `:opacity` |
| `:workspaces` | `:style`, `:effect` | workspace switching: `:slide`, `:fade`, `:reveal` |
| `:overview` | `:workspace-curve`, `:effect` | open/close and the selection ring's navigation |
| `:scratchpad` | `:dim`, `:blur` | the backdrop behind a visible modal scratchpad |
| `:dialogs` | `:dim` | the shade over a parent while a parented toplevel is attached |
| `:border` | none | the focus-border colour |
| `:dim-unfocused` | `:dim` | the dark shade over unfocused window content |
| `:layers` | none | layer-shell map fades |
| `:windows-drag` | `:physics` plus tuning | the elastic-sheet drag |

Move and resize run on independent timelines, so a slow move can still resize quickly.
While a size animates, the frame's chrome follows the animating rectangle, but the client's
own pixels keep their native scale: its node rides the frame's origin and is clipped to the
animating content rectangle, so a terminal's text does not stretch with the window and then
snap back when the animation ends (D253).  A client commit during the animation still
refreshes its window-geometry clip, even though the animation owns the node's position, so
a wider buffer is not left clipped to its old width when the motion settles (D254).  A
pointer grab suppresses layout animation because the drag is the motion.  A hidden
workspace's last drawn rectangles are not a layout-animation start; selecting it snaps
its frames to the current layout so the workspace transition does not fight a stale
move (D358).  `:slide` for workspaces moves the old workspace out and the new
one in by one workspace width; `:reveal` wipes the incoming workspace in over the outgoing one with
a horizontal clip that follows the workspace order (left to right forward, right to left back),
without blending the two pictures (D253).  Dim and blur stay active with animation off.

**Curves.**  A curve is a built-in name (`:linear`, `:ease`, `:ease-in`, `:ease-out`,
`:ease-in-out`, `:ease-in-cubic`, `:ease-out-cubic`, `:ease-in-out-cubic`,
`:ease-out-quad`, `:snappy`, `:bounce`, `:elastic`), a cubic Bézier as four numbers
(`'(0.05 0.9 0.1 1.0)`) or a comma-separated string, a spring as `(:spring damping
stiffness)` or `"spring:1,900"`, a function from 0..1 to 0..1, or a name registered
with `DEFINE-CURVE`.  Spring damping below 1 overshoots, 1 arrives without overshoot,
above 1 approaches more slowly, and greater stiffness settles faster; a spring chooses
its own duration, so `:duration` does not apply to it.

```lisp
(define-curve :my-bezier '(0.05 0.9 0.1 1.0))
(define-curve :my-bounce '(:spring 0.5 200))
```

**Effects.**  `:effect` names a shader preset from the registry in `cf.render`; the
transition applies it to the picture nodes it animates (the client's buffer, snapshot or
text) at full strength at the start and fades it to identity as the transition settles.
The shipped presets are `:pixelate`, `:wave`, `:ripple` and `:swirl`; `:none` clears it.
They are honoured by the window open, close and minimize, workspace and overview
transitions.  The `:reveal` style remains a spatial clip wipe rather than a shader
effect.

Each preset has a GLES2 fragment shader and a CPU warp function so both renderers draw
the same shape; a configuration can register its own name with both halves:

```lisp
(define-effect :mirror
  :glsl "precision mediump float;
         varying vec2 v_texcoord;
         uniform sampler2D texture_sampler;
         uniform vec2 uv_origin;
         uniform vec2 uv_scale;
         void main() {
             vec2 uv = vec2(1.0 - v_texcoord.x, v_texcoord.y);
             gl_FragColor = texture2D(texture_sampler, uv_origin + uv * uv_scale);
         }"
  :pixel (lambda (u v progress width height)
           (declare (ignore progress width height))
           (values (- 1d0 u) v)))

(set-animations :windows-in '(:effect :mirror :duration 0.2))
```

The shader contract is GLSL ES 1.00: `v_texcoord` runs from `(0,0)` at the rectangle's
top-left to `(1,1)` at its bottom-right; `uv_origin` and `uv_scale` map that logical
square to the sampler; `progress` runs `0..1`, with `0` the identity; `size` is the
rectangle in device pixels and `texel_size` its reciprocal.  The fragment shader samples
`texture2D(texture_sampler, uv_origin + uv * uv_scale)`.  The CPU function receives `(U V
PROGRESS WIDTH HEIGHT)` and returns the source `(U V)`.  A shader-only effect still draws
on the GLES2 renderer and leaves the picture unchanged on the reference pixman renderer,
which has no shader compiler.  An unknown `:effect` name is refused when the configuration
is read rather than drawing nothing silently.

**Drag physics.**  With `:windows-drag :physics t` (and the master switch on), dragging a
floating window bends its content like an elastic sheet pinned under the pointer and
settles when released or held still.  Out-of-range tuning values are clamped and logged;
they apply from the next drag.  `:stiffness` (1..10000, default 36) is how strongly the
sheet returns to rest, `:damping` (1..100, default 6.5) how fast wobble decays,
`:coupling` (0..10000, default 100) the rigidity between neighbours, `:pointer-response`
(0..10, default 2) how far pointer motion loads the sheet (0 keeps the window rigid),
`:max-displacement-px` (1..4000, default 200) the excursion cap, and
`:settle-after-pause-s` (0.1..5, default 0.25) the rendering pause after which the sheet
snaps back to rest.  The window's content is drawn as one snapshot warped over the
deforming mesh, and the frame's shadow, background, border, title, tabs, highlight and
shade follow the same lattice field, so there are no tile seams and the whole frame bends
with the client; the live client node returns when it settles (D253, D256).  The snapshot
is kept directly above the frame's background and title on every motion, so a layout sync
cannot re-place the opaque chrome over the dragged picture (D255).

```
./scripts/rattoon.sh --check-config
```

A reload resets all animation tables to the built-in instant defaults (master on,
duration zero, curve `:ease-out-cubic`), clears curves registered with `DEFINE-CURVE`,
and clears effects registered with `DEFINE-EFFECT` back to the shipped presets.  The old
`:workspace-duration`, `:overview-duration` and `:easing` spellings still work and are
equivalent to setting the matching table.

### 5.9 Idle: blanking and the session lock (D174)

```lisp
(set-idle-policy :timeout 300  ; five minutes: ask for a lock
                  :blank 600   ; ten minutes: screen blank
                  :blank-colour nil ; nil follows the palette :background, or "#141419"
                  :lock-command '("swaylock" "-c" "101010"))
```

- **Both delays are absolute**, measured from the last input, so `:blank` smaller than
  `:timeout` is "black first, lock later".  Either may be omitted, and a file that never
  calls the setter never starts the timer: a session that did not ask to lock must not.
  The values are seconds, and a blank or lock timeout of zero is refused rather than read as
  "immediately".
- **`:lock-command` is a program and its arguments**, one string per word, because the
  compositor cannot lock itself: under `ext-session-lock` the lock is a client's.  Which
  client is a line in your own configuration -- `swaylock`, `hyprlock`, `gtklock`, or a
  lock screen you write -- and the compositor does not change when you replace it.  They
  are interchangeable because they speak the same protocol; `swaylock`'s whole path was
  walked on a real VT (D184): keyboard under the lock, a password through PAM, a wrong
  password redrawing, the right one unlocking.  `scripts/lock-demo.sh` is the scripted
  harness that drives the flow without a person.  The command is
  started through `env` with this session's `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` and the
  rest of the environment untouched, so a nested session's lock client locks the inner
  compositor.  The program is started once per idle period, its output goes where the
  compositor's does, and its exit is logged: after unlocking, at info; without locking, as a
  warning; while the session is still locked, as an error, because the session then stays
  locked (D173).  That reading needs a client that stays in the foreground: one that
  daemonizes after locking -- swaylock's `-f` -- leaves the supervised child having
  exited while the lock is held, which the compositor cannot tell from a lock screen that
  died, so the examples have no `-f`.
- **A blank** paints the screen the blank's own opaque colour, hides the pointer and
  gives every mapped client its buffer and frame callback back, so nothing stalls.  The
  colour is the shared palette's `:background` by default (so `set-colors :background`
  changes it) or an explicit `:blank-colour` on `set-idle-policy` (a colour string or
  premultiplied integer; nil returns to the palette) (D357).  Input
  wakes it with one full frame.  A backend that can also stop driving the connector does so
  -- the VT backend sets the CRTC's ACTIVE property to 0 after the blank frame is on the
  screen and to 1 before the waking frame, which is DPMS in atomic form: the mode, the
  framebuffer and the plane stay programmed (D182, corrected by D185); headless and nested
  sessions keep the blank frame, which is the whole blank there.
- **An idle inhibitor** — a client such as a video player that asked the output not to blank
  or lock — keeps the session awake and wakes a blanked screen; the countdown restarts from
  the moment the last inhibitor went away.
- **A sleep and a lock request are the same lock.**  logind's `PrepareForSleep` and a
  `Session.Lock` request (from `loginctl lock-session`, a lid policy that asks for a lock, or
  anything else that tells the session manager to lock) call `:lock-command` through the
  same path as `(lock)`, so there is one program and one supervision.  The laptop lid's own
  `LidClosed` property is separate: it runs `SET-EVENTS`' `:lid-close` and `:lid-open`
  commands once for the state found when the monitor opens and again on each change, with
  logind's combined state across every switch (D359).  A `Session.Unlock` is
  noted in the log and left to the lock client, because the session lock is the client's to
  release.  The subscription is best-effort: a container with no system bus, or a session
  with no logind session, starts with no sleep signals and says so once at info level.  The
  session is identified by `XDG_SESSION_ID`, falling back to this process's id.  logind is
  also asked for a delay inhibitor, a descriptor it hands back, so the machine waits for the
  locked frame instead of racing it; the hold is released the moment the lock protocol
  reports the frame presented, taken again when the machine wakes, and given up after four
  seconds if no frame arrives (D176).  A lock taken for its own sake releases nothing.
- **`(lock-now)`** is a command a key may be bound to: `(define-key "Super+l" (lock-now))` locks now, as
  the timeout would.  While the session is locked no binding, grab or switcher runs, keys and
  clicks go to the lock client, and the pointer is hidden; unlocking returns the keyboard to
  the window that had it when the lock was accepted.

`scripts/lock-demo.sh` is a demonstration lock client that drives the whole flow end to end
(`--unlock-after` for a session with no input, `--colour` for the fill).  It authenticates
nobody and is not a product lock screen.  The product path is whatever your configuration
names in `:lock-command`: an external client such as `swaylock`, `hyprlock` or `gtklock`,
which the compositor starts and supervises without knowing which one it is.  `swaylock`
was walked through the wrong and the right password on a real VT (D184).

## 6. Testing

- Loading: a file is evaluated as Lisp; a computed value and a loop reach the setters; a
  form that signals is reported with the file and the session keeps running with the
  changes the earlier forms made.
- Setters: one fixture per component; a list option is a list, a colour is converted, a key
  is parsed into a mask and a key name.
- Reload: a broken config changes nothing (assert outputs, binds, workspace assignment);
  a good one changes exactly what it says.
- Atomic output config: an impossible mode must not blank the display.
- Eval channel: forms round-trip; errors are values, never debugger entries; deadline aborts
  `(loop)`; peer check rejects another uid; socket mode is 0600; a slow reader cannot grow
  the compositor.
- Functions: ordinary unit tests, which is the point — the control surface has no separate
  conformance suite to maintain.

## 7. Non-goals

- A message layer, command registry, JSON schema, event bus or subscription protocol (D14).
- A TOML reader (D11).
- Remote control. The socket is local, `0600`, peer-checked; there is no TCP listener,
  because a compositor is not a network service.
- A sandbox around the eval channel. It is a shell; treat it like one.
