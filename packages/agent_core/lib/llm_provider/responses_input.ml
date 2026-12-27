open Types

type part =
  | Input of (string * Yojson.Safe.t) list
  | Sound of (string * Yojson.Safe.t) list

type output =
  | Scalar of string
  | Parts of part list

type role =
  | As_developer
  | As_system
  | As_user

type t =
  | Message of
      { role : role
      ; parts : part list
      }
  | Function_output of
      { call_id : string
      ; output : output
      }
  | From_model of Yojson.Safe.t

let backend = "openai_responses"

(* ── What a person, a tool or the host wrote ───────────── *)

let input_text text =
  Input [ "type", `String "input_text"; "text", `String (Utf8_sanitize.sanitize text) ]
;;

let input_image ~media_type ~source =
  (* The responses surface takes image_url OR file_id on input_image,
     mutually exclusive; the docs' file_id names a Files API upload. Same
     three-carrier mapping as the chat serializer. *)
  let carrier =
    match source with
    | Url url -> "image_url", `String url
    | File_id file_id -> "file_id", `String file_id
    | Base64 _ ->
      ( "image_url"
      , `String
          (Api_common.base64_media_data_url ~backend ~block:"image" ~media_type source) )
  in
  Input [ "type", `String "input_image"; carrier ]
;;

