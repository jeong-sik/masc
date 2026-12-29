open Masc
open Test_server_runtime_bootstrap_fixture

module Types = Masc_domain

(* The payload reports what should run and what does; which keepers are
   missing is the difference between the two lists. *)
let keepers_not_running json =
  let open Yojson.Safe.Util in
  let names key = json |> member key |> to_list |> List.map to_string in
  let executable = names "executable_keeper_names" in
  names "autoboot_enabled_keeper_names"
  |> List.filter (fun name -> not (List.mem name executable))
  |> List.sort_uniq String.compare

(* Instructions live in [keeper.instructions]; the TOML is the whole setup. *)
let write_keeper_instructions keepers_dir name body =
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    (Printf.sprintf "[keeper]\ninstructions = %S\n" body)

let write_config_root_keeper_toml ?(autoboot_enabled = true) config_root name =
  let keepers_dir = Filename.concat config_root "keepers" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    (Printf.sprintf
       "[keeper]\ninstructions = \"instructions-%s\"\nactivation_mode = %S\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
       name
       (if autoboot_enabled then "autonomous" else "manual"))

let test_health_json_surfaces_durable_paused_keepers () =
  with_temp_dir "health-durable-paused-keepers" (fun dir ->
      let config_root = make_base_path_config_root dir in
      List.iter
        (write_config_root_keeper_toml config_root)
        [ "durable-paused" ];
      Adopted_workspace.with_adopted (Some dir) @@ fun () ->
      let previous_state = Server_auth.For_testing.snapshot_server_state () in
      Config_dir_resolver.reset ();
      Fun.protect
        ~finally:(fun () ->
          Server_auth.For_testing.restore_server_state @@ previous_state;
          Config_dir_resolver.reset ())
        (fun () ->
          let state = Mcp_server.For_testing.create_state ~base_path:dir in
          Server_auth.For_testing.restore_server_state @@ Some state;
          let config = (Mcp_server.workspace_config state) in
          write_keeper_meta_exn config
            (make_keeper_meta ~name:"durable-paused" ~trace_id:"trace-paused"
               ~paused:true ());
          write_keeper_meta_exn config
            (make_keeper_meta ~name:"durable-active" ~trace_id:"trace-active"
               ~paused:false ());
          let ledger_stimulus : Keeper_event_queue.stimulus =
            { post_id = "health-post-1"
            ; urgency = Immediate
            ; arrived_at = 1234.5
            ; payload =
                Keeper_event_queue.Board_signal
                  { kind = Keeper_event_queue.Post_created
                  ; author = ""
                  ; title = ""
                  ; content = ""
                  ; hearth = None
                  ; updated_at = None
                  ; audience = Keeper_event_queue.Audience_discoverable
                  }
            }
          in
          Keeper_reaction_ledger.record_event_queue_stimulus
            ~base_path:dir
            ~keeper_name:"durable-active"
            ledger_stimulus;
          let request = Httpun.Request.create `GET "/health" in
          let json = Server_routes_http_runtime.make_health_json request in
          let open Yojson.Safe.Util in
          let paused = json |> member "paused_keepers" in
          let fd_observation = json |> member "fd_observation" in
          let fd_accountant = json |> member "fd_accountant" in
          let disk_observation = json |> member "disk_observation" in
          let runtime_truth = json |> member "runtime_truth" in
          let fleet_safety = json |> member "keeper_fleet_safety" in
          let publication_recovery =
            json |> member "publication_recovery_activation"
          in
          let reaction_ledger = json |> member "keeper_reaction_ledger" in
          let durable_names =
            paused |> member "durable_names" |> to_list |> List.map to_string
          in
	          let names = paused |> member "names" |> to_list |> List.map to_string in
          Alcotest.(check int) "durable paused count" 1
            (paused |> member "durable_count" |> to_int);
          Alcotest.(check string)
            "pure test state exposes unavailable recovery activation"
            "unavailable"
            (publication_recovery |> member "status" |> to_string);
          Alcotest.(check string)
            "pure test state names its missing runtime"
            "non_runtime_state"
            (publication_recovery |> member "reason" |> to_string);
	          Alcotest.(check int) "registry paused count" 0
	            (paused |> member "registry_paused_count" |> to_int);
	          Alcotest.(check string) "registry paused semantics"
	            "registered keepers whose persisted meta has paused=true; this is not FSM phase=Running"
	            (paused |> member "registry_paused_semantics" |> to_string);
	          Alcotest.(check (list string)) "durable paused names"
	            [ "durable-paused" ] durable_names;
          Alcotest.(check int) "durable paused autoboot count" 1
            (paused |> member "autoboot_enabled_count" |> to_int);
          Alcotest.(check (list string)) "durable paused autoboot names"
            [ "durable-paused" ]
            (paused |> member "autoboot_enabled_names" |> to_list
             |> List.map to_string);
          let paused_details = paused |> member "details" |> to_list in
          let durable_paused_detail =
            paused_details
            |> List.find (fun detail ->
                 detail |> member "name" |> to_string = "durable-paused")
          in
          Alcotest.(check string) "pause kind" "unclassified_paused"
            (durable_paused_detail |> member "pause_kind" |> to_string);
          Alcotest.(check bool) "pause missing root cause" true
            (durable_paused_detail |> member "missing_pause_root_cause" |> to_bool);
          Alcotest.(check string) "pause detail keeps activation mode" "autonomous"
            (durable_paused_detail |> member "activation_mode" |> to_string);
          Alcotest.(check bool) "union includes durable paused keeper" true
            (List.exists (( = ) "durable-paused") names);
          Alcotest.(check bool) "union excludes active durable keeper" false
            (List.exists (( = ) "durable-active") names);
          Alcotest.(check int) "durable read errors" 0
            (paused |> member "read_error_count" |> to_int);
          Alcotest.(check string) "FD surface is observation-only"
            "observation_only"
            (fd_observation |> member "mode" |> to_string);
          ignore (fd_observation |> member "active_keepers" |> to_int);
          ignore (fd_observation |> member "nofile_probe_supported" |> to_bool);
          Alcotest.(check bool) "FD surface has no admission decision" true
            (fd_observation |> member "admission_decision" = `Null);
          Alcotest.(check string) "disk surface is observation-only"
            "observation_only"
            (disk_observation |> member "mode" |> to_string);
          Alcotest.(check bool) "disk surface has no admission decision" true
            (disk_observation |> member "admission" = `Null);
          ignore (fd_accountant |> member "fd_open" |> to_int_option);
          ignore (fd_accountant |> member "fd_limit" |> to_int_option);
          Alcotest.(check string) "runtime truth schema"
            "masc.runtime_truth.v1"
            (runtime_truth |> member "schema" |> to_string);
          Alcotest.(check string) "runtime truth source"
            "running_process"
            (runtime_truth |> member "source" |> to_string);
          Alcotest.(check string) "runtime truth effective base path"
            (canonical_path dir)
            (runtime_truth |> member "effective_base_path" |> to_string |> canonical_path);
          Alcotest.(check string) "runtime truth effective masc root"
            (Filename.concat dir ".masc" |> canonical_path)
            (runtime_truth |> member "effective_masc_root" |> to_string |> canonical_path);
          ignore (runtime_truth |> member "process_cwd" |> to_string);
          ignore (runtime_truth |> member "executable_path" |> to_string);
          ignore (runtime_truth |> member "executable_dir" |> to_string);
          ignore (runtime_truth |> member "keeper_fibers" |> to_int);
          ignore (runtime_truth |> member "fd_open" |> to_int_option);
          ignore (runtime_truth |> member "fd_limit" |> to_int_option);
          let fd_accountant_per_kind =
            fd_accountant |> member "per_kind" |> to_list
          in
          Alcotest.(check int) "health exposes all FD accountant kinds"
            (List.length Fd_accountant.all_kinds)
            (List.length fd_accountant_per_kind);
          List.iter
            (fun kind ->
              let kind_name = Fd_accountant.kind_to_string kind in
              let row =
                fd_accountant_per_kind
                |> List.find (fun row ->
                  String.equal (row |> member "kind" |> to_string) kind_name)
              in
              ignore (row |> member "active_operations" |> to_int))
            Fd_accountant.all_kinds;
          Alcotest.(check int) "health exposes typed FD error series"
            (List.length Fd_accountant.all_kinds
             * List.length Fd_accountant.all_resource_errors)
            (fd_accountant |> member "resource_errors" |> to_list |> List.length);
          Alcotest.(check int) "health exposes bootable keeper count" 1
            (fleet_safety |> member "bootable_keeper_count" |> to_int);
          Alcotest.(check int) "health exposes autoboot keeper count" 1
            (fleet_safety |> member "autoboot_enabled_keeper_count" |> to_int);
          Alcotest.(check int) "health exposes paused autoboot keeper count" 1
            (fleet_safety |> member "paused_autoboot_enabled_keeper_count" |> to_int);
          Alcotest.(check int) "health exposes target reaction capacity" 1
            (fleet_safety |> member "target_reaction_capacity_count" |> to_int);
          Alcotest.(check string) "health marks fleet blocked" "blocked"
            (fleet_safety |> member "status" |> to_string);
          Alcotest.(check string) "health marks fleet blocker"
            "no_executable_keeper_fibers"
            (fleet_safety |> member "blocker" |> to_string);
          Alcotest.(check bool) "health marks no executable fibers" true
            (fleet_safety |> member "no_executable_keeper_fibers" |> to_bool);
          Alcotest.(check bool) "health marks capacity below target" true
            (fleet_safety |> member "reaction_capacity_below_target" |> to_bool);
          Alcotest.(check int) "health exposes capacity shortfall" 1
            (fleet_safety |> member "reaction_capacity_shortfall_count" |> to_int);
          Alcotest.(check bool) "health fleet asks for operator action" true
            (fleet_safety |> member "operator_action_required" |> to_bool);
          Alcotest.(check string) "health reaction ledger degraded"
            "degraded"
            (reaction_ledger |> member "status" |> to_string);
          Alcotest.(check int) "health reaction ledger pending stimuli" 1
            (reaction_ledger |> member "pending_stimulus_count" |> to_int);
          Alcotest.(check bool) "health reaction ledger names pending reason" true
            (reaction_ledger |> member "status_reasons" |> to_list
             |> List.map to_string
             |> List.exists (String.equal "reaction_ledger_pending_stimulus"));
          Alcotest.(check bool)
            "top-level health preserves reaction ledger reason"
            true
            (json |> member "operator_action_reasons" |> to_list
             |> List.map to_string
             |> List.exists
                  (String.equal
                     "keeper_reaction_ledger:reaction_ledger_pending_stimulus"));
          Alcotest.(check bool) "health reaction ledger asks for operator action"
            true
            (reaction_ledger |> member "operator_action_required" |> to_bool)))

(* In /health the paused and autoboot scan, the bootable set, the execution
   owners and the active-task bindings all name a Keeper that is declared,
   persisted and queue-holding, and that Keeper's metadata file is read once
   for all of them. The reads are counted through the fail-open decode counter:
   a metadata file that is JSON but not a Keeper meta bumps it on every read. *)
let test_health_reads_each_keeper_meta_once () =
  with_temp_dir "light-fleet-meta-read-once" (fun dir ->
    ignore (make_base_path_config_root dir);
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let keeper_name = "example" in
        let meta_path = Keeper_types_profile.keeper_meta_path config keeper_name in
        mkdir_p (Filename.dirname meta_path);
        write_file meta_path "{}";
        let queue_dir =
          Filename.concat (Workspace.keepers_runtime_dir config) keeper_name
        in
        mkdir_p queue_dir;
        write_file
          (Filename.concat queue_dir Keeper_event_queue_persistence.snapshot_filename)
          "{}";
        let undecodable_meta_reads () =
          Otel_metric_store.metric_value_or_zero
            Keeper_metrics.(to_string MetaReadFailures)
            ~labels:[ ("keeper", "aggregate"); ("site", "meta_parse") ]
            ()
        in
        let before = undecodable_meta_reads () in
        ignore
          (Server_routes_http_runtime.make_health_json (Httpun.Request.create `GET "/health")
           : Yojson.Safe.t);
        Alcotest.(check (float 0.0)) "one read of the Keeper's metadata per health response"
          1.0 (undecodable_meta_reads () -. before)))

