open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let dispatch_token_editor_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match Masc_tui_term.Text_cursor.edit_at_end_of_key norm with
  | Some edit ->
      ({ m with account = Account_store.edit_token_draft edit m.account }, [])
  | None -> (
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
      | Keymap.Input.Backspace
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
          | Some _ | None -> (m, [])))

let dispatch_account_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  if m.account.token_editor.active then
    Some (dispatch_token_editor_key ~now m norm)
  else
    let norm = Keymap.replay_ime_event norm in
    let is_clear_key =
      Update_key_text.is_printable_key norm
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
      let require_ma_own_provider f =
        match Rbac.decide m.auth_session Rbac.Manage_own_provider with
        | Rbac.Allowed -> f ()
        | Rbac.Denied reason ->
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Rbac.deny_reason_say reason) m
            , [] )
      in
      match norm.key with
      | Keymap.Input.Char "t" when Update_key_text.is_printable_key norm ->
          Some
            ({ m with account = Account_store.open_token_editor m.account }, [])
      | Keymap.Input.Char "c" when Update_key_text.is_printable_key norm ->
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
      | Keymap.Input.Char "f" when Update_key_text.is_printable_key norm ->
          Some (Update_session.revert_runtime_token_to_default ~now m)
      | Keymap.Input.Char "p" when Update_key_text.is_printable_key norm -> (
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
      | Keymap.Input.Char "r" when Update_key_text.is_printable_key norm ->
          Some (Update_actions.execute_action ~now m Keymap.Refresh)
    | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
        Some
          ({ m with account = Account_store.move_selection ~delta:1 m.account }, [])
    | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
        Some
          ({ m with account = Account_store.move_selection ~delta:(-1) m.account }, [])
    | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
        Some
          ( { m with
              account = Account_store.move_selection ~delta:(-Store_scroll.past_the_end) m.account }
          , [] )
    | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
        Some
          ( { m with
              account = Account_store.move_selection ~delta:Store_scroll.past_the_end m.account }
          , [] )
    | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
        Some (Update_actions.execute_action ~now m Keymap.Open_help)
    | Keymap.Input.Char "o" when Update_key_text.is_printable_key norm ->
        Option.map
          (fun url -> (m, [ Cmd.Open_external_url url ]))
          m.runtime.setup_login_auth_url
    | Keymap.Input.Char "l" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               Nav_forms.open_inline_modal m Nav.Ma_provider_login_form))
    | Keymap.Input.Char "K" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               Nav_forms.open_inline_modal m Nav.Ma_provider_key_add_form))
    | Keymap.Input.Char "u" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match Account_store.selected_provider_account m.account with
               | Some { provider_account_id; integration_id; kind = Wire_account.Provider_key _; _ } ->
                   Nav_forms.open_inline_modal m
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
                   , [] )))
    | Keymap.Input.Char "d" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match Account_store.selected_provider_account m.account with
               | Some { provider_account_id; integration_id; kind = Wire_account.Provider_key _; _ } ->
                   Nav_forms.open_inline_modal m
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
                   , [] )))
    | Keymap.Input.Char "v" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match Account_store.selected_provider_account m.account with
               | Some { provider_account_id; integration_id; _ } -> (
                   match
                     Account_check_form.to_choose
                       (Account_store.offer_of ~integration_id m.account)
                   with
                   | Ok (_ : Wire_account.person_model list) ->
                       Nav_forms.open_inline_modal m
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
    | Keymap.Input.Char "e" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match Runtime_accounts_store.active_setup_login_id m.runtime with
               | Some login_id ->
                   Nav_forms.open_inline_modal m
                     (Nav.Setup_login_input_form { login_id })
               | None ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make ~ko:"진행 중인 CLI 로그인 세션이 없습니다"
                          ~en:"No active CLI login session")
                       m
                   , [] )))
    | Keymap.Input.Char "x" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match Runtime_accounts_store.active_setup_login_id m.runtime with
               | Some login_id ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make
                          ~ko:("CLI 로그인 취소 중: " ^ login_id)
                          ~en:("Cancelling CLI login: " ^ login_id))
                       m
                   , [
                       Cmd.Http_post
                         {
                           epoch = m.epoch;
                           req = Cmd.Post_setup_login_cancel { login_id };
                         };
                     ] )
               | None ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make ~ko:"취소할 진행 중인 CLI 로그인이 없습니다"
                          ~en:"No active CLI login session to cancel")
                       m
                   , [] )))
    | Keymap.Input.Char "L" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               match Runtime_accounts_store.active_setup_login_id m.runtime with
               | Some login_id ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make
                          ~ko:("로그인 상태 조회 중: " ^ login_id)
                          ~en:("Polling login status: " ^ login_id))
                       m
                   , [
                       Cmd.Http_get
                         {
                           epoch = m.epoch;
                           req = Cmd.Get_setup_login_status { login_id };
                         };
                     ] )
               | None ->
                   ( Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make ~ko:"조회할 진행 중인 CLI 로그인이 없습니다"
                          ~en:"No active CLI login session to poll")
                       m
                   , [] )))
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
