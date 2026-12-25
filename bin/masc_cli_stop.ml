module Upgrade = Server_upgrade_preparation

let exit_poll_interval_s = 0.25

let held = function
  | Upgrade.Unowned -> false
  | Upgrade.Server_here _ | Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _ -> true

(* The last line of the command and its exit code, both from what the kernel
   last said holds the workspace: zero, on stdout, only when nothing does. *)
let finish owner line =
  if held owner
  then (
    prerr_endline line;
    1)
  else (
    print_endline line;
    0)

(* Asks the kernel about the server that was asked to stop until it names
   something else ([Upgrade.confirm]), and returns what it names then: nothing,
   once the server let go of the lease, or another holder. A rejected lease
   can no longer establish either outcome. There is no deadline while the
   server is shutting down. Ctrl-C ends this watch only. *)
let watch listener =
  let rec next said =
    let wait said =
      Unix.sleepf exit_poll_interval_s;
      next said
    in
    let say text =
      if said <> Some text then Printf.printf "  %s\n%!" text;
      wait (Some text)
    in
    match Upgrade.confirm listener with
    | Ok () -> wait said
    | Error (Upgrade.Announcement_withdrawn { pid }) ->
      say
        (Printf.sprintf "pid %d withdrew its announcement of port %d and still holds the workspace"
           pid (Upgrade.listener_port listener))
    | Error (Upgrade.Owner_unreadable
               ((Server_startup_takeover.Owner_lease_rejected _ | Current_process_owner) as unread)) ->
      Error unread
    | Error (Upgrade.Owner_unreadable
               (Server_startup_takeover.Owner_identity_unavailable _ as unread)) ->
      say
        (Printf.sprintf "the owner could not be read (%s)"
           (Server_startup_takeover.owner_capture_error_to_string unread))
    | Error (Upgrade.Owner_now owner) -> Ok owner
  in
  next None

let run ~base_path ~port =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    Printf.eprintf "Workspace %s could not be resolved (%s). Nothing was stopped.\n"
      base_path (Unix.error_message error);
    1
  | base_path ->
    let lease_root = (Host_config.host ()).base_path_lease_root in
    let read () = Upgrade.owner_without_making lease_root ~base_path ~port in
    let sentence =
      Upgrade.owner_sentence ~lease_dir:(Upgrade.lease_directory lease_root ~base_path)
        ~base_path ~port
    in
    (* Where no server was asked to stop: what holds the workspace now. *)
    let left = function
      | Ok owner ->
        finish owner
          (sentence owner ^ if held owner then " Nothing was stopped." else " Nothing to stop.")
      | Error unread ->
        Printf.eprintf "The owner of %s could not be checked (%s). Nothing was stopped.\n"
          base_path (Server_startup_takeover.owner_capture_error_to_string unread);
        1
    in
    (match read () with
     | ( Ok (Upgrade.Unowned | Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _)
       | Error (_ : Server_startup_takeover.owner_capture_error) ) as seen -> left seen
     | Ok (Upgrade.Server_here listener) ->
       let pid = Upgrade.listener_pid listener in
       (match Server_startup_takeover.lease_run_dir lease_root ~base_path with
        | Error rejection ->
          Printf.eprintf "The owner lease root of workspace %s could not be prepared (%s). \
                          Nothing was stopped.\n"
            base_path (Server_startup_takeover.base_path_lock_rejection_to_string rejection);
          1
        | Ok run_dir ->
          (match Upgrade.stop_account_server ~expected_pid:pid ~run_dir ~base_path ~port () with
           | Error refusal ->
             Printf.eprintf "The stop request was not sent: %s.\n%!"
               (Upgrade.account_stop_refusal_to_string refusal);
             left (read ())
           | Ok () ->
             Printf.printf "Asked the server of %s (pid %d) on port %d to stop.\n\
                            Waiting for it to let go of the workspace; Ctrl-C stops watching, \
                            not the shutdown.\n%!"
               base_path pid port;
             let asked_at = Mtime_clock.elapsed_ns () in
             match watch listener with
             | Error unread ->
               Printf.eprintf "After asking pid %d to stop, could not verify release of %s (%s).\n%!"
                 pid base_path (Server_startup_takeover.owner_capture_error_to_string unread);
               1
             | Ok now ->
               let elapsed_ns = Int64.sub (Mtime_clock.elapsed_ns ()) asked_at in
               finish now
                 (Printf.sprintf "%s after %.1f s. %s"
                    (if held now
                     then Printf.sprintf "pid %d left port %d" pid port
                     else Printf.sprintf "pid %d let go of the workspace" pid)
                    (Int64.to_float elapsed_ns /. 1_000_000_000.)
                    (sentence now)))))

open Cmdliner

let cmd =
  let stop base_path port = run ~base_path ~port in
  Cmd.v (Cmd.info "stop"
    ~doc:"Ask this workspace's running server to stop gracefully and wait until no process \
          holds the workspace. Nothing is forced down.")
    Term.(const stop $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port)
