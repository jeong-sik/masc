open Alcotest
open Llm_provider
open Test_complete_http_fixture

let test_complete_stream_openai_captures_llama_server_timings () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net openai_sse_with_llama_timings in
    let prefill = ref None in
    let events = ref [] in
    let result =
      (Complete.complete_stream
        ~net:env#net
        ~config:(make_openai_config url)
        ~messages
        ~on_telemetry:(fun evt ->
          match evt with
          | Telemetry_event.Prefill_complete { prompt_eval_tokens; cache_hit; _ } ->
            prefill := Some (prompt_eval_tokens, cache_hit)
          | _ -> ())
        ~on_event:(fun event -> events := event :: !events)
        ()).Llm_provider.Completion_outcome.result
    in
    (match result with
     | Ok resp ->
       check string "streamed reported id" "c-t" resp.id;
       check string "streamed reported model" "qwen3.8-27b" resp.model;
       (match List.rev !events with
        | Types.Connected :: Types.MessageStart {id="c-t";model="qwen3.8-27b";usage=None}
            :: Types.ContentBlockStart {content_type="text";_} :: _ -> ()
        | _ -> Alcotest.fail "HTTP stream must publish its reported prelude before content");
       check int "one HTTP response prelude" 1
         (List.length (List.filter (function Types.MessageStart _ -> true | _ -> false) !events));
       (match resp.telemetry with
        | Some { timings = Some t; _ } ->
          check (option int) "cache_n" (Some 1741) t.cache_n;
          check (option int) "prompt_n" (Some 26) t.prompt_n;
          check (option int) "predicted_n" (Some 2) t.predicted_n
        | Some { timings = None; _ } | None ->
          Alcotest.fail "expected stream timings in response telemetry");
       (match !prefill with
        | Some (prompt_eval_tokens, cache_hit) ->
          check int "prefill tokens" 26 prompt_eval_tokens;
          check (option bool) "cache_hit" (Some true) cache_hit
        | None -> Alcotest.fail "expected Prefill_complete telemetry");
       check
         bool
         "timings-only stream does not fabricate api_usage"
         true
         (Option.is_none resp.usage)
     | Error err ->
       Alcotest.fail
         (Printf.sprintf
            "expected Ok, got %s"
            (match err with
             | Http_error.NetworkError { message; _ }
             | Http_error.Connect_failed { message; _ }
             | Http_error.TimeoutError { message; _ } -> message
             | Http_error.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
             | Http_error.AcceptRejected { reason } -> reason
             | Http_error.ProviderTerminal { message; _ } -> message
             | Http_error.ProviderFailure { message; _ } -> message)));
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* llama-server split-chunk SSE: timings.cache_n arrives on the finish_reason
   chunk while usage (without prompt_tokens_details) arrives on the final
   choices:[] chunk. Complete_stream must backfill both usage.cache_read_input_tokens
   and telemetry.reported_cache_read_input_tokens when 0 <= cache_n <= input_tokens. *)
let openai_sse_with_split_llama_timings_and_usage =
  "data: \
   {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"pong\"},\"finish_reason\":null}],\"id\":\"c-ts\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\"}\n\n\
   data: \
   {\"choices\":[{\"finish_reason\":\"stop\",\"index\":0,\"delta\":{}}],\"id\":\"c-ts\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\",\"timings\":{\"cache_n\":1741,\"prompt_n\":26,\"prompt_ms\":709.5,\"predicted_n\":2,\"predicted_ms\":122.7,\"predicted_per_second\":16.3}}\n\n\
   data: \
   {\"choices\":[],\"id\":\"c-ts\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\",\"usage\":{\"prompt_tokens\":1767,\"completion_tokens\":2,\"total_tokens\":1769}}\n\n\
   data: [DONE]\n\n"
;;

