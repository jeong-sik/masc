(** One Keeper's current Memory health: the counts read from its stores, the
    alerts they raise and the row an answer shows. {!Keeper_memory_health}
    keeps the read rows and puts them into answers. *)

type alert =
  { code : string
  ; severity : Keeper_memory_health_totals.alert_severity
  ; target : string
  ; label : string
  ; message : string
  }

type keeper_health =
  { keeper_id : string
  ; revision : int
  ; updated_at : float option
  ; facts : int
  ; observed_facts : int
  ; derived_facts : int
  ; support_invalidations : int
  ; snapshot_bytes : int
  ; added : int
  ; removed : int
  ; snapshot_present : bool
  ; first_seen : float list option
  ; facts_by_hour : Keeper_memory_journal_outcome.facts_at_hour list
      (** Oldest first, as the journal fold keeps them. A cached row outlives
          the hour it was read in, so answers slice these with
          {!Keeper_memory_journal_outcome.within} at answer time. *)
  ; librarian_failures : int
  ; vision_ingest_errors : int
  ; vision_ingest_error_reasons : (string * int) list
  ; read_error : string option
  ; journal_skipped_rows : Keeper_memory_journal_outcome.skipped_rows option
  ; source_revision : int
  ; source_facts : int
  ; source_invalidations : int
  ; source_snapshot_bytes : int
  ; source_snapshot_present : bool
  ; source_read_error : string option
  }

val schema : string

val health_keeper_ids : keepers_dir:string -> string list

val keeper_health :
  config:Workspace.config -> keepers_dir:string -> string -> keeper_health

val alerts : keeper_health -> alert list

val totals_row : keeper_health -> Keeper_memory_health_totals.Row.t

val age_bins : now:float -> keeper_health -> Keeper_memory_age_bins.t option
(** How old the facts are at [now], or [None] when the snapshot could not say. *)

val keeper_health_entry_to_json :
  now:float -> writer:Yojson.Safe.t -> keeper_health -> Yojson.Safe.t
(** [writer] is the row's [writer] member. *)
