open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let adjust_grouped_scroll = Store_scroll.adjust_grouped_scroll

let cycle_tools_subview t =
  let next =
    match t.Runtime_state.tools_subview with
    | Runtime_state.Tools_usage_calls -> Runtime_state.Tools_catalog_tree
    | Runtime_state.Tools_catalog_tree -> Runtime_state.Tools_keeper_skills
    | Runtime_state.Tools_keeper_skills -> Runtime_state.Tools_quality_gate
    | Runtime_state.Tools_quality_gate -> Runtime_state.Tools_prompts_presets
    | Runtime_state.Tools_prompts_presets -> Runtime_state.Tools_usage_calls
  in
  Runtime_state.set_tools_subview next t

let cycle_prompts_presets_section ?(delta = 1) t =
  let next =
    if delta >= 0 then
      match t.Runtime_state.pp_section with
      | Runtime_state.Sec_prompts -> Runtime_state.Sec_presets
      | Runtime_state.Sec_presets -> Runtime_state.Sec_params
      | Runtime_state.Sec_params -> Runtime_state.Sec_async_requests
      | Runtime_state.Sec_async_requests -> Runtime_state.Sec_prompts
    else
      match t.Runtime_state.pp_section with
      | Runtime_state.Sec_prompts -> Runtime_state.Sec_async_requests
      | Runtime_state.Sec_presets -> Runtime_state.Sec_prompts
      | Runtime_state.Sec_params -> Runtime_state.Sec_presets
      | Runtime_state.Sec_async_requests -> Runtime_state.Sec_params
  in
  Runtime_state.set_prompts_presets_section next t

let cycle_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_runtime_tab t.Runtime_state.active_tab
    | Keymap.Prev -> Nav.prev_runtime_tab t.Runtime_state.active_tab
  in
  Runtime_state.set_tab next_tab t

let visual_row_for_selection t ~selected_index =
  match t.Runtime_state.active_tab with
  | Nav.Runtime_efficiency_spend ->
      let groups = Runtime_spend_store.grouped_keeper_spend_rows t in
      let rec walk vis_row item_idx = function
        | [] -> (selected_index, selected_index)
        | (g : Runtime_spend_store.company_spend_group) :: rest ->
            let n = List.length g.Runtime_spend_store.members in
            if selected_index < item_idx + n then
              let offset = selected_index - item_idx in
              let row = vis_row + 1 + offset in
              ((if offset = 0 then vis_row else row), row)
            else walk (vis_row + 1 + n) (item_idx + n) rest
      in
      walk 0 0 groups
  | Nav.Runtime_models
  | Nav.Runtime_job_runs
  | Nav.Runtime_tools_usage
  | Nav.Runtime_connectors
  | Nav.Runtime_addons_browser ->
      (selected_index, selected_index)

