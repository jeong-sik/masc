module Usage = Provider_http_codec.Token_usage
module Stream_model = Provider_http_codec.Stream_model
module Timing = Provider_http_codec.Timing

type t =
  { codec : Provider_http_codec.t
  ; generation : Generation_dispatch.attempt option
  ; streaming_reasoning : Reasoning_dialect.streaming_reasoning
  ; blocks : Streaming.openai_stream_state Lazy.t
    (** The open blocks, for the codecs whose payloads do not name them. *)
  ; mutable reported_model : Stream_model.observation
  ; mutable usage : Usage.observation
  ; mutable start_usage : Usage.observation option
    (** What the first message start reported. *)
  ; mutable ollama_usage : Types.api_usage option * int option
    (** Usage and cache count of the last whole reading. They stay together
        even if a later frame reports only a duration. *)
  ; mutable timings : Types.inference_timings option
    (** Ollama reports them on the [done:true] line; llama-server on its final
        chunk, with [cache_n], the prompt tokens its KV cache reused. *)
  ; mutable upstream_provider : string option
  ; mutable total_token_mismatch : (int * int) option
    (** The first disagreement between the total Gemini reports and the counts
        the backend adds up, so that it is recorded once per response and not
        once per chunk. *)
  ; mutable tool_use_prompt_tokens : int option
  }

type frame =
  { events : Types.sse_event list
  ; telemetry : Telemetry_event.t option
  ; reading : (Yojson.Safe.t * Usage.observation) option
    (** The usage payload of this frame and the usage once it is counted, for
        the codecs that decode a flat start and may derive more events from
        the same payload. {!deliver} counts it once, after seeing which event
        the frame opens with. *)
  }

type decoder =
  | Lines of (string -> frame)
  | Payloads of (event_type:string option -> string -> frame)

(* Native reasoning dialect and inline content framing are independent axes.
   Only the explicit content contract authorizes parsing reply bytes as tags. *)
let inline_reasoning_enabled = function
  | Capabilities.Think_tags | Capabilities.Think_tags_with_chat_replay -> true
  | Capabilities.No_content_inline_reasoning | Capabilities.Content_chunks -> false
;;

let replays_inline_content = function
  | Capabilities.Think_tags_with_chat_replay -> true
  | Capabilities.Think_tags
  | Capabilities.No_content_inline_reasoning
  | Capabilities.Content_chunks -> false
;;

let create ~config ~codec ~provider ~model ~generation =
  { codec
  ; generation
  ; streaming_reasoning = (Reasoning_dialect.for_provider_config config).streaming
  ; blocks =
      lazy
        (let inline = Complete_common.content_inline_reasoning config in
         Streaming.create_openai_stream_state
           ~provider
           ~model
           ~inline_reasoning:(inline_reasoning_enabled inline)
           ~preserve_inline_content:(replays_inline_content inline)
           ())
  ; reported_model = Stream_model.empty
  ; usage = Usage.empty
  ; start_usage = None
  ; ollama_usage = None, None
  ; timings = None
  ; upstream_provider = None
  ; total_token_mismatch = None
  ; tool_use_prompt_tokens = None
  }
;;

let format : Provider_http_codec.t -> Http_error.provider_wire_format = function
  | Ollama_chat -> Ndjson
  | Anthropic_messages | Openai_chat | Openai_responses | Gemini_generate_content | Glm_chat
    -> Sse
;;

let frame_of_event event = { events = [ event ]; telemetry = None; reading = None }
let of_projection (events, telemetry) = { events; telemetry; reading = None }
let is_empty frame = List.is_empty frame.events
let telemetry frame = frame.telemetry
let first_known a b = if Option.is_some a then a else b

let observe_model t json =
  t.reported_model <- Stream_model.observe_response t.reported_model json
;;

let observe_usage t json = t.usage <- Usage.observe t.codec t.usage json

let ollama_line t line =
  let on_usage json ~usage ~cache_read =
    (* The parsed line supplies its own timings below. No older rate may
       survive the replacement of the counters under it. *)
    t.timings <- None;
    t.ollama_usage <- usage, cache_read;
    observe_usage t json
  in
  match Ollama_wire.parse_ollama_ndjson_chunk ~on_model_json:(observe_model t) ~on_usage line with
  | Ollama_parse_failed { raw; reason } ->
    frame_of_event (Types.NDJSONParseFailed { raw; reason })
  | Ollama_provider_error { message; error_type; raw } ->
    frame_of_event (Types.NDJSONError { message; error_type; raw })
  | Ollama_chunk chunk ->
    let says_why_it_ended =
      match chunk.oll_done_reason with
      | Some reason -> not (Api_common.string_is_blank reason)
      | None -> false
    in
    if chunk.oll_is_done && says_why_it_ended
    then Generation_dispatch.terminal t.generation ~evidence:line;
    t.timings <- first_known chunk.oll_timings t.timings;
    of_projection (Streaming.ollama_chunk_to_events (Lazy.force t.blocks) chunk)
