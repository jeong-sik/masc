open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions
module Graphql_planning = Masc.Graphql_planning

module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

(* 3. planning returns PlanningSnapshot (3 measure shapes, Paused resumePhase,
      rollup, taskBacklog, criterionReview, verification) + node(id:) round-trip
      + cache invalidation. *)

let test_planning_snapshot_and_node_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let count_measure =
    Goal_measure.count
      ~noun:(ok_or_fail "noun" (Goal_measure.make_label "routes"))
      ~total:(ok_or_fail "total" (Goal_measure.make_count 4))
  in
  let quantity_measure =
    Goal_measure.quantity
      ~unit:(ok_or_fail "unit" (Goal_measure.make_label "ms"))
      ~direction:Goal_measure.At_most
      ~target:(ok_or_fail "target" (Goal_measure.make_finite 250.0))
  in
  let done_when_measure =
    Goal_measure.done_when
      ~condition:
        (ok_or_fail "condition"
           (Goal_measure.make_label "All Stage 1 checks pass"))
  in
  let g1, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-count"
        ~title:"Count goal" ~measure:count_measure ~procedure:"Run count check"
        ~priority:1 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g2, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-qty"
        ~title:"Quantity goal" ~measure:quantity_measure
        ~procedure:"Measure p95 latency" ~priority:2 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g3, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-done"
        ~title:"Done-when goal" ~measure:done_when_measure
        ~procedure:"Verify CI" ~priority:3 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  (* Pause g2 with explicit resume target Verifying so resumePhase is verified. *)
  let paused_g2 =
    { g2 with phase = Goal_phase.Paused Goal_phase.Resume_verifying }
  in
  Goal_store.write_state config
    {
      version = 4;
      updated_at = g3.updated_at;
      goals = [ g1; paused_g2; g3 ];
      pending_events = []; measurement_revision_bound = None;
    };
  ignore
    (Masc_test_deps.add_task config ~title:"GraphQL backlog task" ~priority:2
       ~description:"stage 1 check");
  Graphql_planning.invalidate_planning_cache ~base_path ();
  let query =
    {|{
        planning {
          __typename
          ... on PlanningSnapshot {
            generatedAt
            rollup {
              activeCount
              verifyingCount
              awaitingConfirmationCount
              doneCount
              droppedCount
              pausedCount
              blockedCount
            }
            taskBacklog {
              todo
              claimed
              inProgress
              awaitingVerification
              done
              cancelled
            }
            goals {
              id
              goalId
              title
              priority
              phase { kind resumePhase }
              measure {
                __typename
                ... on GoalCountMeasure { noun total }
                ... on GoalQuantityMeasure { unit direction target }
                ... on GoalDoneWhenMeasure { condition }
              }
              criterionReview { __typename }
              verification {
                __typename
                ... on GoalVerificationRecord {
                  submittedEvidenceCount
                  completion { __typename }
                }
              }
            }
          }
        }
      }|}
  in
  let json = exec_ok ~config query in
  let open Yojson.Safe.Util in
  let planning = json |> member "data" |> member "planning" in
  Alcotest.(check string)
    "planning typename" "PlanningSnapshot"
    (planning |> member "__typename" |> to_string);
  let generated_1 = planning |> member "generatedAt" |> to_string in
  Alcotest.(check bool) "non-empty generatedAt" true (String.length generated_1 > 0);
  (* Repeat read without invalidation hits the domain snapshot cache (identical generatedAt). *)
  let json_cached = exec_ok ~config "{ planning { ... on PlanningSnapshot { generatedAt } } }" in
  Alcotest.(check string)
    "cached generatedAt stable for ETag 304" generated_1
    (json_cached |> member "data" |> member "planning" |> member "generatedAt"
     |> to_string);
  let rollup = planning |> member "rollup" in
  Alcotest.(check int) "activeCount" 2 (rollup |> member "activeCount" |> to_int);
  Alcotest.(check int) "pausedCount" 1 (rollup |> member "pausedCount" |> to_int);
  let backlog = planning |> member "taskBacklog" in
  Alcotest.(check int) "task todo" 1 (backlog |> member "todo" |> to_int);
  let goals = planning |> member "goals" |> to_list in
  Alcotest.(check int) "goal count" 3 (List.length goals);
  let find_goal gid =
    List.find (fun g -> g |> member "goalId" |> to_string = gid) goals
  in
  let j1 = find_goal "goal-count" in
  Alcotest.(check string)
    "g1 measure typename" "GoalCountMeasure"
    (j1 |> member "measure" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g1 noun" "routes"
    (j1 |> member "measure" |> member "noun" |> to_string);
  Alcotest.(check int)
    "g1 total" 4
    (j1 |> member "measure" |> member "total" |> to_int);
  Alcotest.(check string)
    "g1 criterionReview typename" "GoalCriterionReviewUnchecked"
    (j1 |> member "criterionReview" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g1 verification typename" "GoalVerificationRecord"
    (j1 |> member "verification" |> member "__typename" |> to_string);
  let j2 = find_goal "goal-qty" in
  Alcotest.(check string)
    "g2 phase kind" "PAUSED"
    (j2 |> member "phase" |> member "kind" |> to_string);
  Alcotest.(check string)
    "g2 resumePhase" "VERIFYING"
    (j2 |> member "phase" |> member "resumePhase" |> to_string);
  Alcotest.(check string)
    "g2 measure typename" "GoalQuantityMeasure"
    (j2 |> member "measure" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g2 direction" "AT_MOST"
    (j2 |> member "measure" |> member "direction" |> to_string);
  let j3 = find_goal "goal-done" in
  Alcotest.(check string)
    "g3 measure typename" "GoalDoneWhenMeasure"
    (j3 |> member "measure" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g3 condition" "All Stage 1 checks pass"
    (j3 |> member "measure" |> member "condition" |> to_string);
  (* Relay node(id:) round-trip *)
  let global_id = j1 |> member "id" |> to_string in
  Alcotest.(check string)
    "Goal global id parity"
    Graphql_node_ref.(encode (Goal "goal-count"))
    global_id;
  let node_json =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String global_id) ])
      {|query NodeRoundtrip($id: ID!) {
          node(id: $id) {
            __typename
            id
            ... on Goal { goalId title }
          }
        }|}
  in
  let node = node_json |> member "data" |> member "node" in
  Alcotest.(check string) "node typename" "Goal" (node |> member "__typename" |> to_string);
  Alcotest.(check string) "node id" global_id (node |> member "id" |> to_string);
  Alcotest.(check string) "node goalId" "goal-count" (node |> member "goalId" |> to_string);
  Alcotest.(check string) "node title" "Count goal" (node |> member "title" |> to_string)

(* 4. Corrupt goals.json surfaces GoalStoreUnavailable union cleanly. *)
let test_goal_store_unavailable_union () =
  with_workspace @@ fun ~base_path ~config ->
  let goals_file = Goal_store.goals_path config in
  write_raw goals_file "{not valid json";
  Graphql_planning.invalidate_planning_cache ~base_path ();
  let json =
    exec_ok ~config
      {|{
          planning {
            __typename
            ... on GoalStoreUnavailable {
              reason
              field
              file
              mirror { status goalCount }
              resetStep
            }
          }
        }|}
  in
  let open Yojson.Safe.Util in
  let planning = json |> member "data" |> member "planning" in
  Alcotest.(check string)
    "unavailable typename" "GoalStoreUnavailable"
    (planning |> member "__typename" |> to_string);
  Alcotest.(check string)
    "unavailable reason" "NOT_JSON"
    (planning |> member "reason" |> to_string);
  Alcotest.(check bool)
    "unavailable field is null for NOT_JSON" true
    (planning |> member "field" = `Null);
  Alcotest.(check string)
    "unavailable file" goals_file
    (planning |> member "file" |> to_string);
  Alcotest.(check string)
    "unavailable mirror status" "MIRROR_ABSENT"
    (planning |> member "mirror" |> member "status" |> to_string);
  Alcotest.(check string)
    "unavailable resetStep" "RESET_GOAL_STORE"
    (planning |> member "resetStep" |> to_string)

(* 8. Query.goals returns GoalsSnapshot with linked tasks, summary, and lazy activity. *)
let test_goals_snapshot_and_linked_tasks () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Goal links pass"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-links"
         ~title:"Linked Goal" ~measure ~procedure:"Link a task" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let task_res =
    match
      Workspace.add_task_with_result config ~goal_id:"goal-links"
        ~title:"Implement Query.goals" ~description:"GraphQL trunk 2" ~priority:1
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
  in
  let query =
    {|{
        goals {
          __typename
          ... on GoalsSnapshot {
            pendingApprovalsTotal
            rollup { activeCount }
            goals {
              goalId
              title
              linkedTaskSummary {
                total done open terminal awaitingVerification cancelled unassigned
              }
              tasks {
                taskId
                title
                priority
                lifecycle {
                  __typename
                  ... on TaskTodo { todo }
                }
              }
              pendingApprovalCount
              linkedKeeperNames
              activity {
                __typename
                ... on GoalActivityObserved {
                  source
                  lastActivityAt
                  stagnationSeconds
                }
              }
            }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let snap = exec_ok ~config query |> member "data" |> member "goals" in
  Alcotest.(check string) "typename" "GoalsSnapshot"
    (snap |> member "__typename" |> to_string);
  Alcotest.(check int) "pendingApprovalsTotal" 0
    (snap |> member "pendingApprovalsTotal" |> to_int);
  let row = snap |> member "goals" |> to_list |> List.hd in
  Alcotest.(check string) "goalId" "goal-links"
    (row |> member "goalId" |> to_string);
  let summary = row |> member "linkedTaskSummary" in
  Alcotest.(check int) "summary.total" 1 (summary |> member "total" |> to_int);
  Alcotest.(check int) "summary.open" 1 (summary |> member "open" |> to_int);
  Alcotest.(check int) "summary.unassigned" 1
    (summary |> member "unassigned" |> to_int);
  let lt = row |> member "tasks" |> to_list |> List.hd in
  Alcotest.(check string) "linked taskId" task_res.task_id
    (lt |> member "taskId" |> to_string);
  Alcotest.(check string) "linked task title" "Implement Query.goals"
    (lt |> member "title" |> to_string);
  Alcotest.(check int) "linked task priority" 1
    (lt |> member "priority" |> to_int);
  Alcotest.(check string) "linked task lifecycle typename" "TaskTodo"
    (lt |> member "lifecycle" |> member "__typename" |> to_string);
  let activity = row |> member "activity" in
  Alcotest.(check string) "activity observed" "GoalActivityObserved"
    (activity |> member "__typename" |> to_string);
  Alcotest.(check bool) "stagnationSeconds non-negative" true
    (activity |> member "stagnationSeconds" |> to_int >= 0)

(* A Goal's Keepers are the Keepers that hold its tasks: not a Keeper without
   one, and not a holder that is no Keeper. *)
let test_goal_names_the_keepers_that_hold_its_tasks () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Holders are named"))
  in
  (match
     Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
       ~id:"goal-held" ~title:"Held Goal" ~measure ~procedure:"Hold tasks" ~priority:1 ()
   with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  List.iter
    (fun keeper ->
      let meta =
        ok_or_fail "Keeper meta"
          (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String keeper) ]))
      in
      ok_or_fail "Keeper snapshot" (Masc.Keeper_meta_store.replace_snapshot config meta))
    [ "holder"; "bystander" ];
  List.iter
    (fun agent_name ->
      let task =
        match
          Workspace.add_task_with_result config ~goal_id:"goal-held"
            ~title:("Held by " ^ agent_name) ~description:"" ~priority:1
        with
        | Ok task -> task
        | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
      in
      match Workspace.claim_task_r config ~agent_name ~task_id:task.task_id () with
      | Ok _ -> ()
      | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err))
    [ "holder"; "visitor" ];
  (* Decision rows of a later time than any Task or Goal here. The bystander's
     is the newest and must not count. *)
  List.iter
    (fun (keeper, ts_unix, turn_id) ->
      let path = Masc.Keeper_types_support.keeper_decision_log_path config keeper in
      Fs_compat.mkdir_p (Filename.dirname path);
      write_raw path
        (Yojson.Safe.to_string
           (`Assoc [ ("ts_unix", `Float ts_unix); ("turn_id", `Int turn_id) ])
         ^ "\n"))
    [ ("holder", 4_102_444_800.0, 7); ("bystander", 4_133_980_800.0, 9) ];
  let open Yojson.Safe.Util in
  let read_goal () =
    exec_ok ~config
      {|{ goals { ... on GoalsSnapshot { goals {
            linkedKeeperNames linkedTaskSummary { total unassigned }
            activity { __typename ... on GoalActivityObserved {
              source lastActivityAt latestKeeperRef latestTurnRef } } } } } }|}
    |> member "data" |> member "goals" |> member "goals" |> to_list |> List.hd
  in
  let row = read_goal () in
  Alcotest.(check (list string)) "only the Keeper that holds a task" [ "holder" ]
    (row |> member "linkedKeeperNames" |> to_list |> List.map to_string);
  Alcotest.(check int) "both tasks are linked" 2
    (row |> member "linkedTaskSummary" |> member "total" |> to_int);
  Alcotest.(check string) "activity is observed" "GoalActivityObserved"
    (row |> member "activity" |> member "__typename" |> to_string);
  let activity = row |> member "activity" in
  Alcotest.(check (triple string string string))
    "the last activity is the holder's newest decision"
    ("RUNTIME", "2100-01-01T00:00:00Z", "holder")
    ( activity |> member "source" |> to_string
    , activity |> member "lastActivityAt" |> to_string
    , activity |> member "latestKeeperRef" |> to_string );
  Alcotest.(check int) "with the turn that decided" 7
    (activity |> member "latestTurnRef" |> to_int);
  (* A tool call's row counts too, but its [turn] is the place of the call in
     the run and not a Keeper turn. *)
  write_raw
    (Masc.Keeper_types_support.keeper_decision_log_path config "holder")
    {|{"event":"tool_exec","ts_unix":4102444860.0,"turn":2}
|};
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "a tool call is activity" "2100-01-01T00:01:00Z"
    (activity |> member "lastActivityAt" |> to_string);
  Alcotest.(check bool) "its turn is not given" true
    (activity |> member "latestTurnRef" = `Null);
  let receipts = Masc.Keeper_types_support.keeper_execution_receipt_store config "holder" in
  let ended_at = "ended_at", `String "2100-01-01T00:01:00.2509Z" in
  Dated_jsonl.append receipts (`Assoc [ended_at; "turn_count", `Int 6; "turn_count", `Int 8]);
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "the receipt keeps its own timestamp"
    "2100-01-01T00:01:00.2509Z" (activity |> member "lastActivityAt" |> to_string);
  Alcotest.(check bool) "an ambiguous receipt cannot name a turn" true
    (activity |> member "latestTurnRef" = `Null);
  write_raw
    (Masc.Keeper_types_support.keeper_decision_log_path config "holder")
    {|{"event":"turn","ts_unix":4102444860.251,"turn_id":10}
{"event":"tool_exec","ts_unix":1e18}
|};
  let activity = read_goal () |> member "activity" in
  Alcotest.(check int) "the later fraction wins over the receipt" 10
    (activity |> member "latestTurnRef" |> to_int);
  Alcotest.(check string) "the displayed time comes from the winning turn"
    "2100-01-01T00:01:00.251Z" (activity |> member "lastActivityAt" |> to_string);
  let later = "ended_at", `String "2100-01-02T00:00:00Z" in
  Dated_jsonl.append receipts (`Assoc [later; later; "turn_count", `Int 12]);
  let activity = read_goal () |> member "activity" in
  Alcotest.(check int) "a repeated receipt timestamp is not evidence" 10
    (activity |> member "latestTurnRef" |> to_int)

(* 9. Corrupt primary goal_task_links.json yields GoalTaskLinksUnavailable while
      still returning core Goal rows in the same single GraphQL response. *)
let test_goals_task_links_unavailable_preserves_goals () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Stay readable"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-core"
         ~title:"Core Goal" ~measure ~procedure:"Keep reading" ~priority:2 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let links_path = Workspace_goal_index.goal_task_links_path config in
  Fs_compat.mkdir_p (Filename.dirname links_path);
  write_raw links_path "{corrupt-links";
  let query =
    {|{
        goals {
          __typename
          ... on GoalTaskLinksUnavailable {
            detail
            goals { goalId title phase { kind } }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let body = exec_ok ~config query |> member "data" |> member "goals" in
  Alcotest.(check string) "typename" "GoalTaskLinksUnavailable"
    (body |> member "__typename" |> to_string);
  Alcotest.(check bool) "non-empty detail" true
    (String.length (body |> member "detail" |> to_string) > 0);
  let rows = body |> member "goals" |> to_list in
  Alcotest.(check int) "core goal preserved" 1 (List.length rows);
  Alcotest.(check string) "core goalId" "goal-core"
    (List.hd rows |> member "goalId" |> to_string)

(* 10. Corrupt goals.json returns GoalStoreUnavailable on Query.goals. *)
let test_goals_store_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let path = Goal_store.goals_path config in
  write_raw path "{not-json";
  let open Yojson.Safe.Util in
  let body =
    exec_ok ~config
      "{ goals { __typename ... on GoalStoreUnavailable { reason resetStep } } }"
    |> member "data" |> member "goals"
  in
  Alcotest.(check string) "typename" "GoalStoreUnavailable"
    (body |> member "__typename" |> to_string);
  Alcotest.(check string) "reason" "NOT_JSON"
    (body |> member "reason" |> to_string)

let record_goal_measurement config (goal : Goal_store.goal) ~evidence =
  match
    Goal_measurement.record config ~goal_id:goal.id
      ~criterion_revision:goal.criterion_revision ~observed_value:"3" ~evidence
      ~actor:(Goal_event_row.Keeper "keeper-a")
  with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Goal_measurement.error_to_string err)

(* goalId -> Goal.measurement, read in one request that must carry no errors. *)
let goal_measurements config =
  let open Yojson.Safe.Util in
  let body =
    exec_ok ~config
      {|{
          goals {
            __typename
            ... on GoalsSnapshot {
              goals {
                goalId
                measurement {
                  __typename
                  ... on GoalMeasurementReported {
                    measurementId
                    criterionRevision
                    observedValue
                    actor
                    recordedAt
                    evidence {
                      __typename
                      ... on EvidenceArtifact { reference path }
                      ... on EvidenceNote { reference text }
                      ... on EvidenceBoardPost { reference postId }
                      ... on EvidenceTask { reference taskId }
                    }
                  }
                  ... on GoalMeasurementNotRecorded { criterionRevision }
                  ... on GoalMeasurementUnavailable { reason detail }
                }
              }
            }
          }
        }|}
  in
  Alcotest.(check string) "no GraphQL errors" "null"
    (body |> member "errors" |> Yojson.Safe.to_string);
  let goals = body |> member "data" |> member "goals" in
  Alcotest.(check string) "goals typename" "GoalsSnapshot"
    (goals |> member "__typename" |> to_string);
  goals |> member "goals" |> to_list
  |> List.map (fun row ->
         (row |> member "goalId" |> to_string, row |> member "measurement"))

let measurement_of rows goal_id =
  match List.assoc_opt goal_id rows with
  | Some measurement -> measurement
  | None -> Alcotest.failf "Goal %s is not in the snapshot" goal_id

let test_goal_measurement_evidence_forms () =
  with_workspace @@ fun ~base_path:_ ~config ->
  (* Goal id, stored evidence, union member, member field, field value. *)
  let cases =
    [ ("goal-artifact", "artifact:reports/rows.txt", "EvidenceArtifact", "path",
       "reports/rows.txt")
    ; ("goal-note", "note:counted by hand", "EvidenceNote", "text",
       "counted by hand")
    ; ("goal-board", "board:post-17", "EvidenceBoardPost", "postId", "post-17")
    ; ("goal-task", "task:task-7", "EvidenceTask", "taskId", "task-7")
    ]
  in
  let revisions =
    List.map
      (fun (goal_id, evidence, _, _, _) ->
        let goal = measurement_goal config ~id:goal_id ~condition:goal_id in
        record_goal_measurement config goal ~evidence;
        (goal_id, goal.criterion_revision))
      cases
  in
  let rows = goal_measurements config in
  let open Yojson.Safe.Util in
  List.iter
    (fun (goal_id, reference, member_name, field, value) ->
      let measurement = measurement_of rows goal_id in
      let check label expected json =
        Alcotest.(check string) (goal_id ^ " " ^ label) expected (to_string json)
      in
      check "reported" "GoalMeasurementReported" (member "__typename" measurement);
      check "criterionRevision" (List.assoc goal_id revisions)
        (member "criterionRevision" measurement);
      check "observedValue" "3" (member "observedValue" measurement);
      check "actor" "keeper-a" (member "actor" measurement);
      Alcotest.(check bool) (goal_id ^ " measurementId") true
        (to_string (member "measurementId" measurement) <> "");
      Alcotest.(check bool) (goal_id ^ " recordedAt") true
        (to_string (member "recordedAt" measurement) <> "");
      let evidence = member "evidence" measurement in
      check "member" member_name (member "__typename" evidence);
      check "reference" reference (member "reference" evidence);
      check field value (member field evidence))
    cases

let test_goal_measurement_of_an_earlier_criterion_is_not_recorded () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let goal =
    measurement_goal config ~id:"goal-revised" ~condition:"Rows are counted"
  in
  record_goal_measurement config goal ~evidence:"note:first count";
  let revised =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:goal.id
        ~measure:
          (Goal_measure.done_when
             ~condition:
               (ok_or_fail "cond"
                  (Goal_measure.make_label "Rows are counted twice")))
        ()
    with
    | Ok (goal, _, _) -> goal
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  Alcotest.(check bool) "the criterion revision moved" false
    (String.equal goal.criterion_revision revised.criterion_revision);
  (match Goal_measurement.load config with
   | Ok [ row ] ->
       Alcotest.(check string) "the stored row keeps the earlier revision"
         goal.criterion_revision row.Goal_measurement.criterion_revision
   | Ok rows -> Alcotest.failf "expected one stored row, got %d" (List.length rows)
   | Error reason -> Alcotest.fail reason);
  let open Yojson.Safe.Util in
  let measurement = measurement_of (goal_measurements config) goal.id in
  Alcotest.(check string) "typename" "GoalMeasurementNotRecorded"
    (measurement |> member "__typename" |> to_string);
  Alcotest.(check string) "names the current revision"
    revised.criterion_revision
    (measurement |> member "criterionRevision" |> to_string)

(* The store refuses a row whose evidence has no readable form, so such a row
   makes the whole store unreadable. *)
let test_goal_measurement_unreadable_store () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let goal =
    measurement_goal config ~id:"goal-unread" ~condition:"Rows are counted"
  in
  let contains_substr ~needle haystack =
    let nlen = String.length needle in
    let hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    nlen = 0 || loop 0
  in
  let open Yojson.Safe.Util in
  let unavailable label expected_reason =
    let measurement = measurement_of (goal_measurements config) goal.id in
    Alcotest.(check string) (label ^ " typename") "GoalMeasurementUnavailable"
      (measurement |> member "__typename" |> to_string);
    Alcotest.(check string) (label ^ " reason kind") expected_reason
      (measurement |> member "reason" |> to_string);
    measurement |> member "detail" |> to_string
  in
  write_raw (Goal_measurement.path config) "not JSON";
  Alcotest.(check bool) "not JSON names the parse failure" true
    (contains_substr ~needle:"invalid JSON" (unavailable "not JSON" "SOURCE_UNAVAILABLE"));
  write_raw (Goal_measurement.path config)
    (Yojson.Safe.to_string
       (`Assoc
          [ ("version", `Int 1)
          ; ( "measurements",
              `List
                [ `Assoc
                    [ ("id", `String "m-1")
                    ; ("goal_id", `String goal.id)
                    ; ("criterion_revision", `String goal.criterion_revision)
                    ; ("observed_value", `String "3")
                    ; ("evidence", `String "counted by hand")
                    ; ("actor", `String "keeper-a")
                    ; ("recorded_at", `String "2026-12-08T00:00:00Z")
                    ]
                ] )
          ]));
  Alcotest.(check bool) "unresolvable evidence names the accepted forms" true
    (contains_substr ~needle:"evidence must be one of"
       (unavailable "unresolvable evidence" "SOURCE_UNAVAILABLE"))

