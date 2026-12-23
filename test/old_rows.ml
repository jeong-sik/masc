[@@@warning "-a"]
module Operator_quiz_event = Operator_quiz.Event
module Operator_quiz_parts = Operator_quiz.Parts
module Operator_quiz_row = Operator_quiz.Row
module Operator_quiz_session = Operator_quiz.Session
module Operator_quiz_grading = struct include Operator_quiz.Grading let equal_verdict (a : verdict) b = a = b end
module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Json = Addon_records.Json
module Laws = Quiz_grade_laws
module Row = Operator_quiz_row
module Session = Operator_quiz_session
module Source = Addon_records.Source
open Operator_quiz_parts

type error = Addon_records.Errors.log_error

let ( let* ) = Result.bind

type attempt_state = Open | Verdict of Grading.verdict

let verdicts (session : Session.t) (answer : Event.Answer_received.t) =
  Masc_result_list.map (fun (posed : Event.Posed.t) ->
    match Grading.response_to answer posed.question_id with
    | None ->
      Error (`Log_error (Printf.sprintf "the answer to ask %s has no response to %s" answer.ask_id posed.question_id))
    | Some response ->
      let* verdict = Grading.verdict session posed response in
      Ok (posed, response, verdict)) session.posed

let attempt_states (session : Session.t) =
  match session.state with
  | Session.Asked -> Ok (List.map (fun posed -> (posed, Open)) session.posed)
  | Session.Answered answer ->
    let* verdicts = verdicts session answer in
    Ok (List.map (fun (posed, _, verdict) -> (posed, Verdict verdict)) verdicts)
  | Session.Writing | Session.Failed _ | Session.Superseded _ -> Ok []

let text_or_null = function Some text -> `String text | None -> `Null
let sources (sources : Source.t list) = `List (List.map Source.to_json sources)

let session_row (session : Session.t) scope =
  let* states = attempt_states session in
  let count wanted =
    List.length (List.filter (fun (_, state) ->
        match state, wanted with
        | Verdict verdict, Verdict want -> Grading.equal_verdict verdict want
        | Open, Open -> true
        | Open, Verdict _ | Verdict _, Open -> false) states) in
  let verdict_count verdict = count (Verdict verdict) in
  let correct = verdict_count Grading.Correct in
  let graded = List.length (List.filter (fun (_, state) ->
      match state with Verdict verdict -> Grading.is_graded verdict | Open -> false) states) in
  let counts = List.map (fun verdict -> Grading.verdict_name verdict, `Int (verdict_count verdict))
      Grading.[ Correct; Incorrect; Skipped; Awaiting_judgment; Void ] @ [ "open", `Int (count Open) ] in
  let answer = Session.answer session in
  let fields =
    [ "session_id", `String session.session_id; "action_request_id", `String session.action_request_id;
      "state", `String (Session.state_name session.state); "opened_at", `Float session.opened_at;
      "questions_requested", `Int session.questions; "posed", `Int (List.length session.posed);
      "counts", `Assoc counts; "score", Row.fraction correct graded;
      "history_scope", text_or_null (Option.map History_scope.to_string scope);
      "rejected_drafts", `List (List.map (fun (rejected : Event.Draft_rejected.t) ->
          `Assoc [ "index", `Int rejected.index; "reason", `String rejected.reason ]) session.rejected);
      "failure", (match Session.failure session with Some failure -> Failure.to_json failure | None -> `Null);
      "superseded_by", text_or_null (Session.superseded_by session);
      "answered_at", (match answer with Some answer -> `Float answer.answered_at | None -> `Null) ] in
  let title = match session.state with
    | Session.Writing -> "작성 중"
    | Session.Asked -> "답을 기다리는 중"
    | Session.Answered _ -> "답함"
    | Session.Failed _ -> "실패"
    | Session.Superseded _ -> "다음 세션으로 대체" in
  let observed_at = match answer with Some answer -> answer.answered_at | None -> session.opened_at in
  Ok (Row.make Row.Sessions session.session_id ("퀴즈 세션 — " ^ title) observed_at fields)

type delivery_issue =
  | Exceeds_frame of { required_bytes : int; max_reply_bytes : int }
  | Body_unavailable

type grade_delivery = Event.Grade_requested.t -> delivery_issue option

let delivery_json = function
  | Exceeds_frame { required_bytes; max_reply_bytes } ->
    `Assoc [ "state", `String "exceeds_frame"; "required_bytes", `Int required_bytes;
             "max_reply_bytes", `Int max_reply_bytes ]
  | Body_unavailable -> `Assoc [ "state", `String "body_unavailable" ]

let grading_state ?grade_delivery session question_id =
  let waiting (requested : Event.Grade_requested.t) =
    let detail = match Option.bind grade_delivery (fun assess -> assess requested) with
      | None -> []
      | Some issue -> [ "delivery", delivery_json issue ] in
    `Assoc (("state", `String "waiting") :: ("request_id", `String requested.request_id) :: detail) in
  let failed (failure : Event.Grade_failed.t) =
    `Assoc [ "state", `String "failed"; "request_id", `String failure.request_id;
             "kind", `String (Grade_failure.to_string failure.kind); "detail", text_or_null failure.detail ] in
  (* The line that a standing names is the one with its request id. *)
  let shown = match Session.standing_of session question_id with
    | Laws.Waits_for _ -> Option.map waiting (Session.outstanding_grade session question_id)
    | Laws.Failed_for request_id ->
      List.find_map (function
        | Event.Grade_failed failure when String.equal failure.request_id request_id -> Some (failed failure)
        | Event.Grade_failed _ | Event.Grade_requested _ | Event.Judged _ | Event.Disputed _ -> None)
        (Session.grading_of session question_id)
    | Laws.Nothing_asked | Laws.Settled | Laws.Only_objected -> None in
  Option.value shown ~default:`Null

let judgments_json (judgments : Event.Judged.t list) =
  `List (List.map (fun (judged : Event.Judged.t) ->
      `Assoc [ "judgment", Judgment.to_json judged.judgment; "rationale", `String judged.rationale;
               "request_id", `String judged.request_id ]) judgments)

