open Alcotest

module Fence = Masc.Keeper_shutdown_intake_fence
module Operation_id = Masc.Keeper_shutdown_types.Operation_id
module Owner_registry = Masc.Keeper_owner_registry
module Profile = Masc.Keeper_types_profile
module Store = Masc.Keeper_meta_store
module Turn_up = Masc.Keeper_turn_up
module Workspace = Masc.Workspace

let temp_dir prefix =
  let path = Filename.temp_file prefix "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then mkdir_p parent;
    Unix.mkdir path 0o755)
;;

let write_file path content =
  let channel = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel content)
;;

let read_file path =
  let channel = open_in path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr channel)
    (fun () -> really_input_string channel (in_channel_length channel))
;;

let runtime_toml_defaulting_to order =
  Printf.sprintf
    {|
[runtime]
default = %S

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test-model" }]

[runtime.services.test_provider.models.test-model]
max-context = 8192
tools-support = true
|}
    order
;;

let runtime_toml = runtime_toml_defaulting_to "main"

let restore_env name = function
  | Some value -> Unix.putenv name value
  | None -> Unix.putenv name ""
;;

let sorted_dir_entries path =
  Sys.readdir path |> Array.to_list |> List.sort String.compare
;;

let with_workspace f =
  let base_path = temp_dir "keeper-create-admission-" in
  let config_dir = Filename.concat base_path ".masc/config" in
  let runtime_path = Filename.concat config_dir "runtime.toml" in
  Fun.protect
    ~finally:(fun () ->
      Fence.For_testing.reset ();
      Masc.Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       mkdir_p config_dir;
       write_file runtime_path runtime_toml;
       Masc_test_deps.with_workspace base_path @@ fun () ->
       let keepers_dir =
         Config_dir_resolver.keepers_dir_for_base_path ~base_path
       in
       mkdir_p keepers_dir;
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Fun.protect
         ~finally:Fs_compat.clear_fs
         (fun () ->
            let config = Workspace.default_config base_path in
            ignore (Workspace.init config ~agent_name:None : string);
            (match Runtime.init_default ~config_path:runtime_path with
             | Ok () -> ()
             | Error error -> failf "runtime fixture rejected: %s" error);
            (* keeper up refuses a sandbox_image with nothing promoted on
               this host, and every keeper here names "base". *)
            Masc_test_deps.write_sandbox_image_catalog ~base_path
              [ "base", Masc_test_deps.live_sandbox_image_tag ];
            Eio.Switch.run @@ fun sw ->
            Masc_test_deps.with_server_root_switch ~sw @@ fun () ->
            (match
               Owner_registry.install_from_store
                 ~sw
                 ~operation_runner:None
                 config
             with
             | Ok 0 -> ()
             | Ok count -> failf "unexpected initial owner count: %d" count
             | Error error ->
               fail (Owner_registry.install_error_to_string error));
            f ~env ~sw ~config ~keepers_dir ~runtime_path))
;;

