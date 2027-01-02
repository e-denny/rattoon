;;;; SPDX-FileCopyrightText: 2026 Edgar Denny
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Frame decorations: the border and the bar a frame draws around its clients.
;;;;
;;;; A frame is the unit of arrangement and therefore the unit of drawing: one client is
;;;; a window, several are tabs, and the frame's own rectangle is what a border belongs
;;;; around.  The layout divides the space into frame rectangles; decoration does not
;;;; change that division.  FRAME-CONTENT-RECT insets a frame's rectangle by the border
;;;; and the bar, and that inner rectangle is what the shown client is configured to, so
;;;; a border is part of where a window is rather than something painted over it.
;;;;
;;;; A DECORATION is the set of values that say how: widths and radii, the colours of an
;;;; active and an inactive frame, and the bar's height, font and colours.  The values
;;;; come from SET-DECORATION, which a rule's :decoration plist may
;;;; override per window.  A frame resolves its decoration from the client it is showing,
;;;; so a tab group wears the decoration of its shown tab, and drawing reads the frame.
;;;;
;;;; The scene nodes are the frame's too.  A frame owns one background shape, one border
;;;; shape and one text node for the bar, created when the frame is first drawn and reused
;;;; afterwards.  The background is a rounded rectangle and the border is that rectangle
;;;; stroked, so a corner is round rather than four rectangles meeting.  They sit directly
;;;; beneath the frame's shown client in the scene's stacking order, so a window covers
;;;; its own bar's remainder and never the neighbour's border.

