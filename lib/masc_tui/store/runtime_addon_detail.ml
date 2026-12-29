open Masc_tui_core
open Masc_tui_protocol
open Detail_text

let word lang ko en = Say.resolve lang (Say.make ~ko ~en)

let kind_label lang = function
  | Wire_addon_impact.Input -> word lang "입력" "Input"
  | Output -> word lang "출력" "Output"
  | Action -> word lang "실행" "Action"
  | Tool -> word lang "도구" "Tool"
  | Screen -> word lang "화면" "View"
  | Page -> word lang "웹 페이지" "Web page"
  | Endpoint -> word lang "서버 주소" "Endpoint"
  | External -> word lang "외부 주소" "External URL"
  | Patch_in -> word lang "입력 잭" "Input jack"
  | Patch_out -> word lang "출력 잭" "Output jack"
  | Patch -> word lang "패치" "Patch"
  | Consumer -> word lang "사용처" "Consumer"
  | Storage -> word lang "저장소" "Storage"
  | Capability -> word lang "기능" "Capability"

let line ~width ?(tone = Line_plain) text =
  let text = Text_util.sanitize_single_line (Chat_secrets.scrub_secrets_in_text text) in
  Detail_text.wrap_lines ~width text |> List.map (styled_line ~tone)

let impact_lines ~width ~lang (impact : Wire_addon_impact.t) =
  let describe (item : Wire_addon_impact.item) =
    let info = match item.detail with
      | None -> item.name
      | Some detail -> item.name ^ " · " ^ detail
    in
    line ~width (kind_label lang item.kind ^ "  " ^ info)
  in
  let section change title tone =
    match List.filter (fun (item : Wire_addon_impact.item) -> item.change = change) impact.items with
    | [] -> []
    | rows -> line ~width ~tone title @ List.concat_map describe rows
  in
  (if not impact.complete then
     line ~width ~tone:Line_warn (word lang "일부 연결은 확인하지 못했습니다" "Some links could not be checked")
   else if impact.items = [] then
     line ~width (word lang "등록된 기능이 없습니다" "No contributions declared")
   else [])
  @ section Wire_addon_impact.Provided
      (word lang "제공 기능 · 등록 해제 시 사라짐" "Provided · removed on uninstall") Line_ok
  @ section Wire_addon_impact.Dependent
      (word lang "등록 해제 시 연결이 끊김" "Disconnected on uninstall") Line_warn
  @ section Wire_addon_impact.Retained
      (word lang "등록 해제 후에도 남음" "Kept after uninstall") Line_accent

type log_group = Selected_run of string | Run of string | No_run_id

let log_groups rt (logs : Wire_addon_impact.logs) =
  let selected =
    Runtime_addons_store.inspected_instance rt
    |> Option.map (fun (worker : Wire_lane_addons.addon_instance) -> worker.instance_id)
  in
  (* Reserve the selection first. Installation-wide rows and the other runs
     then follow in order of their newest record, even after a worker restart. *)
  let buckets = Hashtbl.create (List.length logs.entries) and order = ref [] in
  let bucket group =
    match Hashtbl.find_opt buckets group with
    | Some rows -> rows
    | None ->
        let rows = ref [] in
        Hashtbl.add buckets group rows;
        order := (group, rows) :: !order;
        rows
  in
  Option.iter (fun id -> ignore (bucket (Selected_run id))) selected;
  List.iter (fun entry ->
    let group = match Wire_addon_impact.log_instance_id entry with
      | Some id when selected = Some id -> Selected_run id
      | Some id -> Run id
      | None -> No_run_id
    in
    let rows = bucket group in
    rows := entry :: !rows) logs.entries;
  List.rev_map (fun (group, rows) -> group, List.rev !rows) !order

