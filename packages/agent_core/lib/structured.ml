(** Reads the JSON answer out of a provider response. *)

open Types

let text_block : Llm_provider.Types.content_block -> string option = function
  | Text s -> Some s
  | Thinking _
  | ReasoningDetails _
  | RedactedThinking _
  | Image _
  | Document _
  | Audio _
  | ToolUse _
  | ToolReference _
  | ToolResult _ -> None
;;

type response_outcome =
  | Ready of Yojson.Safe.t
  | Awaiting_tool_results
  | Refused of Error.structured_refusal
  | Truncated of Error.structured_truncation
  | Interrupted of Error.structured_interruption
  | Invalid of Error.t

let parse_response_json raw : (Yojson.Safe.t, Error.t) result =
  let text = String.trim raw in
  if text = ""
  then
    Error
      (Error.structured_output_parse_error
         ~reason:Error.Empty_response
         ~detail:"structured output response did not contain text JSON"
         ~raw)
  else
    Llm_provider.Json_util.from_string_bounded text
    |> Result.map_error (fun detail ->
      Error.structured_output_parse_error ~reason:Error.Invalid_json ~detail ~raw)
;;

let response_has_tool_calls (response : api_response) =
  List.exists
    (fun (block : Llm_provider.Types.content_block) ->
      match block with
      | ToolUse _ -> true
      | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
      | Image _ | Document _ | Audio _ | ToolReference _ | ToolResult _ -> false)
    response.content
;;

let inspect_terminal_json (response : api_response) =
  let raw = Types.visible_text_of_response response in
  match List.filter_map text_block response.content with
  | [] | [ _ ] ->
    (match parse_response_json raw with
     | Ok json -> Ready json
     | Error error -> Invalid error)
  | _ :: _ :: _ ->
    Invalid
      (Error.structured_output_parse_error
         ~reason:Error.Multiple_text_blocks
         ~detail:"structured output requires exactly one text block"
         ~raw)
;;

let inspect_response_json (response : api_response) =
  match response.stop_reason with
  | Refusal -> Refused Error.Policy_refusal
  | ContentFilter -> Refused Error.Content_filtered
  | MaxTokens -> Truncated Error.Token_limit
  | RepetitionTruncation -> Truncated Error.Repetition_limit
  | ContextWindowExceeded -> Truncated Error.Context_limit
  | PauseTurn -> Interrupted Error.Paused_turn
  | Compaction -> Interrupted Error.Compacted_turn
  | UnmatchedToolCalls -> Interrupted Error.Missing_tool_calls
  | Unknown _ -> Interrupted Error.Unknown_stop
  | StopToolUse ->
    if response_has_tool_calls response
    then Awaiting_tool_results
    else Interrupted Error.Missing_tool_calls
  | EndTurn | StopSequence ->
    if response_has_tool_calls response
    then Awaiting_tool_results
    else inspect_terminal_json response
;;
