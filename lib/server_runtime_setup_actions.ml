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
  | Some value when value<>"" && String.trim value=value
    && not (String.exists (function '\000'..'\031'|'\127' -> true | _ -> false) value) -> Ok value
  | _ -> Error Invalid_request
let config_path ~base_path =
  Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "config") Config_dir_resolver.runtime_toml_filename
(* The person routes answer only error_message, and two callers keep only
   Ok, so the operator log written here is the one place the reason shows. *)
module Parsed_config_map = Map.Make (String)

type cached_parsed_config =
  { pc_seq : int
  ; pc_home : string option
  ; pc_source_text : string
  ; pc_parsed : Runtime_schema.config
  }

type parsed_config_cache_state =
  { pcc_next_seq : int
  ; pcc_entries : cached_parsed_config Parsed_config_map.t
  }

let parsed_config_cache_max_entries = 16

let parsed_config_cache : parsed_config_cache_state Atomic.t =
  Atomic.make { pcc_next_seq = 0; pcc_entries = Parsed_config_map.empty }

let rec store_parsed_config ~path ~home ~source_text ~parsed =
  let cur = Atomic.get parsed_config_cache in
  let seq = cur.pcc_next_seq in
  let with_entry =
    Parsed_config_map.add
      path
      { pc_seq = seq; pc_home = home; pc_source_text = source_text; pc_parsed = parsed }
      cur.pcc_entries
  in
  let entries =
    if Parsed_config_map.cardinal with_entry <= parsed_config_cache_max_entries
    then with_entry
    else
      let victim =
        Parsed_config_map.fold
          (fun k e best ->
            if String.equal k path then best
            else
              match best with
              | None -> Some (k, e.pc_seq)
              | Some (_, best_seq) when e.pc_seq < best_seq -> Some (k, e.pc_seq)
              | Some _ -> best)
          with_entry None
      in
      match victim with
      | None -> with_entry
      | Some (victim_k, _) -> Parsed_config_map.remove victim_k with_entry
  in
  let next = { pcc_next_seq = seq + 1; pcc_entries = entries } in
  if not (Atomic.compare_and_set parsed_config_cache cur next) then
    store_parsed_config ~path ~home ~source_text ~parsed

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
  | Ok observation ->
    let source_text = observation.source_text in
    let home = Env_config_core.home_dir_opt () in
    (match Parsed_config_map.find_opt path (Atomic.get parsed_config_cache).pcc_entries with
     | Some entry
       when Option.equal String.equal entry.pc_home home
            && (entry.pc_source_text == source_text
                || String.equal entry.pc_source_text source_text) ->
       Ok entry.pc_parsed
     | Some _ | None ->
       (match Runtime_toml.parse_string source_text with
        | Ok parsed ->
          if Option.equal String.equal home (Env_config_core.home_dir_opt ()) then
            store_parsed_config ~path ~home ~source_text ~parsed;
          Ok parsed
        | Error errors -> unread (Unparsable errors)))
type login_target = {
  client : Runtime_setup_login_client.client;
  cli_path : string;
  spawn_path : string;
}

let login_declaration (row : Runtime_wizard_inventory.integration) =
  let* _protocol = text row.protocol in
  let* selected_choice = match row.choice with
    | None -> Error Unsupported_connection
    | Some choice -> Ok choice in
  let* client = match selected_choice with
    | Runtime_setup_spec.Codex -> Ok Runtime_setup_login_client.Codex
    | Claude_code -> Ok Runtime_setup_login_client.Claude
    | Mistral_vibe -> Ok Runtime_setup_login_client.Mistral_vibe
    | Kimi_acp -> Ok Runtime_setup_login_client.Kimi_code
    | Antigravity_acp -> Ok Runtime_setup_login_client.Antigravity_acp
    | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages
    | Gemini | Vertex_gemini -> Error Unsupported_connection in
  let+ command = text row.command in
  client, command

let integration_of_config config ~integration_id =
  let rows = Runtime_wizard_inventory.integrations ~include_credential_references:false config in
  let named (row : Runtime_wizard_inventory.integration) = String.equal row.id integration_id in
  match List.filter named rows with
  | [row] -> Ok row
  | [] | _ :: _ :: _ -> Error Invalid_request

(* A person binds their own account to a provider template. The client's
   identity survives even when operator sign-in cannot update that file. *)
let login_declaration_of_config config ~integration_id =
  let* row = integration_of_config config ~integration_id in
  login_declaration row

(* The inventory row a login makes a new account of [native] through: a
   Codex or Claude Code row no provider of runtime.toml declares, first in
   the inventory's order. *)
let client_row_of_config config (native : Runtime_setup_login_client.native) =
  let logs_in_to_a_new_home (row : Runtime_wizard_inventory.integration) =
    match row.origin with
    | Runtime_wizard_inventory.Runtime_config -> false
    | Runtime_wizard_inventory.(Agent_core_catalog | Masc_integration) ->
      (match login_declaration row, native with
       | Ok (Runtime_setup_login_client.Codex, (_ : string)), Runtime_setup_login_client.Codex_home
       | Ok (Runtime_setup_login_client.Claude, (_ : string)), Runtime_setup_login_client.Claude_home ->
         true
       | Ok ((Runtime_setup_login_client.Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp),
             (_ : string)), (Runtime_setup_login_client.Codex_home | Claude_home)
       | Error (_ : error), (Runtime_setup_login_client.Codex_home | Claude_home) -> false)
  in
  Runtime_wizard_inventory.integrations ~include_credential_references:false config
  |> List.find_opt logs_in_to_a_new_home
  |> Option.map (fun (row : Runtime_wizard_inventory.integration) -> row.id)

let resolve_login_target client ~command =
  let install_client = match client with
    | Runtime_setup_login_client.Codex -> Runtime_official_cli_install.Codex
    | Runtime_setup_login_client.Claude -> Runtime_official_cli_install.Claude
    | Runtime_setup_login_client.Mistral_vibe -> Runtime_official_cli_install.Mistral_vibe
    | Runtime_setup_login_client.Kimi_code -> Runtime_official_cli_install.Kimi_code
    | Runtime_setup_login_client.Antigravity_acp -> Runtime_official_cli_install.Antigravity in
  let+ spawn_path =
    Runtime_official_cli_install.spawn_path install_client ~command
    |> Result.map_error (fun error -> Executable_path_unavailable error)
  in
  {client; cli_path = command; spawn_path}

let login_target_of_config config ~integration_id =
  let* row = integration_of_config config ~integration_id in
  if not row.official_login then Error Unsupported_connection
  else
    let* client, command = login_declaration row in
    resolve_login_target client ~command
