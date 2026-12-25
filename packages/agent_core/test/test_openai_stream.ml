open Agent_core_test_deps
open Llm_provider
open Types
open Openai_wire
open Openai_stream_state
open Openai_stream

let test_tool_use_start_with_name = function
  | ContentBlockStart { index; content_type = "tool_use"; tool_name; _ } ->
    Some (index, tool_name)
  | MessageStart _
  | ContentBlockStart _
  | ContentBlockDelta _
  | ContentBlockStop _
  | MessageDelta _
  | MessageStop
  | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | Connected
  | Timeout _
  | StreamIncomplete _ -> None
;;

let test_tool_use_start = function
  | ContentBlockStart { content_type = "tool_use"; _ } -> Some ()
  | MessageStart _
  | ContentBlockStart _
  | ContentBlockDelta _
  | ContentBlockStop _
  | MessageDelta _
  | MessageStop
  | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | Connected
  | Timeout _
  | StreamIncomplete _ -> None
;;

let test_input_json_delta = function
  | ContentBlockDelta { index; delta = InputJsonDelta s } -> Some (index, s)
  | MessageStart _
  | ContentBlockStart _
  | ContentBlockDelta
      { delta =
          ( TextDelta _
          | TextSnapshot _
          | (ThinkingDelta _ | ThinkingSnapshot _)
          | ThinkingSignatureDelta _
          | RedactedThinkingSnapshot _
          | ReasoningDetailsDelta _
          | InputJsonSnapshot _
          | MediaDelta _ )
      ; _
      }
  | ContentBlockStop _
  | MessageDelta _
  | MessageStop
  | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | Connected
  | Timeout _
  | StreamIncomplete _ -> None
;;

(* The inline-reasoning split. *)
let test_event_thinking = function
  | ContentBlockDelta { delta = ThinkingDelta s | ThinkingSnapshot s; _ } -> Some s
  | ContentBlockDelta { delta = (TextDelta _ | (TextSnapshot _ | (ThinkingSignatureDelta _ | (RedactedThinkingSnapshot _ | (ReasoningDetailsDelta _ | (InputJsonDelta _ | (InputJsonSnapshot _ | MediaDelta _)))))));_}
  | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | Connected | MessageStart _ | ContentBlockStart _ | ContentBlockStop _
  | MessageDelta _ | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _
  | SSEUnknownEventType _ | SSEUnsupportedPart _ | SSEUnsupportedResponse _ | Timeout _
  | StreamIncomplete _ -> None
;;

let test_reply_text = function
  | ContentBlockDelta { delta = TextDelta s; _ } -> Some s
  | ContentBlockDelta { delta = (TextSnapshot _ | ((ThinkingDelta _ | ThinkingSnapshot _) | (ThinkingSignatureDelta _ | (RedactedThinkingSnapshot _ | (ReasoningDetailsDelta _ | (InputJsonDelta _ | (InputJsonSnapshot _ | MediaDelta _)))))));_}
  | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | Connected | MessageStart _ | ContentBlockStart _ | ContentBlockStop _
  | MessageDelta _ | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _
  | SSEUnknownEventType _ | SSEUnsupportedPart _ | SSEUnsupportedResponse _ | Timeout _
  | StreamIncomplete _ -> None
;;

let test_content_chunk ?(finish_reason = None) content =
  { chunk_id = "c"
  ; chunk_model = "minimax-m3"
  ; delta_content = Some content
  ; delta_refusal = false
  ; delta_reasoning = None
  ; delta_reasoning_details = None
  ; delta_tool_calls = []
  ; delta_images = []
  ; finish_reason
  ; chunk_usage = None
  ; chunk_timings = None
  ; chunk_upstream_provider = None
  }
;;

let test_block_starts (events : sse_event list) =
  List.filter_map (function
    | ContentBlockStart {index;content_type;_} -> Some (index,content_type)
    | MessageStart _ | ContentBlockDelta _ | ContentBlockStop _ | MessageDelta _
    | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _
    | NDJSONParseFailed _ | SSEUnknownEventType _ | SSEUnsupportedPart _
    | SSEUnsupportedResponse _ | Connected | Timeout _ | StreamIncomplete _ -> None) events
;;

