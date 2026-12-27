open Masc_tui_protocol
open Test_protocol_net_fixture

(* The projection used by test_operator_quiz_golden. The host adds the
   instance namespace and the live installation to the worker's output. *)
let observation ?explanation instance_id =
  let fixture = "fixtures/operator_quiz/grading/observation.json" in
  let root = if Sys.file_exists "test/fixtures" then "test" else "../.." in
  let output = Yojson.Safe.from_file (Filename.concat root fixture) in
  let scope row =
    let name = Yojson.Safe.Util.to_string (json_field "lane_id" row) in
    let fields = List.remove_assoc "lane_id" (Yojson.Safe.Util.to_assoc row) in
    let fields = match name, explanation with
      | ("quiz/questions" | "quiz/review"), Some text ->
          let data = Yojson.Safe.Util.to_assoc (json_field "fields" row) in
          ("fields", `Assoc (("explanation", `String text) :: data)) :: List.remove_assoc "fields" fields
      | _, (None | Some _) -> fields
    in
    `Assoc (("lane_id", `String (instance_id ^ "/" ^ name)) :: fields)
  in
  let rows = Yojson.Safe.Util.to_list (json_field "rows" output) in
  let instance =
    `Assoc [ "instance_id", `String instance_id; "runtime_presence", `String "live"; "stopping", `Bool false;
             "configuration", `Assoc ["id", `String "course"] ]
  in
  `Assoc ["instances", `List [instance]; "rows", `List (List.map scope rows)]

let resolve_replacement () =
  let open Wire_study in
  let ask declaration_id ask_id worker answered_at =
    let study = [
      "instance_id", `String worker; "questions_lane", `String "quiz/questions";
      "sessions_lane", `String "quiz/sessions";
      "review_lane", `String "quiz/review"; "measures_lane", `String "quiz/measures" ] in
    `Assoc [ "declaration_id", `String declaration_id; "ask_id", `String ask_id;
             "title", `String "Course"; "asked_at", `Int 1; "questions", `List [];
             "study", `Assoc study;
             "resolution", `Assoc [ "state", `String "answered"; "answered_at", `Int answered_at;
                                    "answered_question_ids", `List [`String "q1"] ] ]
  in
  let others = [ask "other" "s01-ask" "wrong-course" 4; ask "course" "later" "wrong-ask" 3] in
  let newest = expect_ok "latest answered study" (decode Latest (`Assoc ["asks", `List others])) in
  (match newest with
   | Latest_answer (Some { declaration_id = "other"; _ }) -> ()
   | Latest_answer _ | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "did not find the newest answer");
  let while_stopped ?(rest = others) fields =
    let newer = Yojson.Safe.Util.to_assoc (ask "course" "s01-ask" "gone" 5) in
    let waiting = `Assoc (("study", `Assoc fields) :: List.remove_assoc "study" newer) in
    decode Latest (`Assoc ["asks", `List (waiting :: rest)]) in
  let waiting = ["state", `String "waiting_for_worker"] and disabled = ["state", `String "disabled"] in
  Alcotest.(check bool) "wait for the latest enabled installation during a restart" true
    (while_stopped waiting = Ok (Recorded_awaiting_worker { declaration_id = "course"; ask_id = "s01-ask" }));
  Alcotest.(check bool) "a disabled installation does not hide the latest enabled answer" true
    (while_stopped disabled = Ok newest);
  Alcotest.(check bool) "no worker lookup when all the quizzes are disabled" true
    (while_stopped ~rest:[] disabled = Ok (Latest_answer None));
  List.iter (fun state ->
      Alcotest.(check bool) "a waiting invitation cannot name an old worker" true
        (Result.is_error (while_stopped (("instance_id", `String "gone") :: state))))
    [waiting; disabled];
  let query = Resolve { declaration_id = "course"; ask_id = "s01-ask" } in
  Alcotest.(check string) "only the addressed question"
    "/api/v1/lane-addons/asks?declaration_id=course&ask_id=s01-ask" (path query);
  List.iter (fun row ->
      Alcotest.(check bool) "cannot switch the installation or question" true
        (Result.is_error (decode query row))) others;
  let address = json_field "study" (ask "course" "s01-ask" "replacement" 2) in
  let resolve study resolution =
    expect_ok "resolve answer" (decode query (`Assoc [
        "declaration_id", `String "course"; "ask_id", `String "s01-ask"; "study", study;
        "resolution", resolution ])) in
  let state name = `Assoc ["state", `String name] in
  List.iter (function
      | Latest_answer None -> ()
      | Latest_answer (Some _) | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "an unavailable question led to a grade")
    [resolve `Null `Null; resolve address (state "open"); resolve address (state "withdrawn")];
  Alcotest.(check bool) "a missing worker does not undo the answer" true
    (resolve `Null (state "answered")
     = Recorded_awaiting_worker { declaration_id = "course"; ask_id = "s01-ask" });
  match resolve address (state "answered") with
  | Latest_answer (Some target) ->
      let snapshot = Snapshot target in
      Alcotest.(check string) "inspect only the worker named by the answer receipt"
        "/api/v1/lane-addons?instance_id=replacement" (path snapshot);
      Alcotest.(check bool) "the original worker no longer supplies the score" true
        (Result.is_error (decode snapshot (observation "old")));
      (match expect_ok "the new worker has this answer" (decode snapshot (observation "replacement")) with
       | Results { round = {item_id = "multi"; _} :: _; _ } -> ()
       | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "the replacement did not resume this answer")
  | Latest_answer None | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "the answer was lost during replacement"

let read_observation () =
  resolve_replacement ();
  let open Wire_study in
  let study : Wire_lane_addons.study =
    { instance_id = "worker"; questions_lane = "quiz/questions";
      measures_lane = "quiz/measures"; review_lane = "quiz/review"; sessions_lane = "quiz/sessions" }
  in
  let json = observation study.instance_id in
  let report ?(json = json) ask_id =
    let target = { declaration_id = "course"; ask_id; title = "Course"; study } in
    match expect_ok "published observation" (decode (Snapshot target) json) with
    | Results results -> results
    | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "expected the observed round"
  in
  let graded = report "s01-ask" in
  (match graded.round with
   | [ { verdict = Correct; response = Some ["Plans"; "Facts"];
         expected = Choices ["Facts"; "Plans"]; _ };
       { verdict = Void; response = Some ["facts, I think"];
         expected = Withheld; rationale = Some "the quote is gone"; _ };
       { verdict = Skipped; response = None; _ } ] -> ()
   | _ -> Alcotest.fail "the graded round lost the multi-choice, written or skipped answer");
  (match graded.review, graded.measures with
   | [ { item_id = "keepers"; verdict = Skipped; _ };
       { item_id = "twice-judged"; verdict = Incorrect; expected = Withheld; rationale = Some "facts only";
         response = Some ["Facts"]; sources = [{ pin = "p-3"; _ }]; _ };
       { item_id = "twice"; verdict = Incorrect; expected = Choices ["Facts"];
         response = Some ["Plans"]; judgment_id = None; _ } ],
     Some { score = { n = 2; d = 5 }; participation = { n = 5; d = 8 }; _ } -> ()
   | _ -> Alcotest.fail "the review or totals did not come from the worker");
  let review_rows = Yojson.Safe.Util.to_list (json_field "rows" json)
    |> List.filter (fun row ->
         json_field "lane_id" row = `String (study.instance_id ^ "/" ^ study.review_lane)) in
  let review_only = `Assoc ["instances", json_field "instances" json; "rows", `List review_rows] in
  let isolated = report ~json:review_only "s01-ask" in
  Alcotest.(check bool) "review contains the graded responses without any question history" true
    (isolated.round = [] && isolated.review = graded.review);
  Alcotest.(check bool) "the open round has no answer key" true ((report "s06-ask").round = []);
  let json = observation ~explanation:"Original reasoning" study.instance_id in
  (match (report ~json "s04-ask").round with
   | [{ item_id = "twice"; verdict = Incorrect; expected = Choices ["Facts"];
        response = Some ["Plans"]; explanation = Some "Original reasoning"; _ }] -> ()
   | _ -> Alcotest.fail "the answer marked by the original key must retain its lesson");
  (match (report ~json "s02-ask").round, (report ~json "s03-ask").round with
   | [ { verdict = Correct; expected = Withheld; explanation = None;
         response = Some ["Plans"]; rationale = Some "both are in the post";
         sources = [{ pin = "p-3"; _ }]; _ } ],
     [ { verdict = Incorrect; expected = Withheld; explanation = None;
         response = Some ["Facts"]; rationale = Some "facts only";
         sources = [{ pin = "p-3"; _ }]; _ } ] -> ()
   | _ -> Alcotest.fail "a reversed judgment must replace the author's lesson in both directions");
  (match report ~json "s01-ask" with
   | { round = [ { expected = Choices _; explanation = Some "Original reasoning"; _ };
                 { expected = Withheld; explanation = None; _ };
                 { verdict = Skipped; expected = Choices _; explanation = Some _; _ } ];
       review = [ { expected = Choices _; explanation = Some _; _ };
                  { item_id = "twice-judged"; expected = Withheld; explanation = None;
                    rationale = Some "facts only"; response = Some ["Facts"]; _ };
                  { item_id = "twice"; expected = Choices ["Facts"]; response = Some ["Plans"];
                    explanation = Some "Original reasoning"; _ } ]; _ } -> ()
   | _ -> Alcotest.fail "only usable keys can teach the original explanation in either view")
