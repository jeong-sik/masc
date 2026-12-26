open Masc_tui_core

let observed_at_opt = function
  | Observed.Value { observed_at; _ } -> Some observed_at
  | Observed.Loading _
  | Observed.Absent
  | Observed.Unreported
  | Observed.Failed _ ->
      None

let latest_observed_at xs =
  List.fold_left
    (fun acc ts_opt ->
      match acc, ts_opt with
      | None, Some t -> Some t
      | Some a, Some b -> Some (Clock.Mono.max a b)
      | (Some _ | None), None -> acc)
    None xs

let is_freshness_live = function
  | Health.Live _ -> true
  | Health.Connecting
  | Health.Reconnecting _
  | Health.Stale _
  | Health.Disconnected _
  | Health.Workspace_mismatch _ ->
      false

let freshness_severity = function
  | Health.Live _ -> 0
  | Health.Connecting -> 1
  | Health.Stale _ -> 2
  | Health.Reconnecting _ -> 3
  | Health.Disconnected _ -> 4
  | Health.Workspace_mismatch _ -> 5

let worse_freshness a b =
  if freshness_severity b > freshness_severity a then b else a

let rest_live_view_observed_at m =
  match m.Model.nav.Model.workspace with
  | Nav.Pulse ->
      latest_observed_at
        [
          observed_at_opt m.Model.fleet.shell;
          observed_at_opt m.Model.work.planning;
          observed_at_opt (Work_store.goals_read m.Model.work);
        ]
  | Nav.Keepers ->
      if Model.is_personal_keepers_mode m then
        latest_observed_at
          [
            observed_at_opt m.Model.personal_keepers.keepers;
            observed_at_opt m.Model.personal_keepers.conversation;
          ]
      else observed_at_opt m.Model.fleet.keepers
  | Nav.Runtime -> (
      match m.Model.runtime.active_tab with
      | Nav.Runtime_efficiency_spend ->
          latest_observed_at
            [
              observed_at_opt m.Model.runtime.models_metrics;
              observed_at_opt m.Model.runtime.efficiency;
            ]
      | Nav.Runtime_tools_usage ->
          latest_observed_at
            [
              (if Runtime_state.equal_tools_subview m.Model.runtime.tools_subview Tools_keeper_skills then
                 Option.bind (Model.tools_surface_keeper m) (fun keeper ->
                   observed_at_opt (Tool_dashboard.surface ~keeper m.Model.runtime.tools_dashboard))
               else observed_at_opt (Tool_dashboard.catalog m.Model.runtime.tools_dashboard));
              observed_at_opt (Runtime_tools_store.selected_tool_usage m.Model.runtime);
            ]
      | Nav.Runtime_models
      | Nav.Runtime_job_runs
      | Nav.Runtime_connectors
      | Nav.Runtime_addons_browser ->
          None)
  | Nav.Infra | Nav.Work | Nav.Knowledge -> None

