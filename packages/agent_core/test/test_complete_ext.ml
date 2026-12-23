(** Extended coverage tests for the one-shot Complete public API. *)

open Alcotest
open Llm_provider


let make_config
      ?(kind = Provider_config.OpenAI_compat)
      ?(model_id = "coverage-model")
      ?(base_url = "http://127.0.0.1:8080")
      ?(headers = [])
      ?(request_path = "/v1/chat/completions")
      ?api_key
      ?min_p
      ?top_p
      ?top_k
      ()
  =
  Provider_config.make
    ~kind
    ~model_id
    ~base_url
    ~headers
    ~request_path
    ?api_key
    ?min_p
    ?top_p
    ?top_k
    ()
;;

let make_usage ?(input_tokens = 11) ?(output_tokens = 7) () : Types.api_usage =
  { input_tokens
  ; output_tokens
  ; cache_creation_input_tokens = 0
  ; cache_read_input_tokens = 0
  ; cost_usd = None
  }
;;

let make_response
      ?(model = "")
      ?(stop_reason = Types.EndTurn)
      ?(content = [ Types.Text "ok" ])
      ?usage
      ()
  =
  { Types.id = "resp-complete-ext"; model; unreadable_tool_uses = []; stop_reason; content; usage; telemetry = None }
;;

type metric_probe =
  { mutable cache_hits : int
  ; mutable cache_misses : int
  ; mutable starts : int
  ; mutable ends : int
  ; mutable errors : string list
  ; mutable statuses : int list
  ; mutable token_usage : (int option * int option) list
  ; mutable tool_calls : int list
  ; mutable streaming_first_chunks : float list
  }

let metric_probe () =
  { cache_hits = 0
  ; cache_misses = 0
  ; starts = 0
  ; ends = 0
  ; errors = []
  ; statuses = []
  ; token_usage = []
  ; tool_calls = []
  ; streaming_first_chunks = []
  }
;;

let metrics_of_probe probe =
  { Metrics.noop with
    on_cache_hit = (fun ~model_id:_ -> probe.cache_hits <- probe.cache_hits + 1)
  ; on_cache_miss = (fun ~model_id:_ -> probe.cache_misses <- probe.cache_misses + 1)
  ; on_request_start = (fun ~provider:_ ~model_id:_ -> probe.starts <- probe.starts + 1)
  ; on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> probe.ends <- probe.ends + 1)
  ; on_error =
      (fun ~provider:_ ~model_id:_ ~message ~reason:_ ->
        probe.errors <- message :: probe.errors)
  ; on_http_status =
      (fun ~provider:_ ~model_id:_ ~status -> probe.statuses <- status :: probe.statuses)
  ; on_token_usage =
      (fun { input_tokens; output_tokens; _ } ->
        probe.token_usage <- (input_tokens, output_tokens) :: probe.token_usage)
  ; on_tool_calls =
      (fun ~provider:_ ~model_id:_ ~count ->
        probe.tool_calls <- count :: probe.tool_calls)
  ; on_streaming_first_chunk =
      (fun ~provider:_ ~model_id:_ ~ttfrc_ms ->
        probe.streaming_first_chunks <- ttfrc_ms :: probe.streaming_first_chunks)
  }
;;

let transport_of_sync sync_response =
  Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _request -> sync_response ())
  ; complete_stream =
      (fun ?on_telemetry:_ ~on_event:_ _request ->
        match sync_response () with
        | { response = Ok resp; _ } -> Ok resp
        | { response = Error err; _ } -> Error err)
  })
;;

let string_of_http_error = function
  | Http_client.HttpError { code; body; _ } ->
    Printf.sprintf "HTTP %d: %s" code (Http_client.refusal_body_text body)
  | NetworkError { message; _ } -> message
  | Connect_failed { message; _ } -> message
  | TimeoutError { message; _ } -> message
  | AcceptRejected { reason } -> reason
  | ProviderTerminal { message; _ } -> message
  | ProviderFailure { kind; message } ->
    Http_client.provider_failure_to_string ~kind ~message
;;

let check_typed_empty_completion expected = function
  | Error
      (Http_client.ProviderFailure
         { kind = Http_client.Empty_completion { stop_reason }; _ }) ->
    check bool "typed stop reason" true (stop_reason = expected)
  | Ok _ -> fail "expected empty completion error, got Ok"
  | Error err ->
    failf "expected typed empty completion, got %s" (string_of_http_error err)
;;

let check_content_free_terminal expected = function
  | Ok (response : Types.api_response) ->
    check bool "typed terminal reason" true (response.stop_reason = expected);
    check int "no answer content invented" 0 (List.length response.content)
  | Error err ->
    failf "terminal state erased by completion boundary: %s" (string_of_http_error err)
;;

let empty_failure_stops =
  Types.[ EndTurn; StopSequence; StopToolUse; ContextWindowExceeded
        ; PauseTurn; Compaction; UnmatchedToolCalls; Unknown "provider_terminal" ]
