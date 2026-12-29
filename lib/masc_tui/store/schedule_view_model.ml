open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_term
open Wire_schedules

type tone = Normal | Muted | Heading | Failure

let time ~tz_offset_sec at =
  let local = at +. float_of_int tz_offset_sec in
  match Unix.gmtime local with
  | clock ->
      let offset = Int.abs tz_offset_sec in
      Printf.sprintf "%04d-%02d-%02d %02d:%02d:%02d %c%02d:%02d"
        (clock.tm_year + 1900) (clock.tm_mon + 1) clock.tm_mday
        clock.tm_hour clock.tm_min clock.tm_sec
        (if tz_offset_sec < 0 then '-' else '+') (offset / 3600) (offset mod 3600 / 60)
  | exception (Unix.Unix_error _ | Invalid_argument _) -> "—"

let turn_label say = function
  | Some Turn_completed -> say ~ko:"턴 완료" ~en:"Turn completed"
  | Some Turn_failed -> say ~ko:"턴 실패" ~en:"Turn failed"
  | Some Turn_checkpointed -> say ~ko:"체크포인트 저장" ~en:"Checkpoint saved"
  | Some Turn_input_required -> say ~ko:"입력 대기" ~en:"Input required"
  | Some Turn_cancelled -> say ~ko:"턴 취소" ~en:"Turn cancelled"
  | Some Turn_skipped -> say ~ko:"턴 건너뜀" ~en:"Turn skipped"
  | Some Turn_rested -> say ~ko:"런타임 휴식" ~en:"Runtime resting"
  | None -> say ~ko:"턴 종료" ~en:"Turn ended"

let dispatch_label say = function
  | Wake_succeeded -> say ~ko:"전달 성공" ~en:"Dispatch accepted"
  | Wake_failed _ -> say ~ko:"전달 실패" ~en:"Dispatch failed"
  | Wake_running -> say ~ko:"전달 시도 중" ~en:"Dispatch running"
  | Wake_never -> say ~ko:"실행 기록 없음" ~en:"No recorded runs"

(* What the Keeper's event queue holds for a succeeded wake. Reached when the
   reaction ledger recorded nothing past the stimulus, has no row, or could
   not trace the reaction. *)
let queue_label say row (queue : schedule_queue_status option) =
  match queue with
  | None -> dispatch_label say row.last_disposition, Theme.Status_attention
  | Some Queue_matched_pending ->
      say ~ko:"Keeper 대기열 대기" ~en:"Waiting in Keeper queue", Theme.Status_attention
  | Some (Queue_retained_terminal_wake | Queue_withdrawn_at_cancel | Queue_matched_terminal_cancelled) ->
      say ~ko:"대기열에서 취소" ~en:"Queue cancelled", Theme.Status_historical
  | Some Queue_matched_terminal_completed ->
      say ~ko:"대기열 처리 확인" ~en:"Queue ACK recorded", Theme.Status_active
  | Some Queue_not_found ->
      say ~ko:"전달 성공 · 턴 확인 전" ~en:"Dispatched · turn not yet seen", Theme.Status_attention
  | Some Queue_terminal_projection_pending ->
      say ~ko:"대기열 종료 기록 반영 중" ~en:"Queue close being recorded", Theme.Status_active
  | Some Queue_transfer_projection_pending ->
      say ~ko:"다른 Keeper로 옮기는 중" ~en:"Moving to another Keeper", Theme.Status_active
  | Some Queue_evidence_invalid ->
      say ~ko:"대기열 기록 불일치" ~en:"Queue record mismatch", Theme.Status_attention
  | Some Queue_read_error ->
      say ~ko:"대기열 조회 실패" ~en:"Queue read failed", Theme.Status_attention
  | Some Queue_unrecognized_receipt ->
      say ~ko:"전달 영수증 해석 실패" ~en:"Dispatch receipt unreadable", Theme.Status_attention

