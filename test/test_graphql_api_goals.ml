open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions
module Graphql_planning = Masc.Graphql_planning

module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

(* 3. planning returns PlanningSnapshot (3 measure shapes, Paused resumePhase,
      taskBacklog, criterionReview, verification, the Goals in one phase) + node(id:) round-trip. *)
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
                ... on GoalVerificationRecord { completion { __typename } }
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
  let backlog = planning |> member "taskBacklog" in
  Alcotest.(check int) "task todo" 1 (backlog |> member "todo" |> to_int);
  let goals = planning |> member "goals" |> to_list in
  Alcotest.(check int) "goal count" 3 (List.length goals);
  let paused =
    exec_ok ~config
      "{ planning { ... on PlanningSnapshot { goals(phase: PAUSED) { goalId } } } }"
    |> member "data" |> member "planning" |> member "goals" |> to_list
    |> List.map (fun goal -> goal |> member "goalId" |> to_string)
  in
  Alcotest.(check (list string)) "goals in one phase" [ "goal-qty" ] paused;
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
            goals {
              goalId
              title
              linkedTaskSummary { ... on GoalLinkedTasksCounted { total done awaitingVerification keeperNames } }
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
  Alcotest.(check (list string)) "no Keeper on the Todo" []
    (summary |> member "keeperNames" |> to_list |> List.map to_string);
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
            linkedKeeperNames linkedTaskSummary { ... on GoalLinkedTasksCounted { total } }
            activity { __typename ... on GoalActivityObserved {
              source lastActivityAt } } } } } }|}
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
  Alcotest.(check (pair string string))
    "the last activity is the holder's newest decision"
    ("RUNTIME", "2100-01-01T00:00:00Z")
    ( activity |> member "source" |> to_string
    , activity |> member "lastActivityAt" |> to_string );
  (* A tool call's row counts too. *)
  write_raw
    (Masc.Keeper_types_support.keeper_decision_log_path config "holder")
    {|{"event":"tool_exec","ts_unix":4102444860.0,"turn":2}
|};
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "a tool call is activity" "2100-01-01T00:01:00Z"
    (activity |> member "lastActivityAt" |> to_string);
  let receipts = Masc.Keeper_types_support.keeper_execution_receipt_store config "holder" in
  Dated_jsonl.append receipts
    (`Assoc [ ("ended_at", `String "2100-01-01T00:01:00.2509Z") ]);
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "the receipt keeps its own timestamp"
    "2100-01-01T00:01:00.2509Z" (activity |> member "lastActivityAt" |> to_string);
  write_raw
    (Masc.Keeper_types_support.keeper_decision_log_path config "holder")
    {|{"event":"turn","ts_unix":4102444860.251,"turn_id":10}
{"event":"tool_exec","ts_unix":1e18}
|};
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "the later fraction wins over the receipt"
    "2100-01-01T00:01:00.251Z" (activity |> member "lastActivityAt" |> to_string);
  let later = "ended_at", `String "2100-01-02T00:00:00Z" in
  Dated_jsonl.append receipts (`Assoc [ later; later ]);
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "a repeated receipt timestamp is not evidence"
    "2100-01-01T00:01:00.251Z" (activity |> member "lastActivityAt" |> to_string)

(* The maintenance pass moves a finished Task to the archive days after it
   ended. What a Goal answers about its Tasks is the same before and after. *)
