include Test_exact_output_catalog_precedence_fixture

let with_saved_model_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous)
    f
;;

let test_offline_runtime_save_converges_by_write_stage () =
  with_saved_model_catalog @@ fun () ->
  with_temp_dir "exact-output-offline-capabilities" @@ fun root ->
  (* Offline means no published exact registry, not an uncatalogued model.
     Install the capability row for the synthetic runtime used by the save
     fixture, leaving its registry and durability assertions unchanged. *)
  let catalog_path = Filename.concat root "models.toml" in
  write_file catalog_path replacement_catalog;
  (match Llm_provider.Model_catalog.load_file catalog_path with
   | Error detail -> Alcotest.failf "offline capability fixture failed: %s" detail
   | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None))));
  Test_exact_output_catalog_precedence_fixture
    .test_offline_runtime_save_converges_by_write_stage ()
;;

let require_lane_slots label ~lane_id ~expected registry =
  match Registry.resolve_lane registry ~lane_id with
  | Error error ->
    Alcotest.failf
      "%s: %s"
      label
      (Registry.lane_resolution_error_to_string error)
  | Ok resolved -> Alcotest.(check (list string)) label expected (Registry.slot_ids resolved)
;;

(* Every server-state fixture uses a separate workspace. Release both
   process-wide Board bindings before the fixture removes that workspace. *)
let with_server_state_dir prefix f =
  with_temp_dir prefix (fun dir ->
    let unbind () =
      Masc_board_handlers.Board.reset_global_for_test ();
      Masc_board_handlers.Board_dispatch.reset_for_test ()
    in
    unbind ();
    Fun.protect ~finally:unbind (fun () -> f dir))
;;

let test_full_replacement_precedence ~clock ~mono_clock ~net ~proc_mgr ~fs () =
  with_server_state_dir "exact-output-catalog-precedence" @@ fun root ->
  let base_path = Filename.concat root "workspace" in
  let config_root = Filename.concat (Filename.concat base_path ".masc") "config" in
  mkdir_p config_root;
  List.iter
    (fun name -> mkdir_p (Filename.concat config_root name))
    [ "keepers"; "prompts" ];
  let deployment_path = Filename.concat config_root "deployment-models.toml" in
  let replacement_path = Filename.concat root "replacement-models.toml" in
  let runtime_path = Filename.concat config_root "runtime.toml" in
  write_file deployment_path deployment_catalog;
  write_file replacement_path replacement_catalog;

  let deployment_snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = deployment_path; contents = deployment_catalog })
  in
  require_admitted deployment_snapshot deployment_target;
  let replacement_snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = replacement_path; contents = replacement_catalog })
  in
  require_admitted replacement_snapshot replacement_target;
  require_not_admitted replacement_snapshot deployment_target;

  Unix.putenv "AGENT_CORE_MODEL_CATALOG" replacement_path;
  let create_server_state () =
    Eio.Switch.run @@ fun sw ->
    ignore
      (Server_runtime_bootstrap.create_server_state
         ~sw
         ~base_path
         ~clock
         ~mono_clock
         ~net
         ~proc_mgr
         ~fs
         ());
    (match Runtime.init_default ~config_path:runtime_path with
     | Ok () -> ()
     | Error detail -> Alcotest.failf "runtime initialization failed: %s" detail);
    Server_runtime_bootstrap.For_testing.configure_exact_output_registry
      ~config_root
      ()
  in
  let require_bootstrap_rejected label target_id =
    write_file runtime_path (runtime_toml target_id);
    let rejected =
      try
        create_server_state ();
        false
      with
      | Env_config_core.Config_error _ -> true
    in
    Alcotest.(check bool) label true rejected;
    require_registry_unpublished label
  in
  require_registry_unpublished "fresh process";
  let require_missing_mandatory_lane_rejected ~lane_id content =
    write_file runtime_path content;
    let message =
      try
        create_server_state ();
        Alcotest.failf "missing mandatory exact lane %s must reject startup" lane_id
      with
      | Env_config_core.Config_error message -> message
    in
    Alcotest.(check bool)
      ("missing lane error names " ^ lane_id)
      true
      (String_util.contains_substring message lane_id);
    Alcotest.(check bool)
      "missing lane error names the TOML table to add"
      true
      (String_util.contains_substring
         message
         ("[runtime.exact_output_lanes." ^ lane_id ^ "]"));
    require_registry_unpublished ("missing mandatory exact lane " ^ lane_id)
  in
  require_missing_mandatory_lane_rejected
    ~lane_id:"hitl_auto_judge"
    (runtime_toml ~include_hitl_auto_judge:false replacement_target);
  require_missing_mandatory_lane_rejected
    ~lane_id:"board_attention_exact"
    (runtime_toml ~include_board_attention:false replacement_target);
  require_bootstrap_rejected "deployment target is suppressed" deployment_target;

  write_file runtime_path (runtime_toml replacement_target);
  create_server_state ();
  match Registry.current () with
  | Error _ -> Alcotest.fail "replacement-only target must publish the registry"
  | Ok registry ->
    let lanes =
      match Runtime_toml.parse_file runtime_path with
      | Ok (config : Runtime_schema.config) -> config.exact_output_lane_decls
      | Error errors ->
        Alcotest.failf
          "replacement runtime failed to parse for exact lanes: %d error(s)"
          (List.length errors)
    in
    let require_slots label registry =
      match Registry.resolve_lane registry ~lane_id:"librarian_exact" with
      | Error error ->
        Alcotest.failf
          "%s: %s"
          label
          (Registry.lane_resolution_error_to_string error)
      | Ok resolved ->
        Alcotest.(check (list string)) label [ replacement_target ] (Registry.slot_ids resolved)
    in
    require_slots "replacement-only lane" registry;
    let stable_registry_snapshot = registry in
    let prepared =
      match Registry.prepare_replacement ~runtime_observations:[]
              ~lanes
              ~excused_lane_ids:[]
              ~load_resolver_snapshot:(fun () -> Ok replacement_snapshot)
      with
      | Ok prepared -> prepared
      | Error error ->
        Alcotest.failf
          "same-lane preparation failed: %s"
          (Registry.publication_error_to_string error)
    in
    (match Registry.current () with
     | Ok current ->
       Alcotest.(check bool)
         "pure preparation does not fence current"
         true
         (current == stable_registry_snapshot)
     | Error error ->
       Alcotest.failf
         "pure preparation fenced current: %s"
         (Registry.publication_error_to_string error));
    let reservation =
      match Registry.reserve_replacement prepared with
      | Ok reservation -> reservation
      | Error error ->
        Alcotest.failf
          "same-lane reservation failed: %s"
          (Registry.publication_error_to_string error)
    in
    Registry.current () |> require_publication_busy "published registry read fence";
    let concurrently_prepared =
      match Registry.prepare_replacement ~runtime_observations:[]
              ~lanes
              ~excused_lane_ids:[]
              ~load_resolver_snapshot:(fun () -> Ok replacement_snapshot)
      with
      | Ok prepared -> prepared
      | Error error ->
        Alcotest.failf
          "pure preparation failed behind a publication fence: %s"
          (Registry.publication_error_to_string error)
    in
    Registry.reserve_replacement concurrently_prepared
    |> require_publication_busy "published second reservation";
    Registry.publish ~lanes replacement_snapshot
    |> require_publication_busy "published direct write fence";
    (match Registry.finish_replacement reservation with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf
         "same-lane reservation did not finish: %s"
         (Registry.reservation_error_to_string error));
    let after_noop =
      match Registry.current () with
      | Ok registry -> registry
      | Error error ->
        Alcotest.failf
          "same-lane finish did not republish: %s"
          (Registry.publication_error_to_string error)
    in
    (* A replacement is admitted against the snapshot the commit built, so
       finishing one publishes a new generation even when the lanes read the
       same: a binding field the lanes do not name may have changed. *)
    Alcotest.(check bool)
      "same-lane finish publishes the rebuilt candidate"
      true
      (not (after_noop == stable_registry_snapshot));
    require_slots "same-lane finish preserves slots" after_noop;
    let stable_registry_snapshot = after_noop in
    let successor_prepared =
      match Registry.prepare_replacement ~runtime_observations:[]
              ~lanes
              ~excused_lane_ids:[]
              ~load_resolver_snapshot:(fun () -> Ok replacement_snapshot)
      with
      | Ok prepared -> prepared
      | Error error ->
        Alcotest.failf
          "successor preparation failed: %s"
          (Registry.publication_error_to_string error)
    in
    let successor =
      match Registry.reserve_replacement successor_prepared with
      | Ok reservation -> reservation
      | Error error ->
        Alcotest.failf
          "successor reservation failed: %s"
          (Registry.publication_error_to_string error)
    in
    Registry.finish_replacement reservation
    |> require_reservation_inactive "stale finish";
    Registry.current () |> require_publication_busy "stale finish successor fence";
    Registry.abort_replacement reservation
    |> require_reservation_inactive "stale abort";
    Registry.current () |> require_publication_busy "stale abort successor fence";
    (match Registry.abort_replacement successor with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf
         "successor reservation did not abort: %s"
         (Registry.reservation_error_to_string error));
    let after_stale_tokens =
      match Registry.current () with
      | Ok registry -> registry
      | Error error ->
        Alcotest.failf
          "successor abort did not restore the published registry: %s"
          (Registry.publication_error_to_string error)
    in
    Alcotest.(check bool)
      "stale tokens preserve registry generation"
      true
      (after_stale_tokens == stable_registry_snapshot);
    require_slots "stale tokens preserve slots" after_stale_tokens;
    let stable_file = Fs_compat.load_file runtime_path in
    let stable_runtime = Runtime.get_default_runtime_id () in
    let failed_path = Filename.concat root "published-runtime-target-directory" in
    Unix.mkdir failed_path 0o755;
    (match
       Runtime.save_config_text
         ~runtime_config_path:failed_path
         failed_runtime_toml
     with
     | Error _ -> ()
     | Ok _receipt -> Alcotest.fail "published runtime save unexpectedly replaced a directory");
    let after_failed_save =
      match Registry.current () with
      | Ok registry -> registry
      | Error error ->
        Alcotest.failf
          "failed published save left registry unavailable: %s"
          (Registry.publication_error_to_string error)
    in
    Alcotest.(check string)
      "failed published save preserves source file"
      stable_file
      (Fs_compat.load_file runtime_path);
    Alcotest.(check bool)
      "failed published save preserves target directory"
      true
      (Sys.is_directory failed_path);
    Alcotest.(check string)
      "failed published save preserves runtime cache"
      stable_runtime
      (Runtime.get_default_runtime_id ());
    Alcotest.(check bool)
      "failed published save preserves registry generation"
      true
      (after_failed_save == stable_registry_snapshot);
    require_slots "failed published save preserves slots" after_failed_save;
    let stale_prepared =
      match Registry.prepare_replacement ~runtime_observations:[]
              ~lanes
              ~excused_lane_ids:[]
              ~load_resolver_snapshot:(fun () -> Ok replacement_snapshot)
      with
      | Ok prepared -> prepared
      | Error error ->
        Alcotest.failf
          "stale-candidate preparation failed: %s"
          (Registry.publication_error_to_string error)
    in
    let (_ : Registry.t) =
      match Registry.publish ~lanes replacement_snapshot with
      | Ok registry -> registry
      | Error error ->
        Alcotest.failf
          "concurrent publication fixture failed: %s"
          (Registry.publication_error_to_string error)
    in
    Registry.reserve_replacement stale_prepared
    |> require_replacement_base_changed
         "stale prepared candidate";
    let successor_prepared =
      match Registry.prepare_replacement ~runtime_observations:[]
              ~lanes
              ~excused_lane_ids:[]
              ~load_resolver_snapshot:(fun () -> Ok replacement_snapshot)
      with
      | Ok prepared -> prepared
      | Error error ->
        Alcotest.failf
          "post-CAS successor preparation failed: %s"
          (Registry.publication_error_to_string error)
    in
    let successor =
      match Registry.reserve_replacement successor_prepared with
      | Ok reservation -> reservation
      | Error error ->
        Alcotest.failf
          "post-CAS successor reservation failed: %s"
          (Registry.publication_error_to_string error)
    in
    Registry.reserve_replacement stale_prepared
    |> require_publication_busy "stale candidate cannot cross successor fence";
    Registry.current ()
    |> require_publication_busy "stale candidate preserves successor fence";
    (match Registry.abort_replacement successor with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf
         "post-CAS successor abort failed: %s"
         (Registry.reservation_error_to_string error))
