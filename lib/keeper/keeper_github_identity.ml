open Result.Syntax

type auth_result =
  { authenticated : bool
  ; login : string option
  ; scopes : string list option
  ; error : string option
  }

type effective_probe_scope =
  [ `Host_process_credential_only
  | `Endpoint_process_only
  ]

type observation =
  { keeper : string
  ; hostname : string
  ; config_dir : string
  ; projected_token_env_names : string list
  ; stored : auth_result
  ; effective : auth_result
  ; effective_probe_scope : effective_probe_scope
  ; checked_at_unix : float
  }

(* The scopes a login may ask for beyond gh's own minimum ([repo], [read:org],
   [gist]). Closed, so a scope reaches [gh] only once someone has named it
   here: each one widens what a Keeper can do with the token. [Workflow] is
   what GitHub asks for before a push that touches [.github/workflows]; a
   workflow runs with the repository's secrets, so it is never on by default. *)
type login_scope =
  | Workflow
  | Write_packages
  | Read_packages
  | Project
  | Write_repo_hook
[@@deriving enumerate]

let login_scope_to_string = function
  | Workflow -> "workflow"
  | Write_packages -> "write:packages"
  | Read_packages -> "read:packages"
  | Project -> "project"
  | Write_repo_hook -> "write:repo_hook"
;;

let login_scope_of_string s = List.find_opt (fun v -> String.equal (login_scope_to_string v) s) all_of_login_scope
;;

let all_login_scopes =
  [ Workflow; Write_packages; Read_packages; Project; Write_repo_hook ]

(* The login request carries its scopes as [?scopes=workflow,...], beside the
   [hostname] it already takes as a query parameter. An empty or absent value
   is no extra scope; a name this module does not offer is refused rather than
   dropped, so a surface that asked for a scope never gets a token without it
   and a note saying nothing. *)
let login_scopes_of_query = function
  | None -> Ok []
  | Some raw ->
    let names =
      String.split_on_char ',' raw
      |> List.map String.trim
      |> List.filter (fun name -> not (String.equal name ""))
    in
    List.fold_left
      (fun acc name ->
        match acc, login_scope_of_string name with
        | Error _, _ -> acc
        | Ok scopes, Some scope -> Ok (scope :: scopes)
        | Ok _, None ->
          Error
            (Printf.sprintf
               "unknown GitHub login scope %S; offered: %s"
               name
               (String.concat ", " (List.map login_scope_to_string all_login_scopes))))
      (Ok [])
      names
    |> Result.map List.rev
;;

type login_lane =
  { run_login :
      scopes:login_scope list
      -> on_stdout_chunk:(string -> unit)
      -> on_stderr_chunk:(string -> unit)
      -> Unix.process_status * string * string
  ; run_login_with_token :
      token:string
      -> Unix.process_status * string * string
  ; secure_after_login : unit -> (unit, string) result
  ; observe_after_login : unit -> (observation, string) result
  }

let config_dir_name = "github-cli"
let default_hostname = "github.com"

let config_dir ~config ~keeper_name =
  Filename.concat
    (Filename.concat (Workspace.keepers_runtime_dir config) keeper_name)
    config_dir_name
;;

