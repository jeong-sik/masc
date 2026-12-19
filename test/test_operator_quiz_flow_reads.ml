(* masc.operator_quiz Flow, the OCaml form of addons/operator-quiz/quiz_flow.py
   (test_operator_quiz_flow.py): sessions, and where each one starts reading
   each record source. *)

open Operator_quiz_fake_host
module R = Q.Parts.Response

let check_strings = Alcotest.(check (list string))
let check_string = Alcotest.(check string)
let check_int = Alcotest.(check int)
let both = binding_of [ board; wiki ]

(* Where a session began reading each record source, as the JSON of the
   request's [after] and, when it reads from a time, [since]. *)
let starts quiz session_id =
  let first = Hashtbl.create 4 in
  List.iter (fun request ->
    let source_id = str (get "source_id" request) in
    if not (Hashtbl.mem first source_id) then
      Hashtbl.replace first source_id
        (Yojson.Safe.to_string (`Assoc (List.filter (fun (key, _) -> key = "after" || key = "since")
                                          (match request with `Assoc fields -> fields | _ -> [])))))
    (reads_of quiz session_id);
  List.sort compare (Hashtbl.fold (fun source start out -> (source ^ " " ^ start) :: out) first [])

let states quiz ids = List.map (state_of quiz) ids
let asks_first quiz = ignore (asked quiz [ first_quote ])

(* -- Sessions. -- *)

let a_second_compose_supersedes_a_writing_session state =
  let quiz = quiz state in
  let first = compose ~action:"act-1" quiz in
  let request = one "listing" (listing quiz) in
  let second = compose ~action:"act-2" quiz in
  check_string "superseded" "superseded" (state_of quiz first);
  Alcotest.(check bool) "only the second" true
    (List.for_all (fun r -> starts_with (str (get "request_id" r)) second) (listing quiz));
  let before = read_file (log_path quiz) in
  Alcotest.(check bool) "not taken" false (ok "deliver" (deliver quiz request (produced quiz request)));
  check_string "nothing written" before (read_file (log_path quiz))

let the_same_compose_twice_opens_one_session state =
  let quiz = quiz state in
  check_string "same id" (compose ~action:"act-1" quiz) (compose ~action:"act-1" quiz);
  check_int "one session" 1 (List.length (sessions quiz))

let a_compose_leaves_an_asked_session_untouched state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  let second = compose ~action:"act-2" quiz in
  check_string "asked" "asked" (state_of quiz first);
  Alcotest.(check bool) "ask listed" true
    (List.mem (ask_id quiz first) (List.map (fun r -> str (get "request_id" r)) (listing quiz)));
  quiz.host.board <- quiz.host.board @ [ post 4 "a later fact" ];
  run quiz.host quiz.flow;
  check_strings "both asked" [ "asked"; "asked" ] (states quiz [ first; second ]);
  Alcotest.(check bool) "two asks" false (String.equal (ask_id quiz first) (ask_id quiz second))

let a_new_session_reads_from_the_cursor_of_the_last_asked_session state =
  let quiz = quiz state in
  asks_first quiz;
  quiz.host.board <- quiz.host.board @ [ post 4 "the next decision" ];
  let second = compose ~action:"act-2" quiz in
  let seen = seen_by quiz (status "invalid_output") in
  run quiz.host quiz.flow;
  check_strings "start" [ {|board {"after":"000002"}|} ] (starts quiz second);
  check_strings "material" [ "p-4" ] (pins_of (List.hd !seen))

let the_first_session_reads_only_what_was_made_since_the_quiz_began state =
  let quiz = quiz state in
  let session_id = compose ~opened_at:3.5 quiz in
  quiz.host.board <- quiz.host.board @ [ post 5 "a decision made after the quiz was turned on" ];
  let seen = seen_by quiz (status "outcome_unknown") in
  run quiz.host quiz.flow;
  check_strings "start" [ {|board {"after":null,"since":3.5}|} ] (starts quiz session_id);
  check_strings "material" [ "p-5" ] (pins_of (List.hd !seen))

