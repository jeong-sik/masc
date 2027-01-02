(** What a Keeper reads first: which drafts people chose, what went out, how to
    write a page, and the designs that it may enter. A cable says only that there
    is something new, so whoever is woken by it finds here what that is, whether
    or not it was let in to the design. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply

val answer : Kit.t -> guide:string -> keeper:string -> from:int option -> (Reply.answer, Reply.refusal) result
(** With [from] it is the list of what is there alone, from that line on. The
    beginning of the list is such a line, too: the guide can leave no room for
    it. *)
