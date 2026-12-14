(** One encoding of the existing transition_ref.v1 digest shared by
    full transfers and compact witnesses. *)
val digest : (string * Yojson.Safe.t) list -> string

val transfer :
  source_ref:string -> source_incarnation:int64 -> operator_operation_id:string ->
  from_keeper:string -> to_keeper:string -> target_trace_id:Keeper_id.Trace_id.t -> string
