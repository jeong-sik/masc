(** Shared typed temporal memory diff projection for both
    [GET /api/v1/memory/diff] and GraphQL [Query.memoryDiff].

    Owns the warm-read {!File_version_cache} tables for fleet retrieval heat,
    the World and Keeper balance computations, and the strongly-typed diff
    projections without depending on [masc.server]. *)

type diff_scope =
  | Scope_world
  | Scope_keeper of string

type diff_window =
  | Window_24h
  | Window_7d
  | Window_30d

type diff_range =
  | Range_window of diff_window
  | Range_revs of
      { from_rev : int
      ; to_rev : int option
      }

type retrieval_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never

val window_seconds : diff_window -> float
val window_to_string : diff_window -> string
val window_of_string : string -> diff_window option
val retrieval_heat_to_string : retrieval_heat -> string

val classify_retrieval_heat :
  now:float -> retrieved_count:int -> last_retrieved_at:float option -> retrieval_heat

val parse_diff_query :
  scope:string option ->
  keeper:string option ->
  window:string option ->
  from_rev:string option ->
  to_rev:string option ->
  (diff_scope * diff_range, string * string) result

(** The active shared facts this reader gets now, and how many they were at the
    end of [range], or [None] when the retained history does not prove it.
    [snapshot] holds every fact, and [changes] are read with the same
    [reads_fact] ({!World_memory_store.read_balance_snapshot}). *)
val world_balance_counts :
  reads_fact:(World_memory_types.world_fact -> bool) ->
  snapshot:World_memory_store.consistent_snapshot ->
  verified:bool ->
  head:int ->
  range:Librarian_history_window.range ->
  (World_memory_types.change_event * World_memory_store.shared_change) list ->
  int * int option

val keeper_balance :
  snapshot:(Keeper_memory_os_current.t * string) option ->
  range:Librarian_history_window.range ->
  history:Librarian_history_window.t ->
  diff:Librarian_history_diff.t ->
  formation:Librarian_history_window.formation option ->
  int option

type retrieval_heat_summary =
  | Heat_complete of
      { hot : int
      ; warm : int
      ; cold : int
      ; never_retrieved : int
      ; total_events : int
      ; unreadable_event_lines : int
      }
  | Heat_incomplete of
      { inventory_unavailable : bool
      ; failed_event_sources : int
      ; failed_snapshots : int
      ; unreadable_event_lines : int
      }

val retrieval_heat_summary_to_json : retrieval_heat_summary -> Yojson.Safe.t

val fleet_retrieval_heat : now:float -> keepers_dir:string -> retrieval_heat_summary
(** Warm-cached fleet retrieval heat summary across all Keepers in [keepers_dir]. *)

type diff_range_view =
  { window : diff_window option
  ; end_total : int option
  ; from_rev : int option
  ; to_rev : int option
  ; from_unix : float option
  ; to_unix : float option
  }

type world_diff_op =
  | World_op_added
  | World_op_updated
  | World_op_retracted
  | World_op_edge_added
  | World_op_index_upserted
  | World_op_digest_committed

type world_replacement_endpoint =
  { fact_id : string
  ; claim : string
  }

type world_replacement =
  { predecessor : world_replacement_endpoint
  ; successor : world_replacement_endpoint
  }

type world_revision =
  { rev : int
  ; batch_id : string
  ; fact_id : string
  ; recorded_at : string
  ; op : world_diff_op
  ; replacement : world_replacement option
  }

type world_change_entry =
  { seq : int
  ; fact_id : string
  ; claim_id : string
  ; summary : string
  ; recorded_at : string
  ; claim_text : string
  ; before_text : string option
  ; author_keeper : string
  ; ts : float option
  ; batch_id : string
  ; payload_json : string
  ; current_revision : int
  ; current_lifecycle : string
  }

type world_updated_entry =
  { seq : int
  ; fact_id : string
  ; claim_id : string
  ; summary : string
  ; recorded_at : string
  ; claim_text : string
  ; before_text : string option
  ; author_keeper : string
  ; ts : float option
  ; after_json : string
  ; current_revision : int
  ; current_lifecycle : string
  }

type world_diff_counts =
  { total_claims_now : int
  ; added : int
  ; updated : int
  ; retracted : int
  ; incomplete_batches : int
  ; aborted_batches : int
  }

type world_diff_history =
  { edge_changes : int
  ; index_updates : int
  ; digest_commits : int
  ; missing_evidence : int
  ; retained_from_seq : int option
  }

