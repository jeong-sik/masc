(* Otel_config.load reads the OTel settings once, after the server applies
   runtime.toml. They used to be computed when the module loaded, before any
   runtime.toml was applied, so an [otel] key in a workspace's runtime.toml
   did not reach them (#56516). The boot store below stands in for an applied
   runtime.toml. *)

open Alcotest

module Trace = Opentelemetry.Proto.Trace
module Common = Opentelemetry.Proto.Common

let exported f =
  let spans = ref [] in
  let module Collector = Opentelemetry.Collector in
  let module Backend = struct
    include Collector.Noop_backend

    let send_trace : Trace.resource_spans list Collector.sender =
      { send =
          (fun resources ~ret ->
            List.iter
              (fun (resource : Trace.resource_spans) ->
                 List.iter
                   (fun (scope : Trace.scope_spans) -> spans := !spans @ scope.spans)
                   resource.scope_spans)
              resources;
            ret ())
      }
    ;;
  end
  in
  Collector.set_backend (module Backend);
  let result =
    Fun.protect f ~finally:(fun () -> Collector.set_backend (module Collector.Noop_backend))
  in
  result, !spans
;;

let string_attr key (span : Trace.span) =
  List.find_map
    (fun (kv : Common.key_value) ->
       match kv.key, kv.value with
       | k, Some (Common.String_value value) when String.equal k key -> Some value
       | _ -> None)
    span.attributes
;;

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

let test_runtime_enabled_controls_with_span_and_current_trace_id () =
  start_from_an_empty_runtime_toml ();
  Otel_config.load ();
  check bool "config starts disabled" false (Otel_config.enabled ());
  Otel_spans.For_testing.preserve_runtime_enabled (fun () ->
    Otel_spans.set_runtime_enabled true;
    let (trace_id, ctx_pair), spans =
      exported (fun () ->
        Otel_spans.with_span ~name:"runtime.override" (fun trace_ctx ->
          Otel_spans.current_trace_id (), trace_ctx ()))
    in
    check bool "runtime override opens current_trace_id" true (Option.is_some trace_id);
    check bool "runtime override supplies span context" true (Option.is_some ctx_pair);
    check (option string) "span closes after with_span" None (Otel_spans.current_trace_id ());
    (match spans with
     | [ span ] -> check string "captured span name" "runtime.override" span.name
     | other -> failf "expected 1 span under runtime override, got %d" (List.length other));
    Config_boot_overrides.set_typed
      Env_config_runtime.Otel.enabled_env
      (Config_boot_overrides.Bool true);
    Otel_config.load ();
    Otel_spans.set_runtime_enabled false;
    let (suppressed_trace, suppressed_pair), suppressed_spans =
      exported (fun () ->
        Otel_spans.with_span ~name:"runtime.suppressed" (fun trace_ctx ->
          Otel_spans.current_trace_id (), trace_ctx ()))
    in
    check (option string) "runtime disable suppresses current_trace_id" None suppressed_trace;
    check bool "runtime disable suppresses span context" true (Option.is_none suppressed_pair);
    check int "runtime disable emits no spans" 0 (List.length suppressed_spans))
;;

let test_with_test_event_emitter_opens_real_span_and_restores () =
  start_from_an_empty_runtime_toml ();
  Otel_config.load ();
  let trace_id, spans =
    exported (fun () ->
      Otel_spans.with_test_event_emitter
        ~enabled:true
        ~emit_event:(fun ~name:_ ~attrs:_ -> ())
        (fun () ->
           Otel_spans.with_span ~name:"test.emitter.span" (fun _ ->
             Otel_spans.current_trace_id ())))
  in
  check bool "test emitter override opens real span" true (Option.is_some trace_id);
  (match spans with
   | [ span ] -> check string "captured test emitter span" "test.emitter.span" span.name
   | other -> failf "expected 1 span under test emitter override, got %d" (List.length other));
  let after_trace, after_spans =
    exported (fun () ->
      Otel_spans.with_span ~name:"after.restore" (fun _ -> Otel_spans.current_trace_id ()))
  in
  check (option string) "override restored after test emitter" None after_trace;
  check int "no spans emitted after restore" 0 (List.length after_spans)
;;

let test_mark_error_and_cancellation_close_real_spans () =
  start_from_an_empty_runtime_toml ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool true);
  Otel_config.load ();
  let (), error_spans =
    exported (fun () ->
      Otel_spans.with_span ~name:"op.failed" (fun _ ->
        Otel_spans.mark_error ~error_type:"boom_error"))
  in
  (match error_spans with
   | [ span ] ->
     check string "error span name" "op.failed" span.name;
     check bool "status code is Status_code_error" true
       (match span.status with
        | Some { Trace.code = Trace.Status_code_error; message } ->
          String.equal message "boom_error"
        | Some _ | None -> false);
     check (option string) "error.type attribute recorded"
       (Some "boom_error") (string_attr "error.type" span)
   | other -> failf "expected 1 error span, got %d" (List.length other));
  Eio_main.run @@ fun _ ->
  let (), cancel_spans =
    exported (fun () ->
      match
        Otel_spans.with_span ~name:"op.cancelled" (fun _ ->
          check bool "span open before cancellation" true
            (Option.is_some (Otel_spans.current_trace_id ()));
          raise (Eio.Cancel.Cancelled Exit))
      with
      | () -> fail "Eio.Cancel.Cancelled was swallowed"
      | exception Eio.Cancel.Cancelled Exit -> ())
  in
  check (option string) "ambient span closed after cancellation" None
    (Otel_spans.current_trace_id ());
  match cancel_spans with
  | [ span ] ->
    check string "cancelled span name" "op.cancelled" span.name;
    check bool "cancelled span marked Status_code_error" true
      (match span.status with
       | Some { Trace.code = Trace.Status_code_error; _ } -> true
       | Some _ | None -> false)
  | other -> failf "expected 1 cancelled span, got %d" (List.length other)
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
        ; test_case "runtime enabled override controls with_span and current_trace_id" `Quick
            test_runtime_enabled_controls_with_span_and_current_trace_id
        ; test_case "with_test_event_emitter opens real spans and restores override" `Quick
            test_with_test_event_emitter_opens_real_span_and_restores
        ; test_case "mark_error and Eio cancellation close real exported spans" `Quick
            test_mark_error_and_cancellation_close_real_spans
        ] )
    ]
;;
