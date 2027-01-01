(** Structural molt triggers and world-memory promotion proposals for the v2
    Librarian.

    Molt rounds are asked by a committed compaction epoch or by memory growth
    past [memory_os.facts_max_bytes], never by wall-clock TTL expiry or a
    priority score. *)

open Keeper_memory_os_types

(** What asks the Librarian for a molt round: a Keeper compaction epoch was
    committed, or a commit grew the rendered current facts past
    [memory_os.facts_max_bytes]. Never wall-clock time or a priority score. *)
type molt_trigger =
  | Compaction_epoch_advanced of { epoch_id : int }
  | Memory_growth_molt_requested of
      { current_bytes : int
      ; threshold_bytes : int
      }

val molt_trigger_to_json : molt_trigger -> Yojson.Safe.t
val molt_trigger_of_json : Yojson.Safe.t -> (molt_trigger, wire_error) result

type world_promotion_source =
  { memory_id : string
  ; fact_version : string
  ; turn_refs : Ids.Turn_ref.t list
    (** Exact retained source units available when the promotion was committed. *)
  ; formation : Keeper_memory_formation_proof.t option
    (** A verified source view committed with the promotion. [None] means
        the formation was unproved or the receipt predates captured proofs. *)
  }

type world_promotion_receipt =
  { question_id : Librarian_question_id.t
  ; snapshot_sha256 : Agent_core.Checkpoint_objects.digest
  ; snapshot_revision : int
  ; journal_seq : int
  ; journal_basis : Agent_core.Checkpoint_objects.digest
  ; journal_after : Agent_core.Checkpoint_objects.digest
  ; effect_index : int
  ; sources : world_promotion_source list
  ; board_threads : World_memory_origins.t option
    (** Complete source lineage in the question snapshot, if available. *)
  }
(** The exact question snapshot and original accepted journal effect.
    [effect_index] is zero-based within that commit's promotion effects. *)

val world_promotion_receipt_to_json : world_promotion_receipt -> Yojson.Safe.t
val world_promotion_receipt_of_json : Yojson.Safe.t -> (world_promotion_receipt, wire_error) result

(** A verified local-to-world promotion proposal emitted by a Keeper's
    Librarian for consumption by the lock-free World Memory curator.
    [source_fact_ids] holds canonical [sha256:...] memory IDs that remain
    supported in the Keeper's local Memory snapshot.
    [replaces] holds the World fact IDs whose place the claim takes. The wire
    leaves the field out when there are none, and refuses an empty list. *)
type world_promotion =
  { source_fact_ids : string list
  ; replaces : string list
  ; claim : string
  ; category : category
  ; facets : string list
  ; scope : string
  ; receipt : world_promotion_receipt option
    (** [None] before commit or when the exact question-time sources could not be proved. *)
  }

val world_promotion_to_json : world_promotion -> Yojson.Safe.t
val world_promotion_of_json : Yojson.Safe.t -> (world_promotion, wire_error) result
