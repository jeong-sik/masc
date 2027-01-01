(** Local first-run orchestration. The existing init, image builder, login,
    model settings and dashboard handlers remain the owners of their respective
    state changes. Setup creates no Keeper: it ends on the Patchbay, where the
    operator creates the first one. *)
exception Setup_error of string

let fail message = raise (Setup_error message)

(* A green check before a success line, only where a person is reading: a
   terminal that is not "dumb" and no NO_COLOR (https://no-color.org, any
   non-empty value turns it off). Piped or scripted output keeps the bare text
   that tests and log readers match on. *)
let styled_output () =
  Unix.isatty Unix.stdout
  && Sys.getenv_opt "TERM" <> Some "dumb"
  && (match Sys.getenv_opt "NO_COLOR" with None | Some "" -> true | Some _ -> false)

let ok_line text = if styled_output () then "\027[32m\xE2\x9C\x93\027[0m " ^ text else text

(* The candle is the project's mark. One emoji opens the run, on the same
   terminals that get the green check and nowhere else. *)
let start_line text = if styled_output () then "\xF0\x9F\x95\xAF\xEF\xB8\x8F " ^ text else text

type workspace_issue_kind = Invalid_state | Unreadable_state

type workspace_issue = { path : string; kind : workspace_issue_kind; detail : string }

type workspace_preflight = Workspace_ready | Workspace_needs_attention of workspace_issue list

let validate_json validate body =
  match Yojson.Safe.from_string body with
  | json -> validate json
  | exception Yojson.Json_error detail -> Error detail

let validate_run_log body =
  if String.length body > 0 && body.[String.length body - 1] <> '\n' then
    Error "Incomplete JSONL tail: the final event must end with a newline"
  else List.mapi (fun index line -> index + 1, line) (String.split_on_char '\n' body)
  |> List.fold_left (fun result (line_number, line) ->
    Result.bind result (fun () ->
      if String.trim line = "" then Ok () else
        validate_json Masc.Goal_verification_run_registry.validate_event_json line
        |> Result.map_error (fun detail -> Printf.sprintf "line %d: %s" line_number detail))) (Ok ())

let validate_keeper_profile ~path body =
  Masc.Keeper_types_profile.materialization_defaults_of_content ~path body
  |> Result.map (fun _ -> ())
  |> Result.map_error Masc.Keeper_types_profile.keeper_toml_load_error_to_string

let workspace_preflight_at_root ~root =
  let check path validate =
    let present = try let (_ : Unix.stats) = Unix.lstat path in Ok true with
      | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
      | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error) in
    match present with
    | Ok false -> []
    | Error detail -> [{path; kind = Unreadable_state; detail}]
    | Ok true -> match Fs_compat.load_owned_regular_file_with_snapshot ~ownership_root:root path with
    | Ok None -> []
    | Error _ -> [{path; kind = Unreadable_state;
        detail = "Cannot read an owned regular state file. Check the path, permissions and symlinks; no file was changed."}]
    | Ok (Some snapshot) ->
      (match validate snapshot.content with
       | Ok () -> []
       | Error detail -> [{path; kind = Invalid_state; detail}])
  in
  let directory =
    Config_dir_resolver.keepers_dir_in_config_root
      ~config_root:(Filename.concat root Config_dir_resolver.config_dirname)
  in
  let keeper_issues =
    match Masc.Keeper_types_profile_toml.keeper_toml_files directory with
    | Ok paths ->
      List.concat_map (fun path -> check path (validate_keeper_profile ~path)) paths
    | Error Directory_missing -> []
    | Error ((Not_a_directory | Directory_unread _) as error) ->
      [{path = directory; kind = Unreadable_state;
        detail = Masc.Keeper_types_profile_toml.keeper_directory_error_to_string
          ~dir:directory error}]
  in
  let stores = [Goal_store.goals_filename, validate_json Goal_store.validate_state_json;
                Goal_verification.verifications_filename, validate_json Goal_verification.validate_state_json;
                Masc.Goal_verification_run_registry.storage_filename, validate_run_log] in
  let store_issues = List.concat_map (fun (name, validate) ->
    let path = Filename.concat root name in
    let mirror = path ^ Common.recovery_mirror_suffix in
    let missing_primary =
      if not (Sys.file_exists path) && Sys.file_exists mirror then
        [{path; kind = Unreadable_state;
          detail = "The primary state file is missing but its recovery mirror exists. Choose a new workspace or review the original state; setup will not restore it automatically."}]
      else [] in
    missing_primary @ check path validate @ check mirror validate) stores in
  match keeper_issues @ store_issues with
  | [] -> Workspace_ready
  | issues -> Workspace_needs_attention issues

