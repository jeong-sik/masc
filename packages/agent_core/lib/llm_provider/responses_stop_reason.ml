(** OpenAI Responses terminal status -> stop_reason SSOT. *)

type status =
  | Queued
  | In_progress
  | Completed
  | Failed
  | Incomplete
  | Cancelled
  | Other of string

let status_of_wire status =
  match String.lowercase_ascii status with
  | "queued" -> Queued
  | "in_progress" -> In_progress
  | "completed" -> Completed
  | "failed" -> Failed
  | "incomplete" -> Incomplete
  | "cancelled" -> Cancelled
  | other -> Other other
;;

let has_refusal response =
  let field name = function
    | `Assoc fields -> List.assoc_opt name fields
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
  in
  let is_refusal part = field "type" part = Some (`String "refusal") in
  let message_has_refusal item =
    match field "type" item, field "content" item with
    | Some (`String "message"), Some (`List parts) -> List.exists is_refusal parts
    | _, _ -> false
  in
  match field "output" response with
  | Some (`List items) -> List.exists message_has_refusal items
  | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> false
;;

let incomplete_stop_reason incomplete_reason =
  match incomplete_reason with
  | Some "max_output_tokens" -> Types.MaxTokens
  | Some "content_filter" -> Types.ContentFilter
  | Some reason ->
    (match Types.stop_reason_of_string (String.lowercase_ascii reason) with
     | Types.ContextWindowExceeded -> Types.ContextWindowExceeded
     | Types.EndTurn | Types.StopToolUse | Types.MaxTokens | Types.StopSequence | Types.Refusal
     | Types.ContentFilter | Types.RepetitionTruncation | Types.PauseTurn | Types.Compaction
     | Types.UnmatchedToolCalls | Types.Unknown _ -> Types.Unknown reason)
  | None -> Types.Unknown "incomplete"
;;

let failed_stop_reason failed_message =
  match failed_message with
  | Some message -> Types.Unknown message
  | None -> Types.Unknown "failed"
;;

let of_status ~status ~incomplete_reason ~failed_message ~has_tool_calls =
  match status with
  | None -> None
  | Some status ->
    Some
      (match status_of_wire status with
       | Incomplete -> incomplete_stop_reason incomplete_reason
       | Failed -> failed_stop_reason failed_message
       | Completed when has_tool_calls -> Types.StopToolUse
       | Completed -> Types.EndTurn
       | Queued -> Types.Unknown "queued"
       | In_progress -> Types.Unknown "in_progress"
       | Cancelled -> Types.Unknown "cancelled"
       | Other other -> Types.Unknown other)
;;
