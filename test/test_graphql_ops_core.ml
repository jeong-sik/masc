(** Contract tests for standalone [Graphql_ops_core]:
    - [Query.memoryDiff]
    - [Query.goalConfirmation]
    - [Query.configSchema]
    - [Query.taskHistoryPage]
    - [Query.taskInspection]

    Verifies RBAC ([CanReadState] vs [CanAdmin], [FORBIDDEN] extensions vs
    plain [Failed] input/config errors), per-Keeper privacy on [memoryDiff],
    workspace precondition and transactional proof binding on
    [goalConfirmation], secret redaction and target validation on
    [configSchema], typed cursor/limit/page responses on [taskHistoryPage],
    and backlog/unobserved/invalid-id observations on [taskInspection]. *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_ops_core_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir
;;

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      (match Sys.readdir path with
       | entries ->
           Array.iter
             (fun name -> remove_tree (Filename.concat path name))
             entries
       | exception Sys_error _ -> ());
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | {
      Unix.st_kind =
        Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK);
      _;
    } ->
      (try Unix.unlink path with Unix.Unix_error _ -> ())
;;

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let prev_base = Sys.getenv_opt "MASC_BASE_PATH" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.clear_fs ();
      (match prev_base with
       | None -> Unix.unsetenv "MASC_BASE_PATH"
       | Some v -> Unix.putenv "MASC_BASE_PATH" v);
      remove_tree base_path)
    (fun () ->
      Unix.putenv "MASC_BASE_PATH" base_path;
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)
;;

let make_worker_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }
;;

let make_player_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }
;;

let exec_api ~config ?(caller = Masc_test_deps.operator_caller ())
    ?reads_keeper query =
  let resp =
    Graphql_api.handle_query ~config ~caller ?reads_keeper
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body
;;

let error_list json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with `Null -> [] | errs -> to_list errs
;;

let extension_code err =
  let open Yojson.Safe.Util in
  match err |> member "extensions" with
  | `Assoc _ as ext -> ext |> member "code" |> to_string_option
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      None
;;

let assert_forbidden label json =
  let errs = error_list json in
  Alcotest.(check int) (label ^ " error count") 1 (List.length errs);
  Alcotest.(check (option string))
    (label ^ " FORBIDDEN code") (Some "FORBIDDEN")
    (extension_code (List.hd errs))
;;

let assert_failed_no_extensions label json =
  let errs = error_list json in
  Alcotest.(check int) (label ^ " error count") 1 (List.length errs);
  Alcotest.(check (option string))
    (label ^ " no extensions.code") None
    (extension_code (List.hd errs))
;;

(* ------------------------------------------------------------------------- *)
(* 1. Query.memoryDiff                                                       *)
(* ------------------------------------------------------------------------- *)

