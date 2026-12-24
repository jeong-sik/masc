type reason =
  | Ended_turn
  | Same_as of { tool_use_id : string option }

let reason_text = function
  | Ended_turn -> "ended_turn"
  | Same_as { tool_use_id = None } -> "same_as"
  | Same_as { tool_use_id = Some tool_use_id } -> Printf.sprintf "same_as tool_use_id=%s" tool_use_id
;;

(* The argument of [keeper_image_read] that takes an image's SHA-256
   (config/tools/keeper_image_read.toml). *)
let reread_argument = "artifact"

let handle_text reason ~media_type (stored : Agent_core.History.stored) =
  let sha256 = Agent_core_sha256.to_hex stored.sha256 in
  Printf.sprintf
    "[image sha256=%s media_type=%s bytes=%d %s; %s %s=%s]"
    sha256
    media_type
    stored.bytes
    (reason_text reason)
    Keeper_runtime_schemas_toml.keeper_image_read.name
    reread_argument
    sha256
;;

type image_reader =
  | Image_reader_offered
  | No_image_reader

let image_reader_of_tools tools =
  let name = Keeper_runtime_schemas_toml.keeper_image_read.name in
  if List.exists (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name name) tools
  then Image_reader_offered
  else No_image_reader
;;

type policy =
  | Every_image_as_pixels
  | Images_as_handles

(* [Some] the block with its images replaced, [None] when it holds none to
   replace, so the caller keeps the physical block. *)
let rec handle_block reason (block : Agent_core.Types.content_block) =
  match block with
  | Image { media_type; source = Stored stored } ->
    Some (Agent_core.Types.Text (handle_text reason ~media_type stored))
  | Image { source = Url _ | File_id _; media_type = _ } -> None
  | ToolResult ({ content_blocks = Some blocks; _ } as result) ->
    Option.map
      (fun blocks -> Agent_core.Types.ToolResult { result with content_blocks = Some blocks })
      (handle_blocks reason blocks)
  | ToolResult { content_blocks = None; _ }
  | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
  | ToolReference _ | Document _ | Audio _ -> None

and handle_blocks reason blocks =
  let replaced = List.map (fun block -> block, handle_block reason block) blocks in
  if List.exists (fun (_, handled) -> Option.is_some handled) replaced
  then Some (List.map (fun (block, handled) -> Option.value handled ~default:block) replaced)
  else None
;;

let ended_turns ~before messages =
  if before <= 0
  then messages
  else (
    let labelled, _atom_count = Runtime_model_input_tail_window.annotate messages in
    let changed = ref false in
    let rewritten =
      List.map
        (fun ((message : Agent_core.Types.message), label) ->
           match label with
           | Runtime_model_input_tail_window.Pinned -> message
           | Runtime_model_input_tail_window.Atom index when index >= before -> message
           | Runtime_model_input_tail_window.Atom _ ->
             (match handle_blocks Ended_turn message.content with
              | Some content ->
                changed := true;
                { message with content }
              | None -> message))
        labelled
    in
    if !changed then rewritten else messages)
;;

(* An image is the same image when its bytes and its media type are. *)
module Seen = Map.Make (struct
    type t = Agent_core_sha256.t * string

    let compare (left_sha256, left_type) (right_sha256, right_type) =
      match Agent_core_sha256.compare left_sha256 right_sha256 with
      | 0 -> String.compare left_type right_type
      | order -> order
  end)

(* [seen] holds each image already sent as pixels, with the tool result that
   carried it ([None] for a message body). The first pixels of an image are
   recorded; every later one becomes a handle naming that result. *)
let rec repeat_blocks ~result seen blocks =
  let seen, reversed, changed =
    List.fold_left
      (fun (seen, reversed, changed) (block : Agent_core.Types.content_block) ->
         match block with
         | Image { media_type; source = Stored stored } ->
           let key = stored.sha256, media_type in
           (match Seen.find_opt key seen with
            | Some tool_use_id ->
              ( seen
              , Agent_core.Types.Text (handle_text (Same_as { tool_use_id }) ~media_type stored)
                :: reversed
              , true )
            | None -> Seen.add key result seen, block :: reversed, changed)
         | ToolResult ({ content_blocks = Some nested; tool_use_id; _ } as tool_result) ->
           (match repeat_blocks ~result:(Some tool_use_id) seen nested with
            | seen, Some nested ->
              ( seen
              , Agent_core.Types.ToolResult { tool_result with content_blocks = Some nested }
                :: reversed
              , true )
            | seen, None -> seen, block :: reversed, changed)
         | Image { source = Url _ | File_id _; media_type = _ }
         | ToolResult { content_blocks = None; _ }
         | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
         | ToolReference _ | Document _ | Audio _ -> seen, block :: reversed, changed)
      (seen, [], false)
      blocks
  in
  seen, if changed then Some (List.rev reversed) else None
;;

let repeats ~is_transmitted messages =
  let _, _, reversed, changed =
    List.fold_left
      (fun (index, seen, reversed, changed) (message : Agent_core.Types.message) ->
         if not (is_transmitted index)
         then index + 1, seen, message :: reversed, changed
         else (
           match repeat_blocks ~result:None seen message.content with
           | seen, Some content -> index + 1, seen, { message with content } :: reversed, true
           | seen, None -> index + 1, seen, message :: reversed, changed))
      (0, Seen.empty, [], false)
      messages
  in
  if changed then List.rev reversed else messages
;;
