open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

let is_of_this_operation (buf : Fleet_state.chat_stream_buffer) operation_of row =
  let op_ids = Fleet_state.buffer_operation_ids buf in
  Option.exists (fun id -> List.exists (String.equal id) op_ids) (operation_of row)

let waiting_words_already_persisted hist_msgs (buf : Fleet_state.chat_stream_buffer) =
  Option.is_some buf.turn_ref
  && List.exists
       (fun (row : Wire_chat_history.chat_message) ->
          Option.equal String.equal row.turn_ref buf.turn_ref
          && is_of_this_operation buf Wire_chat_history.waiting_words_operation row)
       hist_msgs

let stream_reply_already_persisted (hist_msgs : Wire_chat_history.chat_message list)
    (buf : Fleet_state.chat_stream_buffer) =
  let matches_any operation_of = is_of_this_operation buf operation_of in
  List.exists (matches_any Wire_chat_history.terminal_operation) hist_msgs
  || waiting_words_already_persisted hist_msgs buf
  || (buf.terminal_seen && Option.is_none buf.last_error
      && (buf.tool_only_settled || String.equal (String.trim buf.text) "")
      && (List.exists (matches_any Wire_chat_history.tool_operation) hist_msgs
          || (buf.tool_only_settled && buf.tools = []
              && String.equal (String.trim buf.text) "")))

type live_chat_phase =
  | Phase_idle
  | Phase_sending
  | Phase_queued of int
  | Phase_awaiting_turn
  | Phase_thinking
  | Phase_tool_running of string
  | Phase_tool_waiting of string
  | Phase_streaming
  | Phase_turn_running of {
      turn : Wire_keeper_turns.active_turn;
      queued_count : int;
    }
  | Phase_confirming
  | Phase_interrupting
  | Phase_failed of string

let equal_live_chat_phase a b =
  match a, b with
  | Phase_idle, Phase_idle
  | Phase_sending, Phase_sending
  | Phase_awaiting_turn, Phase_awaiting_turn
  | Phase_thinking, Phase_thinking
  | Phase_streaming, Phase_streaming
  | Phase_confirming, Phase_confirming
  | Phase_interrupting, Phase_interrupting ->
      true
  | Phase_queued x, Phase_queued y -> Int.equal x y
  | Phase_tool_waiting x, Phase_tool_waiting y
  | Phase_tool_running x, Phase_tool_running y
  | Phase_failed x, Phase_failed y ->
      String.equal x y
  | Phase_turn_running x, Phase_turn_running y ->
      Wire_keeper_turns.equal_active_turn x.turn y.turn
      && Int.equal x.queued_count y.queued_count
  | ( ( Phase_idle
      | Phase_sending
      | Phase_queued _
      | Phase_awaiting_turn
      | Phase_thinking
      | Phase_tool_running _
      | Phase_tool_waiting _
      | Phase_streaming
      | Phase_turn_running _
      | Phase_confirming
      | Phase_interrupting
      | Phase_failed _ )
    , ( Phase_idle
      | Phase_sending
      | Phase_queued _
      | Phase_awaiting_turn
      | Phase_thinking
      | Phase_tool_running _
      | Phase_tool_waiting _
      | Phase_streaming
      | Phase_turn_running _
      | Phase_confirming
      | Phase_interrupting
      | Phase_failed _ ) ) -> false

let turn_lane_label = function
  | Wire_keeper_turns.Lane_chat -> Say.make ~ko:"대화" ~en:"chat"
  | Wire_keeper_turns.Lane_proactive -> Say.make ~ko:"자율" ~en:"proactive"
  | Wire_keeper_turns.Lane_schedule -> Say.make ~ko:"예약" ~en:"schedule"
  | Wire_keeper_turns.Lane_board -> Say.make ~ko:"Board" ~en:"Board"
  | Wire_keeper_turns.Lane_task -> Say.make ~ko:"Task" ~en:"Task"
  | Wire_keeper_turns.Lane_verification -> Say.make ~ko:"검증" ~en:"verify"
  | Wire_keeper_turns.Lane_maintenance -> Say.make ~ko:"점검" ~en:"maint"
  | Wire_keeper_turns.Lane_internal -> Say.make ~ko:"내부" ~en:"internal"

let preparation_phase_label = function
  | Wire_keeper_turns.Prep_task -> Say.make ~ko:"Task" ~en:"task"
  | Wire_keeper_turns.Prep_world -> Say.make ~ko:"월드" ~en:"world"
  | Wire_keeper_turns.Prep_context -> Say.make ~ko:"컨텍스트" ~en:"context"
  | Wire_keeper_turns.Prep_prompt -> Say.make ~ko:"프롬프트" ~en:"prompt"
  | Wire_keeper_turns.Prep_tools -> Say.make ~ko:"도구" ~en:"tools"
  | Wire_keeper_turns.Prep_skills -> Say.make ~ko:"스킬" ~en:"skills"
  | Wire_keeper_turns.Prep_lane_inputs -> Say.make ~ko:"Lane 입력" ~en:"lane inputs"
  | Wire_keeper_turns.Prep_workspace_memory ->
      Say.make ~ko:"공유 기억" ~en:"shared memory"
  | Wire_keeper_turns.Prep_wiki -> Say.make ~ko:"Wiki" ~en:"Wiki"

let preview_with_last_tool (p : Wire_keeper_turns.turn_preview) label =
  match p.last_tool with
  | Some tool ->
      Say.concat ~sep:" · "
        [ label; Say.make ~ko:("최근 도구: " ^ tool) ~en:("Last tool: " ^ tool) ]
  | None -> label

