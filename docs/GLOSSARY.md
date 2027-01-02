# Rattoon Wayland stack

A Wayland implementation in Common Lisp, from the socket up: the protocol core,
client, server, compositor framework, tinywl parity compositor and rattoon. This
glossary names the concepts shared across those systems; it is domain language,
not a specification and not a map of implementation.

## Language

### Protocol and wire

**Wire**:
The byte-level message format shared by both ends of a Wayland connection: a framed sequence of **Message**s carrying arguments and, where needed, file descriptors.
_Avoid_: wire protocol, transport (for the format itself)

**Message**:
One framed unit on the **Wire**, naming an **Object ID**, an **Opcode**, a size and the arguments of a **Request** or **Event**.
_Avoid_: packet

**Interface**:
A named Wayland protocol type, such as `wl_surface`, that declares a version, its **Request**s, its **Event**s and its enums.
_Avoid_: class, protocol object

**Request**:
A **Message** a **Client** sends to a server on a **Protocol object**, asking the server to act on its **Resource**.
_Avoid_: command, call

**Event**:
A **Message** a server sends to a **Client**, usually in reply to a **Request** or because compositor state changed.
_Avoid_: notification

**Opcode**:
The index of a **Request** or **Event** within its **Interface**; it selects the operation for an **Object ID**.
_Avoid_: method number

**Object ID**:
The 32-bit identifier a connection uses to name a **Protocol object**. Ids are per connection, with 1 reserved for `wl_display` and the two ranges allocated by client and server respectively.
_Avoid_: handle, global id

**Protocol object**:
An instance of an **Interface** known to both ends of a connection by an **Object ID**.
_Avoid_: object (unqualified), wire object

**Resource**:
The server's **Protocol object**: a client-owned instance of an **Interface** at a negotiated version, identified by its **Client** and **Object ID**.
_Avoid_: object, server object

**Proxy**:
The client's handle for a **Protocol object** on the server, identified by its **Object ID**.
_Avoid_: handle, client object

**Display**:
The root **Protocol object** of a connection (`wl_display`) and, in the server library, the owner of the listening socket, **Client**s, **Global**s and event loop.
_Avoid_: compositor, server

**Client**:
One connection to a **Display**: a peer process with its own **Object ID** namespace, message buffers and **Resource**s. A **Client** is not a **Window**; one client may own several.
_Avoid_: app (when the connection matters), window

**Global**:
A server capability advertised in the **Registry**, named by **Interface** and maximum version, which a **Client** may **Bind**.
_Avoid_: service, extension (for the advertised thing itself)

**Registry**:
The per-**Client** object that lists the **Display**'s **Global**s and notifies when they appear or disappear.
_Avoid_: global list

**Bind**:
The request that turns a **Global** into a per-client **Protocol object** at a chosen version, creating the **Resource** and its **Proxy** behind one **Object ID**.

**Serial**:
A per-**Display** monotonic number attached to a user-visible action, such as a configure, focus change or pointer press, and echoed back by a **Client** to prove the action is current.
_Avoid_: token, id

### Surfaces, buffers and shell roles

**Surface**:
A client-owned **Protocol object** (`wl_surface`) holding double-buffered drawing state, to which a **Buffer** can be attached; the compositor decides where and whether it is shown.
_Avoid_: window (before it has a role)

**Role**:
The shell interface that gives a **Surface** its meaning — **Toplevel**, **Popup**, **Layer surface** or cursor image — with at most one role per surface at a time.
_Avoid_: type, kind

**Toplevel**:
The xdg-shell role of an ordinary application window: it carries title, app id and states, and participates in the **Configure handshake**.
_Avoid_: window (for the protocol object)

**Popup**:
The xdg-shell role of a transient surface, such as a menu, tooltip or drop-down, placed relative to a parent surface and dismissed with its grab.
_Avoid_: window

**Layer surface**:
The layer-shell role of a panel, wallpaper or notification, stacked in a named **Layer** with anchors and an **Exclusive zone**.
_Avoid_: panel (for the protocol object)

**Commit**:
The atomic request that makes a **Surface**'s pending state current, including its attached **Buffer**, **Damage** and **Frame callback**s.
_Avoid_: flush, apply

**Configure handshake**:
The exchange in which the compositor sends a **Toplevel** or **Popup** a configure with size and state array, and the client acknowledges that **Serial** with `ack_configure`.
_Avoid_: resize, sync

**Buffer**:
The pixels a **Client** offers to a **Surface**, either a **Shm buffer** or a **Dma-buf buffer**.
_Avoid_: image, texture

**Shm pool**:
A shared-memory region a **Client** creates through `wl_shm`, from which one or more **Shm buffer**s are carved.
_Avoid_: framebuffer, mapping

**Shm buffer**:
A **Buffer** whose pixels lie in a **Shm pool**; the mandatory client buffer path.
_Avoid_: memory buffer

**Dma-buf buffer**:
A **Buffer** whose pixels are described by DRM planes and a modifier and imported by the **GLES2 renderer** or sent to a display plane for **Scanout**.
_Avoid_: GPU buffer

**Release**:
The event telling a **Client** the compositor has finished with a **Buffer** for a **Presented frame**, after which the client may reuse its memory.
_Avoid_: free, recycle

**Damage**:
The set of pixels that changed in a **Surface** **Commit** or must be repainted on an **Output** for the next **Presented frame**.
_Avoid_: dirty region, invalidation

