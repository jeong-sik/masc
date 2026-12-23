(** The raster image formats a workspace attachment, a vision call and a provider
    request may hold. *)

type t =
  | Png
  | Jpeg
  | Gif
  | Webp

val all : t list
(** Every format, in the order the vision tool lists them to a caller. *)

val wire_mime : t -> string
(** The IANA media type, e.g. ["image/png"]. *)

val of_wire_mime : string -> t option
(** The inverse of {!wire_mime}; [None] for anything else. *)

val of_bytes : string -> t option
(** The format whose whole signature the bytes start with: eight bytes for PNG,
    [GIF87a] or [GIF89a] for GIF, [RIFF....WEBP] for WebP. The first twelve
    bytes are enough. *)
