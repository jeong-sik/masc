open Types

let compaction_anchor_marker_key = "masc.compaction_anchor.v2"

let is_compaction_anchor (message : _ message_with) =
  message.origin = Outside_context
  && List.assoc_opt compaction_anchor_marker_key message.metadata = Some (`Bool true)
;;

type prior_outside = Only_anchors | Allow_history

let is_turn_local ~prior_outside (message : _ message_with) =
  match message.origin with
  | System_context -> true
  | Outside_context ->
    (match prior_outside with
     | Only_anchors -> not (is_compaction_anchor message)
     | Allow_history -> false)
  | Conversation | Historical_system_context | Recovery_instruction
  | Tool_result_followup | Agent_instruction -> false
;;

let split ~prior_outside messages =
  let rec peel tail = function
    | m :: rest when is_turn_local ~prior_outside:Only_anchors m -> peel (m :: tail) rest
    | _ when List.is_empty tail -> None
    | rev_prefix ->
      if List.exists (is_turn_local ~prior_outside) rev_prefix then None
      else Some (List.rev rev_prefix, tail)
  in
  peel [] (List.rev messages)
;;
