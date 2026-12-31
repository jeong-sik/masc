type error =
  | Incomplete_stream of string
  | Capture_failed of string
  | Persistence_failed of string

let error_to_string = function
  | Incomplete_stream stream -> stream ^ " did not reach confirmed EOF"
  | Capture_failed message -> "output capture failed: " ^ message
  | Persistence_failed message -> "output publication failed: " ^ message

let error_code = function
  | Incomplete_stream _ -> "execute_output_capture_incomplete"
  | Capture_failed _ -> "execute_output_capture_failed"
  | Persistence_failed _ -> "execute_output_externalization_failed"

let capture_dirname = Masc_entry.(name Execute_output)

let capture_directory ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) capture_dirname

type placed =
  | Returned_inline
  | Stored_as_artifacts

type publication =
  { fields : (string * Yojson.Safe.t) list
  ; placed : placed
  ; compared_output_bytes : int
  ; release_sources : unit -> unit
  }

type placement =
  | Inline_when_at_most of int
  | Stored

let complete_path stream = function
  | Process_output_capture.Complete_file { path; byte_length } -> Ok (path, Some byte_length)
  | Process_output_capture.Redirected_file { path; _ } -> Ok (path, None)
  | Process_output_capture.Incomplete_file _ -> Error (Incomplete_stream stream)
  | Process_output_capture.Capture_failed { message; _ } ->
    Error (Capture_failed message)

open Result.Syntax

(* All file I/O and redaction below runs in the same blocking job. *)
let copy_chunks ?expected_bytes path emit =
  let module File = Process_output_capture.Checked_file in
  File.with_open ?expected_bytes path (fun source -> File.copy source emit)
;;

let unlink_if_present path =
  try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let stream_artifact_fields
      ~(output : Tool_output.artifact_ref)
      ~(stdout : Tool_output.artifact_ref)
      ~(stderr : Tool_output.artifact_ref)
  =
  let stream (reference : Tool_output.artifact_ref) =
    Tool_output.normalized_artifact_ref_to_json
      (if Agent_core_sha256.equal reference.sha256 output.sha256
       then Tool_output.with_preview reference ""
       else reference)
  in
  [ "output_artifact", Tool_output.normalized_artifact_ref_to_json output
  ; "stdout_artifact", stream stdout
  ; "stderr_artifact", stream stderr
  ]
;;

let publish ~placement ~base_path ~redaction (files : Process_output_capture.files) =
  let* stdout_path, stdout_bytes = complete_path "stdout" files.stdout in
  let* stderr_path, stderr_bytes = complete_path "stderr" files.stderr in
  (* Redaction and blob hashing share this file job; bound its CPU work when
     the worker pool exists, and keep blocking I/O off the main fiber otherwise. *)
  let run f =
    match Domain_pool_ref.get () with
    | Some _ -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ f
    | None -> Eio_guard.run_in_systhread ~label:"keeper-execute-publish-output" f
  in
  run (fun () ->
    let temporary_files = ref [] in
    (* Redaction may expand a stream. Even if both sources fit their
       separate limits, the combined output may not. Check the actual
       destination offset before every write, including the final flush. *)
    let temporary_file produce =
      let path, channel =
        Filename.open_temp_file ~temp_dir:(Filename.dirname stdout_path)
          "redacted-" ".output"
      in
      temporary_files := path :: !temporary_files;
      Fun.protect ~finally:(fun () -> close_out_noerr channel) (fun () ->
        let fd = Unix.descr_of_out_channel channel in
        produce (Fresh_file_write.write_string fd);
        close_out channel;
        path)
    in
    let cleanup paths =
      List.iter
        (fun path ->
          try unlink_if_present path with
          | Unix.Unix_error (error, operation, _) ->
            Log.Keeper.warn "execute output cleanup failed %s: %s (%s)"
              path (Unix.error_message error) operation)
        paths
    in
    (* fun-protect-finally-ok: synchronous file cleanup inside the blocking
       job, preserving an original publication/cancellation exception. *)
    Fun.protect ~finally:(fun () -> cleanup !temporary_files) (fun () ->
      try
        let redact_file path expected_bytes =
          temporary_file @@ fun write ->
          (* Redirected bytes already went to the command's destination.
             The caller still owns the private source until release. *)
          Option.iter (fun expected_bytes ->
            let state = Keeper_secret_redaction.create_stream_state redaction in
            copy_chunks ~expected_bytes path (fun chunk ->
              write (Keeper_secret_redaction.redact_stream_chunk state chunk));
            write (Keeper_secret_redaction.redact_stream_finish state))
            expected_bytes
        in
        let stdout = redact_file stdout_path stdout_bytes in
        let stderr = redact_file stderr_path stderr_bytes in
        let stdout_size = (Unix.stat stdout).st_size in
        let stderr_size = (Unix.stat stderr).st_size in
        let combined, total_bytes =
          if stderr_size = 0 then stdout, stdout_size
          else if stdout_size = 0 then stderr, stderr_size
          else
            let path =
              temporary_file (fun write ->
                copy_chunks stdout write;
                copy_chunks stderr write)
            in
            path, (Unix.stat path).st_size
        in
        (* A process writes bytes, whereas a JSON string carries Unicode.
           Preserve malformed text/binary output in the same durable artifacts
           as oversized output instead of corrupting the tool result and trace. *)
        let inline_output =
          match placement with
          | Stored -> None
          | Inline_when_at_most ceiling_bytes ->
            if total_bytes <= ceiling_bytes then
              let bytes = In_channel.with_open_bin combined In_channel.input_all in
              if String_util.is_valid_utf8 bytes then Some bytes else None
            else None
        in
        let placed, fields =
          match inline_output with
          | Some output -> Returned_inline, [ "output", `String output ]
          | None ->
            let store = Tool_blob_store.create ~base_path in
            let store_file path =
              Tool_blob_store.put_file_durable_blocking store ~path ~mime:"text/plain"
            in
            let output_ref, stdout_ref, stderr_ref =
              if stdout_size = 0 && stderr_size = 0 then
                let empty = store_file stdout in
                empty, empty, empty
              else if stderr_size = 0 then
                let out = store_file stdout in
                out, out, store_file stderr
              else if stdout_size = 0 then
                let out = store_file stderr in
                out, store_file stdout, out
              else
                store_file combined, store_file stdout, store_file stderr
            in
            ( Stored_as_artifacts
            , stream_artifact_fields
                ~output:output_ref
                ~stdout:stdout_ref
                ~stderr:stderr_ref )
        in
        Ok
          { fields = ("output_completeness", `String "complete") :: fields
          ; placed
          ; compared_output_bytes = total_bytes
          ; release_sources = (fun () ->
              Eio_guard.run_in_systhread ~label:"keeper-execute-release-output"
                (fun () -> cleanup [ stdout_path; stderr_path ]))
          }
      with
      | Sys_error message -> Error (Persistence_failed message)
      | Unix.Unix_error (error, operation, path) ->
        Error (Persistence_failed
          (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error)))))