let log_lines ~width ~lang rt (logs : Wire_addon_impact.logs) =
  let entry (row : Wire_infra.system_log_entry) =
    let tone = match row.level with
      | Log_debug | Log_info -> Line_plain
      | Log_warn -> Line_warn
      | Log_error -> Line_error
    in
    let origin = match Wire_addon_impact.log_origin row with
      | Action_receipt -> word lang "명령 결과" "Action result"
      | Other -> row.module_name
      | Worker_stderr dropped ->
          word lang "워커 출력" "Worker stderr" ^
          (match dropped with
           | Some 0 | None -> ""
           | Some n -> word lang (Printf.sprintf " · 끝 %d바이트 생략" n)
                                 (Printf.sprintf " · last %d bytes omitted" n))
    in
    line ~width ~tone
      (String.concat " · " [ row.ts; Wire_infra.log_level_to_string row.level; origin ])
    @ line ~width ~tone row.message
  in
  let section (group, rows) =
    let title, tone = match group with
      | Selected_run id -> word lang "선택한 실행" "Selected run" ^ " · " ^ id, Line_ok
      | Run id -> word lang "실행" "Run" ^ " · " ^ id, Line_accent
      | No_run_id -> word lang "실행 ID 없음" "No run ID", Line_accent
    in
    line ~width ~tone (Printf.sprintf "%s  (%d)" title (List.length rows))
    @ (match rows with
       | [] -> line ~width (word lang "불러온 기록에 이 실행은 없습니다" "No rows for this run in this window")
       | rows -> List.concat_map entry rows)
  in
  let count = List.length logs.entries in
  line ~width ~tone:Line_accent
    (word lang (Printf.sprintf "오늘과 어제 · 최근 %d건 · 실행별 최신순" count)
       (Printf.sprintf "Today and yesterday · latest %d · newest first per run" count))
  @ (if logs.unreadable_rows = 0 then [] else
       line ~width ~tone:Line_warn
         (word lang "읽지 못한 기록 " "Unreadable rows " ^ string_of_int logs.unreadable_rows))
  @ (match logs.entries with
     | [] -> line ~width (word lang "이 기간에 읽을 수 있는 로그가 없습니다" "No readable logs in this period")
     | _ :: _ -> List.concat_map section (log_groups rt logs))

type 'a display = Current of 'a | Checking | Outdated | Unavailable of string | Not_read

let display = function
  | Observed.Value { data; freshness; reading; _ } ->
      (match reading with
       | Observed.Idle -> (match freshness with Fresh -> Current data | Stale -> Outdated)
       | Reading _ -> Checking
       | Read_failed failure -> Unavailable failure.reason)
  | Observed.Failed failure -> Unavailable failure.reason
  | Observed.Loading _ -> Checking
  | Observed.Absent | Observed.Unreported -> Not_read

let observed ~width ~lang render slot =
  match display slot with
  | Current data -> render data
  | Unavailable reason ->
      line ~width ~tone:Line_error (reason ^ " · [r] " ^ word lang "다시 읽기" "Reload")
  | Outdated ->
      line ~width ~tone:Line_warn (word lang "정보가 바뀌었습니다 · [r] 다시 읽기" "Out of date · [r] Reload")
  | Checking -> line ~width (word lang "읽는 중" "Loading")
  | Not_read -> line ~width (word lang "[r] 다시 읽기" "[r] Reload")

let request_lines ~width ~lang (item : Runtime_state.pending_action) =
  let say = word lang in
  let row label value = line ~width (label ^ "  " ^ value) in
  row (say "결과 조회" "Check result") (Printf.sprintf "/addon status %s %s" item.worker item.request)
  @ row (say "추적 종료 · 재실행 시 중복 위험" "Stop tracking · risk of duplicate execution")
      (Printf.sprintf "/addon forget %s %s --allow-duplicate" item.worker item.request)

let unlisted_lines ~width (m : Model.t) =
  match Runtime_addons_store.unlisted_actions ~session:m.auth_session m.runtime with
  | [] -> []
  | items ->
      line ~width ~tone:Line_warn (word m.lang "현재 목록에 없는 워커의 요청 · 수동 조회"
        "Requests for workers outside the live list · check manually")
      @ List.concat_map (request_lines ~width ~lang:m.lang) items

