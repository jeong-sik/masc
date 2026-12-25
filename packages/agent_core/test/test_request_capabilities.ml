open Agent_core

let with_model_catalog toml f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  let path = Filename.temp_file "agent_core-provider-runtime-binding-models" ".toml" in
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc toml);
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       match Llm_provider.Model_catalog.load_file path with
       | Error msg -> Alcotest.fail msg
       | Ok catalog ->
         Llm_provider.Catalog_snapshot.publish
           (Agent_core_test_deps.admit_catalogs ~models:(Some catalog));
         f ())
;;

let test_local_openai_compat_capabilities_not_inflated_by_locality () =
  (* Agent Core contract: host locality must not grant the extended capability preset.
     A local OpenAI-compatible endpoint on a non-default port serving an
     uncatalogued model resolves to base openai_compat capabilities — reasoning
     and extended thinking are NOT inferred from the endpoint being local. Before
     the fix, [is_local -> "nous"] routed this to the extended preset. *)
  let cfg =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~model_id:"uncatalogued-local-model"
      ~base_url:"http://127.0.0.1:8199"
      ~request_path:"/v1/chat/completions"
      ()
  in
  let caps = Llm_provider.Provider_config.request_capabilities_for_config cfg in
  Alcotest.(check bool) "no reasoning from locality" false caps.supports_reasoning
;;

let test_capabilities_host_invariant_local_vs_remote () =
  (* Agent Core contract: capability = f(runtime x model), not f(host). The same kind +
     uncatalogued model resolves to the same reasoning capability whether the
     endpoint is local (non-default port) or remote. *)
  let make base_url =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~model_id:"uncatalogued-model"
      ~base_url
      ~request_path:"/v1/chat/completions"
      ()
  in
  let local =
    Llm_provider.Provider_config.request_capabilities_for_config
      (make "http://127.0.0.1:8199")
  in
  let remote =
    Llm_provider.Provider_config.request_capabilities_for_config
      (make "https://remote.example/v1")
  in
  Alcotest.(check bool)
    "reasoning capability is host-invariant"
    remote.supports_reasoning
    local.supports_reasoning;
  Alcotest.(check bool)
    "both resolve to base (no reasoning)"
    false
    local.supports_reasoning
;;

let test_capabilities_for_provider_config_uses_provider_scoped_model_catalog () =
  with_model_catalog
    {|
[[providers]]
id = "ollama_cloud"
kind = "openai_compat"
base_url = "https://ollama.com/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "ollama_cloud"

[[models]]
model_id = "kimi-k2.6"
base = "kimi"
supports_tools = true
supports_tool_choice = true
thinking_control_format = "none"

[[models]]
model_id = "kimi-k2.6"
base = "ollama_cloud"
provider_name = "ollama_cloud"
supports_tools = true
supports_tool_choice = false
supports_reasoning = true
thinking_control_format = "reasoning_effort"
reasoning_replay = "preserve_always"
|}
    (fun () ->
       let cfg =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"ollama_cloud"
           ~model_id:"kimi-k2.6"
           ~base_url:"https://ollama.com/v1"
           ~request_path:"/chat/completions"
           ()
       in
       let caps = Llm_provider.Provider_config.request_capabilities_for_config cfg in
       Alcotest.(check bool)
         "ollama cloud row disables forced tool_choice"
         false
         caps.supports_tool_choice;
       Alcotest.(check bool)
         "ollama cloud row disables named forced tool_choice"
         false
         caps.supports_named_tool_choice;
       Alcotest.(check bool)
         "ollama cloud row uses reasoning_effort"
         true
         (caps.thinking_control_format = Llm_provider.Capabilities.Reasoning_effort);
       Alcotest.(check bool)
         "ollama cloud row preserves reasoning replay"
         true
         (caps.reasoning_replay_override = Llm_provider.Capabilities.Force_preserve_always))
;;

let expect_tool_choice_ok label cfg =
  match Llm_provider.Provider_config.validate_tool_choice_request_typed cfg with
  | Ok () -> ()
  | Error rejection ->
    Alcotest.failf
      "%s unexpectedly rejected tool_choice: %s"
      label
      (Llm_provider.Provider_config.tool_choice_request_rejection_to_message rejection)
;;

