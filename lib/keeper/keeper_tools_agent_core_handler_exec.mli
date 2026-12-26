(** Core execution body for keeper tool AGENT_CORE handler. *)

type execution_result =
  { tool_result : Tool_result.result
  ; returned : string  (** All the text the tool gave back, for the judge of a later call. *)
  ; failure_effect_disposition : Tool_result.failure_effect_disposition option
  ; deferred_kind : Keeper_tool_execution.deferred_kind option
  ; terminal_effect_receipt : Keeper_tool_execution.terminal_effect_receipt option
  }

(** Execute a keeper tool call with full observability: telemetry,
    failure observation and exception handling. Called from
    [Keeper_tools_agent_core_handler] after input validation.

    All parameters that were previously captured from the outer
    [make_keeper_tool_handler] closure are passed explicitly. *)
val execute_with_observers
  :  capability_surface:Keeper_capability_surface.t
  -> name:string
  -> ?descriptor:Keeper_tool_descriptor.t
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> publication_recovery:
       Keeper_publication_recovery_availability.turn_context
  -> ctx_snapshot:Keeper_types.working_context
  -> keeper_turn_id:int option
  -> ?source_context:Keeper_tool_call_log_context.turn_context
  -> ?prepared_file:Keeper_tool_filesystem_runtime.prepared_file
  -> ?turn_sandbox_factory:Keeper_sandbox_factory.t
  -> ?sw:Eio.Switch.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t
  -> ?net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?mcp_session_id:string
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> principal:Outside_text_writer.principal option
  -> release_post:Keeper_chat_writer.release_post
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> ?execution_scope:Keeper_execution_scope_id.t
  -> ?agent_core_invocation:Agent_core.Tool_contract.Invocation.t
  -> ?result_projection:Tool_output.model_projection
  -> input:Yojson.Safe.t
  -> unit
  -> execution_result
