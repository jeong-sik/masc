(** OpenSSH endpoint resolution for the [Remote_ssh] keeper sandbox profile.

    The runner itself is transport-neutral ({!Keeper_sandbox_remote}). This
    module owns what is OpenSSH-specific: the runtime.toml endpoint registry,
    the dedicated key and pinned host-key paths. *)

open Result.Syntax

let resolve_path ~base_path path =
  if Filename.is_relative path then Filename.concat base_path path else path
;;

let runtime_config_path ~base_path =
  (* Resolver SSOT. The previous inline concat probed
     <base>/.masc/runtime.toml — a path the live layout has never used
     (runtime.toml lives under .masc/config/), so the probe always fell
     through to [Runtime.config_path]. The resolver names the real file. *)
  let workspace_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if Sys.file_exists workspace_path then Some workspace_path else Runtime.config_path ()
;;

let read_runtime_config ~base_path ~context =
  let* config_path =
    runtime_config_path ~base_path
    |> Option.to_result
         ~none:
           (Printf.sprintf
              "remote_ssh_runtime_config_missing: %s cannot be resolved because runtime.toml is unavailable"
              context)
  in
  Runtime_toml.parse_file config_path
    |> Result.map_error (fun errors ->
      let details =
        errors
        |> List.map Runtime_toml.show_parse_error
        |> String.concat "; "
      in
      Printf.sprintf
        "remote_ssh_runtime_config_invalid: %s: %s"
        context details)
;;

let configured_endpoints ~base_path =
  let* config = read_runtime_config ~base_path ~context:"endpoint catalog" in
  Ok config.Runtime_schema.exec_ssh_endpoints
;;

type configured_endpoint =
  { endpoint : Exec_ssh_endpoint.t
  ; note : string option
  }

let configured_endpoints_with_notes ~base_path =
  let* config = read_runtime_config ~base_path ~context:"endpoint catalog" in
  Ok
    (List.map
       (fun (endpoint : Exec_ssh_endpoint.t) ->
         { endpoint
         ; note = Runtime_schema.exec_ssh_endpoint_note config endpoint.name
         })
       config.Runtime_schema.exec_ssh_endpoints)
;;

let resolve_endpoint_name ~base_path ~name:endpoint_name =
  let endpoint_name = String.trim endpoint_name in
  let* runtime_config =
    read_runtime_config ~base_path ~context:("endpoint " ^ endpoint_name)
  in
  Runtime_schema.exec_ssh_endpoint runtime_config endpoint_name
  |> Option.to_result
       ~none:
         (Printf.sprintf
            "remote_ssh_endpoint_unknown: endpoint %s is not declared in [exec.ssh.endpoints]"
            endpoint_name)
;;

let home_endpoint_name ~base_path ~keeper_name =
  let* defaults =
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path keeper_name
    |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string
  in
  match Keeper_types_profile.normalize_remote_endpoint defaults.remote_endpoint with
  | Some name -> Ok name
  | None ->
    Error
      (Printf.sprintf
         "remote_ssh_endpoint_missing: keeper %s has no remote_endpoint"
         keeper_name)
;;

let is_own_endpoint ~base_path ~keeper_name name =
  match home_endpoint_name ~base_path ~keeper_name with
  | Ok home -> String.equal home name
  | Error (_ : string) -> false
;;

let resolve_endpoint ~base_path ~keeper_name =
  let* endpoint_name = home_endpoint_name ~base_path ~keeper_name in
  resolve_endpoint_name ~base_path ~name:endpoint_name
;;

type own_endpoint_claim =
  | No_endpoint_named
  | Own_declaration_unread of string
  | Endpoint_named_alone of string
  | Endpoint_also_named_by of
      { endpoint : string
      ; keeper : string
      }
  | Endpoint_maybe_named_by of
      { endpoint : string
      ; keeper : string
      ; unread : string
      }

(* A declaration that does not read may name the endpoint, so it stands
   against the claim. A Keeper known to name it is reported first: that one
   is a fact, the unread one a possibility. *)
