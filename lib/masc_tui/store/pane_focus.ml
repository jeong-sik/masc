open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let active_focus_scope m =
  if Model.is_too_small_viewport m.Model.viewport then
    Nav.Overlay_focused (Nav.System_gate Nav.Micro_viewport)
  else
    match m.Model.nav.Model.overlay with
    | Some ov -> Nav.Overlay_focused ov
    | None ->
        if Model.equal_breakpoint m.Model.breakpoint Model.Micro then
          Nav.Overlay_focused (Nav.System_gate Nav.Micro_viewport)
        else if Drafts.is_focused m.Model.drafts then Nav.Composer_focused
        else if Sidebar_layout.sidebar_has_focus m then Nav.Workspace_focused m.Model.nav.Model.workspace
        else (
          match Model.active_inspector m with
          | Some insp -> Nav.Inspector_focused insp
          | None ->
              if
                Nav.equal_workspace m.Model.nav.Model.workspace Nav.Work
                && Nav.equal_work_tab m.Model.work.active_tab Nav.Work_inbox
                && Work_store.equal_inbox_subview m.Model.work.inbox_subview
                     Work_store.Inbox_queue
                && (m.Model.nav.Model.pane_index = 1 || Pane_layout.focusable_pane_count m <= 1)
                &&
                if
                  not (Attention.is_empty m.Model.attention)
                  || Option.is_some m.Model.attention.selected_id
                then
                  match
                    Attention.current_filtered_item ~query:m.Model.work.filter_query
                      m.Model.attention
                  with
                  | Some { payload = Attention.Payload_ask _; id; _ } ->
                      not (Attention.busy ~id m.Model.attention)
                  | Some
                      {
                        payload =
                          ( Attention.Payload_tool_approval _
                          | Attention.Payload_gate _
                          | Attention.Payload_goal_confirmation _ );
                        _;
                      }
                  | None ->
                      false
                else
                  match Work_store.selected_open_ask m.Model.work with
                  | None -> false
                  | Some ask ->
                      let id = Attention.ask_id ~keeper:ask.keeper ~ask_id:ask.ask_id in
                      not (Attention.busy ~id m.Model.attention)
              then Nav.Ask_choice_focused
              else Nav.Workspace_focused m.Model.nav.Model.workspace)

let focus_scope_chain m =
  let micro_locked =
    Model.is_too_small_viewport m.Model.viewport || Model.equal_breakpoint m.Model.breakpoint Model.Micro
  in
  let approval_strip_active =
    if Sidebar_layout.sidebar_has_focus m then false
    else if
      (not micro_locked)
      && Option.is_none m.Model.nav.Model.overlay
      && Option.is_none m.Model.nav.Model.inspector
      && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Work
      && Nav.equal_work_tab m.Model.work.active_tab Nav.Work_inbox
    then
      if
        Work_store.equal_inbox_subview m.Model.work.inbox_subview
          Work_store.Inbox_queue
      then
        match
          Attention.current_filtered_item ~query:m.Model.work.filter_query m.Model.attention
        with
        | Some e -> not (Attention.busy ~id:e.id m.Model.attention)
        | None -> false
      else false
    else Option.is_some (Fast_approval_strip.fast_approval_strip_item m)
  in
  Keymap.scope_chain_of_focus ~approval_strip_active (active_focus_scope m)

(* Where the app routes keys. Whether the terminal window has focus does not
   move them. *)
let keys_reach_body m =
  (not (Model.is_too_small_viewport m.Model.viewport))
  && (not (Model.equal_breakpoint m.Model.breakpoint Model.Micro))
  && Option.is_none m.Model.nav.Model.overlay
  && (not m.Model.nav.Model.filter_focused)
  && (not (Sidebar_layout.sidebar_has_focus m))
  && not (Drafts.is_focused m.Model.drafts)

let body_has_focus m = m.Model.terminal_focused && keys_reach_body m

let pane_takes_keys m idx =
  keys_reach_body m && Int.equal m.Model.nav.Model.pane_index idx

let pane_focused m idx = m.Model.terminal_focused && pane_takes_keys m idx

