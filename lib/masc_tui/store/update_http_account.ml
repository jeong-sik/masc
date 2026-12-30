open Masc_tui_core
open Masc_tui_protocol

let on_runtime f (m : Model.t) = { m with runtime = f m.runtime }

let setup_login_forbidden session (err : Msg.http_error) =
  Rbac.is_allowed session Rbac.Manage_own_provider
  && match err with
     | Msg.Http_error { status; _ } -> Int.equal status 403
     | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false

(* A setup-login receipt counts only for the login it was read for. A status
   read must name the login now shown; a stream must belong to the latest
   start. Logins change within one epoch, so a reply for a login the user has
   since left would otherwise replace the current one. *)
let setup_login_reply_is_current (origin : Msg.setup_login_origin) runtime =
  match origin with
  | Msg.Login_stream { attempt } -> Runtime_accounts_store.is_current_setup_login_attempt ~attempt runtime
  | Msg.Login_status { login_id } -> Runtime_accounts_store.is_setup_login ~login_id runtime

let handle_ma_own_provider_forbidden ~now ~source ~context ~toast err
    (m : Model.t) =
  let detail =
    Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
  in
  let summary =
    Say.concat ~sep:": " [ context; Msg.http_error_summary err ]
  in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source
      ~summary ~detail ~status:Health.Resolved m.incidents
  in
  let account =
    Account_store.mark_own_provider_forbidden ~at:now ~reason:detail m.account
  in
  let m1 = { m with incidents; account } in
  let next =
    match toast with
    | Some (level, msg) -> Model.with_toast ~now ~level msg m1
    | None -> m1
  in
  (next, [])

let auth_whoami ~now
    (result : (Wire_common.auth_whoami, Msg.startup_probe_error) result) (m : Model.t) =
  match result with
  | Ok whoami ->
      let auth_methods = Rbac.auth_methods_of_session m.auth_session in
      let next_session =
        Rbac.Signed_in
          {
            principal = whoami.principal;
            role = whoami.role;
            binding = whoami.binding;
            auth_methods;
          }
      in
      Update_session.apply_auth_session_transition ~now ~next_session m
  | Error { error = Msg.Workspace_mismatch _ as err; _ } ->
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http
        ~context:(Say.make ~ko:"서버 신원 확인" ~en:"Server identity check")
        err m
  | Error
         ({ error = (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err; _ }
           as failure) -> (
      match Update_session.recover_server_starting ~now failure m with
      | Some recovery -> recovery
      | None ->
          let auth_methods = Rbac.auth_methods_of_session m.auth_session in
          let detail = Msg.http_error_detail err in
          let next_session, incidents =
            match err with
            | Msg.Http_error { status = 401; _ } ->
                ( Rbac.Signed_out { auth_methods; reason = Rbac.Signed_out (Some detail) }
                , m.incidents )
            | Msg.Http_error { status = 403; _ } ->
                ( Rbac.Signed_out { auth_methods; reason = Rbac.Forbidden_credential detail }
                , m.incidents )
            | Msg.Http_error _ | Msg.Decode_error _ | Msg.Transport _
            | Msg.Workspace_mismatch _ ->
                let summary =
                  Say.concat ~sep:": "
                    [ Say.make ~ko:"서버 신원 확인" ~en:"Server identity check"
                    ; Msg.http_error_summary err ]
                in
                let incidents, _ =
                  Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
                    ~source:Health.Source_client_http ~summary ~detail
                    ~status:Health.Resolved m.incidents
                in
                (Rbac.Auth_unavailable { reason = detail }, incidents)
          in
          Update_session.apply_auth_session_transition ~now ~next_session { m with incidents })

let auth_provider_accounts ~now
    (reply : int * (Wire_account.provider_accounts_snapshot, Msg.http_error) result) (m : Model.t) =
  match reply with
  | generation, Ok _ when generation <> m.account.provider_accounts_generation ->
      m, []
  | generation, Error err when generation <> m.account.provider_accounts_generation ->
      Update_reply_failure.stale_err_reply ~now
        ~source:(Health.Source_runtime "provider_accounts")
        ~ko:"내 계정 조회" ~en:"Your accounts fetch" err m
  | _, Ok snap ->
      ( {
          m with
          account = Account_store.apply_provider_accounts ~observed_at:now snap m.account;
        }
      , [] )
  | _, Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_accounts")
        ~context:(Say.make ~ko:"내 계정 조회" ~en:"Your accounts fetch")
        ~toast:
          (Some
             ( Model.Toast_warning
             , Say.make
                 ~ko:"내 계정을 읽을 권한이 없습니다 (HTTP 403) — read_state 스코프가 필요합니다"
                 ~en:"Your accounts cannot be read (HTTP 403) — PAT lacks read_state scope"
             ))
        err m
  | _, Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:(fun { settle_failed_read } m' ->
          {
            m' with
            account =
              {
                m'.account with
                provider_accounts =
                  settle_failed_read m'.account.provider_accounts;
              };
          })
        ~source:(Health.Source_runtime "provider_accounts")
        ~ko:"내 계정 조회" ~en:"Your accounts fetch" err m

let auth_integrations ~now
    (reply : int * (Wire_account.person_integrations_snapshot, Msg.http_error) result) (m : Model.t) =
  match reply with
  | generation, Ok _ when generation <> m.account.integrations_generation ->
      m, []
  | generation, Error err when generation <> m.account.integrations_generation ->
      Update_reply_failure.stale_err_reply ~now
        ~source:(Health.Source_runtime "integrations")
        ~ko:"연동 목록 조회" ~en:"Integrations fetch" err m
  | _, Ok snap ->
      ( {
          m with
          account = Account_store.apply_integrations ~observed_at:now snap m.account;
        }
      , [] )
  | _, Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "integrations")
        ~context:(Say.make ~ko:"연동 목록 조회" ~en:"Integrations fetch")
        ~toast:None err m
  | _, Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:(fun { settle_failed_read } m' ->
          {
            m' with
            account =
              {
                m'.account with
                integrations = settle_failed_read m'.account.integrations;
              };
          })
        ~source:(Health.Source_runtime "integrations")
        ~ko:"연동 목록 조회" ~en:"Integrations fetch" err m

