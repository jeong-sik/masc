type t =
  | Gate_continuation_unresumable
  | Gate_context_frontier_missing
  | Gate_canonical_context_changed
  | Claim_held_by_this_process
  | Task_reference_unbound
  | Continuation_on_other_runtime

type Agent_core.Error.carrier += Official_client_session_refused of t

let all =
  [ Gate_continuation_unresumable
  ; Gate_context_frontier_missing
  ; Gate_canonical_context_changed
  ; Claim_held_by_this_process
  ; Task_reference_unbound
  ; Continuation_on_other_runtime
  ]
;;

let code = function
  | Gate_continuation_unresumable -> "official_client_gate_session_unresumable"
  | Gate_context_frontier_missing -> "official_client_gate_context_frontier_missing"
  | Gate_canonical_context_changed -> "official_client_gate_canonical_context_changed"
  | Claim_held_by_this_process -> "official_client_session_claim_held"
  | Task_reference_unbound -> "official_client_task_reference_unbound"
  | Continuation_on_other_runtime -> "official_client_continuation_on_other_runtime"
;;

let to_string = function
  | Gate_continuation_unresumable ->
    "the client cannot go on with the conversation this request stopped in, because its \
     tools changed while the request waited or the conversation did not open again"
  | Gate_context_frontier_missing ->
    "nothing shows that the client's conversation still matches the Keeper's history, so \
     this request cannot go on in it"
  | Gate_canonical_context_changed ->
    "the Keeper's history or instructions changed while this request waited, so it cannot \
     go on in the client's conversation"
  | Claim_held_by_this_process ->
    "another turn of this server still has the client's conversation open"
  | Task_reference_unbound ->
    "the client's conversation is not the one this request stopped in"
  | Continuation_on_other_runtime ->
    "the runtime that holds the conversation of this request is no longer one of the \
     Keeper's runtimes, and no other one can go on with it"
;;

type lane_step =
  | Next_candidate
  | Stop_lane

let lane_step = function
  | Continuation_on_other_runtime -> Next_candidate
  | Gate_continuation_unresumable
  | Gate_context_frontier_missing
  | Gate_canonical_context_changed
  | Claim_held_by_this_process
  | Task_reference_unbound -> Stop_lane
;;

let core_error refusal =
  Agent_core.Error.Internal_carried
    { message = to_string refusal; carrier = Official_client_session_refused refusal }
;;

let of_core_error = function
  | Agent_core.Error.Internal_carried { carrier = Official_client_session_refused refusal; _ }
    -> Some refusal
  | ( Agent_core.Error.Api _
    | Provider _
    | Agent _
    | Mcp _
    | Config _
    | Serialization _
    | Io _
    | Orchestration _ | Media _
    | Internal _
    | Internal_carried _ ) -> None
;;

let should_try_next error =
  match of_core_error error with
  | Some refusal ->
    (match lane_step refusal with
     | Next_candidate -> true
     | Stop_lane -> false)
  | None -> false
;;
