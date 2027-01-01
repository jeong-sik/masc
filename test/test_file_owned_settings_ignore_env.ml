(* A setting the runtime file alone feeds never reads the process environment.

   The probe runs against every such registry row. Which rows those are is
   written out below as their runtime.toml keys, so a row that goes back to the
   environment fails a case instead of dropping out of the probe unseen, and
   a row added later needs its key there. Each row is probed from a shell that exports
   nothing for its name. A candidate value that changes what the row's reader
   returns, while the name is not declared, proves the reader consults the
   environment. Once the loader has declared the names, the same environment
   value must change nothing, and the boot store must answer exactly as the
   environment did.

   What a value has to mean is judged where the file's text is validated, the
   check that saving, previewing, the deployment check and the boot load share:
   a value its row refuses is an issue under its runtime.toml key, and the load
   stores nothing from that file. *)
open Alcotest

module R = Keeper_runtime_setting_registry

let with_env = Masc_test_deps.with_process_env

let read (row : R.setting) =
  match R.effective_value row with
  | value -> Ok value
  | exception Env_config_core.Config_error message -> Error message
;;

(* Values of the row's own kind. Rows differ in range and in what a string may
   be, so there are several; the first that moves the reader is the probe. *)
let candidates (row : R.setting) =
  match row.value_kind with
  | R.Boolean -> [ "true"; "false" ]
  | R.Integer _ -> [ "1"; "7"; "100"; "5000"; "86400" ]
  | R.Float _ -> [ "0.5"; "7.5"; "100.5"; "5000.5" ]
  | R.String -> [ "probe-value"; "http://probe.invalid:1"; "none"; "brave" ]
;;

let file_owned_rows =
  List.filter (fun row -> not (R.reads_process_env row)) R.toml_settings
;;

(* The runtime.toml key of every row the file alone feeds, in registry order.
   [file_owned_rows] is derived from the registry, so a row that goes back to
   the environment would leave every case here without a failure; this list
   is what notices. A change that moves a row to the file adds its key here,
   and one that moves a row back to the environment or removes it takes the
   key out. *)
let file_owned_keys =
  [ "turn.lane_admission_wait_budget_sec"
  ; "reactive.enabled"
  ; "autonomous.enabled"
  ; "autonomous.wake_prompt"
  ; "turn.stall_retry_interval_sec"
  ; "turn.stall_retry_max"
  ; "heartbeat.interval_sec"
  ; "heartbeat.snapshot_sec"
  ; "heartbeat.work_as_heartbeat"
  ; "heartbeat.sleep_chunk_sec"
  ; "heartbeat.rate_limit_backoff_cap_sec"
  ; "heartbeat.resting_usage_read_interval_sec"
  ; "heartbeat.turn_tick_sec"
  ; "heartbeat.body_timeout_sec"
  ; "wire_capture.enabled"
  ; "wire_capture.retention_days"
  ; "wire_capture.max_bytes"
  ; "debug.enabled"
  ; "process_memory_log.enabled"
  ; "process_memory_log.interval_sec"
  ; "operator.executor_domain_count"
  ; "operator.workspace_file_max_read_bytes"
  ; "operator.keeper_list_cache_ttl_sec"
  ; "host_pressure.fd_poll_interval_sec"
  ; "turn.batch_limit"
  ; "turn.temperature"
  ; "turn.compaction_anchor_max_bytes"
  ; "turn.enable_thinking"
  ; "turn.stream_idle_timeout_sec"
  ; "turn.first_event_timeout_sec"
  ; "turn.provider_call_deadline_sec"
  ; "turn.admission_max_events"
  ; "patch_walks.max_concurrent"
  ; "patch_walks.browser_max_concurrent"
  ; "patch_walks.answer_retention_days"
  ; "turn.own_board_posts_max"
  ; "turn.fleet_messages_max"
  ; "turn.own_turns_max"
  ; "turn.own_calls_per_turn"
  ; "turn.checkpoint_save_min_interval_sec"
  ; "turn.redact_account_names"
  ; "approval.wait_sec"
  ; "approval.late_window_sec"
  ; "approval.judge_max_concurrent"
  ; "approval.judge_thinking_blocks"
  ; "approval.judge_stderr_bytes"
  ; "approval.judge_reads_instructions_and_results"
  ; "heartbeat.stage_timing_ring_size"
  ; "supervisor.sweep_sec"
  ; "metrics.max_bytes"
  ; "metrics.max_rotated"
  ; "metrics.store_max_bytes"
  ; "metrics.telemetry_max_bytes"
  ; "memory_os.recall"
  ; "memory_os.facts_max_bytes"
  ; "memory_os.read_max_turns"
  ; "memory_os.digest_max_bytes"
  ; "wiki_contents.enabled"
  ; "memory_os.librarian"
  ; "vision.max_image_bytes"
  ; "vision.max_output_tokens"
  ; "vision.candidate_backoff_base_sec"
  ; "vision.candidate_backoff_max_sec"
  ; "vision.max_dimension"
  ; "generated_media.max_bytes"
  ; "peer_artifact.max_bytes"
  ; "result_filter.memory_bytes"
  ; "result_filter.fuel"
  ; "result_filter.concurrent"
  ; "attachments.max_bytes"
  ; "attachments.max_video_bytes"
  ; "keeper_oauth.registration_name"
  ; "keeper_oauth.callback_path"
  ; "keeper_oauth.login_window_sec"
  ; "keeper_oauth.request_timeout_sec"
  ; "keeper_oauth.user_agent_product"
  ; "keeper_oauth.cimd_enabled"
  ; "keeper_oauth.cimd_name"
  ; "keeper_oauth.cimd_path"
  ; "keeper_oauth.cimd_loopback"
  ; "mcp_client.client_name"
  ; "mcp_client.client_title"
  ; "mcp_client.user_agent_product"
  ; "one_password.op"
  ; "one_password.service_account_token_file"
  ; "one_password.read_timeout_sec"
  ; "slack.ping_interval_sec"
  ; "slack_socket.reconnect_first_wait_sec"
  ; "slack_socket.reconnect_max_wait_sec"
  ; "slack_files.download_deadline_sec"
  ; "slack_files.upload_timeout_sec"
  ; "discord_files.download_deadline_sec"
  ; "discord_files.upload_timeout_sec"
  ; "slack_events.read_before_ack_sec"
  ; "slack_caches.user_info_ttl_sec"
  ; "slack_caches.user_info_failure_ttl_sec"
  ; "slack_caches.context_max_entries"
  ; "transport.h2_max_concurrent_streams"
  ; "transport.h2_max_pending_response_bytes"
  ; "transport.h2_initial_window_size"
  ; "transport.h1_read_buffer_size"
  ; "transport.https_port"
  ; "transport.tls_cert_file"
  ; "transport.tls_key_file"
  ; "transport.http_base_url"
  ; "transport.connector_preview_interval_sec"
  ; "transport.mcp_task_after_sec"
  ; "transport.rate_limit_per_sec"
  ; "transport.rate_burst"
  ; "transport.agent_rate_limit_per_sec"
  ; "transport.agent_rate_burst"
  ; "transport.rate_limit_cleanup_interval_sec"
  ; "transport.rate_limit_entry_max_age_sec"
  ; "transport.rate_limit_max_entries"
  ; "transport.rate_limit_full_entry_max_age_sec"
  ; "transport.list_page_size"
  ; "transport.sse_connect_max_in_window"
  ; "transport.sse_reconnect_min_interval_s"
  ; "transport.sse_connect_window_s"
  ; "transport.tcp_listen_backlog"
  ; "transport.channel_gate_max_content_bytes"
  ; "maintenance.jsonl_retention_days"
  ; "maintenance.pulse_interval_sec"
  ; "maintenance.repo_sync_interval_sec"
  ; "maintenance.schedule_runner_interval_sec"
  ; "maintenance.runtime_manifest_retention_days"
  ; "maintenance.terminal_schedule_retention_days"
  ; "maintenance.task_archive_retention_days"
  ; "maintenance.checkpoint_history_retained"
  ; "maintenance.completion_review_retention_days"
  ; "maintenance.webhook_retention_days"
  ; "workspace_cleanup.interval_sec"
  ; "workspace_cleanup.builds"
  ; "workspace_cleanup.builds_retention_sec"
  ; "workspace_cleanup.remote"
  ; "workspace_cleanup.remote_retention_sec"
  ; "workspace_cleanup.remote_timeout_sec"
  ; "transport.max_body_bytes"
  ; "transport.ws_max_inbound_frame_bytes"
  ; "transport.ws_max_inbound_message_bytes"
  ; "bootstrap.startup_stall_sec"
  ; "bootstrap.keeper_retry_sec"
  ; "session.max_age_sec"
  ; "session.sse_grace_period_sec"
  ; "voice_bridge.http_request_timeout_sec"
  ; "voice_bridge.audio_test_tone_timeout_sec"
  ; "voice_bridge.whisper_model_url"
  ; "board.flush_interval_sec"
  ; "board.flusher_inbox_capacity"
  ; "sandbox.microvm_memory"
  ; "sandbox.microvm_cpus"
  ; "sandbox.firecracker_worker_memory"
  ; "sandbox.document_renderer_runtime"
  ; "sandbox.microvm_dns"
  ; "sandbox.pids_limit"
  ; "sandbox.nofile_limit"
  ; "sandbox.memory"
  ; "sandbox.tmpfs_size"
  ; "official_clients.muse_permission_profile"
  ; "official_clients.client_name"
  ; "official_clients.client_title"
  ; "official_clients.admission_timeout_sec"
  ; "official_clients.session_idle_sec"
  ; "official_clients.context_rollover_threshold"
  ; "official_clients.compaction_keep_ratio"
  ; "sandbox.microvm_remove_timeout_sec"
  ; "sandbox.answer_timeout_sec"
  ; "sandbox.microvm_connect_timeout_sec"
  ; "sandbox.microvm_work_volume_size"
  ; "sandbox.microvm_build_volume_size"
  ; "sandbox.docker_playground_root"
  ; "sandbox.ssh_preflight_ttl_sec"
  ; "sandbox.ssh_preflight_read_ttl_sec"
  ; "sandbox.ssh_preflight_disk_free_min_kib"
  ; "sandbox.seccomp_profile"
  ; "sandbox.require_rootless"
  ; "sandbox.require_userns"
  ; "web_search.searxng_url"
  ; "web_search.brave_url"
  ; "web_search.tavily_url"
  ; "web_search.exa_url"
  ; "web_search.ollama_url"
  ; "web_search.zai_url"
  ; "web_search.provider_order"
  ; "web_search.timeout_sec"
  ; "web_search.cache_ttl_sec"
  ; "web_search.searxng_image"
  ; "lane_addons.control_command_timeout_sec"
  ; "dashboard.keeper_action_stale_sec"
  ; "dashboard.access_change_ring_entries"
  ; "dashboard.activity_summary_rows"
  ; "dashboard.office_editor_url"
  ; "dashboard.office_editor_masc_url"
  ; "dashboard.office_editor_secret_file"
  ; "dashboard.office_editor_socket_folder"
  ; "dashboard.agent_stuck_threshold_sec"
  ]
