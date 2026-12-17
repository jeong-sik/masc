(** How one patch walk's model run ended, as {!Patch_walk_laws.walk_end}
    reads it, and a review's as {!Patch_walk_laws.review_end} does (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.4, §3.7). *)

val answer : Keeper_turn_driver.named_run_result -> string option
(** The run's answer: [Some text] when the run finished its request, the
    provider ended its turn and the visible text is not blank with no
    unreadable tool use; [None] otherwise. *)

type review_turn =
  | Turn_ended
      (** The run finished its request and the provider ended its turn with
          no unreadable tool use. The visible text is not read: a reviewer
          answers with its verdict, and may say nothing. *)
  | Turn_cut
      (** Every other ending. The reviewer was stopped before it was done,
          so the verdicts it had recorded by then do not stand. *)

val review_turn : Keeper_turn_driver.named_run_result -> review_turn

val ended_saying_nothing : Keeper_turn_driver.patch_walk_failure -> bool
(** The lane ended on a model turn the provider closed with [EndTurn] and no
    content at all. An Agent Core run reports that turn as a failure, since
    a turn that answers nothing is usually a fault. A reviewer that had
    recorded its verdict closes its turn this way when it has nothing to
    add, so the caller that holds the verdict reads this as {!Turn_ended}.
    The lane calls no candidate after the one a tool ran on, so the empty
    turn is the same candidate's. *)

val of_failure : Keeper_turn_driver.patch_walk_failure -> string Patch_walk_laws.walk_end
(** [Walk_refused] when every candidate the lane called refused the walk and
    the lane reports none left waiting for a time its provider stated. A
    refusal is:
    - native tools that cannot be turned off;
    - a model or a binding that cannot carry the walk's declared lookups;
    - a client that keeps its sessions in the server's home;
    - an account refusal that was decided. The lane stops at it and calls no
      later candidate, and does not report one that was waiting behind it, so
      a walk that ends this way is refused even if such a candidate could have
      run it later.

    [Walk_crashed] for every other failure: one candidate that was busy, rate
    limited, down or still inside a stated wait is enough, whatever the last
    candidate said. So are a request too large for the lane and an account
    check that could not decide. *)

val review_of_failure : Keeper_turn_driver.patch_walk_failure -> Patch_walk_laws.review_end
(** {!of_failure} for the lane a review ran on: [Review_refused] where a walk
    would be [Walk_refused], [Review_crashed] where it would be
    [Walk_crashed]. Never [Review_verdicts]: a review whose lane failed has
    no verdict that stands, whatever it recorded before. The caller asks
    {!ended_saying_nothing} first, which is a turn that ended. *)
