open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let execute_post t ~epoch req =
  let path = Cmd.post_request_path req in
  let body = Cmd.post_request_body req in
  let wait = Cmd.wait_for_post req in
  let post_and_decode t ~path ~body ~decode =
    Executor_http.post_and_decode ~wait t ~path ~body ~decode
  in
  let post_mcp_and_decode t ~method_ ~tool_name ~path ~body ~decode =
    Executor_http.post_mcp_and_decode ~wait t ~method_ ~tool_name ~path ~body ~decode
  in
  let post_ack t ~path ~body = Executor_http.post_ack ~wait t ~path ~body in
  let post_mcp_ack tool_name ~label ~modal =
    let answer =
      post_mcp_and_decode t ~method_:"tools/call" ~tool_name:(Some tool_name)
        ~path ~body ~decode:Wire_goals.decode_mcp_tool_call_ack
    in
    let acknowledged result =
      Msg.Reply_action_ack
        { label; ack_scope = Msg.Ack_close_modal_and_refresh; for_modal = Some modal; result }
    in
    Some (match answer with
      | Ok Wire_goals.Accepted -> acknowledged (Ok ())
      | Ok (Wire_goals.Refused reason) -> Msg.Reply_mcp_action_refused { modal; reason }
      | Error err -> acknowledged (Error err))
  in
  Executor_state.fork_safe t (fun () ->
      let reply_opt =
        match req with
        | Cmd.Post_ask_answer { keeper; ask_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_work_mutation
                 {
                   label = Say.make ~ko:"질문 응답 완료" ~en:"Ask answered";
                   attention_id = Some ("ask:" ^ ask_id);
                   decision_kind = Some Work_store.Decision_ask_answered;
                   target_id = Some ask_id;
                   keeper = Some keeper;
                   result;
                 })
        | Cmd.Post_tool_approval { keeper; approval_id; decision; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_approvals.decode_tool_approval_outcome
            in
            Some
              (Msg.Reply_tool_approval
                 {
                   keeper;
                   approval_id;
                   attention_id = "tool:" ^ approval_id;
                   decision;
                   result;
                 })
        | Cmd.Post_gate_resolution { id; approved; _ } ->
            let result = post_ack t ~path ~body in
            let label, decision_kind =
              if approved then
                ( Say.make ~ko:"게이트 승인됨" ~en:"Gate approved"
                , Work_store.Decision_gate_approved )
              else
                ( Say.make ~ko:"게이트 거절됨" ~en:"Gate rejected"
                , Work_store.Decision_gate_rejected )
            in
            Some
              (Msg.Reply_work_mutation
                 {
                   label;
                   attention_id = Some ("gate:" ^ id);
                   decision_kind = Some decision_kind;
                   target_id = Some id;
                   keeper = None;
                   result;
                 })
        | Cmd.Post_goal_transition { goal_id; action; _ } ->
            let result = post_ack t ~path ~body in
            let ack_scope, for_modal =
              match action with
              | Wire_goals.Drop ->
                  ( Msg.Ack_close_modal_and_refresh
                  , Some (Nav.Goal_drop goal_id) )
              | Wire_goals.Request_complete
              | Wire_goals.Pause
              | Wire_goals.Resume
              | Wire_goals.Block
              | Wire_goals.Unblock
              | Wire_goals.Reopen ->
                  (Msg.Ack_refresh_view, None)
            in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"목표 상태 변경됨" ~en:"Goal transitioned";
                   ack_scope;
                   for_modal;
                   result;
                 })
        | Cmd.Post_goal_confirmation confirm ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_work_mutation
                 {
                   label = Say.make ~ko:"목표 완료 확정됨" ~en:"Goal confirmed";
                   attention_id = Some ("goal:" ^ confirm.goal_id);
                   decision_kind = Some Work_store.Decision_goal_confirmed;
                   target_id = Some confirm.goal_id;
                   keeper = None;
                   result;
                 })
        | Cmd.Post_verification_verdict { verification_id; verdict; _ } ->
            let result = post_ack t ~path ~body in
            let label, decision_kind =
              match verdict with
              | Wire_verification.Verdict_approve ->
                  ( Say.make ~ko:"검증 승인됨" ~en:"Verification approved"
                  , Work_store.Decision_verification_approved )
              | Wire_verification.Verdict_reject _ ->
                  ( Say.make ~ko:"검증 반려됨" ~en:"Verification rejected"
                  , Work_store.Decision_verification_rejected )
            in
            Some
              (Msg.Reply_work_mutation
                 {
                   label;
                   attention_id = None;
                   decision_kind = Some decision_kind;
                   target_id = Some verification_id;
                   keeper = None;
                   result;
                 })
        | Cmd.Post_memory_scene (request, _) ->
            Some (Msg.Reply_memory_scene
              (request, post_and_decode t ~path ~body ~decode:Wire_wardrobe.decode_scene))
        | Cmd.Post_keeper_personal_memory_retraction request ->
            let answer =
              Personal_memory_requests.personal_memory_retraction ~wait t ~path ~body request
            in
            Some (Msg.Reply_personal_memory_retraction { request; answer })
        | Cmd.Post_memory_act { keeper; _ } ->
            let ep = Atomic.get t.Executor_state.endpoint in
            let body_str = Yojson.Safe.to_string body in
            let result =
              match Executor_http.post_raw_for ~wait t ~body:body_str ep ~path with
              | Ok raw ->
                  Executor_http.decode_raw_json t
                    ~decode:
                      (Wire_world_memory.decode_memory_act_answer ~status_code:200)
                    raw
              | Error (Http_client.Http_error { status; body = err_body; _ } as err)
                -> (
                  match
                    Executor_http.decode_raw_json t
                      ~decode:
                        (Wire_world_memory.decode_memory_act_answer
                           ~status_code:status)
                      err_body
                  with
                  | Ok ans -> Ok ans
                  | Error _ -> Error (Executor_http.msg_error_of_http err))
              | Error
                  (( Http_client.Transport _
                   | Http_client.Workspace_mismatch _
                   | Http_client.Decode_error _ ) as err) ->
                  Error (Executor_http.msg_error_of_http err)
            in
            Some (Msg.Reply_memory_act { keeper; result })
        | Cmd.Post_runtime_assignment { keeper_name; runtime_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_runtime_assignment { keeper_name; runtime_id; result })
        | Cmd.Post_runtime_default_route { runtime_id } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_runtime_routing { runtime_id; result })
        | Cmd.Post_runtime_lane_create { lane_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_runtime_lane_mutation
                 { lane_id; operation = `Create; result })
        | Cmd.Post_runtime_lane_update { lane_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_runtime_lane_mutation
                 { lane_id; operation = `Update; result })
        | Cmd.Post_runtime_lane_delete { lane_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_runtime_lane_mutation
                 { lane_id; operation = `Delete; result })
        | Cmd.Post_setup_account_key { integration_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_setup_account_key { integration_id; result })
        | Cmd.Post_setup_account_removal_preview { request_id; scope_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_account_removal_preview
            in
            Some (Msg.Reply_setup_account_removal_preview { request_id; scope_id; result })
        | Cmd.Post_setup_account_remove { request_id; scope_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_setup_account_remove { request_id; scope_id; result })
        | Cmd.Post_ma_setup_account_key { integration_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_account.decode_key_register_response
            in
            Some
              (Msg.Reply_ma_setup_account_key_register
                 { integration_id; result })
        | Cmd.Post_setup_account_verify request ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_account.decode_account_verify_response
            in
            Some
              (Msg.Reply_setup_account_verify { request; result })
        | Cmd.Post_setup_login_cancel { owner; login_id } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_setup_login_cancel { owner; login_id; result })
        | Cmd.Post_auth_keeper_create { keeper_id } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:
                  (Wire_personal_keepers.decode_made_keeper
                     ~expected_keeper_id:keeper_id)
            in
            Some (Msg.Reply_auth_keeper_create { keeper_id; result })
        | Cmd.Post_auth_keeper_assign { keeper_id; runtime_id } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:
                  (Wire_personal_keepers.decode_assigned_keeper
                     ~expected_keeper_id:keeper_id
                     ~expected_runtime_id:runtime_id)
            in
            Some
              (Msg.Reply_auth_keeper_assign { keeper_id; runtime_id; result })
        | Cmd.Post_auth_keeper_conversation_start { keeper_id } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:
                  (Wire_personal_keepers.decode_started_conversation
                     ~expected_keeper_id:keeper_id)
            in
            Some
              (Msg.Reply_auth_keeper_conversation_start { keeper_id; result })
        | Cmd.Post_auth_keeper_turn { keeper_id; message; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:
                  (Wire_personal_keepers.decode_turn_answer
                     ~expected_keeper_id:keeper_id)
            in
            Some (Msg.Reply_auth_keeper_turn { keeper_id; message; result })
        | Cmd.Post_setup_login_start { owner; attempt; _ } ->
            let ep = Atomic.get t.Executor_state.endpoint in
            let body_str = Yojson.Safe.to_string body in
            let publish result =
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Http_reply
                   {
                     epoch;
                     reply =
                       Msg.Reply_setup_login_receipt
                         { owner; origin = Msg.Login_stream { attempt }; result };
                   })
            in
            let on_output ~text ~auth_url ~device_code =
              Ui_bus.publish_stream t.Executor_state.bus
                (Msg.Setup_login_output { epoch; attempt; text; auth_url; device_code })
            in
            let on_input_ready ~login_id =
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Setup_login_input_ready { epoch; attempt; login_id })
            in
            let on_interrupted ~login_id error =
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Http_reply
                   { epoch; reply = Msg.Reply_setup_login_interrupted { attempt; login_id; error } })
            in
            Cmd_streams.run_setup_login_stream ~on_output ~on_input_ready ~on_interrupted ~publish
              ~stream:(fun ~on_chunk ->
                Http_client.post_stream ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                  ~content_type:"application/json" ~body:body_str
                  ~on_response:(fun ~status:_ ~headers:_ -> ())
                  ~on_chunk ep ~path
                |> Result.map_error Executor_http.msg_error_of_http) ();
            None
        | Cmd.Post_setup_login_input { login_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make ~ko:"로그인 입력 전송됨"
                       ~en:"Login input submitted";
                   ack_scope = Msg.Ack_close_modal;
                   for_modal = Some (Nav.Setup_login_input_form { login_id });
                   result;
                 })
        | Cmd.Post_sandbox_probe _ ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make ~ko:"샌드박스 프로브 요청됨"
                       ~en:"Sandbox probe requested";
                   ack_scope = Msg.Ack_refresh_view;
                   for_modal = None;
                   result;
                 })
        | Cmd.Post_config_patch patch_req ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_config.decode_patch_response
            in
            Some
              (Msg.Reply_config_patch
                 { target = patch_req.target; dry_run = patch_req.dry_run; result })
        | Cmd.Post_tui_preference _ ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"TUI 설정 저장됨" ~en:"Preferences saved";
                   ack_scope = Msg.Ack_toast_only;
                   for_modal = None;
                   result;
                 })
        | Cmd.Post_keeper_turn_interrupt { keeper; target } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_fleet.decode_turn_interrupt_response
            in
            Ui_bus.publish_stream_receipt t.Executor_state.bus
              (Msg.Http_reply
                 { epoch; reply = Msg.Reply_turn_interrupt { keeper; target; result } });
            None
        | Cmd.Post_board_create { modal_submission_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_board_create { modal_submission_id; result })
        | Cmd.Post_board_comment { post_id; modal_submission_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_board_comment { post_id; modal_submission_id; result })
        | Cmd.Post_board_vote { post_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_board_vote { post_id; result })
        | Cmd.Post_board_comment_vote { post_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_board_vote { post_id; result })
        | Cmd.Post_artifact_check { id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_artifacts.decode_artifact_check_reply
            in
            Some (Msg.Reply_artifact_check { id; result })
        | Cmd.Post_artifact_share { id; _ } ->
            let ep = Atomic.get t.Executor_state.endpoint in
            let body_str = Yojson.Safe.to_string body in
            let result =
              match Executor_http.post_raw_for ~wait t ~body:body_str ep ~path with
              | Ok raw ->
                  Executor_http.decode_raw_json t
                    ~decode:Wire_artifacts.decode_artifact_share_response raw
              | Error
                  (Http_client.Http_error { status = 409; body = err_body; _ } as
                   err) -> (
                  match
                    Executor_http.decode_raw_json t
                      ~decode:Wire_artifacts.decode_artifact_share_response
                      err_body
                  with
                  | Ok ans -> Ok ans
                  | Error _ -> Error (Executor_http.msg_error_of_http err))
              | Error
                  (( Http_client.Http_error _
                   | Http_client.Transport _
                   | Http_client.Workspace_mismatch _
                   | Http_client.Decode_error _ ) as err) ->
                  Error (Executor_http.msg_error_of_http err)
            in
            Some (Msg.Reply_artifact_share { id; result })
        | Cmd.Post_schedule_create _ ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"일정 생성 완료" ~en:"Schedule created";
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal = Some Nav.Schedule_form;
                   result;
                 })
        | Cmd.Post_connector_bind _ ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"커넥터 연결 완료" ~en:"Connector bound";
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal = Some Nav.Connector_form;
                   result;
                 })
        | Cmd.Post_connector_unbind _ ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"커넥터 바인딩 해제됨" ~en:"Connector unbound";
                   ack_scope = Msg.Ack_refresh_view;
                   for_modal = None;
                   result;
                 })
        | Cmd.Post_repo_add _ ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"저장소 추가 완료" ~en:"Repository added";
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal = Some Nav.Repo_add_form;
                   result;
                 })
        | Cmd.Post_task_cancel { task_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label = Say.make ~ko:"작업 취소 완료" ~en:"Task cancelled";
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal = Some (Nav.Task_cancel task_id);
                   result;
                 })
        | Cmd.Post_harness_overrule { notes_hash; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make ~ko:"판정 재정의 전송됨"
                       ~en:"Harness overrule submitted";
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal = Some (Nav.Harness_overrule notes_hash);
                   result;
                 })
        | Cmd.Post_browser_tabs { client_id } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_browser_tabs_response
            in
            Some (Msg.Reply_browser_tabs { client_id; result })
        | Cmd.Post_oauth_login { keeper; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_keeper_oauth.decode_oauth_login_result
            in
            Some (Msg.Reply_oauth_login { keeper; result })
        | Cmd.Post_oauth_identity_refresh { keeper; provider; account } ->
            let result = post_ack t ~path ~body in
            let target = Wire_keeper_oauth.account_scoped ~provider ~account in
            Some
              (Msg.Reply_oauth_mutation
                 {
                   keeper;
                   label =
                     Say.make ~ko:("OAuth 도구 새로고침 완료: " ^ target)
                       ~en:("OAuth tools refreshed: " ^ target);
                   result;
                 })
        | Cmd.Post_oauth_identity_switch { keeper; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_oauth_mutation
                 {
                   keeper;
                   label =
                     Say.make ~ko:"OAuth 공급자 상태 전환됨"
                       ~en:"OAuth provider toggled";
                   result;
                 })
        | Cmd.Post_oauth_disconnect { keeper; provider; account } ->
            let result = post_ack t ~path ~body in
            let target = Wire_keeper_oauth.account_scoped ~provider ~account in
            Some
              (Msg.Reply_oauth_mutation
                 {
                   keeper;
                   label =
                     Say.make ~ko:("OAuth 연결 해제됨: " ^ target)
                       ~en:("OAuth disconnected: " ^ target);
                   result;
                 })
        | Cmd.Post_github_token { keeper; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_keeper_oauth.decode_github_identity
            in
            Some (Msg.Reply_github_token_save { keeper; result })
        | Cmd.Post_task_create _ ->
            post_mcp_ack "masc_add_task"
              ~label:(Say.make ~ko:"작업 생성 완료" ~en:"Task created") ~modal:Nav.Task_create_form
        | Cmd.Post_task_transition { task_id; _ } ->
            post_mcp_ack "masc_transition"
              ~label:(Say.make ~ko:"작업 상태 전환 완료" ~en:"Task transitioned")
              ~modal:(Nav.Task_transition_form { task_id })
        | Cmd.Post_task_link_goal { task_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make ~ko:"작업-목표 연결 완료"
                       ~en:"Task linked to goal";
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal = Some (Nav.Task_link_goal { task_id });
                   result;
                 })
        | Cmd.Post_goal_upsert { id; _ } ->
            let label =
              match id with
              | Some _ -> Say.make ~ko:"목표 수정 완료" ~en:"Goal updated"
              | None -> Say.make ~ko:"목표 생성 완료" ~en:"Goal created"
            in
            post_mcp_ack "masc_goal_upsert" ~label ~modal:(Nav.Goal_upsert_form id)
        | Cmd.Post_board_pin { pinned; _ } ->
            let result = post_ack t ~path ~body in
            let label =
              if pinned then Say.make ~ko:"게시글 고정됨" ~en:"Post pinned"
              else Say.make ~ko:"게시글 고정 해제됨" ~en:"Post unpinned"
            in
            Some
              (Msg.Reply_action_ack
                 {
                   label;
                   ack_scope = Msg.Ack_refresh_view;
                   for_modal = None;
                   result;
                 })
        | Cmd.Post_board_delete { post_id; modal_submission_id } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_board_delete { post_id; modal_submission_id; result })
        | Cmd.Post_keeper_lifecycle
            { keeper; op; req_seq; modal_submission_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_fleet.decode_keeper_lifecycle_reply
            in
            Some
              (Msg.Reply_keeper_lifecycle
                 { keeper; op; req_seq; modal_submission_id; result })
        | Cmd.Post_keeper_purge { keeper; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_keeper_purge { keeper; result })
        | Cmd.Post_lane_addon_attach { from_modal; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make ~ko:"애드온 연결(Attach) 요청 완료"
                       ~en:"Lane addon attached";
                   ack_scope = (if from_modal then Msg.Ack_close_modal_and_refresh else Msg.Ack_refresh_view);
                   for_modal = (if from_modal then Some Nav.Addon_attach_form else None);
                   result;
                 })
        | Cmd.Post_lane_addon_detach { instance_id } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make
                       ~ko:("애드온 분리 완료: " ^ instance_id)
                       ~en:("Lane addon detached: " ^ instance_id);
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal =
                     Some (Nav.Addon_detach_confirm { instance_id; title = "" });
                   result;
                 })
        | Cmd.Post_lane_addon_action { instance_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_action_ack
                 {
                   label =
                     Say.make
                       ~ko:("애드온 액션 호출됨: " ^ instance_id)
                       ~en:("Lane addon action queued: " ^ instance_id);
                   ack_scope = Msg.Ack_close_modal_and_refresh;
                   for_modal =
                     Some
                       (Nav.Addon_invoke_action
                          { instance_id; action_names = [] });
                   result;
                 })
        | Cmd.Post_lane_addon_ask_answer { declaration_id; ask_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_lane_addon_ask_answer { declaration_id; ask_id; result })
        | Cmd.Post_keeper_control_lifecycle { keeper; action; _ } ->
            let result = post_ack t ~path ~body in
            let label =
              match action with
              | `Boot ->
                  Say.make ~ko:("키퍼 부팅 요청 완료: " ^ keeper)
                    ~en:("Keeper boot applied: " ^ keeper)
              | `Up ->
                  Say.make ~ko:("키퍼 시작(up) 완료: " ^ keeper)
                    ~en:("Keeper up applied: " ^ keeper)
              | `Shutdown ->
                  Say.make ~ko:("키퍼 종료 완료: " ^ keeper)
                    ~en:("Keeper shutdown applied: " ^ keeper)
              | `Reset ->
                  Say.make ~ko:("키퍼 리셋 완료: " ^ keeper)
                    ~en:("Keeper reset applied: " ^ keeper)
            in
            Some
              (Msg.Reply_keeper_control
                 { keeper; label; refresh_roster = true; result })
        | Cmd.Post_keeper_clear { keeper; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_keeper_control
                 {
                   keeper;
                   label =
                     Say.make ~ko:("키퍼 대화 이력 초기화 완료: " ^ keeper)
                       ~en:("Keeper history cleared: " ^ keeper);
                   refresh_roster = true;
                   result;
                 })
        | Cmd.Post_keeper_directive { keeper; directive; _ } ->
            let result = post_ack t ~path ~body in
            let label =
              match directive with
              | Wire_keeper_control.Directive_pause ->
                  Say.make ~ko:("키퍼 일시 정지됨: " ^ keeper)
                    ~en:("Keeper paused: " ^ keeper)
              | Wire_keeper_control.Directive_wakeup ->
                  Say.make ~ko:("키퍼 기상(wakeup) 전송됨: " ^ keeper)
                    ~en:("Keeper wakeup sent: " ^ keeper)
              | Wire_keeper_control.Directive_resume _ ->
                  Say.make ~ko:("키퍼 재개(resume) 완료: " ^ keeper)
                    ~en:("Keeper resumed: " ^ keeper)
            in
            Some
              (Msg.Reply_keeper_control
                 { keeper; label; refresh_roster = true; result })
        | Cmd.Post_keeper_checkpoints { keeper; action = `Preview_purge | `Apply_purge }
          ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_keeper_checkpoints.decode_checkpoint_purge_result
            in
            Some (Msg.Reply_keeper_checkpoint_purge { keeper; result })
        | Cmd.Post_keeper_checkpoints { keeper; action = `Delete_history _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_keeper_checkpoints.decode_checkpoint_delete_result
            in
            Some (Msg.Reply_keeper_checkpoint_delete { keeper; result })
        | Cmd.Post_discord_reply { request; workspace } ->
            let result = post_and_decode t ~path ~body ~decode:(Wire_discord_reply.decode request) in
            Some (Msg.Reply_discord_reply { request; workspace; result })
        | Cmd.Post_keeper_operator_note { keeper; modal_submission_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:(Wire_keeper_control.decode_keeper_operator_note ~keeper)
            in
            Some
              (Msg.Reply_keeper_operator_note_saved
                 { keeper; modal_submission_id; result })
        | Cmd.Post_keeper_run_next { keeper; request_id; _ } ->
            let result = post_ack t ~path ~body in
            Some (Msg.Reply_keeper_run_next { keeper; request_id; result })
        | Cmd.Post_gate_resolution_policy { id; approved; remember_rule; _ } ->
            let result = post_ack t ~path ~body in
            let label, decision_kind =
              if approved && remember_rule then
                ( Say.make ~ko:"게이트 승인 + Always-Approve 규칙 저장됨"
                    ~en:"Gate approved + Always-Approve rule saved"
                , Work_store.Decision_gate_approved )
              else if approved then
                ( Say.make ~ko:"게이트 승인됨" ~en:"Gate approved"
                , Work_store.Decision_gate_approved )
              else
                ( Say.make ~ko:"게이트 거절됨" ~en:"Gate rejected"
                , Work_store.Decision_gate_rejected )
            in
            Some
              (Msg.Reply_work_mutation
                 {
                   label;
                   attention_id = Some ("gate:" ^ id);
                   decision_kind = Some decision_kind;
                   target_id = Some id;
                   keeper = None;
                   result;
                 })
        | Cmd.Post_gate_mode { external_lane; mode } ->
            let result = post_ack t ~path ~body in
            let mode_s = Wire_gate.gate_mode_to_string mode in
            let label =
              if external_lane then
                Say.make
                  ~ko:("외부 서비스 Gate 모드 변경됨: " ^ mode_s)
                  ~en:("External Gate mode set: " ^ mode_s)
              else
                Say.make
                  ~ko:("워크스페이스 Gate 모드 변경됨: " ^ mode_s)
                  ~en:("Workspace Gate mode set: " ^ mode_s)
            in
            Some
              (Msg.Reply_gate_mutation
                 {
                   label;
                   refresh_gate = true;
                   refresh_modes = false;
                   refresh_late = false;
                   result;
                 })
        | Cmd.Post_gate_rule_delete { id } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_gate_mutation
                 {
                   label =
                     Say.make ~ko:("Always-Approve 규칙 삭제됨: " ^ id)
                       ~en:("Always-Approve rule deleted: " ^ id);
                   refresh_gate = true;
                   refresh_modes = false;
                   refresh_late = false;
                   result;
                 })
        | Cmd.Post_gate_retry { meta; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_gate_mutation
                 {
                   label =
                     Say.make ~ko:("Auto-Judge 재시도 요청됨: " ^ meta.id)
                       ~en:("Auto-Judge retry requested: " ^ meta.id);
                   refresh_gate = true;
                   refresh_modes = false;
                   refresh_late = false;
                   result;
                 })
        | Cmd.Post_keeper_tool_approval_mode { keeper; mode } ->
            let result = post_ack t ~path ~body in
            let mode_s = Wire_gate.keeper_tool_approval_mode_to_string mode in
            Some
              (Msg.Reply_gate_mutation
                 {
                   label =
                     Say.make
                       ~ko:(Printf.sprintf "키퍼 승인 모드 변경됨: %s=%s" keeper
                              mode_s)
                       ~en:(Printf.sprintf "Keeper approval mode set: %s=%s"
                              keeper mode_s);
                   refresh_gate = false;
                   refresh_modes = true;
                   refresh_late = false;
                   result;
                 })
        | Cmd.Post_hitl_ack_uncertain { consume_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_gate_mutation
                 {
                   label =
                     Say.make ~ko:("불확실 늦은 승인 확인됨: " ^ consume_id)
                       ~en:("Uncertain late-approval acknowledged: " ^ consume_id);
                   refresh_gate = false;
                   refresh_modes = false;
                   refresh_late = true;
                   result;
                 })
        | Cmd.Post_hitl_late_approval_restore ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_gate_mutation
                 {
                   label =
                     Say.make ~ko:"늦은 승인 저널 복원 완료"
                       ~en:"Late-approval journal restored";
                   refresh_gate = false;
                   refresh_modes = false;
                   refresh_late = true;
                   result;
                 })
        | Cmd.Post_mcp_tools_list _ ->
            if Atomic.compare_and_set t.Executor_state.mcp_tools_list_in_flight false true then
              Fun.protect
                ~finally:(fun () ->
                  Atomic.set t.Executor_state.mcp_tools_list_in_flight false)
                (fun () ->
                  let result =
                    post_mcp_and_decode t ~method_:"tools/list" ~tool_name:None ~path ~body
                      ~decode:Wire_runtime.decode_mcp_tools_list
                  in
                  Some (Msg.Reply_mcp_tools_list result))
            else None
        | Cmd.Post_mcp_tools_call { rpc_id; tool_name; _ } ->
            let result =
              post_mcp_and_decode t ~method_:"tools/call" ~tool_name:(Some tool_name) ~path ~body
                ~decode:(Wire_runtime.decode_mcp_tools_call_result ~tool_name)
            in
            Some (Msg.Reply_mcp_tools_call { rpc_id; tool_name; result })
        | Cmd.Post_skill_editor_read { reference; reference_json } ->
            Skill_reads.run t.Executor_state.skill_reads ~epoch ~reference ~reference_json (fun () ->
              let result =
                post_and_decode t ~path ~body
                  ~decode:Wire_runtime.decode_skill_editor_loaded
              in
              Msg.Reply_skill_editor_loaded { reference; reference_json; result })
        | Cmd.Post_skill_editor_preview_new { preview_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_skill_editor_preview
            in
            Some (Msg.Reply_skill_editor_preview_new { preview_id; result })
        | Cmd.Post_skill_editor_preview { reference; reference_json; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_skill_editor_preview
            in
            Some (Msg.Reply_skill_editor_preview { reference; reference_json; result })
        | Cmd.Post_skill_editor_create { package_id; modal_submission_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_skill_editor_outcome
            in
            Some
              (Msg.Reply_skill_editor_outcome
                 { modal_submission_id; action = `Create; reference = package_id; result })
        | Cmd.Post_skill_editor_save { reference; modal_submission_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_skill_editor_outcome
            in
            Some
              (Msg.Reply_skill_editor_outcome
                 { modal_submission_id; action = `Save; reference; result })
        | Cmd.Post_skills_refresh ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_skill_refresh_receipt
            in
            Some (Msg.Reply_skills_refreshed result)
        | Cmd.Post_prompt_override { key; value; modal_submission_id } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_prompt_override
                 { modal_submission_id; key; cleared = Option.is_none value; result })
        | Cmd.Post_preset_save { name; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_preset_mutation
                 {
                   label =
                     Say.make ~ko:("프리셋 저장: " ^ name)
                       ~en:("Preset saved: " ^ name);
                   result;
                 })
        | Cmd.Post_preset_create { name; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_preset_mutation
                 {
                   label =
                     Say.make ~ko:("프리셋 생성: " ^ name)
                       ~en:("Preset created: " ^ name);
                   result;
                 })
        | Cmd.Post_preset_restore { name } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_preset_restore_report
            in
            Some (Msg.Reply_preset_restore { name; result })
        | Cmd.Post_preset_delete { name } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_preset_mutation
                 {
                   label =
                     Say.make ~ko:("프리셋 삭제: " ^ name)
                       ~en:("Preset deleted: " ^ name);
                   result;
                 })
        | Cmd.Post_runtime_param_set { param_key; modal_submission_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_runtime_param_mutation
                 { modal_submission_id; param_key; cleared = false; result })
        | Cmd.Post_runtime_param_clear { param_key } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_runtime_param_mutation
                 { modal_submission_id = None; param_key; cleared = true; result })
        | Cmd.Post_runtime_routing_action { label; action } ->
            (match action with
              | Wire_runtime.Route_api_concurrency _ ->
                  let decode = function
                    | `Assoc fields
                      when List.assoc_opt "state" fields = Some (`String "committed")
                           && List.assoc_opt "ok" fields = Some (`Bool true) ->
                        (match List.assoc_opt "commit" fields with
                        | Some (`Assoc receipt) ->
                            (match List.assoc_opt "durability" receipt with
                            | Some (`String "durable") -> Ok ()
                            | Some (`String "unconfirmed") ->
                                Error "Concurrency was saved, but disk durability is unconfirmed"
                            | _ -> Error "Invalid runtime configuration commit receipt")
                        | _ -> Error "Missing runtime configuration commit receipt")
                    | _ -> Error "Concurrency save outcome is unconfirmed"
                  in
                  let result = post_and_decode t ~path ~body ~decode in
                  Some (Msg.Reply_runtime_api_concurrency { label; result })
              | Wire_runtime.(Route_create _ | Route_rename _ | Route_set_default _
                | Route_set_named _ | Route_exact_append _ | Route_exact_drop _
                | Route_exact_move _ | Route_exact_replace _) ->
                  let result = post_ack t ~path ~body in
                  Some (Msg.Reply_runtime_routing_action { label; result }))
        | Cmd.Post_runtime_config_raw_preview _ ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_runtime_raw_preview
            in
            Some (Msg.Reply_runtime_config_raw_preview result)
        | Cmd.Post_lane_addon_declaration_save { file_name; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_addon_declaration_document
            in
            Some
              (Msg.Reply_lane_addon_declaration_saved { file_name; result })
        | Cmd.Post_lane_addon_observe { instance_id } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_lane_addon_mutation
                 {
                   label =
                     Say.make ~ko:("애드온 관측 트리거: " ^ instance_id)
                       ~en:("Addon observe triggered: " ^ instance_id);
                   refresh_addons = true;
                   result;
                 })
        | Cmd.Post_lane_addon_retain { instance_id } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_lane_addon_mutation
                 {
                   label =
                     Say.make ~ko:("애드온 리소스 인수 완료: " ^ instance_id)
                       ~en:("Addon resources retained: " ^ instance_id);
                   refresh_addons = true;
                   result;
                 })
        | Cmd.Post_lane_addon_evidence { instance_id; _ } ->
            let result = post_ack t ~path ~body in
            Some
              (Msg.Reply_lane_addon_mutation
                 {
                   label =
                     Say.make ~ko:("애드온 증거 보존/전달 완료: " ^ instance_id)
                       ~en:("Addon evidence preserved/delivered: " ^ instance_id);
                   refresh_addons = false;
                   result;
                 })
        | Cmd.Post_lane_addon_act _ ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_addon_action_receipt
            in
            Some (Msg.Reply_lane_addon_action_receipt result)
        | Cmd.Post_lane_addon_operator { instance_id; mode; _ } ->
            let mode_label =
              match mode with
              | Wire_runtime.Operator_describe -> "describe"
              | Wire_runtime.Operator_invoke _ -> "invoke"
            in
            let result =
              post_and_decode t ~path ~body ~decode:(fun j -> Ok j)
            in
            Some
              (Msg.Reply_lane_addon_operator
                 { instance_id; mode_label; result })
        | Cmd.Post_browser_scene { client_id; tab_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_browser_scene_response
            in
            Some (Msg.Reply_browser_scene { client_id; tab_id; result })
        | Cmd.Post_browser_screenshot { client_id; tab_id } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_browser_screenshot_response
            in
            Some (Msg.Reply_browser_screenshot { client_id; tab_id; result })
        | Cmd.Post_browser_command _ ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_browser_op_receipt
            in
            Some
              (Msg.Reply_browser_op_receipt
                 {
                   label =
                     Say.make ~ko:"브라우저 명령 완료" ~en:"Browser command completed";
                   result;
                 })
        | Cmd.Post_browser_interact { action; tab_id; _ } ->
            let result =
              post_and_decode t ~path ~body
                ~decode:Wire_runtime.decode_browser_op_receipt
            in
            Some
              (Msg.Reply_browser_op_receipt
                 {
                   label =
                     Say.make
                       ~ko:(Printf.sprintf "브라우저 인터랙션 완료 (%s · #%d)" action tab_id)
                       ~en:(Printf.sprintf "Browser interact ok (%s · #%d)" action tab_id);
                   result;
                 })
      in
      Option.iter
        (fun reply ->
          Ui_bus.publish_stream_receipt t.Executor_state.bus (Msg.Http_reply { epoch; reply }))
        reply_opt)

