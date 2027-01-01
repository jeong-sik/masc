open Agent_core_test_deps
open Llm_provider
open Types
open Ollama_wire

let rules =
  [ (* ── parse_ollama_ndjson_chunk tests ──────────────────────── *)
    holds "parse_ollama_ndjson_chunk: content delta line" (fun () ->
      let line =
        {|{"model":"qwen3:8b","message":{"role":"assistant","content":"hi"},"done":false}|}
      in
      match parse_ollama_ndjson_chunk line with
      | Ollama_parse_failed _ | Ollama_provider_error _ -> false
      | Ollama_chunk c ->
        c.oll_model = "qwen3:8b"
        && c.oll_delta_content = Some "hi"
        && c.oll_delta_thinking = None
        && c.oll_tool_calls = []
        && (not c.oll_is_done)
        && c.oll_usage = None
        && c.oll_timings = None)
  ; holds "parse_ollama_ndjson_chunk: done line carries timings + usage" (fun () ->
      let line =
        {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},
       "done_reason":"stop","done":true,
       "prompt_eval_count":15,"prompt_eval_duration":300000000,
       "eval_count":50,"eval_duration":1000000000}|}
      in
      match parse_ollama_ndjson_chunk line with
      | Ollama_parse_failed _ | Ollama_provider_error _ -> false
      | Ollama_chunk c ->
        c.oll_is_done
        && c.oll_done_reason = Some "stop"
        && (match c.oll_usage with
            | Some u -> u.input_tokens = 15 && u.output_tokens = 50
            | None -> false)
        &&
          (match c.oll_timings with
          | Some t ->
            t.predicted_n = Some 50
            && t.prompt_n = Some 15
            && (match t.predicted_per_second with
                | Some v -> abs_float (v -. 50.0) < 0.001
                | None -> false)
            &&
              (match t.prompt_per_second with
              | Some v -> abs_float (v -. 50.0) < 0.001
              | None -> false)
          | None -> false))
  ; holds "parse_ollama_ndjson_chunk: zero eval_duration → per_second None" (fun () ->
      let line =
        {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},
       "done":true,"eval_count":10,"eval_duration":0}|}
      in
      match parse_ollama_ndjson_chunk line with
      | Ollama_chunk c ->
        (match c.oll_timings with
         | Some t -> t.predicted_n = Some 10 && t.predicted_per_second = None
         | None -> false)
      | Ollama_parse_failed _ | Ollama_provider_error _ -> false)
  ; holds "parse_ollama_ndjson_chunk: tool_calls fully formed in done line" (fun () ->
      let line =
        {|{"model":"qwen3:8b","message":{"role":"assistant","content":"",
       "tool_calls":[{"function":{"name":"foo","arguments":{"x":1}}}]},
       "done":true,"done_reason":"tool_calls"}|}
      in
      match parse_ollama_ndjson_chunk line with
      | Ollama_parse_failed _ | Ollama_provider_error _ -> false
      | Ollama_chunk c ->
        (match c.oll_tool_calls with
         | [ tc ] ->
           tc.oll_tc_name = Some "foo"
           &&
             (match tc.oll_tc_arguments with
             | Some (Openai_wire.Args_fragment args | Openai_wire.Args_complete args) ->
               let json = Yojson.Safe.from_string args in
               json |> Yojson.Safe.Util.member "x" |> Yojson.Safe.Util.to_int = 1
             | None -> false)
         | unexpected_tool_calls ->
           let (_ : ollama_tool_call_delta list) = unexpected_tool_calls in
           false))
  ; holds "parse_ollama_ndjson_chunk: malformed json is explicit" (fun () ->
      match parse_ollama_ndjson_chunk "{not valid" with
      | Ollama_parse_failed _ -> true
      | Ollama_chunk _ | Ollama_provider_error _ -> false)
  ; holds "parse_ollama_ndjson_chunk: provider error is explicit" (fun () ->
      match parse_ollama_ndjson_chunk {|{"error":"model failed"}|} with
      | Ollama_provider_error { message; error_type = None; raw } ->
        message = "model failed" && raw = {|{"error":"model failed"}|}
      | Ollama_chunk _ | Ollama_parse_failed _ -> false
      | Ollama_provider_error { error_type = Some _; _ } -> false)
  ; holds "parse_ollama_ndjson_chunk: missing provider message does not copy raw" (fun () ->
      let raw = {|{"error":{"type":"server_error","detail":"opaque"}}|} in
      match parse_ollama_ndjson_chunk raw with
      | Ollama_provider_error { message; error_type = Some "server_error"; raw = r } ->
        message = "" && r = raw
      | Ollama_chunk _ | Ollama_parse_failed _ -> false
      | Ollama_provider_error { error_type = None; _ } -> false
      | Ollama_provider_error { error_type = Some _; _ } -> false)
  ; holds "parse_ollama_ndjson_chunk: done with explicit zero counts keeps the reading" (fun () ->
      let line =
        {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},
       "done_reason":"stop","done":true,
       "prompt_eval_count":0,"eval_count":0}|}
      in
      match parse_ollama_ndjson_chunk line with
      | Ollama_chunk c -> c.oll_is_done && c.oll_usage = Some Types.zero_api_usage
      | Ollama_parse_failed _ | Ollama_provider_error _ -> false)
  ]
;;

let suites = [ "ollama_wire", rules ]
