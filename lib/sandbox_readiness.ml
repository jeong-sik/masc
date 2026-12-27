type architecture = Arm64 | X64
type host = Macos | Linux of architecture | Unsupported
type backend = Docker | Apple_container | Nerdctl_kata | Firecracker | Microsandbox | Remote_ssh
type state = Service_ready | Missing_prerequisite of string | Unsupported_host of string
  | Unsupported_capability of string | Probe_failed of string | Needs_configuration of string
type guest_verification = Not_run
type entry = { backend : backend; state : state; guest_verification : guest_verification }
type command_error = Missing_command | Command_failed
type runner = string list -> (string, command_error) result
let all = [Docker; Apple_container; Nerdctl_kata; Firecracker; Microsandbox; Remote_ssh]
let profile = function Docker -> Keeper_sandbox_config.Docker
  | Apple_container | Nerdctl_kata | Firecracker | Microsandbox -> Keeper_sandbox_config.Micro_vm
  | Remote_ssh -> Keeper_sandbox_config.Remote_ssh
let microvm_backend : backend -> Keeper_microvm_backend.t option = function
  | Apple_container -> Some Keeper_microvm_backend.Apple_container
  | Nerdctl_kata -> Some Keeper_microvm_backend.Nerdctl_kata
  | Firecracker -> Some Keeper_microvm_backend.Firecracker
  | Microsandbox -> Some Keeper_microvm_backend.Microsandbox
  | Docker | Remote_ssh -> None
let of_microvm : Keeper_microvm_backend.t -> backend = function
  | Keeper_microvm_backend.Apple_container -> Apple_container
  | Keeper_microvm_backend.Nerdctl_kata -> Nerdctl_kata
  | Keeper_microvm_backend.Firecracker -> Firecracker
  | Keeper_microvm_backend.Microsandbox -> Microsandbox
let backend_id backend =
  match microvm_backend backend with
  | Some runtime -> Keeper_microvm_backend.to_string runtime
  | None -> Keeper_sandbox_config.sandbox_profile_to_string (profile backend)
let backend_of_id id = List.find_opt (fun b -> String.equal id (backend_id b)) all
let architecture = function "arm64" | "aarch64" -> Some Arm64 | "x86_64" -> Some X64 | _ -> None
let oldest_macos = 26
let detect_host ~run =
  let translated () =
    match run ["sysctl"; "-n"; "sysctl.proc_translated"] with
    | Ok value -> String.trim value = "1"
    | Error _ -> false
  in
  match run ["uname"; "-s"], run ["uname"; "-m"] with
  | Ok os, Ok arch -> (match String.trim os, architecture (String.trim arch) with
    | "Linux", Some arch -> Linux arch
    | "Darwin", Some arch when arch = Arm64 || translated () ->
      (match run ["sw_vers"; "-productVersion"] with
       | Ok version -> (match String.split_on_char '.' (String.trim version) with
         | major :: _ -> (match int_of_string_opt major with
           | Some major when major >= oldest_macos -> Macos | Some _ | None -> Unsupported)
         | [] -> Unsupported)
       | Error _ -> Unsupported)
    | _ -> Unsupported)
  | Ok _, Error _ | Error _, (Ok _ | Error _) -> Unsupported
let system_runner argv =
  match Process_eio.run_argv_with_status_split_or_refusal
    ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Env_config_sandbox.Shell_timeout.Read ()) argv with
  | Ok (Unix.WEXITED 0, stdout, _) -> Ok stdout
  | Error (Process_eio.Executable_not_found _) -> Error Missing_command
  | Ok ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, _)
  | Error (Process_eio.Empty_argv
          | Process_eio.Spawn_failed _
          | Process_eio.Child_setup_failed _
          | Process_eio.Cwd_unavailable _
          | Process_eio.Send_buffer_refused _) -> Error Command_failed
let state_message = function
  | Service_ready -> "Service responded; image preparation and guest verification are still required."
  | Missing_prerequisite reason | Unsupported_host reason | Unsupported_capability reason
  | Probe_failed reason | Needs_configuration reason -> reason