let setup_account_verify ~now ~(request : Account_store.verification_request)
    (result : (Wire_account.account_verify_response, Msg.http_error) result) (m : Model.t) =
  (
  let account, decision =
    Account_store.finish_verification request (Result.to_option result) m.account in
  let m = if account == m.account then m else { m with account } in
  let refresh () =
    [ Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account };
      Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved } ]
  in
  match decision with
  | Account_store.Ignore ->
      (match result with
      | Ok _ -> m, []
      | Error err ->
          let provider_account_id = request.subject.provider_account_id in
          Update_reply_failure.stale_err_reply ~now
            ~source:(Health.Source_runtime "provider_verify")
            ~ko:("계정 검증: " ^ provider_account_id)
            ~en:("Check account: " ^ provider_account_id)
            err m)
  | Account_store.Refresh -> m, refresh ()
  | Account_store.Present ->
    let provider_account_id = request.subject.provider_account_id in
    match result with
    | Ok resp ->
        let module Check = Wire_account.Verification in
        let level, toast =
          match resp.outcome with
          | Check.Recorded _ ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 검증 완료 (%s)" provider_account_id resp.runtime_id)
                  ~en:(Printf.sprintf "Verified %s (%s)" provider_account_id resp.runtime_id) )
          | Check.Refused { code; message } ->
              let reason = Chat_secrets.scrub_secrets_in_text message |> Text_util.sanitize_single_line in
              let code = Check.code_name code in
              ( Model.Toast_warning
              , Say.make
                  ~ko:(Printf.sprintf "%s 검증 실패 · %s (%s)" provider_account_id reason code)
                  ~en:(Printf.sprintf "Check failed for %s · %s (%s)" provider_account_id reason code) )
        in
        Model.with_toast ~now ~level toast m, refresh ()
    | Error (Msg.Http_error { status = 403; _ } as err) ->
        handle_ma_own_provider_forbidden ~now
          ~source:(Health.Source_runtime "provider_verify")
          ~context:
            (Say.make
               ~ko:("계정 검증: " ^ provider_account_id)
               ~en:("Check account: " ^ provider_account_id))
          ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
          err m
    | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _
             | Msg.Workspace_mismatch _) as err) ->
        let next, cmds =
          Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "provider_verify")
            ~context:
              (Say.make
                 ~ko:("계정 검증: " ^ provider_account_id)
                 ~en:("Check account: " ^ provider_account_id))
            err m
        in
        (match err with
        | Msg.Workspace_mismatch _ -> (next, cmds)
        | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
            ( Model.with_toast ~now ~level:Model.Toast_error
                (Msg.http_error_summary err) next
            , cmds )))

