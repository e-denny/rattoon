;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; cf.backend.libinput: devices into events, events into the seat
;;;; (docs/framework.md §2).
;;;;
;;;; libinput is the part of the stack that knows what a trackpad is.  It owns
;;;; the heuristics -- acceleration, tap-to-click, disable-while-typing, the
;;;; button that means "middle" on a two-button touchpad -- and it hands back one
;;;; flat stream of events: a key with its evdev code, a motion delta, a button, a
;;;; scroll value.  Everything above it works in output coordinates, keysym names
;;;; and Wayland serials, so this module translates between the two and keeps the
;;;; two pieces of state that translation needs: where the pointer is, and which
;;;; devices are open.
;;;;
;;;; Three facts shape the design.
;;;;
;;;;   1. libinput does not open devices itself; it calls back.  open_restricted
;;;;      returns a descriptor (or a negative errno), close_restricted gives it
;;;;      back.  That is the hook a seat (cf.session) plugs into, and it is also
;;;;      why this module works without one: with the `input' group, opening the
;;;;      path directly is the same call to open(2), and libinput cannot tell.
;;;;
;;;;   2. The context holds the descriptor; the devices are behind it.
;;;;      libinput_get_fd() is pollable, and libinput_dispatch() moves events from
;;;;      the devices into the queue.  Only then does libinput_get_event() return
;;;;      anything, and every event returned has to be destroyed.
;;;;
;;;;   3. Deltas are not positions.  A mouse reports how far it moved; the seat
;;;;      wants where the pointer is, in output pixels.  The accumulation and the
;;;;      clamp to the output are therefore ours, and they carry the unit tests
;;;;      (tests/unit/libinput.lisp) because they are arithmetic, not a device.
;;;;
;;;; The legacy LIBINPUT_EVENT_POINTER_AXIS is deliberately left undecoded.  Since
;;;; libinput 1.19 every scroll is also delivered as one of SCROLL_WHEEL /
;;;; SCROLL_FINGER / SCROLL_CONTINUOUS, and the legacy event is documented as sent
;;;; *in addition* to them, so reading both would scroll twice as fast as the
;;;; finger moved.

(in-package #:cl-user)

(in-package #:cf.backend.libinput)

;;; ---------------------------------------------------------------------------
;;; The libraries
;;; ---------------------------------------------------------------------------
;;
;; libinput is loaded here and nowhere else.  libudev is loaded on first use
;; rather than at load time: a path context (libinput_path_create_context) does
;; not need udev at all, so a machine without it can still run a compositor
;; against a named device -- which is what a test harness's virtual keyboard
;; does.

(cffi:define-foreign-library libinput
  (:unix (:or "libinput.so.10" "libinput.so")))

(cffi:define-foreign-library libudev
  (:unix (:or "libudev.so.1" "libudev.so")))

(cffi:use-foreign-library libinput)

;;; ---------------------------------------------------------------------------
;;; Structs and constants
;;; ---------------------------------------------------------------------------
;;
;; libinput_interface is two function pointers, declared here to match libinput.h
;; exactly: a struct of the wrong shape is a callback into whatever follows it in
;; memory.

(cffi:defcstruct libinput-interface
  (open-restricted :pointer)
  (close-restricted :pointer))

;; The event-type numbers are libinput's ABI: stable, documented in
;; libinput.h, and never renumbered.  Only the ones this module reads are listed.
(defconstant +event-none+ 0)
(defconstant +event-device-added+ 1)
(defconstant +event-device-removed+ 2)
(defconstant +event-keyboard-key+ 300)
(defconstant +event-pointer-motion+ 400)
(defconstant +event-pointer-motion-absolute+ 401)
(defconstant +event-pointer-button+ 402)
(defconstant +event-pointer-axis+ 403)
(defconstant +event-pointer-scroll-wheel+ 404)
(defconstant +event-pointer-scroll-finger+ 405)
(defconstant +event-pointer-scroll-continuous+ 406)
;; Touch events.  DOWN starts a point, UP ends it, CANCEL cancels the device's
;; stream and FRAME terminates one sample's group of points; MOTION moves a
;; point without changing which surface it grabbed.
(defconstant +event-touch-down+ 500)
(defconstant +event-touch-up+ 501)
(defconstant +event-touch-motion+ 502)
(defconstant +event-touch-cancel+ 503)
(defconstant +event-touch-frame+ 504)
;; Touchpad gestures.  Swipe and pinch start at 800, hold follows at 806; libinput
;; emits a gesture as begin, zero or more updates and an end.
(defconstant +event-gesture-swipe-begin+ 800)
(defconstant +event-gesture-swipe-update+ 801)
(defconstant +event-gesture-swipe-end+ 802)
(defconstant +event-gesture-pinch-begin+ 803)
(defconstant +event-gesture-pinch-update+ 804)
(defconstant +event-gesture-pinch-end+ 805)
(defconstant +event-gesture-hold-begin+ 806)
(defconstant +event-gesture-hold-end+ 807)

;; Tablet tool events.  AXIS and TIP also carry changed axes; PROXIMITY carries
;; the initial state of every axis; BUTTON is a tool button, not a pad button.
(defconstant +event-tablet-tool-axis+ 600)
(defconstant +event-tablet-tool-proximity+ 601)
(defconstant +event-tablet-tool-tip+ 602)
(defconstant +event-tablet-tool-button+ 603)
;; Tablet pad events.  A pad is an auxiliary device with buttons, rings, strips
;; and (since libinput 1.26) dials; PAD_KEY has no tablet-v2 equivalent.
(defconstant +event-tablet-pad-button+ 700)
(defconstant +event-tablet-pad-ring+ 701)
(defconstant +event-tablet-pad-strip+ 702)
(defconstant +event-tablet-pad-key+ 703)
(defconstant +event-tablet-pad-dial+ 704)

(defconstant +cap-keyboard+ 0)
(defconstant +cap-pointer+ 1)
(defconstant +cap-touch+ 2)
(defconstant +cap-tablet-tool+ 3)
(defconstant +cap-tablet-pad+ 4)
;; A touchpad is the device libinput calls a *gesture* device: pointer plus
;; gestures.  A mouse does not have it, which is the test the natural-scrolling
;; default in CONFIGURE-DEVICE turns on -- natural scrolling means "the content
;; moves with the fingers", and a wheel has no fingers.  libinput's enum, not a
;; bit field: gesture sits at 5, after TABLET_TOOL (3) and TABLET_PAD (4).
(defconstant +cap-gesture+ 5)

(defconstant +key-released+ 0)
(defconstant +key-pressed+ 1)
(defconstant +button-released+ 0)
(defconstant +button-pressed+ 1)

(defconstant +axis-vertical+ 0)
(defconstant +axis-horizontal+ 1)

(defconstant +tap-disabled+ 0)
(defconstant +tap-enabled+ 1)

;; The acceleration profiles are a bit field: a device reports which ones it offers and the
;; setter takes the same bit.  NONE is libinput's placeholder for a device with nothing to
;; configure, which is why "does it offer this profile" is asked and not "is it
;; configurable at all".
(defconstant +accel-profile-flat+ 1)
(defconstant +accel-profile-adaptive+ 2)
(defconstant +accel-profile-custom+ 4)

;; The rest of libinput's configuration enums.  They are plain numbers in the
;; library's ABI and the setters take them directly; naming them here keeps the
;; mapping from rattoon keywords to libinput values in one place instead of
;; hidden in a call site (D334).
(defconstant +drag-disabled+ 0)
(defconstant +drag-enabled+ 1)
(defconstant +drag-lock-off+ 0)
(defconstant +drag-lock-timeout+ 1)
(defconstant +drag-lock-sticky+ 2)
(defconstant +tap-map-lrm+ 0)
(defconstant +tap-map-lmr+ 1)
(defconstant +click-method-none+ 0)
(defconstant +click-method-button-areas+ 1)
(defconstant +click-method-clickfinger+ 2)
(defconstant +clickfinger-map-lrm+ 0)
(defconstant +clickfinger-map-lmr+ 1)
(defconstant +scroll-method-none+ 0)
(defconstant +scroll-method-two-finger+ 1)
(defconstant +scroll-method-edge+ 2)
(defconstant +scroll-method-on-button-down+ 4)
(defconstant +scroll-button-lock-off+ 0)
(defconstant +scroll-button-lock-on+ 1)
(defconstant +send-events-enabled+ 0)
(defconstant +send-events-disabled+ 1)
(defconstant +send-events-disabled-on-external-mouse+ 2)
(defconstant +accel-type-fallback+ 0)
(defconstant +accel-type-motion+ 1)
(defconstant +accel-type-scroll+ 2)
(defconstant +mouse-left-button+ #x110)
(defconstant +mouse-right-button+ #x111)
(defconstant +mouse-middle-button+ #x112)
(defconstant +mouse-back-button+ #x113)
(defconstant +mouse-forward-button+ #x114)

;;; ---------------------------------------------------------------------------
;;; The calls
;;; ---------------------------------------------------------------------------

;; contexts
(cffi:defcfun ("libinput_udev_create_context" %udev-create-context) :pointer
  (interface :pointer) (userdata :pointer) (udev :pointer))

(cffi:defcfun ("libinput_udev_assign_seat" %udev-assign-seat) :int
  (context :pointer) (seat-id :string))

(cffi:defcfun ("libinput_path_create_context" %path-create-context) :pointer
  (interface :pointer) (userdata :pointer))

(cffi:defcfun ("libinput_path_add_device" %path-add-device) :pointer
  (context :pointer) (path :string))

(cffi:defcfun ("libinput_get_fd" %get-fd) :int
  (context :pointer))

(cffi:defcfun ("libinput_dispatch" %dispatch) :int
  (context :pointer))

(cffi:defcfun ("libinput_get_event" %get-event) :pointer
  (context :pointer))

(cffi:defcfun ("libinput_event_get_type" %event-get-type) :int
  (event :pointer))

(cffi:defcfun ("libinput_event_destroy" %event-destroy) :void
  (event :pointer))

;; libinput 1.x frees a context by dropping the last reference; there is no
;; libinput_destroy any more, and calling one would be a link error rather than a
;; silent behavioural difference.
(cffi:defcfun ("libinput_unref" %unref) :pointer
  (context :pointer))

(cffi:defcfun ("libinput_suspend" %suspend) :void
  (context :pointer))

(cffi:defcfun ("libinput_resume" %resume) :int
  (context :pointer))

;; devices
(cffi:defcfun ("libinput_event_get_device" %event-get-device) :pointer
  (event :pointer))

(cffi:defcfun ("libinput_device_get_name" %device-get-name) :pointer
  (device :pointer))

(cffi:defcfun ("libinput_device_get_sysname" %device-get-sysname) :pointer
  (device :pointer))

(cffi:defcfun ("libinput_device_get_id_vendor" %device-get-id-vendor) :uint
  (device :pointer))

(cffi:defcfun ("libinput_device_get_id_product" %device-get-id-product) :uint
  (device :pointer))

(cffi:defcfun ("libinput_device_has_capability" %device-has-capability) :int
  (device :pointer) (capability :int))

(cffi:defcfun ("libinput_device_config_tap_get_finger_count"
               %device-tap-get-finger-count) :int
  (device :pointer))

(cffi:defcfun ("libinput_device_config_tap_set_enabled" %device-tap-set-enabled) :int
  (device :pointer) (state :int))

(cffi:defcfun ("libinput_device_config_scroll_has_natural_scroll"
               %device-has-natural-scroll) :int
  (device :pointer))

(cffi:defcfun ("libinput_device_config_scroll_set_natural_scroll_enabled"
               %device-set-natural-scroll) :int
  (device :pointer) (enabled :int))

(cffi:defcfun ("libinput_device_config_accel_is_available"
               %device-accel-is-available) :int
  (device :pointer))

(cffi:defcfun ("libinput_device_config_accel_get_profiles"
               %device-accel-get-profiles) :uint
  (device :pointer))

(cffi:defcfun ("libinput_device_config_accel_set_speed" %device-accel-set-speed) :int
  (device :pointer) (speed :double))

(cffi:defcfun ("libinput_device_config_accel_set_profile" %device-accel-set-profile) :int
  (device :pointer) (profile :int))

(cffi:defcfun ("libinput_config_accel_create" %accel-create) :pointer
  (profile :int))

(cffi:defcfun ("libinput_config_accel_destroy" %accel-destroy) :void
  (config :pointer))

(cffi:defcfun ("libinput_config_accel_set_points" %accel-set-points) :int
  (config :pointer) (accel-type :int) (step :double)
  (npoints :size) (points :pointer))

(cffi:defcfun ("libinput_device_config_accel_apply" %device-accel-apply) :int
  (device :pointer) (config :pointer))

(cffi:defcfun ("libinput_device_config_tap_set_drag_enabled"
               %device-tap-set-drag-enabled) :int
  (device :pointer) (state :int))

(cffi:defcfun ("libinput_device_config_tap_set_drag_lock_enabled"
               %device-tap-set-drag-lock-enabled) :int
  (device :pointer) (state :int))

(cffi:defcfun ("libinput_device_config_tap_set_button_map"
               %device-tap-set-button-map) :int
  (device :pointer) (map :int))

(cffi:defcfun ("libinput_device_config_click_get_methods"
               %device-click-get-methods) :uint
  (device :pointer))

(cffi:defcfun ("libinput_device_config_click_set_method"
               %device-click-set-method) :int
  (device :pointer) (method :int))

(cffi:defcfun ("libinput_device_config_click_set_clickfinger_button_map"
               %device-click-set-clickfinger-map) :int
  (device :pointer) (map :int))

(cffi:defcfun ("libinput_device_config_scroll_get_methods"
               %device-scroll-get-methods) :uint
  (device :pointer))

(cffi:defcfun ("libinput_device_config_scroll_set_method"
               %device-scroll-set-method) :int
  (device :pointer) (method :int))

(cffi:defcfun ("libinput_device_config_scroll_set_button"
               %device-scroll-set-button) :int
  (device :pointer) (button :uint32))

(cffi:defcfun ("libinput_device_config_scroll_set_button_lock"
               %device-scroll-set-button-lock) :int
  (device :pointer) (state :int))

(cffi:defcfun ("libinput_device_config_left_handed_is_available"
               %device-left-handed-is-available) :int
  (device :pointer))

(cffi:defcfun ("libinput_device_config_left_handed_set"
               %device-left-handed-set) :int
  (device :pointer) (left-handed :int))

(cffi:defcfun ("libinput_device_config_dwt_is_available"
               %device-dwt-is-available) :int
  (device :pointer))

(cffi:defcfun ("libinput_device_config_dwt_set_enabled"
               %device-dwt-set-enabled) :int
  (device :pointer) (enabled :int))

(cffi:defcfun ("libinput_device_config_send_events_set_mode"
               %device-send-events-set-mode) :int
  (device :pointer) (mode :uint32))

(cffi:defcfun ("libinput_device_config_calibration_has_matrix"
               %device-calibration-has-matrix) :int
  (device :pointer))

(cffi:defcfun ("libinput_device_config_calibration_set_matrix"
               %device-calibration-set-matrix) :int
  (device :pointer) (matrix :pointer))

;; A device pointer from an event is only valid until the event is destroyed, so a device
;; whose settings may be written again later is kept by taking a reference of our own.
(cffi:defcfun ("libinput_device_ref" %device-ref) :pointer
  (device :pointer))

(cffi:defcfun ("libinput_device_unref" %device-unref) :pointer
  (device :pointer))

;; keyboard events
(cffi:defcfun ("libinput_event_keyboard_get_key" %keyboard-get-key) :uint
  (event :pointer))

(cffi:defcfun ("libinput_event_keyboard_get_key_state" %keyboard-get-key-state) :int
  (event :pointer))

;; pointer events
(cffi:defcfun ("libinput_event_pointer_get_dx" %pointer-get-dx) :double
  (event :pointer))

(cffi:defcfun ("libinput_event_pointer_get_dy" %pointer-get-dy) :double
  (event :pointer))

;; The pointer's motion before acceleration and other device transformations, for
;; wp_relative_pointer_v1.relative_motion's unaccelerated deltas (D267).
(cffi:defcfun ("libinput_event_pointer_get_dx_unaccelerated"
               %pointer-get-dx-unaccelerated) :double
  (event :pointer))

(cffi:defcfun ("libinput_event_pointer_get_dy_unaccelerated"
               %pointer-get-dy-unaccelerated) :double
  (event :pointer))

(cffi:defcfun ("libinput_event_pointer_get_absolute_x_transformed"
               %pointer-get-absolute-x) :double
  (event :pointer) (width :uint32))

(cffi:defcfun ("libinput_event_pointer_get_absolute_y_transformed"
               %pointer-get-absolute-y) :double
  (event :pointer) (height :uint32))

(cffi:defcfun ("libinput_event_pointer_get_button" %pointer-get-button) :uint
  (event :pointer))

(cffi:defcfun ("libinput_event_pointer_get_button_state"
               %pointer-get-button-state) :int
  (event :pointer))

(cffi:defcfun ("libinput_event_pointer_has_axis" %pointer-has-axis) :int
  (event :pointer) (axis :int))

(cffi:defcfun ("libinput_event_pointer_get_scroll_value" %pointer-get-scroll-value) :double
  (event :pointer) (axis :int))

;; touch events.  The seat slot is the seat-wide non-negative point id (slot is
;; per-device and may be -1 on a single-touch device); coordinates are
;; transformed into the driver's output size.  A frame event carries no id or
;; coordinates, and libinput warns if those getters are called on it.
(cffi:defcfun ("libinput_event_get_touch_event" %get-touch-event) :pointer
  (event :pointer))

(cffi:defcfun ("libinput_event_touch_get_time" %touch-get-time) :uint32
  (event :pointer))

(cffi:defcfun ("libinput_event_touch_get_slot" %touch-get-slot) :int32
  (event :pointer))

(cffi:defcfun ("libinput_event_touch_get_seat_slot" %touch-get-seat-slot) :int32
  (event :pointer))

(cffi:defcfun ("libinput_event_touch_get_x_transformed" %touch-get-x) :double
  (event :pointer) (width :uint32))

(cffi:defcfun ("libinput_event_touch_get_y_transformed" %touch-get-y) :double
  (event :pointer) (height :uint32))

;; gesture events.  dx/dy exist on swipe and pinch updates, scale and angle delta only
;; on pinch updates, cancelled only on the three end events; calling the others on an
;; event that does not have them is an application bug libinput warns about.
(cffi:defcfun ("libinput_event_get_gesture_event" %get-gesture-event) :pointer
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_time" %gesture-get-time) :uint32
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_finger_count" %gesture-get-finger-count) :int
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_cancelled" %gesture-get-cancelled) :int
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_dx" %gesture-get-dx) :double
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_dy" %gesture-get-dy) :double
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_scale" %gesture-get-scale) :double
  (event :pointer))

(cffi:defcfun ("libinput_event_gesture_get_angle_delta" %gesture-get-angle-delta) :double
  (event :pointer))

;; tablet tool events.  The has_changed getters are required before reading an
;; axis except on a proximity event, which carries every axis; the getters for
;; axes a device lacks are never called.
(cffi:defcfun ("libinput_event_get_tablet_tool_event" %get-tablet-tool-event) :pointer
  (event :pointer))

(cffi:defcfun ("libinput_event_get_tablet_pad_event" %get-tablet-pad-event) :pointer
  (event :pointer))

(cffi:defcfun ("libinput_event_tablet_tool_x_has_changed"
               %tablet-tool-x-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_y_has_changed"
               %tablet-tool-y-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_pressure_has_changed"
               %tablet-tool-pressure-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_distance_has_changed"
               %tablet-tool-distance-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_tilt_x_has_changed"
               %tablet-tool-tilt-x-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_tilt_y_has_changed"
               %tablet-tool-tilt-y-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_rotation_has_changed"
               %tablet-tool-rotation-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_slider_has_changed"
               %tablet-tool-slider-has-changed) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_wheel_has_changed"
               %tablet-tool-wheel-has-changed) :int
  (event :pointer))

(cffi:defcfun ("libinput_event_tablet_tool_get_time"
               %tablet-tool-get-time) :uint32
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_x_transformed"
               %tablet-tool-get-x) :double
  (event :pointer) (width :uint32))
(cffi:defcfun ("libinput_event_tablet_tool_get_y_transformed"
               %tablet-tool-get-y) :double
  (event :pointer) (height :uint32))
(cffi:defcfun ("libinput_event_tablet_tool_get_pressure"
               %tablet-tool-get-pressure) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_distance"
               %tablet-tool-get-distance) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_tilt_x"
               %tablet-tool-get-tilt-x) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_tilt_y"
               %tablet-tool-get-tilt-y) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_rotation"
               %tablet-tool-get-rotation) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_slider_position"
               %tablet-tool-get-slider) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_wheel_delta"
               %tablet-tool-get-wheel-delta) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_wheel_delta_discrete"
               %tablet-tool-get-wheel-clicks) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_tool"
               %tablet-tool-get-tool) :pointer
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_proximity_state"
               %tablet-tool-get-proximity) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_tip_state"
               %tablet-tool-get-tip) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_button"
               %tablet-tool-get-button) :uint32
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_tool_get_button_state"
               %tablet-tool-get-button-state) :int
  (event :pointer))

;; tablet tool static description
(cffi:defcfun ("libinput_tablet_tool_get_type" %tablet-tool-device-get-type) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_get_tool_id" %tablet-tool-device-get-tool-id)
    :uint64
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_get_name" %tablet-tool-device-get-name) :pointer
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_get_serial" %tablet-tool-device-get-serial) :uint64
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_is_unique" %tablet-tool-device-is-unique) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_has_pressure" %tablet-tool-has-pressure) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_has_distance" %tablet-tool-has-distance) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_has_tilt" %tablet-tool-has-tilt) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_has_rotation" %tablet-tool-has-rotation) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_has_slider" %tablet-tool-has-slider) :int
  (tool :pointer))
(cffi:defcfun ("libinput_tablet_tool_has_wheel" %tablet-tool-has-wheel) :int
  (tool :pointer))

;; tablet pad events
(cffi:defcfun ("libinput_event_tablet_pad_get_time" %pad-get-time) :uint32
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_ring_position"
               %pad-get-ring-position) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_ring_number"
               %pad-get-ring-number) :uint
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_ring_source"
               %pad-get-ring-source) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_strip_position"
               %pad-get-strip-position) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_strip_number"
               %pad-get-strip-number) :uint
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_strip_source"
               %pad-get-strip-source) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_button_number"
               %pad-get-button-number) :uint32
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_button_state"
               %pad-get-button-state) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_key"
               %pad-get-key) :uint32
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_key_state"
               %pad-get-key-state) :int
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_dial_delta_v120"
               %pad-get-dial-delta) :double
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_dial_number"
               %pad-get-dial-number) :uint
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_mode"
               %pad-get-mode) :uint
  (event :pointer))
(cffi:defcfun ("libinput_event_tablet_pad_get_mode_group"
               %pad-get-mode-group) :pointer
  (event :pointer))

;; tablet pad static description and mode groups
(cffi:defcfun ("libinput_device_tablet_pad_get_num_buttons"
               %device-pad-num-buttons) :int
  (device :pointer))
(cffi:defcfun ("libinput_device_tablet_pad_get_num_rings"
               %device-pad-num-rings) :int
  (device :pointer))
(cffi:defcfun ("libinput_device_tablet_pad_get_num_strips"
               %device-pad-num-strips) :int
  (device :pointer))
(cffi:defcfun ("libinput_device_tablet_pad_get_num_dials"
               %device-pad-num-dials) :int
  (device :pointer))
(cffi:defcfun ("libinput_device_tablet_pad_get_num_mode_groups"
               %device-pad-num-mode-groups) :int
  (device :pointer))
(cffi:defcfun ("libinput_device_tablet_pad_get_mode_group"
               %device-pad-get-mode-group) :pointer
  (device :pointer) (index :uint))
(cffi:defcfun ("libinput_tablet_pad_mode_group_get_index"
               %mode-group-get-index) :uint
  (group :pointer))
(cffi:defcfun ("libinput_tablet_pad_mode_group_get_mode"
               %mode-group-get-mode) :uint
  (group :pointer))
(cffi:defcfun ("libinput_tablet_pad_mode_group_get_num_modes"
               %mode-group-get-num-modes) :uint
  (group :pointer))
(cffi:defcfun ("libinput_tablet_pad_mode_group_has_button"
               %mode-group-has-button) :int
  (group :pointer) (button :uint32))
(cffi:defcfun ("libinput_tablet_pad_mode_group_has_ring"
               %mode-group-has-ring) :int
  (group :pointer) (ring :uint))
(cffi:defcfun ("libinput_tablet_pad_mode_group_has_strip"
               %mode-group-has-strip) :int
  (group :pointer) (strip :uint))
(cffi:defcfun ("libinput_tablet_pad_mode_group_has_dial"
               %mode-group-has-dial) :int
  (group :pointer) (dial :uint))
(cffi:defcfun ("libinput_device_get_id_bustype" %device-get-id-bustype) :uint
  (device :pointer))

;; udev
(cffi:defcfun ("udev_new" %udev-new) :pointer)
(cffi:defcfun ("udev_unref" %udev-unref) :pointer (udev :pointer))

;;; ---------------------------------------------------------------------------
;;; Conditions
;;; ---------------------------------------------------------------------------
;;
;; One condition for every failure this module can detect, because they all mean
;; the same thing to a caller: a libinput (or libudev, or seat) call did not do
;; what was asked, and the operation names which one.

(define-condition input-error (error)
  ((operation :initarg :operation :reader input-error-operation)
   (detail :initarg :detail :initform nil :reader input-error-detail))
  (:report (lambda (condition stream)
             (format stream "input: ~A failed~@[: ~A~]"
                     (input-error-operation condition)
                     (input-error-detail condition)))))

;;; ---------------------------------------------------------------------------
;;; The pure half: event classification
;;; ---------------------------------------------------------------------------

(defparameter +event-kinds+
  '((1 . :device-added)
    (2 . :device-removed)
    (300 . :keyboard-key)
    (400 . :motion)
    (401 . :motion-absolute)
    (402 . :button)
    ;; 403 is the legacy axis event, deliberately absent: since libinput 1.19 the
    ;; same scroll also arrives as 404-406, and the header says the legacy event is
    ;; sent in addition.  Both would scroll twice as far as the finger moved.
    (404 . :scroll-wheel)
    (405 . :scroll-finger)
    (406 . :scroll-continuous)
    (500 . :touch-down)
    (501 . :touch-up)
    (502 . :touch-motion)
    (503 . :touch-cancel)
    (504 . :touch-frame)
    (800 . :gesture-swipe-begin)
    (801 . :gesture-swipe-update)
    (802 . :gesture-swipe-end)
    (803 . :gesture-pinch-begin)
    (804 . :gesture-pinch-update)
    (805 . :gesture-pinch-end)
    (806 . :gesture-hold-begin)
    (807 . :gesture-hold-end)
    (600 . :tablet-tool-axis)
    (601 . :tablet-tool-proximity)
    (602 . :tablet-tool-tip)
    (603 . :tablet-tool-button)
    (700 . :tablet-pad-button)
    (701 . :tablet-pad-ring)
    (702 . :tablet-pad-strip)
    (703 . :tablet-pad-key)
    (704 . :tablet-pad-dial))
  "libinput event type -> what this module does with it.

Unlisted types are counted as ignored rather than reported as errors: a device may
send switch events that this module does not decode yet.")

(defun event-kind (type)
  "The keyword for a libinput event TYPE, or NIL when the type is not decoded."
  (cdr (assoc type +event-kinds+)))

(defparameter +buttons+
  '((#x110 . :left) (#x111 . :right) (#x112 . :middle)
    (#x113 . :side) (#x114 . :extra))
  "evdev button code -> the name a compositor's policy switches on.")

(defun button-name (code)
  "The keyword for an evdev button CODE, or CODE itself when it has no name."
  (or (cdr (assoc code +buttons+)) code))

;; The two state enums, spelled the way the seat speaks them.  libinput numbers them
;; per event type, which is why there are two functions for one keyword pair.

(defun key-state-keyword (state)
  (if (= state +key-pressed+) :pressed :released))

(defun button-state-keyword (state)
  (if (= state +button-pressed+) :pressed :released))

(defun gesture-of-event-kind (kind)
  "The gesture keyword of a decoded gesture event KIND, or NIL for any other KIND.

SWIPE and PINCH each have begin, update and end; HOLD has begin and end.  The phase
is not part of this answer: the event kind already carries it, and the sink receives
the pair as separate fields."
  (case kind
    ((:gesture-swipe-begin :gesture-swipe-update :gesture-swipe-end) :swipe)
    ((:gesture-pinch-begin :gesture-pinch-update :gesture-pinch-end) :pinch)
    ((:gesture-hold-begin :gesture-hold-end) :hold)
    (t nil)))

(defun axis-keyword (axis)
  "The keyword for a scroll AXIS number: 0 vertical, 1 horizontal (libinput's ABI)."
  (case axis
    (0 :vertical)
    (1 :horizontal)
    (t nil)))

;;; ---------------------------------------------------------------------------
;;; Tablet tool and pad events
;;; ---------------------------------------------------------------------------

(defun tablet-tool-type-keyword (value)
  "The keyword for a libinput tablet tool type VALUE.

The numbers are libinput's enum; TOTEM is kept as :totem and translated to the
nearest tablet-v2 type by the framework, because tablet-v2 has no totem entry."
  (case value
    (1 :pen)
    (2 :eraser)
    (3 :brush)
    (4 :pencil)
    (5 :airbrush)
    (6 :mouse)
    (7 :lens)
    (8 :totem)
    (t nil)))

(defun tablet-pad-source-keyword (value)
  "The keyword for a libinput pad ring/strip source VALUE, or NIL.

libinput numbers UNKNOWN as 1 and FINGER as 2; tablet-v2 only names finger, so
UNKNOWN is NIL and the protocol event is omitted rather than invented."
  (case value
    (2 :finger)
    (t nil)))

(defun tablet-tool-info (tool)
  "A plist describing libinput tablet TOOL, copied before its event dies.

The keys are :KEY (the tool pointer address, which is stable for the device's
lifetime and is how events are matched to one physical tool), :NAME, :TOOL-TYPE,
:HARDWARE-SERIAL (the 64-bit serial when the tool is unique), :HARDWARE-ID (the
Wacom-format tool id) and :CAPABILITIES, a list of keywords in the order
pressure, distance, tilt, rotation, slider and wheel."
  (let ((name (%tablet-tool-device-get-name tool))
        (serial (%tablet-tool-device-get-serial tool))
        (tool-id (%tablet-tool-device-get-tool-id tool))
        (caps '()))
    (when (plusp (%tablet-tool-has-pressure tool)) (push :pressure caps))
    (when (plusp (%tablet-tool-has-distance tool)) (push :distance caps))
    (when (plusp (%tablet-tool-has-tilt tool)) (push :tilt caps))
    (when (plusp (%tablet-tool-has-rotation tool)) (push :rotation caps))
    (when (plusp (%tablet-tool-has-slider tool)) (push :slider caps))
    (when (plusp (%tablet-tool-has-wheel tool)) (push :wheel caps))
    (list :key (cffi:pointer-address tool)
          :name (if (cffi:null-pointer-p name) "" (cffi:foreign-string-to-lisp name))
          :tool-type (tablet-tool-type-keyword (%tablet-tool-device-get-type tool))
          :hardware-serial (and (plusp (%tablet-tool-device-is-unique tool))
                                (plusp serial) serial)
          :hardware-id (and (plusp tool-id) tool-id)
          :unique-p (plusp (%tablet-tool-device-is-unique tool))
          :capabilities (nreverse caps))))

(defun tablet-pad-info (device)
  "A plist describing the tablet pad DEVICE, or NIL when it has no pad cap.

The keys are :BUTTONS, :RINGS, :STRIPS, :DIALS and :GROUPS; each group is a
plist of :BUTTONS (indices), :RINGS, :STRIPS, :DIALS, :MODES and :MODE.  The
group membership is read through libinput's mode-group predicates because a
pad's buttons and axes are partitioned into mode groups rather than being one
flat set."
  (let* ((buttons (max 0 (%device-pad-num-buttons device)))
         (rings (max 0 (%device-pad-num-rings device)))
         (strips (max 0 (%device-pad-num-strips device)))
         (dials (max 0 (%device-pad-num-dials device)))
         (group-count (max 0 (%device-pad-num-mode-groups device)))
         (groups '()))
    (loop for group-index below group-count
          for group = (%device-pad-get-mode-group device group-index)
          unless (cffi:null-pointer-p group)
            do (let ((group-buttons '())
                     (group-rings '())
                     (group-strips '())
                     (group-dials '()))
                 (loop for button below buttons
                       when (plusp (%mode-group-has-button group button))
                         do (push button group-buttons))
                 (loop for ring below rings
                       when (plusp (%mode-group-has-ring group ring))
                         do (push ring group-rings))
                 (loop for strip below strips
                       when (plusp (%mode-group-has-strip group strip))
                         do (push strip group-strips))
                 (loop for dial below dials
                       when (plusp (%mode-group-has-dial group dial))
                         do (push dial group-dials))
                 (push (list :buttons (nreverse group-buttons)
                             :rings (length group-rings)
                             :strips (length group-strips)
                             :dials (length group-dials)
                             :modes (max 1 (%mode-group-get-num-modes group))
                             :mode (%mode-group-get-mode group))
                       groups)))
    (list :buttons buttons
          :rings rings
          :strips strips
          :dials dials
          :groups (nreverse groups))))

(defstruct (input-device-snapshot
            (:constructor %make-input-device-snapshot)
            (:conc-name input-device-snapshot-)
            (:copier nil))
  "An immutable description of one input device, copied out of libinput.

The worker builds it while the libinput device pointer is alive; every field is a
Lisp string, number, keyword list or copied plist, so no foreign pointer outlives
the event and no libinput object crosses a thread boundary (D347).  The main
thread converts it to the established plist at application time."
  (name "" :type string)
  (sysname "" :type string)
  (vendor 0 :type integer)
  (product 0 :type integer)
  (bustype 0 :type integer)
  (caps nil)
  (tablet-pad nil))

(defun input-device-snapshot-from-plist (plist)
  "Copy the device PLIST built by DEVICE-INFO into an immutable snapshot."
  (let ((caps (getf plist :caps))
        (pad (getf plist :tablet-pad)))
    (%make-input-device-snapshot
     :name (let ((name (getf plist :name))) (if (stringp name) (copy-seq name) ""))
     :sysname (let ((sysname (getf plist :sysname)))
                (if (stringp sysname) (copy-seq sysname) ""))
     :vendor (or (getf plist :vendor) 0)
     :product (or (getf plist :product) 0)
     :bustype (or (getf plist :bustype) 0)
     :caps (if (listp caps) (copy-list caps) '())
     :tablet-pad (if pad (copy-tree pad) nil))))

(defun input-device-snapshot-to-plist (snapshot)
  "A fresh plist describing SNAPSHOT, in the shape DEVICE-INFO returns.

Fresh conses mean a policy function that happens to mutate the list cannot damage
the snapshot held by another event or by the worker."
  (list :name (input-device-snapshot-name snapshot)
        :sysname (input-device-snapshot-sysname snapshot)
        :vendor (input-device-snapshot-vendor snapshot)
        :product (input-device-snapshot-product snapshot)
        :bustype (input-device-snapshot-bustype snapshot)
        :caps (copy-list (input-device-snapshot-caps snapshot))
        :tablet-pad (let ((pad (input-device-snapshot-tablet-pad snapshot)))
                      (and pad (copy-tree pad)))))

(defun event-device-plist (device)
  "DEVICE as the plist the policy code expects, or NIL.

Single-thread decode already supplies a plist; a worker snapshot is converted
here on the main thread, which is the only place policy sees it."
  (cond ((null device) nil)
        ((input-device-snapshot-p device)
         (input-device-snapshot-to-plist device))
        (t device)))

(defstruct (input-event-snapshot
            (:constructor make-raw-event)
            (:conc-name raw-event-)
            (:copier nil)
            (:predicate input-event-snapshot-p))
  "One immutable input event or decode slot, translated out of C into Lisp terms.

This is the boundary the unit tests stand on and the value the input thread
publishes in a batch: everything downstream of it (pointer accumulation, key
naming, what the sink is told) is ordinary Lisp, and a test can build these
without a device, a descriptor or a library.  The slots are filled before an
event is published and not touched again until its batch is recycled; no
libinput event pointer or device pointer is retained (D347)."
  (type 0 :type integer)
  (kind nil)
  (sequence 0 :type integer)
  (stream nil)
  (monotonic-time 0d0 :type double-float)
  (coalesced 1 :type integer)
  ;; The pointer position computed on the input thread from the immutable output
  ;; geometry snapshot.  RESOLVED-P distinguishes it from a synthetic raw event that
  ;; still needs the single-thread accumulation on main.
  (position-x 0 :type integer)
  (position-y 0 :type integer)
  (position-resolved-p nil)
  ;; A device-added event already had its defaults applied on the worker; main
  ;; increments the applied count when it sees this flag.
  (device-configured-p nil)
  (key 0 :type integer)
  (key-state nil)
  ;; Touch point id (libinput's seat slot) for touch events other than frame.
  (touch-id 0 :type integer)
  ;; Gesture fields: the finger count and timestamp belong to every gesture event,
  ;; the cancelled flag to the end events, scale and rotation to pinch updates.
  (fingers 0 :type integer)
  (time 0 :type integer)
  (cancelled nil)
  (scale 1d0 :type double-float)
  (rotation 0d0 :type double-float)
  (dx 0d0 :type double-float)
  (dy 0d0 :type double-float)
  ;; The same motion before acceleration, which is what relative_motion's
  ;; unaccelerated pair carries; equal to DX and DY where the device does not
  ;; accelerate.
  (dx-unaccel 0d0 :type double-float)
  (dy-unaccel 0d0 :type double-float)
  (absolute-x 0d0 :type double-float)
  (absolute-y 0d0 :type double-float)
  (button 0 :type integer)
  (button-state nil)
  (axis nil)
  (value 0d0 :type double-float)
  (device nil)
  ;; Tablet tool fields: TOOL is the static plist (:key :name :tool-type
  ;; :hardware-serial :hardware-id :unique-p :capabilities); CHANGED names the
  ;; axes present on this event; PROXIMITY is :in/:out and TIP :down/:up.
  (tool nil)
  (changed nil)
  (proximity nil)
  (tip nil)
  (tool-button 0 :type integer)
  (tool-button-state nil)
  (pressure 0d0 :type double-float)
  (distance 0d0 :type double-float)
  (tilt-x 0d0 :type double-float)
  (tilt-y 0d0 :type double-float)
  (slider 0d0 :type double-float)
  (wheel-degrees 0d0 :type double-float)
  (wheel-clicks 0 :type integer)
  ;; Tablet pad fields: button, ring, strip, key and dial, plus the mode group
  ;; the event belongs to.
  (pad-button 0 :type integer)
  (pad-button-state nil)
  (ring-number 0 :type integer)
  (ring-position 0d0 :type double-float)
  (ring-source nil)
  (strip-number 0 :type integer)
  (strip-position 0d0 :type double-float)
  (strip-source nil)
  (pad-key 0 :type integer)
  (pad-key-state nil)
  (dial-number 0 :type integer)
  (dial-delta 0d0 :type double-float)
  (pad-mode 0 :type integer)
  (pad-mode-group 0 :type integer))

(defmethod print-object ((snapshot input-event-snapshot) stream)
  (print-unreadable-object (snapshot stream :type t)
    (format stream "~A~@[ ~A~]"
            (raw-event-kind snapshot)
            (raw-event-sequence snapshot))))

;; Keep the historical type name as an alias: tests and callers say RAW-EVENT for
;; the decoded event value even though it is now the immutable snapshot structure.
(deftype raw-event () 'input-event-snapshot)

(defun reset-raw-event (raw type kind)
  "Reset RAW to the defaults and give it TYPE and KIND, returning RAW.

The input thread reuses preallocated event slots from its batch ring; every slot
is overwritten completely so a field from the previous event cannot leak into the
next one (a zero pressure is a value, and stale tool axes are not)."
  (setf (raw-event-type raw) type
        (raw-event-kind raw) kind
        (raw-event-sequence raw) 0
        (raw-event-stream raw) nil
        (raw-event-monotonic-time raw) 0d0
        (raw-event-coalesced raw) 1
        (raw-event-position-x raw) 0
        (raw-event-position-y raw) 0
        (raw-event-position-resolved-p raw) nil
        (raw-event-device-configured-p raw) nil
        (raw-event-key raw) 0
        (raw-event-key-state raw) nil
        (raw-event-touch-id raw) 0
        (raw-event-fingers raw) 0
        (raw-event-time raw) 0
        (raw-event-cancelled raw) nil
        (raw-event-scale raw) 1d0
        (raw-event-rotation raw) 0d0
        (raw-event-dx raw) 0d0
        (raw-event-dy raw) 0d0
        (raw-event-dx-unaccel raw) 0d0
        (raw-event-dy-unaccel raw) 0d0
        (raw-event-absolute-x raw) 0d0
        (raw-event-absolute-y raw) 0d0
        (raw-event-button raw) 0
        (raw-event-button-state raw) nil
        (raw-event-axis raw) nil
        (raw-event-value raw) 0d0
        (raw-event-device raw) nil
        (raw-event-tool raw) nil
        (raw-event-changed raw) nil
        (raw-event-proximity raw) nil
        (raw-event-tip raw) nil
        (raw-event-tool-button raw) 0
        (raw-event-tool-button-state raw) nil
        (raw-event-pressure raw) 0d0
        (raw-event-distance raw) 0d0
        (raw-event-tilt-x raw) 0d0
        (raw-event-tilt-y raw) 0d0
        (raw-event-slider raw) 0d0
        (raw-event-wheel-degrees raw) 0d0
        (raw-event-wheel-clicks raw) 0
        (raw-event-pad-button raw) 0
        (raw-event-pad-button-state raw) nil
        (raw-event-ring-number raw) 0
        (raw-event-ring-position raw) 0d0
        (raw-event-ring-source raw) nil
        (raw-event-strip-number raw) 0
        (raw-event-strip-position raw) 0d0
        (raw-event-strip-source raw) nil
        (raw-event-pad-key raw) 0
        (raw-event-pad-key-state raw) nil
        (raw-event-dial-number raw) 0
        (raw-event-dial-delta raw) 0d0
        (raw-event-pad-mode raw) 0
        (raw-event-pad-mode-group raw) 0)
  raw)

;;; ---------------------------------------------------------------------------
;;; Where the pointer is
;;; ---------------------------------------------------------------------------

(declaim (inline clamp-coordinate))
(defun clamp-coordinate (value limit)
  "Clamp VALUE into [0, LIMIT-1] as an integer, or return 0 with no output yet.

LIMIT is the output's size in device pixels and NIL or zero means there is no output
to clamp to.  The arithmetic is the same as the framework's own clamp, applied to the
position the device implies rather than to a grab's copy of it."
  (if (or (null limit) (not (plusp limit)))
      0
      (max 0 (min (round value) (1- limit)))))

(defun accumulate-pointer (driver dx dy)
  "Move DRIVER's pointer by (DX, DY), clamped to its output, and return the position.

Returns two values, the new X and Y.  The clamp applies to the stored position, not
to the delta: a pointer pushed past an edge and brought back must come back from the
edge, not from 3000 pixels outside it, or the first motion after a long drag
teleports."
  (let* ((width (input-driver-width driver))
         (height (input-driver-height driver))
         (x (clamp-coordinate (+ (input-driver-pointer-x driver) dx) width))
         (y (clamp-coordinate (+ (input-driver-pointer-y driver) dy) height)))
    (setf (input-driver-pointer-x driver) x
          (input-driver-pointer-y driver) y)
    (values x y)))

;;; ---------------------------------------------------------------------------
;;; The driver
;;; ---------------------------------------------------------------------------

(defclass input-driver ()
  ((id :initarg :id :reader input-driver-id)
   (compositor :initarg :compositor :initform nil :reader input-driver-compositor)
   (context :initform (cffi:null-pointer) :accessor input-driver-context)
   (udev :initform (cffi:null-pointer) :accessor input-driver-udev)
   (interface :initform (cffi:null-pointer) :accessor input-driver-interface)
   ;; A cf.session:session when devices are opened through a seat, NIL when they
   ;; are opened directly.  Both are the same open(2) to libinput.
   (session :initarg :session :initform nil :accessor input-driver-session)
   (sink :initarg :sink :accessor input-driver-sink
         :documentation "Function of (kind payload); see DELIVER.")
   (width :initarg :width :initform 0 :accessor input-driver-width)
   (height :initarg :height :initform 0 :accessor input-driver-height)
   (pointer-x :initform 0 :accessor input-driver-pointer-x)
   (pointer-y :initform 0 :accessor input-driver-pointer-y)
   (devices :initform (make-hash-table :test #'equal) :reader input-driver-devices)
   ;; sysname -> a libinput device this driver holds a reference to.  A device pointer
   ;; from an event belongs to that event, and a setting a reload writes has to reach a
   ;; device that is already open, so the devices whose settings may be written again are
   ;; kept with a reference of their own and given back when they go away or the context
   ;; closes.
   (device-pointers :initform (make-hash-table :test #'equal)
                    :reader input-driver-device-pointers)
   ;; fd -> device id (through a seat) or T (opened directly).  close_restricted
   ;; only gets the fd back, so this is the only way to a seat's device id.
   (open-fds :initform (make-hash-table) :reader input-driver-open-fds)
   (source :initform nil :accessor input-driver-source)
   ;; The two hooks this driver put on a seat, so CLOSE-INPUT can take them off again.
   ;; They are the driver's own rather than a slot of the seat's, because the driver
   ;; is what goes away first, and a hook that outlived its driver would resume a
   ;; libinput context that has been freed.
   (seat-enable-hook :initform nil :accessor input-driver-seat-enable-hook)
   (seat-disable-hook :initform nil :accessor input-driver-seat-disable-hook)
   (suspended-p :initform nil :accessor input-driver-suspended-p)
   (events :initform 0 :accessor input-driver-event-count)
   (keys :initform 0 :accessor input-driver-key-count)
   (motions :initform 0 :accessor input-driver-motion-count)
   (buttons :initform 0 :accessor input-driver-button-count)
   (axes :initform 0 :accessor input-driver-axis-count)
   (gestures :initform 0 :accessor input-driver-gesture-count)
   (tablet-tool-events :initform 0 :accessor input-driver-tablet-tool-count)
   (tablet-pad-events :initform 0 :accessor input-driver-tablet-pad-count)
   (touch-events :initform 0 :accessor input-driver-touch-count)
   (ignored :initform 0 :accessor input-driver-ignored-count)
   (unknown-keys :initform 0 :accessor input-driver-unknown-key-count)
   (added :initform 0 :accessor input-driver-device-added-count)
   (removed :initform 0 :accessor input-driver-device-removed-count)
   (config-applied :initform 0 :accessor input-driver-config-applied-count)
   (coalesced :initform 0 :accessor input-driver-coalesced-count)
   (event-to-apply-latency :initform 0d0
                            :accessor input-driver-event-to-apply-latency)
   (max-event-to-apply-latency :initform 0d0
                                :accessor input-driver-max-event-to-apply-latency)
   (callback-errors :initform '() :accessor input-driver-callback-errors)
   ;; Threaded input state (D347).  The main thread keeps the driver object and its
   ;; policy/counters; a worker owns the libinput context and device pointers.  NIL
   ;; THREADED-P is the unchanged single-thread path.
   (threaded-p :initarg :threads :initform nil :reader input-driver-threaded-p)
   (main-thread :initform nil :reader input-driver-main-thread)
   (worker :initform nil :accessor input-driver-worker)
   (inbox :initform nil :accessor input-driver-inbox)
   (outbox :initform nil :accessor input-driver-outbox)
   (reply-mailbox :initform nil :accessor input-driver-reply-mailbox)
   (worker-thread :initform nil :accessor input-driver-worker-thread)
   (worker-fd :initform -1 :accessor input-driver-worker-fd)
   (broker-timeout :initarg :broker-timeout :initform 5.0
                   :accessor input-driver-broker-timeout)
   (next-request-id :initform 0 :accessor input-driver-next-request-id)
   (results :initform (make-hash-table) :accessor input-driver-results)
   (pending-batches :initform nil :accessor input-driver-pending-batches)
   (pending-tail :initform nil :accessor input-driver-pending-tail)
   (last-command-result :initform nil :accessor input-driver-last-command-result)
   (threaded-settings :initform nil :accessor input-driver-threaded-settings)
   (batch-pool :initform nil :accessor input-driver-batch-pool)
   (seat-pre-disable-hook :initform nil :accessor input-driver-seat-pre-disable-hook))
  (:documentation
   "A libinput context and the state that turns its event stream into seat traffic.

ID is the number the two interface callbacks travel through C as user_data, and the
key this driver is registered under.  SESSION is the cf.session:session devices are
opened through, or NIL when they are opened directly; either way libinput sees the
same open(2).  SINK is the function of (kind payload) that DELIVER calls, and it is
the policy seam of the module.

WIDTH and HEIGHT are the output the pointer is clamped to, in device pixels, and
POINTER-X and POINTER-Y are the pointer position in those coordinates.  Both start
at zero; CLAMP-COORDINATE treats a zero or missing size as no output yet.

DEVICES maps a device's sysname to the plist DEVICE-INFO builds from its
DEVICE_ADDED event, and the key order of that plist is fixed by that function.
DEVICE-POINTERS maps the same sysname to a referenced libinput device, which is what a
configuration change reaches after the event that announced the device is gone.
OPEN-FDS maps a descriptor handed to libinput to whatever opened it -- a seat's
device id, or T for a direct open -- because close_restricted gets the descriptor
back and nothing else.

SOURCE is the reactor source that polls the context and SUSPENDED-P is true between
SUSPEND-INPUT and RESUME-INPUT.  The counters (INPUT-DRIVER-EVENT-COUNT and its
neighbours) and the CALLBACK-ERRORS list are what a log line or a test reads;
conditions raised by the callbacks and by the sink are recorded there rather than
propagated."))

(defvar *drivers* (make-hash-table)
  "Driver id -> driver, for the two interface callbacks.  Same trick as
cf.session's *SESSIONS*: an integer travels through C as user_data.")

;; A threaded worker's open/close callbacks read *DRIVERS* while the main thread may
;; add or remove another driver, so every access goes through a lock (D347).
(defvar *drivers-lock* (bordeaux-threads:make-lock "cf.backend.libinput drivers"))

(defvar *next-driver-id* 0)

(defun driver-for-pointer (pointer)
  (bordeaux-threads:with-lock-held (*drivers-lock*)
    (gethash (cffi:pointer-address pointer) *drivers*)))

(defun register-driver (driver)
  (bordeaux-threads:with-lock-held (*drivers-lock*)
    (setf (gethash (input-driver-id driver) *drivers*) driver))
  driver)

(defun unregister-driver (driver)
  (bordeaux-threads:with-lock-held (*drivers-lock*)
    (remhash (input-driver-id driver) *drivers*))
  driver)

(defun %driver-userdata (driver)
  (cffi:make-pointer (input-driver-id driver)))

;;; ---------------------------------------------------------------------------
;;; The interface libinput calls back into
;;; ---------------------------------------------------------------------------
;;
;; libinput asks the application to open and close devices, and both answers land
;; here.  The user_data pointer is what names the driver, and a descriptor nobody
;; recognises is refused.

(defun %open-restricted (driver path flags)
  "Open PATH for libinput and return a descriptor, or a negative errno.

This is libinput's contract: on failure return -errno rather than signalling.  FLAGS
is the open(2) flag word libinput would have passed, and it is ignored here because
neither route accepts it: session:open-session-device takes a path, and FFI:OPEN-PATH
already opens read/write and non-blocking.  Through a seat the descriptor belongs to
the seat; directly it is ours.  Either way close_restricted eventually gets only the
descriptor back, so the fd -> what-opened-it map is kept here."
  (handler-case
      (let ((fd (if (and (input-driver-session driver)
                         (session:session-enabled-p (input-driver-session driver)))
                    (multiple-value-bind (fd id)
                        (session:open-session-device (input-driver-session driver) path)
                      (setf (gethash fd (input-driver-open-fds driver)) id)
                      fd)
                    (let ((fd (ffi:open-path path :direction :io :nonblock t)))
                      (setf (gethash fd (input-driver-open-fds driver)) t)
                      fd))))
        (declare (ignore flags))
        fd)
    (ffi:io-error (condition)
      (- (ffi:io-error-errno condition)))
    (session:session-error (condition)
      (- (or (session:session-error-errno condition) ffi:+eacces+)))))

(defun %close-restricted (driver fd)
  "Give a descriptor back: to the seat when it came from one, to close(2) when not.

A descriptor this driver never handed out is left alone."
  (multiple-value-bind (owner known-p) (gethash fd (input-driver-open-fds driver))
    (when known-p
      (remhash fd (input-driver-open-fds driver))
      (if (eq owner t)
          (handler-case (ffi:close-fd fd) (error () nil))
          (when (and (input-driver-session driver)
                     (session:session-enabled-p (input-driver-session driver)))
            (session:close-session-device (input-driver-session driver) owner))))))

(defun %interface ()
  "A fresh interface struct, with both callbacks installed.

Allocated per driver even though the two callbacks are the same functions.  The
user_data pointer that tells them which driver is calling comes from the context,
not from the struct, so nothing about the struct is per-driver -- but a shared one
would be freed by whichever driver closed first."
  (let ((struct (cffi:foreign-alloc '(:struct libinput-interface))))
    (setf (cffi:foreign-slot-value struct '(:struct libinput-interface) 'open-restricted)
          (cffi:get-callback 'open-restricted-callback)
          (cffi:foreign-slot-value struct '(:struct libinput-interface) 'close-restricted)
          (cffi:get-callback 'close-restricted-callback))
    struct))

(cffi:defcallback open-restricted-callback :int
    ((path :pointer) (flags :int) (userdata :pointer))
  (let ((driver (driver-for-pointer userdata)))
    (if (null driver)
        (- ffi:+eacces+)
        (handler-case
            (let ((lisp-path (cffi:foreign-string-to-lisp path)))
              (if (input-driver-threaded-p driver)
                  ;; The broker posts to main and waits for the fd or -errno; no
                  ;; libseat call or descriptor ownership is on the input thread.
                  (funcall 'threaded-open-restricted driver lisp-path flags)
                  (%open-restricted driver lisp-path flags)))
          (error (condition)
            (%record-callback-error driver condition)
            (- ffi:+eacces+))))))

(defun %record-callback-error (driver condition)
  "Record CONDITION on DRIVER's callback-errors list, from any thread.

The input thread and the main thread can both record a drop; a tiny lock keeps
the list intact without making the error path wait on the main loop."
  (bordeaux-threads:with-lock-held (*drivers-lock*)
    (push condition (input-driver-callback-errors driver))))

(cffi:defcallback close-restricted-callback :void ((fd :int) (userdata :pointer))
  (let ((driver (driver-for-pointer userdata)))
    (when driver
      (handler-case
          (if (input-driver-threaded-p driver)
              (funcall 'threaded-close-restricted driver fd)
              (%close-restricted driver fd))
        (error (condition) (%record-callback-error driver condition))))))

;;; ---------------------------------------------------------------------------
;;; What an event becomes
;;; ---------------------------------------------------------------------------

(defun assert-input-main-thread (driver operation)
  "Signal INPUT-ERROR when OPERATION is called off DRIVER's main thread.

The threaded input worker must only decode and post snapshots; the sink, policy
counters and pointer state are main-owned.  Single-thread tests create and drive a
driver on one thread, so this holds for both paths."
  (let ((main (input-driver-main-thread driver)))
    (when (and main (not (eq main (bordeaux-threads:current-thread))))
      (error 'input-error
             :operation (string-downcase (string operation))
             :detail (format nil "called from thread ~A, not main thread ~A"
                             (bordeaux-threads:thread-name
                              (bordeaux-threads:current-thread))
                             (bordeaux-threads:thread-name main))))))

(defun deliver (driver kind payload)
  "Hand KIND and PAYLOAD to DRIVER's sink and return KIND.

The sink is the policy seam and runs only on the main thread; a worker that
called it would touch protocol and scene state from the wrong thread (D347).
The sink is a function rather than a generic function because it is a *policy*
seam -- a compositor's seat, a test's recording list -- and not an implementation
seam like the kernel calls.  A sink that signals is recorded in the driver's
CALLBACK-ERRORS and logged, not propagated: input decoding must not stop because
a policy objected to one event, and a policy that fails where nobody can see it
is not a policy that failed quietly -- it is one that failed invisibly, which is
exactly how a dma-buf the overview could not draw went unnoticed for a whole
session."
  (assert-input-main-thread driver 'deliver)
  (handler-case (funcall (input-driver-sink driver) kind payload)
    (error (condition)
      (srv:log-message :warn "a ~(~A~) callback signalled and was dropped: ~A"
                       kind condition)
      (%record-callback-error driver condition)))
  kind)

;; The input thread and the single-thread driver are both event sources for the
;; decoder below: they both have an output geometry and a device-description table.
(defgeneric event-source-width (source))
(defgeneric event-source-height (source))
(defgeneric event-source-devices (source))
(defgeneric event-source-device-snapshot-p (source))

(defmethod event-source-width ((driver input-driver))
  (input-driver-width driver))
(defmethod event-source-height ((driver input-driver))
  (input-driver-height driver))
(defmethod event-source-devices ((driver input-driver))
  (input-driver-devices driver))
(defmethod event-source-device-snapshot-p ((driver input-driver))
  (declare (ignore driver))
  nil)

(defun device-info (device)
  "A plist describing DEVICE, copied out while the event carrying it is alive.

The keys are :NAME, :SYSNAME, :VENDOR, :PRODUCT, :BUSTYPE, :CAPS and
:TABLET-PAD.  CAPS holds any of :KEYBOARD, :POINTER, :TOUCH, :TABLET-TOOL,
:TABLET-PAD and :GESTURE; :TABLET-PAD is the pad description when the device has
the pad capability and NIL otherwise.  A missing name becomes the empty string.
Nothing here keeps the device pointer: libinput's device objects are refcounted,
and the event that carried this one is destroyed as soon as the handler
returns."
  (let ((name (%device-get-name device))
        (sysname (%device-get-sysname device))
        (caps '())
        (pad-info nil))
    (when (plusp (%device-has-capability device +cap-keyboard+)) (push :keyboard caps))
    (when (plusp (%device-has-capability device +cap-pointer+)) (push :pointer caps))
    (when (plusp (%device-has-capability device +cap-touch+)) (push :touch caps))
    (when (plusp (%device-has-capability device +cap-tablet-tool+))
      (push :tablet-tool caps))
    (when (plusp (%device-has-capability device +cap-tablet-pad+))
      (push :tablet-pad caps)
      (setf pad-info (tablet-pad-info device)))
    ;; Recorded because it is the distinction the natural-scrolling default turns
    ;; on, and a device's capabilities are the only place that answer can be read
    ;; afterwards.
    (when (plusp (%device-has-capability device +cap-gesture+)) (push :gesture caps))
    (list :name (if (cffi:null-pointer-p name) "" (cffi:foreign-string-to-lisp name))
          :sysname (if (cffi:null-pointer-p sysname) "" (cffi:foreign-string-to-lisp sysname))
          :vendor (%device-get-id-vendor device)
          :product (%device-get-id-product device)
          :bustype (%device-get-id-bustype device)
          :caps (nreverse caps)
          :tablet-pad pad-info)))

;;; ---------------------------------------------------------------------------
;;; What a pointer device is told to do
;;;
;; A session chooses how its mice accelerate, whether a touchpad scrolls naturally, and
;; how fast the keyboard follows the pointer.  The first two are libinput's, so they are
;; written to each device as it arrives and again whenever a configuration names them;
;; the decisions in between are ordinary Lisp, because a device's capabilities are what
;; decide whether a setting exists for it.
(defun driver-pointer-settings (driver)
  "The pointer settings DRIVER's compositor asks for, or NIL when it asks for none.

The value is COMPOSITOR-POINTER-SETTINGS: a plist of :ACCEL-SPEED, :ACCEL-PROFILE and
:NATURAL-SCROLL in which an absent key means the device's own answer.  A driver made
without a compositor -- a test's, or a gate's -- has no session to ask."
  (let ((compositor (input-driver-compositor driver)))
    (and compositor (cf:compositor-pointer-settings compositor))))

(defun natural-scroll-p (settings gesture-p)
  "Whether a device should scroll naturally: SETTINGS' answer, else the device's own.

SETTINGS is the device's effective settings plist and GESTURE-P says whether the device
is a touchpad.  A configured :NATURAL-SCROLL wins for every device that can do it, a
wheel included, because a person who asks for it has asked for every pointer they use.
An absent key keeps the per-device default: on for a touchpad, where the content moves
with the finger, and off for a wheel, where the same inversion would scroll against every
other compositor on the machine."
  (if (member :natural-scroll settings)
      (not (null (getf settings :natural-scroll)))
      gesture-p))

(defun merge-setting-plists (&rest plists)
  "Merge PLISTS left to right into one plist and return it.

A later plist replaces only the keys it carries, which is how a device override layers
over a type section and a type section over the session's shared pointer keys.  Keys
whose value is NIL stay present: :natural-scroll nil means the opposite direction rather
than silence (D334)."
  (let ((result '()))
    (dolist (plist plists result)
      (loop for (key value) on plist by #'cddr
            do (setf (getf result key) value)))))

(defun device-type-keywords (device-info)
  "The settings sections DEVICE-INFO belongs to, as keywords.

A gesture-capable pointer is a touchpad; a pointer without gestures is a mouse; a
device with tablet-tool capabilities is a tablet and one with touch capabilities is a
touchscreen.  A device with more than one capability takes every matching section in
order touchpad, mouse, tablet, touch."
  (let ((caps (getf device-info :caps))
        (types '()))
    (when (member :pointer caps)
      (push (if (member :gesture caps) :touchpad :mouse) types))
    (when (and (member :gesture caps) (not (member :pointer caps)))
      (push :touchpad types))
    (when (member :tablet-tool caps) (push :tablet types))
    (when (member :touch caps) (push :touch types))
    (nreverse types)))

(defun device-rule-for (device-info settings)
  "The per-device override in SETTINGS matching DEVICE-INFO's exact device name, or NIL.

Umbriel matches DEVICE-INFO's name exactly, case included, because two devices on one
machine may differ only by an upper-case suffix; no rule matches an empty name."
  (let ((name (getf device-info :name)))
    (when (and (stringp name) (plusp (length name)))
      (find name (getf settings :devices)
            :key (lambda (rule) (getf rule :name))
            :test #'equal))))

(defun canonical-device-settings (settings)
  "SETTINGS with the :SENSITIVITY alias folded into :ACCEL-SPEED, and return it.

The setter stores the accelerator vocabulary under :ACCEL-SPEED; libinput's own name is
sensitivity.  Accepting either here keeps a hand-written plist or an old test working
without two keys that can disagree at apply time."
  (let ((copy (copy-list settings)))
    (when (member :sensitivity copy)
      (setf (getf copy :accel-speed) (getf copy :sensitivity))
      (remf copy :sensitivity))
    copy))

(defun effective-device-settings (device-info settings)
  "The effective pointer settings for DEVICE-INFO under SETTINGS, as a plist.

SETTINGS is COMPOSITOR-POINTER-SETTINGS: the session's shared legacy pointer keys
(:ACCEL-SPEED, :ACCEL-PROFILE, :NATURAL-SCROLL), one section per device type
(:TOUCHPAD, :MOUSE, :TABLET, :TOUCH) and the flat :DEVICES override list.  Shared keys
apply only to pointer devices, then the matching type sections override them, then the
device override for this exact name overrides those; an absent key leaves whatever the
next layer says.  Always returns a fresh plist; NIL SETTINGS is the empty answer."
  (let* ((types (device-type-keywords device-info))
         (pointer-p (or (member :touchpad types) (member :mouse types)))
         (shared (when pointer-p
                   (loop for key in '(:accel-speed :accel-profile :natural-scroll
                                      :sensitivity)
                         when (member key settings)
                           append (list key (getf settings key)))))
         (sections (loop for type in types
                         for section = (getf settings type)
                         when section collect (copy-list section)))
         (override (device-rule-for device-info settings)))
    (canonical-device-settings
     (apply #'merge-setting-plists (append (list shared) sections (list override))))))

(defun scroll-factor-factors (factor)
  "The horizontal and vertical multipliers of a SCROLL-FACTOR setting, two values.

FACTOR is a number, a plist with :HORIZONTAL and/or :VERTICAL, or NIL.  A missing axis
or a missing setting is 1.0, so a device rule that names only one axis does not change
the other one."
  (cond
    ((realp factor) (values (coerce factor 'double-float)
                            (coerce factor 'double-float)))
    ((and (listp factor) factor)
     (values (coerce (or (getf factor :horizontal) 1) 'double-float)
             (coerce (or (getf factor :vertical) 1) 'double-float)))
    (t (values 1d0 1d0))))

(defun scroll-factor-for-axis (settings axis)
  "The scroll multiplier SETTINGS asks for on AXIS, a double-float.

AXIS is :VERTICAL or :HORIZONTAL; anything else is unscaled.  This is the device's own
application-scroll factor, applied where libinput delivers the axis value rather than in
the compositor, so a per-device override follows the mouse or touchpad it names (D334)."
  (multiple-value-bind (horizontal vertical)
      (scroll-factor-factors (getf settings :scroll-factor))
    (case axis
      (:horizontal horizontal)
      (:vertical vertical)
      (t 1d0))))

(defun parse-custom-accel-numbers (text)
  "The numbers in TEXT, a whitespace-separated \"custom ...\" curve, or NIL on error."
  (handler-case
      (let ((parts (uiop:split-string (string-trim '(#\Space #\Tab #\Newline) text)
                                     :separator " ")))
        (when (and parts (string-equal (first parts) "custom"))
          (let ((numbers (loop for part in (rest parts)
                               unless (zerop (length part))
                                 collect (let ((*read-eval* nil)
                                               (*read-default-float-format* 'double-float))
                                           (multiple-value-bind (value position)
                                               (read-from-string part)
                                             (when (or (not (realp value))
                                                       (/= position (length part)))
                                               (return-from parse-custom-accel-numbers nil))
                                             (coerce value 'double-float))))))
            (when (>= (length numbers) 3) numbers))))
    (error () nil)))

(defun custom-accel-profile-p (profile)
  "Whether PROFILE names a custom acceleration curve."
  (or (and (consp profile) (eq (first profile) :custom))
      (and (stringp profile) (plusp (length profile))
           (string-equal (subseq profile 0 (min 6 (length profile))) "custom"))))

(defun custom-accel-points (profile)
  "Return PROFILE's custom step and point list as two values, or NIL when invalid.

Valid input is (:CUSTOM STEP P0 P1 ...) with at least two points and a positive step,
or the string syntax \"custom STEP P0 ...\".  The step is libinput's distance between
uniformly spaced points and the returned points are doubles in the same order."
  (let* ((values (cond
                   ((consp profile)
                    (when (eq (first profile) :custom)
                      (loop for value in (rest profile)
                            when (realp value) collect (coerce value 'double-float)
                            else do (return-from custom-accel-points nil))))
                   ((stringp profile) (parse-custom-accel-numbers profile))
                   (t nil)))
         (step (first values))
         (points (rest values)))
    (when (and (realp step) (plusp step) (>= (length points) 2)
               (every #'realp points))
      (values (coerce step 'double-float)
              (mapcar (lambda (point) (coerce point 'double-float)) points)))))

(defun accel-profile-mask (profile)
  "The libinput bit for PROFILE, a keyword or custom curve, or NIL for neither.

:FLAT and :ADAPTIVE are the two fixed profiles.  A custom curve is either
(:custom STEP P0 P1 ...) or the string \"custom STEP P0 P1 ...\"; both name
LIBINPUT_CONFIG_ACCEL_PROFILE_CUSTOM and are applied through libinput's accel config
object because that profile needs the points as well as the bit."
  (cond
    ((eq profile :flat) +accel-profile-flat+)
    ((eq profile :adaptive) +accel-profile-adaptive+)
    ((custom-accel-profile-p profile) +accel-profile-custom+)
    (t nil)))

(defun scroll-button-code (value)
  "The evdev button code for scroll-button VALUE, or NIL when VALUE is empty.

Accepts the rattoon keywords :MOUSE-LEFT, :MOUSE-RIGHT, :MOUSE-MIDDLE, :MOUSE-BACK and
:MOUSE-FORWARD, their short forms (:LEFT ...) and Umbriel's strings (\"MouseLeft\" ...),
so a configuration copied from either spelling reaches the same libinput button."
  (cond
    ((null value) nil)
    ((integerp value) value)
    (t
     (let ((name (string-downcase
                  (remove-if (lambda (character)
                               (member character '(#\- #\_)))
                             (cond ((stringp value) value)
                                   ((symbolp value) (symbol-name value))
                                   (t ""))))))
       (cond ((member name '("mouseleft" "left") :test #'string=) +mouse-left-button+)
             ((member name '("mouseright" "right") :test #'string=) +mouse-right-button+)
             ((member name '("mousemiddle" "middle") :test #'string=) +mouse-middle-button+)
             ((member name '("mouseback" "back" "side") :test #'string=) +mouse-back-button+)
             ((member name '("mouseforward" "forward" "extra") :test #'string=)
              +mouse-forward-button+)
             (t nil))))))

(defun device-pointer-caps (device)
  "What DEVICE can be configured with, as a plist.

The keys are the questions APPLY-DEVICE-POINTER-SETTINGS asks before it writes a
setting: which capabilities libinput reports, what the device can take, and the bit
masks of scroll methods, click methods and acceleration profiles it offers.  Reading
them here rather than at each setter keeps APPLY-DEVICE-POINTER-SETTINGS a decision
about values and not about capabilities.  DEVICE is only valid while the event that
carried it is alive."
  (list :gesture-p (plusp (%device-has-capability device +cap-gesture+))
        :natural-scroll-p (plusp (%device-has-natural-scroll device))
        :accel-available-p (plusp (%device-accel-is-available device))
        :accel-profiles (%device-accel-get-profiles device)
        :tap-fingers (max 0 (%device-tap-get-finger-count device))
        :left-handed-p (plusp (%device-left-handed-is-available device))
        :scroll-methods (%device-scroll-get-methods device)
        :click-methods (%device-click-get-methods device)
        :dwt-p (plusp (%device-dwt-is-available device))
        :calibration-p (plusp (%device-calibration-has-matrix device))))

(defun drag-lock-value (value)
  "The libinput drag-lock state for VALUE (:off, :timeout or :sticky)."
  (case value
    (:off +drag-lock-off+)
    (:timeout +drag-lock-timeout+)
    (:sticky +drag-lock-sticky+)
    (t +drag-lock-off+)))

(defun scroll-method-value (value)
  "The libinput scroll-method bit for VALUE (:two-finger, :edge or :none)."
  (case value
    (:two-finger +scroll-method-two-finger+)
    (:edge +scroll-method-edge+)
    (:none +scroll-method-none+)
    (t nil)))

(defun click-method-value (value)
  "The libinput click-method bit for VALUE (:button-areas, :clickfinger or :none)."
  (case value
    (:button-areas +click-method-button-areas+)
    (:clickfinger +click-method-clickfinger+)
    (:none +click-method-none+)
    (t nil)))

(defun apply-custom-accel-profile (device profile)
  "Apply PROFILE's custom acceleration curve to DEVICE; return true when applied.

libinput's custom profile is a configuration object rather than a single setter: the
points are a double array owned by the caller and the object is applied once and then
destroyed.  The fallback movement type carries the same curve for any movement libinput
does not classify more specifically, which is what a single user curve means (D334)."
  (multiple-value-bind (step points) (custom-accel-points profile)
    (when (and step points)
      (let ((config (%accel-create +accel-profile-custom+)))
        (when (and config (not (cffi:null-pointer-p config)))
          (let ((array (cffi:foreign-alloc :double :count (length points))))
            (unwind-protect
                 (progn
                   (loop for point in points
                         for index from 0
                         do (setf (cffi:mem-aref array :double index) point))
                   (let ((status (%accel-set-points config +accel-type-fallback+
                                                    step (length points) array)))
                     (when (zerop status)
                       (zerop (%device-accel-apply device config)))))
              (cffi:foreign-free array)
              (%accel-destroy config))))))))

(defun apply-calibration-matrix (device matrix)
  "Write the six-element calibration MATRIX to DEVICE; return true when written.

The C setter takes a pointer to six floats that must live for the call, so the array is
allocated here and freed on every exit.  The matrix is validated by the setter before
it reaches this function."
  (when (and (listp matrix) (= 6 (length matrix)) (every #'realp matrix))
    (let ((array (cffi:foreign-alloc :float :count 6)))
      (unwind-protect
           (progn
             (loop for value in matrix
                   for index from 0
                   do (setf (cffi:mem-aref array :float index)
                            (coerce value 'single-float)))
             (zerop (%device-calibration-set-matrix device array)))
        (cffi:foreign-free array)))))

(defun device-disabled-p (settings)
  "Whether SETTINGS explicitly asks for a device to be off with :ENABLED NIL."
  (and (member :enabled settings) (null (getf settings :enabled))))

(defun apply-device-pointer-settings (device caps settings)
  "Write SETTINGS to DEVICE, as far as CAPS says the device can take them.

SETTINGS is the effective plist for this device: the shared pointer keys, its type
section and any per-device override already merged by EFFECTIVE-DEVICE-SETTINGS.  A
setting the device does not have is skipped rather than reported -- a keyboard has no
acceleration, a mouse has no tap toggle -- and a profile is written only when the
device lists the bit, because asking for a profile a device does not offer is a request
libinput refuses.  SETTINGS with no keys writes the natural-scrolling default and
nothing else.  Returns true when a setting was written."
  (let ((written nil))
    ;; Send-events mode is both the enabled switch and libinput's own "ignore while an
    ;; external mouse is attached" bit, so the two keys combine into one mode.
    (when (or (member :enabled settings)
              (member :disable-on-external-mouse settings))
      (let* ((enabled (if (member :enabled settings)
                          (and (getf settings :enabled) t)
                          t))
             (on-external (and (member :disable-on-external-mouse settings)
                               (getf settings :disable-on-external-mouse)))
             (mode (cond ((not enabled) +send-events-disabled+)
                         (on-external +send-events-disabled-on-external-mouse+)
                         (t +send-events-enabled+))))
        (%device-send-events-set-mode device mode)
        (setf written t)))
    (when (getf caps :natural-scroll-p)
      (%device-set-natural-scroll
       device (if (natural-scroll-p settings (getf caps :gesture-p)) 1 0))
      (setf written t))
    (let ((tap-fingers (getf caps :tap-fingers)))
      (when (and (plusp tap-fingers) (member :tap settings))
        (%device-tap-set-enabled
         device (if (getf settings :tap) +tap-enabled+ +tap-disabled+))
        (setf written t))
      (when (and (plusp tap-fingers) (member :tap-and-drag settings))
        (%device-tap-set-drag-enabled
         device (if (getf settings :tap-and-drag) +drag-enabled+ +drag-disabled+))
        (setf written t))
      (when (and (plusp tap-fingers) (member :drag-lock settings))
        (%device-tap-set-drag-lock-enabled device
                                          (drag-lock-value (getf settings :drag-lock)))
        (setf written t))
      (when (and (plusp tap-fingers) (member :tap-button-map settings))
        (%device-tap-set-button-map
         device (case (getf settings :tap-button-map)
                  (:left-middle-right +tap-map-lmr+)
                  (t +tap-map-lrm+)))
        (setf written t)))
    (when (and (member :left-handed settings) (getf caps :left-handed-p))
      (%device-left-handed-set device (if (getf settings :left-handed) 1 0))
      (setf written t))
    (when (getf caps :accel-available-p)
      (let ((speed (getf settings :accel-speed))
            (profile (getf settings :accel-profile)))
        (when (numberp speed)
          (%device-accel-set-speed device (coerce speed 'double-float))
          (setf written t))
        (when profile
          (let ((mask (accel-profile-mask profile)))
            (cond
              ((and mask (plusp (logand mask (getf caps :accel-profiles))))
               (if (eq mask +accel-profile-custom+)
                   (when (apply-custom-accel-profile device profile)
                     (setf written t))
                   (progn
                     (%device-accel-set-profile device mask)
                     (setf written t)))))))))
    (let ((methods (or (getf caps :scroll-methods) 0)))
      (let ((method (and (member :scroll-method settings)
                         (scroll-method-value (getf settings :scroll-method)))))
        (when (and method (plusp (logand method methods)))
          (%device-scroll-set-method device method)
          (setf written t)))
      ;; A mouse names a scroll button rather than a scroll method; libinput only
      ;; scrolls by a held button when the method is ON_BUTTON_DOWN.  Naming a button
      ;; therefore selects that method unless the file named one itself (D334).
      (when (and (member :scroll-button settings)
                 (null (member :scroll-method settings))
                 (plusp (logand +scroll-method-on-button-down+ methods)))
        (%device-scroll-set-method device +scroll-method-on-button-down+)
        (setf written t))
      (when (member :scroll-button settings)
        (let ((code (scroll-button-code (getf settings :scroll-button))))
          (%device-scroll-set-button device (or code 0))
          (setf written t)))
      (when (and (member :scroll-button-lock settings)
                 (plusp (logand +scroll-method-on-button-down+ methods)))
        (%device-scroll-set-button-lock
         device (if (getf settings :scroll-button-lock)
                    +scroll-button-lock-on+ +scroll-button-lock-off+))
        (setf written t)))
    (when (and (member :click-method settings) (getf caps :click-methods))
      (let ((method (click-method-value (getf settings :click-method))))
        (when (and method (plusp (logand method (getf caps :click-methods))))
          (%device-click-set-method device method)
          (setf written t))))
    (when (and (member :disable-while-typing settings) (getf caps :dwt-p))
      (%device-dwt-set-enabled
       device (if (getf settings :disable-while-typing) 1 0))
      (setf written t))
    (when (and (member :calibration-matrix settings) (getf caps :calibration-p))
      (when (apply-calibration-matrix device (getf settings :calibration-matrix))
        (setf written t)))
    written))

(defun note-device-pointer (driver sysname device)
  "Keep a reference to DEVICE under SYSNAME and return it.

A device pointer from a DEVICE_ADDED event is valid only for that event, so a setting
written after the event is over needs a reference of the driver's own.  The reference is
given back by FORGET-DEVICE-POINTER, when the device is removed, or by RELEASE-DEVICE-
POINTERS, when the context closes.  A sysname already held keeps one reference, not two."
  (let ((previous (gethash sysname (input-driver-device-pointers driver))))
    (cond
      ((and previous (cffi:pointer-eq previous device)) previous)
      (t
       (when previous (%device-unref previous))
       (%device-ref device)
       (setf (gethash sysname (input-driver-device-pointers driver)) device)))))

(defun forget-device-pointer (driver sysname)
  "Give back DRIVER's reference to the device called SYSNAME, if it holds one."
  (multiple-value-bind (device present-p)
      (gethash sysname (input-driver-device-pointers driver))
    (when present-p
      (remhash sysname (input-driver-device-pointers driver))
      (%device-unref device))))

(defun release-device-pointers (driver)
  "Give back every device reference DRIVER holds, leaving the context to free them.

Called by CLOSE-INPUT before the context is unref'd, because a device may not be used
once libinput_unref has returned, and unref'ing our own reference first is what leaves
the context as the only owner."
  (maphash (lambda (sysname device)
             (declare (ignore sysname))
             (%device-unref device))
           (input-driver-device-pointers driver))
  (clrhash (input-driver-device-pointers driver)))

(defun apply-pointer-settings (driver)
  "Write DRIVER's compositor's pointer settings to every device it holds, and return how many.

This is the reload path: a device is configured when it arrives, and this is what reaches
the devices already open when a configuration names a different speed, profile, scroll
factor or per-device override.  Each device's effective settings are resolved from the
plist the compositor holds, so the override that names it reaches the device in the
person's hand rather than only the next one plugged in (D334).

In threaded mode the device pointers live on the input thread: the settings are sent as
one immutable command and the reload waits for its completion or error result instead of
writing libinput device state on main (D347)."
  (when (input-driver-threaded-p driver)
    (return-from apply-pointer-settings
      (funcall 'apply-threaded-pointer-settings driver)))
  (let ((settings (driver-pointer-settings driver))
        (applied 0))
    (maphash (lambda (sysname device)
               (let ((info (or (gethash sysname (input-driver-devices driver))
                               (list :sysname sysname :name "" :caps '()))))
                 (apply-device-pointer-settings
                  device (device-pointer-caps device)
                  (effective-device-settings info settings))
                 (incf applied)))
             (input-driver-device-pointers driver))
    applied))

(defun refresh-pointer-settings (compositor)
  "Write COMPOSITOR's pointer settings to every driver it opened, and return how many.

A compositor has one driver per input context, and a nested session or a test may have
none, so the count is the honest answer to \"did this reach a device\"."
  (let ((drivers 0))
    (maphash (lambda (id driver)
               (declare (ignore id))
               (when (eq compositor (input-driver-compositor driver))
                 (apply-pointer-settings driver)
                 (incf drivers)))
             *drivers*)
    drivers))

(defun set-pointer-settings (compositor settings)
  "Give COMPOSITOR's pointer devices SETTINGS and return COMPOSITOR.

SETTINGS is a plist whose keys are :ACCEL-SPEED, a number from -1 to 1 with zero the
device's own speed; :ACCEL-PROFILE, :FLAT or :ADAPTIVE; and :NATURAL-SCROLL, true or NIL.
A key that is absent leaves each device's own answer, which is how a session says nothing
about a setting it has no opinion on.  The settings are kept on the compositor because a
device that arrives later is configured from them, and they are written now to every
device already open, so a reload changes the mouse in the person's hand rather than only
the next one plugged in.  A device that cannot take a setting -- a keyboard has no
acceleration -- is skipped rather than reported.  NIL SETTINGS asks for every device's
own answer again."
  (setf (cf:compositor-pointer-settings compositor) (copy-list settings))
  (refresh-pointer-settings compositor)
  compositor)

(defun configure-device-with-settings (device info settings)
  "Apply the framework defaults and SETTINGS to DEVICE while its pointer is alive.

This is the worker-side half of CONFIGURE-DEVICE: it takes the settings plist as a
plain immutable snapshot instead of reading the compositor, so it can run on the
rattoon-input thread without touching main-owned policy state (D347)."
  (let ((effective (effective-device-settings info settings)))
    (when (plusp (%device-tap-get-finger-count device))
      (%device-tap-set-enabled device +tap-enabled+))
    (apply-device-pointer-settings device (device-pointer-caps device) effective)
    t))

(defun configure-device (driver device &optional info)
  "Apply the framework's defaults and the session's pointer settings to DEVICE.

INFO is the device description from the DEVICE_ADDED event, or NIL to read DEVICE's
description now.  Taps are enabled whenever the device supports them, which is
libinput's own default for touchpads; a configuration's :TAP NIL then turns them off
through APPLY-DEVICE-POINTER-SETTINGS.  Natural scrolling is the opposite call:
libinput defaults it off, and this turns it on only for devices that have gestures -- a
touchpad, where the finger is on the surface and the content moving with the finger is
what people expect.

A mouse wheel keeps libinput's default, because natural scrolling inverts a wheel's
direction too: with this enabled on a mouse, rolling the wheel away from you scrolls
the wrong way against every other compositor on the machine.  The default is therefore
a per-device question, answered by what the device can do, rather than one opinion
flipped for everybody.  A configuration may overrule both, which is what
APPLY-DEVICE-POINTER-SETTINGS adds here: a session that names a speed, a profile, a
scroll method or a per-device override gets it on the next device plugged in as well as
on the ones plugged in before the configuration was read.

libinput documents the finger count as the only honest way to know whether a device
supports tapping at all, and calling the setter on a device that does not is a call
with no effect rather than an error.  DEVICE is only valid while the DEVICE_ADDED
event that carried it is alive, which is why this runs from the event loop and not
later."
  (incf (input-driver-config-applied-count driver))
  (configure-device-with-settings device
                                   (or info (device-info device))
                                   (driver-pointer-settings driver)))

(defun note-device (driver plist)
  "Record a device's identity and return it."
  (setf (gethash (getf plist :sysname) (input-driver-devices driver)) plist)
  plist)

(defun tablet-axis-fields (raw)
  "The present tablet axis fields of RAW as a plist, ready for the sink.

Only axes RAW-CHANGED named are included: a value a device did not report is
omitted rather than sent as zero, because a zero pressure is a real value."
  (let ((fields '()))
    (dolist (axis (raw-event-changed raw))
      (case axis
        (:x
         (setf fields (append fields
                              (list :x (raw-event-absolute-x raw)
                                    :y (raw-event-absolute-y raw)))))
        (:pressure
         (setf fields (append fields (list :pressure (raw-event-pressure raw)))))
        (:distance
         (setf fields (append fields (list :distance (raw-event-distance raw)))))
        (:tilt
         (setf fields (append fields
                              (list :tilt-x (raw-event-tilt-x raw)
                                    :tilt-y (raw-event-tilt-y raw)))))
        (:rotation
         (setf fields (append fields (list :rotation (raw-event-rotation raw)))))
        (:slider
         (setf fields (append fields (list :slider (raw-event-slider raw)))))
        (:wheel
         (setf fields (append fields
                              (list :wheel-degrees (raw-event-wheel-degrees raw)
                                    :wheel-clicks (raw-event-wheel-clicks raw)))))))
    fields))

(defun tablet-tool-event-payload (raw)
  "The sink payload for a decoded tablet tool RAW event."
  (let ((base (list :time (raw-event-time raw)
                    :device (event-device-plist (raw-event-device raw))
                    :tool (raw-event-tool raw))))
    (case (raw-event-kind raw)
      (:tablet-tool-proximity
       (append base (list :event :proximity
                          :proximity (raw-event-proximity raw))
               (tablet-axis-fields raw)))
      (:tablet-tool-axis
       (append base (list :event :axis) (tablet-axis-fields raw)))
      (:tablet-tool-tip
       (append base (list :event :tip :tip (raw-event-tip raw))
               (tablet-axis-fields raw)))
      (:tablet-tool-button
       (append base (list :event :button
                          :button (raw-event-tool-button raw)
                          :button-state (raw-event-tool-button-state raw)))))))

(defun tablet-pad-event-payload (raw)
  "The sink payload for a decoded tablet pad RAW event."
  (let ((base (list :time (raw-event-time raw)
                    :device (event-device-plist (raw-event-device raw))
                    :mode (raw-event-pad-mode raw)
                    :mode-group (raw-event-pad-mode-group raw))))
    (case (raw-event-kind raw)
      (:tablet-pad-button
       (append base (list :event :button
                          :button (raw-event-pad-button raw)
                          :button-state (raw-event-pad-button-state raw))))
      (:tablet-pad-ring
       (append base (list :event :ring
                          :ring-number (raw-event-ring-number raw)
                          :ring-position (raw-event-ring-position raw)
                          :ring-source (raw-event-ring-source raw))))
      (:tablet-pad-strip
       (append base (list :event :strip
                          :strip-number (raw-event-strip-number raw)
                          :strip-position (raw-event-strip-position raw)
                          :strip-source (raw-event-strip-source raw))))
      (:tablet-pad-key
       (append base (list :event :key
                          :key (raw-event-pad-key raw)
                          :key-state (raw-event-pad-key-state raw))))
      (:tablet-pad-dial
       (append base (list :event :dial
                          :dial-number (raw-event-dial-number raw)
                          :dial-delta (raw-event-dial-delta raw)))))))

(defun apply-raw-event (driver raw)
  "Act on one decoded RAW event.

This is the whole policy of the module, in one CASE: a key becomes a keysym name
(the seat speaks keysym names, the device speaks evdev codes), a delta becomes a
position, a button becomes a name, a scroll value becomes an axis.  Everything it
calls is either arithmetic or DELIVER, which is why the unit tests can drive it with
a list and no hardware.  Each branch also counts into the driver, and an unlisted
kind only counts as ignored."
  (assert-input-main-thread driver 'apply-raw-event)
  (let ((kind (raw-event-kind raw))
        (coalesced (max 1 (raw-event-coalesced raw))))
    (incf (input-driver-event-count driver) coalesced)
    (case kind
      (:keyboard-key
       (incf (input-driver-key-count driver) coalesced)
       (let ((name (input:key-name-for-code
                    (raw-event-key raw)
                    (cf:compositor-effective-keymap
                     (input-driver-compositor driver)))))
         (if name
             (deliver driver :key (list :name name
                                        :code (raw-event-key raw)
                                        :state (raw-event-key-state raw)))
             (progn
               ;; A multimedia key, a keypad key, or a key the keymap does not
               ;; name.  Dropping it silently would make "nothing happened" and
               ;; "no such key" the same report, so it is counted and delivered.
               (incf (input-driver-unknown-key-count driver))
               (deliver driver :unknown-key (list :code (raw-event-key raw)))))))
      (:motion
       (incf (input-driver-motion-count driver) coalesced)
       (multiple-value-bind (x y)
           (if (raw-event-position-resolved-p raw)
               (progn
                 (setf (input-driver-pointer-x driver) (raw-event-position-x raw)
                       (input-driver-pointer-y driver) (raw-event-position-y raw))
                 (values (raw-event-position-x raw) (raw-event-position-y raw)))
               (accumulate-pointer driver (raw-event-dx raw) (raw-event-dy raw)))
         ;; The deltas travel beside the position so a compositor can pass the
         ;; unclipped motion to wp_relative_pointer_v1 and the constrained path
         ;; (D266, D267).
         (deliver driver :motion (list :x x :y y
                                       :dx (raw-event-dx raw)
                                       :dy (raw-event-dy raw)
                                       :dx-unaccel (raw-event-dx-unaccel raw)
                                       :dy-unaccel (raw-event-dy-unaccel raw)))))
      (:motion-absolute
       (incf (input-driver-motion-count driver) coalesced)
       (let ((x (if (raw-event-position-resolved-p raw)
                    (raw-event-position-x raw)
                    (clamp-coordinate (raw-event-absolute-x raw)
                                      (input-driver-width driver))))
             (y (if (raw-event-position-resolved-p raw)
                    (raw-event-position-y raw)
                    (clamp-coordinate (raw-event-absolute-y raw)
                                      (input-driver-height driver)))))
         (setf (input-driver-pointer-x driver) x
               (input-driver-pointer-y driver) y)
         (deliver driver :motion (list :x x :y y :dx 0d0 :dy 0d0
                                       :dx-unaccel 0d0 :dy-unaccel 0d0))))
      (:button
       (incf (input-driver-button-count driver) coalesced)
       (deliver driver :button (list :button (button-name (raw-event-button raw))
                                     :code (raw-event-button raw)
                                     :state (raw-event-button-state raw))))
      ((:scroll-wheel :scroll-finger :scroll-continuous)
       (incf (input-driver-axis-count driver) coalesced)
       (let* ((info (event-device-plist (raw-event-device raw)))
              (settings (and info
                             (effective-device-settings
                              info (driver-pointer-settings driver))))
              (factor (if settings
                          (scroll-factor-for-axis settings (raw-event-axis raw))
                          1d0))
              (payload (list :axis (raw-event-axis raw)
                             :value (* (raw-event-value raw) factor)
                             :source kind)))
         (when info (setf (getf payload :device) info))
         (deliver driver :axis payload)))
      ((:gesture-swipe-begin :gesture-pinch-begin :gesture-hold-begin)
       (incf (input-driver-gesture-count driver) coalesced)
       (deliver driver :gesture
                (list :gesture (gesture-of-event-kind kind)
                      :phase :begin
                      :time (raw-event-time raw)
                      :fingers (raw-event-fingers raw))))
      ((:gesture-swipe-update :gesture-pinch-update)
       (incf (input-driver-gesture-count driver) coalesced)
       (let ((gesture (gesture-of-event-kind kind)))
         (deliver driver :gesture
                  (append (list :gesture gesture
                                :phase :update
                                :time (raw-event-time raw)
                                :fingers (raw-event-fingers raw)
                                :dx (raw-event-dx raw)
                                :dy (raw-event-dy raw))
                          (when (eq gesture :pinch)
                            (list :scale (raw-event-scale raw)
                                  :rotation (raw-event-rotation raw)))))))
      ((:gesture-swipe-end :gesture-pinch-end :gesture-hold-end)
       (incf (input-driver-gesture-count driver) coalesced)
       (deliver driver :gesture
                (list :gesture (gesture-of-event-kind kind)
                      :phase :end
                      :time (raw-event-time raw)
                      :fingers (raw-event-fingers raw)
                      :cancelled (raw-event-cancelled raw))))
      (:touch-down
       (incf (input-driver-touch-count driver) coalesced)
       (deliver driver :touch-down
                (append (list :time (raw-event-time raw)
                              :id (raw-event-touch-id raw)
                              :x (raw-event-absolute-x raw)
                              :y (raw-event-absolute-y raw))
                        (let ((device (event-device-plist (raw-event-device raw))))
                          (when device (list :device device))))))
      (:touch-motion
       (incf (input-driver-touch-count driver) coalesced)
       (deliver driver :touch-motion
                (append (list :time (raw-event-time raw)
                              :id (raw-event-touch-id raw)
                              :x (raw-event-absolute-x raw)
                              :y (raw-event-absolute-y raw))
                        (let ((device (event-device-plist (raw-event-device raw))))
                          (when device (list :device device))))))
      ((:touch-up :touch-cancel)
       (incf (input-driver-touch-count driver) coalesced)
       (deliver driver kind
                (append (list :time (raw-event-time raw)
                              :id (raw-event-touch-id raw))
                        (let ((device (event-device-plist (raw-event-device raw))))
                          (when device (list :device device))))))
      (:touch-frame
       (incf (input-driver-touch-count driver) coalesced)
       (deliver driver :touch-frame
                (append (list :time (raw-event-time raw))
                        (let ((device (event-device-plist (raw-event-device raw))))
                          (when device (list :device device))))))
      ((:tablet-tool-axis :tablet-tool-proximity :tablet-tool-tip
        :tablet-tool-button)
       (incf (input-driver-tablet-tool-count driver) coalesced)
       (deliver driver :tablet-tool (tablet-tool-event-payload raw)))
      ((:tablet-pad-button :tablet-pad-ring :tablet-pad-strip
        :tablet-pad-key :tablet-pad-dial)
       (incf (input-driver-tablet-pad-count driver) coalesced)
       (deliver driver :tablet-pad (tablet-pad-event-payload raw)))
      (:device-added
       (incf (input-driver-device-added-count driver) coalesced)
       (when (raw-event-device-configured-p raw)
         (incf (input-driver-config-applied-count driver) coalesced))
       (deliver driver :device-added
                (note-device driver (event-device-plist (raw-event-device raw)))))
      (:device-removed
       (incf (input-driver-device-removed-count driver) coalesced)
       (let ((plist (event-device-plist (raw-event-device raw))))
         (remhash (getf plist :sysname) (input-driver-devices driver))
         (deliver driver :device-removed plist)))
      (t
       (incf (input-driver-ignored-count driver))
       nil))))

;;; ---------------------------------------------------------------------------
;;; Reading events out of C
;;; ---------------------------------------------------------------------------
;;
;; A libinput event pointer is valid only between libinput_get_event and
;; libinput_event_destroy, so every field this module keeps is copied out here and
;; the pointer is gone by the time policy sees the event.

(defun read-tablet-tool-axes (source raw tool-event tool-info proximity-p)
  "Read the tablet tool axes present on TOOL-EVENT into RAW.

PROXIMITY-P says the event is a proximity event, whose documentation says every
axis carries its current value; otherwise only axes whose has_changed predicate
is true are read, because the getters of an unchanged axis are not meaningful.
X and Y are transformed into the driver's output size, while pressure and
distance stay libinput's normalized doubles for the framework to scale to the
protocol's 0..65535.  Sets RAW-EVENT-CHANGED and returns RAW."
  (let ((caps (getf tool-info :capabilities))
        (changed '()))
    (flet ((read-x-y ()
             (when (or proximity-p
                       (plusp (%tablet-tool-x-has-changed tool-event))
                       (plusp (%tablet-tool-y-has-changed tool-event)))
               (setf (raw-event-absolute-x raw)
                     (%tablet-tool-get-x tool-event
                                         (max 1 (event-source-width source)))
                     (raw-event-absolute-y raw)
                     (%tablet-tool-get-y tool-event
                                         (max 1 (event-source-height source))))
               (push :x changed))))
      (read-x-y)
      (when (and (member :pressure caps)
                 (or proximity-p
                     (plusp (%tablet-tool-pressure-has-changed tool-event))))
        (push :pressure changed)
        (setf (raw-event-pressure raw) (%tablet-tool-get-pressure tool-event)))
      (when (and (member :distance caps)
                 (or proximity-p
                     (plusp (%tablet-tool-distance-has-changed tool-event))))
        (push :distance changed)
        (setf (raw-event-distance raw) (%tablet-tool-get-distance tool-event)))
      (when (and (member :tilt caps)
                 (or proximity-p
                     (plusp (%tablet-tool-tilt-x-has-changed tool-event))
                     (plusp (%tablet-tool-tilt-y-has-changed tool-event))))
        (push :tilt changed)
        (setf (raw-event-tilt-x raw) (%tablet-tool-get-tilt-x tool-event)
              (raw-event-tilt-y raw) (%tablet-tool-get-tilt-y tool-event)))
      (when (and (member :rotation caps)
                 (or proximity-p
                     (plusp (%tablet-tool-rotation-has-changed tool-event))))
        (push :rotation changed)
        (setf (raw-event-rotation raw) (%tablet-tool-get-rotation tool-event)))
      (when (and (member :slider caps)
                 (or proximity-p
                     (plusp (%tablet-tool-slider-has-changed tool-event))))
        (push :slider changed)
        (setf (raw-event-slider raw) (%tablet-tool-get-slider tool-event)))
      (when (and (member :wheel caps)
                 (or proximity-p
                     (plusp (%tablet-tool-wheel-has-changed tool-event))))
        (push :wheel changed)
        (setf (raw-event-wheel-degrees raw)
              (%tablet-tool-get-wheel-delta tool-event)
              (raw-event-wheel-clicks raw)
              (%tablet-tool-get-wheel-clicks tool-event))))
    (setf (raw-event-changed raw) (nreverse changed))
    raw))

(defun read-event-device-info (driver event)
  "The device description for EVENT's device, or NIL when the event has none.

The device pointer on an event is only valid until the event dies, so the cached
description from DEVICE_ADDED is preferred; a cached entry is what lets a pointer axis
or touch event remember which device produced it without querying libinput for every
event.  Falls back to reading the device when no DEVICE_ADDED was seen (a synthetic
event pointer in a test, or a device that was already present at context start)."
  (let ((device (%event-get-device event)))
    (when (and device (not (cffi:null-pointer-p device)))
      (let ((sysname (%device-get-sysname device)))
        (labels ((fresh ()
                   (let ((info (device-info device)))
                     (if (event-source-device-snapshot-p driver)
                         (input-device-snapshot-from-plist info)
                         info))))
          (if (or (null sysname) (cffi:null-pointer-p sysname))
              (fresh)
              (let ((name (cffi:foreign-string-to-lisp sysname)))
                (or (gethash name (event-source-devices driver))
                    (fresh)))))))))

(defun source-device-description (source event)
  "EVENT's device description as SOURCE's representation (plist or snapshot)."
  (let ((info (device-info (%event-get-device event))))
    (if (event-source-device-snapshot-p source)
        (input-device-snapshot-from-plist info)
        info)))

(defun read-event-into (raw source event type)
  "Fill RAW with the libinput event pointer EVENT of TYPE and return RAW, or NIL.

The fields are read into RAW while EVENT is alive; no libinput pointer is kept.
The input thread reuses preallocated RAW slots from its batch ring, so this is the
allocation-free decode seam it calls (D347)."
  (let ((kind (event-kind type)))
    (when kind
      (reset-raw-event raw type kind)
      (let ((raw (identity raw)))
        ;; A scroll or touch event needs its device for an effective scroll factor or
        ;; map-to-output policy; the description is read once here while the event's
        ;; device pointer is alive (D334).
        (setf (raw-event-device raw) (read-event-device-info source event))
        (case kind
          (:keyboard-key
           (setf (raw-event-key raw) (%keyboard-get-key event)
                 (raw-event-key-state raw) (key-state-keyword (%keyboard-get-key-state event))))
          (:motion
           (setf (raw-event-dx raw) (%pointer-get-dx event)
                 (raw-event-dy raw) (%pointer-get-dy event)
                 (raw-event-dx-unaccel raw) (%pointer-get-dx-unaccelerated event)
                 (raw-event-dy-unaccel raw) (%pointer-get-dy-unaccelerated event)))
          (:motion-absolute
           (setf (raw-event-absolute-x raw)
                 (%pointer-get-absolute-x event (max 1 (event-source-width source)))
                 (raw-event-absolute-y raw)
                 (%pointer-get-absolute-y event (max 1 (event-source-height source)))))
          (:button
           (setf (raw-event-button raw) (%pointer-get-button event)
                 (raw-event-button-state raw)
                 (button-state-keyword (%pointer-get-button-state event))))
          ((:scroll-wheel :scroll-finger :scroll-continuous)
           ;; A scroll event carries one axis per event, and the axis with no value
           ;; must not be read: libinput's header requires HAS_AXIS first, and
           ;; reading an unset axis is a client bug it logs.  HORIZONTAL when it is
           ;; the only axis set, vertical otherwise.
           (let ((horizontal-p (plusp (%pointer-has-axis event +axis-horizontal+)))
                 (vertical-p (plusp (%pointer-has-axis event +axis-vertical+))))
             (cond
               ((and horizontal-p (not vertical-p))
                (setf (raw-event-axis raw) :horizontal
                      (raw-event-value raw) (%pointer-get-scroll-value
                                            event +axis-horizontal+)))
               (t
                (setf (raw-event-axis raw) :vertical
                      (raw-event-value raw)
                      (if vertical-p
                          (%pointer-get-scroll-value event +axis-vertical+)
                          0d0))))))
          ((:gesture-swipe-begin :gesture-swipe-update :gesture-swipe-end
            :gesture-pinch-begin :gesture-pinch-update :gesture-pinch-end
            :gesture-hold-begin :gesture-hold-end)
           (let ((gesture (%get-gesture-event event)))
             (setf (raw-event-time raw) (%gesture-get-time gesture)
                   (raw-event-fingers raw) (%gesture-get-finger-count gesture))
             (case kind
               ((:gesture-swipe-update :gesture-pinch-update)
                (setf (raw-event-dx raw) (%gesture-get-dx gesture)
                      (raw-event-dy raw) (%gesture-get-dy gesture))
                (when (eq kind :gesture-pinch-update)
                  (setf (raw-event-scale raw) (%gesture-get-scale gesture)
                        (raw-event-rotation raw) (%gesture-get-angle-delta gesture))))
               ((:gesture-swipe-end :gesture-pinch-end :gesture-hold-end)
                (setf (raw-event-cancelled raw)
                      (plusp (%gesture-get-cancelled gesture)))))))
          ((:tablet-tool-axis :tablet-tool-proximity :tablet-tool-tip
            :tablet-tool-button)
           (let* ((tool-event (%get-tablet-tool-event event))
                  (tool-info (tablet-tool-info (%tablet-tool-get-tool tool-event))))
             (setf (raw-event-time raw) (%tablet-tool-get-time tool-event)
                   (raw-event-device raw) (source-device-description source event)
                   (raw-event-tool raw) tool-info)
             (case kind
               (:tablet-tool-proximity
                (setf (raw-event-proximity raw)
                      (if (plusp (%tablet-tool-get-proximity tool-event))
                          :in :out))
                (when (eq (raw-event-proximity raw) :in)
                  (read-tablet-tool-axes source raw tool-event tool-info t)))
               (:tablet-tool-axis
                (read-tablet-tool-axes source raw tool-event tool-info nil))
               (:tablet-tool-tip
                (setf (raw-event-tip raw)
                      (if (plusp (%tablet-tool-get-tip tool-event))
                          :down :up))
                (read-tablet-tool-axes source raw tool-event tool-info nil))
               (:tablet-tool-button
                (setf (raw-event-tool-button raw)
                      (%tablet-tool-get-button tool-event)
                      (raw-event-tool-button-state raw)
                      (button-state-keyword
                       (%tablet-tool-get-button-state tool-event)))))))
          ((:touch-down :touch-up :touch-motion :touch-cancel :touch-frame)
           (let ((touch-event (%get-touch-event event)))
             (setf (raw-event-time raw) (%touch-get-time touch-event))
             (unless (eq kind :touch-frame)
               (let ((seat-slot (%touch-get-seat-slot touch-event)))
                 (setf (raw-event-touch-id raw)
                       (if (minusp seat-slot)
                           (max 0 (%touch-get-slot touch-event))
                           seat-slot)))
               (when (member kind '(:touch-down :touch-motion))
                 (setf (raw-event-absolute-x raw)
                       (%touch-get-x touch-event
                                     (max 1 (event-source-width source)))
                       (raw-event-absolute-y raw)
                       (%touch-get-y touch-event
                                     (max 1 (event-source-height source))))))))
          ((:tablet-pad-button :tablet-pad-ring :tablet-pad-strip
            :tablet-pad-key :tablet-pad-dial)
           (let* ((pad-event (%get-tablet-pad-event event))
                  (group (%pad-get-mode-group pad-event)))
             (setf (raw-event-time raw) (%pad-get-time pad-event)
                   (raw-event-device raw) (source-device-description source event)
                   (raw-event-pad-mode raw) (%pad-get-mode pad-event)
                   (raw-event-pad-mode-group raw)
                   (if (or (null group) (cffi:null-pointer-p group))
                       0
                       (%mode-group-get-index group)))
             (case kind
               (:tablet-pad-button
                (setf (raw-event-pad-button raw)
                      (%pad-get-button-number pad-event)
                      (raw-event-pad-button-state raw)
                      (button-state-keyword (%pad-get-button-state pad-event))))
               (:tablet-pad-ring
                (setf (raw-event-ring-number raw)
                      (%pad-get-ring-number pad-event)
                      (raw-event-ring-position raw)
                      (%pad-get-ring-position pad-event)
                      (raw-event-ring-source raw)
                      (tablet-pad-source-keyword
                       (%pad-get-ring-source pad-event))))
               (:tablet-pad-strip
                (setf (raw-event-strip-number raw)
                      (%pad-get-strip-number pad-event)
                      (raw-event-strip-position raw)
                      (%pad-get-strip-position pad-event)
                      (raw-event-strip-source raw)
                      (tablet-pad-source-keyword
                       (%pad-get-strip-source pad-event))))
               (:tablet-pad-key
                (setf (raw-event-pad-key raw) (%pad-get-key pad-event)
                      (raw-event-pad-key-state raw)
                      (key-state-keyword (%pad-get-key-state pad-event))))
               (:tablet-pad-dial
                (setf (raw-event-dial-number raw)
                      (%pad-get-dial-number pad-event)
                      (raw-event-dial-delta raw)
                      (%pad-get-dial-delta pad-event))))))
          ((:device-added :device-removed)
           (setf (raw-event-device raw)
                 (source-device-description source event))))
        raw))))

(defun read-event (driver event type)
  "Translate the libinput event pointer EVENT of TYPE into a RAW-EVENT, or NIL.

NIL means TYPE is not one this module decodes.  The pointer's fields are read here,
not later: libinput owns the event until it is destroyed."
  (let ((kind (event-kind type)))
    (when kind
      (read-event-into (make-raw-event :type type :kind kind) driver event type))))

(defun handle-event (driver event)
  "Decode and act on one libinput event pointer, destroying nothing.

DEVICE_ADDED is the one kind with work of its own: the device is kept by a reference and
its defaults are applied while the pointer is alive, then the event goes to APPLY-RAW-EVENT
like any other.  A removed device is forgotten first, so a sysname a later device reuses is
configured afresh.  An undecoded type is counted as ignored."
  (let* ((type (%event-get-type event))
         (kind (event-kind type)))
    (cond
      ((eq kind :device-added)
       (let* ((device (%event-get-device event))
              (info (device-info device)))
         (note-device-pointer driver (getf info :sysname) device)
         (configure-device driver device info)
         (apply-raw-event driver (make-raw-event
                                  :type type :kind :device-added
                                  :device info))))
      ((eq kind :device-removed)
       (let ((info (device-info (%event-get-device event))))
         (forget-device-pointer driver (getf info :sysname))
         (apply-raw-event driver (make-raw-event
                                  :type type :kind :device-removed
                                  :device info))))
      (t
       (let ((raw (read-event driver event type)))
         (when raw (apply-raw-event driver raw))
         (unless raw (incf (input-driver-ignored-count driver))))))))

(defun poll-input (driver)
  "Dispatch once and drain DRIVER's queue, returning the number of events handled.

Returns 0 without dispatching while the driver is suspended.  Signals INPUT-ERROR
when libinput_dispatch reports a failure.

In threaded mode main cannot dispatch the worker's context: this drains and applies
whatever batches the worker has already posted and returns that count.

Every event libinput_get_event returns has to be destroyed, including the ones this
module ignores, so the destroy sits in an UNWIND-PROTECT around the handler and not
after it."
  (when (input-driver-threaded-p driver)
    (return-from poll-input (funcall 'drain-threaded-input driver)))
  (when (input-driver-suspended-p driver)
    (return-from poll-input 0))
  (let ((context (input-driver-context driver)))
    (when (minusp (%dispatch context))
      (error 'input-error :operation "dispatch" :detail (ffi:errno)))
    (loop for count from 0
          for event = (%get-event context)
          when (cffi:null-pointer-p event)
            do (return count)
          do (unwind-protect (handle-event driver event)
               (%event-destroy event)))))

;;; ---------------------------------------------------------------------------
;;; Creating and destroying a driver
;;; ---------------------------------------------------------------------------

(defun make-udev ()
  "A udev context, loading libudev on first use.

Signals INPUT-ERROR when libudev is absent or udev_new fails."
  (handler-case (cffi:use-foreign-library libudev)
    (error (condition)
      (error 'input-error :operation "load-libudev" :detail (princ-to-string condition))))
  (let ((udev (%udev-new)))
    (when (cffi:null-pointer-p udev)
      (error 'input-error :operation "udev-new"))
    udev))

(defun make-input-driver (&key compositor sink (width 0) (height 0) session
                                   threads broker-timeout)
  "An unopened driver; OPEN-INPUT is what gives it a libinput context.

COMPOSITOR is kept for the reactor lookup in CLOSE-INPUT, SINK defaults to a function
that ignores every event, WIDTH and HEIGHT are the output the pointer is clamped to
in device pixels, and SESSION is the cf.session:session to open devices through, or
NIL to open them directly.  THREADS true asks for the rattoon-input worker (D347);
the default is the unchanged single-thread path.  BROKER-TIMEOUT bounds the worker's
wait for a libseat open/close reply from main.  Returns the driver, already registered
for the interface callbacks."
  (let ((driver (make-instance 'input-driver
                               :id (incf *next-driver-id*)
                               :compositor compositor
                               :sink (or sink (constantly nil))
                               :width width
                               :height height
                               :session session
                               :threads (and threads t)
                               :broker-timeout (or broker-timeout 5.0))))
    (setf (slot-value driver 'main-thread) (bordeaux-threads:current-thread))
    (unless (input-driver-threaded-p driver)
      (setf (input-driver-interface driver) (%interface)))
    (register-driver driver)
    driver))

(defun open-input (driver &key (seat-name "seat0") (udev t))
  "Create DRIVER's context: a udev context assigned to SEAT-NAME, or a path context.

SEAT-NAME defaults to the string seat0 and is used only when UDEV is true, which is
its default.  UDEV NIL asks for a path context instead: no hotplug and no seat, with
devices added by name using ADD-INPUT-DEVICE, which is what a compositor on a machine
without udev can still run on.  In threaded mode the context is created and owned by
the rattoon-input worker; main only receives its descriptor and acknowledgement.
Returns DRIVER; signals INPUT-ERROR when the context cannot be created or the seat
cannot be assigned."
  (when (input-driver-threaded-p driver)
    (return-from open-input
      (funcall 'open-threaded-input driver :seat-name seat-name :udev udev)))
  (let ((context (if udev
                     (progn
                       (setf (input-driver-udev driver) (make-udev))
                       (%udev-create-context (input-driver-interface driver)
                                             (%driver-userdata driver)
                                             (input-driver-udev driver)))
                     (%path-create-context (input-driver-interface driver)
                                           (%driver-userdata driver)))))
    (when (cffi:null-pointer-p context)
      (error 'input-error :operation "create-context"))
    (setf (input-driver-context driver) context)
    (when udev
      (when (minusp (%udev-assign-seat context seat-name))
        (error 'input-error :operation "assign-seat" :detail seat-name)))
    driver))

(defun input-driver-open-count (driver)
  "How many descriptors libinput currently holds for DRIVER.

A function rather than a slot: the map is the truth, and a counter beside it is one
more thing that can disagree with it after a failed close."
  (hash-table-count (input-driver-open-fds driver)))

(defun add-input-device (driver path)
  "Add the device at PATH to DRIVER and return its pointer, or NIL.

Path contexts only.  A device that cannot be opened is NIL rather than an error:
libinput logs the errno, and a caller enumerating /dev/input must be able to skip a
node that somebody else holds."
  (if (input-driver-threaded-p driver)
      (funcall 'add-threaded-input-device driver path)
      (%path-add-device (input-driver-context driver) path)))

;; The descriptor to poll for events.  Only valid after OPEN-INPUT, which is when
;; the context exists.  In threaded mode main reads the descriptor the worker
;; reported; it is not polled by main.
(defun input-fd (driver)
  (if (input-driver-threaded-p driver)
      (input-driver-worker-fd driver)
      (%get-fd (input-driver-context driver))))

(defun suspend-input (driver)
  "Stop reading, as a VT switch away does; RESUME-INPUT is what starts it again.

The flag in the driver is what makes the call idempotent, and POLL-INPUT returns 0
without dispatching while it is set.  In threaded mode the worker parks its polling
and libinput_suspend closes the devices through the broker before main acknowledges
the VT disable (D347).  Returns true."
  (if (input-driver-threaded-p driver)
      (funcall 'suspend-threaded-input driver)
      (progn
        (unless (input-driver-suspended-p driver)
          (%suspend (input-driver-context driver))
          (setf (input-driver-suspended-p driver) t))
        t)))

(defun resume-input (driver)
  "Start reading again after SUSPEND-INPUT, reopening the devices through the seat.

The flag in the driver is what makes the call idempotent.  In threaded mode the
worker resumes libinput and opens its devices through the broker while main services
the requests.  Returns true."
  (if (input-driver-threaded-p driver)
      (funcall 'resume-threaded-input driver)
      (progn
        (when (input-driver-suspended-p driver)
          (%resume (input-driver-context driver))
          (setf (input-driver-suspended-p driver) nil))
        t)))

(defun watch-seat-availability (driver)
  "Park DRIVER across every disable of the seat its devices come from; return DRIVER.

A VT switch closes every descriptor the seat handed out, and it does that before any
compositor is told (cf.session: the devices are closed, the disable acknowledged, and
only then the hooks run).  A driver that is not suspended across that moment is a
driver whose devices were closed underneath it: libinput still believes it holds them,
still has them in its event loop, and nothing ever opens them again -- the pointer and
the keyboard are dead for the rest of the session, and since the compositor holds the
kernel's console keys through those same devices, so is the way out of it.  Resuming
once the seat is enabled is the other half: libinput opens the devices again through
the seat, which is the only thing that can give them back.

The framework wires this, and not every compositor that opens input through a seat,
because the framework is what knows the descriptors came from one: a compositor that
has to remember the pair is a compositor that has no input after its first VT switch.
The hook list is per seat and the pair is idempotent, so a driver that was suspended
by hand (RESUME-HARDWARE around a sleep) is unaffected.  A driver opened without a
seat has no availability to watch and is left alone.  Returns DRIVER."
  (let ((seat (input-driver-session driver)))
    (when seat
      (setf (input-driver-seat-enable-hook driver)
            (lambda (session)
              (declare (ignore session))
              (resume-input driver)))
      (if (input-driver-threaded-p driver)
          ;; Threaded input must stop polling and close libinput's devices through
          ;; the broker while the seat still holds them, before libseat revokes the
          ;; descriptors, so it parks on the pre-disable hook (D347).
          (setf (input-driver-seat-pre-disable-hook driver)
                (lambda (session)
                  (declare (ignore session))
                  (suspend-input driver)))
          (setf (input-driver-seat-disable-hook driver)
                (lambda (session)
                  (declare (ignore session))
                  (suspend-input driver))))
      (if (input-driver-threaded-p driver)
          (session:add-session-pre-disable-hook
           seat (input-driver-seat-pre-disable-hook driver))
          (session:add-session-disable-hook
           seat (input-driver-seat-disable-hook driver)))
      (session:add-session-enable-hook seat (input-driver-seat-enable-hook driver)))
    driver))

(defun close-input (driver)
  "Remove the reactor source, destroy the context, unref udev, forget the driver.

libinput_unref hands back every device it still holds through close_restricted, so
most entries leave the descriptor map there.  The loop below covers what a seat left
behind when it was disabled mid-close; close_session_device is idempotent, and the
map is emptied at the end either way.  In threaded mode the worker frees the context
on its own thread while main keeps servicing the broker replies.  Returns true."
  (when (input-driver-threaded-p driver)
    (return-from close-input (funcall 'close-threaded-input driver)))
  (when (input-driver-source driver)
    (handler-case (reactor:remove-source
                   (srv:display-reactor (cf:compositor-display (input-driver-compositor driver)))
                   (input-driver-source driver))
      (error () nil))
    (setf (input-driver-source driver) nil))
  ;; Our own references go back before the context does: a device may not be touched once
  ;; libinput_unref has returned, and unref'ing them first leaves the context the only
  ;; owner of what it is about to free.
  (release-device-pointers driver)
  (unless (cffi:null-pointer-p (input-driver-context driver))
    (%unref (input-driver-context driver))
    (setf (input-driver-context driver) (cffi:null-pointer)))
  (unless (cffi:null-pointer-p (input-driver-interface driver))
    (cffi:foreign-free (input-driver-interface driver))
    (setf (input-driver-interface driver) (cffi:null-pointer)))
  ;; The seat's hooks go with the context: an enable after this would resume a libinput
  ;; context that no longer exists, and a resume that runs after the context was freed
  ;; is a null pointer rather than a quiet no-op.
  (let ((seat (input-driver-session driver)))
    (when seat
      (when (input-driver-seat-enable-hook driver)
        (session:remove-session-enable-hook seat (input-driver-seat-enable-hook driver)))
      (when (input-driver-seat-disable-hook driver)
        (session:remove-session-disable-hook seat
                                            (input-driver-seat-disable-hook driver)))
      (when (input-driver-seat-pre-disable-hook driver)
        (session:remove-session-pre-disable-hook
         seat (input-driver-seat-pre-disable-hook driver))))
    (setf (input-driver-seat-enable-hook driver) nil
          (input-driver-seat-disable-hook driver) nil
          (input-driver-seat-pre-disable-hook driver) nil))
  ;; libinput handed back the descriptors it opened; anything left belongs to a seat
  ;; that was disabled mid-close, and close_session_device is idempotent.
  (when (input-driver-session driver)
    (maphash (lambda (fd owner) (declare (ignore fd))
               (unless (eq owner t)
                 (session:close-session-device (input-driver-session driver) owner)))
             (input-driver-open-fds driver)))
  (clrhash (input-driver-open-fds driver))
  (unless (cffi:null-pointer-p (input-driver-udev driver))
    (%udev-unref (input-driver-udev driver))
    (setf (input-driver-udev driver) (cffi:null-pointer)))
  (unregister-driver driver)
  (clrhash (input-driver-devices driver))
  t)

;;; ---------------------------------------------------------------------------
;;; The compositor's sink
;;; ---------------------------------------------------------------------------

(defun compositor-sink (compositor)
  "The sink that feeds COMPOSITOR's seat, which is what a backend's events are for.

Returns a function of (kind payload) that answers :KEY, :MOTION, :BUTTON, :AXIS,
:GESTURE, :DEVICE-ADDED, :DEVICE-REMOVED, :TABLET-TOOL and :TABLET-PAD and ignores
every other kind.  The calls are the ones the nested backend and the test harnesses
use (INJECT-KEY and friends), so a key from a real keyboard takes exactly the path a
key from a test does: through the keybindings, the grabs and the switcher before the
focused client, and a tablet event takes the path a tablet from a test does."
  (lambda (kind payload)
    (macrolet ((field (key) `(getf payload ,key)))
      (case kind
        (:key (cf:inject-key compositor (field :name) (field :state)
                            :code (field :code)))
        (:motion (cf:inject-pointer-motion compositor (field :x) (field :y)
                                            :dx (field :dx) :dy (field :dy)
                                            :dx-unaccel (field :dx-unaccel)
                                            :dy-unaccel (field :dy-unaccel)))
        (:button (cf:inject-pointer-button compositor (field :button) (field :state)))
        (:axis (cf:inject-pointer-axis compositor (field :axis) (field :value)
                                    :source (field :source)))
        (:gesture (cf:inject-pointer-gesture
                   compositor (field :gesture) (field :phase)
                   :time (field :time)
                   :fingers (or (field :fingers) 3)
                   :dx (or (field :dx) 0d0) :dy (or (field :dy) 0d0)
                   :scale (or (field :scale) 1d0)
                   :rotation (or (field :rotation) 0d0)
                   :cancelled (field :cancelled)))
        (:device-added
         ;; A physical keyboard appearing is the moment the initial Num Lock state
         ;; can be settled, unless a keyboard section already did it (D333).
         (when (member :keyboard (field :caps))
           (cf:note-keyboard-device compositor))
         (cf:handle-tablet-input compositor kind payload))
        (:device-removed (cf:handle-tablet-input compositor kind payload))
        ((:tablet-tool :tablet-pad)
         (cf:handle-tablet-input compositor kind payload))
        ((:touch-down :touch-motion :touch-up :touch-frame :touch-cancel)
         (cf:handle-touch-input compositor kind payload))
        (t nil)))))

