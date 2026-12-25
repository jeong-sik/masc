module Mcp = Mcp_protocol.Mcp_types
module P = Llm_provider.Types

let private_result_mime = "application/vnd.masc.mcp-result+json"

let external_blob_mime declared =
  let mime = Tool_blob_media_store.blob_mime declared in
  if String.equal mime Tool_output.artifact_manifest_mime
     || String.equal mime private_result_mime
     || String.equal mime Keeper_mcp_view.mime
  then "application/octet-stream"
  else mime

(* Where a resource block of an attached service's answer comes from, as the
   model reads beside the block and in the text fallback. *)
let mcp_source = "MCP"

type block =
  | Native_block of P.content_block
  | Binary_resource of { uri : string; mime_type : string option; bytes : string }

type shared_image = { media_type : string; encoded : string }

type schema_check = Keeper_mcp_view.schema_check = Undeclared | Validated | Unchecked

type projection =
  { content : string
  ; content_blocks : block list option
  ; shared_view : Keeper_mcp_view.t
  ; schema_check : schema_check
  ; shared_images : shared_image list
  }

open Result.Syntax

let object_fields = function
  | `Assoc fields ->
    let rec unique seen = function
      | [] -> Ok fields
      | (key, _) :: rest ->
        if Set_util.StringSet.mem key seen then Error "duplicate object field"
        else unique (Set_util.StringSet.add key seen) rest
    in
    unique Set_util.StringSet.empty fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "expected an object"

let optional_string fields key =
  match List.assoc_opt key fields with
  | None | Some (`String _) -> Ok ()
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error "optional content field must be a string"

let validate_annotations fields =
  match List.assoc_opt "annotations" fields with
  | None -> Ok ()
  | Some raw ->
    let* fields = object_fields raw in
    let* () = match List.assoc_opt "audience" fields with
      | None -> Ok ()
      | Some (`List roles) ->
        List.fold_left (fun result role ->
          let* () = result in
          match Mcp.role_of_yojson role with
          | Ok (Mcp.User | Mcp.Assistant) -> Ok ()
          | Error _ -> Error "invalid audience role") (Ok ()) roles
      | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
        Error "audience must be an array"
    in
    match List.assoc_opt "priority" fields with
    | None -> Ok ()
    | Some (`Int value) when value = 0 || value = 1 -> Ok ()
    | Some (`Float value) when Float.is_finite value && value >= 0. && value <= 1. -> Ok ()
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
      Error "priority must be a number between zero and one"

let validate_shape raw =
  let* fields = object_fields raw in
  let* () = validate_annotations fields in
  let* () = List.fold_left (fun result key ->
    let* () = result in optional_string fields key) (Ok ())
    [ "type"; "text"; "data"; "mimeType"; "uri"; "name"; "description" ] in
  match List.assoc_opt "resource" fields with
  | None -> Ok ()
  | Some resource ->
    let* fields = object_fields resource in
    let* () = validate_annotations fields in
    let* () = List.fold_left (fun result key ->
      let* () = result in optional_string fields key) (Ok ())
      [ "uri"; "text"; "blob"; "mimeType"; "mime_type" ] in
    (* The SDK accepts both body fields and a second MIME spelling. Neither
       may silently select one of two contradictory source values. *)
    let* () = match List.assoc_opt "mimeType" fields, List.assoc_opt "mime_type" fields with
      | Some _, Some _ -> Error "embedded resource has two MIME declarations"
      | None, None | Some _, None | None, Some _ -> Ok () in
    match List.assoc_opt "text" fields, List.assoc_opt "blob" fields with
    | Some _, Some _ -> Error "embedded resource has both text and blob"
    | None, None -> Error "embedded resource has no body"
    | Some _, None | None, Some _ -> Ok ()

let assistant_visible = function
  | None | Some { Mcp.audience = None; _ } -> true
  | Some { Mcp.audience = Some roles; _ } ->
    List.exists (function Mcp.Assistant -> true | Mcp.User -> false) roles

let user_visible = function
  | None | Some { Mcp.audience = None; _ } -> true
  | Some { Mcp.audience = Some roles; _ } ->
    List.exists (function Mcp.User -> true | Mcp.Assistant -> false) roles

let collect_image images = function
  | Native_block (P.Image { media_type; source = P.Base64 encoded }) ->
    { media_type; encoded } :: images
  | Native_block (P.Image { source = (P.Url _ | P.File_id _); _ }
                 | P.Text _ | P.Audio _ | P.Document _ | P.ToolUse _
                 | P.ToolResult _ | P.Thinking _ | P.RedactedThinking _
                 | P.ReasoningDetails _ | P.ToolReference _)
  | Binary_resource _ -> images

let annotations = function
  | Mcp.TextContent { annotations; _ }
  | Mcp.ImageContent { annotations; _ }
  | Mcp.AudioContent { annotations; _ }
  | Mcp.ResourceContent { annotations; _ }
  | Mcp.ResourceLinkContent { annotations; _ } -> annotations

let decode_base64 data =
  match Base64.decode data with
  | Error (`Msg _) -> Error "payload is not valid base64"
  | Ok bytes when not (String.equal (Base64.encode_string bytes) data) ->
    Error "payload is not canonical padded base64"
  | Ok bytes -> Ok bytes

