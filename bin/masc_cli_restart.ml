module Install_record = Authz_install_record
module Presence = Authz_presence
module Upgrade = Server_upgrade_preparation
module Store_boot = Masc.Keeper_store_boot_reconcile

open Result.Syntax

(* What holds the workspace before anything is asked to stop, as the kernel
   says ([Upgrade.owner]): which process owns the lease and announces the port.
   The running server is asked to stop with host-UID kernel lease + port
   announcement authority ([Upgrade.stop_account_server]). *)
type incumbent =
  | Nothing_running
  | This_workspace of { version : string option; pid : int }

(* Why the external store that confirms the authorization log is not found
   through a config directory. *)
type account_store_missing =
  | Record_not_located of Install_record.locate_error
  | Record_unread of Install_record.read_error
  | No_record
  | Store_not_there of string
  | Store_unchecked of string

type refusal =
  | Host_not_an_address of string
  | Host_not_on_loopback of string
  | Port_held_by_unknown_process
  | Owner_without_answer
  | Owner_unannounced of { pid : int }
  | Server_on_another_port of { pid : int; port : int }
  | Server_without_answer of { pid : int }
  | Owner_unverifiable of string
  | Replacement_config_dir_unknown
  | Replacement_account_store_refused of
      { config_dir : string
      ; missing : account_store_missing
      }
  | Replacement_stores_refused of Store_boot.refusal list
  | Replacement_runtime_toml_refused of Keeper_runtime_config.load_failure
  | Replacement_models_refused of string
  | Replacement_login_refused of Server_account_login.boot_refusal
  | Stop_refused of Upgrade.account_stop_refusal
  | Log_unopenable of { path : string; reason : string }
  | Spawn_failed of string

type watched =
  | Replacement_ready
  | Replacement_exited of Unix.process_status option

(* One look at the replacement: ready, or what there is to say while waiting. *)
type look =
  | Ready
  | Waiting of string option

let readiness_poll_interval_s = 0.25
let failure_log_lines = 20

let loopback_url port path = Host_address.loopback_origin ~port ^ path
let answer_timeout_s = Masc_http_client.default_request_timeout_sec

let get ~clock ~port path =
  Masc_http_client.get_sync ~clock ~timeout_sec:answer_timeout_s ~headers:[]
    ~url:(loopback_url port path) ()

let check_host host =
  match Unix.inet_addr_of_string host with
  | address when address = Unix.inet_addr_loopback || address = Unix.inet_addr_any ->
    Ok ()
  | (_ : Unix.inet_addr) -> Error (Host_not_on_loopback host)
  | exception Failure _ -> Error (Host_not_an_address host)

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
     does not, and signing in again does not change this"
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

let observe ~clock ~run_dir ~base_path ~port =
  match Upgrade.owner ~run_dir ~base_path ~port with
  | Error unread ->
    Error (Owner_unverifiable (Server_startup_takeover.owner_capture_error_to_string unread))
  | Ok (Upgrade.Server_here listener) ->
    let pid = Upgrade.listener_pid listener in
    (match get ~clock ~port Server_health_paths.health with
     | Ok (200, body) ->
       let version =
         match Server_accounts.health_version body with
         | Some _ as v -> v
         | None -> Upgrade.compact_health_version body
       in
       Ok (This_workspace { version; pid })
     | Ok _ | Error _ -> Error (Server_without_answer { pid }))
  | Ok (Upgrade.Server_elsewhere { pid; port = announced }) ->
    Error (Server_on_another_port { pid; port = announced })
  | Ok (Upgrade.Owner_unannounced { pid }) -> Error (Owner_unannounced { pid })
  | Ok Upgrade.Unowned ->
    (match Upgrade.replacement_readiness ~run_dir ~base_path ~port with
     | Ok Upgrade.Replacement_can_start -> Ok Nothing_running
     | Ok Upgrade.Owner_draining -> Error Owner_without_answer
     | Ok Upgrade.Port_busy -> Error Port_held_by_unknown_process
     | Error error -> Error (Owner_unverifiable (stop_error_message error)))

(* What to change before restarting again. A secret variable and the base URL
   come from the environment of this command (the base URL else from
   runtime.toml), a secret file from the disk, everything else from
   config.json. *)
