(** Runs a Keeper's chat operations for its owner: the event journal, the live frames, and the end of a run. *)

(** {1 Operation runs shared with the RunAgentInput route} *)

(** The frames that end an operation's run: the ends of the items its
    journal left open, then {!For_testing.operation_run_end}. *)
type run_close = { item_ends : Ag_ui.event list; run_end : Ag_ui.event }

val operation_run_close :
  base_path:string -> keeper_name:string -> Keeper_chat_operation.t -> run_close option
(** What every path that ends a run sends -- the settle and queue-cancel
    hooks to live and observer streams, the heartbeat, the end after a
    replay -- so they agree (RFC-agui-1-0-conformance D2 「끊긴 item」). A
    turn whose process stopped wrote no end; a restart requeues it when its
    native call was active, and a cancel can settle it in the queue with
    its items open. Their ends come first, stamped with the completion
    time, with no position. A journal that cannot be read closes nothing,
    after a warning. [None] while the operation is queued or running. *)

val operation_runner :
  state:Mcp_server.server_state ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  turn_reactions:Server_slack_turn_reactions.t ->
  Keeper_operation_runner.operation_runner
(** Production runner installed into every Keeper Owner. It leaves the FIFO
    head Queued until the Keeper registry entry exists and is healthy, then
    claims exactly once, streams events by runtime base, Keeper and operation id,
    and joins terminal
    connector delivery before returning. *)

val operation_execution_of_outcome :
  operation_state:(unit -> (Keeper_chat_operation.state, string) result) ->
  pending_continuation:(unit -> ('a option, string) result) ->
  outcome:Server_keeper_chat_turn.queued_turn_outcome ->
  delivery:(unit, string) result ->
  Masc.Keeper_operation_runner.operation_execution
(** What the Owner records for a turn that returned. The state of the operation
    decides first: one that is queued again is deferred, whatever the turn or
    its delivery said. *)

type operation_wire_projection_mode =
  | Adapter_projects
  | Recorder_projects
  | No_observer_projection

val operation_wire_projection_mode_of_channel : Keeper_continuation_channel.t -> operation_wire_projection_mode

val create_operation_event_bus : sw:Eio.Switch.t -> base_path:string -> keeper_name:string -> continuation_channel:Keeper_continuation_channel.t -> first_seq:int -> ?now:(unit -> float) -> journals:(Keeper_chat_operation.Operation_id.t * Masc.Keeper_chat_event_log.journal) list -> unit -> Masc.Keeper_chat_events.t

val journal_replay_frames : base_path:string -> keeper_name:string -> operation_id:string -> resume:Server_keeper_chat_replay.resume -> (Chat_frame_position.t * Ag_ui.event) list

val operation_run_end : keeper_name:string -> Keeper_chat_operation.t -> Ag_ui.event option

val on_operation_execution_settled : base_path:string -> keeper_name:string -> claimed_operation_id:'a option -> operations:Keeper_chat_operation.t list -> execution:Masc.Keeper_operation_runner.operation_execution -> unit

val on_queued_operation_cancelled : base_path:string -> keeper_name:string -> operations:Keeper_chat_operation.t list -> unit
