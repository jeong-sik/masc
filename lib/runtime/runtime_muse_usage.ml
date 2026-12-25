(* Reading a Muse Code account's subscription windows through the official
   CLI's [usage --json]. See the [.mli]. *)

(* muse 1.4.25 answered [usage --json] in under a second (2026-11-30). The
   read runs off the turn path, so a wider bound only delays this account's
   projection. *)
let read_timeout_s = 30.0

(* The release the answer was measured on; when [usage] first shipped is not
   known, so an older release is not asked. *)
let minimum_version = 1, 4, 25

type error = Runtime_cli_usage_command.error =
  | Working_folder_unavailable
  | Command_refused of
      { phase : Runtime_cli_usage_command.phase
      ; detail : string
      }
  | Command_failed of
      { phase : Runtime_cli_usage_command.phase
      ; status : Unix.process_status
      ; stderr_tail : string
      }
  | Version_unreadable of string
  | Version_too_old of string
  | Output_not_json
  | Decode_failed of Runtime_provider_usage_window.decode_error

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
  | [ "Muse"; "Code"; version ] -> Runtime_cli_version.of_string version
  | [ "Muse"; "Code"; version; build ] when is_parenthesized build -> Runtime_cli_version.of_string version
  | _ -> None
;;

let usage : (float * Runtime_provider_usage_window.report) Runtime_cli_usage_command.t =
  { client = Runtime_official_cli_install.Muse_code
  ; working_folder = "the disposable working folder"
  ; parse_version
  ; version_form = "Muse Code MAJOR.MINOR.PATCH"
  ; minimum_version
  ; arguments = [ "usage"; "--json" ]
  ; command = "usage"
  ; sent_to_an_older_cli = "usage could be a prompt"
  ; timeout_sec = read_timeout_s
  ; decode = Runtime_provider_usage_window.decode_muse_usage
  }
;;

let error_to_string = Runtime_cli_usage_command.error_to_string usage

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
  Runtime_cli_usage_command.in_temporary_folder
    ~prefix:"masc-muse-usage-"
    ~remove:remove_working_folder
    (fun cwd -> Runtime_cli_usage_command.read usage ~cli_path ~env ~cwd)
;;
