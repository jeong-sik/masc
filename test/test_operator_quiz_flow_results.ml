(* masc.operator_quiz Flow: recovery after a restart or a bad log, read
   results missing a field, results read in pieces, the other record kinds,
   input refusals, the frame, the binding a quiz without lessons takes, and
   verdicts by key. The cases are those of the Python worker's flow tests
   at 8b99be90f7c, its Grading class included. *)

open Operator_quiz_fake_host
module R = Q.Parts.Response

let check_strings = Alcotest.(check (list string))
let check_string = Alcotest.(check string)
let check_int = Alcotest.(check int)

(* -- Recovery. -- *)

let a_restart_lists_the_same_request_with_the_same_body state =
  let quiz = quiz state in
  let session_id = compose quiz in
  run quiz.host quiz.flow;
  let request = one "listing" (listing quiz) in
  check_string "author" (session_id ^ "-author-0") (str (get "request_id" request));
  let restarted = ok "listing" (Flow.listing (Flow.create ~state ~prompts ~fits:all_fit)) in
  check_strings "same" [ Yojson.Safe.to_string request ] (List.map Yojson.Safe.to_string restarted);
  check_string "digest" (List.hd (session quiz session_id).requests).digest
    (match Addon_records.Json.digest request with Ok d -> d | Error _ -> Alcotest.fail "digest")

