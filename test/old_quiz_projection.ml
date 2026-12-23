[@@@warning "-a"]
module Operator_quiz_event = Operator_quiz.Event
module Operator_quiz_parts = Operator_quiz.Parts
module Operator_quiz_row = Operator_quiz.Row
module Operator_quiz_session = Old_quiz_session
module Operator_quiz_grading = Old_quiz_grading
module Operator_quiz_rows = Old_quiz_rows
module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Row = Operator_quiz_row
module Rows = Operator_quiz_rows
module Session = Operator_quiz_session
open Operator_quiz_parts

type error = Addon_records.Errors.log_error

let ( let* ) = Result.bind

let rec first_ok test = function
  | [] -> Ok None
  | item :: rest -> let* found = test item in if found then Ok (Some item) else first_ok test rest

let recovered (item : Grading.item) zone =
  let graded = List.filter (fun (attempt : Grading.attempt) -> Rows.graded attempt.verdict) item.attempts in
  let rec from = function
    | [] -> Ok None
    | (miss : Grading.attempt) :: later when Grading.is_miss miss.verdict ->
      let* day = Row.local_day miss.answered_at zone in
      let* next = first_ok (fun (attempt : Grading.attempt) ->
          Result.map (fun other -> other > day) (Row.local_day attempt.answered_at zone)) later in
      (match next with
       | Some next -> Ok (Some (Grading.equal_verdict next.verdict Grading.Correct))
       | None -> from later)
    | _ :: later -> from later in
  from graded

(* Each answered session with its answer, oldest answer first. *)
let answered_sessions sessions =
  List.filter_map (fun session -> Option.map (fun answer -> (session, answer)) (Session.answer session)) sessions
  |> List.stable_sort (fun (_, (left : Event.Answer_received.t)) (_, (right : Event.Answer_received.t)) ->
         Float.compare left.answered_at right.answered_at)

let verdict_counts verdicts =
  let count wanted = List.length (List.filter (Grading.equal_verdict wanted) verdicts) in
  (count Grading.Correct, count Grading.Incorrect, count Grading.Skipped)

type window = Day | Week | Month | All_time

let window_name = function
  | Day -> "day", Some 1, "성적표 — 마지막 응답 날"
  | Week -> "7d", Some 7, "성적표 — 최근 7일"
  | Month -> "30d", Some 30, "성적표 — 최근 30일"
  | All_time -> "all", None, "성적표 — 전체"

let scorecard_rows sessions zone =
  let* attempts = Masc_result_list.map (fun ((session : Session.t), (answer : Event.Answer_received.t)) ->
      let* verdicts = Rows.verdicts session answer in
      Ok (List.map (fun (posed, _, verdict) -> (posed, verdict, answer.answered_at)) verdicts))
      (answered_sessions sessions) in
  match List.concat attempts with
  | [] -> Ok []
  | ((_, _, first) :: rest) as attempts ->
    let reference = Rows.python_max first (List.map (fun (_, _, at) -> at) rest) in
    let* anchor = Row.local_day reference zone in
    Masc_result_list.map (fun window ->
      let name, days, title = window_name window in
      let* inside = Masc_result_list.map (fun (posed, verdict, at) ->
          if not (Rows.graded verdict) then Ok None
          else match days with
            | None -> Ok (Some (posed, verdict))
            | Some days ->
              (* Python computed the start for each graded attempt, so a
                 window with none never reaches a start before year 1. *)
              let* start = Row.days_before anchor (days - 1) in
              let* day = Row.local_day at zone in
              Ok (if start <= day && day <= anchor then Some (posed, verdict) else None)) attempts in
      let inside = List.filter_map Fun.id inside in
      let correct, incorrect, skipped = verdict_counts (List.map snd inside) in
      let misses = List.fold_left (fun misses ((posed : Event.Posed.t), verdict) ->
          if not (Grading.is_miss verdict) then misses
          else match List.assoc_opt posed.topic misses with
            | Some count -> (posed.topic, count + 1) :: List.remove_assoc posed.topic misses
            | None -> (posed.topic, 1) :: misses) [] inside in
      let by_misses (topic, count) (other, other_count) =
        match Int.compare other_count count with 0 -> String.compare topic other | order -> order in
      let miss_topics = List.filteri (fun index _ -> index < 3) (List.sort by_misses misses) in
      let fields =
        [ "window", `String name; "days", (match days with Some days -> `Int days | None -> `Null);
          "anchor_local_date", `String (Row.iso_date anchor); "graded", `Int (List.length inside);
          "correct", `Int correct; "incorrect", `Int incorrect; "skipped", `Int skipped;
          "score", Row.fraction correct (List.length inside);
          "miss_topics", `List (List.map (fun (topic, count) ->
              `Assoc [ "topic", `String topic; "misses", `Int count ]) miss_topics) ] in
      Ok (Row.make Row.Scorecard name title reference fields)) [ Day; Week; Month; All_time ]