**Rectangle set**:
A geometry object representing unions, intersections and differences of rectangles, used for **Damage**, **Input region**, **Opaque region** and clipping.
_Avoid_: region (unqualified); say Damage region, Input region or Opaque region (rattoon's old screen Region was removed by D342)

**Input region**:
The part of a **Surface** that receives pointer input; a point outside it passes through to whatever is beneath.
_Avoid_: hit area

**Opaque region**:
The part of a **Surface** whose pixels the compositor may treat as fully opaque when culling what lies beneath.
_Avoid_: alpha region

**Frame callback**:
The one-shot `wl_callback` a **Client** arms on a **Surface** to be told after the **Presented frame** containing that surface has been shown.
_Avoid_: vblank callback, repaint tick

**Presentation feedback**:
The optional protocol object reporting when a **Surface**'s frame was actually presented, with timestamps and flags.
_Avoid_: frame timing

### Framework and hardware

**Framework**:
`cl-compositor-framework`, the mechanism layer that owns protocol state machines, **Backend**s, **Renderer**s, the **Scene**, **Seat** and shell state machines, leaving placement and focus policy to a **Compositor**.
_Avoid_: toolkit, engine

**Compositor**:
The **Framework**'s shared compositor object and module (`cf.compositor`): the **Display**, **Output**s, **Scene**, **Seat**, focus stack, damage accounting and frame loop a compositor program builds on. Rattoon and cl-tinywl are compositor programs whose policy classes extend it.
_Avoid_: window manager, WM, server, display server, compositor core

**Backend**:
A source and sink of a compositor's **Output**s and input events.
_Avoid_: driver, platform layer

**Headless backend**:
A **Backend** that gives the **Compositor** a memory **Output**; it needs no hardware and gives deterministic frames for tests and configuration checks, with input supplied by the **Compositor**'s injection seam.
_Avoid_: dummy backend

**Nested backend**:
A **Backend** that runs our compositor as a **Client** of a parent compositor, drawing into the parent's **Shm buffer** and taking the parent's input events.
_Avoid_: windowed backend, embedded backend

**DRM backend**:
The **Backend** that talks to a **Card** through KMS: enumerating **Connector**s, **CRTC**s and **Mode**s, allocating **Dumb buffer**s and programming **Scanout** and **Page flip**s.
_Avoid_: KMS backend, GPU backend

**VT backend**:
The **Backend** that joins a **Seat session** to a DRM screen on a virtual terminal, taking the card when the VT is active and giving it back when it leaves.
_Avoid_: console backend

**Seat session**:
The **Framework**'s handle for the local seat's availability through libseat: opening and closing devices, acknowledging VT switches and reporting enable/disable.
_Avoid_: session (unqualified; reserve that for a running **Session**)

**Seat**:
The protocol object representing a group of input devices and the focus state for them: capabilities, keymap, **Pointer focus**, **Keyboard focus** and device-specific objects.
_Avoid_: input manager

**Output**:
A screen the compositor presents to: one mode, **Scale** and transform, a **Render target**, its own **Damage** history and **Frame clock**, advertised to clients as `wl_output`.
_Avoid_: monitor, display, screen (when the object is meant)

**Output geometry**:
An **Output**'s rectangle in **Layout space** -- its configured position or automatic place -- its **Scale** and its name; one owner holds those values and every reader and setter goes through it.  A disabled **Output** keeps its workspaces and windows but draws no frames and takes no pointer.
_Avoid_: screen rect, output state

**Output display policy**:
The per-output features a configuration names for an **Output**: its VRR policy (`:disabled`, `:always`, `:fullscreen` or `:fullscreen-any`), the tearing gate that lets a client's asynchronous-presentation request turn into an asynchronous flip, and the direct-scanout gate that lets a fullscreen client's buffer bypass composition.  The policy is configuration; the framework's output holds the resulting request and gates; a focused **Window** rule's `:vrr` policy can override the output's VRR request while that window has keyboard focus, and its `:tearing` flag can request or veto tearing through `cf:window-surface-presentation-hint` without changing the output gate (D328, D329).
_Avoid_: display features (unqualified), VRR toggle

**Card**:
A DRM device node representing one GPU and its display pipeline. Card selection takes every card with a connected connector, prefers real cards over virtual ones, and can exclude a card by device path or PCI address in `vt:choose-cards`/`start` before the no-screen fallback (D275, D355).
_Avoid_: device (unqualified)

**Xwayland capabilities**:
The fixed behaviours of the `xwayland-satellite` bridge `SET-XWAYLAND` names: X11 at the outputs' physical resolution, its XSETTINGS ownership, and a RandR primary chosen from the focused X11 window's output. `:native-resolution t`, `:xsettings t` and `:primary-output nil` accept those defaults; the alternative values are refused by name because rattoon has no built-in Xwayland to provide them (D355). The session's NVIDIA wait policy is likewise `SET-SESSION :nvidia-sync-workaround t`, matching the GPU renderer's `glFinish` before each scanout flip (D355).
_Avoid_: Xwayland switches, GPU sync flag

**Connector**:
A physical or virtual output port on a **Card**, such as `HDMI-A-1`, which a **CRTC** drives with a **Mode**.
_Avoid_: port, monitor

**CRTC**:
A display controller on a **Card** that scans a framebuffer out to one or more **Connector**s at a **Mode**.
_Avoid_: pipe, head

**Mode**:
A resolution and refresh rate that a **Connector** and **CRTC** can display; the output's device size before **Scale**.
_Avoid_: resolution (when refresh or timing matters)

**DRM master**:
The privilege to program a **Card**'s mode and scanout; only one client or compositor holds it at a time.
_Avoid_: root, owner

**Scanout**:
The framebuffer a **CRTC** is currently scanning out to a display, and the act of displaying it.
_Avoid_: front buffer, primary (unless the plane)

**Page flip**:
A queued change of **Scanout** buffer that the **CRTC** applies at the next vertical blank and retires with a completion event; it is the real **Output**'s **Frame clock**.
_Avoid_: swap

**Dumb buffer**:
A CPU-mappable, driver-allocated **Scanout** buffer used when no GPU import is needed.
_Avoid_: shm buffer

**Direct scanout**:
Presenting one opaque fullscreen **Dma-buf buffer** straight to the primary plane, without the **Scene** compositing it.
_Avoid_: zero-copy bypass

**Swapchain**:
The small set of scanout buffers an **Output** cycles through, three by default, so one can be drawn while another is displayed and a third is queued.
_Avoid_: triple buffer (as the name of the set)

**Cursor plane**:
A DRM plane that displays the pointer's image independently of the primary **Scanout**.
`SET-CURSOR`'s `:hardware-cursor nil` (via `cf:set-cursor-policy`) turns it off so the **Scene** paints the pointer instead (D324).
_Avoid_: hardware cursor

**Cursor policy**:
The session's pointer picture and visibility choices set by `SET-CURSOR`: `:size` and `:theme` for the image, `:hardware-cursor` to allow or refuse a **Cursor plane**, `:hide-when-typing` and `:hide-on-touch` to hide the pointer on those inputs until pointer use, and `:hide-timeout` to hide it on the idle clock without blanking; hides compose by reason with blank and lock, and omitting a key resets it to its default (D324).
_Avoid_: cursor settings, mouse config

**Renderer**:
A drawing implementation behind the **Framework**'s render interface: it makes **Render target**s and composites buffers, rectangles, bitmaps and effects into them.
_Avoid_: backend, engine

**Render target**:
A drawable pixel surface owned by a **Renderer**, into which a frame is painted.
_Avoid_: framebuffer, surface

**Pixman renderer**:
The CPU **Renderer** over foreign memory; it is the reference implementation whose pixels define correct output.
_Avoid_: software fallback

**GLES2 renderer**:
The GPU **Renderer** using an EGL/GLES2 context; it imports **Dma-buf buffer**s and **Shm buffer**s as textures and renders to FBO or scanout targets.
_Avoid_: GPU path, hardware renderer

**Scene**:
The retained tree of **Scene node**s that a **Compositor** composes each frame; it is separate from the protocol surfaces that feed it.
_Avoid_: display list

**Scene node**:
One retained element of the **Scene** — a tree, buffer, rectangle, shadow, bitmap, image, snapshot or text — with position, visibility, opacity, scale, clip and **Effect**.
_Avoid_: widget, item

**Draw list**:
The ordered list of draw items produced for one **Output** from the **Scene** in device pixels, back to front, with the **Cursor** last.
_Avoid_: render list, display list

**Snapshot**:
A picture of a **Window** or **Frame** taken once at the resolution it will be shown, for the **Overview**, switcher or an **Animation**.
_Avoid_: thumbnail, texture

**Overlay**:
A second root of the **Scene** drawn above normal nodes and below the **Cursor**, never hit-tested, for compositor UI such as the switcher and **Overview**.
_Avoid_: popup, layer

**Stacking order**:
The front-to-back order of nodes or windows in the **Scene**, set by placement and raising, not by **Commit** order.
_Avoid_: z-order

**Presented frame**:
One draw and presentation cycle of an **Output**, bounded by its **Frame clock** and carrying the **Damage**, **Frame callback**s and **Presentation feedback** for that cycle.
_Avoid_: frame (outside rattoon), render tick

**Frame clock**:
The **Output**'s source of frame timing: the display's vertical blank on real hardware, the parent's frame callbacks when nested, or a timer or idle when headless.
_Avoid_: timer, refresh loop

**Layout space**:
The coordinate space shared by all **Output**s in their arrangement, the union of their logical rectangles.
_Avoid_: global space, world space

**Layout coordinates**:
The logical units a compositor and its clients use for window positions and sizes; one layout unit becomes **Scale** device pixels.
_Avoid_: logical pixels, points, DIPs

**Device pixels**:
The physical pixels of a **Render target** or **Scanout**; **Layout coordinates** multiplied by **Scale**.
_Avoid_: physical pixels

**Scale**:
The ratio of device pixels to **Layout coordinates** for an **Output**, whole or fractional.
_Avoid_: DPI, zoom

**Usable area**:
The rectangle of an **Output** left after **Exclusive zone**s are reserved; layouts and fullscreen windows fill it, and per-edge **Layout struts** then inset the layout area inside it (D313).
_Avoid_: work area

**Layout struts**:
The signed per-edge `:left`, `:right`, `:top` and `:bottom` logical pixels from `SET-DEFAULT-LAYOUT`'s `:struts` key, applied inside the **Exclusive zone**s: positive edges reserve more space and negative edges let the layout extend beneath a panel or past the output edge (D313).
_Avoid_: gap, margin

**Exclusive zone**:
The edge strip a **Layer surface** reserves so other content does not overlap it.
_Avoid_: strut, margin

**Layer**:
One of layer-shell's four stacking bands — background, bottom, top or overlay — that places a **Layer surface** relative to normal windows.
_Avoid_: z-index

**Grab**:
An interaction object that takes pointer and keyboard events until it ends — moving, resizing or dismissing a **Popup** — and ends exactly once.
_Avoid_: modal flag, mode

**Keyboard focus**:
The **Surface** that receives key events. It moves on a pointer press and policy actions, and focus-follows-mouse can move it after a hover delay.
_Avoid_: active window (for the focus state)

**Pointer focus**:
The **Surface** under the pointer that receives motion, button and axis events.
_Avoid_: hover target

**Pointer confinement**:
The `:confine-pointer t` window rule (default `nil`): while its window has **Keyboard focus** and the pointer is already inside its **Frame**, motion is clamped to the frame's outer rectangle instead of leaving it. A client's own pointer lock or confine region still decides motion, a compositor move/resize **Grab**, the overview and a locked session suspend the policy, and the rule resolves live (D326).
_Avoid_: pointer trap, cursor capture (for a compositor-owned confine)

**Device settings**:
The layered pointer configuration `SET-POINTER` owns: shared legacy keys, a type section (`:touchpad`, `:mouse`, `:tablet` or `:touch`) and a flat per-device override whose `:name` matches libinput's exact device name. A device's **Effective device settings** are those three layers merged in that order, applied through libinput's config calls when the device arrives and on a reload; the touch and tablet sinks use the same settings for `:enabled` and `:map-to-output` (D334).
_Avoid_: device schema, per-device config object

**Device mapping**:
Confinement of a tablet or touchscreen to an **Output** or (for a tablet) to the focused window. Driver coordinates are projected from the primary output's space into the target rectangle; tablet mapping prefers the focused window, then the focused output, then a named output, and converts the resulting layout point into the proximity surface's own coordinates (D334).
_Avoid_: tablet transform, touch transform

**Focus mode**:
The `:focus-mode` choice on `SET-POINTER` (D336): `:off` (clicks and commands only, the default), `:sloppy` (entering a window gives it the keyboard; focus given elsewhere stays until motion) or `:always` (the same plus refocusing the window under a still pointer after a layout settles). `:focus-follows-mouse` remains the compatible boolean spelling (`t` is `:sloppy`).
_Avoid_: focus policy enum, hover focus mode

**Hover scroll limit**:
The `:follows-mouse-max-scroll` value on `SET-POINTER` (D336): the maximum number of viewport widths a scrolling layout may scroll to reveal a hovered column. `nil` is no limit and `0.0` allows only fully visible columns; a hover needing more changes nothing.
_Avoid_: max scroll, scroll cap

**Hover raise**:
Raising the hovered window after `:hover-raise-delay-ms` milliseconds when `:hover-raises` is true on `SET-POINTER` (defaults NIL and 0 here; D336). Leaving cancels the timer, a dwell raises once, and focus still changes immediately. **Refocus raise** is the matching `:refocus-raises` choice for command, workspace/output, activation and system focus changes.
_Avoid_: auto-raise, focus raise (unqualified)

**Cursor warping**:
Moving the pointer as a compositor action rather than device input through `cf:warp-pointer` (D336): `SET-CURSOR :follows-focus` carries it to the centre of a window focused from the keyboard, a keyboard move or a desktop activation; `:warp-on-open` carries it to a new window that takes focus as it opens. Not pointer-driven focus, gestures, new windows for `:follows-focus`, windows opening without focus/parented/while a button is held for `:warp-on-open`, and a warp does not wake a hidden pointer or send relative motion.
_Avoid_: pointer jump, cursor teleport

**Session input policy**:
The `SET-INPUT` section (D337) owning: `:middle-click-paste` (primary-selection paste, default T; NIL removes the manager and gates the seat), `:client-window-drag` (default T; NIL refuses application move requests), `:window-drag-toggle` (`:none`, `:floating` or `:pinned`; applied on drop), `:mod-right-double-click` (`:none` or `:maximize`), `:tiled-edge-resize` (modifier-free tiled boundary drag and double-click equalise, default NIL), `:drag-edge-scroll` (edge pan while a grab/data drag is held in a scrolling layout; default disabled) and `:x11-input-allow` (true refused until an EIS/X11 backend exists).
_Avoid_: input schema, pointer flags

**Pointer warp**:
The framework seam `cf:warp-pointer` that moves the cursor node and updates pointer focus without device activity, relative motion, unhiding a hidden pointer or moving the idle clock; a grab, locked pointer or locked session keeps the pointer still, and constraints or a window rule's confinement rectangle clamp the point (D336).
_Avoid_: inject motion, cursor teleport

**Focus stack**:
Windows in most-recently-focused order, separate from **Stacking order**; when the focused window goes, the keys return to the next one in this list.
_Avoid_: tab order, history

**Keybinding**:
A key and modifier combination, matched exactly, that runs a **Command** before the focused client sees the press; a consumed press also swallows its release. The shipped plain form binds a press action, while the D339 **Binding table form** adds an optional release action, `:repeat`, `:cooldown-ms`, `:allow-when-locked` and `:allow-when-inhibited`. An armed release action stays with the binding that consumed the press until the key is released; a cooldown suppresses repeated press or release actions while still consuming the chord; and `:repeat t` re-runs the press action at the seat's repeat delay and rate while the key is held (the default NIL keeps rattoon's one-action-per-press behaviour, unlike Umbriel). D344 adds named **Submap** membership and transitions, `MouseLeft`/`Right`/`Middle`/`Back`/`Forward` and `Wheel*` (aliases for `Scroll*`) chords requiring a modifier, **Modifier-only chord** taps, and layout-aware ASCII fallback for multi-layout keymaps.
_Avoid_: shortcut, hotkey

