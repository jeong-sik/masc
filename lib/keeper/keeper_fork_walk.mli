(** A single sessionless model request under the operator Keeper's current
    lane and account. It reads one snapshot, has no tools, and returns
    only the visible answer and the winning provider's reported usage. *)

val run :
  base_path:string -> recheck:(unit -> (unit, Keeper_fork_runner.failure) result) -> Keeper_fork.input ->
  (Keeper_fork.draft, Keeper_fork_runner.failure) result

val sweep :
  base_path:string -> (unit, string) result
(** Clear only abandoned fork workspaces, before starting the supervisor
    under the server's exclusive workspace lease. *)

module For_testing : sig
  val run :
    base_path:string -> config_dir:string option -> recheck:(unit -> (unit, Keeper_fork_runner.failure) result) ->
    Keeper_fork.input -> (Keeper_fork.draft, Keeper_fork_runner.failure) result
end
