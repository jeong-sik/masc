open Keeper_fork_workload

let mixed () =
  let compute ~base_path:_ (r:S.row) =
    let draft text input_tokens output_tokens =
      Ok F.{text;runtime="fixture";input_tokens;output_tokens} in
    match r.input.source with
    | Thought {call="0";_} -> draft "expected" (Some 3) (Some 2)
    | Thought {call="1";_} -> draft "wrong" None None
    | Thought {call="2";_} -> Error (R.Rejected "refused")
    | Thought _ -> raise Exit
    | Panel _ | Panel_delivery _ | Dialogue _ -> assert false in
  let model = {source=`Fixture;question=(fun _ r -> r);compute;
               correct=Some (fun _ (d:F.draft) -> d.text="expected")} in
  let sample model = Eio_main.run @@ fun env ->
    run ~emit:ignore ~model env ~jobs:4 ~delay:0. ~spacing:0. ~varied:false ~trial:1 Independent in
  let result = sample model in
  let int = Alcotest.(check int) in
  int "all four reached the parent" 4 result.joined;
  int "model answers" 2 result.answered;
  int "correct" 1 result.correct;
  int "wrong" 1 result.wrong;
  int "refusal and exception" 2 result.failed;
  int "unknown usage" 3 result.missing_usage;
  int "reported input" 3 result.input_tokens;
  int "reported output" 2 result.output_tokens;
  let failed = sample {model with compute=(fun ~base_path:_ _ -> raise Exit)} in
  int "failures still join" 4 failed.joined;
  int "no answer" 0 failed.answered;
  int "no wrong answer" 0 failed.wrong;
  int "no successful answer" 0 failed.correct;
  int "no reported usage" 4 failed.missing_usage
;;

let compared_batches () =
  Eio_main.run @@ fun env ->
  let sources = [| "first evidence"; "second evidence" |] in
  let batch = String.concat "\n" (Array.to_list sources) in
  let model_for mode =
    let wanted index =
      match mode with
      | Single_request -> batch
      | Serial_forks | Independent_forks -> sources.(index)
    in
    let question index (input : F.input) = { input with context = wanted index } in
    let compute ~base_path:_ (row : S.row) =
      let text, input_tokens =
        match mode with
        | Independent_forks when row.input.context = sources.(1) -> "stale evidence", None
        | Single_request -> "first evidence \r\nsecond evidence  ", Some 10
        | Serial_forks | Independent_forks -> row.input.context, Some 10
      in
      Ok F.{ text; runtime = "fixture"; input_tokens; output_tokens = Some 1 }
    in
    let correct (row : S.row) (answer : F.draft) =
      match row.input.source with
      | Thought { call; _ } ->
          let expected = String.split_on_char '\n' (wanted (int_of_string call)) in
          matches_codes ~expected answer.text
      | Dialogue _ | Panel _ | Panel_delivery _ -> false
    in
    { source = `Fixture; question; compute; correct=Some correct }
  in
  let results = ref [] in
  let record ~position ~mode ~requests result =
    results := (position, mode, requests, result) :: !results
  in
  compare_trial ~record ~model_for env ~sources:(Array.length sources) ~trial:2;
  (match List.rev !results with
   | [ (1, Serial_forks, serial_requests, Measured serial)
     ; (2, Independent_forks, independent_requests, Measured independent)
     ; (3, Single_request, single_requests, Measured single)
     ] ->
       let int = Alcotest.(check int) and bool = Alcotest.(check bool) in
       int "serial references" 2 serial_requests;
       int "parallel references" 2 independent_requests;
       int "one request saw the full reference set" 1 single_requests;
       int "serial forks shared one resource" 1 serial.peak_active;
       int "all parallel results joined, including an incorrect one" 2 independent.joined;
       int "one parallel response used the wrong evidence" 1 independent.wrong;
       int "one parallel response lacked usage" 1 independent.missing_usage;
       bool "serial batch is correct" true (all_requests_correct ~requests:serial_requests serial);
       bool "parallel batch with the stale answer fails" false
         (all_requests_correct ~requests:independent_requests independent);
       bool "each line of the single response is graded like a fork response" true
         (all_requests_correct ~requests:single_requests single)
   | _ -> Alcotest.fail "the trial did not record all three configurations in order")
;;