let test_block_deltas (events : sse_event list) =
  List.filter_map (function
    | ContentBlockDelta {index;delta} -> Some (index,delta)
    | MessageStart _ | ContentBlockStart _ | ContentBlockStop _ | MessageDelta _
    | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _
    | NDJSONParseFailed _ | SSEUnknownEventType _ | SSEUnsupportedPart _
    | SSEUnsupportedResponse _ | Connected | Timeout _ | StreamIncomplete _ -> None) events
;;

let test_is_parse_failed : sse_event -> bool = function
  | SSEParseFailed _ | SSEUndeclaredReasoningMember _ -> true
  | MessageStart _ | ContentBlockStart _ | ContentBlockDelta _ | ContentBlockStop _
  | MessageDelta _ | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | SSEError _ | NDJSONError _
  | NDJSONParseFailed _ | SSEUnknownEventType _ | SSEUnsupportedPart _
  | SSEUnsupportedResponse _ | Connected | Timeout _ | StreamIncomplete _ -> false
;;

let test_thinking_text : content_delta -> string option = function
  | ThinkingDelta text | ThinkingSnapshot text -> Some text
  | TextDelta _ | TextSnapshot _ | ThinkingSignatureDelta _ | RedactedThinkingSnapshot _
  | ReasoningDetailsDelta _ | InputJsonDelta _ | InputJsonSnapshot _ | MediaDelta _ -> None
;;

let test_visible_text : content_delta -> string option = function
  | TextDelta text -> Some text
  | TextSnapshot _ | (ThinkingDelta _ | ThinkingSnapshot _) | ThinkingSignatureDelta _ | RedactedThinkingSnapshot _
  | ReasoningDetailsDelta _ | InputJsonDelta _ | InputJsonSnapshot _ | MediaDelta _ -> None
;;

