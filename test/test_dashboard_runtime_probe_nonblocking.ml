open Alcotest
open Masc

(* The runtime-probe route never runs a probe: the server's probe loop does.
   A read serves the loop's latest value, or a warming-up envelope before the
   first probe lands.

   "No probe on the request path" is asserted with a deterministic invocation
   COUNTER ([slow_runner_invoked]), not a wall-clock threshold. The
   [refresh_state] field of the response is asserted directly, so every
   freshness branch (warming_up / served_stale / recent / fresh) is verified by
   state transition rather than by timing. If a change makes a read call
   [run_dashboard_runtime_probe], [slow_runner_invoked] becomes 1 and these
   tests fail. *)

(* A probe whose only content is a marker in [observations], so a test can tell
   a cached value served as it is from a placeholder. *)
let marker_probe marker : Runtime_probe_view.probe =
  Runtime_probe_view.degraded_probe
    ~source:"test"
    ~checked_at:"1970-01-01T00:00:00Z"
    ~status:Runtime_probe_view.Degraded
    ~error:"none"
    ~observation:marker
    ~limitation:"test value"

let slow_runner_invoked = ref 0

let slow_runner () : Runtime_probe_view.probe =
  incr slow_runner_invoked;
  (* Simulate an expensive probe (e.g. cold Ollama model load). The tests assert
     on [slow_runner_invoked], not on elapsed time; the sleep only makes a
     synchronous-call regression additionally visible as a slow run. *)
  Unix.sleepf 3.0;
  marker_probe "slow-runner"

(* Inspectors for the [http_json] response envelope (top-level fields wrapping
   the [probe] value). *)

