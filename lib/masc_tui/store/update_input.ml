open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let start_board_upload ~now ~notice ~upload (modal : Model.inline_modal_state) (m : Model.t) =
  let upload_id, m = Model.next_modal_submission_id m in
  let board_attachments = Drafts.begin_board_upload ~upload_id modal.board_attachments in
  ( Model.with_toast ~now ~level:Model.Toast_info notice
      { m with inline_modal = Some { modal with board_attachments } }
  , [upload (Cmd.Upload_for_board { upload_id })] )

let is_printable_key (ev : Keymap.Input.key_event) =
  (not ev.mods.ctrl) && not ev.mods.alt

let strip_newlines s =
  String.map (function '\n' | '\r' -> ' ' | c -> c) s

let is_korean_char (s : string) =
  if String.length s = 0 then false
  else
    let d = String.get_utf_8_uchar s 0 in
    if not (Uchar.utf_decode_is_valid d) then false
    else
      let cp = Uchar.to_int (Uchar.utf_decode_uchar d) in
      (cp >= 0xAC00 && cp <= 0xD7A3)
      || (cp >= 0x3131 && cp <= 0x318E)
      || (cp >= 0x1100 && cp <= 0x11FF)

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

let settings_edit_allows_global_action (act : Keymap.action) =
  Keymap.equal_action act Keymap.Quit_app
  || Keymap.equal_action act Keymap.Confirm_selected
  || Keymap.equal_action act Keymap.Pop_back_or_close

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
            | Config_store.Save_in_flight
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

let keeper_config_dry_run_max_scroll (m : Model.t) =
  let name_opt, embedded =
    match Model.active_inspector m with
    | Some _ ->
        (None, true)
    | None ->
        let zoomed = Model.is_zoomed_active m in
        (Model.selected_keeper_name m, not zoomed)
  in
  match name_opt, m.config.dry_run_preview with
  | Some name, Config_store.Dry_run_ready resp
    when Config_store.equal_config_target m.config.target
           (Wire_config.Target_keeper name)
         && (String.equal resp.target ("keeper:" ^ name)
             || String.equal resp.target name)
         && (resp.diff_hunks <> []
             || not (String.equal (String.trim resp.unified_diff) "")) ->
      let _, content_h =
        Chat_transcript.keeper_content_rect_size ~embedded ~model:m
      in
      let rest_h = max 0 (content_h - 1) in
      let diff_h = if rest_h >= 10 then min 7 (rest_h / 3) else 0 in
      if diff_h < 2 then 0
      else
        let body_h = max 1 (diff_h - 1) in
        let n_rows = patch_response_diff_row_count resp in
        max 0 (n_rows - body_h)
  | ( Some _
    , ( Config_store.Dry_run_ready _
      | Config_store.Dry_run_idle
      | Config_store.Dry_run_loading
      | Config_store.Dry_run_failed _ ) )
  | ( None
    , ( Config_store.Dry_run_ready _
      | Config_store.Dry_run_idle
      | Config_store.Dry_run_loading
      | Config_store.Dry_run_failed _ ) ) ->
      0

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
  | Keymap.Input.Char "h" when is_printable_key norm ->
      Some (Update_action_steps.step_settings_pane_lr ~now m Keymap.Left)
  | Keymap.Input.Char "l" when is_printable_key norm ->
      Some (Update_action_steps.step_settings_pane_lr ~now m Keymap.Right)
  | Keymap.Input.Char "J" when is_printable_key norm ->
      let max_scroll = settings_dry_run_max_scroll m in
      Some
        ( {
            m with
            config =
              Config_store.move_dry_run_scroll ~max_scroll ~delta:1 m.config;
          }
        , [] )
  | Keymap.Input.Char "K" when is_printable_key norm ->
      let max_scroll = settings_dry_run_max_scroll m in
      Some
        ( {
            m with
            config =
              Config_store.move_dry_run_scroll ~max_scroll ~delta:(-1) m.config;
          }
        , [] )
  | Keymap.Input.Char "j" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
  | Keymap.Input.Char "k" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
  | Keymap.Input.Char "g" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
  | Keymap.Input.Char "G" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
  | Keymap.Input.Char " " when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Toggle_expand)
  | Keymap.Input.Char "d" when is_printable_key norm ->
      Some (Update_action_steps.dry_run_settings_config ~now m)
  | Keymap.Input.Char "s" when norm.mods.ctrl && not norm.mods.alt ->
      Some (save_settings_config ~now m)
  | Keymap.Input.Char "n" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Create_new)
  | Keymap.Input.Delete -> Some (stage_remove_settings_key ~now m)
  | Keymap.Input.Char "d" when norm.mods.ctrl && not norm.mods.alt ->
      Some (stage_remove_settings_key ~now m)
  | Keymap.Input.Char "m" when norm.mods.alt && not norm.mods.ctrl ->
      Some ({ m with config = Config_store.toggle_focus_mode m.config }, [])
  | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
      Some (Update_actions.execute_action ~now m Keymap.Open_external_editor)
  | Keymap.Input.Char "o" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_external)
  | Keymap.Input.Char "?" when is_printable_key norm ->
      Some (guard_settings_dirty_leave ~now m Keymap.Open_help)
  | Keymap.Input.Char "/" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Focus_filter)
  | Keymap.Input.Char "[" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Prev))
  | Keymap.Input.Char "]" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Next))
  | Keymap.Input.Char "1" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_general_ui)
  | Keymap.Input.Char "2" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_providers_models)
  | Keymap.Input.Char "3" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_routing_failover)
  | Keymap.Input.Char "4" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_keepers_companies)
  | Keymap.Input.Char "5" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_sandbox_ssh)
  | Keymap.Input.Char "6" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_voice_integrations)
  | Keymap.Input.Char "7" when is_printable_key norm ->
      Some (Update_nav.select_settings_tab m Nav.Settings_board_memory_candle)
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

let ask_modal_prompt_max_scroll (m : Model.t) (modal : Model.ask_modal) =
  match Model.ask_modal_current_question modal with
  | None -> 0
  | Some q ->
      let rect_w = Int.max 0 m.viewport.cols in
      let rect_h = Int.max 0 (m.viewport.rows - 2) in
      let max_w = Int.max 0 (rect_w - 2) in
      let max_h = Int.max 0 (rect_h - 2) in
      let desired_w = Int.max 66 (rect_w * 3 / 4) in
      let w = Int.min max_w (Int.min 96 desired_w) in
      let desired_h = Int.max 16 (rect_h - 4) in
      let h = Int.min max_h (Int.min 32 desired_h) in
      let inner_w = if w >= 2 && h >= 2 then w - 2 else 0 in
      let inner_h = if w >= 2 && h >= 2 then h - 2 else 0 in
      if inner_w <= 0 || inner_h <= 0 then 0
      else
        let pad_x = if inner_w >= 48 then 2 else 1 in
        let content_w = Int.max 1 (inner_w - (2 * pad_x)) in
        let live_status = Model.ask_live_status m modal.ask.ask_id in
        let banner_h =
          match live_status with
          | Model.Ask_live_closed | Model.Ask_live_in_flight -> 1
          | Model.Ask_live_open ->
              if modal.submitting || Option.is_some modal.error then 1 else 0
        in
        let chips_h = if modal.ask.questions <> [] then 2 else 0 in
        let rem0 = Int.max 0 (inner_h - banner_h - chips_h) in
        let footer_h = if rem0 >= 5 then 1 else 0 in
        let body_h = Int.max 0 (rem0 - footer_h) in
        let sep_h = if body_h >= 6 then 1 else 0 in
        let avail_h = Int.max 0 (body_h - sep_h) in
        let total_rows = List.length (Model.ask_modal_rows q) in
        let min_rows_h =
          Int.min (Int.max 2 total_rows) (Int.max 2 ((avail_h + 1) / 2))
        in
        let md_h =
          if avail_h <= min_rows_h then 0
          else Int.min (avail_h - min_rows_h) (Int.max 2 (avail_h / 3))
        in
        if md_h <= 0 then 0
        else
          let theme = Theme.of_preset m.theme_preset in
          let prompt_md =
            Model.ask_modal_prompt_markdown ~compact:(md_h <= 4) modal.ask q
          in
          let total_lines =
            List.length
              (Masc_tui_ui.Markdown.render_lines ~theme ~width:content_w
                 prompt_md)
          in
          Int.max 0 (total_lines - md_h)

let dispatch_ask_answer_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match m.ask_modal with
  | None -> (
      match norm.key with
      | Keymap.Input.Escape ->
          Some (Update_actions.execute_action ~now m Keymap.Pop_back_or_close)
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
      | Keymap.Input.Function _ ->
          None)
  | Some modal when modal.submitting -> (
      match norm.key with
      | Keymap.Input.Escape ->
          Some (Update_actions.execute_action ~now m Keymap.Pop_back_or_close)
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
          | Some _ | None -> Some (m, [])))
  | Some modal when modal.editing_free_text -> (
      match norm.key with
      | Keymap.Input.Escape ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_set_editing_free_text false modal);
              }
            , [] )
      | Keymap.Input.Enter when norm.mods.ctrl || norm.mods.alt ->
          let modal', _confirmed = Model.ask_modal_confirm_free_text modal in
          Some
            (Update_nav.submit_ask_modal ~now { m with ask_modal = Some modal' })
      | Keymap.Input.Enter ->
          Some (Update_actions.execute_action ~now m Keymap.Confirm_selected)
      | Keymap.Input.Backspace ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_backspace_free_text modal);
              }
            , [] )
      | Keymap.Input.Delete ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_delete_free_text modal);
              }
            , [] )
      | Keymap.Input.Left ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Left modal);
              }
            , [] )
      | Keymap.Input.Right ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Right modal);
              }
            , [] )
      | Keymap.Input.Home ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Home modal);
              }
            , [] )
      | Keymap.Input.End ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `End modal);
              }
            , [] )
      | Keymap.Input.Char "a" when norm.mods.ctrl && not norm.mods.alt ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Home modal);
              }
            , [] )
      | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `End modal);
              }
            , [] )
      | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_kill_free_text_start modal);
              }
            , [] )
      | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
          Some
            (Update_actions.execute_action ~now m
               (Keymap.Cycle_focus_pane
                  (if norm.mods.shift then Keymap.Prev else Keymap.Next)))
      | Keymap.Input.Char s when is_printable_key norm ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_insert_free_text s modal);
              }
            , [] )
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Insert
      | Keymap.Input.Function _ ->
          Some (m, [])
      | Keymap.Input.Char _ | Keymap.Input.Tab -> (
          match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
          | Some act when Keymap.equal_action act Keymap.Quit_app ->
              Some (Update_actions.execute_action ~now m Keymap.Quit_app)
          | Some _ | None -> Some (m, [])))
  | Some modal -> (
      match norm.key with
      | Keymap.Input.Enter when norm.mods.ctrl || norm.mods.alt ->
          Some (Update_nav.submit_ask_modal ~now m)
      | Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Escape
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
          let norm = Keymap.replay_ime_event norm in
          match norm.key with
          | Keymap.Input.Char "J" when is_printable_key norm ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:1
                           modal);
                  }
                , [] )
          | Keymap.Input.Char "K" when is_printable_key norm ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:(-1)
                           modal);
                  }
                , [] )
          | Keymap.Input.Down when norm.mods.shift && not norm.mods.ctrl && not norm.mods.alt ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:1
                           modal);
                  }
                , [] )
          | Keymap.Input.Up when norm.mods.shift && not norm.mods.ctrl && not norm.mods.alt ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:(-1)
                           modal);
                  }
                , [] )
          | Keymap.Input.Char "j" when is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
          | Keymap.Input.Char "k" when is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
          | Keymap.Input.Char "g" when is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
          | Keymap.Input.Char "G" when is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
          | Keymap.Input.Char " " when is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Toggle_expand)
          | Keymap.Input.Char "i" when is_printable_key norm -> (
              match Model.ask_modal_current_question modal with
              | Some q when q.allow_free_text ->
                  Some
                    ( {
                        m with
                        ask_modal = Some (Model.ask_modal_enter_free_text modal);
                      }
                    , [] )
              | Some _ | None -> Some (m, []))
          | Keymap.Input.Char "C" when is_printable_key norm ->
              Some
                (Update_nav.jump_to_keeper ~preserve_return:true
                   ~tab:Nav.Keeper_chat m modal.ask.keeper)
          | Keymap.Input.Char "[" when is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m
                   (Keymap.Sub_tab Keymap.Prev))
          | Keymap.Input.Char "]" when is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m
                   (Keymap.Sub_tab Keymap.Next))
          | Keymap.Input.Char "?" when is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Open_help)
          | Keymap.Input.Char s
            when is_printable_key norm && Int.equal (String.length s) 1 -> (
              match Model.ask_choice_index_of_char s.[0] with
              | Some idx -> (
                  match Model.ask_modal_current_question modal with
                  | Some q when idx >= 0 && idx < List.length q.choices ->
                      Some
                        ( {
                            m with
                            ask_modal =
                              Some
                                (Model.ask_modal_toggle_or_select_choice idx
                                   modal);
                          }
                        , [] )
                  | Some _ | None -> Some (m, []))
              | None -> Some (m, []))
          | Keymap.Input.Char _
          | Keymap.Input.Enter
          | Keymap.Input.Tab
          | Keymap.Input.Backspace
          | Keymap.Input.Escape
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
          | Keymap.Input.Function _ ->
              None))

let dispatch_incidents_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event norm in
  match norm.key with
  | Keymap.Input.Char "J" when is_printable_key norm ->
      let max_scroll = Update_nav.incidents_detail_max_scroll m in
      Some
        ( {
            m with
            incidents =
              Incidents.move_detail_scroll ~max_scroll ~delta:1 m.incidents;
          }
        , [] )
  | Keymap.Input.Char "K" when is_printable_key norm ->
      let max_scroll = Update_nav.incidents_detail_max_scroll m in
      Some
        ( {
            m with
            incidents =
              Incidents.move_detail_scroll ~max_scroll ~delta:(-1) m.incidents;
          }
        , [] )
  | Keymap.Input.Char "z" when is_printable_key norm -> (
      match Incidents.selected_entry m.incidents with
      | Some _ ->
          Some ({ m with incidents = Incidents.toggle_zoom m.incidents }, [])
      | None -> Some (m, []))
  | Keymap.Input.Char "j" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
  | Keymap.Input.Char "k" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
  | Keymap.Input.Char "g" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
  | Keymap.Input.Char "G" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
  | Keymap.Input.Char " " when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Toggle_expand)
  | Keymap.Input.Char "d" when is_printable_key norm ->
      Some ({ m with incidents = Incidents.dismiss_selected m.incidents }, [])
  | Keymap.Input.Char ("c" | "D")
    when is_printable_key norm && not m.incidents.zoomed ->
      if m.incidents.clear_confirm_armed then
        Some
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"장애 이력을 모두 비웠습니다"
                 ~en:"Cleared all incident history")
              { m with incidents = Incidents.clear_all m.incidents }
          , [] )
      else if Incidents.count m.incidents = 0 then Some (m, [])
      else
        Some
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"모든 장애 이력을 삭제하려면 [c] 또는 [D]를 한 번 더 누르세요"
                 ~en:"Press [c] or [D] again to clear all incidents")
              { m with incidents = Incidents.arm_clear_confirm m.incidents }
          , [] )
  | Keymap.Input.Char "?" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Keymap.Input.Char "o" when is_printable_key norm -> (
      match Incidents.selected_entry m.incidents with
      | None -> Some (m, [])
      | Some inc -> (
          match inc.source with
          | Health.Source_keeper name ->
              Some
                (Update_nav.jump_to_keeper ~preserve_return:true
                   ~tab:Nav.Keeper_chat m name)
          | Health.Source_sandbox name ->
              let infra =
                m.infra
                |> Infra_store.set_tab Nav.Infra_sandboxes
                |> Infra_store.select_sandbox_by_keeper ~fleet:m.fleet name
              in
              let m' = { m with infra } in
              let zoomed =
                not
                  (Model.detail_visible
                     {
                       m' with
                       nav =
                         {
                           m'.nav with
                           workspace = Nav.Infra;
                           inspector = None;
                           inspector_return = None;
                           overlay = None;
                           zoomed = false;
                         };
                     })
              in
              Some
                (Update_nav.jump_to_workspace ~pane_index:1 ~zoomed
                   ~return_from:m m' Nav.Infra)
          | Health.Source_runtime lane_id ->
              let runtime =
                m.runtime
                |> Runtime_store.set_tab Nav.Runtime_failover_lanes
                |> Runtime_store.select_lane_by_id lane_id
              in
              Some
                (Update_nav.jump_to_workspace ~pane_index:1 ~zoomed:false
                   ~return_from:m { m with runtime } Nav.Runtime)
          | Health.Source_client_http | Health.Source_stream ->
              if m.incidents.zoomed then Some (m, [])
              else
                Some
                  ({ m with incidents = Incidents.set_zoomed true m.incidents }, [])))
  | Keymap.Input.Char "/" when is_printable_key norm && not m.incidents.zoomed ->
      Some (Update_actions.execute_action ~now m Keymap.Focus_filter)
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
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
  | Keymap.Input.Function _ ->
      None

let dispatch_queue_context_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event norm in
  match norm.key with
  | Keymap.Input.Char "n" when is_printable_key norm ->
      (match Update_nav.queue_run_next_target m with
       | None -> None
       | Some { keeper; request_id; interrupt_token; _ } ->
           let req = Cmd.Post_keeper_run_next { keeper; request_id; interrupt_token } in
           let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
           let queue =
             { queue with
               read =
                 Observed.supersede (Cmd.read_of_post ~epoch:m.epoch ~now req)
                   (Fleet_chat_stream.queue_read_slot queue) }
           in
           let fleet = Fleet_chat_stream.set_chat_queue ~keeper queue m.fleet in
           let next =
             Model.with_toast ~now ~level:Model.Toast_info
               (Say.make ~ko:"대기 메시지 우선 실행 요청 중"
                  ~en:"Requesting priority for the queued message")
               { m with fleet }
           in
           Some (next,
             [ Cmd.Http_post { epoch = m.epoch; req } ]))
  | Keymap.Input.Char "j" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
  | Keymap.Input.Char "k" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
  | Keymap.Input.Char "g" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
  | Keymap.Input.Char "G" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
  | Keymap.Input.Char "[" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Prev))
  | Keymap.Input.Char "]" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Next))
  | Keymap.Input.Char "(" when is_printable_key norm && Option.is_some (Update_action_reads.flow_pager_keeper m) ->
      Some (Update_actions.execute_action ~now m (Keymap.Cycle_doc_tab Keymap.Prev))
  | Keymap.Input.Char ")" when is_printable_key norm && Option.is_some (Update_action_reads.flow_pager_keeper m) ->
      Some (Update_actions.execute_action ~now m (Keymap.Cycle_doc_tab Keymap.Next))
  | Keymap.Input.Char "<" when is_printable_key norm ->
      Some
        (Update_actions.execute_action ~now m
           (Keymap.Step_context_item Keymap.Prev))
  | Keymap.Input.Char ">" when is_printable_key norm ->
      Some
        (Update_actions.execute_action ~now m
           (Keymap.Step_context_item Keymap.Next))
  | Keymap.Input.Char "v" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Cycle_view_mode)
  | Keymap.Input.Char "?" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
      let dir = if norm.mods.shift then Keymap.Prev else Keymap.Next in
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab dir))
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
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
  | Keymap.Input.Function _ ->
      None

