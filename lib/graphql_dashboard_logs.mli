(** The dashboard's log rows: the installation's log files, filtered and counted. *)

type dashboard_logs_source =
  | Masc_log_ring
  | System_log_daily_files

type dashboard_logs_retention =
  { dlr_scope : string
  ; dlr_workspace_root : string
  ; dlr_buffer : string
  ; dlr_capacity : int
  ; dlr_durable_store : string
  ; dlr_file_pattern : string
  ; dlr_keep_days : int
  ; dlr_cache_policy : string
  }

type dashboard_logs_query =
  { dlq_limit : int
  ; dlq_level : string
  ; dlq_applied_level : Log.level
  ; dlq_min_level : int
  ; dlq_module : string
  ; dlq_since_seq : int option
  ; dlq_before_seq : int option
  ; dlq_category : string list option
  ; dlq_exclude_category : string list option
  ; dlq_installation : string option
  ; dlq_unreadable_rows : int option
  }

type dashboard_logs_snapshot =
  { dls_generated_at_iso : string
  ; dls_dashboard_surface : string
  ; dls_source : dashboard_logs_source
  ; dls_retention : dashboard_logs_retention
  ; dls_query : dashboard_logs_query
  ; dls_returned : int
  ; dls_total : int
  ; dls_latest_seq : int option
  ; dls_oldest_seq : int option
  ; dls_latest_ts_iso : string option
  ; dls_ring : Log.Ring.bounds
  ; dls_entries : Log.Ring.entry list
  }

val diagnostic_kind_to_json_string : Log.diagnostic_kind -> string

val read_dashboard_logs : config:Workspace.config -> limit:int option -> level:string option -> module_filter:String.t option -> since_seq:int option -> before_seq:int option -> category:string list option -> exclude_category:string list option -> installation:string option -> (dashboard_logs_snapshot, Gql_field_error.t) result
