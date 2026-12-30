open Llm_provider

let get = function Ok value -> value | Error detail -> Alcotest.fail detail

let catalog_source_with_default duration = Printf.sprintf {|
[[providers]]
id = "catalog-provider"
kind = "openai_compat"
base_url = "https://catalog.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
%s
serves_bare_models = ["catalog-model"]
[[models]]
model_id = "catalog-model"
supported_models = ["catalog-model"]
supports_reasoning = true
|} duration

let catalog_source = catalog_source_with_default ""

let with_catalog run =
  let previous = Llm_provider.Catalog_snapshot.current () in
  let catalog = get (Model_catalog.of_toml_string ~source:"composition fixture" catalog_source) in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous) (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog)))); run catalog)

let selected_config catalog =
  Agent_core_test_deps.selected_config ~model_id:"catalog-model"
    (Agent_core_test_deps.admit_catalogs ~models:(Some catalog)) "catalog-provider"

let raw_config () = Provider_config.make ~kind:OpenAI_compat ~provider_id:"catalog-provider"
    ~model_id:"catalog-model" ~base_url:"https://catalog.invalid" ()

let resolved config = match Provider_config.capabilities_for_config_model config with
  | Some caps -> caps | None -> Alcotest.fail "exact admitted model policy disappeared"

let test_catalog_allowlist projection () = with_catalog (fun catalog ->
  let caps = projection catalog in
  Alcotest.(check (option (list string))) "catalog allow-list reaches the resolved policy"
    (Some ["catalog-model"]) caps.Capabilities.supported_models)

let test_bare_row_has_one_base () = with_catalog (fun catalog ->
  let selected = resolved (selected_config catalog) in
  let raw = resolved (raw_config ()) in
  Alcotest.(check bool) "provider-independent row has the same tools policy through selection"
    raw.supports_tools selected.supports_tools;
  Alcotest.(check bool) "base-less bare model does not inherit provider tool support" false
    selected.supports_tools)

(* [lines] continue the last table of [catalog_source], the bare model row. *)
let catalog_with lines =
  Model_catalog.of_toml_string ~source:"composition fixture" (catalog_source ^ lines) |> get

let with_catalog_value catalog run =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
    (fun () -> (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog)))); run ())

let test_row_selected_and_raw_agree () =
  let catalog = catalog_with {|max_context_tokens = 65536
emits_usage_tokens = false
anthropic_thinking_control = "adaptive_default"
|} in
  with_catalog_value catalog (fun () ->
    let selected = resolved (selected_config catalog) and raw = resolved (raw_config ()) in
    Alcotest.(check bool) "all capability fields agree across selected and raw paths" true (selected=raw);
    Alcotest.(check (option int)) "the row's context reaches request policy" (Some 65536) selected.max_context_tokens;
    Alcotest.(check bool) "a base-less row does not inherit provider tools" false selected.supports_tools;
    Alcotest.(check bool) "the row's usage declaration survives projection" false selected.emits_usage_tokens;
    Alcotest.(check (option (list string))) "the row's model allow-list survives"
      (Some ["catalog-model"]) selected.supported_models;
    Alcotest.(check bool) "thinking control is read from the same row" true
      (Agent_core_test_deps.anthropic_policy_at
        ~provider:(Model_catalog.Declared_provider "catalog-provider") "catalog-model"
       =Some Capabilities.Anthropic_adaptive_default))

let test_row_policy_reaches_request_body () =
  let catalog = catalog_with {|base = "openai_chat"
max_output_tokens = 17
thinking_control_format = "reasoning_effort"
accepted_reasoning_efforts = ["high"]
|} in
  with_catalog_value catalog (fun () ->
    let selected=selected_config catalog in
    List.iter (fun config ->
      let config={config with Provider_config.max_tokens=Some 64;
        reasoning_effort=Some Reasoning_effort.High} in
      let body=Backend_openai_request.build_request_assoc ~config
        ~messages:[Types.user_msg "return an answer"] () in
      let open Yojson.Safe.Util in
      Alcotest.(check int) "the row's output ceiling reaches the serialized request"
        17 (body |> member "max_tokens" |> to_int);
      Alcotest.(check string) "the row's reasoning dialect reaches the serialized request"
        "high" (body |> member "reasoning_effort" |> to_string))
      [selected;raw_config ();{selected with Provider_config.base_url="https://rotated.invalid"}])

