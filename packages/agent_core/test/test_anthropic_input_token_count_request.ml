open Alcotest
open Llm_provider
open Types
open Test_anthropic_input_token_count_fixture

module Count = Input_token_count

let assoc body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> fields
  | _ -> fail "request body must be an object"
;;

let field_json name fields =
  match List.assoc_opt name fields with
  | Some json -> Yojson.Safe.to_string json
  | None -> fail ("missing request field: " ^ name)
;;

let test_shared_projection () =
  let cfg = config "https://api.anthropic.com" in
  let completion =
    Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ tool ] () |> assoc
  in
  let count =
    Backend_anthropic.build_count_tokens_request ~config:cfg ~messages ~tools:[ tool ] ()
    |> assoc
  in
  List.iter
    (fun name ->
       check
         string
         ("shared field " ^ name)
         (field_json name completion)
         (field_json name count))
    [ "model"; "messages"; "system"; "tools"; "tool_choice"; "output_config" ];
  List.iter
    (fun name -> check bool ("count omits " ^ name) false (List.mem_assoc name count))
    [ "max_tokens"; "stream"; "temperature"; "top_p"; "top_k" ]
;;

let test_kimi_shared_projection () =
  let cfg = kimi_config "https://api.kimi.com/coding" in
  let completion =
    Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ tool ] () |> assoc
  in
  let count =
    Backend_anthropic.build_count_tokens_request ~config:cfg ~messages ~tools:[ tool ] ()
    |> assoc
  in
  List.iter
    (fun name ->
       check
         string
         ("Kimi shared field " ^ name)
         (field_json name completion)
         (field_json name count))
    [ "model"; "messages"; "system"; "tools"; "tool_choice" ];
  List.iter
    (fun name ->
       check bool ("Kimi count omits " ^ name) false (List.mem_assoc name count))
    [ "max_tokens"; "stream"; "temperature"; "top_p"; "top_k" ]
;;

