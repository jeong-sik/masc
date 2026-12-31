open Alcotest
open Masc
open Test_keeper_owner_fixture

module Reducer = Keeper_owner_reducer
module Owner_registry = Keeper_owner_registry

let test_owner_shutdown_linearizes_and_awaits_child () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"shutdown-owner"
         ~initial_meta:(Some (make_meta "shutdown-owner")))
  in
  let child_started, resolve_child_started = Eio.Promise.create () in
  let release_child, resolve_release_child = Eio.Promise.create () in
  let child_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      child_result
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         Eio.Promise.resolve resolve_child_started ();
         Eio.Promise.await release_child)));
  Eio.Promise.await child_started;
  let shutdown_id = Keeper_shutdown_types.Operation_id.generate () in
  (match owner_ok (Keeper_owner.begin_shutdown owner ~operation_id:shutdown_id) with
   | Keeper_turn_slot.Shutdown_reserved
       { operation_id = reserved
       ; in_flight = Some { lane = Keeper_turn_slot.Autonomous; _ }
       } ->
     check bool
       "shutdown reserves the requested operation"
       true
       (Keeper_shutdown_types.Operation_id.equal reserved shutdown_id)
   | Keeper_turn_slot.Shutdown_reserved _ -> fail "shutdown lost the active Owner child"
   | Keeper_turn_slot.Shutdown_already_reserved _ -> fail "fresh Owner was already reserved");
  check bool
    "shutdown projection publishes the reservation"
    true
    (Option.exists
       (Keeper_shutdown_types.Operation_id.equal shutdown_id)
       (Keeper_owner.shutdown_operation_id owner));
  (match Keeper_owner.run_maintenance_if_idle owner (fun () -> fail "shutdown admitted turn") with
   | Ok (`Busy (Keeper_turn_slot.Shutdown_requested reserved)) ->
     check bool
       "new turn sees typed shutdown owner"
       true
       (Keeper_shutdown_types.Operation_id.equal reserved shutdown_id)
   | Ok (`Busy (Keeper_turn_slot.Turn_busy _ | Keeper_turn_slot.Admission_paused)) -> fail "shutdown was reported as ordinary busy"
   | Ok (`Ran _) -> fail "shutdown admitted a new turn"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  (match
     Keeper_owner.submit_operation
       owner
       ~operation_id:(operation_id "kmsg-shutdown-rejected")
       ~source:operation_source
       ~input:(operation_input "must reject")
   with
   | Error Keeper_owner_error.Owner_stopping -> ()
   | Error error -> fail (Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "shutdown accepted a new operation");
  let idle_joined = Atomic.make false in
  Eio.Fiber.fork ~sw (fun () ->
    owner_ok (Keeper_owner.await_idle_after_shutdown owner);
    Atomic.set idle_joined true);
  Eio.Fiber.yield ();
  check bool "shutdown join waits for the preceding child" false (Atomic.get idle_joined);
  Eio.Promise.resolve resolve_release_child ();
  (match Eio.Stream.take child_result with
   | Ok (`Ran ()) -> ()
   | Ok `Interrupted -> fail "admitted child was reported interrupted"
   | Ok (`Busy _) -> fail "admitted child became busy"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  while not (Atomic.get idle_joined) do
    Eio.Fiber.yield ()
  done;
  (match owner_ok (Keeper_owner.rollback_shutdown owner ~operation_id:shutdown_id) with
   | Keeper_turn_slot.Shutdown_rolled_back -> ()
   | Keeper_turn_slot.Shutdown_not_reserved -> fail "shutdown reservation disappeared"
   | Keeper_turn_slot.Shutdown_reserved_by_other _ -> fail "shutdown owner changed");
  match Keeper_owner.run_maintenance_if_idle owner (fun () -> 7) with
  | Ok (`Ran 7) -> ()
  | Ok (`Ran _) -> fail "wrong post-rollback value"
  | Ok (`Busy _) -> fail "rollback did not reopen Owner turns"
  | Error error -> fail (Keeper_owner_error.error_to_string error)
;;

let test_owner_shutdown_restore_and_transition_are_typed () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"shutdown-restore-owner"
         ~initial_meta:(Some (make_meta "shutdown-restore-owner")))
  in
  let first = Keeper_shutdown_types.Operation_id.generate () in
  let successor = Keeper_shutdown_types.Operation_id.generate () in
  (match owner_ok (Keeper_owner.restore_shutdown owner ~operation_id:first) with
   | Keeper_turn_slot.Shutdown_restored -> ()
   | Keeper_turn_slot.Shutdown_already_restored | Keeper_turn_slot.Shutdown_restore_conflict _ ->
     fail "fresh shutdown restore failed");
  (match owner_ok (Keeper_owner.restore_shutdown owner ~operation_id:successor) with
   | Keeper_turn_slot.Shutdown_restore_conflict existing ->
     check bool
       "restore conflict preserves existing owner"
       true
       (Keeper_shutdown_types.Operation_id.equal existing first)
   | Keeper_turn_slot.Shutdown_restored | Keeper_turn_slot.Shutdown_already_restored ->
     fail "restore overwrote a different shutdown owner");
  (match
     owner_ok
       (Keeper_owner.transition_shutdown
          owner
          ~from_operation_id:first
          ~to_operation_id:(Some successor))
   with
   | Keeper_turn_slot.Shutdown_transition_applied -> ()
   | Keeper_turn_slot.Shutdown_transition_already_applied
   | Keeper_turn_slot.Shutdown_transition_reserved_by_other _ ->
     fail "shutdown successor transition failed");
  (match
     owner_ok
       (Keeper_owner.transition_shutdown
          owner
          ~from_operation_id:first
          ~to_operation_id:(Some successor))
   with
   | Keeper_turn_slot.Shutdown_transition_already_applied -> ()
   | Keeper_turn_slot.Shutdown_transition_applied
   | Keeper_turn_slot.Shutdown_transition_reserved_by_other _ ->
     fail "shutdown successor replay was not idempotent");
  match
    owner_ok
      (Keeper_owner.transition_shutdown
         owner
         ~from_operation_id:successor
         ~to_operation_id:None)
  with
  | Keeper_turn_slot.Shutdown_transition_applied ->
    check bool
      "terminal transition clears shutdown projection"
      true
      (Option.is_none (Keeper_owner.shutdown_operation_id owner))
  | Keeper_turn_slot.Shutdown_transition_already_applied
  | Keeper_turn_slot.Shutdown_transition_reserved_by_other _ ->
    fail "terminal shutdown transition failed"
;;

let latest_log_seq () =
  match Log.Ring.recent ~limit:1 () with
  | (entry : Log.Ring.entry) :: _ -> entry.seq
  | [] -> -1
;;

let test_same_process_recreate_reopens_purged_operation_store () =
  Eio_main.run @@ fun _env ->
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let keeper_name = "same-process-recreate" in
       let keeper_dir = Filename.concat base_path keeper_name in
       mkdir_p keeper_dir;
       let operation_store_path =
         Filename.concat keeper_dir Keeper_chat_operation_store.database_file
       in
       let persisted = ref None in
       let store : Keeper_meta_commit.store =
         { replace = (fun meta -> persisted := Some meta; Ok ())
         ; remove = (fun _meta -> persisted := None; Ok ())
         }
       in
       let meta = make_meta keeper_name in
       let owner =
         owner_ok
           (Keeper_owner.start ~base_path:(Filename.dirname operation_store_path)
              ~sw
              ~store
              ~operation_store_path
              ~session_root:(Filename.concat (Filename.dirname operation_store_path) "traces")
              ~now:(fun () -> 42.0)
              ~operation_runner:None
              ~keeper_name
              ~initial_meta:(Some meta))
       in
       let digest = Keeper_meta_json.Snapshot_digest.of_meta meta in
       (match
          owner_ok
            (Keeper_owner.apply_meta owner (Reducer.Delete_if_snapshot digest))
        with
        | None -> ()
        | Some _ -> fail "purge fixture retained Keeper metadata");
       Fs_compat.remove_tree keeper_dir;
       (match owner_ok (Keeper_owner.apply_meta owner (Reducer.Create meta)) with
        | Some recreated -> check string "recreated Keeper" keeper_name recreated.name
        | None -> fail "same-process recreation did not restore Keeper metadata");
       let operation_id = operation_id "kmsg-same-process-recreate" in
       ignore
         (owner_ok
            (Keeper_owner.submit_operation
               owner
               ~operation_id
               ~source:operation_source
               ~input:(operation_input "fresh request")));
       check bool
         "recreated operation store exists"
         true
         (Sys.file_exists operation_store_path);
       check bool
         "fresh operation is readable"
         true
         (Option.is_some (owner_ok (Keeper_owner.exact_operation owner operation_id))))
;;

(* #52839: the number is durable before [allocate_turn] returns, so an Owner
   started again after a turn died mid-way (no usage commit) hands out the
   next number, never the dead turn's. *)
let test_turn_number_survives_an_owner_restart_without_commit () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-test"));
       let meta = make_meta "alloc-restart" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed owner meta: " ^ detail));
       let with_owner f =
         Eio.Switch.run @@ fun sw ->
         (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
          | Ok _ -> ()
          | Error error -> fail (Owner_registry.install_error_to_string error));
         f ()
       in
       let allocate () =
         match Owner_registry.allocate_turn ~base_path ~keeper_name:meta.name with
         | Ok turn_id -> turn_id
         | Error error -> fail (Owner_registry.command_error_to_string error)
       in
       let persisted () =
         match Keeper_meta_store.read_meta config meta.name with
         | Ok (Some stored) -> stored.runtime
         | Ok None -> fail "allocation removed the keeper meta"
         | Error detail -> fail detail
       in
       let first = with_owner allocate in
       check int "the first turn number" 1 first;
       check int "the number is on disk before the turn runs" 1 (persisted ()).last_turn_id;
       check int "no usage was committed" 0 (persisted ()).usage.total_turns;
       let second = with_owner allocate in
       check int "the restarted Owner hands out a fresh number" 2 second)
;;

(* #52839: a turn for a name with no Keeper is the caller naming something
   absent, so the allocation says so in its type; only an Owner that exists
   and still fails is a refusal. *)
let test_turn_allocation_types_an_absent_keeper () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-test"));
       let meta = make_meta "alloc-present" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed owner meta: " ^ detail));
       Eio.Switch.run @@ fun sw ->
       (match
          Owner_registry.install_from_store
            ~sw ~operation_runner:None config
        with
        | Ok _ -> ()
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (match Keeper_turn_allocation.allocate ~config ~keeper_name:meta.name with
        | Ok turn_id -> check int "a present Keeper gets its first number" 1 turn_id
        | Error (Keeper_turn_allocation.Keeper_absent error)
        | Error (Keeper_turn_allocation.Owner_refused error) ->
          fail (Owner_registry.command_error_to_string error));
       match Keeper_turn_allocation.allocate ~config ~keeper_name:"alloc-absent" with
       | Error (Keeper_turn_allocation.Keeper_absent _) -> ()
       | Error (Keeper_turn_allocation.Owner_refused error) ->
         fail ("an absent Keeper read as an Owner failure: "
               ^ Owner_registry.command_error_to_string error)
       | Ok turn_id ->
         fail (Printf.sprintf "an absent Keeper got turn number %d" turn_id))
;;

let test_root_inventory_loads_and_extends_exactly_once () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-test"));
       let first = make_meta "inventory-first" in
       (match Keeper_meta_store.replace_snapshot config first with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed owner meta: " ^ detail));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "strict startup owner count" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let loaded =
         match Owner_registry.get ~base_path ~keeper_name:first.name with
         | Ok owner -> owner
         | Error error -> fail (Owner_registry.lookup_error_to_string error)
       in
       check bool
         "installed owner owns the v1 operation database"
         true
         (Sys.file_exists
            (Filename.concat
               (Filename.concat (Workspace.keepers_runtime_dir config) first.name)
               Keeper_chat_operation_store.database_file));
       let second = make_meta "inventory-second" in
       (match Owner_registry.create_meta ~base_path second with
        | Ok (Some committed) -> check string "dynamic owner identity" second.name committed.name
        | Ok None -> fail "dynamic owner create removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       let ensured =
         match Owner_registry.get ~base_path ~keeper_name:second.name with
         | Ok owner -> owner
         | Error error -> fail (Owner_registry.lookup_error_to_string error)
       in
       check bool
         "dynamically created owner owns the v1 operation database"
         true
         (Sys.file_exists
            (Filename.concat
               (Filename.concat (Workspace.keepers_runtime_dir config) second.name)
               Keeper_chat_operation_store.database_file));
       let loaded_again =
         match Owner_registry.get ~base_path ~keeper_name:first.name with
         | Ok owner -> owner
         | Error error -> fail (Owner_registry.lookup_error_to_string error)
       in
       check bool "lookup preserves the existing actor" true (loaded == loaded_again);
       check bool "different keeper receives a different actor" false (loaded == ensured);
       (match Owner_registry.create_meta ~base_path first with
        | Error
            (Owner_registry.Command_rejected
              (Keeper_owner_error.Reducer_rejected Reducer.Meta_already_exists)) ->
          ()
        | Error error -> fail ("wrong duplicate create error: " ^ Owner_registry.command_error_to_string error)
        | Ok _ -> fail "duplicate create replaced existing owner metadata");
       check int
         "dynamic owner extends inventory once"
         2
         (Owner_registry.For_testing.installed_owner_count ~base_path);
       (match Owner_registry.all_projections ~base_path with
        | Ok projections -> check int "fleet projection count" 2 (List.length projections)
       | Error error -> fail (Owner_registry.lookup_error_to_string error)))
;;

let test_root_inventory_isolates_invalid_owner_snapshots () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-isolation-test"));
       let valid = make_meta "inventory-valid" in
       Keeper_meta_store.replace_snapshot config valid |> Result.get_ok;
       let keepers_dir = Workspace.keepers_runtime_dir config in
       let operation_corrupt = make_meta "inventory-operation-corrupt" in
       Keeper_meta_store.replace_snapshot config operation_corrupt |> Result.get_ok;
       let operation_corrupt_dir =
         Filename.concat keepers_dir operation_corrupt.name
       in
       Unix.mkdir operation_corrupt_dir 0o755;
       Unix.mkdir
         (Filename.concat
            operation_corrupt_dir
            Keeper_chat_operation_store.database_file)
         0o755;
       (* Decodes to nothing: the store reads it as absent (#29610). *)
       Yojson.Safe.to_file
         (Filename.concat keepers_dir "inventory-corrupt.json")
         (`Assoc []);
       (* Cannot be read at all: a directory where the file should be. *)
       let unreadable_path = Filename.concat keepers_dir "inventory-unreadable.json" in
       Unix.mkdir unreadable_path 0o755;
       Yojson.Safe.to_file
         (Filename.concat keepers_dir "inventory-path-name.json")
         (Keeper_meta_json.meta_to_json (make_meta "inventory-payload-name"));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "only valid owner starts" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (match Owner_registry.get ~base_path ~keeper_name:valid.name with
        | Ok _ -> ()
        | Error error -> fail (Owner_registry.lookup_error_to_string error));
       List.iter
         (fun keeper_name ->
            match Owner_registry.get ~base_path ~keeper_name with
            | Error (Owner_registry.Owner_unavailable _) -> ()
            | Error error -> fail (Owner_registry.lookup_error_to_string error)
            | Ok _ -> fail ("invalid owner started: " ^ keeper_name))
         [ "inventory-unreadable"
         ; "inventory-path-name"
         ; "inventory-operation-corrupt"
         ];
       List.iter
         (fun keeper_name ->
            match Owner_registry.get ~base_path ~keeper_name with
            | Error (Owner_registry.Owner_not_found _) -> ()
            | Error error ->
              fail
                ("absent name was fenced: "
                 ^ Owner_registry.lookup_error_to_string error)
            | Ok _ -> fail ("absent name gained an owner: " ^ keeper_name))
         [ "inventory-corrupt"; "inventory-payload-name" ];
       (match
          Owner_registry.create_meta
            ~base_path
            (make_meta "inventory-unreadable")
        with
        | Error
            (Owner_registry.Command_lookup_failed
              (Owner_registry.Owner_unavailable _)) ->
          ()
        | Error error -> fail (Owner_registry.command_error_to_string error)
        | Ok _ -> fail "unreadable durable owner was overwritten as a new Keeper");
       check bool
         "the unreadable path is left as it was"
         true
         (Sys.is_directory unreadable_path);
       (match
          Owner_registry.create_meta
            ~base_path
            (make_meta "inventory-corrupt")
        with
        | Ok (Some committed) ->
          check string "absent name is created in place" "inventory-corrupt" committed.name
        | Ok None -> fail "create of an absent name removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       (match Keeper_meta_store.read_meta config "inventory-corrupt" with
        | Ok (Some persisted) ->
          check string
            "the undecodable file is replaced by the created snapshot"
            "inventory-corrupt"
            persisted.name
        | Ok None -> fail "created snapshot was not persisted"
        | Error detail -> fail detail);
       check int
         "invalid snapshots do not split owner identity"
         2
         (Owner_registry.For_testing.installed_owner_count ~base_path))
