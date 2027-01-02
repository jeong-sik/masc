open Masc_tui_core
open Masc_tui_protocol

(* What Enter does on the current unfocused view. [dive_selected] runs the
   plan and the footer reads [enter_hint], so the footer only offers Enter
   where the key does something. *)
type enter_plan =
  | Enter_noop
  | Enter_toggle_zoom
  | Enter_jump_keeper of {
      name : string;
      tab : Nav.keeper_tab option;
      trace_section : Keeper_context_store.trace_section option;
      causal_turn_ref : string option;
    }
  | Enter_jump_knowledge_thread of string
  | Enter_follow_wiki_link of { link : string; target : string }
  | Enter_jump_goal of string
  | Enter_jump_task of string
  | Enter_pin_memory_diff of {
      keeper : string option;
      from_rev : int;
      to_rev : int;
    }
  | Enter_expand_company of string
  | Enter_keeper_action of Cmd.t list
  | Enter_fetch_tool_result of {
      keeper : string;
      execution_id : string;
      params : Keeper_context_store.tool_result_fetch_params;
    }
  | Enter_dispatch of Cmd.t list
  | Enter_open_machine_stream of {
      source : Wire_machine_stream.source;
      instance_id : string;
    }
  | Enter_open_inspector of Nav.inspector
  | Enter_attention of Attention.entry
  | Enter_fetch_memory_diff
  | Enter_open_memory_reading of Knowledge_state.memory_reading_entry
  | Enter_scope_memory of string option
  | Enter_toggle_fact_category of string
  | Enter_toggle_keeper_folder of {
      keeper : string;
      folder : string;
    }
  | Enter_code_toggle_dir of {
      scope : Wire_infra.workspace_scope;
      path : string;
    }
  | Enter_code_open_file of {
      scope : Wire_infra.workspace_scope;
      path : string;
    }
  | Enter_code_jump_match of {
      scope : Wire_infra.workspace_scope;
      path : string;
      line : int;
    }

let memory_reading_plan ?force_diff ~keeper_opt ~otherwise (m : Model.t) =
  if
    Option.is_some m.knowledge.memory_reading
    || Option.is_some (Memory_diagram.active_diagram m)
  then Enter_noop
  else
    match Memory_diagram_open.selected_memory_reading ?force_diff ~keeper_opt m with
    | Some entry -> Enter_open_memory_reading entry
    | None -> otherwise ()

let keeper_enter_plan ~name ~tab (m : Model.t) : enter_plan =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  match tab with
  | Nav.Keeper_trace -> (
      match ks.trace_section with
      | Keeper_context_store.Trace_context
        when Keeper_context_store.equal_context_subtab ks.subtab
               Keeper_context_store.Ctx_exact_input -> (
          match
            Keeper_context_store.selected_turn_ref ks
          , Keeper_context_store.selected_provider_part ks
          with
          | Some turn_ref, Some part ->
              Enter_keeper_action
                [
                  Cmd.Http_get
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Get_keeper_provider_input_part
                          { keeper = name; turn_ref; part };
                    };
                ]
          | _ -> Enter_noop)
      | Keeper_context_store.Trace_tool_calls -> (
          match Keeper_context_store.selected_tool_call ks with
          | Some { execution_id = Some execution_id; _ } -> (
              match
                Keeper_context_store.next_tool_result_params
                  ~allow_non_retryable:true ~allow_next_page:true
                  ~refetch_when_eof:true ~execution_id ks
              with
              | Some params ->
                  Enter_fetch_tool_result
                    { keeper = name; execution_id; params }
              | None -> Enter_noop)
          | Some { execution_id = None; _ } | None -> Enter_noop)
      | Keeper_context_store.Trace_context
      | Keeper_context_store.Trace_metrics_logs
      | Keeper_context_store.Trace_runtime
      | Keeper_context_store.Trace_causal ->
          Enter_noop)
  | Nav.Keeper_memory
    when Knowledge_state.equal_keeper_memory_subview
           m.knowledge.keeper_memory_subview Knowledge_state.Kmem_facts_tree -> (
      match Knowledge_memory_store.memory_facts_for_keeper ~keeper:name m.knowledge with
      | Some facts -> (
          let cats = Memory_diagram_open.keeper_facts_categories facts in
          match
            List.nth_opt cats
              (Text_util.clamp_index (List.length cats) m.knowledge.facts_selected_index)
          with
          | Some (cat, _) -> Enter_toggle_fact_category cat
          | None -> Enter_noop)
      | None -> Enter_noop)
  | Nav.Keeper_identity -> (
      match Keeper_identity_rows.selected_identity_entry m ~name with
      | Some
          ( Keeper_identity_rows.Identity_oauth { provider; switch; _ }
          | Keeper_identity_rows.Identity_oauth_account { provider; switch; _ } ) -> (
          match Keeper_identity_rows.turned_switch ~provider switch with
          (* The row says why, and [a] says it again. *)
          | Error _ -> Enter_noop
          | Ok enabled ->
              Enter_keeper_action
                [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_oauth_identity_switch
                          { keeper = name; provider; enabled };
                    };
                ])
      | Some Keeper_identity_rows.Identity_github | None -> Enter_noop)
  | Nav.Keeper_files -> (
      match Keeper_changes_store.selected_row ~keeper:name m.keeper_changes with
      | Some (Keeper_changes_store.Row_folder { folder; _ }) ->
          Enter_toggle_keeper_folder { keeper = name; folder = folder.path }
      | Some (Keeper_changes_store.Row_uncommitted_file { file; _ }) -> (
          match file.change with
          | Wire_keeper_git_changes.Repository
          | Wire_keeper_git_changes.Tracked Wire_keeper_git_changes.Deleted ->
              Enter_noop
          | Wire_keeper_git_changes.Tracked
              ( Wire_keeper_git_changes.Added
              | Wire_keeper_git_changes.Modified
              | Wire_keeper_git_changes.Type_changed )
          | Wire_keeper_git_changes.New_file
          | Wire_keeper_git_changes.Unmerged ->
              Enter_open_inspector
                (Nav.File_inspector { keeper = name; path = file.path; line = 1 }))
      | Some (Keeper_changes_store.Row_committed_file { file; _ }) -> (
          match file.change with
          | Wire_keeper_git_changes.Deleted -> Enter_noop
          | Wire_keeper_git_changes.Added
          | Wire_keeper_git_changes.Modified
          | Wire_keeper_git_changes.Type_changed ->
              Enter_open_inspector
                (Nav.File_inspector { keeper = name; path = file.path; line = 1 }))
      | None -> Enter_noop)
  | Nav.Keeper_chat
  | Nav.Keeper_memory
  | Nav.Keeper_work_sandbox
  | Nav.Keeper_config ->
      Enter_noop

