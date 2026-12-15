(** One encoding of the existing transition_ref.v1 digest shared by
    writers and replay checks. *)
type terminal_kind = Fusion | Hitl | Turn

val terminal :
  source_ref:string -> source_incarnation:int64 -> operator_operation_id:string ->
  terminal_kind -> string

val cancellation :
  source_ref:string -> source_incarnation:int64 -> operator_operation_id:string ->
  reason:string -> string

val transfer :
  source_ref:string -> source_incarnation:int64 -> operator_operation_id:string ->
  from_keeper:string -> to_keeper:string -> target_trace_id:Keeper_id.Trace_id.t -> string
