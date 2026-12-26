(** Drafts before a person, with one question. The host asks it, and brings the
    answer to the Keeper as that person's message. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val answer : Kit.t -> keeper:string -> Tools.show -> (Reply.answer, Reply.refusal) result
(** Nobody is asked before there is a picture of each draft. *)