;;

let anthropic_payload t ~event_type data =
  let reading = ref None in
  let observe_usage ~start json =
    (* Replayed message_start must have its original meaning even if
       subsequent deltas introduced counters absent from the prelude. *)
    let previous = if start then Usage.empty else t.usage in
    let next, delta = Usage.anthropic_event previous json in
    reading := Some (json, next);
    delta
  in
  let events =
    match
      Anthropic_stream.parse_events
        ~on_start:Backend_anthropic.observe_input_transformations
        ~observe_usage
        event_type
        data
    with
    | [] ->
      [ Types.SSEParseFailed
          { raw = data; reason = "anthropic_sse_parser_returned_no_event" }
      ]
    | _ :: _ as events -> events
  in
  { events; telemetry = None; reading = !reading }
;;

let responses_payload t ~event_type data =
  let reading = ref None in
  let events, telemetry =
    Streaming.responses_sse_to_events
      ~on_model_json:(observe_model t)
      ~on_usage_json:(fun json ->
        reading := Some (json, Usage.observe t.codec t.usage json))
      ?on_terminal:
        (Option.map
           (fun _ evidence -> Generation_dispatch.terminal t.generation ~evidence)
           t.generation)
      (Lazy.force t.blocks)
      event_type
      data
  in
  { events; telemetry; reading = !reading }
;;

let chat_payload t ~message_stopped data =
  let usage_before = t.usage in
  let after_message_stop = message_stopped () in
  let parsed =
    Openai_wire.parse_openai_sse_chunk
      ~after_message_stop
      ~on_payload:(fun json ->
        observe_model t json;
        observe_usage t json)
      ~on_timings:(fun update ->
        t.timings <- Timing.merge_chat ~previous:t.timings (Some update))
      ~streaming_reasoning:t.streaming_reasoning
      data
  in
  let carries_no_usage, upstream_provider =
    match parsed with
    | Openai_empty -> true, None
    | Openai_chunk chunk -> Option.is_none chunk.chunk_usage, chunk.chunk_upstream_provider
    | Openai_done
    | Openai_provider_error _
    | Openai_parse_failed _
    | Openai_undeclared_reasoning_member _ -> false, None
  in
  t.upstream_provider <- first_known upstream_provider t.upstream_provider;
  let events, telemetry =
    Streaming.openai_sse_parse_result_to_events (Lazy.force t.blocks) parsed
  in
  (* A timing or a rejected usage can change the cache evidence without a
     parsed usage. After the stop the response can keep that observation, but
     the event stream is already closed. *)
  if carries_no_usage
     && (not after_message_stop)
     && Usage.cache_changed t.codec ~before:usage_before t.usage
  then (
    let cache_only =
      Types.MessageDelta { stop_reason = None; usage = Some Types.empty_delta_usage }
    in
    of_projection (events @ [ cache_only ], telemetry))
  else of_projection (events, telemetry)
;;

let gemini_payload t ~parse data =
  let parsed, reported = parse data in
  match (parsed : Gemini_wire.gemini_sse_parse_result) with
  | Gemini_chunk chunk ->
    t.total_token_mismatch <- first_known t.total_token_mismatch chunk.gem_total_token_mismatch;
    t.tool_use_prompt_tokens
    <- first_known chunk.gem_tool_use_prompt_tokens t.tool_use_prompt_tokens;
    (match Streaming.gemini_chunk_to_events (Lazy.force t.blocks) chunk with
     | Ok (events, telemetry)
       when reported && Option.is_none chunk.gem_usage && Option.is_none chunk.gem_finish_reason ->
       (* A nonterminal overflow has no compatibility usage and therefore
          no MessageDelta of its own. Deliver the withdrawal immediately. *)
       let delta = Types.MessageDelta { stop_reason = None; usage = Some Types.empty_delta_usage } in
       of_projection (events @ [ delta ], telemetry)
     | Ok projection -> of_projection projection
     | Error { reason } -> frame_of_event (Types.SSEParseFailed { raw = data; reason }))
  | Gemini_provider_error { message; error_type; provider_status; report; raw } ->
    frame_of_event (Types.SSEError { message; error_type; provider_status; report; raw })
  | Gemini_parse_failed { reason; raw } ->
    frame_of_event (Types.SSEParseFailed { raw; reason })
  | Gemini_unsupported_part { part; raw } ->
    frame_of_event
      (Types.SSEUnsupportedPart
         { provider_kind = Provider_kind.Gemini
         ; part = Gemini_part.unsupported_wire_name part
         ; raw
         })
  | Gemini_unsupported_response { response; raw } ->
    frame_of_event
      (Types.SSEUnsupportedResponse
         { provider_kind = Provider_kind.Gemini
         ; response = Gemini_wire.gemini_unsupported_response_wire_name response
         ; raw
         })
