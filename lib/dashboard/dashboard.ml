(** MASC Dashboard - Operator-First Status Visualization

    Usage:
    - MCP: masc_dashboard
    - CLI: masc dashboard | watch -n 1 masc dashboard

    Information hierarchy (operator questions drive section order):
    1. ATTENTION REQUIRED — what needs my action right now?
    2. AGENTS — who is working, stuck, or idle?
    3. TOP TASKS — what are the important tasks?
    4. SWARM HEALTH — is the system healthy?
    5. RECENT ACTIVITY — what just happened?
    6. Footer — tempo and locks (one line)
*)

(* ===== Runtime-tunable parameters =====
   Values come from Runtime_params via Runtime_settings. Call these
   as thunks to pick up runtime updates without restart. *)

(** Maximum path length before truncation. *)
let max_path_length () = Runtime_params.get Runtime_settings.dashboard_max_path_length

(** Maximum message content length before truncation. *)
let max_message_length () = Runtime_params.get Runtime_settings.dashboard_max_message_length

(** Maximum pending tasks to show. *)
let max_pending_tasks () = Runtime_params.get Runtime_settings.dashboard_max_pending_tasks

(** Maximum recent messages to show. *)
let max_recent_messages () = Runtime_params.get Runtime_settings.dashboard_max_recent_messages

(** Minimum section border length. *)
let min_border_length () = Runtime_params.get Runtime_settings.dashboard_min_border_length

(* ===== Masc_domain ===== *)

(** Dashboard section *)
type section = Dashboard_section.t = {
  title: string;
  content: string list;
  empty_msg: string;
}

type view =
  | Full
  | Compact

let compact = Tool_flag.of_schema Tool_schemas_operator_surface.dashboard

(** Re-export shared types from Dashboard_labels to avoid breaking existing callers *)
type workspace_snapshot = Dashboard_labels.workspace_snapshot = {
  workspace_id: string;
  agents: Masc_domain.agent list;
  tasks: Masc_domain.task list;
  messages: Masc_domain.message list;
  locks: int;
}

(** Format a section *)
let format_section section = Dashboard_section.format ~min_border_length:(min_border_length ()) section

(** Delegate to Dashboard_labels (canonical implementation) *)
let parse_iso_timestamp = Dashboard_labels.parse_iso_timestamp
let format_elapsed = Dashboard_labels.format_elapsed

let format_librarian_status ~config_state ~failures_since_start =
  let config_label =
    match
      (config_state : Env_config.KeeperMemoryOs.librarian_config_state)
    with
    | Enabled -> "ON"
    | Disabled -> "OFF"
    | Invalid -> "INVALID"
  in
  Printf.sprintf
    "%s | LIBRARIAN-FAILURES-SINCE-START: %d"
    config_label
    failures_since_start
;;

let truncate_message (msg : string) : string =
  let limit = max_message_length () in
  String_util.utf8_safe ~max_bytes:limit ~suffix:"..." msg
  |> String_util.to_string

let agent_lines now (agents : Masc_domain.agent list) =
  List.map (fun (agent : Masc_domain.agent) ->
    let status_str = Masc_domain.agent_status_to_string agent.status in
    let elapsed_str = format_elapsed now agent.last_seen agent.last_seen in
    Printf.sprintf "[%s] %s (%s)" status_str agent.name elapsed_str
  ) agents

module Status = Masc_domain.Task_status_tag
module Counts = Map.Make (struct
  type t = Status.t
  let compare = Stdlib.compare
end)

let task_label tag =
  if Status.equal tag Status.Todo then "pending"
  else String.map (function '_' -> ' ' | c -> c) (Status.to_string tag)

let task_counts tasks =
  List.fold_left (fun counts (task : Masc_domain.task) ->
    let tag = Masc_domain.task_status_tag task.task_status in
    Counts.update tag (function None -> Some 1 | Some n -> Some (n + 1)) counts)
    Counts.empty tasks

let status_count counts tag = Option.value ~default:0 (Counts.find_opt tag counts)

let compact_tasks counts =
  List.map (fun tag -> Printf.sprintf "%d %s" (status_count counts tag) (task_label tag))
    Status.all |> String.concat " / "

