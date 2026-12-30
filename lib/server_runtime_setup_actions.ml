type config_unread = Unreadable of string | Unparsable of Runtime_toml.unread
type error = Invalid_request | Configuration_unavailable of config_unread | Unsupported_connection
  | Executable_path_unavailable of Runtime_official_cli_install.path_error
let error_message = function
  | Invalid_request -> "runtime.toml declares no account of this id."
  | Configuration_unavailable (Unreadable _ | Unparsable _) -> "The workspace configuration could not be read."
  | Unsupported_connection -> "This integration does not use this kind of account."
  | Executable_path_unavailable error -> Runtime_official_cli_install.path_error_message error
open Result.Syntax
let config_path ~base_path =
  Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) Masc_entry.(name Config)) Config_dir_resolver.runtime_toml_filename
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

let config_with_revision ~base_path =
  let path = config_path ~base_path in
  let unread reason =
    let kind, diagnostic = match reason with
      | Unreadable detail -> "unreadable", detail
      | Unparsable unread -> "unparsable",
        Runtime_config_error.to_diagnostic_text ~config_path:path (Runtime_config_error.File_unread unread) in
    Log.Server.emit Log.Warn ~details:(`Assoc ["path",`String path; "reason",`String kind])
      ("The workspace configuration could not be read: " ^ diagnostic);
    Error (Configuration_unavailable reason) in
  match Runtime_config_file.load_config_observation ~runtime_config_path:path () with
  | Error detail -> unread (Unreadable detail)
  | Ok observation ->
    let source_text = observation.source_text in
    let parsed_at_source parsed = Ok (parsed, observation.source_revision) in
    let home = Env_config_core.home_dir_opt () in
    (match Parsed_config_map.find_opt path (Atomic.get parsed_config_cache).pcc_entries with
     | Some entry
       when Option.equal String.equal entry.pc_home home
            && (entry.pc_source_text == source_text
                || String.equal entry.pc_source_text source_text) ->
       parsed_at_source entry.pc_parsed
     | Some _ | None ->
       (match Runtime_toml.read_text source_text with
        | Ok parsed ->
          if Option.equal String.equal home (Env_config_core.home_dir_opt ()) then
            store_parsed_config ~path ~home ~source_text ~parsed;
          parsed_at_source parsed
        | Error unparsed -> unread (Unparsable unparsed)))

let config ~base_path = Result.map fst (config_with_revision ~base_path)

type login_target = {
  client : Runtime_setup_login_client.client;
  cli_path : string;
  spawn_path : string;
}

let declared_provider config ~integration_id =
  Runtime_schema.provider_of_id config integration_id
  |> Option.to_result ~none:Invalid_request

(* The client that signs in to a declared account, under the command the
   account runs. *)
let client_of_provider (provider : Runtime_schema.provider) =
  match
    ( Runtime_setup_login_client.of_service (Runtime_schema.service_of_provider provider)
    , provider.transport )
  with
  | Some client, Cli command -> Ok (client, command)
  | Some _, Http _ | None, (Cli _ | Http _) -> Error Unsupported_connection

(* A person binds their own account to a provider template. The client's
   identity survives even when operator sign-in cannot update that file. *)
let login_declaration_of_config config ~integration_id =
  Result.bind (declared_provider config ~integration_id) client_of_provider

let resolve_login_target client ~command =
  let install_client = Runtime_setup_login_client.installation client in
  let+ spawn_path =
    Runtime_official_cli_install.spawn_path install_client ~command
    |> Result.map_error (fun error -> Executable_path_unavailable error)
  in
  {client; cli_path = command; spawn_path}

let login_target_of_service service =
  match Runtime_setup_login_client.of_service service with
  | None -> Error Unsupported_connection
  | Some client ->
    let installed = Runtime_setup_login_client.installation client in
    resolve_login_target client ~command:(Runtime_official_cli_install.name installed)

let login_target_of_config config ~integration_id =
  let* provider = declared_provider config ~integration_id in
  let* client, command = client_of_provider provider in
  match Runtime_setup_login_client.operator_account ~declared:(Some provider) client with
  | Error Runtime_setup_login_client.Unsupported_connection -> Error Unsupported_connection
  (* The caller says why an account that states no home cannot be signed in to. *)
  | Error Runtime_setup_login_client.Inherited_home
  | Ok (New_home | Declared_home _ | Host_store) -> resolve_login_target client ~command
