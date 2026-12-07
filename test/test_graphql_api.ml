(** GraphQL API Stage 1 contract tests
    (RFC a-client-asks-by-name-and-the-shape-is-written-once §5). *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_api_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_api.invalidate_planning_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_raw path =
  In_channel.with_open_bin path In_channel.input_all

let read_schema_file () =
  let candidates = [ "../schema.graphql"; "schema.graphql" ] in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> read_raw path
  | None -> Alcotest.fail "schema.graphql not found in test working directory"

let exec_ok ~config ?caller ?allow_mutations ?variables_json ?operation_name query =
  let response =
    Graphql_api.handle_query ~config ?caller ?allow_mutations ?variables_json
      ?operation_name ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s"
         response.body);
  Yojson.Safe.from_string response.body

let is_uppercase_enum_name s =
  String.length s > 0
  && String.for_all
       (fun c ->
         (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_')
       s

let make_worker_caller ~narrowing () : Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string "user-gql-1") in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-gql-1")
  in
  {
    principal = Authz_types.Principal.Human user_id;
    binding = Auth_gate.Session session_id;
    pat_binding = Authz_types.Pat_binding.Not_pat;
    role = Masc_domain.Worker;
    narrowing;
  }

(* 1. SDL matches checked-in schema.graphql byte-for-byte. *)
let test_sdl_matches_schema_file () =
  let expected = read_schema_file () in
  let actual = Graphql_api.sdl () in
  Alcotest.(check string) "schema.graphql byte-for-byte parity" expected actual

(* 2. Every enum type exposes every expected uppercase variant via __type. *)
let test_enum_exhaustiveness () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let expected_enums =
    [ ( "CompletionAuthorityKind"
      , [ "SYSTEM_LLM_AGENT"; "HUMAN_OPERATOR" ] )
    ; ( "GoalConfirmationStage"
      , [ "AWAITING_OPERATOR"; "CONFIRMED" ] )
    ; ( "GoalCriterionReviewState"
      , [ "UNCHECKED"
        ; "PENDING"
        ; "DISPATCHING"
        ; "JUDGMENT_PENDING"
        ; "VIABLE"
        ; "NEEDS_REVISION"
        ; "DEFERRED"
        ; "EXECUTION_UNKNOWN"
        ; "SUPERSEDED"
        ; "UNAVAILABLE"
        ] )
    ; ( "GoalMeasureDirection"
      , [ "AT_LEAST"; "AT_MOST" ] )
    ; ( "GoalMirrorStatusKind"
      , [ "MIRROR_ABSENT"
        ; "MIRROR_UNREADABLE"
        ; "MIRROR_NONREGULAR"
        ; "MIRROR_DECODES"
        ; "MIRROR_REJECTED"
        ] )
    ; ( "GoalPhaseKind"
      , [ "EXECUTING"
        ; "VERIFYING"
        ; "AWAITING_CONFIRMATION"
        ; "COMPLETED"
        ; "DROPPED"
        ; "PAUSED"
        ; "BLOCKED"
        ] )
    ; ( "GoalResetStepKind"
      , [ "REPAIR_FIELD"
        ; "RESET_GOAL_STORE"
        ; "RESTORE_PERMISSION"
        ; "INSPECT_PATH"
        ] )
    ; ( "GoalResumablePhase"
      , [ "EXECUTING"; "VERIFYING"; "AWAITING_CONFIRMATION" ] )
    ; ( "GoalUnavailableReasonKind"
      , [ "MISSING_AFTER_INIT"
        ; "UNREADABLE"
        ; "NONREGULAR"
        ; "NOT_JSON"
        ; "SCHEMA_REJECTED"
        ] )
    ]
  in
  let open Yojson.Safe.Util in
  List.iter
    (fun (enum_name, expected_values) ->
      let query =
        Printf.sprintf
          {|{ __type(name: %S) { kind enumValues { name } } }|}
          enum_name
      in
      let json = exec_ok ~config query in
      let typ = json |> member "data" |> member "__type" in
      Alcotest.(check string)
        (enum_name ^ " kind") "ENUM"
        (typ |> member "kind" |> to_string);
      let actual_values =
        typ |> member "enumValues" |> to_list
        |> List.map (fun ev -> ev |> member "name" |> to_string)
      in
      List.iter
        (fun v ->
          Alcotest.(check bool)
            (enum_name ^ "." ^ v ^ " uppercase")
            true (is_uppercase_enum_name v))
        actual_values;
      Alcotest.(check (list string))
        (enum_name ^ " values") expected_values actual_values)
    expected_enums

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
      Goal_store.upsert_goal_with_events config ~actor:"tester" ~id:"goal-count"
        ~title:"Count goal" ~measure:count_measure ~procedure:"Run count check"
        ~priority:1 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g2, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:"tester" ~id:"goal-qty"
        ~title:"Quantity goal" ~measure:quantity_measure
        ~procedure:"Measure p95 latency" ~priority:2 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g3, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:"tester" ~id:"goal-done"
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
      pending_events = [];
      pending_notifications = [];
    };
  ignore
    (Workspace.add_task config ~title:"GraphQL backlog task" ~priority:2
       ~description:"stage 1 check");
  Graphql_api.invalidate_planning_cache ~base_path ();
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
              criterionReview { state }
              verification {
                __typename
                ... on GoalVerificationRecord {
                  goalId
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
    "g1 criterionReview state" "UNCHECKED"
    (j1 |> member "criterionReview" |> member "state" |> to_string);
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
    "encode_global_id parity"
    (Graphql_api.encode_global_id ~type_name:"Goal" "goal-count")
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
  Graphql_api.invalidate_planning_cache ~base_path ();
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
  let gid = Graphql_api.encode_global_id ~type_name:"Goal" "missing-goal" in
  let denied_node =
    exec_ok ~config ~caller:narrowed_caller
      ~variables_json:(`Assoc [ ("id", `String gid) ])
      "query Q($id: ID!) { node(id: $id) { id } }"
  in
  let node_errors = denied_node |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets node(id:) error" true
    (List.length node_errors >= 1);
  Alcotest.(check bool)
    "field_permissions declares planning and node" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "planning" && perm = Masc_domain.CanReadState)
       Graphql_api.field_permissions
     && List.exists
          (fun (parent, field, perm) ->
            parent = "Query" && field = "node" && perm = Masc_domain.CanReadState)
          Graphql_api.field_permissions)

