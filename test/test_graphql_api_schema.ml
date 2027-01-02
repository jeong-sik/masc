open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions
module Graphql_planning = Masc.Graphql_planning
module Graphql_harness_health = Masc.Graphql_harness_health
module Graphql_workspace_memory = Masc.Graphql_workspace_memory

module Graphql_response_cache = Masc.Graphql_response_cache
module Graphql_api = Masc.Graphql_api
module Graphql_node_ref = Masc.Graphql_node_ref

module Auth_gate = Masc.Auth_gate

let read_raw path =
  In_channel.with_open_bin path In_channel.input_all

let read_schema_file () =
  let candidates = [ "../schema.graphql"; "schema.graphql" ] in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> read_raw path
  | None -> Alcotest.fail "schema.graphql not found in test working directory"

(* 1. SDL matches checked-in schema.graphql byte-for-byte. *)
let test_sdl_matches_schema_file () =
  let expected = read_schema_file () in
  let actual = Graphql_api.sdl () in
  Alcotest.(check string) "schema.graphql byte-for-byte parity" expected actual

let test_rocq_projection () =
  with_workspace @@ fun ~base_path ~config ->
  let root = Filename.concat base_path "src" in
  Unix.mkdir root 0o700;
  let fixture_path = Filename.concat root in
  Masc_test_deps.with_process_env "MASC_LAUNCH_SOURCE_ROOT" (Some root) @@ fun () ->
  let open Yojson.Safe.Util in
  let loads = ref 0 and clocks = ref 0 in
  let note = function
    | "verification_rocq" -> incr clocks
    | "rocq_report" -> incr loads
    | _ -> ()
  in
  Graphql_response_cache.For_testing.with_memo_load_observer note @@ fun () ->
  ignore (exec_ok ~config "{ verificationRocq { generatedAt } }" : Yojson.Safe.t);
  Alcotest.(check int) "time alone avoids checkout I/O" 0 !loads;
  let read () =
    let data = exec_ok ~config
      {|{ verificationRocq {
            generatedAt status problem inputsSha256 verifiedAt suites { name listed closed }
          }
          other: verificationRocq { generatedAt status } }|}
      |> member "data" in
    let result = data |> member "verificationRocq" in
    List.iter (fun key ->
      Alcotest.(check string) ("aliases share " ^ key)
        (result |> member key |> to_string)
        (data |> member "other" |> member key |> to_string))
      ["generatedAt"; "status"];
    result
  in
  let unavailable = read () in
  Alcotest.(check int) "one clock per request across aliases" 2 !clocks;
  Alcotest.(check int) "aliases share the checkout read" 1 !loads;
  Alcotest.(check string) "missing source" "NO_REGISTRY"
    (unavailable |> member "problem" |> to_string);
  Unix.mkdir (fixture_path "proofs") 0o700;
  Fs_compat.save_file (fixture_path "proofs/suites.tsv")
    "proofs/demo\tMascDemo\tDemo.v\tdemo_laws\tlib/demo\t2\n";
  let pending = read () in
  Alcotest.(check string) "registry without result" "NOT_RUN"
    (pending |> member "status" |> to_string);
  Alcotest.(check bool) "no closed proof claim" true
    (pending |> member "suites" |> index 0 |> member "closed" = `Null);
  Unix.mkdir (fixture_path "artifacts") 0o700;
  Unix.mkdir (fixture_path "artifacts/rocq") 0o700;
  Fs_compat.save_file (fixture_path "artifacts/rocq/verified.json") "{}";
  let stale = read () in
  Alcotest.(check string) "invalid result" "STALE" (stale |> member "status" |> to_string);
  Alcotest.(check string) "typed reason" "INVALID_REPORT" (stale |> member "problem" |> to_string);
  Alcotest.(check bool) "no false timestamp" true (stale |> member "verifiedAt" = `Null);
  Alcotest.(check int) "read again on later requests" 3 !loads
;;

