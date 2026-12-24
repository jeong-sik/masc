open Masc

let make_meta () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String "verifier");
          ("trace_id", `String "trace-verifier");
        ])
  with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("meta_of_json_fixture failed: " ^ err)
;;

 let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)
;;

let runtime_toml =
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
;;

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "keeper_status_bridge_runtime_" ".toml" in
  write_file path runtime_toml;
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e
;;

let defaults_with_prompt_fields =
  { Keeper_types_profile.empty_keeper_profile_defaults with
    instructions = Some "profile instructions"
  ; mention_targets = [ "profile-target" ]
  ; board_interests = [ "MASC runtime" ]
  }
;;

 let test_empty_live_meta_does_not_mask_profile_defaults_as_overrides () =
  init_runtime_default_for_tests ();
  let meta =
    { (make_meta ()) with
      instructions = "";
      mention_targets = [];
      board_interests = [];
    }
  in
  Alcotest.(check (list string))
    "empty live prompt fields inherit TOML defaults without override drift"
    []
    (Keeper_status_bridge.live_override_fields meta defaults_with_prompt_fields)
;;

let test_shutdown_phase_names_are_pinned () =
  (* These strings go on the wire in keeper_status. A consumer waits for a
     terminal by comparing against them, so renaming one silently breaks that
     wait — the compiler cannot see a string comparison in a Python runner
     (#29181). Exhaustiveness is the compiler's job; this pins the values. *)
  let check expected phase =
    Alcotest.(check string)
      expected
      expected
      (Keeper_shutdown_types.phase_to_string phase)
  in
  check "prepared" Keeper_shutdown_types.Prepared;
  check "joining_lanes" Keeper_shutdown_types.Joining_lanes;
  check "joined_idle" Keeper_shutdown_types.Joined_idle
;;

(* [quiet_reason] and [next_action_path] cross wire boundaries as bare
   strings. The exhaustive matches below pin each constructor's canonical wire
   form so adding, renaming, or removing a constructor is caught explicitly. *)
let quiet_reason_wire =
  let open Keeper_status_runtime in
  [ Proactive_disabled; Keepalive_not_running; Starting_up; Never_started ]
  |> List.map (fun reason ->
       ( match reason with
         | Proactive_disabled -> "disabled"
         | Keepalive_not_running -> "not_running"
         | Starting_up -> "startup"
         | Never_started -> "never_started" )
       , keeper_quiet_reason_to_string reason )
;;

let next_action_path_wire =
  let open Keeper_status_runtime in
  [ Recover; Probe; Direct_message ]
  |> List.map (fun path ->
       ( match path with
         | Recover -> "recover"
         | Probe -> "probe"
         | Direct_message -> "direct_message" )
       , keeper_next_action_path_to_string path )
;;

let test_quiet_reason_wire_strings_are_pinned () =
  List.iter
    (fun (expected, actual) -> Alcotest.(check string) expected expected actual)
    quiet_reason_wire
;;

let test_next_action_path_wire_strings_are_pinned () =
  List.iter
    (fun (expected, actual) -> Alcotest.(check string) expected expected actual)
    next_action_path_wire
;;

let shutdown_operation_with_phase phase =
  let trace_id =
    match Keeper_id.Trace_id.of_string "trace-status-bridge-fence-test" with
    | Ok trace_id -> trace_id
    | Error detail -> Alcotest.failf "trace id rejected: %s" detail
  in
  { Keeper_shutdown_types.schema_version =
      Keeper_shutdown_types.schema_version
  ; revision = 1
  ; operation_id = Keeper_shutdown_types.Operation_id.generate ()
  ; keeper_name = "verifier"
  ; lane_ownership = Keeper_shutdown_types.Dormant_meta
  ; trace_id
  ; actor = "test"
  ; cleanup_intent =
      { Keeper_shutdown_types.reason =
          Keeper_shutdown_types.Operator_stop_retain_meta
      ; remove_session = false
      }
  ; turn_disposition = Keeper_shutdown_types.No_inflight_turn
  ; expected_backlog_version = 0
  ; owned_task_ids = []
  ; join_evidence = None
  ; phase
  ; created_at = Masc_domain.now_iso ()
  ; updated_at = Masc_domain.now_iso ()
  }
;;

let test_shutdown_reading () =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Workspace_core.with_scratch_config ~fs @@ fun config ->
  let meta = make_meta () in
  let save ~revision ~created_at phase =
    let op = shutdown_operation_with_phase phase in
    let op = { op with revision; created_at; updated_at = created_at } in
    match Keeper_shutdown_store.persist_new ~config op with
    | Ok () -> ()
    | Error err -> Alcotest.fail (Keeper_shutdown_store.error_to_string err)
  in
  let check label expected_phase expected_fence =
    let json =
      Keeper_status_bridge.runtime_surface_of_reading config meta
        (Keeper_status_bridge.observe_runtime config meta)
        ~attention_fields:[]
    in
    let open Yojson.Safe.Util in
    Alcotest.(check (pair (option string) (option bool))) label
      (expected_phase, expected_fence)
      (member "shutdown_operation_phase" json |> to_string_option,
       member "shutdown_admission_fence" json |> to_bool_option)
  in
  let settled = Keeper_shutdown_types.Superseded
      (Keeper_shutdown_types.Operator_metadata_update { actor = "test" })
  in
  check "no operation" None None;
  save ~revision:9 ~created_at:"2026-10-15T00:00:00Z" settled;
  check "a settled operation" (Some "superseded") (Some false);
  save ~revision:1 ~created_at:"2026-10-15T00:01:00Z" Joined_idle;
  check "the later operation has fewer revisions" (Some "joined_idle") (Some true);
  save ~revision:2 ~created_at:"2026-10-15T09:01:00+09:00" settled;
  check "conflicting phases at one instant, but a definite fence" None (Some true);
  save ~revision:1 ~created_at:"2026-10-15T00:02:00Z" settled;
  check "an older operation still fences" (Some "superseded") (Some true);
  save ~revision:3 ~created_at:"2026-10-15T00:02:00Z" settled;
  check "a shared newest phase is observable" (Some "superseded") (Some true);
  save ~revision:6 ~created_at:"unreadable" Prepared;
  check "an unreadable creation time does not hide a fence" None (Some true)
;;

let test_nonempty_live_meta_still_reports_profile_override () =
  init_runtime_default_for_tests ();
  let meta =
    { (make_meta ()) with
      instructions = "live instructions";
      mention_targets = [ "live-target" ];
      board_interests = [ "MASC runtime" ];
    }
  in
  Alcotest.(check (list string))
    "non-empty live prompt fields still surface as overrides"
    [ "prompt.instructions"; "workspace.mention_targets" ]
    (Keeper_status_bridge.live_override_fields meta defaults_with_prompt_fields)
;;

let test_age_seconds_preserves_missing_timestamp () =
  Alcotest.check (Alcotest.option (Alcotest.float 0.0001))
    "zero sentinel becomes missing age"
    None
    (Keeper_status_metrics.age_seconds_opt ~now_ts:100.0 0.0);
  Alcotest.check (Alcotest.option (Alcotest.float 0.0001))
    "negative sentinel becomes missing age"
    None
    (Keeper_status_metrics.age_seconds_opt ~now_ts:100.0 (-1.0));
  Alcotest.check (Alcotest.option (Alcotest.float 0.0001))
    "real timestamp remains an age"
    (Some 25.0)
    (Keeper_status_metrics.age_seconds_opt ~now_ts:100.0 75.0)
;;

(* #32971 Root B: the Turn row the metrics producer writes today carries
   neither [generation] (removed by #29590) nor [handoff_performed] (removed
   by #31522). While the summary required both, every Turn row was discarded
   and a Keeper with hundreds of turns reported turn_points 0. *)
let producer_shaped_turn_line ~channel =
  Yojson.Safe.to_string
    (`Assoc
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
      @ [ "ts", `String "2026-09-04T00:00:00Z"
        ; "ts_unix", `Float 100.0
        ; "channel", `String channel
        ; "trace_id", `String "trace-producer"
        ; "latency_ms", `Int 20
        ; "turn_mode", `String "text_response"
        ; "tool_call_count", `Int 0
        ; "tools_used", `List []
        ]))
