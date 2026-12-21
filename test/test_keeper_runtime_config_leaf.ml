open Alcotest

module K = Keeper_runtime_config
module T = Keeper_toml_loader

let empty_env _ = None

let test_boot_float_strings_round_trip_without_changing_simple_spellings () =
  let values =
    [ 0.65; 0.1234567; 123456789.0; 1.0000000000000002
    ; Float.next_after 0.0 infinity; Float.max_float; -0.0 ]
  in
  List.iter (fun value ->
    let _, overrides = K.resolve_overrides ~env_lookup:empty_env
        [ "web_search.cache_ttl_sec", T.Toml_float value ] in
    match List.assoc_opt "MASC_WEB_SEARCH_CACHE_TTL_SEC" overrides with
    | None -> fail "float boot override missing"
    | Some rendered ->
      (match float_of_string_opt rendered with
       | Some parsed ->
         check bool (Printf.sprintf "%S retains the exact float" rendered) true
           (Int64.bits_of_float parsed = Int64.bits_of_float value)
       | None -> failf "boot override is not a float: %S" rendered)) values;
  List.iter (fun value ->
    let _, overrides = K.resolve_overrides ~env_lookup:empty_env
        [ "turn.temperature", T.Toml_float value ] in
    check (option string) "an already exact short spelling stays byte-identical"
      (Some (Printf.sprintf "%g" value))
      (List.assoc_opt "MASC_KEEPER_UNIFIED_TEMP" overrides))
    [ 0.0; -0.0; 0.5; 0.65; 1.23; 120.5; 1e9; 1e-7 ]
;;

let test_resolve_overrides_maps_known_keys () =
  let doc =
    [ "turn.batch_limit", T.Toml_int 9
    ; "turn.temperature", T.Toml_float 0.25
    ]
  in
  let count, overrides = K.resolve_overrides ~env_lookup:empty_env doc in
  check int "count" 2 count;
  check (option string) "batch limit"
    (Some "9")
    (List.assoc_opt "MASC_KEEPER_BATCH_LIMIT" overrides);
  check (option string) "temperature"
    (Some "0.25")
    (List.assoc_opt "MASC_KEEPER_UNIFIED_TEMP" overrides)
;;

let test_resolve_overrides_maps_otel_switch () =
  let doc = [ "otel.enabled", T.Toml_bool true ] in
  let _, overrides = K.resolve_overrides ~env_lookup:empty_env doc in
  check (option string) "otel.enabled reaches MASC_OTEL_ENABLED"
    (Some "true")
    (List.assoc_opt "MASC_OTEL_ENABLED" overrides)
;;

let test_resolve_overrides_keeps_env_precedence () =
  let env_lookup = function
    | "MASC_KEEPER_HEARTBEAT_INTERVAL_SEC" | "MASC_KEEPER_BATCH_LIMIT" -> Some "from-env"
    | _ -> None
  in
  let count, overrides =
    K.resolve_overrides
      ~env_lookup
      [ "heartbeat.interval_sec", T.Toml_int 9
      ; "turn.batch_limit", T.Toml_int 9
      ; "turn.temperature", T.Toml_float 0.25
      ]
  in
  check int "count" 2 count;
  check (option string) "env preempts a row that still reads the environment"
    None
    (List.assoc_opt "MASC_KEEPER_HEARTBEAT_INTERVAL_SEC" overrides);
  check (option string) "env does not preempt a row the file alone feeds"
    (Some "9")
    (List.assoc_opt "MASC_KEEPER_BATCH_LIMIT" overrides);
  check (option string) "unset key applies"
    (Some "0.25")
    (List.assoc_opt "MASC_KEEPER_UNIFIED_TEMP" overrides)
;;

let test_h2_listener_capacity_maps_from_toml () =
  let count, overrides = K.resolve_overrides ~env_lookup:empty_env
    ["transport.h2_max_concurrent_streams", T.Toml_int 100;
     "transport.h2_max_pending_response_bytes", T.Toml_int 67108864;
     "transport.h2_initial_window_size", T.Toml_int 1048576] in
  check int "all three H2 settings reach the boot overlay" 3 count;
  check (option string) "peer stream capacity" (Some "100")
    (List.assoc_opt "MASC_H2_MAX_CONCURRENT_STREAMS" overrides);
  check (option string) "listener payload capacity" (Some "67108864")
    (List.assoc_opt "MASC_H2_MAX_PENDING_RESPONSE_BYTES" overrides);
  check (option string) "initial window" (Some "1048576")
    (List.assoc_opt "MASC_H2_INITIAL_WINDOW_SIZE" overrides)
