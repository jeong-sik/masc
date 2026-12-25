(* Mirage_crypto_rng is consumed by V.generate_id (#7544). *)
let () = Mirage_crypto_rng_unix.use_default ()

module V = Masc.Verification

module VS = Workspace_verification_store
module W = Workspace_core
module VP = Masc.Verification_protocol

(* The submission's own items as its stored request writes them. *)
let captured_evidence_json ?artifact_read ?request_id ~base_path ~worker references =
  `List
    (List.map VS.submitted_evidence_item_to_yojson
       (VS.snapshot_submitted_evidence ?artifact_read ?request_id ~base_path ~worker
          references))

(* Initialize mirage-crypto-rng once (needed by Verification.generate_id). *)
let () = Mirage_crypto_rng_unix.use_default ()

(** Use a temporary directory for each test.

    Cleanup goes through [Masc_test_deps.cleanup_test_workspace], which stats
    with [Unix.lstat]. The previous local [rm_rf] tested [Sys.file_exists],
    which resolves symlinks: a dangling link read as absent, was skipped, and
    left its parent non-empty, so [Unix.rmdir] raised [ENOTEMPTY] out of the
    [Fun.protect] finally and masked the test result. *)
let with_temp_dir f =
  let dir = Filename.temp_dir "masc_verify_test" "" in
  Fun.protect
    ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace dir)
    (fun () -> f dir)

let with_eio_temp_dir f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:Fs_compat.clear_fs
    (fun () -> with_temp_dir f)

(* Notification publishers own a fresh Board for the full test, including
   asynchronous completion. Detach it before the caller removes its workspace. *)
let with_prepared_board ~base_path f =
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Masc.Board_dispatch.reset_for_test ();
      Masc.Board.reset_global_for_test ())
    (fun () ->
      Masc.Board_dispatch.reset_for_test ();
      Masc.Board.reset_global_for_test ();
      f ())

(* A fresh listing per call, so every scan reads every file. *)
let scan_requests base_path = V.list_projected (V.listing ~project:Result.ok ()) base_path

let scan_exn base_path =
  match scan_requests base_path with
  | Ok scan -> scan
  | Error detail -> Alcotest.fail detail
;;

(* Most cases here care only about the requests that read. Asserting the scan
   found nothing unreadable keeps them honest: without it a case could pass
   while quietly rejecting the record it meant to be reading. *)
let readable_requests_exn base_path =
  let scan = scan_exn base_path in
  Alcotest.(check int)
    "no unreadable requests" 0 (List.length scan.V.unreadable);
  scan.V.readable
;;

let ensure_keeper_meta (config : Workspace_core.config) name =
  let profile_path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.base_path
      name
  in
  Fs_compat.mkdir_p (Filename.dirname profile_path);
  Out_channel.with_open_text profile_path (fun channel ->
    Printf.fprintf
      channel
      "[keeper]\ninstructions = \"verification test producer\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n");
  match
    Result.bind
      (Masc_test_deps.meta_of_json_fixture
         (`Assoc [ "name", `String name; "always_allow", `Bool true ]))
      (Masc.Keeper_meta_store.replace_snapshot config)
  with
  | Ok _ -> ()
  | Error detail -> Alcotest.failf "write keeper meta failed: %s" detail
;;

let ensure_producer_playground (config : Workspace_core.config) producer =
  let path =
    VS.producer_host_root
      ~base_path:config.base_path
      ~producer
  in
  let rec mkdir_p dir =
    if not (Sys.file_exists dir)
    then (
      mkdir_p (Filename.dirname dir);
      try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  mkdir_p path
;;

let create_evidence_request ~base_path ~request_id ~artifact_path =
  let profile_path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path
      "omega"
  in
  Fs_compat.mkdir_p (Filename.dirname profile_path);
  Fs_compat.save_file profile_path "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n";
  let own_playground = Filename.concat base_path ".masc/playground/docker/omega" in
  let artifact =
    if String.equal (Filename.dirname artifact_path) own_playground
    then Filename.basename artifact_path
    else "../outside-worker-playground"
  in
  let submitted_evidence = [ "artifact:" ^ artifact; "note:producer summary" ] in
  let evidence_snapshot =
    captured_evidence_json
      ~base_path
      ~worker:"omega"
      submitted_evidence
  in
  match
    V.create_request
      ~base_path
      ~request_id
      ~task_id:"task-001"
      ~output:
        (`Assoc
            [ "submitted_evidence", evidence_snapshot ])
      ~criteria:[ "inspect artifact" ]
      ~worker:"omega"
      ()
  with
  | Ok request -> request
  | Error detail -> Alcotest.fail detail

let write_keeper_profile ~base_path ~keeper_name ~sandbox_profile =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path
      keeper_name
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  (* The meta contract refuses a microvm keeper whose host offers no backend
     (microvm_backend_unresolved), and this guest has no assumed answer. A
     microvm-profile fixture declares one so the test reaches the assertion
     under test; other profiles keep the bare TOML. *)
  let backend_line =
    if String.equal sandbox_profile "microvm" then
      "microvm_backend = \"microsandbox\"\n"
    else ""
  in
  Fs_compat.save_file
    path
    (Printf.sprintf
       "[keeper]\ninstructions = \"verification test producer\"\nsandbox_profile = %S\n%s%s"
       sandbox_profile backend_line
       (if String.equal sandbox_profile "remote_ssh" then "" else "sandbox_image = \"base\"\n"))

(* Reads what [assignee] submits and writes its request, as a submission does. *)
let submit_request ~config ~(task : Masc_domain.task) ~assignee ~verification_id evidence_refs =
  let open Result.Syntax in
  let* write_request =
    VP.prepare_submit_request ~config ~task_id:task.id ~assignee ~verification_id
      ~claim:(Masc_domain.Completion_evidence { evidence_refs })
  in
  write_request ~task

let create_protocol_evidence_request ~sandbox_profile
    ~base_path ~request_id ~evidence_refs =
  let config = W.default_config base_path in
  ignore (W.init config ~agent_name:None);
  (* The meta store is two-layered: the record must exist for
     read_effective_meta_resolved to answer, and keeper.toml carries the
     profile the effective meta resolves to. Register the record first,
     then overwrite the TOML with the profile under test. *)
  ensure_keeper_meta config "omega";
  write_keeper_profile ~base_path ~keeper_name:"omega"
    ~sandbox_profile;
  ignore
    (Masc_test_deps.add_task
       config
       ~title:"Produce typed verification evidence"
       ~priority:1
       ~description:"");
  let task =
    match (W.read_backlog config).tasks with
    | [ task ] -> task
    | tasks ->
      Alcotest.failf "expected one task, got %d" (List.length tasks)
  in
  (match
     submit_request ~config ~task ~assignee:"omega" ~verification_id:request_id evidence_refs
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  task

let inspect_evidence ?(task_id = "task-001")
    ?(task_worker = "omega") ~base_path ~request_id
    () =
  VS.inspect_submitted_evidence_for_authority
    ~base_path
    ~request_id
    ~task_id
    ~task_worker
    ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
