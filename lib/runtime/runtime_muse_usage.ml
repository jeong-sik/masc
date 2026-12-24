(* Reading a Muse Code account's subscription windows through the official
   CLI's [usage --json]. See the [.mli]. *)

(* muse 1.4.25 answered [usage --json] in under a second (2026-11-30). The
   read runs off the turn path, so a wider bound only delays this account's
   projection. *)
let read_timeout_s = 30.0

(* The release the answer was measured on; when [usage] first shipped is not
   known, so an older release is not asked. *)
let minimum_version = 1, 4, 25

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

let stderr_tail_bytes = 512

let phase_label = function
  | Version_probe -> "the version probe"
  | Usage_command -> "the usage command"
;;

let compare_version (major, minor, patch) (major', minor', patch') =
  match Int.compare major major' with
  | 0 ->
    (match Int.compare minor minor' with
     | 0 -> Int.compare patch patch'
     | order -> order)
  | order -> order
;;

let version_label (major, minor, patch) = Printf.sprintf "%d.%d.%d" major minor patch

(* The CLI's stdout is not logged: an answer that failed to decode may still
   carry the account's own text. *)
let error_to_string = function
  | Working_folder_unavailable -> "the disposable working folder could not be prepared"
  | Command_refused { phase; detail } ->
    Printf.sprintf "%s did not start: %s" (phase_label phase) detail
  | Command_failed { phase; status; stderr_tail } ->
    Printf.sprintf
      "%s ended with %s%s"
      (phase_label phase)
      (With_process.status_to_string status)
      (if String.equal stderr_tail "" then "" else "; stderr: " ^ stderr_tail)
  | Version_unreadable printed ->
    Printf.sprintf "muse --version printed %S, not Muse Code MAJOR.MINOR.PATCH" printed
  | Version_too_old version ->
    Printf.sprintf
      "muse %s is older than %s, where usage could be a prompt; not sent"
      version
      (version_label minimum_version)
  | Output_not_json -> "the usage answer is not JSON"
  | Decode_failed error -> Runtime_provider_usage_window.decode_error_to_string error
;;

let decimal_triple word =
  let decimal part =
    if String.equal part "" || not (String.for_all (fun c -> c >= '0' && c <= '9') part)
    then None
    else int_of_string_opt part
  in
  match String.split_on_char '.' word with
  | [ major; minor; patch ] ->
    (match decimal major, decimal minor, decimal patch with
     | Some major, Some minor, Some patch -> Some (major, minor, patch)
     | _, _, _ -> None)
  | _ -> None
;;

let is_parenthesized word =
  String.length word >= 2
  && Char.equal word.[0] '('
  && Char.equal word.[String.length word - 1] ')'
;;

let parse_version printed =
  match
    String.split_on_char ' ' (String.trim printed)
    |> List.filter (fun word -> not (String.equal word ""))
  with
  | [ "Muse"; "Code"; version ] -> decimal_triple version
  | [ "Muse"; "Code"; version; build ] when is_parenthesized build -> decimal_triple version
  | _ -> None
;;

open Result.Syntax

let run ~phase ~env ~cwd argv =
  match
    Process_eio.run_argv_with_status_split_or_refusal
      ~timeout_sec:read_timeout_s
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

let read_in ~cli_path ~env cwd =
  let* cli_path =
    Runtime_official_cli_install.spawn_path
      Runtime_official_cli_install.Muse_code
      ~command:cli_path
    |> Result.map_error (fun error ->
      Command_refused
        { phase = Version_probe
        ; detail = Runtime_official_cli_install.path_error_message error
        })
  in
  let* printed = run ~phase:Version_probe ~env ~cwd [ cli_path; "--version" ] in
  let* () =
    match parse_version printed with
    | None -> Error (Version_unreadable (String.trim printed))
    | Some version when compare_version version minimum_version < 0 ->
      Error (Version_too_old (version_label version))
    | Some (_ : int * int * int) -> Ok ()
  in
  let* answer = run ~phase:Usage_command ~env ~cwd [ cli_path; "usage"; "--json" ] in
  let* json =
    match Yojson.Safe.from_string answer with
    | json -> Ok json
    | exception Yojson.Json_error _ -> Error Output_not_json
  in
  Runtime_provider_usage_window.decode_muse_usage json
  |> Result.map_error (fun error -> Decode_failed error)
;;

let remove_working_folder cwd =
  try Fs_compat.remove_tree cwd with
  | (Sys_error _ | Unix.Unix_error _) as exn ->
    Log.Runtime_agent.warn
      "Muse usage read left its working folder %s behind: %s"
      cwd
      (Printexc.to_string exn)
;;

(* An empty folder, so the CLI finds no workspace settings, [.mcp.json] or
   plugins of a project to load. *)
let read ~cli_path ~strip_env =
  let env =
    Runtime_acp_host_command.official_client_environment
      ~driver:Runtime_acp_driver.Muse_code
      ~extra_strip_env:strip_env
  in
  match Filename.temp_dir "masc-muse-usage-" "" |> Unix.realpath with
  | exception (Sys_error _ | Unix.Unix_error _) -> Error Working_folder_unavailable
  | cwd ->
    let run () =
      try read_in ~cli_path ~env cwd with
      | Sys_error _ | Unix.Unix_error _ -> Error Working_folder_unavailable
    in
    (match Eio_context.get_switch_opt () with
     | None -> Fun.protect ~finally:(fun () -> remove_working_folder cwd) run
     | Some (_ : Eio.Switch.t) ->
       (* Eio runs a release hook cancellation-protected, so the removal
          survives a cancelled read. *)
       Eio.Switch.run (fun sw ->
         Eio.Switch.on_release sw (fun () -> remove_working_folder cwd);
         run ()))
;;
