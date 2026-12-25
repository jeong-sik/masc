(* Otel_config.load reads the OTel settings once, after the server applies
   runtime.toml. They used to be computed when the module loaded, before any
   runtime.toml was applied, so an [otel] key in a workspace's runtime.toml
   did not reach them (#56516). The boot store below stands in for an applied
   runtime.toml. *)

open Alcotest

(* The environment comes before runtime.toml, so a value there would hide
   the file's. *)
let require_unset_environment () =
  List.iter
    (fun name ->
       check (option string) (name ^ " is not in the environment") None (Sys.getenv_opt name))
    [ Env_config_runtime.Otel.enabled_env; Env_config_runtime.Otel.endpoint_env ]
;;

let start_from_an_empty_runtime_toml () =
  require_unset_environment ();
  Config_boot_overrides.reset_for_tests ()
;;

let test_nothing_is_read_before_load () =
  check bool "off before load" false (Otel_config.enabled ());
  check (option string) "no endpoint before load" None (Otel_config.endpoint ())
;;

let test_runtime_toml_keys_reach_the_loaded_settings () =
  start_from_an_empty_runtime_toml ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.endpoint_env
    (Config_boot_overrides.String "http://localhost:9999/");
  Otel_config.load ();
  check bool "[otel] enabled" true (Otel_config.enabled ());
  check
    (option string)
    "[otel] endpoint, with the loopback address the exporter dials"
    (Some "http://127.0.0.1:9999")
    (Otel_config.endpoint ())
;;

let test_the_shipped_runtime_toml_fills_unset_keys () =
  start_from_an_empty_runtime_toml ();
  Otel_config.load ();
  check bool "export starts off" false (Otel_config.enabled ());
  check (option string) "no active collector while disabled" None (Otel_config.endpoint ());
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Otel_config.load ();
  check
    (option string)
    "turning export on uses the shipped collector"
    (Some "http://127.0.0.1:4318")
    (Otel_config.endpoint ())
;;

let test_a_refused_endpoint_stops_the_load () =
  start_from_an_empty_runtime_toml ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.endpoint_env
    (Config_boot_overrides.String "http://collector:4318/?token=x");
  match Otel_config.load () with
  | () -> fail "an endpoint with a query was accepted"
  | exception Env_config_core.Config_error (_ : string) -> ()
;;

let test_environment_overrides_only_when_nonblank () =
  start_from_an_empty_runtime_toml ();
  let enabled = Env_config_runtime.Otel.enabled_env in
  let endpoint = Env_config_runtime.Otel.endpoint_env in
  Config_boot_overrides.set_typed enabled (Config_boot_overrides.Bool true);
  Config_boot_overrides.set_typed endpoint
    (Config_boot_overrides.String "https://workspace-collector.example/otlp");
  Fun.protect
    ~finally:(fun () -> Unix.unsetenv enabled; Unix.unsetenv endpoint)
    (fun () ->
       Unix.putenv enabled " ";
       Unix.putenv endpoint "";
       Otel_config.load ();
       check bool "blank env keeps workspace enabled" true (Otel_config.enabled ());
       check (option string) "blank env keeps workspace collector"
         (Some "https://workspace-collector.example/otlp") (Otel_config.endpoint ());
       Unix.putenv enabled "true";
       Unix.putenv endpoint "https://operator-collector.example";
       Otel_config.load ();
       check (option string) "explicit env wins over workspace collector"
         (Some "https://operator-collector.example") (Otel_config.endpoint ()))
;;

let test_malformed_environment_endpoint_is_ignored_only_while_disabled () =
  start_from_an_empty_runtime_toml ();
  let enabled = Env_config_runtime.Otel.enabled_env in
  let endpoint = Env_config_runtime.Otel.endpoint_env in
  let open Keeper_runtime_setting_registry in
  let row = List.find (fun setting -> String.equal setting.env_name endpoint) toml_settings in
  let expect_refusal read =
    match read () with
    | _ -> fail "enabled export accepted the malformed collector"
    | exception Env_config_core.Config_error (_ : string) -> ()
  in
  Fun.protect
    ~finally:(fun () -> Unix.unsetenv enabled; Unix.unsetenv endpoint)
    (fun () ->
       Unix.putenv endpoint "http://collector:0";
       check string "pre-apply registry sees disabled shipped default" "(none)"
         (effective_value row);
       Config_boot_overrides.set_typed enabled (Config_boot_overrides.Bool true);
       Unix.putenv enabled "false";
       check string "boot registry ignores the inactive collector" "(none)" (effective_value row);
       Otel_config.load ();
       check bool "explicit env disables export" false (Otel_config.enabled ());
       check (option string) "no active collector" None (Otel_config.endpoint ());
       Unix.putenv enabled "true";
       Config_boot_overrides.set_typed enabled (Config_boot_overrides.Bool false);
       expect_refusal (fun () -> effective_value row);
       expect_refusal Otel_config.load;
       Unix.unsetenv enabled;
       Config_boot_overrides.set_typed enabled (Config_boot_overrides.Bool true);
       expect_refusal Otel_config.load)
;;

let test_endpoint_authority () =
  let check_address raw expected =
    match Env_config_runtime.Otel.endpoint_configured raw with
    | Ok address -> check (option string) raw expected address
    | Error detail -> fail detail
  in
  List.iter
    (fun (raw, expected) -> check_address raw (Some expected))
    [ "http://collector.example", "http://collector.example"
    ; "HTTPS://collector.example/otlp/", "HTTPS://collector.example/otlp"
    ; "https://collector.example:65535/otlp", "https://collector.example:65535/otlp"
    ; "https://[2001:db8::1]:4318/otlp", "https://[2001:db8::1]:4318/otlp"
    ; "https://[2001:db8::1]/otlp", "https://[2001:db8::1]/otlp"
    ; "https://collector.example/otlp%3Fsegment", "https://collector.example/otlp%3Fsegment"
    ];
  check_address " " None;
  List.iter
    (fun raw ->
       check bool raw true (Result.is_error (Env_config_runtime.Otel.endpoint_configured raw)))
    [ "http://collector.example:0"
    ; "http://collector.example:65536"
    ; "http://collector.example:99999999999999999999999"
    ; "http://collector.example:bad/otlp"
    ; "http://collector.example:/otlp"
    ; "http://[2001:db8::1]:65536/otlp"
    ; "http://collector.example/otlp?"
    ; "http://collector.example/otlp#"
    ; "http://user:secret@collector.example/otlp"
    ]
;;

(* Every Keeper turn runs in a fiber of one thread. The second span opens while
   the first is open, so a storage shared by the thread gives both the first
   span's trace and leaves one of them without a span after the switch. *)
let test_fibers_keep_their_own_open_span () =
  start_from_an_empty_runtime_toml ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Otel_config.load ();
  let turn name () =
    Otel_spans.with_span ~name (fun _ ->
      let opened = Otel_spans.current_trace_id () in
      Eio.Fiber.yield ();
      check (option string) (name ^ " still has its span after a switch") opened
        (Otel_spans.current_trace_id ());
      opened)
  in
  let first, second =
    Eio_main.run (fun _ -> Eio.Fiber.pair (turn "first") (turn "second"))
  in
  check bool "both spans are open" true (Option.is_some first && Option.is_some second);
  check bool "each span has its own trace" false (Option.equal String.equal first second)
;;

(* A fiber keeps the span it was made in, also after that span has ended. *)
let test_a_fiber_can_leave_the_span_it_was_made_in () =
  start_from_an_empty_runtime_toml ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Otel_config.load ();
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let ended, end_span = Eio.Promise.create () in
  let after_the_span read =
    Eio.Fiber.fork_promise ~sw (fun () ->
      read (fun () ->
        Eio.Promise.await ended;
        Otel_spans.current_trace_id ()))
  in
  let trace, kept, left =
    Otel_spans.with_span ~name:"start" (fun _ ->
      ( Otel_spans.current_trace_id ()
      , after_the_span (fun read -> read ())
      , after_the_span Otel_spans.without_span ))
  in
  Eio.Promise.resolve end_span ();
  check bool "the span was open" true (Option.is_some trace);
  check (option string) "a fiber keeps it" trace (Eio.Promise.await_exn kept);
  check (option string) "one without a span has none" None (Eio.Promise.await_exn left)
;;

let test_a_thread_outside_eio_can_open_a_span () =
  start_from_an_empty_runtime_toml ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Otel_config.load ();
  Otel_spans.with_span ~name:"outside" (fun _ ->
    check bool "the span is open" true (Option.is_some (Otel_spans.current_trace_id ())));
  check (option string) "it is closed afterwards" None (Otel_spans.current_trace_id ())
;;

let () =
  run
    "otel_config"
    [ ( "load"
      , [ test_case "nothing is read before load" `Quick test_nothing_is_read_before_load
        ; test_case
            "runtime.toml keys reach the loaded settings"
            `Quick
            test_runtime_toml_keys_reach_the_loaded_settings
        ; test_case
            "the shipped runtime.toml fills unset keys"
            `Quick
            test_the_shipped_runtime_toml_fills_unset_keys
        ; test_case
            "a refused endpoint stops the load"
            `Quick
            test_a_refused_endpoint_stops_the_load
        ; test_case "blank env falls through to workspace TOML" `Quick
            test_environment_overrides_only_when_nonblank
        ; test_case
            "only enabled export validates a malformed environment collector"
            `Quick
            test_malformed_environment_endpoint_is_ignored_only_while_disabled
        ; test_case "collector authority and path" `Quick test_endpoint_authority
        ] )
    ; ( "open span"
      , [ test_case "fibers keep their own" `Quick test_fibers_keep_their_own_open_span
        ; test_case "a fiber can leave the one it was made in" `Quick
            test_a_fiber_can_leave_the_span_it_was_made_in
        ; test_case "a thread outside Eio can open one" `Quick
            test_a_thread_outside_eio_can_open_a_span
        ] )
    ]
;;