(* A reaction the ledger could not trace gives way to an outcome the queue
   observed. A queue that could not tell either, or holds nothing about the
   wake, leaves the reaction problem in front. *)
let untraced_reaction_label say row (queue : schedule_queue_status option) problem =
  match queue with
  | Some
      ( Queue_matched_pending | Queue_retained_terminal_wake | Queue_withdrawn_at_cancel
      | Queue_matched_terminal_completed | Queue_matched_terminal_cancelled
      | Queue_terminal_projection_pending | Queue_transfer_projection_pending ) ->
      queue_label say row queue
  | Some (Queue_evidence_invalid | Queue_read_error | Queue_unrecognized_receipt | Queue_not_found)
  | None ->
      problem, Theme.Status_attention

let last_run_label ~lang row =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let queue = Option.bind row.observation (fun o -> o.queue) in
  let reaction = Option.bind row.observation (fun o -> Option.bind o.last_run (fun run -> run.reaction)) in
  match row.last_disposition, reaction with
  | Wake_failed _, _ -> dispatch_label say row.last_disposition, Theme.Status_critical
  | Wake_running, _ -> dispatch_label say row.last_disposition, Theme.Status_attention
  | Wake_never, _ -> dispatch_label say row.last_disposition, Theme.Status_historical
  | Wake_succeeded, None -> queue_label say row queue
  | Wake_succeeded, Some { stage; outcome; _ } ->
      (match stage with
      | Reaction_conflicting_terminal_evidence ->
          say ~ko:"종료 기록 충돌" ~en:"Conflicting records", Theme.Status_attention
      | Reaction_matched_terminal_cancelled ->
          say ~ko:"대기열에서 취소" ~en:"Queue cancelled", Theme.Status_historical
      | Reaction_matched_consumed_ack ->
          (match outcome with
          | Some Turn_completed -> turn_label say outcome, Theme.Status_ok
          | Some Turn_failed -> turn_label say outcome, Theme.Status_critical
          | Some (Turn_checkpointed | Turn_input_required | Turn_cancelled | Turn_skipped | Turn_rested) ->
              turn_label say outcome, Theme.Status_attention
          | None -> say ~ko:"대기열 처리 확인" ~en:"Queue ACK recorded", Theme.Status_active)
      | Reaction_matched_turn_finished ->
          turn_label say outcome,
          (match outcome with
           | Some Turn_failed -> Theme.Status_critical
           | Some (Turn_completed | Turn_checkpointed | Turn_input_required
                  | Turn_cancelled | Turn_skipped | Turn_rested) | None -> Theme.Status_attention)
      | Reaction_matched_turn_started ->
          say ~ko:"턴 시작 관측" ~en:"Turn start observed", Theme.Status_attention
      | Reaction_quarantined ->
          untraced_reaction_label say row queue
            (say ~ko:"반응 기록 해석 실패" ~en:"Reaction record unreadable")
      | Reaction_read_error ->
          untraced_reaction_label say row queue
            (say ~ko:"반응 기록 조회 실패" ~en:"Reaction record read failed")
      | Reaction_missing_stimulus_id ->
          untraced_reaction_label say row queue
            (say ~ko:"반응 추적 불가 · ID 없음" ~en:"Reaction untraceable · no id")
      | Reaction_invalid_stimulus_id ->
          untraced_reaction_label say row queue
            (say ~ko:"반응 추적 불가 · ID 오류" ~en:"Reaction untraceable · bad id")
      | Reaction_unrecognized_receipt ->
          untraced_reaction_label say row queue
            (say ~ko:"전달 영수증 해석 실패" ~en:"Dispatch receipt unreadable")
      | Reaction_matched_stimulus | Reaction_not_found -> queue_label say row queue)

