(** Runtime dispatch for descriptor-backed agent tools.

    [Keeper_tool_dispatch_runtime] owns cross-cutting execution bookkeeping. This module
    owns the descriptor-selected lowerer/handler route for first-class agent
    tools such as [Execute], [Read], [Grep], and [WebSearch]. *)

(* [sw] / [clock] / [proc_mgr] / [net] /
   [mcp_session_id] are optional Eio resource fields.  Eio-bound
   descriptor handlers (masc_keeper_msg, masc_keeper_up, etc.) check
   for [Some] and return a typed "Eio context not provided" failure
   when unset. *)
type context =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; publication_recovery :
      Keeper_publication_recovery_availability.turn_context
  ; ctx_work : Keeper_types.working_context
  ; turn_sandbox_factory : Keeper_sandbox_factory.t option
  ; sw : Eio.Switch.t option
  ; clock : float Eio.Time.clock_ty Eio.Resource.t option
  ; proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option
  ; mcp_session_id : string option
  ; continuation_channel : Keeper_continuation_channel.t option
    (** Originating connector conversation of the current turn;
        lets async tools route completion wakes back. *)
  ; principal : Outside_text_writer.principal option
    (** Whom the turn works for, fixed when the turn opened
        ({!Keeper_turn_principal}) and given to the tool bundle the turn
        builds, so a call the turn resumes after a restart reads it too.
        [None] on callers without a turn (tests, direct dispatch), whose reads
        work for [Nobody]: no one was confirmed. *)
  ; release_post : Keeper_chat_writer.release_post
    (** Asked before a tool puts a text into the conversation of
        [continuation_channel]: the turn's answer cable holds it there as it
        holds the final reply. *)
  ; gate_context : (unit -> Keeper_gate.causal_context) option
    (** Exact outer-turn evidence forwarded opaquely to the Keeper Gate. *)
  ; turn_ref : Ids.Turn_ref.t option
    (** The outer Keeper turn this call belongs to, for tools that record
        per-turn evidence. [None] on callers without turn context (tests,
        direct dispatch). *)
  ; gate_grant : Keeper_gate.cycle_grant option
    (** Exact human decision delivered to this Keeper lane. Permission-capable
        handlers must match it against the normalized request before use. *)
  ; tool_use_id : string option
    (** #35456: the parent agent-core invocation's tool_use_id, carried so
        in-process sub-calls (vision candidate attempts) can join their
        start/termination rows to this call. [None] on callers without
        invocation context (tests, direct dispatch). *)
  ; invocation : Agent_core.Tool_contract.Invocation.t option
    (** The invocation whose whole work this call is. [None] too for a [masc]
        stage of a shell line, which shares the line's with other stages. *)
  ; trace_id : string option
  ; source_context : Keeper_tool_call_log_context.turn_context option
    (** Immutable context captured for this invocation. None means unavailable;
        the Keeper current task never substitutes for it. *)
  ; execution_scope : Keeper_execution_scope_id.t option
    (** The chat execution this call runs for: the one whose turn would end on
        a wait the call asks for. [None] on callers that serve no chat
        execution (composition sub-calls, tests, direct dispatch). *)
  ; result_projection : Tool_output.model_projection option
    (** The projection this call's result crosses on its way to the model,
        resolved for the lane running the call. [None] when the caller did
        not resolve a lane (composition sub-calls, tests); a handler that
        sizes its output then uses its descriptor's own projection, the
        narrower one. *)
  ; capability_surface : Keeper_capability_surface.t
    (** The Tool and Skill authority frozen for this turn. Tool listing,
        capability search, Skill validation and publication, and Lane Add-on
        calls read it instead of the Keeper's metadata. *)
  }

val descriptor_for_internal : string -> Keeper_tool_descriptor.t option

val handle :
  ?prepared_edit:Keeper_tool_filesystem_runtime.prepared_edit ->
  ?prepared_write:Keeper_tool_filesystem_runtime.prepared_write ->
  context ->
  descriptor:Keeper_tool_descriptor.t ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t option