let preview_short_activity (p : Wire_keeper_turns.turn_preview) =
  match p.preparation with
  | Some { phase; state = Wire_keeper_turns.Prep_active; _ } ->
      let ph = preparation_phase_label phase in
      Say.make ~ko:("준비 · " ^ ph.ko) ~en:("Prep · " ^ ph.en)
  | Some { phase; state = Wire_keeper_turns.Prep_prepared; _ } ->
      let ph = preparation_phase_label phase in
      Say.make ~ko:(ph.ko ^ " 준비 완료") ~en:(ph.en ^ " ready")
  | Some
      {
        phase;
        state =
          ( Wire_keeper_turns.Prep_rejected
          | Wire_keeper_turns.Prep_raised
          | Wire_keeper_turns.Prep_cancelled );
        _;
      } ->
      let ph = preparation_phase_label phase in
      Say.make ~ko:(ph.ko ^ " 준비 중단") ~en:(ph.en ^ " halted")
  | None -> (
      (* The open work names the turn when the server reports it. A failed
         attempt still says so, and an older server keeps the wording below. *)
      match Fleet_live_state.open_work_of_preview p with
      | Some work -> work.phrase
      | None -> (
          match p.activity with
          | Wire_keeper_turns.Preview_preparing ->
              Say.make ~ko:"준비 중" ~en:"Preparing"
          | Wire_keeper_turns.Preview_waiting ->
              preview_with_last_tool p
                (Say.make ~ko:"응답 대기 중" ~en:"Awaiting response")
          | Wire_keeper_turns.Preview_streaming ->
              preview_with_last_tool p
                (Say.make ~ko:"응답 받는 중" ~en:"Receiving response")
          | Wire_keeper_turns.Preview_tool_observed -> (
              match p.last_tool with
              | Some tool ->
                  Say.make ~ko:("도구 실행 중 · " ^ tool) ~en:("Running tool · " ^ tool)
              | None -> Say.make ~ko:"도구 실행 중" ~en:"Running tool")
          | Wire_keeper_turns.Preview_failed ->
              Say.make ~ko:"시도 실패" ~en:"Attempt failed"))

let active_turn_short_activity (turn : Wire_keeper_turns.active_turn) =
  match turn.preview with
  | Some p -> preview_short_activity p
  | None -> Say.make ~ko:"진행 중" ~en:"Running"

let turn_state_for ~keeper rows =
  List.find_map
    (fun (row : Wire_keeper_turns.keeper_turn_row) ->
      if String.equal row.keeper_name keeper then Some row.state else None)
    rows

let fresh_turn_state ~(model : Model.t) ~keeper =
  match model.fleet.turns with
  | Observed.Value { data; freshness = Observed.Fresh; _ } ->
      turn_state_for ~keeper data
  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _
  | Observed.Absent | Observed.Unreported | Observed.Failed _ -> None

let live_turn_observed ~(model : Model.t) ~keeper (turn : Wire_keeper_turns.active_turn) =
  let state =
    if Fleet_state.String_set.mem keeper model.fleet.turns_pending_lifecycle then None
    else
      match model.freshness.observer with
      | Health.Live _ when model.fleet.turns_background_refresh ->
          Option.bind (Observed.to_option model.fleet.turns) (turn_state_for ~keeper)
      | Health.Live _ | Health.Connecting -> fresh_turn_state ~model ~keeper
      | Health.Reconnecting _ | Health.Disconnected _ | Health.Stale _
      | Health.Workspace_mismatch _ -> None
  in
  match state with
  | Some (Wire_keeper_turns.Turn_active observed) ->
      String.equal observed.interrupt_token turn.interrupt_token
  | Some (Wire_keeper_turns.Turn_idle | Wire_keeper_turns.Turn_unavailable _) | None -> false

let active_turn_for_progress ~(model : Model.t) ~keeper =
  match fresh_turn_state ~model ~keeper with
  | Some (Wire_keeper_turns.Turn_active turn) -> Some turn
  | Some Wire_keeper_turns.Turn_idle -> None
  | Some (Wire_keeper_turns.Turn_unavailable _) | None ->
      Fleet_state.active_turn_for ~keeper model.fleet

let animation_frames_per_second = 8

let reduce_motion (model : Model.t) =
  Observed.to_option model.config.preferences
  |> Option.exists (fun (prefs : Wire_config.tui_preferences) ->
         Option.value prefs.reduce_motion ~default:false)

let progress_glyph (model : Model.t) =
  let wall = model.freshness.last_wall_unix in
  let frame =
    if reduce_motion model || not (Float.is_finite wall) then 0
    else Int.of_float (mod_float wall 1.0 *. float animation_frames_per_second)
  in
  Glyph.Live_working_frame frame

let format_elapsed seconds =
  Say.literal
    (if seconds < 60 then Printf.sprintf "%ds" seconds
     else if seconds < 3600 then Printf.sprintf "%dm %02ds" (seconds / 60) (seconds mod 60)
     else Printf.sprintf "%dh %02dm" (seconds / 3600) (seconds mod 3600 / 60))

let worked_badge ~(model : Model.t) ~keeper =
  Fleet_state.String_map.find_opt keeper model.fleet.worked
  |> Option.map (fun (_, elapsed_ms) ->
       ( Glyph.Check_mark, Theme.Status_ok,
         Say.concat ~sep:" · "
           [ Say.make ~ko:"완료" ~en:"Worked"; format_elapsed (elapsed_ms / 1000);
             Say.make ~ko:"최근 성공" ~en:"Last success" ] ))

