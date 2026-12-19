(** The wire of {!Keeper_activity_summary.t} for
    [GET /api/v1/keepers/<name>/activity-summary]. A turn is its [trace_id]
    and [turn], the keys the connector timeline groups calls by. An outcome is
    the token a turn log [Closed] line writes, and a failure class the token
    the ledger row writes. *)

val to_json : Keeper_activity_summary.t -> Yojson.Safe.t
