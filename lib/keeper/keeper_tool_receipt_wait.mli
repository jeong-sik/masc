(** [keeper_receipt_wait]: the turn ends on the receipt of a background
    Execute run, or of a Keeper wake whose delivery is [receipt]. Several calls
    in one turn wait for all of what they name.

    The call names exactly one of [request_id] (the id Execute returned) and
    [schedule_id] (the id of the wake's schedule). It checks that the
    request is a background Execute run of this Keeper, or the schedule a wake
    of this Keeper that delivers a receipt, and that the receipt has not been
    delivered and acknowledged already, and answers with a completed result that carries
    {!Keeper_tool_execution.Receipt_wait_requested}. Nothing is recorded yet.
    The wait is recorded under the id the receipt will carry: the request id of
    a run, and for a schedule its {!Schedule_supported_kinds.receipt_key}, which
    the answer gives as [request_id] next to the [schedule_id] the model named.
    The wait joins the conversation's execution record in the same transaction
    that retains the turn's checkpoint
    ({!Keeper_chat_checkpoint_wait.defer_direct_checkpoint}).

    A request that an execution other than [execution_scope] already waits for
    is refused with a message the model reads, and nothing is recorded. That
    check reads the journal without the Owner, so the transaction above still
    refuses a wait that began after it. Every run is offered the tool; one with
    no [execution_scope] serves no conversation, and its call is refused
    before anything is read or its arguments are checked. *)

val handle
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> execution_scope:Keeper_execution_scope_id.t option
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

val accepted_waits
  :  Agent_core.Agent.Execution_projection.settled_tool_invocation list
  -> (string list, string) result
(** The ids to record for the accepted waits among these settled calls, in the
    order the calls settled. They are read from the answers {!handle} gave.

    An accepted wait is only in the memory of its process until the turn ends.
    A run that goes on after that process died returns the recorded answer
    without calling {!handle} again, so the host takes the wait from here. An
    answer that cannot be read is an error, because the model was told that a
    later run starts with that receipt. *)