let probe_ok_of = function
  | `Assoc fields ->
    (match List.assoc_opt "probe" fields with
     | Some (`Assoc inner) ->
       (match List.assoc_opt "probe_ok" inner with
        | Some (`Bool b) -> b
        | _ -> true)
     | _ -> true)
  | _ -> true

let cache_hit_of = function
  | `Assoc fields ->
    (match List.assoc_opt "cache_hit" fields with
     | Some (`Bool b) -> b
     | _ -> false)
  | _ -> false

let refresh_state_of = function
  | `Assoc fields ->
    (match List.assoc_opt "refresh_state" fields with
     | Some (`String s) -> s
     | _ -> "?")
  | _ -> "?"

(* Pull a marker string out of the [probe] field, to prove the cached value was
   served verbatim (not replaced by a placeholder). *)
let probe_marker_of = function
  | `Assoc fields ->
    (match List.assoc_opt "probe" fields with
     | Some (`Assoc inner) ->
       (match List.assoc_opt "observations" inner with
        | Some (`List [ `String s ]) -> Some s
        | _ -> None)
     | _ -> None)
  | _ -> None

(* Inspectors for a bare probe value, used by the failure-envelope contract
   test. *)

let envelope_probe_ok (probe : Runtime_probe_view.probe) = probe.probe_ok

let envelope_status (probe : Runtime_probe_view.probe) =
  Runtime_probe_view.probe_status_to_string probe.status

let reset_probe_seams () =
  Server_dashboard_http_runtime_info.clear_dashboard_runtime_probe_runner_for_tests ();
  Server_dashboard_http_runtime_info.clear_dashboard_runtime_probe_cache_for_tests ()

(* P1: failure-visibility contract. When a probe raises, the
   failure envelope kept as the value must carry probe_ok=false and a
   distinct [unreachable] status (not [warming_up]) so the dashboard can tell
   "probe failed" apart from "probe still warming up". If this regresses to
   "log only, never cache the cause", the operator loses the failure reason. *)

let test_failure_envelope_carries_unreachable_status () =
  let envelope =
    Server_dashboard_http_runtime_info.dashboard_runtime_probe_failure_envelope_of_exn
      (Failure "simulated ollama timeout")
  in
  check bool "failure envelope probe_ok false" false (envelope_probe_ok envelope);
  check string "failure envelope status unreachable" "unreachable"
    (envelope_status envelope)

(* Cold start: no cache value. The route must return a warming-up placeholder
   without ever invoking the (synchronous) runner. *)
let test_cold_start_returns_warming_up_without_probe () =
  reset_probe_seams ();
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_runner_for_tests
    slow_runner;
  slow_runner_invoked := 0;
  let json =
    Server_dashboard_http_runtime_info.dashboard_runtime_probe_http_json ()
  in
  check int "slow runner never invoked on cold start" 0 !slow_runner_invoked;
  check bool "warming-up envelope returned (probe_ok false)" false (probe_ok_of json);
  check bool "cache_hit false on cold start" false (cache_hit_of json);
  check string "refresh_state is warming_up" "warming_up" (refresh_state_of json);
  reset_probe_seams ()

(* force=1 with a stale cache value: the route serves the stale value at once
   (no probe on the request path) and tags it [served_stale]: the read woke the
   probe loop, which announces runtime_probe when its probe lands. *)
let test_force_with_stale_cache_serves_stale_without_probe () =
  reset_probe_seams ();
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_runner_for_tests
    slow_runner;
  slow_runner_invoked := 0;
  let stale_probe = marker_probe "stale-cache-value" in
  (* Older than both the TTL (30s) and the force window (10s). *)
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_cache_for_tests
    ~probe:stale_probe ~age_sec:100.0 ();
  let json =
    Server_dashboard_http_runtime_info.dashboard_runtime_probe_http_json
      ~force:true ()
  in
  check int "slow runner never invoked on force=1 stale" 0 !slow_runner_invoked;
  check string "refresh_state is served_stale" "served_stale" (refresh_state_of json);
  check bool "cache_hit false (value is stale, the loop was woken)" false
    (cache_hit_of json);
  check (option string) "stale value served verbatim" (Some "stale-cache-value")
    (probe_marker_of json);
  reset_probe_seams ()

(* force=1 within the recent-value window: the recent value is served as a hit
   and tagged [recent]; the loop is not woken (force rate limit) and the
   runner is not invoked. *)
let test_force_within_recent_window_serves_recent () =
  reset_probe_seams ();
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_runner_for_tests
    slow_runner;
  slow_runner_invoked := 0;
  let recent_probe = marker_probe "recent-cache-value" in
  (* Within the force window (10s). *)
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_cache_for_tests
    ~probe:recent_probe ~age_sec:1.0 ();
  let json =
    Server_dashboard_http_runtime_info.dashboard_runtime_probe_http_json
      ~force:true ()
  in
  check int "slow runner never invoked on force=1 recent" 0 !slow_runner_invoked;
  check string "refresh_state is recent" "recent" (refresh_state_of json);
  check bool "cache_hit true (recent value within force window)" true
    (cache_hit_of json);
  check (option string) "recent value served verbatim" (Some "recent-cache-value")
    (probe_marker_of json);
  reset_probe_seams ()

(* A value younger than the TTL is served as a [fresh] hit, verbatim, and
   the read runs no probe. *)
let test_fresh_hit_serves_fresh_without_probe () =
  reset_probe_seams ();
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_runner_for_tests
    slow_runner;
  slow_runner_invoked := 0;
  let fresh_probe = marker_probe "fresh-value" in
  (* Within the cache TTL (30s) and outside the force window (10s). *)
  Server_dashboard_http_runtime_info.set_dashboard_runtime_probe_cache_for_tests
    ~probe:fresh_probe ~age_sec:20.0 ();
  let json =
    Server_dashboard_http_runtime_info.dashboard_runtime_probe_http_json ()
  in
  check int "slow runner never invoked on a fresh hit" 0 !slow_runner_invoked;
  check string "refresh_state is fresh" "fresh" (refresh_state_of json);
  check bool "cache_hit true (value within TTL)" true (cache_hit_of json);
  check (option string) "fresh value served verbatim" (Some "fresh-value")
    (probe_marker_of json);
  reset_probe_seams ()

(* ---- Switch-bearing pins (#22067) -------------------------------------------

   The tests above run without an Eio server switch, so the branch that only
   exists under one stays unexercised there: the concurrent provider fan-out in
   [dashboard_runtime_probe_payload_json_of_runtimes]. Each pin below installs
   a switch as the server root switch (as the server boot path does) for the
   duration of one test and restores the previous Eio context afterwards, so
   the switch never leaks into the switch-less tests. *)

let with_server_switch f =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let saved = Eio_context.snapshot_state () in
  Fun.protect
    ~finally:(fun () -> Eio_context.restore_state saved)
    (fun () ->
       Eio_context.set_switch sw;
       f sw)

(* Two runtimes on two distinct providers, so the fan-out has two
   representatives (one metadata GET per provider). The record literals mirror
   the fixtures in test_runtime_provider_auth_headers.ml. *)

let fanout_url_a = "https://probe-a.proxy.runpod.net/v1"
let fanout_url_b = "https://probe-b.proxy.runpod.net/v1"
let fanout_models_url_a = fanout_url_a ^ "/models"
let fanout_models_url_b = fanout_url_b ^ "/models"

let fanout_provider ~id ~url =
  { Runtime_schema.id
  ; enabled = true
  ; display_name = id
  ; protocol = "openai-compatible-http"
  ; api_format = Chat_completions_api
  ; request_path = None
  ; wire_kind = None
  ; catalog_provider = None
  ; max_context = None
  ; transport = Http url
  ; credentials = Some (Inline "probe-test-token")
  ; account_home = None
  ; capabilities = None
  ; healthcheck = None
  ; headers = None
  ; connect_timeout_s = None
  ; exact_body_timeout_s = None
  ; admission_account = None
  ; shared_dispatch = None
  ; admission_priority_run_limit = None
  ; max_concurrent = None
  ; acp = None
  ; usage_read = None
  ; store = None
  ; truncation = None
  ; explicit_context_cache_ttl_s = None
  }

let fanout_model =
  { Runtime_schema.id = "qwen"
  ; table_id = "qwen"
  ; api_name = "qwen"
  ; tools_support = true
  ; max_context = Some 160000
  ; thinking_support = Some true
  ; preserve_thinking = Some false
  ; streaming = true
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; thinking_control = As_supported
  ; reasoning_effort = None
  ; explicit_context_cache_ttl_s = None
  ; capabilities = None
  ; context_rollover_threshold = None
  ; tail_window_messages = None
  ; compaction_keep_ratio = None
  ; agent_compaction_threshold = None
  }

let fanout_binding ~provider_id ~is_default =
  { Runtime_schema.provider_id
  ; model_id = "qwen"
  ; table_key = Some "qwen"
  ; enabled = true
  ; is_default
  ; wizard_default = false
  ; antigravity_quota_pool = None
  ; max_context = None
  ; max_concurrent = None
  ; disable_parallel_tool_use = false
  ; cache_retention = None
  ; provider_only = []
  ; provider_ignore = []
  ; max_tokens = None
  ; price_input = None
  ; price_output = None
  ; keep_alive = None
  ; num_ctx = None
  ; repeat_penalty = None
  ; repeat_last_n = None
  ; return_progress = None
  ; effort = None
  ; spec = None
  }

let fanout_runtimes () =
  let binding_a = fanout_binding ~provider_id:"probe_a" ~is_default:true in
  let binding_b = fanout_binding ~provider_id:"probe_b" ~is_default:false in
  let config =
    { Runtime_schema.providers =
        [ fanout_provider ~id:"probe_a" ~url:fanout_url_a
        ; fanout_provider ~id:"probe_b" ~url:fanout_url_b
        ]
    ; models = [ fanout_model ]
    ; bindings = [ binding_a; binding_b ]
    ; default_runtime_id = None
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []
    ; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  let materialize binding =
    match Runtime_instance.of_binding config binding with
    | Ok runtime -> runtime
    | Error reason ->
      failf "expected fan-out runtime to materialize: %s"
        (Runtime_config_error.string_of_drop_reason reason)
  in
  [ materialize binding_a; materialize binding_b ]

let with_provider_http_get hook f =
  Server_dashboard_http_runtime_info.set_dashboard_runtime_provider_http_get_for_tests
    hook;
  Fun.protect
    ~finally:(fun () ->
      Server_dashboard_http_runtime_info.clear_dashboard_runtime_provider_http_get_for_tests ())
    f

let models_ok_response =
  Ok (200, [ "content-type", "application/json" ], {|{"data":[]}|})

let index_of item items =
  let rec go i = function
    | [] -> None
    | x :: rest -> if String.equal x item then Some i else go (i + 1) rest
  in
  go 0 items

(* Fan-out concurrency: under a server switch the providers are probed
   concurrently, and rows still come back in input order.

   Provider A's GET yields mid-request. With the concurrent fan-out, B's GET
   starts while A is suspended, so "b-start" is recorded before "a-end". If the
   [Some _sw] branch collapses back to a sequential [List.map], the trace
   becomes a-start, a-end, b-start, b-end and this fails: one slow or dead
   provider would again serialize every probe behind it (latency = sum of
   probes instead of max). Row order and the summary guard the order
   preservation the counts / errors projection relies on. *)
let test_switch_fanout_runs_providers_concurrently_in_order () =
  let runtimes = fanout_runtimes () in
  let trace = ref [] in
  let record event = trace := event :: !trace in
  let json =
    with_server_switch @@ fun _sw ->
    with_provider_http_get
      (fun ~url ~headers:_ ~timeout_sec:_ ->
         if String.equal url fanout_models_url_a
         then (
           record "a-start";
           Eio.Fiber.yield ();
           record "a-end")
         else if String.equal url fanout_models_url_b
         then (
           record "b-start";
           record "b-end")
         else record ("unexpected:" ^ url);
         models_ok_response)
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           runtimes)
  in
  let trace = List.rev !trace in
  let trace_text = String.concat "," trace in
  check int ("two events per provider GET: " ^ trace_text) 4 (List.length trace);
  (match index_of "b-start" trace, index_of "a-end" trace with
   | Some b_start, Some a_end ->
     check bool ("B probed while A was suspended: " ^ trace_text) true
       (b_start < a_end)
   | _ -> failf "missing probe events: %s" trace_text);
  let providers = Yojson.Safe.Util.(member "providers" json |> to_list) in
  check (list string) "rows keep input order"
    (List.map (fun (rt : Runtime_instance.t) -> rt.id) runtimes)
    (List.map
       (fun row -> Yojson.Safe.Util.(member "runtime_id" row |> to_string))
       providers);
  check int "both providers reachable" 2
    Yojson.Safe.Util.(member "summary" json |> member "reachable" |> to_int);
  check bool "probe_ok" true Yojson.Safe.Util.(member "probe_ok" json |> to_bool)

(* Fan-out isolation (the M1 fix): a non-Cancel exception from one provider
   probe must surface at the fan-out call site and must NOT fail the server
   root switch.

   The regressed shape forked each probe with [Eio.Fiber.fork ~sw] onto the
   root switch: the raise called [Switch.fail sw], which cancelled every other
   fiber on the server switch and left the caller's await cancelled or hung.
   A sentinel fiber here stands in for a sibling server background fiber. With
   the fix ([Eio.Fiber.List.map] on its own internal switch) the [Failure] is
   re-raised to the caller, the root switch carries no error, and the sentinel
   finishes once released. With the regression the call site sees [Cancelled]
   instead of the [Failure], [Switch.get_error] is [Some _], and the sentinel
   is cancelled. *)
let test_switch_fanout_raise_does_not_fail_root_switch () =
  let runtimes = fanout_runtimes () in
  let sentinel_finished = ref false in
  let outcome, root_switch_error =
    with_server_switch @@ fun sw ->
    let released, release = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.await released;
      sentinel_finished := true);
    let outcome =
      with_provider_http_get
        (fun ~url ~headers:_ ~timeout_sec:_ ->
           if String.equal url fanout_models_url_a
           then failwith "probe-hook-boom"
           else models_ok_response)
        (fun () ->
           match
             Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
               runtimes
           with
           | _ -> "returned"
           | exception Failure message -> "failure:" ^ message
           | exception exn -> "other:" ^ Printexc.to_string exn)
    in
    Eio.Promise.resolve release ();
    Eio.Fiber.yield ();
    outcome, Eio.Switch.get_error sw
  in
  check string "raise surfaces at the call site" "failure:probe-hook-boom"
    outcome;
  check (option string) "root switch not failed" None
    (Option.map Printexc.to_string root_switch_error);
  check bool "sibling fiber on the root switch not cancelled" true
    !sentinel_finished

(* Pool jobs whose name ends with [suffix], over every lane. Work run in place
   is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]

(* A provider answers with its whole model list, and the probe keeps only its
   length. The list is parsed on the pool, once per provider. *)
let test_model_lists_are_counted_on_the_pool () =
  let runtimes = fanout_runtimes () in
  let counts, jobs =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let saved = Eio_context.snapshot_state () in
    let previous_pool = Domain_pool_ref.get () in
    Fun.protect
      ~finally:(fun () ->
        Eio_context.restore_state saved;
        match previous_pool with
        | None -> Domain_pool_ref.clear_for_tests ()
        | Some pool -> Domain_pool_ref.set pool)
    @@ fun () ->
    Eio_context.set_switch sw;
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    let before = pool_jobs_named "dashboard_runtime_model_count_of_body" in
    let json =
      with_provider_http_get
        (fun ~url ~headers:_ ~timeout_sec:_ ->
           Ok
             ( 200
             , [ "content-type", "application/json" ]
             , if String.equal url fanout_models_url_a
               then {|{"data":[{"id":"a"},{"id":"b"}]}|}
               else {|{"data":[{"id":"c"}]}|} ))
        (fun () ->
           Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
             runtimes)
    in
    ( Yojson.Safe.Util.(
        member "providers" json |> to_list
        |> List.map (fun row -> member "model_count" row |> to_int_option))
    , pool_jobs_named "dashboard_runtime_model_count_of_body" - before )
  in
  check (list (option int)) "each provider's models are counted" [ Some 2; Some 1 ] counts;
  check int "one pool job per provider" 2 jobs

let () =
  run "dashboard_runtime_probe_nonblocking"
    [ ( "non-blocking",
        [ test_case "cold start returns warming_up, no probe" `Quick
            test_cold_start_returns_warming_up_without_probe
        ; test_case "force=1 stale serves served_stale, no probe" `Quick
            test_force_with_stale_cache_serves_stale_without_probe
        ; test_case "force=1 recent serves recent hit, no probe" `Quick
            test_force_within_recent_window_serves_recent
        ; test_case "fresh hit serves fresh, no probe" `Quick
            test_fresh_hit_serves_fresh_without_probe
        ] )
    ; ( "failure visibility",
        [ test_case "failure envelope carries unreachable status" `Quick
            test_failure_envelope_carries_unreachable_status
        ] )
    ; ( "server switch",
        [ test_case "fan-out probes providers concurrently, rows in order" `Quick
            test_switch_fanout_runs_providers_concurrently_in_order
        ; test_case "fan-out raise does not fail the root switch" `Quick
            test_switch_fanout_raise_does_not_fail_root_switch
        ; test_case "model lists are counted on the pool" `Quick
            test_model_lists_are_counted_on_the_pool
        ] )
    ]
