open Result.Syntax
open Llm_provider.Types

let tool_result_to_json ~tool_use_id ~content ~outcome encoded_blocks =
  let fields =
    match encoded_blocks with
    | None -> Llm_provider.Api_common.tool_result_wire_fields ~tool_use_id ~content ~outcome
    | Some blocks ->
      Llm_provider.Api_common.tool_result_wire_fields_of_blocks ~tool_use_id ~outcome blocks
  in
  let provenance =
    match outcome with
    | Tool_succeeded -> []
    | Tool_failed { failure_kind; error_class } ->
      [ "failure_kind", Types.tool_failure_kind_to_yojson failure_kind ]
      @
        (match error_class with
        | Some error_class ->
          [ "error_class", Types.tool_error_class_to_yojson error_class ]
        | None -> [])
  in
  `Assoc
    (fields @ provenance
     @ match encoded_blocks with
       | None -> []
       | Some _ -> [ "text_content", `String content ])
;;

(* Total: every arm builds JSON from typed fields and raises nothing.
   Callers rely on that and do not catch around it, so an arm that can fail
   must change the return type instead of raising. *)
let rec to_json (block : content_block) =
  match block with
  | ToolResult { tool_use_id; content; outcome; json = _; content_blocks } ->
    tool_result_to_json ~tool_use_id ~content ~outcome (Option.map (List.map to_json) content_blocks)
  | Text _
  | Thinking _
  | ReasoningDetails _
  | RedactedThinking _
  | ToolUse _
  | ToolReference _
  | Image _
  | Document _
  | Audio _ -> Llm_provider.Api_common.content_block_to_json block
;;

let parse_error detail = Error.Serialization (JsonParseError { detail })
let invalid detail = Error (parse_error detail)

let unique_optional_field ~field fields =
  let rec find seen = function
    | [] -> Ok seen
    | (name, value) :: rest when String.equal name field ->
      (match seen with
       | None -> find (Some value) rest
       | Some _ -> invalid (Printf.sprintf "Checkpoint ToolResult duplicates field %s" field))
    | _ :: rest -> find seen rest
  in
  find None fields
;;

let optional_typed_field ~field ~type_name ~decode fields =
  let* value = unique_optional_field ~field fields in
  match value with
  | None -> Ok None
  | Some value ->
    decode value
    |> Result.map Option.some
    |> Result.map_error (fun detail ->
      parse_error
        (Printf.sprintf
           "Checkpoint ToolResult field %s has invalid %s: %s"
           field
           type_name
           detail))
;;

let tool_result_fields = function
  | `Assoc fields -> Ok fields
  | non_object ->
    invalid
      (Printf.sprintf
         "Checkpoint ToolResult must be an object, got %s"
         (Yojson.Safe.to_string non_object))
;;

let restore_outcome fields wire_outcome =
  let* failure_kind =
    optional_typed_field
      ~field:"failure_kind"
      ~type_name:"tool_failure_kind"
      ~decode:Types.tool_failure_kind_of_yojson
      fields
  and* error_class =
    optional_typed_field
      ~field:"error_class"
      ~type_name:"tool_error_class"
      ~decode:Types.tool_error_class_of_yojson
      fields
  in
  match wire_outcome, failure_kind, error_class with
  | Tool_succeeded, None, None -> Ok Tool_succeeded
  | Tool_succeeded, _, _ ->
    invalid "Checkpoint ToolResult marks success but contains failure provenance"
  | Tool_failed _, Some failure_kind, error_class ->
    Ok (Tool_failed { failure_kind; error_class })
  | Tool_failed _, None, None ->
    invalid "Checkpoint ToolResult failure is missing failure_kind provenance"
  | Tool_failed _, None, Some _ ->
    invalid "Checkpoint ToolResult has error_class without failure_kind"
;;

let restore_text fields content =
  let* text_content = unique_optional_field ~field:"text_content" fields in
  match text_content with
  | None -> Ok content
  | Some (`String text) -> Ok text
  | Some _ -> invalid "Checkpoint ToolResult text_content must be a string"
;;

let restore_reasoning json details =
  match json with
  | `Assoc fields ->
    let* reasoning_content = unique_optional_field ~field:"reasoning_content" fields in
    (match reasoning_content with
     | None -> Ok (ReasoningDetails { reasoning_content = None; details })
     | Some (`String text) -> Ok (ReasoningDetails { reasoning_content = Some text; details })
     | Some _ -> invalid "Checkpoint ReasoningDetails reasoning_content must be a string")
  | _ -> invalid "Checkpoint ReasoningDetails must be a JSON object"
;;

(* The provider decoder checks the whole tree before we check any durable
   fields. Preserve that error order and pair its decoded children with
   their source JSON instead of decoding each subtree again. *)
let rec restore json (block : content_block) =
  match block with
  | ToolResult { tool_use_id; content; outcome; json = _; content_blocks } ->
    let* fields = tool_result_fields json in
    let* content = restore_text fields content in
    let* content_blocks =
      match List.assoc_opt "content" fields, content_blocks with
      | Some (`String _), None -> Ok None
      | Some (`List values), Some blocks ->
        let+ children = restore_children [] values blocks in
        Some children
      | None, _ -> invalid "Checkpoint ToolResult is missing content"
      | Some _, _ -> invalid "Checkpoint ToolResult content must be a string or an array"
    in
    let+ outcome = restore_outcome fields outcome in
    ToolResult { tool_use_id; content; outcome; json = None; content_blocks }
  | ReasoningDetails { details; _ } -> restore_reasoning json details
  | Text _ | Thinking _ | RedactedThinking _ | ToolUse _ | ToolReference _ | Image _
  | Document _ | Audio _ -> Ok block

and restore_children acc values blocks =
  match values, blocks with
  | [], [] -> Ok (List.rev acc)
  | value :: values, block :: blocks ->
    (match restore value block with
     | Error _ as error -> error
     | Ok child -> restore_children (child :: acc) values blocks)
  | [], _ :: _ | _ :: _, [] ->
    invalid "Checkpoint ToolResult content and provider block counts differ"
;;

let of_json_strict json =
  try
    match Llm_provider.Api_common.content_block_of_json_result ~parse_tool_result_json:false json with
    | Ok block -> restore json block
    | Error error ->
      invalid (Llm_provider.Api_common.content_block_decode_error_to_string error)
  with
  | Yojson.Safe.Util.Type_error (msg, _) | Yojson.Json_error msg | Failure msg ->
    invalid (Printf.sprintf "Invalid content block: %s" msg)
;;
