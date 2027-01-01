(** Contract tests for standalone [Graphql_ops_core] and [Graphql_memory_diff]:
    - [Query.worldMemoryDiff]
    - [Query.keeperMemoryDiff]
    - [Query.configSchema]
    - [Query.taskInspection]
    - [Task.history] and [runPlan] under [taskInspection]

    Verifies RBAC ([CanReadState] vs [CanAdmin], [FORBIDDEN] extensions vs
    plain [Failed] input/config errors), per-Keeper privacy on
    [keeperMemoryDiff], secret redaction and target validation on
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
(* 1. Query.worldMemoryDiff and Query.keeperMemoryDiff                       *)
(* ------------------------------------------------------------------------- *)

let write_world_claim ~base_path claim =
  let scope = "workspace" in
  let fact_id =
    match World_memory_types.scope_of_string scope with
    | Ok scope -> World_memory_types.fact_id_of_claim ~scope ~claim
    | Error detail -> Alcotest.fail detail
  in
  match
    World_memory_facts.put ~base_path ~now:100. ~actor:"alpha" ~fact_id ~claim
      ~category:Keeper_memory_os_types.Fact ~facets:[] ~scope
      ~provenance:(Proposed_by { keeper_id = "alpha"; source_fact_ids = []; board_threads = [] })
      ~lifecycle:Working
  with
  | Ok (_ : World_memory_types.world_fact) -> fact_id
  | Error error -> Alcotest.fail (World_memory_db.error_to_string error)
;;

let test_world_memory_diff () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let caller = make_worker_caller () in
  assert_forbidden "player on worldMemoryDiff"
    (exec_api ~config ~caller:(make_player_caller ()) "{ worldMemoryDiff { __typename } }");
  let read_by keeper =
    exec_api ~config ~caller ~reads_keeper:(String.equal keeper)
      {|{
          worldMemoryDiff(fromRev: 1) {
            ... on WorldMemoryDiff {
              storeState totalClaimsNow observerLimits { questionChars excerptChars }
              changes { ... on WorldMemoryDiffClaimChange {
                kind claimId claim currentRef { claimId revision category }
              } }
            }
          }
        }|}
    |> member "data"
    |> member "worldMemoryDiff"
  in
  Alcotest.(check string) "no database" "MISSING" (read_by "alpha" |> member "storeState" |> to_string);
  let claim_id = write_world_claim ~base_path "the build is green" in
  let hidden = read_by "beta" in
  Alcotest.(check string) "empty for this reader, but the store exists" "AVAILABLE"
    (hidden |> member "storeState" |> to_string);
  Alcotest.(check (pair int int)) "a reader who may not read the writer: no claim, no change"
    (0, 0)
    ( hidden |> member "totalClaimsNow" |> to_int
    , hidden |> member "changes" |> to_list |> List.length );
  let diff = read_by "alpha" in
  Alcotest.(check int) "claims now" 1 (diff |> member "totalClaimsNow" |> to_int);
  let limits = diff |> member "observerLimits" in
  Alcotest.(check (pair int int)) "limits without another read"
    (World_observer_limits.question_chars, World_observer_limits.excerpt_chars)
    (limits |> member "questionChars" |> to_int, limits |> member "excerptChars" |> to_int);
  let active = diff |> member "changes" |> to_list |> List.hd |> member "currentRef" in
  Alcotest.(check (triple string int string)) "the current reference is this reader's"
    (claim_id, 1, "fact")
    (active |> member "claimId" |> to_string, active |> member "revision" |> to_int,
     active |> member "category" |> to_string);
  Alcotest.(check (list (list string))) "the write is the one change"
    [ [ "ADDED"; claim_id; "the build is green" ] ]
    (diff
     |> member "changes"
     |> to_list
     |> List.map (fun change ->
       List.map
         (fun name -> change |> member name |> to_string)
         [ "kind"; "claimId"; "claim" ]));
  let stored = function
    | Ok value -> value
    | Error error -> Alcotest.fail (World_memory_db.error_to_string error)
  in
  let other = write_world_claim ~base_path "the build is red" in
  let edge = World_memory_facts.add_edge ~base_path ~now:101. ~actor:"alpha"
      ~from_fact_id:other ~to_fact_id:claim_id ~kind:Contradicts ~reason:"two runs"
    |> stored in
  let edit ~scope claim =
    World_memory_facts.put ~base_path ~now:102. ~actor:"alpha" ~fact_id:other ~claim
      ~category:Keeper_memory_os_types.Fact ~facets:[] ~scope ~lifecycle:Working
      ~provenance:(Proposed_by { keeper_id = "alpha"; source_fact_ids = []; board_threads = [] })
    |> stored
  in
  let _ = edit ~scope:"workspace" "the build is pending" in
  let read_edge () =
    exec_api ~config ~caller ~reads_keeper:(String.equal "alpha")
      (Printf.sprintf {|{
        worldMemoryDiff(fromRev: %d, toRev: %d) {
          ... on WorldMemoryDiff {
            changes { ... on WorldMemoryDiffAddedEdge {
              fromFactId currentRef { claimId revision } endpoints { toFactId fromClaim toClaim kind reason }
              replacement { predecessorClaim }
            } }
          }
        }
      }|} edge.created_seq edge.created_seq)
    |> member "data" |> member "worldMemoryDiff" |> member "changes" |> to_list
  in
  (match read_edge () with
   | [ row ] ->
     Alcotest.(check string) "from the same fact" other (member "fromFactId" row |> to_string);
     Alcotest.(check bool) "no replacement" true (member "replacement" row = `Null);
     let current = member "currentRef" row in
     Alcotest.(check (pair string int)) "the later revision is linked without changing the historical text"
       (other, 2) (member "claimId" current |> to_string, member "revision" current |> to_int);
     let pair = member "endpoints" row in
     Alcotest.(check (pair string string)) "the relation is readable independently of the map"
       ("CONTRADICTS", "two runs")
       (member "kind" pair |> to_string, member "reason" pair |> to_string);
     Alcotest.(check (list string)) "the two sentences when linked"
       [ claim_id; "the build is red"; "the build is green" ]
       (List.map (fun name -> member name pair |> to_string) [ "toFactId"; "fromClaim"; "toClaim" ])
   | _ -> Alcotest.fail "missing dated relation");
  let _ = edit ~scope:"keeper:alpha" "no longer shared" in
  Alcotest.(check bool) "the historical pair goes away with either fact" true (read_edge () = []);
  List.iter
    (fun (label, arguments) ->
      assert_failed_no_extensions label
        (exec_api ~config ~caller
           (Printf.sprintf "{ worldMemoryDiff(%s) { __typename } }" arguments)))
    [ "a window with a revision", "window: WINDOW_24H, fromRev: 1"
    ; "an end without a start", "toRev: 5"
    ; "an end before its start", "fromRev: 5, toRev: 2"
    ; "a start below zero", "fromRev: -1"
    ]
;;

let test_keeper_memory_diff_is_private () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let ask ~reads_keeper =
    exec_api ~config ~caller:(make_worker_caller ()) ~reads_keeper
      {|{
          keeperMemoryDiff(keeper: "alpha", window: WINDOW_7D) {
            __typename
            ... on KeeperMemoryDiff {
              totalFactsNow
              writerStatus { ... on KeeperMemoryWriterAbsence { reason } }
            }
          }
        }|}
  in
  assert_forbidden "a Keeper the caller may not read"
    (ask ~reads_keeper:(fun _ -> false));
  let diff =
    ask ~reads_keeper:(String.equal "alpha")
    |> member "data"
    |> member "keeperMemoryDiff"
  in
  Alcotest.(check string) "the Keeper's diff" "KeeperMemoryDiff"
    (diff |> member "__typename" |> to_string);
  Alcotest.(check int) "a Keeper without facts" 0 (diff |> member "totalFactsNow" |> to_int);
  Alcotest.(check string) "this process runs no writers" "NONE_IN_PROCESS"
    (diff |> member "writerStatus" |> member "reason" |> to_string)
;;

(* ------------------------------------------------------------------------- *)
(* 2. Query.configSchema                                                     *)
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
(* 3. Query.taskInspection                                                   *)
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
      "{ taskInspection(taskId: \"task-missing\") { __typename ... on TaskInspectionNotObserved { taskId } } }"
  in
  let mti = missing_ti |> member "data" |> member "taskInspection" in
  Alcotest.(check string) "missing taskInspection typename" "TaskInspectionNotObserved"
    (mti |> member "__typename" |> to_string);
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
(* 4. Task plans and history                                                  *)
(* ------------------------------------------------------------------------- *)

let add_history_task config =
  match
    Workspace.add_task_with_result config ~title:"Task with history" ~priority:2
      ~description:"read its history as a connection"
  with
  | Ok created -> created.task_id
  | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
;;

let inspect_plan ~config ~caller ~task_id ?revision () =
  let argument =
    match revision with
    | None -> ""
    | Some number -> Printf.sprintf "(revision: %S)" number
  in
  let selection =
    Printf.sprintf
      {|runPlan%s {
          __typename
          ... on TaskPlanNotStarted { taskId }
          ... on TaskPlanRevision { taskId revision previousRevision plan updatedAt }
          ... on TaskPlanUnavailable { taskId reason }
        }|} argument
  in
  exec_api ~config ~caller
    (Printf.sprintf
       {|{ taskInspection(taskId: %S) {
          __typename
          ... on TaskInspectionBacklog { %s }
          ... on TaskInspectionArchive { %s }
       } }|} task_id selection selection)
;;

let require_saved = function
  | Ok (_ : Run_eio.run_record) -> ()
  | Error detail -> Alcotest.fail (Run_eio.error_to_string detail)
;;

let test_read_committed_plan () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  let worker = make_worker_caller () in
  let read_only =
    let permission_set_id =
      match Authz_types.Permission_set_id.of_string "ps-task-plan-read-only" with
      | Ok id -> id
      | Error _ -> Alcotest.fail "invalid test permission set"
    in
    { worker with Auth_gate.narrowing =
        Auth.Narrowed_by
          { permission_set_id; name = "read-only";
            permissions = Authz_permission_set_event.Permissions.of_list [ Masc_domain.CanReadState ] } }
  in
  let read_only_pat =
    let open Authz_types in
    { worker with Auth_gate.pat_binding =
        Pat_binding.Pat
          { Pat_scope.scope =
              { Authorization_scope.runtimes = Runtime_scope.all
              ; channels = Channel_scope.all
              ; allowed_effects = Effect_scope.only (Effect.Set.singleton Effect.Read_state) }
          ; expires_at = None } }
  in
  let check_denied caller =
    let ordinary =
      exec_api ~config ~caller
        (Printf.sprintf "{ taskInspection(taskId: %S) { __typename } }" task_id)
    in
    Alcotest.(check int) "can read task detail" 0 (List.length (error_list ordinary));
    assert_forbidden "cannot also read its plan"
      (inspect_plan ~config ~caller ~task_id ())
  in
  let inspect ?revision expected =
    let answer = inspect_plan ~config ~caller:worker ~task_id ?revision () in
    Alcotest.(check int) "typed plan answer" 0 (List.length (error_list answer));
    let open Yojson.Safe.Util in
    let row = answer |> member "data" |> member "taskInspection" in
    Alcotest.(check string) "task location" expected (member "__typename" row |> to_string);
    let plan = member "runPlan" row in
    Alcotest.(check string) "same task" task_id (member "taskId" plan |> to_string);
    plan
  in
  let backlog = "TaskInspectionBacklog" in
  let current_path = Run_eio.run_json_path config task_id in
  let empty = inspect backlog in
  Alcotest.(check string) "no plan" "TaskPlanNotStarted"
    Yojson.Safe.Util.(empty |> member "__typename" |> to_string);
  Alcotest.(check bool) "reading starts no run" false (Sys.file_exists current_path);
  require_saved (Run_eio.init config ~task_id ~agent_name:(Some "author"));
  let save text = require_saved (Run_eio.update_plan config ~task_id ~revise:(Fun.const text)) in
  save "first\nplan";
  save "second";
  let before = Fs_compat.load_file current_path in
  let check_plan (row : Yojson.Safe.t) number previous text =
    let open Yojson.Safe.Util in
    Alcotest.(check string) "requested plan" text (row |> member "plan" |> to_string);
    Alcotest.(check string) "exact number" number (row |> member "revision" |> to_string);
    Alcotest.(check (option string)) "previous number" previous
      (row |> member "previousRevision" |> to_string_option)
  in
  List.iter check_denied [ read_only; read_only_pat ];
  check_plan (inspect backlog) "2" (Some "1") "second";
  check_plan (inspect ~revision:"1" backlog) "1" (Some "0") "first\nplan";
  check_plan (inspect ~revision:"0" backlog) "0" None "";
  List.iter (fun (revision, reason) ->
      let row = inspect ~revision backlog in
      Alcotest.(check string) "no substitution" reason
        Yojson.Safe.Util.(row |> member "reason" |> to_string))
    [ "3", "REVISION_NOT_FOUND"; "-1", "INVALID_REVISION"; "01", "INVALID_REVISION" ];
  Alcotest.(check string) "inspection did not restore a revision" before
    (Fs_compat.load_file current_path);
  let tasks = Workspace_backlog.read_backlog config in
  (match Workspace_task_id.append_archive_tasks config tasks.tasks with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Workspace_backlog.write_backlog config { tasks with tasks = [] };
  let archive = "TaskInspectionArchive" in
  List.iter check_denied [ read_only; read_only_pat ];
  check_plan (inspect ~revision:"1" archive) "1" (Some "0") "first\nplan";
  Fs_compat.save_file current_path "{}";
  let unreadable = inspect archive in
  Alcotest.(check string) "no fabricated plan on corruption" "UNREADABLE"
    Yojson.Safe.Util.(unreadable |> member "reason" |> to_string);
  Alcotest.(check string) "damaged record is untouched" "{}" (Fs_compat.load_file current_path)
;;

let test_plan_without_task () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let deleted = add_history_task config in
  (match Workspace.delete_task_r config ~task_id:deleted with
   | Ok Workspace.Task_deleted -> ()
   | Ok (Workspace.Task_already_absent | Workspace.Task_delete_cleanup_failed _) ->
       Alcotest.fail "expected a deletion receipt"
   | Error detail -> Alcotest.fail (Masc_domain.show_masc_error detail));
  let check (task_id, expected) =
    (* The run store can hold a plan independently of the task backlog. *)
    require_saved (Run_eio.init config ~task_id ~agent_name:None);
    require_saved (Run_eio.update_plan config ~task_id ~revise:(Fun.const "orphan plan"));
    let result = inspect_plan ~config ~caller:(make_worker_caller ()) ~task_id () in
    Alcotest.(check int) "inspection succeeded" 0 (List.length (error_list result));
    let open Yojson.Safe.Util in
    let row = result |> member "data" |> member "taskInspection" in
    Alcotest.(check string) "no task to inspect" expected (row |> member "__typename" |> to_string);
    Alcotest.(check bool) "plan not returned" false (List.mem_assoc "runPlan" (to_assoc row))
  in
  List.iter check
    [ deleted, "TaskInspectionDeletionRecorded"; "task-805", "TaskInspectionNotObserved" ]
;;

(* One day of the Task ledger, one line per row. *)
let ledger_day_path config ~day =
  let month =
    Filename.concat (Dated_jsonl.Store.dir (Workspace.task_ledger config)) "2026-11"
  in
  Fs_compat.mkdir_p month;
  Filename.concat month (Printf.sprintf "%02d.jsonl" day)
;;

let write_ledger_day config ~day lines =
  Fs_compat.save_file (ledger_day_path config ~day)
    (String.concat "" (List.map (fun line -> line ^ "\n") lines))
;;

let transition ~task_id n =
  Printf.sprintf {|{"type":"task_transition","task":"%s","n":%d}|} task_id n
;;

let verdict ~task_id n =
  Printf.sprintf {|{"type":"task_completion_verdict","task_id":"%s","n":%d}|} task_id n
;;

let change_number row = Yojson.Safe.Util.(row |> member "n" |> to_int)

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
                edges { cursor node { eventJson } }
                pageInfo { hasNextPage startCursor endCursor }
                unreadableRows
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

let history_changes history =
  let open Yojson.Safe.Util in
  List.map
    (fun edge ->
      edge |> member "node" |> member "eventJson" |> to_string |> Yojson.Safe.from_string
      |> change_number)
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

let write_two_days config ~task_id =
  write_ledger_day config ~day:5
    [ transition ~task_id 1; transition ~task_id:"another-task" 100; transition ~task_id 2 ];
  write_ledger_day config ~day:6
    [ verdict ~task_id 3; verdict ~task_id:"another-task" 101; transition ~task_id 4 ]
;;

let test_task_history_connection () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  write_two_days config ~task_id;
  let page = history_page ~config ~task_id in
  let all = page 100 in
  Alcotest.(check (list int)) "this Task's changes, newest first" [ 4; 3; 2; 1 ]
    (history_changes all);
  Alcotest.(check bool) "one page holds them all" false (history_has_next all);
  let rec walk after visited =
    let p = page ?after 1 in
    let visited = List.rev_append (history_changes p) visited in
    if history_has_next p
    then walk (history_end_cursor p) visited
    else List.rev visited, List.length (history_edges p)
  in
  let walked, last_page_edges = walk None [] in
  Alcotest.(check (list int)) "endCursor walks every change" [ 4; 3; 2; 1 ] walked;
  Alcotest.(check int) "no empty page after the last change" 1 last_page_edges;
  let first_page = page 2 in
  write_ledger_day config ~day:7 [ transition ~task_id 5 ];
  Alcotest.(check (list int)) "a change recorded between two pages moves neither" [ 2; 1 ]
    (history_changes (page ?after:(history_end_cursor first_page) 2));
  Alcotest.(check (list string)) "a change keeps its cursor"
    (history_cursors all)
    (List.tl (history_cursors (page 100)));
  write_ledger_day config ~day:5
    [ transition ~task_id 1; transition ~task_id:"another-task" 100
    ; transition ~task_id 2; transition ~task_id 6 ];
  Alcotest.(check (list int)) "a restored row in an older day can still be paged in"
    [ 6; 2; 1 ] (history_changes (page ?after:(history_end_cursor first_page) 10));
  Alcotest.(check (option string)) "a restored older row leaves the current anchor intact"
    (history_end_cursor first_page) (history_end_cursor (page 3));
  let is_refused label ?after first =
    match read_history ~config ~task_id ?after first with
    | Error [ _ ] -> ()
    | Error messages -> Alcotest.failf "%s: %s" label (String.concat "; " messages)
    | Ok _ -> Alcotest.failf "%s: expected a field error" label
  in
  is_refused "negative first" (-1);
  is_refused "an after that is not a history cursor" ~after:"not-a-history-cursor" 1;
  (* A page is charged by the size it asks for, before it is read. *)
  (match read_history ~config ~task_id (Int32.to_int Int32.max_int) with
   | Error [ message ]
     when String.starts_with ~prefix:"GraphQL entity edge resolution limit exceeded"
            message -> ()
   | Error messages ->
     Alcotest.failf "expected the edge limit, got: %s" (String.concat "; " messages)
   | Ok _ -> Alcotest.fail "a page past the request's edge limit was read");
  Alcotest.(check int) "every row was read" 0 (all |> member "unreadableRows" |> to_int)
;;

let test_task_history_damaged_ledger () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  write_ledger_day config ~day:5 [ transition ~task_id 1; "{torn"; transition ~task_id 2 ];
  let history = history_page ~config ~task_id 10 in
  Alcotest.(check (list int)) "the changes around the damaged row" [ 2; 1 ]
    (history_changes history);
  Alcotest.(check int) "and word of it" 1 (history |> member "unreadableRows" |> to_int);
  let ledger = Dated_jsonl.Store.dir (Workspace.task_ledger config) in
  Fs_compat.remove_tree ledger;
  Fs_compat.save_file ledger "not a folder";
  match read_history ~config ~task_id 10 with
  | Error [ _ ] -> ()
  | Error messages -> Alcotest.failf "one error: %s" (String.concat "; " messages)
  | Ok _ -> Alcotest.fail "a ledger that does not read looks like a Task nothing happened to"
;;

let check_ledger config ~task_id ?verification_id ~unreadable expected =
  match Task.History.read ?verification_id config ~task_id with
  | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  | Ok { changes; unreadable_rows } ->
    Alcotest.(check int) "all damaged rows remain visible" unreadable unreadable_rows;
    Alcotest.(check (list int)) "only this request's rows" expected
      (List.map change_number changes)
;;

let append_line path line =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path
    (fun channel -> output_string channel (line ^ "\n"))
;;

let test_task_history_sparse_reads () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  let path = ledger_day_path config ~day:3 in
  let decision verification n =
    Printf.sprintf
      {|{"type":"task_completion_verdict","task_id":"%s","verification_id":"%s","n":%d}|}
      task_id verification n
  in
  write_ledger_day config ~day:3 [ transition ~task_id:"other" 9; "{bad" ];
  write_ledger_day config ~day:6 [ decision "v1" 1; decision "v2" 2 ];
  let opens = ref 0 in
  Dated_jsonl.For_testing.with_before_file_open ~path ~before_open:(fun () -> incr opens)
  @@ fun () ->
  let exact verification_id = check_ledger config ~task_id ~verification_id ~unreadable:1 in
  exact "v1" [ 1 ];
  Alcotest.(check int) "the first read inspected the older day" 1 !opens;
  exact "v2" [ 2 ];
  let history = history_page ~config ~task_id 10 in
  Alcotest.(check (list int)) "the screen sees both decisions" [ 2; 1 ]
    (history_changes history);
  Alcotest.(check int) "the screen sees the damage" 1
    Yojson.Safe.Util.(history |> member "unreadableRows" |> to_int);
  Alcotest.(check int) "neither reader reopened the unrelated file" 1 !opens;
  check_ledger config ~task_id:"other" ~unreadable:1 [ 9 ];
  Alcotest.(check int) "another Task still reads that file" 2 !opens;
  append_line path
    (Printf.sprintf
       {|{"type":"task_transition","task":"%s","verification_id":"v2","n":3}|} task_id);
  exact "v2" [ 2; 3 ];
  Alcotest.(check int) "a late submission requires a fresh read" 3 !opens;
  Alcotest.(check (list int)) "the older change is pageable" [ 2; 1; 3 ]
    (history_changes (history_page ~config ~task_id 10))
;;

let test_task_history_replaced_files () =
  with_workspace @@ fun ~base_path ~config ->
  let task_id = add_history_task config in
  let path = ledger_day_path config ~day:3 in
  let row = transition ~task_id 4 in
  let cut = String.length row - 1 in
  Fs_compat.save_file path (String.sub row 0 cut);
  check_ledger config ~task_id ~unreadable:1 [];
  append_line path (String.sub row cut 1);
  check_ledger config ~task_id ~unreadable:0 [ 4 ];
  let replacement = Filename.concat base_path "replacement" in
  let other = String.make (String.length task_id) 'x' in
  write_ledger_day config ~day:3 [ transition ~task_id:other 5 ];
  check_ledger config ~task_id ~unreadable:0 [];
  Fs_compat.save_file replacement (row ^ "\n");
  Unix.rename replacement path;
  check_ledger config ~task_id ~unreadable:0 [ 4 ];
  check_ledger config ~task_id:other ~unreadable:0 [];
  Unix.rename path replacement;
  Unix.symlink replacement path;
  match Task.History.read config ~task_id:other with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an old absence masked a replaced ledger file"
;;

let test_task_history_changed_selection () =
  with_workspace @@ fun ~base_path ~config ->
  let task_id = add_history_task config in
  write_ledger_day config ~day:6 [ transition ~task_id 2; "{bad" ];
  let path = ledger_day_path config ~day:6 in
  let segment = Dated_jsonl.Layout.rotated_segment_name ~day_prefix:"06" ~sequence:1 in
  Fs_compat.save_file (Filename.concat (Filename.dirname path) segment)
    (transition ~task_id 1 ^ "\n{torn\n");
  let replacement = Filename.concat base_path "replacement" in
  let replace n =
    Out_channel.with_open_bin replacement (fun output ->
      output_string output (verdict ~task_id n ^ "\n"));
    Unix.rename replacement path
  in
  let reads = ref 0 in
  let inspect acquired =
    Dated_jsonl.For_testing.with_settled_read_contention ~path
      ~contended:(fun () -> Alcotest.fail "no other writer")
      ~acquired:(fun () -> incr reads; acquired ())
  in
  let recovered =
    inspect (fun () -> if !reads = 1 then replace 3)
      (fun () -> history_page ~config ~task_id 10)
  in
  Alcotest.(check (list int)) "discard the entire invalidated read" [ 3; 1 ]
    (history_changes recovered);
  Alcotest.(check int) "count the damage in the retained segment only once" 1
    Yojson.Safe.Util.(recovered |> member "unreadableRows" |> to_int);
  Alcotest.(check (list string)) "no stale ordinals in the resumed day"
    (history_cursors (history_page ~config ~task_id 10)) (history_cursors recovered);
  reads := 0;
  let changed_twice =
    inspect (fun () -> if !reads <= 2 then replace (3 + !reads))
      (fun () -> Task.History.read config ~task_id)
  in
  match changed_twice with
  | Error error when Dated_jsonl.needs_fresh_window error ->
    Alcotest.(check int) "one retry on a changing file" 2 !reads
  | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  | Ok _ -> Alcotest.fail "a second invalidation must be visible"
;;

let ask_history ~config ~task_id ?verification_id limit =
  let exact = match verification_id with
    | None -> []
    | Some id -> [ "verification_id", `String id ]
  in
  match
    Task.Tool.dispatch
      ~read_review:Masc.Verifier_review_publication.read_confirmed
      { config; agent_name = "reader"; sw = None }
      ~name:"masc_task_history"
      ~args:(`Assoc (("task_id", `String task_id) :: ("limit", `Int limit) :: exact))
  with
  | Some result when Tool_result.is_success result -> Tool_result.data result
  | Some result -> Alcotest.fail (Tool_result.message result)
  | None -> Alcotest.fail "masc_task_history has no route"
;;

(* A Keeper and the screen read one history. *)
let test_task_history_tool () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  write_two_days config ~task_id;
  (* A call can name this Task and carry a private request. Neither history
     includes the call alongside the ledger's four changes. *)
  ignore
    (Activity_graph.emit config ~kind:"tool.called"
       ~payload:
         (`Assoc
           [ "task_id", `String task_id
           ; "tool_name", `String "masc_transition"
           ; "success", `Bool false
           ; "tool_args_preview", `String "meant for one person"
           ])
       ()
     : Activity_graph.event);
  let ask limit = ask_history ~config ~task_id limit in
  let changes answer = answer |> member "changes" |> to_list |> List.map change_number in
  let screen = history_changes (history_page ~config ~task_id 100) in
  Alcotest.(check (list int)) "only the ledger's changes" [ 4; 3; 2; 1 ] screen;
  Alcotest.(check (list int)) "the screen's changes" screen (changes (ask 100));
  let newest = ask 3 in
  Alcotest.(check (list int)) "the newest three" [ 4; 3; 2 ] (changes newest);
  Alcotest.(check int) "and how many are older" 1 (newest |> member "older_changes" |> to_int)
;;

let test_verification_read_after_replay () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let task_id = add_history_task config in
  let submit id =
    Printf.sprintf
      {|{"task":"%s","type":"task_transition","ts":"2026-11-03T12:01:00Z","from_status":"in_progress","to_status":"awaiting_verification","verification_id":"%s"}|}
      task_id id
  in
  let decide ~id ~verdict ~after ~details =
    Printf.sprintf
      {|{"task_id":"%s","type":"task_completion_verdict","ts":"2026-11-03T12:02:00Z","from_status":"awaiting_verification","to_status":"%s","verification_id":"%s","verdict":"%s","authority_actor":"operator-1","authority_kind":"human_operator",%s}|}
      task_id after id verdict details
  in
  let verdict = decide ~id:"v1" ~verdict:"rejected" ~after:"in_progress"
      ~details:{|"reason":"the earlier table omits two sources"|} in
  let approved = decide ~id:"v1" ~verdict:"approved" ~after:"done" ~details:{|"notes":"read"|} in
  let ask verification_id = ask_history ~config ~task_id ~verification_id 0 in
  let state page = page |> member "verification" |> member "state" |> to_string in
  let path = ledger_day_path config ~day:3 in
  write_ledger_day config ~day:3 [verdict; "{torn"];
  let partial = ask "v1" in
  Alcotest.(check string) "a retained decision stands alone" "rejected" (state partial);
  Alcotest.(check int) "the unreadable part is still reported" 1
    (partial |> member "unreadable_rows" |> to_int);
  Alcotest.(check bool) "no submission time was invented" true
    (partial |> member "verification" |> member "submitted_at" = `Null);
  List.iter (append_line path) [submit "v1"; verdict; submit "v2"];
  let replayed = ask "v1" in
  Alcotest.(check string) "append order and identical replay leave the verdict intact"
    "rejected" (state replayed);
  Alcotest.(check int) "replayed rows still count" 3
    (replayed |> member "older_changes" |> to_int);
  Alcotest.(check bool) "a later submission alone cannot establish a correction" true
    (replayed |> member "verification" |> member "followed_by_verification_id" = `Null);
  let detailed = ask_history ~config ~task_id ~verification_id:"v1" 1 in
  Alcotest.(check string) "the reason is available on an explicit detail read"
    "the earlier table omits two sources"
    (detailed |> member "changes" |> index 0 |> member "reason" |> to_string);
  append_line path approved;
  let conflict = ask "v1" in
  Alcotest.(check string) "a conflicting verdict never wins by being last"
    "indeterminate" (state conflict);
  Alcotest.(check bool) "no winner in a conflicting history" true
    (conflict |> member "verification" |> member "authority_actor" = `Null);
  append_line path
    (decide ~id:"v2" ~verdict:"approved" ~after:"done" ~details:{|"verdict":"rejected"|});
  Alcotest.(check string) "a verdict with two meanings is unusable" "indeterminate"
    (state (ask "v2"));
  (* The two kinds of direct successor have different prerequisites. *)
  let link ~id ~origin ~kind =
    append_line path
      (Printf.sprintf
         {|{"task":"%s","type":"task_transition","ts":"2026-11-03T12:03:00Z","from_status":"%s","to_status":"awaiting_verification","verification_id":"next-%s","%s":"%s"}|}
         task_id origin id kind id)
  in
  List.iter (fun id ->
    append_line path (submit id);
    append_line path (decide ~id ~verdict:"approved" ~after:"done" ~details:{|"notes":"read"|}))
    ["v3"; "v4"];
  link ~id:"v3" ~origin:"awaiting_verification" ~kind:"supersedes_verification_id";
  link ~id:"v4" ~origin:"in_progress" ~kind:"follows_rejected_verification_id";
  Alcotest.(check string) "a version cannot be approved and replaced while pending"
    "indeterminate" (state (ask "v3"));
  Alcotest.(check string) "a correction cannot name an approval as a rejection"
    "indeterminate" (state (ask "v4"));
  (* After an interruption either successor can be visible first. Neither
     link supplies the unobserved submission time or a judge's decision. *)
  link ~id:"v5" ~origin:"awaiting_verification" ~kind:"supersedes_verification_id";
  link ~id:"v6" ~origin:"in_progress" ~kind:"follows_rejected_verification_id";
  let linked id expected key =
    let page = ask id in
    let info = member "verification" page in
    Alcotest.(check (pair string string)) "the known edge outlives its predecessor's body"
      (expected, "next-" ^ id) (state page, member key info |> to_string);
    Alcotest.(check int) "the successor never contributes an original change" 0
      (member "older_changes" page |> to_int);
    Alcotest.(check bool) "the link supplies neither timestamp nor authority" true
      (List.for_all (fun k -> member k info = `Null)
         ["submitted_at"; "decided_at"; "authority_actor"])
  in
  linked "v5" "superseded" "superseded_by_verification_id";
  linked "v6" "indeterminate" "followed_by_verification_id";
  List.iter (append_line path)
    [submit "v5"; submit "v6";
     decide ~id:"v6" ~verdict:"rejected" ~after:"in_progress" ~details:{|"reason":"revise"|}];
  Alcotest.(check string) "late original stays superseded" "superseded" (state (ask "v5"));
  let corrected = ask_history ~config ~task_id ~verification_id:"v6" (-1) in
  Alcotest.(check (pair string int)) "only the delayed verdict confirms rejection"
    ("rejected", 2) (state corrected, member "older_changes" corrected |> to_int);
  Alcotest.(check bool) "a Task-only read never guesses which submission to inspect" true
    (ask_history ~config ~task_id 0 |> member "verification" = `Null)
;;

let () =
  Alcotest.run "graphql_ops_core"
    [ ( "memory_diff"
      , [ Alcotest.test_case "World: authz, a written claim, and wrong ranges" `Quick
            test_world_memory_diff
        ; Alcotest.test_case "Personal marks follow the visible version across views and sessions" `Quick
            (fun () -> with_workspace Test_graphql_world_reviews.decisions)
        ; Alcotest.test_case "A personal write can be denied or uncertain without losing the shared text" `Quick
            (fun () -> with_workspace (Test_graphql_world_reviews.failures ~assert_forbidden))
        ; Alcotest.test_case "Keeper: only who may read the Keeper" `Quick
            test_keeper_memory_diff_is_private
        ] )
    ; ( "config_schema"
      , [ Alcotest.test_case "authz, secret redaction, and targets" `Quick
            test_config_schema_authz_redaction_and_targets
        ] )
    ; ( "task_inspection"
      , [ Alcotest.test_case "validation and a backlog task" `Quick test_task_inspection
        ; Alcotest.test_case "committed plans on live and archived tasks" `Quick test_read_committed_plan
        ; Alcotest.test_case "orphan plans are not task details" `Quick test_plan_without_task
        ] )
    ; ( "task_history"
      , [ Alcotest.test_case "pages by edge cursors" `Quick test_task_history_connection
        ; Alcotest.test_case "a damaged row is counted and an unread ledger is an error" `Quick
            test_task_history_damaged_ledger
        ; Alcotest.test_case "unchanged days absent from this Task stay closed" `Quick
            test_task_history_sparse_reads
        ; Alcotest.test_case "completed tails, replacements and unsafe files" `Quick
            test_task_history_replaced_files
        ; Alcotest.test_case "discard partial rows and cursors if the file changes" `Quick
            test_task_history_changed_selection
        ; Alcotest.test_case "the tool answers with the same changes" `Quick
            test_task_history_tool
        ; Alcotest.test_case "verification reads survive delayed and conflicting ledger writes"
            `Quick test_verification_read_after_replay
        ] )
    ]
;;
