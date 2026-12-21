let execution_for_binding config binding =
  Runtime_adapter.materialize_execution
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.execution_materialization) -> selected.execution)
;;

let test_installer_declarations () =
  let specs = Yojson.Safe.from_file "fixtures/runtime-setup-specs.json" |> Yojson.Safe.Util.to_list in
  List.iter (fun json ->
    let open Yojson.Safe.Util in
    let spec = match Runtime_setup_spec.of_json json with
      | Ok spec -> spec | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
    let rendered = Runtime_setup_spec.render spec in
    let whole = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String rendered.runtime_id) ^ "\n" ^ rendered.runtime_toml in
    match Runtime_toml.parse_string whole with
    | Error _ -> Alcotest.fail "rendered fragment is not native runtime TOML"
    | Ok config ->
      let model = List.hd config.Runtime_schema.models in
      let binding = List.hd config.bindings in
      Alcotest.check Alcotest.string "selected API model survives rendering"
        (json |> member "model" |> to_string) model.api_name;
      Alcotest.check (Alcotest.option Alcotest.int) "declared context survives rendering"
        (Some (json |> member "max_context" |> to_int)) model.max_context;
      Alcotest.check Alcotest.string "binding uses the account connection"
        (Runtime_setup_spec.provider_id spec) binding.provider_id;
      Alcotest.check Alcotest.string "rendered identity resolves to its binding"
        rendered.runtime_id (Runtime_schema.binding_key binding)) specs
