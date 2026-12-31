type opening =
  | Choose_workspace
  | Resume
  | Resume_once_confirmed

type step =
  | Journey of opening
  | Sandbox
  | Connect of string

let executable path =
  try Unix.access path [Unix.X_OK]; true with Unix.Unix_error _ -> false

let python binary =
  let bundled = Filename.concat (Filename.dirname binary) "python/bin/python3" in
  if executable bundled then Some bundled
  else
    Option.bind (Sys.getenv_opt "PATH") (fun path ->
      String.split_on_char ':' path
      |> List.filter (fun directory -> directory <> "")
      |> List.find_map (fun directory ->
        let candidate = Filename.concat directory "python3" in
        if executable candidate then Some candidate else None))

let rec wait pid =
  match Unix.waitpid [] pid with
  | _, Unix.WEXITED code -> code
  | _, (Unix.WSIGNALED _ | Unix.WSTOPPED _) -> 1
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait pid

let step_arguments = function
  | Journey Choose_workspace -> ["--journey"]
  | Journey Resume -> ["--journey"; "--resume"]
  | Journey Resume_once_confirmed -> ["--journey"; "--resume"; "--confirm-workspace"]
  | Sandbox -> ["--sandbox-step"]
  | Connect service -> ["--connect=" ^ service]

let run ~base_path ~port step =
  try
    let binary = Unix.realpath Sys.executable_name in
    match python binary with
    | None ->
      prerr_endline "Setup needs Python 3. Reinstall the complete MASC release to restore its bundled Python, or install Python 3 and run masc setup again.";
      1
    | Some python ->
      (* Python takes a module it imports from the folder of the script first. *)
      let path, channel =
        Filename.open_temp_file ~temp_dir:(Runtime_process_folder.temp_dir ()) ~perms:0o600
          "setup-" ".py"
      in
      (* This is the synchronous CLI boundary, outside Eio fibers. *)
      Fun.protect ~finally:(fun () ->
        close_out_noerr channel;
        try Sys.remove path with Sys_error _ -> ()) (fun () ->
        output_string channel Embedded_setup.script;
        close_out channel;
        let argv = [python; "-B"; path; "--binary"; binary]
          @ step_arguments step
          @ (match port with None -> [] | Some port -> ["--port"; string_of_int port])
          @ (match base_path with Some path -> ["--base-path"; path] | None -> []) in
        Unix.create_process python (Array.of_list argv) Unix.stdin Unix.stdout Unix.stderr
        |> wait)
  with
  | Unix.Unix_error (error, _, _) ->
    Printf.eprintf "Setup could not start: %s\n" (Unix.error_message error); 1
  | Sys_error reason -> Printf.eprintf "Setup could not write its helper: %s\n" reason; 1