let execute_put t ~epoch req =
  let path = Cmd.put_request_path req in
  let body = Cmd.put_request_body req in
  Executor_state.fork_safe t (fun () ->
      match req with
      | Cmd.Put_wiki_page { page; _ } ->
          let ep = Atomic.get t.Executor_state.endpoint in
          let result =
            match
              let body_str = Yojson.Safe.to_string body in
              match
                Http_client.put_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                  ~timeout_sec:Cmd.standard_timeout_sec
                  ~content_type:"application/json" ~body:body_str ep ~path
              with
              | Error err -> Error (Executor_http.msg_error_of_http err)
              | Ok raw ->
                  Executor_http.decode_raw_json t ~decode:Wire_wiki.decode_wiki_put_result
                    raw
            with
            | r -> r
            | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
            | exception Io_domain.Closed ->
                Error (Msg.Transport (Health.Other_io "IO domain closed"))
            | exception ex ->
                Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply { epoch; reply = Msg.Reply_wiki_put { page; result } })
      | Cmd.Put_ma_setup_account_key { provider_account_id; _ } ->
          let ep = Atomic.get t.Executor_state.endpoint in
          let result =
            match
              let body_str = Yojson.Safe.to_string body in
              match
                Http_client.put_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                  ~timeout_sec:Cmd.standard_timeout_sec
                  ~content_type:"application/json" ~body:body_str ep ~path
              with
              | Error err -> Error (Executor_http.msg_error_of_http err)
              | Ok raw ->
                  Executor_http.decode_raw_json t
                    ~decode:(Wire_account.decode_key_replace_response ~provider_account_id) raw
            with
            | r -> r
            | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
            | exception Io_domain.Closed ->
                Error (Msg.Transport (Health.Other_io "IO domain closed"))
            | exception ex ->
                Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch;
                 reply =
                   Msg.Reply_ma_setup_account_key_replace
                     { provider_account_id; result };
               }))

