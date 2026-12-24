
type 'a claim =
| Opens
| Goes_on of 'a
| Names_another

val claim_of : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> 'a1 claim

type ('d, 'r) outcome =
| Action_confirmed of 'd
| Action_aborted of 'r

type ('d, 'r) phase =
| Preparing_dispatch
| Dispatched_to_worker
| Settled_pending_emit of ('d, 'r) outcome
| Emitted of ('d, 'r) outcome

type ('d, 'r) worker_state =
| Worker_queued
| Worker_running
| Worker_confirmed of 'd
| Worker_failed_before_effect of 'r
| Worker_outcome_unknown of 'r

type ('d, 'r) step =
| Stays
| Moves of ('d, 'r) phase
| Conflict

type ('d, 'r) reading =
| Holds of ('d, 'r) worker_state
| Holds_none
| Records_gone

type 'd owed =
| Reconcile_preparing
| Poll_worker_status
| Publish_completed of 'd
| Finalize_aborted
| Nothing_owed

val outcome_eqb :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) outcome -> ('a1,
  'a2) outcome -> bool

val outcome_of_worker : ('a1, 'a2) worker_state -> ('a1, 'a2) outcome option

val settle :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> ('a1,
  'a2) worker_state -> ('a1, 'a2) step

val abort_before_worker :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> 'a2 ->
  ('a1, 'a2) step

val mark_emitted : ('a1, 'a2) phase -> ('a1, 'a2) step

val owed_step : ('a1, 'a2) phase -> 'a1 owed

val read :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 -> 'a2 -> 'a2 -> ('a1,
  'a2) phase -> ('a1, 'a2) reading -> ('a1, 'a2) step
