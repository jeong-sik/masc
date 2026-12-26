(** One Keeper that runs in a process of its own, as the server sees it.

    The server starts the process, or takes over the one that a server before
    it started, hands it stimuli and chat operations, runs what the Keeper asks
    of the server, and starts it again when it ends. The process outlives the
    server: a server that stops leaves it running, and the next one connects to
    it when both speak the same wire. *)

type t

val start
  :  sw:Eio.Switch.t
  -> clock:_ Eio.Time.clock
  -> net:_ Eio.Net.t
  -> executable:string
  -> config:Workspace.config
  -> keeper_name:string
  -> t
(** [executable] is the [masc] binary the process runs. The caller holds the
    workspace's lease, so no other server speaks to the process. *)

val projection : t -> Keeper_process_wire.projection option
(** What the process last said. [None] while no process has said anything. *)

val pid : t -> int option
(** The process the server speaks to. *)

val deliver_stimulus : t -> Keeper_event_queue.stimulus -> Keeper_process_wire.stimulus_outcome
(** Returns when the process has the stimulus in the Keeper's durable queue, or
    refused it. A process that ends before it answers is asked again when the
    next one runs, and the queue admits one stimulus once. *)

type operation =
  { accepted : Keeper_process_wire.operation_outcome Eio.Promise.t
  ; ended : Keeper_process_wire.operation_state Eio.Promise.t
        (** Succeeded, failed or cancelled. *)
  }

val submit_operation
  :  t
  -> operation_id:Keeper_chat_operation.Operation_id.t
  -> source:Yojson.Safe.t
  -> input:Yojson.Safe.t
  -> operation

val stop : t -> unit
(** End the process as a graceful server stop ends a Keeper, and return when it
    has ended. It is not started again. *)