;;

(* These readers take the boot store directly, never the environment, so no
   environment value can move them. *)
let store_only_names =
  [ "MASC_KEEPER_MICROVM_MEMORY"
  ; "MASC_KEEPER_MICROVM_CPUS"
  ; "MASC_FIRECRACKER_WORKER_MEMORY"
  ; Env_config_keeper.KeeperKeepalive.turn_tick_sec_env
  ; Env_config_runtime.Lane_addon_control.store_name
  ]
;;

let declare () =
  Config_boot_overrides.declare_file_owned R.file_owned_env_names
;;

(* [Some name] when the probe moved the reader, so the rule was checked. *)
let probe (row : R.setting) =
  with_env row.env_name None (fun () ->
    Config_boot_overrides.reset_for_tests ();
    let baseline = read row in
    let moves candidate =
      with_env row.env_name (Some candidate) (fun () -> read row <> baseline)
    in
    match List.find_opt moves (candidates row) with
    | None -> None
    | Some candidate ->
      let through_env = with_env row.env_name (Some candidate) (fun () -> read row) in
      declare ();
      with_env row.env_name (Some candidate) (fun () ->
        check bool (row.env_name ^ " ignores the process environment") true
          (read row = baseline));
      Config_boot_overrides.set row.env_name candidate;
      check bool (row.env_name ^ " reads the boot store as it read the environment")
        true (read row = through_env);
      Config_boot_overrides.reset_for_tests ();
      Some row.env_name)
;;

let test_the_environment_does_not_reach_a_file_owned_reader () =
  let probed = List.map (fun row -> row, probe row) file_owned_rows in
  Config_boot_overrides.reset_for_tests ();
  List.iter
    (fun ((row : R.setting), outcome) ->
       if Option.is_none outcome && not (List.mem row.env_name store_only_names)
       then
         failf
           "no candidate moved the reader of %s, so the rule was not checked for it: add a value of its kind"
           row.env_name)
    probed;
  check bool "the probe moved at least one reader" true
    (List.exists (fun (_, outcome) -> Option.is_some outcome) probed)
;;

