(** Keeper_tool_execute_runtime — owner of the typed Shell IR execution
    pipeline and its public Keeper execution boundary. *)

(** The member of an Execute payload that holds the milliseconds the call took.
    {!Keeper_execute_background} writes it into its start result under this
    name, as a finished Execute payload does. *)
val execution_time_field : string

(** The answer of an Execute payload for the repeat guard: the payload without
    its execution time, which measures the call and changes on every run.
    [None] for output that is not a JSON object, such as a failure the tool
    bridge rewrote; the guard then hashes the whole output. *)
val answer_of_output : string -> Yojson.Safe.t option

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

val gate_operation : string
(** The Gate operation name this runtime submits under. Shared with the replay
    path so an approved execute is recognised rather than skipped. *)

val execute_gate_input :
  input:Yojson.Safe.t ->
  stdin:Tool_output.artifact_ref option ->
  cwd:string ->
  sandbox_profile:string ->
  sandbox_target:string ->
  ssh_endpoint:Exec_ssh_endpoint.t option ->
  network_mode:Keeper_types_profile_sandbox.network_mode ->
  Yojson.Safe.t
(** The Gate input an execute submits: the tool arguments with the resolved
    [cwd] upserted into them, wrapped with the [cwd], sandbox profile, target,
    and configured network mode the approval is granted under. [ssh_endpoint]
    is the declaration of the SSH endpoint the command runs on, [None] on any
    other route: [sandbox_target] names an SSH route by host alone, so the
    declaration is what tells two accounts on one host apart, and an approval
    replayed after the declaration changed no longer matches. [stdin] is the
    stored result the command reads, whose size and preview the arguments do not
    show; carrying the store's own reference also keeps the result from the blob
    sweep while the approval waits. This is the producer
    side of the contract {!replay_args_of_gate_input} decodes; tests build
    their stored-approval fixtures through it so the two cannot drift. *)

val replay_args_of_gate_input : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Recover the approved tool arguments from the stored Gate input.

    The Gate request wraps the arguments with execution context rather than
    re-encoding them, so the approved arguments are returned verbatim —
    including the [cwd] the submitting turn resolved and upserted into them.
    Replaying that [cwd] is the point: the approval describes one working
    directory, and re-deriving the current turn's default would execute
    somewhere the operator never saw.

    The envelope's sibling [cwd]/[sandbox_profile]/[sandbox_target]/[network_mode] fields
    stay behind. The handler re-derives the sandbox from the current turn and
    rebuilds the envelope, so a sandbox that moved between approval and replay
    produces a different canonical input and fails the match rather than
    executing under a profile the approval did not describe. *)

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
  val secret_files_for_source :
    source:Keeper_gate.authorization_source ->
    observed:(unit -> string list) ->
    prepare:(unit -> (string list, string) result) ->
    (string list, string) result
  (** Production identity selection at the Execute boundary: an already
      executed boxed result reads its bound identity instead of refreshing it. *)

  (* Test seam: when set, [handle_tool_execute_typed] routes its dispatch
     through this override instead of the real shell dispatch, so tests can
     drive each rejected-dispatch branch through the real production wiring
     (stream start -> dispatch -> stream end) without spawning a process. *)
  val dispatch_override :
    (unit ->
     ( Masc_exec.Exec_dispatch.dispatch_result
     , Keeper_tooling.Execute_shell_ir.dispatch_error )
     result)
    option
    ref

  val model_execute_location_fields :
    remote_workspace_root:string option ->
    config:Workspace.config ->
    meta:Keeper_meta_contract.keeper_meta ->
    args:Yojson.Safe.t ->
    cwd:string ->
    (string * Yojson.Safe.t) list

  val redact_execute_output :
    base_path:string ->
    keeper_name:string ->
    stdout:string ->
    stderr:string ->
    string * string * string

  val redact_execute_output_with_additional_secret_files :
    additional_secret_files:string list ->
    base_path:string ->
    keeper_name:string ->
    stdout:string ->
    stderr:string ->
    string * string * string
end
