(** Generic cross-domain tool-result guidance.

    The closed variant below is the only way to reach a [tool_guidance.*]
    prompt key: call sites construct an arm with its data, {!to_string}
    renders the managed template from [config/prompts/tool_guidance.md]. Raw
    key strings never appear at call sites. A template that does not render
    is logged and falls back to the bare data — never to prose written in
    OCaml (#32848 precedent).

    Domain-specific guidance keeps its own local variant next to the producer
    ([Keeper_tool_filesystem_guidance.t], the [keeper.gate_replay]
    state arms, [Subset_rewrite.t]); this type is only for guidance with no
    single domain home. *)

type t =
  | Broadcast_delivery_rejected of { request_id : string }
  (** The broadcast write persisted but the explicit Keeper delivery was
      rejected; the model must not resend. *)
  | Broadcast_content_required
  (** keeper_broadcast arrived with an empty content payload. *)
  | Workspace_message_delivery_rejected
  (** Same delivery rejection on the operator surface, without a
      request_id. *)
  | Post_execution_hook_failed
  (** The tool completed; only its post-execution hook failed. *)
  | Mcp_outcome_unknown
  (** An official-client MCP call's outcome is unknown; the call id must
      not be retried. *)
  | Terminal_tool_completed
  (** A terminal tool already completed in this turn; a later tool call is
      refused without another host effect. *)
  | Withdrawn_before_start
  (** The client stopped waiting for a call that had not started, so it did
      not run. *)
  | Turn_ended_before_start
  (** The turn ended while a call was in its review, so it did not run. A
      person may have stopped it there, so this does not offer the call
      again. *)
  | Reject_verdict_requires_reason
  (** A reviewer REJECT verdict arrived with an empty reason. *)
  | Reject_verdict_flaws_unusable of { detail : string }
  (** A reviewer REJECT verdict named flaws that make no list; [detail] says
      why. *)
  | Approve_verdict_takes_no_flaws
  (** A reviewer APPROVE verdict named flaws. *)
  | No_metrics_found_for_agent of { agent : string }
  | Invalid_agent_card_action of
      { action_quoted : string (** Already OCaml-quoted ([Printf %S]). *)
      ; valid_actions : string
      }

(** Render the arm's managed template; on render failure log and return the
    bare data (never inline prose). *)
val to_string : t -> string
