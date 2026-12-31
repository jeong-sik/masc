open Alcotest

let with_workspace_env ?(memory = false) f =
  let path = Filename.temp_file "masc-run-tool-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () ->
    Eio_main.run @@ fun env ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let config = Masc.Workspace.default_config path in
    let config =
      if memory then
        { config with Workspace_utils.backend = Workspace_utils.Memory (Backend.Memory.create ()) }
      else config
    in
    ignore (Masc.Workspace.init config ~agent_name:None);
    f env config)

let with_workspace ?memory f = with_workspace_env ?memory (fun _env config -> f config)

let call config name fields =
  let ctx : Masc.Tool_run.context = { config; agent_name = Some "planner" } in
  match Masc.Tool_run.dispatch ctx ~name ~args:(`Assoc fields) with
  | Some result -> result
  | None -> fail "run tool was not dispatched"

let require_success (result : Tool_result.result) =
  match result with
  | Tool_result.Completed output -> output.data
  | Tool_result.Deferred _ | Tool_result.Failed _ ->
    fail (Tool_result.message result)

let require_failure expected_class expected_effect (result : Tool_result.result) =
  match result with
  | Tool_result.Failed failure ->
    check bool "failure class" true (failure.class_ = expected_class);
    check bool "effect disposition" true (failure.effect_disposition = expected_effect)
  | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "expected failure"

let test_initialize_after_missing_plan () =
  with_workspace @@ fun config ->
  let task = "task-plan" in
  let args = [ "task_id", `String task; "plan", `String "# Plan\n- Read the source" ] in
  require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect
    (call config "masc_run_plan" args);
  let run_path = Masc.Run_eio.run_json_path config task in
  check bool "missing run is not created by plan update" false (Sys.file_exists run_path);
  let plan_path = Filename.concat (Filename.dirname run_path) "plan.md" in
  check bool "rejected plan is not written" false (Sys.file_exists plan_path);
  ignore (require_success (call config "masc_run_init"
    [ "task_id", `String task; "agent_name", `String "planner" ]));
  ignore (require_success (call config "masc_run_plan" args));
  let actual = require_success (call config "masc_run_get" [ "task_id", `String task ]) in
  let open Yojson.Safe.Util in
  check string "same task plan read back" "# Plan\n- Read the source"
    (actual |> member "plan" |> to_string);
  check string "same task owner retained" "planner"
    (actual |> member "run" |> member "agent_name" |> to_string)

let test_invalid_record_is_not_a_missing_precondition () =
  with_workspace @@ fun config ->
  let task = "task-invalid" in
  ignore (require_success (call config "masc_run_init" [ "task_id", `String task ]));
  let run_path = Masc.Run_eio.run_json_path config task in
  let plan_path = Filename.concat (Filename.dirname run_path) "plan.md" in
  let previous_plan = Fs_compat.load_file plan_path in
  Fs_compat.save_file run_path "{}";
  require_failure Tool_result.Runtime_failure Tool_result.Proven_pre_effect
    (call config "masc_run_plan" [ "task_id", `String task; "plan", `String "replacement" ]);
  check string "damaged record is preserved" "{}" (Fs_compat.load_file run_path);
  check string "plan mirror is preserved" previous_plan (Fs_compat.load_file plan_path)

let test_storage_failure_does_not_claim_pre_effect () =
  with_workspace @@ fun config ->
  let task = "task-storage" in
  ignore (require_success (call config "masc_run_init" [ "task_id", `String task ]));
  let run_path = Masc.Run_eio.run_json_path config task in
  let plan_path = Filename.concat (Filename.dirname run_path) "plan.md" in
  Unix.unlink plan_path;
  Unix.mkdir plan_path 0o700;
  require_failure Tool_result.Runtime_failure Tool_result.Effect_outcome_unknown
    (call config "masc_run_plan" [ "task_id", `String task; "plan", `String "replacement" ]);
  let actual = require_success (call config "masc_run_get" [ "task_id", `String task ]) in
  let open Yojson.Safe.Util in
  check int "run metadata committed before projection failure" 1
    (actual |> member "run" |> member "revision" |> to_int);
  check string "committed plan is readable from run.json" "replacement"
    (actual |> member "plan" |> to_string);
  check bool "unwritable plan target remains untouched" true (Sys.is_directory plan_path)

let test_init_metadata_failure_is_not_success () =
  with_workspace @@ fun config ->
  let task = "task-init-metadata" in
  let run_path = Masc.Run_eio.run_json_path config task in
  Workspace_utils.mkdir_p run_path;
  require_failure Tool_result.Runtime_failure Tool_result.Proven_pre_effect
    (call config "masc_run_init" [ "task_id", `String task ]);
  check bool "unwritable metadata target is preserved" true (Sys.is_directory run_path);
  let plan_path = Filename.concat (Filename.dirname run_path) "plan.md" in
  check bool "an unreadable target is not treated as an empty run" false (Sys.file_exists plan_path)

