module Upgrade = Server_upgrade_preparation
module Store_boot = Masc.Keeper_store_boot_reconcile

(* What holds the workspace before anything is asked to stop, as the kernel
   says ([Upgrade.owner]): which process owns the lease, and which kind of
   server it announces the port as. The server of a single user is asked to
   stop with the credential of its admin. The account server of a
   multi-account installation is asked to stop with the authority of the
   host ([Upgrade.stop_account_server]). *)
type incumbent =
  | Nothing_running
  | This_workspace of { version : string; listener : Upgrade.single_user_listener }
  | This_account_server of { version : string option; pid : int }

type refusal =
  | Host_not_an_address of string
  | Host_not_on_loopback of string
  | Port_held_by_unknown_process
  | Owner_without_answer
  | Owner_unannounced of { pid : int }
  | Single_user_server_on_another_port of { pid : int; port : int }
  | Single_user_server_without_answer of { pid : int }
  | Account_server_on_another_port of { pid : int; port : int }
  | Account_server_without_answer of { pid : int }
  | Owner_unverifiable of string
  | Replacement_stores_refused of Store_boot.refusal list
  | Stop_refused of { pid : int; error : Upgrade.error }
      (* [pid] is the process the stop was for, as the kernel names it. *)
  | Log_unopenable of { path : string; reason : string }
  | Spawn_failed of string

(* Which kind of server the replacement is: the announcement file on which
   the kernel named it as the holder of the byte of the port. *)
type replacement_kind =
  | Single_user_replacement
  | Account_replacement

type watched =
  | Replacement_ready of replacement_kind
  | Replacement_exited of Unix.process_status option

(* One look at the replacement: ready, or what there is to say while waiting. *)
type look =
  | Ready of replacement_kind
  | Waiting of string option

(* How often the replacement's readiness answer is read again. Each read uses
   its own client pool (see [fresh_get]) and ends within [answer_timeout_s],
   so the two bound how late a ready server is noticed; the watch itself has
   no deadline. *)
let readiness_poll_interval_s = 0.25

(* How much of the replacement's log is shown when it exits before ready. *)
let failure_log_lines = 20

let loopback_url port path = Masc_network_defaults.masc_http_loopback_origin ~port ^ path

(* How long one answer of a loopback server is waited for. A server that
   accepts the connection and then says nothing, because it is stopped or
   stuck, would otherwise hold this command for ever: the client arms a
   window only when it is given one. *)
let answer_timeout_s = Masc_http_client.default_request_timeout_sec

let get ~clock ~port path =
  Masc_http_client.get_sync ~clock ~timeout_sec:answer_timeout_s ~headers:[]
    ~url:(loopback_url port path) ()

(* Restart reaches the running server and its replacement on 127.0.0.1, as
   setup does, so a replacement bound anywhere else would never be seen. A
   name such as localhost is not an address the replacement can bind, so it
   is refused before anything is stopped. *)
let check_host host =
  match Unix.inet_addr_of_string host with
  | address when address = Unix.inet_addr_loopback || address = Unix.inet_addr_any ->
    Ok ()
  | (_ : Unix.inet_addr) -> Error (Host_not_on_loopback host)
  | exception Failure _ -> Error (Host_not_an_address host)

(* A shared client pool refuses a host for a while after one failed connect,
   and the gap between the old listener closing and the new one binding
   always produces one. A pool per request to the replacement keeps that
   from delaying or hiding its answers. *)
let fresh_get ~clock ~port path =
  match Eio_context.get_env_opt () with
  | None -> Error "no Eio environment for the request"
  | Some env ->
    Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        get ~clock ~port path))

let json_field name body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
  | exception Yojson.Json_error _ -> None