(* 5. Member narrowed by a Permission_set lacking CanReadState is denied. *)
let test_permission_set_narrowing_denies_reads () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed_caller =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "tasks-write-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ];
           })
      ()
  in
  let unnarrowed_caller = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let open Yojson.Safe.Util in
  let ok_json =
    exec_ok ~config ~caller:unnarrowed_caller
      "{ planning { __typename } }"
  in
  Alcotest.(check string)
    "unnarrowed worker allowed" "PlanningSnapshot"
    (ok_json |> member "data" |> member "planning" |> member "__typename"
     |> to_string);
  let denied_planning =
    exec_ok ~config ~caller:narrowed_caller
      "{ planning { __typename } }"
  in
  let planning_errors = denied_planning |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets planning error" true
    (List.length planning_errors >= 1);
  let denied_goals =
    exec_ok ~config ~caller:narrowed_caller
      "{ goals { __typename } }"
  in
  let goals_errors = denied_goals |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets goals error" true
    (List.length goals_errors >= 1);
  let denied_keeper_groups =
    exec_ok ~config ~caller:narrowed_caller
      "{ keeperGroups { __typename } }"
  in
  let keeper_groups_errors =
    denied_keeper_groups |> member "errors" |> to_list
  in
  Alcotest.(check bool)
    "narrowed worker gets keeperGroups error" true
    (List.length keeper_groups_errors >= 1);
  List.iter
    (fun (label, query) ->
      let resp = exec_ok ~config ~caller:narrowed_caller query in
      let errs = resp |> member "errors" |> to_list in
      Alcotest.(check bool)
        ("narrowed worker gets " ^ label ^ " error")
        true
        (List.length errs >= 1))
    [ ("verificationRocq", "{ verificationRocq { generatedAt } }")
    ; ( "verificationRequests"
      , "{ verificationRequests(view: ALL) { truncated } }" )
    ; ("runtimeObservables", "{ runtimeObservables { __typename } }")
    ; ("dashboardShell", "{ dashboardShell { generatedAt } }")
    ; ("tuiPreferences", "{ tuiPreferences { theme } }")
    ; ("wikiIndex", "{ wikiIndex { pagesTotal } }")
    ; ("wikiLog", "{ wikiLog { totalLines } }")
    ; ("wikiLint", "{ wikiLint { pagesTotal } }")
    ; ("wikiPage", "{ wikiPage(slug: \"ops\") { slug } }")
    ; ("wikiPages", "{ wikiPages(slugs: []) { id } }")
    ; ("wikiSearch", "{ wikiSearch(query: \"ops\") { query } }")
    ; ("globalSearch", "{ globalSearch(query: \"ops\") { query } }")
    ; ("worldMemory", "{ worldMemory { state } }")
    ; ("worldConstitution", "{ worldConstitution { current } }")
    ; ("dashboardGate", "{ dashboardGate { generatedAt } }")
    ; ("sandboxes", "{ sandboxes { __typename } }")
    ; ("keeperCleanup", "{ keeperCleanup { results { keeper } } }")
    ; ("keeperSandbox", "{ keeperSandbox(keeper: \"alpha\") { __typename } }")
    ; ("workspaceMemoryLedger", "{ workspaceMemoryLedger { status } }")
    ; ("workspaceMemoryContext", "{ workspaceMemoryContext { generatedAt } }")
    ; ("runtimeResolved", "{ runtimeResolved { generatedAt } }")
    ; ("presets", "{ presets { presets { name } } }")
    ; ("preset", "{ preset(name: \"default\") { __typename } }")
    ; ("skills", "{ skills { __typename } }")
    ; ("runtimeMetrics", "{ runtimeMetrics { __typename } }")
    ; ("gateConnectors", "{ gateConnectors { connectorId } }")
    ; ( "gateConnectorNames"
      , "{ gateConnectorNames(connector: \"discord\", scope: CHANNEL) { connectorId } }" )
    ; ("gateSlackAppChannels", "{ gateSlackAppChannels(keeper: \"alpha\") { id } }")
    ; ( "keeperBoardAttention"
      , "{ keeperBoardAttention(keeper: \"alpha\") { keepers { keeperName } } }" )
    ; ( "keeperWaitingInventory"
      , "{ keeperWaitingInventory(keeper: \"alpha\") { keeperCount } }" )
    ; ( "keeperToolStats"
      , "{ keeperToolStats(keeper: \"alpha\") { totalEntries } }" )
    ; ( "keeperToolCalls"
      , "{ keeperToolCalls(keeper: \"alpha\") { count } }" )
    ; ( "keeperToolCallsBetween"
      , "{ keeperToolCallsBetween(keeper: \"alpha\", from: 1.0, until: 2.0) { truncated } }" )
    ; ( "keeperConnectorCalls"
      , "{ keeperConnectorCalls(keeper: \"alpha\", from: 1.0, until: 2.0) { truncated } }" )
    ; ( "keeperConnectorFailures"
      , "{ keeperConnectorFailures(keeper: \"alpha\", from: 1.0, until: 2.0) { truncated } }" )
    ; ( "keeperTurnToolCalls"
      , "{ keeperTurnToolCalls(keeper: \"alpha\", turnRef: \"trace#1\") { turnRef } }" )
    ; ( "keeperToolCallsByExecutionIds"
      , "{ keeperToolCallsByExecutionIds(keeper: \"alpha\", executionIds: [\"e1\"]) { tool } }" )
    ; ( "keeperTurnRecords"
      , "{ keeperTurnRecords(keeper: \"alpha\") { skippedRows } }" )
    ; ( "causalWaterfall"
      , "{ causalWaterfall(keeper: \"alpha\", turnRef: \"trace#1\") { scopeNotice } }" )
    ; ("reliabilityScorecard", "{ reliabilityScorecard { status } }")
    ; ( "keeperTurnDiagnostics"
      , "{ keeperTurnDiagnostics(keeper: \"alpha\", turnRef: \"trace#1\") { keeper } }" )
    ; ( "keeperFailedTurns"
      , "{ keeperFailedTurns(keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "keeperTurnCollaboration"
      , {|{ keeperTurnCollaboration(keeperName: "alpha", turnRef: "trace-alpha#1") { partial } }|} )
    ; ( "connectorTurns"
      , "{ connectorTurns(first: 1, keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "keeperCheckpoints"
      , "{ keeperCheckpoints(keeper: \"alpha\") { keeper } }" )
    ; ( "keeperPromptCaptures"
      , "{ keeperPromptCaptures(keeper: \"alpha\") { keeper } }" )
    ; ("prompts", "{ prompts { heldBack { key } } }")
    ; ("repositoryPulls", "{ repositoryPulls { repositoriesError } }")
    ; ("publishedArtifactChecks", "{ publishedArtifactChecks { __typename } }")
    ; ("laneRuns", "{ laneRuns { runId } }")
    ; ("laneRunsPage", "{ laneRunsPage { count } }")
    ; ("laneRun", "{ laneRun(runId: \"run-1\") { __typename } }")
    ; ( "keeperMetrics"
      , "{ keeperMetrics(keeper: \"alpha\") { keeper } }" )
    ; ("taskLoop", "{ taskLoop(window: WEEK) { __typename } }")
    ; ("setupInventory", "{ setupInventory { integrations { id } } }")
    ; ("harnessHealth", "{ harnessHealth { generatedAt } }")
    ; ("harnessCorrections", "{ harnessCorrections { unreadableRecordCount } }")
    ; ("runtimeConfigRaw", "{ runtimeConfigRaw { path } }")
    ; ("runtimeAccounts", "{ runtimeAccounts { label } }")
    ; ("modelSettings", "{ modelSettings { generatedAt } }")
    ; ("modelConnections", "{ modelConnections { found { label } } }")
    ; ( "verificationEvidence"
      , "{ verificationEvidence(taskId: \"t\", verificationId: \"v\") { taskId } }" )
    ; ("toolQuality", "{ toolQuality(windowHours: 24.0) { total } }")
    ; ("keeperEfficiency", "{ keeperEfficiency { month } }")
    ; ("keeperGatewaySpend", "{ keeperGatewaySpend(days: 1) { daysWithRows } }")
    ; ("keeperAsks", "{ keeperAsks { __typename } }")
    ; ("scheduledAutomation", "{ scheduledAutomation { __typename } }")
    ; ("candleLedger", "{ candleLedger { __typename } }")
    ; ( "goalCandle"
      , "{ goalCandle(goalId: \"g1\", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }" )
    ; ("dashboardTools", "{ dashboardTools { __typename } }")
    ; ("providerUsageHistory", "{ providerUsageHistory { __typename } }")
    ; ("dashboardLogs", "{ dashboardLogs { entries { seq } } }")
    ; ("keeperSandboxLogs", "{ keeperSandboxLogs(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryFacts", "{ keeperMemoryFacts(keeper: \"alpha\") { keeper } }")
    ; ("keeperMemoryJournal", "{ keeperMemoryJournal(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryOsInternals", "{ keeperMemoryOsInternals(keeper: \"alpha\") { keeper } }")
    ; ("keeperPersonalMemory", "{ keeperPersonalMemory(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryHealth", "{ keeperMemoryHealth(keeper: \"alpha\") { facts } }")
    ; ("keeperMemoryHealthFleet", "{ keeperMemoryHealthFleet { facts } }")
    ; ("keeperMemoryDiff", "{ keeperMemoryDiff(keeper: \"alpha\") { __typename } }")
    ; ("worldMemoryDiff", "{ worldMemoryDiff { __typename } }")
    ; ("configSchema", "{ configSchema(target: \"runtime\") { __typename } }")
    ; ("taskInspection", "{ taskInspection(taskId: \"t1\") { __typename } }")
    ; ("laneAddons", "{ laneAddons { __typename } }")
    ; ("laneAddonAsks", "{ laneAddonAsks { __typename } }")
    ; ("laneAddonPackageCatalog", "{ laneAddonPackageCatalog { __typename } }")
    ; ( "laneAddonPackagePreview"
      , "{ laneAddonPackagePreview(manifestPath: \"lane.toml\") { __typename } }" )
    ; ( "laneAddonDeclaration"
      , "{ laneAddonDeclaration(sourcePath: \"demo.toml\") { __typename } }" )
    ; ("laneAddonSlice", "{ laneAddonSlice { __typename } }")
    ; ( "laneAddonActionStatus"
      , "{ laneAddonActionStatus(instanceId: \"i1\", requestId: \"r1\") { __typename } }" )
    ];
  let gid = Graphql_node_ref.(encode (Goal "missing-goal")) in
  let denied_node =
    exec_ok ~config ~caller:narrowed_caller
      ~variables_json:(`Assoc [ ("id", `String gid) ])
      "query Q($id: ID!) { node(id: $id) { id } }"
  in
  let node_errors = denied_node |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets node(id:) error" true
    (List.length node_errors >= 1);
  let denied_clients =
    exec_ok ~config ~caller:narrowed_caller
      "{ mcpClients { generatedAt readFailures } }"
  in
  Alcotest.(check bool)
    "narrowed worker gets mcpClients error" true
    (List.length (denied_clients |> member "errors" |> to_list) >= 1);
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name)
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
           Graphql_field_permissions.field_permissions))
    [ "planning"
    ; "goals"
    ; "keeperGroups"
    ; "verificationRocq"
    ; "causalWaterfall"
    ; "reliabilityScorecard"
    ; "verificationRequests"
    ; "runtimeObservables"
    ; "dashboardShell"
    ; "mcpClients"
    ; "repositories"
    ; "workspaceMemoryLedger"
    ; "keeperToolApprovals"
    ; "prompts"
    ; "keeperToolApprovalModes"
    ; "boardHearths"
    ; "boardSubBoards"
    ; "boardPost"
    ; "boardPosts"
    ; "runtimeResolved"
    ; "presets"
    ; "preset"
    ; "skills"
    ; "taskLoop"
    ; "workspaceMemoryContext"
    ; "harnessHealth"
    ; "tasks"
    ; "repositoryPulls"
    ; "wikiIndex"
    ; "wikiLog"
    ; "wikiLint"
    ; "wikiPage"
    ; "wikiPages"
    ; "wikiSearch"
    ; "globalSearch"
    ; "worldMemory"
    ; "keeperAsks"
    ; "scheduledAutomation"
    ; "publishedArtifacts"
    ; "publishedArtifact"
    ; "keeperTurns"
    ; "keeperSandbox"
    ; "candleLedger"
    ; "dashboardTools"
    ; "keeperSandboxLogs"
    ; "keeperMemoryFacts"
    ; "keeperMemoryJournal"
    ; "keeperMemoryOsInternals"
    ; "keeperPersonalMemory"
    ; "keeperMemoryHealth"
    ; "keeperMemoryHealthFleet"
    ; "keeperMemoryDiff"
    ; "worldMemoryDiff"
    ; "taskInspection"
    ; "laneAddons"
    ; "laneAddonAsks"
    ; "laneAddonPackageCatalog"
    ; "laneAddonPackagePreview"
    ; "laneAddonSlice"
    ; "laneAddonActionStatus"
    ; "keeperTurnDiagnostics"
    ; "tuiPreferences"
    ];
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name ^ " with CanAdmin")
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
           Graphql_field_permissions.field_permissions))
    [ "dashboardLogs"
    ; "harnessCorrections"
    ; "gateConnectors"
    ; "gateConnectorNames"
    ; "gateSlackAppChannels"
    ; "keeperCleanup"
    ; "publishedArtifactChecks"
    ];
  Alcotest.(check bool)
    "field_permissions declares Query.sandboxes with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "sandboxes"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.laneAddonDeclaration with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "laneAddonDeclaration"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.goalCandle with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "goalCandle"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.providerUsageHistory with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "providerUsageHistory"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.configSchema with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "configSchema"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.keepers with CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "keepers"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions)

