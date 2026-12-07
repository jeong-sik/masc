open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_reads
open Update_action_steps

let toggle_expand ~now (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Settings _) -> (
      (* Space in Settings is strictly local-only and never emits any HTTP
         POST (no Post_config_patch, no Post_tui_preference). In Pane_tree
         it expands/collapses tree groups; in Pane_inspector it toggles
         local Field_bool values (staged for [Ctrl+S]). Enum values such as
         tui.theme/tui.language/tui.board_sort use [←→] or [Enter]. *)
      let two_pane = Config_store.is_two_pane_width ~cols:m.viewport.cols in
      let cfg0 =
        if not two_pane then
          Config_store.set_pane Config_store.Pane_inspector m.config
        else m.config
      in
      match cfg0.settings_pane with
      | Config_store.Pane_tree ->
          let config = Config_store.toggle_tree_node cfg0 in
          let nav =
            { m.nav with overlay = Some (Nav.Settings config.active_tab) }
          in
          ({ m with nav; config }, [])
      | Config_store.Pane_inspector -> (
          match Config_store.selected_field cfg0 with
          | Some { writable = true; kind = Wire_config.Field_bool; _ } -> (
              match Config_store.step_selected_field ~delta:1 cfg0 with
              | Ok (config, true) -> ({ m with config }, [])
              | Ok _ | Error _ -> (m, []))
          | Some
              {
                kind =
                  ( Wire_config.Field_bool
                  | Wire_config.Field_int _
                  | Wire_config.Field_float _
                  | Wire_config.Field_string
                  | Wire_config.Field_text
                  | Wire_config.Field_enum _
                  | Wire_config.Field_string_list
                  | Wire_config.Field_structured
                  | Wire_config.Field_secret );
                _;
              }
          | None ->
              (m, [])))
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | None -> (m, [])
      | Some modal when modal.editing_free_text -> (m, [])
      | Some modal -> (
          match Model.ask_modal_current_row modal with
          | Some (Model.Ask_row_choice (idx, _)) ->
              ( {
                  m with
                  ask_modal =
                    Some (Model.ask_modal_toggle_or_select_choice idx modal);
                }
              , [] )
          | Some Model.Ask_row_free_text ->
              ( {
                  m with
                  ask_modal = Some (Model.ask_modal_enter_free_text modal);
                }
              , [] )
          | Some Model.Ask_row_skip ->
              ( {
                  m with
                  ask_modal = Some (Model.ask_modal_toggle_skip modal);
                }
              , [] )
          | None -> (m, [])))
  | Some Nav.Account -> (m, [])
  | Some Nav.Incidents ->
      let incidents =
        if m.incidents.zoomed then Incidents.toggle_raw_json m.incidents
        else Incidents.toggle_show_dismissed m.incidents
      in
      ({ m with incidents }, [])
  | Some
      ( Nav.Palette
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Help
      | Nav.System_gate _ ) ->
      (m, [])
  | None ->
      if Model.sidebar_has_focus m then
        (Model.toggle_active_sidebar_section m, [])
      else (
      match Model.active_inspector m with
      | Some (Nav.Verification_inspector _) ->
          let infra = Infra_store.toggle_raw_json m.infra in
          let pane_index =
            if infra.show_raw_json then m.nav.pane_index else 0
          in
          let next =
            {
              m with
              infra;
              nav = { m.nav with pane_index; json_scroll_offset = 0 };
            }
            |> Update_nav.clamp_for_pane
          in
          (next, [])
      | Some
          ( Nav.Tool_inspector _
          | Nav.Skill_inspector _
          | Nav.Exact_run_inspector _
          | Nav.File_inspector _ ) ->
          let inspector_fold =
            Model.toggle_fold_mode m.nav.inspector_fold
          in
          let next =
            { m with nav = { m.nav with inspector_fold } }
            |> Update_nav.clamp_for_pane
          in
          (next, [])
      | None -> (
          match m.nav.workspace with
          | Nav.Keepers ->
              if
                (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                     Nav.Keeper_chat
              then apply_toggle_turn_details ~now m
              else if
                (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                     Nav.Keeper_trace
              then
                match Model.selected_keeper_name m with
                | Some name ->
                    let ks =
                      Keeper_context_store.get_keeper ~keeper:name
                        m.keeper_context
                    in
                    if
                      Keeper_context_store.equal_trace_section
                        ks.trace_section
                        Keeper_context_store.Trace_tool_calls
                    then
                      Update_nav.keeper_enter_action ~name
                        ~tab:Nav.Keeper_trace m
                    else if
                      Keeper_context_store.equal_trace_section
                        ks.trace_section Keeper_context_store.Trace_context
                      && Keeper_context_store.equal_context_subtab ks.subtab
                           Keeper_context_store.Ctx_prompt_blocks
                    then
                      let keeper_context =
                        Keeper_context_store.cycle_prompt_blocks_mode
                          ~keeper:name m.keeper_context
                      in
                      let next = { m with keeper_context } in
                      (next, View_fetches.fetches_for_current_view next)
                    else (m, [])
                | None -> (m, [])
              else if
                (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                     Nav.Keeper_memory
              then
                if
                  Knowledge_store.equal_keeper_memory_subview
                    m.knowledge.keeper_memory_subview
                    Knowledge_store.Kmem_facts_tree
                then
                  match Model.selected_keeper_name m with
                  | Some name ->
                      Update_nav.keeper_enter_action ~name
                        ~tab:Nav.Keeper_memory m
                  | None -> (m, [])
                else (m, [])
              else if
                (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                     Nav.Keeper_identity
              then
                (* OAuth switch moved to explicit [a] / [Enter] so Space never POSTs. *)
                (m, [])
              else if m.nav.pane_index = 0 then
                match m.fleet.selected_collapsed_company with
                | Some company ->
                    ( {
                        m with
                        fleet =
                          Fleet_store.toggle_company_collapsed company
                            m.fleet;
                      }
                    , [] )
                | None -> (
                    match Fleet_store.selected_keeper_summary m.fleet with
                    | Some k ->
                        let group_key =
                          Fleet_store.group_key_of_keeper m.fleet k
                        in
                        ( {
                            m with
                            fleet =
                              Fleet_store.toggle_company_collapsed group_key
                                m.fleet;
                          }
                        , [] )
                    | None -> (m, []))
              else (m, [])
          | Nav.Knowledge -> (
              match m.knowledge.active_tab with
              | Nav.Knowledge_board -> (
                  (* Space strictly controls Succession Chain expand/collapse
                     for chains with >1 member! Signal-only toggle is on [s]. *)
                  match
                    Knowledge_store.selected_post_expandable_chain_root
                      m.knowledge
                  with
                  | Some root_id ->
                      ( {
                          m with
                          knowledge =
                            Knowledge_store.toggle_succession_chain ~root_id
                              m.knowledge;
                        }
                      , [] )
                  | None -> (m, []))
              | Nav.Knowledge_wiki
              | Nav.Knowledge_artifacts
              | Nav.Knowledge_memory ->
                  (m, []))
          | Nav.Runtime -> (
              match m.runtime.active_tab with
              | Nav.Runtime_failover_lanes ->
                  if Model.detail_pane_focused ~detail_index:1 m then
                    ( {
                        m with
                        infra = Infra_store.toggle_raw_json m.infra;
                        runtime =
                          { m.runtime with detail_scroll_offset = 0 };
                        nav = { m.nav with json_scroll_offset = 0 };
                      }
                    , [] )
                  else
                    ( {
                        m with
                        runtime =
                          Runtime_store.toggle_outside_lane_probes m.runtime;
                      }
                    , [] )
              | Nav.Runtime_addons_browser ->
                  if m.nav.pane_index = 1 && not m.runtime.addon_catalog_mode
                  then
                    ( {
                        m with
                        runtime =
                          Runtime_store.toggle_browser_right_focus m.runtime;
                      }
                    , [] )
                  else (m, [])
              | Nav.Runtime_tools_usage
                when Runtime_store.equal_tools_subview
                       m.runtime.tools_subview
                       Runtime_store.Tools_prompts_presets
                     && Model.detail_pane_focused ~detail_index:1 m ->
                  let detail_payload_fold =
                    Model.toggle_fold_mode m.nav.detail_payload_fold
                  in
                  let next =
                    { m with nav = { m.nav with detail_payload_fold } }
                    |> Update_nav.clamp_for_pane
                  in
                  (next, [])
              | Nav.Runtime_quotas_credits
              | Nav.Runtime_efficiency_spend
              | Nav.Runtime_fusion
              | Nav.Runtime_tools_usage
              | Nav.Runtime_connectors ->
                  (m, []))
          | Nav.Work -> (
              match m.work.active_tab with
              | Nav.Work_tasks ->
                  if
                    Model.is_work_task_zoomed m
                    || Model.detail_pane_focused ~detail_index:1 m
                  then
                    let infra = Infra_store.toggle_raw_json m.infra in
                    let next =
                      {
                        m with
                        infra;
                        nav = { m.nav with json_scroll_offset = 0 };
                      }
                      |> Update_nav.clamp_for_pane
                    in
                    (next, [])
                  else
                    let next =
                      {
                        m with
                        work = Work_store.cycle_task_status_filter m.work;
                      }
                    in
                    (next, [])
              | Nav.Work_pipeline ->
                  let detail_idx =
                    if Model.work_pipeline_has_linked_card m then 2 else 1
                  in
                  if
                    Model.is_work_goal_zoomed m
                    || Model.detail_pane_focused ~detail_index:detail_idx m
                  then
                    let infra = Infra_store.toggle_raw_json m.infra in
                    let next =
                      {
                        m with
                        infra;
                        nav = { m.nav with json_scroll_offset = 0 };
                      }
                      |> Update_nav.clamp_for_pane
                    in
                    (next, [])
                  else
                    let work = Work_store.cycle_goal_phase_filter m.work in
                    let lbl =
                      match work.goal_phase_filter with
                      | Work_store.Goal_filter_all ->
                          Say.make ~ko:"목표 필터: 전체" ~en:"Goals filter: All"
                      | Work_store.Goal_filter_active ->
                          Say.make ~ko:"목표 필터: 진행 중" ~en:"Goals filter: Active"
                      | Work_store.Goal_filter_verifying ->
                          Say.make ~ko:"목표 필터: 검증/확인" ~en:"Goals filter: Verifying"
                      | Work_store.Goal_filter_held ->
                          Say.make ~ko:"목표 필터: 보류/차단" ~en:"Goals filter: Held"
                      | Work_store.Goal_filter_closed ->
                          Say.make ~ko:"목표 필터: 완료/중단" ~en:"Goals filter: Closed"
                    in
                    ( Model.with_toast ~now ~level:Model.Toast_info lbl
                        { m with work }
                    , [] )
              | Nav.Work_schedules
              | Nav.Work_inbox
              | Nav.Work_candle_scorecard
              | Nav.Work_harness ->
                  (m, []))
          | Nav.Infra -> (
              match m.infra.active_tab with
              | Nav.Infra_activity_logs
                when Model.detail_pane_focused ~detail_index:1 m ->
                  let detail_payload_fold =
                    Model.toggle_fold_mode m.nav.detail_payload_fold
                  in
                  let next =
                    { m with nav = { m.nav with detail_payload_fold } }
                    |> Update_nav.clamp_for_pane
                  in
                  (next, [])
              | Nav.Infra_activity_logs
                when not (Model.is_zoomed_active m) ->
                  ( {
                      m with
                      infra = Infra_store.cycle_log_level_filter m.infra;
                    }
                  , [] )
              | Nav.Infra_activity_logs -> (m, [])
              | Nav.Infra_code
                when m.nav.pane_index = 0
                     && not (Model.is_zoomed_active m)
                -> (
                  match Infra_store.selected_code_tree_node m.infra with
                  | Some node when node.has_children ->
                      let was_expanded =
                        Infra_store.String_set.mem node.path
                          m.infra.code.expanded_dirs
                      in
                      let infra =
                        Infra_store.toggle_code_dir node.path m.infra
                      in
                      let cmds =
                        if
                          (not was_expanded)
                          && not
                               (Infra_store.String_map.mem node.path
                                  infra.code.children_by_dir)
                        then
                          [
                            Cmd.Http_get
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Get_workspace_children
                                    {
                                      scope = m.infra.code.scope;
                                      dir = node.path;
                                    };
                              };
                          ]
                        else []
                      in
                      ({ m with infra }, cmds)
                  | Some _ | None -> (m, []))
              | Nav.Infra_sandboxes
                when Model.detail_pane_focused ~detail_index:1 m ->
                  ( {
                      m with
                      infra =
                        {
                          (Infra_store.toggle_raw_json m.infra) with
                          detail_scroll_offset = 0;
                        };
                      nav = { m.nav with json_scroll_offset = 0 };
                    }
                  , [] )
              | Nav.Infra_code
              | Nav.Infra_sandboxes
              | Nav.Infra_repos_changes ->
                  (m, []))
          | Nav.Pulse -> (m, [])))

let cycle_memory_view ~now (m : Model.t) =
  if Option.is_some (Memory_diagram.active_diagram m) then
    Update_nav.cycle_memory_diagram_kind ~now m
  else
  let trace_keeper_opt =
    if
      Option.is_none m.nav.overlay
      && (not (Model.sidebar_has_focus m))
      && Option.is_none (Model.active_inspector m)
      && Nav.equal_workspace m.nav.workspace Nav.Keepers
      && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
      && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
    then Model.selected_keeper_name m
    else None
  in
  (match trace_keeper_opt with
  | Some keeper ->
      let keeper_context =
        Keeper_context_store.cycle_trace_section ~keeper ~delta:1
          m.keeper_context
      in
      let next = { m with keeper_context } |> Update_nav.clamp_for_pane in
      (next, View_fetches.fetches_for_current_view next)
  | None ->
      let in_memory =
        Option.is_none m.nav.overlay
        && (not (Model.sidebar_has_focus m))
        &&
        match Model.active_inspector m with
        | Some _ -> false
        | None -> (
            match m.nav.workspace with
            | Nav.Knowledge ->
                Nav.equal_knowledge_tab m.knowledge.active_tab
                  Nav.Knowledge_memory
                && Knowledge_store.equal_memory_subview
                     m.knowledge.memory_subview
                     Knowledge_store.Mem_diff_flow
            | Nav.Keepers ->
                Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                  Nav.Keeper_memory
            | Nav.Pulse | Nav.Work | Nav.Runtime | Nav.Infra -> false)
      in
      if in_memory then
        let knowledge =
          Knowledge_store.cycle_memory_view_mode m.knowledge
        in
        let nav =
          if Nav.equal_workspace m.nav.workspace Nav.Keepers then
            { m.nav with keeper_detail_scroll_offset = 0 }
          else m.nav
        in
        let next = { m with nav; knowledge } in
        (next, View_fetches.fetches_for_current_view next)
      else (m, []))

let toggle_memory_sort (m : Model.t) =
  let in_memory =
    Option.is_none m.nav.overlay
    && (not (Model.sidebar_has_focus m))
    &&
    match Model.active_inspector m with
    | Some _ -> false
    | None -> (
        match m.nav.workspace with
        | Nav.Knowledge ->
            Nav.equal_knowledge_tab m.knowledge.active_tab
              Nav.Knowledge_memory
            && Knowledge_store.equal_memory_subview
                 m.knowledge.memory_subview Knowledge_store.Mem_diff_flow
        | Nav.Keepers ->
            Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
        | Nav.Pulse | Nav.Work | Nav.Runtime | Nav.Infra -> false)
  in
  if in_memory then
    ( {
        m with
        knowledge = Knowledge_store.toggle_memory_facts_sort m.knowledge;
      }
    , [] )
  else (m, [])

let cycle_signal_or_source ~now (m : Model.t) =
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m)
  then (m, [])
  else
    match m.nav.workspace with
    | Nav.Knowledge
      when Nav.equal_knowledge_tab m.knowledge.active_tab
             Nav.Knowledge_board ->
        let knowledge = Knowledge_store.toggle_signal_only m.knowledge in
        let next = { m with knowledge } in
        (next, View_fetches.fetches_for_current_view next)
    | Nav.Infra
      when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code ->
        let scope = next_code_scope m in
        let infra = Infra_store.set_code_scope scope m.infra in
        let scope_lbl =
          match scope with
          | Wire_infra.Ws_project -> "project"
          | Wire_infra.Ws_repo id -> "repo:" ^ id
          | Wire_infra.Ws_keeper k -> "keeper:" ^ k
        in
        let next =
          { m with infra }
          |> Model.with_toast ~now ~level:Model.Toast_info
               (Say.make
                  ~ko:("코드 범위: " ^ scope_lbl)
                  ~en:("Code scope: " ^ scope_lbl))
        in
        (next, View_fetches.fetches_for_current_view next)
    | Nav.Infra
      when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_activity_logs ->
        let infra = Infra_store.cycle_source_filter m.infra in
        let mode_lbl =
          match infra.source_filter with
          | Infra_store.Source_all ->
              Say.make ~ko:"전체 (로그+이벤트)" ~en:"ALL (Logs+Events)"
          | Infra_store.Source_logs ->
              Say.make ~ko:"서버 로그만" ~en:"LOGS only"
          | Infra_store.Source_events ->
              Say.make ~ko:"MASC 이벤트만" ~en:"EVENTS only"
        in
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:("피드 소스: " ^ Say.resolve Say.Lang_ko mode_lbl)
               ~en:("Feed source: " ^ Say.resolve Say.Lang_en mode_lbl))
            { m with infra }
        , [] )
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
    | Nav.Infra ->
        (m, [])

