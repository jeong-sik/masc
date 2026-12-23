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
    - the run did not finish ([unfinished]): the server stopped, an operator
      cancelled it, or the handler raised. The exit status was not recorded, so
      the command may have run to its end, stopped partway or never started.

    A receipt is written when the run ends, when {!Keeper_msg_async} cuts the
    worker off, and at startup for a run that never recorded an end. An
    [unfinished] receipt is not written when the Keeper's outbox already holds a
    receipt with the same [request_id]: a crash after the end was written and
    before the request was settled leaves the request open, and the next start
    finds that receipt. If the Keeper had acknowledged it before the crash, the
    outbox no longer shows it and the next start writes [unfinished]. The file
    name of a receipt is the digest of its content, so writing the same receipt
    twice leaves one file. *)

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
    refused. If acceptance is uncertain ([Reconciliation_required]) the
    command may start, and the result says so. The request and receipts
    keep a copy of [args] with credential patterns masked. The [run]
    callback receives [args] unchanged.

    [continuation_channel] is the channel of the turn that made the call. It
    is kept in the request record and written as the [origin] of every receipt
    of the run, including one written after a restart, so the turn the receipt
    wakes knows where the run was asked for. Without it the origin is an
    [unrouted] value that says so.

    [made_in] is the turn that made the call, kept in the request record too.
    The receipt brings back the arguments that turn wrote, so when it comes
    after a history clear the writers of the earlier conversation go on the
    session record with it ({!Keeper_session_record.enter_late}). *)

val deliver_unfinished_runs : base_path:string -> unit
(** Startup, before {!Keeper_msg_async.recover_lost_disk_records}. Every
    non-terminal request of this producer left by an earlier server process
    gets an [unfinished] receipt if the Keeper's saved UID still matches.
    A removed Keeper or a successor with the same name receives no receipt
    and no wake. A request with no valid UID cannot be routed. Recovery then
    settles the record as lost, so a request is visited once; a second visit
    after a crash between the two writes the same receipt bytes. A failed write
    is logged and recovery settles the record anyway, so that run gets no
    receipt. *)

type request =
  { keeper_id : Keeper_id.Uid.t
  ; arguments : Yojson.Safe.t
  ; origin : Keeper_continuation_channel.t
  ; made_in : Ids.Turn_ref.t option
  }

val request : Keeper_msg_async.entry -> request option
(** The recipient, masked arguments, origin and turn of a background run.
    [None] for other producers or a missing or invalid recipient. A record
    that names no origin, or one that does not decode, gives an [unrouted]
    origin that says which. One that names no turn, or one that does not
    decode, gives [made_in = None]. *)

val belongs_to : Keeper_meta_contract.keeper_meta -> request -> bool

val retain_source_lost_receipt
  :  base_path:string
  -> keeper_name:string
  -> request_id:string
  -> request:request option
  -> (unit, string) result
(** Called by the Owner while resolving a pending wait. Writes one
    [unfinished] receipt if none is held. Arguments and origin are included
    only for a run of this Keeper. Otherwise the receipt says [Unknown] and
    has no route. A missing Keeper returns an error without writing a file.
    This function does not wake the Keeper. *)

module For_testing : sig
  val request_context : request -> (string * Yojson.Safe.t) list
  val recover : base_path:string -> Keeper_msg_async.entry -> unit

  val deliver
    :  base_path:string
    -> keeper_name:string
    -> request_id:string
    -> request:request
    -> Keeper_tool_execution.t
    -> (unit, string) result

  val receipt_of_unfinished
    :  request_id:string
    -> arguments:Yojson.Safe.t
    -> cause:string
    -> Keeper_client_tool_outbox.receipt

  val receipt_of_execution
    :  request_id:string
    -> arguments:Yojson.Safe.t
    -> Keeper_tool_execution.t
    -> Keeper_client_tool_outbox.receipt

  val started_json : request_id:string -> elapsed_ms:int -> Yojson.Safe.t

  val restart_cause : string

  val holds_receipt
    :  base_path:string
    -> keeper_name:string
    -> request_id:string
    -> (bool, string) result
end