let test_the_file_owned_keys_are_the_written_ones () =
  let registry_keys =
    List.map
      (fun (row : R.setting) ->
         match R.toml_key_opt row with
         | Some key -> key
         | None -> failf "%s is file-owned but has no runtime.toml key" row.env_name)
      file_owned_rows
  in
  let absent_from keys = List.filter (fun key -> not (List.mem key keys)) in
  let not_written = absent_from file_owned_keys registry_keys in
  let no_longer_file_owned = absent_from registry_keys file_owned_keys in
  if not_written <> [] || no_longer_file_owned <> []
  then
    failf
      "the file-owned runtime.toml keys are not the written ones. File-owned but not written: [%s]. Written but not file-owned: [%s]. Update file_owned_keys in the change that moves the row."
      (String.concat "; " not_written)
      (String.concat "; " no_longer_file_owned)
;;

let with_empty_base_path f =
  let base_path = Filename.temp_dir "masc-file-owned" "" in
  Fun.protect
    ~finally:(fun () -> try Unix.rmdir base_path with Unix.Unix_error _ -> ())
    (fun () -> f base_path)
;;

let test_the_loader_declares_the_file_owned_names () =
  Config_boot_overrides.reset_for_tests ();
  with_empty_base_path (fun base_path ->
    (match Keeper_runtime_config.load_and_apply ~base_path with
     | Ok count -> check int "no runtime.toml, no override" 0 count
     | Error error -> fail (Keeper_runtime_config.load_failure_to_string error));
    check bool "the registry has file-owned rows" true (file_owned_rows <> []);
    List.iter
      (fun (row : R.setting) ->
         check bool (row.env_name ^ " is declared") true
           (Config_boot_overrides.is_file_owned row.env_name))
      file_owned_rows;
    List.iter
      (fun (row : R.setting) ->
         if R.reads_process_env row
         then
           check bool (row.env_name ^ " is not declared") false
             (Config_boot_overrides.is_file_owned row.env_name))
      R.all);
  Config_boot_overrides.reset_for_tests ()
;;

(* A base path whose runtime.toml holds [content]. *)
let with_runtime_toml content f =
  let base_path = Filename.temp_dir "masc-file-owned" "" in
  let masc_dir = Filename.concat base_path ".masc" in
  let config_dir = Filename.concat masc_dir "config" in
  let path = Filename.concat config_dir Config_dir_resolver.runtime_toml_filename in
  Unix.mkdir masc_dir 0o755;
  Unix.mkdir config_dir 0o755;
  let channel = open_out_bin path in
  output_string channel content;
  close_out channel;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun remove -> try remove () with Sys_error _ | Unix.Unix_error _ -> ())
        [ (fun () -> Sys.remove path)
        ; (fun () -> Unix.rmdir config_dir)
        ; (fun () -> Unix.rmdir masc_dir)
        ; (fun () -> Unix.rmdir base_path)
        ])
    (fun () -> f base_path)
;;

(* A [turn] value outside the declared range, so the load fails in validation. *)
let out_of_range_runtime_toml = "[turn]\nstream_idle_timeout_sec = 0\n"

let test_a_load_that_fails_declares_nothing () =
  Config_boot_overrides.reset_for_tests ();
  with_runtime_toml out_of_range_runtime_toml (fun base_path ->
    (match Keeper_runtime_config.load_and_apply ~base_path with
     | Ok _ -> fail "a runtime.toml with an out-of-range value was applied"
     | Error failure ->
       check bool "the load fails in validation" true
         (failure.Keeper_runtime_config.kind = Keeper_runtime_config.Validate));
    List.iter
      (fun (row : R.setting) ->
         check bool (row.env_name ^ " is not declared after a failed load") false
           (Config_boot_overrides.is_file_owned row.env_name))
      file_owned_rows);
  Config_boot_overrides.reset_for_tests ()
;;

let wake_prompt_name = "MASC_KEEPER_AUTONOMOUS_WAKE_PROMPT"
let max_bytes_name = "MASC_KEEPER_METRICS_MAX_BYTES"

let mentions ~affix text =
  let affix_length = String.length affix in
  let rec from index =
    index + affix_length <= String.length text
    && (String.equal (String.sub text index affix_length) affix || from (index + 1))
  in
  from 0
;;

(* Both keys have the type and range their rows declare. The wake prompt's row
   refuses a blank one, and [metrics.max_bytes] is in the same file. *)
let blank_wake_prompt_runtime_toml =
  "[metrics]\nmax_bytes = 4096\n\n[autonomous]\nwake_prompt = \"\"\n"
;;

let test_a_value_its_reader_rejects_fails_the_load () =
  Config_boot_overrides.reset_for_tests ();
  with_runtime_toml blank_wake_prompt_runtime_toml (fun base_path ->
    (match Keeper_runtime_config.load_and_apply ~base_path with
     | Ok _ -> fail "a blank wake prompt was applied"
     | Error failure ->
       check bool "the load fails in validation" true
         (failure.Keeper_runtime_config.kind = Keeper_runtime_config.Validate);
       check bool "the message names the runtime.toml key" true
         (mentions ~affix:"autonomous.wake_prompt" failure.Keeper_runtime_config.message));
    check (option string) "the rejected value is not left in the store" None
      (Config_boot_overrides.get_opt wake_prompt_name);
    check (option string) "a value stored before the rejection is not left either" None
      (Config_boot_overrides.get_opt max_bytes_name);
    check bool "the failed load declares nothing" false
      (Config_boot_overrides.is_file_owned wake_prompt_name));
  Config_boot_overrides.reset_for_tests ()
;;

let test_a_rejected_load_restores_what_the_store_held () =
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.set max_bytes_name "2048";
  with_runtime_toml blank_wake_prompt_runtime_toml (fun base_path ->
    (match Keeper_runtime_config.load_and_apply ~base_path with
     | Ok _ -> fail "a blank wake prompt was applied"
     | Error _ -> ());
    check (option string) "the earlier value is back" (Some "2048")
      (Config_boot_overrides.get_opt max_bytes_name);
    check (option string) "the rejected value is not left" None
      (Config_boot_overrides.get_opt wake_prompt_name));
  Config_boot_overrides.reset_for_tests ()
;;

(* One refused value per row that judges what its value means. The text check
   is the one the dashboard's save and preview, [masc config set] and the
   deployment check call, so a value refused here cannot be written and then
   stop the next boot. *)
