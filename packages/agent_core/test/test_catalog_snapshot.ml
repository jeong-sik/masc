open Llm_provider
module D = Catalog_snapshot

let ok = function Ok value -> value | Error message -> Alcotest.fail message
let admitted = function Ok value -> value | Error error -> Alcotest.fail (D.error_to_string error)
let models text = Model_catalog.of_toml_string ~source:"provider-declaration-fixture" text |> ok
let seed = models {|[[providers]]
id = "snapshot-provider"
aliases = ["old-alias"]
kind = "openai_compat"
base_url = "https://seed.example.invalid"
request_path = "/v1/chat/completions"
auth = "api-key"
default_model = "seed-model"
capabilities_base = "openai_chat"
|}
let snapshot () = D.of_model_catalog (Some seed) |> admitted
let entry declarations label = match D.find declarations label with
  | Some entry -> entry | None -> Alcotest.failf "missing declared identity %S" label

let test_missing_preset_fails_closed () =
  List.iter (fun id ->
    match Model_catalog.of_toml_string ~source:"missing provider policy"
      (Printf.sprintf {|[[providers]]
id = %S
kind = "openai_compat"
base_url = "https://example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
|} id) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "a provider id cannot supply a missing capability declaration")
    ["unmapped-fixture"; "openai"; "anthropic"]

let test_padded_auth_is_refused () =
  List.iter (fun value ->
    match Model_catalog.of_toml_string ~source:"padded auth"
      (Printf.sprintf {|[[providers]]
id = "padded-auth"
kind = "openai_compat"
base_url = "https://provider.example/v1"
request_path = "/chat/completions"
auth = %S
capabilities_base = "openai_chat"
|} value) with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "padded auth %S must be rejected" value)
    [ " api-key"; "api-key "; "none "; " api-key "; "bearer" ]

let with_publication run =
  let previous = D.current () in
  Fun.protect ~finally:(fun () -> D.publish previous) run

let test_raw_alias_scoped_precedence () = with_publication (fun () ->
  let model_catalog = models {|[[providers]]
id = "canonical-provider"
aliases = ["requested-alias"]
kind = "openai_compat"
base_url = "https://precedence.example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
[[models]]
model_id = "same-model"
provider_name = "requested-alias"
max_context_tokens = 2048
input_per_million = 7.0
output_per_million = 14.0
[[models]]
model_id = "same-model"
provider_name = "canonical-provider"
max_context_tokens = 8192
input_per_million = 9.0
output_per_million = 18.0
|} in
  D.publish (D.of_model_catalog (Some model_catalog) |> admitted);
  let config = Provider_config.make ~kind:OpenAI_compat ~provider_id:"requested-alias"
      ~model_id:"same-model" ~base_url:"https://raw.example.invalid" ()
    |> Provider_config.freeze_for_request in
  Alcotest.(check (option int)) "verbatim scoped row precedes canonical row"
    (Some 2048)
    (Option.bind (Provider_config.capabilities_for_config_model config)
       (fun caps -> caps.Capabilities.max_context_tokens));
  let input = Option.map (fun (price : Pricing.pricing) -> price.input_per_million) in
  Alcotest.(check (option (float 0.000001))) "captured request preserves requested alias price"
    (Some 7.) (input (Pricing.pricing_for_model (Provider_config.pricing_source config) "same-model"));
  Alcotest.(check (option (float 0.000001))) "price observation preserves requested alias price"
    (Some 7.) (input (Pricing.pricing_for_model_opt
      ~provider:(Model_catalog.Declared_provider "requested-alias") "same-model")))

