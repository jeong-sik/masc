(** What the Memory commit log says one memory_id has been through.

    A write receipt and a retract receipt both name the [memory_id] they
    touched, but each says only what this call did: re-inserting a fact that
    was retracted a minute ago reads exactly like a first insert. A Keeper
    that alternates writes and retractions of one claim therefore sees no
    sign of it in its own receipts (task-1644: one turn wrote and retracted
    the same ids ten times each). This reads the id's past off the commit log
    the receipt's commit was appended to, so the receipt can carry it.

    Counts include the commit the receipt reports and are exact while the log
    is fully decodable and either unfolded or folded by a compaction that kept
    the per-id counters ({!Memory_id_clset}). Nothing here writes. *)

type t =
  { inserted : int
  (** Commits whose added facts include this id. *)
  ; retracted : int
  (** Removals of this id by an explicit retraction. *)
  ; removed_otherwise : int
  (** Removals of this id for any other reason: dropped, merged, revised,
      superseded, lost support or molted. *)
  ; last_retracted_at : float option
  (** Commit time of the latest retraction when one is recorded; folded-away
      history can hide it, so [None] does not mean "never retracted". *)
  ; unreadable : int
  (** Commit log lines that did not decode. What they did is not known, so
      every count is a lower bound when this is not 0. *)
  ; lower_bound : bool
  (** The retained archive and current journal cannot certify all counts.
      [counts_lower_bound] is present on incomplete receipts, including a
      detached archive, a sequence gap, or missing folded counters. *)
  ; folded : bool
  (** Older commits were folded away without their per-id counters — by a
      compaction that predates {!Memory_id_clset}, or into a sidecar [Left]
      row. Every count is then a lower bound and [last_retracted_at] may be
      [None] even when retractions happened. A compaction that keeps the
      counters leaves this [false]. *)
  }

val of_history : memory_id:string -> Librarian_archive.history -> t

(** Reads the Keeper's commit log and cold archive. The error is the scan's,
    already a sentence. *)
val read : keepers_dir:string -> keeper_id:string -> memory_id:string -> (t, string) result

(** The receipt field for a read: the history, or why it is not known. A
    history that cannot be read does not fail the write it is reported on. *)
val receipt_field : (t, string) result -> string * Yojson.Safe.t