let personal_memory_in_front m =
  match Personal_memory_store.view m.Model.personal_memory with
  | Some view
    when Nav.equal_workspace m.Model.nav.Model.workspace Nav.Keepers
         && Nav.equal_keeper_tab m.Model.fleet.keeper_dive_tab Nav.Keeper_memory
         && Option.equal String.equal (Model.selected_keeper_name m)
              (Some view.keeper) ->
      Some view
  | Some _ | None -> None

let personal_memory_takes_keys m =
  if
    keys_reach_body m
    && Option.is_none (Model.active_inspector m)
    && (m.Model.nav.Model.pane_index >= 1 || Model.is_zoomed_active m)
  then personal_memory_in_front m
  else None

let personal_memory_focused m =
  if m.Model.terminal_focused then personal_memory_takes_keys m else None

(* A paste can arrive while the terminal window is out of focus, and it
   belongs to the reason like any other. *)
let personal_memory_confirming m =
  match personal_memory_takes_keys m with
  | None -> false
  | Some view -> (
      match view.retraction with
      | Personal_memory_store.Confirming _ -> true
      | Idle | Withdrawn | Sending _ | Answered _ -> false)

let models_in_front m =
  Nav.equal_workspace m.Model.nav.Model.workspace Nav.Runtime
  && Nav.equal_runtime_tab m.Model.runtime.active_tab Nav.Runtime_models

let models_takes_keys m =
  models_in_front m && keys_reach_body m
  && Option.is_none (Model.active_inspector m)
  && Rbac.is_allowed m.Model.auth_session Rbac.Admin_only

let models_finds_lines m =
  models_takes_keys m
  && Option.is_some (Observed.to_option m.Model.runtime.models.settings)

let models_types_text m =
  models_takes_keys m && Models_store.types_text m.Model.runtime.models

let detail_pane_focused ~detail_index m =
  if Model.is_zoomed_active m then body_has_focus m
  else pane_focused m detail_index

(* The preset whose detail the keys go to. *)
let preset_detail_takes_keys m =
  if
    keys_reach_body m
    && Option.is_none (Model.active_inspector m)
    && (m.Model.nav.Model.pane_index >= 1 || Model.is_zoomed_active m)
    && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Runtime
    && Nav.equal_runtime_tab m.Model.runtime.active_tab Nav.Runtime_tools_usage
    && Runtime_state.equal_tools_subview m.Model.runtime.tools_subview
         Runtime_state.Tools_prompts_presets
    && Runtime_state.equal_prompts_presets_section m.Model.runtime.pp_section
         Runtime_state.Sec_presets
  then Runtime_prompts_store.selected_preset_manifest m.Model.runtime
  else None

let asks_to_restore_preset m =
  match m.Model.runtime.preset_restore with
  | Some (asked, Runtime_state.Restore_asked) ->
      Option.exists
        (fun (preset : Wire_presets.preset_manifest) ->
          String.equal preset.name asked)
        (preset_detail_takes_keys m)
  | Some
      ( _
      , ( Runtime_state.Restore_sent | Runtime_state.Restore_failed _
        | Runtime_state.Restore_unknown _
        | Runtime_state.Restore_done _ ) )
  | None ->
      false

(* [alone] names the card when nothing else on the screen takes the focus. *)
let dive_label m ~pane_prefix ~alone =
  match Pane_layout.dive_panes m, Pane_layout.focused_dive_pane m with
  | [ Work_dive_panes.Raw_json _ ], _ -> Say.make ~ko:"JSON 트리" ~en:"JSON TREE"
  | ([] | [ _ ]), _ | _, None -> alone
  | _, Some (Raw_json _) -> pane_prefix ~ko:"JSON 트리" ~en:"JSON Tree"
  | _, Some (Goal_tasks _) -> pane_prefix ~ko:"연결 작업" ~en:"Linked Tasks"
  | _, Some (Goal_verifications _) -> pane_prefix ~ko:"검증 실행" ~en:"Verifier Runs"
  | _, Some (Task_description _) -> pane_prefix ~ko:"작업 설명" ~en:"Description"
  | _, Some (Task_verification _) -> pane_prefix ~ko:"검증 증거" ~en:"Verification"
  | _, Some (Verification_card _) -> pane_prefix ~ko:"검증 상세" ~en:"Verification"

