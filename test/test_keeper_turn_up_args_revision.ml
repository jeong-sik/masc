open Alcotest
open Masc
open Test_keeper_turn_up_args_fixture

let test_update_refuses_another_keepers_metadata () =
  with_persisting_context @@ fun ctx ->
  let name = "requested-keeper" in
  let parsed =
    match parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String "fixture instructions" ]) with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let other =
    match Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String "other-keeper"; "instructions", `String "original" ]) with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let apply_profile ~base_path:_ ~keeper_name:_ _ = fail "published to the wrong Keeper" in
  match Keeper_turn_up_update.For_testing.update_keeper_with_apply_profile ~apply_profile
          ~expected_config_revision:missing_config_revision ctx parsed other with
  | Update_refused { refusal = Profile_resolution_refused _; _ } ->
    check bool "the other Keeper received no manifest" true
      (Option.is_none (Keeper_types_profile.keeper_toml_path_opt_for_base_path
         ~base_path:ctx.config.base_path other.name))
  | Update_refused _ | Runtime_synced _ -> fail "a metadata name mismatch must stop the update"
;;

let test_a_placeholder_cannot_replace_the_role () =
  with_persisting_context @@ fun ctx ->
  let name = "keeper-role" in
  let save expected_revision instructions =
    let args = `Assoc [ "name", `String name; "instructions", `String instructions ] in
    let parsed =
      match parse_stating_a_profile ctx args with
      | Ok parsed -> parsed
      | Error result -> fail (Keeper_types_profile.tool_result_body result)
    in
    let meta =
      match Masc_test_deps.meta_of_json_fixture args with
      | Ok meta -> meta
      | Error detail -> fail detail
    in
    Keeper_turn_up_config_persistence.persist ~expected_revision ~config:ctx.config ~parsed ~meta ()
  in
  let original = "Summarize the release." in
  (match save missing_config_revision original with
   | Ok _ -> ()
   | Error error -> fail (Keeper_turn_up_config_persistence.error_to_string error));
  let revision = current_revision_exn ctx.config name in
  (match save revision "OPERATOR_TODO" with
   | Error (Keeper_turn_up_config_persistence.Io_error _) -> ()
   | Error error -> fail (Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "an unusable role replaced the working one");
  match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
          ~base_path:ctx.config.base_path name with
  | Error error -> fail error.detail
  | Ok profile -> check (option string) "the role still loads" (Some original) profile.instructions
;;

let test_manifest_revision_allows_only_one_stale_writer () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-cas-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String name
          ; "instructions", `String "fixture instructions"
          ])
    with
    | Ok meta -> meta
    | Error error -> failf "meta fixture: %s" error
  in
  let parse instructions =
    match
      parse_stating_a_profile ctx
        (`Assoc
          [ "name", `String name
          ; "instructions", `String instructions
          ])
    with
    | Ok parsed -> parsed
    | Error result ->
      failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  let initial =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed:(parse "initial")
        ~meta
        ()
    with
    | Ok _ -> current_revision_exn ctx.config name
    | Error error ->
      failf "initial persist: %s"
        (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let first =
    Keeper_turn_up_config_persistence.persist
      ~expected_revision:initial
      ~config:ctx.config
      ~parsed:(parse "first writer")
      ~meta:{ meta with instructions = "first writer" }
      ()
  in
  let first_revision =
    match first with
    | Ok _ -> current_revision_exn ctx.config name
    | Error error ->
      failf "first writer: %s"
        (Keeper_turn_up_config_persistence.error_to_string error)
  in
  (match
     Keeper_turn_up_config_persistence.persist_with_publication
       ~expected_revision:first_revision
       ~config:ctx.config
       ~parsed:(parse "publication rejected")
       ~meta:{ meta with instructions = "publication rejected" }
       ~publish:(fun _runtime_transaction _ ->
         Keeper_turn_up_config_persistence.Rollback `Rejected)
       ()
   with
   | Ok { value = `Rejected; _ } -> ()
   | Ok _ -> fail "unexpected publication result"
   | Error error ->
     failf "publication rollback: %s"
       (Keeper_turn_up_config_persistence.error_to_string error));
  let after_rollback =
    match
      Keeper_turn_up_config_persistence.current_config_revision
        ~config:ctx.config
        ~keeper_name:name
    with
    | Ok revision -> revision
    | Error error -> failf "revision after rollback: %s" error
  in
  check bool "publication rejection restores exact authority bytes" true
    (after_rollback = first_revision);
  (match
     Keeper_turn_up_config_persistence.persist
       ~expected_revision:initial
       ~config:ctx.config
       ~parsed:(parse "stale writer")
       ~meta:{ meta with instructions = "stale writer" }
       ()
   with
   | Error
       (Keeper_turn_up_config_persistence.Revision_conflict
          { expected; observed }) ->
     check bool "loser carries expected revision" true (expected = initial);
     check bool "loser observes winner revision" true (observed = first_revision)
   | Error error ->
     failf "unexpected loser error: %s"
       (Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "stale writer overwrote the winner");
  let path =
    Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:ctx.config.Workspace.base_path
    |> fun dir -> Filename.concat dir (name ^ ".toml")
  in
  let doc =
    match
      Keeper_toml_loader.parse_toml
        (In_channel.with_open_bin path In_channel.input_all)
    with
    | Ok doc -> doc
    | Error error -> fail error
  in
  check (option string) "winner bytes remain authoritative"
    (Some "first writer")
    (Keeper_toml_loader.toml_string_opt doc "keeper.instructions")
;;

let test_rejected_create_publication_removes_manifest () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-create-rollback-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String name
          ; "instructions", `String "fixture instructions"
          ])
    with
    | Ok meta -> meta
    | Error error -> failf "meta fixture: %s" error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc
          [ "name", `String name
          ; "instructions", `String "fixture instructions"
          ])
    with
    | Ok parsed -> parsed
    | Error result ->
      failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  (match
     Keeper_turn_up_config_persistence.persist_with_publication
       ~expected_revision:missing_config_revision
       ~config:ctx.config
       ~parsed
       ~meta
       ~publish:(fun _runtime_transaction _ ->
         Keeper_turn_up_config_persistence.Rollback ())
       ()
   with
   | Ok { value = (); _ } -> ()
   | Error error ->
     failf "create rollback: %s"
       (Keeper_turn_up_config_persistence.error_to_string error));
  match
    Keeper_turn_up_config_persistence.current_config_revision
      ~config:ctx.config
      ~keeper_name:name
  with
  | Ok { manifest = Keeper_turn_up_config_persistence.Missing; _ } -> ()
  | Ok { manifest = Keeper_turn_up_config_persistence.Sha256 _; _ } ->
    fail "rejected create left a manifest behind"
  | Error error -> failf "revision after create rollback: %s" error
;;

(* A rolled-back write tells the open patchbay racks to read again only after
   the restore, so a rack that reads on the notice sees the restored state: here
   no manifest, because the rejected write was a create. *)
let test_rolled_back_create_announces_after_the_restore () =
  with_persisting_context @@ fun ctx ->
  Workspace_dataset_event.install_store_observers ();
  let name = "announced-rollback-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String name
          ; "instructions", `String "fixture instructions"
          ])
    with
    | Ok meta -> meta
    | Error error -> failf "meta fixture: %s" error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc
          [ "name", `String name
          ; "instructions", `String "fixture instructions"
          ])
    with
    | Ok parsed -> parsed
    | Error result ->
      failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  let manifest_path =
    Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path:ctx.config.base_path)
      (name ^ ".toml")
  in
  let manifest_at_notice = ref [] in
  let id = "rolled-back-create-patchbay" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields
             = Some (`String Workspace_dataset_event.event_type)
             && Workspace_dataset_event.of_fields fields
                = Ok Workspace_dataset_event.Patchbay ->
        manifest_at_notice := Sys.file_exists manifest_path :: !manifest_at_notice
      | _ -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
    match
      Keeper_turn_up_config_persistence.persist_with_publication
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed
        ~meta
        ~publish:(fun _runtime_transaction _ ->
          Keeper_turn_up_config_persistence.Rollback ())
        ()
    with
    | Ok { value = (); _ } -> ()
    | Error error ->
      failf "create rollback: %s"
        (Keeper_turn_up_config_persistence.error_to_string error));
  check (list bool) "one notice, sent when the manifest is already gone"
    [ false ] !manifest_at_notice
;;

let test_publication_rollback_restores_manifest_and_runtime_bytes () =
  with_persisting_context @@ fun ctx ->
  let name = "composite-rollback-fixture" in
  let runtime_path =
    Config_dir_resolver.runtime_toml_path_for_base_path
      ~base_path:ctx.config.base_path
  in
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  let runtime_source =
    Fs_compat.load_file (Masc_test_deps.source_path "config/runtime.toml")
  in
  Fs_compat.save_file runtime_path runtime_source;
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parse instructions =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let initial_revision = current_revision_exn ctx.config name in
  (match
     Keeper_turn_up_config_persistence.persist
       ~expected_revision:initial_revision
       ~config:ctx.config
       ~parsed:(parse "initial")
       ~meta
       ()
   with
   | Ok _ -> ()
   | Error error ->
     fail (Keeper_turn_up_config_persistence.error_to_string error));
  let manifest_path =
    Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:ctx.config.base_path
    |> fun dir -> Filename.concat dir (name ^ ".toml")
  in
  let manifest_before = Fs_compat.load_file manifest_path in
  let runtime_before = Fs_compat.load_file runtime_path in
  let revision = current_revision_exn ctx.config name in
  (match
     Keeper_turn_up_config_persistence.persist_with_publication
       ~expected_revision:revision
       ~config:ctx.config
       ~parsed:(parse "rejected")
       ~meta:{ meta with instructions = "rejected" }
       ~publish:(fun runtime_transaction _ ->
         match
           Runtime_keeper_assignment.commit_keeper_assignment runtime_transaction
             ~runtime_id:(Some "main")
         with
         | Error detail -> fail detail
         | Ok _ -> Keeper_turn_up_config_persistence.Rollback ())
       ()
   with
   | Ok { value = (); _ } -> ()
   | Error error ->
     fail (Keeper_turn_up_config_persistence.error_to_string error));
  check string "Rollback restores exact manifest bytes"
    manifest_before (Fs_compat.load_file manifest_path);
  check string "Rollback restores exact runtime.toml bytes"
    runtime_before (Fs_compat.load_file runtime_path)
  ;
  let replace_file_with_parent_sync_failure path content =
    Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
      ~sync_parent:(fun _ -> raise (Failure "injected runtime parent sync"))
      path content
  in
  let commit_revision = current_revision_exn ctx.config name in
  let actor_published = ref false in
  let uncertain_commit =
    Keeper_turn_up_config_persistence.persist_with_publication
      ~expected_revision:commit_revision
      ~config:ctx.config
      ~parsed:(parse "uncertain runtime commit")
      ~meta:{ meta with instructions = "uncertain runtime commit" }
      ~publish:(fun runtime_transaction _ ->
        match
          Runtime_keeper_assignment.Assignment_for_testing.commit_with_replace_file
            ~replace_file:replace_file_with_parent_sync_failure
            runtime_transaction
            ~runtime_id:(Some "main")
        with
        | Error detail -> fail detail
        | Ok runtime_write ->
          Keeper_turn_up_config_persistence.Commit_then_publish
            (Keeper_turn_up_config_persistence.warnings_of_runtime_assignment_write runtime_write,
             fun () -> actor_published := true))
      ()
  in
  (match uncertain_commit with
   | Error (Keeper_turn_up_config_persistence.Io_error _) -> ()
   | Error error -> fail (Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "unconfirmed runtime durability was reported committed");
  check bool "unconfirmed configuration never publishes actor state" false !actor_published;
  check string "unconfirmed commit restores manifest before-image"
    manifest_before (Fs_compat.load_file manifest_path);
  check string "unconfirmed commit restores runtime before-image"
    runtime_before (Fs_compat.load_file runtime_path);
  check bool "confirmed compensation retires journal" false
    (Sys.file_exists (Keeper_config_journal.journal_path_for_base_path
       ~base_path:ctx.config.base_path));
  let manifest_before_uncertain_restore = Fs_compat.load_file manifest_path in
  let runtime_before_uncertain_restore = Fs_compat.load_file runtime_path in
  let restore_revision = current_revision_exn ctx.config name in
  let restore_attempted = ref false in
  (match
     Keeper_turn_up_config_persistence.For_testing
     .persist_with_runtime_restore_replace_file
       ~replace_file:(fun path content ->
         restore_attempted := true;
         replace_file_with_parent_sync_failure path content)
       ~expected_revision:restore_revision
       ~config:ctx.config
       ~parsed:(parse "uncertain runtime restore")
       ~meta:{ meta with instructions = "uncertain runtime restore" }
       ~publish:(fun runtime_transaction _ ->
         match
           Runtime_keeper_assignment.commit_keeper_assignment runtime_transaction
             ~runtime_id:(Some "main")
         with
         | Error detail -> fail detail
         | Ok _ -> Keeper_turn_up_config_persistence.Rollback ())
       ()
   with
   | Error
       (Keeper_turn_up_config_persistence.Composite_reconciliation_required
         { manifest = None; runtime_assignment = Some state }) ->
     check bool "runtime restore uncertainty is explicit" true
       (String.length state.detail > 0)
   | Error error ->
     fail
       ("unexpected uncertain restore result: "
        ^ Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "uncertain runtime restore was reported as exact");
  check bool "uncertain restore exercised the replacement writer" true !restore_attempted;
  check string "uncertain restore still restores visible manifest bytes"
    manifest_before_uncertain_restore (Fs_compat.load_file manifest_path);
  check string "uncertain restore still restores visible runtime bytes"
    runtime_before_uncertain_restore (Fs_compat.load_file runtime_path)
;;

let test_two_processes_same_revision_have_one_winner () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-two-process-cas-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc
           [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let expected =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed
        ~meta
        ()
    with
    | Ok
        { value =
            { revision = Keeper_turn_up_config_persistence.Sha256 value; _ }
        ; _
        } -> value
    | Ok _ -> fail "initial manifest did not produce a sha256 revision"
    | Error error ->
      fail (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let ready_path = Filename.concat ctx.config.base_path "cas-ready.fifo" in
  let start_path = Filename.concat ctx.config.base_path "cas-start.fifo" in
  Unix.mkfifo ready_path 0o600;
  Unix.mkfifo start_path 0o600;
  let ready = Unix.openfile ready_path [ Unix.O_RDWR ] 0o600 in
  let start = Unix.openfile start_path [ Unix.O_RDWR ] 0o600 in
  let spawn instructions =
    Unix.create_process
      Sys.executable_name
      [| Sys.executable_name
       ; "--keeper-manifest-cas-child"
       ; ctx.config.base_path
       ; name
       ; expected
       ; instructions
       ; ready_path
       ; start_path
      |]
      Unix.stdin
      Unix.stdout
      Unix.stderr
  in
  let read_two_ready_bytes () =
    let bytes = Bytes.create 2 in
    let rec loop offset =
      if offset < 2
      then loop (offset + Unix.read ready bytes offset (2 - offset))
    in
    loop 0
  in
  let first = spawn "first process" in
  let second = spawn "second process" in
  read_two_ready_bytes ();
  ignore (Unix.write_substring start "ss" 0 2);
  Unix.close ready;
  Unix.close start;
  let rec status pid =
    match Unix.waitpid [] pid with
    | _, status -> status
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> status pid
  in
  let statuses = [ status first; status second ] in
  check int "one process commits" 1
    (List.length (List.filter (( = ) (Unix.WEXITED 0)) statuses));
  check int "one stale process conflicts" 1
    (List.length (List.filter (( = ) (Unix.WEXITED 2)) statuses))
;;

let lock_timeout_s = 5.

let lock_participants path =
  File_lock_eio.For_testing.holders_and_waiters
    ~lock_path:(File_lock_eio.lock_file_path path)
;;

(* Resolving the path can suspend before a contender joins the lock. The
   lock owner defers cancellation until it releases the file, so the wait
   inside that owner also has to check the deadline itself. *)
let await_contender ~deadline path operation =
  let owner_and_waiter = 2 in
  let rec wait () =
    let count = lock_participants path in
    if count >= owner_and_waiter || Eio.Promise.is_resolved operation then
      check int (Filename.basename path ^ " has an owner and a waiter")
        owner_and_waiter count
    else if Monotonic_deadline.passed deadline then
      failf "timed out waiting for contention on %s (%d participants)"
        (Filename.basename path) count
    else (
      Eio.Fiber.yield ();
      wait ())
  in
  wait ()
;;

let test_revision_projection_holds_manifest_lock () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-projection-lock-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parse instructions =
    match
      parse_stating_a_profile ctx
        (`Assoc
           [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let module Config = Keeper_turn_up_config_persistence in
  let manifest_path, initial =
    match
      Config.persist
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed:(parse "initial")
        ~meta
        ()
    with
    | Ok receipt -> receipt.value.path, current_revision_exn ctx.config name
    | Error error -> fail (Config.error_to_string error)
  in
  let runtime_config_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:ctx.config.base_path
  in
  let parsed = parse "writer" in
  let initial_text = Fs_compat.load_file manifest_path in
  let deadline = Monotonic_deadline.after ~seconds:lock_timeout_s in
  Eio.Time.with_timeout_exn ctx.clock lock_timeout_s @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  (* The revision reader takes the runtime lock for the assignment read.
     Its projection runs while it still owns the manifest lock. *)
  let project revision =
    let writer = Eio.Fiber.fork_promise ~sw (fun () ->
      Config.persist ~expected_revision:revision ~config:ctx.config ~parsed
        ~meta:{ meta with instructions = "writer" } ())
    in
    await_contender ~deadline manifest_path writer;
    check string "the pending writer has not replaced the manifest" initial_text
      (Fs_compat.load_file manifest_path);
    revision, writer
  in
  let reader =
    match Runtime_config_file.with_config_lock ~runtime_config_path (fun () ->
      let reader = Eio.Fiber.fork_promise ~sw (fun () ->
        Config.with_current_config_revision ~config:ctx.config ~keeper_name:name project)
      in
      await_contender ~deadline runtime_config_path reader;
      check bool "the paired read waits for the runtime assignment" false
        (Eio.Promise.is_resolved reader);
      Ok reader)
    with
    | Ok reader -> reader
    | Error error -> fail error
  in
  let revision, writer =
    match Eio.Promise.await_exn reader with
    | Ok receipt -> receipt.value
    | Error error -> fail error
  in
  check bool "projection observed initial revision" true (revision = initial);
  match Eio.Promise.await_exn writer with
  | Error error -> fail (Config.error_to_string error)
  | Ok receipt ->
    let reread = current_revision_exn ctx.config name in
    check bool "writer committed a new revision after projection" true
      (reread.manifest <> initial.manifest && reread.manifest = receipt.value.revision);
    (match Keeper_types_profile.declared_profile_of_content ~path:manifest_path
             (Fs_compat.load_file manifest_path) with
     | Ok profile ->
       check (option string) "the saved declaration has the waiting writer's instructions"
         (Some "writer") profile.instructions
     | Error error -> fail error.detail)
;;

let test_release_failure_preserves_committed_receipt () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-release-receipt-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name; "instructions", `String "committed" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc
           [ "name", `String name; "instructions", `String "committed" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let lock_path =
    Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:ctx.config.Workspace.base_path
    |> fun dir -> Filename.concat dir (name ^ ".toml.lock")
  in
  let release_failure =
    { File_lock_eio.lock_path
    ; phase = File_lock_eio.Release_process_lock
    ; cause =
        { File_lock_eio.error = Unix.EIO
        ; operation = "injected_release_after_commit"
        ; argument = lock_path
        }
    ; cleanup_failure = None
    }
  in
  match
    Keeper_turn_up_config_persistence.For_testing.persist_with_release_failure
      ~release_failure
      ~expected_revision:missing_config_revision
      ~config:ctx.config
      ~parsed
      ~meta
      ()
  with
  | Error error ->
    fail (Keeper_turn_up_config_persistence.error_to_string error)
  | Ok
      { value =
          { revision = Keeper_turn_up_config_persistence.Sha256 _; _ }
      ; warnings
      } ->
    check int "commit returns one typed release warning" 1 (List.length warnings);
    check bool "warning is lock release uncertainty" true
      (match warnings with
       | [ Keeper_turn_up_config_persistence.Lock_release_unconfirmed _ ] -> true
       | _ -> false)
  | Ok _ -> fail "commit receipt did not carry a sha256 revision"
;;

let test_rollback_after_rename_failure_requires_reconciliation () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-rollback-reconciliation-fixture" in
  let meta instructions =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parse instructions =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let initial =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed:(parse "initial")
        ~meta:(meta "initial")
        ()
    with
    | Ok _ -> current_revision_exn ctx.config name
    | Error error ->
      fail (Keeper_turn_up_config_persistence.error_to_string error)
  in
  (match
     Keeper_turn_up_config_persistence.For_testing.persist_with_rollback_parent_sync_failure
       ~expected_revision:initial
       ~config:ctx.config
       ~parsed:(parse "rejected")
       ~meta:(meta "rejected")
       ()
   with
   | Error
       (Keeper_turn_up_config_persistence.Composite_reconciliation_required
          { manifest = Some state; runtime_assignment = None }) ->
     check bool "observed authority is the restored snapshot" true
       (state.observed
        = Keeper_turn_up_config_persistence.Observed_revision initial.manifest)
   | Error error ->
     fail
       ("unexpected rollback error: "
        ^ Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "after-rename rollback failure was reported as committed");
  check bool "cache-invalidated read sees restored bytes" true
    (current_revision_exn ctx.config name = initial)
;;

(* Regression for the review finding on #35366: a successful
   compensating rollback used to leave the crash journal in place, so
   the next boot's recovery could re-apply this request's stale
   before-images over LATER successful writes. Pins the Ok branch of
   rollback clearing the journal, and the production startup recovery
   entry point answering No_journal afterwards. *)
let test_compensated_rollback_clears_crash_journal () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let journal_path =
    Keeper_config_journal.journal_path_for_base_path ~base_path
  in
  let name = "manifest-rollback-journal-clear-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let initial =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed
        ~meta
        ()
    with
    | Ok _ -> current_revision_exn ctx.config name
    | Error error ->
      fail (Keeper_turn_up_config_persistence.error_to_string error)
  in
  (match
     Keeper_turn_up_config_persistence.persist_with_publication
       ~expected_revision:initial
       ~config:ctx.config
       ~parsed
       ~meta
       ~publish:(fun _runtime_transaction _ -> Rollback ())
       ()
   with
   | Ok _ ->
     check bool "successful compensation cleared the crash journal" false
       (Sys.file_exists journal_path);
     let report =
       Server_bootstrap_maintenance
       .recover_keeper_config_journal_on_startup ~base_path
     in
     (match report.Keeper_config_journal.outcome with
      | Keeper_config_journal.No_journal -> ()
      | _ -> fail "startup recovery found a journal after compensated rollback")
   | Error error ->
     fail
       ("unexpected rollback error: "
       ^ Keeper_turn_up_config_persistence.error_to_string error));
  check bool "compensated rollback kept the pre-request state" true
    (current_revision_exn ctx.config name = initial)
;;

let test_publication_exception_restores_missing_manifest () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-publication-exception-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  (match
     Keeper_turn_up_config_persistence.persist_with_publication
       ~expected_revision:missing_config_revision
       ~config:ctx.config
       ~parsed
       ~meta
       ~publish:(fun _runtime_transaction _ ->
         raise (Failure "injected publication exception"))
       ()
   with
   | Error (Keeper_turn_up_config_persistence.Publication_exception _) -> ()
   | Error error ->
     fail
       ("unexpected publication error: "
        ^ Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "raising publication was reported as committed");
  check bool "publication exception leaves no orphan manifest" true
    (current_revision_exn ctx.config name
     = missing_config_revision)
;;

let test_post_write_revision_failure_restores_missing_manifest () =
  with_persisting_context @@ fun ctx ->
  let name = "manifest-post-write-read-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  (match
     Keeper_turn_up_config_persistence.For_testing
     .persist_with_post_write_revision_failure
       ~expected_revision:missing_config_revision
       ~config:ctx.config
       ~parsed
       ~meta
       ()
   with
   | Error (Keeper_turn_up_config_persistence.Io_error _) -> ()
   | Error error ->
     fail
       ("unexpected post-write read error: "
        ^ Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "post-write revision failure was reported as committed");
  check bool "post-write revision failure leaves no orphan manifest" true
    (current_revision_exn ctx.config name
     = missing_config_revision)
;;

let test_config_journal_recovery_recovers_composite_write () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let name = "journal-recovery-composite-fixture" in
  let manifest_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  let manifest_path = Filename.concat manifest_dir (name ^ ".toml") in
  let runtime_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
  in
  let manifest_before = "[keeper]\nname = \"journal-recovery-composite-fixture\"\n" in
  let runtime_before =
    "[exec.test]\nruntime = \"before\"\n"
  in
  Fs_compat.mkdir_p manifest_dir;
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Fs_compat.save_file manifest_path manifest_before;
  Fs_compat.save_file runtime_path runtime_before;
  let restore_manifest path snapshot =
    match snapshot with
    | Keeper_config_journal.Manifest_absent ->
      (try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
      Ok ()
    | Keeper_config_journal.Manifest_bytes source ->
      (try Ok (Fs_compat.save_file path source)
       with exn -> Error (Printexc.to_string exn))
  in
  let restore_runtime path (image : Keeper_config_journal.runtime_before_image) =
    match image with
    | Keeper_config_journal.Runtime_bytes source_text ->
      (try Ok (Fs_compat.save_file path source_text)
       with exn -> Error (Printexc.to_string exn))
    | Keeper_config_journal.Runtime_absent ->
      let () =
        try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ()
      in
      Ok ()
  in
  let journal_record : Keeper_config_journal.record =
    { tx_id = "journal-recovery-composite"
    ; keeper_name = name
    ; manifest_before = Keeper_config_journal.Manifest_bytes manifest_before
    ; runtime_before = Some (Keeper_config_journal.Runtime_bytes runtime_before)
    ; manifest_path
    ; runtime_path = Some runtime_path
    ; started_at_unix = Time_compat.now ()
    ; phase = Keeper_config_journal.Prepared
    }
  in
  (match Keeper_config_journal.stage ~base_path journal_record with
   | Ok () -> ()
   | Error error ->
     fail ("journal stage failed: " ^ error));
  let journal_path = Keeper_config_journal.journal_path_for_base_path ~base_path in
  check int "secret before-images are private" 0o600
    ((Unix.stat journal_path).Unix.st_perm land 0o777);
  let staged_bytes = Fs_compat.load_file journal_path in
  (match Keeper_config_journal.stage ~base_path { journal_record with tx_id = "replacement" } with
   | Error _ -> ()
   | Ok () -> fail "unresolved before-images were overwritten");
  check string "a rejected stage preserves the exact journal" staged_bytes
    (Fs_compat.load_file journal_path);
  Fs_compat.save_file manifest_path "[keeper]\nname = \"changed\"\n";
  Fs_compat.save_file runtime_path "[exec.test]\nruntime = \"changed\"\n";
  let report =
    Keeper_config_journal.recover_interrupted
      ~base_path
      ~manifest_restore:restore_manifest
      ~runtime_restore:restore_runtime
  in
  let manifest_restored, runtime_restored =
    match report.outcome with
    | Keeper_config_journal.Recovered_rolled_back
        { manifest_restored; runtime_restored } ->
      manifest_restored, runtime_restored
    | _ ->
      fail
        ("expected composite recovery to succeed, got: "
         ^ "unexpected recovery outcome")
  in
  check bool "manifest restored by recovery" true manifest_restored;
  check bool "runtime restored by recovery" true runtime_restored;
  check string "manifest bytes restored" manifest_before (Fs_compat.load_file manifest_path);
  check string "runtime bytes restored" runtime_before (Fs_compat.load_file runtime_path);
  check bool "journal was cleared" false (Sys.file_exists report.journal_path)
;;

(* Operator re-review 2026-09-12 (#35366, #2-a): a request-scoped write
   used to stage a fresh journal over an unresolved one, silently
   destroying the earlier write's before-images. Pins that persist
   refuses to run while an unresolved journal exists. *)
let test_publish_rejected_while_unresolved_journal_exists () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let name = "unresolved-journal-guard-fixture" in
  let manifest_path =
    Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      (name ^ ".toml")
  in
  let journal_record : Keeper_config_journal.record =
    { tx_id = "unresolved-guard-tx"
    ; keeper_name = name
    ; manifest_before = Keeper_config_journal.Manifest_absent
    ; runtime_before = None
    ; manifest_path
    ; runtime_path = None
    ; started_at_unix = Time_compat.now ()
    ; phase = Keeper_config_journal.Prepared
    }
  in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String "initial" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let initial =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:missing_config_revision
        ~config:ctx.config
        ~parsed
        ~meta
        ()
    with
    | Ok _ -> current_revision_exn ctx.config name
    | Error error ->
      fail (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let manifest_path =
    Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      (name ^ ".toml")
  in
  (match Keeper_config_journal.stage ~base_path journal_record with
   | Ok () -> ()
   | Error error -> fail ("journal stage failed: " ^ error));
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String "next" ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String "next" ])
    with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  (match
     Keeper_turn_up_config_persistence.persist
       ~expected_revision:initial
       ~config:ctx.config
       ~parsed
       ~meta
       ()
   with
   | Ok _ -> fail "expected persist to be rejected while an unresolved journal exists"
   | Error (Keeper_turn_up_config_persistence.Io_error detail) as outcome ->
     if
       try
         ignore (Str.search_forward (Str.regexp "configuration recovery required") detail 0);
         true
       with Not_found -> false
     then ignore outcome
     else
       fail ("expected stale-journal rejection, got: " ^ detail)
   | Error other ->
     fail
       ("expected Io_error, got: "
       ^ Keeper_turn_up_config_persistence.error_to_string other));
  check bool "manifest untouched by the rejected write" true
    (let bytes = Fs_compat.load_file manifest_path in
     try
       ignore
         (Str.search_forward
            (Str.regexp "instructions = \"initial\"")
            bytes
            0);
       true
     with Not_found -> false)
;;

let test_config_journal_recovery_ignores_missing_journal () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let manifest_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  let manifest_path = Filename.concat manifest_dir "no-journal.toml" in
  let runtime_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
  in
  let restore_manifest path snapshot =
    match snapshot with
    | Keeper_config_journal.Manifest_absent ->
      (try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
      Ok ()
    | Keeper_config_journal.Manifest_bytes source ->
      (try Ok (Fs_compat.save_file path source)
       with exn -> Error (Printexc.to_string exn))
  in
  let restore_runtime path (image : Keeper_config_journal.runtime_before_image) =
    match image with
    | Keeper_config_journal.Runtime_bytes source_text ->
      (try Ok (Fs_compat.save_file path source_text)
       with exn -> Error (Printexc.to_string exn))
    | Keeper_config_journal.Runtime_absent ->
      let () =
        try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ()
      in
      Ok ()
  in
  Fs_compat.mkdir_p manifest_dir;
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Fs_compat.save_file manifest_path "[keeper]\nname = \"no-journal\"\n";
  Fs_compat.save_file runtime_path "[exec.test]\nruntime = \"before\"\n";
  let report =
    Keeper_config_journal.recover_interrupted
      ~base_path
      ~manifest_restore:restore_manifest
      ~runtime_restore:restore_runtime
  in
  (match report.outcome with
   | Keeper_config_journal.No_journal -> ()
   | _ ->
     fail
       ("expected no_journal when no marker exists, got: "
        ^ "unexpected recovery outcome"));
  check bool "journal file absent" false (Sys.file_exists report.journal_path);
  check string "manifest untouched without recovery" "[keeper]\nname = \"no-journal\"\n"
    (Fs_compat.load_file manifest_path);
  check string "runtime untouched without recovery" "[exec.test]\nruntime = \"before\"\n"
    (Fs_compat.load_file runtime_path)
;;

let test_config_write_failures_compensate_once () =
  with_persisting_context @@ fun ctx ->
  let module P = Keeper_turn_up_config_persistence in
  let name = "journal-write-failure-fixture" in
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String name; "instructions", `String "initial"]) with
    | Ok meta -> meta | Error error -> fail error in
  let parsed = match parse_stating_a_profile ctx
      (`Assoc ["name", `String name; "instructions", `String "initial"]) with
    | Ok parsed -> parsed
    | Error error -> fail (Keeper_types_profile.tool_result_body error) in
  let path = Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path:ctx.config.base_path)
      (name ^ ".toml") in
  let journal_path = Keeper_config_journal.journal_path_for_base_path
      ~base_path:ctx.config.base_path in
  let run ?write_manifest ~raises () =
    let restores = ref 0 and publications = ref 0 in
    let result = P.For_testing.persist_with_faults ?write_manifest
        ~on_restore:(fun () -> incr restores)
        ~expected_revision:missing_config_revision ~config:ctx.config ~parsed ~meta
        ~publish:(fun _ _ ->
          incr publications;
          if raises then raise (Failure "injected publish failure");
          P.Commit ()) () in
    (match result with
     | Error (P.Publication_exception _) when raises -> ()
     | Error (P.Io_error _) when not raises -> ()
     | Error error -> fail (P.error_to_string error)
     | Ok _ -> fail "failed write was reported as committed");
    check int "compensation runs once" 1 !restores;
    check int "write failure does not publish" (if raises then 1 else 0) !publications;
    check bool "no orphan manifest remains" false (Sys.file_exists path);
    check bool "completed compensation clears recovery authority" false
      (Sys.file_exists journal_path)
  in
  List.iter (fun after_rename ->
    let sync_file _ = if not after_rename then raise (Failure "payload sync failed") in
    let sync_parent _ = if after_rename then raise (Failure "parent sync failed") in
    let write_manifest path =
      Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_file ~sync_parent path "new manifest bytes" in
    run ~write_manifest ~raises:false ()) [false; true];
  run ~raises:true ()
;;

let test_journal_rejects_foreign_paths_and_unreadable_files () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let journal_path = Keeper_config_journal.journal_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname journal_path);
  let record : Keeper_config_journal.record =
    { tx_id = "foreign"; keeper_name = "journal-boundary-fixture"
    ; manifest_before = Manifest_absent; runtime_before = None
    ; manifest_path = Filename.concat base_path "unrelated.toml"
    ; runtime_path = None; started_at_unix = 0.; phase = Prepared } in
  let json = Keeper_config_journal.record_to_yojson record in
  Fs_compat.save_file journal_path (Yojson.Safe.to_string json);
  let restores = ref 0 in
  let report = Keeper_config_journal.recover_interrupted ~base_path
      ~manifest_restore:(fun _ _ -> incr restores; Ok ())
      ~runtime_restore:(fun _ _ -> incr restores; Ok ()) in
  (match report.outcome with
   | Journal_corrupt _ -> () | _ -> fail "foreign recovery target was accepted");
  check int "validation precedes every restore" 0 !restores;
  check bool "invalid evidence remains available" true (Sys.file_exists journal_path);
  (match Keeper_config_journal.load ~journal_path:(Filename.concat journal_path "child") with
   | Error _ -> () | Ok _ -> fail "ENOTDIR was misreported as a missing journal");
  let sentinel = { record with runtime_before = Some (Runtime_bytes "absent") } in
  match Keeper_config_journal.record_of_yojson
          (Keeper_config_journal.record_to_yojson sentinel) with
  | Ok decoded -> check bool "literal bytes do not decode as file absence" true
      (decoded.runtime_before = Some (Runtime_bytes "absent"))
  | Error detail -> fail detail
;;

let test_retained_journal_protects_all_config_writers () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let manifest_path = Filename.concat
    (Config_dir_resolver.keepers_dir_for_base_path ~base_path) "guarded.toml" in
  Fs_compat.mkdir_p (Filename.dirname manifest_path);
  let source = Fs_compat.load_file (Masc_test_deps.source_path "config/runtime.toml") in
  Fs_compat.save_file runtime_config_path source;
  Fs_compat.save_file manifest_path "before";
  let journal_path = Keeper_config_journal.journal_path_for_base_path ~base_path in
  let record : Keeper_config_journal.record =
    { tx_id = "retained"; keeper_name = "guarded";
      manifest_before = Manifest_bytes "before"; runtime_before = Some (Runtime_bytes source);
      manifest_path; runtime_path = Some runtime_config_path;
      started_at_unix = 0.; phase = Prepared } in
  let calls = ref 0 in
  let writers =
    [ "save", (fun () -> Runtime_config_commit.save_config_text ~runtime_config_path source |> Result.map ignore)
    ; "edit", (fun () -> Runtime_config_commit.edit_config_text ~runtime_config_path
        (fun text -> incr calls; text) |> Result.map ignore)
    ; "assignment removal", (fun () -> Runtime_config_file.with_keeper_assignment_transaction
        ~runtime_config_path ~keeper_name:"guarded"
        (fun transaction -> incr calls;
          Runtime_keeper_assignment.commit_keeper_removal ~own_endpoint:None
            ~release_endpoint:(fun _ ~remaining:_ -> Ok ()) transaction)
        |> function Error detail -> Error detail
           | Ok receipt -> Result.map ignore receipt.Runtime_config_file.value)
    ; "setup activation", (fun () -> Runtime_config_file.with_config_lock ~runtime_config_path
        (fun () -> incr calls; Ok ()))
    ; "manifest", (fun () -> Runtime_config_file.with_manifest_config_lock ~runtime_config_path ~manifest_path
        (fun () -> incr calls; Fs_compat.save_file manifest_path "after"; Ok ())) ] in
  let check_blocked label =
    let journal_before = Fs_compat.load_file journal_path in
    List.iter (fun (name, write) ->
      match write () with
      | Error detail -> check bool (label ^ " " ^ name ^ " reports recovery authority") true
          (String.starts_with ~prefix:"configuration recovery required" detail)
      | Ok () -> fail (label ^ " admitted " ^ name)) writers;
    check int (label ^ " never entered edit bodies") 0 !calls;
    check string (label ^ " preserves runtime") source (Fs_compat.load_file runtime_config_path);
    check string (label ^ " preserves manifest") "before" (Fs_compat.load_file manifest_path);
    check string (label ^ " preserves journal") journal_before (Fs_compat.load_file journal_path)
  in
  (match Keeper_config_journal.stage ~base_path record with Ok () -> () | Error detail -> fail detail);
  check_blocked "retained";
  Fs_compat.save_file journal_path "{corrupt";
  check_blocked "corrupt";
  (match Keeper_config_journal.clear ~journal_path with Ok () -> () | Error detail -> fail detail);
  let synced = ref false in
  (match Runtime_config_commit.For_testing.with_config_lock_with_journal_sync_parent
      ~runtime_config_path
      ~sync_parent:(fun directory ->
        synced := true;
        raise (Unix.Unix_error (Unix.EIO, "fsync", directory)))
      (fun () -> incr calls) with
   | Error detail -> check bool "failed retirement sync is explicit" true
       (String.starts_with ~prefix:"configuration journal retirement unconfirmed" detail)
   | Ok () -> fail "unconfirmed journal retirement admitted a writer");
  check bool "absence still confirms durable retirement" true !synced;
  check int "failed retirement sync does not enter writer" 0 !calls;
  List.iter (fun (name, write) -> match write () with
    | Ok () -> () | Error detail -> fail (name ^ ": " ^ detail)) writers;
  check int "absent journal admits all callback bodies" 4 !calls;
  check string "manifest writer applied after retirement" "after" (Fs_compat.load_file manifest_path)
;;

let test_actor_publication_starts_after_config_commit () =
  let exception Interrupted_publication in
  with_persisting_context @@ fun ctx ->
  let module P = Keeper_turn_up_config_persistence in
  let name = "journal-post-commit-fixture" in
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String name; "instructions", `String "committed"]) with
    | Ok meta -> meta | Error error -> fail error in
  let parsed = match parse_stating_a_profile ctx
      (`Assoc ["name", `String name; "instructions", `String "committed"]) with
    | Ok parsed -> parsed
    | Error error -> fail (Keeper_types_profile.tool_result_body error) in
  let meta = { meta with sandbox_image = parsed.profile_defaults.sandbox_image } in
  let journal_path = Keeper_config_journal.journal_path_for_base_path
      ~base_path:ctx.config.base_path in
  let published = ref false in
  (match P.commit_configuration ~expected_revision:missing_config_revision
      ~config:ctx.config ~parsed ~meta
      ~publish:(fun outcome _revision ->
        check bool "declaration is visible before actor publication" true
          (Sys.file_exists outcome.path);
        check bool "journal retired before actor publication" false
          (Sys.file_exists journal_path);
        published := true;
        raise Interrupted_publication) () with
   | exception Interrupted_publication -> ()
   | exception exn -> fail (Printexc.to_string exn)
   | Error error -> fail (P.error_to_string error)
   | Ok _ -> fail "injected interruption did not propagate");
  check bool "actor publication was reached" true !published;
  let committed_revision = current_revision_exn ctx.config name in
  check bool "interrupted publication preserves committed configuration" false
    (committed_revision = missing_config_revision);
  (match Keeper_config_journal.load ~journal_path with
   | Ok None -> () | _ -> fail "restart would roll back committed actor configuration");
  match P.commit_configuration ~expected_revision:committed_revision
      ~config:ctx.config ~parsed ~meta ~publish:(fun _ revision -> revision) () with
  | Ok {value; _} -> check bool "retry observes committed revision" true
      (value = committed_revision)
  | Error error -> fail (P.error_to_string error)
;;

let test_initial_configuration_rechecks_journal_after_early_recovery () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let manifest_path = Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path) "boot-race.toml" in
  Fs_compat.mkdir_p (Filename.dirname manifest_path);
  Fs_compat.save_file runtime_path "before-runtime";
  Fs_compat.save_file manifest_path "before-manifest";
  let early = Server_bootstrap_maintenance.recover_keeper_config_journal_on_startup ~base_path in
  (match early.outcome with No_journal -> () | _ -> fail "expected initial no-journal observation");
  let record : Keeper_config_journal.record =
    {tx_id="boot-race"; keeper_name="boot-race";
     manifest_before=Manifest_bytes "before-manifest";
     runtime_before=Some (Runtime_bytes "before-runtime");
     manifest_path; runtime_path=Some runtime_path; started_at_unix=0.; phase=Prepared} in
  (* A writer acquires the same lock after the early check, then crashes
     after the first file replacement, before startup's actual read. *)
  (match Runtime_config_file.with_config_lock ~runtime_config_path:runtime_path (fun () ->
     match Keeper_config_journal.stage ~base_path record with
     | Error detail -> Error detail
     | Ok () -> Fs_compat.save_file manifest_path "interrupted-manifest"; Ok ()) with
   | Ok () -> () | Error detail -> fail detail);
  let constructed = ref false in
  (match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
     (fun ~runtime_config_path ->
       constructed := true;
       Runtime_config_file.load_config_observation ~runtime_config_path ()) with
   | Error detail -> check bool "late journal requires recovery" true
       (String.starts_with ~prefix:"configuration recovery required" detail)
   | Ok _ -> fail "initial configuration accepted an interrupted dual write");
  check bool "constructor and publication were never entered" false !constructed;
  check string "retained manifest remains evidence" "interrupted-manifest"
    (Fs_compat.load_file manifest_path);
  check bool "diagnostic configuration reads remain available" true
    (Result.is_ok (Runtime_config_file.load_config_observation ~runtime_config_path:runtime_path ()))
;;

let test_initial_configuration_excludes_concurrent_writers () =
  with_persisting_context @@ fun ctx ->
  let timer = Monotonic_deadline.start () in
  let writer_delay_s = 2. *. lock_timeout_s in
  let deadline = Monotonic_deadline.after ~seconds:lock_timeout_s in
  Eio.Time.with_timeout_exn ctx.clock lock_timeout_s @@ fun () ->
  let base_path = ctx.config.Workspace.base_path in
  let writer_entered = ref false in
  let initialized = Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
    (fun ~runtime_config_path ->
      Fs_compat.save_file runtime_config_path "before";
      check int "initial publication holds the config lock" 1 (lock_participants runtime_config_path);
      let writer =
        Eio.Fiber.fork_promise ~sw:ctx.sw (fun () ->
          Eio.Time.sleep ctx.clock writer_delay_s;
          Runtime_config_file.with_config_lock ~runtime_config_path (fun () ->
            writer_entered := true;
            Fs_compat.save_file runtime_config_path "after";
            Ok ()))
      in
      Fun.protect
        ~finally:(fun () ->
          Printf.printf "CONTENTION_PROBE limit_s=%.2f writer_delay_s=%.2f elapsed_s=%.3f participants=%d entered=%b\n%!"
            lock_timeout_s writer_delay_s (Monotonic_deadline.elapsed_seconds timer)
            (lock_participants runtime_config_path) !writer_entered)
        (fun () -> await_contender ~deadline runtime_config_path writer);
      check bool "writer cannot enter during initial publication" false !writer_entered;
      check string "initial readers see original bytes" "before"
        (Fs_compat.load_file runtime_config_path);
      runtime_config_path, writer) in
  let runtime_path, writer = match initialized with Ok pair -> pair | Error detail -> fail detail in
  (match Eio.Promise.await_exn writer with Ok () -> () | Error detail -> fail detail);
  check bool "writer proceeds after initial publication" true !writer_entered;
  check string "subsequent reader sees completed writer" "after" (Fs_compat.load_file runtime_path)
;;

let test_initial_configuration_preserves_setup_observations () =
  with_env "MASC_CONFIG_BOOTSTRAP" "skip" @@ fun () ->
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let observe () = Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
    (fun ~runtime_config_path -> Runtime_config_file.load_config_observation ~runtime_config_path ()) in
  (match observe () with
   | Ok (Error _) -> ()
   | Error detail -> fail ("missing model configuration became lock failure: " ^ detail)
   | Ok (Ok _) -> fail "missing runtime configuration was invented");
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.save_file runtime_path "[invalid TOML";
  (match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
     (fun ~runtime_config_path ->
       match Runtime_config_file.load_config_observation ~runtime_config_path () with
       | Error _ -> fail "invalid model bytes should remain observable"
       | Ok observation -> Runtime.init_default_degraded_observation observation) with
   | Ok (Error _) -> ()
   | Error detail -> fail ("invalid model configuration became lock failure: " ^ detail)
   | Ok (Ok _) -> fail "invalid model configuration initialized")
;;

let test_no_journal_startup_preserves_read_only_config () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let config_root = Filename.dirname runtime_path in
  Fs_compat.mkdir_p config_root;
  let permissions = (Unix.stat config_root).Unix.st_perm in
  Eio.Switch.on_release ctx.sw (fun () -> Unix.chmod config_root permissions);
  Unix.chmod config_root 0o500;
  let report = Server_bootstrap_maintenance.recover_keeper_config_journal_on_startup ~base_path in
  (match report.outcome with
   | Keeper_config_journal.No_journal -> ()
   | _ -> fail "read-only configuration without a journal requires no recovery write");
  check bool "no transaction lock is created for a read-only no-op" false
    (Sys.file_exists (runtime_path ^ ".lock"))
;;

let test_config_journal_recovery_corrupt_journal_flags_error () =
  with_persisting_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let manifest_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  let manifest_path = Filename.concat manifest_dir "corrupt-journal.toml" in
  let runtime_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
  in
  let restore_manifest path snapshot =
    match snapshot with
    | Keeper_config_journal.Manifest_absent ->
      (try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
      Ok ()
    | Keeper_config_journal.Manifest_bytes source ->
      (try Ok (Fs_compat.save_file path source)
       with exn -> Error (Printexc.to_string exn))
  in
  let restore_runtime path (image : Keeper_config_journal.runtime_before_image) =
    match image with
    | Keeper_config_journal.Runtime_bytes source_text ->
      (try Ok (Fs_compat.save_file path source_text)
       with exn -> Error (Printexc.to_string exn))
    | Keeper_config_journal.Runtime_absent ->
      let () =
        try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ()
      in
      Ok ()
  in
  Fs_compat.mkdir_p manifest_dir;
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Fs_compat.save_file manifest_path "[keeper]\nname = \"corrupt\"\n";
  Fs_compat.save_file runtime_path "[exec.test]\nruntime = \"before\"\n";
  Fs_compat.save_file
    (Keeper_config_journal.journal_path_for_base_path ~base_path)
    "{ this is not json }";
  let report =
    Keeper_config_journal.recover_interrupted
      ~base_path
      ~manifest_restore:restore_manifest
      ~runtime_restore:restore_runtime
  in
  let _ =
    match report.outcome with
    | Keeper_config_journal.Journal_corrupt detail ->
      check bool "corrupt detail is visible" true (String.length detail > 0)
    | _ ->
      fail
        ("expected journal_corrupt on bad json, got: "
         ^ "unexpected recovery outcome")
  in
  check bool "corrupt journal is not auto-deleted" true
    (Sys.file_exists report.journal_path);
  check string "manifest unchanged while journal corrupt" "[keeper]\nname = \"corrupt\"\n"
    (Fs_compat.load_file manifest_path);
  check string "runtime unchanged while journal corrupt" "[exec.test]\nruntime = \"before\"\n"
    (Fs_compat.load_file runtime_path)
;;

let suites =
  [ ( "configuration revision"
    , [ test_case
            "an update refuses metadata for another Keeper"
            `Quick
            test_update_refuses_another_keepers_metadata
      ; test_case
            "an instruction placeholder leaves the working role intact"
            `Quick
            test_a_placeholder_cannot_replace_the_role
      ; test_case
            "one expected revision commits exactly one writer"
            `Quick
            test_manifest_revision_allows_only_one_stale_writer
      ; test_case
            "rejected create publication leaves manifest missing"
            `Quick
            test_rejected_create_publication_removes_manifest
      ; test_case
            "a rolled-back create announces the patchbay after the restore"
            `Quick
            test_rolled_back_create_announces_after_the_restore
      ; test_case
            "publication rollback restores both config authorities"
            `Quick
            test_publication_rollback_restores_manifest_and_runtime_bytes
      ; test_case
            "two processes with one revision produce one winner"
            `Quick
            test_two_processes_same_revision_have_one_winner
      ; test_case
            "revision projection and meta read share the manifest lock"
            `Quick
            test_revision_projection_holds_manifest_lock
      ; test_case
            "release failure preserves committed receipt"
            `Quick
            test_release_failure_preserves_committed_receipt
      ; test_case
            "rollback after rename failure requires reconciliation"
            `Quick
            test_rollback_after_rename_failure_requires_reconciliation
      ; test_case
            "publication exception restores missing manifest"
            `Quick
            test_publication_exception_restores_missing_manifest
      ; test_case
            "post-write revision failure restores missing manifest"
            `Quick
            test_post_write_revision_failure_restores_missing_manifest
      ; test_case
            "publish rejected while unresolved journal exists"
            `Quick
            test_publish_rejected_while_unresolved_journal_exists
      ; test_case
            "compensated rollback clears the crash journal"
            `Quick
            test_compensated_rollback_clears_crash_journal
      ; test_case "failed writes and publication compensate once" `Quick
            test_config_write_failures_compensate_once
      ; test_case "journal rejects foreign paths and preserves read errors" `Quick
            test_journal_rejects_foreign_paths_and_unreadable_files
      ; test_case "retained journal protects runtime and manifest writers" `Quick
            test_retained_journal_protects_all_config_writers
      ; test_case "actor publication follows durable configuration commit" `Quick
            test_actor_publication_starts_after_config_commit
      ; test_case "no-journal startup preserves read-only configuration" `Quick
            test_no_journal_startup_preserves_read_only_config
      ; test_case
            "journal recovery recovers interrupted dual-write"
            `Quick
            test_config_journal_recovery_recovers_composite_write
      ; test_case "initial configuration rechecks a journal staged after early recovery" `Quick
            test_initial_configuration_rechecks_journal_after_early_recovery
      ; test_case "initial configuration excludes a concurrent writer until publication" `Quick
            test_initial_configuration_excludes_concurrent_writers
      ; test_case "initial configuration preserves missing and invalid setup observations" `Quick
            test_initial_configuration_preserves_setup_observations
      ; test_case
            "journal recovery no-op when journal missing"
            `Quick
            test_config_journal_recovery_ignores_missing_journal
      ; test_case
            "journal recovery reports corrupt manifest"
            `Quick
            test_config_journal_recovery_corrupt_journal_flags_error
      ] )
  ]
