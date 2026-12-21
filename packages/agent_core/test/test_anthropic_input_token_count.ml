open Alcotest
open Llm_provider
open Types
module Count = Input_token_count

let msg role content : message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
;;

let tool =
  `Assoc
    [ "name", `String "inspect"
    ; "description", `String "Inspect one artifact"
    ; ( "input_schema"
      , `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "path", `Assoc [ "type", `String "string" ] ]
          ] )
    ]
;;

let messages =
  [ msg
      User
      [ Text "Inspect this image"
      ; Image { media_type = "image/png"; source = Base64 "AAAA" }
      ]
  ; msg
      Assistant
      [ ToolUse
          { id = "tool-1"
          ; name = "inspect"
          ; input = `Assoc [ "path", `String "artifact.png" ]
          }
      ]
  ; msg
      User
      [ ToolResult
          { tool_use_id = "tool-1"
          ; content = "inspection complete"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks =
              Some
                [ Text "inspection complete"
                ; Image { media_type = "image/png"; source = Base64 "BBBB" }
                ]
          }
      ]
  ]
;;

let config
      ?(kind = Provider_config.Anthropic)
      ?(request_path = "/proxy/messages")
      ?max_context
      ?max_concurrent_requests
      ?model_capabilities_override
      base_url
  =
  Provider_config.make
    ~kind
    ~model_id:"input-count-fixture"
    ~base_url
    ~api_key:"test-key"
    ~headers:[ "Content-Type", "application/json"; "anthropic-version", "2023-06-01" ]
    ~request_path
    ~max_tokens:64
    ?max_context
    ~temperature:0.2
    ~top_p:0.8
    ~top_k:40
    ~system_prompt:"Count the exact projected input."
    ~cache_system_prompt:true
    (* Advisory, not forced. No catalog row names "input-count-fixture", so
       nothing declares it can take a forced choice and build_request refuses
       one before it serializes anything. [Any] reached the wire here only
       because supports_tool_choice_override asserted the capability from the
       config; that channel is gone. Both builders project this through the
       same [tool_choice_to_json], so the shared-field comparison below is
       unchanged, and [disable_parallel_tool_use] still nests in the object. *)
    ~tool_choice:Auto
    ~disable_parallel_tool_use:true
    ~response_format:(Types.JsonSchema (Types.Raw_schema (`Assoc [ "type", `String "object" ])))
    ?max_concurrent_requests
    ?model_capabilities_override
    ()
;;

(* The resolver is the only door onto a deadline, here as on the call path.
   Its rejection carries the operation, the parameter and the value it
   refused, so a fixture budget the resolver will not take says which suite
   and which number. *)
let deadline_of ~clock ~timeout_s =
  match
    Http_client.resolve_explicit_deadline
      ~operation:"test_anthropic_input_token_count"
      ~parameter:"timeout_s"
      ~clock
      ~timeout_s
  with
  | Ok deadline -> deadline
  | Error (Http_client.AcceptRejected { reason }) -> failwith reason
  | Error _ ->
    failwith "test_anthropic_input_token_count: the fixture deadline was refused for another reason"
;;

(* A window with no bound on it: the cases that use it are about what is
   measured and sent, not when the wait ends. *)

let unbounded_window : float Eio.Time.clock_ty Eio.Resource.t Deadline_window.t =
  Deadline_window.open_ (deadline_of ~clock:None ~timeout_s:None)
;;

(* The stage these measurements are ahead of, with no bound on it. *)
let unbounded_completion = Complete.Completion { call_window = unbounded_window }

let serialize_sync prepared =
  match Complete.admit_request_body ~stream:false prepared with
  | Ok serialized -> serialized
  | Error _ -> fail "request serialization admission failed"
;;

let kimi_config ?max_context base_url =
  { (config ~kind:Provider_config.Kimi ?max_context base_url) with response_format = Off }
;;

let response =
  { id = "prepared-response"
  ; model = "input-count-fixture"
  ; unreadable_tool_uses = []
  ; stop_reason = EndTurn
  ; content = [ Text "accepted" ]
  ; usage = None
  ; telemetry = None
  }
;;

(* The agent config that carries the provider config's prompt and sampling
   fields, so the request is built from the values the provider config holds. *)
let agent_config_of_provider (pc : Provider_config.t) : Agent_core.Types.agent_config =
  { (Agent_core.Types.default_config ~model:pc.model_id) with
    system_prompt = pc.system_prompt
  ; max_tokens = pc.max_tokens
  ; temperature = pc.temperature
  ; top_p = pc.top_p
  ; top_k = pc.top_k
  ; min_p = pc.min_p
  ; enable_thinking = pc.enable_thinking
  ; preserve_thinking = pc.preserve_thinking
  ; response_format = pc.response_format
  ; reasoning_effort = pc.reasoning_effort
  ; tool_choice = pc.tool_choice
  ; disable_parallel_tool_use = pc.disable_parallel_tool_use
  ; cache_system_prompt = pc.cache_system_prompt
  }
;;

let build_admission_agent
      ?(media_store = Agent_core.History.Memory_store.create ())
      ?model_input_projection
      ?body_timeout_s
      ?pre_dispatch_serialization_observer
      ~net
      ~provider_config
      ?transport
      ()
  =
  let options =
    { Agent_core.Agent.default_options with
      provider_config = Some provider_config
    ; body_timeout_s
    ; transport
    }
  in
  Agent_core.Agent.create
    ~net
    ~media_store
    ~config:(agent_config_of_provider provider_config)
    ~options
    ~context_fit_admission:Agent_core.Agent.Require_exact_fit
    ?model_input_projection
    ?pre_dispatch_serialization_observer
    ()
;;

let completion_request config : Llm_transport.completion_request =
  { config
  ; messages
  ; tools = [ tool ]
  ; admitted_http_body = None
  ; capture_id = Some "request-count-fixture"
  ; stream_metrics = Standalone_metrics
  ; observe_http_status = None
  ; observe_wire_chunk = None
  ; request_wire_observer = None
  ; stream_idle_timeout_s = None
  ; first_event_timeout_s = None
  ; body_timeout_s = None
  }
;;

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

let test_binding_controls_completion_only () =
  let cfg = Provider_config.make ~kind:Anthropic ~model_id:"claude-sonnet-5-5"
      ~base_url:"https://api.anthropic.com" ~api_key:"fixture" ~max_tokens:64
      ~enable_thinking:true () in
  let build cfg =
    Backend_anthropic.build_request_artifact_with_thinking_control
      ~anthropic_thinking_control:(Some Capabilities.Anthropic_adaptive_between_tools)
      ~config:cfg ~messages:[msg User [Text "hello"]] ()
    |> Result.get_ok |> Backend_anthropic.request_payload
  in
  let body = build cfg in
  let open Yojson.Safe.Util in
  check string "adaptive requests recover only invalid thinking" "drop_block"
    (Yojson.Safe.from_string body |> member "thinking" |> member "block_binding"
     |> member "prefix_mismatch_behavior" |> to_string);
  let headers = Backend_anthropic.request_headers ~body
      ["Anthropic-Beta", "existing-beta"; "x-test", "retained"] in
  check (option string) "existing beta retained with required beta"
    (Some "existing-beta,thinking-binding-controls-2026-08-01")
    (List.assoc_opt "anthropic-beta" headers);
  let without_switch =
    Env_parse.with_env Backend_anthropic.drop_block_env_var "false" (fun () ->
      build cfg)
  in
  check bool "measurement switch withholds block_binding" false
    (List.mem_assoc "block_binding"
       (Yojson.Safe.from_string without_switch |> member "thinking" |> to_assoc));
  check (option string) "no binding beta without block_binding"
    (Some "existing-beta")
    (List.assoc_opt "Anthropic-Beta"
       (Backend_anthropic.request_headers ~body:without_switch
          ["Anthropic-Beta", "existing-beta"]));
  let disabled = build {cfg with enable_thinking = Some false; reasoning_effort = None} in
  check bool "between_tools does not send forbidden binding" false
    (List.mem_assoc "block_binding"
       (Yojson.Safe.from_string disabled |> member "thinking" |> to_assoc));
  let count = Backend_anthropic.build_count_tokens_request
      ~config:{cfg with enable_thinking = None} ~messages:[msg User [Text "hello"]] () in
  check (list (pair string string)) "count request adds no beta" []
    (Backend_anthropic.request_headers ~body:count [])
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

(* Nothing listens on loopback port 1, so a request sent there never reaches
   a server. *)
let unreachable_base_url = "http://127.0.0.1:1"

let fresh_port () =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt socket Unix.SO_REUSEADDR true;
  Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname socket with
    | Unix.ADDR_INET (_, port) -> port
    | _ -> fail "loopback socket did not expose a TCP port"
  in
  Unix.close socket;
  port
;;

let with_mock_env ?response_delay_s ~status ~response f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let port = fresh_port () in
  let captured, resolve_captured = Eio.Promise.create () in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    Eio.Promise.resolve
      resolve_captured
      (Cohttp.Request.uri request |> Uri.path, Cohttp.Request.headers request, body);
    Option.iter (Eio.Time.sleep clock) response_delay_s;
    Cohttp_eio.Server.respond_string ~status ~body:response ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  let result = f ~sw ~net ~clock ~base_url in
  result, Eio.Promise.await captured
;;

let with_mock ~status ~response f =
  with_mock_env ~status ~response (fun ~sw ~net ~clock:_ ~base_url ->
    f ~sw ~net ~base_url)
;;

