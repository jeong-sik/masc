(** Another Keeper's eyes on a draft. The Keeper that made a design lets another
    one in, and whoever is in leaves words at the elements that they are about.
    What a Keeper asks another one goes through masc, and not through here. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val invite : Kit.t -> keeper:string -> design:string -> string -> (Reply.answer, Reply.refusal) result
(** This Keeper comes into the design. *)

val leave : Kit.t -> keeper:string -> Tools.remark -> (Reply.answer, Reply.refusal) result
(** Beside the words of the people, and told apart from them. *)
