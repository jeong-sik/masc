open Masc_tui_core
open Masc_tui_keymap
open Update_action_reads
open Update_action_steps

let toggle_sidebar ~now (m : Model.t) =
  if
    Model.is_too_small_viewport m.viewport
    || Model.equal_breakpoint m.breakpoint Model.Micro
  then (m, [])
  else
    let leaving_focus = Model.keeper_dive_focused m in
    let restored =
      if leaving_focus then
        let m0 =
          {
            m with
            nav = { m.nav with zoomed = false; pre_zoom_pane_index = None };
          }
        in
        let max_pane = max 0 (Model.focusable_pane_count m0 - 1) in
        let restored_pane =
          match m.nav.pre_zoom_pane_index with
          | Some p -> max 0 (min max_pane p)
          | None -> max 0 (min max_pane m0.nav.pane_index)
        in
        { m0 with nav = { m0.nav with pane_index = restored_pane } }
      else m
    in
    let next =
      if not (Model.sidebar_visible restored) then
        Update_nav.enter_sidebar_focus
          { restored with nav = { restored.nav with sidebar_open = Some true } }
      else if not (Model.sidebar_has_focus restored) then
        Update_nav.enter_sidebar_focus restored
      else
        {
          restored with
          nav =
            {
              restored.nav with
              sidebar_open = Some false;
              sidebar_focused = false;
            };
        }
    in
    if
      leaving_focus
      && not (Int.equal (Model.inner_body_width next) (Model.inner_body_width m))
    then Update_nav.refresh_open_memory_diagram ~now next
    else (next, [])

let cycle_focus_pane ~now (m : Model.t) (dir : Keymap.cycle_dir) =
  match m.nav.overlay with
  | Some (Nav.Settings _) ->
      if not (Config_store.is_two_pane_width ~cols:m.viewport.cols) then
        (m, [])
      else if Config_store.is_editing_field m.config then
        let editing_key_opt = m.config.editing_field_key in
        match Config_store.commit_edit_field m.config with
        | Ok c -> (
            match
              Option.bind editing_key_opt (fun key ->
                  apply_staged_tui_pref_if_needed ~now ~key m c)
            with
            | Some (m1, cmds) ->
                ( { m1 with config = Config_store.toggle_pane m1.config }
                , cmds )
            | None -> ({ m with config = Config_store.toggle_pane c }, []))
        | Error reason ->
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.literal reason) m
            , [] )
      else ({ m with config = Config_store.toggle_pane m.config }, [])
  | Some Nav.Palette ->
      let len = Update_nav.palette_len m in
      if len <= 0 then (m, [])
      else
        let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
        let cur = Update_nav.clamp_index len m.palette.selected in
        let selected = (cur + delta + len) mod len in
        let list_h =
          let modal_h = min (max 0 (m.viewport.rows - 4)) 22 in
          let inner_h = max 0 (modal_h - 2) in
          max 1 (inner_h - 3)
        in
        let palette_scroll_offset, _ =
          Masc_tui_ui.Table.compute_viewport ~total_rows:(max 1 len)
            ~viewport_rows:list_h ~scroll:m.nav.palette_scroll_offset
            ~selected:(Some selected)
        in
        ( {
            m with
            palette = { m.palette with selected };
            nav = { m.nav with palette_scroll_offset };
          }
        , [] )
  | Some (Nav.Queue_context _) -> Update_nav.cycle_sub_tab m dir
  | Some (Nav.Inline_action _) -> (
      match m.inline_modal with
      | None -> (m, [])
      | Some modal ->
          let editable =
            (not modal.submitting)
            &&
            match modal.kind, m.drafts.btw with
            | Nav.Btw_query, Drafts.Btw_idle -> true
            | ( Nav.Btw_query
              , ( Drafts.Btw_sending _
                | Drafts.Btw_streaming _
                | Drafts.Btw_answered _
                | Drafts.Btw_failed _ ) ) ->
                false
            | ( ( Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Harness_overrule _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Schedule_form
                | Nav.Connector_form
                | Nav.Repo_add_form
                | Nav.Board_new_post
                | Nav.Board_goal_proposal
                | Nav.Goal_confirmation_proof
                | Nav.Memory_act_form
                | Nav.Wiki_edit_form
                | Nav.Runtime_assign_form
                | Nav.Setup_account_key_form
                | Nav.Setup_login_start_form
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
        | Nav.Ma_keeper_create_form
        | Nav.Ma_keeper_assign_form _
        | Nav.Ma_keeper_turn_form _
                | Nav.Board_comment _
                | Nav.Github_token_form _
                | Nav.Code_finder_form
                | Nav.Code_search_form
                | Nav.Keeper_control_confirm _
                | Nav.Keeper_clear_form _
                | Nav.Keeper_operator_note_form _
                | Nav.Discord_reply_form _
                | Nav.Tool_execute_form _
                | Nav.Skill_create_form
                | Nav.Skill_edit_form _
                | Nav.Skill_delete_confirm _
                | Nav.Prompt_override_form _
                | Nav.Preset_create_form
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Runtime_lane_create
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_create_form
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _ )
              , _ ) ->
                true
          in
          if not editable then (m, [])
          else
            let delta =
              match dir with Keymap.Next -> 1 | Keymap.Prev -> -1
            in
            let next_modal = Model.modal_cycle_field ~delta modal in
            let modal_edit_cursor =
              String.length (Model.modal_active_field_value next_modal)
            in
            ( {
                m with
                inline_modal = Some next_modal;
                nav = { m.nav with modal_edit_cursor };
              }
            , [] ))
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | None -> (m, [])
      | Some modal ->
          let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
          let next_modal =
            modal
            |> Model.ask_modal_set_editing_free_text false
            |> Model.ask_modal_step_question ~delta
          in
          ({ m with ask_modal = Some next_modal }, []))
  | Some (Nav.Account | Nav.Help | Nav.Incidents | Nav.System_gate _) -> (m, [])
  | None ->
      let n = Model.focusable_pane_count m in
      let sync_pane (base : Model.t) next_pane =
        Update_nav.clamp_for_pane
          { base with nav = { base.nav with pane_index = next_pane } }
      in
      if Model.sidebar_has_focus m then
        let base = Update_nav.exit_sidebar_focus m in
        let target_pane =
          match dir with
          | Keymap.Next -> 0
          | Keymap.Prev -> Int.max 0 (Model.focusable_pane_count base - 1)
        in
        (sync_pane base target_pane, [])
      else (
        let cur =
          if n <= 0 then 0 else Int.max 0 (Int.min (n - 1) m.nav.pane_index)
        in
        let out_of_range = m.nav.pane_index >= n || m.nav.pane_index < 0 in
        match dir with
        | Keymap.Next ->
            if out_of_range then (sync_pane m 0, [])
            else if cur + 1 < n then (sync_pane m (cur + 1), [])
            else if Model.sidebar_visible m then
              (Update_nav.enter_sidebar_focus m, [])
            else if n <= 1 then (m, [])
            else (sync_pane m 0, [])
        | Keymap.Prev ->
            if out_of_range then (sync_pane m (Int.max 0 (n - 1)), [])
            else if cur > 0 then (sync_pane m (cur - 1), [])
            else if Model.sidebar_visible m then
              (Update_nav.enter_sidebar_focus m, [])
            else if n <= 1 then (m, [])
            else (sync_pane m (n - 1), []))

