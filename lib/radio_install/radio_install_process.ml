module Capture = Process_output_capture
module Runner = Process_eio

open Result.Syntax

(* A copied executable may not speak the radio protocol at all and can
   wait forever for another message. Use the installed station's greeting
   window for these one-request exchanges only. *)
let greeting_seconds = 10.

let invoke ?cwd ?env ?timeout_sec ~input argv =
  let finished, output =
    Capture.with_stdout_bytes ~capture_dir:(Filename.get_temp_dir_name ()) (fun output_capture ->
      Runner.run_argv_observed ?cwd ?env ?timeout_sec ~stdin_content:input
        ~fallback_policy:Runner.Eio_only ~output_capture argv) in
  (* The runner keeps bounded previews of both streams. Only the separate
     capture proves that stdout reached EOF, even for a Git list that
     happens to end a preview at an entry boundary. *)
  match finished with
  | Error refusal -> Error (Runner.spawn_refusal_to_string refusal)
  | Ok (Runner.Runner_failed, _, diagnostic) -> Error ("Could not run the radio command: " ^ diagnostic)
  | Ok (Runner.Deadline_expired _, _, _) -> Error "The radio program did not answer before its deadline"
  | Ok (Runner.Child_status status, _, diagnostic) ->
    let+ bytes = Result.map_error Capture.stdout_error_message output in
    status, bytes, diagnostic

let run ?cwd ?(input = "") argv =
  invoke ?cwd ~timeout_sec:greeting_seconds ~input argv

let checkout ~env argv =
  let+ status, bytes, _ = invoke ~env ~input:"" argv in
  status, bytes
