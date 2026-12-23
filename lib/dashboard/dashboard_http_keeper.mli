(** The Keeper counts the dashboard Shell reads. *)

val keeper_count : Workspace.config -> int option
(** Total keepers visible in [config.base_path] meta; [None] when the Keeper
    directory did not list. *)

val running_keeper_count : Workspace.config -> int
(** Counts keepers whose meta indicates an active keep-alive runtime. *)
