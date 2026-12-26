(** The process of one Keeper.

    It runs one Owner, one heartbeat loop and the Keeper's chat operations, and
    writes that Keeper's files under the Keeper's lease. The masc server starts
    it and speaks to it over a Unix socket ({!Keeper_process_wire}). What the
    server holds for every Keeper, such as the Board, it asks the server for. *)

val run : env:Eio_unix.Stdenv.base -> base_path:string -> keeper_name:string -> int
(** The process's standard input is the socket to accept the server on. Run until the server says {!Keeper_process_wire.Stop} or SIGTERM arrives,
    and return the exit code. A process that ends any other way leaves its files
    as a crash does, and the next one resumes from them. *)