(* 12. Query.keeperGroups normalizes and sorts groups (null last), preserves
       literal names like "General"/"ungrouped", includes declarations missing
       instructions, retains unreadable names in configuredKeeperNames, and
       reflects deletion immediately. *)
let test_keeper_groups_snapshot_semantics () =
  with_workspace @@ fun ~base_path ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let query =
    "{ keeperGroups { __typename ... on KeeperGroupsSnapshot { groups { name keepers } configuredKeeperNames } } }"
  in
  let open Yojson.Safe.Util in
  let read_snapshot () =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "keeperGroups"
  in
  let decode_groups snap =
    snap |> member "groups" |> to_list
    |> List.map (fun row ->
           ( row |> member "name" |> to_string_option
           , row |> member "keepers" |> to_list |> List.map to_string ))
  in
  let decode_names snap =
    snap |> member "configuredKeeperNames" |> to_list |> List.map to_string
  in
  let empty = read_snapshot () in
  Alcotest.(check (list (pair (option string) (list string))))
    "empty groups" [] (decode_groups empty);
  Alcotest.(check (list string))
    "empty configuredKeeperNames" [] (decode_names empty);
  let write_keeper file content =
    write_raw (Filename.concat keepers_dir file) content
  in
  write_keeper "keeper-z.toml"
    "[keeper]\nname = \"keeper-z\"\ngroup = \"  zeta  \"\ninstructions = \"hi\"\n";
  write_keeper "keeper-a2.toml"
    "[keeper]\nname = \"keeper-a2\"\ngroup = \"alpha\"\ninstructions = \"hi\"\n";
  write_keeper "keeper-a1.toml"
    "[keeper]\nname = \"keeper-a1\"\ngroup = \"alpha\"\n";
  write_keeper "keeper-general.toml"
    "[keeper]\nname = \"keeper-general\"\ngroup = \"General\"\n";
  write_keeper "keeper-explicit.toml"
    "[keeper]\nname = \"keeper-explicit\"\ngroup = \"ungrouped\"\n";
  write_keeper "keeper-blank.toml"
    "[keeper]\nname = \"keeper-blank\"\ngroup = \"   \"\n";
  write_keeper "keeper-none.toml"
    "[keeper]\nname = \"keeper-none\"\n";
  write_keeper "unreadable.toml" "[keeper\n";
  let populated = read_snapshot () in
  Alcotest.(check (list (pair (option string) (list string))))
    "sorted named groups with explicit null group last"
    [ (Some "General", [ "keeper-general" ])
    ; (Some "alpha", [ "keeper-a1"; "keeper-a2" ])
    ; (Some "ungrouped", [ "keeper-explicit" ])
    ; (Some "zeta", [ "keeper-z" ])
    ; (None, [ "keeper-blank"; "keeper-none" ])
    ]
    (decode_groups populated);
  Alcotest.(check (list string))
    "configuredKeeperNames retains unreadable declaration"
    [ "keeper-a1"
    ; "keeper-a2"
    ; "keeper-blank"
    ; "keeper-explicit"
    ; "keeper-general"
    ; "keeper-none"
    ; "keeper-z"
    ; "unreadable"
    ]
    (decode_names populated);
  Unix.unlink (Filename.concat keepers_dir "keeper-z.toml");
  let after_delete = read_snapshot () in
  Alcotest.(check bool)
    "deleted keeper group disappears immediately" false
    (List.exists
       (fun (name, _) -> Option.equal String.equal name (Some "zeta"))
       (decode_groups after_delete));
  Alcotest.(check bool)
    "deleted keeper name disappears immediately" false
    (List.mem "keeper-z" (decode_names after_delete))