let test_health_json_dates_a_paused_keeper () =
  with_temp_dir "health-paused-elapsed" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        write_file
          (Filename.concat (Filename.concat config_root "keepers") "held.toml")
          "[keeper]\nactivation_mode = \"autonomous\"\ninstructions = \"answer\"\n";
        write_keeper_meta_exn (Mcp_server.workspace_config state)
          (make_keeper_meta ~paused:true ~name:"held" ());
        let open Yojson.Safe.Util in
        let elapsed =
          Server_routes_http_runtime.make_health_json (Httpun.Request.create `GET "/health")
          |> member "paused_keepers" |> member "details" |> to_list
          |> List.map (fun detail -> detail |> member "paused_elapsed_sec" |> to_float)
        in
        Alcotest.(check int) "the paused Keeper is listed" 1 (List.length elapsed);
        Alcotest.(check bool) "its pause has a finite, nonnegative length" true
          (List.for_all (fun sec -> Float.is_finite sec && sec >= 0.0) elapsed)))

let test_health_json_observes_owner_turn () =
  with_temp_dir "health-keeper-owner-work" (fun dir ->
    ignore (make_base_path_config_root dir);
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let keeper_name = "example" in
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn
          config
          (make_keeper_meta ~name:keeper_name ~trace_id:"trace-owner-health" ());
        Eio.Switch.run (fun sw ->
          (match
             Keeper_owner_registry.install_from_store
               ~sw
               ~operation_runner:None
               config
           with
           | Ok _ -> ()
           | Error error ->
             Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
          let started, set_started = Eio.Promise.create () in
          let release, set_release = Eio.Promise.create () in
          Eio.Fiber.fork ~sw (fun () ->
            match
              Keeper_owner_registry.run_maintenance_if_idle
                ~base_path:dir
                ~keeper_name
                (fun () ->
                   Eio.Promise.resolve set_started ();
                   Eio.Promise.await release)
            with
            | Ok (`Ran ()) -> ()
            | Ok (`Busy _) -> Alcotest.fail "free Owner must admit"
            | Error error ->
              Alcotest.fail (Keeper_owner_registry.command_error_to_string error));
          Eio.Promise.await started;
          let request = Httpun.Request.create `GET "/health" in
          let json = Server_routes_http_runtime.make_health_json request in
          let open Yojson.Safe.Util in
          let owner = json |> member "keeper_owner" in
          Alcotest.(check string) "in-flight Owner is not health degradation"
            "ok"
            (owner |> member "status" |> to_string);
          Alcotest.(check int) "Owner exposes one in-flight Keeper"
            1
            (owner |> member "in_flight_keeper_count" |> to_int);
          Alcotest.(check bool)
            "in-flight work does not require an operator"
            false
            (owner |> member "operator_action_required" |> to_bool);
          Eio.Promise.resolve set_release ())))

let test_health_json_surfaces_board_event_collection_failure () =
  with_temp_dir "health-board-event-collection-failure" (fun dir ->
    ignore (make_base_path_config_root dir);
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Keeper_heartbeat_loop_board_events.For_testing.reset ();
    Fun.protect
      ~finally:(fun () ->
        Keeper_heartbeat_loop_board_events.For_testing.reset ();
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let keeper_name = "example" in
        Keeper_heartbeat_loop_board_events.For_testing.record_collection_failure
          ~base_path:dir
          ~keeper_name
          ~message:"board event store unavailable";
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let collection = json |> member "keeper_board_event_collection" in
        Alcotest.(check string) "board collection health degraded"
          "degraded"
          (collection |> member "status" |> to_string);
        Alcotest.(check int) "board collection failure count"
          1
          (collection |> member "failure_count" |> to_int);
        Alcotest.(check bool) "board collection failure reason surfaced"
          true
          (collection |> member "status_reasons" |> to_list
           |> List.map to_string
           |> List.exists (String.equal "board_event_collection_failure"));
        Alcotest.(check bool)
          "top-level health preserves board collection failure reason"
          true
          (json |> member "operator_action_reasons" |> to_list
           |> List.map to_string
           |> List.exists
                (String.equal
                   "keeper_board_event_collection:board_event_collection_failure"))))

(* #39269: the full builder carries the skill_catalog section, and a rejected
   [skills] table reaches the top-level operator reasons through it. *)
