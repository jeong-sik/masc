open Masc_tui_core

type mode =
  | Live_sse of {
      freshness : Health.source_freshness;
      live_count : int;
      planned_count : int;
    }
  | Synced_snapshot of {
      observer : Health.source_freshness;
      observed_at : Clock.Mono.t option;
    }
  | Snapshot_only of { observed_at : Clock.Mono.t option }

(* ── What keeps a view fresh ───────────────────────────────────────────── *)

(* Each with the time of the latest read that the view shows. *)
type feed =
  | Streamed of {
      by : Subscriptions.stream_id;
      also : Subscriptions.stream_id list;
      read : Clock.Mono.t option;
    }
  | Read_on_notice of Clock.Mono.t option
  | Read_on_request of Clock.Mono.t option

let read_at = function
  | Observed.Value { observed_at; _ } -> Some observed_at
  | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ -> None

let latest reads =
  List.fold_left
    (fun latest read ->
      match (latest, read) with
      | Some latest, Some read -> Some (Clock.Mono.max latest read)
      | None, read -> read
      | latest, None -> latest)
    None reads

let streamed ?(also = []) by reads = Streamed { by; also; read = latest reads }
let on_notice reads = Read_on_notice (latest reads)
let on_request reads = Read_on_request (latest reads)

let inspector_feed (m : Model.t) = function
  | Nav.Verification_inspector _ ->
      on_notice [ read_at m.work.planning; read_at m.work.verifications ]
  | Nav.Tool_inspector name ->
      on_notice
        [
          read_at (Runtime_tools_store.tool_detail ~name m.runtime);
          read_at (Tool_dashboard.catalog m.runtime.tools_dashboard);
        ]
  | Nav.Skill_inspector _ ->
      on_notice [ read_at m.runtime.skill_editor_loaded; read_at m.runtime.skills ]
  | Nav.Exact_run_inspector _ ->
      on_notice [ read_at m.runtime.exact_run_detail; read_at m.runtime.exact_lane_runs ]
  | Nav.File_inspector { keeper; path; _ } ->
      on_notice [ read_at (Infra_store.file_peek_state ~keeper ~path m.infra) ]

let pulse_feed (m : Model.t) =
  streamed Subscriptions.Stream_observer ~also:[ Subscriptions.Stream_fleet ]
    [ read_at m.fleet.shell; read_at m.work.planning; read_at (Work_store.goals_read m.work) ]

(* A Keeper opened on one of its tabs. *)
let keeper_feed (m : Model.t) ~keeper =
  let context = Keeper_context_store.get_keeper ~keeper m.keeper_context in
  match m.fleet.keeper_dive_tab with
  | Nav.Keeper_chat -> streamed Subscriptions.Stream_fleet [ read_at m.fleet.keepers ]
  | Nav.Keeper_trace -> (
      match context.trace_section with
      | Keeper_context_store.Trace_context ->
          on_notice
            [
              read_at context.turn_records;
              read_at context.next_request;
              read_at context.cache_outcome;
            ]
      | Keeper_context_store.Trace_tool_calls ->
          on_notice [ read_at context.tool_stats; read_at context.tool_calls ]
      | Keeper_context_store.Trace_metrics_logs ->
          on_notice [ read_at context.metrics; read_at context.sandbox_logs ]
      | Keeper_context_store.Trace_runtime -> on_notice [ read_at m.infra.runtime_trace ]
      | Keeper_context_store.Trace_causal ->
          on_notice [ read_at context.causal_waterfall; read_at context.turn_records ])
  | Nav.Keeper_memory ->
      on_notice
        [
          read_at
            (Knowledge_memory_store.memory_diff_for ~keeper:(Some keeper)
               ~window:m.knowledge.memory_diff_window m.knowledge);
          read_at (Knowledge_memory_store.memory_os_internals_for ~keeper m.knowledge);
        ]
  | Nav.Keeper_work_sandbox ->
      on_notice
        [
          read_at m.work.planning;
          read_at m.work.candle_ledger;
          Infra_store.keeper_sandbox_read_for ~keeper m.infra
          |> Infra_store.keeper_sandbox_detail |> Option.map snd;
          read_at m.infra.sandboxes;
        ]
  | Nav.Keeper_files ->
      let folder_reads =
        Keeper_changes_store.opened_folders_for ~keeper m.keeper_changes
        |> List.map (fun folder ->
            read_at
              (Keeper_changes_store.changes_for ~keeper ~folder m.keeper_changes))
      in
      on_notice
        (read_at (Keeper_changes_store.checkouts_for ~keeper m.keeper_changes)
        :: folder_reads)
  | Nav.Keeper_config -> on_notice [ read_at m.config.schema ]
  | Nav.Keeper_identity ->
      on_notice
        [
          read_at m.keeper_context.oauth_providers;
          read_at context.oauth_attached;
          read_at context.github_identity;
        ]

