(* masc.operator_quiz Flow against values the Python worker gave for the
   same steps: the log lines, ids and listing order it writes. The golden
   values come from running these steps through the Python worker at
   8b99be90f7c (addons/operator-quiz/quiz_flow.py with the FakeHost of
   addons/tests/test_operator_quiz_flow.py); the lines asserted here are
   byte for byte the ones it wrote, so each is asserted whole. *)

open Operator_quiz_fake_host
module R = Q.Parts.Response

let check_strings = Alcotest.(check (list string))
let check_string = Alcotest.(check string)

(* The log lines of these events, as written. *)
let lines quiz events =
  List.filter (fun line ->
    match Yojson.Safe.from_string line with
    | `Assoc fields -> (match List.assoc_opt "event" fields with
        | Some (`String event) -> List.mem event events
        | Some _ | None -> false)
    | _ -> false)
    (String.split_on_char '\n' (String.trim (read_file (log_path quiz))))

let disputed quiz ~action ~ask_id note =
  match Flow.dispute quiz.flow ~action_request_id:action ~ask_id ~question_id:"q1" ~note with
  | Ok request_id -> request_id
  | Error (`Dispute_refused reason) -> Alcotest.failf "dispute refused: %s" reason
  | Error (#Addon_records.Errors.t as error) -> Alcotest.failf "dispute: %s" (message error)

let exact_requests quiz =
  List.filter (fun request -> String.equal (str (get "kind" request)) "exact_output") (listing quiz)

let posed_ids quiz session_id =
  List.map (fun (posed : Q.Event.Posed.t) -> posed.question_id ^ " " ^ posed.item_id) (session quiz session_id).posed

(* A draft is checked before the count, and a new item is named by the
   draft's index among all drafts, rejected ones counted. *)
let drafts_are_checked_before_the_count_and_items_named_by_draft_index state =
  let quiz = quiz state in
  let session_id = compose quiz in
  let missing payload = draft (material payload 0) "words that are not there" in
  quiz.host.author <- answering [ missing; first_quote; missing ];
  run quiz.host quiz.flow;
  check_strings "rejected"
    [ {|{"event":"draft_rejected","session_id":"s-a0e5f5786f8a2289","request_id":"s-a0e5f5786f8a2289-author-0","index":0,"reason":"the quote is not in p-1"}|};
      {|{"event":"draft_rejected","session_id":"s-a0e5f5786f8a2289","request_id":"s-a0e5f5786f8a2289-author-0","index":2,"reason":"the quote is not in p-1"}|} ]
    (lines quiz [ "draft_rejected" ]);
  check_strings "posed" [ "q1 i-e0160f1f2bee57b0" ] (posed_ids quiz session_id)

let an_item_asked_again_twice_in_one_session_is_asked_once state =
  let quiz = quiz state in
  let first = asked ~action:"act-1" quiz [ first_quote ] in
  answer quiz first [ R.Chose [ "b" ] ];
  quiz.host.author <- (fun payload ->
      let item = one "payload items" (items (get "items" payload)) in
      let source = List.hd (items (get "sources" item)) in
      let again = draft source (str (get "quote" source)) ~reask:[ str (get "item_id" item) ] in
      Some (`Assoc [ "status", `String "answered"; "slot", `String "s";
                     "output", `Assoc [ "questions", `List [ again; again ] ] ]));
  let second = compose ~action:"act-2" ~questions:2 quiz in
  run quiz.host quiz.flow;
  check_strings "rejected"
    [ {|{"event":"draft_rejected","session_id":"s-1089c6d31d44c943","request_id":"s-1089c6d31d44c943-author-0","index":1,"reason":"i-9e1a7ba099b78199 is already asked in this session"}|} ]
    (lines quiz [ "draft_rejected" ]);
  check_strings "posed" [ "q1 i-9e1a7ba099b78199" ] (posed_ids quiz second)

(* A grade request is numbered by the grade requests before it, disputes
   not counted, and a dispute names the verdict the judgments gave. *)
let a_second_dispute_names_the_judged_verdict_and_the_next_grade_request state =
  let quiz = quiz state in
  let session_id = asked quiz [ first_quote ] in
  answer quiz session_id [ R.Chose [ "a" ] ];
  let ask_id = ask_id quiz session_id in
  let first = disputed quiz ~action:"d-1" ~ask_id "the post says plans too" in
  quiz.host.grade <- judging ~rationale:"facts only" "incorrect";
  run quiz.host quiz.flow;
  let second = disputed quiz ~action:"d-2" ~ask_id "plans are facts too" in
  check_strings "request ids" [ "s-a0e5f5786f8a2289-ask-grade-q1-0"; "s-a0e5f5786f8a2289-ask-grade-q1-1" ] [ first; second ];
  check_string "prior verdict" {|"incorrect"|}
    (Yojson.Safe.to_string (get "prior_verdict" (get "dispute" (exact_payload (one "grade" (exact_requests quiz))))));
  check_strings "log"
    [ {|{"event":"disputed","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","note":"the post says plans too","action_request_id":"d-1"}|};
      {|{"event":"grade_requested","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","request_id":"s-a0e5f5786f8a2289-ask-grade-q1-0","digest":"77e786b522aba64b8ce3ae6b13247535d9332af0b290b4409322e96ef4d55372"}|};
      {|{"event":"disputed","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","note":"plans are facts too","action_request_id":"d-2"}|};
      {|{"event":"grade_requested","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","request_id":"s-a0e5f5786f8a2289-ask-grade-q1-1","digest":"4889e32b6add81c9d8023b0a3bca5c8bdc87bff966eebf0c5835f7bce2d5e0d6"}|} ]
    (lines quiz [ "disputed"; "grade_requested" ])