let input_file ~media_type ~source =
  let carrier =
    match source with
    | File_id file_id -> [ "file_id", `String file_id ]
    | Url url -> [ "file_url", `String url ]
    | Base64 _ ->
      let data =
        Api_common.base64_media_data_url ~backend ~block:"document" ~media_type source
      in
      (* Responses requires a filename for inline PDF data. *)
      ("file_data", `String data)
      ::
      (if String.equal (String.lowercase_ascii media_type) "application/pdf"
       then [ "filename", `String "document.pdf" ]
       else [])
  in
  Input (("type", `String "input_file") :: carrier)
;;

let input_audio ~media_type ~source =
  let format = Backend_openai_serialize.openai_audio_format_wire ~backend media_type in
  let data = Api_common.base64_media_payload ~backend ~block:"audio" source in
  Sound
    [ "type", `String "input_audio"
    ; "input_audio", `Assoc [ "data", `String data; "format", `String format ]
    ]
;;

let part_of_block = function
  | Text text -> Some (input_text text)
  | Image { media_type; source } -> Some (input_image ~media_type ~source)
  | Document { media_type; source } -> Some (input_file ~media_type ~source)
  | Audio { media_type; source } -> Some (input_audio ~media_type ~source)
  | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ | ToolResult _ ->
    None
;;

let message role blocks =
  match List.filter_map part_of_block blocks with
  | [] -> []
  | _ :: _ as parts -> [ Message { role; parts } ]
;;

let developer_prompt prompt = Message { role = As_developer; parts = [ input_text prompt ] }

(* ── Tool results ──────────────────────────────────────── *)

let rec content_has_tool_reference blocks =
  List.exists
    (function
      | ToolReference _ -> true
      | ToolResult { content_blocks = Some nested; _ } -> content_has_tool_reference nested
      | Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolUse _
      | ToolResult { content_blocks = None; _ }
      | Image _
      | Document _
      | Audio _ -> false)
    blocks
;;

let content_string_of_tool_result ~content ~content_blocks =
  match content_blocks with
  | Some blocks when content_has_tool_reference blocks ->
    Utf8_sanitize.sanitize content
  | Some blocks ->
    Yojson.Safe.to_string (`List (List.map Api_common.content_block_to_json blocks))
  | None -> Utf8_sanitize.sanitize content
;;

(* Responses function outputs accept an array of input_text/input_image/input_file,
   not the full input-message union (in particular, not input_audio). Project
   images natively and retain other structured blocks as their existing JSON
   text representation. Nested image-bearing results use text boundaries because
   the output union has no native nested tool_result part. Their identity and
   error flag enclose the ordered child parts. The canonical checkpoint stays
   unchanged.
   https://github.com/openai/openai-python/blob/main/src/openai/types/responses/response_function_call_output_item_list_param.py *)
let rec tool_output_parts = function
  | Text text -> [ input_text text ]
  | Image { media_type; source } -> [ input_image ~media_type ~source ]
  | ToolResult { tool_use_id; outcome; content_blocks = Some blocks; _ }
    when content_has_image blocks ->
    let identity =
      Yojson.Safe.to_string
        (`Assoc
            [ "tool_use_id", `String (Tool_call_id_wire.wire_id_for_openai tool_use_id)
            ; "is_error", `Bool (tool_result_outcome_is_error outcome)
            ])
    in
    (input_text ("Begin nested tool result " ^ identity)
     :: List.concat_map tool_output_parts blocks)
    @ [ input_text ("End nested tool result " ^ identity) ]
  | (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
    | ToolReference _ | ToolResult _ | Document _ | Audio _) as block ->
    [ input_text (Yojson.Safe.to_string (Api_common.content_block_to_json block)) ]
;;

let function_outputs blocks =
  blocks
  |> List.filter_map (function
    | ToolResult { tool_use_id; content; content_blocks; _ } ->
      let output =
        match content_blocks with
        | Some blocks
          when content_has_image blocks && not (content_has_tool_reference blocks) ->
          Parts (List.concat_map tool_output_parts blocks)
        | Some _ | None -> Scalar (content_string_of_tool_result ~content ~content_blocks)
      in
      Some
        (Function_output
           { call_id = Tool_call_id_wire.wire_id_for_openai tool_use_id; output })
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | Image _
    | Document _
    | Audio _ -> None)
;;

(* ── What the model wrote ──────────────────────────────── *)

let output_text text =
  `Assoc [ "type", `String "output_text"; "text", `String (Utf8_sanitize.sanitize text) ]
;;

let assistant_message ?(phase = []) texts =
  From_model
    (`Assoc
        (phase
         @ [ "type", `String "message"
           ; "role", `String "assistant"
           ; "content", `List (List.map output_text texts)
           ]))
;;

let opaque_reasoning ~message_index data =
  let refuse () =
    invalid_arg
      (Printf.sprintf
         "Backend_openai_responses.build_request: malformed opaque reasoning at history \
          index %d"
         message_index)
  in
  match Json_util.from_string_bounded_exn data with
  | exception Yojson.Json_error _ -> refuse ()
  | `Assoc fields as item ->
    (match List.assoc_opt "type" fields with
     | Some (`String "reasoning") -> From_model item
     | Some
         (`String _ | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
     | None -> refuse ())
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> refuse ()
;;

let of_assistant_block ~message_index = function
  | Text text when not (Api_common.string_is_blank text) -> Some (assistant_message [ text ])
  | Thinking { content; _ } when not (Api_common.string_is_blank content) ->
    Some
      (From_model
         (`Assoc
             [ "type", `String "reasoning"
             ; ( "summary"
               , `List [ `Assoc [ "type", `String "summary_text"; "text", `String content ] ]
               )
             ]))
  | RedactedThinking data -> Some (opaque_reasoning ~message_index data)
  | ToolUse { id; name; input } ->
    Some
      (From_model
         (`Assoc
             [ "type", `String "function_call"
             ; "call_id", `String (Tool_call_id_wire.wire_id_for_openai id)
             ; "name", `String name
             ; "arguments", `String (Yojson.Safe.to_string input)
             ]))
  | Text _ | Thinking _ | ReasoningDetails _ | ToolResult _ | ToolReference _ | Image _
  | Document _ | Audio _ -> None
;;

(* The API takes a reasoning item back only together with the item it came
   before, and refuses one with nothing after it. Admission can remove that
   item: a refused call leaves its group empty and [Response_replay.retain]
   drops the group, and a length-cut response loses its cut call the same way.
   History keeps the reasoning; only this request leaves it out. *)
let without_trailing_reasoning groups =
  let rec drop = function
    | (Response_replay.Reasoning, _) :: rest -> drop rest
    | ((Response_replay.Message _ | Response_replay.Function_call | Response_replay.Image_generation), _) :: _ as kept ->
      kept
    | [] -> []
  in
  List.rev (drop (List.rev groups))
;;

let of_replay_group ~message_index (kind, blocks) =
  match kind with
  | Response_replay.Message phase ->
    let text = function
      | Text text -> text
      | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _
      | ToolReference _ | Image _ | Document _ | Audio _ ->
        invalid_arg "responses_replay:message_content_kind"
    in
    [ assistant_message ~phase:(Response_replay.phase_fields phase) (List.map text blocks) ]
  | Response_replay.Reasoning | Response_replay.Function_call | Response_replay.Image_generation ->
    List.filter_map (of_assistant_block ~message_index) blocks
;;

let of_assistant ~message_index (msg : message) =
  match Response_replay.of_metadata ~content:msg.content msg.metadata with
  | Error detail -> invalid_arg detail
  | Ok None -> List.filter_map (of_assistant_block ~message_index) msg.content
  | Ok (Some replay) ->
    (match Response_replay.partition ~content:msg.content replay with
     | Error detail -> invalid_arg detail
     | Ok groups ->
       (* A dropped item is read too, so a malformed one is still refused. *)
       groups
       |> List.map (fun ((kind, _) as group) -> kind, of_replay_group ~message_index group)
       |> without_trailing_reasoning
       |> List.concat_map snd)
;;

let of_history messages =
  messages
  |> List.mapi (fun message_index (msg : message) ->
    match msg.role with
    | System -> message As_system msg.content
    | User -> function_outputs msg.content @ message As_user msg.content
    | Assistant -> of_assistant ~message_index msg
    | Tool -> function_outputs msg.content)
  |> List.concat
;;

(* ── JSON ──────────────────────────────────────────────── *)

let part_to_json = function
  | Input fields | Sound fields -> `Assoc fields
;;

let role_to_string = function
  | As_developer -> "developer"
  | As_system -> "system"
  | As_user -> "user"
;;

let message_to_json role parts =
  `Assoc [ "role", `String (role_to_string role); "content", `List parts ]
;;

let function_output_to_json call_id output =
  `Assoc
    [ "type", `String "function_call_output"; "call_id", `String call_id; "output", output ]
;;

let to_json = function
  | Message { role; parts } -> message_to_json role (List.map part_to_json parts)
  | Function_output { call_id; output = Scalar text } ->
    function_output_to_json call_id (`String text)
  | Function_output { call_id; output = Parts parts } ->
    function_output_to_json call_id (`List (List.map part_to_json parts))
  | From_model item -> item
;;

(* ── Prompt cache ──────────────────────────────────────── *)

(* OpenAI Responses explicit prompt-cache breakpoint marker (GPT-5.6 / 6 / 6.2).
   Always emit ["mode": "explicit"] (never empty [{}]) and omit ["ttl"] so the
   breakpoint inherits the default 30m lifetime rather than triggering 2.5x 12h
   cache writes. *)
let breakpoint = "prompt_cache_breakpoint", `Assoc [ "mode", `String "explicit" ]

let mark_part = function
  | Input fields -> Some (`Assoc (fields @ [ breakpoint ]))
  | Sound _ -> None
;;

let mark_parts parts =
  Prompt_cache_boundary.mark_last ~marked:mark_part ~plain:part_to_json parts
;;

let mark_item = function
  | Message { role; parts } -> Option.map (message_to_json role) (mark_parts parts)
  | Function_output { call_id; output } ->
    let parts =
      match output with
      | Scalar text -> [ input_text text ]
      | Parts parts -> parts
    in
    Option.map (fun parts -> function_output_to_json call_id (`List parts)) (mark_parts parts)
  | From_model _ -> None
;;

let mark_last items = Prompt_cache_boundary.mark_last ~marked:mark_item ~plain:to_json items
