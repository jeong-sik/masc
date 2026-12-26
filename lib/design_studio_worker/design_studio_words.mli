(** All that a draft says. Its texts and pictures are named by the SHA-256 of
    their bytes. The words themselves are kept as one JSON text, so that a draft
    that says the same has the same name. *)

type part = { part : string; markup : string }
type picture = { called : string; media : string; bytes : string }

type t = {
  lang : string;
  foundation : Design_studio_foundation.t option;
  sheet : string;
  parts : part list;
  pictures : picture list;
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

(** {1 Where they are kept} *)

val put : Design_studio_bytes.t -> t -> (string, string) result
(** Their name, once they are on the disk. The texts and pictures are there
    before them. *)

val get : Design_studio_bytes.t -> string -> (t, string) result
(** The [Error] is a whole sentence. *)

val to_ask : t -> order:string list -> Yojson.Safe.t
(** As the engine is told of them. *)