;;

let decoder t ~message_stopped =
  match t.codec with
  | Ollama_chat -> Lines (ollama_line t)
  | Anthropic_messages -> Payloads (anthropic_payload t)
  | Openai_responses -> Payloads (responses_payload t)
  | Openai_chat | Glm_chat ->
    Payloads (fun ~event_type:_ data -> chat_payload t ~message_stopped data)
  | Gemini_generate_content ->
    let reported = ref false in
    let on_usage_json json = reported := true; observe_usage t json in
    let read = Gemini_wire.stream_parser ~on_usage_json in
    let parse data =
      reported := false;
      let result = read data in
      result, !reported
    in
    Payloads (fun ~event_type:_ data -> gemini_payload t ~parse data)
;;

type role =
  | Failure
  | Message_start
  | Other

let role_of_event : Types.sse_event -> role = function
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _ -> Failure
  | MessageStart _ -> Message_start
  | Connected
  | ContentBlockStart _
  | ContentBlockDelta _
  | ContentBlockStop _
  | MessageDelta _
  | InlineContentReplay _
  | ResponsesOutputItems _
  | PromptProgress _
  | MessageStop
  | Ping
  | Timeout _
  | StreamIncomplete _ -> Other
;;

let is_failure event = role_of_event event = Failure

let deliver t frame show =
  let with_usage () = Usage.iter_events t.codec t.usage show frame.events in
  match frame.reading, frame.events with
  | None, _ -> with_usage ()
  | Some (json, usage), start :: _ when role_of_event start = Message_start ->
    (match t.start_usage with
     | None ->
       t.start_usage <- Some usage;
       t.usage <- usage;
       with_usage ()
     (* Flat counters lose missing against zero, and lifetimes. The original
        reading is compared as well as the id, model and lifecycle, and a
        retransmitted one is never counted. *)
     | Some first when Usage.observe t.codec Usage.empty json = first -> show start
     | Some _ ->
       show (Types.SSEParseFailed { reason = "message_start_conflict"; raw = "" }))
  | Some (_, usage), _ ->
    t.usage <- usage;
    with_usage ()
;;

let attach t (response : Types.api_response) =
  let response =
    match t.codec with
    | Ollama_chat ->
      let usage, cache_read_input_tokens = t.ollama_usage in
      { response with
        usage
      ; telemetry =
          Some
            (Types.with_reported_cache_usage
               ~cache_creation_input_tokens:None
               ~cache_read_input_tokens
               response.telemetry)
      }
    | Anthropic_messages
    | Openai_chat
    | Openai_responses
    | Gemini_generate_content
    | Glm_chat -> response
  in
  let response =
    match
      t.timings, t.upstream_provider, t.total_token_mismatch, t.tool_use_prompt_tokens
    with
    | None, None, None, None -> response
    | timings, upstream_provider, total_token_mismatch, tool_use_prompt_tokens ->
      let base =
        Option.value response.telemetry ~default:Types.default_inference_telemetry
      in
      { response with
        telemetry =
          Some
            { base with
              timings = first_known timings base.timings
            ; upstream_provider = first_known upstream_provider base.upstream_provider
            ; total_token_mismatch = first_known total_token_mismatch base.total_token_mismatch
            ; tool_use_prompt_tokens =
                first_known tool_use_prompt_tokens base.tool_use_prompt_tokens
            }
      }
  in
  response
  |> Stream_model.attach t.codec t.reported_model
  |> Usage.attach t.codec t.usage
;;

let prompt_ms t =
  Option.bind t.timings (fun (timings : Types.inference_timings) -> timings.prompt_ms)
;;

let prefill_complete t ~provider ~model response =
  match t.timings with
  | Some { prompt_n = Some prompt_eval_tokens; prompt_ms = Some prompt_eval_ms; _ } ->
    let cache_hit = Usage.prefill_cache_hit t.usage response in
    Some
      (Telemetry_event.Prefill_complete
         { provider; model; prompt_eval_tokens; prompt_eval_ms; cache_hit })
  | Some _ | None -> None
;;
