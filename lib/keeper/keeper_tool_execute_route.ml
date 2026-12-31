type t =
  { target : Masc_exec.Sandbox_target.t
  ; endpoint : Exec_ssh_endpoint.t option
  ; profile : Keeper_types_profile_sandbox.sandbox_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; conditions : (string * Yojson.Safe.t) list
  ; labels : (string * Yojson.Safe.t) list
  ; prepare_secret_files :
      unit ->
      (string list, Keeper_turn_sandbox_runtime.github_identity_preparation_error) result
  ; bound_secret_files : unit -> string list
  ; observe_route : unit -> Keeper_sandbox_shell_ir_target.observe_route
  }

(* A resolved route passes its own frozen profile and backend: the meta
   snapshot, which the hook rereads on every call, must not name a backend
   other than the one the route's guest boots on. *)
let conditions
      ~(profile : Keeper_types_profile_sandbox.sandbox_profile)
      ~(microvm_backend : Keeper_microvm_backend.t option)
      ~network_mode
  =
  ( "network_mode"
  , `String (Keeper_types_profile_sandbox.network_mode_to_string network_mode) )
  ::
  (match profile, microvm_backend with
   | Micro_vm, Some backend ->
     [ "microvm_backend", `String (Keeper_microvm_backend.to_string backend) ]
   | Micro_vm, None | Docker, _ | Remote_ssh, _ -> [])
;;

let declared_conditions (meta : Keeper_meta_contract.keeper_meta) =
  let profile, network_mode = Keeper_sandbox_runner.effective_sandbox_profile ~meta in
  conditions ~profile ~microvm_backend:meta.microvm_backend ~network_mode
;;