**Binding table form**:
The plist form of `DEFINE-KEY` written after the key spec: `:action` and `:release` take one Lisp form each, `:repeat`, `:allow-when-locked`, `:allow-when-inhibited` and `:submap` (a post-action submap name or `:reset`); `:cooldown-ms` is a non-negative integer, and `:unbind` stands alone and removes the chord's press and release phases without intercepting it (D339, D344).
_Avoid_: key table, key schema

**Submap**:
A named keybinding context selected by the `submap[NAME]` chord prefix and the `SUBMAP` command or the binding table's `:submap` transition. Active submaps form a stack: entering a name pushes and `:reset` pops one level; bindings in the default context stop matching inside a submap except a default-context binding whose action is literally `(submap :reset)`, which remains available as an emergency exit; unbinding is scoped to the named submap and a reload returns to the default context (D344).
_Avoid_: mode, layer

**Modifier-only chord**:
A `DEFINE-KEY` chord naming one modifier alone (`Super`, `Alt`, `Ctrl`, `Shift`). Its action runs when that modifier is pressed and released with no other key, pointer button or scroll in between; a chord using the modifier cancels the pending tap. It cannot carry `:release` and does not repeat (D344).
_Avoid_: modifier tap action, bare modifier binding

**Unbind**:
`(define-key SPEC :unbind)`, which removes the binding for that chord at configuration load time without intercepting future keys; unbinding an inherited (built-in or runtime) binding is restored at the next reload unless the new file unbinds it again (D339).
_Avoid_: delete binding, clear key

