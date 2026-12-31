open Keeper_meta_contract
open Keeper_turn_sandbox_runtime_registry
open Keeper_turn_sandbox_runtime_record
open Keeper_turn_sandbox_runtime_run_argv
open Keeper_turn_sandbox_runtime_container
open Keeper_turn_sandbox_runtime_start_failure
open Keeper_turn_sandbox_runtime_process_bound
open Keeper_turn_sandbox_runtime_apple

let start_microvm_container ?timeout_sec t =
  let result = match microvm_backend_of t with
    | Error detail -> record_microvm_start t (Error (Backend_unresolved detail))
    | Ok Keeper_microvm_backend.Apple_container ->
      let timeout_sec = match timeout_sec with
        | Some seconds -> seconds
        | None -> Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io () in
      with_apple_lifecycle_scope ~keeper_name:t.meta.name ~unavailable:Runtime_context_unavailable
        (fun ~fs ~scope ->
          record_microvm_start t (start_apple_microvm_container ~fs ~scope ~timeout_sec t))
    | Ok Keeper_microvm_backend.Firecracker ->
      let timeout_sec = Option.value timeout_sec
          ~default:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()) in
      with_microvm_lifecycle_lock ~keeper_name:t.meta.name ~operation:"firecracker_start"
        (fun () ->
          record_microvm_start t (Keeper_turn_sandbox_runtime_firecracker.start ~timeout_sec t))
    | Ok (Keeper_microvm_backend.Nerdctl_kata | Keeper_microvm_backend.Microsandbox) ->
      with_microvm_lifecycle_lock ~keeper_name:t.meta.name ~operation:"start_adopt"
        (fun () -> record_microvm_start t (start_process_bound_microvm_container ?timeout_sec t)) in
  Result.map_error microvm_start_failure_cause result
;;

(* One Docker name can be reached through several turn handles. Share only
   the overlapping probe/start, including a reported failure. A later caller
   always asks the daemon again. The registry mutex never spans Docker I/O. *)
module Docker_start = struct
  type phase =
    | Pending
    | Settled of (unit, github_identity_preparation_error) result
    | Interrupted

  type attempt = { lock : Cross_context_mutex.t; mutable phase : phase }

  let registry = Stdlib.Mutex.create ()
  let starts : (string, attempt) Hashtbl.t = Hashtbl.create 0

  let reserve name =
    Stdlib.Mutex.protect registry (fun () ->
      match Hashtbl.find_opt starts name with
      | Some attempt -> attempt
      | None ->
        let attempt = { lock = Cross_context_mutex.create (); phase = Pending } in
        Hashtbl.add starts name attempt;
        attempt)

  let finish name attempt phase =
    attempt.phase <- phase;
    Stdlib.Mutex.protect registry (fun () -> Hashtbl.remove starts name)
  ;;

  let rec share name prepare =
    let attempt = reserve name in
    let finish = finish name attempt in
    let participate () =
      match attempt.phase with
      | Settled result -> Some result
      | Interrupted -> None
      | Pending ->
        (match prepare () with
         | result -> finish (Settled result); Some result
         | exception exn ->
           let bt = Printexc.get_raw_backtrace () in
           finish Interrupted;
           Printexc.raise_with_backtrace exn bt)
    in
    match Cross_context_mutex.with_lock attempt.lock participate with
    | Some result -> result
    (* A cancelled starter has no answer for another caller. Rejoin by name
       so the next probe also sees a container that started meanwhile. *)
    | None -> share name prepare
  ;;

  (* Runs [work] while no start of this name runs. A start that arrives
     meanwhile waits and then asks the daemon again, as after a cancelled
     starter. [None]: a start has the name now. *)
  let between_starts name work =
    let attempt = { lock = Cross_context_mutex.create (); phase = Pending } in
    let reserved =
      Stdlib.Mutex.protect registry (fun () ->
        if Hashtbl.mem starts name
        then false
        else (
          Hashtbl.add starts name attempt;
          true))
    in
    if not reserved
    then None
    else
      Cross_context_mutex.with_lock attempt.lock (fun () ->
        match attempt.phase with
        | Settled _ | Interrupted -> None
        | Pending ->
          Fun.protect
            ~finally:(fun () -> finish name attempt Interrupted)
            (fun () -> Some (work ())))
  ;;