(* Base-path form of [config_dir] for callers that hold only [base_path] (the
   chat store's redaction snapshot). [hosts.yml] is read where the login
   wrote it through [config_dir]. *)
let config_dir_of_base_path ~base_path ~keeper_name =
  Filename.concat
    (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
    config_dir_name
;;

let secret_files_of_base_path ~base_path ~keeper_name =
  [ Filename.concat (config_dir_of_base_path ~base_path ~keeper_name) "hosts.yml" ]
;;

let container_config_dir ~container_masc_dir ~keeper_name =
  Filename.concat
    (Filename.concat
       (Filename.concat container_masc_dir Common.keepers_runtime_dirname)
       keeper_name)
    config_dir_name
;;

let lstat_opt path =
  try Ok (Some (Unix.lstat path)) with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf
         "cannot inspect GitHub CLI path %s: %s(%s): %s"
         path
         operation
         target
         (Unix.error_message error))
;;

let require_directory path =
  match lstat_opt path with
  | Error _ as error -> error
  | Ok None -> Error (Printf.sprintf "required GitHub CLI parent is missing: %s" path)
  | Ok (Some stats) when stats.Unix.st_kind = Unix.S_DIR -> Ok ()
  | Ok (Some stats) ->
    Error
      (Printf.sprintf
         "GitHub CLI path must be a directory, not a %s: %s"
         (Resource_requirement.kind_name stats.Unix.st_kind)
         path)
;;

let ensure_child_directory ~parent ~name ~private_mode =
  match require_directory parent with
  | Error _ as error -> error
  | Ok () ->
    let path = Filename.concat parent name in
    (match lstat_opt path with
     | Error _ as error -> error
     | Ok None ->
       (try Unix.mkdir path 0o700 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ()
        | Unix.Unix_error (error, operation, target) ->
          raise (Unix.Unix_error (error, operation, target)));
       (match require_directory path with
        | Error _ as error -> error
        | Ok () ->
          if private_mode then Unix.chmod path 0o700;
          Ok path)
     | Ok (Some stats) when stats.Unix.st_kind = Unix.S_DIR ->
       if private_mode then Unix.chmod path 0o700;
       Ok path
     | Ok (Some stats) ->
       Error
         (Printf.sprintf
            "GitHub CLI path must be a directory, not a %s: %s"
            (Resource_requirement.kind_name stats.Unix.st_kind)
            path))
;;

let config_files = [ "hosts.yml"; "config.yml" ]

let inspect_config_files_in ~on_regular config_path =
  let rec inspect = function
    | [] -> Ok ()
    | filename :: rest ->
      let path = Filename.concat config_path filename in
      (match lstat_opt path with
     | Error _ as error -> error
     | Ok None -> inspect rest
     | Ok (Some stats) when stats.Unix.st_kind = Unix.S_REG ->
         (match on_regular path stats with
          | Error _ as error -> error
          | Ok () -> inspect rest)
       | Ok (Some stats) ->
         Error
           (Printf.sprintf
              "GitHub CLI credential must be a regular file, not a %s: %s"
              (Resource_requirement.kind_name stats.Unix.st_kind)
              path))
  in
  inspect config_files
;;

let secure_config_files_in config_path =
  inspect_config_files_in
    ~on_regular:(fun path _stats ->
      Unix.chmod path 0o600;
      Ok ())
    config_path
;;

let validate_config_files_in config_path =
  let expected_uid = Unix.getuid () in
  let validate_regular path stats =
    let mode = stats.Unix.st_perm land 0o777 in
    if stats.Unix.st_uid <> expected_uid
    then
      Error
        (Printf.sprintf
           "GitHub CLI credential owner is unsafe: expected uid=%d actual uid=%d path=%s"
           expected_uid
           stats.Unix.st_uid
           path)
    else if mode <> 0o600
    then
      Error
        (Printf.sprintf
           "GitHub CLI credential mode is unsafe: expected 0600 actual %04o path=%s"
           mode
           path)
    else Ok ()
  in
  inspect_config_files_in ~on_regular:validate_regular config_path
;;

let validate_existing_config_dir path =
  let expected_uid = Unix.getuid () in
  match lstat_opt path with
  | Error _ as error -> error
  | Ok None -> Error (Printf.sprintf "GitHub CLI config directory disappeared: %s" path)
  | Ok (Some stats) when stats.Unix.st_kind <> Unix.S_DIR ->
    Error
      (Printf.sprintf
         "GitHub CLI path must be a directory, not a %s: %s"
         (Resource_requirement.kind_name stats.Unix.st_kind)
         path)
  | Ok (Some stats) ->
    let mode = stats.Unix.st_perm land 0o777 in
    if stats.Unix.st_uid <> expected_uid
    then
      Error
        (Printf.sprintf
           "GitHub CLI config directory owner is unsafe: expected uid=%d actual uid=%d path=%s"
           expected_uid
           stats.Unix.st_uid
           path)
    else if mode <> 0o700
    then
      Error
        (Printf.sprintf
           "GitHub CLI config directory mode is unsafe: expected 0700 actual %04o path=%s"
           mode
           path)
    else validate_config_files_in path
;;

let ensure_config_dir ~config ~keeper_name =
  if not (Result.is_ok (Keeper_id.Keeper_name.of_string keeper_name))
  then Error (Printf.sprintf "invalid keeper name: %s" keeper_name)
  else begin
    let keepers_root = Workspace.keepers_runtime_dir config in
    try
      match require_directory keepers_root with
      | Error _ as error -> error
      | Ok () ->
        (match
           ensure_child_directory
             ~parent:keepers_root
             ~name:keeper_name
             ~private_mode:false
         with
         | Error _ as error -> error
         | Ok keeper_root ->
           (match
              ensure_child_directory
                ~parent:keeper_root
                ~name:"github-cli"
                ~private_mode:true
            with
            | Error _ as error -> error
            | Ok path ->
              (match secure_config_files_in path with
               | Error _ as error -> error
               | Ok () -> Ok path)))
    with
    | Unix.Unix_error (error, operation, target) ->
      Error
        (Printf.sprintf
           "cannot prepare GitHub CLI directory under %s: %s(%s): %s"
           keepers_root
           operation
           target
           (Unix.error_message error))
  end
;;

let env_key entry =
  match String.index_opt entry '=' with
  | None -> entry
  | Some index -> String.sub entry 0 index
;;

let remove_env_keys keys env =
  Array.to_list env
  |> List.filter (fun entry -> not (List.mem (env_key entry) keys))
  |> Array.of_list
;;

let overlay_config_env ~config_dir env =
  Array.append
    [| "GH_CONFIG_DIR=" ^ config_dir |]
    (remove_env_keys [ "GH_CONFIG_DIR" ] env)
;;

let projected_token_env_names env =
  List.filter
    (fun name -> Array.exists (fun entry -> String.equal (env_key entry) name) env)
    Exec_ssh_protocol.github_token_env_names
;;

type tool_identity_state =
  | Unconfigured
  | Configured of string

type captured_identity_kind =
  | Captured_unconfigured
  | Captured_configured of { source_dir : string option }

type captured_tool_identity =
  { kind : captured_identity_kind
  ; files : (string * string) list
  ; payload : Fs_compat.directory_payload
  ; revision : string
  }

type docker_tool_projection =
  { args : string list
  ; environment : (string * string) list
  ; identity_state : tool_identity_state
  ; host_snapshot_dir : string
  ; revision : string
  ; cleanup : unit -> unit
  }

let unconfigured_tool_identity_revision =
  Agent_core_sha256.hex "masc.github-tool-identity.unconfigured.v1"
;;

let yaml_scalar_has_value value =
  let value = String.trim value in
  not
    (String.equal value ""
     || String.equal value "''"
     || String.equal value "\"\""
     || String.equal value "null"
     || String.equal value "~")
;;

(* One host gh is logged in to, and the token gh sends there. *)
type host_login =
  { host : string
  ; token : string
  }

(* One line of hosts.yml that says something. *)
type hosts_yml_entry =
  { column : int
  ; key : string
  ; value : string
  }

(* gh puts quotes around a scalar only where the bare word would not read as
   text, as a token made of digits. *)
let unquoted scalar =
  match String.split_on_char '"' scalar, String.split_on_char '\'' scalar with
  | [ ""; text; "" ], _ | _, [ ""; text; "" ] -> text
  | _ -> scalar
;;

let hosts_yml_entry line =
  if String.contains line '\t'
  then Error "GitHub CLI hosts.yml must not contain tab indentation"
  else (
    let indentation, text = String.cut_first_while (Char.equal ' ') line in
    match String.split_first ~sep:":" text with
    | None -> Error "GitHub CLI hosts.yml contains a non-mapping entry"
    | Some (key, value) ->
      (match String.trim key with
       | "" -> Error "GitHub CLI hosts.yml contains an empty mapping key"
       | key ->
         Ok
           { column = String.length indentation
           ; key = unquoted key
           ; value = String.trim value
           }))
;;

(* The keys of a mapping stand in the column of its first line. A line further
   in belongs to the key above it. *)
let own_scalar name = function
  | [] -> None
  | { column = own_column; _ } :: _ as entries ->
    List.find_map
      (fun { column; key; value } ->
         if Int.equal column own_column
            && String.equal key name
            && yaml_scalar_has_value value
         then Some (unquoted value)
         else None)
      entries
;;

let entries_under name = function
  | [] -> []
  | { column = own_column; _ } :: _ as entries ->
    let further_in { column; _ } = column > own_column in
    (match
       List.drop_while
         (fun entry -> further_in entry || not (String.equal entry.key name))
         entries
     with
     | [] -> []
     | _ :: rest -> List.take_while further_in rest)
;;

let token_in_use host_entries =
  match own_scalar "oauth_token" host_entries with
  | Some _ as token -> token
  | None ->
    Option.bind (own_scalar "user" host_entries) (fun user ->
      entries_under "users" host_entries |> entries_under user |> own_scalar "oauth_token")
;;

(* git reads the name back from between quotes, in the gitconfig written from
   these logins. *)
let is_host_name name =
  not
    (String.equal name ""
     || String.exists (function ' ' | '"' | '\\' -> true | _ -> false) name)
;;

let rec logins_of_entries = function
  | [] -> Ok []
  | { column = 0; key = host; value = "" } :: rest ->
    let below { column; _ } = column > 0 in
    let+ logins = logins_of_entries (List.drop_while below rest) in
    (match token_in_use (List.take_while below rest) with
     | Some token when is_host_name host -> { host; token } :: logins
     | Some _ | None -> logins)
  | { column = 0; _ } :: _ -> Error "GitHub CLI host entry must be a mapping"
  | _ :: _ -> Error "GitHub CLI hosts.yml contains data outside a host mapping"
;;

(* Whether a Keeper is logged in, which token its calls send and which hosts
   its git has a credential helper for are all read from this one list.

   gh keeps every account a host was given under [users], each with its token,
   names the one in use in [user] and copies its token to the host itself. A
   login as another account and [gh auth switch] change the name and the copy
   and leave the accounts listed, so a token found under [users] may be one
   nobody uses any more. gh sends the copy. For a host without one, as in a
   file written by hand, it sends the token listed for the account in [user]
   (measured with gh 2.106.0). When none is listed there, the host is not
   logged in here, whatever the other accounts have. gh may still hold a token
   for that account: in the keyring of this machine, which a sandbox does not
   see, or as one it renews itself ([refreshable_oauth_token]), which masc does
   not read.

   Read as gh reads it: any indentation, quotes, comments, and a space or a
   carriage return at the end of a line. A line that is no such mapping is an
   error and not a guess, and so is one with a tab in it.

   The [yaml] library is not used: its binding (3.2.0) never frees a parser,
   and this file is read for nearly every command a Keeper runs. *)
let logins_of_hosts_yml contents =
  let lines =
    String.split_on_char '\n' contents
    |> List.filter (fun line ->
      let text = String.trim line in
      not (String.equal text "" || String.starts_with ~prefix:"#" text))
    |> List.map (fun line ->
      match String.split_first ~sep:" #" line with
      | Some (text, _comment) -> text
      | None -> line)
  in
  match lines with
  | [ line ] when String.equal (String.trim line) "{}" -> Ok []
  | lines ->
    let* entries =
      List.fold_right
        (fun line entries ->
           let* entry = hosts_yml_entry line in
           let+ entries = entries in
           entry :: entries)
        lines
        (Ok [])
    in
    logins_of_entries entries
;;

let logins_of_hosts_file ~config_dir hosts_path =
  match Fs_compat.load_owned_regular_file ~ownership_root:config_dir hosts_path with
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> Ok []
  | Ok (Some content) -> logins_of_hosts_yml content
;;

(* The token this Keeper's gh CLI already holds for [hostname].

   Read on demand rather than copied anywhere. gh owns hosts.yml and rewrites
   it on every login and logout; a copy kept beside it would answer with a
   credential the Keeper no longer has, and nothing in either file would say
   which one was current. Absence is an error naming the fix rather than an
   empty token, because a caller that got "" would send it and read GitHub's
   401 as the provider being down. *)
let stored_token ~config ~keeper_name ~hostname =
  let config_dir = config_dir ~config ~keeper_name in
  let hosts_path = Filename.concat config_dir "hosts.yml" in
  (* Not [gh auth login]: typed as it stands, it logs in the person who types
     it and leaves the Keeper as it was. *)
  let not_logged_in state =
    Error
      (Printf.sprintf
         "keeper %S has %s; log it in with 'masc keeper-github login --keeper %s --hostname %s' or on its dashboard page under Services"
         keeper_name
         state
         keeper_name
         hostname)
  in
  match Fs_compat.load_owned_regular_file ~ownership_root:config_dir hosts_path with
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> not_logged_in "no GitHub CLI identity"
  | Ok (Some content) ->
    let* logins = logins_of_hosts_yml content in
    (match List.find_opt (fun { host; _ } -> String.equal host hostname) logins with
     | Some { token; _ } -> Ok token
     | None -> not_logged_in ("a GitHub CLI identity but none for " ^ hostname))
;;

let inspect_optional_directory path =
  match lstat_opt path with
  | Error _ as error -> error
  | Ok None -> Ok false
  | Ok (Some stats) when stats.Unix.st_kind = Unix.S_DIR -> Ok true
  | Ok (Some stats) ->
    Error
      (Printf.sprintf
         "GitHub CLI path must be a directory, not a %s: %s"
         (Resource_requirement.kind_name stats.Unix.st_kind)
         path)
;;

(* The config directory with the logins its hosts.yml holds, or [None] when it
   holds none. *)
let existing_logins ~config ~keeper_name =
  if not (Result.is_ok (Keeper_id.Keeper_name.of_string keeper_name))
  then Error (Printf.sprintf "invalid keeper name: %s" keeper_name)
  else begin
    let keepers_root = Workspace.keepers_runtime_dir config in
    let keeper_root = Filename.concat keepers_root keeper_name in
    let keeper_config_dir = Filename.concat keeper_root "github-cli" in
    match inspect_optional_directory keepers_root with
    | Error _ as error -> error
    | Ok false -> Ok None
    | Ok true ->
      (match inspect_optional_directory keeper_root with
       | Error _ as error -> error
       | Ok false -> Ok None
       | Ok true ->
         (match inspect_optional_directory keeper_config_dir with
          | Error _ as error -> error
          | Ok false -> Ok None
          | Ok true ->
            (match validate_existing_config_dir keeper_config_dir with
             | Error _ as error -> error
             | Ok () ->
               let hosts_path = Filename.concat keeper_config_dir "hosts.yml" in
               (match lstat_opt hosts_path with
                | Error _ as error -> error
                | Ok None -> Ok None
                | Ok (Some stats) when stats.Unix.st_kind = Unix.S_REG ->
                  let+ logins =
                    logins_of_hosts_file ~config_dir:keeper_config_dir hosts_path
                  in
                  (match logins with
                   | [] -> None
                   | _ :: _ -> Some (keeper_config_dir, logins))
                | Ok (Some stats) ->
                  Error
                    (Printf.sprintf
                       "GitHub CLI credential must be a regular file, not a %s: %s"
                       (Resource_requirement.kind_name stats.Unix.st_kind)
                       hosts_path)))))
  end
;;

let existing_config_dir ~config ~keeper_name =
  let+ existing = existing_logins ~config ~keeper_name in
  Option.map fst existing
;;

let load_optional_config_file config_dir filename =
  let path = Filename.concat config_dir filename in
  match Fs_compat.load_owned_regular_file ~ownership_root:config_dir path with
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok content -> Ok content
;;

let configured_revision_of_contents ~hosts ~config =
  let material = Yojson.Safe.to_string
      (`Assoc
        [ "schema", `String "masc.github-tool-identity-revision.v1"
        ; "hosts.yml", `String hosts
        ; "config.yml", (match config with None -> `Null | Some value -> `String value)
        ]) in
  Agent_core_sha256.hex material
;;

let configured_tool_identity_revision config_dir =
  match load_optional_config_file config_dir "hosts.yml" with
  | Error _ as error -> error
  | Ok None -> Error "configured GitHub CLI identity has no hosts.yml"
  | Ok (Some hosts) ->
    (match load_optional_config_file config_dir "config.yml" with
     | Error _ as error -> error
     | Ok config ->
       Ok (configured_revision_of_contents ~hosts ~config))
;;

let current_tool_identity_revision ~config ~keeper_name =
  match existing_config_dir ~config ~keeper_name with
  | Error _ as error -> error
  | Ok None -> Ok unconfigured_tool_identity_revision
  | Ok (Some config_dir) -> configured_tool_identity_revision config_dir
;;

let snapshot_cleanup snapshot =
  let descriptor = Unix.openfile snapshot [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
  let created =
    match Unix.fstat descriptor with
    | created -> created
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      (try Unix.close descriptor with Unix.Unix_error _ -> ());
      Printexc.raise_with_backtrace exn backtrace
  in
  let claimed = Atomic.make false in
  let release () =
    if Atomic.compare_and_set claimed false true
    then
      Fun.protect
        ~finally:(fun () -> Unix.close descriptor)
        (fun () ->
           match lstat_opt snapshot with
           | Ok None -> ()
           | Ok (Some current)
             when current.Unix.st_kind = Unix.S_DIR
                  && current.Unix.st_dev = created.Unix.st_dev
                  && current.Unix.st_ino = created.Unix.st_ino ->
             (* Change permissions through the descriptor captured before the
                child ran. A pathname chmod could follow a replacement
                symlink between validation and cleanup. *)
             Unix.fchmod descriptor 0o700;
             Fs_compat.remove_tree snapshot
           | Ok (Some _) | Error _ ->
             (* The non-following tree remover unlinks a replacement entry
                directly and never traverses a replacement symlink. *)
             Fs_compat.remove_tree snapshot)
  in
  fun () ->
    match Fs_compat.execution_context () with
    | Fs_compat.Non_eio -> release ()
    | Fs_compat.Eio_fiber -> Eio.Cancel.protect release
;;

let git_credential_config_file_name = "gitconfig"
let git_config_global_env_name = "GIT_CONFIG_GLOBAL"

let is_config_file ~keeper_dir ~path =
  String.equal (Filename.dirname path) (Filename.concat keeper_dir config_dir_name)
  && List.mem (Filename.basename path) (git_credential_config_file_name :: config_files)
;;

let git_credential_config_path ~config_dir =
  Filename.concat config_dir git_credential_config_file_name
;;

let git_credential_config_env ~config_dir =
  [ git_config_global_env_name, git_credential_config_path ~config_dir ]
;;

let git_credential_config_contents logins =
  let hosts = List.map (fun { host; _ } -> host) logins in
  let hosts =
    if List.exists (String.equal default_hostname) hosts
       && not (List.exists (String.equal "gist.github.com") hosts)
    then hosts @ [ "gist.github.com" ] else hosts in
  String.concat "" (List.map (fun host ->
    Printf.sprintf
      "[credential \"https://%s\"]\n\thelper = \n\thelper = !gh auth git-credential\n"
      host) hosts)
;;

let make_captured_identity ~kind ~files ~revision =
  let payload_files = List.map (fun (leaf, content) ->
    Fs_compat.{ leaf; content; permissions = 0o400 }) files in
  match Fs_compat.directory_payload payload_files with
  | Error error -> Error (Fs_compat.directory_payload_error_to_string error)
  | Ok payload -> Ok { kind; files; payload; revision }
;;

let capture_identity_contents ~hosts ~config =
  let unconfigured () = make_captured_identity ~kind:Captured_unconfigured
    ~files:[] ~revision:unconfigured_tool_identity_revision in
  match hosts with
  | None ->
    (match config with
     | None -> unconfigured ()
     | Some _ -> Error "GitHub identity config.yml has no hosts.yml")
  | Some hosts ->
    let* logins = logins_of_hosts_yml hosts in
    (match logins with
     | [] -> unconfigured ()
     | _ :: _ ->
       let files = [ "hosts.yml", hosts ]
         @ (match config with None -> [] | Some content -> [ "config.yml", content ])
         @ [ "gitconfig", git_credential_config_contents logins ] in
       make_captured_identity ~kind:(Captured_configured { source_dir = None }) ~files
         ~revision:(configured_revision_of_contents ~hosts ~config))
;;

let capture_tool_identity ~config ~keeper_name =
  let open Result.Syntax in
  let* source = existing_config_dir ~config ~keeper_name in
  match source with
  | None -> capture_identity_contents ~hosts:None ~config:None
  | Some source_dir ->
    let* hosts = load_optional_config_file source_dir "hosts.yml" in
    let* config = load_optional_config_file source_dir "config.yml" in
    (match hosts with
     | None -> Error "configured GitHub CLI identity has no hosts.yml"
     | Some _ ->
       let* captured = capture_identity_contents ~hosts ~config in
       match captured.kind with
       | Captured_unconfigured -> Ok captured
       | Captured_configured _ ->
         Ok { captured with kind = Captured_configured { source_dir = Some source_dir } })
;;

let captured_tool_identity_of_files files =
  let open Result.Syntax in
  let rec validate_names seen = function
    | [] -> Ok ()
    | (name, _) :: rest ->
      if List.mem name seen then Error "GitHub identity snapshot has duplicate files"
      else match name with
        | "hosts.yml" | "config.yml" | "gitconfig" -> validate_names (name :: seen) rest
        | _ -> Error "GitHub identity snapshot has an unknown file" in
  let* () = validate_names [] files in
  let* captured = capture_identity_contents
    ~hosts:(List.assoc_opt "hosts.yml" files) ~config:(List.assoc_opt "config.yml" files) in
  let compare_file_pair (name_a, body_a) (name_b, body_b) =
    let cmp = String.compare name_a name_b in
    if cmp <> 0 then cmp else String.compare body_a body_b
  in
  let equal_file_pair (name_a, body_a) (name_b, body_b) =
    String.equal name_a name_b && String.equal body_a body_b
  in
  if not (List.equal equal_file_pair
            (List.sort compare_file_pair files)
            (List.sort compare_file_pair captured.files))
  then Error "GitHub identity snapshot differs from its canonical captured files"
  else Ok captured
;;

let captured_revision (captured : captured_tool_identity) = captured.revision
let captured_payload (captured : captured_tool_identity) = captured.payload

let captured_git_credential_env (captured : captured_tool_identity) ~config_dir =
  match captured.kind with
  | Captured_unconfigured -> []
  | Captured_configured _ -> git_credential_config_env ~config_dir
;;

let captured_environment (captured : captured_tool_identity) ~keeper_name ~container_config_dir =
  Exec_ssh_protocol.keeper_git_author_env ~keeper_name
  @ [ "GH_CONFIG_DIR", container_config_dir ]
  @ captured_git_credential_env captured ~config_dir:container_config_dir
;;

let local_snapshot_of_capture (captured : captured_tool_identity) =
  let purpose = match captured.kind with
    | Captured_unconfigured -> "gh-tool-empty"
    | Captured_configured _ -> "gh-tool" in
  let snapshot = Runtime_process_folder.create ~purpose in
  let cleanup = snapshot_cleanup snapshot in
  let rec write = function
    | [] -> Unix.chmod snapshot 0o500; Ok (snapshot, cleanup)
    | (leaf, content) :: rest ->
      let target = Filename.concat snapshot leaf in
      match Fs_compat.save_file_atomic target content with
      | Error _ as error -> error
      | Ok () -> Unix.chmod target 0o400; write rest in
  let cleanup_then_raise exn backtrace =
    (try cleanup () with cleanup_exn ->
       Format.eprintf "GitHub identity snapshot cleanup also failed: %s@."
         (Printexc.to_string cleanup_exn));
    Printexc.raise_with_backtrace exn backtrace in
  match write captured.files with
  | Ok _ as result -> result
  | Error error ->
    (match cleanup () with
     | () -> Error error
     | exception (Eio.Cancel.Cancelled _ as exn) ->
       Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
     | exception cleanup_exn ->
       Error (error ^ "; snapshot cleanup also failed: " ^ Printexc.to_string cleanup_exn))
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    cleanup_then_raise exn (Printexc.get_raw_backtrace ())
  | exception exn -> cleanup_then_raise exn (Printexc.get_raw_backtrace ())
;;

let microvm_git_credential_env ~config ~keeper_name ~container_config_dir =
  match existing_config_dir ~config ~keeper_name with
  | Error _ | Ok None -> []
  | Ok (Some _) -> git_credential_config_env ~config_dir:container_config_dir
;;

let git_credential_config_mode = 0o400

type git_credential_config_state =
  | Git_credential_config_current
  | Git_credential_config_stale

(* Current means: [content], mode 0400, this process's uid, one link — the
   state a write leaves. The file is derived and carries no authority, and
   before the skip every call replaced it, so a leaf that cannot be shown
   current is replaced as before. A replacement that cannot repair the leaf
   (a directory there) returns its own error. A refused directory boundary
   is an error, as it is for hosts.yml: writing would trust a directory the
   owned read just rejected. *)
let inspect_git_credential_config ~snapshot ~target ~content =
  match
    Fs_compat.load_owned_regular_file_with_snapshot
      ~single_link:true
      ~ownership_root:snapshot
      target
  with
  | Ok None -> Ok Git_credential_config_stale
  | Ok (Some (existing : Fs_compat.owned_regular_file_contents)) ->
    if String.equal existing.content content
       && Int.equal existing.snapshot.permissions git_credential_config_mode
       && Int.equal existing.snapshot.owner_uid (Unix.getuid ())
    then Ok Git_credential_config_current
    else Ok Git_credential_config_stale
  | Error ({ failure; close_failure = _ } as error) ->
    (match failure with
     (* The rename replaces a symlink, FIFO or socket without following it,
        and fails on a directory. *)
     | Fs_compat.Path_is_not_regular_file _
     (* The file, or the directory above it, changed during the read, as a
        concurrent adoption's replacement does. The reader does not say
        which; this call writes what the hosts.yml it just read derives, as
        every call did before the skip. *)
     | Fs_compat.Filesystem_identity_changed _
     (* The leaf could not be opened, read or closed, or has a second link.
        A fresh file has one link and the intended mode. *)
     | Fs_compat.Owned_file_operation_failed
         { operation =
             ( Fs_compat.Inspect_path
             | Fs_compat.Open_path
             | Fs_compat.Inspect_descriptor
             | Fs_compat.Read_contents
             | Fs_compat.Close_descriptor )
         ; _
         } -> Ok Git_credential_config_stale
     | Fs_compat.Ownership_boundary_rejected _
     | Fs_compat.Owned_file_operation_failed { operation = Fs_compat.Inspect_parent; _ }
     (* Raised only for a read that passes [owner_uid]; this one does not,
        so reaching them means the reader changed and is reported. *)
     | Fs_compat.Owned_path_owner_mismatch _
     | Fs_compat.Owned_path_writable_by_others _ ->
       Error (Fs_compat.owned_regular_file_read_error_to_string error))
;;

(* git never consults gh's hosts.yml on its own: an https push without a
   credential helper prompts for a username, and a sandbox has no terminal
   to answer, so a projected token sits unused ("could not read Username",
   measured on a replayed push with a valid token — task-847). The identity
   snapshot therefore carries the same wiring [gh auth setup-git] writes,
   derived from the hosts this identity actually holds, and only when it
   holds any. The file is derived state, deliberately outside the identity
   revision digest: the digest answers "did the login change", and this file
   is a pure function of it.

   [dir_mode_after] is the directory mode restored after the write: a locked
   0500 for turn snapshots, 0700 for the stable config directory
   ([validate_existing_config_dir] rejects anything else).

   A file that already is what the write would leave is not replaced, and
   the directory is left as it is. The stable directory is bind-mounted into
   a running container, and every turn adopts that container and calls this
   again. A token rotation rewrites hosts.yml but not its hostnames, so the
   derived content stays the same. Replacing it anyway swapped the inode
   under a git that was reading it through the mount (#31874). *)
let write_git_credential_config ~dir_mode_after ~snapshot logins =
  let content = git_credential_config_contents logins in
  let target = Filename.concat snapshot git_credential_config_file_name in
  match inspect_git_credential_config ~snapshot ~target ~content with
  | Error _ as error -> error
  | Ok Git_credential_config_current -> Ok ()
  | Ok Git_credential_config_stale ->
    Unix.chmod snapshot 0o700;
    let result =
      match Fs_compat.save_file_atomic target content with
      | Error _ as error -> error
      | Ok () ->
        Unix.chmod target git_credential_config_mode;
        Ok ()
    in
    Unix.chmod snapshot dir_mode_after;
    result
;;

(* The commit names are not part of the GitHub login: every container a
   Keeper's commands run in gets them, logged in or not. *)
let git_author_docker_args ~keeper_name =
  Exec_ssh_protocol.keeper_git_author_env ~keeper_name
  |> List.concat_map (fun (name, value) -> [ "--env"; name ^ "=" ^ value ])
;;

(* Keeper-lifetime containers cannot mount a per-turn snapshot: turn cleanup
   deletes the snapshot directory while the container keeps running, and the
   bind mount would read a vanished path. They mount the stable config
   directory itself — read-only, so in-container writes stay impossible, but
   a host login reaches a running container through the mount. The git wiring
   is the same pure function of hosts.yml the snapshot lane writes; the
   stable dir's validator inspects only hosts.yml and config.yml, so the
   added gitconfig does not break it. GIT_CONFIG_GLOBAL always points at
   that file: a missing file reads as an empty config to git, so the env
   stays correct across identity changes without recreating the container.

   An unconfigured keeper (no stable dir yet) gets no identity args at all
   rather than a provisioned empty one: starting a container must not create
   directories, and a gh with no GH_CONFIG_DIR is unconfigured either way.
   The cost is explicit — a container created before the first login stays
   without the mount until the keeper's teardown recreates it. *)
let docker_args_persistent ~config ~keeper_name ~container_masc_dir =
  let author_args = git_author_docker_args ~keeper_name in
  match existing_logins ~config ~keeper_name with
  | Error _ as error -> error
  | Ok None -> Ok author_args
  | Ok (Some (host_dir, logins)) ->
    (match write_git_credential_config ~dir_mode_after:0o700 ~snapshot:host_dir logins with
     | Error _ as error -> error
     | Ok () ->
       let container_dir = container_config_dir ~container_masc_dir ~keeper_name in
       Ok
         (author_args
          @ [ "--env"
            ; "GH_CONFIG_DIR=" ^ container_dir
            ; "-v"
            ; host_dir ^ ":" ^ container_dir ^ ":ro"
            ; "--env"
            ; git_config_global_env_name
              ^ "="
              ^ git_credential_config_path ~config_dir:container_dir
            ]))
;;

(* Refresh of the derived gitconfig for the persistent mount, called when a
   container is adopted: hosts written by logins that happened while no turn
   was watching get their credential wiring without a container restart. *)
let refresh_git_credential_config ~config ~keeper_name =
  let* existing = existing_logins ~config ~keeper_name in
  match existing with
  | None -> Ok false
  | Some (dir, logins) ->
    let+ () = write_git_credential_config ~dir_mode_after:0o700 ~snapshot:dir logins in
    true
;;

let docker_args_for_tool ~config ~keeper_name ~container_masc_dir =
  let open Result.Syntax in
  let* captured = capture_tool_identity ~config ~keeper_name in
  let* identity_state = match captured.kind with
    | Captured_unconfigured -> Ok Unconfigured
    | Captured_configured { source_dir = Some source_dir } -> Ok (Configured source_dir)
    | Captured_configured { source_dir = None } -> Error "captured tool identity has no source directory" in
  let* snapshot, cleanup = local_snapshot_of_capture captured in
  let container_dir = container_config_dir ~container_masc_dir ~keeper_name in
  let author_env = Exec_ssh_protocol.keeper_git_author_env ~keeper_name in
  let environment = captured_environment captured ~keeper_name ~container_config_dir:container_dir in
  let env_args = List.concat_map (fun (key, value) -> [ "--env"; key ^ "=" ^ value ]) in
  let args =
    env_args (author_env @ [ "GH_CONFIG_DIR", container_dir ])
    @ [ "-v"; snapshot ^ ":" ^ container_dir ^ ":ro" ]
    @ env_args (captured_git_credential_env captured ~config_dir:container_dir) in
  Ok { args; environment; identity_state; host_snapshot_dir = snapshot;
       revision = captured.revision; cleanup }
;;

let login_timeout_sec = 600.0

let login_argv ~hostname ~scopes =
  let scope_args =
    match List.filter (fun scope -> List.mem scope scopes) all_login_scopes with
    | [] -> []
    | scopes ->
      [ "--scopes"; String.concat "," (List.map login_scope_to_string scopes) ]
  in
  [ "gh"
  ; "auth"
  ; "login"
  ; "--hostname"
  ; hostname
  ; "--git-protocol"
  ; "https"
  ; "--skip-ssh-key"
  ; "--web"
  ; "--insecure-storage"
  ]
  @ scope_args
;;

let login_with_token_argv ~hostname =
  [ "gh"
  ; "auth"
  ; "login"
  ; "--hostname"
  ; hostname
  ; "--git-protocol"
  ; "https"
  ; "--insecure-storage"
  ; "--with-token"
  ]
;;

(* gh can revoke OAuth tokens and clear HTTPS credentials from configured
   Git helpers during logout. This action owns just the Keeper's gh login.
   An empty helper resets Git's inherited helper list on this invocation. *)
let logout_version_argv = [ "gh"; "--version" ]

let logout_argv ~hostname ~user ~version =
  (* GitHub CLI 2.106.0 introduced revocation and --no-revoke together.
     Only a stable 2.x version before that boundary can safely omit it.
     Never retry a failed logout with weaker arguments. *)
  let digit_part s = s <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) s in
  let malformed = Error "Cannot establish local-only logout support from gh --version" in
  let* flags =
    let line = match String.split_on_char '\n' version with line :: _ -> line | [] -> "" in
    match String.split_on_char ' ' (String.trim line) with
    | "gh" :: "version" :: release :: _ ->
      (match String.split_on_char '.' release with
       | [major; minor; patch] when List.for_all digit_part [major; minor; patch] ->
         (match int_of_string_opt major, int_of_string_opt minor with
          | Some 2, Some n when n < 106 -> Ok []
          | Some n, Some _ when n >= 2 -> Ok ["--no-revoke"]
          | _ -> malformed)
       | _ -> malformed)
    | _ -> malformed
  in
  let* selected =
    match user with
    | None -> Ok []
    | Some login when String.trim login <> "" -> Ok ["--user"; String.trim login]
    | Some _ -> Error "GitHub logout user must not be empty"
  in
  Ok ([ "env"; "GIT_CONFIG_COUNT=1"; "GIT_CONFIG_KEY_0=credential.helper"
      ; "GIT_CONFIG_VALUE_0="; "gh"; "auth"; "logout" ]
      @ flags @ ["--hostname"; hostname] @ selected)
;;

(* Only the GitHub token names: the observer reads nothing else from the
   Keeper's secrets, and the scrubbed host environment never holds them.
   [masc keeper-github status] runs this in the CLI process, which has read
   no 1Password references, so asking for every name would refuse a Keeper
   whose scope names one. *)
let projected_base_env ~base_path ~keeper_name =
  Keeper_secret_projection.env_entries_named
    ~base_path
    ~keeper_name
    ~names:Exec_ssh_protocol.github_token_env_names
  |> Result.map (fun entries ->
    Array.of_list (List.map (fun (name, value) -> name ^ "=" ^ value) entries))
;;

let host_process_env_names =
  [ "PATH"
  ; "HOME"
  ; "TMPDIR"
  ; "LANG"
  ; "LC_ALL"
  ; "LC_CTYPE"
  ; "SSL_CERT_FILE"
  ; "SSL_CERT_DIR"
  ; "HTTP_PROXY"
  ; "HTTPS_PROXY"
  ; "NO_PROXY"
  ; "http_proxy"
  ; "https_proxy"
  ; "no_proxy"
  ]
;;

let entries_for_names names env =
  Array.to_list env
  |> List.filter (fun entry -> List.mem (env_key entry) names)
  |> Array.of_list
;;

let minimal_host_process_env () =
  Unix.environment ()
  |> remove_env_keys ("GH_CONFIG_DIR" :: Exec_ssh_protocol.github_token_env_names)
  |> entries_for_names host_process_env_names
;;

let github_probe_env projected_env =
  Array.append
    (entries_for_names Exec_ssh_protocol.github_token_env_names projected_env)
    (minimal_host_process_env ())
;;

let login_env ~config ~keeper_name =
  match ensure_config_dir ~config ~keeper_name with
  | Error _ as error -> error
  | Ok keeper_config_dir ->
    Ok (overlay_config_env ~config_dir:keeper_config_dir (minimal_host_process_env ()))
;;

let run_capture ~env = function
  | [] -> Unix.WEXITED 127, "", "GitHub CLI argv must not be empty"
  | argv ->
    Process_eio.run_argv_with_status_split
      ~timeout_sec:15.0
      ~env
      argv
;;

(* [--include] puts the response's status line and headers before the body,
   and GitHub names an OAuth token's scopes in [X-OAuth-Scopes]. One request
   answers both who the token is and what it may do. *)
let auth_probe_argv ~hostname =
  [ "gh"; "api"; "--hostname"; hostname; "--include"; "user"; "--jq"; ".login" ]
;;

let scopes_header = "x-oauth-scopes:"

(* The probe's stdout: a status line and headers, a blank line, then the
   login [--jq] selected. The scopes are [None] when the header is absent,
   which is what a fine-grained PAT or an App token answers: they carry
   permissions GitHub does not list here, so no list is invented for them. *)
let split_probe_output stdout =
  let lines =
    String.split_on_char '\n' stdout
    |> List.map (fun line ->
      let n = String.length line in
      if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1) else line)
  in
  match lines with
  | first :: _ when String.starts_with ~prefix:"HTTP/" first ->
    let rec headers acc = function
      | [] -> List.rev acc, []
      | "" :: body -> List.rev acc, body
      | line :: rest -> headers (line :: acc) rest
    in
    let header_lines, body = headers [] lines in
    let scopes =
      List.find_map
        (fun line ->
          let lower = String.lowercase_ascii line in
          if String.starts_with ~prefix:scopes_header lower
          then (
            let value =
              String.sub line (String.length scopes_header)
                (String.length line - String.length scopes_header)
            in
            Some
              (String.split_on_char ',' value
               |> List.map String.trim
               |> List.filter (fun scope -> not (String.equal scope ""))))
          else None)
        header_lines
    in
    String.trim (String.concat "\n" body), scopes
  | _ -> String.trim stdout, None
;;

let auth_result_of_run ~redact (status, stdout, stderr) =
  let login, scopes = split_probe_output stdout in
  match status with
  | Unix.WEXITED 0 when not (String.equal login "") ->
    { authenticated = true; login = Some login; scopes; error = None }
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
    let detail = String.trim (redact stderr) in
    let detail = if String.equal detail "" then Process_exit_text.short status else detail in
    { authenticated = false; login = None; scopes = None; error = Some detail }
;;

let auth_result_of_command ~redact ~env ~hostname =
  auth_result_of_run ~redact (run_capture ~env (auth_probe_argv ~hostname))
;;

let confirms_host_token ~config ~keeper_name ~hostname ~login ~token =
  (* Ask about the captured bearer itself. Reading the active account a
     second time would allow an intervening login to answer for it. Both
     gh token selectors are private to this one declared-host probe. *)
  let env =
    Array.append [| "GH_TOKEN=" ^ token; "GH_ENTERPRISE_TOKEN=" ^ token |]
      (minimal_host_process_env ())
    |> overlay_config_env ~config_dir:(config_dir ~config ~keeper_name)
  in
  match auth_result_of_command ~redact:(fun _ -> "") ~env ~hostname with
  | { authenticated = true; login = Some actual; _ } ->
    String.trim login <> "" && String.equal (String.lowercase_ascii actual) (String.lowercase_ascii login)
  | _ -> false
;;

(* A lane that runs the probe on another machine still reads its outcome by
   this rule; the redaction snapshot is the Keeper's, wherever the process
   ran. *)
let auth_result_of_probe ~base_path ~keeper_name run =
  let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
  auth_result_of_run ~redact:(Keeper_secret_redaction.redact_text redaction) run
;;

let observe ~config ~keeper_name ~hostname =
  let base_path = config.Workspace.base_path in
  let hostname = String.trim hostname in
  if String.equal hostname "" then Error "GitHub hostname must not be empty"
  else
    match projected_base_env ~base_path ~keeper_name with
    | Error _ as error -> error
    | Ok base_env ->
      let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
      let redact = Keeper_secret_redaction.redact_text redaction in
      let token_env_names = projected_token_env_names base_env in
      (match existing_config_dir ~config ~keeper_name with
       | Error _ as error -> error
       | Ok existing ->
         let unconfigured =
           { authenticated = false
           ; login = None
           ; scopes = None
           ; error = Some "Keeper GitHub CLI identity is not configured"
           }
         in
         let host_env = minimal_host_process_env () in
         let effective_host_env = github_probe_env base_env in
         let probe_with_ephemeral_config env =
           let probe_dir = Runtime_process_folder.create ~purpose:"gh-observe" in
           let cleanup () =
             let release () =
               try Fs_compat.remove_tree probe_dir with
               | Sys_error _ | Unix.Unix_error _ -> ()
             in
             match Fs_compat.execution_context () with
             | Fs_compat.Non_eio -> release ()
             | Fs_compat.Eio_fiber -> Eio.Cancel.protect release
           in
           Fun.protect
             ~finally:cleanup
             (fun () ->
                auth_result_of_command
                  ~redact
                  ~env:(overlay_config_env ~config_dir:probe_dir env)
                  ~hostname)
         in
         let stored, effective =
           match existing with
           | Some path ->
             let stored_env = overlay_config_env ~config_dir:path host_env in
             let effective_env = overlay_config_env ~config_dir:path effective_host_env in
             ( auth_result_of_command
                 ~redact
                 ~env:stored_env
                 ~hostname
             , auth_result_of_command ~redact ~env:effective_env ~hostname )
           | None ->
             let effective =
               match token_env_names with
               | [] -> unconfigured
               | _ :: _ -> probe_with_ephemeral_config effective_host_env
             in
             unconfigured, effective
         in
         Ok
           { keeper = keeper_name
           ; hostname
           ; config_dir = config_dir ~config ~keeper_name
           ; projected_token_env_names = token_env_names
           ; stored
           ; effective
           ; effective_probe_scope = `Host_process_credential_only
           ; checked_at_unix = Time_compat.now ()
           })