let started_chat_wait_badge ~(model : Model.t) ~keeper =
  match Fleet_state.String_map.find_opt keeper model.fleet.chat_streams with
  | Some stream when stream.active && stream.run_started ->
      Some (progress_glyph model, Theme.Status_ai,
            Say.make ~ko:"응답 대기" ~en:"Waiting for response")
  | Some _ | None -> None

let active_turn_duration ~(model : Model.t) (turn : Wire_keeper_turns.active_turn) =
  let wall = model.freshness.last_wall_unix in
  if turn.started_at_unix <= 0.0 || wall < turn.started_at_unix
     || not (Float.is_finite turn.started_at_unix && Float.is_finite wall)
  then None
  else Some (format_elapsed (Int.of_float (wall -. turn.started_at_unix)))

(* How long the current open state has been open, counted from when the
   server says it began. [None] when the server reports no open state, or
   when the wall clock cannot be read against it. *)
let open_work_duration ~(model : Model.t) (turn : Wire_keeper_turns.active_turn) =
  let wall = model.freshness.last_wall_unix in
  match Option.bind turn.preview (fun p -> Fleet_live_state.open_work_of_preview p) with
  | None -> None
  | Some work -> (
      match work.since_unix with
      | None -> None
      | Some since ->
          if (not (Float.is_finite since && Float.is_finite wall)) || wall < since
          then None
          else Some (format_elapsed (Int.of_float (wall -. since))))

let live_turn_elapsed ~model ~keeper turn =
  if live_turn_observed ~model ~keeper turn then active_turn_duration ~model turn
  else None

(* Why a message the operator sent is not running yet: it waits for the
   turn in front of it. *)
let queued_messages_phrase count =
  Say.make
    ~ko:(Printf.sprintf "메시지 %d건 대기 · 지금 턴이 끝나면 실행" count)
    ~en:(Printf.sprintf "%d message(s) queued · run when this turn ends" count)

let observed_turn_label ~model ~live (turn : Wire_keeper_turns.active_turn) =
  let lane =
    if Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_proactive
    then Say.make ~ko:"자율 실행" ~en:"Background turn"
    else turn_lane_label turn.lane
  in
  let activity = active_turn_short_activity turn in
  let parts =
    if live then
      [ activity ]
      @ Option.to_list (open_work_duration ~model turn)
      @ [ lane ]
      @ Option.to_list (active_turn_duration ~model turn)
    else
      [ Say.make ~ko:"마지막 확인" ~en:"Last observed"; lane; activity ]
  in
  Say.concat ~sep:" · " parts

let turn_running_kind_of_turn (turn : Wire_keeper_turns.active_turn) =
  match turn.preview with
  | None -> Composer.Turn_kind_active
  | Some p -> (
      match p.preparation with
      | Some
          {
            state =
              ( Wire_keeper_turns.Prep_rejected
              | Wire_keeper_turns.Prep_raised
              | Wire_keeper_turns.Prep_cancelled );
            _;
          } ->
          Composer.Turn_kind_attention
      | Some { state = Wire_keeper_turns.Prep_active | Wire_keeper_turns.Prep_prepared; _ } ->
          Composer.Turn_kind_active
      | None -> (
          match p.activity with
          | Wire_keeper_turns.Preview_tool_observed -> Composer.Turn_kind_tool
          | Wire_keeper_turns.Preview_failed -> Composer.Turn_kind_attention
          | Wire_keeper_turns.Preview_preparing
          | Wire_keeper_turns.Preview_waiting
          | Wire_keeper_turns.Preview_streaming ->
              Composer.Turn_kind_active))

let observed_turn_badges ~model ~keeper (turn : Wire_keeper_turns.active_turn) =
  let live = live_turn_observed ~model ~keeper turn in
  let label = observed_turn_label ~model ~live turn in
  let badges glyph tone detail compact = (glyph, tone, detail), (glyph, tone, compact) in
  let last_seen = Glyph.Live_idle, Theme.Status_historical, Say.make ~ko:"마지막 확인" ~en:"Last seen" in
  if Fleet_turn_interrupts.is_turn_interrupting ~keeper
       ~interrupt_token:turn.interrupt_token model.fleet
  then
    badges Glyph.Live_paused Theme.Status_attention
      (Say.concat ~sep:" · "
         [ Say.make ~ko:"중단 요청 중" ~en:"Interrupting"; turn_lane_label turn.lane ])
      (Say.make ~ko:"중단 요청" ~en:"Stopping")
  else
    match turn_running_kind_of_turn turn with
    | Composer.Turn_kind_attention ->
        let detail = Glyph.Action_required, Theme.Status_attention, label in
        let header =
          if live then Glyph.Action_required, Theme.Status_attention, Say.make ~ko:"조치 필요" ~en:"Needs action"
          else last_seen
        in
        detail, header
    | Composer.Turn_kind_active | Composer.Turn_kind_tool ->
        if live then
          (* The model's own work, reasoning included, takes the model's
             color. A tool and an answer take the working color. *)
          let tone =
            match
              Option.bind turn.preview (fun p -> Fleet_live_state.open_work_of_preview p)
            with
            | Some
                { kind =
                    ( Fleet_live_state.Open_prefill
                    | Fleet_live_state.Open_reasoning
                    | Fleet_live_state.Open_nothing_yet
                    | Fleet_live_state.Open_nothing );
                  _
                } ->
                Theme.Status_ai
            | Some
                { kind =
                    ( Fleet_live_state.Open_tool_running
                    | Fleet_live_state.Open_tool_called
                    | Fleet_live_state.Open_answer );
                  _
                } ->
                Theme.Status_active
            | None -> (
                match turn.preview with
                | Some { activity = Wire_keeper_turns.Preview_waiting | Wire_keeper_turns.Preview_preparing; _ } ->
                    Theme.Status_ai
                | Some { activity = Wire_keeper_turns.Preview_streaming | Wire_keeper_turns.Preview_tool_observed
                                        | Wire_keeper_turns.Preview_failed; _ }
                | None ->
                    Theme.Status_active)
          in
          badges (progress_glyph model) tone label (Say.make ~ko:"작업 중" ~en:"Working")
        else (Glyph.Live_idle, Theme.Status_historical, label), last_seen