end

type docker_removal =
  | In_use
  | Removed
  | Not_removed of string

(* A runtime holds the name before it asks for the start, so a start is
   either seen here as a hold or waits until the removal is over and then
   finds no container. *)
let remove_docker_container_unless_used ~timeout_sec ~container_name ~container_id =
  let unless_held () =
    if Keeper_docker_container_holds.is_held container_name
    then In_use
    else (
      let result =
        Keeper_sandbox_runtime.remove_containers_by_ids
          ~container_ids:[ container_id ]
          ~timeout_sec
      in
      match result.errors with
      | [] -> Removed
      | errors -> Not_removed (String.concat "; " errors))
  in
  Option.value (Docker_start.between_starts container_name unless_held) ~default:In_use
;;

let prepare_docker ?timeout_sec ~(launch : Keeper_sandbox_docker_launch.t) ~container_name (t : t) =
  let image = launch.image in
  (* Only the two refusals of the GitHub identity below blame the Keeper's
     login; every other failure is the container's. *)
  let sandbox_failed detail = Error (Sandbox_unavailable detail) in
  let probe_state ?retry_present_timeout () =
    Keeper_sandbox_runtime.probe_container_state_optional
      ~container_name
      ?timeout_sec
      ?retry_present_timeout
      ()
  in
  let adopt_running () =
    (* The mount is the live config directory, so a login that happened while
       no turn was watching only needs the derived gitconfig rewritten; the
       env baked at creation keeps pointing at the same file. A malformed
       identity state is a typed error here exactly as it is at creation. *)
    match
      Keeper_github_identity.refresh_git_credential_config
        ~config:t.config
        ~keeper_name:t.meta.name
    with
    | Error err ->
      Error
        (Identity_unavailable
           ("docker_container_adopt_failed: github_identity_invalid: " ^ err))
    | Ok _has_git_wiring -> Ok ()
  in
  (* Only creation needs image preflight and the live projections. *)
  let create () =
    (
      match
        Keeper_sandbox_runtime.ensure_keeper_sandbox_image_present_with_class_optional
          ~image
          ?timeout_sec
          ()
      with
      | Error failure ->
        sandbox_failed (Keeper_sandbox_runtime.image_preflight_start_error failure)
      | Ok () ->
        match
          Keeper_sandbox_runtime.ensure_keeper_sandbox_runtime_optional
            ?timeout_sec ()
        with
        | Error detail -> sandbox_failed detail
        | Ok seccomp_args ->
        match Keeper_sandbox_runtime.docker_network_args t.network_mode with
        | Error msg -> sandbox_failed msg
        | Ok (network_args, network_label) ->
        (match
           Keeper_sandbox_runtime.docker_user_identity_mount_args
             ~base_path:t.config.base_path
             ~uid:t.uid
             ~gid:t.gid
         with
         | Error detail -> sandbox_failed detail
         | Ok identity_mounts ->
         (match
            Keeper_secret_projection.docker_args_for_keeper
              ~base_path:t.config.base_path
              ~keeper_name:t.meta.name
              ~container_name
              ()
          with
          | Error err ->
            sandbox_failed ("docker_container_start_failed: secret_projection: " ^ err)
          | Ok secret_projection ->
           Eio_guard.protect
             ~finally:secret_projection.cleanup
             (fun () ->
               (match
                  Keeper_github_identity.docker_args_persistent
                    ~config:t.config
                    ~keeper_name:t.meta.name
                    ~container_masc_dir:
                      Keeper_sandbox_runtime_setup.container_masc_dir
                with
                | Error err ->
                  Error
                    (Identity_unavailable
                       ("docker_container_start_failed: github_identity_invalid: "
                        ^ err))
                | Ok github_identity_args ->
              (* No [--rm]: the container outlives the turn, and auto-remove
                 on stop would destroy state a later turn expects to adopt.
                 Removal is the keeper's teardown, not the daemon's. *)
              Keeper_sandbox_runtime_setup.refuse_real_daemon_under_test
                ~what:"start a persistent container";
              let argv =
                Keeper_sandbox_runtime.docker_command_argv ()
                @ [ "run"; "-d"; "--name"; container_name ]
                @ Keeper_sandbox_runtime.docker_run_pull_never_args ()
                @ Keeper_sandbox_runtime.docker_label_args
                    ~base_path:t.config.base_path
                    ~keeper_name:t.meta.name
                    ~container_kind:Keeper_sandbox_runtime.persistent_container_kind
                    ~network_label
                    ()
                @ [ "--user"; Printf.sprintf "%d:%d" t.uid t.gid ]
                @ Keeper_sandbox_runtime.docker_sandbox_env_args
                    ~base_path:t.config.base_path
                @ launch.resource_args
                @ Env_config_sandbox.Hardening.read_only_rootfs_args
                @ [ "--cap-drop=ALL"
                  ; "--security-opt"
                  ; "no-new-privileges"
                  ]
                @ seccomp_args
                @ [ "-v"
                  ; t.host_root ^ ":" ^ t.container_root ^ ":rw"
                  ; "--workdir"
                  ; t.container_root
                  ]
                @ Keeper_sandbox_runtime.docker_workspace_state_mount_args
                    ~base_path:t.config.base_path
                @ secret_projection.docker_args
                @ github_identity_args
                @ identity_mounts
                @ network_args
                @ [ image; "tail"; "-f"; "/dev/null" ]
              in
              let st, out = run_argv_with_status ?timeout_sec argv in
              match st with
              | Unix.WEXITED 0 ->
                (* The same probe the start began with. A run that exits 0
                   made the container; only this probe says whether its
                   process is still up. *)
                (match probe_state ~retry_present_timeout:true () with
                 | Ok Keeper_sandbox_runtime.Docker_container_running -> Ok ()
                 | Ok Keeper_sandbox_runtime.Docker_container_stopped ->
                   (* The process the run started has already ended, so no
                      exec can run in this container. The start fails here,
                      where the cause is known, instead of as the exit status
                      of the first command. t.state stays Not_started and the
                      container is kept: the next start finds the stable name
                      stopped and resumes it. *)
                   sandbox_failed
                     (Printf.sprintf
                        "docker_container_stopped_after_run: docker run exited 0 \
                         and %s is not running"
                        container_name)
                 | Ok Keeper_sandbox_runtime.Docker_container_absent ->
                   (* The daemon does not list the container its run reported.
                      t.state stays Not_started, so the name is removed here,
                      best effort, rather than left for nothing to reclaim. *)
                   let rm_argv =
                     Keeper_sandbox_runtime.docker_remove_argv container_name
                   in
                   let _rm_st, _rm_out =
                     run_argv_with_status ?timeout_sec rm_argv
                   in
                   sandbox_failed
                     (Printf.sprintf
                        "docker_container_absent_after_run: docker run exited 0 \
                         and the daemon does not list %s"
                        container_name)
                 | Error probe_error ->
                   (* The daemon could not be asked. The container this run
                      made may be up, so it is not removed: the next start
                      probes the stable name again and adopts it. *)
                   sandbox_failed
                     (Printf.sprintf
                        "docker_container_state_unknown_after_run: %s"
                        (Exec_policy.truncate_for_log probe_error)))
              | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
                (match probe_state () with
                 | Ok Keeper_sandbox_runtime.Docker_container_running ->
                   (* Another turn or server of this keeper booted the shared
                      name between the absent probe and this run; the run's
                      name loss is the winner's, and this call adopts the
                      winner. *)
                   adopt_running ()
                 | ( Ok
                       ( Keeper_sandbox_runtime.Docker_container_stopped
                       | Keeper_sandbox_runtime.Docker_container_absent )
                   | Error _ ) as container_state ->
                   sandbox_failed
                     (Keeper_sandbox_exec_failure.docker_run_failure_message
                        ~prefix:"docker_container_start_failed"
                        ~base_path_hash:
                          (Keeper_sandbox_runtime.base_path_hash t.config.base_path)
                        ~keeper_name:t.meta.name
                        ~container_kind:
                          Keeper_sandbox_runtime.persistent_container_kind
                        ~network_label
                        ~image
                        ~status:st
                        ~container_state
                        ~output:out
                        ())))))))
  in
  match probe_state () with
  | Ok Keeper_sandbox_runtime.Docker_container_running -> adopt_running ()
  | Error probe_error ->
    sandbox_failed
      (Printf.sprintf
         "docker_container_probe_failed: %s"
         (Exec_policy.truncate_for_log probe_error))
  | Ok Keeper_sandbox_runtime.Docker_container_stopped ->
    (* The CLI can lose its reply after the daemon starts the process.
       A failed start is never authority to remove the old container. *)
    let start_argv =
      Keeper_sandbox_runtime.docker_command_argv ()
      @ [ "start"; container_name ]
    in
    let start_st, start_out =
      run_argv_with_status ?timeout_sec start_argv
    in
    let refused reason =
      let command =
        Keeper_sandbox_exec_failure.payload_failure_message
          ~prefix:"docker start" ~status:start_st ~stderr:start_out
      in
      sandbox_failed (reason ^ ". " ^ command)
    in
    (match probe_state () with
     | Ok Keeper_sandbox_runtime.Docker_container_running -> adopt_running ()
     | Ok Keeper_sandbox_runtime.Docker_container_stopped ->
       refused
         (Printf.sprintf
            "docker_container_stopped_after_start: %s is not running. Its configuration was retained. \
             If the existing container cannot be restarted, an operator can remove this Keeper's \
             containers with masc_keeper_sandbox_stop (name=%S, container_kind=all) and retry \
             to create one with the current configuration"
            container_name t.meta.name)
     | Ok Keeper_sandbox_runtime.Docker_container_absent ->
       (* A rejected start of a name that vanished can follow the normal
          creation path. An accepted start that disappeared is itself a
          failure to report, just like a missing container after [run]. *)
       (match start_st with
        | Unix.WEXITED 0 ->
          refused ("docker_container_absent_after_start: the daemon does not list " ^ container_name)
        | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> create ())
     | Error probe_error ->
       let detail = Exec_policy.truncate_for_log (Observability_redact.redact_text probe_error) in
       refused ("docker_container_state_unknown_after_start: " ^ detail))
  | Ok Keeper_sandbox_runtime.Docker_container_absent -> create ()
;;

let start_container ?timeout_sec (t : t) =
  match t.launch with
  | Microvm_image _ -> start_microvm_container ?timeout_sec t
  | Launch_unavailable error -> Error (Sandbox_unavailable (image_unresolved_message error))
  | Docker_launch launch ->
    let container_name = docker_container_name t ~launch in
    Keeper_docker_container_holds.hold t.docker_holds container_name;
    Docker_start.share container_name (fun () ->
      prepare_docker ?timeout_sec ~launch ~container_name t)
    |> Result.map (fun () ->
      set_state t (Running { container_name });
      container_name)
;;

let ensure_started_with_cause ?(validate_running = false) ?timeout_sec (t : t) =
  match get_state t with
  | Running { container_name }
    when is_microvm t && t.meta.microvm_backend = Some Keeper_microvm_backend.Firecracker ->
    let timeout_sec = Option.value timeout_sec
        ~default:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()) in
    with_microvm_lifecycle_lock ~keeper_name:t.meta.name ~operation:"firecracker_resume"
      (fun () ->
        record_microvm_start t
          (Keeper_turn_sandbox_runtime_firecracker.resume ~timeout_sec t ~container_name))
    |> Result.map_error microvm_start_failure_cause
  | Running { container_name } ->
    if not validate_running
    then Ok container_name
    else (
      (* Validation is asked for only by the Docker exec entrypoints, after
         [docker_exec_only] has refused a microvm runtime. *)
      match inspect_container_running ?timeout_sec container_name with
      | Ok () -> Ok container_name
      | Error _ ->
        set_state t Not_started;
        start_container ?timeout_sec t)
  | Not_started -> start_container ?timeout_sec t
;;

(* The exec entrypoints report every start failure as one message. Only the
   identity preparation reads which side failed. *)
let ensure_started ?validate_running ?timeout_sec (t : t) =
  Result.map_error github_identity_preparation_error_message
    (ensure_started_with_cause ?validate_running ?timeout_sec t)
;;