let test_health_json_surfaces_rejected_skill_config () =
  with_temp_dir "health-skill-catalog" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let request = Httpun.Request.create `GET "/health" in
        let open Yojson.Safe.Util in
        let skill_catalog json = json |> member "skill_catalog" in
        let unpublished = Server_routes_http_runtime.make_health_json request in
        Alcotest.(check string) "the full builder carries the section"
          "masc.skill_catalog.v1"
          (skill_catalog unpublished |> member "schema" |> to_string);
        (match
           Server_skill_snapshot_runtime.refresh_from_observation
             ~base_path:dir
             (Runtime_config_projection.config_observation
                ~path:(Filename.concat config_root "runtime.toml")
                (* A source that leaves its anchor is rejected whatever the
                   read bound is; #39285 made an over-bound
                   resource-read-max-bytes an ignored key. *)
                "[skills]\n[[skills.sources]]\nid = \"rejected-source\"\n\
                 anchor = \"base-path\"\npath = \"../escape\"\naccess = \"read-only\"\n")
         with
         | Ok _ -> ()
         | Error error ->
           Alcotest.fail (Server_skill_snapshot_runtime.error_to_string error));
        let rejected = Server_routes_http_runtime.make_health_json request in
        Alcotest.(check string) "the fixture is a rejected [skills] table"
          "rejected"
          (skill_catalog rejected |> member "config_state" |> to_string);
        Alcotest.(check string) "a rejected [skills] table degrades the section"
          "degraded"
          (skill_catalog rejected |> member "status" |> to_string);
        Alcotest.(check bool) "the rollup carries the section's reason" true
          (rejected |> member "operator_action_reasons" |> to_list
           |> List.map to_string
           |> List.exists (String.starts_with ~prefix:"skill_catalog:"))))

let test_keeper_identity_drift_health_json_surfaces_config_meta_split () =
  with_temp_dir "keeper-identity-drift" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml config_root "mad-improver";
    write_file
      (Filename.concat (Filename.concat config_root "keepers") "operator.toml")
      "[keeper]\ninstructions = \"test keeper\"\nactivation_mode = \"manual\"\n";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"omicron-improver" ~trace_id:"trace-omicron-improver" ());
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"operator" ~trace_id:"trace-operator" ());
        let json =
          Server_routes_http_runtime_fleet_scan.keeper_identity_drift_health_json
            config
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "drift schema" "masc.keeper_identity_drift.v1"
          (json |> member "schema" |> to_string);
        Alcotest.(check string) "drift status" "blocked"
          (json |> member "status" |> to_string);
        Alcotest.(check bool) "drift blocks on stale meta" true
          (json |> member "blocking" |> to_bool);
        Alcotest.(check string) "drift terminal reason"
          "runtime_meta_without_keeper_toml"
          (json |> member "terminal_reason" |> to_string);
        Alcotest.(check bool) "drift asks operator action" true
          (json |> member "operator_action_required" |> to_bool);
        Alcotest.(check (list string)) "configured names include disabled keepers"
          [ "mad-improver"; "operator" ]
          (json |> member "configured_keeper_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "materializable configured names"
          [ "mad-improver" ]
          (json |> member "materializable_configured_keeper_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "persisted meta includes disabled keeper"
          [ "omicron-improver"; "operator" ]
          (json |> member "persisted_meta_names" |> to_list |> List.map to_string);
        Alcotest.(check (list string)) "configured without meta"
          [ "mad-improver" ]
          (json |> member "configured_without_meta_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "meta without config"
          [ "omicron-improver" ]
          (json |> member "meta_without_config_names" |> to_list
           |> List.map to_string);
        Alcotest.(check string) "drift next action"
          "add_matching_keeper_toml_or_retire_stale_meta"
          (json |> member "next_action" |> to_string);
        let request = Httpun.Request.create `GET "/health" in
        let health = Server_routes_http_runtime.make_health_json request in
        Alcotest.(check string) "health exposes drift status" "blocked"
          (health |> member "keeper_identity_drift" |> member "status"
           |> to_string)))

let test_keeper_identity_drift_treats_explicit_autoboot_keeper_as_materializable
    () =
  with_temp_dir "keeper-identity-drift-autoboot" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_file
      (Filename.concat (Filename.concat config_root "keepers") "mad-improver.toml")
      "[keeper]\nactivation_mode = \"autonomous\"\n";
    write_keeper_instructions
      (Filename.concat config_root "keepers")
      "mad-improver"
      "default keeper\n";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"mad-improver" ~trace_id:"trace-mad-improver" ());
        let json =
          Server_routes_http_runtime_fleet_scan.keeper_identity_drift_health_json
            config
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "drift status" "ok"
          (json |> member "status" |> to_string);
        Alcotest.(check bool) "its meta does not block drift" false
          (json |> member "blocking" |> to_bool);
        Alcotest.(check (list string)) "materializable configured names"
          [ "mad-improver" ]
          (json |> member "materializable_configured_keeper_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "meta without config"
          []
          (json |> member "meta_without_config_names" |> to_list
           |> List.map to_string)))

let test_health_json_reports_unclassified_timeout_pause_without_mutation () =
  with_temp_dir "health-timeout-paused-without-policy" (fun dir ->
    ignore (make_base_path_config_root dir);
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = (Mcp_server.workspace_config state) in
        let timeout_paused =
          make_keeper_meta
            ~name:"timeout-without-policy"
            ~trace_id:"trace-timeout-without-policy"
            ~paused:true
            ()
        in
        write_keeper_meta_exn config timeout_paused;
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let paused_details =
          json |> member "paused_keepers" |> member "details" |> to_list
        in
        let detail =
          paused_details
          |> List.find (fun row ->
               row |> member "name" |> to_string = "timeout-without-policy")
        in
        Alcotest.(check string) "pause kind" "unclassified_paused"
          (detail |> member "pause_kind" |> to_string)))

let test_health_json_reports_dormant_task_owner_as_advisory () =
  with_temp_dir "health-active-task-owner-without-fiber" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml ~autoboot_enabled:false config_root "omega";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let executor =
          make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" ()
        in
        write_keeper_meta_exn config executor;
        let task =
          make_task
            ~id:"task-active-owner"
            ~title:"Active keeper task"
            ~status:
              (Types.InProgress
                 {
                   assignee = executor.Keeper_meta_contract.name;
                   started_at = "2026-06-26T00:00:01Z";
                 })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check int) "health keeps autoboot target empty" 0
          (fleet_safety |> member "target_reaction_capacity_count" |> to_int);
        Alcotest.(check bool) "health does not report target no-executable" false
          (fleet_safety |> member "no_executable_keeper_fibers" |> to_bool);
        Alcotest.(check string) "health keeps dormant task owner advisory"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check (option string)) "health keeps blocker empty" None
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check bool) "health excludes non-target dormant owner" false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "health exposes no non-target owner rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check (list string)) "health exposes no dormant owner names"
          []
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_names"
           |> to_list
           |> List.map to_string);
        let dormant_tasks =
          fleet_safety
          |> member "active_task_owner_without_executable_fiber_tasks"
          |> to_list
        in
        Alcotest.(check int) "health exposes no dormant owner task row" 0
          (List.length dormant_tasks);
        (* The row the name promised. A manual keeper holding work was
           invisible here until 2026-09-15: no blocker, and no row either. *)
        Alcotest.(check int) "health exposes one autoboot-excluded owner row" 1
          (fleet_safety |> member "excluded_keeper_active_task_owner_count" |> to_int);
        let excluded =
          fleet_safety |> member "excluded_keeper_active_task_owners" |> to_list
        in
        (match excluded with
         | [ row ] ->
           Alcotest.(check string) "the row names the keeper" "omega"
             (row |> member "keeper_name" |> to_string);
           Alcotest.(check string) "and its task" "task-active-owner"
             (row |> member "task_id" |> to_string);
           Alcotest.(check string) "and why the boot path skips it"
             "declarative_autoboot_disabled"
             (row |> member "exclusion_reason" |> to_string);
           Alcotest.(check bool) "and does not blame the fleet" false
             (row |> member "fleet_blocking" |> to_bool)
         | rows -> Alcotest.failf "expected one excluded owner row, got %d" (List.length rows));
        Alcotest.(check string) "health documents active owner scan semantics"
          Server_routes_http_runtime_fleet_scan.active_task_owner_fiber_scan_semantics
          (fleet_safety |> member "active_task_owner_fiber_scan_semantics" |> to_string);
        Alcotest.(check int) "health has no scan errors" 0
          (fleet_safety |> member "active_task_owner_scan_error_count" |> to_int);
        Alcotest.(check bool) "health does not ask fleet operator action" false
          (fleet_safety |> member "operator_action_required" |> to_bool)))

