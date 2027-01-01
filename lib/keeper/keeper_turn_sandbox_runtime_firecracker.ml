open Keeper_turn_sandbox_runtime_registry
open Keeper_turn_sandbox_runtime_record
open Keeper_turn_sandbox_runtime_container
open Keeper_turn_sandbox_runtime_work_volume
open Keeper_turn_sandbox_runtime_start_failure
open Result.Syntax

module Guest = Keeper_firecracker_guest
module Network = Keeper_firecracker_network
module Microvm = Keeper_sandbox_microvm
module Identity = Keeper_github_identity
module Remote = Keeper_sandbox_remote
module Agent = Keeper_microvm_agent_socket
module Size = Keeper_microvm_guest_size

let backend = Guest.backend
let gh_config_dir = "/etc/masc-github"
let shim_path = "/run/masc/masc-exec-shim"

(* The VMM holds an unlinked, read-only provision disk. The corresponding
   private host snapshot is needed to redact this generation's responses.
   A restarted server cannot inherit that capability. The launcher reboots
   the guest on the same work disk once its former owner is gone. *)
type binding =
  { guest : Guest.t
  ; identity : process_github_identity_snapshot
  ; environment : (string * string) list
  ; policy_socket : Keeper_egress_lane.socket option
  }

let bindings : (string * string, binding) Hashtbl.t = Hashtbl.create 0
let mutex = Stdlib.Mutex.create ()
let key ~base_path ~keeper_name =
  Keeper_sandbox_runtime_setup.normalize_base_path_for_hash base_path, keeper_name

let lookup ~base_path ~keeper_name =
  let key = key ~base_path ~keeper_name in
  Stdlib.Mutex.protect mutex (fun () -> Hashtbl.find_opt bindings key)
;;

(* The lifecycle owner serializes each Keeper. This mutex covers only the
   table shared by owners of different Keepers, never a filesystem effect. *)
let replace ~base_path ~keeper_name binding =
  let key = key ~base_path ~keeper_name in
  let old = Stdlib.Mutex.protect mutex (fun () ->
    let old = Hashtbl.find_opt bindings key in
    (match binding with
     | Some next -> Hashtbl.replace bindings key next
     | None -> Hashtbl.remove bindings key);
    old) in
  match old, binding with
  | None, _ -> ()
  | Some previous, Some next when previous.identity == next.identity -> ()
  | Some previous, (Some _ | None) -> previous.identity.cleanup ()
;;

let forget ~base_path ~container_name =
  Keeper_turn_sandbox_runtime_boot.forget_microvm_guest_state ~backend ~container_name;
  Remote.forget_firecracker_guest ~base_path ~container_name
;;

let snapshot ~base_path ~keeper_name ~captured =
  let revision = Identity.captured_revision captured in
  match lookup ~base_path ~keeper_name with
  | Some bound when String.equal bound.identity.revision revision -> Ok (bound.identity, false)
  | None | Some _ ->
    let* host_dir, cleanup = Identity.local_snapshot_of_capture captured
      |> Result.map_error (fun reason -> Github_identity_invalid reason) in
    Ok ({ args = []; host_dir; revision; cleanup }, true)
;;

