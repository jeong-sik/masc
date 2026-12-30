(* The operator quiz's rows on a fixed two-week history (the one of the
   Python worker's projection tests at 8b99be90f7c): R over
   later-local-day re-asks, P over posed questions, the debt map, the
   scorecard windows and the wrong-answer note, and no key before an
   answer. *)

module Q = Operator_quiz
module E = Q.Event
module P = Q.Parts
module Row = Q.Row
module Projection = Q.Projection
module Source = Addon_records.Source

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)
let zone key = match Iana_zone.load key with Ok zone -> zone | Error reason -> Alcotest.fail reason
let seoul = zone "Asia/Seoul"
let json = Yojson.Safe.from_string
let value = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal
let fields_of value = match value with `Assoc fields -> fields | _ -> Alcotest.fail "not an object"

(* datetime(2026, 10, day, hour, minute, tzinfo=Asia/Seoul).timestamp():
   2026-10-01 is day 20727, and Seoul keeps +09:00 all year. *)
let at day hour minute = Float.of_int (((20727 + day - 1) * 86400) + (hour * 3600) + (minute * 60) - 32400)

let grants =
  [ ok "grant" (Addon_records.Grant.of_json (json {|{"source_id":"board","kind":"board","paths":[]}|})) ]

let quote = "the ledger records facts"

let source =
  ok "source" (Source.of_json (`Assoc [ "kind", `String "board_post"; "source_id", `String "board";
                                        "pin", `String "p-1"; "quote", `String quote;
                                        "sha256", `String (String.make 64 'a') ]))

let question =
  fields_of (json {|{"question_id":"q1","header":"Ledger","prompt":"What does it hold?","mode":"single",
                     "free_text":{"kind":"choices_only"},
                     "choices":[{"choice_id":"a","label":"Facts","description":null},
                                {"choice_id":"b","label":"Plans","description":null}]}|})

type given = Correct | Incorrect | Skipped | Wrote

let response = function
  | Correct -> P.Response.Chose [ "a" ]
  | Incorrect -> P.Response.Chose [ "b" ]
  | Skipped -> P.Response.Skipped
  | Wrote -> P.Response.Wrote "facts, I think"

let session n = Printf.sprintf "s%02d" n

let asked n item topic time =
  [ E.Session_opened { session_id = session n; action_request_id = Printf.sprintf "act-%d" n; questions = 1; grants;
                       language = "ko"; opened_at = time -. 60. };
    E.Posed { session_id = session n; ask_id = session n ^ "-ask"; question_id = "q1"; item_id = item; topic; question;
              key = P.Key.Choices [ "a" ]; explanation = None; study_note = None; sources = [ source ] } ]

let answer_with n time response =
  E.Answer_received { ask_id = session n ^ "-ask"; answers = [ { P.Answer.question_id = "q1"; response } ];
                      responder = [ "surface", `String "dashboard" ]; answered_at = time }

let answered n item topic time given = asked n item topic time @ [ answer_with n time (response given) ]

let grading ask = function
  | `Requested (request_id, digit) ->
    E.Grading (E.Grade_requested { ask_id = ask; question_id = "q1"; request_id; digest = String.make 64 digit })
  | `Judged (judgment, rationale, request_id) ->
    E.Grading (E.Judged { ask_id = ask; question_id = "q1"; judgment; rationale; request_id })