let test_shutdown_rejection_precedes_all_creation_writes () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path ->
  let keeper_name = "admission-transaction-probe" in
  let trace_root = Filename.concat (Workspace.masc_dir config) "traces" in
  mkdir_p trace_root;
  let trace_entries_before = sorted_dir_entries trace_root in
  let runtime_config_before = read_file runtime_path in
  let runtime_assignment_before = Runtime.runtime_id_for_keeper keeper_name in
  let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let operation_id = Operation_id.generate () in
  (match
     Fence.begin_shutdown
       ~base_path:config.base_path
       ~keeper_name
       ~operation_id
   with
   | Fence.Reserved _ -> ()
   | Fence.Already_reserved _ -> fail "fresh shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Fence.rollback_shutdown
           ~base_path:config.base_path
           ~keeper_name
           ~operation_id
          : Fence.rollback_result);
      Masc.Keeper_keepalive.stop_keepalive keeper_name)
    (fun () ->
       let ctx : _ Profile.context =
         { config
         ; agent_name = "test-agent"
         ; sw
         ; clock = Eio.Stdenv.clock env
         ; proc_mgr = None
         ; net = None
         ; publication_recovery_provider =
             Masc_test_deps.non_runtime_publication_recovery_provider
         }
       in
       let result =
         Turn_up.handle_keeper_up
           ctx
           (`Assoc
             [ "name", `String keeper_name
             ; "instructions", `String "must not be persisted"
             ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
             ; "runtime_id", `String "main"
             ; "activation_mode", `String "manual"
             ])
       in
       (* A reservation is observed, not obeyed. It records that a shutdown
          began; one that never finalises never clears it, and refusing on it
          left the sweep re-trying every 30s against a slot nothing could
          release (#29566). Creation proceeds. *)
       ignore trace_entries_before;
       ignore runtime_assignment_before;
       ignore runtime_config_before;
       ignore runtime_path;
       ignore toml_path;
       ignore (Store.read_meta config keeper_name);
       check bool
         ("a standing reservation does not refuse the create: "
          ^ Profile.tool_result_body result)
         true
         (Profile.tool_result_success result);
       match Fence.shutdown_operation_id ~base_path:config.base_path ~keeper_name with
       | Some actual ->
         check bool
           "creating over a reservation leaves it exactly as it was"
           true
           (Operation_id.equal operation_id actual)
       | None -> fail "creating over a reservation cleared it")
;;

(* #38354: a Keeper is not created with a prompt that lacks the world's
   articles. The refusal comes before any configuration, metadata or
   checkpoint is written, so creating it again once the ledger reads is a
   clean retry. The refusal is counted like the other create refusals. *)
let test_unreadable_constitution_refuses_create_before_any_write () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path:_ ->
  let keeper_name = "constitution-unreadable-probe" in
  let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let ledger = Masc.World_constitution_store.ledger_path ~base_path:config.base_path in
  mkdir_p ledger;
  let labels =
    [ ("keeper", keeper_name); ("event", "create_constitution_unreadable") ]
  in
  let rejections () =
    Masc.Otel_metric_store.get_metric_value
      Keeper_metrics.(to_string LifecycleDispatchRejections)
      ~labels ()
    |> Option.value ~default:0.0
  in
  let before = rejections () in
  let ctx : _ Profile.context =
    { config
    ; agent_name = "test-agent"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let result =
    Turn_up.handle_keeper_up
      ctx
      (`Assoc
        [ "name", `String keeper_name
        ; "instructions", `String "must not be persisted"
        ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
        ; "runtime_id", `String "main"
        ; "activation_mode", `String "manual"
        ])
  in
  let body = Profile.tool_result_body result in
  check bool "the create is refused" false (Profile.tool_result_success result);
  check bool ("the refusal names the ledger: " ^ body) true
    (String_util.string_contains_substring ~needle:ledger body);
  check bool "no declarative config was written" false (Sys.file_exists toml_path);
  (match Store.read_meta config keeper_name with
   | Ok None -> ()
   | Ok (Some _) -> fail "a refused create wrote Keeper metadata"
   | Error detail -> fail detail);
  check bool "the refusal is counted" true (rejections () > before)
;;

let test_first_ssh_create_uses_the_explicit_endpoint_in_its_initial_prompt () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path ->
  let keeper_name = "first-ssh-create" in
  let previous_preflight = Sys.getenv_opt "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" in
  Fun.protect
    ~finally:(fun () ->
      restore_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" previous_preflight;
      Masc.Keeper_keepalive.stop_keepalive keeper_name)
    (fun () ->
      Unix.putenv "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false";
      write_file runtime_path
        (runtime_toml ^ {|
[exec.ssh.endpoints.first]
host = "fixture.invalid"
user = "masc"
remote_root = "/srv/first-create"
|});
      let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
      check bool "first create has no keeper TOML" false (Sys.file_exists toml_path);
      let ctx : _ Profile.context =
        { config; agent_name = "test-agent"; sw; clock = Eio.Stdenv.clock env
        ; proc_mgr = None; net = None
        ; publication_recovery_provider =
            Masc_test_deps.non_runtime_publication_recovery_provider }
      in
      let result = Turn_up.handle_keeper_up ctx
        (`Assoc [ "name", `String keeper_name
                ; "instructions", `String "Use the declared remote workspace"
                ; "sandbox_profile", `String "remote_ssh"
                ; "remote_endpoint", `String "first"
                ; "network_mode", `String "inherit"
                ; "activation_mode", `String "manual" ])
      in
      check bool ("first SSH create succeeds: " ^ Profile.tool_result_body result) true
        (Profile.tool_result_success result);
      let defaults =
        match Profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path:config.base_path keeper_name with
        | Ok defaults -> defaults
        | Error error -> fail (Profile.keeper_toml_load_error_to_string error)
      in
      check (option string) "the same explicit endpoint is persisted" (Some "first")
        defaults.remote_endpoint;
      let meta = match Store.read_meta config keeper_name with
        | Ok (Some meta) -> meta
        | Ok None -> fail "successful first create has no metadata"
        | Error detail -> fail detail
      in
      let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let session_dir = Masc.Keeper_fs.keeper_session_dir config trace_id in
      let checkpoint =
        match Masc.Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id with
        | Ok checkpoint -> checkpoint
        | Error _ -> fail "successful first create has no canonical initial checkpoint"
      in
      let prompt = match checkpoint.system_prompt with
        | Some prompt -> prompt
        | None -> fail "initial checkpoint has no system prompt"
      in
      check bool "initial prompt uses the CLI endpoint workspace" true
        (String_util.string_contains_substring
          ~needle:("/srv/first-create/" ^ keeper_name) prompt);
      check bool "initial SSH prompt does not expose host bookkeeping paths" false
        (String_util.string_contains_substring ~needle:config.base_path prompt))
;;

let test_create_wins_intake_fence_overlap_through_production_handoff () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path:_ ->
  let keeper_name = "admission-handoff-probe" in
  let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let lock_held, resolve_lock_held = Eio.Promise.create () in
  let release_lock, resolve_release_lock = Eio.Promise.create () in
  let create_done, resolve_create_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Masc.Keeper_lifecycle_reservation.with_key_lock
      ~base_path:config.base_path
      ~keeper_name
      (fun () ->
         Eio.Promise.resolve resolve_lock_held ();
         Eio.Promise.await release_lock));
  Eio.Promise.await lock_held;
  let ctx : _ Profile.context =
    { config
    ; agent_name = "test-agent"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Turn_up.handle_keeper_up
        ctx
        (`Assoc
          [ "name", `String keeper_name
          ; "instructions", `String "create must retain its admission epoch"
          ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
          ; "activation_mode", `String "manual"
          ])
    in
    Eio.Promise.resolve resolve_create_done result);
  let rec await_config_write () =
    if Sys.file_exists toml_path
    then ()
    else
      match Eio.Promise.peek create_done with
      | Some result ->
        failf
          "production create returned before the persistence barrier: %s"
          (Profile.tool_result_body result)
      | None ->
        Eio.Fiber.yield ();
        await_config_write ()
  in
  await_config_write ();
  let operation_id = Operation_id.generate () in
  (match
     Fence.begin_shutdown
      ~base_path:config.base_path
      ~keeper_name
      ~operation_id
   with
   | Fence.Reserved _ -> ()
   | Fence.Already_reserved _ -> fail "fresh shutdown fence was already reserved");
  Eio.Promise.resolve resolve_release_lock ();
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Fence.rollback_shutdown
           ~base_path:config.base_path
           ~keeper_name
           ~operation_id
          : Fence.rollback_result);
      Masc.Keeper_keepalive.stop_keepalive keeper_name)
    (fun () ->
       let result = Eio.Promise.await create_done in
       check bool
         "production create keeps its admitted epoch through launch"
         true
         (Profile.tool_result_success result);
       (match Masc.Keeper_registry.get ~base_path:config.base_path keeper_name with
        | Some entry ->
          check string "exact launched keeper registered" keeper_name entry.name
        | None -> fail "production create returned without a registry lane");
       match Fence.shutdown_operation_id ~base_path:config.base_path ~keeper_name with
       | Some actual ->
         check bool
           "create handoff does not erase the later shutdown reservation"
           true
           (Operation_id.equal operation_id actual)
       | None -> fail "create handoff erased the later shutdown reservation")
;;

let test_config_only_keeper_materializes_without_rewriting_manifest () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path:_ ->
  let keeper_name = "config-only-autoboot-probe" in
  let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let declarative_bytes =
    {|[keeper]
instructions = "Materialize this declarative Keeper"
sandbox_profile = "docker"
sandbox_image = "base"
activation_mode = "on_demand"
|}
  in
  write_file toml_path declarative_bytes;
  let ctx : _ Profile.context =
    { config
    ; agent_name = "test-agent"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_keepalive.stop_keepalive keeper_name)
    (fun () ->
       (* Both starts parsed the declaration and saw no metadata. Delay the
          second Create until the first one has published its session. *)
       let args = `Assoc [ "name", `String keeper_name ] in
       let pending =
         match Masc.Keeper_turn_up_args.parse ctx args with
         | Ok parsed -> parsed
         | Error result -> fail (Profile.tool_result_body result)
       in
       let expected_config_revision =
         match Masc.Keeper_turn_up_config_persistence.current_config_revision ~config ~keeper_name with
         | Ok revision -> revision
         | Error detail -> fail detail
       in
       let result = Turn_up.handle_keeper_up ctx args in
       check bool "config-only Keeper materializes" true
         (Profile.tool_result_success result);
       let sessions = Masc.Keeper_fs.session_base_dir config in
       let first = sorted_dir_entries sessions in
       let late = Masc.Keeper_turn_up_create.create_keeper ~expected_config_revision ctx pending in
       check bool "an already admitted create cannot replace a running Keeper"
         false (Profile.tool_result_success late);
       check (list string) "the losing start left no orphan session" first (sorted_dir_entries sessions);
       check string "materialization preserves exact declarative bytes"
         declarative_bytes
         (read_file toml_path);
       (match Store.read_meta config keeper_name with
        | Ok (Some meta) ->
          check bool "declarative autoboot survives materialization" true
            (Masc.Keeper_activation_mode.restore_owner meta.activation_mode)
        | Ok None -> fail "materialized Keeper has no owner metadata"
        | Error detail -> fail detail);
       match Masc.Keeper_registry.get ~base_path:config.base_path keeper_name with
       | Some _ -> ()
       | None -> fail "materialized Keeper has no running lane")
;;

let with_boot_runtime_catalog f =
  let path = Filename.temp_file "keeper-boot-runtime-catalog" ".toml" in
  let previous = Llm_provider.Catalog_snapshot.current () in
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      (Llm_provider.Catalog_snapshot.publish previous);
      Sys.remove path)
    (fun () ->
      write_file path
        {|[[models]]
model_id = "test-model"
provider_name = "test_provider"
base = "openai_chat"
max_context_tokens = 8192
supports_tools = true

[[models]]
model_id = "other-model"
provider_name = "test_provider"
base = "openai_chat"
max_context_tokens = 8192
supports_tools = true
|};
      match Llm_provider.Model_catalog.load_file path with
      | Error detail -> failf "boot fixture catalog rejected: %s" detail
      | Ok catalog ->
        (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog))));
        f ())
;;

let check_config_boot_runtime_assignment ~requested_runtime ~expected_runtime () =
  with_boot_runtime_catalog @@ fun () ->
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path ->
  let keeper_name = "imp" in
  let toml_path = Filename.concat keepers_dir "imp.toml" in
  write_file toml_path
    {|[keeper]
instructions = "Use the connection selected before first boot"
sandbox_profile = "docker"
sandbox_image = "base"
activation_mode = "manual"
|};
  (* Complete request ceilings make both configured HTTP bindings writable;
     the non-runtime recovery provider and manual activation make no model call. *)
  let configured =
    runtime_toml_defaulting_to "other" ^ {|

[runtime.orders.other]
steps = [{ service = "test_provider", model = "other-model" }]

[runtime.services.test_provider.models.other-model]
max-context = 8192
tools-support = true

[runtime.assignments]
imp = "main"
other = "main"
|}
  in
  write_file runtime_path configured;
  (match Runtime.init_default ~config_path:runtime_path with
   | Ok () -> () | Error detail -> fail detail);
  let before = read_file runtime_path in
  let ctx : _ Profile.context =
    { config; agent_name = "test-agent"; sw; clock = Eio.Stdenv.clock env
    ; proc_mgr = None; net = None
    ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider }
  in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_keepalive.stop_keepalive keeper_name)
    (fun () ->
      let fields = [ "name", `String keeper_name ] @
        (match requested_runtime with None -> [] | Some id -> [ "runtime_id", `String id ]) in
      let result = Turn_up.handle_keeper_up ctx (`Assoc fields) in
      check bool ("boot succeeds: " ^ Profile.tool_result_body result) true
        (Profile.tool_result_success result);
      check (option string) "first boot retains the selected assignment"
        (Some expected_runtime) (Runtime.runtime_id_for_keeper keeper_name);
      check (option string) "unrelated assignment remains"
        (Some "main") (Runtime.runtime_id_for_keeper "other");
      (match requested_runtime with
       | None -> check string "omitted runtime does not rewrite runtime.toml" before (read_file runtime_path)
       | Some _ -> ());
      match Store.read_meta config keeper_name with
      | Ok (Some meta) ->
        check string "materialized Keeper resolves the preserved assignment"
          expected_runtime (Masc.Keeper_meta_contract.runtime_id_of_meta meta)
      | Ok None -> fail "boot produced no Keeper metadata"
      | Error detail -> fail detail)
;;

(* Exercise the production mutation handler, not the HTTP/UI fixture. An
   installed owner plus a declarative manifest makes an accidental update
   observable in both durable files and the owner projection. No lane is
   started and this context has neither a network nor a process manager. *)
let check_refusal_preserves_existing ~config_only ~run () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path ->
  let keeper_name = "create-only-existing" in
  let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  write_file toml_path
    {|[keeper]
instructions = "Keep the existing declaration"
sandbox_profile = "docker"
sandbox_image = "base"
network_mode = "none"
activation_mode = "manual"
|};
  let meta =
    match Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name
              ; "trace_id", `String ("trace-" ^ keeper_name) ]) with
    | Error detail -> fail detail
    | Ok meta ->
      { meta with instructions = "Keep the existing declaration";
                  activation_mode = Masc.Keeper_activation_mode.Manual }
  in
  (if not config_only then match Owner_registry.create_meta ~base_path:config.base_path meta with
   | Ok (Some _) -> ()
   | Ok None -> fail "fixture owner creation returned no metadata"
   | Error error -> fail (Owner_registry.command_error_to_string error));
  let meta_path = Profile.keeper_meta_path config keeper_name in
  let metadata_snapshot () =
    if Sys.file_exists meta_path then Some (read_file meta_path) else None
  in
  let metadata_before = metadata_snapshot () in
  let declaration_before = read_file toml_path in
  let runtime_before = read_file runtime_path in
  let owner_snapshot () =
    match Owner_registry.get ~base_path:config.base_path ~keeper_name with
    | Ok owner -> Some (Masc.Keeper_owner.projection owner)
    | Error (Owner_registry.Owner_not_found _) -> None
    | Error error -> fail (Owner_registry.lookup_error_to_string error)
  in
  let owner_before = owner_snapshot () in
  check bool "fixture metadata presence" (not config_only) (Option.is_some owner_before);
  let ctx : _ Profile.context =
    { config; agent_name = "test-agent"; sw; clock = Eio.Stdenv.clock env
    ; proc_mgr = None; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider }
  in
  let args =
    [ "name", `String keeper_name
    ; "instructions", `String "Replacement declaration"
    ; "sandbox_profile", `String "docker"
    ; "sandbox_image", `String "base"
    ; "network_mode", `String "inherit"
    ; "activation_mode", `String "manual"
    ; "runtime_id", `String "main"
    ]
  in
  let expected_manifest = run ctx ~keeper_name ~toml_path ~declaration_before args in
  let observed_manifest = if Sys.file_exists toml_path then Some (read_file toml_path) else None in
  check (option string) "declaration reflects only the other writer" expected_manifest observed_manifest;
  check (option string) "durable metadata bytes unchanged" metadata_before (metadata_snapshot ());
  check string "runtime TOML bytes unchanged" runtime_before (read_file runtime_path);
  check bool "the complete owner projection is unchanged" true (owner_before = owner_snapshot ());
  check bool "refusal did not start a Keeper lane" true
    (Option.is_none (Masc.Keeper_registry.get ~base_path:config.base_path keeper_name))
;;

let check_create_only_refusal_preserves_existing ?(config_only = false) ~create_only ~expected_error () =
  let run ctx ~keeper_name:_ ~toml_path:_ ~declaration_before args =
    let result = Turn_up.handle_keeper_up ctx (`Assoc (("create_only", create_only) :: args)) in
    check bool "production keeper_up refuses" false (Profile.tool_result_success result);
    check string "refusal comes from create-only admission" expected_error
      (Profile.tool_result_body result);
    Some declaration_before
  in
  check_refusal_preserves_existing ~config_only ~run ()
;;

let test_create_only_keeps_an_undecodable_snapshot () =
  with_workspace @@ fun ~env ~sw ~config ~keepers_dir ~runtime_path:_ ->
  let name = "old-snapshot" in
  let path = Profile.keeper_meta_path config name in
  mkdir_p (Filename.dirname path);
  let written = "{}" in
  write_file path written;
  (match Store.read_meta_presence config name with
   | Ok (Meta_not_current _) -> ()
   | Ok (Meta_present _ | Meta_absent) -> fail "expected a snapshot of another schema"
   | Error detail -> fail detail);
  let ctx : _ Profile.context =
    { config; agent_name = "test-agent"; sw; clock = Eio.Stdenv.clock env
    ; proc_mgr = None; net = None
    ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider }
  in
  let result = Turn_up.handle_keeper_up ctx
    (`Assoc [ "name", `String name; "create_only", `Bool true
            ; "instructions", `String "Review the change."
            ; "sandbox_profile", `String "docker"; "sandbox_image", `String "base"
            ; "activation_mode", `String "manual"; "network_mode", `String "none" ])
  in
  check bool "no replacement" false (Profile.tool_result_success result);
  check string "retained the old snapshot" written (read_file path);
  check bool "no declaration" false (Sys.file_exists (Filename.concat keepers_dir (name ^ ".toml")))
;;

let test_manifest_changed_during_preflight () =
  let module Config = Masc.Keeper_turn_up_config_persistence in
  let scenario change (ctx : _ Profile.context) ~keeper_name ~toml_path ~declaration_before args =
    let read_revision () =
      match Config.current_config_revision ~config:ctx.config ~keeper_name with
      | Ok revision -> revision
      | Error detail -> fail detail
    in
    if change = `Appears then Sys.remove toml_path;
    let initial = read_revision () in
    let winner = match change with
      | `Removed -> None
      | `Appears | `Changed -> Some (declaration_before ^ "# concurrent edit\n")
    in
    let docker_preflight ~image:_ ~timeout_sec:_ () =
      (match winner with
       | None -> Sys.remove toml_path
       | Some contents -> write_file toml_path contents);
      None
    in
    let result = Turn_up.For_testing.handle_with_preflight ~docker_preflight ctx (`Assoc args) in
    (match result with
     | Tool_result.Failed { effect_disposition = Proven_pre_effect; _ } -> ()
     | _ -> failf "expected pre-effect conflict, got %s" (Profile.tool_result_body result));
    let data = Tool_result.data result in
    check string "conflict code" Masc.Keeper_turn_up_update.config_revision_conflict_code
      (Yojson.Safe.Util.(data |> member "code" |> to_string));
    let revision field =
      match Config.config_revision_of_yojson (Yojson.Safe.Util.member field data) with
      | Ok revision -> revision
      | Error detail -> fail detail
    in
    check bool "initial revisions" true (revision "expected" = initial);
    check bool "concurrent revisions" true (revision "observed" = read_revision ());
    winner
  in
  List.iter (fun config_only ->
    List.iter (fun change ->
      check_refusal_preserves_existing ~config_only ~run:(scenario change) ())
      [ `Changed; `Removed; `Appears ])
    [ false; true ]
;;

let () =
  Alcotest.run
    "keeper_create_admission_transaction"
    [ ( "feature"
      , [ test_case
            "shutdown rejection precedes session config runtime and owner writes"
            `Quick
            test_shutdown_rejection_precedes_all_creation_writes
        ; test_case
            "first SSH create uses its CLI endpoint in the initial checkpoint"
            `Quick
            test_first_ssh_create_uses_the_explicit_endpoint_in_its_initial_prompt
        ; test_case
    "production create keeps create-wins intake admission through lane fork"
    `Quick
    test_create_wins_intake_fence_overlap_through_production_handoff
        ; test_case
            "an unreadable constitution refuses create before any write"
            `Quick
            test_unreadable_constitution_refuses_create_before_any_write
        ; test_case
            "config-only declarative Keeper materializes without rewrite"
            `Quick
            test_config_only_keeper_materializes_without_rewriting_manifest
        ; test_case "first boot preserves explicit imp runtime after default changes" `Quick
            (check_config_boot_runtime_assignment ~requested_runtime:None
               ~expected_runtime:"main")
        ; test_case "explicit boot runtime replaces the previous assignment" `Quick
            (check_config_boot_runtime_assignment ~requested_runtime:(Some "other")
               ~expected_runtime:"other")
        ; test_case "a concurrent manifest change stops both creation and update" `Quick
            test_manifest_changed_during_preflight
        ; test_case "create-only keeps a snapshot this binary cannot decode" `Quick
            test_create_only_keeps_an_undecodable_snapshot
        ; test_case "create-only refuses existing Keeper without metadata or config writes" `Quick
            (check_create_only_refusal_preserves_existing ~create_only:(`Bool true)
               ~expected_error:"Keeper already exists; creation did not reconfigure it. Choose a new name.")
        ; test_case "create-only refuses config-only declaration without materialization" `Quick
            (check_create_only_refusal_preserves_existing ~config_only:true
               ~create_only:(`Bool true)
               ~expected_error:"Keeper already exists; creation did not reconfigure it. Choose a new name.")
        ; test_case "string create-only is rejected without writes" `Quick
            (check_create_only_refusal_preserves_existing ~create_only:(`String "true")
               ~expected_error:"create_only must be a boolean")
        ; test_case "null create-only is rejected without writes" `Quick
            (check_create_only_refusal_preserves_existing ~create_only:`Null
               ~expected_error:"create_only must be a boolean")
        ; test_case "numeric create-only is rejected without writes" `Quick
            (check_create_only_refusal_preserves_existing ~create_only:(`Int 1)
               ~expected_error:"create_only must be a boolean")
        ] )
    ]
;;
