open Llm_provider
open Types
open Test_backend_openai_codec_fixture

module Responses = Backend_openai_responses
module Serialize = Backend_openai_serialize

let ollama_messages ~supports_image_input messages =
  let caps = Capabilities.default_capabilities in
  match
    Serialize.ollama_messages_of_history
      ~modality_priority:caps.modality_priority
      ~supports_image_input
      ~supports_document_input:caps.supports_document_input
      messages
  with
  | Ok messages -> List.map Chat_message.to_json messages
  | Error error -> Alcotest.fail ("Ollama history serialization failed: " ^ error)
;;

let test_content_parts_cover_modalities () =
  let parts =
    Serialize.openai_content_parts_of_blocks
      [ Text "hello"
      ; Image { media_type = "image/png"; source = Types.Base64 "img" }
      ; Document
          { media_type = "application/pdf"; source = Types.Base64 "doc" }
      ; Audio { media_type = "wav"; source = Types.Base64 "aud" }
      ; Thinking { signature = None; content = "hidden" }
      ; RedactedThinking "redacted"
      ; ToolUse { id = "tc"; name = "tool"; input = `Assoc [] }
      ]
    |> List.map Chat_message.part_to_json
  in
  check_int "parts" 4 (List.length parts);
  let text = List.nth parts 0 in
  check_string "text type" "text" (member "type" text |> to_string);
  check_string "text value" "hello" (member "text" text |> to_string);
  let image = List.nth parts 1 in
  check_string "image type" "image_url" (member "type" image |> to_string);
  check_string
    "image url"
    "data:image/png;base64,img"
    (member "image_url" image |> member "url" |> to_string);
  let document = List.nth parts 2 in
  (* agent-core boundary: a document is emitted as the Chat Completions [file] part. It
     used to be relabelled [image_url], which silently retyped the block as an
     image. *)
  check_string "document type" "file" (member "type" document |> to_string);
  check_string
    "document file_data"
    "data:application/pdf;base64,doc"
    (member "file" document |> member "file_data" |> to_string);
  let audio = List.nth parts 3 in
  check_string "audio type" "input_audio" (member "type" audio |> to_string);
  check_string
    "audio format"
    "wav"
    (member "input_audio" audio |> member "format" |> to_string)

let test_content_parts_reference_carriers () =
  (* The two reference carriers stop dying at base64_data_url's
     unsupported-source rejection and reach their native wire forms — an
     external URL stays the image_url, a Files API id becomes the [file]
     part's file_id. *)
  let parts =
    Serialize.openai_content_parts_of_blocks
      [ Image { media_type = "image/png"; source = Types.Url "https://example.com/a.png" }
      ; Image { media_type = "image/png"; source = Types.File_id "file-api-1" }
      ]
    |> List.map Chat_message.part_to_json
  in
  check_int "reference parts" 2 (List.length parts);
  let url_part = List.nth parts 0 in
  check_string "url carrier type" "image_url" (member "type" url_part |> to_string);
  check_string
    "url carrier passthrough"
    "https://example.com/a.png"
    (member "image_url" url_part |> member "url" |> to_string);
  let file_part = List.nth parts 1 in
  check_string "file carrier type" "file" (member "type" file_part |> to_string);
  check_string
    "file carrier id"
    "file-api-1"
    (member "file" file_part |> member "file_id" |> to_string)
;;

let test_non_base64_media_source_fails_closed () =
  (* OpenAI chat images and Responses documents support native reference
     carriers ([image_url]/[file_id] and [input_file] with [file_id]/[file_url]
     since #53575). The fail-closed contract remains for backends and media
     kinds with no native reference carrier: ollama rejects a URL image, and
     the Responses surface rejects non-base64 audio ([File_id]/[Url]). *)
  let caps = Capabilities.default_capabilities in
  Alcotest.(check bool)
    "ollama image url fails closed as typed Error"
    true
    (Result.is_error
       (Serialize.ollama_messages_of_history
          ~modality_priority:caps.modality_priority
          ~supports_image_input:true
          ~supports_document_input:caps.supports_document_input
          [ msg
              User
              [ Image
                  { media_type = "image/png"
                  ; source = Types.Url "https://example.invalid/image.png"
                  }
              ]
          ]));
  let media_capable_config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"gpt-test"
      ~base_url:""
      ~model_capabilities_override:
        { Capabilities.openai_compat_chat_capabilities with
          supports_document_input = true
        ; supports_audio_input = true
        }
      ()
  in
  let doc_body =
    Responses.build_request
      ~config:media_capable_config
      ~messages:
        [ msg
            User
            [ Document
                { media_type = "application/pdf"
                ; source = Types.File_id "file_abc123"
                }
            ; Document
                { media_type = "application/pdf"
                ; source = Types.Url "https://example.invalid/doc.pdf"
                }
            ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let doc_parts =
    member "input" doc_body |> to_list |> List.hd |> member "content" |> to_list
  in
  check_int "responses document reference parts" 2 (List.length doc_parts);
  let file_id_part = List.nth doc_parts 0 in
  check_string "responses file_id type" "input_file"
    (member "type" file_id_part |> to_string);
  check_string "responses file_id value" "file_abc123"
    (member "file_id" file_id_part |> to_string);
  let file_url_part = List.nth doc_parts 1 in
  check_string "responses file_url type" "input_file"
    (member "type" file_url_part |> to_string);
  check_string "responses file_url value" "https://example.invalid/doc.pdf"
    (member "file_url" file_url_part |> to_string);
  expect_invalid_arg "responses audio file_id" (fun () ->
    Responses.build_request
      ~config:media_capable_config
      ~messages:
        [ msg
            User
            [ Audio
                { media_type = "audio/wav"
                ; source = Types.File_id "file_abc123"
                }
            ]
        ]
      ()
    |> ignore);
  expect_invalid_arg "responses audio url" (fun () ->
    Responses.build_request
      ~config:media_capable_config
      ~messages:
        [ msg
            User
            [ Audio
                { media_type = "audio/wav"
                ; source = Types.Url "https://example.invalid/clip.wav"
                }
            ]
        ]
      ()
    |> ignore)
;;

let test_user_text_projection () =
  let project blocks =
    Serialize.openai_messages_of_message (msg User blocks)
    |> only "one user message" |> member "content" |> to_string
  in
  check_string "empty Text is still a message" "" (project [ Text "" ]);
  let blocks =
    [ Text "a\000b"; Thinking { signature = None; content = "mid" }
    ; Text "\255끝"; RedactedThinking "omitted" ]
  in
  check_string "block order, separator and UTF-8 repair" "a b\nmid\n�끝" (project blocks)
;;

let test_openai_user_messages_reject_tool_result_and_drop_empty () =
  let user =
    msg
      User
      [ Text "first"
      ; Text "second"
      ; ToolResult
          { tool_use_id = "call-1"
          ; content = "42"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks = None
          }
      ]
  in
  Alcotest.check_raises
    "ToolResult requires role Tool"
    (Invalid_argument
       "Backend_openai_serialize.openai_messages_of_message: ToolResult requires role \
        tool")
    (fun () -> ignore (Serialize.openai_messages_of_message user));
  List.iter
    (fun role ->
       Alcotest.check_raises
         "ToolResult rejected outside role Tool"
         (Invalid_argument
            "Backend_openai_serialize.openai_messages_of_message: ToolResult requires \
             role tool")
         (fun () ->
            ignore
              (Serialize.openai_messages_of_message
                 { user with
                   role
                 ; content =
                     List.filter
                       (function
                         | ToolResult _ -> true
                         | Text _
                         | Thinking _
                         | ReasoningDetails _
                         | RedactedThinking _
                         | ToolUse _
                         | Image _
                         | Document _
                         | ToolReference _ | Audio _ -> false)
                       user.content
                 })))
    [ Assistant; System ];
  let empty_user =
    Serialize.openai_messages_of_message
      (msg User [ Thinking { signature = None; content = "x" } ])
  in
  check_int "empty user drops message" 0 (List.length empty_user)
;;

(* Wire-level adjacency for a nudged tool turn: the internal shape is
   [assistant(tool_calls); tool(ToolResult); user(Text nudge)] and it must
   serialize without interleaving user text before the tool response. *)
let test_wire_adjacency_nudged_tool_turn () =
  let turn =
    [ msg Assistant [ ToolUse { id = "call-9"; name = "f"; input = `Null } ]
    ; msg
        Tool
        [ ToolResult
            { tool_use_id = "call-9"
            ; content = "ok"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; msg User [ Text "nudge: try a different tool" ]
    ]
  in
  let wire = List.concat_map Serialize.openai_messages_of_message turn in
  let roles = List.map (fun m -> member "role" m |> to_string) wire in
  Alcotest.(check (list string))
    "tool responses stay adjacent to tool_calls"
    [ "assistant"; "tool"; "user" ]
    roles
;;

let test_user_multimodal_preserve_and_visual_first () =
  let content =
    [ Text "caption"
    ; Image { media_type = "image/jpeg"; source = Types.Base64 "jpeg" }
    ]
  in
  let openai = Serialize.openai_messages_of_message (msg User content) |> only "openai" in
  let openai_parts = member "content" openai |> as_list "openai content" in
  check_string
    "openai preserves text first"
    "text"
    (List.nth openai_parts 0 |> member "type" |> to_string);
  let ollama =
    ollama_messages ~supports_image_input:true [ msg User content ] |> only "ollama"
  in
  (* Ollama native /api/chat requires content to be a plain string and places
     base64 image payloads in a separate images array. *)
  check_string "ollama content is string" "caption" (member "content" ollama |> to_string);
  let images = member "images" ollama |> as_list "ollama images" in
  check_int "ollama images count" 1 (List.length images);
  check_string "ollama image payload" "jpeg" (List.nth images 0 |> to_string)
;;

let test_ollama_native_multimodal_variants () =
  (* Image-only user message: content is an empty string, images carries the payload. *)
  let image_only =
    ollama_messages
      ~supports_image_input:true
      [ msg
          User
          [ Image { media_type = "image/png"; source = Types.Base64 "png1" }
          ]
      ]
    |> only "ollama"
  in
  check_string "image-only content empty" "" (member "content" image_only |> to_string);
  let images = member "images" image_only |> as_list "image-only images" in
  check_int "image-only images count" 1 (List.length images);
  check_string "image-only payload" "png1" (List.nth images 0 |> to_string);
  (* Audio is not supported by Ollama native /api/chat and must fail closed
     as a typed Error instead of being silently dropped. *)
  let caps = Capabilities.default_capabilities in
  Alcotest.(check bool)
    "ollama audio input fails closed as typed Error"
    true
    (Result.is_error
       (Serialize.ollama_messages_of_history
          ~modality_priority:caps.modality_priority
          ~supports_image_input:false
          ~supports_document_input:caps.supports_document_input
          [ msg
              User
              [ Audio { media_type = "audio/wav"; source = Types.Base64 "wav1" }
              ]
          ]));
  (* Mixed text + image preserves text in content and the payload in images. *)
  let mixed =
    ollama_messages
      ~supports_image_input:true
      [ msg
          User
          [ Text "describe these"
          ; Image { media_type = "image/png"; source = Types.Base64 "png2" }
          ]
      ]
    |> only "ollama"
  in
  check_string "mixed content" "describe these" (member "content" mixed |> to_string);
  let mixed_images = member "images" mixed |> as_list "mixed images" in
  check_int "mixed images count" 1 (List.length mixed_images);
  check_string "mixed first image" "png2" (List.nth mixed_images 0 |> to_string)
;;

let test_assistant_tool_calls_openai_ollama_and_glm () =
  let assistant =
    msg
      Assistant
      [ ToolUse { id = "call-1"; name = "lookup"; input = `Assoc [ "q", `String "x" ] } ]
  in
  let openai = Serialize.openai_messages_of_message assistant |> only "openai" in
  check_string "assistant role" "assistant" (member "role" openai |> to_string);
  Alcotest.(check bool) "openai content null" true (member "content" openai = `Null);
  let call = member "tool_calls" openai |> as_list "tool_calls" |> only "tool_call" in
  check_string
    "openai arguments string"
    {|{"q":"x"}|}
    (member "function" call |> member "arguments" |> to_string);
  let ollama =
    ollama_messages ~supports_image_input:false [ assistant ] |> only "ollama"
  in
  let ollama_call =
    member "tool_calls" ollama |> as_list "ollama tool_calls" |> only "tool_call"
  in
  check_string
    "ollama arguments raw json"
    "x"
    (member "function" ollama_call |> member "arguments" |> member "q" |> to_string);
  let replay_assistant =
    msg
      Assistant
      [ Thinking { signature = None; content = "because" }
      ; ToolUse { id = "call-2"; name = "lookup"; input = `Assoc [ "q", `String "y" ] }
      ]
  in
  let replay_dialect =
    Reasoning_dialect.of_capabilities
      { Capabilities.openai_compat_chat_extended_capabilities with
        thinking_control_format = Capabilities.Thinking_object
      }
  in
  let replay_null =
    render_single_dialect_message
      ~assistant_tool_content_format:Capability_vocab.Assistant_tool_content_null
      replay_dialect
      replay_assistant
    |> only "replay null"
  in
  Alcotest.(check bool)
    "reasoning replay keeps null content when capability says null"
    true
    (member "content" replay_null = `Null);
  check_string
    "reasoning replay still emits reasoning_content"
    "because"
    (member "reasoning_content" replay_null |> to_string);
  let replay_empty =
    render_single_dialect_message
      ~assistant_tool_content_format:Capability_vocab.Assistant_tool_content_empty_string
      replay_dialect
      replay_assistant
    |> only "replay empty"
  in
  check_string
    "reasoning replay emits empty content when capability says empty string"
    ""
    (member "content" replay_empty |> to_string);
  check_string
    "empty-string capability still emits reasoning_content"
    "because"
    (member "reasoning_content" replay_empty |> to_string);
  let glm_dialect =
    { Reasoning_dialect.default with replay_policy = All_assistant_messages }
  in
  let glm =
    render_single_dialect_message
      ~assistant_tool_content_format:Capability_vocab.Assistant_tool_content_empty_string
      glm_dialect
      (msg
         Assistant
         [ Text "answer"; Thinking { signature = None; content = "because" } ])
    |> only "glm"
  in
  check_string "glm content" "answer" (member "content" glm |> to_string);
  check_string "glm reasoning" "because" (member "reasoning_content" glm |> to_string)
;;

let test_system_and_tool_role_messages () =
  let system =
    Serialize.openai_messages_of_message (msg System [ Text "sys" ]) |> only "system"
  in
  check_string "system role" "system" (member "role" system |> to_string);
  check_string "system content" "sys" (member "content" system |> to_string);
  let tool =
    Serialize.openai_messages_of_message
      (msg
         Tool
         [ ToolResult
             { tool_use_id = "call-2"
             ; content = "ok"
             ; outcome = Tool_succeeded
             ; json = None
             ; content_blocks = None
             }
         ])
    |> only "tool"
  in
  check_string "tool role" "tool" (member "role" tool |> to_string);
  check_string "tool call id" "call-2" (member "tool_call_id" tool |> to_string);
  Alcotest.check_raises
    "Tool role requires ToolResult"
    (Invalid_argument
       "Backend_openai_serialize.openai_messages_of_message: role tool requires one or \
        more ToolResult blocks and no other content")
    (fun () ->
       ignore (Serialize.openai_messages_of_message (msg Tool [ Text "invalid" ])))
;;

let test_kimi_replay_trace_preserves_all_historical_reasoning () =
  let messages =
    [ msg
        Assistant
        [ Thinking { signature = None; content = "k-thought:tool" }
        ; ToolUse { id = "call-k"; name = "lookup"; input = `Assoc [] }
        ]
    ; msg
        Tool
        [ ToolResult
            { tool_use_id = "call-k"
            ; content = "ok"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; msg
        Assistant
        [ Thinking { signature = None; content = "k-thought:plain" }; Text "visible" ]
    ]
  in
  let kimi_dialect = Reasoning_dialect.of_capabilities Capabilities.kimi_capabilities in
  let wire = dialect_messages_of_history kimi_dialect messages in
  check_string
    "tool-turn reasoning preserved"
    "k-thought:tool"
    (List.nth wire 0 |> member "reasoning_content" |> to_string);
  check_string
    "plain-turn reasoning preserved"
    "k-thought:plain"
    (List.nth wire 2 |> member "reasoning_content" |> to_string);
  check_string
    "plain visible content"
    "visible"
    (List.nth wire 2 |> member "content" |> to_string)
;;

let test_tool_choice_and_tool_schema_conversion () =
  check_string
    "auto"
    "\"auto\""
    (Serialize.tool_choice_to_openai_json Auto |> Yojson.Safe.to_string);
  check_string
    "required"
    "\"required\""
    (Serialize.tool_choice_to_openai_json Any |> Yojson.Safe.to_string);
  check_string
    "none"
    "\"none\""
    (Serialize.tool_choice_to_openai_json None_ |> Yojson.Safe.to_string);
  let tool_choice = Serialize.tool_choice_to_openai_json (Tool "lookup") in
  check_string
    "tool choice name"
    "lookup"
    (member "function" tool_choice |> member "name" |> to_string);
  let schema = `Assoc [ "type", `String "object" ] in
  let with_input_schema =
    Serialize.build_openai_tool_json
      (`Assoc
          [ "name", `String "direct"; "description", `String "d"; "input_schema", schema ])
  in
  check_string
    "input_schema passes through"
    "object"
    (member "function" with_input_schema
     |> member "parameters"
     |> member "type"
     |> to_string);
  let provider_shaped =
    Serialize.build_openai_tool_json
      (`Assoc
          [ "name", `String "provider"
          ; "description", `String "d"
          ; "parameters", schema
          ; "strict", `Bool true
          ])
  in
  check_bool
    "provider-shaped strict passes through"
    true
    (member "function" provider_shaped |> member "strict" |> Yojson.Safe.Util.to_bool);
  Alcotest.check_raises
    "legacy parameter list rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: parameters must be a JSON \
        object")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json
            (`Assoc
                [ "name", `String "legacy"
                ; "description", `String "invalid parameter shape"
                ; "parameters", `List [ `Assoc [ "name", `String "city" ] ]
                ])));
  Alcotest.check_raises
    "non-object tool rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: tool must be a JSON object")
    (fun () -> ignore (Serialize.build_openai_tool_json (`String "raw")))
;;

let ignored_blocks : content_block list =
  [ Thinking { signature = None; content = "   " }
  ; RedactedThinking "hidden"
  ; Image { media_type = "image/png"; source = Types.Base64 "img" }
  ; Document { media_type = "application/pdf"; source = Types.Base64 "doc" }
  ; Audio { media_type = "wav"; source = Types.Base64 "aud" }
  ]
;;

let test_serializer_ignored_block_variants () =
  check_int
    "openai tool_calls ignores non-tool blocks"
    0
    (Serialize.tool_calls_to_openai_json ignored_blocks |> List.length);
  let ollama_blocks =
    (* Documents are excluded here because the Ollama native wire has no
       document part and rejects them at admission (agent-core boundary); this case is
       about tool-call blocks, and the rejection has its own coverage in
       [test_ollama_native_multimodal_variants]. *)
    List.filter
      (function
        | ToolResult _ | Document _ -> false
        | Text _
        | Thinking _
        | ReasoningDetails _
        | RedactedThinking _
        | ToolUse _
        | ToolReference _
        | Image _
        | Audio _ -> true)
      ignored_blocks
  in
  let ollama =
    ollama_messages ~supports_image_input:true [ msg Assistant ollama_blocks ]
    |> only "ollama"
  in
  Alcotest.(check bool)
    "ollama has no tool_calls"
    true
    (member "tool_calls" ollama = `Null);
  let assistant =
    Serialize.openai_messages_of_message (msg Assistant ignored_blocks)
    |> only "assistant"
  in
  check_string "assistant content is empty" "" (member "content" assistant |> to_string);
  Alcotest.(check bool)
    "assistant has no tool_calls"
    true
    (member "tool_calls" assistant = `Null);
  let glm_dialect =
    { Reasoning_dialect.default with replay_policy = All_assistant_messages }
  in
  let glm =
    render_single_dialect_message
      glm_dialect
      (msg Assistant [ Thinking { signature = None; content = "   " } ])
  in
  check_int "blank reasoning-only assistant removed" 0 (List.length glm)
;;

(* Two encoders take a [tool_schema] to JSON and only one of them may be put on
   the wire. [Agent_core.Tool.wire_json_of_schema] emits exactly one parameter field;
   [Types.tool_schema_to_json] is the storage encoding and always emits
   "parameters" as a list of parameter objects, plus "input_schema" when the
   schema carries one. Neither of its two shapes is admissible here.

   A caller that reaches for the storage encoder gets a request that dies
   inside [tool_definition_of_json] and surfaces as a provider rejection, which
   reads like a quota or transport refusal. That is how it reached main in
   keeper_capability_probe (masc#28444, fixed the same day it was first run
   against a live provider). *)
let test_wire_encoder_is_the_admissible_one () =
  let authoritative =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "city", `Assoc [ "type", `String "string" ] ]
      ; "required", `List [ `String "city" ]
      ]
  in
  let with_input_schema =
    match
      Types.tool_schema_of_input_schema
        ~name:"lookup"
        ~description:"d"
        ~input_schema:authoritative
        ()
    with
    | Ok schema -> schema
    | Error detail -> Alcotest.fail detail
  in
  let wire = Serialize.build_openai_tool_json (Agent_core.Tool.wire_json_of_schema with_input_schema) in
  check_string
    "authoritative schema reaches the provider verbatim"
    "city"
    (member "function" wire
     |> member "parameters"
     |> member "required"
     |> Yojson.Safe.Util.to_list
     |> List.hd
     |> to_string);
  Alcotest.check_raises
    "storage encoder emits both fields and is rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: input_schema and parameters \
        are mutually exclusive")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json (Types.tool_schema_to_json with_input_schema)
          : Yojson.Safe.t));
  (* The other half of the storage encoder's output: with no authoritative
     schema it emits "parameters" as a list, which the backend rejects for a
     different reason. There is no input for which it is admissible. *)
  let derived =
    Types.tool_schema_of_params
      ~name:"derived"
      ~description:"d"
      ~parameters:
        [ { Types.name = "city"
          ; description = "target"
          ; param_type = Types.String
          ; required = true
          }
        ]
      ()
  in
  let derived_wire = Serialize.build_openai_tool_json (Agent_core.Tool.wire_json_of_schema derived) in
  check_string
    "derived schema is an object"
    "object"
    (member "function" derived_wire |> member "parameters" |> member "type" |> to_string);
  Alcotest.check_raises
    "storage encoder emits a parameter list and is rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: parameters must be a JSON \
        object")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json (Types.tool_schema_to_json derived)
          : Yojson.Safe.t))
;;

let test_parallel_tool_calls_fields () =
  (* SSOT for the parallel-tool-call wire field: emitted only to disable, and
     only when tools are present. *)
  let fields ~disable ~tools =
    Serialize.parallel_tool_calls_fields ~disable_parallel:disable ~tools_present:tools
  in
  check_int
    "disable + tools -> one field"
    1
    (List.length (fields ~disable:true ~tools:true));
  check_int
    "disable + no tools -> empty"
    0
    (List.length (fields ~disable:true ~tools:false));
  check_int "not disabled -> empty" 0 (List.length (fields ~disable:false ~tools:true));
  match fields ~disable:true ~tools:true with
  | [ ("parallel_tool_calls", `Bool false) ] -> ()
  | _ -> Alcotest.fail "expected parallel_tool_calls:false singleton"
;;

let test_tool_schema_rejects_invalid_current_shape () =
  Alcotest.check_raises
    "mistyped name rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: name must be a string")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json
            (`Assoc
                [ "name", `Int 1; "description", `String ""; "input_schema", `Assoc [] ])));
  Alcotest.check_raises
    "competing schema authorities rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: input_schema and parameters \
        are mutually exclusive")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json
            (`Assoc
                [ "name", `String "tool"
                ; "description", `String ""
                ; "input_schema", `Assoc []
                ; "parameters", `Assoc []
                ])))
;;

let test_tool_image_followups_preserve_batch_order () =
  let open Yojson.Safe.Util in
  let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a14sAAAAASUVORK5CYII=" in
  let image = image_block ~media_type:"image/png" ~source:(Base64 png) in
  let result id blocks =
    ToolResult { tool_use_id = id; content = "read " ^ id; outcome = Tool_succeeded
               ; json = None; content_blocks = blocks }
  in
  let messages =
    [ msg User [ Text "Inspect both artifacts" ]
    ; msg Assistant [ ToolUse { id="a"; name="Read"; input=`Assoc [] }
                    ; ToolUse { id="b"; name="Read"; input=`Assoc [] } ]
    ; msg Tool [ result "a" (Some [ Text "first image"; image ]) ]
    ; msg Tool [ result "b" None ] ]
  in
  let dialect = Reasoning_dialect.of_capabilities Capabilities.default_capabilities in
  let wire = dialect_messages_of_history dialect messages in
  check_bool "all tool replies precede image user followup" true
    (List.map (fun item -> item |> member "role" |> to_string) wire
     = [ "user"; "assistant"; "tool"; "tool"; "user" ]);
  let followup = List.nth wire 4 |> member "content" |> to_list in
  check_bool "OpenAI gets image_url bytes" true
    (List.exists (fun item ->
       match item |> member "image_url" with
       | `Assoc fields ->
         List.assoc_opt "url" fields = Some (`String ("data:image/png;base64," ^ png))
       | `Null -> false
       | _ -> Alcotest.fail "image_url must be an object") followup);
  check_string "original result summary" "read a"
    (List.nth wire 2 |> member "content" |> to_string);
  let ollama = ollama_messages ~supports_image_input:true messages in
  check_bool "Ollama tool images introduce no caller-query boundary" true
    (List.map (fun item -> item |> member "role" |> to_string) ollama
     = [ "user"; "assistant"; "tool"; "tool" ]);
  check_bool "Ollama keeps image on the owning result" true
    (List.nth ollama 2 |> member "images" = `List [ `String png ]);
  check_string "Ollama image retains resolved tool name" "Read"
    (List.nth ollama 2 |> member "tool_name" |> to_string);
  check_bool "Ollama retains structured text without duplicating image bytes" true
    (List.nth ollama 2 |> member "content" |> to_string |> Yojson.Safe.from_string
     = `List [ Api_common.content_block_to_json (Text "first image") ]);
  check_bool "Ollama does not attach an image to the next result" true
    (List.nth ollama 3 |> member "images" = `Null);
  let caps = Capabilities.default_capabilities in
  check_bool "unsupported image capability still rejects" true
    (Result.is_error
       (Serialize.ollama_messages_of_history ~modality_priority:caps.modality_priority
          ~supports_image_input:false ~supports_document_input:false messages));
  let native_config supports_image_input =
    Provider_config.make ~kind:Ollama ~model_id:"tool-image-fixture"
      ~base_url:"http://127.0.0.1:11434" ~max_tokens:1024
      ~model_capabilities_override:{ caps with supports_image_input } ()
  in
  (match Backend_ollama.build_request ~config:(native_config false) ~messages () with
   | _ -> Alcotest.fail "production request accepted undeclared image capability"
   | exception Invalid_argument _ -> ());
  let native_request = Backend_ollama.build_request
      ~config:(native_config true) ~messages () |> Yojson.Safe.from_string in
  let native_messages = native_request |> member "messages" |> to_list in
  check_bool "production request carries image on tool without a synthetic user" true
    (List.map (fun item -> item |> member "role" |> to_string) native_messages
       = [ "user"; "assistant"; "tool"; "tool" ]
     && (List.nth native_messages 2 |> member "images" = `List [ `String png ]));
  let with_human = ollama_messages ~supports_image_input:true
      (messages @ [msg User [Text "Now inspect the next artifact"]]) in
  check_bool "a real later human still creates its own query boundary" true
    (List.map (fun item -> item |> member "role" |> to_string) with_human
     = [ "user"; "assistant"; "tool"; "tool"; "user" ]);
  let gemini, _ = Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages in
  let parts = List.concat_map (fun item -> item |> member "parts" |> to_list) gemini in
  let rec check_after_results count = function
    | [] -> Alcotest.fail "Gemini image omitted"
    | part :: _ when part |> member "inlineData" <> `Null ->
      check_int "both function responses precede image" 2 count;
      check_string "Gemini gets inline image bytes" png
        (part |> member "inlineData" |> member "data" |> to_string)
    | part :: rest ->
      check_after_results
        (count + if part |> member "functionResponse" = `Null then 0 else 1) rest
  in
  check_after_results 0 parts;
  check_bool "canonical image-bearing history unchanged" true
    (match (List.nth messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text "first image"; actual ]; _ } ] -> actual = image
     | _ -> false)