let refused_meanings =
  [ "autonomous.wake_prompt", "[autonomous]\nwake_prompt = \"\"\n"
  ; "keeper_oauth.registration_name", "[keeper_oauth]\nregistration_name = \" \"\n"
  ; "keeper_oauth.cimd_name", "[keeper_oauth]\ncimd_name = \"a\\nb\"\n"
  ; "keeper_oauth.cimd_path", "[keeper_oauth]\ncimd_path = \"/oauth/../client.json\"\n"
  ; "keeper_oauth.callback_path", "[keeper_oauth]\ncallback_path = \"//example.org/redirect\"\n"
  ; "keeper_oauth.callback_path", "[keeper_oauth]\ncallback_path = \"/oauth/masc-client.json\"\n"
  ; "keeper_oauth.cimd_path", "[keeper_oauth]\ncimd_path = \"/api/v1/keepers/oauth/providers\"\n"
  ; "keeper_oauth.cimd_path", "[keeper_oauth]\ncimd_path = \"/oauth/app.json?user=name\"\n"
  ; "keeper_oauth.user_agent_product", "[keeper_oauth]\nuser_agent_product = \"masc/1.0\"\n"
  ; "keeper_oauth.user_agent_product", "[keeper_oauth]\nuser_agent_product = \"Claude Code\"\n"
  ; "mcp_client.client_name", "[mcp_client]\nclient_name = \" \"\n"
  ; "mcp_client.client_name", "[mcp_client]\nclient_name = \"a\\nb\"\n"
  ; "mcp_client.client_title", "[mcp_client]\nclient_title = \" \"\n"
  ; "mcp_client.user_agent_product", "[mcp_client]\nuser_agent_product = \"masc/1.0\"\n"
  ; "mcp_client.user_agent_product", "[mcp_client]\nuser_agent_product = \"Claude Code\"\n"
  ; "official_clients.client_name", "[official_clients]\nclient_name = \" \"\n"
  ; "official_clients.client_name", "[official_clients]\nclient_name = \"a\\nb\"\n"
  ; "official_clients.client_title", "[official_clients]\nclient_title = \" \"\n"
  ; ( "autonomous.wake_prompt"
    , Printf.sprintf
        "[autonomous]\nwake_prompt = \"%s\"\n"
        (String.make (Env_config_keeper.KeeperAutonomous.max_wake_prompt_bytes + 1) 'a') )
  ; "sandbox.microvm_memory", "[sandbox]\nmicrovm_memory = \"8\"\n"
  ; "sandbox.firecracker_worker_memory", "[sandbox]\nfirecracker_worker_memory = \"1g\"\n"
  ; "sandbox.document_renderer_runtime", "[sandbox]\ndocument_renderer_runtime = \"podman\"\n"
  ; "heartbeat.turn_tick_sec", "[heartbeat]\nturn_tick_sec = \"0\"\n"
  ; "sandbox.microvm_dns", "[sandbox]\nmicrovm_dns = \"127.0.0.1\"\n"
  ; "web_search.provider_order", "[web_search]\nprovider_order = \"auto\"\n"
  ; "web_search.searxng_url", "[web_search]\nsearxng_url = \"ftp://search.example\"\n"
  ; ( "web_search.searxng_url"
    , "[web_search]\nsearxng_url = \"http://user:secret@search.example\"\n" )
  ; "web_search.searxng_image", "[web_search]\nsearxng_image = \" \"\n"
  ; ( "voice_bridge.whisper_model_url"
    , "[voice_bridge]\nwhisper_model_url = \"http://models.example/ggml-small.bin\"\n" )
  ; ( "voice_bridge.whisper_model_url"
    , "[voice_bridge]\nwhisper_model_url = \"https://models.example/ggml/\"\n" )
  ; ( "voice_bridge.whisper_model_url"
    , "[voice_bridge]\nwhisper_model_url = \"https://models.example/ggml/..\"\n" )
  ; ( "voice_bridge.whisper_model_url"
    , "[voice_bridge]\nwhisper_model_url = \"https://user:secret@models.example/a.bin\"\n" )
  ]
;;

let test_the_text_check_refuses_a_value_its_row_rejects () =
  List.iter
    (fun (key, source) ->
       Config_boot_overrides.reset_for_tests ();
       (match Keeper_runtime_config.validate_source_text source with
        | Error detail -> failf "%s did not parse: %s" key detail
        | Ok report ->
          (match report.Keeper_runtime_config.issues with
           | [ issue ] ->
             check string "the issue is under the runtime.toml key" key
               issue.Keeper_runtime_config.key;
             check bool "the issue refuses the text" true
               (issue.Keeper_runtime_config.severity = Keeper_runtime_config.Error);
             check bool (key ^ ": the reason names no environment variable") false
               (mentions ~affix:"MASC_" issue.Keeper_runtime_config.detail)
           | issues -> failf "%s gave %d issues, not one" key (List.length issues)));
       with_runtime_toml source (fun base_path ->
         match Keeper_runtime_config.load_and_apply ~base_path with
         | Ok _ -> failf "%s was applied" key
         | Error failure ->
           check bool "the load names the same key" true
             (mentions ~affix:key failure.Keeper_runtime_config.message)))
    refused_meanings;
  Config_boot_overrides.reset_for_tests ()
;;

(* Blank is unset for the three rows that have a default to fall back to, and
   the text check agrees with their readers. *)
let test_the_text_check_accepts_what_the_rows_accept () =
  List.iter
    (fun source ->
       match Keeper_runtime_config.validate_source_text source with
       | Error detail -> failf "%S did not parse: %s" source detail
       | Ok report ->
         check bool (source ^ " is accepted") true
           (Keeper_runtime_config.validation_report_is_valid report))
    [ "[autonomous]\nwake_prompt = \"what changed?\"\n"
    ; "[sandbox]\nmicrovm_memory = \"8g\"\nmicrovm_dns = \"168.126.63.1\"\n"
    ; "[sandbox]\nmicrovm_memory = \"\"\nmicrovm_dns = \"\"\n"
    ; "[heartbeat]\nturn_tick_sec = \"\"\n"
    ; "[heartbeat]\nturn_tick_sec = \"off\"\n"
    ; "[heartbeat]\nturn_tick_sec = \"60\"\n"
    ; "[web_search]\nsearxng_url = \"https://search.example:8443/\"\n"
    ; "[web_search]\nsearxng_url = \"\"\n"
    ]
;;