let profile_labels profile =
  let label = `String (Keeper_types_profile_sandbox.sandbox_profile_to_string profile) in
  [ "requested_sandbox", label; "via", label; "sandbox_profile", label ]
;;

(* The free-disk floor of a remote endpoint guards what a call leaves on its
   disk. A call that requests an effect keeps it. An [Auto] call is an
   observation unless the Gate judges and approves it as an effect, and a host
   under the floor still answers an observation. *)
let access_of_intent : Keeper_tool_execute_typed_input.intent -> Keeper_sandbox_remote.access
  = function
  | Auto -> Read_only
  | Request_effect -> Read_write
;;

(* The network a call has is the endpoint's, not the Keeper's own: a guest of
   the pool has none until the operator turns the pool's internet on. *)
let ssh_route
      ~network_mode
      (endpoint : Exec_ssh_endpoint.t)
      (dispatch : Keeper_sandbox_shell_ir_target.ssh_dispatch)
  =
  let profile = Keeper_types_profile_sandbox.Remote_ssh in
  let network_mode =
    match endpoint.channel with
    | Exec_ssh_endpoint.Shell -> network_mode
    | Exec_ssh_endpoint.Firecracker_pool { internet = false; _ } ->
      Keeper_types_profile_sandbox.Network_none
    | Exec_ssh_endpoint.Firecracker_pool { internet = true; _ } ->
      Keeper_types_profile_sandbox.Network_inherit
  in
  { target = dispatch.target
  ; endpoint = Some endpoint
  ; profile
  ; network_mode
  ; conditions = conditions ~profile ~microvm_backend:None ~network_mode
  ; labels =
      profile_labels profile
      @ [ Keeper_tool_call_endpoint.result_field, `String endpoint.name
        ; "remote_host", `String endpoint.host
        ]
  ; prepare_secret_files = (fun () -> Ok [])
  ; bound_secret_files = (fun () -> [])
  ; observe_route = dispatch.observe_route
  }
;;

let guest_route
      ~timeout_sec
      ({ target; runtime; sandbox_profile = profile; network_mode; microvm_backend; observe_route } :
        Keeper_sandbox_shell_ir_target.guest_dispatch)
  =
  { target
  ; endpoint = None
  ; profile
  ; network_mode
  ; conditions = conditions ~profile ~microvm_backend ~network_mode
  ; labels = profile_labels profile
  ; prepare_secret_files =
      (fun () ->
        Keeper_turn_sandbox_runtime.prepare_github_identity_secret_files ~timeout_sec runtime)
  ; bound_secret_files =
      (fun () -> Keeper_turn_sandbox_runtime.github_identity_secret_files runtime)
  ; observe_route
  }
;;

let resolve ~factory ~base_path ~meta ~endpoint ~cwd ~intent ~timeout_sec ~on_receipt =
  let declared, network_mode = Keeper_sandbox_runner.effective_sandbox_profile ~meta in
  let capture_dir = Keeper_execute_output_files.capture_directory ~base_path in
  match Keeper_sandbox_factory.resolve_opt factory ~cwd, declared with
  | Runtime binding, (Docker | Micro_vm | Remote_ssh) ->
    Keeper_sandbox_shell_ir_target.guest_target
      ~on_receipt
      ~capture_dir
      ~binding
      ~meta
      ~cwd
      ~timeout_sec
      ~base_path
      ()
    |> Result.map (guest_route ~timeout_sec)
  | (No_factory | Remote_ssh_profile), Remote_ssh ->
    (* Host identity projection is deliberately absent: the remote shim
       synthesizes its own minimal environment. The Keeper's secret env the
       endpoint lists rides with each command
       ([Keeper_sandbox_shell_ir_target.ssh_target]). *)
    (match endpoint with
     | None ->
       Error
         (Keeper_sandbox_shell_ir_target.target_error
            ~class_:Tool_result.Dependency_unavailable
            "remote_ssh_endpoint_unavailable")
     | Some endpoint ->
       Keeper_sandbox_shell_ir_target.ssh_target
         ~endpoint
         ~capture_dir
         ~on_receipt
         ~access:(access_of_intent intent)
         ~base_path
         ~meta
         ~timeout_sec
         ()
       |> Result.map (ssh_route ~network_mode endpoint))
  | No_factory, (Docker | Micro_vm) ->
    Error
      (Keeper_sandbox_shell_ir_target.target_error
         ~class_:Tool_result.Runtime_failure
         "typed Shell IR guest dispatch requires a turn sandbox factory (no factory provided)")
  | Remote_ssh_profile, (Docker | Micro_vm) ->
    Error
      (Keeper_sandbox_shell_ir_target.profile_contract_mismatch
         ~expected:declared
         ~actual:Remote_ssh)
;;

let location_fields ~remote_workspace_root ~config ~meta ~args ~cwd =
  [ ( "execution_location"
    , Keeper_sandbox_repo_path.execution_location_json
        ~remote_workspace_root
        ~config
        ~meta
        ~args
        ~cwd )
  ]
;;

(* [Host] and [Delegated] are unreachable: every profile a Keeper may declare
   builds a guest or SSH target, and a delegated stage is labelled where the
   delegation is minted. *)
let remote_workspace_root route =
  match route.target with
  | Masc_exec.Sandbox_target.Micro_vm { workspace_root; _ } -> Some workspace_root
  | Masc_exec.Sandbox_target.Ssh { endpoint; _ } -> Some endpoint.workspace_root
  | Masc_exec.Sandbox_target.Host
  | Masc_exec.Sandbox_target.Docker _
  | Masc_exec.Sandbox_target.Delegated _ -> None
;;

let target_label route =
  match route.target with
  | Masc_exec.Sandbox_target.Host -> "host"
  | Masc_exec.Sandbox_target.Docker { image; _ } -> "docker:" ^ image
  | Masc_exec.Sandbox_target.Micro_vm { image; _ } -> "microvm:" ^ image
  | Masc_exec.Sandbox_target.Ssh { endpoint; _ } -> "ssh:" ^ endpoint.host
  | Masc_exec.Sandbox_target.Delegated _ -> "delegated"
;;

let secret_files_for_source ~source ~observed ~prepare =
  match source with
  | Keeper_gate.Observed_in_box _ -> Ok (observed ())
  | Keeper_gate.One_shot_resolution _
  | Keeper_gate.Exact_always_rule _
  | Keeper_gate.Keeper_always_allow
  | Keeper_gate.Workspace_always_allow
  | Keeper_gate.Readonly_sandbox
  | Keeper_gate.Local_output
  | Keeper_gate.Judged_by_cable _ -> prepare ()
;;
