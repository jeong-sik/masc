open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_term
open Masc_tui_ui

type line = Heading | Prompt | Text | Caption | Status of Theme.status_token
type t = {
  title : string;
  badge : string option;
  hint : string;
  content : Rect.t;
  visible : (line * string) list;
  max_scroll : int;
  offset : int;
}

let modal_rect ~(rect : Rect.t) =
  let max_w = Int.max 0 (rect.w - 2) in
  let max_h = Int.max 0 (rect.h - 2) in
  let desired_w = Int.max 66 (rect.w * 3 / 4) in
  let w = Int.min max_w (Int.min 96 desired_w) in
  let desired_h = Int.max 16 (rect.h - 4) in
  let h = Int.min max_h (Int.min 32 desired_h) in
  Rect.centered ~outer:rect ~w ~h

let say lang ko en = Say.resolve lang (Say.make ~ko ~en)

let fraction (value : Wire_study.fraction) =
  if value.d = 0 then "—"
  else Printf.sprintf "%d/%d" value.n value.d

let summary lang (stats : Wire_study.measures) =
  let pair label value = label ^ " " ^ fraction value in
  String.concat "   ·   "
    [ pair (say lang "누적 정답" "Correct") stats.score;
      pair (say lang "참여" "Participation") stats.participation;
      pair (say lang "다른 날 다시 맞힘" "Recovered later") stats.recovery ]

let grade lang = function
  | Wire_study.Correct -> Status Theme.Status_ok, say lang "✓ 정답" "✓ Correct"
  | Incorrect -> Status Theme.Status_attention, say lang "× 오답" "× Incorrect"
  | Skipped -> Caption, say lang "건너뜀" "Skipped"
  | Awaiting_judgment -> Status Theme.Status_ai, say lang "채점 대기" "Awaiting grade"
  | Void -> Caption, say lang "무효" "Voided"

let grade_wait lang (reason : Wire_study_wait.reason) =
  let say = say lang in
  let waiting message = [Status Theme.Status_attention, message] in
  let held message = function
    | None -> waiting message
    | Some at -> waiting message @ [Caption, say "재시도 가능   " "Retry possible at   " ^ at] in
  match reason with
  | Provider_unavailable { limited; authentication; denied } ->
      let codes =
        [limited, say "한도 초과(HTTP 429)" "Rate limited (HTTP 429)";
         authentication, say "인증 필요(HTTP 401)" "Authentication required (HTTP 401)";
         denied, say "접근 거절(HTTP 403)" "Access denied (HTTP 403)"]
        |> List.filter_map (fun (observed, label) -> if observed then Some label else None) in
      let label = match codes with
        | [] -> say "채점 모델 연결 대기" "Waiting for the grading provider"
        | _ -> say "채점 모델 응답   " "Grading provider   " ^ String.concat " · " codes in
      waiting label @ [Caption, say
        "예약된 재시도는 없어요. 모델 연결이 바뀌거나 다른 작업이 끝나면 다시 확인합니다. r은 상태만 갱신해요."
        "No retry is scheduled. The host checks again on a connection change or another job finishing. r only reloads the status."]
  | Model_held at -> held (say "호출 가능한 채점 모델을 기다립니다." "Waiting for a grading model.") at
  | Patch_held at -> held (say "패치가 사용하는 모델을 기다립니다." "Waiting for the patch's model.") at
  | Not_connected -> waiting (say "연결된 채점 모델이나 패치가 없어요." "No grading model or patch is connected.")
  | Disabled -> waiting (say "채점 모델 연결이 꺼져 있어요." "The grading connection is off.")
  | No_slots -> waiting (say "사용할 수 있는 채점 모델이 없어요." "No grading model is available.")
  | Registry_unavailable -> waiting (say "모델 연결 목록을 확인하세요." "Check the model connection list.")
  | Authentication_refused -> waiting (say "채점 모델 계정의 인증을 확인하세요." "Check the grading account credentials.")
  | Configuration_refused -> waiting (say "채점 모델 설정을 확인하세요." "Check the grading model settings.")
  | In_progress -> [Caption, say "기존 채점 요청을 처리하고 있어요." "The grading request is in progress."]
  | Awaiting_patch -> [Caption, say "패치의 채점 결과를 기다립니다." "Waiting for the patch to grade the answer."]
  | Patch_unanswered -> waiting (say "패치에 다시 요청할 때까지 기다립니다." "Waiting to ask the patch again.")
  | Patch_unreadable -> waiting (say "패치 실행 기록을 확인하세요." "Check the patch run history.")
  | Patch_refused -> waiting (say "패치 실행 설정을 확인하세요." "Check the patch run settings.")
  | Patch_unheard cause ->
      waiting (match cause with
        | No_server_fiber | Server_stopping -> say "서버가 준비되기를 기다립니다." "Waiting for the server."
        | Patches_unread -> say "패치 파일을 확인하세요." "Check the patch files."
        | No_walk_took -> say "패치의 Gate와 필터를 확인하세요." "Check the patch gate and filters."
        | Walk_refused -> say "패치 실행을 시작하지 못했어요." "The patch could not start."
        | Pass_raised | Unknown_cause -> say "채점 요청이 패치에 전달되지 않았어요." "The request did not reach the patch.")