let test_complete_stream_openai_backfills_llama_timings_cache_n_on_split_chunks () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_mock_server ~sw ~net:env#net openai_sse_with_split_llama_timings_and_usage
    in
    let result =
      (Complete.complete_stream
         ~net:env#net
         ~config:(make_openai_config url)
         ~messages
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
    in
    (match result with
     | Ok resp ->
       (match resp.usage with
        | Some u ->
          check int "split-chunk input_tokens" 1767 u.input_tokens;
          check int "split-chunk cache_read backfilled from timings.cache_n" 1741
            u.cache_read_input_tokens
        | None -> Alcotest.fail "expected usage on split-chunk stream");
       check (option int) "split-chunk reported_cache_read_input_tokens" (Some 1741)
         (Types.reported_cache_read_input_tokens resp)
     | Error _ -> Alcotest.fail "expected Ok split-chunk llama stream");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_stream_metrics route () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed text")
    in
    let config = make_config url in
    let transport =
      match route with
      | `Direct -> None
      | `Injected -> Some (Complete.make_http_transport ~net:env#net ())
      | `Forwarded ->
        let http = Complete.make_http_transport ~net:env#net () in
        (* The worker predates the caller's dispatch and fiber bindings. *)
        let work, submit = Eio.Promise.create () in
        let result = Eio.Fiber.fork_promise ~sw (fun () -> (Eio.Promise.await work) ()) in
        Some { http with invoke_stream = (fun ?on_telemetry ~on_event request ->
          Eio.Promise.resolve submit (fun () -> http.invoke_stream ?on_telemetry ~on_event request);
          Eio.Promise.await_exn result) }
    in
    let previous = Metrics.get_global () in
    let global_calls = ref 0 in
    Eio.Switch.on_release sw (fun () -> Metrics.set_global previous);
    Metrics.set_global
      { Metrics.noop with
        on_request_start = (fun ~provider:_ ~model_id:_ -> incr global_calls)
      ; on_token_usage = (fun _ -> incr global_calls)
      ; on_streaming_first_chunk =
          (fun ~provider:_ ~model_id:_ ~ttfrc_ms:_ -> incr global_calls)
      ; on_streaming_chunk =
          (fun ~provider:_ ~model_id:_ ~chunk_index:_ ~inter_chunk_ms:_ ->
            incr global_calls)
      };
    let counts = ref [] and statuses = ref [] in
    let on_telemetry = function
      | Telemetry_event.Streaming_summary { chunk_count; _ } -> counts := chunk_count :: !counts
      | _ -> ()
    in
    let first_chunks = ref [] in
    let inter_chunks = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_http_status = (fun ~provider:_ ~model_id:_ ~status -> statuses := status :: !statuses)
      ; on_streaming_first_chunk =
          (fun ~provider ~model_id ~ttfrc_ms ->
            first_chunks := (provider, model_id, ttfrc_ms) :: !first_chunks)
      ; on_streaming_chunk =
          (fun ~provider ~model_id ~chunk_index ~inter_chunk_ms ->
            inter_chunks
            := (provider, model_id, chunk_index, inter_chunk_ms) :: !inter_chunks)
      }
    in
    let on_event _evt = () in
    match
      (Complete.complete_stream ~net:env#net ?transport ~config ~messages
         ~on_event ~on_telemetry ~metrics ()).Llm_provider.Completion_outcome.result
    with
    | Ok _ ->
      check int "first chunk count" 1 (List.length !first_chunks);
      (match !first_chunks with
       | [ (provider, model_id, ttfrc_ms) ] ->
         check string "provider" "anthropic" provider;
         check string "model_id" "test-model" model_id;
         check bool "ttfrc non-negative" true (ttfrc_ms >= 0.0)
       | _ -> fail "expected one first chunk");
      check (list int) "one HTTP exchange" [ 200 ] !statuses;
      let count =
        match !counts with
        | [ n ] when n > 1 -> n
        | _ -> fail "expected one multi-chunk stream summary"
      in
      check (list int) "one gap per successive dispatch"
        (List.init (count - 1) succ)
        (List.rev_map (fun (_, _, index, _) -> index) !inter_chunks);
      check int "no cross-talk with global sink"
        0 !global_calls;
      List.iter
        (fun (provider, model_id, chunk_index, inter_chunk_ms) ->
           check string "inter provider" "anthropic" provider;
           check string "inter model_id" "test-model" model_id;
           check bool "chunk_index non-negative" true (chunk_index >= 0);
           check bool "inter chunk non-negative" true (inter_chunk_ms >= 0.0))
        !inter_chunks;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let exercise_gap_summary ~extra check_summary () =
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 10.;
    let next =
      "event: content_block_delta\n"
      ^ {|data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"x"}}|}
      ^ "\n\n"
    in
    let body =
      anthropic_sse_response "x"
      |> String.split_on_char '\n'
      |> List.map (function
           | "event: content_block_stop" as stop ->
             String.concat "" (List.init extra (fun _ -> next)) ^ stop
           | line -> line)
      |> String.concat "\n"
    in
    let url = start_sse_server ~sw ~net:env#net body in
    let intervals = ref [] and summaries = ref [] and events = ref 0 in
    let metrics : Metrics.t =
      { Metrics.noop with on_streaming_chunk =
          (fun ~provider:_ ~model_id:_ ~chunk_index:_ ~inter_chunk_ms ->
             intervals := inter_chunk_ms :: !intervals) }
    in
    let on_event = function
      | Types.Connected -> ()
      | _ ->
        incr events;
        let step = float_of_int !events /. (float_of_int (extra + 1) ** 2.) in
        Eio_mock.Clock.set_time clock (Eio.Time.now clock +. step)
    in
    let on_telemetry = function
      | Telemetry_event.Streaming_summary _ as event -> summaries := event :: !summaries
      | _ -> ()
    in
    let outcome =
      Complete.complete_stream ~net:env#net ~clock ~config:(make_config url)
        ~messages ~metrics ~on_telemetry ~on_event ()
    in
    (match outcome.result with
     | Ok response -> check int "all content delivered" (extra + 1)
         (String.length (Types.text_of_response response))
     | Error _ -> fail "stream failed");
    (match !summaries with
     | [event] -> check_summary (Array.of_list !intervals) event
     | _ -> fail "expected one lifecycle summary");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_exact_gap_summary =
  exercise_gap_summary ~extra:35 (fun intervals -> function
    | Telemetry_event.Streaming_summary s ->
      let n = Array.length intervals in
      check int "one observation per adjacent dispatch" (s.chunk_count - 1) n;
      let population = Option.get s.inter_chunk_population in
      check (pair int int) "all gaps retained" (n, n) (population.measured, population.retained);
      Array.sort Float.compare intervals;
      let interval = option (float 0.) in
      check interval "upper median" (Some intervals.(n / 2)) s.inter_chunk_ms_p50;
      check interval "strict p95" (Some intervals.(n * 95 / 100)) s.inter_chunk_ms_p95;
      check interval "maximum" (Some intervals.(n - 1)) s.inter_chunk_ms_max
    | _ -> fail "wrong lifecycle event")
;;

let test_sampled_gap_summary discarded =
  let capacity = Telemetry_event.stream_gap_capacity in
  let fixture_events =
    anthropic_sse_response "x" |> String.split_on_char '\n'
    |> List.filter (String.starts_with ~prefix:"event:") |> List.length
  in
  let extra = capacity + discarded + 1 - fixture_events in
  exercise_gap_summary ~extra (fun intervals -> function
    | Telemetry_event.Streaming_summary s as event ->
      let population = Option.get s.inter_chunk_population in
      check int "dispatch intervals" (capacity + discarded) (Array.length intervals);
      check (pair int int) "measured population and bounded sample"
        (Array.length intervals, capacity) (population.measured, population.retained);
      Array.sort Float.compare intervals;
      (* Removing d elements can only move a retained rank k to a full
         population position in [k, k+d], regardless of which draws won. *)
      let check_rank label k value =
        let v = Option.get value in
        check bool label true (intervals.(k) <= v && v <= intervals.(k + discarded)
                               && Array.mem v intervals)
      in
      check_rank "sample median" (capacity / 2) s.inter_chunk_ms_p50;
      check_rank "sample p95" (95 * capacity / 100) s.inter_chunk_ms_p95;
      check (option (float 0.)) "whole-stream peak"
        (Some (Array.fold_left Float.max 0. intervals)) s.inter_chunk_ms_max;
      let replay = Telemetry_event.of_yojson (Telemetry_event.to_yojson event) in
      check bool "sampled summary replays" true (replay = Ok event)
    | _ -> fail "wrong lifecycle event")
;;

let test_stream_clock_discontinuity scenario () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let tick time = Eio_mock.Clock.set_time clock time in
    tick 10.;
    let body = anthropic_sse_response "first" in
    let body =
      match scenario with
      | `Missing_first ->
        let next =
          "event: content_block_delta\n"
          ^ {|data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"second"}}|}
          ^ "\n\n"
        in
        String.split_on_char '\n' body
        |> List.map (function "event: content_block_stop" as stop -> next ^ stop | line -> line)
        |> String.concat "\n"
      | `Backwards | `Recovery -> body
    in
    let on_request () = tick (match scenario with `Missing_first -> 9. | _ -> 12.) in
    let url = start_sse_server ~sw ~net:env#net ~on_request body in
    let samples = ref [] and summary = ref None in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_streaming_chunk = (fun ~provider:_ ~model_id:_ ~chunk_index ~inter_chunk_ms ->
          samples := (chunk_index, inter_chunk_ms) :: !samples) }
    in
    let on_event = function
      | Types.Connected -> ()
      | event ->
        (match scenario, event with
         | `Recovery, Types.MessageStart _ -> tick 11.
         | `Recovery, Types.ContentBlockStart _ -> tick 11.5
         | `Backwards, _ -> tick (10. +. ((Eio.Time.now clock -. 10.) /. 2.))
         | `Missing_first, Types.ContentBlockDelta _ -> tick 11.
         | _ -> ())
    in
    let on_telemetry = function
      | Telemetry_event.Streaming_summary
          { chunk_count; ttft_ms; prefill_ms; inter_chunk_ms_p50; inter_chunk_ms_p95
          ; inter_chunk_ms_max; inter_chunk_population; _ } ->
        summary := Some (chunk_count, inter_chunk_population, ttft_ms, prefill_ms, inter_chunk_ms_p50,
          inter_chunk_ms_p95, inter_chunk_ms_max)
      | _ -> ()
    in
    let outcome =
      Complete.complete_stream ~net:env#net ~clock ~config:(make_config url)
        ~messages ~metrics ~on_telemetry ~on_event ()
    in
    let response = match outcome.result with Ok value -> value | Error _ -> fail "stream failed" in
    let count, population, ttft, prefill, p50, p95, maximum = Option.get !summary in
    let interval = option (float 0.) in
    let valid_gaps =
      List.filter_map
        (fun (_, gap_ms) ->
           if Result.is_ok (Metrics.Duration.of_ms gap_ms) then Some gap_ms else None)
        !samples
    in
    let valid_gap_count = List.length valid_gaps in
    let population = Option.get population in
    check (pair int int) "usable adjacent observations agree with metrics"
      (valid_gap_count, valid_gap_count)
      (population.measured, population.retained);
    (match scenario with
     | `Backwards ->
       check bool "multiple events" true (count > 1);
       check int "one diagnostic per invalid pair" (count - 1) (List.length !samples);
       check int "no valid gaps" 0 valid_gap_count;
       check (triple interval interval interval) "no quantiles"
         (None, None, None) (p50, p95, maximum)
     | `Recovery ->
       check (list (pair int (float 0.))) "raw intervals include the clock regression"
         ((1, -1000.) :: List.init (count - 2) (fun i -> i + 2, if i = 0 then 500. else 0.))
         (List.rev !samples);
       check int "the negative interval does not count" (count - 2) valid_gap_count;
       check (float 0.) "only one valid gap has a length" 500.
         (List.fold_left ( +. ) 0. valid_gaps);
       check interval "maximum valid gap" (Some 500.) maximum
     | `Missing_first ->
       check string "both deltas" "firstsecond" (Types.text_of_response response);
       check interval "first token unavailable" None ttft;
       check interval "prefill unavailable" None prefill);
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let exercise_token_usage ?response_id ?decode_rate ?stream_input ?(withdrawn = false)
    ?output_withdrawn_for_input ?deltas ?rejected_charge
    ?cache_priced ?lifetimes ?prefill_ms ?prefill_hit ?cache_evidence ?models ?reasoning
    ?compatibility ?cache ?reported_cache ?attributed_cache stream label config_of body expected =
    Eio_main.run (fun env ->
      try Eio.Switch.run (fun sw ->
        let url = start_mock_server ~sw ~net:env#net body in
        let config = config_of url in
        let reports = ref [] and prefill = ref None in
        let last_delta = ref None and directions = ref [] in
        let replay =
          if stream && (Option.is_some stream_input || Option.is_some cache_priced
                        || Option.is_some cache_evidence || Option.is_some deltas
                        || Option.is_some rejected_charge)
          then Some (Complete_stream_acc.create_stream_acc ())
          else None
        in
        let metrics =
          { Metrics.noop with on_token_usage = (fun reading -> reports := reading :: !reports) }
        in
        let outcome =
          if stream then
            Complete.complete_stream ~net:env#net ~config ~messages ~metrics
              ~on_telemetry:(function
                | Telemetry_event.Prefill_complete { cache_hit; _ } -> prefill := Some cache_hit
                | _ -> ())
              ~on_event:(fun event ->
                Option.iter (fun acc -> Complete_stream_acc.accumulate_event acc event) replay;
                match event with
                | Types.MessageDelta { usage = Some delta; _ } ->
                  last_delta := Some delta;
                  if Option.is_some deltas then
                    directions := (delta.input_tokens, delta.output_tokens) :: !directions
                | _ -> ()) ()
          else Complete.complete ~net:env#net ~config ~messages ~metrics ()
        in
        (match outcome.Completion_outcome.result with
         | Error _ -> failf "%s failed to complete" label
         | Ok response ->
           Option.iter (fun id -> check string (label ^ " id") id response.id) response_id;
           Option.iter (fun rate ->
             check (option (float 1e-8)) (label ^ " decoder rate") rate
               (Option.bind response.telemetry (fun t ->
                  Option.bind t.timings (fun timings -> timings.predicted_per_second))))
             decode_rate;
           Option.iter (fun expected ->
             check (list (pair (option int) (option int))) (label ^ " observed deltas")
               expected (List.rev !directions)) deltas;
           let check_withdrawal source (r : Types.api_response) =
             Option.iter (fun charge ->
               let directions = match expected with
                 | [ pair ] -> pair
                 | [] -> None, None
                 | _ -> fail "one provider call expected" in
               let counts = Types.reported_tokens r in
               check (pair (option int) (option int)) (label ^ source ^ " reported directions")
                 directions (counts.reported_input_tokens, counts.reported_output_tokens);
               check (option (float 1e-9)) (label ^ source ^ " independent charge") charge
                 (Option.bind r.usage (fun usage -> usage.cost_usd));
               check bool (label ^ source ^ " compatibility record only for an actual charge")
                 (Option.is_some charge) (Option.is_some r.usage);
               check bool (label ^ source ^ " no subtotal") true
                 (Option.is_none (Provider_http_codec.Token_usage.subtotal r));
               if Option.is_none counts.reported_input_tokens then
                 check (option bool) (label ^ source ^ " no inferred hit") None (Types.cache_hit r))
               rejected_charge;
             Option.iter (fun input ->
               let counts = Types.reported_tokens r in
               check (option int) (label ^ source ^ " independent input")
                 (Some input) counts.reported_input_tokens;
               check (option int) (label ^ source ^ " absent output") None counts.reported_output_tokens;
               check bool (label ^ source ^ " no synthetic output") true (Option.is_none r.usage);
               check bool (label ^ source ^ " no subtotal") true
                 (Option.is_none (Provider_http_codec.Token_usage.subtotal r))) output_withdrawn_for_input;
             if withdrawn then (
               let counts = Types.reported_tokens r in
               check (option int) (label ^ source ^ " absent input") None counts.reported_input_tokens;
               check (option int) (label ^ source ^ " independent output") (Some 2) counts.reported_output_tokens;
               check bool (label ^ source ^ " no synthetic total") true (Option.is_none r.usage);
               check (option bool) (label ^ source ^ " no inferred hit") None (Types.cache_hit r))
           in
           check_withdrawal " response" response;
           let verify_pricing source (response : Types.api_response) expected =
             if withdrawn || Option.is_some rejected_charge then
               check bool (label ^ source ^ " no priceable usage") true
                 (not expected && Option.is_none (Provider_http_codec.Token_usage.subtotal response))
             else
               let pricing : Pricing.pricing =
                 { input_per_million = 1.; output_per_million = 1.; long_context = None
                 ; cache_write_multiplier = Some 1.25; cache_write_1h_multiplier = Some 2.
                 ; cache_write_12h_multiplier = None; cache_read_multiplier = Some 0.1 }
               in
               let usage = Option.get response.usage in
               let cost = Pricing.estimate_cost ~pricing ~cache_writes:Provider_default
                 ~input_tokens:usage.input_tokens ~output_tokens:usage.output_tokens
                 ~cache_creation_input_tokens:usage.cache_creation_input_tokens
                 ~cache_read_input_tokens:usage.cache_read_input_tokens
                 ?cache_write_breakdown:(Option.bind response.telemetry (fun t -> t.cache_write_breakdown))
                 () in
               match cost with
               | Pricing.Estimated _ -> check bool (label ^ source ^ " priced") expected true
               | Pricing.Incomplete missing ->
                 check bool (label ^ source ^ " unpriced cache writes") true
                   (not expected && missing = [ Pricing.Cache_creation ])
           in
           Option.iter (verify_pricing " response" response) cache_priced;
           Option.iter (fun acc ->
             let counts = Option.map (fun (u : Types.api_usage) ->
               (u.input_tokens, u.output_tokens),
               (u.cache_creation_input_tokens, u.cache_read_input_tokens)) in
             match Complete_stream_acc.finalize_stream_acc acc with
             | Error _ -> failf "%s could not replay the delivered events" label
             | Ok replayed ->
               check_withdrawal " replay" replayed;
               if Option.is_some deltas then (
                 let pair_of r =
                   let values = Types.reported_tokens r in
                   values.reported_input_tokens, values.reported_output_tokens
                 in
                 check (pair (option int) (option int)) (label ^ " replayed directions")
                   (pair_of response) (pair_of replayed));
               check (option (pair (pair int int) (pair int int))) (label ^ " replay")
                 (counts response.usage) (counts replayed.usage);
               let observed (r : Types.api_response) =
                 Types.reported_cache_creation_input_tokens r,
                 Types.reported_cache_read_input_tokens r
               in
               check (pair (option int) (option int)) (label ^ " replay cache evidence")
                 (observed response) (observed replayed);
               Option.iter (fun expected ->
                 let cache = Types.attributed_cache_usage replayed in
                 check (pair (option int) (option int)) (label ^ " replay attribution") expected
                   (cache.cache_creation_input_tokens, cache.cache_read_input_tokens)) attributed_cache;
               Option.iter (fun expected ->
                 verify_pricing " replay" replayed expected;
                 let breakdown (r : Types.api_response) =
                   Option.bind r.telemetry (fun t -> t.cache_write_breakdown)
                 in
                 check bool (label ^ " cache allocation replays") true
                   (breakdown response = breakdown replayed)) cache_priced) replay;

           Option.iter (fun expected ->
             check (option int) (label ^ " stream inclusive input") (Some expected)
               (Option.bind !last_delta (fun (d : Types.delta_usage) -> d.input_tokens))) stream_input;
           Option.iter (fun expected ->
             let breakdown = Option.map (fun (b : Types.cache_write_breakdown) ->
               b.provider_default_input_tokens, b.one_hour_input_tokens) in
             let verify source actual =
               check (option (pair int int)) (label ^ " lifetimes " ^ source) (Some expected)
                 (breakdown actual)
             in
             verify "delta" (Option.bind !last_delta (fun (d : Types.delta_usage) -> d.cache_write_breakdown));
             verify "response" (Option.bind response.telemetry (fun t -> t.cache_write_breakdown)))
             lifetimes;
           Option.iter (fun expected ->
             check (option (float 1e-9)) (label ^ " retained prefill") (Some expected)
               (Option.bind response.telemetry (fun t -> t.prefill_ms))) prefill_ms;
           Option.iter (fun hit -> check (option (option bool)) (label ^ " prefill") (Some hit) !prefill)
             prefill_hit;
           check (list (pair (option int) (option int))) label expected
             (List.map (fun (r : Metrics.token_usage) -> r.input_tokens, r.output_tokens) !reports);
           Option.iter (fun expected ->
             check (option (pair (option int) (option int))) (label ^ " cache evidence")
               (Some expected)
               (Option.bind response.telemetry (fun t ->
                  Option.map (fun (r : Types.reported_cache_usage) ->
                    r.cache_creation_input_tokens, r.cache_read_input_tokens)
                    t.reported_cache_usage))) cache_evidence;
           Option.iter (fun expected ->
             check (pair (option int) (option int)) (label ^ " attributed cache") expected
               (let cache = Types.attributed_cache_usage response in
                cache.cache_creation_input_tokens, cache.cache_read_input_tokens)) attributed_cache;
           Option.iter (fun (observed, attributed) ->
             match !reports with
             | [r] ->
               check string (label ^ " request") config.model_id r.model_id;
               check (option bool) (label ^ " mode") (Some stream) r.request_stream;
               check (option string) (label ^ " usage model") observed r.response_model;
               check (option string) (label ^ " attribution model") attributed
                 (Types.reported_model_id response)
             | _ -> failf "%s expected one report" label) models;
           check (option int) (label ^ " reasoning") reasoning
             (Option.bind response.telemetry (fun t -> t.reasoning_tokens));
           check (option (pair int int)) (label ^ " provider total agrees") None
             (Option.bind response.telemetry (fun t -> t.total_token_mismatch));
           Option.iter (fun n ->
             check (option int) (label ^ " observed cache") (Some n)
               (Types.reported_cache_read_input_tokens response)) reported_cache;
           Option.iter (fun expected_usage ->
             check (option (pair int int)) (label ^ " compatibility usage") expected_usage
               (Option.map (fun (u : Types.api_usage) -> u.input_tokens, u.output_tokens)
                  response.usage)) compatibility;
           Option.iter (fun n ->
             check (option int) (label ^ " cached input") (Some n)
               (Option.map (fun (u : Types.api_usage) -> u.cache_read_input_tokens)
                  response.usage)) cache);
        Eio.Switch.fail sw Exit)
      with Exit -> ())
