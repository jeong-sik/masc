open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* ---------- Inline Action & /btw Side-Query Modal ---------- *)

let inline_action_title ~lang (kind : Nav.inline_action_kind) =
  match kind with
  | Nav.Board_goal_proposal ->
      Say.resolve lang
        (Say.make ~ko:"#goals 보드 제안 작성" ~en:"Board #goals Proposal")
  | Nav.Goal_confirmation_proof ->
      Say.resolve lang
        (Say.make ~ko:"목표 완료 확정 증명 입력"
           ~en:"Goal Confirmation Proof")
  | Nav.Memory_act_form ->
      Say.resolve lang
        (Say.make ~ko:"사서 기억 복구 (/memory/act)" ~en:"Memory Recovery Act")
  | Nav.Wiki_edit_form ->
      Say.resolve lang (Say.make ~ko:"위키 문서 편집" ~en:"Edit Wiki Page")
  | Nav.Fusion_launch_form ->
      Say.resolve lang (Say.make ~ko:"퓨전 패널 실행" ~en:"Launch Fusion Panel")
  | Nav.Runtime_assign_form ->
      Say.resolve lang
        (Say.make ~ko:"키퍼 런타임 배정 / 기본 경로"
           ~en:"Assign Keeper Runtime / Default Route")
  | Nav.Setup_account_key_form ->
      Say.resolve lang
        (Say.make ~ko:"프로바이더 API 키 등록" ~en:"Register Provider API Key")
  | Nav.Setup_login_start_form ->
      Say.resolve lang
        (Say.make ~ko:"공식 CLI 계정 로그인" ~en:"Start Official CLI Login")
  | Nav.Ma_provider_login_form ->
      Say.resolve lang
        (Say.make ~ko:"다중 계정 CLI 로그인" ~en:"Multi-Account CLI Login")
  | Nav.Ma_provider_key_add_form ->
      Say.resolve lang
        (Say.make ~ko:"개인 프로바이더 API 키 등록"
           ~en:"Register Personal Provider API Key")
  | Nav.Ma_provider_key_replace_form { provider_account_id; integration_id } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "개인 API 키 교체 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Rotate Personal API Key · %s (%s)" integration_id
                provider_account_id))
  | Nav.Ma_provider_key_remove_confirm { provider_account_id; integration_id } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "개인 API 키 계정 삭제 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Remove Personal Key Account · %s (%s)"
                integration_id provider_account_id))
  | Nav.Ma_provider_verify_form { provider_account_id; integration_id } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "프로바이더 계정 검증 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Verify Provider Account · %s (%s)" integration_id
                provider_account_id))
  | Nav.Ma_keeper_create_form ->
      Say.resolve lang
        (Say.make ~ko:"개인 키퍼 생성" ~en:"Create Personal Keeper")
  | Nav.Ma_keeper_assign_form { keeper_id } ->
      Say.resolve lang
        (Say.make
           ~ko:("런타임 배정 · " ^ keeper_id)
           ~en:("Assign Runtime · " ^ keeper_id))
  | Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id } ->
      let target =
        match expected_conversation_id with
        | Some id -> keeper_id ^ " · " ^ id
        | None -> keeper_id
      in
      Say.resolve lang
        (Say.make
           ~ko:("메시지 전송 · " ^ target)
           ~en:("Send Turn · " ^ target))
  | Nav.Btw_query ->
      Say.resolve lang (Say.make ~ko:"임시 질문 (/btw)" ~en:"Side-Query (/btw)")
  | Nav.Gate_reject id ->
      Say.resolve lang
        (Say.make ~ko:("게이트 거절 · " ^ id) ~en:("Gate Reject · " ^ id))
  | Nav.Verification_reject id ->
      Say.resolve lang
        (Say.make ~ko:("검증 거절 · " ^ id) ~en:("Verification Reject · " ^ id))
  | Nav.Harness_overrule id ->
      Say.resolve lang
        (Say.make ~ko:("판정 재정의 · " ^ id) ~en:("Harness Overrule · " ^ id))
  | Nav.Task_cancel id ->
      Say.resolve lang
        (Say.make ~ko:("작업 취소 · " ^ id) ~en:("Cancel Task · " ^ id))
  | Nav.Goal_drop id ->
      Say.resolve lang
        (Say.make ~ko:("목표 중단(Drop) · " ^ id) ~en:("Drop Goal · " ^ id))
  | Nav.Schedule_form ->
      Say.resolve lang (Say.make ~ko:"새 일정 생성" ~en:"Create Schedule")
  | Nav.Connector_form ->
      Say.resolve lang (Say.make ~ko:"새 커넥터 연결" ~en:"Add Connector")
  | Nav.Repo_add_form ->
      Say.resolve lang (Say.make ~ko:"저장소 추가" ~en:"Add Repository")
  | Nav.Board_new_post ->
      Say.resolve lang (Say.make ~ko:"보드 새 글 작성" ~en:"New Board Post")
  | Nav.Board_comment { post_id; parent_id } -> (
      match parent_id with
      | Some pid ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "대댓글 작성 (%s)" pid)
               ~en:(Printf.sprintf "Reply to Comment (%s)" pid))
      | None ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "타래 댓글 작성 (%s)" post_id)
               ~en:(Printf.sprintf "Add Comment (%s)" post_id)))
  | Nav.Github_token_form keeper ->
      Say.resolve lang
        (Say.make
           ~ko:("GitHub PAT 등록 (마스킹) · " ^ keeper)
           ~en:("GitHub PAT Token (Masked) · " ^ keeper))
  | Nav.Code_finder_form ->
      Say.resolve lang (Say.make ~ko:"코드 파일 퍼지 검색" ~en:"Fuzzy File Finder")
  | Nav.Code_search_form ->
      Say.resolve lang (Say.make ~ko:"워크스페이스 코드 검색 (rg)" ~en:"Workspace Code Search")
  | Nav.Runtime_lane_create ->
      Say.resolve lang
        (Say.make ~ko:"새 런타임 레인 생성" ~en:"Create Runtime Lane")
  | Nav.Runtime_lane_edit { lane_id; exact_output; _ } ->
      let prefix = if exact_output then "exact/" else "" in
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "레인 후보 편집 · %s%s" prefix lane_id)
           ~en:(Printf.sprintf "Edit Lane Candidates · %s%s" prefix lane_id))
  | Nav.Runtime_lane_delete { lane_id; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:("레인 삭제 확인 · " ^ lane_id)
           ~en:("Delete Runtime Lane · " ^ lane_id))
  | Nav.Task_create_form ->
      Say.resolve lang (Say.make ~ko:"새 작업 생성" ~en:"Create Task")
  | Nav.Task_transition_form { task_id } ->
      Say.resolve lang
        (Say.make ~ko:("작업 상태 전환 · " ^ task_id)
           ~en:("Transition Task · " ^ task_id))
  | Nav.Task_link_goal { task_id } ->
      Say.resolve lang
        (Say.make ~ko:("작업 → 목표 연결 · " ^ task_id)
           ~en:("Link Task to Goal · " ^ task_id))
  | Nav.Goal_upsert_form None ->
      Say.resolve lang (Say.make ~ko:"새 목표 생성" ~en:"Create Goal")
  | Nav.Goal_upsert_form (Some goal_id) ->
      Say.resolve lang
        (Say.make ~ko:("목표 편집 · " ^ goal_id) ~en:("Edit Goal · " ^ goal_id))
  | Nav.Board_delete_post { post_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("게시글 삭제 확인 · " ^ post_id)
           ~en:("Delete Board Post · " ^ post_id))
  | Nav.Keeper_lifecycle_form { keeper } ->
      Say.resolve lang
        (Say.make ~ko:("키퍼 라이프사이클 · @" ^ keeper)
           ~en:("Keeper Lifecycle · @" ^ keeper))
  | Nav.Keeper_purge_confirm { keeper } ->
      Say.resolve lang
        (Say.make ~ko:("키퍼 영구 삭제 · @" ^ keeper)
           ~en:("Purge Keeper · @" ^ keeper))
  | Nav.Addon_attach_form ->
      Say.resolve lang
        (Say.make ~ko:"레인 애드온 연결 (Attach)" ~en:"Attach Lane Addon")
  | Nav.Addon_detach_confirm { title; _ } ->
      Say.resolve lang
        (Say.make ~ko:("애드온 분리 확인 · " ^ title)
           ~en:("Detach Lane Addon · " ^ title))
  | Nav.Addon_invoke_action { instance_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("애드온 액션 호출 · " ^ instance_id)
           ~en:("Invoke Addon Action · " ^ instance_id))
  | Nav.Setup_login_input_form { login_id } ->
      Say.resolve lang
        (Say.make ~ko:("OAuth 로그인 입력 · " ^ login_id)
           ~en:("OAuth Login Input · " ^ login_id))
  | Nav.Keeper_control_confirm { keeper; action } -> (
      match action with
      | Nav.Keeper_act_shutdown ->
          Say.resolve lang
            (Say.make ~ko:("키퍼 종료 확인 · " ^ keeper)
               ~en:("Confirm Keeper Shutdown · " ^ keeper))
      | Nav.Keeper_act_reset ->
          Say.resolve lang
            (Say.make ~ko:("키퍼 리셋 확인 · " ^ keeper)
               ~en:("Confirm Keeper Reset · " ^ keeper))
      | Nav.Keeper_act_apply_purge ->
          Say.resolve lang
            (Say.make ~ko:("체크포인트 정리 적용 확인 · " ^ keeper)
               ~en:("Confirm Checkpoint Purge · " ^ keeper))
      | Nav.Keeper_act_delete_history ->
          Say.resolve lang
            (Say.make ~ko:("체크포인트 이력 삭제 확인 · " ^ keeper)
               ~en:("Confirm Checkpoint History Delete · " ^ keeper)))
  | Nav.Keeper_clear_form keeper ->
      Say.resolve lang
        (Say.make ~ko:("키퍼 대화 이력 초기화 · " ^ keeper)
           ~en:("Clear Keeper History · " ^ keeper))
  | Nav.Discord_reply_form { message_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("Discord 원본 답장 · " ^ message_id)
           ~en:("Reply to Discord message · " ^ message_id))
  | Nav.Keeper_operator_note_form keeper ->
      Say.resolve lang
        (Say.make ~ko:("다음 턴 운영자 노트 · " ^ keeper)
           ~en:("Next-Turn Operator Note · " ^ keeper))
  | Nav.Tool_execute_form { tool_name = Some tool_name; _ } ->
      Say.resolve lang
        (Say.make ~ko:("MCP 도구 실행 · " ^ tool_name)
           ~en:("Execute MCP Tool · " ^ tool_name))
  | Nav.Tool_execute_form { tool_name = None; _ } ->
      Say.resolve lang (Say.make ~ko:"MCP 도구 실행" ~en:"Execute MCP Tool")
  | Nav.Skill_create_form ->
      Say.resolve lang (Say.make ~ko:"새 스킬 생성" ~en:"Create New Skill")
  | Nav.Skill_edit_form { reference } ->
      Say.resolve lang
        (Say.make ~ko:("스킬 편집 · " ^ reference) ~en:("Edit Skill · " ^ reference))
  | Nav.Skill_delete_confirm { reference } ->
      Say.resolve lang
        (Say.make ~ko:("스킬 삭제 확인 · " ^ reference)
           ~en:("Confirm Skill Delete · " ^ reference))
  | Nav.Prompt_override_form { key } ->
      Say.resolve lang
        (Say.make ~ko:("프롬프트 오버라이드 · " ^ key)
           ~en:("Prompt Override · " ^ key))
  | Nav.Preset_create_form ->
      Say.resolve lang (Say.make ~ko:"새 프리셋 생성" ~en:"Create Prompt Preset")
  | Nav.Runtime_param_set_form { param_key } ->
      Say.resolve lang
        (Say.make ~ko:("런타임 파라미터 설정 · " ^ param_key)
           ~en:("Set Runtime Param · " ^ param_key))
  | Nav.Default_route_edit ->
      Say.resolve lang (Say.make ~ko:"기본 런타임 변경" ~en:"Edit Default Runtime")
  | Nav.Lane_rename_form { lane } ->
      Say.resolve lang
        (Say.make ~ko:("레인 이름 변경 · " ^ lane) ~en:("Rename Lane · " ^ lane))
  | Nav.Addon_decl_form { file_name; mode; _ } ->
      let m_ko, m_en =
        match mode with `Create -> ("생성", "Create") | `Save -> ("편집", "Edit")
      in
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "애드온 선언 %s · %s" m_ko file_name)
           ~en:(Printf.sprintf "%s Addon Declaration · %s" m_en file_name))
  | Nav.Addon_act_form { instance_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("애드온 액션 실행 · " ^ instance_id)
           ~en:("Run Addon Action · " ^ instance_id))
  | Nav.Browser_interact_form { tab_id; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "브라우저 인터랙션 · #%d" tab_id)
           ~en:(Printf.sprintf "Browser Interact · #%d" tab_id))

