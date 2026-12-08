type reason = Ended_turn

let reason_text = function
  | Ended_turn -> "ended_turn"
;;

(* The argument of [keeper_image_read] that takes an image's SHA-256
   (config/tools/keeper_image_read.toml). *)
let reread_argument = "artifact"

let handle_text reason ~media_type (stored : Agent_core.History.stored) =
  Printf.sprintf
    "[image sha256=%s media_type=%s bytes=%d %s; %s %s=%s]"
    stored.sha256
    media_type
    stored.bytes
    (reason_text reason)
    Keeper_runtime_schemas_toml.keeper_image_read.name
    reread_argument
    stored.sha256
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
