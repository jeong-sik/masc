open Masc_tui_protocol
open Test_protocol_net_fixture

(* The projection used by test_operator_quiz_golden. The host adds the
   instance namespace and the live installation to the worker's output. *)
let observation instance_id =
  let fixture = "fixtures/operator_quiz/grading/observation.json" in
  let root = if Sys.file_exists "test/fixtures" then "test" else "../.." in
  let output = Yojson.Safe.from_file (Filename.concat root fixture) in
  let scope row =
    let name = Yojson.Safe.Util.to_string (json_field "lane_id" row) in
    let fields = List.remove_assoc "lane_id" (Yojson.Safe.Util.to_assoc row) in
    `Assoc (("lane_id", `String (instance_id ^ "/" ^ name)) :: fields)
  in
  let rows = Yojson.Safe.Util.to_list (json_field "rows" output) in
  let instance =
    `Assoc [ "instance_id", `String instance_id; "runtime_presence", `String "live";
             "configuration", `Assoc ["id", `String "course"] ]
  in
  `Assoc ["instances", `List [instance]; "rows", `List (List.map scope rows)]

let read_observation () =
  let open Wire_study in
  let study : Wire_lane_addons.study =
    { instance_id = "worker"; questions_lane = "quiz/questions";
      measures_lane = "quiz/measures"; review_lane = "quiz/review" }
  in
  let json = observation study.instance_id in
  let report ask_id =
    let target = { declaration_id = "course"; ask_id; title = "Course"; study } in
    match expect_ok "published observation" (decode (Snapshot target) json) with
    | Results results -> results
    | Latest_answer _ -> Alcotest.fail "expected the observed round"
  in
  let graded = report "s01-ask" in
  (match graded.round with
   | [ { verdict = Correct; response = Some ["Plans"; "Facts"];
         expected = Choices ["Facts"; "Plans"]; _ };
       { verdict = Void; response = Some ["facts, I think"];
         expected = Rubric ["facts"; "not plans"]; rationale = Some "the quote is gone"; _ };
       { verdict = Skipped; response = None; _ } ] -> ()
   | _ -> Alcotest.fail "the graded round lost the multi-choice, written or skipped answer");
  (match graded.review, graded.measures with
   | [ { item_id = "keepers"; verdict = Skipped; _ };
       { item_id = "twice-judged"; verdict = Incorrect; rationale = Some "facts only";
         sources = [{ pin = "p-3"; _ }]; _ };
       { item_id = "twice"; verdict = Incorrect; _ } ],
     Some { score = { n = 2; d = 5 }; participation = { n = 5; d = 8 }; _ } -> ()
   | _ -> Alcotest.fail "the review or totals did not come from the worker");
  Alcotest.(check bool) "the open round has no answer key" true ((report "s06-ask").round = [])
