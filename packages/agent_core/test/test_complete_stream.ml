open Agent_core_test_deps
open Llm_provider
open Complete_common
open Complete_stream

let rules =
  [ holds "OpenAI-compatible parser preserves a typed provider error" (fun () ->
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
      | Openai_wire.Openai_undeclared_reasoning_member _ -> false)
  ; holds "OpenAI-compatible parser classifies the DONE sentinel" (fun () ->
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
      | Openai_wire.Openai_undeclared_reasoning_member _ -> false)
  ; holds "OpenAI-compatible parser classifies a normal content chunk" (fun () ->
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
      | Openai_wire.Openai_undeclared_reasoning_member _ -> false)
  ; holds "OpenAI-compatible parser reads only the declared reasoning member" (fun () ->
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
      | Openai_wire.Openai_parse_failed _ -> false)
  ]
;;

let suites = [ "complete_stream", rules ]
