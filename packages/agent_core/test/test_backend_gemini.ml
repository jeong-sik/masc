open Alcotest
open Llm_provider

(* ── Helpers ────────────────────────────────────────── *)

let gemini_config
      ?(model_id = "gemini-3.7-flash")
      ?enable_thinking
      ?reasoning_effort
      ?(tools = [])
      ?(response_format = Types.Off)
      ?(system = "")
      ()
  =
  ignore tools;
  Provider_config.make
    ~kind:Gemini
    ~model_id
    ~base_url:"https://generativelanguage.googleapis.com/v1beta"
    ~api_key:"test-key"
    ~request_path:""
    ~max_tokens:4096
    ~temperature:0.7
    ?enable_thinking
    ?reasoning_effort
    ~response_format
    ?system_prompt:(if system = "" then None else Some system)
    ()
;;

let parse_body str = Yojson.Safe.from_string str
let member k json = Yojson.Safe.Util.member k json
let to_string json = Yojson.Safe.Util.to_string json
let to_int json = Yojson.Safe.Util.to_int json
let to_list json = Yojson.Safe.Util.to_list json
let to_bool json = Yojson.Safe.Util.to_bool json

let parse_gemini_chunk data =
  match Gemini_wire.parse_gemini_sse_chunk data with
  | Gemini_wire.Gemini_chunk chunk -> Some chunk
  | Gemini_wire.Gemini_provider_error _ -> None
  | Gemini_wire.Gemini_unsupported_part _ -> None
  | Gemini_wire.Gemini_unsupported_response _ -> None
  | Gemini_wire.Gemini_parse_failed _ -> None
;;

let gemini_events state chunk =
  match Streaming.gemini_chunk_to_events state chunk with
  | Ok events -> events
  | Error { reason } -> fail ("unexpected Gemini stream decode failure: " ^ reason)
;;

