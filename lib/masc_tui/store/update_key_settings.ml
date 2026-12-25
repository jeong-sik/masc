open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
let save_settings_config = Update_action_steps.save_settings_config

let stage_remove_settings_key ~now (m : Model.t) =
  let cfg0 =
    if not (Config_store.is_two_pane_width ~cols:m.viewport.cols) then
      Config_store.set_pane Config_store.Pane_inspector m.config
    else m.config
  in
  match cfg0.settings_pane with
  | Config_store.Pane_tree ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"[Tab]으로 검사기(오른쪽)로 이동한 뒤 키를 삭제하세요"
             ~en:"Press [Tab] to focus the inspector before removing a key")
          m
      , [] )
  | Config_store.Pane_inspector -> (
      match Config_store.stage_remove_selected cfg0 with
      | Ok config ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:"키 삭제 스테이징 토글됨 (d: 미리보기 · Ctrl+S: 저장)"
                 ~en:"Toggled key removal (d: dry-run · Ctrl+S: save)")
              { m with config }
          , [] )
      | Error reason ->
          ( Model.with_toast ~now ~level:Model.Toast_warning (Say.literal reason)
              m
          , [] ))

let settings_is_open (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Settings _) -> true
  | Some
      ( Nav.Palette
      | Nav.Account
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help
      | Nav.System_gate _ )
  | None -> false

let guard_settings_dirty_leave ~now (m : Model.t) act =
  let next, commands = Update_actions.execute_action ~now m act in
  if settings_is_open m && not (settings_is_open next)
     && not (Keymap.equal_action act Keymap.Pop_back_or_close)
     && Config_store.dirty_count m.config > 0
  then
    let n = Config_store.dirty_count m.config in
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Say.make
           ~ko:
             (Printf.sprintf
                "저장하지 않은 변경 %d건 — [Ctrl+S]로 저장하거나 [Esc] 두 번으로 버리고 닫은 뒤 다시 시도하세요"
                n)
           ~en:
             (Printf.sprintf
                "%d unsaved change(s) — save with [Ctrl+S], or press [Esc] twice to discard and close, then retry"
                n))
        { m with
          nav = { m.nav with filter_focused = false };
          config = Config_store.disarm_discard_confirm m.config }
    , [] )
  else (next, commands)

let patch_response_diff_row_count (resp : Wire_config.patch_response) =
  if resp.diff_hunks <> [] then
    List.fold_left
      (fun acc (h : Wire_config.diff_hunk) -> acc + List.length h.lines)
      0 resp.diff_hunks
  else List.length (Masc_tui_ui.Diff.parse_unified resp.unified_diff)

let settings_dry_run_max_scroll (m : Model.t) =
  match m.config.dry_run_preview with
  | Config_store.Dry_run_idle
  | Config_store.Dry_run_loading
  | Config_store.Dry_run_failed _ ->
      0
  | Config_store.Dry_run_ready resp ->
      let n_rows = patch_response_diff_row_count resp in
      if n_rows <= 0 then 0
      else
        let modal_w = max 0 m.viewport.cols in
        let modal_h = max 0 (m.viewport.rows - 2) in
        let inner_w = if modal_w >= 2 && modal_h >= 2 then modal_w - 2 else 0 in
        let inner_h = if modal_w >= 2 && modal_h >= 2 then modal_h - 2 else 0 in
        let body_w = inner_w in
        let body_h = max 0 (inner_h - 2) in
        if body_w <= 0 || body_h <= 0 then 0
        else
          let insp_h0 = if body_w >= 72 then body_h else max 0 (body_h - 1) in
          (* Pane Focus Header Bar, as drawn by
             [render_settings_inspector_pane] in overlay_settings.ml *)
          let insp_h1 = if insp_h0 >= 4 then insp_h0 - 1 else insp_h0 in
          (* Optional New Keeper Name banner (same function) *)
          let insp_h =
            match m.config.target with
            | Wire_config.Target_keeper_create when insp_h1 >= 5 -> insp_h1 - 1
            | Wire_config.Target_keeper_create
            | Wire_config.Target_runtime
            | Wire_config.Target_keeper _ ->
                insp_h1
          in
          let has_save_banner =
            match m.config.save_state with
            | Config_store.Save_in_flight _
            | Config_store.Save_succeeded _
            | Config_store.Save_failed _ ->
                true
            | Config_store.Save_idle -> Option.is_some m.config.last_snapshot_id
          in
          let work_h =
            if has_save_banner && insp_h >= 6 then insp_h - 1 else insp_h
          in
          if work_h < 10 then 0
          else
            let desired_dry = min (work_h / 2) (max 5 (n_rows + 3)) in
            let top_h = max 5 (work_h - desired_dry) in
            let dry_h = max 0 (work_h - top_h) in
            let warn_n = List.length resp.validation_warnings in
            let diff_h = max 0 (dry_h - 2 - warn_n) in
            if diff_h <= 0 then 0 else max 0 (n_rows - diff_h)

