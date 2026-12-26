(** What a Keeper reads first: which drafts people chose, how to write a page,
    and the designs that it may enter. A cable says only that somebody chose
    something, so whoever is woken by it finds here what that was, whether or
    not it was let in to the design. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply

val answer : Kit.t -> guide:string -> keeper:string -> from:int -> (Reply.answer, Reply.refusal) result
(** From a later one on, only the designs. *)