let dispatch_tool_result_fetch ~keeper ~execution_id
    ~(params : Keeper_context_store.tool_result_fetch_params) (m : Model.t) =
  let keeper_context =
    Keeper_context_store.mark_tool_result_inflight ~keeper ~execution_id
      m.keeper_context
  in
  ( { m with keeper_context }
  , [
      Cmd.Http_get
        {
          epoch = m.epoch;
          req =
            Cmd.Get_keeper_tool_result
              {
                keeper;
                execution_id;
                offset = Some params.offset;
                max_bytes = Some params.max_bytes;
                source_id = params.source_id;
              };
        };
    ] )

let keeper_enter_action ~name ~tab (m : Model.t) =
  match keeper_enter_plan ~name ~tab m with
  | Enter_keeper_action cmds -> (m, cmds)
  | Enter_fetch_tool_result { keeper; execution_id; params } ->
      dispatch_tool_result_fetch ~keeper ~execution_id ~params m
  | Enter_toggle_fact_category cat ->
      ( {
          m with
          knowledge = Knowledge_memory_store.toggle_fact_category cat m.knowledge;
        }
      , [] )
  | Enter_toggle_keeper_folder { keeper; folder } ->
      let keeper_changes, now_opened =
        Keeper_changes_store.toggle_folder ~keeper ~folder m.keeper_changes
      in
      let next = { m with keeper_changes } in
      let cmds =
        if now_opened then View_fetches.keeper_files_fetches next else []
      in
      (next, cmds)
  | Enter_open_inspector insp -> Nav_open.open_inspector m insp
  | Enter_noop
  | Enter_toggle_zoom
  | Enter_jump_keeper _
  | Enter_jump_knowledge_thread _
  | Enter_follow_wiki_link _
  | Enter_jump_goal _
  | Enter_jump_task _
  | Enter_pin_memory_diff _
  | Enter_expand_company _
  | Enter_dispatch _
  | Enter_open_machine_stream _
  | Enter_attention _
  | Enter_fetch_memory_diff
  | Enter_open_memory_reading _
  | Enter_scope_memory _
  | Enter_code_toggle_dir _
  | Enter_code_open_file _
  | Enter_code_jump_match _ ->
      (m, [])