;;

let test_ollama_stream_model () =
  let config base_url =
    Provider_config.make ~kind:Provider_config.Ollama ~model_id:"local-alias" ~base_url ()
  in
  let body = {|{"model":"local-release","done":false,"message":{"role":"assistant","content":"ok"}}
{"model":"local-release","done":true,"done_reason":"stop","message":{"role":"assistant","content":""},"eval_count":3}
|} in
  let reported = Some "local-release" in
  exercise_token_usage ~models:(reported, reported) true "Ollama model" config body [ None, Some 3 ]
;;

let test_timing_only_frame_does_not_start_an_answer () =
  let body =
    {|data: {"id":"before","model":"m","choices":[],"timings":{"predicted_per_second":4}}

data: {"id":"actual","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"completion_tokens":1}}

data: [DONE]

|}
  in
  exercise_token_usage ~response_id:"actual" ~decode_rate:(Some 4.) true "timing-only"
    make_openai_config body [ None, Some 1 ]
;;

let test_chat_stream_model () =
  let wire first second =
    "data: {" ^ first ^ {|"choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {|} ^ second ^ {|"choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  let exercise config label first second observed =
    exercise_token_usage ~models:(observed, None) true label config (wire first second)
      [ None, Some 3 ]
  in
  List.iter (fun config ->
    exercise config "late model" {|"id":"c",|} {|"model":"late",|} (Some "late");
    exercise config "model without id" {|"model":"early",|} "" (Some "early");
    exercise config "blank model" "" {|"model":"  ",|} None)
    [ make_openai_config; glm_config ]
;;

let test_conflicting_stream_model () =
  let body = {|data: {"id":"c","model":"one","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"two","choices":[],"usage":{"completion_tokens":3}}

data: {"id":"c","model":"one","choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  exercise_token_usage ~models:(None, None) true "model disagreement" make_openai_config body
    [ None, Some 3 ]
;;

let test_ambiguous_chat_model () =
  let body = {|data: {"id":"c","model":"one","model":"two","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  exercise_token_usage ~models:(None, None) true "duplicate model" make_openai_config body
    [ None, Some 3 ]
;;

let test_empty_choice_model () =
  let body = {|data: {"model":"two","choices":[]}

data: {"id":"c","model":"one","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  exercise_token_usage ~models:(None, None) true "empty choice conflict" glm_config body
    [ None, Some 3 ]
;;

let test_ambiguous_ollama_model () =
  let config base_url =
    Provider_config.make ~kind:Provider_config.Ollama ~model_id:"local-alias" ~base_url ()
  in
  let body = {|{"model":"one","model":"two","done":false,"message":{"role":"assistant","content":"ok"}}
{"model":"one","done":true,"done_reason":"stop","message":{"role":"assistant","content":""},"eval_count":3}
|} in
  exercise_token_usage ~models:(None, None) true "duplicate Ollama model" config body
    [ None, Some 3 ]
;;

let test_terminal_response_model () =
  let body progress = {|event: response.created
data: {"type":"response.created","response":{"id":"resp-1","status":"in_progress"}}

|} ^ progress ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-1","model":"terminal","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"output_tokens":3}}}

|} in
  let exercise label progress observed =
    exercise_token_usage ~models:(observed, None) true label
      (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
      (body progress) [ None, Some 3 ]
  in
  let progress status id model =
    Printf.sprintf
      {|event: response.%s
data: {"type":"response.%s","response":{"id":"%s","model":"%s","status":"%s","usage":{"input_tokens":42}}}

|} status status id model status
  in
  exercise "Responses terminal model" "" (Some "terminal");
  exercise "progress conflict" (progress "in_progress" "resp-1" "other") None;
  exercise "queued conflict" (progress "queued" "resp-1" "other") None;
  exercise "matching progress" (progress "in_progress" "resp-1" "terminal") (Some "terminal");
  exercise "unrelated progress" (progress "in_progress" "other-id" "other") (Some "terminal")
;;

let test_chat_cache_observations stream () =
  let exercise ?attributed_cache label details expected =
    let body =
      let usage = {|{"prompt_tokens":10,"completion_tokens":2|} ^ details ^ "}" in
      if stream then
        {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"m","choices":[],"timings":{"cache_n":6},"usage":|} ^ usage ^
        "}\n\ndata: [DONE]\n\n"
      else
        {|{"id":"c","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"timings":{"cache_n":6},"usage":|} ^ usage ^ "}"
    in
    exercise_token_usage ?attributed_cache ~cache_evidence:expected stream label make_openai_config body
      [ Some 10, Some 2 ]
  in
  exercise "timing only" "" (None, Some 6);
  exercise "explicit zeros" {|,"prompt_tokens_details":{"cached_tokens":0,"cache_write_tokens":0}|}
    (Some 0, Some 0);
  exercise ~attributed_cache:(None, Some 10) "omitted write"
    {|,"prompt_tokens_details":{"cached_tokens":10}|} (None, Some 10);
  exercise ~attributed_cache:(Some 0, Some 10) "explicit zero write"
    {|,"prompt_tokens_details":{"cached_tokens":10,"cache_write_tokens":0}|} (Some 0, Some 10);
  List.iter (fun (label, write) ->
    exercise ~attributed_cache:(None, None) label
      ({|,"prompt_tokens_details":{"cached_tokens":10,|} ^ write ^ "}") (None, Some 10))
    [ "negative write", {|"cache_write_tokens":-1|}
    ; "unreadable write", {|"cache_write_tokens":"unknown"|}
    ; "duplicate write", {|"cache_write_tokens":0,"cache_write_tokens":0|} ];
  exercise ~attributed_cache:(None, None) "reads and writes exceed the input"
    {|,"prompt_tokens_details":{"cached_tokens":10,"cache_write_tokens":1}|} (Some 1, Some 10);
  exercise ~attributed_cache:(None, None) "a reported write exceeds input despite a plausible timing"
    {|,"prompt_tokens_details":{"cache_write_tokens":11}|} (Some 11, Some 6);
  exercise ~attributed_cache:(None, None) "invalid read and excessive write"
    {|,"prompt_tokens_details":{"cached_tokens":-1,"cache_write_tokens":11}|} (Some 11, None);
  exercise ~attributed_cache:(Some 4, Some 6) "rejected lifetime leaves totals intact"
    {|,"prompt_tokens_details":{"cached_tokens":6,"cache_write_tokens":4,"cache_write_tokens_details":{"ttl_30m_tokens":-1}}|}
    (Some 4, Some 6);
  exercise "negative explicit counters"
    {|,"prompt_tokens_details":{"cached_tokens":-1,"cache_write_tokens":-2}|} (None, None);
  exercise "duplicate cached count"
    {|,"prompt_tokens_details":{"cached_tokens":0,"cached_tokens":6}|} (None, None);
  exercise "invalid explicit alias"
    {|,"prompt_cache_hit_tokens":"no","prompt_tokens_details":{"cached_tokens":6}|} (None, None)
;;

let test_split_chat_cache () =
  let run label first last tokens expected =
    let body =
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]|}
      ^ first ^ "}\n\ndata: {\"id\":\"c\",\"model\":\"m\",\"choices\":[]," ^ last ^
      "}\n\ndata: [DONE]\n\n"
    in
    exercise_token_usage ~cache_priced:true ~cache_evidence:(None, expected)
      ~cache:(Option.value expected ~default:0) true label make_openai_config body [ tokens, Some 2 ]
  in
  run "explicit miss before timing"
    {|,"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cached_tokens":0}}|}
    {|"timings":{"cache_n":6},"usage":{"prompt_tokens":10,"completion_tokens":2}|} (Some 10) (Some 0);
  run "timing lacks denominator" {|,"timings":{"cache_n":0}|}
    {|"usage":{"completion_tokens":2}|} None None;
  run "timing over prompt" {|,"timings":{"cache_n":11}|}
    {|"usage":{"prompt_tokens":10,"completion_tokens":2}|} (Some 10) None;
  run "split timing" {|,"timings":{"cache_n":6}|}
    {|"usage":{"prompt_tokens":10,"completion_tokens":2}|} (Some 10) (Some 6)
;;

let chat_after_done trailer verify =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2}}

data: [DONE]

data: |} ^ trailer ^ "\n\n"
  in
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net body in
    let replay = Complete_stream_acc.create_stream_acc () in
    let after_stop = ref false in
    let on_event event =
      if Complete_stream_acc.message_stopped replay then after_stop := true;
      Complete_stream_acc.accumulate_event replay event
    in
    let result = Complete.complete_stream ~net:env#net ~config:(make_openai_config url)
        ~messages ~on_event () in
    check bool "delivered MessageStop" true (Complete_stream_acc.message_stopped replay);
    verify !after_stop result.Completion_outcome.result (Complete_stream_acc.finalize_stream_acc replay);
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_timing_after_done () =
  (* The closed event log describes what was known at MessageStop. Keep
     the trailing timing in the returned receipt without reopening the log
     or holding back the stop until the socket drains. *)
  let verify after_stop result replay =
    match result, replay with
    | Ok response, Ok events ->
      check bool "no event after MessageStop" false after_stop;
      check (option int) "not reported at stop" None (Types.reported_cache_read_input_tokens events);
      check (option int) "timing on final receipt" (Some 6)
        (Types.reported_cache_read_input_tokens response);
      check (option int) "cache on returned usage" (Some 6)
        (Option.map (fun (u : Types.api_usage) -> u.cache_read_input_tokens) response.usage)
    | _ -> fail "a timing after DONE lost the completed response"
  in
  List.iter (fun trailer -> chat_after_done trailer verify)
    [ {|{"choices":[],"timings":{"cache_n":6}}|}
    ; {|{"choices":[],"usage":{},"timings":{"cache_n":6}}|}
    ; {|{"choices":[],"usage":null,"timings":{"cache_n":6}}|} ]
;;

let test_message_after_done () =
  let verify trailer _ result _ =
    match result with
    | Error _ -> ()
    | Ok _ -> failf "accepted a message after DONE: %s" trailer
  in
  List.iter (fun trailer -> chat_after_done trailer (verify trailer))
    [ {|{"choices":[],"usage":{"completion_tokens":0},"timings":{"cache_n":6}}|}
    ; {|{"choices":[],"usage":{},"usage":{"completion_tokens":0}}|}
    ; {|{"choices":[],"usage":null,"usage":{"completion_tokens":0}}|}
    ; {|{"choices":[],"usage":{},"choices":[{"index":0,"delta":{"content":"late"}}]}|}
    ; {|{"choices":[{"index":0,"delta":{"content":"late"}}]}|} ]
;;

let test_last_cache_frame () =
  let run start last expected =
    let body =
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,|}
      ^ start ^ "}}\n\ndata: {\"id\":\"c\",\"model\":\"m\",\"choices\":[]," ^ last ^
      "}\n\ndata: [DONE]\n\n"
    in
    exercise_token_usage ~cache_priced:true ~cache_evidence:(None, expected)
      ~cache:(Option.value expected ~default:0) true "final cache reading"
      make_openai_config body [ Some 10, Some 2 ]
  in
  run {|"prompt_tokens_details":{}|} {|"timings":{"cache_n":6}|} (Some 6);
  run {|"prompt_tokens_details":{"cached_tokens":6}|}
    {|"usage":{"prompt_tokens_details":{"cached_tokens":-1}}|} None;
  run {|"prompt_tokens_details":{"cached_tokens":6}|}
    {|"usage":{"prompt_tokens_details":{"cached_tokens":0}}|} (Some 0)
;;

let test_sparse_timing_observations () =
  let run ?prefill_ms ?prefill_hit timing expected =
    let body =
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10},|} ^
      timing ^ "}\n\n" ^
      {|data: {"id":"c","model":"m","choices":[],"timings":{"predicted_n":2},"usage":{"completion_tokens":2}}

data: [DONE]

|} in
    exercise_token_usage ?prefill_ms ?prefill_hit ~cache_evidence:(None, expected) true "cache timing"
      make_openai_config body [ Some 10, Some 2 ]
  in
  run ~prefill_ms:1.0 ~prefill_hit:(Some true)
    {|"timings":{"cache_n":6,"prompt_n":4,"prompt_ms":1}|} (Some 6);
  run {|"timings":{"cache_n":6,"cache_n":0}|} None;
  run {|"timings":{"cache_n":6},"timings":{"cache_n":0}|} None
