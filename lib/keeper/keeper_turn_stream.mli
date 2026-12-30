(** What a running turn reports, published for a chat reader in the order it
    came.

    A turn reports from several fibers: the one that reads the provider, and
    the hooks of tools that run side by side. Each report is taken whole before
    the next one. Its tool calls are collected, its text is redacted across
    deltas, and the chat events it means are published. An operator's turn and
    an autonomous turn report through this same module. *)

type t

val create :
  base_path:string ->
  redaction:Keeper_secret_redaction.t ->
  generation:int ->
  stored_attachments:(Ids.Execution_id.t -> Agent_core_sha256.t list) ->
  publish:(Keeper_chat_events.keeper_chat_event -> unit) ->
  t
(** [generation] is the sequence number of the turn's [Run_started] event.
    [stored_attachments] names the attachments a finished call stored; they are
    published behind its result. *)

val on_event : t -> Agent_core.Types.sse_event -> int
(** One event of the provider's stream. Returns the scope of the provider call
    it belongs to ({!Keeper_stream_tool_accum.current_stream_scope}). *)

val on_observation :
  t -> Keeper_hooks_agent_core.tool_stream_observation -> (unit, string) result
(** What the turn driver or an official client reports beside the stream.
    [Error] is a report that contradicts the calls the stream showed. It has
    been published as a protocol error; whether the turn goes on is the
    caller's to say. *)

val effect_attempted : t -> bool
(** Whether any candidate in this turn reported an effect-capable attempt.
    Neither a tool's presence on the stream nor missing evidence proves this.
    A later candidate cannot retract the observation. *)

val tool_occurrence :
  t -> Agent_core.Tool_contract.Invocation.t -> Keeper_chat_events.tool_stream_occurrence option
(** A question before execution can have an exact row, even for an empty
    or repeated provider id. No matching admission leaves it unbound. *)

val on_tool_result_ready :
  t ->
  tool_call_id:string ->
  turn:int ->
  planned_index:int ->
  execution_id:Ids.Execution_id.t ->
  is_error:bool option ->
  (unit, string) result
(** A call ran and its record is committed. [Error] as in {!on_observation}. *)

val publish : t -> Keeper_chat_events.keeper_chat_event -> unit
(** An event that the turn itself has for the reader, in its place among the
    reports. *)

val close : t -> Keeper_chat_agent_core_stream_bridge.state
(** Publishes the text that redaction still holds. Every later report is
    ignored, so the caller alone publishes how the turn ended. The state says
    what the reader has seen. *)

(** {1 The calls the turn made} *)

val tool_calls : t -> Keeper_chat_store.tool_call list
(** {!Keeper_stream_tool_accum.to_tool_calls}. *)

val tool_calls_for_failure : t -> Keeper_chat_store.tool_call list
(** {!Keeper_stream_tool_accum.to_tool_calls_for_failure}. *)

val calls_are_sealed : t -> bool
(** {!Keeper_stream_tool_accum.current_scope_is_sealed}. *)