let test_plan_metadata_failure_retains_committed_plan () =
  with_workspace @@ fun config ->
  let task = "task-plan-metadata" in
  ignore (require_success (call config "masc_run_init" [ "task_id", `String task ]));
  ignore (require_success (call config "masc_run_plan"
    [ "task_id", `String task; "plan", `String "committed plan" ]));
  let run_path = Masc.Run_eio.run_json_path config task in
  let previous_record = Fs_compat.load_file run_path in
  let directory = Filename.dirname run_path in
  let plan_path = Filename.concat directory "plan.md" in
  (* Keep the archive writable. Fail specifically at publication of the
     new head so run.json fails before plan.md is updated. *)
  Workspace_utils.mkdir_p (Filename.concat directory "revisions");
  Unix.chmod directory 0o555;
  Fun.protect ~finally:(fun () -> Unix.chmod directory 0o700) (fun () ->
    (* Existing plan.md remains writable, but creating an atomic metadata
       replacement in its read-only parent must return a storage Error. *)
    (match Workspace_utils.write_json_commit_result config run_path (`Assoc []) with
     | Error _ -> ()
     | Ok _ -> fail "fault injection did not prevent the authoritative write");
    require_failure Tool_result.Runtime_failure Tool_result.Effect_outcome_unknown
      (call config "masc_run_plan" [ "task_id", `String task; "plan", `String "uncommitted draft" ]);
    check string "metadata retains the previous committed record" previous_record
      (Fs_compat.load_file run_path);
    check string "plan.md retains the previously committed plan" "committed plan"
      (Fs_compat.load_file plan_path);
    let actual = require_success (call config "masc_run_get" [ "task_id", `String task ]) in
    let open Yojson.Safe.Util in
    check int "the visible revision did not move" 1 (actual |> member "run" |> member "revision" |> to_int);
    check string "committed plan is still returned" "committed plan" (actual |> member "plan" |> to_string);
    require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect
      (call config "masc_run_get" ["task_id", `String task; "revision", `Int 2]))

let test_memory_commit_survives_metadata_mirror_failure () =
  with_workspace ~memory:true @@ fun config ->
  let task = "task-memory-mirror" in
  let run_path = Masc.Run_eio.run_json_path config task in
  Workspace_utils.mkdir_p run_path;
  ignore (require_success (call config "masc_run_init" [ "task_id", `String task ]));
  ignore (require_success (call config "masc_run_plan"
    [ "task_id", `String task; "plan", `String "committed plan" ]));
  let actual = require_success (call config "masc_run_get" [ "task_id", `String task ]) in
  let open Yojson.Safe.Util in
  check string "authoritative metadata survives mirror failure" "committed plan"
    (actual |> member "run" |> member "plan" |> to_string);
  check string "plan remains readable" "committed plan" (actual |> member "plan" |> to_string);
  check bool "metadata mirror remains unwritable" true (Sys.is_directory run_path)

(* masc_run_list: the rows the model reads and the limit it may pass. *)

let run_schema name =
  match
    List.find_opt
      (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
      Masc.Tool_run.schemas
  with
  | None -> fail (name ^ " is not published")
  | Some schema -> schema.input_schema

let list_limit_declaration () =
  let open Yojson.Safe.Util in
  let limit = run_schema "masc_run_list" |> member "properties" |> member "limit" in
  ( limit |> member "minimum" |> to_int
  , limit |> member "default" |> to_int
  , limit |> member "maximum" |> to_int )

let write_runs config count =
  for i = 1 to count do
    let task_id = Printf.sprintf "task-%03d" i in
    (* A higher number was updated later. *)
    let updated_at = Printf.sprintf "2026-01-01T00:%02d:%02dZ" (i / 60) (i mod 60) in
    let record = `Assoc [
      "task_id", `String task_id; "agent_name", `Null;
      "plan", `String ("plan text of " ^ task_id);
      "created_at", `String "2026-01-01T00:00:00Z"; "updated_at", `String updated_at ] in
    match Workspace_utils.write_json_commit_result config (Masc.Run_eio.run_json_path config task_id) record with
    | Ok _ -> ()
    | Error detail -> fail detail
  done

let rows_of data =
  let open Yojson.Safe.Util in
  data |> member "runs" |> to_list

let test_list_partial memory () =
  with_workspace ~memory @@ fun config ->
  let run_path = Masc.Run_eio.run_json_path config in
  let list_runs limit =
    require_success (call config "masc_run_list" [ "limit", `Int limit ])
  in
  let damage id =
    match Workspace_utils.write_json_commit_result config (run_path id) (`Assoc []) with
    | Ok _ -> ()
    | Error detail -> fail detail
  in
  let open Yojson.Safe.Util in
  let check_listing limit readable expected_bad shown_bad =
    let result = list_runs limit in
    check int "readable count" readable (result |> member "count" |> to_int);
    check int "failed reads counted separately" expected_bad
      (result |> member "unreadable_count" |> to_int);
    check (list string) "ordered failed task ids" shown_bad
      (result |> member "unreadable_task_ids" |> to_list |> List.map to_string);
    rows_of result
  in
  check int "empty workspace" 0 (List.length (check_listing 1 0 0 []));
  damage "team:b";
  damage "team:a";
  check int "only damaged records" 0 (List.length (check_listing 1 0 2 [ "team:a" ]));
  write_runs config 2;
  let runs_dir = Filename.dirname (Filename.dirname (run_path "team:a")) in
  if memory && Sys.file_exists runs_dir then Unix.rename runs_dir (runs_dir ^ ".mirror");
  let first = check_listing 1 2 2 [ "team:a" ] in
  check (list string) "damage does not displace the most recent task" ["task-002"]
    (List.map (fun row -> row |> member "task_id" |> to_string) first);
  check int "a larger query reports both missing records" 2
    (List.length (check_listing 2 2 2 [ "team:a"; "team:b" ]))

let test_list_unavailable () =
  with_workspace @@ fun config ->
  let root = Filename.dirname (Filename.dirname (Masc.Run_eio.run_json_path config "sample")) in
  if Sys.file_exists root then Unix.rename root (root ^ ".old");
  Fs_compat.save_file root "not a directory";
  require_failure Tool_result.Runtime_failure Tool_result.Proven_pre_effect
    (call config "masc_run_list" [])

let test_missing_current_with_history memory () =
  with_workspace ~memory @@ fun config ->
  let id = "team:plan" in
  let invoke name fields = call config name (("task_id", `String id) :: fields) in
  ignore (require_success (invoke "masc_run_init" []));
  ignore (require_success (invoke "masc_run_plan" [ "plan", `String "first" ]));
  ignore (require_success (invoke "masc_run_plan" [ "plan", `String "second" ]));
  let head = Masc.Run_eio.run_json_path config id in
  let archive = Filename.concat (Filename.dirname head) "revisions/1.json" in
  let read_archive () =
    match Workspace_utils.read_json_doc config archive with
    | Ok (Some saved) -> saved
    | Ok None | Error _ -> fail "missing first plan"
  in
  let before = read_archive () in
  let key = match Workspace_utils.key_of_path config head with
    | Some key -> key
    | None -> fail "no backend key for the task"
  in
  (match Workspace_utils.backend_delete config ~key with
   | Ok true -> ()
   | Ok false | Error _ -> fail "could not remove just the current record");
  let refused = require_failure Tool_result.Runtime_failure Tool_result.Proven_pre_effect in
  refused (invoke "masc_run_get" []);
  refused (invoke "masc_run_init" []);
  refused (invoke "masc_run_plan" [ "plan", `String "replacement" ]);
  check bool "the read and writes left the history intact" true
    (Yojson.Safe.equal before (read_archive ()));
  check bool "no implicit new current record" false (Workspace_utils.backend_exists config ~key);
  let listing = require_success (call config "masc_run_list" []) in
  check (list string) "missing current record is disclosed" [id]
    Yojson.Safe.Util.(listing |> member "unreadable_task_ids" |> to_list |> List.map to_string)

let require_failed (result : Tool_result.result) =
  match result with
  | Tool_result.Failed _ -> ()
  | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "expected the call to be refused"

let test_run_list_answers_what_its_schema_declares () =
  with_workspace @@ fun config ->
  let minimum, default, maximum = list_limit_declaration () in
  write_runs config (maximum + 10);
  let open Yojson.Safe.Util in
  let by_default = require_success (call config "masc_run_list" []) in
  check int "count is every run" (maximum + 10) (by_default |> member "count" |> to_int);
  check int "no limit returns the declared default" default
    (by_default |> member "shown" |> to_int);
  check int "shown matches the rows" default (List.length (rows_of by_default));
  let newest = List.hd (rows_of by_default) in
  check string "newest update first" (Printf.sprintf "task-%03d" (maximum + 10))
    (newest |> member "task_id" |> to_string);
  check int "a row names the plan's size, not its text"
    (String.length (Printf.sprintf "plan text of task-%03d" (maximum + 10)))
    (newest |> member "plan_bytes" |> to_int);
  check bool "no plan text in a row" false (List.mem_assoc "plan" (to_assoc newest));
  let at_maximum = require_success (call config "masc_run_list" [ "limit", `Int maximum ]) in
  check int "the declared maximum is accepted" maximum (List.length (rows_of at_maximum));
  let at_minimum = require_success (call config "masc_run_list" [ "limit", `Int minimum ]) in
  check int "the declared minimum is accepted" minimum (List.length (rows_of at_minimum));
  require_failed (call config "masc_run_list" [ "limit", `Int (maximum + 1) ]);
  require_failed (call config "masc_run_list" [ "limit", `Int (minimum - 1) ])

let list_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Run_eio.list" (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let test_run_list_reads_every_run_in_one_pool_job () =
  with_workspace_env @@ fun env config ->
  write_runs config 12;
  let listing () = require_success (call config "masc_run_list" [ "limit", `Int 5 ]) in
  let expected = listing () in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let before = list_jobs () in
  check string "the same answer" (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string (listing ()));
  check int "one job" 1 (list_jobs () - before)