let test_memory_diff_world_keeper_and_privacy () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller () in
  let player = make_player_caller () in
  (* Player lacks CanReadState -> FORBIDDEN *)
  let player_res =
    exec_api ~config ~caller:player "{ memoryDiff(scope: WORLD) { __typename } }"
  in
  assert_forbidden "player on memoryDiff" player_res;
  (* World diff on fresh workspace succeeds cleanly with WorldMemoryDiff *)
  let world_res =
    exec_api ~config ~caller:worker
      {|{
          memoryDiff(scope: WORLD, window: WINDOW_24H) {
            __typename
            ... on WorldMemoryDiff {
              source
              observedRev
              range { window toRev }
              counts { totalClaimsNow added updated retracted incompleteBatches abortedBatches }
              history { edgeChanges indexUpdates digestCommits missingEvidence }
              retrievalHeat { __typename }
              unparseableTimestamps
            }
          }
        }|}
  in
  Alcotest.(check int) "world diff no errors" 0 (List.length (error_list world_res));
  let wd = world_res |> member "data" |> member "memoryDiff" in
  Alcotest.(check string) "world typename" "WorldMemoryDiff"
    (wd |> member "__typename" |> to_string);
  Alcotest.(check string) "world source" "world_memory_db"
    (wd |> member "source" |> to_string);
  Alcotest.(check (option string)) "world window" (Some "WINDOW_24H")
    (wd |> member "range" |> member "window" |> to_string_option);
  (* Keeper diff without reads_keeper fails closed with no extensions *)
  let no_judge =
    exec_api ~config ~caller:worker
      "{ memoryDiff(scope: KEEPER, keeper: \"alpha\") { __typename } }"
  in
  assert_failed_no_extensions "keeper diff missing judge" no_judge;
  (* Keeper diff with reads_keeper=false returns FORBIDDEN *)
  let denied =
    exec_api ~config ~caller:worker ~reads_keeper:(fun _ -> false)
      "{ memoryDiff(scope: KEEPER, keeper: \"alpha\") { __typename } }"
  in
  assert_forbidden "keeper diff denied" denied;
  (* Keeper diff with reads_keeper=true returns KeeperMemoryDiff *)
  let allowed =
    exec_api ~config ~caller:worker ~reads_keeper:(fun k -> String.equal k "alpha")
      {|{
          memoryDiff(scope: KEEPER, keeper: "alpha", window: WINDOW_7D) {
            __typename
            ... on KeeperMemoryDiff {
              keeper
              range { window }
              coverage { status rowLimit byteLimit }
              counts { totalFactsNow added updated retracted invalidated }
              writerStatus { __typename }
            }
          }
        }|}
  in
  Alcotest.(check int) "keeper diff no errors" 0 (List.length (error_list allowed));
  let kd = allowed |> member "data" |> member "memoryDiff" in
  Alcotest.(check string) "keeper typename" "KeeperMemoryDiff"
    (kd |> member "__typename" |> to_string);
  Alcotest.(check string) "keeper name" "alpha" (kd |> member "keeper" |> to_string);
  (* Validation failures return plain Failed errors *)
  assert_failed_no_extensions "world with keeper"
    (exec_api ~config
       "{ memoryDiff(scope: WORLD, keeper: \"alpha\") { __typename } }");
  assert_failed_no_extensions "keeper without keeper arg"
    (exec_api ~config "{ memoryDiff(scope: KEEPER) { __typename } }");
  assert_failed_no_extensions "window + fromRev"
    (exec_api ~config
       "{ memoryDiff(scope: WORLD, window: WINDOW_24H, fromRev: 1) { __typename } }");
  assert_failed_no_extensions "toRev without fromRev"
    (exec_api ~config "{ memoryDiff(scope: WORLD, toRev: 5) { __typename } }");
  assert_failed_no_extensions "toRev < fromRev"
    (exec_api ~config
       "{ memoryDiff(scope: WORLD, fromRev: 5, toRev: 2) { __typename } }")
;;

(* ------------------------------------------------------------------------- *)
(* 2. Query.goalConfirmation                                                 *)
(* ------------------------------------------------------------------------- *)