let test_keeper_oauth_uses_workspace_toml () =
  let module Oauth = Env_config_runtime.Keeper_oauth in
  let module Mcp_cfg = Env_config_runtime.Mcp_client_config in
  let module Official = Env_config_runtime.Official_clients in
  Config_boot_overrides.reset_for_tests ();
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
    with_runtime_toml
      {|[keeper_oauth]
registration_name = "MASC Workspace"
callback_path = "/oauth/return"
login_window_sec = 420
request_timeout_sec = 25.0
user_agent_product = "masc-workspace"
cimd_enabled = false
cimd_name = "MASC Desktop"
cimd_path = "/oauth/desktop.json"
cimd_loopback = false

[mcp_client]
client_name = "MASC Client"
client_title = "MASC Client Title"
user_agent_product = "masc-mcp"

[official_clients]
client_name = "masc-host"
client_title = "MASC Host"
|}
      (fun base_path ->
        (match Keeper_runtime_config.load_and_apply ~base_path with
         | Ok _ -> ()
         | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
        check string "dynamic client" "MASC Workspace" (Oauth.registration_name.read ());
        check string "callback" "/oauth/return" (Oauth.callback_path.read ());
        check int "consent window" 420 (Oauth.login_window_sec.read ());
        check (float 0.0) "oauth timeout" 25.0 (Oauth.request_timeout_sec.read ());
        check string "oauth user-agent product" "masc-workspace"
          (Oauth.user_agent_product.read ());
        check bool "publication" false (Oauth.cimd_enabled.read ());
        check string "document name" "MASC Desktop" (Oauth.cimd_name.read ());
        check string "document path" "/oauth/desktop.json" (Oauth.cimd_path.read ());
        check bool "external callbacks only" false (Oauth.cimd_loopback.read ());
        check string "outbound MCP client" "MASC Client" (Mcp_cfg.client_name.read ());
        check string "outbound MCP client title" "MASC Client Title"
          (Mcp_cfg.client_title.read ());
        check string "outbound MCP user-agent product" "masc-mcp"
          (Mcp_cfg.user_agent_product.read ());
        check string "official clients name" "masc-host" (Official.client_name ());
        check string "official clients title" "MASC Host" (Official.client_title ())))
;;

