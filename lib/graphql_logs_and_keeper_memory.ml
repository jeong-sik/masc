module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Result.Syntax

(* ========================================================================= *)
(* GraphQL schema builders (polymorphic in ['ctx]; all enums inside!)        *)
(* ========================================================================= *)

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (Graphql_keeper_read_access.authorized, Gql_field_error.t) result) =
  (* --- Logs enums & objects --- *)
  let dashboard_log_level_enum =
    Schema.enum "DashboardLogLevel"
      ~values:
        [ Schema.enum_value "DEBUG" ~value:Log.Debug
        ; Schema.enum_value "INFO" ~value:Log.Info
        ; Schema.enum_value "WARN" ~value:Log.Warn
        ; Schema.enum_value "ERROR" ~value:Log.Error
        ]
  in
  let dashboard_logs_source_enum =
    Schema.enum "DashboardLogsSource"
      ~values:
        [ Schema.enum_value "MASC_LOG_RING" ~value:Graphql_dashboard_logs.Masc_log_ring
        ; Schema.enum_value "SYSTEM_LOG_DAILY_FILES"
            ~value:Graphql_dashboard_logs.System_log_daily_files
        ]
  in
  let dashboard_logs_retention_typ =
    Schema.obj "DashboardLogsRetention"
      ~fields:
        [ Schema.field "scope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) -> r.Graphql_dashboard_logs.dlr_scope)
        ; Schema.field "workspaceRoot"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) ->
              r.Graphql_dashboard_logs.dlr_workspace_root)
        ; Schema.field "buffer"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) -> r.Graphql_dashboard_logs.dlr_buffer)
        ; Schema.field "capacity"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) -> r.Graphql_dashboard_logs.dlr_capacity)
        ; Schema.field "durableStore"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) ->
              r.Graphql_dashboard_logs.dlr_durable_store)
        ; Schema.field "filePattern"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) ->
              r.Graphql_dashboard_logs.dlr_file_pattern)
        ; Schema.field "keepDays"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) -> r.Graphql_dashboard_logs.dlr_keep_days)
        ; Schema.field "cachePolicy"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_dashboard_logs.dashboard_logs_retention) ->
              r.Graphql_dashboard_logs.dlr_cache_policy)
        ]
  in
  let dashboard_logs_query_typ =
    Schema.obj "DashboardLogsQuery"
      ~fields:
        [ Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_limit)
        ; Schema.field "level"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_level)
        ; Schema.field "appliedLevel"
            ~typ:(Schema.non_null dashboard_log_level_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_applied_level)
        ; Schema.field "minLevel"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_min_level)
        ; Schema.field "module"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_module)
        ; Schema.field "sinceSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_since_seq)
        ; Schema.field "beforeSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_before_seq)
        ; Schema.field "category"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_category)
        ; Schema.field "excludeCategory"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) ->
              q.Graphql_dashboard_logs.dlq_exclude_category)
        ; Schema.field "installation"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_installation)
        ; Schema.field "unreadableRows"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (q : Graphql_dashboard_logs.dashboard_logs_query) -> q.Graphql_dashboard_logs.dlq_unreadable_rows)
        ]
  in
  let dashboard_logs_ring_typ =
    Schema.obj "DashboardLogsRing"
      ~fields:
        [ Schema.field "startSeq"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Log.Ring.bounds) -> b.start_seq)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Log.Ring.bounds) -> b.total)
        ; Schema.field "droppedBefore"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Log.Ring.bounds) -> b.dropped_before)
        ]
  in
  let dashboard_log_entry_typ =
    Schema.obj "DashboardLogEntry"
      ~fields:
        [ Schema.field "seq"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.seq)
        ; Schema.field "ts"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.ts)
        ; Schema.field "level"
            ~typ:(Schema.non_null dashboard_log_level_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.level)
        ; Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> Log.source_to_string e.source)
        ; Schema.field "module"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.module_name)
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Option.value ~default:"system" e.keeper_name)
        ; Schema.field "turnId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.turn_id)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.message)
        ; Schema.field "detailsJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Yojson.Safe.to_string e.details)
        ; Schema.field "category"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Option.map
                (fun c -> Log.category_selector_to_string (Log.Category c))
                e.category)
        ; Schema.field "diagnosticKindJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Option.map Graphql_dashboard_logs.diagnostic_kind_to_json_string e.diagnostic_kind)
        ; Schema.field "diagnosticRecorded"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.diagnostic_recorded)
        ]
  in
  let dashboard_logs_typ =
    Schema.obj "DashboardLogs"
      ~fields:
        [ Schema.field "generatedAtIso"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) ->
              s.Graphql_dashboard_logs.dls_generated_at_iso)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) ->
              s.Graphql_dashboard_logs.dls_dashboard_surface)
        ; Schema.field "source"
            ~typ:(Schema.non_null dashboard_logs_source_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_source)
        ; Schema.field "retention"
            ~typ:(Schema.non_null dashboard_logs_retention_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_retention)
        ; Schema.field "query"
            ~typ:(Schema.non_null dashboard_logs_query_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_query)
        ; Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_returned)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_total)
        ; Schema.field "latestSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_latest_seq)
        ; Schema.field "oldestSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_oldest_seq)
        ; Schema.field "latestTsIso"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_latest_ts_iso)
        ; Schema.field "ring"
            ~typ:(Schema.non_null dashboard_logs_ring_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_ring)
        ; Schema.field "entries"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null dashboard_log_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_dashboard_logs.dashboard_logs_snapshot) -> s.Graphql_dashboard_logs.dls_entries)
        ]
  in
  (* --- Keeper Sandbox Logs enums, objects & union --- *)
  let sandbox_logs_state_enum =
    Schema.enum "KeeperSandboxLogsState"
      ~values:
        [ Schema.enum_value "AVAILABLE" ~value:Graphql_sandbox_logs.Sls_available
        ; Schema.enum_value "NO_INSTANCE" ~value:Graphql_sandbox_logs.Sls_no_instance
        ; Schema.enum_value "NO_LOCAL_STREAM" ~value:Graphql_sandbox_logs.Sls_no_local_stream
        ]
  in
  let sandbox_kata_alignment_enum =
    Schema.enum "KeeperSandboxKataAlignment"
      ~values:
        [ Schema.enum_value "SELECTORS_MATCH" ~value:Graphql_sandbox_logs.Ska_selectors_match
        ; Schema.enum_value "SELECTORS_DIFFER" ~value:Graphql_sandbox_logs.Ska_selectors_differ
        ; Schema.enum_value "SELECTORS_UNAVAILABLE"
            ~value:Graphql_sandbox_logs.Ska_selectors_unavailable
        ]
  in
  let sandbox_log_instance_typ =
    Schema.obj "KeeperSandboxLogInstance"
      ~fields:
        [ Schema.field "instanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Graphql_sandbox_logs.sandbox_log_instance) -> i.Graphql_sandbox_logs.sli_instance_id)
        ; Schema.field "instanceName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Graphql_sandbox_logs.sandbox_log_instance) -> i.Graphql_sandbox_logs.sli_instance_name)
        ; Schema.field "running"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (i : Graphql_sandbox_logs.sandbox_log_instance) -> i.Graphql_sandbox_logs.sli_running)
        ; Schema.field "stdout"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Graphql_sandbox_logs.sandbox_log_instance) -> i.Graphql_sandbox_logs.sli_stdout)
        ; Schema.field "stderr"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Graphql_sandbox_logs.sandbox_log_instance) -> i.Graphql_sandbox_logs.sli_stderr)
        ; Schema.field "error"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (i : Graphql_sandbox_logs.sandbox_log_instance) -> i.Graphql_sandbox_logs.sli_error)
        ]
  in
  let sandbox_logs_snapshot_typ =
    Schema.obj "KeeperSandboxLogsSnapshot"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_keeper)
        ; Schema.field "backend"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_backend)
        ; Schema.field "state"
            ~typ:(Schema.non_null sandbox_logs_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_state)
        ; Schema.field "reason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_reason)
        ; Schema.field "reasonCode"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_reason_code)
        ; Schema.field "kataHostEnvironmentAlignment"
            ~typ:sandbox_kata_alignment_enum
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_kata_alignment)
        ; Schema.field "tail"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_tail)
        ; Schema.field "instances"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null sandbox_log_instance_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_sandbox_logs.sandbox_logs_snapshot) -> s.Graphql_sandbox_logs.sl_instances)
        ]
  in
  let sandbox_logs_not_found_typ =
    Schema.obj "KeeperSandboxLogsNotFound"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_sandbox_logs.sandbox_logs_failure) -> f.Graphql_sandbox_logs.slf_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_sandbox_logs.sandbox_logs_failure) -> f.Graphql_sandbox_logs.slf_message)
        ]
  in
  let sandbox_logs_meta_read_failed_typ =
    Schema.obj "KeeperSandboxLogsMetaReadFailed"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_sandbox_logs.sandbox_logs_failure) -> f.Graphql_sandbox_logs.slf_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_sandbox_logs.sandbox_logs_failure) -> f.Graphql_sandbox_logs.slf_message)
        ]
  in
  let sandbox_logs_backend_failed_typ =
    Schema.obj "KeeperSandboxLogsBackendFailed"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_sandbox_logs.sandbox_logs_failure) -> f.Graphql_sandbox_logs.slf_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_sandbox_logs.sandbox_logs_failure) -> f.Graphql_sandbox_logs.slf_message)
        ]
  in
  let sandbox_logs_result_typ :
      (ctx, [ `KeeperSandboxLogsResult ]) Schema.abstract_typ =
    Schema.union "KeeperSandboxLogsResult"
  in
  let slr_as_snapshot =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_snapshot_typ
  in
  let slr_as_not_found =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_not_found_typ
  in
  let slr_as_meta_read_failed =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_meta_read_failed_typ
  in
  let slr_as_backend_failed =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_backend_failed_typ
  in
  (* --- Shared Keeper Memory OS basis / origin / source types --- *)
  let memory_fact_origin_enum =
    Schema.enum "KeeperMemoryFactOrigin"
      ~values:
        [ Schema.enum_value "AUTHORED" ~value:Keeper_memory_os_types.Authored
        ; Schema.enum_value "INJECTED" ~value:Keeper_memory_os_types.Injected
        ]
  in
  let memory_source_kind_enum =
    Schema.enum "KeeperMemorySourceKind"
      ~values:
        [ Schema.enum_value "LIBRARIAN"
            ~value:Keeper_memory_os_current.Librarian
        ; Schema.enum_value "EXPLICIT_WRITE"
            ~value:Keeper_memory_os_current.Explicit_write
        ; Schema.enum_value "EXPLICIT_RETRACT"
            ~value:Keeper_memory_os_current.Explicit_retract
        ]
  in
  let memory_update_source_typ =
    Schema.obj "KeeperMemoryUpdateSource"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null memory_source_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_os_current.source) -> s.kind)
        ; Schema.field "traceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_os_current.source) -> s.trace_id)
        ]
  in
  let memory_board_ref_typ =
    Schema.obj "KeeperMemoryBoardRef"
      ~fields:
        [ Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Keeper_memory_os_types.board_ref) ->
              Board_types.Post_id.to_string b.post_id)
        ; Schema.field "commentId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (b : Keeper_memory_os_types.board_ref) ->
              Option.map Board_types.Comment_id.to_string b.comment_id)
        ]
  in
  let memory_derivation_typ =
    Schema.obj "KeeperMemoryDerivation"
      ~fields:
        [ Schema.field "ruleId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_os_types.derivation) ->
              d.rule_id)
        ; Schema.field "premiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_os_types.derivation) ->
              d.premise_ids)
        ]
  in
  let memory_personal_scope_typ =
    Schema.obj "KeeperMemoryPersonalScope"
      ~fields:
        [ Schema.field "connector"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord _) = s in
              "discord")
        ; Schema.field "accountKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord _) = s in
              "discord_user")
        ; Schema.field "accountVersion"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord _) = s in
              1)
        ; Schema.field "accountUserId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord { account; _ }) = s in
              Connector_account_ref.discord_user_id account)
        ; Schema.field "guildId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord { guild_id; _ }) = s in
              guild_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord { channel_id; _ }) = s in
              channel_id)
        ]
  in
  let basis_observed_typ =
    Schema.obj "KeeperMemoryBasisObserved"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ () -> "observed")
        ]
  in
  let basis_observed_board_typ =
    Schema.obj "KeeperMemoryBasisObservedBoard"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_os_types.board_ref) -> "observed")
        ; Schema.field "board"
            ~typ:(Schema.non_null memory_board_ref_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Keeper_memory_os_types.board_ref) -> b)
        ]
  in
  let basis_derived_typ =
    Schema.obj "KeeperMemoryBasisDerived"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_os_types.derivation list) ->
              "derived")
        ; Schema.field "derivations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_derivation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (ds : Keeper_memory_os_types.derivation list) -> ds)
        ]
  in
  let basis_personal_typ =
    Schema.obj "KeeperMemoryBasisPersonal"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_os_types.personal_observation) ->
              "personal")
        ; Schema.field "scope"
            ~typ:(Schema.non_null memory_personal_scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_os_types.personal_observation) ->
              p.scope)
        ; Schema.field "messageIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_os_types.personal_observation) ->
              p.message_ids)
        ]
  in
  let memory_fact_basis_typ :
      (ctx, [ `KeeperMemoryFactBasis ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryFactBasis"
  in
  let basis_as_observed =
    Schema.add_type memory_fact_basis_typ basis_observed_typ
  in
  let basis_as_observed_board =
    Schema.add_type memory_fact_basis_typ basis_observed_board_typ
  in
  let basis_as_derived =
    Schema.add_type memory_fact_basis_typ basis_derived_typ
  in
  let basis_as_personal =
    Schema.add_type memory_fact_basis_typ basis_personal_typ
  in
  let inject_basis = function
    | Keeper_memory_os_types.Observed Keeper_memory_os_types.Transcript ->
        basis_as_observed ()
    | Keeper_memory_os_types.Observed (Keeper_memory_os_types.Board board_ref) ->
        basis_as_observed_board board_ref
    | Keeper_memory_os_types.Observed (Keeper_memory_os_types.Personal obs) ->
        basis_as_personal obs
    | Keeper_memory_os_types.Derived derivations ->
        basis_as_derived derivations
  in
  (* --- Keeper Memory Facts types --- *)
  let search_history_status_enum =
    Schema.enum "KeeperMemorySearchHistoryStatus"
      ~values:
        [ Schema.enum_value "AVAILABLE" ~value:Graphql_keeper_memory.Shs_available
        ; Schema.enum_value "PARTIAL" ~value:Graphql_keeper_memory.Shs_partial
        ; Schema.enum_value "ABSENT" ~value:Graphql_keeper_memory.Shs_absent
        ; Schema.enum_value "UNAVAILABLE" ~value:Graphql_keeper_memory.Shs_unavailable
        ]
  in
  let source_invalidation_reason_enum =
    Schema.enum "KeeperMemorySourceInvalidationReason"
      ~values:
        [ Schema.enum_value "SOURCE_CHANGED"
            ~value:Keeper_memory_source_current.Source_changed
        ; Schema.enum_value "SOURCE_UNAVAILABLE"
            ~value:Keeper_memory_source_current.Source_unavailable
        ]
  in
  let memory_search_turn_typ =
    Schema.obj "KeeperMemorySearchTurn"
      ~fields:
        [ Schema.field "turnRef"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_keeper_memory.search_turn_occurrence) ->
              Ids.Turn_ref.to_string t.Graphql_keeper_memory.sto_turn_ref)
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_keeper_memory.search_turn_occurrence) -> t.Graphql_keeper_memory.sto_recorded_at)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_keeper_memory.search_turn_occurrence) -> t.Graphql_keeper_memory.sto_count)
        ]
  in
  let memory_fact_events_typ =
    Schema.obj "KeeperMemoryFactEvents"
      ~fields:
        [ Schema.field "searchTurns"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_search_turn_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.memory_fact_events_view) -> e.Graphql_keeper_memory.mfe_search_turns)
        ; Schema.field "retrievedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.memory_fact_events_view) ->
              e.Graphql_keeper_memory.mfe_summary.retrieved_count)
        ; Schema.field "retrievedDistinctDays"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.memory_fact_events_view) ->
              e.Graphql_keeper_memory.mfe_summary.retrieved_distinct_days)
        ; Schema.field "lastRetrievedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.memory_fact_events_view) ->
              e.Graphql_keeper_memory.mfe_summary.last_retrieved_at)
        ; Schema.field "retractedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.memory_fact_events_view) ->
              e.Graphql_keeper_memory.mfe_summary.retracted_count)
        ; Schema.field "revisedFrom"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.memory_fact_events_view) ->
              e.Graphql_keeper_memory.mfe_summary.revised_from)
        ]
  in
  let memory_ordinary_fact_typ =
    Schema.obj "KeeperMemoryOrdinaryFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) -> f.Graphql_keeper_memory.mof_memory_id)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) -> f.Graphql_keeper_memory.mof_fact.claim)
        ; Schema.field "category"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) ->
              Keeper_memory_os_types.category_to_string f.Graphql_keeper_memory.mof_fact.category)
        ; Schema.field "origin"
            ~typ:(Schema.non_null memory_fact_origin_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) ->
              f.Graphql_keeper_memory.mof_fact.origin.kind)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) ->
              f.Graphql_keeper_memory.mof_fact.first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) ->
              f.Graphql_keeper_memory.mof_fact.last_seen)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) ->
              inject_basis f.Graphql_keeper_memory.mof_fact.basis)
        ; Schema.field "mergedFrom"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) -> f.Graphql_keeper_memory.mof_merged_from)
        ; Schema.field "events"
            ~typ:(Schema.non_null memory_fact_events_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_keeper_memory.memory_ordinary_fact_view) -> f.Graphql_keeper_memory.mof_events)
        ]
  in
  let memory_support_invalidation_typ =
    Schema.obj "KeeperMemorySupportInvalidation"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              Keeper_memory_os_types.memory_id inv.fact)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.fact.claim)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inject_basis inv.fact.basis)
        ; Schema.field "missingPremiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.missing_premise_ids)
        ]
  in
  let ordinary_absent_typ =
    Schema.obj "KeeperMemoryOrdinaryAbsent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> false)
        ]
  in
  let ordinary_read_error_typ =
    Schema.obj "KeeperMemoryOrdinaryReadError"
      ~fields:
        [ Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let ordinary_present_typ =
    Schema.obj "KeeperMemoryOrdinaryPresent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_keeper_memory.memory_ordinary_present_view) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_keeper_memory.memory_ordinary_present_view) -> p.Graphql_keeper_memory.mop_revision)
        ; Schema.field "snapshotSha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_keeper_memory.memory_ordinary_present_view) ->
              p.Graphql_keeper_memory.mop_snapshot_sha256)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_keeper_memory.memory_ordinary_present_view) ->
              p.Graphql_keeper_memory.mop_updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_ordinary_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_keeper_memory.memory_ordinary_present_view) -> p.Graphql_keeper_memory.mop_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_support_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_keeper_memory.memory_ordinary_present_view) ->
              p.Graphql_keeper_memory.mop_support_invalidations)
        ]
  in
  let ordinary_branch_typ :
      (ctx, [ `KeeperMemoryOrdinaryBranch ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryOrdinaryBranch"
  in
  let mob_as_absent = Schema.add_type ordinary_branch_typ ordinary_absent_typ in
  let mob_as_present =
    Schema.add_type ordinary_branch_typ ordinary_present_typ
  in
  let mob_as_read_error =
    Schema.add_type ordinary_branch_typ ordinary_read_error_typ
  in
  let source_fact_typ =
    Schema.obj "KeeperMemorySourceFact"
      ~fields:
        [ Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) -> f.claim)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) ->
              f.first_seen)
        ; Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) ->
              f.source.path)
        ; Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) ->
              f.source.sha256)
        ]
  in
  let source_invalidation_typ =
    Schema.obj "KeeperMemorySourceInvalidation"
      ~fields:
        [ Schema.field "sourcePath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_memory_source_current.invalidation) ->
              i.source_path)
        ; Schema.field "invalidatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_memory_source_current.invalidation) ->
              i.invalidated_at)
        ; Schema.field "reason"
            ~typ:(Schema.non_null source_invalidation_reason_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_memory_source_current.invalidation) ->
              i.reason)
        ]
  in
  let source_bound_absent_typ =
    Schema.obj "KeeperMemorySourceBoundAbsent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> false)
        ]
  in
  let source_bound_read_error_typ =
    Schema.obj "KeeperMemorySourceBoundReadError"
      ~fields:
        [ Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let source_bound_present_typ =
    Schema.obj "KeeperMemorySourceBoundPresent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_source_current.t) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) -> s.revision)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) -> s.updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null source_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) -> s.facts)
        ; Schema.field "invalidations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null source_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) ->
              s.invalidations)
        ]
  in
  let source_bound_branch_typ :
      (ctx, [ `KeeperMemorySourceBoundBranch ]) Schema.abstract_typ =
    Schema.union "KeeperMemorySourceBoundBranch"
  in
  let msb_as_absent =
    Schema.add_type source_bound_branch_typ source_bound_absent_typ
  in
  let msb_as_present =
    Schema.add_type source_bound_branch_typ source_bound_present_typ
  in
  let msb_as_read_error =
    Schema.add_type source_bound_branch_typ source_bound_read_error_typ
  in
  let search_history_typ =
    Schema.obj "KeeperMemorySearchHistory"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.search_history_coverage) -> c.Graphql_keeper_memory.shc_source)
        ; Schema.field "scope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.search_history_coverage) -> c.Graphql_keeper_memory.shc_scope)
        ; Schema.field "status"
            ~typ:(Schema.non_null search_history_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.search_history_coverage) -> c.Graphql_keeper_memory.shc_status)
        ; Schema.field "unreadableRows"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.search_history_coverage) ->
              c.Graphql_keeper_memory.shc_unreadable_rows)
        ; Schema.field "unlinkedSearches"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.search_history_coverage) ->
              c.Graphql_keeper_memory.shc_unlinked_searches)
        ]
  in
  let memory_facts_typ =
    Schema.obj "KeeperMemoryFacts"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) -> v.Graphql_keeper_memory.mf_keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) -> v.Graphql_keeper_memory.mf_dashboard_surface)
        ; Schema.field "ordinary"
            ~typ:(Schema.non_null ordinary_branch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) ->
              match v.Graphql_keeper_memory.mf_ordinary with
              | Graphql_keeper_memory.Mob_absent -> mob_as_absent ()
              | Graphql_keeper_memory.Mob_present p -> mob_as_present p
              | Graphql_keeper_memory.Mob_read_error msg -> mob_as_read_error msg)
        ; Schema.field "sourceBound"
            ~typ:(Schema.non_null source_bound_branch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) ->
              match v.Graphql_keeper_memory.mf_source_bound with
              | Graphql_keeper_memory.Msb_absent -> msb_as_absent ()
              | Graphql_keeper_memory.Msb_present p -> msb_as_present p
              | Graphql_keeper_memory.Msb_read_error msg -> msb_as_read_error msg)
        ; Schema.field "searchHistory"
            ~typ:(Schema.non_null search_history_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) -> v.Graphql_keeper_memory.mf_search_history)
        ; Schema.field "eventsUnreadableLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) ->
              v.Graphql_keeper_memory.mf_events_unreadable_lines)
        ; Schema.field "eventsReadError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_facts_view) -> v.Graphql_keeper_memory.mf_events_read_error)
        ]
  in
  (* --- Keeper Memory Journal & Activity types --- *)
  let memory_activity_kind_enum =
    Schema.enum "KeeperMemoryActivityKind"
      ~values:
        [ Schema.enum_value "CREATED" ~value:Keeper_memory_activity.Created
        ; Schema.enum_value "REOBSERVED"
            ~value:Keeper_memory_activity.Reobserved
        ; Schema.enum_value "REVISED" ~value:Keeper_memory_activity.Revised
        ; Schema.enum_value "ABSORBED" ~value:Keeper_memory_activity.Absorbed
        ; Schema.enum_value "RETRACTED" ~value:Keeper_memory_activity.Retracted
        ; Schema.enum_value "REMOVED" ~value:Keeper_memory_activity.Removed
        ; Schema.enum_value "INVALIDATED"
            ~value:Keeper_memory_activity.Invalidated
        ; Schema.enum_value "RELATION_UNAVAILABLE"
            ~value:Keeper_memory_activity.Relation_unavailable
        ]
  in
  let memory_snapshot_fact_typ =
    Schema.obj "KeeperMemorySnapshotFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              Keeper_memory_os_types.memory_id f)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.claim)
        ; Schema.field "category"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              Keeper_memory_os_types.category_to_string f.category)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.last_seen)
        ; Schema.field "originKind"
            ~typ:(Schema.non_null memory_fact_origin_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.origin.kind)
        ; Schema.field "originTraceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              f.origin.trace_id)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              inject_basis f.basis)
        ]
  in
  let journal_invalidation_typ =
    Schema.obj "KeeperMemoryJournalInvalidation"
      ~fields:
        [ Schema.field "fact"
            ~typ:(Schema.non_null memory_snapshot_fact_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.fact)
        ; Schema.field "missingPremiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.missing_premise_ids)
        ]
  in
  let journal_change_typ =
    Schema.obj "KeeperMemoryJournalChange"
      ~fields:
        [ Schema.field "added"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_snapshot_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) -> c.added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_snapshot_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) -> c.removed)
        ; Schema.field "retained"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) -> c.retained)
        ; Schema.field "invalidated"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) ->
              c.invalidated)
        ]
  in
  let journal_dropped_fact_typ =
    Schema.obj "KeeperMemoryDroppedFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Graphql_keeper_memory.journal_dropped_fact) -> d.Graphql_keeper_memory.jdf_memory_id)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Graphql_keeper_memory.journal_dropped_fact) -> d.Graphql_keeper_memory.jdf_reason)
        ]
  in
  let journal_committed_entry_typ =
    Schema.obj "KeeperMemoryJournalCommittedEntry"
      ~fields:
        [ Schema.field "structuralId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_committed_entry) -> e.Graphql_keeper_memory.jce_structural_id)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_keeper_memory.journal_committed_entry) -> true)
        ; Schema.field "outcome"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_keeper_memory.journal_committed_entry) -> "committed")
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_committed_entry) -> e.Graphql_keeper_memory.jce_recorded_at)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_committed_entry) -> e.Graphql_keeper_memory.jce_revision)
        ; Schema.field "source"
            ~typ:(Schema.non_null memory_update_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_committed_entry) -> e.Graphql_keeper_memory.jce_source)
        ; Schema.field "change"
            ~typ:(Schema.non_null journal_change_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_committed_entry) -> e.Graphql_keeper_memory.jce_change)
        ; Schema.field "dropped"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_dropped_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_committed_entry) -> e.Graphql_keeper_memory.jce_dropped)
        ]
  in
  let journal_undecodable_entry_typ =
    Schema.obj "KeeperMemoryJournalUndecodableEntry"
      ~fields:
        [ Schema.field "structuralId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_undecodable_entry) ->
              e.Graphql_keeper_memory.jue_structural_id)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_keeper_memory.journal_undecodable_entry) -> false)
        ; Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_undecodable_entry) -> e.Graphql_keeper_memory.jue_error)
        ]
  in
  let journal_entry_typ :
      (ctx, [ `KeeperMemoryJournalEntry ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryJournalEntry"
  in
  let je_as_committed =
    Schema.add_type journal_entry_typ journal_committed_entry_typ
  in
  let je_as_undecodable =
    Schema.add_type journal_entry_typ journal_undecodable_entry_typ
  in
  let memory_activity_fact_typ =
    Schema.obj "KeeperMemoryActivityFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_activity.fact) -> f.memory_id)
        ; Schema.field "claim"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_activity.fact) -> f.claim)
        ]
  in
  let memory_activity_event_typ =
    Schema.obj "KeeperMemoryActivityEvent"
      ~fields:
        [ Schema.field "identity"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.identity)
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.recorded_at)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.revision)
        ; Schema.field "kind"
            ~typ:(Schema.non_null memory_activity_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.kind)
        ; Schema.field "before"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_activity_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.before)
        ; Schema.field "after"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_activity_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.after)
        ; Schema.field "reason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.reason)
        ]
  in
  let memory_activity_typ =
    Schema.obj "KeeperMemoryActivity"
      ~fields:
        [ Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.limit)
        ; Schema.field "journalLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.journal_lines)
        ; Schema.field "events"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_activity_event_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.events)
        ; Schema.field "notes"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.notes)
        ]
  in
  let journal_snapshot_typ =
    Schema.obj "KeeperMemoryJournalSnapshot"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_keeper_memory.journal_snapshot_view) -> s.Graphql_keeper_memory.jsv_keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_keeper_memory.journal_snapshot_view) ->
              s.Graphql_keeper_memory.jsv_dashboard_surface)
        ; Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_keeper_memory.journal_snapshot_view) -> s.Graphql_keeper_memory.jsv_returned)
        ; Schema.field "undecodableLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_keeper_memory.journal_snapshot_view) ->
              s.Graphql_keeper_memory.jsv_undecodable_lines)
        ; Schema.field "entries"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_keeper_memory.journal_snapshot_view) ->
              List.map
                (function
                  | Graphql_keeper_memory.Je_committed e -> je_as_committed e
                  | Graphql_keeper_memory.Je_undecodable e -> je_as_undecodable e)
                s.Graphql_keeper_memory.jsv_entries)
        ; Schema.field "activity"
            ~typ:memory_activity_typ
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_keeper_memory.journal_snapshot_view) -> s.Graphql_keeper_memory.jsv_activity)
        ]
  in
  let journal_read_error_typ =
    Schema.obj "KeeperMemoryJournalReadError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_read_error_view) -> e.Graphql_keeper_memory.jre_keeper)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_keeper_memory.journal_read_error_view) -> e.Graphql_keeper_memory.jre_read_error)
        ]
  in
  let journal_result_typ :
      (ctx, [ `KeeperMemoryJournalResult ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryJournalResult"
  in
  let jr_as_snapshot =
    Schema.add_type journal_result_typ journal_snapshot_typ
  in
  let jr_as_read_error =
    Schema.add_type journal_result_typ journal_read_error_typ
  in
  (* --- Keeper Memory OS Internals types --- *)
  let compaction_stats_typ =
    Schema.obj "KeeperMemoryCompactionStats"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) -> c.Graphql_keeper_memory.cs_present)
        ; Schema.field "epochCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) -> c.Graphql_keeper_memory.cs_epoch_count)
        ; Schema.field "archivedTurnsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) ->
              c.Graphql_keeper_memory.cs_archived_turns_count)
        ; Schema.field "anchorBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) -> c.Graphql_keeper_memory.cs_anchor_bytes)
        ; Schema.field "latestEpochId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) -> c.Graphql_keeper_memory.cs_latest_epoch_id)
        ; Schema.field "coversThroughTurn"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) ->
              c.Graphql_keeper_memory.cs_covers_through_turn)
        ; Schema.field "archivedEpochsThrough"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) ->
              c.Graphql_keeper_memory.cs_archived_epochs_through)
        ; Schema.field "observationsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) ->
              c.Graphql_keeper_memory.cs_observations_count)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.compaction_stats_view) -> c.Graphql_keeper_memory.cs_read_error)
        ]
  in
  let canonical_turns_stats_typ =
    Schema.obj "KeeperMemoryCanonicalTurnsStats"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) -> c.Graphql_keeper_memory.cts_present)
        ; Schema.field "turnCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) -> c.Graphql_keeper_memory.cts_turn_count)
        ; Schema.field "latestTurnId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_latest_turn_id)
        ; Schema.field "latestRuntimeKind"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_latest_runtime_kind)
        ; Schema.field "latestRuntimeId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_latest_runtime_id)
        ; Schema.field "latestCreatedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_latest_created_at)
        ; Schema.field "compactionWatermarkSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_compaction_watermark_seq)
        ; Schema.field "compactionWatermarkEpoch"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_compaction_watermark_epoch)
        ; Schema.field "historyResetsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_history_resets_count)
        ; Schema.field "latestResetAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) ->
              c.Graphql_keeper_memory.cts_latest_reset_at)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_keeper_memory.canonical_turns_stats_view) -> c.Graphql_keeper_memory.cts_read_error)
        ]
  in
  let memory_digest_meta_typ =
    Schema.obj "KeeperMemoryDigestMeta"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) -> d.present)
        ; Schema.field "revision"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) -> d.revision)
        ; Schema.field "digestSha256"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) ->
              d.digest_sha256)
        ; Schema.field "bytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) -> d.bytes)
        ; Schema.field "factCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) ->
              d.fact_count)
        ; Schema.field "derivedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) ->
              d.derived_count)
        ]
  in
  let librarian_molt_typ =
    Schema.obj "KeeperMemoryLibrarianMolt"
      ~fields:
        [ Schema.field "writerKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_keeper_memory.librarian_molt_view) -> m.Graphql_keeper_memory.lm_writer_kind)
        ; Schema.field "writerState"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_keeper_memory.librarian_molt_view) -> m.Graphql_keeper_memory.lm_writer_state)
        ; Schema.field "pendingMoltJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_keeper_memory.librarian_molt_view) -> m.Graphql_keeper_memory.lm_pending_molt_json)
        ; Schema.field "pendingMoltCategories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_keeper_memory.librarian_molt_view) ->
              m.Graphql_keeper_memory.lm_pending_molt_categories)
        ; Schema.field "availableActs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_keeper_memory.librarian_molt_view) -> m.Graphql_keeper_memory.lm_available_acts)
        ]
  in
  let memory_os_internals_typ =
    Schema.obj "KeeperMemoryOsInternals"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_os_internals_view) -> v.Graphql_keeper_memory.moi_keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_os_internals_view) ->
              v.Graphql_keeper_memory.moi_dashboard_surface)
        ; Schema.field "compaction"
            ~typ:(Schema.non_null compaction_stats_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_os_internals_view) -> v.Graphql_keeper_memory.moi_compaction)
        ; Schema.field "canonicalTurns"
            ~typ:(Schema.non_null canonical_turns_stats_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_os_internals_view) ->
              v.Graphql_keeper_memory.moi_canonical_turns)
        ; Schema.field "memoryDigest"
            ~typ:(Schema.non_null memory_digest_meta_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_os_internals_view) ->
              v.Graphql_keeper_memory.moi_memory_digest)
        ; Schema.field "librarianMolt"
            ~typ:(Schema.non_null librarian_molt_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_keeper_memory.memory_os_internals_view) ->
              v.Graphql_keeper_memory.moi_librarian_molt)
        ]
  in
  (* --- Keeper Personal Memory types --- *)
  let personal_memory_account_typ =
    Schema.obj "KeeperPersonalMemoryAccount"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_personal_memory.personal_memory_account_view) -> a.Graphql_personal_memory.pma_kind)
        ; Schema.field "version"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_personal_memory.personal_memory_account_view) -> a.Graphql_personal_memory.pma_version)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_personal_memory.personal_memory_account_view) -> a.Graphql_personal_memory.pma_user_id)
        ]
  in
  let personal_memory_conversation_typ =
    Schema.obj "KeeperPersonalMemoryConversation"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_personal_memory.personal_memory_conversation_view) ->
              c.Graphql_personal_memory.pmc_kind)
        ; Schema.field "guildId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_personal_memory.personal_memory_conversation_view) ->
              c.Graphql_personal_memory.pmc_guild_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_personal_memory.personal_memory_conversation_view) ->
              c.Graphql_personal_memory.pmc_channel_id)
        ]
  in
  let personal_memory_fact_typ =
    Schema.obj "KeeperPersonalMemoryFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) -> f.Graphql_personal_memory.pmf_memory_id)
        ; Schema.field "account"
            ~typ:(Schema.non_null personal_memory_account_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) -> f.Graphql_personal_memory.pmf_account)
        ; Schema.field "accountName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) ->
              f.Graphql_personal_memory.pmf_account_name)
        ; Schema.field "conversation"
            ~typ:(Schema.non_null personal_memory_conversation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) ->
              f.Graphql_personal_memory.pmf_conversation)
        ; Schema.field "serverName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) ->
              f.Graphql_personal_memory.pmf_server_name)
        ; Schema.field "channelName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) ->
              f.Graphql_personal_memory.pmf_channel_name)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) -> f.Graphql_personal_memory.pmf_claim)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) -> f.Graphql_personal_memory.pmf_first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) -> f.Graphql_personal_memory.pmf_last_seen)
        ; Schema.field "evidenceMessageIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Graphql_personal_memory.personal_memory_fact_view) ->
              f.Graphql_personal_memory.pmf_evidence_message_ids)
        ]
  in
  let personal_memory_absent_typ =
    Schema.obj "KeeperPersonalMemoryAbsent"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (k : string) -> k)
        ; Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string) -> false)
        ]
  in
  let personal_memory_present_typ =
    Schema.obj "KeeperPersonalMemoryPresent"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_personal_memory.personal_memory_present_view) -> p.Graphql_personal_memory.pmp_keeper)
        ; Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_personal_memory.personal_memory_present_view) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_personal_memory.personal_memory_present_view) -> p.Graphql_personal_memory.pmp_revision)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null personal_memory_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_personal_memory.personal_memory_present_view) -> p.Graphql_personal_memory.pmp_facts)
        ]
  in
  let personal_memory_read_error_typ =
    Schema.obj "KeeperPersonalMemoryReadError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_personal_memory.personal_memory_read_error_view) ->
              e.Graphql_personal_memory.pmre_keeper)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Graphql_personal_memory.personal_memory_read_error_view) ->
              e.Graphql_personal_memory.pmre_read_error)
        ]
  in
  let personal_memory_result_typ :
      (ctx, [ `KeeperPersonalMemoryResult ]) Schema.abstract_typ =
    Schema.union "KeeperPersonalMemoryResult"
  in
  let pmr_as_absent =
    Schema.add_type personal_memory_result_typ personal_memory_absent_typ
  in
  let pmr_as_present =
    Schema.add_type personal_memory_result_typ personal_memory_present_typ
  in
  let pmr_as_read_error =
    Schema.add_type personal_memory_result_typ personal_memory_read_error_typ
  in
  (* --- Keeper Memory Health types --- *)
  let alert_severity_enum =
    Schema.enum "KeeperMemoryHealthAlertSeverity"
      ~values:
        [ Schema.enum_value "WARN"
            ~value:Keeper_memory_health_totals.Alert_warn
        ; Schema.enum_value "ERROR"
            ~value:Keeper_memory_health_totals.Alert_error
        ]
  in
  let facts_at_hour_typ =
    Schema.obj "KeeperMemoryFactsAtHour"
      ~fields:
        [ Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_journal_outcome.facts_at_hour) ->
              p.recorded_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_journal_outcome.facts_at_hour) ->
              p.facts)
        ]
  in
  let pass_changes_typ =
    Schema.obj "KeeperMemoryPassChanges"
      ~fields:
        [ Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_memory_health.pass_changes_view) -> p.Graphql_memory_health.pc_added)
        ; Schema.field "absorbed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_memory_health.pass_changes_view) -> p.Graphql_memory_health.pc_absorbed)
        ; Schema.field "superseded"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_memory_health.pass_changes_view) -> p.Graphql_memory_health.pc_superseded)
        ; Schema.field "dropped"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_memory_health.pass_changes_view) -> p.Graphql_memory_health.pc_dropped)
        ]
  in
  let changes_since_start_typ =
    Schema.obj "KeeperMemoryChangesSinceStart"
      ~fields:
        [ Schema.field "admission"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) -> c.Graphql_memory_health.css_admission)
        ; Schema.field "durable"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) -> c.Graphql_memory_health.css_durable)
        ; Schema.field "continuity"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) -> c.Graphql_memory_health.css_continuity)
        ; Schema.field "cleanup"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) -> c.Graphql_memory_health.css_cleanup)
        ; Schema.field "keeperWrite"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) -> c.Graphql_memory_health.css_keeper_write)
        ; Schema.field "keeperDelete"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) ->
              c.Graphql_memory_health.css_keeper_delete)
        ; Schema.field "operatorDelete"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_memory_health.changes_since_start_view) ->
              c.Graphql_memory_health.css_operator_delete)
        ]
  in
  let vision_error_reason_typ =
    Schema.obj "KeeperMemoryVisionErrorReason"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.vision_error_reason_view) -> r.Graphql_memory_health.ver_reason)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.vision_error_reason_view) -> r.Graphql_memory_health.ver_count)
        ]
  in
  let memory_health_alert_typ =
    Schema.obj "KeeperMemoryHealthAlert"
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_memory_health.memory_health_alert_view) -> a.Graphql_memory_health.mha_code)
        ; Schema.field "severity"
            ~typ:(Schema.non_null alert_severity_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_memory_health.memory_health_alert_view) -> a.Graphql_memory_health.mha_severity)
        ; Schema.field "target"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_memory_health.memory_health_alert_view) -> a.Graphql_memory_health.mha_target)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_memory_health.memory_health_alert_view) -> a.Graphql_memory_health.mha_label)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Graphql_memory_health.memory_health_alert_view) -> a.Graphql_memory_health.mha_message)
        ]
  in
  let memory_health_row_typ =
    Schema.obj "KeeperMemoryHealthRow"
      ~fields:
        [ Schema.field "keeperId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_keeper_id)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_revision)
        ; Schema.field "updatedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_facts)
        ; Schema.field "observedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_observed_facts)
        ; Schema.field "derivedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_derived_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_support_invalidations)
        ; Schema.field "snapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_snapshot_bytes)
        ; Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_removed)
        ; Schema.field "snapshotPresent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_snapshot_present)
        ; Schema.field "ageBins"
            ~typ:(Schema.list (Schema.non_null Schema.int))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_age_bins)
        ; Schema.field "factsByHour"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null facts_at_hour_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_facts_by_hour)
        ; Schema.field "changesSinceStart"
            ~typ:(Schema.non_null changes_since_start_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_changes_since_start)
        ; Schema.field "writerKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_writer_kind)
        ; Schema.field "writerJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_writer_json)
        ; Schema.field "librarianFailures"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_librarian_failures)
        ; Schema.field "visionIngestErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_vision_ingest_errors)
        ; Schema.field "visionIngestErrorReasons"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null vision_error_reason_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_vision_ingest_error_reasons)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_read_error)
        ; Schema.field "sourceRevision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_source_revision)
        ; Schema.field "sourceFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_source_facts)
        ; Schema.field "sourceInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_source_invalidations)
        ; Schema.field "sourceSnapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_source_snapshot_bytes)
        ; Schema.field "sourceSnapshotPresent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_source_snapshot_present)
        ; Schema.field "sourceReadError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) ->
              r.Graphql_memory_health.mhr_source_read_error)
        ; Schema.field "alerts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_health_alert_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_memory_health.memory_health_row_view) -> r.Graphql_memory_health.mhr_alerts)
        ]
  in
  let memory_health_totals_typ =
    Schema.obj "KeeperMemoryHealthTotals"
      ~fields:
        [ Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) -> t.facts)
        ; Schema.field "observedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.observed_facts)
        ; Schema.field "derivedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.derived_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.support_invalidations)
        ; Schema.field "snapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.snapshot_bytes)
        ; Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) -> t.added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) -> t.removed)
        ; Schema.field "sourceFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_facts)
        ; Schema.field "sourceInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_invalidations)
        ; Schema.field "sourceSnapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_snapshot_bytes)
        ; Schema.field "librarianFailures"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.librarian_failures)
        ; Schema.field "visionIngestErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.vision_ingest_errors)
        ; Schema.field "readErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.read_errors)
        ; Schema.field "sourceReadErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_read_errors)
        ]
  in
  let memory_health_alert_summary_typ =
    Schema.obj "KeeperMemoryHealthAlertSummary"
      ~fields:
        [ Schema.field "totalAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.total_alerts)
        ; Schema.field "warnAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.warn_alerts)
        ; Schema.field "errorAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.error_alerts)
        ; Schema.field "keepersWithAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.keepers_with_alerts)
        ; Schema.field "snapshotReadErrorKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.snapshot_read_error_keepers)
        ; Schema.field "sourceSnapshotReadErrorKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_snapshot_read_error_keepers)
        ; Schema.field "librarianStarvingKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.librarian_starving_keepers)
        ]
  in
  let memory_health_typ =
    Schema.obj "KeeperMemoryHealth"
      ~fields:
        [ Schema.field "schema"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_memory_health.memory_health_view) -> v.Graphql_memory_health.mh_schema)
        ; Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_memory_health.memory_health_view) -> v.Graphql_memory_health.mh_generated_at)
        ; Schema.field "keepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_health_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_memory_health.memory_health_view) -> v.Graphql_memory_health.mh_keepers)
        ; Schema.field "keeper"
            ~typ:memory_health_row_typ
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_memory_health.memory_health_view) -> v.Graphql_memory_health.mh_keeper)
        ; Schema.field "totals"
            ~typ:(Schema.non_null memory_health_totals_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_memory_health.memory_health_view) -> v.Graphql_memory_health.mh_totals)
        ; Schema.field "alertSummary"
            ~typ:(Schema.non_null memory_health_alert_summary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_memory_health.memory_health_view) -> v.Graphql_memory_health.mh_totals)
        ]
  in
  (* --- 7 Query fields --- *)
  [ Schema.io_field "dashboardLogs"
      ~typ:(Schema.non_null dashboard_logs_typ)
      ~args:
        Arg.
          [ Arg.arg "limit" ~typ:Arg.int
          ; Arg.arg "level" ~typ:Arg.string
          ; Arg.arg "module" ~typ:Arg.string
          ; Arg.arg "sinceSeq" ~typ:Arg.int
          ; Arg.arg "beforeSeq" ~typ:Arg.int
          ; Arg.arg "category" ~typ:(Arg.list (Arg.non_null Arg.string))
          ; Arg.arg "excludeCategory" ~typ:(Arg.list (Arg.non_null Arg.string))
          ; Arg.arg "installation" ~typ:Arg.string
          ]
      ~resolve:(fun info () limit level module_filter since_seq before_seq
                    category exclude_category installation ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"dashboardLogs" in
        Graphql_dashboard_logs.read_dashboard_logs ~config:auth.Graphql_keeper_read_access.config ~limit ~level ~module_filter
          ~since_seq ~before_seq ~category ~exclude_category ~installation)
  ; Schema.io_field "keeperSandboxLogs"
      ~typ:(Schema.non_null sandbox_logs_result_typ)
      ~args:
        Arg.
          [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "tail" ~typ:Arg.int
          ]
      ~resolve:(fun info () keeper tail ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperSandboxLogs"
        in
        let* outcome = Graphql_sandbox_logs.read_keeper_sandbox_logs ~auth ~keeper ~tail in
        match outcome with
        | Graphql_sandbox_logs.Slr_snapshot snap -> Ok (slr_as_snapshot snap)
        | Graphql_sandbox_logs.Slr_not_found nf -> Ok (slr_as_not_found nf)
        | Graphql_sandbox_logs.Slr_meta_read_failed mrf -> Ok (slr_as_meta_read_failed mrf)
        | Graphql_sandbox_logs.Slr_backend_failed bf -> Ok (slr_as_backend_failed bf))
  ; Schema.io_field "keeperMemoryFacts"
      ~typ:(Schema.non_null memory_facts_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryFacts"
        in
        let* () = Graphql_keeper_read_access.require_readable_keeper auth keeper in
        let view =
          Domain_pool_ref.submit_io_or_inline
            ~name:"Graphql_logs_and_keeper_memory.keeperMemoryFacts" (fun () ->
              Graphql_keeper_memory.read_keeper_memory_facts_inline ~config:auth.Graphql_keeper_read_access.config ~keeper)
        in
        Ok view)
  ; Schema.io_field "keeperMemoryJournal"
      ~typ:(Schema.non_null journal_result_typ)
      ~args:
        Arg.
          [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "limit" ~typ:Arg.int
          ; Arg.arg "includeActivity" ~typ:Arg.bool
          ]
      ~resolve:(fun info () keeper limit include_activity ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryJournal"
        in
        let* () = Graphql_keeper_read_access.require_readable_keeper auth keeper in
        let include_activity = Option.value ~default:false include_activity in
        match
          Graphql_keeper_memory.read_keeper_memory_journal ~config:auth.Graphql_keeper_read_access.config ~keeper ~limit
            ~include_activity
        with
        | Graphql_keeper_memory.Jr_snapshot snap -> Ok (jr_as_snapshot snap)
        | Graphql_keeper_memory.Jr_read_error err -> Ok (jr_as_read_error err))
  ; Schema.io_field "keeperMemoryOsInternals"
      ~typ:(Schema.non_null memory_os_internals_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryOsInternals"
        in
        let* () = Graphql_keeper_read_access.require_readable_keeper auth keeper in
        Ok (Graphql_keeper_memory.read_keeper_memory_os_internals ~config:auth.Graphql_keeper_read_access.config ~keeper))
  ; Schema.io_field "keeperPersonalMemory"
      ~typ:(Schema.non_null personal_memory_result_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperPersonalMemory"
        in
        let* () = Graphql_keeper_read_access.require_readable_keeper auth keeper in
        match Graphql_personal_memory.read_keeper_personal_memory ~auth ~keeper with
        | Graphql_personal_memory.Pmr_absent k -> Ok (pmr_as_absent k)
        | Graphql_personal_memory.Pmr_present p -> Ok (pmr_as_present p)
        | Graphql_personal_memory.Pmr_read_error e -> Ok (pmr_as_read_error e))
  ; Schema.io_field "keeperMemoryHealth"
      ~typ:(Schema.non_null memory_health_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:Arg.string ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryHealth"
        in
        Graphql_memory_health.read_keeper_memory_health ~auth ~keeper)
  ]

module For_testing = struct
  let with_server_memory_health_reader reader f =
    let prev = Atomic.exchange Graphql_memory_health.server_memory_health_reader_ref reader in
    Fun.protect
      ~finally:(fun () -> Atomic.set Graphql_memory_health.server_memory_health_reader_ref prev)
      f

  let with_sandbox_logs_reader reader f =
    let prev = Atomic.exchange Graphql_sandbox_logs.sandbox_logs_reader_ref reader in
    Fun.protect
      ~finally:(fun () -> Atomic.set Graphql_sandbox_logs.sandbox_logs_reader_ref prev)
      f
end