let move_selection ?(pane_index = 0) ?viewport_rows ?max_detail_scroll ~delta t =
  match t.Runtime_state.active_tab with
  | Nav.Runtime_models -> Runtime_spend_store.map_models (Models_keys.scroll delta) t
  | Nav.Runtime_efficiency_spend ->
      let len = List.length (Runtime_spend_store.keeper_spend_display_rows t) in
      let selected_index = Text_util.clamp_index len (t.Runtime_state.selected_index + delta) in
      let header_row, vis_row = visual_row_for_selection t ~selected_index in
      let scroll_offset =
        adjust_grouped_scroll ?viewport_rows ~scroll:t.Runtime_state.scroll_offset ~header_row
          vis_row
      in
      { t with Runtime_state.selected_index; scroll_offset }
  | Nav.Runtime_job_runs ->
      let runs = Runtime_lane_runs_store.job_runs t in
      { t with Runtime_state.selected_index = Text_util.clamp_index (List.length runs) (t.Runtime_state.selected_index + delta) }
  | Nav.Runtime_tools_usage -> (
      match t.Runtime_state.tools_subview with
      | Runtime_state.Tools_usage_calls ->
          let buckets_n = Tool_usage.bucket_count (Runtime_tools_store.selected_tool_usage t) in
          let max_scroll =
            match max_detail_scroll with
            | Some ms -> max 0 ms
            | None ->
                let vis = max 1 (Option.value viewport_rows ~default:10) in
                max 0 (buckets_n - vis)
          in
          let scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll (t.Runtime_state.scroll_offset + delta)
          in
          { t with Runtime_state.scroll_offset }
      | Runtime_state.Tools_catalog_tree ->
          let tools_catalog_selected_index, catalog = Runtime_tools_store.tool_catalog_after_move t ~delta in
          let header_row, vis_row =
            match catalog.Runtime_tools_store.selected with
            | Some item -> item.Runtime_tools_store.header_row, item.Runtime_tools_store.item_row
            | None -> 0, 0
          in
          let tools_catalog_scroll_offset =
            adjust_grouped_scroll ?viewport_rows
              ~scroll:t.Runtime_state.tools_catalog_scroll_offset ~header_row vis_row
          in
          {
            t with
            Runtime_state.tools_catalog_selected_index;
            tools_catalog_scroll_offset;
          }
      | Runtime_state.Tools_keeper_skills ->
          if pane_index = 1 then
            let len = List.length (Runtime_skills_store.filtered_skill_surfaces t) in
            let skill_selected_index =
              Text_util.clamp_index len (t.Runtime_state.skill_selected_index + delta)
            in
            let skill_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.Runtime_state.skill_scroll_offset skill_selected_index
            in
            { t with Runtime_state.skill_selected_index; skill_scroll_offset }
          else
            let max_scroll =
              match max_detail_scroll with
              | Some ms -> max 0 ms
              | None -> (
                  match Observed.to_option (Tool_dashboard.current_surface t.Runtime_state.tools_dashboard) with
                  | Some (Wire_tool_catalog.Keeper_surface_available s) ->
                      let vis = max 1 (Option.value viewport_rows ~default:10) in
                      max 0 (List.length s.tools + 8 - vis)
                  | Some (Keeper_surface_unavailable _) | None -> 0)
            in
            let scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll (t.Runtime_state.scroll_offset + delta)
            in
            { t with Runtime_state.scroll_offset }
      | Runtime_state.Tools_quality_gate ->
          if pane_index = 1 then
            let max_scroll =
              match max_detail_scroll with
              | Some ms -> max 0 ms
              | None -> (
                  let rej_n =
                    match Observed.to_option t.Runtime_state.gate_tool_events with
                    | Some ev -> List.length ev.tool_rejections
                    | None -> 0
                  in
                  let wait_n =
                    match Observed.to_option t.Runtime_state.keeper_waiting_inventory with
                    | Some (_, inv) -> List.length inv.rows
                    | None -> 0
                  in
                  let vis = max 1 (Option.value viewport_rows ~default:10) in
                  max 0 (rej_n + wait_n + 10 - vis))
            in
            let detail_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (t.Runtime_state.detail_scroll_offset + delta)
            in
            { t with Runtime_state.detail_scroll_offset }
          else
            let max_scroll =
              match max_detail_scroll with
              | Some ms -> max 0 ms
              | None -> (
                  match Observed.to_option t.Runtime_state.tool_quality with
                  | Some tq ->
                      let vis = max 1 (Option.value viewport_rows ~default:10) in
                      let total_lines =
                        4 + Int.min 20 (List.length tq.by_tool)
                        + (if tq.failure_categories = [] then 0
                           else
                             2 + Int.min 12 (List.length tq.failure_categories))
                        + (if tq.by_keeper = [] then 0
                           else 2 + Int.min 10 (List.length tq.by_keeper))
                        + (if tq.by_runtime = [] then 0
                           else 2 + Int.min 10 (List.length tq.by_runtime))
                      in
                      max 0 (total_lines - vis)
                  | None -> 0)
            in
            let scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll (t.Runtime_state.scroll_offset + delta)
            in
            { t with Runtime_state.scroll_offset }
      | Runtime_state.Tools_prompts_presets ->
          if pane_index = 1 then
            let max_scroll =
              match max_detail_scroll with Some ms -> max 0 ms | None -> 200
            in
            let detail_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (t.Runtime_state.detail_scroll_offset + delta)
            in
            { t with Runtime_state.detail_scroll_offset }
          else
            let len = Runtime_prompts_store.pp_section_len t in
            let pp_selected_index =
              Text_util.clamp_index len (t.Runtime_state.pp_selected_index + delta)
            in
            let pp_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.Runtime_state.pp_scroll_offset pp_selected_index
            in
            let changed = not (Int.equal pp_selected_index t.Runtime_state.pp_selected_index) in
            let preset_detail =
              if changed && Runtime_state.equal_prompts_presets_section t.Runtime_state.pp_section Runtime_state.Sec_presets
              then Observed.absent
              else t.Runtime_state.preset_detail
            in
            {
              t with
              pp_selected_index;
              pp_scroll_offset;
              preset_detail;
              Runtime_state.detail_scroll_offset =
                (if changed then 0 else t.Runtime_state.detail_scroll_offset);
            })
  | Nav.Runtime_connectors ->
      (* Panes: 0 connectors, 1 the selected connector's bindings, 2 MCP
         clients. *)
      if pane_index = 2 then
        let len = List.length (Runtime_mcp_store.filtered_mcp_clients t) in
        let mcp_client_selected_index =
          Text_util.clamp_index len (t.Runtime_state.mcp_client_selected_index + delta)
        in
        let mcp_client_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.Runtime_state.mcp_client_scroll_offset mcp_client_selected_index
        in
        { t with Runtime_state.mcp_client_selected_index; mcp_client_scroll_offset }
      else if pane_index = 1 then
        let len =
          match Runtime_connectors_store.selected_connector t with
          | Some c -> List.length (Runtime_connectors_store.connector_bindings c)
          | None -> 0
        in
        let connector_binding_selected_index =
          Text_util.clamp_index len (t.Runtime_state.connector_binding_selected_index + delta)
        in
        let connector_binding_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.Runtime_state.connector_binding_scroll_offset
            connector_binding_selected_index
        in
        {
          t with
          Runtime_state.connector_binding_selected_index;
          connector_binding_scroll_offset;
        }
      else
        let len = List.length (Runtime_connectors_store.filtered_connectors t) in
        let connector_selected_index =
          Text_util.clamp_index len (t.Runtime_state.connector_selected_index + delta)
        in
        let connector_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.Runtime_state.connector_scroll_offset connector_selected_index
        in
        let moved =
          not (Int.equal connector_selected_index t.Runtime_state.connector_selected_index)
        in
        {
          t with
          connector_selected_index;
          connector_scroll_offset;
          Runtime_state.connector_binding_selected_index =
            (if moved then 0 else t.Runtime_state.connector_binding_selected_index);
          Runtime_state.connector_binding_scroll_offset =
            (if moved then 0 else t.Runtime_state.connector_binding_scroll_offset);
        }
  | Nav.Runtime_addons_browser ->
      if t.Runtime_state.addon_catalog_mode then
        if pane_index = 1 then
          let max_scroll =
            match max_detail_scroll with Some ms -> max 0 ms | None -> 0
          in
          let detail_scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll
              (t.Runtime_state.detail_scroll_offset + delta)
          in
          { t with Runtime_state.detail_scroll_offset }
        else
          let entries =
            match Observed.to_option t.Runtime_state.addon_package_catalog with
            | None -> []
            | Some cat ->
                let q = String.trim t.Runtime_state.filter_query in
                if String.equal q "" then cat.entries
                else
                  List.filter
                    (function
                      | Wire_lane_addon_packages.Catalog_issue { path; message } ->
                          Text_util.contains_ci ~needle:q path
                          || Text_util.contains_ci ~needle:q message
                      | Wire_lane_addon_packages.Catalog_package
                          { manifest_path; title; description; ui_category; _ }
                        ->
                          Text_util.contains_ci ~needle:q manifest_path
                          || Text_util.contains_ci ~needle:q title
                          || Option.fold ~none:false
                               ~some:(Text_util.contains_ci ~needle:q) description
                          || Option.fold ~none:false
                               ~some:(Text_util.contains_ci ~needle:q) ui_category)
                    cat.entries
          in
          let len = List.length entries in
          let addon_catalog_selected_index =
            Text_util.clamp_index len (t.Runtime_state.addon_catalog_selected_index + delta)
          in
          let addon_catalog_scroll_offset =
            Store_scroll.adjust_scroll ?viewport_rows
              ~scroll:t.Runtime_state.addon_catalog_scroll_offset
              addon_catalog_selected_index
          in
          {
            t with
            addon_catalog_selected_index;
            addon_catalog_scroll_offset;
            Runtime_state.detail_scroll_offset = 0;
          }
      else if pane_index = 1 then
        match t.Runtime_state.browser_right_focus with
        | `Clients ->
            let len = List.length (Runtime_browser_store.filtered_browser_clients t) in
            let browser_client_selected_index =
              Text_util.clamp_index len (t.Runtime_state.browser_client_selected_index + delta)
            in
            let browser_client_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.Runtime_state.browser_client_scroll_offset
                browser_client_selected_index
            in
            let changed =
              not
                (Int.equal browser_client_selected_index
                   t.Runtime_state.browser_client_selected_index)
            in
            {
              t with
              browser_client_selected_index;
              browser_client_scroll_offset;
              Runtime_state.browser_tab_selected_index =
                (if changed then 0 else t.Runtime_state.browser_tab_selected_index);
              Runtime_state.browser_tab_scroll_offset =
                (if changed then 0 else t.Runtime_state.browser_tab_scroll_offset);
            }
        | `Tabs ->
            let len = List.length (Runtime_browser_store.filtered_browser_tabs t) in
            let browser_tab_selected_index =
              Text_util.clamp_index len (t.Runtime_state.browser_tab_selected_index + delta)
            in
            let browser_tab_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.Runtime_state.browser_tab_scroll_offset browser_tab_selected_index
            in
            { t with Runtime_state.browser_tab_selected_index; browser_tab_scroll_offset }
      else
        let len = List.length (Runtime_addons_store.filtered_addon_instances t) in
        let addon_selected_index =
          Text_util.clamp_index len (t.Runtime_state.addon_selected_index + delta)
        in
        let addon_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows ~scroll:t.Runtime_state.addon_scroll_offset
            addon_selected_index
        in
        { t with Runtime_state.addon_selected_index; addon_scroll_offset }

