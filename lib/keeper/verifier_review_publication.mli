(** Task host publication over the original owner's existing observer journal.
    Execution facts are captured from the actual live review before its domain
    commit. Recovery never invents original clocks or tool observations. *)
val authority : Masc_domain.completion_authority
(** The one typed system completion authority consumed by the lane and its
    observation validators. *)

val host_installation_id : string
val host_package_id : string
(** Destination shared by the writer and the retained-history reader. *)

val read_confirmed : Masc_task_handlers.Task_verification_summary.reader
(** Read a finished, acknowledged decision for this Task and verification
    only. Never dispatch, reconcile, publish, or read a live registry row.
    Only a finished commit checks that the Task is still present in the
    active or archived workspace before exposing a verdict and its details.
    A store or commit issue can be reported before that check. An issue
    establishes neither the presence of the Task nor a verdict, and carries
    no private diagnostics.
    A decision is here until the server start removes the review, which is
    [maintenance.completion_review_retention_days] after it ended
    ({!Verifier_review_owner.remove_over}). Then the answer is [No_commit].
    This takes the verifier scope lock to inventory the request directory
    and, when records exist, the body directory. Only the selected attempt
    chain is read. Task history skips this work on a ledger decision. *)

val superseding_state :
  task_id:string -> verification_id:string -> Yojson.Safe.t -> (string, string) result
(** The state of the Task that a retained commit conflict holds, for the record
    of the verdict that it did not take: closed, back with a worker, free, or
    submitted again. The review has nothing left to do there.
    [Error] when the conflict cannot be read, and when the Task still awaits
    this very verification with another submission: no verdict comes to that
    Task until a person looks at it. *)

val execution_receipt :
  original:Verifier_review_original.t -> result:Task.Anti_rationalization.review_result ->
  before:Masc_domain.task_status -> expected:Verification_run_registry.run -> (Lane_addon_request_receipt.receipt, string) result
(** Build the opaque actual execution observation before the worker publishes
    judgment+Registration intent in the same physical owner transaction. The
    evaluated row is precommit evidence, not a claim of domain completion. *)

val captured_before : Verifier_review_owner.retained -> (Masc_domain.task_status, string) result
(** The immutable actual Awaiting snapshot, never a later terminal Task or a
    reconstructed lifecycle clock. *)

val needs_publication : Verifier_review_owner.retained -> (bool, string) result
(** Finished/Conflicted facts remain pending until their exact terminal payload
    has a validated Completion ACK. A pruned registry row does not reactivate it. *)

val publish_terminal :
  store:Verifier_review_owner.store -> registry:Verification_run_registry.t ->
  retained:Verifier_review_owner.retained ->
  outcome:Verification_run_registry.outcome -> (unit, string) result
(** Retain Completion intent, confirm its full immutable row in the canonical
    registry transaction, then ACK Registration and Completion. *)

val recover_terminal :
  store:Verifier_review_owner.store -> registry:Verification_run_registry.t ->
  retained:Verifier_review_owner.retained ->
  (Verification_run_registry.outcome, string) result
(** Publish only the authenticated historical terminal fact. No Task lookup,
    preparation, model execution or domain effect is performed. *)
