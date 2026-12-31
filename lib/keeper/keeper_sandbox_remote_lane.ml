(** The remote lane's endpoint for a keeper, by profile.

    An OpenSSH keeper names its endpoint in runtime.toml; a microvm keeper's
    endpoint is its running guest, which only the turn's sandbox factory
    knows. A Docker keeper has no remote lane: its tree is a shared mount.
    The two remote profiles differ only in how the endpoint is found; what
    it is once found ([Keeper_sandbox_remote.t]) is the same. *)

open Keeper_meta_contract

open Result.Syntax

let docker_has_no_remote_lane (meta : keeper_meta) =
  Printf.sprintf
    "docker_has_no_remote_lane: keeper %s runs sandbox_profile=docker, whose tree is a shared mount; there is no endpoint to reach"
    meta.name
;;

type unavailable =
  | Unanswered of string
  | Refused of string

let unavailable_text = function
  | Unanswered detail | Refused detail -> detail
;;

let refused result = Result.map_error (fun detail -> Refused detail) result

(* An OpenSSH dispatch checks that the operator-provisioned endpoint can run
   the request in the Keeper's workspace. *)
let ready ~purpose ~access endpoint =
  let* () =
    if Env_config_sandbox.Preflight.enabled ()
    then
      Keeper_sandbox_remote.check_preflight ~purpose ~access endpoint
      |> Result.map_error (function
        | Keeper_sandbox_remote.Preflight_unanswered detail -> Unanswered detail
        | Keeper_sandbox_remote.Preflight_refused detail
        | Keeper_sandbox_remote.Preflight_other_build detail -> Refused detail)
    else Ok ()
  in
  Ok endpoint
;;

let ssh_endpoint ?(purpose = Keeper_sandbox_remote.Keeper_command)
    ~access ~(config : Workspace.config) ~(meta : keeper_meta) declaration =
  let* ssh =
    Keeper_sandbox_ssh.create ~base_path:config.base_path
      ~keeper_name:meta.name ~endpoint:declaration ()
    |> refused
  in
  ready ~purpose ~access ssh
;;

let openssh_endpoint ~purpose ~access ~(config : Workspace.config) ~(meta : keeper_meta) =
  let* declaration =
    Keeper_sandbox_ssh.resolve_endpoint
      ~base_path:config.base_path ~keeper_name:meta.name
  in
  ssh_endpoint ~purpose ~access ~config ~meta declaration |> Result.map_error unavailable_text
;;

(* The guest runtime owns readiness for its image, shim, work volume and
   identity snapshot. OpenSSH preflight checks externally provisioned hosts. *)
let microvm_endpoint ?timeout_sec runtime =
  Keeper_turn_sandbox_runtime.microvm_remote_endpoint ?timeout_sec runtime
;;

let profile_contract_mismatch ~expected ~actual =
  Printf.sprintf
    "sandbox profile contract mismatch: caller expected %s but the turn factory froze %s"
    (Keeper_types_profile_sandbox.sandbox_profile_to_string expected)
    (Keeper_types_profile_sandbox.sandbox_profile_to_string actual)
;;

let guest_endpoint ~turn_sandbox_factory ~(meta : keeper_meta) ~cwd =
  match Keeper_sandbox_factory.resolve_opt turn_sandbox_factory ~cwd with
  | Keeper_sandbox_factory.Runtime { runtime; guest_profile = Micro_vm_guest; _ } ->
    microvm_endpoint runtime
  | Keeper_sandbox_factory.Runtime { guest_profile = Docker_guest; _ } ->
    Error (profile_contract_mismatch ~expected:meta.sandbox_profile ~actual:Docker)
  | Keeper_sandbox_factory.Remote_ssh_profile ->
    Error (profile_contract_mismatch ~expected:meta.sandbox_profile ~actual:Remote_ssh)
  | Keeper_sandbox_factory.No_factory ->
    Error
      (Printf.sprintf
         "microvm_remote_requires_turn_sandbox_factory: keeper %s's guest may have to be started to serve this call, and only the turn that owns its lifecycle may start it. A read that only needs a running guest takes attached_guest_endpoint instead"
         meta.name)
;;

(* The turn-free door to the same guest. [endpoint] above finds the guest
   through the turn that owns its lifecycle and may start it; this one names
   the guest directly and cannot start anything. A caller with no turn --
   verification lookup, an operator surface -- reads through this and gets a
   refusal only when the guest is genuinely down. *)
let attached_guest_endpoint ?(purpose = Keeper_sandbox_remote.Keeper_command)
    ?timeout_sec ?(access = Keeper_sandbox_remote.Read_write)
    ~(config : Workspace.config) ~(meta : keeper_meta) () =
  match meta.sandbox_profile with
  | Docker -> Error (docker_has_no_remote_lane meta)
  | Remote_ssh -> openssh_endpoint ~purpose ~access ~config ~meta
  | Micro_vm -> Keeper_turn_sandbox_runtime.microvm_attached_endpoint ?timeout_sec ~config ~meta ()
;;

let endpoint ?(purpose = Keeper_sandbox_remote.Keeper_command)
    ?turn_sandbox_factory ?(access = Keeper_sandbox_remote.Read_write)
    ~(config : Workspace.config) ~(meta : keeper_meta) ~cwd () =
  match meta.sandbox_profile with
  | Docker -> Error (docker_has_no_remote_lane meta)
  | Remote_ssh -> openssh_endpoint ~purpose ~access ~config ~meta
  | Micro_vm -> guest_endpoint ~turn_sandbox_factory ~meta ~cwd
;;

(* The endpoint root is a config fact for OpenSSH and a constant for a guest,
   so the resolved workspace can be named before, or without, reaching it. *)
let endpoint_root ~(config : Workspace.config) ~(meta : keeper_meta) =
  match meta.sandbox_profile with
  | Docker -> Error (docker_has_no_remote_lane meta)
  | Remote_ssh ->
    let* endpoint =
      Keeper_sandbox_ssh.resolve_endpoint
        ~base_path:config.base_path ~keeper_name:meta.name
    in
    Ok (Exec_ssh_endpoint.effective_remote_root endpoint)
  | Micro_vm -> Ok Keeper_sandbox_microvm.work_volume_guest_root
;;

let workspace_root ~(config : Workspace.config) ~(meta : keeper_meta) =
  match meta.sandbox_profile with
  | Remote_ssh ->
    let* endpoint =
      Keeper_sandbox_ssh.resolve_endpoint
        ~base_path:config.base_path ~keeper_name:meta.name
    in
    Ok (Keeper_sandbox_remote.openssh_keeper_root endpoint ~keeper_name:meta.name)
  | Docker | Micro_vm ->
    let* root = endpoint_root ~config ~meta in
    Ok (Filename.concat root (Playground_paths.sanitize_keeper_name meta.name))
;;

let path_lane (meta : keeper_meta) =
  match meta.sandbox_profile with
  | Docker -> Error (docker_has_no_remote_lane meta)
  | Remote_ssh -> Ok Keeper_remote_path.Ssh_endpoint
  | Micro_vm -> Ok Keeper_remote_path.Microvm_guest
;;

let in_shared_tmp path =
  Exec_policy_paths.extra_root_path
    ~extra_roots:[ Exec_ssh_protocol.effect_shared_tmp ] path
  |> Option.is_some
;;

(* #38593: an OpenSSH endpoint's declared roots ([allowed_paths]) name
   endpoint paths outside the keeper's tree that its commands may use, such
   as a Terminal-Bench task's /app. A file read there names the endpoint's own
   file, so it reaches the endpoint as itself instead of through the host
   bookkeeping namespace. This does not look at the keeper's tree: callers ask
   it only for a path the tree refused, so a name the tree accepts keeps its
   meaning whatever a declared root's spelling covers. *)
let declared_match_of_endpoint (endpoint : Exec_ssh_endpoint.t) path =
  if Filename.is_relative path
  then None
  else Exec_policy_paths.extra_root_match ~extra_roots:endpoint.allowed_paths path
;;

let declared_path_of_endpoint endpoint path =
  Option.map
    (fun (m : Exec_policy_paths.extra_root_match) -> m.path)
    (declared_match_of_endpoint endpoint path)
;;

let declared_endpoint_match ~(config : Workspace.config) ~(meta : keeper_meta) path =
  match meta.sandbox_profile with
  | Docker | Micro_vm -> Ok None
  | Remote_ssh ->
    if Filename.is_relative path
    then Ok None
    else
      let* endpoint =
        Keeper_sandbox_ssh.resolve_endpoint
          ~base_path:config.base_path ~keeper_name:meta.name
      in
      Ok (declared_match_of_endpoint endpoint path)
;;

type declared_lookup =
  | Not_an_endpoint_spelling
  | Declared_path of string
  | Outside_declared_roots of { declared_roots : string list }

(* A file tool names a path with [path] and an optional [cwd]. Only an
   absolute spelling can be an endpoint path: the path itself, or a relative
   path under an absolute cwd. A relative cwd is a name in the keeper's tree. *)
let endpoint_spelling_of_args ~path ~cwd =
  match Filename.is_relative path, cwd with
  | false, _ -> Some path
  | true, Some cwd when not (Filename.is_relative cwd) -> Some (Filename.concat cwd path)
  | true, (Some _ | None) -> None
;;

(* Settled from the names alone, so a call can say whose text it reads before
   it runs. Every path a declared lookup opens in /tmp was spelled so. *)
let names_shared_tmp profile ~path ~cwd =
  match (profile : Keeper_types_profile_sandbox.sandbox_profile) with
  | Docker | Micro_vm -> false
  | Remote_ssh ->
    (match endpoint_spelling_of_args ~path ~cwd with
     | Some spelling -> in_shared_tmp spelling
     | None -> false)
;;

let declared_lookup_of_endpoint (endpoint : Exec_ssh_endpoint.t) ~path ~cwd =
  match endpoint_spelling_of_args ~path ~cwd with
  | None -> Not_an_endpoint_spelling
  | Some spelling ->
    (match declared_path_of_endpoint endpoint spelling with
     | Some endpoint_path -> Declared_path endpoint_path
     | None -> Outside_declared_roots { declared_roots = endpoint.allowed_paths })
;;

let declared_endpoint_lookup_of_args ~(config : Workspace.config) ~(meta : keeper_meta) ~path ~cwd =
  match meta.sandbox_profile, endpoint_spelling_of_args ~path ~cwd with
  | (Docker | Micro_vm), _ | Remote_ssh, None -> Ok Not_an_endpoint_spelling
  | Remote_ssh, Some _ ->
    let* endpoint =
      Keeper_sandbox_ssh.resolve_endpoint
        ~base_path:config.base_path ~keeper_name:meta.name
    in
    Ok (declared_lookup_of_endpoint endpoint ~path ~cwd)
;;

type read_authority = {
  base_path : string;
  keeper : string;
  profile : Keeper_types_profile.sandbox_profile;
  endpoint : Keeper_sandbox_remote.t;
  declaration : Exec_ssh_endpoint.t option;
  microvm_scope : (Keeper_microvm_backend.t option * Keeper_types_profile_sandbox.network_mode) option;
  apple_revision : string option;
}

(* The socket protocol belongs to the route. A published socket and a
   Firecracker device have different first speakers even at the same path. *)
let agent_route endpoint (agent : Keeper_sandbox_remote.agent_socket) =
  [Keeper_guest_socket.connection_name agent.connection,
   `Assoc ["guest", `String (Keeper_sandbox_remote.name endpoint);
     "host_socket", `String agent.host_socket;
     "uid", `Int agent.expected.uid;
     "gid", `Int agent.expected.gid]]

(* This value can contain environment values. It is compared only in memory. *)
let apple_endpoint_route endpoint =
  let strings values = `List (List.map (fun value -> `String value) values) in
  let carrier = match Keeper_sandbox_remote.carrier endpoint with
    | Keeper_sandbox_remote.Local_process {request; probe} ->
      ["transport_argv", strings request; "probe_argv", strings probe]
    | Keeper_sandbox_remote.Ssh_client {request; openssh = _} ->
      ["transport_argv", strings request]
    | Keeper_sandbox_remote.Guest_agent agent -> agent_route endpoint agent in
  `Assoc (["name", `String (Keeper_sandbox_remote.name endpoint);
    "workspace_root", `String (Keeper_sandbox_remote.workspace_root endpoint);
    "gh_config_dir", `String (Keeper_sandbox_remote.gh_config_dir endpoint)]
    @ carrier
    @ ["injected_env", `List (List.map (fun (key, value) ->
      `List [`String key; `String value]) (Keeper_sandbox_remote.injected_env endpoint))])

(* The profile is written, not read from [meta]: an authority built from an
   SSH declaration for a Keeper of another profile is refused when it is
   used ({!with_read_authority_endpoint}). *)
let ssh_read_authority ~(config : Workspace.config) ~(meta : keeper_meta) declaration =
  let* endpoint = ssh_endpoint ~access:Keeper_sandbox_remote.Read_only ~config ~meta declaration in
  Ok {base_path=config.base_path;keeper=meta.name;profile=Remote_ssh;
    endpoint;declaration=Some declaration;microvm_scope=None;apple_revision=None}

let capture_read_authority ~(config : Workspace.config) ~(meta : keeper_meta) () =
  let capture endpoint apple_revision =
    Some {base_path=config.base_path;keeper=meta.name;profile=meta.sandbox_profile;
      endpoint;declaration=None;microvm_scope=Some (meta.microvm_backend, meta.network_mode);
      apple_revision} in
  match meta.sandbox_profile with
  | Docker -> Ok None
  | Remote_ssh ->
    let* declaration =
      Keeper_sandbox_ssh.resolve_endpoint ~base_path:config.base_path ~keeper_name:meta.name |> refused in
    Result.map Option.some (ssh_read_authority ~config ~meta declaration)
  | Micro_vm ->
    (match meta.microvm_backend with
     | Some Keeper_microvm_backend.Apple_container ->
       Keeper_turn_sandbox_runtime.with_apple_snapshot_endpoint ~config ~meta
         (fun ~revision endpoint -> Ok (capture endpoint (Some revision)))
       |> refused
     | None | Some (Keeper_microvm_backend.Nerdctl_kata | Keeper_microvm_backend.Microsandbox
                   | Keeper_microvm_backend.Firecracker) ->
       let* endpoint = attached_guest_endpoint ~config ~meta () |> refused in
       Ok (capture endpoint None))

let with_read_authority_endpoint ?timeout_sec authority ~(config : Workspace.config) ~(meta : keeper_meta) use =
  if not (String.equal authority.base_path config.base_path && String.equal authority.keeper meta.name
          && authority.profile = meta.sandbox_profile)
  then Error "captured read authority belongs to another workspace, Keeper or sandbox profile"
  else if Option.exists (fun scope -> scope <> (meta.microvm_backend, meta.network_mode)) authority.microvm_scope
  then Error "captured read authority microVM backend or network changed"
  else match authority.apple_revision with
    | None ->
      let* () = match authority.profile, meta.microvm_backend with
        | Micro_vm, Some Keeper_microvm_backend.Firecracker ->
          (* The device path belongs to one boot. Observe the current guest
             without starting one, then use only the captured endpoint. *)
          let* current = attached_guest_endpoint ?timeout_sec ~config ~meta () in
          if Keeper_sandbox_remote.same_endpoint current authority.endpoint
             && Keeper_sandbox_remote.injected_env current =
                Keeper_sandbox_remote.injected_env authority.endpoint
          then Ok ()
          else Error "captured Firecracker guest route or identity changed"
        | Micro_vm, (None | Some (Keeper_microvm_backend.Apple_container
                                | Keeper_microvm_backend.Nerdctl_kata
                                | Keeper_microvm_backend.Microsandbox)) ->
          let* fs = Keeper_microvm_shim_readiness.current_fs ()
            |> Result.map_error Keeper_microvm_shim_readiness.error_message in
          Keeper_microvm_shim_readiness.ensure_config ~fs ~base_path:authority.base_path
          |> Result.map_error Keeper_microvm_shim_readiness.error_message
        | (Docker | Remote_ssh), _ -> Ok () in
      use authority.endpoint
    | Some expected_revision ->
      let* () = Keeper_turn_sandbox_runtime.with_apple_attached_endpoint ?timeout_sec ~config ~meta (fun ~revision current ->
        let same_route = Yojson.Safe.equal (apple_endpoint_route current)
            (apple_endpoint_route authority.endpoint) in
        if not (String.equal expected_revision revision && same_route)
        then Error "captured Apple read authority credential snapshot or route changed"
        else Ok ()) in
      use authority.endpoint

let read_authority_workspace_root authority = Keeper_sandbox_remote.workspace_root authority.endpoint

let read_authority_identity authority =
  let strings values = `List (List.map (fun value -> `String value) values) in
  let carrier = match Keeper_sandbox_remote.carrier authority.endpoint with
    | Keeper_sandbox_remote.Local_process {request; probe = _}
    | Keeper_sandbox_remote.Ssh_client {request; openssh = _} -> ["transport_argv", strings request]
    | Keeper_sandbox_remote.Guest_agent agent -> agent_route authority.endpoint agent in
  `Assoc (["workspace",`String authority.base_path;"keeper",`String authority.keeper;
    "profile",`String (Keeper_types_profile.sandbox_profile_to_string authority.profile);
    "workspace_root",`String (read_authority_workspace_root authority)]
    @ carrier
    @ ["declaration",(match authority.declaration with
      | None -> `Null | Some declaration -> `String (Exec_ssh_endpoint.to_toml declaration))])

let microvm_endpoint_route endpoint =
  let carrier = match Keeper_sandbox_remote.carrier endpoint with
    | Keeper_sandbox_remote.Local_process {request; probe = _}
    | Keeper_sandbox_remote.Ssh_client {request; openssh = _} ->
      ["argv", `List (List.map (fun value -> `String value) request)]
    | Keeper_sandbox_remote.Guest_agent agent -> agent_route endpoint agent in
  `Assoc (["kind", `String "microvm"] @ carrier
    @ ["root", `String (Keeper_sandbox_remote.workspace_root endpoint)])

let apple_snapshot_route ~(config : Workspace.config) ~(meta : keeper_meta) =
  Keeper_turn_sandbox_runtime.with_apple_snapshot_endpoint ~config ~meta
    (fun ~revision:_ endpoint -> Ok (microvm_endpoint_route endpoint))

let read_authority_route authority =
  match authority.declaration with
  | Some declaration ->
    `Assoc ["kind", `String "ssh"; "endpoint", `String (Exec_ssh_endpoint.to_toml declaration)]
  | None -> microvm_endpoint_route authority.endpoint

let read_authority_declared_match authority path = match authority.declaration with
  | None -> None
  | Some declaration -> declared_match_of_endpoint declaration path

let read_authority_declared_lookup_of_args authority ~path ~cwd =
  match authority.declaration with
  | None -> Not_an_endpoint_spelling
  | Some declaration -> declared_lookup_of_endpoint declaration ~path ~cwd

let is_guest_booted ~(config : Workspace.config) ~(meta : keeper_meta) () =
  match meta.sandbox_profile with
  | Docker -> false
  | Remote_ssh -> true
  | Micro_vm -> Keeper_turn_sandbox_runtime.is_microvm_guest_booted ~config ~meta ()
;;

(* A guest this process booted or adopted has answered it already. *)
let replace_guest_of_another_build ~timeout_sec ~(config : Workspace.config) ~(meta : keeper_meta) =
  match meta.sandbox_profile with
  | Docker | Remote_ssh -> Ok ()
  | Micro_vm when is_guest_booted ~config ~meta () -> Ok ()
  | Micro_vm ->
    let factory = Keeper_sandbox_factory.create ~config ~meta () in
    Fun.protect
      ~finally:(fun () -> Keeper_sandbox_factory.cleanup factory)
      (fun () ->
        let cwd = Keeper_sandbox.host_root_abs_of_meta ~config meta in
        match Keeper_sandbox_factory.resolve factory ~cwd with
        | Keeper_sandbox_factory.Runtime { runtime; guest_profile = Micro_vm_guest; _ } ->
          Keeper_turn_sandbox_runtime.replace_guest_of_another_build ~timeout_sec runtime
        | Keeper_sandbox_factory.Runtime { guest_profile = Docker_guest; _ }
        | Keeper_sandbox_factory.Remote_ssh_profile
        | Keeper_sandbox_factory.No_factory -> Ok ())
;;