let audit_orders ~case ~expected_text ~requests_per_trial ~run_trial ~records ~blind =
  let module J = Yojson.Safe.Util in
  let field json name = J.member name json in
  let string json name = field json name |> J.to_string in
  let int json name = field json name |> J.to_int in
  let time json name = field json name |> J.to_float in
  let elements json name = field json name |> J.to_list in
  let change json key value = `Assoc ((key,value) :: List.remove_assoc key (J.to_assoc json)) in
  let observations = ref records and candidates = ref blind and next = ref 0 in
  for trial = 2 to Array.length comparison_orders do
    let new_candidate_id () = incr next; Printf.sprintf "id-%d" !next in
    run_trial ~trial ~new_candidate_id
      ~record:(fun row -> observations := row :: !observations)
      ~blind:(fun row -> candidates := row :: !candidates)
  done;
  let observations = !observations in
  let reviews = List.map (fun candidate ->
    Alcotest.(check string) "every reviewer receives the ordered final result"
      expected_text (string candidate "text");
    let id = string candidate "candidate_id" in
    let row = List.find (fun row -> string row "arm_id" = id) observations in
    let at = J.to_float (field row "input_ready_at") +. 60. in
    `Assoc ["case_id", field candidate "case_id"; "candidate_id", `String id;
           "candidate_sha256", `String (F.digest candidate); "reviewer", `String "second reader";
           "review_id", `String ("review/" ^ id); "rubric", `String "counts-v1";
           "evidence_ref", `String ("score/" ^ id); "blind", `Bool true;
           "decision", `String (if id = "opaque-z" then "rejected" else "accepted");
           "decided_at", `Float at]) !candidates in
  let receipt ~retry id =
    let attempt suffix =
      `Assoc ["provider_request_id", `String (id ^ suffix); "model", `String "fixture";
             "uncached_input_tokens", `Int 1; "cache_read_tokens", `Int 1;
             "cache_write_tokens", `Int 2; "output_tokens", `Int 2] in
    let attempts = if retry then [attempt "/1"; attempt "/2"] else [attempt "/1"] in
    `Assoc ["request_id", `String id; "receipt_ref", `String ("ledger/" ^ id);
           "attempt_count", `Int (List.length attempts); "attempts", `List attempts] in
  let usage =
    List.concat_map (fun row -> List.map (fun start ->
        receipt ~retry:(string row "arm_id" = "opaque-z") (string start "request_id"))
        (elements row "worker_starts")) observations
    @ List.map (fun review -> receipt ~retry:false (string review "review_id")) reviews in
  let evaluate = Keeper_fork_evidence_score.evaluate ~case in
  let full = require (evaluate ~observations ~reviews ~usage) in
  let single report = List.find (fun row -> string row "mode" = "single-request")
      (elements report "modes") in
  let count = Alcotest.(check int) in
  count "all six orders have complete receipts" 6 (int full "complete_triples");
  count "each trial accounts for every worker"
    (requests_per_trial * Array.length comparison_orders)
    (List.fold_left (fun n row -> n + int row "started") 0 (elements full "arms"));
  count "each approved batch counted once" 5 (int (single full) "accepted");
  count "rejected batch retained" 1 (int (single full) "rejected");
  count "cache, retry, review and rejected batch included" 78 (int (single full) "known_tokens");
  Alcotest.(check (float 0.001)) "time spent on the rejected batch counts" 72000.
    (J.to_float (field (single full) "ms_per_accepted"));
  Alcotest.(check (float 0.001)) "tokens per approval" 15.6
    (J.to_float (field (single full) "tokens_per_accepted"));
  (* Delay only the final blind release and its reviewers. No worker,
     queue receipt, answer, decision or billed attempt has changed. *)
  let last row = int row "trial" = Array.length comparison_orders in
  let delay row key = change row key (`Float (time row key +. 15.)) in
  let held = List.map (fun row ->
    if last row then delay row "batch_released_at" else row) observations in
  let delayed_reviews = List.map (fun review ->
    let id = string review "candidate_id" in
    if List.exists (fun row -> last row && string row "arm_id" = id) observations
    then delay review "decided_at" else review) reviews in
  let delayed = require (evaluate ~observations:held ~reviews:delayed_reviews ~usage) in
  let near = Alcotest.(check (float 0.001)) in
  let delta key = time (single delayed) key -. time (single full) key in
  near "one 15 s hold across five approvals" 3000. (delta "ms_per_accepted");
  near "only the wait absorbs that hold" 3000. (delta "batch_wait_ms_per_accepted");
  near "post-release latency is unchanged" 0. (delta "release_to_decision_ms_per_accepted");
  near "run and review exclude the hold" 0. (delta "ms_excluding_batch_wait_per_accepted");
  let arm report id = List.find (fun row -> string row "arm_id" = id) (elements report "arms") in
  List.iter (fun original ->
    let row = arm full (string original "arm_id") in
    near "decision wall time partitions at finish and release" (time row "decision_ms")
      (time row "run_wall_ms" +. time row "batch_wait_ms" +. time row "release_to_decision_ms");
    near "last parent receipt survives scoring" (time original "last_parent_intake_ms")
      (time row "last_parent_intake_ms");
    let expected_peak = if string original "mode" = "independent-forks" then 2 else 1 in
    count "independent sources overlap only within their stage" expected_peak
      (int row "peak_active")) observations;
  let rates_absent mode =
    List.iter (fun key -> if field mode key <> `Null then Alcotest.fail key)
      ["ms_per_accepted"; "tokens_per_accepted"; "run_wall_ms_per_accepted";
       "batch_wait_ms_per_accepted"; "release_to_decision_ms_per_accepted";
       "ms_excluding_batch_wait_per_accepted"] in
  let rejected = List.map (fun r -> change r "decision" (`String "rejected")) reviews in
  let none = require (evaluate ~observations ~reviews:rejected ~usage) in
  count "completed reviews can reject every answer" 6 (int (single none) "rejected");
  List.iter rates_absent (elements none "modes");
  let withheld label evidence =
    let report = require evidence in
    count label 5 (int report "complete_triples");
    List.iter rates_absent (elements report "modes") in
  withheld "a missing worker receipt" (evaluate ~observations ~reviews ~usage:(List.tl usage));
  withheld "undeclared cost of an outstanding attempt"
    (evaluate ~observations ~reviews ~usage:(change (List.hd usage) "attempt_count" (`Int 3)
                                        :: List.tl usage));
  let reject label result =
    match result with Error _ -> () | Ok _ -> Alcotest.fail label in
  let first_arm = List.hd records in
  let finished = time first_arm "run_finished_at" in
  let released = J.to_float (field first_arm "batch_released_at") in
  let alter target key value =
    List.map (fun row ->
      if string row "arm_id" = string target "arm_id" then change row key value
      else row) observations in
  let wrong_first key value = evaluate ~observations:(alter first_arm key value) ~reviews ~usage in
  let jumped = require (wrong_first "input_ready_at" (`Float (time first_arm "input_ready_at" -. 30.))) in
  let initial report = arm report (string first_arm "arm_id") in
  let difference key = time (initial jumped) key -. time (initial full) key in
  near "clock step leaves the monotonic duration intact" 0. (difference "run_elapsed_ms");
  near "a forward jump appears in the wall clock" 30000. (difference "wall_minus_monotonic_ms");
  reject "finish after blind release" (wrong_first "run_finished_at" (`Float (released +. 1.)));
  reject "first run overlaps the second" (wrong_first "run_finished_at" (`Float released));
  reject "last receipt disappeared" (wrong_first "last_parent_intake_ms" `Null);
  reject "intake time contradicts its receipt"
    (wrong_first "last_parent_intake_ms" (`Float (time first_arm "last_parent_intake_ms" +. 1.)));
  reject "one worker cannot be concurrent with itself" (wrong_first "peak_active" (`Int 2));
  let independent = List.find (fun r -> string r "mode" = "independent-forks") records in
  reject "workers from successive stages cannot be counted together"
    (evaluate ~observations:(alter independent "peak_active" (`Int 3)) ~reviews ~usage);
  let premature_stage row =
    let adjust start =
      if field start "stage_id" = `String "handoff"
      then change start "worker_start_ms" (`Float 0.)
      else start in
    change row "worker_starts" (`List (List.map adjust (elements row "worker_starts"))) in
  let early = List.map premature_stage observations in
  if List.exists (fun row -> List.exists (fun e -> field e "stage_id" = `String "handoff")
                  (elements row "worker_starts")) observations then
    reject "handoff before correction arrived" (evaluate ~observations:early ~reviews ~usage);
  let premature = List.map (fun review ->
    if string review "candidate_id" = string first_arm "arm_id"
    then change review "decided_at" (`Float ((finished +. released) /. 2.))
    else review) reviews in
  reject "scored before the blind file was released" (evaluate ~observations ~reviews:premature ~usage);
  let duplicate = `Assoc (("input_ready_at", `Float 0.) :: J.to_assoc (List.hd observations)) in
  reject "two clocks for one arm"
    (evaluate ~observations:(duplicate :: List.tl observations) ~reviews ~usage);
  let understated = List.map (fun r ->
    change r "attempts" (`List (List.map (fun a -> change a "output_tokens" (`Int 0))
      (elements r "attempts")))) usage in
  reject "the provider ledger omits observed output" (evaluate ~observations ~reviews ~usage:understated);
  let first = List.hd reviews in
  let bad_review key value = evaluate ~observations ~usage
      ~reviews:(change first key value :: List.tl reviews) in
  reject "an unrelated grade was counted" (bad_review "candidate_sha256" (`String (F.digest `Null)));
  reject "a timestamp before intake was counted" (bad_review "decided_at" (`Float 1.));
  reject "a disclosed arm was graded" (bad_review "blind" (`Bool false));
  reject "one position counted twice" (evaluate ~observations:(List.hd observations :: observations)
                                      ~reviews ~usage);
  reject "one usage receipt counted twice" (evaluate ~observations ~reviews ~usage:(List.hd usage :: usage));
  let partial = require (evaluate ~observations:records ~reviews:[] ~usage:[]) in
  count "an ungraded answer remains outstanding" 1 (int (single partial) "unscored");
  count "the remaining five orders stay in the denominator" 5 (int (single partial) "missing")
;;

type fixture_mode = Separate_sources | Corrected_handoff | Refusal | Harness_failure | Request_timeout

let evidence_case mode =
  Eio_main.run @@ fun env ->
  let prior_fs = Fs_compat.get_fs_opt () in
  Fs_compat.set_fs env#fs;
  Fun.protect ~finally:(fun () -> match prior_fs with
    | None -> Fs_compat.clear_fs ()
    | Some fs -> Fs_compat.set_fs fs) @@ fun () ->
  let fail_branch = mode = Refusal in
  let stage id instruction sources =
    let source (name, text) = `Assoc ["id", `String name; "text", `String text] in
    `Assoc ["id", `String id; "instruction", `String instruction;
            "sources", `List (List.map source sources)] in
  let extract = stage "draft" "Extract the count." ["one","count 10"; "two","count 4"] in
  let case_id, goal, expected_text, stages = match mode with
    | Separate_sources -> "sources", "Give the counts in order.", "10\n\n4", [extract]
    | Corrected_handoff | Refusal | Harness_failure | Request_timeout ->
      let audit = stage "correct" "Apply the correction."
          ["audit","The second count should be 3."] in
      let publish = stage "handoff" "Report the reviewed count." ["target","in pairs"] in
      "revision", "Report the corrected count.", "13 pairs", [extract; audit; publish] in
  let case = `Assoc ["case_id", `String case_id; "goal", `String goal; "stages", `List stages]
      |> Keeper_fork_evidence_trial.of_json |> require in
  let module J = Yojson.Safe.Util in
  let field json name = J.member name json in
  let string json name = field json name |> J.to_string in
  let elements json name = field json name |> J.to_list in
  let text_list json name = List.map (fun entry -> string entry "text") (elements json name) in
  let sample = Alcotest.(check (list string)) in
  let text = Alcotest.(check string) in
  let compute ~base_path:_ (row : S.row) =
    if row.input.task <> None || row.input.basis <> None || row.input.persona <> ""
    then Alcotest.fail "evidence trials inherited an unrelated scenario";
    let context = Yojson.Safe.from_string row.input.context in
    let draft text = Ok F.{text;runtime="lab.fixture";input_tokens=Some 4;output_tokens=Some 2} in
    match field context "stages" with
    | `List [first] ->
      sample "the single request sees both independent inputs" ["count 10"; "count 4"]
        (text_list first "sources");
      draft "10\n\n4"
    | `List [first; audit; last] ->
      sample "single request sees both first-stage sources" ["count 10"; "count 4"]
        (text_list first "sources");
      sample "single request sees the correction" ["The second count should be 3."]
        (text_list audit "sources");
      sample "single request sees the unit" ["in pairs"] (text_list last "sources");
      draft "13 pairs"
    | `Null ->
      let source = field context "source" in
      let previous = text_list context "previous_answers" in
      (match string source "id" with
       | "one" ->
         sample "first source has no previous stage" [] previous;
         text "first frozen source" "count 10" (string source "text");
         draft "10"
       | "two" ->
         sample "second source has no previous stage" [] previous;
         text "second frozen source" "count 4" (string source "text");
         if fail_branch then Error (R.Rejected "fixture refusal") else draft "4"
       | "audit" ->
         if fail_branch then Alcotest.fail "a dependent stage started after a failed answer";
         text "frozen correction" "The second count should be 3." (string source "text");
         sample "correction receives earlier answers in source order" ["10"; "4"] previous;
         draft "13"
       | "target" ->
         sample "handoff sees the corrected count alone" ["13"] previous;
         text "handoff receives the unit" "in pairs" (string source "text");
         draft "13 pairs"
       | _ -> Alcotest.fail "unexpected source")
    | _ -> Alcotest.fail "single request changed the stage layout" in
  let waves = ref 0 in
  let no_answer, _ = Eio.Promise.create () in
  let stalled_workspace = ref None in
  let worker question =
    incr waves;
    if mode = Harness_failure && !waves = 3 then
      Fun.protect ~finally:(fun () -> raise (Sys_error "fixture cleanup failed")) (fun () -> ());
    let stall_second_source = mode = Request_timeout && !waves = 2 in
    (* A rendezvous produces an observed peak of two regardless of which
       source starts first. Never hold a serial or interrupted request. *)
    let ready, release = Eio.Promise.create () in
    let waiting = ref false in
    let compute ~base_path (row : S.row) =
      match row.input.source with
      | Thought {call="two";_} when stall_second_source ->
        stalled_workspace := Some base_path;
        Eio.Promise.await no_answer
      | Thought {resource=None;call=("one"|"two");_}
        when mode = Separate_sources || mode = Corrected_handoff ->
        (if !waiting then Eio.Promise.resolve release ()
         else (
           waiting := true;
           Eio.Time.with_timeout_exn env#clock 5. (fun () -> Eio.Promise.await ready)));
        compute ~base_path row
      | _ -> compute ~base_path row in
    {source=`Fixture; question; compute; correct=None} in
  let ids = ref ["opaque-z"; "opaque-b"; "opaque-a"] in
  let new_candidate_id () =
    match !ids with
    | id :: rest -> ids := rest; id
    | [] -> Alcotest.fail "too many arms" in
  let records = ref [] and blind = ref [] in
  let record row =
    (match field row "candidate_id" with
     | `Null -> ()
     | `String id ->
       if not (List.exists (fun candidate -> string candidate "candidate_id" = id) !blind)
       then Alcotest.fail "an observation names a candidate absent from the grader file"
     | _ -> Alcotest.fail "unexpected candidate ID");
    records := row :: !records in
  let deadline_s = match mode with
    | Request_timeout -> Some 1.5
    | Separate_sources | Corrected_handoff | Refusal | Harness_failure -> None in
  let run_trial ~trial ~new_candidate_id ~record ~blind =
    Keeper_fork_evidence_trial.run ?deadline_s env ~case ~trial ~new_candidate_id ~worker
      ~run_id:"batch" ~runtime:"lab.fixture" ~max_output_tokens:64 ~record ~blind in
  run_trial ~trial:1 ~new_candidate_id ~record ~blind:(fun row -> blind := row :: !blind);
  let records = List.rev !records and blind = List.rev !blind in
  let deliveries = List.concat_map (fun row -> elements row "deliveries") records in
  let receipts = List.map (fun row -> string row "parent_queue_receipt") deliveries in
  let count, statuses, candidate_ids = match mode with
    | Separate_sources | Corrected_handoff ->
      (if mode = Separate_sources then 5 else 9),
      List.init 3 (fun _ -> "awaiting-blind-score"), ["opaque-a"; "opaque-b"; "opaque-z"]
    | Refusal -> 5, ["awaiting-blind-score"; "failed"; "failed"], ["opaque-z"]
    | Harness_failure -> 7, ["awaiting-blind-score"; "harness-error"; "awaiting-blind-score"],
      ["opaque-a"; "opaque-z"]
    | Request_timeout -> 6, ["awaiting-blind-score"; "timed-out"; "awaiting-blind-score"],
      ["opaque-a"; "opaque-z"] in
  Alcotest.(check int) "every finished request reached the parent queue" count (List.length receipts);
  Alcotest.(check int) "different requests have different receipts" count
    (List.length (List.sort_uniq String.compare receipts));
  sample "arm scores are pending and failures remain visible" statuses
    (List.map (fun row -> string row "status") records);
  sample "failed arms are absent and opaque order hides arm position"
    candidate_ids
    (List.map (fun row -> string row "candidate_id") blind);
  if mode = Request_timeout then (
    let timed_out = List.find (fun row -> string row "status" = "timed-out") records in
    sample "the unfinished worker's receipt can still be requested" ["one";"two"]
      (List.map (fun row -> string row "call_id") (elements timed_out "worker_starts"));
    sample "the timed-out arm preserves the answer admitted before the timeout" ["one"]
      (List.map (fun row -> string row "call_id") (elements timed_out "deliveries"));
    match !stalled_workspace with
    | None -> Alcotest.fail "the stalled request never started"
    | Some path -> Alcotest.(check bool) "the timed-out workspace is removed" false (Sys.file_exists path));
  if mode = Harness_failure then (
    let failed = List.find (fun row -> string row "status" = "harness-error") records in
    sample "protected cleanup failure preserves earlier wave receipts" ["one"; "two"]
      (List.map (fun row -> string row "call_id") (elements failed "deliveries")));
  List.iter (fun row ->
    text "the final answer alone is available for review" expected_text (string row "text");
    sample "blind review exposes only case, candidate and content"
      ["candidate_id"; "case_id"; "text"]
      (J.keys row |> List.sort String.compare)) blind;
  match mode with
  | Separate_sources | Corrected_handoff ->
    audit_orders ~case ~expected_text ~requests_per_trial:count ~run_trial ~records ~blind
  | Refusal | Harness_failure | Request_timeout ->
    let summary = require (Keeper_fork_evidence_score.evaluate ~case ~observations:records
                              ~reviews:[] ~usage:[]) in
    let serial = List.find (fun row -> string row "mode" = "serial-forks")
        (elements summary "modes") in
    Alcotest.(check int) "a failed run stays in its own denominator" 1
      (J.to_int (field serial "failed"));
    Alcotest.(check int) "missing orders stay distinct" 5 (J.to_int (field serial "missing"));
    let failed = List.find (fun row -> string row "mode" = "serial-forks") records in
    let detail = List.find (fun row -> field row "arm_id" = field failed "arm_id")
        (elements summary "arms") in
    if field detail "decision_excluding_batch_wait_ms" <> `Null
       || field detail "release_to_decision_ms" <> `Null
    then Alcotest.fail "failed run has no decision";
    if (mode = Harness_failure || mode = Request_timeout) && field detail "peak_active" <> `Null
    then Alcotest.fail "an interrupted stage cannot report a complete peak";
    let prior = List.find (fun d -> string d "status" = "answered") (elements failed "deliveries") in
    let usage = [`Assoc ["request_id", field prior "request_id"; "receipt_ref", `String "ledger";
                         "attempt_count", `Int 0; "attempts", `List []]] in
    (match Keeper_fork_evidence_score.evaluate ~case ~observations:records ~reviews:[] ~usage with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "an answered call in a failed arm had zero provider attempts")
;;

let () =
  Alcotest.run "fork metrics" ["outcomes",[
    Alcotest.test_case "durable settlement and answer quality" `Quick mixed;
    Alcotest.test_case "matched modes grade all joined evidence" `Quick compared_batches;
    Alcotest.test_case "compare two independent sources through review" `Quick
      (fun () -> evidence_case Separate_sources);
    Alcotest.test_case "compare a correction and the final handoff through review" `Quick
      (fun () -> evidence_case Corrected_handoff);
    Alcotest.test_case "failed branch cannot advance or enter blind scoring" `Quick (fun () -> evidence_case Refusal);
    Alcotest.test_case "harness failure preserves other arms and their candidates" `Quick
      (fun () -> evidence_case Harness_failure);
    Alcotest.test_case "a timed-out arm preserves receipts and other candidates" `Quick
      (fun () -> evidence_case Request_timeout)]]
;;
