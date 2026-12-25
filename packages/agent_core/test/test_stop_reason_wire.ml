open Agent_core_test_deps
open Llm_provider
open Stop_reason_wire

let rules =
  [ (* === Inline drift-guard tests ===
       Pin the StopToolUse => has-tool-block invariant across the parse-time
       ([of_finish]) and streaming ([provisional_of_string] |> [reconcile]) paths.
       Reverting either the [of_finish] guard or the [reconcile] downgrade turns
       these RED (non-vacuous regression guard). Gemini/Ollama use a different wire
       vocabulary and already guard at their own (accumulating) finish chunk; their
       coverage belongs with the pipeline no-reissue test. *)
    holds "of_finish tool_calls without tools fails closed to typed outcome" (fun () ->
      of_finish Tool_calls ~has_tool_blocks:false = Types.UnmatchedToolCalls)
  ; holds "of_finish tool_calls with tools is StopToolUse" (fun () ->
      of_finish Tool_calls ~has_tool_blocks:true = Types.StopToolUse)
  ; holds "reconcile downgrades StopToolUse without tools" (fun () ->
      reconcile Types.StopToolUse ~has_tool_blocks:false = Types.UnmatchedToolCalls)
  ; holds "reconcile preserves StopToolUse with tools" (fun () ->
      reconcile Types.StopToolUse ~has_tool_blocks:true = Types.StopToolUse)
  (* EndTurn + tool blocks is a provider mislabel (finish_reason=stop alongside
     complete tool_calls): upgrade to StopToolUse so the driver executes the tools
     instead of persisting dangling tool_uses. Reverting the new [reconcile] arm
     turns this RED. *)
  ; holds "reconcile upgrades EndTurn with tools to StopToolUse" (fun () ->
      reconcile Types.EndTurn ~has_tool_blocks:true = Types.StopToolUse)
  (* A normal completion with no tool blocks still ends the turn. *)
  ; holds "reconcile preserves EndTurn without tools" (fun () ->
      reconcile Types.EndTurn ~has_tool_blocks:false = Types.EndTurn)
  ; holds "reconcile preserves Unknown with tools as non-executable" (fun () ->
      reconcile (Types.Unknown "provider_terminal") ~has_tool_blocks:true
      = Types.Unknown "provider_terminal")
  ; holds "of_finish restores canonical reason outside wire vocabulary" (fun () ->
      of_finish (Other "stop_sequence") ~has_tool_blocks:true = Types.StopSequence)
  ; holds "provisional restores canonical reason outside wire vocabulary" (fun () ->
      provisional_of_string "pause_turn" = Types.PauseTurn)
  (* Truncation safety: MaxTokens + tool blocks is NOT upgraded, because a
     length-truncated tool call may be incomplete and unsafe to auto-execute.
     Reverting the [EndTurn]-scoping (e.g. widening the guard to MaxTokens) turns
     this RED. *)
  ; holds "reconcile preserves MaxTokens with tools (truncation not upgraded)" (fun () ->
      reconcile Types.MaxTokens ~has_tool_blocks:true = Types.MaxTokens)
  (* Parse-time counterpart of the upgrade for the non-streaming OpenAI parser,
     which calls [of_finish] directly (no [reconcile]). Reverting the [of_finish]
     [Stop] guard turns this RED. *)
  ; holds "of_finish Stop with tools is StopToolUse" (fun () ->
      of_finish Stop ~has_tool_blocks:true = Types.StopToolUse)
  ; holds "of_finish Stop without tools is EndTurn" (fun () ->
      of_finish Stop ~has_tool_blocks:false = Types.EndTurn)
  (* of_finish Length (finish_reason=length) keeps MaxTokens even with tools —
     truncation is preserved on the parse-time path too. *)
  ; holds "of_finish Length with tools stays MaxTokens" (fun () ->
      of_finish Length ~has_tool_blocks:true = Types.MaxTokens)
  (* Streaming (provisional |> reconcile) and parse-time (of_finish) must agree
     for finish_reason=stop with tools. Reverting EITHER the reconcile arm OR the
     of_finish guard breaks parity here (one side changes, the other does not). *)
  ; holds "streaming chain matches parse-time of_finish for stop + tools" (fun () ->
      let chain hb =
        reconcile (provisional_of_string "stop") ~has_tool_blocks:hb
        = of_finish (wire_finish_of_string "stop") ~has_tool_blocks:hb
      in
      chain true && chain false)
  ; holds "streaming chain matches parse-time of_finish for end_turn + tools" (fun () ->
      reconcile (provisional_of_string "end_turn") ~has_tool_blocks:true
      = of_finish (wire_finish_of_string "end_turn") ~has_tool_blocks:true)
  ; holds "provisional tool_calls is StopToolUse (faithful wire claim)" (fun () ->
      provisional_of_string "tool_calls" = Types.StopToolUse)
  ; holds "streaming chain (provisional |> reconcile) matches parse-time of_finish" (fun () ->
      let chain hb =
        reconcile (provisional_of_string "tool_calls") ~has_tool_blocks:hb
        = of_finish (wire_finish_of_string "tool_calls") ~has_tool_blocks:hb
      in
      chain true && chain false)
  ; holds "streaming chain (provisional |> reconcile) matches parse-time of_finish for Other + \
     tools" (fun () ->
      let s = "function_call" in
      reconcile (provisional_of_string s) ~has_tool_blocks:true
      = of_finish (wire_finish_of_string s) ~has_tool_blocks:true)
  ; holds "known terminal reasons map identically on both paths" (fun () ->
      let same s =
        provisional_of_string s = of_finish (wire_finish_of_string s) ~has_tool_blocks:false
      in
      same "stop"
      && same "end_turn"
      && same "length"
      && same "refusal"
      && same "content_filter"
      && same "repetition_truncation"
      && same "model_context_window_exceeded")
  (* agent-core boundary wire-root regression guard: the overflow finish-reason token must
     decode to [ContextWindowExceeded] on BOTH the parse-time ([of_finish]) and
     streaming ([provisional_of_string]) paths, and the guard must ignore
     [has_tool_blocks] (an overflow turn is terminal regardless of any block set).
     Reverting the [Context_window_exceeded] wire branch turns these RED. *)
  ; holds "overflow token decodes to ContextWindowExceeded (parse-time, no tools)" (fun () ->
      of_finish (wire_finish_of_string "model_context_window_exceeded") ~has_tool_blocks:false
      = Types.ContextWindowExceeded)
  ; holds "overflow token decodes to ContextWindowExceeded (parse-time, with tools)" (fun () ->
      of_finish (wire_finish_of_string "model_context_window_exceeded") ~has_tool_blocks:true
      = Types.ContextWindowExceeded)
  ; holds "overflow token decodes to ContextWindowExceeded (streaming provisional)" (fun () ->
      provisional_of_string "model_context_window_exceeded" = Types.ContextWindowExceeded)
  ; holds "overflow token decode is case-insensitive" (fun () ->
      provisional_of_string "MODEL_CONTEXT_WINDOW_EXCEEDED" = Types.ContextWindowExceeded)
  ]
;;

let suites = [ "stop_reason_wire", rules ]
