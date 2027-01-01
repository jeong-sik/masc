module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Laws = Quiz_grade_laws
module Row = Operator_quiz_row
module Rows = Operator_quiz_rows
module Session = Operator_quiz_session
open Operator_quiz_parts

type error = Addon_records.Errors.log_error

open Result.Syntax

(* Days since 1970-01-01, as [Row.local_day] counts them. *)
let not_after (one : int) other = one <= other

let recovered (item : Grading.item) zone =
  let* tries = Masc_result_list.map (fun (attempt : Grading.attempt) ->
      Result.map (fun day -> (day, attempt.verdict)) (Row.local_day attempt.answered_at zone)) item.attempts in
  Ok (Laws.recovered not_after tries)

(* Each answered session with its answer, oldest answer first. *)
let answered_sessions sessions =
  List.filter_map (fun session -> Option.map (fun answer -> (session, answer)) (Session.answer session)) sessions
  |> List.stable_sort (fun (_, (left : Event.Answer_received.t)) (_, (right : Event.Answer_received.t)) ->
         Float.compare left.answered_at right.answered_at)

type window = Day | Week | Month | All_time

let topics_on_a_card = 3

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
    let* answers = Masc_result_list.map (fun ((posed : Event.Posed.t), verdict, at) ->
        Result.map (fun day -> (posed.topic, (day, verdict))) (Row.local_day at zone)) attempts in
    Masc_result_list.map (fun window ->
      let name, days, title = window_name window in
      (* With nothing graded no window is measured, so a log from the first
         days of year 1 still has its rows. *)
      let* start = match days, List.exists (fun (_, (_, verdict)) -> Grading.is_graded verdict) answers with
        | None, (true | false) | Some _, false -> Ok None
        | Some days, true -> Result.map Option.some (Row.days_before anchor (days - 1)) in
      let inside = Laws.scored_in not_after start anchor answers in
      let counts = Laws.tallied (List.map snd inside) in
      let named_before one other = String.compare one other < 0 in
      let miss_topics = Laws.most_missed String.equal named_before topics_on_a_card inside in
      let fields =
        [ "window", `String name; "days", (match days with Some days -> `Int days | None -> `Null);
          "anchor_local_date", `String (Row.iso_date anchor); "graded", `Int (Laws.in_the_score counts);
          "correct", `Int counts.right_ones; "incorrect", `Int counts.wrong_ones; "skipped", `Int counts.left_out_ones;
          "score", Row.fraction counts.right_ones (Laws.in_the_score counts);
          "miss_topics", `List (List.map (fun (topic, count) ->
              `Assoc [ "topic", `String topic; "misses", `Int count ]) miss_topics) ] in
      Ok (Row.make Row.Scorecard name title reference fields)) [ Day; Week; Month; All_time ]