;;

let test_registry_preserves_admitted_slots_without_resolving_credentials () =
  let contents =
    [ catalog_toml
        ~requires_api_key:true
        ~provider_id:"credential-missing-provider"
        ~model_id:"credential-missing-model"
        ~target_id:"credential-missing"
    ()
    ; catalog_toml
        ~requires_api_key:true
        ~provider_id:"credential-available-provider"
        ~model_id:"credential-available-model"
        ~target_id:"credential-available"
    ()
    ; catalog_toml
        ~requires_api_key:true
        ~provider_id:"credential-invalid-provider"
        ~model_id:"credential-invalid-model"
        ~target_id:"credential-invalid"
    ()
    ; catalog_toml
        ~requires_api_key:true
        ~provider_id:"credential-read-failed-provider"
        ~model_id:"credential-read-failed-model"
        ~target_id:"credential-read-failed"
    ()
    ]
    |> String.concat "\n"
  in
  let snapshot =
    load_snapshot
      (Exact_output.Full_replacement
         { source = "registry credential outcomes"; contents })
  in
  let credential_constrained =
    [ "credential-missing"; "credential-invalid"; "credential-read-failed" ]
  in
  let lanes : Runtime_schema.exact_output_lane_decl list =
    [ { owner = Runtime_schema.Builtin Standalone_lane.Librarian
      ; enabled = true
      ; steps = Own []
      ; slot_ids =
          [ "credential-missing"
          ; "credential-available"
          ; "credential-invalid"
          ; "credential-read-failed"
          ]
      ; max_output_tokens = Some 4_096; thinking = None
      }
    ; { owner = Runtime_schema.Builtin Standalone_lane.Board_attention
      ; enabled = true
      ; steps = Own []
      ; slot_ids = credential_constrained
      ; max_output_tokens = Some 4_096; thinking = None
      }
    ]
  in
  let registry =
    match Registry.publish ~lanes snapshot with
    | Ok registry -> registry
    | Error error ->
      Alcotest.failf
        "credential outcomes must not block publication: %s"
        (Registry.publication_error_to_string error)
  in
  require_lane_slots
    "MASC preserves every admitted mixed-credential slot"
    ~lane_id:"librarian_exact"
    ~expected:
      [ "credential-missing"
      ; "credential-available"
      ; "credential-invalid"
      ; "credential-read-failed"
      ]
    registry;
  require_lane_slots
    "MASC does not pre-resolve credential-constrained slots"
    ~lane_id:"board_attention_exact"
    ~expected:credential_constrained
    registry
