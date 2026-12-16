(** How one patch walk's model run ended, as {!Patch_walk_laws.walk_end}
    reads it (RFC a-patch-cable-runs-a-named-keeper-walk §3.4). *)

val answer : Keeper_turn_driver.named_run_result -> string option
(** The run's answer: [Some text] when the run finished its request, the
    provider ended its turn and the visible text is not blank with no
    unreadable tool use; [None] otherwise. *)

val of_failure : Keeper_turn_driver.patch_walk_failure -> string Patch_walk_laws.walk_end
(** [Walk_refused] when every candidate the lane reached refused the walk and
    none was left waiting for a time its provider stated. Running the walk
    again on the same setup then ends the same way. A refusal is:
    - native tools that cannot be turned off;
    - a model or a binding that cannot carry the walk's declared lookups;
    - a client that keeps its sessions in the server's home;
    - an account refusal that was decided. The lane stops at it and tries no
      later candidate.

    [Walk_crashed] for every other failure: one candidate that was busy, rate
    limited, down or still inside a stated wait is enough, whatever the last
    candidate said. So are a request too large for the lane and an account
    check that could not decide. *)