;;

let test_prefill_explicit_miss () =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":0}},"timings":{"cache_n":6,"prompt_n":4,"prompt_ms":1}}

data: [DONE]

|} in
  exercise_token_usage ~prefill_hit:(Some false) ~cache_evidence:(None, Some 0) true "explicit miss"
    make_openai_config body [ Some 10, Some 2 ];
  let unmeasured =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2},"timings":{"prompt_n":4,"prompt_ms":1}}

data: [DONE]

|} in
  exercise_token_usage ~prefill_hit:None ~cache_evidence:(None, None) true "cache unreported"
    make_openai_config unmeasured [ Some 10, Some 2 ];
  let check_partition label read write hit =
    let body = Printf.sprintf
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":%d,"cache_write_tokens":%d}},"timings":{"cache_n":6,"prompt_n":4,"prompt_ms":1}}

data: [DONE]

|} read write in
    exercise_token_usage ~prefill_hit:hit ~cache_evidence:(Some write, Some read)
      true label make_openai_config body [ Some 10, Some 2 ]
  in
  check_partition "read exceeds the prompt" 11 0 None;
  check_partition "read and write exceed the prompt" 7 4 None;
  check_partition "measured partition fits the prompt" 7 3 (Some true);
  let check_wire label input read write input_count hit =
    let body = Printf.sprintf
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{%s"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":%d%s}},"timings":{"prompt_n":4,"prompt_ms":1}}

data: [DONE]

|} input read write in
    exercise_token_usage ~prefill_hit:hit true label make_openai_config
      body [ input_count, Some 2 ]
  in
  check_wire "invalid input" {|"prompt_tokens":-1,|} 1 "" None None;
  check_wire "invalid write" {|"prompt_tokens":10,|} 1 {|,"cache_write_tokens":-1|} (Some 10) None;
  check_wire "omitted write" {|"prompt_tokens":10,|} 1 "" (Some 10) (Some true);
  check_wire "explicit zero read and write" {|"prompt_tokens":10,|} 0
    {|,"cache_write_tokens":0|} (Some 10) (Some false)
;;

let test_cumulative_anthropic_cache () =
  let run delta expected tokens =
    let body =
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":5}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":|} ^ delta ^ "}" ^
      {|

event: message_stop
data: {"type":"message_stop"}

|}
    in
    exercise_token_usage ~cache_evidence:(None, expected)
      ~withdrawn:(Option.is_none tokens) ?stream_input:tokens
      ~compatibility:(Option.map (fun n -> n, 2) tokens) true "cumulative Anthropic"
      (fun url -> make_config url) body [ tokens, Some 2 ]
  in
  run {|{"input_tokens":4,"output_tokens":2}|} (Some 5) (Some 9);
  run {|{"output_tokens":2,"cache_read_input_tokens":0}|} (Some 0) (Some 3);
  run {|{"output_tokens":2,"cache_read_input_tokens":-1}|} (Some 5) None;
  run {|{"output_tokens":2,"input_tokens":-1,"cache_read_input_tokens":10}|} (Some 10) None
;;

let exercise_anthropic_writes ?(middle = []) ?reported ?lifetimes ?(withdrawn = false) ~start ~update ~total ~priced () =
  let intermediate =
    List.map (fun fields ->
      {|event: message_delta
data: {"type":"message_delta","delta":{},"usage":{|} ^ fields ^ "}}\n\n") middle
    |> String.concat ""
  in
  let body =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,|}
    ^ start ^ "}}}" ^
    {|

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

|} ^ intermediate ^
    {|event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2,|}
    ^ update ^ "}}" ^
    {|

event: message_stop
data: {"type":"message_stop"}

|}
  in
  let tokens = if withdrawn then None else Some (3 + total) in
  exercise_token_usage ?stream_input:tokens ~withdrawn ?lifetimes ~cache_priced:priced
    ~cache_evidence:(Option.value reported ~default:(Some total), None)
    ~compatibility:(Option.map (fun input -> input, 2) tokens)
    true "Anthropic lifetimes" (fun url -> make_config url) body [ tokens, Some 2 ]
;;

let exercise_anthropic_lifetimes ?middle ?reported ?withdrawn ~start ~update ~total ~priced lifetimes =
  exercise_anthropic_writes ?middle ?reported ?withdrawn ~lifetimes ~start ~update ~total ~priced ()
;;

let test_anthropic_start_only_cache_evidence () =
  let run fields cache_evidence =
    let body =
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"output_tokens":0,|}
      ^ fields ^ "}}}" ^
      {|

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

event: message_stop
data: {"type":"message_stop"}

|}
    in
    exercise_token_usage ~cache_evidence ~cache_priced:true true "start-only cache evidence"
      (fun url -> make_config url) body [ Some 3, Some 0 ]
  in
  run {|"cache_read_input_tokens":0|} (None, Some 0);
  run {|"cache_creation_input_tokens":0|} (Some 0, None)
;;

let test_repeated_anthropic_prelude () =
  let run read =
  let start =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"output_tokens":0|} ^ read ^ {|}}}

|} in
  let body = start ^
    {|event: message_delta
data: {"type":"message_delta","delta":{},"usage":{"cache_read_input_tokens":5}}

|} ^ start ^
    {|event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}

event: message_stop
data: {"type":"message_stop"}

|} in
  exercise_token_usage ~cache_evidence:(None, Some 5) ~compatibility:(Some (8, 2))
    true "replayed prelude" (fun url -> make_config url) body [ Some 8, Some 2 ]
  in
  run {|,"cache_read_input_tokens":0|};
  run ""
;;

