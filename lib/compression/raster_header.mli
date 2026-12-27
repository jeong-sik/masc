(** Pixel sizes read from the header of an image: positive [(width, height)],
    or [None] when the header is cut short, broken or says zero. *)

val dimensions : string -> (int * int) option
(** The size of a PNG, JPEG, GIF or WebP image, told apart by its first bytes
    ({!Image_format.of_bytes}). [None] for anything else too. *)

(** {1 One format}

    For a caller that has already told the format. {!Rgb_png} reads a PNG's
    size. *)

val jpeg_dimensions : string -> (int * int) option
(** The size in the first frame header. *)

val gif_dimensions : string -> (int * int) option
(** The logical screen size. *)

val webp_dimensions : string -> (int * int) option
(** The canvas size of any of the three layouts: VP8, VP8L and VP8X. This one
    checks the RIFF and WEBP marks itself. *)
