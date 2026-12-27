(** The tools of a Keeper, as the host offers them: their names and words, and
    how their arguments are read. *)

type t = {
  name : string;
  keeps : bool;  (** A call can write something down. *)
  says : string;
  takes : Design_studio_tools.asked Argument_shape.t;
}

val all : t list

val of_a_design : string Argument_shape.t
(** The name of one. *)