let expect_named_tool_choice_rejected label cfg =
  match Llm_provider.Provider_config.validate_tool_choice_request_typed cfg with
  | Error (Llm_provider.Provider_config.Unsupported_named_tool_choice { tool_name; _ }) ->
    Alcotest.(check string) (label ^ " tool") "calc" tool_name
  | Error rejection ->
    Alcotest.failf
      "%s rejected named forced tool_choice with unexpected reason: %s"
      label
      (Llm_provider.Provider_config.tool_choice_request_rejection_to_message rejection)
  | Ok () -> Alcotest.failf "%s unexpectedly accepted named forced tool_choice" label
;;

let expect_required_tool_choice_rejected label cfg =
  match Llm_provider.Provider_config.validate_tool_choice_request_typed cfg with
  | Error (Llm_provider.Provider_config.Unsupported_required_tool_choice _) -> ()
  | Error rejection ->
    Alcotest.failf
      "%s rejected required forced tool_choice with unexpected reason: %s"
      label
      (Llm_provider.Provider_config.tool_choice_request_rejection_to_message rejection)
  | Ok () -> Alcotest.failf "%s unexpectedly accepted required forced tool_choice" label
;;

let request_tool_choice_field cfg =
  let body =
    Llm_provider.Backend_openai.build_request ~config:cfg ~messages:[] ()
    |> Yojson.Safe.from_string
  in
  match body with
  | `Assoc fields -> List.assoc_opt "tool_choice" fields
  | _ -> Alcotest.fail "expected request body object"
;;

let expect_named_tool_choice_serialized label cfg =
  match request_tool_choice_field cfg with
  | Some (`Assoc fields) ->
    Alcotest.(check string)
      (label ^ " type")
      "function"
      (Yojson.Safe.Util.to_string (List.assoc "type" fields));
    let function_json = List.assoc "function" fields in
    Alcotest.(check string)
      (label ^ " name")
      "calc"
      Yojson.Safe.Util.(function_json |> member "name" |> to_string)
  | Some json ->
    Alcotest.failf
      "%s expected named tool_choice object, got %s"
      label
      (Yojson.Safe.to_string json)
  | None -> Alcotest.failf "%s expected tool_choice in request body" label
;;

let expect_no_tool_choice_field label cfg =
  match request_tool_choice_field cfg with
  | None -> ()
  | Some json ->
    Alcotest.failf
      "%s unexpectedly serialized tool_choice: %s"
      label
      (Yojson.Safe.to_string json)
;;

