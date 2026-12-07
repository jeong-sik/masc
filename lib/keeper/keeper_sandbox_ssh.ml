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

type call_endpoint_error =
  | Endpoint_unavailable of string
  | Endpoint_refused of string

let same_account (left : Exec_ssh_endpoint.t) (right : Exec_ssh_endpoint.t) =
  String.equal (String.lowercase_ascii left.host) (String.lowercase_ascii right.host)
  && left.port = right.port
  && String.equal left.user right.user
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
    let account_is_private =
      List.exists
        (fun (candidate : Exec_ssh_endpoint.t) ->
          candidate.private_home && same_account candidate endpoint)
        runtime_config.Runtime_schema.exec_ssh_endpoints
    in
    let keeper_runs_there =
      Runtime_schema.exec_ssh_endpoint runtime_config home
      |> Option.exists (same_account endpoint)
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

(* Only the caller's manifest and runtime.toml are read: a call that names
   nothing resolves exactly as {!resolve_endpoint} does, and no other
   Keeper's declaration decides either path. *)
let resolve_call_endpoint ~base_path ~keeper_name ~requested =
  let unavailable result =
    Result.map_error (fun detail -> Endpoint_unavailable detail) result
  in
  match requested with
  | None -> unavailable (resolve_endpoint ~base_path ~keeper_name)
  | Some requested ->
    let* home = unavailable (home_endpoint_name ~base_path ~keeper_name) in
    let* runtime_config =
      unavailable (read_runtime_config ~base_path ~context:("endpoint " ^ requested))
    in
    named_endpoint ~runtime_config ~keeper_name ~home requested
    |> Result.map_error (fun detail -> Endpoint_refused detail)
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
  let openssh = openssh_configuration ?ssh_bin ~base_path ~endpoint () in
  Ok
    (Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name
       openssh)
;;

let sandbox_endpoint ~base_path ~workspace_root (endpoint : Exec_ssh_endpoint.t)
    : Masc_exec.Sandbox_target.ssh_endpoint =
  { name = endpoint.name
  ; host = endpoint.host
  ; user = endpoint.user
  ; port = endpoint.port
  ; identity_file = resolve_path ~base_path endpoint.identity_file
  ; known_hosts_file = resolve_path ~base_path endpoint.known_hosts_file
  ; remote_root = endpoint.remote_root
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
