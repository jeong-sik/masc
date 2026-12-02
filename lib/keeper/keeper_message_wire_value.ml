type t = Agent_core.Types.message

let rec equal_json (left : Yojson.Safe.t) (right : Yojson.Safe.t) =
  left == right
  || match left, right with
  | `Null, `Null -> true
  | `Bool left, `Bool right -> Bool.equal left right
  | `Int left, `Int right -> Int.equal left right
  | `Intlit left, `Intlit right -> String.equal left right
  | `Float left, `Float right ->
    Int64.equal (Int64.bits_of_float left) (Int64.bits_of_float right)
  | `String left, `String right -> String.equal left right
  | `Assoc left, `Assoc right ->
    List.equal
      (fun (left_key, left_value) (right_key, right_value) ->
         String.equal left_key right_key && equal_json left_value right_value)
      left
      right
  | `List left, `List right ->
    List.equal equal_json left right
  | ( (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _
      | `List _)
    , (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _
      | `List _) ) -> false
;;

let reasoning_detail_wire_equal
      (left : Agent_core.Types.reasoning_detail)
      (right : Agent_core.Types.reasoning_detail)
  =
  equal_json left.raw right.raw
;;

let rec content_block_wire_equal left right =
  left == right
  || match left, right with
  | ( Agent_core.Types.ReasoningDetails { details = left; _ }
    , Agent_core.Types.ReasoningDetails { details = right; _ } ) ->
    List.equal reasoning_detail_wire_equal left right
  | Agent_core.Types.ToolUse { input = left; _ }, Agent_core.Types.ToolUse { input = right; _ }
    -> equal_json left right
  | ( Agent_core.Types.ToolResult
        { json = left_json; content_blocks = left_blocks; _ }
    , Agent_core.Types.ToolResult
        { json = right_json; content_blocks = right_blocks; _ } ) ->
    Option.equal equal_json left_json right_json
    && Option.equal (List.equal content_block_wire_equal) left_blocks right_blocks
  | Agent_core.Types.ToolReference { tool_name = left }, Agent_core.Types.ToolReference { tool_name = right } ->
    String.equal left right
  | Agent_core.Types.Text _, Agent_core.Types.Text _
  | Agent_core.Types.Thinking _, Agent_core.Types.Thinking _
  | Agent_core.Types.RedactedThinking _, Agent_core.Types.RedactedThinking _
  | Agent_core.Types.Image _, Agent_core.Types.Image _
  | Agent_core.Types.Document _, Agent_core.Types.Document _
  | Agent_core.Types.Audio _, Agent_core.Types.Audio _ -> true
  | ( (Agent_core.Types.Text _ | Agent_core.Types.Thinking _
      | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
      | Agent_core.Types.ToolUse _ | Agent_core.Types.ToolReference _ | Agent_core.Types.ToolResult _
      | Agent_core.Types.Image _ | Agent_core.Types.Document _ | Agent_core.Types.Audio _)
    , (Agent_core.Types.Text _ | Agent_core.Types.Thinking _
      | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
      | Agent_core.Types.ToolUse _ | Agent_core.Types.ToolReference _ | Agent_core.Types.ToolResult _
      | Agent_core.Types.Image _ | Agent_core.Types.Document _ | Agent_core.Types.Audio _) ) ->
    false
;;

let metadata_wire_equal left right =
  List.equal
    (fun (left_key, left_value) (right_key, right_value) ->
       String.equal left_key right_key && equal_json left_value right_value)
    left
    right
;;

(* The structural comparison covers every message field. Compare embedded JSON
   as well because [Stdlib.compare] equates the two signed zeros and all NaNs. *)
let json_fields_equal (left : t) (right : t) =
  (left.content == right.content || List.equal content_block_wire_equal left.content right.content)
  && (left.metadata == right.metadata || metadata_wire_equal left.metadata right.metadata)
;;

let equal (left : t) (right : t) =
  left == right || (Agent_core.Types.Message_value.equal left right && json_fields_equal left right)
;;

let equal_for_replay (left : t) (right : t) =
  left = right && json_fields_equal left right
;;

let hash = Agent_core.Types.Message_value.hash