let focus_composer (m : Model.t) =
  if
    Model.is_too_small_viewport m.viewport
    || Model.equal_breakpoint m.breakpoint Model.Micro
  then (m, [])
  else
    match m.nav.overlay with
    | Some
        (Nav.System_gate
           (Nav.Micro_viewport | Nav.Auth_gate | Nav.Server_offline)) ->
        (m, [])
    | Some
        ( Nav.Help
        | Nav.Account
        | Nav.Palette
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.System_gate Nav.Media_viewer )
    | None ->
        let m0 = Update_nav.exit_sidebar_focus m in
        let nav = { m0.nav with overlay = None; filter_focused = false } in
        ( {
            m0 with
            nav;
            inline_modal = None;
            image_inspector = None;
            ask_modal =
              (if Model.has_preserved_ask_return nav then m0.ask_modal
               else None);
            drafts =
              m0.drafts
              |> Update_nav.clear_btw_if_leaving m0
              |> Drafts.set_focus true;
          }
        , [] )

let focus_filter (m : Model.t) =
  if Model.is_too_small_viewport m.viewport then (m, [])
  else
    match m.nav.overlay with
    | Some (Nav.Settings _ | Nav.Incidents | Nav.Help) ->
        ( {
            m with
            nav = { m.nav with filter_focused = true };
            drafts = Drafts.set_focus false m.drafts;
          }
        , [] )
    | Some
        ( Nav.Palette
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Account
        | Nav.System_gate _ ) ->
        (m, [])
    | None ->
        if Model.equal_breakpoint m.breakpoint Model.Micro then (m, [])
        else
          let m = Update_nav.exit_sidebar_focus m in
        (
        if Model.is_keeper_config_active m then
          ( {
              m with
              nav = { m.nav with filter_focused = true };
              drafts = Drafts.set_focus false m.drafts;
            }
          , [] )
        else
          match Model.active_inspector m with
          | Some _ ->
              focus_composer_for_slash m
          | None -> (
              match m.nav.workspace with
              | Nav.Pulse -> focus_composer_for_slash m
              | Nav.Keepers
                when Model.is_in_keeper_chat m
                     || (Model.is_zoomed_active m) ->
                  focus_composer_for_slash m
              | Nav.Work
              | Nav.Knowledge
              | Nav.Keepers
              | Nav.Runtime
              | Nav.Infra ->
                  ( {
                      m with
                      nav = { m.nav with filter_focused = true };
                      drafts = Drafts.set_focus false m.drafts;
                    }
                  , [] )))

