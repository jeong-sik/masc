(** The Keeper process's end of its connection to the server.

    The server may go away and come back: calls that have no answer yet are
    asked again on the next connection, under the same name. *)

type t

val create : unit -> t

val serve
  :  t
  -> sw:Eio.Switch.t
  -> listening:_ Eio.Net.listening_socket
  -> hello:(unit -> Keeper_process_wire.to_server)
  -> receive:(Keeper_process_wire.to_keeper -> unit)
  -> no_common_wire:(string -> unit)
  -> connection_ended:(unit -> unit)
  -> 'a
(** Accept connections for as long as [sw] is on. The newest connection is the
    server's; it ends the one before. [hello] runs on each, and [receive] on
    each message in turn. [no_common_wire] hears why the two ends do not
    understand each other: a server of another build, or a message that does
    not decode. *)

val say : t -> Keeper_process_wire.to_server -> unit
(** Without a connection nothing is sent: the next [hello] tells the server
    where things stand, and the server repeats what it still waits for. *)

val say_after_hello : t -> Keeper_process_wire.to_server -> unit
(** As {!say}, for what the hello covers: nothing is sent before it went out. *)

val ask
  :  t
  -> invocation:Agent_core.Tool_contract.Invocation.t option
  -> Keeper_process_wire.server_call
  -> Keeper_process_wire.call_answer
(** Have the server do it, and wait for its answer across reconnects. A call that
    is the whole of a journaled [invocation] has the name the journal gives it,
    so the Keeper's next process asks for the same call. The server's record of
    it goes with {!journal_holds_answer}. Any other call is this process's own,
    and its record goes when this returns. *)

val journal_holds_answer : t -> Agent_core.Tool_contract.Invocation.t -> unit
(** The invocation has its result in the journal, so its call is not asked
    again. *)

val cut_calls : t -> Keeper_process_wire.call_id list
(** The journaled calls that nobody waits for any more and whose result the
    journal was not said to hold: their turn was interrupted. *)

val call_settled : t -> Keeper_process_wire.call_id -> unit
(** Nobody asks for this call again. *)

val answered
  :  t
  -> call_id:Keeper_process_wire.call_id
  -> Keeper_process_wire.call_answer
  -> unit

val read_board : t -> Keeper_process_wire.board_read -> Keeper_process_wire.board_answer
(** Read the server's Board, and wait for the answer across reconnects. *)

val board_read
  :  t
  -> read_id:Keeper_process_wire.read_id
  -> Keeper_process_wire.board_answer
  -> unit