(* 14. Query.verificationRuns resolves running & completed runs and renders all
       Tool_result.disposition and infrastructure_stage enum values as non-null
       uppercase strings (catching graphql 0.14.0 physical-equality traps). *)
let test_verification_runs_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Vrr = Masc.Verification_run_registry in
  let reg = Vrr.global () in
  let make_tool name disposition : Vrr.tool_observation =
    {
      tool_name = name;
      input = `Assoc [ ("arg", `String name) ];
      disposition;
      output_excerpt = "ok-" ^ name;
      output_truncated = false;
      duration_ms = 12.5;
      finished_at = 1700000010.0;
    }
  in
  Vrr.register_running reg ~verification_id:"gql-vr-running"
    ~task_id:"task-r" ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700000001.0;
  Vrr.register_running reg ~verification_id:"gql-vr-infra-prep"
    ~task_id:"task-p" ~producer:"keeper-b" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-2" ~started_at:1700000002.0;
  Vrr.mark_completed reg ~verification_id:"gql-vr-infra-prep"
    ~outcome:
      (Vrr.Infrastructure_unavailable
         { stage = Vrr.Review_preparation; detail = "prep down" })
    ~tools:
      [ make_tool "t-completed" (Tool_result.Completed ())
      ; make_tool "t-deferred" (Tool_result.Deferred ())
      ; make_tool "t-failed" (Tool_result.Failed ())
      ]
    ~evaluator_runtime:"codex:gpt-5" ~elapsed_s:3.25 ();
  Vrr.register_running reg ~verification_id:"gql-vr-infra-lookup"
    ~task_id:"task-l" ~producer:"keeper-c" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-3" ~started_at:1700000003.0;
  Vrr.mark_completed reg ~verification_id:"gql-vr-infra-lookup"
    ~outcome:
      (Vrr.Infrastructure_unavailable
         { stage = Vrr.Lookup_surface; detail = "lookup down" })
    ~tools:[] ~elapsed_s:1.5 ();
  let query =
    {|{
        verificationRuns {
          __typename
          ... on VerificationRunsSnapshot {
          generatedAt
          runs {
            verificationId
            taskId
            producer
            authorityKind
            authorityActor
            startedAt
            state {
              __typename
              ... on VerificationRunRunning { running }
              ... on VerificationRunCompleted {
                evaluatorRuntime
                elapsedSeconds
                tools {
                  toolName
                  inputJson
                  disposition
                  outputExcerpt
                  outputTruncated
                  durationMs
                  finishedAt
                }
                outcome {
                  __typename
                  ... on VerificationOutcomeInfrastructureUnavailable {
                    stage
                    detail
                  }
                }
              }
            }
          }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let snap =
    exec_ok ~config ~reads_keeper:(Fun.const true) ~allow_mutations:false query
    |> member "data" |> member "verificationRuns"
  in
  Alcotest.(check bool) "generatedAt non-empty" true
    (String.length (snap |> member "generatedAt" |> to_string) > 0);
  let runs = snap |> member "runs" |> to_list in
  let find_run vid =
    match
      List.find_opt
        (fun r -> String.equal (r |> member "verificationId" |> to_string) vid)
        runs
    with
    | Some r -> r
    | None -> Alcotest.failf "missing verification run %s" vid
  in
  let running_state = find_run "gql-vr-running" |> member "state" in
  Alcotest.(check string) "running typename" "VerificationRunRunning"
    (running_state |> member "__typename" |> to_string);
  Alcotest.(check bool) "running flag" true
    (running_state |> member "running" |> to_bool);
  let prep_state = find_run "gql-vr-infra-prep" |> member "state" in
  Alcotest.(check string) "completed typename" "VerificationRunCompleted"
    (prep_state |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "evaluatorRuntime" (Some "codex:gpt-5")
    (prep_state |> member "evaluatorRuntime" |> to_string_option);
  let prep_outcome = prep_state |> member "outcome" in
  Alcotest.(check string) "stage REVIEW_PREPARATION" "REVIEW_PREPARATION"
    (prep_outcome |> member "stage" |> to_string);
  let dispositions =
    prep_state |> member "tools" |> to_list
    |> List.map (fun t -> t |> member "disposition" |> to_string)
  in
  Alcotest.(check (list string)) "all 3 tool dispositions non-null uppercase"
    [ "COMPLETED"; "DEFERRED"; "FAILED" ] dispositions;
  let first_input_json =
    prep_state |> member "tools" |> to_list |> List.hd |> member "inputJson"
    |> to_string
  in
  Alcotest.(check string) "inputJson serialized"
    {|{"arg":"t-completed"}|} first_input_json;
  let lookup_outcome =
    find_run "gql-vr-infra-lookup" |> member "state" |> member "outcome"
  in
  Alcotest.(check string) "stage LOOKUP_SURFACE" "LOOKUP_SURFACE"
    (lookup_outcome |> member "stage" |> to_string)

(* 15. Query.goalVerificationRuns returns both GoalVerificationReviewRun
       (reusing GoalCriterion, both evaluated verdict decisions) and
       GoalVerificationScanSkipped (reusing GoalStoreUnavailable). *)
let test_goal_verification_runs_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Gvrr = Masc.Goal_verification_run_registry in
  let reg = Gvrr.global () in
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Proof holds"))
  in
  let criterion =
    Goal_store.Criterion
      {
        revision = "rev-1";
        title = "Ship typed reads";
        measure;
        procedure = "Check schema";
      }
  in
  Gvrr.register_running reg ~run_id:"gql-gvr-approved" ~goal_id:"goal-1"
    ~request_id:"req-1" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-verifier" ~started_at:1700000100.0;
  Gvrr.mark_completed reg ~run_id:"gql-gvr-approved" ~outcome:Gvrr.Committed
    ~evaluated_verdict:(Some (Gvrr.Approved { reason = "evidence verified" }))
    ~tools:[] ~evaluator_runtime:"claude:sonnet" ~elapsed_s:4.0 ();
  Gvrr.register_running reg ~run_id:"gql-gvr-rejected" ~goal_id:"goal-2"
    ~request_id:"req-2" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-verifier" ~started_at:1700000101.0;
  Gvrr.mark_completed reg ~run_id:"gql-gvr-rejected"
    ~outcome:(Gvrr.Deferred { detail = "retry later" })
    ~evaluated_verdict:(Some (Gvrr.Rejected { reason = "missing proof" }))
    ~tools:[] ~elapsed_s:2.0 ();
  Gvrr.record_scan_skipped reg ~run_id:"gql-gvr-skipped"
    ~started_at:1700000102.0
    ~unavailable:
      {
        Goal_store.file = "goals.json";
        reason =
          Goal_store.Schema_rejected { field = "status"; detail = "forbidden" };
        mirror =
          Goal_store.Mirror_decodes
            { goal_count = 2; updated_at = "2026-12-07T00:00:00Z" };
        reset_step = Goal_store.Repair_field "status";
      };
  let query =
    {|{
        goalVerificationRuns {
          generatedAt
          rows {
            __typename
            ... on GoalVerificationReviewRun {
              runId
              goalId
              requestId
              reviewKind
              authorityActor
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
              state {
                __typename
                ... on GoalVerificationRunCompleted {
                  evaluatedVerdict { decision reason }
                  outcome {
                    __typename
                    ... on GoalVerificationOutcomeCommitted { committed }
                    ... on GoalVerificationOutcomeDeferred { detail }
                  }
                }
              }
            }
            ... on GoalVerificationScanSkipped {
              runId
              startedAt
              unavailable {
                reason
                field
                file
                mirror { status goalCount }
                resetStep
              }
            }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let rows =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "goalVerificationRuns" |> member "rows"
    |> to_list
  in
  let find_row rid =
    match
      List.find_opt
        (fun r -> String.equal (r |> member "runId" |> to_string) rid)
        rows
    with
    | Some r -> r
    | None -> Alcotest.failf "missing goal verification row %s" rid
  in
  let approved = find_row "gql-gvr-approved" in
  Alcotest.(check string) "review typename" "GoalVerificationReviewRun"
    (approved |> member "__typename" |> to_string);
  Alcotest.(check string) "reviewKind PROOF" "PROOF"
    (approved |> member "reviewKind" |> to_string);
  Alcotest.(check string) "criterion title" "Ship typed reads"
    (approved |> member "criterion" |> member "title" |> to_string);
  Alcotest.(check string) "verdict APPROVED" "APPROVED"
    (approved |> member "state" |> member "evaluatedVerdict"
     |> member "decision" |> to_string);
  Alcotest.(check bool) "committed flag" true
    (approved |> member "state" |> member "outcome" |> member "committed"
     |> to_bool);
  let rejected = find_row "gql-gvr-rejected" in
  Alcotest.(check string) "verdict REJECTED" "REJECTED"
    (rejected |> member "state" |> member "evaluatedVerdict"
     |> member "decision" |> to_string);
  Alcotest.(check string) "deferred detail" "retry later"
    (rejected |> member "state" |> member "outcome" |> member "detail"
     |> to_string);
  let skipped = find_row "gql-gvr-skipped" in
  Alcotest.(check string) "skipped typename" "GoalVerificationScanSkipped"
    (skipped |> member "__typename" |> to_string);
  Alcotest.(check string) "unavailable reason" "SCHEMA_REJECTED"
    (skipped |> member "unavailable" |> member "reason" |> to_string);
  Alcotest.(check (option string)) "unavailable field" (Some "status")
    (skipped |> member "unavailable" |> member "field" |> to_string_option);
  Alcotest.(check string) "unavailable mirror status" "MIRROR_DECODES"
    (skipped |> member "unavailable" |> member "mirror" |> member "status"
     |> to_string);
  Alcotest.(check (option int)) "unavailable mirror goalCount" (Some 2)
    (skipped |> member "unavailable" |> member "mirror" |> member "goalCount"
     |> to_int_option)

(* 16. What the verifier asked a tool and what the tool answered quote the
       files it read: for a Task the producer's, for a Goal any Keeper's. *)
let test_verifier_tool_words_go_to_their_readers () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Vrr = Masc.Verification_run_registry in
  let module Gvrr = Masc.Goal_verification_run_registry in
  let asked page = "notes/" ^ page ^ ".md" in
  let answered page = "the page says " ^ page in
  let read page : Vrr.tool_observation =
    {
      tool_name = "tool_read_file";
      input = `Assoc [ ("path", `String (asked page)) ];
      disposition = Tool_result.Completed ();
      output_excerpt = answered page;
      output_truncated = false;
      duration_ms = 12.5;
      finished_at = 1700000010.0;
    }
  in
  let task_page = "heron-at-four" in
  let goal_page = "osprey-at-nine" in
  let producer = "keeper-heron" in
  Vrr.register_running (Vrr.global ()) ~verification_id:"gql-vr-words"
    ~task_id:"task-words" ~producer ~authority_kind:Vrr.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700000001.0;
  Vrr.mark_completed (Vrr.global ()) ~verification_id:"gql-vr-words"
    ~outcome:(Vrr.Approved { reason = "" }) ~tools:[ read task_page ]
    ~elapsed_s:1.0 ();
  Gvrr.register_running (Gvrr.global ()) ~run_id:"gql-gvr-words"
    ~goal_id:"goal-words" ~request_id:"req-words"
    ~criterion:
      (Goal_store.Criterion
         {
           revision = "rev-words";
           title = "Read the page";
           measure =
             Goal_measure.done_when
               ~condition:(ok_or_fail "cond" (Goal_measure.make_label "It reads"));
           procedure = "Open the page";
         })
    ~review_kind:Gvrr.Proof ~authority_actor:"goal-verifier"
    ~started_at:1700000100.0;
  Gvrr.mark_completed (Gvrr.global ()) ~run_id:"gql-gvr-words"
    ~outcome:Gvrr.Committed
    ~evaluated_verdict:(Some (Gvrr.Approved { reason = "" }))
    ~tools:[ read goal_page ] ~elapsed_s:1.0 ();
  let query =
    {|{
        verificationRuns {
          ... on VerificationRunsSnapshot {
            runs {
              verificationId
              state {
                ... on VerificationRunCompleted {
                  tools { toolName inputJson disposition outputExcerpt }
                }
              }
            }
          }
        }
        goalVerificationRuns {
          rows {
            ... on GoalVerificationReviewRun {
              runId
              state {
                ... on GoalVerificationRunCompleted {
                  tools { toolName inputJson disposition outputExcerpt }
                }
              }
            }
          }
        }
      }|}
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let read_as caller reads_keeper =
    exec_ok ~config ~caller ~reads_keeper ~allow_mutations:false query
  in
  List.iter
    (fun (reader, caller, reads_keeper, of_task, of_goal) ->
      let answer = Yojson.Safe.to_string (read_as caller reads_keeper) in
      let shown page =
        List.map
          (String_util.contains_substring answer)
          [ asked page; answered page ]
      in
      Alcotest.(check (list bool)) (reader ^ ", the Task's run")
        [ of_task; of_task ] (shown task_page);
      Alcotest.(check (list bool)) (reader ^ ", the Goal's run")
        [ of_goal; of_goal ] (shown goal_page))
    [ ("a Member who may not read the producer", worker, Fun.const false, false, false)
    ; ("a Member who may read the producer", worker, String.equal producer, true, false)
    ; ("a Member who may read every Keeper", worker, Fun.const true, true, false)
    ; ("an Admin who may not read the producer", admin, Fun.const false, false, true)
    ];
  let open Yojson.Safe.Util in
  let data = read_as worker (Fun.const false) |> member "data" in
  let row_named key id rows =
    List.find (fun row -> row |> member key |> to_string_option = Some id) rows
  in
  List.iter
    (fun (run, state) ->
      let call = state |> member "tools" |> to_list |> List.hd in
      Alcotest.(check (list (option string)))
        (run ^ " still shows that the verifier made the call")
        [ Some "tool_read_file"; Some "COMPLETED"; None; None ]
        (List.map
           (fun field -> call |> member field |> to_string_option)
           [ "toolName"; "disposition"; "inputJson"; "outputExcerpt" ]))
    [ ( "the Task's run"
      , data |> member "verificationRuns" |> member "runs" |> to_list
        |> row_named "verificationId" "gql-vr-words" |> member "state" )
    ; ( "the Goal's run"
      , data |> member "goalVerificationRuns" |> member "rows" |> to_list
        |> row_named "runId" "gql-gvr-words" |> member "state" )
    ]

let test_verification_summary_query () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.verificationSummary as CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "verificationSummary"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let summary =
    exec_ok ~config ~caller:worker
      "{ verificationSummary { __typename ... on VerificationSummary { total \
       unreadable { path detail } fdObservation { processExhaustionTotal \
       lastExhaustionAt } } } }"
    |> member "data" |> member "verificationSummary"
  in
  Alcotest.(check string)
    "a signed-in reader gets the summary member" "VerificationSummary"
    (summary |> member "__typename" |> to_string);
  Alcotest.(check int)
    "a fresh store holds no request" 0
    (summary |> member "total" |> to_int);
  Alcotest.(check int)
    "and no unreadable file" 0
    (summary |> member "unreadable" |> to_list |> List.length);
  Alcotest.(check bool)
    "the fd observation counts are non-negative" true
    (summary |> member "fdObservation" |> member "processExhaustionTotal"
     |> to_int >= 0);
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player }
  in
  let denied =
    exec_ok ~config ~caller:player "{ verificationSummary { __typename } }"
  in
  Alcotest.(check bool)
    "a Player is refused" true
    (List.length (denied |> member "errors" |> to_list) >= 1)

let test_verification_requests_task_id_filter () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let output task_title =
    `Assoc
      [ ("required_artifacts", `List [])
      ; ("submitted_evidence", `List [])
      ; ("task_title", `String task_title)
      ]
  in
  ignore
    (ok_or_fail "create ver-alpha"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:(output "Alpha task") ~criteria:[ "alpha green" ]
          ~worker:"keeper-a" ~request_id:"ver-alpha" ()));
  ignore
    (ok_or_fail "create ver-beta"
       (Masc.Verification.create_request ~base_path ~task_id:"task-beta"
          ~output:(output "Beta task") ~criteria:[ "beta green" ]
          ~worker:"keeper-b" ~request_id:"ver-beta" ()));
  let request_ids_of json =
    Alcotest.(check int) "no GraphQL errors" 0
      (match json |> member "errors" with
       | `Null -> 0
       | e -> List.length (to_list e));
    json |> member "data" |> member "verificationRequests"
    |> member "requests" |> to_list
    |> List.map (fun r ->
           ( r |> member "requestId" |> to_string
           , r |> member "taskId" |> to_string ))
  in
  let inline =
    exec_ok ~config
      "{ verificationRequests(view: ALL, taskId: \"task-alpha\") { truncated \
       requests { requestId taskId } } }"
  in
  Alcotest.(check (list (pair string string)))
    "inline taskId returns only matching request"
    [ ("ver-alpha", "task-alpha") ] (request_ids_of inline);
  let var_query =
    "query Q($tid: String) { verificationRequests(view: ALL, taskId: $tid) { \
     truncated requests { requestId taskId } } }"
  in
  let trimmed =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("tid", `String "  task-beta  ") ])
      var_query
  in
  Alcotest.(check (list (pair string string)))
    "surrounding whitespace on taskId is trimmed"
    [ ("ver-beta", "task-beta") ] (request_ids_of trimmed);
  let blank =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("tid", `String "   ") ])
      var_query
  in
  Alcotest.(check (list string))
    "whitespace-only taskId acts as unfiltered"
    [ "ver-alpha"; "ver-beta" ]
    (request_ids_of blank |> List.map fst |> List.sort String.compare);
  let missing =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("tid", `String "task-missing") ])
      var_query
  in
  Alcotest.(check (list (pair string string)))
    "unknown taskId returns empty page" [] (request_ids_of missing)