let test_health_json_keeps_awaiting_verification_in_system_llm_lane () =
  with_temp_dir "health-awaiting-verification-system-llm" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let task =
          make_task
            ~id:"task-awaiting-system-llm-verdict"
            ~title:"Task awaiting system LLM completion verdict"
            ~status:
              (Types.AwaitingVerification
                 {
                   assignee = "producer-agent";
                   started_at = "2026-06-26T00:00:00Z";
                   submitted_at = "2026-06-26T00:00:01Z";
                   verification_id = "verification-system-llm-001";
                 })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 0; failing = 0; recovering = 0 }
        in
        let phase_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
          {
            counts = phase_counts;
            running_names = [];
            recovering_names = [];
            configuration_blocked_names = [];
          }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~phase_snapshot
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "pending verdict does not degrade Keeper fleet"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check (option string)) "pending verdict is not a Keeper blocker"
          None
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check bool) "pending verdict is absent from Keeper blocker flag"
          false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "pending verdict has no Keeper blocker rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check bool) "system LLM pending flag" true
          (fleet_safety |> member "completion_authority_pending" |> to_bool);
        Alcotest.(check int) "one completion authority pending row" 1
          (fleet_safety
           |> member "completion_authority_pending_task_count"
           |> to_int);
        let pending_tasks =
          fleet_safety |> member "completion_authority_pending_tasks" |> to_list
        in
        Alcotest.(check int) "one exact pending task row" 1
          (List.length pending_tasks);
        let pending_task = List.hd pending_tasks in
        Alcotest.(check string) "pending row preserves producer"
          "producer-agent"
          (pending_task |> member "producer_agent_name" |> to_string);
        Alcotest.(check string) "pending row preserves task id"
          "task-awaiting-system-llm-verdict"
          (pending_task |> member "task_id" |> to_string);
        Alcotest.(check string) "pending row preserves submission time"
          "2026-06-26T00:00:01Z"
          (pending_task |> member "submitted_at" |> to_string);
        let pending_task_fields =
          match pending_task with
          | `Assoc fields -> fields
          | _ -> Alcotest.fail "pending task row must be a JSON object"
        in
        Alcotest.(check bool) "pending row does not duplicate status"
          false
          (List.mem_assoc "task_status" pending_task_fields);
        Alcotest.(check string) "pending row preserves verification id"
          "verification-system-llm-001"
          (pending_task |> member "verification_id" |> to_string);
        Alcotest.(check string) "pending row identifies system LLM authority"
          "system_llm_completion_authority"
          (pending_task |> member "owner_kind" |> to_string);
        Alcotest.(check bool) "pending row cannot block Keeper fleet" false
          (pending_task |> member "fleet_blocking" |> to_bool);
        Alcotest.(check bool) "pending verdict does not ask Keeper operator action"
          false
          (fleet_safety |> member "operator_action_required" |> to_bool)))

let test_health_json_reports_non_keeper_active_task_owner_as_advisory () =
  with_temp_dir "health-non-keeper-active-task-owner" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        Masc_test_rbac_fixture.with_fixture ~base_path:dir @@ fun rbac ->
        (* A person and a Service the authorization log knows; the fixture
           issues its Service under this id. *)
        let assignee = Masc_test_rbac_fixture.admin_actor rbac in
        let service_owner = "fixture-service" in
        let in_progress ~id ~title owner =
          make_task ~id ~title
            ~status:
              (Types.InProgress
                 { assignee = owner; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        let task = in_progress ~id:"task-external-owner" ~title:"Person-owned task" assignee in
        let service_task =
          in_progress ~id:"task-service-owner" ~title:"Service-owned task" service_owner
        in
        let backlog =
          { Types.tasks = [ task; service_task ]; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 } in
        Workspace.write_backlog config backlog;
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check string) "health ignores external client task owner"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check (option string)) "health has no blocker" None
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check bool) "external client owner is not a keeper blocker" false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "health exposes no blocking owner rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check int) "health exposes two advisory owner rows" 2
          (fleet_safety |> member "non_keeper_active_task_owner_count" |> to_int);
        let owners =
          fleet_safety |> member "non_keeper_active_task_owners" |> to_list
        in
        Alcotest.(check (list string)) "the person and the Service are advisory rows"
          (List.sort String.compare [ assignee; service_owner ])
          (owners |> List.map (fun row -> row |> member "agent_name" |> to_string)
           |> List.sort String.compare);
        let owner =
          match
            List.find_opt (fun row -> row |> member "agent_name" |> to_string = assignee) owners
          with
          | Some row -> row
          | None -> Alcotest.fail "the person's row is missing"
        in
        Alcotest.(check string) "advisory row agent" assignee
          (owner |> member "agent_name" |> to_string);
        Alcotest.(check string) "advisory row task id" "task-external-owner"
          (owner |> member "task_id" |> to_string);
        Alcotest.(check string) "advisory row owner kind" "non_keeper_client"
          (owner |> member "owner_kind" |> to_string);
        Alcotest.(check (list string)) "advisory actions come from the lifecycle"
          [ "cancel"; "release"; "submit_for_verification" ]
          (owner |> member "valid_next_actions" |> to_list |> List.map to_string);
        let submission = owner |> member "completion_submission" in
        Alcotest.(check string) "completion guidance uses the public transition schema"
          "masc_transition"
          (submission |> member "tool" |> to_string);
        Alcotest.(check string) "completion guidance names the actual task"
          "task-external-owner" (submission |> member "task_id" |> to_string);
        Alcotest.(check string) "completion guidance preserves the authenticated owner"
          assignee (submission |> member "authenticated_agent" |> to_string);
        Alcotest.(check string) "completion guidance submits for an independent verdict"
          (Masc_domain.task_action_to_string Masc_domain.Submit_for_verification)
          (submission |> member "action" |> to_string);
        Alcotest.(check bool) "advisory row does not block fleet" false
          (owner |> member "fleet_blocking" |> to_bool);
        Alcotest.(check (list string)) "health has no blocked keeper names"
          []
          (keepers_not_running fleet_safety);
        Alcotest.(check bool) "health does not ask operator action" false
          (fleet_safety |> member "operator_action_required" |> to_bool);
        let unresolved =
          in_progress ~id:"task-unresolved-owner" ~title:"Unknown assignment" "unresolved"
        in
        Workspace.write_backlog config
          { backlog with tasks = unresolved :: backlog.tasks; version = 3 };
        let mixed = Server_routes_http_runtime.make_health_json request
          |> member "keeper_fleet_safety" in
        Alcotest.(check string) "an unresolved assignment still requires attention"
          "degraded" (mixed |> member "status" |> to_string);
        Alcotest.(check bool) "operator action is required" true
          (mixed |> member "operator_action_required" |> to_bool);
        Alcotest.(check string) "the operator can distinguish an owner lookup from a stopped fiber"
          "active_task_owner_unresolved" (mixed |> member "blocker" |> to_string);
        Alcotest.(check bool) "no inferred Keeper outage" false
          (mixed |> member "active_task_owner_without_executable_fiber" |> to_bool);
        Alcotest.(check int) "known people and services stay advisory" 2
          (mixed |> member "non_keeper_active_task_owner_count" |> to_int);
        match mixed |> member "unresolved_active_task_owners" |> to_list with
        | [row] ->
          Alcotest.(check string) "unresolved task" "task-unresolved-owner"
            (row |> member "task_id" |> to_string);
          Alcotest.(check string) "original assignee" "unresolved"
            (row |> member "agent_name" |> to_string);
          Alcotest.(check bool) "execution state is unknown" true
            (List.assoc "executable" (to_assoc row) = `Null)
        | _ -> Alcotest.fail "expected one unresolved task"))

(* An operator pause is a decision, already recorded. The work the keeper
   holds waits for that decision to change, and the fleet is not at fault
   for it. Until 2026-09-15 this scan derived "should be running" from the
   activation mode alone, which does not read [paused]: keeper rondo, paused
   by its operator the night before, still owned task-701, and the fleet
   read degraded with operator_action_required until somebody intervened --
   asking the operator to act on the pause they had just chosen. *)