;;

let test_ollama_tool_media_occurrence_ownership () =
  let image data = image_block ~media_type:"image/png" ~source:(Base64 data) in
  let result id blocks =
    ToolResult { tool_use_id = id; content = "summary"; outcome = Tool_succeeded
               ; json = None; content_blocks = Some blocks }
  in
  let use name = msg Assistant [ ToolUse { id="reused"; name; input=`Assoc [] } ] in
  let first = result "reused" [image "first"; image "second"] in
  let nested = result "nested" [Text "nested text"; image "third"] in
  let history = [msg User [Text "Inspect"]; use "Read"; msg Tool [first]
               ; use "Screenshot"; msg Tool [result "reused" [nested]]] in
  let wire = ollama_messages ~supports_image_input:true history in
  check_bool "image-only response preserves its summary" true
    (List.nth wire 2 |> member "content" = `String "summary");
  check_bool "images retain source order inside one occurrence" true
    (List.nth wire 2 |> member "images" = `List [`String "first"; `String "second"]);
  check_bool "reused id owns only its current result images" true
    (List.nth wire 4 |> member "images" = `List [`String "third"]);
  check_string "later occurrence resolves its own name" "Screenshot"
    (List.nth wire 4 |> member "tool_name" |> to_string);
  let nested_wire = List.nth wire 4 |> member "content" |> to_string
      |> Yojson.Safe.from_string |> to_list |> List.hd in
  check_bool "nested result retains its text and identity without image duplication" true
    (nested_wire = Api_common.content_block_to_json (result "nested" [Text "nested text"]));
  let invalid_image = image_block ~media_type:"image/png"
      ~source:(Url "https://example.test/image.png") in
  let caps = Capabilities.default_capabilities in
  check_bool "native tool URL image returns typed Error" true
    (Result.is_error
       (Serialize.ollama_messages_of_history
          ~modality_priority:caps.modality_priority
          ~supports_image_input:true
          ~supports_document_input:false
          [msg User [Text "Inspect"]; use "Read"; msg Tool [result "reused" [invalid_image]]]));
  check_bool "orphaned tool media is still rejected" true
    (Result.is_error (Serialize.ollama_messages_of_history
      ~modality_priority:caps.modality_priority ~supports_image_input:true
      ~supports_document_input:false [msg Tool [first]]))
;;

let test_tool_image_degrades_without_declared_capability () =
  let open Yojson.Safe.Util in
  let substring_present haystack needle =
    let needle_length = String.length needle in
    let rec from index =
      if index + needle_length > String.length haystack then false
      else if String.sub haystack index needle_length = needle then true
      else from (index + 1)
    in
    from 0
  in
  let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a14sAAAAASUVORK5CYII=" in
  let image = image_block ~media_type:"image/png" ~source:(Base64 png) in
  let result blocks =
    ToolResult { tool_use_id = "a"; content = "read a"; outcome = Tool_succeeded
               ; json = None; content_blocks = blocks }
  in
  let messages =
    [ msg User [ Text "Inspect the artifact" ]
    ; msg Assistant [ ToolUse { id = "a"; name = "Read"; input = `Assoc [] } ]
    ; msg Tool [ result (Some [ Text "the image"; image ]) ] ]
  in
  let omission =
    "[image omitted: this model does not accept image input (media_type image/png)]"
  in
  let has_image_part item =
    match item |> member "content" with
    | `List parts ->
      List.exists (fun part -> part |> member "image_url" <> `Null) parts
    | _ -> false
  in
  let wire_roles body =
    List.map (fun item -> item |> member "role" |> to_string)
      (body |> member "messages" |> to_list)
  in
  (* The degrader itself: nested tool-result images are rewritten and
     counted; a capable model's history passes through untouched. *)
  let degraded_messages, degraded_count =
    Api_common.degrade_image_messages ~supports_image_input:false messages
  in
  check_int "one image degraded" 1 degraded_count;
  check_bool "placeholder replaces the nested image" true
    (match (List.nth degraded_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; Text text ]; _ } ] ->
       text = omission
     | _ -> false);
  let capable_messages, capable_count =
    Api_common.degrade_image_messages ~supports_image_input:true messages
  in
  check_int "capable model degrades nothing" 0 capable_count;
  check_bool "capable history is untouched" true (capable_messages = messages);
  (* OpenAI production boundary: the wire carries no image_url, names the
     omission, and projects no image followup turn. *)
  let text_only_caps =
    { Capabilities.openai_compat_chat_capabilities with
      supports_image_input = false }
  in
  let openai_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-image-text-only"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:text_only_caps
      ()
  in
  let body =
    Backend_openai_request.build_request ~config:openai_config ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "text-only wire carries no image_url" true
    (not
       (List.exists has_image_part
          (body |> member "messages" |> to_list)));
  check_bool "no image followup turn is projected" true
    (wire_roles body = [ "user"; "assistant"; "tool" ]);
  check_bool "omission is named on the OpenAI wire" true
    (substring_present (Yojson.Safe.to_string body) omission);
  (* Declared capability keeps the native projection on the same boundary. *)
  let image_caps = Capabilities.openai_compat_chat_capabilities in
  let openai_image_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-image-capable"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:image_caps
      ()
  in
  let image_request =
    Backend_openai_request.build_request_artifact ~config:openai_image_config ~messages ()
  in
  let image_body = Backend_openai_request.request_json image_request in
  check_bool "a generated media followup has no single-source row proof" true
    (Option.is_none (Backend_openai_request.request_message_rows image_request));
  check_bool "capable wire still carries image_url" true
    (List.exists has_image_part
       (image_body |> member "messages" |> to_list));
  check_bool "capable wire projects the followup turn" true
    (wire_roles image_body = [ "user"; "assistant"; "tool"; "user" ]);
  (* Gemini production boundary: same gate, inlineData instead of
     image_url. *)
  let gemini_config =
    Provider_config.make
      ~kind:Gemini ~model_id:"tool-image-text-only-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~max_tokens:128
      ~model_capabilities_override:
        { Capabilities.gemini_capabilities with supports_image_input = false }
      ()
  in
  let gemini_body =
    Backend_gemini.build_request ~config:gemini_config ~messages ()
  in
  check_bool "Gemini text-only wire carries no inlineData" true
    (not (substring_present gemini_body "inlineData"));
  check_bool "omission is named on the Gemini wire" true
    (substring_present gemini_body omission);
  check_bool "canonical image-bearing history unchanged" true
    (match (List.nth messages 2).content with
     | [ ToolResult { content_blocks = Some [ _; Image _ ]; _ } ] -> true
     | _ -> false)
