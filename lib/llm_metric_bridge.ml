module Metrics = Llm_provider.Metrics
module Duration = Metrics.Duration

let http_status_metric = Otel_metric_store.metric_llm_provider_http_status

let model_labels ~model_id = [ ("model", model_id) ]
let provider_model_labels ~provider ~model_id = [ ("provider", provider); ("model", model_id) ]

let genai_operation_name = "chat"

let genai_base_labels ~provider ~model_id =
  [ Otel_genai.Attr_key.gen_ai_operation_name, genai_operation_name
  ; Otel_genai.Attr_key.gen_ai_provider_name, provider
  ; Otel_genai.Attr_key.gen_ai_request_model, model_id
  ]
;;

type token_kind =
  | Input
  | Output

let token_kind_label = function
  | Input -> "input"
  | Output -> "output"

let genai_token_labels ~provider ~model_id ~token_kind =
  genai_base_labels ~provider ~model_id
  @ [ Otel_genai.Attr_key.gen_ai_token_type, token_kind_label token_kind ]
;;

let inc_counter ?(delta = 1.0) name ~labels =
  Otel_metric_store.inc_counter name ~labels ~delta ()
;;

let observe_seconds name ~labels seconds =
  Otel_metric_store.observe_histogram name ~labels seconds
;;

let observe_genai_seconds name ~provider ~model_id seconds =
  observe_seconds name ~labels:(genai_base_labels ~provider ~model_id) seconds
;;

let measured_count value = value >= 0

let observe_tokens ~provider ~model_id ~labels kind tokens =
  if measured_count tokens
  then (
    let counter =
      match kind with
      | Input -> Otel_metric_store.metric_llm_provider_input_tokens
      | Output -> Otel_metric_store.metric_llm_provider_output_tokens
    in
    let delta = Float.of_int tokens in
    inc_counter counter ~labels ~delta;
    Otel_metric_store.observe_histogram
      Otel_genai.Metric_name.client_token_usage
      ~labels:(genai_token_labels ~provider ~model_id ~token_kind:kind)
      delta)
;;

let add_genai_attrs attrs =
  Otel_spans.add_attrs
    ~attrs:
      ((Otel_genai.Attr_key.gen_ai_operation_name, `String genai_operation_name)
       :: attrs)
    ()
;;

let measured_count_attrs attrs =
  attrs
  |> List.filter_map (fun (key, value_opt) ->
    match value_opt with
    | Some value when measured_count value -> Some (key, `Int value)
    | Some _ | None -> None)
;;

let non_empty_string_attr key = function
  | Some value when not (String.equal (String.trim value) "") -> [ key, `String value ]
  | Some _ | None -> []
;;

let bool_attr key = function
  | Some value -> [ key, `Bool value ]
  | None -> []
;;