let own_endpoint_claim ~base_path ~keeper_name =
  let snapshot = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let declared name =
    Keeper_types_profile.snapshot_profile_defaults snapshot name
    |> Result.map (fun (defaults : Keeper_types_profile.keeper_profile_defaults) ->
      Keeper_types_profile.normalize_remote_endpoint defaults.remote_endpoint)
  in
  let unread_text = Keeper_types_profile.keeper_toml_load_error_to_string in
  match declared keeper_name with
  (* A Keeper with no declaration names nothing. A repeated purge reads this
     once the first attempt has removed the declaration. *)
  | Ok None
  | Error { Keeper_types_profile.kind = Keeper_types_profile.Declaration_not_found _; _ } ->
    No_endpoint_named
  | Error
      ({ Keeper_types_profile.kind =
           ( Keeper_types_profile.Read_error
           | Keeper_types_profile.Parse_error
           | Keeper_types_profile.Profile_error
           | Keeper_types_profile.Invalid_name
           | Keeper_types_profile.Invalid_file_name
           | Keeper_types_profile.Unknown_deny_tool _ )
       ; _
       } as error) -> Own_declaration_unread (unread_text error)
  | Ok (Some endpoint) ->
    let others =
      (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list)
      |> List.filter (fun other -> not (String.equal other keeper_name))
      |> List.map (fun other -> other, declared other)
    in
    let names_it (_, declaration) =
      match declaration with
      | Ok (Some named) -> String.equal named endpoint
      | Ok None | Error (_ : Keeper_types_profile.keeper_toml_load_error) -> false
    in
    let unread (other, declaration) =
      match declaration with
      | Error error -> Some (other, unread_text error)
      | Ok (_ : string option) -> None
    in
    (match List.find_opt names_it others with
     | Some (keeper, _) -> Endpoint_also_named_by { endpoint; keeper }
     | None ->
       (match List.find_map unread others with
        | Some (keeper, unread) -> Endpoint_maybe_named_by { endpoint; keeper; unread }
        | None ->
          (match Keeper_types_profile.snapshot_invalid_file_names snapshot with
           | keeper :: _ ->
             Endpoint_maybe_named_by
               { endpoint; keeper; unread = "invalid Keeper declaration filename" }
           | [] -> Endpoint_named_alone endpoint)))
;;

type credential_kept =
  | Credential_read_by of string
  | Credential_outside_credentials_dir

type credential_file =
  | Credential_dedicated of string
  | Credential_kept of
      { path : string
      ; reason : credential_kept
      }

let credential_kept_to_string = function
  | Credential_read_by endpoint -> Printf.sprintf "endpoint %s reads it" endpoint
  | Credential_outside_credentials_dir ->
    Printf.sprintf "it is outside %s" Exec_ssh_endpoint.credentials_dir
;;

(* What bootstrap writes for one entry: the key pair and the pinned host keys. *)
let endpoint_credential_paths ~base_path (endpoint : Exec_ssh_endpoint.t) =
  let identity_file = resolve_path ~base_path endpoint.identity_file in
  [ identity_file
  ; Exec_ssh_endpoint.public_key_file identity_file
  ; resolve_path ~base_path endpoint.known_hosts_file
  ]
;;

(* Where a spelled path is: its folder as the kernel resolves it, symlinks and
   [..] included, then the file's own name. The last component is not
   followed, so a link in the folder is the link. This one string is both
   judged and unlinked: a spelling like [link/../key], read differently by
   a lexical cleanup and by the kernel, cannot be judged in one place and
   removed in another. [Ok None] when the folder is not there; then neither
   is the file. Any other failure says nothing about where the file is, so
   it is an error and not a file left out. *)
let physical_path path =
  let folder = Filename.dirname path in
  match Fs_compat.realpath folder with
  | resolved -> Ok (Some (Filename.concat resolved (Filename.basename path)))
  | exception Unix.Unix_error (code, _, _) ->
    if code = Unix.ENOENT || code = Unix.ENOTDIR
    then Ok None
    else Error (Printf.sprintf "%s: %s" folder (Unix.error_message code))
;;

(* What a spelled path names once every link is followed, when it is there.
   Two entries can reach one file through a link or, on a volume that folds
   case, through another spelling of its name. *)
let followed_path path =
  match Fs_compat.realpath path with
  | followed -> Some followed
  | exception Unix.Unix_error _ -> None
;;

let places path =
  let* physical = physical_path path in
  Ok (Option.to_list physical @ Option.to_list (followed_path path))
;;

