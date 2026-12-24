module Secrets = Settings_secrets
module Store = Keeper_secret_projection
module Apply = Server_settings_apply
module Slack = Server_slack_keeper_apps
module Connectors = Server_connector_credentials
module Channel_routes = Server_routes_http_routes_channel_gate

open Result.Syntax

type left_out =
  { name : string
  ; reason : string
  }

type found =
  { secrets : Secrets.secret list
  ; left_out : left_out list
  }

(* The shared scope is asked for under a Keeper name that it ignores. *)
let place_of_scope = function
  | Secrets.Every_keeper -> "", Store.Shared_secret
  | Secrets.One_keeper keeper -> keeper, Store.Keeper_secret
;;

let contents ~base_path scope =
  let keeper_name, scope = place_of_scope scope in
  Store.scope_contents ~base_path ~keeper_name scope
;;

(* The authorization log may no longer name a person's Keeper whose
   declaration is left, so that is read as well. *)
let operators ~(config : Workspace.config) keeper =
  (* The stores spell the name their own way. Another spelling would be asked
     for here and kept there, under a Keeper that was not asked for. *)
  if not (String.equal keeper (Common.safe_filename keeper))
  then Error "this is not how a Keeper's name is written"
  else (
    match Keeper_access.operator_edits_definition ~keeper with
    | Error refusal -> Error (Keeper_access.definition_refusal_to_string ~keeper refusal)
    | Ok () ->
      let path =
        Filename.concat
          (Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
          (keeper ^ Config_dir_resolver.keeper_toml_suffix)
      in
      if not (Sys.file_exists path)
      then Ok ()
      else
        let* declaration = Safe_ops.read_file_safe path in
        let* _ =
          Keeper_toml_loader.parse_toml declaration
          |> Result.map_error (fun _ -> "this Keeper's declaration could not be read")
        in
        if Person_keeper_declaration.written_for_a_person declaration
        then
          Error
            (Keeper_access.definition_refusal_to_string ~keeper Keeper_access.Persons_keeper)
        else Ok ())
;;

let documents_here ~config item =
  Server_settings_capture.read_here ~config ~bundled_skills:[] item
  |> Result.map_error Server_settings_capture.error_to_string
;;

let runtime_text ~config =
  let+ here = documents_here ~config Settings_item.Runtime in
  match here.documents with
  | [] -> ""
  | ((_ : string), text) :: _ -> text
;;

(* Reading *)

let nothing = { secrets = []; left_out = [] }

let both left right =
  { secrets = left.secrets @ right.secrets; left_out = left.left_out @ right.left_out }
;;

let read_scope ~base_path scope =
  let+ contents = contents ~base_path scope in
  List.map (fun (name, value) -> Secrets.Env { scope; name; value }) contents.env
  @ List.map (fun (path, value) -> Secrets.File { scope; path; value }) contents.files
  @ Option.fold
      ~none:[]
      ~some:(fun text -> [ Secrets.References { scope; text } ])
      contents.references
;;

let read_keeper_values ~(config : Workspace.config) =
  let base_path = config.base_path in
  let* here = documents_here ~config Settings_item.Keepers in
  let own =
    List.filter_map
      (fun (name, (_ : string)) ->
        Filename.chop_suffix_opt ~suffix:Config_dir_resolver.keeper_toml_suffix name)
      here.documents
    |> List.filter (fun keeper_name ->
      match Store.keeper_secret_purge_target ~base_path ~keeper_name with
      | Store.Workspace_keeper_root (_ : string) -> true
      | Store.Shared_base_scope -> false)
  in
  let folder root = Filename.basename root in
  let read_folders =
    folder (Store.secret_root ~base_path ~keeper_name:Store.shared_scope_dirname)
    :: List.map (fun keeper_name -> folder (Store.secret_root ~base_path ~keeper_name)) own
  in
  let store = Filename.dirname (Store.secret_root ~base_path ~keeper_name:Store.shared_scope_dirname) in
  let* folders =
    match Sys.readdir store with
    | names -> Ok (List.sort String.compare (Array.to_list names))
    | exception Sys_error reason -> if Sys.file_exists store then Error reason else Ok []
  in
  let left_out =
    List.filter_map
      (fun name ->
        if List.mem name read_folders
        then None
        else Some { name; reason = "it belongs to no Keeper of the operators" })
      folders
  in
  let+ secrets =
    List.fold_right
      (fun scope rest ->
        let* rest = rest in
        let+ secrets = read_scope ~base_path scope in
        secrets @ rest)
      (Secrets.Every_keeper :: List.map (fun keeper -> Secrets.One_keeper keeper) own)
      (Ok [])
  in
  { secrets; left_out }
;;

let read_provider_keys ~config =
  let+ text = runtime_text ~config in
  List.fold_right
    (fun (provider, path) found ->
      match Runtime_api_key_file.read_file path with
      | Ok key -> { found with secrets = Secrets.Provider_key { provider; key } :: found.secrets }
      | Error error ->
        let reason =
          Runtime_api_key_file.(read_error_to_string (read_error_of_file_error error))
        in
        { found with left_out = { name = "provider " ^ provider; reason } :: found.left_out })
    (Settings_arrival.key_files text)
    nothing
;;

let in_environment = "its token is an environment variable of the server"

let read_bot_token ~read ~source secret =
  let+ token = read () in
  match token, source () with
  | Some token, _ -> { nothing with secrets = [ secret token ] }
  | None, `Env ->
    { nothing with left_out = [ { name = Secrets.name (secret ""); reason = in_environment } ] }
  | None, (`File | `None) -> nothing
;;

let read_slack_apps ~config =
  let+ loaded = Slack.load ~config in
  List.fold_right
    (fun (keeper, decision) found ->
      let stays reason =
        { found with left_out = { name = Secrets.slack_app_name keeper; reason } :: found.left_out }
      in
      match operators ~config keeper with
      | Error reason -> stays reason
      | Ok () ->
        (match decision, List.assoc_opt keeper loaded.reservations with
         | Slack.Refused (_ : Slack_app.refusal), _ -> stays "its app file does not start here either"
         | Slack.Starts (_ : Slack.tokens), None ->
           stays "its app file has no app id: save the app again on the Slack screen"
         | Slack.Starts { app_token; bot_token }, Some app_id ->
           { found with
             secrets = Secrets.Slack_app { keeper; app_id; app_token; bot_token } :: found.secrets
           }))
    loaded.decisions
    nothing
;;

let read_connector_tokens ~(config : Workspace.config) =
  let base_path = config.base_path in
  let* discord =
    read_bot_token
      ~read:(fun () -> Connectors.read_discord_bot_token ~base_path)
      ~source:Env_config_discord.credential_source
      (fun token -> Secrets.Discord_token token)
  in
  let* telegram =
    read_bot_token
      ~read:(fun () -> Connectors.read_telegram_bot_token ~base_path)
      ~source:Env_config_telegram.credential_source
      (fun token -> Secrets.Telegram_token token)
  in
  let+ slack = read_slack_apps ~config in
  both discord (both telegram slack)
;;

let read ~config groups =
  let* found =
    List.fold_right
      (fun group rest ->
        let* rest = rest in
        if List.mem group groups
        then
          let+ found =
            match group with
            | Secrets.Keeper_values -> read_keeper_values ~config
            | Secrets.Provider_keys -> read_provider_keys ~config
            | Secrets.Connector_tokens -> read_connector_tokens ~config
          in
          both found rest
        else Ok rest)
      Secrets.groups
      (Ok nothing)
  in
  if List.for_all (fun secret -> String.is_valid_utf_8 (Secrets.name secret)) found.secrets
  then Ok found
  else Error "the name of a secret file is not UTF-8"
;;

(* Comparing *)

type standing =
  | Add
  | Same
  | Refused of string

type row =
  { secret : Secrets.secret
  ; standing : standing
  }

let compared ~here value =
  match here with
  | None -> Add
  | Some here when String.equal here value -> Same
  | Some (_ : string) -> Refused "another value is here, and it stays"
;;

let settled = function
  | Ok standing -> standing
  | Error reason -> Refused reason
;;

(* [entry] is the name as the store would keep it. The listing finds a value
   under that very name; the disk also answers for another spelling of it. *)
let judge_entry ~base_path scope ~entry ~here value =
  let keeper_name, scope = place_of_scope scope in
  match here with
  | Some (_ : string) -> compared ~here value
  | None ->
    settled
      (let+ held = Store.holds_entry ~base_path ~keeper_name ~scope entry in
       if held then Refused "another spelling of this name is here, and it stays" else Add)
;;

let only_as_stored ~given stored =
  if String.equal given stored
  then Ok ()
  else Error (Printf.sprintf "it would be kept under another name, %S" stored)
;;

let judge_in_scope ~config ~contents scope judge =
  let base_path = config.Workspace.base_path in
  let owned =
    match scope with
    | Secrets.Every_keeper -> Ok ()
    | Secrets.One_keeper keeper ->
      (match Store.keeper_secret_purge_target ~base_path ~keeper_name:keeper with
       | Store.Workspace_keeper_root (_ : string) -> operators ~config keeper
       | Store.Shared_base_scope -> Error "this name is the one of the shared values")
  in
  settled
    (let* () = owned in
     let* contents = contents scope in
     judge contents)
;;

let judge_provider_key ~(config : Workspace.config) ~provider ~key =
  settled
    (let* text = runtime_text ~config in
     let* () =
       if Option.is_some (Runtime_api_key_file.key_of_string key)
       then Ok ()
       else Error "it is not an API key"
     in
     let moved =
       Runtime_setup_credentials.moved_key_path ~base_path:config.base_path ~provider_id:provider
     in
     let places =
       List.filter_map Fun.id [ List.assoc_opt provider (Settings_arrival.key_files text); moved ]
     in
     List.fold_right
       (fun path below ->
         match Runtime_api_key_file.read_file path with
         | Ok here -> Ok (compared ~here:(Some here) key)
         | Error Runtime_api_key_file.Missing -> below
         | Error
             (( Runtime_api_key_file.Relative_path
              | Runtime_api_key_file.Not_an_owned_regular_file
              | Runtime_api_key_file.Not_private
              | Runtime_api_key_file.Empty
              | Runtime_api_key_file.Control_character
              | Runtime_api_key_file.Json_document ) as error) ->
           Error
             Runtime_api_key_file.(read_error_to_string (read_error_of_file_error error)))
       places
       (Ok Add))
;;

let judge_bot_token ~read ~source token =
  match source () with
  | `Env -> Refused "this server has a token in its environment"
  | `File | `None ->
    settled
      (let+ here = read () in
       compared ~here token)
;;

let judge_slack_app ~(config : Workspace.config) ~keeper ~app_id (tokens : Slack.tokens) =
  let base_path = config.base_path in
  settled
    (let* () = operators ~config keeper in
     let path = Slack_apps.app_file ~base_path ~keeper_name:keeper in
     if Sys.file_exists path
     then (
       match Slack.read_app_file path with
       | Ok here
         when String.equal here.app_token tokens.app_token
              && String.equal here.bot_token tokens.bot_token -> Ok Same
       | Ok (_ : Slack.tokens) -> Error "another app is here, and it stays"
       | Error (_ : Slack_app.refusal) -> Error "an app file that does not read is here")
     else (
       match Slack.check_files ~base_path ~except_keeper:keeper tokens with
       | Error reason -> Error reason
       | Ok (Slack.Token_conflict owner) ->
         Error (Printf.sprintf "the Keeper %s has this app here" owner)
       | Ok (Slack.Other_reservations reservations) ->
         (match
            List.find_opt (fun ((_ : string), held) -> String.equal held app_id) reservations
          with
          | Some (owner, _) -> Error (Printf.sprintf "the Keeper %s has this app here" owner)
          | None -> Ok Add)))
;;

(* The settings are the ones this server read when it started. *)
let one_password_first =
  "set [one_password] in this server's runtime.toml and restart it before importing references"
;;

let judge ~(config : Workspace.config) ~contents secret =
  let base_path = config.base_path in
  let judge_in_scope = judge_in_scope ~config ~contents in
  match secret with
  | Secrets.Env { scope; name; value } ->
    judge_in_scope scope (fun (contents : Store.scope_contents) ->
      let* stored, value = Store.env_entry_as_stored ~name ~value in
      let* () = only_as_stored ~given:name stored in
      let referenced =
        match Option.map Keeper_secret_ref.parse_refs_file contents.references with
        | Some (Ok refs) -> List.mem_assoc name refs
        | Some (Error (_ : string)) | None -> false
      in
      if referenced
      then Error "a 1Password reference has this name here"
      else
        Ok
          (judge_entry
             ~base_path
             scope
             ~entry:(Store.Env_entry name)
             ~here:(List.assoc_opt name contents.env)
             value))
  | Secrets.File { scope; path; value } ->
    judge_in_scope scope (fun (contents : Store.scope_contents) ->
      let* stored = Store.file_entry_as_stored ~container_path:path ~value in
      let* () = only_as_stored ~given:path stored in
      Ok
        (judge_entry
           ~base_path
           scope
           ~entry:(Store.File_entry path)
           ~here:(List.assoc_opt path contents.files)
           value))
  | Secrets.References { scope; text } ->
    judge_in_scope scope (fun (contents : Store.scope_contents) ->
      match compared ~here:contents.references text with
      | (Same | Refused _) as standing -> Ok standing
      | Add ->
        let* refs = Keeper_secret_ref.parse_refs_file text in
        let* () =
          List.fold_left
            (fun checked (name, _) ->
              let* () = checked in
              let* stored, _ = Store.env_entry_as_stored ~name ~value:"reference" in
              let* () = only_as_stored ~given:name stored in
              if List.mem_assoc name contents.env
              then Error (Printf.sprintf "%s already has an env value here" name)
              else Ok ())
            (Ok ())
            refs
        in
        (match Env_config_secret_refs.op_path (), Env_config_secret_refs.token_file () with
         | Some op, Some (_ : string) when not (Filename.is_relative op) -> Ok Add
         | (Some (_ : string) | None), (Some (_ : string) | None) -> Error one_password_first))
  | Secrets.Provider_key { provider; key } -> judge_provider_key ~config ~provider ~key
  | Secrets.Discord_token token ->
    judge_bot_token
      ~read:(fun () -> Connectors.read_discord_bot_token ~base_path)
      ~source:Env_config_discord.credential_source
      token
  | Secrets.Telegram_token token ->
    judge_bot_token
      ~read:(fun () -> Connectors.read_telegram_bot_token ~base_path)
      ~source:Env_config_telegram.credential_source
      token
  | Secrets.Slack_app { keeper; app_id; app_token; bot_token } ->
    judge_slack_app ~config ~keeper ~app_id { app_token; bot_token }
;;

(* Each scope is read once for the whole file. *)
let plan ~(config : Workspace.config) secrets =
  let read = Hashtbl.create 16 in
  let contents scope =
    match Hashtbl.find_opt read scope with
    | Some contents -> contents
    | None ->
      let contents = contents ~base_path:config.base_path scope in
      Hashtbl.add read scope contents;
      contents
  in
  List.map (fun secret -> { secret; standing = judge ~config ~contents secret }) secrets
;;

(* Writing *)

type applied =
  { name : string
  ; outcome : Apply.outcome
  }

let save ~(config : Workspace.config) secret =
  let base_path = config.base_path in
  let connector_result = Result.map_error Connectors.write_error_to_string in
  match secret with
  | Secrets.Env { scope; name; value } ->
    let keeper_name, scope = place_of_scope scope in
    Store.create_env_entry ~base_path ~keeper_name ~scope ~name ~value
  | Secrets.File { scope; path; value } ->
    let keeper_name, scope = place_of_scope scope in
    Store.create_file_entry ~base_path ~keeper_name ~scope ~container_path:path ~value
  | Secrets.References { scope; text } ->
    let keeper_name, scope = place_of_scope scope in
    Store.save_references ~create_only:true ~base_path ~keeper_name ~scope text
  | Secrets.Provider_key { provider; key } ->
    Runtime_setup_credentials.save_moved ~base_path ~provider_id:provider ~secret:key
    |> Result.map_error Runtime_setup_credentials.error_message
  | Secrets.Discord_token bot_token ->
    connector_result (Connectors.write_discord_bot_token_for_next_start ~base_path ~bot_token)
  | Secrets.Telegram_token bot_token ->
    connector_result (Connectors.write_telegram_bot_token_for_next_start ~base_path ~bot_token)
  | Secrets.Slack_app { keeper; app_id; app_token; bot_token } ->
    Slack.write_app_file ~base_path ~keeper_name:keeper ~app_id ~app_token ~bot_token
    |> Result.map_error Slack.write_error_to_string
;;

(* The lock of the screen that saves the same file. The others have none. *)
let locked secret write =
  match secret with
  | Secrets.Discord_token (_ : string) -> Channel_routes.with_discord_config_crud_lock write
  | Secrets.Telegram_token (_ : string) -> Channel_routes.with_telegram_config_crud_lock write
  | Secrets.Slack_app _ -> Channel_routes.with_slack_apps_crud_lock write
  | Secrets.Env _ | Secrets.File _ | Secrets.References _ | Secrets.Provider_key _ -> write ()
;;

let write ~(config : Workspace.config) secret =
  let judge () = judge ~config ~contents:(contents ~base_path:config.base_path) secret in
  locked secret (fun () ->
    match judge () with
    | Refused reason -> Apply.Refused reason
    | Same -> Apply.Unchanged
    | Add ->
      (match save ~config secret with
       | Ok () -> Apply.Written
       | Error reason ->
         (match judge () with
          | Same -> Apply.Unconfirmed reason
          | Add | Refused (_ : string) -> Apply.Refused reason)))
;;

let apply ~config ~agent secrets chosen =
  List.map
    (fun name ->
      Eio.Cancel.protect (fun () ->
        let outcome =
          match
            List.find_opt (fun secret -> String.equal (Secrets.name secret) name) secrets
          with
          | None -> Apply.Refused "the file has no such secret"
          | Some secret ->
            (match write ~config secret with
             | outcome -> outcome
             | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
             | exception exn -> Apply.Unconfirmed (Printexc.to_string exn))
        in
        Apply.record ~config ~agent ~item:"secrets" ~name outcome;
        { name; outcome }))
    chosen
;;
