open Agent_core_test_deps
open Llm_provider
open Responses_stop_reason

let rules =
  [ holds "incomplete max output tokens wins over tool calls" (fun () ->
      of_status
        ~status:(Some "incomplete")
        ~incomplete_reason:(Some "max_output_tokens")
        ~failed_message:None
        ~has_tool_calls:true
      = Some Types.MaxTokens)
  ; holds "incomplete content filter is typed" (fun () ->
      of_status
        ~status:(Some "incomplete")
        ~incomplete_reason:(Some "content_filter")
        ~failed_message:None
        ~has_tool_calls:true
      = Some Types.ContentFilter)
  ; holds "incomplete context overflow is typed" (fun () ->
      of_status
        ~status:(Some "incomplete")
        ~incomplete_reason:(Some "model_context_window_exceeded")
        ~failed_message:None
        ~has_tool_calls:false
      = Some Types.ContextWindowExceeded)
  ; holds "unknown incomplete reason remains unknown" (fun () ->
      of_status
        ~status:(Some "incomplete")
        ~incomplete_reason:(Some "tool_use")
        ~failed_message:None
        ~has_tool_calls:true
      = Some (Types.Unknown "tool_use"))
  ; holds "failed message wins over tool calls" (fun () ->
      of_status
        ~status:(Some "failed")
        ~incomplete_reason:None
        ~failed_message:(Some "quota exhausted")
        ~has_tool_calls:true
      = Some (Types.Unknown "quota exhausted"))
  ; holds "completed with tool calls is tool use" (fun () ->
      of_status
        ~status:(Some "completed")
        ~incomplete_reason:None
        ~failed_message:None
        ~has_tool_calls:true
      = Some Types.StopToolUse)
  ; holds "unknown status without tools is preserved" (fun () ->
      of_status
        ~status:(Some "queued")
        ~incomplete_reason:None
        ~failed_message:None
        ~has_tool_calls:false
      = Some (Types.Unknown "queued"))
  ; holds "unknown status with tools remains non-executable" (fun () ->
      of_status
        ~status:(Some "queued")
        ~incomplete_reason:None
        ~failed_message:None
        ~has_tool_calls:true
      = Some (Types.Unknown "queued"))
  ; holds "missing status remains absent" (fun () ->
      of_status ~status:None ~incomplete_reason:None ~failed_message:None ~has_tool_calls:true
      = None)
  ]
;;

let suites = [ "responses_stop_reason", rules ]