let endpoint_credential_files ~base_path (endpoint : Exec_ssh_endpoint.t) ~remaining =
  let credentials_dir =
    followed_path (resolve_path ~base_path Exec_ssh_endpoint.credentials_dir)
  in
  let* read_by_remaining =
    List.concat_map
      (fun (other : Exec_ssh_endpoint.t) ->
        List.map (fun path -> path, other.name) (endpoint_credential_paths ~base_path other))
      remaining
    |> List.fold_left
         (fun readers (path, reader) ->
           let* readers = readers in
           let* places = places path in
           Ok (readers @ List.map (fun place -> place, reader) places))
         (Ok [])
  in
  let judge spelled =
    let* physical = physical_path spelled in
    match physical with
    | None -> Ok None
    | Some path ->
      let reader =
        List.find_map
          (fun place -> List.assoc_opt place read_by_remaining)
          (path :: Option.to_list (followed_path spelled))
      in
      Ok
        (Some
           (match reader, credentials_dir with
            | Some reader, _ -> Credential_kept { path; reason = Credential_read_by reader }
            | None, Some dir
              when (not (String.equal path dir)) && Exec_policy_paths.is_within_dir ~dir path ->
              Credential_dedicated path
            | None, (Some _ | None) ->
              Credential_kept { path; reason = Credential_outside_credentials_dir }))
  in
  List.fold_left
    (fun files spelled ->
      let* files = files in
      let* file = judge spelled in
      Ok (files @ Option.to_list file))
    (Ok [])
    (endpoint_credential_paths ~base_path endpoint)
;;

type call_endpoint_error =
  | Endpoint_unavailable of string
  | Endpoint_refused of string

(* An account is private when any of its names declares it so: the
   registry may hold several names for one account, and one private name is
   enough to close the account to a call that names it from elsewhere. *)
let account_is_private ~runtime_config endpoint =
  List.exists
    (fun (candidate : Exec_ssh_endpoint.t) ->
      candidate.private_home && Exec_ssh_endpoint.same_account candidate endpoint)
    runtime_config.Runtime_schema.exec_ssh_endpoints
;;