**Swipe gesture action**:
The `:gestures` table on `SET-POINTER`'s `:touchpad` section: for three and four fingers, each direction (`:up`, `:down`, `:left`, `:right`) maps to `:workspaces`, `:overview` or `:none`. A finger count with a non-`none` direction is claimed by `cf:on-pointer-gesture` and consumed through its release; all-`none` leaves swipes to the focused application, and `:overview-spread` is refused until rattoon has a spread overview (D335).
_Avoid_: swipe binding, touchpad shortcut

**Hot corner**:
An output corner configured by `SET-HOT-CORNERS` with `:enabled`, `:delay-ms` and an `:action` (a function or quoted Lisp form). Pointer motion within eight logical pixels of the corner arms a dwell timer; leaving cancels it, the action runs once per dwell, and a locked session, **Grab**, exclusive-keyboard **Layer surface** (unless the overview is open) or a real fullscreen focused window on that output suppresses it (D335).
_Avoid_: corner trigger, screen corner shortcut

**Reserved binding**:
A **Keybinding** that still runs while the focused client holds a keyboard-shortcuts inhibitor, such as the VT console chord; `:allow-when-inhibited t` gives one configured binding the same availability.
_Avoid_: global shortcut

**Keymap**:
The XKB keymap compiled per **Seat** for the session's layout and rules and sent to clients; it answers key names, codes and modifiers.
_Avoid_: keyboard layout (when the compiled map is meant)

