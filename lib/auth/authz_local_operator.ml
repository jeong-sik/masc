(* See the interface. *)

open Result.Syntax

let key_bytes = 32
let key_hex_length = 2 * key_bytes
let directory_mode = 0o700
let group_other_write_bits = 0o022
let group_other_access_bits = 0o077

let auth_dir = Common.auth_dir_from_base_path

let key_path ~base_path = Filename.concat (auth_dir ~base_path) "local-operator.key"
let session_path ~base_path = Filename.concat (auth_dir ~base_path) "local-operator.session"

let draw_key () = Random_id.hex ~bytes:key_bytes

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

let is_valid_key text =
  String.length text = key_hex_length && String.for_all is_lower_hex text
;;

type write_error =
  | Directory_unusable of
      { dir : string
      ; detail : string
      }
  | Not_replaced of
      { path : string
      ; detail : string
      }
  | Replaced_but_not_durable of
      { path : string
      ; detail : string
      }

let write_error_to_string = function
  | Directory_unusable { dir; detail } ->
    Printf.sprintf "the auth directory %s cannot hold private files: %s" dir detail
  | Not_replaced { path; detail } ->
    Printf.sprintf "the private file %s was not replaced: %s" path detail
  | Replaced_but_not_durable { path; detail } ->
    Printf.sprintf
      "the private file %s was replaced and is not known to be durable: %s"
      path
      detail
;;

let process_owner_uid () = Unix.geteuid ()

let check_dir_stats stats =
  match stats.Unix.st_kind with
  | Unix.S_DIR ->
    if stats.Unix.st_uid <> process_owner_uid ()
    then
      Error
        (Printf.sprintf
           "it is owned by uid %d and this process runs as uid %d"
           stats.Unix.st_uid
           (process_owner_uid ()))
    else if stats.Unix.st_perm land group_other_write_bits <> 0
    then Error (Printf.sprintf "its mode %04o lets the group or others write it" stats.Unix.st_perm)
    else Ok ()
  | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
    Error "it is not a directory"
;;

let ensure_owned_directory_chain ~ownership_root target_dir =
  let* chain =
    Result.map_error
      Fs_compat.owned_directory_chain_rejection_to_string
      (Fs_compat.owned_directory_paths ~ownership_root target_dir)
  in
  let rec step = function
    | [] -> Ok ()
    | dir :: rest ->
      (match Unix.lstat dir with
       | stats ->
         let* () = check_dir_stats stats in
         step rest
       | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
         (match Unix.mkdir dir directory_mode with
          | () ->
            (match Unix.lstat dir with
             | stats ->
               let* () = check_dir_stats stats in
               step rest
             | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error))
          | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
            (match Unix.lstat dir with
             | stats ->
               let* () = check_dir_stats stats in
               step rest
             | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error))
          | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error))
       | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error))
  in
  let* () = step chain in
  match Fs_compat.inspect_owned_directory_chain ~ownership_root target_dir with
  | Error rejection -> Error (Fs_compat.owned_directory_chain_rejection_to_string rejection)
  | Ok Fs_compat.Owned_directory_missing -> Error "the directory disappeared before writing"
  | Ok (Fs_compat.Owned_directory stats) -> check_dir_stats stats
;;

(* Deployments may symlink .masc to a storage volume. Resolve .masc once when
   it is a symlink to an owned, non-group/other-writable directory, then enforce
   strict symlink-free owned-directory checks beneath that physical root so a
   symlink at .masc/auth or local-operator.* is still rejected. *)
