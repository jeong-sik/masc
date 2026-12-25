open Agent_core_test_deps
open Llm_provider
open Result.Syntax
open Complete_stream_state

let rules =
  [ holds "first terminal failure is sticky" (fun () ->
      let first =
        Types.Stream_parse_failed { reason = "first"; raw = "first-raw" }
      in
      let state =
        empty
        |> fun state ->
        transition state (Types.SSEParseFailed { reason = "first"; raw = "first-raw" })
        |> fun state ->
        transition
          state
          (Types.SSEError
             { message = "second"
             ; error_type = None
             ; provider_status = None
             ; report = Types.Provider_stated
             ; raw = "second-raw"
             })
      in
      match finalize state with
      | Failed failure -> failure = first
      | Completed _ -> false)
  ; holds "terminal sentinel without stop semantics remains incomplete" (fun () ->
      match finalize (transition empty Types.MessageStop) with
      | Failed (Types.Stream_incomplete { reason }) ->
        reason = "stream_terminal_without_stop_reason"
      | Failed (Types.Stream_provider_error _) | Completed _ | Failed (Types.Stream_parse_failed _)
      | Failed (Types.Stream_ndjson_parse_failed _)
      | Failed (Types.Stream_unknown_event _) | Failed (Types.Stream_unsupported_part _)
      | Failed (Types.Stream_unsupported_response _) -> false)
  ; holds "a later snapshot replaces an earlier complete tool input" (fun () ->
      let state =
        List.fold_left
          transition
          empty
          [ Types.ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "call"
              ; tool_name = Some "lookup"
              }
          ; Types.ContentBlockDelta { index = 0; delta = Types.InputJsonSnapshot {|{"old":1}|} }
          ; Types.ContentBlockDelta { index = 0; delta = Types.InputJsonSnapshot {|{"limit":10}|} }
          ; Types.MessageDelta { stop_reason = Some Types.StopToolUse; usage = None }
          ]
      in
      match finalize state with
      | Completed response ->
        List.map
          (function
            | Types.ToolUse { input; _ } -> Some input
            | Types.Text _ | Types.Thinking _ | Types.ReasoningDetails _ | Types.RedactedThinking _
            | Types.ToolReference _ | Types.ToolResult _ | Types.Image _ | Types.Document _
            | Types.Audio _ -> None)
          response.content
        = [ Some (`Assoc [ "limit", `Int 10 ]) ]
      | Failed _ -> false)
  ]
;;

let suites = [ "complete_stream_state", rules ]