let workspace_preflight ~base_path =
  let requested_root = Filename.concat base_path Common.masc_dirname in
  (* Deployment may link .masc to a volume. Resolve that root once, then apply
     owned-child checks below the physical root rather than through the link. *)
  let unreadable detail = Workspace_needs_attention
    [{path = requested_root; kind = Unreadable_state; detail}] in
  try
    let present =
      try let (_ : Unix.stats) = Unix.lstat requested_root in true
      with Unix.Unix_error (Unix.ENOENT, _, _) -> false
    in
    if not present then Workspace_ready
    else
      let root = Fs_compat.realpath requested_root in
      let before = Unix.stat root in
      if before.Unix.st_kind <> Unix.S_DIR then unreadable "MASC root is not a directory"
      else
        let result = workspace_preflight_at_root ~root in
        let after = Unix.stat root in
        if before.Unix.st_dev = after.Unix.st_dev && before.Unix.st_ino = after.Unix.st_ino
           && String.equal root (Fs_compat.realpath requested_root)
        then result
        else unreadable "MASC root changed during preflight; no file was changed"
  with
  | Unix.Unix_error (error, _, _) -> unreadable (Unix.error_message error)
  | Sys_error detail -> unreadable detail

let workspace_preflight_json ~base_path preflight =
  let status, issues = match preflight with
    | Workspace_ready -> "ready", []
    | Workspace_needs_attention issues -> "needs_attention", issues in
  `Assoc ["status", `String status; "read_only", `Bool true;
    "scope", `String "keeper_goal_state_schema";
    "base_path", `String base_path;
    "issues", `List (List.map (fun issue -> `Assoc [
      "path", `String issue.path;
      "kind", `String (match issue.kind with Invalid_state -> "invalid_state" | Unreadable_state -> "unreadable_state");
      "detail", `String issue.detail]) issues);
    "actions", `List (List.map (fun name -> `String name)
      (match preflight with Workspace_ready -> [] | Workspace_needs_attention _ ->
        ["choose_new_workspace"; "return_without_changes"]))]

let preflight_cmd_exit base_path =
  let preflight = workspace_preflight ~base_path in
  print_endline (Yojson.Safe.to_string (workspace_preflight_json ~base_path preflight));
  match preflight with Workspace_ready -> 0 | Workspace_needs_attention _ -> 1

let require_compatible_workspace base_path =
  match workspace_preflight ~base_path with
  | Workspace_ready -> ()
  | Workspace_needs_attention issues as preflight ->
    prerr_endline (Yojson.Safe.to_string (workspace_preflight_json ~base_path preflight));
    let paths = String.concat ", " (List.map (fun issue -> issue.path) issues) in
    fail (Printf.sprintf
      "Workspace state needs attention: %s. No workspace files were changed and no server was started. Choose an unused directory with masc setup --base-path NEW_WORKSPACE, or return without changes and review these files before retrying. Existing logs: %s"
      paths (Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.logs_dirname))

let require_valid_workspace_config base_path =
  match Authz_boot_mode_read.check_config ~base_path with
  | Ok () -> ()
  | Error refusal ->
    fail (Authz_boot_mode_read.refused_line ~base_path refusal
      ^ ". No workspace files were changed and no server was started.")

(* Waiting belongs to the PID already spawned. EINTR only interrupts the
   syscall: it must not rerun the command or turn a successful build into a
   setup failure. Both direct setup children and image-builder callbacks use
   this same wait boundary. Other wait errors remain visible to the caller. *)
let rec wait_for_child pid =
  try snd (Unix.waitpid [] pid) with
  | Unix.Unix_error (Unix.EINTR, _, _) -> wait_for_child pid

let require_ok label action =
  if action () <> 0 then fail (label ^ " failed; fix the diagnostic above and run setup again.")

(* The server setup started is gone before it answered. What it wrote last
   is the reason -- a base path another server holds, a port that stayed
   taken -- and part of that is written before the server's own log exists,
   so pointing at .masc/logs alone sent the operator to a file without it. *)