let start_reason_label = function
  | Wire_keeper_turns.Start_mention_pending ->
      Say.make ~ko:"멘션 도착" ~en:"Mention received"
  | Wire_keeper_turns.Start_board_event_pending ->
      Say.make ~ko:"Board 이벤트" ~en:"Board event"
  | Wire_keeper_turns.Start_scope_message_pending ->
      Say.make ~ko:"범위 메시지" ~en:"Scope message"
  | Wire_keeper_turns.Start_bootstrap_stimulus_pending | Wire_keeper_turns.Start_never_started ->
      Say.make ~ko:"첫 실행" ~en:"First run"
  | Wire_keeper_turns.Start_tool_result_ready_pending ->
      Say.make ~ko:"도구 결과 도착" ~en:"Tool result ready"
  | Wire_keeper_turns.Start_connector_attention_pending ->
      Say.make ~ko:"연동 이벤트" ~en:"Connector event"
  | Wire_keeper_turns.Start_ask_answered_pending ->
      Say.make ~ko:"질문 답변 도착" ~en:"Answer received"
  | Wire_keeper_turns.Start_hitl_resolved_pending ->
      Say.make ~ko:"도구 승인 결정" ~en:"Tool approval decision"
  | Wire_keeper_turns.Start_completion_authority_rejection_pending ->
      Say.make ~ko:"완료 증거 반려" ~en:"Completion evidence rejected"
  | Wire_keeper_turns.Start_task_outcome_pending ->
      Say.make ~ko:"Task 결과 도착" ~en:"Task outcome received"
  | Wire_keeper_turns.Start_task_cancellation_pending ->
      Say.make ~ko:"Task 취소" ~en:"Task cancelled"
  | Wire_keeper_turns.Start_workspace_message_pending ->
      Say.make ~ko:"작업 공간 메시지" ~en:"Workspace message"
  | Wire_keeper_turns.Start_work_event_pending ->
      Say.make ~ko:"Patchbay 이벤트" ~en:"Patchbay event"
  | Wire_keeper_turns.Start_deferred_runtime_lane_pending ->
      Say.make ~ko:"보류한 실행 재개" ~en:"Deferred run resumed"
  | Wire_keeper_turns.Start_scheduled_autonomous_turn ->
      Say.make ~ko:"자율 실행 주기" ~en:"Autonomous cadence"
  | Wire_keeper_turns.Start_scheduled_automation_due ->
      Say.make ~ko:"예약 실행 예정" ~en:"Scheduled work due"
  | Wire_keeper_turns.Start_task_backlog ->
      Say.make ~ko:"대기 중인 Task" ~en:"Task backlog"
  | Wire_keeper_turns.Start_unknown reason -> Say.literal reason

type keeper_work_row =
  | Work_status of (Glyph.t * Theme.status_token * Say.t)
  | Work_detail of Say.t

