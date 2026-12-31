module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* One Keeper's tool statistics over a window of recent hours. [health] is
   the freshness verdict of the store the numbers come from, and [staleReason]
   is null when the source is not stale. *)
let keeper_tool_stat_typ =
  Schema.obj "KeeperToolStat"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.name)
      ; Schema.field "callCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.call_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.success_count)
      ; Schema.field "failureCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.failure_count)
      ; Schema.field "deferredCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.deferred_count)
      ; Schema.field "unknownCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.unknown_count)
      ; Schema.field "avgDurationMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.avg_duration_ms)
      ; Schema.field "p95DurationMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.p95_duration_ms)
      ; Schema.field "maxDurationMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.max_duration_ms)
      ; Schema.field "lastUsedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory_tool_activity.tool_stat) -> t.last_used_at)
      ]

let keeper_tool_hourly_bucket_typ =
  Schema.obj "KeeperToolHourlyBucket"
    ~fields:
      [ Schema.field "hour"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory_tool_activity.hourly_bucket) -> b.hour)
      ; Schema.field "callCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory_tool_activity.hourly_bucket) -> b.call_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory_tool_activity.hourly_bucket) -> b.error_count)
      ; Schema.field "deferredCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory_tool_activity.hourly_bucket) -> b.deferred_count)
      ; Schema.field "unknownCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory_tool_activity.hourly_bucket) -> b.unknown_count)
      ]

let keeper_tool_stats_typ =
  Schema.obj "KeeperToolStats"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.keeper)
      ; Schema.field "windowHours"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.window_hours)
      ; Schema.field "totalEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.total_entries)
      ; Schema.field "health"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.health)
      ; Schema.field "staleReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) ->
            if String.equal s.stale_reason "" then None
            else Some s.stale_reason)
      ; Schema.field "tools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_stat_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.tools)
      ; Schema.field "timeline"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_hourly_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.timeline)
      ]

(* The recent turn records of one Keeper, as far as the fleet screen needs
   them to show how full the context is. *)
type keeper_turn_records =
  { keeper : string
  ; skipped_rows : int
  ; records : Turn_record.t list
  }

let runtime_usage_scope_name = function
  | Runtime_usage_scope.Per_request -> "PER_REQUEST"
  | Runtime_usage_scope.Turn_total -> "TURN_TOTAL"
  | Runtime_usage_scope.Conversation_cumulative -> "CONVERSATION_CUMULATIVE"
  | Runtime_usage_scope.Usage_scope_unavailable -> "UNAVAILABLE"

let turn_usage_scope_typ =
  Schema.enum "TurnUsageScope"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_usage_scope_name v) ~value:v)
         Runtime_usage_scope.all)

let turn_input_provenance_name = function
  | Turn_input_provenance.Measured_request -> "MEASURED_REQUEST"
  | Turn_input_provenance.Context_estimate -> "CONTEXT_ESTIMATE"
  | Turn_input_provenance.Agent_held_context -> "AGENT_HELD_CONTEXT"

let turn_input_provenance_typ =
  Schema.enum "TurnInputProvenance"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (turn_input_provenance_name v) ~value:v)
         Turn_input_provenance.all)

let keeper_turn_record_row_typ =
  Schema.obj "KeeperTurnRecordRow"
    ~fields:
      [ Schema.field "absoluteTurn"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.absolute_turn)
      ; Schema.field "inputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.usage.input_tokens)
      ; Schema.field "usageScope"
          ~typ:(Schema.non_null turn_usage_scope_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.usage.scope)
      ; Schema.field "inputProvenance"
          ~typ:turn_input_provenance_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.usage.input_provenance)
      ; Schema.field "contextWindow"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.context_window)
      ; Schema.field "providerContextWindow"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.provider_context_window)
      ]

let keeper_turn_records_typ =
  Schema.obj "KeeperTurnRecords"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_turn_records) -> t.keeper)
      ; Schema.field "skippedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_turn_records) -> t.skipped_rows)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_turn_record_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_turn_records) -> t.records)
      ]

