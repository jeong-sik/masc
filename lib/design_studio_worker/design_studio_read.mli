(** What Keepers read: how to write, their designs, a design, a draft, an
    element. Nothing is kept or changed here, and nothing that a caller wrote
    leaves the machine: a font that is missing is not fetched. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val answer : Kit.t -> guide:string -> keeper:string -> Tools.read -> (Reply.answer, Reply.refusal) result
(** The guide says how to write a draft. *)