let login_client_remedy : Server_account_login.refusal -> string = function
  | Server_account_login.Google_client_refused
      (Login_client.Secret_variable_unset (_ : string)
      | Login_client.Client_refused Login_client.Client_secret_empty)
  | Server_account_login.Github_client_refused
      (Login_client.Secret_variable_unset (_ : string)
      | Login_client.Client_refused Login_client.Client_secret_empty)
  | Server_account_login.Slack_client_refused
      (Login_client.Secret_variable_unset (_ : string)
      | Login_client.Client_refused Login_client.Client_secret_empty) ->
    "The replacement starts with the environment of this command. Export the secret \
     variable here and run restart again."
  | Server_account_login.Client_secret_file_refused _ ->
    "The replacement reads the file as this command did. Fix the file and run restart \
     again."
  | Server_account_login.Redirect_not_on_the_base_url _ ->
    Printf.sprintf
      "The redirect in config.json or the base URL is wrong. The replacement reads the \
       base URL as this command did: %s. Fix the wrong one and run restart again."
      Env_config_core.http_base_url_setting
  | Server_account_login.Google_client_refused
      (Login_client.Client_refused
        (Login_client.Client_id_empty | Login_client.Redirect_uri_not_https))
  | Server_account_login.Github_client_refused
      (Login_client.Client_refused
        (Login_client.Client_id_empty | Login_client.Redirect_uri_not_https))
  | Server_account_login.Slack_client_refused
      (Login_client.Client_refused
        (Login_client.Client_id_empty | Login_client.Redirect_uri_not_https))
  | Server_account_login.Redirect_not_the_callback _
  | Server_account_login.Redirect_not_read _ ->
    "Edit the login client in config.json and run restart again."

(* The start this restart was to make, for an operator who has to make it by
   hand: with the flag they accepted, [masc start] alone would refuse on the
   same files. *)
let start_command ~accept_store_quarantine =
  if accept_store_quarantine
  then "masc start " ^ Store_boot.accept_quarantine_argument
  else "masc start"

let account_store_missing_to_string = function
  | Record_not_located error -> Install_record.locate_error_to_string error
  | Record_unread error -> Install_record.read_error_to_string error
  | No_record -> "no install record of this workspace is there"
  | Store_not_there store ->
    Printf.sprintf "the install record names the external store %s, which is not there" store
  | Store_unchecked detail ->
    "the external store that the install record names cannot be checked: " ^ detail

let runtime_edit_advice =
  "\nFor settings both versions accept, use the running server's editor and retry restart. \
   If the old server rejects the new format, check a separate file with the new \
   masc-deployment-preflight-helper preview-runtime-config --base-path BASE CANDIDATE. \
   Finish active work and stop the old server before replacing runtime.toml. \
   Check the workspace file with the new build before starting it."
;;

