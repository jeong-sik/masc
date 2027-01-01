(* Compose through the worker, carry the requests through the host, answer,
   and observe the score. The operator's real log is never opened here. *)
module H = Operator_quiz_fake_host
open H
module W = Operator_quiz_worker_harness
module Study = Q.Parts.Study
module R = Q.Parts.Response

let check_json = Alcotest.(check (testable Yojson.Safe.pp Yojson.Safe.equal))
let check_bool = Alcotest.(check bool)
let check_string = Alcotest.(check string)
let request mode count = [ "kind", `String "compose"; "mode", `String mode; "questions", `Int count ]
let review worker id = W.act worker id (request "review" 1)
let field name row = get name (get "fields" row)
let measure name output = field name (one "measures" (W.rows output "quiz/measures"))
let fraction n d = `Assoc [ "n", `Int n; "d", `Int d ]

let only_single_after_restart state =
  let quiz = quiz state in
  quiz.host.board <- [ post 6399 "outside the window"; post 6400 "the ledger records facts"; post 7900 "new work" ];
  let mode = Study.Read { format = Quick; initial_window_hours = Some 1 } in
  let first = compose ~mode ~opened_at:10_000. ~questions:2 quiz in
  run quiz.host quiz.flow;
  let author = one "author" (listing quiz) in
  let payload = exact_payload author in
  W.check_strings "inclusive first window" [ "p-6400"; "p-7900" ] (pins_of payload);
  check_string "requested form" "quick" (str (get "mode" payload));
  quiz.flow <- Flow.create ~state ~prompts ~fits:all_fit;
  quiz.host.author <- answering [
    (fun p -> text_draft (material p 0) "the ledger records facts");
    (fun p -> draft ~mode:"multi" (material p 0) "records");
    (fun p -> merge (first_quote p) [ "sources", `List [] ]);
    (fun p -> merge (first_quote p) [ "explanation", `String " " ]);
    first_quote ];
  run quiz.host quiz.flow;
  let question = one "one suitable question" (items (get "questions" (one "ask" (listing quiz)))) in
  check_string "single choice" "single" (str (get "mode" question));
  check_bool "offers choices" true (items (get "choices" question) <> []);
  check_bool "a mismatched retry cannot change the mode" true
    (Result.is_error (Flow.compose quiz.flow ~action_request_id:"act-1" ~questions:2 ~binding ~opened_at:10_000.));
  check_string "same launch" first (compose ~mode ~opened_at:10_000. ~questions:2 quiz);
  let next = compose ~mode ~action:"next" ~opened_at:100_000. quiz in
  let start = first_of quiz next in
  check_json "the next read uses the last covered record" (`String (quiz.host.cursor 2)) (get "after" start);
  check_json "no rolling lookback" `Null (get "since" start)

let an_empty_first_read_can_be_widened state =
  let quiz = quiz state in
  quiz.host.board <- [post 6400 "the ledger records facts"];
  let first = compose ~opened_at:9000. quiz in
  run quiz.host quiz.flow;
  check_string "nothing since launch" "failed" (state_of quiz first);
  let mode = Study.Read { format = Mixed; initial_window_hours = Some 1 } in
  let second = compose ~action:"earlier" ~mode ~opened_at:10_000. quiz in
  run quiz.host quiz.flow;
  W.check_strings "the chosen window reaches the older post" [ "p-6400" ]
    (pins_of (exact_payload (first_of quiz second)))

let review_does_not_replace_an_active_reader state =
  let quiz = quiz state in
  let first = asked ~questions:3 quiz [
    first_quote; (fun p -> draft (material p 1) "keepers"); (fun p -> draft (material p 2) "an open") ] in
  answer ~at:10. quiz first [ R.Chose [ "a" ]; R.Skipped; R.Chose [ "b" ] ];
  let writer = compose ~action:"write" ~opened_at:20. quiz in
  let read = first_of quiz writer in
  let start_review () = compose ~action:"review" ~mode:(Study.Review ()) ~questions:3 quiz in
  let next = start_review () in
  let ask = first_of quiz next in
  check_json "the same read is still due" read (first_of quiz writer);
  check_string "the reader stays active" "writing" (state_of quiz writer);
  let prior = List.drop 1 (session quiz first).posed and repeated = (session quiz next).posed in
  let item (p : Q.Event.Posed.t) = p.item_id, p.sources, p.key, p.explanation in
  check_bool "only the miss and the skip, with original pins and keys" true
    (List.map item prior = List.map item repeated);
  check_bool "the original ask is distinct" true (ask_id quiz next <> ask_id quiz first);
  W.check_strings "the answer uses fresh local question ids" [ "q1"; "q2" ]
    (List.map (fun q -> str (get "question_id" q)) (items (get "questions" ask)));
  List.iter (fun question ->
      List.iter (fun key -> check_json "no solution in an ask" `Null (get key question))
        [ "key"; "explanation"; "sources" ]) (items (get "questions" ask));
  quiz.flow <- Flow.create ~state ~prompts ~fits:all_fit;
  check_string "the same action does not reselect" next (start_review ());
  check_json "the same pending questions" ask (first_of quiz next);
  let worker = W.start state in
  ignore (W.observe worker);
  check_json "no duplicate open questions" (`String "empty") (get "review" (get "result" (review worker "busy")));
  let answers = answered ~at:86_410. quiz next [ R.Chose [ "a" ]; R.Chose [ "a" ] ] in
  check_bool "answered" true (ok "deliver" (deliver quiz ask answers));
  let output = W.observe worker in
  check_json "two recovered on another day" (fraction 2 2) (measure "recovery" output);
  check_json "three correct out of five" (fraction 3 5) (measure "score" output);
  check_bool "debt cleared" true (W.rows output "quiz/review" = []);
  check_json "only the original read is pending" read (one "next read" (listing quiz))

let written_review_waits_for_judgment state =
  let worker = W.start state and host = W.host_with_posts () in
  ignore (W.observe worker);
  let empty = review worker "empty" in
  check_json "no fabricated session" (`Int 0) (measure "sessions" (get "output" empty));
  check_bool "no records or model needed" true (W.requests worker = []);
  let note = "The observed event is the evidence behind the choice." in
  host.author <- answering [ first_quote; (fun p ->
    merge (text_draft (material p 0) "the ledger records facts") [ "explanation", `String note ]) ];
  ignore (W.act worker "write" (request "explain" 1));
  W.run_host worker host;
  let ask = one "written question" (W.requests worker) in
  let question = one "question" (items (get "questions" ask)) in
  check_json "no choices" (`List []) (get "choices" question);
  check_json "no note yet" `Null (get "explanation" question);
  check_bool "no reveal row yet" true (W.rows (W.observe worker) "quiz/questions" = []);
  W.answer_ask host ask (R.to_json (R.Wrote "plans"));
  W.run_host worker host;
  check_json "still waiting" (`String "empty") (get "review" (get "result" (review worker "waiting")));
  let grade = one "only grading is due" (W.requests worker) in
  check_json "written grade" (`String "grade") (get "output" grade);
  host.grade <- judging ~rationale:"The account describes facts." "incorrect";
  W.run_host worker host;
  let output = W.observe worker in
  let reveal = one "reveal" (W.rows output "quiz/questions") in
  let missed = one "miss" (W.rows output "quiz/review") in
  check_json "teaching note" (`String note) (field "explanation" reveal);
  check_json "review note" (`String note) (field "explanation" missed);
  check_json "the first empty action remains empty" (get "result" empty) (get "result" (review worker "empty"));
  let repeated = review worker "again" in
  check_json "a fresh action can review it" (`String "asked") (get "review" (get "result" repeated));
  let retry = one "a direct review, no model" (W.requests worker) in
  check_json "same question" (get "questions" ask) (get "questions" retry);
  W.answer_ask host retry (R.to_json (R.Wrote "facts"));
  host.grade <- judging "correct";
  W.run_host worker host;
  let final = W.observe worker in
  check_bool "a correct explanation closes the item" true (W.rows final "quiz/review" = []);
  check_json "each attempt counts once" (fraction 1 2) (measure "score" final)

let tightened = merge board [ "visibilities", strings [ "unlisted" ] ]
let tightened_binding = ("records", `List [ tightened ]) :: List.remove_assoc "records" W.binding_json

let reusing_a_source_id_cannot_reuse_its_old_grant state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  answer quiz first [ R.Skipped ];
  let binding = binding_of [ tightened ] in
  let no_review = Flow.compose ~mode:(Study.Review ()) quiz.flow ~action_request_id:"empty"
    ~questions:1 ~binding ~opened_at:50. in
  check_bool "old question no longer eligible" true (no_review = Ok Flow.Nothing_due);
  let fresh = compose ~binding ~action:"fresh" ~opened_at:100. quiz in
  let read = first_of quiz fresh in
  check_json "new source, fresh window" (`Float 100.) (get "since" read);
  quiz.host.board <- [ merge (post 130 "new grant") [ "visibility", `String "unlisted" ] ];
  quiz.host.author <- (fun _ -> None);
  run quiz.host quiz.flow;
  let input = exact_payload (first_of quiz fresh) in
  check_json "the old source is absent from mixed history" (`List []) (get "items" input);
  W.check_strings "the new records remain eligible" [ "p-130" ] (pins_of input)

let pending_author_requires_the_original_scope state =
  let worker = W.start state and host = W.host_with_posts () in
  ignore (W.observe worker);
  ignore (W.compose worker "start");
  W.run_host worker host;
  let pending = one "original author request" (W.requests worker) in
  let reopened = W.start state in
  let withheld () = check_bool "author not exposed" true
      (Result.is_error (W.State.host_requests reopened (`Assoc []))) in
  withheld ();
  ignore (W.observe ~binding:tightened_binding reopened);
  withheld ();
  check_bool "cannot consume a result under a different grant" true
    (Result.is_error (W.State.host_result reopened (`Assoc [ "request_id", get "request_id" pending;
       "result", `Assoc [ "status", `String "invalid_output" ] ])));
  ignore (W.observe reopened);
  check_json "restoring the grant restores the original request" pending (one "author" (W.requests reopened));
  let invalid = merge (`Assoc W.binding_json) [ "records", `List [] ] in
  ignore (W.refused reopened "lane_observe"
            (`Assoc [ "context", W.context; "binding", invalid; "sources", `List [] ]));
  withheld ();
  ignore (W.observe ~binding:tightened_binding reopened);
  ignore (review reopened "practice");
  withheld ();
  ignore (W.compose reopened "read-current");
  let fresh = one "only the replacement round is pending" (W.requests reopened) in
  check_json "read fresh material with the active grant" (`String "read_records") (get "kind" fresh);
  check_json "new source scope starts without the old cursor" `Null (get "after" fresh);
  check_json "start at the new round" (`Float W.opened_at) (get "since" fresh)

let a_revoked_grant_withholds_the_grade_not_the_answer state =
  let worker = W.start state and host = W.host_with_posts () in
  ignore (W.observe worker);
  host.author <- answering [ (fun p -> text_draft (material p 0) "the ledger records facts") ];
  ignore (W.act worker "write" (request "explain" 1));
  W.run_host worker host;
  let ask = one "already asked" (W.requests worker) in
  ignore (W.observe ~binding:tightened_binding worker);
  W.answer_ask host ask (R.to_json (R.Wrote "facts"));
  W.run_host worker host;
  check_bool "no prompt sent under the changed grant" true (W.requests worker = []);
  let row = one "answer" (W.rows (W.observe ~binding:tightened_binding worker) "quiz/questions") in
  check_json "answer retained" (R.to_json (R.Wrote "facts")) (field "response" row);
  check_json "not scored" (`String "awaiting_judgment") (field "verdict" row);
  check_json "held for permission" (`String "grants_changed") (get "state" (get "delivery" (field "grading" row)));
  ignore (W.observe worker);
  let grade = one "authorized again" (W.requests worker) in
  check_json "same grade request" (get "request_id" (field "grading" row)) (get "request_id" grade);
  host.grade <- judging "correct";
  W.run_host worker host;
  let completed = W.observe ~binding:tightened_binding worker in
  check_json "counted once" (fraction 1 1) (measure "score" completed);
  check_json "no dispute offered without the grant" `Null
    (field "dispute" (one "answer" (W.rows completed "quiz/questions")));
  let disputed = W.act worker "dispute" [ "kind", `String "dispute"; "ask_id", get "request_id" ask;
    "question_id", `String "q1"; "note", `String "review the premise" ] in
  check_json "a manual dispute cannot resend the source" (`String "failed_before_effect") (get "status" disputed)

let a_grade_in_flight_needs_the_original_grants state =
  let worker = W.start state and host = W.host_with_posts () in
  let ask = W.asked worker host in
  W.answer_ask host ask (R.to_json (R.Chose [ "b" ]));
  W.run_host worker host;
  let appeal () = W.act worker "appeal" [ "kind", `String "dispute"; "ask_id", get "request_id" ask;
    "question_id", `String "q1"; "note", `String "plans are also recorded" ] in
  check_json "dispute opened" (`String "confirmed") (get "status" (appeal ()));
  let grade = one "pending grade" (W.requests worker) in
  host.grade <- judging "correct";
  let result = match host.produce grade with
    | Some result -> result
    | None -> Alcotest.fail "missing grade result" in
  let delivery = `Assoc [ "request_id", get "request_id" grade; "result", result ] in
  let deliver_grade () = get "accepted" (W.ok worker "lane_host_result" delivery) in
  ignore (W.observe ~binding:tightened_binding worker);
  check_json "no replay under changed grants" (`String "failed_before_effect") (get "status" (appeal ()));
  check_bool "no grade listed" true (W.requests worker = []);
  check_json "a late grade stays unconsumed" (`Bool false) (deliver_grade ());
  ignore (W.observe worker);
  check_json "same grade after restoration" grade (one "restored grade" (W.requests worker));
  check_json "retained result accepted" (`Bool true) (deliver_grade ());
  check_json "no second consumption" (`Bool false) (deliver_grade ());
  check_json "one corrected answer" (fraction 1 1) (measure "score" (W.observe worker))

let invalid_modes_never_write state =
  let worker = W.start state in
  ignore (W.observe worker);
  List.iteri (fun n action ->
    let result = W.act worker (string_of_int n) action in
    check_json "rejected" (`String "failed_before_effect") (get "status" result))
    [ request "typo" 1; [ "mode", `Null; "kind", `String "compose"; "questions", `Int 1 ];
      ("initial_window_hours", `Int 0) :: request "quick" 1;
      ("initial_window_hours", `String "3") :: request "explain" 1;
      ("initial_window_hours", `Int 1) :: request "review" 1 ];
  check_bool "no queued work" true (W.requests worker = []);
  check_json "no sessions" (`Int 0) (measure "sessions" (W.observe worker))

let a_large_mastered_item_leaves_room_for_fresh_records state =
  let quiz = quiz state in
  let frame = 4096 in
  let long = String.make (frame + 1) 'p' in
  quiz.host.board <- [ post 1 long; post 2 "the ledger records facts" ];
  let prior = asked ~questions:2 quiz [
    (fun p -> draft (material p 0) long);
    (fun p -> draft (material p 1) "the ledger records facts") ] in
  answer quiz prior [ R.Chose [ "a" ]; R.Skipped ];
  let fits request = W.Worker.Reply.listing_bytes request <= frame in
  quiz.flow <- Flow.create ~state ~prompts ~fits;
  quiz.host.author <- (fun _ -> None);
  quiz.host.board <- quiz.host.board @ [ post 3 "new context" ];
  let next = compose ~action:"next" quiz in
  run quiz.host quiz.flow;
  let request = first_of quiz next in
  let input = exact_payload request in
  check_bool "the reduced author request fits" true (fits request);
  W.check_strings "kept the fresh source" [ "p-3" ] (pins_of input);
  let retained = one "miss remains" (items (get "items" input)) in
  check_json "only the miss" (`String "skipped") (get "latest" retained);
  check_bool "reported the actual history seen by the author" true
    ((session quiz next).history_scope = Some Q.Parts.History_scope.Open_debt_only);
  let old = match (session quiz prior).posed with
    | [ mastered; _ ] -> mastered.item_id
    | _ -> Alcotest.fail "expected a mastered question and a miss" in
  let forge payload = draft ~reask:[ old ] (material payload 0) "new context" in
  quiz.host.author <- answering [ forge; first_quote ];
  run quiz.host quiz.flow;
  let posed = one "fresh question" (session quiz next).posed in
  check_bool "cannot attach fresh material to an omitted item" true
    (not (String.equal old posed.item_id))

let dispute_as_incorrect state choice =
  let worker = W.start state and host = W.host_with_posts () in
  let ask = W.asked worker host in
  W.answer_ask host ask (R.to_json (R.Chose [ choice ]));
  W.run_host worker host;
  let disputed = W.act worker "dispute" [ "kind", `String "dispute"; "ask_id", get "request_id" ask;
    "question_id", `String "q1"; "note", `String "the expectation looks wrong" ] in
  check_json "dispute submitted" (`String "confirmed") (get "status" disputed);
  check_json "not while under appeal" (`String "empty") (get "review" (get "result" (review worker "before")));
  host.grade <- judging "incorrect";
  W.run_host worker host;
  worker

let a_disputed_miss_cannot_reuse_the_contested_key state =
  let worker = dispute_as_incorrect state "b" in
  check_json "eligible after the reviewer confirms it" (`String "asked")
    (get "review" (get "result" (review worker "after")))

let an_overturned_choice_key_is_not_taught_again state =
  let worker = dispute_as_incorrect state "a" in
  check_json "the grade changed" (fraction 0 1) (measure "score" (W.observe worker));
  check_json "the original choice key is no longer valid" (`String "empty")
    (get "review" (get "result" (review worker "after")))

let corrupt_grant_identity_refuses_future_actions state =
  let quiz = quiz state in
  ignore (compose quiz);
  let log = log_path quiz in
  let opening = Yojson.Safe.from_string (read_file log) in
  let study = merge (get "study" opening) [ "scopes", `Assoc [ "board", `String "broken" ] ] in
  let broken = Yojson.Safe.to_string (merge opening [ "study", study ]) ^ "\n" in
  write_file log broken;
  check_bool "cannot issue a request from damaged authority" true (Result.is_error (listing_result quiz));
  check_bool "cannot replace the evidence with a fresh session" true
    (Result.is_error (Flow.compose quiz.flow ~action_request_id:"replace" ~questions:1 ~binding ~opened_at:100.));
  check_string "log untouched" broken (read_file log)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_study" [
    "open book", Operator_quiz_study_notes.cases;
    "repository file versions", Operator_quiz_file_versions.cases;
    "review grants", Operator_quiz_review_grants.cases;
    "selection", [
      case "the first window and question form survive a restart" only_single_after_restart;
      case "widening the first window after an empty read" an_empty_first_read_can_be_widened;
      case "opening a review leaves the current read intact" review_does_not_replace_an_active_reader;
      case "a written review waits for grading" written_review_waits_for_judgment;
      case "malformed modes or windows have no effect" invalid_modes_never_write;
      case "large prior attempts leave room for fresh material" a_large_mastered_item_leaves_room_for_fresh_records;
      case "a disputed miss waits for the verdict" a_disputed_miss_cannot_reuse_the_contested_key;
      case "an overturned choice key stays out of review" an_overturned_choice_key_is_not_taught_again;
    ];
    "grants", [
      case "changed permissions reset cursors and author history" reusing_a_source_id_cannot_reuse_its_old_grant;
      case "dispatch and delivery recheck the current grants" pending_author_requires_the_original_scope;
      case "revocation withholds grading while keeping answers" a_revoked_grant_withholds_the_grade_not_the_answer;
      case "a pending appeal checks grants again on replay and delivery" a_grade_in_flight_needs_the_original_grants;
      case "a damaged grant identity stops the next session" corrupt_grant_identity_refuses_future_actions;
    ];
  ]