(* The response Python's next() finds: the first answer that names the
   question. [verdicts] found the last, so there is one. *)
let first_response (answer : Event.Answer_received.t) question_id ~last =
  Option.value ~default:last (List.find_map (fun (given : Answer.t) ->
    if String.equal given.question_id question_id then Some given.response else None) answer.answers)

let review_rows sessions (items : Grading.item list) =
  (* A void judgment is not an attempt, so its pose must not be the note's
     question: the note carries the last pose that counted. *)
  let* poses = Masc_result_list.map (fun ((session : Session.t), (answer : Event.Answer_received.t)) ->
      let* verdicts = Rows.verdicts session answer in
      Ok (List.filter_map (fun ((posed : Event.Posed.t), response, verdict) ->
          match verdict with
          | Grading.Void -> None
          | Grading.Correct | Grading.Incorrect | Grading.Skipped | Grading.Awaiting_judgment ->
            Some (posed.item_id, (session, answer, posed, response))) verdicts)) (answered_sessions sessions) in
  (* Python's dict: a later pose of an item replaces the one before. *)
  let last_pose = Hashtbl.create 64 in
  List.iter (List.iter (fun (item_id, pose) -> Hashtbl.replace last_pose item_id pose)) poses;
  Ok (List.filter_map (fun (item : Grading.item) ->
    match List.rev item.attempts, Hashtbl.find_opt last_pose item.item_id with
    | (latest : Grading.attempt) :: _, Some (session, answer, posed, response) when Grading.is_miss latest.verdict ->
      let judgments = Session.judgments_of session posed.question_id in
      let misses = List.filter_map (fun (attempt : Grading.attempt) ->
          if Grading.is_miss attempt.verdict then Some attempt.answered_at else None) item.attempts in
      let last_miss = match misses with first :: rest -> Rows.python_max first rest | [] -> latest.answered_at in
      let response = first_response answer posed.question_id ~last:response in
      let fields =
        [ "item_id", `String item.item_id; "topic", `String item.topic;
          "latest", `String (Grading.verdict_name latest.verdict);
          "correct_streak", `Int (Grading.correct_streak item); "attempts", `Int (List.length item.attempts);
          "last_miss_at", `Float last_miss; "question", `Assoc posed.question;
          "response", Response.to_json response; "key", Key.to_json posed.key;
          "by", `String (match judgments with _ :: _ -> "judgment" | [] -> "key");
          "judgments", Rows.judgments_json judgments; "sources", Rows.sources item.sources ] in
      Some (Row.make ~kind:Row.Event ~evidence:(Row.retained item.sources) Row.Review item.item_id
              ("오답 노트 — " ^ item.topic) answer.answered_at fields)
    | _ :: _, (Some _ | None) | [], (Some _ | None) -> None) items)

let sum = List.fold_left ( + ) 0

let measures_row sessions (items : Grading.item list) zone observed_at evidence =
  let* recoveries = Masc_result_list.map (fun item -> recovered item zone) items in
  let recoveries = List.filter_map Fun.id recoveries in
  let* states = Masc_result_list.map Rows.attempt_states sessions in
  let verdicts = List.concat_map (List.filter_map (function
      | _, Rows.Verdict verdict -> Some verdict
      | _, Rows.Open -> None)) states in
  let graded = List.length (List.filter Rows.graded verdicts) in
  let correct = List.length (List.filter (Grading.equal_verdict Grading.Correct) verdicts) in
  let* changed = Masc_result_list.map (fun (session : Session.t) ->
      match session.state with
      | Session.Answered answer ->
        let* changes = Masc_result_list.map (fun ((posed : Event.Posed.t), (given : Answer.t)) ->
            Grading.changed_verdicts posed given.response (Session.judgments_of session posed.question_id))
            (List.concat_map (fun (posed : Event.Posed.t) ->
                 List.filter_map (fun (given : Answer.t) ->
                   if String.equal given.question_id posed.question_id then Some (posed, given) else None)
                   answer.answers) session.posed) in
        Ok (sum changes)
      | Session.Writing | Session.Asked | Session.Failed _ | Session.Superseded _ -> Ok 0) sessions in
  let posed = sum (List.map (fun (session : Session.t) -> List.length session.posed) sessions) in
  (* Each failure kind with its count, in the order first seen. *)
  let failures = List.fold_left (fun failures session ->
      match Session.failure session with
      | None -> failures
      | Some failure ->
        let kind = Failure.kind_name failure in
        if List.mem_assoc kind failures then List.map (fun (name, count) ->
            if String.equal name kind then (name, count + 1) else (name, count)) failures
        else failures @ [ (kind, 1) ]) [] sessions in
  let refused = Option.value ~default:0 (List.assoc_opt "author_input_refused" failures) in
  let fields =
    [ "recovery", Row.fraction (List.length (List.filter Fun.id recoveries)) (List.length recoveries);
      "participation", Row.fraction graded posed; "score", Row.fraction correct graded;
      "changed_grades", Row.fraction (sum changed) graded;
      "rejected_drafts", `Int (sum (List.map (fun (session : Session.t) -> List.length session.rejected) sessions));
      "failed_sessions", `Assoc (List.map (fun (kind, count) -> kind, `Int count) failures);
      "author_refusals", `Int (sum (List.map (fun (session : Session.t) ->
          max (List.length session.requests - 1) 0) sessions) + refused);
      "posed_never_answered", `Int (sum (List.map (fun (session : Session.t) ->
          match session.state with
          | Session.Failed _ -> List.length session.posed
          | Session.Writing | Session.Asked | Session.Answered _ | Session.Superseded _ -> 0) sessions));
      "sessions", `Int (List.length sessions) ] in
  Ok (Row.make ~evidence Row.Measures "measures" "퀴즈 측정값" observed_at fields)

type export = { id : string; mime_type : string; data_base64 : string }
type output = { rows : Row.t list; export : export option }

let export_to_json export =
  `Assoc [ "id", `String export.id; "mime_type", `String export.mime_type; "data_base64", `String export.data_base64 ]

let output_to_json output =
  let artifacts = match output.export with
    | Some export -> [ "artifacts", `List [ export_to_json export ] ]
    | None -> [] in
  `Assoc ([ "rows", `List (List.map Row.to_json output.rows); "coverage", `List [] ] @ artifacts)

let observation ?scopes ?grade_delivery ~zone ~now ?export sessions =
  (* Items and topics come from answered sessions only: a question still
     open must not show its sources, because a citation can give the answer
     away. An item asked again keeps the sources its earlier answers revealed. *)
  let revealed = List.filter (fun session -> Option.is_some (Session.answer session)) sessions in
  let* items = Grading.items revealed in
  let session_row (session : Session.t) =
    let scope = match scopes with
      | None -> session.history_scope
      | Some lookup -> lookup session.session_id in
    Rows.session_row session scope in
  let* session_rows = Masc_result_list.map session_row sessions in
  let* question_rows = Masc_result_list.map (Rows.question_rows ?grade_delivery) sessions in
  let topic_rows = Rows.topic_rows items in
  let item_rows = List.map Rows.item_row items in
  let* scorecard = scorecard_rows sessions zone in
  let* review = review_rows sessions items in
  let rows = session_rows @ List.concat question_rows @ topic_rows @ item_rows @ scorecard @ review in
  (* Without an export the row times come from the log, so an observation
     with nothing new gives the same rows. *)
  let observed_at = match export, rows with
    | Some _, _ | None, [] -> now
    | None, (first : Row.t) :: rest ->
      Rows.python_max first.observed_at (List.map (fun (row : Row.t) -> row.observed_at) rest) in
  let evidence = match export with Some export -> [ Row.Artifact export.id ] | None -> [] in
  let* measures = measures_row sessions items zone observed_at evidence in
  Ok { rows = rows @ [ measures ]; export }

let rec last = function [] -> None | [ only ] -> Some only | _ :: rest -> last rest
let needs_grade grading response =
  match last grading with
  | Some (Event.Grade_failed _) -> true
  | Some (Event.Grade_requested _ | Event.Judged _ | Event.Disputed _) -> false
  | None -> (match response with Response.Wrote _ -> true | Response.Chose _ | Response.Skipped -> false)