let form_of_inline_modal (modal : Model.inline_modal_state) =
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        let validators = if f.required then [ Form.Required ] else [] in
        let value =
          if f.secret then Form.secret_val f.value
          else if Model.modal_field_multiline f then Form.Multiline_val f.value
          else Form.Text_val f.value
        in
        let help = Model.modal_field_help ~key:f.key in
        Form.make_field ~key:f.key ~label:f.label ?help ~validators
          ~provenance:Form.Prov_tui_pref ~reload_scope:Form.Hot_reload value)
      modal.fields
  in
  let st = Form.create fields in
  let n = Array.length st.fields in
  let focused =
    if n <= 0 then 0 else Int.max 0 (Int.min (n - 1) modal.active_field)
  in
  { st with focused; editing = not modal.submitting }

(* One row for the counts, then one per file on the open reply form. *)
let discord_file_rows (model : Model.t) kind =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  match Update_nav.discord_reply_files model kind with
  | [] ->
      [ ( `Hint
        , say ~ko:"첨부: [Ctrl+V] 클립보드 이미지 또는 파일 경로 붙여넣기"
            ~en:"Attachments: [Ctrl+V] clipboard image or paste file path" )
      ]
  | files ->
      (* The counts head the list, so a short window hides no file's state. *)
      let count wanted =
        List.length
          (List.filter
             (fun (file : Discord_reply_store.file) -> wanted file.upload)
             files)
      in
      let uploading =
        count (function
          | Discord_reply_store.Uploading -> true
          | Discord_reply_store.Uploaded _
          | Discord_reply_store.Upload_failed _ -> false)
      in
      let failed =
        count (function
          | Discord_reply_store.Upload_failed _ -> true
          | Discord_reply_store.Uploading
          | Discord_reply_store.Uploaded _ -> false)
      in
      let total = List.length files in
      let limit = Wire_discord_reply.max_files in
      let header =
        say
          ~ko:
            (Printf.sprintf
               "첨부 %d/%d · 업로드 중 %d · 실패 %d · [Ctrl+D] 빼기" total
               limit uploading failed)
          ~en:
            (Printf.sprintf
               "Files %d/%d · uploading %d · failed %d · [Ctrl+D] remove"
               total limit uploading failed)
      in
      let row (file : Discord_reply_store.file) =
        match file.upload with
        | Discord_reply_store.Uploading ->
            ( `Waiting
            , say ~ko:("업로드 중: " ^ file.name)
                ~en:("Uploading: " ^ file.name) )
        | Discord_reply_store.Uploaded attachment ->
            (`Ready, Wire_attachment.format_chip attachment)
        | Discord_reply_store.Upload_failed reason ->
            let reason = Say.resolve model.lang reason in
            ( `Broken
            , say
                ~ko:(Printf.sprintf "실패: %s · %s" file.name reason)
                ~en:(Printf.sprintf "Failed: %s · %s" file.name reason) )
      in
      (`Hint, header) :: List.map row files

(* The rows under the Discord reply form: its files while it takes a reply, and
   the duplicate warning while it offers to drop an unrecorded operation. *)
let discord_reply_rows (model : Model.t) kind (modal : Model.inline_modal_state) =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  if
    Option.is_none (Discord_reply_store.target_of_form kind) || modal.submitting
  then []
  else
    let attempt = Update_nav.discord_reply_attempt model kind in
    match Discord_reply_store.discard_outcome attempt with
    | Some outcome ->
        let warnings =
          [ ( `Warning
            , say ~ko:"버리기 전에 Discord 원본을 확인하세요."
                ~en:"Check Discord before you drop this reply." )
          ; ( `Warning
            , say ~ko:"앞선 요청이 늦게 도착하면 답장이 두 번 올라갈 수 있습니다."
                ~en:"A late request can post the reply twice." )
          ]
        in
        (match outcome with
         | Discord_reply_store.Refills_form -> warnings
         | Discord_reply_store.Empties_form ->
             warnings
             @ [ ( `Warning
                 , say ~ko:"연결이 바뀌어 보냈던 글과 파일은 사라집니다. 버리면 다시 써야 합니다."
                     ~en:"The connection changed, so the text and files are gone. Dropping means writing again." )
               ])
    | None ->
        if Discord_reply_store.can_resend attempt then
          [ ( `Warning
            , say ~ko:"Enter 로 같은 작업을 다시 보내는 것이 안전합니다."
                ~en:"Resending the same operation with Enter is the safe way." )
          ; ( `Hint
            , say ~ko:"서버가 다시 보낸 요청을 거절하면 그때 버리고 새로 쓸 수 있습니다."
                ~en:"If the server refuses the resend, you can drop it and write again." )
          ]
        else if List.is_empty modal.fields then []
        else discord_file_rows model kind