let dive_selected ~now (m : Model.t) =
  if Model.sidebar_has_focus m then
    Update_nav.activate_sidebar_cursor m
  else if Option.is_some (Model.personal_memory_focused m) then
    begin_personal_memory_confirmation ~now m
  else
    match Model.active_inspector m with
    | Some (Nav.File_inspector peek) -> open_file_peek_in_code m peek
    | Some
        ( Nav.Verification_inspector _ | Nav.Tool_inspector _
        | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ )
    | None ->
        Update_nav.dive_selected m

let pop_back_or_close ~now (m : Model.t) =
  match m.nav.overlay with
  | Some overlay -> Update_back_overlay.close ~now overlay m
  | None -> Update_back_workspace.back ~now m

let open_account (m : Model.t) =
  match m.nav.overlay with
  | Some Nav.Account ->
      ( {
          m with
          nav =
            {
              m.nav with
              overlay = None;
              return_overlay = None;
              filter_focused = false;
            };
          account = Account_store.close_token_editor m.account;
        }
      , [] )
  | Some
      ( Nav.Palette
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help
      | Nav.System_gate _ )
  | None ->
      Update_nav.open_overlay m Nav.Account

let open_help (m : Model.t) =
  match m.nav.overlay with
  | Some Nav.Help ->
      ( {
          m with
          nav =
            {
              m.nav with
              overlay = m.nav.return_overlay;
              return_overlay = None;
              help_filter_query = "";
              help_scroll_offset = 0;
              filter_focused = false;
            };
        }
      , [] )
  | Some
      ( Nav.Palette
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Account
      | Nav.Ask_answer
      | Nav.System_gate _ )
  | None ->
      Update_nav.open_overlay m Nav.Help

let open_queue_context (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Queue_context _) ->
      ({ m with nav = { m.nav with overlay = None } }, [])
  | Some
      ( Nav.Palette
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ )
  | None ->
      Update_nav.open_overlay m (Nav.Queue_context Nav.Drawer_queue)

let move ~now (m : Model.t) (dir : Keymap.move_dir) =
  match Model.personal_memory_focused m, dir with
  | Some _, (Keymap.Up | Down | Page_up | Page_down | Home | End) ->
      ( set_personal_memory m
          (Personal_memory_store.move ~direction:dir
             ~page_rows:m.viewport.rows m.personal_memory)
      , [] )
  | Some _, (Keymap.Left | Right) | None, _ ->
  match m.nav.overlay, dir with
  | Some (Nav.Settings _), (Keymap.Left | Keymap.Right) ->
      step_settings_pane_lr ~now m dir
  | ( Some (Nav.Settings _)
    , ( Keymap.Up
      | Keymap.Down
      | Keymap.Page_up
      | Keymap.Page_down
      | Keymap.Home
      | Keymap.End ) )
  | ( ( Some
          ( Nav.Palette
          | Nav.Incidents
          | Nav.Queue_context _
          | Nav.Inline_action _
          | Nav.Ask_answer
          | Nav.Account
          | Nav.Help
          | Nav.System_gate _ )
      | None )
    , ( Keymap.Up
      | Keymap.Down
      | Keymap.Left
      | Keymap.Right
      | Keymap.Page_up
      | Keymap.Page_down
      | Keymap.Home
      | Keymap.End ) ) ->
      Update_nav_move.apply_move m dir

let open_personal_memory (m : Model.t) =
  match Model.personal_memory_focused m with
  | Some _ ->
      ( set_personal_memory m
          (Personal_memory_store.close m.personal_memory)
      , [] )
  | None -> (
      match
        if Model.sidebar_has_focus m then None
        else active_keeper_for_tab Nav.Keeper_memory m
      with
      | Some keeper -> View_fetches.open_personal_memory ~keeper m
      | None -> (m, []))

let quit_app ~now (m : Model.t) =
  let is_armed =
    match m.quit_armed_at with
    | Some armed_at ->
        let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
        elapsed >= 0.0 && elapsed <= Model.quit_arm_window_s
    | None -> false
  in
  if is_armed then
    (Model.disarm_quit m, [ Cmd.Quit Exit_reason.Quit_key ])
  else
    let next =
      { m with quit_armed_at = Some now }
      |> Model.with_toast ~now ~duration_s:Model.quit_arm_window_s
           ~tag:Model.Toast_quit_arm ~level:Model.Toast_warning
           Model.quit_arm_toast_message
    in
    (next, [])