let active_focus_label m =
  let pane_prefix ~ko ~en =
    let n = Pane_layout.focusable_pane_count m in
    if n > 1 then
      let idx = Int.min n (Int.max 1 (m.Model.nav.Model.pane_index + 1)) in
      let prefix = Int.to_string idx ^ "/" ^ Int.to_string n ^ " " in
      Say.make ~ko:(prefix ^ ko) ~en:(prefix ^ en)
    else Say.make ~ko ~en
  in
  if Model.is_too_small_viewport m.Model.viewport then
    Say.make ~ko:"화면 너무 작음" ~en:"VIEWPORT TOO SMALL"
  else
  match m.Model.nav.Model.overlay with
  | Some Nav.Help -> Say.make ~ko:"오버레이 · 도움말" ~en:"OVERLAY · Help"
  | Some Nav.Palette -> Say.make ~ko:"오버레이 · 팔레트" ~en:"OVERLAY · Palette"
  | Some Nav.Account ->
      if m.Model.account.token_editor.active then
        Say.make ~ko:"계정 · 토큰 입력" ~en:"ACCOUNT · Token Entry"
      else Say.make ~ko:"오버레이 · 계정/세션" ~en:"OVERLAY · Account/Session"
  | Some (Nav.Settings _) ->
      if Config_store.is_two_pane_width ~cols:m.Model.viewport.Model.cols then
        if
          Config_store.equal_settings_pane m.Model.config.settings_pane
            Config_store.Pane_tree
        then Say.make ~ko:"설정 · 트리" ~en:"SETTINGS · Tree"
        else Say.make ~ko:"설정 · 인스펙터" ~en:"SETTINGS · Inspector"
      else Say.make ~ko:"오버레이 · 설정" ~en:"OVERLAY · Settings"
  | Some Nav.Incidents ->
      Say.make ~ko:"오버레이 · 이력" ~en:"OVERLAY · Incidents"
  | Some (Nav.Queue_context _) ->
      Say.make ~ko:"오버레이 · 대기열/컨텍스트" ~en:"OVERLAY · Queue/Ctx"
  | Some (Nav.Inline_action _) ->
      Say.make ~ko:"입력 모달" ~en:"MODAL"
  | Some Nav.Ask_answer -> (
      match m.Model.ask_modal with
      | Some modal when modal.Model.editing_free_text ->
          Say.make ~ko:"질문 답변 · 직접 입력" ~en:"ASK · Free-text"
      | Some _ -> Say.make ~ko:"질문 답변" ~en:"ASK ANSWER"
      | None -> Say.make ~ko:"풀이와 복습" ~en:"STUDY")
  | Some (Nav.System_gate _) ->
      Say.make ~ko:"시스템 게이트" ~en:"SYSTEM GATE"
  | None -> (
      if Model.equal_breakpoint m.Model.breakpoint Model.Micro then
        Say.make ~ko:"마이크로 (입력 잠금)" ~en:"MICRO (LOCKED)"
      else if m.Model.nav.Model.filter_focused then Say.make ~ko:"필터 입력" ~en:"FILTER"
      else if Drafts.is_focused m.Model.drafts then
        let k =
          match m.Model.drafts.active_keeper with
          | Some name when not (String.equal (String.trim name) "") ->
              " @" ^ name
          | Some _ | None -> ""
        in
        Say.make ~ko:("입력창" ^ k) ~en:("COMPOSER" ^ k)
      else if Sidebar_layout.sidebar_has_focus m then
        Say.make ~ko:"메뉴" ~en:"MENU"
      else
        match Model.active_inspector m with
        | Some (Nav.Verification_inspector _) ->
            dive_label m ~pane_prefix
              ~alone:(Say.make ~ko:"검증 상세" ~en:"VERIF DIVE")
        | Some (Nav.Tool_inspector name) ->
            if m.Model.nav.Model.pane_index = 1 then
              pane_prefix ~ko:(name ^ " · 시계열") ~en:(name ^ " · Series")
            else pane_prefix ~ko:("도구 · " ^ name) ~en:("Tool · " ^ name)
        | Some (Nav.Skill_inspector ref_s) ->
            Say.make ~ko:("스킬 · " ^ ref_s) ~en:("SKILL · " ^ ref_s)
        | Some (Nav.Exact_run_inspector run_id) ->
            Say.make ~ko:("실행 · " ^ run_id) ~en:("RUN · " ^ run_id)
        | Some (Nav.File_inspector peek) ->
            Say.make ~ko:("파일 · " ^ peek.path) ~en:("FILE · " ^ peek.path)
        | None -> (
            match m.Model.nav.Model.workspace with
            | Nav.Pulse -> (
                match Model.active_pulse_pane m with
                | Model.Pulse_attention -> pane_prefix ~ko:"확인 대기" ~en:"Attention"
                | Model.Pulse_companies -> pane_prefix ~ko:"조직" ~en:"Companies"
                | Model.Pulse_goals -> pane_prefix ~ko:"목표" ~en:"Goals"
                | Model.Pulse_world -> pane_prefix ~ko:"월드 Pulse" ~en:"World")
            | Nav.Work -> (
                let zoomed = Model.is_zoomed_active m in
                match m.Model.work.active_tab with
                | Nav.Work_pipeline -> (
                    if zoomed then
                      dive_label m ~pane_prefix
                        ~alone:(Say.make ~ko:"확대 · 목표 상세" ~en:"ZOOM · Goal Detail")
                    else
                      match m.Model.nav.Model.pane_index with
                      | 0 -> pane_prefix ~ko:"목표" ~en:"Goals"
                      | 1 when Pane_layout.work_pipeline_has_linked_card m ->
                          pane_prefix ~ko:"검증" ~en:"Verifs"
                      | _ -> pane_prefix ~ko:"목표 상세" ~en:"Detail")
                | Nav.Work_tasks ->
                    if zoomed then
                      dive_label m ~pane_prefix
                        ~alone:(Say.make ~ko:"확대 · 작업 상세" ~en:"ZOOM · Task Detail")
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"작업 상세" ~en:"Task Detail"
                    else pane_prefix ~ko:"작업 목록" ~en:"Tasks"
                | Nav.Work_schedules ->
                    if zoomed then Say.make ~ko:"확대 · 예약 상세" ~en:"ZOOM · Schedule"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"예약 상세" ~en:"Schedule Detail"
                    else pane_prefix ~ko:"예약" ~en:"Schedules"
                | Nav.Work_inbox ->
                    if zoomed then Say.make ~ko:"확대 · 인스펙터" ~en:"ZOOM · Inspector"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"인스펙터" ~en:"Inspector"
                    else pane_prefix ~ko:"수신함" ~en:"Inbox"
                | Nav.Work_candle_scorecard ->
                    if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"원장 이벤트" ~en:"Ledger Events"
                    else pane_prefix ~ko:"Keeper 잔액" ~en:"Balances"
                | Nav.Work_harness ->
                    if zoomed then Say.make ~ko:"확대 · 하네스 상세" ~en:"ZOOM · Run Detail"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"하네스 상세" ~en:"Run Detail"
                    else pane_prefix ~ko:"하네스 실행" ~en:"Harness")
            | Nav.Knowledge -> (
                let zoomed = Model.is_zoomed_active m in
                match m.Model.knowledge.active_tab with
                | Nav.Knowledge_board ->
                    if zoomed then Say.make ~ko:"확대 · 타래 보기" ~en:"ZOOM · Thread"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"타래 보기" ~en:"Thread"
                    else pane_prefix ~ko:"Board" ~en:"Board"
                | Nav.Knowledge_wiki ->
                    if zoomed then Say.make ~ko:"확대 · Wiki 보기" ~en:"ZOOM · Wiki View"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"Wiki 보기" ~en:"Wiki View"
                    else pane_prefix ~ko:"Wiki 트리" ~en:"Wiki Tree"
                | Nav.Knowledge_artifacts ->
                    if zoomed then Say.make ~ko:"확대 · 산출물 상세" ~en:"ZOOM · Artifact"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"산출물 상세" ~en:"Artifact"
                    else pane_prefix ~ko:"산출물 목록" ~en:"Artifacts"
                | Nav.Knowledge_memory ->
                    if zoomed then Say.make ~ko:"확대 · 기억 탐색" ~en:"ZOOM · Explorer"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"기억 탐색" ~en:"Explorer"
                    else pane_prefix ~ko:"기억 범위" ~en:"Memory Scope")
            | Nav.Keepers ->
                if Model.is_personal_keepers_mode m then
                  if m.Model.nav.Model.pane_index = 1 then
                    pane_prefix ~ko:"개인 대화" ~en:"Conversation"
                  else pane_prefix ~ko:"개인 Keeper" ~en:"Personal Keepers"
                else
                let active_trace_section =
                  match Model.selected_keeper_name m with
                  | Some name ->
                      Some
                        (Keeper_context_store.get_keeper ~keeper:name
                           m.Model.keeper_context)
                          .trace_section
                  | None -> None
                in
                let prompt_blocks_shown =
                  match Model.selected_keeper_name m with
                  | Some name -> (
                      match
                        (Keeper_context_store.get_keeper ~keeper:name
                           m.Model.keeper_context)
                          .subtab
                      with
                      | Keeper_context_store.Ctx_prompt_blocks -> true
                      | Keeper_context_store.Ctx_composition
                      | Keeper_context_store.Ctx_flow
                      | Keeper_context_store.Ctx_exact_input
                      | Keeper_context_store.Ctx_input_map
                      | Keeper_context_store.Ctx_response ->
                          false)
                  | None -> false
                in
                if Model.is_zoomed_active m then
                  if Pane_layout.keeper_preview_has_inner_split m then
                    match (m.Model.fleet.keeper_dive_tab, active_trace_section) with
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_tool_calls ->
                        if m.Model.nav.Model.pane_index = 1 then
                          pane_prefix ~ko:"확대 · 상세" ~en:"ZOOM · Detail"
                        else pane_prefix ~ko:"확대 · 호출" ~en:"ZOOM · Calls"
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_context ->
                        if prompt_blocks_shown then
                          if m.Model.nav.Model.pane_index = 1 then
                            pane_prefix ~ko:"확대 · 블록 본문" ~en:"ZOOM · Block Text"
                          else pane_prefix ~ko:"확대 · 블록" ~en:"ZOOM · Blocks"
                        else if m.Model.nav.Model.pane_index = 1 then
                          pane_prefix ~ko:"확대 · 원문" ~en:"ZOOM · Prompt"
                        else pane_prefix ~ko:"확대 · 섹션" ~en:"ZOOM · Sections"
                    | ( Nav.Keeper_trace
                      , ( Some
                            ( Keeper_context_store.Trace_metrics_logs
                            | Keeper_context_store.Trace_runtime
                            | Keeper_context_store.Trace_causal )
                        | None ) )
                    | ( ( Nav.Keeper_chat
                        | Nav.Keeper_memory
                        | Nav.Keeper_work_sandbox
                        | Nav.Keeper_files
                        | Nav.Keeper_config
                        | Nav.Keeper_identity )
                      , (Some _ | None) ) ->
                        let tab_lbl = Nav.keeper_tab_label m.Model.fleet.keeper_dive_tab in
                        Say.make
                          ~ko:("확대 · " ^ Say.resolve Say.Lang_ko tab_lbl)
                          ~en:("ZOOM · " ^ Say.resolve Say.Lang_en tab_lbl)
                  else
                    let tab_lbl = Nav.keeper_tab_label m.Model.fleet.keeper_dive_tab in
                    Say.make
                      ~ko:("확대 · " ^ Say.resolve Say.Lang_ko tab_lbl)
                      ~en:("ZOOM · " ^ Say.resolve Say.Lang_en tab_lbl)
                else if m.Model.nav.Model.pane_index = 2 && Pane_layout.keeper_preview_has_inner_split m
                then
                  match (m.Model.fleet.keeper_dive_tab, active_trace_section) with
                  | Nav.Keeper_trace, Some Keeper_context_store.Trace_tool_calls ->
                      pane_prefix ~ko:"도구 상세" ~en:"Call Detail"
                  | Nav.Keeper_trace, Some Keeper_context_store.Trace_context ->
                      if prompt_blocks_shown then
                        pane_prefix ~ko:"블록 본문" ~en:"Block Text"
                      else pane_prefix ~ko:"원문 상세" ~en:"Prompt Detail"
                  | ( Nav.Keeper_trace
                    , ( Some
                          ( Keeper_context_store.Trace_metrics_logs
                          | Keeper_context_store.Trace_runtime
                          | Keeper_context_store.Trace_causal )
                      | None ) )
                  | ( ( Nav.Keeper_chat
                      | Nav.Keeper_memory
                      | Nav.Keeper_work_sandbox
                      | Nav.Keeper_files
                      | Nav.Keeper_config
                      | Nav.Keeper_identity )
                    , (Some _ | None) ) ->
                      pane_prefix ~ko:"Keeper 프리뷰" ~en:"Preview"
                else if m.Model.nav.Model.pane_index = 1 then
                  if Pane_layout.keeper_preview_has_inner_split m then
                    match (m.Model.fleet.keeper_dive_tab, active_trace_section) with
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_tool_calls ->
                        pane_prefix ~ko:"도구 호출" ~en:"Tool Calls"
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_context ->
                        if prompt_blocks_shown then
                          pane_prefix ~ko:"프롬프트 블록" ~en:"Prompt Blocks"
                        else pane_prefix ~ko:"컨텍스트 파트" ~en:"Prompt Parts"
                    | ( Nav.Keeper_trace
                      , ( Some
                            ( Keeper_context_store.Trace_metrics_logs
                            | Keeper_context_store.Trace_runtime
                            | Keeper_context_store.Trace_causal )
                        | None ) )
                    | ( ( Nav.Keeper_chat
                        | Nav.Keeper_memory
                        | Nav.Keeper_work_sandbox
                        | Nav.Keeper_files
                        | Nav.Keeper_config
                        | Nav.Keeper_identity )
                      , (Some _ | None) ) ->
                        pane_prefix ~ko:"Keeper 프리뷰" ~en:"Preview"
                  else pane_prefix ~ko:"Keeper 프리뷰" ~en:"Preview"
                else pane_prefix ~ko:"Keeper 목록" ~en:"Fleet"
            | Nav.Runtime -> (
                let zoomed = Model.is_zoomed_active m in
                match m.Model.runtime.active_tab with
                | Nav.Runtime_models -> Nav.runtime_tab_label Nav.Runtime_models
                | Nav.Runtime_efficiency_spend ->
                    Say.make ~ko:"효율 · 지출" ~en:"Efficiency"
                | Nav.Runtime_job_runs -> Nav.runtime_tab_label Nav.Runtime_job_runs
                | Nav.Runtime_tools_usage ->
                    if zoomed then Say.make ~ko:"확대 · 도구 상세" ~en:"ZOOM · Tool Detail"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"도구 상세" ~en:"Tool Detail"
                    else pane_prefix ~ko:"도구·사용량" ~en:"Tools"
                | Nav.Runtime_connectors ->
                    if m.Model.nav.Model.pane_index = 2 then
                      pane_prefix ~ko:"MCP·브라우저" ~en:"MCP & Browser"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"바인딩" ~en:"Bindings"
                    else pane_prefix ~ko:"커넥터" ~en:"Connectors"
                | Nav.Runtime_addons_browser ->
                    let detail = zoomed || m.Model.nav.Model.pane_index = 1 in
                    match m.Model.runtime.addon_view, detail with
                    | Catalog, true -> pane_prefix ~ko:"패키지 미리보기" ~en:"Preview"
                    | Catalog, false -> pane_prefix ~ko:"패키지" ~en:"Packages"
                    | History, true -> pane_prefix ~ko:"실행 기록" ~en:"Run"
                    | History, false -> pane_prefix ~ko:"지난 실행" ~en:"History"
                    | Browser, true -> pane_prefix ~ko:"브라우저" ~en:"Browser"
                    | Logs _, true -> pane_prefix ~ko:"로그" ~en:"Logs"
                    | Installations, true -> pane_prefix ~ko:"등록과 해제" ~en:"Impact"
                    | Logs `History, false -> pane_prefix ~ko:"지난 실행" ~en:"History"
                    | (Installations | Browser | Logs `Current), false ->
                        pane_prefix ~ko:"Add-on" ~en:"Add-ons")
            | Nav.Infra -> (
                let zoomed = Model.is_zoomed_active m in
                match m.Model.infra.active_tab with
                | Nav.Infra_sandboxes ->
                    if zoomed then Say.make ~ko:"확대 · 샌드박스 상세" ~en:"ZOOM · Inspector"
                    else if m.Model.nav.Model.pane_index = 1 then
                      pane_prefix ~ko:"샌드박스 상세" ~en:"Inspector"
                    else pane_prefix ~ko:"샌드박스" ~en:"Sandboxes"
                | Nav.Infra_repos_changes -> (
                    if zoomed then Say.make ~ko:"확대 · 변경 미리보기" ~en:"ZOOM · Diff"
                    else
                    match m.Model.nav.Model.pane_index with
                    | 0 -> pane_prefix ~ko:"저장소" ~en:"Repos"
                    | 1 when Infra_store.repo_changes m.Model.infra <> [] ->
                        pane_prefix ~ko:"파일 변경" ~en:"Changes"
                    | _ -> pane_prefix ~ko:"Diff" ~en:"Diff")
                | Nav.Infra_activity_logs -> (
                    if zoomed then Say.make ~ko:"확대 · 로그 상세" ~en:"ZOOM · Detail"
                    else
                    match m.Model.nav.Model.pane_index with
                    | 1 -> pane_prefix ~ko:"로그 상세" ~en:"Detail"
                    | 2 -> pane_prefix ~ko:"실행 중" ~en:"Acting"
                    | _ -> pane_prefix ~ko:"활동·로그" ~en:"Logs")
                | Nav.Infra_code ->
                    if zoomed then
                      let mode_lbl =
                        Infra_store.code_right_mode_label m.Model.infra.code.right_mode
                      in
                      Say.make
                        ~ko:("확대 · " ^ Say.resolve Say.Lang_ko mode_lbl)
                        ~en:("ZOOM · " ^ Say.resolve Say.Lang_en mode_lbl)
                    else if m.Model.nav.Model.pane_index = 1 then
                      let mode_lbl =
                        Infra_store.code_right_mode_label m.Model.infra.code.right_mode
                      in
                      pane_prefix
                        ~ko:(Say.resolve Say.Lang_ko mode_lbl)
                        ~en:(Say.resolve Say.Lang_en mode_lbl)
                    else pane_prefix ~ko:"파일 트리" ~en:"Files")))

