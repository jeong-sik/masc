(** Tool projection of a refusal decided from the authoritative Task snapshot.
    This module formats the lifecycle's decision; it performs no admission or
    ownership check and does not select another tool for the caller. *)

val payload : Masc_domain.Task_error.transition_rejected -> Yojson.Safe.t

val backlog_version_conflict_payload :
  task_id:string ->
  action:string ->
  requested_agent:string ->
  expected:int ->
  actual:int ->
  Yojson.Safe.t
(** Refusal of a call whose [expected_version] is not the backlog's version.
    [expected_version] and [current_version] carry the two versions and
    [recoverable] is true. *)