let execute_delete t ~epoch req =
  let path = Cmd.delete_request_path req in
  let body = Cmd.delete_request_body req in
  Executor_state.fork_safe t (fun () ->
      match req with
      | Cmd.Delete_skill_editor { reference; modal_submission_id; _ } ->
          let ep = Atomic.get t.Executor_state.endpoint in
          let result =
            match
              let body_str = Yojson.Safe.to_string body in
              match
                Http_client.delete_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                  ~content_type:"application/json" ~body:body_str ep ~path
              with
              | Error err -> Error (Executor_http.msg_error_of_http err)
              | Ok raw ->
                  Executor_http.decode_raw_json t
                    ~decode:Wire_runtime.decode_skill_editor_outcome raw
            with
            | r -> r
            | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
            | exception Io_domain.Closed ->
                Error (Msg.Transport (Health.Other_io "IO domain closed"))
            | exception ex ->
                Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch;
                 reply =
                   Msg.Reply_skill_editor_outcome
                     { modal_submission_id; action = `Delete; reference; result };
               })
      | Cmd.Delete_ma_setup_account_key { provider_account_id } ->
          let ep = Atomic.get t.Executor_state.endpoint in
          let result =
            match
              match
                Http_client.delete_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                  ~timeout_sec:Cmd.standard_timeout_sec ep ~path
              with
              | Error err -> Error (Executor_http.msg_error_of_http err)
              | Ok raw ->
                  Executor_http.decode_raw_json t
                    ~decode:(Wire_account.decode_key_remove_response ~provider_account_id) raw
            with
            | r -> r
            | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
            | exception Io_domain.Closed ->
                Error (Msg.Transport (Health.Other_io "IO domain closed"))
            | exception ex ->
                Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch;
                 reply =
                   Msg.Reply_ma_setup_account_key_remove
                     { provider_account_id; result };
               })
      | Cmd.Delete_auth_keeper_conversation { keeper_id; conversation_id } ->
          let ep = Atomic.get t.Executor_state.endpoint in
          let result =
            match
              match
                Http_client.delete_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                  ~timeout_sec:Wire_personal_keepers.delete_timeout_sec ep ~path
              with
              | Error err -> Error (Executor_http.msg_error_of_http err)
              | Ok raw ->
                  Executor_http.decode_raw_json t
                    ~decode:
                      (Wire_personal_keepers.decode_deleted_conversation
                         ~expected_conversation_id:conversation_id)
                    raw
            with
            | r -> r
            | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
            | exception Io_domain.Closed ->
                Error (Msg.Transport (Health.Other_io "IO domain closed"))
            | exception ex ->
                Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch;
                 reply =
                   Msg.Reply_auth_keeper_conversation_delete
                     { keeper_id; conversation_id; result };
               }))
