open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* ---------- Inline Action & /btw Side-Query Modal ---------- *)

let inline_action_title ~lang ~knowledge ~board_draft (kind : Nav.inline_action_kind) =
  match kind with
  | Nav.Board_goal_proposal ->
      Say.resolve lang
        (Say.make ~ko:"#goals Board 제안 작성" ~en:"Board #goals Proposal")
  | Nav.Goal_confirm _ ->
      Say.resolve lang
        (Say.make ~ko:"Goal 완료 확정" ~en:"Confirm Goal Completion")
  | Nav.Memory_act_form ->
      Say.resolve lang
        (Say.make ~ko:"사서 기억 복구" ~en:"Memory Recovery Act")
  | Nav.Wiki_edit_form ->
      Say.resolve lang (Say.make ~ko:"Wiki 문서 편집" ~en:"Edit Wiki Page")
  | Nav.Ma_provider_login_form ->
      Say.resolve lang
        (Say.make ~ko:"다중 계정 CLI 로그인" ~en:"Multi-Account CLI Login")
  | Nav.Ma_provider_key_add_form ->
      Say.resolve lang
        (Say.make ~ko:"API 키로 내 계정 연결"
           ~en:"Connect Your Account with an API Key")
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
             (Printf.sprintf "계정 검증 · %s (%s)" integration_id
                provider_account_id)
           ~en:
             (Printf.sprintf "Check Account · %s (%s)" integration_id
                provider_account_id))
  | Nav.Keeper_group_create_form -> Say.resolve lang Keeper_group_form.title
  | Nav.Ma_keeper_create_form ->
      Say.resolve lang
        (Say.make ~ko:"개인 Keeper 생성" ~en:"Create Personal Keeper")
  | Nav.Ma_keeper_assign_form { keeper_id } ->
      Say.resolve lang
        (Say.make
           ~ko:("모델 연결 · " ^ keeper_id)
           ~en:("Connect Model · " ^ keeper_id))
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
      Say.resolve lang (Say.make ~ko:"/btw 질문 · 대화에 기록" ~en:"/btw question · saved in chat")
  | Nav.Gate_reject id ->
      Say.resolve lang
        (Say.make ~ko:("게이트 거절 · " ^ id) ~en:("Gate Reject · " ^ id))
  | Nav.Verification_reject { verification_id = id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("검증 반려 · " ^ id) ~en:("Verification Reject · " ^ id))
  | Nav.Harness_overrule id ->
      Say.resolve lang
        (Say.make ~ko:("판정 재정의 · " ^ id) ~en:("Harness Overrule · " ^ id))
  | Nav.Task_cancel id ->
      Say.resolve lang
        (Say.make ~ko:("Task 취소 · " ^ id) ~en:("Cancel Task · " ^ id))
  | Nav.Goal_measure_form { goal_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("측정 기록 · " ^ goal_id) ~en:("Record measurement · " ^ goal_id))
  | Nav.Goal_drop id ->
      Say.resolve lang
        (Say.make ~ko:("Goal 중단 · " ^ id) ~en:("Drop Goal · " ^ id))
  | Nav.Schedule_form ->
      Say.resolve lang (Say.make ~ko:"새 예약 생성" ~en:"Create Schedule")
  | Nav.Connector_form ->
      Say.resolve lang (Say.make ~ko:"새 커넥터 연결" ~en:"Add Connector")
  | Nav.Repo_add_form ->
      Say.resolve lang (Say.make ~ko:"저장소 추가" ~en:"Add Repository")
  | Nav.Board_new_post -> Board_post_form.title ~lang board_draft
  | Nav.Board_author_form { post_id; action; _ } ->
      let label =
        match action with
        | Nav.Edit_board_post _ -> Say.make ~ko:"글 수정" ~en:"Edit post"
        | Nav.Close_board_post -> Say.make ~ko:"글 닫기" ~en:"Close post"
        | Nav.Reopen_board_post -> Say.make ~ko:"글 다시 열기" ~en:"Reopen post"
      in
      Say.resolve lang label ^ " · " ^ post_id
  | Nav.Board_comment { post_id; parent_id } -> (
      match Knowledge_board_store.comment_action ~post_id knowledge, parent_id with
      | Post_unavailable, _ ->
          Say.resolve lang
            (Say.make ~ko:("원글 조회 실패 · " ^ post_id) ~en:("Post unavailable · " ^ post_id))
      | Check_closed_post, _ ->
          Say.resolve lang
            (Say.make ~ko:("글 닫힘 · " ^ post_id) ~en:("Closed post · " ^ post_id))
      | Check_post_update, _ ->
          Say.resolve lang
            (Say.make ~ko:("원글 확인 · " ^ post_id) ~en:("Check post · " ^ post_id))
      | Send_comment, Some pid ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "답글 작성 · Enter 전송 (%s)" pid)
               ~en:(Printf.sprintf "Reply · Enter to send (%s)" pid))
      | Send_comment, None ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "댓글 작성 · Enter 전송 (%s)" post_id)
               ~en:(Printf.sprintf "Comment · Enter to send (%s)" post_id)))
  | Nav.Github_token_form keeper ->
      Say.resolve lang
        (Say.make
           ~ko:("GitHub PAT 등록 (마스킹) · " ^ keeper)
           ~en:("GitHub PAT Token (Masked) · " ^ keeper))
  | Nav.Code_finder_form ->
      Say.resolve lang (Say.make ~ko:"코드 파일 퍼지 검색" ~en:"Fuzzy File Finder")
  | Nav.Code_search_form ->
      Say.resolve lang (Say.make ~ko:"작업 공간 코드 검색" ~en:"Workspace Code Search")
  | Nav.Task_create_form ->
      Say.resolve lang (Say.make ~ko:"새 Task 생성" ~en:"Create Task")
  | Nav.Task_transition_form { task_id } ->
      Say.resolve lang
        (Say.make ~ko:("Task 상태 전환 · " ^ task_id)
           ~en:("Transition Task · " ^ task_id))
  | Nav.Task_link_goal { task_id } ->
      Say.resolve lang
        (Say.make ~ko:("Task → Goal 연결 · " ^ task_id)
           ~en:("Link Task to Goal · " ^ task_id))
  | Nav.Goal_upsert_form None ->
      Say.resolve lang (Say.make ~ko:"새 Goal 생성" ~en:"Create Goal")
  | Nav.Goal_upsert_form (Some goal_id) ->
      Say.resolve lang
        (Say.make ~ko:("Goal 편집 · " ^ goal_id) ~en:("Edit Goal · " ^ goal_id))
  | Nav.Board_delete_post { post_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("게시글 삭제 확인 · " ^ post_id)
           ~en:("Delete Board Post · " ^ post_id))
  | Nav.Keeper_lifecycle_form { keeper } ->
      Say.resolve lang
        (Say.make ~ko:("Keeper 수명주기 · @" ^ keeper)
           ~en:("Keeper Lifecycle · @" ^ keeper))
  | Nav.Keeper_purge_confirm { keeper } ->
      Say.resolve lang
        (Say.make ~ko:("Keeper 영구 삭제 · @" ^ keeper)
           ~en:("Purge Keeper · @" ^ keeper))
  | Nav.Addon_attach_form ->
      Say.resolve lang
        (Say.make ~ko:"수동 실행 · 등록 파일을 만들지 않습니다" ~en:"Manual run · no declaration will be created")
  | Nav.Addon_detach_confirm { target = Nav.Remove_inactive _; title } ->
      Say.resolve lang
        (Say.make ~ko:("등록 해제 확인 · " ^ title) ~en:("Unregister · " ^ title))
  | Nav.Addon_detach_confirm { target = Nav.Detach_worker _; title } ->
      Say.resolve lang
        (Say.make ~ko:("실행 분리 및 등록 해제 확인 · " ^ title)
           ~en:("Detach and unregister · " ^ title))
  | Nav.Addon_invoke_action { instance_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("Add-on 액션 호출 · " ^ instance_id)
           ~en:("Invoke Add-on Action · " ^ instance_id))
  | Nav.Setup_login_input_form { login_id } ->
      Say.resolve lang
        (Say.make ~ko:("OAuth 로그인 입력 · " ^ login_id)
           ~en:("OAuth Login Input · " ^ login_id))
  | Nav.Keeper_control_confirm { keeper; action } -> (
      match action with
      | Nav.Keeper_act_shutdown ->
          Say.resolve lang
            (Say.make ~ko:("Keeper 종료 확인 · " ^ keeper)
               ~en:("Confirm Keeper Shutdown · " ^ keeper))
      | Nav.Keeper_act_reset ->
          Say.resolve lang
            (Say.make ~ko:("Keeper 리셋 확인 · " ^ keeper)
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
        (Say.make ~ko:("Keeper 대화 이력 초기화 · " ^ keeper)
           ~en:("Clear Keeper History · " ^ keeper))
  | Nav.Discord_reply_form { message_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("Discord 원본 답장 · " ^ message_id)
           ~en:("Reply to Discord message · " ^ message_id))
  | Nav.Keeper_operator_note_form keeper ->
      Say.resolve lang
        (Say.concat ~sep:" · " [ Say.Keeper.next_turn_words; Say.literal keeper ])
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
  | Nav.Addon_decl_form { file_name; mode; _ } ->
      let m_ko, m_en =
        match mode with `Create -> ("생성", "Create") | `Save -> ("편집", "Edit")
      in
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "Add-on 선언 %s · %s" m_ko file_name)
           ~en:(Printf.sprintf "%s Add-on Declaration · %s" m_en file_name))
  | Nav.Addon_act_form { instance_id; _ } ->
      Say.resolve lang
        (Say.make ~ko:("Add-on 액션 실행 · " ^ instance_id)
           ~en:("Run Add-on Action · " ^ instance_id))
  | Nav.Browser_interact_form { tab_id; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "브라우저 인터랙션 · #%d" tab_id)
           ~en:(Printf.sprintf "Browser Interact · #%d" tab_id))

