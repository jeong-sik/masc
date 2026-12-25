(** Contract tests for standalone [Graphql_ops_core]:
    - [Query.memoryDiff]
    - [Query.goalConfirmation]
    - [Query.configSchema]
    - [Query.taskInspection]
    - [Task.history], read through the Task that [taskInspection] returns

    Verifies RBAC ([CanReadState] vs [CanAdmin], [FORBIDDEN] extensions vs
    plain [Failed] input/config errors), per-Keeper privacy on [memoryDiff],
    workspace precondition and transactional proof binding on
    [goalConfirmation], secret redaction and target validation on
    [configSchema], backlog/unobserved/invalid-id observations on
    [taskInspection], and the Relay connection contract of [Task.history]. *)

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
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.clear_fs ();
      remove_tree base_path)
    (fun () ->
      Masc_test_deps.with_workspace base_path @@ fun () ->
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
    Masc_test_graphql.handle_query ~config ~caller ?reads_keeper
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
                  numberUnit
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
  let unit_of full_key =
    doc |> member "categories" |> to_list
    |> List.concat_map (fun category -> category |> member "fields" |> to_list)
    |> List.find_opt (fun field -> String.equal (field |> member "fullKey" |> to_string) full_key)
    |> Option.map (fun field -> field |> member "numberUnit" |> to_string_option)
  in
  Alcotest.(check (option (option string))) "a heartbeat interval repeats in seconds"
    (Some (Some "SECONDS_BETWEEN")) (unit_of "heartbeat.interval_sec");
  Alcotest.(check (option (option string))) "a lane wait lasts seconds"
    (Some (Some "SECONDS")) (unit_of "turn.lane_admission_wait_budget_sec");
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
(* 4. Query.taskInspection                                                   *)
(* ------------------------------------------------------------------------- *)

let test_task_inspection () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller () in
  let player = make_player_caller () in
  (* Player lacks CanReadState -> FORBIDDEN *)
  assert_forbidden "player on taskInspection"
    (exec_api ~config ~caller:player
       "{ taskInspection(taskId: \"t1\") { __typename } }");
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

(* ------------------------------------------------------------------------- *)
(* 5. Task.history                                                           *)
(* ------------------------------------------------------------------------- *)

(* The connection contract a Relay client pages by
   (relay.dev/graphql/connections.htm): every edge cursor continues after its
   event, endCursor is the last edge's cursor, hasNextPage says whether
   another event follows, and a store that changed under a cursor is the
   connection's problem. *)
let add_history_task config =
  match
    Workspace.add_task_with_result config ~title:"Task with history" ~priority:2
      ~description:"read its history as a connection"
  with
  | Ok created -> created.task_id
  | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
;;

(* Writes one dated file of a history store, one line per row. *)
let write_history_file config relative lines =
  let path = Filename.concat (Workspace.masc_dir config) relative in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_gen
    [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600 path
    (fun ch -> List.iter (fun line -> output_string ch (line ^ "\n")) lines)
;;

(* The file and first byte of each row [write_history_file] wrote there. *)
let row_starts relative lines =
  List.rev
    (snd
       (List.fold_left
          (fun (at, starts) line -> at + String.length line + 1, (relative, at) :: starts)
          (0, []) lines))
;;

let audit_row ~task_id seq =
  Yojson.Safe.to_string (`Assoc [ "task_id", `String task_id; "seq", `Int seq ])
;;

let activity_row ~task_id seq =
  Yojson.Safe.to_string
    (`Assoc
      [ "seq", `Int seq
      ; "ts_ms", `Int 1_793_900_000_000
      ; "ts_iso", `String "2026-11-06T00:00:00Z"
      ; "kind", `String "task.started"
      ; "actor", `Null
      ; "subject", `Assoc [ "kind", `String "task"; "id", `String task_id ]
      ; "payload", `Assoc [ "task_id", `String task_id ]
      ; "tags", `List []
      ])
;;

(* [Task.history] of a backlog Task, or the messages of its field errors. *)
let read_history ~config ~task_id ?after first =
  let open Yojson.Safe.Util in
  let after_arg =
    match after with
    | None -> ""
    | Some cursor -> ", after: " ^ Yojson.Safe.to_string (`String cursor)
  in
  let json =
    exec_api ~config ~caller:(make_worker_caller ())
      (Printf.sprintf
         {|{ taskInspection(taskId: %s) { ... on TaskInspectionBacklog { task {
              history(first: %d%s) {
                edges { cursor node { source file offset eventJson } }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                problem { __typename ... on TaskHistoryInvalidEvent { file offset } }
              } } } } }|}
         (Yojson.Safe.to_string (`String task_id))
         first after_arg)
  in
  match error_list json with
  | [] ->
    Ok (json |> member "data" |> member "taskInspection" |> member "task" |> member "history")
  | errors -> Error (List.map (fun error -> error |> member "message" |> to_string) errors)
;;

let history_page ~config ~task_id ?after first =
  match read_history ~config ~task_id ?after first with
  | Ok history -> history
  | Error messages ->
    Alcotest.failf "history(first: %d) answered: %s" first (String.concat "; " messages)
;;

let history_edges history = Yojson.Safe.Util.(history |> member "edges" |> to_list)

let history_cursors history =
  List.map (fun edge -> Yojson.Safe.Util.(edge |> member "cursor" |> to_string))
    (history_edges history)
;;

(* Each event as its source and the [seq] of its row. *)
let history_events history =
  let open Yojson.Safe.Util in
  List.map
    (fun edge ->
      let node = member "node" edge in
      ( node |> member "source" |> to_string
      , node |> member "eventJson" |> to_string |> Yojson.Safe.from_string
        |> member "seq" |> to_int ))
    (history_edges history)
;;

(* Each event as the file and byte its row starts at. *)
let history_locations history =
  let open Yojson.Safe.Util in
  List.map
    (fun edge ->
      let node = member "node" edge in
      node |> member "file" |> to_string, node |> member "offset" |> to_int)
    (history_edges history)
;;

let history_page_info history field =
  Yojson.Safe.Util.(history |> member "pageInfo" |> member field)
;;

let history_has_next history =
  Yojson.Safe.Util.to_bool (history_page_info history "hasNextPage")
;;

let history_end_cursor history =
  Yojson.Safe.Util.to_string_option (history_page_info history "endCursor")
;;

let history_problem history = Yojson.Safe.Util.member "problem" history

let test_task_history_connection () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  (* Two stores on two days, so the cursors below cross from one file to the
     other. *)
  let newest_file = "activity-events/2026-11/06.jsonl" in
  let newest_rows = List.map (activity_row ~task_id) [ 11; 12 ] in
  let audit_file = "events/2026-11/05.jsonl" in
  let audit_rows = List.map (audit_row ~task_id) [ 1; 2; 3 ] in
  write_history_file config newest_file newest_rows;
  write_history_file config audit_file audit_rows;
  let page = history_page ~config ~task_id in
  let all = page 100 in
  let all_cursors = history_cursors all in
  Alcotest.(check (list (pair string int))) "every event, newest file and row first"
    [ "ACTIVITY", 12; "ACTIVITY", 11; "AUDIT", 3; "AUDIT", 2; "AUDIT", 1 ]
    (history_events all);
  Alcotest.(check (list (pair string int))) "each event names its file and row start"
    (List.rev (row_starts newest_file newest_rows) @ List.rev (row_starts audit_file audit_rows))
    (history_locations all);
  Alcotest.(check bool) "one page holds every event" false (history_has_next all);
  Alcotest.(check bool) "forward reads report no previous page" false
    (history_page_info all "hasPreviousPage" |> to_bool);
  Alcotest.(check bool) "a full read has no problem" true (history_problem all = `Null);
  Alcotest.(check (option string)) "startCursor is the first edge's cursor"
    (List.nth_opt all_cursors 0)
    (history_page_info all "startCursor" |> to_string_option);
  Alcotest.(check (option string)) "endCursor is the last edge's cursor"
    (List.nth_opt (List.rev all_cursors) 0)
    (history_end_cursor all);
  (* Pages of one event: following endCursor visits every event once, and the
     page that says there is no next page still holds the last event. *)
  let rec walk after visited =
    let p = page ?after 1 in
    let visited = List.rev_append (history_cursors p) visited in
    if history_has_next p
    then walk (history_end_cursor p) visited
    else List.rev visited, List.length (history_edges p)
  in
  let walked, last_page_edges = walk None [] in
  Alcotest.(check (list string)) "endCursor walks every event" all_cursors walked;
  Alcotest.(check int) "no empty page after the last event" 1 last_page_edges;
  (* Every edge cursor, taken from one big page, continues after its event.
     Nothing is older than the last one, and that is an empty page, not a
     problem. *)
  List.iteri
    (fun i cursor ->
      let next = page ~after:cursor 1 in
      Alcotest.(check (list string))
        (Printf.sprintf "after edge %d" i)
        (Option.to_list (List.nth_opt all_cursors (i + 1)))
        (history_cursors next);
      Alcotest.(check bool) (Printf.sprintf "no problem after edge %d" i) true
        (history_problem next = `Null);
      Alcotest.(check bool) (Printf.sprintf "no previous page after edge %d" i) false
        (history_page_info next "hasPreviousPage" |> to_bool))
    all_cursors;
  let none = page 0 in
  Alcotest.(check int) "first: 0 has no edges" 0 (List.length (history_edges none));
  Alcotest.(check bool) "first: 0 still sees the events" true (history_has_next none);
  Alcotest.(check (option string)) "first: 0 has no endCursor" None (history_end_cursor none);
  let refused label ?after first refusal =
    match read_history ~config ~task_id ?after first with
    | Ok _ -> Alcotest.failf "%s: expected a field error" label
    | Error messages ->
      Alcotest.(check (list string)) label
        [ Graphql_task_history.refusal_message refusal ] messages
  in
  let foreign_cursor = "not-a-history-cursor" in
  refused "negative first" (-1) Graphql_task_history.Negative_first;
  refused "an after that is not a history cursor" ~after:foreign_cursor 1
    Graphql_task_history.Not_a_history_cursor;
  (* A page is charged by the size it asks for, before it is read: this one
     is refused for its size and not for its cursor. *)
  (match
     read_history ~config ~task_id ~after:foreign_cursor (Int32.to_int Int32.max_int)
   with
   | Error [ message ]
     when String.starts_with ~prefix:"GraphQL entity edge resolution limit exceeded"
            message -> ()
   | Error messages ->
     Alcotest.failf "expected the edge limit, got: %s" (String.concat "; " messages)
   | Ok _ -> Alcotest.fail "a page past the request's edge limit was read");
  (* Truncating the file under a cursor: the next page is a problem with no
     edges and no next page, not a field error. *)
  let first_cursor =
    match all_cursors with
    | cursor :: _ -> cursor
    | [] -> Alcotest.fail "the history has no events"
  in
  write_history_file config newest_file [];
  let changed = page ~after:first_cursor 1 in
  Alcotest.(check string) "a changed store is the problem" "TaskHistorySourceChanged"
    (history_problem changed |> member "__typename" |> to_string);
  Alcotest.(check int) "no edges next to the problem" 0 (List.length (history_edges changed));
  Alcotest.(check bool) "no next page after the problem" false (history_has_next changed)
;;

(* A row that is not an event stops every page that reaches it. A full page
   before it keeps its events and says there is more; a page it stops holds
   only the problem. *)
let test_task_history_damaged_row () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  let damaged_file = "events/2026-11/04.jsonl" in
  write_history_file config damaged_file [ "{torn" ];
  write_history_file config "events/2026-11/05.jsonl"
    (List.map (audit_row ~task_id) [ 1; 2 ]);
  let page = history_page ~config ~task_id in
  let names_the_damaged_row label history =
    Alcotest.(check string) label
      (Yojson.Safe.to_string
         (`Assoc
           [ "__typename", `String "TaskHistoryInvalidEvent"
           ; "file", `String damaged_file
           ; "offset", `Int 0
           ]))
      (Yojson.Safe.to_string (history_problem history));
    Alcotest.(check int) (label ^ ", with no edges") 0 (List.length (history_edges history));
    Alcotest.(check bool) (label ^ ", with no next page") false (history_has_next history)
  in
  let sound = page 2 in
  Alcotest.(check (list (pair string int))) "the page before the damaged row"
    [ "AUDIT", 2; "AUDIT", 1 ] (history_events sound);
  Alcotest.(check bool) "it has no problem of its own" true (history_problem sound = `Null);
  Alcotest.(check bool) "it says there is more" true (history_has_next sound);
  names_the_damaged_row "the next page" (page ?after:(history_end_cursor sound) 2);
  (* Its two events were read, but a page of three cannot be filled. *)
  names_the_damaged_row "a page past the damaged row" (page 3);
  names_the_damaged_row "a page of no events that looks ahead at it"
    (page ?after:(history_end_cursor sound) 0)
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
    ; ( "task_inspection"
      , [ Alcotest.test_case "validation and a backlog task" `Quick test_task_inspection ] )
    ; ( "task_history"
      , [ Alcotest.test_case "pages by edge cursors and reports a changed store" `Quick
            test_task_history_connection
        ; Alcotest.test_case "a damaged row fails only the page that needs it" `Quick
            test_task_history_damaged_row
        ] )
    ]
;;