let test_prelude_conflicting_cache_evidence () =
  let run config_of frame first second =
    Eio_main.run @@ fun env ->
    try
      Eio.Switch.run @@ fun sw ->
      let url = start_mock_server ~sw ~net:env#net (frame first ^ frame second) in
      let conflicts = ref [] in
      let on_event = function
        | Types.SSEParseFailed { reason; _ } -> conflicts := reason :: !conflicts
        | _ -> ()
      in
      let outcome = Complete.complete_stream ~net:env#net ~config:(config_of url)
        ~messages ~on_event () in
      (match outcome.Llm_provider.Completion_outcome.result with
       | Ok _ -> fail "different start evidence was accepted as a replay"
       | Error _ -> check (list string) "one typed conflict"
           [ "message_start_conflict" ] !conflicts);
      Eio.Switch.fail sw Exit
    with Exit -> ()
  in
  let anthropic cache =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,|}
    ^ cache ^ "}}}\n\n"
  in
  run (fun url -> make_config url) anthropic
    {|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    {|"cache_creation":{"ephemeral_1h_input_tokens":5}|};
  let responses cache =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":7,"input_tokens_details":{|}
    ^ cache ^ "}}}}\n\n"
  in
  run (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    responses "" {|"cached_tokens":0|}
;;

let test_openai_rejected_counters () =
  let chat stream fields =
    if stream then
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"m","choices":[],"usage":{|} ^ fields ^ "}}\n\ndata: [DONE]\n\n"
    else
      {|{"id":"c","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{|}
      ^ fields ^ "}}"
  in
  let read = {|"prompt_tokens_details":{"cached_tokens":10}|} in
  let run stream =
    let reject config label fields expected charge =
      exercise_token_usage ~cache_evidence:(None, Some 10) ~attributed_cache:(None, None)
        ~rejected_charge:charge stream label config (chat stream (fields ^ "," ^ read)) [ expected ]
    in
    let split = {|"prompt_tokens":10,"input_tokens":11,"completion_tokens":2|} in
    reject make_openai_config "Chat input aliases disagree" split (None, Some 2) None;
    reject glm_config "GLM input aliases disagree" split (None, Some 2) None;
    reject make_openai_config "explicit price survives invalid input"
      (split ^ {|,"cost":0.125|}) (None, Some 2) (Some 0.125);
    reject make_openai_config "reported zero price survives invalid input"
      (split ^ {|,"cost":0|}) (None, Some 2) (Some 0.);
    reject make_openai_config "repeated input cannot prove a perfect hit"
      {|"prompt_tokens":10,"prompt_tokens":10,"completion_tokens":2|} (None, Some 2) None;
    reject make_openai_config "completion conflict preserves input"
      {|"prompt_tokens":10,"completion_tokens":2,"output_tokens":3|} (Some 10, None) None;
    reject make_openai_config "a bill alone does not restore cache attribution"
      {|"prompt_tokens":10,"completion_tokens":2,"output_tokens":3,"cost":0.125|}
      (Some 10, None) (Some 0.125);
    let matched = {|"input_tokens":10,"prompt_tokens":10,"completion_tokens":2,|} ^ read in
    exercise_token_usage ~cache_evidence:(None, Some 10) ~attributed_cache:(None, Some 10)
      ~compatibility:(Some (10, 2)) stream "equal aliases are one count" make_openai_config
      (chat stream matched) [ Some 10, Some 2 ];
    let response =
      {|{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":10,"input_tokens":11,"output_tokens":2,"input_tokens_details":{"cached_tokens":10}}}|}
    in
    let body = if stream then
        responses_sse_frame_created ^ responses_sse_frame_text_delta "ok"
        ^ "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":" ^ response ^ "}\n\n"
      else response in
    exercise_token_usage ~rejected_charge:None ~cache_evidence:(None, Some 10)
      ~attributed_cache:(None, None) stream "Responses ambiguous input"
      (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
      body [ None, Some 2 ]
  in
  run false;
  run true
;;

let test_chat_counter_recovery () =
  let first =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":10}}}

|}
  in
  let update fields =
    {|data: {"id":"c","model":"m","choices":[],"usage":{|} ^ fields ^ "}}\n\n"
  in
  let bad = update {|"prompt_tokens":10,"input_tokens":11|} in
  let sparse = update {|"output_tokens":3|} in
  let done_frame = "data: [DONE]\n\n" in
  let deltas = [ Some 10, Some 2; None, Some 2; None, Some 3 ] in
  let body = first ^ bad ^ sparse in
  exercise_token_usage ~rejected_charge:None ~cache_evidence:(None, Some 10)
    ~attributed_cache:(None, None) ~deltas true "sparse output does not restore rejected input"
    make_openai_config (body ^ done_frame) [ None, Some 3 ];
  exercise_token_usage ~compatibility:(Some (12, 3)) ~cache_evidence:(None, Some 10)
    ~attributed_cache:(None, Some 10) ~deltas:(deltas @ [ Some 12, Some 3 ])
    true "explicit input corrects the rejected count"
    make_openai_config (body ^ update {|"input_tokens":12|} ^ done_frame) [ Some 12, Some 3 ]
;;

let test_chat_ambiguous_terminal_usage () =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cache_write_tokens":5}}}

data: {"id":"c","model":"m","choices":[],"usage":null,"usage":{"completion_tokens":2}}

data: [DONE]

|} in
  exercise_token_usage ~cache_evidence:(None, None) ~cache_priced:false ~rejected_charge:None true
    "ambiguous Chat usage" make_openai_config body []
;;

let test_responses_terminal_cache ~usage ~valid () =
  let body =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":7,"input_tokens_details":{"cached_tokens":5}}}}

|} ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],|}
    ^ usage ^ "}}\n\n" in
  let input, read = if valid then Some 7, Some 5 else None, None in
  exercise_token_usage ~cache_evidence:(None, read) ~cache_priced:valid
    ?rejected_charge:(if valid then None else Some None) true "Responses terminal usage"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    body (if valid then [ input, None ] else [])
;;

let test_inclusive_overflow_and_recovery () =
  let read = Printf.sprintf {|"cache_read_input_tokens":%d|} max_int in
  let invalid_total = {|"cache_creation_input_tokens":-1,"cache_read_input_tokens":5|} in
  let sync fields expected_read =
    let body =
      {|{"id":"id","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":2,|}
      ^ fields ^ "}}"
    in
    exercise_token_usage ~withdrawn:true ~compatibility:None ~cache_evidence:(None, expected_read)
      false "Messages refuses a false denominator" (fun url -> make_config url) body [ None, Some 2 ]
  in
  sync read (Some max_int);
  sync invalid_total (Some 5);
  sync (Printf.sprintf
    {|"cache_creation":{"ephemeral_5m_input_tokens":%d,"ephemeral_1h_input_tokens":1}|} max_int) None;
  let too_many = Printf.sprintf {|"cache_creation_input_tokens":%d|} max_int in
  exercise_anthropic_writes ~start:{|"cache_creation_input_tokens":0|}
    ~update:too_many ~total:max_int ~priced:false ~withdrawn:true ();
  exercise_anthropic_writes ~start:too_many
    ~update:{|"cache_creation_input_tokens":2|} ~total:2 ~priced:true ()
;;

let test_late_rejected_cache_write () =
  let run before terminal write tokens =
    let delta fields =
      {|event: message_delta
data: {"type":"message_delta","delta":{},"usage":{|} ^ fields ^ "}}\n\n"
    in
    let body =
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":0,"cache_read_input_tokens":5,"cache_creation_input_tokens":0}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

|} ^ String.concat "" (List.map delta before) ^
      {|event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2|} ^
      terminal ^ "}}\n\n" ^ {|event: message_stop
data: {"type":"message_stop"}

|}
    in
    exercise_token_usage ~cache_evidence:(Some write, Some 10)
      ~withdrawn:(Option.is_none tokens) ~cache_priced:(Option.is_some tokens)
      ~compatibility:(Option.map (fun n -> n, 2) tokens)
      true "invalid write after a measured zero" (fun url -> make_config url)
      body [tokens, Some 2]
  in
  let invalid = {|"cache_read_input_tokens":10,"cache_creation_input_tokens":-1|} in
  run [] ("," ^ invalid) 0 None;
  run [invalid] "" 0 None;
  run [invalid] {|,"cache_read_input_tokens":10|} 0 None;
  run [invalid] {|,"cache_creation_input_tokens":2|} 2 (Some 12);
  run [invalid] {|,"cache_creation_input_tokens":0|} 0 (Some 10)
;;

let test_corrected_anthropic_write () =
  exercise_anthropic_writes ~start:{|"cache_creation_input_tokens":-1|}
    ~update:{|"cache_creation_input_tokens":10|} ~total:10 ~priced:true ()
;;

let test_rejected_anthropic_write () =
  exercise_anthropic_writes ~start:{|"cache_creation_input_tokens":-1|}
    ~update:{|"cache_creation_input_tokens":-1|} ~total:0 ~reported:None ~priced:false ~withdrawn:true ()
;;

let test_raw_anthropic_write_rejection () =
  let module Usage = Provider_http_codec.Token_usage in
  let codec = Provider_http_codec.anthropic_messages in
  let run previous =
    let acc = Complete_stream_acc.create_stream_acc () in
    let observation = ref Usage.empty in
    let feed kind raw =
      let json = Yojson.Safe.from_string raw in
      (match kind with
       | "message_start" ->
         observation := Usage.observe codec !observation (Yojson.Safe.Util.member "message" json)
       | "message_delta" -> observation := Usage.observe codec !observation json
       | _ -> ());
      List.iter (Complete_stream_acc.accumulate_event acc)
        (Streaming.parse_sse_events (Some kind) raw)
    in
    let initial = match previous with
      | None -> ""
      | Some n -> Printf.sprintf {|,"cache_creation_input_tokens":%d|} n
    in
    feed "message_start"
      ({|{"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"output_tokens":1,"cache_read_input_tokens":5|}
       ^ initial ^ "}}}");
    feed "content_block_start"
      {|{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}|};
    feed "content_block_delta"
      {|{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}|};
    feed "content_block_stop" {|{"type":"content_block_stop","index":0}|};
    feed "message_delta"
      {|{"type":"message_delta","delta":{},"usage":{"cache_creation_input_tokens":-1}}|};
    feed "message_delta"
      {|{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}|};
    feed "message_stop" {|{"type":"message_stop"}|};
    let replay = match Complete_stream_acc.finalize_stream_acc acc with
      | Ok response -> response
      | Error _ -> fail "raw Messages replay failed"
    in
    let http = Usage.attach codec !observation { replay with telemetry = None } in
    List.iter (fun (path, (response : Types.api_response)) ->
      let telemetry = Option.get response.telemetry in
      let reported = Option.get telemetry.reported_cache_usage in
      check (option int) (path ^ " last write remains diagnostic") previous
        reported.cache_creation_input_tokens;
      check (option int) (path ^ " independent read") (Some 5) reported.cache_read_input_tokens;
      check (option int) (path ^ " invalid inclusive input") None
        (Types.reported_tokens response).reported_input_tokens;
      check (option int) (path ^ " independent output") (Some 2)
        (Types.reported_tokens response).reported_output_tokens;
      check bool (path ^ " rejected total") true
        (match Types.cache_partition ~input_tokens:None response.telemetry with
         | Cache_rejected _ -> true
         | Cache_reported _ | Cache_unreported -> false);
      check (option int) (path ^ " no attributed write") None
        (Types.attributed_cache_usage response).cache_creation_input_tokens;
      check (option bool) (path ^ " no hit") None (Types.cache_hit response);
      check bool (path ^ " no subtotal") true (Option.is_none (Usage.subtotal response))
    ) [ "raw", replay; "HTTP", http ]
  in
  List.iter run [ None; Some 0; Some 7 ]
;;

let test_split_anthropic_lifetimes () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":7}|}
    ~total:12 ~priced:true (5, 7)
;;

let test_new_anthropic_lifetimes () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":0|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":7}|}
    ~total:12 ~priced:true (5, 7)
;;

let cache_write_snapshot = {|"cache_creation_input_tokens":10|}

let invalid_cache_bucket = {|"cache_creation":{"ephemeral_1h_input_tokens":-1}|}

let masked_lifetimes =
  [ {|"cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":-1}|},
    {|"cache_creation":{"ephemeral_1h_input_tokens":0}|}, (10, 0)
  ; {|"cache_creation":{"ephemeral_5m_input_tokens":-1,"ephemeral_1h_input_tokens":10}|},
    {|"cache_creation":{"ephemeral_5m_input_tokens":0}|}, (0, 10) ]

let test_cache_write_price_sync () =
  let directly ?(total = Some 10) fields priced =
    let body =
      {|{"id":"id","type":"message","model":"m","role":"assistant","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":2,|}
      ^ fields ^ "}}"
    in
    let input = 3 + Option.value total ~default:0 in
    exercise_token_usage ~cache_priced:priced ~cache_evidence:(total, None)
      ~compatibility:(Some (input, 2)) false "Anthropic lifetime"
      (fun url -> make_config url) body [ Some input, Some 2 ]
  in
  directly cache_write_snapshot true;
  directly ~total:None {|"cache_creation_input_tokens":null,"cache_creation":null|} true;
  directly ~total:(Some 0) {|"cache_creation_input_tokens":0,"cache_creation":null|} true;
  directly (cache_write_snapshot ^ {|,"cache_creation":null|}) true;
  directly {|"cache_creation_input_tokens":null,"cache_creation":{"ephemeral_5m_input_tokens":10}|} true;
  List.iter (fun (fields, _, _) -> directly (cache_write_snapshot ^ "," ^ fields) false)
    masked_lifetimes;
  directly (cache_write_snapshot ^ "," ^ invalid_cache_bucket) false;
  directly (cache_write_snapshot ^ {|,"cache_creation":{"ephemeral_5m_input_tokens":null}|}) false
;;

let test_cache_write_price_start () =
  exercise_anthropic_lifetimes
    ~start:(cache_write_snapshot ^ "," ^ invalid_cache_bucket)
    ~update:cache_write_snapshot ~total:10 ~priced:false (0, 0)
;;

let test_full_bucket_in_start () =
  List.iter (fun (fields, recovery, lifetimes) ->
    let start = cache_write_snapshot ^ "," ^ fields in
    let run update priced =
      exercise_anthropic_lifetimes ~start ~update ~total:10 ~priced lifetimes in
    run start false;
    run cache_write_snapshot false;
    run recovery true)
    masked_lifetimes
;;

let test_full_bucket_in_update () =
  List.iter (fun (fields, recovery, lifetimes) ->
    let update = cache_write_snapshot ^ "," ^ fields in
    exercise_anthropic_lifetimes ~start:cache_write_snapshot ~update ~total:10 ~priced:false lifetimes;
    exercise_anthropic_lifetimes ~start:cache_write_snapshot ~middle:[ update ] ~update:recovery
      ~total:10 ~priced:true lifetimes)
    masked_lifetimes
;;

let test_subtotal_before_invalid_snapshot () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":10}|}
    ~update:(cache_write_snapshot ^ "," ^ invalid_cache_bucket) ~total:10 ~priced:false (10, 0)
;;

let test_cache_write_price_delta () =
  exercise_anthropic_lifetimes ~start:cache_write_snapshot
    ~update:invalid_cache_bucket ~total:10 ~priced:false (0, 0);
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":10,"cache_creation":{"ephemeral_1h_input_tokens":10}|}
    ~update:invalid_cache_bucket ~total:10 ~priced:true (0, 10)
;;

let test_contradictory_anthropic_lifetimes () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":0|}
    ~update:{|"cache_creation_input_tokens":10,"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":2}|}
    ~total:10 ~priced:false (5, 2)
;;

let test_partial_lifetime_preserves_total () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":10,"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":2}|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~total:10 ~priced:false (5, 2);
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":10|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":-1}|}
    ~total:10 ~priced:false (5, 0)
;;

let test_invalid_lifetime_preserves_subtotal () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":-1}|}
    ~total:5 ~priced:false ~withdrawn:true (5, 0)
;;

let test_fresh_lifetimes_after_flat_count () =
  let refresh middle =
    exercise_anthropic_lifetimes
      ~start:{|"cache_creation_input_tokens":0|}
      ~middle:[ middle ]
      ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":7}|}
      ~total:12 ~priced:true (5, 7)
  in
  refresh {|"cache_creation":{"ephemeral_5m_input_tokens":5}|};
  refresh {|"cache_creation_input_tokens":-1,"cache_creation":{"ephemeral_5m_input_tokens":5}|}
;;

let test_malformed_lifetime_does_not_rollback_sibling () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~middle:[ {|"cache_creation":{"ephemeral_5m_input_tokens":6,"ephemeral_1h_input_tokens":-1}|} ]
    ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":7}|}
    ~total:13 ~priced:true (6, 7)
;;

let test_valid_lifetimes_after_invalid_flat () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":-1|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":7}|}
    ~total:12 ~priced:true (5, 7)
