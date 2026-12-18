(** Mid-turn and closing checkpoint writes for one Keeper dispatch. *)
type t

type source =
  | Native_continuation
  | Keeper_checkpoint of Agent_core.Checkpoint.t option
(** A native continuation owns its input. Otherwise the executing Keeper
    captures its predecessor before dispatch. [None] means no resume checkpoint. *)

val create :
  base_path:string -> keeper_name:string -> session_dir:string ->
  trace_id:Keeper_id.Trace_id.t -> turn_id:int -> turn_log:Keeper_turn_log_turn.t ->
  source:source -> history:Keeper_turn_history.t -> working_context:Yojson.Safe.t option ->
  ?on_stage:(Agent_core.Agent.checkpoint_stage -> unit) -> unit -> t
(** Every write saves the checkpoint it is given as [history] would be
    saved ({!Keeper_turn_history.save}): whole, or as a tail after its base. *)

val progress : t -> Keeper_checkpoint_progress.t
(** The driver observes stages and the writer records confirmed saves in this
    same dispatch's progress. *)

(** [checkpoint] as the turn's history: a tail turn's keeps the base and
    the read proof of the tail the turn loaded. *)
val history_of : t -> Agent_core.Checkpoint.t -> Keeper_turn_history.t

(** A save's stored checkpoint as the turn's history, proven by the save's
    written proof ({!Keeper_turn_history.as_saved}). *)
val history_as_saved :
  t -> Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof -> Keeper_turn_history.t

val last_persisted : t -> Agent_core.Checkpoint.t option
(** The checkpoint returned by the latest successful mid-turn write.
    A stale or failed write leaves the previous value in place. *)

val saved_tool_boundary_is_current : t -> turn:int -> bool
(** True if the latest confirmed save includes tool results and the content
    digest of the head it wrote is still the canonical head's. Only the head
    is read when its bytes match the save. A changed head must pass a
    full read. Read failures refuse replay. *)

(** How the save that ends a turn closes its messages. *)
type closing =
  | Closes_the_turn
  | Leaves_the_last_round_open
      (** The turn rolled over (RFC
          turn-rolls-over-when-one-turn-overflows-the-window, D3). Its messages
          close up to its last assistant message; that message and the tool
          results after it, which the model has not read, stay open for the
          turn that continues the work. *)

val closing_of_stop_reason : Runtime_agent.stop_reason -> closing
(** [Leaves_the_last_round_open] for {!Runtime_agent.Rolled_over}, else
    [Closes_the_turn]. *)

val save_closing :
  t -> closing -> Agent_core.Checkpoint.t ->
  (Keeper_checkpoint_store.save_agent_core_outcome, string) result
(** Write the final replay checkpoint and close the turn's message bundle,
    whole or up to the last assistant message. A checkpoint with no
    assistant message closes whole. *)

val observe_stop_reason : t -> Agent_core.Hooks.hooks -> Agent_core.Hooks.hooks
(** Observe the assistant's stop reason before the supplied hooks run. *)

val sink : t -> Agent_core.Agent.checkpoint_sink
(** Stamp the Keeper session and publish input-wait changes before saving. *)

val with_dispatch :
  t -> (unit -> ('a, Agent_core.Error.t) result) -> ('a, Agent_core.Error.t) result
(** A failed input capture refuses dispatch. On leaving the dispatch scope,
    attempt to persist its latest deferred checkpoint. A successful yield may
    still carry tool results that the separate closing write has yet to record.
    An ordinary save failure is logged. An interruption propagates through
    the dispatch scope. An operator interrupt first closes the history the
    turn saved last with {!Keeper_transcript_unit.close_after_operator_stop},
    as the turn's closing save, while the canonical head still holds that
    save; a native continuation's history, a turn that saved nothing and a
    head that moved past the last confirmed save are left as they are. *)