let lines ~lang ~tz_offset_sec ~width ~show_history row work =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let time = time ~tz_offset_sec in
  let observed = if show_history then Work_store.schedule_history_for row work else None in
  let history = Option.bind observed Observed.to_option in
  let row = match history with Some h -> h.request | None -> row in
  let setting label at = Normal, label ^ "  " ^ Option.fold ~none:"—" ~some:time at in
  let metadata =
    let due_label =
      if Option.is_some row.next_due_at_unix then say ~ko:"다음 예정" ~en:"Next due"
      else say ~ko:"기록된 예정 시각" ~en:"Recorded due"
    in
    let target =
      Option.value ~default:"—"
        (match row.payload_keeper_name with Some _ as keeper -> keeper | None -> row.payload_target)
    in
    let observation = row.observation in
    let created_at = Option.bind observation (fun o -> o.created_at) in
    let scheduled_by = Option.bind observation (fun o -> o.scheduled_by) in
    let request_label =
      say ~ko:"예약 요청" ~en:"Requested"
      ^ Option.fold ~none:"" ~some:(fun actor -> " (" ^ actor ^ ")") scheduled_by
    in
    [ Heading, row.schedule_id;
      Muted, target ^ "  ·  " ^ row.recurrence_summary;
      setting due_label (Some (Option.value row.next_due_at_unix ~default:row.due_at_unix));
      setting (say ~ko:"최초 등록" ~en:"Created") created_at ]
    @ (match created_at with
       | Some _ -> []
       | None -> [ setting request_label (Option.bind observation (fun o -> o.requested_at)) ])
    @ Option.fold ~none:[] ~some:(fun at ->
        [ setting (say ~ko:"마지막 수정" ~en:"Last edited") (Some at) ])
        (Option.bind observation (fun o -> o.edited_at))
    @ Option.fold ~none:[] ~some:(fun reason ->
        let label =
          match reason with
          | Hold_waiting_until ->
              say ~ko:"예약 전달 시각 대기" ~en:"Waiting for delivery time"
          | Hold_schedule_ledger_unavailable ->
              say ~ko:"이전 회차 확인 대기 · 일정 원장 읽기 실패" ~en:"Waiting for the schedule ledger"
          | Hold_keeper_queue_unavailable ->
              say ~ko:"이전 회차 확인 대기 · Keeper 큐 읽기 실패" ~en:"Waiting for the Keeper queue"
          | Hold_previous_occurrence_unconsumed ->
              say ~ko:"이전 회차 처리 대기 기록" ~en:"Recorded hold for prior run"
          | Hold_target_intake_fenced ->
              say ~ko:"Keeper 종료가 끝날 때까지 대기" ~en:"Waiting for the Keeper to finish shutting down"
          | Hold_target_unread ->
              say ~ko:"Add-on 선언 읽기 대기" ~en:"Waiting for Add-on declarations"
          | Hold_no_worker ->
              say ~ko:"Add-on 워커 대기" ~en:"Waiting for an Add-on worker"
          | Hold_in_queue ->
              say ~ko:"Add-on 차례 대기" ~en:"Waiting for its turn in the Add-on"
        in
        [ Muted, label ]) (Option.bind observation (fun o -> o.hold_reason))
  in
  let timeline run =
    let evidence =
      match run.reaction with
      | Some ({ stage; _ } as r) ->
          (match stage with
           | Reaction_matched_turn_started | Reaction_matched_turn_finished
           | Reaction_matched_consumed_ack | Reaction_matched_terminal_cancelled ->
               [ say ~ko:"Keeper 턴 시작" ~en:"Keeper turn started", r.turn_started_at;
                 turn_label say r.outcome, r.turn_finished_at;
                 say ~ko:"대기열 처리 확인" ~en:"Queue ACK recorded", r.acked_at;
                 say ~ko:"대기열 취소" ~en:"Queue cancelled", r.cancelled_at ]
           | Reaction_conflicting_terminal_evidence | Reaction_matched_stimulus
           | Reaction_not_found | Reaction_quarantined | Reaction_read_error
           | Reaction_missing_stimulus_id | Reaction_invalid_stimulus_id
           | Reaction_unrecognized_receipt -> [])
      | None -> []
    in
    let events =
      [ say ~ko:"회차 예정" ~en:"Run due", run.planned_at;
        say ~ko:"전달 시도 시작" ~en:"Dispatch started", run.dispatch_started_at;
        dispatch_label say run.dispatch, run.dispatch_finished_at ]
      @ evidence
    in
    let rows =
      List.filter_map (fun (label, at) -> Option.map (fun at -> at, label) at) events
      |> List.stable_sort (fun (left, _) (right, _) -> Float.compare left right)
      |> List.map (fun (at, label) -> Normal, "│ " ^ time at ^ "  " ^ label)
    in
    let reason = Option.bind run.reaction (fun reaction -> reaction.reason) in
    rows
    @ (match run.dispatch with
       | Wake_failed (Some error) -> [ Failure, error ]
       | Wake_failed None | Wake_never | Wake_running | Wake_succeeded -> [])
    @ Option.fold ~none:[] ~some:(fun reason -> [ Muted, reason ]) reason
  in
  let latest = Option.bind row.observation (fun o -> o.last_run) in
  let history_rows =
    match history with
    | Some h ->
        let bound =
          match h.retention with
          | Some count ->
              Printf.sprintf " · %s %d" (say ~ko:"종료 회차 보존 상한" ~en:"Terminal retention limit") count
          | None -> ""
        in
        let run_rows runs = List.concat_map (fun run -> (Muted, "") :: timeline run) runs in
        let count = List.length h.runs + List.length h.prior_runs in
        [ Heading, Printf.sprintf "%s (%d)%s" (say ~ko:"회차 원장" ~en:"Run ledger") count bound ]
        @ run_rows h.runs
        @ (match h.prior_runs with
           | [] -> []
           | runs -> (Heading, say ~ko:"이전 설정의 회차" ~en:"Runs from earlier definitions") :: run_rows runs)
    | None ->
        [ Heading, say ~ko:"최근 회차" ~en:"Latest run" ]
        @ Option.fold ~none:[ Muted, dispatch_label say Wake_never ] ~some:timeline latest
  in
  let status =
    match observed with
    | Some (Observed.Failed unresolved)
    | Some (Observed.Value { reading = Observed.Read_failed unresolved; _ }) ->
        [ Failure, (say ~ko:"회차 원장 조회 실패" ~en:"Run ledger read failed") ^ " · " ^ unresolved.reason ]
    | Some (Observed.Loading _ | Observed.Value { reading = Observed.Reading _; _ }) ->
        [ Muted, say ~ko:"회차 원장 읽는 중…" ~en:"Reading run ledger…" ]
    | Some (Observed.Value { freshness = Stale; reading = Idle; _ }) ->
        [ Muted, say ~ko:"마지막 확인 기록" ~en:"Last observed record" ]
    | Some (Observed.Absent | Observed.Unreported | Observed.Value { freshness = Fresh; reading = Idle; _ })
    | None -> []
  in
  let payload =
    if show_history then []
    else
      match Option.bind row.observation (fun o -> o.payload_text) with
      | Some (Schedule_prompt text) ->
          [ Muted, ""; Heading, say ~ko:"예약 프롬프트" ~en:"Scheduled prompt"; Normal, text ]
      | Some (Schedule_action action) ->
          [ Muted, ""; Heading, say ~ko:"예약 Lane 작업" ~en:"Scheduled Lane action"; Normal, action ]
      | None -> Option.fold ~none:[] ~some:(fun summary -> [ Normal, summary ]) row.payload_summary
  in
  metadata @ [ Muted, "" ] @ status @ history_rows @ payload
  |> List.concat_map (fun (tone, text) ->
        String.split_on_char '\n' text
        |> List.concat_map (fun part ->
             let clean = Grapheme.sanitize_controls part in
             if String.equal clean "" then [ tone, "" ]
             else Grapheme.wrap_line ~width clean |> List.map (fun line -> tone, line)))