let emit_usage_details
      ?input_tokens
      ?output_tokens
      ?cache_creation_input_tokens
      ?cache_read_input_tokens
      ?reasoning_output_tokens
      ?request_stream
      ?response_model
      ?finish_reason
      ~provider
      ~model_id
      ()
  =
  let detail_attrs =
    measured_count_attrs
      [ Otel_genai.Attr_key.gen_ai_usage_input_tokens, input_tokens
      ; Otel_genai.Attr_key.gen_ai_usage_output_tokens, output_tokens
      ; ( Otel_genai.Attr_key.gen_ai_usage_cache_creation_input_tokens
        , cache_creation_input_tokens )
      ; Otel_genai.Attr_key.gen_ai_usage_cache_read_input_tokens, cache_read_input_tokens
      ; ( Otel_genai.Attr_key.gen_ai_usage_reasoning_output_tokens
        , reasoning_output_tokens )
      ]
  in
  let attrs =
    detail_attrs
    @ non_empty_string_attr Otel_genai.Attr_key.masc_gen_ai_response_finish_reason finish_reason
    @ bool_attr Otel_genai.Attr_key.gen_ai_request_stream request_stream
  in
  (* A run can include several provider calls. An optional response name
     on the ambient span would survive a later call without one. *)
  let response_attrs =
    non_empty_string_attr Otel_genai.Attr_key.gen_ai_response_model response_model
  in
  match attrs, response_attrs with
  | [], [] -> ()
  | _ ->
    let attrs =
      (Otel_genai.Attr_key.gen_ai_provider_name, `String provider)
      :: (Otel_genai.Attr_key.gen_ai_request_model, `String model_id)
      :: attrs
    in
    add_genai_attrs attrs;
    Otel_spans.add_event
      ~name:Otel_genai.Event_name.client_inference_operation_details
      ~attrs:
        ((Otel_genai.Attr_key.gen_ai_operation_name, `String genai_operation_name)
         :: List.rev_append response_attrs attrs)
      ()
;;

let emit_http_status ~provider ~model_id ~status =
  inc_counter
    http_status_metric
    ~labels:
      [ ("provider", provider)
      ; ("model", model_id)
      ; ("status", string_of_int status)
      ]
;;

let unknown_provider = "unknown"

let emit_latency_clamp ~provider ~model_id ~reason =
  inc_counter
    Otel_metric_store.metric_llm_provider_request_latency_clamped
    ~labels:[ ("provider", provider); ("model", model_id); ("reason", reason) ]
;;

let observe_duration ~provider ~model_id ~local ~genai seconds =
  observe_seconds local ~labels:(provider_model_labels ~provider ~model_id) seconds;
  observe_genai_seconds genai ~provider ~model_id seconds
;;

let emit_request_latency ?provider ~model_id ~latency_ms () =
  let provider =
    match provider with
    | Some value when String.trim value <> "" -> value
    | None | Some _ ->
      let reason =
        if String.equal model_id "" then "provider_unknown_no_model_id"
        else "provider_missing"
      in
      emit_latency_clamp ~provider:unknown_provider ~model_id ~reason;
      unknown_provider
  in
  match Duration.of_ms (float_of_int latency_ms) with
  | Error reason ->
    emit_latency_clamp ~provider ~model_id
      ~reason:(Duration.error_label reason ^ "_latency_ms")
  | Ok duration ->
    observe_duration ~provider ~model_id (Duration.seconds duration)
      ~local:Otel_metric_store.metric_llm_provider_request_latency
      ~genai:Otel_genai.Metric_name.client_operation_duration
;;

let emit_capability_drop ~model_id ~field =
  inc_counter
    Otel_metric_store.metric_llm_provider_capability_drops
    ~labels:[ ("model", model_id); ("field", field) ]
;;

let emit_cache_hit ~model_id =
  inc_counter
    Otel_metric_store.metric_llm_provider_cache_hits
    ~labels:(model_labels ~model_id)
;;

let emit_cache_miss ~model_id =
  inc_counter
    Otel_metric_store.metric_llm_provider_cache_misses
    ~labels:(model_labels ~model_id)
;;

let emit_request_start ~provider ~model_id =
  inc_counter
    Otel_metric_store.metric_llm_provider_requests_started
    ~labels:(provider_model_labels ~provider ~model_id)
;;

let emit_provider_error ~provider ~model_id ~message ~reason =
  let reason = Metrics.error_reason_to_string reason in
  let labels = provider_model_labels ~provider ~model_id in
  inc_counter Otel_metric_store.metric_llm_provider_errors ~labels;
  inc_counter
    Otel_metric_store.metric_llm_provider_errors_by_reason
    ~labels:(labels @ [ "error_reason", reason ]);
  Otel_spans.record_error
    ~message
    ~error_type:reason
    ~attrs:
      [ Otel_genai.Attr_key.gen_ai_operation_name, `String genai_operation_name
      ; Otel_genai.Attr_key.gen_ai_provider_name, `String provider
      ; Otel_genai.Attr_key.gen_ai_request_model, `String model_id
      ]
    ()
;;

let emit_error = emit_provider_error ~provider:unknown_provider

let emit_retry ~provider ~model_id ~attempt =
  inc_counter
    Otel_metric_store.metric_llm_provider_retries
    ~labels:
      [ ("provider", provider)
      ; ("model", model_id)
      ; ("attempt", string_of_int attempt)
      ]
;;

let emit_reported_tokens
      ({ provider; model_id; response_model; request_stream; input_tokens; output_tokens }
        : Metrics.token_usage)
  =
  let labels = provider_model_labels ~provider ~model_id in
  Option.iter (observe_tokens ~provider ~model_id ~labels Input) input_tokens;
  Option.iter (observe_tokens ~provider ~model_id ~labels Output) output_tokens;
  emit_usage_details ~provider ~model_id ?response_model ?request_stream ?input_tokens ?output_tokens ()
;;

let emit_token_usage ~provider ~model_id ~input_tokens ~output_tokens =
  emit_reported_tokens
    { provider
    ; model_id
    ; response_model = None
    ; request_stream = None
    ; input_tokens = Some input_tokens
    ; output_tokens = Some output_tokens
    }
;;

let emit_tool_calls ~provider ~model_id ~count =
  if count > 0 then
    inc_counter
      Otel_metric_store.metric_llm_provider_tool_calls
      ~labels:(provider_model_labels ~provider ~model_id)
      ~delta:(float_of_int count)
;;

let observe_streaming ~provider ~model_id ~local ~genai ~invalid sample emit =
  match Duration.of_ms sample with
  | Error reason ->
    inc_counter invalid
      ~labels:[ "provider", provider; "model", model_id; "reason", Duration.error_label reason ]
  | Ok duration ->
    let seconds = Duration.seconds duration in
    observe_duration ~provider ~model_id ~local ~genai seconds;
    emit seconds
;;

let streaming_attrs ~provider ~model_id extra =
  [ Otel_genai.Attr_key.gen_ai_provider_name, `String provider
  ; Otel_genai.Attr_key.gen_ai_request_model, `String model_id
  ; Otel_genai.Attr_key.gen_ai_request_stream, `Bool true
  ]
  @ extra
;;

let emit_streaming_first_chunk ~provider ~model_id ~ttfrc_ms =
  observe_streaming ~provider ~model_id
    ~local:Otel_metric_store.metric_llm_provider_streaming_first_chunk
    ~genai:Otel_genai.Metric_name.client_operation_time_to_first_chunk
    ~invalid:Otel_metric_store.metric_llm_provider_streaming_first_chunk_invalid
    ttfrc_ms (fun seconds ->
      add_genai_attrs
        (streaming_attrs ~provider ~model_id
           [ Otel_genai.Attr_key.gen_ai_response_time_to_first_chunk, `Float seconds ]);
      Otel_spans.add_event
        ~name:"ttfrc.received"
        ~attrs:
          (streaming_attrs
             ~provider
             ~model_id
             [ "masc.gen_ai.streaming.ttfrc_ms", `Float ttfrc_ms ])
        ())
;;

let emit_streaming_chunk ~provider ~model_id ~chunk_index ~inter_chunk_ms =
  observe_streaming ~provider ~model_id
    ~local:Otel_metric_store.metric_llm_provider_streaming_inter_chunk
    ~genai:Otel_genai.Metric_name.client_operation_time_per_output_chunk
    ~invalid:Otel_metric_store.metric_llm_provider_streaming_inter_chunk_invalid
    inter_chunk_ms (fun _ ->
      Otel_spans.add_event
        ~name:"streaming.chunk"
        ~attrs:
          (streaming_attrs
             ~provider
             ~model_id
             [ "masc.gen_ai.streaming.chunk_index", `Int chunk_index
             ; "masc.gen_ai.streaming.inter_chunk_ms", `Float inter_chunk_ms
             ])
        ())
;;

let make_sink () : Metrics.t =
  { Metrics.
    on_cache_hit = emit_cache_hit
  ; on_cache_miss = emit_cache_miss
  ; on_request_start = emit_request_start
  ; on_request_end =
      (fun ~provider ~model_id ~latency_ms ->
        match latency_ms with
        | Some latency_ms -> emit_request_latency ~provider ~model_id ~latency_ms ()
        | None -> ())
  ; on_error = emit_provider_error
  ; on_http_status = emit_http_status
  ; on_capability_drop = emit_capability_drop
  ; on_retry = emit_retry
  ; on_token_usage = emit_reported_tokens
  ; on_tool_calls = emit_tool_calls
  ; on_streaming_first_chunk = emit_streaming_first_chunk
  ; on_streaming_chunk = emit_streaming_chunk
  }
;;

let install () = Metrics.set_global (make_sink ())