let is_board_detail_active m =
  Option.is_none m.Model.nav.Model.overlay
  && Option.is_none (Model.active_inspector m)
  && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.Model.knowledge.active_tab Nav.Knowledge_board
  && (m.Model.nav.Model.pane_index >= 1 || (Model.is_zoomed_active m))

let is_wiki_detail_active m =
  Option.is_none m.Model.nav.Model.overlay
  && Option.is_none (Model.active_inspector m)
  && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.Model.knowledge.active_tab Nav.Knowledge_wiki
  && (m.Model.nav.Model.pane_index >= 1 || Model.is_zoomed_active m)

let is_artifact_doc_search_active m =
  Option.is_none m.Model.nav.Model.overlay
  && Option.is_none (Model.active_inspector m)
  && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.Model.knowledge.active_tab Nav.Knowledge_artifacts
  && (m.Model.nav.Model.pane_index >= 1 || (Model.is_zoomed_active m))

let is_keeper_config_active m =
  (not (Model.is_personal_keepers_mode m))
  && Option.is_none m.Model.nav.Model.overlay
  &&
  match Model.active_inspector m with
  | Some _ -> false
  | None ->
      Nav.equal_workspace m.Model.nav.Model.workspace Nav.Keepers
      && Nav.equal_keeper_tab m.Model.fleet.keeper_dive_tab Nav.Keeper_config
      && (m.Model.nav.Model.pane_index = 1 || (Model.is_zoomed_active m))