let refusal_message ~run_dir ~base_path ~port ~accept_store_quarantine = function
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
  | Server_on_another_port { pid; port = announced } ->
    Printf.sprintf "The server of %s (pid %d) serves port %d, not port %d. Nothing \
                    was stopped or started; pass --port %d."
      base_path pid announced port announced
  | Server_without_answer { pid } ->
    Printf.sprintf "The server of %s (pid %d) announces port %d and does not answer \
                    there, so it was not asked to stop. If it is starting or shutting down, \
                    run restart again once it settles. If it is stuck, stop it with kill %d \
                    and run restart again." base_path pid port pid
  | Owner_unverifiable reason ->
    Printf.sprintf "The owner of %s could not be checked (%s). Nothing was stopped or started."
      base_path reason
  | Replacement_config_dir_unknown ->
    "Restart left the running server in place because the replacement would refuse to \
     start: neither XDG_CONFIG_HOME nor HOME of this command says where the masc config \
     directory is, and the install record of the workspace is in it. Run restart again \
     with the variables the running server was started with."
  | Replacement_account_store_refused { config_dir; missing } ->
    Printf.sprintf
      "Restart left the running server in place because the replacement would refuse to \
       start without the external store that confirms the accounts of this workspace. It \
       would look in %s, the masc config directory of this command: %s.\n\
       If the running server was started with another XDG_CONFIG_HOME or HOME, run restart \
       again with that one. If not, `masc auth status --base-path %s` says what the files \
       hold and what to do next."
      config_dir
      (account_store_missing_to_string missing)
      (Filename.quote base_path)
  | Replacement_stores_refused failures ->
    "Restart left the running server in place because the replacement cannot read its stores.\n"
    ^ Store_boot.refusal_to_string failures
    ^ (if Store_boot.quarantine_offered failures
       then
         "\nTo accept the quarantine with this command, run restart again with "
         ^ Store_boot.accept_quarantine_argument
         ^ ": the running server is asked to stop, and the replacement moves those files \
            aside as it starts."
       else "")
    ^ "\nSee the changelog's Fresh state required entry for the affected store."
  | Replacement_runtime_toml_refused failure ->
    "Restart left the running server in place because the replacement would refuse to \
     start on its settings, the workspace's runtime.toml and the environment of this \
     command:\n"
    ^ Keeper_runtime_config.load_failure_to_string failure
    ^ "\nCheck the environment and the keys named in the changelog's Upgrade notes."
    ^ runtime_edit_advice
  | Replacement_models_refused detail ->
    "Restart left the running server in place. The replacement would start without \
     Keepers because it cannot load the model settings.\n" ^ detail
    ^ runtime_edit_advice
  | Replacement_login_refused (Server_account_login.Config_refused refusal) ->
    "Restart left the running server in place because the replacement would refuse to \
     start on the workspace's config.json:\n"
    ^ Authz_boot_mode_read.refused_line ~base_path refusal
  | Replacement_login_refused (Server_account_login.Login_refused refusal) ->
    "Restart left the running server in place because the replacement would refuse to \
     start on a login client of the workspace's config.json:\n"
    ^ Server_account_login.refusal_to_string refusal
    ^ "\n"
    ^ login_client_remedy refusal
  | Replacement_login_refused (Server_account_login.Trust_policy_refused error) ->
    Printf.sprintf
      "Restart left the running server in place because the replacement would refuse the \
       address it serves: %s. The base URL is read as this command read it: %s. Fix it \
       and run restart again."
      (Server_request_authority.trust_policy_error_to_string error)
      Env_config_core.http_base_url_setting
  | Stop_refused (Upgrade.Stop_server_changed as refusal) ->
    Printf.sprintf "The stop request was not sent: %s; run restart again."
      (Upgrade.account_stop_refusal_to_string refusal)
  | Stop_refused
      (Upgrade.Stop_owner_unverified (_ : Server_startup_takeover.owner_capture_error) as refusal)
    ->
    Printf.sprintf "The stop request was not sent: %s."
      (Upgrade.account_stop_refusal_to_string refusal)
  | Log_unopenable { path; reason } ->
    Printf.sprintf "The log file %s could not be opened (%s). A server named above as asked \
                    to stop is shutting down; start one with `%s`." path reason
      (start_command ~accept_store_quarantine)
  | Spawn_failed reason ->
    Printf.sprintf "The replacement could not be started (%s). A server named above as asked \
                    to stop is shutting down; start one with `%s`." reason
      (start_command ~accept_store_quarantine)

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

