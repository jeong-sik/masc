open Masc
open Test_workspace_fixture

let test_read_backlog_r_rejects_non_authoritative_recovery () =
  with_test_env (fun config ->
    let expected =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = 7;
      }
    in
    let committed_revision =
      match Workspace.write_backlog_result config expected with
      | Ok outcome -> outcome.committed_revision
      | Error msg -> Alcotest.failf "failed to write recovery fixture: %s" msg
    in
    Out_channel.with_open_text (Workspace.backlog_path config) (fun oc ->
      output_string oc "{\n  \"tasks\": [\n");
    (match Workspace.read_backlog_r config with
     | Ok _ -> Alcotest.fail "strict backlog read accepted recovery as authoritative"
     | Error msg ->
       Alcotest.(check bool)
         "strict error identifies non-authoritative recovery"
         true
         (String_util.contains_substring msg "non-authoritative for mutation"));
    (match Workspace.read_backlog_observation_with_source_r config with
     | Error msg -> Alcotest.failf "source-aware observation failed: %s" msg
     | Ok observation ->
       Alcotest.(check int)
         "source-aware observation keeps recovered revision"
         committed_revision
         observation.observed_backlog.version;
       Alcotest.(check bool)
         "source-aware observation identifies recovery"
         true
         (Option.is_some observation.recovered_from));
    (match Workspace.read_backlog_observation_r config with
     | Error msg -> Alcotest.failf "observation read rejected recovery: %s" msg
     | Ok backlog ->
       Alcotest.(check int)
         "observation read exposes recovered revision"
         committed_revision
         backlog.version);
    let backlog = Workspace.read_backlog config in
    Alcotest.(check int)
      "tolerant read exposes recovered revision"
      committed_revision
      backlog.version
  )

let test_write_backlog_result_rejects_revision_overflow () =
  with_test_env (fun config ->
    let primary_path = Workspace.backlog_path config in
    let recovery_path = backlog_recovery_path config in
    let read_file path = In_channel.with_open_bin path In_channel.input_all in
    let initial = Workspace.read_backlog config in
    (match Workspace.write_backlog_result config initial with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "failed to seed recovery fixture: %s" msg);
    let primary_before = read_file primary_path in
    let recovery_before = read_file recovery_path in
    let terminal =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = max_int;
      }
    in
    (match Workspace.write_backlog_result config terminal with
     | Ok _ -> Alcotest.fail "terminal revision wrapped and committed"
     | Error msg ->
       Alcotest.(check bool)
         "terminal revision reports exhaustion"
         true
         (String_util.contains_substring msg "revision exhausted"));
    Alcotest.(check string)
      "overflow rejection preserves primary"
      primary_before
      (read_file primary_path);
    Alcotest.(check string)
      "overflow rejection preserves recovery"
      recovery_before
      (read_file recovery_path))

let test_read_backlog_r_rejects_recovery_after_invalid_primary_revision () =
  with_test_env (fun config ->
    let expected =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = 7;
      }
    in
    let committed_revision =
      match Workspace.write_backlog_result config expected with
      | Ok outcome -> outcome.committed_revision
      | Error msg -> Alcotest.failf "failed to write recovery fixture: %s" msg
    in
    Workspace_utils.write_json
      config
      (Workspace.backlog_path config)
      (`Assoc
        [ "tasks", `List []
        ; "pending_completion_rejections", `List []
        ; "delivered_completion_rejections", `List []
        ; "last_updated", `String (Masc_domain.now_iso ())
        ; "version", `Int 0
        ]);
    (match Workspace.read_backlog_r config with
     | Ok _ ->
       Alcotest.fail "strict backlog read accepted decode recovery as authoritative"
     | Error msg ->
       Alcotest.(check bool)
         "decode recovery is explicitly non-authoritative"
         true
         (String_util.contains_substring msg "non-authoritative for mutation"));
    let backlog = Workspace.read_backlog config in
    Alcotest.(check int)
      "tolerant decode recovery exposes committed revision"
      committed_revision
      backlog.version)

let test_read_backlog_r_reports_parse_error_when_recovery_is_also_invalid () =
  with_test_env (fun config ->
    Out_channel.with_open_text (Workspace.backlog_path config) (fun oc ->
      output_string oc "{\n  \"tasks\": [\n");
    Out_channel.with_open_text (backlog_recovery_path config) (fun oc ->
      output_string oc "{\n  \"tasks\": [\n");
    match Workspace.read_backlog_r config with
    | Ok _ -> Alcotest.fail "expected backlog parse error"
    | Error msg ->
        Alcotest.(check bool) "mentions primary backlog failure" true
          (String_util.contains_substring msg "read_backlog" || String_util.contains_substring msg "JSON parse error");
        Alcotest.(check bool) "mentions recovery failure" true
          (String_util.contains_substring msg "recovery")
  )

