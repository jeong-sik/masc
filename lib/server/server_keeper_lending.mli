(** What the server lends to the Keeper processes: provider permits, official
    client seats and the call of an account, each counted once for the machine
    beside the server's own use of it. It also passes on what each process
    notes of accounts and candidates ({!Runtime_shared_standing}).

    A loan belongs to the process and not to its connection: a request that a
    process has sent goes on when the connection breaks, so its slot stays
    counted until the process says hello without it or has ended. *)

type reserved

val reserve : living:string list -> reserved
(** Runs before the first scheduler of the server is made. [living] names the
    Keepers whose process runs already, started by a server before this one.
    What they hold is known only when they say so, so nothing is granted to
    anybody, the server's own jobs included, until each of them has said hello
    or has ended. The caller hosts or ends every one of them. *)

val living : base_path:string -> string list
(** The Keepers whose process holds its lease now. *)

type t

val start : sw:Eio.Switch.t -> reserved -> t
(** Loans live on [sw], the server's. *)

(** {2 One process}

    Messages of one process are taken in the order they came. *)

type process

val process : t -> keeper_name:string -> process

val connected : process -> say:(Keeper_process_lending_wire.to_keeper -> unit) -> unit
(** Tell it every note first. [say] must not wait. *)

val disconnected : process -> unit

val said_hello : process -> Keeper_process_lending_wire.declaration -> unit
(** Count what it holds, put what it waits for in line, and free whatever else
    was lent to it. *)

val receive : process -> Keeper_process_lending_wire.to_server -> unit

val ended : process -> unit
(** The process has ended: everything it held is free at once. *)