;;

let test_bad_flat_after_valid_lifetime () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~update:{|"cache_creation_input_tokens":-1|}
    ~total:5 ~priced:false ~withdrawn:true (5, 0)
;;

let openai_bad_bucket =
  {|"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":-1}|}

let chat_writes ~start ~update ~priced =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"prompt_tokens_details":{|}
    ^ start ^ "}}}" ^
    {|

data: {"id":"c","model":"m","choices":[],"usage":{"completion_tokens":2,"prompt_tokens_details":{|}
    ^ update ^ "}}}\n\ndata: [DONE]\n\n"
  in
  exercise_token_usage ~cache_evidence:(Some 10, None) ~cache_priced:priced
    true "Chat cache update" make_openai_config body [ Some 10, Some 2 ]
;;

let test_nullable_cache_writes () =
  let chat fields priced =
    let body =
      {|{"id":"c","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{|}
      ^ fields ^ "}}}"
    in
    exercise_token_usage ~cache_priced:priced false "Chat optional writes"
      make_openai_config body [Some 10, Some 2]
  in
  List.iter (fun fields -> chat fields true)
    [ {|"cache_write_tokens":null,"cache_write_tokens_details":null|}
    ; {|"cache_write_tokens":10,"cache_write_tokens_details":null|}
    ; {|"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":null}|} ];
  List.iter (fun fields -> chat fields false)
    [ {|"cache_write_tokens":null,"cache_write_tokens":null|}
    ; {|"cache_write_tokens_details":null,"cache_write_tokens_details":{}|}
    ; {|"cache_write_tokens":"10"|}
    ; {|"cache_write_tokens_details":{"ttl_12h_tokens":-1}|} ]
;;

let test_nullable_chat_write_stream () =
  let missing = {|"cache_write_tokens":null,"cache_write_tokens_details":null|} in
  chat_writes ~start:{|"cache_write_tokens":10|} ~update:missing ~priced:true;
  chat_writes ~start:openai_bad_bucket ~update:missing ~priced:false;
  chat_writes ~start:missing
    ~update:{|"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":null}|}
    ~priced:true
;;

let test_nullable_anthropic_write_stream () =
  let missing = {|"cache_creation_input_tokens":null,"cache_creation":null|} in
  let full = cache_write_snapshot ^ {|,"cache_creation":{"ephemeral_5m_input_tokens":10}|} in
  exercise_anthropic_lifetimes ~start:missing ~update:full ~total:10 ~priced:true (10, 0);
  exercise_anthropic_lifetimes ~start:full ~middle:[ missing ] ~update:cache_write_snapshot
    ~total:10 ~priced:true (10, 0)
;;

let test_nullable_response_writes () =
  let usage = {|{"input_tokens":12,"output_tokens":3,"input_tokens_details":{"cache_write_tokens":null,"cache_write_tokens_details":null}}|} in
  let body =
    {|{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":|} ^ usage ^ "}"
  in
  let check stream body =
    exercise_token_usage ~cache_priced:true stream "nullable Responses write"
      (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
      body [Some 12, Some 3]
  in
  check false body;
  check true (responses_sse_frame_created ^ responses_sse_frame_text_delta "ok" ^
    "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":" ^ body ^ "}\n\n")
;;

let test_chat_corrected_total () =
  chat_writes ~start:{|"cache_write_tokens":-1|} ~update:{|"cache_write_tokens":10|} ~priced:true
;;

let test_chat_partial_lifetime () =
  chat_writes ~start:openai_bad_bucket
    ~update:{|"cache_write_tokens_details":{"ttl_30m_tokens":10}|} ~priced:false;
  chat_writes ~start:openai_bad_bucket
    ~update:{|"cache_write_tokens_details":{"ttl_12h_tokens":0}|} ~priced:true
;;

let test_responses_initial_lifetimes () =
  let body =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":12,"input_tokens_details":{|}
    ^ openai_bad_bucket ^ "}}}}" ^ "\n\n" ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"output_tokens":3}}}

|}
  in
  exercise_token_usage ~cache_evidence:(Some 10, None) ~cache_priced:false true
    "Responses initial pricing evidence"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    body [ Some 12, Some 3 ]
;;

let test_repeated_malformed_total () =
  let refresh middle update =
    exercise_anthropic_lifetimes
      ~start:{|"cache_creation_input_tokens":-1|}
      ~middle ~update ~total:12 ~priced:true (5, 7)
  in
  let short = {|"cache_creation":{"ephemeral_5m_input_tokens":5}|} in
  let long = {|"cache_creation":{"ephemeral_1h_input_tokens":7}|} in
  let invalid = {|"cache_creation_input_tokens":-1|} in
  refresh [ short; invalid ] long;
  refresh [ invalid ^ "," ^ short ] long;
  List.iter (fun first ->
    exercise_anthropic_lifetimes ~start:invalid ~middle:[first] ~update:(invalid ^ "," ^ short)
      ~total:0 ~reported:None ~priced:false ~withdrawn:true (5, 7))
    [long; invalid ^ "," ^ long];
  let conflict =
    invalid ^ {|,"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":7}|}
  in
  exercise_anthropic_lifetimes ~start:conflict ~update:conflict
    ~total:0 ~reported:None ~priced:false ~withdrawn:true (5, 7)
;;

let test_chat_invalidates_prior_cache_write () =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cache_write_tokens":5}}}

data: {"id":"c","model":"m","choices":[],"usage":{"completion_tokens":2,"prompt_tokens_details":{"cache_write_tokens":-1}}}

data: [DONE]

|} in
  exercise_token_usage ~cache_evidence:(None, None) ~cache_priced:false true "invalid Chat write"
    make_openai_config body [ Some 10, Some 2 ]
;;

let test_anthropic_cache_observations () =
  let body =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}

event: message_stop
data: {"type":"message_stop"}

|}
  in
  exercise_token_usage ~cache_evidence:(None, None) true "Anthropic cache omitted"
    (fun url -> make_config url) body [ Some 3, Some 2 ];
  exercise_token_usage ~cache_evidence:(Some 0, Some 0) true "Anthropic cache miss"
    (fun url -> make_config url) (anthropic_sse_response "ok") [ Some 10, Some 5 ]
;;

