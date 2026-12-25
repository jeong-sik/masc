open Masc_tui_core
open Masc_tui_protocol

let tool_series_buckets_max_scroll ~bp ~model ~rect ~buckets_n =
  if Rect.is_empty rect then 0
  else
    let buckets = Surface_frame.ui_card_inner (Runtime_panes.usage ~bp rect model).buckets in
    max 0 (buckets_n - max 1 (buckets.h - 2))

let card_text ~bp card =
  Surface_frame.ui_card_inner card |> Surface_frame.ui_pad_content ~bp

let runtime_tools_keeper_pane0_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let panes = Runtime_panes.keeper_skills ~bp (Surface_frame.ui_body_rect m) m in
  let lc = card_text ~bp panes.list in
  if Rect.is_empty lc then 0
  else
    let data = Option.bind (Model.tools_surface_keeper m) (fun keeper ->
      Observed.to_option (Tool_dashboard.surface ~keeper m.runtime.tools_dashboard)) in
    match data with
    | Some (Wire_tool_catalog.Keeper_surface_available s) ->
        let hdr_rows =
          3
          + (if s.skills_left_out <> [] then 1 else 0)
          + (if s.lane_addon_conflicts <> [] then 1 else 0)
          + (if lc.h >= 8 then 1 else 0)
          + 1
        in
        let vis = max 1 (lc.h - hdr_rows) in
        max 0 (List.length s.tools - vis)
    | Some (Keeper_surface_unavailable _) | None -> 0

let runtime_tools_quality_pane0_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let panes = Runtime_panes.quality_gate ~bp (Surface_frame.ui_body_rect m) m in
  let lc = card_text ~bp panes.list in
  if Rect.is_empty lc then 0
  else
    match Observed.to_option m.runtime.tool_quality with
    | None -> 0
    | Some tq ->
        let total_lines =
          4 + Int.min 20 (List.length tq.by_tool)
          + (if tq.failure_categories = [] then 0
             else 2 + Int.min 12 (List.length tq.failure_categories))
          + (if tq.by_keeper = [] then 0
             else 2 + Int.min 10 (List.length tq.by_keeper))
          + (if tq.by_runtime = [] then 0
             else 2 + Int.min 10 (List.length tq.by_runtime))
        in
        max 0 (total_lines - lc.h)

let runtime_detail_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let detail_text (panes : Pane_split.t) = card_text ~bp panes.detail in
  match m.runtime.active_tab with
  | Nav.Runtime_models | Nav.Runtime_job_runs -> 0
  | Nav.Runtime_tools_usage -> (
      match m.runtime.tools_subview with
      (* The skills follow their selection. *)
      | Runtime_state.Tools_keeper_skills -> 0
      | Runtime_state.Tools_quality_gate ->
          let rc = detail_text (Runtime_panes.quality_gate ~bp br m) in
          let gate_n =
            match m.runtime.gate_tool_events with
            | Observed.Value { data = ev; _ } ->
                if ev.tool_rejections = [] then 2
                else 2 + Int.min 12 (List.length ev.tool_rejections)
            | Observed.Loading _ | Observed.Failed _ | Observed.Absent
            | Observed.Unreported ->
                1
          in
          let wait_n =
            match Model.tools_surface_keeper m with
            | None -> 0
            | Some keeper ->
                2
                +
                (match m.runtime.keeper_waiting_inventory with
                | Observed.Value { data = k, inv; _ }
                  when String.equal k keeper ->
                    if inv.rows = [] then 2
                    else 1 + Int.min 20 (List.length inv.rows)
                | Observed.Loading _ | Observed.Failed _ | Observed.Absent
                | Observed.Value _ | Observed.Unreported ->
                    1)
          in
          let total_lines = gate_n + wait_n in
          if Rect.is_empty rc then 0 else max 0 (total_lines - rc.h)
      | Runtime_state.Tools_prompts_presets ->
          let rc = detail_text (Runtime_panes.prompts_presets ~bp br m) in
          if Rect.is_empty rc then 0
          else
            let total_lines =
              List.length (Runtime_detail_lines.runtime_pp_detail_lines ~width:rc.w m)
            in
            max 0 (total_lines - rc.h)
      | Runtime_state.Tools_usage_calls ->
          let buckets_n = Tool_usage.bucket_count (Runtime_tools_store.selected_tool_usage m.runtime) in
          let _, body = Pane_split.under_bar br in
          tool_series_buckets_max_scroll ~bp ~model:m ~rect:body ~buckets_n
      | Runtime_state.Tools_catalog_tree -> 0)
  | Nav.Runtime_addons_browser when m.runtime.addon_catalog_mode -> (
      match Runtime_addons_store.selected_addon_catalog_entry m.runtime with
      | Some (Wire_lane_addon_packages.Catalog_package { manifest_path; _ }) -> (
          match Runtime_addons_store.addon_preview_for ~manifest_path m.runtime with
          | None -> 0
          | Some preview ->
              let rc = detail_text (Runtime_panes.addons ~bp br m) in
              if Rect.is_empty rc then 0
              else
                let total =
                  List.length (Runtime_detail_lines.addon_catalog_preview_lines ~width:rc.w preview)
                in
                max 0 (total - max 1 rc.h))
      | Some (Wire_lane_addon_packages.Catalog_issue _)
      | None ->
          0)
  | Nav.Runtime_efficiency_spend
  | Nav.Runtime_connectors
  | Nav.Runtime_addons_browser ->
      0

let runtime_pane_max_scroll ~pane_index (m : Model.t) =
  if pane_index <> 0 then runtime_detail_max_scroll m
  else
    match m.runtime.active_tab with
    | Nav.Runtime_tools_usage -> (
        match m.runtime.tools_subview with
        | Runtime_state.Tools_keeper_skills ->
            runtime_tools_keeper_pane0_max_scroll m
        | Runtime_state.Tools_quality_gate ->
            runtime_tools_quality_pane0_max_scroll m
        | Runtime_state.Tools_usage_calls
        | Runtime_state.Tools_catalog_tree
        | Runtime_state.Tools_prompts_presets ->
            runtime_detail_max_scroll m)
    | Nav.Runtime_models
    | Nav.Runtime_efficiency_spend
    | Nav.Runtime_job_runs
    | Nav.Runtime_connectors
    | Nav.Runtime_addons_browser ->
        runtime_detail_max_scroll m
