(* Keeper_execution_receipt_types — receipt type definitions,
   outcome/runtime/slot classification, completion contract types, and
   JSON helpers. Extracted from keeper_execution_receipt.ml during
   godfile decomposition. *)

(* Receipt outcome classification. Refines [receipt_outcome]
   ([Ro_unset | Ro_done | Ro_failed | Ro_cancelled]) in
   [proofs/turn_fsm/TurnFsmLaws.v]: Rocq maps [Act_phase_gate_skip] to
   [Ro_done], while OCaml splits it into [`Skipped] ("receipt_skipped")
   for [Turn_fsm.PhaseGateSkip] (reached terminal [Done] without
   dispatching, so it is a successful no-op rather than a failure or
   cancellation). JSON projection goes through the typed helpers so that
   Skipped/Cancelled/Error are not silently folded into one another. *)
type outcome_kind = Keeper_execution_receipt_outcome_kind.outcome_kind

let outcome_kind_to_string =
  Keeper_execution_receipt_outcome_kind.outcome_kind_to_string
let outcome_kind_to_tla_receipt =
  Keeper_execution_receipt_outcome_kind.outcome_kind_to_tla_receipt

type error_kind = Error_kind of string

let error_kind_of_string value = Error_kind value
let error_kind_to_string (Error_kind value) = value

type tool_surface =
  { turn_lane : Keeper_agent_tool_surface.turn_lane }

(* Receipt-level summary of how the in-turn runtime attempt sequence
   ended.  Closed set across two producer paths:
    - [Keeper_agent_error.runtime_outcome_of_observation] — 4 values
       sourced from [Runtime_observation.runtime_observation].
     - [Keeper_turn_helpers.record_pre_dispatch_terminal_observation] — emits
       [Runtime_not_dispatched] for a receipt written before any provider call.
   JSON wire form is the lowercase string via
   [runtime_outcome_to_string]. *)
type runtime_outcome =
  | Runtime_passed_to_next_model
  | Runtime_completed
  | Runtime_failed
  | Runtime_not_observed
  | Runtime_not_dispatched

let runtime_outcome_to_string = function
  | Runtime_passed_to_next_model -> "passed_to_next_model"
  (* Runtime-attempt completion is intentionally distinct from the final turn
     disposition: a completed provider attempt can still fail the Keeper
     completion contract. This field therefore keeps its own typed wire. *)
  | Runtime_completed -> "completed"
  | Runtime_failed -> "failed"
  | Runtime_not_observed -> "not_observed"
  | Runtime_not_dispatched -> "not_dispatched"
;;

let all_runtime_outcomes =
  [ Runtime_passed_to_next_model
  ; Runtime_completed
  ; Runtime_failed
  ; Runtime_not_observed
  ; Runtime_not_dispatched
  ]
;;

let runtime_outcome_of_string str =
  List.find_map
    (fun outcome ->
       if String.equal str (runtime_outcome_to_string outcome)
       then Some outcome
       else None)
    all_runtime_outcomes
;;

(* Receipt-level observation of visible completion evidence.  This axis is
   deliberately independent of turn outcome, terminal reason, lifecycle,
   authorization, and operator disposition.  It records only whether dispatch
   happened and whether a response or tool execution was observed. *)
type completion_contract_result =
  | Completion_observation_unknown
  | Completion_not_dispatched
  | Completion_no_visible_output
  | Completion_response_observed
  | Completion_tool_execution_observed

module Completion_contract_label = Keeper_completion_contract_result_label

let completion_contract_result_to_label = function
  | Completion_observation_unknown -> Completion_contract_label.Unknown
  | Completion_not_dispatched -> Completion_contract_label.Not_dispatched
  | Completion_no_visible_output -> Completion_contract_label.No_visible_output
  | Completion_response_observed -> Completion_contract_label.Response_observed
  | Completion_tool_execution_observed ->
    Completion_contract_label.Tool_execution_observed
;;

let completion_contract_result_to_string result =
  result
  |> completion_contract_result_to_label
  |> Completion_contract_label.to_string
;;

type t =
  { keeper_name : string
  ; trace_id : string
  ; turn_count : int option
      (** Absolute Keeper turn identity, shared with runtime manifest rows. *)
  ; agent_core_turn_count : int option
      (** Internal agent loop iterations within this Keeper turn. *)
  ; current_task_id : string option
  ; outcome : outcome_kind
  ; terminal_reason : Keeper_terminal_reason.t
  ; response_text_present : bool
  ; completion_contract_result : completion_contract_result
  ; actionable_signal : Keeper_contract_classifier.actionable_signal option
    (* World-observation signal captured at turn time. It is independent of
       completion evidence and does not authorize or block the turn. *)
  ; tool_surface : tool_surface
  ; sandbox_kind : Keeper_types_profile_sandbox.sandbox_profile
  ; sandbox_root : string option
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; runtime_id : string
  ; runtime_selected_model : string option
  ; runtime_attempt_count : int
  ; runtime_lane_attempt_count : int
  ; runtime_lane_evidence : Keeper_runtime_walk_evidence.t option
  ; runtime_fallback_applied : bool
  ; runtime_outcome : runtime_outcome
  ; agent_core_internal_runtime_allowed : bool
  (* Two facts, never one. [degraded_retry_applied] is the lane an earlier
     turn deferred to and that this turn dispatched on; [degraded_retry_deferred]
     is the lane this turn leaves for a later one. Both can hold at once: a
     turn can take up a deferred lane, fail there, and defer again. They used
     to share one bool and one runtime string, which let a receipt print
     "retry applied" beside a runtime nothing had run on yet (#37108). *)
  ; degraded_retry_applied : Keeper_error_classify.degraded_retry option
  ; degraded_retry_deferred : Keeper_error_classify.degraded_retry option
  ; stop_reason : Runtime_agent.stop_reason option
  ; error_kind : error_kind option
  ; error_message : string option
  ; started_at : string
  ; ended_at : string
  ; extra_system_context_digest : string option
  ; extra_system_context_injected_size : int option
  ; extra_system_context_computed_size : int option
  }

let stop_reason_to_string = function
  | Runtime_agent.Completed _ -> "completed"
  | Runtime_agent.Yielded_to_durable_stimulus { turns_used; _ } ->
    Printf.sprintf "yielded_to_durable_stimulus:%d" turns_used
  | Runtime_agent.Rolled_over { turns_used; _ } ->
    Printf.sprintf "rolled_over:%d" turns_used
  | Runtime_agent.InputRequired _ ->
    Keeper_turn_disposition.to_wire Keeper_turn_disposition.Input_required
;;

(* One typed projection shared by receipts and success decision records.
   Completion and failure authority remain independent of these observations. *)
let disposition_of_stop_reason = function
  | Runtime_agent.Completed _ -> Keeper_turn_disposition.Success
  | Runtime_agent.InputRequired _ -> Keeper_turn_disposition.Input_required
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ ->
    Keeper_turn_disposition.Checkpoint
;;

let terminal_reason_of_stop_reason = function
  | Runtime_agent.Completed _ -> Keeper_terminal_reason.Completed
  | Runtime_agent.InputRequired _ -> Keeper_terminal_reason.Input_required
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ -> Keeper_terminal_reason.Checkpoint
;;

let sandbox_kind_of_meta (meta : Keeper_meta_contract.keeper_meta) : Keeper_types_profile_sandbox.sandbox_profile =
  meta.sandbox_profile
;;

let list_json values = `List (List.map (fun value -> `String value) values)

let string_opt_json = function
  | Some value -> `String value
  | None -> `Null
;;

(* One object per lane so a reader cannot pick up a runtime without the reason
   it was deferred for, and cannot read the reason of one lane beside the
   runtime of another. *)
let degraded_retry_json = function
  | Some (retry : Keeper_error_classify.degraded_retry) ->
    `Assoc
      [ "runtime", `String retry.next_runtime
      ; ( "reason"
        , `String
            (Keeper_error_classify.degraded_retry_reason_to_string
               retry.fallback_reason) )
      ]
  | None -> `Null
;;
