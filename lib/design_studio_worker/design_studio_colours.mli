(** The colours of a picture that somebody brings along: a photograph, a poster.
    It does not say what they are for, so no draft is made of them. A Keeper
    chooses, and writes a foundation. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply

val answer : Kit.t -> design:string -> string -> (Reply.answer, Reply.refusal) result
(** Of the picture with this path in the shared folder. *)