let media ~source ~kind ~media_type ~data make =
  (* MIME type/subtype are case-insensitive; parameter values need not be.
     Keep the original spelling in the retained MCP envelope. *)
  let media_type = match String.index_opt media_type ';' with
    | None -> String.trim media_type |> String.lowercase_ascii
    | Some index ->
      (String.sub media_type 0 index |> String.trim |> String.lowercase_ascii)
      ^ String.sub media_type index (String.length media_type - index)
  in
  if String.trim media_type = "" then Error "media has no MIME type"
  else
    let* raw = decode_base64 data in
    if String.equal raw "" then Error "media payload is empty"
    else
        Ok
          ( Printf.sprintf "[%s %s: %s, %d bytes]" source kind media_type (String.length raw)
          , [ Native_block (make ~media_type ~source:(P.Base64 data)) ] )

let resource_reference ~source ~uri ~name ~description ~mime_type =
  let optional key = function None -> [] | Some value -> [ key, `String value ] in
  Keeper_mcp_view.resource_reference_prefix source ^ Yojson.Safe.to_string
    (`Assoc ([ "uri", `String uri ] @ optional "name" name
             @ optional "description" description @ optional "mimeType" mime_type))

type resource_media = Resource_image | Resource_audio | Resource_pdf

(* MCP's ResourceContent has no modality tag. Decode only the declared MIME
   forms our existing image and H5 readers carry. Other blobs remain binary
   resources; a URI supplies no authority to reinterpret them as documents.
   Of the nine document formats only a PDF becomes a document block here;
   the other eight stay binary resources. *)
let resource_media media_type =
  let mime = Tool_blob_media_store.blob_mime media_type |> String.lowercase_ascii in
  if List.mem mime Runtime_official_client_tool.official_client_image_media_types
  then Some Resource_image
  else match mime with
    | "audio/wav" | "audio/x-wav" | "audio/wave" | "audio/mpeg" | "audio/mp3"
    | "audio/ogg" | "audio/flac" | "audio/mp4" | "audio/m4a" | "audio/x-m4a"
    | "audio/webm" -> Some Resource_audio
    | other ->
      (match Document_format.of_wire_mime other with
       | Some Pdf -> Some Resource_pdf
       | Some (Hwp | Hwpx | Doc | Docx | Xls | Xlsx | Ppt | Pptx) | None -> None)

let project_item ~source = function
  | Mcp.TextContent { text; _ } -> Ok (text, [ Native_block (P.Text text) ])
  | Mcp.ImageContent { data; mime_type; _ } ->
    media ~source:mcp_source ~kind:"image" ~media_type:mime_type ~data P.image_block
  | Mcp.AudioContent { data; mime_type; _ } ->
    media ~source:mcp_source ~kind:"audio" ~media_type:mime_type ~data P.audio_block
  | Mcp.ResourceLinkContent { uri; name; description; mime_type; _ } ->
    let reference = resource_reference ~source ~uri ~name ~description ~mime_type in
    Ok (reference, [ Native_block (P.Text reference) ])
  | Mcp.ResourceContent { resource; _ } ->
    let reference = resource_reference ~source ~uri:resource.uri ~name:None
      ~description:None ~mime_type:resource.mime_type in
    (match resource.text, resource.blob with
     | Some text, None ->
       Ok (reference ^ "\n" ^ text, [ Native_block (P.Text reference); Native_block (P.Text text) ])
     | None, Some data ->
       (match resource.mime_type, Option.bind resource.mime_type resource_media with
        | Some media_type, Some kind ->
          let kind, make = match kind with
            | Resource_image -> "image", P.image_block
            | Resource_audio -> "audio", P.audio_block
            | Resource_pdf -> "document", P.document_block in
          let* summary, blocks = media ~source ~kind ~media_type ~data make in
          Ok (reference ^ "\n" ^ summary, Native_block (P.Text reference) :: blocks)
        | (None | Some _), None | None, Some _ ->
          let* bytes = decode_base64 data in
          let summary = Printf.sprintf "[%s binary resource: %d bytes]" source (String.length bytes) in
          Ok (reference ^ "\n" ^ summary,
              [ Native_block (P.Text reference)
              ; Binary_resource { uri = resource.uri; mime_type = resource.mime_type; bytes }
              ]))
     | Some _, Some _ -> Error "embedded resource has both text and blob"
     | None, None -> Error "embedded resource has no body")

(* How deeply a value nests: 0 for a scalar, 1 for a list or an object of
   scalars. *)
let rec nesting : Yojson.Safe.t -> int = function
  | `List items -> 1 + List.fold_left (fun deepest item -> max deepest (nesting item)) 0 items
  | `Assoc fields ->
    1 + List.fold_left (fun deepest (_, value) -> max deepest (nesting value)) 0 fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> 0

(* MCP asks a server that returns structuredContent to return the same value
   once more, serialized, in a text item, for clients that read only
   [content] ("Structured Content",
   https://modelcontextprotocol.io/specification/2025-11-25/server/tools). A
   reader that was shown such an item has the value already. The comparison
   is between parsed values, so spacing and the order of an object's keys do
   not matter, and an integer never equals a float. A text that does not
   parse, holds a comment, or is another value restates nothing.

   The parser and the comparison recurse once for each level of nesting, and
   before this a text item was never parsed. So a text is parsed only when it
   nests no deeper than the value it would have to equal, which the response
   was already parsed to. *)
let restates_structured ~structured text =
  match Keeper_mcp_view.text_nesting text with
  | None -> false
  | Some deepest ->
    (match
       deepest <= nesting structured
       && Yojson.Safe.equal (Yojson.Safe.from_string text) structured
     with
     | same -> same
     | exception (Yojson.Json_error _ | Stack_overflow) -> false)

(* Use the existing local value validator. MCP JSON Schema objects are
   open by default. Fill in that default only at schema positions. Never
   fetch a reference or claim validation of an unsupported keyword. *)
let rec schema_defaults = function
  | `Assoc fields ->
      let fields = List.map (function
        | "properties", `Assoc props ->
            "properties", `Assoc (List.map (fun (name, child) -> name, schema_defaults child) props)
        | "items", child -> "items", schema_defaults child
        | "oneOf", `List branches -> "oneOf", `List (List.map schema_defaults branches)
        | field -> field) fields in
      if List.assoc_opt "type" fields = Some (`String "object")
         && not (List.mem_assoc "oneOf" fields) then
        let add name value fields =
          if List.mem_assoc name fields then fields else (name,value)::fields in
        `Assoc (fields |> add "additionalProperties" (`Bool true) |> add "properties" (`Assoc []))
      else `Assoc fields
  | other -> other

let check_output (result : Mcp_client.tool_result) =
  let invalid = Error "MCP structuredContent does not match the declared outputSchema" in
  match result.contract.schema, result.structured_content with
  | None, _ -> Ok Undeclared
  | Some _, _ when result.is_error -> Ok Unchecked
  | Some _, None -> Error "MCP result has no structuredContent for the declared outputSchema"
  | Some (`Bool true | `Assoc []), Some _ -> Ok Validated
  | Some (`Bool false), Some _ -> invalid
  | Some (`Assoc ["type", `String "null"]), Some v -> if v = `Null then Ok Validated else invalid
  | Some declaration, Some value ->
      let schema = schema_defaults declaration in
      (match Lane_addon_action.validate_value_schema schema with
       | Error _ -> Ok Unchecked
       | Ok () ->
           let* value = Lane_addon_json.canonical value in
           if not (Tool_input_contract.bounds_comparable ~schema value) then Ok Unchecked
           else match Lane_addon_action.validate_input ~schema ~name:"structuredContent" value with
           | Ok _ -> Ok Validated
           | Error _ -> invalid)

let nested_annotations = function
  | `Assoc fields ->
      (match List.assoc_opt "resource" fields with
       | Some (`Assoc resource) ->
           (match List.assoc_opt "annotations" resource with
            | None -> Ok None
            | Some raw ->
                Mcp.content_annotations_of_yojson raw |> Result.map Option.some
                |> Result.map_error (fun _ -> "invalid resource annotations"))
       | Some _ | None -> Ok None)
  | _ -> Ok None

let shared_kind = function
  | Mcp.TextContent _ -> Keeper_mcp_view.Text
  | Mcp.ResourceLinkContent _ -> Resource_link
  | Mcp.ResourceContent {resource; _} when Option.is_some resource.text -> Resource
  | Mcp.ResourceContent _ | Mcp.ImageContent _ | Mcp.AudioContent _ -> Media

(* [source] names where a resource block comes from in the words the model
   reads beside it and in the text fallback. It is an attached service's,
   [mcp_source], unless a producer that carries bytes under this shape names
   itself. *)
let project ?(source = mcp_source) (result : Mcp_client.tool_result) =
  let* schema_check = check_output result in
  let* items = match result.content with
    | `List items -> Ok items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Error "MCP content must be an array" in
  let rec collect index texts blocks images = function
    | [] -> Ok (List.rev texts, List.rev blocks, List.rev images)
    | raw :: rest ->
      let projected =
        let* () = validate_shape raw in
        let* item = match Mcp.tool_content_of_yojson raw with
          | Ok item -> Ok item
          | Error _ -> Error "unsupported or malformed content item" in
        let audience = annotations item in
        let* nested = nested_annotations raw in
        if assistant_visible audience && assistant_visible nested then
          let* text, projected = project_item ~source item in
          let shared = user_visible audience && user_visible nested in
          let images = if shared && not result.is_error then List.fold_left collect_image images projected else images in
          let kind = if shared then shared_kind item else Keeper_mcp_view.Omitted in
          Ok (Some ((kind,text), projected, images))
        else Ok None
      in
      (match projected with
       | Error reason -> Error (Printf.sprintf "MCP content[%d]: %s" index reason)
       | Ok None -> collect (index + 1) texts blocks images rest
       | Ok (Some (text, projected_blocks, images)) ->
         collect (index + 1) (text :: texts) (List.rev_append projected_blocks blocks) images rest)
  in
  let* texts, blocks, shared_images = collect 0 [] [] [] items in
  let texts, blocks = match result.structured_content with
    | None -> texts, blocks
    (* [texts] holds only what the assistant may read, so a copy addressed to
       the user alone does not stand in for the value. *)
    | Some structured when List.exists (fun (_,text) -> restates_structured ~structured text) texts ->
      (* Only the host compares serialized JSON with structuredContent.
         Equivalent copies may have a different object key order. Mark a
         single shared occurrence and leave the remaining text intact. *)
      let classify marked = function
        | Keeper_mcp_view.Text, text when not marked && restates_structured ~structured text ->
            true, (Keeper_mcp_view.Structured, text)
        | ((Keeper_mcp_view.Text | Resource | Resource_link | Structured | Media | Omitted), _)
            as pair -> marked, pair
      in
      let _, texts = List.fold_left_map classify false texts in
      texts, blocks
    | Some structured ->
      let text = (if blocks = [] then "" else Keeper_mcp_view.structured_prefix)
                 ^ Yojson.Safe.to_string structured in
      texts @ [ Keeper_mcp_view.Structured, text ], blocks @ [ Native_block (P.Text text) ] in
  let content, shared_view = Keeper_mcp_view.compose ~schema_check ~contract:result.contract texts in
  Ok { content
     ; shared_view
     ; content_blocks = (match blocks with [] -> None | _ :: _ -> Some blocks)
     ; schema_check
     ; shared_images }
