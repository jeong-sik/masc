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

let mark_last ~marked ~plain items =
  let rec from_the_end after = function
    | [] -> None
    | item :: before ->
      (match marked item with
       | Some item -> Some (List.rev_append (List.map plain before) (item :: after))
       | None -> from_the_end (plain item :: after) before)
  in
  from_the_end [] (List.rev items)
;;

(* A completed turn can replace its tool results with references. Keep a
   position before those results, even when another outside observation was
   appended between two calls. Only the pipeline's retained user carrier
   immediately after a caller input identifies that position. *)
let retained_context_before_results (messages : _ message_with list) =
  let caller = Message_origin_lowering.is_caller_query in
  let tool_result = function
    | ToolResult _ -> true
    | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
    | ToolReference _ | ToolUse _ | Image _ | Document _ | Audio _ -> false
  in
  let rec has_result = function
    | [] -> false
    | m :: rest ->
      if caller m then false
      else (m.role = Tool && List.exists tool_result m.content) || has_result rest
  in
  let rec scan index candidate = function
    | [] -> candidate
    | input :: context :: rest
      when caller input
           && context.role = User
           && context.origin = Historical_system_context
           && Message_origin_lowering.is_historical_outside_context context ->
      let candidate = if has_result rest then Some (index + 1) else None in
      scan (index + 2) candidate rest
    | _ :: rest -> scan (index + 1) candidate rest
  in
  scan 0 None messages
;;
