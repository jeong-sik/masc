(* masc.operator_quiz Flow: compose and the author output, grading of
   written answers, rubrics, disputes and asking an item again, against the
   fake host. The cases are those of the Python worker's flow tests at
   8b99be90f7c. Reads, cursors, recovery and frames are in
   test_operator_quiz_flow_reads.ml. *)

open Operator_quiz_fake_host
module Grading = Q.Grading
module Event = Q.Event
module R = Q.Parts.Response

let check_strings = Alcotest.(check (list string))
let check_string = Alcotest.(check string)
let check_int = Alcotest.(check int)

let grade_requests quiz =
  List.filter (fun request ->
    String.equal (str (get "kind" request)) "exact_output" && String.equal (str (get "output" request)) "grade")
    (listing quiz)

let request_ids requests = List.map (fun request -> str (get "request_id" request)) requests
let reasons quiz session_id = List.map (fun (r : Event.Draft_rejected.t) -> r.reason) (session quiz session_id).rejected

(* -- Compose. -- *)

let posed_is_on_disk_before_the_ask_is_listed state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  check_string "asked" "asked" (state_of quiz session_id);
  let ask = one "listing" (listing quiz) in
  check_string "kind" "ask" (str (get "kind" ask));
  let posed = (session quiz session_id).posed in
  check_string "questions" (Yojson.Safe.to_string (`List (List.map (fun (p : Event.Posed.t) -> `Assoc p.question) posed)))
    (Yojson.Safe.to_string (get "questions" ask));
  Alcotest.(check bool) "no key" false (Addon_records.Json.contains (Yojson.Safe.to_string ask) ~sub:"\"key\"");
  let events = ok "log" (Q.Log.read (Q.Log.create state)) in
  check_string "last line" "Posed" (Event.name (List.nth events (List.length events - 1)));
  let source = one "sources" (one "posed" posed).sources in
  check_string "page digest"
    (sha (`List [ post 1 "the ledger records facts"; post 2 "keepers choose their next step" ])) source.sha256

let the_author_sees_every_read_record state =
  let quiz = quiz state in
  ignore (compose quiz);
  let seen = seen_by quiz (status "invalid_output") in
  run quiz.host quiz.flow;
  let payload = one "author requests" !seen in
  check_strings "pins" [ "p-1"; "p-2"; "p-3" ] (pins_of payload);
  check_string "scope" {|"ko" 1 "all"|}
    (String.concat " " (List.map (fun key -> Yojson.Safe.to_string (get key payload)) [ "language"; "questions"; "history_scope" ]))

let a_quote_missing_from_the_record_drops_the_question state =
  let quiz = quiz state in
  let session_id = asked quiz ~questions:2 [ first_quote; (fun p -> draft (material p 1) "the ledger records facts") ] in
  check_int "posed" 1 (List.length (session quiz session_id).posed);
  let rejected = one "rejected" (session quiz session_id).rejected in
  check_string "rejected" "1 the quote is not in p-2" (Printf.sprintf "%d %s" rejected.index rejected.reason)

let a_citation_of_a_record_never_read_drops_the_question state =
  let quiz = quiz state in
  let made_up = `Assoc [ "kind", `String "board_post"; "source_id", `String "board"; "pin", `String "p-99" ] in
  let session_id = asked quiz [ (fun _ -> draft made_up "anything") ] in
  check_string "failure" (failure_json "no_question_passed" []) (failure quiz session_id);
  check_strings "reason" [ "p-99 is not a record this session read" ] (reasons quiz session_id)

let a_key_outside_the_choices_or_two_keys_on_single_drops_the_question state =
  let quiz = quiz state in
  let session_id = asked quiz ~questions:3 [
      (fun p -> merge (first_quote p) [ "key", strings [ "z" ] ]);
      (fun p -> merge (first_quote p) [ "key", strings [ "a"; "b" ] ]);
      (fun p -> merge (first_quote p) [ "mode", `String "multi"; "key", strings [ "a"; "b" ] ]) ] in
  check_strings "reasons" [ "a key choice id is not one of its choices"; "a single question has exactly one key" ]
    (reasons quiz session_id);
  check_string "key" {|{"kind":"choices","choice_ids":["a","b"]}|}
    (Yojson.Safe.to_string (Q.Parts.Key.to_json (one "posed" (session quiz session_id).posed).key))

