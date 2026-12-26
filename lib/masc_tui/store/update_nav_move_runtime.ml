open Masc_tui_core
open Masc_tui_protocol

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

let focused_pane (m : Model.t) =
  if Model.is_zoomed_active m then 1 else m.nav.pane_index

let moved ~delta ~viewport_rows (rt : Runtime_state.t) (m : Model.t) =
  let pane = focused_pane m in
  let viewport_rows =
    match rt.active_tab with
    | Nav.Runtime_addons_browser -> Runtime_table_rows.addons_browser ~pane rt m
    | Nav.Runtime_tools_usage -> Runtime_table_rows.tools_usage ~pane rt m
    | Nav.Runtime_models | Nav.Runtime_efficiency_spend | Nav.Runtime_job_runs
    | Nav.Runtime_connectors ->
        viewport_rows
  in
  Runtime_store.move_selection ~pane_index:pane ~viewport_rows ~delta rt
    ~max_detail_scroll:
      (lazy (Runtime_scroll_limits.runtime_pane_max_scroll ~pane_index:pane m))

let settle ~viewport_rows (m : Model.t) =
  let rt = Model.sync_runtime_companies_if_needed m in
  { m with runtime = moved ~delta:0 ~viewport_rows rt m }

let apply_move ~delta ~viewport_rows (m : Model.t) =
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
  let next_rt = moved ~delta ~viewport_rows rt m in
  let tab_cmds =
    reads_for_selection ~pane_index:(focused_pane m) ~prev_browser_cid
      ~prev_catalog_manifest ~prev_connector_id next_rt m
  in
  ({ m with runtime = next_rt }, tab_cmds)