let render_inline_action_modal grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~kind =
  let lang = model.lang in
  let modal =
    match model.inline_modal with
    | Some m -> m
    | None -> Model.inline_modal_for kind
  in
  let discord_status =
    Update_nav.discord_reply_attempt model kind
    |> Option.map Discord_reply_store.status
  in
  let discord_rows = discord_reply_rows model kind modal in
  let focused_field = List.nth_opt modal.fields modal.active_field in
  let has_focused_help =
    match focused_field with
    | Some f -> Option.is_some (Model.modal_field_help ~key:f.key)
    | None -> false
  in
  let editing =
    not modal.submitting
    &&
    (not (Nav.equal_inline_action_kind kind Nav.Btw_query)
    ||
    match model.drafts.btw with
    | Drafts.Btw_idle -> true
    | Drafts.Btw_sending _ | Drafts.Btw_streaming _ | Drafts.Btw_answered _
    | Drafts.Btw_failed _ -> false)
  in
  let multiline_field =
    match focused_field with
    | Some field when editing && Model.modal_field_multiline field -> Some field
    | Some _ | None -> None
  in
  let extra_text_rows =
    match multiline_field with
    | Some field -> Form.inline_text_rows field.value - 1
    | None -> 0
  in
  let w = Int.min (Int.max 0 (rect.w - 4)) 84 in
  let desired_h =
    match kind with
    | Nav.Btw_query -> (
        match model.drafts.btw with
        | Drafts.Btw_idle | Drafts.Btw_sending _ ->
            7 + if Option.is_some modal.error then 1 else 0
        | Drafts.Btw_streaming _ | Drafts.Btw_answered _ | Drafts.Btw_failed _ ->
            Int.min (Int.max 13 (rect.h * 65 / 100)) (Int.max 7 (rect.h - 4)))
    | Nav.Code_finder_form -> 14 + if has_focused_help then 1 else 0
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Harness_overrule _
    | Nav.Task_cancel _
    | Nav.Goal_drop _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Goal_confirmation_proof
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Fusion_launch_form
    | Nav.Runtime_assign_form
    | Nav.Setup_account_key_form
    | Nav.Setup_login_start_form
    | Nav.Ma_provider_login_form
    | Nav.Ma_provider_key_add_form
    | Nav.Ma_provider_key_replace_form _
    | Nav.Ma_provider_key_remove_confirm _
    | Nav.Ma_provider_verify_form _
    | Nav.Ma_keeper_create_form
    | Nav.Ma_keeper_assign_form _
    | Nav.Ma_keeper_turn_form _
    | Nav.Board_comment _
    | Nav.Github_token_form _
    | Nav.Code_search_form
    | Nav.Keeper_control_confirm _
    | Nav.Keeper_clear_form _
    | Nav.Keeper_operator_note_form _
    | Nav.Discord_reply_form _
    | Nav.Tool_execute_form _
    | Nav.Skill_create_form
    | Nav.Skill_edit_form _
    | Nav.Skill_delete_confirm _
    | Nav.Prompt_override_form _
    | Nav.Preset_create_form
    | Nav.Runtime_param_set_form _
    | Nav.Default_route_edit
    | Nav.Lane_rename_form _
    | Nav.Addon_decl_form _
    | Nav.Addon_act_form _
    | Nav.Browser_interact_form _
    | Nav.Runtime_lane_create
    | Nav.Runtime_lane_edit _
    | Nav.Runtime_lane_delete _
    | Nav.Task_create_form
    | Nav.Task_transition_form _
    | Nav.Task_link_goal _
    | Nav.Goal_upsert_form _
    | Nav.Board_delete_post _
    | Nav.Keeper_lifecycle_form _
    | Nav.Keeper_purge_confirm _
    | Nav.Addon_attach_form
    | Nav.Addon_detach_confirm _
    | Nav.Addon_invoke_action _
    | Nav.Setup_login_input_form _ ->
        Int.max 7 (List.length modal.fields + 6 + if has_focused_help then 1 else 0)
  in
  let h =
    Int.min
      (Int.max 0 (rect.h - 2))
      (desired_h + extra_text_rows + List.length discord_rows)
  in
  let x = rect.x + ((rect.w - w) / 2) in
  let y = Int.max rect.y (Rect.bottom rect - h - 1) in
  let modal_r = Rect.make ~x ~y ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let title = inline_action_title ~lang kind in
    let loading_note = Option.is_some modal.note_prefill_id in
    let hotkey =
      match kind with
      | Nav.Btw_query -> (
          match model.drafts.btw with
          | Drafts.Btw_idle ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 질문 · [Esc] 취소"
                   ~en:"[Enter] Submit · [Esc] Cancel")
          | Drafts.Btw_sending _ ->
              Say.resolve lang (Say.make ~ko:"[Esc] 취소" ~en:"[Esc] Cancel")
          | Drafts.Btw_streaming _ ->
              Say.resolve lang
                (Say.make ~ko:"[↑↓] 스크롤 · [y] 복사 · [Esc] 닫기"
                   ~en:"[↑↓] Scroll · [y] Copy · [Esc] Close")
          | Drafts.Btw_answered _ ->
              Say.resolve lang
                (Say.make ~ko:"[↑↓] 스크롤 · [y] 복사 · [Enter/Esc] 닫기"
                   ~en:"[↑↓] Scroll · [y] Copy · [Enter/Esc] Close")
          | Drafts.Btw_failed _ ->
              Say.resolve lang
                (Say.make ~ko:"[Enter/Esc] 닫기" ~en:"[Enter/Esc] Close"))
      | Nav.Discord_reply_form _ ->
          if modal.submitting then Say.resolve lang (Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close")
          else if
            Discord_reply_store.can_discard
              (Update_nav.discord_reply_attempt model kind)
          then
            Say.resolve lang
              (Say.make ~ko:"[Enter] 결과 확인 · [Ctrl+D] 버리고 새 답장 · [Esc] 닫기"
                 ~en:"[Enter] Delivery status · [Ctrl+D] Drop and rewrite · [Esc] Close")
          else if
            Discord_reply_store.can_resend
              (Update_nav.discord_reply_attempt model kind)
          then
            Say.resolve lang
              (Say.make ~ko:"[Enter] 같은 작업 다시 보내기 · [Esc] 닫기"
                 ~en:"[Enter] Resend the same operation · [Esc] Close")
          else if modal.fields = [] then
            Say.resolve lang (Say.make ~ko:"[Enter] 결과 확인 · [Esc] 닫기" ~en:"[Enter] Delivery status · [Esc] Close")
          else
            Say.resolve lang (Say.make ~ko:"[Tab] 필드 · [Enter] Discord에 전송 · [Esc] 닫기" ~en:"[Tab] Field · [Enter] Send to Discord · [Esc] Close")
      | Nav.Keeper_operator_note_form _ ->
          Say.resolve lang
            (if modal.submitting then Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close"
             else if loading_note then
               Say.make ~ko:"바로 입력 · [Esc] 닫기" ~en:"Type to edit · [Esc] Close"
             else Say.make ~ko:"[Enter] 저장 · [Esc] 닫기" ~en:"[Enter] Save · [Esc] Close")
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Fusion_launch_form
      | Nav.Runtime_assign_form
      | Nav.Setup_account_key_form
      | Nav.Setup_login_start_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Github_token_form _
      | Nav.Code_finder_form
      | Nav.Code_search_form
      | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _
      | Nav.Tool_execute_form _
      | Nav.Skill_create_form
      | Nav.Skill_edit_form _
      | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Preset_create_form
      | Nav.Runtime_param_set_form _
      | Nav.Default_route_edit
      | Nav.Lane_rename_form _
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
      | Nav.Runtime_lane_create
      | Nav.Runtime_lane_edit _
      | Nav.Runtime_lane_delete _
      | Nav.Task_create_form
      | Nav.Task_transition_form _
      | Nav.Task_link_goal _
      | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _
      | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _
      | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _
      | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ ->
          Say.resolve lang
            (Say.make ~ko:"[Tab] 필드 · [Enter] 제출 · [Esc] 취소"
               ~en:"[Tab] Field · [Enter] Submit · [Esc] Cancel")
    in
    let hotkey =
      if Nav.equal_inline_action_kind modal.kind Nav.Skill_create_form then
        hotkey
        ^ Say.resolve lang
            (Say.make ~ko:" · [Ctrl+P] 미리보기" ~en:" · [Ctrl+P] Preview")
      else hotkey
    in
    let hotkey =
      if Option.is_some multiline_field then
        hotkey
        ^ Say.resolve lang
            (Say.make ~ko:" · [Shift+Enter] 줄바꿈" ~en:" · [Shift+Enter] New line")
      else hotkey
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          hotkey = Some hotkey;
          focused = true;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 48 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let acc_st = Typography.accent ~bg ~bold:true theme in
      let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let crit_st =
        Typography.status ~bg ~bold:true theme Theme.Status_critical
      in
      let padded = Card.pad_inner ~pad_x inner in
      let draw_btw_header ~style ~max_s header_txt =
        let header_txt =
          String.map (function '\r' | '\n' | '\t' -> ' ' | c -> c) header_txt
        in
        let scroll_badge =
          if max_s > 0 then
            let cur = Int.min max_s (Int.max 0 model.nav.btw_scroll_offset) in
            Printf.sprintf " [%d/%d]" cur max_s
          else ""
        in
        let bw = Grapheme.display_width scroll_badge in
        let hdr_w = Int.max 0 (padded.w - bw) in
        ignore
          (Cell_grid.put_text ~clip:padded grid ~x:padded.x ~y:padded.y ~style
             (Grapheme.truncate_to_width ~max_width:hdr_w header_txt));
        if bw > 0 && padded.w > bw + 4 then
          ignore
            (Cell_grid.put_text ~clip:padded grid
               ~x:(Rect.right padded - bw) ~y:padded.y
               ~style:(Typography.whisper ~bg theme) scroll_badge)
      in
      match kind with
      | Nav.Btw_query -> (
          match model.drafts.btw with
          | Drafts.Btw_idle ->
              let err_rows = if Option.is_some modal.error then 1 else 0 in
              let form_r =
                Rect.make ~x:inner.x ~y:inner.y ~w:inner.w
                  ~h:(Int.max 0 (inner.h - err_rows))
              in
              let form_st = form_of_inline_modal modal in
              ignore
                (Form.draw grid ~rect:form_r ~theme ~lang ~pad_x
                   ~elevated:true ~edit_cursor:model.nav.modal_edit_cursor
                   ~show_row_badges:false form_st);
              (match modal.error with
              | Some err when err_rows = 1 ->
                  let sy = Rect.bottom inner - 1 in
                  let sr = Rect.make ~x:padded.x ~y:sy ~w:padded.w ~h:1 in
                  ignore
                    (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                       ~style:crit_st
                       (Grapheme.truncate_to_width ~max_width:padded.w
                          (Glyph.to_utf8 Glyph.Live_failing ^ " "
                           ^ Chat_transcript.scrub_secrets_in_text err)))
              | Some _ | None -> ())
          | Drafts.Btw_sending { keeper; prompt; _ } ->
              draw_btw_header ~style:acc_st ~max_s:0 ("Q: " ^ prompt);
              if padded.h >= 2 then
                ignore
                  (Cell_grid.put_text ~clip:padded grid ~x:padded.x
                     ~y:(padded.y + 1) ~style:attn_st
                     (Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "%s @%s 응답 요청 중..."
                                  (Glyph.to_utf8 Glyph.Transport_reconnecting)
                                  keeper)
                           ~en:(Printf.sprintf "%s Asking @%s..."
                                  (Glyph.to_utf8 Glyph.Transport_reconnecting)
                                  keeper))))
          | Drafts.Btw_streaming { keeper; prompt; buffer; _ } ->
              let max_s = Update_nav.btw_max_scroll model in
              let scroll = Int.min max_s (Int.max 0 model.nav.btw_scroll_offset) in
              draw_btw_header ~style:acc_st ~max_s
                (Printf.sprintf "%s @%s · %s"
                   (Glyph.to_utf8 Glyph.Live_working) keeper prompt);
              if padded.h >= 3 then begin
                Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1)
                  ~theme;
                let md_r =
                  Rect.make ~x:padded.x ~y:(padded.y + 2) ~w:padded.w
                    ~h:(Int.max 0 (padded.h - 2))
                in
                ignore
                  (Markdown.draw grid ~rect:md_r ~theme ~scroll
                     ~osc8:caps.osc8_hyperlinks
                     (Chat_transcript.scrub_secrets_in_text buffer))
              end
          | Drafts.Btw_answered { keeper; prompt; reply } ->
              let max_s = Update_nav.btw_max_scroll model in
              let scroll = Int.min max_s (Int.max 0 model.nav.btw_scroll_offset) in
              draw_btw_header ~style:ok_st ~max_s
                (Printf.sprintf "%s @%s · %s"
                   (Glyph.to_utf8 Glyph.Live_healthy) keeper prompt);
              if padded.h >= 3 then begin
                Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1)
                  ~theme;
                let md_r =
                  Rect.make ~x:padded.x ~y:(padded.y + 2) ~w:padded.w
                    ~h:(Int.max 0 (padded.h - 2))
                in
                ignore
                  (Markdown.draw grid ~rect:md_r ~theme ~scroll
                     ~osc8:caps.osc8_hyperlinks
                     (Chat_transcript.scrub_secrets_in_text reply))
              end
          | Drafts.Btw_failed { keeper; prompt; reason } ->
              draw_btw_header ~style:acc_st ~max_s:0 ("Q: " ^ prompt);
              if padded.h >= 2 then
                ignore
                  (Cell_grid.put_text ~clip:padded grid ~x:padded.x
                     ~y:(padded.y + 1) ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:padded.w
                        (Printf.sprintf "%s @%s: %s"
                           (Glyph.to_utf8 Glyph.Live_failing) keeper
                           (Chat_transcript.scrub_secrets_in_text reason)))))
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Fusion_launch_form
      | Nav.Runtime_assign_form
      | Nav.Setup_account_key_form
      | Nav.Setup_login_start_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Github_token_form _
      | Nav.Code_finder_form
      | Nav.Code_search_form
      | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _
      | Nav.Keeper_operator_note_form _
      | Nav.Discord_reply_form _
      | Nav.Tool_execute_form _
      | Nav.Skill_create_form
      | Nav.Skill_edit_form _
      | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Preset_create_form
      | Nav.Runtime_param_set_form _
      | Nav.Default_route_edit
      | Nav.Lane_rename_form _
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
      | Nav.Runtime_lane_create
      | Nav.Runtime_lane_edit _
      | Nav.Runtime_lane_delete _
      | Nav.Task_create_form
      | Nav.Task_transition_form _
      | Nav.Task_link_goal _
      | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _
      | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _
      | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _
      | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ ->
          let status_rows =
            if modal.submitting || loading_note || Option.is_some modal.error
               || Option.is_some discord_status then 1
            else 0
          in
          let extra_rows =
            match modal.kind with
            | Nav.Code_finder_form ->
                Int.max 0 (Int.min 7 (inner.h - status_rows - 4))
            | Nav.Discord_reply_form _ ->
                Int.max 0
                  (Int.min (List.length discord_rows)
                     (inner.h - status_rows - 4))
            | Nav.Connector_form
                | Nav.Runtime_lane_create
                | Nav.Runtime_lane_edit _
                | Nav.Task_create_form
                | Nav.Task_link_goal _
                | Nav.Addon_invoke_action _
                | Nav.Ma_keeper_assign_form _
            | Nav.Fusion_launch_form
            | Nav.Board_new_post ->
                if inner.h - status_rows >= 6 then 1 else 0
            | Nav.Skill_create_form ->
                if
                  inner.h - status_rows >= 6
                  && Option.is_some
                       (Observed.to_option model.runtime.skill_editor_preview)
                then 1
                else 0
            | Nav.Board_goal_proposal
            | Nav.Goal_confirmation_proof
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Runtime_assign_form
            | Nav.Setup_account_key_form
            | Nav.Setup_login_start_form
            | Nav.Btw_query
                | Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Harness_overrule _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Schedule_form
                | Nav.Repo_add_form
                | Nav.Board_comment _
                | Nav.Github_token_form _
                | Nav.Code_search_form
                | Nav.Keeper_control_confirm _
                | Nav.Keeper_clear_form _
                | Nav.Keeper_operator_note_form _
                | Nav.Tool_execute_form _
                | Nav.Skill_edit_form _
                | Nav.Skill_delete_confirm _
                | Nav.Prompt_override_form _
                | Nav.Preset_create_form
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Addon_detach_confirm _
                | Nav.Setup_login_input_form _
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
                | Nav.Ma_keeper_create_form
                | Nav.Ma_keeper_turn_form _ ->
                0
          in
          let form_r =
            Rect.make ~x:inner.x ~y:inner.y ~w:inner.w
              ~h:(Int.max 0 (inner.h - status_rows - extra_rows))
          in
          let form_st = form_of_inline_modal modal in
          ignore
            (Form.draw grid ~rect:form_r ~theme ~lang ~pad_x ~elevated:true
               ~edit_cursor:model.nav.modal_edit_cursor
               ~show_row_badges:false form_st);
          if extra_rows > 0 then begin
            let ey = Rect.bottom form_r in
            let er =
              Rect.make ~x:padded.x ~y:ey ~w:padded.w ~h:extra_rows
            in
            let whisper_st = Typography.whisper ~bg theme in
            match modal.kind with
            | Nav.Code_finder_form ->
                let q = Model.modal_field_value ~key:"query" modal in
                let matches = Update_nav.code_fuzzy_matches ~query:q model in
                if matches = [] then
                  ignore
                    (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                       ~style:whisper_st
                       (Grapheme.truncate_to_width ~max_width:er.w
                          (Say.resolve lang
                             (Say.make ~ko:"일치하는 파일 없음 (직접 경로 입력 후 Enter)"
                                ~en:"No matching files (type path + Enter)"))))
                else
                  List.iteri
                    (fun idx path ->
                      if idx < extra_rows then
                        let st = if idx = 0 then acc_st else Typography.primary ~bg theme in
                        let prefix = if idx = 0 then "▸ " else "  " in
                        ignore
                          (Cell_grid.put_text ~clip:er grid ~x:er.x
                             ~y:(er.y + idx) ~style:st
                             (Grapheme.truncate_to_width ~max_width:er.w
                                (prefix ^ path))))
                    matches
            | Nav.Connector_form ->
                let connector_id = Model.modal_field_value ~key:"connector" modal in
                let hint =
                  match Model.connector_form_names_scope modal with
                  | None ->
                      Say.resolve lang (Say.make ~ko:"대상 종류를 선택하세요" ~en:"Choose the target kind")
                  | Some scope ->
                      let manual = Say.resolve lang
                        (Say.make ~ko:"ID 직접 입력 가능" ~en:"You can enter an ID") in
                      (match Runtime_store.connector_name_page ~connector_id ~scope model.runtime with
                      | Observed.Loading _ ->
                          Say.resolve lang
                            (Say.make ~ko:"목록 읽는 중" ~en:"Loading names") ^ " · " ^ manual
                      | Observed.Failed _ | Observed.Value { reading = Observed.Read_failed _; _ } ->
                          Say.resolve lang
                            (Say.make ~ko:"목록을 읽지 못함" ~en:"Names unavailable") ^ " · " ^ manual
                      | Observed.Absent | Observed.Unreported
                      | Observed.Value
                          { data = { mappings = []; _ };
                            reading = (Observed.Idle | Observed.Reading _); _ } -> manual
                      | Observed.Value
                          { data = page; reading = (Observed.Idle | Observed.Reading _); _ } ->
                          let id = Model.modal_field_value ~key:"channel" modal in
                          let shown =
                            match List.find_opt (fun (name : Wire_runtime.connector_name_mapping) ->
                                    String.equal name.id id) page.mappings with
                            | Some name -> Printf.sprintf "%s (%s)" name.name name.id
                            | None ->
                                page.mappings |> List.map (fun (name : Wire_runtime.connector_name_mapping) -> name.name)
                                |> List.take 3 |> String.concat ", "
                          in
                          let cycle = Say.resolve lang
                            (Say.make ~ko:"[←→] 대상 선택" ~en:"[←→] Choose target") in
                          if page.has_more then cycle ^ " · " ^ shown ^ " · " ^ manual
                          else cycle ^ " · " ^ shown)
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Fusion_launch_form ->
                let hint =
                  if model.runtime.fusion_config_auth_denied then
                    Say.resolve lang
                      (Say.make ~ko:"프리셋 목록은 CanAdmin 권한 필요 (직접 입력 가능)"
                         ~en:"Presets require CanAdmin (manual preset entry supported)")
                  else
                    match Observed.to_option model.runtime.fusion_config with
                    | Some cfg when cfg.presets <> [] ->
                        let names =
                          cfg.presets
                          |> List.map (fun (p : Wire_runtime.fusion_preset_option) ->
                                 p.name)
                          |> String.concat ", "
                        in
                        "[←→] Presets: " ^ names
                    | Some _ | None -> "[←→] Presets (loading...)"
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Runtime_lane_create | Nav.Runtime_lane_edit _ ->
                let rts = Runtime_store.runtime_options model.runtime in
                let hint =
                  if rts = [] then
                    Say.resolve lang
                      (Say.make ~ko:"가용 런타임 목록 로딩 중..."
                         ~en:"Available runtimes loading...")
                  else
                    let sample =
                      rts
                      |> List.filteri (fun i _ -> i < 5)
                      |> List.map (fun (r : Wire_runtime.runtime_option) -> r.id)
                      |> String.concat ", "
                    in
                    "Runtimes: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Task_create_form | Nav.Task_link_goal _ ->
                let goals = Work_store.goals model.work in
                let hint =
                  match goals with
                  | [] ->
                      Say.resolve lang
                        (Say.make ~ko:"로드된 목표 없음"
                           ~en:"No goals loaded")
                  | _ ->
                      let sample =
                        goals
                        |> List.filteri (fun i _ -> i < 4)
                        |> List.map (fun (g : Wire_work.goal) -> g.id)
                        |> String.concat ", "
                      in
                      "Goals: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Addon_invoke_action { action_names; _ } ->
                let hint =
                  match action_names with
                  | [] ->
                      Say.resolve lang
                        (Say.make ~ko:"선언된 액션 목록 없음 (직접 입력)"
                           ~en:"No declared action_names (enter action name manually)")
                  | xs -> "[←→] Actions: " ^ String.concat ", " xs
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Ma_keeper_assign_form _ ->
                let rts = Account_store.all_runtimes model.account in
                let hint =
                  match rts with
                  | [] ->
                      Say.resolve lang
                        (Say.make
                           ~ko:"보유 런타임 없음 ([@] 계정에서 프로바이더 연결 또는 직접 입력)"
                           ~en:"No owned runtimes loaded (press [@] Account or enter runtime_id)")
                  | xs ->
                      let sample =
                        xs
                        |> List.filteri (fun i _ -> i < 5)
                        |> List.map (fun (r : Wire_account.provider_runtime) ->
                               r.runtime_id)
                        |> String.concat ", "
                      in
                      "[←→] Runtimes: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Board_new_post ->
                let chips =
                  List.map Wire_attachment.format_chip
                    modal.board_attachments.files
                in
                let pending = List.length modal.board_attachments.pending_uploads in
                let up_s =
                  if pending > 0 then
                    [
                      Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "업로드 중(%d)…"
                                  pending)
                           ~en:(Printf.sprintf "Uploading(%d)…"
                                  pending));
                    ]
                  else []
                in
                let hint =
                  match chips @ up_s with
                  | [] ->
                      Say.resolve lang
                        (Say.make
                           ~ko:"첨부: [Ctrl+V] 클립보드 이미지 또는 파일 경로 붙여넣기"
                           ~en:"Attachments: [Ctrl+V] clipboard image or paste file path")
                  | parts ->
                      "📎 " ^ String.concat " " parts ^ " · [Ctrl+V]"
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:(if chips <> [] then acc_st else whisper_st)
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Discord_reply_form _ ->
                List.iteri
                  (fun idx (tone, line) ->
                    if idx < extra_rows then
                      let style =
                        match tone with
                        | `Hint -> whisper_st
                        | `Ready -> acc_st
                        | `Waiting | `Warning -> attn_st
                        | `Broken -> crit_st
                      in
                      let line =
                        String.map
                          (function '\r' | '\n' | '\t' -> ' ' | c -> c)
                          (Chat_transcript.scrub_secrets_in_text line)
                      in
                      ignore
                        (Cell_grid.put_text ~clip:er grid ~x:er.x
                           ~y:(er.y + idx) ~style
                           (Grapheme.truncate_to_width ~max_width:er.w line)))
                  discord_rows
            | Nav.Skill_create_form -> (
                match Observed.to_option model.runtime.skill_editor_preview with
                | None -> ()
                | Some prev ->
                    let style, msg =
                      match prev.diagnostics with
                      | [] ->
                          ( ok_st
                          , Glyph.to_utf8 Glyph.Check_mark
                            ^ " "
                            ^ Say.resolve lang
                                (Say.make ~ko:"미리보기 검증 통과 (진단 없음)"
                                   ~en:"Preview valid (0 diagnostics)") )
                      | first :: rest ->
                          let n = 1 + List.length rest in
                          let sanitized =
                            Chat_transcript.scrub_secrets_in_text first
                            |> String.map (function
                                 | '\r' | '\n' | '\t' -> ' '
                                 | c -> c)
                          in
                          ( attn_st
                          , Printf.sprintf "%s %s: %s"
                              (Glyph.to_utf8 Glyph.Warning_triangle)
                              (Say.resolve lang
                                 (Say.make
                                    ~ko:(Printf.sprintf "진단 %d건" n)
                                    ~en:(Printf.sprintf "%d diag(s)" n)))
                              sanitized )
                    in
                    ignore
                      (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y ~style
                         (Grapheme.truncate_to_width ~max_width:er.w msg)))
            | Nav.Board_goal_proposal
            | Nav.Goal_confirmation_proof
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Runtime_assign_form
            | Nav.Setup_account_key_form
            | Nav.Setup_login_start_form
            | Nav.Btw_query
                | Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Harness_overrule _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Schedule_form
                | Nav.Repo_add_form
                | Nav.Board_comment _
                | Nav.Github_token_form _
                | Nav.Code_search_form
                | Nav.Keeper_control_confirm _
                | Nav.Keeper_clear_form _
                | Nav.Keeper_operator_note_form _
                | Nav.Tool_execute_form _
                | Nav.Skill_edit_form _
                | Nav.Skill_delete_confirm _
                | Nav.Prompt_override_form _
                | Nav.Preset_create_form
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Addon_detach_confirm _
                | Nav.Setup_login_input_form _
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
                | Nav.Ma_keeper_create_form
                | Nav.Ma_keeper_turn_form _ ->
                ()
          end;
          if status_rows = 1 then begin
            let sy = Rect.bottom inner - 1 in
            let sr = Rect.make ~x:padded.x ~y:sy ~w:padded.w ~h:1 in
            match modal.error with
            | Some err ->
                let clean_err =
                  Masc_tui_store.Chat_transcript.scrub_secrets_in_text err
                in
                ignore
                  (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                     ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:padded.w
                        (Glyph.to_utf8 Glyph.Live_failing ^ " " ^ clean_err)))
            | None when Option.is_some discord_status ->
                Option.iter
                  (fun (state, label) ->
                    let style =
                      match state with
                      | `Delivered -> ok_st | `Pending -> attn_st | `Failed -> crit_st
                    in
                    ignore
                      (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy ~style
                         (Grapheme.truncate_to_width ~max_width:padded.w (Say.resolve lang label))))
                  discord_status
            | None ->
                if modal.submitting || loading_note then (
                  let status =
                    if loading_note then
                      Say.make ~ko:"운영자 노트 조회 중…" ~en:"Reading operator note…"
                    else Say.make ~ko:"서버에 전송 중…" ~en:"Submitting…"
                  in
                  let glyph =
                    (match kind with
                    | Nav.Keeper_operator_note_form _ ->
                        Masc_tui_store.Chat_transcript.progress_glyph model
                    | _ -> Glyph.Live_working) [@warning "-4"]
                  in
                  ignore
                    (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                       ~style:attn_st
                       (Glyph.to_utf8 glyph ^ " " ^ Say.resolve lang status)))
          end
    end
