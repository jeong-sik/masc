open Complete_common
module Progress = Complete_stream_progress
module Wire = Complete_stream_wire

let emit_stream_event on_event evt =
  try on_event evt with
  | exn ->
    Reserved_exn.reraise_if_reserved exn;
    Diag.warn
      "complete_stream"
      "stream event callback raised: %s"
      (Printexc.to_string exn)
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

(* One call to the provider: what every attempt it makes is given. *)
type 'clock call =
  { net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; clock : 'clock option
  ; connection_cache : Http_connection.cache option
  ; config : Provider_config.t
  ; messages : Types.message list
  ; tools : Yojson.Safe.t list
  ; provider : string
  ; credential : Completion_attempt.credential
  ; first_event : 'clock Deadline_window.t
  ; body : 'clock Deadline_window.t
  ; idle_timeout_s : float option
  ; latency_counter : latency_counter option
    (** The clock the caller started for the whole call. Only the first attempt
        is measured on it. *)
  ; capture_id : string option
  ; request_wire_observer : Request_wire_observer.try_observe option
  ; on_event : Types.sse_event -> unit
  ; on_telemetry : Telemetry_event.t -> unit
  ; on_gap : chunk_index:int -> inter_chunk_ms:float -> unit
  ; on_status : int -> unit
  ; on_wire_chunk : string -> unit
  }

(* What the two budgets have left. Both are one window from the start of the
   call: creating the cached prefix, the connection, the request and the
   headers all spend from them. *)
type budgets =
  { first_event_s : float option
  ; body_s : float option
  }

type spent =
  { knob : Http_stream_reader.timeout_knob
  ; budget_s : float
  }

let remaining_budgets call =
  let remaining knob window =
    match Deadline_window.remaining window with
    | `Unbounded -> Ok None
    | `Remaining seconds -> Ok (Some seconds)
    | `Spent budget_s -> Error { knob; budget_s }
  in
  let open Result.Syntax in
  let* first_event_s = remaining Http_stream_reader.First_event_timeout call.first_event in
  let+ body_s = remaining Http_stream_reader.Body_timeout call.body in
  { first_event_s; body_s }
;;

let after ~elapsed_s { first_event_s; body_s } =
  (* A rest of zero is a budget that ran out as the headers arrived: the first
     read reports it. *)
  let rest = Option.map (fun budget_s -> Float.max 0.0 (budget_s -. elapsed_s)) in
  { first_event_s = rest first_event_s; body_s = rest body_s }
;;

(* Hands one frame to the accumulator and what it accepts to the consumer. *)
let deliver call progress acc wire frame =
  Progress.frame
    progress
    ~block_kind_at:(Complete_stream_acc.block_kind_at acc)
    ~empty:(Wire.is_empty frame)
    (fun show ->
       Wire.deliver wire frame (fun event ->
         match Complete_stream_acc.resolve_event acc event with
         | Types.Stream_event_accepted event -> show event
         | Types.Stream_event_suppressed -> ()
         | Types.Stream_event_rejected failure ->
           show (if Wire.is_failure event then event else Wire.event_of_failure failure)));
  Option.iter call.on_telemetry (Wire.telemetry frame)
;;

(* Reads until the provider ends the stream or the accumulator has failed it.
   A failed stream will not use another byte, so the read stops with the
   judgement: reading on would hold the socket and pay for output until the
   provider's own end or a deadline.

   It is the close time that moves, not whether it closes. A body left unread
   ends [Http_client.with_post_stream] as [`Not_drained], so a cached
   connection is closed here, not parked. The exception is an NDJSON final line
   with no trailing newline, where [Buf_read.line] consumes to EOF and parking
   is then correct, the body being spent. *)