let solution lang ~current (card : Wire_study.card) =
  let host_wait reason = match current, reason with
    | true, Some reason -> grade_wait lang reason
    | false, _ | true, None -> [] in
  let say = say lang in
  let response = match card.response with
    | Some choices -> String.concat " · " choices
    | None -> say "건너뜀" "Skipped"
  in
  let note heading = function
    | None -> []
    | Some text -> [Heading, heading; Text, text]
  in
  let explanation = note (say "출제 해설" "Author’s explanation") card.explanation in
  let study_note = match card.study_note with
    | None -> []
    | Some book -> [Heading, say "출제 노트   " "Study note   " ^ book.topic; Text, book.summary]
  in
  let teaching = explanation @ study_note in
  let lesson =
    match card.expected with
    | Wire_study.Withheld -> []
    | Choices labels ->
        (Heading, say "출제 때 정답   " "Original key   " ^ String.concat " · " labels) :: teaching
    | Rubric points ->
        (Heading, say "채점 기준" "Rubric") :: (List.map (fun p -> Text, "• " ^ p) points @ teaching)
  in
  let quote (c : Wire_study.citation) =
    [ Caption, c.source_id ^ "  ·  " ^ c.pin; Text, "“" ^ c.quote ^ "”" ]
  in
  let trouble = match card.grading_problem with
    | None -> []
    | Some (Grade_wait reason) ->
        let regrading = match card.verdict with
          | Awaiting_judgment -> []
          | Correct | Incorrect | Skipped | Void ->
              [Caption, say "재채점 대기 · 이전 판정이 유지됩니다." "Regrading pending. The earlier verdict still stands."] in
        regrading @ host_wait reason
    | Some Grants_changed ->
        [Status Theme.Status_critical, say "출처 권한이 바뀌어 채점 요청을 보내지 않았어요."
             "Source permissions changed. The grading request was withheld."]
    | Some Body_unavailable ->
        [Status Theme.Status_critical, say "보관한 채점 요청을 읽을 수 없어요." "The saved grading request is unreadable."]
    | Some Exceeds_frame ->
        [Status Theme.Status_critical, say "채점 요청이 허용 크기를 넘어요." "The grading request exceeds the frame size."]
    | Some (Grade_failed kind) -> [Status Theme.Status_critical, say "채점 실패   " "Grading failed   " ^ kind]
  in
  [Text, say "내 답   " "Your answer   " ^ response]
  @ trouble
  @ note (say "판정 이유" "Grader’s rationale") card.rationale
  @ lesson
  @ [Caption, ""] @ List.concat_map quote card.sources

let card_lines lang ~current ~hidden (card : Wire_study.card) =
  let heading =
    if hidden then [ Heading, card.topic ]
    else
      let tone, verdict = grade lang card.verdict in
      [ tone, verdict ^ "   ·   " ^ card.topic ]
  in
  let answer =
    if hidden then
      List.map (fun text -> Text, "• " ^ text) card.choices
      @ [ Caption, say lang "답을 먼저 떠올려 보세요." "Try recalling the answer first." ]
    else solution lang ~current card
  in
  heading @ [ Prompt, card.prompt; Caption, "" ] @ answer

let practice_progress lang session review =
  let n = Study_session.completed session and total = List.length review in
  Heading, say lang (Printf.sprintf "연습 %d/%d 완료 · 누적 점수 유지" n total)
                    (Printf.sprintf "%d/%d done · Score unchanged" n total)