(* Two weeks in Seoul. Comments say what each item adds to R. *)
let history =
  List.concat
    [ (* i1: missed, right again the same evening (not a later day), right two days later: recovered. *)
      answered 1 "i1" "ledger" (at 1 8 30) Incorrect; answered 2 "i1" "ledger" (at 1 20 0) Correct;
      answered 3 "i1" "ledger" (at 3 8 30) Correct;
      (* i2: skipped, then wrong on a later day: not recovered. *)
      answered 4 "i2" "ledger" (at 2 8 30) Skipped; answered 5 "i2" "ledger" (at 4 8 30) Incorrect;
      (* i3: missed and never asked again: not counted. *)
      answered 6 "i3" "keepers" (at 2 9 0) Incorrect;
      (* i4: never missed: not counted. *)
      answered 7 "i4" "keepers" (at 5 8 30) Correct; answered 8 "i4" "keepers" (at 8 8 30) Correct;
      (* i5: missed at 23:30 and right at 00:30, the next day in Seoul (the same day in UTC): recovered. *)
      answered 9 "i5" "asks" (at 6 23 30) Incorrect; answered 10 "i5" "asks" (at 7 0 30) Correct;
      (* i6: missed, then a written answer that waits for a judgment: not counted. *)
      answered 11 "i6" "asks" (at 9 8 30) Incorrect; answered 12 "i6" "asks" (at 14 8 30) Wrote;
      (* One question still open on the last day. *)
      asked 13 "i7" "asks" (at 14 9 0) ]

let observe ?(zone = seoul) ?(scopes = fun _ -> None) ?(now = at 14 12 0) events =
  ok "observation" (Projection.observation ~scopes ~zone ~now (ok "fold" (Q.Session.fold events)))

let rows lane (output : Projection.output) = List.filter (fun (row : Row.t) -> row.lane = lane) output.rows

let one lane subject output =
  match List.filter (fun (row : Row.t) -> String.equal row.subject_id subject) (rows lane output) with
  | [ row ] -> row
  | found -> Alcotest.failf "%d rows for %s" (List.length found) subject

let field name (row : Row.t) = match List.assoc_opt name row.fields with
  | Some value -> value
  | None -> Alcotest.failf "no field %s in %s" name row.subject_id

