(** What stands behind one Keeper's Memory: compaction, canonical turns, the
    frozen digest and the Librarian's writer, as the REST and the GraphQL
    answers both show them. Reading never creates a missing database or
    digest file. *)

(** A store that cannot be read answers [present = false] and zero counts,
    with the reason in [read_error]. *)
type compaction =
  { present : bool
  ; epoch_count : int
  ; archived_turns_count : int
  ; anchor_bytes : int
  ; latest_epoch_id : int option
  ; covers_through_turn : string option
  ; archived_epochs_through : int option
  ; observations_count : int
  ; read_error : string option
  }

(** Read errors as for {!type-compaction}. *)
type canonical_turns =
  { present : bool
  ; turn_count : int
  ; latest_turn_id : string option
  ; latest_runtime_kind : string option
  ; latest_runtime_id : string option
  ; latest_created_at : float option
  ; compaction_watermark_seq : int option
  ; compaction_watermark_epoch : int option
  ; history_resets_count : int
  ; latest_reset_at : float option
  ; read_error : string option
  }

type t =
  { keeper : string
  ; compaction : compaction
  ; canonical_turns : canonical_turns
  ; memory_digest : Keeper_memory_digest.cached_meta
  ; writer : Keeper_memory_writer_health.keeper_writer
  }

val read : config:Workspace.config -> keeper:string -> t

val dashboard_surface : string
(** The route an answer names as its own. *)

val to_json : t -> Yojson.Safe.t
