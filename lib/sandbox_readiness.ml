type architecture = Arm64 | X64
type host = Macos of { major : int } | Linux of architecture | Unsupported
type backend = Docker | Apple_container | Nerdctl_kata | Microsandbox | Remote_ssh
type state = Service_ready | Missing_prerequisite of string | Unsupported_host of string
  | Unsupported_capability of string | Probe_failed of string | Needs_configuration of string
type guest_verification = Not_run
type entry = { backend : backend; state : state; guest_verification : guest_verification }
type selection = { backend : backend; network_mode : Keeper_types_profile_sandbox.network_mode;
                   remote_endpoint : string option }
type command_error = Missing_command | Command_failed
type declaration_fault = Declaration_invalid | Declaration_unreadable
type configuration_error = { kind : declaration_fault; detail : string }
type runner = string list -> (string, command_error) result
let all = [Docker; Apple_container; Nerdctl_kata; Microsandbox; Remote_ssh]
let backend_id = function Docker -> "docker" | Apple_container -> "apple_container"
  | Nerdctl_kata -> "nerdctl_kata" | Microsandbox -> "microsandbox" | Remote_ssh -> "remote_ssh"
let backend_of_id id = List.find_opt (fun b -> String.equal id (backend_id b)) all
let profile = function Docker -> Keeper_sandbox_config.Docker
  | Apple_container | Nerdctl_kata | Microsandbox -> Keeper_sandbox_config.Micro_vm
  | Remote_ssh -> Keeper_sandbox_config.Remote_ssh
let microvm_backend = function
  | Apple_container -> Some Keeper_microvm_backend.Apple_container
  | Nerdctl_kata -> Some Keeper_microvm_backend.Nerdctl_kata
  | Microsandbox -> Some Keeper_microvm_backend.Microsandbox
  | Docker | Remote_ssh -> None
let of_microvm = function Keeper_microvm_backend.Apple_container -> Apple_container
  | Nerdctl_kata -> Nerdctl_kata | Microsandbox -> Microsandbox
let architecture = function "arm64" | "aarch64" -> Some Arm64 | "x86_64" -> Some X64 | _ -> None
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
           | Some major when major >= 15 -> Macos {major} | _ -> Unsupported)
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
let unsupported_host_reason = "Supported hosts are Apple Silicon Macs with macOS 15 or later and Linux on ARM64 or x64"
(* What every Apple Container command needs before it runs: a host that can
   run Apple Container, and a service that answers its inventory. The image
   builder is [probe]'s further question; a command that builds nothing, such
   as listing volumes, runs on a service whose builder cannot start. *)
let apple_container_service ~host ~run =
  match host with
  | Unsupported -> Unsupported_host unsupported_host_reason
  | Linux (Arm64) | Linux (X64) ->
    Unsupported_host "Apple Container requires Apple Silicon and macOS 26 or newer"
  | Macos {major} when major < 26 ->
    Unsupported_host "Apple Container requires macOS 26 or newer"
  | Macos _ -> apple_inventory ~run
let probe ~host ~run ~require_rootless ~require_userns backend =
  let state = match backend, host with
  | Microsandbox, _ -> Unsupported_capability
      "microsandbox cannot express MASC's required cap-drop and read-only root filesystem constraints"
  | Remote_ssh, _ -> Needs_configuration
      "Select a configured SSH endpoint and verify its remote execution; SSH is not a disposable guest"
  | _, Unsupported -> Unsupported_host unsupported_host_reason
  | Apple_container, (Linux (Arm64) | Linux (X64) | Macos _) ->
    (match apple_container_service ~host ~run with
     | Service_ready -> (match apple_builder_rosetta ~run with
       | Ok Rosetta_missing -> Missing_prerequisite rosetta_missing_reason
       | Ok (Rosetta_not_used | Rosetta_installed) ->
         if apple_default_kernel_configured ~run then Service_ready
         else Missing_prerequisite kernel_missing_reason
       | Error reason -> Probe_failed reason)
     | (Missing_prerequisite _ | Unsupported_host _ | Unsupported_capability _ | Probe_failed _ | Needs_configuration _) as unanswered -> unanswered)
  | Nerdctl_kata, Macos _ -> Unsupported_host "Kata setup requires a Linux host with hardware virtualization"
  | (Nerdctl_kata, Linux (Arm64)) | (Nerdctl_kata, Linux (X64)) ->
    command ~run ["nerdctl"; "info"; "--format"; "{{json .}}"] (fun stdout ->
      json stdout (function
        | `Assoc fields when List.assoc_opt "OSType" fields = Some (`String "linux") ->
          command ~run ["kata-runtime"; "check"; "--no-network-checks"] (fun _ -> Service_ready)
        | _ -> Probe_failed "nerdctl did not report a Linux containerd service"))
  | (Docker, (Macos _ | Linux (Arm64))) | (Docker, Linux (X64)) ->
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
let recommend ~host ~configured entries =
  let ready backend = List.exists (fun (row : entry) -> row.backend = backend && row.state = Service_ready) entries in
  match configured with
  | Some backend when ready backend -> Some backend
  | _ ->
    let candidates = match host with
      | Macos {major} when major >= 26 -> [Apple_container; Docker]
      | Macos _ | Linux (Arm64) | Linux (X64) -> [Docker]
      | Unsupported -> [] in
    List.find_opt ready candidates
