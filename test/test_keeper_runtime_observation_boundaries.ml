open Masc

module KPB = Keeper_provider_runtime_boundary
module EC = Keeper_error_classify
module KUF = Keeper_unified_turn_failure
module R = Keeper_registry
module KSM = Keeper_state_machine
module KHL = Keeper_heartbeat_loop

let with_temp_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect
    ~finally:(fun () ->
      ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote dir))))
    (fun () -> f dir)
;;

let make_meta name =
  let json =
    `Assoc [ ("name", `String name); ("trace_id", `String ("trace-" ^ name)) ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("make_meta failed: " ^ err)
;;

let raw_provider_timeout_error ~phase =
  Agent_core.Error.Provider
    (Llm_provider.Error.Timeout
       { provider = "test_provider"
       ; timeout_phase = phase
       ; detail = "provider timeout"
       })

let raw_api_timeout_error () =
  Agent_core.Error.Api
    (Llm_provider.Retry.Timeout
       { message = "Per-provider timeout after 90.0s"; phase = None })

let tls_handshake_internal_error () =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Internal_unhandled_exception
       { site = Keeper_internal_error.runtime_runner_execute_site
       ; exn_repr = "TLS alert from peer: handshake failure"
       ; transport_error_kind = Some Llm_provider.Http_error.Tls_error
       })


let test_raw_agent_core_provider_timeout_preserves_typed_observation () =
  let err =
    raw_provider_timeout_error
      ~phase:
        (Some
           (Llm_provider.Http_error.Stream_idle
              Llm_provider.Http_error.Streaming_thinking))
  in
  Alcotest.(check bool)
    "raw provider timeout is a provider timeout"
    true
    (EC.is_provider_timeout_error err);
  Alcotest.(check bool)
    "raw provider timeout cycle failure is warn"
    true
    (EC.should_warn_keeper_cycle_failed err);
  match KPB.classify_core_error err with
  | KPB.Provider_timeout
      { source = KPB.Agent_core_provider
      ; phase = Some (Llm_provider.Http_error.Stream_idle Llm_provider.Http_error.Streaming_thinking)
      } -> ()
  | _ -> Alcotest.fail "expected typed AGENT_CORE streaming-thinking timeout observation"

let test_raw_agent_core_api_timeout_preserves_typed_observation () =
  let err = raw_api_timeout_error () in
  Alcotest.(check bool)
    "raw API timeout is a provider timeout"
    true
    (EC.is_provider_timeout_error err);
  match KPB.classify_core_error err with
  | KPB.Provider_timeout { source = KPB.Agent_core_api; phase = None } -> ()
  | _ -> Alcotest.fail "expected typed phase-free AGENT_CORE API timeout observation"

let check_registry_observation terminal ~core_error ~expected ~expected_timeout_prefix =
  with_temp_dir "timeout-observation" @@ fun base_path ->
  let meta = make_meta "timeout-observation" in
  let raw_error = "synthetic observation" in
  let reason =
    Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
      ?core_error terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
  in
  Fun.protect ~finally:R.For_testing.clear (fun () ->
    ignore (R.For_testing.register ~base_path meta.name meta);
    R.set_failure_reason ~base_path meta.name reason;
    let registry_entry =
      match R.get ~base_path meta.name with
      | Some entry -> entry
      | None -> Alcotest.fail "registered keeper disappeared before refresh"
    in
    KHL.refresh_failure_reason_after_turn
      ~registry_entry
      ~turn_fail_count:1;
    let stored =
      match R.get ~base_path meta.name with
      | Some { last_failure_reason = Some reason; _ } -> reason
      | _ -> Alcotest.fail "terminal cause was not stored in the registry"
    in
    let code, observed =
      match stored with
      | R.Provider_runtime_error { code; agent_core_timeout; _ } ->
        let expected_presence =
          match core_error, expected with
          | Some _, KPB.Provider_timeout _ -> true
          | None, _ | Some _, KPB.No_timeout_observed -> false
        in
        Alcotest.(check bool) "typed timeout evidence survives post-turn refresh"
          expected_presence (Option.is_some agent_core_timeout);
        code,
        KPB.classify_provider_runtime_error_record
          ?agent_core_timeout ~code ()
      | _ -> Alcotest.fail "expected the actual provider error registry record"
    in
    Alcotest.(check bool) "registry retains the timeout source and phase"
      true (observed = expected);
    let expected_summary =
      match expected_timeout_prefix with
      | Some prefix ->
        Printf.sprintf
          "%s (%s): %s; keeper can soft-fail and retry with provider cooldown."
          prefix code raw_error
      | None ->
        Printf.sprintf "Provider runtime error (%s): %s" code raw_error
    in
    match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
        ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) stored with
    | Some surface ->
      Alcotest.(check string) "public status describes the observed failure"
        expected_summary (Lazy.force surface.summary)
    | None -> Alcotest.fail "registry cause was missing from public status")

let check_error_observation err expected expected_timeout_prefix () =
  Alcotest.(check bool) "raw error retains the timeout source and phase"
    true (KPB.classify_core_error err = expected);
  let terminal = Keeper_turn_terminal.of_failure err in
  check_registry_observation terminal ~core_error:(Some err) ~expected
    ~expected_timeout_prefix

let timeout_observation_cases =
  let api phase =
    Agent_core.Error.Api
      (Llm_provider.Retry.Timeout { message = "synthetic timeout"; phase })
  in
  let network kind timeout_phase =
    Agent_core.Error.Provider
      (Llm_provider.Error.NetworkError
         { provider = "fixture"; kind; timeout_phase; detail = "synthetic timeout" })
  in
  [ "API timeout without phase", api None,
      KPB.Provider_timeout { source = KPB.Agent_core_api; phase = None },
      Some "API timeout"
  ; "API timeout with phase", api (Some Llm_provider.Http_error.Non_streaming_body),
      KPB.Provider_timeout
        { source = KPB.Agent_core_api; phase = Some Llm_provider.Http_error.Non_streaming_body },
      Some "API timeout during non_streaming_body"
  ; "API stream idle timeout",
      api (Some (Llm_provider.Http_error.Stream_idle Llm_provider.Http_error.Streaming_thinking)),
      KPB.Provider_timeout
        { source = KPB.Agent_core_api; phase = Some (Llm_provider.Http_error.Stream_idle Llm_provider.Http_error.Streaming_thinking) },
      Some "API timeout during stream_idle:streaming_thinking"
  ; "API explicit unknown phase", api (Some Llm_provider.Http_error.Unknown_timeout),
      KPB.Provider_timeout
        { source = KPB.Agent_core_api; phase = Some Llm_provider.Http_error.Unknown_timeout },
      Some "API timeout during unknown_timeout"
  ; "Provider timeout without phase", raw_provider_timeout_error ~phase:None,
      KPB.Provider_timeout { source = KPB.Agent_core_provider; phase = None },
      Some "Provider timeout"
  ; "Provider timeout with phase",
      raw_provider_timeout_error ~phase:(Some Llm_provider.Http_error.First_token),
      KPB.Provider_timeout
        { source = KPB.Agent_core_provider; phase = Some Llm_provider.Http_error.First_token },
      Some "Provider timeout during first_token"
  ; "Provider network timeout with phase",
      network Llm_provider.Http_error.Timeout
        (Some Llm_provider.Http_error.Http_operation),
      KPB.Provider_timeout
        { source = KPB.Agent_core_provider; phase = Some Llm_provider.Http_error.Http_operation },
      Some "Provider timeout during http_operation"
  ; "Provider network error without timeout evidence",
      network Llm_provider.Http_error.Dns_failure None,
      KPB.No_timeout_observed, None
  ]

let test_wire_only_api_timeout_does_not_invent_evidence () =
  let terminal =
    Keeper_turn_terminal.of_disposition
      (Keeper_turn_disposition.Provider_error
         (Keeper_turn_terminal_code.of_core_error ~wire:"api_error_timeout" ~timeout:None))
  in
  check_registry_observation terminal ~core_error:None
    ~expected:KPB.No_timeout_observed
    ~expected_timeout_prefix:None

let test_wire_only_provider_timeout_keeps_its_known_phase () =
  let terminal =
    Keeper_turn_terminal.of_disposition
      (Keeper_turn_disposition.Provider_error
         (Keeper_turn_terminal_code.of_core_error
            ~wire:"provider_error_timeout:queue"
            ~timeout:None))
  in
  check_registry_observation terminal ~core_error:None
    ~expected:
      (KPB.Provider_timeout { source = KPB.Agent_core_provider; phase = Some Llm_provider.Http_error.Queue })
    ~expected_timeout_prefix:(Some "Provider timeout during queue")

let test_api_specific_bridge_preserves_timeout_phase () =
  let error =
    Llm_provider.Retry.Timeout
      { message = "synthetic timeout"; phase = Some Llm_provider.Http_error.Queue }
  in
  let terminal =
    Keeper_turn_terminal.of_disposition
      (Keeper_turn_disposition.Provider_error
         (Keeper_agent_error.terminal_reason_code_of_core_error_typed
            (Agent_core.Error.Api error)))
  in
  check_registry_observation terminal
    ~core_error:(Some (Agent_core.Error.Api error))
    ~expected:
      (KPB.Provider_timeout { source = KPB.Agent_core_api; phase = Some Llm_provider.Http_error.Queue })
    ~expected_timeout_prefix:(Some "API timeout during queue")

let test_provider_network_timeout_without_phase_reaches_registry () =
  let error =
    Agent_core.Error.Provider
      (Llm_provider.Error.NetworkError
         { provider = "fixture"
         ; kind = Llm_provider.Http_error.Timeout
         ; timeout_phase = None
         ; detail = "synthetic timeout"
         })
  in
  let terminal = Keeper_turn_terminal.of_failure error in
  check_registry_observation terminal ~core_error:(Some error)
    ~expected:(KPB.Provider_timeout { source = KPB.Agent_core_provider; phase = None })
    ~expected_timeout_prefix:(Some "Provider timeout")

(* #38513: a reset reaches the runner the same way a refusal or a closed
   connection does, and none of those takes the short transient-runner retry
   that a TLS handshake failure takes. *)
let test_reset_internal_error_is_not_transient_runner () =
  let err =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Internal_unhandled_exception
         { site = Keeper_internal_error.runtime_runner_execute_site
         ; exn_repr = "Unix.Unix_error(Unix.ECONNRESET, \"read\", \"\")"
         ; transport_error_kind = Some Llm_provider.Http_error.Connection_reset
         })
  in
  Alcotest.(check bool)
    "runtime_runner reset is not a transient runner error"
    false
    (EC.is_transient_internal_runner_error err)

(* The runner reads a transport kind off the exception it caught, through
   the same classifier the HTTP client uses. A reset used to come back as a
   refusal here, from a hand copy of that classifier (#38513). *)
let test_runner_exception_reads_reset_as_reset () =
  let kind = Runtime_agent.For_testing.transport_error_kind_of_exception in
  let kind_label = function
    | None -> "none"
    | Some kind -> Llm_provider.Http_error.network_error_kind_to_string kind
  in
  let check_kind name expected exn =
    Alcotest.(check string) name expected (kind_label (kind exn))
  in
  check_kind
    "Unix ECONNRESET"
    "connection_reset"
    (Unix.Unix_error (Unix.ECONNRESET, "read", ""));
  check_kind
    "Eio reset carrying ECONNRESET"
    "connection_reset"
    (Eio.Exn.create
       (Eio.Net.E
          (Eio.Net.Connection_reset (Eio_unix.Unix_error (Unix.ECONNRESET, "read", "")))));
  check_kind
    "Eio reset carrying EPIPE stays a closed connection"
    "end_of_file"
    (Eio.Exn.create
       (Eio.Net.E
          (Eio.Net.Connection_reset (Eio_unix.Unix_error (Unix.EPIPE, "write", "")))));
  check_kind
    "Unix ECONNREFUSED stays a refusal"
    "connection_refused"
    (Unix.Unix_error (Unix.ECONNREFUSED, "connect", ""));
  check_kind "an Eio clock timeout is a timeout" "timeout" Eio.Time.Timeout;
  (* ENETDOWN was Unknown, so the runner read it as not transport (#52045). *)
  check_kind
    "Unix ENETDOWN names a missing route"
    "unreachable"
    (Unix.Unix_error (Unix.ENETDOWN, "connect", ""));
  (* The HTTP client does not read an exception's text as transport
     evidence, so the runner does not either. *)
  check_kind
    "a Failure whose text names a refusal is not transport"
    "none"
    (Failure "Connection refused");
  check_kind
    "a Sys_error whose text names a refusal is not transport"
    "none"
    (Sys_error "Connection refused");
  check_kind
    "a Unix error no kind names is not known to be transport"
    "none"
    (Unix.Unix_error (Unix.ENOENT, "open", "/missing"))

let test_tls_handshake_internal_error_is_transient () =
  let err = tls_handshake_internal_error () in
  Alcotest.(check bool)
    "runtime_runner TLS handshake failure is a transient runner error"
    true
    (EC.is_transient_internal_runner_error err);
  Alcotest.(check bool)
    "runtime_runner TLS handshake failure enters transient network retry"
    true
    (EC.is_transient_network_error err)

let test_provider_parse_rejection_stays_a_parse_rejection () =
  let err =
    Agent_core.Error.Provider
      (Llm_provider.Error.ParseError
         { detail = "sse: SSE parse failed: malformed_delta_tool_call" })
  in
  Alcotest.(check bool)
    "provider parse rejection is still classified as a server parse rejection"
    true
    (EC.is_server_rejected_parse_error err)

let test_provider_wire_error_is_not_rate_limit_or_request_parse () =
  let err =
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderWireError
         { provider = "glm"
         ; format = Llm_provider.Http_error.Sse
         ; kind = Llm_provider.Http_error.Malformed_payload
         ; detail = "SSE parse failed: malformed JSON"
         })
  in
  Alcotest.(check bool) "wire error is preserved" true (EC.is_provider_wire_error err);
  Alcotest.(check bool)
    "wire error is not request-body parse rejection"
    false
    (EC.is_provider_rejected_parse_error err);
  Alcotest.(check bool)
    "wire error is not server parse rejection"
    false
    (EC.is_server_rejected_parse_error err)

(* A 0-byte empty completion with a modeled non-overflow stop_reason (AGENT_CORE
   [Retry.Empty_attributed]) surfaces as [EmptyCompletion] with the reason
   still typed. *)
let test_attributed_empty_completion_stays_typed () =
  let err =
    Agent_core.Error.Provider
      (Llm_provider.Error.EmptyCompletion
         { provider = "ollama-cloud"
         ; stop_reason = Llm_provider.Types.EndTurn
         ; detail = "provider returned an empty assistant turn"
         })
  in
  Alcotest.(check bool)
    "attributed empty completion is an empty completion error"
    true
    (EC.is_empty_completion_error err);
  Alcotest.(check bool)
    "attributed empty completion is not a server parse rejection"
    false
    (EC.is_server_rejected_parse_error err)

(* AGENT_CORE surfaces an empty completion with an unmodeled stop_reason as a
   non-retryable [InvalidRequest].  This shape must stay classified as an
   invalid request, not as an empty completion: the classes drive telemetry
   and failure routing, and conflating them hides which boundary produced
   the empty turn. *)
let test_unmodeled_stop_reason_invalid_request_is_not_empty_completion () =
  let err =
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message =
             "empty completion with unmodeled stop_reason=\"glmtoken\": \
              provider returned an empty assistant turn"
         ; reason = Llm_provider.Retry.Unknown_invalid_request
         })
  in
  Alcotest.(check bool)
    "unmodeled stop_reason empty completion is not an empty completion error"
    false
    (EC.is_empty_completion_error err)

(* A generic 400 [InvalidRequest] is not an empty completion either: the
   classes stay distinct for telemetry and failure routing. Both count
   toward the crash-accounting streak identically — no class carries its own
   budget. *)
let test_generic_invalid_request_is_not_empty_completion () =
  let err =
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = "invalid request body"
         ; reason = Llm_provider.Retry.Unknown_invalid_request
         })
  in
  Alcotest.(check bool)
    "generic InvalidRequest is not an empty completion error"
    false
    (EC.is_empty_completion_error err)

(* #31958 regression pin: a transient network failure must advance the crash
   streak; a streak that stays 0 keeps a dead transport retrying forever with
   fleet health ok. Every step here is the production chain:
   record_failure_observation → registry count → the failure observation
   health reads, with the phase left Running. *)
let test_transient_network_failure_advances_crash_streak () =
  with_temp_dir "network-crash-streak" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let meta = make_meta "network-crash-streak" in
  let err = tls_handshake_internal_error () in
  Fun.protect
    ~finally:(fun () -> R.For_testing.clear ())
    (fun () ->
       ignore (R.For_testing.register ~base_path meta.name meta);
       KUF.record_failure_observation ~config ~meta ~err
         ~terminal_reason:(Keeper_turn_terminal.of_failure err)
         ~error_text:"TLS handshake"
         ~walk_causes:""
         ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate;
       Alcotest.(check int)
         "first network failure counts toward the streak"
         1
         (R.get_turn_failures ~base_path meta.name);
       KUF.record_failure_observation ~config ~meta ~err
         ~terminal_reason:(Keeper_turn_terminal.of_failure err)
         ~error_text:"TLS handshake"
         ~walk_causes:""
         ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate;
       let count = R.get_turn_failures ~base_path meta.name in
       Alcotest.(check int) "second network failure compounds the streak" 2 count;
       (match R.get ~base_path meta.name with
        | Some entry ->
          Alcotest.(check bool)
            "network failure is a failure observation"
            true
            (match R.failure_observation entry with
             | R.Failure_observed _ -> true
             | R.No_failure_observed -> false);
          Alcotest.(check string)
            "network failure leaves the phase running"
            "running"
            (KSM.phase_to_string entry.phase)
        | None -> Alcotest.fail "expected registered keeper"))

let default_runtime_toml =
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

(* A failed turn asks the Keeper's runtime route which assignment it ran on,
   as production does after startup initialized the default runtime. *)
let with_default_runtime f =
  let path = Filename.temp_file "observation_boundaries_runtime_" ".toml" in
  Out_channel.with_open_text path (fun oc -> output_string oc default_runtime_toml);
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore saved;
      Sys.remove path)
    (fun () ->
      match Runtime.init_default ~config_path:path with
      | Ok () -> f ()
      | Error detail -> Alcotest.failf "Runtime.init_default failed: %s" detail)
;;

let with_direct_run name f =
  let module Pulse = Keeper_turn_pulse in
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  with_default_runtime @@ fun () ->
  let base_path = config.Workspace.base_path in
  let meta = make_meta name in
  ignore (Workspace.init config ~agent_name:(Some "test"));
  let entry = R.For_testing.register ~base_path meta.name meta in
  Fun.protect
    ~finally:(fun () ->
      ignore (R.unregister_exact entry);
      Pulse.reset_for_tests ())
  @@ fun () ->
  let keeper_turn_id = meta.runtime.last_turn_id + 1 in
  let record_failure ~lane_terminal_error ~runtime_attempt_errors error =
    KUF.record_chat_turn_failure ~config ~meta ~keeper_turn_id
      ~turn_ctx_cell:(Keeper_tool_call_log.create_turn_ctx_cell ())
      ~observation:
        (Keeper_world_observation.observe_direct_keeper_msg ~config ~meta ~active_goals:(Ok []))
      ~latency_ms:5 ~degraded_retry_applied:None ~degraded_retry_deferred:None
      ~deferred_runtime_lane:None ~lane_terminal_error ~runtime_attempt_errors error
  in
  let record ~lane_terminal_error ~runtime_attempt_errors error =
    let outcome = Keeper_request_outcome.of_core_error error in
    let restored = ref 0 in
    let closed =
      Keeper_direct_turn_end.For_testing.close
        ~record_failure:(record_failure ~lane_terminal_error ~runtime_attempt_errors)
        ~restore_keepalive:(fun () -> incr restored)
        { outcome; failed_with = Some error }
    in
    Alcotest.(check bool) "the writer preserves the request outcome" true (closed == outcome);
    Alcotest.(check int) "the closed turn restored its keepalive" 1 !restored
  in
  f ~config ~meta ~keeper_turn_id ~record
;;

let test_failed_decision_write_keeps_the_live_chat_failure () =
  let name = "chat-write-failure" in
  with_direct_run name @@ fun ~config ~meta:_ ~keeper_turn_id:_ ~record ->
  let path = Keeper_types_support.keeper_decision_log_path config name in
  let failed_writes () =
    Otel_metric_store.get_metric_value Keeper_metrics.(to_string DecisionAuditFlushFailures)
      ~labels:[ "keeper", name ] ()
    |> Option.value ~default:0.
  in
  (* A directory at the file path refuses even a privileged writer. *)
  Fs_compat.mkdir_p path;
  let before = failed_writes () in
  record ~lane_terminal_error:None ~runtime_attempt_errors:[] (tls_handshake_internal_error ());
  Alcotest.(check (float 0.)) "the actual append failed" (before +. 1.) (failed_writes ());
  match Keeper_turn_pulse.get ~base_path:config.base_path ~keeper_name:name with
  | Some { slots = [ slot ]; last_answer = None; _ } ->
    Alcotest.(check int) "one direct run" 1 slot.causes.chat;
    Alcotest.(check int) "a failed append does not lose the failure" 1 slot.tally.failed
  | Some _ | None -> Alcotest.fail "expected one live slot after the failed write"
;;

let test_cancelled_decision_write_propagates_after_counting () =
  let module Pulse = Keeper_turn_pulse in
  let base_path = "pulse-cancel" and keeper_name = "cancel-after-write" in
  Fun.protect ~finally:Pulse.reset_for_tests @@ fun () ->
  let writes = ref 0 in
  let append () =
    incr writes;
    raise (Eio.Cancel.Cancelled Exit)
  in
  (match Pulse.record_direct_decision ~base_path ~keeper_name ~at:1730. Failed ~append with
   | () -> Alcotest.fail "the writer swallowed cancellation"
   | exception Eio.Cancel.Cancelled Exit -> ());
  Alcotest.(check int) "no retry after cancellation" 1 !writes;
  match Pulse.get ~base_path ~keeper_name with
  | Some { slots = [ slot ]; last_answer = None; _ } ->
    Alcotest.(check int) "one direct run" 1 slot.causes.chat;
    Alcotest.(check int) "the ended turn counts despite cancellation" 1 slot.tally.failed
  | Some _ | None -> Alcotest.fail "expected one live slot after cancellation"
;;

(* End one run at the chat failure boundary, then read the live pulse, the
   failed-turns query and a fresh pulse seeded from the written decision. *)
let with_chat_error name ~lane_terminal_error ~runtime_attempt_errors ~error
      ~rested ~cause ~executed_runtime_id check_end =
  let module Pulse = Keeper_turn_pulse in
  with_direct_run name @@ fun ~config ~meta ~keeper_turn_id ~record ->
  let base_path = config.Workspace.base_path in
  record ~lane_terminal_error ~runtime_attempt_errors error;
  let now = Time_compat.now () in
  let pulse_slot () =
    match Pulse.get ~base_path ~keeper_name:name with
    | Some { slots = [ slot ]; last_answer = None; _ } -> slot
    | Some _ | None -> Alcotest.fail "expected a single slot with no answer"
  in
  let live = pulse_slot () in
  Alcotest.(check int) "one direct turn" 1 live.causes.chat;
  Alcotest.(check int) "no success" 0 live.tally.ok;
  Alcotest.(check int) "failures" (if rested then 0 else 1) live.tally.failed;
  Alcotest.(check int) "rests" (if rested then 1 else 0) live.tally.rested;
  Pulse.reset_for_tests ();
  Pulse.seed_from_decision_log ~config ~keeper_name:name ~now ();
  Alcotest.(check bool) "restart preserves the slot and both tallies" true (live = pulse_slot ());
  let reading =
    match Keeper_failed_turns.read ~config ~now ~keeper_name:name with
    | Ok reading -> reading
    | Error _ -> Alcotest.fail "could not read failed turns"
  in
  Alcotest.(check int) "readable rows" 0 reading.unreadable_rows;
  Alcotest.(check int) "every failure has a cause" 0 reading.failed_rows_without_cause;
  (match rested, reading.rows with
   | true, [] -> ()
   | false, [ row ] ->
     Alcotest.(check (option int)) "allocated turn" (Some keeper_turn_id) row.turn_id;
     Alcotest.(check (option string)) "own trace"
       (Some (Keeper_id.Trace_id.to_string meta.runtime.trace_id)) row.trace_id;
     Alcotest.(check (option string)) "last actual dispatch"
       executed_runtime_id row.executed_runtime_id;
     Alcotest.(check bool) "typed cause in the drill-down" true (row.cause = cause);
     Alcotest.(check (option string)) "no provider prose in chat diagnostics" None row.error
   | true, _ :: _ | false, ([] | _ :: _ :: _) -> Alcotest.fail "unexpected failed turn count");
  let row =
    Keeper_types_support.keeper_decision_log_path config name
    |> Fs_compat.load_file |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  let cause_read = member "failure_cause" row |> to_string |> Keeper_turn_failure_cause.of_wire in
  Alcotest.(check bool) "the decision preserves the cause even for a rest" true
    (cause_read = Some cause);
  Alcotest.(check (option string)) "the decision names only a dispatched runtime"
    executed_runtime_id
    (member "provider_context" row |> member "executed_runtime_id" |> to_string_option);
  check_end ~base_path ~meta row
;;

let test_failed_chat_turn_counts_one_turn_failure () =
  let error = raw_provider_timeout_error ~phase:None in
  let failed runtime_id : Keeper_unified_turn_types.runtime_attempt_error =
    { runtime_id; dispatch = Keeper_attempt_dispatch.Dispatched; error }
  in
  let terminal : Keeper_lane_walk.lane_terminal_error =
    { origin_runtime_id = "provider.second"
    ; origin_attempt = 1
    ; checkpoint_after = None
    ; lane_error = error
    ; failure_release_at = None
    ; last_composed_request = Keeper_composed_request.Not_composed
    ; held = []
    ; stated_paths = []
    ; checked_waits = []
    }
  in
  let refused : Keeper_unified_turn_types.runtime_attempt_error =
    { runtime_id = "provider.third"
    ; dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch
    ; error = Agent_core.Error.Config (MissingEnvVar { var_name = "TEST_PROVIDER_KEY" })
    }
  in
  with_chat_error "chat-turn-failure" ~lane_terminal_error:(Some terminal)
    ~runtime_attempt_errors:[ failed "provider.first"; failed "provider.second"; refused ]
    ~error ~rested:false ~cause:Keeper_turn_failure_cause.Timed_out
    ~executed_runtime_id:(Some "provider.second")
  @@ fun ~base_path ~meta _ ->
  Alcotest.(check int) "a failed chat turn counts one turn failure" 1
    (R.get_turn_failures ~base_path meta.name);
  match R.get ~base_path meta.name with
  | Some entry ->
    Alcotest.(check bool) "the streak starts its clock" true
      (match entry.R.turn_failure_streak with
       | Some { since = Some _; count = 1 } -> true
       | Some _ | None -> false);
    Alcotest.(check bool) "the cause names the model the walk ended on" true
      (match entry.R.last_failure_reason with
       | Some (R.Provider_runtime_error { runtime_id = Some "provider.second"; _ }) -> true
       | Some _ | None -> false)
  | None -> Alcotest.fail "expected registered keeper"
;;

let test_fenced_chat_turn_keeps_effect_review effect_disposition () =
  let runtime_id = "provider.fenced" in
  let cause =
    Keeper_internal_error.Fenced_core
      (Keeper_request_failure_core.of_core_error (raw_provider_timeout_error ~phase:None))
  in
  let error =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Provider_attempt_effect_fenced { runtime_id; effect_disposition; cause })
  in
  let attempt : Keeper_unified_turn_types.runtime_attempt_error =
    { runtime_id; dispatch = Keeper_attempt_dispatch.Dispatched; error }
  in
  with_chat_error "chat-turn-fenced" ~lane_terminal_error:None ~runtime_attempt_errors:[ attempt ]
    ~error ~rested:false ~cause:Keeper_turn_failure_cause.Failed_after_effect
    ~executed_runtime_id:(Some runtime_id)
  @@ fun ~base_path ~meta row ->
  Alcotest.(check int) "one failure despite the carried error" 1
    (R.get_turn_failures ~base_path meta.name);
  match Keeper_turn_terminal.of_json (Yojson.Safe.Util.member "terminal_reason" row) with
  | Some { disposition = Effect_review_required { reason; _ }; _ } ->
    Alcotest.(check bool) "the decision identifies the provider fence" true
      (reason = Keeper_terminal_reason.Provider_attempt_effect_fenced)
  | Some { disposition = (Success | Checkpoint | Input_required | External_cancel
                          | Provider_error _ | Unknown _); _ }
  | None -> Alcotest.fail "the decision lost the obligation to check effects"
;;

let test_busy_chat_seat_is_a_rest () =
  let error =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "test_provider"; account_id = "busy" })
  in
  with_chat_error "chat-turn-busy" ~lane_terminal_error:None ~runtime_attempt_errors:[]
    ~error ~rested:true ~cause:Keeper_turn_failure_cause.Account_busy
    ~executed_runtime_id:None
  @@ fun ~base_path ~meta _ ->
  Alcotest.(check int) "seat contention leaves the streak unchanged" 0
    (R.get_turn_failures ~base_path meta.name)
;;

let test_expired_k3_stated_wait_stays_zero_duration_rest () =
  let err =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Provider_paths_waiting
         { runtime_id = "provider:a"; release_at = 199.5 })
  in
  let route = KUF.failure_route err in
  (match
     KUF.rest_of_turn_failure
       ~keeper_name:"keeper-a"
       ~now:200.0
       ~assignment_id:"assign-a"
       ~route
       ~err
       None
   with
   | KUF.Quota_rest { Keeper_walk_rest.release_at; waiting_on; basis } ->
     (match basis with
      | Keeper_walk_rest.Stated_walk_wait _ ->
        Alcotest.(check (float 0.0))
          "zero-duration rest clamps release_at to now"
          200.0
          release_at;
        Alcotest.(check string) "waiting_on preserved" "provider:a" waiting_on
      | Keeper_walk_rest.Failure_response | Keeper_walk_rest.Observed_path_rest | Keeper_walk_rest.Retry_floor _ ->
        Alcotest.fail "expected Stated_walk_wait basis")
   | KUF.Seat_contention_rest _ | KUF.Not_a_rest ->
     Alcotest.fail "expected zero-duration Quota_rest for expired K3 wait");
  with_chat_error "k3-expired-chat-rest" ~lane_terminal_error:None ~runtime_attempt_errors:[]
    ~error:err ~rested:true ~cause:Keeper_turn_failure_cause.Runtime_exhausted
    ~executed_runtime_id:None
  @@ fun ~base_path ~meta _ ->
  Alcotest.(check int) "expired K3 stated wait records zero chat turn failures" 0
    (R.get_turn_failures ~base_path meta.name)
;;

(* Exercise the failure producer, the production heartbeat cause refresh and
   public blocker surface, including a later failure and successful reset.
   The live loop's event dispatch and late-event filtering are not run here. *)
(* A resumed official-client Gate whose run failed ends its operation. When
   the Gate layer cannot read the session record, the ending still carries the
   run's own error, so the chat lane records the turn failure on that ending
   too. Before, that ending dropped the error and the failed turn left health
   unchanged. *)
let test_gate_ending_keeps_the_run_error_when_the_session_is_unreadable () =
  let module End = Keeper_direct_turn_end in
  let run_error = tls_handshake_internal_error () in
  let failed : (unit, Agent_core.Error.t) result = Error run_error in
  let cause = (Keeper_request_failure.of_core_error run_error).cause in
  let calls = ref 0 in
  let ending answer ~decided ~result =
    End.For_testing.decision_ending ~keeper_name:"gate-ending"
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:"gate-ending" ~absolute_turn:1)
      ~failed_run_end:(fun ~run_error:seen () ->
        incr calls;
        Alcotest.(check bool) "the Gate layer reads the run's own error" true (seen == run_error);
        answer)
      ~decided ~result
  in
  let ended name = function
    | Ok () -> Alcotest.failf "%s did not end the request" name
    | Error { End.outcome; failed_with } -> outcome, failed_with
  in
  let goes_on name ending =
    Alcotest.(check bool) name true (Result.is_ok ending)
  in
  let cause_of name = function
    | Keeper_request_outcome.Turn_failed { failure; _ } -> failure.cause
    | Keeper_request_outcome.Turn_answered _ -> Alcotest.failf "%s ended as an answer" name
  in
  let keeps_error name failed_with =
    Alcotest.(check bool) (name ^ " keeps the run's error") true
      (match failed_with with Some kept -> kept == run_error | None -> false)
  in
  let outcome, failed_with =
    ending (Error "session store unreadable") ~decided:(Some ()) ~result:failed
    |> ended "an unreadable session"
  in
  keeps_error "an unreadable session" failed_with;
  Alcotest.(check bool) "an unreadable session says what could not be read" true
    (cause_of "an unreadable session" outcome
     = Keeper_request_failure.Turn_continuation_unpersisted
         { stage = Gate_suspend; detail = "session store unreadable" });
  let outcome, failed_with =
    ending (Ok (Keeper_direct_gate_continuation.Ends_with cause)) ~decided:(Some ()) ~result:failed
    |> ended "a named cause"
  in
  keeps_error "a named cause" failed_with;
  Alcotest.(check bool) "the request ends with the named cause" true
    (cause_of "a named cause" outcome == cause);
  let outcome, failed_with =
    ending (Ok (Keeper_direct_gate_continuation.Goes_to_next_turn "the session moved on"))
      ~decided:(Some ()) ~result:failed
    |> ended "a decision left to the next turn"
  in
  Alcotest.(check bool) "a request handed over is not a failed turn" true
    (Option.is_none failed_with);
  let restored = ref 0 in
  let outcome =
    End.For_testing.close { outcome; failed_with }
      ~record_failure:(fun _ -> Alcotest.fail "a handoff tried to write a failure decision")
      ~restore_keepalive:(fun () -> incr restored)
  in
  Alcotest.(check int) "the handoff returned to the keepalive" 1 !restored;
  (match outcome with
   | Keeper_request_outcome.Turn_answered { turn_outcome; _ } ->
     Alcotest.(check bool) "a decision left to the next turn hands the request over" true
       (Keeper_turn_outcome.equal turn_outcome Keeper_turn_outcome.Handed_to_next_turn)
   | Keeper_request_outcome.Turn_failed _ ->
     Alcotest.fail "a decision left to the next turn ended as a failure");
  goes_on "an Agent Core Gate goes on to wait"
    (ending (Ok Keeper_direct_gate_continuation.Stays_open) ~decided:(Some ()) ~result:failed);
  Alcotest.(check int) "each failed resumed run asks the Gate layer once" 4 !calls;
  goes_on "a turn without a Gate goes on" (ending (Error "unused") ~decided:None ~result:failed);
  goes_on "a successful resumed run goes on"
    (ending (Error "unused") ~decided:(Some ()) ~result:(Ok ()));
  Alcotest.(check int) "a turn without a failed resumed run does not ask the Gate layer" 4
    !calls

let record_failed_turn ~config ~meta err =
  let error_text = Agent_core.Error.to_string err in
  let terminal_reason = Keeper_turn_terminal.of_failure err in
  KUF.record_failure_observation ~config ~meta ~terminal_reason ~err ~error_text
    ~walk_causes:"" ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate

let refresh_failure_reason ~base_path ~keeper_name =
  let registry_entry =
    match R.get ~base_path keeper_name with
    | Some entry -> entry
    | None -> Alcotest.fail "registered keeper disappeared before refresh"
  in
  KHL.refresh_failure_reason_after_turn ~registry_entry
    ~turn_fail_count:(R.get_turn_failures ~base_path keeper_name)

let failure_reason ~base_path ~keeper_name =
  match Option.bind (R.get ~base_path keeper_name) (fun entry -> entry.R.last_failure_reason) with
  | Some reason -> reason
  | None -> Alcotest.fail "expected current failure reason"

let test_failed_ticks_preserve_current_runtime_cause () =
  with_temp_dir "failure-cause-ticks" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let meta = make_meta "failure-cause-ticks" in
  Fun.protect ~finally:(fun () -> R.For_testing.clear ()) (fun () ->
    ignore (R.For_testing.register ~base_path meta.name meta);
    record_failed_turn ~config ~meta
      (Agent_core.Error.Provider
         (Llm_provider.Error.ServerError
            { provider = "provider"; code = 503; transient = true; detail = "overloaded" }));
    refresh_failure_reason ~base_path ~keeper_name:meta.name;
    (match failure_reason ~base_path ~keeper_name:meta.name with
     | R.Provider_runtime_error { agent_core_timeout = None; _ } -> ()
     | reason -> Alcotest.failf "server error cause lost: %s" (R.failure_reason_to_string reason));
    (match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
        ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt))
             (failure_reason ~base_path ~keeper_name:meta.name) with
     | Some surface -> Alcotest.(check string) "public blocker" "provider_runtime_error"
        (Masc.Keeper_status_bridge.runtime_blocker_class_to_string surface.blocker_class)
     | None -> Alcotest.fail "missing public blocker");
    record_failed_turn ~config ~meta
      (raw_provider_timeout_error
         ~phase:(Some (Llm_provider.Http_error.Stream_idle
                        Llm_provider.Http_error.Streaming_thinking)));
    refresh_failure_reason ~base_path ~keeper_name:meta.name;
    Alcotest.(check int) "both failures counted" 2 (R.get_turn_failures ~base_path meta.name);
    (match failure_reason ~base_path ~keeper_name:meta.name with
     | R.Provider_runtime_error { code; agent_core_timeout; _ } ->
       (match KPB.classify_provider_runtime_error_record ?agent_core_timeout ~code () with
        | KPB.Provider_timeout _ -> ()
        | KPB.No_timeout_observed -> Alcotest.fail "new cause is not a timeout")
     | reason -> Alcotest.failf "new timeout cause lost: %s" (R.failure_reason_to_string reason));
    Alcotest.(check bool) "successful turn resets" true
      (Keeper_turn_failure_streak.reset ~base_path ~keeper_name:meta.name);
    Alcotest.(check int) "success clears count" 0 (R.get_turn_failures ~base_path meta.name);
    Alcotest.(check bool) "success clears cause" true
      (Option.bind (R.get ~base_path meta.name) (fun entry -> entry.R.last_failure_reason) = None))

let test_crashed_tick_replaces_previous_configuration_cause () =
  with_temp_dir "failure-cause-crash" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let meta = make_meta "failure-cause-crash" in
  Fun.protect ~finally:(fun () -> R.For_testing.clear ()) (fun () ->
    let registry_entry = R.For_testing.register ~base_path meta.name meta in
    record_failed_turn ~config ~meta
      (Agent_core.Error.Config (MissingEnvVar { var_name = "TEST_PROVIDER_KEY" }));
    refresh_failure_reason ~base_path ~keeper_name:meta.name;
    KHL.record_crashed_cycle_failure
      ~registry_entry
      ~cause:None
      (Failure "synthetic cycle crash");
    refresh_failure_reason ~base_path ~keeper_name:meta.name;
    Alcotest.(check int) "both failures counted" 2 (R.get_turn_failures ~base_path meta.name);
    match failure_reason ~base_path ~keeper_name:meta.name with
    | R.Exception _ -> ()
    | reason -> Alcotest.failf "previous cause survived new crash: %s" (R.failure_reason_to_string reason))

let test_extra_system_context_preserves_typed_blocks () =
  let blocks =
    [ Prompt_block_id.Dynamic_context, "dynamic"
    ; Prompt_block_id.Temporal_summary, "summary"
    ; Prompt_block_id.Memory_os_recall, "memory"
    ]
  in
  let assembly =
    Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None
      ~existing_extra_system_context:(Some "existing")
      ~blocks
  in
  Alcotest.(check bool) "typed blocks unchanged" true (assembly.blocks = blocks);
  Alcotest.(check (option string))
    "complete source order reaches AGENT_CORE"
    (Some "existing\n\ndynamic\n\nsummary\n\nmemory")
    assembly.extra_system_context;
  let module Assembly = Keeper_context_assembly in
  let repeated = "기억 \"동일\"\n반복" in
  List.iter (fun prefix ->
    List.iter (fun blocks ->
      let issued = Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None
        ~existing_extra_system_context:prefix ~blocks in
      let expected = List.fold_left (fun before (_,text) -> match before with
        | None -> Some text | Some before -> Some (before ^ "\n\n" ^ text)) prefix blocks in
      Alcotest.(check (option string)) "None/Some empty and original concatenation preserved"
        expected issued.extra_system_context;
      match expected,issued.receipt with
      | None,None -> ()
      | Some text,Some receipt ->
        Alcotest.(check int) "receipt counts raw UTF8 bytes" (String.length text) receipt.bytes;
        Alcotest.(check string) "whole raw carrier hash"
          (Agent_core_sha256.hex text) receipt.sha256;
        let cursor = ref 0 and block_index = ref 0 and prefix_seen = ref false in
        List.iter (fun (span:Assembly.span) ->
          Alcotest.(check int) "ordered spans have no gaps or overlap" !cursor span.offset;
          let source = String.sub text span.offset span.bytes in
          Alcotest.(check string) "span hash binds exact issued bytes"
            (Agent_core_sha256.hex source) span.sha256;
          (match span.kind with
           | Assembly.Block block ->
             let expected_block,expected_text = List.nth blocks !block_index in
             Alcotest.(check bool) "identity comes from ordered producer, not matching text" true
               (block=expected_block);
             Alcotest.(check string) "complete block bytes preserved" expected_text source;
             incr block_index
           | Assembly.Unattributed Assembly.Existing_prefix ->
             prefix_seen:=true;
             Alcotest.(check (option string)) "prefix retained including empty Some" prefix (Some source)
           | Assembly.Unattributed Assembly.Separator ->
             Alcotest.(check string) "separator remains unattributed" "\n\n" source);
          cursor:=span.offset+span.bytes) receipt.spans;
        Alcotest.(check int) "all blocks covered once" (List.length blocks) !block_index;
        Alcotest.(check bool) "prefix presence is distinct from its byte length"
          (Option.is_some prefix) !prefix_seen;
        Alcotest.(check int) "raw byte partition closes" (String.length text) !cursor;
        let ids = List.map fst blocks in
        let unique = List.length (List.sort_uniq compare ids) = List.length ids in
        Alcotest.(check bool) "only prefix-free exact carrier permits splitting"
          (Option.is_none prefix && unique) (Option.is_some (Assembly.blocks_for_carrier issued text));
        Alcotest.(check bool) "different carrier cannot reuse a receipt" false
          (Option.is_some (Assembly.blocks_for_carrier issued (text ^ "changed")))
      | None,Some _ | Some _,None -> Alcotest.fail "carrier presence and receipt disagree")
      [[];[Prompt_block_id.Memory_os_recall,""];
       [Prompt_block_id.Memory_os_recall,repeated;Prompt_block_id.Librarian_working_context,repeated];
       [Prompt_block_id.Memory_os_recall,repeated;Prompt_block_id.Memory_os_recall,repeated]])
    [None;Some "";Some repeated]

let observe_span ~expected ~outcome f =
  let errors = ref [] and marked = ref 0 and outcomes = ref [] in
  let value =
    Otel_spans.with_test_event_emitter
      ~enabled:true
      ~emit_event:(fun ~name:_ ~attrs:_ -> ())
      ~emit_attrs:(fun ~attrs ->
        match List.assoc_opt "error.type" attrs, List.assoc_opt "masc.turn.outcome" attrs with
        | Some (`String label), None -> errors := label :: !errors
        | None, Some (`String label) -> outcomes := label :: !outcomes
        | _ -> Alcotest.fail "unexpected terminal attributes")
      ~set_status:(fun status ->
        Alcotest.(check bool) "span error status" true
          (status.Opentelemetry.Span_status.code = Opentelemetry.Span_status.Status_code_error);
        incr marked)
      f
  in
  Alcotest.(check int) "status writes" (Option.fold ~none:0 ~some:(fun _ -> 1) expected) !marked;
  Alcotest.(check (list string)) "terminal categories" (Option.to_list expected) !errors;
  Alcotest.(check (list string)) "recorded disposition"
    (List.map Keeper_transition_audit.completed_turn_outcome_to_string (Option.to_list outcome))
    !outcomes;
  value
;;

let test_settlement_span () =
  let module Turn = Keeper_unified_turn in
  let meta = make_meta "traced-turn" in
  let error = Agent_core.Error.Internal "private detail" in
  let label = Agent_core.Error.(category_label (category error)) in
  let check expected settled =
    let outcome =
      match fst settled with
      | Error _ -> Some Keeper_transition_audit.Turn_failed
      | Ok success -> Turn.completed_outcome success
    in
    let finishes = ref [] in
    let record observed = finishes := observed :: !finishes in
    let result = observe_span ~expected ~outcome (fun () ->
      Keeper_turn_span.finish ~record (fun () ->
        Keeper_unified_turn_execution.with_turn_span ~meta ~runtime_id:"selected"
          ~max_context:4096 ~channel:Keeper_world_observation.Scheduled_autonomous
          ~on_success:Turn.completed_outcome (fun _ -> settled))) in
    Alcotest.(check bool) "one matching registry outcome" true (!finishes = [outcome]);
    Alcotest.(check bool) "outcome and lane state pass through intact" true (result == settled)
  in
  check None (Ok (Turn.Turn_completed { meta }), None);
  check None (Ok (Turn.Turn_input_required meta), None);
  check None (Ok (Turn.Turn_checkpointed { meta }), Some "next");
  check (Some label) (Error error, None);
  check (Some label) (Error error, Some "next");
  let err = Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Provider_paths_waiting { runtime_id = "provider:a"; release_at = 199.5 }) in
  let rest = KUF.rest_of_turn_failure ~keeper_name:meta.name ~now:200.
    ~assignment_id:"assign-a" ~route:(KUF.failure_route err) ~err None in
  match rest with
  | KUF.Quota_rest rest ->
    check None (Ok (Turn.Turn_rested { meta; rest; deferred_runtime_lane = None }), None)
  | KUF.Seat_contention_rest _ | KUF.Not_a_rest -> Alcotest.fail "expected a quota rest"
;;

let test_direct_dispatch_span () =
  let module Audit = Keeper_transition_audit in
  let answered turn_outcome =
    Keeper_request_outcome.Turn_answered
      { text = ""
      ; turn_outcome
      ; turn_ref = Ids.Turn_ref.make ~trace_id:"dispatch-span" ~absolute_turn:1
      ; delivered_to = None
      ; reply_capture = None
      }
  in
  let check ?(continuation_committed = false) expected outcome dispatch =
    let finishes = ref [] in
    let actual = observe_span ~expected ~outcome:(Some outcome) (fun () ->
      Keeper_turn.For_testing.run_observed_dispatch ~name:"direct"
        ~continuation_committed:(fun () -> continuation_committed)
        ~finish:(fun result -> finishes := result :: !finishes)
        (fun () -> dispatch)) in
    Alcotest.(check bool) "dispatch passes through" true (actual == dispatch);
    Alcotest.(check bool) "registry and span agree" true (!finishes = [outcome])
  in
  check None Audit.Turn_substantive (answered Keeper_turn_outcome.Visible_reply);
  check None Audit.Turn_deferred (answered Keeper_turn_outcome.Continuation_checkpoint);
  let failure = Keeper_request_failure.of_core_error (Agent_core.Error.Internal "not a label") in
  let failed =
    Keeper_request_outcome.Turn_failed
      { failure_class = Tool_result.Runtime_failure; failure; turn_ref = None } in
  let label = Keeper_request_failure.Failure_kind.to_wire
    (Keeper_request_failure.failure_kind failure) in
  check (Some label) Audit.Turn_failed failed;
  check ~continuation_committed:true None Audit.Turn_deferred failed
;;

let test_exceptional_turns () =
  let module Audit = Keeper_transition_audit in
  let meta = make_meta "raised-turn" in
  let exercise ~direct ~commit ~outcome cause =
    let finishes = ref [] and committed = ref false and closed = ref false in
    let source = ref None in
    let fail () =
      committed := commit;
      let bt = Printexc.get_callstack 1 in
      source := Some bt;
      Printexc.raise_with_backtrace cause bt
    in
    let record observed = finishes := observed :: !finishes in
    let expected =
      if outcome = Audit.Turn_failed then
        Some Agent_core.Error.(category_label Internal_category)
      else None
    in
    let invoke () =
      if direct then
        ignore (Keeper_turn.For_testing.run_observed_dispatch ~name:meta.name
          ~continuation_committed:(fun () -> !committed)
          ~finish:(fun result -> record (Some result)) fail)
      else
        ignore (Keeper_turn_span.finish ~record (fun () ->
          let captured =
            Keeper_unified_turn_execution.with_turn_span ~meta ~runtime_id:"selected"
              ~max_context:4096 ~channel:Keeper_world_observation.Scheduled_autonomous
              ~on_success:Keeper_unified_turn.completed_outcome (fun _ -> fail ())
          in
          closed := true;
          captured))
    in
    observe_span ~expected ~outcome:(Some outcome) (fun () ->
      match invoke () with
      | () -> Alcotest.fail "expected the original exception"
      | exception exn ->
        let bt = Printexc.get_raw_backtrace () in
        Alcotest.(check bool) "original exception object" true (exn == cause);
        Alcotest.(check bool) "cleanup before propagation" true (!finishes = [Some outcome]);
        if not direct then Alcotest.(check bool) "callback closed normally" true !closed;
        let first stack = Printexc.get_raw_backtrace_slot stack 0 in
        Alcotest.(check bool) "original raising frame" true
          (first bt = first (Option.get !source)))
  in
  let saved = Printexc.backtrace_status () in
  Fun.protect ~finally:(fun () -> Printexc.record_backtrace saved) (fun () ->
    Printexc.record_backtrace true;
    let fault = Failure "projection failed" in
    let stop = Keeper_owner_signals.Stop_active_child in
    let cancel = Eio.Cancel.Cancelled Keeper_registry_types.Operator_interrupt in
    List.iter (fun direct ->
      let run = exercise ~direct ~commit:false in
      run ~outcome:Audit.Turn_failed fault;
      run ~outcome:Audit.Turn_cancelled stop;
      run ~outcome:Audit.Turn_cancelled cancel;
      run ~outcome:Audit.Turn_failed (Eio.Cancel.Cancelled fault);
      run ~outcome:Audit.Turn_failed
        (Eio.Exn.Multiple [ stop, Printexc.get_callstack 0; fault, Printexc.get_callstack 0 ]))
      [false; true];
    let after_commit = exercise ~direct:true ~commit:true ~outcome:Audit.Turn_deferred in
    after_commit fault;
    after_commit cancel)
;;

let () =
  Alcotest.run "keeper_runtime_observation_boundaries"
  [
    ( "terminal span",
      [ Alcotest.test_case "final result independent of pending lane" `Quick test_settlement_span
      ; Alcotest.test_case "direct turn and committed continuation" `Quick test_direct_dispatch_span
      ; Alcotest.test_case "exceptions close the span before propagation" `Quick test_exceptional_turns
      ] );
    ( "terminal to registry to status",
      List.map
        (fun (name, error, expected, expected_timeout_prefix) ->
          Alcotest.test_case name `Quick
            (check_error_observation error expected expected_timeout_prefix))
        timeout_observation_cases
      @ [ Alcotest.test_case "wire-only API timeout retains missing evidence" `Quick
            test_wire_only_api_timeout_does_not_invent_evidence
        ; Alcotest.test_case "API-specific producer retains phase" `Quick
            test_api_specific_bridge_preserves_timeout_phase
        ; Alcotest.test_case "wire-only Provider timeout keeps its known phase" `Quick
            test_wire_only_provider_timeout_keeps_its_known_phase
        ; Alcotest.test_case "Provider network timeout without phase reaches registry" `Quick
            test_provider_network_timeout_without_phase_reaches_registry
        ] );
    ( "typed observations",
      [
        Alcotest.test_case "raw AGENT_CORE provider timeout remains typed" `Quick
          test_raw_agent_core_provider_timeout_preserves_typed_observation;
        Alcotest.test_case "raw AGENT_CORE API timeout remains typed" `Quick
          test_raw_agent_core_api_timeout_preserves_typed_observation;
        Alcotest.test_case "TLS handshake internal error is transient" `Quick
          test_tls_handshake_internal_error_is_transient;
        Alcotest.test_case "reset internal error is not a transient runner error" `Quick
          test_reset_internal_error_is_not_transient_runner;
        Alcotest.test_case "runner exception reads a reset as a reset" `Quick
          test_runner_exception_reads_reset_as_reset;
        Alcotest.test_case "provider parse rejection stays typed" `Quick
          test_provider_parse_rejection_stays_a_parse_rejection;
        Alcotest.test_case
          "provider wire error stays distinct" `Quick
          test_provider_wire_error_is_not_rate_limit_or_request_parse;
        Alcotest.test_case "attributed empty completion stays typed" `Quick
          test_attributed_empty_completion_stays_typed;
        Alcotest.test_case
          "unmodeled stop_reason InvalidRequest is not empty completion" `Quick
          test_unmodeled_stop_reason_invalid_request_is_not_empty_completion;
        Alcotest.test_case
          "generic InvalidRequest is not empty completion" `Quick
          test_generic_invalid_request_is_not_empty_completion;
        Alcotest.test_case "failed ticks preserve current runtime cause" `Quick
          test_failed_ticks_preserve_current_runtime_cause;
        Alcotest.test_case "crashed tick replaces previous configuration cause" `Quick
          test_crashed_tick_replaces_previous_configuration_cause;
        Alcotest.test_case "extra system context preserves typed blocks" `Quick
          test_extra_system_context_preserves_typed_blocks;
        Alcotest.test_case
          "transient network failure advances the crash streak" `Quick
          test_transient_network_failure_advances_crash_streak;
        Alcotest.test_case
          "a failed chat turn counts one turn failure" `Quick
          test_failed_chat_turn_counts_one_turn_failure;
        Alcotest.test_case
          "a decision log write failure keeps the ended chat in the live pulse" `Quick
          test_failed_decision_write_keeps_the_live_chat_failure;
        Alcotest.test_case
          "cancellation of a direct decision write propagates after counting" `Quick
          test_cancelled_decision_write_propagates_after_counting;
        Alcotest.test_case
          "a chat turn with an attempted effect keeps the review" `Quick
          (test_fenced_chat_turn_keeps_effect_review
             Keeper_provider_attempt_effect_core.Effect_attempted);
        Alcotest.test_case
          "a chat turn with unknown effects keeps the review" `Quick
          (test_fenced_chat_turn_keeps_effect_review
             Keeper_provider_attempt_effect_core.Observation_unavailable);
        Alcotest.test_case
          "a busy chat seat counts as a rest" `Quick
          test_busy_chat_seat_is_a_rest;
        Alcotest.test_case
          "expired K3 stated wait stays a zero-duration rest" `Quick
          test_expired_k3_stated_wait_stays_zero_duration_rest;
        Alcotest.test_case
          "an unreadable Gate session keeps the run's error" `Quick
          test_gate_ending_keeps_the_run_error_when_the_session_is_unreadable;
      ] );
  ]
