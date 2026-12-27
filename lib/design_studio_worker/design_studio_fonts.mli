(** Custom font files that a Keeper sends with a page. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

val max_font_bytes : int
(** Maximum allowed byte size for a single uploaded font file. *)

val detect_media : string -> string option
(** Strict magic-byte and header validation for WOFF2, TTF and OTF font files.
    Returns ["font/woff2"], ["font/ttf"], or ["font/otf"]. *)

val given :
  Kit.t -> files:(string * Lane_addon_call_context.file) list -> Tools.font_file list option ->
  (Words.font list option, Reply.refusal) result
(** Once their bytes are validated and kept. [files] as in
    {!Design_studio_shared.handed_over}. *)