let server_exit_message (report : Masc_server_lifecycle.exit_report) =
  Printf.sprintf "Server failed to become ready (%s): %s\n%s\nFix that and rerun setup."
    report.status
    (Masc_server_lifecycle.describe_last_line report.last_line)
    (Masc_server_lifecycle.describe_output report.output)

module Upgrade = Server_upgrade_preparation

let owner_unread_message ~base_path unread =
  Printf.sprintf "The owner of %s could not be checked (%s). No server was started or signed in to."
    base_path (Server_startup_takeover.owner_capture_error_to_string unread)

(* The server setup waits for. One that held the workspace when setup read it
   has its lease and its announcement already, so losing either means it
   left. One that setup started is still on its way to both. *)
type awaited =
  | Reused of Upgrade.server_listener
  | Started of { pid : int }

(* How long a server that was already running may answer nothing. One that boots
   or carries a heavy load can miss a single request. *)
let silent_server_wait_s = 60.0

let read_owner root ~base_path ~port ~unread =
  match Upgrade.owner_without_making root ~base_path ~port with
  | Error error -> fail (unread error)
  | Ok owner -> owner

let existing_owner root ~base_path ~port =
  match read_owner root ~base_path ~port ~unread:(owner_unread_message ~base_path) with
  | Upgrade.Server_here server -> Some server
  | Upgrade.Unowned -> None
  | (Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _) as owner ->
    let lease_dir = Upgrade.lease_directory root ~base_path in
    fail (Upgrade.owner_sentence ~lease_dir ~base_path ~port owner
          ^ " No server was started or signed in to.")

(* A reused server has the same startup and departure semantics before
   the model check and before sign-in. Never start a server at this step. *)