(* The checkpoints one Keeper's trace holds. The route is an Admin read: a
   row carries the preview of the last message. No file path leaves the
   server; the sizes are enough for the screen. *)
type keeper_checkpoints =
  { keeper : string
  ; inventory : Keeper_checkpoint_inventory.t
  }

let checkpoint_source_kind_name = function
  | Keeper_checkpoint_inventory.Agent_core_current -> "AGENT_CORE_CURRENT"
  | Keeper_checkpoint_inventory.Agent_core_history -> "AGENT_CORE_HISTORY"

let checkpoint_source_kind_typ =
  Schema.enum "CheckpointSourceKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (checkpoint_source_kind_name v) ~value:v)
         Keeper_checkpoint_inventory.all_of_source_kind)

let checkpoint_status_name = function
  | Keeper_checkpoint_inventory.Available -> "AVAILABLE"
  | Keeper_checkpoint_inventory.Missing -> "MISSING"
  | Keeper_checkpoint_inventory.Unavailable -> "UNAVAILABLE"

let checkpoint_status_typ =
  Schema.enum "CheckpointStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (checkpoint_status_name v) ~value:v)
         Keeper_checkpoint_inventory.all_of_status)

let checkpoint_error_kind_name = function
  | Keeper_checkpoint_inventory.Kind_not_found -> "NOT_FOUND"
  | Keeper_checkpoint_inventory.Kind_superseded_version -> "SUPERSEDED_VERSION"
  | Keeper_checkpoint_inventory.Kind_store_error -> "STORE_ERROR"
  | Keeper_checkpoint_inventory.Kind_parse_error -> "PARSE_ERROR"
  | Keeper_checkpoint_inventory.Kind_io_error -> "IO_ERROR"
  | Keeper_checkpoint_inventory.Kind_agent_core_error -> "AGENT_CORE_ERROR"
  | Keeper_checkpoint_inventory.Kind_objects_invalid -> "OBJECTS_INVALID"

let checkpoint_error_kind_typ =
  Schema.enum "CheckpointErrorKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (checkpoint_error_kind_name v) ~value:v)
         Keeper_checkpoint_inventory.all_of_error_kind)

let checkpoint_size_bytes
    (stat : Keeper_checkpoint_inventory.file_stat option) =
  Option.map
    (fun (s : Keeper_checkpoint_inventory.file_stat) -> s.size_bytes)
    stat

let keeper_checkpoint_summary_typ =
  Schema.obj "KeeperCheckpointSummary"
    ~fields:
      [ Schema.field "snapshotId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.snapshot_id)
      ; Schema.field "sourceKind"
          ~typ:(Schema.non_null checkpoint_source_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.source_kind)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.created_at)
      ; Schema.field "messageCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.message_count)
      ; Schema.field "systemPromptPresent"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.system_prompt_present)
      ; Schema.field "latestPreview"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.latest_preview)
      ; Schema.field "sizeBytes"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            checkpoint_size_bytes s.file_stat)
      ]

let keeper_checkpoint_load_error_typ =
  Schema.obj "KeeperCheckpointLoadError"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null checkpoint_status_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ (e : Keeper_checkpoint_store.checkpoint_load_error) ->
            Keeper_checkpoint_inventory.status_of_error e)
      ; Schema.field "kind"
          ~typ:(Schema.non_null checkpoint_error_kind_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ (e : Keeper_checkpoint_store.checkpoint_load_error) ->
            Keeper_checkpoint_inventory.error_kind e)
      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:
            (fun _ (e : Keeper_checkpoint_store.checkpoint_load_error) ->
            Keeper_checkpoint_inventory.error_detail e)
      ]

let keeper_checkpoint_failure_typ =
  Schema.obj "KeeperCheckpointFailure"
    ~fields:
      [ Schema.field "snapshotId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_checkpoint_inventory.unreadable) ->
            f.snapshot_id)
      ; Schema.field "sizeBytes"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_checkpoint_inventory.unreadable) ->
            checkpoint_size_bytes f.file_stat)
      ; Schema.field "error"
          ~typ:(Schema.non_null keeper_checkpoint_load_error_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_checkpoint_inventory.unreadable) ->
            f.error)
      ]

