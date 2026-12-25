open Masc_tui_core
open Masc_tui_protocol

let outer_margin_for = function
  | Model.Wide | Model.Standard -> 1
  | Model.Compact | Model.Micro -> 0

let full_inset_width m =
  let cols = max 0 m.Model.viewport.Model.cols in
  let margin = outer_margin_for m.Model.breakpoint in
  if margin <= 0 || cols <= margin * 2 then cols else cols - (margin * 2)

let inner_body_width m =
  let full = full_inset_width m in
  let sw = Sidebar_layout.effective_sidebar_width m in
  if Sidebar_layout.sidebar_docked m && full >= sw + 20 then
    max 0 (full - sw - Sidebar_layout.sidebar_gap)
  else full

let has_sub_tab_bar_for_model m =
  match Model.active_inspector m with
  | Some _ -> true
  | None -> (
      match m.Model.nav.Model.workspace with
      | Nav.Pulse -> false
      | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra -> true)

let vertical_chrome_bands m =
  let rows = max 0 m.Model.viewport.Model.rows in
  let top_rail_h = if rows >= 1 then 1 else 0 in
  let footer_h = if rows >= 2 then 1 else 0 in
  if Model.is_too_small_viewport m.Model.viewport || Model.equal_breakpoint m.Model.breakpoint Model.Micro
  then
    let body_h = max 0 (rows - top_rail_h - footer_h) in
    (top_rail_h, body_h, 0, 0)
  else
    let sub_h = if has_sub_tab_bar_for_model m && rows >= 5 then 1 else 0 in
    let top_h = top_rail_h + sub_h in
    let avail = max 0 (rows - top_h - footer_h) in
    let raw_comp_h =
      match Model.composer_mode m with
      | Model.Auto_folded_pill -> 0
      | Model.Collapsed_bar -> 1
      | Model.Expanded_multiline ->
          let max_h = max 2 (min 6 (rows / 4)) in
          let draft = Drafts.current_draft m.Model.drafts in
          Masc_tui_ui.Composer.expanded_height ~max_height:max_h ~draft:draft.text
            ~voice_active:(Drafts.is_voice_active m.Model.drafts)
            ~has_tray:(draft.attachments <> [] || draft.uploading_count > 0)
    in
    let comp_h = min raw_comp_h (max 0 (avail - 3)) in
    let approval_h =
      if Option.is_some (Fast_approval_strip.fast_approval_strip_item m) && avail - comp_h >= 4 then
        1
      else 0
    in
    let footer_sep_h =
      if
        Model.equal_breakpoint m.Model.breakpoint Model.Wide
        && rows >= 36
        && avail - comp_h - approval_h >= 24
      then 1
      else 0
    in
    let comp_y = rows - footer_h - footer_sep_h - comp_h in
    let approval_y = comp_y - approval_h in
    let body_h = max 0 (approval_y - top_h) in
    (top_h, body_h, comp_y, comp_h)

let inner_body_height m =
  let _, body_h, _, _ = vertical_chrome_bands m in
  body_h

let composer_rect m =
  let cols = max 0 m.Model.viewport.Model.cols in
  let _, _, comp_y, comp_h = vertical_chrome_bands m in
  if comp_h > 0 && cols > 0 then
    Some (Rect.make ~x:0 ~y:comp_y ~w:cols ~h:comp_h)
  else None

let body_top_y m =
  let rows = max 0 m.Model.viewport.Model.rows in
  let top_rail_h = if rows >= 1 then 1 else 0 in
  if Model.is_too_small_viewport m.Model.viewport || Model.equal_breakpoint m.Model.breakpoint Model.Micro
  then top_rail_h
  else
    let sub_h = if has_sub_tab_bar_for_model m && rows >= 5 then 1 else 0 in
    top_rail_h + sub_h

let sidebar_rect m =
  let cols = max 0 m.Model.viewport.Model.cols in
  let top_h = body_top_y m in
  let body_h = inner_body_height m in
  let margin = outer_margin_for m.Model.breakpoint in
  let full_w = full_inset_width m in
  let sw = Sidebar_layout.effective_sidebar_width m in
  if body_h <= 0 then None
  else if Sidebar_layout.sidebar_docked m && full_w >= sw + 20 then
    Some (Rect.make ~x:margin ~y:top_h ~w:sw ~h:body_h)
  else if Sidebar_layout.sidebar_drawer_open m && full_w >= 20 then
    let dw = min (sw + 2) (max 18 (cols - 4)) in
    let dx = margin in
    Some (Rect.make ~x:dx ~y:top_h ~w:dw ~h:body_h)
  else None