let test_token_does_not_use_bare_row () = with_publication (fun () ->
  let model_catalog = models {|[[providers]]
id = "token-provider"
kind = "ollama"
base_url = "https://token.example.invalid"
request_path = "/api/chat"
auth = "none"
capabilities_base = "ollama"
serves_bare_models = ["bare-token"]
[[models]]
model_id = "bare-token"
base = "ollama"
thinking_control_format = "chat_template_token"
thinking_control_token = "<|bare|>"
|} in
  D.publish (D.of_model_catalog (Some model_catalog) |> admitted);
  List.iter (fun (label, provider) ->
    Alcotest.(check bool) "generic capability lookup permits this exact bare row" true
      (Option.is_some (Capabilities.for_provider_model_id ~wire:None ~provider ~model_id:"bare-token"));
    Alcotest.(check (option string)) "token getter still requires an exact scoped row" None
      (Capabilities.thinking_control_token_for_provider_model_id
        ~provider_label:label ~model_id:"bare-token"))
    ["token-provider", Model_catalog.Declared_provider "token-provider";
     "ollama", Model_catalog.Anonymous_wire Provider_kind.Ollama])

let test_provider_required_fields () =
  let fields = [
    "id", "\"openai\"";
    "kind", "\"openai_compat\"";
    "base_url", "\"https://required.example.invalid\"";
    "request_path", "\"/v1/chat/completions\"";
    "auth", "\"none\"";
    "capabilities_base", "\"models_only\"" ] in
  let decode fields =
    "[[providers]]\n" ^ String.concat "\n"
      (List.map (fun (key, value) -> key ^ " = " ^ value) fields)
    |> Model_catalog.of_toml_string ~source:"required provider declarations" in
  (match decode fields with Ok _ -> ()
    | Error detail -> Alcotest.fail detail);
  List.iter (fun (omitted, _) ->
    match decode (List.filter (fun (key, _) -> not (String.equal key omitted)) fields) with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "provider admitted without required %s" omitted) fields;
  List.iter (fun value ->
    match decode (List.map (fun (key, prior) -> key,
      if String.equal key "capabilities_base" then value else prior) fields) with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "invalid capability declaration admitted: %s" value)
    ["true"; "12"; "\"\""; "\"unknown-preset\""; "\" models_only \"";
      "\"openai_compat_typo\""];
  (match Model_catalog.of_toml_string ~source:"model row cannot name provider policy"
    {|[[models]]
model_id = "invalid-model-base"
base = "models_only"
|} with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "provider-only models_only choice accepted as a model preset")

let test_packaged_openai_is_models_only () =
  let catalog = Model_catalog.load_default () |> ok in
  let snapshot = D.of_model_catalog (Some catalog) |> admitted in
  Alcotest.(check bool) "packaged OpenAI has no provider-wide policy" true
    ((entry snapshot "openai").capabilities = None);
  let policy model_id = Capabilities.resolve_snapshot_request_policy ~snapshot
      ~wire:Provider_kind.OpenAI_compat ~provider_id:"openai" ~model_id
    |> Capabilities.request_policy_capabilities in
  Alcotest.(check bool) "packaged exact GPT-4o policy remains available" true
    (Option.fold ~none:false ~some:(fun capabilities -> capabilities.Capabilities.supports_structured_output)
      (policy "gpt-4o"));
  Alcotest.(check bool) "undeclared GPT-4o variant inherits no provider policy" true
    (policy "gpt-4o-unlisted-fixture" = None)

let test_models_only_refuses_provider_wide_wire_override () =
  match Model_catalog.of_toml_string ~source:"contradictory models-only provider"
    {|[[providers]]
id = "contradictory"
kind = "openai_compat"
identity_kinds = ["openai_compat", "ollama"]
base_url = "https://models-only.example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "models_only"
capabilities_base_by_identity_kind = { ollama = "ollama" }
|} with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "models-only provider admitted a provider-wide wire preset"