(defun start-input (compositor &key (seat-name "seat0") (udev t) session sink threads)
  "Create a driver for COMPOSITOR, open it, and watch its descriptor in the reactor.

SEAT-NAME defaults to the string seat0 and UDEV to true, and both are passed to
OPEN-INPUT.  SESSION, when given, is a cf.session:session and devices are opened
through it, in which case the driver is also parked across the seat's disables and
resumed after its enables (WATCH-SEAT-AVAILABILITY): a VT switch that took the devices
away and never gave them back is a session with no pointer and no keyboard, and it is
not something a compositor should have to remember to arrange.  Without a session the
devices are opened directly, which needs read access to the device nodes, and there is
no seat to watch.  SINK defaults to COMPOSITOR-SINK, and the output size is
COMPOSITOR's own, in device pixels.  Returns the driver; STOP-INPUT is its undo."
  (let* ((reactor (srv:display-reactor (cf:compositor-display compositor)))
         (driver (make-input-driver :compositor compositor
                                    :session session
                                    :sink (or sink (compositor-sink compositor))
                                    :width (cf:compositor-width compositor)
                                    :height (cf:compositor-height compositor)
                                    :threads (and threads t))))
    (open-input driver :seat-name seat-name :udev udev)
    (if (and threads (input-driver-threaded-p driver))
        ;; The worker polls libinput's descriptor; main only watches the outbox
        ;; wake eventfd and drains immutable batches before timers and idles.
        (setf (input-driver-source driver)
              (funcall 'add-threaded-input-source driver reactor))
        (setf (input-driver-source driver)
              (reactor:add-source
               reactor (input-fd driver)
               :on-readable (lambda (source events)
                              (declare (ignore source events))
                              (poll-input driver))
               :name "libinput")))
    (watch-seat-availability driver)
    driver))

(defun stop-input (driver)
  "The undo of START-INPUT.  Returns true."
  (close-input driver))

;; The sysnames of the devices the driver has been told about, sorted, which is what
;; a log line or a test wants to read.
(defun input-driver-device-names (driver)
  (sort (loop for sysname being the hash-keys of (input-driver-devices driver)
              collect sysname)
        #'string<))
