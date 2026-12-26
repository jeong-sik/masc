(** The approval queue, asked from a Keeper's process.

    The server holds the queue: it shows a request to people, runs its judge and
    wakes the Keeper with the decision, whether or not the Keeper's process or
    the server that took the request still runs. *)

val ask : Server_keeper_process_link.t -> Keeper_approval_queue_asking.ask
(** In the Keeper's process. *)

val read :
  base_path:string -> keeper_name:string -> Yojson.Safe.t -> Keeper_process_wire.read_answer

val spend :
  base_path:string -> keeper_name:string -> Yojson.Safe.t -> Keeper_process_wire.call_answer
(** In the server. *)
