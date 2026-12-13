type tokens = { app_token : string; bot_token : string }

let token_key : Slack_app.token_kind -> string = function
  | Slack_app.App_token -> "app_token"
  | Slack_app.Bot_token -> "bot_token"

let read_token toml kind : (string, Slack_app.refusal) result =
  let key = token_key kind in
  (* Trimmed like the shared tokens ({!Env_config_slack}), so the
     same-token checks compare like with like. *)
  match Otoml.find_opt toml Fun.id [ key ] with
  | None -> Error (Slack_app.Missing_token kind)
  | Some (Otoml.TomlString value) -> (
    match String.trim value with
    | "" -> Error (Slack_app.Missing_token kind)
    | trimmed -> Ok trimmed)
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
      | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Slack_app.Invalid_file (key ^ " must be a string"))

(* Otoml's messages quote the text they could not read, and a line of this
   file may be a token: [xoxb-…] alone on a line comes back as
   ["xoxb-…" is not a valid key]. Only the position leaves this function. *)
let parse_app_file content =
  match Otoml.Parser.from_string content with
  | toml -> Ok toml
  | exception Otoml.Parse_error (Some (line, column), _) ->
    Error (Slack_app.Invalid_file (Printf.sprintf "not TOML at line %d, character %d" line column))
  | exception Otoml.Parse_error (None, _) -> Error (Slack_app.Invalid_file "not TOML")
  | exception Otoml.Duplicate_key _ -> Error (Slack_app.Invalid_file "a key or table is repeated")
  (* Otoml converts numbers with [int_of_string] and friends, so an oversized
     number raises [Failure]. *)
  | exception Failure _ -> Error (Slack_app.Invalid_file "not TOML")

let parse_app_tokens content =
  let open Result.Syntax in
  let* toml = parse_app_file content in
  let* app_token = read_token toml Slack_app.App_token in
  let* bot_token = read_token toml Slack_app.Bot_token in
  Ok { app_token; bot_token }

let read_app_file path =
  let open Result.Syntax in
  let* content =
    Safe_ops.read_file_safe path |> Result.map_error (fun detail -> Slack_app.Invalid_file detail)
  in
  parse_app_tokens content

let read_app_file_if_present path =
  match Safe_ops.read_file_opt_result path with
  | Ok (Some content) -> Result.map Option.some (parse_app_tokens content)
  | Error err -> Error (Slack_app.Invalid_file (Safe_ops.read_file_error_to_string err))
  | Ok None ->
    (* [open(2)] returned ENOENT, which also covers a dangling symbolic link.
       Inspect with [lstat] on a systhread so genuinely absent files return
       [Ok None] while broken symlinks and permission/directory errors surface
       as [Invalid_file]. *)
    (match
       Eio_guard.run_in_systhread ~label:"slack-app-lstat" (fun () ->
         try Ok (Some (Unix.lstat path)) with
         | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
         | Unix.Unix_error (err, fn, _) ->
           Error
             (Printf.sprintf "cannot inspect Slack app file (%s): %s" fn
                (Unix.error_message err)))
     with
     | Ok None -> Ok None
     | Error detail -> Error (Slack_app.Invalid_file detail)
     | Ok (Some st) ->
       if st.Unix.st_kind = Unix.S_LNK then
         Error (Slack_app.Invalid_file ("broken symbolic link: " ^ path))
       else Result.map Option.some (read_app_file path))

type rows = { channels : string list; direct_messages : string list }

type shared_tokens = { shared_app_token : string option; shared_bot_token : string option }

let shares_a_token a b = String.equal a.app_token b.app_token || String.equal a.bot_token b.bot_token

let uses_a_shared_token shared tokens =
  Option.equal String.equal shared.shared_app_token (Some tokens.app_token)
  || Option.equal String.equal shared.shared_bot_token (Some tokens.bot_token)

type decision =
  | Stays_shared of Slack_app.not_started
  | Starts of tokens