let state_id = function Service_ready -> "service_ready" | Missing_prerequisite _ -> "missing_prerequisite"
  | Unsupported_host _ -> "unsupported_host" | Unsupported_capability _ -> "unsupported_capability"
  | Probe_failed _ -> "probe_failed" | Needs_configuration _ -> "needs_configuration"
let network_modes = function
  | Docker | Nerdctl_kata -> [Keeper_types_profile_sandbox.Network_none; Network_inherit]
  | Apple_container -> [Keeper_types_profile_sandbox.Network_none; Network_inherit; Network_policy]
  | Microsandbox -> []
  | Remote_ssh -> [Keeper_types_profile_sandbox.Network_inherit]
let catalog_json ~host ~configured entries =
  let recommended = recommend ~host ~configured entries in
  `Assoc ["schema", `String "masc.sandbox_readiness.v1";
    "recommended", (match recommended with None -> `Null | Some b -> `String (backend_id b));
    "candidates", `List (List.map (fun (row : entry) -> `Assoc [
      "id", `String (backend_id row.backend);
      "profile", `String (Keeper_sandbox_config.sandbox_profile_to_string (profile row.backend));
      "state", `String (state_id row.state); "reason", `String (state_message row.state);
      "guest_verification", `String "not_run";
      "capabilities", `Assoc [
        "execution_boundary", `String (match row.backend with Docker -> "container" | Apple_container | Nerdctl_kata | Microsandbox -> "virtual_machine" | Remote_ssh -> "remote_account");
        "network_modes", `List (List.map (fun mode -> `String (Keeper_types_profile_sandbox.network_mode_to_string mode)) (network_modes row.backend));
        "workspace_storage", `String (match row.backend with Docker -> "host_mount" | Apple_container | Nerdctl_kata | Microsandbox -> "guest_volume" | Remote_ssh -> "remote_directory")];
      "configured", `Bool (configured = Some row.backend);
      "setup_args", `List (List.map (fun value -> `String value)
        (["--sandbox-profile"; Keeper_sandbox_config.sandbox_profile_to_string (profile row.backend)]
         @ match microvm_backend row.backend with None -> []
           | Some backend -> ["--microvm-backend"; Keeper_microvm_backend.to_string backend]));
      "recommended", `Bool (recommended = Some row.backend);
      "advanced", `Bool (List.mem row.backend [Nerdctl_kata; Microsandbox; Remote_ssh])]) entries)]
(* Where a microvm declaration names no backend. [Refuse_unnamed] is the setup
   wizard's rule: the operator chooses and the written TOML shows the choice.
   [Resolve_like_boot] is the server's: the keeper takes the host's runtime
   through the same function boot reads, and where the host has none the boot
   refuses, so this does too. *)
type unnamed_backend = Refuse_unnamed | Resolve_like_boot
let select ~unnamed_backend ~path ~contents ~profile:requested ~microvm_backend:requested_backend ~network_mode:requested_network =
  let open Result.Syntax in
  let* defaults = Keeper_types_profile.materialization_defaults_of_content ~path contents
    |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string in
  let* chosen_profile = match requested, defaults.sandbox_profile with
    | Some p, _ -> Ok p
    | None, Some p -> Ok p
    | None, None -> Error "No sandbox profile is configured" in
  let* backend = match chosen_profile with
    | Keeper_sandbox_config.Docker -> Ok Docker
    | Remote_ssh -> Ok Remote_ssh
    | Micro_vm -> (match requested_backend, defaults.microvm_backend with
      | Some b, _ -> Ok (of_microvm b)
      | None, Some b -> Ok (of_microvm b)
      | None, None -> (match unnamed_backend with
        | Refuse_unnamed ->
          Error "Choose a microVM backend explicitly; no host default is written on your behalf"
        | Resolve_like_boot ->
          (match Keeper_meta_contract.microvm_backend_of_profile_defaults defaults with
           | Some b -> Ok (of_microvm b)
           | None -> Error ("microvm_backend_unresolved: sandbox_profile \"microvm\" has no runtime on this host. Set microvm_backend to one of: "
               ^ String.concat ", " Keeper_microvm_backend.valid_strings
               ^ ", or declare a sandbox_profile this host can serve")))) in
  (* #37523: the image, like the backend above, is named by the operator; the
     wizard does not write one on their behalf. Same rule as boot. *)
  let* () = match Keeper_meta_contract.missing_required_sandbox_image_error
      ~keeper_name:"imp" chosen_profile defaults with
    | None -> Ok () | Some reason -> Error reason in
  let network_mode = match requested_network, defaults.network_mode with
    | Some mode, _ | None, Some mode -> mode
    | None, None -> Keeper_types_profile_sandbox.default_network_mode_for_profile chosen_profile in
  let* () = match Keeper_types_profile_sandbox.network_mode_rejection chosen_profile network_mode with
    | None -> Ok () | Some reason -> Error reason in
  let* () = if backend <> Microsandbox && not (List.mem network_mode (network_modes backend)) then
    Error (backend_id backend ^ " does not implement the selected network mode") else Ok () in
  let remote_endpoint = if backend = Remote_ssh then defaults.remote_endpoint else None in
  let* () = if backend = Remote_ssh && remote_endpoint = None then Error "Choose a configured SSH endpoint first" else Ok () in
  Ok {backend; network_mode; remote_endpoint}
let declaration_fault_id = function
  | Declaration_invalid -> "declaration_invalid" | Declaration_unreadable -> "declaration_unreadable"
let configuration_error_json {kind; detail} =
  `Assoc ["kind", `String (declaration_fault_id kind); "detail", `String detail]
let selection_of_contents = select ~unnamed_backend:Refuse_unnamed
let imp_declaration_path ~base_path =
  Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "imp"
let read_declaration ~unnamed_backend ~base_path =
  let path = imp_declaration_path ~base_path in
  let unreadable detail = Error {kind=Declaration_unreadable; detail} in
  match Fs_compat.load_file_opt path with
  | Some contents ->
    select ~unnamed_backend ~path ~contents ~profile:None ~microvm_backend:None ~network_mode:None
    |> Result.map Option.some
    |> Result.map_error (fun detail -> {kind=Declaration_invalid; detail})
  | None ->
    (* An open can report ENOENT for an existing dangling symlink. Only a
       missing directory entry is an absent declaration. If it appeared after
       the open, report the failed observation rather than hiding the race. *)
    (match Unix.lstat path with
     | _ -> unreadable (Printf.sprintf "%s: %s" path (Unix.error_message Unix.ENOENT))
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
     | exception Unix.Unix_error (error, _, _) ->
       unreadable (Printf.sprintf "%s: %s" path (Unix.error_message error)))
  | exception Sys_error detail -> unreadable detail
let declaration = read_declaration ~unnamed_backend:Refuse_unnamed
let boot_declaration = read_declaration ~unnamed_backend:Resolve_like_boot
let inspect ~run ~base_path ~backend =
  let host = detect_host ~run in
  let declared = match base_path with
    | Some base_path -> declaration ~base_path
    | None -> Ok None in
  let configured_selection = match declared with
    | Ok selection -> selection | Error _ -> None in
  let backends = match backend with None -> all | Some backend -> [backend] in
  let entries = List.map (probe ~host ~run
    ~require_rootless:(Env_config_sandbox.Hardening.require_rootless ())
    ~require_userns:(Env_config_sandbox.Hardening.require_userns ())) backends in
  let configured = Option.map (fun (selection : selection) -> selection.backend) configured_selection in
  match catalog_json ~host ~configured entries with
  | `Assoc fields -> `Assoc (("configured_selection", (match configured_selection with
      | None -> `Null
      | Some selection -> `Assoc ["backend", `String (backend_id selection.backend);
          "network_mode", `String (Keeper_types_profile_sandbox.network_mode_to_string selection.network_mode)]))
      :: ("configuration_error", (match declared with
      | Error error -> configuration_error_json error | Ok _ -> `Null)) :: fields)
  | json -> json

let stage_contents ~path ~contents selection =
  let ( let* ) = Result.bind in
  let edit contents key value =
    Toml_line_editor.edit_table_scalar contents ~path:"keeper" ~key ~value
    |> Result.map_error Toml_line_editor.refusal_message
  in
  let* next = edit contents "sandbox_profile" (Some (Keeper_sandbox_config.sandbox_profile_to_string (profile selection.backend))) in
  let* next = edit next "microvm_backend" (Option.map Keeper_microvm_backend.to_string (microvm_backend selection.backend)) in
  let* next = edit next "network_mode" (Some (Keeper_types_profile_sandbox.network_mode_to_string selection.network_mode)) in
  let* next = edit next "remote_endpoint" selection.remote_endpoint in
  Keeper_types_profile.materialization_defaults_of_content ~path next
  |> Result.map (fun _ -> next)
  |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string

let commit_staged ~path ~original ~staged =
  let commit () =
    try
      if (Unix.lstat path).Unix.st_kind <> Unix.S_REG then
        Error "Sandbox manifest must be a regular file"
      else
      let current = In_channel.with_open_text path In_channel.input_all in
      if not (String.equal current original) then
        Error "imp configuration changed during setup; refresh the selection and retry"
      else if String.equal original staged then Ok ()
      else Fs_compat.save_file_atomic_strict path staged
    with
    | Sys_error reason -> Error reason
    | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error) in
  match File_lock_eio.with_durable_lock_observed ~lock_path:(path ^ ".lock") commit with
  | File_lock_eio.Lock_not_acquired error -> Error (File_lock_eio.durable_lock_error_to_string error)
  | File_lock_eio.Body_completed {value=Error reason; _} -> Error reason
  | File_lock_eio.Body_completed {value=Ok (); release_error=None} -> Ok ()
  | File_lock_eio.Body_completed {value=Ok (); release_error=Some error} ->
    Error ("Selection was written, but releasing its lock failed: " ^ File_lock_eio.durable_lock_error_to_string error)