**Keyboard layout tracking**:
The `:track-layout` choice on `SET-KEYBOARD`: `:global` (the default, one layout for the session) or `:window` (each window remembers its own layout across focus changes; panels and popups keep the current layout, a window that has never had focus starts on the first layout, and a reload clears the remembered layouts) (D333).
_Avoid_: per-window keymap, layout cache

**Num Lock toggle**:
The `:numlock-toggle` choice on `SET-KEYBOARD` (default `nil` in rattoon, unlike Umbriel's `true`): `t` turns Num Lock on for the first keyboard. Lock keys are shared by every keyboard and survive reloads and hotplug, so the toggle only seeds the initial lock state (D333).
_Avoid_: lock policy, led switch

**Injection**:
The **Framework** seam that feeds synthetic pointer, keyboard, touch or tablet events into a **Seat** as if from a **Backend**; tests and the **Nested backend** use it.
_Avoid_: simulation, mock input

**Cursor**:
The pointer's image, supplied by the session's theme or a compositor gesture, or by a client through `wl_pointer.set_cursor`; it is drawn last or on the **Cursor plane**.
_Avoid_: mouse pointer, arrow

### Rattoon window model

**Focus change**:
A transition that makes a **Window**'s **Workspace** focus, the focused **Output**, **Keyboard focus**, **Layout** and **Decoration** agree. A requested Focus change names a **Workspace** and an optional **Window**; a reconciled one follows the **Seat**'s **Keyboard focus**.
_Avoid_: focus sync, focus refresh

**Screen settle**:
The pass that makes every **Shown frame**'s **Layout** rectangle, resolved **Decoration**, content rectangle and **Scene** nodes agree, places its clients and configures them, and hides the chrome of **Workspace**s not shown. It is the one place a change of geometry or chrome is applied to the screen.
_Avoid_: layout sync, decoration sync

**Session**:
One running rattoon instance: its **Output**s, **Workspace**s, windows, configuration and clients. There is no session state file; the configuration (or the built-in default) is the whole workspace setup.
_Avoid_: compositor (the object), server; use **Seat session** for libseat's handle

**Window**:
A mapped **Toplevel** that rattoon arranges, decorates and focuses. Rattoon code often calls a window a client, but a **Client** is the connection.
_Avoid_: client, app

**Window membership**:
A **Window**'s places in the model: its (**Workspace**, **Frame**) slots, the **Workspace** that has minimized it, and its place on the **Scratchpad**. Every location question -- which frame or workspace, or whether it is floating or minimized -- is a question about this relation.
_Avoid_: window location, membership index

**Workspace**:
A named, numbered place on one **Output** that arranges its **Window**s in a frame tree under one **Layout**; an output owns an ordered set of these and shows one at a time. A workspace's number is a stable positive integer while it lives and its name defaults to that number as a string; selectors take the object, its name, its number or `:next`/`:previous` (D342).
_Avoid_: region, group (for the object), workspace object, desktop, tag

**Desktop workspace**:
A `:desktop` **Workspace**, exclusive like virtual desktops: a **Window** belongs to exactly one workspace, and assigning it elsewhere removes its other memberships.
_Avoid_: region, group

**Group**:
A `:group` **Workspace**, tag-like: a **Window** may belong to several group workspaces on one **Output** and be arranged differently in each; assigning it to a group removes any desktop membership first. A client is never in a desktop and a group at once, and every workspace holding it belongs to one output (D342).
_Avoid_: workspace (for the object), grouping model

**Workspace type**:
`:desktop` or `:group`; a `:desktop` workspace is exclusive, a `:group` workspace is a tag set. The invariant is that a **Window** is either in exactly one desktop or in one or more groups and no desktop, and all its workspaces are on one output (D342).
_Avoid_: grouping model, workspace mode

**Workspace persistence**:
Whether an empty **Workspace** is kept: a declared workspace persists unless `:persistent nil`, while the built-in default and undeclared workspaces are dynamic, pruned when empty except the selected workspace, the last workspace and the ahead workspace (D340, D342).
_Avoid_: group lifecycle, minimum, fixed/dynamic region

**Declared workspace**:
A `DEFINE-WORKSPACE` declaration that sets a workspace's name, optional number, output, type, layout, tabs and persistence. Declarations replace an output's built-in empty dynamic workspace and are remembered so hotplugged or returning outputs and reloads rebuild the declared workspaces; `:persistent nil` makes a declared workspace dynamic (D342).
_Avoid_: named workspace, home output, positional rule

**Workspace behaviour**:
The four session-wide `SET-WORKSPACES` choices: `:back-and-forth` (selecting the shown workspace returns to the previous one), `:empty-above` (an output holding a dynamic workspace keeps an empty leading workspace), `:skip-empty` (next/previous skips empty workspaces) and `:cross-output-switch` (`:focus` shows the other **Output**, `:pull` brings the workspace onto the current output). The per-output keys `:cyclic-workspaces` and `:workspace-axis` live on `CONFIGURE-OUTPUT`; the workspace set comes from declarations or the built-in dynamic default (D315, D342).
_Avoid_: workspace policy, workspace mode, min-workspaces

**Frame**:
The unit a **Workspace** arranges: a stack of zero or more **Window**s with one shown, either a leaf of the frame tree or a **Floating frame** outside it. One window is an ordinary window, several are a **Tab group**, zero is an **Empty slot**.
_Avoid_: pane, tile

**Frame tree**:
The binary tree of **Frame**s and **Frame split**s that a **Workspace** arranges; a **Layout** computes one rectangle per frame leaf.
_Avoid_: tiling tree

**Frame split**:
A node dividing space in a **Frame tree** between two children by direction and ratio; layouts that follow the tree, such as dwindle, read it.
_Avoid_: divider (the node; a **Layout boundary** is a draggable line)

**Tab group**:
A **Frame** holding two or more **Window**s with one shown; the shown window is the selected tab and the bar shows one tab per window.
_Avoid_: tab stack

**Empty slot**:
A **Frame** with no **Window** that still occupies layout space, can be focused or split, and receives the next window launched into it.
_Avoid_: empty workspace

**Floating frame**:
A **Frame** that keeps its own rectangle outside the tiled frame tree or under a floating **Layout**; the **Window** shown in it is a floating window.
_Avoid_: floating window (for the frame)

**Shown frame**:
A **Frame** of the **Workspace** an **Output** is showing, with its **Layout** rectangle and whether another maximized **Frame** in the same **Workspace** hides it.
_Avoid_: visible frame, on-screen window

**Single-display rule**:
The invariant that all **Workspace**s containing a **Window** belong to one **Output**, and an output shows one workspace, so no window is displayed on two outputs at once; a cross-output `:group` assignment or workspace move that would split a client's memberships is refused (D145, D342).
_Avoid_: single-window rule

**Layout**:
A policy object that answers where a **Workspace**'s **Frame**s go, where new frames are inserted, which windows are shown and which **Layout boundary** lines can be dragged. A workspace has one layout (D342).
_Avoid_: tiler, tiling manager, window manager

**Output default layout**:
The layout spec `CONFIGURE-OUTPUT :default-layout` names for the workspaces on one output, ahead of the session-wide `SET-DEFAULT-LAYOUT`; a **Declared workspace**'s `:layout` or `SET-WORKSPACE-LAYOUT` still wins, so precedence is workspace > output > session and a reload that omits the key returns the output to the session default (D343).
_Avoid_: per-output mode, output layout mode

**Layout boundary**:
A line inside a **Workspace**'s arrangement that a pointer drag can move to change a frame's share; a **Layout** reports only the lines it will honour.
_Avoid_: divider (when the draggable line is meant)

**Master position**:
The `:master` **Layout** option `:position` placing the master column `:left` (the default), `:right` or `:center`, where `:center` splits the stack into two equal side columns with the extra frame on the right; `:new-on-top` and `:new-becomes-master` decide where a new frame joins the stack or master column.
_Avoid_: master side, master alignment

**Strip centring**:
The `:scrolling` **Layout** options `:center-underfull-strip` (centre a strip that fits), `:center-focused` (`:never`, `:always` or `:on-overflow`) and `:center-on-overview-select` (centre a column picked in the overview whatever `:center-focused` says) that decide where the strip sits relative to its focused column.
_Avoid_: scroll alignment, niri centring

**Strip pan**:
A scrolling layout's manual strip offset moved by `(scroll-layout :direction :left)` or `:right` in steps of its `:scroll-step` (1 to 1000 logical pixels, 60 by default), clamped to the strip's edges and cleared when focus moves to another column (D313).
_Avoid_: scroll left, nudge strip

**Maximize to edges**:
A **Frame** maximized to the output's **Usable area** without struts, layout margin, border, rounding or shadow while keeping an enabled title bar; `:client-maximize :edges` makes a client's own maximize request use it (D313).
_Avoid_: fullscreen, borderless maximize

**Window rule**:
A first-match rule whose selectors match app id or title (exact, array or `(:regex ...)`), an xdg tag or content type, a parented dialog, startup time, destination output/workspace/layout, or live window state — including pinned and cast-target state — and that assigns a new **Window** to a **Workspace**, **Layout**, **Floating frame**, fractional or pixel size, anchor position, scrolling column/display, pin state or fullscreen/maximize/focus state on an **Output**, or supplies live appearance keys (`:opacity`, `:blur`, `:blur-popups`, `:blur-client-requests`, `:blur-ignore-alpha`, `:blur-optimized`, `:dim-behind`, `:window-effect`, `:backdrop-effect`, `:border-effect`, `:border-effect-unfocused`, `:block-capture`, and the `:decoration` plist) or the live behaviour keys `:allow-shortcuts-inhibit`, `:confine-pointer`, `:focus-on-activate`, `:tearing`, `:vrr`, `:windowed-fullscreen`, `:touchpad-scroll-factor` and `:background-render` (D325, D326, D327, D328, D329, D330, D331, D332, D338); `:reapply` re-applies its placement keys to existing windows (D319, D320, D321, D323, D325, D326, D327, D328, D329, D330, D331, D332, D338).  `:hdr` is refused by name until its subsystem exists.
_Avoid_: placement rule, rule (unqualified)

**Windowed fullscreen**:
The `:windowed-fullscreen t` **Window rule**: a client's fullscreen request tells the client it is fullscreen at its ordinary size so it draws fullscreen content inside its normal slot, size, border and place in the layout, leaving panels and neighbours visible; a placement `:fullscreen t`, an already real-fullscreen window and leaving/re-requesting fullscreen follow real fullscreen, and a reload changes only future requests (D330).
_Avoid_: fake fullscreen, maximize

**Touchpad scroll factor**:
The `:touchpad-scroll-factor` **Window rule** (0.1 to 10.0), a live multiplier on `wl_pointer` axis amounts delivered from a touchpad to the matching window and its popups; mouse wheels and continuous sources are unaffected (D331).
_Avoid_: scroll speed, wheel factor

**Suspended window**:
An xdg_toplevel that the compositor has hidden on another workspace or tab, in a scratchpad, scrolled out of view or covered by an opaque window: the xdg-shell v6 `suspended` state is configured so the client may stop drawing.  A `:background-render t` **Window rule** keeps the window unsuspended and keeps its frame callbacks and buffer releases flowing; a locked or blanked session and a powered-off output leave windows unsuspended (D332).
_Avoid_: minimised (that is a **Workspace** list), hidden tab

**Layer rule**:
A first-match rule whose selectors match a **Layer surface**'s namespace (exact, array or `(:regex ...)`), requested layer, output and startup time, and that overrides its **Layer**, whether its **Exclusive zone** counts, whether it smart-hides for fullscreen on an **Output**, dims below it (`:dim-behind`), blurs it and its popups (`:blur`, `:blur-popups`, `:blur-ignore-alpha`, `:blur-optimized`), or leaves it and its descendants out of captures (`:block-capture`) (D322).
_Avoid_: rule (unqualified)

**Decoration**:
The chrome rattoon draws for a **Frame** — border, background, bar or tab strip, shadow and blur — configured per session and overridable by a **Window rule**; the **Drag opacity** fades the frame's window and chrome while a move grab carries it.
_Avoid_: chrome, frame (for the drawn border)

**Outer border**:
The optional second ring outside a **Frame**'s inner border, configured by `:outer-border-width` and `:outer-border-colour`; both rings are part of the client's inset, and a **Window rule** can override them.
_Avoid_: second border, frame outline

**Corner shape**:
How a rounded corner meets the straight edges: `:circular` (the default, plain arcs) or `:smooth` (a curvature-continuous superellipse easing out of the edges and blending to a circle at full radius). It applies to the frame's background, border rings, shadow, blur mask and client clip, and a **Window rule** can override it.
_Avoid_: squircle config, corner style

**Opaque fullscreen**:
The `:opaque-fullscreen` session policy from `SET-DECORATION` for a fullscreen **Frame**: when true the frame paints the **Shared palette**'s `:backdrop` colour (or the compositor's screen background when unset) as an opaque backdrop behind the client, ignores window rule opacity and keeps fullscreen blur off; when false (the default) a translucent fullscreen window shows the desktop behind it and a configured blur softens that desktop.
_Avoid_: fullscreen opacity, solid fullscreen

