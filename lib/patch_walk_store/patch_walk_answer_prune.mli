(** Removing walk answers past their retention (RFC §3.5).

    The answers of one key are kept, whatever their age, while the key's
    receipt is [Claimed] (a restart may recover with them) or [Settled]
    (delivery is pending). Once the receipt is [Emitted], they go
    [retention_days] after [emitted_at]. A key folder with no receipt is
    held by nothing, as a receipt is written before any answer of its key;
    it goes [retention_days] after the folder last changed. Receipts are
    never removed here: a receipt is what keeps a repeated event from
    running its walk again. A key's folder goes whole, with every file the
    walk host keeps beside the answers (its tool-call record). *)

type report =
  { removed : Agent_core_sha256.t list
      (** The digests of the keys whose answers were removed. *)
  ; unread : (Agent_core_sha256.t * Patch_walk_store_error.t) list
      (** A key whose receipt or folder did not read, and why. Its answers
          are kept. *)
  }

(** [retention_days] comes from the caller's configuration; a value under 1
    is [Bad_input], as is a [now] that is not a finite number. Each key is
    decided and removed in one step with respect to the receipt steps, so a
    claim cannot slip in between. *)
val prune :
  masc_dir:string ->
  now:float ->
  retention_days:int ->
  (report, Patch_walk_store_error.t) result