let body_rect m =
  let top_h = body_top_y m in
  let body_h = inner_body_height m in
  let margin = outer_margin_for m.Model.breakpoint in
  let full_w = full_inset_width m in
  let sw = Sidebar_layout.effective_sidebar_width m in
  if Sidebar_layout.sidebar_docked m && full_w >= sw + 20 then
    Rect.make
      ~x:(margin + sw + Sidebar_layout.sidebar_gap)
      ~y:top_h
      ~w:(max 0 (full_w - sw - Sidebar_layout.sidebar_gap))
      ~h:body_h
  else Rect.make ~x:margin ~y:top_h ~w:full_w ~h:body_h

let work_pipeline_has_linked_card m =
  (not (Model.is_zoomed_active m))
  && inner_body_width m >= 96 && inner_body_height m >= 15

let work_pipeline_verifs_visible m =
  work_pipeline_has_linked_card m
  && Work_store.filtered_verifications m.Model.work <> []
  && inner_body_height m >= 18

let is_work_goal_zoomed m =
  Option.is_none m.Model.nav.Model.overlay
  && Option.is_none (Model.active_inspector m)
  && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Work
  && Nav.equal_work_tab m.Model.work.active_tab Nav.Work_pipeline
  && Model.is_zoomed_active m

let is_work_task_zoomed m =
  Option.is_none m.Model.nav.Model.overlay
  && Option.is_none (Model.active_inspector m)
  && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Work
  && Nav.equal_work_tab m.Model.work.active_tab Nav.Work_tasks
  && Model.is_zoomed_active m

let has_preserved_ask_return (nav : Model.nav_state) =
  let has_ask_in_inspector_return = function
    | Some (_, _, ov) -> Option.equal Nav.equal_overlay ov (Some Nav.Ask_answer)
    | None -> false
  in
  has_ask_in_inspector_return nav.Model.inspector_return
  || List.exists
       (fun (f : Model.workspace_return_frame) ->
         Option.equal Nav.equal_overlay f.Model.overlay (Some Nav.Ask_answer)
         || has_ask_in_inspector_return f.Model.inspector_return)
       nav.Model.workspace_return_stack

let detail_visible m =
  if Model.is_too_small_viewport m.Model.viewport || Model.equal_breakpoint m.Model.breakpoint Model.Micro then
    false
  else if Option.is_some (Model.active_inspector m) then true
  else if
    Model.is_zoomed_active { m with Model.nav = { m.Model.nav with Model.overlay = None } }
  then true
  else
    match m.Model.nav.Model.workspace with
    | Nav.Pulse -> false
    | Nav.Keepers -> Model.uses_keeper_split ~width:(inner_body_width m) m
    | Nav.Knowledge -> true
    | Nav.Work -> (
        match m.Model.work.active_tab with
        | Nav.Work_inbox -> (
            match m.Model.work.inbox_subview with
            | Work_store.Inbox_rules -> true
            | Work_store.Inbox_history -> false
            | Work_store.Inbox_queue ->
                Option.is_some
                  (Attention.current_filtered_item ~query:m.Model.work.filter_query
                     m.Model.attention))
        | Nav.Work_pipeline
        | Nav.Work_tasks
        | Nav.Work_schedules
        | Nav.Work_candle_scorecard
        | Nav.Work_harness ->
            true)
    | Nav.Runtime -> (
        match m.Model.runtime.active_tab with
        | Nav.Runtime_models | Nav.Runtime_job_runs | Nav.Runtime_efficiency_spend ->
            false
        | Nav.Runtime_tools_usage -> (
            match m.Model.runtime.tools_subview with
            | Runtime_state.Tools_keeper_skills
            | Runtime_state.Tools_quality_gate
            | Runtime_state.Tools_prompts_presets ->
                true
            | Runtime_state.Tools_usage_calls
            | Runtime_state.Tools_catalog_tree ->
                false)
        | Nav.Runtime_connectors
        | Nav.Runtime_addons_browser ->
            true)
    | Nav.Infra -> (
        match m.Model.infra.active_tab with
        | Nav.Infra_sandboxes -> inner_body_width m >= 100
        | Nav.Infra_repos_changes
        | Nav.Infra_activity_logs
        | Nav.Infra_code ->
            true)

