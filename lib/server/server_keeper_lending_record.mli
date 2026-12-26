(** The loans of one Keeper process, on disk for the next server.

    A loan has a file from before the process hears of it until it is given
    back or the process has ended. What a server that died has lent is what the
    files of the processes still alive say. Nothing is synced to the disk: a
    machine that goes down takes the processes with it. *)

type t

val of_keeper : base_path:string -> keeper_name:string -> t
(** {!Server_keeper_process_paths.prepare} made its directory. *)

val add : t -> Keeper_process_lending_wire.held -> (unit, string) result
val remove : t -> Keeper_process_lending_wire.lease_id -> unit

val all : t -> Keeper_process_lending_wire.held list
(** A file this build cannot read is left out and logged. *)

val clear : t -> unit