let admitted_anthropic_stream_response =
  "event: message_start\n\
   data: \
   {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"input-count-fixture\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0}}}\n\n\
   event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n\
   event: content_block_delta\n\
   data: \
   {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"accepted\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":0}\n\n\
   event: message_delta\n\
   data: \
   {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":1}}\n\n\
   event: message_stop\n\
   data: {\"type\":\"message_stop\"}\n\n"
;;

let admitted_anthropic_sync_response =
  {|{"id":"msg-1","type":"message","role":"assistant","model":"input-count-fixture","content":[{"type":"text","text":"accepted"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":1}}|}
;;

(* The count endpoint answers [count_of] of the counted body. The completion
   endpoint keeps the last body it received and answers that it accepted. *)
let serve_admitted ~sw ~net ~count_of ~on_count ~stream =
  let port = fresh_port () in
  let completion_body = ref None in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let path = Cohttp.Request.uri request |> Uri.path in
    if String.ends_with ~suffix:"/count_tokens" path
    then (
      on_count body;
      Cohttp_eio.Server.respond_string ~status:`OK
        ~body:(Printf.sprintf {|{"input_tokens":%d}|} (count_of body)) ())
    else (
      completion_body := Some body;
      let headers =
        if stream
        then Cohttp.Header.of_list [ "content-type", "text/event-stream" ]
        else Cohttp.Header.init ()
      in
      let response =
        if stream
        then admitted_anthropic_stream_response
        else admitted_anthropic_sync_response
      in
      Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:response ())
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port, completion_body
;;

let with_admitted_http_mock
      ?(input_tokens = 10)
      ?(count_of = fun (_ : string) -> input_tokens)
      ?(on_count = fun _ -> ())
      ~stream
      f
  =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let base_url, completion_body = serve_admitted ~sw ~net ~count_of ~on_count ~stream in
  let result = f ~sw ~net ~base_url in
  result, !completion_body
;;

let check_pre_dispatch_serialization ~label ~body observations =
  match List.rev observations with
  | [ observation ] ->
    check
      bool
      (label ^ " phase")
      true
      (observation.Request_wire_observer.phase
       = Request_wire_observer.Pre_dispatch_serialization);
    check int (label ^ " body bytes") (String.length body) observation.body_bytes;
    check
      string
      (label ^ " body digest")
      Agent_core_sha256.(to_hex (digest_string body))
      observation.body_sha256
  | observations -> failf "%s observer called %d times" label (List.length observations)
;;

let test_serialized_message_rows ~stream () =
  let observations = ref [] in
  let input_binding = ref None in
  let context origin text = { (msg User [ Text text ]) with origin } in
  let repeated = msg User [ Text "repeated user text" ] in
  let inputs config =
    let source =
      match Reasoning_dialect.reasoning_source_for_provider_config config with
      | Ok source -> source
      | Error detail -> fail detail
    in
    let with_unbound_reasoning content =
      let reasoning = Thinking { signature = Some "fixture-signature"; content = "plan" } in
      let message = msg Assistant (reasoning :: content) in
      { message with metadata = Reasoning_source.metadata source }
    in
    [ repeated
    ; context Historical_system_context "spent context"
    ; repeated
    ; context Historical_system_context "context before discarded assistant"
    ; with_unbound_reasoning []
    ; msg User [ Text "next user text" ]
    ; context System_context "placed context"
    ; with_unbound_reasoning
        [ ToolUse { id = "tool-1"; name = "inspect"; input = `Assoc [] } ]
    ; msg Tool
        [ ToolResult
            { tool_use_id = "tool-1"; content = "tool result"; outcome = Tool_succeeded
            ; json = None; content_blocks = None } ]
    ; context Tool_result_followup "tool follow-up"
    ; { (msg User []) with origin = Tool_result_followup }
    ; msg User [ Text "latest user text" ]
    ; msg Assistant []
    ]
  in
  let outcome, completion_body =
    with_admitted_http_mock ~stream
    @@ fun ~sw ~net ~base_url ->
    let model_capabilities_override =
      { Capabilities.anthropic_capabilities with
        reasoning_replay_override = Force_turn_scoped_system_context_preserve_always }
    in
    let config = config ~model_capabilities_override base_url in
    let inputs = inputs config in
    let request_wire_observer observation =
      observations := observation :: !observations;
      let equal_observation =
        Request_wire_observer.observation_to_yojson observation
        |> Request_wire_observer.observation_of_yojson
        |> Result.get_ok
      in
      input_binding := Some
        ( Request_wire_observer.matches_input observation inputs
        , Request_wire_observer.matches_input observation (List.map Fun.id inputs)
        , Request_wire_observer.matches_input equal_observation inputs );
      Ok ()
    in
    let serialized =
      match Complete.prepare_request ~config ~messages:inputs ~tools:[ tool ] ()
            |> Complete.admit_request_body ~stream with
      | Ok serialized -> serialized
      | Error _ -> fail "could not serialize the fixture"
    in
    let outcome =
      if stream
      then Complete.complete_stream_serialized ~sw ~net serialized
             ~request_wire_observer ~on_event:(fun _ -> ()) ()
      else Complete.complete_serialized ~sw ~net serialized ~request_wire_observer ()
    in
    check bool "binding ends with the observer callback" false
      (List.exists (fun observation -> Request_wire_observer.matches_input observation inputs)
        !observations);
    outcome
  in
  (match outcome.Completion_outcome.result with
   | Ok _ -> ()
   | Error _ -> fail "the mock did not return a completion");
  let body = match completion_body with
    | Some body -> body
    | None -> fail "serialized request never reached the server"
  in
  check_pre_dispatch_serialization ~label:"wire occurrence" ~body !observations;
  check bool "only the callback's actual observation and selected input bind" true
    (!input_binding = Some (true, false, false));
  let open Yojson.Safe.Util in
  let rows = Yojson.Safe.from_string body |> member "messages" |> to_list in
  check int "serialized row count" 7 (List.length rows);
  check bool "identical messages occupy separate rows" true
    (List.nth rows 0 = List.nth rows 1);
  check string "context was lowered to provider system role" "system"
    (List.nth rows 3 |> member "role" |> to_string);
  let block_types index =
    List.nth rows index |> member "content" |> to_list
    |> List.map (fun block -> member "type" block |> to_string)
  in
  check (list string) "discarding reasoning keeps the rest of the row"
    [ "tool_use" ] (block_types 4);
  check (list string) "tool result and follow-up share one row"
    [ "tool_result"; "text" ] (block_types 5);
  match !observations with
  | [ { Request_wire_observer.message_rows = Some receipt; _ } ] ->
    check int "all input occurrences" 13 receipt.input_message_count;
    check (list (list int)) "serialized row ancestry"
      [ [ 0 ]; [ 2 ]; [ 5 ]; [ 6 ]; [ 7 ]; [ 8; 9 ]; [ 11 ] ]
      receipt.source_indices_by_wire_row
  | _ -> fail "missing occurrence metadata for the dispatched body"
;;

let thinking_catalog anthropic_thinking_control =
  let contents =
    Printf.sprintf
      {|
[[models]]
model_id = "frozen-catalog-model"
base = "anthropic"
anthropic_thinking_control = "%s"
max_context_tokens = 512
max_output_tokens = 64
|}
      anthropic_thinking_control
  in
  match Model_catalog.of_toml_string ~source:"frozen admitted body test" contents with
  | Ok catalog -> catalog
  | Error detail -> fail detail
;;

let with_preserved_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Llm_provider.Catalog_snapshot.publish previous) f
;;

let request_policy_catalog ~model_id ~base ~max_output_tokens ~replay ~thinking =
  let contents = Printf.sprintf
      {|[[models]]
model_id = "%s"
base = "%s"
max_context_tokens = 512
max_output_tokens = %d
reasoning_replay = "%s"
%s
|} model_id base max_output_tokens replay thinking in
  match Model_catalog.of_toml_string ~source:"request policy freeze test" contents with
  | Ok catalog -> catalog
  | Error detail -> fail detail
;;

let test_policy_is_frozen_before_measurement ~stream () =
  with_preserved_catalog @@ fun () ->
  let catalog_a = request_policy_catalog ~model_id:"frozen-catalog-model" ~base:"anthropic"
      ~max_output_tokens:64 ~replay:"preserve_always"
      ~thinking:{|anthropic_thinking_control = "adaptive_default"|} in
  let catalog_b = request_policy_catalog ~model_id:"frozen-catalog-model" ~base:"anthropic"
      ~max_output_tokens:16 ~replay:"no_replay"
      ~thinking:{|anthropic_thinking_control = "always_adaptive"|} in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog_a)) ~providers:(None)));
  let counted = ref None in
  let (result, expected_source), dispatched =
    with_admitted_http_mock ~stream ~on_count:(fun body -> counted := Some body)
    @@ fun ~sw ~net ~base_url ->
    let cfg = { (config ~max_context:512 base_url) with model_id = "frozen-catalog-model"
      ; enable_thinking = Some true; response_format = Off } in
    let expected_source = Reasoning_dialect.reasoning_source_for_provider_config cfg |> Result.get_ok in
    let prepared = Complete.prepare_request ~config:cfg ~messages () in
    let serialized = Complete.admit_request_body ~stream prepared |> Result.get_ok in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog_b)) ~providers:(None)));
    let fresh_source = Reasoning_dialect.reasoning_source_for_provider_config cfg |> Result.get_ok in
    check bool "catalog change really changes the unfrozen replay contract" false
      (Types.Reasoning_source.equal expected_source fresh_source);
    let next_stage = if stream then Complete.Stream
        { admission_window = unbounded_window; first_event_timeout_s = None }
      else unbounded_completion in
    let measured = Complete.measure_request ~sw ~net ~next_stage serialized |> Result.get_ok in
    let admitted = Complete.admit_request ~now_unix_s:0 ~max_context_tokens:512 measured |> Result.get_ok in
    check int "count reserves the generation's original output ceiling" 64
      (Complete.admitted_fit admitted).reserved_output_tokens;
    let result = if stream then
        (Complete.complete_stream_admitted ~sw ~net admitted ~admission_window:unbounded_window
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      else (Complete.complete_admitted ~sw ~net admitted ~call_window:unbounded_window ()).Llm_provider.Completion_outcome.result in
    result, expected_source
  in
  let response = match result with Ok response -> response | Error _ -> fail "frozen request failed" in
  let actual_source = Option.bind response.telemetry (fun telemetry -> telemetry.reasoning_source) in
  check bool "response carries the request's original reasoning source" true
    (match actual_source with Some source -> Types.Reasoning_source.equal source expected_source | None -> false);
  let open Yojson.Safe.Util in
  let counted = Option.get !counted |> Yojson.Safe.from_string in
  let dispatched = Option.get dispatched |> Yojson.Safe.from_string in
  check bool "count and generation keep the same original thinking policy" true
    (member "thinking" counted = `Assoc [ "type", `String "adaptive" ]
     && member "thinking" counted = member "thinking" dispatched);
  check int "frozen generation keeps its original max_tokens" 64
    (member "max_tokens" dispatched |> to_int)
;;

let test_catalog_reload_cannot_underreserve_output () =
  with_preserved_catalog @@ fun () ->
  let catalog ceiling = request_policy_catalog ~model_id:"frozen-catalog-model" ~base:"anthropic"
      ~max_output_tokens:ceiling ~replay:"preserve_always" ~thinking:"" in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 64))) ~providers:(None)));
  let (), dispatched = with_admitted_http_mock ~stream:false ~input_tokens:480
    @@ fun ~sw ~net ~base_url ->
    let cfg = { (config ~max_context:512 base_url) with model_id = "frozen-catalog-model"; response_format = Off } in
    let serialized = Complete.prepare_request ~config:cfg ~messages () |> serialize_sync in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 16))) ~providers:(None)));
    let measured = Complete.measure_request ~sw ~net ~next_stage:unbounded_completion serialized |> Result.get_ok in
    match Complete.admit_request ~now_unix_s:0 ~max_context_tokens:512 measured with
    | Error (Complete.Context_window_exceeded fit) ->
      check int "input count" 480 fit.input_tokens;
      check int "the output reservation remains 64, not the new 16" 64 fit.reserved_output_tokens
    | Error _ -> fail "unexpected admission rejection"
    | Ok _ -> fail "480 input plus frozen 64 output exceeds 512" in
  check bool "the oversized request is never dispatched" true (dispatched = None)
;;

let test_response_policy_survives_catalog_reload ~stream () =
  with_preserved_catalog @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  List.iter (fun kind ->
    List.iter (fun known ->
      List.iter (fun override ->
        let base = match kind with
          | Provider_config.Anthropic -> "anthropic" | Kimi -> "kimi"
          | OpenAI_compat -> "openai_chat" | Ollama -> "ollama"
          | Gemini -> "gemini" | Glm -> "glm" in
        let catalog ~known ~replay ~context =
          let model = if known then "policy-response-model" else "unrelated-model" in
          let thinking = match kind with
            | Provider_config.Anthropic -> {|anthropic_thinking_control = "adaptive_default"|}
            | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> "" in
          let contents = Printf.sprintf {|[[models]]
model_id = "%s"
provider_name = "policy-response-provider"
base = "%s"
max_context_tokens = %d
max_output_tokens = 64
reasoning_replay = "%s"
%s
|} model base context replay thinking in
          match Model_catalog.of_toml_string ~source:"response policy freeze test" contents with
          | Ok catalog -> catalog | Error detail -> fail detail in
        let original = catalog ~known ~replay:"preserve_always" ~context:512 in
        let replacement = catalog ~known:(not known) ~replay:"no_replay" ~context:1024 in
        (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (original)) ~providers:(None)));
        let declared = { (Capabilities.capabilities_of_kind kind) with
          max_context_tokens = Some 256; max_output_tokens = Some 48 } in
        let cfg = Provider_config.make ~kind ~provider_id:"policy-response-provider"
            ~model_id:"policy-response-model" ~base_url:"https://provider.invalid"
            ~max_tokens:48 ~reasoning_uncontrolled:true
            ?model_capabilities_override:(if override then Some declared else None) () in
        let expected_capabilities = Provider_config.capabilities_for_config_model cfg in
        let expected_thinking = Provider_config.anthropic_thinking_control cfg in
        let expected_context = Option.bind expected_capabilities (fun caps -> caps.Capabilities.max_context_tokens) in
        let expected_source = Reasoning_dialect.reasoning_source_for_provider_config cfg |> Result.get_ok in
        let invoke (request : Llm_transport.completion_request) =
          (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (replacement)) ~providers:(None)));
          check bool "prepared lookup preserves presence and absence" true
            (Provider_config.capabilities_for_config_model request.config = expected_capabilities);
          check bool "prepared thinking policy preserves presence and absence" true
            (Provider_config.anthropic_thinking_control request.config = expected_thinking);
          check bool "caller override stays explicit" true
            (request.config.model_capabilities_override = cfg.model_capabilities_override);
          check bool "freezing a matching request is idempotent" true
            (Provider_config.freeze_for_request request.config == request.config);
          let other_kind = match kind with
            | Provider_config.Anthropic -> Provider_config.Kimi
            | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> Provider_config.Anthropic in
          List.iter (fun (rebound, fresh) ->
            check bool "a different kind, provider or model does not inherit the old lookup" true
              (Provider_config.capabilities_for_config_model rebound
               = Provider_config.capabilities_for_config_model fresh))
            [ ({ request.config with model_id = "other-model" }, { cfg with model_id = "other-model" })
            ; ({ request.config with provider_id = Some "other-provider" }, { cfg with provider_id = Some "other-provider" })
            ; ({ request.config with kind = other_kind }, { cfg with kind = other_kind }) ];
          Ok response
        in
        let transport : Llm_transport.t =
          Llm_provider.Llm_transport.custom ({ complete_sync = (fun request -> { response = invoke request; latency_ms = None })
          ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ request -> invoke request) }) in
        let result = if stream then
            (Complete.complete_stream ~sw ~net ~transport ~config:cfg
              ~messages:[msg User [Text "hello"]] ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
          else (Complete.complete ~sw ~net ~transport ~config:cfg ~messages:[msg User [Text "hello"]] ()).Llm_provider.Completion_outcome.result in
        let result = match result with Ok result -> result | Error _ -> fail "injected completion failed" in
        let telemetry = match result.telemetry with Some telemetry -> telemetry | None -> fail "response has no telemetry" in
        check (option int) "response retains the prepared context declaration"
          expected_context telemetry.effective_context_window;
        check bool "response reasoning source belongs to the prepared policy" true
          (match telemetry.reasoning_source with
           | Some source -> Types.Reasoning_source.equal expected_source source
           | None -> false)) [false;true]) [false;true])
    Provider_config.all_provider_kinds