(in-package #:cl-user)

(in-package #:rattoon)

;;; ---------------------------------------------------------------------------
;;; Colours
;;; ---------------------------------------------------------------------------

(defun premultiply-colour (red green blue alpha)
  "The four channels RED, GREEN, BLUE and ALPHA as premultiplied 0xAARRGGBB.

The channels are 0 to 255.  The renderer's rectangles and images are premultiplied, so
a translucent colour is scaled before it is stored; an opaque colour is unchanged,
which is why every colour a user writes without an alpha keeps its exact value."
  (flet ((scale (channel) (round (* channel alpha) 255)))
    (logior (ash alpha 24)
            (ash (scale red) 16)
            (ash (scale green) 8)
            (scale blue))))

(defun parse-colour (string)
  "STRING, a CSS-order colour, as premultiplied 0xAARRGGBB, or NIL when it is not one.

The spelling is #RRGGBB or #RRGGBBAA, the order a person writing CSS already knows, and
the alpha last so a six-digit colour is the common case and needs no alpha.  Values are
hexadecimal and case-insensitive.  NIL means the text is not a colour, which is what
lets the configuration checker report it with the line it came from."
  (when (and (stringp string)
             (plusp (length string))
             (char= (char string 0) #\#))
    (let* ((digits (subseq string 1))
           (length (length digits)))
      (when (member length '(6 8) :test #'=)
        (let ((value (handler-case (parse-integer digits :radix 16)
                       (error () nil))))
          (when (and value (not (minusp value)))
            (if (= length 6)
                (premultiply-colour (ldb (byte 8 16) value)
                                    (ldb (byte 8 8) value)
                                    (ldb (byte 8 0) value)
                                    255)
                (premultiply-colour (ldb (byte 8 24) value)
                                    (ldb (byte 8 16) value)
                                    (ldb (byte 8 8) value)
                                    (ldb (byte 8 0) value)))))))))

;;; ---------------------------------------------------------------------------
;;; The values
;;; ---------------------------------------------------------------------------

(defstruct (decoration (:constructor %make-decoration))
  "How a frame draws itself: its border, its background and its bar.

BORDER-WIDTH is the thickness in layout pixels, all four sides alike, and
OUTER-BORDER-WIDTH the optional second ring outside it, in OUTER-BORDER-COLOUR; both
rings are part of the client's inset.  RADIUS is the corner rounding of the background,
the border and the outer ring, and CORNER-SHAPE is :CIRCULAR (the default) or :SMOOTH
for how those corners meet the straight edges.  BORDER-ACTIVE, BORDER-INACTIVE,
BACKGROUND-ACTIVE and BACKGROUND-INACTIVE are premultiplied 0xAARRGGBB, chosen by
whether the frame holds the keyboard.  BAR says whether a bar is drawn -- :AUTO
follows the client's decoration preference and draws when it has none, :NEGOTIATED
draws only when negotiation selected server-side, :ALWAYS draws regardless and :NEVER
hides it -- and BAR-HEIGHT its height in layout pixels; BAR-FONT is the font description
a shaped-text renderer reads, and the bitmap font draws the bar until one is present.
TITLE-COLOUR-ACTIVE and TITLE-COLOUR-INACTIVE colour the text, and TITLE-ALIGN places
it in its bar or tab slot, from :LEFT (the default), :CENTER or :RIGHT.
BUTTON-POSITION puts the window buttons on the :RIGHT (the default) or :LEFT of a
single-client bar; BUTTONS lists the kinds from the title outward (:MINIMIZE,
:MAXIMIZE, :CLOSE) and defaults to NIL, preserving rattoon's previous buttonless bar
where Umbriel draws all three.  BUTTON-SIZE (-1 follows the bar's thickness),
BUTTON-GAP, BUTTON-PADDING (-1 matches the vertical centring space), and
BUTTON-CORNER-RADIUS (-1 follows RADIUS) shape the buttons; BUTTON-GLYPH is :ALWAYS,
:HOVER (the default, shown while hovered or pressed) or :NEVER, BUTTON-GLYPH-SIZE and
BUTTON-GLYPH-STROKE shape the drawn symbol (-1 uses half the button and a twelfth of
it), and BUTTON-BACKGROUND NIL leaves only the symbols.  The TITLE-BAR-* button colours
paint the three button fills and their resting and hover symbols.
TAB-MAX-WIDTH and TAB-GAP are the extent a tab strip uses, TAB-BAR-PADDING the space a
label keeps from either end of its slot, TITLE-FORMAT is the template
for a tab's label, MAX-TABS caps a scrolling strip (0 shows every tab) and OVERFLOW
says whether excess tabs narrow (:SHRINK) or scroll (:SCROLL), and BAR-POSITION is :TOP,
:BOTTOM, :LEFT or :RIGHT -- the side bars stack their slots vertically.  ATTACH says how the bar meets the window -- :FRAMED (the default) keeps it
inside the frame's border with the window, :JOINED sets it against the border's outer
edge, and :NONE sets it apart by GAP, which is -1 to follow the layout gap.  The
TAB-BAR-* colours colour the tab slots and labels by state, each NIL when the previous
frame or title colour should show instead.  VISIBLE NIL hides every bar
and HIDE-WHEN-SINGLE hides the bar while the frame holds fewer than two clients; a
hidden bar reserves no space.  DRAG-OPACITY is the opacity a frame's nodes are
multiplied by while a move grab carries it; one leaves the window at its normal
opacity."
  (border-width 2)
  ;; A second ring outside the inner border, in its own colour.  Zero draws none, so a
  ;; session that never names it keeps the single-border picture it had before D302.
  (outer-border-width 0)
  (border-active #xFF4A90D9)
  (border-inactive #xFF2A2A2A)
  (outer-border-colour #xFF2A2A2A)
  (radius 0)
  ;; :CIRCULAR (the default) or :SMOOTH for the corners of the radius; smooth eases
  ;; out of the straight edges instead of meeting them as a plain arc, and the default
  ;; keeps rattoon's previous circular corners (D303).
  (corner-shape :circular)
  ;; Opacity while a move grab drags the frame; one means no fade.
  (drag-opacity 1d0)
  ;; Backdrop blur radius in layout pixels, for a frosted frame background.  NIL
  ;; inherits the session blur policy's radius from SET-BLUR; zero leaves the backdrop
  ;; sharp and is how a window or a rule turns blur off.
  (blur nil)
  ;; The blur renderer path override: :SESSION inherits SET-BLUR's :optimized,
  ;; T requests the shared cached path and NIL the live path (D320).  A window rule's
  ;; :BLUR-OPTIMIZED sets it without changing the session policy.
  (blur-optimized :session)
  ;; The client-content alpha threshold for the frame background blur, 0 to 1
  ;; (D321): pixels whose client content is more transparent than this skip the
  ;; backdrop blur.  Zero (the default) disables the mask and preserves the picture
  ;; before the key existed; a window rule's :BLUR-IGNORE-ALPHA sets it live.
  (blur-ignore-alpha 0.0d0)
  ;; How much this frame darkens everything below it on its output, 0 to 1 (D320).
  ;; Zero draws no dim rectangle; a positive value draws a full-output black rect under
  ;; the frame block, so content below it darkens while the frame and later windows do
  ;; not.  A rule's :DIM-BEHIND sets it live when the screen settles.
  (dim-behind 0.0d0)
  ;; A soft shadow under the frame: its master switch, blur radius (zero hides it),
  ;; colour, and offset from the frame rectangle.  The shadow follows the frame's
  ;; corner radius.  ENABLED defaults true so a blur of zero still keeps the picture
  ;; the session had before the switch existed.
  (shadow-enabled t)
  (shadow-blur 0)
  (shadow-colour #x80000000)
  (shadow-x 0)
  (shadow-y 4)
  (background-active #xFF1E1E1E)
  (background-inactive #xFF181818)
  (bar :auto)
  (bar-height 26)
  (bar-font "Inter 10")
  (title-colour-active #xFFFFFFFF)
  (title-colour-inactive #xFFA0A0A0)
  (title-align :left)
  ;; Title-bar buttons on a single-client frame.  BUTTONS is NIL by default so an omitted
  ;; setting keeps rattoon's previous buttonless bar; Umbriel draws all three by default.
  (button-position :right)
  (buttons nil)
  (button-size -1)
  (button-gap 8)
  (button-padding -1)
  (button-corner-radius -1)
  (button-glyph :hover)
  (button-glyph-size -1)
  (button-glyph-stroke -1)
  (button-background t)
  ;; [colors.title_bar] button and symbol colours; defaults are Umbriel's, used only
  ;; once :BUTTONS puts a button on the bar.
  (title-bar-close #xFFFF6B6B)
  (title-bar-close-glyph #xFF141419)
  (title-bar-close-glyph-hover #xFF141419)
  (title-bar-maximize #xFF7AA3FF)
  (title-bar-maximize-glyph #xFF141419)
  (title-bar-maximize-glyph-hover #xFF141419)
  (title-bar-minimize #xFFFFD166)
  (title-bar-minimize-glyph #xFF141419)
  (title-bar-minimize-glyph-hover #xFF141419)
  ;; The label template for each tab of a multi-client frame; {title}, {app_id} and
  ;; {index} are replaced, and an empty template draws the slots alone (D305).
  (title-format "{title}")
  (tab-max-width 220)
  (tab-gap 2)
  ;; Space a tab or title label keeps from either end of its slot; 4 preserves the
  ;; padding rattoon used before it was configurable (Umbriel defaults to 8).
  (tab-bar-padding 4)
  ;; Corner rounding of a detached (:ATTACH :NONE) tab slot fill; -1 follows RADIUS,
  ;; and a joined or framed bar rounds its outer corners with the window's instead.
  (tab-bar-corner-radius -1)
  ;; A scrolling strip shows at most MAX-TABS slots at once; 0 shows every tab.  OVERFLOW
  ;; :SHRINK keeps every tab visible and narrows the slots; :SCROLL shows a run following
  ;; the shown tab with cycle buttons at the ends.  :SHRINK is rattoon's previous
  ;; behaviour and the default (D306).
  (max-tabs 0)
  (overflow :shrink)
  ;; A hidden bar reserves no space.  VISIBLE is the master gate; HIDE-WHEN-SINGLE
  ;; additionally hides a frame's bar while it holds fewer than two clients (D305).
  (visible t)
  (hide-when-single nil)
  (bar-position :top)
  ;; How the bar meets the window: :FRAMED (the default, the bar inside the frame's border
  ;; with the window), :JOINED (against the border's outer edge) or :NONE (apart by GAP).
  ;; :FRAMED preserves rattoon's previous picture, while Umbriel defaults to :NONE (D307).
  (attach :framed)
  ;; Space between the bar and its window for :ATTACH :NONE; -1 follows the group's layout
  ;; gap and :JOINED / :FRAMED have none.  A frame's resolved decoration replaces -1 with
  ;; the layout's gap before the geometry is computed (D307).
  (gap -1)
  ;; The tab-bar colour table; NIL means the previous frame/title colour shows and no
  ;; slot fill is drawn, so an omitted table keeps rattoon's previous picture (D307).
  (tab-bar-background nil)
  (tab-bar-text nil)
  (tab-bar-active nil)
  (tab-bar-active-text nil)
  (tab-bar-active-unfocused nil)
  (tab-bar-active-unfocused-text nil)
  (tab-bar-gap nil))

;; A DEFSTRUCT has no per-slot documentation, and SBCL keeps a function's documentation with
;; the name -- so the accessors' docstrings are attached here, where a REPL asking
;; (documentation 'decoration-bar 'function) finds them.
(setf (documentation 'decoration-border-width 'function)
      "The inner border's thickness in layout pixels, all four sides alike."
      (documentation 'decoration-outer-border-width 'function)
      "The outer border ring's thickness in layout pixels; 0 draws no outer ring."
      (documentation 'decoration-outer-border-colour 'function)
      "The outer border ring's colour, premultiplied 0xAARRGGBB."
      (documentation 'decoration-border-active 'function)
      "The border colour of the frame holding the keyboard, premultiplied 0xAARRGGBB."
      (documentation 'decoration-border-inactive 'function)
      "The border colour of a frame without the keyboard."
      (documentation 'decoration-radius 'function)
      "Corner rounding of the border and background, in layout pixels; 0 is a plain rectangle."
      (documentation 'decoration-corner-shape 'function)
      "How the corners leave the straight edges: :CIRCULAR (the default) or :SMOOTH."
      (documentation 'decoration-drag-opacity 'function)
      "Opacity applied to a frame's window and chrome while a move grab drags it; 1 leaves it unchanged."
      (documentation 'decoration-blur 'function)
      "Backdrop blur radius for the frame background in layout pixels; NIL inherits SET-BLUR, 0 leaves it sharp."
      (documentation 'decoration-blur-optimized 'function)
      "Blur renderer path for the frame: :SESSION inherits SET-BLUR, T shared cached, NIL live."
      (documentation 'decoration-blur-ignore-alpha 'function)
      "Alpha threshold from 0 to 1 below which client content skips the frame backdrop blur; 0 disables the mask."
      (documentation 'decoration-dim-behind 'function)
      "How much the frame darkens content below it on its output, 0 to 1; 0 draws no dim shade."
      (documentation 'decoration-shadow-enabled 'function)
      "Whether the frame draws its shadow; NIL hides it even when SHADOW-BLUR is positive."
      (documentation 'decoration-shadow-blur 'function)
      "Soft shadow falloff in layout pixels; 0 draws no shadow."
      (documentation 'decoration-shadow-colour 'function)
      "The shadow colour, premultiplied 0xAARRGGBB."
      (documentation 'decoration-shadow-x 'function)
      "Horizontal offset of the frame's shadow, in layout pixels."
      (documentation 'decoration-shadow-y 'function)
      "Vertical offset of the frame's shadow, in layout pixels."
      (documentation 'decoration-background-active 'function)
      "The background of the frame holding the keyboard, premultiplied 0xAARRGGBB."
      (documentation 'decoration-background-inactive 'function)
      "The background of a frame without the keyboard."
      (documentation 'decoration-bar 'function)
      "When a frame draws a title bar: :AUTO follows the client, :NEGOTIATED needs server-side negotiation, :ALWAYS forces one, :NEVER hides it."
      (documentation 'decoration-bar-height 'function)
      "The title bar's height in layout pixels."
      (documentation 'decoration-bar-font 'function)
      "The font description shaped text draws a bar's title with; the bitmap font is the fallback."
      (documentation 'decoration-title-colour-active 'function)
      "The title text colour of the frame holding the keyboard."
      (documentation 'decoration-title-colour-inactive 'function)
      "The title text colour of a frame without the keyboard."
      (documentation 'decoration-title-align 'function)
      "How the bar title sits in its slot: :LEFT, :CENTER or :RIGHT."
      (documentation 'decoration-button-position 'function)
      "Which end of a single-client bar holds the window buttons: :RIGHT or :LEFT."
      (documentation 'decoration-buttons 'function)
      "The title-bar button kinds from the title outward, a list of :MINIMIZE, :MAXIMIZE and :CLOSE; NIL draws none."
      (documentation 'decoration-button-size 'function)
      "Button side in layout pixels; -1 derives it from the bar's thickness."
      (documentation 'decoration-button-gap 'function)
      "Space between neighbouring title-bar buttons, in layout pixels."
      (documentation 'decoration-button-padding 'function)
      "Space between the button row and the bar's outer edge; -1 matches the space above and below the buttons."
      (documentation 'decoration-button-corner-radius 'function)
      "Corner rounding of a title-bar button fill; -1 follows the frame's RADIUS."
      (documentation 'decoration-button-glyph 'function)
      "When title-bar button symbols draw: :ALWAYS, :HOVER (hovered or pressed) or :NEVER."
      (documentation 'decoration-button-glyph-size 'function)
      "Symbol side in layout pixels; -1 is half the button."
      (documentation 'decoration-button-glyph-stroke 'function)
      "Symbol stroke width in layout pixels; -1 is a twelfth of the button."
      (documentation 'decoration-button-background 'function)
      "Whether title-bar buttons draw their coloured fills; NIL leaves only the symbols."
      (documentation 'decoration-title-bar-close 'function)
      "The close button fill colour, premultiplied 0xAARRGGBB."
      (documentation 'decoration-title-bar-close-glyph 'function)
      "The close button symbol's resting colour."
      (documentation 'decoration-title-bar-close-glyph-hover 'function)
      "The close button symbol's colour while hovered or pressed."
      (documentation 'decoration-title-bar-maximize 'function)
      "The maximize button fill colour."
      (documentation 'decoration-title-bar-maximize-glyph 'function)
      "The maximize button symbol's resting colour."
      (documentation 'decoration-title-bar-maximize-glyph-hover 'function)
      "The maximize button symbol's colour while hovered or pressed."
      (documentation 'decoration-title-bar-minimize 'function)
      "The minimize button fill colour."
      (documentation 'decoration-title-bar-minimize-glyph 'function)
      "The minimize button symbol's resting colour."
      (documentation 'decoration-title-bar-minimize-glyph-hover 'function)
      "The minimize button symbol's colour while hovered or pressed."
      (documentation 'decoration-title-format 'function)
      "The template for each tab's label, with {title}, {app_id} and {index} replaced."
      (documentation 'decoration-tab-max-width 'function)
      "The widest a tab grows, in layout pixels, before its title is shortened with an ellipsis."
      (documentation 'decoration-tab-gap 'function)
      "The space between neighbouring tabs, in layout pixels."
      (documentation 'decoration-max-tabs 'function)
      "The most tab slots a scrolling strip shows at once; 0 shows every tab."
      (documentation 'decoration-overflow 'function)
      "What a tab strip does with more tabs than MAX-TABS: :SHRINK narrows slots, :SCROLL cycles a run."
      (documentation 'decoration-visible 'function)
      "Whether a frame draws its bar at all; NIL hides it and reserves no space."
      (documentation 'decoration-hide-when-single 'function)
      "Whether a frame with fewer than two clients hides its bar and reserves no space."
      (documentation 'decoration-bar-position 'function)
      "Where the bar sits: :TOP or :BOTTOM across the frame, or :LEFT or :RIGHT down its side."
      (documentation 'decoration-tab-bar-padding 'function)
      "Space a tab or title label keeps from either end of its slot, in layout pixels."
      (documentation 'decoration-tab-bar-corner-radius 'function)
      "Corner rounding of a detached tab slot fill; -1 follows the frame's RADIUS."
      (documentation 'decoration-attach 'function)
      "How a frame's bar meets its window: :FRAMED inside the border, :JOINED against its outer edge, or :NONE apart by GAP."
      (documentation 'decoration-gap 'function)
      "Space between the bar and its window for :ATTACH :NONE; -1 follows the group's layout gap."
      (documentation 'decoration-tab-bar-background 'function)
      "The slot fill of a tab that is not shown, or NIL to leave the frame background showing."
      (documentation 'decoration-tab-bar-text 'function)
      "The label colour of a tab that is not shown, or NIL to use TITLE-COLOUR-INACTIVE."
      (documentation 'decoration-tab-bar-active 'function)
      "The slot fill of the shown tab in the focused frame, or NIL to draw only the accent line."
      (documentation 'decoration-tab-bar-active-text 'function)
      "The label colour of the shown tab in the focused frame, or NIL to use TITLE-COLOUR-ACTIVE."
      (documentation 'decoration-tab-bar-active-unfocused 'function)
      "The slot fill of the shown tab in an unfocused frame, or NIL to draw only the accent line."
      (documentation 'decoration-tab-bar-active-unfocused-text 'function)
      "The label colour of the shown tab in an unfocused frame, or NIL to use TITLE-COLOUR-INACTIVE."
      (documentation 'decoration-tab-bar-gap 'function)
      "The colour between tab slots in a joined or framed bar, or NIL to leave the frame background showing.")

(defun canonical-decoration-plist (plist)
  "PLIST with SET-DECORATION's aliases spelled as DECORATION's own keys.

:SHADOW-SOFTNESS is another name for :SHADOW-BLUR, and :BAR accepts Umbriel's :ON,
:FORCED and :OFF spellings for :AUTO, :ALWAYS and :NEVER.  When both a canonical key
and its alias are given the canonical key wins, as CONFIGURE-OUTPUT's :VRR does over
:ADAPTIVE-SYNC.  A malformed value is left as it was for CONFIG-DECORATION-PLIST to
refuse with a message naming the option."
  (let* ((softness-alias (member :shadow-softness plist))
         (canonical-blur (member :shadow-blur plist))
         (plist (if (and softness-alias canonical-blur)
                    (plist-without-keys plist '(:shadow-softness))
                    plist)))
    (loop for (key value) on plist by #'cddr
          append (list (if (eq key :shadow-softness) :shadow-blur key)
                       (if (eq key :bar)
                           (or (parse-title-bar-mode-value value) value)
                           value)))))

(defun make-decoration (&rest plist)
  "A DECORATION with every value, those in PLIST replacing the defaults.

PLIST is keyword/value pairs, the same keys SET-DECORATION takes -- including the
:SHADOW-SOFTNESS and :BAR aliases -- with the configuration having already checked the
values, so this only fills in what it was not told and normalizes the aliases.  Returns
the decoration."
  (apply #'%make-decoration (canonical-decoration-plist plist)))

(defun decoration-plist (decoration)
  "DECORATION as a property list of the values a configuration may set.

The keys are the configuration's own, so a decoration and SET-DECORATION
say the same things in the same order; that is what lets a rule's overrides be merged
into a base without a second vocabulary.  Returns the list."
  (list :border-width (decoration-border-width decoration)
        :outer-border-width (decoration-outer-border-width decoration)
        :outer-border-colour (decoration-outer-border-colour decoration)
        :border-active (decoration-border-active decoration)
        :border-inactive (decoration-border-inactive decoration)
        :radius (decoration-radius decoration)
        :corner-shape (decoration-corner-shape decoration)
        :drag-opacity (decoration-drag-opacity decoration)
        :blur (decoration-blur decoration)
        :blur-optimized (decoration-blur-optimized decoration)
        :blur-ignore-alpha (decoration-blur-ignore-alpha decoration)
        :dim-behind (decoration-dim-behind decoration)
        :shadow-enabled (decoration-shadow-enabled decoration)
        :shadow-blur (decoration-shadow-blur decoration)
        :shadow-colour (decoration-shadow-colour decoration)
        :shadow-x (decoration-shadow-x decoration)
        :shadow-y (decoration-shadow-y decoration)
        :background-active (decoration-background-active decoration)
        :background-inactive (decoration-background-inactive decoration)
        :bar (decoration-bar decoration)
        :bar-height (decoration-bar-height decoration)
        :bar-font (decoration-bar-font decoration)
        :title-colour-active (decoration-title-colour-active decoration)
        :title-colour-inactive (decoration-title-colour-inactive decoration)
        :title-align (decoration-title-align decoration)
        :button-position (decoration-button-position decoration)
        :buttons (decoration-buttons decoration)
        :button-size (decoration-button-size decoration)
        :button-gap (decoration-button-gap decoration)
        :button-padding (decoration-button-padding decoration)
        :button-corner-radius (decoration-button-corner-radius decoration)
        :button-glyph (decoration-button-glyph decoration)
        :button-glyph-size (decoration-button-glyph-size decoration)
        :button-glyph-stroke (decoration-button-glyph-stroke decoration)
        :button-background (decoration-button-background decoration)
        :title-bar-close (decoration-title-bar-close decoration)
        :title-bar-close-glyph (decoration-title-bar-close-glyph decoration)
        :title-bar-close-glyph-hover (decoration-title-bar-close-glyph-hover decoration)
        :title-bar-maximize (decoration-title-bar-maximize decoration)
        :title-bar-maximize-glyph (decoration-title-bar-maximize-glyph decoration)
        :title-bar-maximize-glyph-hover
        (decoration-title-bar-maximize-glyph-hover decoration)
        :title-bar-minimize (decoration-title-bar-minimize decoration)
        :title-bar-minimize-glyph (decoration-title-bar-minimize-glyph decoration)
        :title-bar-minimize-glyph-hover
        (decoration-title-bar-minimize-glyph-hover decoration)
        :title-format (decoration-title-format decoration)
        :tab-max-width (decoration-tab-max-width decoration)
        :tab-gap (decoration-tab-gap decoration)
        :tab-bar-padding (decoration-tab-bar-padding decoration)
        :tab-bar-corner-radius (decoration-tab-bar-corner-radius decoration)
        :max-tabs (decoration-max-tabs decoration)
        :overflow (decoration-overflow decoration)
        :visible (decoration-visible decoration)
        :hide-when-single (decoration-hide-when-single decoration)
        :bar-position (decoration-bar-position decoration)
        :attach (decoration-attach decoration)
        :gap (decoration-gap decoration)
        :tab-bar-background (decoration-tab-bar-background decoration)
        :tab-bar-text (decoration-tab-bar-text decoration)
        :tab-bar-active (decoration-tab-bar-active decoration)
        :tab-bar-active-text (decoration-tab-bar-active-text decoration)
        :tab-bar-active-unfocused (decoration-tab-bar-active-unfocused decoration)
        :tab-bar-active-unfocused-text (decoration-tab-bar-active-unfocused-text decoration)
        :tab-bar-gap (decoration-tab-bar-gap decoration)))

(defun decoration-total-border-width (decoration)
  "The space DECORATION's inner and outer border rings take on each side, in layout pixels.

A frame's content rectangle insets by the sum of the inner :BORDER-WIDTH and the
optional :OUTER-BORDER-WIDTH, and the bar spans the frame's width inside both rings."
  (+ (max 0 (decoration-border-width decoration))
     (max 0 (decoration-outer-border-width decoration))))

(defun decoration-over (base overrides)
  "The decoration BASE is, with every key in OVERRIDES replaced by its value.

OVERRIDES is a property list as a rule's :decoration writes it, so a rule that names
one key changes that key and leaves the rest of the frame's chrome as the (decoration
...) section or the built-in default said.  Returns a new DECORATION."
  (let ((overrides (canonical-decoration-plist overrides)))
    (apply #'make-decoration
           (loop for (key value) on (decoration-plist base) by #'cddr
                 append (list key (if (member key overrides)
                                      (getf overrides key)
                                      value))))))

;;; ---------------------------------------------------------------------------
;;; Blur policy
;;; ---------------------------------------------------------------------------

(defstruct (blur-settings (:constructor %make-blur-settings))
  "The session's blur policy: the master switch, radius, renderer controls and
client-request switch.

ENABLED is the master switch: NIL turns every backdrop blur off, including one a
decoration names explicitly and one a client requested.  RADIUS is the radius in
layout pixels a frame draws its backdrop blur with when its decoration does not set
:blur.  CLIENT-REQUESTS controls whether ext_background_effect_v1 requests are
honored, OPTIMIZED selects the shared cached blur path the renderer will use when it
has one, PASSES is how many separable kernel passes run, and NOISE, BRIGHTNESS,
CONTRAST and SATURATION are the blurred backdrop's post-processing controls.  The
defaults reproduce rattoon's previous single-pass, unadjusted blur (D317)."
  (enabled t)
  (radius 0)
  (client-requests t)
  (optimized t)
  (passes 1)
  (noise 0.0d0)
  (brightness 1.0d0)
  (contrast 1.0d0)
  (saturation 1.0d0))

(setf (documentation 'blur-settings-enabled 'function)
      "Whether the session's blur policy lets backdrop blur draw."
      (documentation 'blur-settings-radius 'function)
      "The radius in layout pixels a frame draws its backdrop blur with when its decoration names none."
      (documentation 'blur-settings-client-requests 'function)
      "Whether client-requested ext_background_effect_v1 blur regions are honored."
      (documentation 'blur-settings-optimized 'function)
      "Whether the session asks for the renderer's shared cached blur path."
      (documentation 'blur-settings-passes 'function)
      "How many separable kernel passes the blur runs, from 0 to 8."
      (documentation 'blur-settings-noise 'function)
      "The deterministic noise overlay amount in the blurred backdrop, 0 to 1."
      (documentation 'blur-settings-brightness 'function)
      "The blurred backdrop's brightness multiplier, 0 to 2."
      (documentation 'blur-settings-contrast 'function)
      "The blurred backdrop's contrast multiplier, 0 to 2."
      (documentation 'blur-settings-saturation 'function)
      "The blurred backdrop's saturation multiplier, 0 to 2.")

(defun blur-settings-of (compositor)
  "COMPOSITOR's BLUR-SETTINGS, creating the defaults on first use.

A compositor with no blur policy yet still has one: enabled, with radius zero, which
is the behaviour a session that never calls SET-BLUR has always had."
  (or (and compositor (compositor-blur-settings compositor))
      (and compositor
           (setf (compositor-blur-settings compositor)
                 (%make-blur-settings)))))

(defun blur-enabled-p (compositor)
  "True when COMPOSITOR's blur policy lets backdrop blur draw.

A COMPOSITOR of NIL, as a test helper may pass when it draws a frame by hand, leaves
the policy enabled; only an explicit :ENABLED NIL turns it off."
  (let ((settings (blur-settings-of compositor)))
    (if settings (blur-settings-enabled settings) t)))

(defun check-blur-radius (value option)
  "VALUE as a blur radius in layout pixels from 0 to 100, or an error naming OPTION."
  (unless (and (realp value) (<= 0 value 100))
    (error "~A must be a number of layout pixels from 0 to 100, not ~S" option value))
  value)

(defun check-blur-range (value low high option)
  "VALUE as a real number from LOW to HIGH inclusive, or an error naming OPTION."
  (unless (and (realp value) (<= low value high))
    (error "~A must be a number from ~A to ~A, not ~S" option low high value))
  (float value 1d0))

(defun check-blur-passes (value option)
  "VALUE as an integer from 0 to 8 blur passes, or an error naming OPTION."
  (unless (and (integerp value) (<= 0 value 8))
    (error "~A must be an integer from 0 to 8, not ~S" option value))
  value)

(defun blur-render-options (compositor &optional decoration)
  "COMPOSITOR's blur renderer controls as the plist CF.RENDER reads.

The values come from the session blur policy, or its defaults when SET-BLUR was
never called.  Sharing one plist between the frame background, the scratchpad
backdrop and a client-requested region is what makes all three draw the same blur
for a given session (D317).  DECORATION, when given, may override the :OPTIMIZED
entry through its :BLUR-OPTIMIZED value; :SESSION inherits the session policy (D320)."
  (let ((settings (blur-settings-of compositor)))
    (let ((options
            (if settings
                (list :passes (blur-settings-passes settings)
                      :noise (blur-settings-noise settings)
                      :brightness (blur-settings-brightness settings)
                      :contrast (blur-settings-contrast settings)
                      :saturation (blur-settings-saturation settings)
                      :optimized (blur-settings-optimized settings))
                (list :passes 1 :noise 0.0d0 :brightness 1.0d0 :contrast 1.0d0
                      :saturation 1.0d0 :optimized t))))
      (if (and decoration
               (not (eq (decoration-blur-optimized decoration) :session)))
          (let ((copy (copy-list options)))
            (setf (getf copy :optimized)
                  (decoration-blur-optimized decoration))
            copy)
          options))))

(defun effective-blur-radius (compositor decoration)
  "The backdrop blur radius COMPOSITOR draws DECORATION's frame background with.

The session switch wins: :ENABLED NIL makes every frame's radius zero.  Otherwise an
explicit DECORATION blur -- from SET-DECORATION :BLUR or a window rule's :DECORATION
plist -- overrides the policy's RADIUS, including zero when it disables blur for that
frame; NIL inherits the policy.  Returns a non-negative number in layout pixels."
  (if (not (blur-enabled-p compositor))
      0
      (let* ((settings (blur-settings-of compositor))
             (explicit (decoration-blur decoration)))
        (max 0 (if explicit
                   explicit
                   (if settings (blur-settings-radius settings) 0))))))

(defstruct (colour-palette (:constructor %make-colour-palette))
  "The session's shared colour palette, from SET-COLORS.

The values use the names of Umbriel's [colors] tables.  The window chrome reads the
border, shadow, title-bar and tab-bar entries as the defaults a DECORATION starts from,
so a rule or an explicit SET-DECORATION key still overrides them; the overview reads
the text, warning, error, insert-hint and overview entries.  BACKGROUND,
ACCENT-PRIMARY and ACCENT-SECONDARY are stored for the panels and emphasis rattoon does
not draw yet, and BACKDROP, when set, is the colour behind an opaque fullscreen window
(NIL leaves the compositor's screen background in charge).  Every default preserves the
picture rattoon drew before the palette existed."
  ;; Umbriel's top-level [colors] table.  Background, the accents and backdrop have no
  ;; panel surface yet; they are kept here so the palette is one vocabulary.
  (background #xFF141419)
  (text-primary #xFFE8E8E8)
  (text-muted #xFFB8B8B8)
  (accent-primary #xFF7AA3FF)
  (accent-secondary #xFFF5C96B)
  (warning #xFF8A6A2A)
  (error #xFFB04040)
  (insert-hint #xFF2E4A2E)
  (backdrop nil)
  (shadow #x80000000)
  ;; [colors.border]
  (border-focused #xFF4A90D9)
  (border-unfocused #xFF2A2A2A)
  (border-outer #xFF2A2A2A)
  ;; [colors.overview]; OVERVIEW-FRAME is rattoon's frame-outline entry, which Umbriel
  ;; has no equivalent key for.
  (overview-background-tint #xFF101010)
  (overview-workspace-background #xFF1C1C1C)
  (overview-badge #xFF3A5F8A)
  (overview-frame #xFF4A4A4A)
  ;; [colors.title_bar]; the button fill and symbol colours are used once :BUTTONS asks
  ;; for buttons, and their defaults are Umbriel's.
  (title-bar-background #xFF1E1E1E)
  (title-bar-background-unfocused #xFF181818)
  (title-bar-text #xFFFFFFFF)
  (title-bar-text-unfocused #xFFA0A0A0)
  (title-bar-close #xFFFF6B6B)
  (title-bar-close-glyph #xFF141419)
  (title-bar-close-glyph-hover #xFF141419)
  (title-bar-maximize #xFF7AA3FF)
  (title-bar-maximize-glyph #xFF141419)
  (title-bar-maximize-glyph-hover #xFF141419)
  (title-bar-minimize #xFFFFD166)
  (title-bar-minimize-glyph #xFF141419)
  (title-bar-minimize-glyph-hover #xFF141419)
  ;; [colors.tab_bar]; NIL keeps the frame or title colour showing, as DECORATION does.
  (tab-bar-background nil)
  (tab-bar-text nil)
  (tab-bar-active nil)
  (tab-bar-active-text nil)
  (tab-bar-active-unfocused nil)
  (tab-bar-active-unfocused-text nil)
  (tab-bar-gap nil))

(setf (documentation 'colour-palette-background 'function)
      "The shared panel and banner background colour, premultiplied 0xAARRGGBB."
      (documentation 'colour-palette-text-primary 'function)
      "The primary text colour, used by the overview's frame titles."
      (documentation 'colour-palette-text-muted 'function)
      "The muted text colour, used by the overview's tile labels."
      (documentation 'colour-palette-accent-primary 'function)
      "The primary emphasis colour in the shared palette."
      (documentation 'colour-palette-accent-secondary 'function)
      "The secondary emphasis colour in the shared palette."
      (documentation 'colour-palette-warning 'function)
      "The warning colour, used by the overview's drop-target ring."
      (documentation 'colour-palette-error 'function)
      "The error colour, used by the overview's close box."
      (documentation 'colour-palette-insert-hint 'function)
      "The drop-target preview colour, used by the overview's drag ghost."
      (documentation 'colour-palette-backdrop 'function)
      "The opaque fullscreen backdrop colour, or NIL to use the compositor's screen background."
      (documentation 'colour-palette-shadow 'function)
      "The default window shadow colour."
      (documentation 'colour-palette-border-focused 'function)
      "The default focused window border colour."
      (documentation 'colour-palette-border-unfocused 'function)
      "The default unfocused window border colour."
      (documentation 'colour-palette-border-outer 'function)
      "The default outer border ring colour."
      (documentation 'colour-palette-overview-background-tint 'function)
      "The colour the overview draws its sheet on."
      (documentation 'colour-palette-overview-workspace-background 'function)
      "The background behind each overview workspace tile."
      (documentation 'colour-palette-overview-badge 'function)
      "The overview's selection ring and badge colour."
      (documentation 'colour-palette-overview-frame 'function)
      "The overview's frame-outline colour."
      (documentation 'colour-palette-title-bar-background 'function)
      "The default background of a focused frame's title bar."
      (documentation 'colour-palette-title-bar-background-unfocused 'function)
      "The default background of an unfocused frame's title bar."
      (documentation 'colour-palette-title-bar-text 'function)
      "The default title text colour of a focused frame."
      (documentation 'colour-palette-title-bar-text-unfocused 'function)
      "The default title text colour of an unfocused frame."
      (documentation 'colour-palette-title-bar-close 'function)
      "The default close-button fill colour of a title bar."
      (documentation 'colour-palette-title-bar-close-glyph 'function)
      "The default resting colour of a title bar's close symbol."
      (documentation 'colour-palette-title-bar-close-glyph-hover 'function)
      "The default hovered or pressed colour of a title bar's close symbol."
      (documentation 'colour-palette-title-bar-maximize 'function)
      "The default maximize-button fill colour of a title bar."
      (documentation 'colour-palette-title-bar-maximize-glyph 'function)
      "The default resting colour of a title bar's maximize symbol."
      (documentation 'colour-palette-title-bar-maximize-glyph-hover 'function)
      "The default hovered or pressed colour of a title bar's maximize symbol."
      (documentation 'colour-palette-title-bar-minimize 'function)
      "The default minimize-button fill colour of a title bar."
      (documentation 'colour-palette-title-bar-minimize-glyph 'function)
      "The default resting colour of a title bar's minimize symbol."
      (documentation 'colour-palette-title-bar-minimize-glyph-hover 'function)
      "The default hovered or pressed colour of a title bar's minimize symbol."
      (documentation 'colour-palette-tab-bar-background 'function)
      "The default slot fill of a tab that is not shown."
      (documentation 'colour-palette-tab-bar-text 'function)
      "The default label colour of a tab that is not shown."
      (documentation 'colour-palette-tab-bar-active 'function)
      "The default slot fill of the shown tab in a focused frame."
      (documentation 'colour-palette-tab-bar-active-text 'function)
      "The default label colour of the shown tab in a focused frame."
      (documentation 'colour-palette-tab-bar-active-unfocused 'function)
      "The default slot fill of the shown tab in an unfocused frame."
      (documentation 'colour-palette-tab-bar-active-unfocused-text 'function)
      "The default label colour of the shown tab in an unfocused frame."
      (documentation 'colour-palette-tab-bar-gap 'function)
      "The default colour between tab slots in a joined or framed bar.")

(defun colour-palette-of (compositor)
  "COMPOSITOR's shared colour palette, creating the defaults on first use.

A compositor with no palette yet still has one: every default preserves the colour
rattoon drew before SET-COLORS existed.  A NIL COMPOSITOR, as a test helper may pass,
answers a fresh default palette."
  (if compositor
      (or (compositor-colours compositor)
          (setf (compositor-colours compositor) (%make-colour-palette)))
      (%make-colour-palette)))

(defun colour-palette-plist (palette)
  "PALETTE as a property list of its configuration keys, in a stable order."
  (list :background (colour-palette-background palette)
        :text-primary (colour-palette-text-primary palette)
        :text-muted (colour-palette-text-muted palette)
        :accent-primary (colour-palette-accent-primary palette)
        :accent-secondary (colour-palette-accent-secondary palette)
        :warning (colour-palette-warning palette)
        :error (colour-palette-error palette)
        :insert-hint (colour-palette-insert-hint palette)
        :backdrop (colour-palette-backdrop palette)
        :shadow (colour-palette-shadow palette)
        :border-focused (colour-palette-border-focused palette)
        :border-unfocused (colour-palette-border-unfocused palette)
        :border-outer (colour-palette-border-outer palette)
        :overview-background-tint
        (colour-palette-overview-background-tint palette)
        :overview-workspace-background
        (colour-palette-overview-workspace-background palette)
        :overview-badge (colour-palette-overview-badge palette)
        :overview-frame (colour-palette-overview-frame palette)
        :title-bar-background (colour-palette-title-bar-background palette)
        :title-bar-background-unfocused
        (colour-palette-title-bar-background-unfocused palette)
        :title-bar-text (colour-palette-title-bar-text palette)
        :title-bar-text-unfocused
        (colour-palette-title-bar-text-unfocused palette)
        :title-bar-close (colour-palette-title-bar-close palette)
        :title-bar-close-glyph (colour-palette-title-bar-close-glyph palette)
        :title-bar-close-glyph-hover
        (colour-palette-title-bar-close-glyph-hover palette)
        :title-bar-maximize (colour-palette-title-bar-maximize palette)
        :title-bar-maximize-glyph (colour-palette-title-bar-maximize-glyph palette)
        :title-bar-maximize-glyph-hover
        (colour-palette-title-bar-maximize-glyph-hover palette)
        :title-bar-minimize (colour-palette-title-bar-minimize palette)
        :title-bar-minimize-glyph (colour-palette-title-bar-minimize-glyph palette)
        :title-bar-minimize-glyph-hover
        (colour-palette-title-bar-minimize-glyph-hover palette)
        :tab-bar-background (colour-palette-tab-bar-background palette)
        :tab-bar-text (colour-palette-tab-bar-text palette)
        :tab-bar-active (colour-palette-tab-bar-active palette)
        :tab-bar-active-text (colour-palette-tab-bar-active-text palette)
        :tab-bar-active-unfocused
        (colour-palette-tab-bar-active-unfocused palette)
        :tab-bar-active-unfocused-text
        (colour-palette-tab-bar-active-unfocused-text palette)
        :tab-bar-gap (colour-palette-tab-bar-gap palette)))

(defun colour-palette-decoration-defaults (palette)
  "PALETTE as the decoration keys a DECORATION starts from, as a property list.

A decoration key explicitly given to SET-DECORATION or a window rule replaces the
palette value; a key neither names takes the palette's, which defaults to rattoon's
previous decoration values."
  (list :border-active (colour-palette-border-focused palette)
        :border-inactive (colour-palette-border-unfocused palette)
        :outer-border-colour (colour-palette-border-outer palette)
        :shadow-colour (colour-palette-shadow palette)
        :background-active (colour-palette-title-bar-background palette)
        :background-inactive
        (colour-palette-title-bar-background-unfocused palette)
        :title-colour-active (colour-palette-title-bar-text palette)
        :title-colour-inactive
        (colour-palette-title-bar-text-unfocused palette)
        :title-bar-close (colour-palette-title-bar-close palette)
        :title-bar-close-glyph (colour-palette-title-bar-close-glyph palette)
        :title-bar-close-glyph-hover
        (colour-palette-title-bar-close-glyph-hover palette)
        :title-bar-maximize (colour-palette-title-bar-maximize palette)
        :title-bar-maximize-glyph (colour-palette-title-bar-maximize-glyph palette)
        :title-bar-maximize-glyph-hover
        (colour-palette-title-bar-maximize-glyph-hover palette)
        :title-bar-minimize (colour-palette-title-bar-minimize palette)
        :title-bar-minimize-glyph (colour-palette-title-bar-minimize-glyph palette)
        :title-bar-minimize-glyph-hover
        (colour-palette-title-bar-minimize-glyph-hover palette)
        :tab-bar-background (colour-palette-tab-bar-background palette)
        :tab-bar-text (colour-palette-tab-bar-text palette)
        :tab-bar-active (colour-palette-tab-bar-active palette)
        :tab-bar-active-text (colour-palette-tab-bar-active-text palette)
        :tab-bar-active-unfocused
        (colour-palette-tab-bar-active-unfocused palette)
        :tab-bar-active-unfocused-text
        (colour-palette-tab-bar-active-unfocused-text palette)
        :tab-bar-gap (colour-palette-tab-bar-gap palette)))

(defun decoration-from-options (compositor options)
  "The base DECORATION COMPOSITOR's SET-DECORATION OPTIONS make over its palette.

OPTIONS are an already validated decoration plist.  The palette supplies every colour
OPTIONS leaves out, so a configuration that sets the palette and a chrome section in
either order gets the same decoration, while a key SET-DECORATION names explicitly
wins over the palette."
  (let* ((base (colour-palette-decoration-defaults
                (colour-palette-of compositor))))
    (apply #'make-decoration (plist-merged base options))))

(defparameter +plain-decoration+
  (%make-decoration :border-width 0 :bar :never
                    :background-active #x00000000
                    :background-inactive #x00000000)
  "The decoration a frame has when the configuration says nothing about decorations.

No border, no bar and nothing behind the client: a session that has not asked for chrome
draws only its clients' rectangles and leaves the rest of the output as it was, which
makes a border something a configuration asks for rather than a built-in.  Every value
is still present, so a section that sets one key keeps the rest.")

(defparameter +bar-text-padding+ 4
  "Space between a bar's edge and its text, in layout pixels.")

(defun decoration-bar-drawn-p (decoration)
  "True when DECORATION's mode allows a bar for a frame.

:AUTO, :NEGOTIATED and :ALWAYS draw one and :NEVER does not; FRAME-DRAWING-DECORATION
resolves whether :AUTO or :NEGOTIATED actually shows it for the frame's client.  A
client that has not asked for server-side decoration is a client with no preference, so
:AUTO draws the bar for it: a frame with no title at all is worse than a frame whose
title is doubled."
  (and (decoration-visible decoration)
       (plusp (decoration-bar-height decoration))
       (not (eq (decoration-bar decoration) :never))))

(defun decoration-bar-outside-p (decoration)
  "True when DECORATION draws its bar outside the window's border.

:JOINED and :NONE put the bar outside the border rings; :FRAMED keeps it inside, and a
hidden bar is never outside anything."
  (and (decoration-bar-drawn-p decoration)
       (member (decoration-attach decoration) '(:joined :none))))

(defun decoration-bar-vertical-p (decoration)
  "True when DECORATION draws its bar down the frame's left or right side.

A side bar's slots stack vertically and its cycle buttons sit at the top and bottom;
the title text still reads across."
  (member (decoration-bar-position decoration) '(:left :right)))

(defun decoration-tab-corner-radius (decoration)
  "The corner rounding DECORATION gives a detached tab slot fill, in layout pixels.

A negative :TAB-BAR-CORNER-RADIUS -- -1 is the default -- follows the frame's :RADIUS,
which keeps a configuration that sets only the window radius square or round alike."
  (let ((value (decoration-tab-bar-corner-radius decoration)))
    (if (and (integerp value) (not (minusp value)))
        value
        (max 0 (decoration-radius decoration)))))

(defun decoration-effective-gap (decoration)
  "DECORATION's bar-to-window gap in layout pixels.

Only :ATTACH :NONE separates the bar from its window; :JOINED and :FRAMED have none.  A
negative gap -- normally -1, follow the layout gap -- is treated as zero when a
decoration is measured on its own, because resolving it needs the frame's group; a
settled frame carries the layout's gap in its resolved decoration."
  (if (eq (decoration-attach decoration) :none)
      (max 0 (decoration-gap decoration))
      0))

(defun client-decoration-title (client)
  "CLIENT's title, else its application id, else the empty string.

The title is what a person reads, and the application id is the honest second choice: a
client that sets no title still says what it is."
  (or (and client (cf:window-title client)) ""))

(defun tab-label (format client index)
  "CLIENT's tab label with FORMAT's placeholders filled in at 1-based INDEX.

{title} is the client's title, falling back to its application id; {app_id} is the
application id alone; {index} is the tab's 1-based position.  An empty FORMAT draws no
text, and any other braces or characters are copied through unchanged.  Returns the
label string."
  (if (zerop (length format))
      ""
      (let* ((shell (and (typep client 'srv:surface)
                         (srv:surface-shell-surface client)))
             (role (and shell (srv:xdg-surface-role shell)))
             (raw-app-id (and (typep role 'srv:xdg-toplevel)
                              (srv:xdg-toplevel-app-id role)))
             (app-id (if (and (stringp raw-app-id) (plusp (length raw-app-id)))
                         raw-app-id
                         ""))
             (title (client-decoration-title client))
             (index-text (princ-to-string (1+ index)))
            (parts '())
            (start 0)
            (length (length format)))
        (loop
          (let ((open (position #\{ format :start start)))
            (cond
              ((null open)
               (push (subseq format start) parts)
               (return))
              ((and (<= (+ open 7) length)
                    (string= format "{title}" :start1 open :end1 (+ open 7)))
               (push (subseq format start open) parts)
               (push title parts)
               (setf start (+ open 7)))
              ((and (<= (+ open 8) length)
                    (string= format "{app_id}" :start1 open :end1 (+ open 8)))
               (push (subseq format start open) parts)
               (push app-id parts)
               (setf start (+ open 8)))
              ((and (<= (+ open 7) length)
                    (string= format "{index}" :start1 open :end1 (+ open 7)))
               (push (subseq format start open) parts)
               (push index-text parts)
               (setf start (+ open 7)))
              (t
               (push (subseq format start (1+ open)) parts)
               (setf start (1+ open))))))
        (apply #'concatenate 'string (nreverse parts)))))

(defun frame-title-text (frame)
  "The text FRAME's bar shows for its shown client.

An empty frame answers the empty string, which is a bar with no text rather than a bar
with nothing to say."
  (client-decoration-title (frame-shown-client frame)))

(defun client-prefers-client-side-decoration-p (client)
  "True when CLIENT draws its own window decorations.

The answer is the mode the compositor configured, which is not always the mode the client
asked for: a session that expects client-side decorations answers :CLIENT-SIDE to every
request, and the frame has to follow the answer or it draws a second title bar.  A
toplevel nothing has configured yet falls back to the mode it asked for, which is what a
client with a decoration object that has not been answered is.  A client that never bound
zxdg_decoration_manager_v1 has no preference at all and answers NIL: the compositor's
default applies."
  (let* ((shell (and client (srv:surface-shell-surface client)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (and (typep toplevel 'srv:xdg-toplevel)
         (eq (or (srv:xdg-toplevel-decoration-mode-in-force toplevel)
                 (srv:xdg-toplevel-decoration-mode toplevel))
             :client-side))))

(defun client-negotiated-server-side-decoration-p (client)
  "True when CLIENT's decoration negotiation selected server-side decorations.

A client that never created an xdg-decoration object never negotiated and answers NIL,
which is what :NEGOTIATED needs: the mode draws for a window whose decoration was
answered :SERVER-SIDE, and not merely for one that has no preference."
  (let* ((shell (and client (srv:surface-shell-surface client)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (and (typep toplevel 'srv:xdg-toplevel)
         (eq (srv:xdg-toplevel-decoration-mode-in-force toplevel) :server-side))))

(defun client-fullscreen-p (client)
  "True when CLIENT's xdg_toplevel is in real fullscreen.

A client with no surface or no toplevel role answers NIL, so an empty frame or a
non-toplevel surface is never fullscreen.  A windowed fullscreen keeps the client's
fullscreen state and ordinary slot, size and chrome, so the compositor's layout,
decoration, smart-hide and focused-window policies treat it as an ordinary window
(D330).  The answer is the protocol state the compositor set, not a client request
that was refused."
  (let* ((shell (and (typep client 'srv:surface)
                     (srv:surface-shell-surface client)))
         (toplevel (and shell (srv:xdg-surface-role shell))))
    (and (typep toplevel 'srv:xdg-toplevel)
         (srv:xdg-toplevel-fullscreen-p toplevel)
         (not (and (typep client 'cf:cf-surface)
                   (cf:surface-windowed-fullscreen-p client))))))

(defun frame-fullscreen-p (frame)
  "True when FRAME's shown client is fullscreen."
  (client-fullscreen-p (frame-shown-client frame)))

(defun frame-drawing-decoration (frame)
  "The decoration FRAME draws with: its own, unless its shown client draws its own chrome.

A fullscreen frame draws no border, bar, outer ring, corner radius or shadow: the
client fills the frame's area and the frame's background is the fullscreen backdrop
policy's business (D304).  An edges-maximized frame draws no border, outer ring, corner
radius or shadow, keeping only the title bar the decoration asked for (D313).  Otherwise
a frame whose bar mode is :AUTO consults the
client's decoration preference: a client that asked for client-side decorations draws
its own title bar, so the frame draws the border and no bar, and the client gets the
whole frame content.  A client that never asked has no preference, and a bar with a
title is the better default.  :NEGOTIATED is stricter: it draws a bar only when the
client's negotiation actually selected server-side decorations, so a client that never
negotiated, or was answered client-side, gets no bar.  :ALWAYS and :NEVER do not
consult the client at all.  The answer changes the content inset as well as the
drawing, which is why the layout asks this and not only the bar."
  (let ((decoration (or (frame-decoration frame) +plain-decoration+)))
    (cond
      ((frame-fullscreen-p frame)
       (decoration-over decoration
                        (list :border-width 0 :outer-border-width 0
                              :bar :never :radius 0 :shadow-enabled nil)))
      ((and (frame-maximized-p frame) (frame-maximize-to-edges-p frame))
       ;; The edges variant fills the usable area without borders, rounding or shadow;
       ;; an enabled title bar stays at the top of that area, reserving its height, so the
       ;; restore control (or the title) remains where the person left it (D313).
       (decoration-over decoration
                        (list :border-width 0 :outer-border-width 0
                              :radius 0 :shadow-enabled nil)))
      ((and (eq (decoration-bar decoration) :auto)
            (client-prefers-client-side-decoration-p (frame-shown-client frame)))
       (decoration-over decoration (list :bar :never)))
      ((and (eq (decoration-bar decoration) :negotiated)
            (not (client-negotiated-server-side-decoration-p
                  (frame-shown-client frame))))
       (decoration-over decoration (list :bar :never)))
      ((and (decoration-hide-when-single decoration)
            (<= (length (frame-stack frame)) 1))
       (decoration-over decoration (list :bar :never)))
      (t decoration))))

(defun frame-tab-clients (frame)
  "The clients FRAME shows as tabs: its stack when it holds more than one, else NIL.

One client is a title, several are a tab strip (D163); a frame with none is an empty slot
with a bar and no text."
  (let ((stack (frame-stack frame)))
    (and (> (length stack) 1) (copy-list stack))))

(defun decoration-text-font (decoration)
  "The Pango font description DECORATION's bar text is shaped with, or NIL.

NIL means the built-in 5x7 bitmap font: an empty or missing font is not a shaped
font, and CF.TEXT falls back to the bitmap anyway when Pango is unavailable."
  (let ((font (decoration-bar-font decoration)))
    (and font (plusp (length (string-trim " " font))) font)))

(defun tab-slot-colour (decoration client shown active)
  "The slot fill colour for CLIENT's tab in DECORATION, or NIL to draw no fill.

A shown tab uses :TAB-BAR-ACTIVE in the focused frame and
:TAB-BAR-ACTIVE-UNFOCUSED in any other frame; every other tab uses
:TAB-BAR-BACKGROUND.  NIL leaves the frame or bar background visible, which is what
keeps the previous picture when the table is omitted."
  (cond
    ((and active (eq client shown)) (decoration-tab-bar-active decoration))
    ((eq client shown) (decoration-tab-bar-active-unfocused decoration))
    (t (decoration-tab-bar-background decoration))))

(defun tab-text-colour (decoration client shown active)
  "The label colour for CLIENT's tab in DECORATION.

A shown tab uses its focused or unfocused active-text colour, falling back to the
existing TITLE-COLOUR-ACTIVE or TITLE-COLOUR-INACTIVE; the other tabs use :TAB-BAR-TEXT,
falling back to TITLE-COLOUR-INACTIVE."
  (cond
    ((and active (eq client shown))
     (or (decoration-tab-bar-active-text decoration)
         (decoration-title-colour-active decoration)))
    ((eq client shown)
     (or (decoration-tab-bar-active-unfocused-text decoration)
         (decoration-title-colour-inactive decoration)))
    (t
     (or (decoration-tab-bar-text decoration)
         (decoration-title-colour-inactive decoration)))))

(defun aligned-title-offset (align room text-width)
  "The horizontal offset of TITLE text in ROOM for ALIGN.

ROOM is the space between the slot's paddings and TEXT-WIDTH the measured title.
:LEFT starts at zero, :CENTER centres the text in the room and :RIGHT pins it to the
room's right edge; text wider than the room stays at zero because the node's own maximum
width has already ellipsised it to fit."
  (case align
    (:center (max 0 (floor (- room text-width) 2)))
    (:right (max 0 (- room text-width)))
    (t 0)))

(defun tab-accent-rect (decoration tab-x tab-y tab-width tab-height)
  "The accent strip under or beside the shown tab, as (X Y WIDTH HEIGHT).

The strip sits on the side of the slot that faces the window: along the bottom of a top
bar, the top of a bottom bar, the right edge of a left bar and the left edge of a right
bar, two pixels thick."
  (case (decoration-bar-position decoration)
    (:bottom (list tab-x tab-y tab-width (min 2 tab-height)))
    (:left (list (- (+ tab-x tab-width) (min 2 tab-width)) tab-y
                 (min 2 tab-width) tab-height))
    (:right (list tab-x tab-y (min 2 tab-width) tab-height))
    (t (list tab-x (- (+ tab-y tab-height) (min 2 tab-height))
             tab-width (min 2 tab-height)))))

(defun tab-cycle-button-width (decoration bar-width)
  "The width of each cycle button in a scrolling tab strip, in layout pixels.

A button is as thick as DECORATION's bar clamped between 16 and 32 pixels, and never
more than a quarter of BAR-WIDTH, so a narrow frame still leaves room for its tabs."
  (max 1 (min (max 16 (min 32 (max 1 (decoration-bar-height decoration))))
              (max 0 (floor (max 0 bar-width) 4)))))

(defun tab-strip-bounds (count active max-tabs overflow previous-first)
  "The run of tabs a strip shows, as two values FIRST and LENGTH.

COUNT is the total tab count, ACTIVE the shown tab's index, MAX-TABS the configured cap
(0 shows every tab), OVERFLOW :SHRINK or :SCROLL, and PREVIOUS-FIRST the first slot the
last drawing showed.  A :SHRINK strip, a zero cap or a count that fits shows every tab
from zero.  A :SCROLL strip moves only as far as needed to keep ACTIVE in view, so
stepping through tabs advances the run one slot at a time."
  (let ((max-visible (if (and (eq overflow :scroll) (plusp max-tabs)) max-tabs 0)))
    (if (or (zerop max-visible) (<= count max-visible))
        (values 0 count)
        (let* ((active (max 0 (min active (1- count))))
               (first (min (max 0 previous-first) (- count max-visible))))
          (cond
            ((< active first) (setf first active))
            ((>= active (+ first max-visible))
             (setf first (1+ (- active max-visible)))))
          (values first max-visible)))))

(defun frame-tab-strip (frame decoration &optional (previous-first 0))
  "The run of tabs FRAME shows with DECORATION, as FIRST, LENGTH and SCROLLS-P.

Answers (0 0 NIL) when FRAME has fewer than two clients or DECORATION draws no bar.
SCROLLS-P is true when there are more tabs than the run shows, which is when the cycle
buttons are drawn."
  (let ((clients (frame-tab-clients frame)))
    (if (and clients (decoration-bar-drawn-p decoration))
        (let* ((showed (frame-shown-client frame))
               (active (or (position showed clients :test #'eq) 0))
               (count (length clients)))
          (multiple-value-bind (first length)
              (tab-strip-bounds count active (decoration-max-tabs decoration)
                                (decoration-overflow decoration)
                                previous-first)
            (values first length (< length count))))
        (values 0 0 nil))))

(defun tab-strip-parts (decoration bar-width scrolls)
  "Three values: BUTTON width, SLOTS-X and SLOTS-WIDTH for a bar BAR-WIDTH wide.

When SCROLLS, a cycle button and TAB-GAP sit at each end and the slots share what
remains; otherwise the whole bar is slots and the button width is zero."
  (if (not scrolls)
      (values 0 0 (max 0 bar-width))
      (let* ((button (tab-cycle-button-width decoration bar-width))
             (gap (max 0 (decoration-tab-gap decoration)))
             (slots-x (+ button gap))
             (slots-width (max 1 (- bar-width (* 2 (+ button gap))))))
        (values button slots-x slots-width))))

(defun frame-tab-layout (frame decoration x y width height &key (strip-first 0))
  "The tabs FRAME's bar shows, as a list of (CLIENT X Y WIDTH HEIGHT TEXT).

X, Y, WIDTH and HEIGHT are the frame's outer rectangle and DECORATION its values.  A
frame with fewer than two clients answers NIL: its bar is a title, not a strip.  The tabs
share the bar's inner width -- each as wide as its natural text size, capped by
TAB-MAX-WIDTH, or equally narrowed when they would not all fit -- separated by TAB-GAP.
A :SCROLL strip whose :MAX-TABS is smaller than the tab count shows only a run following
the shown tab, leaving room for the cycle buttons at the ends; STRIP-FIRST is where the
previous drawing started so the run moves one slot at a time.  TEXT is the client's label
composed from TITLE-FORMAT with its 1-based index (a single-client frame's bar is a
title, not a strip, and has no tab entries); the tab node bounds it to the space inside
the tab and ellipsises it when it is drawn.  The same list is what is drawn and what a
press is tested against, so a tab cannot look one width and be clicked at another.  A
side bar (:LEFT or :RIGHT) stacks the slots down the bar: the same arithmetic
partitions the bar's height, each slot is as tall as a horizontal slot is wide, and
its width is the bar's thickness."
  (let ((clients (frame-tab-clients frame)))
    (when (and clients (decoration-bar-drawn-p decoration))
      (let* ((bar (frame-bar-rect decoration x y width height))
             (gap (max 0 (decoration-tab-gap decoration)))
             (max-width (max 1 (decoration-tab-max-width decoration)))
             (padding (max 0 (decoration-tab-bar-padding decoration)))
             (format (decoration-title-format decoration))
             (vertical (decoration-bar-vertical-p decoration))
             (bar-x (first bar))
             (bar-y (second bar))
             (bar-width (third bar))
             (bar-height (fourth bar))
             (along (if vertical bar-height bar-width))
             (thickness (if vertical bar-width bar-height))
             (count (length clients)))
        (multiple-value-bind (first shown)
            (frame-tab-strip frame decoration strip-first)
          (multiple-value-bind (button slots-x slots-width)
              (tab-strip-parts decoration along (< shown count))
            (declare (ignore button))
            (let* ((room (- slots-width (* 2 padding)
                            (* gap (1- shown))))
                   (natural (floor (max 0 room) shown))
                   (tab-extent (max 1 (min max-width natural)))
                   (visible (subseq clients first (+ first shown))))
              (loop for client in visible
                    for offset from 0
                    for index = (+ first offset)
                    for tab-start = (+ slots-x padding
                                       (* offset (+ tab-extent gap)))
                    if vertical
                      collect (list client bar-x (+ bar-y tab-start)
                                    thickness tab-extent
                                    (tab-label format client index))
                    else
                      collect (list client (+ bar-x tab-start) bar-y
                                    tab-extent thickness
                                    (tab-label format client index))))))))))

(defun frame-tab-controls (frame decoration x y width height &optional (strip-first 0))
  "The cycle-button rectangles FRAME's scrolling tab bar draws, as (KIND X Y WIDTH HEIGHT).

KIND is :PREVIOUS or :NEXT.  Empty when the strip shows every tab or draws no bar; a
button sits at each end of the bar, across its thickness.  On a side bar the previous
button is at the top and the next at the bottom, as thick as the bar is wide."
  (let ((clients (frame-tab-clients frame)))
    (when (and clients (decoration-bar-drawn-p decoration))
      (multiple-value-bind (first length scrolls)
          (frame-tab-strip frame decoration strip-first)
        (declare (ignore first length))
        (when scrolls
          (let* ((bar (frame-bar-rect decoration x y width height))
                 (bar-x (first bar))
                 (bar-y (second bar))
                 (bar-width (third bar))
                 (bar-height (fourth bar))
                 (vertical (decoration-bar-vertical-p decoration))
                 (along (if vertical bar-height bar-width))
                 (button (tab-cycle-button-width decoration along)))
            (if vertical
                (list (list :previous bar-x bar-y bar-width button)
                      (list :next bar-x (- (+ bar-y bar-height) button)
                            bar-width button))
                (list (list :previous bar-x bar-y button bar-height)
                      (list :next (- (+ bar-x bar-width) button) bar-y
                            button bar-height)))))))))

(defun resolved-button-size (decoration thickness)
  "The side of a title-bar button in DECORATION for a bar THICKNESS pixels thick.

A positive :BUTTON-SIZE is clamped to the bar's thickness; the default -1 derives a
button inset from the bar's edge, preserving the space above and below it."
  (let ((size (decoration-button-size decoration)))
    (if (and (integerp size) (plusp size))
        (max 1 (min size (max 1 thickness)))
        (max 1 (- thickness 8)))))

(defun resolved-button-padding (decoration size thickness)
  "The edge padding of the title-bar button row in DECORATION.

A negative :BUTTON-PADDING follows the vertical space around a button of SIZE in a bar
of THICKNESS; an explicit value is kept non-negative."
  (let ((padding (decoration-button-padding decoration)))
    (if (and (integerp padding) (not (minusp padding)))
        padding
        (max 0 (floor (- thickness size) 2)))))

(defun resolved-button-corner-radius (decoration width height)
  "The corner rounding of a title-bar button fill in DECORATION.

A negative :BUTTON-CORNER-RADIUS follows the frame's :RADIUS, and any value is clamped
to half the button's smaller side so a button stays a rounded shape."
  (let ((value (decoration-button-corner-radius decoration)))
    (min (if (and (integerp value) (not (minusp value)))
             value
             (max 0 (decoration-radius decoration)))
         (floor (max 0 (min width height)) 2))))

(defun resolved-button-glyph-size (decoration button-size)
  "The side of a button's drawn symbol in DECORATION, in layout pixels.

:Button-GLYPH-SIZE -1 is half the BUTTON-SIZE; an explicit value is kept as given."
  (let ((value (decoration-button-glyph-size decoration)))
    (if (and (integerp value) (plusp value))
        value
        (max 1 (floor (max 1 button-size) 2)))))

(defun resolved-button-glyph-stroke (decoration button-size)
  "The stroke width of a button's drawn symbol in DECORATION, in layout pixels.

:Button-GLYPH-STROKE -1 is a twelfth of the BUTTON-SIZE."
  (let ((value (decoration-button-glyph-stroke decoration)))
    (if (and (realp value) (plusp value))
        value
        (max 0.5d0 (/ (max 1 button-size) 12.0d0)))))

(defun title-bar-button-colour (decoration kind)
  "The fill colour of title-bar button KIND in DECORATION."
  (case kind
    (:close (decoration-title-bar-close decoration))
    (:maximize (decoration-title-bar-maximize decoration))
    (:minimize (decoration-title-bar-minimize decoration))))

(defun title-bar-button-glyph-colour (decoration kind hover)
  "The symbol colour of title-bar button KIND in DECORATION, hovered when HOVER."
  (case kind
    (:close (if hover
                (decoration-title-bar-close-glyph-hover decoration)
                (decoration-title-bar-close-glyph decoration)))
    (:maximize (if hover
                   (decoration-title-bar-maximize-glyph-hover decoration)
                   (decoration-title-bar-maximize-glyph decoration)))
    (:minimize (if hover
                   (decoration-title-bar-minimize-glyph-hover decoration)
                   (decoration-title-bar-minimize-glyph decoration)))))

(defun frame-bar-button-layout (frame decoration x y width height)
  "The title-bar buttons FRAME draws, as a list of (KIND X Y WIDTH HEIGHT) and BLOCK-WIDTH.

A single-client frame with a horizontal bar draws the configured :BUTTONS ordered from
the title outward; the last list entry sits at the bar's outer edge.  A tab group
shows its tab strip instead and draws no window buttons.  On a narrow bar the edge
padding shrinks first, then the gap, and the innermost buttons that still do not fit
are left out, as Umbriel does.  A bar whose background and symbols are both hidden
reserves no button space.  Returns two values: the buttons and the width the row takes
from its edge."
  (let ((kinds (copy-list (decoration-buttons decoration))))
    (when (and kinds
               (frame-shown-client frame)
               (null (frame-tab-clients frame))
               (decoration-bar-drawn-p decoration)
               (not (decoration-bar-vertical-p decoration))
               (not (and (null (decoration-button-background decoration))
                         (eq (decoration-button-glyph decoration) :never))))
      (let* ((bar (frame-bar-rect decoration x y width height))
             (bar-x (first bar))
             (bar-y (second bar))
             (bar-width (third bar))
             (bar-height (fourth bar))
             (size (resolved-button-size decoration bar-height))
             (configured-gap (max 0 (decoration-button-gap decoration)))
             (configured-padding
               (resolved-button-padding decoration size bar-height)))
        ;; Buttons that cannot fit even with no padding or gap are the first to go:
        ;; those are the innermost ones, at the head of the title-outward list.
        (loop while (and kinds (> (* (length kinds) size) bar-width))
              do (pop kinds))
        (when kinds
          (let* ((count (length kinds))
                 (gap (if (> count 1)
                          (max 0 (min configured-gap
                                      (floor (- bar-width (* count size))
                                             (1- count))))
                          configured-gap))
                 (required (+ (* count size) (* (1- count) gap)))
                 (padding (max 0 (min configured-padding
                                      (- bar-width required))))
                 (left-p (eq (decoration-button-position decoration) :left))
                 (placed '()))
            (loop for kind in (reverse kinds)
                  for index from 0
                  for offset = (+ padding (* index (+ size gap)))
                  do (push (list kind
                                 (if left-p
                                     (+ bar-x offset)
                                     (- (+ bar-x bar-width) offset size))
                                 (+ bar-y (max 0 (floor (- bar-height size) 2)))
                                 size size)
                           placed))
            ;; Pushing in reverse order leaves PLACED in the configured title-outward
            ;; order, which is the order the drawing and hit tests read.
            (values placed (+ padding required))))))))

(defun frame-title-area (frame decoration x y width height)
  "The horizontal room FRAME's bar gives its title, as X and WIDTH.

A single-client bar with buttons reserves the button row and its block width, so an
aligned title never runs under the buttons; a tab strip or a buttonless bar keeps the
bar's label padding alone.  A side bar stacks its slots vertically and keeps the bar's
full thickness for the title (its buttons are not drawn there)."
  (let* ((bar (frame-bar-rect decoration x y width height))
         (bar-x (first bar))
         (bar-width (third bar))
         (padding (max 0 (decoration-tab-bar-padding decoration))))
    (if (decoration-bar-vertical-p decoration)
        (values (+ bar-x padding)
                (max 0 (- bar-width (* 2 padding))))
        (multiple-value-bind (buttons block-width)
            (frame-bar-button-layout frame decoration x y width height)
          (declare (ignore buttons))
          (let ((block (if (and block-width (eq (decoration-button-position decoration)
                                               :left))
                           block-width
                           0))
                (right-block (if (and block-width (not (eq (decoration-button-position decoration)
                                                           :left)))
                                 block-width
                                 0)))
            (values (+ bar-x padding block)
                    (max 0 (- bar-width (* 2 padding) block right-block))))))))

(defun frame-title-bar-button-at (frame x y)
  "The title-bar button kind of FRAME under (X, Y), or NIL.

The answer is computed from the rectangle and decoration the last drawing used, so
an undrawn frame or a hidden bar has no buttons to press.  The geometry is the same
list the drawing reads, so a button cannot look one size and be hit at another."
  (let* ((nodes (frame-decoration-nodes frame))
         (rect (and nodes (frame-decoration-nodes-rect nodes)))
         (decoration (and nodes (frame-decoration-nodes-decoration nodes))))
    (when (and nodes rect decoration (frame-decoration-nodes-visible nodes))
      (destructuring-bind (rx ry rw rh) rect
        (multiple-value-bind (buttons block-width)
            (frame-bar-button-layout frame decoration rx ry rw rh)
          (declare (ignore block-width))
          (dolist (button buttons)
            (destructuring-bind (kind bx by bw bh) button
              (when (and (<= bx x) (< x (+ bx bw))
                         (<= by y) (< y (+ by bh)))
                (return-from frame-title-bar-button-at kind)))))))))
;;; ---------------------------------------------------------------------------
;;; The nodes a frame draws
;;; ---------------------------------------------------------------------------

(defstruct (frame-decoration-nodes (:constructor %make-frame-decoration-nodes))
  "The scene nodes one frame draws its decoration with.

SHADOW is the soft shadow behind the frame, hidden when the decoration draws none;
BACKGROUND is the rounded rectangle behind the window's contents; BAR-FILL is the strip
behind a bar that sits outside the window's background or fills the gap between tabs;
OUTER-BORDER is the optional outer ring stroked at the window's edge; BORDER is the
inner ring stroked inside it, the window's visible edge; TITLE is the text node a
one-client bar draws; TABS is an alist from client to that client's text node, used when
the frame holds several, and TAB-FILLS the matching alist of slot fill rectangles;
PREVIOUS-BUTTON and NEXT-BUTTON are the cycle glyphs a scrolling strip draws; HIGHLIGHT
is the accent under the shown tab.  BUTTON-FILLS and BUTTON-GLYPHS are alists from a
title-bar button kind to its fill rectangle and symbol image; BUTTON-GLYPH-KEYS caches
the last raster parameters so a unchanged sync does not allocate a new image.
HOVERED-BUTTON and PRESSED-BUTTON are the kinds the pointer is over or holding so the
symbol can appear and recolour while :BUTTON-GLYPH is :HOVER.  TAB-STRIP-FIRST remembers where the last scrolling
strip started so a step through tabs moves the run one slot at a time.  ANCHOR is the
client node the block is placed beneath, so the block follows the tab the frame shows.
RECT, ACTIVE, VISIBLE and DECORATION are the values the last drawing used, which is what
lets a commit redraw a bar without being told the frame's geometry again.  SCENE is the
scene the nodes belong to."
  (scene nil)
  (shadow nil)
  (background nil)
  (bar-fill nil)
  (outer-border nil)
  (border nil)
  (title nil)
  (tabs nil)
  (tab-fills nil)
  (previous-button nil)
  (next-button nil)
  (button-fills nil)
  (button-glyphs nil)
  (button-glyph-keys nil)
  (hovered-button nil)
  (pressed-button nil)
  (tab-strip-first 0)
  (highlight nil)
  ;; The unfocused-window shade and the rule-opacity target the animation
  ;; layer reads and writes; the shade is a rect node drawn between a client
  ;; and its border, hidden when its opacity is zero.
  (shade nil)
  (shade-target 0d0)
  (opacity-target 1d0)
  ;; The :DIM-BEHIND rect, drawn below the frame block over its output; it is
  ;; separate from the window's visual nodes so opacity and motion animations do
  ;; not fade, scale or slide the darkening (D320).  OUTPUT-RECT and OVERVIEW-P
  ;; are the last settle's output rectangle and overview state so a commit's
  ;; resync can place or hide the dim rect without re-resolving the output.
  (dim-behind nil)
  (output-rect nil)
  (overview-p nil)
  ;; The visual nodes a move grab faded, or NIL when no move grab is dimming the frame.
  (drag-opacity-nodes nil)
  (anchor nil)
  (rect nil)
  (active nil)
  (visible nil)
  (decoration nil))

(defun make-frame-decoration-nodes (scene)
  "The nodes a frame draws with in SCENE, created but not yet placed.

One background shape, one border shape, one text node for a title and one accent for the
shown tab, all one pixel square until the first drawing sizes them.  Tab text nodes are
created as the frame's stack grows.  None of them is hit-testable: the chrome is drawn
for its frame, not for the pointer, and the border is drawn above its client, so a node
that took the pointer would swallow every press on the window it surrounds.  Returns the
node record."
  (let* ((button-fills
           (loop for kind in '(:minimize :maximize :close)
                 collect (cons kind (scene:make-rect-node 1 1 0))))
         (button-glyphs
           (loop for kind in '(:minimize :maximize :close)
                 collect (cons kind
                               (scene:make-image-node
                                (make-array 4 :element-type '(unsigned-byte 8)
                                              :initial-element 0)
                                1 1))))
         (nodes
           (%make-frame-decoration-nodes
            :scene scene
            :shadow (scene:make-shadow-node 1 1 0)
            :background (scene:make-rect-node 1 1 0)
            :bar-fill (scene:make-rect-node 1 1 0)
            :outer-border (scene:make-rect-node 1 1 0 :thickness 1)
            :border (scene:make-rect-node 1 1 0 :thickness 1)
            :title (scene:make-text-node "")
            :previous-button (scene:make-text-node "")
            :next-button (scene:make-text-node "")
            :button-fills button-fills
            :button-glyphs button-glyphs
            :highlight (scene:make-rect-node 1 1 0)
            :shade (scene:make-rect-node 1 1 0)
            :dim-behind (scene:make-rect-node 1 1 0))))
    (dolist (node (append (list (frame-decoration-nodes-shadow nodes)
                                (frame-decoration-nodes-background nodes)
                                (frame-decoration-nodes-bar-fill nodes)
                                (frame-decoration-nodes-outer-border nodes)
                                (frame-decoration-nodes-border nodes)
                                (frame-decoration-nodes-title nodes)
                                (frame-decoration-nodes-previous-button nodes)
                                (frame-decoration-nodes-next-button nodes)
                                (frame-decoration-nodes-highlight nodes)
                                (frame-decoration-nodes-shade nodes)
                                (frame-decoration-nodes-dim-behind nodes))
                        (mapcar #'cdr button-fills)
                        (mapcar #'cdr button-glyphs)))
      (setf (scene:node-hit-test-p node) nil))
    (setf (scene:node-visible-p (frame-decoration-nodes-shadow nodes)) nil
          (scene:node-visible-p (frame-decoration-nodes-bar-fill nodes)) nil
          (scene:node-visible-p (frame-decoration-nodes-outer-border nodes)) nil
          (scene:node-visible-p (frame-decoration-nodes-previous-button nodes)) nil
          (scene:node-visible-p (frame-decoration-nodes-next-button nodes)) nil
          (scene:node-visible-p (frame-decoration-nodes-shade nodes)) nil
          (scene:node-opacity (frame-decoration-nodes-shade nodes)) 0d0
          (scene:node-visible-p (frame-decoration-nodes-dim-behind nodes)) nil)
    (dolist (node (append (mapcar #'cdr button-fills) (mapcar #'cdr button-glyphs)))
      (setf (scene:node-visible-p node) nil))
    nodes))

(defun frame-decoration-node-list (frame)
  "The decoration nodes FRAME owns, or NIL before it has been drawn.

One list for hiding, removing, fading and animating a frame's chrome, so a node added
to the decoration cannot be left behind by one of those paths."
  (let ((nodes (frame-decoration-nodes frame)))
    (when nodes
      (append (list (frame-decoration-nodes-shadow nodes)
                    (frame-decoration-nodes-background nodes)
                    (frame-decoration-nodes-bar-fill nodes)
                    (frame-decoration-nodes-outer-border nodes)
                    (frame-decoration-nodes-border nodes)
                    (frame-decoration-nodes-title nodes)
                    (frame-decoration-nodes-previous-button nodes)
                    (frame-decoration-nodes-next-button nodes)
                    (frame-decoration-nodes-highlight nodes)
                    (frame-decoration-nodes-shade nodes)
                    (frame-decoration-nodes-dim-behind nodes))
              (mapcar #'cdr (frame-decoration-nodes-tabs nodes))
              (mapcar #'cdr (frame-decoration-nodes-tab-fills nodes))
              (mapcar #'cdr (frame-decoration-nodes-button-fills nodes))
              (mapcar #'cdr (frame-decoration-nodes-button-glyphs nodes))))))

(defun decoration-nodes (frame scene)
  "FRAME's decoration nodes in SCENE, creating them on first use."
  (or (frame-decoration-nodes frame)
      (setf (frame-decoration-nodes frame) (make-frame-decoration-nodes scene))))

(defun place-decoration-nodes (nodes anchor)
  "Put NODES' rectangles and text around ANCHOR in NODES' scene.

ANCHOR is the frame's shown client node, or NIL for a frame with no visible client, in
which case the block goes to the bottom of the stack.  The background, the title, the
tab slot fills and the tabs go beneath the client, which is what makes a decoration
belong to the window it surrounds: a client raised by a click takes them with it only as
far as the block's own place in the stack allows, and a tab that is not shown has no
decoration of its own.  A bar outside the window border puts its fill below the window
background so the joined bar's extension is hidden behind the window's rounded corners.
The border is the exception and goes directly above the client: its rounded corners are
part of the ring, and the content rectangle is square at its corners, so a border drawn
underneath would be covered there by the client's own pixels -- square corners over a
rounded frame.  Above the client, the ring rounds the corner and the frame's outline is
what the person sees.  Returns NODES."
  (let* ((scene (frame-decoration-nodes-scene nodes))
         (shadow (frame-decoration-nodes-shadow nodes))
         (background (frame-decoration-nodes-background nodes))
         (bar-fill (frame-decoration-nodes-bar-fill nodes))
         (outer-border (frame-decoration-nodes-outer-border nodes))
         (border (frame-decoration-nodes-border nodes))
         (title (frame-decoration-nodes-title nodes))
         (tabs (mapcar #'cdr (frame-decoration-nodes-tabs nodes)))
         (tab-fills (mapcar #'cdr (frame-decoration-nodes-tab-fills nodes)))
         (previous-button (frame-decoration-nodes-previous-button nodes))
         (next-button (frame-decoration-nodes-next-button nodes))
         (highlight (frame-decoration-nodes-highlight nodes))
         (button-fills (mapcar #'cdr (frame-decoration-nodes-button-fills nodes)))
         (button-glyphs (mapcar #'cdr (frame-decoration-nodes-button-glyphs nodes)))
         (decoration (or (frame-decoration-nodes-decoration nodes)
                         +plain-decoration+))
         (under (if (decoration-bar-outside-p decoration)
                    (append (list shadow bar-fill background) tab-fills
                            (list title) tabs
                            (list previous-button next-button highlight)
                            button-fills button-glyphs)
                    (append (list shadow background bar-fill) tab-fills
                            (list title) tabs
                            (list previous-button next-button highlight)
                            button-fills button-glyphs))))
    (cond
      (anchor
       ;; Beneath a node is inserted immediately before it, so the order of insertion is
       ;; the order of drawing; the two border rings are placed separately, above the
       ;; client, outer then inner so the inner edge is drawn over the outer.
       (dolist (node under)
         (scene:scene-place-node-below scene node :below anchor))
       (scene:scene-place-node-above scene outer-border :above anchor)
       (scene:scene-place-node-above scene border :above outer-border))
      (t
       ;; No client to hang the chrome on: the whole block sits at the bottom of the
       ;; stack, and each insertion there goes beneath the last, so it is placed in
       ;; reverse.  The border rings sit above the window background and bar fill but
       ;; below the text.
       (let ((base (if (decoration-bar-outside-p decoration)
                       (list shadow bar-fill background)
                       (list shadow background bar-fill))))
         (dolist (node (reverse (append base (list outer-border border)
                                        tab-fills (list title) tabs
                                        (list previous-button next-button highlight)
                                        button-fills button-glyphs)))
           (scene:scene-place-node-below scene node)))))
    (setf (frame-decoration-nodes-anchor nodes) anchor))
  nodes)

(defun set-decoration-rect (node x y width height colour visible &key (radius 0)
                                                                      (thickness 0)
                                                                      (blur 0)
                                                                      (blur-options nil)
                                                                      (corner-shape :circular))
  "Draw NODE as a shape at X, Y, WIDTH, HEIGHT in COLOUR, or hide it.

RADIUS rounds the corners, CORNER-SHAPE makes them :CIRCULAR or :SMOOTH, THICKNESS
strokes the outline rather than filling it, and BLUR frosts the backdrop under the
shape before it is filled, with BLUR-OPTIONS carrying the passes and adjustments.
The same function draws a frame's background and its border.  WIDTH and HEIGHT are
at least one pixel, because a node with no size has nothing to draw.  Returns NODE."
  (scene:set-node-position node x y)
  (scene:set-node-size node (max 1 width) (max 1 height))
  (setf (scene:rect-node-color node) colour
        (scene:rect-node-radius node) radius
        (scene:rect-node-corner-shape node) corner-shape
        (scene:rect-node-thickness node) thickness
        (scene:rect-node-blur node) blur
        (scene:rect-node-blur-options node) blur-options
        (scene:node-visible-p node) (and visible t))
  node)

(defun ensure-tab-node (nodes client)
  "NODES' text node for CLIENT, creating it when the frame's stack grew.

Returns two values: the node, and true when it was made now.  A node is kept for each
client so that rotating tabs reuses the rasters instead of allocating one per drawing."
  (let ((entry (assoc client (frame-decoration-nodes-tabs nodes) :test #'eq)))
    (if entry
        (values (cdr entry) nil)
        (let ((node (scene:make-text-node "")))
          (setf (scene:node-hit-test-p node) nil)
          (push (cons client node) (frame-decoration-nodes-tabs nodes))
          (values node t)))))

(defun ensure-tab-fill-node (nodes client)
  "NODES' slot fill rectangle for CLIENT's tab, creating it when needed.

A rectangle is kept per visible tab so a focus change recolours it instead of creating a
new node every sync.  It is hidden until a :TAB-BAR-* colour gives it a fill."
  (let ((entry (assoc client (frame-decoration-nodes-tab-fills nodes) :test #'eq)))
    (if entry
        (cdr entry)
        (let ((node (scene:make-rect-node 1 1 0)))
          (setf (scene:node-hit-test-p node) nil
                (scene:node-visible-p node) nil)
          (push (cons client node) (frame-decoration-nodes-tab-fills nodes))
          node))))

(defun prune-tab-nodes (nodes clients)
  "Drop NODES' text and slot-fill nodes for clients CLIENTS no longer holds.

Returns true when one was removed, which means the block has to be placed again."
  (let ((kept '())
        (kept-fills '())
        (removed nil))
    (dolist (entry (frame-decoration-nodes-tabs nodes))
      (if (member (car entry) clients :test #'eq)
          (push entry kept)
          (progn (scene:scene-remove-node (cdr entry))
                 (setf removed t))))
    (dolist (entry (frame-decoration-nodes-tab-fills nodes))
      (if (member (car entry) clients :test #'eq)
          (push entry kept-fills)
          (progn (scene:scene-remove-node (cdr entry))
                 (setf removed t))))
    (setf (frame-decoration-nodes-tabs nodes) (nreverse kept)
          (frame-decoration-nodes-tab-fills nodes) (nreverse kept-fills))
    removed))

(defun button-glyph-segment-distance (x1 y1 x2 y2 px py)
  "The distance from (PX, PY) to the segment (X1, Y1)-(X2, Y2)."
  (let* ((dx (- x2 x1))
         (dy (- y2 y1))
         (length-squared (+ (* dx dx) (* dy dy))))
    (if (zerop length-squared)
        (sqrt (+ (expt (- px x1) 2) (expt (- py y1) 2)))
        (let ((u (max 0.0d0 (min 1.0d0
                                 (/ (+ (* (- px x1) dx) (* (- py y1) dy))
                                    length-squared)))))
          (sqrt (+ (expt (- px (+ x1 (* u dx))) 2)
                   (expt (- py (+ y1 (* u dy))) 2)))))))

(defun button-glyph-distance (kind px py width height stroke)
  "The distance from (PX, PY) to the centre line of button symbol KIND.

WIDTH and HEIGHT are the symbol box and STROKE the line width.  Close draws two
diagonals, maximize an outlined square and minimize an underscore near the bottom.
Returns the distance in layout pixels; a pixel whose centre is within half the
stroke is inside the symbol."
  (let ((half (/ stroke 2.0d0))
        (w (float width 1.0d0))
        (h (float height 1.0d0)))
    (case kind
      (:close
       (let ((margin (min (* w 0.2d0) (* h 0.2d0))))
         (min (button-glyph-segment-distance margin margin
                                              (- w margin) (- h margin)
                                              px py)
              (button-glyph-segment-distance (- w margin) margin
                                              margin (- h margin)
                                              px py))))
      (:maximize
       (let* ((inset (max (* w 0.18d0) (* h 0.18d0)))
              (cx (/ w 2.0d0))
              (cy (/ h 2.0d0))
              (half-extent (- (min (/ w 2.0d0) (/ h 2.0d0)) inset))
              (dx (- (abs (- px cx)) half-extent))
              (dy (- (abs (- py cy)) half-extent)))
         (if (and (<= dx 0.0d0) (<= dy 0.0d0))
             (abs (max dx dy))
             (sqrt (+ (expt (max dx 0.0d0) 2) (expt (max dy 0.0d0) 2))))))
      (:minimize
       (let ((y (* h 0.72d0))
             (x1 (* w 0.22d0))
             (x2 (* w 0.78d0)))
         (button-glyph-segment-distance x1 y x2 y px py)))
      (t (+ half 1.0d0)))))

(defun rasterize-button-glyph (kind width height stroke colour)
  "KIND's symbol as premultiplied ARGB8888 octets, WIDTH x HEIGHT pixels.

STROKE is the line width in layout pixels and COLOUR a premultiplied 0xAARRGGBB
value.  The image is written in the little-endian B, G, R, A order the scene's
bitmap nodes and renderer expect, with antialiased coverage on the symbol's edge."
  (let ((octets (make-array (* 4 width height)
                            :element-type '(unsigned-byte 8) :initial-element 0))
        (alpha (ldb (byte 8 24) colour))
        (red (ldb (byte 8 16) colour))
        (green (ldb (byte 8 8) colour))
        (blue (ldb (byte 8 0) colour))
        (half (/ stroke 2.0d0)))
    (dotimes (py height)
      (dotimes (px width)
        (let* ((distance (button-glyph-distance kind (+ px 0.5d0) (+ py 0.5d0)
                                                width height stroke))
               (coverage (max 0.0d0 (min 1.0d0 (+ 0.5d0 (- half distance))))))
          (when (plusp coverage)
            (let ((offset (* 4 (+ px (* width py)))))
              (setf (aref octets offset) (round (* blue coverage))
                    (aref octets (+ offset 1)) (round (* green coverage))
                    (aref octets (+ offset 2)) (round (* red coverage))
                    (aref octets (+ offset 3)) (round (* alpha coverage))))))))
    octets))

(defun draw-title-bar-glyph (nodes kind glyph decoration button-width hovered-p)
  "Draw KIND's symbol in GLYPH over its button, or hide it when the mode says not."
  (let* ((mode (decoration-button-glyph decoration))
         (shown (case mode
                  (:always (plusp button-width))
                  (:hover (and hovered-p (plusp button-width)))
                  (t nil))))
    (if (not shown)
        (setf (scene:node-visible-p glyph) nil)
        (let* ((size (resolved-button-glyph-size decoration button-width))
               (stroke (resolved-button-glyph-stroke decoration button-width))
               (colour (title-bar-button-glyph-colour decoration kind hovered-p))
               (key (list kind size stroke colour))
               (cached (cdr (assoc kind (frame-decoration-nodes-button-glyph-keys nodes)))))
          (unless (equal key cached)
            (let* ((width (max 1 (min 128 size)))
                   (height width)
                   (octets (rasterize-button-glyph kind width height stroke colour)))
              (setf (scene:bitmap-node-octets glyph) octets
                    (scene:bitmap-node-source-width glyph) width
                    (scene:bitmap-node-source-height glyph) height)
              (scene:set-node-size glyph width height))
            (let ((entry (assoc kind (frame-decoration-nodes-button-glyph-keys nodes))))
              (if entry
                  (setf (cdr entry) key)
                  (push (cons kind key)
                        (frame-decoration-nodes-button-glyph-keys nodes)))))
          (setf (scene:node-visible-p glyph) t)
          glyph))))

(defun sync-frame-decoration (scene frame x y width height
                              &key (decoration (or (frame-decoration frame)
                                                   +plain-decoration+))
                                   content-rect
                                   (active nil)
                                   (visible t)
                                   (dim 0.0d0)
                                   (compositor *compositor*)
                                   (output-rect nil output-rect-p)
                                   (overview-p nil overview-p-p))
  "Draw FRAME's decoration in SCENE for the rectangle X, Y, WIDTH, HEIGHT.

DECORATION is the frame's values, ACTIVE says whether the frame holds the keyboard and
therefore which colours are used, and VISIBLE says whether the frame is on screen.
CONTENT-RECT, when given, is the frame's inner rectangle as the settle pass computed
it; when omitted it is derived from DECORATION.  A frame whose shown window has not
drawn its first buffer is not on screen, whatever the caller says: chrome around an
empty rectangle is a flash, not a frame (D246).  The frame's background, bar fill,
border, bar text, tab slot fills and tab accent are created on first use and then
moved, resized, recoloured or hidden, so the nodes outlive a layout change and the
scene's own diff repaints only what changed.  The block is re-placed around the shown
client on every sync so that a raised client carries its chrome with it.  A frame with
several clients draws one tab per client, the shown one filled and accented as the
decoration's tab-bar colours say and the rest in the inactive title colour.  Returns
FRAME."
  (let* ((nodes (decoration-nodes frame scene))
         (background (frame-decoration-nodes-background nodes))
         (bar-fill-node (frame-decoration-nodes-bar-fill nodes))
         (outer-border-node (frame-decoration-nodes-outer-border nodes))
         (border-node (frame-decoration-nodes-border nodes))
         (title (frame-decoration-nodes-title nodes))
         (highlight (frame-decoration-nodes-highlight nodes))
         (anchor (let ((client (frame-shown-client frame)))
                   (and client (cf:surface-scene-node client))))
         ;; A frame whose window has been given its slot but has not drawn yet is not
         ;; on the screen: the chrome would be a box around nothing for the round trip
         ;; between the configure and the client's first buffer, which is exactly the
         ;; flash a window opening used to be (D246).  VISIBLE itself stays the caller's
         ;; answer -- that is what the nodes remember, so the sync that follows the
         ;; first buffer draws the frame -- and ON-SCREEN-P is what gets drawn now.
         (on-screen-p (and visible
                           (let ((shown (frame-shown-client frame)))
                             (or (null shown)
                                 (and (srv:surface-mapped-p shown)
                                      (srv:surface-current-buffer shown) t)))))
         (border (max 0 (decoration-border-width decoration)))
         (outer-border (max 0 (decoration-outer-border-width decoration)))
         (border-colour (if active
                            (decoration-border-active decoration)
                            (decoration-border-inactive decoration)))
         (outer-border-colour (decoration-outer-border-colour decoration))
         (radius (max 0 (decoration-radius decoration)))
         (corner-shape (decoration-corner-shape decoration))
         (bar (frame-bar-rect decoration x y width height))
         (strip-first (nth-value 0 (frame-tab-strip
                                    frame decoration
                                    (frame-decoration-nodes-tab-strip-first nodes))))
         (tabs (progn
                 (setf (frame-decoration-nodes-tab-strip-first nodes) strip-first)
                 (frame-tab-layout frame decoration x y width height
                                   :strip-first strip-first)))
         (controls (frame-tab-controls frame decoration x y width height
                                       strip-first))
         (button-layout (frame-bar-button-layout frame decoration x y width height))
         (shown (frame-shown-client frame))
         (fullscreen (frame-fullscreen-p frame))
         (rule (and shown
                    (typep compositor 'rattoon-compositor)
                    (matching-rule shown compositor)))
         (window-effect (and rule (option-present-p rule :window-effect)
                             (getf rule :window-effect)))
         (backdrop-effect (and rule (option-present-p rule :backdrop-effect)
                               (getf rule :backdrop-effect)))
         (border-effect (and rule (option-present-p rule :border-effect)
                             (getf rule :border-effect)))
         (border-effect-unfocused
           (and rule (option-present-p rule :border-effect-unfocused)
                (getf rule :border-effect-unfocused)))
         (border-effect-active
           (and (not fullscreen)
                (or active border-effect-unfocused)
                border-effect))
         (opaque-fullscreen (and fullscreen
                                 (typep compositor 'rattoon-compositor)
                                 (compositor-opaque-fullscreen compositor)))
         (client-opaque (and shown
                             (let ((buffer (and (typep shown 'srv:surface)
                                                (srv:surface-current-buffer shown))))
                               (and buffer (cf.render:buffer-opaque-p buffer)))))
         ;; A fullscreen frame's background is its backdrop policy (D304): with
         ;; :opaque-fullscreen it is the screen's opaque background behind a translucent
         ;; fullscreen client, or hidden when the client itself is opaque (so an opaque
         ;; fullscreen dma-buf can still go straight to the plane as one draw item).
         ;; Without the option the decoration background is not painted and a configured
         ;; blur frosts only the desktop behind the transparent client.
         (background-colour
           (cond
             (opaque-fullscreen
              (or (and compositor (typep compositor 'rattoon-compositor)
                       (colour-palette-backdrop
                        (colour-palette-of compositor)))
                  (if compositor
                      (cf:compositor-background compositor)
                      #xFF000000)))
             (fullscreen #x00000000)
             (active (decoration-background-active decoration))
             (t (decoration-background-inactive decoration))))
         (background-blur
           (cond
             (opaque-fullscreen 0)
             (fullscreen (if shown (effective-blur-radius compositor decoration) 0))
             (shown (effective-blur-radius compositor decoration))
             (t 0)))
         (background-visible
           (cond
             (opaque-fullscreen (not client-opaque))
             (fullscreen (or (plusp background-blur) backdrop-effect))
             (t t)))
         (window (frame-window-rect decoration x y width height))
         (window-x (first window))
         (window-y (second window))
         (window-width (third window))
         (window-height (fourth window))
         (content (or content-rect
                      (multiple-value-list
                       (frame-content-rect decoration x y width height)))))
    (when output-rect-p
      (setf (frame-decoration-nodes-output-rect nodes) output-rect))
    (when overview-p-p
      (setf (frame-decoration-nodes-overview-p nodes) overview-p))
    (setf (frame-decoration-nodes-scene nodes) scene
          (frame-decoration-nodes-decoration nodes) decoration
          (frame-decoration-nodes-rect nodes) (list x y width height)
          (frame-decoration-nodes-active nodes) active
          (frame-decoration-nodes-visible nodes) visible)
    (let ((client-node (and shown (cf:surface-scene-node shown))))
      (when (typep client-node 'scene:buffer-node)
        (setf (scene:node-rule-effect client-node) window-effect)))
    (prune-tab-nodes nodes (mapcar #'first tabs))
    ;; The text and slot-fill nodes have to exist before the block is placed, and the
    ;; block has to be placed before anything is positioned: placing it puts its nodes at
    ;; the anchor, which is the origin until the drawing below moves them.  So the
    ;; placement comes first and the rectangles after it -- the other order leaves the
    ;; background and the border of a frame that is drawn for the first time at the
    ;; output's origin, at the right size, until the next layout moves them (D217).
    (dolist (tab tabs)
      (destructuring-bind (client tab-x tab-y tab-width tab-height text) tab
        (declare (ignore tab-x tab-y tab-width tab-height text))
        (ensure-tab-node nodes client)
        (ensure-tab-fill-node nodes client)))
    ;; The block is placed around its client on every sync, not only when the nodes are
    ;; made: a window that is focused, clicked or mapped has its client node raised to
    ;; the top of the stack, and its background, title, tab accent and border must
    ;; travel with it.  Left behind, the chrome stays under the other windows while the
    ;; client is over them, so overlapping windows show one frame's border around
    ;; another frame's pixels (D249).  Re-placing puts the background, title, tabs and
    ;; accent directly beneath the anchor and the border directly above it, wherever the
    ;; client now is; when nothing moved the order is the same and the scene's diff sees
    ;; no change.
    (place-decoration-nodes nodes anchor)
    ;; The dim-behind rect sits below the whole frame block, covering the frame's
    ;; output, so everything below this window darkens while the window and windows
    ;; above it draw at full brightness.  It is placed after the block so a raise
    ;; carries the darkening directly under its shadow; the output rect and overview
    ;; flag are remembered for commit-time resyncs that have no settle geometry.
    (let* ((dim-node (frame-decoration-nodes-dim-behind nodes))
           (dim-behind (max 0d0 (min 1d0 (float (decoration-dim-behind decoration) 1d0))))
           (rect (frame-decoration-nodes-output-rect nodes))
           (overview (frame-decoration-nodes-overview-p nodes)))
      (if (and on-screen-p shown rect (plusp dim-behind) (not overview))
          (progn
            (scene:scene-place-node-below scene dim-node
                                          :below (frame-decoration-nodes-shadow nodes))
            (set-decoration-rect dim-node
                                 (first rect) (second rect)
                                 (third rect) (fourth rect)
                                 (logior (ash (round (* 255 dim-behind)) 24) 0)
                                 t :radius 0))
          (setf (scene:node-visible-p dim-node) nil)))
    (let ((shadow-node (frame-decoration-nodes-shadow nodes))
          (shadow-blur (max 0 (decoration-shadow-blur decoration)))
          (shadow-colour (decoration-shadow-colour decoration)))
      (when shadow-node
        (scene:set-node-position shadow-node
                                 (+ window-x (decoration-shadow-x decoration))
                                 (+ window-y (decoration-shadow-y decoration)))
        (scene:set-node-size shadow-node (max 1 window-width)
                             (max 1 window-height))
        (setf (scene:shadow-node-radius shadow-node) radius
              (scene:shadow-node-corner-shape shadow-node) corner-shape
              (scene:shadow-node-blur shadow-node) shadow-blur
              (scene:shadow-node-colour shadow-node) shadow-colour
              (scene:node-visible-p shadow-node)
              (and on-screen-p shown
                   (decoration-shadow-enabled decoration)
                   (plusp shadow-blur)
                   (plusp (ldb (byte 8 24) shadow-colour))))))
    (set-decoration-rect background window-x window-y window-width window-height
                         background-colour
                         (and on-screen-p background-visible)
                         :radius radius
                         :corner-shape corner-shape
                         :blur background-blur
                         :blur-options (and (plusp background-blur)
                                            (blur-render-options compositor decoration)))
    (setf (scene:rect-node-backdrop-effect background) backdrop-effect)
    ;; The background blur may be masked by the client content's alpha (D321): when
    ;; the rule asks for a threshold and a shown client draws, the mask maps the
    ;; client's whole buffer into the content rectangle and applies only there, so a
    ;; title bar above the content keeps its blur.  The relative rectangles are in
    ;; the background node's own layout coordinates, which the scene turns into
    ;; device pixels when it builds the draw item.
    (let* ((threshold (max 0d0 (min 1d0
                                    (float (decoration-blur-ignore-alpha decoration) 1d0))))
           (mask-p (and on-screen-p shown anchor (plusp background-blur)
                        (plusp threshold)))
           (geometry (and mask-p (window-geometry-clip shown)))
           (content-x (first content))
           (content-y (second content))
           (content-width (third content))
           (content-height (fourth content)))
      (when mask-p
        (multiple-value-bind (layout-width layout-height)
            (scene:surface-layout-size shown)
          (let ((gx (or (first geometry) 0))
                (gy (or (second geometry) 0)))
            (setf (scene:rect-node-blur-mask-rect background)
                  (list (- (- content-x gx) window-x)
                        (- (- content-y gy) window-y)
                        layout-width layout-height)
                  (scene:rect-node-blur-mask-clip background)
                  (list (- content-x window-x)
                        (- content-y window-y)
                        content-width content-height)))))
      (setf (scene:rect-node-blur-mask-surface background) (and mask-p shown)
            (scene:rect-node-blur-mask-threshold background)
            (if mask-p threshold 0.0d0))
      (unless mask-p
        (setf (scene:rect-node-blur-mask-rect background) nil
              (scene:rect-node-blur-mask-clip background) nil)))
    (let* ((outside (decoration-bar-outside-p decoration))
           (bar-gap-colour (decoration-tab-bar-gap decoration))
           (bar-fill-colour (if (and tabs bar-gap-colour)
                                bar-gap-colour
                                background-colour))
           (bar-fill-visible
             (and on-screen-p bar
                  (or outside (and tabs bar-gap-colour))))
           (position (decoration-bar-position decoration))
           (bar-radius 0)
           (fill-rect (and bar
                           (list (first bar) (second bar)
                                 (third bar) (fourth bar)))))
      (when bar
        (cond
          ((eq (decoration-attach decoration) :none)
           (setf bar-radius
                 (min (decoration-tab-corner-radius decoration)
                      (floor (max 0 (min (third bar) (fourth bar))) 2))))
          ((eq (decoration-attach decoration) :joined)
           (setf bar-radius (min radius
                                 (floor (max 0 (min (third bar) (fourth bar))) 2)))
           ;; A joined bar runs a radius behind the window's rounded seam corners so
           ;; the seam reads straight even though a rectangle node rounds every corner.
           (case position
             (:bottom
              (let ((fy (max y (- (second bar) bar-radius))))
                (setf fill-rect (list (first bar) fy (third bar)
                                      (+ (fourth bar) (- (second bar) fy))))))
             (:left
              (let ((fw (min (- (+ x width) (first bar))
                             (+ (third bar) bar-radius))))
                (setf fill-rect (list (first bar) (second bar) fw (fourth bar)))))
             (:right
              (let ((fx (max x (- (first bar) bar-radius))))
                (setf fill-rect (list fx (second bar)
                                      (+ (third bar) (- (first bar) fx))
                                      (fourth bar)))))
             (t
              (let ((fh (min (- (+ y height) (second bar))
                             (+ (fourth bar) bar-radius))))
                (setf fill-rect (list (first bar) (second bar) (third bar) fh))))))))
      (if bar-fill-visible
          (destructuring-bind (fx fy fw fh) fill-rect
            (set-decoration-rect bar-fill-node fx fy fw fh bar-fill-colour t
                                 :radius bar-radius))
          (setf (scene:node-visible-p bar-fill-node) nil)))
    (set-decoration-rect outer-border-node window-x window-y window-width window-height
                         outer-border-colour
                         (and on-screen-p (plusp outer-border))
                         :radius radius :corner-shape corner-shape
                         :thickness outer-border)
    (setf (scene:rect-node-shape-effect outer-border-node)
          (and on-screen-p (plusp outer-border) border-effect-active))
    (set-decoration-rect border-node
                         (+ window-x outer-border) (+ window-y outer-border)
                         (max 1 (- window-width (* 2 outer-border)))
                         (max 1 (- window-height (* 2 outer-border)))
                         border-colour
                         (and on-screen-p (plusp border))
                         :radius (max 0 (- radius outer-border))
                         :corner-shape corner-shape
                         :thickness border)
    (setf (scene:rect-node-shape-effect border-node)
          (and on-screen-p (plusp border) border-effect-active))
    (let ((shade-node (frame-decoration-nodes-shade nodes)))
      (when shade-node
        (let ((content (or content-rect
                           (multiple-value-list
                            (frame-content-rect decoration x y width height)))))
          (destructuring-bind (content-x content-y content-width content-height) content
            (if (and on-screen-p shown anchor (plusp dim))
                (progn
                  ;; The shade sits directly above the client so it darkens content
                  ;; without darkening the border rings, with both rings above it.
                  (scene:scene-place-node-above scene shade-node :above anchor)
                  (scene:scene-place-node-above scene outer-border-node :above shade-node)
                  (scene:scene-place-node-above scene border-node :above outer-border-node)
                  (set-decoration-rect shade-node content-x content-y
                                       content-width content-height
                                       (logior (ash (round (* 255 (max 0d0 (min 1d0 dim))))
                                                    24)
                                               0)
                                       t :radius 0))
                (progn
                  (scene:scene-remove-node shade-node)
                  (set-decoration-rect shade-node content-x content-y content-width
                                       content-height 0 nil :radius 0)))))))
    (dolist (tab tabs)
      (destructuring-bind (client tab-x tab-y tab-width tab-height text) tab
        (multiple-value-bind (node made) (ensure-tab-node nodes client)
          (declare (ignore made))
          (let* ((padding (max 0 (decoration-tab-bar-padding decoration)))
                 (room (max 0 (- tab-width (* 2 padding))))
                 (fill (ensure-tab-fill-node nodes client))
                 (fill-colour (tab-slot-colour decoration client shown active))
                 (fill-radius (if (eq (decoration-attach decoration) :none)
                                  (min (decoration-tab-corner-radius decoration)
                                       (floor (max 0 (min tab-width tab-height)) 2))
                                  0)))
            (if (and on-screen-p fill-colour)
                (set-decoration-rect fill tab-x tab-y tab-width tab-height
                                     fill-colour t :radius fill-radius)
                (setf (scene:node-visible-p fill) nil))
            (setf (scene:text-node-text node) text
                  (scene:text-node-font node) (decoration-text-font decoration)
                  (scene:text-node-max-width node) room
                  (scene:text-node-colour node)
                  (tab-text-colour decoration client shown active))
            (scene:set-node-position
             node
             (+ tab-x padding
                (aligned-title-offset (decoration-title-align decoration)
                                      room (scene:node-width node)))
             (+ tab-y (max 0 (floor (- tab-height
                                       (scene:node-height node))
                                    2)))))
          (setf (scene:node-visible-p node) (and on-screen-p (plusp (length text)))))))
    (dolist (entry (list (cons :previous
                               (frame-decoration-nodes-previous-button nodes))
                         (cons :next (frame-decoration-nodes-next-button nodes))))
      (destructuring-bind (kind . node) entry
        (let ((control (find kind controls :key #'first)))
          (if (and on-screen-p control)
              (destructuring-bind (control-kind control-x control-y
                                   control-width control-height)
                  control
                (declare (ignore control-kind))
                (let ((room (max 0 (- control-width (* 2 +bar-text-padding+)))))
                  (setf (scene:text-node-text node)
                        (if (eq kind :previous)
                            (if (decoration-bar-vertical-p decoration) "▴" "‹")
                            (if (decoration-bar-vertical-p decoration) "▾" "›"))
                        (scene:text-node-font node) (decoration-text-font decoration)
                        (scene:text-node-max-width node) room
                        (scene:text-node-colour node)
                        (or (decoration-tab-bar-text decoration)
                            (if active
                                (decoration-title-colour-active decoration)
                                (decoration-title-colour-inactive decoration))))
                  (scene:set-node-position
                   node
                   (+ control-x
                      (max 0 (floor (- control-width (scene:node-width node)) 2)))
                   (+ control-y
                      (max 0 (floor (- control-height (scene:node-height node)) 2))))
                  (setf (scene:node-visible-p node)
                        (and (plusp room) (plusp (length (scene:text-node-text node)))))))
              (progn
                (setf (scene:text-node-text node) ""
                      (scene:node-visible-p node) nil))))))
    (let ((hovered (frame-decoration-nodes-hovered-button nodes))
          (pressed (frame-decoration-nodes-pressed-button nodes)))
      (dolist (kind '(:minimize :maximize :close))
        (let* ((fill (cdr (assoc kind (frame-decoration-nodes-button-fills nodes))))
               (glyph (cdr (assoc kind (frame-decoration-nodes-button-glyphs nodes))))
               (button (find kind button-layout :key #'first)))
          (if (and on-screen-p button)
              (destructuring-bind (button-kind button-x button-y button-width button-height)
                  button
                (declare (ignore button-kind))
                (let* ((hovered-p (or (eq kind hovered) (eq kind pressed))))
                  (if (decoration-button-background decoration)
                      (set-decoration-rect
                       fill button-x button-y button-width button-height
                       (title-bar-button-colour decoration kind) t
                       :radius (resolved-button-corner-radius
                                decoration button-width button-height)
                       :corner-shape corner-shape)
                      (setf (scene:node-visible-p fill) nil))
                  (draw-title-bar-glyph nodes kind glyph decoration
                                        button-width hovered-p)
                  (when (scene:node-visible-p glyph)
                    (scene:set-node-position
                     glyph
                     (+ button-x
                        (floor (- button-width (scene:node-width glyph)) 2))
                     (+ button-y
                        (floor (- button-height (scene:node-height glyph)) 2))))))
              (progn
                (setf (scene:node-visible-p fill) nil
                      (scene:node-visible-p glyph) nil))))))
    (let* ((shown-tab (find shown tabs :key #'first :test #'eq))
           (shown-fill (and shown (tab-slot-colour decoration shown shown active))))
      (if (and on-screen-p bar shown-tab (null shown-fill))
          (destructuring-bind (client tab-x tab-y tab-width tab-height text) shown-tab
            (declare (ignore client text))
            (destructuring-bind (highlight-x highlight-y
                                 highlight-width highlight-height)
                (tab-accent-rect decoration tab-x tab-y tab-width tab-height)
              (set-decoration-rect highlight highlight-x highlight-y
                                    highlight-width highlight-height
                                    border-colour t)))
          (setf (scene:node-visible-p highlight) nil)))
    (if tabs
        (setf (scene:node-visible-p title) nil)
        (if (and on-screen-p bar)
            (multiple-value-bind (title-x room)
                (frame-title-area frame decoration x y width height)
              (let ((colour (if active
                                (decoration-title-colour-active decoration)
                                (decoration-title-colour-inactive decoration))))
                (setf (scene:text-node-text title) (frame-title-text frame)
                      (scene:text-node-font title) (decoration-text-font decoration)
                      (scene:text-node-max-width title) room
                      (scene:text-node-colour title) colour)
                (scene:set-node-position
                 title
                 (+ title-x
                    (aligned-title-offset (decoration-title-align decoration)
                                          room (scene:node-width title)))
                 (+ (second bar) (max 0 (floor (- (fourth bar)
                                                  (scene:node-height title))
                                               2))))
                (setf (scene:node-visible-p title)
                      (and (plusp (length (frame-title-text frame))) t))))
            (progn
              (setf (scene:text-node-text title) ""
                    (scene:node-visible-p title) nil))))
    ;; The bar's background is the bar-fill node when the bar sits outside the window
    ;; background or a tab-bar gap colour paints it; otherwise the frame background is
    ;; already behind it and the text draws on that.  A frame with a bar and no client
    ;; still shows the bar's colour and border, which is what makes an empty slot visible
    ;; before it is filled.
    frame))

(defun frame-tab-at (frame x y &key (wrap t) slots-only)
  "The client whose tab or cycle button in FRAME contains the point X, Y, or NIL.

The bars that can be pressed are the ones that were drawn, so the answer is computed from
the rectangle and decoration the last drawing used: an undrawn frame has no tabs to hit.
A press on a scrolling strip's previous or next button answers the neighbour client the
button cycles to, wrapping at the ends when WRAP is true and answering the shown client
when NIL reaches an end (SET-TABS :WRAP-FOCUS).  SLOTS-ONLY skips the cycle buttons so a
middle click can tell a tab slot from a button."
  (let* ((nodes (frame-decoration-nodes frame))
         (rect (and nodes (frame-decoration-nodes-rect nodes)))
         (decoration (and nodes (frame-decoration-nodes-decoration nodes))))
    (when (and nodes rect decoration (frame-decoration-nodes-visible nodes))
      (destructuring-bind (rx ry rw rh) rect
        (let ((strip-first (frame-decoration-nodes-tab-strip-first nodes)))
          (dolist (tab (frame-tab-layout frame decoration rx ry rw rh
                                         :strip-first strip-first))
            (destructuring-bind (client tx ty tw th text) tab
              (declare (ignore text))
              (when (and (<= tx x) (< x (+ tx tw)) (<= ty y) (< y (+ ty th)))
                (return-from frame-tab-at client))))
          (unless slots-only
            (dolist (control (frame-tab-controls frame decoration rx ry rw rh
                                                 strip-first))
              (destructuring-bind (kind cx cy cw ch) control
                (when (and (<= cx x) (< x (+ cx cw)) (<= cy y) (< y (+ cy ch)))
                  (let* ((clients (frame-tab-clients frame))
                         (shown (frame-shown-client frame))
                         (index (or (position shown clients :test #'eq) 0))
                         (count (length clients))
                         (delta (if (eq kind :previous) -1 1)))
                    (return-from frame-tab-at
                      (and clients (plusp count)
                           (nth (if wrap
                                    (mod (+ index delta) count)
                                    (max 0 (min (+ index delta) (1- count))))
                                clients)))))))))))))

(defun frame-decoration-title (frame)
  "The text node FRAME's bar draws, or NIL before the frame has been drawn.

The node is the frame's own and outlives a title change, so a caller that wants to read
or check what the bar says asks the frame rather than searching the scene."
  (let ((nodes (frame-decoration-nodes frame)))
    (and nodes (frame-decoration-nodes-title nodes))))

(defun set-frame-dim-behind-visible (frame visible)
  "Show or hide FRAME's :DIM-BEHIND node and return FRAME.

The overview suppresses dim-behind while it is up (D320); the settle pass also
applies its own overview answer, and this lets the overview toggle without a full
layout pass.  A frame that has not drawn yet has no nodes and is left alone."
  (let ((nodes (frame-decoration-nodes frame)))
    (when nodes
      (setf (scene:node-visible-p (frame-decoration-nodes-dim-behind nodes))
            (and visible t)
            (frame-decoration-nodes-overview-p nodes) (not (and visible t)))))
  frame)

(defun hide-frame-decoration (frame)
  "Take FRAME's decoration off the screen without forgetting its geometry.

Hiding is a frame that a hidden group owns: the nodes keep their place and size so that
showing the group again draws them where they were.  The node record's VISIBLE is set to
NIL as well, because that slot is what the *last drawing* left on the screen -- and a
hidden block is not on the screen.  Without it, a title change in a hidden group redraws
the bar (RESYNC-FRAME-DECORATION, from a client's commit) with the recorded visibility,
which is still true from before the group was hidden: the frame's background, border and
old title reappear over whatever the shown group is drawing (D216).  A hidden frame's
tabs also stop being pressable, since FRAME-TAB-AT answers from the same slot.  Returns
FRAME."
  (let ((nodes (frame-decoration-nodes frame)))
    (when nodes
      (dolist (node (frame-decoration-node-list frame))
        (when node
          (setf (scene:node-visible-p node) nil)))
      (setf (frame-decoration-nodes-visible nodes) nil))
    frame))

(defun remove-frame-decoration (frame)
  "Take FRAME's decoration nodes out of the scene.

A frame that is thrown away takes its chrome with it.  Hiding would be enough for the
picture and not for the scene: an invisible node stays in the draw list, so a session
that closes and reopens windows would collect them.  Idempotent.  Returns FRAME."
  (let ((nodes (frame-decoration-nodes frame)))
    (when nodes
      (dolist (node (frame-decoration-node-list frame))
        (when node (scene:scene-remove-node node)))
      (setf (frame-decoration-nodes-tabs nodes) nil
            (frame-decoration-nodes-tab-fills nodes) nil
            (frame-decoration-nodes frame) nil)))
  frame)

(defun resync-frame-decoration (frame &optional (compositor *compositor*))
  "Draw FRAME's decoration again with the values the last drawing used.

A frame whose block is hidden stays hidden: HIDE-FRAME-DECORATION records that in the
values this reads, so a client committing in a group nobody is looking at updates a title
node that is not drawn rather than bringing the frame back (D216).

A client's title or application id can change without a layout: the client sets a new
title and commits, and the bar is the only thing that owes a different picture.  The
nodes remember the rectangle, the focus and the visibility, so the drawing is repeated
with them and only the changed text is new.  Does nothing for a frame that has never
been drawn.  Returns FRAME."
  (let* ((nodes (frame-decoration-nodes frame))
         (rect (and nodes (frame-decoration-nodes-rect nodes))))
    (when (and nodes rect)
      (destructuring-bind (x y width height) rect
        (let ((decoration (frame-decoration-nodes-decoration nodes)))
          (sync-frame-decoration (frame-decoration-nodes-scene nodes) frame x y width height
                                 :decoration decoration
                                 :content-rect (multiple-value-list
                                                (frame-content-rect decoration
                                                                     x y width height))
                                 :active (frame-decoration-nodes-active nodes)
                                 :visible (frame-decoration-nodes-visible nodes)
                                 :compositor compositor))))
    frame))

;;; ---------------------------------------------------------------------------
;;; Configuring the chrome
;;; ---------------------------------------------------------------------------

(defun set-decoration (&rest options)
  "Set the chrome every frame starts from and return the plist it used.

OPTIONS are the keys MAKE-DECORATION takes -- :border-width, :outer-border-width,
:outer-border-colour, :radius, :corner-shape (:circular or :smooth), colours such as
\"#4c7899\", :shadow-enabled, :shadow-blur (:shadow-softness), :bar, :title-align,
:bar-height and the rest -- plus
:client-side, which asks the session to expect its
clients to draw their own decorations, :prefer-no-csd, which asks every window to
leave its decorations to the compositor, and :opaque-fullscreen, which draws fullscreen
windows over an opaque backdrop, ignores their rule opacity and turns off fullscreen
blur (D304).  :client-side wins when a file sets both.  :BAR
accepts :auto, :negotiated, :always and :never, with Umbriel's :on, :forced and :off as
aliases, :TITLE-ALIGN is :left, :center or :right, :TITLE-FORMAT is each tab's label
template ({title}, {app_id} and {index} are replaced), :MAX-TABS 0..64 caps a scrolling
strip (0 shows every tab), :OVERFLOW is :shrink (the default; narrow every tab to fit) or
:scroll (show a run following the shown tab with cycle buttons), :ATTACH is :framed (the
default; the bar inside the border), :joined (against the border's outer edge) or :none
(apart by :GAP, an integer from -1 to 500 where -1 follows the layout gap), :VISIBLE nil
hides every bar and :HIDE-WHEN-SINGLE t hides a frame's bar while it holds fewer than two
clients, with a hidden bar reserving no space, :BAR-POSITION is :top or :bottom
across the frame or :left or :right down its side, :TAB-BAR-PADDING an integer from 0
to 64 for the space a label keeps from either end of its slot, :TAB-BAR-CORNER-RADIUS
an integer from -1 to 100 (-1 follows the frame's :RADIUS; an attached bar rounds its
outer corners with the window's instead), :CORNER-SHAPE is :circular (the default)
or :smooth, and the :TAB-BAR-BACKGROUND, :TAB-BAR-TEXT, :TAB-BAR-ACTIVE,
:TAB-BAR-ACTIVE-TEXT, :TAB-BAR-ACTIVE-UNFOCUSED, :TAB-BAR-ACTIVE-UNFOCUSED-TEXT and
:TAB-BAR-GAP colours colour the tab slots and labels by state (NIL keeps the previous
frame or title colour, and the urgent colours are refused until urgency is tracked).
:BUTTON-POSITION is :left or :right, :BUTTONS is a duplicate-free list of :minimize,
:maximize and :close from the title outward (NIL, the default, draws none; Umbriel
draws all three), :BUTTON-SIZE is -1 or 1..128 (-1 derives it from the bar), :BUTTON-GAP
is 0..100, :BUTTON-PADDING and :BUTTON-CORNER-RADIUS are -1 or 0..100,
:BUTTON-GLYPH is :always, :hover (the default) or :never, :BUTTON-GLYPH-SIZE is -1 or
1..128, :BUTTON-GLYPH-STROKE is -1 or 0.5..16, :BUTTON-BACKGROUND false leaves only the
symbols, and the :TITLE-BAR-CLOSE, :TITLE-BAR-MAXIMIZE and :TITLE-BAR-MINIMIZE entries
and their -GLYPH and -GLYPH-HOVER colours paint the buttons.  A colour string is
converted to the renderer's premultiplied value here.  :BLUR-OPTIMIZED and :DIM-BEHIND
are also accepted here (normally a window rule's top-level appearance keys, D320)."
  (let* ((compositor (config-compositor))
         (client-side (getf options :client-side))
         (prefer-no-csd (getf options :prefer-no-csd))
         (opaque-fullscreen (getf options :opaque-fullscreen))
         (plist (config-decoration-plist
                 (plist-without-keys options
                                     '(:client-side :prefer-no-csd
                                       :opaque-fullscreen)))))
    (setf (compositor-decoration-options compositor) plist
          (compositor-decoration compositor)
          (decoration-from-options compositor plist)
          (compositor-client-side-decorations compositor) (and client-side t)
          (compositor-prefer-no-csd compositor) (and prefer-no-csd t)
          (compositor-opaque-fullscreen compositor) (and opaque-fullscreen t))
    (answer-decoration-modes compositor)
    (apply-layout compositor)
    plist))

(defun set-blur (&rest options)
  "Set the session's blur policy and return the plist now in force.

OPTIONS are :ENABLED (master switch, default true), :RADIUS (0 to 100 layout
pixels a frame draws its backdrop blur with when its decoration does not name
:BLUR, default zero), (:CLIENT-REQUESTS (honor ext_background_effect_v1 regions,
default true), :OPTIMIZED (ask the renderer for its shared cached blur path,
default true; the current single-scene renderer takes the live path for either
value), :PASSES (0 to 8 separable kernel passes, default 1), :NOISE (0 to 1
deterministic grain, default 0) and :BRIGHTNESS, :CONTRAST and :SATURATION (0 to
2 multipliers, default 1).  SET-DECORATION :BLUR and a window rule's
:DECORATION :BLUR remain the per-frame override and :BLUR 0 turns blur off for
that frame.  An omitted key keeps its previous value; BEGIN-CONFIGURATION resets
every option before a reload.

    (set-blur :enabled t :radius 12 :passes 2 :noise 0.02)"
  (let* ((compositor (config-compositor))
         (settings (blur-settings-of compositor))
         (enabled (blur-settings-enabled settings))
         (radius (blur-settings-radius settings))
         (client-requests (blur-settings-client-requests settings))
         (optimized (blur-settings-optimized settings))
         (passes (blur-settings-passes settings))
         (noise (blur-settings-noise settings))
         (brightness (blur-settings-brightness settings))
         (contrast (blur-settings-contrast settings))
         (saturation (blur-settings-saturation settings))
         (unknown '()))
    (loop for (key value) on options by #'cddr
          do (case key
               (:enabled (setf enabled (and value t)))
               (:radius (setf radius (check-blur-radius value ":radius")))
               (:client-requests (setf client-requests (and value t)))
               (:optimized (setf optimized (and value t)))
               (:passes (setf passes (check-blur-passes value ":passes")))
               (:noise (setf noise (check-blur-range value 0 1 ":noise")))
               (:brightness (setf brightness
                                  (check-blur-range value 0 2 ":brightness")))
               (:contrast (setf contrast (check-blur-range value 0 2 ":contrast")))
               (:saturation (setf saturation
                                  (check-blur-range value 0 2 ":saturation")))
               (otherwise (push key unknown))))
    (when unknown
      (error "unknown blur option~P ~S; SET-BLUR takes :enabled, :radius, :client-requests, :optimized, :passes, :noise, :brightness, :contrast and :saturation"
             (length unknown) (nreverse unknown)))
    (setf (blur-settings-enabled settings) enabled
          (blur-settings-radius settings) radius
          (blur-settings-client-requests settings) client-requests
          (blur-settings-optimized settings) optimized
          (blur-settings-passes settings) passes
          (blur-settings-noise settings) noise
          (blur-settings-brightness settings) brightness
          (blur-settings-contrast settings) contrast
          (blur-settings-saturation settings) saturation)
    (apply-layout compositor)
    (list :enabled enabled :radius radius :client-requests client-requests
          :optimized optimized :passes passes :noise noise
          :brightness brightness :contrast contrast :saturation saturation)))

(defun config-colour-value (value key &key optional)
  "VALUE as a palette colour for KEY, or an error naming the option.

A colour string or an already-premultiplied integer is accepted; OPTIONAL keys also
accept NIL, which means leaving the existing colour or background showing.  Any other
value signals an error whose detail names KEY."
  (let* ((option (format nil ":~(~A~)" key))
         (colour (config-decoration-colour value option)))
    (when (and (null colour) (not optional))
      (error "~A must be a colour string such as \"#RRGGBB\", not ~S" option value))
    colour))

(defun set-colors (&rest options)
  "Set the shared colour palette and return the plist now in force.

OPTIONS are keyword/value pairs named after Umbriel's [colors] tables.  The top-level
entries are :BACKGROUND, :TEXT-PRIMARY, :TEXT-MUTED, :ACCENT-PRIMARY,
:ACCENT-SECONDARY, :WARNING, :ERROR, :INSERT-HINT, :BACKDROP and :SHADOW; the border
entries :BORDER-FOCUSED, :BORDER-UNFOCUSED and :BORDER-OUTER; the overview entries
:OVERVIEW-BACKGROUND-TINT, :OVERVIEW-WORKSPACE-BACKGROUND, :OVERVIEW-BADGE and
rattoon's own :OVERVIEW-FRAME; the title-bar entries :TITLE-BAR-BACKGROUND,
:TITLE-BAR-BACKGROUND-UNFOCUSED, :TITLE-BAR-TEXT, :TITLE-BAR-TEXT-UNFOCUSED and the
button colours :TITLE-BAR-CLOSE, :TITLE-BAR-CLOSE-GLYPH,
:TITLE-BAR-CLOSE-GLYPH-HOVER, :TITLE-BAR-MAXIMIZE, :TITLE-BAR-MAXIMIZE-GLYPH,
:TITLE-BAR-MAXIMIZE-GLYPH-HOVER, :TITLE-BAR-MINIMIZE, :TITLE-BAR-MINIMIZE-GLYPH and
:TITLE-BAR-MINIMIZE-GLYPH-HOVER; and the tab-bar entries :TAB-BAR-BACKGROUND,
:TAB-BAR-TEXT, :TAB-BAR-ACTIVE, :TAB-BAR-ACTIVE-TEXT,
:TAB-BAR-ACTIVE-UNFOCUSED, :TAB-BAR-ACTIVE-UNFOCUSED-TEXT and :TAB-BAR-GAP.

The border, shadow and title-bar entries are the defaults a frame's decoration starts
from, so SET-DECORATION and a window rule's :DECORATION plist still win over the
palette and a reload that names no decoration key follows the palette.  The overview
reads its text, warning, error, insert-hint and overview entries; :BACKDROP, when set
(a colour rather than NIL), is the backdrop behind an opaque fullscreen window.
:BACKGROUND, :ACCENT-PRIMARY and :ACCENT-SECONDARY are kept in the shared palette for
surfaces rattoon does not draw yet.  :BACKDROP and the tab-bar entries accept NIL;
every other key needs a colour string or premultiplied integer.  An omitted key keeps
its previous value; BEGIN-CONFIGURATION restores the defaults before a reload.

:TAB-BAR-URGENT and :TAB-BAR-URGENT-TEXT are refused by name until rattoon tracks
urgency for hidden tabs.

    (set-colors :text-primary \"#e8e8ea\" :border-focused \"#7aa3ff\")"
  (let* ((compositor (config-compositor))
         (palette (colour-palette-of compositor))
         (updates '()))
    (loop for (key value) on options by #'cddr
          do (case key
               ((:tab-bar-urgent :tab-bar-urgent-text)
                (error "~S is not supported yet: rattoon has no urgency state for hidden tabs"
                       key))
               ((:backdrop :tab-bar-background :tab-bar-text :tab-bar-active
                 :tab-bar-active-text :tab-bar-active-unfocused
                 :tab-bar-active-unfocused-text :tab-bar-gap)
                (push (cons key (config-colour-value value key :optional t))
                      updates))
               ((:background :text-primary :text-muted :accent-primary
                 :accent-secondary :warning :error :insert-hint :shadow
                 :border-focused :border-unfocused :border-outer
                 :overview-background-tint :overview-workspace-background
                 :overview-badge :overview-frame
                 :title-bar-background :title-bar-background-unfocused
                 :title-bar-text :title-bar-text-unfocused
                 :title-bar-close :title-bar-close-glyph
                 :title-bar-close-glyph-hover
                 :title-bar-maximize :title-bar-maximize-glyph
                 :title-bar-maximize-glyph-hover
                 :title-bar-minimize :title-bar-minimize-glyph
                 :title-bar-minimize-glyph-hover)
                (push (cons key (config-colour-value value key)) updates))
               (otherwise
                (error "unknown colour option ~S; SET-COLORS takes the shared palette keys"
                       key))))
    (dolist (update (nreverse updates))
      (let ((key (car update))
            (value (cdr update)))
        (case key
          (:background (setf (colour-palette-background palette) value))
          (:text-primary (setf (colour-palette-text-primary palette) value))
          (:text-muted (setf (colour-palette-text-muted palette) value))
          (:accent-primary (setf (colour-palette-accent-primary palette) value))
          (:accent-secondary (setf (colour-palette-accent-secondary palette) value))
          (:warning (setf (colour-palette-warning palette) value))
          (:error (setf (colour-palette-error palette) value))
          (:insert-hint (setf (colour-palette-insert-hint palette) value))
          (:backdrop (setf (colour-palette-backdrop palette) value))
          (:shadow (setf (colour-palette-shadow palette) value))
          (:border-focused (setf (colour-palette-border-focused palette) value))
          (:border-unfocused (setf (colour-palette-border-unfocused palette) value))
          (:border-outer (setf (colour-palette-border-outer palette) value))
          (:overview-background-tint
           (setf (colour-palette-overview-background-tint palette) value))
          (:overview-workspace-background
           (setf (colour-palette-overview-workspace-background palette) value))
          (:overview-badge (setf (colour-palette-overview-badge palette) value))
          (:overview-frame (setf (colour-palette-overview-frame palette) value))
          (:title-bar-background
           (setf (colour-palette-title-bar-background palette) value))
          (:title-bar-background-unfocused
           (setf (colour-palette-title-bar-background-unfocused palette) value))
          (:title-bar-text (setf (colour-palette-title-bar-text palette) value))
          (:title-bar-text-unfocused
           (setf (colour-palette-title-bar-text-unfocused palette) value))
          (:title-bar-close
           (setf (colour-palette-title-bar-close palette) value))
          (:title-bar-close-glyph
           (setf (colour-palette-title-bar-close-glyph palette) value))
          (:title-bar-close-glyph-hover
           (setf (colour-palette-title-bar-close-glyph-hover palette) value))
          (:title-bar-maximize
           (setf (colour-palette-title-bar-maximize palette) value))
          (:title-bar-maximize-glyph
           (setf (colour-palette-title-bar-maximize-glyph palette) value))
          (:title-bar-maximize-glyph-hover
           (setf (colour-palette-title-bar-maximize-glyph-hover palette) value))
          (:title-bar-minimize
           (setf (colour-palette-title-bar-minimize palette) value))
          (:title-bar-minimize-glyph
           (setf (colour-palette-title-bar-minimize-glyph palette) value))
          (:title-bar-minimize-glyph-hover
           (setf (colour-palette-title-bar-minimize-glyph-hover palette) value))
          (:tab-bar-background
           (setf (colour-palette-tab-bar-background palette) value))
          (:tab-bar-text (setf (colour-palette-tab-bar-text palette) value))
          (:tab-bar-active (setf (colour-palette-tab-bar-active palette) value))
          (:tab-bar-active-text
           (setf (colour-palette-tab-bar-active-text palette) value))
          (:tab-bar-active-unfocused
           (setf (colour-palette-tab-bar-active-unfocused palette) value))
          (:tab-bar-active-unfocused-text
           (setf (colour-palette-tab-bar-active-unfocused-text palette) value))
          (:tab-bar-gap (setf (colour-palette-tab-bar-gap palette) value)))))
    ;; A blanked screen cleared to the palette's :BACKGROUND follows a palette change
    ;; unless SET-IDLE-POLICY named an explicit :BLANK-COLOUR (D357).  The helper lives
    ;; in COMPOSITOR, which is loaded after this file.
    (when (fboundp 'sync-blank-background)
      (funcall 'sync-blank-background compositor))
    (when (compositor-decoration-options compositor)
      (setf (compositor-decoration compositor)
            (decoration-from-options compositor
                                     (compositor-decoration-options compositor))))
    (when (compositor-overview compositor)
      (overview-refresh compositor))
    (answer-decoration-modes compositor)
    (apply-layout compositor)
    (colour-palette-plist palette)))
