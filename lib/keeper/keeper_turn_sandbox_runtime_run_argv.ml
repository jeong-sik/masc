open Keeper_turn_sandbox_runtime_record

(* The cwd of every exec comes from a resolver that already confined it to
   this keeper's playground: Execute and spawn through
   [Keeper_tool_execute_path.resolve_tool_execute_cwd_typed], Read through the
   playground root itself. A path outside it has no container spelling, so the
   answer is the error, never a directory the caller did not name. *)
let container_path_of_host (t : t) ~host_path =
  let host_norm = normalize_path host_path in
  if host_norm = t.host_root
  then Ok t.container_root
  else if String.starts_with ~prefix:(t.host_root ^ "/") host_norm
  then (
    let suffix =
      String.sub
        host_norm
        (String.length t.host_root + 1)
        (String.length host_norm - String.length t.host_root - 1)
    in
    Ok (Filename.concat t.container_root suffix))
  else
    Error
      (Printf.sprintf
         "container_path_of_host: %s is not inside playground %s"
         host_norm
         t.host_root)
;;

let sandbox_environment () =
  Env_keeper_scrub.filter_environment (Unix.environment ())
;;

let run_argv_with_status ?timeout_sec argv =
  Fd_accountant.observe ~kind:Fd_accountant.Docker_spawn (fun () ->
    Process_eio.run_argv_with_status
      ?timeout_sec
      ~env:(sandbox_environment ())
      ~cwd:(Config_dir_resolver.current_working_dir ())
      argv)
;;

let output_for_status ~(stdout : string) ~(stderr : string) =
  match stdout, stderr with
  | "", err -> err
  | out, "" -> out
  | out, err -> out ^ "\n" ^ err
;;

let run_argv_observed
      ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ?output_capture ?stdin_content argv
  =
  Fd_accountant.observe ~kind:Fd_accountant.Docker_spawn (fun () ->
    Process_eio.run_argv_with_completion
      ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ?output_capture ?stdin_content
      ~env:(sandbox_environment ())
      ~cwd:(Config_dir_resolver.current_working_dir ())
      argv)
;;

let status_tuple (completion, stdout, stderr) =
  Process_eio.status_of_completion completion, stdout, stderr
;;

let run_argv_with_status_split
      ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ?output_capture argv
  =
  run_argv_observed ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ?output_capture argv
  |> status_tuple
;;

(* A failed transport can leave a guest effect running. Do not start another
   process in response to an Eio bind error for these requests. The requests
   carry their paths in argv and attach no stdin. *)
let run_build_link_effect ?timeout_sec argv =
  Fd_accountant.observe ~kind:Fd_accountant.Docker_spawn (fun () ->
    let status, _, _ =
      Process_eio.run_argv_with_stdin_and_status_split
        ?timeout_sec ~fallback_policy:Process_eio.Eio_only
        ~env:(sandbox_environment ())
        ~cwd:(Config_dir_resolver.current_working_dir ())
        ~stdin_content:"" argv in
    status)
;;

(* Every request runs, as one helper keeps going past a path that fails, and
   the first failure is the status. A raised failure stops the rest. *)
let run_build_link_effects ?timeout_sec argvs =
  List.fold_left
    (fun status argv ->
      let next = run_build_link_effect ?timeout_sec argv in
      match status with
      | Unix.WEXITED 0 -> next
      | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> status)
    (Unix.WEXITED 0)
    argvs
;;

let run_argv_pipeline_observed ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ~first rest =
  Fd_accountant.observe ~kind:Fd_accountant.Docker_spawn (fun () ->
    Process_eio.run_pipeline_observed
      ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ~first rest)
;;