;;

let test_tool_document_audio_degrade_without_declared_capability () =
  let open Yojson.Safe.Util in
  let substring_present haystack needle =
    let needle_length = String.length needle in
    let rec from index =
      if index + needle_length > String.length haystack then false
      else if String.sub haystack index needle_length = needle then true
      else from (index + 1)
    in
    from 0
  in
  let document = document_block ~media_type:"application/pdf" ~source:(Base64 "UERG") in
  let audio = audio_block ~media_type:"wav" ~source:(Base64 "QVVE") in
  (* The B-1 residual scenario: an Image and a Document/Audio share one tool
     result, so [with_image_followups] projects all of them onto the media
     follow-up turn — unless the unrepresentable ones are degraded first. *)
  let image = image_block ~media_type:"image/png" ~source:(Base64 "cG5n") in
  let result blocks =
    ToolResult { tool_use_id = "a"; content = "read a"; outcome = Tool_succeeded
               ; json = None; content_blocks = blocks }
  in
  let messages =
    [ msg User [ Text "Inspect the artifact" ]
    ; msg Assistant [ ToolUse { id = "a"; name = "Read"; input = `Assoc [] } ]
    ; msg Tool [ result (Some [ Text "the artifact"; image; document; audio ]) ] ]
  in
  let doc_omission =
    "[document omitted: this model does not accept document input (media_type application/pdf)]"
  in
  let audio_omission =
    "[audio omitted: this model does not accept audio input (media_type wav)]"
  in
  let has_part_field field item =
    match item |> member "content" with
    | `List parts -> List.exists (fun part -> part |> member field <> `Null) parts
    | _ -> false
  in
  let wire_roles body =
    List.map (fun item -> item |> member "role" |> to_string)
      (body |> member "messages" |> to_list)
  in
  (* The degrader itself: nested tool-result audio is rewritten, counted, and
     named on the canonical tool content; a capable model's history passes
     through untouched. *)
  let degraded_messages, degraded_count =
    Api_common.degrade_audio_messages ~supports_audio_input:false messages
  in
  check_int "one audio degraded" 1 degraded_count;
  check_bool "placeholder replaces the nested audio" true
    (match (List.nth degraded_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; _; _; Text text ]; _ } ] ->
       text = audio_omission
     | _ -> false);
  check_bool "canonical tool content names the audio omission" true
    (match (List.nth degraded_messages 2).content with
     | [ ToolResult { content; _ } ] -> content = "read a\n" ^ audio_omission
     | _ -> false);
  let capable_messages, capable_count =
    Api_common.degrade_audio_messages ~supports_audio_input:true messages
  in
  check_int "capable model degrades nothing" 0 capable_count;
  check_bool "capable audio history is untouched" true (capable_messages = messages);
  (* The document degrader gates on the DECLARED capability, not on the wire
     form alone: an unrepresentable wire degrades regardless, and every
     representable wire form still degrades unless the model declares
     [supports_document_input] — the B-1 contract this repair preserves. *)
  let doc_messages, doc_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_unrepresentable
      ~supports_document_input:false messages
  in
  check_int "one document degraded" 1 doc_count;
  check_bool "placeholder replaces the nested document" true
    (match (List.nth doc_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; _; Text text; _ ]; _ } ] ->
       text = doc_omission
     | _ -> false);
  let file_part_messages, file_part_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_input_file_part
      ~supports_document_input:false messages
  in
  check_int "file-part wire degrades without declared capability" 1
    file_part_count;
  check_bool "file-part wire names the document omission" true
    (match (List.nth file_part_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; _; Text text; _ ]; _ } ] ->
       text = doc_omission
     | _ -> false);
  let _, inline_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_inline_data
      ~supports_document_input:false messages
  in
  check_int "inline-data wire degrades without declared capability" 1
    inline_count;
  let declared_messages, declared_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_input_file_part
      ~supports_document_input:true messages
  in
  check_int "declared capability degrades nothing" 0 declared_count;
  check_bool "declared-capability history untouched" true
    (declared_messages = messages);
  (* OpenAI production boundary: a row that declares image but neither
     document nor audio must not receive the tool result's file/input_audio
     parts; both omissions are named instead. *)
  let text_only_caps =
    { Capabilities.openai_compat_chat_capabilities with
      supports_document_input = false; supports_audio_input = false }
  in
  let openai_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-doc-audio-text-only"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:text_only_caps
      ()
  in
  let body =
    Backend_openai_request.build_request ~config:openai_config ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "text-only wire carries no file part" true
    (not (List.exists (has_part_field "file") (body |> member "messages" |> to_list)));
  check_bool "text-only wire carries no input_audio" true
    (not (List.exists (has_part_field "input_audio")
            (body |> member "messages" |> to_list)));
  check_bool "document omission is named on the OpenAI wire" true
    (substring_present (Yojson.Safe.to_string body) doc_omission);
  check_bool "audio omission is named on the OpenAI wire" true
    (substring_present (Yojson.Safe.to_string body) audio_omission);
  check_bool "media turn projects the image only, omissions named in tool content" true
    (wire_roles body = [ "user"; "assistant"; "tool"; "user" ]);
  (* Declared capability keeps both native parts on the same boundary. *)
  let media_caps =
    { Capabilities.openai_compat_chat_capabilities with
      supports_document_input = true; supports_audio_input = true }
  in
  let openai_media_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-doc-audio-capable"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:media_caps
      ()
  in
  let media_body =
    Backend_openai_request.build_request ~config:openai_media_config
      ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "capable wire still carries the document" true
    (match wire_roles media_body with
     | [ _; _; _; "user" ] -> true
     | _ -> false);
  check_bool "capable wire's media turn still carries the file part" true
    (List.exists (has_part_field "file") (media_body |> member "messages" |> to_list));
  check_bool "capable wire's media turn still carries input_audio" true
    (List.exists (has_part_field "input_audio")
       (media_body |> member "messages" |> to_list));
  (* Gemini production boundary: when capabilities are absent, both document
     and audio must degrade with named omissions. *)
  let gemini_config =
    Provider_config.make
      ~kind:Gemini ~model_id:"tool-doc-audio-text-only-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~max_tokens:128
      ~model_capabilities_override:
        { Capabilities.gemini_capabilities with
          supports_image_input = false
        ; supports_audio_input = false
        ; supports_document_input = false }
      ()
  in
  let gemini_body =
    Backend_gemini.build_request ~config:gemini_config ~messages ()
  in
  check_bool "Gemini wire carries no inlineData for document/audio" true
    (not (substring_present gemini_body "inlineData"));
  check_bool "document omission is named on the Gemini wire" true
    (substring_present gemini_body doc_omission);
  check_bool "audio omission is named on the Gemini wire" true
    (substring_present gemini_body audio_omission);
  (* When Gemini declares document capability, native inlineData is preserved. *)
  let gemini_doc_config =
    Provider_config.make
      ~kind:Gemini ~model_id:"tool-doc-capable-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~max_tokens:128
      ~model_capabilities_override:
        { Capabilities.gemini_capabilities with
          supports_image_input = true
        ; supports_audio_input = false
        ; supports_document_input = true }
      ()
  in
  let gemini_doc_body =
    Backend_gemini.build_request ~config:gemini_doc_config ~messages ()
  in
  check_bool "capable Gemini wire preserves document inlineData" true
    (substring_present gemini_doc_body "inlineData");
  check_bool "document omission is not named on capable Gemini wire" true
    (not (substring_present gemini_doc_body doc_omission));
  check_bool "canonical document+audio history unchanged" true
    (match (List.nth messages 2).content with
     | [ ToolResult { content_blocks = Some [ _; Image _; Document _; Audio _ ]; _ } ] ->
       true
     | _ -> false)
;;

let test_openai_tool_reference_falls_back_to_result_text () =
  let message =
    msg
      Tool
      [ ToolResult
          { tool_use_id = "load-1"
          ; content = "now callable:\n- masc_board_list"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks = Some [ ToolReference { tool_name = "masc_board_list" } ]
          }
      ]
  in
  match Serialize.openai_messages_of_message message with
  | [ json ] ->
    check_string
      "existing result text remains"
      "now callable:\n- masc_board_list"
      (Yojson.Safe.Util.(json |> member "content" |> to_string))
  | _ -> Alcotest.fail "expected one OpenAI tool message"
;;

let test_openai_responses_mixed_reference_image_falls_back_to_text () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"mixed-reference-model"
      ~base_url:""
      ~max_tokens:128
      ()
  in
  let message =
    msg
      Tool
      [ ToolResult
          { tool_use_id = "load-1"
          ; content = "now callable:\n- masc_board_list"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks =
              Some
                [ ToolReference { tool_name = "masc_board_list" }
                ; Image { media_type = "image/png"; source = Base64 "aGVsbG8=" }
                ]
          }
      ]
  in
  let body = Backend_openai_responses.build_request ~config ~messages:[ message ] () in
  let output =
    Yojson.Safe.from_string body
    |> Yojson.Safe.Util.member "input"
    |> Yojson.Safe.Util.index 0
    |> Yojson.Safe.Util.member "output"
  in
  Alcotest.(check string)
    "mixed reference and image keep the canonical text"
    "now callable:\n- masc_board_list"
    (Yojson.Safe.Util.to_string output)
;;

let suites =
  [ ( "serialize"
    , [ Alcotest.test_case "tool reference falls back to result text" `Quick
            test_openai_tool_reference_falls_back_to_result_text
      ; Alcotest.test_case "mixed reference and image falls back to result text" `Quick
            test_openai_responses_mixed_reference_image_falls_back_to_text
      ; Alcotest.test_case "tool PNG followups keep parallel batch order" `Quick
            test_tool_image_followups_preserve_batch_order
      ; Alcotest.test_case "Ollama tool media retains occurrence ownership" `Quick
            test_ollama_tool_media_occurrence_ownership
      ; Alcotest.test_case "tool images degrade without declared capability" `Quick
            test_tool_image_degrades_without_declared_capability
      ; Alcotest.test_case
            "tool document+audio degrade without declared capability"
            `Quick
            test_tool_document_audio_degrade_without_declared_capability
      ; Alcotest.test_case
            "content parts cover modalities"
            `Quick
            test_content_parts_cover_modalities
      ; Alcotest.test_case
            "content parts carry url and file_id reference carriers"
            `Quick
            test_content_parts_reference_carriers
      ; Alcotest.test_case
            "openai user text/tool/empty"
            `Quick
            test_openai_user_messages_reject_tool_result_and_drop_empty
      ; Alcotest.test_case "user text projection" `Quick test_user_text_projection
      ; Alcotest.test_case
            "non-base64 media source fail-closed"
            `Quick
            test_non_base64_media_source_fails_closed
      ; Alcotest.test_case
            "wire adjacency: nudged tool turn"
            `Quick
            test_wire_adjacency_nudged_tool_turn
      ; Alcotest.test_case
            "multimodal ordering policies"
            `Quick
            test_user_multimodal_preserve_and_visual_first
      ; Alcotest.test_case
            "ollama native multimodal variants"
            `Quick
            test_ollama_native_multimodal_variants
      ; Alcotest.test_case
            "assistant tool calls provider variants"
            `Quick
            test_assistant_tool_calls_openai_ollama_and_glm
      ; Alcotest.test_case
            "system and tool roles"
            `Quick
            test_system_and_tool_role_messages
      ; Alcotest.test_case
            "Kimi replay preserves historical reasoning"
            `Quick
            test_kimi_replay_trace_preserves_all_historical_reasoning
      ; Alcotest.test_case
            "tool choice and schema conversion"
            `Quick
            test_tool_choice_and_tool_schema_conversion
      ; Alcotest.test_case
            "wire encoder is the admissible one"
            `Quick
            test_wire_encoder_is_the_admissible_one
      ; Alcotest.test_case
            "ignored block variants"
            `Quick
            test_serializer_ignored_block_variants
      ; Alcotest.test_case
            "tool schema rejects invalid current shape"
            `Quick
            test_tool_schema_rejects_invalid_current_shape
      ; Alcotest.test_case
            "parallel_tool_calls fields SSOT"
            `Quick
            test_parallel_tool_calls_fields
      ] )
  ]