;;

let test_admitted_body_is_frozen_across_catalog_mutation () =
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous_catalog)
    (fun () ->
       (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((thinking_catalog "adaptive_default"))) ~providers:(None)));
       let observations = ref [] in
       let (result, admitted_evidence, fresh_serialization), completion_body =
         with_admitted_http_mock ~stream:false
         @@ fun ~sw ~net ~base_url ->
         let cfg =
           { (config ~max_context:512 base_url) with
             model_id = "frozen-catalog-model"
           ; enable_thinking = Some true
           ; tool_choice = Some Auto
           ; response_format = Off
           }
         in
         let prepared = Complete.prepare_request ~config:cfg ~messages () in
         let admitted_evidence =
           match
             Complete.inspect_serialized_request ~stream:false ~config:cfg ~messages ()
           with
           | Ok evidence -> evidence
           | Error (Http_client.AcceptRejected { reason }) -> fail reason
           | Error _ -> fail "initial frozen-body serialization failed"
         in
         let serialized =
           match Complete.admit_request_body ~stream:false prepared with
           | Ok serialized -> serialized
           | Error (Http_client.AcceptRejected { reason }) -> fail reason
           | Error _ -> fail "initial frozen-body admission failed"
         in
         let measured = Complete.measure_request ~sw ~net ~next_stage:unbounded_completion serialized |> Result.get_ok in
         let admitted =
           Complete.admit_request ~now_unix_s:0 ~max_context_tokens:512 measured
           |> Result.get_ok
         in
         (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((thinking_catalog "always_adaptive"))) ~providers:(None)));
         let fresh_serialization =
           Complete.inspect_serialized_request ~stream:false ~config:cfg ~messages ()
         in
         let result =
           (Complete.complete_admitted
             ~sw
             ~net
             ~request_wire_observer:(fun observation ->
               observations := observation :: !observations;
               Ok ())
             admitted
             ~call_window:unbounded_window
             ()).Llm_provider.Completion_outcome.result
         in
         result, admitted_evidence, fresh_serialization
       in
       (* The mutation has to change something, or freezing the body proves
          nothing. It used to change validity: a manual_budget row carrying a
          thinking_budget became an error under always_adaptive. #34801 removed
          budgets, so the mutation now changes the body instead --
          always_adaptive omits the thinking field adaptive_default emits. That
          difference is what makes the digest check below meaningful. *)
       (match fresh_serialization with
        | Error _ ->
          fail "catalog mutation broke fresh serialization instead of changing it"
        | Ok fresh ->
          check
            bool
            "catalog mutation changes what a fresh serialization would send"
            false
            (String.equal
               fresh.Request_wire_observer.body_sha256
               admitted_evidence.Request_wire_observer.body_sha256));
       (match result with
        | Ok _ -> ()
        | Error _ -> fail "frozen admitted body was reserialized before dispatch");
       match completion_body with
       | None -> fail "frozen admitted body did not reach completion dispatch"
       | Some body ->
         check
           int
           "frozen admission bytes"
           admitted_evidence.Request_wire_observer.body_bytes
           (String.length body);
         check
           string
           "frozen admission digest"
           admitted_evidence.body_sha256
           Agent_core_sha256.(to_hex (digest_string body));
         check_pre_dispatch_serialization
           ~label:"frozen admitted body"
           ~body
           !observations)
;;

let test_transport_success () =
  let result, (path, headers, body) =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    Count_tokens_sync.measure_completion_request
      ~sw
      ~net
      (completion_request (config base_url))
  in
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

(* Gemini counts through models/{model}:countTokens with the whole
   generateContent body wrapped as generateContentRequest, so the count is of
   the request the dispatch sends (system instruction and tools included). *)
let gemini_config ?(model_id = "input-count-fixture") base_url =
  Provider_config.make
    ~kind:Provider_config.Gemini
    ~model_id
    ~base_url
    ~api_key:"test-key"
    ~max_context:512
    ~system_prompt:"Count the exact projected input."
    ()
;;

(* Text only: the count must reach the mock server, which waits for one
   request. The image and tool-result fixtures above are Anthropic-shaped
   cases; the Gemini wire for them is covered by test_backend_gemini. *)
let gemini_messages = [ msg User [ Text "Inspect artifact.png" ] ]

(* Built before any server waits on a request, so a body the builder refuses
   fails here with its reason instead of leaving the mock waiting. *)
let gemini_body_or_fail config =
  match
    Count_tokens_sync.gemini_count_tokens_body ~config ~messages:gemini_messages ~tools:[ tool ]
  with
  | Ok body -> body
  | Error (Http_client.AcceptRejected { reason }) -> fail ("Gemini count body refused: " ^ reason)
  | Error _ -> fail "Gemini count body refused before dispatch"
;;

let test_gemini_transport_success () =
  ignore (gemini_body_or_fail (gemini_config "https://generativelanguage.googleapis.com/v1beta"));
  let result, (path, headers, body) =
    with_mock ~status:`OK ~response:{|{"totalTokens":91}|}
    @@ fun ~sw ~net ~base_url ->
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
        ~sw
        ~net
        { (completion_request config) with messages = gemini_messages }
    with
    | Ok _ as ok -> ok
    | Error (Count_tokens_sync.Input_count_failed (Count.Transport (Http_client.AcceptRejected { reason }))) ->
      fail ("Gemini count refused before dispatch: " ^ reason)
    | Error (Count_tokens_sync.Input_count_failed (Count.Unsupported _)) ->
      fail "Gemini count reported Unsupported"
    | Error (Count_tokens_sync.Output_token_resolution_failed _) ->
      fail "Gemini output-token receipt failed before dispatch"
    | Error _ as error -> error
  in
  (match result with
   | Ok measurement ->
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

let test_gemini_admission_selects_exact_fit () =
  check
    bool
    "Gemini is measured before dispatch"
    true
    (Count_tokens_sync.supports_completion_request_measurement
       (gemini_config "https://generativelanguage.googleapis.com/v1beta"))
;;

let test_kimi_transport_success () =
  let result, (path, headers, body) =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = kimi_config base_url in
    Count_tokens_sync.measure_completion_request ~sw ~net (completion_request cfg)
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

let test_prepared_measure_admit_dispatch () =
  let (result, fit, dispatched), _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = config ~max_context:512 base_url in
    let prepared =
      Complete.prepare_request
        ~config:cfg
        ~messages
        ~tools:[ tool ]
        ~trace_context:[ "x-agent-core-trace", "prepared-ssot" ]
        ()
    in
    let measured =
      match Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) with
      | Ok measured -> measured
      | Error _ -> fail "expected prepared request measurement"
    in
    let max_context_tokens =
      match Complete.resolve_context_limit prepared with
      | Ok limit -> limit
      | Error _ -> fail "expected resolved context limit"
    in
    let admitted =
      match Complete.admit_request ~now_unix_s:0 ~max_context_tokens measured with
      | Ok admitted -> admitted
      | Error _ -> fail "expected prepared request admission"
    in
    let fit = Complete.admitted_fit admitted in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun request ->
            dispatched := Some request;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      })
    in
    let result =
      (Complete.complete_admitted ~sw ~net ~transport admitted ~call_window:unbounded_window ()).Llm_provider.Completion_outcome.result
    in
    result, fit, !dispatched
  in
  (match result with
   | Ok actual ->
     check string "response" "accepted" (Types.visible_text_of_response actual)
   | Error _ -> fail "expected admitted dispatch success");
  check int "measured input" 321 fit.Complete.input_tokens;
  check int "reserved output" 64 fit.reserved_output_tokens;
  check int "declared context" 512 fit.max_context_tokens;
  match dispatched with
  | None -> fail "admitted request was not dispatched"
  | Some request ->
    check string "same model" "input-count-fixture" request.config.model_id;
    check int "same messages" (List.length messages) (List.length request.messages);
    check int "same tools" 1 (List.length request.tools);
    check
      (option string)
      "same trace projection"
      (Some "prepared-ssot")
      (List.assoc_opt "x-agent-core-trace" request.config.headers)
;;

let test_prepared_context_overflow_is_typed () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":500}|}
    @@ fun ~sw ~net ~base_url ->
    let prepared =
      Complete.prepare_request
        ~config:(config ~max_context:512 base_url)
        ~messages
        ~tools:[ tool ]
        ()
    in
    match Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) with
    | Error _ -> fail "expected prepared request measurement"
    | Ok measured ->
      (match Complete.resolve_context_limit prepared with
       | Error _ -> fail "expected resolved context limit"
       | Ok max_context_tokens ->
         Complete.admit_request ~now_unix_s:0 ~max_context_tokens measured)
  in
  match result with
  | Error
      (Complete.Context_window_exceeded
         { input_tokens = 500; reserved_output_tokens = 64; max_context_tokens = 512 }) ->
    ()
  | Ok _ | Error _ -> fail "expected typed prepared context overflow"
;;

let test_prepared_admission_resolves_catalog_context_limit () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = { (config base_url) with model_id = "claude-sonnet-5" } in
    let expected =
      Option.bind (Provider_config.capabilities_for_config_model cfg) (fun capabilities ->
        capabilities.Capabilities.max_context_tokens)
      |> Option.get
    in
    let prepared = Complete.prepare_request ~config:cfg ~messages ~tools:[ tool ] () in
    let measured =
      Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) |> Result.get_ok
    in
    let max_context_tokens = Complete.resolve_context_limit prepared |> Result.get_ok in
    Complete.admit_request ~now_unix_s:0 ~max_context_tokens measured, expected
  in
  match result with
  | Error _, _ -> fail "catalog-backed context admission unexpectedly failed"
  | Ok admitted, expected ->
    check
      int
      "catalog context is the admission limit"
      expected
      (Complete.admitted_fit admitted).max_context_tokens
;;

(* Loopback server that counts every request it receives into [posts] and,
   unlike [with_mock], never awaits a captured promise. That makes it safe to
   drive code that is expected to issue no request at all: a zero-request run
   cannot block on an unresolved promise. In these fixtures the only server-bound
   request the code under test can make is the [/count_tokens] measurement (the
   completion itself uses the injected [transport], not the network), so [posts]
   observes the number of [/count_tokens] round-trips. *)
let with_post_counter f =
  let posts = Atomic.make 0 in
  let result =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let port = fresh_port () in
    let handler _conn _request body =
      ignore (Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) : string);
      Atomic.incr posts;
      Cohttp_eio.Server.respond_string ~status:`OK ~body:{|{"input_tokens":321}|} ()
    in
    let socket =
      Eio.Net.listen
        net
        ~sw
        ~backlog:4
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
    f ~sw ~net ~base_url
  in
  result, Atomic.get posts
