open Connector_laws

type t = Connector_laws.issue

let unspecified = Explain Unspecified
let interrupted = Explain Interrupted
let uncertain = Check_effect

let to_wire = Connector_notice.to_wire
let message = Connector_notice.message
let of_wire = Connector_notice.of_wire

let attempt_effect = function
  | Keeper_provider_attempt_effect_core.No_effect_observed -> No_evidence
  | Effect_attempted | Observation_unavailable -> Uncertain

let rec internal = function
  | Keeper_internal_error.Terminal_effect_failed { effect_disposition; _ } ->
    let evidence =
      match effect_disposition with
      | Tool_result.Proven_pre_effect -> No_evidence
      | Proven_post_effect -> Committed
      | Effect_outcome_unknown -> Uncertain
    in
    Unspecified, evidence
  | Provider_attempt_effect_fenced { effect_disposition; cause; _ }
  | Tool_correction_lost { effect_disposition; cause; _ } ->
    let reason, inner =
      match cause with
      | Fenced_masc cause -> internal cause
      | Fenced_core _ -> Unspecified, No_evidence
    in
    reason, combine_effect (attempt_effect effect_disposition) inner
  | Receipt_persistence_failed _ | Gate_replay_repair_required _
  | Incomplete_tool_transcript _
  | Runtime_connection_closed { turn_accepted = true; _ } -> Interrupted, Uncertain
  | Runtime_connection_closed { turn_accepted = false; _ }
  | Runtime_exhausted _ | Official_client_recovery_required _ -> Unavailable, No_evidence
  | Provider_paths_waiting _ -> Busy, No_evidence
  | Resumable_cli_session _ | Host_stopped_turn _ -> Interrupted, No_evidence
  | Accept_rejected _ -> No_answer, No_evidence
  | Internal_unhandled_exception _ | Internal_bridge_exception _
  | Internal_contract_rejected _ -> Unspecified, No_evidence

let of_request ({ cause } : Keeper_request_failure.t) =
  let reason, prior =
    match cause with
    | Masc cause -> internal cause
    | Provider_timeout _ -> Timeout, No_evidence
    | Provider_connect_failed _ | Provider_network _ ->
      (* The request classifier already identifies typed network timeouts. *)
      let kind = Keeper_request_failure.failure_kind_of_cause cause in
      if Keeper_request_failure.Failure_kind.equal kind Silent
      then Timeout, No_evidence
      else Unavailable, No_evidence
    | Provider_rate_limited _ -> Busy, No_evidence
    | Context_overflow _ -> Conversation_full, No_evidence
    | Gate_session_full { activity; _ } ->
      let prior =
        match activity with
        | No_activity_observed -> No_evidence
        | Activity_observed -> Uncertain
      in
      Conversation_full, prior
    | Input_capacity -> Input_limit, No_evidence
    | Operator_cancelled | Server_restarted -> Interrupted, No_evidence
    | Turn_continuation_unpersisted _ -> Interrupted, Uncertain
    | No_visible_reply _ -> No_answer, No_evidence
    | Account_refused _ | Provider_auth_required _ | Provider_key_refused _
    | Provider_quota_exhausted _ | Provider_spawn_refused _ | Configuration_refused _
    | Server_not_initialized | Dispatch_unavailable | Keeper_meta_unresolved _
    | Keeper_not_registered _ | Turn_resources_unavailable _ | Runtime_selection_failed _
    | User_row_unpersisted _ -> Unavailable, No_evidence
    | Reply_contract_rejected _ -> Unspecified, Uncertain
    | Core _ | Invocation_rejected _ | Chat_identity_mismatch
    | Raised _ -> Unspecified, No_evidence
  in
  notice reason prior
