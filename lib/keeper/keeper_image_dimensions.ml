(* Pixel dimensions read straight out of an image header.

   Lives beside the chat store rather than the vision tool on purpose: the
   store measures an attachment at the moment its payload is swapped for a
   [masc://] reference, and the vision tool's dependencies would close a
   module cycle through it (measured 2026-09-02 on CI: chat_store ->
   vision_tool -> ... -> approval_queue -> chat_store). This module depends
   on the header readers alone, so both may use it.

   [None] is a normal answer, not a failure: an unparseable or unhandled
   layout shows nothing rather than a guess. *)

(* PNG: delegates to {!Rgb_png.header_dimensions} so signature, 13-byte IHDR
   chunk length, and positive-dimension checks stay in one SSOT. *)
let png_dimensions bytes = Rgb_png.header_dimensions bytes

(* WebP: None. The container has three frame layouts (VP8, VP8L, VP8X) and
   each spells the canvas differently; a wrong table here would print a
   confident wrong size, which is worse than printing none. *)
let image_dimensions bytes =
  let starts prefix = String.starts_with ~prefix bytes in
  if starts Rgb_png.signature then png_dimensions bytes
  else if starts "\xff\xd8\xff" then Raster_header.jpeg_dimensions bytes
  else if starts "GIF8" then Raster_header.gif_dimensions bytes
  else None
;;
