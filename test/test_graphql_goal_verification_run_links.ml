(** A proof verdict names the Goal review run that produced it, and a Goal
    pages through its own review runs. Both read the process-wide
    [Goal_verification_run_registry.global ()] that GraphQL reads, so every
    run id here is unique, and every [started_at] outside the retention test is
    newer than the runs that test pushes out. *)

module Graphql_planning = Masc.Graphql_planning
module Graphql_harness_health = Masc.Graphql_harness_health
module Graphql_response_cache = Masc.Graphql_response_cache
module Graphql_api = Masc.Graphql_api
module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Gvrr = Masc.Goal_verification_run_registry

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_goal_run_links_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_planning.invalidate_planning_cache ~base_path ();
      Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

(* A GET-style read: no mutations, HTTP 200, and no GraphQL errors. The
   operator reads unless a case names another caller. *)
let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ()) query =
  let response =
    Graphql_api.handle_query ~config ~caller ~allow_mutations:false ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" response.body);
  let json = Yojson.Safe.from_string response.body in
  (match Yojson.Safe.Util.member "errors" json with
   | `Null -> ()
   | errors ->
       Alcotest.failf "unexpected GraphQL errors: %s"
         (Yojson.Safe.to_string errors));
  json

let recorded_at = "2026-12-09T00:00:00Z"

let make_goal id : Goal_store.goal =
  {
    id;
    criterion_revision = "rev-" ^ id;
    title = "Goal " ^ id;
    measure =
      Goal_measure.done_when
        ~condition:(ok_or_fail "condition" (Goal_measure.make_label "Run linked"));
    procedure = "Read the verdict and its run";
    due_date = None;
    priority = 1;
    phase = Goal_phase.Executing;
    last_review_note = None;
    last_review_at = None;
    created_at = recorded_at;
    updated_at = recorded_at;
  }

let write_goals config goals =
  Goal_store.write_state config
    { version = 4; updated_at = recorded_at; goals; pending_events = []; measurement_revision_bound = None }

let register_running ~run_id ~(goal : Goal_store.goal) ~started_at =
  Gvrr.register_running (Gvrr.global ()) ~run_id ~goal_id:goal.id
    ~request_id:("request-" ^ run_id)
    ~criterion:(Goal_store.criterion_of_goal goal)
    ~review_kind:Gvrr.Proof ~authority_actor:"goal-verifier" ~started_at

let register_completed ~run_id ~goal ~started_at =
  register_running ~run_id ~goal ~started_at;
  Gvrr.mark_completed (Gvrr.global ()) ~run_id ~outcome:Gvrr.Committed
    ~evaluated_verdict:(Some (Gvrr.Approved { reason = "evidence holds" }))
    ~tools:[] ~elapsed_s:1.0 ()

let record_skipped_scan ~run_id ~started_at =
  Gvrr.record_scan_skipped (Gvrr.global ()) ~run_id ~started_at
    ~unavailable:
      {
        Goal_store.file = "goals.json";
        reason =
          Goal_store.Schema_rejected { field = "status"; detail = "forbidden" };
        mirror =
          Goal_store.Mirror_decodes { goal_count = 1; updated_at = recorded_at };
        reset_step = Goal_store.Repair_field "status";
      }

(* A proven verdict on the Goal's current criterion, naming
   [verification_run_id] the way the verifier host names its own run. *)
let record_proven config (goal : Goal_store.goal) ~verification_run_id =
  let criterion = Goal_store.criterion_of_goal goal in
  let request_id =
    match
      Goal_verification.mark_proof_pending config ~goal_id:goal.id ~criterion
    with
    | Ok
        {
          Goal_verification.completion =
            Goal_verification.Proof_pending { request_id; _ };
          _;
        } ->
        request_id
    | Ok _ -> Alcotest.fail "proof request is not pending"
    | Error detail -> Alcotest.fail detail
  in
  let verdict : Goal_verification.verdict =
    {
      outcome = Goal_verification.Proven;
      request_id;
      criterion;
      verification_run_id;
      authority = Masc_domain.System_llm_agent { agent_run_id = "goal-verifier" };
      evidence = "fixture evidence";
      recorded_at;
    }
  in
  match Goal_verification.record_proof_verdict config ~goal_id:goal.id verdict with
  | Ok _ -> ()
  | Error detail -> Alcotest.fail detail

let goal_gid (goal : Goal_store.goal) =
  Graphql_node_ref.(encode (Goal goal.id))

let run_gid run_id =
  Graphql_node_ref.(encode (Goal_verification_review_run run_id))

let newer_runs_base = 1_800_000_000.0

let test_review_run_round_trips_through_node () =
  with_workspace @@ fun ~config ->
  let goal = make_goal "gvl-node-goal" in
  write_goals config [ goal ];
  register_completed ~run_id:"gvl-node-run" ~goal
    ~started_at:(newer_runs_base +. 1.0);
  record_skipped_scan ~run_id:"gvl-node-skipped"
    ~started_at:(newer_runs_base +. 2.0);
  let query =
    Printf.sprintf
      {|{
          run: node(id: "%s") {
            __typename
            id
            ... on GoalVerificationReviewRun { runId goalId goal { goalId } }
          }
          skipped: node(id: "%s") { id }
          missing: node(id: "%s") { id }
          goalVerificationRuns {
            rows {
              __typename
              ... on Node { __isNode: __typename id }
              ... on GoalVerificationReviewRun { runId }
              ... on GoalVerificationScanSkipped { runId }
            }
          }
        }|}
      (run_gid "gvl-node-run") (run_gid "gvl-node-skipped")
      (run_gid "gvl-node-never-registered")
  in
  let open Yojson.Safe.Util in
  let data = exec_ok ~config query |> member "data" in
  let run = data |> member "run" in
  Alcotest.(check string)
    "typename" "GoalVerificationReviewRun"
    (run |> member "__typename" |> to_string);
  Alcotest.(check string)
    "the refetched id is the id asked for" (run_gid "gvl-node-run")
    (run |> member "id" |> to_string);
  Alcotest.(check string)
    "runId keeps the raw id" "gvl-node-run"
    (run |> member "runId" |> to_string);
  Alcotest.(check string)
    "goal edge" goal.id
    (run |> member "goal" |> member "goalId" |> to_string);
  Alcotest.(check bool)
    "a skipped scan is not a review run" true
    ((data |> member "skipped") = `Null);
  Alcotest.(check bool)
    "an unknown run id" true
    ((data |> member "missing") = `Null);
  let row run_id =
    match
      data |> member "goalVerificationRuns" |> member "rows" |> to_list
      |> List.find_opt (fun row -> row |> member "runId" = `String run_id)
    with
    | Some row -> row
    | None -> Alcotest.failf "no goalVerificationRuns row has runId %s" run_id
  in
  let review = row "gvl-node-run" in
  Alcotest.(check string)
    "a review row answers a Node fragment inside the row union"
    "GoalVerificationReviewRun"
    (review |> member "__isNode" |> to_string);
  Alcotest.(check string)
    "with its global id" (run_gid "gvl-node-run")
    (review |> member "id" |> to_string);
  let skipped = row "gvl-node-skipped" in
  Alcotest.(check string)
    "the skipped row is the skipped scan" "GoalVerificationScanSkipped"
    (skipped |> member "__typename" |> to_string);
  Alcotest.(check bool)
    "a skipped-scan row does not answer the Node fragment" true
    (skipped |> member "__isNode" = `Null && skipped |> member "id" = `Null)