let drafts_beyond_the_requested_count_are_dropped state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote; first_quote ] in
  check_int "posed" 1 (List.length (session quiz session_id).posed);
  check_strings "reasons" [ "the session asked for 1 questions" ] (reasons quiz session_id)

let an_author_failure_ends_the_session_without_a_new_request status_name state =
  let quiz = quiz state in
  let session_id = compose quiz in
  quiz.host.author <- status status_name;
  run quiz.host quiz.flow;
  check_string status_name (failure_json "author_invalid_output" [ "request_id", `String (session_id ^ "-author-0") ])
    (failure quiz session_id);
  check_int "one request" 1 (List.length (session quiz session_id).requests);
  check_int "nothing listed" 0 (List.length (listing quiz))

let no_material_fails_without_an_author_request state =
  let quiz = quiz state in
  quiz.host.board <- [];
  let session_id = compose quiz in
  run quiz.host quiz.flow;
  check_string "failure" (failure_json "no_material" []) (failure quiz session_id);
  check_int "no request" 0 (List.length (session quiz session_id).requests)

let a_refused_read_fails_the_session state =
  let quiz = quiz state in
  let session_id = compose quiz in
  quiz.host.produce <- (fun _ -> Some (`Assoc [ "status", `String "not_allowed"; "reason", `String "no grant" ]));
  run quiz.host quiz.flow;
  check_string "failure"
    (failure_json "not_allowed" [ "request_id", `String (session_id ^ "-read-0"); "reason", `String "no grant" ])
    (failure quiz session_id)

(* -- Grading a written answer (§6.2). -- *)

let wrote ?(text = "facts") quiz =
  let session_id = asked quiz [ first_quote ] in
  answer quiz session_id [ R.Wrote text ];
  session_id

let verdict quiz session_id response =
  let session = session quiz session_id in
  let posed = List.hd session.posed in
  Grading.verdict_name (ok "verdict" (Grading.verdict session posed response))

let grade_failures quiz session_id =
  List.filter_map (function
    | Event.Grade_failed failed ->
      Some (Q.Parts.Grade_failure.to_string failed.kind ^ ":" ^ Option.value failed.detail ~default:"-")
    | Event.Grade_requested _ | Event.Judged _ | Event.Disputed _ -> None) (session quiz session_id).grading

let a_written_answer_lists_one_grade_request_with_the_key_labels state =
  let quiz = quiz state in
  ignore (wrote quiz);
  let request = one "grade requests" (grade_requests quiz) in
  let payload = exact_payload request in
  check_string "system" "grade prompt" (str (get "system" request));
  check_string "expected" {|{"kind":"choices","labels":["Facts"]}|} (Yojson.Safe.to_string (get "expected" payload));
  check_string "answer" {|{"kind":"wrote","text":"facts"}|} (Yojson.Safe.to_string (get "answer" payload));
  check_strings "quotes" [ "the ledg" ] (List.map (fun s -> str (get "quote" s)) (items (get "sources" payload)))

let a_judgment_decides_the_verdict_and_ends_the_request state =
  let quiz = quiz state in
  let session_id = wrote quiz in
  quiz.host.grade <- judging "correct";
  run quiz.host quiz.flow;
  check_string "verdict" "correct" (verdict quiz session_id (R.Wrote "facts"));
  check_int "no grade request" 0 (List.length (grade_requests quiz));
  let item = one "items" (ok "items" (Grading.items (sessions quiz))) in
  check_strings "attempts" [ "correct" ]
    (List.map (fun (a : Grading.attempt) -> Grading.verdict_name a.verdict) item.attempts)

let a_void_judgment_takes_the_question_out_of_the_attempts state =
  let quiz = quiz state in
  ignore (wrote quiz);
  quiz.host.grade <- judging ~rationale:"the quote does not say what the key says" "void";
  run quiz.host quiz.flow;
  check_int "attempts" 0 (List.length (one "items" (ok "items" (Grading.items (sessions quiz)))).attempts)

let a_rationale_of_only_whitespace_is_kept_as_the_outputs_failure state =
  let quiz = quiz state in
  let session_id = wrote quiz in
  quiz.host.grade <- judging ~rationale:"   " "incorrect";
  run quiz.host quiz.flow;
  check_strings "failure" [ "invalid_output:the rationale is only whitespace" ] (grade_failures quiz session_id)

