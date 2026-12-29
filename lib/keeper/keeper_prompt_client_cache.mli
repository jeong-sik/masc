(** The last client's resolved usage for a captured turn. A resumed
    conversation's delta is already resolved against its own cursor. It is
    separate from the last request, and excludes other attempts. *)
type t

val read : store:Dated_jsonl.t -> keeper:string -> turn_ref:Ids.Turn_ref.t -> captured_at:float -> t
(** Look up one Keeper, trace and turn in the metrics store, newest first.
    Settlement can cross midnight. Only files from the capture's UTC day
    onward can contain it. Missing reports, unresolved counters, read errors
    and measured zeroes are distinct. *)

val readable : t -> bool
(** A failed metrics read must be retried on the next request. *)

val to_json : t -> Yojson.Safe.t
(** Carries a reason when unresolved and only the runtime, scope and paired
    input/read counts when measured. *)
