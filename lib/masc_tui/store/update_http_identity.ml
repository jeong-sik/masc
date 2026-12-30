open Masc_tui_core
open Masc_tui_protocol

let oauth_providers ~now
    (result : (Wire_keeper_oauth.oauth_providers_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok providers ->
      let next =
        {
          m with
          keeper_context =
            Keeper_context_store.apply_oauth_providers ~observed_at:now providers
              m.keeper_context;
        }
      in
      (* The provider list names rows on every Keeper's tab: the one on
         screen keeps its selection; another settles when its tab reads. *)
      ( (match Model.selected_keeper_name next with
        | Some name -> Update_nav_move_keepers.settle_identity_selection ~before:m next ~name
        | None -> next)
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:(fun { settle_failed_read } (m : Model.t) ->
          {
            m with
            keeper_context =
              {
                m.keeper_context with
                oauth_providers =
                  settle_failed_read m.keeper_context.oauth_providers;
              };
          })
        ~source:Health.Source_client_http ~ko:"OAuth 제공자 조회"
        ~en:"OAuth providers fetch" err m

let oauth_attached_tools ~now ~keeper
    (result : (Wire_keeper_oauth.oauth_attached_tools_snapshot,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok snap ->
      let next =
        {
          m with
          keeper_context =
            Keeper_context_store.apply_oauth_attached_tools ~observed_at:now
              ~keeper snap m.keeper_context;
        }
      in
      (Update_nav_move_keepers.settle_identity_selection ~before:m next ~name:keeper, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_oauth_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } (m : Model.t) ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with oauth_attached = settle_failed_read st.oauth_attached }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:Health.Source_client_http ~ko:"OAuth 도구 조회"
            ~en:"OAuth attached tools fetch" err m)

let oauth_attempt_status ~now ~keeper ~provider ~attempt_id
    (result : (Wire_keeper_oauth.oauth_attempt_status, Msg.http_error) result) (m : Model.t) =
  let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
  (match ks.oauth_pending_login with
  | Some { Keeper_context_store.login = Wire_keeper_oauth.Oauth_login_exchange ex; reads }
    when String.equal ex.provider provider && String.equal ex.attempt_id attempt_id ->
      let stop = Keeper_context_store.set_oauth_pending_login ~keeper None in
      (match result with
      | Ok status ->
          let settled = Keeper_context_store.is_oauth_attempt_settled status.kind in
          let changed =
            not (Option.fold ~none:false
                   ~some:(fun (prev : Wire_keeper_oauth.oauth_attempt_status) ->
                     String.equal prev.kind status.kind)
                   ks.oauth_attempt_status)
          in
          let keeper_context =
            Keeper_context_store.set_oauth_attempt_status ~keeper (Some status)
              m.keeper_context
          in
          (* Only an attempt awaiting consent gives seconds left; any
             other answer keeps the window's end already set. *)
          let keeper_context =
            if settled then stop keeper_context
            else
              match status.expires_in with
              | Some after_s ->
                  Keeper_context_store.arm_oauth_window_end ~now ~keeper ~after_s
                    keeper_context
              | None -> keeper_context
          in
          let next = { m with keeper_context } in
          let next =
            if not changed then next
            else Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("OAuth 상태: " ^ status.kind) ~en:("OAuth status: " ^ status.kind)) next
          in
          let cmds =
            match
              Wire_keeper_oauth.classify_oauth_attempt_kind status.kind
            with
            | Wire_keeper_oauth.Oauth_completed ->
                [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_oauth_attached_tools { keeper } } ]
            | Wire_keeper_oauth.Oauth_active
            | Wire_keeper_oauth.Oauth_settled_other
            | Wire_keeper_oauth.Oauth_other _ ->
                []
          in
          (next, cmds)
      | Error (Msg.Http_error { status = 401 | 403; _ } as err) ->
          let keeper_context =
            stop m.keeper_context
            |> Keeper_context_store.mark_oauth_denied ~at:now ~keeper
                 ~reason:(Msg.http_error_detail err)
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"OAuth 상태 확인 권한(CanAdmin) 필요"
                 ~en:"OAuth status requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
              | Msg.Decode_error _) as err) ->
          (* A refused or unknown attempt ends the login. A retryable
             failure keeps it pending and owes another read. *)
          let retry = Msg.http_error_retryable err in
          let keeper_context =
            if retry then Keeper_context_store.record_oauth_read_error ~now ~keeper m.keeper_context
            else stop m.keeper_context
          in
          (* The first failure in a row says so; its retries stay quiet. *)
          if retry && reads.failed_reads > 0 then ({ m with keeper_context }, [])
          else
            let next, cmds = Update_reply_failure.err_reply ~now ~fail:(fun m0 -> { m0 with keeper_context })
              ~source:Health.Source_client_http ~ko:"OAuth 로그인 상태 확인"
              ~en:"OAuth attempt status" err m in
            (Model.with_toast ~now ~level:Model.Toast_warning (Msg.http_error_summary err) next, cmds))
  | Some { Keeper_context_store.login = Wire_keeper_oauth.Oauth_login_exchange _ | Oauth_login_direct _; _ }
  | None ->
      (match result with
      | Ok _ -> (m, [])
      | Error err ->
          Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
            ~ko:"OAuth 로그인 상태 확인" ~en:"OAuth attempt status" err m))