;;

let auth_result_to_yojson result =
  `Assoc
    [ "authenticated", `Bool result.authenticated
    ; "login", (match result.login with Some value -> `String value | None -> `Null)
    ; ( "scopes"
      , match result.scopes with
        | Some scopes -> `List (List.map (fun scope -> `String scope) scopes)
        | None -> `Null )
    ; "error", (match result.error with Some value -> `String value | None -> `Null)
    ]
;;

let observation_to_yojson (observation : observation) =
  `Assoc
    [ "ok", `Bool true
    ; "keeper", `String observation.keeper
    ; "hostname", `String observation.hostname
    ; "config_dir", `String observation.config_dir
    ; ( "projected_token_env_names"
      , `List (List.map (fun value -> `String value) observation.projected_token_env_names) )
    ; "stored", auth_result_to_yojson observation.stored
    ; "effective", auth_result_to_yojson observation.effective
    ; ( "effective_probe_scope"
      , `String
          (match observation.effective_probe_scope with
           | `Host_process_credential_only -> "host_process_credential_only"
           | `Endpoint_process_only -> "endpoint_process_only") )
    ; "checked_at_unix", `Float observation.checked_at_unix
    ]
;;

let secure_config_files ~config ~keeper_name =
  let root = config_dir ~config ~keeper_name in
  try
    match require_directory root with
    | Error _ as error -> error
    | Ok () ->
      Unix.chmod root 0o700;
      secure_config_files_in root
  with
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf
         "cannot secure GitHub CLI path %s: %s(%s): %s"
         root
         operation
         target
         (Unix.error_message error))