let test_forced_tool_choice_provider_invariants () =
  with_model_catalog
    {|
[[providers]]
id = "ollama_cloud"
kind = "openai_compat"
base_url = "https://ollama.com/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "ollama_cloud"

[[models]]
model_id = "claude-opus-5-5"
base = "anthropic"
supports_tools = true
supports_tool_choice = true
supports_required_tool_choice = true
supports_named_tool_choice = true

[[models]]
model_id = "glm-5.1"
base = "glm"
supports_tools = true
supports_tool_choice = true
supports_required_tool_choice = false
supports_named_tool_choice = false

[[models]]
model_id = "minimax-m3"
base = "openai_chat"
provider_name = "minimax"
supports_tools = true
supports_tool_choice = false
supports_required_tool_choice = false
supports_named_tool_choice = false

[[models]]
model_id = "minimax-m3"
base = "ollama_cloud"
provider_name = "ollama_cloud"
supports_tools = true
supports_tool_choice = false
supports_required_tool_choice = false
supports_named_tool_choice = false
|}
    (fun () ->
       let named = Types.Tool "calc" in
       let anthropic =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.Anthropic
           ~model_id:"claude-opus-5-5"
           ~base_url:"https://api.anthropic.com"
           ~tool_choice:named
           ()
       in
       expect_tool_choice_ok "anthropic named" anthropic;
       let minimax =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"minimax"
           ~model_id:"minimax-m3"
           ~base_url:"https://api.minimax.chat/v1"
           ~tool_choice:named
           ()
       in
       expect_named_tool_choice_rejected "minimax named" minimax;
       let minimax_any =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"minimax"
           ~model_id:"minimax-m3"
           ~base_url:"https://api.minimax.chat/v1"
           ~tool_choice:Types.Any
           ()
       in
       expect_required_tool_choice_rejected "minimax any" minimax_any;
       let minimax_auto =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"minimax"
           ~model_id:"minimax-m3"
           ~base_url:"https://api.minimax.chat/v1"
           ~tool_choice:Types.Auto
           ()
       in
       expect_tool_choice_ok "minimax auto" minimax_auto;
       expect_no_tool_choice_field "minimax auto" minimax_auto;
       let glm =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.Glm
           ~model_id:"glm-5.1"
           ~base_url:"https://api.z.ai/api/coding/paas/v4"
           ~tool_choice:named
           ()
       in
       expect_named_tool_choice_rejected "glm named" glm;
       let glm_any =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.Glm
           ~model_id:"glm-5.1"
           ~base_url:"https://api.z.ai/api/coding/paas/v4"
           ~tool_choice:Types.Any
           ()
       in
       expect_required_tool_choice_rejected "glm any" glm_any;
       let bare_zai_glm =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~model_id:"glm-5.1"
           ~base_url:"https://api.z.ai/api/coding/paas/v4"
           ~tool_choice:named
           ()
       in
       Alcotest.(check bool) "bare zai URL does not infer model policy" true
         (Option.is_none
            (Llm_provider.Provider_config.capabilities_for_config_model bare_zai_glm));
       let _, source =
         Llm_provider.Provider_config.resolve_request_capabilities bare_zai_glm
       in
       Alcotest.(check bool) "bare zai request uses anonymous chat protocol" true
         (source = Llm_provider.Provider_config.Provider_default_capability);
       expect_tool_choice_ok "bare zai glm named" bare_zai_glm;
       expect_named_tool_choice_serialized "bare zai glm named" bare_zai_glm;
       let bare_zai_glm_any =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~model_id:"glm-5.1"
           ~base_url:"https://api.z.ai/api/coding/paas/v4"
           ~tool_choice:Types.Any
           ()
       in
       expect_tool_choice_ok "bare zai glm any" bare_zai_glm_any;
       Alcotest.(check (option string)) "bare zai glm required choice is serialized"
         (Some "required")
         (Option.map Yojson.Safe.Util.to_string
            (request_tool_choice_field bare_zai_glm_any));
       let hosted_minimax_named =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"ollama_cloud"
           ~model_id:"minimax-m3"
           ~base_url:"https://ollama.com/v1"
           ~request_path:"/chat/completions"
           ~tool_choice:named
           ()
       in
       expect_named_tool_choice_rejected "ollama cloud minimax named" hosted_minimax_named;
       let hosted_minimax_any =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"ollama_cloud"
           ~model_id:"minimax-m3"
           ~base_url:"https://ollama.com/v1"
           ~request_path:"/chat/completions"
           ~tool_choice:Types.Any
           ()
       in
       expect_required_tool_choice_rejected "ollama cloud minimax any" hosted_minimax_any)
;;

let test_wire_fallback_preserves_provider_authority () =
  with_model_catalog
    {|[[providers]]
id = "proxy"
aliases = ["gemini"]
kind = "gemini"
base_url = "https://example.invalid"
request_path = ""
auth = "none"
capabilities_base = "openai_chat_extended"
|}
    (fun () ->
      let config ?provider_id () = Llm_provider.Provider_config.make
        ~kind:Llm_provider.Provider_kind.Gemini ?provider_id
        ~model_id:"no-model-row" ~base_url:"https://example.invalid" () in
      let anonymous = config () in
      Alcotest.(check bool) "primary anonymous lookup has no scoped or bare fact" true
        (Llm_provider.Provider_config.capabilities_for_config_model anonymous = None);
      let check_native_fallback label config =
        let caps = Llm_provider.Provider_config.request_capabilities_for_config config in
        Alcotest.(check bool) (label ^ " native tools remain supported") true caps.supports_tools;
        Alcotest.(check bool) (label ^ " tool choice is undeclared") false caps.supports_tool_choice;
        Alcotest.(check bool) (label ^ " required choice is undeclared") false caps.supports_required_tool_choice;
        Alcotest.(check bool) (label ^ " named choice is undeclared") false caps.supports_named_tool_choice;
        Alcotest.(check bool) (label ^ " public admission rejects undeclared forcing") true
          (Result.is_error (Llm_provider.Complete_common.validate_all
            {config with tool_choice=Some Llm_provider.Types.Any})) in
      check_native_fallback "anonymous wire" anonymous;
      Alcotest.(check bool) "declared wire alias resolves its provider base" true
        (Llm_provider.Provider_config.request_capabilities_for_config
          (config ~provider_id:"gemini" ())
          = Llm_provider.Capabilities.openai_compat_chat_extended_capabilities);
      check_native_fallback "unknown declaration" (config ~provider_id:"unknown" ()))
