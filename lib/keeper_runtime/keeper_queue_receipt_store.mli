(** The queue's per-operation files. Preflight reads the same paths and
    schedule decoder as the point lookups, without creating directories. *)

val digest : string list -> string
(** SHA-256 of the strings as a JSON list, in hex. Receipts name their
    files and sign their sources with it. *)

type signature_kind = Board_admission | Fork_admission | Task_verdict | Task_verdict_return

val signature_filename : signature_kind -> key:string -> string
val is_signature_filename : string -> bool
val is_signature_body : string -> bool
(** The queue's four single-digest receipt formats. These recognize the
    wire format only. The queue still compares the actual source when
    deciding whether a delivery has already been accepted. *)

val paused_directory : root:string -> keeper_name:string -> string
val paused_path : directory:string -> operator_operation_id:string -> string

val owner_roots : base_path:string -> (string * string list, string) result
(** The queue owner's base and obsolete nested locations. Any receipt
    found in the latter must be reconciled before the occurrence can run. *)

val schedule_directory : base_path:string -> keeper_name:string -> string
val schedule_path :
  base_path:string -> keeper_name:string -> occurrence_id:string -> string

val schedule :
  base_path:string -> keeper_name:string -> occurrence_id:string ->
  (Keeper_event_queue_state.projected_disposition_witness option, string) result

val check_schedule_file :
  base_path:string -> keeper_name:string -> path:string -> (unit, string) result
(** A discovered receipt must still be present and at its canonical path. *)