;;

let local_lane ~config ~keeper_name ~hostname =
  match login_env ~config ~keeper_name with
  | Error _ as error -> error
  | Ok env ->
    let lane : login_lane =
      { run_login =
          (fun ~scopes ~on_stdout_chunk ~on_stderr_chunk ->
            Process_eio.run_argv_with_status_split_streaming
              ~timeout_sec:login_timeout_sec
              ~env
              ~on_stdout_chunk
              ~on_stderr_chunk
              (login_argv ~hostname ~scopes))
      ; run_login_with_token =
          (fun ~token ->
            Process_eio.run_argv_with_stdin_and_status_split
              ~timeout_sec:30.0
              ~env
              ~stdin_content:token
              (login_with_token_argv ~hostname))
      ; secure_after_login = (fun () -> secure_config_files ~config ~keeper_name)
      ; observe_after_login = (fun () -> observe ~config ~keeper_name ~hostname)
      }
    in
    Ok lane
;;

(* How often a watched stage looks at whether its response is still open. *)
let response_close_poll_sec = 0.1

(* What a stage run under the response's watch came back with: its own
   result, or the response closing before the stage finished. *)
type 'a watched =
  | Stage_finished of 'a
  | Response_closed

(* How a login stage that got as far as [gh] exiting ends. A login that exited
   0 carries the result of securing the credential it wrote; one that exited
   otherwise carries its stderr. *)
