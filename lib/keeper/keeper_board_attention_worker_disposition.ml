module Exact_flow = Keeper_board_attention_exact_flow
module Partition = Keeper_board_attention_partition

let running_progress partition =
  match partition.Partition.state with
  | Partition.Running { progress; _ } -> Some progress
  | Partition.Ready
  | Partition.Completed _
  | Partition.Failed _
  | Partition.Settled _
  | Partition.Blocked _ -> None
;;

let classified_progress partition =
  match running_progress partition with
  | Some ((Partition.Bound _ | Partition.Advancing _) as progress) -> Some progress
  | Some Partition.Unbound | None -> None
;;

let setup_error_detail = function
  | Exact_flow.Network_unavailable -> "network context unavailable"
  | Exact_flow.Candidate_not_pending -> "candidate is no longer pending"
  | Exact_flow.Prompt_contract_unavailable detail ->
    "prompt contract unavailable: " ^ detail
  | Exact_flow.Registry_fenced -> "runtime registry held by a configuration write"
  | Exact_flow.Registry_unavailable -> "runtime registry unavailable"
  | Exact_flow.Lane_unavailable -> "board exact lane unavailable"
  | Exact_flow.Lane_resolved_without_slots ->
    "board exact lane has no admitted slots"
;;

(* Why the worker did not record the bind or the move a walk asked for. The
   partition write says which, so the disposition below reads a constructor
   and compares nothing. *)
type record_failure =
  | Record_refused of string
      (** The ledger refused the row: the durable progress is what it was
          before the call. *)
  | Record_unconfirmed of string
      (** The row is visible, and its fsync is not confirmed. *)

let record_failure_to_string = function
  | Record_refused detail | Record_unconfirmed detail -> detail
;;

let record_invariant detail =
  Partition.Durable_partition_invariant
    ("walk record disagrees with durable progress: " ^ detail)
;;

(* A visible row whose fsync is unconfirmed may have reached the disk, so the
   run stops on that row's progress. A refused row left the durable progress
   as it was, so the walk and the ledger disagree. *)
let record_failure_reason partition = function
  | Record_unconfirmed detail ->
    (match classified_progress partition with
     | Some progress -> Partition.Exact_execution_quarantined progress
     | None -> record_invariant detail)
  | Record_refused detail -> record_invariant detail
;;

(* The three ways a walk that judged nothing ends (RFC
   board-attention-failure-reaches-the-keeper R1). Only the walk's typed
   result decides; no sentence is read. *)
type execution_disposition =
  | Execution_deferred of { detail : string }
      (** The lane's own state: every slot the walk passed rested, a slot
          passed over because all its seats were held included, so the same
          candidate can be judged once one frees. The root returns to [Ready]
          and the candidate stays Pending. On 2026-09-25 every slot of this
          lane was spent and 1,459 candidates stopped instead of waiting. *)
  | Execution_failed of { detail : string }
      (** Not every slot the walk passed rested, so a failure can be about
          this input. A waiting root is claimed first again (Ready roots are
          claimed oldest first), so one input no slot can take would hold
          every newer candidate of this Keeper behind it. The root is
          [Failed] and the candidate records the failure. *)
  | Execution_blocked of Partition.blocked_reason
      (** masc could not record its own fact. The root is [Blocked] and the
          candidate keeps its status. *)

let execution_disposition partition = function
  | Exact_flow.Lane_exhausted { standing = Exact_lane_walk.Every_slot_resting; detail } ->
    Execution_deferred { detail }
  | Exact_flow.Lane_exhausted { standing = Exact_lane_walk.Not_every_slot_resting; detail } ->
    Execution_failed { detail }
  | Exact_flow.Walk_stopped { stop = Exact_flow.Flow_replayed; detail = _ } ->
    Execution_blocked (Partition.Exact_flow_replayed (classified_progress partition))
  | Exact_flow.Walk_stopped { stop = Exact_flow.Flow_bookkeeping_failed; detail } ->
    Execution_blocked
      (Partition.Exact_flow_bookkeeping_failed
         { detail; progress = classified_progress partition })
  | Exact_flow.Walk_stopped { stop = Exact_flow.Record_failed failure; detail = _ } ->
    Execution_blocked (record_failure_reason partition failure)
;;