let test_traversal_task_id_is_rejected () =
  with_workspace @@ fun config ->
  let bad_ids = [ "../escaped"; "../../etc"; "sub/task"; ".hidden" ] in
  List.iter
    (fun bad_id ->
       require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect
         (call config "masc_run_init" [ "task_id", `String bad_id ]);
       require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect
         (call config "masc_run_plan" [ "task_id", `String bad_id; "plan", `String "p" ]);
       require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect
         (call config "masc_run_get" [ "task_id", `String bad_id ]);
       (match Masc.Run_eio.init config ~task_id:bad_id ~agent_name:None with
        | Error _ -> ()
        | Ok _ -> fail ("Run_eio.init accepted invalid task_id: " ^ bad_id));
       (match Masc.Run_eio.update_plan config ~task_id:bad_id ~revise:(Fun.const "p") with
        | Error (Masc.Run_eio.Invalid_task_id _) -> ()
        | Ok _ | Error _ -> fail ("Run_eio.update_plan did not return Invalid_task_id for: " ^ bad_id));
       (match Masc.Run_eio.get config ~task_id:bad_id with
        | Error _ -> ()
        | Ok _ -> fail ("Run_eio.get accepted invalid task_id: " ^ bad_id)))
    bad_ids;
  check bool "escaped directory was not created" false
    (Sys.file_exists (Filename.concat (Masc.Workspace.masc_dir config) "escaped"))