let resolve_auth_root ~resolved_base =
  let requested_masc = Common.masc_dir_from_base_path ~base_path:resolved_base in
  match Unix.lstat requested_masc with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    Ok (`Missing (resolved_base, Filename.concat requested_masc Common.auth_dirname))
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | stats ->
    (match stats.Unix.st_kind with
     | Unix.S_DIR ->
       Ok (`Present (resolved_base, Filename.concat requested_masc Common.auth_dirname))
     | Unix.S_LNK ->
       (match Unix.realpath requested_masc with
        | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
        | resolved_masc ->
          (match Unix.stat resolved_masc with
           | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
           | target_stats ->
             let* () = check_dir_stats target_stats in
             Ok (`Present (resolved_masc, Filename.concat resolved_masc Common.auth_dirname))))
     | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
       Error (Printf.sprintf "the MASC root %s is not a directory" requested_masc))
;;

let private_dir ~base_path =
  let dir = auth_dir ~base_path in
  let unusable detail = Directory_unusable { dir; detail } in
  let* resolved_base =
    match Unix.realpath base_path with
    | resolved -> Ok resolved
    | exception Unix.Unix_error (error, _, _) -> Error (unusable (Unix.error_message error))
  in
  let* ownership_root, target_dir =
    match resolve_auth_root ~resolved_base with
    | Error detail -> Error (unusable detail)
    | Ok (`Missing (root, target) | `Present (root, target)) -> Ok (root, target)
  in
  let* () =
    Result.map_error unusable (ensure_owned_directory_chain ~ownership_root target_dir)
  in
  Ok target_dir
;;

let write_private_file ~base_path ~filename content =
  let* target_dir = private_dir ~base_path in
  let path = Filename.concat target_dir filename in
  match Fs_compat.save_file_atomic_strict_staged path content with
  | Ok () -> Ok path
  | Error failure ->
    let detail = Fs_compat.atomic_replace_failure_to_string failure in
    (match failure.Fs_compat.stage with
     | Fs_compat.Before_rename -> Error (Not_replaced { path; detail })
     | Fs_compat.After_rename -> Error (Replaced_but_not_durable { path; detail }))
;;

let write_key ~base_path key =
  if not (is_valid_key key)
  then
    Error
      (Not_replaced
         { path = key_path ~base_path
         ; detail = "local operator key must be 64 lowercase hex characters"
         })
  else write_private_file ~base_path ~filename:"local-operator.key" (key ^ "\n")
;;

let write_session ~base_path cookie =
  write_private_file
    ~base_path
    ~filename:"local-operator.session"
    (Authz_browser_session.Cookie.to_value cookie ^ "\n")
;;

let write_pat ~base_path pat =
  write_private_file
    ~base_path
    ~filename:"local-operator.pat"
    (Authz_credential_token.Pat.to_string pat ^ "\n")
;;

let link_page_filename = "local-operator-link.html"

let attribute_text value =
  String.concat
    ""
    (List.map
       (function
         | '&' -> "&amp;"
         | '<' -> "&lt;"
         | '>' -> "&gt;"
         | '"' -> "&quot;"
         | '\'' -> "&#39;"
         | c -> String.make 1 c)
       (List.of_seq (String.to_seq value)))
;;

let write_link_page ~base_path ~url =
  let url = attribute_text url in
  write_private_file
    ~base_path
    ~filename:link_page_filename
    (String.concat
       "\n"
       [ "<!DOCTYPE html>"
       ; "<meta charset=\"utf-8\">"
       ; Printf.sprintf "<meta http-equiv=\"refresh\" content=\"0;url=%s\">" url
       ; "<title>MASC</title>"
       ; Printf.sprintf "<p><a href=\"%s\">MASC 대시보드 열기</a></p>" url
       ; ""
       ])
;;

type verify_error =
  | Key_absent
  | Key_unreadable of string
  | Key_mismatch

let verify_error_to_string = function
  | Key_absent -> "no local operator key is installed"
  | Key_unreadable detail -> "the local operator key cannot be read: " ^ detail
  | Key_mismatch -> "the local operator key does not match"
;;

let read_private_file ~base_path ~filename =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    (match Authz_presence.confirm_absent base_path with
     | Ok () -> Ok None
     | Error detail -> Error detail)
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | resolved_base ->
    (match resolve_auth_root ~resolved_base with
     | Error detail -> Error detail
     | Ok (`Missing _) -> Ok None
     | Ok (`Present (ownership_root, target_dir)) ->
       (match Fs_compat.inspect_owned_directory_chain ~ownership_root target_dir with
        | Error rejection ->
          Error (Fs_compat.owned_directory_chain_rejection_to_string rejection)
        | Ok Fs_compat.Owned_directory_missing -> Ok None
        | Ok (Fs_compat.Owned_directory stats) ->
          (match check_dir_stats stats with
           | Error reason ->
             Error (Printf.sprintf "the auth directory %s cannot be used: %s" target_dir reason)
           | Ok () ->
             let path = Filename.concat target_dir filename in
             (match
                Fs_compat.load_owned_regular_file_with_snapshot
                  ~owner_uid:(process_owner_uid ())
                  ~single_link:true
                  ~ownership_root
                  path
              with
              | Ok None -> Ok None
              | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
              | Ok (Some { Fs_compat.content; snapshot }) ->
                if snapshot.Fs_compat.permissions land group_other_access_bits <> 0
                then
                  Error
                    (Printf.sprintf
                       "the file %s has mode %04o; mode 0600 is required"
                       path
                       snapshot.Fs_compat.permissions)
                else Ok (Some content)))))
;;

let read_key ~base_path =
  match read_private_file ~base_path ~filename:"local-operator.key" with
  | Error detail -> Error (Key_unreadable detail)
  | Ok None -> Error Key_absent
  | Ok (Some raw) ->
    let stored = String.trim raw in
    if not (is_valid_key stored)
    then Error (Key_unreadable "the stored local operator key is malformed")
    else Ok stored
;;

let verify_key ~base_path candidate =
  match read_key ~base_path with
  | Error _ as err -> err
  | Ok stored ->
    if not (is_valid_key candidate)
    then Error Key_mismatch
    else if Eqaf.equal stored candidate
    then Ok ()
    else Error Key_mismatch
;;

let has_key ~base_path =
  match Unix.realpath base_path with
  | exception Unix.Unix_error _ -> false
  | resolved_base ->
    (match resolve_auth_root ~resolved_base with
     | Error _ | Ok (`Missing _) -> false
     | Ok (`Present (ownership_root, target_dir)) ->
       (match Fs_compat.inspect_owned_directory_chain ~ownership_root target_dir with
        | Ok (Fs_compat.Owned_directory stats) ->
          (match check_dir_stats stats with
           | Error _ -> false
           | Ok () ->
             (match Authz_presence.of_path (Filename.concat target_dir "local-operator.key") with
              | Authz_presence.There -> true
              | Authz_presence.Not_there | Authz_presence.Cannot_check _ -> false))
        | Ok Fs_compat.Owned_directory_missing | Error _ -> false))
;;

type session_read_error =
  | Session_absent
  | Session_unreadable of string
  | Session_malformed

let session_read_error_to_string = function
  | Session_absent -> "no local operator session file is installed"
  | Session_unreadable detail -> "the local operator session file cannot be read: " ^ detail
  | Session_malformed -> "the local operator session file does not hold a valid session cookie"
;;

let read_session ~base_path =
  match read_private_file ~base_path ~filename:"local-operator.session" with
  | Error detail -> Error (Session_unreadable detail)
  | Ok None -> Error Session_absent
  | Ok (Some raw) ->
    (match Authz_browser_session.Cookie.of_value (String.trim raw) with
     | Some cookie -> Ok cookie
     | None -> Error Session_malformed)
;;

type pat_read_error =
  | Pat_absent
  | Pat_unreadable of string
  | Pat_malformed

let pat_read_error_to_string = function
  | Pat_absent -> "no local operator PAT file is installed"
  | Pat_unreadable detail -> "the local operator PAT file cannot be read: " ^ detail
  | Pat_malformed -> "the local operator PAT file does not hold a valid personal access token"
;;

let read_pat ~base_path =
  match read_private_file ~base_path ~filename:"local-operator.pat" with
  | Error detail -> Error (Pat_unreadable detail)
  | Ok None -> Error Pat_absent
  | Ok (Some raw) ->
    (match Authz_credential_token.read (String.trim raw) with
     | Authz_credential_token.Pat_token pat -> Ok pat
     | Authz_credential_token.Service_credential_token _
     | Authz_credential_token.Player_credential_token _
     | Authz_credential_token.Pat_malformed
     | Authz_credential_token.Service_credential_malformed
     | Authz_credential_token.Player_credential_malformed
     | Authz_credential_token.No_prefix -> Error Pat_malformed)
;;

let mcp_pat_scope =
  { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
  ; channels =
      Authz_types.Channel_scope.only
        (Authz_types.Channel.Set.singleton Authz_types.Channel.Direct)
  ; allowed_effects =
      Authz_types.Effect_scope.only
        (Authz_types.Effect.Set.of_list
           [ Authz_types.Effect.Read_state
           ; Authz_types.Effect.Invoke_model
           ; Authz_types.Effect.Use_tool
           ; Authz_types.Effect.Manage_own_keeper
           ; Authz_types.Effect.Manage_operator_keeper
           ])
  }
;;

type mcp_client =
  | Env
  | Codex
  | Claude_desktop

let mcp_client_of_string = function
  | "env" -> Some Env
  | "codex" -> Some Codex
  | "claude-desktop" -> Some Claude_desktop
  | _ -> None
;;

let mcp_client_to_string = function
  | Env -> "env"
  | Codex -> "codex"
  | Claude_desktop -> "claude-desktop"
;;

let mcp_pat_name client =
  match Authz_name.of_string ("mcp-config " ^ mcp_client_to_string client) with
  | Ok name -> name
  | Error error ->
    invalid_arg ("Authz_local_operator.mcp_pat_name: " ^ Authz_name.error_to_string error)
;;

let mcp_pat_issue_body ~name ~expires_at_ms =
  let scope_json =
    match Authz_scope_body.to_body mcp_pat_scope with
    | Ok body -> Authz_body.to_yojson body
    | Error error ->
      invalid_arg
        ("Authz_local_operator.mcp_pat_issue_body: " ^ Authz_body.error_to_string error)
  in
  let expiry_json =
    match expires_at_ms with
    | None -> `Null
    | Some at_ms -> `Int at_ms
  in
  Yojson.Safe.to_string
    (`Assoc
        [ "name", `String (Authz_name.to_string name)
        ; "scope", scope_json
        ; "expires_at_ms", expiry_json
        ])
;;

let single_quote_shell value =
  "'" ^ String.concat "'\\''" (String.split_on_char '\'' value) ^ "'"
;;

let render_mcp_client_config ~dashboard_url ~mcp_url ~token_env_var ~token client =
  let raw_token = Authz_credential_token.Pat.to_string token in
  match client with
  | Env ->
    String.concat
      "\n"
      [ Printf.sprintf "export %s=%s" token_env_var (single_quote_shell raw_token)
      ; Printf.sprintf "export MASC_DASHBOARD_URL=%s" (single_quote_shell dashboard_url)
      ]
  | Codex ->
    Printf.sprintf
      {|# Add to your Codex / bearer-env MCP client config (TOML):
[mcp_servers.masc]
url = %s
bearer_token_env_var = %s
http_headers = { "Accept" = "application/json, text/event-stream" }

# Then export the token in the shell that launches the client:
export %s=%s|}
      (Yojson.Safe.to_string (`String mcp_url))
      (Yojson.Safe.to_string (`String token_env_var))
      token_env_var
      (single_quote_shell raw_token)
  | Claude_desktop ->
    let json =
      `Assoc
        [ ( "mcpServers"
          , `Assoc
              [ ( "masc"
                , `Assoc
                    [ "command", `String "npx"
                    ; ( "args"
                      , `List
                          [ `String "-y"
                          ; `String "mcp-remote"
                          ; `String mcp_url
                          ; `String "--header"
                          ; `String (Printf.sprintf "Authorization: Bearer ${%s}" token_env_var)
                          ] )
                    ; "env", `Assoc [ token_env_var, `String raw_token ]
                    ] )
              ] )
        ]
    in
    "# Add to claude_desktop_config.json (bridges over mcp-remote):\n"
    ^ Yojson.Safe.pretty_to_string json
;;

let initial_plan_file = "local-operator.initial-setup"

let read_initial_setup ~base_path =
  match read_private_file ~base_path ~filename:initial_plan_file with
  | Ok (Some "complete\n") -> Ok None
  | Ok (Some _ | None) as result -> result
  | Error _ as error -> error
;;

let write_initial_setup ~base_path raw =
  Result.map (fun _ -> ()) (write_private_file ~base_path ~filename:initial_plan_file raw)
;;

let finish_initial_setup ~base_path = write_initial_setup ~base_path "complete\n"

let with_initial_setup_lock ~base_path f =
  let* dir = Result.map_error write_error_to_string (private_dir ~base_path) in
  let lock_path = Filename.concat dir "local-operator.initial-setup.lock" in
  match File_lock_eio.with_durable_lock ~lock_path f with
  | Ok result -> Ok result
  | Error _ -> Error "could not lock initial operator setup"
;;
