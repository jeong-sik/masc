(** History of one ordinary fact version, read from active Librarian commits and
    the private replay segments selected by its live checkpoint. *)

type unavailable =
  | Snapshot_not_retained
  | Snapshot_ambiguous
  | Journal_unreadable
  | Fact_version_unproved

type coverage =
  | Retained
  | Before_retained_history
  | After_adoption
  | After_journal_gap

type cause =
  | Direct
  | Librarian_read
  | Librarian_make_room
  | Librarian_synthesis

type unit_source =
  | Turn of Ids.Turn_ref.t
  | Reset of { at : float }
  | Unit_unavailable

type event_kind = Keeper_memory_formation_proof.kind =
  | Materialized
  | Revised
  | Merged
  | Reobserved

type event =
  { kind : event_kind
  ; at : float
  ; cause : cause
  ; slot : string option
  ; units : unit_source list
  }

type t = { coverage : coverage; events : event list }

val proof_coverage : t -> Keeper_memory_formation_proof.coverage
val proof_event : event -> Keeper_memory_formation_proof.event

type beginning = Original_start | Retained_checkpoint of int

val fold_commits
  :  keepers_dir:string
  -> keeper_id:string
  -> init:'a
  -> f:('a -> Librarian_formation_row.commit -> live:Librarian_log.commit option -> same_bytes:bool -> 'a)
  -> finish:(beginning -> held:(string -> bool) -> 'a -> 'b)
  -> ('b, unavailable) result
(** Read the chain selected by the live journal, oldest first. Check the
    live inventory against the snapshot. The first row can also be an
    unchanged checkpoint. Reject other missing starts, a second start
    or a broken sequence, digest or revision.
    A compacted row carries only its ordinary projection. The final
    membership test reads the same snapshot as the inventory check. *)

val resolve_many
  :  keepers_dir:string
  -> turns_dir:string
  -> keeper_id:string
  -> facts:(string * string) list
  -> snapshot_sha256:Agent_core.Checkpoint_objects.digest
  -> snapshot_revision:int
  -> (string option * (t, unavailable) result) list
(** Replay one retained generation for the requested [(memory_id, fact_version)]
    pairs, in caller order. The claim is present only when the replay proves
    the exact recorded version. All facts share a journal read and captured
    generation. Each result reports its own lineage coverage. *)

val resolve
  :  keepers_dir:string
  -> turns_dir:string
  -> keeper_id:string
  -> memory_id:string
  -> fact_version:string
  -> snapshot_sha256:Agent_core.Checkpoint_objects.digest
  -> snapshot_revision:int
  -> (t, unavailable) result
(** Read the commit journal once for the exact captured snapshot. Events start
    at the fact's most recent materialization and end at the captured version.
    If this lifecycle starts before the readable chain, the result gives the
    coverage boundary and no events. An unreadable complete row or an interior
    chain gap prevents confirming that the captured snapshot appears only once.
    A unit link names the selected Librarian source unit's containing turn or a
    reset. The source text is not read. *)
