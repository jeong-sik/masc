(** The end of a Keeper process that borrows from the server.

    Every provider permit, official client seat and call of an account is
    counted by the server ({!Server_keeper_lending}), and every note about an
    account or a candidate goes to it. A request the server has not answered,
    and everything this process holds, is part of the next {!declaration}, so a
    server that goes away fails nobody and loses nothing. *)

exception Not_counted of string
(** The server could not lend the slot a request asked for. The request raises
    this. *)

type t

val install : sw:Eio.Switch.t -> say:(Keeper_process_lending_wire.to_server -> unit) -> t
(** From now on this process counts no slot itself. Runs before anything makes
    a scheduler. [say] never waits, and drops the message while no server has
    this process's {!declaration}, which covers it. *)

val receive : t -> Keeper_process_lending_wire.to_keeper -> unit
(** Take a message of the server. *)

val configured : t -> unit
(** The runtime configuration is loaded: take the standings that came before. *)

val declaration : t -> Keeper_process_lending_wire.declaration