let tool_result_projection_cases =
  [ "signed thinking", Thinking { content = "signed tool data"; signature = Some "fixture-signature" }
  ; "unsigned thinking", Thinking { content = "unsigned tool data"; signature = None }
  ; "redacted thinking", RedactedThinking "opaque-redacted-tool-data"
  ; "foreign opaque reasoning",
    ReasoningDetails
      { reasoning_content = Some "foreign tool data"
      ; details =
          [ { raw = `Assoc [ "type", `String "reasoning.encrypted"
                          ; "data", `String "foreign-opaque-tool-data" ]
            ; text = None
            } ]
      }
  ; "nested tool call",
    ToolUse { id = "nested-call"; name = "inspect"; input = `Assoc [ "path", `String "nested" ] }
  ; "nested tool result",
    ToolResult
      { tool_use_id = "nested-call"; content = "nested fallback"
      ; outcome = Tool_succeeded; json = None
      ; content_blocks = Some [ Text "nested result"
                              ; Thinking { content = "nested signed data"; signature = Some "nested-signature" } ]
      }
  ; "audio", Audio { media_type = "audio/wav"; source = Base64 "YXVkaW8=" }
  ]
;;

let messages_with_tool_result_data block =
  [ msg User [ Text "Inspect the artifact" ]
  ; msg Assistant [ ToolUse { id = "tool-1"; name = "inspect"; input = `Assoc [] } ]
  ; msg Tool
      [ ToolResult
          { tool_use_id = "tool-1"; content = "fallback"
          ; outcome = Tool_failed { failure_kind = Reported_tool_error; error_class = None }
          ; json = None
          ; content_blocks = Some
              [ Text "before"
              ; Image { media_type = "image/png"; source = Base64 "AAAA" }
              ; Image { media_type = "image/png"; source = Url "https://example.test/tool.png" }
              ; Image { media_type = "image/png"; source = File_id "file_tool_image" }
              ; block
              ; Document { media_type = "application/pdf"; source = Base64 "UERG" }
              ; Text "after"
              ]
          }
      ]
  ]
;;

let test_anthropic_tool_result_content_projection () =
  let open Yojson.Safe.Util in
  let cfg = config "https://api.anthropic.com" in
  List.iter (fun (label, block) ->
    let messages = messages_with_tool_result_data block in
    let canonical_before = List.map Api_common.message_to_json messages in
    List.iter (fun body ->
      let tool_result = Yojson.Safe.from_string body |> member "messages" |> to_list
        |> List.rev |> List.hd |> member "content" |> to_list |> List.hd in
      check string (label ^ " result still answers its tool call") "tool-1"
        (tool_result |> member "tool_use_id" |> to_string);
      check bool (label ^ " result keeps its failure outcome") true
        (tool_result |> member "is_error" |> to_bool);
      let content = tool_result |> member "content" |> to_list in
      check (list string) (label ^ " uses only legal nested blocks in original order")
        [ "text"; "image"; "image"; "image"; "text"; "document"; "text" ]
        (List.map (fun item -> item |> member "type" |> to_string) content);
      check string (label ^ " keeps leading text") "before"
        (List.nth content 0 |> member "text" |> to_string);
      check bool (label ^ " keeps base64 image") true
        (List.nth content 1 |> member "source"
         = `Assoc [ "type", `String "base64"; "media_type", `String "image/png"; "data", `String "AAAA" ]);
      check bool (label ^ " keeps URL image") true
        (List.nth content 2 |> member "source"
         = `Assoc [ "type", `String "url"; "url", `String "https://example.test/tool.png" ]);
      check bool (label ^ " keeps file image") true
        (List.nth content 3 |> member "source"
         = `Assoc [ "type", `String "file"; "file_id", `String "file_tool_image" ]);
      check bool (label ^ " survives as exact canonical JSON inside text") true
        (List.nth content 4 |> member "text" |> to_string |> Yojson.Safe.from_string
         = Api_common.content_block_to_json block);
      check bool (label ^ " keeps document source") true
        (List.nth content 5 |> member "source"
         = `Assoc [ "type", `String "base64"; "media_type", `String "application/pdf"; "data", `String "UERG" ]);
      check string (label ^ " keeps trailing text") "after"
        (List.nth content 6 |> member "text" |> to_string))
      [ Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ tool ] ()
      ; Backend_anthropic.build_count_tokens_request ~config:cfg ~messages ~tools:[ tool ] ()
      ];
    check bool (label ^ " leaves canonical history unchanged") true
      (canonical_before = List.map Api_common.message_to_json messages))
    tool_result_projection_cases
;;

(* Kimi declares no document input: [kimi_capabilities] inherits
   [default_capabilities.supports_document_input = false], so the projection that
   runs before either request builder serializes anything replaces an
   unrepresentable document with a named text note — inside a tool result's
   content blocks too. That is the canonical Kimi wire for this history, and both
   [build_request] and [build_count_tokens_request] produce it identically
   (they share [project_history]).

   The oracle spells the replacement out literally rather than trailing
   [Api_common.degrade_document_messages], so a change to the note text or to
   where the omission happens fails this test instead of moving with it. *)
let kimi_document_omitted_note media_type =
  Printf.sprintf
    "[document omitted: this model does not accept document input (media_type %s)]"
    media_type
;;

let rec as_kimi_wire_block block =
  match block with
  | Document { media_type; _ } -> Text (kimi_document_omitted_note media_type)
  | ToolResult ({ content_blocks = Some blocks; _ } as result) ->
    ToolResult { result with content_blocks = Some (List.map as_kimi_wire_block blocks) }
  | (Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _
    | ToolReference _ | Image _ | Audio _) as other -> other
;;

