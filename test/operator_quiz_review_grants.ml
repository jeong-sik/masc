(* Reviews pin their input questions. A wider binding during a review
   must not become a new condition on grading or asking them later. *)
open Operator_quiz_fake_host
module W = Operator_quiz_worker_harness
module R = Q.Parts.Response

let mode = Q.Parts.Study.Review ()

let source_ids quiz session_id =
  List.map (fun (grant : Addon_records.Grant.t) -> grant.source_id) (session quiz session_id).grants
  |> List.sort String.compare

let grade_after_an_unrelated_source_is_removed state =
  let quiz = quiz state in
  let first = asked quiz [ (fun p -> text_draft (material p 0) "the ledger records facts") ] in
  answer quiz first [ R.Skipped ];
  let repeat = compose ~mode ~binding:(binding_of [ board; wiki ]) ~action:"repeat" quiz in
  W.check_strings "only the original Board grant is needed" [ "board" ] (source_ids quiz repeat);
  let worker = W.start state in
  ignore (W.observe worker);
  let ask = one "still open after a Board-only restart" (W.requests worker) in
  W.answer_ask quiz.host ask (R.to_json (R.Wrote "plans"));
  W.run_host worker quiz.host;
  let grade = one "only the grader is due" (W.requests worker) in
  W.check_string "written grade" "grade" (str (get "output" grade));
  let source = one "source" (items (get "sources" (exact_payload grade))) in
  W.check_string "the grader can read the old quote" "the ledger records facts" (str (get "quote" source));
  quiz.host.grade <- judging "incorrect";
  W.run_host worker quiz.host;
  let again = W.act worker "again" [ "kind", `String "compose"; "mode", `String "review"; "questions", `Int 1 ] in
  W.check_string "still eligible for another review" "asked" (str (get "review" (get "result" again)));
  let next = one "next question" (W.requests worker) in
  Alcotest.(check bool) "the same written question" true
    (Yojson.Safe.equal (get "questions" ask) (get "questions" next))

let all_author_inputs_still_matter state =
  let quiz = quiz state in
  quiz.host.wiki <- [ wiki_page "guide" 1 "a page of the wiki" ];
  let cites_board payload =
    let records = items (get "material" payload) in
    Alcotest.(check bool) "the author saw the wiki too" true
      (List.exists (fun record -> get "source_id" record = `String "wiki") records);
    let board = one "cited post" (List.filter (fun record -> get "pin" record = `String "p-1") records) in
    draft board "the ledger records facts" in
  let first = asked ~binding:(binding_of [ board; wiki ]) quiz [ cites_board ] in
  answer quiz first [ R.Skipped ];
  let repeat = compose ~mode ~binding:(binding_of [ board; wiki; repo ]) ~action:"repeat" quiz in
  W.check_strings "the review keeps the uncited input" [ "board"; "wiki" ] (source_ids quiz repeat);
  answer quiz repeat [ R.Skipped ];
  let result = Flow.compose quiz.flow ~mode ~binding ~action_request_id:"board-only" ~questions:1 ~opened_at:50. in
  Alcotest.(check bool) "the original wiki scope is still required" true (result = Ok Flow.Nothing_due)

let union_of_selected_inputs state =
  let quiz = quiz state in
  quiz.host.wiki <- [ wiki_page "guide" 1 "a page of the wiki" ];
  let oldest = asked ~binding:(binding_of [ wiki ]) quiz [ first_quote ] in
  answer ~at:10. quiz oldest [ R.Skipped ];
  let later = asked ~action:"board-only" quiz [ first_quote ] in
  answer ~at:20. quiz later [ R.Skipped ];
  let binding = binding_of [ board; repo; wiki ] in
  let single = compose ~mode ~binding ~action:"single" ~questions:1 quiz in
  W.check_strings "only the oldest miss was selected" [ "wiki" ] (source_ids quiz single);
  answer ~at:30. quiz single [ R.Skipped ];
  let both = compose ~mode ~binding ~action:"both" ~questions:2 quiz in
  W.check_strings "both original grants, no repository" [ "board"; "wiki" ] (source_ids quiz both);
  W.check_int "two questions" 2 (List.length (items (get "questions" (first_of quiz both))))

let cases =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  [ case "a written review survives removing an unrelated source" grade_after_an_unrelated_source_is_removed;
    case "uncited author inputs remain protected" all_author_inputs_still_matter;
    case "carry the grants of just the questions selected" union_of_selected_inputs ]