let task_dive_has_two_main_panes m task_id =
  match
    List.find_opt
      (fun (tk : Wire_tasks.task) -> String.equal tk.id task_id)
      (Work_store.tasks m.Model.work)
  with
  | Some tk ->
      Option.is_some tk.description
      && Option.is_some (Work_store.verification_for_task ~task:tk m.Model.work)
  | None -> false

let dive_work_json_pane_index m =
  if not m.Model.infra.show_raw_json then None
  else
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        if inner_body_width m < 88 then Some 0 else Some 1
    | Some (Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) ->
        None
    | None ->
        if
          is_work_goal_zoomed m
          && Option.is_some (Work_store.selected_goal m.Model.work)
        then if inner_body_width m < 88 then Some 0 else Some 2
        else if is_work_task_zoomed m then
          match Work_store.selected_task m.Model.work with
          | None -> None
          | Some tk ->
              if inner_body_width m < 88 then Some 0
              else Some (if task_dive_has_two_main_panes m tk.id then 2 else 1)
        else None

let layout_breakpoint m =
  match m.Model.breakpoint with
  | Model.Wide -> Masc_tui_ui.Layout.Wide
  | Model.Standard -> Masc_tui_ui.Layout.Standard
  | Model.Compact -> Masc_tui_ui.Layout.Compact
  | Model.Micro -> Masc_tui_ui.Layout.Micro

let card_pad_x m ~width =
  Masc_tui_ui.Layout.card_pad_x_for_width (layout_breakpoint m) width

let keeper_preview_has_inner_split m =
  match Model.selected_keeper_name m with
  | None -> false
  | Some name -> (
      match m.Model.fleet.keeper_dive_tab with
      | Nav.Keeper_trace -> (
          let ks =
            Keeper_context_store.get_keeper ~keeper:name m.Model.keeper_context
          in
          match ks.trace_section with
          | Keeper_context_store.Trace_tool_calls -> true
          | Keeper_context_store.Trace_context -> (
              match ks.subtab with
              | Keeper_context_store.Ctx_exact_input
              | Keeper_context_store.Ctx_prompt_blocks ->
                  true
              | Keeper_context_store.Ctx_composition
              | Keeper_context_store.Ctx_flow
              | Keeper_context_store.Ctx_input_map
              | Keeper_context_store.Ctx_response ->
                  false)
          | Keeper_context_store.Trace_metrics_logs
          | Keeper_context_store.Trace_runtime ->
              false)
      | Nav.Keeper_chat
      | Nav.Keeper_memory
      | Nav.Keeper_work_sandbox
      | Nav.Keeper_config
      | Nav.Keeper_identity ->
          false)

let has_active_memory_reading m =
  let scope_opt =
    match Model.active_inspector m with
    | Some _ -> None
    | None -> (
        match m.Model.nav.Model.workspace with
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.Model.knowledge.active_tab
                 Nav.Knowledge_memory ->
            Some m.Model.knowledge.memory_diff_keeper
        | Nav.Keepers
          when Nav.equal_keeper_tab m.Model.fleet.keeper_dive_tab Nav.Keeper_memory -> (
            match Model.selected_keeper_name m with
            | Some name -> Some (Some name)
            | None -> None)
        | Nav.Pulse
        | Nav.Work
        | Nav.Keepers
        | Nav.Knowledge
        | Nav.Runtime
        | Nav.Infra ->
            None)
  in
  match scope_opt, m.Model.knowledge.memory_reading with
  | Some keeper_opt, Some entry ->
      Knowledge_memory_reading.memory_reading_matches_scope ~keeper_opt entry
  | (Some _ | None), (Some _ | None) -> false

