(** The folder that the Keepers share with masc. They hand over files in it. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val file : Kit.t -> string -> (string, Reply.refusal) result
(** The bytes of the file with this path. No link is followed, so nothing outside
    of the folder is read. *)

val handed_over :
  Kit.t -> files:(string * Lane_addon_call_context.file) list -> Tools.a_file -> (string, Reply.refusal) result
(** The bytes of what was made elsewhere. [files] are those that masc sent along
    with the call, each under what the call names it by. *)