let read_frames call progress acc wire { first_event_s; body_s } reader =
  let take frame raw =
    (* The answer's end is settled while the payload is decoded, before anyone
       is shown the bytes. *)
    call.on_wire_chunk raw;
    deliver call progress acc wire frame;
    if Complete_stream_acc.stream_failed acc
    then Http_stream_reader.Stop
    else Http_stream_reader.Continue (Progress.take_output progress)
  in
  match
    Wire.decoder wire ~message_stopped:(fun () -> Complete_stream_acc.message_stopped acc)
  with
  | Wire.Lines decode ->
    Http_stream_reader.read_ndjson
      ?clock:call.clock
      ?idle_timeout:call.idle_timeout_s
      ?first_event_timeout:first_event_s
      ?body_timeout:body_s
      ~reader
      ~on_line:(fun line -> take (decode line) line)
      ()
  | Wire.Payloads decode ->
    Http_stream_reader.read_sse
      ?clock:call.clock
      ?idle_timeout:call.idle_timeout_s
      ?first_event_timeout:first_event_s
      ?body_timeout:body_s
      ~max_event_bytes:(Completion_attempt.max_response_bytes call.config)
      ~reader
      ~on_bodiless_body:(fun body ->
        (* A 200 accepted as SSE whose body is a bare JSON error object, not an
           event stream: read the envelope as an in-stream error so its declared
           status reaches retry classification. Anything else is left to the
           usual incomplete-stream failure at the end. *)
        Option.iter
          (fun event -> deliver call progress acc wire (Wire.frame_of_event event))
          (Streaming.sse_error_event_of_bodiless_body ~raw:body body))
      ~on_data:(fun ~event_type data -> take (decode ~event_type data) data)
      ()
;;

let assembled call progress acc ~wire_format =
  match Complete_stream_acc.finalize_stream_acc acc with
  | Ok _ as message ->
    Progress.finish progress Telemetry_event.Terminal_done;
    message
  | Error failure ->
    (* A failure no event carried: the stream ended before its message did. *)
    if not (Complete_stream_acc.stream_failed acc)
    then call.on_event (Wire.event_of_failure failure);
    let { Complete_stream_error.error; diagnostic } =
      Complete_stream_error.project_stream_error ~wire_format failure
    in
    Option.iter Complete_stream_diagnostic.dump_refused_frame diagnostic;
    Progress.finish
      progress
      (Telemetry_event.Terminal_error
         (Complete_stream_error.terminal_label ~wire_format failure error));
    Error error
;;