let keeper_work_overview ~(model : Model.t) ~keeper =
  let labeled ~ko ~en text = Say.concat ~sep:"  " [ Say.make ~ko ~en; text ] in
  let turn = active_turn_for_progress ~model ~keeper in
  let work_context =
    Option.bind turn (fun (turn : Wire_keeper_turns.active_turn) ->
      Option.bind turn.preview (fun preview -> preview.work_context))
  in
  let assignment =
    Option.map (fun (summary : Wire_keepers_roster.keeper_summary) -> summary.current_task_id)
      (Fleet_state.find_keeper ~name:keeper model.fleet)
  in
  let start_task_label = Say.make ~ko:"시작 시 Task" ~en:"Task at start" in
  let observed_task =
    match assignment, work_context with
    | Some id, _ -> Some (id, Say.make ~ko:"할당 Task" ~en:"Assigned Task")
    | None, Some work -> Some (work.task_id, start_task_label)
    | None, None -> None
  in
  let task_rows =
    match observed_task with
    | None -> []
    | Some (None, label) ->
        [ Say.concat ~sep:"  " [ label; Say.make ~ko:"없음" ~en:"None" ] ]
    | Some (Some id, label) ->
        let task = List.find_opt (fun (task : Wire_tasks.task) -> String.equal task.id id)
            (Work_store.tasks model.work) in
        let task_text = match task with
          | Some task -> id ^ " · " ^ task.title
          | None -> id
        in
        let goal =
          match task with
          | None -> Say.make ~ko:"Task 상세 미확인" ~en:"Task details unavailable"
          | Some { goal_link = Wire_tasks.Unlinked; _ } ->
              Say.make ~ko:"연결 없음" ~en:"No link"
          | Some { goal_link = Wire_tasks.Linked id; _ } ->
              let goal = List.find_opt (fun (goal : Wire_goals.goal) -> String.equal goal.id id)
                  (Work_store.goals model.work) in
              Say.literal (Option.fold ~none:id ~some:(fun (goal : Wire_goals.goal) ->
                id ^ " · " ^ goal.title) goal)
        in
        [ Say.concat ~sep:"  " [ label; Say.literal task_text ];
          labeled ~ko:"연결 Goal" ~en:"Linked Goal" goal ]
  in
  let task_rows =
    match assignment, work_context with
    | Some current, Some work when not (Option.equal String.equal current work.task_id) ->
        let at_start =
          Option.fold ~none:(Say.make ~ko:"없음" ~en:"None") ~some:Say.literal work.task_id
        in
        task_rows @ [ Say.concat ~sep:"  " [ start_task_label; at_start ] ]
    | (Some _ | None), (Some _ | None) -> task_rows
  in
  match turn with
  | None ->
      let details = List.map (fun detail -> Work_detail detail) task_rows in
      let status =
        match started_chat_wait_badge ~model ~keeper with
        | Some _ as status -> status
        | None -> worked_badge ~model ~keeper
      in
      (match status with Some badge -> Work_status badge :: details | None -> details)
  | Some turn ->
      let starts =
        match work_context with
        | Some { start_reasons = first :: rest; _ } ->
            labeled ~ko:"시작 계기" ~en:"Started by" (start_reason_label first)
            :: List.map (fun reason ->
                 Say.concat ~sep:" " [ Say.literal "  ·"; start_reason_label reason ]) rest
        | Some { start_reasons = []; _ } | None ->
            let source =
              if Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_chat then
                Say.make ~ko:"대화 요청" ~en:"Chat request"
              else Say.make ~ko:"이 턴의 시작 이벤트 미확인" ~en:"Start event unobserved"
            in
            [ labeled ~ko:"시작 계기" ~en:"Started by" source ]
      in
      Work_status (fst (observed_turn_badges ~model ~keeper turn))
      :: List.map (fun detail -> Work_detail detail) (starts @ task_rows)

let normalize_preview_inline s =
  String.trim
    (String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c)
       (Chat_secrets.scrub_secrets_in_text s))

let active_turn_detail_summary ~open_work_rendered (turn : Wire_keeper_turns.active_turn) =
  let lane_say = turn_lane_label turn.lane in
  let act_say =
    match turn.preview with
    | Some p
      when open_work_rendered && Option.is_none p.preparation
           && Option.is_some (Fleet_live_state.open_work_of_preview p) -> None
    | Some p -> Some (
        match p.preparation with
        | Some { phase; state = Wire_keeper_turns.Prep_active; _ } ->
            let ph = preparation_phase_label phase in
            Say.make ~ko:("준비 중 · " ^ ph.ko) ~en:("Preparing · " ^ ph.en)
        | Some { phase; state = Wire_keeper_turns.Prep_prepared; _ } ->
            let ph = preparation_phase_label phase in
            Say.make ~ko:(ph.ko ^ " 준비 완료") ~en:(ph.en ^ " prepared")
        | Some
            {
              phase;
              state =
                ( Wire_keeper_turns.Prep_rejected
                | Wire_keeper_turns.Prep_raised
                | Wire_keeper_turns.Prep_cancelled );
              _;
            } ->
            let ph = preparation_phase_label phase in
            Say.make ~ko:(ph.ko ^ " 준비 중단") ~en:(ph.en ^ " prep halted")
        | None -> (
            match Fleet_live_state.open_work_of_preview p with
            | Some work -> work.phrase
            | None -> (
                match p.activity with
                | Wire_keeper_turns.Preview_preparing ->
                    Say.make ~ko:"준비 중" ~en:"Preparing"
                | Wire_keeper_turns.Preview_waiting ->
                    preview_with_last_tool p
                      (Say.make ~ko:"응답 대기 중" ~en:"Awaiting response")
                | Wire_keeper_turns.Preview_streaming ->
                    preview_with_last_tool p
                      (Say.make ~ko:"응답 받는 중" ~en:"Receiving response")
                | Wire_keeper_turns.Preview_tool_observed -> (
                    match p.last_tool with
                    | Some tool ->
                        Say.make
                          ~ko:("도구 실행 중 · " ^ tool)
                          ~en:("Running tool · " ^ tool)
                    | None -> Say.make ~ko:"도구 실행 중" ~en:"Running tool")
                | Wire_keeper_turns.Preview_failed -> (
                    let failure_detail =
                      Option.bind p.last_failure (fun detail ->
                          let clean = normalize_preview_inline detail in
                          if String.equal clean "" then None else Some clean)
                    in
                    match failure_detail with
                    | Some detail ->
                        Say.make
                          ~ko:("시도 실패 · " ^ detail)
                          ~en:("Attempt failed · " ^ detail)
                    | None -> (
                        match p.last_tool with
                        | Some tool ->
                            Say.make
                              ~ko:("시도 실패 · 최근 도구: " ^ tool)
                              ~en:("Attempt failed · last tool: " ^ tool)
                        | None ->
                            Say.make ~ko:"시도 실패" ~en:"Attempt failed")))))
    | None -> Some (Say.make ~ko:"진행 중" ~en:"Running")
  in
  Say.concat ~sep:" · " (lane_say :: Option.to_list act_say)