(* 6. Pre-execution validation catches unknown fields in empty lists, unvisited
      union branches, excessive query depth, and mutations when disallowed. *)
let test_pre_execution_validation_and_mutation_gate () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let assert_bad_request label ?(allow_mutations = true) query =
    let resp =
      Graphql_api.handle_query ~config ~allow_mutations ~query ()
    in
    match resp.status with
    | `Bad_request -> ()
    | `OK ->
        Alcotest.failf "%s: expected Bad_request, got OK: %s" label resp.body
  in
  assert_bad_request "unknown field inside empty goals list"
    "{ planning { ... on PlanningSnapshot { goals { bogusField } } } }";
  assert_bad_request "unknown field inside unvisited union branch"
    "{ planning { ... on GoalStoreUnavailable { bogusField } } }";
  assert_bad_request "mutation disallowed on GET" ~allow_mutations:false
    "mutation M { __typename }";
  (* Build a deeply nested fragment/selection query exceeding max_query_depth (16). *)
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
        | Error _ -> ()
        | Ok () -> Alcotest.fail "expected deep query to be rejected"));
  (* POST JSON body with non-object variables is rejected with Bad_request. *)
  let bad_vars =
    Graphql_api.handle_request ~config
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
       Goal_store.upsert_goal_with_events config ~actor:"tester" ~id:"goal-relay"
         ~title:"Relay goal" ~measure ~procedure:"Run relay-compiler"
         ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  Graphql_api.invalidate_planning_cache ~base_path ();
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
        criterionReview @include(if: $withReview) { state }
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
    "criterionReview included" "UNCHECKED"
    (row |> member "criterionReview" |> member "state" |> to_string)

let () =
  let open Alcotest in
  run "Graphql_api"
    [ ( "schema"
      , [ test_case "sdl matches schema.graphql" `Quick
            test_sdl_matches_schema_file
        ; test_case "all enum values are exhaustive uppercase" `Quick
            test_enum_exhaustiveness
        ] )
    ; ( "planning"
      , [ test_case "snapshot measures, paused resumePhase, cache, node round-trip"
            `Quick test_planning_snapshot_and_node_roundtrip
        ; test_case "corrupt goals.json returns GoalStoreUnavailable" `Quick
            test_goal_store_unavailable_union
        ] )
    ; ( "auth"
      , [ test_case "permission set narrowing denies planning and node" `Quick
            test_permission_set_narrowing_denies_reads
        ] )
    ; ( "validation"
      , [ test_case "unknown fields, depth ceiling, mutation gate, bad variables"
            `Quick test_pre_execution_validation_and_mutation_gate
        ; test_case "Relay fragment spread, inline fragments, variables, directives"
            `Quick test_relay_shaped_query
        ] )
    ]
