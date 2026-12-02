type config_unread = Unreadable of string | Unparsable of Runtime_toml.parse_error list
type error = Invalid_request | Configuration_unavailable of config_unread | Unsupported_connection
  | Executable_path_unavailable of Runtime_official_cli_install.path_error
let error_message = function
  | Invalid_request -> "Choose one integration of the setup inventory."
  | Configuration_unavailable (Unreadable _ | Unparsable _) -> "The workspace configuration could not be read."
  | Unsupported_connection -> "This integration does not use this kind of account."
  | Executable_path_unavailable error -> Runtime_official_cli_install.path_error_message error
open Result.Syntax
let text = function
  | `String value when value<>"" && String.trim value=value
    && not (String.exists (function '\000'..'\031'|'\127' -> true | _ -> false) value) -> Ok value
  | _ -> Error Invalid_request
let value key fields = match List.assoc_opt key fields with Some v -> v | None -> `Null
let config_path ~base_path =
  Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "config") Config_dir_resolver.runtime_toml_filename
(* The person routes answer only error_message, and two callers keep only
   Ok, so the operator log written here is the one place the reason shows. *)
let config ~base_path =
  let path = config_path ~base_path in
  let unread reason =
    let kind, diagnostic = match reason with
      | Unreadable detail -> "unreadable", detail
      | Unparsable errors -> "unparsable",
        Runtime_config_error.to_diagnostic_text ~config_path:path (Runtime_config_error.Toml_unparsable errors) in
    Log.Server.emit Log.Warn ~details:(`Assoc ["path",`String path; "reason",`String kind])
      ("The workspace configuration could not be read: " ^ diagnostic);
    Error (Configuration_unavailable reason) in
  match Runtime.load_config_observation ~runtime_config_path:path () with
  | Error detail -> unread (Unreadable detail)
  | Ok observation -> (match Runtime_toml.parse_string observation.source_text with
    | Ok parsed -> Ok parsed | Error errors -> unread (Unparsable errors))
let declared_provider (config:Runtime_schema.config) id =
  List.find_opt (fun (p:Runtime_schema.provider) -> p.id=id) config.providers
(* [Runtime_wizard_inventory] marks a row [supported] by the same
   [Runtime_setup_spec.choice_of_provider], so the two agree on which declared
   providers have a setup choice. A choice is not a login:
   [login_declaration_of_config] refuses a choice no official client logs in
   to. *)
let choice_of_api_format : Runtime_schema.api_format -> (Runtime_setup_spec.choice,error) result = function
  | Runtime_schema.Chat_completions_api -> Ok Runtime_setup_spec.Openai_compatible
  | Runtime_schema.Messages_api -> Ok Runtime_setup_spec.Messages
  | Runtime_schema.Ollama_api -> Ok Runtime_setup_spec.Ollama
  | Runtime_schema.Gemini_api -> Ok Runtime_setup_spec.Gemini
  | Runtime_schema.Vertex_gemini_api -> Ok Runtime_setup_spec.Vertex_gemini
  | Runtime_schema.Codex_app_server_runtime -> Ok Runtime_setup_spec.Codex
  | Runtime_schema.Claude_code_runtime -> Ok Runtime_setup_spec.Claude_code
  | Runtime_schema.Antigravity_cli_runtime -> Ok Runtime_setup_spec.Antigravity
  | Runtime_schema.Acp_runtime -> Error Unsupported_connection
let choice_of_provider (provider : Runtime_schema.provider) =
  match Runtime_setup_spec.choice_of_provider provider with
  | Some choice -> Ok choice
  | None -> Error Unsupported_connection
let choice config ~id ~protocol =
  match declared_provider config id with
  | Some provider -> choice_of_provider provider
  | None ->
    (* Catalog prototypes and product client identities carry no declared
       provider; their protocol label is read by the runtime.toml parser. *)
    if String.equal protocol "acp" then
      match id with
      | "vibe_acp" | "mistral-vibe" -> Ok Runtime_setup_spec.Mistral_vibe
      | "kimi_acp" | "kimi-code" -> Ok Runtime_setup_spec.Kimi_acp
      | "antigravity_acp" -> Ok Runtime_setup_spec.Antigravity_acp
      | _ -> Error Unsupported_connection
    else
      (match Runtime_toml.api_format_of_protocol protocol with
       | Ok api_format -> choice_of_api_format api_format
       | Error _ -> Error Unsupported_connection)

type login_target = {
  client : Runtime_setup_login_client.client;
  cli_path : string;
  spawn_path : string;
}

let login_declaration_of_config config ~integration_id =
  let rows = match Runtime_wizard_inventory.to_json config with
    | `Assoc row -> (match value "integrations" row with `List rows -> rows | _ -> [])
    | _ -> [] in
  let* selected = match List.filter_map (function
    | `Assoc row when value "id" row = `String integration_id -> Some row
    | _ -> None) rows with
    | [row] -> Ok row | _ -> Error Invalid_request in
  let* protocol = text (value "protocol" selected) in
  let* selected_choice = choice config ~id:integration_id ~protocol in
  let* client = match selected_choice with
    | Runtime_setup_spec.Codex -> Ok Runtime_setup_login_client.Codex
    | Claude_code -> Ok Runtime_setup_login_client.Claude
    | Antigravity -> Ok Runtime_setup_login_client.Antigravity
    | Mistral_vibe -> Ok Runtime_setup_login_client.Mistral_vibe
    | Kimi_acp -> Ok Runtime_setup_login_client.Kimi_code
    | Antigravity_acp -> Ok Runtime_setup_login_client.Antigravity_acp
    | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages
    | Gemini | Vertex_gemini -> Error Unsupported_connection in
  let+ command = text (value "command" selected) in
  client, command

let resolve_login_target client ~command =
  let install_client = match client with
    | Runtime_setup_login_client.Codex -> Runtime_official_cli_install.Codex
    | Runtime_setup_login_client.Claude -> Runtime_official_cli_install.Claude
    | Runtime_setup_login_client.Antigravity -> Runtime_official_cli_install.Antigravity
    | Runtime_setup_login_client.Mistral_vibe -> Runtime_official_cli_install.Mistral_vibe
    | Runtime_setup_login_client.Kimi_code -> Runtime_official_cli_install.Kimi_code
    | Runtime_setup_login_client.Antigravity_acp -> Runtime_official_cli_install.Antigravity in
  let+ spawn_path =
    Runtime_official_cli_install.spawn_path install_client ~command
    |> Result.map_error (fun error -> Executable_path_unavailable error)
  in
  {client; cli_path = command; spawn_path}

let login_target_of_config config ~integration_id =
  let* client, command = login_declaration_of_config config ~integration_id in
  resolve_login_target client ~command