(* An absent canonical is not an error to show: the Keeper has not saved a
   checkpoint yet, so [currentStatus] says MISSING and [currentError] stays
   null, as the route answers. *)
let current_checkpoint_error (inventory : Keeper_checkpoint_inventory.t) =
  match inventory.current with
  | Keeper_checkpoint_inventory.Current_available _ -> None
  | Keeper_checkpoint_inventory.Current_unavailable error -> (
      match Keeper_checkpoint_inventory.error_kind error with
      | Keeper_checkpoint_inventory.Kind_not_found -> None
      | Keeper_checkpoint_inventory.Kind_superseded_version
      | Keeper_checkpoint_inventory.Kind_store_error
      | Keeper_checkpoint_inventory.Kind_parse_error
      | Keeper_checkpoint_inventory.Kind_io_error
      | Keeper_checkpoint_inventory.Kind_agent_core_error
      | Keeper_checkpoint_inventory.Kind_objects_invalid -> Some error)

let keeper_checkpoints_typ =
  Schema.obj "KeeperCheckpoints"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) -> t.keeper)
      ; Schema.field "traceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            Keeper_id.Trace_id.to_string t.inventory.trace_id)
      ; Schema.field "currentStatus"
          ~typ:(Schema.non_null checkpoint_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            Keeper_checkpoint_inventory.current_status t.inventory.current)
      ; Schema.field "current"
          ~typ:keeper_checkpoint_summary_typ
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            match t.inventory.current with
            | Keeper_checkpoint_inventory.Current_available summary ->
                Some summary
            | Keeper_checkpoint_inventory.Current_unavailable _ -> None)
      ; Schema.field "currentError"
          ~typ:keeper_checkpoint_load_error_typ
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            current_checkpoint_error t.inventory)
      ; Schema.field "history"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_checkpoint_summary_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) -> t.inventory.history)
      ; Schema.field "historyErrors"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_checkpoint_failure_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            t.inventory.history_errors)
      ]

(* The window of one Keeper's newest metrics rows: the turn points and the
   counters of the TUI trace screen. *)
type keeper_metrics =
  { keeper : string
  ; metrics : Keeper_metrics_window.read
  }

let keeper_cycle_channel_name = function
  | Keeper_world_observation.Reactive -> "REACTIVE"
  | Keeper_world_observation.Scheduled_autonomous -> "SCHEDULED_AUTONOMOUS"

let keeper_cycle_channel_typ =
  Schema.enum "KeeperCycleChannel"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_cycle_channel_name v) ~value:v)
         [ Keeper_world_observation.Reactive
         ; Keeper_world_observation.Scheduled_autonomous
         ])

let keeper_metrics_point_typ =
  Schema.obj "KeeperMetricsPoint"
    ~fields:
      [ Schema.field "tsUnix"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.ts_unix)
      ; Schema.field "traceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.trace_id)
      ; Schema.field "channel"
          ~typ:(Schema.non_null keeper_cycle_channel_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.channel)
      ; Schema.field "latencyMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.latency_ms)
      ; Schema.field "costUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.cost_usd)
      ; Schema.field "workKind"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.work_kind)
      ; Schema.field "toolCallCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) ->
            p.tool_call_count)
      ; Schema.field "toolsUsed"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.tools_used)
      ; Schema.field "messageCount"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) ->
            p.message_count)
      ]

let keeper_metrics_tool_count_typ =
  Schema.obj "KeeperMetricsToolCount"
    ~fields:
      [ Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((tool, _) : string * int) -> tool)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, count) : string * int) -> count)
      ]

let keeper_metrics_summary_typ =
  Schema.obj "KeeperMetricsSummary"
    ~fields:
      [ Schema.field "samplePoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) -> s.sample_points)
      ; Schema.field "turnPoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) -> s.turn_points)
      ; Schema.field "heartbeatPoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) ->
            s.heartbeat_points)
      ; Schema.field "proactivePoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) ->
            s.proactive_points)
      ; Schema.field "toolCallCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) ->
            s.tool_call_count)
      ; Schema.field "topTools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_metrics_tool_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) -> s.top_tools)
      ]

