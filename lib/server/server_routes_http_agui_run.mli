(** [POST /api/v1/ag-ui/keepers/:keeper]: one AG-UI 1.0 [RunAgentInput] run
    for a Keeper (RFC-agui-1-0-conformance D3).

    The Keeper's conversation is masc's. The run reads the client's last user
    message ({!Ag_ui_run_input.interpret}) and answers with a
    [MESSAGES_SNAPSHOT] built from the transcript rows:
    - a body that is not a [RunAgentInput], or one the input table refuses,
      gets 400 and no event stream;
    - no user message, or one with no text: [RUN_STARTED], the snapshot,
      [RUN_FINISHED], and no operation;
    - a turn submits the operation the message id names. A new operation gets
      [RUN_STARTED], the snapshot, its live frames, then the end its record
      builds. An operation already there gets [RUN_STARTED] and, once it
      settles, the snapshot and the end; while it waits, keepalive comments.
    The run frames name the client's runId and the thread [keeper:<name>].
    No frame carries the model's thinking. *)

val path_prefix : string
(** ["/api/v1/ag-ui/keepers/"]; the Keeper name follows it. *)

val keeper_of_path : string -> string option
(** Extracts and validates the Keeper name following {!path_prefix}, returning
    [None] when [path] does not carry the prefix or fails
    {!Keeper_config.validate_name}. *)

val snapshot_rows : int
(** The newest transcript rows one [MESSAGES_SNAPSHOT] carries, 100. *)

val handle :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  principal:Authz_types.Principal.t ->
  pat_binding:Authz_types.Pat_binding.t ->
  Mcp_server.server_state ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** Answers one request under {!path_prefix}. The response runs in a fiber
    forked on [sw]; its failure is logged and does not fail [sw]. The
    operation a turn submits names [principal], the one the route's gate
    verified, and a person as
    {!Server_keeper_chat_operation_input.dashboard_person} decides with the
    PAT [pat_binding] the request came with. *)

module For_testing : sig
  type item =
    | Live of Ag_ui.event  (** From the operation's live sink. *)
    | Run_end of Server_keeper_chat_operation_runner.run_close  (** From the heartbeat. *)

  type mode =
    | Live_frames  (** The response made the operation: it sends live frames. *)
    | Settled_rows of (unit -> Ag_ui.event list)
        (** The response attached to an operation already there: it sends
            these frames, the snapshot, before the run's end. *)

  val step : run_id:string -> mode -> item -> Server_sse_pump.step
  (** No thinking frame is sent. The run's end names [run_id] and is the
      stream's last frame. *)

  type pending_user =
    { operation_id : Keeper_chat_operation.Operation_id.t
    ; text : string
    }

  val snapshot :
    base_path:string -> keeper_name:string -> pending_user option -> (Ag_ui.event, string) result
  (** The newest {!snapshot_rows} rows as a [MESSAGES_SNAPSHOT], with the
      operation's user message under its operation id while it has no row. *)
end
