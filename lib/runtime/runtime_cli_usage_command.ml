type phase =
  | Version_probe
  | Usage_command

type error =
  | Working_folder_unavailable
  | Command_refused of
      { phase : phase
      ; detail : string
      }
  | Command_failed of
      { phase : phase
      ; status : Unix.process_status
      ; stderr_tail : string
      }
  | Version_unreadable of string
  | Version_too_old of string
  | Output_not_json
  | Decode_failed of Runtime_provider_usage_window.decode_error

type 'report t =
  { client : Runtime_official_cli_install.client
  ; working_folder : string
  ; parse_version : string -> Runtime_cli_version.t option
  ; version_form : string
  ; minimum_version : Runtime_cli_version.t
  ; arguments : string list
  ; command : string
  ; sent_to_an_older_cli : string
  ; timeout_sec : float
  ; decode : Yojson.Safe.t -> ('report, Runtime_provider_usage_window.decode_error) result
  }

let stderr_tail_bytes = 512
let cli usage = Runtime_official_cli_install.name usage.client

let phase_label usage = function
  | Version_probe -> "the version probe"
  | Usage_command -> Printf.sprintf "the %s command" usage.command
;;

(* The CLI's stdout is not logged: an answer that failed to decode may still
   carry the account's own text. *)
let error_to_string usage = function
  | Working_folder_unavailable ->
    Printf.sprintf "%s could not be prepared" usage.working_folder
  | Command_refused { phase; detail } ->
    Printf.sprintf "%s did not start: %s" (phase_label usage phase) detail
  | Command_failed { phase; status; stderr_tail } ->
    Printf.sprintf
      "%s ended with %s%s"
      (phase_label usage phase)
      (With_process.status_to_string status)
      (if String.equal stderr_tail "" then "" else "; stderr: " ^ stderr_tail)
  | Version_unreadable printed ->
    Printf.sprintf "%s --version printed %S, not %s" (cli usage) printed usage.version_form
  | Version_too_old version ->
    Printf.sprintf
      "%s %s is older than %s, where %s; not sent"
      (cli usage)
      version
      (Runtime_cli_version.to_string usage.minimum_version)
      usage.sent_to_an_older_cli
  | Output_not_json -> Printf.sprintf "the %s answer is not JSON" usage.command
  | Decode_failed error -> Runtime_provider_usage_window.decode_error_to_string error
;;

open Result.Syntax

let run ~timeout_sec ~phase ~env ~cwd argv =
  match
    Process_eio.run_argv_with_status_split_or_refusal
      ~timeout_sec
      ~env
      ~cwd
      argv
  with
  | Ok (Unix.WEXITED 0, stdout, _) -> Ok stdout
  | Ok (((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), _, stderr) ->
    Error
      (Command_failed
         { phase
         ; status
         ; stderr_tail =
             String_util.utf8_suffix ~max_bytes:stderr_tail_bytes (String.trim stderr)
         })
  | Error refusal ->
    Error (Command_refused { phase; detail = Process_eio.spawn_refusal_to_string refusal })
;;

let read usage ~cli_path ~env ~cwd =
  let run = run ~timeout_sec:usage.timeout_sec ~env ~cwd in
  let* cli_path =
    Runtime_official_cli_install.spawn_path usage.client ~command:cli_path
    |> Result.map_error (fun error ->
      Command_refused
        { phase = Version_probe
        ; detail = Runtime_official_cli_install.path_error_message error
        })
  in
  let* printed = run ~phase:Version_probe [ cli_path; "--version" ] in
  let* () =
    match usage.parse_version printed with
    | None -> Error (Version_unreadable (String.trim printed))
    | Some version when Runtime_cli_version.compare version usage.minimum_version < 0 ->
      Error (Version_too_old (Runtime_cli_version.to_string version))
    | Some (_ : Runtime_cli_version.t) -> Ok ()
  in
  let* answer = run ~phase:Usage_command (cli_path :: usage.arguments) in
  let* json =
    match Yojson.Safe.from_string answer with
    | json -> Ok json
    | exception Yojson.Json_error _ -> Error Output_not_json
  in
  usage.decode json |> Result.map_error (fun error -> Decode_failed error)
;;

let in_temporary_folder ~prefix ~remove read =
  match Filename.temp_dir prefix "" |> Unix.realpath with
  | exception (Sys_error _ | Unix.Unix_error _) -> Error Working_folder_unavailable
  | folder ->
    let run () =
      try read folder with
      | Sys_error _ | Unix.Unix_error _ -> Error Working_folder_unavailable
    in
    (match Eio_context.get_switch_opt () with
     | None -> Fun.protect ~finally:(fun () -> remove folder) run
     | Some (_ : Eio.Switch.t) ->
       (* Eio runs a release hook cancellation-protected, so the removal
          survives a cancelled read. *)
       Eio.Switch.run (fun sw ->
         Eio.Switch.on_release sw (fun () -> remove folder);
         run ()))
;;