type login_exit =
  | Exited_zero of login_lane * (unit, string) result
  | Exited_failed of Unix.process_status * string

(* [observe] answers a status query successfully even when GitHub refused
   the credential. A write needs positive evidence on both paths. Keep the
   status query diagnostic, and keep probe output out of write failures. *)
let verified_login (lane : login_lane) =
  let authenticated_login (result : auth_result) =
    match result.authenticated, result.login with
    | true, Some login when String.trim login <> "" -> Some (String.lowercase_ascii login)
    | (true | false), (Some _ | None) -> None
  in
  match lane.observe_after_login () with
  | Error _ ->
    Error "GitHub login was written but could not be checked. Inspect keeper-github status."
  | Ok observation ->
    (match authenticated_login observation.stored, authenticated_login observation.effective with
     | None, _ ->
       Error "GitHub did not verify the stored login. Check keeper-github status before retrying."
     | Some _, None ->
       Error "The saved GitHub login works but the effective login failed. Check keeper-github status."
     | Some stored, Some effective when String.equal stored effective -> Ok observation
     | Some _, Some _ ->
       Error "The saved and effective GitHub accounts differ. Check keeper-github status and projected credentials.")
;;

let stream_login ~config ~keeper_name ~scopes ~make_lane ~is_closed ~send_event =
  let base_path = config.Workspace.base_path in
  let send event json =
    if is_closed ()
    then raise (Eio.Cancel.Cancelled (Failure "GitHub login response closed"))
    else
      try send_event event json with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> raise (Eio.Cancel.Cancelled exn)
  in
  match Eio_context.get_clock_opt () with
  | None -> Error "GitHub login streaming requires the server Eio clock"
  | Some clock ->
    let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
    let stdout_redaction = Keeper_secret_redaction.create_stream_state redaction in
    let stderr_redaction = Keeper_secret_redaction.create_stream_state redaction in
    (* gh's output reaches the operator only while the response is open. A
       chunk that comes after it closed is dropped rather than raised: the
       raise would end [run_login] without its exit status, so a login that
       exited 0 in that moment would skip securing. The watch below still
       stops a login whose response closed. *)
    let send_redacted_output stream state chunk =
      let text = Keeper_secret_redaction.redact_stream_chunk state chunk in
      if not (String.equal text "" || is_closed ())
      then send "output" (`Assoc [ "stream", `String stream; "text", `String text ])
    in
    let finish_redacted_output stream state =
      let text = Keeper_secret_redaction.redact_stream_finish state in
      if not (String.equal text "")
      then send "output" (`Assoc [ "stream", `String stream; "text", `String text ])
    in
    (* Decides which login stages an operator's closed
       response stops, on a path that writes and secures a GitHub credential.

       Every stage that reaches the lane's machine only for the operator
       watching this response runs under this watch: closing the response
       cancels whichever of them is running and reaps what it started. On a
       Remote_ssh lane each such stage holds one of the endpoint's sessions,
       and an unwatched one kept that session (and, for the login, a live
       [gh] on the endpoint) until its own timeout after the operator had
       gone (#32910). Securing a login that exited 0 is the one step no
       close may stop, and it runs inside the login stage itself: a close
       that cancels the whole response, as an HTTP/2 stream reset does,
       makes [Eio.Fiber.first] drop the result of a stage that had already
       finished, so securing cannot wait for that result. *)
    let while_response_open stage =
      if is_closed ()
      then Response_closed
      else
        Eio.Fiber.first
          ~combine:(fun first second ->
            match first, second with
            | Stage_finished _, _ -> first
            | Response_closed, second -> second)
          (fun () -> Stage_finished (stage ()))
          (fun () ->
             while not (is_closed ()) do
               Eio.Time.sleep clock response_close_poll_sec
             done;
             Response_closed)
    in
    (* The lane is shaped here rather than by the caller so that a lane which
       has to reach another machine does it after the response headers are
       out. Built before them, a slow or unreachable endpoint left the
       operator's browser with no reply at all for as long as the shaping
       steps took, and a failure to shape one is reported as the same [error]
       event every other failure uses. Shaping, the login and the securing
       after an exit 0 are one watched stage: a response closed while the
       endpoint is still being prepared stops the preparation, and the login
       never starts. *)
    let shape_and_log_in () =
      match make_lane () with
      | Error message -> Error message
      | Ok (lane : login_lane) ->
        let status, _, stderr =
          lane.run_login
            ~scopes
            ~on_stdout_chunk:(send_redacted_output "stdout" stdout_redaction)
            ~on_stderr_chunk:(send_redacted_output "stderr" stderr_redaction)
        in
        (match status with
         | Unix.WEXITED 0 ->
           (* A login that exited 0 has written its
              credential, so securing it is not the operator's to cancel,
              whether by closing the window or by a stream reset that cancels
              the whole response. [Eio.Cancel.protect] keeps every cancel out
              of it, and nothing between [run_login] returning and the
              protection taking hold can suspend, so no cancel lands in
              between. A cancel that lands before [run_login] returns leaves an
              exit status masc never saw, and nothing is secured; both lanes
              made the credential directory 0700 before the login started. *)
           Ok (Exited_zero (lane, Eio.Cancel.protect lane.secure_after_login))
         | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as failed ->
           Ok (Exited_failed (failed, stderr)))
    in
    let report_failure message = send "error" (`Assoc [ "message", `String message ]) in
    (try
       match while_response_open shape_and_log_in with
       | Response_closed -> Ok ()
       | Stage_finished (Error message) ->
         report_failure message;
         Ok ()
       | Stage_finished (Ok (Exited_zero ((lane : login_lane), secured))) ->
         finish_redacted_output "stdout" stdout_redaction;
         finish_redacted_output "stderr" stderr_redaction;
         (match secured with
          | Error message -> report_failure message
          | Ok () ->
            (match while_response_open (fun () -> verified_login lane) with
             | Response_closed -> ()
             | Stage_finished (Ok observation) ->
               send
                 "complete"
                 (`Assoc [ "observation", observation_to_yojson observation ])
             | Stage_finished (Error message) -> report_failure message));
         Ok ()
       | Stage_finished (Ok (Exited_failed (failed, stderr))) ->
         finish_redacted_output "stdout" stdout_redaction;
         finish_redacted_output "stderr" stderr_redaction;
         let detail =
           String.trim (Keeper_secret_redaction.redact_text redaction stderr)
         in
         let detail =
           if String.equal detail "" then Process_exit_text.short failed else detail
         in
         report_failure detail;
         Ok ()
     with
     | Eio.Cancel.Cancelled _ when is_closed () -> Ok ()
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Error (Printexc.to_string exn))
;;

let print_observation_result = function
  | Error message ->
    prerr_endline message;
    false
  | Ok observation ->
    observation_to_yojson observation |> Yojson.Safe.pretty_to_string |> print_endline;
    true
;;

let run_inherited ~timeout_sec ~env = function
  | [] -> Unix.WEXITED 127
  | command :: _ as argv ->
    (try
       let process =
         Unix.create_process_env
           command
           (Array.of_list argv)
           env
           Unix.stdin
           Unix.stdout
           Unix.stderr
       in
       (* NDT-OK: wall-clock deadline bounds the subprocess; on expiry the
          child is SIGKILLed and reaped, so non-determinism stays at the process boundary. *)
       let started_at = Unix.gettimeofday () in
       let deadline = started_at +. timeout_sec in
       let rec wait () =
         try
           match Unix.waitpid [ Unix.WNOHANG ] process with
           | 0, _ ->
             (* NDT-OK: wall-clock deadline; on expiry the child is SIGKILLed
                and reaped, keeping non-determinism at the process boundary. *)
             if Unix.gettimeofday () >= deadline then begin
               (try Unix.kill process Sys.sigkill with Unix.Unix_error _ -> ());
               let rec reap () =
                 try snd (Unix.waitpid [] process) with
                 | Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
               in
               (* fire-and-forget: reap the SIGKILLed child to avoid a zombie *)
               ignore (reap ());
               Process_eio.timed_out_status
             end else begin
               (* fire-and-forget: poll sleep; EINTR is handled by the outer wait loop *)
               ignore (Unix.select [] [] [] 0.05);
               wait ()
             end
           | _, status -> status
         with
         | Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
       in
       wait ()
     with
     | Unix.Unix_error (error, operation, target) ->
       prerr_endline
         (Printf.sprintf
            "cannot run GitHub CLI: %s(%s): %s"
            operation
            target
            (Unix.error_message error));
       Unix.WEXITED 127)
;;

(* Inherited stdio would hand [gh] a terminal, and with one it renders an
   interactive survey prompt instead of writing the one-time code as a plain
   line. The lane streams both of the child's streams to this terminal instead.
   Measured 2026-09-03 against [login_argv] with no terminal attached: [gh]
   writes nothing to stdout and puts the one-time code and the verification URL
   on stderr, so the stderr callback is the one an operator reads. *)
let device_login_notice =
  "Approving another GitHub CLI login can revoke an earlier login on the same account. \
   For shared accounts, use keeper-github set-token with a dedicated credential."
;;

let run_cli_login ~(lane : login_lane) ~scopes =
  prerr_endline device_login_notice;
  let status, _stdout, _stderr =
    lane.run_login
      ~scopes
      ~on_stdout_chunk:(fun chunk ->
        print_string chunk;
        flush stdout)
      ~on_stderr_chunk:(fun chunk ->
        prerr_string chunk;
        flush stderr)
  in
  let secured =
    match status with
    | Unix.WEXITED 0 ->
      (match lane.secure_after_login () with
       | Ok () -> true
       | Error message ->
         prerr_endline message;
         false)
    | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
      (* The captured stderr is not repeated here: [on_stderr_chunk] already put
         every byte of it on this terminal as it arrived. *)
      prerr_endline ("gh auth login failed: " ^ Process_exit_text.short status);
      false
  in
  if secured && print_observation_result (verified_login lane) then 0 else 1
;;

let set_token ~(lane : login_lane) ~token =
  let token = String.trim token in
  if String.equal token "" then Error "token must not be empty"
  else
    (* The new secret is not part of a snapshot taken before the write. *)
    let status, _stdout, _stderr = lane.run_login_with_token ~token in
    match status with
    | Unix.WEXITED 0 ->
      let* () =
        (match Fs_compat.execution_context () with
         | Fs_compat.Eio_fiber -> Eio.Cancel.protect lane.secure_after_login
         | Fs_compat.Non_eio -> lane.secure_after_login ())
        |> Result.map_error (fun _ -> "Could not secure the newly written GitHub login.")
      in
      verified_login lane
    | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
      Error ("gh auth login --with-token failed: " ^ Process_exit_text.short status)
;;

let run_cli_set_token ~(lane : login_lane) ~token =
  match set_token ~lane ~token with
  | Error message ->
    prerr_endline message;
    1
  | Ok observation ->
    observation_to_yojson observation |> Yojson.Safe.pretty_to_string |> print_endline;
    0
;;

let run_cli_status ~observe =
  if print_observation_result (observe ()) then 0 else 1
;;

(* A status command that ran and failed is an observation too. Its failure
   alone cannot tell an empty configuration from an unreachable GitHub. *)
let verify_logout ~no_saved_login = function
  | Ok ({ stored; effective; projected_token_env_names; _ } as observed)
    when stored.authenticated && effective.authenticated
         || (not stored.authenticated
             && (effective.authenticated || List.is_empty projected_token_env_names)
             && no_saved_login ()) ->
    Ok observed
  | Ok _ | Error _ ->
    Error
      "Login removed. Could not verify the remaining GitHub identities. Check keeper-github status."
;;

let local_logout ~config ~keeper_name ~hostname ~user =
  let* existing = existing_config_dir ~config ~keeper_name in
  match existing with
  | None -> Error "Keeper GitHub CLI login is not configured on this host"
  | Some config_dir ->
    let env = overlay_config_env ~config_dir (minimal_host_process_env ()) in
    let* version =
      match run_capture ~env logout_version_argv with
      | Unix.WEXITED 0, version, _ -> Ok version
      | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, _ ->
        Error "gh --version failed. No login was removed."
    in
    let* argv = logout_argv ~hostname ~user ~version in
    match run_inherited ~timeout_sec:login_timeout_sec ~env argv with
    | Unix.WEXITED 0 ->
      let no_saved_login () =
        match existing_logins ~config ~keeper_name with
        | Ok None -> true
        | Ok (Some (_, logins)) ->
          not (List.exists (fun { host; _ } -> String.equal host hostname) logins)
        | Error _ -> false
      in
      observe ~config ~keeper_name ~hostname
      |> verify_logout ~no_saved_login
    | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status ->
      Error ("gh auth logout failed: " ^ Process_exit_text.short status)
;;