;;

(* A frozen missing policy is an observed absence, not permission for the
   runtime projection to consult a later process catalog. *)
let test_frozen_absence_survives_model_catalog_replacement () =
  with_model_catalog "" (fun () ->
    let config = Llm_provider.Provider_config.make
      ~kind:OpenAI_compat ~provider_id:"snapshot-provider"
      ~model_id:"snapshot-model" ~base_url:"https://example.invalid" ()
      |> Llm_provider.Provider_config.freeze_for_request in
    Alcotest.(check bool) "missing model policy is frozen" true
      (Llm_provider.Provider_config.capabilities_for_config_model config = None);
    let replacement = match Llm_provider.Model_catalog.of_toml_string
        ~source:"replacement" {|[[models]]
model_id = "snapshot-model"
provider_name = "snapshot-provider"
base = "openai_chat_extended"
|} with
      | Ok catalog -> catalog | Error detail -> Alcotest.fail detail in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (replacement))));
    Alcotest.(check bool) "low-level policy retains its observed absence" true
      (Llm_provider.Provider_config.capabilities_for_config_model config = None);
    let actual = Llm_provider.Provider_config.request_capabilities_for_config config in
    let expected = Option.value
      (Llm_provider.Provider_config.capabilities_for_config_model config)
      ~default:Llm_provider.Capabilities.default_capabilities in
    Alcotest.(check bool) "runtime projection cannot revive a missing model policy" true
      (actual = expected))
;;

(* A model no catalog row names is the deployment's own, and its capability
   declaration is the only statement about it. The three tool-choice flags stay
   separate there: a wire can take an advisory choice and refuse a forced one,
   which is what DeepSeek's thinking mode does. *)
let test_declared_capabilities_keep_tool_choices_separate () =
  with_model_catalog "" (fun () ->
    let declared =
      { Llm_provider.Capabilities.default_capabilities with
        supports_tool_choice = true
      ; supports_required_tool_choice = false
      ; supports_named_tool_choice = false
      } in
    let config = Llm_provider.Provider_config.make ~kind:OpenAI_compat
      ~provider_id:"deployment" ~model_id:"unlisted-local-model"
      ~base_url:"https://example.invalid/v9"
      ~model_capabilities_override:declared () in
    let caps = Llm_provider.Provider_config.request_capabilities_for_config config in
    Alcotest.(check (list bool)) "advisory taken, forced and named refused"
      [ true; false; false ]
      [ caps.supports_tool_choice
      ; caps.supports_required_tool_choice
      ; caps.supports_named_tool_choice
      ])
;;

let test_projected_options_match_public_admission () =
  with_model_catalog "" (fun () ->
    List.iter (fun kind ->
      let config = Llm_provider.Provider_config.make ~kind
        ~model_id:"undeclared-request-model" ~base_url:"https://example.invalid" ()
        |> Llm_provider.Provider_config.freeze_for_request in
      let caps = Llm_provider.Provider_config.request_capabilities_for_config config in
      List.iter (fun choice ->
        let advertised = match choice with
          | Llm_provider.Types.Any -> caps.supports_tool_choice && caps.supports_required_tool_choice
          | Tool _ -> caps.supports_tool_choice && caps.supports_named_tool_choice
          | Auto | None_ -> true in
        Alcotest.(check bool) "advertised forcing agrees with full public admission"
          advertised (Result.is_ok (Llm_provider.Complete_common.validate_all
            {config with tool_choice=Some choice})))
        [Llm_provider.Types.Any;Tool "lookup"])
      Llm_provider.Provider_config.all_provider_kinds;
    let config = Llm_provider.Provider_config.make ~kind:OpenAI_compat
      ~model_id:"undeclared-request-model" ~base_url:"https://example.invalid" () in
    let caps = Llm_provider.Provider_config.request_capabilities_for_config config in
    Alcotest.(check bool) "anonymous chat wire retains its schema protocol" true
      caps.supports_structured_output;
    Alcotest.(check bool) "anonymous chat schema uses its retained wire protocol" true
      (Result.is_ok (Llm_provider.Complete_common.validate_all
        {config with response_format=Llm_provider.Types.JsonSchema
          (Llm_provider.Types.Raw_schema (`Assoc ["type",`String "object"]))})))