let review_rows sessions (items : Grading.item list) =
  (* A void judgment is not an attempt, so its pose must not be the note's
     question: the note carries the last pose that counted. *)
  let* poses = Masc_result_list.map (fun ((session : Session.t), (answer : Event.Answer_received.t)) ->
      let* verdicts = Rows.verdicts session answer in
      Ok (List.filter_map (fun ((posed : Event.Posed.t), response, verdict) ->
          if Quiz_grade_laws.is_a_try verdict then Some (posed.item_id, (session, answer, posed, response))
          else None) verdicts)) (answered_sessions sessions) in
  (* Python's dict: a later pose of an item replaces the one before. *)
  let last_pose = Hashtbl.create 64 in
  List.iter (List.iter (fun (item_id, pose) -> Hashtbl.replace last_pose item_id pose)) poses;
  Ok (List.filter_map (fun (item : Grading.item) ->
    match List.rev item.attempts, Hashtbl.find_opt last_pose item.item_id with
    | (latest : Grading.attempt) :: _, Some (session, answer, posed, response) when Grading.open_debt item ->
      let judgments = Session.judgments_of session posed.question_id in
      let misses = List.filter_map (fun (attempt : Grading.attempt) ->
          if Grading.is_miss attempt.verdict then Some attempt.answered_at else None) item.attempts in
      let last_miss = match misses with first :: rest -> Rows.python_max first rest | [] -> latest.answered_at in
      (* The item pools citations across attempts. Pair an open book only
         with the evidence that was shown when its question was asked. *)
      let sources = match posed.study_note with
        | Some _ -> posed.sources
        | None -> item.sources in
      let fields =
        [ "item_id", `String item.item_id; "topic", `String item.topic;
          "latest", `String (Grading.verdict_name latest.verdict);
          "correct_streak", `Int (Grading.correct_streak item); "attempts", `Int (List.length item.attempts);
          "last_miss_at", `Float last_miss; "question", `Assoc posed.question;
          "response", Response.to_json response; "key", Key.to_json posed.key;
          "by", `String (match judgments with _ :: _ -> "judgment" | [] -> "key");
          "judgments", Rows.judgments_json judgments; "sources", Rows.sources sources ]
        @ Rows.lesson_fields posed in
      Some (Row.make ~kind:Row.Event ~evidence:(Row.retained sources) Row.Review item.item_id
              ("오답 노트 — " ^ item.topic) answer.answered_at fields)
    | _ :: _, (Some _ | None) | [], (Some _ | None) -> None) items)

let sum = List.fold_left ( + ) 0

(* Only an input refusal repeats a phase. The request records the phase
   even when a cut write loses the separate history context. *)
let author_refusals (session : Session.t) =
  let rec count n = function
    | (one : Event.Exact_requested.t) :: ((next :: _) as rest) ->
      let retry = one.output = Exact_output.Author && next.output = Exact_output.Author && one.phase = next.phase in
      count (if retry then n + 1 else n) rest
    | [_] | [] -> n in
  let terminal = match Session.failure session with
    | Some (Failure.Author_input_refused _) -> 1
    | Some (Not_allowed _ | Author_invalid_output _ | Author_outcome_unknown _ | No_note_passed
           | No_question_passed | No_material | Result_exceeds_frame _ | Author_request_exceeds_frame _
           | Ask_request_exceeds_frame _) | None -> 0 in
  count terminal session.requests

let measures_row sessions (items : Grading.item list) zone observed_at =
  let* recoveries = Masc_result_list.map (fun item -> recovered item zone) items in
  let recoveries = List.filter_map Fun.id recoveries in
  let* states = Masc_result_list.map Rows.attempt_states sessions in
  let verdicts = List.concat_map (List.filter_map (function
      | _, Rows.Verdict verdict -> Some verdict
      | _, Rows.Open -> None)) states in
  let counts = Laws.tallied verdicts in
  let graded = Laws.in_the_score counts and correct = counts.right_ones in
  let* changed = Masc_result_list.map (fun (session : Session.t) ->
      match session.state with
      | Session.Answered answer ->
        let* changes = Masc_result_list.map (fun ((posed : Event.Posed.t), (given : Answer.t)) ->
            Grading.changed_verdicts session posed given.response)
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
  let fields =
    [ "recovery", Row.fraction (List.length (List.filter Fun.id recoveries)) (List.length recoveries);
      "participation", Row.fraction graded posed; "score", Row.fraction correct graded;
      "changed_grades", Row.fraction (sum changed) graded;
      "rejected_drafts", `Int (sum (List.map (fun (session : Session.t) -> List.length session.rejected) sessions));
      "failed_sessions", `Assoc (List.map (fun (kind, count) -> kind, `Int count) failures);
      "author_refusals", `Int (sum (List.map author_refusals sessions));
      "posed_never_answered", `Int (sum (List.map (fun (session : Session.t) ->
          match session.state with
          | Session.Failed _ -> List.length session.posed
          | Session.Writing | Session.Asked | Session.Answered _ | Session.Superseded _ -> 0) sessions));
      "sessions", `Int (List.length sessions) ] in
  Ok (Row.make Row.Measures "measures" "퀴즈 측정값" observed_at fields)

type export = { id : string; mime_type : string; data_base64 : string }
type output = { rows : Row.t list; export : export option }

(* An export is a backup, so the host is asked to keep it longer than the
   records of the instance that made it. *)
let export_to_json export =
  `Assoc [ "id", `String export.id; "mime_type", `String export.mime_type; "data_base64", `String export.data_base64;
           "preserve", `Bool true ]

let output_to_json output =
  let artifacts = match output.export with
    | Some export -> [ "artifacts", `List [ export_to_json export ] ]
    | None -> [] in
  `Assoc ([ "rows", `List (List.map Row.to_json output.rows); "coverage", `List [] ] @ artifacts)

type backup = Packet of export | Stored of string

let with_backup ~now backup output =
  let evidence, export = match backup with
    | Packet export -> Row.Artifact export.id, Some export
    | Stored sha256 -> Row.Retained sha256, None in
  let attach (row : Row.t) = match row.lane with
    | Measures -> Row.make ~evidence:[evidence] row.lane row.subject_id row.title now row.fields
    | Sessions | Questions | Topics | Items | Scorecard | Review -> row in
  { rows = List.map attach output.rows; export }

let observation ?scopes ?grant_scopes ?grade_delivery ~zone ~now ?export sessions =
  (* Items and topics summarize answered sessions. A pending ask carries
     its own study notes without adding a graded attempt. *)
  let revealed = List.filter (fun session -> Option.is_some (Session.answer session)) sessions in
  let* items = Grading.items revealed in
  let session_row (session : Session.t) =
    let scope = match scopes with
      | None -> session.history_scope
      | Some lookup -> lookup session.session_id in
    Rows.session_row session scope in
  let* session_rows = Masc_result_list.map session_row sessions in
  let* question_rows = Masc_result_list.map (Rows.question_rows ?grant_scopes ?grade_delivery) sessions in
  let topic_rows = Rows.topic_rows items in
  let item_rows = List.map Rows.item_row items in
  let* scorecard = scorecard_rows sessions zone in
  let* review = review_rows sessions items in
  let rows = session_rows @ List.concat question_rows @ topic_rows @ item_rows @ scorecard @ review in
  (* Without an export the row times come from the log, so an observation
     with nothing new gives the same rows. *)
  let observed_at = match rows with
    | [] -> now
    | (first : Row.t) :: rest ->
      Rows.python_max first.observed_at (List.map (fun (row : Row.t) -> row.observed_at) rest) in
  let* measures = measures_row sessions items zone observed_at in
  let output = { rows = rows @ [ measures ]; export = None } in
  Ok (match export with None -> output | Some data -> with_backup ~now (Packet data) output)
