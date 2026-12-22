open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let ctl ~now (m : Model.t) ~(action : Slash.keeper_ctl_action) ~(target : string option) =
  let resolve_keeper () =
    match target with
    | Some t when not (String.equal (String.trim t) "") ->
        Some (String.trim t)
    | Some _ | None -> Model.target_keeper m
  in
  let expected_ws () =
    Option.map
      (fun (ws : Wire_common.workspace_identity) ->
        {
          Wire_work.base_path = ws.base_path;
          masc_root = ws.masc_root;
        })
      m.server_identity.workspace
  in
  let no_keeper () =
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Say.make ~ko:"대상 키퍼를 먼저 선택하거나 이름을 입력하세요"
           ~en:"Select a target keeper or pass keeper name")
        m
    , [] )
  in
  let no_workspace () =
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Say.make ~ko:"서버 워크스페이스 정보가 아직 로드되지 않았습니다"
           ~en:"Server workspace identity not loaded yet")
        m
    , [] )
  in
  match action with
  | Slash.Ctl_boot -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("키퍼 부팅 요청 중: " ^ keeper)
                 ~en:("Booting keeper: " ^ keeper))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_keeper_control_lifecycle
                      { keeper; action = `Boot; expected_workspace = None };
                };
            ] ))
  | Slash.Ctl_up -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("키퍼 시작(up) 요청 중: " ^ keeper)
                 ~en:("Starting keeper (up): " ^ keeper))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_keeper_control_lifecycle
                      {
                        keeper;
                        action = `Up;
                        expected_workspace = expected_ws ();
                      };
                };
            ] ))
  | Slash.Ctl_shutdown -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          Update_nav.open_inline_modal m
            (Nav.Keeper_control_confirm
               { keeper; action = Nav.Keeper_act_shutdown }))
  | Slash.Ctl_reset -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          Update_nav.open_inline_modal m
            (Nav.Keeper_control_confirm
               { keeper; action = Nav.Keeper_act_reset }))
  | Slash.Ctl_clear -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          Update_nav.open_inline_modal m (Nav.Keeper_clear_form keeper))
  | Slash.Ctl_pause -> (
      match (resolve_keeper (), expected_ws ()) with
      | None, _ -> no_keeper ()
      | Some _, None -> no_workspace ()
      | Some keeper, Some expected_workspace ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("키퍼 일시 정지 요청 중: " ^ keeper)
                 ~en:("Pausing keeper: " ^ keeper))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_keeper_directive
                      {
                        keeper;
                        directive = Wire_keeper_context.Directive_pause;
                        expected_workspace;
                      };
                };
            ] ))
  | Slash.Ctl_wakeup -> (
      match (resolve_keeper (), expected_ws ()) with
      | None, _ -> no_keeper ()
      | Some _, None -> no_workspace ()
      | Some keeper, Some expected_workspace ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("키퍼 기상 요청 중: " ^ keeper)
                 ~en:("Waking keeper: " ^ keeper))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_keeper_directive
                      {
                        keeper;
                        directive = Wire_keeper_context.Directive_wakeup;
                        expected_workspace;
                      };
                };
            ] ))
  | Slash.Ctl_resume -> (
      match (resolve_keeper (), expected_ws ()) with
      | None, _ -> no_keeper ()
      | Some _, None -> no_workspace ()
      | Some keeper, Some expected_workspace ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("키퍼 재개 요청 중: " ^ keeper)
                 ~en:("Resuming keeper: " ^ keeper))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_keeper_directive
                      {
                        keeper;
                        directive =
                          Wire_keeper_context.Directive_resume
                            { operator_operation_id = Random_id.uuid_v7 () };
                        expected_workspace;
                      };
                };
            ] ))
  | Slash.Ctl_checkpoints -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          let keeper_context =
            Keeper_context_store.set_subtab ~keeper
              Keeper_context_store.Ctx_flow m.keeper_context
          in
          let m1, cmds1 =
            Update_nav.jump_to_keeper ~preserve_return:true
              ~tab:Nav.Keeper_trace
              ~trace_section:Keeper_context_store.Trace_context
              { m with keeper_context } keeper
          in
          ( m1
          , cmds1
            @ [
                Cmd.Http_get
                  {
                    epoch = m1.epoch;
                    req = Cmd.Get_keeper_checkpoints { keeper };
                  };
              ] ))
  | Slash.Ctl_purge_preview -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("체크포인트 정리 미리보기 계산 중: " ^ keeper)
                 ~en:("Previewing checkpoint purge: " ^ keeper))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_keeper_checkpoints
                      { keeper; action = `Preview_purge };
                };
            ] ))
  | Slash.Ctl_purge_apply -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          Update_nav.open_inline_modal m
            (Nav.Keeper_control_confirm
               { keeper; action = Nav.Keeper_act_apply_purge }))
  | Slash.Ctl_delete_history -> (
      match resolve_keeper () with
      | None -> no_keeper ()
      | Some keeper ->
          Update_nav.open_inline_modal m
            (Nav.Keeper_control_confirm
               { keeper; action = Nav.Keeper_act_delete_history }))
  | Slash.Ctl_note -> (
      match Model.target_keeper m with
      | None -> no_keeper ()
      | Some keeper -> (
          match target with
          | Some txt when not (String.equal (String.trim txt) "") ->
              let text = String.trim txt in
              if String.length text > 4096 then
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make ~ko:"운영자 노트는 4096바이트를 초과할 수 없습니다"
                       ~en:"Operator note cannot exceed 4096 bytes")
                    m
                , [] )
              else
                Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make ~ko:("운영자 노트 저장 중: " ^ keeper)
                       ~en:("Saving operator note for " ^ keeper))
                    m
                |> Update_nav.post_keeper_operator_note ~keeper ~text ~modal_submission_id:None
          | Some _ | None ->
              let m_open, cmds =
                Update_nav.open_inline_modal m
                  (Nav.Keeper_operator_note_form keeper)
              in
              let read_id, m_open = Model.next_modal_submission_id m_open in
              let inline_modal =
                Option.map
                  (fun (modal : Model.inline_modal_state) ->
                    { modal with note_prefill_id = Some read_id })
                  m_open.inline_modal
              in
              ( { m_open with inline_modal }
              , cmds
                @ [
                    Cmd.Http_get
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Get_keeper_operator_note
                            { keeper; modal_prefill_id = Some read_id };
                      };
                  ] )))
  | Slash.Ctl_run_next -> (
      match Model.target_keeper m with
      | None -> no_keeper ()
      | Some keeper -> (
          let req_id_opt =
            match target with
            | Some rid when not (String.equal (String.trim rid) "") ->
                Some (String.trim rid)
            | Some _ | None ->
                Drafts.pending_txs_for_keeper ~keeper m.drafts
                |> List.find_map (fun (tx : Drafts.pending_message) ->
                       match tx.state with
                       | Drafts.Queued -> tx.operation_id
                       | Drafts.Sending
                       | Drafts.Pending_processing
                       | Drafts.Confirming_delivery
                       | Drafts.Interrupting
                       | Drafts.Delivered
                       | Drafts.No_operation_record
                       | Drafts.Failed_retryable _ ->
                           None)
          in
          match req_id_opt with
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:"우선 실행할 서버 대기 요청 ID가 없습니다 (/ctl run-next <operation_id>)"
                     ~en:"No server-queued operation found (pass /ctl run-next <operation_id>)")
                  m
              , [] )
          | Some request_id ->
              let interrupt_token =
                Option.map
                  (fun (t : Wire_fleet.active_turn) -> t.interrupt_token)
                  (Fleet_store.active_turn_for ~keeper m.fleet)
              in
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:("우선 실행(run-next) 요청 중: " ^ request_id)
                     ~en:("Prioritizing queued message: " ^ request_id))
                  m
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_keeper_run_next
                          { keeper; request_id; interrupt_token };
                    };
                ] )))

let gate ~now (m : Model.t) (gate_act : Slash.gate_action) =
  let ws_opt =
    Option.map
      (fun (w : Wire_common.workspace_identity) : Wire_work.expected_workspace
        -> { base_path = w.base_path; masc_root = w.masc_root })
      m.server_identity.workspace
  in
  let parse_mode_or_err raw ~external_lane =
    match Wire_work.gate_mode_of_string raw with
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_error
            (Say.make
               ~ko:("잘못된 Gate 모드: " ^ raw ^ " (manual|auto_judge|always_allow)")
               ~en:("Invalid Gate mode: " ^ raw ^ " (manual|auto_judge|always_allow)"))
            m
        , [] )
    | Some mode ->
        let work =
          { m.work with gate_snapshot = Observed.invalidate m.work.gate_snapshot }
        in
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:(Printf.sprintf "%s Gate 모드 변경 중: %s"
                      (if external_lane then "외부 서비스" else "워크스페이스")
                      (Wire_work.gate_mode_to_string mode))
               ~en:(Printf.sprintf "Updating %s Gate mode: %s"
                      (if external_lane then "external" else "workspace")
                      (Wire_work.gate_mode_to_string mode)))
            { m with work }
        , [
            Cmd.Http_post
              {
                epoch = m.epoch;
                req = Cmd.Post_gate_mode { external_lane; mode };
              };
          ] )
  in
  match gate_act with
  | Slash.Gate_mode_set raw -> parse_mode_or_err raw ~external_lane:false
  | Slash.Gate_external_mode_set raw ->
      parse_mode_or_err raw ~external_lane:true
  | Slash.Gate_rule_delete id ->
      let work =
        { m.work with gate_snapshot = Observed.invalidate m.work.gate_snapshot }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("Always-Approve 규칙 삭제 중: " ^ id)
             ~en:("Deleting Always-Approve rule: " ^ id))
          { m with work }
      , [
          Cmd.Http_post
            { epoch = m.epoch; req = Cmd.Post_gate_rule_delete { id } };
        ] )
  | Slash.Gate_approve_always id ->
      let work =
        { m.work with gate_snapshot = Observed.invalidate m.work.gate_snapshot }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("게이트 승인 + Always-Approve 규칙 저장 중: " ^ id)
             ~en:("Approving & saving Always-Approve rule: " ^ id))
          { m with work }
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req =
                Cmd.Post_gate_resolution_policy
                  {
                    id;
                    approved = true;
                    reason = None;
                    remember_rule = true;
                    rule_expires_at = None;
                    expected_workspace = ws_opt;
                  };
            };
        ] )
  | Slash.Gate_retry id -> (
      match Work_store.retry_meta_for_id ~id m.work with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:("재시도 메타데이터가 없는 승인 ID입니다 (먼저 수신함 새로고침): " ^ id)
                 ~en:("No retry metadata for approval ID (refresh Inbox first): " ^ id))
              m
          , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_gate_pending } ] )
      | Some meta ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:("Auto-Judge 재시도 요청 중: " ^ id)
                 ~en:("Retrying Auto-Judge for " ^ id))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_gate_retry { meta; expected_workspace = ws_opt };
                };
            ] ))
  | Slash.Gate_keeper_mode_set { keeper; mode = raw_mode } -> (
      match Wire_work.keeper_tool_approval_mode_of_string raw_mode with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make
                 ~ko:("잘못된 키퍼 승인 모드: " ^ raw_mode ^ " (auto|yolo)")
                 ~en:("Invalid keeper approval mode: " ^ raw_mode ^ " (auto|yolo)"))
              m
          , [] )
      | Some mode ->
          let work =
            {
              m.work with
              tool_approval_modes =
                Observed.invalidate m.work.tool_approval_modes;
            }
          in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:(Printf.sprintf "키퍼 승인 모드 설정 중: %s=%s" keeper
                        (Wire_work.keeper_tool_approval_mode_to_string mode))
                 ~en:(Printf.sprintf "Setting keeper approval mode: %s=%s"
                        keeper
                        (Wire_work.keeper_tool_approval_mode_to_string mode)))
              { m with work }
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req = Cmd.Post_keeper_tool_approval_mode { keeper; mode };
                };
            ] ))
  | Slash.Gate_ack_uncertain { keeper; consume_id } ->
      let work =
        {
          m.work with
          late_approval_attempts =
            Observed.invalidate m.work.late_approval_attempts;
        }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("불확실 늦은 승인 확인 요청 중: " ^ consume_id)
             ~en:("Acknowledging uncertain late approval: " ^ consume_id))
          { m with work }
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_hitl_ack_uncertain { keeper; consume_id };
            };
        ] )
  | Slash.Gate_restore_late ->
      let work =
        {
          m.work with
          late_approval_attempts =
            Observed.invalidate m.work.late_approval_attempts;
        }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"늦은 승인 저널 복원 요청 중…"
             ~en:"Restoring late-approval journal…")
          { m with work }
      , [
          Cmd.Http_post
            { epoch = m.epoch; req = Cmd.Post_hitl_late_approval_restore };
        ] )

let exec ~now (m : Model.t) ~(tool_name : string) ~(args_json : string option) =
  let raw_args =
    match args_json with
    | Some s when not (String.equal (String.trim s) "") -> String.trim s
    | Some _ | None -> "{}"
  in
  match Yojson.Safe.from_string raw_args with
  | `Assoc _ as arguments ->
      let runtime, rpc_id = Runtime_store.next_mcp_rpc_id m.runtime in
      let req = Cmd.Post_mcp_tools_call { rpc_id; tool_name; arguments } in
      let runtime =
        { runtime with
          (* A new call: the previous call's result is not this one's. *)
          mcp_call_result =
            Observed.reserve (Cmd.read_of_post ~epoch:m.epoch ~now req) Observed.unreported }
      in
      let m_exec = { m with runtime } in
      let insp = Nav.Tool_inspector tool_name in
      let m_dive, dive_cmds =
        if Option.equal Nav.equal_inspector (Model.active_inspector m_exec) (Some insp)
        then (m_exec, [])
        else Update_nav.open_inspector m_exec insp
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("MCP 도구 실행 중: " ^ tool_name)
             ~en:("Executing MCP tool: " ^ tool_name))
          m_dive
      , dive_cmds @ [ Cmd.Http_post { epoch = m.epoch; req } ] )
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Say.make
             ~ko:"/exec 인자는 JSON 객체({ ... })여야 합니다"
             ~en:"/exec arguments must be a JSON object ({ ... })")
          m
      , [] )
  | exception Yojson.Json_error msg ->
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Say.make
             ~ko:("/exec JSON 파싱 오류: " ^ msg)
             ~en:("/exec JSON parse error: " ^ msg))
          m
      , [] )

