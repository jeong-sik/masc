type outcome =
  | Not_mac
  | Raised
  | Kept
  | Refused of Unix.error

(* The stub builds [outcome] directly; server_thread_priority_stubs.c states
   the layout. *)
external raise_all : unit -> outcome = "masc_server_thread_priority_raise_all"

let log_outcome = function
  | Not_mac -> ()
  | Raised ->
    Log.Server.info "the server's threads are given a priority above ordinary processes"
  | Kept ->
    Log.Server.warn
      "the server's threads keep the priority the process was started with, as nice or taskpolicy sets it; on a busy host they can wait for a processor"
  | Refused error ->
    Log.Server.warn
      "the server's threads keep the priority of ordinary processes: %s; on a busy host they wait for a processor"
      (Unix.error_message error)
;;
