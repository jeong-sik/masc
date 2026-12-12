type tokens = { app_token : string; bot_token : string }

let token_key : Slack_app.token_kind -> string = function
  | Slack_app.App_token -> "app_token"
  | Slack_app.Bot_token -> "bot_token"

let read_token toml kind : (string, Slack_app.refusal) result =
  let key = token_key kind in
  match Otoml.find_opt toml Fun.id [ key ] with
  | None | Some (Otoml.TomlString "") -> Error (Slack_app.Missing_token kind)
  | Some (Otoml.TomlString value) -> Ok value
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
      | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Slack_app.Invalid_file (key ^ " must be a string"))

let read_app_file path =
  let open Result.Syntax in
  let* content =
    Safe_ops.read_file_safe path |> Result.map_error (fun detail -> Slack_app.Invalid_file detail)
  in
  let* toml =
    Otoml.Parser.from_string_result content
    |> Result.map_error (fun detail -> Slack_app.Invalid_file detail)
  in
  let* app_token = read_token toml Slack_app.App_token in
  let* bot_token = read_token toml Slack_app.Bot_token in
  Ok { app_token; bot_token }

type rows = { channels : string list; direct_messages : string list }

type shared_tokens = { shared_app_token : string option; shared_bot_token : string option }

let shares_a_token a b = String.equal a.app_token b.app_token || String.equal a.bot_token b.bot_token

let uses_a_shared_token shared tokens =
  Option.equal String.equal shared.shared_app_token (Some tokens.app_token)
  || Option.equal String.equal shared.shared_bot_token (Some tokens.bot_token)

let decide ~shared ~rows_for files =
  (* §3.7: rows first. A Keeper whose rows cannot be read, or still point at
     it, keeps the shared route whatever its file says. *)
  let readable =
    List.map
      (fun (keeper_name, read) ->
         let outcome =
           match rows_for keeper_name with
           | Error error -> Error (Slack_app.Not_started (Slack_app.Refused (Slack_app.Rows_unreadable error)))
           | Ok { channels; direct_messages }
             when not (List.is_empty channels && List.is_empty direct_messages) ->
             Error (Slack_app.Not_started (Slack_app.Rows_remain { channels; direct_messages }))
           | Ok _ -> (
             match read with
             | Error refusal -> Error (Slack_app.Not_started (Slack_app.Refused refusal))
             | Ok tokens -> Ok tokens)
         in
         (keeper_name, outcome))
      files
  in
  let candidates =
    List.filter_map
      (fun (keeper_name, outcome) ->
         match outcome with
         | Ok tokens -> Some (keeper_name, tokens)
         | Error _ -> None)
      readable
  in
  (* §3.3 step 1: before any network call. Two Keeper apps on one token
     both stay down; one on a shared token stays down alone. *)
  let decided =
    List.map
      (fun (keeper_name, outcome) ->
         match outcome with
         | Error entry -> (keeper_name, entry), None
         | Ok tokens ->
           let same_as other = Slack_app.Not_started (Slack_app.Refused (Slack_app.Same_token_as other)) in
           if uses_a_shared_token shared tokens then (keeper_name, same_as Slack_app.Shared), None
           else (
             match
               List.find_opt
                 (fun (other, other_tokens) ->
                    (not (String.equal other keeper_name)) && shares_a_token tokens other_tokens)
                 candidates
             with
             | Some (other, _) -> (keeper_name, same_as (Slack_app.Keeper_app { keeper_name = other })), None
             | None -> (keeper_name, Slack_app.Started Slack_app.Verifying), Some (keeper_name, tokens)))
      readable
  in
  (List.map fst decided, List.filter_map snd decided)

type loaded = {
  entries : (string * Slack_app.keeper_app_entry) list;
  started : (string * tokens) list;
  stray_files : string list;
}

let declared_keeper_names config =
  match Keeper_meta_store.keeper_names_result config with
  | Error detail -> Error ("Keeper names unread: " ^ detail)
  | Ok persisted ->
    Ok (List.sort_uniq String.compare (persisted @ Keeper_meta_store.configured_keeper_names config))

let rows_for ~channel_rows keeper_name =
  let open Result.Syntax in
  let* rows = channel_rows in
  let* direct_messages = Channel_gate_slack_state.bound_direct_messages ~keeper_name in
  let channels =
    List.filter_map
      (fun (row : Channel_gate_binding_store.binding) ->
         if String.equal row.keeper_name keeper_name then Some row.channel_id else None)
      rows
  in
  Ok { channels; direct_messages }

let load ~(config : Workspace.config) ~shared =
  let open Result.Syntax in
  let base_path = config.base_path in
  let dir = Slack_apps.apps_dir ~base_path in
  let* names =
    match Sys.readdir dir with
    | names -> Ok (Array.to_list names)
    | exception Sys_error detail ->
      if Sys.file_exists dir then Error ("Slack app folder unread: " ^ detail) else Ok []
  in
  match names with
  | [] -> Ok { entries = []; started = []; stray_files = [] }
  | _ :: _ ->
    let* keepers = declared_keeper_names config in
    let file_of keeper_name = Filename.basename (Slack_apps.app_file ~base_path ~keeper_name) in
    let files =
      List.filter_map
        (fun keeper_name ->
           if List.exists (String.equal (file_of keeper_name)) names then
             Some (keeper_name, read_app_file (Slack_apps.app_file ~base_path ~keeper_name))
           else None)
        keepers
    in
    let known = List.map (fun keeper_name -> file_of keeper_name) keepers in
    let stray_files = List.filter (fun name -> not (List.exists (String.equal name) known)) names in
    let channel_rows = Channel_gate_slack_state.read_bindings_result () in
    let entries, started = decide ~shared ~rows_for:(rows_for ~channel_rows) files in
    Ok { entries; started; stray_files }
