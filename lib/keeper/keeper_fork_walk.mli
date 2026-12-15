(** A single sessionless model request under the operator Keeper's current
    lane and account. It reads one snapshot, has no tools, and returns
    only the visible answer and the winning provider's reported usage. *)

val run :
  base_path:string -> config_dir:string option -> Keeper_fork.input ->
  (Keeper_fork.draft, string) result

val sweep :
  base_path:string -> config_dir:string option -> (unit, string) result
(** Clear only abandoned fork workspaces, before starting the supervisor
    under the server's exclusive workspace lease. *)