let cycle_sort_or_speak ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match Model.active_inspector m with
    | Some _ -> (m, [])
    | None -> (
        match m.nav.workspace with
        | Nav.Keepers ->
            (match active_wardrobe_target m with
             | Some target -> { m with work = Work_store.cycle_wardrobe_style target m.work }, []
             | None -> m, [])
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_board ->
            let knowledge = Knowledge_store.cycle_board_sort m.knowledge in
            let sort_s =
              Wire_knowledge.board_sort_to_string knowledge.board_sort_by
            in
            let next =
              { m with knowledge }
              |> Model.with_toast ~now ~level:Model.Toast_info
                   (Say.make
                      ~ko:("보드 정렬: " ^ sort_s)
                      ~en:("Board sort: " ^ sort_s))
            in
            (next, View_fetches.fetches_for_current_view next)
        | Nav.Work
          when Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
               && not (Model.is_work_goal_zoomed m) ->
            let work = Work_store.cycle_goal_sort_mode m.work in
            let lbl =
              match work.goal_sort_mode with
              | Work_store.Goal_sort_default ->
                  Say.make ~ko:"목표 정렬: 기본순" ~en:"Goals sort: Default"
              | Work_store.Goal_sort_phase ->
                  Say.make ~ko:"목표 정렬: 단계순" ~en:"Goals sort: Phase"
              | Work_store.Goal_sort_progress ->
                  Say.make ~ko:"목표 정렬: 진행률순" ~en:"Goals sort: Progress"
              | Work_store.Goal_sort_recent ->
                  Say.make ~ko:"목표 정렬: 최신순" ~en:"Goals sort: Recent"
            in
            ( Model.with_toast ~now ~level:Model.Toast_info lbl
                { m with work }
            , [] )
        | Nav.Infra
          when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes ->
            let config =
              m.config
              |> Config_store.set_search_query ""
              |> Config_store.set_target Wire_config.Target_runtime
              |> Config_store.set_tab Nav.Settings_sandbox_ssh
            in
            Update_nav.open_overlay { m with config }
              (Nav.Settings Nav.Settings_sandbox_ssh)
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime
        | Nav.Infra ->
            (m, []))