let test_archiving_a_task_changes_no_goal_answer () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let goal_id = "goal-kept" in
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Its Tasks are counted"))
  in
  (match
     Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
       ~id:goal_id ~title:"Kept Goal" ~measure ~procedure:"Count its Tasks" ~priority:1 ()
   with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let builder = "builder" in
  let meta =
    ok_or_fail "Keeper meta"
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String builder) ]))
  in
  ok_or_fail "Keeper snapshot" (Masc.Keeper_meta_store.replace_snapshot config meta);
  let add title =
    match
      Workspace.add_task_with_result config ~goal_id ~title ~description:"" ~priority:1
    with
    | Ok task -> task.task_id
    | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
  in
  let finished = add "Finished" and dropped = add "Dropped" and waiting = add "Waiting" in
  let ended = "2020-01-01T00:00:00Z" in
  (Workspace_backlog.read_backlog config).tasks
  |> List.map (fun (task : Masc_domain.task) ->
    if String.equal task.id finished then
      { task with
        created_at = ended
      ; task_status =
          Masc_domain.Done { assignee = builder; completed_at = ended; notes = None }
      }
    else if String.equal task.id dropped then
      { task with
        created_at = ended
      ; task_status =
          Masc_domain.Cancelled
            { cancelled_by = builder; cancelled_at = ended; reason = None }
      }
    else task)
  |> write_test_tasks config;
  (* The Keeper is busy with something else long after it finished the Task. *)
  let decisions = Masc.Keeper_types_support.keeper_decision_log_path config builder in
  Fs_compat.mkdir_p (Filename.dirname decisions);
  write_raw decisions {|{"ts_unix":4102444800.0,"turn_id":7}
|};
  let open Yojson.Safe.Util in
  let read_goals () =
    exec_ok ~config
      {|{ goals { __typename
            ... on GoalsSnapshot { goals {
              goalId
              linkedTaskSummary { __typename
                ... on GoalLinkedTasksCounted { total done awaitingVerification archived keeperNames }
                ... on GoalLinkedTasksUncounted { detail } }
              tasks { taskId }
              pendingApprovalCount
              linkedKeeperNames
              activity { __typename ... on GoalActivityObserved { source lastActivityAt } } } } } }|}
    |> member "data" |> member "goals" |> member "goals" |> to_list
  in
  let goal_in rows id =
    List.find (fun row -> String.equal id (row |> member "goalId" |> to_string)) rows
  in
  let read_goal () = goal_in (read_goals ()) goal_id in
  let summary row field = row |> member "linkedTaskSummary" |> member field |> to_int in
  let listed row =
    row |> member "tasks" |> to_list
    |> List.map (fun task -> task |> member "taskId" |> to_string)
    |> List.sort String.compare
  in
  let check_answers label row =
    List.iter
      (fun (field, expected) ->
        Alcotest.(check int) (label ^ ": " ^ field) expected (summary row field))
      [ ("total", 3); ("done", 1); ("awaitingVerification", 0) ];
    Alcotest.(check (list string)) (label ^ ": summary names the same performer") [ builder ]
      (row |> member "linkedTaskSummary" |> member "keeperNames" |> to_list |> List.map to_string);
    Alcotest.(check (list string)) (label ^ ": its Keepers") [ builder ]
      (row |> member "linkedKeeperNames" |> to_list |> List.map to_string)
  in
  let before = read_goal () in
  check_answers "before" before;
  Alcotest.(check int) "nothing is archived yet" 0 (summary before "archived");
  Alcotest.(check (list string)) "all are listed"
    (List.sort String.compare [ finished; dropped; waiting ]) (listed before);
  Alcotest.(check bool) "a Keeper that owes no work gives no activity" false
    (String.equal "2100-01-01T00:00:00Z"
       (before |> member "activity" |> member "lastActivityAt" |> to_string));
  ignore (Workspace.archive_terminal_tasks config ~days:1 ());
  let after = read_goal () in
  check_answers "after" after;
  Alcotest.(check int) "the two that ended are archived" 2 (summary after "archived");
  Alcotest.(check (list string)) "the backlog lists the rest" [ waiting ] (listed after);
  Alcotest.(check bool) "the activity is the same" true
    (Yojson.Safe.equal (before |> member "activity") (after |> member "activity"));
  (* A link that names no Task adds none. *)
  let links_path = Workspace_goal_index.goal_task_links_path config in
  (match Yojson.Safe.from_file links_path with
   | `Assoc fields ->
     let with_unknown = function
       | `Assoc row ->
         `Assoc
           (List.map
              (function
                | "task_ids", `List ids -> "task_ids", `List (`String "task-999" :: ids)
                | field -> field)
              row)
       | other -> other
     in
     write_raw links_path
       (Yojson.Safe.to_string
          (`Assoc
             (List.map
                (function
                  | "links", `List rows -> "links", `List (List.map with_unknown rows)
                  | field -> field)
                fields)))
   | _ -> Alcotest.fail "the link registry is not an object");
  check_answers "with a link to no Task" (read_goal ());
  (* A Task that cannot be read is not a Task that is not there: its Goal has no
     count. The Goals without it keep theirs. *)
  let in_archive = "goal-in-archive" and in_backlog = "goal-in-backlog" in
  List.iter
    (fun id ->
      match
        Goal_store.upsert_goal_with_events config
          ~actor:(Goal_event_row.Person "tester") ~id ~title:id ~measure
          ~procedure:"Count its Tasks" ~priority:1 ()
      with
      | Ok _ -> ()
      | Error err -> Alcotest.fail (Goal_store.write_error_to_string err))
    [ in_archive; in_backlog ];
  Masc_test_deps.write_goal_links config
    [ goal_id, [ finished; waiting ]; in_archive, [ dropped ]; in_backlog, [ waiting ] ];
  let check_counted label rows expected =
    Alcotest.(check (list (pair string string))) label expected
      (List.map
         (fun id ->
           ( id
           , match goal_in rows id |> member "linkedTaskSummary" |> member "total" with
             | `Int total -> string_of_int total
             | _ -> "unknown" ))
         [ goal_id; in_archive; in_backlog ])
  in
  check_counted "all are read" (read_goals ())
    [ goal_id, "2"; in_archive, "1"; in_backlog, "1" ];
  let archive_path = Workspace_utils_paths_backend.archive_path config in
  let break_row = function
    | `Assoc row when List.assoc_opt "id" row = Some (`String finished) ->
      `Assoc (("completed_at", `String "") :: List.remove_assoc "completed_at" row)
    | row -> row
  in
  (match Yojson.Safe.from_file archive_path with
   | `Assoc fields ->
     write_raw archive_path
       (Yojson.Safe.to_string
          (`Assoc
             (List.map
                (function
                  | "tasks", `List rows -> "tasks", `List (List.map break_row rows)
                  | field -> field)
                fields)))
   | _ -> Alcotest.fail "the archive is not an object");
  let one_row = read_goals () in
  check_counted "one row is not read" one_row
    [ goal_id, "unknown"; in_archive, "1"; in_backlog, "1" ];
  let broken = goal_in one_row goal_id in
  Alcotest.(check bool) "the Goal says which Task" true
    (Astring.String.is_infix ~affix:finished
       (broken |> member "linkedTaskSummary" |> member "detail" |> to_string));
  Alcotest.(check string) "its activity is not known either" "GoalActivityUnavailable"
    (broken |> member "activity" |> member "__typename" |> to_string);
  Alcotest.(check (list string)) "its Tasks in the backlog are listed" [ waiting ] (listed broken);
  Alcotest.(check int) "its approvals are counted" 0
    (broken |> member "pendingApprovalCount" |> to_int);
  write_raw archive_path "{not json";
  check_counted "the archive is not read" (read_goals ())
    [ goal_id, "unknown"; in_archive, "unknown"; in_backlog, "1" ]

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
                  ... on GoalMeasurementUnavailable { detail }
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
  let unavailable label =
    let measurement = measurement_of (goal_measurements config) goal.id in
    Alcotest.(check string) (label ^ " typename") "GoalMeasurementUnavailable"
      (measurement |> member "__typename" |> to_string);
    measurement |> member "detail" |> to_string
  in
  write_raw (Goal_measurement.path config) "not JSON";
  Alcotest.(check bool) "not JSON names the parse failure" true
    (contains_substr ~needle:"invalid JSON" (unavailable "not JSON"));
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
       (unavailable "unresolvable evidence"))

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

