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
type section = {
  title: string;
  content: string list;
  empty_msg: string;
}

(* What [masc_dashboard] takes: one optional boolean. The parameter name and
   its default are declared a second time in config/tools/masc_dashboard.toml,
   which is what the model reads; test_tools_coverage checks that file against
   [compact_argument] and [default_view]. *)
type view =
  | Full
  | Compact

let compact_argument = "compact"
let default_view = Full

let view_of_compact = function
  | true -> Compact
  | false -> Full

type argument_error =
  | Arguments_not_an_object
  | Undeclared_arguments of string list
  | Compact_not_a_boolean

let view_of_arguments : Yojson.Safe.t -> (view, argument_error) result = function
  | `Assoc fields ->
    let undeclared =
      List.filter_map
        (fun (name, _) -> if String.equal name compact_argument then None else Some name)
        fields
    in
    (match undeclared, List.assoc_opt compact_argument fields with
     | _ :: _, _ -> Error (Undeclared_arguments undeclared)
     | [], None -> Ok default_view
     | [], Some (`Bool compact) -> Ok (view_of_compact compact)
     | [], Some _ -> Error Compact_not_a_boolean)
  | _ -> Error Arguments_not_an_object

let argument_error_message ~tool_name = function
  | Arguments_not_an_object -> Printf.sprintf "%s arguments must be an object" tool_name
  | Undeclared_arguments names ->
    Printf.sprintf
      "%s does not accept arguments: %s (accepted: %s)"
      tool_name
      (String.concat ", " names)
      compact_argument
  | Compact_not_a_boolean ->
    Printf.sprintf "%s: %s must be true or false" tool_name compact_argument

(** Re-export shared types from Dashboard_labels to avoid breaking existing callers *)
type workspace_snapshot = Dashboard_labels.workspace_snapshot = {
  workspace_id: string;
  agents: Masc_domain.agent list;
  tasks: Masc_domain.task list;
  messages: Masc_domain.message list;
  locks: int;
}

(** Format a section *)
let format_section (s : section) : string =
  let header = Printf.sprintf "== %s ==" s.title in
  let border_len = max (min_border_length ()) (String.length header + 4) in
  let top_border = header ^ String.make (border_len - String.length header) '=' in
  let bottom_border = String.make border_len '-' in
  let content =
    if Stdlib.List.length s.content = 0 then
      [Printf.sprintf "  %s" s.empty_msg]
    else
      List.map (fun line ->
        Printf.sprintf "  %s" line
      ) s.content
  in
  String.concat "\n" ([top_border] @ content @ [bottom_border])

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

(* Rows past [max_rows] collapse into one line that counts them together with
   the pending tasks the pending cap already left out. *)
let cap_task_rows ?max_rows ~pending_more rows =
  let hidden_pending = max 0 pending_more in
  match Option.map (max 0) max_rows with
  | Some limit when limit < List.length rows ->
      let shown = List.filteri (fun index _ -> index < limit) rows in
      shown
      @ [Printf.sprintf "   ... +%d more not shown" (List.length rows - limit + hidden_pending)]
  | Some _ | None ->
      if hidden_pending > 0 then
        rows @ [Printf.sprintf "   ... +%d more pending" hidden_pending]
      else
        rows

let task_lines (tasks : Masc_domain.task list) =
  let (rows, pending_more) = task_rows tasks in
  cap_task_rows ~pending_more rows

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

type work =
  { roster : Dashboard_labels.roster
  ; tasks : Masc_domain.task list
  ; counts : int Counts.t
  ; agent_count : int
  ; incomplete_roster : bool
  ; attention : Dashboard_attention.attention_item list
  }

let observe_work config ~now =
  let rows, failures = Workspace.get_active_agent_sources_observed config in
  let roster = Dashboard_labels.roster ~now rows in
  let tasks = Workspace.get_tasks_safe config in
  let counts = task_counts tasks in
  let incomplete_roster = failures <> [] in
  let operator_tasks = Operator_task_attention.project ~config tasks in
  let attention =
    Dashboard_attention.collect_work ~roster ~incomplete_roster
      ~pending_count:(status_count counts Status.Todo) ~operator_tasks
  in
  { roster; tasks; counts; agent_count = List.length rows; incomplete_roster; attention }

let agents_section now (agents : Masc_domain.agent list) : section =
  let content = agent_lines now agents in
  { title = "Agents"; content; empty_msg = "(no agents)" }

let tasks_section (tasks : Masc_domain.task list) : section =
  let content = task_lines tasks in
  { title = "Tasks"; content; empty_msg = "(no tasks)" }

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

(* [render max_rows] is the whole text with the Tasks section cut to
   [max_rows] rows. The full text is returned when it fits [limit]; otherwise
   the text with the most rows that fits, or with none when even that is over.
   Tasks is the longest section and the only one that grows with the backlog,
   so it gives up rows first and the other sections stay whole. *)
let render_within ~limit ~row_count render =
  let rec fit shown =
    let text = render (Some shown) in
    if shown <= 0 || String.length text <= limit then text else fit (shown - 1)
  in
  let full = render None in
  if String.length full <= limit then full else fit (row_count - 1)

let generate ?max_bytes (config : Workspace_utils.config) : string =
  let now = Time_compat.now () in
  let timestamp =
    let tm = Unix.localtime now in
    Printf.sprintf "%04d-%02d-%02d %02d:%02d:%02d"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let work = observe_work config ~now in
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
  let after_tasks =
    let messages =
      Workspace.get_messages_raw config ~since_seq:0 ~limit:(max_recent_messages ())
    in
    [ format_section (messages_section messages) ]
  in
  let (task_row_list, pending_more) = task_rows work.tasks in
  let tasks_text max_rows =
    format_section
      { title = "Tasks";
        content = cap_task_rows ?max_rows ~pending_more task_row_list;
        empty_msg = "(no tasks)" }
  in
  let tempo = Tempo.get_tempo () in
  let footer =
    Printf.sprintf "-- Tempo: %.0fs | Locks: %s"
      tempo.Tempo.current_interval_s (locks_summary config ~now)
  in
  let render max_rows =
    String.concat "\n\n"
      ([header] @ before_tasks @ [tasks_text max_rows] @ after_tasks @ [footer])
  in
  match max_bytes with
  | None -> render None
  | Some limit -> render_within ~limit ~row_count:(List.length task_row_list) render

let generate_compact (config : Workspace_utils.config) : string =
  let now = Time_compat.now () in
  let work = observe_work config ~now in
  let workspace_id = active_workspace_id in
  let agents = work.roster in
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
      Printf.sprintf "MASC [%s workspace] %d agents / %d tasks"
        workspace_id work.agent_count (List.length work.tasks);
      Printf.sprintf "ATTENTION: %s" attention_line;
      Printf.sprintf "AGENTS%s: %d working / %d idle / %d stuck / %d listed without liveness | TASKS: %s" coverage
        (List.length agents.working) (List.length agents.idle) (List.length agents.stuck)
        (List.length agents.listed) (compact_tasks work.counts);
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
    match view_of_arguments args with
    | Error error ->
        make_err
          ~tool_name:tool_name_arg
          ~class_:Workflow_rejection
          ~start_time
          (argument_error_message ~tool_name:tool_name_arg error)
    | Ok view ->
        let output =
          match view with
          | Compact -> generate_compact ctx.config
          | Full -> generate ~max_bytes:Common.max_tool_result_wire_bytes ctx.config
        in
        make_ok ~tool_name:tool_name_arg ~start_time ~data:(`String output) ()
  )


let force_link = ()
