module Types = Agent_core.Types

let bits_per_byte = 8
let word_bytes = Sys.word_size / bits_per_byte
let header_words = 1
let block_words fields = header_words + fields
let float_bytes = 8

(* A string's payload always ends in a padding byte, so [n] bytes take
   [n / word_bytes + 1] words. *)
let string_words value = header_words + (String.length value / word_bytes) + 1

let option_words words = function
  | None -> 0
  | Some value -> block_words 1 + words value
;;

let list_words words items =
  List.fold_left (fun sum item -> sum + block_words 2 + words item) 0 items
;;

(* A polymorphic variant with an argument is a block of its tag and the
   argument. A [`Float] argument is a float of its own. *)
let rec json_words : Yojson.Safe.t -> int = function
  | `Null -> 0
  | `Bool _ | `Int _ -> block_words 2
  | `Float _ -> block_words 2 + block_words (float_bytes / word_bytes)
  | `Intlit value | `String value -> block_words 2 + string_words value
  | `List items -> block_words 2 + list_words json_words items
  | `Assoc fields -> block_words 2 + list_words field_words fields

and field_words (key, value) = block_words 2 + string_words key + json_words value

let source_words : Types.media_source -> int = function
  | Types.Stored stored ->
    block_words 1
    + block_words 2
    + string_words (Agent_core_sha256.to_raw_string stored.Agent_core.History.sha256)
  | Types.Url value | Types.File_id value -> block_words 1 + string_words value
;;

(* A constant constructor is an immediate, so it adds no words. These
   matches name every constructor: a constructor that gains an argument, or
   a new one, stops this module from compiling until it is counted. *)
let role_words : Types.role -> int = function
  | Types.System | Types.User | Types.Assistant | Types.Tool -> 0
;;

let origin_words : Types.message_origin -> int = function
  | Types.Conversation
  | Types.System_context
  | Types.Historical_system_context
  | Types.Recovery_instruction
  | Types.Tool_result_followup
  | Types.Agent_instruction
  | Types.Outside_context -> 0
;;

let failure_kind_words : Types.tool_failure_kind -> int = function
  | Types.Validation_error
  | Types.Recoverable_tool_error
  | Types.Non_retryable_tool_error
  | Types.Reported_tool_error
  | Types.Unattributed_tool_error
  | Types.Writer_exited_tool_error -> 0
;;

let error_class_words : Types.tool_error_class -> int = function
  | Types.Transient | Types.Deterministic | Types.Unknown -> 0
;;

let outcome_words : Types.tool_result_outcome -> int = function
  | Types.Tool_succeeded -> 0
  | Types.Tool_failed { Types.failure_kind; error_class } ->
    block_words 1
    + block_words 2
    + failure_kind_words failure_kind
    + option_words error_class_words error_class
;;

let detail_words ({ Types.raw; text } : Types.reasoning_detail) =
  block_words 2 + json_words raw + option_words string_words text
;;

let rec content_words : Types.content_block -> int = function
  | Types.Text text | Types.RedactedThinking text -> block_words 1 + string_words text
  | Types.Thinking { content; signature } ->
    block_words 2 + string_words content + option_words string_words signature
  | Types.ReasoningDetails { reasoning_content; details } ->
    block_words 2
    + option_words string_words reasoning_content
    + list_words detail_words details
  | Types.ToolUse { id; name; input } ->
    block_words 3 + string_words id + string_words name + json_words input
  | Types.ToolResult { tool_use_id; content; outcome; json; content_blocks } ->
    block_words 5
    + string_words tool_use_id
    + string_words content
    + outcome_words outcome
    + option_words json_words json
    + option_words (list_words content_words) content_blocks
  | Types.ToolReference { tool_name } -> block_words 1 + string_words tool_name
  | Types.Image { media_type; source }
  | Types.Document { media_type; source }
  | Types.Audio { media_type; source } ->
    block_words 2 + string_words media_type + source_words source
;;

let message_words
      ({ Types.role; origin; content; name; tool_call_id; metadata } : Types.message)
  =
  block_words 6
  + role_words role
  + origin_words origin
  + list_words content_words content
  + option_words string_words name
  + option_words string_words tool_call_id
  + list_words field_words metadata
;;
