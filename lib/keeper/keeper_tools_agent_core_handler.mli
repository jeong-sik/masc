(** Keeper_tools_agent_core_handler — Tool handler factory for Agent.run().

    Skeleton module: validation and dispatch. The heavy execution body lives
    in [Keeper_tools_agent_core_handler_exec]; telemetry helpers live in
    [Keeper_tools_agent_core_handler_telemetry].  Bundle assembly lives in
    [Keeper_tools_agent_core_bundle].

    @since P1 extraction *)

type prepared_file =
  | Prepared_edit of Keeper_tool_filesystem_runtime.prepared_edit
  | Prepared_write of Keeper_tool_filesystem_runtime.prepared_write
(** One file operation the bundle has already opened ahead of the SDK batch.
    The handler consumes it through [?prepared_file]. The consumer still
    checks current confinement and owner, and the value supplies no
    authorization or replay evidence. *)

(** Build the per-tool handler closure used by both internal and
    alias tool entries. The closure dispatches via
    [execute_keeper_tool_call_with_outcome] using [~name] as the
    INTERNAL tool name (telemetry SSOT). Descriptor-backed callers pass the
    process-owned canonical [?descriptor] and its model-visible [?model_name].
    The handler takes the canonical input schema and derives validation and
    translation from the descriptor's typed policy before dispatch; a supplied
    [?prepare_input] is ignored on this path.

    Without a descriptor and model-visible name, [?prepare_input] supplies
    input preparation when provided; otherwise [~input_schema] is used for
    pre-execution validation.

    The closure's [result_projection] is the projection this call's result
    crosses on its way to the model, resolved for the lane running it. A
    caller that has no lane leaves it out, and a handler that sizes its
    output falls back to the descriptor's own projection.

    [keeper_turn_id] is asked each time a call runs and names the keeper turn
    the call's [keeper_tool_call] broadcast is filed under -- the one the
    tool-call ledger row names. It is a function because the turn context it
    reads is filled after the bundle is built. [source_context], when supplied,
    is read once at invocation entry and passed unchanged through dispatch.
    That same snapshot supplies the turn id when available. Callers without
    source context retain [keeper_turn_id] attribution without inventing a
    source Task. [prepared_file] selects the owned
    file capability consumer ({!prepared_file}) and requires its matching
    canonical Edit or Write descriptor. Its consumer still checks current
    confinement and owner; it supplies no authorization or replay evidence.
    Omission uses ordinary dispatch. A prepared call supplies its original
    [source_context] snapshot. *)
val make_keeper_tool_handler
  :  capability_surface:Keeper_capability_surface.t
  -> name:string
  -> ?descriptor:Keeper_tool_descriptor.t
  -> ?model_name:string
  -> input_schema:Yojson.Safe.t
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> publication_recovery:
       Keeper_publication_recovery_availability.turn_context
  -> ctx_snapshot:Keeper_types.working_context
  -> keeper_turn_id:(unit -> int option)
  -> ?source_context:(unit -> Keeper_tool_call_log_context.turn_context option)
  -> ?prepared_file:prepared_file
  -> ?turn_sandbox_factory:Keeper_sandbox_factory.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> ?execution_scope:Keeper_execution_scope_id.t
  -> ?record_gate_result:
       (operation:string -> input:Yojson.Safe.t -> Tool_result.result -> unit)
  -> ?observe_execution_evidence:
       (failure_effect_disposition:Tool_result.failure_effect_disposition option
        -> deferred_kind:Keeper_tool_execution.deferred_kind option
        -> unit)
  -> ?on_completed:
       (Keeper_tool_execution.terminal_effect_receipt option -> unit)
  -> ?on_deferred:(unit -> unit)
  -> ?on_external_effect_deferred:(approval_id:string option -> unit)
  -> ?on_failed:(Keeper_tools_agent_core.terminal_effect_failure -> unit)
  -> ?prepare_input:
       (Yojson.Safe.t -> (Yojson.Safe.t, Tool_result.result) result)
  -> unit
  -> ?agent_core_invocation:Agent_core.Tool_contract.Invocation.t
  -> ?result_projection:Tool_output.model_projection
  -> Yojson.Safe.t
  -> Tool_result.result

val make_keeper_tool_handler_from_meta
  :  name:string
  -> ?descriptor:Keeper_tool_descriptor.t
  -> ?model_name:string
  -> input_schema:Yojson.Safe.t
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> publication_recovery:
       Keeper_publication_recovery_availability.turn_context
  -> ctx_snapshot:Keeper_types.working_context
  -> keeper_turn_id:(unit -> int option)
  -> ?source_context:(unit -> Keeper_tool_call_log_context.turn_context option)
  -> ?prepared_file:prepared_file
  -> ?turn_sandbox_factory:Keeper_sandbox_factory.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> ?execution_scope:Keeper_execution_scope_id.t
  -> ?record_gate_result:
       (operation:string -> input:Yojson.Safe.t -> Tool_result.result -> unit)
  -> ?observe_execution_evidence:
       (failure_effect_disposition:Tool_result.failure_effect_disposition option
        -> deferred_kind:Keeper_tool_execution.deferred_kind option
        -> unit)
  -> ?on_completed:
       (Keeper_tool_execution.terminal_effect_receipt option -> unit)
  -> ?on_deferred:(unit -> unit)
  -> ?on_external_effect_deferred:(approval_id:string option -> unit)
  -> ?on_failed:(Keeper_tools_agent_core.terminal_effect_failure -> unit)
  -> ?prepare_input:
       (Yojson.Safe.t -> (Yojson.Safe.t, Tool_result.result) result)
  -> unit
  -> ?agent_core_invocation:Agent_core.Tool_contract.Invocation.t
  -> ?result_projection:Tool_output.model_projection
  -> Yojson.Safe.t
  -> Tool_result.result
(** Explicit compatibility path for tests and callers without an enclosing
    Keeper turn. It may project introspection from metadata. *)