**Drag opacity**:
The `:drag-opacity` factor between 0 and 1 that multiplies a **Window**'s resting opacity, rule opacity included, while a move grab drags it; one leaves it at full opacity.
_Avoid_: move opacity, drag alpha

**Blur policy**:
The session-wide blur settings `SET-BLUR` owns — the `:enabled` master switch, the `:radius` a **Frame** draws its backdrop blur with when its **Decoration** does not name `:blur` (the decoration's own value overrides the radius, zero included), the `:client-requests` switch that gates **Background effect** regions, the `:optimized` request for the renderer's shared cached path, and the `:passes`, `:noise`, `:brightness`, `:contrast` and `:saturation` renderer controls (D299, D317). A **Window rule** can override the radius and the client-request and optimized answers for its window and popups, turn popup blur on over each popup's whole rectangle (D320), and set a `:blur-ignore-alpha` threshold that skips blur where client content is more transparent than the threshold (D321).
_Avoid_: blur config, blur table

**Background effect**:
A client's `ext_background_effect_v1` request naming a surface-local region whose backdrop should be blurred; the server double-buffers the region with the surface's commit, and the compositor applies the session blur radius and renderer controls only while the policy and the window rule's `:blur-client-requests` answer allow client requests (D317, D320).
_Avoid_: client blur config, blur protocol (unqualified)

**Pinned window**:
A **Window** whose **Frame** has its `:pinned` flag set by a **Window rule**'s `:pinned t` placement key: the rule opens it floating and the settle pass re-stacks its client, popups and chrome above every normal frame, so raising another window cannot bury it (D321).
_Avoid_: always-on-top, sticky window

**Cast target**:
A **Window** currently captured by a window share or window screenshot; `:is-cast-target` reads the live mark set through `SET-WINDOW-CAST-TARGET` (D321). Whole-output and region screencopy do not mark a window, and rattoon has no window-capture protocol producer yet.
_Avoid_: shared window, capture target

**Blur alpha threshold**:
A **Window rule**'s `:blur-ignore-alpha` value from 0 to 1; a pixel whose client content alpha is below it skips the backdrop blur. Zero (the default) disables the mask, and both renderers sample the client buffer alpha through a blur mask (D321).
_Avoid_: blur alpha, transparency cutoff

**Dim behind**:
A **Window rule**'s `:dim-behind` opacity from 0 to 1 that draws a full-output black rectangle beneath the window's frame block, darkening everything below that window on its output while the window, its popups and anything above stay undimmed; several dimming windows stack, it takes no pointer input, it is suppressed in the overview, and it is not one of the window's visual nodes so opacity and motion transitions do not fade or move it (D320).
_Avoid_: dim window, backdrop dim

**Window rule effect**:
A named effect from the `DEFINE-EFFECT` registry (the shipped presets are `:pixelate`, `:wave`, `:ripple` and `:swirl`) chosen by a **Window rule**'s `:window-effect` (warps the window's client content as a resting effect that yields to a transition), `:backdrop-effect` (warps the pixels behind the window's rounded background and its popups instead of blurring them), `:border-effect` (warps the focused window's visible border rings offscreen before compositing them back) or `:border-effect-unfocused t` (keeps the border effect on an unfocused window); `:off` or `nil` selects none, the name is validated when the rule is added, and a shader-only effect draws on GLES2 and leaves the reference pixman renderer unchanged (D338).
_Avoid_: shader rule, effect preset config