let test_rejects_invalid_transport_claims () =
  let valid = {|{"choice":"codex","model":"m","max_context":1024,"tools":true,"streaming":true}|} in
  let fields = match Yojson.Safe.from_string valid with `Assoc fields -> fields | _ -> assert false in
  List.iter (fun spec ->
    Alcotest.check Alcotest.bool "invalid specification refused" true
      (Result.is_error (Runtime_setup_spec.of_json spec))) [
      `Assoc (("model",`String "another")::fields);
      `Assoc (("secret",`String "must-not-enter-spec")::fields);
      `Assoc (("endpoint",`String "https://unrelated.invalid")::fields);
      `Assoc (("max_context",`Bool true)::List.remove_assoc "max_context" fields)];
  let invalid = {|{"choice":"messages","model":"m","max_context":1024,"tools":true,"streaming":true,"endpoint":"https://fixture.invalid","provider_kind":"openai_compat"}|} in
  Alcotest.check Alcotest.bool "messages cannot disguise OpenAI wire semantics" true
    (Result.is_error (Runtime_setup_spec.of_json (Yojson.Safe.from_string invalid)))
(* An answer left out and the same answer written with its default are one
   answer, so they are one connection.
   The inventory fills [provider_kind] on every round trip, so before identity
   came from the parsed value, adding an endpoint and reconfiguring it produced
   two ids for one endpoint — the second arriving as a duplicate row beside a
   stale one, because the batch appends an id it has not seen. *)
let test_one_answer_is_one_connection () =
  let id input =
    match Runtime_setup_spec.of_json (Yojson.Safe.from_string input) with
    | Ok spec -> (Runtime_setup_spec.render spec).runtime_id
    | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
  let base = {|"choice":"vllm","model":"m","max_context":8192,"tools":true,"streaming":false,"endpoint":"http://h:9/v1"|} in
  let bare = id ("{" ^ base ^ "}") in
  Alcotest.check Alcotest.string "a dialect written as its own default is the same connection"
    bare (id ("{" ^ base ^ {|,"provider_kind":"openai_compat"|} ^ "}"));
  Alcotest.check Alcotest.string "an empty credential name is no credential, not another one"
    bare (id ("{" ^ base ^ {|,"api_key_env":""|} ^ "}"));
  List.iter (fun (label, changed) ->
    Alcotest.check Alcotest.bool label true (bare <> id ("{" ^ changed ^ "}")))
    [ "a different dialect is a different connection",
      base ^ {|,"provider_kind":"glm"|}
    ; "a different endpoint is a different connection",
      {|"choice":"vllm","model":"m","max_context":8192,"tools":true,"streaming":false,"endpoint":"http://other:9/v1"|}
    ; "a different model is a different connection",
      {|"choice":"vllm","model":"m2","max_context":8192,"tools":true,"streaming":false,"endpoint":"http://h:9/v1"|}
    ; "a different window is a different connection",
      {|"choice":"vllm","model":"m","max_context":4096,"tools":true,"streaming":false,"endpoint":"http://h:9/v1"|} ]
let test_official_client_account_selection_is_identity () =
  let render choice home =
    let fields = ["choice", `String choice; "model", `String "fixture-model";
      "max_context", `Int 8192; "tools", `Bool true; "streaming", `Bool true]
      @ (match home with None -> [] | Some path -> ["account_home", `String path]) in
    match Runtime_setup_spec.of_json (`Assoc fields) with
    | Ok spec -> Runtime_setup_spec.render spec
    | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
  List.iter (fun choice ->
    let old = render choice None in
    let first = render choice (Some "/synthetic/account-a") in
    let second = render choice (Some "/synthetic/account-b") in
    Alcotest.(check bool) "selected account differs from ambient identity" false
      (String.equal old.runtime_id first.runtime_id);
    Alcotest.(check bool) "different selected accounts cannot overwrite each other" false
      (String.equal first.runtime_id second.runtime_id);
    let whole = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String first.runtime_id)
      ^ "\n" ^ first.runtime_toml in
    match Runtime_toml.parse_string whole with
    | Error _ -> Alcotest.fail "selected account rendering must parse"
    | Ok config ->
      let provider = List.hd config.Runtime_schema.providers in
      Alcotest.(check (option string)) "account home survives rendering"
        (Some "/synthetic/account-a") provider.account_home)
    ["claude_code"; "codex"]

let test_empty_selected_account_never_becomes_ambient () =
  List.iter (fun choice ->
    let fields = ["choice", `String choice; "model", `String "fixture-model";
      "max_context", `Int 8192; "tools", `Bool true; "streaming", `Bool true;
      "account_home", `String ""] in
    Alcotest.(check bool) "explicit empty account is refused" true
      (Result.is_error (Runtime_setup_spec.of_json (`Assoc fields))))
    ["claude_code"; "codex"]

(* Discovery lists Codex models from the declared provider's account home;
   the saved provider must keep that home or it renders the ambient
   account instead. *)
let test_codex_account_home_preserved () =
  let parse input =
    match Runtime_setup_spec.of_json (Yojson.Safe.from_string input) with
    | Ok spec -> spec | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
  let base = {|"choice":"codex","model":"m","max_context":1024,"tools":true,"streaming":true|} in
  let spec = parse ("{" ^ base ^ {|,"account_home":"/accounts/a"|} ^ "}") in
  let rendered = Runtime_setup_spec.render spec in
  let whole = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String rendered.runtime_id) ^ "\n" ^ rendered.runtime_toml in
  let home = match Runtime_toml.parse_string whole with
    | Ok parsed -> (match parsed.Runtime_schema.providers with
      | [ provider ] -> provider.Runtime_schema.account_home
      | _ -> Alcotest.fail "rendered fragment declares one provider")
    | Error _ -> Alcotest.fail "rendered account-home is not native runtime TOML" in
  Alcotest.check (Alcotest.option Alcotest.string) "saved provider keeps the discovered account home"
    (Some "/accounts/a") home;
  let other = (Runtime_setup_spec.render (parse ("{" ^ base ^ {|,"account_home":"/accounts/b"|} ^ "}"))).runtime_id in
  let ambient = (Runtime_setup_spec.render (parse ("{" ^ base ^ "}"))).runtime_id in
  Alcotest.check Alcotest.bool "different account homes are different connections" true (rendered.runtime_id <> other);
  Alcotest.check Alcotest.bool "a declared home leaves the ambient identity" true (rendered.runtime_id <> ambient);
  List.iter (fun (label, input) ->
    Alcotest.check Alcotest.bool label true
      (Result.is_error (Runtime_setup_spec.of_json (Yojson.Safe.from_string input))))
    [ "a relative account home is refused",
      "{" ^ base ^ {|,"account_home":"accounts/a"|} ^ "}"
    ; "an HTTP connection cannot carry an account home",
      {|{"choice":"messages","model":"m","max_context":1024,"tools":true,"streaming":true,"endpoint":"https://fixture.invalid","provider_kind":"anthropic","account_home":"/accounts/a"}|} ]
(* Human-readable prefixes keep the client and model recognizable. The
   hashes distinguish account connections and model declarations separately. *)
let test_id_names_the_client_and_the_model () =
  let render model =
    let input = Printf.sprintf
      {|{"choice":"vllm","model":%s,"max_context":8192,"tools":true,"streaming":false,"endpoint":"http://h:9/v1"}|}
      (Yojson.Safe.to_string (`String model)) in
    match Runtime_setup_spec.of_json (Yojson.Safe.from_string input) with
    | Ok spec -> Runtime_setup_spec.render spec
    | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
  let rendered = render "meta-llama/Llama-3.1:8b" in
  let id = rendered.runtime_id in
  let split_last sep text = match String.rindex_opt text sep with
    | Some at -> String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1)
    | None -> Alcotest.fail (Printf.sprintf "%S has no %C" text sep) in
  let provider, model_key = match String.index_opt id '.' with
    | Some at -> String.sub id 0 at, String.sub id (at + 1) (String.length id - at - 1)
    | None -> Alcotest.fail (Printf.sprintf "%S has no provider.model split" id) in
  let client, provider_hash = split_last '_' provider in
  let model, model_hash = split_last '_' model_key in
  Alcotest.check Alcotest.string "the provider names the client" "vllm" client;
  Alcotest.check Alcotest.string "the model key names the model" "meta-llama-Llama-3.1-8b" model;
  let korean = (render "gpt 모델").runtime_id in
  Alcotest.check Alcotest.string "each Hangul syllable becomes one '-'" "gpt---"
    (fst (split_last '_' (snd (split_last '.' korean))));
  Alcotest.check Alcotest.bool "a short hash follows the client" true
    (String.length provider_hash = 8
     && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) provider_hash);
  Alcotest.check Alcotest.bool "a model declaration has its own identity" true
    (String.length model_hash = 8 && provider_hash <> model_hash);
  let whole = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String id) ^ "\n" ^ rendered.runtime_toml in
  Alcotest.check Alcotest.bool "the rendered connection parses as configuration" true
    (Result.is_ok (Runtime_toml.parse_string whole))
let test_image_declaration_survives_native_save () =
  List.iter (fun declaration ->
    let fields = ["choice", `String "codex"; "model", `String "selected-model";
      "max_context", `Int 750000; "tools", `Bool true; "streaming", `Bool true]
      @ (match declaration with None -> [] | Some value -> ["supports_image_input", `Bool value]) in
    let spec = match Runtime_setup_spec.of_json (`Assoc fields) with
      | Ok spec -> spec | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
    let rendered = Runtime_setup_spec.render spec in
    let whole = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String rendered.runtime_id)
      ^ "\n" ^ rendered.runtime_toml in
    match Runtime_toml.parse_string whole with
    | Error _ -> Alcotest.fail "saved native connection does not load"
    | Ok config ->
      match config.models with
      | [model] ->
        Alcotest.check (Alcotest.option Alcotest.bool) "image declaration survives save"
          declaration (Option.bind model.capabilities
            (fun caps -> caps.Runtime_schema.supports_image_input));
        Alcotest.check (Alcotest.option Alcotest.int) "context is preserved"
          (Some 750000) model.max_context
      | _ -> Alcotest.fail "expected one saved model") [None; Some false; Some true]

let test_catalog_image_declarations_survive_discovery_and_save () =
  let module Catalog = Llm_provider.Model_catalog in
  let module Discovery = Runtime_model_discovery in
  let load declaration =
    let source = {|
[[providers]]
id = "image-fixture"
aliases = ["image-alias"]
kind = "openai_compat"
identity_kinds = ["openai_compat", "anthropic"]
base_url = "https://fixture.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat"
capabilities_base_by_identity_kind = { anthropic = "mimo" }
serves_bare_models = ["bare", "shadowed"]

[[providers]]
id = "claude"
kind = "anthropic"
base_url = "https://api.anthropic.com"
request_path = "/v1/messages"
auth = "api-key"
capabilities_base = "anthropic"

[[models]]
model_id = "omitted"
provider_name = "image-fixture"
base = "glm"
|} ^ (match declaration with None -> "" | Some value ->
      "supports_image_input = " ^ string_of_bool value ^ "\n") ^ {|
[[models]]
model_id = "provider-base"
provider_name = "image-fixture"
[[models]]
model_id = "base-false"
provider_name = "image-fixture"
base = "mimo"
[[models]]
model_id = "row-false"
provider_name = "image-fixture"
base = "anthropic"
supports_image_input = false
[[models]]
model_id = "row-true"
provider_name = "image-fixture"
base = "mimo"
supports_image_input = true
[[models]]
model_id = "wire-base"
provider_name = "image-fixture"
base = "anthropic"
[[models]]
model_id = "bare"
base = "anthropic"
[[models]]
model_id = "shadowed"
base = "anthropic"
[[models]]
model_id = "shadowed"
provider_name = "image-fixture"
base = "glm"
[[models]]
model_id = "foreign"
provider_name = "other-account"
base = "anthropic"
|} ^ String.concat "" (List.map (fun base ->
      "\n[[models]]\nmodel_id = " ^ Yojson.Safe.to_string (`String base)
      ^ "\nprovider_name = \"image-fixture\"\nbase = " ^ Yojson.Safe.to_string (`String base) ^ "\n")
      ["openai_chat_extended";"openrouter";"ollama_cloud";"nvidia"]) in
    match Catalog.of_toml_string ~source:"image-declaration-fixture" source with
    | Ok catalog -> catalog | Error error -> Alcotest.fail error in
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let original = Snapshot.current () in
  let publish image =
    match Snapshot.of_catalogs ~models:(Some (load image)) ~providers:None with
    | Ok snapshot -> Snapshot.publish snapshot
    | Error error -> Alcotest.fail (Snapshot.error_to_string error) in
  Fun.protect ~finally:(fun () -> Snapshot.publish original) (fun () ->
    publish None;
    let discover ?(protocol=Discovery.Openai) provider rows =
      let connection : Discovery.connection = {
        protocol; provider; endpoint="https://fixture.invalid/v1"; credential=None } in
      Discovery.discover_with ~get:(fun ~url:_ -> Ok (Yojson.Safe.to_string (`Assoc ["data",`List rows])))
        connection |> Result.get_ok in
    let names = ["omitted";"provider-base";"base-false";"row-false";"row-true";
      "wire-base";"bare";"shadowed";"foreign";"unknown-model";
      "openai_chat_extended";"openrouter";"ollama_cloud";"nvidia"] in
    let rows = List.map (fun id -> `Assoc ["id",`String id]) names in
    let image models id =
      (List.find (fun (model:Discovery.model) -> model.id=id) models).supports_image_input in
    let models = discover (Discovery.Named_provider "image-alias") rows in
    let check message id expected = Alcotest.(check (option bool)) message expected (image models id) in
    List.iter (fun id -> check "defaults and foreign or missing rows are not declarations" id None)
      ["omitted";"shadowed";"foreign";"unknown-model"];
    List.iter (fun id -> check "explicit base declarations survive inheritance" id (Some true))
      ["provider-base";"wire-base";"bare";"openai_chat_extended";"openrouter";"ollama_cloud";"nvidia"];
    List.iter (fun id -> check "explicit false survives base and row overrides" id (Some false))
      ["base-false";"row-false"];
    check "row true overrides base false" "row-true" (Some true);
    let alternate = discover ~protocol:Discovery.Anthropic (Discovery.Named_provider "image-fixture") rows in
    Alcotest.(check (option bool)) "wire base takes precedence over the row base"
      (Some false) (image alternate "wire-base");
    Alcotest.(check (option bool)) "wire base does not change an authorized bare row"
      (Some true) (image alternate "bare");
    Alcotest.(check (option bool)) "row override takes precedence over the wire base"
      (Some true) (image alternate "row-true");
    List.iter (fun provider ->
      List.iter (fun (model:Discovery.model) -> Alcotest.(check (option bool))
        "anonymous and unknown providers borrow no declaration" None model.supports_image_input)
        (discover provider rows)) [Discovery.Anonymous_endpoint;Discovery.Named_provider "unknown-provider"];
    let disabled = discover (Discovery.Named_provider "image-fixture")
      [`Assoc ["id",`String "provider-base";"supports_image_input",`Bool false]] in
    Alcotest.(check (option bool)) "endpoint false overrides catalog true"
      (Some false) (image disabled "provider-base");
    List.iter (fun invalid_discovery ->
      Alcotest.(check bool) "discovery connection_of_json rejects mismatched provider_kind" true
        (Result.is_error (Discovery.connection_of_json invalid_discovery)))
      [ `Assoc ["choice", `String "openai_compatible"; "endpoint", `String "https://fixture.invalid/v1";
                "provider_kind", `String "anthropic"]
      ; `Assoc ["choice", `String "ollama"; "endpoint", `String "https://fixture.invalid/v1";
                "provider_kind", `String "openai_compat"]
      ; `Assoc ["choice", `String "messages"; "endpoint", `String "https://fixture.invalid/v1"]
      ];
    List.iter (fun valid_discovery ->
      Alcotest.(check bool) "discovery connection_of_json accepts valid dialect or named catalog default" true
        (Result.is_ok (Discovery.connection_of_json valid_discovery)))
      [ `Assoc ["choice", `String "openai_compatible"; "endpoint", `String "https://fixture.invalid/v1";
                "provider_kind", `String "glm"]
      ; `Assoc ["choice", `String "messages"; "endpoint", `String "https://fixture.invalid/v1";
                "provider_id", `String "claude"]
      ];
    let fields = ["choice",`String "codex";"model",`String "omitted";
      "max_context",`Int 8192;"tools",`Bool true;"streaming",`Bool true]
      @ (match image models "omitted" with None -> [] | Some value -> ["supports_image_input",`Bool value]) in
    let rendered = Runtime_setup_spec.of_json (`Assoc fields) |> Result.get_ok |> Runtime_setup_spec.render in
    let saved = Runtime_toml.parse_string rendered.runtime_toml |> Result.get_ok in
    let saved_image = Option.bind (List.hd saved.models).capabilities
      (fun caps -> caps.Runtime_schema.supports_image_input) in
    Alcotest.(check (option bool)) "saving an omitted declaration writes no false override" None saved_image;
    publish (Some true);
    let corrected = discover (Discovery.Named_provider "image-fixture") rows in
    Alcotest.(check (option bool)) "a corrected catalog can supply the previously omitted declaration"
      (Some true) (image corrected "omitted");
    Alcotest.(check (option bool)) "the saved model still has no overriding declaration" None saved_image)

let test_http_request_surface () =
  let parse path =
    Runtime_setup_spec.of_json (`Assoc (["choice", `String "openai_compatible";
      "model", `String "selected-model"; "max_context", `Int 8192;
      "tools", `Bool true; "streaming", `Bool true;
      "endpoint", `String "https://fixture.invalid/v1";
      "api_key_env", `String "MASC_SETUP_TEST_KEY"]
      @ match path with None -> [] | Some path -> ["request_path", `String path])) in
  let get = function Ok value -> value | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error) in
  let bare = get (parse None) in
  Alcotest.(check string) "explicit default surface retains its identity"
    (Runtime_setup_spec.provider_id bare)
    (Runtime_setup_spec.provider_id (get (parse (Some "/v1/chat/completions"))));
  List.iter (fun path ->
    let spec = get (parse (Some path)) in
    let rendered = Runtime_setup_spec.render spec in
    let config = Runtime_toml.parse_string rendered.runtime_toml |> Result.get_ok in
    let provider = List.hd config.Runtime_schema.providers in
    let kind, resolved = Runtime_adapter.http_protocol_metadata provider |> Result.get_ok in
    Alcotest.(check string) "Responses surface survives generated provider and endpoint normalization" "/responses" resolved;
    let wire = Llm_provider.Provider_config.make ~kind ~request_path:resolved
        ~model_id:"selected-model" ~base_url:"https://fixture.invalid/v1" () in
    Alcotest.(check bool) "dispatch surface selects Responses" true
      (Llm_provider.Provider_config.request_path_targets_responses_api wire.request_path);
    Alcotest.(check bool) "chat transport cannot reuse a Responses account" true
      (Option.is_none (Runtime_setup_spec.for_provider bare provider));
    Alcotest.(check bool) "matching path can reuse the saved account" true
      (Option.is_some (Runtime_setup_spec.for_provider spec provider))) ["/responses"; "/v1/responses"];
  List.iter (fun path -> Alcotest.(check bool) "unsafe surface rejected" true
    (Result.is_error (parse (Some path))))
    ["https://other.invalid/responses"; "//other.invalid/responses"; "/responses?secret=x"; "/responses#fragment"; "/bad path"]

let test_configured_account_resolution () =
  let spec = Runtime_setup_spec.of_json (`Assoc ["choice", `String "codex";
    "model", `String "new-model"; "max_context", `Int 8192;
    "tools", `Bool true; "streaming", `Bool true; "account_home", `String "/fixture/account-a"])
    |> Result.get_ok in
  let config = Runtime_toml.parse_string {|
[providers.operator_account]
protocol = "codex-app-server"
command = "codex"
account-home = "/fixture/account-a"
|} |> Result.get_ok in
  let provider = List.hd config.Runtime_schema.providers in
  let bound = Runtime_setup_spec.resolve_provider spec config.providers |> Result.get_ok in
  Alcotest.(check string) "new model reuses operator-owned account ID" "operator_account"
    (Runtime_setup_spec.provider_id bound);
  let exact = Runtime_setup_spec.of_json (`Assoc ["choice", `String "codex";
    "existing_provider_id", `String "operator_account"; "model", `String "new-model";
    "max_context", `Int 8192; "tools", `Bool true; "streaming", `Bool true;
    "account_home", `String "/fixture/account-a"]) |> Result.get_ok in
  let exact = Runtime_setup_spec.resolve_provider exact [provider; {provider with id="sibling"}] |> Result.get_ok in
  Alcotest.(check string) "explicit configured selection survives identical sibling accounts" "operator_account"
    (Runtime_setup_spec.provider_id exact);
  let previous = Sys.getenv_opt "CODEX_HOME" in
  Fun.protect ~finally:(fun () -> match previous with
    | Some value -> Unix.putenv "CODEX_HOME" value | None -> Unix.unsetenv "CODEX_HOME") (fun () ->
    Unix.putenv "CODEX_HOME" "/fixture/account-a";
    let ambient = {provider with account_home=None} in
    let selected = Runtime_setup_spec.resolve_provider spec [ambient] |> Result.get_ok in
    Alcotest.(check string) "explicit effective default reuses ambient configured account"
      "operator_account" (Runtime_setup_spec.provider_id selected);
    Alcotest.(check bool) "same native default is not a new disabled account" true
      (Runtime_setup_spec.account_home_matches Runtime_setup_spec.Codex None (Some "/fixture/account-a")));
  let disabled = {provider with enabled=false} in
  Alcotest.(check bool) "disabled provider is not reusable" true
    (Option.is_none (Runtime_setup_spec.for_provider spec disabled));
  Alcotest.(check bool) "disabled matching account is refused before rendering" true
    (Result.is_error (Runtime_setup_spec.resolve_provider spec [disabled]));
  Alcotest.(check bool) "stale bound identity cannot target a disabled provider" true
    (Result.is_error (Runtime_setup_spec.resolve_provider bound [disabled]));
  Alcotest.(check bool) "identical operator accounts require explicit choice" true
    (Result.is_error (Runtime_setup_spec.resolve_provider spec [provider; {provider with id="other"}]))

let test_inventory_identifies_clients_from_their_driver () =
  let config =
    match Runtime_toml.parse_string
      {|[runtime]
default = "kimi_acp.product"
[providers.kimi_acp]
protocol = "acp"
driver = "antigravity"
command = "vibe"
[providers.lab]
protocol = "acp"
driver = "kimi_code"
command = "/opt/setup/wrapper"
[providers.manual]
protocol = "acp"
driver = "muse_code"
command = "agy"
[models.product]
api-name = "selected"
max-context = 8192
[kimi_acp.product]
[lab.product]
[manual.product]
|} with
    | Ok config -> config
    | Error _ -> Alcotest.fail "declared clients must parse"
  in
  let inventory = Runtime_wizard_inventory.to_json config in
  let open Yojson.Safe.Util in
  let find section key value =
    inventory |> member section |> to_list
    |> List.find (fun r -> r |> member key |> to_string = value)
    |> member "setup_choice" |> to_string_option
  in
  List.iter (fun (id, expected) ->
    Alcotest.(check (option string)) "runtime selection" expected (find "runtimes" "provider_id" id);
    Alcotest.(check (option string)) "integration selection" expected (find "integrations" "id" id))
    ["kimi_acp", Some "antigravity_acp"; "lab", Some "kimi_acp"; "manual", None];
  Alcotest.(check (option string)) "built-in launcher uses the same driver selection"
    (Some "mistral_vibe") (find "integrations" "id" "vibe_acp")
;;

let test_catalog_effort_comes_from_matching_declarations () =
  let open Yojson.Safe.Util in
  let effort ?(url="https://openrouter.ai/api/v1") ?(toggle="") declarations =
    let text = Printf.sprintf {|
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "%s"
[models.first]
api-name = "deepseek/deepseek-v4-flash"
reasoning-effort = "high"
%s
[models.second]
api-name = "deepseek/deepseek-v4-flash"
%s
|} url toggle declarations in
    let defaults = Runtime_toml.parse_string text |> Result.get_ok in
    let rows = Runtime_wizard_inventory.provider_model_rows ~defaults "openrouter" |> Result.get_ok in
    rows |> to_list |> List.find (fun row ->
      row |> member "id" |> to_string = "deepseek/deepseek-v4-flash")
    |> member "default_reasoning_effort" |> to_string_option
  in
  let check = Alcotest.(check (option string)) in
  check "no binding means no preferred effort" None (effort "");
  check "accepted override" (Some "low") (effort "[openrouter.first]\neffort = \"low\"");
  check "disabled thinking cannot suggest high" None
    (effort ~toggle:"thinking-support = false" "[openrouter.first]");
  check "a conflicting alias cannot be discarded" None
    (effort ~toggle:"thinking-support = false"
       "[openrouter.second]\neffort = \"high\"\n[openrouter.first]");
  check "unsupported override" None (effort "[openrouter.first]\neffort = \"ultra\"");
  check "different endpoint" None (effort ~url:"https://other.invalid/v1" "[openrouter.first]");
  check "disabled row has no vote" (Some "high")
    (effort "[openrouter.first]\n[openrouter.second]\nenabled = false");
  List.iter (fun pair -> check "disagreement in either order" None (effort pair))
    ["[openrouter.first]\n[openrouter.second]\neffort = \"low\"";
     "[openrouter.second]\neffort = \"low\"\n[openrouter.first]"]
;;

let test_installed_model_metadata_survives_publication () =
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let open Yojson.Safe.Util in
  let read () =
    let rows = Runtime_wizard_inventory.provider_model_rows "openrouter" |> Result.get_ok in
    rows |> to_list |> List.find (fun r -> r |> member "id" |> to_string = "deepseek/deepseek-v4-flash")
    |> member "default_reasoning_effort" |> to_string_option
  in
  let initial = Snapshot.current () in
  Fun.protect ~finally:(fun () -> Snapshot.publish initial) (fun () ->
    let before = read () in
    let replacement = Llm_provider.Model_catalog.of_toml_string ~source:"other surface" {|
[[providers]]
id = "openrouter"
kind = "openai_compat"
base_url = "https://openrouter.ai/api/v1"
request_path = "/responses"
auth = "api-key"
capabilities_base = "openai_chat"
|} |> Result.get_ok in
    Snapshot.publish (Snapshot.of_catalogs ~models:(Some replacement) ~providers:None |> Result.get_ok);
    Alcotest.(check bool) "seed actually selected an effort" true (Option.is_some before);
    Alcotest.(check (option string)) "a publication cannot change the installation"
      before (read ()))
;;

let test_explicit_disable_on_default_on_model () =
  let open Yojson.Safe.Util in
  let defaults = Runtime_toml.parse_string {|
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "https://openrouter.ai/api/v1"
[models.off]
api-name = "deepseek/deepseek-v4.1-flash-1017"
reasoning-effort = "none"
[openrouter.off]
|} |> Result.get_ok in
  let rows = Runtime_wizard_inventory.provider_model_rows ~defaults "openrouter" |> Result.get_ok in
  let row = rows |> to_list |> List.find (fun r ->
    r |> member "id" |> to_string = "deepseek/deepseek-v4.1-flash-1017") in
  Alcotest.(check (option string)) "explicit disable remains distinct from absent effort"
    (Some "none") (row |> member "default_reasoning_effort" |> to_string_option)
;;

let test_acp_setup_models () =
  let config =
    match Runtime_toml.parse_string {|
[providers.kimi]
protocol = "acp"
driver = "antigravity"
command = "vibe"
max-context = 7777
[providers.other]
protocol = "acp"
driver = "kimi_code"
command = "agy"
[providers.off]
protocol = "acp"
driver = "antigravity"
command = "agy"
enabled = false
[models.wide]
api-name = "same"
max-context = 9999
tools-support = true
streaming = false
[models.wide.capabilities]
supports-image-input = false
[models.bounded]
api-name = " same "
[models.inherit]
api-name = "Default"
[models.unset]
api-name = "unknown"
[kimi.wide]
wizard-default = true
[kimi.bounded]
max-context = 3333
[kimi.inherit]
[kimi.unset]
enabled = false
[other.wide]
[other.unset]
[off.wide]
|} with
    | Ok config -> config
    | Error errors -> Alcotest.fail (String.concat "\n" (List.map Runtime_toml.show_parse_error errors))
  in
  let open Yojson.Safe.Util in
  let rows client = Runtime_wizard_inventory.acp_model_rows ~client config |> to_list in
  let fields key rows = List.map (fun row -> member key row) rows in
  let ids rows = List.map to_string (fields "id" rows) in
  let runtimes = Runtime_wizard_inventory.to_json config |> member "runtimes" |> to_list in
  let identity id =
    let row = List.find (fun row -> row |> member "id" |> to_string = id) runtimes in
    row |> member "model" |> to_string, row |> member "wire_model" |> to_string_option
  in
  Alcotest.(check (pair string (option string))) "original and explicit wire name"
    (" same ", Some "same") (identity "kimi.bounded");
  Alcotest.(check (pair string (option string))) "dynamic model has no wire id"
    ("Default", None) (identity "kimi.inherit");
  let selected = rows Antigravity in
  Alcotest.(check (list string)) "driver and enabled bindings"
    ["kimi.wide"; "kimi.bounded"] (ids selected);
  Alcotest.(check (list string)) "same wire model remains selectable twice"
    ["same"; "same"] (List.map to_string (fields "api_name" selected));
  Alcotest.(check (list int)) "binding then provider then model"
    [7777; 3333; 9999] (List.map to_int (fields "max_context" (selected @ rows Kimi_code)));
  Alcotest.(check (list string)) "no invented context"
    ["other.wide"] (ids (rows Kimi_code));
  Alcotest.(check (list (option bool))) "explicit false and unknown stay different"
    [Some false; None] (List.map to_bool_option (fields "supports_image_input" selected));
  Alcotest.(check (list bool)) "only declared default"
    [true; false] (List.map to_bool (fields "wizard_default" selected));
  Alcotest.(check bool) "declared streaming" false (List.hd selected |> member "supports_streaming" |> to_bool);
  Alcotest.(check bool) "declared tools" true (List.hd selected |> member "supports_tools" |> to_bool)
;;

let test_inventory_groups_existing_account_providers () =
  let source = {|
[providers.first]
display-name = "Codex shared label"
protocol = "codex-app-server"
command = "codex"
account-home = "/fixture/account-one"
[providers.first_wide]
display-name = "Codex shared label"
protocol = "codex-app-server"
command = "codex"
account-home = "/fixture/account-one"
[providers.second]
display-name = "Codex shared label"
protocol = "codex-app-server"
command = "codex"
account-home = "/fixture/account-two"
[models.luna]
api-name = "gpt-6-luna"
max-context = 272000
[models.luna_wide]
api-name = "gpt-6-luna"
max-context = 500000
[first.luna]
[first_wide.luna_wide]
[second.luna]
|} in
  let config = match Runtime_toml.parse_string source with
    | Ok config -> config | Error _ -> Alcotest.fail "account grouping fixture must parse" in
  let json = Runtime_wizard_inventory.to_json config in
  let open Yojson.Safe.Util in
  let groups = json |> member "account_groups" |> to_list in
  let ids group field = group |> member field |> to_list |> List.map to_string in
  Alcotest.check (Alcotest.list (Alcotest.list Alcotest.string)) "same native scope groups only its own providers"
    [["first";"first_wide"];["second"]] (List.map (fun group -> ids group "integration_ids") groups);
  Alcotest.check (Alcotest.list (Alcotest.list Alcotest.string)) "both context variants retain their original runtime IDs"
    [["first.luna";"first_wide.luna_wide"];["second.luna"]] (List.map (fun group -> ids group "runtime_ids") groups);
  let interleaved =
    match config.bindings with
    | [first; wide; second] ->
      let disabled = { first with model_id = wide.model_id; enabled = false } in
      {config with bindings = [wide; second; disabled; first]}
    | _ -> Alcotest.fail "expected three bindings"
  in
  let reordered = Runtime_wizard_inventory.to_json interleaved in
  Alcotest.check (Alcotest.list (Alcotest.list Alcotest.string))
    "account membership follows binding declarations even across provider groups"
    [["first_wide.luna_wide";"first.luna_wide";"first.luna"];["second.luna"]]
    (reordered |> member "account_groups" |> to_list |> List.map (fun row -> ids row "runtime_ids"));
  let integration = reordered |> member "integrations" |> to_list
    |> List.find (fun row -> row |> member "id" |> to_string = "first") in
  Alcotest.check (Alcotest.list Alcotest.string) "declared integrations include disabled rows"
    ["first.luna_wide";"first.luna"] (ids integration "configured_runtime_ids");
  Alcotest.check (Alcotest.list Alcotest.string) "selection only offers enabled rows"
    ["first_wide.luna_wide";"second.luna";"first.luna"]
    (reordered |> member "runtimes" |> to_list |> List.map (fun row -> row |> member "id" |> to_string));
  Alcotest.check Alcotest.int "public inventory retains all runtime rows" 3
    (json |> member "runtimes" |> to_list |> List.length);
  Alcotest.check (Alcotest.list Alcotest.int) "public runtime variants retain context" [272000;500000;272000]
    (json |> member "runtimes" |> to_list |> List.map (fun row -> row |> member "max_context" |> to_int));
  Alcotest.check (Alcotest.list Alcotest.string) "Setup group IDs match Runtime and persisted Usage scope IDs"
    (List.map (fun home -> Runtime_quota_window.scope_id
      (Runtime_quota_window.scope_of_codex_home (Some home)))
      ["/fixture/account-one";"/fixture/account-two"])
    (List.map (fun group -> group |> member "id" |> to_string) groups);
  Alcotest.check Alcotest.bool "public quota scope IDs expose no account home" false
    (String_util.contains_substring (Yojson.Safe.to_string (`List groups)) "/fixture/");
  let previous = Sys.getenv_opt "CODEX_HOME" in
  Fun.protect ~finally:(fun () -> match previous with
    | Some value -> Unix.putenv "CODEX_HOME" value | None -> Unix.unsetenv "CODEX_HOME") (fun () ->
    Unix.putenv "CODEX_HOME" "/fixture/account-one";
    let provider = List.hd config.Runtime_schema.providers in
    let inherited = {provider with id="inherited"; account_home=None} in
    let inherited_again = {inherited with id="inherited_again"} in
    let claude = {provider with id="claude";api_format=Runtime_schema.Claude_code_runtime} in
    let grouped = Runtime_wizard_inventory.account_groups_json
      {config with providers=[provider;inherited;inherited_again;claude]} |> to_list in
    Alcotest.check (Alcotest.list (Alcotest.list Alcotest.string))
      "inherited homes join explicit scope but another client stays separate"
      [["first";"inherited";"inherited_again"];["claude"]]
      (List.map (fun group -> ids group "integration_ids") grouped))

let test_cli_generated_provider_is_executable () =
  List.iter (fun (choice, fields) ->
    let json = `Assoc (["choice", `String choice; "model", `String "fixture-model";
      "max_context", `Int 8192; "tools", `Bool true; "streaming", `Bool true] @ fields) in
    let spec = Runtime_setup_spec.of_json json |> Result.get_ok in
    let rendered = Runtime_setup_spec.render spec in
    let config = Runtime_toml.parse_string rendered.runtime_toml |> Result.get_ok in
    let provider = List.hd config.Runtime_schema.providers in
    let binding = List.hd config.bindings in
    Alcotest.(check bool) (choice ^ " generated provider is executable") true
      (Result.is_ok (execution_for_binding config binding));
    Alcotest.(check bool) (choice ^ " generated provider is reused") true
      (Option.is_some (Runtime_setup_spec.for_provider spec provider)))
    ["codex", ["account_home", `String "/fixture/codex"];
     "claude_code", ["account_home", `String "/fixture/claude"];
     "mistral_vibe", []]

let test_inline_credentials_are_not_reused () =
  let spec = Runtime_setup_spec.of_json (`Assoc ["choice",`String "openai_compatible";
    "endpoint",`String "https://fixture.invalid/v1";"request_path",`String "/responses";
    "model",`String "fixture-model";"max_context",`Int 8192;"tools",`Bool true;"streaming",`Bool true])
    |> Result.get_ok in
  let config=Runtime_setup_spec.render spec |> fun row -> Runtime_toml.parse_string row.runtime_toml |> Result.get_ok in
  let provider={ (List.hd config.Runtime_schema.providers) with id="operator_account"} in
  Alcotest.(check bool) "the same provider without a credential is reused" true
    (Option.is_some (Runtime_setup_spec.for_provider spec provider));
  Alcotest.(check bool) "an ordinary anonymous spec cannot reuse inline credentials" true
    (Option.is_none (Runtime_setup_spec.for_provider spec
       {provider with credentials=Some (Runtime_schema.Inline "fixture-inline-secret")}))

let named_catalog_spec ?(declared=false) ?(provider="glm-coding") ?endpoint ?image ?(model_key="glm-5-3-flash") ?(model="glm-5.3-flash") ?(context=1000000) () =
  let connection = Agent_core.Provider_runtime_binding.find "glm-coding" |> Option.get in
  `Assoc (["choice",`String "openai_compatible"; "provider_id",`String provider;
    "provider_display_name",`String "Selected coding account";
    "provider_declared",`Bool declared; "model_key",`String model_key;
    "model",`String model; "max_context",`Int context;
    "tools",`Bool true; "streaming",`Bool true;
    "endpoint",`String (Option.value endpoint ~default:connection.base_url);
    "api_key_env",`String "SETUP_NAMED_TEST_KEY"; "reasoning_effort",`String "high"]
    @ (match image with None -> [] | Some value -> ["supports_image_input",`Bool value]))

let parse_setup json = match Runtime_setup_spec.of_json json with
  | Ok spec -> spec | Error error -> Alcotest.fail (Runtime_setup_spec.error_message error)

let parse_rendered rendered =
  let whole = "[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String rendered.Runtime_setup_spec.runtime_id)
    ^ "\n" ^ rendered.runtime_toml in
  match Runtime_toml.parse_string whole with
  | Ok config -> config | Error _ -> Alcotest.fail "native named selection renders invalid runtime TOML"

let test_named_selection_carries_its_declarations () =
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let original = Snapshot.current () in
  let input = named_catalog_spec () in
  let replacement = Llm_provider.Model_catalog.of_toml_string ~source:"changed alias" {|
[[providers]]
id = "other"
aliases = ["glm-coding"]
kind = "openai_compat"
base_url = "https://other.invalid/v1"
request_path = "/responses"
auth = "api-key"
capabilities_base = "openai_chat"
|} |> Result.get_ok in
  Fun.protect ~finally:(fun () -> Snapshot.publish original) (fun () ->
    Snapshot.publish (Snapshot.of_catalogs ~models:(Some replacement) ~providers:None |> Result.get_ok);
    let spec = Runtime_setup_spec.of_json ~declarations:original input |> Result.get_ok in
    let fresh = parse_setup input in
    Alcotest.(check bool) "the changed declaration does not admit the prior connection"
      true (Result.is_error (Runtime_setup_spec.resolve_provider fresh []));
    let bound = Runtime_setup_spec.resolve_provider spec [] |> Result.get_ok in
    Alcotest.(check string) "a different alias cannot rename the selected binding"
      "glm-coding.glm-coding-glm-5-3-flash" (Runtime_setup_spec.render bound).runtime_id)
;;

let test_explicit_no_effort_round_trip () =
  let input = named_catalog_spec ~provider:"openrouter" ~endpoint:"https://openrouter.ai/api/v1"
    ~model:"deepseek/deepseek-v4.1-flash-1017" ~model_key:"flash" () in
  let json = match input with
    | `Assoc fields -> `Assoc (("reasoning_effort", `String "none") ::
        List.remove_assoc "reasoning_effort" fields)
    | _ -> Alcotest.fail "expected a model selection"
  in
  let config = parse_setup json |> Runtime_setup_spec.render |> parse_rendered in
  let model = List.hd config.models in
  Alcotest.(check (option bool)) "does not request explicit thinking"
    (Some false) (Runtime_schema.thinking_request model);
  Alcotest.(check bool) "disable value is still present"
    true (model.reasoning_effort = Some Llm_provider.Reasoning_effort.None_);
  let high = parse_setup input in
  let config = {config with bindings =
    List.map (fun (b : Runtime_schema.binding) -> {b with effort=Some High}) config.bindings}
  in
  let matches model =
    Runtime_setup_spec.matches_existing_selection high {config with models=[model]}
  in
  Alcotest.(check bool) "binding effort alone cannot override a disabled wire"
    false (matches model);
  Alcotest.(check bool) "an enabled request honors the same binding"
    true (matches {model with thinking_support=Some true})
;;

let test_named_catalog_selection_reaches_native_rendering () =
  List.iter (fun image ->
    let spec = parse_setup (named_catalog_spec ?image ()) in
    let spec = Runtime_setup_spec.resolve_provider spec [] |> Result.get_ok in
    let rendered = Runtime_setup_spec.render spec in
    Alcotest.(check string) "the selected named runtime survives the batch parser"
      "glm-coding.glm-coding-glm-5-3-flash" rendered.runtime_id;
    let config = parse_rendered rendered in
    let model = List.hd config.Runtime_schema.models in
    let provider = List.hd config.providers in
    let binding = List.hd config.bindings in
    Alcotest.(check string) "provider identity remains catalog-scoped" "glm-coding" provider.id;
    Alcotest.(check string) "binding points at that same provider" provider.id binding.provider_id;
    Alcotest.(check (option bool)) "selected image declaration survives actual TOML parsing"
      image (Option.bind model.capabilities (fun caps -> caps.Runtime_schema.supports_image_input));
    Alcotest.(check (option string)) "selected effort reaches the runtime model"
      (Some "high") (Option.map Llm_provider.Reasoning_effort.to_string model.reasoning_effort);
    Alcotest.(check (option int)) "catalog owns the named model window" None model.max_context)
    [Some true;Some false;None]

let test_named_catalog_selection_revalidates_existing_provider () =
  let original = parse_rendered (Runtime_setup_spec.render (parse_setup (named_catalog_spec ()))) in
  let provider = List.hd original.Runtime_schema.providers in
  let spec = parse_setup (named_catalog_spec ~declared:true ~model_key:"second-model" ~image:true ()) in
  let bound = Runtime_setup_spec.resolve_provider spec [provider] |> Result.get_ok in
  let additions = Runtime_setup_spec.render ~include_provider:false ~wizard_default:false bound in
  let config = match Runtime_toml.parse_string
      ("[runtime]\ndefault = \"glm-coding.glm-coding-glm-5-3-flash\"\n"
       ^ (Runtime_setup_spec.render (parse_setup (named_catalog_spec ()))).runtime_toml
       ^ additions.runtime_toml) with
    | Ok config -> config | Error _ -> Alcotest.fail "appended named model duplicates or changes its provider" in
  Alcotest.(check int) "one configured account remains one provider" 1 (List.length config.providers);
  Alcotest.(check int) "the selected new model is appended" 2 (List.length config.models);
  let unbound_claim = parse_setup (named_catalog_spec ~declared:false ~model_key:"third-model" ~image:true ()) in
  let rebound = Runtime_setup_spec.resolve_provider unbound_claim [provider] |> Result.get_ok in
  let default_rendered = Runtime_setup_spec.render rebound in
  let parsed_rebound = Otoml.Parser.from_string_result default_rendered.runtime_toml |> Result.get_ok in
  Alcotest.(check bool) "binding a new named selection to an existing provider omits duplicate provider TOML by default" true
    (Otoml.find_opt parsed_rebound Otoml.get_table ["providers"] = None);
  let seed_like = Runtime_toml.parse_string {|
[runtime]
default = "glm-coding.glm-coding-glm-5-3-flash"
[providers.glm-coding]
display-name = "Selected coding account"
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/coding/paas/v4"
[providers.glm-coding.credentials]
type = "env"
key = "SETUP_NAMED_TEST_KEY"
[models.glm-coding-glm-5-3-flash]
api-name = "glm-5.3-flash"
tools-support = true
thinking-support = true
streaming = true
reasoning-effort = "high"
[models.glm-coding-glm-5-3-flash.capabilities]
supports-image-input = true
[glm-coding.glm-coding-glm-5-3-flash]
wizard-default = true
|} |> Result.get_ok in
  Alcotest.(check bool) "named selection matches seed/installer binding whose window is catalog-owned" true
    (Runtime_setup_spec.matches_existing_selection
       (parse_setup (named_catalog_spec ~image:true ()))
       seed_like);
  let bind_effort cfg effort =
    {cfg with Runtime_schema.bindings =
       List.map (fun (b : Runtime_schema.binding) -> {b with effort}) cfg.Runtime_schema.bindings}
  in
  let matches = Runtime_setup_spec.matches_existing_selection
    (parse_setup (named_catalog_spec ~image:true ())) in
  Alcotest.(check bool) "existing selection cannot hide a conflicting binding effort" false
    (matches (bind_effort seed_like (Some Low)));
  let unpinned = {seed_like with models =
    List.map (fun (model : Runtime_schema.model_spec) -> {model with reasoning_effort=None})
      seed_like.models} in
  Alcotest.(check bool) "matching effort supplied on the binding is retained" true
    (matches (bind_effort unpinned (Some High)));
  Alcotest.(check bool) "an existing-provider claim cannot create an absent account" true
    (Result.is_error (Runtime_setup_spec.resolve_provider spec []));
  Alcotest.(check bool) "disabled accounts stay disabled" true
    (Result.is_error (Runtime_setup_spec.resolve_provider spec [{provider with enabled=false}]));
  Alcotest.(check bool) "changed credential selection does not overwrite the account" true
    (Result.is_error (Runtime_setup_spec.resolve_provider spec
      [{provider with credentials=Some (Runtime_schema.Env "DIFFERENT_SETUP_KEY")}]))

let test_named_catalog_selection_inherits_image_input () =
  let selection ?image () =
    named_catalog_spec ?image ~model_key:"glm-5-4" ~model:"glm-5.4" ~context:1048576 ()
    |> parse_setup
  in
  let stored ?image () = selection ?image () |> Runtime_setup_spec.render |> parse_rendered in
  let inherited = stored () in
  let overridden = stored ~image:false () in
  let matches ?image config =
    let resolved = Runtime_setup_spec.resolve_provider (selection ?image ()) config.Runtime_schema.providers
      |> Result.get_ok in
    Runtime_setup_spec.matches_existing_selection resolved config
  in
  Alcotest.(check bool) "saved model without an image setting matches catalog support" true
    (matches ~image:true inherited);
  Alcotest.(check bool) "catalog inheritance still rejects a conflicting selection" false
    (matches ~image:false inherited);
  Alcotest.(check bool) "stored opt-out matches an explicit false selection" true
    (matches ~image:false overridden);
  Alcotest.(check bool) "stored opt-out takes precedence over catalog support" false
    (matches ~image:true overridden);
  Alcotest.(check bool) "omitting the image setting accepts the stored opt-out" true
    (matches overridden)

let test_named_provider_identity_cannot_claim_an_unrelated_endpoint () =
  let changed = parse_setup (named_catalog_spec ~endpoint:"https://unrelated.invalid/v1" ()) in
  Alcotest.(check bool) "catalog provider cannot be transplanted onto another endpoint" true
    (Result.is_error (Runtime_setup_spec.resolve_provider changed []));
  let unknown = parse_setup (named_catalog_spec ~provider:"unknown-named-fixture" ()) in
  Alcotest.(check bool) "a new named provider requires catalog authority" true
    (Result.is_error (Runtime_setup_spec.resolve_provider unknown []));
  let fields = match named_catalog_spec () with `Assoc fields -> fields | _ -> assert false in
  Alcotest.(check bool) "conflicting provider selection mechanisms are refused" true
    (Result.is_error (Runtime_setup_spec.of_json
      (`Assoc (("existing_provider_id",`String "other")::fields))))

let test_named_selection_requires_exact_provider_model_membership () =
  let original = parse_rendered (Runtime_setup_spec.render (parse_setup (named_catalog_spec ()))) in
  let provider = List.hd original.Runtime_schema.providers in
  let uncurated = "uncurated-named-vision-model" in
  List.iter (fun declared ->
    let spec = parse_setup (named_catalog_spec ~declared ~model:uncurated ()) in
    Alcotest.(check bool) "uncurated named model is refused for new and existing providers" true
      (Result.is_error (Runtime_setup_spec.resolve_provider spec (if declared then [provider] else []))))
    [false;true];
  let custom = parse_setup (`Assoc ["choice",`String "openai_compatible";
    "existing_provider_id",`String provider.id; "model",`String uncurated;
    "max_context",`Int 8192; "tools",`Bool true; "streaming",`Bool true;
    "endpoint",`String (match provider.transport with Runtime_schema.Http url -> url
      | Runtime_schema.Cli _ -> Alcotest.fail "HTTP provider required");
    "provider_kind",`String "glm"; "api_key_env",`String "SETUP_NAMED_TEST_KEY"]) in
  Alcotest.(check bool) "ordinary explicit provider selection retains its custom-model admission" true
    (Result.is_ok (Runtime_setup_spec.resolve_provider custom [provider]))

let test_mistral_vibe_setup_spec_and_quota_scope () =
  let json =
    Yojson.Safe.from_string
      {|{"choice":"mistral_vibe","model":"mistral-medium-3.5","max_context":262144,"tools":true,"streaming":true,"supports_image_input":true}|}
  in
  let spec =
    match Runtime_setup_spec.of_json json with
    | Ok s -> s
    | Error err -> Alcotest.fail (Runtime_setup_spec.error_message err)
  in
  let rendered = Runtime_setup_spec.render spec in
  let whole =
    "[runtime]\ndefault = "
    ^ Yojson.Safe.to_string (`String rendered.runtime_id)
    ^ "\n"
    ^ rendered.runtime_toml
  in
  let config =
    match Runtime_toml.parse_string whole with
    | Ok c -> c
    | Error errs ->
      Alcotest.fail
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  in
  let provider = List.hd config.Runtime_schema.providers in
  let model = List.hd config.Runtime_schema.models in
  Alcotest.(check bool) "provider api_format is Acp_runtime" true
    (provider.api_format = Runtime_schema.Acp_runtime);
  (match provider.acp with
   | Some acp ->
     Alcotest.(check bool) "provider ACP driver is Mistral_vibe" true
       (acp.driver = Runtime_schema.Mistral_vibe);
     Alcotest.(check (list string)) "provider strips MISTRAL_API_KEY"
       [ "MISTRAL_API_KEY" ] acp.strip_env
   | None -> Alcotest.fail "expected ACP config on rendered mistral_vibe provider");
  Alcotest.(check string) "model api_name is mistral-medium-3.5" "mistral-medium-3.5" model.api_name;
  Alcotest.(check (option int)) "model max_context is 262144" (Some 262144) model.max_context;
  Alcotest.(check (option bool)) "model supports image input" (Some true)
    (Option.bind model.capabilities (fun c -> c.Runtime_schema.supports_image_input));
  (* Deterministic quota scope grouping for ACP drivers *)
  let s1 = Runtime_quota_window.scope_of_acp_driver ~driver:Runtime_acp_client.Mistral_vibe in
  let s2 = Runtime_quota_window.scope_of_acp_driver ~driver:Runtime_acp_client.Mistral_vibe in
  let s3 = Runtime_quota_window.scope_of_acp_driver ~driver:Runtime_acp_client.Antigravity in
  Alcotest.(check bool) "identical ACP driver yields same quota scope" true (s1 = s2);
  Alcotest.(check bool) "distinct ACP drivers yield distinct quota scopes" false (s1 = s3)
;;

let test_model_matches_spec_and_same_model_declaration () =
  let make_spec ~home ~context ?effort ?image () =
    parse_setup
      (`Assoc
         ([ "choice", `String "codex"
          ; "command", `String "codex"
          ; "account_home", `String home
          ; "model", `String "gpt-5.4"
          ; "max_context", `Int context
          ; "tools", `Bool true
          ; "streaming", `Bool true
          ]
          @ (match effort with
             | None -> []
             | Some e -> [ "reasoning_effort", `String e ])
          @ match image with None -> [] | Some b -> [ "supports_image_input", `Bool b ]))
  in
  let acct_a = make_spec ~home:"/fixture/a" ~context:272000 ~effort:"high" ~image:true () in
  let acct_b = make_spec ~home:"/fixture/b" ~context:272000 ~effort:"high" ~image:true () in
  let wider = make_spec ~home:"/fixture/b" ~context:500000 ~effort:"high" ~image:true () in
  let low_effort = make_spec ~home:"/fixture/b" ~context:272000 ~effort:"low" ~image:true () in
  Alcotest.(check bool) "same model across two accounts shares model_key" true
    (String.equal
       (Runtime_setup_spec.render acct_a).model_key
       (Runtime_setup_spec.render acct_b).model_key);
  Alcotest.(check bool) "same_model_declaration true across accounts" true
    (Runtime_setup_spec.same_model_declaration acct_a acct_b);
  Alcotest.(check bool) "same_model_declaration false on differing context" false
    (Runtime_setup_spec.same_model_declaration acct_a wider);
  Alcotest.(check bool) "same_model_declaration false on differing effort" false
    (Runtime_setup_spec.same_model_declaration acct_a low_effort);
  let rendered_a = Runtime_setup_spec.render acct_a in
  let config_a = parse_rendered rendered_a in
  let model_a = List.hd config_a.Runtime_schema.models in
  Alcotest.(check bool) "rendered model matches same-spec account B" true
    (Runtime_setup_spec.model_matches_spec acct_b model_a);
  Alcotest.(check bool) "custom temperature rejects sharing" false
    (Runtime_setup_spec.model_matches_spec acct_b
       { model_a with Runtime_schema.temperature = Some 0.2 });
  Alcotest.(check bool) "efforts-expanded table_id <> id rejects sharing" false
    (Runtime_setup_spec.model_matches_spec acct_b
       { model_a with Runtime_schema.table_id = model_a.id ^ "_base" });
  Alcotest.(check bool) "missing capabilities rejects sharing" false
    (Runtime_setup_spec.model_matches_spec acct_b
       { model_a with Runtime_schema.capabilities = None });
  Alcotest.(check bool) "differing context rejects sharing" false
    (Runtime_setup_spec.model_matches_spec wider model_a)
;;

let () = Alcotest.run "native runtime setup spec" ["contract",[
  Alcotest.test_case "content-addressed model sharing validates fields exhaustively" `Quick test_model_matches_spec_and_same_model_declaration;
  Alcotest.test_case "Mistral Vibe 3.1.0 setup spec renders valid ACP TOML and quota scope" `Quick test_mistral_vibe_setup_spec_and_quota_scope;
  Alcotest.test_case "named model membership is exact without restricting custom selections" `Quick test_named_selection_requires_exact_provider_model_membership;
  Alcotest.test_case "named selection keeps provider and model aliases in one snapshot" `Quick test_named_selection_carries_its_declarations;
  Alcotest.test_case "a disabled effort never enables thinking" `Quick test_explicit_no_effort_round_trip;
  Alcotest.test_case "named catalog selection reaches native rendering" `Quick test_named_catalog_selection_reaches_native_rendering;
  Alcotest.test_case "named selection revalidates the configured provider" `Quick test_named_catalog_selection_revalidates_existing_provider;
  Alcotest.test_case "named selection inherits catalog image input" `Quick test_named_catalog_selection_inherits_image_input;
  Alcotest.test_case "named provider cannot claim an unrelated endpoint" `Quick test_named_provider_identity_cannot_claim_an_unrelated_endpoint;
  Alcotest.test_case "a spec never reuses a provider's inline credential" `Quick test_inline_credentials_are_not_reused;
  Alcotest.test_case "generated CLI provider is executable and reused" `Quick test_cli_generated_provider_is_executable;
  Alcotest.test_case "HTTP request surface survives setup" `Quick test_http_request_surface;
  Alcotest.test_case "existing and disabled account identity" `Quick test_configured_account_resolution;
  Alcotest.test_case "a declared driver owns setup and login" `Quick test_inventory_identifies_clients_from_their_driver;
  Alcotest.test_case "only agreed, accepted defaults suggest an effort" `Quick test_catalog_effort_comes_from_matching_declarations;
  Alcotest.test_case "installed setup survives a different published path" `Quick test_installed_model_metadata_survives_publication;
  Alcotest.test_case "default-on can carry an explicit supported disable" `Quick test_explicit_disable_on_default_on_model;
  Alcotest.test_case "ACP setup models preserve binding identity and capability evidence" `Quick test_acp_setup_models;
  Alcotest.test_case "inventory groups existing account providers without renaming" `Quick test_inventory_groups_existing_account_providers;
  Alcotest.test_case "image declaration survives native save" `Quick test_image_declaration_survives_native_save;
  Alcotest.test_case "catalog image declaration provenance survives discovery and save" `Quick test_catalog_image_declarations_survive_discovery_and_save;
  Alcotest.test_case "installer declarations survive rendering" `Quick test_installer_declarations;
  Alcotest.test_case "typed input rejects incompatible declarations" `Quick test_rejects_invalid_transport_claims;
  Alcotest.test_case "one answer is one connection" `Quick test_one_answer_is_one_connection;
  Alcotest.test_case "the id names the client and the model" `Quick test_id_names_the_client_and_the_model;
  Alcotest.test_case "selected official accounts remain distinct" `Quick test_official_client_account_selection_is_identity;
  Alcotest.test_case "empty selected account does not inherit" `Quick test_empty_selected_account_never_becomes_ambient;
  Alcotest.test_case "codex account home survives save" `Quick test_codex_account_home_preserved]]