let request (t : t) ~image ~(size : Size.t) ~container_name ~network ~config_dir
    ~(identity : process_github_identity_snapshot) =
  let labels = Guest.labels ~base_path:t.config.base_path ~keeper_name:t.meta.name
      ~network_mode:t.network_mode @ Keeper_sandbox_runtime_setup.lifecycle_labels () in
  `Assoc
    ([ "name", `String container_name
    ; "image", `String image
    ; "labels", `Assoc (List.map (fun (key, value) -> key, `String value) labels)
    ; "uid", `Int t.uid
    ; "gid", `Int t.gid
    ; "vcpu_count", `Int (Size.cpus_count size.cpus)
    ; "memory_mib", `Int (Size.memory_mib size.memory)
    ; "work_size", `String (Env_config_sandbox.Runtime.microvm_work_volume_size ())
    ; "work_root", `String (Microvm.keeper_work_root ~keeper_name:t.meta.name)
    ; "shim_path", `String (Filename.concat (microvm_shim_host_dir t) Microvm.shim_binary_name)
    ; "config_path", `String (Filename.concat config_dir Microvm.shim_config_name)
    ; "identity_dir", `String identity.host_dir
    ; "identity_revision", `String identity.revision
    ] @ Network.fields network)
;;

let check_guest ~container_name ~keeper_name ~image ~(size : Size.t) ~revision
    ~network_mode (guest : Guest.t) =
  if guest.state = Guest.Running && guest.owner_alive && guest.owner_pid = Unix.getpid ()
     && guest.name = container_name && guest.keeper_name = keeper_name
     && guest.network_mode = network_mode && guest.image = image
     && guest.cpus = Size.cpus_count size.cpus
     && guest.memory_bytes = Size.memory_mib size.memory * 1024 * 1024
     && guest.revision = revision
  then Ok ()
  else Error (Guest_ownership_unverified "Firecracker returned a different guest or boot configuration")
;;

let probe ~timeout_sec (t : t) (guest : Guest.t) =
  Agent.check_firecracker_agent ~host_socket:guest.host_socket
    ~expected:{ Keeper_guest_socket.uid = t.uid; gid = t.gid }
    ~connect_budget_sec:timeout_sec ~budget_sec:timeout_sec
;;

let last_save_of = function
  | Agent.Agent_silent _ -> Guest.Found_silent
  | Agent.Agent_answered | Agent.Agent_refused _ | Agent.Agent_unusable _
  | Agent.Check_unavailable _ -> Guest.Ask_to_save
;;

(* Only an agent probe can cause replacement. Never replay a Keeper command.
   The launcher compares the failed generation under the work disk lock and
   prepares all new media before stopping it. *)
let ensure_agent ~timeout_sec (t : t) ~plan ~validate ~launch =
  let base_path = t.config.base_path in
  let rec ensure launch =
    let* guest, fresh = Guest.ensure ~timeout_sec ~base_path ~plan ~launch
      |> Result.map_error (fun detail -> Guest_provisions_unavailable detail) in
    let* () = validate guest in
    match probe ~timeout_sec t guest with
    | Agent.Agent_answered -> Ok guest
    | Agent.Check_unavailable detail -> Error (Agent_unchecked detail)
    | (Agent.Agent_refused _ | Agent.Agent_silent _ | Agent.Agent_unusable _) as unusable
      when not fresh ->
      Log.Keeper.info "Firecracker agent unavailable keeper=%s, replacing guest: %s"
        guest.keeper_name (Agent.agent_check_message unusable);
      ensure (Guest.Replace (guest, last_save_of unusable))
    | (Agent.Agent_refused _ | Agent.Agent_silent _ | Agent.Agent_unusable _) as unusable ->
      let detail = Agent.agent_check_message unusable in
      forget ~base_path ~container_name:guest.name;
      (match Guest.delete ~base_path ~timeout_sec ~last_save:(last_save_of unusable) guest with
       | Error reason -> Error (Booted_guest_state_unknown
           {container_name=guest.name; detail=detail ^ " (cleanup failed: " ^ reason ^ ")"})
       | Ok () -> Error (Agent_unchecked detail))
  in
  ensure launch
;;

let start ?(launch = Guest.Reconcile) ~timeout_sec (t : t) =
  let base_path = t.config.base_path and keeper_name = t.meta.name in
  let container_name = keeper_vm_name t in
  let* () =
    if keeper_name <> Playground_paths.sanitize_keeper_name keeper_name
    then Error (Guest_ownership_unverified "Firecracker requires a canonical Keeper path segment")
    else Ok () in
  let* image = Result.map_error (fun error -> Image_unresolved error) (image t) in
  let* size = Env_config_sandbox.Runtime.microvm_guest_size
      ~memory:t.meta.microvm_memory ~cpus:t.meta.microvm_cpus
    |> Result.map_error (fun detail -> Guest_size_invalid detail) in
  let* network = Network.resolve ~base_path ~keeper_name t.network_mode in
  let policy_socket = Network.policy_socket network in
  let* config_dir = microvm_shim_config_host_dir t
    |> Result.map_error (fun detail -> Guest_provisions_unavailable detail) in
  (* The launcher may replace a stopped or differently configured guest.
     Check the installed bytes before making that decision possible. *)
  Keeper_microvm_shim_readiness.forget ~backend ~guest_name:container_name;
  let* () = verify_microvm_shim ~base_path ~backend ~guest_name:container_name
    |> Result.map_error (fun error -> Guest_shim_unready error) in
  let* captured = Identity.capture_tool_identity ~config:t.config ~keeper_name
    |> Result.map_error (fun detail -> Github_identity_invalid detail) in
  let* identity, created = snapshot ~base_path ~keeper_name ~captured in
  let claimed = ref false in
  Eio_guard.protect ~finally:(fun () -> if created && not !claimed then identity.cleanup ())
    (fun () ->
      let check_policy ?host_socket () =
        Network.check ?host_socket ~base_path ~keeper_name policy_socket
        |> Result.map_error (fun detail -> Policy_network_unavailable detail) in
      let* () = check_policy () in
      let plan = request t ~image ~size ~container_name ~network ~config_dir ~identity in
      let validate = check_guest ~container_name ~keeper_name ~image ~size
          ~revision:identity.revision ~network_mode:t.network_mode in
      let* guest = ensure_agent ~timeout_sec t ~plan ~validate ~launch in
      let* () = check_policy ~host_socket:guest.host_socket () in
      (match lookup ~base_path ~keeper_name with
       | Some old when old.guest.generation <> guest.generation ->
         forget ~base_path ~container_name:old.guest.name
       | None | Some _ -> ());
      let environment = Identity.captured_git_credential_env captured ~config_dir:gh_config_dir in
      claimed := true;
      replace ~base_path ~keeper_name (Some {guest; identity; environment; policy_socket});
      bind_github_identity_snapshot t (Firecracker_identity { generation=guest.generation; snapshot=identity });
      Keeper_turn_sandbox_runtime_work_root.mark_microvm_work_root_ready
        ~base_path ~backend ~container_name;
      set_state t (Running {container_name});
      Ok container_name)
;;

let bound_to_turn (t : t) (bound : binding) =
  match (Atomic.get t.github_identity_snapshots).current with
  | Some (Firecracker_identity {generation; snapshot}) ->
    generation = bound.guest.generation && snapshot == bound.identity
  | Some (Process_identity _ | Guest_identity _) | None -> false
;;

(* A retained turn can outlive the guest. Validate its own identity binding
   before taking the short path, even when the stable guest name matches. *)
let resume ~timeout_sec (t : t) ~container_name =
  let base_path = t.config.base_path and keeper_name = t.meta.name in
  let restart launch =
    set_state t Not_started;
    start ~launch ~timeout_sec t in
  let* observed = Guest.current ~base_path ~timeout_sec ~keeper_name
    |> Result.map_error (fun detail -> Guest_state_unreadable detail) in
  let stale = Error (Guest_ownership_unverified "Firecracker guest binding changed during this turn") in
  match lookup ~base_path ~keeper_name with
  | None -> stale
  | Some bound when not (bound_to_turn t bound) -> stale
  | Some bound ->
    let* () =
      let host_socket = match observed with
        | Some {state=Guest.Running; host_socket; _} -> Some host_socket
        | Some {state=Guest.Stopped; _} | None -> None in
      Network.check ?host_socket ~base_path ~keeper_name bound.policy_socket
      |> Result.map_error (fun detail -> Policy_network_unavailable detail) in
    match observed with
    | None -> restart Guest.Reconcile
    | Some guest when guest.generation <> bound.guest.generation -> stale
    | Some {state=Guest.Stopped; _} -> restart Guest.Reconcile
    | Some ({state=Guest.Running; _} as guest) ->
      if guest <> bound.guest then stale
      else match probe ~timeout_sec t guest with
        | Agent.Agent_answered -> Ok container_name
        | Agent.Check_unavailable detail -> Error (Agent_unchecked detail)
        | (Agent.Agent_refused _ | Agent.Agent_silent _ | Agent.Agent_unusable _) as unusable ->
          restart (Guest.Replace (guest, last_save_of unusable))
;;

(* Readers never boot. A stale route cannot use its old credential redaction
   authority against a replacement which happens to have the same name. *)
let attached ~turn ~config:(config : Workspace.config) ~keeper_name ~container_name
    ~timeout_sec ~uid ~gid =
  let base_path = config.base_path in
  with_microvm_lifecycle_lock ~keeper_name ~operation:"firecracker_attach" (fun () ->
    let* observed = Guest.inspect ~base_path ~timeout_sec ~keeper_name ~name:container_name in
    match observed, lookup ~base_path ~keeper_name with
    | None, _ | Some {state=Guest.Stopped; _}, _ ->
      forget ~base_path ~container_name;
      Error "Firecracker guest is not running"
    | Some ({state=Guest.Running; _} as current), Some bound
      when current = bound.guest && Option.fold ~none:true
        ~some:(fun t -> bound_to_turn t bound) turn ->
      let* revision = Identity.current_tool_identity_revision ~config ~keeper_name in
      if revision <> bound.identity.revision then Error "Firecracker guest identity changed"
      else
        let* () = verify_microvm_shim ~base_path ~backend ~guest_name:container_name
          |> Result.map_error Keeper_microvm_shim_readiness.error_message in
        let* () = Network.check ~host_socket:current.host_socket
            ~base_path ~keeper_name bound.policy_socket in
        Ok (Remote.of_firecracker_socket ~base_path ~keeper_name ~container_name
            ~remote_root:Microvm.work_volume_guest_root ~gh_config_dir
            ~injected_env:bound.environment ~env_allowlist:Microvm.remote_env_allowlist
            ~connect_timeout_sec:(Env_config_sandbox.Runtime.microvm_connect_timeout_sec ())
            ~max_concurrent_sessions:Microvm.remote_max_concurrent_sessions
            ~shim_path ~host_socket:current.host_socket ~expected:{ Keeper_guest_socket.uid; gid })
    | Some {state=Guest.Running; _}, (Some _ | None) ->
      Error "Firecracker guest generation is not bound to this server")
;;

let stop ~base_path ~keeper_name ~timeout_sec =
  let* current = Guest.current ~base_path ~timeout_sec ~keeper_name in
  let* () =
    match current with
    | None -> Ok ()
    | Some guest ->
      let* () = Guest.delete ~base_path ~timeout_sec ~last_save:Guest.Ask_to_save guest in
      forget ~base_path ~container_name:guest.name;
      Ok () in
  Option.iter (fun bound -> forget ~base_path ~container_name:bound.guest.name)
    (lookup ~base_path ~keeper_name);
  replace ~base_path ~keeper_name None;
  Ok ()
;;

let sweep ~base_path ~timeout_sec : Microvm.sweep_outcome =
  let failure (outcome : Microvm.sweep_outcome) name detail =
    {outcome with failed = (name, detail) :: outcome.failed} in
  let remove (outcome : Microvm.sweep_outcome) = function
    | Guest.Unreadable slot -> failure outcome slot "unreadable Firecracker owner record"
    | Guest.Orphan {keeper_name; generation} ->
      match Guest.current ~base_path ~timeout_sec ~keeper_name with
      | Error detail -> failure outcome keeper_name detail
      | Ok None -> outcome
      | Ok (Some guest) when guest.owner_alive || guest.generation <> generation -> outcome
      | Ok (Some guest) ->
        match Guest.delete ~base_path ~timeout_sec ~last_save:Guest.Ask_to_save guest with
        | Error detail -> failure outcome guest.name detail
        | Ok () ->
          forget ~base_path ~container_name:guest.name;
          {outcome with removed = guest.name :: outcome.removed}
  in
  match Guest.orphans ~base_path ~timeout_sec with
  | Error detail -> {removed=[]; failed=["inventory",detail]}
  | Ok guests -> List.fold_left remove {Microvm.removed=[]; failed=[]} guests
;;
