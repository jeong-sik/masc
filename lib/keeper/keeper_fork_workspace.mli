(** The server switch owns a single scheduler per canonical workspace.
    Startup reserves ownership before recovery can see a previous writer. *)
val start :
  sw:Eio.Switch.t -> base_path:string -> Keeper_fork_store.t ->
  Keeper_fork_runner.hooks -> (Keeper_fork_runner.t, string) result

val find : base_path:string -> Keeper_fork_runner.t option
(** Tools and queue readers borrow the installed scheduler. They cannot
    create another SQLite writer or initiate crash recovery. *)
