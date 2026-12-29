(** Cache readings from a captured turn's final attempt. A resumed
    conversation's delta has already been resolved against its own cursor.
    Request-by-request reporting instead uses the recorded sum. *)
type t

type page

val read_page : store:Dated_jsonl.t -> keeper:string -> (Ids.Turn_ref.t * float) list -> page
(** One reverse scan for all requested (turn, capture timestamp) pairs.
    A settlement that predates a new preparation cannot answer for it. *)

val find : page -> Ids.Turn_ref.t -> t
val page_readable : page -> bool

val read : store:Dated_jsonl.t -> keeper:string -> turn_ref:Ids.Turn_ref.t -> captured_at:float -> t
(** Look up one Keeper, trace and turn in the metrics store, newest first.
    Settlement can cross midnight. Only files from the capture's UTC day
    onward can contain it. Missing reports, unresolved counters, read errors
    and measured zeroes are distinct. *)

val readable : t -> bool
(** A failed metrics read must be retried on the next request. *)

val to_json : t -> Yojson.Safe.t
(** Carries a reason when unresolved. When measured, conveys the scope,
    counts, optional first reported request and excluded attempts. *)