let worker_lines ~width (m : Model.t) (inst : Wire_lane_addons.addon_instance) =
  let say = word m.lang in
  let row label value = line ~width (label ^ "  " ^ value) in
  line ~width ~tone:Line_accent (say "실행 정보" "Run")
  @ row (say "패키지" "Package") (inst.addon_id ^ " @ " ^ inst.revision)
  @ row "ID" inst.instance_id
  @ (match inst.config_declaration_id with
     | Some id -> row (say "등록 이름" "Installation") id
     | None -> [])
  @ (match inst.execution_kind with Some kind -> row (say "실행 방식" "Runtime") kind | None -> [])
  @ (match inst.visibility_kind, inst.visibility_keeper with
     | Some kind, Some keeper -> row (say "공개 범위" "Visibility") (kind ^ " · " ^ keeper)
     | Some kind, None -> row (say "공개 범위" "Visibility") kind
     | None, _ -> [])
  @ row (say "관측 순번" "Observation") (string_of_int inst.observation_seq)
  @ row (say "출력 행" "Rows") (string_of_int inst.rows_count)
  @ (if inst.observation_pending then line ~width ~tone:Line_warn
       (say "다음 관측 대기 중" "Observation pending") else [])
  @ (match inst.host_issue_kind with Some issue -> line ~width ~tone:Line_error issue | None -> [])
  @ (match inst.action_selector with
     | Nav.No_action_schema -> []
     | Unrecognized_action_schema ->
         line ~width ~tone:Line_warn (say "실행 명령 형식을 읽지 못했습니다." "Cannot read the action schema.")
     | Json_action -> row (say "실행 명령" "Actions") (say "JSON 직접 입력" "Enter JSON")
     | Action_choices _ ->
         row (say "실행 명령" "Actions")
           (String.concat ", " (List.map fst (Nav.addon_action_options inst.action_selector))))
  @ (match m.runtime.addon_operator_preview with
     | Some (worker, mode, preview) when String.equal worker inst.instance_id ->
         row (say "운영자 요청" "Operator request") (mode ^ " · " ^ preview)
     | Some _ | None -> [])
  @ (match Observed.to_option m.runtime.addon_last_action_receipt with
     | Some receipt when String.equal receipt.instance_id inst.instance_id ->
         row (say "최근 요청" "Last request")
           (String.concat " · " ([receipt.request_id; Wire_lane_addons.action_state_name receipt.state]
             @ List.map Chat_secrets.scrub_secrets_in_text (Option.to_list receipt.detail)))
     | Some _ | None -> [])
  @ (if not (Rbac.is_allowed m.auth_session Rbac.Workspace_write) then [] else
       List.concat_map (fun (item : Runtime_state.pending_action) ->
         if String.equal item.worker inst.instance_id then request_lines ~width ~lang:m.lang item else [])
         m.runtime.addon_pending_actions)

let installation_lines ~width (m : Model.t) (d : Wire_lane_addons.addon_declaration) instance =
  let lang = m.lang in
  let header = line ~width ~tone:Line_accent (d.title ^ " · " ^ d.id) in
  let same = Wire_addon_impact.equal_target (Wire_addon_impact.target d) in
  let read = match m.runtime.addon_view, m.runtime.addon_detail with
    | Installations, Some (Impact (target, items)) when same target ->
        observed ~width ~lang (impact_lines ~width ~lang) items
    | (Installations | Logs _ | History | Browser | Catalog), (Some (Impact _ | Journal _) | None) ->
        line ~width (word lang "선택한 설치를 읽는 중" "Reading this installation")
  in
  let asks = Runtime_addons_store.selected_open_asks m.runtime in
  let next = Runtime_addons_store.selected_question_to_answer ~session:m.auth_session m.runtime in
  let question_lines (ask : Wire_lane_addons.lane_addon_ask_row) =
    let label =
      match next with
      | Some row when String.equal row.ask_id ask.ask_id -> "[c] " ^ ask.title
      | Some _ | None -> word lang "질문" "Question" ^ " · " ^ ask.title
    in
    line ~width ~tone:Line_warn label
    @ (if Rbac.can_admin m.auth_session then [] else
         List.concat_map (fun (question : Wire_approvals.ask_question) ->
           line ~width question.prompt) ask.questions)
  in
  header
    @ (if d.enabled then [] else line ~width ~tone:Line_warn
         (word lang "꺼짐 · 켜면 제공하는 기능입니다" "Disabled · these contributions require activation"))
    @ List.concat_map (line ~width ~tone:Line_error) d.application_messages
    @ List.concat_map question_lines asks
    @ read
    @ Option.fold ~none:[] ~some:(worker_lines ~width m) instance
    @ line ~width d.source_path

