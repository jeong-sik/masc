open Keeper_meta_contract
open Keeper_types_profile
open Keeper_turn_sandbox_runtime_registry
open Keeper_turn_sandbox_runtime_boot

type state =
  | Not_started
  | Running of { container_name : string }

type launch =
  | Docker_launch of Keeper_sandbox_docker_launch.t
  | Microvm_image of (string, Keeper_sandbox_image_resolver.error) result
  | Launch_unavailable of Keeper_sandbox_image_resolver.error

type t =
  { config : Workspace.config
  ; meta : keeper_meta
  ; launch : launch
      (** All starts and retries in the turn use the same image and Docker limits. *)
  ; raw_host_root : string
  ; host_root : string
  ; container_root : string
  ; uid : int
  ; gid : int
  ; network_mode : network_mode
  ; state : state Atomic.t
  ; github_identity_snapshots : github_identity_snapshots Atomic.t
  ; docker_holds : Keeper_docker_container_holds.holder
  }

let get_state t = Atomic.get t.state
let set_state t state = Atomic.set t.state state

let rec update_github_identity_snapshots t update =
  let current = Atomic.get t.github_identity_snapshots in
  let updated = update current in
  if not (Atomic.compare_and_set t.github_identity_snapshots current updated)
  then update_github_identity_snapshots t update
;;

let bind_github_identity_snapshot t snapshot =
  update_github_identity_snapshots t (fun snapshots ->
    { snapshots with current = Some snapshot })
;;

let forget_github_identity_snapshots t =
  let (_ : github_identity_snapshots) =
    Atomic.exchange t.github_identity_snapshots no_github_identity_snapshots
  in
  ()
;;

(* Microvm only: the boot-time identity snapshot a guest holds for its
   lifetime. The persistent Docker container mounts the stable config
   directory instead and has no snapshots. *)
let github_identity_secret_files t =
  let snapshots = Atomic.get t.github_identity_snapshots in
  let snapshots =
    match snapshots.current with
    | None -> snapshots.retired
    | Some current -> current :: snapshots.retired
  in
  List.map (fun snapshot -> Filename.concat (identity_host_dir snapshot) "hosts.yml") snapshots
;;

let host_root t = t.host_root
let normalize_path path = Keeper_alerting_path.normalize_path_for_check_stripped path
let container_root_of_meta (meta : keeper_meta) =
  Keeper_sandbox.container_root meta.name
  |> Keeper_alerting_path.strip_trailing_slashes
;;

let select_launch (meta : keeper_meta) image =
  match meta.sandbox_profile, image with
  | Micro_vm, image -> Microvm_image image
  | Docker, Ok image ->
    Docker_launch (Keeper_sandbox_docker_launch.resolve ~image ~limits:meta.docker_limits)
  | (Docker | Remote_ssh), Error error -> Launch_unavailable error
  | Remote_ssh, Ok _ ->
    Launch_unavailable
      (Keeper_sandbox_image_resolver.No_image_store
         { keeper = meta.name; sandbox_profile = meta.sandbox_profile })
;;

let prepare_turn
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~image
  =
  let launch = select_launch meta image in
  fun ~network_mode ->
  let raw_host_root =
    Keeper_sandbox.host_root_abs_of_meta ~config meta
    |> Keeper_alerting_path.strip_trailing_slashes
  in
  { config
  ; meta
  ; launch
  ; raw_host_root
  ; host_root = raw_host_root |> normalize_path
  ; container_root = container_root_of_meta meta
  ; uid = Unix.getuid ()
  ; gid = Unix.getgid ()
  ; network_mode
  ; state = Atomic.make Not_started
  ; github_identity_snapshots = Atomic.make no_github_identity_snapshots
  ; docker_holds = Keeper_docker_container_holds.holder ()
  }
;;

let create ~config ~meta ~image ?(network_mode = Network_none) () =
  prepare_turn ~config ~meta ~image ~network_mode
;;

(* A Keeper whose image cannot be resolved starts no container. The catalog's
   reason carries the commands that fix it. *)