let stop_error_message = function
  | Upgrade.Sign_in_failed ->
    "this MASC got no local operator credential to send: signing in to the workspace failed \
     (its reason is printed above), or the credential it wrote could not be read back"
  | Admin_required ->
    "the running server refused (401 or 403) the operator credential that this MASC had just \
     checked or written for the workspace; this MASC accepts that credential and the server \
     does not, and signing in again only writes another one this MASC accepts"
  | Server_starting ->
    "the running server is still starting; run restart again once it is ready"
  | Admin_check_unanswered ->
    "the running server did not answer the local operator access check; run restart again"
  | Incumbent_changed ->
    "the server that announces this port changed while restart was checking it; run restart again"
  | Not_confirmed { listener; departure } -> Upgrade.departure_sentence listener departure
  | Owner_unavailable -> "the workspace owner could not be verified"
  | Invalid_health -> "the server did not answer its version on this port"
  | Already_requested -> "a graceful shutdown was already requested"
  | Closed -> "the owner check closed before the stop request"
  | Port_unavailable -> "the port could not be inspected"

(* The kernel is asked first, and it alone says which stop a server gets:
   the owner of the lease, and the kind of server it announces the port as.
   What the port answers only names the version of a server the kernel
   already named, and is read without credentials.

   An owner that announces nothing gets no stop, and the refusal names its
   pid: the kernel does not say whether it is starting, shutting down,
   listening out of loopback reach, or started by a MASC that does not
   announce.

   The price is paid by a command that ends in a refusal: reading the owner
   makes the private lease directory and an empty lease file when they are
   missing ([Upgrade.owner]), the ones [masc start] makes. *)
let observe ~clock ~run_dir ~base_path ~port =
  match Upgrade.owner ~run_dir ~base_path ~port with
  | Error unread ->
    Error (Owner_unverifiable (Server_startup_takeover.owner_capture_error_to_string unread))
  | Ok (Upgrade.Single_user_server_here listener) ->
    (* The server of a single user that the kernel names
       as lease owner and announcer of [port] is the only one restart goes on
       to sign in to. The compact [/health] answer names its version and
       nothing else is read from it. *)
    let pid = Upgrade.listener_pid listener in
    (match get ~clock ~port Server_health_paths.health with
     | Ok (200, body) ->
       (match Upgrade.compact_health_version body with
        | Some version -> Ok (This_workspace { version; listener })
        | None -> Error (Single_user_server_without_answer { pid }))
     | Ok _ | Error _ -> Error (Single_user_server_without_answer { pid }))
  | Ok (Upgrade.Single_user_server_elsewhere { pid; port = announced }) ->
    Error (Single_user_server_on_another_port { pid; port = announced })
  | Ok (Upgrade.Owner_unannounced { pid }) -> Error (Owner_unannounced { pid })
  | Ok (Upgrade.Account_server_elsewhere { pid; port = announced }) ->
    Error (Account_server_on_another_port { pid; port = announced })
  | Ok (Upgrade.Account_server_here { pid }) ->
    (match get ~clock ~port Server_health_paths.health with
     | Ok (200, body) ->
       Ok (This_account_server { version = Server_accounts.health_version body; pid })
     | Ok _ | Error _ -> Error (Account_server_without_answer { pid }))
  | Ok Upgrade.Unowned ->
    (* Nothing holds the lease: whether another listener holds the port
       decides between starting fresh and refusing. *)
    (match Upgrade.replacement_readiness ~run_dir ~base_path ~port with
     | Ok Upgrade.Replacement_can_start -> Ok Nothing_running
     | Ok Upgrade.Owner_draining -> Error Owner_without_answer
     | Ok Upgrade.Port_busy -> Error Port_held_by_unknown_process
     | Error error -> Error (Owner_unverifiable (stop_error_message error)))

