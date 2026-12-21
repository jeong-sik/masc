open Keeper_turn_sandbox_runtime_record
open Keeper_turn_sandbox_runtime_run_argv
open Keeper_turn_sandbox_runtime_container
open Keeper_turn_sandbox_runtime_start

let rewrite_command_argv (t : t) command_argv =
  List.map
    (fun arg ->
      let rewritten =
        Keeper_sandbox_runtime.rewrite_host_root_to_container_root
          ~host_root:t.host_root
          ~container_root:t.container_root
          arg
      in
      if String.equal t.raw_host_root t.host_root
      then rewritten
      else
        Keeper_sandbox_runtime.rewrite_host_root_to_container_root
          ~host_root:t.raw_host_root
          ~container_root:t.container_root
          rewritten)
    command_argv
;;

let docker_argv t ~container_name ~container_cwd ~stdin command_argv =
  exec_prefix t ~container_cwd ~stdin
  @ (container_name :: rewrite_command_argv t command_argv)
;;

(* An exit code, even 126 or 127, cannot tell whether the program acted.
   Check the container before submitting a command. A later observation
   can only inform the next request. *)
let exec_argv ?stdin ?timeout_sec ~validate_cached_container (t : t) ~cwd ~command_argv =
  let open Result.Syntax in
  let* () = docker_exec_only t in
  let* container_cwd = container_path_of_host t ~host_path:cwd in
  let* container_name =
    ensure_started ~validate_running:validate_cached_container ?timeout_sec t
  in
  Ok (docker_argv t ~container_name ~container_cwd
        ~stdin:(Option.value stdin ~default:false) command_argv)
;;

let run_exec_observed
      ?(stdin_content : string option)
      ?on_stdout_chunk
      ?on_stderr_chunk
      ?timeout_sec
      ?capture_dir
      (t : t)
      ~(cwd : string)
      ~(command_argv : string list)
  =
  match
    exec_argv
      ~stdin:(Option.is_some stdin_content)
      ?timeout_sec
      ~validate_cached_container:true
      t
      ~cwd
      ~command_argv
  with
  | Error _ as err -> err
  | Ok argv ->
    let run ?output_capture () =
      run_argv_observed
        ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ?output_capture ?stdin_content argv
    in
    let (completion, stdout, stderr), files =
      match capture_dir with
      | None -> run (), None
      | Some capture_dir ->
        let result, files =
          Process_output_capture.with_capture ~capture_dir (fun output_capture ->
            run ~output_capture ())
        in
        result, Some files
    in
    Ok (completion, stdout, stderr, files)
;;

let run_exec_with_status_split
      ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ?timeout_sec
      t ~cwd ~command_argv
  =
  run_exec_observed
    ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ?timeout_sec
    t ~cwd ~command_argv
  |> Result.map (fun (completion, stdout, stderr, _) ->
    Process_eio.status_of_completion completion, stdout, stderr)
;;

let run_exec_with_output_files
      ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ?timeout_sec
      ~capture_dir t ~cwd ~command_argv
  =
  run_exec_observed
    ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ?timeout_sec
    ~capture_dir t ~cwd ~command_argv
  |> Result.map (fun (completion, stdout, stderr, files) ->
    Process_eio.status_of_completion completion, stdout, stderr, files)
;;

type exec_pipeline_stage = {
  command_argv : string list;
  cwd : string option;
}

let run_exec_pipeline_observed
      ?stdin_content
      ?on_stdout_chunk
      ?on_stderr_chunk
      ?timeout_sec
      (t : t)
      ~(cwd : string)
      ~(stages : exec_pipeline_stage list)
  =
  let open Result.Syntax in
  let* () = docker_exec_only t in
  let rec project_stages projected = function
    | [] -> Ok (List.rev projected)
    | ({ command_argv; cwd = stage_cwd } : exec_pipeline_stage) :: rest ->
      let* container_cwd =
        container_path_of_host t ~host_path:(Option.value stage_cwd ~default:cwd)
      in
      project_stages ((command_argv, container_cwd) :: projected) rest
  in
  let* first, rest =
    match project_stages [] stages with
    | Error _ as error -> error
    | Ok [] -> Error "Docker pipeline requires a first stage"
    | Ok (first :: rest) -> Ok (first, rest)
  in
  let* container_name =
    ensure_started ~validate_running:true ?timeout_sec t
  in
  let env = Some (sandbox_environment ()) in
  let cwd = Some (Config_dir_resolver.current_working_dir ()) in
  let process_stage (command_argv, container_cwd) =
    let argv = docker_argv t ~container_name ~container_cwd ~stdin:true command_argv in
    Process_eio.plumbed_stage ~argv ~env ~cwd
  in
  let first = process_stage first in
  let first =
    match stdin_content with
    | Some bytes -> { first with stdin = Process_eio.From_string bytes }
    | None -> first
  in
  run_argv_pipeline_observed
    ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ~first (List.map process_stage rest)
;;

let run_exec_pipeline_with_status
      ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ?timeout_sec t ~cwd ~stages
  =
  match stages with
  | [] ->
    let open Result.Syntax in
    let* () = docker_exec_only t in
    Process_eio.run_argv_pipeline_with_status_split
      ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk []
  | _ :: _ ->
    run_exec_pipeline_observed
      ?stdin_content ?on_stdout_chunk ?on_stderr_chunk ?timeout_sec t ~cwd ~stages
    |> Result.map (fun (completion, stdout, stderr) ->
      Process_eio.status_of_completion completion, stdout, stderr)
;;
