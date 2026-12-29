(** The last client's resolved usage for a captured turn. A resumed
    conversation's delta is already resolved against its own cursor. It is
    separate from the last request, and excludes other attempts. *)
type t

val read : store:Dated_jsonl.t -> keeper:string -> turn_ref:Ids.Turn_ref.t -> t
(** Look up one Keeper, trace and turn in the metrics store, newest first.
    A missing reading, an unreadable row and a measured zero stay distinct. *)

val readable : t -> bool
(** A failed metrics read must not be cached with a successful capture. *)

val to_json : t -> Yojson.Safe.t
(** Only the runtime, scope and paired input/read counts leave the store. *)