let dispatch_help_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match norm.key with
  | Keymap.Input.Char "?"
    when is_printable_key norm
         && String.equal (String.trim m.nav.help_filter_query) "" ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Keymap.Input.Char "/" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Focus_filter)
  | Keymap.Input.Backspace when (not norm.mods.ctrl) && not norm.mods.alt ->
      let q = Update_nav.drop_last_utf8 m.nav.help_filter_query in
      Some
        ( {
            m with
            nav = { m.nav with help_filter_query = q; help_scroll_offset = 0 };
          }
        , [] )
  | Keymap.Input.Char s when is_printable_key norm ->
      let q = m.nav.help_filter_query ^ s in
      Some
        ( {
            m with
            nav = { m.nav with help_filter_query = q; help_scroll_offset = 0 };
          }
        , [] )
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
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
  | Keymap.Input.Function _ ->
      None

let dispatch_token_editor_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match norm.key with
  | Keymap.Input.Escape ->
      ({ m with account = Account_store.close_token_editor m.account }, [])
  | Keymap.Input.Enter ->
      let trimmed = String.trim m.account.token_editor.draft in
      if String.equal trimmed "" then
        ( {
            m with
            account =
              Account_store.set_token_editor_error
                "Enter a non-empty Bearer token or PAT (or press Esc to cancel)"
                m.account;
          }
        , [] )
      else Update_session.apply_runtime_token_swap ~now ~token:(Some trimmed) m
  | Keymap.Input.Backspace ->
      ({ m with account = Account_store.backspace_token_text m.account }, [])
  | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
      ({ m with account = Account_store.wipe_token_draft m.account }, [])
  | Keymap.Input.Char s when is_printable_key norm ->
      ({ m with account = Account_store.append_token_text s m.account }, [])
  | Keymap.Input.Char _
  | Keymap.Input.Tab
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
          Update_actions.execute_action ~now m Keymap.Quit_app
      | Some _ | None -> (m, []))

let dispatch_account_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  if m.account.token_editor.active then
    Some (dispatch_token_editor_key ~now m norm)
  else
    let norm = Keymap.replay_ime_event norm in
    let is_clear_key =
      is_printable_key norm
      && Keymap.Input.equal_key norm.key (Keymap.Input.Char "c")
    in
    if
      m.account.clear_token_armed
      && Keymap.Input.equal_key norm.key Keymap.Input.Escape
      && (not norm.mods.ctrl) && not norm.mods.alt
    then
      Some
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:"토큰 해제 취소됨" ~en:"Token clear cancelled")
            { m with account = Account_store.disarm_clear_token m.account }
        , [] )
    else
      let was_armed = m.account.clear_token_armed in
      let m =
        if is_clear_key then m
        else { m with account = Account_store.disarm_clear_token m.account }
      in
      let credential_actions account =
        Operator_accounts.credential_actions
          ~inventory:(Observed.to_option m.runtime.setup_inventory) account
      in
      let inventory_pending () =
        let message = Say.make
          ~ko:"계정 설정을 아직 읽지 못했습니다. [r]로 새로고침하세요."
          ~en:"Account settings have not loaded. Press [r] to refresh." in
        (Model.with_toast ~now ~level:Model.Toast_warning message m, [])
      in
      (* An operator account's key goes through the admin Setup route
         ([/api/v1/setup/credential]) for one provider; RFC
         operator-quota-under-accounts §4.3. *)
      let open_operator_key_form (acct : Wire_runtime.account_usage) =
        let warn ~ko ~en =
          (Model.with_toast ~now ~level:Model.Toast_warning (Say.make ~ko ~en) m, [])
        in
        match
          Rbac_policy.decide_inline_action m.auth_session Nav.Setup_account_key_form
        with
        | Rbac.Denied reason ->
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Rbac.deny_reason_say reason) m
            , [] )
        | Rbac.Allowed -> (
            match credential_actions acct with
            | None -> inventory_pending ()
            | Some { key_provider = Some provider_id; _ } ->
                Update_action_modals.open_setup_account_key_modal m
                  ~integration_default:provider_id ~expected_scope_id:acct.scope_id ()
            | Some { key_provider = None; _ } ->
                warn ~ko:"이 계정의 API 키는 여기서 변경할 수 없습니다"
                  ~en:"This account has no provider that accepts an API key here")
      in
      (* An operator account signs in through the admin host login route
         ([/api/v1/setup/host-accounts/login]); RFC
         operator-quota-under-accounts §4.3. *)
      let start_operator_login (acct : Wire_runtime.account_usage) =
        let warn ~ko ~en =
          (Model.with_toast ~now ~level:Model.Toast_warning (Say.make ~ko ~en) m, [])
        in
        match credential_actions acct with
        | None -> inventory_pending ()
        | Some { login_integration = Some integration_id; _ } -> (
            let attempt, runtime = Runtime_store.begin_setup_login m.runtime in
            let req =
              Cmd.Post_setup_login_start
                {
                  owner = Wire_runtime.Setup_login_operator;
                  attempt;
                  integration_id;
                  expected_scope_id = Some acct.scope_id;
                  terminal_size =
                    Wire_runtime.clamp_setup_login_terminal_size
                      ~rows:m.viewport.rows ~columns:m.viewport.cols;
                }
            in
            match Rbac_policy.decide_post m.auth_session req with
            | Rbac.Denied reason ->
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Rbac.deny_reason_say reason) m
                , [] )
            | Rbac.Allowed ->
                ( Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make
                       ~ko:("운영자 로그인 시작 요청 중: " ^ integration_id)
                       ~en:("Starting operator login for " ^ integration_id))
                    { m with runtime }
                , [ Cmd.Http_post { epoch = m.epoch; req } ] ))
        | Some { login_integration = None; key_provider = Some _ } ->
            warn ~ko:"[u]로 이 계정의 API 키를 변경할 수 있습니다"
              ~en:"Use [u] to change this account’s API key"
        | Some { login_integration = None; key_provider = None } ->
            warn ~ko:"이 계정은 여기서 로그인할 수 없습니다"
              ~en:"Sign-in is unavailable for this account"
      in
      (* An operator account is removed from runtime.toml in two steps:
         [/api/v1/setup/accounts/removal] answers what the removal changes at
         a revision, and [remove] commits it only at that revision; RFC
         operator-quota-under-accounts §4.3. [d] on the account's row opens
         its detail with that answer, and [d] again in the detail removes it. *)
      let remove_operator_account (acct : Wire_runtime.account_usage) =
        let warn ~ko ~en =
          (Model.with_toast ~now ~level:Model.Toast_warning (Say.make ~ko ~en) m, [])
        in
        let send ~request_id req removal_phase =
          match Rbac_policy.decide_post m.auth_session req with
          | Rbac.Denied reason ->
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Rbac.deny_reason_say reason) m
              , [] )
          | Rbac.Allowed ->
              let account =
                Option.value ~default:m.account
                  (Account_store.open_operator_detail
                     ~rows:(Operator_accounts.visible_rows m) m.account)
              in
              ( {
                  m with
                  account =
                    {
                      account with
                      operator_removal_sequence = request_id;
                      operator_removal =
                        Some
                          { Account_store.removal_scope_id = acct.scope_id; removal_phase };
                      scroll_offset = 0;
                    };
                }
              , [ Cmd.Http_post { epoch = m.epoch; req } ] )
        in
        match m.account.operator_removal, Operator_accounts.removal_of m acct with
        | Some { removal_phase = Account_store.Removal_removing _; _ }, _ -> (m, [])
        | _, None -> (
            match Operator_accounts.removal_target acct with
            | Operator_accounts.Remove_provider integration_id ->
                let request_id = m.account.operator_removal_sequence + 1 in
                send ~request_id
                  (Cmd.Post_setup_account_removal_preview
                     { request_id; scope_id = acct.scope_id; integration_id })
                  Account_store.Removal_reading
            | Operator_accounts.Remove_by_key ->
                warn ~ko:"API 키 계정은 여기서 지우지 않습니다 ([u] 운영자 키)"
                  ~en:"An API key account is not removed here (use [u] for its key)"
            | Operator_accounts.Remove_shared_login providers ->
                let names = String.concat ", " providers in
                warn
                  ~ko:("provider 여럿이 이 로그인을 같이 써서 여기서 지우지 않습니다: " ^ names)
                  ~en:("Several providers share this sign-in, so it is not removed here: " ^ names)
            | Operator_accounts.Remove_without_provider ->
                warn ~ko:"이 계정에는 지울 provider 가 없습니다"
                  ~en:"This account has no provider to remove")
        | _, Some
            (Account_store.Removal_read
               ({ Wire_runtime.removal_state = Wire_runtime.Removal_removable _; _ } as
                preview)) ->
            let request_id = m.account.operator_removal_sequence in
            send ~request_id
              (Cmd.Post_setup_account_remove
                 {
                   request_id;
                   scope_id = acct.scope_id;
                   integration_id = preview.Wire_runtime.removal_integration_id;
                   revision = preview.Wire_runtime.removal_revision;
                 })
              (Account_store.Removal_removing preview)
        | _, Some
            ( Account_store.Removal_reading
            | Account_store.Removal_removing _
            | Account_store.Removal_read
                { Wire_runtime.removal_state = Wire_runtime.Removal_refused _; _ } ) ->
            (m, [])
      in
      let require_ma_own_provider f =
        match Rbac.decide m.auth_session Rbac.Manage_own_provider with
        | Rbac.Allowed -> f ()
        | Rbac.Denied reason ->
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Rbac.deny_reason_say reason) m
            , [] )
      in
      (* The live login's input, cancel and status need what its owner's
         route needs: a person their own provider access, the operator
         admin. *)
      let require_login_owner owner f =
        match owner with
        | Wire_runtime.Setup_login_person -> require_ma_own_provider f
        | Wire_runtime.Setup_login_operator -> (
            match Rbac.decide m.auth_session Rbac.Admin_only with
            | Rbac.Allowed -> f ()
            | Rbac.Denied reason ->
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Rbac.deny_reason_say reason) m
                , [] ))
      in
      match norm.key with
      | Keymap.Input.Char "t" when is_printable_key norm ->
          Some
            ({ m with account = Account_store.open_token_editor m.account }, [])
      | Keymap.Input.Char "c" when is_printable_key norm ->
          if was_armed then
            Some
              (Update_session.apply_runtime_token_swap ~now ~token:None
                 {
                   m with
                   account = Account_store.disarm_clear_token m.account;
                 })
          else
            Some
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:"한 번 더 [c]를 누르면 토큰을 해제합니다 (Esc 취소)"
                     ~en:"Press [c] again to clear token (Esc to cancel)")
                  { m with account = Account_store.arm_clear_token m.account }
              , [] )
      | Keymap.Input.Char "f" when is_printable_key norm ->
          Some (Update_session.revert_runtime_token_to_default ~now m)
      | Keymap.Input.Char "p" when is_printable_key norm -> (
          match Rbac.decide m.auth_session Rbac.Manage_own_keeper with
          | Rbac.Allowed ->
              let m_closed =
                {
                  m with
                  nav = { m.nav with overlay = None; return_overlay = None };
                  fleet = Fleet_roster.set_fleet_mode Nav.Fleet_personal m.fleet;
                }
              in
              Some
                (Update_actions.execute_action ~now m_closed
                   (Keymap.Switch_workspace Nav.Keepers))
          | Rbac.Denied reason ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Rbac.deny_reason_say reason) m
                , [] ))
      | Keymap.Input.Char "r" when is_printable_key norm ->
          Some (Update_actions.execute_action ~now m Keymap.Refresh)
    | Keymap.Input.Char "j" when is_printable_key norm ->
        Some
          ( { m with account = Operator_accounts.move ~delta:1 m }
          , [] )
    | Keymap.Input.Char "k" when is_printable_key norm ->
        Some
          ( {
              m with
              account = Operator_accounts.move ~delta:(-1) m;
            }
          , [] )
    | Keymap.Input.Char "g" when is_printable_key norm ->
        Some
          ( {
              m with
              account = Operator_accounts.move ~delta:(-100000) m;
            }
          , [] )
    | Keymap.Input.Char "G" when is_printable_key norm ->
        Some
          ( {
              m with
              account = Operator_accounts.move ~delta:100000 m;
            }
          , [] )
    | Keymap.Input.Char "?" when is_printable_key norm ->
        Some (Update_actions.execute_action ~now m Keymap.Open_help)
    | Keymap.Input.Char "o" when is_printable_key norm ->
        Option.map start_operator_login (Operator_accounts.selected m)
    | Keymap.Input.Char "l" when is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               Update_nav.open_inline_modal m Nav.Ma_provider_login_form))
    | Keymap.Input.Char "K" when is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               Update_nav.open_inline_modal m Nav.Ma_provider_key_add_form))
    | Keymap.Input.Char "u" when is_printable_key norm -> (
        match Operator_accounts.selected m with
        | Some acct -> Some (open_operator_key_form acct)
        | None ->
            Some
              (require_ma_own_provider (fun () ->
                   match
                     Account_store.selected_provider_account
                       ~rows:(Operator_accounts.visible_rows m) m.account
                   with
                   | Some { provider_account_id; integration_id; kind = Wire_account.Provider_key _; _ } ->
                       Update_nav.open_inline_modal m
                         (Nav.Ma_provider_key_replace_form
                            { provider_account_id; integration_id })
                   | Some { kind = Wire_account.Provider_login; _ } ->
                       ( Model.with_toast ~now ~level:Model.Toast_warning
                           (Say.make
                              ~ko:"로그인 계정은 API 키 교체를 지원하지 않습니다 ([l] 재로그인)"
                              ~en:"Login accounts cannot rotate API keys (use [l] to re-login)")
                           m
                       , [] )
                   | None ->
                       ( Model.with_toast ~now ~level:Model.Toast_warning
                           (Say.make ~ko:"선택한 계정이 없습니다"
                              ~en:"No account selected")
                           m
                       , [] ))))
    | Keymap.Input.Char "d" when is_printable_key norm -> (
        match Operator_accounts.selected m with
        | Some acct -> Some (remove_operator_account acct)
        | None ->
            Some
              (require_ma_own_provider (fun () ->
                   match
                     Account_store.selected_provider_account
                       ~rows:(Operator_accounts.visible_rows m) m.account
                   with
                   | Some { provider_account_id; integration_id; kind = Wire_account.Provider_key _; _ } ->
                       Update_nav.open_inline_modal m
                         (Nav.Ma_provider_key_remove_confirm
                            { provider_account_id; integration_id })
                   | Some { kind = Wire_account.Provider_login; _ } ->
                       ( Model.with_toast ~now ~level:Model.Toast_warning
                           (Say.make
                              ~ko:"API 키 계정만 삭제할 수 있습니다"
                              ~en:"Only API-key accounts can be removed here")
                           m
                       , [] )
                   | None ->
                       ( Model.with_toast ~now ~level:Model.Toast_warning
                           (Say.make ~ko:"선택한 계정이 없습니다"
                              ~en:"No account selected")
                           m
                       , [] ))))
    | Keymap.Input.Char "v" when is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match
                 Account_store.selected_provider_account
                   ~rows:(Operator_accounts.visible_rows m) m.account
               with
               | Some { provider_account_id; integration_id; _ } -> (
                   match
                     Account_check_form.to_choose
                       (Account_store.offer_of ~integration_id m.account)
                   with
                   | Ok (_ : Wire_account.person_model list) ->
                       Update_nav.open_inline_modal m
                         (Nav.Ma_provider_verify_form
                            { provider_account_id; integration_id })
                   | Error why ->
                       (Model.with_toast ~now ~level:Model.Toast_warning why m, []))
               | None ->
                   ( Model.with_toast ~now ~level:Model.Toast_warning
                       (Say.make ~ko:"검증할 계정을 선택하세요"
                          ~en:"Select an account to check")
                       m
                   , [] )))
    | Keymap.Input.Char "e" when is_printable_key norm ->
        Some
          (match Runtime_store.active_setup_login m.runtime with
           | Some (owner, login_id) ->
               require_login_owner owner (fun () ->
                   Update_nav.open_inline_modal m
                     (Nav.Setup_login_input_form { login_id }))
           | None ->
               require_ma_own_provider (fun () ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make ~ko:"진행 중인 CLI 로그인 세션이 없습니다"
                          ~en:"No active CLI login session")
                       m
                   , [] )))
    | Keymap.Input.Char "x" when is_printable_key norm ->
        Some
          (match Runtime_store.active_setup_login m.runtime with
           | Some (owner, login_id) ->
               require_login_owner owner (fun () ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make
                          ~ko:("CLI 로그인 취소 중: " ^ login_id)
                          ~en:("Cancelling CLI login: " ^ login_id))
                       m
                   , [
                       Cmd.Http_post
                         {
                           epoch = m.epoch;
                           req = Cmd.Post_setup_login_cancel { owner; login_id };
                         };
                     ] ))
           | None ->
               require_ma_own_provider (fun () ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make ~ko:"취소할 진행 중인 CLI 로그인이 없습니다"
                          ~en:"No active CLI login session to cancel")
                       m
                   , [] )))
    | Keymap.Input.Char "L" when is_printable_key norm ->
        Some
          (match Runtime_store.active_setup_login m.runtime with
           | Some (owner, login_id) ->
               require_login_owner owner (fun () ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make
                          ~ko:("로그인 상태 조회 중: " ^ login_id)
                          ~en:("Polling login status: " ^ login_id))
                       m
                   , [
                       Cmd.Http_get
                         {
                           epoch = m.epoch;
                           req = Cmd.Get_setup_login_status { owner; login_id };
                         };
                     ] ))
           | None ->
               require_ma_own_provider (fun () ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make ~ko:"조회할 진행 중인 CLI 로그인이 없습니다"
                          ~en:"No active CLI login session to poll")
                       m
                   , [] )))
    | Keymap.Input.Enter when not (norm.mods.ctrl || norm.mods.alt) ->
        Option.map
          (fun account -> ({ m with account }, []))
          (Account_store.open_operator_detail
             ~rows:(Operator_accounts.visible_rows m) m.account)
    | Keymap.Input.Escape when not (norm.mods.ctrl || norm.mods.alt) -> (
        (* Esc first closes a removal shown in the detail, then the detail. *)
        match
          Option.bind (Operator_accounts.detail_account m) (Operator_accounts.removal_of m)
        with
        | Some (Account_store.Removal_removing _) -> Some (m, [])
        | Some (Account_store.Removal_reading | Account_store.Removal_read _) ->
            Some ({ m with account = { m.account with operator_removal = None } }, [])
        | None ->
            Option.map
              (fun account -> ({ m with account }, []))
              (Account_store.close_operator_detail
                 ~rows:(Operator_accounts.visible_rows m) m.account))
    | Keymap.Input.Char _
    | Keymap.Input.Enter
    | Keymap.Input.Tab
    | Keymap.Input.Backspace
    | Keymap.Input.Escape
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
    | Keymap.Input.Function _ ->
        None