let test_split_gemini_usage () =
  let body =
    {|data: {"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]}}],"usageMetadata":{"promptTokenCount":5,"cachedContentTokenCount":2,"toolUsePromptTokenCount":2,"thoughtsTokenCount":3}}

data: {"candidates":[{"content":{"role":"model","parts":[{"text":"."}]},"finishReason":"STOP"}],"usageMetadata":{"candidatesTokenCount":4,"totalTokenCount":14}}

|}
  in
  exercise_token_usage ~reasoning:3 ~cache:2 ~compatibility:(Some (7, 7))
    true "Gemini sparse terminal" gemini_observation_config body [ Some 7, Some 7 ]
;;

let test_gemini_checked_totals () =
  let frame ~last fields =
    let finish = if last then {|,"finishReason":"STOP"|} else "" in
    Printf.sprintf
      {|{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]}%s}],"usageMetadata":{%s}}|}
      finish fields
  in
  let sse ~last fields = "data: " ^ frame ~last fields ^ "\n\n" in
  let first = sse ~last:false and stop = sse ~last:true in
  let prompt = Printf.sprintf
      {|"promptTokenCount":%d,"cachedContentTokenCount":%d,"candidatesTokenCount":2|}
      max_int max_int in
  let tool = {|"toolUsePromptTokenCount":1|} in
  let output = Printf.sprintf
      {|"promptTokenCount":10,"cachedContentTokenCount":5,"candidatesTokenCount":%d|}
      max_int in
  let thought = {|"thoughtsTokenCount":1|} in
  let for_both base extra run =
    run false (frame ~last:true (base ^ "," ^ extra));
    run true (first base ^ stop extra)
  in
  for_both prompt tool (fun stream body ->
    exercise_token_usage ~cache_evidence:(None, Some max_int) ~attributed_cache:(None, None)
      ~withdrawn:true ~compatibility:None stream "Gemini unrepresentable input"
      gemini_observation_config body [ None, Some 2 ]);
  for_both output thought (fun stream body ->
    exercise_token_usage ~cache_evidence:(None, Some 5) ~attributed_cache:(None, None)
      ~output_withdrawn_for_input:10 ~reasoning:1 ~compatibility:None stream "Gemini unrepresentable output"
      gemini_observation_config body [ Some 10, None ]);
  for_both {|"cachedContentTokenCount":20|} {|"candidatesTokenCount":2|} (fun stream body ->
    exercise_token_usage ~cache_evidence:(None, Some 20) ~attributed_cache:(None, None)
      ~withdrawn:true ~compatibility:None stream "Gemini cache without a prompt"
      gemini_observation_config body [ None, Some 2 ]);
  (* Even when both directions fit, their sum may not. It cannot prove a mismatch. *)
  let correction = {|"toolUsePromptTokenCount":0,"totalTokenCount":17,"cachedContentTokenCount":null|} in
  let full = Some max_int, Some 2 in
  exercise_token_usage ~cache_evidence:(None, Some max_int) ~attributed_cache:(None, Some max_int)
    ~deltas:[ full; (None, Some 2); full ] ~compatibility:(Some (max_int, 2))
    true "Gemini recovers only after a valid update" gemini_observation_config
    (first prompt ^ first tool ^ stop correction) [ full ];
  let corrected_output = {|"candidatesTokenCount":2,"totalTokenCount":13|} in
  exercise_token_usage ~cache_evidence:(None, Some 5) ~attributed_cache:(None, Some 5)
    ~deltas:[ (Some 10, Some max_int); (Some 10, None); (Some 10, Some 3) ]
    ~reasoning:1 ~compatibility:(Some (10, 3))
    true "Gemini retains thoughts across output correction" gemini_observation_config
    (first output ^ first thought ^ stop corrected_output) [ Some 10, Some 3 ]
;;

let test_replaced_ollama_usage () =
  let run ?reported_cache ?cache_evidence ?decode_rate ?deltas label fields compatibility expected =
    let body =
      {|{"model":"qwen3:8b","done":false,"message":{"role":"assistant","content":"ok"},"prompt_eval_count":5,"eval_count":2,"eval_duration":1000000000,"prompt_eval_cached_count":2}
{"model":"qwen3:8b","done":true,"done_reason":"stop","message":{"role":"assistant","content":"."},|}
      ^ fields ^ "}\n"
    in
    exercise_token_usage ?reported_cache ?cache_evidence ?decode_rate ?deltas ~compatibility true label
      (fun base_url -> Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" ~base_url ())
      body expected
  in
  run ~decode_rate:None "invalid last reading replaces earlier counters" {|"eval_count":-1|} None [];
  List.iter (fun fields ->
    run ~decode_rate:None ("unusable cache reading " ^ fields) fields None [])
    [ {|"timings":{"cache_n":-1}|}
    ; {|"prompt_eval_cached_count":null|}
    ; {|"cached_tokens":0.25|}
    ; {|"cache_n":3,"cache_n":3|}
    ; {|"prompt_tokens_details":{"cached_tokens":"7"}|}
    ; {|"timings":{"cache_n":4},"timings":{}|}
    ; {|"timings":{},"timings":{"cache_n":4}|}
    ; {|"prompt_tokens_details":{},"prompt_tokens_details":{"cached_tokens":4}|}
    ; {|"cache_n":2,"timings":{"cache_n":3}|}
    ; {|"cache_n":2,"prompt_eval_cached_count":2|}
    ];
  run ~reported_cache:2 "an envelope alone has no cache observation"
    {|"timings":{},"timings":{},"prompt_tokens_details":null|} (Some (5, 2))
    [ Some 5, Some 2 ];
  run ~reported_cache:4 "matching cache aliases count once"
    {|"prompt_eval_count":5,"cached_tokens":4,"prompt_tokens_details":{"cached_tokens":4}|}
    (Some (5, 0)) [ Some 5, None ];
  run ~deltas:[ Some 0, Some 0 ] "explicit terminal zero"
    {|"prompt_eval_count":0,"eval_count":0|} (Some (0, 0)) [ Some 0, Some 0 ];
  run ~deltas:[ None, Some 0 ] "only output is explicitly zero"
    {|"eval_count":0|} (Some (0, 0)) [ None, Some 0 ];
  run ~deltas:[ Some 0, None ] "only input is explicitly zero"
    {|"prompt_eval_count":0|} (Some (0, 0)) [ Some 0, None ];
  run ~reported_cache:2 "a timing is not a token reading" {|"eval_duration":20000000|} (Some (5, 2))
    [ Some 5, Some 2 ];
  run ~cache_evidence:(None, Some 8) "a cache reading cannot supply a total"
    {|"timings":{"cache_n":8}|} None [];
  run "a zero cache reading also replaces earlier counters"
    {|"timings":{"cache_n":0}|} None [];
  run ~cache_evidence:(None, Some 8) "only the explicit output is measured"
    {|"timings":{"cache_n":8},"eval_count":0|} None [ None, Some 0 ]
;;

let test_split_responses_usage () =
  let body =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":7}}}

|} ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"output_tokens":3}}}

|}
  in
  exercise_token_usage ~cache_evidence:(None, None) ~compatibility:(Some (7, 3)) true "Responses sparse terminal"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    body [ Some 7, Some 3 ]
;;

