(** Shared persistence boundary for direct-operation attempts. Pending runtime
    retries cannot consume the original request's terminal assistant slot. *)
type settlement =
  | Runtime_deferred
  | Words_before_waiting of
      { content : string
      ; turn_ref : Ids.Turn_ref.t
      }
      (** What the Keeper said in the run [turn_ref] before the request stopped
          for an approval. The row has the key of that run, so the answer of
          the request still has its own place. *)
  | Reply of string
  | Request_failed of
      { content : string
      ; failure_kind : Keeper_request_failure.Failure_kind.t option
      }

(** Which run of its operation an attempt is. Every run numbers its tool calls
    from zero, so a run that follows one with saved rows writes under a key of
    its own. *)
type run =
  | First_run
  | Reopened of { name : string }
      (** Goes on with a native call that an ended process left open. The rows
          of the run are kept under [name], which no other run has. *)
      (** The native call that was still open when the process of an earlier run
          died. That run saved no row, but a run before it can have rows. *)
  | Resumed of Keeper_semantic_execution.gate_checkpoint
  | Restarted of Keeper_semantic_execution.input_restart
      (** The admitted input again after a stall. The stalled run can have rows
          of calls that only read. *)

val run_of_claim :
  pending:Keeper_direct_gate_continuation.pending option ->
  native_call:Keeper_native_call.state ->
  run
(** Which run a claimed operation starts, from what its Owner holds before the
    run is dispatched. The run changes both answers. A [Reopened] run gets a new
    name each time, so ask once for a run and keep the answer. *)

val tool_delivery_key :
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  run:run ->
  (Keeper_chat_delivery_identity.delivery_key, string) result
(** Same resolver for append ownership and post-append publication. *)

val committed_tool_events :
  base_dir:string -> keeper_name:string ->
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  run:run ->
  Keeper_chat_store.tool_call list ->
  (Keeper_chat_events.keeper_chat_event list, string) result
(** One commit event per call that has an execution identity, under the key
    {!persist} appended those rows with. Call it only after {!persist}
    succeeded for the same arguments. *)

val persist : base_dir:string -> keeper_name:string ->
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  run:run -> settlement:settlement ->
  tool_calls:Keeper_chat_store.tool_call list ->
  ?surface:Surface_ref.t -> ?conversation_id:string ->
  ?blocks:Keeper_chat_store.chat_block list -> ?turn_ref:Ids.Turn_ref.t ->
  ?reply_capture:Keeper_reply_capture.t ->
  ?stream_lifecycle:Keeper_chat_store.stream_lifecycle_event list -> unit -> (unit, string) result
(** A [Reopened] run restores the calls of the turn that was cut, without the
    executions of their results. [persist] takes those from the journal of the
    operation and leaves out a call whose execution already has a row, so a
    call has one row whether the cut run, this run or the settlement of a
    failure writes it. A restored call whose provider id the journal holds more
    than once stays without an execution.

    A supplied capture receipt belongs to [Reply] and must match [turn_ref].
    Invalid combinations fail before any transcript rows are written. *)