let dispatch_system_gate_key ~now (m : Model.t) gate
    (raw_norm : Keymap.Input.key_event) =
  match gate with
  | Nav.Auth_gate when m.account.token_editor.active ->
      Some (dispatch_token_editor_key ~now m raw_norm)
  | Nav.Auth_gate | Nav.Server_offline | Nav.Media_viewer | Nav.Micro_viewport ->
  let norm = Keymap.replay_ime_event raw_norm in
  let is_auth_gate =
    match gate with
    | Nav.Auth_gate -> true
    | Nav.Server_offline | Nav.Media_viewer | Nav.Micro_viewport -> false
  in
  let is_clear_key =
    is_auth_gate && is_printable_key norm
    && Keymap.Input.equal_key norm.key (Keymap.Input.Char "c")
  in
  if
    is_auth_gate && m.account.clear_token_armed
    && Keymap.Input.equal_key norm.key Keymap.Input.Escape
    && (not norm.mods.ctrl) && not norm.mods.alt
  then
    Some
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"토큰 해제 취소됨" ~en:"Token clear cancelled")
          { m with account = Account_store.disarm_clear_token m.account }
      , [] )
  else
  let was_armed = is_auth_gate && m.account.clear_token_armed in
  let m =
    if is_clear_key || not is_auth_gate then m
    else { m with account = Account_store.disarm_clear_token m.account }
  in
  match gate, norm.key with
  | Nav.Auth_gate, Keymap.Input.Char "t" when is_printable_key norm ->
      Some ({ m with account = Account_store.open_token_editor m.account }, [])
  | Nav.Auth_gate, Keymap.Input.Char "c" when is_printable_key norm ->
      if was_armed then
        Some
          (Update_session.apply_runtime_token_swap ~now ~token:None
             { m with account = Account_store.disarm_clear_token m.account })
      else
        Some
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"한 번 더 [c]를 누르면 토큰을 해제합니다 (Esc 취소)"
                 ~en:"Press [c] again to clear token (Esc to cancel)")
              { m with account = Account_store.arm_clear_token m.account }
          , [] )
  | Nav.Auth_gate, Keymap.Input.Char "f" when is_printable_key norm ->
      Some (Update_session.revert_runtime_token_to_default ~now m)
  | Nav.Server_offline, Keymap.Input.Char "s" when is_printable_key norm -> (
      match m.server_identity.mismatch_state with
      | Model.Mismatch_halted ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make
                   ~ko:"워크스페이스 불일치 상태에서는 로컬 서버 자동 시작이 차단됩니다"
                   ~en:"Cannot autostart local server during workspace mismatch")
                m
            , [] )
      | Model.Mismatch_none | Model.Mismatch_recovering ->
          let server_identity =
            { m.server_identity with autostart_attempted = true }
          in
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"로컬 MASC 서버 시작 요청 중..."
                   ~en:"Starting local MASC server...")
                { m with server_identity }
            , [ Cmd.Start_local_server ] ))
  | (Nav.Server_offline | Nav.Auth_gate), Keymap.Input.Char "r"
    when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Refresh)
  | Nav.Media_viewer, _ when Option.is_some m.image_inspector -> (
      match m.image_inspector with
      | None -> None
      | Some st ->
          let fetch_current (m' : Model.t) (st' : Model.image_inspector_state) =
            match Model.current_inspected_image st' with
            | Some img ->
                ( { m' with image_inspector = Some st' }
                , [
                    Cmd.Fetch_inspector_image
                      { epoch = m'.epoch; url = img.media_path; format_png = true };
                  ] )
            | None -> ({ m' with image_inspector = Some st' }, [])
          in
          let update_st st' = Some ({ m with image_inspector = Some st' }, []) in
          match norm.key with
          | Keymap.Input.Char ("+" | "=") when is_printable_key norm ->
              update_st (Model.inspector_zoom_by ~factor:1.5 st)
          | Keymap.Input.Char ("-" | "_") when is_printable_key norm ->
              update_st (Model.inspector_zoom_by ~factor:(1.0 /. 1.5) st)
          | Keymap.Input.Char "0" when is_printable_key norm ->
              update_st (Model.inspector_reset_view st)
          | Keymap.Input.Left when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Model.inspector_pan_by ~dx:(-0.2) ~dy:0.0 st)
          | Keymap.Input.Right when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Model.inspector_pan_by ~dx:0.2 ~dy:0.0 st)
          | Keymap.Input.Up when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Model.inspector_pan_by ~dx:0.0 ~dy:(-0.2) st)
          | Keymap.Input.Down when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Model.inspector_pan_by ~dx:0.0 ~dy:0.2 st)
          | Keymap.Input.Char "h" when is_printable_key norm ->
              update_st (Model.inspector_pan_by ~dx:(-0.2) ~dy:0.0 st)
          | Keymap.Input.Char "l" when is_printable_key norm ->
              update_st (Model.inspector_pan_by ~dx:0.2 ~dy:0.0 st)
          | Keymap.Input.Char "k" when is_printable_key norm ->
              update_st (Model.inspector_pan_by ~dx:0.0 ~dy:(-0.2) st)
          | Keymap.Input.Char "j" when is_printable_key norm ->
              update_st (Model.inspector_pan_by ~dx:0.0 ~dy:0.2 st)
          | Keymap.Input.Char ("[" | "<") when is_printable_key norm ->
              let st' =
                Model.inspector_select_delta
                  ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now) ~delta:(-1) st
              in
              if st'.index = st.index then Some (m, [])
              else Some (fetch_current m st')
          | Keymap.Input.Char ("]" | ">") when is_printable_key norm ->
              let st' =
                Model.inspector_select_delta
                  ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now) ~delta:1 st
              in
              if st'.index = st.index then Some (m, [])
              else Some (fetch_current m st')
          | Keymap.Input.Char "r" when is_printable_key norm ->
              let st' =
                (* The image is dropped while it is re-read, as before: the
                   inspector shows a spinner only for [Loading]. *)
                { st with
                  fetched =
                    Observed.reserve (Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
                      Observed.unreported }
              in
              Some (fetch_current m st')
          | Keymap.Input.Char "y" when is_printable_key norm -> (
              match Model.current_inspected_image st with
              | Some img ->
                  let payload =
                    Option.value img.attachment_id ~default:img.media_path
                  in
                  Some
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:("복사됨: " ^ payload)
                           ~en:("Copied: " ^ payload))
                        m
                    , [ Cmd.Copy_clipboard payload ] )
              | None -> Some (m, []))
          | Keymap.Input.Char "e" when is_printable_key norm -> (
              match Model.current_inspected_image st with
              | Some img ->
                  let raw_name =
                    Option.value img.filename
                      ~default:
                        (Option.value img.attachment_id ~default:"masc-image")
                  in
                  let filename_stem = Filename.remove_extension raw_name in
                  let ext =
                    Wire_attachment.extension_of_mime
                      (Option.value img.mime_type ~default:"image/png")
                  in
                  Some
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"이미지 파일 저장 중…"
                           ~en:"Saving image file…")
                        m
                    , [
                        Cmd.Export_attachment
                          {
                            epoch = m.epoch;
                            url = img.media_path;
                            filename_stem;
                            ext;
                            open_after = false;
                          };
                      ] )
              | None -> Some (m, []))
          | Keymap.Input.Char "o" when is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Open_external)
          | Keymap.Input.Char "q" when is_printable_key norm ->
              Some
                ( {
                    m with
                    nav = { m.nav with overlay = None; return_overlay = None };
                    image_inspector = None;
                  }
                , [] )
          | Keymap.Input.Char "?" when is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Open_help)
          | Keymap.Input.Char _
          | Keymap.Input.Enter
          | Keymap.Input.Tab
          | Keymap.Input.Backspace
          | Keymap.Input.Escape
          | Keymap.Input.Delete
          | Keymap.Input.Insert
          | Keymap.Input.Home
          | Keymap.Input.End
          | Keymap.Input.Up
          | Keymap.Input.Down
          | Keymap.Input.Left
          | Keymap.Input.Right
          | Keymap.Input.Page_up
          | Keymap.Input.Page_down
          | Keymap.Input.Function _ ->
              None)
  | Nav.Media_viewer, Keymap.Input.Up
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Up)
  | Nav.Media_viewer, Keymap.Input.Down
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Down)
  | Nav.Media_viewer, Keymap.Input.Page_up
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Page_up)
  | Nav.Media_viewer, Keymap.Input.Page_down
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Page_down)
  | Nav.Media_viewer, Keymap.Input.Home
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Home)
  | Nav.Media_viewer, Keymap.Input.End
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.End)
  | Nav.Media_viewer, Keymap.Input.Char "k" when is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.Up)
  | Nav.Media_viewer, Keymap.Input.Char "j" when is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.Down)
  | Nav.Media_viewer, Keymap.Input.Char "g" when is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.Home)
  | Nav.Media_viewer, Keymap.Input.Char "G" when is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.End)
  | Nav.Media_viewer, Keymap.Input.Char "?" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Nav.Media_viewer, Keymap.Input.Char "r" when is_printable_key norm -> (
      match Model.focused_artifact m with
      | Some art ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"아티팩트 본문을 다시 불러오는 중…"
                   ~en:"Refetching artifact body…")
                m
            , [
                Cmd.Http_get
                  {
                    epoch = m.epoch;
                    req =
                      Cmd.Get_artifact_detail
                        { id = art.id; revision = Some art.revision };
                  };
              ] )
      | None ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make ~ko:"선택된 아티팩트가 없습니다"
                   ~en:"No artifact selected")
                m
            , [] ))
  | Nav.Media_viewer, Keymap.Input.Char "y" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Copy_selected)
  | Nav.Media_viewer, Keymap.Input.Char "H" when is_printable_key norm -> (
      match Model.focused_artifact m with
      | Some art ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"SHA-256 복사됨" ~en:"Copied SHA-256")
                m
            , [ Cmd.Copy_clipboard art.body.sha256 ] )
      | None ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make ~ko:"선택된 아티팩트가 없습니다"
                   ~en:"No artifact selected")
                m
            , [] ))
  | Nav.Media_viewer, Keymap.Input.Char "e" when is_printable_key norm -> (
      match Model.focused_artifact m with
      | Some art ->
          let ext =
            Wire_artifacts.artifact_extension
              (Wire_artifacts.artifact_format_of_entry art)
          in
          let filename_stem =
            if String.trim art.title <> "" then art.title else art.id
          in
          let content_opt =
            Option.map
              (fun (d : Wire_artifacts.published_artifact_detail) -> d.content)
              (Knowledge_documents_store.artifact_detail_for_entry art m.knowledge)
          in
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make
                   ~ko:(Printf.sprintf "%s 파일 내보내는 중…" ext)
                   ~en:(Printf.sprintf "Exporting %s…" ext))
                m
            , [
                Cmd.Export_artifact
                  {
                    epoch = m.epoch;
                    id = art.id;
                    revision = Some art.revision;
                    filename_stem;
                    ext;
                    content_opt;
                    open_after = false;
                  };
              ] )
      | None ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make ~ko:"선택된 아티팩트가 없습니다"
                   ~en:"No artifact selected")
                m
            , [] ))
  | Nav.Media_viewer, Keymap.Input.Char "o" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_external)
  | Nav.Media_viewer, Keymap.Input.Char "v" when is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Cycle_view_mode)
  | ( ( Nav.Server_offline
      | Nav.Auth_gate
      | Nav.Media_viewer
      | Nav.Micro_viewport )
    , ( Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Escape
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
      | Keymap.Input.Function _ ) ) ->
      None

let key_char_opt = function
  | Keymap.Input.Char s -> Some s
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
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
  | Keymap.Input.Function _ ->
      None

(* Fallback contextual hotkeys for keys not bound in Keymap Unfocused_nav/Global
   or screen_context_intercept. Keys handled by Keymap.dispatch or
   screen_context_intercept never reach this function. *)
