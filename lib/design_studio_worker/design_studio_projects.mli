(** The projects. Each holds designs that belong together, such as the screens
    of one site. A project is a name that its designs have, so it is there as
    long as one of them has it, and a design has one at most. *)

module Store = Design_studio_store

val name : string Argument_shape.t
(** One line, as a person writes it. *)

val put : Store.db -> design:string -> by:string option -> now:float -> string option -> (bool, string) result
(** From now on the design belongs to this project, or to none. [by]: the Keeper
    that says so, or nobody when a person does. [false]: it was so already, and
    nothing is written. *)

val of_design : Store.db -> string -> (string option, string) result

val placed : Store.db -> ((string * string) list, string) result
(** Each design that belongs to a project, with that project. The one that was
    drawn last stands first. *)

val each : (string * string) list -> (string * string list) list
(** The same by project, each with its designs, in the order in which they come. *)
