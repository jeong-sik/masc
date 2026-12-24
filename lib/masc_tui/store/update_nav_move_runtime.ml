open Masc_tui_core
open Masc_tui_protocol

let scrolls_detail ~pane_index (rt : Runtime_state.t) =
  match rt.active_tab, pane_index with
  | Nav.Runtime_addons_browser, 1 when rt.addon_catalog_mode
    ->
      true
  | Nav.Runtime_tools_usage, _
    when Runtime_state.equal_tools_subview rt.tools_subview
           Runtime_state.Tools_usage_calls ->
      true
  | Nav.Runtime_tools_usage, 0
    when Runtime_state.equal_tools_subview rt.tools_subview
           Runtime_state.Tools_keeper_skills ->
      true
  | Nav.Runtime_tools_usage, (0 | 1)
    when Runtime_state.equal_tools_subview rt.tools_subview
           Runtime_state.Tools_quality_gate ->
      true
  | Nav.Runtime_tools_usage, 1
    when Runtime_state.equal_tools_subview rt.tools_subview
           Runtime_state.Tools_prompts_presets ->
      true
  | ( ( Nav.Runtime_models
      | Nav.Runtime_efficiency_spend
      | Nav.Runtime_job_runs
      | Nav.Runtime_tools_usage
      | Nav.Runtime_connectors
      | Nav.Runtime_addons_browser )
    , _ ) ->
      false

(* Asks for what the list now names, when the selection moved to it. *)
let reads_for_selection ~pane_index ~prev_browser_cid ~prev_catalog_manifest ~prev_connector_id
    (next_rt : Runtime_state.t) (m : Model.t) =
  if
    Nav.equal_runtime_tab next_rt.active_tab Nav.Runtime_addons_browser
    && (not next_rt.addon_catalog_mode)
    && pane_index = 1
    && next_rt.browser_right_focus = `Clients
  then
    match Runtime_browser_store.selected_browser_client next_rt with
    | Some cl
      when not
             (Option.equal String.equal prev_browser_cid (Some cl.client_id)) -> (
        match Runtime_browser_store.browser_tabs_for ~client_id:cl.client_id next_rt
        with
        | Observed.Value { freshness = Observed.Fresh; _ }
        | Observed.Failed { retryable = false; _ } ->
            []
        | Observed.Loading _
        | Observed.Value { freshness = Observed.Stale; _ }
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed { retryable = true; _ } ->
            [
              Cmd.Http_post
                { epoch = m.epoch; req = Cmd.Post_browser_tabs { client_id = cl.client_id };
                };
            ])
    | Some _ | None -> []
  else if
    Nav.equal_runtime_tab next_rt.active_tab Nav.Runtime_addons_browser
    && next_rt.addon_catalog_mode && pane_index = 0
  then
    match Runtime_addons_store.selected_addon_catalog_entry next_rt
    with
    | Some
        (Wire_lane_addon_packages.Catalog_package { manifest_path; _ })
      when not (Option.equal String.equal prev_catalog_manifest (Some manifest_path))
      ->
        [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_addon_package_preview { manifest_path };
            };
        ]
    | Some
        ( Wire_lane_addon_packages.Catalog_package _
        | Wire_lane_addon_packages.Catalog_issue _ )
    | None ->
        []
  else if
    Nav.equal_runtime_tab next_rt.active_tab Nav.Runtime_connectors
    && pane_index = 0
  then
    match Runtime_connectors_store.selected_connector next_rt with
    | Some conn
      when not (Option.equal String.equal prev_connector_id
                  (Some conn.connector_id)) ->
        let scope = Wire_connectors.Channel_names in
        (match Runtime_connectors_store.connector_name_page
                 ~connector_id:conn.connector_id ~scope next_rt with
        | Observed.Unreported | Observed.Absent | Observed.Failed _ ->
            [ Cmd.Http_get { epoch = m.epoch;
                req = Cmd.Get_connector_names { connector = conn.connector_id; scope } } ]
        | Observed.Loading _ | Observed.Value _ -> [])
    | Some _ | None -> []
  else []

let apply_move ~delta ~pane_index ~viewport_rows (m : Model.t) =
  let pane_index =
    if Model.is_zoomed_active m then 1
    else pane_index
  in
  let rt = Model.sync_runtime_companies_if_needed m in
  let prev_browser_cid =
    Option.map
      (fun (c : Wire_browser_lane.browser_client_row) -> c.client_id)
      (Runtime_browser_store.selected_browser_client rt)
  in
  let prev_catalog_manifest =
    match Runtime_addons_store.selected_addon_catalog_entry rt with
    | Some (Wire_lane_addon_packages.Catalog_package { manifest_path; _ })
      ->
        Some manifest_path
    | Some (Wire_lane_addon_packages.Catalog_issue _)
    | None ->
        None
  in
  let prev_connector_id =
    Option.map
      (fun (c : Wire_connectors.connector_row) -> c.connector_id)
      (Runtime_connectors_store.selected_connector rt)
  in
  let is_detail_scroll = scrolls_detail ~pane_index rt in
  let max_detail_scroll =
    if not is_detail_scroll then None
    else Some (Runtime_scroll_limits.runtime_pane_max_scroll ~pane_index m)
  in
  let eff_viewport_rows =
    match rt.active_tab, pane_index with
    | Nav.Runtime_addons_browser, pane ->
        Runtime_table_rows.addons_browser ~pane rt m
    | Nav.Runtime_tools_usage, pane -> Runtime_table_rows.tools_usage ~pane rt m
    | ( ( Nav.Runtime_models
        | Nav.Runtime_efficiency_spend
        | Nav.Runtime_job_runs
        | Nav.Runtime_connectors )
      , _ ) ->
        viewport_rows
  in
  let next_rt =
    Runtime_store.move_selection ~pane_index
      ~viewport_rows:eff_viewport_rows ?max_detail_scroll
      ~delta rt
  in
  let tab_cmds =
    reads_for_selection ~pane_index ~prev_browser_cid ~prev_catalog_manifest ~prev_connector_id
      next_rt m
  in
  ({ m with runtime = next_rt }, tab_cmds)
