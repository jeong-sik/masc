module A = Runtime_http_provider_addition

let existing =
  {|# operator note kept verbatim
[providers.codex_acct1]
display-name = "Codex · account1"
protocol = "codex-app-server"
command = "codex"
account-home = "/srv/accounts/codex-1"

[models."gpt-6.2-sol"]
api-name = "gpt-6.2-sol"
max-context = 272000
tools-support = true

[codex_acct1."gpt-6.2-sol"]
wizard-default = true
|}
;;

let parsed text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors ->
    Alcotest.failf
      "the text does not parse: %s"
      (String.concat
         "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
;;

let openai_catalog () =
  match A.catalog_models ~provider_id:"openai" with
  | Ok (display_name, models) -> display_name, models
  | Error error -> Alcotest.fail (A.error_message error)
;;

let test_catalog_models_filters_api_key_providers () =
  let display_name, models = openai_catalog () in
  Alcotest.(check string) "openai has friendly display name" "OpenAI" display_name;
  Alcotest.(check bool) "openai offers at least one tool-capable model" true (models <> []);
  List.iter
    (fun (model : A.model) ->
      Alcotest.(check bool) "model supports tools" true model.supports_tools;
      Alcotest.(check bool) "model has positive context" true (model.max_context > 0))
    models;
  Alcotest.(check bool)
    "openai offers gpt-5.5"
    true
    (List.exists (fun (m : A.model) -> String.equal m.id "gpt-5.5") models);
  (match A.catalog_models ~provider_id:"ollama" with
   | Error (A.Provider_takes_no_api_key "ollama") -> ()
   | Error error -> Alcotest.failf "unexpected ollama error: %s" (A.error_message error)
   | Ok _ -> Alcotest.fail "ollama must not accept an HTTP API key connection");
  (match A.catalog_models ~provider_id:"openai-image" with
   | Error (A.Provider_takes_no_api_key "openai-image") -> ()
   | Error error -> Alcotest.failf "unexpected openai-image error: %s" (A.error_message error)
   | Ok _ -> Alcotest.fail "openai-image must not accept a chat API key connection");
  match A.catalog_models ~provider_id:"no-such-provider" with
  | Error (A.Unknown_provider "no-such-provider") -> ()
  | Error error ->
    Alcotest.failf "unexpected unknown-provider error: %s" (A.error_message error)
  | Ok _ -> Alcotest.fail "unknown provider must be refused"
;;

let test_new_provider_and_additional_models () =
  let _display_name, catalog = openai_catalog () in
  let first =
    match
      A.make_new_provider
        ~provider_id:"openai"
        ~credential_path:"/srv/credentials/openai-api-key"
        ~catalog
        [ "gpt-5.5"; "gpt-4o" ]
    with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error)
  in
  let text, runtime_ids =
    match A.append first existing with
    | Ok result -> result
    | Error error -> Alcotest.fail (A.error_message error)
  in
  Alcotest.(check bool)
    "operator prefix stays verbatim"
    true
    (String.starts_with ~prefix:existing text);
  Alcotest.(check (list string))
    "first two runtime ids match slugs"
    [ "openai.openai-gpt-5-5"; "openai.openai-gpt-4o" ]
    runtime_ids;
  let config = parsed text in
  let provider =
    List.find (fun (p : Runtime_schema.provider) -> String.equal p.id "openai") config.providers
  in
  Alcotest.(check string) "display name is OpenAI" "OpenAI" provider.display_name;
  Alcotest.(check bool)
    "provider stores file credential"
    true
    (provider.credentials = Some (Runtime_schema.File "/srv/credentials/openai-api-key"));
  Alcotest.(check (option string))
    "default /chat/completions request_path is omitted"
    None
    provider.request_path;
  let bindings =
    List.filter
      (fun (b : Runtime_schema.binding) -> String.equal b.provider_id "openai")
      config.bindings
  in
  Alcotest.(check (list bool))
    "only the first model is wizard-default"
    [ true; false ]
    (List.map (fun (b : Runtime_schema.binding) -> b.wizard_default) bindings);
  (match A.append first text with
   | Error (A.Provider_already_declared "openai") -> ()
   | Error error -> Alcotest.failf "unexpected duplicate error: %s" (A.error_message error)
   | Ok _ -> Alcotest.fail "duplicate new provider must be refused");
  let more =
    match A.make_additional_models ~provider_id:"openai" ~catalog [ "gpt-4o-mini" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error)
  in
  let expanded_text, more_ids =
    match A.append more text with
    | Ok result -> result
    | Error error -> Alcotest.fail (A.error_message error)
  in
  Alcotest.(check (list string)) "appended runtime id" [ "openai.openai-gpt-4o-mini" ] more_ids;
  let expanded = parsed expanded_text in
  let openai_providers =
    List.filter (fun (p : Runtime_schema.provider) -> String.equal p.id "openai") expanded.providers
  in
  Alcotest.(check int) "provider table is not duplicated" 1 (List.length openai_providers);
  Alcotest.(check (list string))
    "declared model api names include all three"
    [ "gpt-5.5"; "gpt-4o"; "gpt-4o-mini" ]
    (A.declared_model_api_names expanded ~provider_id:"openai");
  let repeated =
    match A.make_additional_models ~provider_id:"openai" ~catalog [ "gpt-4o" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error)
  in
  match A.append repeated expanded_text with
  | Error (A.Binding_already_declared "openai.gpt-4o") -> ()
  | Error error -> Alcotest.failf "unexpected already-bound error: %s" (A.error_message error)
  | Ok _ -> Alcotest.fail "already-bound model must be refused"
;;

let test_slug_and_collision_checks () =
  Alcotest.(check string) "model slug normalizes punctuation" "openai-gpt-5-5" (A.model_slug "OpenAI/gpt-5.5");
  let _display_name, catalog = openai_catalog () in
  let synth =
    [ { A.id = "foo/bar"
      ; label = "foo/bar"
      ; max_context = 128000
      ; default_reasoning_effort = None
      ; supports_tools = true
      ; supports_image_input = None
      ; supports_streaming = true
      }
    ; { A.id = "foo.bar"
      ; label = "foo.bar"
      ; max_context = 128000
      ; default_reasoning_effort = None
      ; supports_tools = true
      ; supports_image_input = None
      ; supports_streaming = true
      }
    ]
  in
  (match A.make_additional_models ~provider_id:"openai" ~catalog:synth [ "foo/bar"; "foo.bar" ] with
   | Error (A.Model_slug_collision ("foo/bar", "foo.bar")) -> ()
   | Error error -> Alcotest.failf "unexpected collision error: %s" (A.error_message error)
   | Ok _ -> Alcotest.fail "colliding slugs must be refused");
  match A.make_additional_models ~provider_id:"openai" ~catalog [] with
  | Error A.No_models -> ()
  | Error error -> Alcotest.failf "unexpected empty error: %s" (A.error_message error)
  | Ok _ -> Alcotest.fail "empty model list must be refused"
;;

let () =
  Alcotest.run
    "runtime_http_provider_addition"
    [ ( "http_provider_addition"
      , [ Alcotest.test_case
            "catalog models filters API-key providers"
            `Quick
            test_catalog_models_filters_api_key_providers
        ; Alcotest.test_case
            "new provider and additional models round-trip through TOML"
            `Quick
            test_new_provider_and_additional_models
        ; Alcotest.test_case
            "slug normalization and collision checks"
            `Quick
            test_slug_and_collision_checks
        ] )
    ]
;;