let test_revisions memory () =
  with_workspace ~memory @@ fun config ->
  let open Yojson.Safe.Util in
  let task = "task-revisions" in
  let fields = ["task_id", `String task] in
  let invoke name args = call config name (fields @ args) in
  let read_revision value =
    let name = "masc_run_get" in
    let args = `Assoc (("revision", value) :: fields) in
    match Masc.Tool_input_validation.validate_args ~schema:(run_schema name) ~name ~args () with
    | Ok (`Assoc validated) -> call config name validated
    | Ok _ -> fail "the schema lost the request body"
    | Error rejection -> rejection in
  let plan text () =
    let saved = require_success (invoke "masc_run_plan" ["plan", `String text]) in
    saved |> member "revision" |> to_int, text in
  let check_saved number text =
    let snapshot = require_success (read_revision (`Int number)) in
    let record = member "run" snapshot in
    check int "the requested revision" number (member "revision" record |> to_int);
    check string "the selected plan" text (member "plan" snapshot |> to_string);
    check string "metadata and content belong to the same write" text (member "plan" record |> to_string) in
  let refuse name args =
    require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect (invoke name args) in
  require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect
    (read_revision (`Int 0));
  let path = Masc.Run_eio.run_json_path config task in
  check bool "reading history does not create the run" false (Sys.file_exists path);
  let initial = require_success (invoke "masc_run_get" []) in
  check int "default get initializes once" 0 (initial |> member "run" |> member "revision" |> to_int);
  refuse "masc_run_plan" [];
  refuse "masc_run_plan" ["plan", `Null];
  let left, right = Eio.Fiber.pair (plan "left") (plan "right") in
  let a, b = if fst left < fst right then left, right else right, left in
  check (pair int int) "no lost concurrent update" (1, 2) (fst a, fst b);
  check_saved 0 "";
  List.iter (fun (number, text) -> check_saved number text) [a; b];
  check string "the host normalizes a whole JSON number to revision one" (snd a)
    (require_success (read_revision (`Float 1.0)) |> member "plan" |> to_string);
  List.iter (fun value ->
      require_failure Tool_result.Policy_rejection Tool_result.Proven_pre_effect (read_revision value))
    [`Int (-1); `Null; `String "1"; `Float 1.5];
  Fs_compat.save_file (Filename.concat (Filename.dirname path) "plan.md") "outside edit";
  let latest = require_success (invoke "masc_run_get" []) in
  check string "the mirror cannot override the latest plan" (snd b) (member "plan" latest |> to_string);
  let same, _ = plan (snd b) () in
  check int "an identical submission has its own revision" 3 same;
  ignore (require_success (invoke "masc_run_init" ["agent_name", `String "next"]));
  check_saved 4 "";
  check_saved 3 (snd b);
  let listing = require_success (call config "masc_run_list" []) in
  check int "one task, not one row per revision" 1 (member "count" listing |> to_int);
  check int "the current number is discoverable" 4 (member "runs" listing |> index 0 |> member "revision" |> to_int);
  refuse "masc_run_get" ["revision", `Int 5]

let test_archive_failure () =
  with_workspace @@ fun config ->
  let task = "task-archive" in
  let run = Masc.Run_eio.run_json_path config task in
  let revisions = Filename.concat (Filename.dirname run) "revisions" in
  let invoke name args = call config name (("task_id", `String task) :: args) in
  let save plan = invoke "masc_run_plan" ["plan", `String plan] in
  ignore (require_success (invoke "masc_run_init" []));
  ignore (require_success (save "first"));
  Workspace_utils.mkdir_p (Filename.concat revisions "1.json");
  require_failure Tool_result.Runtime_failure Tool_result.Effect_outcome_unknown (save "second");
  let open Yojson.Safe.Util in
  let latest = require_success (invoke "masc_run_get" []) in
  check string "the archive failed before publishing" "first" (member "plan" latest |> to_string);
  check int "the head did not advance" 1 (member "run" latest |> member "revision" |> to_int);
  let first = Filename.concat revisions "0.json" in
  let read_initial () = invoke "masc_run_get" ["revision", `Int 0] in
  let refused () =
    require_failure Tool_result.Runtime_failure Tool_result.Proven_pre_effect (read_initial ()) in
  Fs_compat.save_file first (Fs_compat.load_file run);
  refused ();
  ignore (require_success (call config "masc_run_init" ["task_id", `String "other"]));
  Fs_compat.save_file first (Fs_compat.load_file (Masc.Run_eio.run_json_path config "other"));
  refused ();
  Fs_compat.save_file first "{}";
  refused ();
  Unix.unlink first;
  Unix.mkdir first 0o700;
  refused ()

let test_lease_takeover () =
  with_workspace @@ fun config ->
  let task_id = "task-takeover" in
  let call_for_task name fields = call config name (("task_id", `String task_id) :: fields) in
  ignore (require_success (call_for_task "masc_run_init" []));
  let expiring = { config with Workspace_utils.lock_expiry_minutes = 0 } in
  let have_snapshot, signal_snapshot = Eio.Promise.create () in
  let committed, signal_commit = Eio.Promise.create () in
  let (), replacement = Eio.Fiber.pair
    (fun () ->
      let stale = Masc.Run_eio.update_plan expiring ~task_id ~revise:(fun current ->
        Eio.Promise.resolve signal_snapshot ();
        Eio.Promise.await committed;
        current.plan ^ "stale") in
      match stale with
      | Error (Masc.Run_eio.Publication_refused (Workspace_utils.Lease_lost _)) -> ()
      | Error error -> fail (Masc.Run_eio.error_to_string error)
      | Ok _ -> fail "a former holder published after the takeover")
    (fun () ->
      Eio.Promise.await have_snapshot;
      let saved = require_success (call_for_task "masc_run_plan" ["plan", `String "new"]) in
      Eio.Promise.resolve signal_commit ();
      saved) in
  let open Yojson.Safe.Util in
  let latest = require_success (call_for_task "masc_run_get" []) in
  check int "exactly one successor" 1 (member "revision" replacement |> to_int);
  check bool "latest metadata still belongs to the winner" true (Yojson.Safe.equal replacement (member "run" latest));
  let first = require_success (call_for_task "masc_run_get" ["revision", `Int 0]) in
  check string "first plan retained" "" (member "plan" first |> to_string);
  let dir = Filename.dirname (Masc.Run_eio.run_json_path config task_id) in
  check string "the former holder cannot change the copy" "new"
    (Fs_compat.load_file (Filename.concat dir "plan.md"))

let test_task_names_and_text memory () =
  with_workspace ~memory @@ fun config ->
  let open Yojson.Safe.Util in
  let tasks = ["team"; "team:one"; "team::one"] in
  let invoke id name fields = call config name (("task_id", `String id) :: fields) in
  let reject = require_failure Tool_result.Workflow_rejection Tool_result.Proven_pre_effect in
  let text id = id ^ "\r\n\t계획" in
  List.iter (fun id ->
    reject (invoke id "masc_run_init" ["agent_name", `String "bad\012agent"]);
    ignore (require_success (invoke id "masc_run_init" ["agent_name", `String id]));
    let saved = require_success (invoke id "masc_run_plan" ["plan", `String (text id)]) in
    check int "first change" 1 (member "revision" saved |> to_int);
    reject (invoke id "masc_run_plan" ["plan", `String "a\012b"]);
    reject (invoke id "masc_run_plan" ["plan", `String "\255"])) tasks;
  List.iter (fun id ->
    let read n = require_success (invoke id "masc_run_get" ["revision", `Int n]) in
    let latest = require_success (invoke id "masc_run_get" []) in
    check string "same owner in archive" id (read 0 |> member "run" |> member "agent_name" |> to_string);
    check string "plan unchanged" (text id) (member "plan" (read 1) |> to_string);
    check int "rejected text never advanced the head" 1 (latest |> member "run" |> member "revision" |> to_int);
    let dir = Filename.dirname (Masc.Run_eio.run_json_path config id) in
    check string "accepted bytes on disk" (text id) (Fs_compat.load_file (Filename.concat dir "plan.md"))) tasks;
  let listing = require_success (call config "masc_run_list" []) in
  check (list string) "list the distinct task names" (List.sort String.compare tasks)
    (rows_of listing |> List.map (fun row -> member "task_id" row |> to_string) |> List.sort String.compare)

