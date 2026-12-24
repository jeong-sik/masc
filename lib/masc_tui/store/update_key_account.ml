open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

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
  | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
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
          ( { m with account = Operator_accounts.move ~delta:1 m }
          , [] )
    | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
        Some
          ( {
              m with
              account = Operator_accounts.move ~delta:(-1) m;
            }
          , [] )
    | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
        Some
          ( {
              m with
              account = Operator_accounts.move ~delta:(-100000) m;
            }
          , [] )
    | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
        Some
          ( {
              m with
              account = Operator_accounts.move ~delta:100000 m;
            }
          , [] )
    | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
        Some (Update_actions.execute_action ~now m Keymap.Open_help)
    | Keymap.Input.Char "o" when Update_key_text.is_printable_key norm ->
        Option.map start_operator_login (Operator_accounts.selected m)
    | Keymap.Input.Char "l" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               Update_nav.open_inline_modal m Nav.Ma_provider_login_form))
    | Keymap.Input.Char "K" when Update_key_text.is_printable_key norm ->
        Some
          (require_ma_own_provider (fun () ->
               Update_nav.open_inline_modal m Nav.Ma_provider_key_add_form))
    | Keymap.Input.Char "u" when Update_key_text.is_printable_key norm -> (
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
    | Keymap.Input.Char "d" when Update_key_text.is_printable_key norm -> (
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
    | Keymap.Input.Char "v" when Update_key_text.is_printable_key norm ->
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
    | Keymap.Input.Char "e" when Update_key_text.is_printable_key norm ->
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
    | Keymap.Input.Char "x" when Update_key_text.is_printable_key norm ->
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
    | Keymap.Input.Char "L" when Update_key_text.is_printable_key norm ->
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