let keeper_metrics_typ =
  Schema.obj "KeeperMetrics"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.keeper)
      ; Schema.field "summary"
          ~typ:(Schema.non_null keeper_metrics_summary_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.window.summary)
      ; Schema.field "series"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_metrics_point_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.window.series)
      ; Schema.field "scannedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.scanned_rows)
      ; Schema.field "skippedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.skipped_rows)
      ]

(* One Keeper's tool-call log as [Keeper_tool_call_view] reads it. A row's
   result is one enum: the record's execution disposition when it has one, its
   wire outcome otherwise. [inputJson] is the tool's arguments as JSON text:
   they have no schema of their own. *)
let keeper_tool_call_outcome_name = function
  | Keeper_tool_call_view.Succeeded -> "SUCCEEDED"
  | Keeper_tool_call_view.Deferred -> "DEFERRED"
  | Keeper_tool_call_view.Failed -> "FAILED"
  | Keeper_tool_call_view.Unsettled -> "UNSETTLED"
  | Keeper_tool_call_view.Malformed -> "MALFORMED"

let keeper_tool_call_outcome_typ =
  Schema.enum "KeeperToolCallOutcome"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_call_outcome_name v) ~value:v)
         Keeper_tool_call_view.all_of_outcome)

let keeper_tool_failure_class_name = function
  | Keeper_tool_call_view.Dependency_unavailable -> "DEPENDENCY_UNAVAILABLE"
  | Keeper_tool_call_view.Policy_rejection -> "POLICY_REJECTION"
  | Keeper_tool_call_view.Runtime_failure -> "RUNTIME_FAILURE"
  | Keeper_tool_call_view.Workflow_rejection -> "WORKFLOW_REJECTION"
  | Keeper_tool_call_view.Operator_cancelled -> "OPERATOR_CANCELLED"

let keeper_tool_failure_class_typ =
  Schema.enum "KeeperToolFailureClass"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_failure_class_name v) ~value:v)
         Keeper_tool_call_view.all_of_failure_class)

let keeper_tool_execution_mode_name = function
  | Keeper_tool_call_view.Concurrent -> "CONCURRENT"
  | Keeper_tool_call_view.Serial -> "SERIAL"

let keeper_tool_execution_mode_typ =
  Schema.enum "KeeperToolExecutionMode"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_execution_mode_name v) ~value:v)
         Keeper_tool_call_view.all_of_execution_mode)

let keeper_tool_call_line_range_typ =
  Schema.obj "KeeperToolCallLineRange"
    ~fields:
      [ Schema.field "startLine"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.line_range) -> r.start_line)
      ; Schema.field "endLine"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.line_range) -> r.end_line)
      ]

let keeper_tool_call_file_target_typ =
  Schema.obj "KeeperToolCallFileTarget"
    ~fields:
      [ Schema.field "path"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_view.file_target) -> t.path)
      ; Schema.field "lines" ~typ:keeper_tool_call_line_range_typ ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_view.file_target) -> t.lines)
      ]

let keeper_tool_call_record_kind_name = function
  | Keeper_tool_call_row.Tool_call -> "TOOL_CALL"
  | Keeper_tool_call_row.Lifecycle_event -> "LIFECYCLE_EVENT"

let keeper_tool_call_record_kind_typ =
  Schema.enum "KeeperToolCallRecordKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_call_record_kind_name v) ~value:v)
         Keeper_tool_call_row.[ Tool_call; Lifecycle_event ])

(* The reference a row holds when the result's text is stored elsewhere.
   [output] is then this reference as JSON text, which a tool can also print
   by itself: only this field says which it is. *)
let keeper_tool_call_stored_output_typ =
  Schema.obj "KeeperToolCallStoredOutput"
    ~fields:
      [ Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_output.artifact_ref) -> Agent_core_sha256.to_hex r.sha256)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_output.artifact_ref) -> r.bytes)
      ; Schema.field "mime"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_output.artifact_ref) -> r.mime)
      ; Schema.field "preview"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_output.artifact_ref) -> r.preview)
      ]

