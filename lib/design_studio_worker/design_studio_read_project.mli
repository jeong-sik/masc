(** A project as a Keeper reads it, so that it begins a design with what is
    there: the foundations, the parts and the other designs. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply

val answer : Kit.t -> keeper:string -> string -> from:int option -> (Reply.answer, Reply.refusal) result
(** The project with this name. [from] counts its designs. Given one, 0 too, it
    lists the designs alone. Of a design that this Keeper may not enter it says
    whose it is and what went out. *)