let active_turn_preview_tail (turn : Wire_keeper_turns.active_turn) =
  match turn.preview with
  | None -> None
  | Some p ->
      let clean = normalize_preview_inline p.text_tail in
      if String.equal clean "" then None else Some clean

let turn_running_badge_label ~(turn : Wire_keeper_turns.active_turn) ~queued_count =
  let lane_say = turn_lane_label turn.lane in
  let act_say = active_turn_short_activity turn in
  let observed = Say.make ~ko:"최근 확인" ~en:"Last observed" in
  let base = Say.concat ~sep:" · " [ observed; act_say; lane_say ] in
  if queued_count > 0 then
    Say.concat ~sep:" · " [ queued_messages_phrase queued_count; base ]
  else base

let history_msgs_for_keeper ~(model : Model.t) ~keeper =
  match Fleet_state.String_map.find_opt keeper model.fleet.chat_histories with
  | None -> []
  | Some obs -> (
      match Observed.to_option obs with
      | Some page -> page.messages
      | None -> [])

let has_persisted_failure_for_op hist_msgs op_id =
  List.exists
    (fun (row : Wire_chat_history.chat_message) ->
       row.role = Wire_chat_history.Role_request_failure
       && Option.equal String.equal (Wire_chat_history.terminal_operation row) (Some op_id))
    hist_msgs

let has_persisted_user_for_op hist_msgs op_id ~body =
  List.exists
    (fun row -> Option.equal String.equal (Wire_chat_history.accepted_input_operation row) (Some op_id)
                && String.equal row.content body)
    hist_msgs

let live_chat_phase ~(model : Model.t) ~keeper =
  let hist_msgs = history_msgs_for_keeper ~model ~keeper in
  let buf_opt = Fleet_state.String_map.find_opt keeper model.fleet.chat_streams in
  let active_tx_opt = Drafts.active_tx_for_keeper ~keeper model.drafts in
  let queued_count = Drafts.queued_count_for_keeper ~keeper model.drafts in
  let active_turn_opt = active_turn_for_progress ~model ~keeper in
  let local_interrupting =
    match buf_opt with
    | Some b when b.active -> b.interrupting
    | Some _ | None -> (
        match active_tx_opt with
        | Some { state = Drafts.Interrupting; _ } -> true
        | Some
            {
              state =
                ( Drafts.Queued
                | Drafts.Sending
                | Drafts.Pending_processing
                | Drafts.Confirming_delivery
                | Drafts.Delivered
                | Drafts.No_operation_record
                | Drafts.Failed_retryable _ );
              _;
            }
        | None ->
            false)
  in
  let observed_interrupting =
    Option.exists
      (fun (turn : Wire_keeper_turns.active_turn) ->
        Fleet_turn_interrupts.is_turn_interrupting ~keeper
          ~interrupt_token:turn.interrupt_token model.fleet)
      active_turn_opt
  in
  if local_interrupting || observed_interrupting then Phase_interrupting
  else
    match buf_opt with
    | Some b when b.active -> (
        match Fleet_chat_stream.current_tool b with
        | Some { tool_state = Tool_pending; tool_name; _ } ->
            Phase_tool_running tool_name
        | Some { tool_state = Tool_result_pending _; tool_name; _ } ->
            Phase_tool_waiting tool_name
        | Some { tool_state = (Tool_settled | Tool_unfinished); _ } | None -> (
            match Fleet_chat_stream.current_model_content b with
            | Some Wire_chat_stream.Content_text -> Phase_streaming
            | Some Wire_chat_stream.Content_thinking -> Phase_thinking
            | None when b.run_started -> Phase_awaiting_turn
            | None -> (
              match active_tx_opt with
              | Some { state = Drafts.Sending; _ } -> Phase_sending
              | Some { state = Drafts.Queued; _ } -> (
                  match active_turn_opt with
                  | Some turn ->
                      Phase_turn_running
                        { turn; queued_count = Int.max 1 queued_count }
                  | None -> Phase_queued (Int.max 1 queued_count))
              | Some { state = Drafts.Confirming_delivery; _ } ->
                  Phase_confirming
              | Some { state = Drafts.Interrupting; _ } -> Phase_interrupting
              | Some
                  {
                    state =
                      ( Drafts.Pending_processing
                      | Drafts.Delivered
                      | Drafts.No_operation_record | Drafts.Failed_retryable _ );
                    _;
                  }
              | None ->
                  Phase_awaiting_turn)))
    | Some _ | None -> (
        match active_tx_opt with
        | Some { state = Drafts.Interrupting; _ } -> Phase_interrupting
        | Some { state = Drafts.Pending_processing; _ } -> Phase_awaiting_turn
        | Some { state = Drafts.Sending; _ } -> Phase_sending
        | Some { state = Drafts.Confirming_delivery; _ } -> Phase_confirming
        | Some { state = Drafts.Queued; _ } -> (
            match active_turn_opt with
            | Some turn ->
                Phase_turn_running
                  { turn; queued_count = Int.max 1 queued_count }
            | None -> Phase_queued (Int.max 1 queued_count))
        | Some { state = Drafts.Delivered | Drafts.No_operation_record | Drafts.Failed_retryable _; _ }
        | None -> (
            match active_turn_opt with
            | Some turn -> Phase_turn_running { turn; queued_count = 0 }
            | None -> (
                let latest_unpersisted_failed =
                  Drafts.pending_txs_for_keeper ~keeper model.drafts
                  |> List.rev
                  |> List.find_map (fun (tx : Drafts.pending_message) ->
                         match tx.state with
                         | Drafts.Failed_retryable { reason } ->
                             let op =
                               Option.value tx.operation_id
                                 ~default:tx.request_id
                             in
                             if has_persisted_failure_for_op hist_msgs op then
                               None
                             else Some reason
                         | Drafts.Queued
                         | Drafts.Sending
                         | Drafts.Pending_processing
                         | Drafts.Confirming_delivery
                         | Drafts.Interrupting
                         | Drafts.No_operation_record | Drafts.Delivered ->
                             None)
                in
                match latest_unpersisted_failed with
                | Some reason -> Phase_failed reason
                | None -> (
                    match buf_opt with
                    | Some b
                      when (not b.active)
                           && not (List.exists (fun (tx : Drafts.pending_message) ->
                               String.equal tx.request_id b.request_id && tx.state = Drafts.No_operation_record)
                               (Drafts.pending_txs_for_keeper ~keeper model.drafts))
                           && not (stream_reply_already_persisted hist_msgs b)
                      -> (
                        match b.last_error with
                        | Some err -> Phase_failed err
                        | None -> Phase_idle)
                    | Some _ | None -> Phase_idle))))

