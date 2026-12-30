open Masc_tui_core
open Masc_tui_protocol

let personal_activation_key = "ma_keeper_activation"

let inline_modal_for kind =
  let fields =
    match kind with
    | Nav.Btw_query ->
        [
          {
            Model.key = "prompt";
            label = Say.make ~ko:"임시 질문 (/btw)" ~en:"Side query (/btw)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Gate_reject _ ->
        [
          {
            Model.key = "reason";
            label = Say.make ~ko:"거절 사유" ~en:"Rejection reason";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Verification_reject _ ->
        [
          {
            Model.key = "reason";
            label = Say.make ~ko:"검증 반려 사유" ~en:"Verification rejection reason";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "notes";
            label = Say.make ~ko:"추가 메모" ~en:"Notes";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Harness_overrule _ ->
        [
          {
            Model.key = "verdict";
            label = Say.make ~ko:"판정 (approve/reject)" ~en:"Verdict (approve/reject)";
            value = "approve";
            required = true;
            secret = false;
          };
          {
            Model.key = "reason";
            label = Say.make ~ko:"판정 재정의 사유" ~en:"Overrule reason";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Task_cancel _ ->
        [
          {
            Model.key = "reason";
            label = Say.make ~ko:"취소 사유" ~en:"Cancellation reason";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Goal_measure_form _ ->
        [ { Model.key = "goal_observed_value";
            label = Say.make ~ko:"측정값" ~en:"Observed value";
            value = ""; required = true; secret = false }
        ; { Model.key = "goal_evidence";
            label = Say.make ~ko:"근거" ~en:"Evidence reference";
            value = ""; required = true; secret = false }
        ]
    | Nav.Goal_drop _ ->
        [
          {
            Model.key = "note";
            label = Say.make ~ko:"목표 중단(Drop) 사유" ~en:"Goal drop reason";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Schedule_form ->
        [
          {
            Model.key = "keeper";
            label = Say.make ~ko:"대상 Keeper" ~en:"Target Keeper";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "recurrence";
            label = Say.make ~ko:"반복" ~en:"Repeat";
            value = "every 1h";
            required = true;
            secret = false;
          };
          {
            Model.key = "first_run";
            label = Say.make ~ko:"첫 실행" ~en:"First run";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "prompt";
            label = Say.make ~ko:"실행 지시" ~en:"Prompt";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Connector_form ->
        [
          {
            Model.key = "connector";
            label = Say.make ~ko:"커넥터 이름" ~en:"Connector";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "kind";
            label =
              Say.make ~ko:"대상 종류 (서버 전체는 Discord)"
                ~en:"Target kind (servers on Discord)";
            value = "channel";
            required = false;
            secret = false;
          };
          {
            Model.key = "channel";
            label = Say.make ~ko:"채널/서버 ID" ~en:"Channel or server ID";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "keeper";
            label = Say.make ~ko:"연결할 Keeper" ~en:"Keeper to bind";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "trigger";
            label =
              Say.make ~ko:"트리거 (Discord, 비우면 커넥터 정책)"
                ~en:"Trigger (Discord, blank follows the connector)";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "unmentioned";
            label =
              Say.make ~ko:"안 부른 글 (Discord, passive·wake·ignore, 비우면 passive)"
                ~en:"Unmentioned messages (Discord: passive, wake or ignore; blank is passive)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Repo_add_form ->
        [
          {
            Model.key = "url";
            label = Say.make ~ko:"저장소 URL" ~en:"Repository URL";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "branch";
            label = Say.make ~ko:"기본 브랜치" ~en:"Default branch";
            value = "main";
            required = false;
            secret = false;
          };
        ]
    | Nav.Board_new_post ->
        [
          {
            Model.key = "title";
            label = Say.make ~ko:"제목" ~en:"Title";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "body";
            label = Say.make ~ko:"내용" ~en:"Body";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "hearth";
            label = Say.make ~ko:"서브 Board (선택)" ~en:"Sub-board (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Board_goal_proposal ->
        [
          {
            Model.key = "proposal_title";
            label = Say.make ~ko:"제안 제목" ~en:"Proposal title";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "proposal_measure";
            label = Say.make ~ko:"검증 기준 (Measure)" ~en:"Measure";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "proposal_procedure";
            label = Say.make ~ko:"절차 (선택)" ~en:"Procedure (optional)";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "proposal_priority";
            label = Say.make ~ko:"우선순위 (1-5)" ~en:"Priority (1-5)";
            value = "2";
            required = false;
            secret = false;
          };
        ]
    | Nav.Goal_confirm _
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form ->
        []
    | Nav.Ma_provider_login_form ->
        [
          {
            Model.key = "ma_login_integration";
            label =
              Say.make ~ko:"연동 ID (claude | codex)"
                ~en:"Integration ID (claude | codex)";
            value = "claude";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_provider_key_add_form ->
        [
          {
            Model.key = "ma_key_integration";
            label = Say.make ~ko:"연동 ID" ~en:"Integration ID";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "ma_key_secret";
            label = Say.make ~ko:"API 키" ~en:"API key";
            value = "";
            required = true;
            secret = true;
          };
        ]
    | Nav.Ma_provider_key_replace_form _ ->
        [
          {
            Model.key = "ma_key_secret";
            label = Say.make ~ko:"새 API 키" ~en:"New API key";
            value = "";
            required = true;
            secret = true;
          };
        ]
    | Nav.Ma_provider_key_remove_confirm _ ->
        [
          {
            Model.key = "confirm_provider_account_id";
            label =
              Say.make ~ko:"확인: provider_account_id 입력"
                ~en:"Confirm: type provider_account_id";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_provider_verify_form _ ->
        [
          {
            Model.key = "ma_verify_model";
            label = Say.make ~ko:"검증할 모델" ~en:"Model to check";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Keeper_group_create_form -> Keeper_group_form.fields
    | Nav.Ma_keeper_create_form ->
        [
          {
            Model.key = "ma_keeper_id";
            label = Say.make ~ko:"개인 Keeper ID" ~en:"Personal Keeper ID";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "ma_keeper_instructions";
            label = Say.make ~ko:"지시문 (선택)" ~en:"Instructions (optional)";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = personal_activation_key;
            label = Say.make ~ko:"실행 방식" ~en:"When to run";
            value = Wire_personal_keepers.Activation.(to_string On_demand);
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_keeper_assign_form _ ->
        [
          {
            Model.key = "ma_runtime_id";
            label = Say.make ~ko:"내 모델" ~en:"My model";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_keeper_turn_form _ ->
        [
          {
            Model.key = "ma_turn_message";
            label = Say.make ~ko:"메시지 (최대 4096바이트)" ~en:"Message (max 4096 bytes)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Board_author_form { action; _ } ->
        let field key ~ko ~en ~value ~required =
          { Model.key; label = Say.make ~ko ~en; value; required; secret = false }
        in
        (match action with
        | Nav.Edit_board_post { title; body } ->
            [ field "board_edit_title" ~ko:"제목" ~en:"Title" ~value:title ~required:true
            ; field "board_edit_body" ~ko:"본문" ~en:"Body" ~value:body ~required:true ]
        | Nav.Close_board_post ->
            [ field "board_close_summary" ~ko:"닫는 이유와 결론" ~en:"Closing summary"
                ~value:"" ~required:true
            ; field "board_successor" ~ko:"이어지는 글 번호 (선택)" ~en:"Next post number (optional)"
                ~value:"" ~required:false ]
        | Nav.Reopen_board_post -> [])
    | Nav.Board_comment _ ->
        [
          {
            Model.key = "content";
            label = Say.make ~ko:"댓글 내용" ~en:"Comment";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Github_token_form _ ->
        [
          {
            Model.key = "token";
            label = Say.make ~ko:"GitHub PAT" ~en:"GitHub PAT";
            value = "";
            required = true;
            secret = true;
          };
          {
            Model.key = "hostname";
            label = Say.make ~ko:"호스트명" ~en:"Hostname";
            value = "github.com";
            required = false;
            secret = false;
          };
        ]
    | Nav.Code_finder_form ->
        [
          {
            Model.key = "query";
            label = Say.make ~ko:"파일 경로" ~en:"File path";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Code_search_form ->
        [
          {
            Model.key = "query";
            label = Say.make ~ko:"코드 검색어" ~en:"Search query";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Task_create_form ->
        [
          {
            Model.key = "task_title";
            label = Say.make ~ko:"작업 제목" ~en:"Task title";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "task_priority";
            label = Say.make ~ko:"우선순위 (1-5)" ~en:"Priority (1-5)";
            value = "3";
            required = false;
            secret = false;
          };
          {
            Model.key = "task_goal_id";
            label = Say.make ~ko:"연결 목표 ID (선택)" ~en:"Goal ID (optional)";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "task_description";
            label = Say.make ~ko:"설명 (선택)" ~en:"Description (optional)";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "task_completion_contract";
            label = Say.make ~ko:"완료 조건" ~en:"Completion criteria";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "task_required_evidence";
            label = Say.make ~ko:"필요한 증거" ~en:"Required evidence";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Task_transition_form _ ->
        [
          {
            Model.key = "task_action";
            label =
              Say.make ~ko:"전환 액션" ~en:"Transition action";
            value = "claim";
            required = true;
            secret = false;
          };
          {
            Model.key = "task_notes";
            label = Say.make ~ko:"메모 (선택)" ~en:"Notes (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Task_link_goal _ ->
        [
          {
            Model.key = "link_goal_id";
            label = Say.make ~ko:"연결할 목표 ID" ~en:"Target Goal ID";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Goal_upsert_form id_opt ->
        let is_edit = Option.is_some id_opt in
        [
          {
            Model.key = "goal_title";
            label = Say.make ~ko:"목표 제목" ~en:"Goal title";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "goal_measure_kind";
            label =
              (if is_edit then
                 Say.make ~ko:"측정 형식 변경 (비워두면 유지)"
                   ~en:"Replace measure kind (blank keeps stored)"
               else Say.make ~ko:"측정 형식" ~en:"Measure kind");
            value = (if is_edit then "" else "done_when");
            required = not is_edit;
            secret = false;
          };
          {
            Model.key = "goal_measure_spec";
            label =
              (if is_edit then
                 Say.make ~ko:"성공 기준 변경 (비워두면 유지)"
                   ~en:"Replace measure (blank keeps stored)"
               else Say.make ~ko:"성공 기준 (Measure)" ~en:"Success measure");
            value = "";
            required = not is_edit;
            secret = false;
          };
          {
            Model.key = "goal_procedure";
            label = Say.make ~ko:"검증 절차 (Procedure)" ~en:"Procedure (required)";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "goal_priority";
            label = Say.make ~ko:"우선순위 (1-5)" ~en:"Priority (1-5)";
            value = "2";
            required = false;
            secret = false;
          };
          {
            Model.key = "goal_due_date";
            label = Say.make ~ko:"마감일 (선택)" ~en:"Due date (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Board_delete_post { post_id; _ } ->
        [
          {
            Model.key = "confirm_post_delete";
            label =
              Say.make
                ~ko:(Printf.sprintf "삭제 확인 ('delete' 또는 '%s')" post_id)
                ~en:(Printf.sprintf "Confirm delete ('delete' or '%s')" post_id);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Keeper_lifecycle_form { keeper } ->
        [
          {
            Model.key = "lifecycle_action";
            label =
              Say.make ~ko:"수명주기 액션" ~en:"Lifecycle action";
            value = "pause";
            required = true;
            secret = false;
          };
          {
            Model.key = "confirm_keeper";
            label =
              Say.make
                ~ko:(Printf.sprintf "파괴적 작업 확인 (shutdown/reset 시 '%s')" keeper)
                ~en:(Printf.sprintf "Confirm destructive ('%s' for shutdown/reset)" keeper);
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Keeper_purge_confirm { keeper } ->
        [
          {
            Model.key = "confirm_purge_keeper";
            label =
              Say.make
                ~ko:(Printf.sprintf "영구 삭제 확인 ('%s' 입력)" keeper)
                ~en:(Printf.sprintf "Confirm purge (type '%s')" keeper);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_attach_form ->
        [
          {
            Model.key = "addon_manifest_path";
            label = Say.make ~ko:"매니페스트 경로" ~en:"Manifest path";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "addon_run_id";
            label = Say.make ~ko:"실행 ID (run_id)" ~en:"Run ID";
            value = "tui-run";
            required = true;
            secret = false;
          };
          {
            Model.key = "addon_binding_json";
            label = Say.make ~ko:"바인딩 JSON 객체" ~en:"Binding JSON object";
            value = {|{"sources":[]}|};
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_detach_confirm { target; _ } ->
        let id = Nav.addon_removal_id target in
        let label = match target with
          | Nav.Detach_worker _ ->
              Say.make ~ko:("분리할 실행 ID 입력 · " ^ id) ~en:("Type the worker ID · " ^ id)
          | Nav.Remove_inactive _ ->
              Say.make ~ko:("해제할 설치 ID 입력 · " ^ id) ~en:("Type the installation ID · " ^ id)
        in
        [
          {
            Model.key = "confirm_addon_detach";
            label;
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_invoke_action { action_selector; _ } ->
        let selector = match Nav.addon_action_options action_selector with
          | (first, _) :: _ ->
              [{ Model.key = "addon_action_name";
                 label = Say.make ~ko:"실행 명령 (비우면 입력한 JSON 사용)"
                   ~en:"Action (blank sends raw JSON)";
                 value = first; required = false; secret = false }]
          | [] -> [] in
        selector @ [
          {
            Model.key = "addon_action_payload";
            label =
              Say.make ~ko:"액션 JSON 인자 객체" ~en:"Action payload JSON object";
            value = "{}";
            required = true;
            secret = false;
          };
        ]
    | Nav.Setup_login_input_form _ ->
        [
          {
            Model.key = "setup_login_input";
            label =
              Say.make ~ko:"인증 코드 / CLI 입력 (빈 값=Enter)"
                ~en:"Auth code / CLI input (blank=Enter)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Keeper_control_confirm { keeper; action } -> (
        let base_confirm =
          {
            Model.key = "confirm";
            label =
              Say.make
                ~ko:(Printf.sprintf "확인: Keeper 이름(%s)을 정확히 입력" keeper)
                ~en:(Printf.sprintf "Confirm: type keeper name (%s)" keeper);
            value = "";
            required = true;
            secret = false;
          }
        in
        match action with
        | Nav.Keeper_act_delete_history ->
            [
              {
                Model.key = "snapshot_ids";
                label =
                  Say.make ~ko:"삭제할 스냅샷 ID (쉼표 구분)"
                    ~en:"Snapshot IDs to delete (comma-separated)";
                value = "";
                required = true;
                secret = false;
              };
              base_confirm;
            ]
        | Nav.Keeper_act_shutdown
        | Nav.Keeper_act_reset
        | Nav.Keeper_act_apply_purge ->
            [ base_confirm ])
    | Nav.Keeper_clear_form keeper ->
        [
          {
            Model.key = "reason";
            label =
              Say.make ~ko:"초기화 사유 (감사 기록 필수)"
                ~en:"Clear reason (required for audit trail)";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "preserve_system_prompt";
            label =
              Say.make ~ko:"System 메시지 남기기 (true/false)"
                ~en:"Keep System messages (true/false)";
            value = "false";
            required = true;
            secret = false;
          };
          {
            Model.key = "confirm";
            label =
              Say.make
                ~ko:(Printf.sprintf "확인: Keeper 이름(%s)을 정확히 입력" keeper)
                ~en:(Printf.sprintf "Confirm: type keeper name (%s)" keeper);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Discord_reply_form _ ->
        [ { Model.key = Discord_reply_store.field_key Discord_reply_store.Content;
            label = Say.make ~ko:"Discord 답장" ~en:"Discord reply";
            value = ""; required = false; secret = false };
          { Model.key = Discord_reply_store.field_key Discord_reply_store.Delivery;
            label = Say.make ~ko:"첨부 보내기 (←→)" ~en:"Send attachments as (←→)";
            value = Discord_reply_store.delivery_value Wire_discord_reply.As_files;
            required = false; secret = false } ]
    | Nav.Keeper_operator_note_form _ ->
        [
          {
            Model.key = "text";
            label =
              Say.concat ~sep:" "
                [ Say.Keeper.next_turn_words; Say.make ~ko:"(최대 4KB)" ~en:"(max 4KB)" ];
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Tool_execute_form { tool_name; args_json } ->
        let name_fields =
          match tool_name with
          | Some _ -> []
          | None ->
              [
                {
                  Model.key = "tool_name";
                  label = Say.make ~ko:"MCP 도구 이름" ~en:"MCP Tool Name";
                  value = "masc_status";
                  required = true;
                  secret = false;
                };
              ]
        in
        name_fields @ [
          {
            Model.key = "args_json";
            label =
              Say.make ~ko:"인자 JSON (선택)" ~en:"Arguments JSON (optional)";
            value = args_json;
            required = false;
            secret = false;
          };
        ]
    | Nav.Skill_create_form ->
        [
          {
            Model.key = "source_id";
            label = Say.make ~ko:"소스 ID (쓰기 가능 소스)" ~en:"Source ID (writable source)";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "package_id";
            label = Say.make ~ko:"패키지 ID (디렉토리명)" ~en:"Package ID (directory slug)";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "source_text";
            label = Say.make ~ko:"SKILL.md 본문" ~en:"SKILL.md source";
            value = "---\nname: new-skill\ndescription: Skill summary\n---\n# Instructions\n";
            required = true;
            secret = false;
          };
        ]
    | Nav.Skill_edit_form _ ->
        [
          {
            Model.key = "source_text";
            label = Say.make ~ko:"SKILL.md 본문" ~en:"SKILL.md source";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Skill_delete_confirm { reference } ->
        [
          {
            Model.key = "confirm";
            label =
              Say.make
                ~ko:(Printf.sprintf "삭제 확인: DELETE 입력 (%s)" reference)
                ~en:(Printf.sprintf "Type DELETE to confirm (%s)" reference);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Prompt_override_form _ ->
        [
          {
            Model.key = "value";
            label = Say.make ~ko:"프롬프트 본문" ~en:"Prompt text";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Preset_create_form ->
        [
          {
            Model.key = "name";
            label = Say.make ~ko:"프리셋 이름 ([A-Za-z0-9._-]+)" ~en:"Preset Name ([A-Za-z0-9._-]+)";
            value = "";
            required = true;
            secret = false;
          };
          {
            Model.key = "description";
            label = Say.make ~ko:"설명 (선택)" ~en:"Description (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Addon_decl_form { file_name; mode; _ } -> (
        match mode with
        | `Create ->
            [
              {
                Model.key = "file_name";
                label =
                  Say.make ~ko:"선언 파일명 (*.toml · create)"
                    ~en:"Declaration filename (*.toml · create)";
                value = file_name;
                required = true;
                secret = false;
              };
              {
                Model.key = "source_text";
                label = Say.make ~ko:"TOML 본문" ~en:"TOML source";
                value = "";
                required = true;
                secret = false;
              };
            ]
        | `Save ->
            [
              {
                Model.key = "source_text";
                label = Say.make ~ko:"TOML 본문" ~en:"TOML source";
                value = "";
                required = true;
                secret = false;
              };
            ])
    | Nav.Addon_act_form { instance_id; _ } ->
        [
          {
            Model.key = "action";
            label =
              Say.make
                ~ko:(Printf.sprintf "Add-on 액션 JSON 객체 (%s)" instance_id)
                ~en:(Printf.sprintf "Add-on action JSON object (%s)" instance_id);
            value = "{}";
            required = true;
            secret = false;
          };
        ]
    | Nav.Browser_interact_form { tab_id; _ } ->
        [
          {
            Model.key = "action";
            label =
              Say.make
                ~ko:(Printf.sprintf "동작 (click|fill|scroll|hover|double_click · #%d)" tab_id)
                ~en:(Printf.sprintf "Action (click|fill|scroll|hover|double_click · #%d)" tab_id);
            value = "click";
            required = true;
            secret = false;
          };
          {
            Model.key = "selector";
            label = Say.make ~ko:"CSS 선택자 (selector)" ~en:"CSS selector";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "text";
            label = Say.make ~ko:"입력 텍스트 (fill 용)" ~en:"Text (for fill)";
            value = "";
            required = false;
            secret = false;
          };
          {
            Model.key = "y";
            label = Say.make ~ko:"스크롤 Y px (scroll 용)" ~en:"Scroll delta Y px (for scroll)";
            value = "";
            required = false;
            secret = false;
          };
        ]
  in
  let active_field =
    match kind with
    | Nav.Harness_overrule _ -> 1
    | Nav.Btw_query
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Task_cancel _
    | Nav.Goal_measure_form _
    | Nav.Goal_drop _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Goal_confirm _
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
        0
  in
  {
    kind;
    fields;
    active_field;
    Model.submitting = false;
    Model.submission_id = 0;
    Model.schedule_draft_id = None;
    Model.correction_recovery = None;
    Model.board_draft = Model.Workspace_post Drafts.empty_board_attachments;
    Model.addon_preview_at_open = None;
    Model.skill_target_at_open = None;
    Model.skill_preview_id = None;
    Model.addon_check_failed_for = None;
    Model.note_prefill_id = None;
    Model.goal_standing = None;
    Model.prompt_as_read = None;
    Model.error = None;
  }

let goal_proof_to_confirm (modal : Model.inline_modal_state) =
  match modal.goal_standing with
  | Some
      ( Wire_goal_confirmation.Proven proof
      | Wire_goal_confirmation.Confirmed_unfinished proof ) ->
      Some proof
  | Some (Wire_goal_confirmation.Unproven | Wire_goal_confirmation.Not_waiting)
  | None ->
      None

let reviewing_board (modal : Model.inline_modal_state) =
  match modal.board_draft with
  | Model.Direct_review _ -> true
  | Model.Direct_draft | Model.Workspace_post _ | Model.Attachment_conflict _ -> false

let takes_enter (modal : Model.inline_modal_state) =
  (match modal.board_draft with
   | Model.Direct_review _ | Model.Attachment_conflict _ -> false
   | Model.Direct_draft | Model.Workspace_post _ -> true) &&
  (match modal.kind with
  | Nav.Goal_confirm _ -> Option.is_some (goal_proof_to_confirm modal)
  | _ -> true) [@warning "-4"]

let modal_field_raw_value ~key modal =
  match
    List.find_opt (fun (f : Model.modal_form_field) -> String.equal f.Model.key key) modal.Model.fields
  with
  | Some f -> f.Model.value
  | None -> ""

let modal_active_field_value modal =
  match List.nth_opt modal.Model.fields modal.Model.active_field with
  | Some f -> f.Model.value
  | None -> ""

let modal_field_multiline (field : Model.modal_form_field) =
  not field.Model.secret
  &&
  match field.Model.key with
  | "prompt" | "reason" | "notes" | "note" | "body" | "content" | "text"
  | "task_description" | "task_notes" | "goal_procedure" | "proposal_procedure"
  | "task_completion_contract" | "task_required_evidence"
  | "board_edit_body" | "board_close_summary"
  | "wiki_summary" | "wiki_body" | "wiki_note"
  | "description" | "source_text" | "value" | "args_json" | "addon_binding_json"
  | "goal_measure_spec"
  | "ma_keeper_instructions" | "ma_turn_message"
  | "addon_action_payload" -> true
  | key -> (
      match Discord_reply_store.field_of_key key with
      | Some Discord_reply_store.Content -> true
      | Some Discord_reply_store.Delivery -> false
      | None -> Keeper_group_form.multiline key)

let modal_field_help ~key =
  match key with
  | key when Study_registration.is_source key ->
      Some (Say.make ~ko:"←→ 선택 · 켠 자료와 답안이 출제·채점 모델에 전달될 수 있습니다."
              ~en:"←→ Choose. Selected material and answers can reach the quiz models.")
  | key when String.equal key Study_registration.timezone ->
      Some (Say.make ~ko:"학습 날짜를 구분할 IANA 지역 이름을 적으세요. 예시 Asia/Seoul"
              ~en:"Enter an IANA zone such as Asia/Seoul for study dates.")
  | "memory_act" ->
      Some
        (Say.make
           ~ko:"허용: resume | adopt | restart_reading | skip_item | skip_line"
           ~en:"Allowed: resume | adopt | restart_reading | skip_item | skip_line")
  | "memory_arg" ->
      Some
        (Say.make
           ~ko:"선택 인자: observed / turn_log:line / offset"
           ~en:"Optional arg: observed / turn_log:line / offset")
  | "task_priority" | "goal_priority" ->
      Some
        (Say.make ~ko:"1 (최고) ~ 5 (최저)" ~en:"Integer 1 (highest) to 5 (lowest)")
  | "task_completion_contract" | "task_required_evidence" ->
      Some
        (Say.make ~ko:"생성 후 수정할 수 없습니다. 한 줄에 하나씩 적거나 비워 두세요."
           ~en:"Fixed at creation. One per line or leave blank.")
  | "task_action" ->
      Some
        (Say.make
           ~ko:"허용: claim | start | release | submit_for_verification ([←→] 전환)"
           ~en:"Allowed: claim | start | release | submit_for_verification ([←→] cycle)")
  | "link_goal_id" ->
      Some
        (Say.make
           ~ko:"목표 미연결 작업에 1회만 연결 가능 (이미 연결된 작업은 변경 불가)"
           ~en:"One-time link for goalless tasks (already-linked tasks cannot be re-linked)")
  | "goal_observed_value" ->
      Some (Say.make ~ko:"측정값만 기록합니다. 목표 단계는 그대로입니다."
              ~en:"The observation leaves the goal phase unchanged.")
  | "goal_evidence" ->
      Some (Say.make ~ko:"note:확인 내용 · artifact:상대경로 · board:글번호 · task:작업번호"
              ~en:"note:text · artifact:relative-path · board:post-id · task:task-id")
  | "goal_measure_kind" ->
      Some
        (Say.make
           ~ko:"허용: done_when | count | quantity ([←→] 전환)"
           ~en:"Allowed: done_when | count | quantity ([←→] cycle)")
  | "goal_measure_spec" ->
      Some
        (Say.make
           ~ko:"done_when: 조건 문장 | count: '14 개' | quantity: '<= 100 ms'"
           ~en:"done_when: condition | count: '14 files' | quantity: '<= 100 ms'")
  | "goal_procedure" ->
      Some
        (Say.make
           ~ko:"필수: 기준을 어떻게 측정·확인할지 (URL, board:<id> 등)"
           ~en:"Required: how to observe/verify the measure (URL, board:<id>, etc.)")
  | "confirm_post_delete" ->
      Some
        (Say.make
           ~ko:"'delete' 또는 글 ID를 입력 후 Enter (영구 삭제)"
           ~en:"Type 'delete' or post ID + Enter to delete post")
  | "lifecycle_action" ->
      Some
        (Say.make
           ~ko:"허용: boot | pause | resume | shutdown | reset ([←→] 전환)"
           ~en:"Allowed: boot | pause | resume | shutdown | reset ([←→] cycle)")
  | "confirm_keeper" ->
      Some
        (Say.make
           ~ko:"boot/pause/resume은 비워도 됨 · shutdown/reset 시 Keeper 이름 입력 필수"
           ~en:"Blank OK for boot/pause/resume · type keeper name for shutdown/reset")
  | "confirm_purge_keeper" ->
      Some
        (Say.make
           ~ko:"Keeper 이름을 정확히 입력하고 Enter (설정·런타임 영구 제거)"
           ~en:"Type exact keeper name + Enter to permanently purge keeper")
  | "addon_manifest_path" ->
      Some
        (Say.make
           ~ko:"패키지 매니페스트 경로 (카탈로그 모드에서 [n] 누르면 자동 입력)"
           ~en:"Manifest path (auto-seeded when pressing [n] in Catalog mode)")
  | "addon_binding_json" ->
      Some
        (Say.make
           ~ko:"입력이 없어도 sources 배열을 남겨 두세요."
           ~en:"Keep the sources array even when the package has no inputs.")
  | "addon_action_payload" ->
      Some
        (Say.make
           ~ko:"유효한 JSON 객체 입력 (예: {})"
           ~en:"Valid JSON object (e.g. {})")
  | "addon_action_name" ->
      Some
        (Say.make
           ~ko:"선언된 Add-on 액션 이름 ([←→] 전환)"
           ~en:"Declared addon action name ([←→] cycle)")
  | "confirm_addon_detach" ->
      Some
        (Say.make
           ~ko:"대상과 설정 파일을 확인한 뒤 ID 입력 후 Enter"
           ~en:"Review the target and its declaration. Type the ID and press Enter.")
  | "setup_login_input" ->
      Some
        (Say.make
           ~ko:"CLI가 입력을 기다리는 중: 코드 붙여넣기 또는 빈 칸 Enter (key:enter / key:eof)"
           ~en:"CLI awaits input: paste code or press Enter (blank sends key:enter)")
  | "ma_login_integration" ->
      Some
        (Say.make
           ~ko:"다중 계정 CLI 로그인 대상: claude 또는 codex"
           ~en:"Multi-Account CLI login integration: claude or codex")
  | "ma_key_integration" ->
      Some
        (Say.make
           ~ko:"연동 목록에서 key 연결을 지원하는 연동 ID (예: anthropic, openai, gemini)"
           ~en:"Integration ID supporting key connect (e.g. anthropic, openai, gemini)")
  | "ma_key_secret" ->
      Some
        (Say.make
           ~ko:"마스킹 입력 · 제출 후 메모리에서 즉시 제거되며 화면·로그에 평문 미표시"
           ~en:"Masked input · cleared immediately on submit, never logged or rendered in plaintext")
  | "confirm_provider_account_id" ->
      Some
        (Say.make
           ~ko:"삭제할 provider_account_id를 정확히 입력하고 Enter"
           ~en:"Type the exact provider_account_id and press Enter to remove")
  | "ma_verify_model" ->
      Some
        (Say.make
           ~ko:"[←→]로 고르세요 (검증은 최대 120초 걸립니다)"
           ~en:"Choose with [←→] (the check can take up to 120s)")
  | "ma_verify_effort" | "ma_verify_thinking" ->
      Some
        (Say.make
           ~ko:"[←→]로 고르세요. 비워 두면 서비스가 정합니다"
           ~en:"Choose with [←→]. Left empty, the service decides")
  | "ma_keeper_id" ->
      Some
        (Say.make
           ~ko:
             (Printf.sprintf
                "소문자 영문·숫자·'.'·'_'·'-' 조합 (1~%d자, 대문자·'.'/'..' 및 예약어 불가)"
                Keeper_id.Keeper_name.max_length)
           ~en:
             (Printf.sprintf
                "Lowercase letters, digits, '.', '_', '-' ([a-z0-9._-], 1..%d chars, no uppercase or reserved)"
                Keeper_id.Keeper_name.max_length))
  | "ma_keeper_instructions" ->
      let max_bytes = Wire_personal_keepers.Instructions.max_bytes in
      Some
        (Say.make
           ~ko:
             (Printf.sprintf
                "개인 대화는 Claude Code만 지원합니다. 비우면 기본값을 씁니다 (최대 %d바이트)."
                max_bytes)
           ~en:
             (Printf.sprintf "Personal chat requires Claude Code. Leave blank for default (max %d bytes)."
                max_bytes))
  | key when String.equal key personal_activation_key ->
      Some
        (Say.make
           ~ko:"[←] 부를 때만 [→] 연결 후 내 구독으로 자동 실행 · 변경 불가"
           ~en:"[←] On demand [→] Auto uses your plan once linked. Choice is final.")
  | "ma_runtime_id" ->
      Some
        (Say.make
           ~ko:"[←→]로 내 계정의 모델을 고르세요"
           ~en:"Choose a model of your accounts with [←→]")
  | "ma_turn_message" ->
      Some
        (Say.make
           ~ko:"개인 Keeper로 보낼 메시지 (UTF-8 최대 4096바이트 · 응답 최대 120초)"
           ~en:"Message to personal keeper (UTF-8 max 4096 bytes · up to 120s)")
  | "connector" ->
      Some
        (Say.make
           ~ko:"예: discord, telegram (←→로 순환)"
           ~en:"e.g. discord, telegram (←→ to cycle)")
  | "verdict" ->
      Some
        (Say.make ~ko:"허용: approve | reject" ~en:"Allowed: approve | reject")
  | "notes_hash" ->
      Some
        (Say.make
           ~ko:"64자리 소문자 16진수 해시"
           ~en:"64 lowercase hex characters")
  | "recurrence" ->
      Some
        (Say.literal "once · every 30m · daily 09:00 KST · cron 0 9 * * 1-5 UTC")
  | "first_run" ->
      Some
        (Say.make
           ~ko:"10m처럼 적으세요. daily·cron은 비우거나 YYYY-MM-DD로 시작일을 적어도 됩니다."
           ~en:"Use a delay like 10m. For daily or cron, a blank or YYYY-MM-DD also works.")
  | "query" ->
      Some
        (Say.make
           ~ko:"검색어 입력 (코드 검색은 2..200바이트)"
           ~en:"Enter query (ripgrep search: 2..200 bytes)")
  | "token" ->
      Some
        (Say.make
           ~ko:"마스킹 처리됨 — 화면·로그에 평문 미노출"
           ~en:"Masked input — never echoed in plain text")
  | key -> (
      match Discord_reply_store.field_of_key key with
      | Some Discord_reply_store.Delivery ->
          Some
            (Say.make
               ~ko:"files: 파일로 첨부 | voice: 음성 파일 1개를 음성 메시지로(글 없음)"
               ~en:"files: attach as files | voice: one sound file as a voice message, no text")
      | Some Discord_reply_store.Content -> None
      | None -> Keeper_group_form.help key)

let modal_field_value ~key modal = String.trim (modal_field_raw_value ~key modal)

let connector_form_allows_server modal =
  String.equal (modal_field_value ~key:"connector" modal) "discord"

let connector_form_requested_scope modal =
  match String.lowercase_ascii (modal_field_value ~key:"kind" modal) with
  | "" | "channel" -> Some Wire_connectors.Channel_names
  | "server" -> Some Wire_connectors.Server_names
  | _ -> None

let connector_form_names_scope modal =
  match connector_form_requested_scope modal with
  | Some Wire_connectors.Server_names as scope ->
      if connector_form_allows_server modal then scope else None
  | (Some (Wire_connectors.Channel_names | Wire_connectors.Person_names) | None) as scope -> scope

let modal_update_active_field f modal =
  let fields =
    List.mapi
      (fun idx (fld : Model.modal_form_field) ->
        if Int.equal idx modal.Model.active_field then { fld with Model.value = f fld.Model.value }
        else fld)
      modal.Model.fields
  in
  let correction_recovery = match modal.correction_recovery with
    | Some (Model.Reviewed_label reviewed) ->
        Some (Model.Reviewed_label { reviewed with confirm_another = false })
    | (Some (Model.Checking_label _) | None) as previous -> previous
  in
  let next = { modal with fields; correction_recovery; Model.skill_preview_id = None; Model.note_prefill_id = None;
                            Model.addon_check_failed_for = None; Model.error = None } in
  if Nav.equal_inline_action_kind modal.Model.kind Nav.Connector_form
     && connector_form_requested_scope modal <> connector_form_requested_scope next then
    { next with Model.fields = List.map
        (fun (fld : Model.modal_form_field) ->
          if String.equal fld.Model.key "channel" then { fld with Model.value = "" } else fld)
        fields }
  else next

let modal_cycle_field ~delta modal =
  let len = List.length modal.Model.fields in
  if len <= 0 then modal
  else
    let next = (modal.Model.active_field + delta) mod len in
    let active_field = if next < 0 then next + len else next in
    { modal with Model.active_field }

let is_editable (m : Model.t) (modal : Model.inline_modal_state) =
  let waits_for_question =
    match m.drafts.btw with
    | Drafts.Btw_idle -> true
    | Drafts.Btw_sending _ | Drafts.Btw_streaming _ | Drafts.Btw_answered _
    | Drafts.Btw_failed _ ->
        false
  in
  (not modal.submitting)
  && not (reviewing_board modal)
  && ((match modal.kind with
      | Nav.Btw_query -> waits_for_question
      | Nav.Goal_confirm _
      | Nav.Board_author_form { action = Nav.Reopen_board_post; _ } -> false
      | _ -> true) [@warning "-4"])
