(** New drafts. All that a draft says is on the disk before anything is drawn,
    and the same call by the same Keeper makes one draft however often it comes.
    A refusal has kept nothing. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

type 'a sent := 'a * (string * Yojson.Safe.t) list
(** With the arguments by which the call is known. *)

val draw : Kit.t -> keeper:string -> Tools.draw sent -> (Reply.answer, Reply.refusal) result
val edit : Kit.t -> keeper:string -> Tools.edit sent -> (Reply.answer, Reply.refusal) result