let active_view_ssot_mode m =
  let observer_allowed = Rbac.is_allowed m.Model.auth_session Rbac.Observer_sse in
  let fleet_allowed =
    Rbac.is_allowed m.Model.auth_session Rbac.Workspace_read
  in
  let blocked =
    m.Model.freshness.Model.server_offline
    || (match m.Model.server_identity.Model.mismatch_state with
       | Model.Mismatch_none -> false
       | Model.Mismatch_recovering | Model.Mismatch_halted -> true)
    ||
    match m.Model.nav.Model.overlay with
    | Some (Nav.System_gate (Nav.Auth_gate | Nav.Server_offline)) -> true
    | Some
        ( Nav.System_gate (Nav.Micro_viewport | Nav.Media_viewer)
        | Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help )
    | None ->
        false
  in
  let view_stream_allowed =
    match Model.active_inspector m with
    | Some _ -> false
    | None -> (
        match m.Model.nav.Model.workspace with
        | Nav.Runtime -> (
            match m.Model.runtime.active_tab with
            | Nav.Runtime_efficiency_spend | Nav.Runtime_tools_usage ->
                fleet_allowed
            | Nav.Runtime_models
            | Nav.Runtime_job_runs
            | Nav.Runtime_connectors
            | Nav.Runtime_addons_browser ->
                false)
        | Nav.Infra -> (
            match m.Model.infra.active_tab with
            | Nav.Infra_activity_logs ->
                Rbac.is_allowed m.Model.auth_session Rbac.Infra_operator_read
            | Nav.Infra_sandboxes | Nav.Infra_repos_changes | Nav.Infra_code ->
                false)
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers -> false)
  in
  let planned_count =
    if blocked then 0
    else
      (if observer_allowed then 1 else 0)
      + (if fleet_allowed then 1 else 0)
      + if view_stream_allowed then 1 else 0
  in
  let live_count =
    if blocked then 0
    else
      (if observer_allowed && is_freshness_live m.Model.freshness.Model.observer then 1
       else 0)
      + (if fleet_allowed && is_freshness_live m.Model.freshness.Model.fleet then
           1
         else 0)
      +
      if
        view_stream_allowed
        && Option.fold ~none:false ~some:is_freshness_live m.Model.freshness.Model.view_stream
      then 1
      else 0
  in
  let view_or_connecting =
    match m.Model.freshness.Model.view_stream with
    | Some f -> f
    | None -> Health.Connecting
  in
  let live_view ~allowed ~stream_name ~freshness =
    if allowed || not (Rbac.is_authenticated m.Model.auth_session) then
      Model.Live_sse { stream_name; freshness; live_count; planned_count }
    else Model.Snapshot_only { observed_at = rest_live_view_observed_at m }
  in
  let base_mode =
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector _) ->
      Model.Synced_snapshot
        {
          observer = m.Model.freshness.Model.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.Model.work.planning;
                observed_at_opt m.Model.work.verifications;
              ];
        }
  | Some (Nav.Tool_inspector tool) ->
      Model.Synced_snapshot
        {
          observer = m.Model.freshness.Model.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt (Runtime_tools_store.tool_detail ~name:tool m.Model.runtime);
                observed_at_opt (Tool_dashboard.catalog m.Model.runtime.tools_dashboard);
              ];
        }
  | Some (Nav.Skill_inspector _) ->
      Model.Synced_snapshot
        {
          observer = m.Model.freshness.Model.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.Model.runtime.skill_editor_loaded;
                observed_at_opt m.Model.runtime.skills;
              ];
        }
  | Some (Nav.Exact_run_inspector _) ->
      Model.Synced_snapshot
        {
          observer = m.Model.freshness.Model.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.Model.runtime.exact_run_detail;
                observed_at_opt m.Model.runtime.exact_lane_runs;
              ];
        }
  | Some (Nav.File_inspector peek) ->
      Model.Synced_snapshot
        {
          observer = m.Model.freshness.Model.observer;
          observed_at =
            observed_at_opt
              (Infra_store.file_peek_state ~keeper:peek.keeper ~path:peek.path m.Model.infra);
        }
  | None -> (
      match m.Model.nav.Model.workspace with
      | Nav.Pulse ->
          let stream_name, freshness =
            if fleet_allowed then
              ("fleet+observer", worse_freshness m.Model.freshness.Model.observer m.Model.freshness.Model.fleet)
            else ("observer", m.Model.freshness.Model.observer)
          in
          live_view ~allowed:observer_allowed ~stream_name ~freshness
      | Nav.Keepers -> (
          match
            if m.Model.nav.Model.pane_index >= 1 || Model.is_zoomed_active m then Model.selected_keeper_name m
            else None
          with
          | Some name -> (
              match m.Model.fleet.keeper_dive_tab with
              | Nav.Keeper_chat ->
                  live_view ~allowed:fleet_allowed ~stream_name:"fleet/stream"
                    ~freshness:m.Model.freshness.Model.fleet
              | Nav.Keeper_trace -> (
                  let ks =
                    Keeper_context_store.get_keeper ~keeper:name
                      m.Model.keeper_context
                  in
                  match ks.trace_section with
                  | Keeper_context_store.Trace_context ->
                      Model.Synced_snapshot
                        {
                          observer = m.Model.freshness.Model.observer;
                          observed_at =
                            latest_observed_at
                              [
                                observed_at_opt ks.turn_records;
                                observed_at_opt ks.next_request;
                                observed_at_opt ks.cache_outcome;
                              ];
                        }
                  | Keeper_context_store.Trace_tool_calls ->
                      Model.Synced_snapshot
                        {
                          observer = m.Model.freshness.Model.observer;
                          observed_at =
                            latest_observed_at
                              [
                                observed_at_opt ks.tool_stats;
                                observed_at_opt ks.tool_calls;
                              ];
                        }
                  | Keeper_context_store.Trace_metrics_logs ->
                      Model.Synced_snapshot
                        {
                          observer = m.Model.freshness.Model.observer;
                          observed_at =
                            latest_observed_at
                              [
                                observed_at_opt ks.metrics;
                                observed_at_opt ks.sandbox_logs;
                              ];
                        }
                  | Keeper_context_store.Trace_runtime ->
                      Model.Synced_snapshot
                        {
                          observer = m.Model.freshness.Model.observer;
                          observed_at = observed_at_opt m.Model.infra.runtime_trace;
                        })
              | Nav.Keeper_memory ->
                  Model.Synced_snapshot
                    {
                      observer = m.Model.freshness.Model.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt
                              (Knowledge_memory_store.memory_diff_for
                                 ~keeper:(Some name)
                                 ~window:m.Model.knowledge.memory_diff_window
                                 m.Model.knowledge);
                            observed_at_opt
                              (Knowledge_memory_store.memory_os_internals_for
                                 ~keeper:name m.Model.knowledge);
                          ];
                    }
              | Nav.Keeper_work_sandbox ->
                  Model.Synced_snapshot
                    {
                      observer = m.Model.freshness.Model.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt m.Model.work.planning;
                            observed_at_opt m.Model.work.candle_ledger;
                            Infra_store.keeper_sandbox_read_for ~keeper:name m.Model.infra
                            |> Infra_store.keeper_sandbox_detail |> Option.map snd;
                            observed_at_opt m.Model.infra.sandboxes;
                          ];
                    }
              | Nav.Keeper_config ->
                  Model.Synced_snapshot
                    {
                      observer = m.Model.freshness.Model.observer;
                      observed_at =
                        latest_observed_at
                          [ observed_at_opt m.Model.config.schema ];
                    }
              | Nav.Keeper_identity ->
                  let ks =
                    Keeper_context_store.get_keeper ~keeper:name
                      m.Model.keeper_context
                  in
                  Model.Synced_snapshot
                    {
                      observer = m.Model.freshness.Model.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt m.Model.keeper_context.oauth_providers;
                            observed_at_opt ks.oauth_attached;
                            observed_at_opt ks.github_identity;
                          ];
                    })
          | None ->
              live_view ~allowed:fleet_allowed ~stream_name:"fleet/stream"
                ~freshness:m.Model.freshness.Model.fleet)
      | Nav.Work ->
          let observed_at =
            match m.Model.work.active_tab with
            | Nav.Work_pipeline ->
                latest_observed_at
                  [
                    observed_at_opt (Work_store.goals_read m.Model.work);
                    observed_at_opt m.Model.work.planning;
                    observed_at_opt m.Model.work.verifications;
                  ]
            | Nav.Work_tasks -> observed_at_opt m.Model.work.planning
            | Nav.Work_schedules ->
                if Model.is_zoomed_active m then
                  Option.bind m.Model.work.schedule_history (fun (_, _, view) -> observed_at_opt view)
                else observed_at_opt m.Model.work.schedule_page
            | Nav.Work_inbox ->
                latest_observed_at
                  [
                    observed_at_opt (Work_store.goals_read m.Model.work);
                    observed_at_opt m.Model.work.asks;
                    observed_at_opt m.Model.work.tool_approvals;
                    observed_at_opt m.Model.work.gate_pending;
                  ]
            | Nav.Work_candle_scorecard ->
                observed_at_opt m.Model.work.candle_ledger
            | Nav.Work_harness -> observed_at_opt m.Model.work.harness_health
          in
          Model.Synced_snapshot { observer = m.Model.freshness.Model.observer; observed_at }
      | Nav.Knowledge -> (
          match m.Model.knowledge.active_tab with
          | Nav.Knowledge_board ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.Model.knowledge.active_thread;
                        observed_at_opt m.Model.knowledge.board;
                      ];
                }
          | Nav.Knowledge_wiki ->
              let page_obs =
                Option.bind (Knowledge_documents_store.selected_wiki_slug m.Model.knowledge)
                  (fun slug ->
                    observed_at_opt (Knowledge_documents_store.wiki_page_for ~slug m.Model.knowledge))
              in
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at =
                    latest_observed_at
                      [ observed_at_opt m.Model.knowledge.wiki_index; page_obs ];
                }
          | Nav.Knowledge_artifacts ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.Model.knowledge.artifacts;
                        observed_at_opt
                          (Knowledge_documents_store.selected_artifact_detail m.Model.knowledge);
                      ];
                }
          | Nav.Knowledge_studio ->
              Model.Synced_snapshot { observer = m.Model.freshness.Model.observer; observed_at = None }
          | Nav.Knowledge_memory ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.Model.knowledge.world_memory;
                        observed_at_opt
                          (Knowledge_memory_store.current_memory_diff m.Model.knowledge);
                      ];
                })
      | Nav.Runtime -> (
          match m.Model.runtime.active_tab with
          | Nav.Runtime_efficiency_spend ->
              live_view ~allowed:view_stream_allowed ~stream_name:"models/metrics"
                ~freshness:view_or_connecting
          | Nav.Runtime_tools_usage ->
              live_view ~allowed:view_stream_allowed ~stream_name:"tool-metrics"
                ~freshness:view_or_connecting
          | Nav.Runtime_models ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at = observed_at_opt m.Model.runtime.models.settings;
                }
          | Nav.Runtime_job_runs ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at = observed_at_opt m.Model.runtime.exact_lane_runs;
                }
          | Nav.Runtime_connectors ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.Model.runtime.connectors;
                        observed_at_opt m.Model.runtime.mcp_clients;
                      ];
                }
          | Nav.Runtime_addons_browser ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at =
                    (match m.runtime.addon_view with
                     | Installations -> observed_at_opt m.runtime.lane_addons
                     | History -> observed_at_opt m.runtime.addon_history
                     | Catalog -> observed_at_opt m.runtime.addon_package_catalog
                     | Browser -> observed_at_opt m.runtime.browser_lane
                     | Logs _ ->
                         match m.runtime.addon_detail with
                         | Some (Journal (_, slot)) -> observed_at_opt slot
                         | Some (Impact _) | None -> None);
                })
      | Nav.Infra -> (
          match m.Model.infra.active_tab with
          | Nav.Infra_activity_logs ->
              live_view ~allowed:view_stream_allowed ~stream_name:"logs/stream"
                ~freshness:view_or_connecting
          | Nav.Infra_sandboxes ->
              Model.Synced_snapshot
                {
                  observer = m.Model.freshness.Model.observer;
                  observed_at = observed_at_opt m.Model.infra.sandboxes;
                }
          | Nav.Infra_code ->
              Model.Snapshot_only
                {
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.Model.infra.code.open_file;
                        observed_at_opt m.Model.infra.code.git_status;
                      ];
                }
          | Nav.Infra_repos_changes ->
              Model.Snapshot_only
                {
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.Model.infra.repositories;
                        Option.bind m.Model.infra.repo_activity
                          (fun (a : Infra_store.repo_activity) ->
                            observed_at_opt a.activity);
                      ];
                }))
  in
  if (not observer_allowed) && Rbac.is_authenticated m.Model.auth_session then
    match base_mode with
    | Model.Synced_snapshot { observed_at; _ } -> Model.Snapshot_only { observed_at }
    | (Model.Live_sse _ | Model.Snapshot_only _) as mode -> mode
  else base_mode
