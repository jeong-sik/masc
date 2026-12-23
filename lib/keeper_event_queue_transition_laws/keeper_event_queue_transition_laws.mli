
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



val rev_append : 'a1 list -> 'a1 list -> 'a1 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type transition_kind =
| TK_Cancel
| TK_Transfer
| TK_Ack_terminal

val all_transition_kinds : transition_kind list

type prior_disposition_kind =
| PD_None
| PD_Current_exact
| PD_Current_other
| PD_Projected_exact
| PD_Projected_other

val all_prior_disposition_kinds : prior_disposition_kind list

type replay_decision =
| RD_Fresh
| RD_Already
| RD_Conflict

val replay_decide :
  transition_kind -> prior_disposition_kind -> replay_decision

type count_class =
| CC_Zero
| CC_One
| CC_Many

val all_count_classes : count_class list

type stimuli_decision =
| SD_Accept
| SD_Source_mismatch
| SD_Count_error

val stimuli_decide :
  transition_kind -> count_class -> bool -> stimuli_decision

type selection_decision =
| SEL_Exact
| SEL_Incarnation_changed
| SEL_Not_pending
| SEL_Ambiguous

val selection_decide : count_class -> bool -> selection_decision

type validate_decision =
| PV_Exact
| PV_Snapshot_changed
| PV_Incarnation_changed
| PV_Not_present
| PV_Duplicated

val validate_decide : count_class -> bool -> bool -> validate_decision

module Verdict :
 sig
  type evidence =
  | Absent
  | Pending
  | Settled
  | Conflict

  type decision =
  | Insert
  | Resume
  | Confirm
  | Withhold

  val observe : bool -> bool -> bool -> evidence

  val combine : evidence -> evidence -> evidence

  val decide : evidence -> decision
 end

