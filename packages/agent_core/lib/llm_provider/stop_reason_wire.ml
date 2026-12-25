type wire_finish =
  | Tool_calls
  | Length
  | Stop
  | Refusal
  | Content_filter
  | Repetition_truncation
  | Context_window_exceeded
  | Other of string

let wire_finish_of_string s =
  let normalized = String.lowercase_ascii s in
  match normalized with
  | "tool_calls" -> Tool_calls
  | "stop" -> Stop
  | other ->
    (* [Types.stop_reason_of_string] owns the canonical and provider-dialect
       tokens.  This boundary only translates that typed result into the
       smaller finish-reason vocabulary needed for tool-block reconciliation. *)
    (match Types.stop_reason_of_string other with
     | Types.StopToolUse -> Tool_calls
     | Types.EndTurn -> Stop
     | Types.MaxTokens -> Length
     | Types.Refusal -> Refusal
     | Types.ContentFilter -> Content_filter
     | Types.RepetitionTruncation -> Repetition_truncation
     | Types.ContextWindowExceeded -> Context_window_exceeded
     | Types.StopSequence
     | Types.PauseTurn
     | Types.Compaction
     | Types.UnmatchedToolCalls
     | Types.Unknown _ -> Other other)
;;

let provider_error_finish = "error"

let is_provider_error_finish s =
  String.equal (String.lowercase_ascii s) provider_error_finish
;;

let refusal_of_json = function
  | `Null -> Ok false
  | `String _ -> Ok true
  | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ -> Error ()
;;

let with_refusal ~has_refusal stop_reason =
  if has_refusal then Types.Refusal else stop_reason
;;

let of_finish (w : wire_finish) ~has_tool_blocks : Types.stop_reason =
  match w with
  | Tool_calls -> if has_tool_blocks then Types.StopToolUse else Types.UnmatchedToolCalls
  | Length -> Types.MaxTokens
  (* Parse-time parity with [reconcile]: a [Stop] (finish_reason=stop/end_turn)
     that nonetheless carried complete tool blocks is a provider mislabel of a
     tool-request turn, so trust the content and upgrade to [StopToolUse]. This
     keeps the streaming chain ([provisional_of_string] |> [reconcile]) and the
     non-streaming parser ([of_finish]) in agreement. Scoped to [Stop] only —
     [Length] stays [MaxTokens] because a length-truncated tool call may be
     incomplete and unsafe to auto-execute. *)
  | Stop -> if has_tool_blocks then Types.StopToolUse else Types.EndTurn
  | Refusal -> Types.Refusal
  | Content_filter -> Types.ContentFilter
  | Repetition_truncation -> Types.RepetitionTruncation
  | Context_window_exceeded -> Types.ContextWindowExceeded
  | Other other -> Types.stop_reason_of_string other
;;

let provisional_of_string s : Types.stop_reason =
  match wire_finish_of_string s with
  | Tool_calls -> Types.StopToolUse
  | Length -> Types.MaxTokens
  | Stop -> Types.EndTurn
  | Refusal -> Types.Refusal
  | Content_filter -> Types.ContentFilter
  | Repetition_truncation -> Types.RepetitionTruncation
  | Context_window_exceeded -> Types.ContextWindowExceeded
  | Other other -> Types.stop_reason_of_string other
;;

let reconcile (sr : Types.stop_reason) ~has_tool_blocks : Types.stop_reason =
  match sr with
  | Types.StopToolUse when not has_tool_blocks -> Types.UnmatchedToolCalls
  | Types.UnmatchedToolCalls when has_tool_blocks -> Types.StopToolUse
  (* "trust content over label" for normal completion: a provider that emitted
     complete tool_use blocks but labeled the turn [EndTurn]
     (OpenAI/GLM finish_reason=stop) is mislabeling a tool-request turn. The
     tool-block presence is authoritative, so upgrade to [StopToolUse] and let
     the driver execute the tools instead of ending the turn with dangling
     tool_uses (tool_use blocks with no tool_result). As with
     [UnmatchedToolCalls], complete tool blocks resolve the mismatch.
     [MaxTokens] + blocks may be a
     TRUNCATED/incomplete tool call, so auto-executing it is unsafe;
     [Refusal]/[ContentFilter]/[RepetitionTruncation]/[StopSequence]/
     [PauseTurn]/[Compaction]/[ContextWindowExceeded] carry specific terminal
     meaning where executing a stray tool block is unsafe or ambiguous. Only
     normal completion + blocks is an unambiguous provider mislabel. *)
  | Types.EndTurn when has_tool_blocks -> Types.StopToolUse
  | Types.StopToolUse
  | Types.EndTurn
  | Types.MaxTokens
  | Types.StopSequence
  | Types.Refusal
  | Types.ContentFilter
  | Types.RepetitionTruncation
  | Types.PauseTurn
  | Types.Compaction
  | Types.ContextWindowExceeded
  | Types.UnmatchedToolCalls
  | Types.Unknown _ -> sr
;;

let response_stop_class_of_stop_reason (reason : Types.stop_reason)
  : Tool_dispatch_laws.response_stop_class
  =
  match reason with
  | Types.StopToolUse -> Tool_dispatch_laws.Stop_tool_use
  | Types.EndTurn -> Tool_dispatch_laws.End_turn
  | Types.MaxTokens -> Tool_dispatch_laws.Max_tokens
  | Types.StopSequence -> Tool_dispatch_laws.Stop_sequence
  | Types.Refusal -> Tool_dispatch_laws.Refusal
  | Types.ContentFilter -> Tool_dispatch_laws.Content_filter
  | Types.RepetitionTruncation -> Tool_dispatch_laws.Repetition_truncation
  | Types.PauseTurn -> Tool_dispatch_laws.Pause_turn
  | Types.Compaction -> Tool_dispatch_laws.Compaction
  | Types.ContextWindowExceeded -> Tool_dispatch_laws.Context_window_exceeded
  | Types.UnmatchedToolCalls -> Tool_dispatch_laws.Unmatched_tool_calls
  | Types.Unknown _ -> Tool_dispatch_laws.Unknown_stop
;;

let scope_end_of_stop_reason reason =
  Tool_dispatch_laws.Provider_stopped
    (response_stop_class_of_stop_reason (reconcile reason ~has_tool_blocks:true))
;;

let tool_execution_admitted reason =
  Tool_dispatch_laws.tool_execution_admitted (response_stop_class_of_stop_reason reason)
;;
