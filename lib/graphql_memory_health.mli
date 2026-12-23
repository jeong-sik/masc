(** The health of every Keeper's memory: counts, changes by pass, and alerts. *)

type server_memory_health_reader =
  { read_fleet : base_path:string -> Yojson.Safe.t
  ; read_row : base_path:string -> keeper:string -> Yojson.Safe.t
  }

val install_server_memory_health_reader :
  server_memory_health_reader option -> unit
(** Register (or clear with [None]) the live server's warm-cached memory-health
    readers from [masc.server] without introducing a library dependency cycle.
    Invoked directly on the caller's request fiber (main domain) so it may
    safely use {!Dashboard_cache} and {!Pool_work}. *)

val server_memory_health_reader_ref : server_memory_health_reader option Atomic.t

type pass_changes_view =
  { pc_added : int
  ; pc_absorbed : int
  ; pc_superseded : int
  ; pc_dropped : int
  }

type changes_since_start_view =
  { css_admission : pass_changes_view
  ; css_durable : pass_changes_view
  ; css_continuity : pass_changes_view
  ; css_cleanup : pass_changes_view
  ; css_keeper_write : pass_changes_view
  ; css_keeper_delete : pass_changes_view
  ; css_operator_delete : pass_changes_view
  }

type vision_error_reason_view =
  { ver_reason : string
  ; ver_count : int
  }

type memory_health_alert_view =
  { mha_code : string
  ; mha_severity : Keeper_memory_health_totals.alert_severity
  ; mha_target : string
  ; mha_label : string
  ; mha_message : string
  }

type memory_health_row_view =
  { mhr_keeper_id : string
  ; mhr_revision : int
  ; mhr_updated_at : float option
  ; mhr_facts : int
  ; mhr_observed_facts : int
  ; mhr_derived_facts : int
  ; mhr_support_invalidations : int
  ; mhr_snapshot_bytes : int
  ; mhr_added : int
  ; mhr_removed : int
  ; mhr_snapshot_present : bool
  ; mhr_age_bins : int list option
  ; mhr_facts_by_hour : Keeper_memory_journal_outcome.facts_at_hour list
  ; mhr_changes_since_start : changes_since_start_view
  ; mhr_writer_kind : string
  ; mhr_writer_json : string
  ; mhr_librarian_failures : int
  ; mhr_vision_ingest_errors : int
  ; mhr_vision_ingest_error_reasons : vision_error_reason_view list
  ; mhr_read_error : string option
  ; mhr_source_revision : int
  ; mhr_source_facts : int
  ; mhr_source_invalidations : int
  ; mhr_source_snapshot_bytes : int
  ; mhr_source_snapshot_present : bool
  ; mhr_source_read_error : string option
  ; mhr_alerts : memory_health_alert_view list
  }

type memory_health_view =
  { mh_schema : string
  ; mh_generated_at : float
  ; mh_keepers : memory_health_row_view list
  ; mh_keeper : memory_health_row_view option
  ; mh_totals : Keeper_memory_health_totals.t
  }

val read_keeper_memory_health : auth:Graphql_keeper_read_access.authorized -> keeper:string option -> (memory_health_view, Gql_field_error.t) result