let test_health_json_reports_paused_keeper_active_task_owner_as_advisory () =
  with_temp_dir "health-paused-keeper-active-task-owner" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml config_root "omega";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let executor =
          make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" ~paused:true ()
        in
        write_keeper_meta_exn config executor;
        let task =
          make_task
            ~id:"task-paused-owner"
            ~title:"Task held by a paused keeper"
            ~status:
              (Types.InProgress
                 {
                   assignee = executor.Keeper_meta_contract.name;
                   started_at = "2026-06-26T00:00:01Z";
                 })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check bool) "a paused owner is not a keeper blocker" false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "and leaves no blocking row" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        (* The keeper being paused with an autobooting mode is its own
           pre-existing reading ([durable_paused_autoboot_enabled]); what
           this case pins is that the task it holds is not a second one. *)
        Alcotest.(check (option string)) "the only blocker is the pause itself"
          (Some "durable_paused_autoboot_enabled")
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check int) "the work is reported as one advisory row" 1
          (fleet_safety |> member "excluded_keeper_active_task_owner_count" |> to_int);
        match fleet_safety |> member "excluded_keeper_active_task_owners" |> to_list with
        | [ row ] ->
          Alcotest.(check string) "the row names the keeper" "omega"
            (row |> member "keeper_name" |> to_string);
          Alcotest.(check string) "and the task it holds" "task-paused-owner"
            (row |> member "task_id" |> to_string);
          Alcotest.(check string) "and why nothing is moving" "paused"
            (row |> member "exclusion_reason" |> to_string);
          Alcotest.(check bool) "and does not blame the fleet" false
            (row |> member "fleet_blocking" |> to_bool)
        | rows -> Alcotest.failf "expected one excluded owner row, got %d" (List.length rows)))

(* A keeper whose profile does not load: the scan cannot say whether the boot
   path would run it, so its work is neither a blocker nor an advisory row,
   and the profile error is reported by name. The mode-only reader this scan
   used to have read the same keeper as disabled and reported nothing, which
   let the dormant fixture above stand for a manual keeper with no
   [keeper.instructions]. The meta itself was read, so the scan still knows
   every other name is not a keeper: a task held by one stays a blocker. *)
let test_health_json_reports_unreadable_keeper_profile_as_scan_error () =
  with_temp_dir "health-unreadable-keeper-profile" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_file
      (Filename.concat (Filename.concat config_root "keepers") "omega.toml")
      "[keeper]\nactivation_mode = \"manual\"\n";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let executor = make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" () in
        write_keeper_meta_exn config executor;
        let in_progress ~id ~title assignee =
          make_task ~id ~title
            ~status:
              (Types.InProgress { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        let tasks =
          [ in_progress ~id:"task-unreadable-profile" ~title:"Held by omega"
              executor.Keeper_meta_contract.name
          ; in_progress ~id:"task-no-such-keeper" ~title:"Held by nobody" "ghost"
          ]
        in
        Workspace.write_backlog config
          { Types.tasks; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check (list string)) "the unreadable profile is one scan error, by name"
          [ "omega" ]
          (fleet_safety |> member "active_task_owner_scan_errors" |> to_list
           |> List.map (fun row -> row |> member "source" |> to_string));
        Alcotest.(check int) "its work is not an advisory row" 0
          (fleet_safety |> member "excluded_keeper_active_task_owner_count" |> to_int);
        Alcotest.(check int) "no fiber outage is established" 0
          (fleet_safety |> member "active_task_owner_without_executable_fiber_count" |> to_int);
        Alcotest.(check (list string)) "only the unrelated assignment is unresolved"
          [ "task-no-such-keeper" ]
          (fleet_safety
           |> member "unresolved_active_task_owners"
           |> to_list
           |> List.map (fun row -> row |> member "task_id" |> to_string))))

(* Three neighbours whose answers each come from their own reads, found by
   review before merge. omega is manual but a message started it: its fiber
   is doing the work, so no row may say the work waits. pi is paused and its
   profile does not load: the boot path reads the pause first, and so does
   this scan -- one answer, [paused]. beta's meta is corrupt: that hides
   whether some unknown name is a keeper, not the reason already read for
   pi. *)
let test_health_json_owner_rows_answer_from_each_keepers_own_reads () =
  with_temp_dir "health-owner-rows-own-reads" (fun dir ->
    let config_root = make_base_path_config_root dir in
    let keepers_dir = Filename.concat config_root "keepers" in
    Sys.remove (Filename.concat keepers_dir "example.toml");
    write_config_root_keeper_toml ~autoboot_enabled:false config_root "omega";
    write_file (Filename.concat keepers_dir "pi.toml")
      "[keeper]\nactivation_mode = \"autonomous\"\n";
    write_config_root_keeper_toml config_root "beta";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" ());
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"pi" ~trace_id:"trace-pi" ~paused:true ());
        write_file (Keeper_types_profile.keeper_meta_path config "beta")
          "{ invalid keeper meta";
        let in_progress ~id assignee =
          make_task ~id ~title:id
            ~status:
              (Types.InProgress { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        let tasks =
          [ in_progress ~id:"task-omega-running" "omega"
          ; in_progress ~id:"task-pi-paused" "pi"
          ]
        in
        Workspace.write_backlog config
          { Types.tasks; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 1; failing = 0; recovering = 0 }
        in
        let phase_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
          {
            counts = phase_counts;
            running_names = [ "omega" ];
            recovering_names = [];
            configuration_blocked_names = [];
          }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [ "omega" ] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~phase_snapshot
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        let excluded =
          fleet_safety |> member "excluded_keeper_active_task_owners" |> to_list
          |> List.map (fun row ->
                 ( row |> member "keeper_name" |> to_string,
                   row |> member "exclusion_reason" |> to_string ))
        in
        Alcotest.(check (list (pair string string)))
          "only pi's work waits, and it waits on the pause"
          [ ("pi", "paused") ]
          excluded;
        Alcotest.(check (list string)) "beta's meta is the only scan error"
          [ "beta" ]
          (fleet_safety |> member "active_task_owner_scan_errors" |> to_list
           |> List.map (fun row -> row |> member "source" |> to_string));
        Alcotest.(check int) "and nobody is a blocker" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int)))

(* The Keeper bears the name of the other thing the scan reads: its unreadable
   file says nothing of the backlog, which reads. *)
let test_health_json_preserves_active_task_owner_meta_read_error () =
  with_temp_dir "health-active-task-owner-meta-read-error" (fun dir ->
    let config_root = make_base_path_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml config_root "backlog";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_file (Keeper_types_profile.keeper_meta_path config "backlog")
          "{ invalid keeper meta";
        let assignee = "keeper-backlog-agent" in
        let task =
          make_task
            ~id:"task-active-owner-corrupt-meta"
            ~title:"Active keeper task with unreadable keeper meta"
            ~status:
              (Types.InProgress
                 { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 0; failing = 0; recovering = 0 }
        in
        let phase_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
          {
            counts = phase_counts;
            running_names = [];
            recovering_names = [];
            configuration_blocked_names = [];
          }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~phase_snapshot
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "health leaves incomplete owner scan non-degraded"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check bool) "health does not reinterpret read error as owner gap"
          false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "health has no active owner task rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check int) "health preserves active owner scan error" 1
          (fleet_safety |> member "active_task_owner_scan_error_count" |> to_int);
        Alcotest.(check (list string)) "health names the Keeper whose file is unreadable"
          [ "backlog" ]
          (fleet_safety |> member "active_task_owner_scan_errors" |> to_list
           |> List.map (fun row -> row |> member "source" |> to_string));
        Alcotest.(check bool) "health does not ask action for incomplete scan"
          false
          (fleet_safety |> member "operator_action_required" |> to_bool)))

let test_health_json_degrades_recovery_backed_owner_scan () =
  with_temp_dir "health-recovery-backed-owner-scan" (fun dir ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Fun.protect
      ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        Workspace.write_backlog config
          {
            Types.tasks = [];
            patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
            last_updated = "2026-08-03T00:00:00Z";
            version = 1;
          };
        write_file (Workspace.backlog_path config) "{ invalid backlog";
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 0; failing = 0; recovering = 0 }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string)
          "recovery-backed observation degrades fleet health"
          "degraded"
          (fleet_safety |> member "status" |> to_string);
        (* The dashboard reads this schema through an equality, not two
           independent fields: store-normalizers.ts:594 asserts
           [operator_action_required === (status !== 'ok')] and, when the two
           disagree, throws the payload away for a synthesized row reading
           status "blocked" with blocker "current_fact_invalid" -- a severity
           the fleet never reported and a blocker name the server never sends,
           with every real count replaced by null. This test held the status
           half only, so the verdict could drift out from under it. *)
        Alcotest.(check bool)
          "and the verdict the dashboard compares it against agrees"
          true
          (fleet_safety |> member "operator_action_required" |> to_bool);
        Alcotest.(check int)
          "recovery-backed observation records one scan error"
          1
          (fleet_safety |> member "active_task_owner_scan_error_count" |> to_int);
        let errors =
          fleet_safety |> member "active_task_owner_scan_errors" |> to_list
        in
        Alcotest.(check (list string))
          "recovery provenance identifies backlog"
          [ "backlog" ]
          (List.map (fun row -> row |> member "source" |> to_string) errors);
        Alcotest.(check bool)
          "recovery provenance names the snapshot"
          true
          (errors
           |> List.hd
           |> member "error"
           |> to_string
           |> fun error -> String_util.contains_substring error "observing recovery snapshot")))

