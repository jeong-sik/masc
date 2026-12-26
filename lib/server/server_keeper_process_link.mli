(** The Keeper process's end of its connection to the server.

    The server may go away and come back: calls that have no answer yet are
    asked again on the next connection, under the same id. *)

type t

val create : unit -> t

val serve
  :  t
  -> sw:Eio.Switch.t
  -> listening:_ Eio.Net.listening_socket
  -> hello:(unit -> Keeper_process_wire.to_server)
  -> receive:(Keeper_process_wire.to_keeper -> unit)
  -> 'a
(** Accept connections for as long as [sw] is on. The newest connection is the
    server's; it ends the one before. [hello] is sent first on each, once it
    returns, and [receive] runs on each message in turn. *)

val say : t -> Keeper_process_wire.to_server -> unit
(** Send now. Without a connection nothing is sent: the next [hello] tells the
    server where things stand. *)

val ask : t -> Keeper_process_wire.server_call -> Keeper_process_wire.call_answer
(** Have the server do it, and wait for its answer across reconnects. *)

val answered
  :  t
  -> call_id:Keeper_process_wire.call_id
  -> Keeper_process_wire.call_answer
  -> unit

val read_board : t -> Keeper_process_wire.board_read -> Keeper_process_wire.board_answer
(** Read the server's Board, and wait for the answer across reconnects. *)

val board_read
  :  t
  -> read_id:Keeper_process_wire.call_id
  -> Keeper_process_wire.board_answer
  -> unit