let focusable_pane_count m =
  if Model.is_too_small_viewport m.Model.viewport || Model.equal_breakpoint m.Model.breakpoint Model.Micro then
    1
  else
    match m.Model.nav.Model.overlay with
    | Some (Nav.Settings _) ->
        if Config_store.is_two_pane_width ~cols:m.Model.viewport.Model.cols then 2 else 1
    | Some
        ( Nav.Palette
        | Nav.Account
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.System_gate _ ) ->
        1
    | None -> (
        match Model.active_inspector m with
        | Some (Nav.Verification_inspector _) ->
            if m.Model.infra.show_raw_json && inner_body_width m >= 88 then 2 else 1
        | Some (Nav.Tool_inspector _) -> 2
        | Some (Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) -> 1
        | None ->
            if Model.is_zoomed_active m then
              match m.Model.nav.Model.workspace with
              | Nav.Keepers when keeper_preview_has_inner_split m -> 2
              | Nav.Work -> (
                  match m.Model.work.active_tab with
                  | Nav.Work_pipeline -> (
                      match Work_store.selected_goal m.Model.work with
                      | None -> 1
                      | Some _ ->
                          if m.Model.infra.show_raw_json then
                            if inner_body_width m >= 88 then 3 else 1
                          else 2)
                  | Nav.Work_tasks -> (
                      match Work_store.selected_task m.Model.work with
                      | None -> 1
                      | Some tk ->
                          if m.Model.infra.show_raw_json && inner_body_width m < 88
                          then 1
                          else
                            let main_panes =
                              if task_dive_has_two_main_panes m tk.id then 2
                              else 1
                            in
                            let json_panes =
                              if
                                m.Model.infra.show_raw_json
                                && inner_body_width m >= 88
                              then 1
                              else 0
                            in
                            main_panes + json_panes)
                  | Nav.Work_schedules
                  | Nav.Work_inbox
                  | Nav.Work_candle_scorecard
                  | Nav.Work_harness ->
                      1)
              | Nav.Pulse
              | Nav.Keepers
              | Nav.Knowledge
              | Nav.Runtime
              | Nav.Infra ->
                  1
            else
          match m.Model.nav.Model.workspace with
          | Nav.Pulse -> List.length (Model.pulse_panes m)
          | Nav.Work -> (
              match m.Model.work.active_tab with
              | Nav.Work_pipeline ->
                  if work_pipeline_has_linked_card m then 3 else 2
              | Nav.Work_tasks | Nav.Work_schedules -> 2
              | Nav.Work_inbox -> (
                  match m.Model.work.inbox_subview with
                  | Work_store.Inbox_rules -> 2
                  | Work_store.Inbox_history -> 1
                  | Work_store.Inbox_queue ->
                      if
                        Option.is_some
                          (Attention.current_filtered_item
                             ~query:m.Model.work.filter_query m.Model.attention)
                      then 2
                      else 1)
              | Nav.Work_candle_scorecard -> 2
              | Nav.Work_harness -> 2)
          | Nav.Knowledge -> 2
          | Nav.Keepers ->
              if Model.is_personal_keepers_mode m then
                if inner_body_width m >= 88 then 2 else 1
              else
                let empty_filter =
                  String.equal (String.trim m.Model.fleet.filter_query) ""
                in
                let has_roster_or_loading =
                  (if empty_filter then
                     match Observed.to_option m.Model.fleet.keepers with
                     | Some (_ :: _) -> true
                     | Some [] | None -> not (Observed.is_value m.Model.fleet.keepers)
                   else
                     Fleet_roster.filtered_keepers m.Model.fleet <> []
                     || Fleet_roster.companies_nav_rows m.Model.fleet <> [])
                  || Option.is_some (Model.selected_keeper_name m)
                in
                if
                  (Model.equal_breakpoint m.Model.breakpoint Model.Wide
                   || Model.equal_breakpoint m.Model.breakpoint Model.Standard)
                  && inner_body_width m >= 104
                  && has_roster_or_loading
                then if keeper_preview_has_inner_split m then 3 else 2
                else 1
          | Nav.Runtime -> (
              match m.Model.runtime.active_tab with
              | Nav.Runtime_models | Nav.Runtime_job_runs | Nav.Runtime_efficiency_spend
                ->
                  1
              | Nav.Runtime_tools_usage -> (
                  match m.Model.runtime.tools_subview with
                  | Runtime_state.Tools_keeper_skills
                  | Runtime_state.Tools_quality_gate
                  | Runtime_state.Tools_prompts_presets ->
                      2
                  | Runtime_state.Tools_usage_calls
                  | Runtime_state.Tools_catalog_tree ->
                      1)
              | Nav.Runtime_connectors -> 3
              | Nav.Runtime_addons_browser -> 2)
          | Nav.Infra -> (
              match m.Model.infra.active_tab with
              | Nav.Infra_sandboxes ->
                  if inner_body_width m >= 100 then 2 else 1
              | Nav.Infra_code -> 2
              | Nav.Infra_activity_logs ->
                  if m.Model.infra.acting_rail_open
                     && inner_body_width m >= Activity_log_layout.acting_min_width
                  then 3
                  else 2
              | Nav.Infra_repos_changes ->
                  if Infra_store.repo_changes m.Model.infra <> [] then 3 else 2))

