(** Shared Memory OS current-health projection and alert engine.

    Single source of truth consumed by both the REST route
    ([Server_dashboard_http_keeper_memory_health]) and GraphQL
    ([Graphql_logs_and_keeper_memory]) so snapshot reading, keeper discovery,
    alert thresholds/messages, and totals rows never diverge. *)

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

val alert_to_json : alert -> Yojson.Safe.t

val totals_row : keeper_health -> Keeper_memory_health_totals.Row.t

val keeper_health_entry_to_json :
  now:float -> writer:(string -> Yojson.Safe.t) -> keeper_health -> Yojson.Safe.t