let refusal_message ~run_dir ~base_path ~port = function
  | Host_not_an_address host ->
    Printf.sprintf "--host %s is not an IP address, and the replacement could not bind it. \
                    Nothing was stopped or started." host
  | Host_not_on_loopback host ->
    Printf.sprintf "Restart checks and stops servers on 127.0.0.1, so it cannot watch a \
                    replacement bound to --host %s. Nothing was stopped or started; use \
                    `masc start --host %s` for that address." host host
  | Port_held_by_unknown_process ->
    Printf.sprintf "Port %d is held by a process that is not this workspace's MASC server: %s \
                    Nothing was stopped or started." port
      (Upgrade.owner_sentence ~lease_dir:run_dir ~base_path ~port Upgrade.Unowned)
  | Owner_without_answer ->
    Printf.sprintf "A process began to hold %s while restart was checking it, so nothing was \
                    asked to stop. Run restart again." base_path
  | Owner_unannounced { pid } ->
    Upgrade.owner_sentence ~lease_dir:run_dir ~base_path ~port (Upgrade.Owner_unannounced { pid })
    ^ " Nothing was stopped or started."
  | Single_user_server_on_another_port { pid; port = announced } ->
    Upgrade.owner_sentence ~lease_dir:run_dir ~base_path ~port
      (Upgrade.Single_user_server_elsewhere { pid; port = announced })
    ^ " Nothing was stopped or started."
  | Single_user_server_without_answer { pid } ->
    Printf.sprintf "The server of %s (pid %d) announces port %d and does not answer its version \
                    there, so it was not asked to stop. If it is starting, run restart again \
                    once it is ready. If it is stuck, stop it with kill %d and run restart \
                    again." base_path pid port pid
  | Account_server_on_another_port { pid; port = announced } ->
    (* [Upgrade.owner_sentence] sends the operator of another command to
       [masc restart]. This is that command, so it names the port to pass. *)
    Printf.sprintf "The account server of %s (pid %d) serves port %d, not port %d. Nothing \
                    was stopped or started; pass --port %d."
      base_path pid announced port announced
  | Account_server_without_answer { pid } ->
    Printf.sprintf "The account server of %s (pid %d) announces port %d and does not answer \
                    there, so it was not asked to stop. If it is shutting down, run restart \
                    again once it has exited." base_path pid port
  | Owner_unverifiable reason ->
    Printf.sprintf "The owner of %s could not be checked (%s). Nothing was stopped or started."
      base_path reason
  | Replacement_stores_refused failures ->
    "Restart left the running server in place because the replacement cannot read its stores.\n"
    ^ Store_boot.refusal_to_string failures
    ^ "\nSee the changelog's Fresh state required entry for the affected store."
  | Stop_refused { pid = (_ : int); error = Upgrade.Not_confirmed { listener; departure } } ->
    (* The server restart had checked left before the stop request: its pid
       and what the kernel names now are said, not only that it changed. *)
    Upgrade.departure_sentence listener departure ^ " Nothing was stopped or started."
  | Stop_refused { pid; error = Upgrade.Admin_required } ->
    Printf.sprintf "The stop request was not sent: %s. Stop pid %d yourself (send it SIGTERM \
                    and wait for it to exit), then run `masc start`."
      (stop_error_message Upgrade.Admin_required) pid
  | Stop_refused
      { pid = (_ : int);
        error =
          ( Upgrade.Sign_in_failed | Upgrade.Server_starting | Upgrade.Admin_check_unanswered
          | Upgrade.Incumbent_changed | Upgrade.Owner_unavailable | Upgrade.Invalid_health
          | Upgrade.Already_requested | Upgrade.Closed | Upgrade.Port_unavailable ) as error } ->
    Printf.sprintf "The stop request was not sent: %s." (stop_error_message error)
  | Log_unopenable { path; reason } ->
    Printf.sprintf "The log file %s could not be opened (%s). A server named above as asked \
                    to stop is shutting down; start one with `masc start`." path reason
  | Spawn_failed reason ->
    Printf.sprintf "The replacement could not be started (%s). A server named above as asked \
                    to stop is shutting down; start one with `masc start`." reason