;;

let content_free_terminal_stops =
  Types.[ Refusal; MaxTokens; ContentFilter; RepetitionTruncation ]
;;

(* ── Provider defaults / public helpers ───────────────── *)

let test_gemini_url_variants () =
  let keyed =
    make_config
      ~kind:Provider_config.Gemini
      ~model_id:"gemini-3-flash"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~api_key:"secret"
      ()
  in
  check
    string
    "sync keyed"
    "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash:generateContent"
    (Complete_sampling.gemini_url ~config:keyed ~stream:false);
  check
    string
    "stream keyed"
    "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash:streamGenerateContent?alt=sse"
    (Complete_sampling.gemini_url ~config:keyed ~stream:true);
  let no_key =
    make_config
      ~kind:Provider_config.Gemini
      ~model_id:"gemini-3-flash"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ()
  in
  check
    string
    "stream no key"
    "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash:streamGenerateContent?alt=sse"
    (Complete_sampling.gemini_url ~config:no_key ~stream:true)
;;

(* ── complete wrapper paths ───────────────────────────── *)

let test_cache_hit_clears_latency_telemetry () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let telemetry =
    { Types.default_inference_telemetry with
      request_latency_ms = Some 4242
    ; ttfrc_ms = Some 1.5
    ; prefill_ms = Some 2.5
    ; reasoning_tokens = Some 3
    ; reported_gateway_spend =
        Some
          { Types.billing_source = Some "go-plus"
          ; list_cost_usd = Some 3.03e-05
          ; allowance_usd = Some 3.636e-05
          }
    }
  in
  let stored =
    { (make_response ~content:[ Types.Text "cached" ] ()) with
      Types.telemetry = Some telemetry
    }
  in
  let cache : Cache.t =
    { get = (fun ~key:_ -> Some (Cache.response_to_json stored))
    ; set = (fun ~key:_ ~ttl_sec:_ _ -> ())
    }
  in
  (* No injected transport: an injected transport bypasses the cache, and a
     hit must never reach the network. *)
  let config = make_config ~model_id:"cache-hit-test" () in
  let messages = [ Types.user_msg "hello" ] in
  match (Complete.complete ~sw ~net:(Eio.Stdenv.net env) ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result with
  | Error err -> failf "unexpected complete error: %s" (string_of_http_error err)
  | Ok resp ->
    (match resp.telemetry with
     | None -> fail "expected telemetry on a cache hit"
     | Some t ->
       check (option int) "hit clears request latency" None t.request_latency_ms;
       check (option (float 0.)) "hit clears ttfrc" None t.ttfrc_ms;
       check (option (float 0.)) "hit clears prefill" None t.prefill_ms;
       check
         bool
         "hit does not replay the original request's gateway spend"
         true
         (Option.is_none t.reported_gateway_spend);
       check (option int) "hit keeps non-latency telemetry" (Some 3) t.reasoning_tokens)

let test_complete_transport_bypasses_cache_with_metrics_and_trace_headers () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let probe = metric_probe () in
  let metrics = metrics_of_probe probe in
  let cache : Cache.t =
    { get = (fun ~key:_ -> fail "opaque transport must not read HTTP response cache")
    ; set = (fun ~key:_ ~ttl_sec:_ _ -> fail "opaque transport must not write HTTP response cache")
    } in
  let calls = ref 0 in
  let config =
    make_config
      ~headers:[ "traceparent", "old"; "x-base", "base" ]
      ~model_id:"openai-test"
      ()
  in
  let content =
    [ Types.Text "done"
    ; Types.ToolUse { id = "tool-1"; name = "lookup"; input = `Assoc [] }
    ]
  in
  let response = make_response ~content ~usage:(make_usage ()) () in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
        (fun request ->
          incr calls;
          check
            bool
            "traceparent replaced"
            true
            (List.mem ("traceparent", "new") request.config.headers);
          check
            bool
            "tracestate appended"
            true
            (List.mem ("tracestate", "state") request.config.headers);
          check
            bool
            "base header preserved"
            true
            (List.mem ("x-base", "base") request.config.headers);
          { Llm_transport.response = Ok response; latency_ms = Some 42 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok response)
    })
  in
  let messages = [ Types.user_msg "hello" ] in
  let first =
    (Complete.complete
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~transport
      ~config
      ~messages
      ~trace_context:[ "traceparent", "new"; "tracestate", "state" ]
      ~cache
      ~metrics
      ()).Llm_provider.Completion_outcome.result
  in
  (match first with
   | Ok resp ->
     check string "model patched" "openai-test" resp.model;
     (match resp.telemetry with
      | Some t ->
        check (option int) "latency patched" (Some 42) t.request_latency_ms;
        check (option string) "canonical model" (Some "openai-test") t.canonical_model_id
      | None -> fail "expected telemetry")
   | Error err -> failf "unexpected complete error: %s" (string_of_http_error err));
  let second =
    (Complete.complete
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~transport
      ~config
      ~messages
      ~trace_context:[ "traceparent", "new"; "tracestate", "state" ]
      ~cache
      ~metrics
      ()).Llm_provider.Completion_outcome.result
  in
  (match second with
   | Ok resp -> check string "fresh transport text" "done" (Types.text_of_response resp)
   | Error err -> failf "unexpected transport error: %s" (string_of_http_error err));
  check int "transport called twice" 2 !calls;
  check int "no cache miss" 0 probe.cache_misses;
  check int "no cache hit" 0 probe.cache_hits;
  check int "request start twice" 2 probe.starts;
  check int "request end twice" 2 probe.ends;
  check (list int) "custom result has no observed HTTP status" [] (List.rev probe.statuses);
  check (list (pair (option int) (option int))) "usage" [ Some 11, Some 7; Some 11, Some 7 ] (List.rev probe.token_usage);
  check (list int) "tool calls" [ 1; 1 ] (List.rev probe.tool_calls)
;;

let test_opaque_transport_cache_bypass_does_not_require_http_serialization () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let config =
    { (make_config ~kind:Anthropic ~model_id:"opaque-only-model"
         ~base_url:"opaque://native" ()) with
      model_capabilities_override =
        Some { Capabilities.anthropic_capabilities with max_output_tokens = None } } in
  let messages = [ Types.user_msg "hello" ] in
  check bool "fixture has no valid built-in HTTP body" true
    (Result.is_error (Complete.inspect_serialized_request ~stream:false ~config ~messages ()));
  let cache : Cache.t =
    { get = (fun ~key:_ -> fail "opaque request must not read response cache")
    ; set = (fun ~key:_ ~ttl_sec:_ _ -> fail "opaque request must not write response cache")
    } in
  let calls = ref 0 in
  let transport = transport_of_sync (fun () ->
    incr calls;
    { Llm_transport.response = Ok (make_response ()); latency_ms = None }) in
  for _ = 1 to 2 do
    match (Complete.complete ~sw ~net:(Eio.Stdenv.net env) ~transport ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result with
    | Ok _ -> ()
    | Error err -> failf "opaque request was rejected: %s" (string_of_http_error err)
  done;
  check int "opaque request always reaches its transport" 2 !calls
;;

let test_complete_injected_transport_rejects_typed_empty () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config = make_config ~model_id:"injected-sync-empty" () in
  List.iter
    (fun stop_reason ->
       let response = make_response ~stop_reason ~content:[] () in
       let transport =
         transport_of_sync (fun () ->
           { Llm_transport.response = Ok response; latency_ms = Some 1 })
       in
       (Complete.complete
         ~sw
         ~net:(Eio.Stdenv.net env)
         ~transport
         ~config
         ~messages:[ Types.user_msg "hello" ]
         ()).Llm_provider.Completion_outcome.result
       |> check_typed_empty_completion stop_reason)
    empty_failure_stops
;;

let test_complete_stream_injected_transport_rejects_typed_empty () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config = make_config ~model_id:"injected-stream-empty" () in
  List.iter
    (fun stop_reason ->
       let probe = metric_probe () in
       let response = make_response ~stop_reason ~content:[] () in
       let transport =
         transport_of_sync (fun () ->
           { Llm_transport.response = Ok response; latency_ms = Some 1 })
       in
       (Complete.complete_stream
         ~sw
         ~net:(Eio.Stdenv.net env)
         ~transport
         ~config
         ~messages:[ Types.user_msg "hello" ]
         ~metrics:(metrics_of_probe probe)
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
       |> check_typed_empty_completion stop_reason;
       check int "started" 1 probe.starts;
       check int "no success" 0 probe.ends;
       check int "one rejection" 1 (List.length probe.errors))
    empty_failure_stops
;;

let test_complete_stream_reports_token_usage () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let usage =
    { Types.input_tokens = 11
    ; output_tokens = 5
    ; cache_creation_input_tokens = 0
    ; cache_read_input_tokens = 0
    ; cost_usd = None
    }
  in
  let transport =
    transport_of_sync (fun () ->
      { Llm_transport.response = Ok (make_response ~usage ()); latency_ms = Some 1 })
  in
  let probe = metric_probe () in
  (match
     (Complete.complete_stream
        ~sw
        ~net:(Eio.Stdenv.net env)
        ~transport
        ~config:(make_config ~model_id:"stream-usage" ())
        ~messages:[ Types.user_msg "hello" ]
        ~on_event:(fun _ -> ())
        ~metrics:(metrics_of_probe probe)
        ()).Llm_provider.Completion_outcome.result
   with
   | Ok _ -> ()
   | Error err -> failf "stream failed: %s" (string_of_http_error err));
  check int "one streaming start" 1 probe.starts;
  check int "one streaming completion" 1 probe.ends;
  check (list string) "no streaming error" [] probe.errors;
  check (list (pair (option int) (option int))) "streamed token usage" [ Some 11, Some 5 ] probe.token_usage
;;

(* One call, no text, arguments not one JSON object: content is empty, but the
   model did answer. Rejecting it as an empty completion would end the turn
   before the pipeline can tell the model which call it has to send again. *)
let test_complete_keeps_a_response_whose_only_call_is_unreadable () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let unreadable : Types.unreadable_tool_use =
    { tool_use_id = "call_bad"
    ; tool_name = "Read"
    ; tool_use_ordinal = 0
    ; arguments = "[]"
    ; arguments_problem = Tool_call_input.Not_object
    ; arguments_assembly = None
    }
  in
  let response =
    { (make_response ~stop_reason:Types.StopToolUse ~content:[] ()) with
      unreadable_tool_uses = [ unreadable ]
    }
  in
  let transport =
    transport_of_sync (fun () ->
      { Llm_transport.response = Ok response; latency_ms = Some 1 })
  in
  let check_kept label = function
    | Ok (kept : Types.api_response) ->
      check
        (list string)
        (label ^ " keeps the unreadable call")
        [ "call_bad" ]
        (List.map
           (fun (call : Types.unreadable_tool_use) -> call.tool_use_id)
           kept.unreadable_tool_uses)
    | Error err ->
      failf "%s rejected a response that made one call: %s" label (string_of_http_error err)
  in
  let config = make_config ~model_id:"injected-unreadable-only" () in
  (Complete.complete
     ~sw
     ~net:(Eio.Stdenv.net env)
     ~transport
     ~config
     ~messages:[ Types.user_msg "hello" ]
     ()).Llm_provider.Completion_outcome.result
  |> check_kept "sync";
  (Complete.complete_stream
     ~sw
     ~net:(Eio.Stdenv.net env)
     ~transport
     ~config
     ~messages:[ Types.user_msg "hello" ]
     ~on_event:(fun _ -> ())
     ()).Llm_provider.Completion_outcome.result
  |> check_kept "stream"
;;

let test_complete_injected_terminal_outcomes () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  List.iter
    (fun stop_reason ->
       let response = make_response ~stop_reason ~content:[] () in
       let transport = transport_of_sync (fun () ->
         { Llm_transport.response = Ok response; latency_ms = Some 1 }) in
       (Complete.complete ~sw ~net:(Eio.Stdenv.net env) ~transport
         ~config:(make_config ()) ~messages:[ Types.user_msg "hello" ] ()).Llm_provider.Completion_outcome.result
       |> check_content_free_terminal stop_reason)
    content_free_terminal_stops
;;

let test_complete_stream_injected_terminal_outcomes () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  List.iter
    (fun stop_reason ->
       let response = make_response ~stop_reason ~content:[] () in
       let transport = transport_of_sync (fun () ->
         { Llm_transport.response = Ok response; latency_ms = Some 1 }) in
       (Complete.complete_stream ~sw ~net:(Eio.Stdenv.net env) ~transport
         ~config:(make_config ()) ~messages:[ Types.user_msg "hello" ]
         ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
       |> check_content_free_terminal stop_reason)
    content_free_terminal_stops
;;

let test_complete_cached_empty_fails_before_transport () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let response = make_response ~stop_reason:Types.EndTurn ~content:[] () in
  let cached_json = Cache.response_to_json response in
  let cache : Cache.t =
    { get = (fun ~key:_ -> Some cached_json); set = (fun ~key:_ ~ttl_sec:_ _ -> ()) }
  in
  let observations = ref 0 in
  let result =
    (Complete.complete
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~config:(make_config ~model_id:"cached-empty" ())
      ~messages:[ Types.user_msg "hello" ]
      ~cache
      ~request_wire_observer:(fun _ -> incr observations; Ok ())
      ()).Llm_provider.Completion_outcome.result
  in
  check int "cache hit does not emit dispatch observation" 0 !observations;
  check_typed_empty_completion Types.EndTurn result
;;

let test_complete_cached_terminal_outcomes () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  List.iter
    (fun stop_reason ->
       let response = make_response ~stop_reason ~content:[] () in
       let cached_json = Cache.response_to_json response in
       let cache : Cache.t =
         { get = (fun ~key:_ -> Some cached_json)
         ; set = (fun ~key:_ ~ttl_sec:_ _ -> fail "cache hit must not be stored again") }
       in
       let observations = ref 0 in
       (Complete.complete ~sw ~net:(Eio.Stdenv.net env)
         ~config:(make_config ()) ~messages:[ Types.user_msg "hello" ] ~cache
         ~request_wire_observer:(fun _ -> incr observations; Ok ()) ()).Llm_provider.Completion_outcome.result
       |> check_content_free_terminal stop_reason;
       check int "cached terminal has no dispatch observation" 0 !observations)
    content_free_terminal_stops
;;

let test_shared_model_provider_outcomes ~stream () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let started = ref [] and errors = ref [] and latencies = ref [] and tokens = ref [] in
  let metrics : Metrics.t =
    { Metrics.noop with
      on_request_start =
        (fun ~provider ~model_id -> started := ((provider, model_id), 1) :: !started)
    ; on_error =
        (fun ~provider ~model_id ~message:_ ~reason:_ ->
          errors := ((provider, model_id), 1) :: !errors)
    ; on_request_end =
        (fun ~provider ~model_id ~latency_ms ->
          Option.iter
            (fun ms -> latencies := ((provider, model_id), ms) :: !latencies)
            latency_ms)
    ; on_token_usage =
        (fun (usage : Metrics.token_usage) ->
          Option.iter
            (fun n -> tokens := ((usage.provider, usage.model_id), n) :: !tokens)
            usage.output_tokens)
    }
  in
  let model_id = "shared" in
  let complete kind response =
    let config = make_config ~kind ~model_id () in
    let transport = transport_of_sync (fun () ->
      { Llm_transport.response; latency_ms = Some 7 }) in
    let net = Eio.Stdenv.net env in
    let messages = [ Types.user_msg "hello" ] in
    let outcome =
      if stream then
        Complete.complete_stream
          ~sw ~net ~transport ~config ~messages ~metrics ~on_event:ignore ()
      else Complete.complete ~sw ~net ~transport ~config ~messages ~metrics ()
    in
    let result = outcome.Completion_outcome.result in
    check bool "transport result" (Result.is_ok response) (Result.is_ok result);
    Provider_registry.provider_name_of_config config
  in
  let good = complete Provider_config.OpenAI_compat (Ok (make_response ~usage:(make_usage ()) ())) in
  let failed = complete Provider_config.Anthropic
      (Error (Http_client.HttpError
        { code = 429; body = Http_client.Received "busy"; retry_after_header = None })) in
  check int "one start per provider" 2 (List.length !started);
  let verify provider expected_errors latency expected_tokens =
    let readings rows =
      List.filter_map
        (fun ((reported_provider, reported_model), value) ->
           if String.equal reported_provider provider
              && String.equal reported_model model_id
           then Some value
           else None)
        rows
    in
    let total rows = List.fold_left ( + ) 0 (readings rows) in
    check int "one attempt" 1 (total !started);
    check int "errors" expected_errors (total !errors);
    if not stream then check int "successful latency" latency (total !latencies);
    if expected_errors > 0
    then check (list int) "no success sample" [] (readings !latencies);
    check int "tokens" expected_tokens (total !tokens)
  in
  verify good 0 7 7;
  verify failed 1 0 0
;;

let test_metric_delivery ~stream () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config = make_config () in
  let net = Eio.Stdenv.net env in
  let messages = [ Types.user_msg "hello" ] in
  let run metrics response =
    let transport = transport_of_sync (fun () -> { Llm_transport.response; latency_ms = Some 1 }) in
    if stream then
      Complete.complete_stream ~sw ~net ~transport ~config ~messages ~metrics ~on_event:ignore ()
    else Complete.complete ~sw ~net ~transport ~config ~messages ~metrics ()
  in
  let seen = ref [] in
  let reject event = seen := event :: !seen; failwith "export failed" in
  let metrics : Metrics.t =
    { Metrics.noop with
      on_request_start = (fun ~provider:_ ~model_id:_ -> reject "start")
    ; on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> reject "end")
    ; on_error = (fun ~provider:_ ~model_id:_ ~message:_ ~reason:_ -> reject "error")
    ; on_tool_calls = (fun ~provider:_ ~model_id:_ ~count:_ -> reject "tools")
    ; on_token_usage =
        (fun _ -> reject "tokens")
    }
  in
  let content =
    [ Types.ToolUse { id = "call"; name = "read"; input = `Assoc [] } ]
  in
  let ok = Ok (make_response ~content ~usage:(make_usage ()) ()) in
  let success = run metrics ok in
  check bool "response preserved" true (Result.is_ok success.result);
  check bool "provenance preserved" true
    (success.request_provenance = Completion_outcome.External_unobserved);
  let err = Http_client.HttpError
      { code = 429; body = Http_client.Received "busy"; retry_after_header = None } in
  let failure = run metrics (Error err) in
  check bool "typed provider failure preserved" true (failure.result = Error err);
  check (list string) "independent observations"
    [ "start"; "end"; "tools"; "tokens"; "start"; "error" ] (List.rev !seen);
  let cancelled = Eio.Cancel.Cancelled (Failure "observer stopped") in
  let cancelling =
    { Metrics.noop with
      on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> raise cancelled) }
  in
  check_raises "observer cancellation propagates" cancelled
    (fun () -> ignore (run cancelling ok))
