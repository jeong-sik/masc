open Masc_tui_core
open Masc_tui_protocol

let keeper_is_selected ~keeper_id (m : Model.t) =
  Option.equal String.equal
    (Personal_keepers_store.selected_keeper_id m.personal_keepers)
    (Some keeper_id)

let api_error_code_is target = function
  | Msg.Http_error { api_error = Some err; _ } ->
      Wire_common.equal_api_error_code err.Wire_common.code target
  | Msg.Http_error { api_error = None; _ }
  | Msg.Transport _
  | Msg.Workspace_mismatch _
  | Msg.Decode_error _ ->
      false

let handle_ma_own_keeper_forbidden ~now ~source ~context ~toast err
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
  let personal_keepers =
    Personal_keepers_store.mark_own_keeper_forbidden ~at:now ~reason:detail
      m.personal_keepers
  in
  let m1 = { m with incidents; personal_keepers } in
  let next =
    match toast with
    | Some (level, msg) -> Model.with_toast ~now ~level msg m1
    | None -> m1
  in
  (next, [])

let auth_keepers ~now
    (result : (Wire_personal_keepers.personal_keeper list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok rows ->
      let personal_keepers =
        Personal_keepers_store.apply_keepers ~observed_at:now rows
          m.personal_keepers
      in
      let next = { m with personal_keepers } in
      let follow_cmds =
        if
          Model.is_personal_keepers_mode next
          && Nav.equal_workspace next.nav.workspace Nav.Keepers
          && Option.is_none next.nav.overlay
        then View_fetches.fetches_for_current_view next
        else []
      in
      (next, follow_cmds)
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:(Say.make ~ko:"개인 Keeper 목록 조회" ~en:"Personal Keepers fetch")
        ~toast:
          (Some
             ( Model.Toast_warning
             , Say.make
                 ~ko:"개인 Keeper 관리 권한이 부족합니다 (HTTP 403 — PAT에 read_state, manage_own_keeper 권한 필요)"
                 ~en:"Personal keeper access denied (HTTP 403) — PAT needs read_state and manage_own_keeper scopes"
             ))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:(fun { settle_failed_read } m' ->
          {
            m' with
            personal_keepers =
              {
                m'.personal_keepers with
                keepers = settle_failed_read m'.personal_keepers.keepers;
              };
          })
        ~source:(Health.Source_runtime "personal_keepers")
        ~ko:"개인 Keeper 목록 조회" ~en:"Personal Keepers fetch" err m

(* A lost response can mean the Keeper already exists. Keep the original
   name and instructions for an exact retry. An older reply cannot settle
   a new submission, even when the person used the same name again. *)
let settle_creation ~modal_submission_id result (m : Model.t) =
  match m.inline_modal with
  | Some modal
    when modal.submitting && Int.equal modal.submission_id modal_submission_id
         && Nav.equal_inline_action_kind modal.kind Nav.Ma_keeper_create_form ->
      (match result with
      | Ok _ ->
          let nav =
            if Option.equal Nav.equal_overlay m.nav.overlay (Some (Nav.Inline_action modal.kind))
            then { m.nav with overlay = m.nav.return_overlay; return_overlay = None }
            else m.nav
          in
          { m with nav; inline_modal = None }
      | Error err ->
          let error = Some (Msg.http_error_detail err) in
          { m with inline_modal = Some { modal with submitting = false; error } })
  | Some _ | None -> m

let auth_keeper_create ~now ~keeper_id ~modal_submission_id
    (result : (Wire_personal_keepers.made_keeper, Msg.http_error) result) (m : Model.t) =
  let m = settle_creation ~modal_submission_id result m in
  match result with
  | Ok made ->
      let toast =
        match made.record with
        | Wire_personal_keepers.Record_made ->
            Say.make
              ~ko:("개인 Keeper 생성됨: " ^ made.keeper_id)
              ~en:("Personal keeper created: " ^ made.keeper_id)
        | Wire_personal_keepers.Record_existing ->
            Say.make
              ~ko:("이미 존재하는 개인 Keeper: " ^ made.keeper_id)
              ~en:("Personal keeper already exists: " ^ made.keeper_id)
      in
      let personal_keepers =
        Personal_keepers_store.select_keeper_by_id made.keeper_id
          m.personal_keepers
      in
      ( Model.with_toast ~now ~level:Model.Toast_success toast
          { m with personal_keepers }
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } ] )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:
          (Say.make
             ~ko:("개인 Keeper 생성: " ^ keeper_id)
             ~en:("Create personal keeper: " ^ keeper_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let next, cmds =
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 Keeper 생성: " ^ keeper_id)
               ~en:("Create personal keeper: " ^ keeper_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )

let auth_keeper_assign ~now ~keeper_id
    (result : (Wire_personal_keepers.assigned_keeper, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok assigned ->
      let toast =
        match assigned.record with
        | Wire_personal_keepers.Record_assigned ->
            Say.make
              ~ko:
                (Printf.sprintf "모델 연결됨: %s -> %s" assigned.keeper_id
                   assigned.runtime_id)
              ~en:
                (Printf.sprintf "Model connected: %s -> %s" assigned.keeper_id
                   assigned.runtime_id)
        | Wire_personal_keepers.Record_assign_existing ->
            Say.make
              ~ko:
                (Printf.sprintf "이미 연결된 모델: %s -> %s" assigned.keeper_id
                   assigned.runtime_id)
              ~en:
                (Printf.sprintf "Model already connected: %s -> %s"
                   assigned.keeper_id assigned.runtime_id)
      in
      let reload = keeper_is_selected ~keeper_id:assigned.keeper_id m in
      let personal_keepers =
        if reload then
          Personal_keepers_store.set_requested_conversation None m.personal_keepers
        else m.personal_keepers
      in
      let conv_cmds =
        if reload then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id = assigned.keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( Model.with_toast ~now ~level:Model.Toast_success toast
          { m with personal_keepers }
      , Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } :: conv_cmds )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:
          (Say.make
             ~ko:("모델 연결: " ^ keeper_id)
             ~en:("Connect model: " ^ keeper_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let next, cmds =
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("모델 연결: " ^ keeper_id)
               ~en:("Connect model: " ^ keeper_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )

let auth_keeper_conversation ~now ~keeper_id ~conversation_id
    (result : (Wire_personal_keepers.conversation_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      let matches_selection =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && Option.equal String.equal
             m.personal_keepers.requested_conversation_id conversation_id
      in
      if not matches_selection then (m, [])
      else
        let pk0 =
          Personal_keepers_store.apply_conversation ~observed_at:now ~keeper_id
            snap m.personal_keepers
        in
        let personal_keepers, followup_cmds =
          match conversation_id with
          | None -> (
              match
                Personal_keepers_store.fallback_history_conversation_id pk0
              with
              | Some hist_cid ->
                  ( Personal_keepers_store.set_requested_conversation
                      (Some hist_cid) pk0
                  , [
                      Cmd.Http_get
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Get_auth_keeper_conversation
                              { keeper_id; conversation_id = Some hist_cid };
                        };
                    ] )
              | None -> (pk0, []))
          | Some _ -> (pk0, [])
        in
        ({ m with personal_keepers }, followup_cmds)
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      let matches_selection =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && Option.equal String.equal
             m.personal_keepers.requested_conversation_id conversation_id
      in
      if not matches_selection then (m, [])
      else if Observed.is_value m.personal_keepers.keepers then
        let detail =
          Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        let summary =
          Say.concat ~sep:": "
            [
              Say.make
                ~ko:("개인 Keeper 대화 조회: " ^ keeper_id)
                ~en:("Personal conversation fetch: " ^ keeper_id);
              Msg.http_error_summary err;
            ]
        in
        let incidents, _ =
          Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
            ~source:(Health.Source_runtime "personal_keepers") ~summary ~detail
            ~status:Health.Resolved m.incidents
        in
        let personal_keepers =
          Personal_keepers_store.mark_conversation_forbidden ~at:now
            ~reason:detail m.personal_keepers
        in
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make
               ~ko:"대화 조회 권한 부족 (HTTP 403) — read_state 및 manage_own_keeper 스코프 필요"
               ~en:"Conversation read denied (HTTP 403) — requires read_state and manage_own_keeper")
            { m with incidents; personal_keepers }
        , [] )
      else
        handle_ma_own_keeper_forbidden ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 Keeper 대화 조회: " ^ keeper_id)
               ~en:("Personal conversation fetch: " ^ keeper_id))
          ~toast:None err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let matches_selection =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && Option.equal String.equal
             m.personal_keepers.requested_conversation_id conversation_id
      in
      if not matches_selection then
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~ko:("개인 Keeper 대화 조회: " ^ keeper_id)
          ~en:("Personal conversation fetch: " ^ keeper_id)
          err m
      else
        let conversation_gone =
          match (conversation_id, err) with
          | Some _, Msg.Http_error { status; _ } -> Int.equal status 404
          | Some _, (Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _)
          | None, _ ->
              false
        in
        (* Without a current conversation the next read would open the first
           one listed, which can be the one that is gone, so it waits for the
           operator. *)
        let current_is_listed =
          match Personal_keepers_store.listing_for_selected m.personal_keepers with
          | Some { current_id = Some _; _ } -> true
          | Some { current_id = None; _ } | None -> false
        in
        let failed, cmds =
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } m' ->
              (* Another keeper's or another conversation's cached snapshot is not
                 this read's value, so the failure settles as if the slot held
                 nothing. *)
              let held =
                match Observed.to_option m'.personal_keepers.conversation with
                | Some (ckid, _) when not (String.equal ckid keeper_id) ->
                    Observed.unreported
                | Some (_, snap)
                  when not
                         (match conversation_id with
                         | None ->
                             Option.equal String.equal snap.conversation_id
                               snap.current_conversation_id
                         | Some wanted ->
                             Option.equal String.equal snap.conversation_id
                               (Some wanted)) ->
                    Observed.unreported
                | Some _ | None -> m'.personal_keepers.conversation
              in
              let conversation = settle_failed_read held in
              {
                m' with
                personal_keepers = { m'.personal_keepers with conversation };
              })
            ~source:(Health.Source_runtime "personal_keepers")
            ~ko:("개인 Keeper 대화 조회: " ^ keeper_id)
            ~en:("Personal conversation fetch: " ^ keeper_id)
            err m
        in
        if not conversation_gone then (failed, cmds)
        else
          let next =
            Model.with_toast ~now ~level:Model.Toast_warning
              (if current_is_listed then
                 Say.make
                   ~ko:"그 대화가 서버에 없습니다 (HTTP 404). 현재 대화를 다시 읽습니다."
                   ~en:"That conversation is not on the server (HTTP 404). Reading the current one again."
               else
                 Say.make
                   ~ko:"그 대화가 서버에 없습니다 (HTTP 404). [r]로 목록을 다시 읽으세요."
                   ~en:"That conversation is not on the server (HTTP 404). Press [r] to read the list again.")
              {
                failed with
                personal_keepers =
                  Personal_keepers_store.set_requested_conversation None
                    failed.personal_keepers;
              }
          in
          ( next
          , if current_is_listed then
              cmds
              @ [
                  Cmd.Http_get
                    {
                      epoch = next.epoch;
                      req =
                        Cmd.Get_auth_keeper_conversation
                          { keeper_id; conversation_id = None };
                    };
                ]
            else cmds )

let auth_keeper_conversation_start ~now ~keeper_id
    (result : (Wire_personal_keepers.started_conversation, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok started ->
      let reload = keeper_is_selected ~keeper_id:started.keeper_id m in
      let personal_keepers =
        if reload then
          Personal_keepers_store.set_requested_conversation None m.personal_keepers
        else m.personal_keepers
      in
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:("새 대화 시작됨: " ^ started.conversation_id)
             ~en:("Started new conversation: " ^ started.conversation_id))
          { m with personal_keepers }
      in
      let refresh_cmds =
        if reload then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id = started.keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      (next, refresh_cmds)
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:
          (Say.make
             ~ko:("새 대화 시작: " ^ keeper_id)
             ~en:("Start new conversation: " ^ keeper_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let should_reload_conv =
        keeper_is_selected ~keeper_id m
        &&
        match err with
        | Msg.Decode_error _ -> true
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> false
      in
      let next0 =
        if should_reload_conv then
          {
            m with
            personal_keepers =
              Personal_keepers_store.set_requested_conversation None
                m.personal_keepers;
          }
        else m
      in
      let next, cmds =
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("새 대화 시작: " ^ keeper_id)
               ~en:("Start new conversation: " ^ keeper_id))
          err next0
      in
      let refresh_cmds =
        if should_reload_conv then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )

let auth_keeper_turn ~now ~keeper_id ~message
    (result : (Wire_personal_keepers.turn_answer, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok ans ->
      let personal_keepers =
        Personal_keepers_store.finish_turn_ok ~keeper_id ~message ans
          m.personal_keepers
      in
      let level, toast, refresh_cmds =
        match ans.recording with
        | Wire_personal_keepers.Turn_recorded { conversation_id; continued } ->
            let mode = if continued then "continued" else "new" in
            let reload_cmds =
              if keeper_is_selected ~keeper_id m then
                [
                  Cmd.Http_get
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Get_auth_keeper_conversation
                          { keeper_id; conversation_id = None };
                    };
                ]
              else []
            in
            ( Model.Toast_success
            , Say.make
                ~ko:
                  (Printf.sprintf "응답 완료 (%s · %s)" ans.model conversation_id)
                ~en:
                  (Printf.sprintf "Turn answered (%s · %s · %s)" ans.model
                     conversation_id mode)
            , reload_cmds )
        | Wire_personal_keepers.Turn_ephemeral ->
            ( Model.Toast_warning
            , Say.make
                ~ko:
                  (Printf.sprintf
                     "응답 수신됨 (%s · 기록되지 않음 / 일시 응답)" ans.model)
                ~en:
                  (Printf.sprintf
                     "Answer received (%s · unrecorded / ephemeral)" ans.model)
            , [] )
      in
      ( Model.with_toast ~now ~level toast { m with personal_keepers }
      , refresh_cmds )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      let detail =
        Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let personal_keepers =
        Personal_keepers_store.finish_turn_error ~keeper_id ~reason:detail
          m.personal_keepers
      in
      let m1 = { m with personal_keepers } in
      if
        api_error_code_is Wire_common.Turn_refused err
        || api_error_code_is Wire_common.Native_tools_refused err
      then (
        let next, cmds =
          Update_incident.record_http_incident ~now
            ~source:(Health.Source_runtime "personal_keepers")
            ~context:
              (Say.make
                 ~ko:("개인 Keeper 턴 전송: " ^ keeper_id)
                 ~en:("Personal keeper turn: " ^ keeper_id))
            err m1
        in
        ( Model.with_toast ~now ~level:Model.Toast_error
            (Msg.http_error_summary err) next
        , cmds ))
      else
        handle_ma_own_keeper_forbidden ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 Keeper 턴 전송: " ^ keeper_id)
               ~en:("Personal keeper turn: " ^ keeper_id))
          ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
          err m1
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let conversation_changed =
        match err with
        | Msg.Http_error { status = 409; _ } ->
            api_error_code_is Wire_common.Conversation_changed err
        | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _
        | Msg.Workspace_mismatch _ -> false
      in
      let conflict_notice =
        Say.make
          ~ko:"현재 대화가 바뀌어 초안을 저장했습니다. 대화를 확인한 뒤 [s]로 초안을 여세요."
          ~en:"The current conversation changed. Review it, then press [s] to reopen your saved draft."
      in
      let detail =
        if conversation_changed then Say.resolve m.lang conflict_notice
        else Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let should_reload_conv =
        keeper_is_selected ~keeper_id m
        && (match err with
           | Msg.Decode_error _ | Msg.Transport _ -> true
           | Msg.Http_error { status; _ }
             when status >= 500 || status = 409 || status = 429
                  || api_error_code_is Wire_common.Answer_unrecorded err ->
               true
           | Msg.Http_error _ | Msg.Workspace_mismatch _ -> false)
      in
      let personal_keepers =
        let pk0 =
          if conversation_changed then
            Personal_keepers_store.finish_turn_conflict ~keeper_id ~message
              ~reason:detail m.personal_keepers
          else
            Personal_keepers_store.finish_turn_error ~keeper_id ~reason:detail
              m.personal_keepers
        in
        if should_reload_conv then
          Personal_keepers_store.set_requested_conversation None pk0
        else pk0
      in
      let next, cmds =
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 Keeper 턴 전송: " ^ keeper_id)
               ~en:("Personal keeper turn: " ^ keeper_id))
          err { m with personal_keepers }
      in
      let refresh_cmds =
        if should_reload_conv then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( (if conversation_changed then
           Model.with_toast ~now ~level:Model.Toast_warning conflict_notice next
         else Model.with_toast ~now ~level:Model.Toast_error
             (Msg.http_error_summary err) next)
      , cmds @ refresh_cmds )

let auth_keeper_conversation_delete ~now ~keeper_id ~conversation_id
    (result : (Wire_personal_keepers.deleted_conversation, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok del ->
      let vendor_say =
        Wire_personal_keepers.vendor_copy_outcome_say del.vendor_copy
      in
      let notice =
        Printf.sprintf "%s · %s" del.conversation_id
          (Say.resolve m.lang vendor_say)
      in
      let reload = keeper_is_selected ~keeper_id m in
      let personal_keepers =
        let pk0 =
          m.personal_keepers
          |> Personal_keepers_store.disarm_delete
          |> Personal_keepers_store.finish_delete_in_flight
        in
        if reload then
          pk0
          |> Personal_keepers_store.set_delete_notice (Some notice)
          |> Personal_keepers_store.set_requested_conversation None
        else pk0
      in
      let level =
        match del.vendor_copy with
        | Wire_personal_keepers.Vendor_copy_may_remain -> Model.Toast_warning
        | Wire_personal_keepers.Vendor_copy_removed
        | Wire_personal_keepers.Vendor_copy_none ->
            Model.Toast_success
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "대화 삭제됨 (%s) · %s" del.conversation_id
               (Say.resolve Say.Lang_ko vendor_say))
          ~en:
            (Printf.sprintf "Conversation deleted (%s) · %s" del.conversation_id
               (Say.resolve Say.Lang_en vendor_say))
      in
      let refresh_cmds =
        if reload then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( Model.with_toast ~now ~level toast { m with personal_keepers }
      , refresh_cmds )
  | Error (Msg.Http_error { status = 503; _ } as err) when api_error_code_is Wire_common.Conversation_not_deleted err ->
      let notice =
        Say.resolve m.lang
          (Say.make
             ~ko:
               (Printf.sprintf
                  "삭제 실패 (%s · 503 conversation_not_deleted) · [d]로 재시도 가능"
                  conversation_id)
             ~en:
               (Printf.sprintf
                  "Deletion failed (%s · 503 conversation_not_deleted) · press [d] to retry"
                  conversation_id))
      in
      let reload = keeper_is_selected ~keeper_id m in
      let personal_keepers =
        let pk0 =
          m.personal_keepers
          |> Personal_keepers_store.disarm_delete
          |> Personal_keepers_store.finish_delete_in_flight
        in
        if reload then
          pk0
          |> Personal_keepers_store.set_delete_notice (Some notice)
          |> Personal_keepers_store.set_requested_conversation None
        else pk0
      in
      let next, cmds =
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("대화 삭제 실패: " ^ conversation_id)
               ~en:("Conversation delete failed: " ^ conversation_id))
          err { m with personal_keepers }
      in
      (* CRITICAL: reload WITHOUT conversation_id because a deletion-failed
         conversation returns 404 when queried directly by conversation_id. *)
      let reload_cmds =
        if reload then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:
               (Printf.sprintf
                  "대화 삭제 실패 (%s): 서버에서 삭제를 완료하지 못했습니다 — 목록 재조회 중"
                  conversation_id)
             ~en:
               (Printf.sprintf
                  "Conversation deletion failed (%s): reloading keeper conversations"
                  conversation_id))
          next
      , cmds @ reload_cmds )
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      let personal_keepers =
        m.personal_keepers
        |> Personal_keepers_store.disarm_delete
        |> Personal_keepers_store.finish_delete_in_flight
      in
      let m1 = { m with personal_keepers } in
      if api_error_code_is Wire_common.Deletion_refused err then (
        let next, cmds =
          Update_incident.record_http_incident ~now
            ~source:(Health.Source_runtime "personal_keepers")
            ~context:
              (Say.make
                 ~ko:("대화 삭제 거절: " ^ conversation_id)
                 ~en:("Conversation delete refused: " ^ conversation_id))
            err m1
        in
        ( Model.with_toast ~now ~level:Model.Toast_error
            (Msg.http_error_summary err) next
        , cmds ))
      else
        handle_ma_own_keeper_forbidden ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("대화 삭제: " ^ conversation_id)
               ~en:("Delete conversation: " ^ conversation_id))
          ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
          err m1
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) as err) ->
      let should_reload_conv =
        keeper_is_selected ~keeper_id m
        && (match err with
           | Msg.Decode_error _ | Msg.Transport _ -> true
           | Msg.Workspace_mismatch _ | Msg.Http_error _ -> false)
      in
      let personal_keepers =
        let pk0 =
          m.personal_keepers
          |> Personal_keepers_store.disarm_delete
          |> Personal_keepers_store.finish_delete_in_flight
        in
        if should_reload_conv then
          Personal_keepers_store.set_requested_conversation None pk0
        else pk0
      in
      let next, cmds =
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("대화 삭제: " ^ conversation_id)
               ~en:("Delete conversation: " ^ conversation_id))
          err { m with personal_keepers }
      in
      let refresh_cmds =
        if should_reload_conv then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