let a_result_is_accepted_only_after_the_log_write state =
  let quiz = quiz state in
  ignore (compose quiz);
  let request = one "listing" (listing quiz) in
  let good = read_file (log_path quiz) in
  write_file (log_path quiz) (good ^ "not json
");
  (match deliver quiz request (produced quiz request) with
   | Error (`Log_error _) -> ()
   | Ok _ | Error _ -> Alcotest.fail "a bad log is not a log error");
  write_file (log_path quiz) good;
  check_strings "listed again" [ Yojson.Safe.to_string request ] (List.map Yojson.Safe.to_string (listing quiz));
  Alcotest.(check bool) "taken" true (ok "deliver" (deliver quiz request (produced quiz request)));
  Alcotest.(check bool) "moved on" false (List.exists (Yojson.Safe.equal request) (listing quiz))

(* The worker stops after the first line of the write that ends the reading.
   The author is still asked. The log does not name the last page, so the next
   quiz reads it again. *)
let a_cut_write_after_the_last_read_still_asks_the_author state =
  let quiz = quiz state in
  let first = compose quiz in
  let read_next () =
    let request = one "listing" (listing quiz) in
    Alcotest.(check bool) "accepted" true (ok "deliver" (deliver quiz request (produced quiz request))) in
  read_next ();
  let one_page = String.length (read_file (log_path quiz)) in
  read_next ();
  let whole = read_file (log_path quiz) in
  write_file (log_path quiz) (String.sub whole 0 (String.index_from whole one_page '\n' + 1));
  quiz.flow <- Flow.create ~state ~prompts ~fits:all_fit;
  quiz.host.author <- answering [ (fun payload -> draft (material payload 2) "an open question") ];
  run quiz.host quiz.flow;
  check_string "asked" "asked" (state_of quiz first);
  let second = compose ~action:"act-2" quiz in
  check_string "the last page again" "000001" (after (first_of quiz second))

let an_unreadable_log_refuses_a_compose state =
  let quiz = quiz state in
  ignore (compose quiz);
  write_file (log_path quiz) (read_file (log_path quiz) ^ "not json
");
  match Flow.compose quiz.flow ~action_request_id:"act-2" ~questions:1 ~binding ~opened_at:1. with
  | Error (`Log_error _) -> ()
  | Ok _ | Error _ -> Alcotest.fail "a bad log is not a log error"

(* -- A read result missing a field is refused before anything is kept. -- *)

let a_page_without_a_field_the_listing_reads_is_refused_and_read_again state =
  let quiz = quiz state in
  ignore (compose quiz);
  let request = one "listing" (listing quiz) in
  List.iter (fun field ->
    ignore (refused_with field (deliver quiz request (without field (produced quiz request))));
    check_strings (field ^ " kept") [] (kept_pages quiz);
    check_strings (field ^ " listed") [ Yojson.Safe.to_string request ] (List.map Yojson.Safe.to_string (listing quiz)))
    [ "complete"; "next_cursor"; "records"; "sha256" ];
  check_strings "after a restart" [ Yojson.Safe.to_string request ]
    (List.map Yojson.Safe.to_string (ok "listing" (Flow.listing (Flow.create ~state ~prompts ~fits:all_fit))))

let a_record_without_its_body_is_refused_and_the_session_goes_on state =
  let quiz = quiz state in
  let session_id = compose quiz in
  let request = one "listing" (listing quiz) in
  let page = produced quiz request in
  let records = match items (get "records" page) with first :: rest -> without "body" first :: rest | [] -> [] in
  ignore (refused_with "no body" (deliver quiz request (merge page [ "records", `List records ])));
  check_strings "kept" [] (kept_pages quiz);
  quiz.host.author <- answering [ first_quote ];
  run quiz.host quiz.flow;
  check_string "asked" "asked" (state_of quiz session_id)

let a_file_without_its_content_is_refused_and_read_again state =
  let quiz = quiz state in
  quiz.host.commits <- [ commit 1 [ "changelog.d/a.md" ] ];
  quiz.host.files <- [ ((hex40 1, "changelog.d/a.md"), "the ledger records facts") ];
  ignore (compose ~binding:(binding_of [ repo ]) quiz);
  let page = one "listing" (listing quiz) in
  Alcotest.(check bool) "page taken" true (ok "deliver" (deliver quiz page (produced quiz page)));
  let request = one "listing" (listing quiz) in
  check_string "kind" "read_file" (str (get "kind" request));
  let kept = kept_pages quiz in
  ignore (refused_with "no content" (deliver quiz request (without "content" (produced quiz request))));
  check_strings "kept" kept (kept_pages quiz);
  check_strings "listed" [ Yojson.Safe.to_string request ] (List.map Yojson.Safe.to_string (listing quiz))

(* -- Results too large for the frame. -- *)

let framed_quiz state =
  let host = fake_host ~page_size:3 ~frame:180 () in
  host.board <- [ post 1 (String.concat "" (List.init 4 (fun _ -> "the ledger records facts "))); post 2 "keepers choose";
                  post 3 "asks wait" ];
  quiz ~host state

let a_page_too_large_for_the_frame_is_read_in_pieces state =
  let quiz = framed_quiz state in
  let session_id = asked quiz [ first_quote ] in
  let pieces = List.filter (fun r -> str (get "kind" r) = "read_result"
                                    && starts_with (str (get "request_id" r)) (session_id ^ "-read")) quiz.host.listed in
  Alcotest.(check bool) "several pieces" true (List.length pieces > 1);
  check_string "asked" "asked" (state_of quiz session_id)

let pieces_that_do_not_match_the_digest_are_not_accepted state =
  let quiz = framed_quiz state in
  quiz.host.board <- [ List.hd quiz.host.board ];
  ignore (compose quiz);
  let request = one "listing" (listing quiz) in
  let marker = produced quiz request in
  check_string "marker" "result_exceeds_frame" (str (get "status" marker));
  ignore (ok "marker" (deliver quiz request (merge marker [ "retained_sha256", `String (String.make 64 '0') ])));
  let rec until_refused remaining =
    if remaining = 0 then Alcotest.fail "every piece was taken";
    let request = one "listing" (listing quiz) in
    match deliver quiz request (produced quiz request) with
    | Ok _ -> until_refused (remaining - 1)
    | Error (`Invalid_result _) -> ()
    | Error error -> Alcotest.failf "piece: %s" (message error) in
  until_refused 20

let a_refused_piece_of_a_result_ends_the_session state =
  let quiz = framed_quiz state in
  let reason = "no retained result for this installation and original request" in
  let produce = quiz.host.produce in
  quiz.host.produce <- (fun request ->
      if str (get "kind" request) = "read_result" then Some (`Assoc [ "status", `String "not_allowed"; "reason", `String reason ])
      else produce request);
  let session_id = compose quiz in
  run quiz.host quiz.flow;
  let piece = one "pieces" (List.sort_uniq compare (List.filter_map (fun r ->
      if str (get "kind" r) = "read_result" then Some (str (get "request_id" r)) else None) quiz.host.listed)) in
  check_string "failure" (failure_json "not_allowed" [ "request_id", `String piece; "reason", `String reason ])
    (failure quiz session_id)

(* -- Repositories and the other record kinds (§5). -- *)

let files_the_new_commits_changed_under_the_grant_are_read state =
  let quiz = quiz state in
  quiz.host.commits <- [ commit 1 [ "changelog.d/a.md"; "lib/x.ml" ]; commit 2 [ "changelog.d/b.md" ] ];
  quiz.host.files <- [ ((hex40 1, "changelog.d/a.md"), "the ledger records facts") ];
  let session_id = compose ~binding:(binding_of [ repo ]) quiz in
  let seen = seen_by quiz (fun payload ->
      let last = List.nth (items (get "material" payload)) (List.length (items (get "material" payload)) - 1) in
      answering [ (fun _ -> draft last "the ledger") ] payload) in
  run quiz.host quiz.flow;
  let files = List.filter (fun r -> str (get "kind" r) = "read_file") quiz.host.listed in
  check_strings "files" [ hex40 1 ^ " changelog.d/a.md"; hex40 2 ^ " changelog.d/b.md" ]
    (List.map (fun r -> str (get "commit" r) ^ " " ^ str (get "path" r)) files);
  check_strings "material" [ hex40 1; hex40 2; hex40 1 ^ ":changelog.d/a.md" ] (pins_of (List.hd !seen));
  check_string "asked" "asked" (state_of quiz session_id)

let wiki_pages_pull_requests_and_their_reviews_are_material_with_their_pins state =
  let quiz = quiz state in
  quiz.host.wiki <- [ wiki_page "ledger" 2 "the ledger records facts" ];
  quiz.host.pulls <- [ pull 7 "keep reads bounded" [ review 70 " " [ review_comment 71 "this cache grows" ];
                                                     review 72 "looks right" [] ] ];
  ignore (compose ~binding:(binding_of [ wiki; prs ]) quiz);
  let seen = seen_by quiz (status "invalid_output") in
  run quiz.host quiz.flow;
  let material = items (get "material" (List.hd !seen)) in
  check_strings "pins" [ "wiki_page ledger@2"; "pr 7@" ^ hex40 7; "pr_comment 7/r72"; "pr_comment 7/c71" ]
    (List.map (fun m -> str (get "kind" m) ^ " " ^ str (get "pin" m)) material);
  check_strings "words" [ "Title of ledger: the ledger records facts"; "PR 7: keep reads bounded" ]
    (List.filteri (fun index _ -> index < 2) (List.map (fun m -> str (get "title" m) ^ ": " ^ str (get "text" m)) material))

let a_question_citing_a_review_comment_keeps_its_pin_and_page state =
  let quiz = quiz state in
  quiz.host.pulls <- [ pull 7 "keep reads bounded" [ review 70 "" [ review_comment 71 "this cache grows" ] ] ];
  let session_id = asked ~binding:(binding_of [ prs ]) quiz [ (fun p ->
      draft (List.nth (items (get "material" p)) (List.length (items (get "material" p)) - 1)) "cache grows") ] in
  let source = one "sources" (List.hd (session quiz session_id).posed).sources in
  check_strings "source" [ "7/c71"; "cache grows"; sha (`List quiz.host.pulls) ]
    [ Addon_records.Pin.to_text source.pin; source.quote; source.sha256 ]

let a_commit_message_can_be_cited state =
  let quiz = quiz state in
  quiz.host.commits <- [ commit 1 [ "lib/x.ml" ] ];
  let session_id = asked ~binding:(binding_of [ repo ]) quiz [ (fun p -> draft (material p 0) "commit 1") ] in
  let source = one "sources" (List.hd (session quiz session_id).posed).sources in
  check_string "pin" (hex40 1) (Addon_records.Pin.to_text source.pin)

let a_record_this_package_could_not_cite_is_not_taken state =
  let quiz = quiz state in
  quiz.host.wiki <- [ wiki_page "Ledger" 1 "the ledger records facts" ];
  ignore (compose ~binding:(binding_of [ wiki ]) quiz);
  let request = one "listing" (listing quiz) in
  let text = refused_with "uncitable" (deliver quiz request (produced quiz request)) in
  Alcotest.(check bool) text true (Addon_records.Json.contains text ~sub:"cannot cite");
  check_strings "listed" [ Yojson.Safe.to_string request ] (List.map Yojson.Safe.to_string (listing quiz))

let a_record_of_another_kind_than_its_grant_reads_is_not_taken state =
  let quiz = quiz state in
  quiz.host.wiki <- [ post 1 "the ledger records facts" ];
  ignore (compose ~binding:(binding_of [ wiki ]) quiz);
  let request = one "listing" (listing quiz) in
  let text = refused_with "another kind" (deliver quiz request (produced quiz request)) in
  Alcotest.(check bool) text true (Addon_records.Json.contains text ~sub:"a wiki page holds a record of kind 'post'")

(* -- Input refusals and the frame (§7). -- *)

let an_input_refusal_sends_open_debt_then_the_newer_half_then_fails state =
  let quiz = quiz state in
  (* One earlier item answered correctly and one missed, so open debt is
     smaller than all. *)
  let earlier = asked ~action:"act-0" ~questions:2 quiz [ first_quote; (fun p -> draft (material p 1) "keepers choose") ] in
  answer quiz earlier [ R.Chose [ "a" ]; R.Chose [ "b" ] ];
  quiz.host.board <- quiz.host.board @ [ post 4 "four"; post 5 "five"; post 6 "six"; post 7 "seven" ];
  let session_id = compose ~action:"act-1" quiz in
  let seen = seen_by quiz (fun _ -> Some (`Assoc [ "status", `String "input_refused"; "kind", `String "prompt_too_long" ])) in
  run quiz.host quiz.flow;
  check_strings "scopes" [ "all"; "open_debt_only"; "open_debt_only"; "open_debt_only" ]
    (List.map (fun p -> str (get "history_scope" p)) !seen);
  (* The open debt is the missed q2 alone. *)
  let item question_id =
    (List.find (fun (posed : Q.Event.Posed.t) -> String.equal posed.question_id question_id)
       (session quiz earlier).posed).item_id in
  check_strings "items" [ item "q1" ^ " " ^ item "q2"; item "q2"; item "q2"; item "q2" ]
    (List.map (fun p -> String.concat " " (List.map (fun i -> str (get "item_id" i)) (items (get "items" p)))) !seen);
  check_strings "material" [ "p-4 p-5 p-6 p-7"; "p-4 p-5 p-6 p-7"; "p-6 p-7"; "p-7" ]
    (List.map (fun p -> String.concat " " (pins_of p)) !seen);
  check_string "failure"
    (failure_json "author_input_refused" [ "request_id", `String (session_id ^ "-author-3");
                                           "refusal", `String "prompt_too_long" ])
    (failure quiz session_id)

let an_author_request_too_large_to_list_keeps_the_newer_half state =
  let quiz = quiz state in
  quiz.host.board <- quiz.host.board @ [ post 4 "four"; post 5 "five" ];
  (* A frame that holds three records and not five. *)
  quiz.flow <- Flow.create ~state ~prompts ~fits:(fun body -> List.length (items (get "material" (exact_payload body))) <= 3);
  let session_id = compose quiz in
  let seen = seen_by quiz (status "invalid_output") in
  run quiz.host quiz.flow;
  check_strings "material" [ "p-3"; "p-4"; "p-5" ] (pins_of (List.hd !seen));
  check_string "request" (session_id ^ "-author-0") (List.hd (session quiz session_id).requests).request_id

let one_record_that_cannot_be_listed_fails_the_session state =
  let quiz = quiz state in
  quiz.flow <- Flow.create ~state ~prompts ~fits:(fun _ -> false);
  let session_id = compose quiz in
  run quiz.host quiz.flow;
  check_string "failure" (failure_json "author_request_exceeds_frame" [ "request_id", `String (session_id ^ "-author-0") ])
    (failure quiz session_id);
  check_int "no request" 0 (List.length (session quiz session_id).requests)

(* Python counts the pages read back; here the first page is taken off disk
   before the read that ends the session, and the author request is still
   written from the newest pages. *)
let the_author_request_reads_back_only_the_newest_pages_that_fit state =
  let quiz = quiz state in
  quiz.host.board <- List.init 6 (fun index -> post (index + 1) (Printf.sprintf "post %d" (index + 1)));
  (* A frame that holds two records and not four. *)
  quiz.flow <- Flow.create ~state ~prompts ~fits:(fun body -> List.length (items (get "material" (exact_payload body))) <= 2);
  let seen = seen_by quiz (status "invalid_output") in
  let session_id = compose quiz in
  let deliver_one () =
    let request = one "listing" (listing quiz) in
    Alcotest.(check bool) "taken" true (ok "deliver" (deliver quiz request (produced quiz request))) in
  deliver_one ();
  deliver_one ();
  let first_page = (List.hd (session quiz session_id).material).digest in
  Sys.remove (ok "path" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Pages) first_page));
  deliver_one ();
  run quiz.host quiz.flow;
  check_strings "material" [ "p-5"; "p-6" ] (pins_of (List.hd !seen))

(* -- The binding of a quiz that follows no lesson. -- *)

let a_binding_with_lesson_sources_is_refused () =
  let refused binding = match Flow.no_sources binding with
    | Error (`Invalid_binding text) -> text
    | Ok () -> "taken" in
  check_strings "refusals"
    [ "taken";
      "binding.sources must be empty: this package reads binding.records and follows no lesson";
      "binding.sources must be empty: this package reads binding.records and follows no lesson";
      "binding.since is not read: this package follows no lesson" ]
    [ refused [ "sources", `List [] ];
      refused [ "sources", `List [ `Assoc [ "source_id", `String "lesson" ] ] ];
      refused [];
      refused [ "sources", `List []; "since", `Float 1. ] ]

(* -- Verdicts by key and the attempts of an item. -- *)

module Event = Q.Event
module Grading = Q.Grading

let question = [ "question_id", `String "q1"; "header", `String "h"; "prompt", `String "p"; "mode", `String "multi";
                 "free_text", `Assoc [ "kind", `String "choices_only" ]; "choices", `List [] ]

let posed ?(session_id = "s1") key =
  { Event.Posed.session_id; ask_id = session_id ^ "-ask"; question_id = "q1"; item_id = "i-1"; topic = "t";
    question; key = Q.Parts.Key.Choices key; explanation = None; sources = [] }

let opened session_id =
  let grant = ok "grant" (Addon_records.Grant.of_json (`Assoc [ "source_id", `String "board"; "kind", `String "board"; "paths", `List [] ])) in
  Event.Session_opened { session_id; action_request_id = "act-" ^ session_id; questions = 1; grants = [ grant ];
                         language = "ko"; opened_at = 0. }

let answered ?(session_id = "s1") response at =
  Event.Answer_received { ask_id = session_id ^ "-ask"; answers = [ { question_id = "q1"; response } ];
                          responder = []; answered_at = at }

let by_key posed response = Grading.verdict_name (ok "verdict" (Grading.by_key posed response))

let a_choice_is_right_only_with_the_exact_key_set () =
  let multi = posed [ "a"; "b" ] in
  check_strings "verdicts" [ "correct"; "incorrect"; "incorrect" ]
    (List.map (fun ids -> by_key multi (R.Chose ids)) [ [ "b"; "a" ]; [ "a" ]; [ "a"; "b"; "c" ] ])

let written_text_waits_and_a_skip_is_a_miss () =
  check_strings "verdicts" [ "awaiting_judgment"; "skipped" ]
    [ by_key (posed [ "a" ]) (R.Wrote "facts"); by_key (posed [ "a" ]) R.Skipped ];
  let sessions = ok "fold" (Q.Session.fold [ opened "s1"; Event.Posed (posed [ "a" ]); answered R.Skipped 1. ]) in
  let item = one "items" (ok "items" (Grading.items sessions)) in
  Alcotest.(check bool) "open debt" true (Grading.open_debt item)

let an_item_keeps_its_attempts_in_answer_order () =
  let events = List.concat (List.mapi (fun n (choice, at) ->
      let session_id = Printf.sprintf "s%d" n in
      [ opened session_id; Event.Posed (posed ~session_id [ "a" ]); answered ~session_id (R.Chose [ choice ]) at ])
      [ ("b", 1.); ("a", 2.); ("a", 3.) ]) in
  let item = one "items" (ok "items" (Grading.items (ok "fold" (Q.Session.fold events)))) in
  check_strings "attempts" [ "incorrect"; "correct"; "correct" ]
    (List.map (fun (attempt : Grading.attempt) -> Grading.verdict_name attempt.verdict) item.attempts);
  check_strings "streak and debt" [ "2"; "false" ]
    [ string_of_int (Grading.correct_streak item); string_of_bool (Grading.open_debt item) ]

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_flow_results" [
    "recovery", [
      case "a restart lists the same request" a_restart_lists_the_same_request_with_the_same_body;
      case "a result is accepted only after the log write" a_result_is_accepted_only_after_the_log_write;
      case "a cut write after the last read still asks the author"
        a_cut_write_after_the_last_read_still_asks_the_author;
      case "an unreadable log refuses a compose" an_unreadable_log_refuses_a_compose;
      case "a page without a field is read again" a_page_without_a_field_the_listing_reads_is_refused_and_read_again;
      case "a record without its body is refused" a_record_without_its_body_is_refused_and_the_session_goes_on;
      case "a file without its content is read again" a_file_without_its_content_is_refused_and_read_again;
    ];
    "pieces", [
      case "a page too large for the frame is read in pieces" a_page_too_large_for_the_frame_is_read_in_pieces;
      case "pieces that do not match the digest are refused" pieces_that_do_not_match_the_digest_are_not_accepted;
      case "a refused piece ends the session" a_refused_piece_of_a_result_ends_the_session;
    ];
    "kinds", [
      case "files the new commits changed are read" files_the_new_commits_changed_under_the_grant_are_read;
      case "wiki pages, pull requests and reviews are material"
        wiki_pages_pull_requests_and_their_reviews_are_material_with_their_pins;
      case "a review comment keeps its pin and page" a_question_citing_a_review_comment_keeps_its_pin_and_page;
      case "a commit message can be cited" a_commit_message_can_be_cited;
      case "a record this package could not cite is refused" a_record_this_package_could_not_cite_is_not_taken;
      case "a record of another kind is refused" a_record_of_another_kind_than_its_grant_reads_is_not_taken;
    ];
    "reductions", [
      case "an input refusal narrows, halves, then fails" an_input_refusal_sends_open_debt_then_the_newer_half_then_fails;
      case "an author request too large keeps the newer half" an_author_request_too_large_to_list_keeps_the_newer_half;
      case "one record that cannot be listed fails the session" one_record_that_cannot_be_listed_fails_the_session;
      case "the author request reads back only the newest pages"
        the_author_request_reads_back_only_the_newest_pages_that_fit;
    ];
    "binding", [ Alcotest.test_case "lesson sources are refused" `Quick a_binding_with_lesson_sources_is_refused ];
    "verdicts", [
      Alcotest.test_case "a choice is right only with the exact key set" `Quick a_choice_is_right_only_with_the_exact_key_set;
      Alcotest.test_case "written text waits and a skip is a miss" `Quick written_text_waits_and_a_skip_is_a_miss;
      Alcotest.test_case "an item keeps its attempts in answer order" `Quick an_item_keeps_its_attempts_in_answer_order;
    ];
  ]