let ma_setup_account_key_register ~now ~integration_id
    (result : (Wire_account.key_register_response, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok resp ->
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:
               (Printf.sprintf "API 키 계정 등록 완료: %s (%s)" integration_id
                  resp.provider_account_id)
             ~en:
               (Printf.sprintf "Key account registered: %s (%s)" integration_id
                  resp.provider_account_id))
          m
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_key")
        ~context:
          (Say.make
             ~ko:("API 키 등록: " ^ integration_id)
             ~en:("Register API key: " ^ integration_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "provider_key")
          ~context:
            (Say.make
               ~ko:("API 키 등록: " ^ integration_id)
               ~en:("Register API key: " ^ integration_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )

let ma_setup_account_key_replace ~now ~provider_account_id
    (result : (Wire_account.key_replace_response, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok resp ->
      let toast =
        if resp.old_keys_removed then
          Say.make
            ~ko:("API 키 교체 완료: " ^ resp.provider_account_id)
            ~en:("API key rotated: " ^ resp.provider_account_id)
        else
          Say.make
            ~ko:("API 키 교체 완료 (기존 키 정리 미완료): " ^ resp.provider_account_id)
            ~en:("API key rotated (old key cleanup incomplete): " ^ resp.provider_account_id)
      in
      let level =
        if resp.old_keys_removed then Model.Toast_success else Model.Toast_warning
      in
      let account = Account_store.invalidate_verification ~provider_account_id m.account in
      ( Model.with_toast ~now ~level toast { m with account }
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_key")
        ~context:
          (Say.make
             ~ko:("API 키 교체: " ^ provider_account_id)
             ~en:("Rotate API key: " ^ provider_account_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "provider_key")
          ~context:
            (Say.make
               ~ko:("API 키 교체: " ^ provider_account_id)
               ~en:("Rotate API key: " ^ provider_account_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )

let ma_setup_account_key_remove ~now ~provider_account_id
    (result : (Wire_account.key_remove_response, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok resp ->
      let account = Account_store.invalidate_verification ~provider_account_id m.account in
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:("API 키 계정 삭제됨: " ^ resp.provider_account_id)
             ~en:("Key account removed: " ^ resp.provider_account_id))
          { m with account }
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_key")
        ~context:
          (Say.make
             ~ko:("API 키 삭제: " ^ provider_account_id)
             ~en:("Remove API key: " ^ provider_account_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "provider_key")
          ~context:
            (Say.make
               ~ko:("API 키 삭제: " ^ provider_account_id)
               ~en:("Remove API key: " ^ provider_account_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )

let current_login ~login_id (m : Model.t) =
  Option.equal String.equal (Some login_id) (Runtime_accounts_store.active_setup_login_id m.runtime)

let input_form ~login_id ~modal_submission_id (m : Model.t) =
  match m.inline_modal with
  | Some modal when modal.submitting && Int.equal modal.submission_id modal_submission_id
      && Nav.equal_inline_action_kind modal.kind (Nav.Setup_login_input_form { login_id }) ->
      Some modal
  | Some _ | None -> None

let close_input ~login_id ~modal_submission_id m =
  if Option.is_some (input_form ~login_id ~modal_submission_id m) then
    Update_session.close_setup_login_input ~login_id m
  else m

let input_delivered ~login_id (m : Model.t) =
  if m.runtime.setup_login_stream_lost || not (current_login ~login_id m) then m
  else
    let next =
      match m.runtime.setup_login_pending_input with
      | Some modal_submission_id -> close_input ~login_id ~modal_submission_id m
      | None -> m
    in
    { next with runtime = { next.runtime with
        setup_login_input_ready = not next.runtime.setup_login_cancelling;
        setup_login_pending_input = None } }

let setup_login_input ~now ~login_id ~modal_submission_id
    (result : (unit, Msg.http_error) result) (m : Model.t) =
  (* Delivery can win the race with the HTTP reply. It may even have
     been followed by another submission on this same login. *)
  if not (current_login ~login_id m
          && Option.equal Int.equal m.runtime.setup_login_pending_input (Some modal_submission_id))
  then m, []
  else
    match result with
    | Ok () ->
        Notice.info ~now
          (Say.make ~ko:"입력을 접수했습니다. 프로그램에 전달 중입니다"
             ~en:"Input accepted. Waiting for delivery to the program.")
          (close_input ~login_id ~modal_submission_id m)
    | Error err ->
        match Msg.write_outcome err with
        | Write_unknown ->
            Notice.warn ~now
              (Say.make ~ko:"입력 접수 여부를 확인하지 못했습니다. 전달 결과를 기다립니다"
                 ~en:"Input unconfirmed. Waiting for the program to respond.") m
        | Write_refused ->
            let m =
              match input_form ~login_id ~modal_submission_id m with
              | None -> m
              | Some modal ->
                  { m with inline_modal = Some { modal with submitting = false } }
            in
            let runtime = { m.runtime with setup_login_pending_input = None } in
            let reason = Say.make ~ko:"로그인 입력이 거절됐습니다" ~en:"Login input refused" in
            let m = { m with runtime } in
            if setup_login_forbidden m.auth_session err then
              handle_ma_own_provider_forbidden ~now ~source:(Health.Source_runtime "setup_login")
                ~context:reason ~toast:(Some (Model.Toast_error, reason)) err m
            else Model.with_toast ~now ~level:Model.Toast_error reason m, []

let setup_login_cancel ~now ~login_id
    (result : (unit, Msg.http_error) result) (m : Model.t) =
  if not (current_login ~login_id m) then m, []
  else
    let observe level notice =
      let m = Update_session.close_setup_login_input ~login_id m in
      let runtime =
        { m.runtime with setup_login_cancelling = true; setup_login_input_ready = false;
                         setup_login_pending_input = None }
      in
      Model.with_toast ~now ~level notice { m with runtime },
      [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_setup_login_status { login_id } } ]
    in
    match result with
    | Ok () ->
        observe Model.Toast_info
          (Say.make ~ko:"취소 요청을 접수했습니다. 로그인 상태를 확인합니다"
             ~en:"Cancellation accepted. Checking the login status.")
    | Error err ->
        match Msg.write_outcome err with
        | Write_unknown ->
            observe Model.Toast_warning
              (Say.make ~ko:"취소 요청의 접수 여부를 확인하지 못했습니다. 로그인 상태를 확인합니다"
                 ~en:"Cancellation unconfirmed. Checking the login status.")
        | Write_refused ->
            let m = { m with runtime = { m.runtime with setup_login_cancelling = false } } in
            let context = Say.make ~ko:"로그인 취소" ~en:"Cancel login" in
            let source = Health.Source_runtime "setup_login" in
            let toast = Model.Toast_error, Msg.http_error_summary err in
            if setup_login_forbidden m.auth_session err then
              handle_ma_own_provider_forbidden ~now ~source ~context ~toast:(Some toast) err m
            else
              Update_reply_failure.err_reply ~now ~source ~ko:context.ko ~en:context.en
                ~fail:Fun.id err m

let setup_inventory ~now
    (result : (Wire_setup_inventory.setup_inventory, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok inv ->
      ( {
          m with
          runtime =
            Runtime_accounts_store.apply_setup_inventory ~observed_at:now inv m.runtime;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              setup_inventory =
                Update_reply_failure.settle_failed ~now ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.setup_inventory;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   { x with setup_inventory = settle_failed_read x.setup_inventory })))
            ~source:(Health.Source_runtime "setup_inventory")
            ~ko:"셋업 인벤토리 조회" ~en:"Setup inventory fetch" err m)

let setup_login_receipt ~now ~(origin : Msg.setup_login_origin)
    (result : (Wire_setup_login.setup_login_receipt, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok _ when not (setup_login_reply_is_current origin m.runtime) ->
      (m, [])
  | Error err when not (setup_login_reply_is_current origin m.runtime) ->
      Update_reply_failure.stale_err_reply ~now
        ~source:(Health.Source_runtime "setup_login")
        ~ko:"계정 로그인" ~en:"Account login" err m
  | Ok receipt when
      (match origin with
       | Login_stream _ -> false
       | Login_status { login_id } ->
           not (String.equal receipt.login_id login_id && current_login ~login_id m
                && Option.exists (fun original -> Wire_setup_login.same_login ~scope:Personal original receipt)
                     m.runtime.setup_login)) ->
      m, []
  | Ok receipt ->
      let runtime = Runtime_accounts_store.apply_setup_login_receipt receipt m.runtime in
      let login_status =
        Wire_setup_login.classify_setup_login_status receipt.status
      in
      let is_done, is_failed_or_cancelled =
        match login_status with
        | Wire_setup_login.Setup_login_complete -> (true, false)
        | Wire_setup_login.Setup_login_failed | Wire_setup_login.Setup_login_cancelled ->
            (false, true)
        | Wire_setup_login.Setup_login_pending | Wire_setup_login.Setup_login_other _ ->
            (false, false)
      in
      let is_terminal =
        Wire_setup_login.is_terminal_setup_login_status login_status
      in
      let level =
        if is_done then Model.Toast_success
        else if is_failed_or_cancelled then Model.Toast_error
        else Model.Toast_info
      in
      let m =
        if is_terminal then Update_session.close_setup_login_input ~login_id:receipt.login_id m else m
      in
      let detail =
        match receipt.account with
        | Some acc ->
            Printf.sprintf "%s [%s/%s] (%s)" receipt.integration_id
              receipt.status acc receipt.login_id
        | None ->
            Printf.sprintf "%s [%s] (%s)" receipt.integration_id receipt.status
              receipt.login_id
      in
      let next =
        { m with runtime }
        |> Model.with_toast ~now ~level
             (Say.make ~ko:("로그인 상태: " ^ detail) ~en:("Login: " ^ detail))
      in
      let refresh_cmds =
        if is_done then
          [
            Cmd.Http_get { epoch = m.epoch; req = Cmd.provider_accounts_read m.account };
            Cmd.Http_get { epoch = m.epoch; req = Cmd.integrations_read m.account };
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          ]
        else []
      in
      (next, refresh_cmds)
  (* A login refused with 403 means this person may not manage their own
     provider accounts. *)
  | Error err when setup_login_forbidden m.auth_session err ->
      let detail = Msg.http_error_detail err in
      let context = Say.make ~ko:"계정 로그인" ~en:"Account login" in
      let summary = Say.concat ~sep:": " [ context; Msg.http_error_summary err ] in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:(Health.Source_runtime "setup_login") ~summary ~detail
          ~status:Health.Resolved m.incidents
      in
      let account =
        Account_store.mark_own_provider_forbidden ~at:now ~reason:detail m.account
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) { m with incidents; account }
      , [] )
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "setup_login")
          ~context:(Say.make ~ko:"계정 로그인" ~en:"Account login")
          err m
      in
      (match err with
      | Msg.Workspace_mismatch _ -> (next, cmds)
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))

let setup_login_interrupted ~now ~attempt ~login_id
    ~(error : Msg.http_error) (m : Model.t) =
  let context = Say.make ~ko:"계정 로그인 스트림 중단" ~en:"Account login stream interrupted" in
  if not (Runtime_accounts_store.is_current_setup_login_attempt ~attempt m.runtime) then
    Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_runtime "setup_login")
      ~ko:context.ko ~en:context.en error m
  else
    let next = Update_session.close_setup_login_input ~login_id m in
    if not (current_login ~login_id m) then
      Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_runtime "setup_login")
        ~ko:context.ko ~en:context.en error next
    else
      (* The server may still have acted. A later status poll cannot
         restore this stream, so do not invite another write on it. *)
      let runtime = { next.runtime with
          setup_login_input_ready = false; setup_login_pending_input = None;
          setup_login_stream_lost = true } in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "setup_login")
          ~context error { next with runtime }
      in
      (match error with
      | Msg.Workspace_mismatch _ -> (next, cmds)
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make ~ko:"로그인 연결이 끊겼습니다. [L] 상태 확인 · [l] 새 로그인"
                 ~en:"Login disconnected. [L] Check status · [l] Start a new login") next
          , cmds @ [ Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_setup_login_status { login_id } } ] ))