let test_goal_confirmation_authz_preconditions_and_read () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller () in
  (* Worker lacks CanAdmin -> FORBIDDEN *)
  assert_forbidden "worker on goalConfirmation"
    (exec_api ~config ~caller:worker
       "{ goalConfirmation(goalId: \"goal-1\") { __typename } }");
  (* Single-sided workspace precondition -> GoalConfirmationInvalidWorkspace *)
  let half_ws =
    exec_api ~config
      (Printf.sprintf
         "{ goalConfirmation(goalId: \"goal-1\", expectedBasePath: %S) { __typename ... on GoalConfirmationInvalidWorkspace { detail } } }"
         base_path)
  in
  Alcotest.(check int) "half ws no graphql errors" 0 (List.length (error_list half_ws));
  Alcotest.(check string) "half ws typename" "GoalConfirmationInvalidWorkspace"
    (half_ws |> member "data" |> member "goalConfirmation" |> member "__typename" |> to_string);
  (* Mismatched workspace precondition -> GoalConfirmationWorkspaceMismatch *)
  let wrong_ws =
    exec_api ~config
      "{ goalConfirmation(goalId: \"goal-1\", expectedBasePath: \"/nonexistent\", expectedMascRoot: \"/nonexistent/.masc\") { __typename } }"
  in
  Alcotest.(check string) "wrong ws typename" "GoalConfirmationWorkspaceMismatch"
    (wrong_ws |> member "data" |> member "goalConfirmation" |> member "__typename" |> to_string);
  (* Blank goalId -> GoalConfirmationRejected *)
  let blank_res =
    exec_api ~config
      "{ goalConfirmation(goalId: \"   \") { __typename ... on GoalConfirmationRejected { detail } } }"
  in
  Alcotest.(check string) "blank goalId typename" "GoalConfirmationRejected"
    (blank_res |> member "data" |> member "goalConfirmation" |> member "__typename" |> to_string);
  (* Unknown goalId -> GoalConfirmationRejected *)
  let missing_res =
    exec_api ~config
      "{ goalConfirmation(goalId: \"missing-goal\") { __typename } }"
  in
  Alcotest.(check string) "missing goalId typename" "GoalConfirmationRejected"
    (missing_res |> member "data" |> member "goalConfirmation" |> member "__typename" |> to_string);
  (* Create a real Goal and read confirmation with matching workspace precondition *)
  let measure = Goal_measure_fixture.done_when "All checks pass" in
  let goal, _, _ =
    match
      Goal_store.upsert_goal_with_events config
        ~actor:(Goal_event_row.Person "operator") ~id:"goal-confirm-1"
        ~title:"Confirm me" ~measure ~procedure:"Run checks" ~priority:1 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let masc_root = Filename.concat base_path Common.masc_dirname in
  let ready_res =
    exec_api ~config
      (Printf.sprintf
         {|{
             goalConfirmation(
               goalId: "goal-confirm-1",
               expectedBasePath: %S,
               expectedMascRoot: %S
             ) {
               __typename
               ... on GoalConfirmationReady {
                 inspectionOperatorId
                 runtimeInstanceId
                 goal { goalId criterionRevision title }
                 verification { goalId }
               }
             }
           }|}
         base_path masc_root)
  in
  Alcotest.(check int) "ready no errors" 0 (List.length (error_list ready_res));
  let gc = ready_res |> member "data" |> member "goalConfirmation" in
  Alcotest.(check string) "ready typename" "GoalConfirmationReady"
    (gc |> member "__typename" |> to_string);
  Alcotest.(check string) "ready goalId" goal.id
    (gc |> member "goal" |> member "goalId" |> to_string);
  Alcotest.(check string) "ready criterionRevision" goal.criterion_revision
    (gc |> member "goal" |> member "criterionRevision" |> to_string);
  Alcotest.(check bool) "inspectionOperatorId non-empty" true
    (String.length (gc |> member "inspectionOperatorId" |> to_string) > 0);
  Alcotest.(check bool) "verification is null before proof" true
    (gc |> member "verification" = `Null)
;;

(* ------------------------------------------------------------------------- *)
(* 3. Query.configSchema                                                     *)
(* ------------------------------------------------------------------------- *)

let test_config_schema_authz_redaction_and_targets () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller () in
  (* Worker lacks CanAdmin -> FORBIDDEN *)
  assert_forbidden "worker on configSchema"
    (exec_api ~config ~caller:worker
       "{ configSchema(target: \"runtime\") { __typename } }");
  (* Invalid target -> plain Failed error *)
  assert_failed_no_extensions "invalid configSchema target"
    (exec_api ~config "{ configSchema(target: \"bogus\") { __typename } }");
  (* Missing keeper -> ConfigSchemaNotFound *)
  let missing_keeper =
    exec_api ~config
      "{ configSchema(target: \"keeper:nonexistent\") { __typename ... on ConfigSchemaNotFound { detail } } }"
  in
  Alcotest.(check string) "missing keeper typename" "ConfigSchemaNotFound"
    (missing_keeper |> member "data" |> member "configSchema" |> member "__typename" |> to_string);
  (* Write runtime.toml with a secret key and verify redaction *)
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let secret_literal = "fixture-api-key-placeholder-99999" in
  let runtime_dir = Filename.dirname runtime_path in
  Fs_compat.mkdir_p runtime_dir;
  Fs_compat.save_file runtime_path
    (Printf.sprintf
       "[providers.demo]\nendpoint = \"https://api.example.com\"\n\n[providers.demo.credentials]\napi_key = %S\n"
       secret_literal);
  let rt_res =
    exec_api ~config
      {|{
          configSchema(target: "runtime") {
            __typename
            ... on ConfigSchemaDocument {
              target
              keeper
              fileExists
              fileSha256
              categories {
                categoryId
                category
                title
                fieldCount
                fields {
                  fullKey
                  fieldType
                  secret
                  currentValue {
                    __typename
                    ... on ConfigSecretValue { configured masked source }
                    ... on ConfigStringValue { value }
                  }
                }
              }
            }
          }
        }|}
  in
  Alcotest.(check int) "runtime configSchema no errors" 0 (List.length (error_list rt_res));
  let raw_response = Yojson.Safe.to_string rt_res in
  Alcotest.(check bool) "secret literal never appears in response" false
    (Re.execp (Re.compile (Re.str secret_literal)) raw_response);
  let doc = rt_res |> member "data" |> member "configSchema" in
  Alcotest.(check string) "runtime typename" "ConfigSchemaDocument"
    (doc |> member "__typename" |> to_string);
  Alcotest.(check string) "runtime target" "runtime" (doc |> member "target" |> to_string);
  Alcotest.(check bool) "runtime fileExists" true (doc |> member "fileExists" |> to_bool);
  (* keeper_create target succeeds *)
  let create_res =
    exec_api ~config
      "{ configSchema(target: \"keeper_create\") { __typename ... on ConfigSchemaDocument { target keeper fileExists } } }"
  in
  let cdoc = create_res |> member "data" |> member "configSchema" in
  Alcotest.(check string) "keeper_create typename" "ConfigSchemaDocument"
    (cdoc |> member "__typename" |> to_string);
  Alcotest.(check string) "keeper_create target" "keeper_create"
    (cdoc |> member "target" |> to_string)
;;

(* ------------------------------------------------------------------------- *)
(* 4. Query.taskHistoryPage & Query.taskInspection                           *)
(* ------------------------------------------------------------------------- *)

let test_task_history_page_and_inspection () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller () in
  let player = make_player_caller () in
  (* Player lacks CanReadState -> FORBIDDEN *)
  assert_forbidden "player on taskHistoryPage"
    (exec_api ~config ~caller:player
       "{ taskHistoryPage(taskId: \"t1\", limit: 10) { __typename } }");
  assert_forbidden "player on taskInspection"
    (exec_api ~config ~caller:player
       "{ taskInspection(taskId: \"t1\") { __typename } }");
  (* Invalid request & invalid cursor on taskHistoryPage *)
  let bad_limit =
    exec_api ~config ~caller:worker
      "{ taskHistoryPage(taskId: \"t1\", limit: 0) { __typename ... on TaskHistoryInvalidRequest { detail } } }"
  in
  Alcotest.(check string) "limit=0 typename" "TaskHistoryInvalidRequest"
    (bad_limit |> member "data" |> member "taskHistoryPage" |> member "__typename" |> to_string);
  let bad_cursor =
    exec_api ~config ~caller:worker
      "{ taskHistoryPage(taskId: \"t1\", limit: 10, cursor: \"not-a-valid-cursor\") { __typename ... on TaskHistoryInvalidCursor { detail } } }"
  in
  Alcotest.(check string) "bad cursor typename" "TaskHistoryInvalidCursor"
    (bad_cursor |> member "data" |> member "taskHistoryPage" |> member "__typename" |> to_string);
  (* A task audit event carries its dated store name, "events", on the wire.
     Exercise a populated page so the row source agrees with its file. *)
  let file = Filename.concat (Workspace.masc_dir config) "events/2026-11/05.jsonl" in
  Fs_compat.mkdir_p (Filename.dirname file);
  Out_channel.with_open_gen [ Open_creat; Open_append; Open_binary ] 0o600 file
    (fun ch ->
      output_string ch "{\"task_id\":\"audit-fixture\",\"seq\":1}\n";
      output_string ch "{\"task_id\":\"audit-fixture\",\"seq\":2}\n");
  let page =
    exec_api ~config ~caller:worker
      "{ taskHistoryPage(taskId: \"audit-fixture\", limit: 1) { ... on TaskHistoryPage { events { source file eventJson } nextCursor } } }"
    |> member "data" |> member "taskHistoryPage"
  in
  (match page |> member "events" |> to_list with
   | [ event ] ->
     Alcotest.(check string) "audit store" "events/2026-11/05.jsonl" (event |> member "file" |> to_string);
     Alcotest.(check string) "audit source" "AUDIT" (event |> member "source" |> to_string);
     Alcotest.(check int) "newest row first" 2
       (event |> member "eventJson" |> to_string |> Yojson.Safe.from_string |> member "seq" |> to_int)
   | [] | _ :: _ :: _ -> Alcotest.fail "expected exactly one audit event");
  Alcotest.(check bool) "a second audit row is available" true
    (page |> member "nextCursor" |> to_string <> "");
  (* Task inspection: blank -> InvalidRequest, missing -> NotObserved *)
  let blank_ti =
    exec_api ~config ~caller:worker
      "{ taskInspection(taskId: \"   \") { __typename } }"
  in
  Alcotest.(check string) "blank taskInspection typename" "TaskInspectionInvalidRequest"
    (blank_ti |> member "data" |> member "taskInspection" |> member "__typename" |> to_string);
  let missing_ti =
    exec_api ~config ~caller:worker
      "{ taskInspection(taskId: \"task-missing\") { __typename ... on TaskInspectionNotObserved { schema taskId } } }"
  in
  let mti = missing_ti |> member "data" |> member "taskInspection" in
  Alcotest.(check string) "missing taskInspection typename" "TaskInspectionNotObserved"
    (mti |> member "__typename" |> to_string);
  Alcotest.(check string) "missing schema" "masc.task-inspection/v1"
    (mti |> member "schema" |> to_string);
  (* Add a real backlog task and inspect it *)
  let task_id =
    match
      Workspace.add_task_with_result config ~title:"Inspectable task" ~priority:2
        ~description:"verify taskInspection"
    with
    | Ok created -> created.task_id
    | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
  in
  let found_ti =
    exec_api ~config ~caller:worker
      (Printf.sprintf
         {|{
             taskInspection(taskId: %S) {
               __typename
               ... on TaskInspectionBacklog {
                 schema
                 taskId
                 task { id taskId title priority }
               }
             }
           }|}
         task_id)
  in
  Alcotest.(check int) "found taskInspection no errors" 0 (List.length (error_list found_ti));
  let fti = found_ti |> member "data" |> member "taskInspection" in
  Alcotest.(check string) "found taskInspection typename" "TaskInspectionBacklog"
    (fti |> member "__typename" |> to_string);
  Alcotest.(check string) "found task title" "Inspectable task"
    (fti |> member "task" |> member "title" |> to_string)
;;

let () =
  Alcotest.run "graphql_ops_core"
    [ ( "memory_diff"
      , [ Alcotest.test_case "world, keeper, privacy, validation" `Quick
            test_memory_diff_world_keeper_and_privacy
        ] )
    ; ( "goal_confirmation"
      , [ Alcotest.test_case "authz, preconditions, and ready read" `Quick
            test_goal_confirmation_authz_preconditions_and_read
        ] )
    ; ( "config_schema"
      , [ Alcotest.test_case "authz, secret redaction, and targets" `Quick
            test_config_schema_authz_redaction_and_targets
        ] )
    ; ( "task_history_and_inspection"
      , [ Alcotest.test_case "history page validation and task inspection" `Quick
            test_task_history_page_and_inspection
        ] )
    ]
;;