let journal_lines ~width (m : Model.t) =
  let lang = m.lang in
  match m.runtime.addon_detail, Runtime_addon_rows.log_target m.runtime with
  | Some (Journal (target, logs)), Some selected
    when target = selected && Rbac.is_allowed m.auth_session Rbac.Admin_only ->
      let scope = match target with
        | Registered _ -> word lang "설치" "Installation"
        | Owned _ -> word lang "해당 설치의 모든 실행" "All runs of this installation"
        | Manual _ -> word lang "수동 실행" "Manual run"
      in
      line ~width ~tone:Line_accent (scope ^ " · " ^ Wire_addon_impact.log_id target)
      @ observed ~width ~lang (log_lines ~width ~lang m.runtime) logs
  | (Some (Impact _ | Journal _) | None), Some _ ->
      line ~width (word lang "로그 읽는 중" "Reading logs")
  | (Some (Impact _ | Journal _) | None), None -> []

let preview_lines ~width ~lang (p : Wire_lane_addon_packages.addon_package_preview)
    (carried : Wire_lane_addon_packages.carried_package option) =
  line ~width ~tone:Line_accent (p.title ^ " · " ^ p.id ^ " @ " ^ p.revision)
  @ (match carried with
     | Some { name; registration = Some { run_id; _ } } ->
         line ~width (word lang "기본 연결" "Default connection" ^ " · id=" ^ name ^ " · run_id=" ^ run_id)
     | None | Some { registration = None; _ } -> [])
  @ (match p.execution with
     | Host_process -> line ~width ~tone:Line_warn
         (word lang "서버 운영자 권한으로 실행 · 등록 전 TOML 확인" "Runs as the server operator · review the TOML before registering")
     | Container { image; state = Available } ->
         line ~width (image ^ " · " ^ word lang "이미지 확인됨" "Image available")
     | Container { image; state = Unverified detail } ->
         line ~width ~tone:Line_error (image ^ " · " ^ word lang "이미지 확인 실패" "Image unverified")
         @ line ~width detail)
  @ impact_lines ~width ~lang p.impact
  @ line ~width ~tone:Line_accent (word lang "실행 정보" "Runtime")
  @ line ~width p.manifest_path
  @ List.concat_map (line ~width ~tone:Line_plain) (Option.to_list p.directory)
  @ (if p.command = [] then [] else line ~width (String.concat " " p.command))

let lines ~width (m : Model.t) =
  let rt = m.runtime and lang = m.lang in
  match rt.addon_view with
  | Browser -> []
  | Catalog -> (
      match Runtime_addons_store.selected_addon_catalog_entry rt with
      | None -> []
      | Some (Catalog_issue { path; message }) ->
          line ~width ~tone:Line_error path @ line ~width message
      | Some (Catalog_package { manifest_path; _ }) ->
          match Runtime_addons_store.selected_catalog_preview rt with
          | Some (p, carried) -> preview_lines ~width ~lang p carried
          | None ->
              match display rt.addon_package_preview with
              | Unavailable reason -> line ~width ~tone:Line_error reason
              | Checking -> line ~width (word lang "미리보기 읽는 중" "Loading preview")
              | Current (path, _) when String.equal path manifest_path ->
                  line ~width ~tone:Line_warn (word lang "패키지 변경됨 · [r] 다시 읽기" "Package changed · [r] Reload")
              | Outdated | Not_read | Current _ ->
                  line ~width (word lang "[Enter] 미리보기" "[Enter] Preview"))
  | Logs _ -> journal_lines ~width m
  | Installations | History ->
      let selected = match Runtime_addon_rows.selected rt with
        | None -> []
        | Some (Issue issue) ->
            line ~width ~tone:Line_error issue.message @ line ~width issue.source_path
        | Some (Installation (d, instance)) -> installation_lines ~width m d instance
        | Some (Worker instance | Record instance) ->
            line ~width ~tone:Line_accent instance.title @ worker_lines ~width m instance
      in
      if rt.addon_view = Installations then selected @ unlisted_lines ~width m else selected