(* Every caller of the whole store shares its scan. The request's own fiber
   makes that read, once, and one pool job gives the answer: a job that waited
   for the scan would keep its worker from it. *)
let test_verification_requests_are_read_before_the_pool_job () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  ignore
    (ok_or_fail "create ver-alpha"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:
            (`Assoc
              [ ("required_artifacts", `List [ `String "plan.md" ])
              ; ("submitted_evidence", `List [])
              ; ("task_title", `String "Alpha task")
              ])
          ~criteria:[ "alpha green" ] ~worker:"keeper-a" ~request_id:"ver-alpha" ()));
  let answer view =
    exec_ok ~config
      (Printf.sprintf
         "{ verificationRequests(view: %s) { total truncated awaitingUnresolvedTotal \
          requests { requestId taskTitle requiredArtifacts review { state } } } }"
         view)
    |> Yojson.Safe.to_string
  in
  let views =
    [ ("ALL", "Verification_requests_page.read_page.(fun)")
    ; ("AWAITING", "Verification_requests_page.answer")
    ]
  in
  let expected = List.map (fun (view, _) -> answer view) views in
  with_worker env @@ fun () ->
  List.iter2
    (fun (view, read) expected ->
      let answers = pool_jobs_named "Graphql_api.execute" in
      let reads = pool_jobs_named read in
      Alcotest.(check string) (view ^ ": a worker gives the same answer") expected
        (answer view);
      Alcotest.(check int) (view ^ ": in one job") 1
        (pool_jobs_named "Graphql_api.execute" - answers);
      Alcotest.(check int) (view ^ ": read once, by the request's fiber") 1
        (pool_jobs_named read - reads))
    views expected

let test_verification_requests_total_and_required_artifacts_error () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let valid_output task_title artifacts =
    `Assoc
      [ ("required_artifacts", `List (List.map (fun s -> `String s) artifacts))
      ; ("submitted_evidence", `List [])
      ; ("task_title", `String task_title)
      ]
  in
  let malformed_artifacts_output =
    `Assoc
      [ ("required_artifacts", `Int 42)
      ; ("submitted_evidence", `List [])
      ; ("task_title", `String "Malformed artifacts task")
      ]
  in
  ignore
    (ok_or_fail "create ver-a1"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:(valid_output "Alpha 1" [ "plan.md" ])
          ~criteria:[ "a1 green" ] ~worker:"keeper-a" ~request_id:"ver-a1" ()));
  ignore
    (ok_or_fail "create ver-a2"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:(valid_output "Alpha 2" [ "plan.md" ])
          ~criteria:[ "a2 green" ] ~worker:"keeper-a" ~request_id:"ver-a2" ()));
  ignore
    (ok_or_fail "create ver-b1"
       (Masc.Verification.create_request ~base_path ~task_id:"task-beta"
          ~output:malformed_artifacts_output
          ~criteria:[ "b1 green" ] ~worker:"keeper-b" ~request_id:"ver-b1" ()));
  let run_page query =
    let json = exec_ok ~config query in
    Alcotest.(check int) "no GraphQL errors" 0
      (match json |> member "errors" with
       | `Null -> 0
       | e -> List.length (to_list e));
    json |> member "data" |> member "verificationRequests"
  in
  let unfiltered_page =
    run_page
      "{ verificationRequests(view: ALL, limit: 2) { total truncated requests { requestId } } }"
  in
  Alcotest.(check int) "unfiltered total counts all 3 requests" 3
    (unfiltered_page |> member "total" |> to_int);
  Alcotest.(check bool) "unfiltered limit=2 is truncated" true
    (unfiltered_page |> member "truncated" |> to_bool);
  Alcotest.(check int) "unfiltered limit=2 returns 2 rows" 2
    (unfiltered_page |> member "requests" |> to_list |> List.length);
  let alpha_first_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-alpha\", limit: 1) { \
       total truncated requests { requestId requiredArtifacts \
       requiredArtifactsError submittedEvidenceError evidenceProjectionError } } }"
  in
  Alcotest.(check int) "task-alpha total counts both matching requests" 2
    (alpha_first_page |> member "total" |> to_int);
  Alcotest.(check bool) "task-alpha limit=1 is truncated" true
    (alpha_first_page |> member "truncated" |> to_bool);
  (match alpha_first_page |> member "requests" |> to_list with
   | [ row ] ->
       Alcotest.(check (list string)) "valid request preserves requiredArtifacts"
         [ "plan.md" ]
         (row |> member "requiredArtifacts" |> to_list |> List.map to_string);
       Alcotest.(check (option string)) "valid request has null requiredArtifactsError"
         None (row |> member "requiredArtifactsError" |> to_string_option);
       Alcotest.(check (option string)) "valid request has null submittedEvidenceError"
         None (row |> member "submittedEvidenceError" |> to_string_option);
       Alcotest.(check (option string)) "valid request has null evidenceProjectionError"
         None (row |> member "evidenceProjectionError" |> to_string_option)
   | rows ->
       Alcotest.failf "expected 1 task-alpha row, got %d" (List.length rows));
  let alpha_second_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-alpha\", limit: 1, offset: 1) { \
       total truncated requests { requestId } } }"
  in
  Alcotest.(check int) "task-alpha offset=1 keeps total=2" 2
    (alpha_second_page |> member "total" |> to_int);
  Alcotest.(check bool) "task-alpha offset=1 limit=1 is not truncated" false
    (alpha_second_page |> member "truncated" |> to_bool);
  let beta_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-beta\") { \
       total truncated requests { requestId requiredArtifacts \
       requiredArtifactsError submittedEvidenceError evidenceProjectionError } } }"
  in
  Alcotest.(check int) "task-beta total is 1" 1
    (beta_page |> member "total" |> to_int);
  Alcotest.(check bool) "task-beta is not truncated" false
    (beta_page |> member "truncated" |> to_bool);
  (match beta_page |> member "requests" |> to_list with
   | [ row ] ->
       Alcotest.(check (list string)) "malformed required_artifacts projects empty list"
         [] (row |> member "requiredArtifacts" |> to_list |> List.map to_string);
       let expected_err =
         Some
           "malformed current-schema field \"required_artifacts\": expected an array of strings"
       in
       Alcotest.(check (option string)) "requiredArtifactsError surfaces malformed field"
         expected_err
         (row |> member "requiredArtifactsError" |> to_string_option);
       Alcotest.(check (option string)) "submittedEvidenceError remains null"
         None (row |> member "submittedEvidenceError" |> to_string_option);
       Alcotest.(check (option string)) "evidenceProjectionError matches aggregate"
         expected_err
         (row |> member "evidenceProjectionError" |> to_string_option)
   | rows ->
       Alcotest.failf "expected 1 task-beta row, got %d" (List.length rows));
  let missing_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-missing\") { \
       total truncated requests { requestId } } }"
  in
  Alcotest.(check int) "missing taskId has total=0" 0
    (missing_page |> member "total" |> to_int);
  Alcotest.(check bool) "missing taskId is not truncated" false
    (missing_page |> member "truncated" |> to_bool)

let test_keeper_groups_ssot () =
  let pairs_of groups =
    List.map
      (fun (g : Masc.Keeper_types_profile.keeper_group) ->
        (g.group_name, g.keepers))
      groups
  in
  Alcotest.(check (list (pair (option string) (list string))))
    "empty keeper list yields empty groups" []
    (pairs_of (Masc.Keeper_types_profile.group_keepers []));
  let grouped =
    Masc.Keeper_types_profile.group_keepers
      [ ("zoe", None)
      ; ("bob", Some "  beta ")
      ; ("amy", Some "")
      ; ("dan", Some "alpha")
      ; ("cal", Some "alpha")
      ; ("cal", Some "  alpha  ")
      ]
  in
  Alcotest.(check (list (pair (option string) (list string))))
    "named groups sort ascending, None last, members sorted with duplicates kept"
    [ (Some "alpha", [ "cal"; "cal"; "dan" ])
    ; (Some "beta", [ "bob" ])
    ; (None, [ "amy"; "zoe" ])
    ]
    (pairs_of grouped)

let suites =
  let open Alcotest in
  [ ( "planning"
    , [ test_case "snapshot measures, paused resumePhase, cache, node round-trip"
            `Quick test_planning_snapshot_and_node_roundtrip
      ; test_case "corrupt goals.json returns GoalStoreUnavailable" `Quick
            test_goal_store_unavailable_union
      ] )
  ; ( "goals"
    , [ test_case "snapshot linked tasks, summary, and lazy activity" `Quick
            test_goals_snapshot_and_linked_tasks
      ; test_case "a Goal names the Keepers that hold its tasks" `Quick
            test_goal_names_the_keepers_that_hold_its_tasks
      ; test_case "corrupt task links returns GoalTaskLinksUnavailable with core goals"
            `Quick test_goals_task_links_unavailable_preserves_goals
      ; test_case "corrupt goals.json returns GoalStoreUnavailable on Query.goals"
            `Quick test_goals_store_unavailable
      ] )
  ; ( "goalMeasurement"
    , [ test_case "each evidence reference form reads as its own union member"
            `Quick test_goal_measurement_evidence_forms
      ; test_case "a measurement of an earlier criterion reads as not recorded"
            `Quick test_goal_measurement_of_an_earlier_criterion_is_not_recorded
      ; test_case "an unreadable store, also one with unresolvable evidence, reads as unavailable"
            `Quick test_goal_measurement_unreadable_store
      ] )
  ; ( "keeperGroups"
    , [ test_case "grouping, trimming, null-last ordering, unreadable retention, delete visibility"
            `Quick test_keeper_groups_snapshot_semantics
      ; test_case "Keeper_types_profile.group_keepers SSOT"
            `Quick test_keeper_groups_ssot
      ] )
  ; ( "verificationRuns"
    , [ test_case "running/completed runs and tool/stage enum serialization"
            `Quick test_verification_runs_query
      ; test_case "goal review runs, evaluated verdict enums, and scan_skipped"
            `Quick test_goal_verification_runs_query
      ; test_case "a verifier's tool calls quote a Keeper only to who may read it"
            `Quick test_verifier_tool_words_go_to_their_readers
      ] )
  ; ( "verificationSummary"
    , [ test_case "counts the request store, refuses a Player"
            `Quick test_verification_summary_query
      ; test_case "verificationRequests filters by taskId with trim and blank fallback"
            `Quick test_verification_requests_task_id_filter
      ; test_case "verificationRequests exposes total across pages and requiredArtifactsError"
            `Quick test_verification_requests_total_and_required_artifacts_error
      ; test_case "verificationRequests is read before its pool job"
            `Quick test_verification_requests_are_read_before_the_pool_job
      ] )
  ]
