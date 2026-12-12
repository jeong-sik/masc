(** Pure validation shared by generated postcards and tool image previews. *)
val detect : string -> Attachment_store.supported_mime option
(** Only accepts known raster signatures, positive dimensions and a complete
    container (PNG chunk checks, JPEG/GIF trailer or WebP RIFF size).
    Full image decoding remains the viewer's responsibility. *)