let test_kimi_tool_result_content_unchanged () =
  let open Yojson.Safe.Util in
  let cfg = kimi_config "https://api.kimi.com/coding" in
  List.iter (fun (label, block) ->
    let messages = messages_with_tool_result_data block in
    let expected =
      `List
        (List.map
           (fun (message : message) ->
              Api_common.kimi_message_to_json
                { message with content = List.map as_kimi_wire_block message.content })
           messages)
    in
    let bodies =
      [ Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ tool ] ()
      ; Backend_anthropic.build_count_tokens_request ~config:cfg ~messages ~tools:[ tool ] ()
      ]
    in
    let wires =
      List.map (fun body -> Yojson.Safe.from_string body |> member "messages") bodies
    in
    (* Both request builders share [project_history] and the same Kimi message
       serializer, so a divergence between them would mean one path skipped the
       projection. Pin that agreement here rather than inferring it from the
       oracle. *)
    (match wires with
     | [ completion_wire; count_wire ] ->
       check bool (label ^ " both Kimi request builders agree") true
         (Yojson.Safe.equal completion_wire count_wire)
     | _ -> fail "expected exactly two request bodies");
    List.iter
      (fun actual ->
        check bool (label ^ " keeps the existing Kimi message wire") true
          (Yojson.Safe.equal actual expected);
        (* The omission is named, not silently relabelled into another modality:
           the same slot is a text block carrying the note. *)
        let tool_content =
          actual |> to_list |> List.rev |> List.hd |> member "content" |> to_list
          |> List.hd |> member "content" |> to_list
        in
        let notes =
          List.filter_map
            (fun item ->
               match item |> member "type" |> to_string with
               | "text" ->
                 let text = item |> member "text" |> to_string in
                 if String.length text >= 18 && String.sub text 0 18 = "[document omitted:"
                 then Some text
                 else None
               | _ -> None)
            tool_content
        in
        check (list string) (label ^ " names the dropped document literally")
          [ kimi_document_omitted_note "application/pdf" ] notes)
      wires)
    tool_result_projection_cases
;;

let combinator_tool =
  `Assoc
    [ "name", `String "tool_execute"
    ; "description", `String "Run one command"
    ; ( "input_schema"
      , `Assoc
          [ "type", `String "object"
          ; ( "properties"
            , `Assoc
                [ "argv", `Assoc [ "type", `String "array" ]
                ; "command", `Assoc [ "type", `String "string" ]
                ; ( "shell"
                  , `Assoc
                      [ "type", `String "string"
                      ; ( "oneOf"
                        , `List
                            [ `Assoc [ "const", `String "sh" ]
                            ; `Assoc [ "const", `String "bash" ]
                            ] )
                      ] )
                ] )
          ; ( "oneOf"
            , `List
                [ `Assoc [ "required", `List [ `String "argv" ] ]
                ; `Assoc [ "required", `List [ `String "command" ] ]
                ] )
          ] )
    ]
;;

let tool_input_schema_fields body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> (
    match List.assoc_opt "tools" fields with
    | Some (`List (`Assoc tool_fields :: _)) -> (
      match List.assoc_opt "input_schema" tool_fields with
      | Some (`Assoc schema_fields) -> schema_fields
      | _ -> fail "tool missing input_schema object")
    | _ -> fail "request missing tools list")
  | _ -> fail "request body must be an object"
;;

let test_anthropic_strips_top_level_combinators () =
  let cfg = config "https://api.anthropic.com" in
  let schema =
    Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ combinator_tool ] ()
    |> tool_input_schema_fields
  in
  check bool "top-level oneOf stripped" false (List.mem_assoc "oneOf" schema);
  check bool "type kept" true (List.mem_assoc "type" schema);
  check bool "properties kept" true (List.mem_assoc "properties" schema);
  match List.assoc_opt "properties" schema with
  | Some (`Assoc properties) -> (
    check bool "command property kept" true (List.mem_assoc "command" properties);
    match List.assoc_opt "shell" properties with
    | Some (`Assoc shell) ->
      check bool "nested oneOf kept" true (List.mem_assoc "oneOf" shell)
    | _ -> fail "properties missing shell")
  | _ -> fail "schema missing properties"