;;

let test_h2_listener_capacity_rejects_invalid_values () =
  let name = "MASC_H2_MAX_CONCURRENT_STREAMS" in
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
    List.iter (fun value ->
      Config_boot_overrides.reset_for_tests ();
      Config_boot_overrides.declare_file_owned [name];
      Config_boot_overrides.set name value;
      match H2_response_limits.max_concurrent_streams () with
      | _ -> failf "invalid transport capacity accepted: %S" value
      | exception Env_config_core.Config_error _ -> ())
      [""; "0"; "-1"; "not-an-integer"; "2147483648"])
;;

let test_vision_max_output_tokens_maps_from_toml () =
  let _, overrides =
    K.resolve_overrides
      ~env_lookup:empty_env
      [ "vision.max_output_tokens", T.Toml_int 40000 ]
  in
  check
    (option string)
    "vision.max_output_tokens maps to its env name"
    (Some "40000")
    (List.assoc_opt "MASC_KEEPER_VISION_MAX_OUTPUT_TOKENS" overrides)
;;

let test_toml_rows_prove_a_consumer () =
  Keeper_runtime_setting_registry.toml_settings
  |> List.iter (fun (row : Keeper_runtime_setting_registry.setting) ->
    check bool (row.env_name ^ " has consumer proof") true (row.consumers <> []))
;;

(* Feature contract: every credential that admits a web-search provider
   is named by the registry, environment-only (credentials never gain a
   TOML key in a committed file), and points at its consumer. *)
let test_web_search_credentials_are_registered_env_only () =
  [ "BRAVE_SEARCH_API_KEY"
  ; "TAVILY_API_KEY"
  ; "EXA_API_KEY"
  ; "ZAI_API_KEY"
  ]
  |> List.iter (fun env_name ->
    match
      List.find_opt
        (fun (row : Keeper_runtime_setting_registry.setting) ->
          String.equal row.env_name env_name)
        Keeper_runtime_setting_registry.all
    with
    | None -> failf "%s is not registered" env_name
    | Some row ->
      (match row.exposure with
       | Keeper_runtime_setting_registry.Env_only -> ()
       | Keeper_runtime_setting_registry.Toml_and_env key
       | Keeper_runtime_setting_registry.Toml_only key ->
         failf "%s leaked a TOML key: %s" env_name key);
      check string
        (env_name ^ " category")
        "web_search"
        (Keeper_runtime_setting_registry.category_label row.category);
      check bool
        (env_name ^ " names its consumer")
        true
        (List.mem "Tool_misc_web_search" row.consumers))
;;

let test_ignored_file_owned_env_warnings () =
  let set_pair_lookup = function
    | "MASC_MAX_BODY_BYTES" -> Some "1024"
    | "MASC_ATTACHMENT_MAX_BYTES" -> Some "2048"
    | _ -> None
  in
  check (list (pair string string)) "set Toml_only vars are reported in registry order"
    [ "MASC_ATTACHMENT_MAX_BYTES", "attachments.max_bytes"
    ; "MASC_MAX_BODY_BYTES", "transport.max_body_bytes"
    ]
    (K.ignored_file_owned_env_warnings ~env_lookup:set_pair_lookup ());
  check (list (pair string string)) "unset vars produce no warnings"
    []
    (K.ignored_file_owned_env_warnings ~env_lookup:empty_env ());
  let blank_lookup = function
    | "MASC_MAX_BODY_BYTES" -> Some "   "
    | "MASC_ATTACHMENT_MAX_BYTES" -> Some ""
    | _ -> None
  in
  check (list (pair string string)) "blank Toml_only vars produce no warnings"
    []
    (K.ignored_file_owned_env_warnings ~env_lookup:blank_lookup ());
  let toml_and_env_lookup = function
    | "MASC_SHUTDOWN_CLEANUP_TIMEOUT" -> Some "5"
    | _ -> None
  in
  check (list (pair string string)) "Toml_and_env vars produce no warnings"
    []
    (K.ignored_file_owned_env_warnings ~env_lookup:toml_and_env_lookup ())
