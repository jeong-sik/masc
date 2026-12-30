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

val a_keeper : string Argument_shape.t
(** The name of one. The worker does not know who there is. *)

val note : string Argument_shape.fields
(** Why a draft was made. Empty if nobody said. *)

val where : Design_studio_protocol.where Argument_shape.t
(** On which side of another element something goes, or at which end inside it. *)

val case : (Design_studio_protocol.change * string option) Argument_shape.t
(** One state or stress, optionally applied to a marked element. *)
