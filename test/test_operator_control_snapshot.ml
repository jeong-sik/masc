open Masc
open Test_operator_control_support

let test_usage_does_not_create_context_snapshot () =
  let model_budget = 256_000 in
  let base =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [
            ("name", `String "ctx-ratio-demo");
            ("trace_id", `String "trace-ctx-ratio-demo");
          ])
    with
    | Ok meta -> meta
    | Error err -> Alcotest.fail ("meta_of_json failed: " ^ err)
  in
  let meta =
    {
      base with
      runtime =
        {
          base.runtime with
          usage =
            {
              base.runtime.usage with
              last_input_tokens = 790_360;
              last_output_tokens = 17;
              last_total_tokens = 790_377;
              last_usage_reported_at = Some 1_700_000_000.0;
            };
        };
    }
  in
  let json =
    `Assoc
      (Keeper_context_observation_projection.missing_context_fields ())
  in
  Alcotest.(check bool)
    "fixture is deliberately above the assigned model budget"
    true
    (meta.runtime.usage.last_input_tokens > model_budget);
  Alcotest.(check bool)
    "usage is not context ratio" true
    Yojson.Safe.Util.(json |> member "context_ratio" = `Null);
  Alcotest.(check bool)
    "usage is not context tokens" true
    Yojson.Safe.Util.(json |> member "context_tokens" = `Null);
  Alcotest.(check bool)
    "model budget is not an observed context max" true
    Yojson.Safe.Util.(json |> member "context_max" = `Null);
  Alcotest.(check bool)
    "fallback source is not fabricated" true
    Yojson.Safe.Util.(json |> member "context_source" = `Null);
  Alcotest.(check string)
    "missing measurement kind" "not_observed"
    Yojson.Safe.Util.(
      json
      |> member "context_metrics_unavailable"
      |> member "kind"
      |> to_string);
  Alcotest.(check string)
    "missing measurement reason" "context_measurement_missing"
    Yojson.Safe.Util.(
      json
      |> member "context_metrics_unavailable"
      |> member "reason"
      |> to_string)
  ;
  let usage_json =
    Keeper_context_observation_projection.last_turn_usage_json_of_meta meta
  in
  Alcotest.(check int) "usage JSON input retained" 790_360
    Yojson.Safe.Util.(usage_json |> member "input_tokens" |> to_int);
  Alcotest.(check int) "usage JSON output retained" 17
    Yojson.Safe.Util.(usage_json |> member "output_tokens" |> to_int);
  Alcotest.(check int) "usage JSON total retained" 790_377
    Yojson.Safe.Util.(usage_json |> member "total_tokens" |> to_int);
  Alcotest.(check string) "usage JSON source is explicit"
    "keeper_runtime_usage"
    Yojson.Safe.Util.(usage_json |> member "source" |> to_string);
  Alcotest.(check string) "usage JSON keeps its own observation timestamp"
    "2023-11-14T22:13:20Z"
    Yojson.Safe.Util.(usage_json |> member "observed_at" |> to_string);
  let cumulative_sample : Keeper_usage_resolution.sample =
    { input_tokens = 1_200
    ; output_tokens = 30
    ; cache_creation_input_tokens = Some 0
    ; cache_read_input_tokens = Some 0
    ; cost_usd = Some 0.25
    }
  in
  let cumulative_resolution, _ =
    Keeper_usage_resolution.resolve
      ~cursor:None
      ~basis:
        (Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Keeper_usage_resolution.Fresh
           })
      ~observation:(Some cumulative_sample)
      ~observed_at:1_700_000_001.0
  in
  let cumulative_meta =
    { meta with
      runtime =
        { meta.runtime with
          last_usage_resolution = Some cumulative_resolution
        }
    }
  in
  let cumulative_json =
    Keeper_context_observation_projection.last_turn_usage_json_of_meta
      cumulative_meta
  in
  Alcotest.(check int)
    "cumulative provider exposes the resolved turn delta"
    1_200
    Yojson.Safe.Util.(cumulative_json |> member "input_tokens" |> to_int);
  Alcotest.(check int)
    "public total keeps the legacy shape"
    1_230
    Yojson.Safe.Util.(cumulative_json |> member "total_tokens" |> to_int);
  Alcotest.(check string)
    "resolved usage timestamp remains ISO-8601"
    "2023-11-14T22:13:21Z"
    Yojson.Safe.Util.(cumulative_json |> member "observed_at" |> to_string);
  Alcotest.(check string)
    "typed resolution is embedded separately"
    "conversation_counter"
    Yojson.Safe.Util.(
      cumulative_json
      |> member "usage_resolution"
      |> member "basis"
      |> member "kind"
      |> to_string)

let init_runtime_default_for_snapshot base_dir =
  let path = Filename.concat base_dir "runtime.toml" in
  let content =
    {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}
  in
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content);
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error err -> Alcotest.failf "Runtime.init_default failed: %s" err

let test_snapshot_keeps_context_unobserved_and_usage_separate () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      init_runtime_default_for_snapshot base_dir;
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      (* masc_keeper_up refuses a sandbox_image with nothing promoted on this
         host; the keeper below names "base". *)
      Masc_test_deps.write_sandbox_image_catalog ~base_path:base_dir
        [ "base", Masc_test_deps.live_sandbox_image_tag ];
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
       | Ok _ -> ()
       | Error error ->
         Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
      Masc_test_deps.with_server_root_switch ~sw @@ fun () ->
      let keeper_ctx : _ Keeper_tool_surface.context =
        {
          config;
          agent_name = "owner";
          sw;
          clock = Eio.Stdenv.clock env;
          proc_mgr = Some (Eio.Stdenv.process_mgr env);
          net = None;
          publication_recovery_provider =
            Masc_test_deps.publication_recovery_provider
              (publication_recovery_registry env sw config);
        }
      in
      let keeper_name = "ctx-truth" in
      let ok, _ =
        dispatch_keeper_exn keeper_ctx ~name:"masc_keeper_up"
          ~args:
            (`Assoc
              [
                ("sandbox_profile", `String "docker");
                ("sandbox_image", `String "base");
                ("name", `String keeper_name);
                ("instructions", `String "Prefer metrics context truth");
                ("activation_mode", `String "on_demand");
              ])
      in
      Alcotest.(check bool) "keeper up ok" true ok;
      ignore
        (Keeper_keepalive.stop_keepalive_and_await
           ~base_path:config.base_path
           keeper_name);
      let meta =
        match Keeper_meta_store.read_meta config keeper_name with
        | Ok (Some meta) -> meta
        | Ok None -> Alcotest.fail "expected keeper meta"
        | Error err -> Alcotest.fail err
      in
      let updated_meta =
        {
          meta with
          runtime =
            {
              meta.runtime with
              usage =
                {
                  meta.runtime.usage with
                  last_input_tokens = 6_637_033;
                  last_total_tokens = 6_670_646;
                  last_usage_reported_at = Some 1_700_000_000.0;
                };
            };
        }
      in
      (match
         Keeper_owner_registry.commit_turn_runtime
           ~base_path:config.base_path
           ~keeper_name
           ~before:meta
           ~after:updated_meta
       with
       | Ok _ -> ()
       | Error error ->
         Alcotest.fail (Keeper_owner_registry.command_error_to_string error));
      let json =
        Operator_control.snapshot_json ~caller:operator_turn ~view:"summary"
          ~include_keepers:true ~include_messages:false
          config
      in
      let keeper =
        match
          Yojson.Safe.Util.(json |> member "keepers" |> member "items" |> to_list)
          |> List.find_opt (fun row ->
                 Yojson.Safe.Util.(row |> member "name" |> to_string) = keeper_name)
        with
        | Some keeper -> keeper
        | None -> Alcotest.fail "expected keeper in snapshot"
      in
      Alcotest.(check bool) "keeper row omits dead agent projection" false
        (match keeper with
         | `Assoc fields -> List.mem_assoc "agent" fields
         | _ -> true);
      Alcotest.(check bool) "keeper row carries current_task_id, null when none is held" true
        (match keeper with
         | `Assoc fields ->
           List.assoc_opt "current_task_id" fields = Some `Null
         | _ -> false);
      Alcotest.(check bool) "unowned ratio is ignored" true
        Yojson.Safe.Util.(keeper |> member "context_ratio" = `Null);
      Alcotest.(check bool) "unowned tokens are ignored" true
        Yojson.Safe.Util.(keeper |> member "context_tokens" = `Null);
      Alcotest.(check bool) "unowned max is ignored" true
        Yojson.Safe.Util.(keeper |> member "context_max" = `Null);
      Alcotest.(check bool) "unowned source is ignored" true
        Yojson.Safe.Util.(keeper |> member "context_source" = `Null);
      (* The workspace leaves both intervals at their shipped defaults. *)
      let check_intervals row ~keepalive_s ~snapshot_s =
        let check field expected =
          Alcotest.(check (float 0.0)) field (float_of_int expected)
            Yojson.Safe.Util.(row |> member field |> to_float)
        in
        check "keeper_keepalive_interval_s" keepalive_s;
        check "keeper_snapshot_interval_s" snapshot_s
      in
      check_intervals keeper
        ~keepalive_s:(Shipped_runtime_toml.int Env_config_keeper.KeeperKeepalive.interval_sec_toml_key)
        ~snapshot_s:(Shipped_runtime_toml.int Env_config_keeper.KeeperRuntime.snapshot_sec_toml_key);
      Alcotest.(check string) "missing owner remains explicit" "not_observed"
        Yojson.Safe.Util.(
          keeper
          |> member "context_metrics_unavailable"
          |> member "kind"
          |> to_string);
      Alcotest.(check int) "live last-turn usage remains separate" 6_637_033
        Yojson.Safe.Util.(
          keeper
          |> member "last_turn_usage"
          |> member "input_tokens"
          |> to_int);
      Keeper_registry.For_testing.clear ();
      (* A row read from disk also follows the active settings. Distinct values
         catch swapped fields even if both shipped defaults become equal. *)
      let keepalive_s = 317 and snapshot_s = 89 in
      let persisted_json =
        Masc_test_deps.with_file_owned_values
          [ Env_config_keeper.KeeperKeepalive.interval_sec_env, string_of_int keepalive_s
          ; Env_config_keeper.KeeperRuntime.snapshot_sec_env, string_of_int snapshot_s
          ]
          (fun () ->
            Operator_control.snapshot_json ~caller:operator_turn ~view:"summary"
              ~include_keepers:true ~include_messages:false config)
      in
      let persisted_keeper =
        match
          Yojson.Safe.Util.(
            persisted_json |> member "keepers" |> member "items" |> to_list)
          |> List.find_opt (fun row ->
                 Yojson.Safe.Util.(row |> member "name" |> to_string)
                 = keeper_name)
        with
        | Some keeper -> keeper
        | None -> Alcotest.fail "expected persisted keeper in snapshot"
      in
      check_intervals persisted_keeper ~keepalive_s ~snapshot_s;
      Alcotest.(check bool)
        "persisted token counters do not imply an observed last-turn usage"
        true
        Yojson.Safe.Util.(persisted_keeper |> member "last_turn_usage" = `Null))

(* RFC #52975 L1. The Keeper row takes the stored meta from the Keeper's Owner
   when the Owner stands for the meta file, and it is then the row the file
   gives. masc_keeper_up leaves an Owner whose memory holds what the Keeper
   declares; the snapshot stores none of that, so a row built from the Owner's
   own value would not be the file's row.

   An age is the read's own clock minus a time in the meta, so two reads
   never agree on one. The three ages are left out and every other field is
   compared. *)
let row_ages = [ "last_turn_ago_s"; "last_proactive_ago_s"; "last_activity_ago_s" ]

let test_keeper_row_from_the_owner_is_the_row_from_the_file () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      init_runtime_default_for_snapshot base_dir;
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      Masc_test_deps.write_sandbox_image_catalog ~base_path:base_dir
        [ "base", Masc_test_deps.live_sandbox_image_tag ];
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
       | Ok _ -> ()
       | Error error ->
         Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
      Masc_test_deps.with_server_root_switch ~sw @@ fun () ->
      let keeper_ctx : _ Keeper_tool_surface.context =
        {
          config;
          agent_name = "owner";
          sw;
          clock = Eio.Stdenv.clock env;
          proc_mgr = Some (Eio.Stdenv.process_mgr env);
          net = None;
          publication_recovery_provider =
            Masc_test_deps.publication_recovery_provider
              (publication_recovery_registry env sw config);
        }
      in
      let keeper_name = "row-source" in
      let ok, _ =
        dispatch_keeper_exn keeper_ctx ~name:"masc_keeper_up"
          ~args:
            (`Assoc
              [
                ("sandbox_profile", `String "docker");
                ("sandbox_image", `String "base");
                ("name", `String keeper_name);
                ("instructions", `String "Answer from the Owner");
                ("activation_mode", `String "on_demand");
              ])
      in
      Alcotest.(check bool) "keeper up ok" true ok;
      ignore
        (Keeper_keepalive.stop_keepalive_and_await
           ~base_path:config.base_path
           keeper_name);
      (* The registry would answer for the Keeper's live state from its own
         entry once the Owner is set aside. Neither read below has one. *)
      Keeper_registry.For_testing.clear ();
      let base_path = config.base_path in
      let owner =
        match Keeper_owner_registry.get ~base_path ~keeper_name with
        | Ok owner -> owner
        | Error error ->
          Alcotest.fail (Keeper_owner_registry.lookup_error_to_string error)
      in
      let stored =
        match Keeper_meta_store.read_meta config keeper_name with
        | Ok (Some meta) -> meta
        | Ok None -> Alcotest.fail "expected keeper meta"
        | Error err -> Alcotest.fail err
      in
      (match (Keeper_owner.projection owner).meta with
       | Some held ->
         Alcotest.(check bool)
           "the Owner holds an activation mode the snapshot does not store"
           false
           (held.activation_mode = stored.activation_mode)
       | None -> Alcotest.fail "the Owner holds no meta");
      let snapshot () =
        Operator_control.snapshot_json ~caller:operator_turn ~view:"summary"
          ~include_keepers:true ~include_messages:false
          config
      in
      let row () =
        match
          Yojson.Safe.Util.(snapshot () |> member "keepers" |> member "items" |> to_list)
          |> List.find_opt (fun row ->
                 Yojson.Safe.Util.(row |> member "name" |> to_string) = keeper_name)
        with
        | Some (`Assoc fields) ->
          Yojson.Safe.to_string
            (`Assoc (List.filter (fun (key, _) -> not (List.mem key row_ages)) fields))
        | Some _ | None -> Alcotest.fail "expected the keeper's row in the snapshot"
      in
      (* The Keepers the snapshot names as meant to keep running. The snapshot
         reads every configured Keeper's stored meta to name them (#53113). *)
      let persistent () =
        Yojson.Safe.Util.(
          snapshot () |> member "persistent_agents" |> member "items" |> to_list)
        |> List.map (fun item -> Yojson.Safe.Util.(item |> member "name" |> to_string))
      in
      Alcotest.(check (list string))
        "the Keeper is one the snapshot names as meant to keep running"
        [ keeper_name ]
        (persistent ());
      let from_owner = row () in
      Keeper_owner_projection.remove ~base_path ~keeper_name owner;
      let from_file =
        Fun.protect
          ~finally:(fun () ->
            Keeper_owner_projection.install ~base_path ~keeper_name owner)
          row
      in
      Alcotest.(check string)
        "the row from the Owner is the row from the file"
        from_file
        from_owner;
      (* The Owner stands for the file again. A row that still opened the
         meta file would not be this one: the file holds no snapshot now. *)
      Out_channel.with_open_bin
        (Keeper_types_profile.keeper_meta_path config keeper_name)
        (fun channel -> output_string channel "not a snapshot");
      (match Keeper_meta_store.read_meta config keeper_name with
       | Ok (Some _) ->
         Alcotest.fail "the meta file still reads, so the row below shows nothing"
       | Ok None | Error _ -> ());
      Alcotest.(check string)
        "the row of an owned Keeper needs no meta file"
        from_owner
        (row ());
      Alcotest.(check (list string))
        "naming the Keepers meant to keep running needs no meta file"
        [ keeper_name ]
        (persistent ()))

let health_projection_meta ~total_turns =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String "health-projection"
        ; "trace_id", `String "trace-health-projection"
        ; "total_turns", `Int total_turns
        ; "activation_mode", `String "autonomous"
        ])
  with
  | Ok meta -> meta
  | Error error -> Alcotest.fail error

let no_failure = Keeper_registry.No_failure_observed
let observed_failure = Keeper_registry.Failure_observed { since = None }

let health_projection_diagnostic ~total_turns ~phase ~failure =
  Keeper_status_runtime.keeper_diagnostic_json
    ~meta:(health_projection_meta ~total_turns)
    ~lifecycle:
      (Option.map
         (fun phase -> { Keeper_registry.Lifecycle_reading.phase; failure })
         phase)
    ~reply:Reply_not_read
    ~now_ts:(Unix.gettimeofday ())

(* Health is a projection of the phase, the failure observation and the turn
   history: a phase that admits no turn reads offline, a phase that admits
   one reads failing while a failure observation is present whatever its
   history, and otherwise reads idle before its first turn and healthy after
   it. Nothing on disk is read for it. *)
let test_diagnostic_health_is_a_projection_of_phase_and_turns () =
  let open Yojson.Safe.Util in
  let health ~total_turns ~phase ~failure =
    health_projection_diagnostic ~total_turns ~phase ~failure
    |> member "health_state"
    |> to_string
  in
  Alcotest.(check string) "a keeper with no registry entry reads offline"
    "offline"
    (health ~total_turns:1 ~phase:None ~failure:no_failure);
  Alcotest.(check string) "running without a turn yet reads idle" "idle"
    (health ~total_turns:0 ~phase:(Some Keeper_state_machine.Running) ~failure:no_failure);
  Alcotest.(check string) "running with a turn behind it reads healthy"
    "healthy"
    (health ~total_turns:1 ~phase:(Some Keeper_state_machine.Running) ~failure:no_failure);
  List.iter
    (fun (phase, total_turns) ->
      Alcotest.(check string)
        (Printf.sprintf "%s with a failure observation and %d turns reads failing"
           (Keeper_state_machine.phase_to_string phase) total_turns)
        "failing"
        (health ~total_turns ~phase:(Some phase) ~failure:observed_failure))
    [ Keeper_state_machine.Running, 0; Keeper_state_machine.Running, 1 ];
  (* Every phase, so the enumeration in the projection and the state
     machine's own [can_execute_turn] cannot drift apart: offline is exactly
     the phases that admit no turn, and the published [keepalive_running]
     is that same answer. *)
  List.iter
    (fun phase ->
      let label = Keeper_state_machine.phase_to_string phase in
      let admits_turn = Keeper_state_machine.can_execute_turn phase in
      let diagnostic =
        health_projection_diagnostic ~total_turns:1 ~phase:(Some phase)
          ~failure:no_failure
      in
      Alcotest.(check bool)
        (label ^ " reads offline exactly when it admits no turn")
        (not admits_turn)
        (String.equal
           (diagnostic |> member "health_state" |> to_string)
           "offline");
      Alcotest.(check bool)
        (label ^ " publishes keepalive_running as the phase answers it")
        admits_turn
        (diagnostic |> member "keepalive_running" |> to_bool))
    Keeper_state_machine.all_phases

(* A failing keeper is told to read its error first: a failure observation says
   its turns fail, not that a restart fixes them. Its restart stays available,
   because the operator's keeper_recover action skips only keepers whose
   diagnostic is not [recoverable]. The same keeper with no failure observation
   is the contrast: it is sent a message and nothing about its history makes it
   recoverable. *)
let test_failing_keeper_is_probed_and_stays_recoverable () =
  let open Yojson.Safe.Util in
  let failing =
    health_projection_diagnostic ~total_turns:4
      ~phase:(Some Keeper_state_machine.Running) ~failure:observed_failure
  in
  let running =
    health_projection_diagnostic ~total_turns:4
      ~phase:(Some Keeper_state_machine.Running) ~failure:no_failure
  in
  Alcotest.(check string) "a failing keeper's next action is probe"
    "probe"
    (failing |> member "next_action_path" |> to_string);
  Alcotest.(check bool) "a failing keeper is still recoverable" true
    (failing |> member "recoverable" |> to_bool);
  Alcotest.(check bool) "its keepalive is still running" true
    (failing |> member "keepalive_running" |> to_bool);
  Alcotest.(check string) "the same keeper in Running is sent a message"
    "direct_message"
    (running |> member "next_action_path" |> to_string);
  Alcotest.(check bool) "and is not recoverable" false
    (running |> member "recoverable" |> to_bool)

let test_snapshot_has_expected_sections () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      ignore (Masc_test_deps.add_task config ~title:"operator backlog" ~priority:2 ~description:"");
      ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"owner" ~content:"operator snapshot seed");
      let json = Operator_control.snapshot_json ~caller:operator_turn config in
      let root = Yojson.Safe.Util.member "workspace" json in
      Alcotest.(check bool) "root block present" true
        (root <> `Null);
      Alcotest.(check bool) "root initialized" true
        Yojson.Safe.Util.(root |> member "initialized" |> to_bool);
      Alcotest.(check bool) "project nonempty" true
        (String.trim Yojson.Safe.Util.(root |> member "project" |> to_string) <> "");
      Alcotest.(check bool) "sessions absent" true
        (Yojson.Safe.Util.member "sessions" json = `Null);
      Alcotest.(check bool) "keepers present" true
        (Yojson.Safe.Util.member "keepers" json <> `Null);
      Alcotest.(check bool) "recent_messages present" true
        (Yojson.Safe.Util.member "recent_messages" json <> `Null);
      Alcotest.(check bool) "pending-confirm envelope present" true
        (Yojson.Safe.Util.member "pending_confirm_envelope" json <> `Null);
      Alcotest.(check bool) "trace_id present" true
        (json |> Yojson.Safe.Util.member "trace_id" |> Yojson.Safe.Util.to_string
       <> "");
      Alcotest.(check string) "server profile" "operator_remote_v1"
        (json |> Yojson.Safe.Util.member "server_profile"
         |> Yojson.Safe.Util.member "name" |> Yojson.Safe.Util.to_string);
      Alcotest.(check bool) "attention summary present" true
        (Yojson.Safe.Util.member "attention_summary" json <> `Null);
      let inference = Yojson.Safe.Util.member "inference_inflight" json in
      Alcotest.(check bool) "inference observation present" true
        (inference <> `Null);
      Alcotest.(check string) "inference boundary owner" "agent_core_runtime"
        Yojson.Safe.Util.(inference |> member "boundary_owner" |> to_string);
      Alcotest.(check int) "no inference active" 0
        Yojson.Safe.Util.(inference |> member "active" |> to_int);
      Alcotest.(check bool) "no MASC-owned inference capacity" true
        (Yojson.Safe.Util.member "max_concurrent" inference = `Null);
      Alcotest.(check bool) "recent_actions list present" true
        (match Yojson.Safe.Util.member "recent_actions" json with
        | `List _ -> true
        | _ -> false))

let test_snapshot_summary_view_excludes_retired_command_plane () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      let json =
        Operator_control.snapshot_json ~caller:operator_turn ~view:"summary"
          ~include_messages:false
          config
      in
      Alcotest.(check bool) "command_plane field absent" true
        (not (List.mem_assoc "command_plane"
           Yojson.Safe.Util.(to_assoc json)));
      Alcotest.(check bool) "swarm_status omitted" true
        (Yojson.Safe.Util.member "swarm_status" json = `Null);
      Alcotest.(check bool) "attention summary still present" true
        (Yojson.Safe.Util.member "attention_summary" json <> `Null))

let assert_snapshot_rejects_pending_confirm_store store_json =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      Workspace_utils.mkdir_p (Operator_control.operator_dir config);
      (match
         Workspace_utils.write_json_result config
           (Operator_control.pending_confirms_path config)
           store_json
       with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      match
        Operator_control.snapshot_json ~caller:operator_turn config
      with
      | _ -> Alcotest.fail "malformed pending-confirm store must reject snapshot"
      | exception Operator_control.Store_error _ -> ())

let test_snapshot_rejects_non_list_pending_confirm_store () =
  assert_snapshot_rejects_pending_confirm_store (`Assoc [])

let test_snapshot_rejects_pending_confirm_without_confirm_token () =
  assert_snapshot_rejects_pending_confirm_store
    (`List
      [ `Assoc
          [ "trace_id", `String "trace-missing-token"
          ; "actor", `String "operator"
          ; "action_type", `String "broadcast"
          ; "target_type", `String "workspace"
          ; "target_id", `Null
          ; "payload", `Assoc []
          ; "delegated_tool", `String "masc_broadcast"
          ; "created_at", `String "2026-08-08T00:00:00Z"
          ; "expires_at", `Null
          ]
      ])

let test_snapshot_rejects_pending_confirm_with_invalid_timestamp () =
  assert_snapshot_rejects_pending_confirm_store
    (`List
      [ `Assoc
          [ "confirm_token", `String "confirm-invalid-time"
          ; "trace_id", `String "trace-invalid-time"
          ; "actor", `String "operator"
          ; "action_type", `String "broadcast"
          ; "target_type", `String "workspace"
          ; "target_id", `Null
          ; "payload", `Assoc []
          ; "delegated_tool", `String "masc_broadcast"
          ; "created_at", `String "not-a-timestamp"
          ; "expires_at", `Null
          ]
      ])

(* The identity fields come from the record that defines them, the way the
   other row builders in this suite take them. *)
let turn_row tools =
  Yojson.Safe.to_string
    (`Assoc
       (Keeper_metrics_record.fields Keeper_metrics_record.Turn
        @ [ "tools_used", `List (List.map (fun t -> `String t) tools)
          ; "tool_call_count", `Int (List.length tools)
          ; "ts", `String "2026-12-23T00:00:00Z"
          ]))
;;

(* The briefing ([current_work]) and the execution surface ([focus]) read
   [current_task_id] off a snapshot row; a row without the key showed every
   keeper as holding nothing (#31726). *)
let meta_holding ?current_task_id () =
  let task_field =
    match current_task_id with
    | Some id -> [ "current_task_id", `String id ]
    | None -> []
  in
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        ([ "name", `String "holds-a-task"
         ; "trace_id", `String "trace-holds-a-task"
         ; "activation_mode", `String "autonomous"
         ]
         @ task_field))
  with
  | Ok meta -> meta
  | Error error -> Alcotest.fail error

let test_row_field_names_the_task_the_keeper_holds () =
  let key, value =
    Operator_control_snapshot_identity_fields.keeper_current_task_field
      (meta_holding ~current_task_id:"task-1844" ())
  in
  Alcotest.(check string) "the key readers look up" "current_task_id" key;
  Alcotest.(check string) "the held task" "task-1844"
    Yojson.Safe.Util.(value |> to_string)

let test_row_field_is_null_when_no_task_is_held () =
  let key, value =
    Operator_control_snapshot_identity_fields.keeper_current_task_field
      (meta_holding ())
  in
  Alcotest.(check string) "the key is still present" "current_task_id" key;
  Alcotest.(check bool) "null means none held" true (value = `Null)

(* One Keeper's row read alone, and the same row in a fleet read, see what was
   committed before they were asked: a turn decision, an approval request and a
   registry failure. *)
let test_a_trust_row_sees_the_last_commit () =
  Eio_main.run (fun env ->
    ensure_fs env;
    let previous_clock = Eio_context.get_clock_opt () in
    let mock_clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time mock_clock (Unix.gettimeofday ());
    let clock = (mock_clock :> float Eio.Time.clock_ty Eio.Resource.t) in
    Time_compat.set_clock clock;
    let dir = temp_dir () in
    let config = Workspace.default_config dir in
    let meta = health_projection_meta ~total_turns:1 in
    let entry = Keeper_registry.register_offline ~base_path:dir meta.name meta in
    Fun.protect ~finally:(fun () ->
      ignore (Keeper_registry.unregister_exact entry);
      (match previous_clock with
       | Some clock -> Time_compat.set_clock clock
       | None -> Time_compat.clear_clock ());
      cleanup_dir dir) (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      let profile_snapshot =
        Keeper_types_profile.read_keeper_profile_snapshot ~base_path:dir
      in
      let check_rows what expected read =
        let row, _ =
          Operator_control_snapshot_trust.fleet_rows ~keeper_names:[ meta.name ]
            ~profile_snapshot ~config
        in
        List.iter
          (fun (from, (observation : Dashboard_projection_read.observation)) ->
             Alcotest.(check (option string)) (what ^ ", " ^ from) expected
               (read observation.json))
          [ ( "read alone"
            , Operator_control_snapshot_trust.keeper_runtime_trust_observation
                ~words:true ~config ~meta )
          ; "read with the fleet", fst (row ~words:true ~meta)
          ]
      in
      let field section key json =
        match Yojson.Safe.Util.member section json with
        | `Null -> None
        | value -> Yojson.Safe.Util.(value |> member key |> to_string_option)
      in
      let terminal = field "latest_terminal_reason" "code" in
      let event = field "latest_causal_event" "kind" in
      check_rows "no decision yet" None terminal;
      Keeper_types_support.append_decision_record config meta.name
        (`Assoc
          [ "event", `String "turn"
          ; "trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
          ; "turn_id", `Int meta.runtime.last_turn_id
          ; "ts_unix", `Float (Time_compat.now ())
          ; "terminal_reason", `Assoc [ "code", `String "success" ]
          ]);
      check_rows "the decision" (Some "success") terminal;
      ignore
        (Keeper_approval.Audit.record ~base_path:dir ~event_type:Pending ~id:"live-audit"
           ~keeper_name:meta.name ~tool_name:"review" ~task_id:"observed-task" ());
      check_rows "the approval request" (Some "approval_requested") event;
      Keeper_registry.set_failure_reason ~base_path:dir meta.name
        (Some (Keeper_registry.Exception "actual registry failure"));
      check_rows "the registry failure" (Some "runtime_blocker") event))