;;

let test_shutdown_cleanup_timeout_allows_zero () =
  (match K.validate_source_text "[shutdown]\ncleanup_timeout_sec = 0.0\n" with
   | Error detail -> failf "shutdown.cleanup_timeout_sec = 0.0 failed to parse: %s" detail
   | Ok report ->
     check int "shutdown.cleanup_timeout_sec = 0.0 has zero issues" 0
       (List.length report.K.issues));
  let env_name = Env_config_runtime.Shutdown.cleanup_timeout_sec_env in
  let previous = Sys.getenv_opt env_name in
  Fun.protect
    ~finally:(fun () ->
      Config_boot_overrides.reset_for_tests ();
      match previous with
      | Some value -> Unix.putenv env_name value
      | None -> Unix.unsetenv env_name)
    (fun () ->
       Config_boot_overrides.reset_for_tests ();
       Unix.putenv env_name "0";
       check (float 0.0) "MASC_SHUTDOWN_CLEANUP_TIMEOUT=0 returns 0.0" 0.0
         (Env_config_runtime.Shutdown.cleanup_timeout_sec ()))
;;

let test_shipped_runtime_toml_supplies_promoted_and_extracted_keys () =
  check int "transport.max_body_bytes" (20 * 1024 * 1024)
    (Shipped_runtime_toml.int "transport.max_body_bytes");
  check int "transport.ws_max_inbound_frame_bytes" 1_048_576
    (Shipped_runtime_toml.int "transport.ws_max_inbound_frame_bytes");
  check int "transport.ws_max_inbound_message_bytes" 2_097_152
    (Shipped_runtime_toml.int "transport.ws_max_inbound_message_bytes");
  check int "metrics.telemetry_max_bytes" 52_428_800
    (Shipped_runtime_toml.int "metrics.telemetry_max_bytes");
  check int "attachments.max_bytes" (20 * 1024 * 1024)
    (Shipped_runtime_toml.int "attachments.max_bytes");
  check int "attachments.max_video_bytes" (50 * 1024 * 1024)
    (Shipped_runtime_toml.int "attachments.max_video_bytes");
  check int "maintenance.runtime_manifest_retention_days" 0
    (Shipped_runtime_toml.int "maintenance.runtime_manifest_retention_days");
  check int "maintenance.terminal_schedule_retention_days" 7
    (Shipped_runtime_toml.int "maintenance.terminal_schedule_retention_days");
  check string "sandbox.seccomp_profile" ""
    (Shipped_runtime_toml.string "sandbox.seccomp_profile");
  check bool "sandbox.require_rootless" false
    (Shipped_runtime_toml.bool "sandbox.require_rootless");
  check bool "sandbox.require_userns" false
    (Shipped_runtime_toml.bool "sandbox.require_userns");
  check bool "sandbox.preflight_enabled" true
    (Shipped_runtime_toml.bool "sandbox.preflight_enabled");
  check (float 0.0) "shutdown.notify_delay_sec" 0.2
    (Shipped_runtime_toml.float "shutdown.notify_delay_sec");
  check (float 0.0) "shutdown.cleanup_timeout_sec" 3.0
    (Shipped_runtime_toml.float "shutdown.cleanup_timeout_sec");
  check (float 0.0) "shutdown.force_timeout_sec" 10.0
    (Shipped_runtime_toml.float "shutdown.force_timeout_sec");
  check (float 0.0) "operator.refresh_interval_sec" 60.0
    (Shipped_runtime_toml.float "operator.refresh_interval_sec");
  check (float 0.0) "operator.keeper_list_cache_ttl_sec" 2.0
    (Shipped_runtime_toml.float "operator.keeper_list_cache_ttl_sec");
  check bool "web_search.searxng_image is pinned and non-empty" true
    (let image = Shipped_runtime_toml.string "web_search.searxng_image" in
     String.trim image <> "" && String.contains image '@')
;;