let skill ~now (m : Model.t) (act : Slash.skill_action) =
  let prefill_field ~key ~value (m_in : Model.t) =
    match m_in.inline_modal with
    | None -> m_in
    | Some modal ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key key then { f with value } else f)
            modal.fields
        in
        { m_in with inline_modal = Some { modal with fields } }
  in
  match act with
  | Slash.Skill_refresh ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"스킬 카탈로그 새로고침 중…"
             ~en:"Refreshing skill catalog…")
          m
      , [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_skills_refresh } ]
      )
  | Slash.Skill_new ->
      let m0 =
        { m with runtime = { m.runtime with skill_editor_preview = Observed.absent } }
      in
      let m1, cmds = Update_nav.open_inline_modal m0 Nav.Skill_create_form in
      let m2 =
        match Observed.to_option m.runtime.skill_editor_sources with
        | Some (first :: _) -> prefill_field ~key:"source_id" ~value:first m1
        | Some [] | None -> m1
      in
      (m2, cmds)
  | Slash.Skill_read ref_s ->
      Update_nav.open_inspector m (Nav.Skill_inspector ref_s)
  | Slash.Skill_edit ref_s -> (
      match Runtime_store.skill_mutation_target ~reference:ref_s m.runtime with
      | Some (Runtime_store.Loaded_skill { access = Wire_runtime.Skill_read_only; _ }) ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:("읽기 전용 스킬 소스입니다 — 편집할 수 없습니다: " ^ ref_s)
                 ~en:("Skill source is read-only — cannot edit: " ^ ref_s))
              m
          , [] )
      | Some (Runtime_store.Loaded_skill ({ access = Wire_runtime.Skill_read_write; _ } as loaded)) ->
          let m1, cmds =
            Update_nav.open_inline_modal m
              (Nav.Skill_edit_form { reference = loaded.reference })
          in
          ( prefill_field ~key:"source_text"
              ~value:loaded.source_text m1
          , cmds )
      | Some (Runtime_store.Catalog_skill _) | None ->
          let m1, cmds =
            Update_nav.open_inspector m (Nav.Skill_inspector ref_s)
          in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:"스킬 원문 로드 중 — 로드 후 [e]로 편집하세요"
                 ~en:"Loading skill source — press [e] once loaded to edit")
              m1
          , cmds ))
  | Slash.Skill_delete ref_s -> (
      match Runtime_store.skill_mutation_target ~reference:ref_s m.runtime with
      | Some (Runtime_store.Loaded_skill { access = Wire_runtime.Skill_read_only; _ }) ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:("읽기 전용 스킬 소스입니다 — 삭제할 수 없습니다: " ^ ref_s)
                 ~en:("Skill source is read-only — cannot delete: " ^ ref_s))
              m
          , [] )
      | Some (Runtime_store.Loaded_skill { access = Wire_runtime.Skill_read_write; _ }
             | Runtime_store.Catalog_skill _) | None ->
          Update_nav.open_inline_modal m
            (Nav.Skill_delete_confirm { reference = ref_s }))

