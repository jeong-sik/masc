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
      | Keymap.Input.Function _ -> Update_key_dispatch.quit_only ~now m norm)

(* --- The person's token --- *)

(* The first press asks, and the second clears. *)
let clear_token ~now (m : Model.t) =
  if m.account.clear_token_armed then
    Update_session.apply_runtime_token_swap ~now ~token:None
      { m with account = Account_store.disarm_clear_token m.account }
  else
    Notice.warn ~now
      (Say.make ~ko:"한 번 더 [c]를 누르면 토큰을 해제합니다 (Esc 취소)"
         ~en:"Press [c] again to clear token (Esc to cancel)")
      { m with account = Account_store.arm_clear_token m.account }

let open_personal_keepers ~now (m : Model.t) =
  Update_actions.execute_action ~now
    {
      m with
      nav = { m.nav with overlay = None; return_overlay = None };
      fleet = Fleet_roster.set_fleet_mode Nav.Fleet_personal m.fleet;
    }
    (Keymap.Switch_workspace Nav.Keepers)

(* --- The person's accounts at providers --- *)

let select delta (m : Model.t) =
  ({ m with account = Account_store.move_selection ~delta m.account }, [])

let with_selected_account ~now ~none (m : Model.t) act =
  match Account_store.selected_provider_account m.account with
  | Some account -> act account
  | None -> Notice.warn ~now none m

(* An account is a key the person gave or a login. [open_form] is for a key. *)
let with_selected_key ~now ~is_a_login (m : Model.t) open_form =
  with_selected_account ~now
    ~none:(Say.make ~ko:"선택한 계정이 없습니다" ~en:"No account selected")
    m
    (fun (account : Wire_account.provider_account) ->
      match account.kind with
      | Wire_account.Provider_key _ ->
          Nav_forms.open_inline_modal m
            (open_form ~provider_account_id:account.provider_account_id
               ~integration_id:account.integration_id)
      | Wire_account.Provider_login -> Notice.warn ~now is_a_login m)

let replace_key ~now m =
  with_selected_key ~now
    ~is_a_login:
      (Say.make
         ~ko:"로그인 계정은 API 키 교체를 지원하지 않습니다 ([l] 재로그인)"
         ~en:"Login accounts cannot rotate API keys (use [l] to re-login)")
    m
    (fun ~provider_account_id ~integration_id ->
      Nav.Ma_provider_key_replace_form { provider_account_id; integration_id })

let remove_key ~now m =
  with_selected_key ~now
    ~is_a_login:
      (Say.make ~ko:"API 키 계정만 삭제할 수 있습니다"
         ~en:"Only API-key accounts can be removed here")
    m
    (fun ~provider_account_id ~integration_id ->
      Nav.Ma_provider_key_remove_confirm { provider_account_id; integration_id })

(* The form asks which model to check the account with, so it opens only when
   there is one to choose. *)
let check_account ~now (m : Model.t) =
  with_selected_account ~now
    ~none:
      (Say.make ~ko:"검증할 계정을 선택하세요" ~en:"Select an account to check")
    m
    (fun ({ provider_account_id; integration_id; _ } :
           Wire_account.provider_account) ->
      match
        Account_check_form.to_choose
          (Account_store.offer_of ~integration_id m.account)
      with
      | Ok (_ : Wire_account.person_model list) ->
          Nav_forms.open_inline_modal m
            (Nav.Ma_provider_verify_form { provider_account_id; integration_id })
      | Error why -> Notice.warn ~now why m)

(* --- A login that is under way in a provider's CLI --- *)

let with_active_login ~now ~none (m : Model.t) act =
  match Runtime_accounts_store.active_setup_login_id m.runtime with
  | Some login_id -> act login_id
  | None -> Notice.info ~now none m

let disconnected ~now m =
  Notice.warn ~now
    (Say.make ~ko:"로그인 연결이 끊겼습니다. [L] 상태 확인 · [l] 새 로그인"
       ~en:"Login disconnected. [L] Check status · [l] Start a new login") m

let answer_login ~now (m : Model.t) =
  with_active_login ~now
    ~none:
      (Say.make ~ko:"진행 중인 CLI 로그인 세션이 없습니다"
         ~en:"No active CLI login session")
    m
    (fun login_id ->
      if m.runtime.setup_login_stream_lost then disconnected ~now m
      else if Runtime_accounts_store.may_send_setup_login_input ~login_id m.runtime then
        Nav_forms.open_inline_modal m (Nav.Setup_login_input_form { login_id })
      else
        Notice.info ~now
          (Say.make ~ko:"이전 로그인 요청의 결과를 기다립니다"
             ~en:"Waiting for the previous login request") m)

let cancel_login ~now (m : Model.t) =
  with_active_login ~now
    ~none:
      (Say.make ~ko:"취소할 진행 중인 CLI 로그인이 없습니다"
         ~en:"No active CLI login session to cancel")
    m
    (fun login_id ->
      if m.runtime.setup_login_stream_lost && m.runtime.setup_login_cancelling then disconnected ~now m
      else if m.runtime.setup_login_cancelling then
        Notice.info ~now
          (Say.make ~ko:"로그인 취소 결과를 기다립니다"
             ~en:"Waiting for the result of the cancellation") m
      else
        let runtime = { m.runtime with setup_login_cancelling = true } in
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:"로그인 취소를 요청합니다" ~en:"Requesting login cancellation")
            { m with runtime }
        , [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_setup_login_cancel { login_id } } ] ))

