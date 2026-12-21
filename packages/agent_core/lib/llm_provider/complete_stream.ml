(** Streaming HTTP completion implementation.

    Extracted from {!Complete} to keep the entry-point module
    focused on orchestration and retry logic.

    @since 0.205.9 *)

include Complete_common
include Complete_sampling

let emit_stream_event on_event evt =
  try on_event evt with
  | exn ->
    Reserved_exn.reraise_if_reserved exn;
    Diag.warn
      "complete_stream"
      "stream event callback raised: %s"
      (Printexc.to_string exn)
;;

let stream_error_event = function
  | Types.Stream_provider_error { message; error_type; provider_status; report; raw } ->
    Types.SSEError { message; error_type; provider_status; report; raw }
  | Types.Stream_parse_failed { reason; raw } ->
    Types.SSEParseFailed { reason; raw }
  | Types.Stream_ndjson_parse_failed { reason; raw } ->
    Types.NDJSONParseFailed { reason; raw }
  | Types.Stream_incomplete { reason } -> Types.StreamIncomplete { reason }
  | Types.Stream_unknown_event { event_type; raw } ->
    Types.SSEUnknownEventType { event_type; raw }
  | Types.Stream_unsupported_part { provider_kind; part; raw } ->
    Types.SSEUnsupportedPart { provider_kind; part; raw }
  | Types.Stream_unsupported_response { provider_kind; response; raw } ->
    Types.SSEUnsupportedResponse { provider_kind; response; raw }
;;

let event_carries_stream_failure = function
  | Types.SSEError _
  | Types.NDJSONError _
  | Types.SSEParseFailed _
  | Types.SSEUndeclaredReasoningMember _
  | Types.NDJSONParseFailed _
  | Types.SSEUnknownEventType _
  | Types.SSEUnsupportedPart _
  | Types.SSEUnsupportedResponse _ -> true
  | Types.Connected
  | Types.MessageStart _
  | Types.ContentBlockStart _
  | Types.ContentBlockDelta _
  | Types.ContentBlockStop _
  | Types.MessageDelta _
  | Types.InlineContentReplay _ | Types.ResponsesOutputItems _ | Types.PromptProgress _
  | Types.MessageStop
  | Types.Ping
  | Types.Timeout _
  | Types.StreamIncomplete _ -> false
;;

let record_streaming_metrics (metrics : Metrics.t) = function
  | Telemetry_event.Streaming_first_chunk { provider; model; ttfrc_ms = Some ttfrc_ms; _ }
    -> Metrics.deliver (fun () ->
         metrics.on_streaming_first_chunk ~provider ~model_id:model ~ttfrc_ms)
  | Telemetry_event.Streaming_first_chunk { ttfrc_ms = None; _ } -> ()
  | Streaming_summary _
  | Thinking_complete _
  | Timeout _
  | Prefill_complete _
  | Wire_observer_failure _ -> ()
;;

let%test "OpenAI-compatible parser preserves a typed provider error" =
  match
    Openai_wire.parse_openai_sse_chunk
      ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
      {|{"error":{"type":"rate_limit_exceeded","message":"slow down"}}|}
  with
  | Openai_wire.Openai_provider_error { message; error_type; _ } ->
    String.equal message "slow down"
    &&
      (match error_type with
      | Some "rate_limit_exceeded" -> true
      | Some _ | None -> false)
  | Openai_wire.Openai_chunk _
  | Openai_wire.Openai_done
  | Openai_wire.Openai_empty
  | Openai_wire.Openai_parse_failed _
  | Openai_wire.Openai_undeclared_reasoning_member _ -> false
;;

let%test "OpenAI-compatible parser classifies the DONE sentinel" =
  match
    Openai_wire.parse_openai_sse_chunk
      ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
      "[DONE]"
  with
  | Openai_wire.Openai_done -> true
  | Openai_wire.Openai_chunk _
  | Openai_wire.Openai_empty
  | Openai_wire.Openai_provider_error _
  | Openai_wire.Openai_parse_failed _
  | Openai_wire.Openai_undeclared_reasoning_member _ -> false
;;

let%test "OpenAI-compatible parser classifies a normal content chunk" =
  match
    Openai_wire.parse_openai_sse_chunk
      ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
      {|{"id":"c","choices":[{"delta":{"content":"hi"}}]}|}
  with
  | Openai_wire.Openai_chunk _ -> true
  | Openai_wire.Openai_done
  | Openai_wire.Openai_empty
  | Openai_wire.Openai_provider_error _
  | Openai_wire.Openai_parse_failed _
  | Openai_wire.Openai_undeclared_reasoning_member _ -> false
;;

let%test "OpenAI-compatible parser reads only the declared reasoning member" =
  (* A catalog row declares where reasoning arrives. Text under the other
     documented member is not read in its place; it surfaces as the typed
     misdeclaration so the row gets corrected (F111). *)
  let parse field =
    Openai_wire.parse_openai_sse_chunk
      ~streaming_reasoning:(Reasoning_dialect.Delta_field "reasoning_content")
      (Printf.sprintf {|{"id":"c","model":"m","choices":[{"delta":{%s}}]}|} field)
  in
  (match parse {|"reasoning":"pondering"|} with
   | Openai_wire.Openai_undeclared_reasoning_member
       { declared = "reasoning_content"; member = "reasoning"; _ } -> true
   | Openai_wire.Openai_undeclared_reasoning_member _
   | Openai_wire.Openai_chunk _
   | Openai_wire.Openai_done
   | Openai_wire.Openai_empty
   | Openai_wire.Openai_provider_error _
   | Openai_wire.Openai_parse_failed _ -> false)
  &&
  match parse {|"reasoning_content":"declared","reasoning":"shadowed"|} with
  | Openai_wire.Openai_chunk chunk -> chunk.delta_reasoning = Some "declared"
  | Openai_wire.Openai_undeclared_reasoning_member _
  | Openai_wire.Openai_done
  | Openai_wire.Openai_empty
  | Openai_wire.Openai_provider_error _
  | Openai_wire.Openai_parse_failed _ -> false
;;

(* Native reasoning dialect and inline content framing are independent axes.
   Only the explicit content contract authorizes parsing reply bytes as tags. *)
let inline_reasoning_enabled = function
  | Capabilities.Think_tags | Capabilities.Think_tags_with_chat_replay -> true
  | Capabilities.No_content_inline_reasoning | Capabilities.Content_chunks -> false
;;

(* Per-provider clean-stream regression guards for the phantom-completion check
   (finalize returns Error when no terminal [stop_reason] was seen -- see
   [Complete_stream_acc.finalize_stream_acc]). Each backend's REAL wire terminal,
   run through its actual parser + converter, must set the terminal flag so a
   clean stream finalizes [Ok] -- never a false truncation. The OpenAI-compat
   OpenAI-compatible parser outcome is converted through one event projection,
   including its terminal sentinel and typed failures. *)
let accumulate_events acc events =
  List.iter (Complete_stream_acc.accumulate_event acc) events
;;

let accumulate_openai_payload acc state payload =
  let events, _telemetry =
    Openai_wire.parse_openai_sse_chunk
      ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
      payload
    |> Streaming.openai_sse_parse_result_to_events state
  in
  accumulate_events acc events
;;

let%test
    "clean stream finalizes Ok: OpenAI-compat finish_reason (covers GLM/Kimi)"
  =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
  accumulate_openai_payload acc st {|{"choices":[{"delta":{},"finish_reason":"stop"}]}|};
  match Complete_stream_acc.finalize_stream_acc acc with
  | Ok _ -> true
  | Error _ -> false
;;

let%test "clean stream finalizes Ok: Anthropic message_delta stop_reason" =
  let acc = Complete_stream_acc.create_stream_acc () in
  (match
     Streaming.parse_sse_event
       (Some "message_delta")
       {|{"delta":{"stop_reason":"end_turn"}}|}
   with
   | Some evt -> Complete_stream_acc.accumulate_event acc evt
   | None -> ());
  match Complete_stream_acc.finalize_stream_acc acc with
  | Ok _ -> true
  | Error _ -> false
;;

let%test "clean stream finalizes Ok: Gemini finishReason" =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"gemini" ~model:"m" () in
  (match
     Gemini_wire.parse_gemini_sse_chunk
       {|{"candidates":[{"content":{"parts":[{"text":"hi"}]},"finishReason":"STOP"}]}|}
   with
   | Gemini_wire.Gemini_chunk chunk ->
     (match Streaming.gemini_chunk_to_events st chunk with
      | Ok (events, _telemetry) -> accumulate_events acc events
      | Error _ -> ())
   | Gemini_wire.Gemini_provider_error _ -> ()
   | Gemini_wire.Gemini_unsupported_part _ -> ()
   | Gemini_wire.Gemini_unsupported_response _ -> ()
   | Gemini_wire.Gemini_parse_failed _ -> ());
  match Complete_stream_acc.finalize_stream_acc acc with
  | Ok _ -> true
  | Error _ -> false
