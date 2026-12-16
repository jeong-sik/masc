(** How one patch walk's model run ended, as {!Patch_walk_laws.walk_end}
    reads it (RFC a-patch-cable-runs-a-named-keeper-walk §3.4). *)

val answer : Keeper_turn_driver.named_run_result -> string option
(** The run's answer: [Some text] when the run finished its request, the
    provider ended its turn and the visible text is not blank with no
    unreadable tool use; [None] otherwise. *)

val of_error : Agent_core.Error.t -> string Patch_walk_laws.walk_end
(** [Walk_refused] when the runtime or the account check refused the walk:
    native tools that cannot be turned off, a client that keeps its sessions
    in the server's home, or an account refusal that was decided. By then
    {!Keeper_turn_driver.run_named} has tried the lane's other candidates.
    [Walk_crashed] for every other error, among them a request too large for
    the lane, a busy account and an account check that could not decide. *)
