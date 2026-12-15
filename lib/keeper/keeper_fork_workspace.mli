(** The server switch owns a single scheduler per canonical workspace.
    Startup reserves ownership before recovery can see a previous writer. *)
val start :
  sw:Eio.Switch.t -> base_path:string -> Keeper_fork_store.t ->
  Keeper_fork_runner.hooks -> (Keeper_fork_runner.t, string) result

val panel_claimed : base_path:string -> keeper:string -> event:string -> (bool, string) result
(** Blocking event ownership read. Safe before server installation and
    after shutdown, including when the route is currently disabled. *)

val find : base_path:string -> Keeper_fork_runner.t option
(** Tools and queue readers borrow the installed scheduler. They cannot
    create another SQLite writer or initiate crash recovery. *)