;;

let test_stream_preflight_and_cancellation () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let probe = metric_probe () in
  let metrics = metrics_of_probe probe in
  let cancelled = Eio.Cancel.Cancelled (Failure "stream stopped") in
  let transport = transport_of_sync (fun () -> raise cancelled) in
  let call ?admission_timeout_s () =
    Complete.complete_stream
      ~sw ~net:(Eio.Stdenv.net env) ~transport ~metrics ~config:(make_config ())
      ~messages:[ Types.user_msg "hello" ] ~on_event:ignore ?admission_timeout_s ()
  in
  let invalid = call ~admission_timeout_s:(-1.) () in
  check bool "rejected before admission" true (Result.is_error invalid.result);
  check int "no preflight start" 0 probe.starts;
  check_raises "transport cancellation propagates" cancelled (fun () -> ignore (call ()));
  check int "one admitted call" 1 probe.starts;
  check int "no fabricated completion" 0 probe.ends;
  check (list string) "no provider error" [] probe.errors
;;

let test_complete_transport_failure_is_one_shot () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let probe = metric_probe () in
  let metrics = metrics_of_probe probe in
  let attempts = ref 0 in
  let config = make_config ~model_id:"openai-one-shot" () in
  let transport =
    transport_of_sync (fun () ->
      incr attempts;
      { Llm_transport.response =
          Error
            (Http_client.HttpError
               { code = 500; body = Http_client.Received "temporary"; retry_after_header = None })
      ; latency_ms = Some 3
      })
  in
  (match
     (Complete.complete
       ~sw
       ~net:(Eio.Stdenv.net env)
       ~transport
       ~config
       ~messages:[ Types.user_msg "hello" ]
       ~metrics
       ()).Llm_provider.Completion_outcome.result
   with
   | Error (Http_client.HttpError { code = 500; body = Http_client.Received "temporary"; _ }) -> ()
   | Error err -> failf "unexpected typed error: %s" (string_of_http_error err)
   | Ok _ -> fail "expected provider failure");
  check int "one provider attempt" 1 !attempts;
  check (list int) "typed failure has no observed HTTP status" [] (List.rev probe.statuses);
  check (list string) "error" [ "HTTP 500" ] (List.rev probe.errors)