let () = run "Run tool workflow" [ "plan", [
  test_case "partial file listing" `Quick (test_list_partial false);
  test_case "partial memory listing without a mirror" `Quick (test_list_partial true);
  test_case "unavailable runs directory" `Quick test_list_unavailable;
  test_case "missing file head preserves history" `Quick (test_missing_current_with_history false);
  test_case "missing memory head preserves history" `Quick (test_missing_current_with_history true);
  test_case "file revisions survive handoff and concurrent saves" `Quick (test_revisions false);
  test_case "memory revisions survive handoff and concurrent saves" `Quick (test_revisions true);
  test_case "archive failure, wrong snapshot and wrong task" `Quick test_archive_failure;
  test_case "an expired writer cannot publish over its successor" `Quick test_lease_takeover;
  test_case "file task namespaces and plan text" `Quick (test_task_names_and_text false);
  test_case "memory task namespaces and plan text" `Quick (test_task_names_and_text true);
  test_case "missing init then successful plan readback" `Quick test_initialize_after_missing_plan;
  test_case "invalid stored record remains a runtime failure" `Quick test_invalid_record_is_not_a_missing_precondition;
  test_case "storage failure remains uncertain" `Quick test_storage_failure_does_not_claim_pre_effect;
  test_case "metadata init failure is not success" `Quick test_init_metadata_failure_is_not_success;
  test_case "metadata plan failure retains committed plan" `Quick test_plan_metadata_failure_retains_committed_plan;
  test_case "memory commit survives metadata mirror failure" `Quick test_memory_commit_survives_metadata_mirror_failure;
  test_case "traversal task_id rejected before filesystem access" `Quick test_traversal_task_id_is_rejected;
]; "list", [
  test_case "answers what its schema declares" `Quick test_run_list_answers_what_its_schema_declares;
  test_case "reads every run in one pool job" `Quick test_run_list_reads_every_run_in_one_pool_job;
] ]