(* 14. A Task's review run says whether it still runs, and how it ended. *)
let test_verification_run_states () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Vrr = Masc.Verification_run_registry in
  let reg = Vrr.global () in
  let register verification_id ~started_at =
    Vrr.register_running reg ~verification_id ~task_id:"task-of-run-states"
      ~producer:"keeper-a" ~authority_kind:Vrr.System_llm_agent_kind
      ~authority_actor:"verifier-1" ~started_at
  in
  register "gql-vr-running" ~started_at:1700000001.0;
  register "gql-vr-infra" ~started_at:1700000002.0;
  Vrr.mark_completed reg ~verification_id:"gql-vr-infra"
    ~outcome:
      (Vrr.Infrastructure_unavailable
         { stage = Vrr.Review_preparation; detail = "prep down" })
    ~tools:[] ~evaluator_runtime:"codex:gpt-5" ~elapsed_s:3.25 ();
  register "gql-vr-not-reviewed" ~started_at:1700000003.0;
  Vrr.mark_completed reg ~verification_id:"gql-vr-not-reviewed"
    ~outcome:
      (Vrr.Not_reviewed
         { gate = "evaluator_unavailable"; detail = "no runtime" })
    ~tools:[] ~elapsed_s:1.5 ();
  let query =
    Printf.sprintf
      {|{
          running: node(id: %S) { ...RunState }
          infra: node(id: %S) { ...RunState }
          notReviewed: node(id: %S) { ...RunState }
        }
        fragment RunState on VerificationRun {
          state {
            __typename
            ... on VerificationRunRunning { running }
            ... on VerificationRunCompleted {
              evaluatorRuntime
              outcome {
                __typename
                ... on VerificationOutcomeInfrastructureUnavailable { detail }
                ... on VerificationOutcomeNotReviewed { gate detail }
              }
            }
          }
        }|}
      Graphql_node_ref.(encode (Verification_run "gql-vr-running"))
      Graphql_node_ref.(encode (Verification_run "gql-vr-infra"))
      Graphql_node_ref.(encode (Verification_run "gql-vr-not-reviewed"))
  in
  let open Yojson.Safe.Util in
  let data = exec_ok ~config ~allow_mutations:false query |> member "data" in
  let state alias = data |> member alias |> member "state" in
  Alcotest.(check bool) "a running review" true
    (state "running" |> member "running" |> to_bool);
  Alcotest.(check (option string)) "the runtime that evaluated" (Some "codex:gpt-5")
    (state "infra" |> member "evaluatorRuntime" |> to_string_option);
  let outcome alias = state alias |> member "outcome" in
  Alcotest.(check (pair string string)) "a review that could not start"
    ("VerificationOutcomeInfrastructureUnavailable", "prep down")
    ( outcome "infra" |> member "__typename" |> to_string
    , outcome "infra" |> member "detail" |> to_string );
  Alcotest.(check (triple string string string)) "a review without a verdict names its gate"
    ("VerificationOutcomeNotReviewed", "EVALUATOR_UNAVAILABLE", "no runtime")
    ( outcome "notReviewed" |> member "__typename" |> to_string
    , outcome "notReviewed" |> member "gate" |> to_string
    , outcome "notReviewed" |> member "detail" |> to_string )

(* 15. A Goal's review run says how it ended and what the evaluator decided. *)
let test_goal_verification_review_run_outcomes () =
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
  let query =
    Printf.sprintf
      {|{
          approved: node(id: %S) { ...ReviewRunState }
          rejected: node(id: %S) { ...ReviewRunState }
        }
        fragment ReviewRunState on GoalVerificationReviewRun {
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
        }|}
      Graphql_node_ref.(
        encode (Goal_verification_review_run "gql-gvr-approved"))
      Graphql_node_ref.(
        encode (Goal_verification_review_run "gql-gvr-rejected"))
  in
  let open Yojson.Safe.Util in
  let data =
    exec_ok ~config ~allow_mutations:false query |> member "data"
  in
  let approved = data |> member "approved" in
  Alcotest.(check string) "verdict APPROVED" "APPROVED"
    (approved |> member "state" |> member "evaluatedVerdict"
     |> member "decision" |> to_string);
  Alcotest.(check bool) "committed flag" true
    (approved |> member "state" |> member "outcome" |> member "committed"
     |> to_bool);
  let rejected = data |> member "rejected" in
  Alcotest.(check string) "verdict REJECTED" "REJECTED"
    (rejected |> member "state" |> member "evaluatedVerdict"
     |> member "decision" |> to_string);
  Alcotest.(check string) "deferred detail" "retry later"
    (rejected |> member "state" |> member "outcome" |> member "detail"
     |> to_string)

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
      ; test_case "archiving a Task changes no answer of its Goal" `Quick
            test_archiving_a_task_changes_no_goal_answer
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
    , [ test_case "a Task review run still runs, or ended with an outcome"
            `Quick test_verification_run_states
      ; test_case "a Goal review run's outcome and evaluated verdict" `Quick
            test_goal_verification_review_run_outcomes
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