(* What Python's f-string shows of the question's header: a string as it
   is, any other value as str() writes it. A question without one is the
   KeyError Python raised. *)
let header (posed : Event.Posed.t) =
  match List.assoc_opt "header" posed.question with
  | Some (`String header) -> Ok header
  | Some ((`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as other) -> Ok (Json.repr other)
  | None -> Error (`Log_error (Printf.sprintf "question %s of ask %s has no header" posed.question_id posed.ask_id))

let question_rows ?grade_delivery (session : Session.t) =
  match session.state with
  | Session.Writing | Session.Asked | Session.Failed _ | Session.Superseded _ -> Ok []
  | Session.Answered answer ->
    let* verdicts = verdicts session answer in
    Masc_result_list.map (fun ((posed : Event.Posed.t), response, verdict) ->
      let judgments = Session.judgments_of session posed.question_id in
      let by = match judgments with
        | _ :: _ -> `String "judgment"
        | [] -> if Grading.is_graded verdict then `String "key" else `Null in
      let fields =
        [ "session_id", `String session.session_id; "ask_id", `String posed.ask_id;
          "question_id", `String posed.question_id; "item_id", `String posed.item_id; "topic", `String posed.topic;
          "question", `Assoc posed.question; "response", Response.to_json response; "key", Key.to_json posed.key;
          "verdict", `String (Grading.verdict_name verdict); "by", by; "judgments", judgments_json judgments;
          "grading", grading_state ?grade_delivery session posed.question_id;
          "disputes", `List (List.map (fun (disputed : Event.Disputed.t) ->
              `Assoc [ "note", `String disputed.note; "action_request_id", `String disputed.action_request_id ])
              (Session.disputes_of session posed.question_id));
          "sources", sources posed.sources ] in
      (* The presentation's dispute row action reads these two values, so a
         row carries them exactly when the flow would take the dispute. *)
      let fields = match Session.dispute_standing session posed.question_id with
        | Session.Disputable _ ->
          fields @ [ "dispute", `Assoc [ "ask_id", `String posed.ask_id; "question_id", `String posed.question_id ] ]
        | Session.Not_answered | Session.Grade_waiting _ -> fields in
      let title = match verdict with
        | Grading.Correct -> "맞음"
        | Grading.Incorrect -> "틀림"
        | Grading.Skipped -> "건너뜀"
        | Grading.Awaiting_judgment -> "채점 대기"
        | Grading.Void -> "무효" in
      let* header = header posed in
      Ok (Row.make ~kind:Row.Event ~evidence:(Row.retained posed.sources) Row.Questions
            (session.session_id ^ "/" ^ posed.question_id) (title ^ " — " ^ header) answer.answered_at fields))
      verdicts

let verdict_or_null = function Some verdict -> `String (Grading.verdict_name verdict) | None -> `Null

let item_row (item : Grading.item) =
  let fields =
    [ "item_id", `String item.item_id; "topic", `String item.topic; "latest", verdict_or_null (Grading.latest item);
      "correct_streak", `Int (Grading.correct_streak item); "open_debt", `Bool (Grading.open_debt item);
      "attempts", `List (List.map (fun (attempt : Grading.attempt) ->
          `Assoc [ "session_id", `String attempt.session_id; "question_id", `String attempt.question_id;
                   "answered_at", `Float attempt.answered_at;
                   "verdict", `String (Grading.verdict_name attempt.verdict) ]) item.attempts);
      "sources", sources item.sources ] in
  let observed_at = match List.rev item.attempts with last :: _ -> last.answered_at | [] -> item.first_posed_at in
  Row.make ~evidence:(Row.retained item.sources) Row.Items item.item_id ("복습 항목 — " ^ item.topic) observed_at fields

