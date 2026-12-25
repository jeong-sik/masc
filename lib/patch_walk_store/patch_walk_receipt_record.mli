(** A walk receipt as it is stored, and its JSON (RFC §3.5).

    A receipt keeps what each earlier stage fixed: the claim stays when the
    receipt settles, and the settlement stays when it emits. The steps that
    move a receipt are in {!Patch_walk_receipt}. *)

(** What the event gave the walk, as it was when the walk was taken. A
    restart that runs the walk again gives it the same text, whatever the
    records the event points at hold by then, and the event the result goes
    out in is about the same subject. *)
type input =
  { subject_key : string
  ; text : string
  }

(** The revision an answer is stored against: {!Patch_walk_key.digest_fields}
    of both fields. *)
val input_rev : input -> string

(** Fixed when the walk is taken. *)
type claim =
  { policy : Patch_walk_key.policy
  ; input : input
  ; claimed_at : float
  }

(** What the walk ended with. An answer is stored in
    {!Patch_walk_answer_store} and named here by its ref: [Answered] for a
    walk that names no reviewer, [Answered_reviewed] for an answer whose
    review passed it (RFC §3.7). [Blocked] and [Failed] carry only a closed
    code. *)
type walk_result =
  | Answered of Patch_walk_answer_store.answer_ref
  | Answered_reviewed of Patch_walk_answer_store.answer_ref
  | Blocked of Patch_walk_laws.block_reason
  | Failed of Patch_walk_laws.failure

(** A recipient key fixed when the receipt settles, and where its send
    stands. *)
type recipient =
  { recipient : string
  ; status : Patch_walk_laws.recipient_status
  }

type settlement =
  { result : walk_result
  ; wiring_rev : string
  ; settled_at : float
  }

type stage =
  | Claimed of { incarnation : Patch_walk_incarnation.t }
      (** The process whose walk runs under the claim. A restart that takes
          the walk again writes its own. *)
  | Settled of { settlement : settlement; recipients : recipient list }
  | Emitted of
      { settlement : settlement
      ; recipients : recipient list
      ; emitted_at : float
      }

type t =
  { key : Patch_walk_key.t
  ; claim : claim
  ; stage : stage
  }

(** The stage as the walk laws name it. A stored receipt is never
    [Receipt_absent]. *)
val law_of_stage : stage -> Patch_walk_laws.receipt

(** The result a stored answer stands for: [Answered_reviewed] for a
    [Passed] one, [Answered] for an [Unreviewed] one. *)
val answered : Patch_walk_answer_store.answer -> walk_result

val outcome :
  walk_result -> Patch_walk_answer_store.answer_ref Patch_walk_laws.outcome

(** The output jack the result goes out on: [Patch_walk_laws.outcome_port]. *)
val port : walk_result -> Patch_walk_laws.walk_out

(** The answer the result carries: [Patch_walk_laws.outcome_draft]. [Blocked]
    and [Failed] carry none. *)
val answer_of : walk_result -> Patch_walk_answer_store.answer_ref option

val statuses : recipient list -> Patch_walk_laws.recipient_status list

(** [<masc_dir>/patchbay/walk-receipts]. *)
val receipts_dir : masc_dir:string -> string

(** [<masc_dir>/patchbay/walk-receipts/<key-hex>.json], for the key's
    {!Patch_walk_key.digest}. *)
val path_of_digest : masc_dir:string -> Agent_core_sha256.t -> string

val to_yojson : t -> Yojson.Safe.t

(** Strict: refuses an unknown or duplicate key, a missing field, an unknown
    name, another schema version, a duplicate recipient, an [Emitted]
    receipt with a pending recipient, and a [receipt_id] that is not the one
    its key derives. Names are {!Patch_walk_names}'. *)
val of_yojson : Yojson.Safe.t -> (t, string) result