let wait_for_server ~clock ~base_path ~port ~owned awaited =
  let root = (Host_config.host ()).base_path_lease_root in
  let lease_dir = Upgrade.lease_directory root ~base_path in
  let read_owner = read_owner root ~base_path ~port in
  let expected =
    match awaited with
    | Reused server -> Upgrade.listener_pid server
    | Started { pid } -> pid
  in
  let not_signed_in = " Nothing was signed in to; run setup again." in
  let unread_while_waiting unread =
    match awaited with
    | Reused (_ : Upgrade.server_listener) -> owner_unread_message ~base_path unread
    | Started { pid } ->
      Printf.sprintf "The owner of %s could not be checked (%s) after setup started its \
                      server (pid %d). Nothing was signed in to."
        base_path (Server_startup_takeover.owner_capture_error_to_string unread) pid
  in
  let another_holds pid =
    match awaited with
    | Reused server ->
      Printf.sprintf "pid %d, not the server that held %s when setup read it (pid %d), now \
                      holds it.%s"
        pid base_path (Upgrade.listener_pid server) not_signed_in
    | Started { pid = started } ->
      Printf.sprintf "pid %d, not the server setup started (pid %d), now holds %s.%s"
        pid started base_path not_signed_in
  in
  (* No limit of its own: a boot that stops making progress ends itself,
     and that is read from the exit of a server started here and from the
     lease of any other. A boot whose main fiber is blocked does not end,
     and Ctrl+C leaves it. Nothing ends a server that has booted, so one
     that was already running is given up once it has answered nothing
     for [silent_server_wait_s]. The boot announces its port after it
     binds, so until the kernel names it the server is still
     starting. *)
  let rec wait ~told ~silent_since =
    (match Option.bind owned Masc_server_lifecycle.exit_report with
     | Some report -> fail (server_exit_message report)
     | None -> ());
    let again ?silent_since () =
      if not told then
        Printf.printf "Waiting for the server of %s (pid %d) to become ready%s.\n%!"
          base_path expected
          (match owned with
           | Some server ->
             "; " ^ Masc_server_lifecycle.describe_output
                      (Masc_server_lifecycle.startup_output server)
           | None -> "");
      Eio.Time.sleep clock 0.2;
      wait ~told:true ~silent_since
    in
    match read_owner ~unread:unread_while_waiting with
    | Upgrade.Server_here server
      when Upgrade.listener_pid server = expected ->
      (match Masc_http_client.get_response_sync ~clock
               ~timeout_sec:Masc_http_client.default_request_timeout_sec ~headers:[]
               ~url:(Host_address.loopback_origin ~port
                     ^ Server_health_paths.readiness) () with
       | Ok { Masc_http_client.status = 200; _ } -> server
       | Error (_ : string) ->
         (match awaited with
          | Started { pid = (_ : int) } -> again ()
          | Reused (_ : Upgrade.server_listener) ->
            (* No clock correction moves this count. A sleep of the
               computer does count. *)
            let silent_since =
              match silent_since with
              | Some since -> since
              | None -> Monotonic_deadline.start ()
            in
            let silent_s = Monotonic_deadline.elapsed_seconds silent_since in
            if silent_s < silent_server_wait_s
            then again ~silent_since ()
            else
              fail (Printf.sprintf "The server of %s (pid %d) announces port %d and has not \
                                    answered there for %.0f s. If it is starting or shutting \
                                    down, run setup again once it settles. If it is stuck, \
                                    stop it with kill %d and run setup again."
                      base_path expected port silent_s expected))
       | Ok { Masc_http_client.status = 503; headers; _ } ->
         (* Only a server that still boots names a time to ask again. *)
         if List.exists (fun (name, (_ : string)) ->
              String.equal (String.lowercase_ascii name) "retry-after") headers
         then again ()
         else
           fail
             (match awaited with
              | Reused (_ : Upgrade.server_listener) ->
                Printf.sprintf "The server of %s (pid %d) runs, but it cannot become \
                                ready until it is restarted (masc restart).%s"
                  base_path expected not_signed_in
              | Started { pid } ->
                Printf.sprintf "The server setup started (pid %d) cannot become ready.%s"
                  pid not_signed_in)
       | Ok { Masc_http_client.status; _ } ->
         fail (Printf.sprintf "Server readiness returned HTTP %d." status))
    | Upgrade.Unowned ->
      (match awaited with
       | Started { pid = (_ : int) } -> again ()
       | Reused server ->
         fail (Upgrade.departure_sentence server (Upgrade.Owner_now Upgrade.Unowned)
               ^ not_signed_in))
    | Upgrade.Owner_unannounced { pid } when pid = expected ->
      (match awaited with
       | Started { pid = (_ : int) } -> again ()
       | Reused server ->
         fail (Upgrade.departure_sentence server (Upgrade.Announcement_withdrawn { pid })
               ^ not_signed_in))
    | Upgrade.Server_here server ->
      fail (another_holds (Upgrade.listener_pid server))
    | Upgrade.Owner_unannounced { pid } -> fail (another_holds pid)
    | Upgrade.Server_elsewhere _ as owner ->
      fail (Upgrade.owner_sentence ~lease_dir ~base_path ~port owner ^ not_signed_in)
  in
  wait ~told:false ~silent_since:None

let server_for_model_check ~clock ~base_path ~port =
  let root = (Host_config.host ()).base_path_lease_root in
  try
    match existing_owner root ~base_path ~port with
    | None -> Ok None
    | Some owner -> Ok (Some (wait_for_server ~clock ~base_path ~port ~owned:None (Reused owner)))
  with Setup_error why -> Error why

(* Setup signs a local operator in and sends its session cookie
   only to the server this returns, which the kernel named as lease owner of
   [base_path] and announcer of [port]: the one that held it already, or the
   one setup started. What answers on the port decides none of it; the port
   is read only for [/health/ready] once the kernel named the server. *)