(* What a call that posted to Slack or Discord left behind. The service's own
   identifier of the message stays on the server. *)
let keeper_surface_post_typ, keeper_surface_post_value =
  let service_name = function
    | Keeper_surface_post_record.Slack -> "SLACK"
    | Keeper_surface_post_record.Discord -> "DISCORD"
  in
  let effect_name = function
    | Tool_result.Proven_pre_effect -> "PROVEN_PRE_EFFECT"
    | Tool_result.Proven_post_effect -> "PROVEN_POST_EFFECT"
    | Tool_result.Effect_outcome_unknown -> "EFFECT_OUTCOME_UNKNOWN"
  in
  let enum name ~name_of values =
    Schema.enum name
      ~values:(List.map (fun v -> Schema.enum_value (name_of v) ~value:v) values)
  in
  let typ = Schema.union "KeeperSurfacePost" in
  let sent =
    Schema.add_type typ
      (Schema.obj "KeeperSurfacePostSent"
         ~fields:
           [ Schema.field "service"
               ~typ:
                 (Schema.non_null
                    (enum "KeeperSurfacePostService" ~name_of:service_name
                       Keeper_surface_post_record.all_of_service))
               ~args:Arg.[]
               ~resolve:(fun _ (p : Keeper_surface_post_record.posted) -> p.service)
           ; Schema.field "hasReceipt"
               ~doc:"The service answered with an identifier of the message."
               ~typ:(Schema.non_null Schema.bool)
               ~args:Arg.[]
               ~resolve:(fun _ (p : Keeper_surface_post_record.posted) -> p.has_receipt)
           ; Schema.field "approvalRef"
               ~doc:"The digest of the one-shot approval that let this call through."
               ~typ:Schema.string
               ~args:Arg.[]
               ~resolve:(fun _ (p : Keeper_surface_post_record.posted) ->
                 Option.map Agent_core_sha256.to_hex p.approval_ref)
           ])
  in
  let failed =
    Schema.add_type typ
      (Schema.obj "KeeperSurfacePostFailed"
         ~fields:
           [ Schema.field "effect"
               ~doc:"Whether the message went out before the call failed."
               ~typ:
                 (Schema.non_null
                    (enum "KeeperSurfacePostFailureEffect" ~name_of:effect_name
                       Tool_result.
                         [ Proven_pre_effect; Proven_post_effect; Effect_outcome_unknown ]))
               ~args:Arg.[]
               ~resolve:(fun _ (effect_ : Tool_result.failure_effect_disposition) -> effect_)
           ])
  in
  ( typ
  , function
    | Keeper_surface_post_record.Posted post -> sent post
    | Keeper_surface_post_record.Failed effect_ -> failed effect_ )

let keeper_tool_call_typ =
  Schema.obj "KeeperToolCall"
    ~fields:
      [ Schema.field "ts"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.ts)
      ; Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.tool)
      ; Schema.field "executionId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.execution_id)
      ; Schema.field "toolUseId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.tool_use_id)
      ; Schema.field "turnKind" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.turn_kind)
      ; Schema.field "durationMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.duration_ms)
      ; Schema.field "outcome"
          ~typ:(Schema.non_null keeper_tool_call_outcome_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.outcome)
      ; Schema.field "failureClass" ~typ:keeper_tool_failure_class_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.failure_class)
      ; Schema.field "executionMode" ~typ:keeper_tool_execution_mode_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.execution_mode)
      ; Schema.field "batchIndex" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.batch_index)
      ; Schema.field "batchSize" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.batch_size)
      ; Schema.field "definitionSource" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.definition_source)
      ; Schema.field "inputJson"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.input_json)
      ; Schema.field "output"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.output)
      ; Schema.field "resultBytes" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.result_bytes)
      ; Schema.field "truncatedTo" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.truncated_to)
      ; Schema.field "fileTarget" ~typ:keeper_tool_call_file_target_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.file_target)
      ; Schema.field "recordKind"
          ~doc:"Only TOOL_CALL is a call. A LIFECYCLE_EVENT is a step inside one."
          ~typ:(Schema.non_null keeper_tool_call_record_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.record_kind)
      ; Schema.field "turnRef"
          ~doc:"The turn that made the call. Null when the record names none."
          ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) ->
            Option.map Ids.Turn_ref.to_string r.turn_ref)
      ; Schema.field "inputFingerprint"
          ~doc:"Two calls of one tool with the same value sent the same input."
          ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.input_fingerprint)
      ; Schema.field "taskId"
          ~doc:"The Task the turn held when it made the call."
          ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.task_id)
      ; Schema.field "model" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.model)
      ; Schema.field "storedOutput"
          ~doc:"The stored result output stands for. Null when output is the result's own text."
          ~typ:keeper_tool_call_stored_output_typ ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.stored_output)
      ; Schema.field "hasMcpView"
          ~doc:"The tool's own view of this result can be read from its execution."
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.has_mcp_view)
      ; Schema.field "surfacePost"
          ~doc:"What a call that posted to Slack or Discord left behind. Null for every other call, and when the record does not say."
          ~typ:keeper_surface_post_typ ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) ->
            Option.map keeper_surface_post_value r.surface_post)
      ]