(* A call that names an endpoint reaches no account the Keeper does not
   already run on. An account is private when any registry name for it
   declares [private_home = true], so another name for the same account does
   not open it. The Keepers already there are the ones whose own endpoint is
   that account. Decided from a registry already read and the caller's own
   endpoint name: the call and the list a Keeper reads ask this one function,
   so they cannot disagree. The error is the refusal's detail. *)
let named_endpoint ~runtime_config ~keeper_name ~home requested =
  match Runtime_schema.exec_ssh_endpoint runtime_config requested with
  | None ->
    Error
      (Printf.sprintf
         "remote_ssh_endpoint_unknown: endpoint %s is not declared in [exec.ssh.endpoints]"
         requested)
  | Some endpoint ->
    let account_is_private = account_is_private ~runtime_config endpoint in
    let keeper_runs_there =
      Runtime_schema.exec_ssh_endpoint runtime_config home
      |> Option.exists (Exec_ssh_endpoint.same_account endpoint)
    in
    if account_is_private && not keeper_runs_there
    then
      Error
        (Printf.sprintf
           "remote_ssh_endpoint_private_home: endpoint %s is a private account, and keeper %s's own endpoint (%s) is not that account; a call may name another account only when it is shared"
           requested
           keeper_name
           home)
    else Ok endpoint
;;

type call_endpoint =
  { declaration : Exec_ssh_endpoint.t
  ; named : string option
  }

(* Only the caller's manifest and runtime.toml are read: a call that names
   nothing resolves exactly as {!resolve_endpoint} does, and no other
   Keeper's declaration decides either path. *)
let select_call_endpoint ~base_path ~keeper_name ~requested =
  let unavailable result =
    Result.map_error (fun detail -> Endpoint_unavailable detail) result
  in
  match requested with
  | None ->
    let* declaration = unavailable (resolve_endpoint ~base_path ~keeper_name) in
    Ok { declaration; named = None }
  | Some requested ->
    let* home = unavailable (home_endpoint_name ~base_path ~keeper_name) in
    let* runtime_config =
      unavailable (read_runtime_config ~base_path ~context:("endpoint " ^ requested))
    in
    let* declaration =
      named_endpoint ~runtime_config ~keeper_name ~home requested
      |> Result.map_error (fun detail -> Endpoint_refused detail)
    in
    let named = if String.equal requested home then None else Some requested in
    Ok { declaration; named }
;;

let resolve_call_endpoint ~base_path ~keeper_name ~requested =
  select_call_endpoint ~base_path ~keeper_name ~requested
  |> Result.map (fun selection -> selection.declaration)
;;

type check_box_refusal =
  | Check_box_registry_unread of string
  | Runner_unknown of string
  | Runner_open_to_keepers of string
  | Runner_shared_with_keeper of
      { runner : string
      ; keeper : string
      }
  | Runner_claim_unread of
      { runner : string
      ; keeper : string
      ; detail : string
      }

let check_box_refusal_to_string = function
  | Check_box_registry_unread detail -> detail
  | Runner_unknown runner ->
    Printf.sprintf
      "runner_unknown: endpoint %s is not declared in [exec.ssh.endpoints]"
      runner
  | Runner_open_to_keepers runner ->
    Printf.sprintf
      "runner_open_to_keepers: endpoint %s is not a private account, so any remote_ssh Keeper can name it in a call; declare private_home = true on it"
      runner
  | Runner_shared_with_keeper { runner; keeper } ->
    Printf.sprintf
      "runner_shared_with_keeper: keeper %s's own endpoint is the account of %s"
      keeper
      runner
  | Runner_claim_unread { runner; keeper; detail } ->
    Printf.sprintf
      "runner_claim_unread: keeper %s's declaration does not read, so whether its own endpoint is the account of %s is unknown: %s"
      keeper
      runner
      detail
;;

(* Where a group check may run (RFC
   a-production-template-brings-qualified-desks-and-typed-checks, D3): an
   account no Keeper can reach. A Keeper reaches an account two ways. Its own
   endpoint runs there, and that is decided by account, since the registry
   may hold two names for one account. Or a call of a remote_ssh Keeper names
   it, and only a private account closes that path ({!named_endpoint}).
   A Keeper whose own endpoint is the account could still name it, so the
   private account alone does not settle it; both are asked. A declaration
   that does not read may name the account, so it stands against the run. A
   Keeper known to run there is reported before one that may. *)
let resolve_check_box ~base_path ~runner =
  let* runtime_config =
    read_runtime_config ~base_path ~context:("check runner " ^ runner)
    |> Result.map_error (fun detail -> Check_box_registry_unread detail)
  in
  let* endpoint =
    Runtime_schema.exec_ssh_endpoint runtime_config runner
    |> Option.to_result ~none:(Runner_unknown runner)
  in
  let* () =
    if account_is_private ~runtime_config endpoint
    then Ok ()
    else Error (Runner_open_to_keepers runner)
  in
  let snapshot = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let claims =
    (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list)
    |> List.map (fun keeper ->
      ( keeper
      , Keeper_types_profile.snapshot_profile_defaults snapshot keeper
        |> Result.map (fun (defaults : Keeper_types_profile.keeper_profile_defaults) ->
          Keeper_types_profile.normalize_remote_endpoint defaults.remote_endpoint) ))
  in
  let runs_there
        (_, (claim : (string option, Keeper_types_profile.keeper_toml_load_error) result))
    =
    match claim with
    | Ok (Some home) ->
      Runtime_schema.exec_ssh_endpoint runtime_config home
      |> Option.exists (Exec_ssh_endpoint.same_account endpoint)
    | Ok None | Error (_ : Keeper_types_profile.keeper_toml_load_error) -> false
  in
  let unread
        (keeper, (claim : (string option, Keeper_types_profile.keeper_toml_load_error) result))
    =
    match claim with
    | Ok (_ : string option) -> None
    | Error { Keeper_types_profile.kind = Keeper_types_profile.Declaration_not_found _; _ } ->
      (* The name was listed and its file is gone: no declaration, no
         endpoint. *)
      None
    | Error
        ({ Keeper_types_profile.kind =
             ( Keeper_types_profile.Read_error
             | Keeper_types_profile.Parse_error
             | Keeper_types_profile.Profile_error
             | Keeper_types_profile.Invalid_name
             | Keeper_types_profile.Invalid_file_name
             | Keeper_types_profile.Unknown_deny_tool _ )
         ; _
         } as error) ->
      Some (keeper, Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  match List.find_opt runs_there claims with
  | Some (keeper, _) -> Error (Runner_shared_with_keeper { runner; keeper })
  | None ->
    (match List.find_map unread claims with
     | Some (keeper, detail) -> Error (Runner_claim_unread { runner; keeper; detail })
     | None -> Ok endpoint)
;;

let ssh_bin_override : string option Atomic.t = Atomic.make None

let openssh_configuration ?ssh_bin ~base_path
    ~(endpoint : Exec_ssh_endpoint.t) () : Keeper_sandbox_remote.openssh =
  let ssh_bin =
    match ssh_bin with
    | Some path -> path
    | None -> Option.value (Atomic.get ssh_bin_override) ~default:"ssh"
  in
  { endpoint
  ; ssh_bin
  ; identity_file = resolve_path ~base_path endpoint.identity_file
  ; known_hosts_file = resolve_path ~base_path endpoint.known_hosts_file
  }
;;

let create ?ssh_bin ~base_path ~keeper_name
    ~(endpoint : Exec_ssh_endpoint.t) () =
  let* () =
    Exec_ssh_endpoint.validate_destination
      ~host:endpoint.host ~user:endpoint.user
  in
  let* () =
    match endpoint.tenant with
    | Some _ -> Ok ()
    | None ->
      Sandbox_tenancy.host_global_keeper_root ~remote_base_root:endpoint.remote_root
        ~keeper_id:(Playground_paths.sanitize_keeper_name keeper_name)
      |> Result.map (fun _ -> ())
  in
  let openssh = openssh_configuration ?ssh_bin ~base_path ~endpoint () in
  Ok
    (Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name
       openssh)
;;

(* A Keeper's secret env reaches an endpoint only under a name that endpoint
   declares in [env_allowlist]: the endpoint's shim admits request env by the
   same list and drops the rest, so a value it would drop is not sent at all.
   A name the wire refuses ({!Exec_ssh_protocol.denylisted_env_name}) is
   dropped as it is for a command's own env. A GitHub token name is dropped
   too: each Keeper acts as its own GitHub login ([GH_CONFIG_DIR]), the rule
   the shim applies to an endpoint's [env_file]. *)
let admitted_secret_name ~(endpoint : Exec_ssh_endpoint.t) name =
  List.mem name endpoint.env_allowlist
  && (not (Exec_ssh_protocol.denylisted_env_name name))
  && not (List.mem name Exec_ssh_protocol.github_token_env_names)
;;

let secret_env_for_keeper ~base_path ~keeper_name
    ~(endpoint : Exec_ssh_endpoint.t) =
  match
    Keeper_secret_projection.env_entries_named
      ~base_path
      ~keeper_name
      ~names:endpoint.env_allowlist
  with
  | Error detail ->
    Error (Printf.sprintf "remote_ssh_secret_env_unreadable: %s" detail)
  | Ok entries ->
    Ok (List.filter (fun (name, _) -> admitted_secret_name ~endpoint name) entries)
;;

let env_entry_name entry =
  match String.index_opt entry '=' with
  | Some separator -> String.sub entry 0 separator
  | None -> entry
;;

(* The secrets are the command's defaults, not the runner's: a name the
   command sets itself ([NAME=value cmd]) keeps that value, as it does on the
   host lane, and the names the runner injects for every frame still replace
   both there. *)
let with_secret_env secret_env (runner : Masc_exec.Sandbox_target.runner)
    : Masc_exec.Sandbox_target.runner =
  fun ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env ~cwd ->
  let named = Array.to_list (Array.map env_entry_name env) in
  let defaults =
    List.filter_map
      (fun (name, value) ->
        if List.mem name named then None else Some (name ^ "=" ^ value))
      secret_env
  in
  runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv
    ~env:(Array.append (Array.of_list defaults) env) ~cwd
;;

let sandbox_endpoint ~base_path ~workspace_root (endpoint : Exec_ssh_endpoint.t)
    : Masc_exec.Sandbox_target.ssh_endpoint =
  { name = endpoint.name
  ; host = endpoint.host
  ; user = endpoint.user
  ; port = endpoint.port
  ; identity_file = resolve_path ~base_path endpoint.identity_file
  ; known_hosts_file = resolve_path ~base_path endpoint.known_hosts_file
  ; remote_root = Exec_ssh_endpoint.effective_remote_root endpoint
  ; workspace_root
  ; connect_timeout_sec = endpoint.connect_timeout_sec
  ; env_allowlist = endpoint.env_allowlist
  ; allowed_paths = endpoint.allowed_paths
  }
;;

type listed_endpoint =
  { endpoint : Exec_ssh_endpoint.t
  ; note : string option
  ; home : bool
  }

(* The manifest and the registry are read once, and each name is decided by
   {!named_endpoint}, the function a call that names it asks. The Keeper's
   own endpoint is among the names that function admits, since a Keeper runs
   on its own account. *)
let endpoints_for_keeper ~base_path ~keeper_name =
  let* home = home_endpoint_name ~base_path ~keeper_name in
  let* runtime_config = read_runtime_config ~base_path ~context:"endpoint list" in
  Ok
    (List.filter_map
       (fun (endpoint : Exec_ssh_endpoint.t) ->
         match named_endpoint ~runtime_config ~keeper_name ~home endpoint.name with
         | Error _refusal -> None
         | Ok _ ->
           Some
             { endpoint
             ; note = Runtime_schema.exec_ssh_endpoint_note runtime_config endpoint.name
             ; home = String.equal endpoint.name home
             })
       runtime_config.Runtime_schema.exec_ssh_endpoints)
;;

module For_testing = struct
  let set_ssh_bin_override value = Atomic.set ssh_bin_override value
end
