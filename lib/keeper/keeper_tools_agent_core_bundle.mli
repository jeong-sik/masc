(** Tool bundle assembly for keeper Agent Core execution. *)

(** Build the keeper's full [tool_bundle]: internal tools +
    alias-registered (public name) tools that translate input to
    internal payloads. The cleanup thunk releases per-turn sandbox
    runtimes (Docker case). *)
val make_tool_bundle_for_capability_surface
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> publication_recovery:
       Keeper_publication_recovery_availability.turn_context
  -> ctx_snapshot:Keeper_types.working_context
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> principal:Outside_text_writer.principal option
  -> release_post:Keeper_chat_writer.release_post
  -> ?gate_context:Keeper_gate_causal_context.t
  -> ?hitl_resolutions:Keeper_hitl_resolution_batch.t
  -> ?on_gate_deferred:(string -> unit)
  -> ?identity_surface:Keeper_tools_agent_core.attached_surface
  -> ?attached_tool_loading:Keeper_types_profile_defaults.attached_tool_loading
  -> ?turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell
  -> ?checkpoint_owner:(unit -> Runtime_execution.checkpoint_owner option)
  -> ?tool_result_inline_ceiling_bytes:(unit -> int)
  -> ?execution_scope:Keeper_execution_scope_id.t
     (** The chat execution this turn serves. [keeper_receipt_wait] reads it to
         tell a request another execution already waits for. *)
  -> ?accepted_receipt_waits:string list
     (** What the journal of a resumed native call already holds
         ({!Keeper_direct_native_continuation.accepted_receipt_waits}). The
         terminal state starts with these waits, so the turn ends on them as it
         would have in the process that accepted them. *)
  -> turn_sandbox_factory:Keeper_sandbox_factory.t
     (** The sandbox runtimes of the turn, made for the same [meta]. The caller
         owns it, for example with {!Keeper_sandbox_factory.create_for_switch}:
         building the bundle runs approved calls, which can start a container
         before there is a bundle whose [cleanup] could release it. *)
  -> capability_surface:Keeper_capability_surface.t
  -> unit
  -> (Keeper_tools_agent_core.tool_bundle, Tool_bridge.schema_error) result
(** Build a bundle from the immutable Tool and Skill authority frozen by the
    turn caller. Both discovery tools also use the selected service schemas
    of [identity_surface] when the turn has the full MASC tool set.

    A tool whose declaration permits deferred loading is named in the
    [keeper_tool_search] listing instead of carrying its schema on the first
    request. A turn with no callable loader carries every admitted schema.

    [checkpoint_owner] is asked on each tool call, not when the bundle is
    built: the turn resolves its runtime afterwards, and a heterogeneous lane
    fallback can change the answer between attempts. The result-ceiling
    callback supplies the selected official client's limit: Claude Code uses
    {!Runtime_execution.claude_code_inline_result_bytes}; Codex and Antigravity
    use {!Common.max_tool_result_wire_bytes}. Agent Core uses
    {!Common.max_agent_core_inline_result_bytes}. Before an attempt is observed,
    the descriptor's own projection stands. The handler receives the same
    answer, so a thread read sizes its page by it.

    Attached-service tools are rebuilt by [project_for_runtime] with that
    materialized candidate's image admission and text ceiling. For Agent Core,
    the selected provider's frozen image capability must also permit it. The direct
    surface and deferred loader use the same closures and share the existing
    load receipts. An in-flight call never reads a later candidate's policy.
    Their text threshold does not bound native images, so official-client
    [result_bounds] omits them instead of claiming a total result limit. *)

module For_testing : sig
  val make_tool_bundle
    :  config:Workspace.config
    -> meta:Keeper_meta_contract.keeper_meta
    -> publication_recovery:
         Keeper_publication_recovery_availability.turn_context
    -> ctx_snapshot:Keeper_types.working_context
    -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
    -> ?continuation_channel:Keeper_continuation_channel.t
    -> ?gate_context:Keeper_gate_causal_context.t
    -> ?hitl_resolutions:Keeper_hitl_resolution_batch.t
    -> ?on_gate_deferred:(string -> unit)
    -> capability_surface:Keeper_capability_surface.t
    -> ?turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell
    -> ?execution_scope:Keeper_execution_scope_id.t
    -> unit
    -> Keeper_tools_agent_core.tool_bundle

  val make_tools
    :  config:Workspace.config
    -> meta:Keeper_meta_contract.keeper_meta
    -> publication_recovery:
         Keeper_publication_recovery_availability.turn_context
    -> ctx_snapshot:Keeper_types.working_context
    -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
    -> ?turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell
    -> capability_surface:Keeper_capability_surface.t
    -> unit
    -> Agent_core.Tool.t list

  val ordinary_on_failed
    :  mark_terminal_effect_failed:
         (Keeper_tools_agent_core.terminal_effect_failure -> unit)
    -> Keeper_tool_descriptor.runtime_handler
    -> Keeper_tools_agent_core.terminal_effect_failure
    -> unit
  (** The failure callback the bundle hands every ordinary descriptor's
      handler, applied to that descriptor's runtime handler. It calls
      [mark_terminal_effect_failed], which fails the provider turn, only when
      that handler's failure with this effect disposition ends the turn. *)

  val initial_terminal_effect_state :
    Keeper_gate_replay.resolution_input list ->
    Keeper_tools_agent_core.terminal_effect_state

  val terminal_externalization_failure :
    Keeper_tools_agent_core.terminal_effect_state ->
    Tool_bridge.externalization_error ->
    Keeper_tools_agent_core.terminal_effect_failure option
end