let dive_enter_plan (m : Model.t) =
  match Pane_layout.focused_dive_pane m with
  | Some (Goal_tasks goal) ->
      Option.fold
        (Work_store.selected_goal_dive_task ~goal_id:goal.id m.work)
        ~none:Enter_noop
        ~some:(fun (task : Wire_tasks.task) -> Enter_jump_task task.id)
  | Some (Goal_verifications goal) ->
      Option.fold
        (Work_store.selected_goal_dive_verification ~goal_id:goal.id m.work)
        ~none:Enter_noop
        ~some:(fun (request : Wire_verification.verification_request) ->
          Enter_open_inspector (Nav.Verification_inspector request.request_id))
  | Some (Task_verification (_, request)) ->
      Enter_open_inspector (Nav.Verification_inspector request.request_id)
  | Some (Task_description _ | Verification_card _ | Raw_json _) | None -> Enter_noop

let enter_plan (m : Model.t) : enter_plan =
  (* Never push duplicate or cross-workspace dives when already inside a dive,
     and never hijack Enter behind an open Memory Diagram. *)
  if Option.is_some (Memory_diagram.active_diagram m)
     || Option.is_some (Model.active_machine_view m)
  then Enter_noop
  else
  match Model.active_inspector m with
  | Some _ -> Enter_noop
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> (
          match Model.active_pulse_pane m with
          | Model.Pulse_attention -> (
              match Attention.current_triage_item m.attention with
              | Some entry -> Enter_attention entry
              | None -> Enter_noop)
          | Model.Pulse_companies -> (
              match Fleet_roster.selected_company_keeper m.fleet with
              | Some k ->
                  Enter_jump_keeper
                    {
                      name = k.name;
                      tab = None;
                      trace_section = None;
                      causal_turn_ref = None;
                    }
              | None -> Enter_noop)
          | Model.Pulse_goals -> (
              match Work_store.selected_pulse_goal m.work with
              | Some g -> Enter_jump_goal g.id
              | None -> Enter_noop)
          | Model.Pulse_world -> (
              match Knowledge_board_store.selected_pulse_thread m.knowledge with
              | Some p -> Enter_jump_knowledge_thread p.id
              | None -> Enter_noop))
      | Nav.Keepers -> (
          match m.fleet.selected_collapsed_company with
          | Some company
            when m.nav.pane_index = 0 && not (Model.is_zoomed_active m) ->
              Enter_expand_company company
          | Some _ | None ->
          match Model.selected_keeper_name m with
          | Some name
            when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                 && (Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                       Nav.Keeper_trace
                    || Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                         Nav.Keeper_identity
                    || Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                         Nav.Keeper_files
                    || (Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                          Nav.Keeper_memory
                       && Knowledge_state.equal_keeper_memory_subview
                            m.knowledge.keeper_memory_subview
                            Knowledge_state.Kmem_facts_tree)) ->
              keeper_enter_plan ~name ~tab:m.fleet.keeper_dive_tab m
          | Some name ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then
                if
                  Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
                  && Knowledge_state.equal_keeper_memory_subview
                       m.knowledge.keeper_memory_subview
                       Knowledge_state.Kmem_diff_flow
                then
                  memory_reading_plan ~keeper_opt:(Some name)
                    ~otherwise:(fun () -> Enter_noop)
                    m
                else Enter_noop
              else Enter_toggle_zoom
          | None -> Enter_noop)
      | Nav.Work -> (
          match m.work.active_tab with
          | Nav.Work_pipeline -> (
              if Pane_layout.is_work_goal_zoomed m then dive_enter_plan m
              else
                match m.nav.pane_index with
                | 1 when Pane_layout.work_pipeline_has_linked_card m -> (
                    match Work_store.selected_verification m.work with
                    | Some v ->
                        Enter_open_inspector
                          (Nav.Verification_inspector v.request_id)
                    | None -> Enter_noop)
                | _ -> (
                    match Work_store.selected_goal m.work with
                    | Some _ -> Enter_toggle_zoom
                    | None -> Enter_noop))
          | Nav.Work_tasks -> (
              if Pane_layout.is_work_task_zoomed m then dive_enter_plan m
              else
                match Work_store.selected_task m.work with
                | Some _ -> Enter_toggle_zoom
                | None -> Enter_noop)
          | Nav.Work_schedules ->
              if m.nav.zoomed || Option.is_some (Work_store.selected_schedule m.work)
              then Enter_toggle_zoom else Enter_noop
          | Nav.Work_inbox -> (
              if
                Work_store.equal_inbox_subview m.work.inbox_subview
                  Work_store.Inbox_queue
              then
                match
                  Attention.current_filtered_item ~query:m.work.filter_query
                    m.attention
                with
                | Some entry -> Enter_attention entry
                | None -> Enter_noop
              else Enter_noop)
          | Nav.Work_candle_scorecard | Nav.Work_harness -> Enter_noop)
      | Nav.Knowledge -> (
          match m.knowledge.active_tab with
          | Nav.Knowledge_board ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then Enter_noop
              else if
                Option.is_some
                  (Knowledge_board_store.board_detail_post m.knowledge)
              then Enter_toggle_zoom
              else Enter_noop
          | Nav.Knowledge_wiki ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then begin
                match Wiki_links.wiki_selected_link_target m.knowledge with
                | Some (link, target) -> Enter_follow_wiki_link { link; target }
                | None -> Enter_noop
              end
              else if
                Option.is_some (Knowledge_documents_store.selected_wiki_slug m.knowledge)
              then Enter_toggle_zoom
              else Enter_noop
          | Nav.Knowledge_artifacts ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then Enter_noop
              else if
                Option.is_some (Knowledge_documents_store.selected_artifact m.knowledge)
              then Enter_toggle_zoom
              else Enter_noop
          | Nav.Knowledge_memory -> (
              let diff_plan () =
                let rev_bounds =
                  Option.bind
                    (Observed.to_option
                       (Knowledge_memory_store.current_memory_diff m.knowledge))
                    Knowledge_memory_store.memory_diff_rev_bounds
                in
                match rev_bounds with
                | Some (from_rev, to_rev) ->
                    Enter_pin_memory_diff
                      {
                        keeper = m.knowledge.memory_diff_keeper;
                        from_rev;
                        to_rev;
                      }
                | None -> Enter_fetch_memory_diff
              in
              if
                not
                  (Knowledge_state.equal_memory_subview
                     m.knowledge.memory_subview Knowledge_state.Mem_diff_flow)
              then Enter_noop
              else if m.nav.pane_index = 1 || Model.is_zoomed_active m then
                memory_reading_plan ~keeper_opt:m.knowledge.memory_diff_keeper
                  ~otherwise:diff_plan m
              else
                match Knowledge_memory_store.selected_memory_left_row m.knowledge with
                | Some (Knowledge_state.Left_writer w) ->
                    Enter_scope_memory (Some w.keeper)
                | Some Knowledge_state.Left_world_scope -> Enter_scope_memory None
                | Some (Knowledge_state.Left_conflict _) | None -> diff_plan ()))
      | Nav.Runtime -> (
          match m.runtime.active_tab with
          | Nav.Runtime_models -> Enter_noop
          | Nav.Runtime_job_runs -> (
              match Runtime_lane_runs_store.selected_job_run m.runtime with
              | Some run -> Enter_open_inspector (Nav.Exact_run_inspector run.run_id)
              | None -> Enter_noop)
          | Nav.Runtime_efficiency_spend -> (
              match Runtime_spend_store.selected_keeper_spend_row m.runtime with
              | Some row ->
                  Enter_jump_keeper
                    {
                      name = row.keeper;
                      tab = Some Nav.Keeper_work_sandbox;
                      trace_section = None;
                      causal_turn_ref = None;
                    }
              | None -> Enter_noop)
          | Nav.Runtime_tools_usage -> (
              match m.runtime.tools_subview with
              | Runtime_state.Tools_catalog_tree -> (
                  match Runtime_tools_store.selected_tool_catalog_entry m.runtime with
                  | Some entry ->
                      Enter_open_inspector (Nav.Tool_inspector entry.name)
                  | None -> Enter_noop)
              | Runtime_state.Tools_keeper_skills
                when Pane_focus.detail_pane_focused ~detail_index:1 m -> (
                  match Runtime_skills_store.selected_skill_surface m.runtime with
                  | Some sf ->
                      Enter_open_inspector (Nav.Skill_inspector sf.reference)
                  | None -> Enter_noop)
              | Runtime_state.Tools_prompts_presets -> (
                  match m.runtime.pp_section with
                  | Runtime_state.Sec_presets -> (
                      match Runtime_prompts_store.selected_preset_manifest m.runtime with
                      | Some p ->
                          Enter_dispatch
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req = Cmd.Get_preset_show { name = p.name };
                                };
                            ]
                      | None -> Enter_noop)
                  | Runtime_state.Sec_prompts
                  | Runtime_state.Sec_async_requests ->
                      Enter_noop)
              | Runtime_state.Tools_usage_calls
              | Runtime_state.Tools_keeper_skills
              | Runtime_state.Tools_quality_gate ->
                  Enter_noop)
          | Nav.Runtime_addons_browser when m.runtime.addon_view = Catalog -> (
              (* The catalog lists installed packages only; there is no folder
                 to walk into (#56655). *)
              match Runtime_addons_store.selected_addon_catalog_entry m.runtime with
              | Some (Wire_lane_addon_packages.Catalog_package { manifest_path; _ }) ->
                  Enter_dispatch
                    [
                      Cmd.Http_get
                        {
                          epoch = m.epoch;
                          req = Cmd.Get_addon_package_preview { manifest_path };
                        };
                    ]
              | Some (Wire_lane_addon_packages.Catalog_issue _) | None -> Enter_noop)
          | Nav.Runtime_addons_browser when Pane_focus.pane_focused m 0 ->
              let detail =
                if m.runtime.addon_view <> Browser
                   && Option.is_some (Runtime_addon_rows.selected m.runtime)
                then Enter_toggle_zoom else Enter_noop
              in
              (match Option.bind (Runtime_addons_store.selected_addon_instance m.runtime)
                       Wire_music.studio_instance with
              | Some id when Rbac.is_allowed m.auth_session Rbac.Admin_only ->
                  Enter_dispatch [Cmd.Open_terminal_program (Cmd.Music_lane id)]
              | Some _ -> Enter_noop
              | None when Rbac.is_allowed m.auth_session Rbac.Machine_play ->
                  (match Runtime_addons_store.selected_live_machine m.runtime with
                  | Some (source, instance_id) -> Enter_open_machine_stream { source; instance_id }
                  | None -> detail)
              | None -> detail)
          | Nav.Runtime_connectors | Nav.Runtime_addons_browser -> Enter_noop)
      | Nav.Infra -> (
          match m.infra.active_tab with
          | Nav.Infra_sandboxes -> (
              match Model.selected_sandbox_keeper m with
              | Some _ -> Enter_toggle_zoom
              | None -> Enter_noop)
          | Nav.Infra_code ->
              let scope = m.infra.code.scope in
              let review_jump ~scroll =
                match m.infra.code.active_file_path with
                | None -> Enter_noop
                | Some path ->
                    let cols = (Infra_scroll_limits.code_text_rect m).w in
                    let rows = Infra_store.review_diff_rows ~cols m.infra in
                    Enter_code_jump_match
                      {
                        scope;
                        path;
                        line =
                          Option.value ~default:1
                            (Code_review_layout.jump_line ~scroll rows);
                      }
              in
              if Infra_store.code_review_active m.infra then
                (* The list opens the change at its first hunk; the diff
                   opens the line at the top of the view. *)
                review_jump
                  ~scroll:
                    (if m.nav.pane_index = 0
                        && not (Model.is_zoomed_active m)
                     then 0
                     else m.infra.code.git_scroll_offset)
              else if
                m.nav.pane_index = 0
                && not (Model.is_zoomed_active m)
              then
                match Infra_store.selected_code_tree_node m.infra with
                | None -> Enter_noop
                | Some node when node.has_children ->
                    Enter_code_toggle_dir { scope; path = node.path }
                | Some node -> Enter_code_open_file { scope; path = node.path }
              else (
                match m.infra.code.right_mode with
                | Infra_store.Code_search_results -> (
                    match
                      Option.bind
                        (Infra_store.code_answer m.infra
                           m.infra.code.search_result)
                        (fun found ->
                          List.nth_opt found.matches
                            m.infra.code.search_selected_index)
                    with
                    | Some mt ->
                        Enter_code_jump_match
                          { scope; path = mt.path; line = max 1 mt.line }
                    | None -> Enter_noop)
                | Infra_store.Code_lsp_results -> (
                    (* A place in the Keeper's tree opens there; one outside
                       it is only shown. *)
                    match Infra_store.selected_lsp_location m.infra with
                    | Some (keeper, location)
                      when Wire_infra.equal_workspace_scope scope
                             (Wire_infra.Ws_keeper keeper) ->
                        Enter_code_jump_match
                          { scope; path = location.path; line = max 1 location.line }
                    | Some _ | None -> Enter_noop)
                | Infra_store.Code_file
                | Infra_store.Code_git_status
                | Infra_store.Code_git_branches
                | Infra_store.Code_git_worktrees
                | Infra_store.Code_git_blame
                | Infra_store.Code_git_log
                | Infra_store.Code_review ->
                    Enter_noop)
          | Nav.Infra_activity_logs ->
              if m.infra.acting_rail_open && m.nav.pane_index = 2 then
                let acting = Infra_lists.acting_keepers m in
                match
                  List.nth_opt acting
                    (Text_util.clamp_index (List.length acting)
                       m.infra.acting_selected_index)
                with
                | Some k ->
                    Enter_jump_keeper
                      {
                        name = k;
                        tab = Some Nav.Keeper_trace;
                        trace_section = Some Keeper_context_store.Trace_runtime;
                        causal_turn_ref = None;
                      }
                | None -> Enter_noop
              else (
                match Infra_store.selected_timeline_entry m.infra with
                | Some (Infra_store.Entry_log _) -> Enter_toggle_zoom
                | Some (Infra_store.Entry_event { keeper = Some k; _ }) ->
                    Enter_jump_keeper
                      {
                        name = k;
                        tab = Some Nav.Keeper_trace;
                        trace_section = Some Keeper_context_store.Trace_runtime;
                        causal_turn_ref = None;
                      }
                | Some (Infra_store.Entry_event { keeper = None; _ }) | None ->
                    Enter_noop)
          | Nav.Infra_repos_changes ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then
                match Infra_store.selected_change m.infra with
                | Some { keeper; turn_ref = Some turn_ref; _ } ->
                    Enter_jump_keeper
                      {
                        name = keeper;
                        tab = Some Nav.Keeper_trace;
                        trace_section = Some Keeper_context_store.Trace_causal;
                        causal_turn_ref = Some turn_ref;
                      }
                | Some { turn_ref = None; _ } | None -> Enter_noop
              else Enter_noop))