let read_login ~now (m : Model.t) =
  with_active_login ~now
    ~none:
      (Say.make ~ko:"조회할 진행 중인 CLI 로그인이 없습니다"
         ~en:"No active CLI login session to poll")
    m
    (fun login_id ->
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
        ] ))

(* --- The keys --- *)

(* What changes the person's accounts at providers asks for the right to. *)
let account_letter ~now = function
  | "l" ->
      Some (fun m -> Nav_forms.open_inline_modal m Nav.Ma_provider_login_form)
  | "K" ->
      Some (fun m -> Nav_forms.open_inline_modal m Nav.Ma_provider_key_add_form)
  | "u" -> Some (replace_key ~now)
  | "d" -> Some (remove_key ~now)
  | "v" -> Some (check_account ~now)
  | "e" -> Some (answer_login ~now)
  | "x" -> Some (cancel_login ~now)
  | "L" -> Some (read_login ~now)
  | _ -> None

let dispatch_letter ~now (m : Model.t) = function
  | "t" ->
      Some ({ m with account = Account_store.open_token_editor m.account }, [])
  | "c" -> Some (clear_token ~now m)
  | "f" -> Some (Update_session.revert_runtime_token_to_default ~now m)
  | "p" ->
      Some
        (Notice.if_allowed ~now Rbac.Manage_own_keeper m
           (open_personal_keepers ~now))
  | "r" -> Some (Update_actions.execute_action ~now m Keymap.Refresh)
  | "?" -> Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | "j" -> Some (select 1 m)
  | "k" -> Some (select (-1) m)
  | "g" -> Some (select (-Store_scroll.past_the_end) m)
  | "G" -> Some (select Store_scroll.past_the_end m)
  | "o" ->
      Option.map
        (fun url -> Notice.if_allowed ~now Rbac.Manage_own_provider m
            (fun current -> (current, [ Cmd.Open_external_url url ])))
        (Runtime_accounts_store.setup_login_page m.runtime)
  | letter ->
      account_letter ~now letter
      |> Option.map (Notice.if_allowed ~now Rbac.Manage_own_provider m)

let dispatch_account_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  if m.account.token_editor.active then
    Some (dispatch_token_editor_key ~now m norm)
  else
    let norm = Keymap.replay_ime_event norm in
    match norm.key with
    | Keymap.Input.Char letter when Update_key_text.is_printable_key norm ->
        dispatch_letter ~now m letter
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