module Checkpoint :
 sig
  type boundary =
  | Snapshot
  | Keeper_directory
  | Workspace_directory

  type operation =
  | Strict_rename
  | Retire_wal

  val required : operation -> boundary list

  val run : (boundary -> 'a1 option) -> boundary list -> 'a1 option

  val confirm : (boundary -> 'a1 option) -> operation -> 'a1 option
 end

module Coverage :
 sig
  type evidence =
  | Projected
  | Copied
  | Displaced
  | Replay

  val classify : bool -> bool -> bool -> bool -> bool -> evidence

  val covered : evidence -> bool

  val may_retire : ('a1 -> evidence) -> 'a1 list -> bool
 end

module Retained :
 sig
  type 'a evidence =
  | Exact of 'a
  | Conflict

  type result =
  | Import
  | Missing
  | Disagrees
  | Incomplete

  val combine :
    ('a1 -> 'a1 -> bool) -> 'a1 evidence -> 'a1 evidence -> 'a1 evidence

  val lookup :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 evidence option -> bool -> result
 end

module Publication :
 sig
  type action =
  | Keep
  | Refresh
  | Reconfirm
  | Write

  val plan : bool -> bool -> bool -> action
 end

module Receipt :
 sig
  type action =
  | Insert
  | Resume
  | Confirm_queue
  | Sync_digest
  | Withhold

  val route : Verdict.evidence -> Verdict.evidence -> action
 end

module Occurrence :
 sig
  val select : count_class -> bool -> bool -> selection_decision

  val restore : ('a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option
 end

module TransferOwner :
 sig
  type side =
  | Outgoing
  | Incoming

  val accepts : ('a1 -> 'a1 -> bool) -> side -> 'a1 -> 'a1 -> 'a1 -> bool
 end

module Handoff :
 sig
  val authorize : bool -> (unit -> (unit, 'a1) result) -> (unit, 'a1) result

  type ('t, 's, 'tE, 'sE) delivery =
  | Target_pending of 'tE
  | Source_pending of 't * 'sE
  | Complete of 't * 's

  val deliver :
    (unit -> ('a1, 'a3) result) -> (unit -> ('a2, 'a4) result) -> ('a1, 'a2,
    'a3, 'a4) delivery
 end

module Destination :
 sig
  val same_key : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> 'a1 -> bool

  type action =
  | Replay
  | Operation_conflict
  | Receive
  | Attach
  | Source_conflict
  | Ambiguous

  val decide :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a2 -> bool) -> ('a2 -> bool) -> 'a1
    list -> 'a2 list -> action
 end

module ReturnedVerdict :
 sig
  type plan =
  | Ordinary of Receipt.action
  | Sync_return

  val route :
    bool -> Verdict.evidence -> Verdict.evidence -> Verdict.evidence -> plan
 end

module VerdictArchive :
 sig
  type history =
  | Missing
  | Forwarded
  | Finished
  | Invalid

  val store : history -> bool -> history

  val route :
    history -> bool -> Verdict.evidence -> Verdict.evidence ->
    ReturnedVerdict.plan
 end

module Generation :
 sig
  type choice =
  | Keep
  | Replace
  | Conflict

  val ordinary :
    (unit -> ('a1 option, 'a2) result) -> bool -> (bool, 'a2) result

  val select :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool -> bool -> (unit -> bool) ->
    (unit -> bool) -> choice

  type 'a resolution =
  | Selected of 'a
  | Disputed of 'a * 'a

  val walk : ('a1 -> 'a1 -> choice) -> 'a1 -> 'a1 list -> 'a1 resolution

  val covers : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> bool

  val linked :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> ('a2 -> bool) -> ('a3 ->
    ('a1 * 'a2) option) -> 'a3 list -> bool

  val retired : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool -> bool -> bool

  val address : bool -> bool -> bool -> bool -> bool

  val retained : ('a1 -> bool) -> 'a1 list -> bool

  val reissue :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 * 'a2) ->
    ('a1 * 'a2) -> 'a1 list -> bool

  type reception =
  | Inserted
  | Attached

  val evidence : reception -> 'a1 -> 'a1 option

  val resume :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2 -> bool) ->
    reception -> reception -> ('a1 * 'a2) -> ('a1 * 'a2) -> (unit -> 'a1
    list) -> bool
 end

module Observation :
 sig
  val reusable : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 -> bool

  type 'e failure =
  | Unavailable of 'e
  | Inconsistent of 'e

  val resolve :
    (bool -> ('a1, 'a2 failure) result) -> ('a1, 'a2 failure) result
 end

module TransferAdmission :
 sig
  type action =
  | No_marker
  | Save_return
  | Confirm_return
  | Refuse

  val plan :
    bool -> bool -> VerdictArchive.history -> Verdict.evidence ->
    Verdict.evidence -> action
 end

module Restoration :
 sig
  type 'a decision =
  | Install of 'a
  | Confirm of 'a
  | Incomplete

  val decide : ('a1 -> bool) -> 'a1 option -> 'a1 list -> 'a1 decision
 end

module Claim :
 sig
  val claim :
    (unit -> (bool, 'a2) result) -> (unit -> ('a1, 'a2) result) -> ('a1
    option, 'a2) result
 end

module VerdictProducer :
 sig
  type spelling =
  | Exact
  | Padded
  | Blank

  val classify : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> spelling

  type 'name route =
  | Deliver of 'name
  | No_queue
  | Ambiguous

  val resolve : spelling -> 'a1 option -> 'a1 route

  val admissible : bool -> spelling option -> bool
 end

module BoardDelivery :
 sig
  val route : Verdict.evidence -> Verdict.evidence -> Verdict.decision

  type recovery =
  | Fresh
  | Restore
  | Refuse
  | Unavailable

  val recover : Retained.result -> recovery
 end

module Admission :
 sig
  val available :
    ('a1 option, 'a2) result -> (unit -> (bool, 'a2) result) -> ('a1 option,
    'a2) result

  val held : ('a1 option, 'a2) result -> (bool, 'a2) result
 end

module WakeBatch :
 sig
  val scan :
    ('a1 -> 'a2) -> ('a2 -> 'a3 -> bool) -> ('a2 -> 'a3 -> 'a3) -> int -> 'a3
    -> 'a1 list -> 'a1 list -> 'a1 list * bool

  val select :
    ('a1 -> 'a2) -> ('a2 -> 'a3 -> bool) -> ('a2 -> 'a3 -> 'a3) -> int -> 'a3
    -> 'a1 list -> 'a1 list * bool

  val should_signal :
    ('a1 -> 'a2) -> ('a2 -> 'a3 -> bool) -> 'a3 -> 'a1 list -> 'a1 list ->
    bool
 end
