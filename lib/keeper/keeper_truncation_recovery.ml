let checkpoint_before_incomplete_response (checkpoint : Agent_core.Checkpoint.t) =
  let assistant (message : Agent_core.Types.message) =
    match message.role with Assistant -> true | User | System | Tool -> false
  in
  Keeper_turn_log_laws.before_rejected assistant checkpoint.messages
  |> Option.map (fun messages -> { checkpoint with messages })
;;

(* Every no-progress rejection the provider stopped at [MaxTokens] cuts the
   checkpoint before the incomplete response. Whether that cut is followed by a
   continuation attempt is a separate question -- see
   [run_try_provider_with_truncation_recovery]. The retry kind is read
   afterwards, by the lane, to decide whether a failed or unreachable
   continuation rotates (no deliverable content) or ends the lane (partial
   content). *)
let max_tokens_truncation_error error =
  match Keeper_internal_error.classify_masc_internal_error error with
  | Some (Keeper_internal_error.Accept_rejected { reason_kind; stop_reason; _ }) ->
    reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
    && stop_reason = Some Agent_core.Types.MaxTokens
  | Some
      ( Keeper_internal_error.Runtime_exhausted _
      | Keeper_internal_error.Resumable_cli_session _
      | Keeper_internal_error.Internal_unhandled_exception _
      | Keeper_internal_error.Internal_bridge_exception _
      | Keeper_internal_error.Internal_contract_rejected _
      | Keeper_internal_error.Incomplete_tool_transcript _
      | Keeper_internal_error.Terminal_effect_failed _
      | Keeper_internal_error.Provider_attempt_effect_fenced _
      | Keeper_internal_error.Tool_correction_lost _
      | Keeper_internal_error.Host_stopped_turn _
      | Keeper_internal_error.Runtime_connection_closed _
      | Keeper_internal_error.Receipt_persistence_failed _
      | Keeper_internal_error.Gate_replay_repair_required _
      | Keeper_internal_error.Provider_paths_waiting _ )
  | None ->
    false
;;

let thinking_was_enabled = function
  | Some false -> false
  | Some true | None -> true
;;

(* What a max-tokens rejection owes the checkpoint. Two things were decided by
   one condition here, and only one of them is about thinking.

   Turning thinking off is the remedy for a budget spent thinking, so it is
   worth a second attempt only when thinking was on and this candidate's wire
   can be told to stop. The second half is not rhetorical: some rows declare a
   thinking control that has no off state, and a categorical effort row whose
   ladder omits the off value cannot spell the disable at all. Which surfaces
   those are is catalog data, recorded in agent_core's
   docs/design/provider-reasoning-dialects.md; the decision here reads the
   typed answer. Attempting the retry on such a row spends the turn on a
   request refused before dispatch, and on a lane with one candidate there is
   nothing to rotate to (#36972).
   Dropping the rejected response is owed either way: accept judged it
   unusable, and a checkpoint that keeps it feeds it back as input on every
   later turn.

   Measured on a live keeper, 2026-09-03, with thinking off throughout: the model
   collapsed into one repeated word, accept rejected it at max_tokens, and
   message_assistant_text climbed 136 KB -> 308 KB over twelve turns, stepping
   30-40 KB on each collapse -- the size of the rejected text. Larger input
   makes the next collapse likelier, so the refused response was financing its
   own repeat.

   Decided without running anything, so the decision is checkable on its own. *)
type truncation_recovery =
  | Recovery_not_applicable
  | Retry_without_thinking of Agent_core.Checkpoint.t
  | Drop_rejected_response of Agent_core.Checkpoint.t

let truncation_recovery ~enable_thinking ~thinking_can_be_disabled ~result ~checkpoint =
  match result, checkpoint with
  | Error error, Some checkpoint when max_tokens_truncation_error error -> (
    match checkpoint_before_incomplete_response checkpoint with
    | None -> Recovery_not_applicable
    | Some cut ->
      if thinking_was_enabled enable_thinking && thinking_can_be_disabled
      then Retry_without_thinking cut
      else Drop_rejected_response cut)
  | Error _, _ | Ok _, _ -> Recovery_not_applicable
;;

(* A cut checkpoint is worth nothing unless the next turn loads it. The agent
   core's sink already persisted the checkpoint that carries the rejected
   response, at [After_assistant_collected]; this write, at the same turn
   count, replaces it. The lane's callers do not persist what this function
   returns: the Error branch drops [checkpoint_after], so the durable state
   would otherwise still hold the refused text. Measured on one measured Keeper,
   2026-09-05: the same 31 KB collapse sat in the checkpoint four times, one
   copy per rejected turn (#33267). *)
let persist_dropped_response
      ~(checkpoint_sink : Agent_core.Agent.checkpoint_sink option)
      ~now
      (cut : Agent_core.Checkpoint.t)
  =
  match checkpoint_sink with
  | None -> Ok ()
  | Some sink ->
    sink
      { Agent_core.Agent.stage = Agent_core.Agent.After_rejected_response_dropped
      ; turn = cut.turn_count
      ; checkpoint = cut
      ; timestamp = now
      }
;;

(* Effort is a thinking modifier: the wires that admit it at all reject the
   pair enable_thinking=false + reasoning_effort
   (backend_anthropic.validate_thinking_controls fails the request), so the
   no-thinking retry below must strip it from the candidate — otherwise the
   retry dies in request validation instead of continuing the turn it was
   meant to rescue. *)
let candidate_without_reasoning_effort
    (candidate : Llm_provider.Provider_config.t) : Llm_provider.Provider_config.t =
  { candidate with Llm_provider.Provider_config.reasoning_effort = None }
;;

(* Asked of the request the retry would actually send, not of an approximation
   of it: the same candidate, effort stripped, thinking off.

   [Complete_common.validate_all] is the admission every request meets on its
   way out ([Complete.complete], [Complete_sync], [Complete_stream] all begin
   there), and it routes the thinking question by provider kind, each kind to
   the rule that actually governs it. A narrower predicate would answer for
   some kinds and guess for the rest: read on its own,
   [thinking_control_request_rejection] calls a row whose thinking control
   lives on a separate capability axis unable to disable, when that wire turns
   thinking off by sending no thinking field at all. *)
let retry_without_thinking_admitted (candidate : Llm_provider.Provider_config.t) =
  let retry_cfg =
    { (candidate_without_reasoning_effort candidate) with
      Llm_provider.Provider_config.enable_thinking = Some false
    ; preserve_thinking = Some false
    }
  in
  Result.is_ok (Llm_provider.Complete_common.validate_all retry_cfg)
;;