let contents lang (session : Study_session.t) (position : Study_session.position option) =
  match session.page with
  | Dormant -> []
  | Loading ->
      let message = match session.request.query with
        | Resolve _ ->
            say lang "답을 기록했어요. 풀이를 기다립니다. 꺼 둔 퀴즈라면 Add-on에서 다시 켜세요."
                "Answer recorded. Waiting for results. If the quiz is off, enable it in Add-ons."
        | Latest | Snapshot _ -> say lang "풀이 기록을 읽고 있어요." "Loading your answers…"
      in
      [Caption, message]
  | Failed reason -> [Status Theme.Status_critical, Say.resolve lang reason]
  | No_answers ->
      [Caption, say lang "켜 둔 퀴즈에 답한 기록이 없어요." "No answers from enabled quizzes yet."]
  | Grades report ->
      let banner =
        match report.measures with
        | Some stats -> Heading, summary lang stats
        | None -> Caption, say lang "통계 대기" "Waiting for scores"
      in
      match position, session.section with
      | None, Round ->
          [Caption, say lang "답을 제출했어요. 풀이가 나오면 여기에 표시해요."
                       "Answer recorded. Results will appear here when published."]
      | None, Review when Study_session.finished session ->
          [practice_progress lang session report.review;
           Status Theme.Status_ok, say lang "이번 연습을 마쳤어요." "Practice complete.";
           Caption, say lang "Enter를 누르면 처음부터 다시 봅니다." "Press Enter to practice again."]
      | None, Review when Option.is_none report.measures ->
          [Caption, say lang "아직 복습 기록을 받지 못했어요." "Waiting for a study observation."]
      | None, Review ->
          [banner; Caption, say lang "복습할 문제가 없어요." "No missed questions to review."]
      | Some pos, Round -> [banner; Caption, ""] @ card_lines lang ~current:(session.read = Idle) ~hidden:false pos.card
      | Some pos, Review ->
          practice_progress lang session report.review
          :: card_lines lang ~current:false ~hidden:(not session.revealed) pos.card

let review_hint lang session position =
  match position with
  | None when Study_session.finished session ->
      say lang "Enter 다시 시작  Tab 풀이" "Enter Restart  Tab Round"
  | None -> say lang "Tab 풀이  r 갱신" "Tab Round  r Reload"
  | Some _ when session.revealed ->
      say lang "Enter 기억났어요  → 한 번 더" "Enter Got it  → Again"
  | Some _ -> say lang "Space 답 보기  → 다음  Tab 풀이" "Space Flip  → Next  Tab Round"

let layout ~modal_rect (m : Model.t) =
  let session = m.runtime.study_session in
  let position = Study_session.current session in
  let lang = m.lang in
  let content = Card.content_rect ~pad_x:1 modal_rect in
  let title, hint =
    match session.section with
    | Study_session.Round ->
        say lang "이번 풀이" "Round", say lang "Tab 복습  ←→ 문제  ↑↓ 읽기  r 갱신"
                                             "Tab Review  ←→ Cards  ↑↓ Scroll  r Reload"
    | Review -> say lang "오답 복습" "Review", review_hint lang session position
  in
  let title =
    match session.request.query with
    | Latest | Resolve _ -> title
    | Snapshot target -> title ^ "  ·  " ^ target.title
  in
  let badge = Option.map (fun (p : Study_session.position) ->
      match session.section with
      | Round -> Printf.sprintf "%d/%d" (p.index + 1) p.count
      | Review -> say lang (Printf.sprintf "남은 %d" p.count) (Printf.sprintf "%d left" p.count))
      position in
  let wrap (kind, text) =
    Chat_secrets.scrub_secrets_in_text text |> String.split_on_char '\n'
    |> List.concat_map (Grapheme.wrap_line ~width:content.w)
    |> List.map (fun line -> kind, line)
  in
  let lines = List.concat_map wrap (contents lang session position) in
  let max_scroll = Int.max 0 (List.length lines - content.h) in
  let offset = Int.min max_scroll session.scroll in
  let visible = List.take content.h (List.drop offset lines) in
  { title; badge; hint; content; visible; max_scroll; offset }

let for_viewport (m : Model.t) =
  let rect = Rect.make ~x:0 ~y:1 ~w:m.viewport.cols ~h:(Int.max 0 (m.viewport.rows - 2)) in
  layout ~modal_rect:(modal_rect ~rect) m
