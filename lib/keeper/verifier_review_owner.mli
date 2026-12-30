(** Durable owner of one verifier review original.

    The immutable original of one verifier review attempt
    ({!Verifier_review_original.t}) is a decision's input, not a record; this
    module stores exactly one original per attempt and reads it back as the
    same value. Wakes restore that attempt until it is refused. A refusal is
    what authorizes a linked successor: the attempt ended without a verdict, an
    operator reconciled it, or its lookup authority or answer format moved
    before dispatch. The successor asks the same question with the lookup
    authority current when it is prepared; it never overwrites a previous
    attempt's record.

    Storage goes through {!Lane_addon_tool_request_owner}, which persists the
    complete canonical request before any dispatch and reads it back through
    the verified durable store. The owner record's [request_id] is the
    attempt key ["<verification_id>:attempt-<n>"], so one verification can
    hold many attempts and one attempt holds exactly one original.

    The owner record requires a [~summary]; a review original's summary is a
    short, canonical digest of the fixed subject and lookup grants, never a
    mutable pointer to current state. This module builds that summary from
    the original it is given, so the stored record names the same original the
    caller prepared. *)

type store = Lane_addon_store.t

val scope : string
(** The one owner scope every verifier review original is retained in. *)

type retain_error =
  | Original_invalid of string
      (** The original could not be serialised for storage. *)
  | Identity_mismatch of string
      (** The key does not name the original's own verification_id and attempt. *)
  | Retain_store_unavailable of string
  | Already_retained of string
      (** A different original already sits at this attempt key. *)

(* [load_error] deliberately names its store failure differently from
   [retain_error]'s [Retain_store_unavailable]: the two error types are not a
   recursion group, and sharing a constructor name would make the type-checker
   merge them, hiding [Already_retained] from [retain]'s mapping. *)
type load_error =
  | Load_store_unavailable of string
  | Not_found
  | Corrupt_original of string
      (** The stored bytes exist but do not decode to a review original, or
          the key names an attempt no original can have (a negative attempt).
          Reading again changes neither. *)

val attempt_request_id : verification_id:string -> attempt:int -> (string, string) result
(** The owner-record key for one attempt: ["<verification_id>:attempt-<n>"].
    Attempts are non-negative integers; a negative attempt is an error. *)

val retain
  :  store:store
  -> verification_id:string
  -> attempt:int
  -> installation_id:string
  -> package_id:string
  -> Verifier_review_original.t
  -> (unit, retain_error) result
(** Store exactly one original under its attempt key. This is idempotent for
    the same original: storing the same original at the same key is a no-op.
    Storing a different original at an already-used key is
    {!Already_retained}, never an overwrite, so a retry under a fresh attempt
    cannot clobber a prior attempt's evidence. The owner record's summary is
    derived from the original's digest and is required, never defaulted. *)

val load
  :  store:store
  -> verification_id:string
  -> attempt:int
  -> (Verifier_review_original.t, load_error) result
(** Read the original stored at this attempt key back as the same value.
    [Not_found] means no original was retained here; a malformed, changed or
    unreadable record, or one whose body does not round-trip to the original,
    is an error, never a silent default. The caller owns workspace authority. *)

val load_for_destination :
  store:store -> verification_id:string -> attempt:int ->
  installation_id:string -> package_id:string ->
  (Verifier_review_original.t, load_error) result
(** Strict load plus the original installation, package, tool and summary
    binding. A different destination is refused before reviewer dispatch. *)

val check_retained : Lane_addon_tool_request_owner.retained -> (unit, string) result
(** What a deploy preflight checks of one stored record without a
    destination: its body decodes as an original, it is stored under that
    original's attempt key, and it keeps the tool, request digest and summary
    {!load_for_destination} requires. *)

type next_attempt_error =
  | Load of load_error
  | Lookup_unavailable of string
      (** The current lookup authority, or the prompt rendered from it, could
          not be prepared for a new attempt. Nothing is allocated. *)
  | Question_changed
      (** The current authority asks another question than the parent did. *)

val next_attempt :
  store:store -> verification_id:string -> installation_id:string -> package_id:string ->
  lookup:(unit -> (Verifier_review_original.lookup, string) result) ->
  (int, next_attempt_error) result
(** Select the exact retained frontier of this verification from its own
    attempts, read strictly by name. A record of the chain that cannot be read
    is an error and never authorizes a fresh attempt. The records of other
    verifications are not read.
    New identities require a refused frontier: an {!execution_refusal}, or a
    before-dispatch refusal whose closed evidence says the lookup authority or
    answer format moved, and a durably linked successor that asks the parent's
    question with the lookup authority current at allocation. [lookup] is
    forced only to allocate a new identity;
    restoring an intended successor uses its pinned body and never prepares
    authority. A wake over a frontier that is not refused allocates nothing.
    The host holds its workspace process lease and serializes this verification
    through allocation, retain and dispatch. A verification with no attempt
    starts at zero.
    An execution refusal whose evidence cannot be read is an error. One that
    names no runtime to review again opens the next attempt too: the runtimes
    it names say when the lane asks again by itself, not whether a wake may. *)

type retained
val original : retained -> Verifier_review_original.t
val progress : retained -> Lane_addon_request_progress.t
val load_retained : store:store -> verification_id:string -> attempt:int ->
  installation_id:string -> package_id:string -> (retained, load_error) result
val advance : store:store -> retained -> Lane_addon_request_progress.event ->
  (retained, load_error) result
val advance_events : store:store -> retained -> Lane_addon_request_progress.event list ->
  (retained, load_error) result
(** Fold existing events and publish their complete next history once. In
    particular judgment and its actual observer facts become visible together. *)
(** Publication must be confirmed from the exact durable owner record before
    permitting an effect. An unknown save never authorizes redispatch. *)
module For_testing : sig
  val advance_events :
    publish:(store:Lane_addon_store.t -> expected:Lane_addon_tool_request_owner.retained ->
      events:Lane_addon_request_progress.event list ->
      (Lane_addon_tool_request_owner.publication, Lane_addon_tool_request_owner.update_error) result) ->
    store:store -> retained -> Lane_addon_request_progress.event list -> (retained, load_error) result
end

val frontier_retained :
  store:store -> verification_id:string -> installation_id:string -> package_id:string ->
  (retained option, load_error) result
(** Read-only lookup of the frontier attempt for [verification_id] after
    strictly validating its attempt chain. Returns [Ok None] when no attempt
    exists yet; never prepares lookup authority or allocates a successor. *)
val history_frontier :
  store:store -> verification_id:string -> installation_id:string -> package_id:string ->
  (retained option, load_error) result
(** Inspect the same chain for Task history. Invalid stored records and
    missing or inconsistent referenced bodies produce [Corrupt_original].
    An unavailable store produces [Load_store_unavailable]. Neither is
    absence, and neither authorizes recovery. *)

val result_to_json : Task.Anti_rationalization.review_result -> Yojson.Safe.t
val result_of_json : Yojson.Safe.t -> (Task.Anti_rationalization.review_result, string) result

type operator_reconciliation =
  { operator_actor : string
  ; reason : string
  ; repair_detail : string
  ; reconciled_at : float
  }
(** Explicit operator resolution recorded on a stuck [Dispatch_pending]
    attempt whose execution required reconciliation. Preserves all prior
    dispatch/execution evidence while closing the stuck attempt and authorizing
    a linked successor attempt under the current lookup authority. *)

val operator_reconciliation_schema : string
val operator_reconciliation_to_json :
  operator_reconciliation ->
  result:Task.Anti_rationalization.review_result ->
  (Yojson.Safe.t, string) result
(** Validate and encode an explicit operator reconciliation record. Refuses
    blank fields, non-finite timestamps, or results carrying a verdict /
    non-[Evaluator_unavailable] gate so every encoded value decodes cleanly via
    {!operator_reconciliation_of_json}. *)
val operator_reconciliation_of_json :
  Yojson.Safe.t ->
  (operator_reconciliation * Task.Anti_rationalization.review_result, string) result

type execution_refusal =
  | Reviewer_refusal of Task.Anti_rationalization.review_result
  | Operator_reconciled of operator_reconciliation * Task.Anti_rationalization.review_result
  | No_reviewer_reached
      (** The run that dispatched the attempt ended before it recorded a
          reviewer execution, so no reviewer was asked. There is no result to
          keep. *)

val no_reviewer_reached : Yojson.Safe.t
(** The evidence that decodes as [No_reviewer_reached]. *)

val execution_refusal_of_json : Yojson.Safe.t -> (execution_refusal, string) result

val retained_commits : store:store -> verification_id:string ->
  installation_id:string -> package_id:string ->
  (retained list, load_error) result
(** The attempts of [verification_id] that reached a judgment, acknowledged
    terminal facts included, so a queued stale Task snapshot cannot start
    another registry lifecycle. *)

type recovery = {
  pending : retained list;
      (** Judgments and commits in flight, and the terminal facts whose
          publication the host has not acknowledged. *)
  unreadable : (string * load_error) list;
      (** What was there and could not be read, or whose terminal fact the host
          could not authenticate, by name and with why. It holds back nothing
          else. *)
}
(** What reviews left to recover. The host's pure predicate [terminal_pending]
    authenticates a terminal receipt before it is left out. A review with
    nothing to recover is in neither part. Reading this does not allocate a
    successor or authorize another provider. *)

val pending_commits :
  terminal_pending:(retained -> (bool, string) result) ->
  store:store -> verification_ids:string list -> installation_id:string -> package_id:string ->
  recovery
(** What these verifications left, sorted by verification id and by attempt.
    When one attempt of a verification cannot be read, none of its attempts is
    kept. *)

val all_pending_commits :
  terminal_pending:(retained -> (bool, string) result) ->
  store:store -> installation_id:string -> package_id:string ->
  (recovery * int, load_error) result
(** What every retained review left, in the order of [pending_commits], and
    how many records are malformed. The records are listed without their
    request bodies, and only an unsettled one is read whole. *)

type removal =
  { removed_digests : string list
        (** The digests of the originals removed with their records. The digest
            also names the review's folder ({!Verifier_review_execution}). *)
  ; left : string list
        (** Each old record that does not say which attempt it is, each review
            with an attempt that could not be read, and each file that could
            not be removed, with why. *)
  }

val remove_over : store:store -> written_before:float -> (removal, load_error) result
(** Remove the reviews that are over and whose records were last written before
    this time: every attempt, its record and its original. A review is over
    when the Task was seen to hold its verdict and the run registry was told.
    One that waits, was refused, or found the Task elsewhere stays whatever its
    age, and so does one with an attempt written since. The records written
    since are not listed, and no body is read. A call also finishes a removal
    that an earlier one began. *)

val judgment_to_json : original:Verifier_review_original.t -> notes:string ->
  Task.Anti_rationalization.review_result -> (Yojson.Safe.t, string) result
val judgment_of_json : original:Verifier_review_original.t -> Yojson.Safe.t ->
  (Task.Anti_rationalization.review_result * string, string) result
(** One durable host judgment binds the original digest, exact structured
    result and fully rendered domain notes in the same publication. *)

val validate_admission : Yojson.Safe.t -> (unit, string) result
(** Verify the retained no-dispatch observations and non-verdict result before
    re-admitting the same original. A known execution or unknown result cannot
    be reinterpreted as pre-admission. *)

val retry_result : Yojson.Safe.t -> (unit, string) result
(** Verify a definite terminal non-verdict and its typed retryable runtime
    observations. This shared reviewer disposition alone performs no retry;
    the subject owner must retain and confirm its exact successor first. *)

val terminal_result : Yojson.Safe.t -> (unit, string) result
(** Validate a definite settled non-verdict independently of automatic retry
    candidacy. Explicit subject requests may use this fact, never an unknown
    dispatch, to authorize their own durable linked retry. *)
