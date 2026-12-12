open Result_syntax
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

let unique_optional_field ~field fields =
  match
    List.filter_map
      (fun (name, value) -> if String.equal name field then Some value else None)
      fields
  with
  | [] -> Ok None
  | [ value ] -> Ok (Some value)
  | _ ->
    Error
      (Error.Serialization
         (JsonParseError
            { detail = Printf.sprintf "Checkpoint ToolResult duplicates field %s" field }))
;;

let optional_typed_field ~field ~type_name ~decode fields =
  let* value = unique_optional_field ~field fields in
  match value with
  | None -> Ok None
  | Some value ->
    decode value
    |> Result.map Option.some
    |> Result.map_error (fun detail ->
      Error.Serialization
        (JsonParseError
           { detail =
               Printf.sprintf
                 "Checkpoint ToolResult field %s has invalid %s: %s"
                 field
                 type_name
                 detail
           }))
;;

let tool_result_fields json =
  match json with
  | `Assoc fields -> Ok fields
  | non_object ->
    Error
      (Error.Serialization
         (JsonParseError
            { detail =
                Printf.sprintf
                  "Checkpoint ToolResult must be an object, got %s"
                  (Yojson.Safe.to_string non_object)
            }))
;;

let rec of_json_strict json : (content_block, Error.t) result =
  try
    match
      Llm_provider.Api_common.content_block_of_json
        ~parse_tool_result_json:false
        json
    with
    | Some
        (ToolResult
           { tool_use_id
           ; content
           ; outcome = wire_outcome
           ; json = _
           ; content_blocks = _
           }) ->
      let* fields = tool_result_fields json in
      let* text_content = unique_optional_field ~field:"text_content" fields in
      let* content =
        match text_content with
        | None -> Ok content
        | Some (`String text) -> Ok text
        | Some _ ->
          Error
            (Error.Serialization
               (JsonParseError
                  { detail = "Checkpoint ToolResult text_content must be a string" }))
      in
      let* content_blocks =
        match List.assoc_opt "content" fields with
        | Some (`String _) -> Ok None
        | Some (`List blocks) ->
          let+ blocks = List.map of_json_strict blocks |> result_all in
          Some blocks
        | Some _ ->
          Error
            (Error.Serialization
               (JsonParseError
                  { detail = "Checkpoint ToolResult content must be a string or an array"
                  }))
        | None ->
          Error
            (Error.Serialization
               (JsonParseError { detail = "Checkpoint ToolResult is missing content" }))
      in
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
      let* outcome =
        match wire_outcome, failure_kind, error_class with
        | Tool_succeeded, None, None -> Ok Tool_succeeded
        | Tool_succeeded, _, _ ->
          Error
            (Error.Serialization
               (JsonParseError
                  { detail =
                      "Checkpoint ToolResult marks success but contains failure \
                       provenance"
                  }))
        | Tool_failed _, Some failure_kind, error_class ->
          Ok (Tool_failed { failure_kind; error_class })
        | Tool_failed _, None, None ->
          Error
            (Error.Serialization
               (JsonParseError
                  { detail =
                      "Checkpoint ToolResult failure is missing failure_kind provenance"
                  }))
        | Tool_failed _, None, Some _ ->
          Error
            (Error.Serialization
               (JsonParseError
                  { detail = "Checkpoint ToolResult has error_class without failure_kind"
                  }))
      in
      Ok
        (ToolResult { tool_use_id; content; outcome; json = None; content_blocks })
    | Some (ReasoningDetails { details; _ }) ->
      let* fields =
        match json with
        | `Assoc fields -> Ok fields
        | _ ->
          Error
            (Error.Serialization
               (JsonParseError
                  { detail = "Checkpoint ReasoningDetails must be a JSON object" }))
      in
      let* reasoning_content = unique_optional_field ~field:"reasoning_content" fields in
      (match reasoning_content with
       | None -> Ok (ReasoningDetails { reasoning_content = None; details })
       | Some (`String reasoning_content) ->
         Ok (ReasoningDetails { reasoning_content = Some reasoning_content; details })
       | Some _ ->
         Error
           (Error.Serialization
              (JsonParseError
                 { detail =
                     "Checkpoint ReasoningDetails reasoning_content must be a string"
                 })))
    | Some
        (( Text _ | Thinking _ | RedactedThinking _ | ToolUse _ | ToolReference _ | Image _
         | Document _ | Audio _ ) as block) -> Ok block
    | None ->
      (* The option-returning decoder collapses every refusal into [None], and
         reading the block's own "type" back out of the JSON described the
         wrong thing: a [tool_use] block with a blank id is refused for the id,
         not for being an unknown type, and the message said "Unknown content
         block type: tool_use" about a type the decoder knows perfectly well.
         The result-returning decoder next to it already names the field it
         refused, so the reason travels instead of being guessed. *)
      let detail =
        match
          Llm_provider.Api_common.content_block_of_json_result
            ~parse_tool_result_json:false
            json
        with
        | Ok _ ->
          (* [content_block_of_json] is [content_block_of_json_result] with the
             error dropped, so the two cannot disagree; this arm exists because
             the type does not say so. *)
          "Checkpoint content block was refused without a reason"
        | Error error ->
          Llm_provider.Api_common.content_block_decode_error_to_string error
      in
      Error (Error.Serialization (JsonParseError { detail }))
  with
  | Yojson.Safe.Util.Type_error (msg, _) ->
    Error
      (Error.Serialization
         (JsonParseError { detail = Printf.sprintf "Invalid content block: %s" msg }))
  | Yojson.Json_error msg ->
    Error
      (Error.Serialization
         (JsonParseError { detail = Printf.sprintf "Invalid content block: %s" msg }))
  | Failure msg ->
    Error
      (Error.Serialization
         (JsonParseError { detail = Printf.sprintf "Invalid content block: %s" msg }))
;;
