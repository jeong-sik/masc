(** A walk receipt as it is stored, and its JSON (RFC §3.5).

    A receipt keeps what each earlier stage fixed: the claim stays when the
    receipt settles, and the settlement stays when it emits. The steps that
    move a receipt are in {!Patch_walk_receipt}. *)

(** Fixed when the walk is taken. *)
type claim =
  { policy : Patch_walk_key.policy
  ; input_rev : string
  ; claimed_at : float
  }

(** What the walk ended with. A plain answer is stored in
    {!Patch_walk_answer_store} and named here by its ref; [Blocked] and
    [Failed] carry only a closed code. *)
type walk_result =
  | Answered of Patch_walk_answer_store.answer_ref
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

(** [<masc_dir>/patchbay/walk-receipts/<key-hex>.json]. *)
val path_of_hex : masc_dir:string -> string -> string

val to_yojson : t -> Yojson.Safe.t

(** Strict: refuses an unknown or duplicate key, a missing field, an unknown
    name, another schema version, a duplicate recipient, an [Emitted]
    receipt with a pending recipient, and a [receipt_id] that is not the one
    its key derives. Names are {!Patch_walk_names}'. *)
val of_yojson : Yojson.Safe.t -> (t, string) result
