(** Join a single six-order evidence run after the blind review is over.
    Missing arms, reviews and usage remain in the denominator. Contradictory
    receipts and foreign identities are errors. No answer text is required. *)

val evaluate :
  case:Keeper_fork_evidence_trial.t ->
  observations:Yojson.Safe.t list ->
  reviews:Yojson.Safe.t list ->
  usage:Yojson.Safe.t list ->
  (Yojson.Safe.t, string) result
(** Each review names the digest of the blind candidate's JSON line, the
    reviewer, the decision receipt and its wall-clock time. Each usage row
    covers one started worker or review, including all provider attempts.
    Rates require all orders, complete independent decisions and complete
    disjoint token counts. A configuration with no approvals has no rate.
    The report separates each run from the wait for blind release and the
    time from release to a verdict. The original decision clock includes
    both intervals. The clock excluding release wait is a diagnostic, not
    a measurement of a live Keeper. The signed wall minus monotonic duration
    exposes clock changes on each run. Observations must respect the trial
    order and identify the last recorded parent queue admission. *)
