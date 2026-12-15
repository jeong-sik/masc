(** Durable v1 operation and transition identifiers. *)
val turn : admitted_revision:int64 -> source_ref:string -> string
val schedule : keeper_name:string -> admitted_revision:int64 -> source_ref:string -> string
val transition : Keeper_queue_operation_laws.action -> string -> string

(** For a new external claim only. A legacy receipt can already own a
    reserved id. Its exact replay must be resolved before this check.
    An evicted transition still names an operation but cannot prove success. *)
val available :
  keeper_name:string -> operator_operation_id:string -> evicted_transition_ids:string list -> bool