let prompt ~now (m : Model.t) (act : Slash.prompt_action) =
  let prefill_field ~key ~value (m_in : Model.t) =
    match m_in.inline_modal with
    | None -> m_in
    | Some modal ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key key then { f with value } else f)
            modal.fields
        in
        { m_in with inline_modal = Some { modal with fields } }
  in
  match act with
  | Slash.Prompt_set { key; value = None } ->
      let m1, cmds =
        Update_nav.open_inline_modal m (Nav.Prompt_override_form { key })
      in
      let current_val =
        match Observed.to_option m.runtime.prompts_catalog with
        | Some cat -> (
            match
              List.find_opt
                (fun (p : Wire_runtime.prompt_item) ->
                  String.equal p.key key)
                cat.prompts
            with
            | Some p -> Some p.effective
            | None -> None)
        | None -> None
      in
      let m2 =
        match current_val with
        | Some v ->
            prefill_field ~key:"value" ~value:v m1
        | None -> m1
      in
      (m2, cmds)
  | Slash.Prompt_set { key; value = Some v } ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("프롬프트 오버라이드 저장 중: " ^ key)
             ~en:("Saving prompt override: " ^ key))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_prompt_override { key; value = Some v; modal_submission_id = None };
            };
        ] )
  | Slash.Prompt_clear key ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("프롬프트 오버라이드 해제 중: " ^ key)
             ~en:("Clearing prompt override: " ^ key))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_prompt_override { key; value = None; modal_submission_id = None };
            };
        ] )
  | Slash.Param_set { key; value_raw = None } ->
      let m1, cmds =
        Update_nav.open_inline_modal m
          (Nav.Runtime_param_set_form { param_key = key })
      in
      let cur_val =
        match Observed.to_option m.runtime.runtime_params with
        | Some rp -> (
            match
              List.find_opt
                (fun (p : Wire_runtime.runtime_param_item) ->
                  String.equal p.key key)
                rp.parameters
            with
            | Some p -> Some (Yojson.Safe.to_string p.current)
            | None -> None)
        | None -> None
      in
      let m2 =
        match cur_val with
        | Some v -> prefill_field ~key:"value" ~value:v m1
        | None -> m1
      in
      (m2, cmds)
  | Slash.Param_set { key; value_raw = Some raw } ->
      let value =
        try Yojson.Safe.from_string (String.trim raw)
        with Yojson.Json_error _ -> `String raw
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("런타임 파라미터 설정 중: " ^ key)
             ~en:("Setting runtime param: " ^ key))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_runtime_param_set { param_key = key; value; modal_submission_id = None };
            };
        ] )
  | Slash.Param_clear key ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("런타임 파라미터 기본값 복원 중: " ^ key)
             ~en:("Clearing runtime param: " ^ key))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_runtime_param_clear { param_key = key };
            };
        ] )

let preset ~now (m : Model.t) (act : Slash.preset_action) =
  let jump_to_presets (m_in : Model.t) =
    let nav =
      {
        m_in.nav with
        workspace = Nav.Runtime;
        inspector = None;
        inspector_return = None;
        workspace_return_stack = [];
        overlay = None;
        pane_index = 0;
        pre_zoom_pane_index = None;
        zoomed = false;
        inspector_scroll_offset = 0;
        keeper_detail_scroll_offset = 0;
        json_scroll_offset = 0;
      }
    in
    let runtime =
      m_in.runtime
      |> Runtime_store.set_tab Nav.Runtime_tools_usage
      |> Runtime_store.set_tools_subview Runtime_store.Tools_prompts_presets
      |> Runtime_store.set_prompts_presets_section Runtime_store.Sec_presets
    in
    let next = { m_in with nav; runtime; ask_modal = None } in
    (next, View_fetches.fetches_for_current_view next)
  in
  match act with
  | Slash.Preset_list -> jump_to_presets m
  | Slash.Preset_show name ->
      let nav =
        {
          m.nav with
          workspace = Nav.Runtime;
          inspector = None;
          inspector_return = None;
          workspace_return_stack = [];
          overlay = None;
          pane_index = 0;
          pre_zoom_pane_index = None;
          zoomed = false;
          inspector_scroll_offset = 0;
          keeper_detail_scroll_offset = 0;
          json_scroll_offset = 0;
        }
      in
      let runtime =
        m.runtime
        |> Runtime_store.set_tab Nav.Runtime_tools_usage
        |> Runtime_store.set_tools_subview
             Runtime_store.Tools_prompts_presets
        |> Runtime_store.select_preset_by_name name
      in
      let next = { m with nav; runtime; ask_modal = None } in
      let vf = View_fetches.fetches_for_current_view next in
      let target_path = Wire_runtime.preset_show_path ~name in
      let already_fetching =
        List.exists
          (function
            | Cmd.Http_get { req; _ } ->
                String.equal (Cmd.get_request_path req) target_path
            | Cmd.Http_post _
            | Cmd.Http_put _
            | Cmd.Http_delete _
            | Cmd.Http_post_stream _
            | Cmd.Batch _
            | Cmd.Sync_streams _
            | Cmd.Update_workspace_guard _
            | Cmd.Voice_cmd _
            | Cmd.Copy_clipboard _
            | Cmd.Render_memory_diagram _
            | Cmd.Cancel_memory_diagram
            | Cmd.Hang_up_models
            | Cmd.Fetch_artifact_and_copy _
            | Cmd.Export_artifact _
            | Cmd.Upload_attachment_file _
            | Cmd.Paste_clipboard_image _
            | Cmd.Fetch_inspector_image _
            | Cmd.Export_attachment _
            | Cmd.Play_media _
            | Cmd.Stop_media_playback
            | Cmd.Open_memory_postcard _
            | Cmd.Open_external_url _
            | Cmd.Open_editor_escape_hatch _
            | Cmd.Open_terminal_program _
            | Cmd.Start_local_server
            | Cmd.Open_keeper_gift_windows _
            | Cmd.Set_bearer_token _
            | Cmd.Reset_bearer_token_to_default
            | Cmd.Restart_tui
            | Cmd.Quit _ ->
                false)
          vf
      in
      let extra =
        if already_fetching then []
        else
          [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_preset_show { name } } ]
      in
      (next, vf @ extra)
  | Slash.Preset_save { name; description } ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("프리셋 저장 중: " ^ name)
             ~en:("Saving preset: " ^ name))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_preset_save { name; description };
            };
        ] )
  | Slash.Preset_create { name = None; _ } ->
      Update_nav.open_inline_modal m Nav.Preset_create_form
  | Slash.Preset_create { name = Some name; description } ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("프리셋 생성 중: " ^ name)
             ~en:("Creating preset: " ^ name))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_preset_create { name; description };
            };
        ] )
  | Slash.Preset_restore name ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("프리셋 복원 중: " ^ name)
             ~en:("Restoring preset: " ^ name))
          m
      , [
          Cmd.Http_post
            { epoch = m.epoch; req = Cmd.Post_preset_restore { name } };
        ] )
  | Slash.Preset_delete name ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("프리셋 삭제 중: " ^ name)
             ~en:("Deleting preset: " ^ name))
          m
      , [
          Cmd.Http_post
            { epoch = m.epoch; req = Cmd.Post_preset_delete { name } };
        ] )
