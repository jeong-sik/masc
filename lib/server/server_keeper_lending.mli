(** What the server lends to the Keeper processes: provider permits, official
    client seats and the call of an account, each counted once for the machine
    beside the server's own use of it. It also keeps what all of them know of
    accounts and candidates the same ({!Runtime_shared_standing}).

    A loan belongs to the process and not to its connection: a request that a
    process has sent goes on when the connection breaks, so its slot stays
    counted until the process says hello without it or has ended. *)

type t

val start : sw:Eio.Switch.t -> base_path:string -> t
(** Loans live on [sw], the server's. It counts first what the server before
    this one has lent to processes that still run ({!Server_keeper_lending_record}),
    so a process that does not answer holds back nobody: it keeps its own slots
    and no others. Runs after the runtime configuration is loaded, which says
    what is limited, and before the server asks for a slot itself or hosts a
    Keeper. *)

(** {2 One process}

    Messages of one process are taken in the order they came. *)

type process

val process : t -> keeper_name:string -> process

val connected : process -> say:(Keeper_process_lending_wire.to_keeper -> unit) -> unit
(** Tell it first what the server knows. [say] must not wait. A process that
    does not take in what it was told is told no more until it has, so what
    waits for it does not grow with what happens meanwhile. *)

val disconnected : process -> unit

val said_hello : process -> Keeper_process_lending_wire.declaration -> unit
(** Put what it waits for in line and free what was lent to it that it does not
    name. A slot it says it holds and that no server recorded is logged and not
    counted. *)

val receive : process -> Keeper_process_lending_wire.to_server -> unit

val ended : process -> unit
(** The process has ended: everything it held is free at once. *)