;;

(* Transport that flips [dispatched] if the completion is ever dispatched. An
   unknown context limit must fail admission before either path runs. *)
let dispatch_tripwire dispatched =
  Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
      (fun _ ->
        dispatched := true;
        { Llm_transport.response = Ok response; latency_ms = None })
  ; complete_stream =
      (fun ?on_telemetry:_ ~on_event:_ _ ->
        dispatched := true;
        Ok response)
  })
;;

let serving_constraint ?expires_at_unix_s () =
  let source_kind =
    match expires_at_unix_s with
    | Some _ -> Serving_constraint.Probe
    | None -> Serving_constraint.Declaration
  in
  Serving_constraint.make
    ~source_kind
    ~source_ref:"probe://incident/2793"
    ~checked_at_unix_s:0
    ~confidence:Serving_constraint.High
    ?expires_at_unix_s
    ~accepted_through:524298
    ~rejected_from:524299
    ()
  |> Result.get_ok
;;

let constrained_capabilities base constraint_ =
  { base with Capabilities.serving_constraint = Some constraint_ }
;;

let run_constrained_anthropic_count input_tokens =
  let response = Printf.sprintf {|{"input_tokens":%d}|} input_tokens in
  with_mock ~status:`OK ~response
  @@ fun ~sw ~net ~base_url ->
  let provider_config =
    config
      ~max_context:1048576
      ~model_capabilities_override:
        (constrained_capabilities
           Capabilities.anthropic_capabilities
           (serving_constraint ()))
      base_url
  in
  let dispatched = ref false in
  let transport = dispatch_tripwire dispatched in
  let result =
    Agent_core.Agent.run
      ~sw
      (build_admission_agent ~net ~provider_config ~transport ())
      "same exact provider request"
  in
  result, !dispatched
;;

let test_serving_constraint_uses_exact_provider_count () =
  let (accepted, accepted_dispatched), (_, _, accepted_body) =
    run_constrained_anthropic_count 524298
  in
  let (rejected, rejected_dispatched), (_, _, rejected_body) =
    run_constrained_anthropic_count 524299
  in
  check
    string
    "the measured provider request is byte-identical"
    accepted_body
    rejected_body;
  (match accepted with
   | Ok _ -> check bool "accepted observation dispatches" true accepted_dispatched
   | Error error -> fail (Agent_core.Error.to_string error));
  match rejected with
  | Error
      (Agent_core.Error.Api
         (Retry.InputCapacity
            { reason =
                Retry.Serving_constraint_rejected
                  (Serving_constraint.Input_rejected
                     { input_tokens = 524299
                     ; accepted_through = 524298
                     ; rejected_from = 524299
                     })
            ; _
            })) ->
    check bool "rejected observation is zero-dispatch" false rejected_dispatched
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "rejected exact token observation was dispatched"
;;

let test_stale_serving_constraint_fails_before_measurement () =
  let dispatched = ref false in
  let result, posts =
    with_post_counter
    @@ fun ~sw ~net ~base_url ->
    let provider_config =
      config
        ~max_context:1048576
        ~model_capabilities_override:
          (constrained_capabilities
             Capabilities.anthropic_capabilities
             (serving_constraint ~expires_at_unix_s:1 ()))
        base_url
    in
    Agent_core.Agent.run
      ~sw
      (build_admission_agent
         ~net
         ~provider_config
         ~transport:(dispatch_tripwire dispatched)
         ())
      "stale evidence"
  in
  (match result with
   | Error
       (Agent_core.Error.Api
          (Retry.InputCapacity
             { reason =
                 Retry.Serving_constraint_rejected (Serving_constraint.Evidence_expired _)
             ; _
             })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "stale serving evidence was admitted");
  check int "stale evidence makes no count request" 0 posts;
  check bool "stale evidence makes no completion request" false !dispatched
;;

let test_serving_evidence_at_admission ~stream () =
  let valid = 0 and expires = 1 in
  let run ~after_body ~after_count ~expected_counts ~expect_completion =
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock (float_of_int valid);
    let counted = ref 0 in
    let on_count _ =
      incr counted;
      Eio_mock.Clock.set_time clock (float_of_int after_count)
    in
    let serialization_executor : Agent_core.Agent.serialization_executor =
      { run = (fun serialize ->
          let value = serialize () in
          Eio_mock.Clock.set_time clock (float_of_int after_body);
          value) }
    in
    let result, sent =
      with_admitted_http_mock ~stream ~on_count
      @@ fun ~sw ~net ~base_url ->
      let pc =
        config ~max_context:1048576
          ~model_capabilities_override:
            (constrained_capabilities Capabilities.anthropic_capabilities
               (serving_constraint ~expires_at_unix_s:expires ()))
          base_url
      in
      let agent =
        Agent_core.Agent.create ~net ~serialization_executor
          ~media_store:(Agent_core.History.Memory_store.create ())
          ~config:(agent_config_of_provider pc)
          ~options:{ Agent_core.Agent.default_options with provider_config = Some pc }
          ~context_fit_admission:Agent_core.Agent.Require_exact_fit ()
      in
      if stream then Agent_core.Agent.run_stream ~sw ~clock ~on_event:ignore agent "measure"
      else Agent_core.Agent.run ~sw ~clock agent "measure"
    in
    check int "count requests" expected_counts !counted;
    check bool "completion requested" expect_completion (Option.is_some sent);
    match result with
    | Ok _ when expect_completion -> ()
    | Error (Agent_core.Error.Api
               (Retry.InputCapacity
                  { reason = Retry.Serving_constraint_rejected
                      (Serving_constraint.Evidence_expired { now_unix_s; expires_at_unix_s }); _ }))
      when not expect_completion ->
      check int "evidence expired exactly at admission" expires now_unix_s;
      check int "original expiry retained" expires expires_at_unix_s
    | Error e -> fail (Agent_core.Error.to_string e)
    | Ok _ -> fail "completed on expired evidence"
  in
  run ~after_body:valid ~after_count:valid ~expected_counts:1 ~expect_completion:true;
  run ~after_body:valid ~after_count:expires ~expected_counts:1 ~expect_completion:false;
  run ~after_body:expires ~after_count:expires ~expected_counts:0 ~expect_completion:false
;;

let test_unmeasurable_constraint_fails_typed_without_dispatch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let dispatched = ref false in
  let provider_config =
    { (config
         ~kind:Provider_config.OpenAI_compat
         ~max_context:1048576
         ~model_capabilities_override:
           (constrained_capabilities
              Capabilities.openai_compat_chat_capabilities
              (serving_constraint ()))
         "not-used")
      with
      response_format = Off
    }
  in
  let result =
    Agent_core.Agent.run
      ~sw
      (build_admission_agent
         ~net:(Eio.Stdenv.net env)
         ~provider_config
         ~transport:(dispatch_tripwire dispatched)
         ())
      "provider-native measurement is unavailable"
  in
  (match result with
   | Error
       (Agent_core.Error.Api
          (Retry.InputCapacity { reason = Retry.Token_measurement_unavailable _; _ })) ->
     ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "unmeasurable constrained request was dispatched");
  check bool "unmeasurable constraint is zero-dispatch" false !dispatched
;;

(* Regression for #2678: [Pipeline_stage_route.dispatch_sync] /
   [dispatch_stream] resolve the context limit (pure, no network) before they
   [measure_request] (the [/count_tokens] POST), so a pre-knowable
   [Context_limit_unknown] surfaces without a wasted round-trip.

   These two tests drive the REAL production dispatch path via
   [Agent_core.Agent.run] / [Agent_core.Agent.run_stream] (both route through
   [Pipeline_stage_route]); they do NOT reconstruct the resolve/measure/admit
   sequence inline. That is what makes them guard the production ordering: the
   model has no catalog row and the config carries no [~max_context], so resolve
   fails, and with the shipped order no request reaches the server ([posts] = 0)
   and the tripwire transport never dispatches.

   Counterfactual: revert the order in [Pipeline_stage_route] so [measure_request]
   runs before [resolve_context_limit]. The measurement then POSTs to
   [/count_tokens] before the (still failing) resolve, [posts] reaches 1, and the
   [posts = 0] assertion goes red. The typed error is identical in both orders
   (resolve fails either way), so [posts] is the discriminating observation for
   the reorder. The sync and stream cases guard the two independent call sites
   the production fix touched. *)
let expect_unknown_limit_failure label result =
  match result with
  | Error
      (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field = "max_context"; _ }))
    -> ()
  | Error error -> fail (label ^ ": " ^ Agent_core.Error.to_string error)
  | Ok _ -> fail (label ^ ": expected unknown-context-limit failure before measurement")
;;

let test_resolve_before_measure_skips_count_roundtrip () =
  let dispatched = ref false in
  let result, posts =
    with_post_counter
    @@ fun ~sw ~net ~base_url ->
    let agent =
      build_admission_agent
        ~net
        ~provider_config:(config base_url)
        ~transport:(dispatch_tripwire dispatched)
        ()
    in
    Agent_core.Agent.run ~sw agent "resolve before measuring"
  in
  expect_unknown_limit_failure "sync" result;
  check bool "unknown limit must not dispatch (sync)" false !dispatched;
  check int "no /count_tokens round-trip for an unknown limit (sync)" 0 posts
;;

let test_resolve_before_measure_skips_count_roundtrip_stream () =
  let dispatched = ref false in
  let result, posts =
    with_post_counter
    @@ fun ~sw ~net ~base_url ->
    let agent =
      build_admission_agent
        ~net
        ~provider_config:(config base_url)
        ~transport:(dispatch_tripwire dispatched)
        ()
    in
    Agent_core.Agent.run_stream
      ~sw
      ~on_event:(fun _ -> ())
      agent
      "resolve before measuring"
  in
  expect_unknown_limit_failure "stream" result;
  check bool "unknown limit must not dispatch (stream)" false !dispatched;
  check int "no /count_tokens round-trip for an unknown limit (stream)" 0 posts
;;

let test_serialization_admission_validates_before_io () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let cfg =
    config ~request_path:"/v1/responses" ~max_concurrent_requests:0 unreachable_base_url
  in
  let prepared = Complete.prepare_request ~config:cfg ~messages ~tools:[ tool ] () in
  match Complete.admit_request_body ~stream:false prepared with
  | Error (Http_client.AcceptRejected { reason = detail }) ->
    check bool "validation identifies local config" true (String.length detail > 0);
    check
      bool
      "invalid request never creates an admission lane"
      true
      (Option.is_none (Provider_admission.snapshot_for ~config:cfg))
  | Ok _ | Error _ -> fail "invalid prepared request must fail before provider I/O"
;;

let test_measurement_uses_provider_admission () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = config ~max_context:512 ~max_concurrent_requests:1 base_url in
    let prepared = Complete.prepare_request ~config:cfg ~messages ~tools:[ tool ] () in
    let result = Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) in
    result, Provider_admission.snapshot_for ~config:cfg
  in
  match result with
  | Error _, _ -> fail "admitted measurement unexpectedly failed"
  | Ok _, None -> fail "measurement bypassed provider admission"
  | Ok _, Some snapshot ->
    check int "declared measurement bound" 1 snapshot.Slot_scheduler.max_slots;
    check int "measurement permit returned" 0 snapshot.active
;;

let test_agent_route_uses_prepared_admission () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun request ->
            dispatched := Some request;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ request ->
            dispatched := Some request;
            Ok response)
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run ~sw agent "measure this exact turn" in
    result, !dispatched
  in
  match result with
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok actual, None ->
    check string "response" "accepted" (Types.visible_text_of_response actual);
    fail "Agent route did not dispatch the admitted request"
  | Ok actual, Some request ->
    check string "response" "accepted" (Types.visible_text_of_response actual);
    check string "agent dispatch model" "input-count-fixture" request.config.model_id;
    check int "agent dispatch messages" 1 (List.length request.messages)
;;

let test_agent_stream_route_uses_prepared_admission () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ request ->
            dispatched := Some request;
            Ok response)
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "stream" in
    result, !dispatched
  in
  match result with
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, None -> fail "Agent stream route did not dispatch the admitted request"
  | Ok actual, Some request ->
    check string "stream response" "accepted" (Types.visible_text_of_response actual);
    check string "stream dispatch model" "input-count-fixture" request.config.model_id;
    check int "stream dispatch messages" 1 (List.length request.messages)
;;

let run_admitted_agent_observer ~stream =
  let observations = ref [] in
  let (result, observations), completion_body =
    with_admitted_http_mock ~stream
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let agent =
      build_admission_agent
        ~net
        ~provider_config
        ~pre_dispatch_serialization_observer:(fun observation ->
          observations := observation :: !observations;
          Ok ())
        ()
    in
    let result =
      if stream
      then
        Agent_core.Agent.run_stream
          ~sw
          ~on_event:(fun _ -> ())
          agent
          "observe admitted stream serialization"
      else Agent_core.Agent.run ~sw agent "observe admitted sync serialization"
    in
    result, !observations
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  match completion_body with
  | None -> fail "admitted Agent path did not reach completion dispatch"
  | Some body -> body, observations
;;

let test_agent_admitted_sync_observer_sees_dispatched_body () =
  let body, observations = run_admitted_agent_observer ~stream:false in
  check_pre_dispatch_serialization ~label:"Agent.run admitted" ~body observations
;;

let test_agent_admitted_stream_observer_sees_dispatched_body () =
  let body, observations = run_admitted_agent_observer ~stream:true in
  check_pre_dispatch_serialization ~label:"Agent.run_stream admitted" ~body observations
;;

let test_agent_projection_is_shared_by_measurement_and_dispatch () =
  let projection_calls = ref 0 in
  let (result, dispatched), (_, _, measured_body) =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun request ->
            dispatched := Some request;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      })
    in
    let hydrated = msg User [ Text "hydrated artifact payload" ] in
    let media_store = Agent_core.History.Memory_store.create () in
    let agent =
      build_admission_agent
        ~media_store
        ~net
        ~provider_config
        ~transport
        ~model_input_projection:(fun history ->
          incr projection_calls;
          match Agent_core.History.to_wire_messages media_store history with
          | Ok provider_messages ->
            Ok (Agent_core.Agent.one_request (provider_messages @ [ hydrated ]))
          | Error error -> Error (Agent_core.Error.Media error))
        ()
    in
    let result = Agent_core.Agent.run ~sw agent "canonical input" in
    result, !dispatched
  in
  match result, dispatched with
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, None -> fail "projected request was not dispatched"
  | Ok _, Some request ->
    check int "projection is applied exactly once" 1 !projection_calls;
    check int "dispatch receives projected messages" 2 (List.length request.messages);
    check
      string
      "measurement and dispatch share exact request"
      (Backend_anthropic.build_count_tokens_request
         ~config:request.config
         ~messages:request.messages
         ~tools:request.tools
         ())
      measured_body
;;

let run_failing_projection projection =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let provider_config = config ~max_context:512 unreachable_base_url in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
    })
  in
  let agent =
    build_admission_agent
      ~net:(Eio.Stdenv.net env)
      ~provider_config
      ~transport
      ~model_input_projection:projection
      ()
  in
  Agent_core.Agent.run ~sw agent "canonical input"
;;

(* The projection's own error reaches the caller unchanged. It used to be
   rewrapped as [HookExecutionFailed { hook_name = "model_input_projection" }],
   which renamed whatever the projection had decided -- a per-candidate
   capacity bound became a hook defect -- and nothing ever read the hook name
   back. *)
let check_projection_failure expected = function
  | Error error ->
    check string "the projection's own error survives" expected
      (Agent_core.Error.to_string error)
  | Ok _ -> fail "failed projection must abort the turn"
;;

let test_agent_projection_failure_passes_its_own_error_through () =
  let refusal =
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow
         { message = "artifact unavailable"; limit = None })
  in
  run_failing_projection (fun _ -> Error refusal)
  |> check_projection_failure (Agent_core.Error.to_string refusal)
;;

let test_agent_projection_exception_is_typed () =
  let exception_ = Failure "projection exploded" in
  run_failing_projection (fun _ -> raise exception_)
  |> check_projection_failure
       (Agent_core.Error.to_string
          (Agent_core.Error.Internal (Printexc.to_string exception_)))
;;

(* In-run narrower requests. Every request carries one marker message. The
   count endpoint measures a request whose marker says too-large past the
   512-token limit and any other request at 10 tokens. *)
let contains ~sub text =
  let sub_length = String.length sub in
  let rec from index =
    index + sub_length <= String.length text
    && (String.equal (String.sub text index sub_length) sub || from (index + 1))
  in
  from 0
;;

let measured_by_marker body = if contains ~sub:"too-large" body then 1000 else 10

let narrowing_projection ~media_store ~asked ~first narrower history =
  Agent_core.History.to_wire_messages media_store history
  |> Result.map_error (fun error -> Agent_core.Error.Media error)
  |> Result.map (fun provider_messages ->
    let marked marker = provider_messages @ [ msg User [ Text marker ] ] in
    { Agent_core.Agent.request = marked first
    ; narrower =
        List.mapi
          (fun index narrow refusal ->
             asked := (index, refusal) :: !asked;
             Result.map (Option.map marked) (narrow refusal))
          narrower
    })
;;

let run_narrowing ?(count_of = measured_by_marker) ~stream narrower =
  let asked = ref [] in
  let counted = ref 0 in
  let observations = ref [] in
  let result, completion_body =
    with_admitted_http_mock
      ~stream
      ~count_of:(fun body ->
        incr counted;
        count_of body)
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let media_store = Agent_core.History.Memory_store.create () in
    let agent =
      build_admission_agent
        ~media_store
        ~net
        ~provider_config
        ~model_input_projection:
          (narrowing_projection ~media_store ~asked ~first:"first-request-too-large" narrower)
        ~pre_dispatch_serialization_observer:(fun observation ->
          observations := observation :: !observations;
          Ok ())
        ()
    in
    if stream
    then Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "narrow the request"
    else Agent_core.Agent.run ~sw agent "narrow the request"
  in
  result, completion_body, List.rev !asked, !counted, !observations
;;

let is_size_refusal_before_sending = function
  | Agent_core.Error.Api (Retry.ContextOverflow { limit = Some 512; _ }) -> true
  | _ -> false
;;

let test_the_first_request_that_fits_is_the_one_sent ~stream () =
  let result, completion_body, asked, counted, observations =
    run_narrowing
      ~stream
      [ (fun _ -> Ok (Some "second-request-too-large"))
      ; (fun _ -> Ok (Some "third-request-fits"))
      ; (fun _ -> fail "a narrower request after the accepted one was asked")
      ]
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check (list int) "narrower requests are asked front to back until one fits" [ 0; 1 ]
    (List.map fst asked);
  check bool "each step receives the refusal made before sending" true
    (List.for_all (fun (_, refusal) -> is_size_refusal_before_sending refusal) asked);
  check int "every compared request is measured once" 3 counted;
  match completion_body with
  | None -> fail "the request that fits was not sent"
  | Some body ->
    check bool "the third request is the one sent" true
      (contains ~sub:"third-request-fits" body);
    check bool "no refused request is sent" false (contains ~sub:"too-large" body);
    check_pre_dispatch_serialization ~label:"narrowed route" ~body observations
;;

let test_a_step_without_a_request_passes_the_refusal_on () =
  let result, completion_body, asked, counted, _observations =
    run_narrowing
      ~stream:false
      [ (fun _ -> Ok None); (fun _ -> Ok (Some "third-request-fits")) ]
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  (match asked with
   | [ (0, first); (1, second) ] ->
     check bool "the next step receives the same refusal" true (first == second)
   | _ -> fail "both steps were expected, in order");
  check int "a step without a request measures nothing" 2 counted;
  check bool "the request that fits is sent" true
    (match completion_body with
     | Some body -> contains ~sub:"third-request-fits" body
     | None -> false)
;;

let test_the_last_refusal_ends_the_turn_when_requests_run_out () =
  let result, completion_body, asked, counted, observations =
    run_narrowing ~stream:false [ (fun _ -> Ok (Some "second-request-too-large")) ]
  in
  (match result with
   | Error error when is_size_refusal_before_sending error -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "no request fits, so the turn must end");
  check (list int) "the one narrower request is asked" [ 0 ] (List.map fst asked);
  check int "both requests are measured" 2 counted;
  check bool "nothing is sent" true (Option.is_none completion_body);
  check int "nothing is dispatched" 0 (List.length observations)
;;

let test_a_failed_step_ends_the_turn_with_its_own_error () =
  let failure = Agent_core.Error.Internal "narrower request unavailable" in
  let result, completion_body, asked, counted, _observations =
    run_narrowing
      ~stream:false
      [ (fun _ -> Error failure); (fun _ -> Ok (Some "third-request-fits")) ]
  in
  (match result with
   | Error error ->
     check string "the step's own error ends the turn"
       (Agent_core.Error.to_string failure)
       (Agent_core.Error.to_string error)
   | Ok _ -> fail "a failed step must end the turn");
  check (list int) "no step after the failed one is asked" [ 0 ] (List.map fst asked);
  check int "only the first request is measured" 1 counted;
  check bool "nothing is sent" true (Option.is_none completion_body)
;;

(* A narrower request that cannot be measured is no request: the turn ends
   with the refusal before it, as it would without narrower requests. The
   count endpoint answers a negative count for it, which the count parser
   refuses. *)
let test_an_unmeasurable_narrower_request_leaves_the_refusal_before_it () =
  let unmeasurable body =
    if contains ~sub:"unmeasurable" body then -1 else measured_by_marker body
  in
  let result, completion_body, asked, counted, observations =
    run_narrowing
      ~count_of:unmeasurable
      ~stream:false
      [ (fun _ -> Ok (Some "second-request-unmeasurable"))
      ; (fun _ -> fail "a step after the unmeasurable request was asked")
      ]
  in
  (match result with
   | Error error when is_size_refusal_before_sending error -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "an unmeasurable narrower request must not be sent");
  check (list int) "only the step before it is asked" [ 0 ] (List.map fst asked);
  check int "both requests are counted" 2 counted;
  check bool "nothing is sent" true (Option.is_none completion_body);
  check int "nothing is dispatched" 0 (List.length observations)
;;

(* A non-size provider refusal of a sent request is not a size refusal: no
   narrower request is asked. *)
let test_a_provider_refusal_asks_no_narrower_request () =
  let asked = ref [] in
  let (result, sent), _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":10}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let media_store = Agent_core.History.Memory_store.create () in
    let sent = ref 0 in
    let transport =
      Llm_provider.Llm_transport.custom
        { Llm_transport.complete_sync =
            (fun _ ->
              incr sent;
              { Llm_transport.response =
                  Error
                    (Http_client.HttpError
                       { code = 500
                       ; body = Http_client.Received "upstream internal error"
                       ; retry_after_header = None
                       })
              ; latency_ms = Some 1
              })
        ; complete_stream =
            (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
        }
    in
    let agent =
      build_admission_agent
        ~media_store
        ~net
        ~provider_config
        ~transport
        ~model_input_projection:
          (narrowing_projection ~media_store ~asked ~first:"first-request-fits"
             [ (fun _ -> Ok (Some "second-request-fits")) ])
        ()
    in
    let result = Agent_core.Agent.run ~sw agent "the provider refuses" in
    result, !sent
  in
  (match result with
   | Error (Agent_core.Error.Api (Retry.ServerError { status = 500; _ })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "a provider refusal must end the turn");
  check int "the request is sent once" 1 sent;
  check int "a non-size provider refusal asks no narrower request" 0 (List.length !asked)
;;

(* P0-1a: even when count_tokens passes on an exact-fit provider, a
   pre-generation HTTP ContextOverflow invokes narrower requests cleanly. *)
let test_exact_fit_http_overflow_triggers_narrower () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let counted = ref 0 in
  let net = Eio.Stdenv.net env in
  let base_url, _completion_body =
    serve_admitted
      ~sw
      ~net
      ~count_of:(fun _ -> 10)
      ~on_count:(fun _ -> incr counted)
      ~stream:false
  in
  let provider_config = config ~max_context:512 base_url in
  let media_store = Agent_core.History.Memory_store.create () in
  let sent = ref 0 in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ ->
            incr sent;
            if !sent = 1
            then
              { Llm_transport.response =
                  Error
                    (Http_client.ProviderFailure
                       { kind = Http_client.Context_overflow { limit = Some 512 }
                       ; message = "prompt exceeded limit despite count_tokens"
                       })
              ; latency_ms = Some 1
              }
            else { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      }
  in
  let agent =
    build_admission_agent
      ~media_store
      ~net
      ~provider_config
      ~transport
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-request-fits"
           [ (fun _ -> Ok (Some "second-request-narrowed")) ])
      ()
  in
  let result = Agent_core.Agent.run ~sw agent "exact-fit overflow recovers" in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "both initial and narrowed requests were counted" 2 !counted;
  check int "both initial and narrowed requests were sent" 2 !sent;
  check int "narrower was consulted once after HTTP overflow" 1 (List.length !asked)
;;

let body_only_provider_config ~stream =
  let caps =
    { Capabilities.default_capabilities with
      supports_native_streaming = stream
    }
  in
  Provider_config.make
    ~kind:Provider_config.OpenAI_compat
    ~model_id:"body-only-narrower-fixture"
    ~base_url:"https://api.example.test"
    ~api_key:"test-key"
    ~request_path:"/v1/chat/completions"
    ~max_tokens:64
    ~max_context:512
    ~model_capabilities_override:caps
    ()
;;

(* P0-1a: Body_only providers (OpenAI-compat/OpenRouter/Gemini/GLM/Ollama)
   map pre-generation HTTP ContextOverflow and 413 Request_body_refused_by_provider
   to Does_not_fit and invoke prep.narrower on both sync and stream routes. *)
let test_body_only_http_size_refusal_triggers_narrower ~stream http_error () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let provider_config = body_only_provider_config ~stream in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ ->
            incr sent;
            if !sent = 1
            then { Llm_transport.response = Error http_error; latency_ms = Some 1 }
            else { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ ->
            incr sent;
            if !sent = 1 then Error http_error else Ok response)
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-body-too-large"
           [ (fun _ -> Ok (Some "second-body-fits")) ])
      ()
  in
  let result =
    if stream
    then Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "narrow body-only"
    else Agent_core.Agent.run ~sw agent "narrow body-only"
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "initial refused request plus narrowed request" 2 !sent;
  check int "narrower invoked once" 1 (List.length !asked)
;;

(* P0-1a: a streaming ContextOverflow AFTER emitting a stream event must NOT
   invoke narrower (post-generation / post-effect boundary). *)
let test_stream_overflow_after_event_asks_no_narrower () =
  let start = MessageStart { id = "started"; model = "mock"; usage = None } in
  let delta = ContentBlockDelta { index = 0; delta = TextDelta "partial generated output" } in
  let delivered = ref [] in
  let on_event event =
    delivered := event :: !delivered;
    if event = start then failwith "listener failed on the buffered header"
  in
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let provider_config = body_only_provider_config ~stream:true in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ -> fail "unexpected sync dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event _ ->
            incr sent;
            on_event start;
            on_event delta;
            Error
              (Http_client.ProviderFailure
                 { kind = Http_client.Context_overflow { limit = Some 512 }
                 ; message = "overflow after stream began"
                 }))
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-stream-body"
           [ (fun _ -> Ok (Some "second-stream-body")) ])
      ()
  in
  (match Agent_core.Agent.run_stream ~sw ~on_event agent "partial stream" with
   | Error (Agent_core.Error.Api (Retry.ContextOverflow _)) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "post-event overflow unexpectedly succeeded");
  check int "stream was attempted once" 1 !sent;
  check bool "header and first generated delta both reached the listener" true
    (List.filter (fun e -> e = start || e = delta) (List.rev !delivered) = [start; delta]);
  check int "no narrower asked after stream event emitted" 0 (List.length !asked)
;;

(* P0-9 + #244: Complete_stream emits Types.Connected before body bytes (and may
   emit Ping / MessageStart / MessageDelta / MessageStop / SSEError on an
   HTTP-200 pre-generation overflow). Those pre-generation frames must NOT flip
   event_emitted, and Attempt #1's terminal/error frames must be buffered and
   discarded when Attempt #2 succeeds so downstream stream bridges stay clean. *)
let test_stream_overflow_after_connected_invokes_narrower () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let delivered = ref [] in
  let provider_config = body_only_provider_config ~stream:true in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ -> fail "unexpected sync dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event _ ->
            incr sent;
            on_event Types.Connected;
            if !sent = 1
            then (
              on_event Types.Ping;
              on_event
                (Types.MessageStart
                   { id = "empty-overflow"; model = "body-only-narrower-fixture"; usage = None });
              on_event
                (Types.MessageDelta
                   { stop_reason = Some Types.ContextWindowExceeded; usage = None });
              on_event Types.MessageStop;
              on_event
                (Types.SSEError
                   { message = "prompt is too long"
                   ; error_type = Some "invalid_request_error"
                   ; provider_status = None
                   ; report = Types.Provider_stated
                   ; raw = {|{"error":{"message":"prompt is too long"}}|}
                   });
              Error
                (Http_client.ProviderFailure
                   { kind = Http_client.Context_overflow { limit = Some 512 }
                   ; message = "prompt is too long"
                   }))
            else (
              on_event
                (Types.MessageStart
                   { id = "attempt-2-ok"; model = "body-only-narrower-fixture"; usage = None });
              on_event
                (Types.ContentBlockStart
                   { index = 0; content_type = "text"; tool_id = None; tool_name = None });
              on_event
                (Types.ContentBlockDelta
                   { index = 0; delta = Types.TextDelta "narrowed-answer" });
              on_event (Types.ContentBlockStop { index = 0 });
              on_event (Types.MessageDelta { stop_reason = Some Types.EndTurn; usage = None });
              on_event Types.MessageStop;
              Ok response))
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-stream-too-large"
           [ (fun _ -> Ok (Some "second-stream-fits")) ])
      ()
  in
  (match
     Agent_core.Agent.run_stream
       ~sw
       ~on_event:(fun ev -> delivered := ev :: !delivered)
       agent
       "connected pre-gen overflow"
   with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "initial refused stream plus narrowed stream dispatched" 2 !sent;
  check int "narrower invoked once despite Types.Connected/Ping/SSEError" 1 (List.length !asked);
  let events = List.rev !delivered in
  check bool "Attempt #1 MessageStart was NOT delivered" false
    (List.exists (function Types.MessageStart { id = "empty-overflow"; _ } -> true | _ -> false) events);
  check bool "Attempt #1 ContextWindowExceeded MessageDelta was NOT delivered" false
    (List.exists (function Types.MessageDelta { stop_reason = Some Types.ContextWindowExceeded; _ } -> true | _ -> false) events);
  check bool "Attempt #1 SSEError was NOT delivered" false
    (List.exists (function Types.SSEError _ -> true | _ -> false) events);
  let attempt2_tags =
    List.filter_map
      (function
        | Types.MessageStart { id; _ } -> Some ("start:" ^ id)
        | Types.ContentBlockStart _ -> Some "block_start"
        | Types.ContentBlockDelta { delta = Types.TextDelta s; _ } -> Some ("delta:" ^ s)
        | Types.ContentBlockStop _ -> Some "block_stop"
        | Types.MessageDelta { stop_reason = Some Types.EndTurn; _ } -> Some "end_turn"
        | Types.MessageStop -> Some "stop"
        | _ -> None)
      events
  in
  check (list string) "Attempt #2 frames delivered cleanly in exact order"
    [ "start:attempt-2-ok"; "block_start"; "delta:narrowed-answer"; "block_stop"; "end_turn"; "stop" ]
    attempt2_tags
;;

(* #244: When narrowing is exhausted (or terminates via identical body), the
   buffered pre-generation refusal frames from the answering attempt ARE
   flushed in exact order to on_event. *)
let test_stream_buffered_refusal_events_flushed_when_narrowing_exhausted () =
  let run_case ~listener ~narrower_steps =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let asked = ref [] in
    let sent = ref 0 in
    let delivered = ref [] in
    let provider_config = body_only_provider_config ~stream:true in
    let media_store = Agent_core.History.Memory_store.create () in
    let transport =
      Llm_provider.Llm_transport.custom
        { Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
        ; complete_stream =
            (fun ?on_telemetry:_ ~on_event _ ->
              incr sent;
              on_event Types.Connected;
              on_event
                (Types.MessageStart
                   { id = "refused-1"; model = "body-only-narrower-fixture"; usage = None });
              on_event
                (Types.SSEError
                   { message = "prompt is too long"
                   ; error_type = Some "invalid_request_error"
                   ; provider_status = None
                   ; report = Types.Provider_stated
                   ; raw = {|{"error":{"message":"prompt is too long"}}|}
                   });
              Error
                (Http_client.ProviderFailure
                   { kind = Http_client.Context_overflow { limit = Some 512 }
                   ; message = "prompt is too long"
                   }))
        }
    in
    let agent =
      Agent_core.Agent.create
        ~net:(Eio.Stdenv.net env)
        ~media_store
        ~config:(agent_config_of_provider provider_config)
        ~options:
          { Agent_core.Agent.default_options with
            provider_config = Some provider_config
          ; transport = Some transport
          }
        ~context_fit_admission:Agent_core.Agent.Body_only
        ~model_input_projection:
          (narrowing_projection ~media_store ~asked ~first:"unchanged-body" narrower_steps)
        ()
    in
    (match
       Agent_core.Agent.run_stream
         ~sw
         ~on_event:(fun ev ->
           delivered := ev :: !delivered;
           match ev with MessageStart _ -> listener () | _ -> ())
         agent
         "exhausted refusal flush"
     with
     | Error (Agent_core.Error.Api (Retry.ContextOverflow _)) -> ()
     | Error error -> fail (Agent_core.Error.to_string error)
     | Ok _ -> fail "exhausted refusal unexpectedly succeeded");
    check int "only Attempt #1 was sent" 1 !sent;
    let tags =
      List.filter_map
        (function
          | Types.Connected -> Some "connected"
          | Types.MessageStart { id; _ } -> Some ("start:" ^ id)
          | Types.SSEError { message; _ } -> Some ("sse_error:" ^ message)
          | _ -> None)
        (List.rev !delivered)
    in
    check (list string) "buffered refusal frames flushed in exact order"
      [ "connected"; "start:refused-1"; "sse_error:prompt is too long" ]
      tags
  in
  List.iter (fun listener ->
    run_case ~listener ~narrower_steps:[ (fun _ -> Ok None) ];
    run_case ~listener ~narrower_steps:[ (fun _ -> Ok (Some "unchanged-body")) ])
    [ ignore; (fun () -> failwith "listener failed on the buffered header") ];
  let exception Cancel_header in
  (match run_case ~listener:(fun () -> raise (Eio.Cancel.Cancelled Cancel_header)) ~narrower_steps:[] with
   | exception Eio.Cancel.Cancelled Cancel_header -> ()
   | () -> fail "cancellation did not reach the caller")
;;

(* P0-1a: identical serialized body from narrower terminates immediately without
   resending to the provider (infinite narrowing loop guard). *)
let test_identical_narrower_body_terminates_immediately () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let provider_config = body_only_provider_config ~stream:false in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ ->
            incr sent;
            { Llm_transport.response =
                Error
                  (Http_client.ProviderFailure
                     { kind = Http_client.Context_overflow { limit = Some 512 }
                     ; message = "still too large"
                     })
            ; latency_ms = Some 1
            })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"unchanged-body-marker"
           [ (fun _ -> Ok (Some "unchanged-body-marker"))
           ; (fun _ -> fail "narrowing continued after identical body")
           ])
      ()
  in
  (match Agent_core.Agent.run ~sw agent "identical body guard" with
   | Error (Agent_core.Error.Api (Retry.ContextOverflow _)) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "identical-body refusal unexpectedly succeeded");
  check int "identical narrower body was never resent" 1 !sent;
  check int "first narrower was asked once then terminated" 1 (List.length !asked)
;;

module Projection = Agent_core.Agent.Execution_projection

let with_recorded_requests run =
  let exception Finished in
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let runtime =
      match
        Agent_core.Agent.create_execution_runtime
          ~sw
          ~domain_mgr:(Eio.Stdenv.domain_mgr env)
          ~domain_count:1
      with
      | Ok runtime -> runtime
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    let native_path = Filename.temp_file "agent_core-narrowed-request-" ".dir" in
    Sys.remove native_path;
    let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
    Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
    Fun.protect
      ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
      (fun () ->
         let locator = ref None in
         let execution_store =
           Agent_core.Agent.execution_store
             ~runtime
             ~dir
             ~on_scope_ready:(fun exact ->
               locator := Some exact;
               Ok ())
             ()
         in
         let check_request = run ~sw ~net ~execution_store in
         let projection_value = function
           | Ok value -> value
           | Error error -> fail (Projection.error_to_string error)
         in
         let locator =
           match !locator with
           | Some locator -> locator
           | None -> fail "the run has no durable scope locator"
         in
         let projection =
           projection_value (Agent_core.Agent.open_execution_projection ~runtime ~dir locator)
         in
         check_request (projection_value (Projection.provider_requests projection ())));
    Eio.Switch.fail sw Finished
  with
  | Finished -> ()
;;

let with_recorded_request run =
  with_recorded_requests
  @@ fun ~sw ~net ~execution_store ->
  let check_request = run ~sw ~net ~execution_store in
  function
  | [ { Projection.ordinal = 0; provenance = Some provenance; _ } ] -> check_request provenance
  | requests ->
    failf "expected one provider attempt with request evidence, got %d rows" (List.length requests)
;;

let test_buffered_listener_failure_cannot_reopen_retry ~fail_diagnostic () =
  with_recorded_requests
  @@ fun ~sw ~net ~execution_store ->
  let module Agent = Agent_core.Agent in
  let pc = body_only_provider_config ~stream:true in
  let calls = ref 0 and lookups = ref 0 and approvals = ref 0 in
  let lookup =
    Agent_core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
      (fun _ ->
         incr lookups;
         Ok { Agent_core.Types.content = "saved"; content_blocks = None; _meta = None })
  in
  let start = MessageStart { id = "partial"; model = pc.model_id; usage = None } in
  let delta = ContentBlockDelta { index = 0; delta = TextDelta "published" } in
  let transport =
    Llm_transport.custom
      { complete_sync = (fun _ -> fail "expected a stream")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event _ ->
             incr calls;
             match !calls with
             | 1 -> Ok { response with stop_reason = StopToolUse;
                         content = [ ToolUse { id = "use"; name = "lookup"; input = `Assoc [] } ] }
             | 2 ->
               on_event start;
               on_event delta;
               Error (Http_client.NetworkError { kind = Connection_reset; message = "lost" })
             | _ -> Ok response)
      }
  in
  let agent =
    Agent.create ~net ~tools:[lookup] ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(agent_config_of_provider pc)
      ~options:{ Agent.default_options with provider_config = Some pc; transport = Some transport }
      ~context_fit_admission:Agent.Body_only ()
  in
  let seen = ref [] in
  let lost = ref false in
  let failures = Diag.delivery_failure_count () in
  let diagnostic _ ~ctx:_ _ =
    if fail_diagnostic && !seen = [start] && not !lost then (
      lost := true;
      failwith "diagnostic sink failed")
  in
  let on_event frame =
    if frame = start || frame = delta then seen := frame :: !seen;
    if frame = start then failwith "header observer failed"
  in
  let result =
    Diag.with_sink diagnostic @@ fun () ->
    Agent.Advanced.run_blocks ~sw ~execution_store ~api_strategy:(Agent.Stream { on_event; on_telemetry = None })
      ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
      ~allow_model_retry:(fun ~turn:_ -> incr approvals; true)
      agent [ Text "look up a value" ]
  in
  check bool "listener diagnostic fault exercised" fail_diagnostic !lost;
  check int "failed diagnostic deliveries" (if fail_diagnostic then 1 else 0)
    (Diag.delivery_failure_count () - failures);
  check int "one tool round" 1 !lookups;
  check int "no retry approval after generated content" 0 !approvals;
  check int "the second request was not replayed" 2 !calls;
  check bool "the consumer received the first delta once" true (List.rev !seen = [start; delta]);
  (match result with
   | Error (Agent_core.Error.Api (Retry.NetworkError { kind = Connection_reset; _ })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "partial response retried");
  fun requests -> check int "two durable provider attempts" 2 (List.length requests)
;;

(* When the third of three requests fits, the turn's journal keeps one
   provider attempt, ordinal 0, and the request that attempt records is the
   third, the one sent. *)
let test_the_one_provider_attempt_records_the_request_sent () =
  with_recorded_request
  @@ fun ~sw ~net ~execution_store ->
  let base_url, completion_body =
    serve_admitted ~sw ~net ~count_of:measured_by_marker ~on_count:ignore ~stream:false
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let agent =
    build_admission_agent
      ~media_store
      ~net
      ~provider_config:(config ~max_context:512 base_url)
      ~model_input_projection:
        (narrowing_projection
           ~media_store
           ~asked:(ref [])
           ~first:"first-request-too-large"
           [ (fun _ -> Ok (Some "second-request-too-large"))
           ; (fun _ -> Ok (Some "third-request-fits"))
           ])
      ()
  in
  (match Agent_core.Agent.run ~sw ~execution_store agent "narrow the request" with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  let body =
    match !completion_body with
    | Some body -> body
    | None -> fail "the request that fits was not sent"
  in
  check bool "the third request is the one sent" true
    (contains ~sub:"third-request-fits" body);
  function
  | Completion_outcome.Serialized request ->
    check string "the attempt records the request it sent"
      Agent_core_sha256.(to_hex (digest_string body)) request.body_sha256
  | (Completion_outcome.Not_serialized | Cache_reused _ | External_unobserved
    | Interrupted_unobserved) as provenance ->
    failf "unexpected request evidence %a" Completion_outcome.pp_request_provenance provenance
;;

let test_failed_narrowing_keeps_transport_evidence ~stream ~observed () =
  with_recorded_request
  @@ fun ~sw ~net ~execution_store ->
  let pc = body_only_provider_config ~stream in
  let calls = ref 0 and asked = ref [] and frames = ref [] in
  let sent = ref None in
  let answer request result =
    incr calls;
    let outcome =
      if observed then (
        match Llm_transport.admitted_http_body_of_request request with
        | Some body ->
          Completion_outcome.after_serialization ~request:body.serialized_request result
        | None -> fail "the transport received no admitted body")
      else Completion_outcome.external_unobserved result
    in
    sent := Some outcome.request_provenance;
    outcome
  in
  let refused =
    Error (Http_client.HttpError
             { code = 413; body = Http_client.Received "too large"; retry_after_header = None })
  in
  let refused_frame = MessageStart { id = "refused"; model = pc.model_id; usage = None } in
  let transport =
    { Llm_transport.invoke_sync = (fun request ->
        if stream then fail "expected a stream";
        answer request { Llm_transport.response = refused; latency_ms = None })
    ; invoke_stream = (fun ?on_telemetry:_ ~on_event request ->
        if not stream then fail "expected a synchronous request";
        on_event refused_frame;
        answer request refused)
    }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let failure = Agent_core.Error.Internal "narrower request unavailable" in
  let agent =
    Agent_core.Agent.create ~net ~media_store ~config:(agent_config_of_provider pc)
      ~options:{ Agent_core.Agent.default_options with provider_config = Some pc; transport = Some transport }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"initial body"
           [ (fun _ -> Error failure); (fun _ -> fail "called a step after failure") ])
      ()
  in
  let result =
    if stream then Agent_core.Agent.run_stream ~sw ~execution_store
        ~on_event:(fun frame -> frames := frame :: !frames) agent "go"
    else Agent_core.Agent.run ~sw ~execution_store agent "go"
  in
  check bool "step error answers" true (result = Error failure);
  check int "one transport call" 1 !calls;
  check (list int) "one step" [ 0 ] (List.map fst !asked);
  check bool "earlier refusal is superseded by the step error" false (List.mem refused_frame !frames);
  fun recorded ->
    let evidence =
      testable Completion_outcome.pp_request_provenance Completion_outcome.equal_request_provenance
    in
    check (option evidence) "the journal keeps the original request evidence" !sent (Some recorded)
;;

let test_agent_count_preflight_uses_completion_timeout () =
  let (result, dispatched), _captured =
    with_mock_env ~response_delay_s:1.0 ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~clock ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref false in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ ->
            dispatched := true;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      })
    in
    let agent =
      build_admission_agent ~body_timeout_s:0.02 ~net ~provider_config ~transport ()
    in
    let result = Agent_core.Agent.run ~sw ~clock agent "bounded count preflight" in
    result, !dispatched
  in
  match result, dispatched with
  (* The phase this pins is Wall_clock, not Http_operation. What the test is about is
     unchanged — the preflight is bounded by the completion timeout and no completion
     dispatch happens — but the label for a body_timeout_s breach moved, and the
     codebase's own definitions say the new one is the accurate label:
     http_client.mli:64-65 documents Wall_clock as the "whole operation wall-clock
     deadline", http_client.ml:895-897 documents Http_operation as the connect/headers
     phase and contrasts it explicitly with the body phase, and the breach reports
     "body_timeout_s total deadline exceeded". Http_operation for a body deadline was
     the older, contradictory labelling. *)
  | ( Error
        (Agent_core.Error.Provider
           (Llm_provider.Error.Timeout
              { timeout_phase = Some Llm_provider.Http_client.Wall_clock; _ }))
    , false ) -> ()
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, _ -> fail "stalled count preflight must time out before completion dispatch"
;;