;;

let with_configured_verifier_cli f =
  let saved = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "verifier-cli-runtime-" ".toml" in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved; Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun out -> output_string out {|[providers.official]
protocol = "claude-code"
command = "fixture-not-executed"
[models.verifier]
api-name = "verifier-fixture"
max-context = 400000
tools-support = true
[official.verifier]
[runtime]
default = "official.verifier"
|});
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    f ())
;;

let test_lane_activity_publication_preserves_acquired_work () =
  with_configured_verifier_cli @@ fun () ->
  let snapshot = load_control_snapshot (Exact_output.Full_replacement
      {source="activity";contents=replacement_catalog}) in
  let lane : Runtime_schema.exact_output_lane_decl =
    {owner = Runtime_schema.Builtin Standalone_lane.Verifier;enabled=true;steps=Own [];
     slot_ids=[replacement_target; "official.verifier"];max_output_tokens=None;thinking=None} in
  let unwrap = function Ok value -> value
    | Error error -> Alcotest.fail (Registry.publication_error_to_string error) in
  let original = unwrap (Registry.publish ~lanes:[lane] snapshot) in
  let accepted = match Runtime.verifier_exact_lane_slots () with
    | Ok slots -> slots | Error error -> Alcotest.fail error in
  let off = {lane with enabled=false} in
  let replace value =
    let prepared = unwrap (Registry.prepare_replacement ~runtime_observations:[]
      ~lanes:[value] ~excused_lane_ids:[] ~load_resolver_snapshot:(fun () -> Ok snapshot)) in
    ignore (unwrap (Registry.transact_replacement prepared
      ~apply_write:(fun () ->
        Alcotest.(check bool) "new acquisitions stay fenced during the write" true
          (Result.is_error (Runtime.verifier_exact_lane_slots ()));
        List.iter (fun (runtime_id, candidate_kind) ->
          if candidate_kind = Types_core.Cli_slot then
            Alcotest.(check bool) "accepted CLI candidate survives the write fence" true
              (Result.is_ok (Runtime.verifier_exact_slot_admission ~candidate_kind ~runtime_id))) accepted;
        Registry.Committed ()))) in
  replace off;
  let current = unwrap (Registry.current ()) in
  (match Registry.resolve_lane current ~lane_id:(Runtime_schema.exact_lane_key lane.owner) with
   | Error (Registry.Exact_lane_off _) -> ()
   | Error error -> Alcotest.fail (Registry.lane_resolution_error_to_string error)
   | Ok _ -> Alcotest.fail "disabled lane accepted new work");
  Alcotest.(check bool) "implicit verifier refuses a new review" true
    (Result.is_error (Runtime.verifier_exact_lane_slots ()));
  Alcotest.(check bool) "accepted review had a CLI candidate" true (List.mem ("official.verifier", Types_core.Cli_slot) accepted);
  Alcotest.(check bool) "accepted CLI candidate retains its execution constraint" true
    (Result.is_ok (Runtime.verifier_exact_slot_admission ~candidate_kind:Types_core.Cli_slot ~runtime_id:"official.verifier"));
  require_lane_slots "previous acquired snapshot remains usable" ~lane_id:(Runtime_schema.exact_lane_key lane.owner)
    ~expected:lane.slot_ids original;
  Alcotest.(check bool) "all configured candidates remain stored" true
    (Registry.declared_lane current ~lane_id:(Runtime_schema.exact_lane_key lane.owner) = Some off);
  replace {off with slot_ids=[replacement_target]};
  let runtime_id, candidate_kind = List.find (fun (id, _) -> id = "official.verifier") accepted in
  Alcotest.(check bool) "accepted CLI kind survives completed declaration replacement" true
    (candidate_kind = Types_core.Cli_slot &&
     Result.is_ok (Runtime.verifier_exact_slot_admission ~candidate_kind ~runtime_id));
  replace lane;
  require_lane_slots "enable restores candidates in order" ~lane_id:(Runtime_schema.exact_lane_key lane.owner)
    ~expected:lane.slot_ids (unwrap (Registry.current ()));
  let required = unwrap (Registry.publish ~required_lane_ids:[(Runtime_schema.exact_lane_key lane.owner)] ~lanes:[lane] snapshot) in
  (match Registry.prepare_replacement ~runtime_observations:[] ~lanes:[off]
    ~excused_lane_ids:[(Runtime_schema.exact_lane_key lane.owner)] ~load_resolver_snapshot:(fun () -> Ok snapshot) with
   | Error (Registry.Required_lane_disabled _) -> ()
   | Error error -> Alcotest.fail (Registry.publication_error_to_string error)
   | Ok _ -> Alcotest.fail "required lane was disabled, even through an excuse");
  Alcotest.(check bool) "refused replacement leaves registry intact" true
    (unwrap (Registry.current ()) == required)
;;