let split_h_ratio ~(gap : int) (r : Rect.t) (ratio : float) : Rect.t * Rect.t =
  let avail = max 0 (r.w - gap) in
  let lw = int_of_float (float_of_int avail *. ratio) in
  let lw = max 0 (min avail lw) in
  let rw = max 0 (avail - lw) in
  ( Rect.make ~x:r.x ~y:r.y ~w:lw ~h:r.h
  , Rect.make ~x:(r.x + lw + gap) ~y:r.y ~w:rw ~h:r.h )

let split_v_ratio ~(gap : int) (r : Rect.t) (ratio : float) : Rect.t * Rect.t =
  let avail = max 0 (r.h - gap) in
  let th = int_of_float (float_of_int avail *. ratio) in
  let th = max 0 (min avail th) in
  let bh = max 0 (avail - th) in
  ( Rect.make ~x:r.x ~y:r.y ~w:r.w ~h:th
  , Rect.make ~x:r.x ~y:(r.y + th + gap) ~w:r.w ~h:bh )

(* The Connectors screen draws the connector list above the selected
   connector's bindings in its left column, and the mouse hit test splits that
   column the same way. A card needs five rows; when two cards and their gap do
   not fit, only the one [show_bindings] names is drawn. *)
let connector_card_min_h = 5
let connector_split_min_h = (2 * connector_card_min_h) + 1

let connector_column_rects ~bp ~show_bindings m (rect : Rect.t) =
  if rect.h >= connector_split_min_h then
    let list_h =
      Masc_tui_ui.Layout.adaptive_list_height
        ~items:(List.length (Runtime_connectors_store.filtered_connectors m.Model.runtime))
        ~min_h:connector_card_min_h
        ~max_h:(Int.max connector_card_min_h (rect.h / 2))
        ()
    in
    match
      Masc_tui_ui.Layout.split_v_bp bp rect
        [ Masc_tui_ui.Layout.Fixed list_h; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ list; bindings ] -> (list, bindings)
    | _ -> (rect, Rect.empty)
  else if show_bindings then (Rect.empty, rect)
  else (rect, Rect.empty)

