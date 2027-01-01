(** A read of one retained submission, independent of ledger append order. *)

val related : verification_id:string -> Yojson.Safe.t -> bool
(** Select the named verification and rows that explicitly name it as their
    predecessor. The caller has already selected the Task. *)

type t

type review_issue =
  | Store_unavailable
  | Record_invalid
  | Task_read_failed
  | Commit_intended
  | Commit_unknown
  | Commit_conflict
  | Publication_unconfirmed
(** What prevented the retained verifier from establishing a decision.
    These facts do not predict recovery or authorize a retry. *)

type retained =
  | No_commit
  | Unverifiable of review_issue
  | Approved_by of string
  | Rejected_by of { authority_actor : string; reason : string }

type reader =
  Workspace_core.config -> task_id:string -> verification_id:string -> retained
(** Only an acknowledged system verifier commit can supply a missing decision.
    The host validates the workspace, exact subject, attempt chain and receipts.
    No attempt or a different subject yields [No_commit]. *)

val of_rows : task_id:string -> verification_id:string -> Yojson.Safe.t list -> t
(** Inspect the selected rows together. A successor can arrive before the
    original. A replacement establishes supersession, while a correction link
    alone cannot establish the missing verdict. Contradictory records never
    establish a decision. *)

val supplement : reader -> Workspace_core.config -> t -> t option
(** Consult the host only for a missing decision. [None] preserves the
    ledger answer, including a replacement or a conflicting history.
    An unverifiable review preserves any unambiguous submission and links
    read from the ledger. It cannot supply a verdict or a decision time. *)

val current_review :
  Workspace_core.config -> reader:string -> unreadable_rows:int ->
  include_reason:bool -> t -> Yojson.Safe.t
(** Join the exact history to a single primary backlog observation. Only an
    active matching submission or rejection reports caller identity relative
    to the producer. When the submission or decision has expired, only
    the current producer can confirm an exact return. Any retained
    rejection must agree on the authority. Only a missing decision needs
    the live reason on a detail read. This never adds a verdict, time,
    owner or evidence to history. A read grants no permission to review,
    edit or close the Task. *)

val to_yojson : include_reason:bool -> t -> Yojson.Safe.t
(** A retained commit names its source and has no ledger decision time.
    Only an explicit detail read includes the retained rejection reason.
    [review_issue] describes an indeterminate review without storage errors,
    private paths or reviewer payloads. *)