;;

let test_anonymous_chat_defaults_do_not_restore_declared_missing_policy () =
  with_model_catalog "" (fun () ->
    let config ?provider_id () = Llm_provider.Provider_config.make
      ~kind:OpenAI_compat ?provider_id ~model_id:"custom-deployment-model"
      ~base_url:"https://example.invalid/v1" () in
    let anonymous = config () |> Llm_provider.Provider_config.freeze_for_request in
    let declared = config ~provider_id:"missing-deployment-policy" ()
      |> Llm_provider.Provider_config.freeze_for_request in
    let caps, source = Llm_provider.Provider_config.resolve_request_capabilities anonymous in
    Alcotest.(check bool) "anonymous wire is a protocol fallback, not a model fact" true
      (source = Llm_provider.Provider_config.Provider_default_capability);
    List.iter (fun (name, enabled) -> Alcotest.(check bool) name true enabled)
      [ "anonymous tools", caps.supports_tools
      ; "anonymous native streaming", caps.supports_native_streaming
      ; "anonymous schema protocol", caps.supports_structured_output
      ; "anonymous image protocol", caps.supports_image_input ];
    Alcotest.(check bool) "runtime reads the same anonymous request authority" true
      (Llm_provider.Provider_config.request_capabilities_for_config anonymous = caps);
    let declared_caps = Llm_provider.Provider_config.request_capabilities_for_config declared in
    Alcotest.(check bool) "declared missing policy retains conservative tools" false
      declared_caps.supports_tools;
    Alcotest.(check bool) "declared missing policy retains conservative streaming" false
      declared_caps.supports_native_streaming;
    Alcotest.(check bool) "declared missing schema policy refuses public admission" true
      (Result.is_error (Llm_provider.Complete_common.validate_all
        {declared with response_format=Llm_provider.Types.JsonSchema
          (Llm_provider.Types.Raw_schema (`Assoc ["type",`String "object"]))}));
    Alcotest.(check bool) "fallback does not invent model reasoning" false
      caps.supports_reasoning)
;;

let captured_catalog ~reasoning ~bare =
  let toml = Printf.sprintf {|[[providers]]
id = "captured-provider"
aliases = ["captured-alias"]
kind = "openai_compat"
base_url = "https://captured.example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
serves_bare_models = ["bare-model"]

[[models]]
model_id = %S
%s
base = "openai_chat"
supports_reasoning = %b
supports_tool_choice = true
supports_required_tool_choice = %b
|} (if bare then "bare-model" else "captured-model")
    (if bare then "" else "provider_name = \"captured-provider\"") reasoning reasoning in
  match Llm_provider.Model_catalog.of_toml_string ~source:"captured-binding-fixture" toml with
  | Ok catalog -> catalog | Error error -> Alcotest.fail error
;;

let captured_config ?(model_id = "captured-model") catalog =
  Agent_core_test_deps.selected_config ~model_id
    (Agent_core_test_deps.admit_catalogs ~models:(Some catalog)) "captured-provider"
;;

let test_selection_survives_model_replacement () =
  let module C = Llm_provider.Provider_config in
  let original = captured_catalog ~reasoning:false ~bare:false in
  let replacement = captured_catalog ~reasoning:true ~bare:false in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (original))));
  Fun.protect ~finally:Llm_provider.Catalog_snapshot.reset (fun () ->
    let config = captured_config original in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (replacement))));
    let config = {config with base_url="https://override.example.invalid";
      tool_choice=Some Llm_provider.Types.Any} in
    let frozen = C.freeze_for_request config in
    Alcotest.(check bool) "selected model policy remains the captured declaration" false
      (Llm_provider.Provider_config.request_capabilities_for_config frozen).supports_reasoning;
    Alcotest.(check bool) "actual forcing admission uses captured prohibition" true
      (Result.is_error (C.validate_tool_choice_request_typed frozen));
    Alcotest.(check (option string)) "endpoint override retains canonical identity"
      (Some "captured-provider") frozen.provider_id)