let reset_knowledge_zoom_transient (k : Knowledge_state.t) =
  k |> Knowledge_board_store.reset_thread_view |> Knowledge_board_store.clear_armed_vote
  |> Knowledge_documents_store.clear_pending_wiki_edit
  |> Knowledge_documents_store.set_artifact_search ""

let unzoom_view (m : Model.t) : Model.t =
  let knowledge =
    if Nav.equal_workspace m.nav.workspace Nav.Knowledge then
      reset_knowledge_zoom_transient m.knowledge
    else Knowledge_board_store.clear_armed_vote m.knowledge
  in
  let m0 =
    {
      m with
      knowledge;
      nav =
        {
          m.nav with
          zoomed = false;
          pre_zoom_pane_index = None;
          json_scroll_offset = 0;
        };
      infra = { m.infra with show_raw_json = false };
    }
  in
  let max_pane = max 0 (Pane_layout.focusable_pane_count m0 - 1) in
  let restored =
    match m.nav.pre_zoom_pane_index with
    | Some p -> max 0 (min max_pane p)
    | None -> max 0 (min max_pane m0.nav.pane_index)
  in
  { m0 with nav = { m0.nav with pane_index = restored } }

let toggle_zoom_view (m : Model.t) : Model.t * bool * Cmd.t list =
  let missing_schedule =
    Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_schedules
    && Option.is_none (Work_store.selected_schedule m.work)
  in
  if missing_schedule || not (Model.can_zoom_current_view m) then
    if m.nav.zoomed then (unzoom_view m, false, [])
    else (m, false, [])
  else if m.nav.zoomed then (unzoom_view m, false, [])
  else
    let z_pane =
      if
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Pane_layout.keeper_preview_has_inner_split m
        && m.nav.pane_index >= 2
      then 1
      else 0
    in
    let drafts =
      if Nav.equal_workspace m.nav.workspace Nav.Keepers then
        match Model.selected_keeper_name m with
        | Some name -> Drafts.set_active_keeper name m.drafts
        | None -> m.drafts
      else m.drafts
    in
    let work =
      if Nav.equal_workspace m.nav.workspace Nav.Work then
        match m.work.active_tab with
        | Nav.Work_pipeline -> Work_store.reset_goal_dive_state m.work
        | Nav.Work_tasks -> Work_store.reset_task_dive_scroll m.work
        | Nav.Work_schedules ->
            (match Work_store.selected_schedule m.work with
            | None -> m.work
            | Some row ->
                let read query =
                  Cmd.read_of_get ~epoch:m.epoch ~now:m.freshness.last_mono
                    (Cmd.Get_schedule_history query)
                in
                Work_store.start_schedule_history ~read row m.work)
        | Nav.Work_inbox
        | Nav.Work_candle_scorecard
        | Nav.Work_harness ->
            m.work
      else m.work
    in
    let next =
      {
        m with
        drafts;
        work;
        knowledge = Knowledge_board_store.clear_armed_vote m.knowledge;
        nav =
          {
            m.nav with
            zoomed = true;
            pre_zoom_pane_index = Some m.nav.pane_index;
            pane_index = z_pane;
            json_scroll_offset = 0;
          };
      }
    in
    (next, true, View_fetches.fetches_for_current_view next)

