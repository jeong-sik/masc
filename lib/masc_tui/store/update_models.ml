open Masc_tui_core
open Masc_tui_protocol

let source = Health.Source_runtime "models"
let with_models models (m : Model.t) = { m with runtime = { m.runtime with models } }

(* A client draws its questions for a screen this high, and the window shows
   the end of it. *)
let login_rows = 24

(* The gap before a line of the window, and one column after it. *)
let columns_beside_a_line = 3

(* No wider than the window, so that no line of the client is cut. *)
let login_columns (m : Model.t) =
  match Pane_layout.pane_rects m with
  | body :: _ -> body.w - columns_beside_a_line
  | [] -> m.viewport.cols

let command (m : Model.t) : Models_request.t -> Cmd.t =
  let epoch = m.epoch in
  let get req = Cmd.Http_get { epoch; req } in
  let post req = Cmd.Http_post { epoch; req } in
  let follow req = Cmd.Http_post_stream { epoch; req } in
  function
  | Settings Read -> get (Cmd.Get_model_settings m.runtime.models.settings_generation)
  | Read_key_settings { attempt; before } -> get (Cmd.Get_model_key_settings { attempt; before })
  | Settings (Write { expected_revision; changes }) ->
      post (Cmd.Post_models (Wire_models_write.prepare ~expected_revision changes))
  | Connections -> get Cmd.Get_model_connections
  | Ask { attempt; revision; steps } ->
      follow (Cmd.Stream_model_check { attempt; revision; steps })
  | Sign_in { attempt; into } ->
      let start : Wire_model_login.start =
        { into; rows = login_rows; columns = login_columns m }
      in
      follow (Cmd.Stream_model_login { attempt; start })
  | Hang_up -> Cmd.Hang_up_models
  | Write_to_login { attempt; login; sequence; input } ->
      post (Cmd.Post_model_login { attempt; login; request = Write { sequence; input } })
  | Look_up_login { attempt; started } -> get (Cmd.Get_model_login { attempt; started })
  | Stop_login { attempt; login } ->
      post (Cmd.Post_model_login { attempt; login; request = Stop })
  | Replace_key { attempt; account; key; revision } ->
      post (Cmd.Post_model_account_key { attempt; account; key; revision })
  | Remove_login { attempt; service; login } ->
      post (Cmd.Post_model_login_removal { attempt; service; login })
  | List_models request -> post (Cmd.Post_model_listing request)
  | Open_page page -> Cmd.Open_external_url page
  | Copy text -> Cmd.Copy_clipboard text

let act (models, requests) (m : Model.t) =
  let m = with_models models m in
  (m, List.map (command m) requests)

(* {1 Reading} *)

let read_when_shown (m : Model.t) =
  if Pane_focus.models_in_front m && Rbac_policy.can_fetch_get m.auth_session
       (Cmd.Get_model_settings m.runtime.models.settings_generation)
  then (m, [ command m (Settings Read) ])
  else (m, [])

let changed (m : Model.t) =
  read_when_shown (with_models (Models_store.invalidate m.runtime.models) m)

let reached_again (m : Model.t) =
  if Models_store.could_not_read m.runtime.models then changed m else (m, [])

let wake (m : Model.t) =
  match Models_store.due ~now:m.freshness.last_wall_unix m.runtime.models with
  | None -> (m, [])
  | Some models -> read_when_shown (with_models models m)

let observe ~after_key_save ~now settings (m : Model.t) =
  let before = m.runtime.models in
  let models, requests =
    Models_store.arrived ~after_key_save ~now:m.freshness.last_wall_unix
      ~observed_at:now settings before
  in
  let models, first = Models_connect_keys.at_the_first_read ~before settings models in
  act (models, requests @ first) m

let arrived ~now ~generation result (m : Model.t) =
  let models = m.runtime.models in
  if generation <> models.settings_generation then
    with_models (Models_store.discard_settings_reply ~generation models) m, []
  else
    match result with
    | Ok settings -> observe ~after_key_save:false ~now settings m
    | Error err ->
        let ko = "모델 설정 조회" and en = "Model settings fetch" in
        let failure = Msg.read_failure ~request:(Say.make ~ko ~en) ~at:now err in
        let fail (m : Model.t) =
          with_models (Models_store.failed failure m.runtime.models) m
        in
        Update_reply_failure.err_reply ~now ~source ~ko ~en ~fail err m

(* {1 Saving} *)

(* Whether the server may have done what it was asked although it did not say so.
   With a request that never reached it, or that it declined before looking at what
   was in it, it did nothing. *)
let may_be_done (err : Msg.http_error) =
  match err with
  | Workspace_mismatch _
  | Transport
      ( Connect_refused
      | Timeout_detail { phase = Timeout_connect | Timeout_connect_cooldown; _ } ) ->
      false
  | Transport
      ( Timeout
      | Timeout_detail { phase = Timeout_response | Timeout_stream_header | Timeout_stream_idle; _ }
      | Http_status _ | Stream_eof | Protocol_error _ | Other_io _ )
  | Decode_error _ ->
      true
  | Http_error { status; _ } ->
      status >= 500
      && Option.is_none (Msg.server_starting_of_error err)
      && not (Msg.is_authorization_zone_uncertain err)