**Title bar mode**:
The `:bar` setting that decides when a **Frame** draws a title bar: `:auto` (`:on`) follows the client's decoration preference and draws when none is known, `:negotiated` draws only after server-side decoration negotiation, `:always` (`:forced`) draws regardless of the client, and `:never` (`:off`) hides it.
_Avoid_: bar policy, title mode

**Title-bar buttons**:
The window controls a single-client horizontal **Frame** draws on its bar, configured by `:button-position`, `:buttons` (from the title outward; `:minimize`, `:maximize`, `:close`, default NIL so an omitted setting keeps a buttonless bar), `:button-size`, `:button-gap`, `:button-padding`, `:button-corner-radius`, `:button-glyph`, `:button-glyph-size`, `:button-glyph-stroke` and `:button-background`; a press is consumed, the action runs on release over the same button, narrow bars shrink padding then gap and drop innermost buttons, and a tab group or side bar draws none (D316). The **Shared palette**'s `:title-bar-close`/`-maximize`/`-minimize` fills and their `-glyph`/`-glyph-hover` symbol colours feed the button colours.
_Avoid_: window controls config, caption buttons

**Tab bar**:
The bar a **Frame** draws for a multi-client stack, with one slot per tab; rattoon draws it with the same bar that shows a single window's title. `:title-format` composes each tab's label from `{title}`, `{app_id}` and `{index}`, `:visible` gates every bar, `:hide-when-single` hides a frame's bar while it holds fewer than two clients, `:bar-position` puts it on the top, bottom, left or right edge (side bars stack their slots vertically), `:max-tabs` caps a scrolling strip, `:overflow` chooses `:shrink` or `:scroll` with cycle buttons, `:tab-bar-padding` spaces a label from either end of its slot, `:tab-bar-corner-radius` rounds a detached slot (`-1` follows the frame's radius), `:attach` chooses `:framed`, `:joined` or `:none` with `:gap` between a separated bar and its window, and the `:tab-bar-*` colour keys paint the slots, labels and gap by state.
_Avoid_: tab strip config, tab style

