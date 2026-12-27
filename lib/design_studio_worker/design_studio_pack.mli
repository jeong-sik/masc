(** Gives a draft out: files under a version that need nothing of the studio.
    They are kept before the version is given out, so a call that fails uses
    none. The same draft is the same release, until somebody chooses it. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val answer : Kit.t -> keeper:string -> Tools.release -> (Reply.answer, Reply.refusal) result
(** With the tar. *)
