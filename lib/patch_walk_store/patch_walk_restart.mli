(** What a stopped server's walk receipts still owe (RFC §3.5).

    The decision is [Patch_walk_laws.on_restart]; this module reads what it
    is asked with and what the caller needs to act on it. *)

module R = Patch_walk_receipt_record

type scan =
  { receipts : R.t list  (** In file name order. *)
  ; unread : (Agent_core_sha256.t * Patch_walk_store_error.t) list
      (** The key digest of a file that did not read, and why. It is left as
          it is. *)
  }

(** Every stored receipt. Only [<64-hex>.json] names are read. *)
val scan : masc_dir:string -> (scan, Patch_walk_store_error.t) result

(** What to do with a stored receipt after a restart. *)
type restart =
  | Restart_none of R.t  (** Emitted: nothing is owed. *)
  | Restart_already_taken of R.t
      (** Claimed by this process, by its own claim or by an earlier take:
          the walk runs here already. Do nothing; above all, do not run the
          walk again. *)
  | Restart_recover of { receipt : R.t; result : R.walk_result }
      (** Claimed by another process, and its answer is stored: settle with
          [result], which names that answer as the store holds it,
          [Answered_reviewed] for one its review passed. Run neither the
          walk nor a review. *)
  | Restart_rerun of R.t
      (** Claimed by another process with no whole answer. This call took
          the walk: the receipt now names this process's incarnation, and
          the caller runs the walk again under the receipt's claim. Any
          later call for the key gets [Restart_already_taken]. *)
  | Restart_resend of
      { receipt : R.t
      ; settlement : R.settlement
      ; recipients : R.recipient list
      ; output_event_id : string
      }
      (** Settled: send the stored result again with the same output event
          id. With pending recipients the exact stored answer, if any,
          must still match its digest and claim. Do not run the walk. *)

(** Reads the key's receipt under the store lock and decides on what is
    stored then. A [Claimed] receipt of this process's incarnation is
    [Restart_already_taken]. Any other receipt goes to
    [Patch_walk_laws.on_restart], asked with whether the answer store holds
    a whole answer for the receipt's key, input revision and policy; a
    rerun is taken before it is returned, so of any number of calls for one
    key in this process, one gets [Restart_rerun]. *)
val on_restart :
  masc_dir:string ->
  Patch_walk_key.t ->
  (restart, Patch_walk_store_error.t) result
