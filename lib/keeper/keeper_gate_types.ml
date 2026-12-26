type causal_context =
  { turn_id : int option
  ; origin : Keeper_approval_origin.t
  ; snapshot : unit -> Yojson.Safe.t
  }

type request =
  { keeper_name : string
  ; operation : string
  ; effect_kind : Outside_text_laws.effect_kind
  ; input : Yojson.Safe.t
  ; call_summary : string option
  ; base_path : string
  ; causal_context : causal_context option
  ; task_id : string option
  ; continuation_channel : Keeper_continuation_channel.t option
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  }

type destination_look = unit -> Yojson.Safe.t option

let destination_key = "destination"
let completed_calls_key = "completed_tool_calls"
let omitted_calls_key = "completed_tool_calls_omitted"
let ordinary_omitted_key = "ordinary_calls_omitted"
let only_when_reading_results_key = "only_when_reading_results"
let returned_key = "returned"
let tool_description_key = "tool_description"

(* Gate operation vocabulary — the strings the approval store keys on and
   the host replay engine dispatches on. The Gate owns them so that
   [replayable_operation], which decides what the deferred payload may
   promise the model, cannot drift from the literal a producer submits:
   a deferred "the host replays this exact call" spoken over an operation
   the replay engine does not recognize starves the approved effect
   silently (2026-09-02 keeper_voice_speak incident, #32668). *)
let filesystem_write_gate_operation = "filesystem_write"

let tool_execute_gate_operation = "tool_execute"

let network_read_gate_operation = "network_read"

let connector_post_gate_operation = "connector_post"

(* These opaque operations survive persistence in the pending row's tool_name.
   Their caller supplies the complete input and checks its meaning at use. *)
type scoped_review = Scoped_review_laws.review =
  | Person_only
  | Judge_first

let scoped_review_operation = function
  | Person_only -> "outside_text"
  | Judge_first -> "outside_text_auto"
;;

let scoped_review operation =
  List.find_opt
    (fun review -> String.equal operation (scoped_review_operation review))
    [ Person_only; Judge_first ]
;;

let is_scoped_review operation = Option.is_some (scoped_review operation)

let held_tool_key = "tool"

let held_tool ~operation ~input =
  Option.bind (scoped_review operation) (fun (Person_only | Judge_first) ->
    Json_util.get_string_nonempty input held_tool_key)
;;

let called_tool ~operation ~input =
  Option.value (held_tool ~operation ~input) ~default:operation
;;

let connector_reaction_gate_operation = "connector_reaction"

let connector_thread_gate_operation = "connector_thread"

let connector_slack_session_gate_operation = "connector_slack_session"

let identity_call_gate_operation = "identity_call"

(* Not read from Keeper_tool_voice_runtime.command_to_string: that module
   sits above the Gate in the dependency graph (its chat/broadcast leaves
   reach back here through the turn driver), so borrowing the literal
   would close a cycle. The pairing with command_to_string Speak is pinned
   by test_speak_replays_while_listen_never_reaches_the_gate. *)
let voice_speak_gate_operation = "keeper_voice_speak"

let media_read_gate_operation = "media_read"

(* The tool's own name (config/tools/keeper_code_query.toml), as RFC
   keeper-lsp-runs-inside-the-sandbox D7 fixes it. Kept a literal here for
   the reason the voice literal is: the tool sits above the Gate. *)
let code_query_gate_operation = "keeper_code_query"

type replayable =
  | Replay_write
  | Replay_execute
  | Replay_network_read
  | Replay_connector_post
  | Replay_connector_reaction
  | Replay_connector_thread
  | Replay_connector_slack_session
  | Replay_identity
  | Replay_voice_speak
  | Replay_media_read
  | Replay_code_query

let replayable_operation operation =
  if String.equal operation filesystem_write_gate_operation
  then Some Replay_write
  else if String.equal operation tool_execute_gate_operation
  then Some Replay_execute
  else if String.equal operation network_read_gate_operation
  then Some Replay_network_read
  else if String.equal operation connector_post_gate_operation
  then Some Replay_connector_post
  else if String.equal operation connector_reaction_gate_operation
  then Some Replay_connector_reaction
  else if String.equal operation connector_thread_gate_operation
  then Some Replay_connector_thread
  else if String.equal operation connector_slack_session_gate_operation
  then Some Replay_connector_slack_session
  else if String.equal operation identity_call_gate_operation
  then Some Replay_identity
  else if String.equal operation voice_speak_gate_operation
  then Some Replay_voice_speak
  else if String.equal operation media_read_gate_operation
  then Some Replay_media_read
  else if String.equal operation code_query_gate_operation
  then Some Replay_code_query
  else None
;;

let maker_of_operation operation : replayable Approved_effect_laws.maker =
  match replayable_operation operation with
  | Some call -> Host_makes call
  | None -> Keeper_makes
;;

type lane = Scoped_review_laws.lane =
  | Workspace_lane
  | External_service_lane

let lane_of_operation operation =
  match replayable_operation operation with
  | Some Replay_identity -> External_service_lane
  | Some
      ( Replay_write
      | Replay_execute
      | Replay_network_read
      | Replay_connector_post
      | Replay_connector_reaction
      | Replay_connector_thread
      | Replay_connector_slack_session
      | Replay_voice_speak
      | Replay_media_read
      | Replay_code_query )
  | None -> Workspace_lane
;;

let review_operation operation : Scoped_review_laws.operation =
  match scoped_review operation with
  | Some asked -> Scoped_review_laws.Scoped asked
  | None -> Scoped_review_laws.Plain (lane_of_operation operation)
;;

type boxed_execution =
  { run : Keeper_types_profile_sandbox.observation_run
  ; result : Masc_exec.Exec_dispatch.dispatch_result
  }

type taken_call =
  { patch_id : string
  ; cable_id : string
  ; judge_id : string
  ; call_id : string
  }

type authorization_source =
  | One_shot_resolution of string
  | Exact_always_rule of string
  | Keeper_always_allow
  | Workspace_always_allow
  | Readonly_sandbox
  | Local_output
  | Observed_in_box of boxed_execution
  | Judged_by_cable of taken_call

(* The closed reading of the shim's refusal, the same type the approval row
   stores. The child names which of its rules could not be installed over the
   boundary pipe, so nothing is read back out of stderr here. *)
type refusal_kind = Keeper_approval_queue_rules_types.observed_refusal_kind =
  | Socket_rule_not_applied
  | Write_rule_not_applied
  | Setup_failed
  | Unattributed

type observation =
  | Observed_result of boxed_execution
  | Observed_refused of
      { status : Unix.process_status
      ; stderr : string
      ; refusal_kind : refusal_kind
      }
  | Observed_partly_refused of { refusal_kind : refusal_kind }
  | Observation_unavailable of string

type authorization =
  { source : authorization_source
  ; audit_receipts : Keeper_approval.Audit.receipt list
  }

type deferred_reason =
  | Human_requested
  | Judge_requested
  | Auto_judge_unavailable of string
  | Mode_state_invalid of string
  | Already_asked
  | Cable_handover of Keeper_approval_queue_rules_types.cable_handover

type unavailable_reason =
  | Human_review_required
  | Queue_storage_unavailable of Keeper_approval_queue_result.storage_error
  | Approval_grant_unavailable of Keeper_approval_queue_result.grant_error
  | Approval_grant_consumption_in_progress of string

type refusal =
  { taken : taken_call
  ; stop :
      ( Patchbay_passage.not_delivered
        , Patch_walk_laws.block_reason
        , string
        , Patchbay_judges.silence )
        Tool_cable_laws.call_stop
  }

type decision =
  | Allow of authorization
  | Deferred of
      { operation : string
      ; approval_id : string
      ; reason : deferred_reason
      ; audit_receipts : Keeper_approval.Audit.receipt list
      }
  | Refused of refusal
  | Unavailable of unavailable_reason

type auto_judge_completion_rejection =
  | Completion_not_found
  | Completion_key_mismatch
  | Completion_invalid_identity
  | Completion_summary_not_pending
  | Completion_unbound_state
  | Completion_disposition_conflict
  | Completion_identity_conflict
  | Completion_status_conflict
  | Completion_provenance_mismatch
  | Completion_content_conflict

type auto_judge_resume_failure_code =
  | Resume_worker_start_failed
  | Resume_identity_unbound
  | Resume_completion_persistence_uncertain
  | Resume_completion_rejected of auto_judge_completion_rejection
  | Resume_judgment_resolution_failed
  | Resume_exact_state_not_completed

type auto_judge_resume_failure =
  { approval_id : string
  ; code : auto_judge_resume_failure_code
  ; operator_detail : string
  }

type auto_judge_resume_report =
  { requested : int
  ; started_ids : string list
  ; finalized_ids : string list
  ; skipped_ids : string list
  ; failures : auto_judge_resume_failure list
  ; queue_error : Keeper_approval_queue_result.storage_error option
  }