let is_text_capture_active m =
  if m.Model.nav.Model.filter_focused || Drafts.is_focused m.Model.drafts then true
  else
    match m.Model.nav.Model.overlay with
    | Some Nav.Palette | Some (Nav.Inline_action _) -> true
    | Some Nav.Ask_answer -> (
        match m.Model.ask_modal with
        | Some modal -> modal.Model.editing_free_text
        | None -> false)
    | Some (Nav.Settings _) -> Config_store.is_editing_field m.Model.config
    | Some Nav.Account -> m.Model.account.token_editor.active
    | Some (Nav.System_gate Nav.Auth_gate) -> m.Model.account.token_editor.active
    | Some
        ( Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate
            (Nav.Server_offline | Nav.Micro_viewport | Nav.Media_viewer) ) ->
        false
    | None ->
        (is_keeper_config_active m && Config_store.is_editing_field m.Model.config)
        || personal_memory_confirming m
        || models_types_text m

(* A text field takes typed keys now. A form that was submitted and waits for
   its reply is open and takes none, and neither does a dialog without a field
   or an [Inline_action] overlay whose modal is gone. Closing those loses no
   text. The field of a login on the Models screen is open for what its client
   may ask: while nothing is written there, its end is what the person waits
   for. *)
let is_typing_text m =
  is_text_capture_active m
  &&
  match m.Model.nav.Model.overlay with
  | Some (Nav.Inline_action _) -> (
      match m.Model.inline_modal with
      | Some (modal : Model.inline_modal_state) ->
          (not modal.Model.submitting) && modal.Model.fields <> []
      | None -> false)
  | Some Nav.Ask_answer -> (
      match m.Model.ask_modal with
      | Some (modal : Model.ask_modal) -> not modal.Model.submitting
      | None -> false)
  | Some
      ( Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Help
      | Nav.System_gate _ ) ->
      true
  | None -> not (models_takes_keys m && Models_store.awaits_login m.Model.runtime.models)