let grade_output_limit_preserves_the_waiting_answer state =
  let quiz = quiz state in
  let session_id = wrote quiz in
  quiz.host.grade <- (fun _ -> Some (`Assoc [ "status", `String "output_limit_reached"; "detail", `String "provider limit" ]));
  run quiz.host quiz.flow;
  check_int "none listed" 0 (List.length (grade_requests quiz));
  check_strings "failure" [ "invalid_output:provider limit" ] (grade_failures quiz session_id);
  check_string "waits" "awaiting_judgment" (verdict quiz session_id (R.Wrote "facts"))

let a_final_failure_waits_until_the_next_compose state =
  let quiz = quiz state in
  let session_id = wrote quiz in
  quiz.host.grade <- (fun _ -> Some (`Assoc [ "status", `String "outcome_unknown" ]));
  run quiz.host quiz.flow;
  check_int "none listed" 0 (List.length (grade_requests quiz));
  check_string "waits" "awaiting_judgment" (verdict quiz session_id (R.Wrote "facts"));
  quiz.host.author <- (fun _ -> None);
  ignore (compose ~action:"act-2" ~opened_at:5. quiz);
  check_strings "again" [ ask_id quiz session_id ^ "-grade-q1-1" ] (request_ids (grade_requests quiz));
  quiz.host.grade <- judging "incorrect";
  run quiz.host quiz.flow;
  check_string "judged" "incorrect" (verdict quiz session_id (R.Wrote "facts"))

let a_restarted_worker_lists_the_same_grade_request state =
  let quiz = quiz state in
  ignore (wrote quiz);
  let request = one "grade requests" (grade_requests quiz) in
  let restarted = Flow.create ~state ~prompts ~fits:all_fit in
  Alcotest.(check bool) "listed again" true (List.exists (Yojson.Safe.equal request) (ok "listing" (Flow.listing restarted)))

let a_grade_request_that_cannot_fit_the_frame_ends_at_once state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  quiz.flow <- Flow.create ~state ~prompts ~fits:(fun request ->
      not (String.equal (str (get "kind" request)) "exact_output" && String.equal (str (get "output" request)) "grade"));
  answer quiz session_id [ R.Wrote "facts" ];
  check_strings "failed" [ "request_exceeds_frame:-" ] (grade_failures quiz session_id);
  check_int "none listed" 0 (List.length (grade_requests quiz))

let a_written_answer_with_no_grading_is_asked_at_the_next_compose state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  (* The answer line without its grade request, as a torn write leaves it. *)
  let received = { Event.Answer_received.ask_id = ask_id quiz session_id;
                   answers = [ { question_id = "q1"; response = R.Wrote "facts" } ];
                   responder = [ "surface", `String "dashboard" ]; answered_at = 10. } in
  ok "append" (Q.Log.append (Q.Log.create state) [ Event.Answer_received received ]);
  check_int "none listed" 0 (List.length (grade_requests quiz));
  quiz.host.author <- (fun _ -> None);
  ignore (compose ~action:"act-2" ~opened_at:11. quiz);
  check_strings "asked" [ ask_id quiz session_id ^ "-grade-q1-0" ] (request_ids (grade_requests quiz))

let every_failed_grade_is_asked_again_in_one_compose state =
  let quiz = quiz state in
  let session_id = asked quiz ~questions:2 [ first_quote; (fun p -> draft (material p 1) "keepers") ] in
  answer quiz session_id [ R.Wrote "facts"; R.Wrote "they choose" ];
  quiz.host.grade <- status "invalid_output";
  run quiz.host quiz.flow;
  check_int "none listed" 0 (List.length (grade_requests quiz));
  quiz.host.author <- (fun _ -> None);
  ignore (compose ~action:"act-2" ~opened_at:11. quiz);
  let ask_id = ask_id quiz session_id in
  check_strings "again" [ ask_id ^ "-grade-q1-1"; ask_id ^ "-grade-q2-1" ] (request_ids (grade_requests quiz))

(* The Python worker's test at 8b99be90f7c sent a lone surrogate; here,
   text a log line cannot hold is a string that is not UTF-8. *)
let text_the_log_cannot_keep_is_refused_at_the_boundary state =
  let quiz = quiz state in
  let session_id = wrote quiz in
  quiz.host.grade <- judging ~rationale:"facts \xff" "correct";
  run quiz.host quiz.flow;
  check_strings "kept as the output's failure" [ "invalid_output:the output holds text the log cannot keep" ]
    (grade_failures quiz session_id);
  quiz.host.board <- quiz.host.board @ [ post 4 "an answer is recorded once" ];
  let second = compose ~action:"act-2" ~opened_at:20. quiz in
  quiz.host.author <- answering [ first_quote ];
  run quiz.host quiz.flow;
  let events = log_events quiz in
  let broken = answered ~at:21. quiz second [ R.Wrote "facts \xff" ] in
  ignore (refused_with "an answer the log cannot keep" (Flow.deliver quiz.flow ~request_id:(ask_id quiz second) broken));
  check_int "nothing written" events (log_events quiz)

let a_choice_or_a_skip_needs_no_grade_request state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  answer quiz session_id [ R.Chose [ "a" ] ];
  check_int "none listed" 0 (List.length (grade_requests quiz));
  check_int "no grading" 0 (List.length (session quiz session_id).grading)

(* -- Rubrics. -- *)

let text_question quiz = asked quiz [ (fun p -> text_draft (material p 0) "the ledger records facts") ]

let a_text_question_is_asked_with_no_choices_and_graded_by_its_rubric state =
  let quiz = quiz state in
  let session_id = text_question quiz in
  let ask = one "listing" (listing quiz) in
  let question = one "questions" (items (get "questions" ask)) in
  check_string "shape" {|[] {"kind":"allowed","hint":null}|}
    (Yojson.Safe.to_string (get "choices" question) ^ " " ^ Yojson.Safe.to_string (get "free_text" question));
  Alcotest.(check bool) "no rubric shown" false
    (Addon_records.Json.contains (Yojson.Safe.to_string ask) ~sub:"the ledger records facts");
  answer quiz session_id [ R.Wrote "it keeps facts" ];
  let request = one "grade requests" (grade_requests quiz) in
  check_string "expected" {|{"kind":"rubric","points":["the ledger records facts"]}|}
    (Yojson.Safe.to_string (get "expected" (exact_payload request)));
  quiz.host.grade <- judging "correct";
  run quiz.host quiz.flow;
  check_string "verdict" "correct" (verdict quiz session_id (R.Wrote "it keeps facts"))

let a_skipped_text_question_is_a_miss state =
  let quiz = quiz state in
  let session_id = text_question quiz in
  answer quiz session_id [ R.Skipped ];
  Alcotest.(check bool) "open debt" true (Grading.open_debt (one "items" (ok "items" (Grading.items (sessions quiz)))))

let a_choice_answer_to_a_text_question_is_refused state =
  let quiz = quiz state in
  let session_id = text_question quiz in
  let chose = answered ~at:1. quiz session_id [ R.Chose [ "a" ] ] in
  ignore (refused_with "a choice answer" (Flow.deliver quiz.flow ~request_id:(ask_id quiz session_id) chose));
  check_string "still asked" "asked" (state_of quiz session_id)

let each_mode_keeps_its_own_shape () =
  let record = `Assoc [ "kind", `String "board_post"; "source_id", `String "board"; "pin", `String "p-1" ] in
  let material = [ ok "material" (Addon_records.Material.of_json (`Assoc [
      "kind", `String "board_post"; "source_id", `String "board"; "pin", `String "p-1";
      "sha256", `String (String.make 64 '0'); "author", `Null; "at", `Null; "title", `String "post 1";
      "text", `String "the ledger records facts" ])) ] in
  let one_choice = [ "choices", `List [ choice "a" "Facts" ] ] in
  List.iter (fun (candidate, reason) ->
    let draft = match Q.Draft.of_json candidate with Ok draft -> draft | Error detail -> Alcotest.fail detail in
    match Q.Draft.check draft ~material ~known:(fun _ -> None) with
    | Ok _ -> Alcotest.failf "%s: passed" reason
    | Error found -> check_string reason reason found)
    [ (merge (text_draft record "the ledg") one_choice, "a text question has no choices and no key");
      (text_draft ~points:[] record "the ledg", "a text question names the points its answer must state");
      (text_draft ~points:[ " " ] record "the ledg", "a text question names the points its answer must state");
      (draft ~rubric:[ "facts" ] record "the ledg", "a choice question has a key, not a rubric");
      (merge (draft record "the ledg") one_choice, "a choice question offers at least two choices");
      (draft ~key:[] record "the ledg", "a choice question names its key") ]

(* -- Disputes (§6.4). -- *)

let chose ?(choice = "a") quiz =
  let session_id = asked quiz [ first_quote ] in
  answer quiz session_id [ R.Chose [ choice ] ];
  (session_id, ask_id quiz session_id)

let dispute quiz ~action ~ask_id ?(question_id = "q1") note =
  Flow.dispute quiz.flow ~action_request_id:action ~ask_id ~question_id ~note

let disputed quiz ~action ~ask_id ?question_id note =
  match dispute quiz ~action ~ask_id ?question_id note with
  | Ok request_id -> request_id
  | Error (`Dispute_refused reason) -> Alcotest.failf "dispute refused: %s" reason
  | Error (#Addon_records.Errors.t as error) -> Alcotest.failf "dispute: %s" (message error)

let dispute_refused what quiz ~action ~ask_id ?question_id note =
  match dispute quiz ~action ~ask_id ?question_id note with
  | Error (`Dispute_refused reason) -> reason
  | Ok _ -> Alcotest.failf "%s: taken" what
  | Error (#Addon_records.Errors.t as error) -> Alcotest.failf "%s: %s" what (message error)

let a_disputed_choice_is_graded_again_and_the_judgment_overrides_the_key state =
  let quiz = quiz state in
  let session_id, ask_id = chose quiz in
  let request_id = disputed quiz ~action:"d-1" ~ask_id "the post says plans too" in
  let request = one "grade requests" (grade_requests quiz) in
  check_string "request id" request_id (str (get "request_id" request));
  let dispute = get "dispute" (exact_payload request) in
  check_strings "note and prior" [ "the post says plans too"; "correct" ]
    [ str (get "note" dispute); str (get "prior_verdict" dispute) ];
  check_strings "records" [ "the ledger records facts" ] (List.map (fun r -> str (get "text" r)) (items (get "records" dispute)));
  quiz.host.grade <- judging ~rationale:"facts only; the key was right but the answer missed plans" "incorrect";
  run quiz.host quiz.flow;
  let session = session quiz session_id in
  let posed = List.hd session.posed in
  check_string "verdict" "incorrect" (verdict quiz session_id (R.Chose [ "a" ]));
  check_int "changed" 1 (ok "changed" (Grading.changed_verdicts session posed (R.Chose [ "a" ])))

(* Python counts the pages read; here the page the question does not cite
   is taken off disk, and a dispute that read it would fail. *)
let a_dispute_reads_back_only_the_page_its_question_cites state =
  let quiz = quiz state in
  let session_id, ask_id = chose quiz in
  let other = match (session quiz session_id).material with
    | [ _; other ] -> other.digest
    | reads -> Alcotest.failf "%d reads" (List.length reads) in
  let pages = Q.Log.blobs state Q.Log.Pages in
  Sys.remove (ok "path" (Addon_records.Blobs.path pages other));
  ignore (disputed quiz ~action:"d-1" ~ask_id "plans too")

let the_same_dispute_again_writes_nothing state =
  let quiz = quiz state in
  let _, ask_id = chose quiz in
  let first = disputed quiz ~action:"d-1" ~ask_id "plans too" in
  let events = log_events quiz in
  check_string "same id" first (disputed quiz ~action:"d-1" ~ask_id "plans too");
  check_int "nothing written" events (log_events quiz)

let a_dispute_that_cannot_be_taken_is_refused_and_writes_nothing state =
  let quiz = quiz state in
  let _, ask_id = chose quiz in
  let events = log_events quiz in
  check_string "blank" "a dispute says what is wrong with the grade"
    (dispute_refused "blank note" quiz ~action:"d-0" ~ask_id "  ");
  check_int "nothing written" events (log_events quiz);
  ignore (disputed quiz ~action:"d-1" ~ask_id "plans too");
  let events = log_events quiz in
  check_strings "refusals"
    [ Printf.sprintf "a grade request for %s/q1 is still waiting" ask_id;
      Printf.sprintf "%s/q9 is not an answered question of this package" ask_id;
      "s-0-ask/q1 is not an answered question of this package" ]
    [ dispute_refused "waiting" quiz ~action:"d-2" ~ask_id "again";
      dispute_refused "no such question" quiz ~action:"d-3" ~ask_id ~question_id:"q9" "x";
      dispute_refused "no such ask" quiz ~action:"d-4" ~ask_id:"s-0-ask" "x" ];
  check_int "nothing written" events (log_events quiz)

let a_question_row_offers_a_dispute_exactly_when_the_flow_takes_one state =
  let quiz = quiz state in
  let session_id, ask_id = chose quiz in
  let offer () =
    let row = one "rows" (ok "rows" (Q.Rows.question_rows (session quiz session_id))) in
    Option.map Yojson.Safe.to_string (List.assoc_opt "dispute" row.Q.Row.fields) in
  let expected = Some (Printf.sprintf {|{"ask_id":"%s","question_id":"q1"}|} ask_id) in
  Alcotest.(check (option string)) "offered" expected (offer ());
  ignore (disputed quiz ~action:"d-1" ~ask_id "plans too");
  Alcotest.(check (option string)) "waiting" None (offer ());
  ignore (dispute_refused "waiting" quiz ~action:"d-2" ~ask_id "again");
  quiz.host.grade <- judging ~rationale:"facts only" "incorrect";
  run quiz.host quiz.flow;
  Alcotest.(check (option string)) "offered again" expected (offer ());
  ignore (disputed quiz ~action:"d-2" ~ask_id "again")

let a_dispute_after_a_final_grade_failure_lists_a_new_request state =
  let quiz = quiz state in
  let session_id = wrote quiz in
  quiz.host.grade <- (fun _ -> Some (`Assoc [ "status", `String "outcome_unknown" ]));
  run quiz.host quiz.flow;
  check_int "none listed" 0 (List.length (grade_requests quiz));
  ignore (disputed quiz ~action:"d-1" ~ask_id:(ask_id quiz session_id) "please grade it");
  check_strings "listed" [ ask_id quiz session_id ^ "-grade-q1-1" ] (request_ids (grade_requests quiz))

let an_objection_whose_grade_failed_is_asked_again_with_its_note state =
  let quiz = quiz state in
  let _, ask_id = chose quiz in
  ignore (disputed quiz ~action:"d-1" ~ask_id "plans too");
  quiz.host.grade <- (fun _ -> Some (`Assoc [ "status", `String "outcome_unknown" ]));
  run quiz.host quiz.flow;
  check_int "none listed" 0 (List.length (grade_requests quiz));
  quiz.host.author <- (fun _ -> None);
  ignore (compose ~action:"act-2" ~opened_at:11. quiz);
  check_strings "the note goes along" [ "plans too" ]
    (List.map (fun request -> str (get "note" (get "dispute" (exact_payload request)))) (grade_requests quiz))

let the_same_action_finishes_a_dispute_that_was_cut_off state =
  let quiz = quiz state in
  let _, ask_id = chose quiz in
  (* The dispute line without its grade request, as a torn write leaves it. *)
  ok "append" (Q.Log.append (Q.Log.create state)
    [ Event.Grading (Event.Disputed { ask_id; question_id = "q1"; note = "plans too"; action_request_id = "d-1" }) ]);
  check_int "none listed" 0 (List.length (grade_requests quiz));
  let request_id = disputed quiz ~action:"d-1" ~ask_id "plans too" in
  check_strings "listed" [ request_id ] (request_ids (grade_requests quiz));
  check_string "once" request_id (disputed quiz ~action:"d-1" ~ask_id "plans too");
  check_int "still one" 1 (List.length (grade_requests quiz))

let remove_page state digest =
  Sys.remove (ok "path" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Pages) digest))