let pane_rects m =
  let br = body_rect m in
  let gap_h = match m.Model.breakpoint with Model.Wide -> 2 | Model.Standard | Model.Compact | Model.Micro -> 1 in
  let gap_v = match m.Model.breakpoint with Model.Wide | Model.Standard -> 1 | Model.Compact | Model.Micro -> 0 in
  let is_compact = Model.equal_breakpoint m.Model.breakpoint Model.Compact in
  let split2 ~left_ratio ~top_ratio r =
    if is_compact then split_v_ratio ~gap:gap_v r top_ratio
    else split_h_ratio ~gap:gap_h r left_ratio
  in
  let split_v_fixed ~(gap : int) (r : Rect.t) (top_h : int) : Rect.t * Rect.t =
    let th = max 0 (min r.h top_h) in
    let bh = max 0 (r.h - th - gap) in
    ( Rect.make ~x:r.x ~y:r.y ~w:r.w ~h:th
    , Rect.make ~x:r.x ~y:(r.y + th + gap) ~w:r.w ~h:bh )
  in
  let split_keeper_inner tab (r : Rect.t) =
    match tab with
    | Nav.Keeper_trace -> (
        let trace_sec =
          match Model.selected_keeper_name m with
          | Some name ->
              (Keeper_context_store.get_keeper ~keeper:name m.Model.keeper_context)
                .trace_section
          | None -> Keeper_context_store.Trace_context
        in
        match trace_sec with
        | Keeper_context_store.Trace_tool_calls ->
            if r.w >= 76 then split_h_ratio ~gap:2 r 0.50
            else split_v_ratio ~gap:1 r 0.46
        | Keeper_context_store.Trace_context ->
            if r.w >= 72 then split_h_ratio ~gap:2 r 0.44
            else split_v_ratio ~gap:1 r 0.48
        | Keeper_context_store.Trace_metrics_logs
        | Keeper_context_store.Trace_runtime ->
            (r, Rect.empty))
    | Nav.Keeper_chat
    | Nav.Keeper_memory
    | Nav.Keeper_work_sandbox
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        (r, Rect.empty)
  in
  let n = focusable_pane_count m in
  if n <= 1 || Rect.is_empty br then [ br ]
  else
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        if m.Model.infra.show_raw_json && inner_body_width m >= 88 then
          let ratio =
            Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.58 m
          in
          let l, r = split_h_ratio ~gap:gap_h br ratio in
          [ l; r ]
        else [ br ]
    | Some (Nav.Tool_inspector _) ->
        let top_h = Sidebar_layout.tool_inspector_top_height ~body_h:br.h in
        let t, b = split_v_fixed ~gap:gap_v br top_h in
        [ t; b ]
    | Some (Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) ->
        [ br ]
    | None -> (
        if Model.is_zoomed_active m then
          if
            Nav.equal_workspace m.Model.nav.Model.workspace Nav.Keepers
            && keeper_preview_has_inner_split m
          then
            let l, r = split_keeper_inner m.Model.fleet.keeper_dive_tab br in
            [ l; r ]
          else if is_work_goal_zoomed m || is_work_task_zoomed m then
            if m.Model.infra.show_raw_json && inner_body_width m >= 88 then
              let ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.58 m
              in
              let l, r = split_h_ratio ~gap:gap_h br ratio in
              if n >= 3 then
                let lt, lb = split_v_ratio ~gap:0 l 0.5 in
                [ lt; lb; r ]
              else [ l; r ]
            else
              let t, b = split_v_ratio ~gap:0 br 0.5 in
              [ t; b ]
          else [ br ]
        else
        match m.Model.nav.Model.workspace with
        | Nav.Pulse ->
            let work_r =
              match m.Model.breakpoint with
              | (Model.Wide | Model.Standard) when br.h >= 24 ->
                  Rect.make ~x:br.x ~y:(br.y + 1) ~w:br.w ~h:(br.h - 1)
              | Model.Wide | Model.Standard | Model.Compact | Model.Micro -> br
            in
            let hero_h =
              match m.Model.breakpoint with
              | Model.Wide | Model.Standard -> min 4 work_r.h
              | Model.Compact | Model.Micro -> min 3 work_r.h
            in
            let below_hero =
              Rect.make ~x:work_r.x ~y:(work_r.y + hero_h) ~w:work_r.w
                ~h:(max 0 (work_r.h - hero_h))
            in
            let main_r =
              if gap_v > 0 && below_hero.h > gap_v + 4 then
                Rect.make ~x:below_hero.x ~y:(below_hero.y + gap_v)
                  ~w:below_hero.w ~h:(below_hero.h - gap_v)
              else below_hero
            in
            let panes = Model.pulse_panes m in
            let has_attn =
              List.exists (Model.equal_pulse_pane Model.Pulse_attention) panes
            in
            let attn_n = Attention.count m.Model.attention in
            let groups_n =
              max 1 (List.length (Fleet_roster.company_groups m.Model.fleet))
            in
            let attn_h_for max_rows =
              if attn_n = 0 then 1 else min max_rows (max 4 (attn_n + 2))
            in
            if is_compact then
              let a_h = attn_h_for 4 in
              let comp_h = min 9 (max 6 (groups_n + 3)) in
              let a_r, rem1 = split_v_fixed ~gap:0 main_r a_h in
              let c_r, rem2 = split_v_fixed ~gap:0 rem1 (min rem1.h comp_h) in
              let g_h = min (max 0 rem2.h) (if rem2.h >= 8 then 5 else 4) in
              let g_r, w_r = split_v_fixed ~gap:0 rem2 g_h in
              if has_attn then [ a_r; c_r; g_r; w_r ] else [ c_r; g_r; w_r ]
            else
              let pulse_ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:main_r.w ~base:0.46 m
              in
              let left_col, right_col =
                split_h_ratio ~gap:gap_h main_r pulse_ratio
              in
              let a_h =
                attn_h_for (if Model.equal_breakpoint m.Model.breakpoint Model.Wide then 7 else 5)
              in
              let comp_h = min 12 (max 8 (groups_n + 4)) in
              let a_r, rem1 = split_v_fixed ~gap:gap_v left_col a_h in
              let c_h =
                min (max 0 (rem1.h - gap_v - 4)) (max 7 comp_h) |> max 0
              in
              let c_r, g_r = split_v_fixed ~gap:gap_v rem1 c_h in
              if has_attn then [ a_r; c_r; g_r; right_col ]
              else [ c_r; g_r; right_col ]
        | Nav.Work -> (
            match m.Model.work.active_tab with
            | Nav.Work_pipeline ->
                let body =
                  Rect.make ~x:br.x ~y:(br.y + 1) ~w:br.w ~h:(max 0 (br.h - 1))
                in
                let left_ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:body.w ~base:0.46 m
                in
                let l, r = split2 ~left_ratio ~top_ratio:0.52 body in
                if work_pipeline_has_linked_card m then
                  let l_top, l_bot = split_v_ratio ~gap:gap_v l 0.54 in
                  [ l_top; l_bot; r ]
                else [ l; r ]
            | Nav.Work_tasks ->
                let body =
                  Rect.make ~x:br.x ~y:(br.y + 1) ~w:br.w ~h:(max 0 (br.h - 1))
                in
                let a, b =
                  if body.w >= 96 then
                    let ratio =
                      Sidebar_layout.effective_split_ratio_for_width ~total_w:body.w ~base:0.54 m
                    in
                    split_h_ratio ~gap:gap_h body ratio
                  else split_v_ratio ~gap:gap_v body 0.52
                in
                [ a; b ]
            | Nav.Work_schedules ->
                let a, b =
                  if br.w >= 96 then
                    let ratio =
                      Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.60 m
                    in
                    split_h_ratio ~gap:gap_h br ratio
                  else split_v_ratio ~gap:gap_v br 0.58
                in
                [ a; b ]
            | Nav.Work_inbox ->
                let base_ratio =
                  match m.Model.work.inbox_subview with
                  | Work_store.Inbox_rules -> 0.56
                  | Work_store.Inbox_history -> 0.42
                  | Work_store.Inbox_queue ->
                      if
                        Option.is_some
                          (Attention.current_filtered_item
                             ~query:m.Model.work.filter_query m.Model.attention)
                      then 0.42
                      else 0.56
                in
                let left_ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:base_ratio m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.45 br in
                [ a; b ]
            | Nav.Work_candle_scorecard ->
                let kpi_h = if br.h >= 22 then 5 else 0 in
                let main_r =
                  Rect.make ~x:br.x ~y:(br.y + kpi_h) ~w:br.w
                    ~h:(max 0 (br.h - kpi_h))
                in
                let left_r =
                  if main_r.w >= 96 then
                    let ratio =
                      Sidebar_layout.effective_split_ratio_for_width ~total_w:main_r.w
                        ~base:0.56 m
                    in
                    fst (split_h_ratio ~gap:gap_h main_r ratio)
                  else main_r
                in
                let bal_r, ev_r = split_v_ratio ~gap:gap_v left_r 0.54 in
                [ bal_r; ev_r ]
            | Nav.Work_harness ->
                let left_ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.48 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.48 br in
                [ a; b ])
        | Nav.Knowledge ->
            let base, min_ratio, max_ratio, top_ratio =
              match m.Model.knowledge.active_tab with
              | Nav.Knowledge_board -> (0.48, 0.24, 0.72, 0.54)
              | Nav.Knowledge_wiki -> (0.38, 0.24, 0.62, 0.48)
              | Nav.Knowledge_artifacts -> (0.44, 0.24, 0.72, 0.48)
              | Nav.Knowledge_memory -> (0.48, 0.24, 0.72, 0.48)
              | Nav.Knowledge_studio -> (0.48, 0.24, 0.72, 0.48)
            in
            let left_ratio =
              Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base ~min_ratio
                ~max_ratio m
            in
            let a, b = split2 ~left_ratio ~top_ratio br in
            [ a; b ]
        | Nav.Keepers ->
            if Model.is_personal_keepers_mode m then
              let l, r = split_h_ratio ~gap:gap_h br 0.36 in
              [ l; r ]
            else
              let left_w = Sidebar_layout.keeper_split_left_width ~total_w:br.w ~gap:gap_h m in
              let lw = min br.w left_w in
              let l = Rect.make ~x:br.x ~y:br.y ~w:lw ~h:br.h in
              let r =
                Rect.make ~x:(br.x + lw + gap_h) ~y:br.y
                  ~w:(max 0 (br.w - lw - gap_h)) ~h:br.h
              in
              if n = 3 then
                let rl, rr = split_keeper_inner m.Model.fleet.keeper_dive_tab r in
                [ l; rl; rr ]
              else [ l; r ]
        | Nav.Runtime -> (
            let base, top_ratio =
              match m.Model.runtime.active_tab with
              | Nav.Runtime_models
              | Nav.Runtime_job_runs
              | Nav.Runtime_efficiency_spend ->
                  (0.48, 0.48)
              | Nav.Runtime_tools_usage -> (
                  match m.Model.runtime.tools_subview with
                  | Runtime_state.Tools_prompts_presets -> (0.46, 0.48)
                  | Runtime_state.Tools_usage_calls -> (0.62, 0.48)
                  | Runtime_state.Tools_keeper_skills
                  | Runtime_state.Tools_quality_gate ->
                      (0.52, 0.50)
                  | Runtime_state.Tools_catalog_tree -> (0.48, 0.48))
              | Nav.Runtime_connectors -> (0.50, 0.52)
              | Nav.Runtime_addons_browser -> (0.52, 0.50)
            in
            let left_ratio =
              Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base m
            in
            let a, b = split2 ~left_ratio ~top_ratio br in
            match m.Model.runtime.active_tab with
            | Nav.Runtime_connectors ->
                let list, bindings =
                  connector_column_rects ~bp:(layout_breakpoint m)
                    ~show_bindings:(Int.equal m.Model.nav.Model.pane_index 1) m a
                in
                [ list; bindings; b ]
            | Nav.Runtime_models
            | Nav.Runtime_efficiency_spend
            | Nav.Runtime_job_runs
            | Nav.Runtime_tools_usage
            | Nav.Runtime_addons_browser ->
                [ a; b ])
        | Nav.Infra -> (
            match m.Model.infra.active_tab with
            | Nav.Infra_sandboxes ->
                let top_h =
                  Sandbox_inspection.summary_height ~wide:(br.w >= 100) m.Model.infra
                in
                let _, body = split_v_fixed ~gap:gap_v br top_h in
                let a, b =
                  split_h_ratio ~gap:gap_h body
                    (Sidebar_layout.effective_split_ratio_for_width ~total_w:body.w ~base:0.60 m)
                in
                [ a; b ]
            | Nav.Infra_activity_logs when n = 3 -> (
                let left_r, mid_r =
                  Sidebar_layout.activity_logs_three_pane_ratios ~total_w:br.w m
                in
                match
                  Masc_tui_ui.Layout.split_h ~gap:gap_h br
                    [
                      Masc_tui_ui.Layout.Ratio left_r;
                      Masc_tui_ui.Layout.Ratio mid_r;
                      Masc_tui_ui.Layout.Flex 1;
                    ]
                with
                | [ left; mid; right ] -> [ left; mid; right ]
                | _ ->
                    let left, rest = split_h_ratio ~gap:gap_h br left_r in
                    let mid, right = split_h_ratio ~gap:gap_h rest 0.64 in
                    [ left; mid; right ])
            | Nav.Infra_repos_changes when n = 3 ->
                let ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.42 m
                in
                let left, right = split_h_ratio ~gap:gap_h br ratio in
                let l_top, l_bot = split_v_ratio ~gap:gap_v left 0.52 in
                [ l_top; l_bot; right ]
            | Nav.Infra_code ->
                let left_ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.32 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.42 br in
                [ a; b ]
            | Nav.Infra_activity_logs ->
                let left_ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.62 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.56 br in
                [ a; b ]
            | Nav.Infra_repos_changes ->
                let left_ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.42 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.46 br in
                [ a; b ]))
