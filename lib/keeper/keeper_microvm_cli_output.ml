type error =
  { reason : Process_output_capture.stdout_error
  ; status : Unix.process_status option
  }

let read_with ?timeout_sec ?stdout_limit ?fallback_policy ?env ?cwd ~argv () =
  (* Some callers perform an effect. A temporary-storage failure must be
     observable before the runner is invoked, even for an empty result. *)
  match
    Process_output_capture.with_reserved_stdout_bytes ?stdout_limit
      ~capture_dir:(Filename.get_temp_dir_name ()) (fun output_capture ->
        let status, _, _ =
          Process_eio.run_argv_with_status_split_streaming
            ?timeout_sec ?env ?cwd ?fallback_policy ~output_capture
            ~on_stdout_chunk:ignore ~on_stderr_chunk:ignore argv
        in
        status)
  with
  | Error reason -> Error { reason; status = None }
  | Ok (status, Ok bytes) -> Ok (status, bytes)
  | Ok (status, Error reason) -> Error { reason; status = Some status }
;;

let read ~timeout_sec ~argv = read_with ~timeout_sec ~argv ()

let read_with_environment ?timeout_sec ~stdout_limit ~env ~cwd ~argv () =
  read_with ?timeout_sec ~stdout_limit ~fallback_policy:Process_eio.Eio_only ~env ~cwd ~argv ()
;;

let error_message error =
  "microvm CLI output unavailable: " ^ Process_output_capture.stdout_error_message error.reason