let test_agent_overflow_blocks_dispatch () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":500}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref false in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ ->
            dispatched := true;
            { Llm_transport.response = Ok response; latency_ms = None })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run ~sw agent "overflow" in
    result, !dispatched
  in
  match result with
  | Error (Agent_core.Error.Api (Retry.ContextOverflow { limit = Some 512; _ })), false ->
    ()
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, _ -> fail "overflowed prepared request must not dispatch"
;;

let test_kimi_agent_overflow_blocks_dispatch () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":500}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = kimi_config ~max_context:512 base_url in
    let dispatched = ref false in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ ->
            dispatched := true;
            { Llm_transport.response = Ok response; latency_ms = None })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run ~sw agent "overflow" in
    result, !dispatched
  in
  match result with
  | Error (Agent_core.Error.Api (Retry.ContextOverflow { limit = Some 512; _ })), false ->
    ()
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, _ -> fail "overflowed Kimi request must not dispatch"
;;

let test_invalid_count_response_is_provider_parse_failure () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"unexpected":true}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ -> fail "malformed count response must block completion dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ ->
            fail "malformed count response must block streaming dispatch")
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    Agent_core.Agent.run_detailed ~sw agent "malformed count response"
  in
  match result with
  | Error
      { Agent_core.Agent.error =
          Agent_core.Error.Api
            (Retry.InvalidRequest { reason = Retry.Json_parse_error; _ })
      ; provider_failure =
          Some
            { Agent_core.Provider_failure_attribution.evidence = Response_parse
            ; ownership = Agent_core.Provider_failure_attribution.Unclassified
            ; binding = Some _
            }
      } -> ()
  | Error detailed -> fail (Agent_core.Error.to_string detailed.error)
  | Ok _ -> fail "malformed provider count response must fail"
