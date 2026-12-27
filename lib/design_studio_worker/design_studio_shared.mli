(** Files that a Keeper hands over: those that masc keeps, and those of the folder
    that the Keepers share with it. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val named : Tools.a_file -> string
(** As the call names it, for a refusal. *)

val handed_over :
  Kit.t -> files:(string * Lane_addon_call_context.file) list -> Tools.a_file -> (string, Reply.refusal) result
(** Its bytes. [files] are those that masc sent along with the call, each under
    what the call names it by. No link in the folder is followed, so nothing
    outside of it is read. *)
