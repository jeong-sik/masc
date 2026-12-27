(** What Keepers see: a draft, a page or an element of one, or several beside
    each other. Nothing is kept or changed, and a font that is missing is not
    fetched. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val answer : Kit.t -> keeper:string -> Tools.look -> (Reply.answer, Reply.refusal) result