;;

let%test "clean stream finalizes Ok: Ollama done:true" =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"ollama" ~model:"m" () in
  (match
     Ollama_wire.parse_ollama_ndjson_chunk
       {|{"model":"m","done":true,"done_reason":"stop","message":{"role":"assistant","content":""}}|}
   with
   | Ollama_wire.Ollama_chunk chunk ->
     accumulate_events acc (fst (Streaming.ollama_chunk_to_events st chunk))
   | Ollama_wire.Ollama_provider_error _ | Ollama_wire.Ollama_parse_failed _ -> ());
  match Complete_stream_acc.finalize_stream_acc acc with
  | Ok _ -> true
  | Error _ -> false
;;

let%test "Ollama done without reason finalizes typed incomplete" =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"ollama" ~model:"m" () in
  (match
     Ollama_wire.parse_ollama_ndjson_chunk
       {|{"model":"m","done":true,"message":{"role":"assistant","content":"partial"}}|}
   with
   | Ollama_wire.Ollama_chunk chunk ->
     accumulate_events acc (fst (Streaming.ollama_chunk_to_events st chunk))
   | Ollama_wire.Ollama_provider_error _ | Ollama_wire.Ollama_parse_failed _ -> ());
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error (Types.Stream_incomplete { reason = "stream_terminal_without_stop_reason" })
    -> true
  | Error (Types.Stream_provider_error _) | Ok _ | Error (Types.Stream_parse_failed _)
  | Error (Types.Stream_ndjson_parse_failed _) | Error (Types.Stream_incomplete _)
  | Error (Types.Stream_unknown_event _)
  | Error (Types.Stream_unsupported_part _) | Error (Types.Stream_unsupported_response _) -> false
;;

(* Since #57068 the Responses lifecycle is checked at the terminal event: a
   [response.completed] whose [response] carries no [status] is a malformed
   lifecycle fact, not a stream that merely stopped without a stop reason. It
   still fails closed, but as a typed parse failure that carries the offending
   payload. The same event with a [status] is a clean completion. *)
let%test "Responses terminal event without status fails closed as a parse failure" =
  let without_status = {|{"response":{"id":"resp-1","model":"m","output":[]}}|} in
  let with_status =
    {|{"response":{"id":"resp-1","status":"completed","model":"m","output":[]}}|}
  in
  let finalize payload =
    let acc = Complete_stream_acc.create_stream_acc () in
    let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
    let events, _ =
      Streaming.responses_sse_to_events st (Some "response.completed") payload
    in
    accumulate_events acc events;
    Complete_stream_acc.finalize_stream_acc acc
  in
  (match finalize without_status with
   | Error
       (Types.Stream_parse_failed { reason = "malformed_responses_lifecycle:status"; raw })
     when String.equal raw without_status -> true
   | Error (Types.Stream_provider_error _) | Ok _ | Error (Types.Stream_parse_failed _)
   | Error (Types.Stream_ndjson_parse_failed _) | Error (Types.Stream_incomplete _)
   | Error (Types.Stream_unknown_event _)
   | Error (Types.Stream_unsupported_part _) | Error (Types.Stream_unsupported_response _) ->
     false)
  &&
  (match finalize with_status with
   | Ok _ -> true
   | Error _ -> false)
;;

let%test "truncated stream (no terminal stop_reason) finalizes Error, not phantom Ok" =
  let acc = Complete_stream_acc.create_stream_acc () in
  Complete_stream_acc.accumulate_event
    acc
    (Types.ContentBlockStart
       { index = 0; content_type = "text"; tool_id = None; tool_name = None });
  Complete_stream_acc.accumulate_event
    acc
    (Types.ContentBlockDelta { index = 0; delta = Types.TextDelta "partial" });
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error _ -> true
  | Ok _ -> false
;;

(* A [data: [DONE]] sentinel proves transport closure, but cannot invent the
   missing model stop reason. The completion stays fail-closed. *)
let%test "OpenAI-compat [DONE] without finish_reason fails closed" =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
  accumulate_openai_payload
    acc
    st
    {|{"choices":[{"delta":{"content":"hi"},"finish_reason":null}]}|};
  accumulate_openai_payload acc st "[DONE]";
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error (Types.Stream_incomplete { reason = "stream_terminal_without_stop_reason" }) ->
    true
  | Error (Types.Stream_provider_error _) | Ok _ | Error (Types.Stream_parse_failed _)
  | Error (Types.Stream_ndjson_parse_failed _) | Error (Types.Stream_incomplete _)
  | Error (Types.Stream_unknown_event _)
  | Error (Types.Stream_unsupported_part _) | Error (Types.Stream_unsupported_response _) -> false
;;

(* The [DONE] sentinel must not overwrite a real stop_reason that already
   arrived: a [finish_reason: "length"] chunk followed by [data: [DONE]] keeps
   MaxTokens (the sentinel only sets [done_sentinel_seen], which is ignored once
   a stop_reason was received). Guards against the helper turning every
   OpenAI-compat completion into EndTurn. *)
let%test
    "clean stream finalizes Ok: OpenAI-compat finish_reason:length then [DONE] keeps \
     MaxTokens"
  =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
  accumulate_openai_payload
    acc
    st
    {|{"choices":[{"delta":{"content":"hi"},"finish_reason":"length"}]}|};
  accumulate_openai_payload acc st "[DONE]";
  match Complete_stream_acc.finalize_stream_acc acc with
  | Ok resp -> resp.stop_reason = Types.MaxTokens
  | Error _ -> false
;;

(* A provider error remains a typed provider-error event, never [MessageStop]
   or an empty result. The concrete constructor preserves the wire format. *)
let%test "OpenAI-compatible provider error result finalizes Error" =
  let acc = Complete_stream_acc.create_stream_acc () in
  let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
  accumulate_openai_payload
    acc
    st
    {|{"error":{"type":"rate_limit_exceeded","message":"slow down"}}|};
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error _ -> true
  | Ok _ -> false
;;

(* Where a stream stands for the timeout that may end it. Before the first
   output the reader holds a label: waiting for the first frame, waiting for
   a delta after a frame that carried none, or a production a frame named
   before any output (a heartbeat, a block opening). After the first output
   it holds only the production the last named frame left it in. A stall
   before the first output is a [First_token] timeout whatever the label; a
   stall after it is [Stream_idle production]. The first output is also what
   the reader is told through [Http_client.Continue], so the budget that
   fired and the knob in the message come from one fact. Every event
   [Streaming.sse_event_is_first_token_signal] accepts is one
   [classify_chunk_kind] names a production for, so the move to
   [After_first_output] always has a production to carry. *)
type stream_position =
  | Before_first_output of Http_client.stream_idle_state
  | After_first_output of Http_client.stream_production

let stream_position_label = function
  | Before_first_output state -> Http_client.stream_idle_state_to_label state
  | After_first_output production -> Http_client.stream_production_to_label production
;;