;;

let tool_audit_row_field ?(words = true) read field =
  match
    List.assoc_opt field (Operator_control_snapshot_tool_audit.row_fields ~words read)
  with
  | Some json -> json
  | None -> Alcotest.failf "tool audit row has no %s field" field
;;

(* An audit that was read says so in the row. *)
let test_a_read_tool_audit_says_it_was_read () =
  Eio_main.run (fun env ->
    ensure_fs env;
    let dir = temp_dir () in
    let config = Workspace.default_config dir in
    let meta = health_projection_meta ~total_turns:1 in
    Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      Keeper_types_support.append_keeper_metrics config meta.name
        (Yojson.Safe.from_string (turn_row ["recorded-tool"]));
      let read = Operator_control_snapshot_tool_audit.read config meta in
      (match read with
       | Read audit ->
         Alcotest.(check (list string)) "the store holds the recorded tool"
           ["recorded-tool"] audit.latest_tool_names
       | Unreadable detail -> Alcotest.failf "readable store read as unreadable: %s" detail);
      Alcotest.(check string) "the row says the audit was read" "\"read\""
        (Yojson.Safe.to_string
           (tool_audit_row_field read Keeper_status_metrics.tool_audit_read_field))))
;;

let test_unreadable_metrics_store_is_not_an_empty_tool_audit () =
  Eio_main.run (fun env ->
    ensure_fs env;
    let dir = temp_dir () in
    let config = Workspace.default_config dir in
    let meta = health_projection_meta ~total_turns:1 in
    Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      let metrics_dir = Keeper_types_support.keeper_metrics_dir config meta.name in
      (* The store refuses a directory at a day file's path. *)
      Fs_compat.mkdir_p (Filename.concat (Filename.concat metrics_dir "2026-01") "01.jsonl");
      let read = Operator_control_snapshot_tool_audit.read config meta in
      (match read with
       | Unreadable _ -> ()
       | Read _ -> Alcotest.fail "an unreadable store read as a tool audit");
      Alcotest.(check string) "the row says the audit is unreadable" "\"unreadable\""
        (Yojson.Safe.to_string
           (tool_audit_row_field read Keeper_status_metrics.tool_audit_read_field));
      Alcotest.(check string) "the row does not publish a tool call count" "null"
        (Yojson.Safe.to_string (tool_audit_row_field read "latest_tool_call_count"));
      Alcotest.(check bool) "the row carries the read failure" true
        (match tool_audit_row_field read Keeper_status_metrics.tool_audit_read_error_field with
         | `String detail -> String.length detail > 0
         | _ -> false);
      Alcotest.(check string) "a reader who may not read the Keeper gets no detail" "null"
        (Yojson.Safe.to_string
           (tool_audit_row_field ~words:false read
              Keeper_status_metrics.tool_audit_read_error_field))))
;;

let test_unreadable_metrics_do_not_hide_the_keeper () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore previous_runtime;
      cleanup_dir dir)
    (fun () ->
      init_runtime_default_for_snapshot dir;
      let config = Workspace.default_config dir in
      ignore (Workspace.init config ~agent_name:None);
      let meta = health_projection_meta ~total_turns:1 in
      (match Keeper_meta_store.replace_snapshot config meta with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      let store = Keeper_types_support.keeper_metrics_store config meta.name in
      let day = Filename.concat (Dated_jsonl.base_dir store) "2026-11/19.jsonl" in
      Fs_compat.mkdir_p day;
      let open Yojson.Safe.Util in
      let keepers =
        Operator_control.snapshot_json ~caller:operator_turn ~view:"keepers" config
        |> member "keepers"
      in
      let row =
        match keepers |> member "items" |> to_list
              |> List.find_opt (fun item -> item |> member "name" = `String meta.name) with
        | Some row -> row
        | None -> Alcotest.fail "the metrics read failure hid the Keeper"
      in
      Alcotest.(check string) "the row says its tool audit was not read" "unreadable"
        (row |> member Keeper_status_metrics.tool_audit_read_field |> to_string);
      Alcotest.(check bool) "Keeper is not listed as unread" true
        (keepers |> member Keeper_snapshot_unread.section_field = `List []))
;;

let test_snapshot_names_the_ledger_and_the_backlog_it_could_not_read () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore previous_runtime;
    cleanup_dir dir) (fun () ->
    init_runtime_default_for_snapshot dir;
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let meta = { (health_projection_meta ~total_turns:1) with paused = true } in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let read () =
      Operator_control.snapshot_json ~caller:operator_turn ~view:"summary"
        ~include_messages:false config
    in
    let open Yojson.Safe.Util in
    let lists_the_keeper json =
      json |> member "keepers" |> member "items" |> to_list
      |> List.exists (fun row -> row |> member "name" = `String meta.name)
    in
    let ledger = Keeper_board_attention_candidate.ledger_path ~base_path:dir ~keeper_name:meta.name in
    (* The real store refuses a directory at its private JSONL file path. *)
    Fs_compat.mkdir_p ledger;
    let unreadable = read () in
    Alcotest.(check bool) "the readable Keeper stays in the body" true
      (lists_the_keeper unreadable);
    Alcotest.(check string) "the ledger failure is the status error" "ledger_unavailable"
      (unreadable |> member "board_attention_status" |> member "errors" |> to_list
       |> List.hd |> member "problem" |> member "kind" |> to_string);
    Unix.rmdir ledger;
    let status = read () |> member "board_attention_status" in
    Alcotest.(check bool) "the repaired ledger leaves no error" true
      (status |> member "errors" = `List []);
    (* The Keeper GET answers with the same row for one Keeper. *)
    let row_for status =
      status |> member "keepers" |> to_list
      |> List.find_opt (fun row -> member "keeper_name" row = `String meta.name)
    in
    let snapshot_row = row_for status in
    Alcotest.(check bool) "the snapshot lists the Keeper's status" true
      (Option.is_some snapshot_row);
    Alcotest.(check bool) "the snapshot row is the Keeper GET's row" true
      (snapshot_row
       = row_for
           Keeper_board_attention_status.(
             to_yojson (read ~base_path:dir ~keeper_names:[ meta.name ])));
    let backlog_path = Workspace.backlog_path config in
    let backlog_bytes = Fs_compat.load_file backlog_path in
    let save path bytes = match Fs_compat.save_file_atomic path bytes with
      | Ok () -> () | Error detail -> Alcotest.fail detail in
    save backlog_path "{not-json";
    save (backlog_path ^ ".last-good") "{not-json";
    let task_ownership_available json =
      json |> member "workspace" |> member "task_ownership" |> member "available" |> to_bool
    in
    let failed = read () in
    Alcotest.(check bool) "the workspace says its tasks were not read" false
      (task_ownership_available failed);
    Alcotest.(check bool) "a backlog failure keeps the Keeper" true (lists_the_keeper failed);
    save backlog_path backlog_bytes;
    Alcotest.(check bool) "the repaired backlog is read" true
      (task_ownership_available (read ())))
;;

let test_operator_snapshot_projects_effective_toml_declaration_fields () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  let config = Workspace.default_config dir in
  let keeper_name = "toml-overlay-keeper" in
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Runtime_config_commit.For_testing.restore previous_runtime;
      cleanup_dir dir)
    (fun () ->
      init_runtime_default_for_snapshot dir;
      ignore (Workspace.init config ~agent_name:None);
      let toml_path =
        Config_dir_resolver.keeper_toml_path_for_base_path
          ~base_path:config.Workspace.base_path
          keeper_name
      in
      Fs_compat.mkdir_p (Filename.dirname toml_path);
      Out_channel.with_open_text toml_path (fun channel ->
        output_string channel
          {|[keeper]
instructions = "TOML overlay verification"
activation_mode = "on_demand"
sandbox_profile = "microvm"
microvm_backend = "microsandbox"
sandbox_image = "base"
network_mode = "none"
|});
      let stored_meta =
        match
          Masc_test_deps.meta_of_json_fixture
            (`Assoc
              [ "name", `String keeper_name
              ; "trace_id", `String "trace-toml-overlay"
              ])
        with
        | Ok meta -> meta
        | Error err -> Alcotest.fail ("meta_of_json_fixture: " ^ err)
      in
      Alcotest.(check string) "fixture stored meta defaults activation_mode to autonomous"
        "autonomous"
        (Keeper_activation_mode.to_string stored_meta.activation_mode);
      (match Keeper_meta_store.replace_snapshot config stored_meta with
       | Ok () -> ()
       | Error err -> Alcotest.fail ("replace_snapshot: " ^ err));
      Keeper_registry.For_testing.clear ();
      let json =
        Operator_control.snapshot_json ~caller:operator_turn ~view:"summary"
          ~include_keepers:true
          ~include_messages:false
          config
      in
      let open Yojson.Safe.Util in
      let keeper =
        match
          json |> member "keepers" |> member "items" |> to_list
          |> List.find_opt (fun row -> row |> member "name" |> to_string = keeper_name)
        with
        | Some row -> row
        | None -> Alcotest.fail "expected keeper in operator snapshot"
      in
      Alcotest.(check string) "activation_mode overlaid from TOML"
        "on_demand"
        (keeper |> member "activation_mode" |> to_string);
      Alcotest.(check string) "runtime_trust execution sandbox_summary overlaid from TOML"
        "microvm / none"
        (keeper |> member "runtime_trust" |> member "execution" |> member "sandbox_summary" |> to_string))
;;

(* Workspace health is read off which severities are present, not off whether
   the list is non-empty: a purely informational row, such as a Keeper holding
   messages it has not answered yet, leaves the workspace ok, and a critical
   row is bad. *)
let test_workspace_health_reads_the_severities_present () =
  let row severity =
    { Operator_digest.kind = Operator_digest_types.Pending_confirm_waiting
    ; severity
    ; summary = "fixture row"
    ; target_type = Operator_action_constants.Workspace
    ; target_id = None
    ; actor = None
    ; evidence = `Assoc []
    }
  in
  let health severities =
    Operator_digest.health_from_attention_items (List.map row severities)
  in
  let open Operator_digest in
  Alcotest.(check string) "no rows is ok" "ok" (health []);
  Alcotest.(check string) "an informational row alone stays ok" "ok" (health [ Sev_info ]);
  Alcotest.(check string) "a warning row is warn" "warn" (health [ Sev_info; Sev_warn ]);
  Alcotest.(check string) "a critical row is bad, not warn" "bad" (health [ Sev_critical ]);
  Alcotest.(check string) "a bad row outranks a warning" "bad" (health [ Sev_warn; Sev_bad ]);
  Alcotest.(check bool) "info ranks under warn" true
    (severity_rank Sev_info < severity_rank Sev_warn)
;;

let current_keepers config =
  Operator_control.snapshot_json ~caller:operator_turn ~view:"keepers" config
  |> Yojson.Safe.Util.member "keepers"
;;

let test_keeper_probe_and_recovery_evidence () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let dir = temp_dir () in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () ->
    Keeper_registry.For_testing.clear ();
    Keeper_shutdown_intake_fence.For_testing.reset ();
    Runtime_config_commit.For_testing.restore previous_runtime;
    cleanup_dir dir) @@ fun () ->
  init_runtime_default_for_snapshot dir;
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  let base_dir = config.base_path in
  let meta = health_projection_meta ~total_turns:1 in
  let keeper_name = meta.name in
  Masc_test_rbac_fixture.with_fixture ~base_path:base_dir ~operator_keepers:[keeper_name]
  @@ fun _accounts ->
  let require = function Ok v -> v | Error e -> Alcotest.fail e in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base_dir
    [ "base", Masc_test_deps.live_sandbox_image_tag ];
  Masc_test_deps.declare_fixture_keeper ~base_path:base_dir
    ~sandbox_profile:(Some Keeper_types_profile.Docker) ~sandbox_image:"base" keeper_name;
  require (Keeper_meta_store.replace_snapshot config meta);
  let (_ : unit) = Operator_tool.force_link in
  ignore (Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config
          |> Result.map_error Keeper_owner_registry.install_error_to_string |> require);
  let dispatches = ref [] in
  let command = ref (fun ~name ->
    Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ()) in
  let dispatch ~name ~args:_ =
    dispatches := name :: !dispatches;
    Some (!command ~name)
  in
  let ctx = { (operator_ctx env sw config "operator") with delegated_dispatch = Some dispatch } in
  let open Yojson.Safe.Util in
  let confirm action =
    dispatches := [];
    let staged = require (Operator_control.action_json ctx
        (`Assoc [ "action_type", `String action; "target_type", `String "keeper";
                  "target_id", `String keeper_name; "payload", `Assoc [] ])) in
    let result =
      Operator_control.confirm_json ctx ~keeper_caller:operator_turn
        (`Assoc [ "confirm_token", member "confirm_token" staged; "decision", `String "confirm" ])
      |> Result.map_error Operator_control.confirm_error_to_string |> require
    in
    let logged =
      Operator_control_snapshot.recent_actions_json config |> to_list |> List.rev
      |> List.find (fun log -> member "trace_id" log = member "trace_id" staged)
    in
    let status = result |> member "status" |> to_string in
    Alcotest.(check string) "audit and result agree" status
      (logged |> member "result_status" |> to_string);
    status, result |> member "result" |> member "result"
  in
  let module Chat = Keeper_chat_store in
  let module Key = Keeper_chat_delivery_identity in
  let request name = Key.Operation (require (Key.Request_id.of_string name)) in
  let saved = function
    | Chat.Appended { row_id } | Chat.Already_present { row_id } -> row_id
  in
  let ask delivery_key =
    Chat.append_user_message_once ~base_dir ~keeper_name ~delivery_key ~content:"question"
      ~speaker:{ speaker_id = None; speaker_name = None; speaker_authority = Chat.Owner } ()
    |> require |> saved
  in
  let answer delivery_key =
    Chat.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key ~content:"answer" ()
    |> require |> saved
  in
  let read expected =
    let _, probe = confirm "keeper_probe" in
    let snapshot =
      current_keepers config |> member "items" |> to_list
      |> List.find (fun row -> member "name" row = `String keeper_name)
    in
    let sample source =
      let diagnostic = member "diagnostic" source in
      Alcotest.(check string) "latest request" expected
        (diagnostic |> member "last_reply_status" |> to_string);
      List.map (fun key -> member key diagnostic)
        ["last_reply_at"; "last_request_row_id"; "last_reply_row_id"]
    in
    let fields = sample probe in
    Alcotest.(check bool) "snapshot and probe read the same evidence" true
      (fields = sample snapshot);
    fields
  in
  ignore (read "never");
  let a = request "first" and b = request "second" in
  ignore (ask a);
  let asked = ask b in
  ignore (answer a);
  ignore (read "awaiting_reply");
  let replied = answer b in
  (match read "recorded" with
   | [ `Float _; `String user; `String reply ] ->
     Alcotest.(check (pair string string)) "evidence names both rows" (asked, replied) (user, reply)
   | _ -> Alcotest.fail "missing reply evidence");
  ignore (ask (Key.Workspace_message (require (Key.Request_id.of_string "context"))));
  ignore (ask (Key.Connector_message (require (Key.Request_id.of_string "conversation"))));
  ignore (read "recorded");
  let checkpoint = request "checkpoint" in
  ignore (ask checkpoint);
  ignore (require (Chat.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key:checkpoint
    ~content:"interrupted" ~blocks:[Keeper_chat_blocks.Status { kind = Continuation_checkpoint }] ()));
  ignore (read "no_visible_answer");
  (* A blank text is decodable, a completely absent payload is not a row. *)
  let blank = request "blank" in
  ignore (ask blank);
  ignore (require (Chat.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key:blank
    ~content:"   " ()));
  ignore (read "no_visible_answer");
  let hidden =
    Operator_control.snapshot_json ~caller:Keeper_access.Unresolved_turn ~view:"keepers" config
    |> member "keepers" |> member "items" |> to_list
    |> List.find (fun row -> member "name" row = `String keeper_name)
    |> member "diagnostic" |> to_assoc
  in
  Alcotest.(check bool) "a public row carries no private reply evidence" false
    (List.exists (fun name -> List.mem_assoc name hidden)
       ["last_reply_status"; "last_reply_at"; "last_request_row_id"; "last_reply_row_id"]);
  let failed = request "third" in
  ignore (ask failed);
  ignore (require (Chat.append_request_failure_once ~base_dir ~keeper_name ~delivery_key:failed
                     ~content:"provider unavailable" ()));
  ignore (read "failed");
  let path = Chat.chat_path ~base_dir ~keeper_name in
  require (Fs_compat.save_file_atomic path "{broken\n");
  ignore (read "unavailable");
  let recover expected recovered =
    let status, result = confirm "keeper_recover" in
    Alcotest.(check string) "recovery outcome" expected status;
    Alcotest.(check bool) "recovered only after observation" recovered
      (result |> member "recovered" |> to_bool)
  in
  recover "error" false;
  Alcotest.(check (list string)) "no live lane to stop" ["masc_keeper_up"] !dispatches;
  command := (fun ~name ->
    Tool_result.make_deferred ~tool_name:name ~start_time:(Tool_timing.start ()) ());
  recover "deferred" false;
  Alcotest.(check (list string)) "start accepted and pending"
    [ "masc_keeper_up" ] !dispatches;
  command := (fun ~name ->
    if String.equal name "masc_keeper_up" then (
      match Keeper_registry.register_restarting ~base_path:base_dir keeper_name meta with
      | Ok _ -> ()
      | Error _ -> Alcotest.fail "restart registration failed");
    Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ());
  recover "deferred" false;
  recover "deferred" false;
  Alcotest.(check (list string)) "an existing restart is not stopped" [] !dispatches;
  Keeper_registry.For_testing.unregister ~base_path:base_dir keeper_name;
  command := (fun ~name ->
    if String.equal name "masc_keeper_up" then
      ignore (Keeper_registry.For_testing.register ~base_path:base_dir keeper_name meta);
    Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ());
  recover "ok" true;
  recover "ok" false;
  Alcotest.(check (list string)) "no restart for a running keeper" [] !dispatches;
  let entry = Option.get (Keeper_registry.get ~base_path:base_dir keeper_name) in
  Alcotest.(check bool) "running lane has a failure" true
    (Keeper_registry.record_heartbeat_failure_exact entry ~consecutive:1);
  command := (fun ~name ->
    Alcotest.(check string) "accepted stop cannot start a new lane" "masc_keeper_down" name;
    let operation =
      Keeper_shutdown_prepare_join.prepare ~config ~entry
        ~request:{ actor = "operator"; cleanup_intent =
          { reason = Operator_stop_retain_meta; remove_session = false } }
      |> Result.map_error Keeper_shutdown_prepare_join.error_to_string |> require
    in
    Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ())
      ~data:(Keeper_turn_lifecycle.operation_json ~accepted:true operation) ());
  recover "deferred" false;
  Alcotest.(check (list string)) "one stop durably prepared, no start" ["masc_keeper_down"] !dispatches
;;

let test_reply_for_batched_member () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_dir) @@ fun () ->
  let module Store = Keeper_chat_operation_store in
  let module Queue = Keeper_chat_operation_queue in
  let module Id = Keeper_chat_operation.Operation_id in
  let module Key = Keeper_chat_delivery_identity in
  let module Chat = Keeper_chat_store in
  let require = function Ok value -> value | Error e -> Alcotest.fail e in
  let checked result = require (Result.map_error Store.error_to_string result) in
  let keeper_name = "batch-member" in
  let path = Store.path_for_keeper
      ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path:base_dir) ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  let leader = require (Id.of_string "batch-leader") and member = require (Id.of_string "batch-member") in
  let key id = Key.Operation (require (Key.Request_id.of_string (Id.to_string id))) in
  let store = checked (Store.open_or_create ~path) in
  let input text = `Assoc ["text", `String text] in
  Fun.protect ~finally:(fun () -> checked (Store.close store)) (fun () ->
    List.iter (fun operation_id ->
      ignore (checked (Queue.submit store ~now:1. ~operation_id
        ~source:(`Assoc ["kind", `String "dashboard"; "identity", `String "operator"])
        ~input:(input (Id.to_string operation_id)))))
      [leader; member];
    let batch _ _ = Ok (Some {Queue.members = [leader; member]; input = input "combined"}) in
    ignore (checked (Queue.claim_next ~batch store ~now:2.) |> Option.get));
  let id = function Chat.Appended {row_id} | Chat.Already_present {row_id} -> row_id in
  let ask operation =
    require (Chat.append_user_message_once ~base_dir ~keeper_name ~delivery_key:(key operation)
      ~content:(Id.to_string operation)
      ~speaker:{ speaker_id=None; speaker_name=None; speaker_authority=Chat.Owner } ()) |> id
  in
  ignore (ask leader);
  let expected_request = ask member in
  let expected_reply = require (Chat.append_assistant_message_once ~base_dir ~keeper_name
      ~delivery_key:(key leader) ~content:"one answer for the batch" ()) |> id in
  match Operator_keeper_reply.read ~scope:Probe ~base_dir ~keeper_name with
  | Keeper_status_runtime.Reply_recorded { request_row; reply_row; _ } ->
    Alcotest.(check (pair string string)) "member links to its execution's reply"
      (expected_request, expected_reply) (request_row, reply_row)
  | _ -> Alcotest.fail "the accepted member did not find its batch reply"
;;

let unread_keepers keepers =
  let open Yojson.Safe.Util in
  keepers
  |> member Keeper_snapshot_unread.section_field
  |> to_list
  |> List.map (fun row -> row |> member "name" |> to_string, row |> member "reason" |> to_string)
;;

(* The metadata file keeps any finite time. The row writes it as a date, and
   this one is past the last year the calendar can name. *)
let whose_row_raises (meta : Keeper_meta_contract.keeper_meta) =
  let usage, (_ : Keeper_usage_resolution.cursor option) =
    Keeper_usage_resolution.resolve
      ~cursor:None
      ~basis:Keeper_usage_resolution.Per_request
      ~observation:
        (Some
           { Keeper_usage_resolution.input_tokens = 1
           ; output_tokens = 1
           ; cache_creation_input_tokens = None
           ; cache_read_input_tokens = None
           ; cost_usd = None
           })
      ~observed_at:1e18
  in
  let meta =
    { meta with runtime = { meta.runtime with last_usage_resolution = Some usage } }
  in
  (match Keeper_context_observation_projection.last_turn_usage_json_of_meta meta with
   | exception Unix.Unix_error _ -> ()
   | (_ : Yojson.Safe.t) -> Alcotest.fail "building this row does not raise");
  meta
;;

(* #38090: a Keeper whose row raised was dropped from [items] with one log
   line, and a fleet that had lost it read as a smaller fleet. *)
let test_a_keeper_whose_row_raises_is_reported_unread () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let meta = whose_row_raises (health_projection_meta ~total_turns:1) in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let keepers = current_keepers config in
    Alcotest.(check (list (pair string string)))
      "the Keeper is named as unread" [ meta.name, "row_raised" ] (unread_keepers keepers);
    (* The list itself read, so the empty list beside it is a reading. *)
    Alcotest.(check bool) "the directory listed" true
      Yojson.Safe.Util.(
        keepers |> member Keeper_snapshot_unread.listing_field
        = Keeper_snapshot_unread.(listing_to_json Listed)))
;;

(* Before a model is chosen the Keeper is there all the same, and its row says
   that it has no runtime. *)
let test_a_keeper_without_a_runtime_keeps_its_row () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let meta = health_projection_meta ~total_turns:1 in
    (* The cases of this suite that load a runtime come after this one. *)
    Alcotest.(check (option string)) "the Keeper has no runtime" None
      (Keeper_meta_contract.runtime_route_of_keeper_name meta.name);
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let keepers = current_keepers config in
    Alcotest.(check (list (pair string string))) "no Keeper is unread" []
      (unread_keepers keepers);
    let open Yojson.Safe.Util in
    match
      keepers |> member "items" |> to_list
      |> List.find_opt (fun row -> row |> member "name" = `String meta.name)
    with
    | None -> Alcotest.fail "the Keeper is missing from the rows"
    | Some row ->
      Alcotest.(check (option string)) "the row names no runtime" None
        (row |> member "runtime_id" |> to_string_option))
;;

(* Everyone who reads the snapshot or the digest learns which Keeper is blocked
   and by what kind of fault, and which Keeper has no row. What the fault says,
   and what the file that did not read says, is for who may read that Keeper: an
   administrator for an Operator Keeper, the owner for a personal one. *)
let test_a_faults_words_are_for_who_may_read_the_keeper () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Runtime_config_commit.For_testing.restore previous_runtime;
      cleanup_dir dir)
    (fun () ->
      init_runtime_default_for_snapshot dir;
      let config = Workspace.default_config dir in
      ignore (Workspace.init config ~agent_name:None);
      let operators = "operators" and personal = "personal" and unread = "unread" in
      Masc_test_rbac_fixture.with_fixture
        ~base_path:config.base_path
        ~operator_keepers:[ operators; unread ]
      @@ fun (accounts : Masc_test_rbac_fixture.t) ->
      Masc_test_rbac_fixture.create_person_keeper accounts
        ~owner:accounts.worker_user_id ~keeper_id:personal ~engine_name:personal;
      let saved = function
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail
      in
      let block name fault =
        let meta =
          match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
          | Ok meta -> meta
          | Error detail -> Alcotest.fail detail
        in
        saved (Keeper_meta_store.replace_snapshot config meta);
        ignore
          (Keeper_registry.register_offline ~base_path:config.base_path name meta
           : Keeper_registry.registry_entry);
        Keeper_registry.set_failure_reason ~base_path:config.base_path name
          (Some (Keeper_registry.Exception fault))
      in
      let operators_fault = "the ladder to the quartz lantern broke" in
      let persons_fault = "the tide took the paper boat" in
      let unread_text = "a heron waits on the pier" in
      let metadata = Keeper_types_profile.keeper_meta_path config in
      block operators operators_fault;
      block personal persons_fault;
      saved (Fs_compat.save_file_atomic (metadata unread) unread_text);
      let session user role =
        Keeper_access.Caller
          { (Masc_test_deps.operator_caller ()) with
            Auth_gate.principal = Authz_types.Principal.Human user
          ; role
          }
      in
      let administrator = session accounts.admin_user_id Masc_domain.Admin in
      let owner = session accounts.worker_user_id Masc_domain.Worker in
      let snapshot caller = Operator_control.snapshot_json ~caller ~view:"keepers" config in
      let digest caller =
        match Operator_control.digest_json ~caller config with
        | Ok json -> json
        | Error detail -> Alcotest.fail detail
      in
      let check_quotes what read caller expected =
        let answer = Yojson.Safe.to_string (read caller) in
        Alcotest.(check (list string)) what expected
          (List.filter (String_util.contains_substring answer)
             [ operators_fault; persons_fault; unread_text ])
      in
      check_quotes "an administrator's snapshot" snapshot administrator
        [ operators_fault; unread_text ];
      check_quotes "the owner's snapshot" snapshot owner [ persons_fault ];
      check_quotes "an administrator's digest" digest administrator [ operators_fault ];
      check_quotes "the owner's digest" digest owner [ persons_fault ];
      let open Yojson.Safe.Util in
      List.iter
        (fun caller ->
           let keepers = snapshot caller |> member "keepers" in
           Alcotest.(check (list (pair string string))) "every reader learns the kind of fault"
             [ operators, "exception"; personal, "exception" ]
             (keepers |> member "items" |> to_list
              |> List.map (fun row ->
                ( row |> member "name" |> to_string
                , row |> member "runtime_blocker_class" |> to_string )));
           Alcotest.(check (list (pair string string))) "every reader learns who has no row"
             [ unread, "meta_read_failed" ] (unread_keepers keepers);
           Alcotest.(check (list string)) "every reader learns who needs attention"
             [ operators; personal ]
             (digest caller |> member "attention_items" |> to_list
              |> List.map (fun item -> item |> member "target_id" |> to_string)))
        [ administrator; owner ];
      (* A copied metadata file still names the Keeper it was written for, and
         the row made from it quotes that Keeper. *)
      let copy_operators_metadata () =
        saved
          (Fs_compat.save_file_atomic (metadata personal)
             (Fs_compat.load_file (metadata operators)))
      in
      copy_operators_metadata ();
      check_quotes "the owner's snapshot after the copy" snapshot owner [];
      check_quotes "the owner's digest after the copy" digest owner [];
      (* What is raised while that row is made is about that Keeper too. A
         registered Keeper's row reads the metadata it was registered with. *)
      Keeper_registry.For_testing.clear ();
      (match Keeper_meta_store.read_meta config operators with
       | Ok (Some meta) -> saved (Keeper_meta_store.replace_snapshot config (whose_row_raises meta))
       | Ok None -> Alcotest.fail "the Operator Keeper has no metadata"
       | Error detail -> Alcotest.fail detail);
      copy_operators_metadata ();
      let raised caller =
        match
          snapshot caller |> member "keepers"
          |> member Keeper_snapshot_unread.section_field |> to_list
          |> List.find_opt (fun entry -> entry |> member "name" |> to_string = personal)
        with
        | Some entry -> entry |> member "detail" |> to_string
        | None -> Alcotest.fail "the row of the copied metadata did not raise"
      in
      let stranger = raised Keeper_access.Unresolved_turn in
      Alcotest.(check string) "the owner is told what a stranger is told" stranger
        (raised owner);
      Alcotest.(check bool) "an administrator is told what was raised" false
        (String.equal stranger (raised administrator)))
;;

let latest_ring_seq () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.Log.Ring.seq
  | [] -> -1
;;

let dashboard_log_messages ~since_seq =
  Log.Ring.recent ~limit:Log.Ring.capacity ~module_filter:"Dashboard" ~since_seq ()
  |> List.map (fun (entry : Log.Ring.entry) -> entry.Log.Ring.message)
;;

(* Shared Dashboard logs emit only stable failure classifications, never raw
   Keeper failure text or unreadable file bytes, while authorized diagnostic
   paths retain original details. *)
let test_shared_logs_emit_failure_classification_without_raw_details () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Runtime_config_commit.For_testing.restore previous_runtime;
      cleanup_dir dir)
    (fun () ->
      init_runtime_default_for_snapshot dir;
      let config = Workspace.default_config dir in
      ignore (Workspace.init config ~agent_name:None);
      let unread_meta_keeper = "unread-meta" in
      let unread_queue_keeper = "unread-queue" in
      let row_raise_keeper = "row-raise" in
      Masc_test_rbac_fixture.with_fixture
        ~base_path:config.base_path
        ~operator_keepers:[ unread_meta_keeper; row_raise_keeper ]
      @@ fun (accounts : Masc_test_rbac_fixture.t) ->
      Masc_test_rbac_fixture.create_person_keeper accounts
        ~owner:accounts.worker_user_id
        ~keeper_id:unread_queue_keeper
        ~engine_name:unread_queue_keeper;
      let saved = function
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail
      in
      let meta_secret = "heron-metadata-secret-token" in
      let queue_secret = "lantern-queue-secret-token" in
      let trust_secret = "quartz-trust-secret-token" in
      let metadata = Keeper_types_profile.keeper_meta_path config in
      saved (Fs_compat.save_file_atomic (metadata unread_meta_keeper) meta_secret);
      let make_meta name =
        match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
        | Ok meta -> meta
        | Error detail -> Alcotest.fail detail
      in
      let queue_meta = make_meta unread_queue_keeper in
      let row_raise_meta = make_meta row_raise_keeper in
      saved (Keeper_meta_store.replace_snapshot config queue_meta);
      saved (Keeper_meta_store.replace_snapshot config row_raise_meta);
      let queue_snapshot_path =
        Filename.concat
          (Filename.concat
             (Common.keepers_runtime_dir_of_base ~base_path:config.base_path)
             unread_queue_keeper)
          Keeper_event_queue_persistence.snapshot_filename
      in
      Fs_compat.mkdir_p (Filename.dirname queue_snapshot_path);
      saved (Fs_compat.save_file_atomic queue_snapshot_path queue_secret);
      let session user role =
        Keeper_access.Caller
          { (Masc_test_deps.operator_caller ()) with
            Auth_gate.principal = Authz_types.Principal.Human user
          ; role
          }
      in
      let administrator = session accounts.admin_user_id Masc_domain.Admin in
      let owner = session accounts.worker_user_id Masc_domain.Worker in
      (* 1. Digest shared logs classify unreadable metadata and event-queue
         errors without quoting raw file contents. *)
      let since_digest = latest_ring_seq () in
      let digest_json =
        match Operator_control.digest_json ~caller:owner config with
        | Ok json -> json
        | Error detail -> Alcotest.fail detail
      in
      let digest_read_errors =
        Yojson.Safe.Util.(digest_json |> member "read_errors" |> to_list |> List.map to_string)
      in
      Alcotest.(check bool) "digest names unreadable metadata" true
        (List.mem (Printf.sprintf "Keeper %s metadata" unread_meta_keeper) digest_read_errors);
      Alcotest.(check bool) "digest names unreadable event queue" true
        (List.mem (Printf.sprintf "Keeper %s event queue" unread_queue_keeper) digest_read_errors);
      let digest_logs = dashboard_log_messages ~since_seq:since_digest in
      Alcotest.(check bool) "digest shared log classifies metadata read failure" true
        (List.exists
           (fun msg ->
              String_util.contains_substring msg
                (Printf.sprintf "operator digest: Keeper %s metadata did not read (meta_read_failed, count=1)"
                   unread_meta_keeper))
           digest_logs);
      Alcotest.(check bool) "digest shared log classifies event-queue read failure" true
        (List.exists
           (fun msg ->
              String_util.contains_substring msg
                (Printf.sprintf "operator digest: Keeper %s event queue did not read (event_queue_read_failed, count=1)"
                   unread_queue_keeper))
           digest_logs);
      Alcotest.(check bool) "digest shared log omits raw metadata content" false
        (List.exists (fun msg -> String_util.contains_substring msg meta_secret) digest_logs);
      Alcotest.(check bool) "digest shared log omits raw event-queue content" false
        (List.exists (fun msg -> String_util.contains_substring msg queue_secret) digest_logs);
      (* 2. Compact trust failure logs only stable exception class while
         preserving raw detail only when [words=true]. *)
      let since_trust = latest_ring_seq () in
      let failing_source ~meta:_ = failwith trust_secret in
      let obs_authorized, _ =
        Operator_control_snapshot_trust.observe_row
          ~words:true ~source:failing_source ~config ~meta:queue_meta
      in
      let obs_unauthorized, _ =
        Operator_control_snapshot_trust.observe_row
          ~words:false ~source:failing_source ~config ~meta:queue_meta
      in
      (match obs_authorized.completeness with
       | Dashboard_projection_read.Partial detail ->
         Alcotest.(check bool) "authorized trust diagnostic retains raw detail" true
           (String_util.contains_substring detail trust_secret)
       | Dashboard_projection_read.Complete ->
         Alcotest.fail "expected Partial completeness for failing trust source");
      (match obs_unauthorized.completeness with
       | Dashboard_projection_read.Partial detail ->
         Alcotest.(check bool) "unauthorized trust diagnostic omits raw detail" false
           (String_util.contains_substring detail trust_secret)
       | Dashboard_projection_read.Complete ->
         Alcotest.fail "expected Partial completeness for unauthorized failing trust source");
      let trust_logs = dashboard_log_messages ~since_seq:since_trust in
      Alcotest.(check bool) "trust shared log classifies exception" true
        (List.exists
           (fun msg ->
              String_util.contains_substring msg
                (Printf.sprintf "operator snapshot trust compact failed for keeper %s: Failure"
                   unread_queue_keeper))
           trust_logs);
      Alcotest.(check bool) "trust shared log omits raw exception text" false
        (List.exists (fun msg -> String_util.contains_substring msg trust_secret) trust_logs);
      (* 3. keepers_json fiber error logs stable exception classification while
         keeping original details only for an authorized reader's snapshot. *)
      saved (Keeper_meta_store.replace_snapshot config (whose_row_raises row_raise_meta));
      let since_snapshot = latest_ring_seq () in
      let snapshot_unread_detail caller =
        let open Yojson.Safe.Util in
        match
          Operator_control.snapshot_json ~caller ~view:"keepers" config
          |> member "keepers"
          |> member Keeper_snapshot_unread.section_field
          |> to_list
          |> List.find_opt (fun entry -> entry |> member "name" |> to_string = row_raise_keeper)
        with
        | Some entry -> entry |> member "detail" |> to_string
        | None -> Alcotest.fail "expected row_raise_keeper to be reported unread"
      in
      let unauthorized_detail = snapshot_unread_detail owner in
      let authorized_detail = snapshot_unread_detail administrator in
      Alcotest.(check bool) "authorized snapshot retains original fiber exception detail" false
        (String.equal unauthorized_detail authorized_detail);
      let snapshot_logs = dashboard_log_messages ~since_seq:since_snapshot in
      Alcotest.(check bool) "snapshot fiber shared log classifies exception" true
        (List.exists
           (fun msg ->
              String_util.contains_substring msg
                (Printf.sprintf "keepers_json fiber error (%s): Unix.Unix_error" row_raise_keeper))
           snapshot_logs);
      Alcotest.(check bool) "snapshot fiber shared log omits raw exception text" false
        (List.exists
           (fun msg -> String_util.contains_substring msg authorized_detail)
           snapshot_logs))
;;

let test_an_unread_metadata_file_keeps_the_other_rows () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    (* Declared in the config folder and never booted: a declaration row. *)
    let declare name =
      Workspace_utils.mkdir_p (Workspace.keepers_runtime_dir config);
      let declarations =
        Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
      in
      Workspace_utils.mkdir_p declarations;
      Out_channel.with_open_bin (Filename.concat declarations (name ^ ".toml")) (fun out ->
        output_string out
          "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"docker\"\n\
           sandbox_image = \"base\"\ninstructions = \"Help the operator.\"\n")
    in
    declare "readable-declaration";
    declare "unread-metadata";
    let broken = Keeper_types_profile.keeper_meta_path config "unread-metadata" in
    let with_metadata content =
      (match Fs_compat.save_file_atomic broken content with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      current_keepers config
    in
    Alcotest.(check (list (pair string string)))
      "a file of another format is unread, not gone"
      [ "unread-metadata", "meta_read_failed" ]
      (unread_keepers (with_metadata "{}"));
    let partial = with_metadata "{" in
    Alcotest.(check (list (pair string string)))
      "the unread Keeper is named" [ "unread-metadata", "meta_read_failed" ]
      (unread_keepers partial);
    let open Yojson.Safe.Util in
    (match
       partial |> member "items" |> to_list
       |> List.find_opt (fun row -> row |> member "name" = `String "readable-declaration")
     with
     | Some row ->
       Alcotest.(check bool) "the readable declaration stays a declaration" true
         (row |> member "declaration_only" |> to_bool)
     | None -> Alcotest.fail "the unread Keeper hid the readable declaration");
    Sys.remove broken;
    Alcotest.(check (list (pair string string)))
      "nothing is unread after the repair" [] (unread_keepers (current_keepers config)))
;;

let () =
  Alcotest.run
    "operator_control_snapshot"
    [
      ( "fleet reading"
      , [ Alcotest.test_case "workspace health reads the severities present" `Quick
            test_workspace_health_reads_the_severities_present
        ; Alcotest.test_case "a Keeper whose row raises is reported unread" `Quick
            test_a_keeper_whose_row_raises_is_reported_unread
        ; Alcotest.test_case "a Keeper without a runtime keeps its row" `Quick
            test_a_keeper_without_a_runtime_keeps_its_row
        ; Alcotest.test_case "a fault's words are for who may read the Keeper" `Quick
            test_a_faults_words_are_for_who_may_read_the_keeper
        ; Alcotest.test_case "shared logs emit failure classification without raw details" `Quick
            test_shared_logs_emit_failure_classification_without_raw_details
        ; Alcotest.test_case "an unread metadata file keeps the other rows" `Quick
            test_an_unread_metadata_file_keeps_the_other_rows
        ] );
      ( "keeper declaration overlay"
      , [ Alcotest.test_case "snapshot overlays TOML declaration defaults onto stored meta" `Quick
            test_operator_snapshot_projects_effective_toml_declaration_fields
        ] );
      ( "source reads"
      , [ Alcotest.test_case "a trust row sees the last commit" `Quick
            test_a_trust_row_sees_the_last_commit
        ; Alcotest.test_case "a read tool audit says it was read" `Quick
            test_a_read_tool_audit_says_it_was_read
        ; Alcotest.test_case "an unreadable metrics store is not an empty tool audit" `Quick
            test_unreadable_metrics_store_is_not_an_empty_tool_audit
        ; Alcotest.test_case "an unreadable metrics store does not hide the Keeper" `Quick
            test_unreadable_metrics_do_not_hide_the_keeper
        ; Alcotest.test_case "the snapshot names the ledger and the backlog it could not read" `Quick
            test_snapshot_names_the_ledger_and_the_backlog_it_could_not_read
        ] );
      ( "runtime status"
      , [
          Alcotest.test_case
            "diagnostic health is a projection of phase and turns"
            `Quick
            test_diagnostic_health_is_a_projection_of_phase_and_turns;
          Alcotest.test_case "probe and recovery use recorded evidence" `Quick
            test_keeper_probe_and_recovery_evidence;
          Alcotest.test_case "a batched request shares the leader reply" `Quick test_reply_for_batched_member;
          Alcotest.test_case
            "a failing keeper is probed and stays recoverable"
            `Quick
            test_failing_keeper_is_probed_and_stays_recoverable;
        ] );
      ( "context metrics ledger"
      , [ Alcotest.test_case
            "last-turn usage does not create context"
            `Quick
            test_usage_does_not_create_context_snapshot
        ; Alcotest.test_case
            "snapshot keeps context unobserved and usage separate"
            `Quick
            test_snapshot_keeps_context_unobserved_and_usage_separate
        ] );
      ( "keeper row source"
      , [ Alcotest.test_case
            "the row from the Owner is the row from the file"
            `Quick
            test_keeper_row_from_the_owner_is_the_row_from_the_file
        ] );
      ( "current task"
      , [ Alcotest.test_case
            "the row names the task the keeper holds"
            `Quick
            test_row_field_names_the_task_the_keeper_holds
        ; Alcotest.test_case
            "the row field is null when no task is held"
            `Quick
            test_row_field_is_null_when_no_task_is_held
        ] );
      ( "pending-confirm store"
      , [ Alcotest.test_case
            "non-list store rejects snapshot"
            `Quick
            test_snapshot_rejects_non_list_pending_confirm_store
        ; Alcotest.test_case
            "missing confirm token rejects snapshot"
            `Quick
            test_snapshot_rejects_pending_confirm_without_confirm_token
        ; Alcotest.test_case
            "invalid timestamp rejects snapshot"
            `Quick
            test_snapshot_rejects_pending_confirm_with_invalid_timestamp
        ] );
      ( "defined but never registered until task-1768",
          [ Alcotest.test_case "snapshot has expected sections" `Quick test_snapshot_has_expected_sections
          ; Alcotest.test_case "snapshot summary view excludes retired command plane" `Quick test_snapshot_summary_view_excludes_retired_command_plane
          ] );
    ]
;;