let prepare_server ~base_path ~port ~owned =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        let clock = Eio.Stdenv.clock env in
        let root = (Host_config.host ()).base_path_lease_root in
        let lease_dir = Upgrade.lease_directory root ~base_path in
        let awaited =
          match existing_owner root ~base_path ~port with
          | Some server -> Reused server
          | None ->
            let run_dir =
              match Server_startup_takeover.lease_run_dir root ~base_path with
              | Ok run_dir -> run_dir
              | Error rejection ->
                fail (Printf.sprintf "The owner lease root of %s could not be prepared (%s). No \
                                      server was started or signed in to." base_path
                        (Server_startup_takeover.base_path_lock_rejection_to_string rejection))
            in
            (match Upgrade.replacement_readiness ~run_dir ~base_path ~port with
             | Ok Upgrade.Replacement_can_start ->
               (* Setup binds the loopback peer whatever [transport] host
                  says: every step after this one (sign-in, the model
                  settings, the dashboard link) dials 127.0.0.1. *)
               (match Masc_server_lifecycle.start
                        ~masc_bin:Sys.executable_name ~flags:[] ~base_path
                        ~host:Host_address.loopback_peer ~port
                        ~env:(Unix.environment ()) with
                | Error message -> fail message
                | Ok server ->
                  owned := Some server;
                  Started { pid = Masc_server_lifecycle.owned_pgid server })
             | Ok Upgrade.Port_busy ->
               fail (Printf.sprintf "Port %d is in use by a process that does not hold the lease \
                                     of %s under %s. Choose an unused --port."
                       port base_path lease_dir)
             | Ok Upgrade.Owner_draining ->
               fail (Printf.sprintf "A process began to hold %s while setup was checking it. Run \
                                     setup again." base_path)
             | Error (Upgrade.Owner_unavailable | Upgrade.Port_unavailable | Upgrade.Invalid_health
                     | Upgrade.Sign_in_failed | Upgrade.Admin_required | Upgrade.Server_starting
                     | Upgrade.Admin_check_unanswered | Upgrade.Incumbent_changed
                     | Upgrade.Not_confirmed { listener = (_ : Upgrade.server_listener);
                                               departure = (_ : Upgrade.departure) }
                     | Upgrade.Already_requested | Upgrade.Closed) ->
               fail (Printf.sprintf "The owner of %s and port %d could not be checked. No server \
                                     was started or signed in to." base_path port))
        in
        let server = wait_for_server ~clock ~base_path ~port ~owned:!owned awaited in
        (match Workspace_connection.port port with
         | Error error -> fail (Workspace_connection.error_message error)
         | Ok port -> (match Workspace_connection.save ~base_path ~port with
           | Ok () -> () | Error error -> prerr_endline (Workspace_connection.error_message error)));
        server)))

(* Before each step that mints or sends the operator
   credential, the kernel must still name the server [prepare_server]
   returned. *)
let confirm_or_fail server =
  match Upgrade.confirm server with
  | Ok () -> ()
  | Error departure ->
    fail (Upgrade.departure_sentence server departure
          ^ " Nothing more was sent to it; run setup again.")

(* Exit status of a native setup whose model check failed; the reason is
   already on stderr. The setup wizard goes back to its model step on it, and
   on any other failure shows the reason. *)
let model_check_failed_exit = 3

exception Model_check_failed

(* Over SSH the sign-in link opens only in a browser on this computer, so the
   operator forwards the port from their own computer first. The address is
   the one the session arrived on, the third field of [SSH_CONNECTION]. *)
let ssh_forward_line ~port =
  match Sys.getenv_opt "SSH_CONNECTION" with
  | None -> None
  | Some connection ->
    let host =
      match String.split_on_char ' ' (String.trim connection) with
      | [ (_ : string); (_ : string); server; (_ : string) ] -> server
      | _ -> Unix.gethostname ()
    in
    let user = match Sys.getenv_opt "USER" with
      | Some user when user <> "" -> user ^ "@"
      | Some _ | None -> "" in
    Some (Printf.sprintf
      "Over SSH, forward the port from your own computer first: ssh -N -L %d:%s:%d %s%s"
      port Host_address.loopback_peer port user host)

let prepare_sandbox ~config_root ~prepare_image sandbox =
  let module Sandbox = Masc.Sandbox_readiness in
  match sandbox with
  | None ->
    print_endline "Sandbox: skipped. Each Keeper names its sandbox when it is created; \
                   masc sandbox-catalog shows what this computer offers."
  | Some Sandbox.Remote_ssh ->
    print_endline "Sandbox: remote SSH. The server verifies each Keeper's endpoint when it boots; \
                   no image is built here."
  | Some (Sandbox.Docker | Sandbox.Apple_container | Sandbox.Nerdctl_kata
         | Sandbox.Firecracker | Sandbox.Microsandbox as backend) ->
    let host = Sandbox.detect_host ~run:Sandbox.system_runner in
    let readiness = Sandbox.probe ~host ~run:Sandbox.system_runner
        ~require_rootless:(Env_config_sandbox.Hardening.require_rootless ())
        ~require_userns:(Env_config_sandbox.Hardening.require_userns ()) backend in
    (match readiness.state with
     | Sandbox.Service_ready ->
       print_endline (ok_line (Printf.sprintf "Sandbox: %s — %s" (Sandbox.backend_id backend)
                                 (Sandbox.state_message readiness.state)));
       require_ok "Sandbox image preparation" (fun () -> prepare_image ~backend ~config_root)
     | (Sandbox.Missing_prerequisite _ | Sandbox.Unsupported_host _
       | Sandbox.Unsupported_capability _ | Sandbox.Probe_failed _
       | Sandbox.Needs_configuration _) as state ->
       fail (Sandbox.backend_id backend ^ ": " ^ Sandbox.state_message state))

