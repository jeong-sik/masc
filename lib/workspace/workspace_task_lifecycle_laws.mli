
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1



module Nat :
 sig
  val ltb : int -> int -> bool
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type ('actor, 'timestamp, 'vrf_id, 'text) status =
| Todo
| Claimed of 'actor * 'timestamp
| InProgress of 'actor * 'timestamp
| AwaitingVerification of 'actor * 'timestamp * 'timestamp * 'vrf_id
| Done of 'actor * 'timestamp * 'text option
| Cancelled of 'actor * 'timestamp * 'text option

type action =
| Claim
| Start
| Done_action
| Cancel
| Release
| Submit_for_verification

type 'actor invalid =
| Verification_submission_required
| Verification_pending_verdict
| Current_owner_required of 'actor
| Claim_required
| Invalid_transition

type 'vrf_id verdict_invalid =
| Verdict_authority_identity_required
| Verdict_rejection_reason_required
| Verification_id_mismatch of 'vrf_id * 'vrf_id
| Not_awaiting_verdict

type verdict_input =
| Verdict_approved
| Verdict_rejected of bool

type ('actor, 'task_id, 'timestamp, 'vrf_id, 'text) decision = { new_status : 
                                                                 ('actor,
                                                                 'timestamp,
                                                                 'vrf_id,
                                                                 'text) status;
                                                                 set_current : 
                                                                 'task_id
                                                                 option }

type ('actor, 'task_id, 'timestamp, 'vrf_id, 'text) verdict_outcome = { 
vd_decision : ('actor, 'task_id, 'timestamp, 'vrf_id, 'text) decision;
vd_producer : 'actor; vd_verification_id : 'vrf_id }

type ('a, 'e) outcome =
| Ok_out of 'a
| Err_out of 'e

type ('actor, 'timestamp, 'vrf_id, 'text) claim_block =
| Claim_block_pending_verdict of 'vrf_id
| Claim_block_not_todo of ('actor, 'timestamp, 'vrf_id, 'text) status

type ('actor, 'timestamp, 'vrf_id, 'text) claim_decision =
| Claim_available
| Claim_unavailable of ('actor, 'timestamp, 'vrf_id, 'text) claim_block

type ('actor, 'timestamp, 'vrf_id, 'text) claim_resolution =
| Worker_claim of ('actor, 'timestamp, 'vrf_id, 'text) status
   * ('actor, 'timestamp, 'vrf_id, 'text) status
| Start_owned of ('actor, 'timestamp, 'vrf_id, 'text) status
| Self_owned
| Held_by_other of 'actor
| Held_terminal of ('actor, 'timestamp, 'vrf_id, 'text) status
| Held_pending_verdict of 'vrf_id

type 'a selection =
| Missing
| Unique of 'a
| Ambiguous

val locate : ('a1 -> bool) -> 'a1 list -> 'a1 selection

val replace_if_selected : ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1

val can_stage_verdict : ('a1 -> bool) -> bool -> bool -> 'a1 list -> bool

val allocation_start : int -> int -> int -> int option

val creation_available : ('a1 -> bool) -> 'a1 list -> bool

val claim_decision_for_status :
  ('a1, 'a2, 'a3, 'a4) status -> ('a1, 'a2, 'a3, 'a4) claim_decision

val resolve_claim :
  ('a1 -> bool) -> bool -> 'a1 -> 'a2 -> ('a1, 'a2, 'a3, 'a4) status -> ('a1,
  'a2, 'a3, 'a4) claim_resolution

val decide_operator_cancel :
  'a1 -> ('a1, 'a3, 'a4, 'a5) status -> 'a3 -> 'a5 option -> (('a1, 'a2, 'a3,
  'a4, 'a5) decision, 'a1 invalid) outcome

val decide :
  (unit -> 'a4) -> ('a1 -> bool) -> 'a1 -> 'a2 -> ('a1, 'a3, 'a4, 'a5) status
  -> action -> 'a3 -> 'a5 option -> (('a1, 'a2, 'a3, 'a4, 'a5) decision, 'a1
  invalid) outcome

val decide_verdict :
  bool -> ('a4 -> 'a4 -> bool) -> verdict_input -> 'a2 -> 'a4 -> ('a1, 'a3,
  'a4, 'a5) status -> 'a3 -> 'a5 option -> (('a1, 'a2, 'a3, 'a4, 'a5)
  verdict_outcome, 'a4 verdict_invalid) outcome

val is_active_for :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2, 'a3, 'a4) status -> bool

val holds_active :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2) -> 'a1 ->
  ('a2 * ('a1, 'a3, 'a4, 'a5) status) list -> 'a2 -> bool

val focus_after_rejection :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2) -> 'a1 -> 'a2
  -> 'a2 option -> ('a2 * ('a1, 'a3, 'a4, 'a5) status) list -> 'a2

module Reading :
 sig
  type ('obligation, 'evidence) step =
  | Commit of ('obligation * 'evidence) option
  | Read of 'obligation
  | Overtaken

  val next :
    ('a1 -> 'a1 -> bool) -> ('a1 * 'a2) option -> 'a1 option -> ('a1, 'a2)
    step

  val version_stands : bool -> bool option -> bool
 end

module VerdictDelivery :
 sig
  type standing =
  | Retired
  | Conflict
  | Current

  val inspect :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list
    -> standing

  val matches_done :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> 'a2 -> bool ->
    bool -> ('a1 * 'a2) option -> bool
 end

module VerdictConfirmation :
 sig
  type evidence =
  | Queue_committed
  | No_keeper
  | Retry

  val settle : ('a1 -> bool) -> evidence -> 'a1 list -> 'a1 list option

  val confirm :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> bool ->
    evidence -> 'a1 list -> 'a1 list option
 end

module Rejection :
 sig
  val active :
    ('a1 -> 'a1 -> bool) -> 'a1 -> bool -> bool -> 'a1 option -> bool

  val finish :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> bool ->
    VerdictConfirmation.evidence -> 'a1 list -> 'a1 list -> ('a1 list * 'a1
    list) option

  type 'detail conflict =
  | Several_relations
  | Relation_of_an_alias
  | Payload_differs
  | Not_its_owner
  | Task_unread of 'detail

  type 'detail standing =
  | Current
  | Obsolete
  | Undecided of 'detail conflict

  val recheck :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 selection ->
    (bool, 'a2) outcome -> 'a2 standing

  val retired_by : action -> bool
 end