let test_cli_slots_survive_resolution_and_keep_a_lane_alive () =
  with_configured_verifier_cli @@ fun () ->
  let snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = "cli-slot-carry"; contents = replacement_catalog })
  in
  let cli = [ "official.verifier" ] in
  (match Registry.publish
     ~lanes:[{owner = Runtime_schema.Builtin Standalone_lane.Librarian;enabled = true; steps = Own []; slot_ids=[replacement_target; replacement_target];max_output_tokens=Some 4_096; thinking = None}]
     snapshot with
   | Error (Registry.Duplicate_lane_slot {slot_id; _}) ->
     Alcotest.(check string) "an id is written once in the one list" replacement_target slot_id
   | Error error -> Alcotest.fail (Registry.publication_error_to_string error)
   | Ok _ -> Alcotest.fail "a duplicate slot was admitted");
  (match
     Registry.publish
       ~lanes:[ { owner = Runtime_schema.Builtin Standalone_lane.Librarian; enabled = true; steps = Own []; slot_ids = replacement_target :: cli; max_output_tokens = Some 4_096; thinking = None } ]
       snapshot
   with
   | Error error ->
     Alcotest.failf
       "cli-suffixed lane must publish: %s"
       (Registry.publication_error_to_string error)
   | Ok registry ->
     (match Registry.resolve_lane registry ~lane_id:"librarian_exact" with
      | Ok resolved ->
        Alcotest.(check (list string))
          "catalog slots admit unchanged"
          [ replacement_target ]
          (Registry.http_slot_ids resolved);
        Alcotest.(check (list string))
          "an official client stays a CLI slot, in declared order"
          (replacement_target :: cli)
          (Registry.slot_ids resolved)
      | Error error ->
        Alcotest.failf
          "cli-suffixed lane must resolve: %s"
          (Registry.lane_resolution_error_to_string error)));
  (match Registry.publish
      ~required_lane_ids:[ "verifier_exact" ]
      ~lanes:[ { owner = Runtime_schema.Builtin Standalone_lane.Verifier; enabled = true; steps = Own []; slot_ids = cli; max_output_tokens = None; thinking = None } ]
      snapshot with
   | Error error -> Alcotest.failf "CLI-only required lane must publish: %s"
       (Registry.publication_error_to_string error)
   | Ok registry ->
     (match Registry.resolve_lane registry ~lane_id:"verifier_exact" with
      | Ok ({ slots = Registry.Cli _ :: _ } as resolved) ->
        Alcotest.(check (list string)) "required CLI runtime" cli (Registry.slot_ids resolved)
      | _ -> Alcotest.fail "required CLI-only lane must resolve"));
  (match Registry.publish
      ~required_lane_ids:[ "verifier_exact" ]
      ~lanes:[ { owner = Runtime_schema.Builtin Standalone_lane.Verifier; enabled = true; steps = Own []; slot_ids = cli; max_output_tokens = None; thinking = None } ]
      snapshot with
   | Error error -> Alcotest.fail (Registry.publication_error_to_string error)
   | Ok _ ->
     (match Runtime.verifier_exact_lane_slots () with
      | Ok slots -> Alcotest.(check (list string))
          "completion authority retains configured official clients" cli (List.map fst slots)
      | Error detail -> Alcotest.fail detail);
     (* Carrying the id and being able to judge with it are different answers,
        and the server reports exact_output_authority_available from the
        readiness one. with_configured_verifier_cli materializes this official
        client, so here readiness has to accept it... *)
     (match Runtime.verifier_exact_lane_readiness () with
      | Ok [] -> ()
      | Ok (_ :: _) ->
        Alcotest.fail "readiness rejected a cli slot the runtime table admits"
      | Error detail ->
        Alcotest.failf "readiness refused a configured official client: %s" detail));
  (* ...and not a slot that names nothing in the runtime table: it is no
     official client, so publication reads it as a catalog target, finds
     none, and drops it; the lane has nothing left to judge with. *)
  let unmaterialized = "official.unmaterialized" in
  (match Registry.publish
      ~lanes:[ { owner = Runtime_schema.Builtin Standalone_lane.Verifier; enabled = true; steps = Own []; slot_ids = [ unmaterialized ]; max_output_tokens = None; thinking = None } ]
      snapshot with
   | Error error -> Alcotest.fail (Registry.publication_error_to_string error)
   | Ok registry ->
     Alcotest.(check (list string))
       "publication drops a slot that names no runtime and no target"
       [ unmaterialized ]
       (List.map (fun (slot : Registry.rejected_slot) -> slot.slot_id)
          (Registry.rejected_slots registry));
     Alcotest.(check bool) "readiness refuses a lane with nothing to judge with" true
       (Result.is_error (Runtime.verifier_exact_lane_readiness ())));
  (match Registry.publish
      ~lanes:[ { owner = Runtime_schema.Builtin Standalone_lane.Librarian; enabled = true; steps = Own []; slot_ids = []; max_output_tokens = None; thinking = None } ] snapshot with
   | Error (Registry.Empty_lane _) -> ()
   | _ -> Alcotest.fail "a lane with no slot must remain invalid");
  match
    Registry.publish
      ~lanes:
        [ { owner = Runtime_schema.Builtin Standalone_lane.Librarian; enabled = true; steps = Own []; slot_ids = "not-in-frozen-catalog" :: cli; max_output_tokens = Some 4_096; thinking = None } ]
      snapshot
  with
  | Error error ->
    Alcotest.failf
      "cli-only lane must publish: %s"
      (Registry.publication_error_to_string error)
  | Ok registry ->
    (match Registry.resolve_lane registry ~lane_id:"librarian_exact" with
     | Ok ({ slots = Registry.Cli _ :: _ } as resolved) ->
       Alcotest.(check (list string))
         "every catalog slot dropped, the CLI slot keeps the lane alive"
         cli
         (Registry.slot_ids resolved)
     | Ok _ -> Alcotest.fail "no catalog slot may admit in the cli-only lane"
     | Error error ->
       Alcotest.failf
         "cli-only lane must resolve, not degrade: %s"
         (Registry.lane_resolution_error_to_string error))
;;

(* RFC operator-quiz §4.3 K1: an add-on installation's exact output publishes
   in the same list as the built-in lanes. It is never required; switched off
   it resolves to Exact_lane_off, and a declared output with no table to
   Exact_lane_unconfigured, as a built-in lane would. *)