let test_reported_token_directions stream () =
  let exercise = exercise_token_usage stream in
  let chat usage =
    if stream then
      {|data: {"id":"c","model":"wire","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"wire","choices":[],"usage":|} ^ usage ^ "}\n\ndata: [DONE]\n\n"
    else
      {|{"id":"c","model":"wire","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":|}
      ^ usage ^ "}"
  in
  List.iter (fun (label, fields, expected) ->
    exercise label make_openai_config (chat fields) expected)
    [ "partial", {|{"completion_tokens":4}|}, [ None, Some 4 ]
    ; "cost only", {|{"cost":0.2}|}, []
    ; "both zero", {|{"input_tokens":0,"output_tokens":0}|}, [ Some 0, Some 0 ]
    ; "equal aliases", {|{"prompt_tokens":1,"input_tokens":1}|}, [ Some 1, None ]
    ; "disagreeing aliases", {|{"prompt_tokens":1,"input_tokens":8,"output_tokens":0}|}, [ None, Some 0 ]
    ; "repeated key", {|{"input_tokens":1,"input_tokens":1,"output_tokens":9}|}, [ None, Some 9 ]
    ; "negative", {|{"prompt_tokens":-1,"completion_tokens":0,"completion_tokens_details":{"reasoning_tokens":-1}}|}, [ None, Some 0 ]
    ];
  exercise "GLM" glm_config (chat {|{"prompt_tokens":0}|}) [ Some 0, None ];
  let response =
    {|{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":5,"output_tokens_details":{"reasoning_tokens":-1}}}|}
  in
  let responses = if stream then
      responses_sse_frame_created ^ responses_sse_frame_text_delta "ok"
      ^ "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":" ^ response ^ "}\n\n"
    else response in
  exercise "Responses"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    responses [ Some 5, None ];
  let ollama = Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" in
  let done_chunk fields =
    {|{"model":"qwen3:8b","done":true,"done_reason":"stop","message":{"role":"assistant","content":"ok"},|}
    ^ fields ^ "}\n" in
  let local label fields expected =
    exercise label (fun base_url -> ollama ~base_url ()) (done_chunk fields) expected in
  local "Ollama zero" {|"prompt_eval_count":0,"eval_count":0|} [ Some 0, Some 0 ];
  local "Ollama partial" {|"eval_count":0|} [ None, Some 0 ];
  local "Ollama cache" {|"prompt_eval_count":5,"timings":{"cache_n":8}|} [ Some 13, None ];
  let gemini =
    {|{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5,"toolUsePromptTokenCount":2}}|}
  in
  exercise "Gemini" gemini_observation_config (if stream then "data: " ^ gemini ^ "\n\n" else gemini)
    [ Some 7, None ];
  if stream then (
    exercise "Anthropic" (fun url -> make_config url) (anthropic_sse_response "ok")
      [ Some 10, Some 5 ];
    exercise "Anthropic missing start output" (fun url -> make_config url)
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":2}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

event: message_stop
data: {"type":"message_stop"}

|} [ Some 5, None ])
  else
    exercise "Anthropic" (fun url -> make_config url)
      {|{"id":"id","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":-1,"cache_read_input_tokens":2}}|}
      [ Some 5, None ]
;;

let test_ollama_unmeasured_totals () =
  let config base_url =
    Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" ~base_url ()
  in
  let exercise stream (label, prompt, field, read) =
    let body = Yojson.Safe.to_string (`Assoc
        [ "model", `String "qwen3:8b"; "done", `Bool true; "done_reason", `String "stop"
        ; "message", `Assoc [ "role", `String "assistant"; "content", `String "ok" ]
        ; "prompt_eval_count", `Int prompt; field, `Int read; "eval_count", `Int 2 ])
      ^ (if stream then "\n" else "") in
    exercise_token_usage ~cache_evidence:(None, Some read) ~attributed_cache:(None, None)
      ~withdrawn:true ~compatibility:None stream label config body [ None, Some 2 ]
  in
  List.iter (fun case -> exercise false case; exercise true case)
    [ "invalid native count", -1, "prompt_eval_cached_count", 200
    ; "invalid exclusive count", -1, "cache_n", 200
    ; "overflowing exclusive input", 1, "cache_n", max_int ];
  List.iter (fun stream ->
    let check label fields =
      let body =
        {|{"model":"qwen3:8b","done":true,"done_reason":"stop","message":{"role":"assistant","content":"ok"},"prompt_eval_count":11,"eval_count":2,|}
        ^ fields ^ "}" ^ (if stream then "\n" else "")
      in
      exercise_token_usage ~cache_evidence:(None, None) ~attributed_cache:(None, None)
        ~withdrawn:true ~compatibility:None stream label config body [ None, Some 2 ]
    in
    check "unusable exclusive count" {|"cache_n":-1|};
    check "conflicting count conventions" {|"prompt_eval_cached_count":5,"cache_n":5|})
    [ false; true ]
;;

let test_ollama_kv_cache_telemetry_sync_and_stream () =
  let cases =
    [ "native prefix hit", 11, ["prompt_eval_cached_count", `Int 8], 11, Some 8, Some 3
    ; "native full hit", 11, ["prompt_eval_cached_count", `Int 11], 11, Some 11, Some 0
    ; "reported zero", 11, ["prompt_eval_cached_count", `Int 0], 11, Some 0, Some 11
    ; "unreported cache", 11, [], 11, None, Some 11
    ; "invalid native read preserves total", 11, ["prompt_eval_cached_count", `Int (-1)], 11, None, None
    ; "overstated native read", 11, ["prompt_eval_cached_count", `Int 20], 11, Some 20, None
    ; "read on empty input", 0, ["cached_tokens", `Int 20], 0, Some 20, None
    ; "largest exclusive sum", 1, ["cache_n", `Int (max_int - 1)], max_int, Some (max_int - 1), Some 1
    ; "llama.cpp timings", 50, ["timings", `Assoc ["cache_n", `Int 120]], 170, Some 120, Some 50
    ; "compatible inclusive count", 100, ["prompt_tokens_details", `Assoc ["cached_tokens", `Int 60]], 100, Some 60, Some 40
    ] in
  let exercise stream (label, wire_count, cache_fields, total, cached, evaluated) =
    Eio_main.run (fun env ->
      try Eio.Switch.run (fun sw ->
        let terminal = Yojson.Safe.to_string (`Assoc
          ([ "model", `String "qwen3:8b"; "done", `Bool true; "done_reason", `String "stop"
           ; "message", `Assoc ["role", `String "assistant"; "content", `String "ok"]
           ; "prompt_eval_count", `Int wire_count; "prompt_eval_duration", `Int 400_000_000
           ; "eval_count", `Int 15; "eval_duration", `Int 300_000_000 ] @ cache_fields)) in
        let body =
          if stream then
            {|{"model":"qwen3:8b","message":{"role":"assistant","content":"hi"},"done":false}|}
            ^ "\n" ^ terminal ^ "\n"
          else terminal in
        let endpoint = start_mock_server ~sw ~net:env#net body in
        let config = Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" ~base_url:endpoint () in
        let delta = ref None and prefill = ref None in
        let replay = Complete_stream_acc.create_stream_acc () in
        let outcome =
          if stream then
            Complete.complete_stream ~net:env#net ~config ~messages
              ~on_telemetry:(function
                | Telemetry_event.Prefill_complete { prompt_eval_tokens; cache_hit; _ } ->
                  prefill := Some (prompt_eval_tokens, cache_hit)
                | _ -> ())
              ~on_event:(fun event ->
                Complete_stream_acc.accumulate_event replay event;
                match event with
                | Types.MessageDelta { usage = Some u; _ } -> delta := Some (u.input_tokens, u.cache_read_input_tokens)
                | _ -> ()) ()
          else Complete.complete ~net:env#net ~config ~messages () in
        (match outcome.Llm_provider.Completion_outcome.result with
         | Error _ -> failf "ollama %s failed" label
         | Ok resp ->
           let usage = match resp.Types.usage with Some u -> u | None -> fail (label ^ " missing usage") in
           check int (label ^ " total input") total usage.input_tokens;
           check int (label ^ " cached input") (Option.value ~default:0 cached) usage.cache_read_input_tokens;
           check int (label ^ " output") 15 usage.output_tokens;
           check (option int) (label ^ " reported cache") cached (Types.reported_cache_read_input_tokens resp);
           let verify source response =
             let valid = Option.for_all (fun n -> n <= total) cached in
             let accepted = if valid then cached else None in
             check (option int) (label ^ source ^ " cache attributable to input") accepted
               (Types.attributed_cache_usage response).cache_read_input_tokens;
             check (option bool) (label ^ source ^ " hit") (Option.map (fun n -> n > 0) accepted)
               (Types.cache_hit response);
             check bool (label ^ source ^ " subtotal") valid
               (Option.is_some (Provider_http_codec.Token_usage.subtotal response))
           in
           verify " response" resp;
           if stream then (
             match Complete_stream_acc.finalize_stream_acc replay with
             | Ok response -> verify " replay" response
             | Error _ -> fail (label ^ " event replay failed"));
           let timings = match Option.bind resp.Types.telemetry (fun t -> t.Types.timings) with
             | Some t -> t | None -> fail (label ^ " missing timings") in
           check (option int) (label ^ " fresh prefill tokens") evaluated timings.prompt_n;
           check (option int) (label ^ " cache timing") cached timings.cache_n;
           check (option (float 0.000001)) (label ^ " prefill tokens per second")
             (Option.map (fun n -> float_of_int n /. 0.4) evaluated) timings.prompt_per_second;
           if stream then (
             check (option (pair (option int) (option int))) (label ^ " usage delta")
               (Some (Some total, cached)) !delta;
             check (option (pair int (option bool))) (label ^ " prefill event")
               (Option.map (fun n -> n, Option.map (fun c -> c > 0) cached) evaluated) !prefill));
        Eio.Switch.fail sw Exit)
      with Exit -> ()) in
  List.iter (fun case -> exercise false case; exercise true case) cases
;;

let suites =
  [ ( "gaps and identity"
    , [ test_case "gap summary matches the dispatched intervals" `Quick test_exact_gap_summary
      ; test_case "one gap beyond the sample limit" `Quick (test_sampled_gap_summary 1)
      ; test_case "long stream reports sampled gaps and exact peak" `Quick
            (test_sampled_gap_summary Telemetry_event.stream_gap_capacity)
      ; test_case "backwards gaps" `Quick (test_stream_clock_discontinuity `Backwards)
      ; test_case "gap recovery" `Quick (test_stream_clock_discontinuity `Recovery)
      ; test_case "first token with no clock" `Quick (test_stream_clock_discontinuity `Missing_first)
      ; test_case "Ollama stream model" `Quick test_ollama_stream_model
      ; test_case "chat stream model" `Quick test_chat_stream_model
      ; test_case "a pure timing frame cannot choose response identity" `Quick
            test_timing_only_frame_does_not_start_an_answer
      ; test_case "a repeated invalid total cannot erase a lifetime update" `Quick
            test_repeated_malformed_total
      ; test_case "conflicting stream model" `Quick test_conflicting_stream_model
      ; test_case "ambiguous chat model" `Quick test_ambiguous_chat_model
      ; test_case "empty choice model" `Quick test_empty_choice_model
      ; test_case "ambiguous Ollama model" `Quick test_ambiguous_ollama_model
      ; test_case "Responses terminal model" `Quick test_terminal_response_model
      ] )
  ; ( "cache lifetimes"
    , [ test_case "sparse cache timing" `Quick test_sparse_timing_observations
      ; test_case "prefill explicit miss" `Quick test_prefill_explicit_miss
      ; test_case "sparse cache lifetimes" `Quick test_split_anthropic_lifetimes
      ; test_case "cumulative cache" `Quick test_cumulative_anthropic_cache
      ; test_case "new breakdown replaces older total" `Quick test_new_anthropic_lifetimes
      ; test_case "invalid cache lifetime on a sync response" `Quick test_cache_write_price_sync
      ; test_case "invalid cache lifetime on stream start" `Quick test_cache_write_price_start
      ; test_case "invalid cache lifetime on a later frame" `Quick test_cache_write_price_delta
      ; test_case "conflicting lifetimes keep spend unknown" `Quick test_contradictory_anthropic_lifetimes
      ; test_case "partial lifetime preserves total" `Quick test_partial_lifetime_preserves_total
      ; test_case "an allocated total cannot hide a rejected initial lifetime" `Quick test_full_bucket_in_start
      ; test_case "an allocated total cannot hide a rejected lifetime update" `Quick test_full_bucket_in_update
      ; test_case "a subtotal cannot validate a malformed snapshot" `Quick test_subtotal_before_invalid_snapshot
      ; test_case "invalid lifetime preserves subtotal" `Quick test_invalid_lifetime_preserves_subtotal
      ; test_case "both updated lifetimes replace flat count" `Quick test_fresh_lifetimes_after_flat_count
      ; test_case "invalid lifetime keeps the sibling update" `Quick test_malformed_lifetime_does_not_rollback_sibling
      ; test_case "a start alone distinguishes cache zero from absence"
            `Quick test_anthropic_start_only_cache_evidence
      ; test_case "a repeated Anthropic start cannot roll back newer usage"
            `Quick test_repeated_anthropic_prelude
      ; test_case "equal flat counters cannot hide different start evidence"
            `Quick test_prelude_conflicting_cache_evidence
      ; test_case "OpenAI keeps charges independent from conflicting counts" `Quick test_openai_rejected_counters
      ; test_case "Chat counter withdrawal and recovery" `Quick test_chat_counter_recovery
      ; test_case "Chat duplicated terminal usage withdraws obsolete writes"
            `Quick test_chat_ambiguous_terminal_usage
      ; test_case "Responses rejects a malformed terminal reading" `Quick
            (test_responses_terminal_cache ~usage:{|"usage":false|} ~valid:false)
      ; test_case "Responses rejects a duplicated terminal reading" `Quick
            (test_responses_terminal_cache ~usage:{|"usage":null,"usage":{}|} ~valid:false)
      ; test_case "Responses preserves cache on a null terminal reading" `Quick
            (test_responses_terminal_cache ~usage:{|"usage":null|} ~valid:true)
      ; test_case "a corrected flat write replays without a rejection"
            `Quick test_corrected_anthropic_write
      ; test_case "a later rejected write withdraws an earlier hit until corrected"
            `Quick test_late_rejected_cache_write
      ; test_case "inclusive input can be withdrawn and recovered" `Quick test_inclusive_overflow_and_recovery
      ; test_case "rejected writes do not replay as reported zero"
            `Quick test_rejected_anthropic_write
      ; test_case "Messages replay keeps the prior raw write without authorizing it"
            `Quick test_raw_anthropic_write_rejection
      ; test_case "lifetimes replace invalid flat count" `Quick test_valid_lifetimes_after_invalid_flat
      ; test_case "a valid Chat total replaces a rejected total" `Quick test_chat_corrected_total
      ; test_case "Chat reconciles lifetimes independently" `Quick test_chat_partial_lifetime
      ; test_case "Responses retains initial lifetime evidence" `Quick test_responses_initial_lifetimes
      ; test_case "nullable cache writes agree with omission" `Quick test_nullable_cache_writes
      ; test_case "nullable Chat writes preserve preceding evidence" `Quick test_nullable_chat_write_stream
      ; test_case "nullable Anthropic writes preserve preceding evidence" `Quick test_nullable_anthropic_write_stream
      ; test_case "nullable Responses writes still price" `Quick test_nullable_response_writes
      ; test_case "invalid Chat write removes prior count" `Quick test_chat_invalidates_prior_cache_write
      ; test_case "invalid flat preserves evidence and withdraws the input" `Quick test_bad_flat_after_valid_lifetime
      ; test_case "sync cache observations" `Quick (test_chat_cache_observations false)
      ; test_case "stream cache observations" `Quick (test_chat_cache_observations true)
      ; test_case "split cache" `Quick test_split_chat_cache
      ; test_case "timing after DONE preserves completed Chat" `Quick test_timing_after_done
      ; test_case "real usage or content after DONE still fails" `Quick test_message_after_done
      ; test_case "last cache evidence reaches replay" `Quick test_last_cache_frame
      ; test_case "Anthropic cache observations" `Quick test_anthropic_cache_observations
      ; test_case "split Gemini token counters" `Quick test_split_gemini_usage
      ; test_case "Gemini exact bounds and independent recovery" `Quick test_gemini_checked_totals
      ] )
  ; ( "totals"
    , [ test_case "Ollama terminal zero" `Quick test_replaced_ollama_usage
      ; test_case "Ollama rejected and overflowing prompts preserve output" `Quick test_ollama_unmeasured_totals
      ; test_case "Responses created usage" `Quick test_split_responses_usage
      ; test_case "reported token directions" `Quick (test_reported_token_directions false)
      ; test_case "reported streaming token directions" `Quick (test_reported_token_directions true)
      ; test_case "direct streaming metrics" `Quick (test_complete_stream_metrics `Direct)
      ; test_case "injected streaming metrics" `Quick (test_complete_stream_metrics `Injected)
      ; test_case "forwarded streaming metrics" `Quick (test_complete_stream_metrics `Forwarded)
      ; test_case
            "OpenAI-compat stream captures llama-server timings"
            `Quick
            test_complete_stream_openai_captures_llama_server_timings
      ; test_case
            "OpenAI-compat split-chunk stream backfills llama-server cache_n"
            `Quick
            test_complete_stream_openai_backfills_llama_timings_cache_n_on_split_chunks
      ; test_case
            "Ollama KV cache telemetry (sync and stream)"
            `Quick
            test_ollama_kv_cache_telemetry_sync_and_stream
      ] )
  ]