(* 6. Pre-execution validation catches unknown fields in empty lists, unvisited
      union branches, excessive query depth, and mutations when disallowed. *)
let test_pre_execution_validation_and_mutation_gate () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let assert_bad_request label ?(allow_mutations = true) query =
    let resp =
      Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ()) ~allow_mutations
        ~query ()
    in
    match resp.status with
    | `Bad_request -> ()
    | `OK ->
        Alcotest.failf "%s: expected Bad_request, got OK: %s" label resp.body
  in
  assert_bad_request "unknown field inside empty goals list"
    "{ planning { ... on PlanningSnapshot { goals { bogusField } } } }";
  assert_bad_request "unknown field inside empty keeperGroups list"
    "{ keeperGroups { __typename ... on KeeperGroupsSnapshot { groups { bogusField } } } }";
  assert_bad_request "unknown field inside unvisited union branch"
    "{ planning { ... on GoalStoreUnavailable { bogusField } } }";
  assert_bad_request "mutation disallowed on GET" ~allow_mutations:false
    "mutation M { __typename }";
  (* Fragment nesting is transparent to depth: only field nesting counts
     toward max_query_depth, so a fragment-wrapped shallow query validates
     however deep the fragments nest. The selection-visit budget still
     bounds total expansion below. *)
  let deep_query =
    let rec wrap n inner =
      if n <= 0 then inner else wrap (n - 1) ("... on Query { " ^ inner ^ " }")
    in
    "{ " ^ wrap (Graphql_api.max_query_depth + 2) "__typename" ^ " }"
  in
  (match Graphql_parser.parse deep_query with
   | Error err -> Alcotest.failf "deep_query failed to parse: %s" err
   | Ok doc ->
       (match Graphql_api.validate_document doc with
        | Ok () -> ()
        | Error err ->
            Alcotest.failf "fragment-nested query should validate: %s" err));
  (* POST JSON body with non-object variables is rejected with Bad_request. *)
  let bad_vars =
    Masc_test_graphql.handle_request ~config ~caller:(Masc_test_deps.operator_caller ())
      ~find_document:(fun id -> Alcotest.failf "this request names no document id: %s" id)
      {|{"query":"{ __typename }","variables":[1,2,3]}|}
  in
  Alcotest.(check bool)
    "non-object variables rejected" true
    (bad_vars.status = `Bad_request);
  (* Overflowing integer literal returns Bad_request instead of uncaught Failure. *)
  assert_bad_request "overflowing integer literal"
    "{ node(id: 99999999999999999999999999999) { id } }";
  (* Unused cyclic fragment definitions are rejected before execution. *)
  assert_bad_request "unused cyclic fragments"
    "{ __typename } fragment A on Query { ...B } fragment B on Query { ...A }";
  (* Exponential DAG fragment bomb is rejected by the selection-visit budget. *)
  let dag_query =
    let defs =
      List.init 11 (fun i ->
        let n = i + 1 in
        Printf.sprintf "fragment F%d on Query { ...F%d ...F%d }" n i i)
    in
    "{ ...F11 } fragment F0 on Query { __typename } " ^ String.concat " " defs
  in
  assert_bad_request "DAG fragment bomb" dag_query;
  (* Recursive introspection query exceeding max_query_depth is rejected. *)
  let deep_introspection =
    let rec wrap n inner =
      if n <= 0 then inner else wrap (n - 1) ("ofType { " ^ inner ^ " }")
    in
    "{ __schema { types { " ^ wrap (Graphql_api.max_query_depth + 1) "name"
    ^ " } } }"
  in
  assert_bad_request "deep recursive introspection" deep_introspection

(* 7. Relay-shaped query: named fragment spread, inline fragments, __typename,
      variables, @include / @skip directives. *)
let test_relay_shaped_query () =
  with_workspace @@ fun ~base_path ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Relay works"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-relay"
         ~title:"Relay goal" ~measure ~procedure:"Run relay-compiler"
         ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  Graphql_planning.invalidate_planning_cache ~base_path ();
  let query =
    {|query RelayPlanningQuery($withReview: Boolean!, $skipProcedure: Boolean!) {
        planning {
          __typename
          ... on PlanningSnapshot {
            goals {
              ...GoalRow_goal
            }
          }
          ... on GoalStoreUnavailable {
            reason
            resetStep
          }
        }
      }

      fragment GoalRow_goal on Goal {
        id
        goalId
        title
        procedure @skip(if: $skipProcedure)
        phase { kind resumePhase }
        measure {
          __typename
          ... on GoalDoneWhenMeasure { condition }
        }
        criterionReview @include(if: $withReview) { __typename }
      }|}
  in
  let json =
    exec_ok ~config
      ~operation_name:"RelayPlanningQuery"
      ~variables_json:
        (`Assoc
          [ ("withReview", `Bool true)
          ; ("skipProcedure", `Bool true)
          ])
      query
  in
  let open Yojson.Safe.Util in
  let goals =
    json |> member "data" |> member "planning" |> member "goals" |> to_list
  in
  Alcotest.(check int) "1 relay goal" 1 (List.length goals);
  let row = List.hd goals in
  Alcotest.(check string) "goalId" "goal-relay" (row |> member "goalId" |> to_string);
  Alcotest.(check bool) "procedure skipped" true (row |> member "procedure" = `Null);
  Alcotest.(check string)
    "criterionReview included" "GoalCriterionReviewUnchecked"
    (row |> member "criterionReview" |> member "__typename" |> to_string)

(* 11. Multi-account RBAC: Player is denied on Query.goals while Worker is allowed. *)
let test_goals_player_denied_worker_allowed () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let open Yojson.Safe.Util in
  let ok_resp = exec_ok ~config ~caller:worker "{ goals { __typename } }" in
  Alcotest.(check string) "worker allowed" "GoalsSnapshot"
    (ok_resp |> member "data" |> member "goals" |> member "__typename"
     |> to_string);
  let denied = exec_ok ~config ~caller:player "{ goals { __typename } }" in
  let errs = denied |> member "errors" |> to_list in
  Alcotest.(check bool) "player denied on Query.goals" true
    (List.length errs >= 1)

(* 13. Multi-account RBAC: Player is denied on Query.keeperGroups while Worker is allowed. *)
let test_keeper_groups_player_denied_worker_allowed () =
  with_workspace @@ fun ~base_path ~config ->
  mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let open Yojson.Safe.Util in
  let ok_resp =
    exec_ok ~config ~caller:worker
      "{ keeperGroups { __typename ... on KeeperGroupsSnapshot { groups { name keepers } configuredKeeperNames } } }"
  in
  Alcotest.(check (list string))
    "worker allowed on Query.keeperGroups" []
    (ok_resp |> member "data" |> member "keeperGroups"
     |> member "configuredKeeperNames" |> to_list |> List.map to_string);
  let denied =
    exec_ok ~config ~caller:player
      "{ keeperGroups { __typename } }"
  in
  let errs = denied |> member "errors" |> to_list in
  Alcotest.(check bool)
    "player denied on Query.keeperGroups" true
    (List.length errs >= 1)

let test_http_envelope_validated_doc_cache_and_workspace_memory_invalidation () =
  with_workspace (fun ~base_path ~config ->
    let caller = Masc_test_deps.operator_caller () in
    let ok_res =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:"{ __typename }" ()
    in
    Alcotest.(check bool) "ok_res status OK" true (ok_res.http_status = `OK);
    Alcotest.(check bool) "ok_res has_data" true ok_res.has_data;
    Alcotest.(check bool) "ok_res has_errors false" false ok_res.has_errors;
    (match ok_res.http_payload with
     | Graphql_api.Response_json _ -> ()
     | Graphql_api.Response_error_body _ | Graphql_api.Response_preencoded _ ->
         Alcotest.fail "expected Response_json");
    let bad_res =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:"{ nonexistentField }" ()
    in
    Alcotest.(check bool) "bad_res status Bad_request" true (bad_res.http_status = `Bad_request);
    Alcotest.(check bool) "bad_res has_data false" false bad_res.has_data;
    Alcotest.(check bool) "bad_res has_errors true" true bad_res.has_errors;
    (* Caching a mutation under allow_mutations:true must never bypass GET allow_mutations:false. *)
    let mut_query =
      "mutation { deletePatch(id: \"nonexistent\") { __typename } }"
    in
    let post_mut =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:true
        ~query:mut_query ()
    in
    Alcotest.(check bool) "POST mutation executes" true (post_mut.http_status = `OK);
    let get_mut =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:mut_query ()
    in
    Alcotest.(check bool) "GET mutation still refused" true (get_mut.http_status = `Bad_request);
    Alcotest.(check bool) "GET mutation has_errors" true get_mut.has_errors;
    (* Workspace memory cache serves cached snapshot until invalidated.
       Ensure the configured keepers directory exists so discovery succeeds
       and the observed snapshot is eligible for caching. *)
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    mkdir_p keepers_dir;
    let ctx_q =
      "{ workspaceMemoryContext { generatedAt discovery { __typename ... on \
       WorkspaceMemoryContextDiscovered { keepers { keeperId } } } } }"
    in
    let r1 =
      Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
    in
    Alcotest.(check bool) "workspaceMemoryContext initial OK" true (r1.status = `OK);
    let d1 =
      Yojson.Safe.from_string r1.body
      |> gql_member "data" |> gql_member "workspaceMemoryContext"
      |> gql_member "discovery"
    in
    Alcotest.(check string) "initial discovery succeeded"
      "WorkspaceMemoryContextDiscovered" (gql_string (gql_member "__typename" d1));
    Alcotest.(check int) "initial keeper count is 0" 0
      (List.length (gql_list (gql_member "keepers" d1)));
    (* Mutate keepers dir on disk; cached hit still returns the pre-mutation snapshot. *)
    write_raw (Filename.concat keepers_dir "alpha.toml") "";
    let r2 =
      Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
    in
    Alcotest.(check string) "workspaceMemoryContext cached hit" r1.body r2.body;
    Graphql_workspace_memory.invalidate_workspace_memory_cache ~base_path ();
    let r3 =
      Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
    in
    Alcotest.(check bool) "workspaceMemoryContext post-invalidation OK" true
      (r3.status = `OK);
    let d3 =
      Yojson.Safe.from_string r3.body
      |> gql_member "data" |> gql_member "workspaceMemoryContext"
      |> gql_member "discovery"
    in
    Alcotest.(check string) "post-invalidation discovery succeeded"
      "WorkspaceMemoryContextDiscovered" (gql_string (gql_member "__typename" d3));
    let keeper_ids =
      gql_list (gql_member "keepers" d3)
      |> List.map (fun k -> gql_string (gql_member "keeperId" k))
    in
    Alcotest.(check (list string)) "post-invalidation observes new keeper"
      [ "alpha" ] keeper_ids)

let test_response_cache_fastpath_authz_invalidation_and_exclusions () =
  with_workspace (fun ~base_path ~config ->
    Graphql_response_cache.For_testing.clear_response_cache ();
    let caller = Masc_test_deps.operator_caller () in
    let ps_id =
      id_or_fail "ps_id"
        (Authz_types.Permission_set_id.of_string "ps-response-cache-no-read")
    in
    let denied_caller =
      make_worker_caller
        ~narrowing:
          (Auth.Narrowed_by
             {
               permission_set_id = ps_id;
               name = "tasks-write-only";
               permissions =
                 Authz_permission_set_event.Permissions.of_list
                   [ Masc_domain.CanAddTask ];
             })
        ()
    in
    let expect_preencoded label (res : Graphql_api.http_response) =
      Alcotest.(check bool) (label ^ " status OK") true (res.http_status = `OK);
      Alcotest.(check bool) (label ^ " has_data") true res.has_data;
      Alcotest.(check bool) (label ^ " has_errors false") false res.has_errors;
      match res.http_payload with
      | Graphql_api.Response_preencoded p ->
          Alcotest.(check string)
            (label ^ " etag matches weak_etag_value")
            (Masc.Http_server_eio.Response.weak_etag_value p.body)
            p.etag;
          Alcotest.(check bool)
            (label ^ " digest matches body")
            true
            (String.equal p.digest (Digest.string p.body));
          p
      | Graphql_api.Response_json _ | Graphql_api.Response_error_body _ ->
          Alcotest.fail (label ^ ": expected Response_preencoded")
    in
    let expect_json_payload label (res : Graphql_api.http_response) =
      match res.http_payload with
      | Graphql_api.Response_json j -> j
      | Graphql_api.Response_preencoded _ | Graphql_api.Response_error_body _ ->
          Alcotest.fail (label ^ ": expected Response_json")
    in
    (* 1. workspaceMemoryContext: fill -> hit -> denied caller refused -> invalidation refreshes. *)
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    mkdir_p keepers_dir;
    let ctx_q =
      "{ workspaceMemoryContext { generatedAt discovery { __typename ... on \
       WorkspaceMemoryContextDiscovered { keepers { keeperId } } } } }"
    in
    let hits0 = Graphql_response_cache.For_testing.response_cache_hit_count () in
    let ctx1 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
      |> expect_preencoded "workspaceMemoryContext fill"
    in
    Alcotest.(check int) "fill does not count as hit" hits0
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    let ctx2 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
      |> expect_preencoded "workspaceMemoryContext hit"
    in
    Alcotest.(check int) "second call hits response cache" (hits0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "cached body identical" ctx1.body ctx2.body;
    Alcotest.(check string) "cached etag identical" ctx1.etag ctx2.etag;
    let denied_ctx =
      Masc_test_graphql.handle_query_http ~config ~caller:denied_caller
        ~allow_mutations:false ~query:ctx_q ()
    in
    Alcotest.(check bool) "denied caller gets GraphQL errors" true
      denied_ctx.has_errors;
    ignore (expect_json_payload "denied workspaceMemoryContext" denied_ctx);
    Alcotest.(check int) "denied caller never hits response cache" (hits0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    write_raw (Filename.concat keepers_dir "beta.toml") "";
    Graphql_workspace_memory.invalidate_workspace_memory_cache ~base_path ();
    let ctx3 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
      |> expect_preencoded "workspaceMemoryContext post-invalidation"
    in
    Alcotest.(check int) "invalidation forces cache miss" (hits0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    let keeper_ids =
      Yojson.Safe.from_string ctx3.body
      |> gql_member "data" |> gql_member "workspaceMemoryContext"
      |> gql_member "discovery" |> gql_member "keepers" |> gql_list
      |> List.map (fun k -> gql_string (gql_member "keeperId" k))
    in
    Alcotest.(check (list string)) "post-invalidation sees beta" [ "beta" ]
      keeper_ids;
    (* 2. workspaceMemoryLedger: every caller reads one kept ledger, and the
       answer is cut for the caller, so it is never kept itself. *)
    let module Ledger = Masc.Workspace_memory_ledger in
    let sentence = "Basalt ledgers sleep under the pier." in
    let fact =
      Ledger.Ordinary { keeper_id = "fleet"; claim_sha256 = String.make 64 'a' }
    in
    let side keeper_id digit =
      Ledger.Ordinary { keeper_id; claim_sha256 = String.make 64 digit }
    in
    let north = side "fleet" 'b' and south = side "crew" 'c' in
    (match
       Result.bind
         (Ledger.apply Ledger.empty
            ~selected:[ { Ledger.fact; claim = sentence }
                      ; { Ledger.fact = north; claim = "Opens at dawn" }
                      ; { Ledger.fact = south; claim = "Opens at dusk" } ]
            [ { Ledger.fact; decision = Ledger.Create_claim sentence }
            ; { Ledger.fact = north; decision = Ledger.Create_conflict "opposite opening times" }
            ; { Ledger.fact = south; decision = Ledger.Join_new_conflict north } ]
          |> Result.map_error Ledger.apply_error_to_string)
         (Ledger.save ~base_path)
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let ledger_q = {|{ workspaceMemoryLedger {
      status claims { text members { sourceState } }
      conflicts { text members { sourceState currentClaim disposition { kind } } }
    } }|} in
    let told reads_keeper =
      let open Yojson.Basic.Util in
      Masc_test_graphql.handle_query_http ~config ~caller ~reads_keeper
        ~allow_mutations:false ~query:ledger_q ()
      |> expect_json_payload "workspaceMemoryLedger"
      |> member "data" |> member "workspaceMemoryLedger"
    in
    let reads_fleet = String.equal "fleet" in
    let check_reader reads_keeper ~claims ~conflict =
      let open Yojson.Basic.Util in
      let row = told reads_keeper in
      let items name = row |> member name |> to_list in
      Alcotest.(check (list string)) "claims of this reader" claims
        (List.map (fun e -> member "text" e |> to_string) (items "claims"));
      let groups = List.map (fun group ->
        List.map (fun source ->
          Alcotest.(check bool) "an absent store supplies no text" true
            (member "currentClaim" source = `Null);
          member "disposition" source |> member "kind" |> to_string)
          (member "members" group |> to_list)) (items "conflicts") in
      Alcotest.(check (list (list string))) "a conflict is visible with every member or none"
        conflict groups
    in
    check_reader (Fun.const true) ~claims:[sentence] ~conflict:[["CONFLICT"; "CONFLICT"]];
    check_reader reads_fleet ~claims:[sentence] ~conflict:[];
    check_reader (Fun.const false) ~claims:[] ~conflict:[];
    check_reader (Fun.const true) ~claims:[sentence] ~conflict:[["CONFLICT"; "CONFLICT"]];
    let denied_ledger =
      Masc_test_graphql.handle_query_http ~config ~caller:denied_caller
        ~allow_mutations:false ~query:ledger_q ()
    in
    Alcotest.(check bool) "denied ledger caller gets errors" true
      denied_ledger.has_errors;
    (* 3. harnessHealth: variables isolation, invalid-date non-caching, invalidation. *)
    let hh_q =
      "query HarnessQ($since: String) { harnessHealth(since: $since) { \
       generatedAt scopeNote overview { lastSignalAt } } }"
    in
    let vars_jan = `Assoc [ ("since", `String "2026-01-01") ] in
    let vars_feb = `Assoc [ ("since", `String "2026-02-01") ] in
    let vars_bad = `Assoc [ ("since", `String "not-a-date") ] in
    let hits_h0 = Graphql_response_cache.For_testing.response_cache_hit_count () in
    let h1 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_jan ~query:hh_q ()
      |> expect_preencoded "harnessHealth jan fill"
    in
    let h2 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_jan ~query:hh_q ()
      |> expect_preencoded "harnessHealth jan hit"
    in
    Alcotest.(check int) "harnessHealth jan hit increments" (hits_h0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "harnessHealth jan body identical" h1.body h2.body;
    ignore
      (Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
         ~variables_json:vars_feb ~query:hh_q ()
       |> expect_preencoded "harnessHealth feb fill");
    Alcotest.(check int) "harnessHealth feb misses jan entry" (hits_h0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    ignore
      (Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
         ~variables_json:vars_feb ~query:hh_q ()
       |> expect_preencoded "harnessHealth feb hit");
    Alcotest.(check int) "harnessHealth feb second call hits" (hits_h0 + 2)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    let h_err =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_bad ~query:hh_q ()
    in
    Alcotest.(check bool) "invalid harnessHealth date has_errors" true
      h_err.has_errors;
    ignore (expect_json_payload "invalid harnessHealth date" h_err);
    let h_err2 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_bad ~query:hh_q ()
    in
    Alcotest.(check bool) "repeated invalid harnessHealth date still errors"
      true h_err2.has_errors;
    ignore (expect_json_payload "repeated invalid harnessHealth date" h_err2);
    Alcotest.(check int) "invalid harnessHealth date never hits cache"
      (hits_h0 + 2) (Graphql_response_cache.For_testing.response_cache_hit_count ());
    Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
    ignore
      (Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
         ~variables_json:vars_jan ~query:hh_q ()
       |> expect_preencoded "harnessHealth jan post-invalidation");
    Alcotest.(check int) "harnessHealth invalidation forces miss" (hits_h0 + 2)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    (* 4. planning: pure snapshot fields cache; impure Goal fields and
       GoalStoreUnavailable are strictly excluded. *)
    let pure_planning_q =
      "{ planning { __typename ... on PlanningSnapshot { goals { \
       id goalId title phase { kind } pushedToOperator } } ... on \
       GoalStoreUnavailable { reason } } }"
    in
    let hits_p0 = Graphql_response_cache.For_testing.response_cache_hit_count () in
    let p1 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
      |> expect_preencoded "pure planning fill"
    in
    let p2 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
      |> expect_preencoded "pure planning hit"
    in
    Alcotest.(check int) "pure planning second call hits" (hits_p0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "pure planning body identical" p1.body p2.body;
    let denied_planning =
      Masc_test_graphql.handle_query_http ~config ~caller:denied_caller
        ~allow_mutations:false ~query:pure_planning_q ()
    in
    Alcotest.(check bool) "denied planning caller gets errors" true
      denied_planning.has_errors;
    Alcotest.(check int) "denied planning never hits" (hits_p0 + 1)
      (Graphql_response_cache.For_testing.response_cache_hit_count ());
    let impure_planning_q =
      "{ planning { __typename ... on PlanningSnapshot { goals { id \
       criterionReview { __typename } } } } }"
    in
    let imp1 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:impure_planning_q ()
    in
    ignore (expect_json_payload "impure planning first" imp1);
    let imp2 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:impure_planning_q ()
    in
    ignore (expect_json_payload "impure planning second" imp2);
    Alcotest.(check int) "impure planning never hits response cache"
      (hits_p0 + 1) (Graphql_response_cache.For_testing.response_cache_hit_count ());
    (* A cacheable sibling supplies a backing stamp. A fragment or alias
       must not let this Keeper-specific result use it across readers. *)
    let mixed_query =
      {|query Mixed { planning { __typename } ...Timeline }
        fragment Timeline on Query {
          history: causalWaterfall(keeper:"alpha", turnRef:"trace#1") { rootId }
        }|}
    in
    let mixed reads_keeper =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~reads_keeper ~query:mixed_query ()
    in
    let allowed = mixed (String.equal "alpha") in
    ignore (expect_json_payload "waterfall with planning" allowed);
    Alcotest.(check bool) "authorized turn read succeeds" false allowed.has_errors;
    Alcotest.(check bool) "changed Keeper scope is enforced on the next read" true
      (mixed (fun _ -> false)).has_errors;
    (* Corrupt goals.json -> GoalStoreUnavailable must never be cached. *)
    write_raw (Goal_store.goals_path config) "{not valid json";
    Graphql_planning.invalidate_planning_cache ~base_path ();
    let unavail1 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
    in
    ignore (expect_json_payload "corrupt planning first" unavail1);
    let unavail2 =
      Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
    in
    ignore (expect_json_payload "corrupt planning second" unavail2);
    Alcotest.(check int) "GoalStoreUnavailable never hits response cache"
      (hits_p0 + 1) (Graphql_response_cache.For_testing.response_cache_hit_count ()))

let test_forbidden_extensions_code_and_non_permission_failures () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let first_error json =
    match json |> member "errors" |> to_list with
    | err :: _ -> err
    | [] ->
        Alcotest.failf "expected at least one GraphQL error, got %s"
          (Yojson.Safe.to_string json)
  in
  let extension_code err =
    match err |> member "extensions" with
    | `Null -> None
    | ext -> ext |> member "code" |> to_string_option
  in
  let check_forbidden label ?allow_mutations ?reads_keeper ~caller query =
    let resp =
      Masc_test_graphql.handle_query ~config ~caller ?allow_mutations ?reads_keeper
        ~query ()
    in
    Alcotest.(check bool) (label ^ " stays HTTP 200") true (resp.status = `OK);
    let err = first_error (Yojson.Safe.from_string resp.body) in
    Alcotest.(check (option string))
      (label ^ " carries extensions.code = FORBIDDEN")
      (Some "FORBIDDEN") (extension_code err);
    let msg = err |> member "message" |> to_string in
    Alcotest.(check bool)
      (label ^ " preserves non-empty message")
      true (String.length (String.trim msg) > 0);
    msg
  in
  let check_failed_no_extensions label ?reads_keeper ~caller query =
    let resp =
      Masc_test_graphql.handle_query ~config ~caller ?reads_keeper ~query ()
    in
    Alcotest.(check bool) (label ^ " stays HTTP 200") true (resp.status = `OK);
    let err = first_error (Yojson.Safe.from_string resp.body) in
    Alcotest.(check bool)
      (label ^ " omits extensions")
      true
      (err |> member "extensions" = `Null)
  in
  let operator = Masc_test_deps.operator_caller () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    {
      worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id"
             (Authz_types.Service_id.of_string "svc-gql-forbidden"));
    }
  in
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-no-read-state-ext")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "narrowed-no-read";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ];
           })
      ()
  in
  (* 1. Role / capability / principal denials carry extensions.code = "FORBIDDEN".
     Warm the response cache with an authorized caller on planning first so we
     also prove the response-cache fast path never bypasses FORBIDDEN. *)
  let warm_planning =
    Masc_test_graphql.handle_query ~config ~caller:operator ~allow_mutations:false
      ~query:"{ planning { __typename } }" ()
  in
  Alcotest.(check bool) "warm planning succeeds" true (warm_planning.status = `OK);
  ignore
    (check_forbidden "worker on CanAdmin runtimeAccounts" ~caller:worker
       "{ runtimeAccounts { label } }");
  ignore
    (check_forbidden "worker on CanAdmin laneRunsPage" ~caller:worker
       "{ laneRunsPage { count } }");
  ignore
    (check_forbidden "worker on CanAdmin laneRun" ~caller:worker
       "{ laneRun(runId: \"run-1\") { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin goalCandle" ~caller:worker
       "{ goalCandle(goalId: \"g1\", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin providerUsageHistory" ~caller:worker
       "{ providerUsageHistory { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin configSchema" ~caller:worker
       "{ configSchema(target: \"runtime\") { __typename } }");
  ignore
    (check_forbidden "player on CanReadState preset" ~caller:player
       "{ preset(name: \"default\") { __typename } }");
  ignore
    (check_forbidden "player on cached planning" ~allow_mutations:false
       ~caller:player "{ planning { __typename } }");
  ignore
    (check_forbidden "narrowed worker on cached planning" ~allow_mutations:false
       ~caller:narrowed "{ planning { __typename } }");
  ignore
    (check_forbidden "service on boardHearths" ~caller:service
       "{ boardHearths { name } }");
  ignore
    (check_forbidden "service on boardSubBoards" ~caller:service
       "{ boardSubBoards { __typename } }");
  ignore
    (check_forbidden "service on publishedArtifacts" ~caller:service
       "{ publishedArtifacts { __typename } }");
  ignore
    (check_forbidden "service on publishedArtifact" ~caller:service
       "{ publishedArtifact(artifactId: \"doc-1\") { __typename } }");
  (* 2. Per-Keeper read denials for an Admin carry extensions.code = "FORBIDDEN". *)
  let deny_all_keepers (_ : string) = false in
  let ck_msg =
    check_forbidden "admin denied on unshared Keeper keeperCheckpoints"
      ~reads_keeper:deny_all_keepers ~caller:operator
      "{ keeperCheckpoints(keeper: \"unshared-keeper\") { keeper } }"
  in
  Alcotest.(check string)
    "keeperCheckpoints denial preserves message"
    "caller is not authorized for this Keeper" ck_msg;
  ignore
    (check_forbidden "admin denied on unshared Keeper keeperBoardAttention"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ keeperBoardAttention(keeper: \"unshared-keeper\") { keepers { keeperName } } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper sharedStorageEntries"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ sharedStorageEntries(keeperName: \"unshared-keeper\", storage: \"docs\") { storage } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper keeperAsks"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ keeperAsks(keeper: \"unshared-keeper\") { __typename } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper keeperMemoryDiff"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ keeperMemoryDiff(keeper: \"unshared-keeper\") { __typename } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper keeperTurnDiagnostics"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ keeperTurnDiagnostics(keeper: \"unshared-keeper\", turnRef: \"trace#1\") { keeper } }");
  ignore
    (check_forbidden "waterfall denies before parsing the reference"
       ~reads_keeper:deny_all_keepers ~caller:operator
       {|{ causalWaterfall(keeper:"unshared-keeper", turnRef:"invalid") { rootId } }|});
  check_failed_no_extensions "readable waterfall rejects a noncanonical reference"
    ~reads_keeper:(fun _ -> true) ~caller:operator
    {|{ causalWaterfall(keeper:"alpha", turnRef:"trace#01") { rootId } }|};
  (* 3. Input validation and ordinary store errors omit extensions. Only a
     typed Keeper roster read failure has a separate code. *)
  check_failed_no_extensions "input validation invalid Keeper roster offset"
    ~caller:operator "{ keepers(offset: -1) { total } }";
  check_failed_no_extensions "keeper_not_found store error"
    ~reads_keeper:(fun _ -> true) ~caller:operator
    "{ keeperCheckpoints(keeper: \"missing-keeper\") { keeper } }";
  check_failed_no_extensions "input validation blank connector" ~caller:operator
    "{ gateConnectorNames(connector: \"\", scope: CHANNEL) { connectorId } }";
  check_failed_no_extensions "input validation blank preset name" ~caller:operator
    "{ preset(name: \"   \") { __typename } }";
  check_failed_no_extensions "input validation invalid preset name" ~caller:operator
    "{ preset(name: \"../escape\") { __typename } }";
  check_failed_no_extensions "input validation unknown laneId" ~caller:operator
    "{ laneRuns(laneId: \"not_a_real_lane\") { runId } }";
  check_failed_no_extensions "input validation invalid laneRuns cursor" ~caller:operator
    "{ laneRuns(cursor: \"not-base64-cursor\") { runId } }";
  check_failed_no_extensions "input validation blank laneRun runId" ~caller:operator
    "{ laneRun(runId: \"  \") { __typename } }";
  check_failed_no_extensions "input validation blank goalCandle goalId"
    ~caller:operator
    "{ goalCandle(goalId: \"   \", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }";
  check_failed_no_extensions "input validation invalid providerUsageHistory days"
    ~caller:operator
    "{ providerUsageHistory(days: 30) { __typename } }";
  check_failed_no_extensions "input validation invalid keeperTurnDiagnostics turnRef"
    ~reads_keeper:(fun _ -> true) ~caller:operator
    "{ keeperTurnDiagnostics(keeper: \"alpha\", turnRef: \"not-a-turn-ref\") { keeper } }";
  check_failed_no_extensions "input validation invalid configSchema target"
    ~caller:operator
    "{ configSchema(target: \"bogus\") { __typename } }"

let test_wiki_index_and_lint_share_wiki_lint_type () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let json =
    exec_ok ~config
      {|{
        wikiIndex { lint { __typename totalFindings orphans } }
        wikiLint { __typename totalFindings orphans }
        oldIndexLintType: __type(name: "WikiIndexLint") { name }
      }|}
  in
  let open Yojson.Safe.Util in
  let data = json |> member "data" in
  let index_lint = data |> member "wikiIndex" |> member "lint" in
  let lint = data |> member "wikiLint" in
  Alcotest.(check string) "index uses the shared WikiLint object" "WikiLint"
    (index_lint |> member "__typename" |> to_string);
  Alcotest.(check string) "the root lint uses the same object" "WikiLint"
    (lint |> member "__typename" |> to_string);
  Alcotest.(check int) "both reads count the same findings" 0
    (index_lint |> member "totalFindings" |> to_int);
  Alcotest.(check int) "root total" 0 (lint |> member "totalFindings" |> to_int);
  Alcotest.(check (list string)) "index orphans" []
    (index_lint |> member "orphans" |> to_list |> List.map to_string);
  Alcotest.(check (list string)) "root orphans" []
    (lint |> member "orphans" |> to_list |> List.map to_string);
  Alcotest.(check bool) "the duplicate index lint object is gone" true
    (data |> member "oldIndexLintType" = `Null)

let suites =
  let open Alcotest in
  [ ( "schema"
    , [ test_case "sdl matches schema.graphql" `Quick
            test_sdl_matches_schema_file
      ; test_case "wiki index and lint share WikiLint" `Quick
            test_wiki_index_and_lint_share_wiki_lint_type
      ; test_case "Rocq verification is lazy and request-scoped" `Quick test_rocq_projection
      ] )
  ; ( "validation"
    , [ test_case "unknown fields, depth ceiling, mutation gate, bad variables"
            `Quick test_pre_execution_validation_and_mutation_gate
      ; test_case "Relay fragment spread, inline fragments, variables, directives"
            `Quick test_relay_shaped_query
      ; test_case "HTTP envelope flags, validated-doc cache mutation gate, workspace memory cache invalidation"
            `Quick test_http_envelope_validated_doc_cache_and_workspace_memory_invalidation
      ; test_case "generation-stamped response cache fast path, caller authz, invalidation, and impure/error exclusions"
            `Quick test_response_cache_fastpath_authz_invalidation_and_exclusions
      ] )
  ; ( "auth"
    , [ test_case "permission set narrowing denies planning, goals, keeperGroups, and node"
            `Quick test_permission_set_narrowing_denies_reads
      ; test_case "player denied and worker allowed on Query.goals" `Quick
            test_goals_player_denied_worker_allowed
      ; test_case "player denied and worker allowed on Query.keeperGroups" `Quick
            test_keeper_groups_player_denied_worker_allowed
      ; test_case "permission denials carry extensions.code=FORBIDDEN while other failures omit extensions" `Quick
            test_forbidden_extensions_code_and_non_permission_failures
      ] )
  ]