;;

(* #29708: the inventory is installed before declared keepers are
   materialised. A persisted meta this binary cannot decode reads as absent
   (#29610); fencing that name made [create_meta] refuse the materialisation
   with [Owner_unavailable] until the file was stripped by hand and the
   process restarted. *)
let test_root_inventory_reads_undecodable_meta_as_absent_and_boot_rematerializes () =
  init_runtime_default_for_tests ();
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let name = "inventory-undecodable-declared" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Keeper_runtime.reset_test_state base_path;
      Fs_compat.remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-boot-test"));
       let config_dir = Filename.concat base_path ".masc/config" in
       mkdir_p (Filename.concat config_dir "keepers");
       Masc_test_deps.with_workspace base_path @@ fun () ->
       (* Boot refuses a sandbox_image with nothing promoted on this host. *)
       Masc_test_deps.write_sandbox_image_catalog ~base_path
         [ "base", Masc_test_deps.live_sandbox_image_tag ];
       let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
       write_file
         (Filename.concat keepers_dir (name ^ ".toml"))
         (Printf.sprintf
            "[keeper]\nname = \"%s\"\ninstructions = \"test keeper\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
            name);
       Keeper_meta_store.replace_snapshot config (make_meta name) |> Result.get_ok;
       let meta_path = Keeper_types_profile.keeper_meta_path config name in
       let undecodable =
         `Assoc
           (Yojson.Safe.Util.to_assoc (Yojson.Safe.from_file meta_path)
            @ [ "last_compaction_check_ts", `Float 0. ])
       in
       Yojson.Safe.to_file meta_path undecodable;
       let expected_warn =
         Printf.sprintf
           "keeper meta unreadable at %s, treating as absent (accumulated \
            counters in it are lost; the declaration re-materialises the \
            keeper): invalid current keeper meta: fields outside the current \
            schema: last_compaction_check_ts"
           meta_path
       in
       let baseline = latest_log_seq () in
       Eio.Switch.run @@ fun sw ->
       Masc_test_deps.with_server_root_switch ~sw @@ fun () ->
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "an undecodable meta installs no owner" 0 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (match Owner_registry.get ~base_path ~keeper_name:name with
        | Error (Owner_registry.Owner_not_found _) -> ()
        | Error error ->
          fail
            ("undecodable meta was fenced: "
             ^ Owner_registry.lookup_error_to_string error)
        | Ok _ -> fail "undecodable meta started an owner");
       let ctx : _ Keeper_types_profile.context =
         { config
         ; agent_name = "owner-boot-test"
         ; sw
         ; clock = Eio.Stdenv.clock env
         ; proc_mgr = None
         ; net = None
         ; publication_recovery_provider =
             Masc_test_deps.non_runtime_publication_recovery_provider
         }
       in
       Fun.protect
         ~finally:(fun () -> Keeper_runtime.stop_keepalive ~base_path name)
         (fun () ->
            (match Keeper_runtime.load_or_materialize_boot_meta ctx name with
             | Error detail
               when String_util.string_contains_substring
                      ~needle:"docker_preflight_failed"
                      detail ->
               (* No docker daemon here (the release-evidence bundle runs no
                  daemon): the declarative meta still re-materialises -- the
                  bootstrap log shows it -- and only the sandbox runtime
                  preflight fails, which this test does not exercise. The
                  runtime-materialisation checks below need a live sandbox, so
                  skip them rather than fail on the absent daemon. *)
               ()
             | Error detail ->
               fail ("boot did not re-materialise the declared keeper: " ^ detail)
             | Ok resolution ->
               check bool
                 "declared keeper is re-materialised at boot"
                 true
                 resolution.Keeper_runtime.materialized;
               check string
                 "the re-materialised keeper is the declared one"
                 name
                 resolution.Keeper_runtime.meta.name;
               (match Owner_registry.get ~base_path ~keeper_name:name with
                | Ok _ -> ()
                | Error error ->
                  fail
                    ("re-materialised keeper has no owner: "
                     ^ Owner_registry.lookup_error_to_string error));
               let warns =
                 Log.Ring.recent
                   ~limit:1000
                   ~module_filter:"Keeper"
                   ~since_seq:baseline
                   ~order:`Oldest_first
                   ()
                 |> List.filter (fun (entry : Log.Ring.entry) ->
                      entry.level = Log.Warn
                      && String.equal entry.message expected_warn)
               in
               check int
                 "the loss is named once, in the store's WARN"
                 1
                 (List.length warns);
               (match Keeper_meta_store.read_meta config name with
                | Ok (Some persisted) ->
                  check bool
                    "the re-materialised snapshot replaced the undecodable file"
                    false
                    (Keeper_id.Trace_id.equal
                       persisted.runtime.trace_id
                       (make_meta name).runtime.trace_id)
                | Ok None -> fail "re-materialised meta was not persisted"
                | Error detail -> fail detail);
               check bool
                 "no boot failure is recorded"
                 true
                 (Option.is_none
                    (Keeper_runtime.boot_meta_failure_for ~base_path ~name)))))
;;

let test_owner_projection_replacement_and_root_isolation () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Eio.Switch.run @@ fun sw ->
    let other_root = Filename.concat base_path "other-root" in
    Unix.mkdir other_root 0o755;
    let initial = make_meta "projection-replacement" in
    let store = { Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
    let first =
      owner_ok (start_owner ~sw ~store ~keeper_name:initial.name ~initial_meta:(Some initial))
    in
    let second =
      owner_ok (start_owner ~sw ~store ~keeper_name:initial.name ~initial_meta:(Some initial))
    in
    let install root owner =
      Keeper_owner_projection.install ~base_path:root ~keeper_name:initial.name owner
    in
    let remove root owner =
      Keeper_owner_projection.remove ~base_path:root ~keeper_name:initial.name owner
    in
    let meta_at root =
      match Keeper_owner_projection.lookup ~base_path:root ~keeper_name:initial.name with
      | Owner_absent -> fail "projection owner disappeared"
      | Owner_projection { meta = None; _ } -> fail "projection metadata disappeared"
      | Owner_projection { meta = Some meta; _ } -> meta
    in
    Fun.protect
      ~finally:(fun () ->
        List.iter (fun root -> remove root first; remove root second) [base_path; other_root])
      (fun () ->
        install base_path first;
        install other_root first;
        check bool "replacement has a distinct Owner handle" false (first == second);
        install (base_path ^ "/./") second;
        remove base_path first;
        check int "late cleanup preserves the initially identical replacement" 0
          (meta_at base_path).runtime.usage.total_turns;
        ignore (owner_ok (Keeper_owner.apply_meta second (usage_commit initial)));
        check int "lookup reads the Owner's latest projection" 1
          (meta_at (base_path ^ "/./")).runtime.usage.total_turns;
        check int "same name in another root retains its own Owner" 0
          (meta_at other_root).runtime.usage.total_turns;
        let digest = Keeper_meta_json.Snapshot_digest.of_meta (meta_at base_path) in
        ignore (owner_ok (Keeper_owner.apply_meta second (Reducer.Delete_if_snapshot digest)));
        (match Keeper_owner_projection.lookup ~base_path ~keeper_name:initial.name with
         | Owner_projection { meta = None; _ } -> ()
         | Owner_projection { meta = Some _; _ } -> fail "lookup retained deleted metadata"
         | Owner_absent -> fail "metadata deletion lost the installed Owner handle");
        remove base_path second;
        (match Keeper_owner_projection.lookup ~base_path ~keeper_name:initial.name with
         | Owner_absent -> ()
         | Owner_projection _ -> fail "removed Owner remains in the projection index");
        remove other_root second;
        check int "removal preserves a different root and Owner" 0
          (meta_at other_root).runtime.usage.total_turns))
;;

let test_owner_projection_concurrent_writers_preserve_other_keys () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Eio.Switch.run @@ fun sw ->
    let store = { Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
    let start name updated_at =
      let initial = { (make_meta name) with updated_at } in
      owner_ok (start_owner ~sw ~store ~keeper_name:name ~initial_meta:(Some initial))
    in
    let first_name = "projection-writer-first" in
    let second_name = "projection-writer-second" in
    let first_odd = start first_name "odd-generation" in
    let first_even = start first_name "even-generation" in
    let second_odd = start second_name "odd-generation" in
    let second_even = start second_name "even-generation" in
    let install name owner =
      Keeper_owner_projection.install ~base_path ~keeper_name:name owner
    in
    let remove name owner =
      Keeper_owner_projection.remove ~base_path ~keeper_name:name owner
    in
    let check_name name updated_at =
      match Keeper_owner_projection.lookup ~base_path ~keeper_name:name with
      | Owner_absent -> fail "concurrent writer lost a projection key"
      | Owner_projection { meta = None; _ } -> fail "concurrent lookup lost metadata"
      | Owner_projection { meta = Some meta; _ } ->
          check string "concurrent lookup retains the named Owner" name meta.name;
          check string "concurrent lookup retains this round's replacement"
            updated_at meta.updated_at
    in
    let stopped = Atomic.make false in
    let requested_round = Atomic.make 0 in
    let completed_rounds = Atomic.make 0 in
    let rec await_round round =
      if Atomic.get stopped then false
      else if Atomic.get requested_round >= round then true
      else (Domain.cpu_relax (); await_round round)
    in
    let rec await_completed round =
      if Atomic.get completed_rounds = 2 * round then ()
      else if Atomic.get stopped then fail "projection writer stopped before completing its round"
      else (Domain.cpu_relax (); await_completed round)
    in
    let writer name odd even =
      Domain.spawn (fun () ->
        let finished_normally = ref false in
        Fun.protect
          ~finally:(fun () ->
            if not !finished_normally then Atomic.set stopped true)
          (fun () ->
            let current = ref None in
            for round = 1 to 300 do
              if await_round round then (
                Option.iter (remove name) !current;
                let replacement = if round mod 2 = 1 then odd else even in
                install name replacement;
                current := Some replacement;
                Atomic.incr completed_rounds)
            done;
            finished_normally := true))
    in
    let stop_and_join writer =
      Atomic.set stopped true;
      Domain.join writer
    in
    Fun.protect
      ~finally:(fun () ->
        List.iter (remove first_name) [first_odd; first_even];
        List.iter (remove second_name) [second_odd; second_even])
      (fun () ->
        let first_writer = writer first_name first_odd first_even in
        Fun.protect ~finally:(fun () -> stop_and_join first_writer) (fun () ->
          let second_writer = writer second_name second_odd second_even in
          Fun.protect ~finally:(fun () -> stop_and_join second_writer) (fun () ->
            for round = 1 to 300 do
              Atomic.set requested_round round;
              await_completed round;
              let updated_at = if round mod 2 = 1 then "odd-generation" else "even-generation" in
              check_name first_name updated_at;
              check_name second_name updated_at
            done))))
;;

let test_registry_reads_owner_atomic_projection () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-projection-test"));
       let initial = make_meta "atomic-projection" in
       Keeper_meta_store.replace_snapshot config initial |> Result.get_ok;
       Owner_registry.install_from_store ~sw ~operation_runner:None config
       |> Result.get_ok
       |> ignore;
       let stale_entry =
         Keeper_registry.For_testing.register ~base_path initial.name initial
       in
       (match
          Owner_registry.apply_meta
            ~base_path
            ~keeper_name:initial.name
            (usage_commit initial)
        with
        | Ok (Some _) -> ()
        | Ok None -> fail "owner usage commit removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       Keeper_registry.For_testing.unsafe_put_entry
         ~base_path
         initial.name
         stale_entry;
       match Keeper_registry.get ~base_path initial.name with
       | Some entry ->
         check
           int
           "registry read overlays owner Atomic projection"
           1
           entry.meta.runtime.usage.total_turns
       | None -> fail "owner-backed registry entry disappeared")
;;

let test_lifecycle_reservation_remains_owner_admission_authority () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-reservation-test"));
       let meta = make_meta "inventory-reserved" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed reserved owner meta: " ^ detail));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "reserved owner count" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let token =
         match
           Keeper_lifecycle_reservation.acquire
             ~base_path
             ~keeper_name:meta.name
             ~purpose:Keeper_lifecycle_reservation.Paused_work_disposition
         with
         | Ok token -> token
         | Error _ -> fail "failed to acquire lifecycle reservation"
       in
       let command =
         assign_task "reserved-command"
       in
       (match Owner_registry.apply_meta ~base_path ~keeper_name:meta.name command with
        | Error (Owner_registry.Command_lifecycle_reserved _) -> ()
        | Error error ->
          fail
            ("wrong reservation rejection: "
             ^ Owner_registry.command_error_to_string error)
        | Ok _ -> fail "unowned command crossed lifecycle reservation");
       (match
          Owner_registry.apply_meta
            ~lifecycle_token:token
            ~base_path
            ~keeper_name:meta.name
            command
        with
        | Ok (Some updated) -> check bool "reservation owner committed" true (holds_fixture_task updated)
        | Ok None -> fail "reservation owner removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       match Keeper_lifecycle_reservation.release token with
       | Keeper_lifecycle_reservation.Released -> ()
       | outcome ->
         fail
           ("failed to release lifecycle reservation: "
            ^ Keeper_lifecycle_reservation.release_outcome_to_string outcome))
;;

let test_create_waits_for_lifecycle_admission_before_installing_owner () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-create-reservation-test"));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "empty owner inventory" 0 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let meta = make_meta "create-reserved" in
       let token =
         match
           Keeper_lifecycle_reservation.acquire
             ~base_path
             ~keeper_name:meta.name
             ~purpose:Keeper_lifecycle_reservation.Paused_work_disposition
         with
         | Ok token -> token
         | Error _ -> fail "failed to reserve create identity"
       in
       (match Owner_registry.create_meta ~base_path meta with
        | Error (Owner_registry.Command_lifecycle_reserved _) -> ()
        | Error error -> fail (Owner_registry.command_error_to_string error)
        | Ok _ -> fail "create crossed lifecycle reservation");
       check int
         "rejected create installs no empty owner"
         0
         (Owner_registry.For_testing.installed_owner_count ~base_path);
       (match Keeper_lifecycle_reservation.release token with
        | Keeper_lifecycle_reservation.Released -> ()
        | outcome ->
          fail
            ("failed to release create reservation: "
             ^ Keeper_lifecycle_reservation.release_outcome_to_string outcome));
       (match Owner_registry.create_meta ~base_path meta with
        | Ok (Some committed) -> check string "admitted create" meta.name committed.name
        | Ok None -> fail "admitted create removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       check int
         "admitted create installs one owner"
         1
         (Owner_registry.For_testing.installed_owner_count ~base_path))
;;

(* A stored meta of another schema, and the empty Owner inventory that a
   running server has when the file appears after its start. *)
let with_undecodable_meta name f =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-create-test"));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "no Owner is installed" 0 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let path = Keeper_types_profile.keeper_meta_path config name in
       mkdir_p (Filename.dirname path);
       let bytes = {|{"goal":"counters of another schema"}|} in
       write_file path bytes;
       f ~config ~base_path ~path ~bytes)
;;

let set_aside_copies path =
  let prefix = Filename.basename path ^ ".rejected-" in
  let folder = Filename.dirname path in
  Sys.readdir folder
  |> Array.to_list
  |> List.filter (String.starts_with ~prefix)
  |> List.map (fun name -> Fs_compat.load_file (Filename.concat folder name))
;;

let check_created config name = function
  | Error error -> fail (Owner_registry.command_error_to_string error)
  | Ok None -> fail "the create removed the metadata"
  | Ok (Some (_ : Keeper_meta_contract.keeper_meta)) ->
    (match Keeper_meta_store.read_meta config name with
     | Ok (Some persisted) -> check string "the new meta is stored" name persisted.name
     | Ok None -> fail "the new meta is not at its path"
     | Error detail -> fail detail)
;;

(* masc_keeper_up reaches [create_meta] without the boot path, which was the
   only one that set the old file aside. *)
let test_create_keeps_the_bytes_of_an_undecodable_meta () =
  let name = "create-over-undecodable" in
  with_undecodable_meta name @@ fun ~config ~base_path ~path ~bytes ->
  Owner_registry.create_meta ~base_path (make_meta name) |> check_created config name;
  check (list string) "the old bytes are beside it, once" [ bytes ] (set_aside_copies path)
;;

let test_create_writes_nothing_over_a_meta_it_cannot_set_aside () =
  (* Root ignores permission bits, so the move would not fail. *)
  if Unix.geteuid () = 0 then skip ();
  let name = "create-cannot-set-aside" in
  with_undecodable_meta name @@ fun ~config ~base_path ~path ~bytes ->
  let folder = Filename.dirname path in
  (* The Owner opens its operation store in this folder before the create. *)
  mkdir_p (Filename.concat folder name);
  let writable = (Unix.stat folder).Unix.st_perm in
  let refused =
    Fun.protect
      ~finally:(fun () -> Unix.chmod folder writable)
      (fun () ->
         Unix.chmod folder 0o555;
         Owner_registry.create_meta ~base_path (make_meta name))
  in
  (match refused with
   | Error (Owner_registry.Command_rejected (Keeper_owner_error.Store_fenced _)) -> ()
   | Error error ->
     fail ("refused for another reason: " ^ Owner_registry.command_error_to_string error)
   | Ok _ -> fail "created a Keeper over a meta that was not set aside");
  check string "the old bytes are still at the path" bytes (Fs_compat.load_file path);
  check (list string) "no copy is left behind" [] (set_aside_copies path);
  (* A write that had been tried would have failed too, and an Owner whose
     write failed refuses every later one until a restart. *)
  Owner_registry.create_meta ~base_path (make_meta name) |> check_created config name;
  check (list string) "the retry keeps the old bytes" [ bytes ] (set_aside_copies path)
;;

let suites =
  [ ( "inventory, projection and shutdown"
    , [ test_case
            "Owner shutdown linearizes and awaits child"
            `Quick
            test_owner_shutdown_linearizes_and_awaits_child
      ; test_case
            "Owner shutdown restore and transition are typed"
            `Quick
            test_owner_shutdown_restore_and_transition_are_typed
      ; test_case
            "root inventory loads and extends exactly once"
            `Quick
            test_root_inventory_loads_and_extends_exactly_once
      ; test_case
            "turn number survives an owner restart without commit"
            `Quick
            test_turn_number_survives_an_owner_restart_without_commit
      ; test_case
            "turn allocation types an absent keeper"
            `Quick
            test_turn_allocation_types_an_absent_keeper
      ; test_case
            "same-process recreate reopens purged operation store"
            `Quick
            test_same_process_recreate_reopens_purged_operation_store
      ; test_case
            "root inventory isolates invalid owner snapshots"
            `Quick
            test_root_inventory_isolates_invalid_owner_snapshots
      ; test_case
            "root inventory reads an undecodable meta as absent and boot re-materialises it"
            `Quick
            test_root_inventory_reads_undecodable_meta_as_absent_and_boot_rematerializes
      ; test_case
            "create keeps the bytes of an undecodable meta"
            `Quick
            test_create_keeps_the_bytes_of_an_undecodable_meta
      ; test_case
            "create writes nothing over a meta it cannot set aside"
            `Quick
            test_create_writes_nothing_over_a_meta_it_cannot_set_aside
      ; test_case
            "projection replacement preserves identity and root isolation"
            `Quick
            test_owner_projection_replacement_and_root_isolation
      ; test_case
            "projection concurrent writers preserve other keys"
            `Quick
            test_owner_projection_concurrent_writers_preserve_other_keys
      ; test_case
            "registry reads owner Atomic projection"
            `Quick
            test_registry_reads_owner_atomic_projection
      ; test_case
            "lifecycle reservation gates owner commands"
            `Quick
            test_lifecycle_reservation_remains_owner_admission_authority
      ; test_case
            "create authorizes before owner installation"
            `Quick
            test_create_waits_for_lifecycle_admission_before_installing_owner
      ] )
  ]