(* The compact view never needs an assignment row, a title or a pending list. *)
let task_rows tasks =
  let limit = max 0 (max_pending_tasks ()) in
  let add (active, pending, count as rows) (task : Masc_domain.task) =
    match task.task_status with
    | Masc_domain.Claimed { assignee; _ }
    | Masc_domain.InProgress { assignee; _ }
    | Masc_domain.AwaitingVerification { assignee; _ } ->
        let label = task_label (Masc_domain.task_status_tag task.task_status) in
        let row = Printf.sprintf "[P%d] %s (@%s, %s)" task.priority task.title assignee label in
        row :: active, pending, count
    | Masc_domain.Todo ->
        let pending =
          if count >= limit then pending
          else Printf.sprintf "[P%d] %s (%s)" task.priority task.title (task_label Status.Todo) :: pending
        in
        active, pending, count + 1
    | Masc_domain.Done _ | Masc_domain.Cancelled _ -> rows
  in
  let active, pending, count = List.fold_left add ([], [], 0) tasks in
  List.rev_append active (List.rev pending), max 0 (count - limit)

let cap_task_rows ?max_rows ~pending_more rows =
  (Dashboard_section.tasks ?max_rows ~pending_more rows).content

let message_lines (messages : Masc_domain.message list) =
  List.map (fun (message : Masc_domain.message) ->
    Printf.sprintf "%s: %s" message.from_agent (truncate_message message.content)
  ) messages

let locks_summary (config : Workspace_utils.config) ~now =
  match config.backend with
  | Workspace_utils.Memory _ -> "not tracked (in memory)"
  | Workspace_utils.FileSystem store ->
      match Backend.FileSystem.observe_leases store ~now with
      | Error _ -> "unavailable"
      | Ok { held; expired; malformed } ->
          Printf.sprintf "%d held / %d expired / %d malformed (stored records)"
            held expired malformed

let active_workspace_id = "workspace"

type task_summary =
  { tasks : Masc_domain.task list
  ; counts : int Counts.t
  }

type backlog =
  | Primary of task_summary
  | Recovered of int * task_summary
  | Unavailable
  | Uninitialized

let summarize_tasks = function
  | Error _ -> Unavailable
  | Ok { Workspace_backlog.observed_backlog; recovered_from } ->
      let tasks = observed_backlog.tasks in
      let summary = { tasks; counts = task_counts tasks } in
      match recovered_from with
      | None -> Primary summary
      | Some _ -> Recovered (observed_backlog.version, summary)

let recovery_label version = Printf.sprintf "recovery snapshot r%d" version

let task_evidence config : backlog -> Dashboard_attention.task_evidence = function
  | Primary { tasks; counts } ->
      Current { pending_count = status_count counts Status.Todo
              ; operator_tasks = Operator_task_attention.project ~config tasks }
  | Recovered (version, _) ->
      Incomplete (Printf.sprintf "Tasks from %s. Assignments may be stale." (recovery_label version))
  | Unavailable -> Incomplete "Tasks unavailable. The backlog and its recovery copy could not be read."
  | Uninitialized -> Incomplete "Tasks unavailable. Workspace is not initialized."

let compact_backlog = function
  | Primary { tasks; counts } ->
      Printf.sprintf "%d tasks" (List.length tasks), compact_tasks counts
  | Recovered (version, { tasks; counts }) ->
      let source = recovery_label version in
      Printf.sprintf "%d tasks (%s)" (List.length tasks) source,
      Printf.sprintf "%s (%s)" (compact_tasks counts) source
  | Unavailable -> "tasks unavailable", "unavailable"
  | Uninitialized -> "workspace not initialized", "unavailable"

type work =
  { roster : Dashboard_labels.roster
  ; backlog : backlog
  ; agent_count : int
  ; incomplete_roster : bool
  ; attention : Dashboard_attention.attention_item list
  }

