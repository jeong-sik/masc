(** The trace and absolute turn of one Keeper invocation. Shared by the Task, Goal and Patchbay stores. *)
type t
val make : trace_id:string -> absolute_turn:int -> t
val to_string : t -> string
val of_string : string -> t option
val trace_id : t -> string
val absolute_turn : t -> int
val equal : t -> t -> bool
val pp : Format.formatter -> t -> unit
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