;;

let test_unsupported_provider_blocks_sync_dispatch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let provider_config =
    { (config ~kind:Provider_config.OpenAI_compat ~max_context:512 "not-used") with
      response_format = Types.Off
    }
  in
  let dispatched = ref false in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
        (fun _ ->
          dispatched := true;
          { Llm_transport.response = Ok response; latency_ms = None })
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
    })
  in
  let agent = build_admission_agent ~net ~provider_config ~transport () in
  match Agent_core.Agent.run ~sw agent "require exact fit" with
  | Error (Agent_core.Error.Api (Retry.InvalidRequest _)) ->
    check bool "unsupported measurement blocks sync dispatch" false !dispatched
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "unsupported measurement must fail before sync dispatch"
;;

let test_unsupported_provider_blocks_stream_dispatch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let provider_config =
    { (config ~kind:Provider_config.OpenAI_compat ~max_context:512 "not-used") with
      response_format = Types.Off
    }
  in
  let dispatched = ref false in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ ->
          dispatched := true;
          Ok response)
    })
  in
  let agent = build_admission_agent ~net ~provider_config ~transport () in
  match Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "require exact fit" with
  | Error (Agent_core.Error.Api (Retry.InvalidRequest _)) ->
    check bool "unsupported measurement blocks stream dispatch" false !dispatched
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "unsupported measurement must fail before stream dispatch"
;;