let content_has_reasoning =
  List.exists (function
    | Types.Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
    | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
;;

let stamp_reasoning_history config messages =
  let source =
    match Reasoning_dialect.reasoning_source_for_provider_config config with
    | Ok source -> source
    | Error detail -> fail ("invalid Gemini reasoning source fixture: " ^ detail)
  in
  List.map
    (fun (message : Types.message) ->
       match message.role, content_has_reasoning message.content with
       | Assistant, true ->
         let metadata =
           match Types.Reasoning_source.add source message.metadata with
           | Ok metadata -> metadata
           | Error detail -> fail ("invalid Gemini reasoning fixture metadata: " ^ detail)
         in
         { message with metadata }
       | (Assistant | System | User | Tool), false | (System | User | Tool), true ->
         message)
    messages
;;

(* ── build_request tests ────────────────────────────── *)

let test_basic_request () =
  let config = gemini_config () in
  let messages = [ Types.user_msg "Hello" ] in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let contents = json |> member "contents" |> to_list in
  check int "one content" 1 (List.length contents);
  let first = List.hd contents in
  check string "role" "user" (first |> member "role" |> to_string);
  let parts = first |> member "parts" |> to_list in
  check int "one part" 1 (List.length parts);
  check string "text" "Hello" (List.hd parts |> member "text" |> to_string);
  (* generationConfig *)
  let gen = json |> member "generationConfig" in
  check int "maxOutputTokens" 4096 (gen |> member "maxOutputTokens" |> to_int);
  check
    (float 0.01)
    "temperature"
    0.7
    (gen |> member "temperature" |> Yojson.Safe.Util.to_float)
;;

let test_explicit_supported_seed () =
  let capabilities = { Capabilities.gemini_capabilities with supports_seed = true } in
  let config =
    Provider_config.make
      ~kind:Gemini
      ~model_id:"seed-capable-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~model_capabilities_override:capabilities
      ~seed:42
      ()
  in
  let body = Backend_gemini.build_request ~config ~messages:[ Types.user_msg "Hi" ] () in
  let seed = parse_body body |> member "generationConfig" |> member "seed" |> to_int in
  check int "explicit seed" 42 seed
;;

let test_omitted_seed_stays_omitted () =
  let capabilities = { Capabilities.gemini_capabilities with supports_seed = true } in
  let config =
    Provider_config.make
      ~kind:Gemini
      ~model_id:"seed-capable-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~model_capabilities_override:capabilities
      ()
  in
  let body = Backend_gemini.build_request ~config ~messages:[ Types.user_msg "Hi" ] () in
  let seed = parse_body body |> member "generationConfig" |> member "seed" in
  check bool "seed omitted" true (seed = `Null)
;;

let test_unsupported_explicit_seed_is_rejected () =
  let config =
    Provider_config.make
      ~kind:Gemini
      ~model_id:"seed-unsupported-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~model_capabilities_override:Capabilities.gemini_capabilities
      ~seed:42
      ()
  in
  match Backend_gemini.build_request ~config ~messages:[ Types.user_msg "Hi" ] () with
  | _ -> fail "expected unsupported seed rejection"
  | exception Invalid_argument message ->
    check
      string
      "rejection"
      "Backend_gemini.build_request: model \"seed-unsupported-gemini\" does not support \
       seed"
      message
;;

let test_system_instruction () =
  let config = gemini_config ~system:"You are helpful." () in
  let messages = [ Types.user_msg "Hi" ] in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let si = json |> member "systemInstruction" in
  check bool "has systemInstruction" true (si <> `Null);
  let parts = si |> member "parts" |> to_list in
  check bool "non-empty parts" true (List.length parts > 0);
  check
    string
    "system text"
    "You are helpful."
    (List.hd parts |> member "text" |> to_string)
;;

let test_system_from_messages () =
  let config = gemini_config () in
  let messages = [ Types.system_msg "Be concise."; Types.user_msg "Hello" ] in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  (* System message should be in systemInstruction, not in contents *)
  let si = json |> member "systemInstruction" in
  check bool "has systemInstruction" true (si <> `Null);
  let contents = json |> member "contents" |> to_list in
  (* Only the user message should be in contents *)
  check int "one content (no system)" 1 (List.length contents)
;;

let test_thinking_disabled_has_no_representation () =
  let config = gemini_config ~enable_thinking:false () in
  let messages = [ Types.user_msg "Keep it short." ] in
  match Backend_gemini.build_request ~config ~messages () with
  | _ -> fail "expected a thinkingLevel rejection"
  | exception Invalid_argument message ->
    check
      string
      "rejection"
      "Backend_gemini.build_request: enable_thinking=false has no exact Gemini \
       thinkingLevel representation"
      message
;;

let test_gemini3_uses_thinking_level () =
  let config =
    gemini_config
      ~model_id:"gemini-3.5-flash"
      ~enable_thinking:true
      ~reasoning_effort:Reasoning_effort.Low
      ()
  in
  let body =
    Backend_gemini.build_request ~config ~messages:[ Types.user_msg "Think." ] ()
  in
  let tc = parse_body body |> member "generationConfig" |> member "thinkingConfig" in
  check string "thinkingLevel" "low" (tc |> member "thinkingLevel" |> to_string);
  check bool "includeThoughts true" true (tc |> member "includeThoughts" |> to_bool)
;;

let test_native_effort_requires_reasoning_support () =
  List.iter (fun supports_reasoning ->
    let rows = Printf.sprintf {|[[models]]
model_id = "native-effort-fixture"
supports_reasoning = %b
accepted_reasoning_efforts = ["high"]
|} supports_reasoning in
    let capabilities = match Result.map Model_catalog.model_entries
        (Model_catalog.of_toml_string ~source:"catalog rows" rows) with
      | Ok [ entry ] -> Capabilities.apply_catalog_entry entry
      | Ok _ -> fail "expected one capability declaration"
      | Error detail -> fail detail in
    let config = Provider_config.make
      ~kind:Gemini ~model_id:"native-effort-fixture"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~api_key:"test-key" ~request_path:""
      ~model_capabilities_override:capabilities
      ~reasoning_effort:Reasoning_effort.High () in
    let messages = [ Types.user_msg "Think." ] in
    if supports_reasoning then (
      let body = Backend_gemini.build_request ~config ~messages () |> parse_body in
      check string "native vocabulary survives without an OpenAI thinking format"
        "high" (body |> member "generationConfig" |> member "thinkingConfig"
                |> member "thinkingLevel" |> to_string))
    else (
      (match Provider_config.validate_reasoning_effort_request_typed config with
       | Error (Provider_config.Undeclared_reasoning_effort_capability
           { provider_kind = Gemini; effort = Reasoning_effort.High; _ }) -> ()
       | Error _ -> fail "unexpected rejection for disabled reasoning"
       | Ok () -> fail "disabled model gained reasoning effort authority");
      match Backend_gemini.build_request ~config ~messages () with
      | _ -> fail "disabled native model emitted a thinking request"
      | exception Invalid_argument _ -> ()))
    [ true; false ]
;;

let test_gemini3_disable_is_rejected () =
  let config =
    gemini_config ~model_id:"gemini-3-flash-preview" ~enable_thinking:false ()
  in
  match Backend_gemini.build_request ~config ~messages:[ Types.user_msg "Hi." ] () with
  | _ -> fail "expected exact-representation rejection"
  | exception Invalid_argument message ->
    check
      string
      "rejection"
      "Backend_gemini.build_request: enable_thinking=false has no exact Gemini \
       thinkingLevel representation"
      message
;;

let test_tools () =
  let config = gemini_config () in
  let messages = [ Types.user_msg "What's the weather?" ] in
  let tools =
    [ `Assoc
        [ "name", `String "get_weather"
        ; "description", `String "Get weather for a city"
        ; ( "input_schema"
          , `Assoc
              [ "type", `String "object"
              ; "properties", `Assoc [ "city", `Assoc [ "type", `String "string" ] ]
              ] )
        ]
    ]
  in
  let body = Backend_gemini.build_request ~config ~messages ~tools () in
  let json = parse_body body in
  let tools_arr = json |> member "tools" |> to_list in
  check int "one tool group" 1 (List.length tools_arr);
  let func_decls = List.hd tools_arr |> member "functionDeclarations" |> to_list in
  check int "one declaration" 1 (List.length func_decls);
  check string "tool name" "get_weather" (List.hd func_decls |> member "name" |> to_string)
;;

let test_tool_schema_goes_to_parameters_json_schema () =
  (* Gemini's [parameters] field rejects JSON Schema keywords such as
     additionalProperties and exclusiveMinimum (400 "Unknown name").
     The tool schema must travel unchanged in [parametersJsonSchema]. *)
  let schema =
    `Assoc
      [ "type", `String "object"
      ; "additionalProperties", `Bool false
      ; ( "properties"
        , `Assoc [ "n", `Assoc [ "type", `String "integer"; "exclusiveMinimum", `Int 0 ] ] )
      ; "required", `List [ `String "n" ]
      ]
  in
  let tools =
    [ `Assoc
        [ "name", `String "probe"; "description", `String "probe"; "input_schema", schema ]
    ]
  in
  let body =
    Backend_gemini.build_request
      ~config:(gemini_config ())
      ~messages:[ Types.user_msg "probe" ]
      ~tools
      ()
  in
  let decl =
    parse_body body
    |> member "tools"
    |> to_list
    |> List.hd
    |> member "functionDeclarations"
    |> to_list
    |> List.hd
  in
  check
    string
    "schema unchanged"
    (Yojson.Safe.to_string schema)
    (decl |> member "parametersJsonSchema" |> Yojson.Safe.to_string);
  check bool "no parameters field" true ((decl |> member "parameters") = `Null)
;;

let test_disable_parallel_tool_use_dropped () =
  (* The Gemini API has no parallel-disable; the request must omit it entirely
     even when the caller sets disable_parallel_tool_use. *)
  let config = { (gemini_config ()) with disable_parallel_tool_use = true } in
  let messages = [ Types.user_msg "What's the weather?" ] in
  let tools =
    [ `Assoc
        [ "name", `String "get_weather"
        ; "description", `String "Get weather"
        ; "input_schema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let body = Backend_gemini.build_request ~config ~messages ~tools () in
  let contains needle =
    let nl = String.length needle
    and hl = String.length body in
    let rec go i = i + nl <= hl && (String.sub body i nl = needle || go (i + 1)) in
    nl = 0 || go 0
  in
  check bool "no parallel_tool_calls on the wire" false (contains "parallel_tool_calls");
  check bool "no disable_parallel on the wire" false (contains "disable_parallel");
  let json = parse_body body in
  check int "tools still present" 1 (json |> member "tools" |> to_list |> List.length)
;;

let test_tool_result () =
  let config = gemini_config () in
  let messages =
    [ Types.user_msg "What's the weather?"
    ; { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content =
          [ ToolUse
              { id = "call_123"
              ; name = "get_weather"
              ; input = `Assoc [ "city", `String "Seoul" ]
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  role = Tool
      ; content =
          [ ToolResult
              { tool_use_id = "call_123"
              ; content = "Sunny, 25C"
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = None
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let contents = json |> member "contents" |> to_list in
  check int "three contents" 3 (List.length contents);
  (* Third content should have functionResponse *)
  let third = List.nth contents 2 in
  let parts = third |> member "parts" |> to_list in
  let fr = List.hd parts |> member "functionResponse" in
  check bool "has functionResponse" true (fr <> `Null);
  check string "function response id" "call_123" (fr |> member "id" |> to_string);
  (* Name should be resolved from tool_use_id to tool name *)
  check string "function name" "get_weather" (fr |> member "name" |> to_string);
  let assistant = List.nth contents 1 in
  let function_call =
    assistant |> member "parts" |> to_list |> List.hd |> member "functionCall"
  in
  check string "function call id" "call_123" (function_call |> member "id" |> to_string)
;;

let media_result_messages () =
  let message role content : Types.message =
    { origin = Types.Conversation; role; content; name = None;
      tool_call_id = None; metadata = [] }
  in
  let failed = Types.Tool_failed
    { failure_kind = Types.Reported_tool_error; error_class = Some Types.Deterministic } in
  [ Types.user_msg "read the attachments"
  ; message Types.Assistant
      [ Types.ToolUse { id = "media-call"; name = "read_media"; input = `Assoc [] } ]
  ; message Types.Tool
      [ Types.ToolResult
          { tool_use_id = "media-call"; content = "outer summary"; outcome = failed;
            json = Some (`Assoc ["outer", `Int 17; "original_ref", `Assoc ["$ref", `String "attachment-0"]]);
            content_blocks = Some
              [ Types.Text "outer caption"
              ; Types.Image {media_type = "image/png"; source = Types.Base64 "SU1H"}
              ; Types.ToolResult
                  { tool_use_id = "nested-call"; content = "nested summary";
                    outcome = failed; json = Some (`Assoc ["nested", `Bool true; "original_ref", `Assoc ["$ref", `String "attachment-1"]]);
                    content_blocks = Some
                      [ Types.Document {media_type = "application/pdf"; source = Types.Base64 "UERG"}
                      ; Types.Audio {media_type = "audio/wav"; source = Types.Base64 "QVVE"} ] }
              ] }
      ]
  ]
;;

let test_function_response_retains_nested_media () =
  let messages = media_result_messages () in
  let contents = Backend_gemini.build_request ~config:(gemini_config ()) ~messages ()
    |> parse_body |> member "contents" |> to_list in
  check int "no synthetic user followup" 3 (List.length contents);
  let response = List.nth contents 2 |> member "parts" |> to_list |> List.hd
    |> member "functionResponse" in
  check string "original call id" "media-call" (response |> member "id" |> to_string);
  check string "resolved call name" "read_media" (response |> member "name" |> to_string);
  let payload = response |> member "response" in
  check string "summary retained" "outer summary" (payload |> member "result" |> to_string);
  check bool "failure retained" true (payload |> member "is_error" |> to_bool);
  check int "structured JSON retained" 17 (payload |> member "data" |> member "outer" |> to_int);
  check string "original JSON reference remains unchanged" "attachment-0"
    (payload |> member "data" |> member "original_ref" |> member "$ref" |> to_string);
  let blocks = payload |> member "content_blocks" |> to_list in
  let nested = List.nth blocks 2 in
  check string "nested identity" "nested-call" (nested |> member "tool_use_id" |> to_string);
  check string "nested summary" "nested summary" (nested |> member "result" |> to_string);
  check bool "nested failure" true (nested |> member "is_error" |> to_bool);
  check bool "nested JSON" true (nested |> member "data" |> member "nested" |> to_bool);
  let nested_blocks = nested |> member "content_blocks" |> to_list in
  let sources = List.map (fun block -> block |> member "source")
    (List.nth blocks 1 :: nested_blocks) in
  let media = response |> member "parts" |> to_list in
  check int "every native attachment retained once" 3 (List.length media);
  List.iter2 (fun (source, part) (mime, bytes) ->
    let inline = part |> member "inlineData" in
    check string "exact MIME" mime (inline |> member "mimeType" |> to_string);
    check string "exact bytes" bytes (inline |> member "data" |> to_string);
    let name = inline |> member "displayName" |> to_string in
    check bool "generated name cannot capture an existing JSON reference" false
      (List.mem name ["attachment-0"; "attachment-1"]);
    check bool "response has an exact single-key reference" true
      (source = `Assoc ["$ref", `String name]))
    (List.combine sources media)
    ["image/png", "SU1H"; "application/pdf", "UERG"; "audio/wav", "QVVE"]
;;

let test_undeclared_function_response_retains_result () =
  let caps = { Capabilities.gemini_capabilities with
    supports_image_input = true; supports_audio_input = true;
    supports_document_input = true; supports_function_response_parts = false } in
  let config = Provider_config.make ~kind:Gemini ~model_id:"custom-gemini"
    ~base_url:"http://127.0.0.1:0" ~model_capabilities_override:caps () in
  let contents = Backend_gemini.build_request ~config ~messages:(media_result_messages ()) ()
    |> parse_body |> member "contents" |> to_list in
  check int "image followup stays inside the tool response query" 3 (List.length contents);
  let response_parts = List.nth contents 2 |> member "parts" |> to_list in
  let response = List.hd response_parts |> member "functionResponse" in
  check bool "undeclared native parts absent" true (response |> member "parts" = `Null);
  check string "original call id" "media-call" (response |> member "id" |> to_string);
  check string "resolved name" "read_media" (response |> member "name" |> to_string);
  let payload = response |> member "response" in
  check bool "outer failure retained" true (payload |> member "is_error" |> to_bool);
  check int "outer JSON retained" 17 (payload |> member "data" |> member "outer" |> to_int);
  let nested = payload |> member "content_blocks" |> to_list |> fun blocks -> List.nth blocks 2 in
  check string "nested identity retained" "nested-call" (nested |> member "tool_use_id" |> to_string);
  check bool "nested failure retained" true (nested |> member "is_error" |> to_bool);
  check bool "nested JSON retained" true (nested |> member "data" |> member "nested" |> to_bool);
  let notes = nested |> member "content_blocks" |> to_list
    |> List.map (fun block -> block |> member "text" |> to_string) in
  check bool "both unsupported attachments explicitly omitted" true
    (List.for_all (fun text -> String.length text > 0) notes && List.length notes = 2);
  let images = List.filter (fun part -> part |> member "inlineData" <> `Null) response_parts in
  check int "only the image is in the followup" 1 (List.length images);
  check string "image bytes" "SU1H"
    (List.hd images |> member "inlineData" |> member "data" |> to_string)
;;

let test_tool_result_missing_correlation_fails_closed () =
  let messages =
    [ ({ origin = Llm_provider.Types.Conversation;  role = Types.Tool
       ; content =
           [ Types.ToolResult
               { tool_use_id = "missing-call"
               ; content = "result"
               ; outcome = Tool_succeeded
               ; json = None
               ; content_blocks = None
               }
           ]
       ; name = None
       ; tool_call_id = None
       ; metadata = []
       }
       : Types.message)
    ]
  in
  match Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages with
  | _ -> fail "expected missing Gemini tool correlation to fail closed"
  | exception Invalid_argument message ->
    check
      string
      "missing correlation"
      "Backend_gemini.contents_of_messages: ToolResult identity \"missing-call\" has no \
       matching ToolUse in the active assistant batch"
      message
;;

let test_conflicting_tool_identity_fails_closed () =
  let message : Types.message =
    { origin = Llm_provider.Types.Conversation;  role = Assistant
    ; content =
        [ ToolUse { id = "call-1"; name = "lookup"; input = `Assoc [] }
        ; ToolUse { id = "call-1"; name = "write"; input = `Assoc [] }
        ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  match Backend_gemini.contents_of_messages ~supports_function_response_parts:false [ message ] with
  | _ -> fail "expected conflicting Gemini tool identity to fail closed"
  | exception Invalid_argument message ->
    check
      string
      "conflicting identity"
      "Backend_gemini.contents_of_messages: conflicting ToolUse identity \"call-1\" \
       names \"lookup\" and \"write\" in one assistant batch"
      message
;;

let test_dangling_tool_use_is_not_synthetically_closed () =
  let config = gemini_config () in
  let messages =
    [ Types.user_msg "question"
    ; { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content = [ ToolUse { id = "call_1"; name = "lookup"; input = `Null } ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; Types.user_msg "continue"
    ]
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let contents = json |> member "contents" |> to_list in
  check int "input turns preserved" 3 (List.length contents);
  let roles = List.map (fun content -> content |> member "role" |> to_string) contents in
  check (list string) "roles" [ "user"; "model"; "user" ] roles;
  let followup = List.nth contents 2 in
  let followup_parts = followup |> member "parts" |> to_list in
  check
    bool
    "no synthetic function response"
    true
    (List.for_all (fun part -> part |> member "functionResponse" = `Null) followup_parts);
  check
    string
    "follow-up text remains exact"
    "continue"
    (List.hd followup_parts |> member "text" |> to_string)
;;

let test_json_mode () =
  let config = gemini_config ~response_format:Types.JsonMode () in
  let messages = [ Types.user_msg "Return JSON." ] in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let gen = json |> member "generationConfig" in
  check
    string
    "responseFormat.text.mimeType"
    "APPLICATION_JSON"
    (gen |> member "responseFormat" |> member "text" |> member "mimeType" |> to_string)
;;

let test_output_schema () =
  let schema =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "answer", `Assoc [ "type", `String "string" ] ]
      ; "required", `List [ `String "answer" ]
      ]
  in
  let config = gemini_config ~response_format:(Types.JsonSchema (Types.Raw_schema schema)) () in
  let messages = [ Types.user_msg "Return structured JSON." ] in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let gen = json |> member "generationConfig" in
  check
    string
    "responseFormat.text.mimeType"
    "APPLICATION_JSON"
    (gen |> member "responseFormat" |> member "text" |> member "mimeType" |> to_string);
  check bool "responseFormat.text.schema copied" true
    (gen |> member "responseFormat" |> member "text" |> member "schema" = schema);
  check bool "generation config has no separate schema or MIME fields" true
    ((gen |> member "responseJsonSchema") = `Null
     && (gen |> member "responseSchema") = `Null
     && (gen |> member "responseMimeType") = `Null)
;;

let test_role_mapping () =
  let config = gemini_config () in
  let messages =
    [ Types.user_msg "Hi"; Types.assistant_msg "Hello"; Types.user_msg "How are you?" ]
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let contents = json |> member "contents" |> to_list in
  check int "three contents" 3 (List.length contents);
  check string "first role" "user" (List.nth contents 0 |> member "role" |> to_string);
  check string "second role" "model" (List.nth contents 1 |> member "role" |> to_string);
  check string "third role" "user" (List.nth contents 2 |> member "role" |> to_string)
;;

(* ── parse_response tests ───────────────────────────── *)

let test_parse_text_response () =
  let json =
    Yojson.Safe.from_string
      {|{
    "candidates": [{
      "content": {
        "parts": [{"text": "Hello, world!"}],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "usageMetadata": {
      "promptTokenCount": 10,
      "candidatesTokenCount": 5
    },
    "modelVersion": "gemini-3.7-flash"
  }|}
  in
  let resp = Backend_gemini.parse_response json in
  check string "model" "gemini-3.7-flash" resp.model;
  (match resp.stop_reason with
   | Types.EndTurn -> ()
   | _ -> fail "expected EndTurn");
  check int "one content block" 1 (List.length resp.content);
  (match List.hd resp.content with
   | Types.Text s -> check string "text" "Hello, world!" s
   | _ -> fail "expected Text");
  match resp.usage with
  | Some u ->
    check int "input tokens" 10 u.input_tokens;
    check int "output tokens" 5 u.output_tokens
  | None -> fail "expected usage"
;;

(* The documented identity is prompt + tool-use prompt + thoughts + response
   candidates. A response that used a built-in tool reports
   [toolUsePromptTokenCount] outside [promptTokenCount]; leaving that term out
   would record a disagreement on a correct response. *)
let test_parse_total_token_fold_includes_tool_use_prompt () =
  let response ~tool_use_prompt ~total =
    Printf.sprintf
      {|{"candidates":[{"content":{"parts":[{"text":"done"}],"role":"model"},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"thoughtsTokenCount":30,"toolUsePromptTokenCount":%d,"totalTokenCount":%d},"modelVersion":"gemini-3.7-flash"}|}
      tool_use_prompt total
  in
  let parsed ~tool_use_prompt ~total =
    Backend_gemini.parse_response
      (Yojson.Safe.from_string (response ~tool_use_prompt ~total))
  in
  let mismatch resp =
    Option.bind resp.Types.telemetry (fun t -> t.Types.total_token_mismatch)
  in
  check bool "a tool-use prompt response agrees" true
    (mismatch (parsed ~tool_use_prompt:7 ~total:52) = None);
  check bool "a real disagreement is still reported" true
    (mismatch (parsed ~tool_use_prompt:7 ~total:53) = Some (52, 53));
  (* toolUsePromptTokenCount folds into input_tokens and is exposed on telemetry;
     total_token_mismatch still never re-sums usage when totalTokenCount disagrees. *)
  let disagreed = parsed ~tool_use_prompt:7 ~total:53 in
  check (option int) "telemetry tool_use_prompt_tokens" (Some 7)
    (Option.bind disagreed.Types.telemetry (fun t -> t.Types.tool_use_prompt_tokens));
  match disagreed.Types.usage with
  | Some u ->
    check int "input tokens folds toolUsePromptTokenCount" 17 u.input_tokens;
    check int "output tokens folds thoughtsTokenCount" 35 u.output_tokens
  | None -> fail "expected usage"
;;

let test_parse_thinking_response () =
  let json =
    Yojson.Safe.from_string
      {|{
    "candidates": [{
      "content": {
        "parts": [
          {"thought": true, "text": "Let me think..."},
          {"text": "The answer is 42."}
        ],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "usageMetadata": {"promptTokenCount": 5, "candidatesTokenCount": 20}
  }|}
  in
  let resp = Backend_gemini.parse_response json in
  check int "two content blocks" 2 (List.length resp.content);
  (match List.hd resp.content with
   | Types.Thinking { content; _ } -> check string "thinking" "Let me think..." content
   | _ -> fail "expected Thinking");
  match List.nth resp.content 1 with
  | Types.Text s -> check string "text" "The answer is 42." s
  | _ -> fail "expected Text"
;;

let test_parse_function_call () =
  let json =
    Yojson.Safe.from_string
      {|{
    "candidates": [{
      "content": {
        "parts": [{
          "functionCall": {
            "name": "get_weather",
            "args": {"city": "Tokyo"}
          }
        }],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "usageMetadata": {"promptTokenCount": 15, "candidatesTokenCount": 8}
  }|}
  in
  let resp = Backend_gemini.parse_response json in
  check int "one content block" 1 (List.length resp.content);
  (match List.hd resp.content with
   | Types.ToolUse { id; name; input } ->
     check bool "allocated id" true (String.starts_with ~prefix:"call_agent_core_" id);
     check string "name" "get_weather" name;
     check
       string
       "city arg"
       "Tokyo"
       (Yojson.Safe.Util.member "city" input |> Yojson.Safe.Util.to_string)
   | _ -> fail "expected ToolUse");
  match resp.stop_reason with
  | Types.StopToolUse -> ()
  | _ -> fail "expected StopToolUse"
;;

let test_parse_function_call_preserves_native_id () =
  let json =
    Yojson.Safe.from_string
      {|{"candidates":[{"content":{"parts":[{"functionCall":{"id":"gemini-call-1","name":"lookup","args":{}}}]},"finishReason":"STOP"}]}|}
  in
  match (Backend_gemini.parse_response json).content with
  | [ Types.ToolUse { id; name = "lookup"; _ } ] ->
    check string "native Gemini function call id" "gemini-call-1" id
  | _ -> fail "expected one Gemini ToolUse"
;;

let function_call_with_thought_signature_json () =
  Yojson.Safe.from_string
    {|{
    "candidates": [{
      "content": {
        "parts": [{
          "functionCall": {
            "name": "search",
            "args": {"q": "test"}
          },
          "thoughtSignature": "sig-gemini-123"
        }],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "usageMetadata": {"promptTokenCount": 15, "candidatesTokenCount": 8},
    "modelVersion": "gemini-3.7-flash"
  }|}
;;

let test_parse_function_call_preserves_thought_signature () =
  let resp =
    Backend_gemini.parse_response (function_call_with_thought_signature_json ())
  in
  check int "two content blocks" 2 (List.length resp.content);
  (match resp.content with
   | [ Types.RedactedThinking raw; Types.ToolUse { id; name; input } ] ->
     check string "name" "search" name;
     check string "query arg" "test" (input |> member "q" |> to_string);
     let carrier = Yojson.Safe.from_string raw in
     check string "carrier provider" "gemini" (carrier |> member "provider" |> to_string);
     check
       string
       "carrier kind"
       "gemini_thought_signature"
       (carrier |> member "kind" |> to_string);
     check string "carrier tool_use_id" id (carrier |> member "tool_use_id" |> to_string);
     check
       string
       "carrier thoughtSignature"
       "sig-gemini-123"
       (carrier |> member "thoughtSignature" |> to_string)
   | _ -> fail "expected RedactedThinking carrier followed by ToolUse");
  match resp.stop_reason with
  | Types.StopToolUse -> ()
  | _ -> fail "expected StopToolUse"
;;

let textual_parts_with_thought_signatures_json () =
  Yojson.Safe.from_string
    {|{
    "candidates": [{
      "content": {
        "parts": [
          {"text": "visible", "thoughtSignature": "sig-text-123"},
          {"thought": true, "text": "plan", "thoughtSignature": "sig-thought-456"}
        ],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "modelVersion": "gemini-3.1-pro-preview"
  }|}
;;

let check_part_signature_carrier ~target ~signature raw =
  let carrier =
    match Provider_replay.decode raw with
    | Provider_replay.Replay { retention = Provider_replay.Exact_next_block; payload } ->
      payload
    | Provider_replay.Not_replay | Provider_replay.Malformed_replay _ ->
      fail "expected an exact-next-block provider replay envelope"
  in
  check string "carrier provider" "gemini" (carrier |> member "provider" |> to_string);
  check
    string
    "carrier kind"
    "gemini_part_thought_signature"
    (carrier |> member "kind" |> to_string);
  check string "carrier target" target (carrier |> member "target" |> to_string);
  check
    string
    "carrier thoughtSignature"
    signature
    (carrier |> member "thoughtSignature" |> to_string)
;;

let test_textual_part_thought_signatures_roundtrip () =
  let config = gemini_config () in
  let parsed =
    Backend_gemini.parse_response (textual_parts_with_thought_signatures_json ())
  in
  (match parsed.content with
   | [ Types.RedactedThinking text_carrier
     ; Types.Text "visible"
     ; Types.RedactedThinking thought_carrier
     ; Types.Thinking { content = "plan"; signature = None }
     ] ->
     check_part_signature_carrier ~target:"text" ~signature:"sig-text-123" text_carrier;
     check_part_signature_carrier
       ~target:"thought"
       ~signature:"sig-thought-456"
       thought_carrier
   | _ -> fail "expected exact carriers adjacent to text and thought parts");
  let messages =
    [ Types.user_msg "Continue."
    ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content = parsed.content
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
    |> stamp_reasoning_history config
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let contents = parse_body body |> member "contents" |> to_list in
  let parts = List.nth contents 1 |> member "parts" |> to_list in
  match parts with
  | [ text_part; thought_part ] ->
    check string "text" "visible" (text_part |> member "text" |> to_string);
    check
      string
      "text thoughtSignature"
      "sig-text-123"
      (text_part |> member "thoughtSignature" |> to_string);
    check bool "thought marker" true (thought_part |> member "thought" |> to_bool);
    check string "thought text" "plan" (thought_part |> member "text" |> to_string);
    check
      string
      "thought thoughtSignature"
      "sig-thought-456"
      (thought_part |> member "thoughtSignature" |> to_string)
  | _ -> fail "expected two replayed Gemini parts"
;;

let test_textual_part_signature_broken_adjacency_fails_closed () =
  let carrier =
    Backend_gemini.gemini_part_thought_signature_payload
      ~target:Backend_gemini.Gemini_text_part
      ~thought_signature:"sig-text-broken"
  in
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content =
          [ Types.RedactedThinking carrier
          ; Types.Thinking { content = "wrong target"; signature = None }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  check_raises
    "broken carrier adjacency"
    (Backend_gemini.Gemini_api_error
       "Gemini thoughtSignature carrier targets text but its adjacent content block is \
        thought")
    (fun () -> ignore (Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages))
;;

(* A stranded carrier (the target Text gone, the carrier last) can no longer
   be replayed on any part, so the serializer drops just the carrier and the
   request dispatches without it, instead of refusing the request or raising
   it to the runtime. Shape from a Gemini Keeper's history, 2026-11-25. *)
let test_stranded_carrier_dispatches_without_signature () =
  let carrier =
    Backend_gemini.gemini_part_thought_signature_payload
      ~target:Backend_gemini.Gemini_text_part
      ~thought_signature:"sig-text-stranded"
  in
  let messages =
    [ Types.user_msg "question"
    ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content = [ Types.Text "reply"; Types.RedactedThinking carrier ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; Types.user_msg "next"
    ]
  in
  let config = gemini_config () in
  (* Stamped as this model's own reasoning, as a stored response is, so the
     reasoning projection replays the carrier instead of dropping it. *)
  let messages = stamp_reasoning_history config messages in
  (match Backend_gemini.build_request_artifact_result ~config ~messages () with
   | Ok _ -> ()
   | Error reason -> fail ("a stranded carrier must drop, not refuse: " ^ reason));
  (match Complete_common.serialize_http_request ~stream:false ~config ~messages ~tools:[] with
   | Ok _ -> ()
   | Error _ -> fail "the serializer must dispatch a stranded carrier");
  let body = Backend_gemini.build_request ~config ~messages () in
  let contents = parse_body body |> member "contents" |> to_list in
  (match List.nth contents 1 |> member "parts" |> to_list with
   | [ part ] ->
     check string "surviving text carries no signature"
       "reply"
       (part |> member "text" |> to_string);
     check bool "no thoughtSignature on the unsigned part"
       true ((part |> member "thoughtSignature") = `Null)
   | _ -> fail "expected one unsigned Gemini part")
;;

(* A part carrier whose adjacent block is not a signable part at all (here a
   tool call, whose own carrier kind is keyed separately) is dropped the same
   way; the adjacent block itself is emitted normally. *)
let test_part_carrier_before_tool_use_dispatches () =
  let carrier =
    Backend_gemini.gemini_part_thought_signature_payload
      ~target:Backend_gemini.Gemini_text_part
      ~thought_signature:"sig-text-before-tool"
  in
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content =
          [ Types.RedactedThinking carrier
          ; Types.ToolUse { id = "call-1"; name = "lookup"; input = `Assoc [] }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let contents, _ =
    Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages
  in
  match contents with
  | [ content ] ->
    (match content |> member "parts" |> to_list with
     | [ part ] ->
       let call = part |> member "functionCall" in
       check string "tool call survives the dropped carrier"
         "lookup"
         (call |> member "name" |> to_string);
       check bool "no part signature on the tool call"
         true ((part |> member "thoughtSignature") = `Null)
     | _ -> fail "expected one Gemini function-call part")
  | _ -> fail "expected one Gemini content"
;;

let message_with_blocks role content : Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
;;

let test_gemini_tool_reference_falls_back_to_result_text () =
  let messages =
    [ message_with_blocks
        Assistant
        [ ToolUse { id = "load-1"; name = "keeper_tool_search"; input = `Assoc [] } ]
    ; message_with_blocks
        Tool
        [ ToolResult
            { tool_use_id = "load-1"
            ; content = "now callable:\n- masc_board_list"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = Some [ ToolReference { tool_name = "masc_board_list" } ]
            }
        ]
    ]
  in
  let contents, _ = Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages in
  match List.nth contents 1 |> member "parts" |> to_list with
  | [ part ] ->
    let response = part |> member "functionResponse" |> member "response" in
    check string
      "existing result text remains"
      "now callable:\n- masc_board_list"
      (response |> member "result" |> to_string);
    check bool "no reference carrier on Gemini" true (response |> member "content_blocks" = `Null)
  | _ -> fail "expected one Gemini function response"
;;

let test_textual_part_signature_non_assistant_fails_closed () =
  let carrier =
    Backend_gemini.gemini_part_thought_signature_payload
      ~target:Backend_gemini.Gemini_text_part
      ~thought_signature:"sig-user-injection"
  in
  let messages = [ message_with_blocks User [ RedactedThinking carrier; Text "user" ] ] in
  check_raises
    "model signature on user role"
    (Backend_gemini.Gemini_api_error
       "Gemini thoughtSignature carrier is only valid on an assistant/model message")
    (fun () -> ignore (Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages))
;;

let test_other_provider_replay_is_not_a_gemini_signature () =
  let carrier =
    Provider_replay.encode_exact_next_block
      ~payload:
        (`Assoc
            [ "provider", `String "another-provider"
            ; "kind", `String "opaque-state"
            ; "value", `String "opaque"
            ])
  in
  let contents, _ =
    Backend_gemini.contents_of_messages ~supports_function_response_parts:false
      [ message_with_blocks Assistant [ RedactedThinking carrier; Text "visible" ] ]
  in
  match contents with
  | [ content ] ->
    (match content |> member "parts" |> to_list with
     | [ part ] ->
       check string "target survives" "visible" (part |> member "text" |> to_string);
       check
         bool
         "foreign signature omitted"
         true
         (part |> member "thoughtSignature" = `Null)
     | _ -> fail "expected one visible Gemini part")
  | _ -> fail "expected one assistant content"
;;

let check_gemini_replay_payload_rejected label payload =
  let carrier = Provider_replay.encode_exact_next_block ~payload in
  check_raises
    label
    (Backend_gemini.Gemini_api_error
       "Malformed Gemini thoughtSignature carrier in conversation history")
    (fun () ->
       ignore
         (Backend_gemini.contents_of_messages ~supports_function_response_parts:false
            [ message_with_blocks Assistant [ RedactedThinking carrier; Text "visible" ] ]))
;;

let canonical_gemini_replay_payload_fields () =
  let carrier =
    Backend_gemini.gemini_part_thought_signature_payload
      ~target:Backend_gemini.Gemini_text_part
      ~thought_signature:"sig-a"
  in
  match Provider_replay.decode carrier with
  | Provider_replay.Replay
      { retention = Provider_replay.Exact_next_block; payload = `Assoc fields } -> fields
  | Provider_replay.Not_replay | Provider_replay.Malformed_replay _
  | Provider_replay.Replay
      { payload = `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null
      ; _
      } -> fail "canonical Gemini replay encoder did not produce an object payload"
;;

let test_duplicate_gemini_replay_payload_fields_fail_closed () =
  let fields = canonical_gemini_replay_payload_fields () in
  [ "provider", `String "another-provider"
  ; "kind", `String "opaque-state"
  ; "target", `String "thought"
  ; "thoughtSignature", `String "sig-b"
  ]
  |> List.iter (fun (field, conflicting_value) ->
    check_gemini_replay_payload_rejected
      ("duplicate " ^ field)
      (`Assoc (fields @ [ field, conflicting_value ])))
;;

let test_unexpected_gemini_replay_payload_field_fails_closed () =
  let fields = canonical_gemini_replay_payload_fields () in
  check_gemini_replay_payload_rejected
    "unexpected Gemini replay field"
    (`Assoc (fields @ [ "unexpected", `Bool true ]))
;;

let test_malformed_provider_replay_fails_closed () =
  let carrier =
    Backend_gemini.gemini_part_thought_signature_payload
      ~target:Backend_gemini.Gemini_text_part
      ~thought_signature:"sig-truncated"
  in
  let carrier = String.sub carrier 0 (String.length carrier - 1) in
  (match Provider_replay.decode carrier with
   | Provider_replay.Malformed_replay Provider_replay.Invalid_json -> ()
   | Provider_replay.Not_replay
   | Provider_replay.Replay _
   | Provider_replay.Malformed_replay _ ->
     fail "expected truncated AGENT_CORE replay envelope to remain recognizably malformed");
  check_raises
    "malformed replay carrier"
    (Backend_gemini.Gemini_api_error
       "Malformed Gemini thoughtSignature carrier in conversation history")
    (fun () ->
       ignore
         (Backend_gemini.contents_of_messages ~supports_function_response_parts:false
            [ message_with_blocks Assistant [ RedactedThinking carrier; Text "visible" ] ]))
;;

let test_blank_part_thought_signature_fails_closed () =
  let response =
    Yojson.Safe.from_string
      {|{"candidates":[{"content":{"parts":[{"text":"visible","thoughtSignature":" "}]},"finishReason":"STOP"}]}|}
  in
  check_raises
    "blank response signature"
    (Backend_gemini.Unread_part
       (Malformed_part "gemini.candidates[0].content.parts[0].thoughtSignature:blank"))
    (fun () -> ignore (Backend_gemini.parse_response response))
;;

let test_signed_inline_image_roundtrip () =
  let config = gemini_config () in
  let response =
    Yojson.Safe.from_string
      {|{"candidates":[{"content":{"role":"model","parts":[{"inlineData":{"mimeType":"image/png","data":"iVBORw0KGgo="},"thoughtSignature":"sig-image"}]},"finishReason":"STOP"}]}|}
  in
  let parsed = Backend_gemini.parse_response response in
  (match parsed.content with
   | [ RedactedThinking carrier
     ; Image { media_type = "image/png"; source = Base64 "iVBORw0KGgo=" }
     ] -> check_part_signature_carrier ~target:"image" ~signature:"sig-image" carrier
   | _ -> fail "expected signed inline image response pair");
  let messages =
    [ Types.user_msg "Continue editing."; message_with_blocks Assistant parsed.content ]
    |> stamp_reasoning_history config
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let parts =
    parse_body body
    |> member "contents"
    |> to_list
    |> fun contents -> List.nth contents 1 |> member "parts" |> to_list
  in
  match parts with
  | [ part ] ->
    check
      string
      "image signature"
      "sig-image"
      (part |> member "thoughtSignature" |> to_string);
    check
      string
      "image MIME"
      "image/png"
      (part |> member "inlineData" |> member "mimeType" |> to_string)
  | _ -> fail "expected one replayed image part"
;;

let test_thought_signature_roundtrip_request () =
  let parsed =
    Backend_gemini.parse_response (function_call_with_thought_signature_json ())
  in
  let tool_use_id =
    match parsed.content with
    | [ Types.RedactedThinking _; Types.ToolUse { id; _ } ] -> id
    | _ -> fail "expected parsed signed ToolUse"
  in
  let config = gemini_config () in
  let messages =
    [ Types.user_msg "Use the search tool."
    ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content = parsed.content
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  role = Tool
      ; content =
          [ ToolResult
              { tool_use_id
              ; content = "found"
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = None
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
    |> stamp_reasoning_history config
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let contents = json |> member "contents" |> to_list in
  check int "three contents" 3 (List.length contents);
  let assistant_content = List.nth contents 1 in
  let function_part =
    assistant_content
    |> member "parts"
    |> to_list
    |> function
    | [ part ] -> part
    | _ -> fail "expected one assistant functionCall part"
  in
  check
    string
    "request thoughtSignature"
    "sig-gemini-123"
    (function_part |> member "thoughtSignature" |> to_string);
  let fc = function_part |> member "functionCall" in
  check string "function name" "search" (fc |> member "name" |> to_string);
  check string "function arg" "test" (fc |> member "args" |> member "q" |> to_string);
  let tool_response_content = List.nth contents 2 in
  let fr =
    tool_response_content
    |> member "parts"
    |> to_list
    |> List.hd
    |> member "functionResponse"
  in
  check string "response function name" "search" (fr |> member "name" |> to_string)
;;

let test_parse_usage () =
  let json =
    Yojson.Safe.from_string
      {|{
    "candidates": [{
      "content": {"parts": [{"text": "hi"}], "role": "model"},
      "finishReason": "STOP"
    }],
    "usageMetadata": {
      "promptTokenCount": 100,
      "candidatesTokenCount": 50,
      "cachedContentTokenCount": 30
    }
  }|}
  in
  let resp = Backend_gemini.parse_response json in
  match resp.usage with
  | Some u ->
    check int "input" 100 u.input_tokens;
    check int "output" 50 u.output_tokens;
    check int "cache read" 30 u.cache_read_input_tokens
  | None -> fail "expected usage"
;;

let test_parse_usage_with_thoughts_token_count () =
  let json =
    Yojson.Safe.from_string
      {|{
    "modelVersion": "gemini-3.8-flash",
    "candidates": [{
      "content": {"parts": [{"text": "answer"}], "role": "model"},
      "finishReason": "STOP"
    }],
    "usageMetadata": {
      "promptTokenCount": 100,
      "candidatesTokenCount": 40,
      "thoughtsTokenCount": 260,
      "cachedContentTokenCount": 80
    }
  }|}
  in
  let resp = Backend_gemini.parse_response json in
  (match resp.usage with
   | Some u ->
     check int "input" 100 u.input_tokens;
     check int "inclusive output (candidates + thoughts)" 300 u.output_tokens;
     check int "cache read" 80 u.cache_read_input_tokens
   | None -> fail "expected usage");
  (match resp.telemetry with
   | Some tel ->
     check (option int) "reasoning_tokens populated" (Some 260) tel.reasoning_tokens
   | None -> fail "expected telemetry");
  check (option int) "reported cache read" (Some 80)
    (Types.reported_cache_read_input_tokens resp);
  (* A negative component invalidates only its direction. *)
  let neg_json =
    Yojson.Safe.from_string
      {|{
    "modelVersion": "gemini-3.8-flash",
    "candidates": [{
      "content": {"parts": [{"text": "answer"}], "role": "model"},
      "finishReason": "STOP"
    }],
    "usageMetadata": {
      "promptTokenCount": 100,
      "candidatesTokenCount": 40,
      "thoughtsTokenCount": -5
    }
  }|}
  in
  let neg_resp = Backend_gemini.parse_response neg_json in
  let tokens = Types.reported_tokens neg_resp in
  check bool "no fabricated output total" true (Option.is_none neg_resp.usage);
  check (option int) "input retained" (Some 100) tokens.reported_input_tokens;
  check (option int) "negative thoughts invalidate output" None tokens.reported_output_tokens;
  match neg_resp.telemetry with
  | Some tel -> check (option int) "negative thoughts stays None" None tel.reasoning_tokens
  | None -> fail "expected telemetry"
;;

let test_parse_stop_reasons () =
  let test_reason finish expected =
    let json =
      Yojson.Safe.from_string
        (Printf.sprintf
           {|{
      "candidates": [{
        "content": {"parts": [{"text": "x"}], "role": "model"},
        "finishReason": "%s"
      }]
    }|}
           finish)
    in
    let resp = Backend_gemini.parse_response json in
    check
      bool
      (Printf.sprintf "stop_reason for %s" finish)
      true
      (resp.stop_reason = expected)
  in
  test_reason "STOP" Types.EndTurn;
  test_reason "MAX_TOKENS" Types.MaxTokens;
  test_reason "SAFETY" Types.Refusal
;;

let test_parse_error () =
  let json =
    Yojson.Safe.from_string
      {|{
    "error": {
      "code": 400,
      "message": "Invalid API key",
      "status": "INVALID_ARGUMENT"
    }
  }|}
  in
  match Backend_gemini.parse_response json with
  | exception Backend_gemini.Gemini_api_error msg ->
    check bool "error contains message" true (String.length msg > 0)
  | _ -> fail "expected Gemini_api_error"
;;

(* ── contents_of_messages tests ─────────────────────── *)

let test_contents_system_extraction () =
  let messages = [ Types.system_msg "Be brief."; Types.user_msg "Hi" ] in
  let contents, sys_instr = Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages in
  check int "one content" 1 (List.length contents);
  check bool "has system" true (Option.is_some sys_instr)
;;

let test_contents_role_mapping () =
  let messages = [ Types.user_msg "A"; Types.assistant_msg "B"; Types.user_msg "C" ] in
  let contents, sys_instr = Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages in
  check int "three contents" 3 (List.length contents);
  check bool "no system" true (Option.is_none sys_instr);
  check string "first role" "user" (List.nth contents 0 |> member "role" |> to_string);
  check string "second role" "model" (List.nth contents 1 |> member "role" |> to_string)
;;

let test_contents_multimodal () =
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = User
      ; content =
          [ Text "Describe this image:"
          ; Image
              { media_type = "image/png"
              ; source = Types.Base64 "base64data"
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let contents, _ = Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages in
  check int "one content" 1 (List.length contents);
  let parts = List.hd contents |> member "parts" |> to_list in
  check int "two parts" 2 (List.length parts);
  let img_part = List.nth parts 1 in
  let inline = img_part |> member "inlineData" in
  check string "mimeType" "image/png" (inline |> member "mimeType" |> to_string)
;;

(* ── Streaming tests ────────────────────────────────── *)

let test_gemini_stream_text () =
  let data =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"text": "Hello "}],
        "role": "model"
      }
    }]
  }|}
  in
  match parse_gemini_chunk data with
  | Some chunk ->
    check int "one part" 1 (List.length chunk.gem_parts);
    let state = Streaming.create_openai_stream_state () in
    let events, _tel = gemini_events state chunk in
    check bool "has events" true (List.length events > 0)
  | None -> fail "expected Some chunk"
;;

let test_gemini_stream_thinking () =
  let data =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"thought": true, "text": "reasoning..."}],
        "role": "model"
      }
    }]
  }|}
  in
  match parse_gemini_chunk data with
  | Some chunk ->
    let state = Streaming.create_openai_stream_state () in
    let events, _tel = gemini_events state chunk in
    let has_thinking =
      List.exists
        (function
          | Types.ContentBlockStart { content_type = "thinking"; _ } -> true
          | _ -> false)
        events
    in
    check bool "has thinking block start" true has_thinking
  | None -> fail "expected Some chunk"
;;

let test_gemini_stream_function_call () =
  let data =
    {|{
    "candidates": [{
      "content": {
        "parts": [{
          "functionCall": {"id": "gemini-stream-call-1", "name": "search", "args": {"q": "test"}}
        }],
        "role": "model"
      }
    }]
  }|}
  in
  match parse_gemini_chunk data with
  | Some chunk ->
    let state = Streaming.create_openai_stream_state () in
    let events, _tel = gemini_events state chunk in
    (match events with
     | [ Types.ContentBlockStart { content_type = "tool_use"; tool_id = Some id; _ }
       ; Types.ContentBlockDelta _
       ] -> check string "native stream id" "gemini-stream-call-1" id
     | _ -> fail "expected identified tool start and arguments")
  | None -> fail "expected Some chunk"
;;

let test_gemini_stream_repeated_idless_calls_stay_distinct () =
  let chunk =
    match
      parse_gemini_chunk
        {|{"candidates":[{"content":{"parts":[{"functionCall":{"name":"lookup","args":{"q":"same"}}}]}}]}|}
    with
    | Some chunk -> chunk
    | None -> fail "expected id-less Gemini chunk"
  in
  let state = Streaming.create_openai_stream_state () in
  let start_id () =
    match fst (gemini_events state chunk) with
    | ContentBlockStart { content_type = "tool_use"; tool_id = Some id; _ } :: _ -> id
    | _ -> fail "expected identified Gemini tool start"
  in
  let first = start_id () in
  let second = start_id () in
  check bool "complete id-less occurrences stay distinct" true (first <> second)
;;

let test_gemini_stream_finish () =
  let data =
    {|{
    "candidates": [{
      "content": {"parts": [{"text": "done"}], "role": "model"},
      "finishReason": "STOP"
    }],
    "usageMetadata": {"promptTokenCount": 10, "candidatesTokenCount": 3}
  }|}
  in
  match parse_gemini_chunk data with
  | Some chunk ->
    let state = Streaming.create_openai_stream_state () in
    let events, _tel = gemini_events state chunk in
    let has_delta =
      List.exists
        (function
          | Types.MessageDelta { stop_reason = Some Types.EndTurn; _ } -> true
          | _ -> false)
        events
    in
    check bool "has EndTurn delta" true has_delta
  | None -> fail "expected Some chunk"
;;

let test_gemini_capabilities_named () =
  let caps = Capabilities.gemini_capabilities in
  check bool "tools" true caps.supports_tools;
  check bool "audio" true caps.supports_audio_input;
  check bool "video" true caps.supports_video_input;
  check bool "prompt caching" true caps.supports_prompt_caching;
  check bool "explicit cachedContent wire" true
    (caps.prompt_cache_wire = Capabilities.Gemini_explicit_cached_content);
  match caps.max_context_tokens with
  | Some n -> check int "1M context" 1_000_000 n
  | None -> fail "expected max_context_tokens"
;;

let test_explicit_cached_content_request_omits_prefix_fields () =
  let config =
    { (gemini_config ~system:"Large static system prompt." ()) with
      tool_choice = Some Types.Auto
    ; explicit_context_cache_ttl_s = Some 600
    }
  in
  let tools =
    [ `Assoc
        [ "name", `String "lookup"
        ; "description", `String "Look up documentation"
        ; "input_schema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let messages = [ Types.user_msg "Hello" ] in
  let prefix =
    Backend_gemini.extract_cacheable_prefix ~config ~messages ~tools () |> Result.get_ok
  in
  check bool "prefix extracts systemInstruction" true
    (Option.is_some prefix.system_instruction);
  check bool "prefix extracts tools" true (Option.is_some prefix.tools_json);
  check bool "prefix extracts toolConfig" true (Option.is_some prefix.tool_config_json);
  let body =
    Backend_gemini.build_request
      ~cached_content:"cachedContents/cache-xyz"
      ~config
      ~messages
      ~tools
      ()
  in
  let json = parse_body body in
  check string "cachedContent set" "cachedContents/cache-xyz"
    (json |> member "cachedContent" |> to_string);
  check bool "systemInstruction omitted" true (json |> member "systemInstruction" = `Null);
  check bool "tools omitted" true (json |> member "tools" = `Null);
  check bool "toolConfig omitted" true (json |> member "toolConfig" = `Null);
  check int "contents preserved" 1 (json |> member "contents" |> to_list |> List.length);
  (* Prefix key isolates static api_key / x-goog-api-key, Vertex project/region,
     credential_scope, custom headers, and model_id, while remaining STABLE across
     rotating OAuth Bearer tokens on Refreshable_credential / Vertex endpoints. *)
  let other_key_cfg = { config with api_key = Secret.of_string "other-key" } in
  let other_model_cfg = { config with model_id = "gemini-3.8-flash" } in
  let k1 = Gemini_context_cache.prefix_key ~config ~prefix () in
  let k2 = Gemini_context_cache.prefix_key ~config:other_key_cfg ~prefix () in
  let k3 = Gemini_context_cache.prefix_key ~config:other_model_cfg ~prefix () in
  check bool "different api_key produces distinct prefix key" true (not (String.equal k1 k2));
  check bool "different model_id produces distinct prefix key" true (not (String.equal k1 k3));
  let hk1 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "x-goog-api-key", "fixture-static-key-a" ]
      ~config
      ~prefix
      ()
  in
  let hk2 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "x-goog-api-key", "fixture-static-key-b" ]
      ~config:other_key_cfg
      ~prefix
      ()
  in
  check bool "distinct static x-goog-api-key headers produce distinct prefix keys" true
    (not (String.equal hk1 hk2));
  (* Non-Vertex Static_credential Bearer tokens must stay strictly isolated per tenant,
     both when api_key is empty (caller-supplied auth_headers) and when static api_key is set. *)
  let static_empty_non_vertex =
    { config with
      api_key = Secret.empty
    ; credential_source = Provider_config.Static_credential
    }
  in
  let sb1 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-static-tenant-a" ]
      ~config:static_empty_non_vertex
      ~prefix
      ()
  in
  let sb2 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-static-tenant-b" ]
      ~config:static_empty_non_vertex
      ~prefix
      ()
  in
  check bool "distinct non-Vertex static Bearer headers (empty api_key) stay distinct" true
    (not (String.equal sb1 sb2));
  let static_bearer_a =
    { config with
      auth_scheme = Provider_config.Bearer_token
    ; api_key = Secret.of_string "fixture-static-bearer-a"
    ; credential_source = Provider_config.Static_credential
    }
  in
  let static_bearer_b =
    { static_bearer_a with api_key = Secret.of_string "fixture-static-bearer-b" }
  in
  let sbk1 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-static-bearer-a" ]
      ~config:static_bearer_a
      ~prefix
      ()
  in
  let sbk2 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-static-bearer-b" ]
      ~config:static_bearer_b
      ~prefix
      ()
  in
  check bool "distinct non-Vertex static Bearer api_keys stay distinct" true
    (not (String.equal sbk1 sbk2));
  let vertex_regional =
    "https://us-central1-aiplatform.googleapis.com/v1/projects/my-proj/locations/us-central1/publishers/google"
  in
  let vertex_other_project =
    "https://us-central1-aiplatform.googleapis.com/v1/projects/other-proj/locations/us-central1/publishers/google"
  in
  let refreshable_cfg =
    { config with
      base_url = vertex_regional
    ; api_key = Secret.empty
    ; auth_scheme = Provider_config.Bearer_token
    ; credential_source =
        Provider_config.Refreshable_credential
          (fun () -> Ok (Secret.of_string "fixture-rotated"))
    }
  in
  let rk1 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-token-hour-1" ]
      ~config:refreshable_cfg
      ~prefix
      ()
  in
  let rk2 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-token-hour-2" ]
      ~config:refreshable_cfg
      ~prefix
      ()
  in
  check string "rotating OAuth Bearer tokens preserve identical prefix key" rk1 rk2;
  let rk_other_proj =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-token-hour-1" ]
      ~config:{ refreshable_cfg with base_url = vertex_other_project }
      ~prefix
      ()
  in
  check bool "distinct Vertex project base_url produces distinct prefix key" true
    (not (String.equal rk1 rk_other_proj));
  let proj_cfg =
    { refreshable_cfg with headers = [ "x-goog-user-project", "proj-b" ] }
  in
  let rk3 =
    Gemini_context_cache.prefix_key
      ~auth_headers:[ "Authorization", "Bearer fixture-token-hour-1" ]
      ~config:proj_cfg
      ~prefix
      ()
  in
  check bool "distinct custom headers produce distinct prefix keys" true
    (not (String.equal rk1 rk3));
  let traced_cfg_1 =
    { config with
      headers =
        [ "x-goog-user-project", "proj-a"
        ; "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
        ; "tracestate", "vendor=span1"
        ; "baggage", "turn=1"
        ]
    }
  in
  let traced_cfg_2 =
    { config with
      headers =
        [ "x-goog-user-project", "proj-a"
        ; "traceparent", "00-99999999999999999999999999999999-1111111111111111-01"
        ; "tracestate", "vendor=span2"
        ; "baggage", "turn=2"
        ]
    }
  in
  let tk1 = Gemini_context_cache.prefix_key ~config:traced_cfg_1 ~prefix () in
  let tk2 = Gemini_context_cache.prefix_key ~config:traced_cfg_2 ~prefix () in
  check string "distinct per-call trace headers produce identical prefix keys" tk1 tk2;
  (* Vertex Gemini endpoint and model resource formatting *)
  check string "vertex regional cachedContents URL"
    "https://us-central1-aiplatform.googleapis.com/v1/projects/my-proj/locations/us-central1/cachedContents"
    (Gemini_context_cache.cached_contents_url ~base_url:vertex_regional);
  let vertex_global =
    "https://aiplatform.googleapis.com/v1/projects/my-proj/locations/global/publishers/google"
  in
  check string "vertex global cachedContents URL"
    "https://aiplatform.googleapis.com/v1/projects/my-proj/locations/global/cachedContents"
    (Gemini_context_cache.cached_contents_url ~base_url:vertex_global);
  let vertex_body =
    Gemini_context_cache.build_create_body
      ~base_url:vertex_regional
      ~model_id:"gemini-2.5-flash"
      ~ttl_s:300
      ~prefix
      ()
    |> parse_body
  in
  check string "vertex create body uses full publisher model path"
    "projects/my-proj/locations/us-central1/publishers/google/models/gemini-2.5-flash"
    (vertex_body |> member "model" |> to_string);
  let handle : Gemini_context_cache.handle =
    { key = k1; resource_name = "cachedContents/example" }
  in
  let lookup base_url resource_name =
    Gemini_context_cache.lookup_url ~base_url { handle with resource_name }
  in
  check (option string) "use the configured Vertex project and region on GET"
    (Some "https://us-central1-aiplatform.googleapis.com/v1/projects/my-proj/locations/us-central1/cachedContents/42")
    (lookup vertex_regional "projects/1234/locations/us-central1/cachedContents/42");
  List.iter (fun name ->
    check (option string) "no GET for a foreign or malformed name" None
      (lookup vertex_regional name))
    [ "cachedContents/42"; "projects/other/locations/us-central1/cachedContents/42"
    ; "projects/my-proj/locations/global/cachedContents/42"
    ; "projects/my-proj/locations/us-central1/cachedContents/a/b"
    ; "projects/my-proj/locations/us-central1/cachedContents/a?b"
    ];
  let classify code body =
    Gemini_context_cache.classify_refusal ~handle
      (Http_error.HttpError { code; body = Http_error.Received body; retry_after_header = None })
  in
  let resource =
    {|{"error":{"code":404,"status":"NOT_FOUND","details":[{"@type":"type.googleapis.com/google.rpc.ResourceInfo","resourceName":"cachedContents/example"}]}}|}
  in
  let bad_field =
    {|{"error":{"details":[{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"cached_content"}]}]}}|}
  in
  check bool "typed cache resource" true
    (classify 404 resource = Gemini_context_cache.Resource_rejected);
  check bool "no-details RPC errors only authorize checking the handle" true
    (classify 400 {|{"error":{"code":400,"status":"INVALID_ARGUMENT","details":[]}}|}
       = Gemini_context_cache.Check_resource);
  check bool "typed cache field, no resource eviction" true
    (classify 400 bad_field = Gemini_context_cache.Field_rejected);
  let array items = "[" ^ String.concat "," items ^ "]" in
  let eight = List.init 8 (fun _ -> resource) in
  check bool "consistent stream envelope" true
    (classify 404 (array eight) = Gemini_context_cache.Resource_rejected);
  List.iter (fun (label, code, body) ->
    check bool label true (classify code body = Gemini_context_cache.Unattributed))
    [ "model 404", 404, "not found"
    ; "unstructured denial", 403, "CachedContent not found (or permission denied)"
    ; "flat error", 400, {|{"error":"cachedContent expired"}|}
    ; "message only", 404, {|{"error":{"message":"CachedContent not found"}}|}
    ; "wrong status", 403, resource
    ; "unrelated response body", 429, resource
    ; "wrong resource", 404,
      {|{"details":[{"@type":"type.googleapis.com/google.rpc.ResourceInfo","resourceName":"cachedContents/other"}]}|}
    ; "ambiguous name", 404,
      {|{"details":[{"@type":"type.googleapis.com/google.rpc.ResourceInfo","resourceName":"cachedContents/example","resourceName":"models/other"}]}|}
    ; "description alone", 400,
      {|{"error":{"details":[{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"request","description":"cachedContent resource expired"}]}]}}|}
    ; "two invalid fields", 400,
      {|{"error":{"details":[{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"cachedContent"},{"field":"model"}]}]}}|}
    ; "ninth entry contradicts the first eight", 404, array (eight @ ["{}"])
    ; "deeply nested JSON", 400, String.make 10000 '[' ^ String.make 10000 ']'
    ];
  (* extract_cacheable_prefix matches build_request_artifact image degradation
     and returns Error instead of raising on invalid tool-result projection *)
  let no_image_caps =
    { Capabilities.gemini_capabilities with supports_image_input = false }
  in
  let no_image_cfg =
    { config with model_capabilities_override = Some no_image_caps }
  in
  let sys_with_image =
    [ { Types.origin = Types.Conversation
      ; role = Types.System
      ; content =
          [ Types.Text "System rules"
          ; Types.Image { media_type = "image/png"; source = Types.Base64 "AAAA" }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; Types.user_msg "Hi"
    ]
  in
  let degraded_prefix =
    match Backend_gemini.extract_cacheable_prefix ~config:no_image_cfg ~messages:sys_with_image () with
    | Ok p -> p
    | Error e -> fail ("expected degraded prefix Ok, got Error: " ^ e)
  in
  let implicit_json =
    Backend_gemini.build_request ~config:no_image_cfg ~messages:sys_with_image ()
    |> parse_body
  in
  check bool "extract_cacheable_prefix matches build_request_artifact systemInstruction" true
    (degraded_prefix.system_instruction = Some (implicit_json |> member "systemInstruction"));
  let orphan_tool_msgs =
    [ { Types.origin = Types.Conversation
      ; role = Types.Tool
      ; content =
          [ Types.ToolResult
              { tool_use_id = "missing"
              ; content = "res"
              ; outcome = Types.Tool_succeeded
              ; json = None
              ; content_blocks = None
              }
          ]
      ; name = None
      ; tool_call_id = Some "missing"
      ; metadata = []
      }
    ]
  in
  (match Backend_gemini.extract_cacheable_prefix ~config ~messages:orphan_tool_msgs () with
   | Error _ -> ()
   | Ok _ -> fail "orphan tool result should return Error instead of raising")
;;

let test_tool_choice_mapping () =
  let test_choice choice expected_mode =
    let config = { (gemini_config ()) with tool_choice = Some choice } in
    let tools =
      [ `Assoc [ "name", `String "test_tool"; "description", `String "A test tool" ] ]
    in
    let messages = [ Types.user_msg "test" ] in
    let body = Backend_gemini.build_request ~config ~messages ~tools () in
    let json = parse_body body in
    let tc = json |> member "toolConfig" in
    let fcc = tc |> member "functionCallingConfig" in
    let mode = fcc |> member "mode" |> to_string in
    check
      string
      (Printf.sprintf "tool_choice mode for %s" expected_mode)
      expected_mode
      mode
  in
  test_choice Types.Auto "AUTO";
  test_choice Types.Any "ANY";
  test_choice Types.None_ "NONE"
;;

let test_tool_choice_tool_name () =
  (* tool_choice = Tool "name" forces a function-call (mode ANY) restricted to
     that named function via allowedFunctionNames. *)
  let config =
    { (gemini_config ()) with tool_choice = Some (Types.Tool "get_weather") }
  in
  let tools =
    [ `Assoc [ "name", `String "get_weather"; "description", `String "Get weather" ] ]
  in
  let messages = [ Types.user_msg "What's the weather?" ] in
  let body = Backend_gemini.build_request ~config ~messages ~tools () in
  let json = parse_body body in
  let fcc = json |> member "toolConfig" |> member "functionCallingConfig" in
  check string "mode" "ANY" (fcc |> member "mode" |> to_string);
  let allowed = fcc |> member "allowedFunctionNames" |> to_list |> List.map to_string in
  check (list string) "allowedFunctionNames" [ "get_weather" ] allowed
;;

let test_tool_config_omitted_when_tools_empty () =
  let choices =
    [ "Auto", Types.Auto
    ; "Any", Types.Any
    ; "None_", Types.None_
    ; "Tool", Types.Tool "get_weather"
    ]
  in
  let messages = [ Types.user_msg "Hello without tools" ] in
  List.iter
    (fun (label, choice) ->
       let config =
         { (gemini_config ~system:"System prompt" ()) with tool_choice = Some choice }
       in
       let body = Backend_gemini.build_request ~config ~messages ~tools:[] () in
       let json = parse_body body in
       check bool (label ^ ": build_request omits tools when empty") true
         (json |> member "tools" = `Null);
       check bool (label ^ ": build_request omits toolConfig when tools=[]") true
         (json |> member "toolConfig" = `Null);
       let prefix =
    Backend_gemini.extract_cacheable_prefix ~config ~messages ~tools:[] () |> Result.get_ok
  in
       check bool (label ^ ": extract_cacheable_prefix omits tools_json when tools=[]") true
         (Option.is_none prefix.tools_json);
       check bool (label ^ ": extract_cacheable_prefix omits tool_config_json when tools=[]") true
         (Option.is_none prefix.tool_config_json);
       let create_json =
         Gemini_context_cache.build_create_body
           ~model_id:config.model_id
           ~ttl_s:300
           ~prefix
           ()
         |> parse_body
       in
       check bool (label ^ ": build_create_body omits toolConfig when tools=[]") true
         (create_json |> member "toolConfig" = `Null))
    choices
;;

let test_thinking_part_roundtrip () =
  (* Test that Thinking content blocks become thought:true parts *)
  let config = gemini_config () in
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content =
          [ Thinking { signature = None; content = "Let me consider..." }
          ; Text "The answer is 42."
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; Types.user_msg "Thanks"
    ]
    |> stamp_reasoning_history config
  in
  let body = Backend_gemini.build_request ~config ~messages () in
  let json = parse_body body in
  let contents = json |> member "contents" |> to_list in
  let first = List.hd contents in
  let parts = first |> member "parts" |> to_list in
  check int "two parts" 2 (List.length parts);
  let thought_part = List.hd parts in
  check bool "thought flag" true (thought_part |> member "thought" |> to_bool);
  check
    string
    "thought text"
    "Let me consider..."
    (thought_part |> member "text" |> to_string)
;;

(** Regression test for issue #332: Gemini thinking delta must use the
    assigned block index, not hardcoded 0. *)
let test_gemini_stream_thinking_delta_index () =
  (* First chunk: thinking part *)
  let data1 =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"thought": true, "text": "step 1"}],
        "role": "model"
      }
    }]
  }|}
  in
  let state = Streaming.create_openai_stream_state () in
  (match parse_gemini_chunk data1 with
   | Some chunk ->
     let events, _tel = gemini_events state chunk in
     (* ContentBlockStart at index 0, ContentBlockDelta at index 0 *)
     (match events with
      | [ ContentBlockStart { index = start_idx; content_type = "thinking"; _ }
        ; ContentBlockDelta { index = delta_idx; delta = (ThinkingDelta _ | ThinkingSnapshot _); _ }
        ] ->
        check int "start index" 0 start_idx;
        check int "delta index matches start" start_idx delta_idx
      | _ -> fail "expected [ContentBlockStart; ContentBlockDelta]")
   | None -> fail "expected Some chunk");
  (* Second chunk: more thinking — delta must still use index 0 *)
  let data2 =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"thought": true, "text": "step 2"}],
        "role": "model"
      }
    }]
  }|}
  in
  (match parse_gemini_chunk data2 with
   | Some chunk ->
     let events, _tel = gemini_events state chunk in
     (match events with
      | [ ContentBlockDelta { index; delta = (ThinkingDelta _ | ThinkingSnapshot _); _ } ] ->
        check int "subsequent thinking index" 0 index
      | _ -> fail "expected [ContentBlockDelta] only")
   | None -> fail "expected Some chunk");
  (* Third chunk: text — must get index 1 *)
  let data3 =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"text": "answer"}],
        "role": "model"
      }
    }]
  }|}
  in
  match parse_gemini_chunk data3 with
  | Some chunk ->
    let events, _tel = gemini_events state chunk in
    (match events with
     | [ ContentBlockStart { index = start_idx; content_type = "text"; _ }
       ; ContentBlockDelta { index = delta_idx; delta = TextDelta "answer"; _ }
       ] ->
       check int "text start index" 1 start_idx;
       check int "text delta index matches start" start_idx delta_idx
     | _ -> fail "expected [ContentBlockStart text; ContentBlockDelta text]")
  | None -> fail "expected Some chunk"
;;

(** Regression test for issue #333: function call before text in Gemini
    must not collide block indices. *)
let test_gemini_stream_tool_first_then_text () =
  let state = Streaming.create_openai_stream_state () in
  (* Chunk 1: functionCall — gets block index 0 *)
  let data1 =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"functionCall": {"name": "search", "args": {"q": "test"}}}],
        "role": "model"
      }
    }]
  }|}
  in
  (match parse_gemini_chunk data1 with
   | Some chunk ->
     let events, _tel = gemini_events state chunk in
     (match events with
      | [ ContentBlockStart { index; content_type = "tool_use"; _ }
        ; ContentBlockDelta { index = d_idx; delta = InputJsonSnapshot _; _ }
        ] ->
        check int "tool start index" 0 index;
        check int "tool delta index" 0 d_idx
      | _ -> fail "expected tool_use start + delta")
   | None -> fail "expected Some chunk");
  (* Chunk 2: text — must get index 1, not 0 *)
  let data2 =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"text": "here are the results"}],
        "role": "model"
      }
    }]
  }|}
  in
  (match parse_gemini_chunk data2 with
   | Some chunk ->
     let events, _tel = gemini_events state chunk in
     (match events with
      | [ ContentBlockStart { index = s_idx; content_type = "text"; _ }
        ; ContentBlockDelta { index = d_idx; delta = TextDelta "here are the results"; _ }
        ] ->
        check int "text start index" 1 s_idx;
        check int "text delta index" 1 d_idx
      | _ -> fail "expected text start at index 1 + delta")
   | None -> fail "expected Some chunk");
  (* Chunk 3: more text — must reuse index 1 *)
  let data3 =
    {|{
    "candidates": [{
      "content": {
        "parts": [{"text": " for your query"}],
        "role": "model"
      }
    }]
  }|}
  in
  match parse_gemini_chunk data3 with
  | Some chunk ->
    let events, _tel = gemini_events state chunk in
    (match events with
     | [ ContentBlockDelta { index; delta = TextDelta " for your query"; _ } ] ->
       check int "subsequent text index" 1 index
     | _ -> fail "expected delta only at index 1")
  | None -> fail "expected Some chunk"
;;

let test_gemini_stream_function_call_preserves_thought_signature () =
  let state = Streaming.create_openai_stream_state () in
  let data =
    {|{
    "candidates": [{
      "content": {
        "parts": [{
          "functionCall": {"name": "search", "args": {"q": "test"}},
          "thoughtSignature": "sig-gemini-stream-123"
        }],
        "role": "model"
      },
      "finishReason": "STOP"
    }]
  }|}
  in
  match parse_gemini_chunk data with
  | None -> fail "expected Some chunk"
  | Some chunk ->
    let events, _tel = gemini_events state chunk in
    (match events with
     | [ ContentBlockStart
           { index = redacted_idx
           ; content_type = "redacted_thinking"
           ; tool_id = Some carrier_payload
           ; tool_name = None
           }
       ; ContentBlockStart
           { index = tool_idx
           ; content_type = "tool_use"
           ; tool_id = Some tool_id
           ; tool_name = Some "search"
           }
       ; ContentBlockDelta
           { index = delta_idx; delta = InputJsonSnapshot {|{"q":"test"}|} }
       ; MessageDelta { stop_reason = Some StopToolUse; _ }
       ; MessageStop
       ] ->
       check int "redacted index" 0 redacted_idx;
       check int "tool index" 1 tool_idx;
       check int "tool delta index" 1 delta_idx;
       let carrier = Yojson.Safe.from_string carrier_payload in
       check string "carrier provider" "gemini" (carrier |> member "provider" |> to_string);
       check
         string
         "carrier kind"
         "gemini_thought_signature"
         (carrier |> member "kind" |> to_string);
       check
         string
         "carrier tool_use_id"
         tool_id
         (carrier |> member "tool_use_id" |> to_string);
       check
         string
         "carrier thoughtSignature"
         "sig-gemini-stream-123"
         (carrier |> member "thoughtSignature" |> to_string);
       let acc = Complete_stream_acc.create_stream_acc () in
       List.iter (Complete_stream_acc.accumulate_event acc) events;
       (match Complete_stream_acc.finalize_stream_acc acc with
        | Error _ -> fail "expected finalized stream response"
        | Ok response ->
          (match response.stop_reason with
           | StopToolUse -> ()
           | _ -> fail "expected StopToolUse");
          (match response.content with
           | [ RedactedThinking raw; ToolUse { id; name; input } ] ->
             check string "final carrier" carrier_payload raw;
             check string "final tool id" tool_id id;
             check string "final tool name" "search" name;
             check string "final tool input" "test" (input |> member "q" |> to_string)
           | _ -> fail "expected RedactedThinking carrier followed by ToolUse"))
     | _ -> fail "expected redacted carrier, tool_use, delta, and terminal event")
;;

let test_gemini_stream_textual_parts_preserve_thought_signatures () =
  let state = Streaming.create_openai_stream_state () in
  let data =
    {|{
    "candidates": [{
      "content": {
        "parts": [
          {"text": "visible", "thoughtSignature": "sig-stream-text"},
          {"thought": true, "text": "plan", "thoughtSignature": "sig-stream-thought"}
        ],
        "role": "model"
      },
      "finishReason": "STOP"
    }]
  }|}
  in
  match parse_gemini_chunk data with
  | None -> fail "expected Some chunk"
  | Some chunk ->
    let events, _tel = gemini_events state chunk in
    (match events with
     | [ ContentBlockStart
           { index = 0
           ; content_type = "redacted_thinking"
           ; tool_id = Some text_carrier
           ; _
           }
       ; ContentBlockStart { index = 1; content_type = "text"; _ }
       ; ContentBlockDelta { index = 1; delta = TextDelta "visible" }
       ; ContentBlockStart
           { index = 2
           ; content_type = "redacted_thinking"
           ; tool_id = Some thought_carrier
           ; _
           }
       ; ContentBlockStart { index = 3; content_type = "thinking"; _ }
       ; ContentBlockDelta { index = 3; delta = ThinkingDelta "plan" }
       ; MessageDelta { stop_reason = Some EndTurn; _ }
       ; MessageStop
       ] ->
       check_part_signature_carrier
         ~target:"text"
         ~signature:"sig-stream-text"
         text_carrier;
       check_part_signature_carrier
         ~target:"thought"
         ~signature:"sig-stream-thought"
         thought_carrier
     | _ -> fail "expected signed text and thought event pairs");
    let acc = Complete_stream_acc.create_stream_acc () in
    List.iter (Complete_stream_acc.accumulate_event acc) events;
    (match Complete_stream_acc.finalize_stream_acc acc with
     | Error _ -> fail "expected finalized signed textual response"
     | Ok response ->
       (match response.content with
        | [ RedactedThinking text_carrier
          ; Text "visible"
          ; RedactedThinking thought_carrier
          ; Thinking { content = "plan"; signature = None }
          ] ->
          check_part_signature_carrier
            ~target:"text"
            ~signature:"sig-stream-text"
            text_carrier;
          check_part_signature_carrier
            ~target:"thought"
            ~signature:"sig-stream-thought"
            thought_carrier
        | _ -> fail "expected finalized signed text and thought blocks"))
;;

let test_gemini_stream_signed_inline_image () =
  let state = Streaming.create_openai_stream_state () in
  let data =
    {|{"candidates":[{"content":{"role":"model","parts":[{"inlineData":{"mimeType":"image/png","data":"iVBORw0KGgo="},"thoughtSignature":"sig-stream-image"}]},"finishReason":"STOP"}]}|}
  in
  match parse_gemini_chunk data with
  | None -> fail "expected signed image chunk"
  | Some chunk ->
    let events, _ = gemini_events state chunk in
    (match events with
     | [ ContentBlockStart
           { index = 0; content_type = "redacted_thinking"; tool_id = Some carrier; _ }
       ; ContentBlockStart { index = 1; content_type = "image"; _ }
       ; ContentBlockDelta
           { index = 1
           ; delta =
               MediaDelta
                 { media_type = "image/png"; source = Base64 "iVBORw0KGgo=" }
           }
       ; MessageDelta { stop_reason = Some EndTurn; _ }
       ; MessageStop
       ] ->
       check_part_signature_carrier ~target:"image" ~signature:"sig-stream-image" carrier
     | _ -> fail "expected signed image carrier and media delta");
    let acc = Complete_stream_acc.create_stream_acc () in
    List.iter (Complete_stream_acc.accumulate_event acc) events;
    (match Complete_stream_acc.finalize_stream_acc acc with
     | Ok
         { content =
             [ RedactedThinking carrier
             ; Image
                 { media_type = "image/png"; source = Base64 "iVBORw0KGgo=" }
             ]
         ; _
         } ->
       check_part_signature_carrier ~target:"image" ~signature:"sig-stream-image" carrier
     | Ok _ | Error _ -> fail "expected finalized signed image response")
;;

let parse_gemini_chunk_exn data =
  match parse_gemini_chunk data with
  | Some chunk -> chunk
  | None -> fail "expected Gemini SSE chunk"
;;

let test_gemini_stream_interleaved_thinking_tool_text_finalizes () =
  let state =
    Streaming.create_openai_stream_state
      ~provider:"gemini"
      ~model:"gemini-3-flash-preview"
      ()
  in
  let acc = Complete_stream_acc.create_stream_acc () in
  let feed data =
    let chunk = parse_gemini_chunk_exn data in
    let events, _tel = gemini_events state chunk in
    List.iter (Complete_stream_acc.accumulate_event acc) events
  in
  feed
    {|{
    "modelVersion": "gemini-3-flash-preview",
    "candidates": [{
      "content": {
        "parts": [{"thought": true, "text": "plan-"}],
        "role": "model"
      }
    }]
  }|};
  feed
    {|{
    "modelVersion": "gemini-3-flash-preview",
    "candidates": [{
      "content": {
        "parts": [{
          "functionCall": {"name": "lookup", "args": {"city": "Seoul"}},
          "thoughtSignature": "sig-gemini-interleaved-123"
        }],
        "role": "model"
      }
    }]
  }|};
  feed
    {|{
    "modelVersion": "gemini-3-flash-preview",
    "candidates": [{
      "content": {
        "parts": [{"thought": true, "text": "done"}],
        "role": "model"
      }
    }]
  }|};
  feed
    {|{
    "modelVersion": "gemini-3-flash-preview",
    "candidates": [{
      "content": {
        "parts": [{"text": "visible"}],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "usageMetadata": {"promptTokenCount": 13, "candidatesTokenCount": 8}
  }|};
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error _ -> fail "expected finalized Gemini interleaved stream"
  | Ok response ->
    check bool "stop reason" true (response.stop_reason = Types.StopToolUse);
    (match response.usage with
     | Some usage ->
       check int "input tokens" 13 usage.input_tokens;
       check int "output tokens" 8 usage.output_tokens
     | None -> fail "expected usage");
    (match response.content with
     | [ Types.Thinking { content = "plan-done"; _ }
       ; Types.RedactedThinking raw
       ; Types.ToolUse { id; name = "lookup"; input }
       ; Types.Text "visible"
       ] ->
       check bool "tool args" true (input = `Assoc [ "city", `String "Seoul" ]);
       let carrier = Yojson.Safe.from_string raw in
       check string "carrier provider" "gemini" (carrier |> member "provider" |> to_string);
       check
         string
         "carrier kind"
         "gemini_thought_signature"
         (carrier |> member "kind" |> to_string);
       check string "carrier tool id" id (carrier |> member "tool_use_id" |> to_string);
       check
         string
         "carrier signature"
         "sig-gemini-interleaved-123"
         (carrier |> member "thoughtSignature" |> to_string)
     | _ -> fail "expected thinking, redacted carrier, tool use, and visible text")
;;

let test_gemini_stream_thoughts_token_count_finalizes () =
  let state =
    Streaming.create_openai_stream_state
      ~provider:"gemini"
      ~model:"gemini-2.5-flash"
      ()
  in
  let acc = Complete_stream_acc.create_stream_acc () in
  let final_data =
    {|{
    "modelVersion": "gemini-2.5-flash",
    "candidates": [{
      "content": {
        "parts": [{"text": "answer"}],
        "role": "model"
      },
      "finishReason": "STOP"
    }],
    "usageMetadata": {
      "promptTokenCount": 100,
      "candidatesTokenCount": 8,
      "thoughtsTokenCount": 42,
      "cachedContentTokenCount": 60
    }
  }|}
  in
  let chunk = parse_gemini_chunk_exn final_data in
  check
    (option int)
    "chunk gem_reasoning_tokens"
    (Some 42)
    chunk.Gemini_wire.gem_reasoning_tokens;
  let events, _tel = gemini_events state chunk in
  List.iter (Complete_stream_acc.accumulate_event acc) events;
  (match Complete_stream_acc.finalize_stream_acc acc with
   | Error _ -> fail "expected finalized Gemini stream with thoughtsTokenCount"
   | Ok response ->
     (match response.usage with
      | Some usage ->
        check int "input tokens" 100 usage.input_tokens;
        check int "output tokens includes thoughts" 50 usage.output_tokens;
        check int "cache read tokens" 60 usage.cache_read_input_tokens
      | None -> fail "expected usage");
     (match response.telemetry with
      | Some telemetry ->
        check
          (option int)
          "telemetry reasoning_tokens"
          (Some 42)
          telemetry.reasoning_tokens
      | None -> fail "expected telemetry with reasoning_tokens"));
  (* Prompt-blocked terminal chunks also carry usageMetadata.thoughtsTokenCount. *)
  let blocked_state =
    Streaming.create_openai_stream_state
      ~provider:"gemini"
      ~model:"gemini-2.5-flash"
      ()
  in
  let blocked_acc = Complete_stream_acc.create_stream_acc () in
  let blocked_data =
    {|{
    "modelVersion": "gemini-2.5-flash",
    "promptFeedback": {"blockReason": "SAFETY"},
    "usageMetadata": {
      "promptTokenCount": 25,
      "thoughtsTokenCount": 11
    }
  }|}
  in
  let blocked_chunk = parse_gemini_chunk_exn blocked_data in
  let blocked_events, _ = gemini_events blocked_state blocked_chunk in
  List.iter (Complete_stream_acc.accumulate_event blocked_acc) blocked_events;
  (match Complete_stream_acc.finalize_stream_acc blocked_acc with
   | Error _ -> fail "expected finalized Gemini prompt-blocked stream"
   | Ok response ->
     let module Codec = Provider_http_codec in
     let codec = Codec.gemini_generate_content in
     let observed =
       Codec.Token_usage.observe codec Codec.Token_usage.empty (Yojson.Safe.from_string blocked_data)
     in
     let response = Codec.Token_usage.attach codec observed response in
     let counts = Types.reported_tokens response in
     check (option int) "blocked prompt remains reported" (Some 25) counts.reported_input_tokens;
     check (option int) "thoughts alone are billed output" (Some 11) counts.reported_output_tokens;
     check bool "codec can settle the blocked stream" true
       (Option.is_some (Codec.Token_usage.subtotal response));
     (match response.usage with
      | Some usage ->
        check int "blocked input tokens" 25 usage.input_tokens;
        check int "blocked output tokens includes thoughts" 11 usage.output_tokens
      | None -> fail "expected usage on prompt-blocked stream");
     (match response.telemetry with
      | Some telemetry ->
        check
          (option int)
          "blocked telemetry reasoning_tokens"
          (Some 11)
          telemetry.reasoning_tokens
      | None -> fail "expected telemetry on prompt-blocked stream"));
  (* Negative thoughtsTokenCount must fail closed in SSE parsing. *)
  let bad_data =
    {|{
    "candidates": [{
      "content": {"parts": [{"text": "hi"}], "role": "model"},
      "finishReason": "STOP"
    }],
    "usageMetadata": {
      "promptTokenCount": 10,
      "candidatesTokenCount": 5,
      "thoughtsTokenCount": -1
    }
  }|}
  in
  match Gemini_wire.parse_gemini_sse_chunk bad_data with
  | Gemini_wire.Gemini_parse_failed _ -> ()
  | Gemini_wire.Gemini_chunk _
  | Gemini_wire.Gemini_provider_error _
  | Gemini_wire.Gemini_unsupported_part _
  | Gemini_wire.Gemini_unsupported_response _ ->
    fail "expected Gemini_parse_failed on negative thoughtsTokenCount"
;;

(* ── Suite ────────────────────────────────────────── *)

let () =
  run
    "backend_gemini"
    [ ( "build_request"
      , [ test_case "basic" `Quick test_basic_request
        ; test_case
            "stranded carrier dispatches without signature"
            `Quick
            test_stranded_carrier_dispatches_without_signature
        ; test_case
            "part carrier before tool use dispatches"
            `Quick
            test_part_carrier_before_tool_use_dispatches
        ; test_case "explicit supported seed" `Quick test_explicit_supported_seed
        ; test_case "omitted seed stays omitted" `Quick test_omitted_seed_stays_omitted
        ; test_case
            "unsupported explicit seed is rejected"
            `Quick
            test_unsupported_explicit_seed_is_rejected
        ; test_case "system instruction from config" `Quick test_system_instruction
        ; test_case "system from messages" `Quick test_system_from_messages
        ; test_case
            "thinking disabled requires exact numeric wire"
            `Quick
            test_thinking_disabled_has_no_representation
        ; test_case "gemini 3 uses thinkingLevel" `Quick test_gemini3_uses_thinking_level
        ; test_case "native effort requires reasoning support" `Quick
            test_native_effort_requires_reasoning_support
        ; test_case "gemini 3 disable is rejected" `Quick test_gemini3_disable_is_rejected
        ; test_case "tools" `Quick test_tools
        ; test_case
            "tool schema goes to parametersJsonSchema"
            `Quick
            test_tool_schema_goes_to_parameters_json_schema
        ; test_case
            "disable_parallel dropped"
            `Quick
            test_disable_parallel_tool_use_dropped
        ; test_case "tool result" `Quick test_tool_result
        ; test_case "native function response nested media" `Quick test_function_response_retains_nested_media
        ; test_case "undeclared function response retains result" `Quick test_undeclared_function_response_retains_result
        ; test_case
            "tool result missing correlation"
            `Quick
            test_tool_result_missing_correlation_fails_closed
        ; test_case
            "conflicting tool identity"
            `Quick
            test_conflicting_tool_identity_fails_closed
        ; test_case
            "dangling tool use is not synthetically closed"
            `Quick
            test_dangling_tool_use_is_not_synthetically_closed
        ; test_case "json mode" `Quick test_json_mode
        ; test_case "output schema" `Quick test_output_schema
        ; test_case "role mapping" `Quick test_role_mapping
        ; test_case "tool choice" `Quick test_tool_choice_mapping
        ; test_case "tool choice tool name" `Quick test_tool_choice_tool_name
        ; test_case "thinking part roundtrip" `Quick test_thinking_part_roundtrip
        ; test_case
            "thought signature roundtrip"
            `Quick
            test_thought_signature_roundtrip_request
        ; test_case
            "textual part thought signatures roundtrip"
            `Quick
            test_textual_part_thought_signatures_roundtrip
        ; test_case
            "textual part signature broken adjacency"
            `Quick
            test_textual_part_signature_broken_adjacency_fails_closed
        ; test_case
            "textual part signature requires assistant role"
            `Quick
            test_textual_part_signature_non_assistant_fails_closed
        ; test_case
            "foreign replay is not a Gemini signature"
            `Quick
            test_other_provider_replay_is_not_a_gemini_signature
        ; test_case
            "duplicate Gemini replay fields fail closed"
            `Quick
            test_duplicate_gemini_replay_payload_fields_fail_closed
        ; test_case
            "unexpected Gemini replay field fails closed"
            `Quick
            test_unexpected_gemini_replay_payload_field_fails_closed
        ; test_case
            "malformed replay fails closed"
            `Quick
            test_malformed_provider_replay_fails_closed
        ] )
    ; ( "parse_response"
      , [ test_case "text" `Quick test_parse_text_response
        ; test_case
            "usage total includes tool-use prompt"
            `Quick
            test_parse_total_token_fold_includes_tool_use_prompt
        ; test_case "thinking parts" `Quick test_parse_thinking_response
        ; test_case "function call" `Quick test_parse_function_call
        ; test_case
            "function call native id"
            `Quick
            test_parse_function_call_preserves_native_id
        ; test_case
            "function call thought signature"
            `Quick
            test_parse_function_call_preserves_thought_signature
        ; test_case
            "blank part thought signature"
            `Quick
            test_blank_part_thought_signature_fails_closed
        ; test_case
            "signed inline image roundtrip"
            `Quick
            test_signed_inline_image_roundtrip
        ; test_case "usage" `Quick test_parse_usage
        ; test_case
            "usage folds thoughtsTokenCount into output and reasoning_tokens"
            `Quick
            test_parse_usage_with_thoughts_token_count
        ; test_case "stop reasons" `Quick test_parse_stop_reasons
        ; test_case "error" `Quick test_parse_error
        ] )
    ; ( "contents_of_messages"
      , [ test_case "system extraction" `Quick test_contents_system_extraction
        ; test_case "role mapping" `Quick test_contents_role_mapping
        ; test_case "multimodal" `Quick test_contents_multimodal
        ; test_case "tool reference falls back to result text" `Quick
            test_gemini_tool_reference_falls_back_to_result_text
        ] )
    ; ( "streaming"
      , [ test_case "text chunk" `Quick test_gemini_stream_text
        ; test_case "thinking chunk" `Quick test_gemini_stream_thinking
        ; test_case "function call chunk" `Quick test_gemini_stream_function_call
        ; test_case
            "repeated id-less calls stay distinct"
            `Quick
            test_gemini_stream_repeated_idless_calls_stay_distinct
        ; test_case "finish reason" `Quick test_gemini_stream_finish
        ; test_case
            "thinking delta index (#332)"
            `Quick
            test_gemini_stream_thinking_delta_index
        ; test_case
            "tool-first then text (#333)"
            `Quick
            test_gemini_stream_tool_first_then_text
        ; test_case
            "function call thought signature"
            `Quick
            test_gemini_stream_function_call_preserves_thought_signature
        ; test_case
            "textual part thought signatures"
            `Quick
            test_gemini_stream_textual_parts_preserve_thought_signatures
        ; test_case "signed inline image" `Quick test_gemini_stream_signed_inline_image
        ; test_case
            "interleaved thinking/tool/text finalizes"
            `Quick
            test_gemini_stream_interleaved_thinking_tool_text_finalizes
        ; test_case
            "thoughtsTokenCount folds into output and telemetry"
            `Quick
            test_gemini_stream_thoughts_token_count_finalizes
        ] )
    ; ( "capabilities"
      , [ test_case "gemini capabilities" `Quick test_gemini_capabilities_named
        ; test_case
            "explicit cachedContent omits prefix fields and isolates keys"
            `Quick
            test_explicit_cached_content_request_omits_prefix_fields
        ; test_case
            "toolConfig omitted when tools is empty"
            `Quick
            test_tool_config_omitted_when_tools_empty
        ] )
    ]
;;
