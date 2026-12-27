(** Custom font files that a Keeper sends with a page: files of the folder that
    the Keepers share with masc. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

val max_font_bytes : int
(** Maximum allowed byte size for a single uploaded font file. *)

val detect_media : string -> string option
(** Strict magic-byte and header validation for WOFF2, TTF and OTF font files.
    Returns ["font/woff2"], ["font/ttf"], or ["font/otf"]. *)

val given : Kit.t -> Tools.font_file list option -> (Words.font list option, Reply.refusal) result
(** Once their bytes are validated and kept. *)