let a_later_session_with_no_asked_session_reads_since_the_first_one state =
  let quiz = quiz state in
  ignore (compose ~opened_at:3.5 quiz);
  quiz.host.board <- quiz.host.board @ [ post 5 "a decision made after the quiz was turned on" ];
  quiz.host.author <- status "outcome_unknown";
  run quiz.host quiz.flow;
  let second = compose ~action:"act-2" ~opened_at:10. quiz in
  let seen = seen_by quiz (status "outcome_unknown") in
  run quiz.host quiz.flow;
  check_strings "start" [ {|board {"after":null,"since":3.5}|} ] (starts quiz second);
  check_strings "material" [ "p-5" ] (pins_of (List.hd !seen))

let material_of_a_failed_session_is_read_again state =
  let quiz = quiz state in
  ignore (compose quiz);
  quiz.host.author <- status "outcome_unknown";
  run quiz.host quiz.flow;
  let second = asked ~action:"act-2" quiz [ first_quote ] in
  check_string "after" "none" (after (List.hd (reads_of quiz second)))

let an_ask_refused_by_rule_fails_the_asked_session state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  let ask_id = ask_id quiz session_id in
  Hashtbl.replace quiz.host.answers ask_id (`Assoc [ "status", `String "not_allowed"; "reason", `String "no [world.asks]" ]);
  run quiz.host quiz.flow;
  check_string "failure" (failure_json "not_allowed" [ "request_id", `String ask_id; "reason", `String "no [world.asks]" ])
    (failure quiz session_id);
  check_int "nothing listed" 0 (List.length (listing quiz))

let an_answer_that_leaves_a_question_out_is_not_accepted state =
  let quiz = quiz state in
  let session_id = asked quiz ~questions:2 [ first_quote; (fun p -> draft (material p 1) "keepers choose") ] in
  let partial = `Assoc [ "status", `String "answered"; "responder", `Assoc [ "surface", `String "dashboard" ];
                         "answered_at", `Float 1.;
                         "answers", `List [ `Assoc [ "question_id", `String "q1";
                                                     "response", `Assoc [ "kind", `String "skipped" ] ] ] ] in
  ignore (refused_with "partial" (Flow.deliver quiz.flow ~request_id:(ask_id quiz session_id) partial));
  check_string "still asked" "asked" (state_of quiz session_id)

let a_withdrawn_ask_is_not_a_result_this_package_takes state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  let withdrawn = `Assoc [ "status", `String "withdrawn"; "reason", `String "x"; "withdrawn_at", `Float 1. ] in
  ignore (refused_with "withdrawn" (Flow.deliver quiz.flow ~request_id:(ask_id quiz session_id) withdrawn));
  check_string "still asked" "asked" (state_of quiz session_id)

let a_draft_the_log_cannot_keep_is_dropped_alone state =
  let quiz = quiz state in
  let session_id = asked quiz ~questions:3 [
      (fun p -> merge (first_quote p) [ "topic", `String " " ]);
      (fun p -> draft (material p 0) " ");
      (fun p -> draft (material p 1) "keepers choose") ] in
  check_string "asked" "asked" (state_of quiz session_id);
  check_strings "posed" [ "q1" ] (List.map (fun (p : Q.Event.Posed.t) -> p.question_id) (session quiz session_id).posed);
  Alcotest.(check (list int)) "rejected" [ 0; 1 ]
    (List.map (fun (r : Q.Event.Draft_rejected.t) -> r.index) (session quiz session_id).rejected)

let the_writing_session_is_listed_before_open_asks state =
  let quiz = quiz state in
  asks_first quiz;
  ignore (compose ~action:"act-2" quiz);
  check_strings "kinds" [ "read_records"; "ask" ] (List.map (fun r -> str (get "kind" r)) (listing quiz))

(* -- Where a session starts reading. -- *)

let a_cursor_the_host_refused_is_not_used_again state =
  let quiz = quiz state in
  asks_first quiz;
  refuse_reads quiz ~when_:(fun r -> after r = "000002") "cursor is not reached";
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_string "failed" "failed" (state_of quiz second);
  check_string "after" "none" (after (first_of quiz (compose ~action:"act-3" quiz)))

let a_session_that_asked_and_then_failed_still_gives_its_cursor state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  Hashtbl.replace quiz.host.answers (ask_id quiz first)
    (`Assoc [ "status", `String "not_allowed"; "reason", `String "no [world.asks]" ]);
  run quiz.host quiz.flow;
  check_string "failed" "failed" (state_of quiz first);
  check_string "after" "000002" (after (first_of quiz (compose ~action:"act-2" quiz)))

let two_asked quiz =
  let first = asked quiz [ first_quote ] in
  quiz.host.board <- quiz.host.board @ [ post 4 "the next decision"; post 5 "a decision after that one" ];
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_strings "both asked" [ "asked"; "asked" ] (states quiz [ first; second ]);
  (first, second)

let of_two_sessions_that_asked_the_later_one_gives_the_cursor state =
  let quiz = quiz state in
  ignore (two_asked quiz);
  check_string "after" "000004" (after (first_of quiz (compose ~action:"act-3" quiz)))

let a_session_that_failed_before_asking_does_not_hide_the_cursor_before_it state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  quiz.host.board <- quiz.host.board @ [ post 4 "the next decision" ];
  quiz.host.author <- status "outcome_unknown";
  let failed = List.map (fun action -> let id = compose ~action quiz in run quiz.host quiz.flow; id)
      [ "act-2"; "act-3"; "act-4" ] in
  check_strings "states" [ "asked"; "failed"; "failed"; "failed" ] (states quiz (first :: failed));
  check_string "after" "000002" (after (first_of quiz (compose ~action:"act-5" quiz)))

let a_cursor_refused_for_one_source_is_still_used_for_another state =
  let quiz = quiz state in
  quiz.host.commits <- [ commit 1 []; commit 2 []; commit 3 [] ];
  let binding = binding_of [ board; repo ] in
  let first = asked ~binding quiz [ first_quote ] in
  check_string "asked" "asked" (state_of quiz first);
  refuse_reads quiz ~when_:(fun r -> str (get "source_id" r) = "masc" && after r = "000002")
    "after is not a commit of the default branch";
  let second = compose ~action:"act-2" ~binding quiz in
  run quiz.host quiz.flow;
  check_string "failed" "failed" (state_of quiz second);
  quiz.host.listed <- [];
  let third = compose ~action:"act-3" ~binding quiz in
  quiz.host.author <- (fun _ -> None);
  run quiz.host quiz.flow;
  let first_read source = List.find (fun r -> str (get "source_id" r) = source) (reads_of quiz third) in
  check_strings "starts" [ "000002"; "none" ] [ after (first_read "board"); after (first_read "masc") ]

let a_refused_cursor_gives_way_to_the_cursor_before_it state =
  let quiz = quiz state in
  ignore (two_asked quiz);
  refuse_reads quiz ~when_:(fun r -> after r = "000004") "after is not a cursor this host gave";
  let third = compose ~action:"act-3" quiz in
  run quiz.host quiz.flow;
  check_string "failed" "failed" (state_of quiz third);
  check_string "after" "000002" (after (first_of quiz (compose ~action:"act-4" quiz)))

(* The second session's wiki read waits and is then refused by hand, as the
   host answers a read of a source the binding no longer grants. *)
let take_wiki_out quiz ~waits_when ~waiting_after =
  let produce = quiz.host.produce in
  quiz.host.produce <- (fun request ->
      if str (get "kind" request) = "read_records" && str (get "source_id" request) = "wiki" && waits_when request
      then None else produce request);
  let second = compose ~action:"act-2" ~binding:both quiz in
  run quiz.host quiz.flow;
  let waiting = first_of quiz second in
  check_strings "waiting" [ "wiki"; waiting_after ] [ str (get "source_id" waiting); after waiting ];
  Alcotest.(check bool) "taken" true (ok "deliver" (deliver quiz waiting (`Assoc [
      "status", `String "not_allowed"; "reason", `String "source wiki is not granted to this installation" ])));
  check_string "failed" "failed" (state_of quiz second);
  quiz.host.produce <- produce

let wiki_asked quiz =
  quiz.host.wiki <- [ wiki_page "guide" 1 "a page of the wiki" ];
  let first = asked ~binding:both quiz [ first_quote ] in
  check_string "asked" "asked" (state_of quiz first);
  quiz.host.board <- quiz.host.board @ [ post 4 "the next decision" ]

let third_asked ?binding quiz =
  let third = compose ~action:"act-3" ?binding quiz in
  run quiz.host quiz.flow;
  check_string "third asked" "asked" (state_of quiz third);
  third

let fourth_starts quiz =
  quiz.host.listed <- [];
  let fourth = compose ~action:"act-4" ~binding:both quiz in
  quiz.host.author <- (fun _ -> None);
  run quiz.host quiz.flow;
  starts quiz fourth

let a_source_taken_out_while_a_session_read_it_loses_that_cursor state =
  let quiz = quiz state in
  wiki_asked quiz;
  quiz.host.wiki <- quiz.host.wiki @ [ wiki_page "later" 1 "a page written later" ];
  take_wiki_out quiz ~waits_when:(fun _ -> true) ~waiting_after:"000000";
  ignore (third_asked quiz);
  check_strings "fourth" [ {|board {"after":"000003"}|}; {|wiki {"after":null,"since":0.0}|} ] (fourth_starts quiz)

let a_source_put_back_falls_back_once_even_when_read_again_to_the_refused_cursor state =
  let quiz = quiz state in
  wiki_asked quiz;
  take_wiki_out quiz ~waits_when:(fun _ -> true) ~waiting_after:"000000";
  let third = third_asked ~binding:both quiz in
  Alcotest.(check bool) "third reads wiki from the opening" true
    (List.mem {|wiki {"after":null,"since":0.0}|} (starts quiz third));
  Alcotest.(check bool) "fourth reads on" true (List.mem {|wiki {"after":"000000"}|} (fourth_starts quiz))

let a_source_taken_out_while_a_session_read_a_later_page_keeps_its_cursor state =
  let quiz = quiz state in
  wiki_asked quiz;
  quiz.host.wiki <- quiz.host.wiki @ List.map (fun n ->
      wiki_page (Printf.sprintf "later-%d" n) 1 (Printf.sprintf "page %d written later" n)) [ 2; 3; 4 ];
  take_wiki_out quiz ~waits_when:(fun r -> after r = "000002") ~waiting_after:"000002";
  ignore (third_asked quiz);
  check_strings "fourth" [ {|board {"after":"000003"}|}; {|wiki {"after":"000000"}|} ] (fourth_starts quiz)

let every_refused_cursor_stays_refused_until_the_first_opening state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  let later = List.map (fun (n, action) ->
      quiz.host.board <- quiz.host.board @ [ post n (Printf.sprintf "decision number %d" n);
                                             post (n + 1) (Printf.sprintf "decision number %d" (n + 1)) ];
      let id = compose ~action quiz in
      run quiz.host quiz.flow;
      id) [ (4, "act-2"); (6, "act-3") ] in
  check_strings "asked" [ "asked"; "asked"; "asked" ] (states quiz (first :: later));
  refuse_reads quiz ~when_:(fun r -> after r <> "none") "after is not a cursor this host gave";
  let refused = List.map (fun action -> let id = compose ~action quiz in run quiz.host quiz.flow; id)
      [ "act-4"; "act-5"; "act-6" ] in
  check_strings "failed" [ "failed"; "failed"; "failed" ] (states quiz refused);
  check_strings "starts" [ {|board {"after":"000006"}|}; {|board {"after":"000004"}|}; {|board {"after":"000002"}|} ]
    (List.concat_map (starts quiz) refused);
  let request = first_of quiz (compose ~action:"act-7" quiz) in
  check_string "from the opening" {|null 0.0|}
    (Yojson.Safe.to_string (get "after" request) ^ " " ^ Yojson.Safe.to_string (get "since" request))

let a_superseded_session_that_read_posts_does_not_move_the_cursor state =
  let quiz = quiz state in
  let first = asked quiz [ first_quote ] in
  quiz.host.board <- quiz.host.board @ [ post 4 "the next decision"; post 5 "a decision after that one" ];
  (* The author is left waiting, so the session is still writing. *)
  let seen = seen_by quiz (fun _ -> None) in
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_strings "material" [ "p-4"; "p-5" ] (pins_of (List.hd !seen));
  let third = compose ~action:"act-3" quiz in
  check_strings "states" [ "asked"; "superseded" ] (states quiz [ first; second ]);
  check_string "after" "000002" (after (first_of quiz third))

let the_later_session_gives_the_cursor_even_when_its_cursor_sorts_first state =
  let quiz = quiz state in
  quiz.host.cursor <- (fun index -> Printf.sprintf "%06d" (9 - index));
  let first = asked quiz [ first_quote ] in
  quiz.host.board <- quiz.host.board @ [ post 4 "the next decision"; post 5 "a decision after that one" ];
  let second = compose ~action:"act-2" quiz in
  run quiz.host quiz.flow;
  check_strings "asked" [ "asked"; "asked" ] (states quiz [ first; second ]);
  check_strings "second" [ {|board {"after":"000007"}|} ] (starts quiz second);
  check_string "third" "000005" (after (first_of quiz (compose ~action:"act-3" quiz)))

let a_quote_taken_from_a_file_path_is_not_in_the_file state =
  let quiz = quiz state in
  quiz.host.commits <- [ commit 1 [ "changelog.d/a.md" ] ];
  quiz.host.files <- [ ((hex40 1, "changelog.d/a.md"), "the ledger records facts") ];
  let session_id = asked ~binding:(binding_of [ repo ]) quiz [ (fun p -> draft (material p 0) "changelog.d/a.md") ] in
  check_string "failure" (failure_json "no_question_passed" []) (failure quiz session_id)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_flow_reads" [
    "sessions", [
      case "a second compose supersedes a writing session" a_second_compose_supersedes_a_writing_session;
      case "the same compose twice opens one session" the_same_compose_twice_opens_one_session;
      case "a compose leaves an asked session untouched" a_compose_leaves_an_asked_session_untouched;
      case "an ask refused by rule fails the asked session" an_ask_refused_by_rule_fails_the_asked_session;
      case "an answer that leaves a question out is refused" an_answer_that_leaves_a_question_out_is_not_accepted;
      case "a withdrawn ask is refused" a_withdrawn_ask_is_not_a_result_this_package_takes;
      case "a draft the log cannot keep is dropped alone" a_draft_the_log_cannot_keep_is_dropped_alone;
      case "the writing session is listed before open asks" the_writing_session_is_listed_before_open_asks;
    ];
    "starts", [
      case "a new session reads from the last asked cursor" a_new_session_reads_from_the_cursor_of_the_last_asked_session;
      case "the first session reads since the quiz began" the_first_session_reads_only_what_was_made_since_the_quiz_began;
      case "a later session with none asked reads since the first"
        a_later_session_with_no_asked_session_reads_since_the_first_one;
      case "material of a failed session is read again" material_of_a_failed_session_is_read_again;
      case "a refused cursor is not used again" a_cursor_the_host_refused_is_not_used_again;
      case "a session that asked and failed gives its cursor" a_session_that_asked_and_then_failed_still_gives_its_cursor;
      case "of two asked sessions the later gives the cursor" of_two_sessions_that_asked_the_later_one_gives_the_cursor;
      case "failures before asking do not hide the cursor"
        a_session_that_failed_before_asking_does_not_hide_the_cursor_before_it;
      case "a cursor refused for one source is used for another"
        a_cursor_refused_for_one_source_is_still_used_for_another;
      case "a refused cursor gives way to the one before" a_refused_cursor_gives_way_to_the_cursor_before_it;
      case "a source taken out loses that cursor" a_source_taken_out_while_a_session_read_it_loses_that_cursor;
      case "a source put back falls back once"
        a_source_put_back_falls_back_once_even_when_read_again_to_the_refused_cursor;
      case "a source taken out on a later page keeps its cursor"
        a_source_taken_out_while_a_session_read_a_later_page_keeps_its_cursor;
      case "every refused cursor stays refused" every_refused_cursor_stays_refused_until_the_first_opening;
      case "a superseded session does not move the cursor" a_superseded_session_that_read_posts_does_not_move_the_cursor;
      case "the later session gives the cursor however it sorts"
        the_later_session_gives_the_cursor_even_when_its_cursor_sorts_first;
      case "a quote taken from a file path is not in the file" a_quote_taken_from_a_file_path_is_not_in_the_file;
    ];
  ]
