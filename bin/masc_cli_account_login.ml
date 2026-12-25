(* The installer's sign-in for a Codex or Claude Code account home
   that runtime.toml already declares. The installer runs this instead of the
   official client, so the login child gets the environment /login gives that
   client (Runtime_setup_login_client). The client's exit code is this
   command's. *)

let rec wait pid =
  match Unix.waitpid [] pid with
  | _, status -> status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait pid

(* Ctrl-C at the terminal reaches the client, which owns the sign-in. A
   handler, unlike an ignore disposition, is not inherited across exec, so
   the client keeps its own default while this process waits for it. *)
let while_client_runs action =
  let previous = Sys.signal Sys.sigint (Sys.Signal_handle (fun _ -> ())) in
  Fun.protect ~finally:(fun () -> Sys.set_signal Sys.sigint previous) action

let run ~client ~cli_path ~account_home =
  (* The installer signs in at a terminal of this machine, so the client may
     open its browser. *)
  match
    Runtime_setup_login_client.selected_native
      ~browser:Runtime_setup_login_client.host_browser client ~account_home
  with
  | Error detail ->
    prerr_endline ("Account home: " ^ detail);
    1
  | Ok login ->
    (match Runtime_setup_login_client.environment login with
     | Error detail ->
       prerr_endline ("Sign-in environment: " ^ detail);
       1
     | Ok environment ->
       let argv = Array.of_list (Runtime_setup_login_client.argv ~cli_path login) in
       let status = while_client_runs (fun () ->
         match Unix.create_process_env cli_path argv environment
                 Unix.stdin Unix.stdout Unix.stderr with
         | pid -> Ok (wait pid)
         | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)) in
       (match status with
        | Error detail ->
          prerr_endline ("Sign-in could not start " ^ cli_path ^ ": " ^ detail);
          1
        | Ok (Unix.WEXITED code) -> code
        | Ok (Unix.WSIGNALED _ | Unix.WSTOPPED _) -> 1))

open Cmdliner

let with_official_cli_path client ~command run =
  match Runtime_official_cli_install.spawn_path client ~command with
  | Ok path -> run path
  | Error error ->
    prerr_endline (Runtime_official_cli_install.path_error_message error);
    1

let cmd =
  let client = Arg.(required & opt (some (enum
      [ "codex", Runtime_setup_login_client.Codex_home; "claude", Runtime_setup_login_client.Claude_home ])) None
    & info ["client"] ~docv:"CLIENT" ~doc:"The official client to sign in: codex or claude.") in
  let cli = Arg.(value & opt (some string) None & info ["cli-path"] ~docv:"EXECUTABLE"
    ~doc:"The client's executable; its usual command name when omitted.") in
  let account_home = Arg.(required & opt (some string) None & info ["account-home"]
    ~docv:"DIRECTORY" ~doc:"Explicit account home runtime.toml declares; never inherited from the caller.") in
  let run client cli_path account_home =
    let install_client = Runtime_setup_login_client.(installation (native_client client)) in
    let command = match cli_path with
      | Some command -> command
      | None -> Runtime_official_cli_install.name install_client in
    with_official_cli_path install_client ~command (fun cli_path ->
      run ~client ~cli_path ~account_home) in
  Cmd.v (Cmd.info "runtime-account-login"
    ~doc:"Run the official sign-in for a declared Codex or Claude Code account home with the environment /login gives that client.")
    Term.(const run $ client $ cli $ account_home)