let test_shipped_runtime_toml_validates_cleanly () =
  match Embedded_config.read "runtime.toml" with
  | None -> fail "embedded config/runtime.toml is missing"
  | Some source ->
    (match K.validate_source_text source with
     | Error detail -> failf "shipped config/runtime.toml failed to parse: %s" detail
     | Ok report ->
       check int "shipped config/runtime.toml has zero issues" 0
         (List.length report.K.issues))
;;

let test_out_of_range_promoted_keys_fail_validation () =
  let cases =
    [ "transport.max_body_bytes", "[transport]\nmax_body_bytes = 0\n"
    ; "transport.ws_max_inbound_frame_bytes", "[transport]\nws_max_inbound_frame_bytes = -1\n"
    ; "transport.ws_max_inbound_message_bytes", "[transport]\nws_max_inbound_message_bytes = -1\n"
    ; "metrics.telemetry_max_bytes", "[metrics]\ntelemetry_max_bytes = -1\n"
    ; "attachments.max_bytes", "[attachments]\nmax_bytes = 0\n"
    ; "attachments.max_video_bytes", "[attachments]\nmax_video_bytes = 0\n"
    ; "maintenance.runtime_manifest_retention_days", "[maintenance]\nruntime_manifest_retention_days = -1\n"
    ; "maintenance.terminal_schedule_retention_days", "[maintenance]\nterminal_schedule_retention_days = 0\n"
    ; "shutdown.notify_delay_sec", "[shutdown]\nnotify_delay_sec = -0.1\n"
    ; "shutdown.cleanup_timeout_sec", "[shutdown]\ncleanup_timeout_sec = -0.1\n"
    ; "shutdown.force_timeout_sec", "[shutdown]\nforce_timeout_sec = 0.0\n"
    ; "operator.refresh_interval_sec", "[operator]\nrefresh_interval_sec = 5.0\n"
    ; "operator.refresh_interval_sec", "[operator]\nrefresh_interval_sec = 601.0\n"
    ; "operator.keeper_list_cache_ttl_sec", "[operator]\nkeeper_list_cache_ttl_sec = -1.0\n"
    ; "web_search.searxng_image", "[web_search]\nsearxng_image = \" \"\n"
    ]
  in
  List.iter
    (fun (key, source) ->
       match K.validate_source_text source with
       | Error detail -> failf "%s failed to parse: %s" key detail
       | Ok report ->
         (match report.K.issues with
          | [ issue ] ->
            check string "issue key" key issue.K.key;
            check bool "issue is Out_of_range" true (issue.K.kind = K.Out_of_range);
            check bool "issue severity is Error" true (issue.K.severity = K.Error)
          | issues ->
            failf "%s produced %d issues instead of 1" key (List.length issues)))
    cases
;;