let test_health_json_reuses_canonical_owner_execution_snapshot () =
  with_temp_dir "health-canonical-owner-execution-snapshot" (fun dir ->
    let config_root = make_base_path_config_root dir in
    write_config_root_keeper_toml
      ~autoboot_enabled:false
      config_root
      "canonical-meta-manual";
    write_config_root_keeper_toml config_root "canonical-meta-paused";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let cached_missing =
          make_keeper_meta
            ~name:"canonical-meta-missing"
            ~trace_id:"trace-canonical-meta-missing"
            ()
        in
        let cached_manual =
          make_keeper_meta
            ~name:"canonical-meta-manual"
            ~trace_id:"trace-canonical-meta-manual"
            ()
        in
        let paused =
          make_keeper_meta
            ~paused:false
            ~name:"canonical-meta-paused"
            ~trace_id:"trace-canonical-meta-paused"
            ()
        in
        let cached_owners = [ cached_missing; cached_manual; paused ] in
        List.iter
          (fun (meta : Keeper_meta_contract.keeper_meta) ->
            Keeper_registry.For_testing.unregister
              ~base_path:config.Workspace.base_path
              meta.name;
            ignore
              (Keeper_registry.register_offline
                 ~base_path:config.Workspace.base_path
                 meta.name
                 meta);
            Keeper_event_queue_persistence.persist
              ~base_path:config.Workspace.base_path
              ~keeper_name:meta.name
              Keeper_event_queue.empty)
          cached_owners;
        Fun.protect
          ~finally:(fun () ->
            List.iter
              (fun (meta : Keeper_meta_contract.keeper_meta) ->
                Keeper_registry.For_testing.unregister
                  ~base_path:config.Workspace.base_path
                  meta.name)
              cached_owners)
          (fun () ->
            write_keeper_meta_exn
              config
              { cached_manual with activation_mode = Masc.Keeper_activation_mode.Manual };
            write_keeper_meta_exn config { paused with paused = true };
            with_owner_inventory config (fun () ->
            let missing_meta_path =
              Keeper_types_profile.keeper_meta_path config cached_missing.name
            in
            if Sys.file_exists missing_meta_path then Sys.remove missing_meta_path;
            let request = Httpun.Request.create `GET "/health" in
            let json = Server_routes_http_runtime.make_health_json request in
            let open Yojson.Safe.Util in
            let fleet_safety = json |> member "keeper_fleet_safety" in
            Alcotest.(check int)
              "offline cached registry owners are not running"
              0
              (fleet_safety |> member "running_keeper_fiber_count" |> to_int);
            Alcotest.(check int)
              "offline owners are not executable even when recoverable"
              0
              (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
            Alcotest.(check (list string))
              "canonical execution snapshot exposes no executable names"
              []
              (fleet_safety
               |> member "executable_keeper_names"
               |> to_list
               |> List.map to_string);
            let queue_owners =
              json
              |> member "keeper_event_queue"
              |> member "keepers"
              |> to_list
            in
            let owner name =
              List.find
                (fun row ->
                  String.equal
                    (row |> member "keeper_name" |> to_string)
                    name)
                queue_owners
            in
            Alcotest.(check string)
              "missing durable meta stays owner-local unknown"
              "unclassified"
              (owner cached_missing.name
               |> member "owner_lifecycle"
               |> to_string);
            Alcotest.(check string)
              "manual owner remains recoverable for requested work"
              "recoverable"
              (owner cached_manual.name
               |> member "owner_lifecycle"
               |> to_string);
            Alcotest.(check string)
              "durable pause overrides the unpaused registry cache"
              "paused_dead"
              (owner paused.name |> member "owner_lifecycle" |> to_string)))))
;;

let test_health_json_capacity_uses_execution_snapshot () =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
    (fun () ->
      Server_auth.For_testing.restore_server_state @@ None;
      let running_names = [ "running-a"; "running-b"; "running-c" ] in
      let recovering_names =
        [ "recovering-a"; "recovering-b"; "recovering-c"; "recovering-d" ]
      in
      let target_names = running_names @ recovering_names in
      let phase_counts :
          Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
        { running = 3; failing = 4; recovering = 4 }
      in
      let phase_snapshot :
          Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
        { counts = phase_counts
        ; running_names
        ; recovering_names
        ; configuration_blocked_names = []
        }
      in
      let execution_snapshot :
          Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
        { owners = []; executable_names = [ "running-a" ] }
      in
      let fleet_safety =
        Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
          ~bootable_names:target_names
          ~autoboot_scan:
            { autoboot_names = target_names; read_errors = [] }
          ~phase_snapshot
          ~execution_snapshot
          ~phase_counts
          ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
          ()
      in
      let open Yojson.Safe.Util in
      Alcotest.(check int)
        "canonical capacity comes only from the execution snapshot"
        1
        (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
      Alcotest.(check int)
        "phase counts do not conceal executable shortfall"
        6
        (fleet_safety |> member "reaction_capacity_shortfall_count" |> to_int);
      Alcotest.(check bool)
        "capacity verdict uses executable truth"
        true
        (fleet_safety |> member "reaction_capacity_below_target" |> to_bool);
      Alcotest.(check string)
        "partial executable capacity degrades the fleet"
        "degraded"
        (fleet_safety |> member "status" |> to_string);
      Alcotest.(check bool)
        "partial executable capacity requires operator action"
        true
        (fleet_safety |> member "operator_action_required" |> to_bool))
;;

let test_health_json_keeps_in_flight_running_keeper_executable () =
  with_temp_dir "health-in-flight-running-executable" (fun dir ->
    let config_root = make_base_path_config_root dir in
    let keeper_name = "in-flight-running" in
    write_config_root_keeper_toml config_root keeper_name;
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let meta =
          make_keeper_meta
            ~name:keeper_name
            ~trace_id:"trace-in-flight-running"
            ()
          |> fun meta ->
          { meta with
            activation_mode = Masc.Keeper_activation_mode.Autonomous
          }
        in
        write_keeper_meta_exn config meta;
        with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
          Eio.Switch.run (fun sw ->
          (match
             Keeper_owner_registry.install_from_store
               ~sw
               ~operation_runner:None
               config
           with
           | Ok _ -> ()
           | Error error ->
             Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
          match
            Keeper_owner_registry.run_maintenance_if_idle
              ~base_path:dir
              ~keeper_name
              (fun () ->
                let meta_reading =
                  Server_routes_http_runtime_fleet_scan.read_keeper_metas config
                in
                let execution_snapshot =
                  Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot
                    meta_reading
                in
                let phase_snapshot =
                  Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot
                    ~base_path:dir
                    ()
                in
                Server_routes_http_runtime_fleet_scan
                .keeper_fleet_safety_health_json ~meta_reading:(Some meta_reading)
                  ~bootable_names:[ keeper_name ]
                  ~autoboot_scan:
                    { autoboot_names = [ keeper_name ]; read_errors = [] }
                  ~phase_snapshot
                  ~execution_snapshot
                  ~base_path:dir
                  ~phase_counts:phase_snapshot.counts
                  ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
                  ())
          with
          | Error error ->
            Alcotest.fail (Keeper_owner_registry.command_error_to_string error)
          | Ok (`Busy _) -> Alcotest.fail "test Keeper Owner was busy"
          | Ok (`Ran fleet_safety) ->
            let open Yojson.Safe.Util in
            Alcotest.(check int) "in-flight Keeper remains executable" 1
              (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
            (* This workspace never writes a backlog, so the fleet cannot read
               one and [status] is already "degraded" here -- it was before this
               assertion changed, too. What moved is the verdict beside it. The
               dashboard does not read the two as independent fields:
               store-normalizers.ts:594 requires [operator_action_required ===
               (status !== 'ok')] and throws the payload away when they
               disagree, showing status "blocked" with blocker
               "current_fact_invalid" instead. A bare [false] next to a
               "degraded" status is that disagreement, so this test used to pin
               the shape the dashboard rejects. Assert the relation rather than
               a literal, so neither half can drift alone again. *)
            let status = fleet_safety |> member "status" |> to_string in
            Alcotest.(check string)
              "a fleet that cannot read its backlog is degraded" "degraded"
              status;
            Alcotest.(check bool)
              "and the verdict the dashboard compares it against agrees"
              (status <> "ok")
              (fleet_safety |> member "operator_action_required" |> to_bool);
            Alcotest.(check (list string)) "in-flight Keeper is running" []
              (keepers_not_running fleet_safety)))))

let test_health_json_blocked_count_matches_blocked_names_with_non_target_capacity () =
  with_temp_dir "health-blocked-count-non-target-capacity" (fun dir ->
    let config_root = make_base_path_config_root dir in
    List.iter
      (write_config_root_keeper_toml config_root)
      [ "target-missing"; "target-running" ];
    write_config_root_keeper_toml
      ~autoboot_enabled:false
      config_root
      "non-target-running";
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let target_running =
          make_keeper_meta ~name:"target-running" ~trace_id:"trace-target-running" ()
        in
        let target_missing =
          make_keeper_meta ~name:"target-missing" ~trace_id:"trace-target-missing" ()
        in
        let non_target_running =
          make_keeper_meta
            ~name:"non-target-running"
            ~trace_id:"trace-non-target-running"
            ()
          |> fun meta -> { meta with activation_mode = Masc.Keeper_activation_mode.On_demand }
        in
        List.iter
          (write_keeper_meta_exn config)
          [ target_running; target_missing; non_target_running ];
        with_running_keeper_metas config [ target_running; non_target_running ]
          (fun () ->
            let request = Httpun.Request.create `GET "/health" in
            let json = Server_routes_http_runtime.make_health_json request in
            let open Yojson.Safe.Util in
            let fleet_safety = json |> member "keeper_fleet_safety" in
            Alcotest.(check int)
              "proactive-disabled Running keeper counts as reaction capacity"
              2
              (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
            Alcotest.(check int) "capacity shortfall remains numeric capacity" 1
              (fleet_safety |> member "reaction_capacity_shortfall_count" |> to_int);
            Alcotest.(check (list string)) "health names blocked target keepers"
              [ "example"; "target-missing" ]
              (keepers_not_running fleet_safety);
            Alcotest.(check int) "count matches the names not running" 2
              (List.length (keepers_not_running fleet_safety)))))

let test_health_json_distinguishes_failing_executable_keepers () =
  with_temp_dir "health-failing-executable-keepers" (fun dir ->
    let config_root = make_base_path_config_root dir in
    List.iter
      (write_config_root_keeper_toml config_root)
      [ "capacity-paused"; "capacity-failing" ];
    Adopted_workspace.with_adopted (Some dir) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = (Mcp_server.workspace_config state) in
        let paused =
          make_keeper_meta ~name:"capacity-paused" ~trace_id:"trace-capacity-paused"
            ~paused:true ()
        in
        let failing =
          make_keeper_meta ~name:"capacity-failing"
            ~trace_id:"trace-capacity-failing" ()
        in
        List.iter (write_keeper_meta_exn config) [ paused; failing ];
        with_running_keeper_metas config [ failing ] (fun () ->
          mark_keeper_failing config failing;
          let request = Httpun.Request.create `GET "/health" in
          let json = Server_routes_http_runtime.make_health_json request in
          let open Yojson.Safe.Util in
          let fleet_safety = json |> member "keeper_fleet_safety" in
          Alcotest.(check int) "health exposes failing keeper fibers" 1
            (fleet_safety |> member "failing_keeper_fiber_count" |> to_int);
          Alcotest.(check int) "health exposes executable keeper fibers" 1
            (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
          Alcotest.(check (list string)) "health exposes recovering keeper names"
            [ "capacity-failing" ]
            (fleet_safety |> member "recovering_keeper_names" |> to_list
             |> List.map to_string);
          Alcotest.(check (list string)) "health exposes executable keeper names"
            [ "capacity-failing" ]
            (fleet_safety |> member "executable_keeper_names" |> to_list
             |> List.map to_string);
          Alcotest.(check bool) "health does not mark no executable fibers" false
            (fleet_safety |> member "no_executable_keeper_fibers" |> to_bool);
          Alcotest.(check string) "health marks degraded not blocked" "degraded"
            (fleet_safety |> member "status" |> to_string);
          Alcotest.(check string) "health marks executable shortfall blocker"
            "reaction_capacity_below_target"
            (fleet_safety |> member "blocker" |> to_string);
          Alcotest.(check bool) "health still asks for operator action" true
            (fleet_safety |> member "operator_action_required" |> to_bool))))

let test_phase_snapshot_separates_terminal_configuration_from_recovery () =
  with_temp_dir "terminal-config-not-recovering" (fun dir ->
    let config = Workspace.default_config dir in
    let meta = make_keeper_meta ~name:"config-failing" () in
    with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
      mark_keeper_failing config meta;
      Keeper_registry.set_failure_reason
        ~base_path:config.base_path
        meta.name
        (Some
           (Keeper_registry.Turn_configuration_error
              { code = "missing_env_var"
              ; field = Some "OLLAMA_CLOUD_API_KEY"
              ; detail = "required environment variable is missing"
              }));
      let snapshot =
        Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot
          ~base_path:config.base_path
          ()
      in
      Alcotest.(check int) "terminal config is failing" 1 snapshot.counts.failing;
      Alcotest.(check int) "terminal config is not recovering" 0
        snapshot.counts.recovering;
      Alcotest.(check (list string)) "terminal config has no recovery name" []
        snapshot.recovering_names;
      Alcotest.(check (list string))
        "terminal config has a blocker name"
        [ meta.name ]
        snapshot.configuration_blocked_names))

let test_health_json_blocks_terminal_configuration_failures () =
  let keeper_name = "config-failing" in
  let phase_counts : Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
    { running = 0; failing = 1; recovering = 0 }
  in
  let phase_snapshot : Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
    { counts = phase_counts
    ; running_names = []
    ; recovering_names = []
    ; configuration_blocked_names = [ keeper_name ]
    }
  in
  let execution_snapshot :
      Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
    { owners = []; executable_names = [ keeper_name ] }
  in
  let fleet_safety =
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:[ keeper_name ]
      ~autoboot_scan:{ autoboot_names = [ keeper_name ]; read_errors = [] }
      ~phase_snapshot
      ~execution_snapshot
      ~phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  let open Yojson.Safe.Util in
  Alcotest.(check int) "failing fiber remains visible" 1
    (fleet_safety |> member "failing_keeper_fiber_count" |> to_int);
  Alcotest.(check int) "executable fiber remains visible" 1
    (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
  Alcotest.(check int) "configuration blocker count" 1
    (fleet_safety |> member "configuration_blocked_keeper_count" |> to_int);
  Alcotest.(check int) "terminal blocker is not recovering" 0
    (fleet_safety |> member "recovering_keeper_fiber_count" |> to_int);
  Alcotest.(check (list string)) "terminal blocker has no recovering name" []
    (fleet_safety |> member "recovering_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check (list string))
    "configuration blocker names"
    [ keeper_name ]
    (fleet_safety |> member "configuration_blocked_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check int) "unscoped turn configuration error count" 1
    (fleet_safety |> member "turn_configuration_error_keeper_count" |> to_int);
  Alcotest.(check (list string)) "unscoped name matches inside autoboot too"
    [ keeper_name ]
    (fleet_safety |> member "turn_configuration_error_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check bool) "all targets blocked by configuration" true
    (fleet_safety |> member "all_target_keepers_configuration_blocked" |> to_bool);
  Alcotest.(check string) "fleet status" "blocked"
    (fleet_safety |> member "status" |> to_string);
  Alcotest.(check string) "typed blocker" "turn_configuration_error"
    (fleet_safety |> member "blocker" |> to_string);
  Alcotest.(check bool) "operator action required" true
    (fleet_safety |> member "operator_action_required" |> to_bool);
  let healthy_name = "healthy" in
  let partial_phase_counts :
      Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
    { running = 1; failing = 1; recovering = 0 }
  in
  let partial_phase_snapshot =
    { phase_snapshot with
      counts = partial_phase_counts
    ; running_names = [ healthy_name ]
    }
  in
  let partial =
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:[ keeper_name; healthy_name ]
      ~autoboot_scan:
        { autoboot_names = [ keeper_name; healthy_name ]; read_errors = [] }
      ~phase_snapshot:partial_phase_snapshot
      ~execution_snapshot:
        { owners = []; executable_names = [ keeper_name; healthy_name ] }
      ~phase_counts:partial_phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  Alcotest.(check bool) "partial fleet is not fully blocked" false
    (partial |> member "all_target_keepers_configuration_blocked" |> to_bool);
  Alcotest.(check string) "partial fleet is degraded" "degraded"
    (partial |> member "status" |> to_string);
  Alcotest.(check bool) "partial config failure still needs operator" true
    (partial |> member "operator_action_required" |> to_bool)

(* A configuration-blocked keeper outside the autoboot set: manual
   activation, booted on request. The autoboot-scoped configuration_blocked_*
   fields must not name it -- they answer "would the auto-booted fleet come
   up blocked" -- but the failing count does, so the unscoped
   turn_configuration_error_* pair carries it and the TUI's failing
   partition still sums. *)
let test_health_json_counts_configuration_blocker_outside_autoboot () =
  let keeper_name = "manual-config-failing" in
  let phase_counts : Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
    { running = 0; failing = 1; recovering = 0 }
  in
  let phase_snapshot : Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
    { counts = phase_counts
    ; running_names = []
    ; recovering_names = []
    ; configuration_blocked_names = [ keeper_name ]
    }
  in
  let fleet_safety =
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:[ keeper_name ]
      ~autoboot_scan:{ autoboot_names = []; read_errors = [] }
      ~phase_snapshot
      ~execution_snapshot:{ owners = []; executable_names = [ keeper_name ] }
      ~phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  let open Yojson.Safe.Util in
  Alcotest.(check int) "failing counts the blocked keeper" 1
    (fleet_safety |> member "failing_keeper_fiber_count" |> to_int);
  Alcotest.(check int) "autoboot-scoped blocker count stays zero" 0
    (fleet_safety |> member "configuration_blocked_keeper_count" |> to_int);
  Alcotest.(check (list string)) "autoboot-scoped blocker names stay empty" []
    (fleet_safety |> member "configuration_blocked_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check int) "unscoped turn configuration error count" 1
    (fleet_safety |> member "turn_configuration_error_keeper_count" |> to_int);
  Alcotest.(check (list string)) "unscoped name is present"
    [ keeper_name ]
    (fleet_safety |> member "turn_configuration_error_keeper_names" |> to_list
     |> List.map to_string)

let test_health_json_reaction_ledger_unavailable_shape () =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
    (fun () ->
       Server_auth.For_testing.restore_server_state @@ None;
       let request = Httpun.Request.create `GET "/health" in
       let json = Server_routes_http_runtime.make_health_json request in
       let open Yojson.Safe.Util in
       let reaction_ledger = json |> member "keeper_reaction_ledger" in
       Alcotest.(check string) "unavailable reaction ledger status" "unavailable"
         (reaction_ledger |> member "status" |> to_string);
       Alcotest.(check int) "unavailable reaction ledger reasons empty" 0
         (reaction_ledger |> member "status_reasons" |> to_list |> List.length);
       Alcotest.(check int) "unavailable durable queue count" 0
         (reaction_ledger |> member "durable_event_queue_count" |> to_int);
       Alcotest.(check int) "unavailable durable discovery count" 0
         (reaction_ledger
          |> member "durable_event_queue_discovered_keeper_count"
          |> to_int);
       Alcotest.(check bool) "unavailable durable discovery error null" true
         (reaction_ledger |> member "durable_event_queue_discovery_error" = `Null);
       let residence = reaction_ledger |> member "durable_event_queue_residence" in
       Alcotest.(check bool) "unavailable queue residence is null" true
         (residence |> member "oldest_age_seconds" = `Null);
       Alcotest.(check string) "unavailable queue residence reason"
         "queue_observation_incomplete" (residence |> member "reason" |> to_string))

let test_health_json_owner_unavailable_shape () =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
    (fun () ->
       Server_auth.For_testing.restore_server_state @@ None;
       let request = Httpun.Request.create `GET "/health" in
       let json = Server_routes_http_runtime.make_health_json request in
       let open Yojson.Safe.Util in
       let owner = json |> member "keeper_owner" in
       Alcotest.(check string) "unavailable Keeper Owner status" "unavailable"
         (owner |> member "status" |> to_string);
       Alcotest.(check int) "unavailable shutdown keeper count" 0
         (owner |> member "shutdown_keeper_count" |> to_int))

let suites =
  [ ( "Keeper health"
    , [ Alcotest.test_case
            "health json surfaces durable paused keepers"
            `Quick test_health_json_surfaces_durable_paused_keepers
      ; Alcotest.test_case
            "health reads each Keeper meta once"
            `Quick test_health_reads_each_keeper_meta_once
      ; Alcotest.test_case
            "health dates a paused Keeper"
            `Quick test_health_json_dates_a_paused_keeper
      ; Alcotest.test_case
            "health json surfaces Keeper Owner turn"
            `Quick test_health_json_observes_owner_turn
      ; Alcotest.test_case
            "health json surfaces board event collection failure"
            `Quick test_health_json_surfaces_board_event_collection_failure
      ; Alcotest.test_case
            "health json surfaces a rejected skill config"
            `Quick test_health_json_surfaces_rejected_skill_config
      ; Alcotest.test_case
            "health json surfaces keeper identity config/meta drift"
            `Quick
            test_keeper_identity_drift_health_json_surfaces_config_meta_split
      ; Alcotest.test_case
            "health json treats explicit autoboot keeper as materializable"
            `Quick
            test_keeper_identity_drift_treats_explicit_autoboot_keeper_as_materializable
      ; Alcotest.test_case
            "health json reports unclassified persisted pause without mutation"
            `Quick test_health_json_reports_unclassified_timeout_pause_without_mutation
      ; Alcotest.test_case
            "health json reports dormant task owner as advisory"
            `Quick
            test_health_json_reports_dormant_task_owner_as_advisory
      ; Alcotest.test_case
            "health json reports a paused keeper's task as advisory"
            `Quick
            test_health_json_reports_paused_keeper_active_task_owner_as_advisory
      ; Alcotest.test_case
            "health json reports an unreadable keeper profile as a scan error"
            `Quick
            test_health_json_reports_unreadable_keeper_profile_as_scan_error
      ; Alcotest.test_case
            "health json owner rows answer from each keeper's own reads"
            `Quick
            test_health_json_owner_rows_answer_from_each_keepers_own_reads
      ; Alcotest.test_case
            "health json keeps awaiting verification in system LLM lane"
            `Quick
            test_health_json_keeps_awaiting_verification_in_system_llm_lane
      ; Alcotest.test_case
            "health json reports non-keeper active task owner as advisory"
            `Quick
            test_health_json_reports_non_keeper_active_task_owner_as_advisory
      ; Alcotest.test_case
            "health json preserves active task owner meta read error"
            `Quick
            test_health_json_preserves_active_task_owner_meta_read_error
      ; Alcotest.test_case
            "health json degrades recovery-backed owner scan"
            `Quick test_health_json_degrades_recovery_backed_owner_scan
      ; Alcotest.test_case
            "health json reuses canonical owner execution snapshot"
            `Quick
            test_health_json_reuses_canonical_owner_execution_snapshot
      ; Alcotest.test_case
            "health json capacity uses execution snapshot"
            `Quick
            test_health_json_capacity_uses_execution_snapshot
      ; Alcotest.test_case
            "health json keeps in-flight Running Keeper executable"
            `Quick
            test_health_json_keeps_in_flight_running_keeper_executable
      ; Alcotest.test_case
            "health json blocked count matches named target blockers"
            `Quick
            test_health_json_blocked_count_matches_blocked_names_with_non_target_capacity
      ; Alcotest.test_case
            "health json distinguishes failing executable keepers"
            `Quick test_health_json_distinguishes_failing_executable_keepers
      ; Alcotest.test_case
            "phase snapshot separates terminal config from recovery"
            `Quick
            test_phase_snapshot_separates_terminal_configuration_from_recovery
      ; Alcotest.test_case
            "health json blocks terminal configuration failures"
            `Quick test_health_json_blocks_terminal_configuration_failures
      ; Alcotest.test_case
            "health json counts configuration blocker outside autoboot"
            `Quick
            test_health_json_counts_configuration_blocker_outside_autoboot
      ; Alcotest.test_case
            "health json reaction ledger unavailable shape"
            `Quick test_health_json_reaction_ledger_unavailable_shape
      ; Alcotest.test_case
            "health json Keeper Owner unavailable shape"
            `Quick test_health_json_owner_unavailable_shape
      ] )
  ]
