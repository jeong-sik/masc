(** The queue's per-operation files. Preflight reads the same paths and
    schedule decoder as the point lookups, without creating directories. *)

val paused_directory : root:string -> keeper_name:string -> string
val paused_path : directory:string -> operator_operation_id:string -> string

val schedule_directory : base_path:string -> keeper_name:string -> string
val schedule_path :
  base_path:string -> keeper_name:string -> occurrence_id:string -> string

val schedule :
  base_path:string -> keeper_name:string -> occurrence_id:string ->
  (Keeper_event_queue_state.projected_disposition_witness option, string) result

val check_schedule_file :
  base_path:string -> keeper_name:string -> path:string -> (unit, string) result
(** A discovered receipt must still be present and at its canonical path. *)