let complete_stream_http
      ~sw
      ~net
      ?clock
      ?latency_counter
      ?stream_idle_timeout_s
      ?first_event_timeout_s
      ?body_timeout_s
      ?observe_wire_chunk
      ?capture_id
      ?request_wire_observer
      ?admitted_body
      ?on_http_status
      ?(on_telemetry : (Telemetry_event.t -> unit) option)
      ?(metrics = Metrics.get_global ())
      ?(connection_cache : Http_client.cache option)
      ~(config : Provider_config.t)
      ~(messages : Types.message list)
      ~tools
      ~(on_event : Types.sse_event -> unit)
      ()
  =
  let validation =
    match admitted_body with
    | Some _ -> Ok ()
    | None -> validate_all config
  in
  let request =
    match validation with
    | Error _ as error -> error
    | Ok () ->
      (match admitted_body with
         | None ->
           serialize_final_http_request_unadmitted ~stream:true ~config ~messages ~tools
         | Some admitted_body ->
           if Prepared_completion_request.admitted_body_stream admitted_body
           then
             Ok (Prepared_completion_request.admitted_body_request admitted_body)
           else
             Error
               (Http_client.AcceptRejected
                  { reason =
                      "sync admitted body cannot be dispatched through the streaming path"
                  }))
  in
  match request with
  | Error err ->
    (match admitted_body with
     | Some body ->
       Completion_outcome.after_serialization
         ~request:(Prepared_completion_request.admitted_body_request body)
         (Error err)
     | None -> Completion_outcome.before_serialization (Error err))
  | Ok serialized ->
    ignore sw;
    if requires_non_http_transport config.kind
    then
      Completion_outcome.after_serialization
        ~request:serialized
        (Error
           (Http_client.NetworkError
              { message =
                  Printf.sprintf
                    "%s provider requires a transport"
                    (Provider_config.string_of_provider_kind config.kind)
              ; kind = Unknown
              }))
    else (
      let validate_stream_deadlines () =
        let open Result.Syntax in
        let* _ =
          Http_client.resolve_explicit_deadline
            ~operation:"with_post_stream"
            ~parameter:"connect_timeout_s"
            ~clock
            ~timeout_s:config.connect_timeout_s
        in
        let* _ =
          Http_client.resolve_explicit_deadline
            ~operation:"with_post_stream"
            ~parameter:"first_event_timeout_s"
            ~clock
            ~timeout_s:first_event_timeout_s
        in
        let* _ =
          Http_client.resolve_explicit_deadline
            ~operation:"complete_stream_http"
            ~parameter:"body_timeout_s"
            ~clock
            ~timeout_s:body_timeout_s
        in
        Ok ()
      in
      match validate_stream_deadlines () with
      | Error err -> Completion_outcome.after_serialization ~request:serialized (Error err)
      | Ok () ->
      match Provider_config.resolve_auth_headers config with
      | Error reason ->
        Completion_outcome.after_serialization
          ~request:serialized
          (Error (Http_client.AcceptRejected { reason }))
      | Ok initial_auth_headers ->
        let current_auth_headers = ref initial_auth_headers in
        let allow_initial_auth_retry = Provider_config.can_invalidate_credential config in
        let turn_started_s = Option.map Eio.Time.now clock in
        let resolve_remaining_stream_budgets () =
          let elapsed_s =
            match clock, turn_started_s with
            | Some c, Some started -> Float.max 0.0 (Eio.Time.now c -. started)
            | None, _ | Some _, None -> 0.0
          in
          if Float.compare elapsed_s 0.0 <= 0
          then Ok (first_event_timeout_s, body_timeout_s)
          else (
            let deduct_opt ~knob_name budget_opt =
              match budget_opt with
              | Some b when Float.is_finite b && Float.compare b 0.0 > 0 ->
                let remaining = b -. elapsed_s in
                if Float.compare remaining 0.0 <= 0
                then
                  Error
                    ( knob_name
                    , Printf.sprintf
                        "%s deadline exceeded after %.3fs"
                        knob_name
                        b )
                else Ok (Some remaining)
              | Some _ | None -> Ok budget_opt
            in
            match deduct_opt ~knob_name:"first_event_timeout_s" first_event_timeout_s with
            | Error _ as err -> err
            | Ok eff_first_event ->
              (match deduct_opt ~knob_name:"body_timeout_s" body_timeout_s with
               | Error _ as err -> err
               | Ok eff_body -> Ok (eff_first_event, eff_body)))
        in
        let rec dispatch_stream_once
              ?attempt_latency_counter
              ~allow_cached_fallback
              ~allow_auth_retry
              (serialized : Complete_common.serialized_http_request)
          =
          let http_codec = serialized.Complete_common.http_codec in
          let body_with_stream = serialized.body in
          let url =
            match config.kind with
            | Provider_config.Gemini -> gemini_url ~config ~stream:true
            | Anthropic | Kimi | OpenAI_compat | Ollama | Glm ->
              config.base_url ^ config.request_path
          in
          let observed_wire = ref false in
          let observe_wire_once () =
            if not !observed_wire
            then (
              observed_wire := true;
              (* An admitted body and a body serialized here are observed the same
                 way: these bytes, under this request's capture_id. *)
              observe_pre_dispatch_serialization
                ?request_wire_observer
                ~messages
                (serialization_observation ~capture_id ~config ~stream:true serialized))
          in
          if (not allow_cached_fallback) && not allow_auth_retry
          then observe_wire_once ();
          let requested_at = Unix.gettimeofday () in
          let latency_counter =
            match attempt_latency_counter with
            | Some counter -> counter
            | None -> start_latency_counter ?clock ()
          in
          let ttfrc_ref = ref None in
          (* Agent Core contract — TTFT (Time To First Token) capture.
             [first_token_at_ref] fires on the first chunk that carries a
             non-empty generated delta (text / reasoning / tool-call arg).
             [first_event_at_ref] fires on the very first SSE
             event of any kind — used to derive [prefill_ms] when the
             provider exposes a separable prelude marker
             (e.g. Anthropic [MessageStart] arrives before the first
             [ContentBlockDelta]). *)
          let first_token_at_ref : float option ref = ref None in
          let first_event_at_ref : float option ref = ref None in
          (* Wire-timings side channel. Ollama carries prompt_eval_count /
         eval_count and the four duration fields only on the [done:true]
         line; llama-server (OpenAI-compat SSE) carries a [timings] object
         (including [cache_n], the KV-cache-reused prompt tokens) only on
         the final chunk. stream_acc (which only sees content/tool deltas)
         cannot capture either, so we trap them here and patch the
         finalised response below. *)
          let provider = Provider_registry.provider_name_of_config config in
          let model = config.model_id in
          let active_wire_format =
            match http_codec with
            | Provider_http_codec.Ollama_chat -> Http_client.Ndjson
            | Anthropic_messages
            | Openai_chat
            | Openai_responses
            | Gemini_generate_content
            | Glm_chat -> Http_client.Sse
          in
          let deferred_error_status = ref None in
          let observe_status =
            match on_http_status with
            | Some observe -> observe
            | None -> fun ~provider ~model_id ~status ->
              Metrics.deliver (fun () -> metrics.on_http_status ~provider ~model_id ~status)
          in
          let may_retry_status status =
            (allow_cached_fallback && not (Http_client.is_success_status status))
            || (allow_auth_retry && status = 401)
          in
          let on_response_status status =
            if not (may_retry_status status)
            then (
              observe_wire_once ();
              observe_status ~provider ~model_id:model ~status)
            else deferred_error_status := Some status
          in
      let emit_telemetry evt =
        record_streaming_metrics metrics evt;
        match on_telemetry with
        | Some f -> f evt
        | None -> ()
      in
      let ollama_usage = ref None in
      let stream_timings = ref None in
      let stream_upstream_provider = ref None in
      (* Gemini reports [usageMetadata.totalTokenCount] beside the counts the
         backend folds. The backend carries the disagreement as a value
         ([Gemini_wire.gem_total_token_mismatch]) rather than failing the
         response; this holds the first one the response reported, so a caller
         records it once per response instead of once per chunk. *)
      let stream_total_token_mismatch = ref None in
      let stream_tool_use_prompt_tokens = ref None in
      (* Agent Core contract — stream-lifetime accumulators for the
         [Streaming_summary] variant that fires once at finalize.
         Hoisted out of [body_logic] so exception paths (timeout,
         transport error, SSE wire error) can publish too.
         [summary_published] makes publish_summary idempotent across
         all four paths. *)
      let first_chunk_seen = ref false in
      let chunk_counter = ref 0 in
      let last_chunk_t = ref None in
      let n_thinking = ref 0 in
      let n_answer = ref 0 in
      let n_tool_call_start = ref 0 in
      let n_tool_call_arg_delta = ref 0 in
      let n_tool_call_complete = ref 0 in
      let n_substrate = ref 0 in
      let n_heartbeat = ref 0 in
      let n_done = ref 0 in
      let max_inter_chunk_samples = 4096 in
      let inter_chunk_samples = Array.make max_inter_chunk_samples 0.0 in
      let inter_chunk_sample_count = ref 0 in
      let inter_chunk_total_seen = ref 0 in
      let inter_chunk_max = ref None in
      let terminal_state = ref Telemetry_event.Terminal_done in
      let summary_published = ref false in
      let position = ref (Before_first_output Http_client.Awaiting_first_event) in
      (* Kept apart from [first_token_at_ref], which also needs a latency
         counter. *)
      (* Whether the event being dispatched right now carried production. The
         reader renews the inter-token gap on the [Output] this reports, so a
         keep-alive must not report one: a provider sending nothing but
         heartbeats would otherwise hold the stream for the whole turn. Set
         per event in [project_event] and read once by
         [continue_unless_failed]. *)
      let produced_this_event = ref false in
      (* The last named production moves the position; before the first
         output it is the label a stall is reported under, after it the
         phase. *)
      let produce ~first_token production =
        position
        := (match !position with
            | After_first_output _ -> After_first_output production
            | Before_first_output _ ->
              if first_token
              then After_first_output production
              else Before_first_output (Http_client.Producing production))
      in
      (* [block_kind_at] answers for a stop event, which carries only the
         block's index: closing a tool_use block is a tool call completing,
         closing any other block is that block ending and moves the stream's
         state nowhere. Every Anthropic turn ends with a content_block_stop,
         so a stall after a text block's stop is an idle gap in
         streaming_answer, not one while streaming a tool call. *)
      (* Production is what an inter-token gap measures between. Named over the
         stream's own kinds so a new kind has to say which it is. A heartbeat
         is the provider saying the socket is alive, not the model saying
         anything, and [`Done] ends the stream rather than continuing it. *)
      let kind_is_production = function
        | `Thinking | `Answer | `Tool_call_start | `Tool_call_arg_delta
        | `Tool_call_complete -> true
        | `Skip | `Substrate | `Heartbeat | `Done | `Wire_error _
        | `Provider_reported_error | `Provider_declared_condition | `Capability_mismatch ->
          false
      in
      let classify_chunk_kind ~block_kind_at (evt : Types.sse_event) =
        match evt with
        | Types.MessageStart _ -> `Skip
        | Types.ContentBlockStart { content_type = "tool_use"; _ } -> `Tool_call_start
        | Types.ContentBlockStart _ -> `Substrate
        | Types.ContentBlockDelta { delta = TextDelta _ | TextSnapshot _; _ } -> `Answer
        | Types.ContentBlockDelta { delta = MediaDelta _; _ } -> `Answer
        | Types.ContentBlockDelta { delta = (ThinkingDelta _ | ThinkingSnapshot _); _ } -> `Thinking
        | Types.ContentBlockDelta { delta = ReasoningDetailsDelta _; _ } -> `Thinking
        | Types.ContentBlockDelta { delta = ThinkingSignatureDelta _; _ } -> `Substrate
        | Types.ContentBlockDelta { delta = RedactedThinkingSnapshot _; _ } -> `Substrate
        | Types.ContentBlockDelta { delta = InputJsonDelta _ | InputJsonSnapshot _; _ } ->
          `Tool_call_arg_delta
        | Types.ContentBlockStop { index } ->
          (match block_kind_at index with
           | Some Complete_stream_state.Tool_use_block -> `Tool_call_complete
           | Some
               ( Complete_stream_state.Text_block | Thinking_block | Reasoning_details_block
               | Redacted_thinking_block | Tool_result_block _ | Image_block | Document_block
               | Audio_block | Unknown_block _ )
           | None -> `Skip)
        | Types.MessageDelta _ -> `Skip
        | Types.MessageStop -> `Done
        | Types.InlineContentReplay _ | Types.ResponsesOutputItems _ | Types.PromptProgress _ -> `Skip
        | Types.Ping -> `Heartbeat
        (* A provider-owned error envelope is NOT a wire failure: the response
           satisfied its contract and the provider reported a problem inside
           it. Classifying it as a wire error made the summary contradict the
           [Provider_reported_error] this stream actually returns. *)
        | Types.SSEError { provider_status = None; _ } -> `Provider_reported_error
        (* A provider condition declared in the envelope (429 or 5xx) is
           returned as that [HttpError], not as [Provider_reported_error].
           Its label is named at finalize from the error the stream returns,
           so the summary names that [HttpError] too. *)
        | Types.SSEError { provider_status = Some _; _ } -> `Provider_declared_condition
        | Types.NDJSONError _ -> `Provider_reported_error
        (* [SSEParseFailed] is emitted by format-agnostic producers — the
           Ollama (NDJSON) tool-routing path raises it via
           [Openai_stream_state.resolve_tool_block ~protocol:"ollama"] — so the format
           comes from the stream, not from the variant's legacy name. *)
        | Types.SSEParseFailed _ | Types.SSEUndeclaredReasoningMember _ -> `Wire_error active_wire_format
        (* Event types exist only in SSE; NDJSON has no event field. *)
        | Types.SSEUnknownEventType _ -> `Wire_error Http_client.Sse
        | Types.SSEUnsupportedPart _ -> `Capability_mismatch
        | Types.SSEUnsupportedResponse _ -> `Capability_mismatch
        | Types.NDJSONParseFailed _ -> `Wire_error Http_client.Ndjson
        | Types.Connected -> `Skip
        | Types.Timeout _ -> `Wire_error active_wire_format
        | Types.StreamIncomplete _ -> `Skip
      in
      let percentiles () =
        let n = !inter_chunk_sample_count in
        if n = 0
        then None
        else (
          let sorted = Array.sub inter_chunk_samples 0 n in
          Array.sort Float.compare sorted;
          let nth k = sorted.(max 0 (min (n - 1) k)) in
          let idx q = int_of_float (Float.of_int n *. q) in
          let pmax = Option.value !inter_chunk_max ~default:(nth (n - 1)) in
          Some (nth (idx 0.5), nth (idx 0.95), pmax))
      in
      let publish_summary ~terminal () =
        if not !summary_published
        then (
          summary_published := true;
          let p50, p95, pmax =
            match percentiles () with
            | Some (p50, p95, pmax) -> Some p50, Some p95, Some pmax
            | None -> None, None, None
          in
          (* Agent Core contract: compute TTFT from first-token capture
             (was first-chunk = ttfrc). [prefill_ms] is the gap
             between any first event and the first token; [None]
             when they coincide (OpenAI-compat: no separable
             prelude). *)
          let ttft_ms = !first_token_at_ref in
          let prefill_ms =
            match !first_event_at_ref, !first_token_at_ref with
            | Some fe, Some ft when ft > fe -> Some fe
            | None, _ | Some _, None | Some _, Some _ -> None
          in
          emit_telemetry
            (Telemetry_event.Streaming_summary
               { provider
               ; model
               ; chunk_count = !chunk_counter
               ; kind_breakdown =
                   { thinking = !n_thinking
                   ; answer = !n_answer
                   ; tool_call_start = !n_tool_call_start
                   ; tool_call_arg_delta = !n_tool_call_arg_delta
                   ; tool_call_complete = !n_tool_call_complete
                   ; substrate = !n_substrate
                   ; heartbeat = !n_heartbeat
                   ; done_ = !n_done
                   }
               ; ttft_ms
               ; prefill_ms
               ; total_ms = latency_ms_float latency_counter
               ; inter_chunk_ms_p50 = p50
               ; inter_chunk_ms_p95 = p95
               ; inter_chunk_ms_max = pmax
               ; terminal
               }))
      in
      let auth_headers = !current_auth_headers in
      match resolve_remaining_stream_budgets () with
      | Error (knob_name, message) ->
        let err = Http_client.TimeoutError { message; phase = Http_client.First_token } in
        observe_wire_once ();
        emit_stream_event on_event (Types.Timeout message);
        emit_telemetry
          (Telemetry_event.Timeout
             { provider; model; timeout_type = Telemetry_event.Ttft_exceeded });
        publish_summary
          ~terminal:
            (Telemetry_event.Terminal_error
               (Printf.sprintf "%s_exceeded:awaiting_first_event" knob_name))
          ();
        Error err
      | Ok (eff_first_event_timeout_s, eff_body_timeout_s) ->
      let pre_header_first_event_timeout_s =
        match eff_first_event_timeout_s, eff_body_timeout_s with
        | Some first_s, Some body_s -> Some (Float.min first_s body_s)
        | Some first_s, None -> Some first_s
        | None, Some body_s -> Some body_s
        | None, None -> None
      in
      let effective = Provider_config.effective_request_headers config in
      let headers =
        (match config.kind with
         | Provider_config.Anthropic -> Backend_anthropic.request_headers ~body:body_with_stream effective
         | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> effective) @ auth_headers
      in
      let shared_attempt = Generation_dispatch.prepare config.generation_authority
        ~url ~headers ~body_sha256:serialized.body_sha256 in
      let on_responses_terminal =
        Option.map (fun grant evidence -> Generation_dispatch.terminal (Some grant) ~evidence)
          shared_attempt in
      match
        try
          with_request_metadata ~body:body_with_stream (fun () ->
          Http_client.with_post_stream
            ?before_send:(Complete_common.generation_before_send shared_attempt)
            ?cache:connection_cache
            ?clock
            ?connect_timeout_s:config.connect_timeout_s
            ?first_event_timeout_s:pre_header_first_event_timeout_s
            ~on_response_status
            ~net
            ~url
            ~headers
            ~body:body_with_stream
            ~f:(fun ~pre_header_elapsed_s reader ->
            (* The first-event and body budgets both start when the request is
               dispatched; explicit cachedContents setup and the connection,
               request and headers have already spent part of them, and the
               reader arms the rest. A rest of zero is a budget that ran out
               as the headers arrived: the first read reports it. *)
            let first_event_timeout_s =
              Option.map
                (fun budget_s -> Float.max 0.0 (budget_s -. pre_header_elapsed_s))
                eff_first_event_timeout_s
            in
            let body_timeout_s =
              Option.map
                (fun budget_s -> Float.max 0.0 (budget_s -. pre_header_elapsed_s))
                eff_body_timeout_s
            in
            emit_stream_event on_event Types.Connected;
            (* AGENT_CORE exposes one redacted provider observation to a caller-owned
               nonblocking offer. Queueing, persistence, capacity, and retries
               remain outside the provider boundary. *)
            let observe_wire_chunk chunk =
              match observe_wire_chunk with
              | None -> ()
              | Some observe -> Http_client.run_stream_observer (fun () -> observe ~provider ~model ~chunk)
            in
              let body_logic () =
              let acc = Complete_stream_acc.create_stream_acc () in
              let failure_emitted = ref false in
              let openai_state = ref None in
              let streaming_reasoning =
                (Reasoning_dialect.for_provider_config config).streaming
              in
              (* Whether this model also embeds reasoning in its content
                 channel. Separate from [streaming_reasoning], which says how
                 reasoning arrives on its own channel: minimax-m3 uses both.
                 Resolved through the provider-qualified lookup — a capability
                 declared only on a provider row is invisible to a bare
                 model-id lookup. *)
              let content_inline_reasoning =
                match Provider_config.capabilities_for_config_model config with
                | Some caps -> caps.Capabilities.content_inline_reasoning
                | None -> Capabilities.No_content_inline_reasoning
              in
              (* Agent Core contract: first_chunk_seen / chunk_counter / last_chunk_t
                 hoisted out of body_logic so publish_summary on
                 exception paths sees consistent state. *)
              let get_state () =
                match !openai_state with
                | Some s -> s
                | None ->
                  let inline_reasoning =
                    inline_reasoning_enabled content_inline_reasoning
                  in
                  let s =
                    Streaming.create_openai_stream_state
                      ~provider
                      ~model
                      ~inline_reasoning
                      ~preserve_inline_content:(match content_inline_reasoning with
                        | Capabilities.Think_tags_with_chat_replay -> true
                        | Capabilities.Think_tags | Capabilities.No_content_inline_reasoning
                        | Capabilities.Content_chunks -> false)
                      ()
                  in
                  openai_state := Some s;
                  s
              in
              let dispatch (events, tel_opt) =
                (* Agent Core contract: capture first-event + first-token
                   wall-clock offsets. [first_event_at_ref] fires on
                   ANY first event (prelude or token);
                   [first_token_at_ref] fires on generated token events,
                   including hidden reasoning. The two refs together
                   distinguish prefill from generation latency. *)
                let elapsed_ms = latency_ms_float latency_counter in
                if events <> []
                then (
                  (match elapsed_ms with
                   | Some elapsed_ms when Option.is_none !first_event_at_ref ->
                     first_event_at_ref := Some elapsed_ms
                   | Some _ | None -> ());
                  (* Until the first output, a frame means "a delta may be
                     next". After it, a frame that projects nothing the
                     classifier names (a usage-only chunk, a message delta)
                     leaves the stream where its last production put it: a
                     stall after such a frame is an idle gap in that state,
                     not a wait for a first delta that has already come. *)
                  match !position with
                  | Before_first_output _ ->
                    position := Before_first_output Http_client.Awaiting_first_delta
                  | After_first_output _ -> ());
                let project_event emitted_evt =
                  let first_token = Streaming.sse_event_is_first_token_signal emitted_evt in
                  if first_token && Option.is_none !first_token_at_ref
                  then first_token_at_ref := elapsed_ms;
                  let produce = produce ~first_token in
                  emit_stream_event on_event emitted_evt;
                  let kind =
                    classify_chunk_kind
                      ~block_kind_at:(Complete_stream_acc.block_kind_at acc)
                      emitted_evt
                  in
                  let in_output_phase =
                    match !position with
                    | After_first_output _ -> true
                    | Before_first_output _ -> false
                  in
                  if first_token || (in_output_phase && kind_is_production kind)
                  then produced_this_event := true;
                  match kind with
                  | `Skip -> ()
                  | `Thinking ->
                    produce Http_client.Streaming_thinking;
                    incr n_thinking
                  | `Answer ->
                    produce Http_client.Streaming_answer;
                    incr n_answer
                  | `Tool_call_start ->
                    produce Http_client.Streaming_tool_call;
                    incr n_tool_call_start
                  | `Tool_call_arg_delta ->
                    produce Http_client.Streaming_tool_call;
                    incr n_tool_call_arg_delta
                  | `Tool_call_complete ->
                    produce Http_client.Streaming_tool_call;
                    incr n_tool_call_complete
                  | `Substrate ->
                    produce Http_client.Streaming_substrate;
                    incr n_substrate
                  | `Heartbeat ->
                    produce Http_client.Streaming_heartbeat;
                    incr n_heartbeat
                  | `Done ->
                    produce Http_client.Streaming_done;
                    incr n_done
                  | `Wire_error format ->
                    produce Http_client.Streaming_unknown;
                    terminal_state
                    := Telemetry_event.Terminal_error
                         (Complete_stream_error.wire_error_terminal_label format)
                  | `Provider_reported_error ->
                    produce Http_client.Streaming_unknown;
                    terminal_state
                    := Telemetry_event.Terminal_error
                         Complete_stream_error.provider_reported_terminal_label
                  | `Provider_declared_condition -> produce Http_client.Streaming_unknown
                  | `Capability_mismatch ->
                    produce Http_client.Streaming_unknown;
                    terminal_state
                    := Telemetry_event.Terminal_error
                         Complete_stream_error.capability_mismatch_terminal_label
                in
                List.iter
                  (fun evt ->
                     if not (Complete_stream_acc.stream_failed acc)
                     then
                       match Complete_stream_acc.resolve_event acc evt with
                       | Types.Stream_event_accepted emitted_evt ->
                         project_event emitted_evt
                       | Types.Stream_event_suppressed -> ()
                       | Types.Stream_event_rejected failure ->
                         failure_emitted := true;
                         let emitted_evt =
                           if event_carries_stream_failure evt
                           then evt
                           else stream_error_event failure
                         in
                         project_event emitted_evt)
                  events;
                (* No thinking-only wall-clock cutoff: active reasoning
                     deltas ARE stream liveness. [stream_idle_timeout_s]
                     keeps its documented inter-event meaning (a stalled
                     socket still times out); bounding total turn duration
                     is the caller's contract, not the stream driver's
                     (38-bug campaign #10: the cutoff killed models that
                     legitimately think longer than the idle budget, and
                     retries re-ran and re-killed the round). *)
                if events <> []
                then
                  if not !first_chunk_seen
                  then (
                    first_chunk_seen := true;
                    (* Reuse the per-dispatch monotonic elapsed sample. This
                       keeps inter-chunk gaps measured dispatch-to-dispatch
                       instead of mixing in per-event processing time. *)
                    let ttfrc_ms = elapsed_ms in
                    ttfrc_ref := ttfrc_ms;
                    emit_telemetry
                      (Telemetry_event.Streaming_first_chunk
                         { provider; model; ttfrc_ms; requested_at });
                    last_chunk_t := elapsed_ms;
                    chunk_counter := 1)
                  else (
                    (* [elapsed_ms] is the dispatch-entry sample bound above.
                       [last_chunk_t] is also a dispatch-entry sample, so
                       [inter_chunk_ms] is a clean dispatch-to-dispatch gap. *)
                    (match elapsed_ms, !last_chunk_t with
                     | Some elapsed_ms, Some last_chunk_t ->
                       let inter_chunk_ms = elapsed_ms -. last_chunk_t in
                       (* Agent Core contract: per-chunk [Streaming_chunk_n] publish
                          removed. Inter-chunk gaps are accumulated for the
                          percentile reservoir in [Streaming_summary]. Metrics
                          sinks still receive the raw sample so aggregate backends
                          can preserve latency counters without re-expanding the
                          public telemetry stream. *)
                       Metrics.deliver (fun () ->
                         metrics.on_streaming_chunk
                           ~provider
                           ~model_id:model
                           ~chunk_index:!chunk_counter
                           ~inter_chunk_ms);
                       let seen = !inter_chunk_total_seen in
                       inter_chunk_total_seen := seen + 1;
                       inter_chunk_max
                       := (match !inter_chunk_max with
                           | None -> Some inter_chunk_ms
                           | Some current -> Some (Float.max current inter_chunk_ms));
                       if !inter_chunk_sample_count < max_inter_chunk_samples
                       then (
                         inter_chunk_samples.(!inter_chunk_sample_count)
                         <- inter_chunk_ms;
                         incr inter_chunk_sample_count)
                       else (
                         let slot =
                           (seen * 2654435761) land (max_inter_chunk_samples - 1)
                         in
                         inter_chunk_samples.(slot) <- inter_chunk_ms)
                     | Some _, None | None, Some _ | None, None -> ());
                    last_chunk_t := elapsed_ms;
                    incr chunk_counter);
                match tel_opt with
                | Some evt -> emit_telemetry evt
                | None -> ()
              in
              (* A stream the accumulator has failed will not use another
                 byte, so the read ends with the judgement rather than after
                 it. What that buys is the time: before this the loop read on
                 to the provider's own end or to a deadline, and the socket was
                 held and the output paid for through all of it.

                 It is the close time that moves, not whether it closes. A
                 body left unread ends [Http_client.with_post_stream] as
                 [`Not_drained], so a cached connection is closed here, not
                 parked. The exception is an NDJSON final line with no
                 trailing newline, where [Buf_read.line] consumes to EOF and
                 parking is then correct, the body being spent. *)
              (* The reader arms the first-event budget until the first
                 [Output] and inter-token idle after it; a Responses
                 [response.created] or an Anthropic [message_start] is
                 [Prelude], so the prefill behind it stays under the
                 first-event bound. *)
              let continue_unless_failed () =
                let produced = !produced_this_event in
                produced_this_event := false;
                if Complete_stream_acc.stream_failed acc
                then Http_client.Stop
                else if produced
                then Http_client.Continue Http_client.Output
                else Http_client.Continue Http_client.Prelude
              in
              let stream_read_result =
                try
                  (match http_codec with
                   | Provider_http_codec.Ollama_chat ->
                     Http_client.read_ndjson
                       ?clock
                       ?idle_timeout:stream_idle_timeout_s
                       ?first_event_timeout:first_event_timeout_s
                       ?body_timeout:body_timeout_s
                       ~reader
                       ~on_line:(fun line ->
                         let parsed = Ollama_wire.parse_ollama_ndjson_chunk line in
                         (match parsed with
                          | Ollama_wire.Ollama_chunk chunk
                            when chunk.oll_is_done
                                 && Option.fold ~none:false
                                      ~some:(fun reason -> not (Api_common.string_is_blank reason))
                                      chunk.oll_done_reason ->
                            Generation_dispatch.terminal shared_attempt ~evidence:line
                          | Ollama_wire.Ollama_chunk _ | Ollama_wire.Ollama_parse_failed _
                          | Ollama_wire.Ollama_provider_error _ -> ());
                         observe_wire_chunk line;
                         let () =
                           match parsed with
                           | Ollama_wire.Ollama_parse_failed { raw; reason } ->
                             dispatch ([ Types.NDJSONParseFailed { raw; reason } ], None)
                           | Ollama_wire.Ollama_provider_error
                               { message; error_type; raw }
                             ->
                             dispatch
                               ([ Types.NDJSONError { message; error_type; raw } ], None)
                           | Ollama_wire.Ollama_chunk chunk ->
                             (match chunk.oll_timings with
                              | Some _ as t -> stream_timings := t
                              | None -> ());
                             (match chunk.oll_usage with
                              | Some _ as u -> ollama_usage := u
                              | None -> ());
                             dispatch
                               (Streaming.ollama_chunk_to_events (get_state ()) chunk)
                         in
                         continue_unless_failed ())
                       ()
                   | (Provider_http_codec.Anthropic_messages | Provider_http_codec.Openai_chat | Provider_http_codec.Openai_responses | Provider_http_codec.Gemini_generate_content | Provider_http_codec.Glm_chat) as _non_ollama_kind ->
                     let max_event_bytes =
                       let caps, _ = Provider_config.resolve_request_capabilities config in
                       if Option.is_some config.output_media
                          || Capabilities.supports_image_output caps
                       then Api_common.max_image_response_body
                       else Api_common.max_response_body
                     in
                     Http_client.read_sse
                       ?clock
                       ?idle_timeout:stream_idle_timeout_s
                       ?first_event_timeout:first_event_timeout_s
                       ?body_timeout:body_timeout_s
                       ~max_event_bytes
                       ~reader
                       ~on_bodiless_body:(fun body ->
                         (* A 200 the transport accepted as SSE whose body is a
                            bare JSON error object, not an event stream: read
                            the envelope as an in-stream error so its declared
                            status reaches retry classification. Anything else
                            falls through to the usual incomplete-stream
                            failure at finalization. *)
                         (match
                            Streaming.sse_error_event_of_bodiless_body ~raw:body body
                          with
                          | None -> ()
                          | Some evt -> dispatch ([ evt ], None)))
                       ~on_data:(fun ~event_type data ->
                         if http_codec <> Provider_http_codec.openai_responses then observe_wire_chunk data;
                         let () =
                           let events =
                             match http_codec with
                             | Provider_http_codec.Anthropic_messages ->
                               (match Streaming.parse_sse_events event_type data with
                                | (Types.MessageStart _ :: _) as parsed ->
                                  Result.iter
                                    Backend_anthropic.observe_input_transformations
                                    (Json_util.from_string_bounded data);
                                  parsed, None
                                | ( ( Types.ContentBlockStart _
                                    | Types.ContentBlockDelta _
                                    | Types.ContentBlockStop _
                                    | Types.MessageDelta _
                                    | Types.MessageStop
                                    | Types.Ping
                                    | Types.SSEError _
                                    | Types.NDJSONError _
                                    | Types.SSEParseFailed _
                                    | Types.SSEUndeclaredReasoningMember _
                                    | Types.NDJSONParseFailed _
                                    | Types.SSEUnknownEventType _
                                    | Types.SSEUnsupportedPart _
                                    | Types.SSEUnsupportedResponse _
                                    | Types.InlineContentReplay _
                                    | Types.ResponsesOutputItems _ | Types.PromptProgress _
                                    | Types.Connected
                                    | Types.Timeout _
                                    | Types.StreamIncomplete _ )
                                    :: _ ) as parsed -> parsed, None
                                | [] ->
                                  ( [ Types.SSEParseFailed
                                        { raw = data
                                        ; reason =
                                            "anthropic_sse_parser_returned_no_event"
                                        }
                                    ]
                                  , None ))
                             | Provider_http_codec.Openai_responses ->
                               let events = Streaming.responses_sse_to_events
                                 ?on_terminal:on_responses_terminal (get_state ()) event_type data in
                               observe_wire_chunk data;
                               events
                             | Provider_http_codec.Openai_chat ->
                               let parsed =
                                 Openai_wire.parse_openai_sse_chunk
                                   ~streaming_reasoning
                                   data
                               in
                               (match parsed with
                                | Openai_wire.Openai_chunk chunk ->
                                  (match chunk.chunk_timings with
                                   | Some _ as t -> stream_timings := t
                                   | None -> ());
                                  (match chunk.chunk_upstream_provider with
                                   | Some _ as p -> stream_upstream_provider := p
                                   | None -> ())
                                | Openai_wire.Openai_done
                                | Openai_wire.Openai_empty
                                | Openai_wire.Openai_provider_error _
                                | Openai_wire.Openai_parse_failed _
                                | Openai_wire.Openai_undeclared_reasoning_member _ -> ());
                               Streaming.openai_sse_parse_result_to_events
                                 (get_state ())
                                 parsed
                             | Provider_http_codec.Gemini_generate_content ->
                               (match Gemini_wire.parse_gemini_sse_chunk data with
                                | Gemini_wire.Gemini_chunk chunk ->
                                  (match !stream_total_token_mismatch with
                                   | Some _ -> ()
                                   | None ->
                                     stream_total_token_mismatch :=
                                       chunk.Gemini_wire.gem_total_token_mismatch);
                                  (match chunk.Gemini_wire.gem_tool_use_prompt_tokens with
                                   | Some _ as count ->
                                     stream_tool_use_prompt_tokens := count
                                   | None -> ());
                                  (match
                                     Streaming.gemini_chunk_to_events (get_state ()) chunk
                                   with
                                   | Ok events -> events
                                   | Error { reason } ->
                                     [ Types.SSEParseFailed { raw = data; reason } ], None)
                                | Gemini_wire.Gemini_provider_error
                                    { message; error_type; provider_status; report; raw }
                                  ->
                                  ( [ Types.SSEError
                                        { message; error_type; provider_status; report; raw }
                                    ]
                                  , None )
                                | Gemini_wire.Gemini_parse_failed { reason; raw } ->
                                  [ Types.SSEParseFailed { raw; reason } ], None
                                | Gemini_wire.Gemini_unsupported_part { part; raw } ->
                                  ( [ Types.SSEUnsupportedPart
                                        { provider_kind = Provider_kind.Gemini
                                        ; part =
                                            Gemini_wire.gemini_unsupported_part_wire_name
                                              part
                                        ; raw
                                        }
                                    ]
                                  , None )
                                | Gemini_wire.Gemini_unsupported_response
                                    { response; raw }
                                  ->
                                  ( [ Types.SSEUnsupportedResponse
                                        { provider_kind = Provider_kind.Gemini
                                        ; response =
                                            Gemini_wire
                                            .gemini_unsupported_response_wire_name
                                              response
                                        ; raw
                                        }
                                    ]
                                  , None ))
                             | Provider_http_codec.Glm_chat ->
                               let parsed =
                                 Backend_glm.parse_stream_chunk
                                   ~streaming_reasoning
                                   data
                               in
                               (match parsed with
                                | Openai_wire.Openai_chunk chunk ->
                                  (match chunk.chunk_timings with
                                   | Some _ as t -> stream_timings := t
                                   | None -> ());
                                  (match chunk.chunk_upstream_provider with
                                   | Some _ as p -> stream_upstream_provider := p
                                   | None -> ())
                                | Openai_wire.Openai_done
                                | Openai_wire.Openai_empty
                                | Openai_wire.Openai_provider_error _
                                | Openai_wire.Openai_parse_failed _
                                | Openai_wire.Openai_undeclared_reasoning_member _ -> ());
                               Streaming.openai_sse_parse_result_to_events
                                 (get_state ())
                                 parsed
                             | Provider_http_codec.Ollama_chat ->
                               [], None (* unreachable: handled above *)
                           in
                           dispatch events
                         in
                         continue_unless_failed ())
                       ());
                  Ok ()
                with
                (* Typed at the boundary rather than routed through
                   [SSEParseFailed]: an oversized payload is not malformed
                   syntax, and encoding the sizes into a [reason] string would
                   hand downstream a classification it has to re-parse. *)
                | Http_client.Sse_event_too_large { actual_bytes; limit_bytes } ->
                  terminal_state
                  := Telemetry_event.Terminal_error
                       (Http_client.provider_wire_format_to_string active_wire_format
                        ^ "_wire_error");
                  Error
                    (Complete_stream_error.http_error_of_oversized_payload
                       ~wire_format:active_wire_format
                       ~actual_bytes:(Some actual_bytes)
                       ~limit_bytes)
                (* The same policy one level down: a single line larger than
                   the buffered reader's [max_size]. Both formats reach here —
                   [read_ndjson] has no accumulator, so an oversized NDJSON
                   line can only surface this way, and it used to escape
                   unclassified. *)
                | Eio.Buf_read.Buffer_limit_exceeded ->
                  terminal_state
                  := Telemetry_event.Terminal_error
                       (Http_client.provider_wire_format_to_string active_wire_format
                        ^ "_wire_error");
                  Error
                    (Complete_stream_error.http_error_of_oversized_payload
                       ~wire_format:active_wire_format
                       ~actual_bytes:None
                       ~limit_bytes:Api_common.max_response_body)
                | Eio.Time.Timeout ->
                  (* The phase, the knob and the telemetry come from one
                     fact, the position: until the first output the budget
                     that fired was the first-event one, whatever structural
                     frame or ping last moved the label; after it, the idle
                     gap is in the last production. *)
                  let phase, budget_phase, timeout_type =
                    match !position with
                    | Before_first_output _ ->
                      ( Http_client.First_token
                      , Http_client.Before_first_output
                      , Telemetry_event.Ttft_exceeded )
                    | After_first_output production ->
                      ( Http_client.Stream_idle production
                      , Http_client.After_first_output
                      , Telemetry_event.Stream_idle production )
                  in
                  (* Agent Core contract: name the knob that actually armed this
                     deadline. Before the TTFT split every phase was governed
                     by stream_idle_timeout_s; now a first-event timeout can
                     come from first_event_timeout_s or body_timeout_s, and
                     naming the idle knob would send the operator to tune a
                     value that had no effect on the phase that failed. *)
                  let governing_knob =
                    Http_client.timeout_knob_to_param
                      (Http_client.governing_timeout_knob
                         ~phase:budget_phase
                         ~first_event_timeout:first_event_timeout_s
                         ~body_timeout:body_timeout_s
                         ~idle_timeout:stream_idle_timeout_s)
                  in
                  let label = stream_position_label !position in
                  let message =
                    Printf.sprintf "%s deadline exceeded while %s" governing_knob label
                  in
                  emit_stream_event on_event (Types.Timeout message);
                  emit_telemetry (Telemetry_event.Timeout { provider; model; timeout_type });
                  publish_summary
                    ~terminal:
                      (Telemetry_event.Terminal_error
                         (Printf.sprintf "%s_exceeded:%s" governing_knob label))
                    ();
                  Error (Http_client.TimeoutError { message; phase })
              in
              match stream_read_result with
              | Error _ as err -> err
              | Ok () ->
                let result =
                  match Complete_stream_acc.finalize_stream_acc acc with
                  | Ok _ as ok -> ok
                  | Error serr ->
                    if not !failure_emitted
                    then (
                      failure_emitted := true;
                      emit_stream_event on_event (stream_error_event serr));
                    let { Complete_stream_error.error = err; diagnostic } =
                      Complete_stream_error.project_stream_error
                        ~wire_format:active_wire_format
                        serr
                    in
                    Option.iter Complete_stream_diagnostic.dump_refused_frame diagnostic;
                    (match !terminal_state with
                     | Telemetry_event.Terminal_done ->
                       terminal_state
                       := Telemetry_event.Terminal_error
                            (match serr with
                             | Types.Stream_provider_error { provider_status = None; _ } ->
                               Complete_stream_error.provider_reported_terminal_label
                             | Types.Stream_provider_error { provider_status = Some _; _ } ->
                               Complete_stream_error.returned_error_terminal_label
                                 active_wire_format
                                 err
                             | Types.Stream_parse_failed _
                             | Types.Stream_ndjson_parse_failed _
                             | Types.Stream_unknown_event _
                             | Types.Stream_incomplete _ ->
                               Complete_stream_error.wire_error_terminal_label
                                 active_wire_format
                             | Types.Stream_unsupported_part _
                             | Types.Stream_unsupported_response _ ->
                               Complete_stream_error.capability_mismatch_terminal_label)
                     | Telemetry_event.Terminal_error _
                     | Telemetry_event.Terminal_cancelled -> ());
                    Error err
                in
                (* Agent Core contract: emit one [Streaming_summary] at stream
                   finalize on the normal path. [terminal_state] defaults to
                   [Terminal_done]; dispatch and finalize errors upgrade it
                   before publication. *)
                publish_summary ~terminal:!terminal_state ();
                result
            in
            body_logic ())
          ())
        with
        | Eio.Cancel.Cancelled _ as exn ->
          let bt = Printexc.get_raw_backtrace () in
          Eio.Cancel.protect (fun () ->
            observe_wire_once ();
            publish_summary ~terminal:Telemetry_event.Terminal_cancelled ());
          Printexc.raise_with_backtrace exn bt
      with
      | Error
          (( Http_client.HttpError _ | Http_client.NetworkError _ | Http_client.Connect_failed _
           | Http_client.TimeoutError _ | Http_client.AcceptRejected _
           | Http_client.ProviderTerminal _ | Http_client.ProviderFailure _ ) as err) ->
        (* Agent Core contract: transport-level error before body_logic ran (or
           before its publish). Idempotent via summary_published. A non-200
           status arrives here, before any body logic, so the codec reads the
           refusal here too ([Complete_common.provider_refusal]). When an
           explicit cachedContent attempt is about to retry via implicit
           caching or a 401 triggers a refreshable-credential retry, suppress
           the premature summary so one summary fires for the final outcome. *)
        let refusal = Complete_common.provider_refusal ~http_codec err in
        (match refusal with
         | Http_client.HttpError { code = 401; _ }
           when allow_auth_retry && Provider_config.invalidate_credential config ->
           (match Provider_config.resolve_auth_headers config with
            | Ok fresh_auth_headers ->
              current_auth_headers := fresh_auth_headers;
              Diag.warn
                "complete_stream"
                "HTTP 401 from %s (model=%s); invalidated cached refreshable credential \
                 and retrying once"
                provider
                model;
              dispatch_stream_once ~allow_cached_fallback ~allow_auth_retry:false serialized
            | Error reason ->
              observe_wire_once ();
              Option.iter
                (fun status -> observe_status ~provider ~model_id:model ~status)
                !deferred_error_status;
              publish_summary
                ~terminal:(Telemetry_event.Terminal_error "auth_refresh_failed")
                ();
              Error (Http_client.AcceptRejected { reason }))
         | Http_client.HttpError _
         | Http_client.NetworkError _
         | Http_client.Connect_failed _
         | Http_client.TimeoutError _
         | Http_client.AcceptRejected _
         | Http_client.ProviderTerminal _
         | Http_client.ProviderFailure _ ->
           if not
                (allow_cached_fallback
                 && Gemini_context_cache.is_cached_content_error refusal)
           then (
             observe_wire_once ();
             Option.iter
               (fun status -> observe_status ~provider ~model_id:model ~status)
               !deferred_error_status;
             publish_summary ~terminal:(Telemetry_event.Terminal_error "transport_error") ());
           Error refusal)
      | Ok (Ok resp) ->
        observe_wire_once ();
        let latency_ms = latency_ms_int latency_counter in
        (* Ollama done-chunk usage overrides the accumulated report; without a
           done-chunk report, retain the response's reported usage or absence.
           Preserve wire-reported KV-cache reuse count instead of erasing it. *)
        let resp =
          match config.kind with
          | Provider_config.Ollama ->
            let usage =
              match !ollama_usage with
              | Some _ as u -> u
              | None -> resp.usage
            in
            let reported_cache_read =
              Option.bind !stream_timings (fun t -> t.Types.cache_n)
            in
            { resp with
              usage
            ; telemetry =
                Some
                  (Types.with_reported_cache_usage
                     ~cache_creation_input_tokens:None
                     ~cache_read_input_tokens:reported_cache_read
                     resp.telemetry)
            }
          | Anthropic | Kimi | OpenAI_compat | Gemini | Glm -> resp
        in
        (* Wire timings (Ollama done line, llama-server final SSE chunk) and
         gateway upstream provider labels populate the otherwise-None telemetry
         slots before patch_telemetry layers in latency. Provider-independent:
         whichever branch trapped a payload above wins. *)
        let resp =
          match !stream_timings, !stream_upstream_provider with
          | None, None -> resp
          | timings, upstream_provider ->
            let base =
              Option.value resp.telemetry ~default:Types.default_inference_telemetry
            in
            let merged_timings =
              match timings with
              | Some _ -> timings
              | None -> base.timings
            in
            let base_with_meta =
              { base with
                timings = merged_timings
              ; upstream_provider =
                  (match upstream_provider with
                   | Some _ -> upstream_provider
                   | None -> base.upstream_provider)
              }
            in
            (* llama-server frequently emits [timings.cache_n] on the
               [finish_reason] chunk separately from the final [usage] chunk.
               Backfill [cache_read_input_tokens] strictly when usage exists,
               no explicit cache-read count was reported, and [cache_n] is
               bounded within [0 .. input_tokens]; never fabricate [api_usage]
               when [resp.usage = None]. *)
            let usage, telemetry =
              match
                resp.usage, Types.reported_cache_read_input_tokens resp, merged_timings
              with
              | Some u, None, Some { Types.cache_n = Some n; _ }
                when u.cache_read_input_tokens = 0 && n >= 0 && n <= u.input_tokens ->
                ( Some { u with cache_read_input_tokens = n }
                , Some
                    (Types.with_reported_cache_usage
                       ~cache_creation_input_tokens:
                         (Types.reported_cache_creation_input_tokens resp)
                       ~cache_read_input_tokens:(Some n)
                       (Some base_with_meta)) )
              | (Some _ | None), (Some _ | None), (Some _ | None) ->
                resp.usage, Some base_with_meta
            in
            { resp with usage; telemetry }
        in
        (* A disagreement between the provider's own total and the sum the
           backend assumes is a telemetry observation, not a failure: the
           response keeps its usage and its stop reason. *)
        let resp =
          match !stream_total_token_mismatch, !stream_tool_use_prompt_tokens with
          | None, None -> resp
          | total_token_mismatch, tool_use_prompt_tokens ->
            let base =
              Option.value resp.telemetry ~default:Types.default_inference_telemetry
            in
            { resp with
              telemetry =
                Some
                  { base with
                    Types.total_token_mismatch =
                      (match total_token_mismatch with
                       | Some _ as v -> v
                       | None -> base.total_token_mismatch)
                  ; tool_use_prompt_tokens =
                      (match tool_use_prompt_tokens with
                       | Some _ as v -> v
                       | None -> base.tool_use_prompt_tokens)
                  }
            }
        in
        (match !stream_timings with
         | Some
             { Types.prompt_n = Some prompt_eval_tokens
             ; prompt_ms = Some prompt_eval_ms
             ; cache_n
             ; _
             } ->
           let cache_hit =
             match cache_n with
             | Some n when n > 0 -> true
             | Some _ | None -> false
           in
           emit_telemetry
             (Telemetry_event.Prefill_complete
                { provider; model; prompt_eval_tokens; prompt_eval_ms; cache_hit })
         | Some _ | None -> ());
        let prefill_ms = Option.bind !stream_timings (fun t -> t.prompt_ms) in
        let reasoning_prefix =
          Backend_anthropic.transmitted_reasoning_prefix
            ~config
            ~messages
            ~tools
            ~response_content:resp.Types.content
            ()
        in
        Ok
          (patch_telemetry
             resp
             ~config
             ~ttfrc_ms:!ttfrc_ref
             ~prefill_ms
             ~reasoning_prefix
             latency_ms)
      | Ok (Error (Http_client.TimeoutError _ as err)) ->
        observe_wire_once ();
        publish_summary ~terminal:(Telemetry_event.Terminal_error "timeout_error") ();
        Error err
      | Ok (Error err) ->
        observe_wire_once ();
        (* agent-core boundary: downstream classification
           ([Retry.classify_error]) is provider-agnostic and reads the status
           alone, so the codec reads the refusal here while the provider
           identity is still known ([Complete_common.provider_refusal]). *)
        let err = Complete_common.provider_refusal ~http_codec err in
        let terminal =
          match !terminal_state with
          | (Telemetry_event.Terminal_error _ | Telemetry_event.Terminal_cancelled) as
            terminal -> terminal
          | Telemetry_event.Terminal_done ->
            Telemetry_event.Terminal_error
              (Complete_stream_error.returned_error_terminal_label active_wire_format err)
        in
        publish_summary ~terminal ();
        Error err
    in
    let cache_auth_invalidated = ref false in
    let resolve_gemini_explicit_cache () =
      match
        serialized.Complete_common.http_codec,
        Gemini_context_cache.explicit_cache_ttl_if_enabled ~config
      with
      | Provider_http_codec.Gemini_generate_content, Some ttl_s ->
        (match
           Backend_gemini.extract_cacheable_prefix_result
             ~config
             ~messages
             ~tools
             ()
         with
         | Error reason ->
           Diag.warn
             "gemini_context_cache"
             "skipping explicit cachedContents for model=%s (%s); falling back to \
              implicit caching"
             config.model_id
             reason;
           None
         | Ok prefix ->
           let min_opt a b =
             match a, b with
             | Some x, Some y -> Some (Float.min x y)
             | Some x, None | None, Some x -> Some x
             | None, None -> None
           in
           (match resolve_remaining_stream_budgets () with
            | Error _ -> None
            | Ok (eff_first_event, eff_body) ->
              let timeout_s =
                match clock with
                | None -> None
                | Some _ ->
                  min_opt config.connect_timeout_s (min_opt eff_first_event eff_body)
              in
              Gemini_context_cache.resolve_or_create
                ~net
                ?clock
                ?timeout_s
                ?connection_cache
                ~on_auth_invalidated:(fun () -> cache_auth_invalidated := true)
                ~config
                ~auth_headers:!current_auth_headers
                ~ttl_s
                ~prefix
                ()))
      | ( Provider_http_codec.Gemini_generate_content
        | Provider_http_codec.Anthropic_messages
        | Provider_http_codec.Openai_chat
        | Provider_http_codec.Openai_responses
        | Provider_http_codec.Ollama_chat
        | Provider_http_codec.Glm_chat ),
        None
      | ( Provider_http_codec.Anthropic_messages
        | Provider_http_codec.Openai_chat
        | Provider_http_codec.Openai_responses
        | Provider_http_codec.Ollama_chat
        | Provider_http_codec.Glm_chat ),
        Some _ -> None
    in
    let final_serialized, result =
      match resolve_gemini_explicit_cache () with
      | None ->
        if !cache_auth_invalidated
        then (
          match Provider_config.resolve_auth_headers config with
          | Ok fresh_auth_headers ->
            current_auth_headers := fresh_auth_headers;
            ( serialized
            , dispatch_stream_once
                ?attempt_latency_counter:latency_counter
                ~allow_cached_fallback:false
                ~allow_auth_retry:false
                serialized )
          | Error reason ->
            serialized, Error (Http_client.AcceptRejected { reason }))
        else
          ( serialized
          , dispatch_stream_once
              ?attempt_latency_counter:latency_counter
              ~allow_cached_fallback:false
              ~allow_auth_retry:allow_initial_auth_retry
              serialized )
      | Some handle ->
        (match
           serialize_gemini_cached_http_request
             ~stream:true
             ~cached_content:handle.resource_name
             ~config
             ~messages
             ~tools
         with
         | Error _ ->
           ( serialized
           , dispatch_stream_once
               ?attempt_latency_counter:latency_counter
               ~allow_cached_fallback:false
               ~allow_auth_retry:allow_initial_auth_retry
               serialized )
         | Ok cached_serialized ->
           (match
              dispatch_stream_once
                ?attempt_latency_counter:latency_counter
                ~allow_cached_fallback:true
                ~allow_auth_retry:allow_initial_auth_retry
                cached_serialized
            with
            | Error err when Gemini_context_cache.is_cached_content_error err ->
              Gemini_context_cache.invalidate ~key:handle.key;
              Diag.warn
                "gemini_context_cache"
                "stale cachedContent %s rejected during stream for model=%s; retrying \
                 with implicit caching"
                handle.resource_name
                config.model_id;
              ( serialized
              , dispatch_stream_once
                  ~allow_cached_fallback:false
                  ~allow_auth_retry:false
                  serialized )
            | (Ok _ | Error _) as outcome -> cached_serialized, outcome))
    in
    Completion_outcome.after_serialization ~request:final_serialized result)
;;