let a_waiting_grade_is_listed_before_an_open_ask state =
  let quiz = quiz state in
  let first = asked ~action:"act-1" quiz [ first_quote ] in
  answer quiz first [ R.Wrote "facts" ];
  quiz.host.board <- quiz.host.board @ [ post 4 "a later decision on the board" ];
  ignore (compose ~action:"act-2" quiz);
  run quiz.host quiz.flow;
  check_strings "listing" [ "s-a0e5f5786f8a2289-ask-grade-q1-0"; "s-1089c6d31d44c943-ask" ]
    (List.map (fun request -> str (get "request_id" request)) (listing quiz))

(* Three records and a frame that holds one: three, then the newer two,
   then the newest one fits. *)
let an_author_request_halves_down_to_one_record state =
  let quiz = quiz state in
  quiz.flow <- Flow.create ~state ~prompts ~fits:(fun body -> List.length (items (get "material" (exact_payload body))) <= 1);
  let session_id = compose ~opened_at:0.5 quiz in
  let seen = seen_by quiz (fun _ -> None) in
  run quiz.host quiz.flow;
  check_strings "material" [ "p-3" ] (List.concat_map pins_of !seen);
  let requested = one "author" (session quiz session_id).requests in
  let blobs = Q.Log.blobs state Q.Log.Requests in
  let encoded = ok "load" (Addon_records.Blobs.load blobs requested.digest) in
  let kept = ok "decode" (Addon_records.Blobs.decode encoded) in
  ok "digest" (Addon_records.Blobs.verify encoded kept);
  let payload = exact_payload kept in
  check_string "same request id" requested.request_id (str (get "request_id" kept));
  check_string "default form" "mixed" (str (get "mode" payload));
  Alcotest.(check bool) "recorded opening time" true (get "as_of" payload = `Float 0.5);
  Alcotest.(check bool) "listed the kept payload" true (Yojson.Safe.equal payload (one "listed" !seen))

let grade_failures_keep_a_detail_only_when_it_says_something state =
  let quiz = quiz state in
  let session_id = asked ~action:"act-1" quiz [ first_quote ] in
  answer quiz session_id [ R.Wrote "facts" ];
  quiz.host.grade <- (fun _ -> Some (`Assoc [ "status", `String "input_refused"; "kind", `String "prompt_too_long" ]));
  run quiz.host quiz.flow;
  quiz.host.author <- (fun _ -> None);
  ignore (compose ~action:"act-2" quiz);
  quiz.host.grade <- (fun _ -> Some (`Assoc [ "status", `String "not_allowed"; "reason", `String "   " ]));
  run quiz.host quiz.flow;
  check_strings "failures"
    [ {|{"event":"grade_failed","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","request_id":"s-a0e5f5786f8a2289-ask-grade-q1-0","kind":"input_refused","detail":"prompt_too_long"}|};
      {|{"event":"grade_failed","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","request_id":"s-a0e5f5786f8a2289-ask-grade-q1-1","kind":"not_allowed","detail":null}|} ]
    (lines quiz [ "grade_failed" ])

(* Two indexes share the cursor "c", so the page after "c" starts again at
   the second post: post 2 is in both pages, each with its page's sha256.
   The question cites post 2 (found first in the first page) and post 3 (in
   the second), so the dispute reads both pages back and takes post 2 from
   the page read last, as Python's dict kept the last assignment. *)
let a_dispute_takes_a_record_read_twice_from_the_page_read_last state =
  let quiz = quiz state in
  quiz.host.cursor <- (fun index -> if index <= 1 then "c" else Printf.sprintf "%06d" index);
  let source record quote = `Assoc [ "kind", get "kind" record; "source_id", get "source_id" record;
                                     "pin", get "pin" record; "quote", `String quote ] in
  let two_sources payload =
    merge (draft (material payload 1) "keepers")
      [ "sources", `List [ source (material payload 1) "keepers"; source (material payload 3) "an open" ] ] in
  let session_id = asked quiz [ two_sources ] in
  answer quiz session_id [ R.Chose [ "a" ] ];
  ignore (disputed quiz ~action:"d-1" ~ask_id:(ask_id quiz session_id) "plans too");
  let records = items (get "records" (get "dispute" (exact_payload (one "grade" (exact_requests quiz))))) in
  check_strings "records"
    [ "p-2 91a91456ba34523ee262fa3e24ff0003881e0d66c38c9676db7bd67ce3016e4f";
      "p-3 91a91456ba34523ee262fa3e24ff0003881e0d66c38c9676db7bd67ce3016e4f" ]
    (List.map (fun record -> str (get "pin" record) ^ " " ^ str (get "sha256" record)) records);
  check_strings "request"
    [ {|{"event":"grade_requested","ask_id":"s-a0e5f5786f8a2289-ask","question_id":"q1","request_id":"s-a0e5f5786f8a2289-ask-grade-q1-0","digest":"82eb0727571efa50dcac2c221e75af014ad4afe0268db8720f71ac52cd74c50b"}|} ]
    (lines quiz [ "grade_requested" ])

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_flow_python" [
    "drafts", [
      case "checked before the count, named by draft index" drafts_are_checked_before_the_count_and_items_named_by_draft_index;
      case "an item asked again twice is asked once" an_item_asked_again_twice_in_one_session_is_asked_once;
    ];
    "grading", [
      case "a second dispute" a_second_dispute_names_the_judged_verdict_and_the_next_grade_request;
      case "a waiting grade before an open ask" a_waiting_grade_is_listed_before_an_open_ask;
      case "grade failure details" grade_failures_keep_a_detail_only_when_it_says_something;
      case "a record read twice" a_dispute_takes_a_record_read_twice_from_the_page_read_last;
    ];
    "frame", [ case "halving down to one record" an_author_request_halves_down_to_one_record ];
  ]
