type answer =
  | Answered of string
  | Not_answered of { status : Unix.process_status; detail : string }

(* A version probe answers straight away or is no use. Without a bound one
   wedged executable -- a wrapper waiting on input, a stalled network mount --
   holds the setup screen open for as long as it likes, and the sandbox menu
   asks for this before every draw. A spent budget is reported as a failed
   probe, which is what an unusable program is. *)
let timeout_sec = 10.

let version program ~flag =
  let status, stdout, stderr =
    Process_eio.run_argv_with_status_split
      ~timeout_sec
      ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
      [ program; flag ]
  in
  match Process_eio.exit_reason_of_status status with
  | Process_eio.Completed 0 -> Answered (String.trim (stdout ^ "\n" ^ stderr))
  | Process_eio.Timed_out ->
    Not_answered
      { status
      ; detail = Printf.sprintf "%s %s did not answer within %.0f seconds" program flag timeout_sec
      }
  | Process_eio.Completed _ | Process_eio.Signaled _ | Process_eio.Stopped _ ->
    Not_answered { status; detail = String.trim (stdout ^ "\n" ^ stderr) }

let process_to_json = function
  | Unix.WEXITED code -> `Assoc [ "exit_code", `Int code ]
  | Unix.WSIGNALED signal -> `Assoc [ "signal", `Int signal ]
  | Unix.WSTOPPED signal -> `Assoc [ "stopped_signal", `Int signal ]
