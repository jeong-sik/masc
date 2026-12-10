(** The status of one retained standalone lane run, across the three
    registries that retain runs: exact output, Task verification and Goal
    verification.

    A run of each kind ends in a different set of outcomes. The tokens below
    are the union of those sets, spelled the way each registry's
    [status_label] spells them, so a status read from here and the label a
    registry writes name the same thing. [Raised] and [Review_cancelled] end
    both kinds of verification and are one token each. *)

type t =
  | Running
  | Succeeded
  | Cancelled
  | Failed
  | Completion_persistence_failed
  | Completion_durability_unknown
  | Approved
  | Rejected
  | Infrastructure_unavailable
  | Not_reviewed
  | Commit_failed
  | Execution_pending
  | Execution_repair_required
  | Raised
  | Review_cancelled
  | Superseded_by
  | Reviewed
  | Committed
  | Superseded
  | Deferred
[@@deriving enumerate]

val label : t -> string
(** The token a registry's [status_label] writes for the same status. *)

type failure =
  { code : string
  ; detail : string
  }

val of_exact : Exact_lane_run_registry.run_status -> t * failure option
(** A [Failed] exact output run names its failure. No other status does. *)

val of_task : Verification_run_registry.run_status -> t

val of_goal : Goal_verification_run_registry.run_status -> t
