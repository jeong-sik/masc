module Types = Masc_domain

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
version = 1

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

(* How many times the newest lines of the Keeper's metrics store have been
   asked for in this process, however each ask was answered. The store
   counts every read of one of its facts
   ([masc_dated_jsonl_fact_reads_total]). *)
let newest_metrics_lines_asked config keeper_name =
  let store =
    Dated_jsonl.Store.pool_job_name
      (Dated_jsonl.Store.of_location
         (Keeper_types_support.keeper_store_location
            config
            keeper_name
            Dated_jsonl.Store.Keeper.Metrics))
  in
  List.fold_left
    (fun asked outcome ->
       asked
       +. Otel_metric_store_core.metric_value_or_zero
            Otel_builtin_metric_names.metric_dated_jsonl_fact_reads
            ~labels:
              [ "store", store
              ; "fact", "keeper_metrics_newest_lines"
              ; "outcome", outcome
              ]
            ())
    0.
    [ "held"; "read_and_kept"; "read_not_kept"; "read_failed" ]
;;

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
      Operator_control.invalidate_snapshot_cache ();
      let json =
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions ~view:"summary"
          ~include_keepers:true ~include_messages:false
          (operator_ctx env sw config "owner")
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
      Alcotest.(check (float 0.1)) "summary keeper cadence is projected" 300.0
        Yojson.Safe.Util.(
          keeper |> member "keeper_keepalive_interval_s" |> to_float);
      Alcotest.(check (float 0.1)) "summary snapshot cadence is projected" 300.0
        Yojson.Safe.Util.(
          keeper |> member "keeper_snapshot_interval_s" |> to_float);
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
      Operator_control.invalidate_snapshot_cache ();
      let asked_before = newest_metrics_lines_asked config keeper_name in
      let persisted_json =
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions ~view:"summary"
          ~include_keepers:true ~include_messages:false
          (operator_ctx env sw config "owner")
      in
      (* The row's tool audit and its recent activity both read those lines.
         The row asks for them once and hands the answer to both. *)
      Alcotest.(check (float 0.))
        "the Keeper row asked its metrics store for the newest lines once"
        1.
        (newest_metrics_lines_asked config keeper_name -. asked_before);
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
   compared. Each row is built from its sources: the snapshot cache and the
   cache the trust and tool audit fields are kept in are both emptied first,
   so the second row is not handed the first one's fields. *)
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
        Operator_control.invalidate_snapshot_cache ();
        Dashboard_cache.invalidate_all ();
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions ~view:"summary"
          ~include_keepers:true ~include_messages:false
          (operator_ctx env sw config "owner")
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
    ~history_items:[]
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
  Alcotest.(check string) "its status word stays active: it is still turning"
    "active"
    (Keeper_status_runtime.keeper_surface_status ~diagnostic:failing);
  Alcotest.(check string) "the same keeper in Running is sent a message"
    "direct_message"
    (running |> member "next_action_path" |> to_string);
  Alcotest.(check bool) "and is not recoverable" false
    (running |> member "recoverable" |> to_bool)

let test_snapshot_has_expected_sections () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      ignore (Workspace.add_task config ~title:"operator backlog" ~priority:2 ~description:"");
      ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"owner" ~content:"operator snapshot seed");
      let json = Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions (operator_ctx env sw config "owner") in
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
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      let json =
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions ~view:"summary"
          ~include_messages:false
          (operator_ctx env sw config "owner")
      in
      Alcotest.(check bool) "command_plane field absent" true
        (not (List.mem_assoc "command_plane"
           Yojson.Safe.Util.(to_assoc json)));
      Alcotest.(check bool) "swarm_status omitted" true
        (Yojson.Safe.Util.member "swarm_status" json = `Null);
      Alcotest.(check bool) "attention summary still present" true
        (Yojson.Safe.Util.member "attention_summary" json <> `Null))

