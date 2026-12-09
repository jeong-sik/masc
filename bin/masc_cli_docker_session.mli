(** Explicit ordinary-account Docker access and terminal session continuation. *)
type action =
  | Grant
  | Handoff

val action_id : action -> string
val action_of_id : string -> action option
val run : action:action option -> base_path:string option -> port:int -> int
(** [action] is decoded once by the CLI term; [None] lists available actions. *)

val fail_invalid_action : unit -> int
(** The JSON failure for an unrecognised [--execute] value, for the CLI term
    decoder to report without inventing an action. *)

val resume : base_path:string -> port:int -> expected_uid:int -> int
