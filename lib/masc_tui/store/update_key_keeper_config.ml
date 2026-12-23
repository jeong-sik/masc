open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
let save_settings_config = Update_action_steps.save_settings_config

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
        let n_rows = Update_key_settings.patch_response_diff_row_count resp in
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
    | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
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
    | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.Up)
    | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.Down)
    | Keymap.Input.Char "J" when Update_key_text.is_printable_key norm ->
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
    | Keymap.Input.Char "K" when Update_key_text.is_printable_key norm ->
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
    | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.Home)
    | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
        Some (Update_nav_move.apply_move m Keymap.End)
    | Keymap.Input.Left -> step_lr (-1)
    | Keymap.Input.Right -> step_lr 1
    | Keymap.Input.Char "h" when Update_key_text.is_printable_key norm -> step_lr (-1)
    | Keymap.Input.Char "l" when Update_key_text.is_printable_key norm -> step_lr 1
    | Keymap.Input.Enter -> (
        match Config_store.begin_edit_keeper_selected ~lang:m.lang m.config with
        | Ok config -> Some ({ m with config }, [])
        | Error reason ->
            Some
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.literal reason) m
              , [] ))
    | Keymap.Input.Char " " when Update_key_text.is_printable_key norm -> (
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