let sent_along quiz =
  let dispute = get "dispute" (exact_payload (one "grade requests" (grade_requests quiz))) in
  str (get "note" dispute) :: List.map (fun r -> str (get "text" r)) (items (get "records" dispute))

let a_missing_page_does_not_stop_the_quiz_after_an_ungraded_objection ~cited state =
  let quiz = quiz state in
  let first, _ = chose quiz in
  quiz.host.board <- quiz.host.board @ [ post 4 "a lane holds one worker"; post 5 "a grant names a source";
                                         post 6 "a cursor marks the last page" ];
  let second = asked ~action:"act-2" quiz [ first_quote ] in
  answer quiz second [ R.Chose [ "a" ] ];
  ignore (disputed quiz ~action:"d-1" ~ask_id:(ask_id quiz second) "plans too");
  quiz.host.grade <- status "outcome_unknown";
  run quiz.host quiz.flow;
  check_int "none listed" 0 (List.length (grade_requests quiz));
  let digests session_id =
    List.map (fun (read : Event.Material_read.t) -> read.digest) (session quiz session_id).material in
  (* A page of another quiz, and one of this quiz: the page that the question
     cites, or the other one. *)
  remove_page state (List.hd (digests first));
  remove_page state (List.nth (digests second) (if cited then 0 else 1));
  quiz.flow <- Flow.create ~state ~prompts ~fits:all_fit;
  ignore (compose ~action:"act-3" ~opened_at:12. quiz);
  check_strings "the note, and the record while it is kept"
    ("plans too" :: (if cited then [] else [ "a lane holds one worker" ])) (sent_along quiz);
  let dispute = get "dispute" (exact_payload (one "grade requests" (grade_requests quiz))) in
  check_strings "the record that is missing" (if cited then [ "p-4" ] else [])
    (match get "missing_records" dispute with
     | `Null -> []
     | sources -> List.map (fun source -> str (get "pin" source)) (items sources))

let a_cut_off_dispute_names_the_request_of_the_next_quiz ~judged state =
  let quiz = quiz state in
  let _, ask_id = chose quiz in
  ok "append" (Q.Log.append (Q.Log.create state)
    [ Event.Grading (Event.Disputed { ask_id; question_id = "q1"; note = "plans too"; action_request_id = "d-1" }) ]);
  quiz.host.author <- (fun _ -> None);
  ignore (compose ~action:"act-2" ~opened_at:11. quiz);
  let request_id = one "grade requests" (request_ids (grade_requests quiz)) in
  quiz.host.grade <- (if judged then judging "incorrect" else status "outcome_unknown");
  run quiz.host quiz.flow;
  let events = log_events quiz in
  check_string "the finished request" request_id (disputed quiz ~action:"d-1" ~ask_id "plans too");
  check_string "again" request_id (disputed quiz ~action:"d-1" ~ask_id "plans too");
  check_int "nothing written" events (log_events quiz)

(* -- Asking an item again. -- *)

let a_session_with_no_new_record_still_asks_a_missed_item_again state =
  let quiz = quiz state in
  ignore (chose ~choice:"b" quiz);
  let missed = one "items" (ok "items" (Grading.items (sessions quiz))) in
  let seen = seen_by quiz (fun payload ->
      let item = one "payload items" (items (get "items" payload)) in
      let source = List.hd (items (get "sources" item)) in
      Some (`Assoc [ "status", `String "answered"; "slot", `String "s"; "output", `Assoc [ "questions", `List [
          draft ~reask:[ str (get "item_id" item) ] source (str (get "quote" source)) ] ] ])) in
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_int "no material" 0 (List.length (items (get "material" (one "author requests" !seen))));
  check_string "asked" "asked" (state_of quiz second);
  let posed = one "posed" (session quiz second).posed in
  check_string "item" missed.item_id posed.item_id;
  let texts sources = List.map (fun source -> Yojson.Safe.to_string (Addon_records.Source.to_json source)) sources in
  check_strings "sources" (texts missed.sources) (texts posed.sources)