let dispatch_settings_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  if not (Rbac.can_admin m.auth_session) then
    match norm.key with
    | Keymap.Input.Escape ->
        Some
          ( {
              m with
              nav = { m.nav with overlay = None; return_overlay = None };
            }
          , [] )
    | Keymap.Input.Char _
    | Keymap.Input.Enter
    | Keymap.Input.Tab
    | Keymap.Input.Backspace
    | Keymap.Input.Delete
    | Keymap.Input.Insert
    | Keymap.Input.Up
    | Keymap.Input.Down
    | Keymap.Input.Left
    | Keymap.Input.Right
    | Keymap.Input.Home
    | Keymap.Input.End
    | Keymap.Input.Page_up
    | Keymap.Input.Page_down
    | Keymap.Input.Function _ -> (
        match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
        | Some act when Keymap.equal_action act Keymap.Quit_app ->
            Some (Update_actions.execute_action ~now m Keymap.Quit_app)
        | Some _ | None ->
            let reason =
              match Rbac.decide m.auth_session Rbac.Admin_only with
              | Rbac.Denied r -> r
              | Rbac.Allowed -> Rbac.Requires_admin
            in
            Some
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Rbac.deny_reason_say reason) m
              , [] ))
  else
  let norm = Keymap.replay_ime_event norm in
  let has_tree = Config_store.is_two_pane_width ~cols:m.viewport.cols in
  match norm.key with
  | Keymap.Input.Tab ->
      if has_tree then
        Some ({ m with config = Config_store.toggle_pane m.config }, [])
      else Some (m, [])
  | Keymap.Input.Left ->
      Some (Update_action_steps.step_settings_pane_lr ~now m Keymap.Left)
  | Keymap.Input.Right ->
      Some (Update_action_steps.step_settings_pane_lr ~now m Keymap.Right)
  | Keymap.Input.Char "h" when Update_key_text.is_printable_key norm ->
      Some (Update_action_steps.step_settings_pane_lr ~now m Keymap.Left)
  | Keymap.Input.Char "l" when Update_key_text.is_printable_key norm ->
      Some (Update_action_steps.step_settings_pane_lr ~now m Keymap.Right)
  | Keymap.Input.Char "J" when Update_key_text.is_printable_key norm ->
      let max_scroll = settings_dry_run_max_scroll m in
      Some
        ( {
            m with
            config =
              Config_store.move_dry_run_scroll ~max_scroll ~delta:1 m.config;
          }
        , [] )
  | Keymap.Input.Char "K" when Update_key_text.is_printable_key norm ->
      let max_scroll = settings_dry_run_max_scroll m in
      Some
        ( {
            m with
            config =
              Config_store.move_dry_run_scroll ~max_scroll ~delta:(-1) m.config;
          }
        , [] )
  | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
  | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
  | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
  | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
  | Keymap.Input.Char " " when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Toggle_expand)
  | Keymap.Input.Char "d" when Update_key_text.is_printable_key norm ->
      Some (Update_action_steps.dry_run_settings_config ~now m)
  | Keymap.Input.Char "s" when norm.mods.ctrl && not norm.mods.alt ->
      Some (save_settings_config ~now m)
  | Keymap.Input.Char "n" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Create_new)
  | Keymap.Input.Delete -> Some (stage_remove_settings_key ~now m)
  | Keymap.Input.Char "d" when norm.mods.ctrl && not norm.mods.alt ->
      Some (stage_remove_settings_key ~now m)
  | Keymap.Input.Char "m" when norm.mods.alt && not norm.mods.ctrl ->
      Some ({ m with config = Config_store.toggle_focus_mode m.config }, [])
  | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
      Some (Update_actions.execute_action ~now m Keymap.Open_external_editor)
  | Keymap.Input.Char "o" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_external)
  | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
      Some (guard_settings_dirty_leave ~now m Keymap.Open_help)
  | Keymap.Input.Char "/" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Focus_filter)
  | Keymap.Input.Char "[" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Prev))
  | Keymap.Input.Char "]" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Next))
  | Keymap.Input.Char "1" when Update_key_text.is_printable_key norm ->
      Some (Nav_open.select_settings_tab m Nav.Settings_general_ui)
  | Keymap.Input.Char "2" when Update_key_text.is_printable_key norm ->
      Some (Nav_open.select_settings_tab m Nav.Settings_keepers_companies)
  | Keymap.Input.Char "3" when Update_key_text.is_printable_key norm ->
      Some (Nav_open.select_settings_tab m Nav.Settings_sandbox_ssh)
  | Keymap.Input.Char "4" when Update_key_text.is_printable_key norm ->
      Some (Nav_open.select_settings_tab m Nav.Settings_voice_integrations)
  | Keymap.Input.Char "5" when Update_key_text.is_printable_key norm ->
      Some (Nav_open.select_settings_tab m Nav.Settings_board_memory_candle)
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
  | Keymap.Input.Insert
  | Keymap.Input.Up
  | Keymap.Input.Down
  | Keymap.Input.Home
  | Keymap.Input.End
  | Keymap.Input.Page_up
  | Keymap.Input.Page_down
  | Keymap.Input.Function _ ->
      None

let press_in_field ~now (m : Model.t) norm =
  match Masc_tui_term.Text_cursor.edit_of_key norm with
  | Some edit ->
      ({ m with config = Config_store.edit_field edit m.config }, [])
  | None ->
      Update_key_dispatch.run_only
        [
          Keymap.Quit_app;
          Keymap.Confirm_selected;
          Keymap.Pop_back_or_close;
          Keymap.Cycle_focus_pane Keymap.Next;
          Keymap.Cycle_focus_pane Keymap.Prev;
        ]
        ~scope_chain:(Pane_focus.focus_scope_chain m)
        ~now m norm

let press ~now (m : Model.t) (norm : Keymap.Input.key_event) =
  if Config_store.is_editing_field m.config then press_in_field ~now m norm
  else
    let m =
      if Keymap.Input.equal_key norm.key Keymap.Input.Escape then m
      else { m with config = Config_store.disarm_discard_confirm m.config }
    in
    match dispatch_settings_overlay_key ~now m norm with
    | Some result -> result
    | None -> (
        match
          Keymap.dispatch ~scope_chain:(Pane_focus.focus_scope_chain m) norm
        with
        | Some act -> guard_settings_dirty_leave ~now m act
        | None -> (m, []))