let test_fd_pressure_exn_classification () =
  Alcotest.(check bool)
    "EMFILE is resource pressure, not malformed JSON"
    true
    (Workspace.is_fd_pressure_exn
       (Unix.Unix_error (Unix.EMFILE, "openat", "/tmp/keeper.json")));
  Alcotest.(check bool)
    "ENFILE is resource pressure, not malformed JSON"
    true
    (Workspace.is_fd_pressure_exn
       (Unix.Unix_error (Unix.ENFILE, "openat", "/tmp/keeper.json")));
  Alcotest.(check bool)
    "other Unix errors are not FD pressure"
    false
    (Workspace.is_fd_pressure_exn
       (Unix.Unix_error (Unix.ETIMEDOUT, "connect", "api")));
  Alcotest.(check bool)
    "a path that contains ENFILE does not trigger pressure"
    false
    (Workspace.is_fd_pressure_exn
       (Sys_error "/data/tokenfile.jsonl: No such file or directory"));
  let regular_file = Filename.temp_file "tokenfile" ".json" in
  Fun.protect
    ~finally:(fun () -> Sys.remove regular_file)
    (fun () ->
      let path = Filename.concat regular_file "agent.json" in
      match Fs_compat.load_regular_file_opt path with
      | Error (Fs_compat.Regular_file_unix_error
          { error = Unix.ENOTDIR; function_name; argument }) ->
        Alcotest.(check bool) "syscall is present" true (function_name <> "");
        Alcotest.(check string) "syscall argument is unchanged" path argument
      | Error error ->
        Alcotest.failf "expected typed ENOTDIR, got %s"
          (Fs_compat.regular_file_read_error_to_string error)
      | Ok _ -> Alcotest.fail "a regular file cannot contain agent.json")

(* What separates a malformed backlog from an absent one: the decode was
   reached and failed. #34482 replaced the hand-written schema sentence this
   pinned ("must contain exactly one tasks list") with the derived decoder's
   own message, so the phrase to hold is the one decode_backlog puts in front
   of it -- workspace_backlog.ml writes it, and absence never reaches there
   ([Workspace_utils.read_json_doc] answers absence with [Ok None]). *)
let decode_complaint = "backlog decode failed for"

(* An absent backlog and a malformed one demand different operator actions, so
   the read must not report the first as the second (#29562). *)
let test_absent_backlog_is_not_reported_as_malformed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  (match Workspace_backlog.read_backlog_observation_with_source_r config with
   | Ok _ -> Alcotest.fail "an absent backlog must not read as a backlog"
   | Error message ->
     Alcotest.(check bool)
       "names the absent primary"
       true
       (String_util.contains_substring message "no backlog at");
     Alcotest.(check bool)
       "names the absent recovery mirror"
       true
       (String_util.contains_substring message "no recovery mirror at");
     Alcotest.(check bool)
       "does not claim a decode failure"
       false
       (String_util.contains_substring message decode_complaint));
  let _ = Workspace.reset config in
  ()

(* The backlog's cache-miss path (read, parse, decode) runs on the domain
   pool when one is installed. The same file read inline and through a
   one-domain pool must decode to the same backlog. *)
let test_backlog_miss_path_decodes_the_same_on_the_pool () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  let _ = Masc_test_deps.add_task config ~title:"Pooled decode" ~priority:1 ~description:"" in
  let _ = Masc_test_deps.add_task config ~title:"Second task" ~priority:2 ~description:"" in
  let read () =
    match Workspace_backlog.read_backlog_observation_with_source_r config with
    | Ok { Workspace_backlog.observed_backlog; recovered_from = None } -> observed_backlog
    | Ok { Workspace_backlog.recovered_from = Some _; _ } ->
      Alcotest.fail "the backlog was read from the recovery mirror"
    | Error message -> Alcotest.failf "backlog read failed: %s" message
  in
  let inline = read () in
  (* A new mtime misses the (mtime, size) cache without changing the bytes. *)
  let path = Workspace.backlog_path config in
  let stamp = Unix.gettimeofday () +. 2.0 in
  Unix.utimes path stamp stamp;
  let pooled =
    Eio.Switch.run (fun sw ->
      let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Domain_pool_ref.set pool;
      Fun.protect ~finally:Domain_pool_ref.clear_for_tests read)
  in
  Alcotest.(check int) "same task count" (List.length inline.Masc_domain.tasks)
    (List.length pooled.Masc_domain.tasks);
  Alcotest.(check bool) "same tasks" true (inline.Masc_domain.tasks = pooled.Masc_domain.tasks);
  let _ = Workspace.reset config in
  ()

let test_malformed_backlog_still_reports_the_schema () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  Workspace_utils.write_json config (Workspace.backlog_path config) (`Assoc []);
  (match Workspace_backlog.read_backlog_observation_with_source_r config with
   | Ok _ -> Alcotest.fail "an empty object is not a backlog"
   | Error message ->
     Alcotest.(check bool)
       "reports the decode failure"
       true
       (String_util.contains_substring message decode_complaint);
     Alcotest.(check bool)
       "does not claim the file is absent"
       false
       (String_util.contains_substring message "no backlog at"));
  let _ = Workspace.reset config in
  ()

let suites =
  [ ( "backlog read"
    , [ Alcotest.test_case "read_backlog_r rejects non-authoritative recovery" `Quick
        test_read_backlog_r_rejects_non_authoritative_recovery
      ; Alcotest.test_case "read_backlog_r rejects invalid-revision recovery" `Quick
        test_read_backlog_r_rejects_recovery_after_invalid_primary_revision
      ; Alcotest.test_case "write_backlog_result rejects revision overflow" `Quick
        test_write_backlog_result_rejects_revision_overflow
      ; Alcotest.test_case "read_backlog_r reports parse error when recovery also invalid" `Quick
        test_read_backlog_r_reports_parse_error_when_recovery_is_also_invalid
      ; Alcotest.test_case "fd pressure exn is not broken JSON" `Quick test_fd_pressure_exn_classification
      ; Alcotest.test_case "absent backlog is not reported as malformed" `Quick test_absent_backlog_is_not_reported_as_malformed
      ; Alcotest.test_case "malformed backlog still reports the schema" `Quick test_malformed_backlog_still_reports_the_schema
      ; Alcotest.test_case "backlog miss path decodes the same on the pool" `Quick test_backlog_miss_path_decodes_the_same_on_the_pool
      ] )
  ]