let answered ~now result (m : Model.t) =
  match result with
  | Ok answer -> act (Models_store.answered (Ok answer) m.runtime.models) m
  | Error err ->
      let failure : Models_save.failure =
        { reason = Msg.http_error_reason err; may_be_saved = may_be_done err }
      in
      let models, requests =
        Models_store.answered (Error failure) m.runtime.models
      in
      let m, cmds =
        Update_reply_failure.err_reply ~now ~source ~ko:"모델 설정 저장"
          ~en:"Model settings save" ~fail:Fun.id err (with_models models m)
      in
      (m, cmds @ List.map (command m) requests)

(* {1 Connecting an account} *)

(* Puts what came of a request into the window that waits for it, and notes
   what went wrong. *)
let take ~now ~ko ~en (step : ('a, Say.t) result -> Models_joining.step) result
    (m : Model.t) =
  match result with
  | Ok answer -> act (step (Ok answer) m.runtime.models) m
  | Error err ->
      let reason =
        if Msg.is_runtime_account_changed err then
          Models_notice.account_changed m.runtime.models
        else Msg.http_error_reason err
      in
      let m, cmds = act (step (Error reason) m.runtime.models) m in
      let m, more = Update_reply_failure.err_reply ~now ~source ~ko ~en ~fail:Fun.id err m in
      (m, cmds @ more)

let connections ~now =
  take ~now ~ko:"연결할 계정 찾기" ~en:"Finding accounts to connect"
    Models_joining.connections

(* A passive read may already have been in flight during the save. Never
   let it release a key check or swallow the post-save observation. *)
let key_settings ~now ~attempt ~before result (m : Model.t) =
  let models = m.runtime.models in
  match models.key_revision_check with
  | Some (waiting, saved) when Int.equal attempt waiting ->
      let current (settings : Wire_models.t) =
        (String.equal settings.revision before || String.equal settings.revision saved)
        && match settings.file with
           | Running -> true
           | Unread { revision; _ } -> String.equal revision saved
           | Rejected _ | No_model_yet -> false
      in
      if not (Option.exists current (Observed.to_option models.settings)) then
        with_models (Models_joining.key_settings_failed models) m, []
      else
        (match result with
         | Error err ->
             let m = with_models (Models_joining.key_settings_failed models) m in
             Update_reply_failure.err_reply ~now ~source ~ko:"키 교체 후 설정 확인"
               ~en:"Reading settings after key replacement" ~fail:Fun.id err m
         | Ok settings ->
             let m, commands = observe ~after_key_save:true ~now settings m in
             let m, checks =
               act (Models_joining.key_settings_arrived settings m.runtime.models) m
             in
             m, commands @ checks)
  | None | Some _ -> m, []

let key_replaced ~now ~revision ~attempt
    (result : (Runtime_commit_wire.Credential.t, Msg.http_error) result) (m : Model.t) =
  let ko = "계정 키 교체" and en = "Replacing the key of an account" in
  let confirmed result = take ~now ~ko ~en (Models_joining.key_replaced ~attempt ~before:revision) result m in
  let check message =
    act (Models_joining.check_key_before_retry ~attempt message m.runtime.models) m
  in
  match result with
  | Ok saved ->
      (match saved.durability_unconfirmed, saved.lock_release_unconfirmed with
       | false, false ->
           confirmed (Ok (Runtime_commit_wire.config_source_revision_to_string saved.source_revision))
       | disk, lock ->
           let issues =
             (if disk then [ Say.make ~ko:"디스크 저장 미확인" ~en:"Durability unconfirmed" ] else [])
             @ (if lock then [ Say.make ~ko:"잠금 해제 미확인" ~en:"Lock release unconfirmed" ] else [])
           in
           check (Say.concat ~sep:" · "
             (Say.make ~ko:"키 설정 반영됨 · 계정 검사 전" ~en:"Key configured · account not checked"
              :: issues)))
  | Error err ->
      match Msg.write_outcome err with
      | Write_refused -> confirmed (Error err)
      | Write_unknown ->
          let message =
            Say.make ~ko:"키 교체 결과를 확인할 수 없습니다. 다시 입력하기 전에 계정을 확인하세요."
              ~en:"Key replacement unconfirmed. Check the account before entering the key again."
          in
          let m, reads = check message in
          let m, cmds =
            Update_incident.record_http_incident ~now ~source ~context:(Say.make ~ko ~en) err m
          in
          m, cmds @ reads

let login_took ~attempt ~login ~sequence result (m : Model.t) =
  let admission : Models_joining.admission =
    match result with
    | Ok () -> Admitted
    | Error err ->
        match Msg.write_outcome err with
        | Write_refused -> Declined
        | Write_unknown -> Unknown_admission
  in
  act (Models_joining.login_took ~attempt ~login ~sequence admission m.runtime.models) m

let login_stopped ~now ~attempt result (m : Model.t) =
  if not (Int.equal attempt m.runtime.models.numbered) then m, []
  else
    match result with
    | Ok () ->
        Notice.info ~now
          (Say.make ~ko:"로그인 취소 요청이 접수됐습니다. 종료 여부는 아직 확인되지 않았습니다."
             ~en:"Cancellation accepted. The login may still finish.") m
    | Error err ->
        match Msg.write_outcome err with
        | Write_refused ->
            Notice.warn ~now
              (Say.make ~ko:"로그인 취소 요청이 거절됐습니다. 계정 상태를 확인하세요."
                 ~en:"Cancellation was refused. Check the account status.") m
        | Write_unknown ->
            Notice.warn ~now
              (Say.make ~ko:"취소 요청의 접수 여부를 확인하지 못했습니다. 계정 상태를 확인하세요."
                 ~en:"Cancellation unconfirmed. Check the account status.") m

let login_known ~now ~attempt ~login =
  take ~now ~ko:"로그인 상태 확인" ~en:"Looking a login up"
    (Models_joining.login_known ~attempt ~login)

let login_removed ~now ~attempt (result : (Wire_model_kept_login.removed, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Error err when Msg.write_outcome err = Write_unknown ->
      let why =
        Say.make ~ko:"로그인 폴더의 삭제 여부를 확인하지 못했습니다. 목록을 다시 확인하세요."
          ~en:"Removal unconfirmed. Check the list of saved logins again."
      in
      act (Models_joining.login_removed ~attempt (Error why) m.runtime.models) m
  | Ok _ | Error _ ->
      take ~now ~ko:"남은 로그인 삭제" ~en:"Removing a login"
        (Models_joining.login_removed ~attempt) result m

let told ~now ~attempt (news : Msg.models_news) (m : Model.t) =
  match news with
  | Login_told told -> act (Models_joining.login_told ~attempt told m.runtime.models) m
  | Login_ended result ->
      take ~now ~ko:"계정 로그인" ~en:"Signing in to an account"
        (Models_joining.login_ended ~attempt) result m
  | Check_told event -> act (Models_joining.check_told ~attempt event m.runtime.models) m
  | Check_ended result ->
      let may_be_asked =
        match result with Ok () -> true | Error err -> may_be_done err
      in
      take ~now ~ko:"모델 연결 테스트" ~en:"Testing model connections"
        (Models_joining.check_ended ~attempt ~may_be_asked)
        result m

let listed ~now ~request result (m : Model.t) =
  match Models_store.over m.runtime.models with
  | Some (settings, Model choice) when Models_choice.awaits settings ~request choice ->
      take ~now ~ko:"서버의 모델 목록 묻기" ~en:"Asking a server for its models"
        (Models_joining.listed ~request) result m
  | Some
      ( _, (Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _
           | Get_in _ | Joining _ | Check _ | Disconnect _ | Remove_login _) )
  | None -> (m, [])

(* {1 The rest} *)

let in_workspace (identity : Wire_common.workspace_identity) (m : Model.t) =
  with_models (Models_store.in_workspace identity m.runtime.models) m

let lost (m : Model.t) =
  let reason = Say.make ~ko:"연결이 바뀌었습니다" ~en:"The connection changed" in
  with_models (Models_joining.lost ~reason m.runtime.models) m

(* {1 Keys} *)

(* The lines of the screen that are not the list: the summary above it, the
   blank line and the keys below. *)
let lines_around_the_list = 4

let page (m : Model.t) =
  match Pane_layout.pane_rects m with
  | body :: _ -> Int.max 1 (body.h - lines_around_the_list)
  | [] -> 1

let press event (m : Model.t) =
  if not (Pane_focus.models_takes_keys m) then None
  else
    Option.map
      (fun done_ -> act done_ m)
      (Models_keys.press ~page:(page m) event m.runtime.models)

type pasted = Not_here | Here of Model.t

let no_paste_now =
  Say.make ~ko:"지금은 붙여 넣을 수 없습니다. 칸이 열리면 다시 붙여 넣으세요."
    ~en:"Nothing can be pasted now. Paste it again when there is a field for it."

(* What is pasted while something is open over the list can be a key. It goes in
   there or nowhere: the message field would keep it and send it. *)
let paste text (m : Model.t) =
  let is_for_another_field = Drafts.is_focused m.drafts || m.nav.filter_focused in
  if is_for_another_field || not (Pane_focus.models_in_front m) then Not_here
  else
    match Models_keys.paste text m.runtime.models with
    | Nothing_open -> Not_here
    | Taken models when Pane_focus.models_takes_keys m -> Here (with_models models m)
    | Taken _ | Not_taken ->
        Here (with_models (Models_store.tell no_paste_now m.runtime.models) m)
