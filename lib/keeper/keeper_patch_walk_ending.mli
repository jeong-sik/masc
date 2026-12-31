(** How one patch walk's model run ended, as {!Patch_walk_laws.walk_end}
    reads it, and a review's as {!Patch_walk_laws.review_end} does. *)

(** Why a run that succeeded left no complete turn. *)
type turn_stop =
  | Window_full  (** The provider said the context window was full. *)
  | Model_stop of Patch_walk_laws.model_stop
      (** The provider stated a stop that the same input meets again. *)
  | Unfinished
      (** Every other ending: a blank answer, a tool use that could not be
          read, or a run that did not finish its request. Nothing says the
          same input ends this way again. *)

type walk_turn =
  | Walk_text of string
      (** The run finished its request, the provider ended its turn and the
          visible text is not blank, with no unreadable tool use. *)
  | Walk_cut of turn_stop

val answer : Keeper_turn_driver.named_run_result -> walk_turn

type review_turn =
  | Turn_ended
      (** The run finished its request and the provider ended its turn with
          no unreadable tool use. The visible text is not read: a reviewer
          answers with its verdict, and may say nothing. *)
  | Turn_cut of turn_stop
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

val of_failure :
  Keeper_turn_driver.patch_walk_failure -> (string, float) Patch_walk_laws.walk_end
(** Reads every candidate the lane called, not only the error it returned. The
    first that holds:

    [Walk_held until] when candidates were left uncalled inside a time their
    provider stated, every such time is finite, and each candidate that was
    called refused the walk or its size. [until] is the soonest of the times,
    in Unix seconds. Before it no candidate can take this input.

    [Walk_too_large] when none was left waiting, every candidate refused the
    walk or its size, and at least one refused the size
    ({!Keeper_context_overflow.size_refusal}). It names the first such refusal.

    [Walk_refused] when none was left waiting and every candidate refused the
    walk. A refusal is:
    - native tools that cannot be turned off;
    - a model or a binding that cannot carry the walk's declared lookups;
    - an account refusal that was decided. The lane stops at it and calls no
      later candidate, and does not report one that was waiting behind it, so
      a walk that ends this way is refused even if such a candidate could have
      run it later.

    [Walk_crashed] for every other failure: one candidate that was busy, rate
    limited or down is enough, whatever the last candidate said. So are an
    account check that could not decide and a wait with no finite end. *)

val review_of_failure :
  Keeper_turn_driver.patch_walk_failure -> float Patch_walk_laws.review_end
(** {!of_failure} for the lane a review ran on, each ending as the review's
    own. Never [Review_verdicts]: a review whose lane failed has
    no verdict that stands, whatever it recorded before. The caller asks
    {!ended_saying_nothing} first, which is a turn that ended. *)
