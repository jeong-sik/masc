(** How often one agent may broadcast. *)

type t

val per_minute : int
(** The most broadcasts of one agent in any minute. *)

val create : unit -> t

val admit : t -> agent_name:string -> now:float -> (unit, int) result
(** Counts one broadcast of the agent at [now], or refuses it and says in how
    many seconds the next one is taken. A refused one is not counted. *)