let cycle_hearth_or_overrule ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        Update_nav.open_harness_overrule_for_context ~verdict:"approve" ~now
          m
    | Some
        ( Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
        (m, [])
    | None -> (
        match m.nav.workspace with
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_board ->
            let knowledge = Knowledge_store.cycle_board_hearth m.knowledge in
            let label = Option.value knowledge.board_hearth ~default:"all" in
            let next =
              { m with knowledge }
              |> Model.with_toast ~now ~level:Model.Toast_info
                   (Say.make
                      ~ko:("서브보드: #" ^ label)
                      ~en:("Hearth: #" ^ label))
            in
            (next, View_fetches.fetches_for_current_view next)
        | Nav.Work -> (
            match m.work.active_tab with
            | Nav.Work_harness | Nav.Work_pipeline | Nav.Work_tasks ->
                Update_nav.open_harness_overrule_for_context
                  ~verdict:"approve" ~now m
            | Nav.Work_schedules
            | Nav.Work_inbox
            | Nav.Work_candle_scorecard ->
                (m, []))
        | Nav.Pulse | Nav.Keepers | Nav.Runtime | Nav.Infra | Nav.Knowledge
          ->
            (m, []))

let cycle_time_window (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match Model.active_inspector m with
    | Some (Nav.Tool_inspector _) ->
        let runtime = Runtime_store.cycle_tools_window m.runtime in
        let next = { m with runtime } in
        (next, View_fetches.fetches_for_current_view next)
    | Some
        ( Nav.Verification_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
        (m, [])
    | None -> (
        match m.nav.workspace with
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_memory ->
            let knowledge =
              Knowledge_store.cycle_memory_diff_window m.knowledge
            in
            let next = { m with knowledge } in
            (next, View_fetches.fetches_for_current_view next)
        | Nav.Keepers when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_work_sandbox ->
            (match active_wardrobe_target m with
             | Some target -> { m with work = Work_store.cycle_wardrobe_scene target m.work }, []
             | None -> m, [])
        | Nav.Keepers
          when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_memory ->
            let knowledge =
              Knowledge_store.cycle_memory_diff_window m.knowledge
            in
            let next = { m with knowledge } in
            (next, View_fetches.fetches_for_current_view next)
        | Nav.Keepers
          when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_trace -> (
            match Model.selected_keeper_name m with
            | Some name ->
                let ks =
                  Keeper_context_store.get_keeper ~keeper:name
                    m.keeper_context
                in
                if
                  Keeper_context_store.equal_trace_section ks.trace_section
                    Keeper_context_store.Trace_context
                  && Keeper_context_store.equal_context_subtab ks.subtab
                       Keeper_context_store.Ctx_prompt_blocks
                then
                  let keeper_context =
                    m.keeper_context
                    |> Keeper_context_store.set_prompt_blocks_mode
                         ~keeper:name
                         Keeper_context_store.Prompt_mode_block_diff
                    |> Keeper_context_store.cycle_compare_turn ~keeper:name
                  in
                  let next = { m with keeper_context } in
                  (next, View_fetches.fetches_for_current_view next)
                else (m, [])
            | None -> (m, []))
        | Nav.Work
          when Nav.equal_work_tab m.work.active_tab Nav.Work_schedules
               && not (Model.is_zoomed_active m) ->
            let keeper =
              match m.work.schedule_query.keeper with
              | Some _ -> None
              | None ->
                  Option.bind (Work_store.selected_schedule m.work)
                    (fun row -> row.payload_keeper_name)
            in
            if Option.equal String.equal keeper m.work.schedule_query.keeper
            then (m, [])
            else
              let work =
                Work_store.update_schedule_scope
                  ~active_only:m.work.schedule_query.active_only ~keeper m.work
              in
              let next = { m with work } in
              (next, View_fetches.fetches_for_current_view next)
        | Nav.Runtime
          when Nav.equal_runtime_tab m.runtime.active_tab
                 Nav.Runtime_tools_usage ->
            let runtime = Runtime_store.cycle_tools_window m.runtime in
            let next = { m with runtime } in
            (next, View_fetches.fetches_for_current_view next)
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
        | Nav.Infra ->
            (m, []))

let cycle_view_mode ~now (m : Model.t) =
  match board_work_keeper m with
  | Some keeper ->
      let current = m.knowledge.board_recovery in
      if Board_recovery.shown ~keeper current then (set_board_recovery m (Board_recovery.close current), [])
      else View_fetches.read_board_quarantines ~keeper ~now
             (set_board_recovery m (Board_recovery.open_view ~keeper current))
  | None ->
  if Option.is_some (Memory_diagram.active_diagram m) then
    Update_nav.cycle_memory_diagram_mode ~now m
  else
  match active_artifact_target m with
  | Some _ ->
      let knowledge =
        Knowledge_store.toggle_artifact_view_mode m.knowledge
      in
      let msg =
        match knowledge.artifact_view_mode with
        | `Document ->
            Say.make ~ko:"산출물 보기: 문서 렌더링"
              ~en:"Artifact view: Rendered document"
        | `Raw_source ->
            Say.make ~ko:"산출물 보기: 원문 소스"
              ~en:"Artifact view: Raw source"
      in
      ( Model.with_toast ~now ~level:Model.Toast_info msg
          { m with knowledge }
      , [] )
  | None -> (
      match active_keeper_for_context m with
      | Some keeper ->
          let keeper_context =
            Keeper_context_store.cycle_subtab ~keeper m.keeper_context
          in
          let next =
            { m with keeper_context } |> Update_nav.clamp_for_pane
          in
          (next, View_fetches.fetches_for_current_view next)
      | None -> (
          if Option.is_some m.nav.overlay then (m, [])
          else
            match Model.active_inspector m with
            | Some (Nav.Verification_inspector _) ->
                let work = Work_store.cycle_verification_dive_tab m.work in
                let nav = { m.nav with inspector_scroll_offset = 0 } in
                let next = { m with nav; work } in
                (next, View_fetches.fetches_for_current_view next)
            | Some
                ( Nav.Tool_inspector _
                | Nav.Skill_inspector _
                | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
                (m, [])
            | None -> (
                match m.nav.workspace with
                | Nav.Work
                  when Nav.equal_work_tab m.work.active_tab Nav.Work_schedules
                       && not (Model.is_zoomed_active m) ->
                    let work = Work_store.update_schedule_scope
                        ~active_only:(not m.work.schedule_query.active_only)
                        ~keeper:m.work.schedule_query.keeper m.work in
                    let next = { m with work } in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Work
                  when Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
                       && not (Model.is_work_task_zoomed m) ->
                    let work = Work_store.cycle_task_status_filter m.work in
                    ({ m with work }, [])
                | Nav.Work
                  when Nav.equal_work_tab m.work.active_tab
                         Nav.Work_pipeline ->
                    let work = Work_store.toggle_verification_view m.work in
                    let next = { m with work } in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Work
                  when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox ->
                    let work = Work_store.cycle_inbox_subview m.work in
                    let nav =
                      {
                        m.nav with
                        pane_index = 0;
                        zoomed = false;
                        pre_zoom_pane_index = None;
                      }
                    in
                    let next = { m with nav; work } in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Knowledge
                  when Nav.equal_knowledge_tab m.knowledge.active_tab
                         Nav.Knowledge_board
                       && Model.is_board_detail_active m ->
                    ( {
                        m with
                        knowledge =
                          m.knowledge
                          |> Knowledge_store.toggle_thread_view
                          |> Knowledge_store.clear_armed_vote;
                      }
                    , [] )
                | Nav.Knowledge
                  when Nav.equal_knowledge_tab m.knowledge.active_tab
                         Nav.Knowledge_memory ->
                    let knowledge =
                      Knowledge_store.cycle_memory_subview m.knowledge
                    in
                    let next = { m with knowledge } in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Keepers
                  when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                       && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                            Nav.Keeper_memory ->
                    let knowledge =
                      Knowledge_store.cycle_keeper_memory_subview
                        m.knowledge
                    in
                    let nav = { m.nav with keeper_detail_scroll_offset = 0 } in
                    let next = { m with nav; knowledge } in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Keepers
                  when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                       && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                            Nav.Keeper_trace -> (
                    match Model.selected_keeper_name m with
                    | Some name ->
                        let ks =
                          Keeper_context_store.get_keeper ~keeper:name
                            m.keeper_context
                        in
                        if
                          Keeper_context_store.equal_trace_section
                            ks.trace_section
                            Keeper_context_store.Trace_metrics_logs
                        then
                          let keeper_context =
                            Keeper_context_store.toggle_logs_subview
                              ~keeper:name m.keeper_context
                          in
                          let next = { m with keeper_context } in
                          (next, View_fetches.fetches_for_current_view next)
                        else (m, [])
                    | None -> (m, []))
                | Nav.Keepers
                  when m.nav.pane_index = 0
                       && (not (Model.is_zoomed_active m))
                       && Nav.equal_keepers_fleet_mode m.fleet.fleet_mode
                            Nav.Fleet_companies ->
                    let fleet = Fleet_store.cycle_group_axis m.fleet in
                    let axis_lbl =
                      Say.resolve m.lang
                        (Fleet_store.group_axis_label fleet.group_axis)
                    in
                    let next =
                      { m with fleet }
                      |> Model.with_toast ~now ~level:Model.Toast_info
                           (Say.make
                              ~ko:("그룹 기준: " ^ axis_lbl)
                              ~en:("Group by: " ^ axis_lbl))
                    in
                    (next, [])
                | Nav.Runtime
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_tools_usage ->
                    let runtime =
                      Runtime_store.cycle_tools_subview m.runtime
                    in
                    let nav =
                      {
                        m.nav with
                        pane_index = 0;
                        zoomed = false;
                        pre_zoom_pane_index = None;
                      }
                    in
                    let next = { m with nav; runtime } in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Infra
                  when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
                  ->
                    let infra = Infra_store.cycle_code_git_mode m.infra in
                    let lbl =
                      Infra_store.code_right_mode_label
                        infra.code.right_mode
                    in
                    let next =
                      { m with infra }
                      |> Model.with_toast ~now ~level:Model.Toast_info
                           (Say.make
                              ~ko:
                                ("코드 패널 모드: "
                                ^ Say.resolve Say.Lang_ko lbl)
                              ~en:
                                ("Code panel mode: "
                                ^ Say.resolve Say.Lang_en lbl))
                    in
                    (next, View_fetches.fetches_for_current_view next)
                | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers
                | Nav.Runtime | Nav.Infra ->
                    (m, []))))

let step_revision ~now (m : Model.t) (dir : Keymap.cycle_dir) =
  let delta = match dir with Keymap.Prev -> -1 | Keymap.Next -> 1 in
  let can_split_resize =
    Option.is_none m.nav.overlay
    && not (Model.sidebar_has_focus m)
    &&
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        m.infra.show_raw_json && Model.inner_body_width m >= 88
    | Some
        ( Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _
        | Nav.File_inspector _ ) ->
        false
    | None ->
        (not (Model.is_zoomed_active m))
        || (Nav.equal_workspace m.nav.workspace Nav.Knowledge
            && Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_wiki)
        || ((Model.is_work_goal_zoomed m || Model.is_work_task_zoomed m)
            && m.infra.show_raw_json
            && Model.inner_body_width m >= 88)
  in
  if Option.is_none m.nav.overlay && Model.sidebar_has_focus m then
    let next =
      Model.adjust_sidebar_width ~delta:(delta * 2) m
      |> Update_nav.clamp_for_pane
    in
    (next, [])
  else if
    Option.is_none m.nav.overlay
    && (not (Model.sidebar_has_focus m))
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Keepers
    && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
    && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
  then
    match Model.selected_keeper_name m with
    | Some keeper ->
        let keeper_context =
          Keeper_context_store.cycle_trace_section ~keeper ~delta
            m.keeper_context
        in
        let next = { m with keeper_context } |> Update_nav.clamp_for_pane in
        (next, View_fetches.fetches_for_current_view next)
    | None -> (m, [])
  else if
    Option.is_none m.nav.overlay
    && (not (Model.sidebar_has_focus m))
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Infra
    && Infra_store.code_review_active m.infra
  then
    let left_ratio =
      Model.effective_split_ratio_for_width
        ~total_w:(Model.inner_body_width m) ~base:0.32 m
    in
    let diff_cols =
      Code_review_layout.effective_diff_pane_width
        ~zoomed:(Model.is_zoomed_active m) ~viewport_rows:m.viewport.rows
        ~sidebar_width:(Model.effective_sidebar_width m)
        ~left_ratio
        ~viewport_cols:m.viewport.cols
        ~sidebar_docked:(Model.sidebar_docked m) ()
    in
    let infra =
      Infra_store.step_review_hunk ~cols:diff_cols ~delta m.infra
    in
    ({ m with infra }, [])
  else if
    Option.is_none m.nav.overlay
    && (not (Model.sidebar_has_focus m))
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab
         Nav.Knowledge_artifacts
    && Option.is_some
         (Knowledge_store.artifact_revision_step ~delta m.knowledge)
  then step_artifact_revision ~now ~delta m
  else if can_split_resize then
    let next =
      Model.adjust_split_ratio ~delta:(Float.of_int delta *. 0.04) m
      |> Update_nav.clamp_for_pane
    in
    (next, [])
  else step_artifact_revision ~now ~delta m

let reset_pane_sizes ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    let changed =
      m.nav.sidebar_width_delta <> 0
      || not
           (Float.equal
              (Model.clamp_split_ratio_delta m.nav.split_ratio_delta)
              0.0)
    in
    if not changed then (m, [])
    else
      let next = Model.reset_pane_sizes m |> Update_nav.clamp_for_pane in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:"패널 분할·사이드바 너비를 기본값으로 복원했습니다"
             ~en:"Reset pane split and sidebar width to defaults")
          next
      , [] )

let cycle_doc_tab (m : Model.t) (dir : Keymap.cycle_dir) =
  match flow_pager_keeper m with
  | None -> Update_nav.cycle_knowledge_doc_tab dir m
  | Some keeper ->
    let older = match dir with Keymap.Prev -> true | Keymap.Next -> false in
    let before = (Keeper_context_store.get_keeper ~keeper m.keeper_context).flow_generation in
    let keeper_context = Keeper_context_store.move_flow_page ~keeper ~older m.keeper_context in
    if (Keeper_context_store.get_keeper ~keeper keeper_context).flow_generation = before then (m, [])
    else
      let next = { m with keeper_context } in
      (next, View_fetches.fetches_for_current_view next)

let step_context_item ~now (m : Model.t) (dir : Keymap.cycle_dir) =
  let delta = match dir with Keymap.Prev -> -1 | Keymap.Next -> 1 in
  match active_keeper_for_context m with
  | Some keeper ->
      (* Turn records are newest-first: `<` (Prev) steps older (+1), `>` (Next) steps newer (-1). *)
      let turn_delta = -delta in
      let keeper_context =
        Keeper_context_store.step_turn ~keeper ~delta:turn_delta
          m.keeper_context
      in
      let next = { m with keeper_context } in
      (next, View_fetches.fetches_for_current_view next)
  | None -> (
      if Option.is_some m.nav.overlay then (m, [])
      else
        match Model.active_inspector m with
        | Some _ -> (m, [])
        | None -> (
            match m.nav.workspace with
            | Nav.Keepers when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_work_sandbox ->
                (match active_wardrobe_target m with
                 | Some target ->
                     (match dir, Work_store.receipt_book_for target m.work with
                      | Keymap.Prev, Some book ->
                        (match Work_store.older_receipt_cursor book with
                         | Some before_seq ->
                           (m, [Cmd.Http_get { epoch = m.epoch;
                             req = Cmd.Get_shop_receipts { target;
                               generation = m.work.receipt_generation + 1; before_seq = Some before_seq } }])
                         | None -> ({ m with work = Work_store.step_wardrobe_preview target dir m.work }, []))
                      | (Keymap.Next, _ | Keymap.Prev, None) ->
                        ({ m with work = Work_store.step_wardrobe_preview target dir m.work }, []))
                 | None -> (m, []))
            | Nav.Knowledge
              when Nav.equal_knowledge_tab m.knowledge.active_tab
                     Nav.Knowledge_board
                   && Model.is_board_detail_active m -> (
                match Knowledge_store.board_detail_post_id m.knowledge with
                | Some post_id ->
                    let knowledge =
                      Knowledge_store.step_thread_comment ~post_id
                        ~delta m.knowledge
                    in
                    ({ m with knowledge }, [])
                | None -> (m, []))
            | Nav.Knowledge when Model.is_wiki_detail_active m ->
                Update_nav.step_wiki_link ~now ~delta m
            | Nav.Knowledge
              when Nav.equal_knowledge_tab m.knowledge.active_tab
                     Nav.Knowledge_artifacts ->
                step_artifact_revision ~now ~delta m
            | Nav.Runtime
              when Nav.equal_runtime_tab m.runtime.active_tab
                     Nav.Runtime_tools_usage
                   && Runtime_store.equal_tools_subview
                        m.runtime.tools_subview
                        Runtime_store.Tools_prompts_presets ->
                let runtime =
                  Runtime_store.cycle_prompts_presets_section ~delta
                    m.runtime
                in
                let next = { m with runtime } in
                (next, View_fetches.fetches_for_current_view next)
            | Nav.Runtime
              when Nav.equal_runtime_tab m.runtime.active_tab
                     Nav.Runtime_tools_usage
                   && (Runtime_store.equal_tools_subview
                         m.runtime.tools_subview
                         Runtime_store.Tools_keeper_skills
                       || Runtime_store.equal_tools_subview
                            m.runtime.tools_subview
                            Runtime_store.Tools_quality_gate) ->
                let keeper_names =
                  match Observed.to_option m.fleet.keepers with
                  | Some ks ->
                      List.map
                        (fun (k : Wire_fleet.keeper_summary) -> k.name)
                        ks
                  | None -> []
                in
                let runtime, _ =
                  Runtime_store.step_tools_surface_keeper ~keeper_names
                    ~delta m.runtime
                in
                let next = { m with runtime } in
                (next, View_fetches.fetches_for_current_view next)
            | Nav.Infra when Infra_store.code_review_active m.infra ->
                let infra = Infra_store.select_review_change ~delta m.infra in
                let next = { m with infra } in
                (next, View_fetches.fetches_for_current_view next)
            | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers
            | Nav.Runtime | Nav.Infra ->
                (m, [])))

let toggle_unreported ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match Model.active_inspector m with
    | Some _ -> (m, [])
    | None -> (
        match m.nav.workspace with
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_board ->
            upvote_board_target ~now m
        | Nav.Runtime
          when Nav.equal_runtime_tab m.runtime.active_tab
                 Nav.Runtime_quotas_credits ->
            ( {
                m with
                runtime =
                  Runtime_store.toggle_unreported_accounts
                    ~now_unix:m.freshness.last_wall_unix m.runtime;
              }
            , [] )
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
        | Nav.Infra ->
            (m, []))

let toggle_memory_scope ~now (m : Model.t) =
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m)
  then (m, [])
  else
    match m.nav.workspace with
    | Nav.Knowledge
      when Nav.equal_knowledge_tab m.knowledge.active_tab
             Nav.Knowledge_memory ->
        let next_keeper =
          match m.knowledge.memory_diff_keeper with
          | Some _ -> None
          | None -> (
              match Update_nav.resolve_target_keeper m with
              | Some _ as k -> k
              | None -> (
                  match Observed.to_option m.fleet.keepers with
                  | Some (first :: _) -> Some first.name
                  | Some [] | None -> None))
        in
        let knowledge =
          Knowledge_store.set_memory_diff_keeper next_keeper m.knowledge
        in
        let lbl =
          match next_keeper with
          | Some k -> "Keeper: " ^ k
          | None -> "World"
        in
        let next =
          { m with knowledge }
          |> Model.with_toast ~now ~level:Model.Toast_info
               (Say.make ~ko:("기억 범위: " ^ lbl) ~en:("Memory scope: " ^ lbl))
        in
        (next, View_fetches.fetches_for_current_view next)
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
    | Nav.Infra ->
        (m, [])

let toggle_memory_chart ~now (m : Model.t) =
  let in_memory_chart =
    Option.is_none m.nav.overlay
    && Option.is_none (Memory_diagram.active_diagram m)
    && Option.is_none m.knowledge.memory_reading
    && (not (Model.sidebar_has_focus m))
    &&
    match Model.active_inspector m with
    | Some _ -> false
    | None ->
        (Nav.equal_workspace m.nav.workspace Nav.Knowledge
         && Nav.equal_knowledge_tab m.knowledge.active_tab
              Nav.Knowledge_memory
         && Knowledge_store.equal_memory_subview
              m.knowledge.memory_subview Knowledge_store.Mem_diff_flow)
        || (Nav.equal_workspace m.nav.workspace Nav.Keepers
            && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
            && (m.nav.pane_index >= 1 || Model.is_zoomed_active m))
  in
  if not in_memory_chart then (m, [])
  else if Nav.equal_workspace m.nav.workspace Nav.Knowledge && Option.is_none m.knowledge.memory_diff_keeper then
    {m with knowledge = Knowledge_store.cycle_world_chart m.knowledge}, []
  else
    let knowledge = Knowledge_store.toggle_memory_flow_mode m.knowledge in
    let lbl =
      Masc_tui_ui.Memory_flow.mode_label knowledge.memory_flow_mode
    in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:("기억 그래프 모드: " ^ Say.resolve Say.Lang_ko lbl)
           ~en:("Memory chart mode: " ^ Say.resolve Say.Lang_en lbl))
        { m with knowledge }
    , [] )
