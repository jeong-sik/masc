open Agent_core_test_deps
open Llm_provider

(* Each backend's real wire terminal, run through its own parser and event
   projection, must set the terminal flag, so a clean stream finalizes [Ok]
   and a cut one finalizes [Error]. *)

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

let rules =
  [ holds "clean stream finalizes Ok: OpenAI-compat finish_reason (covers GLM/Kimi)" (fun () ->
      let acc = Complete_stream_acc.create_stream_acc () in
      let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
      accumulate_openai_payload acc st {|{"choices":[{"delta":{},"finish_reason":"stop"}]}|};
      match Complete_stream_acc.finalize_stream_acc acc with
      | Ok _ -> true
      | Error _ -> false)
  ; holds "clean stream finalizes Ok: Anthropic message_delta stop_reason" (fun () ->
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
      | Error _ -> false)
  ; holds "clean stream finalizes Ok: Gemini finishReason" (fun () ->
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
      | Error _ -> false)
  ; holds "clean stream finalizes Ok: Ollama done:true" (fun () ->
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
      | Error _ -> false)
  ; holds "Ollama done without reason finalizes typed incomplete" (fun () ->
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
      | Error (Types.Stream_unsupported_part _) | Error (Types.Stream_unsupported_response _) -> false)
  (* Since #57068 the Responses lifecycle is checked at the terminal event: a
     [response.completed] whose [response] carries no [status] is a malformed
     lifecycle fact, not a stream that merely stopped without a stop reason. It
     still fails closed, but as a typed parse failure that carries the offending
     payload. The same event with a [status] is a clean completion. *)
  ; holds "Responses terminal event without status fails closed as a parse failure" (fun () ->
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
       | Error _ -> false))
  ; holds "truncated stream (no terminal stop_reason) finalizes Error, not phantom Ok" (fun () ->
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
      | Ok _ -> false)
  (* A [data: [DONE]] sentinel proves transport closure, but cannot invent the
     missing model stop reason. The completion stays fail-closed. *)
  ; holds "OpenAI-compat [DONE] without finish_reason fails closed" (fun () ->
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
      | Error (Types.Stream_unsupported_part _) | Error (Types.Stream_unsupported_response _) -> false)
  (* The [DONE] sentinel must not overwrite a real stop_reason that already
     arrived: a [finish_reason: "length"] chunk followed by [data: [DONE]] keeps
     MaxTokens (the sentinel only sets [done_sentinel_seen], which is ignored once
     a stop_reason was received). Guards against the helper turning every
     OpenAI-compat completion into EndTurn. *)
  ; holds "clean stream finalizes Ok: OpenAI-compat finish_reason:length then [DONE] keeps \
         MaxTokens" (fun () ->
      let acc = Complete_stream_acc.create_stream_acc () in
      let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
      accumulate_openai_payload
        acc
        st
        {|{"choices":[{"delta":{"content":"hi"},"finish_reason":"length"}]}|};
      accumulate_openai_payload acc st "[DONE]";
      match Complete_stream_acc.finalize_stream_acc acc with
      | Ok resp -> resp.stop_reason = Types.MaxTokens
      | Error _ -> false)
  (* A provider error remains a typed provider-error event, never [MessageStop]
     or an empty result. The concrete constructor preserves the wire format. *)
  ; holds "OpenAI-compatible provider error result finalizes Error" (fun () ->
      let acc = Complete_stream_acc.create_stream_acc () in
      let st = Streaming.create_openai_stream_state ~provider:"openai" ~model:"m" () in
      accumulate_openai_payload
        acc
        st
        {|{"error":{"type":"rate_limit_exceeded","message":"slow down"}}|};
      match Complete_stream_acc.finalize_stream_acc acc with
      | Error _ -> true
      | Ok _ -> false)
  ]
;;

let suites = [ "stream_terminals", rules ]