let measures output = one Row.Measures "measures" output
let fraction n d = `Assoc [ "n", `Int n; "d", `Int d ]
let text output = Yojson.Safe.to_string (Projection.output_to_json output)
let contains text sub = Addon_records.Json.contains text ~sub

let r_counts_items_with_a_miss_and_a_later_local_day_attempt () =
  Alcotest.check value "recovery" (fraction 2 3) (field "recovery" (measures (observe history)))

let r_reads_the_day_in_the_operators_time_zone () =
  Alcotest.check value "recovery in UTC" (fraction 1 2) (field "recovery" (measures (observe ~zone:(zone "UTC") history)));
  (* Sitka moved to the American side on 1867-10-19: a miss on the 19th,
     a miss back on the 18th, then right on the 19th. The first miss has
     no later day; the second has, so the item counts as recovered. *)
  let sitka = [ answered 1 "i1" "ledger" (-3225234600.) Incorrect; answered 2 "i1" "ledger" (-3225213000.) Incorrect;
                answered 3 "i1" "ledger" (-3225191400.) Correct ] in
  Alcotest.check value "a later miss on an earlier date" (fraction 1 1)
    (field "recovery" (measures (observe ~zone:(zone "America/Sitka") ~now:(-3225191390.) (List.concat sitka))))

let p_is_graded_attempts_over_posed_questions () =
  let measures = measures (observe history) in
  Alcotest.check value "participation" (fraction 11 13) (field "participation" measures);
  Alcotest.check value "score" (fraction 5 11) (field "score" measures)

let an_open_question_shows_no_source_in_items_or_topics () =
  let output = observe ~now:(at 1 10 0) (asked 1 "i9" "fresh" (at 1 9 0)) in
  Alcotest.(check (list string)) "lanes" [ "quiz/sessions"; "quiz/measures" ]
    (List.map (fun (row : Row.t) -> Row.lane_id row.lane) output.rows);
  Alcotest.(check bool) "no quote" false (contains (text output) quote)

let an_open_question_has_no_reveal_row_and_no_key_anywhere () =
  let output = observe history in
  let questions = rows Row.Questions output in
  Alcotest.(check int) "reveals" 12 (List.length questions);
  Alcotest.(check bool) "no s13" false
    (List.exists (fun (row : Row.t) -> String.equal row.subject_id "s13/q1") questions);
  let open_session = one Row.Sessions "s13" output in
  Alcotest.check value "open" (`Int 1) (Yojson.Safe.Util.member "open" (field "counts" open_session));
  Alcotest.(check bool) "no key" false (contains (Yojson.Safe.to_string (`Assoc open_session.fields)) "key")

let the_debt_map_counts_items_whose_latest_attempt_is_a_miss () =
  let output = observe history in
  let topic name = one Row.Topics name output in
  List.iter (fun (name, debt) -> Alcotest.check value name (`Int debt) (field "open_debt" (topic name)))
    [ "ledger", 1; "keepers", 1; "asks", 0 ];
  Alcotest.check value "ledger items" (json {|["i2"]|})
    (`List (List.map (Yojson.Safe.Util.member "item_id") (Yojson.Safe.Util.to_list (field "open_debt_items" (topic "ledger")))));
  Alcotest.check value "last miss" (`Float (at 4 8 30)) (field "last_miss_at" (topic "ledger"))

let a_skip_left_as_the_latest_attempt_is_open_debt () =
  let output = observe (history @ answered 20 "i4" "keepers" (at 14 10 0) Skipped) in
  Alcotest.check value "keepers" (`Int 2) (field "open_debt" (one Row.Topics "keepers" output))

let a_written_answer_waits_and_is_not_graded () =
  let reveal = one Row.Questions "s12/q1" (observe history) in
  Alcotest.check value "verdict" (`String "awaiting_judgment") (field "verdict" reveal);
  Alcotest.check value "by" `Null (field "by" reveal)

let rows_without_new_facts_are_the_same_at_a_later_observation () =
  Alcotest.check value "same rows" (Projection.output_to_json (observe history))
    (Projection.output_to_json (observe ~now:(at 15 12 0) history))

let a_judgment_that_changes_a_verdict_counts_in_g_and_shows_on_its_reveal () =
  let output = observe (history @ [
      grading "s07-ask" (`Requested ("s07-ask-grade-q1-0", '1'));
      grading "s07-ask" (`Judged (P.Judgment.Incorrect, "the post says plans too", "s07-ask-grade-q1-0"));
      grading "s12-ask" (`Requested ("s12-ask-grade-q1-0", '2'));
      grading "s12-ask" (`Judged (P.Judgment.Correct, "names facts", "s12-ask-grade-q1-0")) ]) in
  Alcotest.check value "G" (fraction 1 12) (field "changed_grades" (measures output));
  let s07 = one Row.Questions "s07/q1" output and s12 = one Row.Questions "s12/q1" output in
  Alcotest.check value "s07 verdict" (`String "incorrect") (field "verdict" s07);
  Alcotest.check value "s07 by" (`String "judgment") (field "by" s07);
  Alcotest.check value "rationale" (json {|["the post says plans too"]|})
    (`List (List.map (Yojson.Safe.Util.member "rationale") (Yojson.Safe.Util.to_list (field "judgments" s07))));
  Alcotest.check value "s12 verdict" (`String "correct") (field "verdict" s12);
  Alcotest.check value "s12 grading" `Null (field "grading" s12)

let a_void_judgment_is_no_attempt_and_a_waiting_grade_shows () =
  let output = observe (history @ [
      grading "s07-ask" (`Requested ("s07-ask-grade-q1-0", '1'));
      grading "s07-ask" (`Judged (P.Judgment.Void, "no", "s07-ask-grade-q1-0"));
      grading "s12-ask" (`Requested ("s12-ask-grade-q1-0", '2')) ]) in
  Alcotest.check value "P" (fraction 10 13) (field "participation" (measures output));
  Alcotest.(check int) "i4 attempts" 1
    (List.length (Yojson.Safe.Util.to_list (field "attempts" (one Row.Items "i4" output))));
  Alcotest.check value "void" (`String "void") (field "verdict" (one Row.Questions "s07/q1" output));
  Alcotest.check value "waiting" (json {|{"state":"waiting","request_id":"s12-ask-grade-q1-0"}|})
    (field "grading" (one Row.Questions "s12/q1" output))

let a_failed_session_shows_its_typed_reason () =
  let events = history @ [
      E.Session_opened { session_id = "s20"; action_request_id = "act-20"; questions = 1; grants; language = "ko";
                         opened_at = at 14 10 0 };
      E.Session_failed { session_id = "s20"; reason = P.Failure.Author_invalid_output { request_id = "s20-author-0" } } ] in
  let scopes = function "s20" -> Some P.History_scope.All | _ -> None in
  let output = observe ~scopes events in
  let failed = one Row.Sessions "s20" output in
  Alcotest.check value "failure" (json {|{"kind":"author_invalid_output","request_id":"s20-author-0"}|})
    (field "failure" failed);
  Alcotest.check value "scope" (`String "all") (field "history_scope" failed);
  Alcotest.check value "failed sessions" (json {|{"author_invalid_output":1}|}) (field "failed_sessions" (measures output))

let the_scorecard_windows_anchor_on_the_last_answer_day () =
  let output = observe history in
  Alcotest.(check (list string)) "windows" [ "day"; "7d"; "30d"; "all" ]
    (List.map (fun (row : Row.t) -> row.subject_id) (rows Row.Scorecard output));
  let card name = one Row.Scorecard name output in
  (* The last answer is s12's written one on day 14: the anchor day, with
     nothing graded inside the one-day window. *)
  Alcotest.check value "anchor" (`String "2026-10-14") (field "anchor_local_date" (card "day"));
  Alcotest.check value "day graded" (`Int 0) (field "graded" (card "day"));
  Alcotest.check value "day score" (fraction 0 0) (field "score" (card "day"));
  (* Days 8..14 hold two graded answers: i4's on day 8 and s11's miss on day 9. *)
  Alcotest.check value "7d graded" (`Int 2) (field "graded" (card "7d"));
  Alcotest.check value "7d incorrect" (`Int 1) (field "incorrect" (card "7d"));
  Alcotest.check value "7d topics" (json {|[{"topic":"asks","misses":1}]|}) (field "miss_topics" (card "7d"));
  Alcotest.check value "all" (fraction 5 11) (field "score" (card "all"));
  Alcotest.check value "30d" (fraction 5 11) (field "score" (card "30d"));
  Alcotest.check value "all graded" (`Int 11) (field "graded" (card "all"))

let review_rows_carry_the_last_answer_of_each_unrecovered_miss () =
  let output = observe history in
  Alcotest.(check (list string)) "items" [ "i2"; "i3" ]
    (List.sort String.compare (List.map (fun (row : Row.t) -> row.subject_id) (rows Row.Review output)));
  let i2 = one Row.Review "i2" output in
  Alcotest.check value "response" (json {|{"kind":"chose","choice_ids":["b"]}|}) (field "response" i2);
  Alcotest.check value "key" (json {|{"kind":"choices","choice_ids":["a"]}|}) (field "key" i2);
  Alcotest.check value "header" (`String "Ledger") (Yojson.Safe.Util.member "header" (field "question" i2));
  Alcotest.check value "latest" (`String "incorrect") (field "latest" i2);
  Alcotest.check value "attempts" (`Int 2) (field "attempts" i2);
  Alcotest.check value "i2 last miss" (`Float (at 4 8 30)) (field "last_miss_at" i2);
  Alcotest.check value "i3 last miss" (`Float (at 2 9 0)) (field "last_miss_at" (one Row.Review "i3" output));
  Alcotest.check value "evidence"
    (`List [ `Assoc [ "uri", `String ("lane-evidence:" ^ String.make 64 'a'); "sha256", `String (String.make 64 'a') ] ])
    (Yojson.Safe.Util.member "evidence" (Row.to_json i2))

let review_uses_the_response_that_was_graded () =
  let time = at 1 9 0 in
  let given choice = { P.Answer.question_id = "q1"; response = response choice } in
  let answer = E.Answer_received {
    ask_id = session 1 ^ "-ask"; answers = [ given Correct; given Incorrect ];
    responder = [ "surface", `String "tui" ]; answered_at = time } in
  let output = observe (asked 1 "i1" "ledger" time @ [ answer ]) in
  let note = one Row.Review "i1" output in
  Alcotest.check value "last answer counted" (`String "incorrect") (field "latest" note);
  Alcotest.check value "same answer in the note" (P.Response.to_json (response Incorrect)) (field "response" note)

let no_scorecard_or_review_row_before_any_answer () =
  let output = observe ~now:(at 1 10 0) (asked 1 "i9" "fresh" (at 1 9 0)) in
  Alcotest.(check int) "scorecard" 0 (List.length (rows Row.Scorecard output));
  Alcotest.(check int) "review" 0 (List.length (rows Row.Review output))

let a_void_latest_pose_is_not_the_notes_question () =
  (* Missed by choice on day 1, re-asked as a written question on day 3 and
     judged void: the void pose is no attempt, so the note keeps the day-1
     choice question, not the voided one. *)
  let events = history @ answered 21 "i8" "asks" (at 1 9 0) Incorrect @ asked 22 "i8" "asks" (at 3 8 30) @ [
      answer_with 22 (at 3 8 31) (P.Response.Wrote "plans?");
      grading "s22-ask" (`Requested ("s22-ask-grade-q1-0", '3'));
      grading "s22-ask" (`Judged (P.Judgment.Void, "the quote is gone", "s22-ask-grade-q1-0")) ] in
  let note = one Row.Review "i8" (observe ~now:(at 4 12 0) events) in
  Alcotest.check value "mode" (`String "single") (Yojson.Safe.Util.member "mode" (field "question" note));
  Alcotest.check value "response" (json {|{"kind":"chose","choice_ids":["b"]}|}) (field "response" note);
  Alcotest.check value "by" (`String "key") (field "by" note);
  Alcotest.check value "last miss" (`Float (at 1 9 0)) (field "last_miss_at" note)

let a_written_latest_answer_is_not_open_debt_and_gets_no_review_row () =
  Alcotest.(check bool) "no i6 note" false
    (List.exists (fun (row : Row.t) -> String.equal row.subject_id "i6") (rows Row.Review (observe history)))

(* Python's datetime.fromtimestamp rounds to whole microseconds first, so
   less than half a microsecond before midnight is the next day. *)
let a_local_day_turns_at_the_zones_midnight () =
  let midnight = at 7 0 0 in
  let day at = Row.iso_date (ok "local day" (Row.local_day at seoul)) in
  Alcotest.(check (list string)) "days" [ "2026-10-06"; "2026-10-06"; "2026-10-07"; "2026-10-07" ]
    (List.map day [ midnight -. 1.; 1791298799.999999; 1791298799.9999995; midnight ]);
  Alcotest.(check string) "UTC" "2026-10-06" (Row.iso_date (ok "UTC" (Row.local_day midnight (zone "UTC"))));
  (* -5e-07 is -0.5 microseconds exactly: half to even keeps 1970-01-01;
     the next float down rounds to -1 and borrows a second. *)
  Alcotest.(check (list string)) "half a microsecond before 1970" [ "1970-01-01"; "1969-12-31" ]
    (List.map (fun at -> Row.iso_date (ok "epoch" (Row.local_day at (zone "UTC")))) [ -5e-07; -5.000000000000001e-07 ])

(* Python's json.dumps escapes every character past ASCII in a row id's input. *)
let a_row_id_is_the_python_workers () =
  Alcotest.(check string) "topic" "f459fe8dfa49aef5642f7f3be01ae3f85ec66a0b1545fd8b4339c60a8e879e61"
    (Row.stable_id Row.Topics "원장 🧾");
  Alcotest.(check string) "quotes" "aab40905361fa8b5282334fffd6ec2e3917f6a4da71bd8d3723401da77cf7eb6"
    (Row.stable_id Row.Questions {|s01/q"1\|});
  Alcotest.(check string) "control characters" "27f9830d4dcc011157a8755a0424b056e76faa361526b9b79af9b82073d0962a"
    (Row.stable_id Row.Topics "del\x7fend\ttab")

(* Python raised OverflowError for a date before 0001-01-01: the local day
   of an answer, and the start of a window computed for a graded answer. *)
let a_day_before_the_year_1_is_refused () =
  let year_one = -62135596800. in
  let utc = zone "UTC" in
  let observed zone at given =
    Projection.observation ~scopes:(fun _ -> None) ~zone ~now:(at +. 10.)
      (ok "fold" (Q.Session.fold (answered 1 "i1" "ledger" at given))) in
  let refused label result = match result with
    | Ok _ -> Alcotest.failf "%s: rows" label
    | Error _ -> () in
  let anchors label result =
    List.map (fun (row : Row.t) -> field "anchor_local_date" row) (rows Row.Scorecard (ok label result)) in
  refused "New York, an hour into 0001-01-01 UTC" (observed (zone "America/New_York") (year_one +. 3600.) Wrote);
  refused "a 30-day window from 0001-01-07" (observed utc (year_one +. (6. *. 86400.) +. 10.) Incorrect);
  let day_30 = List.init 4 (fun _ -> `String "0001-01-30") in
  Alcotest.(check (list value)) "a 30-day window from 0001-01-01" day_30
    (anchors "day 30" (observed utc (year_one +. (29. *. 86400.) +. 10.) Incorrect));
  Alcotest.(check (list value)) "no graded answer, no window start" (List.init 4 (fun _ -> `String "0001-01-07"))
    (anchors "written" (observed utc (year_one +. (6. *. 86400.) +. 10.) Wrote))

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "operator_quiz_projection"
    [ "two weeks",
      [ case "R counts items with a miss and a later local day attempt"
          r_counts_items_with_a_miss_and_a_later_local_day_attempt;
        case "R reads the day in the operator's time zone" r_reads_the_day_in_the_operators_time_zone;
        case "P is graded attempts over posed questions" p_is_graded_attempts_over_posed_questions;
        case "an open question shows no source in items or topics" an_open_question_shows_no_source_in_items_or_topics;
        case "an open question has no reveal row and no key" an_open_question_has_no_reveal_row_and_no_key_anywhere;
        case "the debt map counts items whose latest attempt is a miss"
          the_debt_map_counts_items_whose_latest_attempt_is_a_miss;
        case "a skip left as the latest attempt is open debt" a_skip_left_as_the_latest_attempt_is_open_debt;
        case "a written answer waits and is not graded" a_written_answer_waits_and_is_not_graded;
        case "rows without new facts are the same later" rows_without_new_facts_are_the_same_at_a_later_observation;
        case "a judgment that changes a verdict counts in G"
          a_judgment_that_changes_a_verdict_counts_in_g_and_shows_on_its_reveal;
        case "a void judgment is no attempt and a waiting grade shows"
          a_void_judgment_is_no_attempt_and_a_waiting_grade_shows;
        case "a failed session shows its typed reason" a_failed_session_shows_its_typed_reason;
        case "the scorecard windows anchor on the last answer day" the_scorecard_windows_anchor_on_the_last_answer_day;
        case "review rows carry the last answer of each unrecovered miss"
          review_rows_carry_the_last_answer_of_each_unrecovered_miss;
        case "review and verdict use the same response" review_uses_the_response_that_was_graded;
        case "no scorecard or review row before any answer" no_scorecard_or_review_row_before_any_answer;
        case "a void latest pose is not the note's question" a_void_latest_pose_is_not_the_notes_question;
        case "a written latest answer gets no review row"
          a_written_latest_answer_is_not_open_debt_and_gets_no_review_row ];
      "rows",
      [ case "a local day turns at the zone's midnight" a_local_day_turns_at_the_zones_midnight;
        case "a row id is the Python worker's" a_row_id_is_the_python_workers;
        case "a day before the year 1 is refused" a_day_before_the_year_1_is_refused ] ]