let composer_pending_tx_of_phase = function
  | Phase_idle -> Composer.Tx_idle
  | Phase_sending -> Composer.Tx_sending
  | Phase_queued n ->
      if n > 1 then Composer.Tx_queued_count n else Composer.Tx_queued
  | Phase_awaiting_turn -> Composer.Tx_awaiting_turn
  | Phase_thinking -> Composer.Tx_thinking
  | Phase_tool_running tool -> Composer.Tx_tool_running tool
  | Phase_tool_waiting tool -> Composer.Tx_tool_waiting tool
  | Phase_streaming -> Composer.Tx_streaming
  | Phase_turn_running { turn; queued_count } ->
      Composer.Tx_turn_running
        {
          kind = turn_running_kind_of_turn turn;
          label = turn_running_badge_label ~turn ~queued_count;
        }
  | Phase_confirming -> Composer.Tx_confirming
  | Phase_interrupting -> Composer.Tx_interrupting
  | Phase_failed reason -> Composer.Tx_failed reason

let observed_chat_prefill ~model ~keeper (turn : Wire_keeper_turns.active_turn) =
  Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_chat
  && live_turn_observed ~model ~keeper turn
  && Option.exists
       (fun (preview : Wire_keeper_turns.turn_preview) ->
          match Fleet_live_state.open_work_of_preview preview with
          | Some { kind = Fleet_live_state.Open_prefill; _ } -> true
          | Some
              { kind =
                  ( Fleet_live_state.Open_tool_running | Fleet_live_state.Open_tool_called
                  | Fleet_live_state.Open_reasoning | Fleet_live_state.Open_answer
                  | Fleet_live_state.Open_nothing_yet | Fleet_live_state.Open_nothing );
                _
              }
          | None -> false)
       turn.preview

let status_strip_phase ~model ~keeper =
  let phase = live_chat_phase ~model ~keeper in
  if equal_live_chat_phase phase Phase_awaiting_turn then
    match active_turn_for_progress ~model ~keeper with
    | Some turn
      when not (Fleet_turns.has_active_chat_stream ~keeper model.fleet)
           || observed_chat_prefill ~model ~keeper turn ->
        (* The chat stream can be waiting while the live Keeper owner reports
           provider prefill. Use that observation for the strip; the stream
           still owns the request and its interrupt target. *)
        let queued_count = Drafts.queued_count_for_keeper ~keeper model.drafts in
        Phase_turn_running { turn; queued_count }
    | Some _ | None -> phase
  else phase

let live_chat_phase_badges ~(model : Model.t) ~keeper =
  let short ~ko ~en detail =
    detail, Option.map (fun (glyph, tone, _) -> glyph, tone, Say.make ~ko ~en) detail
  in
  let waiting detail =
    detail, Option.map
      (fun _ -> Glyph.Live_idle, Theme.Status_active, Say.make ~ko:"응답 대기" ~en:"Waiting") detail
  in
  let observed turn queued_count =
    let (glyph, tone, label), header = observed_turn_badges ~model ~keeper turn in
    (* The operator's waiting messages come first in the detail line. *)
    let label =
      if queued_count = 0 then label
      else Say.concat ~sep:" · " [ queued_messages_phrase queued_count; label ]
    in
    Some (glyph, tone, label), Some header
  in
  let pending phase = Composer.pending_tx_badge (composer_pending_tx_of_phase phase) in
  let active phase =
    pending phase |> Option.map (fun (_, tone, label) -> progress_glyph model, tone, label)
  in
  if Option.equal Nav.equal_overlay model.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue))
  then
    match active_turn_for_progress ~model ~keeper with
    | Some turn -> observed turn 0
    | None -> waiting (started_chat_wait_badge ~model ~keeper)
  else
    let phase = status_strip_phase ~model ~keeper in
    match phase with
    | Phase_turn_running { turn; queued_count } -> observed turn queued_count
    | Phase_thinking | Phase_streaming ->
        let badge = active phase in badge, badge
    | Phase_tool_running _ -> short ~ko:"도구 실행" ~en:"Tool running" (active phase)
    | Phase_tool_waiting _ -> short ~ko:"도구 대기" ~en:"Tool wait" (active phase)
    | Phase_awaiting_turn ->
        (match started_chat_wait_badge ~model ~keeper with
         | Some _ as badge -> waiting badge
         | None -> waiting (pending phase))
    | Phase_idle -> worked_badge ~model ~keeper, None
    | Phase_sending | Phase_confirming ->
        let badge = pending phase in badge, badge
    | Phase_queued _ -> short ~ko:"대기열" ~en:"Queued" (pending phase)
    | Phase_interrupting -> short ~ko:"중단 요청" ~en:"Stopping" (pending phase)
    | Phase_failed _ -> short ~ko:"실패" ~en:"Failed" (pending phase)