let rules =
  [ holds "openai_chunk_to_events: parallel tool calls sharing wire index:0 get distinct blocks" (fun () ->
      (* minimax-m3 (Ollama Cloud) stamps every parallel tool call index:0 but gives
         each a distinct id. Blocks are keyed by id so the three calls do not collapse
         into one buffer whose concatenated arguments are not one JSON object. *)
      let mk id name args : openai_tool_call_delta =
        { tc_index = 0
        ; tc_id = Some id
        ; tc_name = Some name
        ; tc_arguments = Some (Args_fragment args)
        }
      in
      let state = create_openai_stream_state () in
      let chunk =
        { chunk_id = "c"
        ; chunk_model = "minimax-m3"
        ; delta_content = None
        ; delta_refusal = false
        ; delta_reasoning = None
        ; delta_reasoning_details = None
        ; delta_tool_calls =
            [ mk "a" "list_tasks" {|{"limit":5}|}
            ; mk "b" "run_shell" {|{"argv":["git"]}|}
            ; mk "c" "read_file" {|{"file_path":"x"}|}
            ]
        ; delta_images = []
        ; finish_reason = None
        ; chunk_usage = None
        ; chunk_timings = None
        ; chunk_upstream_provider = None
        }
      in
      let events, _ = openai_chunk_to_events state chunk in
      let starts = List.filter_map test_tool_use_start_with_name events in
      let deltas = List.filter_map test_input_json_delta events in
      starts = [ 0, Some "list_tasks"; 1, Some "run_shell"; 2, Some "read_file" ]
      && deltas = [ 0, {|{"limit":5}|}; 1, {|{"argv":["git"]}|}; 2, {|{"file_path":"x"}|} ])
  ; holds "minimax-m3 declares inline reasoning without losing its reasoning stream" (fun () ->
      (* Both halves matter. The declaration is worthless if it does not reach the
         capability record, and folding it into [reasoning_streaming_format] would
         displace [Delta_reasoning_field_and_details] and cost the model the reasoning it
         already streams correctly. *)
      match Capabilities.for_model_id "minimax-m3" with
      | None -> false
      | Some caps ->
        let inline =
          match caps.Capabilities.content_inline_reasoning with
          | Capabilities.Think_tags | Capabilities.Think_tags_with_chat_replay -> true
          | Capabilities.No_content_inline_reasoning | Capabilities.Content_chunks -> false
        in
        let stream_intact =
          match (Reasoning_dialect.of_capabilities caps).streaming with
          | Reasoning_dialect.Delta_field_and_details "reasoning_content" -> true
          | Reasoning_dialect.Delta_field_and_details _
          | Reasoning_dialect.No_streaming_reasoning
          | Reasoning_dialect.Delta_field _
          | Reasoning_dialect.Delta_field_either _
          | Reasoning_dialect.Template_parser -> false
        in
        inline && stream_intact)
  ; holds "openai_chunk_to_events: a declared template model keeps reasoning out of the reply" (fun () ->
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let events, _ =
        openai_chunk_to_events state (test_content_chunk "<think>weighing</think>the answer")
      in
      List.filter_map test_event_thinking events = [ "weighing" ]
      && List.filter_map test_reply_text events = [ "the answer" ])
  ; holds "openai_chunk_to_events: an undeclared model keeps every byte of its content" (fun () ->
      (* The split is a declaration, not a guess about text that looks like a tag. *)
      let state = create_openai_stream_state () in
      let events, _ =
        openai_chunk_to_events state (test_content_chunk "<think>weighing</think>the answer")
      in
      List.filter_map test_event_thinking events = []
      && List.filter_map test_reply_text events = [ "<think>weighing</think>the answer" ])
  ; holds "openai_chunk_to_events: a tag split across chunks leaks no fragment" (fun () ->
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let feed content =
        fst (openai_chunk_to_events state (test_content_chunk content))
      in
      (* Bound in order: [@] does not fix the order its arguments are evaluated in,
         and a stream fed backwards proves nothing. *)
      let first = feed "<thi" in
      let second = feed "nk>mid</th" in
      let third = feed "ink>done" in
      let events = first @ second @ third in
      List.filter_map test_event_thinking events = [ "mid" ]
      && List.filter_map test_reply_text events = [ "done" ])
  ; holds "openai_chunk_to_events: a cut thought is released as reasoning at stream end" (fun () ->
      (* Every unbalanced block measured on the live fleet was short exactly one
         closing tag. The held bytes are reasoning, not reply, and not nothing. *)
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let opened, _ = openai_chunk_to_events state (test_content_chunk "<think>cut off") in
      let terminal, _ =
        openai_chunk_to_events
          state
          { (test_content_chunk "") with finish_reason = Some "stop" }
      in
      let events = opened @ terminal in
      List.filter_map test_event_thinking events = [ "cut off" ]
      && List.filter_map test_reply_text events = [])
  ; holds "openai_chunk_to_events: id-less continuation fragment stays in its call's block" (fun () ->
      (* OpenAI streams a tool call's id and name only on its first chunk, then sends
         argument fragments carrying just the index. An id-less continuation must
         route back to the block opened for that index, not open a new one. *)
      let base =
        { chunk_id = "c"
        ; chunk_model = "m"
        ; delta_content = None
        ; delta_refusal = false
        ; delta_reasoning = None
        ; delta_reasoning_details = None
        ; delta_tool_calls = []
        ; delta_images = []
        ; finish_reason = None
        ; chunk_usage = None
        ; chunk_timings = None
        ; chunk_upstream_provider = None
        }
      in
      let state = create_openai_stream_state () in
      let ev1, _ =
        openai_chunk_to_events
          state
          { base with
            delta_tool_calls =
              [ { tc_index = 0
                ; tc_id = Some "a"
                ; tc_name = Some "calc"
                ; tc_arguments = Some (Args_fragment {|{"x":|})
                }
              ]
          }
      in
      let ev2, _ =
        openai_chunk_to_events
          state
          { base with
            delta_tool_calls =
              [ { tc_index = 0
                ; tc_id = None
                ; tc_name = None
                ; tc_arguments = Some (Args_fragment {|1}|})
                }
              ]
          }
      in
      let starts = List.filter_map test_tool_use_start (ev1 @ ev2) in
      let deltas = List.filter_map test_input_json_delta (ev1 @ ev2) in
      List.length starts = 1 && deltas = [ 0, {|{"x":|}; 0, {|1}|} ])
  ; holds "openai_chunk_to_events: gemma-style fragmented parallel calls keep distinct blocks" (fun () ->
      (* gemma4-coder-fable5 (RunPod llama-server) emits parallel tool calls the
         spec-compliant way: distinct wire indices, id and name only on each call's
         first chunk, then argument fragments carrying just the index. Each call's
         fragments must accumulate into its own block (one Start per call, fragments
         routed back by index). Captured wire, 2026-06-30. *)
      let base =
        { chunk_id = "c"
        ; chunk_model = "gemma4-coder-fable5"
        ; delta_content = None
        ; delta_refusal = false
        ; delta_reasoning = None
        ; delta_reasoning_details = None
        ; delta_tool_calls = []
        ; delta_images = []
        ; finish_reason = None
        ; chunk_usage = None
        ; chunk_timings = None
        ; chunk_upstream_provider = None
        }
      in
      let tc tc_index tc_id tc_name args =
        { tc_index; tc_id; tc_name; tc_arguments = Some (Args_fragment args) }
      in
      let state = create_openai_stream_state () in
      let chunks =
        [ [ tc 0 (Some "a") (Some "list_tasks") {|{"li|} ]
        ; [ tc 0 None None {|mit":5}|} ]
        ; [ tc 1 (Some "b") (Some "run_shell") {|{"ar|} ]
        ; [ tc 1 None None {|gv":["git"]}|} ]
        ]
      in
      let events =
        List.concat_map
          (fun tcs -> fst (openai_chunk_to_events state { base with delta_tool_calls = tcs }))
          chunks
      in
      let starts =
        List.filter_map
          (function
            | ContentBlockStart { index; content_type = "tool_use"; tool_name; _ } ->
              Some (index, tool_name)
            | MessageStart _
            | ContentBlockStart _
            | ContentBlockDelta _
            | ContentBlockStop _
            | MessageDelta _
            | MessageStop
            | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
            | SSEError _
            | NDJSONError _
            | SSEParseFailed _
            | SSEUndeclaredReasoningMember _
            | NDJSONParseFailed _
            | SSEUnknownEventType _
            | SSEUnsupportedPart _
            | SSEUnsupportedResponse _
            | Connected
            | Timeout _
            | StreamIncomplete _ -> None)
          events
      in
      let deltas =
        List.filter_map
          (function
            | ContentBlockDelta { index; delta = InputJsonDelta s } -> Some (index, s)
            | MessageStart _
            | ContentBlockStart _
            | ContentBlockDelta
                { delta =
                    ( TextDelta _
                    | TextSnapshot _
                    | (ThinkingDelta _ | ThinkingSnapshot _)
                    | ThinkingSignatureDelta _
                    | RedactedThinkingSnapshot _
                    | ReasoningDetailsDelta _
                    | InputJsonSnapshot _
                    | MediaDelta _ )
                ; _
                }
            | ContentBlockStop _
            | MessageDelta _
            | MessageStop
            | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
            | SSEError _
            | NDJSONError _
            | SSEParseFailed _
            | SSEUndeclaredReasoningMember _
            | NDJSONParseFailed _
            | SSEUnknownEventType _
            | SSEUnsupportedPart _
            | SSEUnsupportedResponse _
            | Connected
            | Timeout _
            | StreamIncomplete _ -> None)
          events
      in
      starts = [ 0, Some "list_tasks"; 1, Some "run_shell" ]
      && deltas = [ 0, {|{"li|}; 0, {|mit":5}|}; 1, {|{"ar|}; 1, {|gv":["git"]}|} ])
  ; holds "openai_chunk_to_events: id-less continuation on ambiguous index fails loud" (fun () ->
      let base =
        { chunk_id = "c"
        ; chunk_model = "minimax-m3"
        ; delta_content = None
        ; delta_refusal = false
        ; delta_reasoning = None
        ; delta_reasoning_details = None
        ; delta_tool_calls = []
        ; delta_images = []
        ; finish_reason = None
        ; chunk_usage = None
        ; chunk_timings = None
        ; chunk_upstream_provider = None
        }
      in
      let tc tc_id args =
        { tc_index = 0; tc_id; tc_name = None; tc_arguments = Some (Args_fragment args) }
      in
      let state = create_openai_stream_state () in
      let _ =
        openai_chunk_to_events
          state
          { base with
            delta_tool_calls = [ tc (Some "a") {|{"a":|}; tc (Some "b") {|{"b":|} ]
          }
      in
      let events, _ =
        openai_chunk_to_events state { base with delta_tool_calls = [ tc None {|1}|} ] }
      in
      match events with
      | [ SSEParseFailed { raw; reason } ] ->
        raw = "openai tool_call index 0"
        && reason
           = "ambiguous_tool_call_index: id-less continuation follows multiple tool \
          identities"
      | []
      | [ ( MessageStart _
          | ContentBlockStart _
          | ContentBlockDelta
              { delta =
                  ( TextDelta _
                  | TextSnapshot _
                  | (ThinkingDelta _ | ThinkingSnapshot _)
                  | ThinkingSignatureDelta _
                  | RedactedThinkingSnapshot _
                  | ReasoningDetailsDelta _
                  | InputJsonDelta _
                  | InputJsonSnapshot _
                  | MediaDelta _ )
              ; _
              }
          | ContentBlockStop _
          | MessageDelta
              { stop_reason =
                  ( None
                  | Some
                      ( EndTurn
                      | StopToolUse
                      | MaxTokens
                      | StopSequence
                      | Refusal
                      | ContentFilter
                      | RepetitionTruncation
                      | PauseTurn
                      | Compaction
                      | ContextWindowExceeded
                      | UnmatchedToolCalls
                      | Unknown _ ) )
              ; _
              }
          | MessageStop
          | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
          | SSEError _
          | NDJSONError _
          | SSEUndeclaredReasoningMember _
          | NDJSONParseFailed _
          | SSEUnknownEventType _
          | SSEUnsupportedPart _
          | SSEUnsupportedResponse _
          | Connected
          | Timeout _
          | StreamIncomplete _
           )
        ]
      | _ :: _ :: _ -> false)
  ; holds "native details and inline reasoning retain distinct block payloads" (fun () ->
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let chunk = { (test_content_chunk "A<think>B</think>C") with
        delta_reasoning_details = Some {delta_reasoning_content = Some "native"; delta_details = []} } in
      let events, _ = openai_chunk_to_events state chunk in
      let starts = test_block_starts events in
      let deltas = test_block_deltas events in
      starts = [0,"reasoning_details";1,"text";2,"thinking";3,"text"]
      && List.exists (fun (index, delta) -> index = 2 && test_thinking_text delta = Some "B") deltas
      && not (List.exists (fun (index, delta) -> index = 0 && Option.is_some (test_thinking_text delta)) deltas))
  ; holds "inline answer emits incrementally after reasoning before terminal" (fun () ->
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let first, _ = openai_chunk_to_events state (test_content_chunk "<think>private</think>hel") in
      let second, _ = openai_chunk_to_events state (test_content_chunk "lo") in
      let visible events = List.filter_map (fun (_, delta) -> test_visible_text delta) (test_block_deltas events) in
      visible first = ["hel"] && visible second = ["lo"])
  ; holds "rejected tool chunk restores inline mode and held tag bytes" (fun () ->
      let check prefix rejected continuation expected =
        let state = create_openai_stream_state ~inline_reasoning:true () in
        let tool id =
          { tc_index = 0; tc_id = id; tc_name = Some "fixture";
            tc_arguments = Some (Args_fragment "") } in
        let initial = { (test_content_chunk prefix) with delta_tool_calls = [tool None] } in
        let before, _ = openai_chunk_to_events state initial in
        (* A provider identity cannot replace the synthesized identity of that
           existing call. The preceding content in this same chunk must roll back. *)
        let invalid = { (test_content_chunk rejected) with
          delta_tool_calls = [tool (Some "late-provider-id")] } in
        let rejected_events, _ = openai_chunk_to_events state invalid in
        let after, _ = openai_chunk_to_events state
          { (test_content_chunk continuation) with finish_reason = Some "stop" } in
        let payloads = List.filter_map (fun (_, delta) ->
          match test_visible_text delta with
          | Some text -> Some (`Text text)
          | None -> Option.map (fun text -> `Thinking text) (test_thinking_text delta))
          (test_block_deltas (before @ after)) in
        List.length rejected_events = 1 && List.for_all test_is_parse_failed rejected_events
        && payloads = expected
      in
      check "<thi" "nk>discarded</think>" "nk>private</think>reply"
        [`Thinking "private"; `Text "reply"]
      && check "<think>private</thi" "nk>discarded" "nk>reply"
        [`Thinking "private"; `Text "reply"])
  ]
;;

let suites = [ "openai_stream", rules ]
