module Superseded = Keeper_superseded_docker_containers

type t =
  { config : Workspace.config
  ; sweeping : bool Atomic.t
  ; warned : string list Atomic.t
      (** The warnings of the last pass. Only the running pass writes it. *)
  }

let create ~config =
  { config; sweeping = Atomic.make false; warned = Atomic.make [] }
;;

let docker_cli_available () =
  match Keeper_sandbox_runtime.docker_command_argv () with
  | [] -> false
  | cli :: _ -> Executable_path.command_available cli
;;

let warn_once t warnings =
  let before = Atomic.exchange t.warned warnings in
  List.iter
    (fun warning ->
       if not (List.exists (String.equal warning) before) then Log.Server.warn "%s" warning)
    warnings
;;

let sweep t =
  let timeout_sec =
    Env_config_sandbox.Shell_timeout.timeout_sec
      ~bucket:Env_config_sandbox.Shell_timeout.Cleanup_rm
      ()
  in
  match Superseded.sweep ~config:t.config ~timeout_sec with
  | Error detail -> warn_once t [ "superseded Docker containers were not checked: " ^ detail ]
  | Ok { removed; in_use; failures } ->
    List.iter
      (fun name ->
         Log.Server.info "removed Docker container %s: its Keeper's settings changed" name)
      removed;
    List.iter
      (fun name ->
         Log.Server.debug "Docker container %s is superseded and still in use" name)
      in_use;
    warn_once
      t
      (List.map
         (fun ({ container_name; detail } : Superseded.failure) ->
            Printf.sprintf
              "Docker container %s could not be checked or removed after its Keeper's settings: %s"
              container_name
              detail)
         failures)
;;

let pulse ~sw t =
  if docker_cli_available () && Atomic.compare_and_set t.sweeping false true
  then
    Server_bootstrap_loops_fiber.fork_logged_fiber
      ~sw
      ~on_error:
        (Server_bootstrap_loops_fiber.log_server_step_failure
           "maintenance"
           "superseded_docker_containers")
      (fun () ->
         Fun.protect ~finally:(fun () -> Atomic.set t.sweeping false) (fun () -> sweep t))
;;