let dispatch_contextual_hotkey ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event norm in
  let is_ctrl_e =
    norm.mods.ctrl && (not norm.mods.alt)
    && Option.equal String.equal (key_char_opt norm.key) (Some "e")
  in
  let printable_char =
    if is_printable_key norm then key_char_opt norm.key else None
  in
  if Model.sidebar_has_focus m then (m, [])
  else if is_ctrl_e then
    Update_actions.execute_action ~now m Keymap.Open_external_editor
  else
    match printable_char with
    | Some "." when Option.is_some (Memory_diagram.active_memory_scope_rect m) ->
        Update_nav.open_memory_diagram ~now
          ~kind:Knowledge_state.Diagram_pele_card m
    | Some _ | None -> (
        match Model.active_inspector m with
        | Some (Nav.Skill_inspector ref_s) -> (
            match printable_char with
            | Some "R" -> (
                match Rbac.decide m.auth_session Rbac.Admin_only with
                | Rbac.Denied reason ->
                    (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                | Rbac.Allowed ->
                ( Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make ~ko:"스킬 카탈로그 새로고침 중…"
                       ~en:"Refreshing skill catalog…")
                    m
                , [
                    Cmd.Http_post
                      { epoch = m.epoch; req = Cmd.Post_skills_refresh };
                  ] ))
            | Some "p" -> (
                match Rbac.decide m.auth_session Rbac.Admin_only with
                | Rbac.Denied reason ->
                    (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                | Rbac.Allowed ->
                match
                  Update_reply_skill_read.preview_source ~reference:ref_s m
                with
                | Some loaded ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"스킬 미리보기 검증 중…"
                           ~en:"Validating skill preview…")
                        m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_skill_editor_preview
                                {
                                  reference = ref_s;
                                  reference_json = loaded.reference_json;
                                  source_text = loaded.source_text;
                                };
                          };
                      ] )
                | None -> (m, []))
            | Some _ | None -> (m, []))
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
            (m, [])
        | None -> (
            match m.nav.workspace with
            | Nav.Runtime -> (
                match printable_char with
                | Some "R"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_failover_lanes -> (
                    match Runtime_store.selected_lane m.runtime with
                    | Some lane when Wire_runtime.is_named_routing_lane lane.id
                      ->
                        Update_nav.open_inline_modal m
                          (Nav.Lane_rename_form { lane = lane.id })
                    | Some _ ->
                        ( Model.with_toast ~now ~level:Model.Toast_warning
                            (Say.make ~ko:"일반 레인 이름만 변경할 수 있습니다"
                               ~en:"Only named lanes can be renamed")
                            m
                        , [] )
                    | None -> (m, []))
                | Some "D"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_failover_lanes -> (
                    match Observed.to_option m.runtime.exact_lane_runs with
                    | Some (first :: _) ->
                        Update_nav.open_inspector m
                          (Nav.Exact_run_inspector first.run_id)
                    | Some [] | None -> (m, []))
                | Some "O"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_addons_browser -> (
                    if m.nav.pane_index = 1 then
                      match Rbac.decide m.auth_session Rbac.Workspace_read with
                      | Rbac.Denied reason ->
                          ( Model.with_toast ~now ~level:Model.Toast_warning
                              (Rbac.deny_reason_say reason) m
                          , [] )
                      | Rbac.Allowed -> (
                          match
                            ( Runtime_store.selected_browser_client m.runtime
                            , Runtime_store.selected_browser_tab m.runtime )
                          with
                          | Some cl, Some tb ->
                              ( Model.with_toast ~now ~level:Model.Toast_info
                                  (Say.make
                                     ~ko:
                                       (Printf.sprintf
                                          "브라우저 장면 로드 중 (#%d)…" tb.id)
                                     ~en:
                                       (Printf.sprintf
                                          "Fetching browser scene (#%d)…" tb.id))
                                  m
                              , [
                                  Cmd.Http_post
                                    {
                                      epoch = m.epoch;
                                      req =
                                        Cmd.Post_browser_scene
                                          {
                                            client_id = cl.client_id;
                                            tab_id = tb.id;
                                            view = `Content;
                                          };
                                    };
                                ] )
                          | Some _, None | None, (Some _ | None) -> (m, []))
                    else if not m.runtime.addon_catalog_mode then
                      match Rbac.decide m.auth_session Rbac.Workspace_write with
                      | Rbac.Denied reason ->
                          ( Model.with_toast ~now ~level:Model.Toast_warning
                              (Rbac.deny_reason_say reason) m
                          , [] )
                      | Rbac.Allowed -> (
                          match
                            Runtime_store.selected_addon_instance m.runtime
                          with
                          | Some inst ->
                              ( Model.with_toast ~now ~level:Model.Toast_info
                                  (Say.make
                                     ~ko:
                                       ("애드온 관측 트리거 중: "
                                        ^ inst.instance_id)
                                     ~en:
                                       ("Triggering addon observe: "
                                        ^ inst.instance_id))
                                  m
                              , [
                                  Cmd.Http_post
                                    {
                                      epoch = m.epoch;
                                      req =
                                        Cmd.Post_lane_addon_observe
                                          { instance_id = inst.instance_id };
                                    };
                                ] )
                          | None -> (m, []))
                    else (m, []))
                | Some "D"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_addons_browser
                       && (not m.runtime.addon_catalog_mode)
                       && m.nav.pane_index = 0 -> (
                    match Rbac.decide m.auth_session Rbac.Workspace_read with
                    | Rbac.Denied reason ->
                        (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                    | Rbac.Allowed ->
                    let instance_id =
                      Option.map
                        (fun (inst : Wire_runtime.addon_instance) ->
                          inst.instance_id)
                        (Runtime_store.selected_addon_instance m.runtime)
                    in
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"애드온 슬라이스 조회 중…"
                           ~en:"Fetching addon slice…")
                        m
                    , [
                        Cmd.Http_get
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Get_lane_addon_slice
                                { run_id = None; instance_id; lane_id = None };
                          };
                      ] ))
                | Some "W"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_addons_browser
                       && m.nav.pane_index = 1 -> (
                    match Rbac.decide m.auth_session Rbac.Workspace_read with
                    | Rbac.Denied reason ->
                        (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                    | Rbac.Allowed ->
                    match
                      ( Runtime_store.selected_browser_client m.runtime
                      , Runtime_store.selected_browser_tab m.runtime )
                    with
                    | Some cl, Some tb ->
                        ( Model.with_toast ~now ~level:Model.Toast_info
                            (Say.make
                               ~ko:
                                 (Printf.sprintf
                                    "브라우저 스크린샷 캡처 중 (#%d)…" tb.id)
                               ~en:
                                 (Printf.sprintf
                                    "Capturing browser screenshot (#%d)…" tb.id))
                            m
                        , [
                            Cmd.Http_post
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Post_browser_screenshot
                                    { client_id = cl.client_id; tab_id = tb.id };
                              };
                          ] )
                    | Some _, None | None, (Some _ | None) -> (m, []))
                | Some "R"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_tools_usage
                       && Runtime_store.equal_tools_subview
                            m.runtime.tools_subview
                            Runtime_store.Tools_keeper_skills -> (
                    match Rbac.decide m.auth_session Rbac.Admin_only with
                    | Rbac.Denied reason ->
                        (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                    | Rbac.Allowed ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"스킬 카탈로그 새로고침 중…"
                           ~en:"Refreshing skill catalog…")
                        m
                    , [
                        Cmd.Http_post
                          { epoch = m.epoch; req = Cmd.Post_skills_refresh };
                      ] ))
                | Some _ -> (m, [])
                | None -> (
                    match key_char_opt norm.key with
                    | Some "m"
                      when norm.mods.alt && (not norm.mods.ctrl)
                           && Nav.equal_runtime_tab m.runtime.active_tab
                                Nav.Runtime_tools_usage
                           && Runtime_store.equal_tools_subview
                                m.runtime.tools_subview
                                Runtime_store.Tools_prompts_presets
                           && (match m.runtime.pp_section with
                              | Runtime_store.Sec_prompts
                              | Runtime_store.Sec_params ->
                                  true
                              | Runtime_store.Sec_presets
                              | Runtime_store.Sec_async_requests ->
                                  false) ->
                        ( {
                            m with
                            runtime =
                              Runtime_store.toggle_pp_customized_only m.runtime;
                          }
                        , [] )
                    | Some _ | None -> (m, [])))
            | Nav.Keepers -> (
                match printable_char with
                | Some "*" -> Update_action_steps.open_wardrobe_gift_windows m
                | Some "A"
                  when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                       && Option.is_some (Model.selected_keeper_name m)
                       && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                            Nav.Keeper_memory ->
                    Update_actions.execute_action ~now m
                      Keymap.Open_memory_recovery
                | Some "E"
                  when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                       && Option.is_some (Model.selected_keeper_name m)
                       && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                            Nav.Keeper_memory ->
                    Update_actions.execute_action ~now m
                      Keymap.Open_personal_memory
                | Some "%" -> Update_action_steps.toggle_shop_receipts m
                | Some _ | None -> (m, []))
            | Nav.Knowledge -> (
                match printable_char with
                | Some "A"
                  when Nav.equal_knowledge_tab m.knowledge.active_tab
                         Nav.Knowledge_memory ->
                    Update_actions.execute_action ~now m
                      Keymap.Open_memory_recovery
                | Some _ | None -> (m, []))
            | Nav.Work -> (
                match printable_char with
                | Some "C"
                  when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
                       && Work_store.equal_inbox_subview m.work.inbox_subview
                            Work_store.Inbox_queue -> (
                    match
                      Attention.current_filtered_item ~query:m.work.filter_query
                        m.attention
                    with
                    | Some (entry : Attention.entry) -> (
                        match entry.payload with
                        | Attention.Payload_ask ask ->
                            Update_nav.jump_to_keeper ~preserve_return:true
                              ~tab:Nav.Keeper_chat m ask.keeper
                        | Attention.Payload_tool_approval ta ->
                            Update_nav.jump_to_keeper ~preserve_return:true
                              ~tab:Nav.Keeper_chat m ta.keeper
                        | Attention.Payload_gate g ->
                            if not (String.equal (String.trim g.keeper) "") then
                              Update_nav.jump_to_keeper ~preserve_return:true
                                ~tab:Nav.Keeper_chat m g.keeper
                            else (m, [])
                        | Attention.Payload_goal_confirmation _ -> (m, []))
                    | None -> (m, []))
                | Some _ | None -> (m, []))
            | Nav.Infra | Nav.Pulse -> (m, [])))

let dispatch_ma_personal_keepers_key ~now (m : Model.t)
    (raw_norm : Keymap.Input.key_event) =
  if
    Option.is_some m.nav.overlay
    || Option.is_some (Model.active_inspector m)
    || Model.sidebar_has_focus m
    || m.nav.filter_focused
    || Drafts.is_focused m.drafts
    || not (Nav.equal_workspace m.nav.workspace Nav.Keepers)
    || not (Model.is_personal_keepers_mode m)
    || not (Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper)
  then None
  else
    let norm = Keymap.replay_ime_event raw_norm in
    let is_delete_key =
      is_printable_key norm
      && Keymap.Input.equal_key norm.key (Keymap.Input.Char "d")
    in
    if
      Option.is_some m.personal_keepers.delete_armed_conv_id
      && Keymap.Input.equal_key norm.key Keymap.Input.Escape
      && (not norm.mods.ctrl) && not norm.mods.alt
    then
      Some
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:"대화 삭제 취소됨" ~en:"Conversation delete cancelled")
            {
              m with
              personal_keepers =
                Personal_keepers_store.disarm_delete m.personal_keepers;
            }
        , [] )
    else
      let armed_conv_id = m.personal_keepers.delete_armed_conv_id in
      let m =
        if is_delete_key then m
        else
          {
            m with
            personal_keepers =
              Personal_keepers_store.disarm_delete m.personal_keepers;
          }
      in
      let pk_max_scroll (m : Model.t) =
        let pane_w, pane_h =
          match Model.pane_rects m with
          | _ :: r :: _ -> (r.Rect.w, r.Rect.h)
          | [ r ] -> (r.Rect.w, r.Rect.h)
          | [] -> (m.viewport.cols, m.viewport.rows)
        in
        Personal_keepers_store.max_transcript_scroll ~pane_w ~pane_h
          m.personal_keepers
      in
      let move_or_scroll delta =
        if m.nav.pane_index = 1 then
          let max_scroll = pk_max_scroll m in
          Some
            ( {
                m with
                personal_keepers =
                  Personal_keepers_store.scroll_transcript ~max_scroll ~delta
                    m.personal_keepers;
              }
            , [] )
        else
          let prev_id =
            Personal_keepers_store.selected_keeper_id m.personal_keepers
          in
          let pk =
            Personal_keepers_store.move_keeper_selection ~delta
              m.personal_keepers
          in
          let next = { m with personal_keepers = pk } in
          let next_id = Personal_keepers_store.selected_keeper_id pk in
          let cmds =
            if Option.equal String.equal prev_id next_id then []
            else View_fetches.fetches_for_current_view next
          in
          Some (next, cmds)
      in
      let cycle_conv delta =
        match Personal_keepers_store.selected_keeper_id m.personal_keepers with
        | None -> Some (m, [])
        | Some keeper_id ->
            let pk, fetch_target =
              Personal_keepers_store.select_conversation_by_delta ~delta
                m.personal_keepers
            in
            let next = { m with personal_keepers = pk } in
            let cmds =
              if
                Option.is_some pk.own_keeper_forbidden
                || Option.is_some pk.conversation_forbidden
              then []
              else
                match fetch_target with
                | Personal_keepers_store.Fetch_none -> []
                | Personal_keepers_store.Fetch_current ->
                    [
                      Cmd.Http_get
                        {
                          epoch = next.epoch;
                          req =
                            Cmd.Get_auth_keeper_conversation
                              { keeper_id; conversation_id = None };
                        };
                    ]
                | Personal_keepers_store.Fetch_conversation cid ->
                    [
                      Cmd.Http_get
                        {
                          epoch = next.epoch;
                          req =
                            Cmd.Get_auth_keeper_conversation
                              { keeper_id; conversation_id = Some cid };
                        };
                    ]
            in
            Some (next, cmds)
      in
      let single_pane = Model.focusable_pane_count m = 1 in
      let conversation_keys_active = m.nav.pane_index >= 1 || single_pane in
      match norm.key with
      | Keymap.Input.Char "j" when is_printable_key norm -> move_or_scroll 1
      | Keymap.Input.Char "k" when is_printable_key norm -> move_or_scroll (-1)
      | Keymap.Input.Down when (not norm.mods.ctrl) && not norm.mods.alt ->
          move_or_scroll 1
      | Keymap.Input.Up when (not norm.mods.ctrl) && not norm.mods.alt ->
          move_or_scroll (-1)
      | Keymap.Input.Page_down when (not norm.mods.ctrl) && not norm.mods.alt ->
          let max_scroll = pk_max_scroll m in
          Some
            ( {
                m with
                personal_keepers =
                  Personal_keepers_store.scroll_transcript ~max_scroll ~delta:8
                    m.personal_keepers;
              }
            , [] )
      | Keymap.Input.Page_up when (not norm.mods.ctrl) && not norm.mods.alt ->
          let max_scroll = pk_max_scroll m in
          Some
            ( {
                m with
                personal_keepers =
                  Personal_keepers_store.scroll_transcript ~max_scroll
                    ~delta:(-8) m.personal_keepers;
              }
            , [] )
      | Keymap.Input.Char "n" when is_printable_key norm ->
          Some (Update_nav.open_inline_modal m Nav.Ma_keeper_create_form)
      | Keymap.Input.Char "a" when is_printable_key norm -> (
          match Personal_keepers_store.selected_keeper_id m.personal_keepers with
          | Some keeper_id ->
              Some
                (Update_nav.open_inline_modal m
                   (Nav.Ma_keeper_assign_form { keeper_id }))
          | None ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:"개인 키퍼를 먼저 생성하거나 선택하세요 ([n])"
                       ~en:"Create or select a personal keeper first ([n])")
                    m
                , [] ))
      | Keymap.Input.Char "N" when is_printable_key norm -> (
          match Personal_keepers_store.selected_keeper m.personal_keepers with
          | Some { keeper_id; runtime_id = Some _ } ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make
                       ~ko:("새 대화 시작 중: " ^ keeper_id)
                       ~en:("Starting new conversation: " ^ keeper_id))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_auth_keeper_conversation_start { keeper_id };
                      };
                  ] )
          | Some { keeper_id; runtime_id = None } ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "%s에 연결된 모델이 없습니다 ([a] 연결)"
                            keeper_id)
                       ~en:
                         (Printf.sprintf
                            "%s has no model (press [a] to connect one)"
                            keeper_id))
                    m
                , [] )
          | None ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make ~ko:"선택된 개인 키퍼가 없습니다"
                       ~en:"No personal keeper selected")
                    m
                , [] ))
      | Keymap.Input.Char ("s" | "i") when is_printable_key norm -> (
          match Personal_keepers_store.selected_keeper m.personal_keepers with
          | Some { keeper_id; runtime_id = Some _ } -> (
              match m.personal_keepers.turn_in_flight with
              | Some (tk, _) ->
                  let msg =
                    if String.equal tk keeper_id then
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "%s에 대한 턴이 이미 전송 중입니다 — 완료 후 다시 시도하세요"
                             keeper_id)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             keeper_id)
                    else
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "다른 키퍼(%s)의 턴이 전송 중입니다 — 완료 후 다시 시도하세요"
                             tk)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             tk)
                  in
                  Some (Model.with_toast ~now ~level:Model.Toast_warning msg m, [])
              | None -> (
                  let pk = m.personal_keepers in
                  match Personal_keepers_store.turn_target_for_selected pk with
                  | Refresh_current ->
                    let personal_keepers =
                      Personal_keepers_store.set_requested_conversation None pk
                    in
                    Some
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:"현재 대화를 불러오고 있어요. 확인한 뒤 [s]로 메시지를 작성하세요."
                             ~en:"Refreshing the current conversation. Review it, then press [s] to compose.")
                          { m with personal_keepers }
                      , [ Cmd.Http_get
                            { epoch = m.epoch; req = Cmd.Get_auth_keeper_conversation
                                { keeper_id; conversation_id = None } } ] )
                  | Compose_with expected_conversation_id ->
                    Some
                      (Update_nav.open_inline_modal m
                         (Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id }))))
          | Some { keeper_id; runtime_id = None } ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "%s에 연결된 모델이 없습니다 ([a] 연결)"
                            keeper_id)
                       ~en:
                         (Printf.sprintf
                            "%s has no model (press [a] to connect one)"
                            keeper_id))
                    m
                , [] )
          | None ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make ~ko:"선택된 개인 키퍼가 없습니다"
                       ~en:"No personal keeper selected")
                    m
                , [] ))
      | Keymap.Input.Char "d" when is_printable_key norm -> (
          match m.personal_keepers.delete_in_flight with
          | Some deleting_cid ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "대화 삭제가 이미 진행 중입니다 (%s) — 완료 후 다시 시도하세요"
                            deleting_cid)
                       ~en:
                         (Printf.sprintf
                            "Conversation delete already in flight (%s) — wait for it to finish"
                            deleting_cid))
                    {
                      m with
                      personal_keepers =
                        Personal_keepers_store.disarm_delete m.personal_keepers;
                    }
                , [] )
          | None -> (
              match
                ( Personal_keepers_store.selected_keeper_id m.personal_keepers
                , Personal_keepers_store.delete_target_conversation_id
                    m.personal_keepers )
              with
              | Some keeper_id, Some cid ->
                  if Option.equal String.equal armed_conv_id (Some cid) then
                    let personal_keepers =
                      Personal_keepers_store.start_delete_in_flight
                        ~conversation_id:cid m.personal_keepers
                    in
                    Some
                      ( Model.with_toast ~now ~level:Model.Toast_info
                          (Say.make
                             ~ko:("대화 삭제 중: " ^ cid)
                             ~en:("Deleting conversation: " ^ cid))
                          { m with personal_keepers }
                      , [
                          Cmd.Http_delete
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Delete_auth_keeper_conversation
                                  { keeper_id; conversation_id = cid };
                            };
                        ] )
                  else
                    let personal_keepers =
                      Personal_keepers_store.arm_delete ~conversation_id:cid
                        m.personal_keepers
                    in
                    Some
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:
                               (Printf.sprintf
                                  "한 번 더 [d]를 누르면 대화 %s를 삭제합니다 (Esc 취소)"
                                  cid)
                             ~en:
                               (Printf.sprintf
                                  "Press [d] again to delete conversation %s (Esc to cancel)"
                                  cid))
                          { m with personal_keepers }
                      , [] )
              | (Some _ | None), None | None, Some _ ->
                  Some
                    ( Model.with_toast ~now ~level:Model.Toast_warning
                        (Say.make ~ko:"삭제할 대화가 없습니다"
                           ~en:"No conversation to delete")
                        m
                    , [] )))
      | Keymap.Input.Char "[" when is_printable_key norm && conversation_keys_active
        ->
          cycle_conv (-1)
      | Keymap.Input.Char "]" when is_printable_key norm && conversation_keys_active
        ->
          cycle_conv 1
      | Keymap.Input.Char "F" when is_printable_key norm && single_pane ->
          Some (Update_nav.cycle_sub_tab m Keymap.Next)
      | Keymap.Input.Char "r" when is_printable_key norm ->
          let next =
            {
              m with
              personal_keepers =
                Personal_keepers_store.clear_forbidden m.personal_keepers;
              account = { m.account with own_provider_forbidden = None };
            }
            |> Model.mark_all_domains_stale
          in
          Some (next, View_fetches.fetches_for_current_view ~force:true next)
      | Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Escape
      | Keymap.Input.Delete
      | Keymap.Input.Insert
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Left
      | Keymap.Input.Right
      | Keymap.Input.Home
      | Keymap.Input.End
      | Keymap.Input.Function _ ->
          None

let dispatch_keeper_config_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  if not (Rbac.can_admin m.auth_session) then None
  else if Config_store.is_editing_field m.config then
    match norm.key with
    | Keymap.Input.Backspace ->
        Some
          ({ m with config = Config_store.backspace_edit_buffer m.config }, [])
    | Keymap.Input.Delete ->
        Some ({ m with config = Config_store.delete_edit_forward m.config }, [])
    | Keymap.Input.Left when (not norm.mods.ctrl) && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.move_edit_cursor `Left m.config }, [])
    | Keymap.Input.Right when (not norm.mods.ctrl) && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.move_edit_cursor `Right m.config }, [])
    | Keymap.Input.Home when (not norm.mods.ctrl) && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.move_edit_cursor `Home m.config }, [])
    | Keymap.Input.End when (not norm.mods.ctrl) && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.move_edit_cursor `End m.config }, [])
    | Keymap.Input.Char "a" when norm.mods.ctrl && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.move_edit_cursor `Home m.config }, [])
    | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.move_edit_cursor `End m.config }, [])
    | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
        Some
          ({ m with config = Config_store.kill_edit_line_start m.config }, [])
    | Keymap.Input.Char "w" when norm.mods.ctrl && not norm.mods.alt ->
        Some ({ m with config = Config_store.kill_edit_word m.config }, [])
    | Keymap.Input.Char s when is_printable_key norm ->
        Some
          ({ m with config = Config_store.append_edit_char s m.config }, [])
    | Keymap.Input.Enter -> (
        match Config_store.commit_edit_field m.config with
        | Ok config ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"변경값이 스테이징됨 (Ctrl+S: 저장 · d: 미리보기)"
                     ~en:"Staged field change (Ctrl+S: save · d: dry-run)")
                  { m with config }
              , [] )
        | Error reason ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.literal reason) m
              , [] ))
    | Keymap.Input.Escape ->
        Some ({ m with config = Config_store.cancel_edit_field m.config }, [])
    | Keymap.Input.Tab
    | Keymap.Input.Left
    | Keymap.Input.Right
    | Keymap.Input.Up
    | Keymap.Input.Down
    | Keymap.Input.Home
    | Keymap.Input.End
    | Keymap.Input.Page_up
    | Keymap.Input.Page_down ->
        Some (m, [])
    | Keymap.Input.Char _
    | Keymap.Input.Insert
    | Keymap.Input.Function _ -> (
        match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
        | Some act when Keymap.equal_action act Keymap.Quit_app ->
            Some (Update_actions.execute_action ~now m Keymap.Quit_app)
        | Some _ | None -> Some (m, []))
  else
    let norm = Keymap.replay_ime_event norm in
    let step_lr delta =
      match Config_store.step_keeper_field ~lang:m.lang ~delta m.config with
      | Ok (config, true) -> Some ({ m with config }, [])
      | Ok (_, false) ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"[Enter] 키로 텍스트 값을 편집하세요"
                   ~en:"Press [Enter] to edit text value")
                m
            , [] )
      | Error reason ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info (Say.literal reason)
                m
            , [] )
    in
    match norm.key with
    | Keymap.Input.Up -> Some (Update_nav_move.apply_move m Keymap.Up)
    | Keymap.Input.Down -> Some (Update_nav_move.apply_move m Keymap.Down)
    | Keymap.Input.Page_up -> Some (Update_nav_move.apply_move m Keymap.Page_up)
    | Keymap.Input.Page_down -> Some (Update_nav_move.apply_move m Keymap.Page_down)
    | Keymap.Input.Home -> Some (Update_nav_move.apply_move m Keymap.Home)
    | Keymap.Input.End -> Some (Update_nav_move.apply_move m Keymap.End)
    | Keymap.Input.Char "k" when is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.Up)
    | Keymap.Input.Char "j" when is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.Down)
    | Keymap.Input.Char "J" when is_printable_key norm ->
        let max_scroll = keeper_config_dry_run_max_scroll m in
        if max_scroll > 0 then
          Some
            ( {
                m with
                config =
                  Config_store.move_dry_run_scroll ~max_scroll ~delta:1 m.config;
              }
            , [] )
        else None
    | Keymap.Input.Char "K" when is_printable_key norm ->
        let max_scroll = keeper_config_dry_run_max_scroll m in
        if max_scroll > 0 then
          Some
            ( {
                m with
                config =
                  Config_store.move_dry_run_scroll ~max_scroll ~delta:(-1)
                    m.config;
              }
            , [] )
        else None
    | Keymap.Input.Char "g" when is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.Home)
    | Keymap.Input.Char "G" when is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.End)
    | Keymap.Input.Left -> step_lr (-1)
    | Keymap.Input.Right -> step_lr 1
    | Keymap.Input.Char "h" when is_printable_key norm -> step_lr (-1)
    | Keymap.Input.Char "l" when is_printable_key norm -> step_lr 1
    | Keymap.Input.Enter -> (
        match Config_store.begin_edit_keeper_selected ~lang:m.lang m.config with
        | Ok config -> Some ({ m with config }, [])
        | Error reason ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.literal reason) m
              , [] ))
    | Keymap.Input.Char " " when is_printable_key norm -> (
        match Config_store.keeper_selected_field ~lang:m.lang m.config with
        | Some f when f.writable && f.kind = Wire_config.Field_bool ->
            step_lr 1
        | Some _ | None ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"[d] Dry-run 미리보기 · [Enter] 편집 · [←→] 값 변경"
                     ~en:"[d] Dry-run diff · [Enter] Edit · [←→] Cycle value")
                  m
              , [] ))
    | Keymap.Input.Char "m" when norm.mods.alt && not norm.mods.ctrl ->
        Some ({ m with config = Config_store.toggle_focus_mode m.config }, [])
    | Keymap.Input.Char "s" when norm.mods.ctrl && not norm.mods.alt ->
        Some (save_settings_config ~now m)
    | Keymap.Input.Delete -> (
        match
          Config_store.stage_remove_keeper_selected ~lang:m.lang m.config
        with
        | Ok config ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"키 삭제 스테이징 토글됨 (d: 미리보기 · Ctrl+S: 저장)"
                     ~en:"Toggled key removal (d: dry-run · Ctrl+S: save)")
                  { m with config }
              , [] )
        | Error reason ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.literal reason) m
              , [] ))
    | Keymap.Input.Char "d" when norm.mods.ctrl && not norm.mods.alt -> (
        match
          Config_store.stage_remove_keeper_selected ~lang:m.lang m.config
        with
        | Ok config ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"키 삭제 스테이징 토글됨 (d: 미리보기 · Ctrl+S: 저장)"
                     ~en:"Toggled key removal (d: dry-run · Ctrl+S: save)")
                  { m with config }
              , [] )
        | Error reason ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.literal reason) m
              , [] ))
    | Keymap.Input.Char _
    | Keymap.Input.Tab
    | Keymap.Input.Backspace
    | Keymap.Input.Escape
    | Keymap.Input.Insert
    | Keymap.Input.Function _ ->
        None

(* While a retraction's reason is typed, every key belongs to it: letters are
   text, not hotkeys. Only quitting passes through. *)
let dispatch_personal_memory_reason_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let edit f = ({ m with personal_memory = f m.personal_memory }, []) in
  let only_quit () =
    match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
    | Some act when Keymap.equal_action act Keymap.Quit_app ->
        Update_actions.execute_action ~now m Keymap.Quit_app
    | Some _ | None -> (m, [])
  in
  match norm.key with
  | Keymap.Input.Escape -> edit Personal_memory_store.cancel_confirmation
  | Keymap.Input.Enter when (not norm.mods.ctrl) && not norm.mods.alt ->
      Update_action_steps.send_personal_memory_retraction ~now m
  | Keymap.Input.Backspace -> edit Personal_memory_store.backspace_reason
  | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
      edit Personal_memory_store.clear_reason
  | Keymap.Input.Char text when is_printable_key norm ->
      edit (Personal_memory_store.append_reason text)
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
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
  | Keymap.Input.Function _ ->
      only_quit ()

(* [Keymap.dispatch] does not see the screen. A bare [R] is bound to the
   wardrobe request, which does nothing without a wardrobe. Left alone, it
   would end the key there and the [R] of the Runtime skills and lanes, in
   [dispatch_contextual_hotkey], would never run. *)
let dispatch_keymap_on_screen (m : Model.t) norm =
  match Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m) norm with
  | Some act
    when Keymap.equal_action act Keymap.Draft_wardrobe_request
         && Option.is_none (Update_action_reads.active_wardrobe_target m) ->
      None
  | (Some _ | None) as dispatched -> dispatched

let edit_modal_field (m : Model.t) (modal : Model.inline_modal_state) (value, cursor) =
  match List.nth_opt modal.fields modal.active_field with
  | Some field when Account_check_form.is_field field.key -> (m, [])
  | Some _ | None ->
      let runtime =
        if Nav.equal_inline_action_kind modal.kind Nav.Skill_create_form then
          { m.runtime with skill_editor_preview = Observed.absent }
        else m.runtime
      in
      let inline_modal = Some (Model.modal_update_active_field (fun _ -> value) modal) in
      { m with runtime; inline_modal; nav = { m.nav with modal_edit_cursor = cursor } }, []

let rec apply_key_event ~now (m : Model.t) (ev : Keymap.Input.key_event) =
  let norm = Keymap.normalize_key_event ev in
  let is_quit_key =
    match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
    | Some act -> Keymap.equal_action act Keymap.Quit_app
    | None -> false
  in
  let quit_arm_active =
    match m.quit_armed_at with
    | Some armed_at ->
        let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
        elapsed >= 0.0 && elapsed <= Model.quit_arm_window_s
    | None -> false
  in
  let is_keeper_stop_key =
    Model.is_keeper_lifecycle_surface m
    && (not (Model.is_memory_diff_pin_surface m))
    &&
    match
      Keymap.dispatch
        ~scope_chain:(Keymap.Screen_context :: Model.focus_scope_chain m)
        norm
    with
    | Some act -> Keymap.equal_action act Keymap.Keeper_stop_armed
    | None -> false
  in
  let keeper_stop_arm_active =
    Model.is_keeper_lifecycle_surface m
    &&
    match m.keeper_stop_armed with
    | Some (_, armed_at) ->
        let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
        elapsed >= 0.0 && elapsed < Model.keeper_stop_arm_window_s
    | None -> false
  in
  let replayed_norm = Keymap.replay_ime_event norm in
  let on_clear_token_surface =
    (not m.account.token_editor.active)
    && (Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account)
       || Option.equal Nav.equal_overlay m.nav.overlay
            (Some (Nav.System_gate Nav.Auth_gate)))
  in
  let is_clear_token_confirm_key =
    on_clear_token_surface && is_printable_key replayed_norm
    && Keymap.Input.equal_key replayed_norm.key (Keymap.Input.Char "c")
  in
  let clear_token_arm_active =
    on_clear_token_surface && m.account.clear_token_armed
  in
  let on_pk_delete_surface =
    Option.is_none m.nav.overlay
    && Option.is_none (Model.active_inspector m)
    && (not (Model.sidebar_has_focus m))
    && (not (Drafts.is_focused m.drafts))
    && (not m.nav.filter_focused)
    && Nav.equal_workspace m.nav.workspace Nav.Keepers
    && Model.is_personal_keepers_mode m
    && Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper
  in
  let is_pk_delete_confirm_key =
    on_pk_delete_surface && is_printable_key replayed_norm
    && Keymap.Input.equal_key replayed_norm.key (Keymap.Input.Char "d")
  in
  let pk_delete_arm_active =
    on_pk_delete_surface
    && Option.is_some m.personal_keepers.delete_armed_conv_id
  in
  let m =
    if Option.is_some m.quit_armed_at && not is_quit_key then
      Model.disarm_quit m
    else m
  in
  let m =
    if Option.is_some m.keeper_stop_armed && not is_keeper_stop_key then
      Model.disarm_keeper_stop m
    else m
  in
  let m =
    if m.account.clear_token_armed && not is_clear_token_confirm_key then
      { m with account = Account_store.disarm_clear_token m.account }
    else m
  in
  let m =
    if
      Option.is_some m.personal_keepers.delete_armed_conv_id
      && not is_pk_delete_confirm_key
    then
      {
        m with
        personal_keepers =
          Personal_keepers_store.disarm_delete m.personal_keepers;
      }
    else m
  in
  let is_plain_escape =
    (not norm.mods.ctrl)
    && (not norm.mods.alt)
    &&
    match norm.key with
    | Keymap.Input.Escape -> true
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
    | Keymap.Input.Function _ ->
        false
  in
  (* Plain Esc consumes only an active arm (quit, keeper stop, token clear,
     or personal conversation delete) without popping an active dive/overlay.
     Every other non-confirm key disarms above AND continues normal dispatch
     so the user's first keypress is never lost. *)
  if
    (quit_arm_active && (not is_quit_key) && is_plain_escape)
    || (keeper_stop_arm_active && (not is_keeper_stop_key) && is_plain_escape)
  then (m, [])
  else if
    clear_token_arm_active && (not is_clear_token_confirm_key)
    && is_plain_escape
  then
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make ~ko:"토큰 해제 취소됨" ~en:"Token clear cancelled")
        m
    , [] )
  else if
    pk_delete_arm_active && (not is_pk_delete_confirm_key) && is_plain_escape
  then
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make ~ko:"대화 삭제 취소됨" ~en:"Conversation delete cancelled")
        m
    , [] )
  else
  (* Top-precedence Micro_viewport gate per tui-chat-design/SKILL.md: never
     mutate hidden drafts or underlying overlays. On <40x12 only Quit_app is
     accepted; on Micro (<80x24) only Quit_app, Force_refresh, and
     Teleport_blocked ('J') advertised by the Micro Cockpit are accepted. *)
  if Model.is_too_small_viewport m.viewport then
    match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
    | Some act when Keymap.equal_action act Keymap.Quit_app ->
        Update_actions.execute_action ~now m Keymap.Quit_app
    | Some _ | None -> (m, [])
  else if
    Model.equal_breakpoint m.breakpoint Model.Micro
    && Option.is_none m.nav.overlay
  then
    (* Micro Cockpit (<80x24) hides Composer, Filter, and workspace body,
       while still rendering Overlays on top. Block hidden-surface edits and
       only allow explicit global/overlay-open actions. *)
    let micro_allowed =
      [
        Keymap.Quit_app;
        Keymap.Refresh;
        Keymap.Teleport_blocked;
        Keymap.Open_settings;
        Keymap.Open_account;
        Keymap.Open_palette;
        Keymap.Open_help;
        Keymap.Open_incidents;
        Keymap.Open_queue_context;
      ]
    in
    match
      Keymap.dispatch ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ] norm
    with
    | Some act when List.exists (Keymap.equal_action act) micro_allowed ->
        Update_actions.execute_action ~now m act
    | Some _ | None -> (m, [])
  else if Option.is_some (Model.active_machine_view m) then
    if is_plain_escape then
      ({ m with runtime = Runtime_store.close_machine_view ~restore_selection:true m.runtime }, [])
    else
      let allowed =
        [ Keymap.Quit_app; Keymap.Sub_tab Prev; Keymap.Sub_tab Next ]
        @ List.map (fun workspace -> Keymap.Switch_workspace workspace) Nav.all_workspaces
      in
      (match Keymap.dispatch ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ] norm with
      | Some action when List.exists (Keymap.equal_action action) allowed ->
          Update_actions.execute_action ~now m action
      | Some _ | None -> (m, []))
  else
    match m.nav.overlay with
    | Some (Nav.System_gate Nav.Micro_viewport) -> (
        match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
        | Some act when Keymap.equal_action act Keymap.Quit_app ->
            Update_actions.execute_action ~now m Keymap.Quit_app
        | Some _ | None -> (m, []))
    | Some
        (Nav.System_gate (Nav.Auth_gate | Nav.Server_offline as gate)) -> (
        (* Auth_gate & Server_offline strictly block all Global chords except
           Quit_app and gate-local retry/autostart actions. *)
        match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
        | Some act when Keymap.equal_action act Keymap.Quit_app ->
            Update_actions.execute_action ~now m Keymap.Quit_app
        | Some _ | None -> (
            match dispatch_system_gate_key ~now m gate norm with
            | Some res -> res
            | None -> (m, [])))
    | Some
        ( Nav.System_gate Nav.Media_viewer
        | Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help )
    | None -> (
        (* 1. Active filter box text capture *)
        if m.nav.filter_focused then
          let norm_q s = String.lowercase_ascii (String.trim s) in
          let with_wiki_search ?prev_q (next_m, cmds) =
            if
              Nav.equal_workspace next_m.Model.nav.workspace Nav.Knowledge
              && Nav.equal_knowledge_tab next_m.knowledge.active_tab
                   Nav.Knowledge_wiki
            then
              let q = String.trim next_m.knowledge.filter_query in
              let nq = String.lowercase_ascii q in
              let unchanged =
                match prev_q with
                | Some pq -> String.equal (norm_q pq) nq
                | None -> false
              in
              if String.equal q "" || unchanged then (next_m, cmds)
              else
                let already_matched =
                  Option.is_some
                    (Knowledge_documents_store.wiki_search_matching_query
                       next_m.knowledge)
                in
                if already_matched then (next_m, cmds)
                else
                  ( next_m
                  , cmds
                    @ [
                        Cmd.Http_get
                          {
                            epoch = next_m.epoch;
                            req =
                              Cmd.Get_wiki_search
                                { query = q; limit = 30 };
                          };
                      ] )
            else (next_m, cmds)
          in
          match norm.key with
          | Keymap.Input.Escape ->
              let cleared, cmds = Update_nav.set_active_filter_query "" m in
              ( { cleared with nav = { cleared.nav with filter_focused = false } }
              , cmds )
          | Keymap.Input.Enter ->
              with_wiki_search
                ({ m with nav = { m.nav with filter_focused = false } }, [])
          | Keymap.Input.Tab ->
              ({ m with nav = { m.nav with filter_focused = false } }, [])
          | Keymap.Input.Up when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Up
          | Keymap.Input.Down when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Down
          | Keymap.Input.Page_up when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Page_up
          | Keymap.Input.Page_down when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Page_down
          | Keymap.Input.Backspace ->
              let prev_q = Update_nav.current_filter_query m in
              let q = Update_nav.drop_last_utf8 prev_q in
              with_wiki_search ~prev_q (Update_nav.set_active_filter_query q m)
          | Keymap.Input.Char s when is_printable_key norm ->
              let prev_q = Update_nav.current_filter_query m in
              let q = prev_q ^ s in
              with_wiki_search ~prev_q (Update_nav.set_active_filter_query q m)
          | Keymap.Input.Char _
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
              | Some act -> guard_settings_dirty_leave ~now m act
              | None -> (m, []))
        else
          (* 2. Active text-owning and action-owning overlays *)
          match m.nav.overlay with
          | Some Nav.Palette -> (
              match norm.key with
              | Keymap.Input.Backspace ->
                  let query = Update_nav.drop_last_utf8 m.palette.query in
                  ( {
                      m with
                      palette = { m.palette with query; selected = 0 };
                      nav = { m.nav with palette_scroll_offset = 0 };
                    }
                  , [] )
              | Keymap.Input.Char s when is_printable_key norm ->
                  let query = m.palette.query ^ s in
                  ( {
                      m with
                      palette = { m.palette with query; selected = 0 };
                      nav = { m.nav with palette_scroll_offset = 0 };
                    }
                  , [] )
              | Keymap.Input.Char _
              | Keymap.Input.Enter
              | Keymap.Input.Tab
              | Keymap.Input.Escape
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
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some (Nav.Inline_action _) -> (
              match m.inline_modal with
              | None -> (
                  match norm.key with
                  | Keymap.Input.Escape ->
                      Update_actions.execute_action ~now m
                        Keymap.Pop_back_or_close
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
                  | Keymap.Input.Function _ ->
                      let cleaned =
                        { m with nav = { m.nav with overlay = None } }
                      in
                      apply_key_event ~now cleaned ev)
              | Some modal -> (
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
                  let cycle_modal_picker ~delta =
                    let cycle_in options cur =
                      match options with
                      | [] -> None
                      | _ ->
                          let len = List.length options in
                          let idx =
                            let rec find i = function
                              | [] -> -1
                              | x :: rest ->
                                  if String.equal x cur then i
                                  else find (i + 1) rest
                            in
                            find 0 options
                          in
                          let next_idx =
                            if idx < 0 then 0
                            else
                              let v = (idx + delta) mod len in
                              if v < 0 then v + len else v
                          in
                          List.nth_opt options next_idx
                    in
                    let set_from_choices choices value =
                      Option.map
                        (fun next ->
                          let inline_modal =
                            Some (Model.modal_update_active_field (fun _ -> next) modal)
                          in
                          ({ m with inline_modal }, []))
                        (cycle_in choices (String.trim value))
                    in
                    let target_ids connector_id =
                      Model.connector_form_names_scope modal
                      |> Option.fold ~none:[] ~some:(fun scope ->
                             Runtime_store.connector_target_names ~connector_id ~scope m.runtime
                             |> List.map (fun (name : Wire_runtime.connector_name_mapping) -> name.id))
                    in
                    let is_picker_id choices value =
                      let id = String.trim value in
                      String.equal id "" || List.mem id choices
                    in
                    let active_fld = List.nth_opt modal.fields modal.active_field in
                    match modal.kind, active_fld with
                    | Nav.Connector_form, Some { key = "connector"; value; _ } ->
                        let ids =
                          List.map
                            (fun (c : Wire_runtime.connector_row) ->
                              c.connector_id)
                            (Runtime_store.bindable_connectors m.runtime)
                        in
                        Option.map
                          (fun connector ->
                            let next = Model.modal_update_active_field (fun _ -> connector) modal in
                            let previous_ids = target_ids (String.trim value) in
                            let suggested =
                              match target_ids connector with
                              | first :: _ -> first
                              | [] -> ""
                            in
                            let fields =
                              List.map
                                (fun (field : Model.modal_form_field) ->
                                  if String.equal field.key "channel"
                                     && is_picker_id previous_ids field.value then
                                    { field with value = suggested }
                                  else field)
                                next.fields
                            in
                            ({ m with inline_modal = Some { next with fields } }, []))
                          (cycle_in ids (String.trim value))
                    | Nav.Connector_form, Some { key = "kind"; value; _ } ->
                        let current =
                          match Model.connector_form_names_scope modal with
                          | Some Wire_runtime.Channel_names -> "channel"
                          | Some Wire_runtime.Server_names -> "server"
                          | Some Wire_runtime.Person_names | None -> value
                        in
                        let choices =
                          if Model.connector_form_allows_server modal then [ "channel"; "server" ]
                          else [ "channel" ]
                        in
                        set_from_choices choices current
                    | Nav.Connector_form, Some { key = "channel"; value; _ } ->
                        let choices = target_ids (Model.modal_field_value ~key:"connector" modal) in
                        if is_picker_id choices value then set_from_choices choices value
                        else None
                    | Nav.Runtime_lane_create, Some { key = "lane_kind"; value; _ } -> (
                        match
                          cycle_in [ "failover"; "exact_output" ]
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_kind ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_kind)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Task_transition_form _, Some { key = "task_action"; value; _ } -> (
                        match
                          cycle_in
                            [ "claim"; "start"; "release"; "submit_for_verification" ]
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_act ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_act)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Goal_upsert_form id_opt, Some { key = "goal_measure_kind"; value; _ } -> (
                        let choices =
                          match id_opt with
                          | Some _ -> [ ""; "done_when"; "count"; "quantity" ]
                          | None -> [ "done_when"; "count"; "quantity" ]
                        in
                        match
                          cycle_in choices
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_mk ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_mk)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Keeper_lifecycle_form _, Some { key = "lifecycle_action"; value; _ } -> (
                        match
                          cycle_in
                            [ "boot"; "pause"; "resume"; "shutdown"; "reset" ]
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_op ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_op)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | ( Nav.Addon_invoke_action { action_names; _ }
                      , Some { key = "addon_action_name"; value; _ } ) -> (
                        match cycle_in action_names (String.trim value) with
                        | Some next_act ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_act)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Discord_reply_form _, Some { key; value; _ } -> (
                        match Discord_reply_store.field_of_key key with
                        | Some Discord_reply_store.Delivery -> (
                            match
                              Discord_reply_store.cycle_delivery ~delta
                                (String.trim value)
                            with
                            | Some next_delivery ->
                                let next_modal =
                                  Model.modal_update_active_field
                                    (fun _ -> next_delivery)
                                    modal
                                in
                                Some
                                  ({ m with inline_modal = Some next_modal }, [])
                            | None ->
                                (* A value typed by hand is not turned into
                                   another one. It is reported and kept. *)
                                let error =
                                  Say.resolve m.lang
                                    Update_nav.discord_reply_unknown_delivery
                                in
                                Some
                                  ( { m with
                                      inline_modal =
                                        Some { modal with error = Some error }
                                    }
                                  , [] ))
                        | Some Discord_reply_store.Content | None -> None)
                    | Nav.Discord_reply_form _, None -> None
                    | Nav.Ma_provider_verify_form { integration_id; _ }, Some { key; value; _ } -> (
                        match
                          Account_check_form.to_choose
                            (Account_store.offer_of ~integration_id m.account)
                        with
                        | Error (_ : Say.t) -> None
                        | Ok models ->
                            cycle_in
                              (Account_check_form.choices ~models ~key modal)
                              (String.trim value)
                            |> Option.map (fun next ->
                                   let inline_modal =
                                     Some (Account_check_form.choose ~models ~key next modal)
                                   in
                                   ({ m with inline_modal }, [])))
                    | Nav.Ma_provider_verify_form _, None -> None
                    | ( Nav.Ma_keeper_assign_form _
                      , Some { key = "ma_runtime_id"; value; _ } ) -> (
                        let runtimes =
                          Account_store.all_runtimes m.account
                          |> List.map (fun (r : Wire_account.provider_runtime) ->
                                 r.runtime_id)
                        in
                        match cycle_in runtimes (String.trim value) with
                        | Some next_rt ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_rt)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | ( ( Nav.Connector_form
                        | Nav.Runtime_lane_create
                        | Nav.Task_transition_form _
                        | Nav.Goal_upsert_form _
                        | Nav.Keeper_lifecycle_form _
                        | Nav.Addon_invoke_action _
                        | Nav.Ma_keeper_assign_form _ )
                      , (Some _ | None) )
                    | ( ( Nav.Btw_query
                        | Nav.Gate_reject _
                        | Nav.Verification_reject _
                        | Nav.Harness_overrule _
                        | Nav.Task_cancel _
                        | Nav.Goal_drop _
                        | Nav.Schedule_form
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
                        | Nav.Ma_keeper_create_form
                        | Nav.Ma_keeper_turn_form _
                        | Nav.Board_comment _
                        | Nav.Github_token_form _
                        | Nav.Code_finder_form
                        | Nav.Code_search_form
                        | Nav.Keeper_control_confirm _
                        | Nav.Keeper_clear_form _
                        | Nav.Keeper_operator_note_form _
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
                        | Nav.Runtime_lane_edit _
                        | Nav.Runtime_lane_delete _
                        | Nav.Task_create_form
                        | Nav.Task_link_goal _
                        | Nav.Board_delete_post _
                        | Nav.Keeper_purge_confirm _
                        | Nav.Addon_attach_form
                        | Nav.Addon_detach_confirm _
                        | Nav.Setup_login_input_form _ )
                      , (Some _ | None) ) ->
                        None
                  in
                  let sync_picker_cursor (m_out, cmds) =
                    let cursor =
                      match m_out.Model.inline_modal with
                      | Some mdl ->
                          String.length (Model.modal_active_field_value mdl)
                      | None -> 0
                    in
                    ( { m_out with nav = { m_out.nav with modal_edit_cursor = cursor } }
                    , cmds )
                  in
                  let cur_val = Model.modal_active_field_value modal in
                  let cur_pos =
                    Int.max 0 (Int.min (String.length cur_val) m.nav.modal_edit_cursor)
                  in
                  let apply_modal_edit = edit_modal_field m modal in
                  let insert_newline () =
                    match List.nth_opt modal.fields modal.active_field with
                    | Some field
                      when editable && Model.modal_field_multiline field ->
                        apply_modal_edit
                          (Update_nav.insert_at_cursor ~text:cur_val
                             ~cursor:cur_pos ~insert:"\n")
                    | Some _ | None -> (m, [])
                  in
                  match norm.key with
                  | Keymap.Input.Enter
                    when norm.mods.shift && is_printable_key norm ->
                      insert_newline ()
                  | Keymap.Input.Char "j" when norm.mods.ctrl && not norm.mods.alt ->
                      insert_newline ()
                  | Keymap.Input.Left when editable && (not norm.mods.ctrl) && not norm.mods.alt -> (
                      match cycle_modal_picker ~delta:(-1) with
                      | Some res -> sync_picker_cursor res
                      | None ->
                          let next_cur =
                            Update_nav.move_cursor_utf8 `Left ~text:cur_val
                              ~cursor:cur_pos
                          in
                          ( { m with nav = { m.nav with modal_edit_cursor = next_cur } }
                          , [] ))
                  | Keymap.Input.Right when editable && (not norm.mods.ctrl) && not norm.mods.alt -> (
                      match cycle_modal_picker ~delta:1 with
                      | Some res -> sync_picker_cursor res
                      | None ->
                          let next_cur =
                            Update_nav.move_cursor_utf8 `Right ~text:cur_val
                              ~cursor:cur_pos
                          in
                          ( { m with nav = { m.nav with modal_edit_cursor = next_cur } }
                          , [] ))
                  | Keymap.Input.Home when editable && (not norm.mods.ctrl) && not norm.mods.alt ->
                      ({ m with nav = { m.nav with modal_edit_cursor = 0 } }, [])
                  | Keymap.Input.End when editable && (not norm.mods.ctrl) && not norm.mods.alt ->
                      ( {
                          m with
                          nav =
                            {
                              m.nav with
                              modal_edit_cursor = String.length cur_val;
                            };
                        }
                      , [] )
                  | Keymap.Input.Char "a" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      ({ m with nav = { m.nav with modal_edit_cursor = 0 } }, [])
                  | Keymap.Input.Char "e" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      ( {
                          m with
                          nav =
                            {
                              m.nav with
                              modal_edit_cursor = String.length cur_val;
                            };
                        }
                      , [] )
                  | Keymap.Input.Char "p"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && (not norm.mods.shift)
                         && Nav.equal_inline_action_kind modal.kind
                              Nav.Skill_create_form -> (
                      match Rbac.decide m.auth_session Rbac.Admin_only with
                      | Rbac.Denied reason ->
                          ( Model.with_toast ~now ~level:Model.Toast_warning
                              (Rbac.deny_reason_say reason) m
                          , [] )
                      | Rbac.Allowed -> (
                          let set_modal_error err =
                            ( {
                                m with
                                runtime =
                                  {
                                    m.runtime with
                                    skill_editor_preview = Observed.absent;
                                  };
                                inline_modal =
                                  Some { modal with skill_preview_id = None; error = Some err };
                              }
                            , [] )
                          in
                          let source_id =
                            String.trim
                              (Model.modal_field_value ~key:"source_id" modal)
                          in
                          let package_id =
                            String.trim
                              (Model.modal_field_value ~key:"package_id" modal)
                          in
                          let kind_raw =
                            String.lowercase_ascii
                              (String.trim
                                 (Model.modal_field_value ~key:"kind" modal))
                          in
                          let source_text =
                            Model.modal_field_raw_value ~key:"source_text" modal
                          in
                          let kind_res =
                            match kind_raw with
                            | "instruction" -> Ok `Instruction
                            | "composition" ->
                                Error
                                  "Only 'instruction' skills are supported (composition skills are retired)"
                            | _ -> Error "Kind must be 'instruction'"
                          in
                          if String.equal source_id "" then
                            set_modal_error "source_id is required"
                          else if String.equal package_id "" then
                            set_modal_error "package_id is required"
                          else if String.equal (String.trim source_text) "" then
                            set_modal_error "source_text is required"
                          else
                            match kind_res with
                            | Error msg -> set_modal_error msg
                            | Ok kind ->
                                let preview_id, m = Model.next_modal_submission_id m in
                                let cleared =
                                  {
                                    m with
                                    runtime =
                                      {
                                        m.runtime with
                                        skill_editor_preview = Observed.absent;
                                      };
                                    inline_modal =
                                      Some { modal with skill_preview_id = Some preview_id; error = None };
                                  }
                                in
                                ( Model.with_toast ~now ~level:Model.Toast_info
                                    (Say.make ~ko:"스킬 미리보기 검증 중…"
                                       ~en:"Validating skill preview…")
                                    cleared
                                , [
                                    Cmd.Http_post
                                      {
                                        epoch = m.epoch;
                                        req =
                                          Cmd.Post_skill_editor_preview_new
                                            {
                                              preview_id;
                                              source_id;
                                              package_id;
                                              kind;
                                              source_text;
                                            };
                                      };
                                  ] )))
                  | Keymap.Input.Char "v"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && Nav.equal_inline_action_kind modal.kind
                              Nav.Board_new_post ->
                      start_board_upload ~now
                        ~notice:(Say.make ~ko:"클립보드 이미지 첨부 중…" ~en:"Attaching clipboard image…")
                        ~upload:(fun target -> Cmd.Paste_clipboard_image { epoch = m.epoch; target })
                        modal m
                  | Keymap.Input.Char "v"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && Option.is_some
                              (Discord_reply_store.target_of_form modal.kind) ->
                      Update_nav.attach_to_discord_reply ~now m modal
                        ~name:"clipboard.png"
                        ~upload:(fun target ->
                          Cmd.Paste_clipboard_image { epoch = m.epoch; target })
                  | Keymap.Input.Char "d"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && Option.is_some
                              (Discord_reply_store.target_of_form modal.kind) ->
                      Update_nav.remove_from_discord_reply ~now m modal
                  | Keymap.Input.Char "u" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      apply_modal_edit
                        (Update_nav.kill_to_start ~text:cur_val ~cursor:cur_pos)
                  | Keymap.Input.Char "w" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      apply_modal_edit
                        (Update_nav.kill_word_back ~text:cur_val ~cursor:cur_pos)
                  | Keymap.Input.Delete when editable ->
                      apply_modal_edit
                        (Update_nav.delete_at_cursor ~text:cur_val ~cursor:cur_pos)
                  | Keymap.Input.Tab when editable ->
                      let delta = if norm.mods.shift then -1 else 1 in
                      let next_modal = Model.modal_cycle_field ~delta modal in
                      let modal_edit_cursor =
                        String.length (Model.modal_active_field_value next_modal)
                      in
                      ( {
                          m with
                          inline_modal = Some next_modal;
                          nav = { m.nav with modal_edit_cursor };
                        }
                      , [] )
                  | Keymap.Input.Backspace when editable ->
                      apply_modal_edit
                        (Update_nav.backspace_at_cursor ~text:cur_val
                           ~cursor:cur_pos)
                  | Keymap.Input.Char s when editable && is_printable_key norm ->
                      apply_modal_edit
                        (Update_nav.insert_at_cursor ~text:cur_val ~cursor:cur_pos
                           ~insert:s)
                  | Keymap.Input.Char "y"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && is_printable_key norm ->
                      Update_actions.execute_action ~now m Keymap.Copy_selected
                  | Keymap.Input.Char "j"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.Down
                  | Keymap.Input.Char "k"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.Up
                  | Keymap.Input.Char "g"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.Home
                  | Keymap.Input.Char "G"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.End
                  | Keymap.Input.Escape
                    when Nav.equal_inline_action_kind modal.kind
                           Nav.Skill_create_form ->
                      let cleared =
                        {
                          m with
                          runtime =
                            {
                              m.runtime with
                              skill_editor_preview = Observed.absent;
                            };
                        }
                      in
                      Update_actions.execute_action ~now cleared
                        Keymap.Pop_back_or_close
                  | Keymap.Input.Char _
                  | Keymap.Input.Enter
                  | Keymap.Input.Tab
                  | Keymap.Input.Backspace
                  | Keymap.Input.Escape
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
                      match
                        Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                          norm
                      with
                      | Some act -> Update_actions.execute_action ~now m act
                      | None -> (m, []))))
          | Some (Nav.Settings _) when Config_store.is_editing_field m.config -> (
              match norm.key with
              | Keymap.Input.Backspace ->
                  ( {
                      m with
                      config = Config_store.backspace_edit_buffer m.config;
                    }
                  , [] )
              | Keymap.Input.Delete ->
                  ( {
                      m with
                      config = Config_store.delete_edit_forward m.config;
                    }
                  , [] )
              | Keymap.Input.Left when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Left m.config;
                    }
                  , [] )
              | Keymap.Input.Right when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Right m.config;
                    }
                  , [] )
              | Keymap.Input.Home when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Home m.config;
                    }
                  , [] )
              | Keymap.Input.End when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `End m.config;
                    }
                  , [] )
              | Keymap.Input.Char "a" when norm.mods.ctrl && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Home m.config;
                    }
                  , [] )
              | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `End m.config;
                    }
                  , [] )
              | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.kill_edit_line_start m.config;
                    }
                  , [] )
              | Keymap.Input.Char "w" when norm.mods.ctrl && not norm.mods.alt ->
                  ( { m with config = Config_store.kill_edit_word m.config }
                  , [] )
              | Keymap.Input.Char s when is_printable_key norm ->
                  ( { m with config = Config_store.append_edit_char s m.config }
                  , [] )
              | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
                  Update_actions.execute_action ~now m
                    (Keymap.Cycle_focus_pane
                       (if norm.mods.shift then Keymap.Prev else Keymap.Next))
              | Keymap.Input.Left
              | Keymap.Input.Right
              | Keymap.Input.Up
              | Keymap.Input.Down
              | Keymap.Input.Home
              | Keymap.Input.End
              | Keymap.Input.Page_up
              | Keymap.Input.Page_down ->
                  (m, [])
              | Keymap.Input.Char _
              | Keymap.Input.Enter
              | Keymap.Input.Tab
              | Keymap.Input.Escape
              | Keymap.Input.Insert
              | Keymap.Input.Function _ -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act when settings_edit_allows_global_action act ->
                      Update_actions.execute_action ~now m act
                  | Some _ | None -> (m, [])))
          | Some (Nav.Settings _) -> (
              let m =
                if Keymap.Input.equal_key norm.key Keymap.Input.Escape then m
                else
                  { m with config = Config_store.disarm_discard_confirm m.config }
              in
              match dispatch_settings_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> guard_settings_dirty_leave ~now m act
                  | None -> (m, [])))
          | Some Nav.Account -> (
              match dispatch_account_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some Nav.Incidents -> (
              let is_clear_key =
                is_printable_key norm
                && (Keymap.Input.equal_key norm.key (Keymap.Input.Char "c")
                   || Keymap.Input.equal_key norm.key (Keymap.Input.Char "D"))
              in
              let m =
                if is_clear_key then m
                else
                  {
                    m with
                    incidents = Incidents.disarm_clear_confirm m.incidents;
                  }
              in
              match dispatch_incidents_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some (Nav.Queue_context _) -> (
              match dispatch_queue_context_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some Nav.Ask_answer -> (
              match dispatch_ask_answer_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some Nav.Help -> (
              match dispatch_help_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some (Nav.System_gate gate) -> (
              match dispatch_system_gate_key ~now m gate norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | None -> (
              (* Interactive Composer `/` & `@` popup navigation/completion *)
              let popup_handled =
                if not (Drafts.is_focused m.drafts) then None
                else
                  match Composer_popup.resolve m with
                  | Composer_popup.Composer_popup_none -> None
                  | Composer_popup.Composer_popup_slash { items; context; selected; _ }
                  | Composer_popup.Composer_popup_mention { items; context; selected; _ } -> (
                      let len = List.length items in
                      let select index =
                        Option.map
                          (fun (item : Composer_popup.candidate) ->
                            ({ m with drafts = Drafts.choose_popup ~context ~trigger:item.trigger m.drafts }, []))
                          (List.nth_opt items index)
                      in
                      let move delta ~wrap =
                        if len = 0 then None
                        else
                          match selected with
                          | None -> select (if delta < 0 then len - 1 else 0)
                          | Some index when wrap -> select ((index + delta + len) mod len)
                          | Some index -> select (Store_scroll.clamp_index len (index + delta))
                      in
                      let popup_home_end =
                        match context with
                        | Drafts.Slash_command _ ->
                            (* Inside an existing command, Home and End are caret keys. *)
                            let draft = Drafts.current_draft m.drafts in
                            draft.cursor = String.length draft.text
                        | Drafts.Slash_argument _ | Drafts.Mention _ -> true
                      in
                      if norm.mods.ctrl || norm.mods.alt then None
                      else
                        match norm.key with
                        | Keymap.Input.Up -> move (-1) ~wrap:true
                        | Keymap.Input.Down -> move 1 ~wrap:true
                        | Keymap.Input.Page_up -> move (-8) ~wrap:false
                        | Keymap.Input.Page_down -> move 8 ~wrap:false
                        | Keymap.Input.Home when popup_home_end && len > 0 -> select 0
                        | Keymap.Input.End when popup_home_end && len > 0 -> select (len - 1)
                        | Keymap.Input.Tab when norm.mods.shift -> move (-1) ~wrap:true
                        | Keymap.Input.Tab -> (
                            match selected with
                            | None -> Some (Update_action_steps.missing_composer_choice ~now m, [])
                            | Some index ->
                                Option.map
                                  (fun cand -> (Composer_popup.apply cand m, []))
                                  (List.nth_opt items index))
                        | Keymap.Input.Char _
                        | Keymap.Input.Enter
                        | Keymap.Input.Backspace
                        | Keymap.Input.Escape
                        | Keymap.Input.Delete
                        | Keymap.Input.Insert
                        | Keymap.Input.Home
                        | Keymap.Input.End
                        | Keymap.Input.Left
                        | Keymap.Input.Right
                        | Keymap.Input.Function _ ->
                            None)
              in
              match popup_handled with
              | Some res -> res
              | None ->
                  let pre_dispatch =
                    if Model.sidebar_has_focus m then None
                    else if Model.personal_memory_confirming m then
                      Some (dispatch_personal_memory_reason_key ~now m norm)
                    else if
                      Model.is_keeper_config_active m
                      && not (Drafts.is_focused m.drafts)
                    then dispatch_keeper_config_key ~now m norm
                    else if
                      Option.is_none (Model.active_inspector m)
                      && (not (Drafts.is_focused m.drafts))
                      && (not m.nav.filter_focused)
                      && Nav.equal_workspace m.nav.workspace Nav.Keepers
                      && Model.is_personal_keepers_mode m
                      && Rbac.is_allowed m.auth_session
                           Rbac.Manage_own_keeper
                    then dispatch_ma_personal_keepers_key ~now m norm
                    else if not (Drafts.is_focused m.drafts) then
                      (* Pillar 3: typing Korean while unfocused inside
                         Keepers > Chat (split focus or Focus Mode) auto-focuses
                         the composer and inserts the character instead of
                         letting Korean jamo replay trigger centered modals. *)
                      let keeper_chat_korean =
                        match Model.active_inspector m, norm.key with
                        | None, Keymap.Input.Char s
                          when is_printable_key norm && is_korean_char s
                               && Model.is_in_keeper_chat m
                               && not
                                    (Model.equal_breakpoint m.breakpoint
                                       Model.Micro) -> (
                            match Model.selected_keeper_name m with
                            | Some name ->
                                let drafts =
                                  m.drafts
                                  |> Drafts.set_active_keeper name
                                  |> Drafts.set_focus true
                                  |> Drafts.insert_text s
                                in
                                Some ({ m with drafts }, [])
                            | None -> None)
                        | ( ( Some _
                            | None )
                          , ( Keymap.Input.Char _
                            | Keymap.Input.Enter
                            | Keymap.Input.Tab
                            | Keymap.Input.Backspace
                            | Keymap.Input.Escape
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
                            | Keymap.Input.Function _ ) ) ->
                            None
                      in
                      match keeper_chat_korean with
                      | Some _ as handled -> handled
                      | None -> (
                          let replayed = Keymap.replay_ime_event norm in
                          match Model.active_inspector m, replayed.key with
                          | None, Keymap.Input.Char "J"
                            when is_printable_key replayed
                                 && Model.is_work_goal_zoomed m
                                 && Option.is_none
                                      (Model.fast_approval_strip_item m) -> (
                              match Work_store.selected_goal m.work with
                              | Some g
                                when Update_nav.goal_dive_measure_max_scroll
                                       ~goal_id:g.id m
                                     > 0 ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:1 ~goal_id:g.id m
                                    , [] )
                              | Some _ | None -> None)
                          | None, Keymap.Input.Char "K"
                            when is_printable_key replayed
                                 && Model.is_work_goal_zoomed m -> (
                              match Work_store.selected_goal m.work with
                              | Some g
                                when Update_nav.goal_dive_measure_max_scroll
                                       ~goal_id:g.id m
                                     > 0 ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:(-1) ~goal_id:g.id m
                                    , [] )
                              | Some _ | None -> None)
                          | None, Keymap.Input.Down
                            when replayed.mods.shift && (not replayed.mods.ctrl)
                                 && (not replayed.mods.alt)
                                 && Model.is_work_goal_zoomed m -> (
                              match Work_store.selected_goal m.work with
                              | Some g ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:1 ~goal_id:g.id m
                                    , [] )
                              | None -> None)
                          | None, Keymap.Input.Up
                            when replayed.mods.shift && (not replayed.mods.ctrl)
                                 && (not replayed.mods.alt)
                                 && Model.is_work_goal_zoomed m -> (
                              match Work_store.selected_goal m.work with
                              | Some g ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:(-1) ~goal_id:g.id m
                                    , [] )
                              | None -> None)
                          | None, Keymap.Input.Char "M"
                            when is_printable_key replayed
                                 && Nav.equal_workspace m.nav.workspace
                                      Nav.Knowledge
                                 && Nav.equal_knowledge_tab
                                      m.knowledge.active_tab
                                      Nav.Knowledge_artifacts
                                 && Option.is_some (Model.focused_artifact m) ->
                              Some
                                (Update_nav.open_overlay
                                   (Model.close_image_inspector m)
                                   (Nav.System_gate Nav.Media_viewer))
                          | None, Keymap.Input.Char "M"
                            when is_printable_key replayed
                                 && Nav.equal_workspace m.nav.workspace
                                      Nav.Keepers
                                 && Nav.equal_keeper_tab
                                      m.fleet.keeper_dive_tab Nav.Keeper_chat -> (
                              let imgs =
                                match Update_nav.resolve_target_keeper m with
                                | Some keeper ->
                                    Chat_media.collect_chat_images ~model:m
                                      ~keeper
                                | None -> []
                              in
                              match imgs with
                              | [] ->
                                  Some
                                    ( Model.with_toast ~now
                                        ~level:Model.Toast_info
                                        (Say.make
                                           ~ko:"이 대화에 검사할 이미지가 없습니다"
                                           ~en:"No images in this conversation to inspect")
                                        m
                                    , [] )
                              | _ ->
                                  let m1 =
                                    Model.open_image_inspector
                                      ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
                                      ~images:imgs m
                                  in
                                  let m2, nav_cmds =
                                    Update_nav.open_overlay m1
                                      (Nav.System_gate Nav.Media_viewer)
                                  in
                                  let fetch_cmds =
                                    match
                                      Option.bind m2.image_inspector
                                        Model.current_inspected_image
                                    with
                                    | Some img ->
                                        [
                                          Cmd.Fetch_inspector_image
                                            {
                                              epoch = m2.epoch;
                                              url = img.media_path;
                                              format_png = true;
                                            };
                                        ]
                                    | None -> []
                                  in
                                  Some (m2, nav_cmds @ fetch_cmds))
                          | None, Keymap.Input.Char "M"
                            when is_printable_key replayed
                                 && Nav.equal_workspace m.nav.workspace
                                      Nav.Knowledge
                                 && Nav.equal_knowledge_tab
                                      m.knowledge.active_tab
                                      Nav.Knowledge_board -> (
                              let board_imgs =
                                match Knowledge_board_store.board_detail_post m.knowledge with
                                | None -> []
                                | Some p ->
                                    let comment_atts =
                                      match Observed.to_option m.knowledge.active_thread with
                                      | Some (tp, cs) when String.equal tp.id p.id ->
                                          List.concat_map
                                            (fun (c : Wire_board.board_comment) ->
                                              c.attachments)
                                            cs
                                      | Some _ | None -> []
                                    in
                                    (p.attachments @ comment_atts)
                                    |> List.filter (fun (a : Wire_attachment.t) ->
                                           Wire_attachment.is_raster_image_mime
                                             a.mime_type)
                                    |> List.map
                                         Wire_fleet.retained_image_of_attachment
                              in
                              match board_imgs with
                              | [] ->
                                  Some
                                    ( Model.with_toast ~now
                                        ~level:Model.Toast_info
                                        (Say.make
                                           ~ko:"이 게시글에 검사할 이미지가 없습니다"
                                           ~en:"No images on this board post to inspect")
                                        m
                                    , [] )
                              | _ ->
                                  let m1 =
                                    Model.open_image_inspector
                                      ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
                                      ~images:board_imgs m
                                  in
                                  let m2, nav_cmds =
                                    Update_nav.open_overlay m1
                                      (Nav.System_gate Nav.Media_viewer)
                                  in
                                  let fetch_cmds =
                                    match
                                      Option.bind m2.image_inspector
                                        Model.current_inspected_image
                                    with
                                    | Some img ->
                                        [
                                          Cmd.Fetch_inspector_image
                                            {
                                              epoch = m2.epoch;
                                              url = img.media_path;
                                              format_png = true;
                                            };
                                        ]
                                    | None -> []
                                  in
                                  Some (m2, nav_cmds @ fetch_cmds))
                          | (Some _ | None), Keymap.Input.Char "D"
                            when is_printable_key replayed
                                 && Model.is_memory_diff_pin_surface m ->
                              Some (Update_nav.pin_memory_diff_range m)
                          | ( ( Some _
                              | None )
                            , ( Keymap.Input.Char _
                              | Keymap.Input.Enter
                              | Keymap.Input.Tab
                              | Keymap.Input.Backspace
                              | Keymap.Input.Escape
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
                              | Keymap.Input.Function _ ) ) ->
                              None)
                    else None
                  in
                  match pre_dispatch with
                  | Some res -> res
                  | None ->
                      let is_ctrl_x =
                        norm.mods.ctrl && (not norm.mods.alt)
                        && (not norm.mods.shift)
                        && Option.equal String.equal (key_char_opt norm.key)
                             (Some "x")
                      in
                      let screen_context_intercept =
                        if
                          Drafts.is_focused m.drafts
                          || m.nav.filter_focused
                          || Model.sidebar_has_focus m
                          || Option.is_some m.nav.overlay
                        then None
                        else
                          let is_knowledge_doc_surface =
                            Option.is_none (Model.active_inspector m)
                            && Nav.equal_workspace m.nav.workspace Nav.Knowledge
                            &&
                            match m.knowledge.active_tab with
                            | Nav.Knowledge_wiki | Nav.Knowledge_artifacts ->
                                true
                            | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> false
                          in
                          let is_ctrl_w =
                            norm.mods.ctrl && (not norm.mods.alt)
                            && (not norm.mods.shift)
                            && Option.equal String.equal (key_char_opt norm.key)
                                 (Some "w")
                          in
                          if is_ctrl_w && is_knowledge_doc_surface then
                            Some Keymap.Close_doc_tab
                          else
                            let replayed = Keymap.replay_ime_event norm in
                            if not (is_printable_key replayed) then None
                            else
                              let picker_listed =
                                Option.is_none (Model.active_inspector m)
                                && Nav.equal_workspace m.nav.workspace Nav.Infra
                                && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
                                && Option.is_some m.infra.code.name_picker
                              in
                              match key_char_opt replayed.key with
                              | Some "(" when is_knowledge_doc_surface || Option.is_some (Update_action_reads.flow_pager_keeper m) ->
                                  Some (Keymap.Cycle_doc_tab Keymap.Prev)
                              | Some ")" when is_knowledge_doc_surface || Option.is_some (Update_action_reads.flow_pager_keeper m) ->
                                  Some (Keymap.Cycle_doc_tab Keymap.Next)
                              | Some "w" when is_knowledge_doc_surface ->
                                  Some Keymap.Close_doc_tab
                              | Some "q"
                                when Option.is_none (Model.active_inspector m)
                                     && Nav.equal_workspace m.nav.workspace Nav.Infra
                                     && Nav.equal_infra_tab m.infra.active_tab
                                          Nav.Infra_code ->
                                  Some Keymap.Ask_code_name
                              (* [o] opens nothing external in the Code view, so
                                 it asks for the open file's outline there. *)
                              | Some "o"
                                when Option.is_none (Model.active_inspector m)
                                     && Nav.equal_workspace m.nav.workspace Nav.Infra
                                     && Nav.equal_infra_tab m.infra.active_tab
                                          Nav.Infra_code ->
                                  Some Keymap.Ask_code_outline
                              (* d, h and r ask about the picked name only while
                                 the names are listed; otherwise they keep their
                                 meaning (r refreshes). *)
                              | Some "d" when picker_listed ->
                                  Some (Keymap.Ask_code_question `Definition)
                              | Some "h" when picker_listed ->
                                  Some (Keymap.Ask_code_question `Hover)
                              | Some "r" when picker_listed ->
                                  Some (Keymap.Ask_code_question `References)
                              | Some "s"
                              when Option.is_none (Model.active_inspector m)
                                   && ((Nav.equal_workspace m.nav.workspace
                                          Nav.Knowledge
                                        && Nav.equal_knowledge_tab
                                             m.knowledge.active_tab
                                             Nav.Knowledge_board)
                                      || (Nav.equal_workspace m.nav.workspace
                                            Nav.Infra
                                          && (Nav.equal_infra_tab
                                                m.infra.active_tab
                                                Nav.Infra_activity_logs
                                             || Nav.equal_infra_tab
                                                  m.infra.active_tab
                                                  Nav.Infra_code))) ->
                                Some Keymap.Cycle_signal_or_source
                            | Some "m"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Knowledge
                                   && Nav.equal_knowledge_tab
                                        m.knowledge.active_tab
                                        Nav.Knowledge_memory ->
                                Some Keymap.Toggle_memory_scope
                            | Some "Y"
                              when Option.is_none
                                     (Model.fast_approval_strip_item m)
                                   && Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Knowledge
                                   && Nav.equal_knowledge_tab
                                        m.knowledge.active_tab
                                        Nav.Knowledge_artifacts ->
                                Some Keymap.Copy_public_url
                            | Some "N"
                              when Model.is_artifact_dive_search_active m ->
                                Some Keymap.Search_prev_match
                            | Some "p"
                              when Option.is_none (Model.active_inspector m)
                                   && ((Nav.equal_workspace m.nav.workspace
                                          Nav.Knowledge
                                        && Nav.equal_knowledge_tab
                                             m.knowledge.active_tab
                                             Nav.Knowledge_board)
                                       || (Nav.equal_workspace m.nav.workspace
                                             Nav.Infra
                                          && (Nav.equal_infra_tab
                                                m.infra.active_tab
                                                Nav.Infra_sandboxes
                                             || Nav.equal_infra_tab
                                                  m.infra.active_tab
                                                  Nav.Infra_code))
                                       || (Nav.equal_workspace m.nav.workspace
                                             Nav.Runtime
                                          && Nav.equal_runtime_tab
                                               m.runtime.active_tab
                                               Nav.Runtime_addons_browser)
                                       || (Nav.equal_workspace m.nav.workspace
                                             Nav.Keepers
                                          && (m.nav.pane_index >= 1
                                             || Model.is_zoomed_active m)
                                          && Nav.equal_keeper_tab
                                               m.fleet.keeper_dive_tab
                                               Nav.Keeper_work_sandbox)) ->
                                Some Keymap.Probe_sandbox
                            | Some "g"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Work
                                   && Nav.equal_work_tab m.work.active_tab
                                        Nav.Work_tasks ->
                                Some Keymap.Link_task_goal
                            | Some "R"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Knowledge
                                   && Nav.equal_knowledge_tab
                                        m.knowledge.active_tab
                                        Nav.Knowledge_board ->
                                Some Keymap.Context_primary_action
                            | Some "t"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Runtime
                                   && Nav.equal_runtime_tab m.runtime.active_tab
                                        Nav.Runtime_addons_browser ->
                                Some Keymap.Refresh_browser_tabs
                            | Some "W" when Model.is_keeper_lifecycle_surface m
                              ->
                                Some Keymap.Keeper_wake_or_online
                            | Some "D" when Model.is_keeper_lifecycle_surface m
                              ->
                                Some Keymap.Keeper_stop_armed
                            | Some _ | None -> None
                      in
                      if is_ctrl_x then
                        Update_actions.execute_action ~now m Keymap.Interrupt_turn
                      else
                        match screen_context_intercept with
                        | Some act -> Update_actions.execute_action ~now m act
                        | None ->
                        (* 3. Single-SSOT Keymap dispatch *)
                    let sidebar_action_gate :
                        Keymap.action -> [ `Allow | `Move_right | `Ignore ] =
                      function
                      | Keymap.Toggle_sidebar
                      | Keymap.Move _
                      | Keymap.Dive_selected
                      | Keymap.Pop_back_or_close
                      | Keymap.Cycle_focus_pane _
                      | Keymap.Switch_workspace _
                      | Keymap.Sub_tab _
                      | Keymap.Open_palette
                      | Keymap.Open_settings
                      | Keymap.Open_account
                      | Keymap.Open_incidents
                      | Keymap.Open_queue_context
                      | Keymap.Open_help
                      | Keymap.Open_keeper_switcher
                      | Keymap.Open_model_switcher
                      | Keymap.Teleport_blocked
                      | Keymap.Focus_composer
                      | Keymap.Focus_filter
                      | Keymap.Voice_ptt_toggle
                      | Keymap.Refresh
                      | Keymap.Toggle_tool_details
                      | Keymap.Toggle_thinking
                      | Keymap.Cycle_origin_mode
                      | Keymap.Interrupt_turn
                      | Keymap.Quit_app ->
                          `Allow
                      | Keymap.Account_login -> `Move_right
                      | Keymap.Fast_approve_top
                      | Keymap.Fast_deny_top
                      | Keymap.Confirm_selected
                      | Keymap.Ask_select_choice _
                      | Keymap.Composer_kill_word
                      | Keymap.Composer_newline
                      | Keymap.Submit_steer
                      | Keymap.Submit_followup
                      | Keymap.Toggle_expand
                      | Keymap.Create_new
                      | Keymap.Copy_selected
                      | Keymap.Open_external
                      | Keymap.Toggle_zoom
                      | Keymap.Cycle_memory_view
                      | Keymap.Toggle_memory_sort
                      | Keymap.Cycle_signal_or_source
                      | Keymap.Cycle_sort_or_speak
                      | Keymap.Cycle_hearth_or_overrule
                      | Keymap.Cycle_time_window
                      | Keymap.Cycle_view_mode
                      | Keymap.Context_primary_action
                      | Keymap.Draft_wardrobe_request
                      | Keymap.Toggle_artifact_share
                      | Keymap.Step_revision _
                      | Keymap.Reset_pane_sizes
                      | Keymap.Cycle_doc_tab _
                      | Keymap.Close_doc_tab
                      | Keymap.Step_context_item _
                      | Keymap.Find_or_show_facts
                      | Keymap.Toggle_unreported
                      | Keymap.Unbind_connector
                      | Keymap.Entity_approve_or_assign
                      | Keymap.Entity_reject_or_cancel
                      | Keymap.Edit_or_export
                      | Keymap.Configure_provider_key
                      | Keymap.Poll_account_login
                      | Keymap.Copy_hash
                      | Keymap.Dismiss_errors
                      | Keymap.Board_vote _
                      | Keymap.Toggle_memory_scope
                      | Keymap.Copy_public_url
                      | Keymap.Probe_sandbox
                      | Keymap.Ask_code_name
                      | Keymap.Ask_code_question _
                      | Keymap.Ask_code_outline
                      | Keymap.Refresh_browser_tabs
                      | Keymap.Open_memory_recovery
                      | Keymap.Open_personal_memory
                      | Keymap.Search_prev_match
                      | Keymap.Toggle_memory_chart
                      | Keymap.Open_external_editor
                      | Keymap.Delete_selected
                      | Keymap.Link_task_goal
                      | Keymap.Keeper_wake_or_online
                      | Keymap.Keeper_stop_armed ->
                          `Ignore
                    in
                    match dispatch_keymap_on_screen m norm with
                    | Some act ->
                        if Model.sidebar_has_focus m then
                          match sidebar_action_gate act with
                          | `Allow -> Update_actions.execute_action ~now m act
                          | `Move_right -> Update_nav_move.apply_move m Keymap.Right
                          | `Ignore -> (m, [])
                        else Update_actions.execute_action ~now m act
                    | None ->
                        (* 4. Contextual workspace hotkeys & Composer raw editing keys *)
                        if Drafts.is_focused m.drafts then
                          match norm.key with
                          | Keymap.Input.Char "a"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_line `Start m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char "e"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor_line `End m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char "u"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              ( {
                                  m with
                                  drafts = Drafts.kill_line_start m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char "v"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              let keeper =
                                Option.value (Update_nav.resolve_target_keeper m)
                                  ~default:(Drafts.target_keeper_key m.drafts)
                              in
                              let drafts =
                                m.drafts |> Drafts.set_active_keeper keeper
                                |> Drafts.inc_uploading ~keeper
                              in
                              ( Model.with_toast ~now ~level:Model.Toast_info
                                  (Say.make ~ko:"클립보드 이미지 읽는 중…"
                                     ~en:"Reading clipboard image…")
                                  { m with drafts }
                              , [
                                  Cmd.Paste_clipboard_image
                                    {
                                      epoch = m.epoch;
                                      target = Cmd.Upload_for_keeper keeper;
                                    };
                                ] )
                          | Keymap.Input.Backspace when norm.mods.alt ->
                              ({ m with drafts = Drafts.kill_word m.drafts }, [])
                          | Keymap.Input.Backspace ->
                              ({ m with drafts = Drafts.backspace m.drafts }, [])
                          | Keymap.Input.Delete ->
                              ( {
                                  m with
                                  drafts = Drafts.delete_forward m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Left
                            when norm.mods.ctrl || norm.mods.alt ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_word `Left m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Right
                            when norm.mods.ctrl || norm.mods.alt ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_word `Right m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Left ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `Left m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Right ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `Right m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Home ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `Home m.drafts;
                                }
                              , [] )
                          | Keymap.Input.End ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `End m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char s when is_printable_key norm ->
                              ( {
                                  m with
                                  drafts = Drafts.insert_text s m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Up
                            when (not norm.mods.ctrl) && (not norm.mods.alt)
                                 && Drafts.current_draft_is_multiline m.drafts ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_vertical `Up m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Down
                            when (not norm.mods.ctrl) && (not norm.mods.alt)
                                 && Drafts.current_draft_is_multiline m.drafts ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_vertical `Down m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Page_up
                            when (not norm.mods.ctrl) && not norm.mods.alt ->
                              Update_nav_move.apply_move m Keymap.Page_up
                          | Keymap.Input.Page_down
                            when (not norm.mods.ctrl) && not norm.mods.alt ->
                              Update_nav_move.apply_move m Keymap.Page_down
                          | Keymap.Input.Char _
                          | Keymap.Input.Enter
                          | Keymap.Input.Tab
                          | Keymap.Input.Escape
                          | Keymap.Input.Insert
                          | Keymap.Input.Up
                          | Keymap.Input.Down
                          | Keymap.Input.Page_up
                          | Keymap.Input.Page_down
                          | Keymap.Input.Function _ ->
                              (m, [])
                        else dispatch_contextual_hotkey ~now m norm))

let apply_paste ~now (m : Model.t) text =
  if Option.is_some (Model.active_machine_view m) then (m, [])
  else
  if
    String.equal text ""
    || Model.is_too_small_viewport m.viewport
    || (Model.equal_breakpoint m.breakpoint Model.Micro
        && Option.is_none m.nav.overlay)
  then (m, [])
  else
    match m.nav.overlay with
    | Some (Nav.System_gate Nav.Auth_gate) | Some Nav.Account ->
        if m.account.token_editor.active then
          ( { m with account = Account_store.append_token_text text m.account }
          , [] )
        else (m, [])
    | Some (Nav.System_gate (Nav.Micro_viewport | Nav.Server_offline)) ->
        (m, [])
    | Some Nav.Palette ->
        let query = m.palette.query ^ strip_newlines text in
        ( {
            m with
            palette = { m.palette with query; selected = 0 };
            nav = { m.nav with palette_scroll_offset = 0 };
          }
        , [] )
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
              let paste_into_field () =
                let cur_val = Model.modal_active_field_value modal in
                let cur_pos =
                  Int.max 0
                    (Int.min (String.length cur_val) m.nav.modal_edit_cursor)
                in
                edit_modal_field m modal
                  (Update_nav.insert_at_cursor ~text:cur_val ~cursor:cur_pos ~insert:text)
              in
              if Nav.equal_inline_action_kind modal.kind Nav.Board_new_post then
                match Wire_attachment.resolve_local_media_file text with
                | Some path ->
                    let name = Filename.basename path in
                    start_board_upload ~now
                      ~notice:(Say.make
                        ~ko:(Printf.sprintf "첨부 업로드 중: %s…" name)
                        ~en:(Printf.sprintf "Uploading attachment: %s…" name))
                      ~upload:(fun target -> Cmd.Upload_attachment_file { epoch = m.epoch; target; path })
                      modal m
                | None -> paste_into_field ()
              else if
                Option.is_some (Discord_reply_store.target_of_form modal.kind)
              then
                match Wire_attachment.resolve_local_media_file text with
                | Some path ->
                    Update_nav.attach_to_discord_reply ~now m modal
                      ~name:(Filename.basename path)
                      ~upload:(fun target ->
                        Cmd.Upload_attachment_file
                          { epoch = m.epoch; target; path })
                | None -> (
                    match Wire_attachment.pasted_media_files text with
                    | [] -> paste_into_field ()
                    | _ :: _ ->
                        (* Several files in one paste. The reply text is not
                           the place for their local paths. *)
                        ( Model.with_toast ~now ~level:Model.Toast_warning
                            (Say.make
                               ~ko:"파일 경로는 한 번에 하나씩 붙여 넣으세요. 글에는 넣지 않았습니다"
                               ~en:"Paste one file path at a time. Nothing was added to the reply")
                            m
                        , [] ))
              else paste_into_field ())
    | Some (Nav.Settings _) when Config_store.is_editing_field m.config ->
        ( {
            m with
            config =
              Config_store.append_edit_char (strip_newlines text) m.config;
          }
        , [] )
    | Some (Nav.Settings _ | Nav.Incidents | Nav.Help) when m.nav.filter_focused ->
        let q = Update_nav.current_filter_query m ^ strip_newlines text in
        Update_nav.set_active_filter_query q m
    | Some Nav.Ask_answer -> (
        match m.ask_modal with
        | Some modal when modal.editing_free_text && not modal.submitting ->
            ( {
                m with
                ask_modal =
                  Some
                    (Model.ask_modal_insert_free_text (strip_newlines text)
                       modal);
              }
            , [] )
        | Some _ | None -> (m, []))
    | Some
        ( Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate Nav.Media_viewer ) ->
        (m, [])
    | None ->
        if m.nav.filter_focused then
          let prev_q = Update_nav.current_filter_query m in
          let q = prev_q ^ strip_newlines text in
          let next_m, cmds = Update_nav.set_active_filter_query q m in
          let trimmed = String.trim next_m.knowledge.filter_query in
          let norm_next = String.lowercase_ascii trimmed in
          let norm_prev = String.lowercase_ascii (String.trim prev_q) in
          let already_matched =
            Option.is_some
              (Knowledge_documents_store.wiki_search_matching_query next_m.knowledge)
          in
          if
            Nav.equal_workspace next_m.nav.workspace Nav.Knowledge
            && Nav.equal_knowledge_tab next_m.knowledge.active_tab
                 Nav.Knowledge_wiki
            && (not (String.equal trimmed ""))
            && (not (String.equal norm_next norm_prev))
            && not already_matched
          then
            ( next_m
            , cmds
              @ [
                  Cmd.Http_get
                    {
                      epoch = next_m.epoch;
                      req =
                        Cmd.Get_wiki_search { query = trimmed; limit = 30 };
                    };
                ] )
          else (next_m, cmds)
        else if Model.personal_memory_confirming m then
          ( { m with
              personal_memory =
                Personal_memory_store.append_reason (strip_newlines text)
                  m.personal_memory
            }
          , [] )
        else if
          Model.is_keeper_config_active m && Config_store.is_editing_field m.config
        then
          ( {
              m with
              config =
                Config_store.append_edit_char (strip_newlines text) m.config;
            }
          , [] )
        else
          match Wire_attachment.resolve_local_media_file text with
          | Some path ->
              let keeper =
                Option.value (Update_nav.resolve_target_keeper m)
                  ~default:(Drafts.target_keeper_key m.drafts)
              in
              let drafts =
                m.drafts
                |> Drafts.set_active_keeper keeper
                |> Drafts.set_focus true
                |> Drafts.inc_uploading ~keeper
              in
              let fname = Filename.basename path in
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:(Printf.sprintf "첨부 업로드 중: %s…" fname)
                     ~en:(Printf.sprintf "Uploading attachment: %s…" fname))
                  { m with drafts }
              , [
                  Cmd.Upload_attachment_file
                    {
                      epoch = m.epoch;
                      target = Cmd.Upload_for_keeper keeper;
                      path;
                    };
                ] )
          | None ->
              let drafts =
                m.drafts |> Drafts.set_focus true |> Drafts.insert_text text
              in
              ({ m with drafts }, [])

let apply_mouse ~now (m : Model.t) (ev : Keymap.Input.mouse_event) =
  let machine_view_active = Option.is_some (Model.active_machine_view m) in
  let m =
    let m =
      if m.account.clear_token_armed then
        { m with account = Account_store.disarm_clear_token m.account }
      else m
    in
    if Option.is_some m.personal_keepers.delete_armed_conv_id then
      {
        m with
        personal_keepers =
          Personal_keepers_store.disarm_delete m.personal_keepers;
      }
    else m
  in
  if
    Model.is_too_small_viewport m.viewport
    || (Model.equal_breakpoint m.breakpoint Model.Micro
        && Option.is_none m.nav.overlay)
  then (m, [])
  else
    let cancel_edit (m : Model.t) =
      if Config_store.is_editing_field m.config then
        { m with config = Config_store.cancel_edit_field m.config }
      else m
    in
    let apply_left_press (m : Model.t) (gx : int) (gy : int) =
      if
        Option.is_some m.nav.overlay
        || Model.equal_breakpoint m.breakpoint Model.Micro
      then (m, [])
      else
        let m = m |> cancel_edit |> Model.disarm_keeper_stop in
        (* 1. Top Rail clickable [b] Menu toggle at cols 1..4, row 0 *)
        if gy = 0 && gx >= 1 && gx <= 4 then
          Update_actions.execute_action ~now m Keymap.Toggle_sidebar
        else
          match Model.sidebar_rect m with
          | Some sr when Rect.contains sr ~x:gx ~y:gy ->
              let inner =
                Rect.make ~x:(sr.x + 1) ~y:(sr.y + 1)
                  ~w:(Int.max 0 (sr.w - 2))
                  ~h:(Int.max 0 (sr.h - 2))
              in
              if gy >= inner.y && gy < Rect.bottom inner then
                let effective_cursor =
                  if Model.sidebar_has_focus m then m.nav.sidebar_cursor
                  else Nav.menu_item_index (Model.active_menu_target m)
                in
                let start =
                  Model.sidebar_viewport_start ~inner_h:inner.h
                    ~scroll:m.nav.sidebar_scroll ~cursor:effective_cursor
                in
                if
                  Model.sidebar_has_below_overflow ~inner_h:inner.h ~start
                  && gy = Rect.bottom inner - 1
                then
                  let total_rows = List.length Model.sidebar_visual_rows in
                  let max_scroll = Int.max 0 (total_rows - inner.h) in
                  let step = Int.max 4 (inner.h / 2) in
                  let sidebar_scroll =
                    Store_scroll.clamp_scroll ~max_scroll (start + step)
                  in
                  let m_focused = Update_nav.enter_sidebar_focus m in
                  let next_cursor =
                    if sidebar_scroll >= max_scroll then
                      let rec last_item acc = function
                        | [] -> acc
                        | Model.Sidebar_item { index; _ } :: rest ->
                            last_item index rest
                        | Model.Sidebar_section _ :: rest -> last_item acc rest
                      in
                      last_item m_focused.nav.sidebar_cursor
                        Model.sidebar_visual_rows
                    else
                      let min_vis_idx = sidebar_scroll + 1 in
                      let rec first_item_from idx = function
                        | [] -> m_focused.nav.sidebar_cursor
                        | Model.Sidebar_item { index; _ } :: _
                          when idx >= min_vis_idx ->
                            index
                        | (Model.Sidebar_section _ | Model.Sidebar_item _)
                          :: rest ->
                            first_item_from (idx + 1) rest
                      in
                      first_item_from 0 Model.sidebar_visual_rows
                  in
                  ( {
                      m_focused with
                      nav =
                        {
                          m_focused.nav with
                          sidebar_cursor = next_cursor;
                          sidebar_scroll;
                        };
                    }
                  , [] )
                else
                  let vis_idx = start + (gy - inner.y) in
                  match List.nth_opt Model.sidebar_visual_rows vis_idx with
                  | Some (Model.Sidebar_item { index; item }) ->
                      let m_sel =
                        {
                          m with
                          nav =
                            {
                              m.nav with
                              sidebar_cursor = index;
                              sidebar_scroll = start;
                            };
                        }
                      in
                      Update_nav.navigate_menu_target ~keep_sidebar_focus:false
                        m_sel item.target
                  | Some (Model.Sidebar_section _) | None ->
                      (Update_nav.enter_sidebar_focus m, [])
              else (Update_nav.enter_sidebar_focus m, [])
          | Some _ | None ->
              if Model.sidebar_drawer_open m then
                (Update_nav.exit_sidebar_focus m, [])
              else
                let body_r = Model.body_rect m in
                if Rect.contains body_r ~x:gx ~y:gy then
                  let m0 =
                    let exited = Update_nav.exit_sidebar_focus m in
                    {
                      exited with
                      nav = { exited.nav with filter_focused = false };
                      drafts = Drafts.set_focus false m.drafts;
                    }
                  in
                  let panes = Model.focusable_pane_count m0 in
                  let rects = Model.pane_rects m0 in
                  let hit_pane =
                    let rec find i = function
                      | [] -> None
                      | r :: rest ->
                          if Rect.contains r ~x:gx ~y:gy then Some i
                          else find (i + 1) rest
                    in
                    find 0 rects
                  in
                  let next_pane =
                    match hit_pane with
                    | Some idx -> Int.min (Int.max 0 (panes - 1)) idx
                    | None ->
                        if panes <= 1 || body_r.w <= 0 then 0
                        else if gx < body_r.x + (body_r.w / 2) then 0
                        else Int.min (panes - 1) 1
                  in
                  ( Update_nav.clamp_for_pane
                      { m0 with nav = { m0.nav with pane_index = next_pane } }
                  , [] )
                else
                  match Model.composer_rect m with
                  | Some cr when Rect.contains cr ~x:gx ~y:gy ->
                      let m0 = Update_nav.exit_sidebar_focus m in
                      ( {
                          m0 with
                          nav = { m0.nav with filter_focused = false };
                          drafts = Drafts.set_focus true m0.drafts;
                        }
                      , [] )
                  | Some _ | None -> (m, [])
    in
    match ev with
    | (Keymap.Input.Left_press { col; row } | Keymap.Input.Wheel { col; row; _ })
      when machine_view_active
           && not
                (Option.fold ~none:false
                   ~some:(fun r -> Rect.contains r ~x:(col - 1) ~y:(row - 1))
                   (Model.sidebar_rect m)) ->
        (m, [])
    | (Keymap.Input.Left_drag _ | Keymap.Input.Left_release _) when machine_view_active ->
        (m, [])
    | Keymap.Input.Wheel { dir; col; row } -> (
        let m = m |> Model.disarm_keeper_stop |> Model.clear_mouse_selection in
        let gx = col - 1 in
        let gy = row - 1 in
        let move_dir =
          match dir with
          | Keymap.Input.Wheel_up -> Keymap.Up
          | Keymap.Input.Wheel_down -> Keymap.Down
        in
        let over_sidebar =
          Option.is_none m.nav.overlay
          &&
          match Model.sidebar_rect m with
          | Some sr -> Rect.contains sr ~x:gx ~y:gy
          | None -> false
        in
        if over_sidebar then
          (* Sidebar mouse wheel only scrolls the sidebar viewport — never
             navigates workspaces or closes the active inspector. *)
          let inner_h =
            match Model.sidebar_rect m with
            | Some sr -> Int.max 1 (sr.h - 2)
            | None -> 10
          in
          let total_rows = List.length Model.sidebar_visual_rows in
          let max_scroll = Int.max 0 (total_rows - inner_h) in
          let delta =
            match dir with
            | Keymap.Input.Wheel_up -> -2
            | Keymap.Input.Wheel_down -> 2
          in
          let sidebar_scroll =
            Store_scroll.clamp_scroll ~max_scroll (m.nav.sidebar_scroll + delta)
          in
          ({ m with nav = { m.nav with sidebar_scroll } }, [])
        else
          let m_target =
            if Model.sidebar_has_focus m then Update_nav.exit_sidebar_focus m
            else m
          in
          let m_base = cancel_edit m_target in
          let hit_pane =
            if Option.is_some m_base.nav.overlay then None
            else
              let rects = Model.pane_rects m_base in
              let n = Model.focusable_pane_count m_base in
              let rec find i = function
                | [] -> None
                | r :: rest ->
                    if i < n && Rect.contains r ~x:gx ~y:gy then Some i
                    else find (i + 1) rest
              in
              find 0 rects
          in
          match hit_pane with
          | Some idx when not (Int.equal idx m_base.nav.pane_index) ->
              let orig_pane = m_base.nav.pane_index in
              let m_scrolled, cmds =
                Update_actions.execute_action ~now
                  { m_base with nav = { m_base.nav with pane_index = idx } }
                  (Keymap.Move move_dir)
              in
              let same_view =
                Nav.equal_workspace m_scrolled.nav.workspace m_base.nav.workspace
                && Option.equal Nav.equal_overlay m_scrolled.nav.overlay
                     m_base.nav.overlay
                && Option.equal Nav.equal_inspector m_scrolled.nav.inspector
                     m_base.nav.inspector
              in
              let m_final =
                if same_view then
                  let max_p =
                    Int.max 0 (Model.focusable_pane_count m_scrolled - 1)
                  in
                  let restored = Int.max 0 (Int.min max_p orig_pane) in
                  {
                    m_scrolled with
                    nav = { m_scrolled.nav with pane_index = restored };
                  }
                else m_scrolled
              in
              (m_final, cmds)
          | Some _ | None ->
              Update_actions.execute_action ~now m_base (Keymap.Move move_dir))
    | Keymap.Input.Left_press { col; row } -> (
        if
          Option.is_some m.nav.overlay
          || Model.equal_breakpoint m.breakpoint Model.Micro
        then (m, [])
        else
          let gx = col - 1 in
          let gy = row - 1 in
          let same_view (m1 : Model.t) (m2 : Model.t) =
            Nav.equal_workspace m1.nav.workspace m2.nav.workspace
            && Option.equal Nav.equal_inspector m1.nav.inspector m2.nav.inspector
            && Option.equal Nav.equal_overlay m1.nav.overlay m2.nav.overlay
            && Option.equal Bool.equal m1.nav.sidebar_open m2.nav.sidebar_open
            && Bool.equal m1.nav.sidebar_focused m2.nav.sidebar_focused
            && Int.equal m1.nav.pane_index m2.nav.pane_index
          in
          let m_nav, cmds = apply_left_press m gx gy in
          (* Keep click semantics identical to before: the press navigates
             immediately. A drag then selects on top, unless the press
             itself switched views (stale coords would extract wrong text). *)
          if same_view m m_nav then
            (Model.begin_mouse_selection ~x:gx ~y:gy m_nav, cmds)
          else (Model.clear_mouse_selection m_nav, cmds))
    | Keymap.Input.Left_drag { col; row } -> (
        (Model.extend_mouse_selection ~x:(col - 1) ~y:(row - 1) m, []))
    | Keymap.Input.Left_release { col; row } -> (
        match m.mouse_selection with
        | Model.Dragging _ ->
            let m1 =
              Model.extend_mouse_selection ~x:(col - 1) ~y:(row - 1) m
            in
            (match m1.mouse_selection with
            | Model.Dragging { anchor; cursor } ->
                if Model.equal_cell_pos anchor cursor then
                  (Model.clear_mouse_selection m1, [])
                else (Model.settle_mouse_selection m1, [])
            | Model.No_selection | Model.Settled _ -> (m1, []))
        | Model.Settled _ | Model.No_selection -> (m, []))