let oauth_mutation ~now ~keeper ~(label : Say.t)
    (result : (Wire_keeper_oauth.detach_warning list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok warnings ->
      let describe = function
        | Wire_keeper_oauth.Disconnect_record_unconfirmed ->
            Say.make ~ko:"해제 기록 저장 미확인" ~en:"Disconnect record unconfirmed"
        | Registration_reset_unconfirmed ->
            Say.make ~ko:"서비스 등록 정보 초기화 미확인" ~en:"Registration reset unconfirmed"
        | Revocation_unconfirmed ->
            Say.make ~ko:"서비스 폐기 응답 확인 필요" ~en:"Check the provider revocation status"
      in
      let level, label = match warnings with
        | [] -> Model.Toast_success, label
        | _ :: _ -> Model.Toast_warning, Say.concat ~sep:" · " (label :: List.map describe warnings)
      in
      ( Model.with_toast ~now ~level label m
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_oauth_attached_tools { keeper } };
        ] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_oauth_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"OAuth 변경 권한(CanAdmin) 필요"
                 ~en:"OAuth update requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let context = Say.make ~ko:"OAuth 연결 변경" ~en:"Change OAuth attachment" in
          let next, cmds =
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context err m
          in
          match Msg.write_outcome err with
          | Msg.Write_refused ->
              Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds
          | Msg.Write_unknown ->
              let message = Say.make ~ko:"OAuth 변경 미확인 · 연결 목록을 다시 확인하세요."
                  ~en:"OAuth change unconfirmed. Check the attached services." in
              Model.with_toast ~now ~level:Model.Toast_warning message next,
              cmds @ [ Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_oauth_attached_tools { keeper } } ])

let oauth_login ~now ~keeper
    (result : (Wire_keeper_oauth.oauth_login_result, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok res ->
      let keeper_context =
        Keeper_context_store.set_oauth_pending_login ~keeper (Some res)
          m.keeper_context
      in
      let keeper_context =
        match res with
        | Wire_keeper_oauth.Oauth_login_exchange { expires_in = Some after_s; _ } ->
            Keeper_context_store.arm_oauth_window_end ~now ~keeper ~after_s keeper_context
        | Wire_keeper_oauth.Oauth_login_exchange { expires_in = None; _ }
        | Wire_keeper_oauth.Oauth_login_direct _ -> keeper_context
      in
      let m1 = { m with keeper_context } in
      let toast, extra =
        match res with
        | Wire_keeper_oauth.Oauth_login_exchange
            { authorize_url; provider_label; provider; attempt_id; _ } ->
            (* A change announced before this answer, such as another client
               taking over the login, named no attempt this TUI knew. *)
            let read_cmd =
              Cmd.Http_get
                { epoch = m.epoch; req = Cmd.Get_oauth_attempt_status { keeper; provider; attempt_id } }
            in
            ( Say.make
                ~ko:
                  (provider_label
                   ^ " 브라우저 인증 여는 중 · 결과는 바뀌면 자동 확인 ([y] 복사 · [L] 즉시 확인)")
                ~en:
                  (provider_label
                   ^ " opening browser auth · the result is read when it changes ([y] copy · [L] check now)")
            , Cmd.Open_external_url authorize_url
              :: Rbac_policy.filter_cmds m.auth_session [ read_cmd ] )
        | Wire_keeper_oauth.Oauth_login_direct { provider_label; message; _ } ->
            ( Say.make
                ~ko:(provider_label ^ ": " ^ message)
                ~en:(provider_label ^ ": " ^ message)
            , [
                Cmd.Http_get
                  {
                    epoch = m.epoch;
                    req = Cmd.Get_oauth_attached_tools { keeper };
                  };
              ] )
      in
      (Model.with_toast ~now ~level:Model.Toast_success toast m1, extra)
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_oauth_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"OAuth 로그인 권한(CanAdmin) 필요"
                 ~en:"OAuth login requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"OAuth 로그인 시작" ~en:"OAuth login start" err m)

let github_identity ~now ~keeper
    (result : (Wire_keeper_oauth.github_identity_observation,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok obs ->
      let keeper_context =
        Keeper_context_store.apply_github_identity ~observed_at:now ~keeper obs
          m.keeper_context
      in
      ({ m with keeper_context }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_github_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ({ m with keeper_context }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } (m : Model.t) ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with github_identity = settle_failed_read st.github_identity }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:Health.Source_client_http ~ko:"GitHub 아이덴티티 조회"
            ~en:"GitHub identity fetch" err m)

let github_token_save ~now ~keeper
    (result : (Wire_keeper_oauth.github_identity_observation,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok obs ->
      let keeper_context =
        Keeper_context_store.apply_github_identity ~observed_at:now ~keeper obs
          m.keeper_context
      in
      ( Model.with_toast ~now ~level:Model.Toast_success
          (Say.make ~ko:"GitHub 토큰이 저장되었습니다" ~en:"GitHub token saved")
          { m with keeper_context }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_github_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"GitHub 토큰 저장 권한(CanAdmin) 필요"
                 ~en:"GitHub token save requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"GitHub 토큰 저장" ~en:"GitHub token save" err m)