let observe_work ?message_limit config ~now =
  let rows, failures, backlog, messages =
    match Workspace.observe_overview ?message_limit config with
    | Workspace_absent failures -> [], failures, Uninitialized, []
    | Workspace_observed { agent_sources; roster_failures; backlog; recent_messages } ->
        agent_sources, roster_failures, summarize_tasks backlog, recent_messages
  in
  let roster = Dashboard_labels.roster ~now rows in
  let incomplete_roster = failures <> [] in
  let attention =
    Dashboard_attention.collect_work ~roster ~incomplete_roster ~tasks:(task_evidence config backlog)
  in
  { roster; backlog; agent_count = List.length rows; incomplete_roster; attention }, messages

let agents_section now (agents : Masc_domain.agent list) : section =
  let content = agent_lines now agents in
  { title = "Agents"; content; empty_msg = "(no agents)" }

let tasks_section tasks =
  let rows, pending_more = task_rows tasks in
  Dashboard_section.tasks ~pending_more rows

let messages_section (messages : Masc_domain.message list) : section =
  let content = message_lines messages in
  { title = "Recent Messages"; content; empty_msg = "(no messages)" }

let agents_grouped_section (roster : Dashboard_labels.roster) : section =
  let row ({ agent; elapsed_s } : Dashboard_labels.observation) =
    let elapsed = Dashboard_labels.elapsed_label ~fallback:"unknown" elapsed_s in
    let task = Option.fold ~none:"(unassigned)" ~some:truncate_message agent.current_task in
    Printf.sprintf "  %-20s %-10s %s" agent.name elapsed task
  in
  let group label render = function
    | [] -> []
    | rows -> (label ^ ":") :: List.map render rows
  in
  let content =
    group "Working" row roster.working
    @ group "Stuck" row roster.stuck
    @ group "Idle" row roster.idle
    @ group "Offline" row roster.offline
    @ group "Listed without a liveness record" (fun name -> "  " ^ name) roster.listed
  in
  { title = "Agents"; content; empty_msg = "(no agents)" }

(** Format elapsed seconds from a Unix timestamp to now. *)
let format_elapsed_float now ts =
  let elapsed = now -. ts in
  if Stdlib.Float.compare elapsed 0.0 < 0 then "0s"
  else if Stdlib.Float.compare elapsed 60.0 < 0 then Printf.sprintf "%.0fs" elapsed
  else if Stdlib.Float.compare elapsed Masc_time_constants.hour < 0 then Printf.sprintf "%.0fm" (elapsed /. 60.0)
  else Printf.sprintf "%.1fh" (elapsed /. Masc_time_constants.hour)

(** [tool_failure_total] is the single source of truth for the "tool errors"
    count shown by both dashboard renderings. [generate] (Keepers section
    title) and [generate_compact] (TOOL-ERR suffix) must aggregate the same
    metric set, otherwise the two views disagree on the same store. *)
let tool_failure_total () =
  List.fold_left
    (fun acc metric ->
      acc
      + (Otel_metric_store.metric_total Keeper_metrics.(to_string metric) |> int_of_float))
    0
    [
      ToolSelectionFailures;
      TaskLoadFailures;
      ReconcileFailures;
      DecisionAuditFlushFailures;
      WorkspaceInitFailures;
      PresenceSyncFailures;
      CycleExceptions;
      SnapshotWriteFailures;
      SseBroadcastFailures;
      WorkspaceHeartbeatFailures;
      TurnMetricsSnapshotFailures;
      Agent_coreExecutionErrors;
      (* MemoryOsLibrarianFailures is intentionally excluded: librarian
         failures are not tool errors and are surfaced separately in the
         LIBRARIAN header segment (LIBRARIAN-FAILURES-SINCE-START). *)
      MemoryActivityEmitFailures;
      SupervisorSweepFailures;
      TomlReconcileSweepFailures;
      ToolUsageFlushFailures;
      TurnTimeoutCommitted;
      TurnErrorAfterTools;
      TurnCleanupFailures;
      CleanupTrackingFailures;
      RuntimeSyncFailures;
      LocalDiscoveryFailures;
      ThinkingPersistFailures;
      CheckpointFailures;
      TurnBoundaryFailures;
      TurnLogAppendFailures;
      TurnLogOpenCloseFailures;
      HistoryFragmentFailures;
      WriteMetaCycleFailures;
      MetricsSseFailures;
      DispatchEventFailures;
      SessionCleanupFailures;
      ChatStoreFailures;
      ObservationQueryFailures;
      ToolUseFailure;
      ConfigEnvParseFailures;
      ReceiptUnmappedDisposition;
      PostTurnWireinFailures;
      MetaReadFailures;
      ApprovalQueueFailures;
      ProfileLoadFailures;
      FsFailures;
      CrashPersistenceFailures;
      KeepaliveSignalFailures;
      MetaJsonFailures;
      ToolsAgent_coreFailures;
      TurnUpUpdateFailures;
      ExecutionReceiptFailures;
      ToolExecuteFailures;
    ]