;;

let test_complete_stream_transport_success_metrics_and_telemetry () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let probe = metric_probe () in
  let metrics = metrics_of_probe probe in
  let seen_events = ref [] in
  let seen_telemetry = ref [] in
  let seen_wire = ref [] in
  let wire_token = "Authorization: Bearer opaque-token" in
  let config =
    make_config ~model_id:"openai-stream" ~headers:[ "traceparent", "old-stream" ] ()
  in
  let response =
    make_response
      ~content:
        [ Types.Text "streamed"
        ; Types.ToolUse { id = "tool-stream"; name = "search"; input = `Assoc [] }
        ]
      ()
  in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
        (fun _request -> { Llm_transport.response = Ok response; latency_ms = Some 1 })
    ; complete_stream =
        (fun ?on_telemetry ~on_event request ->
          check
            bool
            "stream trace replaced"
            true
            (List.mem ("traceparent", "new-stream") request.config.headers);
          (match request.observe_wire_chunk with
           | None -> fail "injected transport lost the wire observer"
           | Some observe ->
             observe ~provider:"custom" ~model:request.config.model_id ~chunk:wire_token);
          let event = Types.Ping in
          on_event event;
          seen_events := event :: !seen_events;
          (match on_telemetry with
           | Some emit ->
             emit
               (Telemetry_event.Streaming_first_chunk
                  { provider = "openai"
                  ; model = request.config.model_id
                  ; ttfrc_ms = Some 1.5
                  ; requested_at = 0.0
                  })
           | None -> ());
          Ok response)
    })
  in
  (match
     (Complete.complete_stream
       ~sw
       ~net:(Eio.Stdenv.net env)
       ~transport
       ~capture_id:"custom-wire"
       ~wire_observer:(fun observation ->
         seen_wire := observation :: !seen_wire;
         Ok ())
       ~config
       ~messages:[ Types.user_msg "hello stream" ]
       ~trace_context:[ "traceparent", "new-stream" ]
       ~on_event:(fun _event -> ())
       ~on_telemetry:(fun event -> seen_telemetry := event :: !seen_telemetry)
       ~metrics
       ()).Llm_provider.Completion_outcome.result
   with
   | Ok resp ->
     check string "stream model patched" "openai-stream" resp.model;
     (match resp.telemetry with
      | Some t ->
        check bool "stream latency patched" true (Option.is_some t.request_latency_ms);
        check
          (option string)
          "stream canonical model"
          (Some "openai-stream")
          t.canonical_model_id
      | None -> fail "expected stream telemetry")
   | Error err -> failf "unexpected stream error: %s" (string_of_http_error err));
  check int "event observed" 1 (List.length !seen_events);
  check int "telemetry observed" 1 (List.length !seen_telemetry);
  (match !seen_wire with
   | [ (observation : Wire_observer.observation) ] ->
     check
       (option string)
       "wire observation id"
       (Some "custom-wire")
       observation.capture_id;
     check string "wire provider" "custom" observation.provider;
     check string "wire model" "openai-stream" observation.model;
     check
       string
       "wire redacted"
       "Authorization: Bearer [REDACTED]"
       observation.redacted_chunk
   | _ -> fail "expected one redacted wire observation");
  check (list int) "stream tool calls" [ 1 ] (List.rev probe.tool_calls);
  check
    (list (float 0.001))
    "first chunk metric"
    [ 1.5 ]
    (List.rev probe.streaming_first_chunks)
;;

let test_custom_stream_interval_observer () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let response = make_response () in
  let config = make_config () in
  let transport =
    Llm_transport.custom
      { complete_sync = (fun _ -> fail "unexpected sync call")
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ request ->
          (match request.stream_metrics with
           | Standalone_metrics -> fail "lost caller metrics"
           | Caller_observes_stream observe ->
             observe
               ~provider:(Provider_registry.provider_name_of_config request.config)
               ~model_id:request.config.model_id ~chunk_index:1 ~inter_chunk_ms:3.);
          Ok response)
      }
  in
  let samples = ref [] in
  let probe = metric_probe () in
  let run error =
    let metrics : Metrics.t =
      { (metrics_of_probe probe) with
        on_streaming_chunk = (fun ~provider:_ ~model_id:_ ~chunk_index ~inter_chunk_ms ->
          samples := (chunk_index, inter_chunk_ms) :: !samples;
          raise error) }
    in
    Complete.complete_stream ~sw ~net:env#net ~config ~transport ~metrics
      ~messages:[ Types.user_msg "hello" ] ~on_event:ignore ()
  in
  let outcome = run (Failure "exporter offline") in
  check bool "observer cannot replace response" true (Result.is_ok outcome.result);
  check (list (pair int (float 0.))) "one interval" [ 1, 3. ] !samples;
  check int "completion reported" 1 probe.ends;
  let cancelled = Eio.Cancel.Cancelled (Failure "observer stopped") in
  check_raises "interval cancellation propagates" cancelled (fun () -> ignore (run cancelled));
  check int "no completion on cancellation" 1 probe.ends;
  check (list string) "no provider error on cancellation" [] probe.errors
;;

let test_custom_stream_wire_rejection_is_typed_nonfatal () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let response = make_response ~content:[ Types.Text "preserved" ] () in
  let token = "Authorization: Bearer opaque-token" in
  let observations = ref [] in
  let telemetry = ref [] in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
        (fun _ -> { Llm_transport.response = Ok response; latency_ms = None })
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ request ->
          (match request.observe_wire_chunk with
           | None -> fail "custom transport did not receive AGENT_CORE wire sink"
           | Some observe ->
             observe ~provider:"custom" ~model:request.config.model_id ~chunk:token);
          Ok response)
    })
  in
  let result =
    (Complete.complete_stream
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~transport
      ~capture_id:"custom-rejected"
      ~wire_observer:(fun observation ->
        observations := observation :: !observations;
        Error Wire_observer.{ reason = "caller queue unavailable" })
      ~config:(make_config ~model_id:"custom-model" ())
      ~messages:[ Types.user_msg "hello" ]
      ~on_event:(fun _ -> ())
      ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
      ()).Llm_provider.Completion_outcome.result
  in
  (match result with
   | Ok response ->
     check string "provider response" "preserved" (Types.text_of_response response)
   | Error err ->
     failf "wire rejection changed provider result: %s" (string_of_http_error err));
  (match !observations with
   | [ observation ] ->
     check
       string
       "redacted custom chunk"
       "Authorization: Bearer [REDACTED]"
       observation.redacted_chunk
   | _ -> fail "expected one custom transport observation");
  match !telemetry with
  | [ Telemetry_event.Wire_observer_failure
        { capture_id = Some "custom-rejected"
        ; provider = "custom"
        ; model = "custom-model"
        ; cause = Observer_rejected { reason = "caller queue unavailable" }
        }
    ] -> ()
  | _ -> fail "expected one exact typed custom-transport rejection"
;;

let test_custom_stream_wire_observer_and_telemetry_exceptions_are_nonfatal () =
  let diagnostics = ref [] in
  Diag.with_sink
    (fun _level ~ctx message -> diagnostics := (ctx, message) :: !diagnostics)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Eio.Switch.run
       @@ fun sw ->
       let response = make_response ~content:[ Types.Text "preserved" ] () in
       let transport =
         Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
             (fun _ -> { Llm_transport.response = Ok response; latency_ms = None })
         ; complete_stream =
             (fun ?on_telemetry:_ ~on_event:_ request ->
               (match request.observe_wire_chunk with
                | None -> fail "custom transport did not receive AGENT_CORE wire sink"
                | Some observe ->
                  observe
                    ~provider:"custom"
                    ~model:request.config.model_id
                    ~chunk:"raw chunk");
               Ok response)
         })
       in
       let result =
         (Complete.complete_stream
           ~sw
           ~net:(Eio.Stdenv.net env)
           ~transport
           ~wire_observer:(fun _ -> failwith "observer unavailable")
           ~config:(make_config ~model_id:"custom-model" ())
           ~messages:[ Types.user_msg "hello" ]
           ~on_event:(fun _ -> ())
           ~on_telemetry:(function
             | Telemetry_event.Wire_observer_failure _ -> failwith "telemetry unavailable"
             | _ -> ())
           ()).Llm_provider.Completion_outcome.result
       in
       (match result with
        | Ok response ->
          check string "provider response" "preserved" (Types.text_of_response response)
        | Error err ->
          failf
            "observer diagnostics changed provider result: %s"
            (string_of_http_error err));
       check
         bool
         "both callback failures reach diagnostics"
         true
         (List.exists
            (fun (ctx, message) ->
               String.equal ctx "wire_observer"
               && Agent_core_strings.contains_substring ~needle:"telemetry unavailable" ~haystack:message
               && Agent_core_strings.contains_substring ~needle:"observer unavailable" ~haystack:message)
            !diagnostics))
;;

let test_listener_and_diagnostic_failure () =
  let failures = Diag.delivery_failure_count () in
  let delivered = ref [] in
  let observe (event : Types.sse_event) =
    delivered := event :: !delivered;
    if event = Connected then failwith "listener failed"
  in
  let emit = Complete_stream.emit_stream_event observe in
  Diag.with_sink (fun _ ~ctx:_ _ -> failwith "sink failed")
    (fun () -> emit Connected; emit MessageStop);
  check bool "later frames still arrive" true (!delivered = [ MessageStop; Connected ]);
  check int "one lost diagnostic" (failures + 1) (Diag.delivery_failure_count ());
  let cancelled = Eio.Cancel.Cancelled (Failure "closing stream") in
  check_raises "sink cancellation propagates" cancelled
    (fun () -> Diag.with_sink (fun _ ~ctx:_ _ -> raise cancelled) (fun () -> emit Connected));
  check int "cancellation is not a delivery failure" (failures + 1)
    (Diag.delivery_failure_count ())
;;

let () =
  run
    "complete_ext"
    [ "helpers", [ test_case "gemini URL variants" `Quick test_gemini_url_variants ]
    ; ( "complete"
      , [ test_case "cache hit clears latency telemetry" `Quick
            test_cache_hit_clears_latency_telemetry
        ; test_case
            "transport bypasses response cache with metrics and trace headers"
            `Quick
            test_complete_transport_bypasses_cache_with_metrics_and_trace_headers
        ; test_case
            "opaque cache bypass does not require HTTP serialization"
            `Quick
            test_opaque_transport_cache_bypass_does_not_require_http_serialization
        ; test_case
            "provider failure is one shot"
            `Quick
            test_complete_transport_failure_is_one_shot
        ; test_case "sync metric failures" `Quick (test_metric_delivery ~stream:false)
        ; test_case "stream metric failures" `Quick (test_metric_delivery ~stream:true)
        ; test_case "stream preflight and cancellation" `Quick
            test_stream_preflight_and_cancellation
        ; test_case "shared model, separate provider outcomes" `Quick
            (test_shared_model_provider_outcomes ~stream:false)
        ; test_case "shared model, separate streaming outcomes" `Quick
            (test_shared_model_provider_outcomes ~stream:true)
        ; test_case
            "injected sync rejects typed empty"
            `Quick
            test_complete_injected_transport_rejects_typed_empty
        ; test_case
            "injected stream rejects typed empty"
            `Quick
            test_complete_stream_injected_transport_rejects_typed_empty
        ; test_case
            "stream reports token usage"
            `Quick
            test_complete_stream_reports_token_usage
        ; test_case
            "injected response with only an unreadable call is not empty"
            `Quick
            test_complete_keeps_a_response_whose_only_call_is_unreadable
        ; test_case
            "injected sync preserves terminal outcomes"
            `Quick
            test_complete_injected_terminal_outcomes
        ; test_case
            "injected stream preserves terminal outcomes"
            `Quick
            test_complete_stream_injected_terminal_outcomes
        ; test_case
            "cached empty fails before transport"
            `Quick
            test_complete_cached_empty_fails_before_transport
        ; test_case "cached terminal outcomes are preserved" `Quick
            test_complete_cached_terminal_outcomes
        ; test_case
            "stream transport success metrics and telemetry"
            `Quick
            test_complete_stream_transport_success_metrics_and_telemetry
        ; test_case
            "custom stream wire rejection is typed and nonfatal"
            `Quick
            test_custom_stream_wire_rejection_is_typed_nonfatal
        ; test_case "custom stream interval observer" `Quick
            test_custom_stream_interval_observer
        ; test_case "listener and sink failures leave later events deliverable" `Quick
            test_listener_and_diagnostic_failure
        ; test_case
            "custom stream observer diagnostics are nonfatal"
            `Quick
            test_custom_stream_wire_observer_and_telemetry_exceptions_are_nonfatal
        ] )
    ]
;;