let on_goal_card (m : Model.t) =
  if Model.is_zoomed_active m then
    match Pane_layout.focused_dive_pane m with
    | Some (Work_dive_panes.Goal_tasks _) -> true
    | Some (Goal_verifications _ | Raw_json _ | Task_description _
           | Task_verification _ | Verification_card _)
    | None -> false
  else not (m.nav.pane_index = 1 && Pane_layout.work_pipeline_has_linked_card m)

let goal_action_focused (m : Model.t) =
  Nav.equal_workspace m.nav.workspace Nav.Work
  && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
  && Option.is_none m.nav.overlay
  && Option.is_none (Model.active_inspector m)
  && not (is_text_capture_active m || Sidebar_layout.sidebar_has_focus m)
  && on_goal_card m

let can_block_goal (m : Model.t) (phase : Wire_goals.goal_phase) =
  goal_action_focused m
  && Rbac.is_allowed m.auth_session Rbac.Workspace_write
  && not (Observed.is_stale (Work_store.goals_read m.work))
  &&
  match phase with
  | Executing | Verifying | Awaiting_confirmation | Paused _ -> true
  | Blocked _ | Completed | Dropped -> false

let is_keeper_lifecycle_surface m =
  (not (Model.is_personal_keepers_mode m))
  && Option.is_none m.Model.nav.Model.overlay
  && (not (Model.is_too_small_viewport m.Model.viewport))
  && (not (Model.equal_breakpoint m.Model.breakpoint Model.Micro))
  && (not (is_text_capture_active m))
  && (not (Sidebar_layout.sidebar_has_focus m))
  &&
  match Model.active_inspector m with
  | Some _ -> false
  | None -> Nav.equal_workspace m.Model.nav.Model.workspace Nav.Keepers

