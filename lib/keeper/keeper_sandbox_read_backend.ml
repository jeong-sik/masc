(** Read and search use the same exit contract on guest and endpoint lanes.
    The one-shot Docker container mounts the playground read-only. *)

open Keeper_meta_contract
open Keeper_types_profile

let strip_trailing_slashes = Env_config_core.strip_trailing_slashes

let host_playground_root ~config ~(meta : keeper_meta) =
  Keeper_sandbox.host_root_abs_of_meta ~config meta
  |> Keeper_alerting_path.normalize_path_for_check
  |> strip_trailing_slashes

let container_root ~(meta : keeper_meta) =
  Keeper_sandbox.container_root meta.name

(* A backend path and the backend-side root it was admitted under. The root
   is what the opened file is checked against where the file is opened
   (#35934): the host decides on a path's spelling, the backend's open
   follows its symlinks, and only the backend sees what that open reached. *)
type confined_path = { path : string; root : string }

let confined_path_of_host_impl ~read_authority ~(config : Workspace.config) ~(meta : keeper_meta) ~host_path
    : (confined_path, string) result =
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
  | Endpoint_owned ->
    let open Result.Syntax in
    let* remote_workspace_root =
      (match read_authority with
       | None -> Keeper_sandbox_remote_lane.workspace_root ~config ~meta
       | Some authority -> Keeper_sandbox_remote_lane.with_read_authority_endpoint authority ~config ~meta
           (fun endpoint -> Ok (Keeper_sandbox_remote.workspace_root endpoint)))
    in
    let* lane = Keeper_sandbox_remote_lane.path_lane meta in
    (match
       Keeper_remote_path.host_to_remote ~lane ~base_path:config.base_path
         ~remote_workspace_root ~keeper:meta.name host_path
     with
     | Ok path ->
       Ok { path; root = Keeper_remote_path.normalize_remote remote_workspace_root }
     | Error refusal ->
       (* Only what the keeper's own tree refused may be a path under the
          endpoint's declared roots (#38593): the endpoint's own name, read as
          itself. A name in the tree always translates, however a declared
          root is spelled. *)
       let* declared =
         (match read_authority with
          | None -> Keeper_sandbox_remote_lane.declared_endpoint_match ~config ~meta host_path
          | Some authority -> Ok (Keeper_sandbox_remote_lane.read_authority_declared_match authority host_path))
       in
       (match declared with
        | Some { Exec_policy_paths.root; path } -> Ok { path; root }
        | None -> Error (Keeper_remote_path.jail_refusal_to_string refusal)))
  | Shared_mount ->
    let host_root = host_playground_root ~config ~meta in
    let host_norm =
      Keeper_alerting_path.normalize_path_for_check host_path
      |> strip_trailing_slashes
    in
    let croot = container_root ~meta in
    if host_norm = host_root then Ok { path = croot; root = croot }
    else if String.starts_with ~prefix:(host_root ^ "/") host_norm then
      let suffix =
        String.sub host_norm
          (String.length host_root + 1)
          (String.length host_norm - String.length host_root - 1)
      in
      Ok { path = Filename.concat croot suffix; root = croot }
    else
      Error
        (Printf.sprintf
           "container_path_of_host: %s is not inside playground %s"
           host_norm host_root)

let container_path_of_host_impl ~read_authority ~config ~meta ~host_path =
  Result.map (fun confined -> confined.path)
    (confined_path_of_host_impl ~read_authority ~config ~meta ~host_path)

let container_path_of_host ~config ~meta ~host_path =
  container_path_of_host_impl ~read_authority:None ~config ~meta ~host_path

let container_path_of_host_with_authority ~read_authority ~config ~meta ~host_path =
  container_path_of_host_impl ~read_authority:(Some read_authority) ~config ~meta ~host_path

let confined_path_of_host ~config ~meta ~host_path =
  confined_path_of_host_impl ~read_authority:None ~config ~meta ~host_path

(* Argv prefix kept private — distinct from keeper_tool_command_runtime's bash
   argv to avoid coupling the two surfaces. The trailing
   [program ; arg1 ; ... ] is appended by the caller via
   [build_docker_argv ~command_argv]. *)
let build_docker_argv ~image ~limits ~container_name ~base_path ~host_root ~croot
    ~uid ~gid ~seccomp_args ~secret_args ~command_argv =
  let launch = Keeper_sandbox_docker_launch.resolve ~image ~limits in
  Keeper_sandbox_runtime.docker_command_argv ()
  @ [
      "run";
      "--rm";
      "--name";
      container_name;
      "-i";
      "--user";
      Printf.sprintf "%d:%d" uid gid;
    ]
  @ Keeper_sandbox_runtime.docker_run_pull_never_args ()
  @ Keeper_sandbox_runtime.docker_sandbox_env_args
      ~base_path
  @ launch.resource_args
  @ Env_config_sandbox.Hardening.read_only_rootfs_args
  @ [ "--cap-drop=ALL"
    ; "--security-opt"
    ; "no-new-privileges"
  ]
  @ seccomp_args
  @ [
    "-v"; host_root ^ ":" ^ croot ^ ":ro";
    "--workdir"; croot;
    "--network"; "none";
  ]
  @ Keeper_sandbox_runtime.docker_workspace_state_mount_args
      ~base_path
  @ secret_args
  @ [
    "--entrypoint"; "";
    launch.image;
  ]
  @ command_argv

type exit_payload = Stdout | Diagnostic | Status_only
type exits = (int * exit_payload) list
type capture = Text of int | Bytes of { stdout_limit : int option }

let default_exits = [ 0, Stdout ]

let selected_output ~(exits : exits) = function
  | Unix.WEXITED code -> List.assoc_opt code exits
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> None

let take limit bytes =
  if String.length bytes <= limit then bytes else String.sub bytes 0 limit

(* Never concatenate two full previews to keep just the beginning of the
   error. The caller decides which exits actually need a diagnostic. *)
let diagnostic ~limit ~stdout ~stderr =
  if String.equal stderr "" then take limit stdout
  else if String.length stderr >= limit then take limit stderr
  else
    let separator = if String.ends_with ~suffix:"\n" stderr then "" else "\n" in
    let remaining = limit - String.length stderr - String.length separator in
    String.concat "" [ stderr; separator; take remaining stdout ]

let payload ~capture ~stdout ~stderr output =
  match capture, output with
  | _, Status_only -> Ok ""
  | Text limit, Stdout -> Ok (take limit stdout)
  | Text limit, Diagnostic -> Ok (diagnostic ~limit ~stdout ~stderr)
  | Bytes { stdout_limit }, (Stdout | Diagnostic) ->
    if Option.exists (fun limit -> String.length stdout > limit) stdout_limit then
      Error (Process_output_capture.stdout_error_message Stdout_limit_exceeded)
    else Ok stdout

let classify_endpoint ~lane ~endpoint_name ~exits ~capture outcome =
  match (outcome : Masc_exec.Sandbox_target.run_outcome) with
  | Transport_failed { reason; stderr; _ } ->
    Error
      (Printf.sprintf
         "%s_read_transport_failed: endpoint=%s reason=%s stderr=%s"
         lane endpoint_name reason (Exec_policy.truncate_for_log stderr))
  | Ran { status; stdout; stderr; output_files = _ } ->
    match selected_output ~exits status with
    | Some output ->
      Result.map (fun body -> status, body) (payload ~capture ~stdout ~stderr output)
    | None ->
      match status with
      | Unix.WEXITED code ->
        Error (Printf.sprintf "%s_read_failed: endpoint=%s exit=%d stderr=%s"
          lane endpoint_name code (Exec_policy.truncate_for_log stderr))
      | Unix.WSIGNALED signal ->
        Error (Printf.sprintf "%s_read_signaled: endpoint=%s signal=%d stderr=%s"
          lane endpoint_name signal (Exec_policy.truncate_for_log stderr))
      | Unix.WSTOPPED signal ->
        Error (Printf.sprintf "%s_read_stopped: endpoint=%s signal=%d"
          lane endpoint_name signal)
;;

let classify_read_outcome ~lane ~endpoint_name ~exits ~max_bytes outcome =
  if max_bytes < 0 then Error "negative read byte limit"
  else classify_endpoint ~lane ~endpoint_name ~exits ~capture:(Text max_bytes) outcome
;;

let run_endpoint_command_with_status
    ~purpose
    ~acquire_endpoint
    ~exits
    ~(config : Workspace.config)
    ~(meta : keeper_meta)
    ~command_argv
    ~capture
    ~timeout_sec
    ()
  =
  let open Result.Syntax in
  let host_root = host_playground_root ~config ~meta in
  let* endpoint = acquire_endpoint ~cwd:host_root in
  let* lane = Keeper_sandbox_remote_lane.path_lane meta in
  let* cwd =
    Keeper_remote_path.host_to_remote ~lane ~base_path:config.base_path
      ~remote_workspace_root:(Keeper_sandbox_remote.workspace_root endpoint)
      ~keeper:meta.name
      host_root
    |> Result.map_error Keeper_remote_path.jail_refusal_to_string
  in
  let stdout_mode =
    match capture with
    | Bytes _ -> Keeper_sandbox_remote.Binary_bytes
    | Text _ -> Keeper_sandbox_remote.Text_capture
  in
  let runner = Keeper_sandbox_remote.runner ~purpose ~stdout_mode ~timeout_sec endpoint in
  let outcome =
    runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
      ~argv:command_argv ~env:[||] ~cwd:(Some cwd)
  in
  let lane =
    Keeper_sandbox_remote.lane_prefix (Keeper_sandbox_remote.transport endpoint)
  in
  let endpoint_name = Keeper_sandbox_remote.name endpoint in
  classify_endpoint ~lane ~endpoint_name ~exits ~capture outcome
;;

type read_dispatch =
  | Turn_runtime of Keeper_sandbox_factory.runtime_binding
  | Remote_dispatch
  | Attached_guest
      (** The guest reached without a turn: named by the keeper and the base
          path, never started by this read. *)
  | Docker_fallback

let binding_profile (binding : Keeper_sandbox_factory.runtime_binding) =
  match binding.guest_profile with
  | Docker_guest -> Docker
  | Micro_vm_guest -> Micro_vm
;;

let profile_contract_mismatch ~expected ~actual =
  Printf.sprintf
    "sandbox profile contract mismatch: caller expected %s but the turn factory froze %s"
    (sandbox_profile_to_string expected)
    (sandbox_profile_to_string actual)
;;

(* TEL-OK: pure fail-closed route selection. The selected backend performs and
   reports the read effect in [run_command_with_status] below. *)
let resolve_read_dispatch ~turn_sandbox_factory ~(meta : keeper_meta) ~cwd =
  let contract_holds actual =
    if actual = meta.sandbox_profile
    then Ok ()
    else Error (profile_contract_mismatch ~expected:meta.sandbox_profile ~actual)
  in
  let resolved = Keeper_sandbox_factory.resolve_opt turn_sandbox_factory ~cwd in
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
  (* The tree is on the endpoint: whatever runtime the factory holds is the
     way to reach it (a guest), never a place to read from directly. *)
  | Endpoint_owned ->
    (match resolved with
     | Runtime binding ->
       Result.map (fun () -> Remote_dispatch) (contract_holds (binding_profile binding))
     | Remote_ssh_profile ->
       Result.map (fun () -> Remote_dispatch) (contract_holds Remote_ssh)
     (* Holding no factory means holding no lifecycle authority over the
        guest, and reaching a running guest needs none: its name comes from
        the keeper and the base path, and it outlives the turn that booted
        it. Refusing here reported a reachable tree as unreachable. *)
     | No_factory ->
       (match meta.sandbox_profile with
        | Remote_ssh -> Ok Remote_dispatch
        | Micro_vm -> Ok Attached_guest
        | Docker ->
          Error "docker_has_no_remote_lane: a docker keeper's tree is a shared mount"))
  | Shared_mount ->
    (match resolved with
     | Runtime binding ->
       Result.map (fun () -> Turn_runtime binding) (contract_holds (binding_profile binding))
     | Remote_ssh_profile ->
       Error (profile_contract_mismatch ~expected:meta.sandbox_profile ~actual:Remote_ssh)
     | No_factory ->
       (match meta.sandbox_profile with
        | Docker -> Ok Docker_fallback
        (* Unreachable while [tree_location_of_profile Micro_vm] is
           [Endpoint_owned]; kept so a profile whose tree moves to a shared
           mount has to state its own answer rather than inherit Docker's. *)
        | Micro_vm ->
          Error
            "microvm_read_refuses_docker_substitution: a microVM keeper's tree is not reachable through a Docker container"
        | Remote_ssh -> Ok Remote_dispatch))
;;

(* Docker launch policy is independent of result selection. Reusable and
   one-shot containers both run with the sandbox environment and split pipes. *)
let run_docker ~base_path ~exits ~head_program ~timeout_sec ~capture request launch =
  let open Result.Syntax in
  let module Guest = Keeper_sandbox_read_docker in
  let* argv = launch ~command_argv:(Guest.argv request) in
  let run = Keeper_turn_sandbox_runtime_run_argv.run_argv_with_status_split in
  let status, stdout, stderr =
    match capture with
    | Text _ ->
      let status, stdout, stderr = run ~timeout_sec argv in
      status, Ok stdout, stderr
    | Bytes { stdout_limit } ->
      let capture_dir = Common.masc_dir_from_base_path ~base_path in
      let (status, _, stderr), stdout =
        Process_output_capture.with_stdout_bytes ?stdout_limit ~capture_dir
          (fun output_capture -> run ~output_capture ~timeout_sec argv)
      in
      status, stdout, stderr
  in
  let* status, stderr =
    Guest.observe request ~status ~stderr
    |> Result.map_error (fun detail ->
      Printf.sprintf "docker_%s_read_transport_failed: %s" head_program detail)
  in
  match selected_output ~exits status, stdout with
  | Some Status_only, _ -> Ok (status, "")
  | _, Error reason ->
    Error (Printf.sprintf "docker_%s_failed: status=%s stdout capture: %s"
      head_program (Process_exit_text.label status) (Process_output_capture.stdout_error_message reason))
  | Some ((Stdout | Diagnostic) as output), Ok stdout ->
    Result.map (fun body -> status, body) (payload ~capture ~stdout ~stderr output)
  | None, Ok stdout ->
    let output : Keeper_sandbox_exec_failure.docker_output =
      match capture with
      | Text _ -> Read_text (Keeper_turn_sandbox_runtime_run_argv.output_for_status ~stdout ~stderr)
      | Bytes _ -> Read_bytes { stdout; stderr }
    in
    Error (Keeper_sandbox_exec_failure.docker_exec_error ~head_program ~status ~output)

type command_failure =
  | Guest_not_running of string
  | Command_failed of string

let command_failure_to_string = function
  | Guest_not_running detail | Command_failed detail -> detail

let run_captured ?(purpose = Keeper_sandbox_remote.Keeper_command)
    ?read_authority ?turn_sandbox_factory
    ~exits
    ~config ~(meta : keeper_meta)
    ~(command_argv : string list) ~capture
    ~(timeout_sec : float) () : (Unix.process_status * string, command_failure) result =
  let open Result.Syntax in
  let failed result = Result.map_error (fun detail -> Command_failed detail) result in
  let* head_program =
    match command_argv with
    | [] -> Error (Command_failed "run_command_with_status: command_argv is empty")
    | program :: _ -> Ok program
  in
  let* () = match capture with
    | Text limit when limit < 0 -> Error (Command_failed "negative read byte limit")
    | Text _ | Bytes _ -> Ok ()
  in
  let docker = run_docker ~base_path:config.Workspace.base_path
      ~exits ~head_program ~timeout_sec ~capture in
  match read_authority with
  | Some authority ->
    Keeper_sandbox_remote_lane.with_read_authority_endpoint ~timeout_sec authority ~config ~meta (fun endpoint ->
      run_endpoint_command_with_status ~purpose
        ~acquire_endpoint:(fun ~cwd:_ -> Ok endpoint)
        ~exits ~config ~meta ~command_argv ~capture ~timeout_sec ())
    |> failed
  | None ->
    let cwd = host_playground_root ~config ~meta in
    match resolve_read_dispatch ~turn_sandbox_factory ~meta ~cwd with
    | Error detail -> Error (Command_failed detail)
    | Ok Remote_dispatch ->
      (* The connection to an SSH endpoint belongs to the server's own domain,
         and a recall checks the sources of a Keeper's memory on a worker
         domain. A read handed over goes on when its caller is cancelled: it
         ends within its own time and leaves nothing on the endpoint. *)
      Eio_context.run_on_owner_domain (fun () ->
        run_endpoint_command_with_status ~purpose
          ~acquire_endpoint:(fun ~cwd ->
            Keeper_sandbox_remote_lane.endpoint ~purpose ?turn_sandbox_factory
              ~access:Keeper_sandbox_remote.Read_only ~config ~meta ~cwd ())
          ~exits ~config ~meta ~command_argv ~capture ~timeout_sec ())
      |> failed
    | Ok Attached_guest ->
      (* Apple endpoint admission observes guest ownership and state before
         returning; other backends rely on exec. After an error, a separate
         absence observation can replace it with a confirmed fact. *)
      (match
         run_endpoint_command_with_status ~purpose
           ~acquire_endpoint:(fun ~cwd:_ ->
             Keeper_sandbox_remote_lane.attached_guest_endpoint ~purpose ~timeout_sec
               ~access:Keeper_sandbox_remote.Read_only ~config ~meta ())
           ~exits ~config ~meta ~command_argv ~capture ~timeout_sec ()
       with
       | Ok _ as ok -> ok
       | Error message ->
         let absence_timeout_sec = Float.min timeout_sec 3.0 in
         (match
            Keeper_turn_sandbox_runtime.microvm_guest_absence_reason
              ~timeout_sec:absence_timeout_sec ~config ~meta ()
          with
          | Some reason -> Error (Guest_not_running reason)
          | None -> Error (Command_failed message)))
    | Ok (Turn_runtime { runtime; _ }) ->
      failed @@
      let* request = Keeper_sandbox_read_docker.prepare ~exits command_argv in
      docker request (fun ~command_argv ->
        Keeper_turn_sandbox_runtime.exec_argv ~validate_cached_container:true
          ~timeout_sec runtime ~cwd ~command_argv)
    | Ok Docker_fallback ->
      failed @@
      let* request = Keeper_sandbox_read_docker.prepare ~exits command_argv in
      match
        Keeper_sandbox_image_resolver.for_keeper ~base_path:config.Workspace.base_path meta
      with
      | Error error -> Error (Keeper_turn_sandbox_runtime.image_unresolved_message error)
      | Ok pinned ->
        let image = pinned.Keeper_sandbox_image_catalog.reference in
        match
          Keeper_sandbox_runtime.ensure_keeper_sandbox_image_present_with_class
            ~image ~timeout_sec
        with
        | Error failure ->
          Error
            (Keeper_sandbox_runtime.docker_image_preflight_failure_message
               ~prefix:(Printf.sprintf "docker_%s_failed" head_program)
               failure)
        | Ok () ->
        match Keeper_sandbox_runtime.ensure_keeper_sandbox_runtime ~timeout_sec with
        | Error err -> Error err
        | Ok seccomp_args ->
          let host_root = host_playground_root ~config ~meta in
          let croot = container_root ~meta in
          let container_name =
            Keeper_sandbox_container_name.fresh_docker ~started_at:(Time_compat.now ())
              (Keeper_sandbox_container_name.Docker_read { keeper_name = meta.name })
            |> Keeper_sandbox_container_name.to_string
          in
          let uid = Unix.getuid () in
          let gid = Unix.getgid () in
          match
            Keeper_secret_projection.docker_args_for_keeper
              ~base_path:config.base_path
              ~keeper_name:meta.name
              ~container_name
              ()
          with
          | Error err -> Error ("docker_read_failed: secret_projection: " ^ err)
          | Ok secret_projection ->
          Eio_guard.protect ~finally:secret_projection.cleanup (fun () ->
            docker request (fun ~command_argv ->
              Ok (build_docker_argv ~image ~limits:meta.docker_limits ~container_name ~base_path:config.base_path
                ~host_root ~croot ~uid ~gid ~seccomp_args
                ~secret_args:secret_projection.docker_args ~command_argv)))

let run_command_bytes ?purpose ?read_authority ?turn_sandbox_factory ?(ok_exit_codes = [ 0 ])
    ~config ~meta ~command_argv ~timeout_sec () =
  let exits = List.map (fun code -> code, Stdout) ok_exit_codes in
  run_captured ?purpose ?read_authority ?turn_sandbox_factory ~exits ~config ~meta
    ~command_argv ~capture:(Bytes { stdout_limit = None }) ~timeout_sec ()

let run_command_with_status ?read_authority ?turn_sandbox_factory ?(exits = default_exits)
    ~config ~meta ~command_argv ~max_bytes ~timeout_sec () =
  run_captured ?read_authority ?turn_sandbox_factory ~exits ~config ~meta
    ~command_argv ~capture:(Text max_bytes) ~timeout_sec ()
  |> Result.map_error command_failure_to_string

let run_command ?read_authority ?turn_sandbox_factory ?exits ~config ~meta
    ~command_argv ~max_bytes ~timeout_sec () =
  run_command_with_status ?read_authority ?turn_sandbox_factory
    ?exits ~config ~meta ~command_argv ~max_bytes ~timeout_sec ()
  |> Result.map snd

type read_error =
  | Missing_file of string
  | Not_a_file of string
  | Read_failed of string
  | Read_refused of string

let read_error_to_string = function
  | Missing_file detail
  | Not_a_file detail
  | Read_failed detail
  | Read_refused detail -> detail

(* Sandbox read containment (#35934).

   The host admits a path by its spelling ({!confined_path_of_host_impl}),
   but the file is opened inside the backend, whose open follows every
   symlink on the way. A link inside the tree that names a file outside it
   passed the host's check and was opened for real. So the decision is made
   on the object the open returned, where it was opened: the script opens
   the path once onto stdin, asks the kernel which file that descriptor is
   ([/proc/self/fd/0], a Linux guest -- every backend here is one), and
   refuses it unless it lies under the root. The reader then consumes that
   same descriptor. Nothing is opened twice, so there is no window between
   the check and the read for a link to be swapped in.

   The root the opened file is compared with is the root as configured (the
   container mount target, the endpoint's workspace or declared root), never
   one resolved in the backend at read time. A keeper that can write the
   root's parent could replace the root with a symlink to [/]; a root
   resolved per read would then admit every file. No lane resolves its root
   once when it is bound, so the configured spelling is the trusted value,
   and the script refuses with [Root_moved] unless the root still resolves
   to exactly that spelling. A root configured through a symlink is refused
   the same way: it has to name its resolved directory.

   The open is [command exec <]: a plain [exec <] that fails makes dash
   exit 2 before [|| exit] runs. After the open the descriptor must still be
   a regular file, so a FIFO or device swapped in after the [-f] test is
   refused instead of read. A FIFO swapped in between that test and the open
   blocks the open itself until the read timeout ends the run: sh has no
   non-blocking open.

   The script says why it read nothing with exit codes it chooses; the
   reader classifies by them, never by stderr. The root, the path and the
   numbers are positional arguments of [sh], never spliced into the script.
   [exec <] opens the file before the pipeline, whose status is its last
   command's, so an unreadable file still ends with its own exit. *)
type confined_open_refusal =
  | Path_missing
  | Not_a_regular_file
  | Open_failed
  | Outside_root
  | Opened_file_unresolved
  | Root_moved

let confined_open_exit = function
  | Path_missing -> 3
  | Not_a_regular_file -> 4
  | Open_failed -> 5
  | Outside_root -> 6
  | Opened_file_unresolved -> 7
  | Root_moved -> 8

let confined_open_refusals =
  [ Path_missing; Not_a_regular_file; Open_failed; Outside_root; Opened_file_unresolved; Root_moved ]

let confined_open_refusal_of_exit code =
  List.find_opt (fun refusal -> confined_open_exit refusal = code) confined_open_refusals

let confined_open_exits = List.map confined_open_exit confined_open_refusals
let confined_exits = (0, Stdout) :: List.map (fun code -> code, Status_only) confined_open_exits

(* [$1] is the root as configured, [$2] the path. A root of [/] admits every
   file; any other root admits itself and what lies below it. [cd -P] and
   [pwd -P] are shell builtins, so resolving the root needs no program. *)
let confined_open_prelude =
  Printf.sprintf
    {|if [ ! -e "$2" ]; then exit %d; fi; if [ ! -f "$2" ]; then exit %d; fi; command exec < "$2" || exit %d; o=$(readlink /proc/self/fd/0) || exit %d; [ -f /proc/self/fd/0 ] || exit %d; r=$(cd -P -- "$1" && pwd -P) || exit %d; [ "$r" = "$1" ] || exit %d; case "$1" in /) ;; *) case "$o" in "$1"|"$1"/*) ;; *) exit %d;; esac;; esac; |}
    (confined_open_exit Path_missing)
    (confined_open_exit Not_a_regular_file)
    (confined_open_exit Open_failed)
    (confined_open_exit Opened_file_unresolved)
    (confined_open_exit Not_a_regular_file)
    (confined_open_exit Opened_file_unresolved)
    (confined_open_exit Root_moved)
    (confined_open_exit Outside_root)

type confined_read =
  | Line_window of { start_line : int; max_bytes : int }
  | Byte_prefix of { max_bytes : int }
  | Whole_file

(* A window that starts past line 1 streams from that line, so the byte bound
   applies to the window and not to the file's prefix. Bounding the prefix
   left every line after the first [max_bytes] unreachable to Read. *)
let confined_read_argv ~(confined : confined_path) read =
  let body, operands =
    match read with
    | Line_window { start_line; max_bytes } ->
      ( {|if [ "$3" -le 1 ]; then head -c "$4"; else tail -n +"$3" | head -c "$4"; fi|}
      , [ string_of_int start_line; string_of_int (max 0 max_bytes) ] )
    | Byte_prefix { max_bytes } ->
      ({|head -c "$3"|}, [ string_of_int (max 0 max_bytes) ])
    | Whole_file -> ({|exec cat|}, [])
  in
  [ "sh"; "-c"; confined_open_prelude ^ body; "sh"; confined.root; confined.path ]
  @ operands

let read_error_of_refusal ~profile_label ~visible_path = function
  | Path_missing ->
    Missing_file
      (Printf.sprintf
         "%s_read_failed: path_not_found: %s (no file there; verify the path \
          before calling Read)"
         profile_label visible_path)
  | Not_a_regular_file ->
    Not_a_file
      (Printf.sprintf
         "%s_read_failed: path_is_not_a_file: %s (Read requires a regular \
          file; to list a directory use Execute with ls, e.g. \
          argv=['ls','-la','%s'])"
         profile_label visible_path visible_path)
  | Open_failed ->
    Read_failed
      (Printf.sprintf "%s_read_failed: open_failed: %s" profile_label visible_path)
  | Outside_root ->
    Read_refused
      (Printf.sprintf
         "%s_read_refused: path_resolves_outside_sandbox: %s (a symlink on the \
          way leads to a file outside the sandbox root)"
         profile_label visible_path)
  | Opened_file_unresolved ->
    Read_failed
      (Printf.sprintf
         "%s_read_failed: opened_file_unresolved: %s (the backend could not \
          resolve the opened file or the sandbox root, so containment was \
          not proven)"
         profile_label visible_path)
  | Root_moved ->
    Read_refused
      (Printf.sprintf
         "%s_read_refused: sandbox_root_moved: %s (the sandbox root no longer \
          resolves to the directory it was configured as; a configured root \
          must name its resolved directory)"
         profile_label visible_path)

(* The request that selects the guest reader also owns the capture policy. *)
let run_confined_read ?read_authority ?turn_sandbox_factory ~config ~(meta : keeper_meta)
    ~confined ~read ~timeout_sec () =
  let capture =
    match read with
    | Line_window { max_bytes; _ } -> Text max_bytes
    | Byte_prefix { max_bytes } -> Bytes { stdout_limit = Some max_bytes }
    | Whole_file -> Bytes { stdout_limit = None }
  in
  let profile_label = Keeper_types_profile.sandbox_profile_to_string meta.sandbox_profile in
  match
    run_captured ?read_authority ?turn_sandbox_factory
      ~exits:confined_exits
      ~config ~meta
      ~command_argv:(confined_read_argv ~confined read)
      ~capture ~timeout_sec ()
  with
  | Error failure -> Error (Read_failed (command_failure_to_string failure))
  | Ok (Unix.WEXITED 0, body) -> Ok body
  | Ok (Unix.WEXITED code, _) ->
    (match confined_open_refusal_of_exit code with
     | Some refusal -> Error (read_error_of_refusal ~profile_label ~visible_path:confined.path refusal)
     (* [confined_exits] admits only 0 and the refusal exits. *)
     | None ->
       Error
         (Read_failed
            (Printf.sprintf "%s_read_failed: unexpected exit %d for %s"
               profile_label code confined.path)))
  | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
    Error
      (Read_failed
         (Printf.sprintf "%s_read_failed: unexpected status for %s"
            profile_label confined.path))

let read_file ?read_authority ?turn_sandbox_factory ?(start_line = 1) ~config ~(meta : keeper_meta)
    ~host_path ~(max_bytes : int) ~(timeout_sec : float) () : (string, read_error) result =
  if max_bytes < 0 then Error (Read_failed "negative read byte limit")
  else match confined_path_of_host_impl ~read_authority ~config ~meta ~host_path with
  | Error detail -> Error (Read_failed detail)
  | Ok confined ->
    let profile_label =
      Keeper_types_profile.sandbox_profile_to_string meta.sandbox_profile
    in
    let read () =
      (* [max_bytes] used to be spent on [cat]'s finished output: the child
         wrote the whole file and the drainer read every byte to EOF, and only
         then was the first [max_bytes] kept. A Read asks for up to
         [Tool_shard_limits.read_file_default_max_bytes] (20,000 B) and keeps
         the most whole lines that fit the ceiling of its lane, so a Read of a
         large file paid a whole read and a whole pipe transfer to answer
         with a few pages.
         Retention was already capped -- Process_eio keeps head 8 MiB plus
         tail 256 KiB -- so what moves here is the production and the
         transfer, not the heap.

         [head -c] puts the limit on the producer. It also closes a trap that
         no caller has reached yet: asked for more than that head cap, the old
         path returned head, then "(truncated N bytes)", then tail, cut to
         [max_bytes] -- which is not a prefix of anything.

         The producer bounds binary prefixes in the same way. *)
      run_confined_read ?read_authority ?turn_sandbox_factory ~config ~meta
        ~confined ~read:(Line_window { start_line; max_bytes })
        ~timeout_sec ()
    in
    if
      Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile
      = Keeper_types_profile_sandbox.Endpoint_owned
    then read ()
    else
      (* A shared tree is also on this host, so a missing path is refused
         before a sandbox process is spent on it. *)
      match Unix.stat host_path with
      | { Unix.st_kind = Unix.S_DIR; _ } ->
        Error
          (Not_a_file
             (Printf.sprintf
                "%s_read_failed: path_is_directory: %s (Read requires a file; to \
                 list a directory use Execute with ls, e.g. argv=['ls','-la','%s'])"
                profile_label confined.path confined.path))
      | { Unix.st_kind =
            ( Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
            | Unix.S_SOCK )
        ; _
        } -> read ()
      | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        Error (read_error_of_refusal ~profile_label ~visible_path:confined.path Path_missing)
      | exception Unix.Unix_error (error, operation, _) ->
        Error
          (Read_failed
             (Printf.sprintf "%s_read_failed: %s(%s): %s" profile_label
                operation confined.path (Unix.error_message error)))

let read_complete_file ?read_authority ?turn_sandbox_factory ~config ~(meta : keeper_meta) ~host_path ~timeout_sec () =
  match confined_path_of_host_impl ~read_authority ~config ~meta ~host_path with
  | Error _ as error -> error
  | Ok confined ->
    run_confined_read ?read_authority ?turn_sandbox_factory ~config ~meta
      ~confined ~read:Whole_file ~timeout_sec ()
    |> Result.map_error read_error_to_string

let read_raw_prefix ?read_authority ?turn_sandbox_factory ~config ~(meta : keeper_meta)
    ~host_path ~max_bytes ~timeout_sec () =
  if max_bytes <= 0 then
    Error (Read_failed "Raw prefix byte limit must be positive")
  else
  (* The guest bounds production with head -c. Its open result classifies
     the path even on a shared mount that is unavailable on this host. *)
  match confined_path_of_host_impl ~read_authority ~config ~meta ~host_path with
  | Error detail -> Error (Read_failed detail)
  | Ok confined ->
    run_confined_read ?read_authority ?turn_sandbox_factory ~config ~meta
      ~confined ~read:(Byte_prefix { max_bytes }) ~timeout_sec ()
