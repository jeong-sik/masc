(** What a Keeper remembers: its facts and who found them again, its journal, and the state of its memory store. *)

type search_turn_occurrence =
  { sto_turn_ref : Ids.Turn_ref.t
  ; sto_recorded_at : float
  ; sto_count : int
  }

type search_history_status =
  | Shs_available
  | Shs_partial
  | Shs_absent
  | Shs_unavailable

type search_history_coverage =
  { shc_source : string
  ; shc_scope : string
  ; shc_status : search_history_status
  ; shc_unreadable_rows : int
  ; shc_unlinked_searches : int
  }

type memory_fact_events_view =
  { mfe_search_turns : search_turn_occurrence list
  ; mfe_summary : Keeper_memory_os_events.summary
  }

type memory_ordinary_fact_view =
  { mof_memory_id : string
  ; mof_fact : Keeper_memory_os_types.fact
  ; mof_merged_from : string list
  ; mof_events : memory_fact_events_view
  }

type memory_ordinary_present_view =
  { mop_revision : int
  ; mop_snapshot_sha256 : string
  ; mop_updated_at : float
  ; mop_facts : memory_ordinary_fact_view list
  ; mop_support_invalidations : Keeper_memory_os_current.support_invalidation list
  }

type memory_ordinary_branch =
  | Mob_absent
  | Mob_present of memory_ordinary_present_view
  | Mob_read_error of string

type memory_source_bound_branch =
  | Msb_absent
  | Msb_present of Keeper_memory_source_current.t
  | Msb_read_error of string

type memory_facts_view =
  { mf_keeper : string
  ; mf_dashboard_surface : string
  ; mf_ordinary : memory_ordinary_branch
  ; mf_source_bound : memory_source_bound_branch
  ; mf_search_history : search_history_coverage
  ; mf_events_unreadable_lines : int
  ; mf_events_read_error : string option
  }

val memory_os_keepers_dir : Workspace.config -> string

val read_keeper_memory_facts_inline : config:Workspace.config -> keeper:String.t -> memory_facts_view

type journal_dropped_fact =
  { jdf_memory_id : string
  ; jdf_reason : string
  }

type journal_committed_entry =
  { jce_structural_id : string
  ; jce_recorded_at : float
  ; jce_revision : int
  ; jce_source : Keeper_memory_os_current.source
  ; jce_change : Keeper_memory_os_current.change
  ; jce_dropped : journal_dropped_fact list
  }

type journal_undecodable_entry =
  { jue_structural_id : string
  ; jue_error : string
  }

type journal_entry_view =
  | Je_committed of journal_committed_entry
  | Je_undecodable of journal_undecodable_entry

type journal_snapshot_view =
  { jsv_keeper : string
  ; jsv_dashboard_surface : string
  ; jsv_returned : int
  ; jsv_undecodable_lines : int
  ; jsv_entries : journal_entry_view list
  ; jsv_activity : Keeper_memory_activity.t option
  }

type journal_read_error_view =
  { jre_keeper : string
  ; jre_read_error : string
  }

type journal_result_view =
  | Jr_snapshot of journal_snapshot_view
  | Jr_read_error of journal_read_error_view

val read_keeper_memory_journal : config:Workspace.config -> keeper:string -> limit:int option -> include_activity:bool -> journal_result_view

type compaction_stats_view =
  { cs_present : bool
  ; cs_epoch_count : int
  ; cs_archived_turns_count : int
  ; cs_anchor_bytes : int
  ; cs_latest_epoch_id : int option
  ; cs_covers_through_turn : string option
  ; cs_archived_epochs_through : int option
  ; cs_observations_count : int
  ; cs_read_error : string option
  }

type canonical_turns_stats_view =
  { cts_present : bool
  ; cts_turn_count : int
  ; cts_latest_turn_id : string option
  ; cts_latest_runtime_kind : string option
  ; cts_latest_runtime_id : string option
  ; cts_latest_created_at : float option
  ; cts_compaction_watermark_seq : int option
  ; cts_compaction_watermark_epoch : int option
  ; cts_history_resets_count : int
  ; cts_latest_reset_at : float option
  ; cts_read_error : string option
  }

type librarian_molt_view =
  { lm_writer_kind : string
  ; lm_writer_state : string option
  ; lm_pending_molt_json : string option
  ; lm_pending_molt_categories : string list
  ; lm_available_acts : string list
  }

type memory_os_internals_view =
  { moi_keeper : string
  ; moi_dashboard_surface : string
  ; moi_compaction : compaction_stats_view
  ; moi_canonical_turns : canonical_turns_stats_view
  ; moi_memory_digest : Keeper_memory_digest.cached_meta
  ; moi_librarian_molt : librarian_molt_view
  }

val read_keeper_memory_os_internals : config:Workspace.config -> keeper:string -> memory_os_internals_view
