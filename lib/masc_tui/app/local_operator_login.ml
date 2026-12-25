open Masc_tui_net

let local_operator_session_filename = "local-operator.session"
let local_operator_key_filename = "local-operator.key"
let local_operator_pat_filename = "local-operator.pat"

let local_operator_session_path ~base_path =
  Filename.concat
    (Common.auth_dir_from_base_path ~base_path)
    local_operator_session_filename

let local_operator_key_path ~base_path =
  Filename.concat
    (Common.auth_dir_from_base_path ~base_path)
    local_operator_key_filename

let local_operator_pat_path ~base_path =
  Filename.concat
    (Common.auth_dir_from_base_path ~base_path)
    local_operator_pat_filename

let local_login_path = "/api/v1/auth/local-login"

let nonblank_trimmed s =
  let t = String.trim s in
  if String.equal t "" then None else Some t

let first_nonblank_line content =
  let rec scan = function
    | [] -> None
    | line :: rest -> (
        match nonblank_trimmed line with
        | Some _ as hit -> hit
        | None -> scan rest)
  in
  scan (String.split_on_char '\n' content)

let absolutize_base_path base_path =
  if Filename.is_relative base_path then
    match Sys.getcwd () with
    | cwd ->
        if String.equal base_path Filename.current_dir_name then cwd
        else Filename.concat cwd base_path
    | exception Sys_error _ -> base_path
  else base_path

let read_local_auth_file ~base_path ~filename =
  let abs_base = absolutize_base_path base_path in
  let ownership_root = Common.auth_dir_from_base_path ~base_path:abs_base in
  let path = Filename.concat ownership_root filename in
  match
    Fs_compat.load_owned_regular_file_with_snapshot
      ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root path
  with
  | Ok (Some contents) -> first_nonblank_line contents.content
  | Ok None | Error _ -> None

let dialed_host (cli : Cli_args.config) =
  Host_address.(dialed_host (url_host_of_string cli.host))

let allow_local_credential_discovery (cli : Cli_args.config) =
  Host_address.url_host_is_loopback (dialed_host cli)
  && ((not cli.url_explicit) || cli.base_path_explicit)

type credential_source =
  | Credential_explicit of Http_client.credential
  | Credential_discovered_local of Http_client.credential

let credential_value = function
  | Credential_explicit credential | Credential_discovered_local credential ->
      credential

let credential_of_bearer_opt tok =
  match Option.bind tok nonblank_trimmed with
  | Some s -> Http_client.Bearer_token s
  | None -> Http_client.No_credential

let load_disk_local_credential ~base_path =
  match
    Option.bind
      (read_local_auth_file ~base_path
         ~filename:local_operator_session_filename)
      Http_client.session_cookie_of_raw_value
  with
  | Some cred -> cred
  | None -> (
      match
        read_local_auth_file ~base_path ~filename:local_operator_pat_filename
      with
      | Some pat -> Http_client.Bearer_token pat
      | None -> Http_client.No_credential)

let load_local_credential ?(getenv = Sys.getenv_opt) ~base_path () =
  match Option.bind (getenv "MASC_TOKEN") nonblank_trimmed with
  | Some env_tok -> Http_client.Bearer_token env_tok
  | None -> load_disk_local_credential ~base_path

let resolve_startup_credential ?(getenv = Sys.getenv_opt) ?credential
    ?bearer_token (cli : Cli_args.config) =
  match credential with
  | Some cred -> Credential_explicit cred
  | None -> (
      match bearer_token with
      | Some tok_opt -> Credential_explicit (credential_of_bearer_opt tok_opt)
      | None -> (
          match Option.bind cli.token nonblank_trimmed with
          | Some cli_tok -> Credential_explicit (Http_client.Bearer_token cli_tok)
          | None -> (
              match Option.bind (getenv "MASC_TOKEN") nonblank_trimmed with
              | Some env_tok ->
                  Credential_explicit (Http_client.Bearer_token env_tok)
              | None ->
                  Credential_discovered_local
                    (if allow_local_credential_discovery cli then
                       load_disk_local_credential ~base_path:cli.base_path
                     else Http_client.No_credential))))

let endpoint_of_cli ?(getenv = Sys.getenv_opt) ?credential ?bearer_token
    (cli : Cli_args.config) =
  let cred =
    credential_value
      (resolve_startup_credential ~getenv ?credential ?bearer_token cli)
  in
  Http_client.make_endpoint ~scheme:cli.scheme ~host:(dialed_host cli) ~port:cli.port
    ~credential:cred ()

let persist_local_operator_session ~base_path raw_cookie =
  Eio_unix.run_in_systhread (fun () ->
      let abs_base = absolutize_base_path base_path in
      let auth_dir = Common.auth_dir_from_base_path ~base_path:abs_base in
      let path = Filename.concat auth_dir local_operator_session_filename in
      match
        Fs_compat.inspect_owned_directory_chain ~ownership_root:auth_dir
          auth_dir
      with
      | Ok (Fs_compat.Owned_directory st)
        when Int.equal st.Unix.st_uid (Unix.geteuid ())
             && Int.equal (st.Unix.st_perm land 0o022) 0 -> (
          match Fs_compat.save_file_atomic_strict path (raw_cookie ^ "\n") with
          | Ok () -> (
              try Unix.chmod path 0o600 with Unix.Unix_error _ -> ())
          | Error _ -> ())
      | Ok (Fs_compat.Owned_directory _ | Fs_compat.Owned_directory_missing)
      | Error _ ->
          ())

let try_local_login_refresh ~io ~clock ?(timeout_sec = 5.0) ~base_path
    (ep : Http_client.endpoint) =
  if not (Host_address.url_host_is_loopback ep.host) then
    Error "local-login is restricted to loopback hosts"
  else
    let key_opt =
      Eio_unix.run_in_systhread (fun () ->
          read_local_auth_file ~base_path ~filename:local_operator_key_filename)
    in
    match key_opt with
    | None -> Error "local-operator.key not found"
    | Some key -> (
        let anon_ep =
          Http_client.with_guard
            (Http_client.with_credential ep Http_client.No_credential)
            Http_client.no_guard
        in
        let body = Yojson.Safe.to_string (`Assoc [ ("key", `String key) ]) in
        let extra_headers = [ ("Origin", Http_client.build_origin anon_ep) ] in
        match
          Http_client.post_response ~io ~clock ~timeout_sec ~extra_headers
            ~content_type:"application/json" ~body anon_ep ~path:local_login_path
        with
        | Error err -> Error (Http_client.http_error_to_string err)
        | Ok resp -> (
            match Http_client.parse_set_session_cookie resp.headers with
            | None -> Error "local-login response missing valid session cookie"
            | Some raw_cookie -> (
                match Http_client.session_cookie_of_raw_value raw_cookie with
                | None -> Error "local-login returned malformed session cookie"
                | Some cred ->
                    persist_local_operator_session ~base_path raw_cookie;
                    Ok cred)))
