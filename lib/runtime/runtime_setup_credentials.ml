type pending = { path : string; mutable retained : bool }
type error = Invalid_secret | Private_storage_unavailable | Provider_not_http | Configuration_rejected | Configuration_changed | Account_scope_changed
let error_message = function
  | Invalid_secret -> "Enter one raw API key, not a credential document."
  | Private_storage_unavailable -> "Private credential storage is unavailable. Check the user configuration directory permissions."
  | Provider_not_http -> "Select an existing HTTP provider connection."
  | Configuration_rejected -> "The connection configuration could not be saved; its existing settings were preserved."
  | Configuration_changed -> "Connection settings changed. Refresh before applying an API key."
  | Account_scope_changed -> "This connection no longer belongs to the selected account. Refresh Accounts before applying an API key."
let accepts_api_key (provider : Runtime_schema.provider) =
  match provider.transport with
  | Runtime_schema.Http _ -> true
  | Cli _ -> false

let reference_path pending = pending.path
let retain pending = pending.retained <- true
let remove_uncommitted pending =
  if not pending.retained then
    try Unix.unlink pending.path with
    | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
    | Unix.Unix_error (error, _, _) ->
      Log.Runtime.warn "an API key file that no account uses could not be removed: %s"
        (Unix.error_message error)
let valid_secret secret = Option.is_some (Runtime_api_key_file.key_of_string secret)
let directory () =
  match Env_config_core.default_base_path_record_path_opt () with
  | None -> None
  | Some record ->
    let parent = Filename.dirname record in
    if Filename.is_relative parent then None else Some (Filename.concat parent "credentials")
let moved_key_path ~base_path ~provider_id =
  let digest = Agent_core_sha256.(to_hex (digest_string (base_path ^ "\000" ^ provider_id))) in
  Option.map (fun directory -> Filename.concat directory ("moved-" ^ digest)) (directory ())
let save_at ~name ~secret () =
  let secret = String.trim secret in
  if not (valid_secret secret) then Error Invalid_secret else
  match directory () with
  | None -> Error Private_storage_unavailable
  | Some directory ->
    try
      Fs_compat.mkdir_p (Filename.dirname directory);
      (try Unix.mkdir directory 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let stat = Unix.lstat directory in
      if stat.st_kind <> Unix.S_DIR || stat.st_uid <> Unix.geteuid () || stat.st_perm land 0o077 <> 0
      then Error Private_storage_unavailable
      else
        let path = Filename.concat (Unix.realpath directory) (name ()) in
        let pending = { path; retained = false } in
        (try Auth.save_private_text_file path secret; Ok pending with
         | Eio.Cancel.Cancelled _ as cancellation ->
           let backtrace = Printexc.get_raw_backtrace () in
           remove_uncommitted pending;
           Printexc.raise_with_backtrace cancellation backtrace
         | Sys_error _ | Unix.Unix_error _ ->
           remove_uncommitted pending; Error Private_storage_unavailable)
    with Sys_error _ | Unix.Unix_error _ -> Error Private_storage_unavailable
let save ~secret () = save_at ~name:(fun () -> "api-" ^ Auth.generate_token ()) ~secret ()
let save_moved ~base_path ~provider_id ~secret =
  match moved_key_path ~base_path ~provider_id with
  | None -> Error Private_storage_unavailable
  | Some path ->
    save_at ~name:(fun () -> Filename.basename path) ~secret () |> Result.map retain
exception Provider_rejected
exception Revision_changed
exception Scope_changed
exception Line_edit_refused
let apply_to_provider ~runtime_config_path ~provider_id ~expected_source_revision
    ?expected_scope_id pending =
  let edit contents =
    let observed = Runtime.config_observation ~path:runtime_config_path contents in
    if Runtime.config_source_revision_to_string observed.source_revision <> expected_source_revision
    then raise Revision_changed;
    let config = match Runtime_toml.parse_string contents with
      | Ok config -> config | Error _ -> raise Provider_rejected in
    let provider = List.find_opt (fun (p : Runtime_schema.provider) -> p.id = provider_id) config.providers in
    (match provider with
     | Some ({ credentials; _ } as provider) when accepts_api_key provider ->
       (match expected_scope_id with
        | None -> ()
        | Some expected ->
          let scope =
            Runtime_credential_selection.current_quota_scope ~provider_id credentials
          in
          if not (String.equal expected (Runtime_quota_window.scope_id scope))
          then raise Scope_changed)
     | Some _ | None -> raise Provider_rejected);
    let table = Runtime_toml_namespace.(path Providers) ("\"" ^ Toml_line_editor.escape_string provider_id ^ "\".credentials") in
    List.fold_left (fun text (key, value) ->
      match Toml_line_editor.edit_table_scalar text ~path:table ~key ~value with
      | Ok text -> text
      | Error (_ : Toml_line_editor.refusal) -> raise Line_edit_refused)
      contents ["type", Some "file"; "path", Some pending.path; "key", None; "value", None]
  in
  try
    match Runtime.edit_config_text ~runtime_config_path edit with
    | Ok receipt -> retain pending; Ok receipt
    | Error _ -> Error Configuration_rejected
  with
  | Provider_rejected -> Error Provider_not_http
  | Revision_changed -> Error Configuration_changed
  | Scope_changed -> Error Account_scope_changed
  | Line_edit_refused -> Error Configuration_rejected