let decide ~shared ~rows_for files =
  (* §3.7: rows first. A Keeper whose rows cannot be read, or still point at
     it, keeps the shared route whatever its file says. *)
  let readable =
    List.map
      (fun (keeper_name, read) ->
         let outcome =
           match rows_for keeper_name with
           | Error error -> Error (Slack_app.Refused (Slack_app.Rows_unreadable error))
           | Ok { channels; direct_messages }
             when not (List.is_empty channels && List.is_empty direct_messages) ->
             Error (Slack_app.Rows_remain { channels; direct_messages })
           | Ok _ -> (
             match read with
             | Error refusal -> Error (Slack_app.Refused refusal)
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
  List.map
    (fun (keeper_name, outcome) ->
       let same_as other = Stays_shared (Slack_app.Refused (Slack_app.Same_token_as other)) in
       match outcome with
       | Error reason -> (keeper_name, Stays_shared reason)
       | Ok tokens when uses_a_shared_token shared tokens -> (keeper_name, same_as Slack_app.Shared)
       | Ok tokens -> (
         match
           List.find_opt
             (fun (other, other_tokens) ->
                (not (String.equal other keeper_name)) && shares_a_token tokens other_tokens)
             candidates
         with
         | Some (other, _) -> (keeper_name, same_as (Slack_app.Keeper_app { keeper_name = other }))
         | None -> (keeper_name, Starts tokens)))
    readable

type loaded = {
  decisions : (string * decision) list;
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
      (match Unix.lstat dir with
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
       | exception Unix.Unix_error _ -> Error ("Slack app folder unread: " ^ detail)
       | (_ : Unix.stats) -> Error ("Slack app folder unread: " ^ detail))
  in
  match names with
  | [] -> Ok { decisions = []; stray_files = [] }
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
    Ok { decisions = decide ~shared ~rows_for:(rows_for ~channel_rows) files; stray_files }

let binding_rows_for ~keeper_name =
  let channel_rows = Channel_gate_slack_state.read_bindings_result () in
  rows_for ~channel_rows keeper_name

let read_apps_dir_entries ~base_path =
  let dir = Slack_apps.apps_dir ~base_path in
  Eio_guard.run_in_systhread ~label:"slack-apps-readdir" (fun () ->
    match Sys.readdir dir with
    | names -> Ok (Array.to_list names |> List.sort String.compare)
    | exception Sys_error detail ->
      (match Unix.lstat dir with
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
       | exception Unix.Unix_error _ -> Error ("Slack app folder unread: " ^ detail)
       | (_ : Unix.stats) -> Error ("Slack app folder unread: " ^ detail)))

let find_keeper_app_duplicate_token ~base_path tokens =
  match Slack_apps.duplicate_bot_token_owner ~bot_token:tokens.bot_token () with
  | Some _ as owner -> Ok owner
  | None ->
    let open Result.Syntax in
    let* names = read_apps_dir_entries ~base_path in
    let dir = Slack_apps.apps_dir ~base_path in
    let conflict =
      List.find_map
        (fun name ->
           if not (Filename.check_suffix name ".toml") then None
           else
             match read_app_file (Filename.concat dir name) with
             | Ok other_tokens when shares_a_token tokens other_tokens ->
               let other_keeper =
                 match Filename.chop_suffix_opt ~suffix:".toml" name with
                 | Some keeper -> keeper
                 | None -> name
               in
               Some (Slack_app.Keeper_app { keeper_name = other_keeper })
             | Ok _ | Error _ -> None)
        names
    in
    Ok conflict

let find_duplicate_token ~base_path ~shared ~except_keeper tokens =
  if uses_a_shared_token shared tokens then
    Ok (Some Slack_app.Shared)
  else
    match
      Slack_apps.duplicate_bot_token_owner ~except_keeper ~bot_token:tokens.bot_token ()
    with
    | Some _ as owner -> Ok owner
    | None ->
      let open Result.Syntax in
      let* names = read_apps_dir_entries ~base_path in
      let dir = Slack_apps.apps_dir ~base_path in
      let self_filename = Filename.basename (Slack_apps.app_file ~base_path ~keeper_name:except_keeper) in
      let conflict =
        List.find_map
          (fun name ->
             if String.equal name self_filename || not (Filename.check_suffix name ".toml") then
               None
             else
               match read_app_file (Filename.concat dir name) with
               | Ok other_tokens when shares_a_token tokens other_tokens ->
                 let other_keeper =
                   match Filename.chop_suffix_opt ~suffix:".toml" name with
                   | Some keeper -> keeper
                   | None -> name
                 in
                 Some (Slack_app.Keeper_app { keeper_name = other_keeper })
               | Ok _ | Error _ -> None)
          names
      in
      Ok conflict

let format_app_file ~app_token ~bot_token =
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ ("app_token", Otoml.TomlString app_token)
       ; ("bot_token", Otoml.TomlString bot_token)
       ])

let ensure_apps_dir ~base_path =
  let dir = Slack_apps.apps_dir ~base_path in
  let parent = Filename.dirname dir in
  try
    Fs_compat.mkdir_p parent;
    Eio_guard.run_in_systhread ~label:"slack-apps-mkdir" (fun () ->
      (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let st = Unix.lstat dir in
      if st.Unix.st_kind <> Unix.S_DIR then
        Error ("Slack app directory path is not a directory: " ^ dir)
      else (
        Unix.chmod dir 0o700;
        Ok dir))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, fn, _) ->
    Error
      (Printf.sprintf "cannot prepare Slack apps directory (%s): %s" fn (Unix.error_message err))
  | Sys_error detail -> Error ("cannot prepare Slack apps directory: " ^ detail)

type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

let write_error_to_string = function
  | Write_before_rename detail | Write_after_rename detail -> detail

let write_app_file ~base_path ~keeper_name ~app_token ~bot_token =
  match ensure_apps_dir ~base_path with
  | Error detail -> Error (Write_before_rename detail)
  | Ok _dir ->
    let path = Slack_apps.app_file ~base_path ~keeper_name in
    let content = format_app_file ~app_token ~bot_token in
    match
      Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
        Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
        output_string oc content;
        flush oc)
    with
    | Ok () -> Ok ()
    | Error failure ->
      (match failure.exception_ with
       | Eio.Cancel.Cancelled _ ->
         Printexc.raise_with_backtrace failure.exception_ failure.backtrace
       | _ ->
         let detail = Fs_compat.atomic_replace_failure_to_string failure in
         (match failure.stage with
          | Fs_compat.Before_rename -> Error (Write_before_rename detail)
          | Fs_compat.After_rename -> Error (Write_after_rename detail)))

let fsync_dir_best_effort dir =
  try
    let fd = Unix.openfile dir [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () ->
         try Unix.fsync fd with
         | Unix.Unix_error _ -> ())
  with
  | Unix.Unix_error _ -> ()

let delete_app_file ~base_path ~keeper_name =
  let path = Slack_apps.app_file ~base_path ~keeper_name in
  try
    Eio_guard.run_in_systhread ~label:"slack-apps-delete" (fun () ->
      match Unix.unlink path with
      | () ->
        fsync_dir_best_effort (Filename.dirname path);
        Ok true
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, fn, _) ->
    Error (Printf.sprintf "cannot delete Slack app file (%s): %s" fn (Unix.error_message err))
  | Sys_error detail -> Error ("cannot delete Slack app file: " ^ detail)