let test_scoped_shadow_and_provider_isolation () =
  let catalog = catalog_with {|max_context_tokens = 65536
anthropic_thinking_control = "adaptive_default"
[[models]]
model_id = "new-model"
max_context_tokens = 8888
[[models]]
model_id = "catalog-model"
provider_name = "catalog-provider"
max_context_tokens = 1234
|} in
  with_catalog_value catalog (fun () ->
    let selected=resolved (selected_config catalog) in
    Alcotest.(check (option int)) "scoped row shadows the bare row" (Some 1234) selected.max_context_tokens;
    Alcotest.(check bool) "scoped absence does not borrow bare thinking" true
      (Agent_core_test_deps.anthropic_policy_at
        ~provider:(Model_catalog.Declared_provider "catalog-provider") "catalog-model"=None);
    List.iter (fun provider ->
      Alcotest.(check bool) "unowned bare row grants no capabilities" true
        (Agent_core_test_deps.capabilities_at ~wire:Provider_kind.OpenAI_compat
          ~provider "new-model"=None))
      [Model_catalog.Declared_provider "unknown";Model_catalog.Anonymous_wire Provider_kind.OpenAI_compat];
    Alcotest.(check (option int)) "anonymous native reads the bare row"
      (Some 8888) (resolved (Provider_config.make ~kind:Anthropic ~model_id:"new-model"
        ~base_url:"https://native.invalid" ())).max_context_tokens)

let test_frozen_selection_and_endpoint () =
  let first=catalog_with "max_context_tokens = 4096\n"
  and second=catalog_with "max_context_tokens = 65536\n" in
  with_catalog_value first (fun () ->
    let selected=selected_config first in
    let raw=raw_config () in
    let frozen=Provider_config.freeze_for_request raw in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (second))));
    List.iter (fun config ->
      Alcotest.(check (option int)) "admitted policy survives catalog replacement"
        (Some 4096) (resolved config).max_context_tokens) [selected;frozen];
    Alcotest.(check (option int)) "new raw request sees the replacement"
      (Some 65536) (resolved raw).max_context_tokens;
    Alcotest.(check (option int)) "new selected binding sees the replacement"
      (Some 65536) (resolved (selected_config second)).max_context_tokens;
    Alcotest.(check bool) "endpoint override preserves selected policy" true
      (resolved selected=resolved {selected with Provider_config.base_url="https://rotated.invalid"}))

