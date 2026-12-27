(** A PNG as pixels, decoded in OCaml with [decompress.zl]: no external
    program and no file. {!Raster_header} reads just the size of a PNG or
    another image. *)

type rgba_image = {
  width : int;
  height : int;
  rgba : bytes;
      (** Row-major top-to-bottom straight RGBA, length [width * height * 4]. *)
}

val default_max_pixels : int
(** Default pixel cap (4,194,304 pixels, i.e. 2048x2048). *)

val decode_rgba :
  ?max_pixels:int -> string -> (rgba_image, string) result
(** Decode a non-interlaced PNG (color types 0 Grayscale [1/2/4/8/16-bit +
    optional tRNS], 2 RGB [8/16-bit], 3 Indexed [1/2/4/8-bit + optional tRNS],
    4 Gray+Alpha [8/16-bit], 6 RGBA [8/16-bit]; all 5 PNG scanline filters)
    into straight 8-bit RGBA pixels.

    An image over [max_pixels] is refused before any memory is set aside for
    it, and image data that inflates past what the header promises ends the
    decoding where it does. *)