let test_transport_error () =
  let result, _captured =
    with_mock ~status:`Too_many_requests ~response:"rate limited"
    @@ fun ~sw ~net ~base_url ->
    Count_tokens_sync.measure_completion_request
      ~sw
      ~net
      (completion_request (config base_url))
  in
  match result with
  | Error
      (Count_tokens_sync.Input_count_failed
         (Count.Transport
            (Http_client.HttpError { code = 429; body = Http_client.Received body; _ })))
    -> check string "provider body" "rate limited" body
  | Ok _ | Error _ -> fail "expected typed HTTP 429"
;;

let test_unsupported () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  match
    Count_tokens_sync.measure_completion_request
      ~sw
      ~net:(Eio.Stdenv.net env)
      (completion_request (config ~kind:Provider_config.OpenAI_compat "not a URL"))
  with
  | Error
      (Count_tokens_sync.Input_count_failed
         (Count.Unsupported { protocol = Count.Anthropic_messages_count_tokens; model_id }))
    -> check string "model id" "input-count-fixture" model_id
  | Ok _ | Error _ -> fail "expected typed Unsupported before transport"
;;

let test_missing_output_ceiling_precedes_io () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let cfg =
    { (config "not a URL") with
      model_id = "request-measurement-missing-output-ceiling"
    ; max_tokens = None
    }
  in
  match
    Count_tokens_sync.measure_completion_request
      ~sw
      ~net:(Eio.Stdenv.net env)
      (completion_request cfg)
  with
  | Error
      (Count_tokens_sync.Output_token_resolution_failed
         Types.Required_output_token_ceiling_missing) -> ()
  | Ok _ | Error _ -> fail "expected typed output-token failure before count I/O"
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

let () =
  run
    "anthropic-input-token-count"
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
    ; ( "transport"
      , [ test_case "native success" `Quick test_transport_success
        ; test_case "Kimi native success" `Quick test_kimi_transport_success
        ; test_case
            "prepared measure admit dispatch"
            `Quick
            test_prepared_measure_admit_dispatch
        ; test_case
            "prepared context overflow is typed"
            `Quick
            test_prepared_context_overflow_is_typed
        ; test_case
            "prepared admission resolves catalog context limit"
            `Quick
            test_prepared_admission_resolves_catalog_context_limit
        ; test_case
            "resolve before measure skips count round-trip"
            `Quick
            test_resolve_before_measure_skips_count_roundtrip
        ; test_case
            "resolve before measure skips count round-trip (stream)"
            `Quick
            test_resolve_before_measure_skips_count_roundtrip_stream
        ; test_case
            "serving boundary uses exact provider count"
            `Quick
            test_serving_constraint_uses_exact_provider_count
        ; test_case
            "stale serving evidence is zero-I/O"
            `Quick
            test_stale_serving_constraint_fails_before_measurement
        ; test_case "sync checks probe expiry after serialization and measurement" `Quick
            (test_serving_evidence_at_admission ~stream:false)
        ; test_case "stream checks probe expiry after serialization and measurement" `Quick
            (test_serving_evidence_at_admission ~stream:true)
        ; test_case
            "unmeasurable serving constraint is typed zero-dispatch"
            `Quick
            test_unmeasurable_constraint_fails_typed_without_dispatch
        ; test_case
            "serialization admission validates before I/O"
            `Quick
            test_serialization_admission_validates_before_io
        ; test_case
            "measurement uses provider admission"
            `Quick
            test_measurement_uses_provider_admission
        ; test_case
            "binding controls use the adaptive completion wire only"
            `Quick
            test_binding_controls_completion_only
        ; test_case
            "Agent route uses prepared admission"
            `Quick
            test_agent_route_uses_prepared_admission
        ; test_case
            "Agent stream route uses prepared admission"
            `Quick
            test_agent_stream_route_uses_prepared_admission
        ; test_case
            "Agent admitted sync observes dispatched serialization"
            `Quick
            test_agent_admitted_sync_observer_sees_dispatched_body
        ; test_case
            "Agent admitted stream observes dispatched serialization"
            `Quick
            test_agent_admitted_stream_observer_sees_dispatched_body
        ; test_case
            "admitted body is frozen across catalog mutation"
            `Quick
            test_admitted_body_is_frozen_across_catalog_mutation
        ; test_case "sync policy is frozen before token measurement" `Quick
            (test_policy_is_frozen_before_measurement ~stream:false)
        ; test_case "stream policy is frozen before token measurement" `Quick
            (test_policy_is_frozen_before_measurement ~stream:true)
        ; test_case "catalog reload cannot underreserve frozen output" `Quick
            test_catalog_reload_cannot_underreserve_output
        ; test_case "sync responses retain provider policy including absent lookups" `Quick
            (test_response_policy_survives_catalog_reload ~stream:false)
        ; test_case "stream responses retain provider policy including absent lookups" `Quick
            (test_response_policy_survives_catalog_reload ~stream:true)
        ; test_case
            "Agent projection is shared by measurement and dispatch"
            `Quick
            test_agent_projection_is_shared_by_measurement_and_dispatch
        ; test_case
            "Agent projection failure is typed"
            `Quick
            test_agent_projection_failure_passes_its_own_error_through
        ; test_case
            "Agent projection exception is typed"
            `Quick
            test_agent_projection_exception_is_typed
        ; test_case
            "sync route sends the first narrower request that fits"
            `Quick
            (test_the_first_request_that_fits_is_the_one_sent ~stream:false)
        ; test_case
            "stream route sends the first narrower request that fits"
            `Quick
            (test_the_first_request_that_fits_is_the_one_sent ~stream:true)
        ; test_case "sync serialization ties occurrence positions to its posted body"
            `Quick (test_serialized_message_rows ~stream:false)
        ; test_case "stream serialization ties occurrence positions to its posted body"
            `Quick (test_serialized_message_rows ~stream:true)
        ; test_case
            "a narrower step without a request passes the refusal on"
            `Quick
            test_a_step_without_a_request_passes_the_refusal_on
        ; test_case
            "the last refusal ends the turn when narrower requests run out"
            `Quick
            test_the_last_refusal_ends_the_turn_when_requests_run_out
        ; test_case
            "a failed narrower step ends the turn with its own error"
            `Quick
            test_a_failed_step_ends_the_turn_with_its_own_error
        ; test_case
            "a non-size provider refusal asks no narrower request"
            `Quick
            test_a_provider_refusal_asks_no_narrower_request
        ; test_case
            "exact-fit pre-generation HTTP overflow invokes narrower"
            `Quick
            test_exact_fit_http_overflow_triggers_narrower
        ; test_case
            "body-only sync HTTP ContextOverflow invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:false
               (Http_client.ProviderFailure
                  { kind = Http_client.Context_overflow { limit = None }
                  ; message = "context window exceeded"
                  }))
        ; test_case
            "body-only stream HTTP ContextOverflow invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:true
               (Http_client.ProviderFailure
                  { kind = Http_client.Context_overflow { limit = None }
                  ; message = "context window exceeded"
                  }))
        ; test_case
            "body-only sync HTTP 413 Request_body_refused invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:false
               (Http_client.HttpError
                  { code = 413
                  ; body = Http_client.Received "payload too large"
                  ; retry_after_header = None
                  }))
        ; test_case
            "body-only stream HTTP 413 Request_body_refused invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:true
               (Http_client.HttpError
                  { code = 413
                  ; body = Http_client.Received "payload too large"
                  ; retry_after_header = None
                  }))
        ; test_case
            "stream overflow after event emitted asks no narrower"
            `Quick
            test_stream_overflow_after_event_asks_no_narrower
        ; test_case
            "stream overflow after Types.Connected/Ping/SSEError still invokes narrower without leaking Attempt #1 frames"
            `Quick
            test_stream_overflow_after_connected_invokes_narrower
        ; test_case
            "buffered pre-generation refusal frames flush when narrowing is exhausted or identical"
            `Quick
            test_stream_buffered_refusal_events_flushed_when_narrowing_exhausted
        ; test_case
            "a throwing header listener cannot permit a retry after a tool round and first delta"
            `Quick
            (test_buffered_listener_failure_cannot_reopen_retry ~fail_diagnostic:false)
        ; test_case
            "losing the listener diagnostic cannot permit a retry after a tool round"
            `Quick
            (test_buffered_listener_failure_cannot_reopen_retry ~fail_diagnostic:true)
        ; test_case
            "identical narrower body terminates immediately without loop"
            `Quick
            test_identical_narrower_body_terminates_immediately
        ; test_case
            "an unmeasurable narrower request leaves the refusal before it"
            `Quick
            test_an_unmeasurable_narrower_request_leaves_the_refusal_before_it
        ; test_case
            "the one provider attempt records the narrower request sent"
            `Quick
            test_the_one_provider_attempt_records_the_request_sent
        ; test_case
            "failed narrowing preserves sync serialized evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:false ~observed:true)
        ; test_case
            "failed narrowing preserves sync external evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:false ~observed:false)
        ; test_case
            "failed narrowing preserves stream serialized evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:true ~observed:true)
        ; test_case
            "failed narrowing preserves stream external evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:true ~observed:false)
        ; test_case
            "Agent count preflight uses completion timeout"
            `Quick
            test_agent_count_preflight_uses_completion_timeout
        ; test_case
            "Agent overflow blocks dispatch"
            `Quick
            test_agent_overflow_blocks_dispatch
        ; test_case
            "Kimi Agent overflow blocks dispatch"
            `Quick
            test_kimi_agent_overflow_blocks_dispatch
        ; test_case
            "invalid count response is provider parse failure"
            `Quick
            test_invalid_count_response_is_provider_parse_failure
        ; test_case
            "unsupported provider blocks sync dispatch"
            `Quick
            test_unsupported_provider_blocks_sync_dispatch
        ; test_case
            "unsupported provider blocks stream dispatch"
            `Quick
            test_unsupported_provider_blocks_stream_dispatch
        ; test_case "typed HTTP error" `Quick test_transport_error
        ; test_case "Gemini countTokens transport" `Quick test_gemini_transport_success
        ; test_case
            "Gemini Vertex count body is top-level"
            `Quick
            test_gemini_vertex_count_body_is_top_level
        ; test_case
            "Gemini admission measures before dispatch"
            `Quick
            test_gemini_admission_selects_exact_fit
        ; test_case "non-Anthropic unsupported" `Quick test_unsupported
        ; test_case
            "missing output ceiling precedes I/O"
            `Quick
            test_missing_output_ceiling_precedes_io
        ; test_case "count-tokens URL insertion" `Quick test_count_tokens_url
        ] )
    ]
;;
