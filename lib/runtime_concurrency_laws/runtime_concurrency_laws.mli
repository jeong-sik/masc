
type switch_resolution =
| Sr_turn_switch
| Sr_root_switch
| Sr_no_switch

val all_switch_resolutions : switch_resolution list

val resolve_switch_source : bool -> bool -> switch_resolution

val resolve_switch_lazy : 'a1 option -> (unit -> 'a1 option) -> 'a1 option

val fork_switch :
  ('a1 -> bool) -> 'a1 option -> (unit -> (bool * 'a1) option) -> 'a1 option

type claim_holder =
| Ch_unclaimed
| Ch_owner_job
| Ch_waiting_job
| Ch_abandoned

val all_claim_holders : claim_holder list

type claim_actor =
| Ca_owner
| Ca_waiter

val all_claim_actors : claim_actor list

val holder_of_actor : claim_actor -> claim_holder

val try_claim_holder : claim_holder -> claim_actor -> claim_holder option

type abandon_decision =
| Ad_abandoned_and_clear
| Ad_keep_for_runner

val all_abandon_decisions : abandon_decision list

val decide_owner_abandon : claim_holder -> abandon_decision

type stale_origin =
| So_seeded
| So_computed
| So_timeout

val all_stale_origins : stale_origin list

type 'a unfinished_kind =
| Uk_gave_up
| Uk_timed_out of 'a
| Uk_raised

val all_unfinished_unit : unit unfinished_kind list

type 'a stale_restore_action =
| Sra_keep_with_backoff
| Sra_replace_with_timeout of 'a
| Sra_expire_immediately

val all_stale_restore_unit : unit stale_restore_action list

val decide_stale_restore :
  stale_origin -> 'a1 unfinished_kind -> 'a1 stale_restore_action

type claim_source =
| Owner_start
| Worker_lookup
| Fiber_lookup

val claim_at : claim_source -> claim_holder -> claim_holder option

type ('a, 'e) claim_outcome =
| Published of 'a
| Failed of 'e
| Released

val claim_raised : bool -> 'a2 -> ('a1, 'a2) claim_outcome

type 'a slot_effect =
| Install of 'a
| Evict
| Preserve

val settle_slot : bool -> ('a1, 'a2) claim_outcome -> 'a1 slot_effect

type 'a wait_action =
| Wait_expired of 'a
| Evict_stuck
| Wait_current

val check_wait : 'a1 option -> bool -> 'a1 wait_action