let default_log_path ~base_path =
  let now = Unix.gmtime (Unix.gettimeofday ()) in
  Filename.concat
    (Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.logs_dirname)
    (Printf.sprintf "masc-start-%04d%02d%02dT%02d%02d%02dZ.log"
       (now.tm_year + 1900) (now.tm_mon + 1) now.tm_mday now.tm_hour now.tm_min now.tm_sec)

let open_log path =
  match
    Fs_compat.mkdir_p (Filename.dirname path);
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND; Unix.O_CLOEXEC ] 0o600
  with
  | fd -> Ok fd
  | exception Unix.Unix_error (error, _, _) ->
    Error (Log_unopenable { path; reason = Unix.error_message error })
  | exception Sys_error reason -> Error (Log_unopenable { path; reason })

let log_tail path =
  match In_channel.with_open_bin path In_channel.input_all with
  | exception Sys_error _ -> []
  | content ->
    let lines = String.split_on_char '\n' content |> List.filter (fun line -> line <> "") in
    let drop = max 0 (List.length lines - failure_log_lines) in
    List.filteri (fun index _ -> index >= drop) lines

(* What a readiness answer that is not the replacement's 200 says, so the wait
   shows why it goes on. [None] while nothing listens yet. A starting server
   names its boot step, so a slow start shows what it is doing. *)