(** Keepers section: real-time FSM phase from Keeper_registry.
    Reads registry snapshot each render — no dashboard-side cache. *)
let keepers_section_for ?base_path now : section =
  let entries = Keeper_registry.all ?base_path () in
  let sorted =
    List.sort (fun (a : Keeper_registry.registry_entry) b ->
      String.compare a.name b.name) entries
  in
  let format_entry (e : Keeper_registry.registry_entry) =
    let phase_str = Keeper_state_machine.phase_to_string e.phase in
    (* The row's age is [started_at] to now, whatever the phase. *)
    let since = format_elapsed_float now e.started_at in
    let last_info =
      match e.last_error with
      | Some err ->
        Printf.sprintf " | err=%s" (truncate_message err)
      | None -> ""
    in
    Printf.sprintf "%s: %s | seq=%d | since=%s%s"
      e.name phase_str e.transition_seq since last_info
  in
  let content = List.map format_entry sorted in
  let guard_violations =
    Otel_metric_store.metric_total Otel_metric_store.metric_fsm_guard_violation |> int_of_float
  in
  let write_meta_failures =
    Otel_metric_store.metric_total Keeper_metrics.(to_string WriteMetaFailures) |> int_of_float
  in
  let tool_failures = tool_failure_total () in
  let title =
    match guard_violations, write_meta_failures, tool_failures with
    | 0, 0, 0 -> "Keepers"
    | gv, 0, 0 -> Printf.sprintf "Keepers (guard violations: %d)" gv
    | 0, wm, 0 -> Printf.sprintf "Keepers (meta write errors: %d)" wm
    | 0, 0, tf -> Printf.sprintf "Keepers (tool errors: %d)" tf
    | gv, wm, 0 ->
        Printf.sprintf "Keepers (guard violations: %d, meta write errors: %d)" gv wm
    | gv, 0, tf ->
        Printf.sprintf "Keepers (guard violations: %d, tool errors: %d)" gv tf
    | 0, wm, tf ->
        Printf.sprintf "Keepers (meta write errors: %d, tool errors: %d)" wm tf
    | gv, wm, tf ->
        Printf.sprintf "Keepers (guard violations: %d, meta write errors: %d, tool errors: %d)" gv wm tf
  in
  { title; content; empty_msg = "(no keepers registered)" }

let keepers_section now = keepers_section_for now

(** Attention section: items requiring operator action *)
let attention_section items : section =
  let content = Dashboard_attention.format_items items in
  { title = "Attention Required"; content; empty_msg = "No action needed" }

(* An arbitrary callback does not promise monotonic output lengths.
   [generate] knows the section boundaries and budgets the bytes directly. *)
let render_within ~limit ~row_count render =
  let rec fit shown =
    let text = render (Some shown) in
    if shown <= 0 || String.length text <= limit then text else fit (shown - 1)
  in
  let full = render None in
  if String.length full <= limit then full else fit (if row_count <= 0 then 0 else row_count - 1)

let generate ?max_bytes (config : Workspace_utils.config) : string =
  let now = Time_compat.now () in
  let timestamp =
    let tm = Unix.localtime now in
    Printf.sprintf "%04d-%02d-%02d %02d:%02d:%02d"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let work, messages = observe_work ~message_limit:(max_recent_messages ()) config ~now in
  let workspace_id = active_workspace_id in
  let header =
    Printf.sprintf
      "========================================\n   MASC Dashboard   %s\n   Workspace: %s | %d agents\n========================================"
      timestamp
      workspace_id
      work.agent_count
  in
  (* Operator-first section order: attention, agents, keepers, tasks,
     messages. Tasks is built apart so that its rows can be cut to a size. *)
  let before_tasks =
    List.map format_section
      [
        attention_section work.attention;
        agents_grouped_section work.roster;
        keepers_section_for ~base_path:config.base_path now;
      ]
  in
  let after_tasks = [ format_section (messages_section messages) ] in
  let task_row_list, pending_more, empty_tasks =
    match work.backlog with
    | Primary { tasks; _ } | Recovered (_, { tasks; _ }) ->
        let rows, more = task_rows tasks in
        rows, more, None
    | Unavailable | Uninitialized -> [], 0, Some "(unavailable)"
  in
  let tempo = Tempo.get_tempo () in
  let footer =
    Printf.sprintf "-- Tempo: %.0fs | Locks: %s"
      tempo.Tempo.current_interval_s (locks_summary config ~now)
  in
  Dashboard_section.render_with_tasks ~min_border_length:(min_border_length ())
    ?max_bytes ?empty_tasks ~before:(header :: before_tasks) ~after:(after_tasks @ [footer])
    ~pending_more task_row_list

let generate_compact (config : Workspace_utils.config) : string =
  let now = Time_compat.now () in
  let work, _ = observe_work config ~now in
  let workspace_id = active_workspace_id in
  let agents = work.roster in
  let total, breakdown = compact_backlog work.backlog in
  let coverage = if work.incomplete_roster then " (partial)" else "" in
  (* Keeper phase summary *)
  let keeper_entries = Keeper_registry.all ~base_path:config.base_path () in
  let keeper_by_phase phase =
    List_util.count_if
      (fun (e : Keeper_registry.registry_entry) -> (=) e.phase phase)
      keeper_entries
  in
  let k_running = keeper_by_phase Running in
  let k_other = List.length keeper_entries - k_running in
  (* Attention *)
  let attention_line = Dashboard_attention.compact_summary work.attention in
  String.concat "\n"
    [
      Printf.sprintf "MASC [%s workspace] %d agents / %s" workspace_id work.agent_count total;
      Printf.sprintf "ATTENTION: %s" attention_line;
      Printf.sprintf "AGENTS%s: %d working / %d idle / %d stuck / %d listed without liveness | TASKS: %s" coverage
        (List.length agents.working) (List.length agents.idle) (List.length agents.stuck)
        (List.length agents.listed) breakdown;
      let guard_violations =
        Otel_metric_store.metric_total Otel_metric_store.metric_fsm_guard_violation |> int_of_float
      in
      let write_meta_failures =
        Otel_metric_store.metric_total Keeper_metrics.(to_string WriteMetaFailures) |> int_of_float
      in
      let tool_failures = tool_failure_total () in
      let tool_suffix =
        if tool_failures > 0
        then Printf.sprintf " | TOOL-ERR: %d" tool_failures
        else ""
      in
      let librarian_config_state =
        Env_config.KeeperMemoryOs.librarian_config_state ()
      in
      let librarian_failures_since_start =
        Otel_metric_store.metric_total Keeper_metrics.(to_string MemoryOsLibrarianFailures) |> int_of_float
      in
      let librarian_status =
        format_librarian_status
          ~config_state:librarian_config_state
          ~failures_since_start:librarian_failures_since_start
      in
      Printf.sprintf
        "KEEPERS: %d running / %d other | LIBRARIAN: %s | GUARD: %d | \
         META-WRITE-ERR: %d%s"
        k_running
        k_other
        librarian_status
        guard_violations
        write_meta_failures
        tool_suffix;
    ]

let () =
  Tool_misc.register_dashboard_handler (fun ~tool_name:tool_name_arg ~start_time ctx args ->
    let open Tool_result in
    match Tool_flag.read compact args with
    | Error message ->
        make_err ~tool_name:tool_name_arg ~class_:Policy_rejection ~start_time message
    | Ok is_compact ->
        let view = if is_compact then Compact else Full in
        let output =
          match view with
          | Compact -> generate_compact ctx.config
          | Full -> generate ~max_bytes:Common.max_tool_result_wire_bytes ctx.config
        in
        make_ok ~tool_name:tool_name_arg ~start_time ~data:(`String output) ()
  )


let force_link = ()