(* Python's max over floats, in order: a later value replaces the one kept
   only when it is greater. *)
let python_max (first : float) rest = List.fold_left (fun kept value -> if value > kept then value else kept) first rest

let topic_rows (items : Grading.item list) =
  (* Each topic with its items, in the order first seen: the first item and the rest. *)
  let same_topic (item : Grading.item) ((first : Grading.item), _) = String.equal first.topic item.topic in
  let groups = List.fold_left (fun groups item ->
      if List.exists (same_topic item) groups then
        List.map (fun group -> if same_topic item group then (fst group, snd group @ [ item ]) else group) groups
      else groups @ [ (item, []) ]) [] items in
  List.map (fun ((first : Grading.item), rest) ->
    let topic = first.topic and members = first :: rest in
    let attempts = List.concat_map (fun (item : Grading.item) -> item.attempts) members in
    let misses = List.filter (fun (attempt : Grading.attempt) -> Grading.is_miss attempt.verdict) attempts in
    let debt = List.filter Grading.open_debt members in
    let times = List.map (fun (attempt : Grading.attempt) -> attempt.answered_at) in
    let last_miss = match times misses with latest :: more -> `Float (python_max latest more) | [] -> `Null in
    let fields =
      [ "topic", `String topic; "items", `Int (List.length members); "attempts", `Int (List.length attempts);
        "misses", `Int (List.length misses); "open_debt", `Int (List.length debt); "last_miss_at", last_miss;
        "open_debt_items", `List (List.map (fun (item : Grading.item) ->
            `Assoc [ "item_id", `String item.item_id; "sources", sources item.sources ]) debt) ] in
    let posed_at = List.map (fun (item : Grading.item) -> item.first_posed_at) in
    let observed_at = match times attempts with
      | answered :: more -> python_max answered (more @ posed_at members)
      | [] -> python_max first.first_posed_at (posed_at rest) in
    Row.make Row.Topics topic ("주제 — " ^ topic) observed_at fields) groups