let personal_activation_value raw =
  let module Mode = Wire_personal_keepers.Activation in
  let label = function
    | Mode.On_demand -> Say.make ~ko:"부를 때만" ~en:"On demand"
    | Mode.Autonomous -> Say.make ~ko:"스스로 시작" ~en:"Automatic"
  in
  let options = List.map (fun mode -> Mode.to_string mode, label mode) Mode.all in
  match List.find_index (fun (code, _) -> String.equal raw code) options with
  | Some selected -> Form.enum_val ~selected options
  | None -> Form.Text_val raw

let form_of_inline_modal (modal : Model.inline_modal_state) =
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        let validators = if f.required then [ Form.Required ] else [] in
        let value =
          if f.secret then Form.secret_val f.value
          else if String.equal f.key Modal_form.personal_activation_key then
            personal_activation_value f.value
          else if Modal_form.modal_field_multiline f then Form.Multiline_val f.value
          else Form.Text_val f.value
        in
        let help = Modal_form.modal_field_help ~key:f.key in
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
  match Discord_reply_draft.discord_reply_files model kind with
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
    let attempt = Discord_reply_draft.discord_reply_attempt model kind in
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
            , say ~ko:"Enter로 같은 작업을 다시 보내는 것이 안전합니다."
                ~en:"Resending the same operation with Enter is the safe way." )
          ; ( `Hint
            , say ~ko:"서버가 다시 보낸 요청을 거절하면 그때 버리고 새로 쓸 수 있습니다."
                ~en:"If the server refuses the resend, you can drop it and write again." )
          ]
        else if List.is_empty modal.fields then []
        else discord_file_rows model kind

let detach_rows (model : Model.t) removal =
  let say ko en = Say.resolve model.lang (Say.make ~ko ~en) in
  let incomplete = [ `Warning, say "연결에 미치는 영향을 모두 확인하지 못했습니다."
                                    "The affected connections could not all be checked." ] in
  let summary (d : Wire_lane_addons.addon_declaration) =
    match model.runtime.addon_detail with
    | Some (Impact (target, slot))
      when Wire_addon_impact.equal_target target (Wire_addon_impact.target d) ->
      (match Runtime_addon_detail.display slot with
      | Checking -> [ `Hint, say "연결을 다시 확인하는 중입니다." "Reading current connections." ]
      | Outdated | Unavailable _ | Not_read -> incomplete
      | Current data ->
        let count change = List.fold_left (fun n (row : Wire_addon_impact.item) ->
          if row.change = change then n + 1 else n) 0 data.items in
        let provided = count Provided and dependent = count Dependent and kept = count Retained in
        [ `Hint, Printf.sprintf "%s %d · %s %d · %s %d"
            (say "사라짐" "Removed") provided (say "연결 끊김" "Disconnected") dependent
            (say "남음" "Kept") kept ]
        @ (if data.complete then [] else incomplete))
    | Some (Impact _ | Journal _) | None -> incomplete
  in
  match removal, Runtime_addon_rows.selected model.runtime with
  | Nav.Remove_inactive file, Some (Installation (d, None))
    when Option.exists (fun (target, _) -> target = removal)
           (Result.to_option (Addon_inspector_reads.selected_removal model.runtime)) ->
      [ `Warning, say "꺼진 설치의 등록 파일을 삭제합니다. 연결된 설정과 지난 기록은 남습니다."
                      "Deletes this disabled installation's file. Connections and history remain.";
        `Hint, file.source_path ]
      @ summary d
  | Nav.Remove_inactive _, _ ->
      [ `Warning, say "선택한 설치가 바뀌었습니다. 닫고 다시 선택하세요."
                      "The selected installation changed. Close and select it again." ]
  | Nav.Detach_worker instance_id, Some (Installation (d, Some inst)) when String.equal inst.instance_id instance_id ->
      [ `Warning, say "실행을 멈추고 다음 등록 파일을 삭제합니다."
                      "This stops the worker and deletes its declaration.";
        `Hint, d.source_path ]
      @ summary d
  | Nav.Detach_worker instance_id, Some (Worker inst) when String.equal inst.instance_id instance_id
                            && Option.is_none inst.config_declaration_id ->
      [ `Hint, say "수동 실행만 멈춥니다. 등록 파일이 없습니다."
                   "This stops a manual run. It has no declaration file." ]
  | Nav.Detach_worker _, (Some (Installation _ | Worker _ | Record _ | Issue _) | None) ->
      [ `Warning, say "이 실행이 등록 파일을 소유하면 파일도 삭제합니다."
                      "If this worker owns a declaration, detach deletes that file." ] @ incomplete

let correction_rows ~lang (modal : Model.inline_modal_state) =
  let say ko en = Say.resolve lang (Say.make ~ko ~en) in
  let open Wire_verification in
  let choice = function
    | Harness_approve -> say "승인" "approve"
    | Harness_reject -> say "반려" "reject"
  in
  let observation = function
    | Submission_outside_window ->
        [ `Warning, say "최근 목록에 이 제출물이 없습니다." "Submission outside recent history." ]
    | No_readable_label ->
        [ `Warning, say "이 제출물에 읽을 수 있는 운영자 판정 없음" "No readable operator judgment for this submission." ]
    | Operator_label { decision; shares_note; at } ->
        let shared = if shares_note then say "제출문 공유" "quote shared" else say "공유 안 함" "no quote" in
        let when_ =
          match Wire_common.unix_on_local_clock ~tz_offset_sec:0 at with
          | Some (date, time) -> " · " ^ date ^ " " ^ time ^ " UTC"
          | None -> ""
        in
        [ `Text, say "최근 운영자 판정 · " "Latest operator judgment · " ^ choice decision ^ " · " ^ shared ^ when_ ]
  in
  let review = match modal.correction_recovery with
    | None -> []
    | Some (Model.Checking_label _) ->
        [ `Waiting, say "이 제출물의 운영자 판정을 읽는 중…" "Reading this submission's operator judgment…" ]
    | Some (Model.Reviewed_label { observed; submitted }) ->
        let current = match observed with
          | None -> [ `Broken, say "운영자 판정 조회 실패" "Could not read operator judgments" ]
          | Some { latest; unreadable } ->
              observation latest
              @ (if unreadable = 0 then [] else
                   [ `Warning, say "일부 이력을 읽을 수 없습니다." "Some records were unreadable." ])
        in
        current @ [ `Warning,
          say "직전 요청 · " "Last request · " ^ choice submitted
          ^ say " · 저장 여부 미확인" " · save unconfirmed" ]
  in
  review @
  [ `Warning, say "저장하면 이 제출문 공유가 해제됩니다." "Saving stops sharing this submission note."
  ; `Hint, say "제목과 판정은 예시로 쓰일 수 있습니다." "Examples can still include the title and verdict." ]

let render_inline_action_modal grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~kind =
  let lang = model.lang in
  let modal =
    match model.inline_modal with
    | Some m -> m
    | None -> Modal_form.inline_modal_for kind
  in
  let discord_status =
    Discord_reply_draft.discord_reply_attempt model kind
    |> Option.map Discord_reply_store.status
  in
  let review_rows, error_prefix =
    let usual rows = rows, "" in
    let rows, prefix =
      (match kind with
       | Nav.Board_comment _ ->
           [], Say.resolve lang (Say.make ~ko:"지난 시도 · " ~en:"Last attempt · ")
       | Nav.Addon_detach_confirm { target; _ } -> usual (detach_rows model target)
       | Nav.Board_author_form { action; _ } ->
           let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
           usual (match action with
            | Nav.Edit_board_post _ -> []
            | Nav.Close_board_post ->
                [ `Hint, say ~ko:"닫은 글은 새 댓글을 받지 않습니다. 기존 댓글은 남습니다."
                    ~en:"Existing comments stay. New comments stop." ]
            | Nav.Reopen_board_post ->
                [ `Warning, say ~ko:"다시 열면 요약과 연결이 사라지고 새 댓글을 받습니다."
                    ~en:"Reopening clears the summary and next link, and allows comments." ])
       | Nav.Harness_overrule _ -> usual (correction_rows ~lang modal)
       | _ -> usual (discord_reply_rows model kind modal)) [@warning "-4"]
    in
    List.map (fun (tone, line) -> (tone, Chat_secrets.scrub_secrets_in_text line)) rows, prefix
  in
  let focused_field = List.nth_opt modal.fields modal.active_field in
  let has_focused_help =
    match focused_field with
    | Some f -> Option.is_some (Modal_form.modal_field_help ~key:f.key)
    | None -> false
  in
  let editing = Modal_form.is_editable model modal in
  let multiline_field =
    match focused_field with
    | Some field when editing && Modal_form.modal_field_multiline field -> Some field
    | Some _ | None -> None
  in
  let extra_text_rows =
    match multiline_field with
    | Some field -> Form.inline_text_rows field.value - 1
    | None -> 0
  in
  let w = Inline_card.width rect in
  let confirmation = lazy (Confirmation_page.lay_out ~lang ~overlay:rect modal) in
  let desired_h =
    match kind with
    | Nav.Btw_query -> (
        match model.drafts.btw with
        | Drafts.Btw_idle | Drafts.Btw_sending _ ->
            7 + if Option.is_some modal.error then 1 else 0
        | Drafts.Btw_streaming _ | Drafts.Btw_answered _ | Drafts.Btw_failed _ ->
            Inline_card.reply_height rect)
    | Nav.Code_finder_form -> 14 + if has_focused_help then 1 else 0
    | Nav.Goal_confirm _ -> (Lazy.force confirmation).card_h
    | Nav.Board_new_post when Modal_form.reviewing_board modal ->
        (Lazy.force confirmation).card_h
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Harness_overrule _
    | Nav.Task_cancel _
    | Nav.Goal_drop _
    | Nav.Goal_measure_form _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Ma_provider_login_form
    | Nav.Ma_provider_key_add_form
    | Nav.Ma_provider_key_replace_form _
    | Nav.Ma_provider_key_remove_confirm _
    | Nav.Ma_provider_verify_form _
    | Nav.Keeper_group_create_form
    | Nav.Ma_keeper_create_form
    | Nav.Ma_keeper_assign_form _
    | Nav.Ma_keeper_turn_form _
    | Nav.Board_comment _
    | Nav.Board_author_form _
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
    | Nav.Addon_decl_form _
    | Nav.Addon_act_form _
    | Nav.Browser_interact_form _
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
    Inline_card.height rect
      ~wanted:(desired_h + extra_text_rows + List.length review_rows)
  in
  let x = rect.x + ((rect.w - w) / 2) in
  let y = Int.max rect.y (Rect.bottom rect - h - 1) in
  let modal_r = Rect.make ~x ~y ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let title = inline_action_title ~lang ~knowledge:model.knowledge
        ~board_draft:modal.board_draft kind in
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
              (Discord_reply_draft.discord_reply_attempt model kind)
          then
            Say.resolve lang
              (Say.make ~ko:"[Enter] 결과 확인 · [Ctrl+D] 버리고 새 답장 · [Esc] 닫기"
                 ~en:"[Enter] Delivery status · [Ctrl+D] Drop and rewrite · [Esc] Close")
          else if
            Discord_reply_store.can_resend
              (Discord_reply_draft.discord_reply_attempt model kind)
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
      | Nav.Goal_confirm _ ->
          Say.resolve lang
            (if Modal_form.takes_enter modal then
               Say.make ~ko:"[Enter] 완료 확정 · [Esc] 닫기"
                 ~en:"[Enter] Confirm · [Esc] Close"
             else Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close")
      | Nav.Board_author_form { action = Nav.Reopen_board_post; _ } ->
          Say.resolve lang
            (Say.make ~ko:"[Enter] 다시 열기 · [Esc] 취소"
               ~en:"[Enter] Reopen · [Esc] Cancel")
      | Nav.Board_new_post -> Board_post_form.keys ~lang modal
      | Nav.Board_comment { post_id; _ } when not modal.submitting ->
          Say.resolve lang
            (if String.equal (Modal_form.modal_field_value ~key:"content" modal) "" then
               Say.make ~ko:"댓글 내용을 입력하세요 · [Esc] 취소"
                 ~en:"Enter a comment · [Esc] Cancel"
             else
               match Knowledge_board_store.comment_action ~post_id model.knowledge with
               | Post_unavailable ->
                   Say.make ~ko:"[Ctrl+Y] 초안 복사 · [Esc] 취소"
                     ~en:"[Ctrl+Y] Copy draft · [Esc] Cancel"
               | Check_closed_post | Check_post_update ->
                   Say.make ~ko:"[Ctrl+Y] 이 칸 복사 · [Enter] 글 상태 확인 · [Esc] 취소"
                     ~en:"[Ctrl+Y] Copy field · [Enter] Check post · [Esc] Cancel"
               | Send_comment ->
                   Say.make ~ko:"[Ctrl+Y] 이 칸 복사 · [Enter] 전송 · [Esc] 취소"
                     ~en:"[Ctrl+Y] Copy field · [Enter] Submit · [Esc] Cancel")
      | Nav.Board_author_form { action = (Nav.Edit_board_post _ | Nav.Close_board_post); _ }
      | Nav.Board_comment _ ->
          Say.resolve lang
            (if modal.submitting then Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close"
             else Say.make ~ko:"[Ctrl+Y] 이 칸 복사 · [Tab] 이동 · [Enter] 전송 · [Esc] 취소"
                    ~en:"[Ctrl+Y] Copy field · [Tab] Next · [Enter] Submit · [Esc] Cancel")
      | Nav.Harness_overrule _ when
          (match modal.correction_recovery with
           | Some (Model.Reviewed_label _) -> true
           | Some (Model.Checking_label _) | None -> false) ->
          Say.resolve lang
            (Say.make ~ko:"[Tab] 필드 · [Ctrl+P] 새 판정 기록 · [Esc] 닫기"
               ~en:"[Tab] Field · [Ctrl+P] Append judgment · [Esc] Close")
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Goal_measure_form _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_goal_proposal
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Keeper_group_create_form
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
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
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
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
      let pad_x = Inline_card.pad_x inner in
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
      (* Its rows come masked: a second pass would change the mask itself. *)
      let draw_toned_rows (r : Rect.t) rows =
        List.iteri
          (fun idx (tone, line) ->
            if idx < r.h then
              let style =
                match tone with
                | `Text -> Typography.primary ~bg theme
                | `Hint -> Typography.whisper ~bg theme
                | `Ready -> acc_st
                | `Waiting | `Warning -> attn_st
                | `Broken -> crit_st
              in
              let line =
                String.map (function '\r' | '\n' | '\t' -> ' ' | c -> c) line
              in
              ignore
                (Cell_grid.put_text ~clip:r grid ~x:r.x ~y:(r.y + idx) ~style
                   (Grapheme.truncate_to_width ~max_width:r.w line)))
          rows
      in
      let draw_confirmation () =
        Lazy.force confirmation
        |> Confirmation_page.shown ~lang ~scroll:model.nav.dialog_scroll_offset
        |> draw_toned_rows padded
      in
      let draw_btw_header ~style ~max_s header_txt =
        let header_txt =
          String.map (function '\r' | '\n' | '\t' -> ' ' | c -> c) header_txt
        in
        let scroll_badge =
          if max_s > 0 then
            let cur = Int.min max_s (Int.max 0 model.nav.dialog_scroll_offset) in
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
                           ^ Chat_secrets.scrub_secrets_in_text err)))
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
              let max_s = Chat_submit.btw_max_scroll model in
              let scroll = Int.min max_s (Int.max 0 model.nav.dialog_scroll_offset) in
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
                     (Chat_secrets.scrub_secrets_in_text buffer))
              end
          | Drafts.Btw_answered { keeper; prompt; reply } ->
              let max_s = Chat_submit.btw_max_scroll model in
              let scroll = Int.min max_s (Int.max 0 model.nav.dialog_scroll_offset) in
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
                     (Chat_secrets.scrub_secrets_in_text reply))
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
                           (Chat_secrets.scrub_secrets_in_text reason)))))
      | Nav.Goal_confirm _ -> draw_confirmation ()
      | Nav.Board_new_post when Modal_form.reviewing_board modal -> draw_confirmation ()
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Goal_measure_form _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Keeper_group_create_form
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Board_author_form _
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
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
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
            | Nav.Board_author_form _ | Nav.Discord_reply_form _
            | Nav.Addon_detach_confirm _ | Nav.Harness_overrule _ ->
                Int.max 0
                  (Int.min (List.length review_rows)
                     (inner.h - status_rows - 4))
            | Nav.Connector_form
                | Nav.Task_create_form
                | Nav.Task_link_goal _
                | Nav.Addon_invoke_action _
                | Nav.Ma_keeper_assign_form _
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
            | Nav.Goal_confirm _
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Btw_query
                | Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Goal_measure_form _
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
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Task_transition_form _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Setup_login_input_form _
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
                | Nav.Keeper_group_create_form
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
                let q = Modal_form.modal_field_value ~key:"query" modal in
                let matches = Infra_lists.code_fuzzy_matches ~query:q model in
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
                let connector_id = Modal_form.modal_field_value ~key:"connector" modal in
                let hint =
                  match Modal_form.connector_form_names_scope modal with
                  | None ->
                      Say.resolve lang (Say.make ~ko:"대상 종류를 선택하세요" ~en:"Choose the target kind")
                  | Some scope ->
                      let manual = Say.resolve lang
                        (Say.make ~ko:"ID 직접 입력 가능" ~en:"You can enter an ID") in
                      (match Runtime_connectors_store.connector_name_page ~connector_id ~scope model.runtime with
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
                          let id = Modal_form.modal_field_value ~key:"channel" modal in
                          let shown =
                            match List.find_opt (fun (name : Wire_connectors.connector_name_mapping) ->
                                    String.equal name.id id) page.mappings with
                            | Some name -> Printf.sprintf "%s (%s)" name.name name.id
                            | None ->
                                page.mappings |> List.map (fun (name : Wire_connectors.connector_name_mapping) -> name.name)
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
            | Nav.Task_create_form | Nav.Task_link_goal _ ->
                let goals = Work_store.goals model.work in
                let hint =
                  match goals with
                  | [] ->
                      Say.resolve lang
                        (Say.make ~ko:"불러온 Goal 없음"
                           ~en:"No goals loaded")
                  | _ ->
                      let sample =
                        goals
                        |> List.filteri (fun i _ -> i < 4)
                        |> List.map (fun (g : Wire_goals.goal) -> g.id)
                        |> String.concat ", "
                      in
                      "Goal: " ^ sample
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Addon_invoke_action { action_selector; _ } ->
                let hint =
                  match action_selector with
                  | Nav.No_action_schema ->
                      Say.resolve lang (Say.make ~ko:"워커가 실행 명령을 제공하지 않았습니다."
                        ~en:"The worker advertised no action schema.")
                  | Unrecognized_action_schema ->
                      Say.resolve lang (Say.make ~ko:"실행 명령 형식을 읽지 못했습니다."
                        ~en:"Cannot read the action schema.")
                  | Json_action ->
                      Say.resolve lang
                        (Say.make ~ko:"액션에 보낼 JSON 객체를 입력하세요"
                           ~en:"Enter the JSON object for the action")
                  | Action_choices _ ->
                      "[←→] " ^ String.concat ", " (List.map fst (Nav.addon_action_options action_selector))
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
                           ~ko:"고를 수 있는 내 모델이 없습니다 ([@] 계정에서 계정을 연결하세요)"
                           ~en:"You have no model to choose (connect an account in [@] Account)")
                  | xs ->
                      let sample =
                        xs
                        |> List.filteri (fun i _ -> i < 5)
                        |> List.map (fun (r : Wire_account.provider_runtime) ->
                               r.runtime_id)
                        |> String.concat ", "
                      in
                      Say.resolve lang
                        (Say.make ~ko:("[←→] 내 모델: " ^ sample)
                           ~en:("[←→] My models: " ^ sample))
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y
                     ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Board_new_post ->
                let hint = Board_post_form.hint ~lang modal.board_draft in
                let style =
                  match modal.board_draft with
                  | Model.Attachment_conflict _ -> attn_st
                  | Model.Workspace_post { files = _ :: _; _ } -> acc_st
                  | Model.Workspace_post { files = []; _ }
                  | Model.Direct_draft | Model.Direct_review _ -> whisper_st
                in
                ignore
                  (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y ~style
                     (Grapheme.truncate_to_width ~max_width:er.w hint))
            | Nav.Board_author_form _ | Nav.Discord_reply_form _
            | Nav.Addon_detach_confirm _ | Nav.Harness_overrule _ ->
                draw_toned_rows er review_rows
            | Nav.Skill_create_form -> (
                match Observed.to_option model.runtime.skill_editor_preview with
                | None -> ()
                | Some (_ : Masc_tui_protocol.Wire_skills.skill_editor_preview) ->
                    let msg =
                      Glyph.to_utf8 Glyph.Check_mark
                      ^ " "
                      ^ Say.resolve lang
                          (Say.make ~ko:"미리보기 검증 통과" ~en:"Preview valid")
                    in
                    ignore
                      (Cell_grid.put_text ~clip:er grid ~x:er.x ~y:er.y ~style:ok_st
                         (Grapheme.truncate_to_width ~max_width:er.w msg)))
            | Nav.Board_goal_proposal
            | Nav.Goal_confirm _
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Btw_query
                | Nav.Gate_reject _
                | Nav.Verification_reject _
                | Nav.Task_cancel _
                | Nav.Goal_drop _
                | Nav.Goal_measure_form _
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
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _
                | Nav.Task_transition_form _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_attach_form
                | Nav.Setup_login_input_form _
                | Nav.Ma_provider_login_form
                | Nav.Ma_provider_key_add_form
                | Nav.Ma_provider_key_replace_form _
                | Nav.Ma_provider_key_remove_confirm _
                | Nav.Ma_provider_verify_form _
                | Nav.Keeper_group_create_form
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
                  Masc_tui_store.Chat_secrets.scrub_secrets_in_text err
                in
                ignore
                  (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                     ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:padded.w
                        (Glyph.to_utf8 Glyph.Live_failing ^ " " ^ error_prefix ^ clean_err)))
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
                      Say.make ~ko:"전에 쓴 말을 읽는 중…" ~en:"Reading what was written before…"
                    else Say.make ~ko:"서버에 전송 중…" ~en:"Submitting…"
                  in
                  let glyph =
                    (match kind with
                    | Nav.Keeper_operator_note_form _ ->
                        Masc_tui_store.Chat_live_phase.progress_glyph model
                    | _ -> Glyph.Live_working) [@warning "-4"]
                  in
                  ignore
                    (Cell_grid.put_text ~clip:sr grid ~x:padded.x ~y:sy
                       ~style:attn_st
                       (Glyph.to_utf8 glyph ^ " " ^ Say.resolve lang status)))
          end
    end
