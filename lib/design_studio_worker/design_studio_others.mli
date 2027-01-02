(** A design among others. The Keeper that made it lets another one in, and
    whoever is in puts it into a project, and leaves words at the elements that
    they are about. What a Keeper asks another one goes through masc, and not
    through here. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val invite : Kit.t -> keeper:string -> design:string -> string -> (Reply.answer, Reply.refusal) result
(** This Keeper comes into the design. *)

val put_into :
  Kit.t -> keeper:string -> project:string option -> string list -> (Reply.answer, Reply.refusal) result
(** All of these designs, or none of them when this Keeper may not enter one. *)

val leave : Kit.t -> keeper:string -> Tools.remark -> (Reply.answer, Reply.refusal) result
(** Beside the words of the people, and told apart from them. *)
