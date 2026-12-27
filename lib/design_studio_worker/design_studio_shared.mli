(** The folder that the Keepers share with masc. They hand over files in it. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply

val file : Kit.t -> string -> (string, Reply.refusal) result
(** The bytes of the file with this path. No link is followed, so nothing outside
    of the folder is read. *)