let told_items seen =
  List.map (fun item -> str (get "item_id" item)) (items (get "items" (one "author requests" !seen)))

(* The first quiz is on the screen without an answer. The author of the next
   one is not told of its item, and a question that asks it again is dropped.
   After the answer the item is told and asked again. *)
let an_item_is_asked_again_only_after_its_answer state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  let item_id = (one "posed" (session quiz first).posed).item_id in
  quiz.host.board <- quiz.host.board @ [ post 4 "a lane holds one worker" ];
  let again payload = draft ~reask:[ item_id ] (material payload 0) "a lane holds" in
  let seen = seen_by quiz (answering [ again ]) in
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_strings "not told" [] (told_items seen);
  check_string "dropped" (failure_json "no_question_passed" []) (failure quiz second);
  check_string "still open" "asked" (state_of quiz first);
  answer quiz first [ R.Chose [ "b" ] ];
  let seen = seen_by quiz (answering [ again ]) in
  let third = compose ~action:"act-3" quiz in
  run quiz.host quiz.flow;
  check_strings "told" [ item_id ] (told_items seen);
  check_string "asked again" item_id (one "posed" (session quiz third).posed).item_id

let a_session_with_only_open_questions_has_nothing_to_ask state =
  let quiz = quiz state in
  ignore (asked quiz [ first_quote ]);
  let seen = seen_by quiz (status "invalid_output") in
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_string "failure" (failure_json "no_material" []) (failure quiz second);
  check_int "author requests" 0 (List.length !seen)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_flow" [
    "compose", [
      case "posed is on disk before the ask is listed" posed_is_on_disk_before_the_ask_is_listed;
      case "the author sees every read record" the_author_sees_every_read_record;
      case "a quote missing from the record drops the question" a_quote_missing_from_the_record_drops_the_question;
      case "a citation of a record never read drops the question" a_citation_of_a_record_never_read_drops_the_question;
      case "a key outside the choices or two keys on single"
        a_key_outside_the_choices_or_two_keys_on_single_drops_the_question;
      case "drafts beyond the requested count are dropped" drafts_beyond_the_requested_count_are_dropped;
      case "invalid output fails without a new author request"
        (an_author_failure_ends_the_session_without_a_new_request "invalid_output");
      case "output limit fails without a new author request"
        (an_author_failure_ends_the_session_without_a_new_request "output_limit_reached");
      case "no material fails without an author request" no_material_fails_without_an_author_request;
      case "a refused read fails the session" a_refused_read_fails_the_session;
    ];
    "grading", [
      case "a written answer lists one grade request" a_written_answer_lists_one_grade_request_with_the_key_labels;
      case "a judgment decides the verdict" a_judgment_decides_the_verdict_and_ends_the_request;
      case "a void judgment is no attempt" a_void_judgment_takes_the_question_out_of_the_attempts;
      case "a whitespace rationale is the output's failure" a_rationale_of_only_whitespace_is_kept_as_the_outputs_failure;
      case "an output limit keeps the answer waiting" grade_output_limit_preserves_the_waiting_answer;
      case "a final failure waits until the next compose" a_final_failure_waits_until_the_next_compose;
      case "a restarted worker lists the same grade request" a_restarted_worker_lists_the_same_grade_request;
      case "a grade request that cannot fit ends at once" a_grade_request_that_cannot_fit_the_frame_ends_at_once;
      case "an answer without grading is asked at the next compose"
        a_written_answer_with_no_grading_is_asked_at_the_next_compose;
      case "every failed grade is asked again in one compose" every_failed_grade_is_asked_again_in_one_compose;
      case "text the log cannot keep is refused at the boundary" text_the_log_cannot_keep_is_refused_at_the_boundary;
      case "a choice or a skip needs no grade request" a_choice_or_a_skip_needs_no_grade_request;
    ];
    "rubrics", [
      case "a text question is graded by its rubric" a_text_question_is_asked_with_no_choices_and_graded_by_its_rubric;
      case "a skipped text question is a miss" a_skipped_text_question_is_a_miss;
      case "a choice answer to a text question is refused" a_choice_answer_to_a_text_question_is_refused;
      Alcotest.test_case "each mode keeps its own shape" `Quick each_mode_keeps_its_own_shape;
    ];
    "disputes", [
      case "a disputed choice is graded again" a_disputed_choice_is_graded_again_and_the_judgment_overrides_the_key;
      case "a dispute reads back only the cited page" a_dispute_reads_back_only_the_page_its_question_cites;
      case "the same dispute again writes nothing" the_same_dispute_again_writes_nothing;
      case "an objection whose grade failed keeps its note" an_objection_whose_grade_failed_is_asked_again_with_its_note;
      case "the same action finishes a dispute that was cut off" the_same_action_finishes_a_dispute_that_was_cut_off;
      case "a missing page does not stop the next quiz"
        (a_missing_page_does_not_stop_the_quiz_after_an_ungraded_objection ~cited:false);
      case "a missing cited page does not stop the next quiz"
        (a_missing_page_does_not_stop_the_quiz_after_an_ungraded_objection ~cited:true);
      case "a cut off dispute names a failed request" (a_cut_off_dispute_names_the_request_of_the_next_quiz ~judged:false);
      case "a cut off dispute names a judged request" (a_cut_off_dispute_names_the_request_of_the_next_quiz ~judged:true);
      case "a dispute that cannot be taken writes nothing" a_dispute_that_cannot_be_taken_is_refused_and_writes_nothing;
      case "a row offers a dispute exactly when the flow takes one"
        a_question_row_offers_a_dispute_exactly_when_the_flow_takes_one;
      case "a dispute after a final failure lists a new request" a_dispute_after_a_final_grade_failure_lists_a_new_request;
    ];
    "repetition", [
      case "a session with no new record asks a missed item again"
        a_session_with_no_new_record_still_asks_a_missed_item_again;
      case "an item is asked again only after its answer" an_item_is_asked_again_only_after_its_answer;
      case "a session with only open questions has nothing to ask"
        a_session_with_only_open_questions_has_nothing_to_ask;
    ];
  ]