let image_unresolved_message error =
  "sandbox_image_unresolved: " ^ Keeper_sandbox_image_resolver.error_to_string error
;;

let image t =
  match t.launch with
  | Docker_launch launch -> Ok launch.image
  | Microvm_image image -> image
  | Launch_unavailable error -> Error error
;;

(* One container per keeper configuration, not per turn: the name is stable, an already
   running container is adopted instead of created (amortising the container
   start and image preflight across turns), and turn cleanup leaves
   it running. State accumulated inside the container between turns belongs
   to the same keeper. Teardown is [teardown_keeper_sandbox_by_name], which
   shutdown finalization runs after the registry unregister succeeds -- the
   one point that knows the keeper is gone for good rather than between
   turns.

   The Docker network is part of the name because it is part of [docker run]:
   a keeper whose network changed must not adopt a container wired to the old
   one. The resolved image reference is also part of the
   coordinate: a newly promoted build must not adopt the old image. This
   distinguishes references, not mutations behind the same tag. The resource
   arguments belong to the same coordinate because starting a stopped guest
   retains its creation limits. The name also includes the host
   folder of the mounted account files: Docker looks the mounts of a container
   up again, by their names, each time it starts the container. An earlier
   version mounted those files from the tree that the Keeper writes, and what
   lies there now must not decide what such a start mounts. Its container has
   another name, so it is neither adopted nor started. Existing
   turn runtimes keep their cached container until that turn ends, and
   [Keeper_superseded_docker_containers] removes it after that. Teardown
   lists by label rather than by name and takes all that remain. *)
let docker_container_name (t : t) ~launch =
  Keeper_sandbox_container_name.make
    (Keeper_sandbox_container_name.Docker_persistent
       { keeper_name = t.meta.name
       ; network_mode = t.network_mode
       ; base_path = t.config.base_path
       ; launch
       ; user_identity_dir =
           Keeper_sandbox_runtime.docker_user_identity_dir
             ~base_path:t.config.base_path
             ~uid:t.uid
             ~gid:t.gid
       })
  |> Keeper_sandbox_container_name.to_string
;;

let resolved_image ~(config : Workspace.config) meta =
  Keeper_sandbox_image_resolver.for_keeper ~base_path:config.base_path meta
  |> Result.map (fun pinned -> pinned.Keeper_sandbox_image_catalog.reference)
;;

let next_docker_container_name ~config ~(meta : keeper_meta) =
  match meta.sandbox_profile with
  | Micro_vm | Remote_ssh -> Ok None
  | Docker ->
    let _profile, network_mode = Keeper_sandbox_runner.effective_sandbox_profile ~meta in
    let t = prepare_turn ~config ~meta ~image:(resolved_image ~config meta) ~network_mode in
    (match t.launch with
     | Docker_launch launch -> Ok (Some (docker_container_name t ~launch))
     | Microvm_image _ -> Ok None
     | Launch_unavailable error -> Error (image_unresolved_message error))
;;

module For_testing = struct
  let minimal_image = "masc-test-minimal:image"

  let create_minimal ~config ~meta ~state =
    { config
    ; meta
    ; launch = select_launch meta (Ok minimal_image)
    ; raw_host_root = ""
    ; host_root = ""
    ; container_root = ""
    ; uid = 0
    ; gid = 0
    ; network_mode = Network_none
    ; state = Atomic.make state
    ; github_identity_snapshots = Atomic.make no_github_identity_snapshots
    ; docker_holds = Keeper_docker_container_holds.holder ()
    }
  ;;

  let get_state = get_state

  let keeper_docker_container_name t =
    match t.launch with
    | Docker_launch launch -> docker_container_name t ~launch
    | Microvm_image _ -> invalid_arg "the turn uses a microVM"
    | Launch_unavailable error -> invalid_arg (image_unresolved_message error)
  let microvm_adoption = microvm_adoption
  let microvm_boot_nameserver = microvm_boot_nameserver
end
