type outcome =
  | Not_mac
  | Raised
  | Refused of Unix.error

(* The stub builds [outcome] directly; server_thread_priority_stubs.c states
   the layout. *)
external raise_all : unit -> outcome = "masc_server_thread_priority_raise_all"

let raise_at_start () =
  match raise_all () with
  | Not_mac -> ()
  | Raised ->
    Log.Server.info "the server's threads are given a priority above ordinary processes"
  | Refused error ->
    Log.Server.warn
      "the server's threads keep the priority of ordinary processes: %s; on a busy host they wait for a processor"
      (Unix.error_message error)
;;
