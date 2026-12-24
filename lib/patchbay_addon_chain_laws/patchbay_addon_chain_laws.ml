
type 'a claim =
| Opens
| Goes_on of 'a
| Names_another

(** val claim_of : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> 'a1 claim **)

let claim_of same_action ledger brought =
  match ledger with
  | Some held ->
    if same_action held brought then Goes_on held else Names_another
  | None -> Opens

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

(** val outcome_eqb :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) outcome ->
    ('a1, 'a2) outcome -> bool **)

let outcome_eqb d_eqb r_eqb a b =
  match a with
  | Action_confirmed x ->
    (match b with
     | Action_confirmed y -> d_eqb x y
     | Action_aborted _ -> false)
  | Action_aborted x ->
    (match b with
     | Action_confirmed _ -> false
     | Action_aborted y -> r_eqb x y)

(** val outcome_of_worker :
    ('a1, 'a2) worker_state -> ('a1, 'a2) outcome option **)

let outcome_of_worker = function
| Worker_queued -> None
| Worker_running -> None
| Worker_confirmed digest -> Some (Action_confirmed digest)
| Worker_failed_before_effect reason -> Some (Action_aborted reason)
| Worker_outcome_unknown reason -> Some (Action_aborted reason)

(** val settle :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> ('a1,
    'a2) worker_state -> ('a1, 'a2) step **)

let settle d_eqb r_eqb p w =
  match p with
  | Preparing_dispatch ->
    (match outcome_of_worker w with
     | Some o -> Moves (Settled_pending_emit o)
     | None -> Moves Dispatched_to_worker)
  | Dispatched_to_worker ->
    (match outcome_of_worker w with
     | Some o -> Moves (Settled_pending_emit o)
     | None -> Stays)
  | Settled_pending_emit previous ->
    (match outcome_of_worker w with
     | Some o ->
       if outcome_eqb d_eqb r_eqb previous o then Stays else Conflict
     | None -> Conflict)
  | Emitted _ -> Conflict

(** val abort_before_worker :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> 'a2
    -> ('a1, 'a2) step **)

let abort_before_worker d_eqb r_eqb p reason =
  match p with
  | Preparing_dispatch -> Moves (Settled_pending_emit (Action_aborted reason))
  | Dispatched_to_worker -> Conflict
  | Settled_pending_emit previous ->
    if outcome_eqb d_eqb r_eqb previous (Action_aborted reason)
    then Stays
    else Conflict
  | Emitted _ -> Conflict

(** val mark_emitted : ('a1, 'a2) phase -> ('a1, 'a2) step **)

let mark_emitted = function
| Preparing_dispatch -> Conflict
| Dispatched_to_worker -> Conflict
| Settled_pending_emit o -> Moves (Emitted o)
| Emitted _ -> Stays

(** val owed_step : ('a1, 'a2) phase -> 'a1 owed **)

let owed_step = function
| Preparing_dispatch -> Reconcile_preparing
| Dispatched_to_worker -> Poll_worker_status
| Settled_pending_emit o ->
  (match o with
   | Action_confirmed digest -> Publish_completed digest
   | Action_aborted _ -> Finalize_aborted)
| Emitted _ -> Nothing_owed

(** val read :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 -> 'a2 -> 'a2 ->
    ('a1, 'a2) phase -> ('a1, 'a2) reading -> ('a1, 'a2) step **)

let read d_eqb r_eqb never_reached no_longer_held records_removed p l =
  match owed_step p with
  | Reconcile_preparing ->
    (match l with
     | Holds s -> settle d_eqb r_eqb p s
     | Holds_none -> abort_before_worker d_eqb r_eqb p never_reached
     | Records_gone ->
       settle d_eqb r_eqb p (Worker_outcome_unknown records_removed))
  | Poll_worker_status ->
    (match l with
     | Holds s -> settle d_eqb r_eqb p s
     | Holds_none ->
       settle d_eqb r_eqb p (Worker_outcome_unknown no_longer_held)
     | Records_gone ->
       settle d_eqb r_eqb p (Worker_outcome_unknown no_longer_held))
  | Publish_completed _ -> Stays
  | Finalize_aborted -> Stays
  | Nothing_owed -> Stays
