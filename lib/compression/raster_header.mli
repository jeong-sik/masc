(** Pixel sizes read from the header of a JPEG, GIF or WebP image. {!Rgb_png}
    reads a PNG's.

    The caller has already told the format from the first bytes. Each function
    answers positive [(width, height)], or [None] when the header is cut short,
    broken or says zero. *)

val jpeg_dimensions : string -> (int * int) option
(** The size in the first frame header. *)

val gif_dimensions : string -> (int * int) option
(** The logical screen size. *)

val webp_dimensions : string -> (int * int) option
(** The canvas size of any of the three layouts: VP8, VP8L and VP8X. This one
    checks the RIFF and WEBP marks itself. *)