let follow_wiki_link ~link ~target (m : Model.t) =
  match Knowledge_documents_store.selected_wiki_slug m.knowledge with
  | None -> (m, [])
  | Some from ->
      let knowledge = Knowledge_documents_store.follow_wiki_link ~from ~link ~target m.knowledge in
      let next = { m with knowledge } in
      (next, View_fetches.fetches_for_current_view next)

let dive_selected (m : Model.t) =
  match enter_plan m with
  | Enter_noop -> (m, [])
  | Enter_toggle_zoom ->
      let next, _, cmds = toggle_zoom_view m in
      (next, cmds)
  | Enter_jump_keeper { name; tab; trace_section; causal_turn_ref } ->
      Nav_jump.jump_to_keeper ?tab ?trace_section ?causal_turn_ref m name
  | Enter_jump_knowledge_thread post_id ->
      Nav_jump.jump_to_knowledge_thread ~return_from:m m post_id
  | Enter_follow_wiki_link { link; target } -> follow_wiki_link ~link ~target m
  | Enter_jump_goal goal_id ->
      Nav_jump.jump_to_goal ~zoomed:true ~return_from:m m goal_id
  | Enter_jump_task task_id ->
      Nav_jump.jump_to_task ~zoomed:true ~return_from:m m task_id
  | Enter_pin_memory_diff { keeper; from_rev; to_rev } ->
      let knowledge =
        Knowledge_memory_store.pin_memory_diff_revs ~keeper ~from_rev ~to_rev
          m.knowledge
      in
      let m_pinned = { m with knowledge } in
      let next =
        if (not m_pinned.nav.zoomed) && Model.can_zoom_current_view m_pinned
        then
          {
            m_pinned with
            nav =
              {
                m_pinned.nav with
                zoomed = true;
                pre_zoom_pane_index = Some m_pinned.nav.pane_index;
                pane_index = 0;
              };
          }
        else m_pinned
      in
      (next, View_fetches.fetches_for_current_view next)
  | Enter_expand_company company ->
      ( {
          m with
          fleet = Fleet_roster.toggle_company_collapsed company m.fleet;
        }
      , [] )
  | Enter_keeper_action cmds | Enter_dispatch cmds -> (m, cmds)
  | Enter_fetch_tool_result { keeper; execution_id; params } ->
      dispatch_tool_result_fetch ~keeper ~execution_id ~params m
  | Enter_open_machine_stream { source; instance_id } ->
      ({ m with runtime = Runtime_addons_store.open_machine_view ~instance_id source m.runtime }, [])
  | Enter_open_inspector insp -> Nav_open.open_inspector m insp
  | Enter_attention entry -> Attention_answers.dive_attention_entry m entry
  | Enter_fetch_memory_diff ->
      ( m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_memory_diff
                  {
                    keeper = m.knowledge.memory_diff_keeper;
                    window = m.knowledge.memory_diff_window;
                  };
            };
        ] )
  | Enter_open_memory_reading entry ->
      View_fetches.read_memory_transcript
        { m with knowledge = Knowledge_memory_store.open_memory_reading entry m.knowledge }
  | Enter_scope_memory keeper ->
      let knowledge =
        Knowledge_memory_store.set_memory_diff_keeper keeper m.knowledge
      in
      let next = { m with nav = { m.nav with pane_index = 1 }; knowledge } in
      (next, View_fetches.fetches_for_current_view next)
  | Enter_toggle_fact_category cat ->
      ( {
          m with
          knowledge = Knowledge_memory_store.toggle_fact_category cat m.knowledge;
        }
      , [] )
  | Enter_toggle_keeper_folder { keeper; folder } ->
      let keeper_changes, now_opened =
        Keeper_changes_store.toggle_folder ~keeper ~folder m.keeper_changes
      in
      let next = { m with keeper_changes } in
      let cmds =
        if now_opened then View_fetches.keeper_files_fetches next else []
      in
      (next, cmds)
  | Enter_code_toggle_dir { scope; path } ->
      let was_expanded =
        Infra_store.String_set.mem path m.infra.code.expanded_dirs
      in
      let infra = Infra_store.toggle_code_dir path m.infra in
      let needs_children =
        (not was_expanded)
        && not (Infra_store.String_map.mem path infra.code.children_by_dir)
      in
      let cmds =
        if needs_children then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req = Cmd.Get_workspace_children { scope; dir = path };
              };
          ]
        else []
      in
      ({ m with infra }, cmds)
  | Enter_code_open_file { scope; path } ->
      let infra =
        m.infra
        |> Infra_store.set_code_active_file (Some path)
        |> Infra_store.set_code_right_mode Infra_store.Code_file
      in
      let nav = { m.nav with pane_index = 1 } in
      ( { m with nav; infra }
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_workspace_file { scope; path } };
        ] )
  | Enter_code_jump_match { scope; path; line } ->
      let search_result =
        if Observed.is_loading m.infra.code.search_result then
          Observed.unreported
        else m.infra.code.search_result
      in
      let code =
        {
          m.infra.code with
          active_file_path = Some path;
          right_mode = Infra_store.Code_file;
          active_search_query = None;
          search_result;
          file_scroll_offset = max 0 (line - 1);
          file_cursor_line = max 0 (line - 1);
          pending_jump_line = Some (path, line);
        }
      in
      ( { m with infra = { m.infra with code } }
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_workspace_file { scope; path } };
        ] )