let string_field name body =
  match json_field name body with
  | Some (`String value) -> Some value
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> None
let describe_answer = function
  | Error (_ : string) -> None
  | Ok (status, body) ->
    (match string_field "phase" body, string_field "error" body with
     | Some phase, (_ : string option) ->
       Some
         (match string_field "step" body with
          | Some step -> Printf.sprintf "starting: %s (%s)" phase step
          | None -> "starting: " ^ phase)
     | None, Some error -> Some (Printf.sprintf "answered %d: %s" status error)
     | None, None -> Some (Printf.sprintf "answered %d" status))

let readiness_answer = function
  | Ok (200, (_ : string)) -> Upgrade.Answered_ready
  | Ok ((_ : int), (_ : string)) | Error (_ : string) -> Upgrade.Not_ready

(* Whether the 200 is the replacement's is [Upgrade.replacement_sighting]: by
   the holder of the announcement byte of the port. The file of the server of
   a single user is asked first, and the file of the account server only
   when nobody holds the byte on the first. The file that names the
   replacement is the kind of server it is. No pid in the answer is read.
   The replacement takes that lock after it binds and before it serves
   [/health] ([Server_runtime_bootstrap], [Server_accounts.run]).

   The 200 is read on 127.0.0.1. A replacement bound to 0.0.0.0 can share
   the port with a listener of another process on 127.0.0.1 where the host
   allows both binds, and the answer is then that listener's: ready then
   says that the replacement announced and that the port answers, not that
   the replacement answered. *)
(* Restart reports the replacement ready only when the
   process it spawned holds the announcement byte of [port], and reports it
   as the kind of server whose file the kernel named it on. *)
let look ~clock ~run_dir ~base_path ~port ~child_pid =
  let answer = fresh_get ~clock ~port Server_health_paths.readiness in
  let sighting holder =
    Upgrade.replacement_sighting ~child_pid (readiness_answer answer)
      ~port_holder:(fun () -> holder ~run_dir ~base_path ~port)
  in
  let another pid =
    Waiting (Some (Printf.sprintf "pid %d holds the announcement of port %d" pid port))
  in
  let unreadable rejection =
    Waiting
      (Some
         ("the owner lease cannot be read: "
          ^ Server_startup_takeover.base_path_lock_rejection_to_string rejection))
  in
  match sighting Server_startup_takeover.single_user_server_port_holder with
  | Upgrade.Replacement_serves -> Ready Single_user_replacement
  | Upgrade.Another_process_announces { pid } -> another pid
  | Upgrade.Announcement_unreadable rejection -> unreadable rejection
  | Upgrade.No_ready_answer -> Waiting (describe_answer answer)
  | Upgrade.Nobody_announces ->
    (match sighting Server_startup_takeover.account_server_port_holder with
     | Upgrade.Replacement_serves -> Ready Account_replacement
     | Upgrade.Another_process_announces { pid } -> another pid
     | Upgrade.Announcement_unreadable rejection -> unreadable rejection
     | Upgrade.Nobody_announces | Upgrade.No_ready_answer -> Waiting (describe_answer answer))

(* The replacement is not a child Eio spawned, so nothing else in this process
   reaps it; its end is read without blocking at the readiness pace. [None]:
   another waiter collected it anyway. *)
let rec exited ~clock pid =
  match Unix.waitpid [ Unix.WNOHANG ] pid with
  | 0, (_ : Unix.process_status) ->
    Eio.Time.sleep clock readiness_poll_interval_s;
    exited ~clock pid
  | (_ : int), status -> Some status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> exited ~clock pid
  | exception Unix.Unix_error (Unix.ECHILD, _, _) -> None

let watch ~clock ~run_dir ~base_path ~port ~child_pid =
  let rec ready last =
    match look ~clock ~run_dir ~base_path ~port ~child_pid with
    | Ready kind -> Replacement_ready kind
    | Waiting note ->
      (match note with
       | Some text when note <> last -> Printf.printf "  %s\n%!" text
       | Some _ | None -> ());
      Eio.Time.sleep clock readiness_poll_interval_s;
      ready (if Option.is_some note then note else last)
  in
  Eio.Fiber.first
    (fun () -> Replacement_exited (exited ~clock child_pid))
    (fun () -> ready None)

(* The replacement is this executable, so its commit is the one built into
   this process. Which kind of server it is came from the kernel with the
   ready answer; the port is asked only for the public version. *)
let build_summary ~clock ~port kind =
  let version =
    match fresh_get ~clock ~port Server_health_paths.health with
    | Ok (200, body) -> Upgrade.compact_health_version body
    | Ok ((_ : int), (_ : string)) | Error (_ : string) -> None
  in
  match kind with
  | Account_replacement ->
    (match version with
     | Some version -> Printf.sprintf "the account server masc %s" version
     | None -> "the account server")
  | Single_user_replacement ->
    (match version, Masc.Build_identity.embedded_commit with
     | Some version, Some commit ->
       Printf.sprintf "masc %s (%s)" version
         (if String.length commit > 11 then String.sub commit 0 11 else commit)
     | Some version, None -> "masc " ^ version
     | None, (_ : string option) -> "masc")

let check_replacement_stores ~base_path =
  Store_boot.examine_refusing_stores ~base_path
  |> Store_boot.admit ~accept_quarantine:false
  |> Result.map (fun (_ : Store_boot.examination) -> ())
  |> Result.map_error (fun refusals -> Replacement_stores_refused refusals)

let replace ~sw ~clock ~run_dir ~base_path ~port ~host ~log_path ~agent ~login =
  let open Result.Syntax in
  let* () = check_host host in
  let* incumbent = observe ~clock ~run_dir ~base_path ~port in
  let* wait_flag =
    match incumbent with
    | Nothing_running ->
      (* Nobody was asked to stop, so a lease someone takes meanwhile is a
         real owner: plain start refuses it instead of waiting forever. *)
      Printf.printf "%s Starting a server on port %d.\n%!"
        (Upgrade.owner_sentence ~lease_dir:run_dir ~base_path ~port Upgrade.Unowned) port;
      Ok []
    | This_workspace { version; listener } ->
      let* () = check_replacement_stores ~base_path in
      let* () =
        Masc_cli_owner_upgrade.with_selected_owner ~sw ~clock ~listener ~agent
          ~expected_version:version ~login Upgrade.request_termination
        |> Result.map_error (fun error ->
          Stop_refused { pid = Upgrade.listener_pid listener; error })
      in
      Printf.printf "Asked masc %s (pid %d) on port %d to stop.\n%!" version
        (Upgrade.listener_pid listener) port;
      Ok [ "--wait-for-previous-owner" ]
    | This_account_server { version; pid } ->
      let* () = check_replacement_stores ~base_path in
      let* () =
        Upgrade.stop_account_server ~run_dir ~base_path ~port ~expected_pid:pid ()
        |> Result.map_error (fun error -> Stop_refused { pid; error })
      in
      let named = match version with Some version -> " masc " ^ version | None -> "" in
      Printf.printf "Asked the account server%s (pid %d) on port %d to stop.\n%!" named pid port;
      Ok [ "--wait-for-previous-owner" ]
  in
  let argv =
    (Sys.executable_name :: "start" :: wait_flag)
    @ [ "--base-path"; base_path; "--port"; string_of_int port; "--host"; host ]
  in
  (* Opened only now, so a refusal above leaves no empty log behind. *)
  let* log_fd = open_log log_path in
  (* A session of its own leaves the replacement no controlling terminal, so
     none of its children can stop it by reading this one (#38700). It is
     also why [masc start] there serves itself instead of supervising
     (RFC-0470 §4.2), and the process spawned here is the one that announces
     the port. [~cwd:""] keeps this command's directory. *)
  let* child =
    Fun.protect ~finally:(fun () -> Unix.close log_fd) (fun () ->
      Process_eio_detached.spawn_detached_writing_to ~argv ~env:(Unix.environment ())
        ~cwd:"" ~output:log_fd
      |> Result.map_error (fun reason -> Spawn_failed reason))
  in
  let pid = child.Process_eio_detached.devnull_pid in
  Printf.printf "Started pid %d. Log: %s\n\
                 Waiting for it to become ready; Ctrl-C stops watching, not the server.\n%!"
    pid log_path;
  let started_at = Eio.Time.now clock in
  match watch ~clock ~run_dir ~base_path ~port ~child_pid:pid with
  | Replacement_ready kind ->
    Printf.printf "Ready after %.1f s: %s, pid %d, serving %s on port %d.\n%!"
      (Eio.Time.now clock -. started_at) (build_summary ~clock ~port kind) pid base_path port;
    Ok 0
  | Replacement_exited status ->
    (* [None]: another waiter in this process reaped it, so how it ended is
       not known here. *)
    let ending = Option.fold ~none:"exited" ~some:Process_exit_text.of_status status in
    Printf.eprintf "pid %d %s before it was ready. Last lines of %s:\n%!"
      pid ending log_path;
    List.iter (Printf.eprintf "  %s\n") (log_tail log_path);
    Ok 1

let run ~base_path ~port ~host ~log_path ~agent ~login =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    Printf.eprintf "Workspace %s could not be resolved (%s). Nothing was stopped or started.\n"
      base_path (Unix.error_message error);
    1
  | base_path ->
    match
      Server_startup_takeover.lease_run_dir (Host_config.host ()).base_path_lease_root ~base_path
    with
    | Error rejection ->
      Printf.eprintf "The owner lease root of workspace %s could not be prepared (%s). \
                      Nothing was stopped or started.\n"
        base_path (Server_startup_takeover.base_path_lock_rejection_to_string rejection);
      1
    | Ok run_dir ->
      let log_path = Option.value log_path ~default:(default_log_path ~base_path) in
      (match
         Masc_cli_owner_upgrade.with_http (fun sw clock ->
           replace ~sw ~clock ~run_dir ~base_path ~port ~host ~log_path ~agent ~login)
       with
       | Ok code -> code
       | Error refusal ->
         prerr_endline (refusal_message ~run_dir ~base_path ~port refusal);
         1
       | exception (Unix.Unix_error _ | Sys_error _ as error) ->
         Printf.eprintf "Restart stopped: %s. A server named above as asked to stop is \
                         shutting down; start one with `masc start`.\n"
           (Printexc.to_string error);
         1)