let test_a_value_its_reader_accepts_stays_applied () =
  Config_boot_overrides.reset_for_tests ();
  with_runtime_toml
    "[metrics]\nmax_bytes = 4096\n\n[autonomous]\nwake_prompt = \"what changed?\"\n"
    (fun base_path ->
       (match Keeper_runtime_config.load_and_apply ~base_path with
        | Ok count -> check int "both keys are applied" 2 count
        | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
       check (option string) "the metrics value is in the store" (Some "4096")
         (Config_boot_overrides.get_opt max_bytes_name);
       check (option string) "the wake prompt is in the store" (Some "what changed?")
         (Config_boot_overrides.get_opt wake_prompt_name);
       check bool "the names stay declared" true
         (Config_boot_overrides.is_file_owned wake_prompt_name));
  Config_boot_overrides.reset_for_tests ()
;;

module Admission = Env_config_keeper.KeeperAdmissionBounds

let admission_key = "turn.admission_max_events"

let admission_runtime_toml value =
  Printf.sprintf "[turn]\nadmission_max_events = %d\n" value
;;

(* One row followed end to end, the turn admission bound. The registry names it
   under [turn], and the file's value reaches the intake's reader past another
   value in the environment. A row moved back to the environment or a renamed
   key fails here; the probe above skips a row that leaves the file-owned set. *)
let test_the_turn_admission_bound_comes_from_the_file () =
  Config_boot_overrides.reset_for_tests ();
  (match R.find_by_toml_key admission_key with
   | None -> failf "the registry has no row for %s" admission_key
   | Some row ->
     check string "the row is the admission bound's" Admission.max_events_env_key
       row.env_name;
     check bool "the file alone feeds the row" false (R.reads_process_env row));
  with_env Admission.max_events_env_key (Some "9") (fun () ->
    with_runtime_toml (admission_runtime_toml 7) (fun base_path ->
      (match Keeper_runtime_config.load_and_apply ~base_path with
       | Ok count -> check int "the key is applied" 1 count
       | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
      check int "the reader returns the file's 7, not the environment's 9" 7
        (Admission.max_events ())));
  Config_boot_overrides.reset_for_tests ()
;;

(* The row's range is the reader's own floor and ceiling, so one step past
   either end is a value the load refuses instead of one the reader clamps.
   The validation report gives the reason as a value: the key is this row's
   and the value is out of its range. A key the registry does not know also
   fails the load, with another reason, so the load's failure alone would not
   tell a row that left the file from a value past the range. *)
let test_the_load_refuses_a_turn_admission_bound_outside_its_range () =
  List.iter
    (fun value ->
       Config_boot_overrides.reset_for_tests ();
       let source = admission_runtime_toml value in
       (match Keeper_runtime_config.validate_source_text source with
        | Error detail -> failf "%s = %d did not parse: %s" admission_key value detail
        | Ok report ->
          (match report.Keeper_runtime_config.issues with
           | [ issue ] ->
             check string "the issue is the admission key's" admission_key
               issue.Keeper_runtime_config.key;
             check bool "the value is out of the row's range" true
               (issue.Keeper_runtime_config.kind = Keeper_runtime_config.Out_of_range);
             check bool "the issue refuses the load" true
               (issue.Keeper_runtime_config.severity = Keeper_runtime_config.Error)
           | issues ->
             failf "%s = %d gave %d issues, not one" admission_key value
               (List.length issues)));
       with_runtime_toml source (fun base_path ->
         match Keeper_runtime_config.load_and_apply ~base_path with
         | Ok _ -> failf "%s = %d was applied" admission_key value
         | Error failure ->
           check bool "the load fails in validation" true
             (failure.Keeper_runtime_config.kind = Keeper_runtime_config.Validate)))
    [ Admission.max_events_floor - 1; Admission.max_events_ceiling + 1 ];
  Config_boot_overrides.reset_for_tests ()
;;

(* A float literal the file reads back as [value]. *)
let float_literal value =
  let text = Setting_display.float_to_string value in
  if String.exists (fun c -> Char.equal c '.' || Char.equal c 'e') text
  then text
  else text ^ ".0"
;;

(* One step past each end of the row's declared range: the integer next to a
   bound, the float next to it, or an excluded bound itself. Nothing is past
   an end of [int]. *)
let past_the_range (row : R.setting) =
  match row.value_range with
  | R.Unbounded -> []
  | R.Integer_range { min_inclusive; max_inclusive } ->
    List.filter_map
      Fun.id
      [ Option.bind min_inclusive (fun minimum ->
          if minimum = min_int then None else Some (string_of_int (minimum - 1)))
      ; Option.bind max_inclusive (fun maximum ->
          if maximum = max_int then None else Some (string_of_int (maximum + 1)))
      ]
  | R.Float_range { lower; upper } ->
    List.filter_map
      (Option.map float_literal)
      [ (match lower with
         | Some (Shared_types.Config_field_kind.Inclusive minimum) -> Some (Float.pred minimum)
         | Some (Shared_types.Config_field_kind.Exclusive minimum) -> Some minimum
         | None -> None)
      ; (match upper with
         | Some (Shared_types.Config_field_kind.Inclusive maximum) -> Some (Float.succ maximum)
         | Some (Shared_types.Config_field_kind.Exclusive maximum) -> Some maximum
         | None -> None)
      ]
;;

let runtime_toml_setting key literal =
  match String.index_opt key '.' with
  | None -> failf "%s has no table" key
  | Some dot ->
    Printf.sprintf
      "[%s]\n%s = %s\n"
      (String.sub key 0 dot)
      (String.sub key (dot + 1) (String.length key - dot - 1))
      literal
;;

let refuse_past_the_range (row : R.setting) key literal =
  Config_boot_overrides.reset_for_tests ();
  let source = runtime_toml_setting key literal in
  (match Keeper_runtime_config.validate_source_text source with
   | Error detail -> failf "%s = %s did not parse: %s" key literal detail
   | Ok report ->
     (match report.Keeper_runtime_config.issues with
      | [ issue ] ->
        check string "the issue is the row's key" key issue.Keeper_runtime_config.key;
        check bool (key ^ " = " ^ literal ^ " is out of the row's range") true
          (issue.Keeper_runtime_config.kind = Keeper_runtime_config.Out_of_range);
        check bool "the issue refuses the load" true
          (issue.Keeper_runtime_config.severity = Keeper_runtime_config.Error)
      | issues -> failf "%s = %s gave %d issues, not one" key literal (List.length issues)));
  with_runtime_toml source (fun base_path ->
    match Keeper_runtime_config.load_and_apply ~base_path with
    | Ok _ -> failf "%s = %s was applied" key literal
    | Error failure ->
      check bool (key ^ ": the load fails in validation") true
        (failure.Keeper_runtime_config.kind = Keeper_runtime_config.Validate);
      check (option string) (key ^ ": nothing is stored") None
        (Config_boot_overrides.get_opt row.env_name))
;;

(* A number row that says it has no end takes a negative number, and the server
   uses the number as the file has it. *)
let use_a_negative_number (row : R.setting) key literal =
  Config_boot_overrides.reset_for_tests ();
  with_runtime_toml (runtime_toml_setting key literal) (fun base_path ->
    (match Keeper_runtime_config.load_and_apply ~base_path with
     | Ok count -> check int (key ^ " = " ^ literal ^ " is applied") 1 count
     | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
    check string (key ^ ": the server uses the file's number") literal
      (R.effective_value row))
;;

(* Every written key, one step past its row's range, read from the registry.
   A number row that declares no range at all fails: it would skip the case
   unseen. A boolean or string row has no range, and what its value has to mean
   is judged by the text check above. *)
let test_the_load_refuses_a_file_owned_value_past_its_range () =
  List.iter
    (fun key ->
       match R.find_by_toml_key key with
       | None -> failf "the registry has no row for %s" key
       | Some row ->
         (match row.value_kind, row.value_range, past_the_range row with
          | (R.Integer _ | R.Float _), R.Unbounded, _ ->
            failf "%s is a number that declares no range" key
          | (R.Boolean | R.Integer _ | R.Float _ | R.String), _, (_ :: _ as literals) ->
            List.iter (refuse_past_the_range row key) literals
          | (R.Boolean | R.String), _, [] -> ()
          | R.Integer _, (R.Integer_range _ | R.Float_range _), [] ->
            use_a_negative_number row key "-1"
          | R.Float _, (R.Integer_range _ | R.Float_range _), [] ->
            use_a_negative_number row key "-1.5"))
    file_owned_keys;
  Config_boot_overrides.reset_for_tests ()
;;

module Lane_addon_control = Env_config_runtime.Lane_addon_control

(* The Lane Add-on engine deadline has no value in code. With nothing in the
   store the reader answers with the runtime.toml the binary carries, a value
   the row's own check accepts; a workspace runtime.toml value applied at boot
   answers instead. A value in the environment under the store name moves
   neither. *)
let test_the_lane_addon_control_deadline_comes_from_the_file () =
  Config_boot_overrides.reset_for_tests ();
  let key = Lane_addon_control.toml_key in
  let shipped =
    match Lane_addon_control.shipped_command_timeout_sec with
    | Ok seconds -> seconds
    | Error detail -> fail detail
  in
  (match
     Keeper_runtime_config.validate_source_text
       (runtime_toml_setting key (float_literal shipped))
   with
   | Error detail -> failf "the shipped %s did not parse: %s" key detail
   | Ok report ->
     check bool "the shipped value passes the row's check" true
       (Keeper_runtime_config.validation_report_is_valid report));
  with_env Lane_addon_control.store_name (Some "7.5") (fun () ->
    check (float 0.) "an empty store answers with the shipped value" shipped
      (Lane_addon_control.command_timeout_sec ());
    with_runtime_toml (runtime_toml_setting key "2.5") (fun base_path ->
      (match Keeper_runtime_config.load_and_apply ~base_path with
       | Ok count -> check int "the key is applied" 1 count
       | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
      check (float 0.) "the file's 2.5 answers, not the environment's 7.5" 2.5
        (Lane_addon_control.command_timeout_sec ())));
  Config_boot_overrides.reset_for_tests ()
;;

module Memory_log = Env_config_runtime.Process_memory_log

(* #30673: the memory log line is on in the runtime.toml this build carries.
   A workspace runtime.toml without the table keeps it on at that interval; one
   that turns it off or sets the interval is what the server starts with, past
   other values in the environment. *)
let test_the_process_memory_log_settings_come_from_the_file () =
  Config_boot_overrides.reset_for_tests ();
  with_env Memory_log.enabled_env (Some "false") (fun () ->
    with_env Memory_log.interval_env (Some "7.5") (fun () ->
      with_runtime_toml "[metrics]\nmax_bytes = 4096\n" (fun base_path ->
        (match Keeper_runtime_config.load_and_apply ~base_path with
         | Ok count -> check int "only the metrics key is applied" 1 count
         | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
        check bool "a file without the table keeps the shipped switch"
          (Shipped_runtime_toml.bool Memory_log.enabled_toml_key)
          (Memory_log.enabled ());
        check (float 0.) "a file without the table keeps the shipped interval"
          (Shipped_runtime_toml.float Memory_log.interval_toml_key)
          (Memory_log.interval_sec ()));
      Config_boot_overrides.reset_for_tests ();
      with_runtime_toml
        "[process_memory_log]\nenabled = false\ninterval_sec = 2.5\n"
        (fun base_path ->
           (match Keeper_runtime_config.load_and_apply ~base_path with
            | Ok count -> check int "both keys are applied" 2 count
            | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
           check bool "the file turns the line off" false (Memory_log.enabled ());
           check (float 0.) "the file's 2.5, not the environment's 7.5" 2.5
             (Memory_log.interval_sec ()))));
  Config_boot_overrides.reset_for_tests ()
;;

module Official_clients = Env_config_runtime.Official_clients

(* #54680: a Muse host starts in a HOME of its own, whose settings hold one
   setting, the permission profile this file names. A value that is not a
   name fails the load, and a profile the reader cannot give fails the host's
   start instead of leaving the file out. *)
let test_the_muse_permission_profile_comes_from_the_file () =
  let operator_home = Filename.temp_dir "masc-muse-operator" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree operator_home;
      Config_boot_overrides.reset_for_tests ())
  @@ fun () ->
  let host_settings () =
    let home = Filename.temp_dir "masc-muse-host-home" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree home) @@ fun () ->
    match Runtime_muse_home.operator_sign_in ~env:[| "HOME=" ^ operator_home |] with
    | Error detail -> Error detail
    | Ok sign_in ->
      Result.map
        (fun () -> Yojson.Safe.from_file (Filename.concat home ".config/muse/settings.json"))
        (Runtime_muse_home.prepare ~home sign_in)
  in
  let json = testable Yojson.Safe.pp Yojson.Safe.equal in
  let settings_for profile =
    `Assoc
      [ "schema_version", `Int 1
      ; ( "permissions"
        , `Assoc [ "schema_version", `Int 1; "default_profile", `String profile ] )
      ]
  in
  let load_fails content =
    Config_boot_overrides.reset_for_tests ();
    with_runtime_toml content (fun base_path ->
      Result.is_error (Keeper_runtime_config.load_and_apply ~base_path))
  in
  Config_boot_overrides.reset_for_tests ();
  let shipped = Shipped_runtime_toml.string Official_clients.muse_permission_profile_toml_key in
  check (result json string) "without the table the host gets the shipped profile"
    (Ok (settings_for shipped)) (host_settings ());
  with_runtime_toml "[official_clients]\nmuse_permission_profile = \":ask-me\"\n"
    (fun base_path ->
       (match Keeper_runtime_config.load_and_apply ~base_path with
        | Ok count -> check int "the key is applied" 1 count
        | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
       check string "the reader gives the file's profile" ":ask-me"
         (Official_clients.muse_permission_profile ());
       check (result json string) "the host's settings hold that profile and nothing else"
         (Ok (settings_for ":ask-me")) (host_settings ()));
  check bool "a blank profile fails the load" true
    (load_fails "[official_clients]\nmuse_permission_profile = \"\"\n");
  check bool "a profile that is not a string fails the load" true
    (load_fails "[official_clients]\nmuse_permission_profile = 3\n");
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.set_typed
    Official_clients.muse_permission_profile_env
    (Config_boot_overrides.Int 3);
  check bool "a profile the reader cannot give fails the host's start" true
    (Result.is_error (host_settings ()))
;;

let agent_window tokens =
  Result.get_ok
    (Llm_provider.Input_budget.of_agent_window
       ~model_id:"file-owned-test"
       ~max_context_tokens:tokens)
;;

(* What a turn of an official client takes when its model states nothing: the
   admission wait of Claude Code and Codex, and where an ACP session ends and
   how much history its summary leaves. *)
let test_the_official_client_numbers_come_from_the_file () =
  let module Acp = Masc.Keeper_acp_runtime.For_testing in
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests @@ fun () ->
  Config_boot_overrides.reset_for_tests ();
  let admission_waits () =
    [ (Runtime_claude_command.default_config ~cwd:"/tmp").admission_timeout_s
    ; (Runtime_codex_config.default_config ()).admission_timeout_s
    ]
  in
  let half_full () =
    Acp.rollover_of_usage
      ~context_used:(Some 50_000)
      ~context_size:None
      ~input_limit:(agent_window 100_000)
      ~threshold:None
  in
  let history =
    List.init 8 (fun index ->
      { Agent_core.Types.origin = Agent_core.Llm_provider.Types.Conversation
      ; role = Agent_core.Types.User
      ; content = [ Agent_core.Types.Text (Printf.sprintf "ask %d" index) ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      })
  in
  let left_out () = snd (Acp.split_older_for_rollover history) in
  let shipped key = Shipped_runtime_toml.float key in
  check (list (float 0.)) "an empty store waits as the shipped file says"
    (List.init 2 (fun _ -> shipped Official_clients.admission_timeout_toml_key))
    (admission_waits ());
  check (option (pair int int)) "a half-full session goes on as shipped" None (half_full ());
  check int "a summary leaves a quarter of the history as shipped" 6 (left_out ());
  with_runtime_toml
    "[official_clients]\n\
     admission_timeout_sec = 12.5\n\
     session_idle_sec = 60.0\n\
     context_rollover_threshold = 0.5\n\
     compaction_keep_ratio = 0.5\n"
    (fun base_path ->
       match Keeper_runtime_config.load_and_apply ~base_path with
       | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure)
       | Ok count ->
         check int "the four keys are applied" 4 count;
         check (list (float 0.)) "both clients wait as the file says" [ 12.5; 12.5 ]
           (admission_waits ());
         check (float 0.) "an unused process is kept as the file says" 60.
           (Official_clients.session_idle_sec ());
         check (option (pair int int)) "a half-full session ends"
           (Some (50_000, 100_000)) (half_full ());
         check int "a summary leaves half of the history" 4 (left_out ()))
;;

(* The staged settings file is written once the links are placed, so a disk
   that refuses the write is the first failure a host start can meet after
   files of its own exist. The probe is this executable again, started under
   [ulimit -f 0]. The runtime words a refused write without a file name, so
   the probe first reads that wording from a write of its own and then looks
   for it in the error. The failure has to be that write, so the probe ends
   badly on any other outcome. *)
let staged_write_probe_flag = "--staged-write-probe"

(* The runtime's wording for a write the file size limit refuses. The flush
   is explicit: [Out_channel.with_open_gen] closes with [close_out_noerr],
   which keeps quiet about a flush that fails. An empty answer means the
   limit refused nothing. *)
let refusal_wording path =
  match
    Out_channel.with_open_gen
      [ Open_wronly; Open_creat; Open_excl; Open_binary ]
      0o600
      path
      (fun channel ->
        Out_channel.output_string channel "x";
        Out_channel.flush channel)
  with
  | () -> ""
  | exception Sys_error message -> message
;;

let staged_write_probe operator_home home =
  (* Past the limit the kernel also sends SIGXFSZ, which ends the process
     unless it is ignored. *)
  Sys.set_signal Sys.sigxfsz Sys.Signal_ignore;
  let report outcome detail =
    Printf.eprintf "staged write probe: %s%s%s\n" outcome
      (if String.equal detail "" then "" else ": ")
      detail;
    exit 3
  in
  let probe = Filename.concat home "staged-write-probe" in
  let refused = refusal_wording probe in
  (try Unix.unlink probe with Unix.Unix_error _ -> ());
  if String.equal refused "" then
    report "the file size limit refused no write of the probe's own" "";
  match Runtime_muse_home.operator_sign_in ~env:[| "HOME=" ^ operator_home |] with
  | Error detail -> report "the operator's sign-in was not found" detail
  | Ok sign_in ->
    (match Runtime_muse_home.prepare ~home sign_in with
     | Ok () -> report "prepare succeeded under a zero file size limit" ""
     | Error detail when mentions ~affix:refused detail ->
       Printf.printf "staged write probe: %s\n" detail;
       exit 0
     | Error detail -> report "prepare failed somewhere else" detail)
;;

let staged_settings_files folder =
  Sys.readdir folder |> Array.to_list |> List.sort String.compare
  |> List.filter (fun name -> mentions ~affix:".masc-settings-" name)
;;

(* A write that fails after the staged settings file exists takes that file
   away again, so the Muse host HOME is left without it. Without the removal
   the empty staged file stays next to where settings.json was to be. *)
let test_a_failed_write_takes_its_staged_file_away () =
  let operator_home = Filename.temp_dir "masc-muse-operator" "" in
  let home = Filename.temp_dir "masc-muse-host-home" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree operator_home;
      Fs_compat.remove_tree home;
      Config_boot_overrides.reset_for_tests ())
    @@ fun () ->
  let script =
    Printf.sprintf
      "set +o posix && { builtin ulimit -S -f 0 && exec %s %s %s %s; } 2>&1 | cat; exit ${PIPESTATUS[0]}"
      (Filename.quote (Unix.realpath Sys.executable_name))
      staged_write_probe_flag
      (Filename.quote operator_home)
      (Filename.quote home)
  in
  (match Unix.system ("/bin/bash -c " ^ Filename.quote script) with
   | Unix.WEXITED 0 -> ()
   | Unix.WEXITED code -> failf "the staged write probe exited with %d" code
   | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
     failf "the staged write probe got signal %d" signal);
  let folder = Filename.concat home ".config/muse" in
  check bool "the settings folder was prepared up to the write" true
    (Sys.file_exists folder);
  check bool "no settings file was written" false
    (Sys.file_exists (Filename.concat folder "settings.json"));
  check (list string) "the staged settings file was taken away" []
    (staged_settings_files folder)
;;

let test_a_declared_name_answers_from_the_file_only () =
  match file_owned_rows with
  | [] -> fail "the registry has no file-owned row"
  | row :: _ ->
    Config_boot_overrides.reset_for_tests ();
    declare ();
    with_env row.env_name (Some "from the shell") (fun () ->
      check (option string) "the shell's value is not read" None
        (Env_config_core.raw_value_opt row.env_name);
      check bool "the source is not the environment" true
        (Config_boot_overrides.source row.env_name = Config_boot_overrides.Default);
      Config_boot_overrides.set row.env_name "from the file";
      check (option string) "the file's value answers" (Some "from the file")
        (Env_config_core.raw_value_opt row.env_name);
      check bool "the source is the file" true
        (Config_boot_overrides.source row.env_name = Config_boot_overrides.Boot_override));
    Config_boot_overrides.reset_for_tests ()
;;

let test_a_name_that_is_not_declared_still_reads_the_environment () =
  Config_boot_overrides.reset_for_tests ();
  declare ();
  let name = "MASC_FILE_OWNED_PROBE_UNDECLARED" in
  with_env name (Some "from the shell") (fun () ->
    check (option string) "the environment answers" (Some "from the shell")
      (Env_config_core.raw_value_opt name));
  Config_boot_overrides.reset_for_tests ()
;;

let tests () =
  run
    "File_owned_settings_ignore_env"
    [ ( "file_owned"
      , [ test_case "the environment does not reach a file-owned reader" `Quick
            test_the_environment_does_not_reach_a_file_owned_reader
        ; test_case "the file-owned keys are the written ones" `Quick
            test_the_file_owned_keys_are_the_written_ones
        ; test_case "the loader declares the file-owned names" `Quick
            test_the_loader_declares_the_file_owned_names
        ; test_case "a load that fails declares nothing" `Quick
            test_a_load_that_fails_declares_nothing
        ; test_case "a value its reader rejects fails the load" `Quick
            test_a_value_its_reader_rejects_fails_the_load
        ; test_case "a rejected load restores what the store held" `Quick
            test_a_rejected_load_restores_what_the_store_held
        ; test_case "the text check refuses a value its row rejects" `Quick
            test_the_text_check_refuses_a_value_its_row_rejects
        ; test_case "the text check accepts what the rows accept" `Quick
            test_the_text_check_accepts_what_the_rows_accept
        ; test_case "Keeper OAuth reads names, paths and policy from the workspace" `Quick
            test_keeper_oauth_uses_workspace_toml
        ; test_case "a value its reader accepts stays applied" `Quick
            test_a_value_its_reader_accepts_stays_applied
        ; test_case "the turn admission bound comes from the file" `Quick
            test_the_turn_admission_bound_comes_from_the_file
        ; test_case "the load refuses a turn admission bound outside its range" `Quick
            test_the_load_refuses_a_turn_admission_bound_outside_its_range
        ; test_case "the load refuses a file-owned value past its range" `Quick
            test_the_load_refuses_a_file_owned_value_past_its_range
        ; test_case "the Lane Add-on control deadline comes from the file" `Quick
            test_the_lane_addon_control_deadline_comes_from_the_file
        ; test_case "the process memory log settings come from the file" `Quick
            test_the_process_memory_log_settings_come_from_the_file
        ; test_case "the Muse permission profile comes from the file" `Quick
            test_the_muse_permission_profile_comes_from_the_file
        ; test_case "the official client numbers come from the file" `Quick
            test_the_official_client_numbers_come_from_the_file
        ; test_case "a failed write takes its staged settings file away" `Quick
            test_a_failed_write_takes_its_staged_file_away
        ; test_case "a declared name answers from the file only" `Quick
            test_a_declared_name_answers_from_the_file_only
        ; test_case "a name that is not declared still reads the environment" `Quick
            test_a_name_that_is_not_declared_still_reads_the_environment
        ] )
    ]
;;

let () =
  match Sys.argv with
  | [| _; flag; operator_home; home |] when String.equal flag staged_write_probe_flag ->
    staged_write_probe operator_home home
  | _ -> tests ()
;;