let test_snapshot_lightweight_summary_omits_heavy_activity () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "owner"));
      ignore (Workspace.bind_session config ~agent_name:"owner" ~capabilities:[] ());
      let json =
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions ~view:"summary"
          ~include_keepers:true ~include_messages:true
          ~lightweight_summary:true
          (operator_ctx env sw config "owner")
      in
      let keepers =
        Yojson.Safe.Util.(json |> member "keepers" |> member "items" |> to_list)
      in
      List.iter
        (fun keeper ->
          Alcotest.(check int) "lightweight recent_activity omitted" 0
            Yojson.Safe.Util.(keeper |> member "recent_activity" |> to_list |> List.length))
        keepers;
      Alcotest.(check int) "lightweight recent_messages omitted" 0
        Yojson.Safe.Util.(json |> member "recent_messages" |> to_list |> List.length);
      Alcotest.(check int) "lightweight recent_actions omitted" 0
        Yojson.Safe.Util.(json |> member "recent_actions" |> to_list |> List.length))

(* Snapshot cache behavioural tests live in
   [test_operator_control_snapshot_cache.ml]; they drive the public
   [Operator_control_snapshot_cache] API directly rather than the removed
   internal cache types. *)

let assert_snapshot_rejects_pending_confirm_store store_json =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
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
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions
          (operator_ctx env sw config "operator")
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

(* The walk takes names from the newest rows and stops at the limit, so the
   rows behind the stopping point are never parsed. What it returns must not
   depend on that: the newest names, in the order the newest rows give them,
   and a malformed row it reaches is skipped rather than fatal. *)
(* The identity fields come from the record that defines them, the way the
   three other row builders in this suite already take them. Hand-written
   here, the row said "kind": "turn" -- the versionless shape the module
   docstring calls retired -- so kind_of_json answered None, every row
   contributed no names, and all three cases below read []. *)
