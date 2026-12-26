(* Sandbox target helpers for typed Shell IR dispatch. *)

open Keeper_meta_contract
open Keeper_types_profile

type target_error =
  { message : string
  ; fields : (string * Yojson.Safe.t) list
  ; class_ : Tool_result.tool_failure_class
  }

type observe_route =
  | Boxed of
      { target : Masc_exec.Sandbox_target.t
      ; run : Keeper_types_profile_sandbox.observation_run
      }
  | No_box of string

type guest_dispatch =
  { target : Masc_exec.Sandbox_target.t
  ; runtime : Keeper_turn_sandbox_runtime.t
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; microvm_backend : Keeper_microvm_backend.t option
  ; observe_route : unit -> observe_route
  }

type ssh_dispatch =
  { target : Masc_exec.Sandbox_target.t
  ; observe_route : unit -> observe_route
  }

type guest_profile =
  | Docker_guest
  | Micro_vm_guest

let target_error ?(fields = []) ~class_ message =
  { message; fields; class_ }
;;

let profile_label = Keeper_types_profile_sandbox.sandbox_profile_to_string

let profile_contract_mismatch ~expected ~actual =
  let expected_label = profile_label expected in
  let actual_label = profile_label actual in
  target_error
    ~class_:Tool_result.Policy_rejection
    ~fields:
      [ "code", `String "sandbox_profile_contract_mismatch"
      ; "expected_sandbox_profile", `String expected_label
      ; "factory_sandbox_profile", `String actual_label
      ]
    (Printf.sprintf
       "sandbox profile contract mismatch: caller expected %s but the turn factory froze %s"
       expected_label
       actual_label)
;;

let command_folder ~base_path ~keeper_name ~(target : Masc_exec.Sandbox_target.t) cwd =
  let below ~lane remote_workspace_root =
    Keeper_remote_path.host_to_remote ~lane ~base_path ~remote_workspace_root
      ~keeper:keeper_name cwd
  in
  match target with
  | Masc_exec.Sandbox_target.Ssh { endpoint; _ } ->
    below ~lane:Keeper_remote_path.Ssh_endpoint endpoint.workspace_root
  | Micro_vm { workspace_root; _ } ->
    below ~lane:Keeper_remote_path.Microvm_guest workspace_root
  | Host | Docker _ | Delegated _ -> Ok cwd
;;

(* The Docker guest mounts the keeper's tree, so a stage runs by [docker exec]
   with the host cwd mapped to its guest spelling. Both runners start the
   container on first use rather than at target construction. *)
let docker_runners ?capture_dir ~runtime ~timeout_sec ~cwd () =
  let module Target = Masc_exec.Sandbox_target in
  let unavailable reason =
    Target.Transport_failed
      { failure = Lane_unavailable; reason; stdout = ""; stderr = reason; output_files = None }
  in
  let unsupported_env () =
    unavailable "typed Shell IR guest dispatch does not support env yet"
  in
  let outcome ~output_files (completion, stdout, stderr) =
    match completion with
    | Process_eio.Child_status status ->
      Target.Ran { status; stdout; stderr; output_files }
    | Process_eio.Deadline_expired origin ->
      Target.Transport_failed
        { failure = Runner_deadline origin
        ; reason = "Docker runner deadline during " ^ Timeout_origin.to_label origin
        ; stdout; stderr; output_files
        }
    | Process_eio.Runner_failed ->
      Target.Transport_failed
        { failure = Lane_unavailable; reason = stderr; stdout; stderr; output_files }
  in
  let runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env ~cwd:stage_cwd =
    if Array.length env > 0 then unsupported_env ()
    else
      match
        Keeper_turn_sandbox_runtime.run_exec_observed
          ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ~timeout_sec ?capture_dir
          runtime ~cwd:(Option.value stage_cwd ~default:cwd) ~command_argv:argv
      with
      | Ok (completion, stdout, stderr, output_files) ->
        outcome ~output_files (completion, stdout, stderr)
      | Error reason -> unavailable reason
  in
  let pipeline_runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~stages =
    if List.exists (fun (stage : Target.pipeline_stage) -> Array.length stage.env > 0) stages
    then unsupported_env ()
    else
      let stages =
        List.map
          (fun (stage : Target.pipeline_stage) ->
            { Keeper_turn_sandbox_runtime.command_argv = stage.argv; cwd = stage.cwd })
          stages
      in
      match
        Keeper_turn_sandbox_runtime.run_exec_pipeline_observed
          ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ~timeout_sec runtime ~cwd ~stages
      with
      | Ok observed -> outcome ~output_files:None observed
      | Error reason -> unavailable reason
  in
  runner, pipeline_runner
;;

(* A microvm guest's tree is on the work volume, so a stage
   travels the remote lane: the framed request reaches the guest's shim over
   [container exec], in the folder [command_folder] named for the guest. The
   endpoint is acquired per call, which is what boots the guest on first use
   and re-boots one that went away; a boot that fails is the stage's failure,
   as a Docker container that will not start is. No pipeline runner, as for an
   OpenSSH endpoint: the shim runs one command per connection. *)
let microvm_runner ?capture_dir ?on_receipt ~runtime ~timeout_sec () =
  fun ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env ~cwd ->
    match Keeper_sandbox_remote_lane.microvm_endpoint ~timeout_sec runtime with
    | Error err ->
      Option.iter
        (fun notify ->
          notify (Keeper_sandbox_remote.Execution_unavailable Request_not_sent))
        on_receipt;
      Masc_exec.Sandbox_target.Transport_failed
        { failure = Masc_exec.Sandbox_target.Lane_unavailable; output_files = None; reason = err; stdout = ""; stderr = err }
    | Ok endpoint ->
      Keeper_sandbox_remote.runner ?capture_dir ?on_receipt ~timeout_sec endpoint
        ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env ~cwd
;;

let protocol_mode_of_run = function
  | Keeper_types_profile_sandbox.Observe -> Exec_ssh_protocol.Observe
  | Keeper_types_profile_sandbox.Guest_local -> Exec_ssh_protocol.Guest_local
;;

(* Read at the moment the route is resolved, as [remote_endpoint] is
   ({!Keeper_sandbox_ssh.resolve_endpoint}), rather than carried on keeper
   meta: the switch is TOML-owned, and meta has a constructor at every site
   that would have to learn a field no dispatch reads. *)
let observation_run_for ~base_path ~keeper_name =
  match
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path
      keeper_name
  with
  | Ok defaults ->
    Ok
      (Option.value
         defaults.observation_run
         ~default:Keeper_types_profile_sandbox.default_observation_run)
  | Error error -> Error (Keeper_types_profile.keeper_toml_load_error_to_string error)
;;

(* The box for one endpoint: the same transport, with the request
   asking the shim for the box the keeper TOML chose. Built only after the
   shim has said it can build one, so a runner here never asks a shim that
   would refuse; a shim that predates the box, or a host without Landlock,
   is a [No_box] with the endpoint named, and the request keeps the judge.

   [Guest_local] lets writes land inside the guest. A microVM volume may be
   shared across workspaces, so this route is unavailable until ownership can
   be verified. On an OpenSSH endpoint it is the account's home, which is
   the keeper's alone only when
   the operator has said so in runtime.toml ([private_home = true]); without
   that declaration the request keeps the judge rather than writing where
   someone else may also live.

   [Observe] reads where it likes and writes nowhere, and what it reads
   comes back as the request's result without the judge. On a disposable
   guest that is the guest alone. On an OpenSSH endpoint the box reads the
   whole account, and the Keepers of one endpoint share the account: the
   token of the Keeper next door is a file like any other. So Observe asks
   for [private_home = true] too. Without it the request keeps the judge and
   runs as Effect once allowed, in the Effect box, which refuses the
   neighbour by path (RFC effect-mode-stays-inside-the-keeper-root). *)
let observe_route_for_endpoint ?capture_dir ?on_receipt ~run ~timeout_sec ~target_of_runner
      endpoint =
  match run, Keeper_sandbox_remote.transport endpoint with
  | ( Keeper_types_profile_sandbox.Guest_local
    , Keeper_sandbox_remote.Openssh { endpoint = declared; _ } )
    when not declared.Exec_ssh_endpoint.private_home ->
    No_box
      (Printf.sprintf
         "remote_ssh_guest_local_requires_private_home: the keeper asks \
          observation_run = \"guest_local\", but endpoint %s does not declare \
          private_home = true; a guest_local box writes inside the account, and \
          the operator has not said the account is this keeper's alone"
         declared.Exec_ssh_endpoint.name)
  | ( Keeper_types_profile_sandbox.Observe
    , Keeper_sandbox_remote.Openssh { endpoint = declared; _ } )
    when not declared.Exec_ssh_endpoint.private_home ->
    No_box
      (Printf.sprintf
         "remote_ssh_observe_requires_private_home: the keeper asks \
          observation_run = \"observe\", but endpoint %s does not declare \
          private_home = true; an observe box reads the whole account and returns \
          what it reads without the judge, and the operator has not said the \
          account is this keeper's alone"
         declared.Exec_ssh_endpoint.name)
  | Keeper_types_profile_sandbox.Guest_local, Keeper_sandbox_remote.Docker_exec _ ->
    No_box "docker_guest_local_unavailable: Docker mounts may write through to the host; Observe is required"
  | Keeper_types_profile_sandbox.Guest_local, Keeper_sandbox_remote.Microvm _ ->
    No_box Keeper_sandbox_remote.microvm_guest_local_unavailable_reason
  | Keeper_types_profile_sandbox.Observe, Keeper_sandbox_remote.Docker_exec _
  | Keeper_types_profile_sandbox.Observe, Keeper_sandbox_remote.Microvm _
  | ( (Keeper_types_profile_sandbox.Observe | Keeper_types_profile_sandbox.Guest_local)
    , Keeper_sandbox_remote.Openssh _ ) ->
    if Keeper_sandbox_remote.observe_supported endpoint
    then
      Boxed
        { target =
            target_of_runner
              (Keeper_sandbox_remote.runner
                 ?capture_dir
                 ?on_receipt
                 ~mode:(protocol_mode_of_run run)
                 ~timeout_sec
                 endpoint)
        ; run
        }
    else
      No_box
        (Printf.sprintf
           "%s_observe_unsupported: the shim at endpoint %s advertises no observe capability"
           (Keeper_sandbox_remote.lane_prefix (Keeper_sandbox_remote.transport endpoint))
           (Keeper_sandbox_remote.name endpoint))
;;

let docker_has_no_box =
  "docker_observe_unsupported: a Docker guest runs no masc-exec-shim, and the box is the shim's"
;;

let guest_target
      ~(binding : Keeper_sandbox_factory.runtime_binding)
      ~(meta : keeper_meta)
      ~cwd
      ~timeout_sec
      ~base_path
      ?capture_dir
      ?on_receipt
      ()
  =
  let sandbox_profile, guest_profile =
    match binding.guest_profile with
    | Keeper_sandbox_factory.Docker_guest -> Docker, Docker_guest
    | Keeper_sandbox_factory.Micro_vm_guest -> Micro_vm, Micro_vm_guest
  in
  if sandbox_profile <> meta.sandbox_profile
  then
    Error
      (profile_contract_mismatch
         ~expected:meta.sandbox_profile
         ~actual:sandbox_profile)
  else
    match binding.image with
    | Error error ->
      Error
        (target_error ~class_:Tool_result.Dependency_unavailable
           (Keeper_turn_sandbox_runtime.image_unresolved_message error))
    | Ok image ->
    let runtime = binding.runtime in
    let target, observe_route =
      match guest_profile with
      | Docker_guest ->
        let runner, pipeline_runner =
          docker_runners ?capture_dir ~runtime ~timeout_sec ~cwd ()
        in
        ( Masc_exec.Sandbox_target.docker ~image ~runner ~pipeline_runner ()
        , fun () -> No_box docker_has_no_box )
      | Micro_vm_guest ->
        let workspace_root = Keeper_sandbox_microvm.keeper_work_root ~keeper_name:meta.name in
        ( Masc_exec.Sandbox_target.micro_vm
            ~image
            ~workspace_root
            ~runner:(microvm_runner ?capture_dir ?on_receipt ~runtime ~timeout_sec ())
            ()
        , fun () ->
            match observation_run_for ~base_path ~keeper_name:meta.name with
            | Error reason -> No_box reason
            | Ok Keeper_types_profile_sandbox.Guest_local ->
              No_box Keeper_sandbox_remote.microvm_guest_local_unavailable_reason
            | Ok Keeper_types_profile_sandbox.Observe ->
              (match Keeper_sandbox_remote_lane.microvm_endpoint ~timeout_sec runtime with
               | Error err -> No_box err
               | Ok endpoint ->
                 observe_route_for_endpoint
                   ?capture_dir
                   ?on_receipt
                   ~run:Keeper_types_profile_sandbox.Observe
                   ~timeout_sec
                   ~target_of_runner:(fun runner ->
                     Masc_exec.Sandbox_target.micro_vm ~image ~workspace_root ~runner ())
                   endpoint) )
    in
    Ok
      { target
      ; runtime
      ; sandbox_profile
      ; network_mode = binding.network_mode
      ; microvm_backend = binding.microvm_backend
      ; observe_route
      }
;;

let ssh_target ~(endpoint : Exec_ssh_endpoint.t) ~base_path ~meta ~timeout_sec ?ssh_bin
    ?capture_dir ?on_receipt ?(access = Keeper_sandbox_remote.Read_write) () =
    let unavailable ?(fields = []) message =
      Error
        (target_error ~class_:Tool_result.Dependency_unavailable
           ~fields:
             ([ "requested_sandbox", `String "remote_ssh"
              ; "remote_endpoint", `String endpoint.name
              ]
              @ fields)
           message)
    in
    (match
       Keeper_sandbox_ssh.create ?ssh_bin ~base_path ~keeper_name:meta.name
         ~endpoint ()
     with
     | Error message -> unavailable message
     | Ok ssh ->
       (* A Keeper's secrets are read here, for its own commands, and not in
          [Keeper_sandbox_ssh.create]: cleanup, the GitHub login lane and
          bootstrap build the same endpoint and need none of them. *)
       let readiness =
         match
           Keeper_sandbox_ssh.secret_env_for_keeper ~base_path
             ~keeper_name:meta.name ~endpoint
         with
         | Error message -> unavailable message
         | Ok secret_env ->
           if Env_config_sandbox.Preflight.enabled ()
           then
             (match Keeper_sandbox_remote.check_preflight ~access ssh with
              | Ok () -> Ok secret_env
              | Error failure ->
                unavailable
                  ~fields:
                    [ "preflight", `String (Keeper_sandbox_remote.preflight_failure_name failure) ]
                  (Keeper_sandbox_remote.preflight_failure_text failure))
           else Ok secret_env
       in
       (match readiness with
        | Error _ as error -> error
        | Ok secret_env ->
          let runner =
            Keeper_sandbox_ssh.with_secret_env secret_env
              (Keeper_sandbox_remote.runner ?capture_dir ?on_receipt ~timeout_sec ssh)
          in
          let sandbox_endpoint =
            Keeper_sandbox_ssh.sandbox_endpoint ~base_path
              ~workspace_root:(Keeper_sandbox_remote.workspace_root ssh) endpoint
          in
          Ok
            { target =
                Masc_exec.Sandbox_target.ssh ~endpoint:sandbox_endpoint ~runner ()
            ; observe_route =
                (fun () ->
                  match observation_run_for ~base_path ~keeper_name:meta.name with
                  | Error reason -> No_box reason
                  | Ok run ->
                    observe_route_for_endpoint
                      ?capture_dir
                      ?on_receipt
                      ~run
                      ~timeout_sec
                      ~target_of_runner:(fun runner ->
                        Masc_exec.Sandbox_target.ssh ~endpoint:sandbox_endpoint
                          ~runner:(Keeper_sandbox_ssh.with_secret_env secret_env runner)
                          ())
                      ssh)
            }))
;;