let test_boot_overrides_update_effective_readers () =
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
    Config_boot_overrides.reset_for_tests ();
    Config_boot_overrides.declare_file_owned Keeper_runtime_setting_registry.file_owned_env_names;
    Config_boot_overrides.set_typed_batch
      [ Env_config_runtime.Transport.max_body_bytes_env, Config_boot_overrides.Int 4096
      ; Env_config_runtime.Transport.ws_max_inbound_frame_bytes_env, Config_boot_overrides.Int 0
      ; Env_config_runtime.Transport.ws_max_inbound_message_bytes_env, Config_boot_overrides.Int 8192
      ; Env_config_runtime_services.Telemetry.max_bytes_env, Config_boot_overrides.Int 12345
      ; Env_config_runtime.Attachments.max_bytes_env, Config_boot_overrides.Int 2048
      ; Env_config_runtime.Attachments.max_video_bytes_env, Config_boot_overrides.Int 8192
      ; Env_config_runtime_services.Maintenance.runtime_manifest_retention_days_env, Config_boot_overrides.Int 14
      ; Env_config_runtime_services.Maintenance.terminal_schedule_retention_days_env, Config_boot_overrides.Int 21
      ; Env_config_sandbox.Hardening.seccomp_profile_env, Config_boot_overrides.String "/etc/seccomp.json"
      ; Env_config_sandbox.Hardening.require_rootless_env, Config_boot_overrides.Bool true
      ; Env_config_sandbox.Hardening.require_userns_env, Config_boot_overrides.Bool true
      ; Env_config_runtime_services.Operator.refresh_interval_env, Config_boot_overrides.Float 30.0
      ; Env_config_runtime_services.Operator.keeper_list_cache_ttl_env, Config_boot_overrides.Float 5.5
      ; Env_config_runtime.Tools.web_search_searxng_image_env, Config_boot_overrides.String "ghcr.io/searxng/searxng:pinned"
      ];
    check int "max_body_bytes" 4096 (Env_config_runtime.Transport.max_body_bytes ());
    check int "ws_max_inbound_frame_bytes" 0 (Env_config_runtime.Transport.ws_max_inbound_frame_bytes ());
    check int "ws_max_inbound_message_bytes" 8192 (Env_config_runtime.Transport.ws_max_inbound_message_bytes ());
    check int "telemetry_max_bytes" 12345 (Env_config_runtime_services.Telemetry.max_bytes ());
    check int "attachments.max_bytes" 2048 (Env_config_runtime.Attachments.max_bytes ());
    check int "attachments.max_video_bytes" 8192 (Env_config_runtime.Attachments.max_video_bytes ());
    check bool "runtime_manifest_retention_days" true
      (Env_config_runtime_services.Maintenance.runtime_manifest_retention_days ()
       = Env_config_core.Prune_after_days 14);
    check int "terminal_schedule_retention_days" 21
      (Env_config_runtime_services.Maintenance.terminal_schedule_retention_days ());
    check string "seccomp_profile" "/etc/seccomp.json" (Env_config_sandbox.Hardening.seccomp_profile ());
    check bool "require_rootless" true (Env_config_sandbox.Hardening.require_rootless ());
    check bool "require_userns" true (Env_config_sandbox.Hardening.require_userns ());
    check (float 0.0) "refresh_interval_sec" 30.0
      (Env_config_runtime_services.Operator.refresh_interval_sec ());
    check (float 0.0) "keeper_list_cache_ttl_sec" 5.5
      (Env_config_runtime_services.Operator.keeper_list_cache_ttl_sec ());
    check string "web_search.searxng_image" "ghcr.io/searxng/searxng:pinned"
      (Env_config_runtime.Tools.web_search_searxng_image ()))
;;

let () =
  run
    "Keeper_runtime_config"
    [ ( "resolve_overrides"
      , [ test_case "known keys map to env names" `Quick
            test_resolve_overrides_maps_known_keys
        ; test_case "boot floats retain their exact value" `Quick
            test_boot_float_strings_round_trip_without_changing_simple_spellings
        ; test_case "the otel switch maps from TOML" `Quick
            test_resolve_overrides_maps_otel_switch
        ; test_case "env vars preempt TOML" `Quick
            test_resolve_overrides_keeps_env_precedence
        ; test_case "vision output budget maps from TOML" `Quick
            test_vision_max_output_tokens_maps_from_toml
        ; test_case "H2 listener capacities map from TOML" `Quick
            test_h2_listener_capacity_maps_from_toml
        ; test_case "invalid H2 capacity fails startup" `Quick
            test_h2_listener_capacity_rejects_invalid_values
        ; test_case "ignored file-owned env vars produce warnings" `Quick
            test_ignored_file_owned_env_warnings
        ; test_case "shutdown cleanup timeout allows zero" `Quick
            test_shutdown_cleanup_timeout_allows_zero
        ] )
    ; ( "setting_registry"
      , [ test_case "TOML rows have consumer proof" `Quick
            test_toml_rows_prove_a_consumer
        ; test_case "web-search credentials are registered env-only" `Quick
            test_web_search_credentials_are_registered_env_only
        ; test_case "shipped runtime.toml supplies promoted and extracted keys" `Quick
            test_shipped_runtime_toml_supplies_promoted_and_extracted_keys
        ; test_case "shipped runtime.toml validates cleanly" `Quick
            test_shipped_runtime_toml_validates_cleanly
        ; test_case "out-of-range promoted keys fail validation" `Quick
            test_out_of_range_promoted_keys_fail_validation
        ; test_case "boot overrides update effective readers" `Quick
            test_boot_overrides_update_effective_readers
        ] )
    ]
;;
