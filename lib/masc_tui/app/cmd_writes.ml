open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Result.Syntax

(* The outcome of a write keeps its place in the stream: every one arrives. *)
let publish_reply t ~epoch reply =
  Ui_bus.publish_stream_receipt t.Executor_state.bus (Msg.Http_reply { epoch; reply })

(* The login's stream tells its own receipts, output and end. *)
let start_setup_login t ~epoch ~attempt ~integration_id ~path ~body ~say =
  let endpoint = Executor_state.current_endpoint t in
  Cmd_streams.run_setup_login_stream ~integration_id
    ~on_output:(fun ~text ~auth_url ~device_code ->
      Ui_bus.publish_stream t.Executor_state.bus
        (Msg.Setup_login_output { epoch; attempt; text; auth_url; device_code }))
    ~on_input_ready:(fun ~login_id ->
      Ui_bus.publish_stream_receipt t.Executor_state.bus
        (Msg.Setup_login_input_ready { epoch; attempt; login_id }))
    ~on_interrupted:(fun ~login_id error ->
      say (Msg.Reply_setup_login_interrupted { attempt; login_id; error }))
    ~publish:(fun result ->
      say (Msg.Reply_setup_login_receipt { origin = Login_stream { attempt }; result }))
    ~stream:(fun ~on_chunk ->
      Http_client.post_stream ~io:t.Executor_state.io ~clock:t.Executor_state.clock
        ~content_type:"application/json" ~body:(Yojson.Safe.to_string body)
        ~on_response:(fun ~status:_ ~headers:_ -> ())
        ~on_chunk endpoint ~path
      |> Result.map_error Executor_http.msg_error_of_http)
    ()

(* [None] when one runs already. *)
let unless_running running f =
  if Atomic.compare_and_set running false true then
    Some (Fun.protect ~finally:(fun () -> Atomic.set running false) f)
  else None

let detach_label ~instance_id outcome =
  let instance = Chat_secrets.scrub_secrets_in_text instance_id |> Text_util.sanitize_single_line in
  let result ko en = Say.make ~ko:(ko ^ " · " ^ instance) ~en:(en ^ " · " ^ instance) in
  match outcome with
  | Wire_addon_detach.Removed path ->
      let file = Filename.basename path |> Chat_secrets.scrub_secrets_in_text |> Text_util.sanitize_single_line in
      result (file ^ " 삭제 및 등록 해제 완료") ("Removed declaration " ^ file)
  | Not_declared -> result "수동 실행 분리 완료" "Manual run detached"
  | Absent -> result "분리 완료 · 등록 파일이 이미 없었습니다" "Detached · declaration already absent"
  | Already_detached ->
      result "이미 분리된 실행 · 켜진 등록 설정은 다시 실행될 수 있으니 확인하세요"
        "Already detached. Check the current declaration. If enabled it may start a new worker."
  | Another_instance -> result "다른 실행이 쓰는 등록 파일은 유지했습니다" "Declaration kept for another worker"
  | Changed_during_cleanup ->
      result "실행 종료 · 정리 중 바뀐 등록 파일 유지" "Worker stopped · changed declaration kept"
  | Recheck_failed ->
      result "실행 종료 · 등록 파일을 확인하지 못해 삭제 보류" "Worker stopped · could not verify the declaration for removal"

(* One arm per request, in the order of {!Cmd.post_request}. *)
let post t ~epoch ~sender (req : Cmd.post_request) =
  let path = Cmd.post_request_path req in
  let body = Cmd.post_request_body req in
  let wait = Cmd.wait_for_post req in
  let say = publish_reply t ~epoch in
  let read decode = Executor_http.post_and_decode ~wait t ~path ~body ~decode in
  let read_status decode ~refusal =
    Executor_http.post_with_refusals ~wait t ~path ~body ~decode ~refusal
  in
  let read_refusals decode ~refusal = read_status (fun _ -> decode) ~refusal in
  let read_mcp ~method_ ~tool_name decode =
    Executor_http.post_mcp_and_decode ~wait t ~method_ ~tool_name ~path ~body ~decode
  in
  (* These send it and say on the screen what it did. *)
  let mcp_from_modal tool_name modal label =
    let acknowledged result =
      say
        (Reply_action_ack
           {
             label;
             ack_scope = Ack_close_modal_and_refresh;
             for_modal = Some modal;
             result;
           })
    in
    match
      read_mcp ~method_:"tools/call" ~tool_name:(Some tool_name)
        Wire_goals.decode_mcp_tool_call_ack
    with
    | Ok Accepted -> acknowledged (Ok ())
    | Ok (Refused reason) -> say (Reply_mcp_action_refused { modal; reason })
    | Error err -> acknowledged (Error err)
  in
  let decided ?attention_id ?keeper ~send ~target_id decision_kind label =
    say
      (Reply_work_mutation
         {
           label;
           attention_id;
           decision_kind = Some decision_kind;
           target_id = Some target_id;
           keeper;
           result = send ();
         })
  in
  let gate_decided ~id ~approved ~remember_rule ~rule_expires_at =
    let result = read (Wire_gate.decode_resolution ~id ~approved ~remember_rule ~rule_expires_at) in
    say (Reply_gate_resolution { id; approved; result })
  in
  let gate_changed reread decode label =
    say (Reply_gate_mutation { label; reread; result = read decode })
  in
  let oauth_changed keeper decode label =
    say (Reply_oauth_mutation { keeper; label; result = Result.map (fun () -> []) (read decode) })
  in
  let preset_changed ~submission_id name ~ko ~en decode =
    let label = Say.make ~ko:(ko ^ ": " ^ name) ~en:(en ^ ": " ^ name) in
    say (Reply_preset_mutation { submission_id; label; result = read (decode ~name) })
  in
  let addon_result decode = Executor_http.post_and_decode ~expected_status:200 ~wait t ~path ~body ~decode in
  let addon_changed ?submission_id decode =
    say (Reply_lane_addon_mutation { submission_id; result = addon_result decode })
  in
  let browser_reply ~modal_submission_id request =
    let result = read (Wire_browser_lane.decode_browser_op_receipt ~request) in
    say (Reply_browser_op_receipt { request; modal_submission_id; result })
  in
  match req with
  | Post_ask_answer { keeper; expected_actor; expected_workspace; ask_id; answers } ->
      let send () =
        Executor_http.post_and_decode ~expected_status:200 ~wait t ~path ~body
          ~decode:(Wire_approvals.decode_ask_recorded ~keeper ~expected_actor ~expected_workspace
                     ~ask_id ~question_ids:(List.map fst answers))
      in
      decided Decision_ask_answered ~attention_id:(Attention.ask_id ~keeper ~ask_id) ~keeper ~target_id:ask_id
        ~send (Say.make ~ko:"답변 기록됨" ~en:"Answer recorded")
  | Post_tool_approval { keeper; expected_actor; expected_workspace; tool_call_id; approval_id; decision } ->
      let attention_id = Attention.tool_id ~keeper ~tool_call_id ~approval_id in
      let result =
        Executor_http.post_and_decode ~expected_status:200 ~wait t ~path ~body
          ~decode:(Wire_approvals.decode_tool_approval_outcome ~keeper ~expected_actor ~expected_workspace
                     ~tool_call_id ~approval_id ~decision)
      in
      say (Reply_tool_approval { keeper; approval_id; attention_id; decision; result })
  | Post_gate_resolution { id; approved; _ } ->
      gate_decided ~id ~approved ~remember_rule:false ~rule_expires_at:None
  | Post_goal_transition { request; modal_submission_id } ->
      let result = read (Wire_goal_transition.decode request) in
      say (Reply_goal_transition { goal_id = request.goal_id; modal_submission_id; result })
  | Post_goal_confirmation { goal_id; proof; submission_id } ->
      let result = read (Wire_goal_confirmation.decode_confirmed proof) in
      say (Reply_goal_confirmation_sent { goal_id; submission_id; result })
  | Post_verification_verdict { expected_workspace; task_id; verification_id; verdict; _ } -> (
      let send () =
        Executor_http.post_and_decode ~expected_status:200 ~wait t ~path ~body
          ~decode:(Wire_verification.decode_verification_verdict ~expected_workspace
                     ~task_id ~verification_id ~verdict)
      in
      let decided = decided ~target_id:verification_id ~send in
      match verdict with
      | Verdict_approve ->
          decided Decision_verification_approved
            (Say.make ~ko:"검증 승인됨" ~en:"Verification approved")
      | Verdict_reject _ ->
          decided Decision_verification_rejected
            (Say.make ~ko:"검증 반려됨" ~en:"Verification rejected"))
  | Post_memory_act { keeper; act; submission_id } ->
      let decode status_code = Wire_world_memory.decode_memory_act_answer ~keeper ~act ~status_code in
      let result = read_status decode ~refusal:(fun status -> Some (decode status)) in
      say (Reply_memory_act { keeper; submission_id; result })
  | Post_models submission ->
      say
        (Reply_models
           (read_status
              (fun status -> Wire_models_answer.decode_saved submission ~status)
              ~refusal:(fun status -> Some (Wire_models_answer.decode_declined ~status))))
  | Post_model_account_key { attempt; account; revision; key = _ } ->
      let result = read (Runtime_commit_wire.Credential.of_yojson
        ~provider_id:account ~expected_source_revision:revision) in
      say (Reply_model_account_key { attempt; revision; result })
  | Post_model_login { attempt; login; request } ->
      let submit = Executor_http.post_login_control ~wait t ~path ~body ~login_id:login in
      (match request with
       | Write { sequence; _ } ->
           let result = submit Input in
           say (Reply_model_login_input { attempt; login; sequence; result })
       | Stop -> say (Reply_model_login_stop { attempt; result = submit Cancel }))
  | Post_model_login_removal { attempt; service; login } ->
      let result =
        Executor_http.post_and_decode ~expected_status:200 ~wait t ~path ~body
          ~decode:(Wire_model_kept_login.decode_removed ~service ~login)
      in
      say (Reply_model_login_removal { attempt; result })
  | Post_model_listing request ->
      let result =
        read_status (fun status -> Wire_model_listing.decode request ~status)
          ~refusal:(fun status -> Some (Wire_model_listing.decode_declined ~status))
      in
      say (Reply_model_listing { request; result })
  | Post_ma_setup_account_key { integration_id; _ } ->
      let result =
        read_status (fun status -> Wire_account.decode_key_register_response ~status)
          ~refusal:(fun _ -> None)
      in
      say (Reply_ma_setup_account_key_register { integration_id; result })
  | Post_setup_account_verify request ->
      let expected = Account_store.verification_target request in
      let result =
        Executor_http.post_and_decode ~expected_status:200 ~wait t ~path ~body
          ~decode:(Wire_account.decode_account_verify_response ~expected)
      in
      say (Reply_setup_account_verify { request; result })
  | Post_setup_login_start { attempt; integration_id; _ } ->
      start_setup_login t ~epoch ~attempt ~integration_id ~path ~body ~say
  | Post_setup_login_input { login_id; modal_submission_id; _ } ->
      let result = Executor_http.post_login_control ~wait t ~path ~body ~login_id Input in
      say (Reply_setup_login_input { login_id; modal_submission_id; result })
  | Post_setup_login_cancel { login_id } ->
      let result = Executor_http.post_login_control ~wait t ~path ~body ~login_id Cancel in
      say (Reply_setup_login_cancel { login_id; result })
  | Post_keeper_group_create { modal_submission_id; group } ->
      let result = read (Wire_keeper_group.decode ~expected_id:group.id) in
      say (Reply_keeper_group_create { modal_submission_id; group_id = group.id; result })
  | Post_auth_keeper_create { keeper_id; modal_submission_id; _ } ->
      let result =
        read (Wire_personal_keepers.decode_made_keeper ~expected_keeper_id:keeper_id)
      in
      say (Reply_auth_keeper_create { keeper_id; modal_submission_id; result })
  | Post_auth_keeper_assign { keeper_id; runtime_id } ->
      let result =
        read
          (Wire_personal_keepers.decode_assigned_keeper ~expected_keeper_id:keeper_id
             ~expected_runtime_id:runtime_id)
      in
      say (Reply_auth_keeper_assign { keeper_id; runtime_id; result })
  | Post_auth_keeper_conversation_start { keeper_id } ->
      let result =
        read (Wire_personal_keepers.decode_started_conversation ~expected_keeper_id:keeper_id)
      in
      say (Reply_auth_keeper_conversation_start { keeper_id; result })
  | Post_auth_keeper_turn { keeper_id; message; _ } ->
      let result =
        read (Wire_personal_keepers.decode_turn_answer ~expected_keeper_id:keeper_id)
      in
      say (Reply_auth_keeper_turn { keeper_id; message; result })
  | Post_sandbox_probe request ->
      say (Reply_sandbox_probe (read (Wire_sandbox_probe.decode request.target)))
  | Post_config_patch submission ->
      let result = read Wire_config.decode_patch_response in
      say (Reply_config_patch { submission; result })
  | Post_tui_preference submission ->
      let result = read (Wire_config.decode_tui_preference_receipt submission.change) in
      say (Reply_tui_preference { submission; result })
  | Post_keeper_turn_interrupt { keeper; target; expected_control_token } ->
      let result = read (Wire_turn_interrupt.decode_turn_interrupt_response ~keeper ~target ~expected_control_token) in
      say (Reply_turn_interrupt { keeper; target; result })
  | Post_board_direct { modal_submission_id; request } ->
      (match request with
       | Wire_board.Direct.Preview draft ->
           let result = read (Wire_board.Direct.decode_preview draft) in
           say (Reply_board_recipients { modal_submission_id; result })
       | Wire_board.Direct.Publish _ | Wire_board.Direct.Recover _ ->
           let result = read Wire_board.Direct.decode_receipt in
           say (Reply_board_direct { modal_submission_id; result }))
  | Post_board_create { modal_submission_id; title; body; hearth; attachment_ids } ->
      let result = read_refusals
          (fun json -> Wire_board_mutation.post ~title ~body ~hearth ~attachment_ids json
                       |> Result.map (fun receipt -> Wire_board_mutation.Post_confirmed receipt))
          ~refusal:(function 400 -> Some Wire_board_mutation.post_after_error | _ -> None)
      in
      say (Reply_board_create { modal_submission_id; result })
  | Post_board_comment { post_id; content; parent_id; modal_submission_id } ->
      let result = read (Wire_board_mutation.comment ~post_id ~content ~parent_id) in
      say (Reply_board_comment { post_id; modal_submission_id; result })
  | Post_board_vote { post_id; direction } ->
      let result = read (Wire_board_mutation.vote ~target:(`Post post_id) ~direction) in
      say (Reply_board_vote { post_id; result })
  | Post_board_comment_vote { post_id; comment_id; direction } ->
      let result = read (Wire_board_mutation.vote ~target:(`Comment comment_id) ~direction) in
      say (Reply_board_vote { post_id; result })
  | Post_artifact_check { id; _ } ->
      let result = read Wire_artifacts.decode_artifact_check_reply in
      say (Reply_artifact_check { id; result })
  | Post_artifact_share { id; _ } ->
      let decode = Wire_artifacts.decode_artifact_share_response ~expected_id:id in
      (* 409 answers with the version that is there. *)
      let refusal status = if status = 409 then Some decode else None in
      say (Reply_artifact_share { id; result = read_refusals decode ~refusal })
  | Post_schedule_create { request; modal_submission_id } ->
      let decode json =
        Wire_schedules.decode_schedule_create request json
        |> Result.map (fun receipt -> Wire_schedules.Registered receipt)
      in
      let refusal status =
        if status = 400 || status = 409 then Some (Wire_schedules.decode_schedule_conflict request) else None
      in
      let result = read_refusals decode ~refusal in
      say (Reply_schedule_create { schedule_id = request.schedule_id; modal_submission_id; result })
  | Post_connector_bind { connector; target; keeper_name; stance; modal_submission_id } ->
      let result = read (Wire_connectors.decode_binding_change ~connector ~target
                           ~keeper_name ~change:(Bind stance)) in
      say (Reply_binding_change { modal_submission_id = Some modal_submission_id; result })
  | Post_connector_unbind { connector; target; keeper_name } ->
      let result = read (Wire_connectors.decode_binding_change ~connector ~target
                           ~keeper_name ~change:Unbind) in
      say (Reply_binding_change { modal_submission_id = None; result })
  | Post_repo_add { url; modal_submission_id } ->
      let result = read (Wire_infra.decode_repo_add ~url) in
      say (Reply_repo_add { modal_submission_id; result })
  | Post_task_cancel { task_id; _ } ->
      let receipt = read (Wire_tasks.decode_task_cancel ~task_id) in
      let label =
        match receipt with
        | Ok Wire_tasks.Cancellation_committed -> Say.make ~ko:"작업 취소 완료" ~en:"Task cancelled"
        | Ok Previously_cancelled -> Say.make ~ko:"이미 취소된 작업입니다" ~en:"Task already cancelled"
        | Error _ -> Say.make ~ko:"작업 취소 확인" ~en:"Check cancellation"
      in
      say (Reply_action_ack { label; ack_scope = Ack_close_modal_and_refresh;
                              for_modal = Some (Nav.Task_cancel task_id);
                              result = Result.map ignore receipt })
  | Post_harness_overrule { notes_hash; verdict; modal_submission_id; _ } ->
      let result = read (Wire_verification.decode_harness_correction ~notes_hash ~verdict) in
      say (Reply_harness_overrule { notes_hash; verdict; modal_submission_id; result })
  | Post_browser_tabs { client_id; generation } ->
      let result = read Wire_browser_lane.decode_browser_tabs_response in
      say (Reply_browser_tabs { client_id; generation; result })
  | Post_oauth_login { keeper; _ } ->
      let result = read Wire_keeper_oauth.decode_oauth_login_result in
      say (Reply_oauth_login { keeper; result })
  | Post_oauth_identity_refresh { keeper; provider; account } ->
      let target = Wire_keeper_oauth.account_scoped ~provider ~account in
      oauth_changed keeper (Wire_keeper_oauth.decode_identity_refresh ~keeper ~provider ~account)
        (Say.make
           ~ko:("OAuth 도구 새로고침 완료: " ^ target)
           ~en:("OAuth tools refreshed: " ^ target))
  | Post_oauth_identity_switch { keeper; provider; enabled } ->
      oauth_changed keeper (Wire_keeper_oauth.decode_identity_switch ~keeper ~provider ~enabled)
        (Say.make ~ko:"OAuth 제공자 상태 전환됨" ~en:"OAuth provider toggled")
  | Post_oauth_disconnect { keeper; provider; account } ->
      let answer = read (Wire_keeper_oauth.decode_oauth_disconnected ~keeper ~provider ~account) in
      let target = Wire_keeper_oauth.account_scoped ~provider ~account in
      let left_ko, left_en =
        match answer with
        | Ok { login = Login_left_at_service; warnings } ->
            if List.mem Wire_keeper_oauth.Revocation_unconfirmed warnings then ("", "")
            else (". 서비스에 폐기를 요청하지 않았습니다", ". Revocation was not requested")
        | Ok { login = Shared_login_stays; _ } ->
            (". 같이 쓰는 로그인은 지우지 않았습니다", ". The shared login was not deleted")
        | Ok { login = No_login_of_masc; _ } | Error _ -> ("", "")
      in
      let label =
        Say.make
          ~ko:("OAuth 연결 해제됨: " ^ target ^ left_ko)
          ~en:("OAuth disconnected: " ^ target ^ left_en)
      in
      let result = Result.map (fun (receipt : Wire_keeper_oauth.oauth_disconnected) ->
        receipt.warnings) answer in
      say (Reply_oauth_mutation { keeper; label; result })
  | Post_memory_scene (request, _) ->
      say (Reply_memory_scene (request, read Wire_wardrobe.decode_scene))
  | Post_keeper_personal_memory_retraction request ->
      let answer =
        Personal_memory_requests.personal_memory_retraction ~wait t ~path ~body request
      in
      say (Reply_personal_memory_retraction { request; answer })
  | Post_github_token { keeper; _ } ->
      let result = read Wire_keeper_oauth.decode_github_identity in
      say (Reply_github_token_save { keeper; result })
  | Post_task_create { modal_submission_id; _ } ->
      let result =
        read_mcp ~method_:"tools/call" ~tool_name:(Some "masc_add_task")
          Wire_goals.decode_mcp_tool_call_ack
      in
      say (Reply_task_create { modal_submission_id; result })
  | Post_task_transition { task_id; _ } ->
      mcp_from_modal "masc_transition"
        (Nav.Task_transition_form { task_id })
        (Say.make ~ko:"작업 상태 전환 완료" ~en:"Task transitioned")
  | Post_task_link_goal { task_id; goal_id; _ } ->
      let result = read (Wire_tasks.decode_task_link_goal ~task_id ~goal_id) in
      let label =
        match result with
        | Ok () -> Say.make ~ko:"작업-목표 연결 완료" ~en:"Task linked to goal"
        | Error _ -> Say.make ~ko:"작업-목표 연결 확인" ~en:"Check Task link"
      in
      say (Reply_action_ack { label; ack_scope = Ack_close_modal_and_refresh;
                              for_modal = Some (Nav.Task_link_goal { task_id }); result })
  | Post_goal_measure { request; modal_submission_id } ->
      let result =
        read_mcp ~method_:"tools/call" ~tool_name:(Some Wire_goal_record.tool_name)
          (Wire_goal_record.decode request)
      in
      let target : Nav.goal_measure_target =
        { goal_id = request.goal_id; criterion_revision = request.criterion_revision;
          workspace_base_path = request.expected_workspace.base_path;
          workspace_masc_root = request.expected_workspace.masc_root }
      in
      say (Reply_goal_measure { modal_submission_id; target; result })
  | Post_goal_upsert { id; _ } ->
      mcp_from_modal "masc_goal_upsert" (Nav.Goal_upsert_form id)
        (match id with
        | Some _ -> Say.make ~ko:"목표 수정 완료" ~en:"Goal updated"
        | None -> Say.make ~ko:"목표 생성 완료" ~en:"Goal created")
  | Post_board_author { post_id; modal_submission_id; version; change } ->
      let result = read (Wire_board.decode_author_change version change) in
      say (Reply_board_author { post_id; modal_submission_id; result })
  | Post_board_pin { post_id; node_id; pinned } ->
      let label =
        if pinned then Say.make ~ko:"게시글 고정됨" ~en:"Post pinned"
        else Say.make ~ko:"게시글 고정 해제됨" ~en:"Post unpinned"
      in
      let result =
        Result.bind
          (read (Wire_board_mutation.pin ~post_id ~node_id ~pinned))
          (function
            | Wire_board_mutation.Pin_confirmed -> Ok ()
            | Wire_board_mutation.Pin_refused detail ->
                Error (Msg.Http_error { status = 400; body = detail; api_error = None }))
      in
      say (Reply_action_ack { label; ack_scope = Ack_refresh_view; for_modal = None; result })
  | Post_board_delete { post_id; node_id; modal_submission_id } ->
      let result =
        Result.bind
          (read (Wire_board_mutation.delete ~node_id))
          (function
            | Wire_board_mutation.Delete_outcome outcome -> Ok outcome
            | Wire_board_mutation.Delete_refused detail ->
                Error (Msg.Http_error { status = 400; body = detail; api_error = None }))
      in
      say (Reply_board_delete { post_id; modal_submission_id; result })
  | Post_keeper_lifecycle { keeper; op; req_seq; modal_submission_id; _ } ->
      let refusal status =
        match op with
        | Wire_keeper_lifecycle.Keeper_up when status = 400 ->
            Some (Wire_keeper_lifecycle.decode_up_failure ~keeper)
        | Keeper_clear _ when status = 400 || status = 500 ->
            Some (Wire_keeper_lifecycle.decode_clear_failure ~keeper ~status)
        | Keeper_boot | Keeper_shutdown | Keeper_reset | Keeper_up | Keeper_clear _
        | Keeper_pause | Keeper_resume _ | Keeper_wakeup -> None
      in
      let result = read_refusals (Wire_keeper_lifecycle.decode_keeper_lifecycle_reply ~keeper ~op)
          ~refusal in
      say (Reply_keeper_lifecycle { keeper; op; req_seq; modal_submission_id; result })
  | Post_keeper_purge { keeper; submission_id; _ } ->
      let result = read (Wire_keeper_lifecycle.decode_keeper_purge ~keeper) in
      say (Reply_keeper_purge { keeper; submission_id; result })
  | Post_lane_addon_attach
      { manifest_path; expected_execution_revision; run_id; binding; submission_id } ->
      addon_changed ?submission_id
        (Wire_addon_mutation.decode_attach ~manifest_path ~expected_execution_revision ~run_id ~binding)
  | Post_lane_addon_detach target ->
      let answer = match target with
        | Nav.Detach_worker instance_id ->
            addon_result (Wire_addon_detach.decode ~instance_id) |> Result.map (detach_label ~instance_id)
        | Nav.Remove_inactive file ->
            addon_result (Wire_addon_detach.decode_removal file) |> Result.map (function
              | Wire_addon_detach.Owner_recheck {durable=true} ->
                  Say.make ~ko:"등록 파일을 삭제했습니다. 소유자 기록을 다시 확인하세요."
                    ~en:"Declaration removed. Check its ownership record."
              | Owner_recheck {durable=false} ->
                  Say.make ~ko:"등록 파일을 삭제했습니다. 디스크 반영과 소유자 기록을 다시 확인하세요."
                    ~en:"Declaration removed. Check disk durability and ownership."
              | Wire_addon_detach.Durable ->
                  Say.make ~ko:"꺼진 Add-on의 등록 파일을 삭제했습니다."
                    ~en:"Removed the disabled Add-on's declaration."
              | Unconfirmed ->
                  Say.make ~ko:"등록 파일을 삭제했지만 디스크 반영은 확인하지 못했습니다."
                    ~en:"Declaration removed. Disk durability is unconfirmed.")
      in
      let label = match answer with
        | Ok message -> message
        | Error _ -> Say.make ~ko:"Add-on 해제 결과 미확인" ~en:"Add-on removal unconfirmed"
      in
      say (Reply_action_ack {
        label; ack_scope = Ack_close_modal_and_refresh;
        for_modal = Some (Nav.Addon_detach_confirm { target; title = "" });
        result = Result.map (fun _ -> ()) answer })
  | Post_lane_addon_action { instance_id; request_id; submission_id; _ } ->
      let result = addon_result (Wire_lane_addons.decode_addon_action_receipt ~instance_id ~request_id) in
      say (Reply_lane_addon_action_receipt { instance_id; request_id; submission_id; operation = `Post; result })
  | Post_lane_addon_ask_answer { declaration_id; ask_id; _ } ->
      let result = read Wire_lane_addons.decode_lane_addon_ask_answer in
      say (Reply_lane_addon_ask_answer { declaration_id; ask_id; result })
  | Post_keeper_checkpoints { keeper; action = `Preview_purge | `Apply_purge } ->
      let result = read Wire_keeper_checkpoints.decode_checkpoint_purge_result in
      say (Reply_keeper_checkpoint_purge { keeper; result })
  | Post_keeper_checkpoints { keeper; action = `Delete_history _ } ->
      let result = read Wire_keeper_checkpoints.decode_checkpoint_delete_result in
      say (Reply_keeper_checkpoint_delete { keeper; result })
  | Post_discord_reply { request; workspace } ->
      let result = read (Wire_discord_reply.decode request) in
      say (Reply_discord_reply { request; workspace; result })
  | Post_keeper_operator_note { keeper; text; modal_submission_id } ->
      let result = read (Wire_keeper_control.decode_operator_note_write ~keeper ~text) in
      say (Reply_keeper_operator_note_saved { keeper; modal_submission_id; result })
  | Post_keeper_run_next { keeper; request_id; interrupt_token } ->
      let result = read (Wire_keeper_control.decode_keeper_run_next ~keeper ~request_id ~interrupt_token) in
      say (Reply_keeper_run_next { keeper; request_id; result })
  | Post_gate_resolution_policy { id; approved; remember_rule; rule_expires_at; _ } ->
      gate_decided ~id ~approved ~remember_rule ~rule_expires_at
  | Post_gate_mode { external_lane; mode } ->
      let decode = Wire_gate_mutation.decode_mode_change ~mode in
      let mode = Wire_gate.gate_mode_to_string mode in
      gate_changed Gate_requests decode
        (if external_lane then
           Say.make
             ~ko:("외부 서비스 Gate 모드 변경됨: " ^ mode)
             ~en:("External Gate mode set: " ^ mode)
         else
           Say.make
             ~ko:("작업 공간 게이트 모드 변경됨: " ^ mode)
             ~en:("Workspace Gate mode set: " ^ mode))
  | Post_gate_rule_delete { id } ->
      gate_changed Gate_requests (Wire_gate_mutation.decode_rule_deletion ~id)
        (Say.make
           ~ko:("Always-Approve 규칙 삭제됨: " ^ id)
           ~en:("Always-Approve rule deleted: " ^ id))
  | Post_gate_retry { meta; _ } ->
      gate_changed Gate_requests (Wire_gate_mutation.decode_retry ~id:meta.id)
        (Say.make
           ~ko:("Auto-Judge 재시도 요청됨: " ^ meta.id)
           ~en:("Auto-Judge retry requested: " ^ meta.id))
  | Post_keeper_tool_approval_mode { keeper; mode } ->
      let decode = Wire_gate_mutation.decode_keeper_mode_change ~keeper ~mode in
      let mode = Wire_gate.keeper_tool_approval_mode_to_string mode in
      gate_changed Approval_modes decode
        (Say.make
           ~ko:(Printf.sprintf "Keeper 승인 모드 변경됨: %s=%s" keeper mode)
           ~en:(Printf.sprintf "Keeper approval mode set: %s=%s" keeper mode))
  | Post_hitl_ack_uncertain { keeper; consume_id } ->
      gate_changed Late_approvals (Wire_gate_mutation.decode_ack_uncertain ~keeper ~consume_id)
        (Say.make
           ~ko:("불확실 늦은 승인 확인됨: " ^ consume_id)
           ~en:("Uncertain late-approval acknowledged: " ^ consume_id))
  | Post_hitl_late_approval_restore ->
      gate_changed Late_approvals Wire_gate_mutation.decode_late_restore
        (Say.make ~ko:"늦은 승인 저널 복원 완료" ~en:"Late-approval journal restored")
  | Post_mcp_tools_list _ ->
      unless_running t.Executor_state.mcp_tools_list_in_flight (fun () ->
          read_mcp ~method_:"tools/list" ~tool_name:None Wire_mcp_tools.decode_mcp_tools_list)
      |> Option.iter (fun result -> say (Reply_mcp_tools_list result))
  | Post_mcp_tools_call { rpc_id; tool_name; _ } ->
      let result =
        read_mcp ~method_:"tools/call" ~tool_name:(Some tool_name)
          (Wire_mcp_tools.decode_mcp_tools_call_result ~tool_name)
      in
      say (Reply_mcp_tools_call { rpc_id; tool_name; result })
  | Post_skill_editor_read { reference; reference_json } ->
      Skill_reads.run t.Executor_state.skill_reads ~epoch ~reference ~reference_json (fun () ->
          read Wire_skills.decode_skill_editor_loaded)
      |> Option.iter (fun result ->
             say (Reply_skill_editor_loaded { reference; reference_json; result }))
  | Post_skill_editor_preview_new { preview_id; _ } ->
      let result = read Wire_skills.decode_skill_editor_preview in
      say (Reply_skill_editor_preview_new { preview_id; result })
  | Post_skill_editor_create { source_id; package_id = reference; modal_submission_id; _ } ->
      let request = Wire_skills.Create_skill { source_id; package_id = reference } in
      let result = read (Wire_skills.decode_skill_editor_outcome ~request) in
      say (Reply_skill_editor_outcome { modal_submission_id; action = `Create; reference; result })
  | Post_skill_editor_preview { reference; reference_json; _ } ->
      let result = read Wire_skills.decode_skill_editor_preview in
      say (Reply_skill_editor_preview { reference; reference_json; result })
  | Post_skill_editor_save { reference; reference_json; modal_submission_id; _ } ->
      let request = Wire_skills.Save_skill reference_json in
      let refusal = function
        | 500 -> Some (Wire_skills.decode_skill_save_failure ~requested:reference_json)
        | _ -> None
      in
      let result = read_refusals (Wire_skills.decode_skill_editor_outcome ~request) ~refusal in
      say (Reply_skill_editor_outcome { modal_submission_id; action = `Save; reference; result })
  | Post_skills_refresh ->
      say (Reply_skills_refreshed (read Wire_skills.decode_skill_refresh_receipt))
  | Post_prompt_override { write; modal_submission_id } ->
      let result = read (Wire_prompts.decode_write_outcome write) in
      say (Reply_prompt_override { modal_submission_id; write; result })
  | Post_wiki_page { save; modal_submission_id } ->
      if Executor_state.sender_is_current t ~epoch ~sender then begin
        let result = read Wire_wiki.decode_wiki_save in
        (* A late receipt still settles its own draft. Its page and status
           belong only to the connection that sent the write. *)
        (match result with
         | Ok (Wire_wiki.Wiki_saved _) ->
             Executor_state.forget_saved_wiki_draft t ~endpoint:sender save
         | Ok (Wire_wiki.Wiki_moved _ | Wire_wiki.Wiki_refused _) | Error _ -> ());
        if Executor_state.sender_is_current t ~epoch ~sender then
          say (Reply_wiki_save { modal_submission_id; save; result })
      end
  | Post_preset_save { name; _ } ->
      preset_changed ~submission_id:None name ~ko:"프리셋 저장" ~en:"Preset saved"
        Wire_presets.decode_preset_saved
  | Post_preset_create { name; submission_id; _ } ->
      preset_changed ~submission_id name ~ko:"프리셋 생성" ~en:"Preset created"
        Wire_presets.decode_preset_saved
  | Post_preset_restore { name } ->
      let result = read (Wire_presets.decode_preset_restore_report ~name) in
      say (Reply_preset_restore { name; result })
  | Post_preset_delete { name } ->
      preset_changed ~submission_id:None name ~ko:"프리셋 삭제" ~en:"Preset deleted"
        Wire_presets.decode_preset_deleted
  | Post_lane_addon_declaration_save
      { mode; file_name; source_text; expected_source_revision; submission_id } ->
      let result =
        read (Wire_lane_addons.decode_addon_declaration_receipt
                ~mode ~file_name ~source_text ~expected_source_revision)
      in
      say (Reply_lane_addon_declaration_saved { file_name; submission_id; result })
  | Post_lane_addon_observe { instance_id } ->
      addon_changed (Wire_addon_mutation.decode_observe ~instance_id)
  | Post_lane_addon_retain { instance_id } ->
      addon_changed (Wire_addon_mutation.decode_retain ~instance_id)
  | Post_lane_addon_evidence { instance_id; row_ids; keeper_name; broadcast; request_id } ->
      addon_changed
        (Wire_addon_mutation.decode_evidence ~instance_id ~row_ids ~keeper_name ~broadcast ~request_id)
  | Post_lane_addon_operator { instance_id; mode; _ } ->
      let mode_label =
        match mode with Operator_describe -> "describe" | Operator_invoke _ -> "invoke"
      in
      say (Reply_lane_addon_operator { instance_id; mode_label; result = read Result.ok })
  | Post_browser_scene { client_id; tab_id; view } ->
      let result = read (Wire_browser_lane.decode_browser_scene_response ~client_id ~tab_id ~view) in
      say (Reply_browser_scene { client_id; tab_id; result })
  | Post_browser_screenshot { client_id; tab_id } ->
      let result = read (Wire_browser_lane.decode_browser_screenshot_response ~client_id ~tab_id) in
      say (Reply_browser_screenshot { client_id; tab_id; result })
  | Post_browser_command _ -> browser_reply ~modal_submission_id:None Command
  | Post_browser_interact { client_id; tab_id; action; expected_url; modal_submission_id; _ } ->
      browser_reply ~modal_submission_id (Interaction { client_id; tab_id; action; expected_url })

let execute_post t ~epoch req =
  let sender = Executor_state.current_endpoint t in
  Executor_state.fork_safe t (fun () -> post t ~epoch ~sender req)

(* A form waits for these, so whatever stops one is told as its answer. *)
let read_or_say_why t ~decode send =
  let read () =
    let* (response : Masc_http_client.response) =
      send ~io:t.Executor_state.io ~clock:t.Executor_state.clock
        (Executor_state.current_endpoint t)
      |> Result.map_error Executor_http.msg_error_of_http
    in
    Executor_http.decode_raw_json t ~decode:(decode ~status:response.status) response.body
  in
  let stopped why = Error (Msg.Transport (Health.Other_io why)) in
  match read () with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
  | exception Io_domain.Closed -> stopped "IO domain closed"
  | exception ex -> stopped (Printexc.to_string ex)

let put t ~epoch (req : Cmd.put_request) =
  let path = Cmd.put_request_path req in
  let body = Yojson.Safe.to_string (Cmd.put_request_body req) in
  let say = publish_reply t ~epoch in
  let read decode =
    read_or_say_why t ~decode (fun ~io ~clock endpoint ->
        Http_client.put_response ~io ~clock ~timeout_sec:Cmd.standard_timeout_sec
          ~content_type:"application/json" ~body endpoint ~path)
  in
  match req with
  | Put_ma_setup_account_key { provider_account_id; _ } ->
      let result = read (Wire_account.decode_key_replace_response ~provider_account_id) in
      say (Reply_ma_setup_account_key_replace { provider_account_id; result })

let delete t ~epoch (req : Cmd.delete_request) =
  let path = Cmd.delete_request_path req in
  let say = publish_reply t ~epoch in
  let read ~timeout_sec decode =
    read_or_say_why t ~decode (fun ~io ~clock endpoint ->
        Http_client.delete_response ~io ~clock ~timeout_sec endpoint ~path)
  in
  match req with
  | Delete_skill_editor { reference; reference_json; modal_submission_id; _ } ->
      let body = Yojson.Safe.to_string (Cmd.delete_request_body req) in
      let request = Wire_skills.Delete_skill reference_json in
      let result =
        read_or_say_why t ~decode:(fun ~status:_ -> Wire_skills.decode_skill_editor_outcome ~request)
          (fun ~io ~clock endpoint ->
            Http_client.delete_response ~io ~clock ~content_type:"application/json" ~body endpoint
              ~path)
      in
      say (Reply_skill_editor_outcome { modal_submission_id; action = `Delete; reference; result })
  | Delete_ma_setup_account_key { provider_account_id } ->
      let result =
        read ~timeout_sec:Cmd.standard_timeout_sec
          (Wire_account.decode_key_remove_response ~provider_account_id)
      in
      say (Reply_ma_setup_account_key_remove { provider_account_id; result })
  | Delete_auth_keeper_conversation { keeper_id; conversation_id } ->
      let result =
        read ~timeout_sec:Wire_personal_keepers.delete_timeout_sec
          (fun ~status:_ -> Wire_personal_keepers.decode_deleted_conversation
             ~expected_conversation_id:conversation_id)
      in
      say (Reply_auth_keeper_conversation_delete { keeper_id; conversation_id; result })

let execute_put t ~epoch req = Executor_state.fork_safe t (fun () -> put t ~epoch req)
let execute_delete t ~epoch req = Executor_state.fork_safe t (fun () -> delete t ~epoch req)
