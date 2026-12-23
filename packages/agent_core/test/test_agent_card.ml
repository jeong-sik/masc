open Agent_core

let expect_ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Error.to_string error)
;;

let expect_invalid_config ~field = function
  | Error (Error.Config (Error.InvalidConfig { field = actual; _ })) ->
    Alcotest.(check string) "invalid field path" field actual
  | Error error ->
    Alcotest.fail
      (Printf.sprintf "expected InvalidConfig(%s), got %s" field (Error.to_string error))
  | Ok _ -> Alcotest.fail (Printf.sprintf "expected InvalidConfig(%s)" field)
;;

let jsonrpc_interface url =
  Agent_card.create_supported_interface
    ~url
    ~protocol_binding:"JSONRPC"
    ~protocol_version:"1.0"
    ()
  |> expect_ok
;;

let jsonrpc_interfaces url = Agent_card.supported_interfaces (jsonrpc_interface url) []

let base_info : Agent_card.agent_info =
  { agent_name = "test-agent"
  ; agent_description = Some "A test agent"
  ; version = Agent_core.Version.version
  ; config =
      { (Types.default_config ~model:"test-model") with
        name = "test-agent"
      ; enable_thinking = Some true
      }
  ; tool_schemas =
      [ Types.tool_schema_of_params
          ~name:"get_weather"
          ~description:"Get weather"
          ~parameters:
            [ { Types.name = "city"
              ; description = "City"
              ; param_type = String
              ; required = true
              }
            ]
          ()
      ]
  ; supported_providers = []
  ; has_elicitation = false
  ; skills = []
  ; supported_interfaces = jsonrpc_interfaces "https://agent.example/a2a"
  }
;;

let test_of_info_basic () =
  let card = Agent_card.of_info base_info in
  Alcotest.(check string) "name" "test-agent" card.name;
  Alcotest.(check (option string)) "description" (Some "A test agent") card.description;
  Alcotest.(check string) "version" Agent_core.Version.version card.version
;;

let test_capabilities_tools () =
  let card = Agent_card.of_info base_info in
  Alcotest.(check bool) "has Tools" true (List.mem Agent_card.Tools card.capabilities)
;;

let test_capabilities_streaming () =
  let card = Agent_card.of_info base_info in
  Alcotest.(check bool)
    "has Streaming"
    true
    (List.mem Agent_card.Streaming card.capabilities)
;;

let test_capabilities_thinking () =
  let card = Agent_card.of_info base_info in
  Alcotest.(check bool)
    "has Thinking"
    true
    (List.mem Agent_card.Thinking card.capabilities)
;;

let test_capabilities_no_thinking () =
  let info =
    { base_info with config = { base_info.config with enable_thinking = None } }
  in
  let card = Agent_card.of_info info in
  Alcotest.(check bool)
    "no Thinking"
    false
    (List.mem Agent_card.Thinking card.capabilities)
;;

let test_capabilities_elicitation () =
  let info = { base_info with has_elicitation = true } in
  let card = Agent_card.of_info info in
  Alcotest.(check bool)
    "has Elicitation"
    true
    (List.mem Agent_card.Elicitation card.capabilities)
;;

let test_capabilities_no_elicitation () =
  let card = Agent_card.of_info base_info in
  Alcotest.(check bool)
    "no Elicitation"
    false
    (List.mem Agent_card.Elicitation card.capabilities)
;;

let test_no_tools () =
  let info = { base_info with tool_schemas = [] } in
  let card = Agent_card.of_info info in
  Alcotest.(check bool)
    "no Tools cap"
    false
    (List.mem Agent_card.Tools card.capabilities)
;;

let test_providers_empty_stays_empty () =
  let card = Agent_card.of_info base_info in
  Alcotest.(check (list string)) "no invented provider" [] card.supported_providers
;;

let test_providers_custom () =
  let info = { base_info with supported_providers = [ "openai-compat" ] } in
  let card = Agent_card.of_info info in
  Alcotest.(check (list string))
    "openai-compat provider"
    [ "openai-compat" ]
    card.supported_providers
;;

let test_skills_from_registry () =
  let skill : Agent_card.skill_meta = { name = "greet"; description = Some "Hello" } in
  let info = { base_info with skills = [ skill ] } in
  let card = Agent_card.of_info info in
  Alcotest.(check int) "1 skill" 1 (List.length card.skills);
  Alcotest.(check (list string))
    "skill names"
    [ "greet" ]
    (List.map (fun (s : Agent_card.skill_meta) -> s.name) card.skills)
;;

let test_interface_rejects_non_https_url () =
  Agent_card.create_supported_interface
    ~url:"http://agent.example/a2a"
    ~protocol_binding:"JSONRPC"
    ~protocol_version:"1.0"
    ()
  |> expect_invalid_config ~field:"supported_interface.url"
;;

let test_interface_rejects_relative_url () =
  Agent_card.create_supported_interface
    ~url:"/a2a"
    ~protocol_binding:"JSONRPC"
    ~protocol_version:"1.0"
    ()
  |> expect_invalid_config ~field:"supported_interface.url"
;;

let test_interface_rejects_empty_binding () =
  Agent_card.create_supported_interface
    ~url:"https://agent.example/a2a"
    ~protocol_binding:""
    ~protocol_version:"1.0"
    ()
  |> expect_invalid_config ~field:"supported_interface.protocolBinding"
;;

let test_interface_rejects_empty_version () =
  Agent_card.create_supported_interface
    ~url:"https://agent.example/a2a"
    ~protocol_binding:"JSONRPC"
    ~protocol_version:""
    ()
  |> expect_invalid_config ~field:"supported_interface.protocolVersion"
;;

let test_interface_rejects_empty_tenant () =
  Agent_card.create_supported_interface
    ~url:"https://agent.example/a2a"
    ~protocol_binding:"JSONRPC"
    ~protocol_version:"1.0"
    ~tenant:""
    ()
  |> expect_invalid_config ~field:"supported_interface.tenant"
;;

let () =
  let open Alcotest in
  run
    "Agent_card"
    [ ( "of_info"
      , [ test_case "basic" `Quick test_of_info_basic
        ; test_case "tools cap" `Quick test_capabilities_tools
        ; test_case "streaming cap" `Quick test_capabilities_streaming
        ; test_case "thinking cap" `Quick test_capabilities_thinking
        ; test_case "no thinking" `Quick test_capabilities_no_thinking
        ; test_case "elicitation cap" `Quick test_capabilities_elicitation
        ; test_case "no elicitation" `Quick test_capabilities_no_elicitation
        ; test_case "no tools" `Quick test_no_tools
        ] )
    ; ( "queries"
      , [ test_case "providers empty stays empty" `Quick test_providers_empty_stays_empty
        ; test_case "providers custom" `Quick test_providers_custom
        ; test_case "skills from registry" `Quick test_skills_from_registry
        ] )
    ; ( "interfaces"
      , [ test_case
            "interface rejects non-HTTPS URL"
            `Quick
            test_interface_rejects_non_https_url
        ; test_case
            "interface rejects relative URL"
            `Quick
            test_interface_rejects_relative_url
        ; test_case
            "interface rejects empty binding"
            `Quick
            test_interface_rejects_empty_binding
        ; test_case
            "interface rejects empty version"
            `Quick
            test_interface_rejects_empty_version
        ; test_case
            "interface rejects empty tenant"
            `Quick
            test_interface_rejects_empty_tenant
        ] )
    ]
;;