let turn_row tools =
  Yojson.Safe.to_string
    (`Assoc
       (Keeper_metrics_record.fields Keeper_metrics_record.Turn
        @ [ "tools_used", `List (List.map (fun t -> `String t) tools) ]))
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

let test_recent_tool_names_take_the_newest_rows () =
  let lines =
    [ turn_row [ "oldest_a"; "oldest_b" ]
    ; turn_row [ "middle" ]
    ; turn_row [ "newest_a"; "newest_b" ]
    ]
  in
  Alcotest.(check (list string))
    "newest row first, then older ones, up to the limit"
    [ "newest_a"; "newest_b"; "middle"; "oldest_a" ]
    (Keeper_status_metrics.collect_recent_tool_names ~limit:4 lines);
  Alcotest.(check (list string))
    "a limit the newest row alone fills stops there"
    [ "newest_a" ]
    (Keeper_status_metrics.collect_recent_tool_names ~limit:1 lines)
;;

let test_recent_tool_names_skip_a_malformed_row () =
  let lines =
    [ turn_row [ "oldest" ]; "{ not json"; turn_row [ "newest" ] ]
  in
  Alcotest.(check (list string))
    "a malformed row between two good ones is skipped, not fatal"
    [ "newest"; "oldest" ]
    (Keeper_status_metrics.collect_recent_tool_names ~limit:4 lines)
;;

let test_recent_tool_names_ignore_blank_rows () =
  Alcotest.(check (list string))
    "blank rows carry no names and do not stop the walk"
    [ "only" ]
    (Keeper_status_metrics.collect_recent_tool_names
       ~limit:4
       [ ""; turn_row [ "only" ]; "   " ])
;;

(* The tool audit of a Keeper as its row reads it: the newest metrics lines
   are asked for once and given to the read. *)
let read_tool_audit config (meta : Keeper_meta_contract.keeper_meta) =
  Operator_control_snapshot_tool_audit.read
    config
    meta
    ~newest_lines:
      (Keeper_status_metrics.newest_metrics_observation config ~keeper_name:meta.name)
;;

let test_current_nested_reads_observe_actual_commits_inside_the_request_ttl () =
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
      (match previous_clock with Some clock -> Time_compat.set_clock clock | None -> Time_compat.clear_clock ());
      cleanup_dir dir) (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      (* The tool audit takes no read policy: it has no cache of its own, so
         every read sees the row just committed. *)
      let tools () =
        match read_tool_audit config meta with
        | Read audit -> audit.recent_tool_names
        | Unreadable detail -> Alcotest.failf "tool audit unreadable: %s" detail
      in
      Alcotest.(check (list string)) "the original source has no recorded tools" [] (tools ());
      Keeper_types_support.append_keeper_metrics config meta.name
        (Yojson.Safe.from_string (turn_row ["actual-committed-tool"]));
      Alcotest.(check (list string))
        "the next read sees the metrics commit"
        ["actual-committed-tool"] (tools ());
      let trust read_policy =
        match Operator_control_snapshot_trust.read_compact_keeper_runtime_trust
                ~read_policy ~config ~meta with
        | Operator_control_snapshot_trust.Read json -> json
        | Timed_out detail ->
          Alcotest.failf "runtime trust unexpectedly timed out: %s" detail
      in
      let event_kind json =
        Yojson.Safe.Util.(json |> member "latest_causal_event" |> member "kind" |> to_string)
      in
      let initial_trust = trust Reuse in
      Keeper_types_support.append_decision_record config meta.name
        (`Assoc
          [ "event", `String "turn"
          ; "trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
          ; "turn_id", `Int meta.runtime.last_turn_id
          ; "ts_unix", `Float (Time_compat.now ())
          ; "terminal_reason", `Assoc [ "code", `String "success" ]
          ]);
      let terminal json =
        match Yojson.Safe.Util.member "latest_terminal_reason" json with
        | `Null -> None
        | reason -> Yojson.Safe.Util.(reason |> member "code" |> to_string_option)
      in
      Alcotest.(check (option string)) "no terminal decision before the write" None
        (terminal initial_trust);
      List.iter (fun policy ->
        Alcotest.(check (option string)) "a new decision invalidates both reads" (Some "success")
          (terminal (trust policy))) [Reuse; Current];
      let before_audit = trust Reuse in
      (* An audit append does not change the lane's registration. Only a
         Current read bypasses this still-valid compact cache entry. *)
      ignore (Keeper_approval.Audit.record ~base_path:dir ~event_type:Pending
                ~id:"live-audit" ~keeper_name:meta.name ~tool_name:"review"
                ~task_id:"observed-task" ());
      Alcotest.(check bool) "Reuse still holds the prior audit observation" true
        (trust Reuse = before_audit);
      Alcotest.(check string) "Current observes the new audit" "approval_requested"
        (event_kind (trust Current));
      Keeper_registry.set_failure_reason ~base_path:dir meta.name (Some (Keeper_registry.Exception "actual registry failure"));
      Alcotest.(check string) "Reuse observes a changed registry blocker" "runtime_blocker"
        (event_kind (trust Reuse));
      Alcotest.(check string) "Current observes the same blocker" "runtime_blocker"
        (event_kind (trust Current))))
;;

let tool_audit_row_field read field =
  match
    List.assoc_opt field
      (Operator_control_snapshot_tool_audit.tool_name_fields read
       @ Operator_control_snapshot_tool_audit.row_fields read)
  with
  | Some json -> json
  | None -> Alcotest.failf "tool audit row has no %s field" field
;;

(* An audit that was read publishes its tools in the row. *)
let test_a_read_tool_audit_publishes_its_tools () =
  Eio_main.run (fun env ->
    ensure_fs env;
    let dir = temp_dir () in
    let config = Workspace.default_config dir in
    let meta = health_projection_meta ~total_turns:1 in
    Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      Keeper_types_support.append_keeper_metrics config meta.name
        (Yojson.Safe.from_string (turn_row ["recorded-tool"]));
      let read = read_tool_audit config meta in
      (match read with
       | Read audit ->
         Alcotest.(check (list string)) "the store holds the recorded tool"
           ["recorded-tool"] audit.recent_tool_names
       | Unreadable detail -> Alcotest.failf "readable store read as unreadable: %s" detail);
      Alcotest.(check string) "the row says the audit was read" "\"read\""
        (Yojson.Safe.to_string
           (tool_audit_row_field read Keeper_status_metrics.tool_audit_read_field));
      Alcotest.(check string) "a read audit publishes its tools" "[\"recorded-tool\"]"
        (Yojson.Safe.to_string (tool_audit_row_field read "recent_tool_names"));
      match Operator_control_snapshot_tool_audit.completeness ~keeper_name:meta.name read with
      | Complete -> ()
      | Partial detail -> Alcotest.failf "a read tool audit settled as partial: %s" detail))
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
      let read = read_tool_audit config meta in
      (match read with
       | Unreadable _ -> ()
       | Read _ -> Alcotest.fail "an unreadable store read as a tool audit");
      Alcotest.(check string) "the row says the audit is unreadable" "\"unreadable\""
        (Yojson.Safe.to_string
           (tool_audit_row_field read Keeper_status_metrics.tool_audit_read_field));
      Alcotest.(check string) "the row does not publish an empty tool list" "null"
        (Yojson.Safe.to_string (tool_audit_row_field read "latest_tool_names"));
      Alcotest.(check bool) "the row carries the read failure" true
        (match tool_audit_row_field read Keeper_status_metrics.tool_audit_read_error_field with
         | `String detail -> String.length detail > 0
         | _ -> false);
      match Operator_control_snapshot_tool_audit.completeness ~keeper_name:meta.name read with
      | Partial _ -> ()
      | Complete -> Alcotest.fail "an unreadable tool audit settled as complete"))
;;

let test_unreadable_activity_does_not_hide_the_keeper () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let dir = temp_dir () in
  let previous_runtime = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore previous_runtime;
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
      let observation =
        match Operator_control.snapshot_read ~audience:Dashboard_projection_read.Admin_sessions ~read_policy:Dashboard_projection_read.Current
                ~view:"keepers" ~include_messages:false ~include_summary_fields:false
                ~lightweight_summary:false (operator_ctx env sw config "owner") with
        | Operator_control_snapshot.Observed observation -> observation
        | Cached_json _ -> Alcotest.fail "Current returned cached JSON"
      in
      (match observation.completeness with
       | Partial detail ->
         Alcotest.(check bool) "recent activity read failure is recorded" true
           (String_util.contains_substring detail "recent activity")
       | Complete -> Alcotest.fail "unreadable recent activity settled as complete");
      let open Yojson.Safe.Util in
      let keepers = observation.json |> member "keepers" in
      let row =
        match keepers |> member "items" |> to_list
              |> List.find_opt (fun item -> item |> member "name" = `String meta.name) with
        | Some row -> row
        | None -> Alcotest.fail "the recent activity read failure hid the Keeper"
      in
      Alcotest.(check bool) "recent activity is unavailable" true
        (row |> member "recent_activity" = `Null);
      Alcotest.(check bool) "Keeper is not listed as unread" true
        (keepers |> member Keeper_snapshot_unread.section_field = `List []))
;;

(* #53379: when the compact runtime-trust cache hits its timeout circuit under
   [Reuse], the projection must report [`Null] with [Partial] completeness
   rather than projecting missing envelope fields as an empty trust object with
   [Complete]. *)
let test_reuse_timeout_is_not_an_empty_runtime_trust () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let dir = temp_dir () in
  let previous_runtime = Runtime.For_testing.snapshot () in
  let config = Workspace.default_config dir in
  let meta = health_projection_meta ~total_turns:1 in
  let key = Operator_control_snapshot_trust.compact_runtime_trust_cache_key ~config ~meta in
  Operator_control_snapshot.invalidate_snapshot_cache ();
  Dashboard_cache.invalidate key;
  Fun.protect
    ~finally:(fun () ->
      Operator_control_snapshot.invalidate_snapshot_cache ();
      Dashboard_cache.invalidate key;
      Runtime.For_testing.restore previous_runtime;
      cleanup_dir dir)
    (fun () ->
      init_runtime_default_for_snapshot dir;
      ignore (Workspace.init config ~agent_name:None);
      (match Keeper_meta_store.replace_snapshot config meta with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      let slow () =
        Eio.Time.sleep clock 0.2;
        `String "never_reached"
      in
      for _attempt = 1 to 3 do
        let timeout =
          Dashboard_cache.get_or_compute_with_timeout key ~ttl:10.0 ~clock ~timeout_sec:0.02
            (Pool_work.cpu ~name:__FUNCTION__ slow)
        in
        Alcotest.(check bool) "the trust cache answers with its timeout envelope" true
          (Dashboard_cache.is_timeout_envelope timeout)
      done;
      Dashboard_cache.For_testing.with_default_clock clock (fun () ->
        (match
           Operator_control_snapshot_trust.read_compact_keeper_runtime_trust
             ~read_policy:Dashboard_projection_read.Reuse ~config ~meta
         with
         | Operator_control_snapshot_trust.Timed_out detail ->
           Alcotest.(check bool) "timeout carries diagnostic detail" true
             (String.length detail > 0)
         | Read _ -> Alcotest.fail "a trust cache timeout read as a trust summary");
        let obs =
          Operator_control_snapshot_trust.keeper_runtime_trust_observation
            ~read_policy:Dashboard_projection_read.Reuse ~config ~meta
        in
        Alcotest.(check bool) "timed-out trust projection JSON is null" true
          (obs.json = `Null);
        (match obs.completeness with
         | Dashboard_projection_read.Partial detail ->
           Alcotest.(check bool) "partial completeness carries timeout detail" true
             (String.length detail > 0)
         | Complete -> Alcotest.fail "timed-out runtime trust settled as Complete");
        (match
           Operator_control.snapshot_read ~audience:Dashboard_projection_read.Admin_sessions
             ~read_policy:Dashboard_projection_read.Reuse
             ~view:"keepers"
             ~include_messages:false
             ~include_summary_fields:false
             ~lightweight_summary:false
             (operator_ctx env sw config "owner")
         with
         | Operator_control_snapshot.Observed _ ->
           Alcotest.fail "Reuse snapshot unexpectedly returned Observed"
         | Cached_json json ->
           let open Yojson.Safe.Util in
           let row =
             json |> member "keepers" |> member "items" |> to_list
             |> List.find (fun item -> item |> member "name" = `String meta.name)
           in
           Alcotest.(check bool)
             "snapshot keeper row runtime_trust is null on Reuse timeout"
             true
             (row |> member "runtime_trust" = `Null));
        match
          Operator_control_snapshot_trust.read_compact_keeper_runtime_trust
            ~read_policy:Dashboard_projection_read.Current ~config ~meta
        with
        | Operator_control_snapshot_trust.Read _ -> ()
        | Timed_out detail ->
          Alcotest.failf "Current trust read bypassed cache yet timed out: %s" detail))
;;

let test_current_snapshot_retains_ledger_and_backlog_failures_and_confirmation_deadline () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let dir = temp_dir () in
  let previous_runtime = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () ->
    Runtime.For_testing.restore previous_runtime;
    cleanup_dir dir) (fun () ->
    init_runtime_default_for_snapshot dir;
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let meta = { (health_projection_meta ~total_turns:1) with paused = true } in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let now = Time_compat.now () in
    let expires_at = Masc_domain.iso8601_of_unix_seconds (now +. 60.0) in
    let confirmation : Operator_pending_confirm.pending_confirm = {
      confirm_token = "snapshot-read-confirmation"; trace_id = "snapshot-read-trace";
      actor_source = Workspace_hooks.Other_actor;
      actor = "another-operator"; action_type = "keeper_message"; target_type = "keeper";
      target_id = Some meta.name; payload = `Assoc []; delegated_tool = "masc_keeper_delegate";
      created_at = Masc_domain.iso8601_of_unix_seconds now; expires_at = Some expires_at} in
    (match Operator_pending_confirm.write_pending_confirms config [confirmation] with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let expected_deadline = match Masc_domain.parse_iso8601_opt expires_at with
      | Some at -> at | None -> Alcotest.fail "invalid fixture expiry" in
    let ctx = operator_ctx env sw config "owner" in
    let read read_policy = Operator_control.snapshot_read ~audience:Dashboard_projection_read.Admin_sessions ~read_policy ~view:"summary"
        ~include_messages:false ~include_summary_fields:false ~lightweight_summary:true ctx in
    (match read Dashboard_projection_read.Reuse with
     | Operator_control_snapshot.Cached_json _ -> ()
     | Observed _ -> Alcotest.fail "request-cache read invented Current authority");
    let current () = match read Dashboard_projection_read.Current with
      | Operator_control_snapshot.Observed observation -> observation
      | Cached_json _ -> Alcotest.fail "Current returned request-cache bytes" in
    let open Yojson.Safe.Util in
    let ledger = Keeper_board_attention_candidate.ledger_path ~base_path:dir ~keeper_name:meta.name in
    (* The real store refuses a directory at its private JSONL file path. *)
    Fs_compat.mkdir_p ledger;
    let unreadable = current () in
    (match unreadable.completeness with
     | Partial _ -> ()
     | Complete -> Alcotest.fail "an unreadable Board-attention ledger settled as complete");
    Alcotest.(check bool) "readable Keeper remains in the partial body" true
      (unreadable.json |> member "keepers" |> member "items" |> to_list
       |> List.exists (fun row -> row |> member "name" = `String meta.name));
    Alcotest.(check string) "the ledger failure is the status error" "ledger_unavailable"
      (unreadable.json |> member "board_attention_status" |> member "errors" |> to_list
       |> List.hd |> member "problem" |> member "kind" |> to_string);
    Unix.rmdir ledger;
    let repaired = current () in
    (match repaired.completeness with
     | Complete -> ()
     | Partial detail -> Alcotest.failf "repaired Current stayed partial: %s" detail);
    (* The Keeper GET answers with the same row for one Keeper. *)
    let row_for status =
      status |> member "keepers" |> to_list
      |> List.find_opt (fun row -> member "keeper_name" row = `String meta.name)
    in
    let snapshot_row = row_for (repaired.json |> member "board_attention_status") in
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
    let failed = current () in
    (match failed.completeness with
     | Partial _ -> () | Complete -> Alcotest.fail "unavailable backlog settled as complete");
    Alcotest.(check (option (float 0.0))) "hidden confirmation retains its exact read expiry"
      (Some expected_deadline) failed.next_deadline_unix;
    Alcotest.(check bool) "workspace retains its actual unavailable task observation" false
      (failed.json |> member "workspace" |> member "task_ownership" |> member "available" |> to_bool);
    Alcotest.(check bool) "backlog failure keeps the independently readable Keeper" true
      (failed.json |> member "keepers" |> member "items" |> to_list
       |> List.exists (fun row -> row |> member "name" = `String meta.name));
    save backlog_path backlog_bytes;
    match (current ()).completeness with
    | Complete -> ()
    | Partial detail -> Alcotest.failf "repaired backlog stayed partial: %s" detail)
;;

let test_operator_snapshot_projects_effective_toml_declaration_fields () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let dir = temp_dir () in
  let previous_runtime = Runtime.For_testing.snapshot () in
  let config = Workspace.default_config dir in
  let keeper_name = "toml-overlay-keeper" in
  Keeper_registry.For_testing.clear ();
  Operator_control.invalidate_snapshot_cache ();
  Dashboard_cache.invalidate_all ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Operator_control.invalidate_snapshot_cache ();
      Dashboard_cache.invalidate_all ();
      Runtime.For_testing.restore previous_runtime;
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
      Operator_control.invalidate_snapshot_cache ();
      Dashboard_cache.invalidate_all ();
      let json =
        Operator_control.snapshot_json ~audience:Dashboard_projection_read.Admin_sessions
          ~view:"summary"
          ~include_keepers:true
          ~include_messages:false
          (operator_ctx env sw config "owner")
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

let current_keepers env sw config =
  match
    Operator_control.snapshot_read
      ~audience:Dashboard_projection_read.Every_reader
      ~read_policy:Dashboard_projection_read.Current
      ~view:"keepers"
      (operator_ctx env sw config "owner")
  with
  | Operator_control_snapshot.Observed observation -> observation
  | Operator_control_snapshot.Cached_json _ -> Alcotest.fail "Current returned cached JSON"
;;

let unread_keepers (observation : Dashboard_projection_read.observation) =
  let open Yojson.Safe.Util in
  observation.json
  |> member "keepers"
  |> member Keeper_snapshot_unread.section_field
  |> to_list
  |> List.map (fun row -> row |> member "name" |> to_string, row |> member "reason" |> to_string)
;;

(* #38090: a Keeper whose row raised was dropped from [items] with one log
   line, and a fleet that had lost it read as a smaller fleet. *)
let test_a_keeper_whose_row_raises_is_reported_unread () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    (* The row resolves an unassigned Keeper through the default route, and
       this suite initializes none here. *)
    (match Runtime.get_default_route () with
     | exception Failure _ -> ()
     | route ->
       Alcotest.failf "building a row does not raise: a default route %S is initialized" route);
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let meta = health_projection_meta ~total_turns:1 in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let observation = current_keepers env sw config in
    Alcotest.(check (list (pair string string)))
      "the Keeper is named as unread" [ meta.name, "row_raised" ] (unread_keepers observation);
    (* The list itself read, so the empty list beside it is a reading. *)
    Alcotest.(check bool) "the directory listed" true
      Yojson.Safe.Util.(
        observation.json |> member "keepers" |> member Keeper_snapshot_unread.listing_field
        = Keeper_snapshot_unread.(listing_to_json Listed)))
;;

let test_an_unread_metadata_file_keeps_the_other_rows () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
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
    (match Fs_compat.save_file_atomic broken "{" with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let partial = current_keepers env sw config in
    Alcotest.(check (list (pair string string)))
      "the unread Keeper is named" [ "unread-metadata", "meta_read_failed" ]
      (unread_keepers partial);
    (match partial.completeness with
     | Partial _ -> ()
     | Complete -> Alcotest.fail "a failed metadata read settled as complete");
    let open Yojson.Safe.Util in
    (match
       partial.json |> member "keepers" |> member "items" |> to_list
       |> List.find_opt (fun row -> row |> member "name" = `String "readable-declaration")
     with
     | Some row ->
       Alcotest.(check bool) "the readable declaration stays a declaration" true
         (row |> member "declaration_only" |> to_bool)
     | None -> Alcotest.fail "the unread Keeper hid the readable declaration");
    Sys.remove broken;
    match (current_keepers env sw config).completeness with
    | Complete -> ()
    | Partial detail -> Alcotest.failf "still partial after the repair: %s" detail)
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
        ; Alcotest.test_case "an unread metadata file keeps the other rows" `Quick
            test_an_unread_metadata_file_keeps_the_other_rows
        ] );
      ( "keeper declaration overlay"
      , [ Alcotest.test_case "snapshot overlays TOML declaration defaults onto stored meta" `Quick
            test_operator_snapshot_projects_effective_toml_declaration_fields
        ] );
      ( "Current source reads"
      , [Alcotest.test_case "nested reads observe actual commits inside request TTL" `Quick
           test_current_nested_reads_observe_actual_commits_inside_the_request_ttl
        ; Alcotest.test_case "a read tool audit publishes its tools" `Quick
            test_a_read_tool_audit_publishes_its_tools
        ; Alcotest.test_case "an unreadable metrics store is not an empty tool audit" `Quick
            test_unreadable_metrics_store_is_not_an_empty_tool_audit
        ; Alcotest.test_case "a trust cache timeout is partial and null rather than an empty trust summary" `Quick
            test_reuse_timeout_is_not_an_empty_runtime_trust
        ; Alcotest.test_case "recent activity failure preserves the Keeper row" `Quick
            test_unreadable_activity_does_not_hide_the_keeper
        ; Alcotest.test_case "Current retains ledger and backlog failures and confirmation expiry" `Quick
            test_current_snapshot_retains_ledger_and_backlog_failures_and_confirmation_deadline] );
      ( "runtime status"
      , [
          Alcotest.test_case
            "diagnostic health is a projection of phase and turns"
            `Quick
            test_diagnostic_health_is_a_projection_of_phase_and_turns;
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
      ( "recent tool names"
      , [ Alcotest.test_case
            "newest rows fill the limit"
            `Quick
            test_recent_tool_names_take_the_newest_rows
        ; Alcotest.test_case
            "a malformed row is skipped"
            `Quick
            test_recent_tool_names_skip_a_malformed_row
        ; Alcotest.test_case
            "blank rows are ignored"
            `Quick
            test_recent_tool_names_ignore_blank_rows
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
          ; Alcotest.test_case "snapshot lightweight summary omits heavy activity" `Quick test_snapshot_lightweight_summary_omits_heavy_activity
          ] );
    ]
;;
