(** Execute with [run_in_background]: the call returns at once and the command
    runs on the server after the calling turn has moved on.

    The command runs in a {!Keeper_msg_async} worker on the server-lifetime
    switch. When it ends, its result is written to the Keeper's tool-result
    outbox ({!Keeper_client_tool_outbox}) and the Keeper is woken with
    [Tool_result_ready], the same path an ended vendor turn uses for results it
    could not receive. Every later request of the Keeper carries the receipt
    until a completed turn acknowledges it.

    What a receipt says about the end of a run:

    - the command exited, timed out or was refused: [outcome] is the
      disposition of the foreground call ([completed], [deferred] or
      [failed]) and [result] is the payload that call would have returned;
    - [not_started]: the server never handed the command over, so it changed
      nothing;
    - [unfinished]: the server stopped, or the handler raised, after the
      command was handed over. The exit status was not recorded, so the command
      may have run to its end, stopped partway or never started.

    The run owes its receipt from the start result on. {!Keeper_msg_async}
    saves the end before the receipt is written, and tries again on the
    maintenance pulse and at the start of the server until it is. A receipt can
    be written twice, after a stop in between, and says the same both times. Its
    file name is the digest of its content, so the second one leaves one file.
    When the Keeper acknowledged the first before the second was written, it
    reads the same receipt again. *)

val defer
  :  ?continuation_channel:Keeper_continuation_channel.t
  -> made_in:Ids.Turn_ref.t option
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> (turn_sandbox_factory:Keeper_sandbox_factory.t option -> Keeper_tool_execution.t)
  -> Keeper_tool_execution.t
(** [defer ~config ~meta ~args run] has the shape of the [?defer] argument of
    {!Keeper_tool_execute_runtime.handle_tool_execute_with_outcome}. It accepts
    the run, returns a [started] result carrying the [request_id], and calls
    [run] on a server worker with a sandbox factory of the worker's own. The
    factory is created with [config] and [meta] as they are at the call and is
    cleaned up when the worker ends.

    The started result carries [status] with a [kind] of [started], [typed]
    and the call time, as a finished Execute payload does.

    Nothing starts, and the result is a failure, when the Keeper's runtime route
    cannot receive tool-result receipts, when the server-lifetime switch is not
    available, when the Keeper has no stable UID, or when the request is
    refused. The request and receipts keep a copy of [args] with credential
    patterns masked. The [run] callback receives [args] unchanged.

    [continuation_channel] is the channel of the turn that made the call. It
    is kept in the request record and written as the [origin] of every receipt
    of the run, including one written after a restart, so the turn the receipt
    wakes knows where the run was asked for. Without it the origin is an
    [unrouted] value that says so.

    [made_in] is the turn that made the call, kept in the request record too.
    The receipt brings back the arguments that turn wrote, so when it comes
    after a history clear the writers of the earlier conversation go on the
    session record with it ({!Keeper_session_record.enter_late}). *)

val settle_open_runs : base_path:string -> unit
(** The maintenance pulse: writes the receipt of every run whose worker is
    gone or could not write it ({!Keeper_msg_async.settle_open_runs}). A Keeper
    that was removed, or a successor with the same name, gets no receipt, and
    the run is closed. This wakes nobody: the pulse notifies the Keepers next. *)

val recover : base_path:string -> Keeper_msg_async.recovery_report
(** The same at the start of the server ({!Keeper_msg_async.recover}), before
    any run of this process. *)

type request =
  { keeper_id : Keeper_id.Uid.t
  ; arguments : Yojson.Safe.t
  ; origin : Keeper_continuation_channel.t
  ; made_in : Ids.Turn_ref.t option
  }

val request : _ Keeper_msg_async.record -> request option
(** The recipient, masked arguments, origin and turn of a background run.
    [None] for other producers or a missing or invalid recipient. A record
    that names no origin, or one that does not decode, gives an [unrouted]
    origin that says which. One that names no turn, or one that does not
    decode, gives [made_in = None]. *)

val belongs_to : Keeper_meta_contract.keeper_meta -> request -> bool

val retain_for_wait
  :  base_path:string
  -> keeper_name:string
  -> request_id:string
  -> run:Keeper_msg_async.ended Keeper_msg_async.record option
  -> (unit, string) result
(** Called by the Owner while it resolves a wait whose run is closed and whose
    receipt another turn has taken. Writes the receipt of [run] once more.
    Without a [run] of this Keeper the receipt is [unfinished], names no
    arguments and has no route. A missing Keeper returns an error without
    writing a file. This function does not wake the Keeper. *)

module For_testing : sig
  val request_context : request -> (string * Yojson.Safe.t) list

  val tell
    :  base_path:string
    -> Keeper_msg_async.ended Keeper_msg_async.record
    -> (unit, string) result

  val answer : Keeper_tool_execution.t -> Keeper_msg_async.answer

  val receipt
    :  request_id:string
    -> arguments:Yojson.Safe.t
    -> Keeper_msg_async.ending
    -> Keeper_client_tool_outbox.receipt

  val started_json : request_id:string -> elapsed_ms:int -> Yojson.Safe.t
end