let keepers_feed (m : Model.t) =
  let list reads = streamed Subscriptions.Stream_fleet reads in
  if Model.is_personal_keepers_mode m then
    list [ read_at m.personal_keepers.keepers; read_at m.personal_keepers.conversation ]
  else
    let opened =
      if m.nav.pane_index >= 1 || Model.is_zoomed_active m then Model.selected_keeper_name m
      else None
    in
    match opened with
    | Some keeper -> keeper_feed m ~keeper
    | None -> list [ read_at m.fleet.keepers ]

let work_feed (m : Model.t) =
  match m.work.active_tab with
  | Nav.Work_pipeline ->
      on_notice
        [
          read_at (Work_store.goals_read m.work);
          read_at m.work.planning;
          read_at m.work.verifications;
        ]
  | Nav.Work_tasks -> on_notice [ read_at m.work.planning ]
  | Nav.Work_schedules ->
      if Model.is_zoomed_active m then
        on_notice [ Option.bind m.work.schedule_history (fun (_, _, view) -> read_at view) ]
      else on_notice [ read_at m.work.schedule_page ]
  | Nav.Work_inbox ->
      on_notice
        [
          read_at (Work_store.goals_read m.work);
          read_at m.work.asks;
          read_at m.work.tool_approvals;
          read_at m.work.gate_pending;
        ]
  | Nav.Work_candle_scorecard -> on_notice [ read_at m.work.candle_ledger ]
  | Nav.Work_harness -> on_notice [ read_at m.work.harness_health ]

let knowledge_feed (m : Model.t) =
  match m.knowledge.active_tab with
  | Nav.Knowledge_board ->
      on_notice [ read_at m.knowledge.active_thread; read_at m.knowledge.board ]
  | Nav.Knowledge_wiki ->
      let page =
        Option.bind (Knowledge_documents_store.selected_wiki_slug m.knowledge) (fun slug ->
            read_at (Knowledge_documents_store.wiki_page_for ~slug m.knowledge))
      in
      on_notice [ read_at m.knowledge.wiki_index; page ]
  | Nav.Knowledge_artifacts ->
      on_notice
        [
          read_at m.knowledge.artifacts;
          read_at (Knowledge_documents_store.selected_artifact_detail m.knowledge);
        ]
  | Nav.Knowledge_memory ->
      on_notice
        [
          read_at m.knowledge.world_memory;
          read_at (Knowledge_memory_store.current_memory_diff m.knowledge);
        ]