;;

let test_captured_anthropic_absence () =
  let catalog control =
    let toml = Printf.sprintf {|[[providers]]
id = "captured-provider"
kind = "anthropic"
base_url = "https://captured.example.invalid"
request_path = "/v1/messages"
auth = "none"
capabilities_base = "anthropic"
[[models]]
model_id = "captured-model"
provider_name = "captured-provider"
base = "anthropic"
%s
|} control in
    match Llm_provider.Model_catalog.of_toml_string ~source:"thinking-capture-fixture" toml with
    | Ok catalog -> catalog | Error error -> Alcotest.fail error in
  let original = catalog "" in
  let replacement = catalog "anthropic_thinking_control = \"adaptive_default\"" in
  let config = captured_config original in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (replacement))));
  Fun.protect ~finally:Llm_provider.Catalog_snapshot.reset (fun () ->
    let frozen = Llm_provider.Provider_config.freeze_for_request config in
    Alcotest.(check bool) "absent captured thinking control remains absent" true
      (Llm_provider.Provider_config.anthropic_thinking_control frozen = None))
;;

let test_selected_wire_base () =
  let toml = {|[[providers]]
id = "captured-provider"
kind = "openai_compat"
identity_kinds = ["openai_compat"]
base_url = "https://captured.example.invalid"
request_path = "/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
capabilities_base_by_identity_kind = { openai_compat = "cohere" }
[[models]]
model_id = "captured-model"
provider_name = "captured-provider"
base = "openai_chat"
|} in
  let catalog = match Llm_provider.Model_catalog.of_toml_string ~source:"wire-capture-fixture" toml with
    | Ok catalog -> catalog | Error error -> Alcotest.fail error in
  let check model =
    let config = captured_config ~model_id:model catalog in
    let config = {config with response_format=Llm_provider.Types.JsonSchema
      (Llm_provider.Types.Raw_schema (`Assoc ["type",`String "object"]))} in
    let body = Llm_provider.Backend_openai.build_request ~config
      ~messages:[Llm_provider.Types.user_msg "Return an object"] ()
      |> Yojson.Safe.from_string in
    Alcotest.(check string) "selected wire owns actual schema envelope"
      "json_object" Yojson.Safe.Util.(body |> member "response_format" |> member "type" |> to_string) in
  check "captured-model";
  check "undeclared-model"
;;

let () =
  Alcotest.run
    "request capabilities"
    [ ( "selection capture",
        [ Alcotest.test_case "a selected config outlives its catalog" `Quick
            test_selection_survives_model_replacement
        ; Alcotest.test_case "captured Anthropic absence" `Quick test_captured_anthropic_absence
        ; Alcotest.test_case "selected wire base controls model and provider fallback" `Quick
            test_selected_wire_base ])
    ; ( "policy authority",
        [ Alcotest.test_case "anonymous chat versus declared missing policy" `Quick
            test_anonymous_chat_defaults_do_not_restore_declared_missing_policy
        ; Alcotest.test_case "declared tool choices stay separate" `Quick
            test_declared_capabilities_keep_tool_choices_separate
        ; Alcotest.test_case "projected options match public admission" `Quick
            test_projected_options_match_public_admission
        ; Alcotest.test_case "missing model policy survives replacement" `Quick
            test_frozen_absence_survives_model_catalog_replacement ])
    ; ( "catalog"
      , [ Alcotest.test_case "wire fallback preserves provider authority" `Quick
            test_wire_fallback_preserves_provider_authority
        ; Alcotest.test_case
            "provider-scoped model catalog capabilities"
            `Quick
            test_capabilities_for_provider_config_uses_provider_scoped_model_catalog
        ; Alcotest.test_case
            "forced tool_choice provider invariants"
            `Quick
            test_forced_tool_choice_provider_invariants
        ; Alcotest.test_case
            "local capabilities not inflated by locality"
            `Quick
            test_local_openai_compat_capabilities_not_inflated_by_locality
        ; Alcotest.test_case
            "capabilities host-invariant local vs remote"
            `Quick
            test_capabilities_host_invariant_local_vs_remote
        ] )
    ]
;;