;;

let test_kimi_keeps_top_level_combinators () =
  let cfg = kimi_config "https://api.kimi.com/coding" in
  let schema =
    Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ combinator_tool ] ()
    |> tool_input_schema_fields
  in
  check bool "Kimi top-level oneOf kept" true (List.mem_assoc "oneOf" schema)
;;

let test_anthropic_synthesizes_type_for_combinator_only_schema () =
  let tool =
    `Assoc
      [ "name", `String "combinator_only"
      ; "description", `String "Schema that is only a combinator"
      ; ( "input_schema"
        , `Assoc
            [ "oneOf", `List [ `Assoc [ "type", `String "object" ] ] ] )
      ]
  in
  let cfg = config "https://api.anthropic.com" in
  let schema =
    Backend_anthropic.build_request ~config:cfg ~messages ~tools:[ tool ] ()
    |> tool_input_schema_fields
  in
  check
    bool
    "type object synthesized"
    true
    (List.assoc_opt "type" schema = Some (`String "object"))
;;

let test_transport_success () =
  let count_dispatch = Count_tokens_sync.create_dispatch () in
  let result, (path, headers, body) =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw:_ ~net ~base_url ->
    let count () =
      Count_tokens_sync.measure_completion_request
        ~count_dispatch ~net (completion_request (config base_url))
    in
    let denied = Http_client.with_post_guard (fun () -> Error "local refusal") count in
    check bool "the guard denied the first count" true (Result.is_error denied);
    check bool "a local refusal after serialization has no count dispatch" false
      (Count_tokens_sync.was_dispatched count_dispatch);
    count ()
  in
  check bool "the admitted count entered HTTP" true (Count_tokens_sync.was_dispatched count_dispatch);
  (match result with
   | Ok measurement ->
     let count = measurement.input_count in
     check int "input tokens" 321 count.input_tokens;
     check string "model id" "input-count-fixture" count.model_id;
     check
       bool
       "protocol"
       true
       (Count.equal_protocol count.protocol Count.Anthropic_messages_count_tokens);
     check
       (option int)
       "exact requested output"
       (Some 64)
       (Types.output_token_receipt_requested measurement.output_token_receipt);
     check
       (option int)
       "exact effective output"
       (Some 64)
       (Types.output_token_receipt_effective measurement.output_token_receipt)
   | Error _ -> fail "expected native Anthropic count success");
  check string "custom proxy path" "/proxy/messages/count_tokens" path;
  let check_header name value =
    check (option string) name (Some value) (Cohttp.Header.get headers name)
  in
  check_header "x-api-key" "test-key";
  check_header "anthropic-version" "2023-06-01";
  check
    string
    "canonical request body"
    (Backend_anthropic.build_count_tokens_request
       ~config:(config "unused")
       ~messages
       ~tools:[ tool ]
       ())
    body
;;

(* Text only: the count must reach the mock server, which waits for one
   request. The image and tool-result fixtures above are Anthropic-shaped
   cases; the Gemini wire for them is covered by test_backend_gemini. *)
let gemini_messages = [ msg User [ Text "Inspect artifact.png" ] ]

(* Built before any server waits on a request, so a body the builder refuses
   fails here with its reason instead of leaving the mock waiting. *)
let gemini_body_or_fail config =
  match
    Count_tokens_sync.gemini_count_tokens_body
      ~target:(Complete_sampling.gemini_target ~config)
      ~config
      ~messages:gemini_messages
      ~tools:[ tool ]
  with
  | Ok body -> body
  | Error (Http_error.AcceptRejected { reason }) -> fail ("Gemini count body refused: " ^ reason)
  | Error _ -> fail "Gemini count body refused before dispatch"
;;

