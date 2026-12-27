(** Keeper_tool_execute_runtime — owner of the typed Shell IR execution
    pipeline and its public Keeper execution boundary. *)

val handle_tool_execute :
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  shell_ir_rewrite:(Masc_exec.Shell_ir.t -> (Masc_exec.Shell_ir.t, string) result) ->
    (** The caller's shell surface: it turns
        [masc] stages into delegated tool calls.  Required, because routing
        lives in the IR's sandbox field — a line that skips it is not refused,
        it runs as a host program named [masc], which is not the effect the
        caller asked for (#32730).  A lane with no turn to look a tool up in
        passes {!Keeper_shell_tool_command.refuse_reserved_command}, which
        answers rather than omits. A named SSH endpoint refuses a standalone
        reserved command before reaching the caller's rewrite. *)
  result_projection:Tool_output.model_projection ->
    (** The projection this call's result crosses on its way to the model,
        resolved for the lane running it
        ({!Keeper_tool_runtime.result_projection_for}). Output is returned
        inline while the result that carries it is within this projection's
        ceiling ({!Tool_bridge.fits_inline}) and is stored as blobs
        otherwise, so the bound Execute keeps is the one the lane declares. A
        caller with no lane to resolve passes
        {!Tool_output.default_model_projection}. *)
  args:Yojson.Safe.t ->
  unit ->
  string

val handle_tool_execute_with_outcome :
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  ?replay_gate_input:Yojson.Safe.t ->
    (** Host replay supplies the approved envelope. A mismatch with the
        freshly resolved envelope refuses before consulting other Gate policy;
        a legacy envelope without network mode cannot authorize a new replay. *)
  ?defer:
    ((turn_sandbox_factory:Keeper_sandbox_factory.t option ->
      Keeper_tool_execution.t) ->
     Keeper_tool_execution.t) ->
    (** [defer] receives the rest of the call once the endpoint, the cwd and
        the typed input have been accepted, and returns what the caller gets.
        A refusal in those checks never reaches it. The default runs the rest
        in place. A [defer] that runs it later passes the sandbox factory the
        rest should use, because the one given to this function belongs to the
        calling turn. *)
  shell_ir_rewrite:(Masc_exec.Shell_ir.t -> (Masc_exec.Shell_ir.t, string) result) ->
    (** The caller's shell surface: it turns
        [masc] stages into delegated tool calls.  Required, because routing
        lives in the IR's sandbox field — a line that skips it is not refused,
        it runs as a host program named [masc], which is not the effect the
        caller asked for (#32730).  A lane with no turn to look a tool up in
        passes {!Keeper_shell_tool_command.refuse_reserved_command}, which
        answers rather than omits. A named SSH endpoint refuses a standalone
        reserved command before reaching the caller's rewrite. *)
  result_projection:Tool_output.model_projection ->
    (** The projection this call's result crosses on its way to the model,
        resolved for the lane running it
        ({!Keeper_tool_runtime.result_projection_for}). Output is returned
        inline while the result that carries it is within this projection's
        ceiling ({!Tool_bridge.fits_inline}) and is stored as blobs
        otherwise, so the bound Execute keeps is the one the lane declares. A
        caller with no lane to resolve passes
        {!Tool_output.default_model_projection}. *)
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t
(** SSH validation refusals project location through the endpoint captured for
    this call. A cwd outside that namespace retains its path refusal while the
    location stays the captured endpoint's namespace: an
    [execution_location] object with an unavailable scope, the namespace
    resolution as its [reason], and null path and cwd fields — not a null
    location and not an unresolved endpoint. *)

module For_testing : sig
  val dispatch_override :
    (unit ->
     ( Masc_exec.Exec_dispatch.dispatch_result
     , Keeper_tooling.Execute_shell_ir.dispatch_error )
     result)
    option
    ref
  (** When set, an authorized call dispatches through this instead of the real
      shell, so tests can drive each outcome of a dispatch through the real
      production wiring (stream start, dispatch, stream end) without spawning a
      process. *)
end