(* [staleReason] is null when the source is not stale, as in
   [KeeperToolStats]. *)
let stale_reason_of (status : Keeper_tool_call_view.source_status) =
  if status.stale_reason = "" then None else Some status.stale_reason

let keeper_tool_calls_typ =
  Schema.obj "KeeperToolCalls"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.keeper)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.count)
      ; Schema.field "health"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.status.health)
      ; Schema.field "staleReason" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> stale_reason_of p.status)
      ; Schema.field "calls"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_call_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.rows)
      ]

let keeper_tool_call_window_typ =
  Schema.obj "KeeperToolCallWindow"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.keeper)
      ; Schema.field "from"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.from)
      ; Schema.field "until"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.until)
      ; Schema.field "truncated"
          ~doc:"More calls matched than limit. The oldest were left out."
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.truncated)
      ; Schema.field "ledgerFrom"
          ~doc:"The oldest call the ledger still holds for any Keeper. A window that starts before it may miss calls."
          ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.ledger_from)
      ; Schema.field "health"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.status.health)
      ; Schema.field "staleReason" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> stale_reason_of w.status)
      ; Schema.field "calls"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_call_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_tool_call_window.t) -> w.rows)
      ]

let keeper_turn_tool_calls_typ =
  Schema.obj "KeeperTurnToolCalls"
    ~fields:
      [ Schema.field "turnRef"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_window.turn) ->
            Ids.Turn_ref.to_string t.turn_ref)
      ; Schema.field "clockReversed"
          ~doc:"The turn closed before it opened by the log's clock, so calls may be missing."
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_window.turn) -> t.clock_reversed)
      ; Schema.field "window"
          ~typ:(Schema.non_null keeper_tool_call_window_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_window.turn) -> t.window)
      ]

(* The failed turns behind a Pulse chip (RFC #60658 §3.5). A cause's name is
   its stored label in capitals, so the enum and the decision row cannot
   drift apart. *)
let keeper_turn_failure_cause_typ =
  Schema.enum "KeeperTurnFailureCause"
    ~values:
      (List.map
         (fun cause ->
           Schema.enum_value
             (String.uppercase_ascii (Keeper_turn_failure_cause.to_wire cause))
             ~value:cause)
         Keeper_turn_failure_cause.all)

let keeper_failed_turn_typ =
  Schema.obj "KeeperFailedTurn"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.keeper_name)
      ; Schema.field "at"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.at)
      ; Schema.field "traceId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.trace_id)
      ; Schema.field "turnId" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.turn_id)
      ; Schema.field "cause"
          ~typ:(Schema.non_null keeper_turn_failure_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.cause)
      ; Schema.field "executedRuntimeId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.executed_runtime_id)
      ; Schema.field "error" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.error)
      ]

type keeper_failed_turns_answer = {
  failed_turns_window_start : float;
  failed_turns_rows : Keeper_failed_turns.row list;  (** Newest first. *)
  failed_turns_unreadable_rows : int;
  failed_turns_without_cause : int;
  failed_turns_pulse_failed : int;
  failed_turns_known_since : (string * float) list;
  failed_turns_hidden_keepers : int;
}

