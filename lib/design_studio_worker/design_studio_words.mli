(** All that a draft says. Its texts and pictures are named by the SHA-256 of
    their bytes. The words themselves are kept as one JSON text, so that a draft
    that says the same has the same name. *)

type part = { part : string; markup : string }
type picture = { called : string; media : string; bytes : string }
type font = { family : string; media : string; bytes : string; weight : string option; italic : bool }

type t = {
  lang : string;
  foundation : Design_studio_foundation.t option;
  sheet : string;
  parts : part list;
  pictures : picture list;
  fonts : font list;
}

val sha : string Argument_shape.t
(** 64 small hex digits. *)

(** {1 How they are written} As the engine reads them. *)

val lang : string Argument_shape.t
(** [ko], [en-GB]. *)

val part_name : string Argument_shape.t
(** [bread-day]: a page writes it as a tag, so it has a hyphen. *)

val picture_name : string Argument_shape.t
(** [loaf.webp] *)

val font_family : string Argument_shape.t
(** [Pretendard], [SUIT Variable]: safe CSS family name, not a generic keyword. *)

val font_weight : string Argument_shape.t
(** [400], [100 900]: a CSS weight or ascending range from 1 to 1000. *)

(** {1 Where they are kept} *)

val put : Design_studio_bytes.t -> t -> (string, string) result
(** Their name, once they are on the disk. The texts and pictures are there
    before them. *)

val get : Design_studio_bytes.t -> string -> (t, string) result
(** The [Error] is a whole sentence. *)

val to_ask : t -> order:string list -> Yojson.Safe.t
(** As the engine is told of them. *)
