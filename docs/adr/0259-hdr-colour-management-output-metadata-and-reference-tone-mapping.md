# D259 — HDR: colour management, output metadata and reference tone mapping

**Context.**  The Phase 7 HDR item had nothing behind it: `color-management-v1` was vendored
in `protocols/` but not compiled by `cl-wayland-protocols`, the server had no
`wp_color_manager_v1`, every buffer was assumed sRGB, and an output had no way to say what
colour encoding it expected.  The renderer seam had no conversion path between two
descriptions, so a client could not declare an HDR surface and have it drawn correctly on
an SDR output.

**The decision.**
1. **The protocol and its value type live in the server.**  `cl-wayland-server/src/color-management.lisp`
   implements `wp_color_manager_v1` at version 3: the capability events at bind, the
   parametric creator (named primaries and transfer functions, a power curve, primary
   luminance and reference white, mastering-display primaries and luminance, maximum
   content light and frame-average light, and the XML's validation errors), the predefined
   Windows-scRGB and Windows-BT.2100 descriptions, `wp_image_description_v1` with
   `ready`/`ready2` and `get_information`, `wp_color_management_output_v1` with
   `image_description_changed` followed by `wl_output.done`, surface handles whose image
   description and rendering intent are double-buffered until `wl_surface.commit` and have
   copy semantics, and surface feedback with `get_preferred`, `get_preferred_parametric`
   and `preferred_changed`/`preferred_changed2`.  ICC creation raises
   `unsupported_feature` because no ICC feature is advertised.  A `color-description` value
   holds primaries in protocol units, transfer function, luminances, target volume and
   light metadata, and carries the identity the protocol uses for de-duplication; the
   framework answers `color-output-key`, `color-output-description`,
   `color-output-live-p`, `surface-preferred-image-description` and
   `surface-color-output-key`.
2. **An output's metadata is a description on the framework output.**  `headless-output`
   gains `color-description`, defaulting to BT.709 primaries with the sRGB
   `compound_power_2_4` curve and 0.2/80/80 cd/m² luminances, and `make-headless-output` /
   `add-output-global` accept `:color-description`.  `set-output-color-description` changes
   it live: it refreshes the cached record (a new identity when the description changed),
   sends `image_description_changed` + `wl_output.done` to bound colour-output objects and
   `preferred_changed2` to feedback objects on that output, and invalidates the output so
   the next frame repaints.  `make-headless-compositor` advertises the colour manager
   global.  The DRM/EDID metadata blob and connector `Colorspace` programming are not
   wired yet; that hardware half is recorded on the roadmap item.
3. **The renderer seam maps one description to another.**  `cf.render` gains a
   `color-transform` built by `color-transform-for`: two equal descriptions produce NIL
   (the byte-identical fast path), otherwise it computes a 3x3 linear-RGB matrix from the
   two sets of CIE 1931 xy primaries through XYZ, the two transfer modes (`:srgb` for
   `compound_power_2_4`, pure power for gamma22/gamma28/bt1886/set_tf_power, linear, PQ,
   HLG and Windows-scRGB), and the reference-white luminance ranges.  `transform-argb-pixel`
   is the CPU reference: it un-premultiplies, decodes, maps gamut, clamps into the output's
   max/reference range, encodes and re-premultiplies.  `composite-buffer` gains
   `:color-transform`; pixman draws the source into a destination-size scratch image,
   maps its pixels with the CPU reference and composites the result through the existing
   opacity and rounded-clip paths; GLES2 adds a colour-texture program with the same
   uniforms and equations, choosing it when a transform is present and still accepting the
   rounded-clip uniforms.  Scene buffer items compute the transform from
   `surface-image-description` and the output's description, include its signature in
   `draw-item-signature` so a description change damages the item, and pass it to the
   renderer; `render-output-frame` supplies the output's description to `scene-draw-list`.

**Consequences.**  A client can query an output's description and attach its own
parametric or predefined description to a surface, and the compositor converts HDR or
wide-gamut content into the output's encoding instead of drawing raw code values.  The
common sRGB frame is unchanged: equal descriptions skip the transform and retain the old
pixels and path.  Reference-white anchoring maps an SDR output's positive values linearly
below reference white and clips above it when the output has no headroom; a Windows-scRGB
output encodes 1.0 as 80 cd/m² and peak PQ white as R=G=B=125.  Colour management is a
framework seam, not a rattoon config option yet (no `CONFIGURE-OUTPUT` key names a
description), and the DRM backend still signals SDR.

**Evidence.**  `wayland.test.color-management` adds ten tests covering the manager's
capability events, parametric creation and its error replies, copy semantics and
double-buffered surface state, a duplicate surface handle, output metadata/info events and
change notifications (output event, `wl_output.done`, feedback identity), the primaries
matrix identity and CIE XYZ special case, PQ/Windows tone mapping with alpha, and a
PQ/BT.2020 surface reaching the pixman renderer while an sRGB surface stays on the fast
path.  `scripts/render-gles2-gate.sh` gains two checks (the colour-texture program draws
and agrees with the pixman CPU reference on a PQ/BT.2020 pixel), reporting 31 checks, 0
failed.  The full suite reports 44 suites, 1376 tests, 0 failed, 0 skipped.