type world_diff =
  { source : string
  ; observed_rev : int
  ; range : diff_range_view
  ; counts : world_diff_counts
  ; history : world_diff_history
  ; retrieval_heat : retrieval_heat_summary
  ; revisions : world_revision list
  ; added : world_change_entry list
  ; updated : world_updated_entry list
  ; retracted : world_change_entry list
  ; unparseable_timestamps : int
  }

type keeper_limit_cause =
  | Cause_live_rows
  | Cause_live_bytes
  | Cause_archive_rows
  | Cause_archive_bytes
  | Cause_result_rows
  | Cause_result_bytes

type keeper_folded_history =
  { through_seq : int
  ; min_revision : int
  ; max_revision : int
  ; min_at : float
  ; max_at : float
  }

type keeper_sequence_gap =
  { first : int
  ; last : int
  }

type keeper_coverage_status =
  | Coverage_complete
  | Coverage_partial

type keeper_diff_coverage =
  { status : keeper_coverage_status
  ; folded_detail : keeper_folded_history option
  ; retention_applies : bool
  ; input_limited : bool
  ; output_limited : bool
  ; limit_causes : keeper_limit_cause list
  ; row_limit : int
  ; byte_limit : int
  ; conflicting_sequences : int
  ; unsequenced_in_window : int
  ; unplaced_in_revision_range : int
  ; missing_sequences : keeper_sequence_gap list
  ; snapshot_ahead : bool
  ; snapshot_behind : bool
  ; unreadable_lines : int
  ; unresolved_successors : int
  }

type keeper_diff_counts =
  { total_facts_now : int
  ; added : int
  ; updated : int
  ; retracted : int
  ; invalidated : int
  ; journal_failures_in_window : int
  ; journal_quarantines_in_window : int
  ; undecodable_journal_lines : int
  }

type keeper_diff_fact =
  { memory_id : string
  ; category : string
  ; origin : string
  ; text : string
  ; first_seen_unix : float
  ; last_seen_unix : float
  ; retrieval_count : int option
  ; last_retrieved_at_unix : float option
  ; heat : retrieval_heat option
  }

type keeper_diff_added =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; added_at_rev : int option
  ; fact : keeper_diff_fact
  }

type keeper_diff_updated =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; relation : Librarian_history_diff.relation
  ; at_rev : int option
  ; before : keeper_diff_fact
  ; after : keeper_diff_fact
  ; after_source : Librarian_history_diff.body_source
  }

type keeper_diff_retracted =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; memory_id : string
  ; category : string
  ; text : string
  ; removed_at_rev : int option
  ; removed_by : string option
  ; drop_reason : string option
  }

type keeper_diff_invalidated =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; memory_id : string
  ; text : string
  ; at_rev : int option
  ; missing_premise_ids : string list
  }

type keeper_diff_unresolved =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; before_id : string
  ; after_id : string
  ; relation : Librarian_history_diff.relation
  ; at_rev : int option
  }

type keeper_diff_revision =
  { seq : int
  ; rev : int
  ; at_unix : float
  ; source : string
  ; added : int
  ; removed : int
  ; invalidated : int
  }

type keeper_diff =
  { keeper : string
  ; range : diff_range_view
  ; coverage : keeper_diff_coverage
  ; counts : keeper_diff_counts
  ; retrieval_heat : retrieval_heat_summary
  ; revisions : keeper_diff_revision list
  ; added : keeper_diff_added list
  ; updated : keeper_diff_updated list
  ; retracted : keeper_diff_retracted list
  ; invalidated : keeper_diff_invalidated list
  ; unresolved_links : keeper_diff_unresolved list
  ; writer_status : Keeper_memory_writer_health.keeper_writer
  }

type diff_result =
  | World_diff of world_diff
  | Keeper_diff of keeper_diff

val read_diff :
  ?now:float ->
  reads_keeper:(string -> bool) ->
  config:Workspace.config ->
  scope:diff_scope ->
  range:diff_range ->
  unit ->
  (diff_result, string) result
(** Read the World or Keeper memory diff for [scope] and [range]. Returns
    [Error detail] when the backing SQLite database, Keeper snapshot, or
    memory history log is unavailable.

    The World diff holds the changes of the facts whose Keepers [reads_keeper]
    accepts, and its counts count those. A Keeper diff is one Keeper's own
    memory: the caller judges that Keeper before the call, and [reads_keeper]
    is not asked. *)