let runtime_feed (m : Model.t) =
  match m.runtime.active_tab with
  | Nav.Runtime_efficiency_spend ->
      streamed Subscriptions.Stream_model_metrics
        [ read_at m.runtime.models_metrics; read_at m.runtime.efficiency ]
  | Nav.Runtime_tools_usage ->
      let tools =
        if Runtime_state.equal_tools_subview m.runtime.tools_subview Tools_keeper_skills then
          Option.bind (Model.tools_surface_keeper m) (fun keeper ->
              read_at (Tool_dashboard.surface ~keeper m.runtime.tools_dashboard))
        else read_at (Tool_dashboard.catalog m.runtime.tools_dashboard)
      in
      streamed Subscriptions.Stream_tool_metrics_series
        [ tools; read_at (Runtime_tools_store.selected_tool_usage m.runtime) ]
  | Nav.Runtime_models -> on_notice [ read_at m.runtime.models.settings ]
  | Nav.Runtime_job_runs ->
      on_notice
        [ read_at m.runtime.exact_lane_runs; read_at m.runtime.patchbay_runs ]
  | Nav.Runtime_connectors ->
      on_notice [ read_at m.runtime.connectors; read_at m.runtime.mcp_clients ]
  | Nav.Runtime_addons_browser -> (
      match m.runtime.addon_view with
      | Installations -> on_notice [ read_at m.runtime.lane_addons ]
      | History -> on_notice [ read_at m.runtime.addon_history ]
      | Catalog -> on_notice [ read_at m.runtime.addon_package_catalog ]
      | Browser -> on_notice [ read_at m.runtime.browser_lane ]
      | Logs _ -> (
          match m.runtime.addon_detail with
          | Some (Journal (_, slot)) -> on_notice [ read_at slot ]
          | Some (Impact _) | None -> on_notice []))

let infra_feed (m : Model.t) =
  match m.infra.active_tab with
  | Nav.Infra_activity_logs ->
      streamed (Subscriptions.Stream_logs { since_seq = m.infra.last_log_seq }) []
  | Nav.Infra_sandboxes -> on_notice [ read_at m.infra.sandboxes ]
  | Nav.Infra_code ->
      on_request [ read_at m.infra.code.open_file; read_at m.infra.code.git_status ]
  | Nav.Infra_repos_changes ->
      on_request
        [
          read_at m.infra.repositories;
          Option.bind m.infra.repo_activity (fun (seen : Infra_store.repo_activity) ->
              read_at seen.activity);
        ]

let feed (m : Model.t) =
  match Model.active_inspector m with
  | Some inspector -> inspector_feed m inspector
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> pulse_feed m
      | Nav.Keepers -> keepers_feed m
      | Nav.Work -> work_feed m
      | Nav.Knowledge -> knowledge_feed m
      | Nav.Runtime -> runtime_feed m
      | Nav.Infra -> infra_feed m)

(* ── How fresh it is ───────────────────────────────────────────────────── *)

let severity = function
  | Health.Live _ -> 0
  | Health.Connecting -> 1
  | Health.Stale _ -> 2
  | Health.Reconnecting _ -> 3
  | Health.Disconnected _ -> 4
  | Health.Workspace_mismatch _ -> 5

let worse one other = if severity other > severity one then other else one

let freshness_of (m : Model.t) = function
  | Subscriptions.Stream_observer -> m.freshness.observer
  | Subscriptions.Stream_fleet -> m.freshness.fleet
  | Subscriptions.Stream_model_metrics
  | Subscriptions.Stream_tool_metrics_series
  | Subscriptions.Stream_logs _
  | Subscriptions.Stream_machine _ ->
      Option.value m.freshness.view_stream ~default:Health.Connecting

let mode (m : Model.t) =
  (* Before sign-in nothing is refused yet, so the view keeps its own mode. *)
  let may_open stream =
    (not (Rbac.is_authenticated m.auth_session))
    || Rbac.is_allowed m.auth_session (Subscriptions.route_access_of_stream_id stream)
  in
  match feed m with
  | Streamed { by; also; read } ->
      if may_open by then
        let planned = Subscriptions.plan m in
        Live_sse
          {
            freshness =
              List.filter may_open also
              |> List.map (freshness_of m)
              |> List.fold_left worse (freshness_of m by);
            live_count =
              List.length
                (List.filter
                   (fun stream -> Health.is_transport_live (freshness_of m stream))
                   planned);
            planned_count = List.length planned;
          }
      else Snapshot_only { observed_at = read }
  | Read_on_notice observed_at ->
      if may_open Subscriptions.Stream_observer then
        Synced_snapshot { observer = m.freshness.observer; observed_at }
      else Snapshot_only { observed_at }
  | Read_on_request observed_at -> Snapshot_only { observed_at }