**Tab bar attach**:
How a **Tab bar** meets its window: `:framed` (the default) draws it inside the frame border with the window, `:joined` puts it against the border's outer edge and `:none` separates it from the window by `:gap` (where -1 follows the workspace layout's gap).
_Avoid_: tab bar mode, detached bar

**Tab behaviour**:
The five session-wide `SET-TABS` choices: `:default-display` (`:normal` starts a new frame for an arriving tiled window, `:tabbed` joins the active frame as a tab), `:new-tab-position` (`:end` or `:after-active`), `:wrap-focus` (tab cycling and cycle buttons wrap at the ends when true), `:scroll-switches-tabs` (the wheel over a bar steps through its tabs) and `:middle-click-closes` (a middle click on a tab slot asks its client to close) (D314); a **Declared workspace**'s `:tabs` plist overrides any of the five for that workspace alone (D315, D342).
_Avoid_: tab config, tabs policy

**Shadow**:
The soft falloff a **Decoration** draws beneath a **Frame** with a shown client, following the frame's rectangle and corner radius; `:shadow-enabled` gates it, `:shadow-blur` (or `:shadow-softness`) sets the falloff, and `:shadow-colour`, `:shadow-x` and `:shadow-y` place it.
_Avoid_: drop shadow config, frame glow

**Shared palette**:
The session's colour vocabulary set by `SET-COLORS` — top-level background, text, accent, warning, error, insert-hint, backdrop and shadow colours, border focused/unfocused/outer, overview sheet/tile/frame/badge, title-bar backgrounds, texts and button/glyph/hover colours, and the tab-bar table. Border, shadow, title-bar and tab-bar entries are the defaults a **Decoration** starts from (a `SET-DECORATION` key and a **Window rule** override them), the overview reads its colours from it, and `:backdrop` paints behind an opaque fullscreen window.
_Avoid_: colour scheme, theme, colour table (for the whole session)

**Overview**:
The modal view that tiles every **Workspace** of every **Output**, draws each arrangement scaled with **Snapshot**s, and lets a user select, drag or close windows; while up it owns keyboard and pointer except for configured bindings. Its colours come from the **Shared palette**, and `SET-OVERVIEW` controls its preview zoom cap, titles and close boxes (D354).
_Avoid_: expose, activities

**Window switcher**:
The framework's modal overlay over the focus stack, one row per window with a snapshot and title; `SET-SWITCHER` controls its MRU order, captions, output scope and active-workspace filter (D354).
_Avoid_: Alt+Tab UI, task list

**Scratchpad**:
A named set of **Window**s kept off every arrangement and shown together as **Floating frame**s on the selected **Workspace** of one **Output**. The implicit `default` pad always exists; `DEFINE-SCRATCHPAD` declares named pads with `:spawn-when-empty`, `:hide-when-empty`, `:proportional-size`, `:modal` and `:sticky`, and each member remembers its source output, workspace and floating state for restoring (D345).
_Avoid_: hidden window, special window

**Animation**:
A time-based change of a visual property for a named event, configured in an **Event table** and driven by a **Curve**; zero duration makes it instant.
_Avoid_: tween, transition (for the configured mechanism)

**Event table**:
The per-event block of animation settings — for example `:windows-in`, `:workspaces` or `:overview` — holding enabled, duration, curve and the event's own extras.
_Avoid_: animation config

**Curve**:
A function from progress 0..1 to eased progress 0..1, named, cubic-Bézier, spring or user-defined, chosen per **Event table**.
_Avoid_: easing (as a separate concept)

**Effect**:
A named shader and CPU picture transform, such as `:pixelate`, `:wave`, `:ripple` or `:swirl`, applied to picture leaves during an **Animation**; both renderers implement the same preset.
_Avoid_: shader (for the registered preset)

**Drag physics**:
The elastic-sheet model that deforms a floating window's content and frame while it is dragged, with stiffness, damping, coupling and settle parameters.
_Avoid_: spring (for drag deformation)

### Configuration and control

**Configuration file**:
The Lisp file (`init.lisp`) a rattoon **Session** evaluates on load and reload; each form runs against the running image, so **Setter**s take effect immediately.
_Avoid_: config data, settings file

**Setter**:
A function that changes a part of the running **Session** as it runs, with no separate configuration object or apply step.
_Avoid_: option, config key

**Reload**:
The reset-and-evaluate cycle that removes what the previous **Configuration file** installed, evaluates the file again, and keeps earlier changes if a form signals; definitions are not rolled back.
_Avoid_: restart, rollback

**Hook**:
A named list of functions run at a defined compositor event — startup, config reload, window mapped or closed, workspace switched, focus changed — managed by `add-hook` and `remove-hook`.
_Avoid_: callback, event listener

**Advice**:
A before, after or around wrapper added to an existing named function without changing its definition or dispatching methods.
_Avoid_: hook, override

**Plugin**:
A Lisp file loaded from the plugin directory into its own package, using the same configuration surface and removable at runtime.
_Avoid_: extension package

**Command**:
An ordinary Lisp function that a **Keybinding**, a **Hook**, a REPL or the **Eval channel** can call; there is no command registry.
_Avoid_: action, operation

**Control surface**:
The exported **Setter**s, queries and **Command**s through which a configuration, a REPL or a script drives a running **Session**; the **Eval channel** is its socket entry point.
_Avoid_: API, IPC layer

**Eval channel**:
An opt-in authenticated local socket that evaluates Lisp forms in the running image for tools and scripts.
_Avoid_: control socket