let test_gemini_transport_success () =
  let count_dispatch = Count_tokens_sync.create_dispatch () in
  ignore (gemini_body_or_fail (gemini_config "https://generativelanguage.googleapis.com/v1beta"));
  let result, (path, headers, body) =
    with_mock ~status:`OK ~response:{|{"totalTokens":91}|}
    @@ fun ~sw:_ ~net ~base_url ->
    let config = gemini_config ~model_id:"models/input-count-fixture" (base_url ^ "/") in
    check
      string
      "Gemini generation shares the count model route"
      (base_url ^ "/models/input-count-fixture:streamGenerateContent?alt=sse")
      (Complete_sampling.gemini_url ~config ~stream:true);
    (* Fail inside the server's scope: a measurement that stops before
       dispatch would otherwise leave the mock waiting for a request. *)
    match
      Count_tokens_sync.measure_completion_request
        ~net ~count_dispatch
        { (completion_request config) with messages = gemini_messages }
    with
    | Ok _ as ok -> ok
    | Error (Count_tokens_sync.Input_count_failed (Count.Transport (Http_error.AcceptRejected { reason }))) ->
      fail ("Gemini count refused before dispatch: " ^ reason)
    | Error (Count_tokens_sync.Input_count_failed (Count.Unsupported _)) ->
      fail "Gemini count reported Unsupported"
    | Error (Count_tokens_sync.Output_token_resolution_failed _) ->
      fail "Gemini output-token receipt failed before dispatch"
    | Error _ as error -> error
  in
  (match result with
   | Ok measurement ->
     check bool "Gemini records its own POST" true (Count_tokens_sync.was_dispatched count_dispatch);
     check int "Gemini input tokens" 91 measurement.input_count.input_tokens;
     check
       bool
       "Gemini protocol"
       true
       (Count.equal_protocol measurement.input_count.protocol Count.Gemini_count_tokens)
   | Error _ -> fail "expected native Gemini count success");
  check string "Gemini count path" "/models/input-count-fixture:countTokens" path;
  check
    (option string)
    "Gemini api key header"
    (Some "test-key")
    (Cohttp.Header.get headers "x-goog-api-key");
  let expected =
    match
      Backend_gemini.build_request
        ~config:(gemini_config "unused")
        ~messages:gemini_messages
        ~tools:[ tool ]
        ()
      |> Yojson.Safe.from_string
    with
    | `Assoc fields ->
      `Assoc
        [ ( "generateContentRequest"
          , `Assoc (("model", `String "models/input-count-fixture") :: fields) )
        ]
    | _ -> fail "Gemini request body is not an object"
  in
  check
    string
    "Gemini count body wraps the generateContent body"
    (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string (Yojson.Safe.from_string body))
;;

let test_gemini_vertex_count_body_is_top_level () =
  let base_url =
    match Vertex_endpoint.base_url ~project:"count-fixture" ~location:(Regional "us-central1") with
    | Ok url -> url
    | Error detail -> fail detail
  in
  let config = gemini_config ~model_id:"models/input-count-fixture" (base_url ^ "/") in
  let target = Complete_sampling.gemini_target ~config in
  check
    string
    "Vertex count model path"
    (base_url ^ "/models/input-count-fixture:countTokens")
    (Complete_sampling.gemini_count_tokens_url target);
  let body = gemini_body_or_fail config in
  (match Yojson.Safe.from_string body with
     | `Assoc fields ->
       check
         (list string)
         "Vertex CountTokensRequest takes only its own top-level fields"
         [ "contents"; "generationConfig"; "systemInstruction"; "tools" ]
         (List.map fst fields |> List.sort compare)
     | _ -> fail "Vertex count body is not an object")
;;

let test_kimi_transport_success () =
  let result, (path, headers, body) =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw:_ ~net ~base_url ->
    let cfg = kimi_config base_url in
    Count_tokens_sync.measure_completion_request ~net (completion_request cfg)
  in
  (match result with
   | Ok measurement ->
     check int "Kimi input tokens" 321 measurement.input_count.input_tokens
   | Error _ -> fail "expected native Kimi count success");
  check string "Kimi count path" "/proxy/messages/count_tokens" path;
  check
    (option string)
    "Kimi x-api-key"
    (Some "test-key")
    (Cohttp.Header.get headers "x-api-key");
  check
    string
    "Kimi canonical request body"
    (Backend_anthropic.build_count_tokens_request
       ~config:(kimi_config "unused")
       ~messages
       ~tools:[ tool ]
       ())
    body
;;

let test_transport_error () =
  let count_dispatch = Count_tokens_sync.create_dispatch () in
  let result, _captured =
    with_mock ~status:`Too_many_requests ~response:"rate limited"
    @@ fun ~sw:_ ~net ~base_url ->
    Count_tokens_sync.measure_completion_request ~count_dispatch
      ~net
      (completion_request (config base_url))
  in
  check bool "an HTTP rejection still had a count POST" true (Count_tokens_sync.was_dispatched count_dispatch);
  match result with
  | Error
      (Count_tokens_sync.Input_count_failed
         (Count.Transport
            (Http_error.HttpError { code = 429; body = Http_error.Received body; _ })))
    -> check string "provider body" "rate limited" body
  | Ok _ | Error _ -> fail "expected typed HTTP 429"
;;

let test_unsupported () =
  let count_dispatch = Count_tokens_sync.create_dispatch () in
  Eio_main.run
  @@ fun env ->
  match
    Count_tokens_sync.measure_completion_request ~count_dispatch
      ~net:(Eio.Stdenv.net env)
      (completion_request (config ~kind:Provider_config.OpenAI_compat "not a URL"))
  with
  | Error
      (Count_tokens_sync.Input_count_failed
         (Count.Unsupported { protocol = Count.Anthropic_messages_count_tokens; model_id }))
    -> check bool "unsupported locally" false (Count_tokens_sync.was_dispatched count_dispatch);
       check string "model id" "input-count-fixture" model_id
  | Ok _ | Error _ -> fail "expected typed Unsupported before transport"
;;

let test_count_tokens_url () =
  check
    string
    "plain path"
    "https://api.anthropic.com/proxy/messages/count_tokens"
    (Count_tokens_sync.count_tokens_url (config "https://api.anthropic.com"));
  check
    string
    "query string preserved after inserted segment"
    "https://proxy.example/proxy/messages/count_tokens?api-version=2024-06"
    (Count_tokens_sync.count_tokens_url
       (config
          ~request_path:"/proxy/messages?api-version=2024-06"
          "https://proxy.example"))
;;

let suites =
  [ ( "request"
    , [ test_case "shared canonical projection" `Quick test_shared_projection
      ; test_case "Kimi shared canonical projection" `Quick test_kimi_shared_projection
      ; test_case "Anthropic tool result data stays inside legal nested blocks" `Quick
            test_anthropic_tool_result_content_projection
      ; test_case "Kimi tool result content remains unchanged" `Quick
            test_kimi_tool_result_content_unchanged
      ; test_case
            "anthropic strips top-level schema combinators"
            `Quick
            test_anthropic_strips_top_level_combinators
      ; test_case
            "Kimi keeps top-level schema combinators"
            `Quick
            test_kimi_keeps_top_level_combinators
      ; test_case
            "anthropic synthesizes type for combinator-only schema"
            `Quick
            test_anthropic_synthesizes_type_for_combinator_only_schema
      ] )
  ; ( "count transport"
    , [ test_case "native success" `Quick test_transport_success
      ; test_case "Kimi native success" `Quick test_kimi_transport_success
      ; test_case "typed HTTP error" `Quick test_transport_error
      ; test_case "Gemini countTokens transport" `Quick test_gemini_transport_success
      ; test_case
            "Gemini Vertex count body is top-level"
            `Quick
            test_gemini_vertex_count_body_is_top_level
      ; test_case "non-Anthropic unsupported" `Quick test_unsupported
      ; test_case "count-tokens URL insertion" `Quick test_count_tokens_url
      ] )
  ]
