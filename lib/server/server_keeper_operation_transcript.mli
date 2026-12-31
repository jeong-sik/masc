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

(** How the run before a later one ended. *)
type earlier_run =
  | Stored_wait
      (** It stored a wait and ended itself, or the end of the process cut it
          before it took a stored wait up. It ran no tool in the second case.
          The request goes on from the wait. *)
  | Open_call of { executions : Ids.Execution_id.t Set_util.StringMap.t }
      (** The end of the process cut it, and the request goes on with the
          native call it left open. It can have saved rows of that call's
          tools. [executions] are those of the results that the journal held
          at the claim, by provider call id
          ({!Keeper_chat_tool_trail.executions_by_provider_call}). *)
  | Cut_off
      (** The end of the process cut it, and the request takes its input
          again. So does a request whose next run stored a restart from the
          input: what that run was told of the cut is gone with it. *)

(** Which run of its operation an attempt is. A run after the first writes its
    tool calls under a key of its own ({!Keeper_chat_runs.later_run_key}), made
    from the number of its first event in the operation's journal. A run
    publishes its start before anything else, so two runs share that number
    only when the journal has lost the events of the first one: they could not
    be appended, or retention removed the journal while the request waited. *)
type run =
  | First_run
  | Later_run of
      { first_seq : int
      ; earlier : earlier_run
      }

val run_of_claim :
  first_seq:int ->
  runs:(unit -> (Keeper_chat_runs.t list, string) result) ->
  trail:(unit -> (Keeper_chat_tool_trail.t, string) result) ->
  pending:Keeper_direct_gate_continuation.pending option ->
  native_call:Keeper_native_call.state ->
  (run, string) result
(** Which run a claimed operation starts, from its journal and from what its
    Owner holds before the run is dispatched. The run changes what the Owner
    holds. A journal can be lost, and then only a stored wait or an open call
    tells a later run from a first one. [runs] reads the runs in the journal.
    It is called for a stored restart from the input, which does not say how
    the runs before it ended. [trail] reads the calls in the journal. It is
    called for an open call, once, so every write of the run names a restored
    call the same way. *)

val takes_its_input_again : run -> bool
(** The run follows one that was {!Cut_off}, and nothing has told its model. *)

val keep_calls_of_cut_runs :
  base_dir:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  run:run ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  unit ->
  (unit, string) result
(** Writes a row for every call that ran before this run and has none. A run
    that ended, or that a stop cancelled, wrote its own rows. One whose process
    died left its calls only in the journal of the operation, and the
    conversation keeps them longer than the journal. Repeating it adds
    nothing. *)

val keep_calls_of_cancelled_request :
  base_dir:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  unit ->
  (unit, string) result
(** {!keep_calls_of_cut_runs} for a request that a person cancelled in the
    queue: no run follows to write the rows. *)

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
(** A run that goes on with an open call restores the calls of the turn that was
    cut, without the executions of their results. [persist] takes those from
    [run] and leaves out a call whose execution already has a row, so a call
    that had its result has one row, whether the cut run, this run or the
    settlement of a failure writes it. A stop saves a call that had no result
    yet without an execution, and the run that goes on writes it a second time
    with its result. A restored call whose provider id the journal holds more
    than once stays without an execution.

    A supplied capture receipt belongs to [Reply] and must match [turn_ref].
    Invalid combinations fail before any transcript rows are written. *)
