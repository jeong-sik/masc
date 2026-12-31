open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_modals
open Update_action_steps

let closed (m : Model.t) =
  {
    m with
    nav = { m.nav with overlay = None };
    global_search = Global_search_store.reset m.global_search;
  }

let slash_command ~now (m : Model.t) (spec : Slash.spec) =
  match spec.id with
  | Cmd_btw -> Nav_forms.open_inline_modal m Nav.Btw_query
  | Cmd_exec ->
      Nav_forms.open_inline_modal m
        (Nav.Tool_execute_form { tool_name = None; args_json = "{}" })
  | Cmd_pulse | Cmd_work | Cmd_knowledge | Cmd_keepers | Cmd_runtime | Cmd_infra | Cmd_keeper
  | Cmd_model | Cmd_config | Cmd_incidents | Cmd_jump | Cmd_voice | Cmd_attach | Cmd_detach
  | Cmd_paste_image | Cmd_play | Cmd_stop | Cmd_page | Cmd_music | Cmd_discord_reply | Cmd_wake
  | Cmd_up | Cmd_resume | Cmd_pause | Cmd_down | Cmd_queue | Cmd_context | Cmd_ctl | Cmd_gate
  | Cmd_skill | Cmd_prompt | Cmd_preset | Cmd_addon | Cmd_browser | Cmd_tools | Cmd_clear
  | Cmd_theme | Cmd_lang | Cmd_account | Cmd_help | Cmd_restart | Cmd_quit -> (
      match Slash.parse spec.name with
      | Ok cmd -> Update_slash.execute ~now m cmd
      | Error _ -> start_command ~now spec m)

(* Zoomed when the detail pane would not fit beside the list. *)
let dive_sandbox (m : Model.t) keeper =
  let infra =
    m.infra
    |> Infra_store.set_tab Nav.Infra_sandboxes
    |> Infra_store.select_sandbox_by_keeper ~fleet:m.fleet keeper
  in
  let there = { m with infra } in
  let nav =
    {
      there.nav with
      workspace = Nav.Infra;
      inspector = None;
      inspector_return = None;
      overlay = None;
      zoomed = false;
    }
  in
  let zoomed = not (Pane_layout.detail_visible { there with nav }) in
  Nav_jump.jump_to_workspace ~pane_index:1 ~zoomed ~return_from:m there Nav.Infra

let fallback_workspace_repo_id (m : Model.t) =
  match m.server_identity.workspace with
  | None -> None
  | Some ws ->
      let name = Filename.basename ws.base_path in
      let id =
        if String.equal name "" || String.equal name "/" || String.equal name "."
        then "workspace"
        else name
      in
      Some id

let scope_for_repository (m : Model.t) repository_id =
  let trimmed = String.trim repository_id in
  if String.equal trimmed "" then Wire_infra.Ws_project
  else
    match Observed.to_option m.infra.repositories with
    | Some repos
      when not
             (List.exists
                (fun (r : Wire_infra.repository) -> String.equal r.id trimmed)
                repos.repositories) ->
        Wire_infra.Ws_project
    | Some _ -> Wire_infra.Ws_repo trimmed
    | None ->
        if Option.equal String.equal (fallback_workspace_repo_id m) (Some trimmed)
        then Wire_infra.Ws_project
        else Wire_infra.Ws_repo trimmed

let dive_code_location (m : Model.t) ~repository_id ~path ~line =
  let scope = scope_for_repository m repository_id in
  let infra =
    m.infra |> Infra_store.set_tab Nav.Infra_code |> Infra_store.set_code_scope scope
  in
  let search_result =
    if Observed.is_loading infra.code.search_result then Observed.unreported
    else infra.code.search_result
  in
  let target_line = Option.value line ~default:1 in
  let zero_based = max 0 (target_line - 1) in
  let code =
    {
      infra.code with
      active_file_path = Some path;
      right_mode = Infra_store.Code_file;
      active_search_query = None;
      search_result;
      file_scroll_offset = zero_based;
      file_cursor_line = zero_based;
      pending_jump_line = Option.map (fun l -> (path, l)) line;
    }
  in
  let next, cmds =
    Nav_jump.jump_to_workspace ~pane_index:1 ~return_from:m
      { m with infra = { infra with code } }
      Nav.Infra
  in
  ( next
  , cmds
    @ [
        Cmd.Http_get
          { epoch = next.epoch; req = Cmd.Get_workspace_file { scope; path } };
      ] )

let dive_global_goal (m : Model.t) goal_id =
  match Work_store.select_goal_by_id ~goal_id m.work with
  | Ok _ -> Nav_jump.jump_to_goal ~zoomed:true ~return_from:m m goal_id
  | Error `Not_listed ->
      let work =
        m.work
        |> Work_store.set_tab Nav.Work_pipeline
        |> Work_store.set_goal_phase_filter Work_store.Goal_filter_all
        |> Work_store.set_filter goal_id
      in
      Nav_jump.jump_to_workspace ~return_from:m { m with work } Nav.Work

let dive_global_task (m : Model.t) task_id =
  match Work_store.select_task_by_id ~task_id m.work with
  | Ok _ -> Nav_jump.jump_to_task ~zoomed:true ~return_from:m m task_id
  | Error `Not_listed ->
      let work =
        m.work
        |> Work_store.set_tab Nav.Work_tasks
        |> Work_store.set_task_status_filter Work_store.Status_all
        |> Work_store.set_filter task_id
      in
      Nav_jump.jump_to_workspace ~return_from:m { m with work } Nav.Work

