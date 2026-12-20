(** Format sandbox backend failures for the operation that owns the attempt. *)

let status_label = Process_exit_text.label

type docker_output =
  | Command_output of string
  | Read_text of string
  | Read_bytes of string

let docker_exec_error ~head_program ~status ~output =
  match status with
  | Unix.WEXITED code ->
    let detail =
      match output with
      | Command_output out -> Keeper_sandbox_runtime.docker_failure_output_for_log out
      | Read_text out -> Exec_policy.truncate_for_log out
      | Read_bytes bytes ->
        Printf.sprintf "binary_bytes=%d sha256=%s" (String.length bytes)
          Agent_core_sha256.(digest_string bytes |> to_hex)
    in
    Printf.sprintf "docker_%s_failed: exit=%d output=%s" head_program code detail
  | Unix.WSIGNALED signal -> Printf.sprintf "docker_%s_signaled: signal=%d" head_program signal
  | Unix.WSTOPPED signal -> Printf.sprintf "docker_%s_stopped: signal=%d" head_program signal
;;

let payload_failure_message ~prefix ~status ~stderr =
  Printf.sprintf "%s (%s): %s" prefix (status_label status)
    (Exec_policy.truncate_for_log (Observability_redact.redact_text (String.trim stderr)))
;;

(* What a probe found by container name right after [docker run] failed. It
   reads [.State.Running] of a container of that name: [stopped] means one
   exists and is not running (a run that failed at create leaves one in
   [Created], and so does another start's stopped container of the same name),
   [absent] means none exists. It does not say which turn created it. *)
let container_state_after_failed_run_label = function
  | Ok Keeper_sandbox_runtime.Docker_container_running -> "running"
  | Ok Keeper_sandbox_runtime.Docker_container_stopped -> "stopped"
  | Ok Keeper_sandbox_runtime.Docker_container_absent -> "absent"
  | Error _ -> "unknown"
;;

let docker_run_failure_message
      ?base_path_hash
      ?keeper_name
      ?container_kind
      ?network_label
      ?container_state
      ~prefix
      ~image
      ~status
      ~output
      ()
  =
  let truncated = String.trim (Keeper_sandbox_runtime.docker_failure_output_for_log output) in
  let output_label = if String.equal truncated "" then "<no output>" else truncated in
  let mount_failure_context =
    Keeper_sandbox_runtime.docker_mount_failure_context_suffix
      ?base_path_hash
      ?keeper_name
      ~image
      ?container_kind
      ?network_label
      output
  in
  let container_state_field =
    match container_state with
    | None -> ""
    | Some state ->
      Printf.sprintf " container_after_run=%s" (container_state_after_failed_run_label state)
  in
  (* The fields that name the cause come before the output: the output can run
     to 4 KiB on a mount failure and a reader that cuts the head must still
     see them. *)
  Printf.sprintf
    "%s: status=%s%s output=%s%s"
    prefix
    (status_label status)
    container_state_field
    output_label
    mount_failure_context
;;

let docker_failure_message ~image ~status ~output =
  let status = status_label status in
  let truncated = Keeper_sandbox_runtime.docker_failure_output_for_log output in
  let output_label = if String.trim truncated = "" then "<no output>" else truncated in
  let missing_cwd_hint =
    match Keeper_sandbox_stderr_classifier.classify_exec_stderr_hint output with
    | Some Keeper_sandbox_stderr_classifier.Missing_cwd_directory ->
      " hint=cwd_not_directory: create or repair the sandbox repo checkout first, \
       then retry with that directory as cwd."
    | None -> ""
  in
  let mount_failure_context =
    Keeper_sandbox_runtime.docker_mount_failure_context_suffix
      ~image ~status_label:status output
  in
  Printf.sprintf
    "sandbox docker exec failed (%s, %s): %s%s%s"
    image
    status
    output_label
    missing_cwd_hint
    mount_failure_context
;;