let string_field name body =
  match json_field name body with
  | Some (`String value) -> Some value
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> None

let describe_answer = function
  | Error (_ : string) -> None
  | Ok (status, body) ->
    (match string_field "phase" body, Masc.Refusal_sentence.of_body body with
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

let look ~clock ~run_dir ~base_path ~port ~child_pid =
  let answer = fresh_get ~clock ~port Server_health_paths.readiness in
  let sighting =
    Upgrade.replacement_sighting ~child_pid (readiness_answer answer)
      ~port_holder:(fun () ->
        Server_startup_takeover.account_server_port_holder ~run_dir ~base_path ~port)
  in
  match sighting with
  | Upgrade.Replacement_serves -> Ready
  | Upgrade.Another_process_announces { pid } ->
    Waiting (Some (Printf.sprintf "pid %d holds the announcement of port %d" pid port))
  | Upgrade.Announcement_unreadable rejection ->
    Waiting
      (Some
         ("the owner lease cannot be read: "
          ^ Server_startup_takeover.base_path_lock_rejection_to_string rejection))
  | Upgrade.Nobody_announces | Upgrade.No_ready_answer -> Waiting (describe_answer answer)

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
    | Ready -> Replacement_ready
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

let build_summary ~clock ~port =
  let version =
    match fresh_get ~clock ~port Server_health_paths.health with
    | Ok (200, body) -> Upgrade.compact_health_version body
    | Ok ((_ : int), (_ : string)) | Error (_ : string) -> None
  in
  match version, Masc.Build_identity.embedded_commit with
  | Some version, Some commit ->
    Printf.sprintf "masc %s (%s)" version
      (if String.length commit > 11 then String.sub commit 0 11 else commit)
  | Some version, None -> "masc " ^ version
  | None, (_ : string option) -> "masc"

(* The replacement's boot serves an authorization log only when an external
   store confirms it, and finds that store through the install record in the
   config directory of its own environment ([Authz_boot_mode_read.boot]). It
   gets this process's environment, and the running server may have been
   started with another one. The record is read and the store is only looked
   for: opening the store or the log cuts a last line that never ended
   ([Authz_log.open_at_start]), and the running server may be writing one.
   Whether the two agree is left to the boot. A workspace with no log has no
   accounts to confirm, and the boot makes both files. *)
let check_replacement_account_store ~base_path =
  match Env_config_core.masc_config_dir_opt () with
  | None -> Error Replacement_config_dir_unknown
  | Some config_dir ->
    let refused missing = Error (Replacement_account_store_refused { config_dir; missing }) in
    let refused_with_a_log missing =
      match Presence.of_path (Authz_log.path_of_base_path ~base_path) with
      | Presence.Not_there -> Ok ()
      | Presence.There | Presence.Cannot_check (_ : string) -> refused missing
    in
    (match Install_record.locate ~config_dir:(Some config_dir) ~base_path with
     | Error error -> refused (Record_not_located error)
     | Ok located ->
       (match Install_record.read located with
        | Error error -> refused (Record_unread error)
        | Ok None -> refused_with_a_log No_record
        | Ok (Some store) ->
          let store = (store : Install_record.Store_path.t :> string) in
          (match Presence.of_path store with
           | Presence.There -> Ok ()
           | Presence.Not_there -> refused_with_a_log (Store_not_there store)
           | Presence.Cannot_check detail -> refused (Store_unchecked detail))))

(* What the check before the stop found, as the operator's acceptance leaves
   it. *)
type store_check =
  | Stores_read
  | Quarantine_accepted of string option
      (* The files the replacement's boot moves aside, as
         [Store_boot.accepted_quarantine] lists them; none when every store
         read. *)

let check_replacement_stores ~base_path ~accept_store_quarantine =
  let examination = Store_boot.examine_refusing_stores ~base_path in
  (if accept_store_quarantine
   then
     Store_boot.accepted_quarantine examination
     |> Result.map (fun moves -> Quarantine_accepted moves)
   else
     Store_boot.admit ~accept_quarantine:false examination
     |> Result.map (fun (_ : Store_boot.examination) -> Stores_read))
  |> Result.map_error (fun refusals -> Replacement_stores_refused refusals)

(* The lines about an accepted quarantine, each ended. The running server
   still writes its stores, and the replacement reads them again under the
   workspace lease, so what it moves can differ from this list. Its log has
   the list of what it moved. *)
let accepted_quarantine_lines = function
  | Stores_read -> ""
  | Quarantine_accepted (Some moves) ->
    moves
    ^ "\nThe replacement reads the stores again as it starts; its log names what it moved.\n"
  | Quarantine_accepted None ->
    Printf.sprintf
      "Accepted quarantine: every store boot refuses on reads now. The replacement starts \
       with %s all the same; its log names anything it moves aside.\n"
      Store_boot.accept_quarantine_argument

(* The replacement is spawned with this process's environment and BasePath, so
   the settings loaded here, runtime.toml and the environment it judges, are
   the ones its boot loads, by the same function, and boot stops on the same
   refusal ([Server_runtime_bootstrap.apply_runtime_toml]). Removing a key from
   the build is a hard cut, and a workspace file written by an older build may
   still hold it. The model reader is separate. If it refuses the file,
   the replacement would come up in setup with no running Keepers. Check
   that before the stop, using boot's tolerance for degraded accounts and
   workspaces with no model yet. Neither check writes to the workspace. *)
let check_replacement_runtime_toml ~base_path =
  let* (_ : int) =
    Keeper_runtime_config.load_and_apply ~base_path
    |> Result.map_error (fun failure -> Replacement_runtime_toml_refused failure)
  in
  let config_path = Keeper_runtime_config.toml_path ~base_path in
  Runtime_model_catalog_boot.check_replacement ~config_path
  |> Result.map_error (fun detail -> Replacement_models_refused detail)

(* The replacement's boot builds the login clients of config.json from its
   environment, compares their redirects with the base URL, and stops on a
   refusal ([Server_accounts.run]). The environment it gets is this
   process's, and the settings were loaded above as its boot loads them, so
   the base URL read here is the one it reads. *)
let check_replacement_login_clients ~base_path ~host ~port =
  Server_account_login.judge_boot
    ~base_path
    ~getenv:Sys.getenv_opt
    ~operator_base_url:(Env_config_core.masc_http_base_url_opt ())
    ~bind_host:host
    ~bind_port:port
  |> Result.map_error (fun refusal -> Replacement_login_refused refusal)

let replace ~clock ~run_dir ~base_path ~port ~host ~log_path ~accept_store_quarantine =
  let* () = check_host host in
  let* incumbent = observe ~clock ~run_dir ~base_path ~port in
  let* wait_flag =
    match incumbent with
    | Nothing_running ->
      (* No server holds the stores, so restart reads none of them: boot is
         the judge, as it is of every start with nothing to replace. *)
      Printf.printf "%s Starting a server on port %d%s.\n%!"
        (Upgrade.owner_sentence ~lease_dir:run_dir ~base_path ~port Upgrade.Unowned) port
        (if accept_store_quarantine
         then
           Printf.sprintf " with %s; its log names anything it moves aside"
             Store_boot.accept_quarantine_argument
         else "");
      Ok []
    | This_workspace { version; pid } ->
      let* () = check_replacement_account_store ~base_path in
      let* store_check = check_replacement_stores ~base_path ~accept_store_quarantine in
      let* () = check_replacement_runtime_toml ~base_path in
      let* () = check_replacement_login_clients ~base_path ~host ~port in
      let* () =
        Upgrade.stop_account_server ~run_dir ~base_path ~port ~expected_pid:pid ()
        |> Result.map_error (fun refusal -> Stop_refused refusal)
      in
      let named = match version with Some version -> " masc " ^ version | None -> "" in
      (* One write, after the stop request went out: a quarantine is named
         only when a replacement follows, and a reader that closes stdout
         after its first line does not end restart between the stop and the
         start. *)
      Printf.printf "%sAsked%s (pid %d) on port %d to stop.\n%!"
        (accepted_quarantine_lines store_check) named pid port;
      Ok [ "--wait-for-previous-owner" ]
  in
  let quarantine_flag =
    if accept_store_quarantine
    then [ Store_boot.accept_quarantine_argument ]
    else []
  in
  let argv =
    (Sys.executable_name :: "start" :: wait_flag)
    @ quarantine_flag
    @ [ "--base-path"; base_path; "--port"; string_of_int port; "--host"; host ]
  in
  let* log_fd = open_log log_path in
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
  | Replacement_ready ->
    Printf.printf "Ready after %.1f s: %s, pid %d, serving %s on port %d.\n%!"
      (Eio.Time.now clock -. started_at) (build_summary ~clock ~port) pid base_path port;
    Ok 0
  | Replacement_exited status ->
    let ending = Option.fold ~none:"exited" ~some:Process_exit_text.of_status status in
    Printf.eprintf "pid %d %s before it was ready. Last lines of %s:\n%!"
      pid ending log_path;
    List.iter (Printf.eprintf "  %s\n") (log_tail log_path);
    (* Who holds the workspace now, as the kernel says. This replacement is
       gone; whether a server asked to stop has exited, or another process
       took the workspace meanwhile, is read and not assumed. *)
    prerr_endline
      (match Upgrade.owner ~run_dir ~base_path ~port with
       | Ok owner -> Upgrade.owner_sentence ~lease_dir:run_dir ~base_path ~port owner
       | Error unread ->
         Printf.sprintf "The owner of %s could not be checked (%s)." base_path
           (Server_startup_takeover.owner_capture_error_to_string unread));
    prerr_endline
      "Run this command again once the reason in the log is resolved: with no server \
       running it starts one.";
    Ok 1

let run ~base_path ~port ~host ~log_path ~accept_store_quarantine =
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
       Masc_cli_owner_upgrade.with_http (fun _sw clock ->
         replace ~clock ~run_dir ~base_path ~port ~host ~log_path ~accept_store_quarantine)
     with
     | Ok code -> code
     | Error refusal ->
       prerr_endline
         (refusal_message ~run_dir ~base_path ~port ~accept_store_quarantine refusal);
       1
     | exception (Unix.Unix_error _ | Sys_error _ as error) ->
       Printf.eprintf "Restart stopped: %s. A server named above as asked to stop is \
                       shutting down; start one with `%s`.\n"
         (Printexc.to_string error) (start_command ~accept_store_quarantine);
       1)

open Cmdliner

let cmd =
  let log_path =
    Arg.(value & opt (some string) None & info ["log"] ~docv:"FILE"
      ~doc:"Append the replacement server's output to $(docv). Defaults to a new \
            masc-start-<UTC time>.log under the workspace's .masc/logs.")
  in
  let accept_store_quarantine =
    Arg.(value & flag & info [ Store_boot.accept_quarantine_flag ]
      ~doc:"Start the replacement with this flag: its boot moves aside every file it cannot \
            decode in the stores boot refuses on, and those Keepers start with empty stores. \
            Without it restart leaves the running server in place while such a file exists.")
  in
  let restart base_path port host log_path accept_store_quarantine =
    run ~base_path ~port ~host ~log_path ~accept_store_quarantine
  in
  Cmd.v (Cmd.info "restart"
    ~doc:"Ask this workspace's running server to stop gracefully, start the installed build \
          in its place in the background, and wait until it is ready. Nothing is forced down.")
    Term.(const restart $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ Masc_cli_workspace.host $ log_path $ accept_store_quarantine)
