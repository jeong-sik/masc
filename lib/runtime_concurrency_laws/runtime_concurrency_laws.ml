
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

(** val fork_switch :
    ('a1 -> bool) -> 'a1 option -> (unit -> (bool * 'a1) option) -> 'a1 option **)

let fork_switch live turn root =
  let local = fun _ ->
    match root () with
    | Some p -> let (b, sw) = p in if b then Some sw else None
    | None -> None
  in
  (match resolve_switch_lazy turn local with
   | Some sw -> if live sw then Some sw else None
   | None -> None)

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

type claim_source =
| Owner_start
| Worker_lookup
| Fiber_lookup

(** val claim_at : claim_source -> claim_holder -> claim_holder option **)

let claim_at source cur =
  match source with
  | Owner_start -> try_claim_holder cur Ca_owner
  | Worker_lookup -> try_claim_holder cur Ca_waiter
  | Fiber_lookup -> None

type ('a, 'e) claim_outcome =
| Published of 'a
| Failed of 'e
| Released

(** val claim_raised : bool -> 'a2 -> ('a1, 'a2) claim_outcome **)

let claim_raised cancelled error =
  if cancelled then Released else Failed error

type 'a slot_effect =
| Install of 'a
| Evict
| Preserve

(** val settle_slot : bool -> ('a1, 'a2) claim_outcome -> 'a1 slot_effect **)

let settle_slot current outcome =
  if current
  then (match outcome with
        | Published value -> Install value
        | Failed _ -> Evict
        | Released -> Evict)
  else Preserve

type 'a wait_action =
| Wait_expired of 'a
| Evict_stuck
| Wait_current

(** val check_wait : 'a1 option -> bool -> 'a1 wait_action **)

let check_wait expired slot_overdue =
  match expired with
  | Some reason -> Wait_expired reason
  | None -> if slot_overdue then Evict_stuck else Wait_current