type check_failure = No_working_model of string | Check_unavailable of string

(* What setup does about a model. [Asked] checks the saved accounts.
   [Connected_later] leaves them to the Models screen, so
   that somebody with no login or key yet still gets to the dashboard. *)
type models =
  | Asked of (unit -> (unit, check_failure) result)
  | Connected_later

(* The page setup ends on, and what is done there. *)
let ends_on = function
  | Asked _ ->
    Dashboard_page.Patchbay, "Next, create your first Keeper in Patchbay."
  | Connected_later -> Dashboard_page.Models, "Next, connect a model on the Models screen."

let run_with_selection ~base_path ~port ~initialize ~prepare_image ~models ~login
    ~load_models ~open_page ~open_browser ~sandbox =
  let owned = ref None in
  Fun.protect
    ~finally:(fun () ->
      match !owned with
      | None -> ()
      | Some server ->
        if Masc_server_lifecycle.is_running server then
          prerr_endline "Stopping the server this setup started.";
        Masc_server_lifecycle.stop server)
    (fun () ->
      try
        require_valid_workspace_config base_path;
        require_compatible_workspace base_path;
        require_ok "Workspace initialization" initialize;
        print_endline (start_line (Printf.sprintf "Preparing %s" base_path));
        (* The workspace's own config root: the one setup initialized, the
           one whose runtime.toml the model check reads, and the one the
           image catalog is written under. The server must read the same root
           before it loads the model settings ([load_models]). *)
        let config_root =
          Config_dir_resolver.base_path_config_root ~cwd:(Sys.getcwd ()) base_path
        in
        (match models with
         | Asked check ->
           (match check () with
            | Ok () -> ()
            | Error (No_working_model why) -> prerr_endline why; raise Model_check_failed
            | Error (Check_unavailable why) -> fail why)
         | Connected_later -> print_endline "Models: skipped. Keepers answer once one is connected.");
        prepare_sandbox ~config_root ~prepare_image sandbox;
        let server = prepare_server ~base_path ~port ~owned in
        confirm_or_fail server;
        require_ok "Local operator sign-in" login;
        (match models with
         | Asked (_ : unit -> int) ->
           require_ok "Loading the saved model settings" (fun () -> load_models ~config_root)
         | Connected_later ->
           (* It printed why the server refused them. The Models screen corrects them. *)
           let (_ : int) = load_models ~config_root in
           ());
        confirm_or_fail server;
        (* The server stays for the dashboard; masc stop ends it. *)
        owned := None;
        print_endline (ok_line (Printf.sprintf
          "Setup is done. The workspace server stays on %s; masc stop --base-path %s ends it."
          (Host_address.loopback_origin ~port) (Filename.quote base_path)));
        let page, next = ends_on models in
        print_endline next;
        Option.iter print_endline (ssh_forward_line ~port);
        let open_command =
          Printf.sprintf "masc dashboard --page %s --base-path %s --port %d"
            (Dashboard_page.name page) (Filename.quote base_path) port in
        if not open_browser then (Printf.printf "Open it with: %s\n%!" open_command; 0)
        else if open_page page = 0 then 0
        else (
          (* The dashboard said why above. The server is up, so the next try
             is the dashboard alone, not setup again. *)
          Printf.eprintf "The dashboard did not open. Try again with: %s\n%!" open_command;
          1)
      with
      | Model_check_failed ->
        Log.Misc.error "setup: the model check failed; choose another connection and run setup again";
        model_check_failed_exit
      | Setup_error message -> Log.Misc.error "setup: %s" message; 1
      | Unix.Unix_error (error, operation, path) ->
        Log.Misc.error "setup: %s %s: %s" operation path (Unix.error_message error); 1)