let live_chat_phase_badge ~model ~keeper = fst (live_chat_phase_badges ~model ~keeper)

let show_active_turn_summary ~(model : Model.t) ~keeper
    (turn : Wire_keeper_turns.active_turn) =
  model.fleet.chat_turn_details_expanded
  || (match model.fleet.chat_origin_mode with
      | Fleet_state.Display_origin_bare -> false
      | Fleet_state.Display_origin_inline | Fleet_state.Display_origin_row -> true)
  || Option.exists
       (fun (preview : Wire_keeper_turns.turn_preview) ->
         Wire_keeper_turns.equal_turn_preview_activity preview.activity
           Wire_keeper_turns.Preview_failed)
       turn.preview
  ||
  match status_strip_phase ~model ~keeper with
  | Phase_turn_running { turn = displayed; _ } ->
      not (Wire_keeper_turns.equal_active_turn displayed turn)
  | Phase_idle | Phase_sending | Phase_queued _ | Phase_awaiting_turn
  | Phase_thinking | Phase_tool_running _ | Phase_tool_waiting _
  | Phase_streaming | Phase_confirming | Phase_interrupting | Phase_failed _ ->
      true

let is_phase_interruptible = function
  | Phase_sending
  | Phase_awaiting_turn
  | Phase_thinking
  | Phase_tool_running _
  | Phase_tool_waiting _
  | Phase_streaming ->
      true
  | Phase_turn_running { turn; queued_count } ->
      Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_chat
      && Int.equal queued_count 0
  | Phase_idle
  | Phase_queued _
  | Phase_confirming
  | Phase_interrupting
  | Phase_failed _ ->
      false

let interrupt_target_pending ~(model : Model.t) ~keeper = function
  | `Turn_token interrupt_token ->
      Fleet_turn_interrupts.is_turn_interrupting ~keeper ~interrupt_token model.fleet
  | `Operation_id operation_id ->
      Fleet_turn_interrupts.is_operation_interrupting ~keeper ~operation_id model.fleet
      || Drafts.is_operation_interrupting ~keeper ~operation_id model.drafts

let local_interrupt_target ~(model : Model.t) ~keeper
    : Cmd.keeper_turn_interrupt_target option =
  let operation ~request_id operation_id =
    Some (`Operation_id (Option.value operation_id ~default:request_id))
  in
  match Fleet_state.String_map.find_opt keeper model.fleet.chat_streams with
  | Some buf when buf.active && not buf.from_observer ->
      operation ~request_id:buf.request_id buf.operation_id
  | Some _ | None -> (
      match Drafts.active_tx_for_keeper ~keeper model.drafts with
      | Some
          {
            state = (Drafts.Pending_processing | Drafts.Interrupting);
            request_id;
            operation_id;
            _;
          }
      | Some
          {
            state = Drafts.Sending;
            mode = (Drafts.Mode_direct | Drafts.Mode_steer);
            request_id;
            operation_id;
            _;
          } ->
          operation ~request_id operation_id
      | Some { state = Drafts.Sending; mode = Drafts.Mode_follow_up; _ }
      | Some
          {
            state =
              ( Drafts.Queued
              | Drafts.Confirming_delivery
              | Drafts.Delivered
              | Drafts.No_operation_record
              | Drafts.Failed_retryable _ );
            _;
          }
      | None -> None)

let escape_interrupt_already_attempted ~(model : Model.t) ~keeper = function
  | `Turn_token interrupt_token ->
      Fleet_turn_interrupts.is_esc_interrupt_attempted_turn ~keeper ~interrupt_token
        model.fleet
  | `Operation_id operation_id ->
      Fleet_turn_interrupts.is_esc_interrupt_attempted_op ~keeper ~operation_id model.fleet

let escape_interrupt_target ~(model : Model.t) ~keeper =
  match Fleet_state.active_turn_for ~keeper model.fleet with
  | Some turn when not (Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_chat) ->
      None
  | active_turn -> (
      match local_interrupt_target ~model ~keeper with
      | Some target
        when (not (interrupt_target_pending ~model ~keeper target))
             && not (escape_interrupt_already_attempted ~model ~keeper target) ->
          Some target
      | Some _ -> None
      | None ->
          if Drafts.has_active_tx_for ~keeper model.drafts
             || not (is_phase_interruptible (live_chat_phase ~model ~keeper))
          then None
          else
            match active_turn with
            | Some (turn : Wire_keeper_turns.active_turn) ->
                let target = `Turn_token turn.interrupt_token in
                if escape_interrupt_already_attempted ~model ~keeper target then
                  None
                else Some target
            | None -> None)

let explicit_interrupt_target ~model ~keeper
    (active_turn : Wire_keeper_turns.active_turn option) =
  match active_turn with
  | Some turn when Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_maintenance ->
      None
  | Some turn ->
      let observed_target = `Turn_token turn.interrupt_token in
      if Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_chat then
        Some
          (Option.value (local_interrupt_target ~model ~keeper)
             ~default:observed_target)
      else Some observed_target
  | None -> local_interrupt_target ~model ~keeper
