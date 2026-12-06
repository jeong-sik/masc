
type switch_resolution =
| Sr_turn_switch
| Sr_root_switch
| Sr_no_switch

(** val all_switch_resolutions : switch_resolution list **)

let all_switch_resolutions =
  Sr_turn_switch :: (Sr_root_switch :: (Sr_no_switch :: []))

(** val resolve_switch_source : bool -> bool -> switch_resolution **)

let resolve_switch_source has_turn_binding has_live_root =
  if has_turn_binding
  then Sr_turn_switch
  else if has_live_root then Sr_root_switch else Sr_no_switch

(** val resolve_switch_lazy :
    'a1 option -> (unit -> 'a1 option) -> 'a1 option **)

let resolve_switch_lazy from_fiber read_root =
  match from_fiber with
  | Some sw -> Some sw
  | None -> read_root ()

type claim_holder =
| Ch_unclaimed
| Ch_owner_job
| Ch_waiting_job
| Ch_abandoned

(** val all_claim_holders : claim_holder list **)

let all_claim_holders =
  Ch_unclaimed :: (Ch_owner_job :: (Ch_waiting_job :: (Ch_abandoned :: [])))

type claim_actor =
| Ca_owner
| Ca_waiter

(** val all_claim_actors : claim_actor list **)

let all_claim_actors =
  Ca_owner :: (Ca_waiter :: [])

(** val holder_of_actor : claim_actor -> claim_holder **)

let holder_of_actor = function
| Ca_owner -> Ch_owner_job
| Ca_waiter -> Ch_waiting_job

(** val try_claim_holder :
    claim_holder -> claim_actor -> claim_holder option **)

let try_claim_holder cur actor =
  match cur with
  | Ch_unclaimed -> Some (holder_of_actor actor)
  | Ch_owner_job -> None
  | Ch_waiting_job -> None
  | Ch_abandoned -> None

type abandon_decision =
| Ad_abandoned_and_clear
| Ad_keep_for_runner

(** val all_abandon_decisions : abandon_decision list **)

let all_abandon_decisions =
  Ad_abandoned_and_clear :: (Ad_keep_for_runner :: [])

(** val decide_owner_abandon : claim_holder -> abandon_decision **)

let decide_owner_abandon = function
| Ch_unclaimed -> Ad_abandoned_and_clear
| Ch_owner_job -> Ad_keep_for_runner
| Ch_waiting_job -> Ad_keep_for_runner
| Ch_abandoned -> Ad_keep_for_runner

type stale_origin =
| So_seeded
| So_computed
| So_timeout

(** val all_stale_origins : stale_origin list **)

let all_stale_origins =
  So_seeded :: (So_computed :: (So_timeout :: []))

type 'a unfinished_kind =
| Uk_gave_up
| Uk_timed_out of 'a
| Uk_raised

(** val all_unfinished_unit : unit unfinished_kind list **)

let all_unfinished_unit =
  Uk_gave_up :: ((Uk_timed_out ()) :: (Uk_raised :: []))

type 'a stale_restore_action =
| Sra_keep_with_backoff
| Sra_replace_with_timeout of 'a
| Sra_expire_immediately

(** val all_stale_restore_unit : unit stale_restore_action list **)

let all_stale_restore_unit =
  Sra_keep_with_backoff :: ((Sra_replace_with_timeout
    ()) :: (Sra_expire_immediately :: []))

(** val decide_stale_restore :
    stale_origin -> 'a1 unfinished_kind -> 'a1 stale_restore_action **)

let decide_stale_restore origin unfinished =
  match origin with
  | So_seeded ->
    (match unfinished with
     | Uk_gave_up -> Sra_keep_with_backoff
     | Uk_timed_out payload -> Sra_replace_with_timeout payload
     | Uk_raised -> Sra_expire_immediately)
  | So_computed -> Sra_keep_with_backoff
  | So_timeout -> Sra_keep_with_backoff
