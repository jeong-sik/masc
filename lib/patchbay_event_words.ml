(* What a routed event tells a Keeper (stages RFC §7.7). A Keeper works on
   Tasks and Goals and does not need the patch that routed the event, so the
   text names the Work, what happened to it and who did it. It names no
   cable, jack, module address, event id or digest. A Task or Goal change
   says what changed. Any other event says what happened and asks the Keeper
   to look for work. Every wake reads the same sentence.

   A signed webhook is the one event whose id is in the text: the Keeper
   reads the delivery's body by that id and has no other place to learn it. *)
type keeper_note =
  | Work_changed of { work : string; change : string }
  | Event_seen of { what : string }
  | Scheduled_work of { occurrence_id : string; message : string }

let ref_id kind (refs : Patchbay_first_class.payload_ref list) =
  List.find_map
    (fun (r : Patchbay_first_class.payload_ref) ->
      if Patchbay_first_class.equal_payload_ref_kind r.kind kind then Some r.id
      else None)
    refs

(* The Work an event is about: the Task or Goal a ref names, else the
   event's subject as it is. *)
let named_task ~refs ~subject =
  match ref_id Patchbay_first_class.Task_ref refs with
  | Some id -> "Task " ^ id
  | None -> subject

let named_goal ~refs ~subject =
  match ref_id Patchbay_first_class.Goal_ref refs with
  | Some id -> "Goal " ^ id
  | None -> subject

let named_work ~refs ~subject =
  match
    ( ref_id Patchbay_first_class.Task_ref refs,
      ref_id Patchbay_first_class.Goal_ref refs )
  with
  | Some id, (Some _ | None) -> "Task " ^ id
  | None, Some id -> "Goal " ^ id
  | None, None -> subject

let task_transition_change = function
  | Patchbay_signal.Task_claimed -> "was claimed"
  | Patchbay_signal.Task_started -> "was started"
  | Patchbay_signal.Task_done -> "was marked done"
  | Patchbay_signal.Task_cancelled -> "was cancelled"
  | Patchbay_signal.Task_released -> "was released back to todo"

let verdict_change = function
  | Patchbay_signal.Verdict_approved -> "was approved in verification"
  | Patchbay_signal.Verdict_rejected -> "was rejected in verification"

(* Only a rejection whose flaws did not shrink says so: it is the one that
   also rings [verdict_stopped]. *)
let flaw_progress_words = function
  | Some Patchbay_signal.Flaw_progress.Not_shrinking ->
      ", and its flaws did not shrink"
  | None
  | Some (Patchbay_signal.Flaw_progress.First | Patchbay_signal.Flaw_progress.Shrunk)
    ->
      ""

let goal_phase_words = function
  | Patchbay_signal.Goal_executing -> "executing"
  | Patchbay_signal.Goal_verifying -> "verifying"
  | Patchbay_signal.Goal_awaiting_confirmation -> "awaiting confirmation"
  | Patchbay_signal.Goal_completed -> "completed"
  | Patchbay_signal.Goal_dropped -> "dropped"
  | Patchbay_signal.Goal_paused -> "paused"
  | Patchbay_signal.Goal_blocked -> "blocked"

(* The tool a Keeper reads a signed webhook's body with, by its event id. *)
let webhook_evidence_tool =
  Tool_schemas_misc.misc_tool_name Tool_schemas_misc.Misc_lane_evidence

let keeper_note ~event_id ~(fact : Patchbay_signal.trigger_fact) ~refs ~subject
    ~actor ~verification_id =
  let by = match actor with Some actor -> " by " ^ actor | None -> "" in
  let task ?(suffix = "") change =
    Work_changed { work = named_task ~refs ~subject; change = change ^ by ^ suffix }
  in
  let verification () =
    match verification_id with
    | None -> ""
    | Some id -> Printf.sprintf " (verification_id %s)" id
  in
  let seen what = Event_seen { what } in
  match fact with
  | Patchbay_signal.Task_submitted ->
      task ~suffix:(verification ()) "was submitted for verification"
  | Patchbay_signal.Task_created -> task "was created"
  | Patchbay_signal.Task_transitioned transition ->
      task (task_transition_change transition)
  | Patchbay_signal.Verification_verdict { verdict; producer = _; flaw_progress }
    ->
      task ~suffix:(flaw_progress_words flaw_progress ^ verification ())
        (verdict_change verdict)
  | Patchbay_signal.Goal_phase_changed phase ->
      Work_changed
        {
          work = named_goal ~refs ~subject;
          change = "moved to " ^ goal_phase_words phase ^ by;
        }
  | Patchbay_signal.Goal_measured ->
      Work_changed { work = named_goal ~refs ~subject; change = "has a new measurement" ^ by }
  | Patchbay_signal.Goal_criterion_reviewed ->
      Work_changed
        {
          work = named_goal ~refs ~subject;
          change = "had its criterion reviewed" ^ by;
        }
  | Patchbay_signal.Turn_closed -> seen (subject ^ " finished a turn")
  | Patchbay_signal.Approval { moment; tool_name } ->
      let call =
        match ref_id Patchbay_first_class.Task_ref refs with
        | Some task_id ->
            Printf.sprintf "A %s call%s for Task %s" tool_name by task_id
        | None -> Printf.sprintf "A %s call%s" tool_name by
      in
      seen
        (call
        ^
        match moment with
        | Patchbay_signal.Approval_requested -> " is waiting for approval"
        | Patchbay_signal.Approval_approved -> " was approved"
        | Patchbay_signal.Approval_rejected -> " was rejected")
  | Patchbay_signal.Tool_called { tool_name } ->
      seen (Printf.sprintf "A %s call%s started" tool_name by)
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      seen (Printf.sprintf "A %s call%s succeeded" tool_name by)
  | Patchbay_signal.Tool_failed { tool_name } ->
      seen (Printf.sprintf "A %s call%s failed" tool_name by)
  | Patchbay_signal.Addon_output_committed { output_id } ->
      if Lane_webhook_ingress_store.is_event_id event_id then
        seen
          (Printf.sprintf
             "Add-on output %s received a webhook. %s with webhook_event_id \
              %s reads it"
             output_id webhook_evidence_tool event_id)
      else seen (Printf.sprintf "Add-on output %s was updated" output_id)
  | Patchbay_signal.Addon_exact_requested { output_id } ->
      seen (Printf.sprintf "An add-on asked for an answer to %s" output_id)
  | Patchbay_signal.Addon_action_completed { action_id } ->
      seen
        (Printf.sprintf "Add-on action %s finished for %s" action_id
           (named_work ~refs ~subject))
  | Patchbay_signal.Schedule_tick { message; keeper_name = _ } ->
      Scheduled_work { occurrence_id = subject; message }
  | Patchbay_signal.Group_all_idle ->
      seen (Printf.sprintf "Every Keeper in group %s is idle" subject)
  | Patchbay_signal.Board_post_published ->
      seen (Printf.sprintf "Board post %s was published%s" subject by)
  | Patchbay_signal.Board_comment_published ->
      seen (Printf.sprintf "A comment was added to Board post %s%s" subject by)
  | Patchbay_signal.Board_upvoted ->
      seen (Printf.sprintf "Board post %s was upvoted%s" subject by)
  | Patchbay_signal.Panel_settled ->
      seen
        (Printf.sprintf "A deliberation about %s settled"
           (named_work ~refs ~subject))
  | Patchbay_signal.Panel_degraded ->
      seen
        (Printf.sprintf "A deliberation about %s ended without a confirmed answer"
           (named_work ~refs ~subject))
  | Patchbay_signal.Walk_ended ending -> (
      let work = named_work ~refs ~subject in
      match ending with
      | Patchbay_signal.Walk_answered ->
          seen (Printf.sprintf "A walk about %s answered" work)
      | Patchbay_signal.Walk_blocked reason ->
          seen
            (Printf.sprintf
               "A walk about %s ended without an answer: its reviewer blocked \
                the draft (%s)"
               work
               (Patch_walk_names.block_reason_name reason))
      | Patchbay_signal.Walk_failed failure ->
          seen
            (Printf.sprintf "A walk about %s ended without an answer: it failed (%s)"
               work
               (Patch_walk_names.failure_name failure)))
  | Patchbay_signal.Check_ended { check; ending } ->
      let started =
        match actor with
        | Some keeper -> Printf.sprintf ", started by %s," keeper
        | None -> ""
      in
      seen
        (Printf.sprintf "Check %s on %s%s %s"
           (Patchbay_first_class.slug_to_string check)
           (named_task ~refs ~subject) started
           (Keeper_check_ending.Event.text ending))
  | Patchbay_signal.Connector_message _ ->
      seen "A connector user's message opened a turn"
  | Patchbay_signal.Connector_answer _ ->
      seen "A turn's answer was about to go to a connector user"
  | Patchbay_signal.Owner_mentioned _ ->
      seen "A post in a channel called this Keeper's owner"
  | Patchbay_signal.Tool_input { tool_name; does = _ } ->
      seen (Printf.sprintf "A %s call waited for its judgment" tool_name)

(* What happened, in one sentence. *)
let note_sentence = function
  | Work_changed { work; change } -> work ^ " " ^ change ^ "."
  | Event_seen { what } -> what ^ "."
  | Scheduled_work { occurrence_id; message } ->
      Printf.sprintf "Patchbay schedule occurrence %s is due. %s" occurrence_id
        message

(* A schedule's message says what to do, so nothing is added to it. *)
let keeper_note_sentence note =
  match note with
  | Work_changed _ | Scheduled_work _ -> note_sentence note
  | Event_seen _ -> note_sentence note ^ " Check whether there is work for you."

let envelope_note (envelope : Patchbay_signal.trigger_envelope) =
  keeper_note ~event_id:envelope.event_id ~fact:envelope.fact
    ~refs:envelope.refs ~subject:envelope.subject_key ~actor:envelope.actor
    ~verification_id:(Patchbay_signal.verification_id envelope)

let named_task_ko ~refs ~subject =
  match ref_id Patchbay_first_class.Task_ref refs with
  | Some id -> "작업 " ^ id
  | None -> subject

let named_goal_ko ~refs ~subject =
  match ref_id Patchbay_first_class.Goal_ref refs with
  | Some id -> "목표 " ^ id
  | None -> subject

let named_work_ko ~refs ~subject =
  match
    ( ref_id Patchbay_first_class.Task_ref refs,
      ref_id Patchbay_first_class.Goal_ref refs )
  with
  | Some id, (Some _ | None) -> "작업 " ^ id
  | None, Some id -> "목표 " ^ id
  | None, None -> subject

let task_transition_change_ko = function
  | Patchbay_signal.Task_claimed -> "담당 지정됨"
  | Patchbay_signal.Task_started -> "시작됨"
  | Patchbay_signal.Task_done -> "완료됨"
  | Patchbay_signal.Task_cancelled -> "취소됨"
  | Patchbay_signal.Task_released -> "대기로 되돌려짐"

let verdict_change_ko = function
  | Patchbay_signal.Verdict_approved -> "검증 승인됨"
  | Patchbay_signal.Verdict_rejected -> "검증 반려됨"

let flaw_progress_words_ko = function
  | Some Patchbay_signal.Flaw_progress.Not_shrinking -> ", 결함이 줄지 않음"
  | None
  | Some
      (Patchbay_signal.Flaw_progress.First | Patchbay_signal.Flaw_progress.Shrunk)
    ->
      ""

let goal_phase_words_ko = function
  | Patchbay_signal.Goal_executing -> "실행 중"
  | Patchbay_signal.Goal_verifying -> "검증 중"
  | Patchbay_signal.Goal_awaiting_confirmation -> "확인 대기"
  | Patchbay_signal.Goal_completed -> "완료"
  | Patchbay_signal.Goal_dropped -> "중단"
  | Patchbay_signal.Goal_paused -> "일시정지"
  | Patchbay_signal.Goal_blocked -> "차단됨"

let approval_moment_words_ko = function
  | Patchbay_signal.Approval_requested -> "승인 대기 중"
  | Patchbay_signal.Approval_approved -> "승인됨"
  | Patchbay_signal.Approval_rejected -> "거절됨"

let walk_block_reason_ko = function
  | Patch_walk_laws.Private_record -> "비공개 기록 포함"
  | Patch_walk_laws.Another_person -> "다른 사용자 정보 포함"
  | Patch_walk_laws.Secret -> "시크릿 포함"
  | Patch_walk_laws.Internal_id -> "내부 식별자 포함"
  | Patch_walk_laws.Off_instructions -> "지시 범위 이탈"

let walk_failure_ko = function
  | Patch_walk_laws.Runtime_refused -> "실행 환경 거절"
  | Patch_walk_laws.Walk_error -> "실행 오류"
  | Patch_walk_laws.Review_runtime_refused -> "검토 실행 환경 거절"
  | Patch_walk_laws.Review_error -> "검토 오류"
  | Patch_walk_laws.Review_no_verdict -> "검토 판정 누락"
  | Patch_walk_laws.Review_many_verdicts -> "검토 판정 중복"
  | Patch_walk_laws.Input_too_large
      (Patch_walk_laws.Size_context_overflow | Patch_walk_laws.Size_body_refused) ->
      "입력 크기 초과"
  | Patch_walk_laws.Provider_held _ -> "모델 제공자가 밝힌 시각까지 대기"
  | Patch_walk_laws.Model_stopped Patch_walk_laws.Stop_output_limit -> "모델 출력 한도 도달"
  | Patch_walk_laws.Model_stopped Patch_walk_laws.Stop_withheld -> "모델 제공자가 답변을 거절하거나 걸러냄"
  | Patch_walk_laws.Model_stopped Patch_walk_laws.Stop_repeating -> "모델 출력이 반복되어 중단"

let check_ending_event_ko (ending : Keeper_check_ending.Event.t) =
  let steps_text steps =
    String.concat ", " (Keeper_check_ending.step_names steps)
  in
  match ending with
  | Keeper_check_ending.Event.Passed -> "통과"
  | Keeper_check_ending.Event.Failed
      { steps; progress = Keeper_check_ending.First } ->
      Printf.sprintf "실패 (%s)" (steps_text steps)
  | Keeper_check_ending.Event.Failed
      { steps; progress = Keeper_check_ending.Shrunk } ->
      Printf.sprintf "실패 (%s, 직전 실패 일부만 남음)" (steps_text steps)
  | Keeper_check_ending.Event.Failed
      { steps; progress = Keeper_check_ending.Unread } ->
      Printf.sprintf "실패 (%s, 이전 기록 확인 불가)" (steps_text steps)
  | Keeper_check_ending.Event.Stopped_by_check ->
      "중단됨 (수정으로 해결되지 않는 사유)"
  | Keeper_check_ending.Event.Not_shrinking { previous; current } ->
      Printf.sprintf "중단됨 (실패 단계가 줄지 않음: %s → %s)"
        (steps_text previous) (steps_text current)
  | Keeper_check_ending.Event.No_verdict -> "판정 없이 종료"
  | Keeper_check_ending.Event.Timed_out { limit_sec } ->
      Printf.sprintf "제한 시간 %d초 초과로 판정 없이 종료" limit_sec

let operator_note_sentence_ko (envelope : Patchbay_signal.trigger_envelope) =
  let event_id = envelope.event_id in
  let refs = envelope.refs in
  let subject = envelope.subject_key in
  let actor = envelope.actor in
  let by = match actor with Some actor -> " (" ^ actor ^ ")" | None -> "" in
  match envelope.fact with
  | Patchbay_signal.Task_submitted ->
      Printf.sprintf "%s 검증 제출됨%s." (named_task_ko ~refs ~subject) by
  | Patchbay_signal.Task_created ->
      Printf.sprintf "%s 생성됨%s." (named_task_ko ~refs ~subject) by
  | Patchbay_signal.Task_transitioned transition ->
      Printf.sprintf "%s %s%s." (named_task_ko ~refs ~subject)
        (task_transition_change_ko transition) by
  | Patchbay_signal.Verification_verdict { verdict; producer = _; flaw_progress }
    ->
      Printf.sprintf "%s %s%s%s." (named_task_ko ~refs ~subject)
        (verdict_change_ko verdict) by
        (flaw_progress_words_ko flaw_progress)
  | Patchbay_signal.Goal_phase_changed phase ->
      Printf.sprintf "%s 상태 변경: %s%s." (named_goal_ko ~refs ~subject)
        (goal_phase_words_ko phase) by
  | Patchbay_signal.Goal_measured ->
      Printf.sprintf "%s 측정 기록 변경%s." (named_goal_ko ~refs ~subject) by
  | Patchbay_signal.Goal_criterion_reviewed ->
      Printf.sprintf "%s 성공 조건 심사됨%s." (named_goal_ko ~refs ~subject) by
  | Patchbay_signal.Turn_closed -> Printf.sprintf "%s 턴 종료." subject
  | Patchbay_signal.Approval { moment; tool_name } ->
      let call =
        match ref_id Patchbay_first_class.Task_ref refs with
        | Some task_id -> Printf.sprintf "작업 %s의 %s 호출%s" task_id tool_name by
        | None -> Printf.sprintf "%s 호출%s" tool_name by
      in
      Printf.sprintf "%s %s." call (approval_moment_words_ko moment)
  | Patchbay_signal.Tool_called { tool_name } ->
      Printf.sprintf "%s 호출 시작%s." tool_name by
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      Printf.sprintf "%s 호출 성공%s." tool_name by
  | Patchbay_signal.Tool_failed { tool_name } ->
      Printf.sprintf "%s 호출 실패%s." tool_name by
  | Patchbay_signal.Addon_output_committed { output_id } ->
      if Lane_webhook_ingress_store.is_event_id event_id then
        Printf.sprintf "Add-on 출력 %s 웹훅 수신 (%s, 조회 도구: %s)."
          output_id event_id webhook_evidence_tool
      else Printf.sprintf "Add-on 출력 %s 갱신됨." output_id
  | Patchbay_signal.Addon_exact_requested { output_id } ->
      Printf.sprintf "Add-on이 %s 답을 요청함." output_id
  | Patchbay_signal.Addon_action_completed { action_id } ->
      Printf.sprintf "%s의 Add-on 동작 %s 완료."
        (named_work_ko ~refs ~subject) action_id
  | Patchbay_signal.Schedule_tick { message; keeper_name = _ } ->
      if String.trim message = "" then
        Printf.sprintf "예약 %s 실행 예정." subject
      else Printf.sprintf "예약 %s 실행 예정. %s" subject message
  | Patchbay_signal.Group_all_idle ->
      Printf.sprintf "그룹 %s 전체 유휴." subject
  | Patchbay_signal.Board_post_published ->
      Printf.sprintf "게시글 %s 등록됨%s." subject by
  | Patchbay_signal.Board_comment_published ->
      Printf.sprintf "게시글 %s에 댓글 등록됨%s." subject by
  | Patchbay_signal.Board_upvoted ->
      Printf.sprintf "게시글 %s 추천됨%s." subject by
  | Patchbay_signal.Panel_settled ->
      Printf.sprintf "%s 심의 완료." (named_work_ko ~refs ~subject)
  | Patchbay_signal.Panel_degraded ->
      Printf.sprintf "%s 심의 종료. 최종 답변 미확인." (named_work_ko ~refs ~subject)
  | Patchbay_signal.Walk_ended ending -> (
      let work = named_work_ko ~refs ~subject in
      match ending with
      | Patchbay_signal.Walk_answered -> Printf.sprintf "%s 워크 답변 도착." work
      | Patchbay_signal.Walk_blocked reason ->
          Printf.sprintf "%s 워크 답변 없이 종료 (검토 차단: %s)." work
            (walk_block_reason_ko reason)
      | Patchbay_signal.Walk_failed failure ->
          Printf.sprintf "%s 워크 답변 없이 종료 (실패: %s)." work
            (walk_failure_ko failure))
  | Patchbay_signal.Check_ended { check; ending } ->
      let started =
        match actor with
        | Some keeper -> Printf.sprintf " (실행: %s)" keeper
        | None -> ""
      in
      Printf.sprintf "%s의 검사 %s%s: %s."
        (named_task_ko ~refs ~subject)
        (Patchbay_first_class.slug_to_string check)
        started
        (check_ending_event_ko ending)
  | Patchbay_signal.Connector_message _ -> "채널 요청으로 턴을 시작했습니다."
  | Patchbay_signal.Connector_answer _ -> "채널에 보낼 답변이 준비되었습니다."
  | Patchbay_signal.Owner_mentioned _ -> "채널 글에서 이 Keeper의 주인을 호출했습니다."
  | Patchbay_signal.Tool_input { tool_name; does = _ } ->
      Printf.sprintf "%s 호출이 심판의 판정을 기다렸습니다." tool_name