let memory_prompt_captures ~keeper m =
  (Keeper_context_store.get_keeper ~keeper m.Model.keeper_context).prompt_captures

let is_memory_explorer_surface m =
  Option.is_none m.Model.nav.Model.overlay
  &&
  match Model.active_inspector m with
  | Some _ -> false
  | None ->
      (Nav.equal_workspace m.Model.nav.Model.workspace Nav.Knowledge
      && Nav.equal_knowledge_tab m.Model.knowledge.active_tab Nav.Knowledge_memory)
      || ((not (Model.is_personal_keepers_mode m))
         && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Keepers
         && (m.Model.nav.Model.pane_index >= 1 || Model.is_zoomed_active m)
         && Nav.equal_keeper_tab m.Model.fleet.keeper_dive_tab Nav.Keeper_memory)

let is_memory_diff_pin_surface m =
  is_memory_explorer_surface m
  &&
  match Model.active_inspector m with
  | Some _ -> false
  | None ->
      if Nav.equal_workspace m.Model.nav.Model.workspace Nav.Knowledge then
        Knowledge_state.equal_memory_subview m.Model.knowledge.memory_subview
          Knowledge_state.Mem_diff_flow
      else
        Knowledge_state.equal_keeper_memory_subview
          m.Model.knowledge.keeper_memory_subview Knowledge_state.Kmem_diff_flow

let is_artifact_dive_search_active m =
  is_artifact_doc_search_active m
  && (not (Drafts.is_focused m.Model.drafts))
  && (not m.Model.nav.Model.filter_focused)
  && (not (Sidebar_layout.sidebar_has_focus m))
  && not (String.equal (String.trim m.Model.knowledge.artifact_search_query) "")

let focused_artifact m = Knowledge_documents_store.shown_artifact m.Model.knowledge