let choose ~now ~press (m : Model.t) : Palette_search.palette_action -> _ = function
  | Pal_keymap_action action -> press m action
  | Pal_create_keeper_group ->
      Nav_forms.open_inline_modal m Nav.Keeper_group_create_form
  | Pal_slash_spec spec -> slash_command ~now m spec
  | Pal_keeper_lifecycle { keeper; op } -> (
      match op with
      | Op_wake_or_online -> dispatch_keeper_smart_wake ~now ~name:keeper m
      | Op_pause -> dispatch_keeper_pause ~now ~name:keeper m
      | Op_resume -> dispatch_keeper_resume ~now ~name:keeper m
      | Op_shutdown -> open_keeper_lifecycle_modal m ~keeper ~default_action:"shutdown")
  | Pal_menu_target target -> Nav_open.navigate_menu_target m target
  | Pal_dive_keeper name ->
      Nav_jump.jump_to_keeper ~preserve_return:true ~tab:Nav.Keeper_chat m name
  | Pal_select_company company ->
      let fleet = Fleet_roster.set_filter company m.fleet in
      Nav_jump.switch_workspace { m with fleet } Nav.Keepers
  | Pal_dive_goal id -> Nav_jump.jump_to_goal ~zoomed:true ~return_from:m m id
  | Pal_dive_task id -> Nav_jump.jump_to_task ~zoomed:true ~return_from:m m id
  | Pal_dive_global_goal id -> dive_global_goal m id
  | Pal_dive_global_task id -> dive_global_task m id
  | Pal_dive_thread id -> Nav_jump.jump_to_knowledge_thread ~return_from:m m id
  | Pal_dive_comment { post_id; comment_id } ->
      let next, cmds = Nav_jump.jump_to_knowledge_thread ~return_from:m m post_id in
      let loaded_comment_status =
        match next.knowledge.active_thread with
        | Observed.Value { data = tp, comments; freshness; _ } -> (
            match freshness with
            | Observed.Fresh when String.equal tp.id post_id ->
                if
                  List.exists
                    (fun (c : Wire_board.board_comment) ->
                      String.equal c.id comment_id)
                    comments
                then `Loaded_found
                else `Loaded_fresh_missing
            | Observed.Fresh | Observed.Stale -> `Need_reply)
        | Observed.Loading _
        | Observed.Failed _
        | Observed.Absent
        | Observed.Unreported ->
            `Need_reply
      in
      let thread_comment_jump, extra_cmds =
        match loaded_comment_status with
        | `Loaded_found -> (None, [])
        | `Loaded_fresh_missing ->
            ( Some (Knowledge_state.Comment_jump_pending { post_id; comment_id })
            , [
                Cmd.Http_get
                  { epoch = next.epoch; req = Cmd.Get_board_thread { post_id } };
              ] )
        | `Need_reply ->
            ( Some (Knowledge_state.Comment_jump_pending { post_id; comment_id })
            , [] )
      in
      let knowledge =
        {
          next.knowledge with
          thread_view = Knowledge_state.Thread_comments;
          thread_selected_comment = Some comment_id;
          thread_comment_jump;
          thread_comment_scroll = 0;
        }
      in
      ({ next with knowledge }, cmds @ extra_cmds)
  | Pal_dive_wiki slug -> Nav_jump.jump_to_knowledge_wiki ~return_from:m m slug
  | Pal_dive_code_location { repository_id; path; line; memo_author = _ } ->
      dive_code_location m ~repository_id ~path ~line
  | Pal_dive_sandbox keeper -> dive_sandbox m keeper
  | Pal_open_infra_sandboxes pool ->
      let infra =
        m.infra |> Infra_store.set_tab Nav.Infra_sandboxes |> Infra_store.set_filter pool
      in
      Nav_jump.switch_workspace { m with infra } Nav.Infra
  | Pal_open_setting { full_key; tab } ->
      let config =
        m.config
        |> Config_store.set_target Wire_config.Target_runtime
        |> Config_store.set_tab tab
        |> Config_store.set_search_query full_key
      in
      Nav_open.open_overlay { m with config } (Nav.Settings config.active_tab)

let highlighted (m : Model.t) lines =
  List.nth_opt lines (Text_util.clamp_index (List.length lines) m.palette.selected)

let confirm ~now ~press (m : Model.t) =
  match m.palette.mode with
  | Palette_commands -> (
      match highlighted m (Palette_search.palette_entries m) with
      | Some entry -> choose ~now ~press (closed m) entry.action
      | None ->
          if Global_search_store.is_waiting m.global_search then (m, [])
          else (closed m, []))
  | Palette_keepers -> (
      match highlighted m (Palette_search.palette_filtered_keepers m) with
      | Some keeper ->
          Nav_jump.jump_to_keeper ~preserve_return:true ~tab:Nav.Keeper_chat (closed m)
            keeper.name
      | None -> (closed m, []))
  | Palette_discord_replies { workspace; _ } -> (
      match List.nth_opt (Palette_search.palette_discord_sources m) m.palette.selected with
      | Some { target = { keeper; chat_id; origin }; _ } ->
          Nav_forms.open_inline_modal m
            (Nav.Discord_reply_form
               {
                 keeper;
                 chat_id;
                 guild_id = origin.guild_id;
                 channel_id = origin.channel_id;
                 message_id = origin.original_message_id;
                 workspace_base_path = workspace.base_path;
                 workspace_masc_root = workspace.masc_root;
               })
      | None -> (m, []))