let test_typed_view_cannot_retain_wire_policy_after_models_only () =
  let catalog = models {|[[providers]]
id = "typed-view"
kind = "anthropic"
identity_kinds = ["anthropic", "openai_compat"]
base_url = "https://typed-view.example.invalid"
request_path = "/v1/messages"
auth = "none"
capabilities_base = "anthropic"
capabilities_base_by_identity_kind = { openai_compat = "openai_chat_extended" }
|} in
  let admit catalog = D.of_model_catalog (Some catalog) |> admitted in
  let policy snapshot wire = Capabilities.resolve_snapshot_request_policy
    ~snapshot ~wire ~provider_id:"typed-view" ~model_id:"unknown-model"
    |> Capabilities.request_policy_capabilities in
  Alcotest.(check bool) "explicit wire default is a real positive control" true
    (Option.is_some (policy (admit catalog) Provider_kind.OpenAI_compat));
  let provider = match Model_catalog.provider_entries catalog with
    | [provider] -> provider | _ -> Alcotest.fail "expected one typed provider" in
  let models_only = {provider with
    capability_policy=Model_provider_catalog.Models_only} in
  let view = Model_catalog.with_provider_entry catalog models_only in
  let snapshot = admit view in
  Alcotest.(check bool) "typed view exposes no provider-wide record" true
    ((entry snapshot "typed-view").capabilities = None);
  List.iter (fun wire ->
    Alcotest.(check bool) "typed models-only state retains no hidden wire preset" true
      (policy snapshot wire = None)) [Provider_kind.Anthropic;OpenAI_compat]

let test_shared_identity_is_refused () =
  let row id aliases = Printf.sprintf {|[[providers]]
id = %S
aliases = [%s]
kind = "openai_compat"
base_url = "https://%s.example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
|} id (String.concat ", " (List.map (Printf.sprintf "%S") aliases)) id in
  let admit rows =
    D.of_model_catalog (Some (models (String.concat "\n" rows))) in
  List.iter (fun (label, second_aliases, identity) ->
    match admit [row "first" ["shared"]; row "second" second_aliases] with
    | Error (D.Conflicting_identity conflict) ->
      Alcotest.(check string) (label ^ ": the shared identity") identity conflict.identity;
      Alcotest.(check (list string)) (label ^ ": both providers") ["first";"second"]
        conflict.provider_ids
    | Ok _ -> Alcotest.failf "%s was admitted" label)
    [ "an alias of two providers", ["shared"], "shared"
    ; "an alias that differs only in case", ["Shared"], "shared"
    ; "an alias that is another provider's id", ["first"], "first" ];
  Alcotest.(check bool) "providers with their own aliases are admitted" true
    (Result.is_ok (admit [row "first" ["shared"]; row "second" ["other"]]))

let test_publication_lifetime () = with_publication (fun () ->
  D.reset ();
  let embedded = D.observe () in
  let selected = D.selection embedded in
  let replacement = snapshot () in
  Domain.spawn (fun () -> D.publish replacement; D.reset ()) |> Domain.join;
  Alcotest.(check bool) "restoring the default cannot revive the observation"
    false (D.is_current embedded);
  Alcotest.(check bool) "the captured default remains available"
    true (D.selection embedded == selected);
  D.publish replacement;
  let active = D.observe () in
  Alcotest.(check bool) "the observed pair is current"
    true (D.is_current active && D.selection active == replacement);
  D.publish replacement;
  Alcotest.(check bool) "a new publish of the same value starts a new lifetime"
    false (D.is_current active))

let () = Alcotest.run "catalog snapshot"
  ["admission",[
    "selection lifetime and publication lifetime",`Quick,test_publication_lifetime;
    "missing capability base",`Quick,test_missing_preset_fails_closed;
    "an identity shared by two providers",`Quick,test_shared_identity_is_refused;
    "padded or unknown auth",`Quick,test_padded_auth_is_refused;
    "provider fields require explicit declarations",`Quick,test_provider_required_fields;
    "models-only forbids provider-wide wire policy",`Quick,test_models_only_refuses_provider_wide_wire_override;
    "typed view cannot retain wire policy in models-only state",`Quick,test_typed_view_cannot_retain_wire_policy_after_models_only];
   "consumers",[
    "packaged OpenAI retains only exact model policy",`Quick,test_packaged_openai_is_models_only];
   "replacement policy",[
    "raw requested alias retains exact scoped precedence",`Quick,test_raw_alias_scoped_precedence;
    "token lookup does not gain bare fallback",`Quick,test_token_does_not_use_bare_row]]
