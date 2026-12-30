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
        let max_pane = max 0 (Pane_layout.focusable_pane_count m0 - 1) in
        let restored_pane =
          match m.nav.pre_zoom_pane_index with
          | Some p -> max 0 (min max_pane p)
          | None -> max 0 (min max_pane m0.nav.pane_index)
        in
        { m0 with nav = { m0.nav with pane_index = restored_pane } }
      else m
    in
    let next =
      if not (Sidebar_layout.sidebar_visible restored) then
        Nav_sidebar.enter_sidebar_focus
          { restored with nav = { restored.nav with sidebar_open = Some true } }
      else if not (Sidebar_layout.sidebar_has_focus restored) then
        Nav_sidebar.enter_sidebar_focus restored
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
      && not (Int.equal (Pane_layout.inner_body_width next) (Pane_layout.inner_body_width m))
    then Memory_diagram_open.refresh_open_memory_diagram ~now next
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
      let len = Palette_search.palette_len m in
      if len <= 0 then (m, [])
      else
        let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
        let cur = Text_util.clamp_index len m.palette.selected in
        let selected = (cur + delta + len) mod len in
        let palette_scroll_offset =
          Palette_search.compute_scroll_for_selection ~selected m
        in
        ( {
            m with
            palette = { m.palette with selected };
            nav = { m.nav with palette_scroll_offset };
          }
        , [] )
  | Some (Nav.Queue_context _) -> Nav_tabs.cycle_sub_tab m dir
  | Some (Nav.Inline_action _) -> (
      match m.inline_modal with
      | None -> (m, [])
      | Some modal ->
          if not (Modal_form.is_editable m modal) then (m, [])
          else
            let delta =
              match dir with Keymap.Next -> 1 | Keymap.Prev -> -1
            in
            ( Update_form_edit.show (Modal_form.modal_cycle_field ~delta modal) m
            , [] ))
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | None -> (m, [])
      | Some modal ->
          let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
          let next_modal =
            modal
            |> Ask_modal_draft.ask_modal_set_editing_free_text false
            |> Ask_modal_draft.ask_modal_step_question ~delta m
          in
          ({ m with ask_modal = Some next_modal }, []))
  | Some (Nav.Account | Nav.Help | Nav.Incidents | Nav.System_gate _) -> (m, [])
  | None ->
      let n = Pane_layout.focusable_pane_count m in
      let sync_pane (base : Model.t) next_pane =
        Nav_clamp.clamp_for_pane
          { base with nav = { base.nav with pane_index = next_pane } }
      in
      if Sidebar_layout.sidebar_has_focus m then
        let base = Nav_sidebar.exit_sidebar_focus m in
        let target_pane =
          match dir with
          | Keymap.Next -> 0
          | Keymap.Prev -> Int.max 0 (Pane_layout.focusable_pane_count base - 1)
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
            else if Sidebar_layout.sidebar_visible m then
              (Nav_sidebar.enter_sidebar_focus m, [])
            else if n <= 1 then (m, [])
            else (sync_pane m 0, [])
        | Keymap.Prev ->
            if out_of_range then (sync_pane m (Int.max 0 (n - 1)), [])
            else if cur > 0 then (sync_pane m (cur - 1), [])
            else if Sidebar_layout.sidebar_visible m then
              (Nav_sidebar.enter_sidebar_focus m, [])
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
        let m0 = Nav_sidebar.exit_sidebar_focus m in
        let nav = { m0.nav with overlay = None; filter_focused = false } in
        ( {
            m0 with
            nav;
            inline_modal = None;
            image_inspector = None;
            ask_modal =
              (if Pane_layout.has_preserved_ask_return nav then m0.ask_modal
               else None);
            drafts =
              m0.drafts
              |> Nav_sidebar.clear_btw_if_leaving m0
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
          let m = Nav_sidebar.exit_sidebar_focus m in
        (
        if Pane_focus.is_keeper_config_active m then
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
              | Nav.Runtime when Pane_focus.models_in_front m -> focus_composer_for_slash m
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
  if Sidebar_layout.sidebar_has_focus m then
    Nav_open.activate_sidebar_cursor m
  else if Option.is_some (Pane_focus.personal_memory_focused m) then
    begin_personal_memory_confirmation ~now m
  else
    match Model.active_inspector m with
    | Some (Nav.File_inspector peek) -> open_file_peek_in_code m peek
    | Some
        ( Nav.Verification_inspector _ | Nav.Tool_inspector _
        | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ )
    | None ->
        Nav_enter.dive_selected m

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
      Nav_open.open_overlay m Nav.Account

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
      Nav_open.open_overlay m Nav.Help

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
      Nav_open.open_overlay m (Nav.Queue_context Nav.Drawer_queue)

let move ?(bypass_composer = false) ~now (m : Model.t) (dir : Keymap.move_dir) =
  let personal_memory =
    if bypass_composer then
      if
        Option.is_none m.nav.overlay
        && (not m.nav.filter_focused)
        && (not (Sidebar_layout.sidebar_has_focus m))
        && Option.is_none (Model.active_inspector m)
        && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
      then Pane_focus.personal_memory_in_front m
      else None
    else Pane_focus.personal_memory_focused m
  in
  match personal_memory, dir with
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
      Update_nav_move.apply_move ~bypass_composer m dir

let open_personal_memory (m : Model.t) =
  match Pane_focus.personal_memory_focused m with
  | Some _ ->
      ( set_personal_memory m
          (Personal_memory_store.close m.personal_memory)
      , [] )
  | None -> (
      match
        if Sidebar_layout.sidebar_has_focus m then None
        else active_keeper_for_tab Nav.Keeper_memory m
      with
      | Some keeper -> View_fetches.open_personal_memory ~keeper m
      | None -> (m, []))

let quit_app ~now (m : Model.t) =
  if Armed_actions.quit_is_armed ~now m then
    (Armed_actions.disarm_quit m, [ Cmd.Quit Exit_reason.Quit_key ])
  else
    let next =
      { m with quit_armed_at = Some now }
      |> Model.with_toast ~now ~duration_s:Armed_actions.quit_arm_window_s
           ~tag:Model.Toast_quit_arm ~level:Model.Toast_warning
           Armed_actions.quit_arm_toast_message
    in
    (next, [])