let connection_query ~(goal : Goal_store.goal) ~args =
  Printf.sprintf
    {|{
        node(id: "%s") {
          ... on Goal {
            verificationRuns%s {
              totalCount
              edges { cursor node { id runId goalId } }
              pageInfo { hasNextPage endCursor }
            }
          }
        }
      }|}
    (goal_gid goal) args

let read_connection ~config ~goal ~args =
  let open Yojson.Safe.Util in
  exec_ok ~config (connection_query ~goal ~args)
  |> member "data" |> member "node" |> member "verificationRuns"

let edge_run_ids connection =
  let open Yojson.Safe.Util in
  connection |> member "edges" |> to_list
  |> List.map (fun edge -> edge |> member "node" |> member "runId" |> to_string)

let test_goal_pages_through_only_its_own_review_runs () =
  with_workspace @@ fun ~config ->
  let goal_a = make_goal "gvl-page-goal-a" in
  let goal_b = make_goal "gvl-page-goal-b" in
  write_goals config [ goal_a; goal_b ];
  register_completed ~run_id:"gvl-page-a1" ~goal:goal_a
    ~started_at:(newer_runs_base +. 10.0);
  register_completed ~run_id:"gvl-page-a2" ~goal:goal_a
    ~started_at:(newer_runs_base +. 11.0);
  (* Same start: the larger run id comes first. It is registered first, so
     the registry's own order (later registration first) puts it second. *)
  register_running ~run_id:"gvl-page-a3b" ~goal:goal_a
    ~started_at:(newer_runs_base +. 12.0);
  register_completed ~run_id:"gvl-page-a3a" ~goal:goal_a
    ~started_at:(newer_runs_base +. 12.0);
  register_completed ~run_id:"gvl-page-b1" ~goal:goal_b
    ~started_at:(newer_runs_base +. 13.0);
  record_skipped_scan ~run_id:"gvl-page-skipped"
    ~started_at:(newer_runs_base +. 14.0);
  let open Yojson.Safe.Util in
  let first_page = read_connection ~config ~goal:goal_a ~args:"(first: 2)" in
  Alcotest.(check (list string))
    "newest first, ties by run id" [ "gvl-page-a3b"; "gvl-page-a3a" ]
    (edge_run_ids first_page);
  Alcotest.(check int)
    "totalCount counts only this Goal's runs" 4
    (first_page |> member "totalCount" |> to_int);
  Alcotest.(check bool)
    "first page has a next page" true
    (first_page |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let after =
    first_page |> member "pageInfo" |> member "endCursor" |> to_string
  in
  let second_page =
    read_connection ~config ~goal:goal_a
      ~args:(Printf.sprintf "(first: 2, after: \"%s\")" after)
  in
  Alcotest.(check (list string))
    "second page continues after the cursor" [ "gvl-page-a2"; "gvl-page-a1" ]
    (edge_run_ids second_page);
  Alcotest.(check bool)
    "second page is the last" false
    (second_page |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let every_node_id =
    first_page |> member "edges" |> to_list
    |> List.map (fun edge -> edge |> member "node" |> member "id" |> to_string)
  in
  Alcotest.(check (list string))
    "edge nodes carry their global ids"
    [ run_gid "gvl-page-a3b"; run_gid "gvl-page-a3a" ]
    every_node_id;
  let other_goal = read_connection ~config ~goal:goal_b ~args:"" in
  Alcotest.(check (list string))
    "the other Goal sees only its own run" [ "gvl-page-b1" ]
    (edge_run_ids other_goal)

let verdict_selection =
  {|verification {
      ... on GoalVerificationRecord {
        completion {
          __typename
          ... on GoalProofProven {
            verdict { verificationRunId verificationRun { __typename ... on GoalVerificationReviewRun { id runId goalId } ... on GoalVerificationReviewRunUnavailable { reason } } }
          }
        }
      }
    }|}

let verdict_only_query (goal : Goal_store.goal) =
  Printf.sprintf {|{ node(id: "%s") { ... on Goal { %s } } }|} (goal_gid goal)
    verdict_selection

let verdict_query (goal : Goal_store.goal) =
  Printf.sprintf
    {|{
        node(id: "%s") {
          ... on Goal {
            %s
            verificationRuns { totalCount edges { node { runId } } }
          }
        }
      }|}
    (goal_gid goal) verdict_selection

let count_registry_reads f =
  let loads = ref 0 in
  let result =
    Graphql_response_cache.For_testing.with_memo_load_observer
      (fun label ->
        if String.equal label "goal_verification_runs" then incr loads)
      f
  in
  (result, !loads)

let test_proof_verdict_links_to_its_review_run () =
  with_workspace @@ fun ~config ->
  let goal = make_goal "gvl-link-goal" in
  write_goals config [ goal ];
  register_completed ~run_id:"gvl-link-run" ~goal
    ~started_at:(newer_runs_base +. 20.0);
  record_proven config goal ~verification_run_id:"gvl-link-run";
  let open Yojson.Safe.Util in
  let verdict_only, verdict_only_loads =
    count_registry_reads (fun () -> exec_ok ~config (verdict_only_query goal))
  in
  Alcotest.(check string)
    "the verdict edge alone reaches its run" "gvl-link-run"
    (verdict_only |> member "data" |> member "node" |> member "verification"
     |> member "completion" |> member "verdict" |> member "verificationRun"
     |> member "runId" |> to_string);
  Alcotest.(check int)
    "the verdict edge reads the registry through the per-request read" 1
    verdict_only_loads;
  let response, loads =
    count_registry_reads (fun () -> exec_ok ~config (verdict_query goal))
  in
  let goal_json = response |> member "data" |> member "node" in
  let completion = goal_json |> member "verification" |> member "completion" in
  Alcotest.(check string)
    "proven" "GoalProofProven"
    (completion |> member "__typename" |> to_string);
  let verdict = completion |> member "verdict" in
  Alcotest.(check string)
    "the verdict keeps its run id" "gvl-link-run"
    (verdict |> member "verificationRunId" |> to_string);
  let run = verdict |> member "verificationRun" in
  Alcotest.(check string)
    "the verdict reaches its run" "gvl-link-run"
    (run |> member "runId" |> to_string);
  Alcotest.(check string)
    "the run's global id" (run_gid "gvl-link-run")
    (run |> member "id" |> to_string);
  Alcotest.(check string)
    "the run belongs to the Goal" goal.id
    (run |> member "goalId" |> to_string);
  Alcotest.(check (list string))
    "the same run is in the Goal's connection" [ "gvl-link-run" ]
    (edge_run_ids (goal_json |> member "verificationRuns"));
  Alcotest.(check int)
    "the verdict edge and the connection read the registry once" 1 loads

(* The registry keeps the newest [max_completed_retained] completed review
   runs across every Goal. Runs started after the victim push it out. *)
let test_verdict_run_after_retention_is_unavailable () =
  with_workspace @@ fun ~config ->
  let goal = make_goal "gvl-retired-goal" in
  let filler_goal = make_goal "gvl-retired-filler-goal" in
  write_goals config [ goal; filler_goal ];
  if Gvrr.max_completed_retained > 1_000 then
    Alcotest.failf "retention keeps %d runs; this test expects a small bound"
      Gvrr.max_completed_retained;
  let older_runs_base = 1_000_000_000.0 in
  register_completed ~run_id:"gvl-retired-run" ~goal ~started_at:older_runs_base;
  record_proven config goal ~verification_run_id:"gvl-retired-run";
  for i = 1 to Gvrr.max_completed_retained do
    register_completed
      ~run_id:(Printf.sprintf "gvl-retired-filler-%03d" i)
      ~goal:filler_goal
      ~started_at:(older_runs_base +. float_of_int i)
  done;
  Alcotest.(check bool)
    "the registry no longer holds the run" true
    (Option.is_none (Gvrr.get (Gvrr.global ()) ~run_id:"gvl-retired-run"));
  let open Yojson.Safe.Util in
  let goal_json =
    exec_ok ~config (verdict_query goal) |> member "data" |> member "node"
  in
  Alcotest.(check bool)
    "node(id:) for the dropped run reads null" true
    (exec_ok ~config
       (Printf.sprintf {|{ node(id: "%s") { id } }|} (run_gid "gvl-retired-run"))
     |> member "data" |> member "node" = `Null);
  let verdict =
    goal_json |> member "verification" |> member "completion"
    |> member "verdict"
  in
  Alcotest.(check string)
    "the verdict still names its run" "gvl-retired-run"
    (verdict |> member "verificationRunId" |> to_string);
  Alcotest.(check string)
    "the run edge reads as the unavailable member" "GoalVerificationReviewRunUnavailable"
    (verdict |> member "verificationRun" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "the unavailable reason is ABSENT" "ABSENT"
    (verdict |> member "verificationRun" |> member "reason" |> to_string);
  Alcotest.(check int)
    "the Goal has no retained run" 0
    (goal_json |> member "verificationRuns" |> member "totalCount" |> to_int)

(* node(id:) and GoalProofVerdict.verificationRun take a run from the
   registry's in-memory list instead of [get], which folds the whole JSONL
   file for each id. The two agree only while this registry keeps every
   payload in memory. If it starts shedding payloads, this test fails. *)
let test_listed_row_is_the_row_get_rereads () =
  with_workspace @@ fun ~config:_ ->
  let path = Filename.temp_file "gvl_runs_" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () ->
      let registry = Gvrr.create ~path () in
      let goal = make_goal "gvl-shed-goal" in
      let run_id = "gvl-shed-run" in
      Gvrr.register_running registry ~run_id ~goal_id:goal.id
        ~request_id:"request-gvl-shed-run"
        ~criterion:(Goal_store.criterion_of_goal goal)
        ~review_kind:Gvrr.Proof ~authority_actor:"goal-verifier"
        ~started_at:newer_runs_base;
      let tool : Masc.Verification_run_registry.tool_observation =
        {
          tool_name = "verification_read_file";
          input = `Assoc [ ("file_path", `String "artifacts/proof.txt") ];
          disposition = Tool_result.Completed ();
          output_excerpt = "proof bytes";
          output_truncated = false;
          duration_ms = 3.0;
          finished_at = 12.5;
        }
      in
      let evaluated_verdict = Some (Gvrr.Approved { reason = "evidence holds" }) in
      Gvrr.mark_completed registry ~run_id ~outcome:Gvrr.Committed
        ~evaluated_verdict ~tools:[ tool ] ~evaluator_runtime:"runtime-a"
        ~elapsed_s:2.5 ();
      (* get falls back to the in-memory row when the file is missing or a
         line does not decode, so the listed row is also pinned to what this
         test wrote. *)
      let written =
        Gvrr.Review
          {
            run_id;
            goal_id = goal.id;
            request_id = "request-gvl-shed-run";
            criterion = Goal_store.criterion_of_goal goal;
            review_kind = Gvrr.Proof;
            authority_actor = "goal-verifier";
            started_at = newer_runs_base;
            status =
              Gvrr.Completed
                {
                  outcome = Gvrr.Committed;
                  evaluated_verdict;
                  evaluator_runtime = Some "runtime-a";
                  elapsed_s = 2.5;
                  tools = [ tool ];
                };
          }
      in
      match Gvrr.list_runs registry with
      | [ listed ] ->
          Alcotest.(check bool)
            "the listed row is the row written" true (listed = written);
          Alcotest.(check bool)
            "get re-reads the listed row" true
            (Gvrr.get registry ~run_id = Some listed)
      | rows ->
          Alcotest.failf "expected one listed row, got %d" (List.length rows))

(* The operator's session with the Worker role. The operator passes every
   permission row, so only a smaller role shows what the run paths ask for. *)
let worker_caller () : Masc.Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Masc.Auth_gate.role = Masc_domain.Worker }

(* A Worker holds CanReadState and no Admin permission. It reads the verdict's
   run, the Goal's runs and node(id:) of the run. *)
let test_worker_reads_every_run_path () =
  with_workspace @@ fun ~config ->
  let goal = make_goal "gvl-worker-goal" in
  write_goals config [ goal ];
  register_completed ~run_id:"gvl-worker-run" ~goal
    ~started_at:(newer_runs_base +. 30.0);
  record_proven config goal ~verification_run_id:"gvl-worker-run";
  let caller = worker_caller () in
  let open Yojson.Safe.Util in
  let goal_json =
    exec_ok ~config ~caller (verdict_query goal)
    |> member "data" |> member "node"
  in
  Alcotest.(check string)
    "a Worker reaches the verdict's run" "gvl-worker-run"
    (goal_json |> member "verification" |> member "completion"
     |> member "verdict" |> member "verificationRun" |> member "runId"
     |> to_string);
  Alcotest.(check (list string))
    "a Worker reads the Goal's runs" [ "gvl-worker-run" ]
    (edge_run_ids (goal_json |> member "verificationRuns"));
  let node =
    exec_ok ~config ~caller
      (Printf.sprintf
         {|{ node(id: "%s") { ... on GoalVerificationReviewRun { runId } } }|}
         (run_gid "gvl-worker-run"))
  in
  Alcotest.(check string)
    "a Worker reads the run through node(id:)" "gvl-worker-run"
    (node |> member "data" |> member "node" |> member "runId" |> to_string)

let () =
  Alcotest.run "graphql_goal_verification_run_links"
    [
      ( "goal_verification_run_links",
        [
          Alcotest.test_case "a review run round-trips through node(id:)" `Quick
            test_review_run_round_trips_through_node;
          Alcotest.test_case "a Goal pages through only its own review runs"
            `Quick test_goal_pages_through_only_its_own_review_runs;
          Alcotest.test_case "a proof verdict links to its review run" `Quick
            test_proof_verdict_links_to_its_review_run;
          Alcotest.test_case "a verdict whose run left retention reads null"
            `Quick test_verdict_run_after_retention_is_unavailable;
          Alcotest.test_case "the listed row is the row get re-reads" `Quick
            test_listed_row_is_the_row_get_rereads;
          Alcotest.test_case "a Worker reads every run path" `Quick
            test_worker_reads_every_run_path;
        ] );
    ]
