open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions

module Graphql_harness_health = Masc.Graphql_harness_health

module Graphql_response_cache = Masc.Graphql_response_cache

module Graphql_node_ref = Masc.Graphql_node_ref

let board_id_or_fail = function
  | Ok id -> id
  | Error error ->
      Alcotest.failf "fixture Board id: %s" (Masc.Board.show_board_error error)

(* 18. Query.taskLoop(window: $window) accepts JSON string enum variables
       ({"window": "WEEK"}), computes loop metrics, rejects unknown enum
       strings, and projects store read failures as TaskLoopUnreadable. *)
let test_task_loop_query_and_enum_variable () =
  let query =
    {|query TaskLoopByWindow($window: TaskLoopWindow!) {
        taskLoop(window: $window) {
          __typename
          ... on TaskLoopSnapshot {
            windowDays
            generatedAt
            windowStart
            windowEnd
            approved
            rejected
            submitToVerdict { samples p50Seconds p90Seconds }
            verdictsWithoutSubmission
            rejectionToNextMove { samples p50Seconds p90Seconds }
            rejectionToResubmission { samples p50Seconds p90Seconds }
            afterRejection { resubmitted released cancelled completed unanswered }
            unreadableRows
          }
          ... on TaskLoopUnreadable {
            windowDays
            generatedAt
            error
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  with_workspace (fun ~base_path ~config ->
    let events_dir =
      Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Events)
    in
    let store = Dated_jsonl.open_store events_dir in
    let now = Unix.gettimeofday () in
    let module K = Workspace_task_loop_event.Key in
    Dated_jsonl.append store
      (`Assoc
         [ (K.event_type, `String Workspace_task_loop_event.transition_type)
         ; (K.recorded_at, `String (Masc_domain.iso8601_of_unix_seconds (now -. 120.0)))
         ; (K.transition_task, `String "task-gql-loop-1")
         ; (K.from_status, `String (Masc_domain.Task_status_tag.to_string In_progress))
         ; (K.to_status, `String (Masc_domain.Task_status_tag.to_string Awaiting_verification))
         ]);
    Dated_jsonl.append store
      (`Assoc
         [ (K.event_type, `String Workspace_task_loop_event.verdict_type)
         ; (K.recorded_at, `String (Masc_domain.iso8601_of_unix_seconds (now -. 30.0)))
         ; (K.verdict_task, `String "task-gql-loop-1")
         ; (K.verdict, `String (Masc_domain.Completion_verdict_tag.to_string Approved))
         ]);
    let json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "WEEK") ])
        query
    in
    Alcotest.(check bool) "no errors for WEEK variable" true
      (member "errors" json = `Null);
    let loop = json |> member "data" |> member "taskLoop" in
    Alcotest.(check string) "snapshot typename" "TaskLoopSnapshot"
      (loop |> member "__typename" |> to_string);
    Alcotest.(check int) "WEEK windowDays" 7
      (loop |> member "windowDays" |> to_int);
    Alcotest.(check int) "approved count" 1
      (loop |> member "approved" |> to_int);
    Alcotest.(check int) "rejected count" 0
      (loop |> member "rejected" |> to_int);
    Alcotest.(check int) "submitToVerdict samples" 1
      (loop |> member "submitToVerdict" |> member "samples" |> to_int);
    Alcotest.(check int) "verdictsWithoutSubmission" 0
      (loop |> member "verdictsWithoutSubmission" |> to_int);
    Alcotest.(check bool) "rejectionToNextMove null" true
      (loop |> member "rejectionToNextMove" = `Null);
    Alcotest.(check int) "unreadableRows" 0
      (loop |> member "unreadableRows" |> to_int);
    let day_json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "DAY") ])
        query
    in
    Alcotest.(check int) "DAY windowDays" 1
      (day_json |> member "data" |> member "taskLoop" |> member "windowDays"
       |> to_int);
    let month_json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "MONTH") ])
        query
    in
    Alcotest.(check int) "MONTH windowDays" 30
      (month_json |> member "data" |> member "taskLoop" |> member "windowDays"
       |> to_int);
    let bad_var =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "YEAR") ])
        query
    in
    Alcotest.(check bool) "invalid enum variable produces error" true
      (List.length (bad_var |> member "errors" |> to_list) >= 1));
  with_workspace (fun ~base_path ~config ->
    let events_dir =
      Dated_jsonl.Store.(dir (at (root_of_base_path ~base_path) Root.Events))
    in
    cleanup_dir events_dir;
    mkdir_p events_dir;
    let tm = Unix.gmtime (Unix.gettimeofday ()) in
    let month_name = Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) in
    write_raw (Filename.concat events_dir month_name) "not-a-directory";
    let json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "WEEK") ])
        query
    in
    Alcotest.(check bool) "unreadable returns union not top-level error" true
      (member "errors" json = `Null);
    let unreadable = json |> member "data" |> member "taskLoop" in
    Alcotest.(check string) "unreadable typename" "TaskLoopUnreadable"
      (unreadable |> member "__typename" |> to_string);
    Alcotest.(check int) "unreadable windowDays" 7
      (unreadable |> member "windowDays" |> to_int);
    Alcotest.(check bool) "unreadable error non-empty" true
      (String.length (unreadable |> member "error" |> to_string) > 0))

(* 19. Query.harnessHealth exposes closed rail/gate/decision enums, exact
       calibration math, and separate decision+reason. *)
let test_harness_health_query () =
  with_workspace @@ fun ~base_path ~config ->
  let query =
    {|query HarnessHealth($since: String, $until: String) {
        harnessHealth(since: $since, until: $until) {
          generatedAt
          scopeNote
          overview { lastSignalAt }
          calibration {
            totalVerdicts
            approveCount
            rejectCount
            labeledCount
            falsePositiveCount
            falseNegativeCount
            agreementRate
            verdictsWithGeneratorRuntime
            distinctRuntimeCount
            distinctRuntimeRate
            unreadableRecordCount
          }
          recentVerdicts {
            timestamp
            taskId
            taskTitle
            agentName
            decision
            reason
            evaluatorRuntime
            notesHash
          }
          recentVerdictsUnreadableCount
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let empty_snap =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "harnessHealth"
  in
  Alcotest.(check bool) "empty lastSignalAt null" true
    (empty_snap |> member "overview" |> member "lastSignalAt" = `Null);
  Alcotest.(check int) "empty totalVerdicts" 0
    (empty_snap |> member "calibration" |> member "totalVerdicts" |> to_int);
  Alcotest.(check bool) "empty distinctRuntimeRate null" true
    (empty_snap |> member "calibration" |> member "distinctRuntimeRate" = `Null);
  let module Review = Masc.Task.Anti_rationalization in
  let req1 : Review.review_request =
    {
      task_title = "approve case";
      task_description = "desc";
      task_id = "task-hh-1";
      completion_notes = "notes-1";
      agent_name = "producer-a";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res1 : Review.review_result =
    {
      verdict = Some (Review.Approve "verified:ok");
      evaluator_runtime = "judge-rt";
      generator_runtime = Some "prod-rt";
      evaluator_execution = None;
      gate = Review.Structured_tool;
      fallback_reason = None;
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Masc.Eval_calibration.record_verdict ~base_path ~task_id:"task-hh-1"
    ~req:req1 ~result:res1 ();
  let req2 : Review.review_request =
    {
      task_title = "reject case";
      task_description = "desc";
      task_id = "task-hh-2";
      completion_notes = "notes-2";
      agent_name = "producer-b";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res2 : Review.review_result =
    {
      verdict = Some (Review.Reject { reason = "missing proof"; flaws = None });
      evaluator_runtime = "judge-rt";
      generator_runtime = Some "judge-rt";
      evaluator_execution = None;
      gate = Review.Structured_tool;
      fallback_reason = None;
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Masc.Eval_calibration.record_verdict ~base_path ~task_id:"task-hh-2"
    ~req:req2 ~result:res2 ();
  let hash1 =
    Masc.Eval_calibration.notes_hash ~task_title:req1.task_title
      ~notes:req1.completion_notes
  in
  Masc.Eval_calibration.record_human_label ~shared_note:None ~base_path ~notes_hash:hash1
    ~human_verdict:Masc.Eval_calibration.Reject_label ~labeler:"op-1"
    ~reason:"actually incomplete";
  Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
  let snap =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "harnessHealth"
  in
  let cal = snap |> member "calibration" in
  Alcotest.(check (float 1e-6)) "distinctRuntimeRate 0.5" 0.5
    (cal |> member "distinctRuntimeRate" |> to_float);
  Alcotest.(check int) "totalVerdicts" 2 (cal |> member "totalVerdicts" |> to_int);
  Alcotest.(check int) "approveCount" 1 (cal |> member "approveCount" |> to_int);
  Alcotest.(check int) "rejectCount" 1 (cal |> member "rejectCount" |> to_int);
  Alcotest.(check int) "labeledCount" 1 (cal |> member "labeledCount" |> to_int);
  Alcotest.(check int) "falsePositiveCount" 1
    (cal |> member "falsePositiveCount" |> to_int);
  Alcotest.(check int) "falseNegativeCount" 0
    (cal |> member "falseNegativeCount" |> to_int);
  Alcotest.(check (float 1e-6)) "agreementRate" 0.0
    (cal |> member "agreementRate" |> to_float);
  let recent = snap |> member "recentVerdicts" |> to_list in
  Alcotest.(check int) "2 recentVerdicts" 2 (List.length recent);
  Alcotest.(check (float 1e-6)) "lastSignalAt is the newest verdict"
    (recent
     |> List.map (fun r -> r |> member "timestamp" |> to_float)
     |> List.fold_left Float.max 0.0)
    (snap |> member "overview" |> member "lastSignalAt" |> to_float);
  let find_verdict tid =
    match
      List.find_opt
        (fun r -> String.equal (r |> member "taskId" |> to_string) tid)
        recent
    with
    | Some r -> r
    | None -> Alcotest.failf "missing verdict %s" tid
  in
  let v1 = find_verdict "task-hh-1" in
  Alcotest.(check string) "v1 decision APPROVE" "APPROVE"
    (v1 |> member "decision" |> to_string);
  Alcotest.(check string) "v1 reason preserves colon" "verified:ok"
    (v1 |> member "reason" |> to_string);
  let v2 = find_verdict "task-hh-2" in
  Alcotest.(check string) "v2 decision REJECT" "REJECT"
    (v2 |> member "decision" |> to_string);
  Alcotest.(check string) "v2 reason" "missing proof"
    (v2 |> member "reason" |> to_string);
  let empty_window =
    exec_ok ~config ~allow_mutations:false
      ~variables_json:
        (`Assoc
           [ ("since", `String "2020-01-01")
           ; ("until", `String "2020-01-02")
           ])
      query
    |> member "data" |> member "harnessHealth"
  in
  Alcotest.(check int) "out-of-range window has 0 verdicts" 0
    (empty_window |> member "calibration" |> member "totalVerdicts" |> to_int)

let test_harness_corrections () =
  with_workspace @@ fun ~base_path ~config ->
  let module Review = Masc.Task.Anti_rationalization in
  let module Cal = Masc.Eval_calibration in
  let open Yojson.Safe.Util in
  let query = {|{
    harnessCorrections {
      recent {
        verdict { taskId notesHash decision reason }
        latestReadableLabel { decision timestamp sharesSubmittedNote }
      }
      unreadableRecordCount
    }
  }|} in
  let read () =
    exec_ok ~config ~allow_mutations:false query |> member "data" |> member "harnessCorrections"
  in
  let recent snapshot = snapshot |> member "recent" |> to_list in
  let judge task_id notes verdict =
    let req : Review.review_request =
      { task_title = "same title"; task_description = "review"; task_id;
        completion_notes = notes; agent_name = "producer"; evidence_refs = []; evidence_images = [] }
    in
    let result : Review.review_result =
      { verdict = Some verdict; evaluator_runtime = "judge"; generator_runtime = None;
        evaluator_execution = None; gate = Review.Structured_tool; fallback_reason = None;
        retryable_runtimes = []; model_absent_runtimes = [] }
    in
    Cal.record_verdict ~base_path ~task_id ~req ~result ()
  in
  let notes_hash = Cal.notes_hash ~task_title:"same title" ~notes:"first submission" in
  let label human_verdict =
    Cal.record_human_label ~shared_note:None ~base_path ~notes_hash ~human_verdict
      ~labeler:"operator" ~reason:"reviewed privately"
  in
  Alcotest.(check int) "empty correction list" 0 (List.length (recent (read ())));
  judge "first" "first submission" (Review.Approve "old");
  label Cal.Reject_label;
  judge "other" "different submission" (Review.Approve "independent");
  judge "second" "first submission" (Review.Reject { reason = "missing file"; flaws = None });
  let rows = recent (read ()) in
  let find id rows =
    match List.find_opt (fun item -> item |> member "verdict" |> member "taskId" |> to_string = id) rows with
    | Some item -> item
    | None -> Alcotest.failf "missing correction for %s" id
  in
  Alcotest.(check int) "two submissions, three reviews" 2 (List.length rows);
  Alcotest.(check bool) "different notes have no label" true
    (member "latestReadableLabel" (find "other" rows) = `Null);
  let latest = find "second" rows in
  Alcotest.(check string) "last machine reason" "missing file"
    (latest |> member "verdict" |> member "reason" |> to_string);
  Alcotest.(check string) "same target" (notes_hash :> string)
    (latest |> member "verdict" |> member "notesHash" |> to_string);
  let human row = row |> member "latestReadableLabel" |> member "decision" |> to_string in
  Alcotest.(check string) "latest human judgment" "REJECT" (human latest);
  Alcotest.(check bool) "a judgment alone does not share the note" false
    (latest |> member "latestReadableLabel" |> member "sharesSubmittedNote" |> to_bool);
  label Cal.Approve_label;
  let reread = find "second" (recent (read ())) in
  Alcotest.(check string) "reread after a correction" "APPROVE" (human reread);
  Alcotest.(check bool) "recording time" true
    (reread |> member "latestReadableLabel" |> member "timestamp" |> to_float > 0.);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let refused = exec_ok ~config ~caller:worker ~allow_mutations:false query in
  Alcotest.(check bool) "a member cannot reuse the administrator response" true
    (member "data" refused = `Null && to_list (member "errors" refused) <> []);
  let store = Cal.store ~base_path in
  let written =
    match Dated_jsonl.read_recent store 2 with
    | [ `Assoc machine; _ ] -> machine
    | _ -> Alcotest.fail "expected the last machine and human rows"
  in
  Dated_jsonl.append store (`Assoc (("notes_hash", `String "abc") :: List.remove_assoc "notes_hash" written));
  let partial = read () in
  Alcotest.(check int) "unreadable record in the evaluator window" 1
    (partial |> member "unreadableRecordCount" |> to_int);
  Alcotest.(check int) "readable judgments remain" 2 (List.length (recent partial));
  let directory = Dated_jsonl.base_dir store in
  let original = directory ^ "-held" in
  Sys.rename directory original;
  write_raw directory "not a directory";
  let blocked = exec_ok ~config ~allow_mutations:false query in
  Alcotest.(check bool) "a failed read is neither cached history nor an empty list"
    true (member "data" blocked = `Null && to_list (member "errors" blocked) <> []);
  Alcotest.(check bool) "the response omits the workspace path"
    false (String_util.contains_substring (Yojson.Safe.to_string blocked) base_path);
  Sys.rename directory (directory ^ "-obstruction");
  Sys.rename original directory;
  Alcotest.(check int) "the same query sees the restored directory" 2
    (List.length (recent (read ())))

let test_harness_submission_preview () =
  with_workspace @@ fun ~base_path ~config ->
  let module Review = Masc.Task.Anti_rationalization in
  let module Original = Masc.Verifier_review_original in
  let module Owner = Masc.Verifier_review_owner in
  let module Cal = Masc.Eval_calibration in
  let store = Masc.Lane_addon_store.of_config config in
  let judge ~retain verification_id evidence_refs =
    let req : Review.review_request =
      { task_title = "Review the date DB_PASSWORD=titlefixture"; task_description = "private description"
      ; task_id = "task-preview"; agent_name = "writer"
      ; completion_notes = "private envelope " ^ verification_id
      ; evidence_refs; evidence_images = [] }
    in
    let question : Review.verdict_question =
      { completion_contract = None; required_evidence = []; evidence_posture = Review.Note_only
      ; few_shot_block = ""; confirmation = None }
    in
    let lookup : Original.lookup =
      { granted_root = Review.Producer_tree [ "docs" ]; granted_tools = [ "lookup_read" ]
      ; question_digest = String.make 64 'a'; authority_digest = String.make 64 'b' }
    in
    let attempt = 2 in
    let original =
      match Original.prepare ~generator_runtime:None ~verification_id ~attempt ~question ~lookup req with
      | Ok original -> original
      | Error detail -> Alcotest.fail detail
    in
    if retain then (
      match Owner.retain ~store ~verification_id ~attempt ~installation_id:"masc.verifier"
              ~package_id:"masc.verifier.review" original with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "could not retain the submitted evidence");
    let result : Review.review_result =
      { verdict = Some (Review.Approve "Dates agree\nDB_PASSWORD=reasonfixture")
      ; evaluator_runtime = "judge"; generator_runtime = None; evaluator_execution = None
      ; gate = Review.Structured_tool; fallback_reason = None
      ; retryable_runtimes = []; model_absent_runtimes = [] }
    in
    Cal.record_review_verdict ~base_path ~original ~result;
    Cal.notes_hash ~task_title:req.task_title ~notes:req.completion_notes
  in
  let open Yojson.Safe.Util in
  let preview ?caller (key : Cal.notes_hash) =
    exec_ok ~config ?caller ~allow_mutations:false
      ~variables_json:(`Assoc [ "key", `String (key :> string) ])
      {|query Preview($key: String!) {
        harnessCorrections { submittedNote(notesHash: $key) }
      }|}
  in
  let read key =
    let response = preview key in
    Alcotest.(check bool) "successful preview" true (member "errors" response = `Null);
    response |> member "data" |> member "harnessCorrections" |> member "submittedNote"
  in
  let original =
    judge ~retain:true "vrf-public"
      [ "artifact:private/file"; "note:첫째 줄"; "task:other"; "check:other"
      ; "note:둘째 줄"; "unresolved text" ]
  in
  let only_file = judge ~retain:true "vrf-file" [ "artifact:private/other" ] in
  let missing = judge ~retain:false "vrf-gone" [ "note:unavailable" ] in
  Alcotest.(check string) "only the selected submitted notes survive"
    "첫째 줄\n둘째 줄" (read original |> to_string);
  Alcotest.(check bool) "no note for a file" true (read only_file = `Null);
  let refused label response =
    Alcotest.(check bool) label true (response |> member "errors" |> to_list <> []);
    let body = Yojson.Safe.to_string response in
    List.iter (fun text ->
        Alcotest.(check bool) "no leaked contents or path" false
          (String_util.contains_substring body text))
      [ base_path; "첫째 줄"; "private envelope"; "private/file"; "private description" ]
  in
  refused "no cached note for a member"
    (preview ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ()) original);
  refused "a missing original is different from no note" (preview missing);
  let masked = judge ~retain:true "vrf-mask" [ "note:Cookie: example=private_fixture" ] in
  let shown = read masked |> to_string in
  Alcotest.(check bool) "masked before preview" false
    (String_util.contains_substring shown "private_fixture");
  let named = judge ~retain:true "vrf-named"
      [ {|note:{"service":{"dbPassword":"exampleonly","input_tokens":17},"result":"ready"}|} ] in
  let details = read named |> to_string |> Yojson.Safe.from_string in
  let service = member "service" details in
  Alcotest.(check int) "a token count is still a number" 17 (member "input_tokens" service |> to_int);
  Alcotest.(check string) "ordinary result survives masking" "ready" (member "result" details |> to_string);
  Alcotest.(check string) "a nested credential is masked in the preview"
    "[REDACTED]" (member "dbPassword" service |> to_string);
  let long = String.concat "" (List.init 200 (fun _ -> "날")) in
  let clipped = judge ~retain:true "vrf-long" [ "note:" ^ long ^ "짜" ] in
  Alcotest.(check string) "the cut is in characters" long (read clipped |> to_string);
  let shared_note = match Masc.Harness_note.of_string (read original |> to_string) with
    | Ok note -> Some note
    | Error detail -> Alcotest.fail detail
  in
  let read_sharing expected =
    let snapshot = exec_ok ~config ~allow_mutations:false
      {|{ harnessCorrections { recent {
        verdict { taskTitle reason }
        latestReadableLabel { sharesSubmittedNote }
      } } }|} in
    let rows = snapshot |> member "data" |> member "harnessCorrections" |> member "recent" |> to_list in
    let visible = Yojson.Safe.to_string snapshot in
    List.iter (fun text ->
      Alcotest.(check bool) "ordinary verdict text remains readable" true
        (String_util.contains_substring visible text)) [ "Review the date"; "Dates agree" ];
    List.iter (fun text ->
      Alcotest.(check bool) "the list omits named values" false
        (String_util.contains_substring visible text)) [ "titlefixture"; "reasonfixture" ];
    let sharing = List.filter_map (fun row ->
      match member "latestReadableLabel" row with
      | `Null -> None
      | label -> Some (label |> member "sharesSubmittedNote" |> to_bool)) rows
    in
    Alcotest.(check (list bool)) "latest sharing choice" [ expected ] sharing;
    Alcotest.(check bool) "the list alone contains no note" false
      (String_util.contains_substring visible "첫째 줄")
  in
  let correct shared_note =
    Cal.record_human_label ~base_path ~shared_note ~notes_hash:original
      ~human_verdict:Cal.Reject_label ~labeler:"operator" ~reason:"private"
  in
  correct shared_note;
  read_sharing true;
  correct None;
  read_sharing false

let test_harness_health_validation_and_cache () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|query HarnessHealthWindow($since: String, $until: String) {
        harnessHealth(since: $since, until: $until) {
          calibration {
            totalVerdicts
            labeledCount
          }
        }
      }|}
  in
  let assert_graphql_error label variables_json =
    let resp = exec_ok ~config ~allow_mutations:false ~variables_json query in
    Alcotest.(check bool) (label ^ " returns errors") true
      (List.length (resp |> member "errors" |> to_list) >= 1);
    Alcotest.(check bool) (label ^ " sets data to null") true
      (resp |> member "data" = `Null)
  in
  List.iter
    (fun (label, bad_since) ->
      assert_graphql_error label (`Assoc [ ("since", `String bad_since) ]))
    [ ("non-date since", "not-a-date")
    ; ("invalid Feb 30 since", "2026-02-30")
    ; ("non-leap Feb 29 since", "2026-02-29")
    ; ("slash-separated since", "2026/01/01")
    ];
  assert_graphql_error "month 13 until"
    (`Assoc [ ("until", `String "2026-13-01") ]);
  assert_graphql_error "reversed range"
    (`Assoc
       [ ("since", `String "2026-05-10")
       ; ("until", `String "2026-05-01")
       ]);
  let leap_resp =
    exec_ok ~config ~allow_mutations:false
      ~variables_json:
        (`Assoc
           [ ("since", `String "2024-02-29")
           ; ("until", `String "2024-02-29")
           ])
      query
  in
  Alcotest.(check bool) "leap day accepted without errors" true
    (member "errors" leap_resp = `Null);
  List.iter
    (fun (label, vars) ->
      let resp =
        exec_ok ~config ~allow_mutations:false ~variables_json:vars query
      in
      Alcotest.(check bool) (label ^ " accepted without errors") true
        (member "errors" resp = `Null);
      Alcotest.(check int) (label ^ " returns 0 verdicts") 0
        (resp |> member "data" |> member "harnessHealth" |> member "calibration"
       |> member "totalVerdicts" |> to_int))
    [ ("one-sided until before 2020-01-01", `Assoc [ ("until", `String "2019-12-31") ])
    ; ("one-sided since after 2099-12-31", `Assoc [ ("since", `String "2100-01-01") ])
    ];
  let module Review = Masc.Task.Anti_rationalization in
  let record_sample task_id notes =
    let req : Review.review_request =
      {
        task_title = "title-" ^ task_id;
        task_description = "desc";
        task_id;
        completion_notes = notes;
        agent_name = "producer-a";
        evidence_refs = [];
        evidence_images = [];
      }
    in
    let result : Review.review_result =
      {
        verdict = Some (Review.Approve "ok");
        evaluator_runtime = "judge-rt";
        generator_runtime = Some "prod-rt";
        evaluator_execution = None;
        gate = Review.Structured_tool;
        fallback_reason = None;
        retryable_runtimes = [];
        model_absent_runtimes = [];
      }
    in
    Masc.Eval_calibration.record_verdict ~base_path ~task_id ~req ~result ();
    req
  in
  let req1 = record_sample "task-hh-c1" "notes-c1" in
  ignore (record_sample "task-hh-c2" "notes-c2");
  let read_counts ?variables_json () =
    let resp =
      exec_ok ~config ~allow_mutations:false ?variables_json query
    in
    Alcotest.(check bool) "no errors" true (member "errors" resp = `Null);
    let cal =
      resp |> member "data" |> member "harnessHealth" |> member "calibration"
    in
    (cal |> member "totalVerdicts" |> to_int, cal |> member "labeledCount" |> to_int)
  in
  Alcotest.(check (pair int int)) "initial unbounded read populates cache" (2, 0)
    (read_counts ());
  ignore (record_sample "task-hh-c3" "notes-c3");
  Alcotest.(check (pair int int)) "cache hit serves previous count without invalidation"
    (2, 0)
    (read_counts ());
  Alcotest.(check (pair int int)) "empty string bounds share unbounded cache key"
    (2, 0)
    (read_counts
       ~variables_json:
         (`Assoc [ ("since", `String ""); ("until", `String "") ])
       ());
  Alcotest.(check (pair int int)) "distinct window does not collide with unbounded key"
    (0, 0)
    (read_counts
       ~variables_json:
         (`Assoc
            [ ("since", `String "2020-01-01")
            ; ("until", `String "2020-01-02")
            ])
       ());
  Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
  Alcotest.(check (pair int int)) "explicit invalidation refreshes count" (3, 0)
    (read_counts ());
  Fun.protect
    ~finally:(fun () ->
      Masc.Eval_calibration.install_written_observer (fun ~base_path:_ -> ()))
    (fun () ->
      Masc.Eval_calibration.install_written_observer (fun ~base_path:seen ->
        Graphql_harness_health.invalidate_harness_health_cache ~base_path:seen ());
      ignore (record_sample "task-hh-c4" "notes-c4");
      Alcotest.(check (pair int int)) "written observer invalidates on record_verdict"
        (4, 0)
        (read_counts ());
      let hash1 =
        Masc.Eval_calibration.notes_hash ~task_title:req1.task_title
          ~notes:req1.completion_notes
      in
      Masc.Eval_calibration.record_human_label ~shared_note:None ~base_path ~notes_hash:hash1
        ~human_verdict:Masc.Eval_calibration.Approve_label ~labeler:"op-1"
        ~reason:"confirmed";
      Alcotest.(check (pair int int)) "written observer invalidates on record_human_label"
        (4, 1)
        (read_counts ()))

let test_harness_health_cache_bounded_eviction () =
  with_workspace @@ fun ~base_path ~config ->
  Graphql_harness_health.invalidate_harness_health_cache ();
  let open Yojson.Safe.Util in
  let query =
    {|query HarnessHealthCacheBound($since: String, $until: String) {
        harnessHealth(since: $since, until: $until) {
          generatedAt
          calibration {
            totalVerdicts
          }
        }
      }|}
  in
  let module Review = Masc.Task.Anti_rationalization in
  let record_sample task_id notes =
    let req : Review.review_request =
      {
        task_title = "title-" ^ task_id;
        task_description = "desc";
        task_id;
        completion_notes = notes;
        agent_name = "producer-a";
        evidence_refs = [];
        evidence_images = [];
      }
    in
    let result : Review.review_result =
      {
        verdict = Some (Review.Approve "ok");
        evaluator_runtime = "judge-rt";
        generator_runtime = Some "prod-rt";
        evaluator_execution = None;
        gate = Review.Structured_tool;
        fallback_reason = None;
        retryable_runtimes = [];
        model_absent_runtimes = [];
      }
    in
    Masc.Eval_calibration.record_verdict ~base_path ~task_id ~req ~result ()
  in
  record_sample "task-hh-b1" "notes-b1";
  record_sample "task-hh-b2" "notes-b2";
  let read_window ?variables_json () =
    let resp =
      exec_ok ~config ~allow_mutations:false ?variables_json query
    in
    Alcotest.(check bool) "no errors" true (member "errors" resp = `Null);
    let hh = resp |> member "data" |> member "harnessHealth" in
    ( hh |> member "generatedAt" |> to_float
    , hh |> member "calibration" |> member "totalVerdicts" |> to_int )
  in
  let wide_vars =
    `Assoc
      [ ("since", `String "2020-01-01")
      ; ("until", `String "2099-12-31")
      ]
  in
  (* Query unbounded (None, None) first: earliest timestamp and smallest key
     under Option.compare (None < Some _), so eviction is deterministic even
     when hh_cached_at floats tie inside a tight loop. *)
  let _, initial_unbounded = read_window () in
  Alcotest.(check int) "initial unbounded count" 2 initial_unbounded;
  (* 63 distinct valid single-day windows in non-leap year 2025:
     Jan (31) + Feb (28) + Mar 1..4 (4) = 63. *)
  let past_dates =
    List.concat
      [ List.init 31 (fun i -> Printf.sprintf "2025-01-%02d" (i + 1))
      ; List.init 28 (fun i -> Printf.sprintf "2025-02-%02d" (i + 1))
      ; List.init 4 (fun i -> Printf.sprintf "2025-03-%02d" (i + 1))
      ]
  in
  Alcotest.(check int) "63 distinct past dates" 63 (List.length past_dates);
  List.iter
    (fun day ->
      let vars = `Assoc [ ("since", `String day); ("until", `String day) ] in
      let _, count = read_window ~variables_json:vars () in
      Alcotest.(check int) ("past day " ^ day ^ " count") 0 count)
    past_dates;
  (* 64th distinct bounded window (65th total insert) evicts (None, None)
     while retaining the newly inserted wide window at totalVerdicts = 2. *)
  let wide_gen_at, initial_wide = read_window ~variables_json:wide_vars () in
  Alcotest.(check int) "initial wide window count" 2 initial_wide;
  record_sample "task-hh-b3" "notes-b3";
  let cached_wide_gen_at, cached_wide =
    read_window ~variables_json:wide_vars ()
  in
  Alcotest.(check int) "wide window remains cached after eviction" 2 cached_wide;
  Alcotest.(check (float 0.0)) "wide window preserves generatedAt"
    wide_gen_at cached_wide_gen_at;
  let _, refreshed_unbounded = read_window () in
  Alcotest.(check int) "evicted unbounded key recomputes with new verdict" 3
    refreshed_unbounded

let test_tasks_query_all_lifecycles_and_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Tasks pass"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"goal-tasks-1" ~title:"Tasks Goal" ~measure
         ~procedure:"Verify tasks" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let decoded_handoff : Masc_domain.task_handoff_context =
    {
      summary = "handed off to verifier";
      reason = Some "blocked on review";
      next_step = Some "run checks";
      failure_mode = Some "ci_timeout";
      evidence_refs = [ "note:pr-1"; "artifact:build.log" ];
      updated_at = Some "2026-01-01T00:01:15Z";
      updated_by = Some "keeper-a";
    }
  in
  let corrupt_handoff_json = `String "corrupt-handoff" in
  let expected_unreadable_reason =
    match Masc_domain.stored_handoff_context_of_yojson corrupt_handoff_json with
    | Masc_domain.Handoff_unreadable { reason; _ } -> reason
    | Masc_domain.Handoff_decoded _ ->
        Alcotest.fail "expected corrupt string handoff to decode as unreadable"
  in
  let tasks =
    [ make_test_task ~id:"t-todo" ~title:"Todo task" ~description:"d0"
        ~priority:1 ~created_at:"2026-01-01T00:00:01Z" Masc_domain.Todo
    ; make_test_task ~id:"t-claimed" ~title:"Claimed task"
        ~created_at:"2026-01-01T00:00:02Z"
        ~handoff_context:(Masc_domain.Handoff_decoded decoded_handoff)
        (Masc_domain.Claimed
           { assignee = "keeper-a"; claimed_at = "2026-01-01T00:01:00Z" })
    ; make_test_task ~id:"t-inprog" ~title:"InProgress task"
        ~created_at:"2026-01-01T00:00:03Z"
        ~handoff_context:
          (Masc_domain.Handoff_unreadable
             { raw = corrupt_handoff_json; reason = expected_unreadable_reason })
        (Masc_domain.InProgress
           { assignee = "keeper-b"; started_at = "2026-01-01T00:02:00Z" })
    ; make_test_task ~id:"t-await" ~title:"Awaiting task"
        ~created_at:"2026-01-01T00:00:04Z"
        (Masc_domain.AwaitingVerification
           {
             assignee = "keeper-c";
             started_at = "2026-01-01T00:03:00Z";
             submitted_at = "2026-01-01T00:04:00Z";
             verification_id = "vr-task-await";
           })
    ; make_test_task ~id:"t-done" ~title:"Done task"
        ~created_at:"2026-01-01T00:00:05Z"
        (Masc_domain.Done
           {
             assignee = "keeper-d";
             completed_at = "2026-01-01T00:05:00Z";
             notes = Some "shipped";
           })
    ; make_test_task ~id:"t-cancel" ~title:"Cancelled task"
        ~created_at:"2026-01-01T00:00:06Z"
        (Masc_domain.Cancelled
           {
             cancelled_by = "operator";
             cancelled_at = "2026-01-01T00:06:00Z";
             reason = Some "superseded";
           })
    ]
  in
  let mk_rejection ~task_id ~verification_id ~committed_at :
      Masc_domain.pending_completion_rejection =
    {
      task_id;
      verification_id;
      producer = "keeper-p";
      reason = "needs evidence";
      authority = Masc_domain.Human_operator { operator_id = "op-test" };
      committed_at;
    }
  in
  let current_backlog = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config
    {
      current_backlog with
      tasks;
      pending_completion_rejections =
        [ mk_rejection ~task_id:"t-claimed" ~verification_id:"vrf-first"
            ~committed_at:"2026-01-01T00:01:30Z" ];
      delivered_completion_rejections =
        [ mk_rejection ~task_id:"t-inprog" ~verification_id:"vrf-second"
            ~committed_at:"2026-01-01T00:02:45Z" ];
    };
  Masc_test_deps.write_goal_links config [ "goal-tasks-1", [ "t-todo" ] ];
  let query =
    Printf.sprintf
      {|{
          tasks {
            __typename
            ... on TasksSnapshot {
              backlog { todo claimed inProgress awaitingVerification done cancelled }
              currentTasks { ...TaskRow }
            }
          }
          doneTask: node(id: %S) { ...TaskRow }
          cancelledTask: node(id: %S) { ...TaskRow }
        }
        fragment TaskRow on Task {
          id
          taskId
          title
          description
          priority
          createdAt
          lastTransitionAt
          goalId
          lifecycle {
            __typename
            ... on TaskTodo { todo }
            ... on TaskClaimed { assignee { name } assigneeName claimedAt }
            ... on TaskInProgress { assignee { name } assigneeName startedAt }
            ... on TaskAwaitingVerification {
              assignee { name } assigneeName startedAt submittedAt verificationId
            }
            ... on TaskDone { assignee { name } assigneeName completedAt notes }
            ... on TaskCancelled { cancelledBy cancelledAt reason }
          }
          unansweredRejection {
            committedAt
            delivery
            verificationId
          }
          handoff {
            __typename
            ... on TaskHandoffDecoded {
              summary
              reason
              nextStep
              failureMode
              evidenceRefs
              updatedAt
              updatedBy
            }
            ... on TaskHandoffUnreadable {
              detail
            }
          }
        }|}
      Graphql_node_ref.(encode (Task "t-done"))
      Graphql_node_ref.(encode (Task "t-cancel"))
  in
  let open Yojson.Safe.Util in
  let data = exec_ok ~config query |> member "data" in
  let snap = data |> member "tasks" in
  Alcotest.(check string) "typename" "TasksSnapshot"
    (snap |> member "__typename" |> to_string);
  let backlog = snap |> member "backlog" in
  Alcotest.(check int) "todo count" 1 (backlog |> member "todo" |> to_int);
  Alcotest.(check int) "claimed count" 1 (backlog |> member "claimed" |> to_int);
  Alcotest.(check int) "inProgress count" 1
    (backlog |> member "inProgress" |> to_int);
  Alcotest.(check int) "awaitingVerification count" 1
    (backlog |> member "awaitingVerification" |> to_int);
  Alcotest.(check int) "done count" 1 (backlog |> member "done" |> to_int);
  Alcotest.(check int) "cancelled count" 1
    (backlog |> member "cancelled" |> to_int);
  let current = snap |> member "currentTasks" |> to_list in
  Alcotest.(check (list string))
    "currentTasks leaves out the two that ended long ago"
    [ "t-todo"; "t-claimed"; "t-inprog"; "t-await" ]
    (List.map (fun r -> r |> member "taskId" |> to_string) current);
  let rows =
    current @ [ data |> member "doneTask"; data |> member "cancelledTask" ]
  in
  let find_row tid =
    List.find (fun r -> r |> member "taskId" |> to_string = tid) rows
  in
  let r_todo = find_row "t-todo" in
  Alcotest.(check string) "t-todo global id"
    Graphql_node_ref.(encode (Task "t-todo"))
    (r_todo |> member "id" |> to_string);
  Alcotest.(check (option string)) "t-todo goalId" (Some "goal-tasks-1")
    (r_todo |> member "goalId" |> to_string_option);
  Alcotest.(check string) "t-todo lifecycle" "TaskTodo"
    (r_todo |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check bool) "t-todo flag" true
    (r_todo |> member "lifecycle" |> member "todo" |> to_bool);
  let r_claimed = find_row "t-claimed" in
  Alcotest.(check (option string)) "t-claimed goalId" None
    (r_claimed |> member "goalId" |> to_string_option);
  Alcotest.(check string) "t-claimed lifecycle" "TaskClaimed"
    (r_claimed |> member "lifecycle" |> member "__typename" |> to_string);
  (* This workspace has no Keeper, so the names stay and the edges are null.
     test_graphql_keepers reads the edges to real Keepers. *)
  List.iter
    (fun (tid, holder) ->
      let lifecycle = find_row tid |> member "lifecycle" in
      Alcotest.(check string) (tid ^ " assigneeName") holder
        (lifecycle |> member "assigneeName" |> to_string);
      Alcotest.(check bool) (tid ^ " assignee is no Keeper") true
        (lifecycle |> member "assignee" = `Null))
    [ ("t-claimed", "keeper-a"); ("t-inprog", "keeper-b"); ("t-await", "keeper-c")
    ; ("t-done", "keeper-d") ];
  let r_inprog = find_row "t-inprog" in
  Alcotest.(check string) "t-inprog lifecycle" "TaskInProgress"
    (r_inprog |> member "lifecycle" |> member "__typename" |> to_string);
  let r_await = find_row "t-await" in
  Alcotest.(check string) "t-await lifecycle" "TaskAwaitingVerification"
    (r_await |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check string) "t-await verificationId" "vr-task-await"
    (r_await |> member "lifecycle" |> member "verificationId" |> to_string);
  let r_done = find_row "t-done" in
  Alcotest.(check string) "t-done lifecycle" "TaskDone"
    (r_done |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "t-done notes" (Some "shipped")
    (r_done |> member "lifecycle" |> member "notes" |> to_string_option);
  let r_cancel = find_row "t-cancel" in
  Alcotest.(check string) "t-cancel lifecycle" "TaskCancelled"
    (r_cancel |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "t-cancel reason" (Some "superseded")
    (r_cancel |> member "lifecycle" |> member "reason" |> to_string_option);
  Alcotest.(check bool) "t-todo unansweredRejection is null" true
    (r_todo |> member "unansweredRejection" = `Null);
  let r_claim_rej = find_row "t-claimed" |> member "unansweredRejection" in
  Alcotest.(check string) "pending rejection identifies the submitted work"
    "vrf-first" (r_claim_rej |> member "verificationId" |> to_string);
  Alcotest.(check string) "t-claimed rejection committedAt"
    "2026-01-01T00:01:30Z" (r_claim_rej |> member "committedAt" |> to_string);
  Alcotest.(check string) "t-claimed rejection delivery"
    "AWAITING_DELIVERY" (r_claim_rej |> member "delivery" |> to_string);
  let r_prog_rej = find_row "t-inprog" |> member "unansweredRejection" in
  Alcotest.(check string) "delivered rejection identifies the submitted work"
    "vrf-second" (r_prog_rej |> member "verificationId" |> to_string);
  Alcotest.(check string) "t-inprog rejection committedAt"
    "2026-01-01T00:02:45Z" (r_prog_rej |> member "committedAt" |> to_string);
  Alcotest.(check string) "t-inprog rejection delivery"
    "DELIVERED" (r_prog_rej |> member "delivery" |> to_string);
  Alcotest.(check bool) "t-todo handoff is null" true
    (r_todo |> member "handoff" = `Null);
  let r_claim_handoff = r_claimed |> member "handoff" in
  Alcotest.(check string) "t-claimed handoff typename" "TaskHandoffDecoded"
    (r_claim_handoff |> member "__typename" |> to_string);
  Alcotest.(check string) "t-claimed handoff summary" "handed off to verifier"
    (r_claim_handoff |> member "summary" |> to_string);
  Alcotest.(check (option string)) "t-claimed handoff reason"
    (Some "blocked on review")
    (r_claim_handoff |> member "reason" |> to_string_option);
  Alcotest.(check (option string)) "t-claimed handoff nextStep"
    (Some "run checks")
    (r_claim_handoff |> member "nextStep" |> to_string_option);
  Alcotest.(check (option string)) "t-claimed handoff failureMode"
    (Some "ci_timeout")
    (r_claim_handoff |> member "failureMode" |> to_string_option);
  Alcotest.(check (list string)) "t-claimed handoff evidenceRefs"
    [ "note:pr-1"; "artifact:build.log" ]
    (r_claim_handoff |> member "evidenceRefs" |> to_list |> List.map to_string);
  Alcotest.(check (option string)) "t-claimed handoff updatedAt"
    (Some "2026-01-01T00:01:15Z")
    (r_claim_handoff |> member "updatedAt" |> to_string_option);
  Alcotest.(check (option string)) "t-claimed handoff updatedBy"
    (Some "keeper-a")
    (r_claim_handoff |> member "updatedBy" |> to_string_option);
  let r_prog_handoff = r_inprog |> member "handoff" in
  Alcotest.(check string) "t-inprog handoff typename" "TaskHandoffUnreadable"
    (r_prog_handoff |> member "__typename" |> to_string);
  Alcotest.(check string) "t-inprog handoff detail" expected_unreadable_reason
    (r_prog_handoff |> member "detail" |> to_string);
  (* Delivery changes the queue. Another submission changes the verification
     even if both verdicts have the same Task, time and producer. *)
  let read_delivered verification_id =
    let state = Workspace_backlog.read_backlog config in
    let rejection =
      mk_rejection ~task_id:"t-claimed" ~verification_id
        ~committed_at:"2026-01-01T00:01:30Z"
    in
    Workspace_backlog.write_backlog config
      { state with
        pending_completion_rejections = [];
        delivered_completion_rejections = [ rejection ] };
    let items =
      exec_ok ~config query |> member "data" |> member "tasks"
      |> member "currentTasks" |> to_list
    in
    match List.find_opt (fun r -> r |> member "taskId" = `String "t-claimed") items with
    | None -> Alcotest.fail "the task disappeared after delivery"
    | Some item ->
      let rejected = item |> member "unansweredRejection" in
      rejected |> member "delivery" |> to_string,
      rejected |> member "verificationId" |> to_string
  in
  Alcotest.(check (pair string string)) "delivery keeps the submission"
    ("DELIVERED", "vrf-first") (read_delivered "vrf-first");
  Alcotest.(check (pair string string)) "another rejection of the same Task"
    ("DELIVERED", "vrf-revision") (read_delivered "vrf-revision");
  (* Corrupt primary & recovery backlog -> TasksBacklogUnavailable *)
  let recovery_path = Workspace_backlog.backlog_recovery_path config in
  if Sys.file_exists recovery_path then Unix.unlink recovery_path;
  write_raw (Workspace_backlog.backlog_path config) "{corrupt-backlog";
  Workspace_backlog.invalidate_backlog_cache config;
  let unavailable =
    exec_ok ~config
      "{ tasks { __typename ... on TasksBacklogUnavailable { detail } } }"
    |> member "data" |> member "tasks"
  in
  Alcotest.(check string) "unavailable typename" "TasksBacklogUnavailable"
    (unavailable |> member "__typename" |> to_string);
  Alcotest.(check bool) "unavailable detail non-empty" true
    (String.length (unavailable |> member "detail" |> to_string) > 0)

(* A Task's flaw rejections read as the chain stored them: oldest first, each
   with its authority, its flaws in the order named, and its progress. A
   rejection that did not shrink names the baseline's flaws. A Task with no
   such rejection has an empty list. *)
let test_task_flaw_rejections_read_as_stored () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let authority = Masc_domain.System_llm_agent { agent_run_id = "judge-1" } in
  let flaws ids =
    ok_or_fail "flaws"
      (Rejection_flaws.of_list
         (List.map
            (fun id -> { Rejection_flaws.id; description = "fix " ^ id })
            ids)
      |> Result.map_error Rejection_flaws.refusal_to_string)
  in
  let row verification_id ids progress rejected_at : Masc_domain.Flaw_rejection.t =
    { verification_id; authority; flaws = flaws ids; progress; rejected_at }
  in
  let rows =
    [ row "vrf-1" [ "alt-text"; "contrast" ] Masc_domain.Flaw_rejection.First
        "2026-12-17T01:00:00Z";
      row "vrf-2" [ "alt-text" ] Masc_domain.Flaw_rejection.Shrunk
        "2026-12-17T02:00:00Z";
      row "vrf-3" [ "alt-text"; "focus-order" ]
        (Masc_domain.Flaw_rejection.Not_shrinking { previous = flaws [ "alt-text" ] })
        "2026-12-17T03:00:00Z" ]
  in
  let in_progress =
    Masc_domain.InProgress
      { assignee = "keeper-p"; started_at = "2026-12-17T00:00:00Z" }
  in
  write_test_tasks config
    [ { (make_test_task ~id:"t-flaws" ~title:"Rejected thrice"
           ~created_at:"2026-12-17T00:00:00Z" in_progress)
        with flaw_rejections = rows };
      make_test_task ~id:"t-clean" ~title:"Never rejected"
        ~created_at:"2026-12-17T00:00:01Z" in_progress ];
  let query =
    {|{
        tasks {
          ... on TasksSnapshot {
            currentTasks {
              taskId
              flawRejections {
                verificationId
                authorityKind
                authorityActor
                flaws { flawId description }
                progress {
                  __typename
                  ... on TaskFlawProgressFirst { first }
                  ... on TaskFlawProgressShrunk { shrunk }
                  ... on TaskFlawProgressNotShrinking { previous { flawId } }
                }
                rejectedAt
              }
            }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let tasks =
    exec_ok ~config query |> member "data" |> member "tasks"
    |> member "currentTasks" |> to_list
  in
  let rejections task_id =
    match
      List.find_opt
        (fun row -> String.equal (row |> member "taskId" |> to_string) task_id)
        tasks
    with
    | Some row -> row |> member "flawRejections" |> to_list
    | None -> Alcotest.failf "no row for %s" task_id
  in
  let ids json = json |> to_list |> List.map (fun f -> f |> member "flawId" |> to_string) in
  let rows = rejections "t-flaws" in
  Alcotest.(check (list string)) "oldest first"
    [ "vrf-1"; "vrf-2"; "vrf-3" ]
    (List.map (fun row -> row |> member "verificationId" |> to_string) rows);
  Alcotest.(check (list string)) "the progress of each"
    [ "TaskFlawProgressFirst"; "TaskFlawProgressShrunk";
      "TaskFlawProgressNotShrinking" ]
    (List.map
       (fun row -> row |> member "progress" |> member "__typename" |> to_string)
       rows);
  (match rows with
   | [ first; _; stopped ] ->
       Alcotest.(check (list string)) "the flaws in the order named"
         [ "alt-text"; "contrast" ] (first |> member "flaws" |> ids);
       Alcotest.(check string) "a flaw's description" "fix contrast"
         (first |> member "flaws" |> to_list |> List.rev |> List.hd
          |> member "description" |> to_string);
       Alcotest.(check string) "the authority's kind" "SYSTEM_LLM_AGENT"
         (first |> member "authorityKind" |> to_string);
       Alcotest.(check string) "the authority's actor" "judge-1"
         (first |> member "authorityActor" |> to_string);
       Alcotest.(check string) "the time it was committed"
         "2026-12-17T01:00:00Z" (first |> member "rejectedAt" |> to_string);
       Alcotest.(check (list string)) "the baseline it did not shrink from"
         [ "alt-text" ] (stopped |> member "progress" |> member "previous" |> ids)
   | _ -> Alcotest.fail "three rejections");
  Alcotest.(check int) "a Task never rejected with flaws has none" 0
    (List.length (rejections "t-clean"))

let test_node_resolves_task_verification_run_keeper_group_and_auth () =
  with_workspace @@ fun ~base_path ~config ->
  let t1 =
    make_test_task ~id:"node-task-1" ~title:"Node Task"
      ~created_at:"2026-01-01T00:00:01Z" Masc_domain.Todo
  in
  write_test_tasks config [ t1 ];
  (* A finished Task the archive pass moved out of the backlog. *)
  let archived =
    make_test_task ~id:"node-task-archived" ~title:"Archived Task"
      ~created_at:"2026-01-01T00:00:00Z"
      (Masc_domain.Done
         { assignee = "worker"; completed_at = "2026-01-02T00:00:00Z"; notes = None })
  in
  (* An archive row that still names a backlog Task: the backlog copy answers. *)
  let archived_copy =
    make_test_task ~id:"node-task-1" ~title:"Archived copy"
      ~created_at:"2026-01-01T00:00:01Z"
      (Masc_domain.Done
         { assignee = "worker"; completed_at = "2026-01-02T00:00:00Z"; notes = None })
  in
  ok_or_fail "archive a task"
    (Workspace_task_id.append_archive_tasks config [ archived; archived_copy ]);
  let module Vrr = Masc.Verification_run_registry in
  let reg = Vrr.global () in
  Vrr.register_running reg ~verification_id:"node-vr-1" ~task_id:"node-task-1"
    ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700000100.0;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  write_raw (Filename.concat keepers_dir "k-alpha.toml")
    "[keeper]\nname = \"k-alpha\"\ngroup = \"alpha\"\n";
  write_raw (Filename.concat keepers_dir "k-lit.toml")
    "[keeper]\nname = \"k-lit\"\ngroup = \"ungrouped\"\n";
  write_raw (Filename.concat keepers_dir "k-none.toml")
    "[keeper]\nname = \"k-none\"\n";
  let tid = Graphql_node_ref.(encode (Task "node-task-1")) in
  let archived_tid =
    Graphql_node_ref.(encode (Task "node-task-archived"))
  in
  let vrid =
    Graphql_node_ref.(encode (Verification_run "node-vr-1"))
  in
  let kg_alpha = Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "alpha"))) in
  let kg_lit = Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "ungrouped"))) in
  let kg_none = Graphql_node_ref.(encode (Keeper_group Keeper_group_ref.Ungrouped)) in
  let missing_t =
    Graphql_node_ref.(encode (Task "no-such-task"))
  in
  let missing_vr =
    Graphql_node_ref.(encode (Verification_run "no-such-vr"))
  in
  let missing_kg =
    Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "no-such-group")))
  in
  let query =
    Printf.sprintf
      {|{
          task: node(id: %S) {
            __typename id
            ... on Task { taskId title }
          }
          vr: node(id: %S) {
            __typename id
            ... on VerificationRun { verificationId taskId }
          }
          kgAlpha: node(id: %S) {
            __typename id
            ... on KeeperGroup { name keepers }
          }
          kgLit: node(id: %S) {
            __typename id
            ... on KeeperGroup { name keepers }
          }
          kgNone: node(id: %S) {
            __typename id
            ... on KeeperGroup { name keepers }
          }
          missingTask: node(id: %S) { id }
          missingVr: node(id: %S) { id }
          missingKg: node(id: %S) { id }
          archivedTask: node(id: %S) { id ... on Task { taskId } }
        }|}
      tid vrid kg_alpha kg_lit kg_none missing_t missing_vr missing_kg
      archived_tid
  in
  let open Yojson.Safe.Util in
  let response = exec_ok ~config query in
  Alcotest.(check string) "the nodes answer without errors" "null"
    (Yojson.Safe.to_string (response |> member "errors"));
  let data = response |> member "data" in
  Alcotest.(check string) "task node typename" "Task"
    (data |> member "task" |> member "__typename" |> to_string);
  Alcotest.(check string) "task node taskId" "node-task-1"
    (data |> member "task" |> member "taskId" |> to_string);
  Alcotest.(check string) "the backlog copy answers, not the archived one" "Node Task"
    (data |> member "task" |> member "title" |> to_string);
  Alcotest.(check string) "vr node typename" "VerificationRun"
    (data |> member "vr" |> member "__typename" |> to_string);
  Alcotest.(check string) "vr node verificationId" "node-vr-1"
    (data |> member "vr" |> member "verificationId" |> to_string);
  Alcotest.(check (option string)) "kgAlpha name" (Some "alpha")
    (data |> member "kgAlpha" |> member "name" |> to_string_option);
  Alcotest.(check (list string)) "kgAlpha keepers" [ "k-alpha" ]
    (data |> member "kgAlpha" |> member "keepers" |> to_list
     |> List.map to_string);
  Alcotest.(check (option string)) "kgLit name" (Some "ungrouped")
    (data |> member "kgLit" |> member "name" |> to_string_option);
  Alcotest.(check (list string)) "kgLit keepers" [ "k-lit" ]
    (data |> member "kgLit" |> member "keepers" |> to_list
     |> List.map to_string);
  Alcotest.(check (option string)) "kgNone name" None
    (data |> member "kgNone" |> member "name" |> to_string_option);
  Alcotest.(check (list string)) "kgNone keepers" [ "k-none" ]
    (data |> member "kgNone" |> member "keepers" |> to_list
     |> List.map to_string);
  Alcotest.(check bool) "missingTask is null" true
    (data |> member "missingTask" = `Null);
  Alcotest.(check (option string)) "an archived task answers to its own id"
    (Some archived_tid)
    (data |> member "archivedTask" |> member "id" |> to_string_option);
  Alcotest.(check (option string)) "archived task taskId" (Some "node-task-archived")
    (data |> member "archivedTask" |> member "taskId" |> to_string_option);
  Alcotest.(check bool) "missingVr is null" true
    (data |> member "missingVr" = `Null);
  Alcotest.(check bool) "missingKg is null" true
    (data |> member "missingKg" = `Null);
  (* Narrowed caller without CanReadState is denied Query.tasks and Task node. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-narrow-w11")
  in
  let narrowed_caller =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "narrow-w11";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ];
           })
      ()
  in
  let denied_tasks =
    exec_ok ~config ~caller:narrowed_caller "{ tasks { __typename } }"
  in
  Alcotest.(check bool) "narrowed caller denied Query.tasks" true
    (List.length (denied_tasks |> member "errors" |> to_list) >= 1);
  let denied_task_node =
    exec_ok ~config ~caller:narrowed_caller
      (Printf.sprintf "{ node(id: %S) { id } }" tid)
  in
  Alcotest.(check bool) "narrowed caller denied Task node" true
    (List.length (denied_task_node |> member "errors" |> to_list) >= 1);
  (* An archive that cannot be read: a Task the backlog does not hold is not
     known to be absent, so its node is null with the reason in errors. A
     backlog Task answers without reading the archive. *)
  write_raw (Workspace_utils_paths_backend.archive_path config) "{not json";
  let unreadable =
    exec_ok ~config
      (Printf.sprintf "{ task: node(id: %S) { id } missingTask: node(id: %S) { id } }"
         tid missing_t)
  in
  Alcotest.(check (option string)) "a backlog Task still answers" (Some tid)
    (unreadable |> member "data" |> member "task" |> member "id" |> to_string_option);
  Alcotest.(check bool) "a Task the backlog lacks is null" true
    (unreadable |> member "data" |> member "missingTask" = `Null);
  Alcotest.(check int) "with one error" 1
    (List.length (unreadable |> member "errors" |> to_list))

(* The Board store is one per process. A test that reads it opens it on its
   own base path and drops it afterwards. *)
let with_board ~base_path f =
  let drop () =
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ()
  in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  drop ();
  Fun.protect ~finally:drop @@ fun () ->
  match
    Masc.Board_dispatch.init_jsonl ~base_path
      ~recipient_lookup:Masc.Recipient_lookup.unavailable ()
  with
  | Ok () -> f ()
  | Error
      ( Masc.Board_dispatch.Workspace_mismatch _
      | Masc.Board_dispatch.Workspace_binding_refused _ ) ->
      Alcotest.fail "the Board refused the test's base path"

let errors_of json =
  match gql_member "errors" json with `Null -> [] | errors -> gql_list errors

let error_messages json =
  List.map (fun e -> gql_string (gql_member "message" e)) (errors_of json)

(* [node(id:)] answers a caller the way the root field of the id's type does
   (RFC every-entity-is-a-node §3.1 points 2 and 4). A caller that root lets
   in is let in, and a missing object is null without an error. A caller it
   refuses gets the root's Forbidden message, for an object that exists and
   for one that does not. An id that names no Node object is null for every
   caller. Every request carries a Keeper read judge that reads every Keeper
   and a Board reader that reads every post, so the null of a
   KeeperToolApproval, a KeeperAsk or a Board object comes from its load, not
   from a missing judge or reader. *)
let test_node_answers_like_its_root () =
  with_workspace @@ fun ~base_path ~config ->
  with_board ~base_path @@ fun () ->
  write_test_tasks config
    [ make_test_task ~id:"root-parity-task" ~title:"Root parity"
        ~created_at:"2026-01-01T00:00:00Z" Masc_domain.Todo
    ];
  let root_query = function
    | Graphql_node_ref.Goal_node
    | Graphql_node_ref.Goal_verification_review_run_node ->
        "{ goals { __typename } }"
    | Graphql_node_ref.Mcp_client_node -> "{ mcpClients { __typename } }"
    | Graphql_node_ref.Task_node
    | Graphql_node_ref.Verification_run_node ->
        "{ tasks { __typename } }"
    | Graphql_node_ref.Keeper_group_node -> "{ keeperGroups { __typename } }"
    | Graphql_node_ref.Keeper_tool_approval_node ->
        "{ keeperToolApprovals { __typename } }"
    | Graphql_node_ref.Wiki_page_node ->
        {|{ wikiPages(slugs: ["no-such-page"]) { __typename } }|}
    | Graphql_node_ref.Board_post_node
    | Graphql_node_ref.Board_comment_node
    | Graphql_node_ref.Attachment_node ->
        {|{ boardPost(id: "p-no-such-post") { __typename } }|}
    | Graphql_node_ref.Board_sub_board_node ->
        "{ boardSubBoards { __typename } }"
    | Graphql_node_ref.Repository_node -> "{ repositories { __typename } }"
    | Graphql_node_ref.Published_artifact_node ->
        Printf.sprintf "{ publishedArtifact(artifactId: %S) { __typename } }"
          ("artifact-" ^ String.make 32 '0')
    | Graphql_node_ref.Keeper_ask_node -> "{ keeperAsks { __typename } }"
    | Graphql_node_ref.Lane_addon_ask_node ->
        "{ laneAddonAsks { __typename } }"
    | Graphql_node_ref.Keeper_node -> "{ keepers { __typename } }"
    | Graphql_node_ref.Keeper_turn_node ->
        "{ connectorTurns(first: 1) { __typename } }"
    | Graphql_node_ref.Prompt_item_node
    | Graphql_node_ref.Prompt_override_node -> "{ prompts { __typename } }"
  in
  let missing_ref = function
    | Graphql_node_ref.Goal_node -> Graphql_node_ref.Goal "no-such-goal"
    | Graphql_node_ref.Mcp_client_node ->
        Graphql_node_ref.Mcp_client "no-such-agent"
    | Graphql_node_ref.Task_node -> Graphql_node_ref.Task "no-such-task"
    | Graphql_node_ref.Verification_run_node ->
        Graphql_node_ref.Verification_run "no-such-run"
    | Graphql_node_ref.Keeper_group_node ->
        Graphql_node_ref.Keeper_group
          (Graphql_node_ref.Keeper_group_ref.Named "no-such-group")
    | Graphql_node_ref.Goal_verification_review_run_node ->
        Graphql_node_ref.Goal_verification_review_run "no-such-review"
    | Graphql_node_ref.Keeper_tool_approval_node ->
        Graphql_node_ref.Keeper_tool_approval "no-such-approval"
    | Graphql_node_ref.Wiki_page_node ->
        Graphql_node_ref.Wiki_page "no-such-page"
    | Graphql_node_ref.Board_post_node ->
        Graphql_node_ref.Board
          (Graphql_node_ref.Post
             (board_id_or_fail (Masc.Board.Post_id.of_string "p-no-such-post")))
    | Graphql_node_ref.Board_comment_node ->
        Graphql_node_ref.Board
          (Graphql_node_ref.Comment (Masc.Board.Comment_id.generate ()))
    | Graphql_node_ref.Board_sub_board_node ->
        Graphql_node_ref.Board
          (Graphql_node_ref.Sub_board
             (board_id_or_fail
                (Masc.Board.Sub_board_id.of_string "no-such-sub-board")))
    | Graphql_node_ref.Keeper_ask_node ->
        Graphql_node_ref.Keeper_ask
          { keeper_name = "no-such-keeper"; ask_id = "no-such-ask" }
    | Graphql_node_ref.Lane_addon_ask_node ->
        Graphql_node_ref.Lane_addon
          (Graphql_node_ref.Ask
             { declaration_id = "no-such-declaration"; ask_id = "no-such-ask" })
    | Graphql_node_ref.Attachment_node ->
        Graphql_node_ref.Attachment (Agent_core_sha256.digest_string "no such file")
    | Graphql_node_ref.Repository_node ->
        Graphql_node_ref.Repository "no-such-repository"
    | Graphql_node_ref.Published_artifact_node ->
        Graphql_node_ref.Published_artifact ("artifact-" ^ String.make 32 '0')
    | Graphql_node_ref.Keeper_node ->
        (match Keeper_id.Keeper_name.of_string "no-such-keeper" with
         | Ok name -> Graphql_node_ref.Keeper name
         | Error reason -> Alcotest.failf "fixture Keeper name: %s" reason)
    | Graphql_node_ref.Keeper_turn_node ->
        Graphql_node_ref.Keeper_turn
          { keeper_name = "no-such-keeper"
          ; turn_ref = Ids.Turn_ref.make ~trace_id:"no-such-trace" ~absolute_turn:1
          }
    | Graphql_node_ref.Prompt_item_node ->
        Graphql_node_ref.(Prompt (Item "no.such.prompt"))
    | Graphql_node_ref.Prompt_override_node ->
        Graphql_node_ref.(Prompt (Override "no.such.prompt"))
  in
  let forbidden_messages json =
    List.filter_map
      (fun error ->
        match gql_member "extensions" error with
        | `Assoc _ as extensions ->
            (match gql_member "code" extensions with
             | `String "FORBIDDEN" ->
                 Some (gql_string (gql_member "message" error))
             | _ -> None)
        | _ -> None)
      (errors_of json)
  in
  let run ?variables_json caller query =
    exec_ok ~config ~caller ~reads_keeper:(Fun.const true)
      ~board_reader:Masc_board_handlers.Board_access.Operator
      ~reads_attachment:(fun _ _ -> Ok true) ?variables_json
      query
  in
  let node_answer caller id =
    run caller
      ~variables_json:(`Assoc [ ("id", `String id) ])
      "query Q($id: ID!) { node(id: $id) { __typename } }"
  in
  let node_is_null label json =
    Alcotest.(check bool) label true
      (gql_member "node" (gql_member "data" json) = `Null)
  in
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-root-parity")
  in
  let refused =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "root-parity"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  let allowed = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  List.iter
    (fun node_type ->
      let name = Graphql_node_ref.type_name node_type in
      let id = Graphql_node_ref.encode (missing_ref node_type) in
      let refused_root = forbidden_messages (run refused (root_query node_type)) in
      Alcotest.(check bool) (name ^ ": the root refuses the narrowed caller") true
        (refused_root <> []);
      let refused_node = node_answer refused id in
      Alcotest.(check (list string)) (name ^ ": node refuses as the root does")
        refused_root (forbidden_messages refused_node);
      node_is_null (name ^ ": a refused node is null") refused_node;
      let allowed_root = forbidden_messages (run allowed (root_query node_type)) in
      let allowed_node = node_answer allowed id in
      Alcotest.(check (list string)) (name ^ ": node lets in whom the root lets in")
        allowed_root (forbidden_messages allowed_node);
      Alcotest.(check (list string)) (name ^ ": a missing object has no error")
        [] (error_messages allowed_node);
      node_is_null (name ^ ": a missing object is null") allowed_node)
    Graphql_node_ref.all_of_node_type;
  let existing = Graphql_node_ref.(encode (Task "root-parity-task")) in
  Alcotest.(check string) "the allowed caller reads the existing Task" "Task"
    (gql_string
       (gql_member "__typename"
          (gql_member "node" (gql_member "data" (node_answer allowed existing)))));
  Alcotest.(check (list string))
    "an existing object is refused with the missing object's message"
    (forbidden_messages (node_answer refused (Graphql_node_ref.(encode (Task "no-such-task")))))
    (forbidden_messages (node_answer refused existing));
  List.iter
    (fun (label, id) ->
      let json = node_answer refused id in
      Alcotest.(check (list string)) (label ^ ": no error") []
        (error_messages json);
      node_is_null (label ^ ": null") json)
    [ ("not Base64", "%%%")
    ; ("unused padding bits set", "VGFzazphYh==")
    ; ("KeeperGroup with another field", Base64.encode_string "KeeperGroup:other")
    ; ("a type that is not a Node", Base64.encode_string "Query:root")
    ]

(* [keeperGroups] answers [Unavailable] when its store read raises.
   [node(id:)] answers an id of that type with a field error that carries the
   same detail. The memo observer raises where the store read starts. *)
let test_node_fails_where_its_root_is_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let failure = Failure "keeper_groups store down" in
  let raise_on observed =
    if String.equal observed "keeper_groups" then raise failure
  in
  let root, node =
    Graphql_response_cache.For_testing.with_memo_load_observer raise_on (fun () ->
        let root =
          exec_ok ~config
            "{ keeperGroups { ... on KeeperGroupsUnavailable { detail } } }"
        in
        let node =
          exec_ok ~config
            (Printf.sprintf "{ node(id: %S) { __typename } }"
               Graphql_node_ref.(
                 encode (Keeper_group (Keeper_group_ref.Named "any-group"))))
        in
        (root, node))
  in
  let detail =
    gql_string
      (gql_member "detail" (gql_member "keeperGroups" (gql_member "data" root)))
  in
  Alcotest.(check string) "the root names the failure"
    (Printexc.to_string failure) detail;
  Alcotest.(check (list string)) "node fails with that detail" [ detail ]
    (error_messages node);
  Alcotest.(check bool) "the failed node is null" true
    (gql_member "node" (gql_member "data" node) = `Null)

let register_review ~verification_id ~task_id ~started_at =
  let module Vrr = Masc.Verification_run_registry in
  Vrr.register_running (Vrr.global ()) ~verification_id ~task_id
    ~producer:"keeper-a" ~authority_kind:Vrr.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at

(* The registry holds the runs of every Task. A Task pages through its own,
   newest start first, and each run leads back to the Task. *)
let test_task_pages_through_only_its_own_review_runs () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let task id =
    make_test_task ~id ~title:id ~created_at:"2026-01-01T00:00:00Z"
      Masc_domain.Todo
  in
  write_test_tasks config [ task "runs-a"; task "runs-b"; task "runs-none" ];
  let base = 1_800_000_000.0 in
  register_review ~verification_id:"runs-a-1" ~task_id:"runs-a" ~started_at:base;
  (* Same start: the larger id comes first. It is registered first, so the
     registry's own order (later registration first) puts it second. *)
  register_review ~verification_id:"runs-a-2b" ~task_id:"runs-a"
    ~started_at:(base +. 1.0);
  register_review ~verification_id:"runs-a-2a" ~task_id:"runs-a"
    ~started_at:(base +. 1.0);
  register_review ~verification_id:"runs-b-1" ~task_id:"runs-b"
    ~started_at:(base +. 2.0);
  let open Yojson.Safe.Util in
  let runs_of ?(args = "") task_id =
    exec_ok ~config
      (Printf.sprintf
         {|{ node(id: %S) { ... on Task { verificationRuns%s {
               totalCount
               edges { node { verificationId task { taskId } } }
               pageInfo { hasNextPage endCursor }
             } } } }|}
         Graphql_node_ref.(encode (Task task_id))
         args)
    |> member "data" |> member "node" |> member "verificationRuns"
  in
  let ids runs =
    runs |> member "edges" |> to_list
    |> List.map (fun edge ->
           let run = edge |> member "node" in
           ( run |> member "verificationId" |> to_string
           , run |> member "task" |> member "taskId" |> to_string ))
  in
  let has_next runs = runs |> member "pageInfo" |> member "hasNextPage" |> to_bool in
  let first_page = runs_of "runs-a" ~args:"(first: 2)" in
  Alcotest.(check (list (pair string string))) "the newest two"
    [ ("runs-a-2b", "runs-a"); ("runs-a-2a", "runs-a") ]
    (ids first_page);
  Alcotest.(check int) "the count is of this Task's runs" 3
    (first_page |> member "totalCount" |> to_int);
  Alcotest.(check bool) "there is a next page" true (has_next first_page);
  let after = first_page |> member "pageInfo" |> member "endCursor" |> to_string in
  let second_page =
    runs_of "runs-a" ~args:(Printf.sprintf "(first: 2, after: %S)" after)
  in
  Alcotest.(check (list (pair string string))) "the page after the cursor"
    [ ("runs-a-1", "runs-a") ]
    (ids second_page);
  Alcotest.(check bool) "it is the last" false (has_next second_page);
  Alcotest.(check (list (pair string string))) "another Task's runs"
    [ ("runs-b-1", "runs-b") ]
    (ids (runs_of "runs-b"));
  Alcotest.(check (list (pair string string))) "a Task without a run" []
    (ids (runs_of "runs-none"))

(* The runs are in another store than the Task. While that store cannot be
   read, the Task keeps its other fields, and [node(id:)] of a run fails with
   the same detail. *)
let test_unreadable_review_runs_leave_the_task () =
  with_workspace @@ fun ~base_path:_ ~config ->
  write_test_tasks config
    [ make_test_task ~id:"runs-down" ~title:"Runs down"
        ~created_at:"2026-01-01T00:00:00Z" Masc_domain.Todo
    ];
  let failure = Failure "verification_runs store down" in
  let response =
    Graphql_response_cache.For_testing.with_memo_load_observer
      (fun label ->
        if String.equal label "verification_runs" then raise failure)
      (fun () ->
        exec_ok ~config
          (Printf.sprintf
             {|{
                 task: node(id: %S) {
                   ... on Task { title verificationRuns { totalCount } }
                 }
                 run: node(id: %S) { id }
               }|}
             Graphql_node_ref.(encode (Task "runs-down"))
             Graphql_node_ref.(encode (Verification_run "any-run"))))
  in
  let data = gql_member "data" response in
  let task = gql_member "task" data in
  Alcotest.(check string) "the Task is still there" "Runs down"
    (gql_string (gql_member "title" task));
  Alcotest.(check bool) "its runs are null" true
    (gql_member "verificationRuns" task = `Null);
  Alcotest.(check bool) "the run's node is null" true
    (gql_member "run" data = `Null);
  let detail = Printexc.to_string failure in
  Alcotest.(check (list string)) "both name the failure" [ detail; detail ]
    (error_messages response)

(* [Any_caller] lets every signed-in caller past the gate. [Query.node] alone
   may use it, because the Node type an id names makes its root's check. *)
let test_only_node_lets_any_caller_in () =
  Alcotest.(check (list (pair string string)))
    "the Any_caller rows" [ ("Query", "node") ]
    (List.filter_map
       (fun (parent, field, gate) ->
         match gate with
         | Graphql_field_permissions.Any_caller -> Some (parent, field)
         | Graphql_field_permissions.Holds _ | Graphql_field_permissions.Owns_provider
         | Graphql_field_permissions.Owns_keeper ->
             None)
       Graphql_field_permissions.field_permissions)

let suites =
  let open Alcotest in
  [ ( "tasks"
    , [ test_case "all 6 TaskLifecycle variants, goalId, and TasksBacklogUnavailable"
            `Quick test_tasks_query_all_lifecycles_and_unavailable
      ; test_case "a Task's flaw rejections read as stored"
            `Quick test_task_flaw_rejections_read_as_stored
      ; test_case "Query.node resolves Task, VerificationRun, KeeperGroup (incl. ungrouped) and enforces auth"
            `Quick test_node_resolves_task_verification_run_keeper_group_and_auth
      ; test_case "Query.node answers each caller the way the id's root field does"
            `Quick test_node_answers_like_its_root
      ; test_case "Query.node fails where its root answers Unavailable"
            `Quick test_node_fails_where_its_root_is_unavailable
      ; test_case "a Task pages through only its own review runs"
            `Quick test_task_pages_through_only_its_own_review_runs
      ; test_case "a Task keeps its fields while its review runs cannot be read"
            `Quick test_unreadable_review_runs_leave_the_task
      ; test_case "Query.node is the only Any_caller field"
            `Quick test_only_node_lets_any_caller_in
      ] )
  ; ( "taskLoop"
    , [ test_case "enum variable WEEK/DAY/MONTH, snapshot metrics, and unreadable union"
            `Quick test_task_loop_query_and_enum_variable
      ] )
  ; ( "harnessHealth"
    , [ test_case "time of the last verdict, calibration math, closed decision/reason, date window"
            `Quick test_harness_health_query
      ; test_case "strict YYYY-MM-DD validation, one-sided bounds, TTL cache, observer invalidation"
            `Quick test_harness_health_validation_and_cache
      ; test_case "administrators see the latest correction per submission"
            `Quick test_harness_corrections
      ; test_case "only an administrator can preview a selected submission"
            `Quick test_harness_submission_preview
      ; test_case "bounded 64-entry cache deterministically evicts oldest entry"
            `Quick test_harness_health_cache_bounded_eviction
      ] )
  ]