let keeper_failed_turns_known_since_typ =
  Schema.obj "KeeperFailedTurnsKnownSince"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (keeper, _) -> keeper)
      ; Schema.field "knownSince"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (_, known_since) -> known_since)
      ]

let keeper_failed_turns_typ =
  Schema.obj "KeeperFailedTurns"
    ~fields:
      [ Schema.field "windowStart"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_window_start)
      ; Schema.field "turns"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_failed_turn_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_rows)
      ; Schema.field "unreadableRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_unreadable_rows)
      ; Schema.field "failedRowsWithoutCause"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_without_cause)
      ; Schema.field "pulseFailedTurns"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_pulse_failed)
      ; Schema.field "knownSince"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_failed_turns_known_since_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_known_since)
      ; Schema.field "hiddenKeepers"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_hidden_keepers)
      ]

(* The requested Keepers the caller may read are read; the rest are counted
   in [hiddenKeepers], not dropped in silence. [pulseFailedTurns] is what the
   live Pulse counts as failed for the same Keepers, window and [now], so the
   rows and the counts compare with it at one moment; a Keeper with no pulse
   adds nothing, as its chip shows nothing. A decision log that exists but
   cannot be read fails the answer and names its Keeper: its failed turns are
   unknown, and an answer without them would read as fewer failures. *)
let read_keeper_failed_turns (live : Graphql_request_context.live_ctx) keepers =
  let readable, hidden =
    List.partition live.Graphql_request_context.sources.reads_keeper
      (List.sort_uniq String.compare keepers)
  in
  match
    List.find_opt (fun keeper -> not (Keeper_config.validate_name keeper)) readable
  with
  | Some invalid ->
      Error (Gql_field_error.Failed (Keeper_config.invalid_name_error invalid))
  | None ->
      let now = Time_compat.now () in
      let readings =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            List.map
              (fun keeper_name ->
                ( keeper_name
                , Keeper_failed_turns.read ~config:live.Graphql_request_context.workspace_config ~now
                    ~keeper_name ))
              readable)
      in
      let read, failed =
        List.partition_map
          (fun (keeper, reading) ->
            match reading with
            | Ok (r : Keeper_failed_turns.reading) -> Either.Left (keeper, r)
            | Error exn_class ->
                Either.Right
                  (Printf.sprintf "%s (%s)" keeper
                     (Keeper_memory_recall_exn_class.to_label exn_class)))
          readings
      in
      match failed with
      | _ :: _ ->
          Error
            (Gql_field_error.Failed
               ("decision log unreadable: " ^ String.concat ", " failed))
      | [] ->
          let sum f =
            List.fold_left (fun total (_, r) -> total + f r) 0 read
          in
          Ok
            {
              failed_turns_window_start = Keeper_failed_turns.window_start ~now;
              failed_turns_rows =
                List.concat_map (fun (_, (r : Keeper_failed_turns.reading)) -> r.rows) read
                |> List.stable_sort (fun (a : Keeper_failed_turns.row) b ->
                       Float.compare b.at a.at);
              failed_turns_unreadable_rows =
                sum (fun (r : Keeper_failed_turns.reading) -> r.unreadable_rows);
              failed_turns_without_cause =
                sum (fun (r : Keeper_failed_turns.reading) ->
                    r.failed_rows_without_cause);
              failed_turns_pulse_failed =
                List.fold_left
                  (fun total (keeper_name, _) ->
                    match
                      Keeper_turn_pulse.get
                        ~base_path:live.Graphql_request_context.workspace_config.base_path ~keeper_name
                    with
                    | Some pulse ->
                        total + Keeper_turn_pulse.failed_in_window ~now pulse
                    | None -> total)
                  0 read;
              failed_turns_known_since =
                List.map
                  (fun (keeper, (r : Keeper_failed_turns.reading)) ->
                    (keeper, r.known_since))
                  read;
              failed_turns_hidden_keepers = List.length hidden;
            }