let test_addon_lanes_publish_beside_builtin_lanes () =
  let snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement { source = "addon-lanes"; contents = replacement_catalog })
  in
  let author = Runtime_schema.Addon (Result.get_ok (Runtime_schema.addon_lane ~declaration_id:"operator-quiz" ~output:"author")) in
  let grade = Runtime_schema.Addon (Result.get_ok (Runtime_schema.addon_lane ~declaration_id:"operator-quiz" ~output:"grade")) in
  let lane owner enabled : Runtime_schema.exact_output_lane_decl =
    { owner; enabled; steps = Own []; slot_ids = [ replacement_target ]
    ; max_output_tokens = Some 4_096; thinking = None }
  in
  match
    Registry.publish ~required_lane_ids:[ "librarian_exact" ]
      ~lanes:[ lane (Runtime_schema.Builtin Standalone_lane.Librarian) true; lane author true; lane grade false ]
      snapshot
  with
  | Error error ->
    Alcotest.failf "add-on lanes must publish beside built-in lanes: %s"
      (Registry.publication_error_to_string error)
  | Ok registry ->
    (match Registry.resolve_lane registry ~lane_id:(Runtime_schema.exact_lane_key author) with
     | Ok { slots = Registry.Http _ :: _ } -> ()
     | Ok _ -> Alcotest.fail "an add-on lane must admit its slot"
     | Error error ->
       Alcotest.failf "an add-on lane must resolve: %s" (Registry.lane_resolution_error_to_string error));
    (match Registry.resolve_lane registry ~lane_id:(Runtime_schema.exact_lane_key grade) with
     | Error (Registry.Exact_lane_off _ as error) ->
       Alcotest.(check bool) "the refusal names the add-on table to turn it on" true
         (String_util.contains_substring (Registry.lane_resolution_error_to_string error)
            "runtime.addon_exact_lanes.operator-quiz.grade.enabled = true")
     | Ok _ | Error _ -> Alcotest.fail "a disabled add-on lane must resolve to Exact_lane_off");
    match Registry.resolve_lane registry ~lane_id:"operator-quiz/review" with
    | Error (Registry.Exact_lane_unconfigured _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "an output with no table must resolve to Exact_lane_unconfigured"
;;

(* An Addon lane named like a required service serves it only when the caller
   attests that id, and only while the lane holds an admitted slot. A table
   with the right name alone never does. *)
let test_addon_lane_serves_required_service () =
  let snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = "addon-serves-required-service"; contents = replacement_catalog })
  in
  let required = "hitl_auto_judge_exact" in
  let addon output =
    match Runtime_schema.addon_lane ~declaration_id:"judge-addon" ~output with
    | Ok lane -> Runtime_schema.Addon lane
    | Error detail -> Alcotest.fail detail
  in
  let lane owner slot_ids : Runtime_schema.exact_output_lane_decl =
    { owner; enabled = true; steps = Own []; slot_ids; max_output_tokens = Some 4_096; thinking = None }
  in
  let admission ?(served = [ required ]) lanes =
    Registry.check_publication ~required_lane_ids:[ required ] ~addon_served_lane_ids:served ~lanes snapshot
  in
  let refused label = function
    | Error (Registry.Required_lane_unavailable { lane_id }) ->
      Alcotest.(check string) label required lane_id
    | Error error -> Alcotest.fail (Registry.publication_error_to_string error)
    | Ok (_ : Registry.rejected_slot list) ->
      Alcotest.fail (label ^ " must not satisfy the required service")
  in
  (match admission [ lane (addon required) [ replacement_target ] ] with
   | Ok [] -> ()
   | Ok (_ :: _) -> Alcotest.fail "the attested Addon lane must admit its slot"
   | Error error -> Alcotest.fail (Registry.publication_error_to_string error));
  refused "a correctly named Addon table nobody attested"
    (admission ~served:[] [ lane (addon required) [ replacement_target ] ]);
  refused "an attested Addon lane with no admitted slot"
    (admission [ lane (addon required) [ "not-in-frozen-catalog" ] ]);
  refused "an attested id served by an Addon lane of another output"
    (admission [ lane (addon "unrelated_exact") [ replacement_target ] ]);
  refused "a disabled attested Addon lane"
    (admission [ { (lane (addon required) [ replacement_target ]) with enabled = false } ]);
  refused "no lane at all" (admission []);
  let shape_schema =
    `Assoc
      [ "type", `String "object"
      ; "required", `List [ `String "scores"; `String "verdict" ]
      ; "additionalProperties", `Bool false
      ; ( "properties"
        , `Assoc
            [ ( "scores"
              , `Assoc
                  [ "type", `String "array"
                  ; "minItems", `Int 1
                  ; "maxItems", `Int 2
                  ; ( "items"
                    , `Assoc
                        [ "type", `String "number"
                        ; "minimum", `Float 0.0
                        ; "maximum", `Float 1.0
                        ] )
                  ] )
            ; ( "verdict"
              , `Assoc
                  [ "type", `String "string"
                  ; "enum", `List [ `String "approve"; `String "reject" ]
                  ] )
            ] )
      ]
  in
  Alcotest.(check bool)
    "valid consumer shape passes"
    true
    (Option.is_none
       (Masc.Lane_addon_exact_shape.issue
          ~at:"$"
          shape_schema
          (`Assoc
            [ "scores", `List [ `Float 0.5 ]
            ; "verdict", `String "approve"
            ])));
  Alcotest.(check bool)
    "empty array violates minItems"
    true
    (Option.is_some
       (Masc.Lane_addon_exact_shape.issue
          ~at:"$"
          shape_schema
          (`Assoc [ "scores", `List []; "verdict", `String "approve" ])));
  Alcotest.(check bool)
    "out-of-range array item violates maximum"
    true
    (Option.is_some
       (Masc.Lane_addon_exact_shape.issue
          ~at:"$"
          shape_schema
          (`Assoc
            [ "scores", `List [ `Float 1.5 ]
            ; "verdict", `String "approve"
            ])));
  Alcotest.(check bool)
    "unknown enum value violates enum"
    true
    (Option.is_some
       (Masc.Lane_addon_exact_shape.issue
          ~at:"$"
          shape_schema
          (`Assoc [ "scores", `List [ `Float 0.5 ]; "verdict", `String "maybe" ])))
;;

let test_unknown_slots_degrade_locally_and_preserve_required_lane_atomicity () =
  let snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = "unknown-slot-local-degradation"
         ; contents = replacement_catalog
         })
  in
  let optional_lane = "candle_appraiser" in
  let unknown_target = "not-in-frozen-catalog" in
  let optional_registry =
    match
      Registry.publish
        ~lanes:[ { owner = Option.get (Runtime_schema.exact_lane_owner_of_key (optional_lane)); enabled = true; steps = Own []; slot_ids = [ unknown_target ]; max_output_tokens = Some 4_096; thinking = None } ]
        snapshot
    with
    | Ok registry -> registry
    | Error error ->
      Alcotest.failf
        "unknown optional slot must not block publication: %s"
        (Registry.publication_error_to_string error)
  in
  (match Registry.resolve_lane optional_registry ~lane_id:optional_lane with
   | Error (Registry.No_admitted_lane_slots { lane_id }) ->
     Alcotest.(check string) "degraded optional lane" optional_lane lane_id
   | Error error ->
     Alcotest.failf
       "unknown optional slot returned the wrong typed result: %s"
       (Registry.lane_resolution_error_to_string error)
   | Ok _ -> Alcotest.fail "unknown optional lane must have no selected slots");
  (match Registry.rejected_slots optional_registry with
   | [ rejected ] ->
     Alcotest.(check string) "rejected optional slot" unknown_target rejected.slot_id
   | rejected ->
     Alcotest.failf
       "expected one rejected optional slot, got %d"
       (List.length rejected));
  let required_lane = "librarian_exact" in
  let stable_registry =
    match
      Registry.publish
        ~required_lane_ids:[ required_lane ]
        ~lanes:[ { owner = Option.get (Runtime_schema.exact_lane_owner_of_key (required_lane)); enabled = true; steps = Own []; slot_ids = [ replacement_target ]; max_output_tokens = Some 4_096; thinking = None } ]
        snapshot
    with
    | Ok registry -> registry
    | Error error ->
      Alcotest.failf
        "required lane fixture failed to publish: %s"
        (Registry.publication_error_to_string error)
  in
  let stable_registry_snapshot = stable_registry in
  (match
     Registry.publish
       ~required_lane_ids:[ required_lane ]
       ~lanes:[ { owner = Option.get (Runtime_schema.exact_lane_owner_of_key (required_lane)); enabled = true; steps = Own []; slot_ids = [ unknown_target ]; max_output_tokens = Some 4_096; thinking = None } ]
       snapshot
   with
   | Error (Registry.Required_lane_unavailable { lane_id }) ->
     Alcotest.(check string) "unavailable required lane" required_lane lane_id
   | Error error ->
     Alcotest.failf
       "unknown required slot returned the wrong typed error: %s"
       (Registry.publication_error_to_string error)
   | Ok _ -> Alcotest.fail "unknown required slot must block publication");
  (* The same slot in a job that follows the default order was nobody's choice
     for the job, so it stops no other job and is no fault of the file. *)
  let main = { Runtime_schema.id = "main"; steps = []; max_context = None } in
  (match
     Registry.check_publication
       ~required_lane_ids:[ required_lane ]
       ~lanes:[ { owner = Option.get (Runtime_schema.exact_lane_owner_of_key required_lane); enabled = true; steps = Follows_default main; slot_ids = [ unknown_target ]; max_output_tokens = None; thinking = None } ]
       snapshot
   with
   | Ok rejected ->
     Alcotest.(check int) "a job that follows the default order rejects nothing" 0
       (List.length rejected)
   | Error error ->
     Alcotest.failf
       "a job that follows the default order blocked publication: %s"
       (Registry.publication_error_to_string error));
  match Registry.current () with
  | Ok current ->
    Alcotest.(check bool)
      "failed required publication preserves the prior generation"
      true
      (current == stable_registry_snapshot)
  | Error error ->
    Alcotest.failf
      "failed required publication lost the prior registry: %s"
      (Registry.publication_error_to_string error)
;;

let test_hitl_auto_judge_lane_bootstrap ~clock ~mono_clock ~net ~proc_mgr ~fs () =
  with_server_state_dir "exact-output-hitl-lane-bootstrap" @@ fun root ->
  let base_path = Filename.concat root "workspace" in
  let config_root = Filename.concat (Filename.concat base_path ".masc") "config" in
  mkdir_p config_root;
  List.iter
    (fun name -> mkdir_p (Filename.concat config_root name))
    [ "keepers"; "prompts" ];
  let replacement_path = Filename.concat root "replacement-models.toml" in
  let runtime_path = Filename.concat config_root "runtime.toml" in
  write_file replacement_path replacement_catalog;
  Unix.putenv "AGENT_CORE_MODEL_CATALOG" replacement_path;
  let create_server_state () =
    Eio.Switch.run @@ fun sw ->
    ignore
      (Server_runtime_bootstrap.create_server_state
         ~sw
         ~base_path
         ~clock
         ~mono_clock
         ~net
         ~proc_mgr
         ~fs
         ());
    (match Runtime.init_default ~config_path:runtime_path with
     | Ok () -> ()
     | Error detail -> Alcotest.failf "runtime initialization failed: %s" detail);
    Server_runtime_bootstrap.For_testing.configure_exact_output_registry
      ~config_root
      ()
  in
  write_file
    runtime_path
    (runtime_toml ~include_hitl_auto_judge:false replacement_target);
  let explicit_lanes =
    match Runtime_toml.parse_file runtime_path with
    | Error errors ->
      Alcotest.failf
        "missing-HITL runtime fixture failed to parse: %d error(s)"
        (List.length errors)
    | Ok (config : Runtime_schema.config) -> config.exact_output_lane_decls
  in
  let missing_registry =
    let snapshot =
      load_control_snapshot
        (Exact_output.Full_replacement
           { source = replacement_path; contents = replacement_catalog })
    in
    match Registry.publish ~lanes:explicit_lanes snapshot with
    | Ok registry -> registry
    | Error error ->
      Alcotest.failf
        "explicit lanes without HITL failed to publish: %s"
        (Registry.publication_error_to_string error)
  in
  (match Registry.resolve_lane missing_registry ~lane_id:"hitl_auto_judge" with
   | Error (Registry.Exact_lane_unconfigured { lane_id }) ->
     Alcotest.(check string)
       "missing HITL remains typed unconfigured"
       "hitl_auto_judge"
       lane_id
   | Error error ->
     Alcotest.failf
       "missing HITL returned the wrong typed error: %s"
       (Registry.lane_resolution_error_to_string error)
   | Ok _ -> Alcotest.fail "missing HITL exact lane was synthesized");
  write_file runtime_path (runtime_toml replacement_target);
  create_server_state ();
  let default_registry = current_registry "default HITL lane bootstrap" in
  require_lane_slots
    "explicit default HITL lane keeps its configured slot"
    ~lane_id:"hitl_auto_judge"
    ~expected:[ replacement_target ]
    default_registry;
  write_file
    runtime_path
    (runtime_toml
       ~auxiliary_slots:[ deployment_target; replacement_target ]
       replacement_target);
  create_server_state ();
  let degraded_optional_registry =
    current_registry "unknown optional exact-output slot bootstrap"
  in
  require_lane_slots
    "unknown optional slot is excluded while admitted fallback remains"
    ~lane_id:"librarian_exact"
    ~expected:[ replacement_target ]
    degraded_optional_registry;
  (match Registry.rejected_slots degraded_optional_registry with
   | [ rejected ] ->
     Alcotest.(check string)
       "rejected lane"
       "librarian_exact"
       rejected.lane_id;
     Alcotest.(check int) "rejected position" 1 rejected.position;
     Alcotest.(check string) "rejected slot" deployment_target rejected.slot_id
   | rejected ->
     Alcotest.failf
       "expected one typed rejected slot, got %d"
       (List.length rejected));
  write_file replacement_path replacement_catalog_with_unbound_target;
  write_file
    runtime_path
    (runtime_toml
       ~auxiliary_slots:[ unbound_target; replacement_target ]
       replacement_target);
  create_server_state ();
  let unbound_optional_registry =
    current_registry "unbound optional exact-output target bootstrap"
  in
  require_lane_slots
    "unbound optional target is excluded while admitted fallback remains"
    ~lane_id:"librarian_exact"
    ~expected:[ replacement_target ]
    unbound_optional_registry;
  (match Registry.rejected_slots unbound_optional_registry with
   | [ rejected ] ->
     Alcotest.(check string) "unbound rejected slot" unbound_target rejected.slot_id
   | rejected ->
     Alcotest.failf
       "expected one unbound rejected slot, got %d"
       (List.length rejected));
  let stable_registry_snapshot = unbound_optional_registry in
  write_file
    runtime_path
    (runtime_toml
       ~hitl_slots:[ unbound_target ]
       replacement_target);
  (match create_server_state () with
   | exception Env_config_core.Config_error _ -> ()
   | () -> Alcotest.fail "an entirely unbound mandatory lane must block startup"
   | exception exn ->
     Alcotest.failf
       "unbound mandatory lane returned the wrong exception: %s"
       (Printexc.to_string exn));
  (match Registry.current () with
   | Ok registry ->
     Alcotest.(check bool)
       "failed mandatory admission preserves the published registry"
       true
       (registry == stable_registry_snapshot)
   | Error error ->
     Alcotest.failf
       "failed mandatory admission lost the published registry: %s"
       (Registry.publication_error_to_string error));
  write_file replacement_path replacement_catalog;
  let runtime_lane_candidates =
    [ replacement_runtime_target
    ; replacement_secondary_runtime_target
    ]
  in
  write_file
    runtime_path
    (runtime_toml
       ~runtime_lane_candidates
       replacement_target);
  create_server_state ();
require_lane_slots
  "runtime lane does not rewrite the explicit exact lane"
    ~lane_id:"hitl_auto_judge"
~expected:[ replacement_target ]
    (current_registry "runtime-lane HITL bootstrap");
  let explicit_slots = [ replacement_secondary_target; replacement_target ] in
  write_file
    runtime_path
    (runtime_toml
       ~hitl_slots:explicit_slots
       ~runtime_lane_candidates
       replacement_target);
  create_server_state ();
  require_lane_slots
    "explicit HITL lane preserves configured slot order"
    ~lane_id:"hitl_auto_judge"
    ~expected:explicit_slots
    (current_registry "explicit HITL lane bootstrap");
  (* Exercise the first-install writer and actual server admission. Each CLI
     binding declares a seat so setup can select it for exact-output lanes.
     Authentication is a separate setup check. *)
  List.iter
    (fun (protocol, command) ->
       write_file runtime_path
         (runtime_toml replacement_target
          ^ Printf.sprintf
              "\n[providers.first_cli]\nprotocol = %S\ncommand = %S\n[models.verifier]\napi-name = \"verifier-fixture\"\nmax-context = 400000\ntools-support = true\n[first_cli.verifier]\nmax-concurrent = 1\n"
              protocol command);
       create_server_state ();
       let runtime_id = "first_cli.verifier" in
       (match Runtime.set_first_run_runtime ~runtime_config_path:runtime_path
                ~runtime_id () with
        | Ok _ -> ()
        | Error detail -> Alcotest.failf "first-run CLI selection failed: %s" detail);
       create_server_state ();
       let registry = current_registry "CLI-only server bootstrap" in
       List.iter
         (fun lane_id ->
            match Registry.resolve_lane registry ~lane_id with
            | Ok ({ slots = [ Registry.Cli _ ] } as resolved) ->
              Alcotest.(check (list string)) (protocol ^ " " ^ lane_id)
                [ runtime_id ] (Registry.slot_ids resolved)
            | Ok _ -> Alcotest.failf "%s %s retained an HTTP slot" protocol lane_id
            | Error error -> Alcotest.failf "CLI bootstrap lane failed: %s"
                (Registry.lane_resolution_error_to_string error))
         [ "hitl_auto_judge"; "board_attention_exact"; "librarian_exact" ];
       (* verifier_exact dispatches each slot as a judge. Codex cannot, and
          this fixture declares no verifier_exact lane for setup to keep, so
          the lane stays unwritten rather than carrying a slot that would
          refuse every review (#37179). *)
       (match protocol, Registry.resolve_lane registry ~lane_id:"verifier_exact" with
        | "codex-app-server", Error (Registry.Exact_lane_unconfigured _) -> ()
        | "codex-app-server", Ok _ ->
          Alcotest.fail "setup provisioned a verifier lane Codex can never judge on"
        | "codex-app-server", Error error ->
          Alcotest.failf "unexpected verifier lane failure: %s"
            (Registry.lane_resolution_error_to_string error)
        | _, Ok ({ slots = [ Registry.Cli _ ] } as resolved) ->
          Alcotest.(check (list string)) (protocol ^ " verifier_exact")
            [ runtime_id ] (Registry.slot_ids resolved)
        | _, Ok _ -> Alcotest.failf "%s verifier_exact retained an HTTP slot" protocol
        | _, Error error -> Alcotest.failf "CLI bootstrap lane failed: %s"
            (Registry.lane_resolution_error_to_string error));
       (match protocol, Runtime.verifier_exact_lane_slots () with
        | "codex-app-server", Error detail ->
          Alcotest.(check string) "an unwritten verifier lane reads as unconfigured"
            (Registry.lane_resolution_error_to_string
               (Registry.Exact_lane_unconfigured { lane_id = "verifier_exact" }))
            detail
        | "codex-app-server", Ok _ -> Alcotest.fail "unsafe Codex verifier was admitted"
        | _, Error detail -> Alcotest.fail detail
        | _, Ok slots -> Alcotest.(check (list string))
            "configured Claude direct binding supplies completion authority" [runtime_id] (List.map fst slots)))
    [ "codex-app-server", "codex"; "claude-code", "claude" ]
;;

let test_published_registry_value_is_generation_stable () =
  let lane_id = "librarian_exact" in
  let resolver_snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = "immutable-generation-swap"; contents = replacement_catalog })
  in
  let publish slot_ids =
    match
      Runtime.publish_exact_output_registry ~cli_runtime_ids:Registry.cli_runtime_ids
        ~lanes:[ Runtime_schema.{ owner = Option.get (Runtime_schema.exact_lane_owner_of_key (lane_id)); enabled = true; steps = Own []; slot_ids; max_output_tokens = Some 4_096; thinking = None } ]
        resolver_snapshot
    with
    | Ok registry -> registry
    | Error detail ->
      Alcotest.failf "failed to publish immutable generation fixture: %s" detail
  in
  let first = publish [ replacement_target ] in
  let second = publish [ replacement_secondary_target ] in
  Alcotest.(check bool)
    "later publication replaces the earlier one"
    true
    (not (first == second));
  (match Runtime_exact_output_registry.resolve_lane first ~lane_id with
   | Ok _ -> ()
   | Error _ ->
     Alcotest.fail
       "captured publication must remain resolvable after the global swap");
  (match Runtime_exact_output_registry.resolve_lane second ~lane_id with
   | Ok _ -> ()
   | Error _ -> Alcotest.fail "latest publication must remain resolvable");
  match Runtime_exact_output_registry.current () with
  | Ok current ->
    Alcotest.(check bool)
      "global registry points at the latest publication"
      true
      (current == second)
  | Error _ -> Alcotest.fail "latest publication must be globally installed"
;;

let test_repo_seed_board_attention_lane_admits () =
  with_saved_model_catalog @@ fun () ->
  with_temp_dir "exact-output-repo-seed-admission" @@ fun root ->
  let config_root = Filename.concat (Filename.concat root ".masc") "config" in
  mkdir_p config_root;
  let repo_root = Masc_test_deps.find_project_root () in
  let source_config = Filename.concat repo_root "config" in
  let runtime_path = Filename.concat config_root "runtime.toml" in
  write_file
    runtime_path
    (Fs_compat.load_file (Filename.concat source_config "runtime.toml"));
  Masc_test_deps.with_workspace root @@ fun () ->
  Unix.putenv "AGENT_CORE_MODEL_CATALOG" "";
  (* This case represents a fresh process. Earlier bootstrap cases install
     explicit global replacements, which unsetting the environment does not
     clear. Follow production startup: embedded catalog, then runtime
     loading. *)
  (Llm_provider.Catalog_snapshot.reset ());
  ignore (Runtime_model_catalog_boot.configure_agent_core_model_catalog_env ());
  (match Runtime.init_default ~config_path:runtime_path with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "repo runtime seed failed to load: %s" detail);
  let lanes =
    match Runtime_toml.parse_file runtime_path with
    | Error errors ->
      Alcotest.failf
        "repo runtime seed failed to parse for exact lanes: %d error(s)"
        (List.length errors)
    | Ok (config : Runtime_schema.config) -> config.exact_output_lane_decls
  in
  let board_lane =
    List.find_opt
      (fun (lane : Runtime_schema.exact_output_lane_decl) ->
         String.equal (Runtime_schema.exact_lane_key lane.owner) Masc.Keeper_board_attention_exact_flow.lane_id)
      lanes
  in
  (match board_lane with
   | None -> Alcotest.fail "repo runtime seed is missing the Board attention lane"
   | Some lane ->
     Alcotest.(check bool)
       "repo Board attention lane has configured slots"
       true
       (lane.slot_ids <> []));
  let credential_envs = [ "ZAI_API_KEY"; "DEEPSEEK_API_KEY" ] in
  let previous_credentials =
    List.map
      (fun credential_env -> credential_env, Sys.getenv_opt credential_env)
      credential_envs
  in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (credential_env, previous_credential) ->
           Unix.putenv
             credential_env
             (Option.value ~default:"" previous_credential))
        previous_credentials)
    (fun () ->
       let require_published_seed label =
         Server_runtime_bootstrap.For_testing.configure_exact_output_registry
           ~config_root
           ();
         let registry = current_registry label in
         List.iter
           (fun (lane : Runtime_schema.exact_output_lane_decl) ->
              require_lane_slots
                (label ^ " " ^ (Runtime_schema.exact_lane_key lane.owner))
                ~lane_id:(Runtime_schema.exact_lane_key lane.owner)
                ~expected:lane.slot_ids
                registry)
           lanes
       in
       List.iter (fun credential_env -> Unix.putenv credential_env "") credential_envs;
       require_published_seed "credential-free repo config";
       List.iter
         (fun credential_env ->
            Unix.putenv credential_env "exact-output-seed-test")
         credential_envs;
       require_published_seed "credential-populated repo config")
;;

(* An assignment whose target left the frozen catalog does not fail a lane
   or a boot — the keeper silently falls back to the default runtime. On
   2026-08-28 three keepers ran that way for days with no log line naming
   them. The classifier must name exactly those, and only those. *)
let test_catalog_absent_assignments_names_only_retired_targets () =
  with_temp_dir "catalog-absent-assignments" @@ fun root ->
  let deployment_path = Filename.concat root "deployment-models.toml" in
  write_file deployment_path deployment_catalog;
  let snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = deployment_path; contents = deployment_catalog })
  in
  require_admitted snapshot deployment_target;
  Alcotest.(check (list (pair string string)))
    "only the catalog-absent assignment is named"
    [ ("keeper-ghost", "ghost_provider.retired-model") ]
    (Registry.catalog_absent_assignments snapshot
       ~assignments:
         [ ("keeper-live", deployment_target)
         ; ("keeper-ghost", "ghost_provider.retired-model")
         ])
;;

(* The Lanes view lists only the slots the registry admitted. An append reads
   the slots the file declares, so a slot the registry dropped is still
   declared after it, and the replaced registry still drops it rather than
   losing it from the file. *)
let test_an_append_keeps_a_slot_the_registry_dropped () =
  with_temp_dir "exact-append-dropped" @@ fun root ->
  with_replacement_catalog_file root @@ fun () ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore saved;
      ignore (Registry.unpublish ()))
  @@ fun () ->
  let path = Filename.concat root "runtime.toml" in
  let dropped = "not-in-frozen-catalog" in
  write_file path
    (runtime_toml ~include_board_attention:false replacement_target
     ^ Printf.sprintf
         "\n[runtime.exact_output_lanes.board_attention_exact]\nslots = [%S, %S]\nmax_output_tokens = 4096\n"
         dropped
         replacement_target);
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "runtime initialization failed: %s" detail);
  let declared () =
    match Runtime_toml.parse_string (Fs_compat.load_file path) with
    | Error _ -> Alcotest.fail "the written runtime.toml does not parse"
    | Ok config -> config.Runtime_schema.exact_output_lane_decls
  in
  let snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = "append-dropped"; contents = replacement_catalog })
  in
  let dropped_on_board registry =
    Registry.rejected_slots registry
    |> List.filter_map (fun (slot : Registry.rejected_slot) ->
      if String.equal slot.lane_id "board_attention_exact" then Some slot.slot_id else None)
  in
  (match Runtime.publish_exact_output_registry ~cli_runtime_ids:Registry.cli_runtime_ids ~lanes:(declared ()) snapshot with
   | Ok registry ->
     Alcotest.(check (list string)) "the registry drops the unknown slot" [ dropped ]
       (dropped_on_board registry)
   | Error detail -> Alcotest.failf "publication failed: %s" detail);
  (match
     Runtime.append_exact_output_lane_slot ~runtime_config_path:path
       ~lane:Runtime.Board_attention ~slot:replacement_secondary_target ()
   with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "append failed: %s" detail);
  (match
     List.find_opt
       (fun (lane : Runtime_schema.exact_output_lane_decl) ->
          String.equal (Runtime_schema.exact_lane_key lane.owner) "board_attention_exact")
       (declared ())
   with
   | Some lane ->
     Alcotest.(check (list string)) "the dropped slot is still declared, in front"
       [ dropped; replacement_target; replacement_secondary_target ] lane.slot_ids
   | None -> Alcotest.fail "the append lost the lane");
  match Registry.current () with
  | Error error -> Alcotest.failf "no registry after the append: %s"
                     (Registry.publication_error_to_string error)
  | Ok registry ->
    Alcotest.(check (list string)) "the replaced registry still drops it" [ dropped ]
      (dropped_on_board registry);
    (match Registry.resolve_lane registry ~lane_id:"board_attention_exact" with
     | Ok resolved ->
       Alcotest.(check (list string)) "the appended slot is admitted after the kept one"
         [ replacement_target; replacement_secondary_target ]
         (Registry.slot_ids resolved)
     | Error error -> Alcotest.failf "the lane does not resolve: %s"
                        (Registry.lane_resolution_error_to_string error))
;;

(* A lane's declared output budget is set on its own admitted targets. A lane
   that declares none resolves too, and its targets carry no [max_tokens]:
   the catalog's [max_output_tokens] is what the model can emit, not what the
   request asks for, so it is never filled in as the request budget. *)
let test_lane_output_budget_is_optional_and_never_the_catalog_ceiling () =
  let lane_id = "librarian_exact" in
  let resolver_snapshot =
    load_control_snapshot
      (Exact_output.Full_replacement
         { source = "lane-budget"; contents = replacement_catalog })
  in
  let request_budget max_output_tokens =
    let registry =
      match
        Runtime.publish_exact_output_registry ~cli_runtime_ids:Registry.cli_runtime_ids
          ~lanes:
            [ Runtime_schema.
                { owner = Option.get (Runtime_schema.exact_lane_owner_of_key (lane_id))
                ; enabled = true
                ; steps = Own []
                ; slot_ids = [ replacement_target ]
                ; max_output_tokens; thinking = None
                }
            ]
          resolver_snapshot
      with
      | Ok registry -> registry
      | Error detail -> Alcotest.failf "failed to publish budget fixture: %s" detail
    in
    match Registry.resolve_lane registry ~lane_id with
    | Ok { slots = [ Registry.Http slot ] } ->
      (Exact_output.projection_target slot.admitted_target).config.max_tokens
    | Ok _ -> Alcotest.fail "the budget lane resolved to unexpected slots"
    | Error error ->
      Alcotest.failf
        "the budget lane must resolve: %s"
        (Registry.lane_resolution_error_to_string error)
  in
  Alcotest.(check (option int)) "a declared budget is the request max_tokens"
    (Some 4_096) (request_budget (Some 4_096));
  Alcotest.(check (option int)) "no declared budget sends no max_tokens"
    None (request_budget None)
;;

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
    Server_runtime_bootstrap.init_runtime_context env
  in
  Alcotest.run
    "Exact_output_catalog_precedence"
    [ ( "bootstrap",
        [
          Alcotest.test_case
            "catalog_absent_assignments names only retired targets"
            `Quick
            test_catalog_absent_assignments_names_only_retired_targets
        ; Alcotest.test_case
            "offline saves converge cache without publishing registry"
            `Quick
            test_offline_runtime_save_converges_by_write_stage
        ; Alcotest.test_case
            "full replacement suppresses deployment targets"
            `Quick
            (test_full_replacement_precedence
               ~clock
               ~mono_clock
               ~net
               ~proc_mgr
               ~fs)
        ; Alcotest.test_case
"HITL lane is explicit, typed when missing, and preserves configured order"
            `Quick
            (test_hitl_auto_judge_lane_bootstrap
               ~clock
               ~mono_clock
               ~net
               ~proc_mgr
               ~fs)
        ; Alcotest.test_case
            "registry preserves admitted slots without resolving credentials"
            `Quick
            test_registry_preserves_admitted_slots_without_resolving_credentials
        ; Alcotest.test_case
            "unknown slots degrade locally while required lanes stay atomic"
            `Quick
            test_unknown_slots_degrade_locally_and_preserve_required_lane_atomicity
        ; Alcotest.test_case
            "an Addon lane serves a required service only when attested and holding a slot"
            `Quick
            test_addon_lane_serves_required_service
        ; Alcotest.test_case
            "closed registry transaction publishes final generation and lane"
            `Quick
            test_closed_registry_transaction
        ; Alcotest.test_case "fence exits wake subscribers only after turning a reader away" `Quick
            test_registry_availability_wakes
; Alcotest.test_case
    "captured publication remains stable across global generation swap"
    `Quick
    test_published_registry_value_is_generation_stable

        ; Alcotest.test_case
            "after-rename runtime save converges file, registry, and cache"
            `Quick
            test_runtime_after_rename_converges_state
        ; Alcotest.test_case
            "repo config admits the Board attention seed lane"
            `Quick
            test_repo_seed_board_attention_lane_admits
        ; Alcotest.test_case
            "cli slots survive resolution and keep a lane alive"
            `Quick
            test_cli_slots_survive_resolution_and_keep_a_lane_alive
        ; Alcotest.test_case "activity publication preserves acquired work" `Quick
            test_lane_activity_publication_preserves_acquired_work
        ; Alcotest.test_case
            "an append keeps a slot the registry dropped"
            `Quick
            test_an_append_keeps_a_slot_the_registry_dropped
        ; Alcotest.test_case
            "a lane budget is optional and never the catalog ceiling"
            `Quick
            test_lane_output_budget_is_optional_and_never_the_catalog_ceiling
        ; Alcotest.test_case
            "add-on lanes publish beside built-in lanes"
            `Quick
            test_addon_lanes_publish_beside_builtin_lanes
        ] ) ]
;;
