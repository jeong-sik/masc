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
    disjoint token counts. A configuration with no approvals has no rate. *)
