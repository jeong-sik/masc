(** The colours of a picture that somebody brings along: a photograph, a poster.
    It does not say what they are for, so no draft is made of them. A Keeper
    chooses, and writes a foundation. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val answer :
  Kit.t -> files:(string * Lane_addon_call_context.file) list -> design:string -> Tools.a_file ->
  (Reply.answer, Reply.refusal) result
(** [files] as in {!Design_studio_shared.handed_over}. *)