let set_filter filter_query t =
  {
    t with
    filter_query;
    Runtime_state.selected_index = 0;
    Runtime_state.scroll_offset = 0;
    Runtime_state.connector_selected_index = 0;
    Runtime_state.connector_scroll_offset = 0;
    Runtime_state.connector_binding_selected_index = 0;
    Runtime_state.connector_binding_scroll_offset = 0;
    Runtime_state.mcp_client_selected_index = 0;
    Runtime_state.mcp_client_scroll_offset = 0;
    Runtime_state.tools_catalog_selected_index = 0;
    Runtime_state.tools_catalog_scroll_offset = 0;
    Runtime_state.skill_selected_index = 0;
    Runtime_state.skill_scroll_offset = 0;
    Runtime_state.pp_selected_index = 0;
    Runtime_state.pp_scroll_offset = 0;
    Runtime_state.addon_selected_index = 0;
    Runtime_state.addon_scroll_offset = 0;
    Runtime_state.browser_client_selected_index = 0;
    Runtime_state.browser_client_scroll_offset = 0;
    Runtime_state.browser_tab_selected_index = 0;
    Runtime_state.browser_tab_scroll_offset = 0;
    Runtime_state.detail_scroll_offset = 0;
  }

let mark_stale_all ~now t =
  {
    t with
    Runtime_state.usage_windows = Observed.invalidate t.Runtime_state.usage_windows;
    keeper_costs = Observed.invalidate t.Runtime_state.keeper_costs;
    efficiency = Observed.invalidate t.Runtime_state.efficiency;
    models_metrics = Observed.invalidate t.Runtime_state.models_metrics;
    runtime_metrics = Observed.invalidate t.Runtime_state.runtime_metrics;
    runtime_resolved = Observed.invalidate t.Runtime_state.runtime_resolved;
    setup_inventory = Observed.invalidate t.Runtime_state.setup_inventory;
    exact_lane_runs = Observed.invalidate t.Runtime_state.exact_lane_runs;
    exact_run_detail = Observed.invalidate t.Runtime_state.exact_run_detail;
    addon_declaration_doc = Observed.invalidate t.Runtime_state.addon_declaration_doc;
    pending_addon_decl_path = None;
    addon_last_action_receipt =
      Observed.invalidate t.Runtime_state.addon_last_action_receipt;
    addon_slice = Observed.invalidate t.Runtime_state.addon_slice;
    browser_scene = Observed.invalidate t.Runtime_state.browser_scene;
    browser_screenshot = Observed.invalidate t.Runtime_state.browser_screenshot;
    browser_last_receipt = Observed.invalidate t.Runtime_state.browser_last_receipt;
    models = Models_store.invalidate t.Runtime_state.models;
    tool_usage = Tool_usage.invalidate ~now t.Runtime_state.tool_usage;
    tools_dashboard = Tool_dashboard.invalidate ~now t.Runtime_state.tools_dashboard;
    tool_quality = Observed.invalidate t.Runtime_state.tool_quality;
    tool_quality_absent = false;
    gate_tool_events = Observed.invalidate t.Runtime_state.gate_tool_events;
    gate_tool_events_absent = false;
    keeper_waiting_inventory = Observed.invalidate t.Runtime_state.keeper_waiting_inventory;
    keeper_waiting_inventory_absent_keepers = Runtime_state.String_set.empty;
    keeper_board_attention_status =
      Runtime_state.String_map.map Observed.invalidate t.Runtime_state.keeper_board_attention_status;
    mcp_tools_list = Observed.invalidate t.Runtime_state.mcp_tools_list;
    skills = Observed.invalidate t.Runtime_state.skills;
    skill_editor_sources = Observed.invalidate t.Runtime_state.skill_editor_sources;
    skill_editor_sources_absent = false;
    skill_editor_sources_auth_denied = false;
    skill_editor_tools = Observed.invalidate t.Runtime_state.skill_editor_tools;
    skill_editor_tools_absent = false;
    skill_editor_tools_auth_denied = false;
    skill_editor_loaded = Observed.invalidate t.Runtime_state.skill_editor_loaded;
    skill_editor_preview = Observed.invalidate t.Runtime_state.skill_editor_preview;
    async_requests = Observed.invalidate t.Runtime_state.async_requests;
    async_requests_absent = false;
    async_requests_auth_denied = false;
    prompts_catalog = Observed.invalidate t.Runtime_state.prompts_catalog;
    prompts_absent = false;
    presets_listing = Observed.invalidate t.Runtime_state.presets_listing;
    presets_absent = false;
    presets_auth_denied = false;
    preset_detail = Observed.invalidate t.Runtime_state.preset_detail;
    runtime_params = Observed.invalidate t.Runtime_state.runtime_params;
    runtime_params_absent = false;
    connectors = Observed.invalidate t.Runtime_state.connectors;
    browser_lane = Observed.invalidate t.Runtime_state.browser_lane;
    browser_tabs = Runtime_state.String_map.map Observed.invalidate t.Runtime_state.browser_tabs;
    lane_addons = Observed.invalidate t.Runtime_state.lane_addons;
    lane_addon_asks = Observed.invalidate t.Runtime_state.lane_addon_asks;
    addon_package_catalog = Observed.invalidate t.Runtime_state.addon_package_catalog;
    addon_package_preview = Observed.invalidate t.Runtime_state.addon_package_preview;
    mcp_clients = Observed.invalidate t.Runtime_state.mcp_clients;
  }