let test_cache_default_is_frozen () =
  let catalog duration =
    Model_catalog.of_toml_string ~source:"cache policy"
      (catalog_source_with_default duration) |> get
  in
  let first = catalog "default_cache_ttl_s = 300.0" in
  let replacement = catalog "default_cache_ttl_s = 900.0" in
  let response : Types.api_response =
    { id = "response"; model = "catalog-model"; stop_reason = EndTurn
    ; content = [ Text "ok" ]; unreadable_tool_uses = []; usage = None; telemetry = None }
  in
  let verify ?(input = response) ?(lifetime = Some (Types.Provider_default : Types.cache_write_lifetime))
        label config expected =
    let response = Complete_common.patch_telemetry input ~config (Some 100) in
    let telemetry = Option.get response.telemetry in
    let decoded = Types.inference_telemetry_to_yojson telemetry
                  |> Types.inference_telemetry_of_yojson |> get in
    Alcotest.(check bool) (label ^ " (policy)") true (decoded.cache_write_lifetime = lifetime);
    Alcotest.(check bool) label true (decoded.cache_default_ttl = expected)
  in
  with_catalog_value first (fun () ->
    let selected = selected_config first in
    let raw = raw_config () in
    let frozen = Provider_config.freeze_for_request raw in
    let undeclared = selected_config (catalog "") in
    with_catalog_value replacement (fun () ->
      List.iter (fun config -> verify "the first policy survives a reload" config
        (Some (Types.Ttl_seconds 300.))) [ selected; frozen ];
      verify "a new selection captures the new declaration" (selected_config replacement)
        (Some (Types.Ttl_seconds 900.));
      verify "an explicit lack of a declaration is frozen too" undeclared
        (Some Types.Ttl_undeclared);
      verify "unbound response cannot consult the live catalog" raw None;
      verify "a new model invalidates the binding"
        { frozen with model_id = "unlisted-model" } None;
      verify ~lifetime:(Some Types.One_hour) "a requested hour overrides the default"
        { frozen with cache_extended_ttl = true } None;
      verify ~lifetime:None "an explicit context-cache duration is a separate control"
        { frozen with explicit_context_cache_ttl_s = Some 45 } None;
      let wire =
        {|{"id":"c","model":"catalog-model","choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":20,"completion_tokens":2,"prompt_tokens_details":{"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10}}}}|}
      in
      let fixed_lifetime =
        match Backend_openai_parse.parse_openai_response_result wire with
        | Ok response -> response
        | Error _ -> Alcotest.fail "expected OpenAI cache write response"
      in
      verify ~input:fixed_lifetime ~lifetime:None
        "the wire 30-minute write cannot borrow the configured 300-second expiry" frozen None;
      let mixed =
        { Types.default_inference_telemetry with
          cache_write_lifetime = Some One_hour
        ; reported_cache_usage =
            Some { cache_creation_input_tokens = Some 3; cache_read_input_tokens = Some 1 }
        ; cache_write_breakdown =
            Some { provider_default_input_tokens = 1; one_hour_input_tokens = 2
                 ; twelve_hour_input_tokens = 0; rejected_fields = [] } }
      in
      verify ~input:{ response with telemetry = Some mixed } ~lifetime:None
        "patching cannot turn a mixed report into the configured policy" frozen None))

let test_catalog_usage_flag () =
  let catalog=Model_catalog.of_toml_string ~source:"usage declaration"
    "[[models]]\nmodel_id=\"usage-model\"\nemits_usage_tokens=false\n" |> get in
  with_catalog_value catalog (fun () ->
    let caps=Option.get (Capabilities.for_model_id "usage-model") in
    Alcotest.(check bool) "TOML usage flag reaches the same projection" false caps.emits_usage_tokens);
  Alcotest.(check bool) "wrong TOML usage flag type is rejected" true
    (Result.is_error (Model_catalog.of_toml_string ~source:"bad usage declaration"
      "[[models]]\nmodel_id=\"usage-model\"\nemits_usage_tokens=\"false\"\n"))

let () = Alcotest.run "Model catalog composition"
  ["resolution",[
    Alcotest.test_case "bare catalog keeps model allow-list" `Quick
      (test_catalog_allowlist (fun _ -> match Capabilities.for_model_id "catalog-model" with
        | Some caps -> caps | None -> Alcotest.fail "model lookup failed"));
    Alcotest.test_case "raw provider config keeps model allow-list" `Quick
      (test_catalog_allowlist (fun _ -> resolved (raw_config ())));
    Alcotest.test_case "selected provider keeps model allow-list" `Quick
      (test_catalog_allowlist (fun catalog -> resolved (selected_config catalog)));
    Alcotest.test_case "selected and raw bare-row bases agree" `Quick test_bare_row_has_one_base
    ; Alcotest.test_case "one row agrees across request paths" `Quick test_row_selected_and_raw_agree
    ; Alcotest.test_case "a row's policy reaches the serialized request" `Quick test_row_policy_reaches_request_body
    ; Alcotest.test_case "scoped shadowing and provider isolation" `Quick test_scoped_shadow_and_provider_isolation
    ; Alcotest.test_case "selected and frozen policies survive replacement" `Quick test_frozen_selection_and_endpoint
    ; Alcotest.test_case "cache lifetime follows the selected policy" `Quick test_cache_default_is_frozen
    ; Alcotest.test_case "usage declaration is typed" `Quick test_catalog_usage_flag
  ]]