type enter_hint =
  | Enter_hint_hidden
  | Enter_hint_machine_stream
  | Enter_hint_dive
  | Enter_hint_memory_reading
  | Enter_hint_edit_field
  | Enter_hint_confirm_field

(* Keeper config takes Enter before the keymap does
   (Update_key_keeper_config.dispatch_keeper_config_key, behind the same condition): Enter
   starts editing the selected field, or confirms the edit in progress. *)
let enter_hint (m : Model.t) =
  if Sidebar_layout.sidebar_has_focus m then
    Enter_hint_dive
  else if Pane_focus.is_keeper_config_active m && not (Drafts.is_focused m.drafts) then
    if Config_store.is_editing_field m.config then Enter_hint_confirm_field
    else Enter_hint_edit_field
  else if
    Option.is_none (Memory_diagram.active_diagram m)
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Pulse
  then
    (* Fast existence checks for Pulse panes avoid full company grouping /
       thread sorting / goal sorting just to decide whether Enter dives. *)
    let has_target =
      match Model.active_pulse_pane m with
      | Model.Pulse_attention ->
          Option.is_some (Attention.current_triage_item m.attention)
      | Model.Pulse_companies ->
          if String.equal (String.trim m.fleet.filter_query) "" then
            match Observed.to_option m.fleet.keepers with
            | Some (_ :: _) -> true
            | Some [] | None -> false
          else Fleet_roster.filtered_keepers m.fleet <> []
      | Model.Pulse_goals ->
          List.exists
            (fun (g : Wire_goals.goal) ->
              match g.phase with
              | Wire_goals.Awaiting_confirmation
              | Wire_goals.Verifying
              | Wire_goals.Executing ->
                  true
              | Wire_goals.Completed
              | Wire_goals.Dropped
              | Wire_goals.Paused _
              | Wire_goals.Blocked _ ->
                  false)
            (Work_store.goals m.work)
      | Model.Pulse_world -> (
          match Observed.to_option m.knowledge.board with
          | None -> false
          | Some feed ->
              List.exists Wire_board.is_signal feed.posts)
    in
    if has_target then Enter_hint_dive else Enter_hint_hidden
  else if
    Option.is_none (Memory_diagram.active_diagram m)
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
    && m.nav.pane_index = 0
    && (not (Model.is_zoomed_active m))
    && Option.is_none m.knowledge.active_thread_target
  then
    (* Avoid building succession-chain groups in [board_detail_post] just to
       decide whether Enter can zoom a board post. *)
    let has_post =
      match Observed.to_option m.knowledge.board with
      | None -> false
      | Some feed ->
          let k = m.knowledge in
          let q = String.trim k.filter_query in
          if
            (not k.board_signal_only)
            && Option.is_none k.board_hearth
            && String.equal q ""
          then feed.posts <> []
          else
            List.exists
              (fun (p : Wire_board.board_post) ->
                (not k.board_signal_only || Wire_board.is_signal p)
                && (match k.board_hearth with
                    | None -> true
                    | Some h ->
                        Option.equal String.equal
                          (Option.map String.lowercase_ascii p.hearth)
                          (Some (String.lowercase_ascii h)))
                && (String.equal q ""
                    || Text_util.contains_ci ~needle:q p.title
                    || Text_util.contains_ci ~needle:q p.author
                    || Text_util.contains_ci ~needle:q p.body))
              feed.posts
    in
    if has_post then Enter_hint_dive else Enter_hint_hidden
  else
    match enter_plan m with
    | Enter_noop -> Enter_hint_hidden
    | Enter_open_machine_stream _ -> Enter_hint_machine_stream
    | Enter_open_memory_reading _ -> Enter_hint_memory_reading
    | Enter_toggle_zoom
    | Enter_jump_keeper _
    | Enter_jump_knowledge_thread _
    | Enter_follow_wiki_link _
    | Enter_jump_goal _
    | Enter_jump_task _
    | Enter_pin_memory_diff _
    | Enter_expand_company _
    | Enter_keeper_action _ | Enter_fetch_tool_result _ | Enter_dispatch _
    | Enter_open_inspector _ | Enter_attention _
    | Enter_fetch_memory_diff
    | Enter_scope_memory _ | Enter_toggle_fact_category _
    | Enter_toggle_keeper_folder _
    | Enter_code_toggle_dir _ | Enter_code_open_file _
    | Enter_code_jump_match _ ->
        Enter_hint_dive