let command ~run argv validate =
  match run argv with
  | Error Missing_command -> Missing_prerequisite (String.concat " " argv ^ ": executable missing")
  | Error Command_failed -> Probe_failed (String.concat " " argv ^ ": check failed; inspect the selected service")
  | Ok stdout -> validate stdout
let json stdout f =
  match Yojson.Safe.from_string stdout with
  | value -> f value
  | exception Yojson.Json_error _ -> Probe_failed "Service returned invalid JSON"
(* Apple Container builds images in a VM of its own, and starts that VM with
   Rosetta unless its configuration sets [build] rosetta = false (the default is
   true in apple/container 1.3.1 and 1.4.1). On a Mac without Rosetta the VM
   refuses to start, so every image build fails -- after the service had
   answered. Measured 2026-09-15: setup read such a Mac as ready and stopped at
   "Rosetta is not installed" while preparing imp's image. *)
type builder_rosetta = Rosetta_not_used | Rosetta_installed | Rosetta_missing
(* The receipt Apple's Rosetta installer leaves; pkgutil exits non-zero when the
   package was never installed. *)
let rosetta_package = "com.apple.pkg.RosettaUpdateAuto"
let rosetta_missing_reason =
  "Image builds use Rosetta, which is not installed; build without it or install it"
(* Rosetta is looked for first: where it is installed the builder starts
   whatever its setting says, so a Mac that was ready before this check stays
   ready even when Apple Container's configuration reads differently. *)
let apple_builder_rosetta ~run =
  match run ["pkgutil"; "--pkg-info"; rosetta_package] with
  | Ok _ -> Ok Rosetta_installed
  | Error Missing_command -> Error "pkgutil is missing, so Rosetta's installation could not be checked"
  | Error Command_failed ->
    (* pkgutil exits non-zero when the receipt is absent; a timed-out pkgutil
       lands here as well. Either way what follows only offers two choices,
       and both are harmless on a Mac that does have Rosetta. *)
    let uses_rosetta = match run ["container"; "system"; "property"; "list"; "--format"; "json"] with
      | Error (Missing_command | Command_failed) -> None
      | Ok stdout -> (match Yojson.Safe.from_string stdout with
        | `Assoc fields -> (match List.assoc_opt "build" fields with
          | Some (`Assoc build) -> (match List.assoc_opt "rosetta" build with
            | Some (`Bool uses) -> Some uses
            | Some _ | None -> None)
          | Some _ | None -> None)
        | _ -> None
        | exception Yojson.Json_error _ -> None) in
    (* A setting that cannot be read is Apple's default, which uses Rosetta:
       the build is not known to start, and both choices make it start. *)
    (match uses_rosetta with
     | Some false -> Ok Rosetta_not_used
     | Some true | None -> Ok Rosetta_missing)
let apple_inventory ~run =
  command ~run ["container"; "list"; "-a"; "--format"; "json"] (fun stdout ->
    json stdout (function `List _ -> Service_ready | _ -> Probe_failed "Apple Container returned an invalid inventory"))
(* The build also boots a kernel, and Apple Container boots one only when a
   default kernel is configured. A machine that never ran [container system
   kernel set] has no default: the service still answers, the readiness above
   still passes, and the first [container build] dies with "default kernel not
   configured for architecture arm64". Measured 2026-09-17 on a fresh Mac:
   setup stopped at imp's image preparation with exactly that error. The
   property list carries the configured kernel as [kernel.binaryPath]; every
   unreadable shape -- the field absent, an empty object, an empty path --
   names no configured kernel. *)
let kernel_missing_reason =
  "No default kernel is configured for this architecture; image builds need one"
let apple_default_kernel_configured ~run =
  match run ["container"; "system"; "property"; "list"; "--format"; "json"] with
  | Error (Missing_command | Command_failed) -> false
  | Ok stdout ->
    (match Yojson.Safe.from_string stdout with
     | `Assoc fields -> (match List.assoc_opt "kernel" fields with
       | Some (`Assoc kernel) -> (match List.assoc_opt "binaryPath" kernel with
         | Some (`String path) -> path <> ""
         | Some _ | None -> false)
       | Some _ | None -> false)
     | _ -> false
     | exception Yojson.Json_error _ -> false)
(* Only a service that answered has a builder worth asking about. A stopped or
   absent service is its own missing piece, with its own installer and start
   actions, however Rosetta stands. *)
let apple_container_needs_rosetta ~run =
  match apple_inventory ~run with
  | Service_ready -> apple_builder_rosetta ~run = Ok Rosetta_missing
  | Missing_prerequisite _ | Unsupported_host _ | Unsupported_capability _ | Probe_failed _
  | Needs_configuration _ -> false
let apple_container_needs_default_kernel ~run =
  match apple_inventory ~run with
  | Service_ready -> not (apple_default_kernel_configured ~run)
  | Missing_prerequisite _ | Unsupported_host _ | Unsupported_capability _ | Probe_failed _
  | Needs_configuration _ -> false
let unsupported_host_reason = "Supported hosts are Apple Silicon Macs with macOS 26 or later and Linux on ARM64 or x64"
(* What every Apple Container command needs before it runs: a host that can
   run Apple Container, and a service that answers its inventory. The image
   builder is [probe]'s further question; a command that builds nothing, such
   as listing volumes, runs on a service whose builder cannot start. *)
let apple_container_service ~host ~run =
  match host with
  | Unsupported -> Unsupported_host unsupported_host_reason
  | Linux (Arm64) | Linux (X64) ->
    Unsupported_host "Apple Container requires Apple Silicon and macOS 26 or newer"
  | Macos -> apple_inventory ~run
let probe ~host ~run ~require_rootless ~require_userns backend =
  let state = match backend, host with
  | Microsandbox, _ -> Unsupported_capability
      "microsandbox cannot express MASC's required cap-drop and read-only root filesystem constraints"
  | Remote_ssh, _ -> Needs_configuration
      "Select a configured SSH endpoint and verify its remote execution; SSH is not a disposable guest"
  | _, Unsupported -> Unsupported_host unsupported_host_reason
  | Apple_container, (Linux (Arm64) | Linux (X64) | Macos) ->
    (match apple_container_service ~host ~run with
     | Service_ready -> (match apple_builder_rosetta ~run with
       | Ok Rosetta_missing -> Missing_prerequisite rosetta_missing_reason
       | Ok (Rosetta_not_used | Rosetta_installed) ->
         if apple_default_kernel_configured ~run then Service_ready
         else Missing_prerequisite kernel_missing_reason
       | Error reason -> Probe_failed reason)
     | (Missing_prerequisite _ | Unsupported_host _ | Unsupported_capability _ | Probe_failed _ | Needs_configuration _) as unanswered -> unanswered)
  | Firecracker, Macos -> Unsupported_host "Firecracker requires Linux with read/write access to /dev/kvm"
  | Firecracker, Linux (Arm64 | X64) ->
    let cli = Keeper_microvm_backend.cli_name Keeper_microvm_backend.Firecracker in
    command ~run [cli; "check"] (fun stdout ->
      json stdout (function
        | `Assoc ["ready", `Bool true] -> Service_ready
        | _ -> Probe_failed "The Firecracker host check did not confirm readiness"))
  | Nerdctl_kata, Macos -> Unsupported_host "Kata setup requires a Linux host with hardware virtualization"
  | (Nerdctl_kata, Linux (Arm64)) | (Nerdctl_kata, Linux (X64)) ->
    command ~run ["nerdctl"; "info"; "--format"; "{{json .}}"] (fun stdout ->
      json stdout (function
        | `Assoc fields when List.assoc_opt "OSType" fields = Some (`String "linux") ->
          command ~run ["kata-runtime"; "check"; "--no-network-checks"] (fun _ -> Service_ready)
        | _ -> Probe_failed "nerdctl did not report a Linux containerd service"))
  | (Docker, (Macos | Linux (Arm64))) | (Docker, Linux (X64)) ->
    command ~run ["docker"; "info"; "--format"; "{{json .}}"] (fun stdout ->
      json stdout (function
        | `Assoc fields when List.assoc_opt "OSType" fields = Some (`String "linux") ->
          (match List.assoc_opt "SecurityOptions" fields with
           | Some (`List options) when List.for_all (function `String _ -> true | _ -> false) options ->
             let has name = List.mem (`String ("name=" ^ name)) options in
             if require_rootless && not (has "rootless") then
               Unsupported_capability "The selected Docker daemon is not rootless, as required by configuration"
             else if require_userns && not (has "userns") then
               Unsupported_capability "The selected Docker daemon lacks required user namespaces"
             else Service_ready
           | _ -> Probe_failed "Docker returned invalid SecurityOptions")
        | _ -> Probe_failed "Docker did not report a Linux engine"))
  in {backend; state; guest_verification=Not_run}
let host_candidates = function
  | Macos -> [Apple_container; Docker]
  | Linux (Arm64) | Linux (X64) -> [Docker]
  | Unsupported -> []
let recommend ~host entries =
  let ready backend = List.exists (fun (row : entry) -> row.backend = backend && row.state = Service_ready) entries in
  List.find_opt ready (host_candidates host)
let state_id = function Service_ready -> "service_ready" | Missing_prerequisite _ -> "missing_prerequisite"
  | Unsupported_host _ -> "unsupported_host" | Unsupported_capability _ -> "unsupported_capability"
  | Probe_failed _ -> "probe_failed" | Needs_configuration _ -> "needs_configuration"
let network_modes (backend : backend) : Keeper_types_profile_sandbox.network_mode list =
  match backend with
  | Microsandbox -> []
  | Remote_ssh -> [Network_inherit]
  | Docker -> [Network_none; Network_inherit]
  | Apple_container | Firecracker | Nerdctl_kata ->
    match Option.bind (microvm_backend backend) Keeper_microvm_backend.policy_transport with
    | Some _ -> [Network_none; Network_inherit; Network_policy]
    | None -> [Network_none; Network_inherit]
let boundaries backend =
  match profile backend with
  | Keeper_sandbox_config.Docker -> "container", "host_mount"
  | Keeper_sandbox_config.Micro_vm -> "virtual_machine", "guest_volume"
  | Keeper_sandbox_config.Remote_ssh -> "remote_account", "remote_directory"
let catalog_json ~host entries =
  let recommended = recommend ~host entries in
  `Assoc ["schema", `String "masc.sandbox_readiness.v1";
    "recommended", (match recommended with None -> `Null | Some b -> `String (backend_id b));
    "candidates", `List (List.map (fun (row : entry) ->
      let execution_boundary, workspace_storage = boundaries row.backend in
      `Assoc [
      "id", `String (backend_id row.backend);
      "profile", `String (Keeper_sandbox_config.sandbox_profile_to_string (profile row.backend));
      "state", `String (state_id row.state); "reason", `String (state_message row.state);
      "guest_verification", `String "not_run";
      "capabilities", `Assoc [
        "execution_boundary", `String execution_boundary;
        "network_modes", `List (List.map (fun mode -> `String (Keeper_types_profile_sandbox.network_mode_to_string mode)) (network_modes row.backend));
        "workspace_storage", `String workspace_storage];
      "setup_args", `List (List.map (fun value -> `String value)
        (["--sandbox-profile"; Keeper_sandbox_config.sandbox_profile_to_string (profile row.backend)]
         @ match microvm_backend row.backend with None -> []
           | Some backend -> ["--microvm-backend"; Keeper_microvm_backend.to_string backend]));
      "recommended", `Bool (recommended = Some row.backend);
      "advanced", `Bool (List.mem row.backend [Nerdctl_kata; Firecracker; Microsandbox; Remote_ssh])]) entries)]
let inspect ~run ~backend =
  let host = detect_host ~run in
  let backends = match backend with None -> all | Some backend -> [backend] in
  catalog_json ~host (List.map (probe ~host ~run
    ~require_rootless:(Env_config_sandbox.Hardening.require_rootless ())
    ~require_userns:(Env_config_sandbox.Hardening.require_userns ())) backends)
