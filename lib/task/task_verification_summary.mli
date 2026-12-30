(** A read of one retained submission, independent of ledger append order. *)

val related : verification_id:string -> Yojson.Safe.t -> bool
(** Select the named verification and rows that explicitly name it as their
    predecessor. The caller has already selected the Task. *)

type t

type retained =
  | No_commit
  | Unverifiable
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
    ledger answer, including a replacement or a conflicting history. *)

val to_yojson : include_reason:bool -> t -> Yojson.Safe.t
(** A retained commit names its source and has no ledger decision time.
    Only an explicit detail read includes the retained rejection reason. *)