;;

let test_producer_shaped_turn_rows_reach_the_summary () =
  let summary_field key =
    Keeper_status_metrics.summarize_metrics_lines
      [ producer_shaped_turn_line ~channel:"turn"
      ; producer_shaped_turn_line ~channel:"turn"
      ; producer_shaped_turn_line ~channel:"scheduled_autonomous"
      ]
    |> Keeper_status_metrics.metrics_summary_to_json
    |> Yojson.Safe.Util.member key
    |> Yojson.Safe.Util.to_int
  in
  Alcotest.(check int) "reactive rows raise turn_points" 2 (summary_field "turn_points");
  Alcotest.(check int)
    "autonomous rows raise proactive_points"
    1
    (summary_field "proactive_points");
  Alcotest.(check int) "every row is sampled" 3 (summary_field "sample_points")
;;

(* This executable never says [Fact_cell.keep_in_this_process]: it stands
   for a process that does not write the stores, and every read below reads
   the files. The kept audit is in [test_keeper_turn_tool_audit_kept], and
   the purge's telling in [test_keeper_shutdown_official_client_purge]. *)
let test_the_tool_audit_follows_the_rows_appended () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  let base_path =
    Filename.temp_dir "keeper_status_tool_audit_cache_" ""
  in
  Fun.protect
    ~finally:(fun () ->
      Eio_guard.disable ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      let keeper_name = "tool-audit-cache" in
      let store =
        Keeper_types_support.keeper_metrics_store config keeper_name
      in
      let heartbeat sequence =
        `Assoc
          (Keeper_metrics_record.fields Keeper_metrics_record.Heartbeat
           @ [ "ts", `String "2026-07-30T05:00:00Z"
             ; "ts_unix", `Float 1_785_388_400.0
             ; "channel", `String "heartbeat"
             ; "sequence", `Int sequence
             ])
      in
      Dated_jsonl.append store (heartbeat 1);
      Alcotest.(check bool)
        "initial current-schema negative lookup"
        true
        (Keeper_status_metrics.latest_tool_audit_snapshot_from_files
           config
           ~keeper_name
         = Ok None);
      Dated_jsonl.append store (heartbeat 2);
      Alcotest.(check bool)
        "a second heartbeat is no turn either"
        true
        (Keeper_status_metrics.latest_tool_audit_snapshot_from_files
           config
           ~keeper_name
         = Ok None);
      Dated_jsonl.append store
        (`Assoc
          (Keeper_metrics_record.fields Keeper_metrics_record.Turn
           @ [ "ts", `String "2026-07-30T05:00:01Z"
             ; "ts_unix", `Float 1_785_388_401.0
             ; "trace_id", `String "trace-tool-audit-cache"
             ; "channel", `String "turn"
             ; "turn_mode", `String "tool_use"
             ; "latency_ms", `Int 1
             ; "tool_call_count", `Int 1
             ; "tools_used", `List [ `String "masc_status" ]
             ]));
      match
        Keeper_status_metrics.latest_tool_audit_snapshot_from_files
          config
          ~keeper_name
      with
      | Ok (Some snapshot) ->
          Alcotest.(check (list string))
            "the appended turn is the audit"
            [ "masc_status" ]
            snapshot.latest_tool_names
      | Ok None | Error _ ->
          Alcotest.fail "expected appended current-schema turn audit")
;;

let test_tool_audit_observes_same_count_rotation_and_pruning () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  let base_path = Filename.temp_dir "keeper_status_tool_audit_rotation_" "" in
  Fun.protect
    ~finally:(fun () -> Eio_guard.disable (); Fs_compat.remove_tree base_path)
    (fun () ->
      (* This fixture states its path explicitly: ambient base-path discovery
         must never redirect its rotation/pruning writes to a live workspace. *)
      let backend_config = Workspace.backend_config_for base_path in
      let backend = match Workspace.create_backend backend_config with
        | Ok backend -> backend
        | Error error -> Alcotest.fail (Backend_types.show_error error) in
      let config : Workspace.config =
        { base_path; workspace_path = base_path; lock_expiry_minutes = 2;
          backend_config; backend } in
      let keeper_name = "same-count-rotation" in
      let row name =
        `Assoc
          (Keeper_metrics_record.fields Keeper_metrics_record.Turn
           @ [ "ts", `String "2026-11-17T00:00:00Z"
             ; "ts_unix", `Float 1_794_873_600.
             ; "tool_call_count", `Int 1
             ; "tools_used", `List [ `String name ] ]) in
      let row_bytes = String.length (Yojson.Safe.to_string (row "old")) + 1 in
      let location = Keeper_types_support.keeper_store_location config keeper_name
          Dated_jsonl.Store.Keeper.Metrics in
      let storage = Keeper_metrics_storage.create ~location ~max_bytes:(2 * row_bytes) in
      let store = Keeper_metrics_storage.read_store storage in
      let latest () =
        match Keeper_status_metrics.latest_tool_audit_snapshot_from_files config ~keeper_name with
        | Ok (Some snapshot) -> snapshot.latest_tool_names
        | Ok None -> Alcotest.fail "the retained store has a Turn"
        | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error) in
      Keeper_metrics_storage.append storage (row "old");
      Keeper_metrics_storage.append storage (row "mid");
      let kept_rows () = List.length (Dated_jsonl.read_recent store 10) in
      Alcotest.(check int) "two rows before pruning" 2 (kept_rows ());
      Alcotest.(check (list string)) "initial latest Turn" ["mid"] (latest ());
      Keeper_metrics_storage.append storage (row "new");
      Alcotest.(check int) "rotation and pruning keep two rows" 2 (kept_rows ());
      Alcotest.(check (list string)) "the latest retained Turn changed despite equal count"
        ["new"] (latest ());
      Dated_jsonl.close store)
;;

let test_a_recreated_keeper_is_read_from_its_own_files () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  let base_path =
    Filename.temp_dir "keeper_status_tool_audit_recreated_" ""
  in
  Fun.protect
    ~finally:(fun () ->
      Eio_guard.disable ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      let keeper_name = "recreated-keeper" in
      let store =
        Keeper_types_support.keeper_metrics_store config keeper_name
      in
      let turn tool_name =
        `Assoc
          (Keeper_metrics_record.fields Keeper_metrics_record.Turn
           @ [ "ts", `String "2026-07-30T05:00:01Z"
             ; "ts_unix", `Float 1_785_388_401.0
             ; "trace_id", `String "trace-recreated-keeper"
             ; "channel", `String "turn"
             ; "turn_mode", `String "tool_use"
             ; "latency_ms", `Int 1
             ; "tool_call_count", `Int 1
             ; "tools_used", `List [ `String tool_name ]
             ])
      in
      let latest_tool_names () =
        match
          Keeper_status_metrics.latest_tool_audit_snapshot_from_files
            config
            ~keeper_name
        with
        | Ok (Some snapshot) -> snapshot.latest_tool_names
        | Ok None | Error _ -> Alcotest.fail "expected current Keeper tool audit"
      in
      Dated_jsonl.append store (turn "old_tool");
      Alcotest.(check (list string))
        "initial Keeper audit"
        [ "old_tool" ]
        (latest_tool_names ());
      Dated_jsonl.close store;
      Fs_compat.remove_tree
        (Keeper_types_support.keeper_metrics_dir config keeper_name);
      Dated_jsonl.directories_removed ();
      Dated_jsonl.append store (turn "new_tool");
      Alcotest.(check (list string))
        "recreated Keeper does not inherit deleted audit"
        [ "new_tool" ]
        (latest_tool_names ()))
;;

(* The arm this reaches is [keeper_status_bridge.ml]'s runtime_attempts_exhausted
   label, which nothing could reach before: the producer stamped the string
   "provider_runtime_error" for exhaustion too. *)
let test_exhaustion_reaches_the_runtime_exhausted_class () =
  let reason =
    Keeper_registry.Provider_runtime_error
      { code = "dns_failure"
      ; detail = "no such host"
      ; runtime_id = Some "r1"
      ; agent_core_timeout = None
      ; reason = Some Keeper_meta_contract.Dns_failure
      ; fenced_empty_turn_runtime = None
      }
  in
  match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
      ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) reason with
  | None -> Alcotest.fail "an exhaustion reason must produce a blocker surface"
  | Some surface ->
    Alcotest.(check string)
      "typed exhaustion is not flattened into provider_runtime_error"
      "runtime_exhausted"
      (Keeper_status_bridge.runtime_blocker_class_to_string surface.Keeper_status_bridge.blocker_class)

(* Without the typed reason the same constructor is a plain provider error, so
   the two must not collapse into one answer. *)
let test_provider_error_without_reason_stays_provider_error () =
  let reason =
    Keeper_registry.Provider_runtime_error
      { code = "api_error_500"
      ; detail = "boom"
      ; runtime_id = None
      ; agent_core_timeout = None
      ; reason = None
      ; fenced_empty_turn_runtime = None
      }
  in
  match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
      ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) reason with
  | None -> Alcotest.fail "a provider error must produce a blocker surface"
  | Some surface ->
    Alcotest.(check string)
      "a provider error without an exhaustion reason keeps its own class"
      "provider_runtime_error"
      (Keeper_status_bridge.runtime_blocker_class_to_string surface.Keeper_status_bridge.blocker_class)

(* The fenced empty assistant turn, end to end through the real write and
   read paths. The write path still holds the typed error, so it marks the
   record; the read path cannot re-derive "empty turn" from the prose
   [detail] (a preview written for logs), so it trusts the marker. No wire
   string is retyped here: the error value is built from constructors, the
   detail is the same preview the failure path applies, and the expected
   sentence is the product wording this test pins. *)
let empty_turn_cause ~scope =
  Keeper_internal_error.Fenced_masc
    (Keeper_internal_error.Accept_rejected
       { scope
       ; model = None
       ; reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
       ; response_shape = Some Keeper_internal_error.Accept_response_empty
       ; stop_reason = None
       ; reason = "empty assistant turn"
       })
;;

let empty_turn_fence
    ?(effect_disposition = Keeper_provider_attempt_effect_core.No_effect_observed)
    ~scope () =
  Keeper_internal_error.Provider_attempt_effect_fenced
    { runtime_id = scope; effect_disposition; cause = empty_turn_cause ~scope }
;;

(* A provider error records the candidate whose error ended the turn, and
   the blocker the operator reads names it. Without that, a 402 from the
   metered tail of a cascade read the same as one from the head. *)
let test_a_provider_error_names_the_runtime_that_returned_it () =
  let err =
    Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
        { status = 402; retry_after = None; message = "Insufficient Balance" })
  in
  let raw_error = Agent_core.Error.to_string err in
  let terminal = Keeper_turn_terminal.of_failure ~raw_error err in
  let runtime_id = "deepseek.deepseek-v4-flash" in
  match
    Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
      ~core_error:err terminal ~raw_error
      ~terminal_error_origin:
        (Keeper_unified_turn_types.Terminal_error_from { runtime_id; attempt = 3 })
  with
  | Some (Keeper_registry.Provider_runtime_error record as reason) ->
    Alcotest.(check (option string)) "the failing candidate is recorded"
      (Some runtime_id) record.runtime_id;
    (match
       Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
         ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)
         reason
     with
     | None -> Alcotest.fail "a provider error must produce a blocker surface"
     | Some surface ->
       Alcotest.(check string) "the summary names the runtime"
         (Printf.sprintf "Provider runtime error from %s (%s): %s" runtime_id
            record.code record.detail)
         (Lazy.force surface.Keeper_status_bridge.summary))
  | Some _ -> Alcotest.fail "a 402 must record a provider runtime error"
  | None -> Alcotest.fail "a 402 must record a failure reason"
;;

let test_fenced_empty_turn_is_recorded_with_its_marker () =
  let scope = "openrouter" in
  let fence = empty_turn_fence ~scope () in
  let err = Keeper_internal_error.core_error_of_masc_internal_error fence in
  let raw_error = Agent_core.Error.to_string err in
  let terminal = Keeper_turn_terminal.of_failure ~raw_error err in
  let detail =
    Keeper_types_profile.short_preview
      (match Keeper_internal_error.fenced_attempt_summary fence with
       | Some summary -> summary
       | None -> Alcotest.fail "a fenced attempt must summarize")
  in
  match
    Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
      ~core_error:err terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
  with
  | Some (Keeper_registry.Provider_runtime_error record) ->
    Alcotest.(check (option string))
      "the write path marks the typed empty turn"
      (Some scope) record.fenced_empty_turn_runtime;
    Alcotest.(check string)
      "the log-facing preview survives as the detail"
      detail record.detail;
    (match
       Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
         ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)
         (Keeper_registry.Provider_runtime_error record)
     with
     | None -> Alcotest.fail "a marked empty turn must produce a blocker surface"
     | Some surface ->
       Alcotest.(check string)
         "the provider error keeps its own class"
         "provider_runtime_error"
         (Keeper_status_bridge.runtime_blocker_class_to_string
            surface.Keeper_status_bridge.blocker_class);
       Alcotest.(check string)
         "the human sentence leads"
         (Printf.sprintf
            "Model runtime %s returned an empty assistant turn, so this attempt made no progress; message the keeper again to retry. This runtime does not switch to another runtime automatically."
            scope)
         (Lazy.force surface.Keeper_status_bridge.summary);
       Alcotest.(check (option string))
         "the signature keeps the machine wire"
         (Some (record.code ^ ": " ^ record.detail))
         (Keeper_status_bridge.runtime_blocker_signature surface))
  | Some _ -> Alcotest.fail "a fenced empty turn must record a provider runtime error"
  | None -> Alcotest.fail "a fenced empty turn must record a failure reason"
;;

(* A fenced failure whose cause is not an empty turn must never earn the
   marker: the marker vouches for emptiness, and the read path cannot check
   it a second time. *)
let test_fenced_non_empty_turn_keeps_no_marker () =
  let scope = "openrouter" in
  let cause =
    Keeper_internal_error.Fenced_masc
      (Keeper_internal_error.Accept_rejected
         { scope
         ; model = None
         ; reason_kind = Some Keeper_internal_error.Accept_predicate_rejected
         ; response_shape = Some Keeper_internal_error.Accept_response_empty
         ; stop_reason = None
         ; reason = "predicate said no"
         })
  in
  Alcotest.(check (option bool))
    "a rejected-but-not-empty cause is not an empty turn"
    (Some false) (Keeper_internal_error.fenced_cause_empty_no_progress cause);
  let err =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Provider_attempt_effect_fenced
         { runtime_id = scope
         ; effect_disposition =
             Keeper_provider_attempt_effect_core.No_effect_observed
         ; cause })
  in
  let raw_error = Agent_core.Error.to_string err in
  let terminal = Keeper_turn_terminal.of_failure ~raw_error err in
  (match
     Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
       ~core_error:err terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
   with
   | Some (Keeper_registry.Turn_effect_review _) -> ()
   | Some _ | None -> Alcotest.fail "a non-empty fence lost its review decision")
;;

(* The empty-turn sentence says the attempt made no progress and invites a
   retry. When a tool may have run ([Effect_attempted]) or the runtime lost
   sight of effects ([Observation_unavailable]), that would invite a repeat,
   so both kinds of fence keep the effect review even when the underlying
   response was empty. *)
let test_fenced_empty_turn_with_a_possible_effect_keeps_no_marker () =
  let scope = "openrouter" in
  let label = function
    | Keeper_provider_attempt_effect_core.No_effect_observed -> "no_effect_observed"
    | Keeper_provider_attempt_effect_core.Effect_attempted -> "effect_attempted"
    | Keeper_provider_attempt_effect_core.Observation_unavailable -> "observation_unavailable"
  in
  let correction_lost effect_disposition =
    Keeper_internal_error.Tool_correction_lost
      { runtime_id = scope
      ; effect_disposition
      ; reject_count = 1
      ; cause = empty_turn_cause ~scope
      }
  in
  List.iter
    (fun (kind, effect_disposition, fence) ->
      let name = kind ^ " " ^ label effect_disposition in
      let err = Keeper_internal_error.core_error_of_masc_internal_error fence in
      let raw_error = Agent_core.Error.to_string err in
      let terminal = Keeper_turn_terminal.of_failure ~raw_error err in
      match
        Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
          ~core_error:err terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
      with
      | Some (Keeper_registry.Turn_effect_review _ as reason) ->
        (match
           Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
             ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)
             reason
         with
         | Some { blocker_class = Blocked_by_effect_review
                ; diagnostic = Some (Masc.Keeper_status_bridge_blocker.Effect_review { reason; code; _ })
                ; _ } ->
           Alcotest.(check bool) "the blocker preserves the original review"
             true
             (Keeper_turn_disposition.equal terminal.disposition
                (Keeper_turn_disposition.Effect_review_required { reason; code }))
         | Some _ | None -> Alcotest.fail (name ^ " lost its effect blocker"))
      | Some _ | None -> Alcotest.fail (name ^ " lost its effect review"))
    [ ( "fenced", Keeper_provider_attempt_effect_core.Effect_attempted
      , empty_turn_fence ~effect_disposition:Keeper_provider_attempt_effect_core.Effect_attempted ~scope () )
    ; ( "fenced", Keeper_provider_attempt_effect_core.Observation_unavailable
      , empty_turn_fence ~effect_disposition:Keeper_provider_attempt_effect_core.Observation_unavailable ~scope () )
    ; ( "correction_lost", Keeper_provider_attempt_effect_core.Effect_attempted
      , correction_lost Keeper_provider_attempt_effect_core.Effect_attempted )
    ; ( "correction_lost", Keeper_provider_attempt_effect_core.Observation_unavailable
      , correction_lost Keeper_provider_attempt_effect_core.Observation_unavailable )
    ]
;;

(* A turn_failures blocker is a count; the registry rebuilds it from the
   durable streak on boot and the typed cause is gone. The summary reads the
   newest execution receipt instead, so the operator sees what failed. Rows
   go through the receipt serializer into the receipt store, which is the
   path a failed turn writes. *)
let receipt_row ~keeper_name ~outcome ~terminal_reason ~error_message ~ended_at
  : Keeper_execution_receipt.t
  =
  { Keeper_execution_receipt.keeper_name
  ; trace_id = "trace-turn-failures"
  ; turn_count = Some 7
  ; agent_core_turn_count = None
  ; current_task_id = None
  ; outcome
  ; terminal_reason
  ; response_text_present = false
  ; completion_contract_result = Keeper_execution_receipt.Completion_observation_unknown
  ; actionable_signal = None
  ; tool_surface =
      { Keeper_execution_receipt.turn_lane = Masc.Keeper_agent_tool_surface.Lane_tool_optional }
  ; sandbox_kind = Keeper_types_profile_sandbox.Remote_ssh
  ; sandbox_root = None
  ; network_mode = Keeper_types_profile_sandbox.Network_none
  ; runtime_id = "runtime-1"
  ; runtime_selected_model = None
  ; runtime_attempt_count = 1
  ; runtime_lane_attempt_count = 1
  ; runtime_lane_evidence = None
  ; runtime_fallback_applied = false
  ; runtime_outcome = Keeper_execution_receipt.Runtime_failed
  ; agent_core_internal_runtime_allowed = true
  ; degraded_retry_applied = None
  ; degraded_retry_deferred = None
  ; stop_reason = None
  ; error_kind = None
  ; error_message
  ; started_at = "2026-09-23T00:38:00Z"
  ; ended_at
  ; extra_system_context_digest = None
  ; extra_system_context_injected_size = None
  ; extra_system_context_computed_size = None
  }
;;

let contains haystack needle =
  let n = String.length needle in
  let h = String.length haystack in
  let rec go i = i + n <= h && (String.equal (String.sub haystack i n) needle || go (i + 1)) in
  go 0
;;

(* The roster row reads the newest receipt, so each append
   tells that workspace's roster readers to reread the Keeper. *)
let rate_limited =
  Keeper_terminal_reason.Failed
    (Agent_core.Error.Api
       (Agent_core.Retry.RateLimited
          { message = "Rate limited: Rate limit reached for requests"; retry_after = None }))
;;

let test_receipt_append_announces_the_keeper_row () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "keeper_receipt_row_" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let config = Workspace.default_config base_path in
    let listen ~id heard =
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match
            Json_util.assoc_string_opt "type" event.ext_payload,
            Json_util.assoc_string_opt "name" event.ext_payload
          with
          | Some kind, Some name when String.equal kind Keeper_row_broadcast.row_changed_event ->
            heard := name :: !heard
          | (Some _ | None), (Some _ | None) -> ())
        ()
    in
    let here = ref [] in
    listen ~id:"receipt-row-here" here;
    Fun.protect
      ~finally:(fun () -> Sse.unsubscribe_external "receipt-row-here")
      (fun () ->
        Keeper_execution_receipt.append config
          (receipt_row ~keeper_name:"receipt-row" ~outcome:`Error
             ~terminal_reason:rate_limited ~error_message:None
             ~ended_at:"2026-09-23T00:38:12Z");
        Alcotest.(check (list string)) "an appended receipt announces its Keeper"
          [ "receipt-row" ] !here))
;;

let test_turn_failures_summary_names_the_newest_failed_receipt () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  let base_path = Filename.temp_dir "keeper_status_turn_failures_" "" in
  Fun.protect
    ~finally:(fun () ->
      Eio_guard.disable ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      let keeper_name = "turn-failures" in
      let store =
        Keeper_types_support.keeper_execution_receipt_store config keeper_name
      in
      let summary () =
        match
          Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
            ~latest_receipt:(fun () ->
              Keeper_execution_receipt.read_latest_receipt config keeper_name)
            (Keeper_registry.Turn_consecutive_failures 2)
        with
        | Some surface ->
          Alcotest.(check string)
            "class" "turn_failures" (Keeper_status_bridge.runtime_blocker_class_to_string surface.Keeper_status_bridge.blocker_class);
          Lazy.force surface.Keeper_status_bridge.summary
        | None -> Alcotest.fail "a turn failure streak must produce a blocker surface"
      in
      let empty = summary () in
      Alcotest.(check bool)
        "without a receipt the summary says no receipt names the cause"
        true
        (contains empty "no execution receipt");
      Dated_jsonl.append
        store
        (Keeper_execution_receipt.to_json
           (receipt_row
              ~keeper_name
              ~outcome:`Error
              ~terminal_reason:rate_limited
              ~error_message:(Some "Rate limited: Rate limit reached for requests")
              ~ended_at:"2026-09-23T00:38:12Z"));
      let meta = { (make_meta ()) with name = keeper_name } in
      let entry =
        ignore (Keeper_registry.For_testing.register ~base_path keeper_name meta);
        Fun.protect
          ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
          (fun () ->
            Keeper_registry.set_failure_reason ~base_path keeper_name
              (Some (Keeper_registry.Turn_consecutive_failures 2));
            Keeper_registry.get ~base_path keeper_name)
      in
      let retired = Keeper_status_bridge.read_runtime config meta ~registry_entry:entry in
      (match retired.fault with
       | Some surface -> Alcotest.(check bool) "a retired trace cannot explain a live streak"
           false (contains (Lazy.force surface.summary) "api_error_rate_limited")
       | None -> Alcotest.fail "the registry still has its failure streak");
      let trace_id = Result.get_ok (Keeper_id.Trace_id.of_string "trace-turn-failures") in
      let meta = { meta with runtime = { meta.runtime with trace_id } } in
      let mixed = Keeper_status_bridge.read_runtime config meta ~registry_entry:entry in
      Alcotest.(check bool) "the registry belongs to another trace" true
        (Keeper_status_bridge.trace_changed mixed && Option.is_none mixed.fault);
      let entry = Option.map (fun (row : Keeper_registry.registry_entry) -> { row with meta }) entry in
      let held = Keeper_status_bridge.read_runtime config meta ~registry_entry:entry in
      let failed = summary () in
      List.iter
        (fun (label, needle) ->
          Alcotest.(check bool) label true (contains failed needle))
        [ "keeps the streak count", "2 consecutive"
        ; "names the terminal reason", "api_error_rate_limited"
        ; "names the error message", "Rate limited: Rate limit reached for requests"
        ; "names when the failed turn ended", "2026-09-23T00:38:12Z"
        ];
      Dated_jsonl.append
        store
        (Keeper_execution_receipt.to_json
           (receipt_row
              ~keeper_name
              ~outcome:`Ok
              ~terminal_reason:Keeper_terminal_reason.Completed
              ~error_message:None
              ~ended_at:"2026-09-23T01:00:00Z"));
      let captured =
        match held.fault with
        | Some surface -> Lazy.force surface.Keeper_status_bridge.summary
        | None -> Alcotest.fail "lost the observed turn failure"
      in
      Alcotest.(check string)
        "a later receipt cannot change a captured blocker's cause" failed captured;
      let after_ok = summary () in
      Alcotest.(check bool)
        "a newer non-failed receipt is not presented as the cause"
        false
        (contains after_ok "api_error_rate_limited");
      Alcotest.(check bool)
        "the non-failed newest receipt is named as such"
        true
        (contains after_ok "not a failed turn");
      (* A provider wall-clock timeout ends the turn on the failure path with a
         cancelled receipt; that receipt is this streak's cause. *)
      Dated_jsonl.append
        store
        (Keeper_execution_receipt.to_json
           (receipt_row
              ~keeper_name
              ~outcome:`Cancelled
              ~terminal_reason:
                (Keeper_terminal_reason.Failed
                   (Agent_core.Error.Api
                      (Agent_core.Retry.Timeout
                         { message = "provider wall-clock timeout"; phase = None })))
              ~error_message:(Some "provider wall-clock timeout")
              ~ended_at:"2026-09-23T01:10:00Z"));
      let after_cancelled = summary () in
      List.iter
        (fun (label, needle) ->
          Alcotest.(check bool) label true (contains after_cancelled needle))
        [ "labels the cancelled turn", "cancelled"
        ; "names the cancelled turn's reason", "api_error_timeout"
        ; "names the cancelled turn's message", "provider wall-clock timeout"
        ];
      (* The cause rides whole: a receipt message longer than the preview
         helper's old 220-byte default -- a third of the live corpus, and the
         JSON error bodies among them unparseable once cut -- must reach the
         summary uncut, or every timeline reader loses the tail together. *)
      let long_cause =
        "Internal error: [masc_agent_core_error] {\"kind\":\"terminal_effect_failed\",\"failure_class\":\"dependency_unavailable\",\"effect_disposition\":\"effect_outcome_unknown\",\"detail\":{\"kind\":\"tool_failed\",\"internal_tool_name\":\"tool_execute\",\"attempt\":3,\"note\":\"a cause long enough to run past two hundred and twenty bytes so the old preview cut it mid-token\"}}"
      in
      Alcotest.(check bool)
        "the long cause is longer than the old preview cap"
        true
        (String.length long_cause > 220);
      Dated_jsonl.append
        store
        (Keeper_execution_receipt.to_json
           (receipt_row
              ~keeper_name
              ~outcome:`Error
              ~terminal_reason:
                (Keeper_terminal_reason.Failed
                   (Keeper_internal_error.core_error_of_masc_internal_error
                      (Keeper_internal_error.Terminal_effect_failed
                         { failure_class = Tool_result.Runtime_failure
                         ; effect_disposition = Tool_result.Effect_outcome_unknown
                         ; detail =
                             Keeper_terminal_effect_detail.Agent_core_terminal_effect
                               { detail = "tool_execute failed" }
                         })))
              ~error_message:(Some long_cause)
              ~ended_at:"2026-09-23T02:00:00Z"));
      let long_summary = summary () in
      Alcotest.(check string)
        "the whole long cause reaches the summary uncut"
        long_cause
        (String.sub long_summary
           (String.length long_summary - String.length long_cause)
           (String.length long_cause));
      (* #57730: a walk that tried two candidates and left a third uncalled
         inside the time its provider stated names all three, not only the
         failure it ended on. *)
      let module Evidence = Keeper_runtime_walk_evidence in
      let first_error = Agent_core.Error.Internal "first candidate refused" in
      let payment =
        Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
            { status = 402; retry_after = None; message = "budget exhausted" })
      in
      let stated_until = 1796628184. in
      let walked =
        { (receipt_row
             ~keeper_name
             ~outcome:`Error
             ~terminal_reason:(Keeper_terminal_reason.Failed payment)
             ~error_message:(Some "budget exhausted")
             ~ended_at:"2026-09-23T03:00:00Z")
          with
          runtime_lane_evidence =
            Some
              { Evidence.failures =
                  [ Evidence.observe_failure ~runtime_id:"first.runtime" ~attempt:0
                      ~dispatch:Runtime_attempt_dispatch.Dispatched first_error
                  ; Evidence.observe_failure ~runtime_id:"second.runtime" ~attempt:1
                      ~dispatch:Runtime_attempt_dispatch.Dispatched payment
                  ]
              ; terminal =
                  Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"second.runtime" ~attempt:1
                    ~held:[ { Evidence.runtime_id = "third.runtime"; until = stated_until } ]
                    payment
              }
        }
      in
      Dated_jsonl.append store (Keeper_execution_receipt.to_json walked);
      let walked_summary = summary () in
      List.iter
        (fun (label, needle) ->
          Alcotest.(check bool) label true (contains walked_summary needle))
        [ "keeps the cause's message", "budget exhausted"
        ; "names the first failed candidate with its failure"
        , "first.runtime failed: "
          ^ Keeper_request_failure.summary (Keeper_request_failure.of_core_error first_error)
        ; "names the candidate the turn ended on by its kind"
        , "second.runtime ended the turn ("
          ^ Keeper_request_failure.Failure_kind.to_wire
              (Keeper_request_failure.failure_kind
                 (Keeper_request_failure.of_core_error payment))
          ^ ")"
        ; "names the uncalled candidate", "third.runtime not called"
        ; "names the time its provider stated"
        , Runtime_candidate_standing.provider_hold_until_text stated_until
        ];
      Alcotest.(check bool)
        "does not repeat the ending candidate's message"
        false
        (contains walked_summary "second.runtime failed"))
;;

let () =
  Alcotest.run
    "keeper_status_bridge"
    [
( "timestamp age sentinel SSOT",
        [ Alcotest.test_case
            "missing timestamps do not become zero age"
            `Quick
            test_age_seconds_preserves_missing_timestamp
        ] );
      ( "metrics window producer contract",
        [ Alcotest.test_case
            "producer-shaped turn rows reach the summary"
            `Quick
            test_producer_shaped_turn_rows_reach_the_summary
        ] );
      ( "tool audit read from the files",
        [ Alcotest.test_case
            "the audit follows the rows appended"
            `Quick
            test_the_tool_audit_follows_the_rows_appended;
          Alcotest.test_case
            "same-count rotation observes the latest retained Turn"
            `Quick
            test_tool_audit_observes_same_count_rotation_and_pruning;
          Alcotest.test_case
            "a recreated Keeper is read from its own files"
            `Quick
            test_a_recreated_keeper_is_read_from_its_own_files
        ] );
      ( "profile default override provenance",
        [
          Alcotest.test_case
            "empty live identity inherits TOML without drift"
            `Quick
            test_empty_live_meta_does_not_mask_profile_defaults_as_overrides;
          Alcotest.test_case
            "non-empty live identity still reports override"
            `Quick
            test_nonempty_live_meta_still_reports_profile_override;
        ] );
      ( "shutdown operation phase projection",
        [
          Alcotest.test_case
            "phase names are pinned for wire consumers"
            `Quick
            test_shutdown_phase_names_are_pinned;
          Alcotest.test_case
            "the latest operation phase and the fence cover one inventory"
            `Quick
            test_shutdown_reading;
        ] );
      ( "keeper diagnostic wire vocabulary",
        [
          Alcotest.test_case
            "quiet_reason strings are pinned for the dashboard union"
            `Quick
            test_quiet_reason_wire_strings_are_pinned;
          Alcotest.test_case
            "next_action_path strings are pinned for the dashboard union"
            `Quick
            test_next_action_path_wire_strings_are_pinned;
        ] );
    ( "blocker_class_vocabulary"
    , [ Alcotest.test_case
          "typed exhaustion reaches runtime_exhausted"
          `Quick
          test_exhaustion_reaches_the_runtime_exhausted_class
      ; Alcotest.test_case
          "provider error without a reason stays provider_runtime_error"
          `Quick
          test_provider_error_without_reason_stays_provider_error
      ] );
    ( "turn_failures blocker cause"
    , [ Alcotest.test_case
          "summary names the newest failed receipt"
          `Quick
          test_turn_failures_summary_names_the_newest_failed_receipt
      ; Alcotest.test_case
          "an appended receipt announces the Keeper row"
          `Quick
          test_receipt_append_announces_the_keeper_row
      ] );
    ( "provider error attribution"
    , [ Alcotest.test_case
          "a provider error names the runtime that returned it"
          `Quick
          test_a_provider_error_names_the_runtime_that_returned_it
      ] );
    ( "fenced empty-turn marker"
    , [ Alcotest.test_case
          "the typed empty turn is recorded with its marker"
          `Quick
          test_fenced_empty_turn_is_recorded_with_its_marker
      ; Alcotest.test_case
          "a non-empty fence keeps no marker"
          `Quick
          test_fenced_non_empty_turn_keeps_no_marker
      ; Alcotest.test_case
          "an empty turn that may have had an effect keeps no marker"
          `Quick
          test_fenced_empty_turn_with_a_possible_effect_keeps_no_marker
      ] );
    ]
;;