(* The body of a 200. It returns with the summary finished, whichever way the
   read ended.

   There is no wall-clock cutoff for a stream that only thinks: reasoning
   deltas are liveness, and [idle_timeout_s] bounds the gap between them. How
   long a turn may take is the caller's to say. *)
let read_body call progress wire ~wire_format budgets reader =
  let acc = Complete_stream_acc.create_stream_acc () in
  (* Typed here and not routed through [SSEParseFailed]: an oversized payload is
     not malformed syntax, and sizes written into a [reason] string would hand
     downstream a classification it has to parse again. *)
  let oversized ~actual_bytes ~limit_bytes =
    Progress.finish
      progress
      (Telemetry_event.Terminal_error
         (Complete_stream_error.wire_error_terminal_label wire_format));
    Error
      (Complete_stream_error.http_error_of_oversized_payload
         ~wire_format
         ~actual_bytes
         ~limit_bytes)
  in
  match read_frames call progress acc wire budgets reader with
  | () -> assembled call progress acc ~wire_format
  | exception Http_stream_reader.Sse_event_too_large { actual_bytes; limit_bytes } ->
    oversized ~actual_bytes:(Some actual_bytes) ~limit_bytes
  (* The same policy one level down: a single line larger than the buffered
     reader's [max_size]. [read_ndjson] has no accumulator, so an oversized
     NDJSON line can only surface this way. *)
  | exception Eio.Buf_read.Buffer_limit_exceeded ->
    oversized ~actual_bytes:None ~limit_bytes:Api_common.max_response_body
  | exception Eio.Time.Timeout ->
    (* Name the knob that armed this deadline: until the first output it is the
       first-event or the body budget, and naming the idle one would send the
       operator to a value that had no effect on the phase that failed. *)
    let knob =
      Http_stream_reader.governing_timeout_knob
        ~phase:(Progress.budget_phase progress)
        ~first_event_timeout:budgets.first_event_s
        ~body_timeout:budgets.body_s
        ~idle_timeout:call.idle_timeout_s
    in
    Error
      (Progress.timed_out
         progress
         ~knob
         (Printf.sprintf
            "%s deadline exceeded while %s"
            (Http_stream_reader.timeout_knob_to_param knob)
            (Progress.waiting_label progress)))
;;

let completed call progress wire ~latency response =
  let latency_ms = latency_ms_int latency in
  let response = Wire.attach wire response in
  Option.iter
    call.on_telemetry
    (Wire.prefill_complete
       wire
       ~provider:call.provider
       ~model:call.config.model_id
       response);
  let reasoning_prefix =
    Backend_anthropic.transmitted_reasoning_prefix
      ~config:call.config
      ~messages:call.messages
      ~tools:call.tools
      ~response_content:response.Types.content
      ()
  in
  patch_telemetry
    response
    ~config:call.config
    ~ttfrc_ms:(Progress.first_chunk_ms progress)
    ~prefill_ms:(Wire.prompt_ms wire)
    ~reasoning_prefix
    latency_ms
;;

let status_of_refusal = function
  | Http_error.HttpError { code; _ } -> Some code
  | Http_error.NetworkError _
  | Http_error.Connect_failed _
  | Http_error.TimeoutError _
  | Http_error.AcceptRejected _
  | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure _ -> None
;;

(* One attempt, and the one after it when a 401 is answered with a new
   credential. Only the attempt that decides the call observes the request
   bytes, the HTTP status and a summary of an exchange that never streamed. *)
let rec send call attempt (request : serialized_http_request) =
  let { config; provider; messages; _ } = call in
  let observe_wire =
    Completion_attempt.wire_observation
      ~stream:true
      ~capture_id:call.capture_id
      ~request_wire_observer:call.request_wire_observer
      ~config
      ~messages
      request
  in
  if Completion_attempt.is_last attempt then observe_wire ();
  let latency =
    match call.latency_counter with
    | Some counter when attempt.Completion_attempt.first -> counter
    | Some _ | None -> start_latency_counter ?clock:call.clock ()
  in
  let progress =
    Progress.create
      ~provider
      ~model:config.model_id
      ~latency
      ~on_event:call.on_event
      ~on_telemetry:call.on_telemetry
      ~on_gap:call.on_gap
  in
  match remaining_budgets call with
  | Error { knob; budget_s } ->
    observe_wire ();
    Error
      (Progress.timed_out
         progress
         ~knob
         (Printf.sprintf
            "%s deadline exceeded after %.3fs"
            (Http_stream_reader.timeout_knob_to_param knob)
            budget_s))
  | Ok budgets ->
    let url = Complete_sampling.request_url ~config ~stream:true in
    let headers = Completion_attempt.request_headers call.credential ~body:request.body in
    let generation =
      Generation_dispatch.prepare
        config.generation_authority
        ~url
        ~headers
        ~body_sha256:request.body_sha256
    in
    let wire =
      Wire.create
        ~config
        ~codec:request.http_codec
        ~provider
        ~model:config.model_id
        ~generation
    in
    let undecided_status = ref None in
    let exchange () =
      with_request_metadata ~body:request.body (fun () ->
        Http_client.with_post_stream
          ?before_send:(generation_before_send generation)
          ?cache:call.connection_cache
          ?clock:call.clock
          ?connect_timeout_s:config.connect_timeout_s
          ?first_event_timeout_s:
            (Completion_attempt.shorter budgets.first_event_s budgets.body_s)
          ~on_response_status:(fun status ->
            if Completion_attempt.may_send_again attempt ~status
            then undecided_status := Some status
            else (
              observe_wire ();
              call.on_status status))
          ~net:call.net
          ~url
          ~headers
          ~body:request.body
          ~f:(fun ~pre_header_elapsed_s reader ->
            call.on_event Types.Connected;
            read_body
              call
              progress
              wire
              ~wire_format:(Wire.format request.http_codec)
              (after ~elapsed_s:pre_header_elapsed_s budgets)
              reader)
          ())
    in
    (match exchange () with
     | exception (Eio.Cancel.Cancelled _ as exn) ->
       let backtrace = Printexc.get_raw_backtrace () in
       Eio.Cancel.protect (fun () ->
         observe_wire ();
         Progress.finish progress Telemetry_event.Terminal_cancelled);
       Printexc.raise_with_backtrace exn backtrace
     | Ok (Ok response) ->
       observe_wire ();
       Ok (completed call progress wire ~latency response)
     | Ok (Error error) ->
       observe_wire ();
       (* Downstream classification ([Retry.classify_error]) reads the status
          alone, so the codec reads the refusal here, while the provider
          identity is still known. *)
       Error (provider_refusal ~http_codec:request.http_codec error)
     | Error error ->
       (* No body was read: a status other than 2xx, or the transport failed. *)
       let refusal = provider_refusal ~http_codec:request.http_codec error in
       let decided label =
         observe_wire ();
         Option.iter call.on_status !undecided_status;
         Progress.finish progress (Telemetry_event.Terminal_error label)
       in
       (match
          Option.bind (status_of_refusal refusal) (fun status ->
            Completion_attempt.after_unauthorized attempt call.credential ~status)
        with
        | Some (Ok next) -> send call next request
        | Some (Error error) ->
          decided "auth_refresh_failed";
          Error error
        | None ->
          (* A refused cached prefix is followed by the plain request, whose
             summary is the one of the call. *)
          if not
               (attempt.cached_prefix
                && Gemini_context_cache.is_cached_content_error refusal)
          then decided "transport_error";
          Error refusal))
;;

let complete_stream_http
      ~sw:_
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
      ?on_telemetry
      ?(metrics = Metrics.get_global ())
      ?connection_cache
      ~(config : Provider_config.t)
      ~messages
      ~tools
      ~on_event
      ()
  =
  match
    Completion_attempt.final_request ~stream:true ~admitted_body ~config ~messages ~tools
  with
  | Error error -> Completion_attempt.not_sent ~admitted_body (Error error)
  | Ok request ->
    let deadline ~operation ~parameter timeout_s =
      Http_client.resolve_explicit_deadline ~operation ~parameter ~clock ~timeout_s
    in
    let ready =
      let open Result.Syntax in
      let* (_ : _ Http_client.explicit_deadline) =
        deadline
          ~operation:"with_post_stream"
          ~parameter:"connect_timeout_s"
          config.connect_timeout_s
      in
      let* first_event =
        deadline
          ~operation:"with_post_stream"
          ~parameter:"first_event_timeout_s"
          first_event_timeout_s
      in
      let* body =
        deadline
          ~operation:"complete_stream_http"
          ~parameter:"body_timeout_s"
          body_timeout_s
      in
      let+ credential = Completion_attempt.credential config in
      credential, first_event, body
    in
    (match ready with
     | Error error -> Completion_outcome.after_serialization ~request (Error error)
     | Ok (credential, first_event, body) ->
       let provider = Provider_registry.provider_name_of_config config in
       let model_id = config.model_id in
       let call =
         { net
         ; clock
         ; connection_cache
         ; config
         ; messages
         ; tools
         ; provider
         ; credential
         ; first_event = Deadline_window.open_ first_event
         ; body = Deadline_window.open_ body
         ; idle_timeout_s = stream_idle_timeout_s
         ; latency_counter
         ; capture_id
         ; request_wire_observer
         ; on_event = emit_stream_event on_event
         ; on_telemetry =
             (fun event ->
               record_streaming_metrics metrics event;
               Option.iter (fun report -> report event) on_telemetry)
         ; on_gap =
             (fun ~chunk_index ~inter_chunk_ms ->
               Metrics.deliver (fun () ->
                 metrics.on_streaming_chunk ~provider ~model_id ~chunk_index ~inter_chunk_ms))
         ; on_status =
             (fun status ->
               match on_http_status with
               | Some report -> report ~provider ~model_id ~status
               | None ->
                 Metrics.deliver (fun () ->
                   metrics.on_http_status ~provider ~model_id ~status))
         ; on_wire_chunk =
             (fun chunk ->
               (* One redacted observation offered to the caller without
                  blocking. Queueing, persistence, capacity and retries stay
                  outside the provider boundary. *)
               Option.iter
                 (fun observe ->
                    Http_client.run_stream_observer (fun () ->
                      observe ~provider ~model:model_id ~chunk))
                 observe_wire_chunk)
         }
       in
       Completion_attempt.in_order
         ~net
         ?clock
         ?connection_cache
         ~stream:true
         ~remaining:(fun () ->
           match remaining_budgets call with
           | Ok { first_event_s; body_s } ->
             Ok (Completion_attempt.shorter first_event_s body_s)
           | Error { knob = _; budget_s = _ } -> Error `Spent)
         ~error_of:(function
           | Ok _ -> None
           | Error error -> Some error)
         ~refused:Result.error
         ~messages
         ~tools
         credential
         request
         (send call))
;;
