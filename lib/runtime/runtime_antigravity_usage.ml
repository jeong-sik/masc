(* Reading an Antigravity account's usage windows through the official CLI's
   print-mode [/usage]. See the [.mli]. *)

(* agy 1.2.11 answered [/usage] in 19.1 s once (2026-09-26); the version
   probe is quick. The read runs off the turn path, so a wider bound only
   delays this account's projection. *)
let read_timeout_s = 60.0

(* agy's bundled changelog, 1.1.11: print mode answers the read-only slash
   commands "without starting an agent turn, spending quota, or leaving a
   conversation behind". Before it, "/usage" reached the model. *)
let minimum_version = 1, 1, 11

type error = Runtime_cli_usage_command.error

let parse_version printed = Runtime_cli_version.of_string (String.trim printed)

let usage : Runtime_provider_usage_window.report Runtime_cli_usage_command.t =
  { client = Runtime_official_cli_install.Antigravity
  ; working_folder = "the disposable Antigravity HOME"
  ; parse_version
  ; version_form = "MAJOR.MINOR.PATCH"
  ; minimum_version
  ; arguments = [ "-p"; "/usage"; "--output-format"; "json" ]
  ; command = "/usage"
  ; sent_to_an_older_cli = "/usage would be a model turn"
  ; timeout_sec = read_timeout_s
  ; decode = Runtime_provider_usage_window.decode_antigravity_usage
  }
;;

let error_to_string = Runtime_cli_usage_command.error_to_string usage

(* agy starts a background self-update when it launches. A read would then
   swap the binary under the ACP sessions of running Keepers. Only the value
   "true" stops it; "1" does not.
   The key is not on {!Runtime_child_environment.base_allowlist}, so the
   operator's own setting never reaches the child and this entry is the only
   one.

   The read's agy inherits only the shared OS/runtime allowlist of this
   process, never API keys, provider routing or user tool configuration.
   HOME is the read's disposable HOME, the XDG roots are left to fall under
   it, and temporary files go under [runtime_root]. *)
let environment ~home_dir ~runtime_root =
  Runtime_child_environment.project_allowlist
    ~strip:[ "XDG_CACHE_HOME"; "XDG_CONFIG_HOME"; "XDG_DATA_HOME"; "TMP"; "TEMP" ]
    ~overrides:
      [ "HOME", home_dir
      ; "TMPDIR", runtime_root
      ; "AGY_CLI_DISABLE_AUTO_UPDATE", "true"
      ]
    (Unix.environment ())
;;

let read_in ~host ~cli_path ~oauth_source runtime_root =
  match
    Runtime_antigravity_home.prepare ~host ~runtime_root ~owner_leaf:"usage-read" ~oauth_source
  with
  | Error (_ : Runtime_antigravity_home.error) ->
    Error Runtime_cli_usage_command.Working_folder_unavailable
  | Ok home ->
    let home_dir = Runtime_antigravity_home.home_dir home in
    let env = environment ~home_dir ~runtime_root in
    Runtime_cli_usage_command.read usage ~cli_path ~env ~cwd:home_dir
;;

(* The root holds a copy of the account's OAuth file, so a removal that
   fails is said out loud. *)
let remove_root runtime_root =
  Runtime_antigravity_home.forget_prepared_below ~runtime_root;
  try Fs_compat.remove_tree runtime_root with
  | (Sys_error _ | Unix.Unix_error _) as exn ->
    Log.Runtime_agent.warn
      "Antigravity usage read left its disposable HOME %s behind: %s"
      runtime_root
      (Printexc.to_string exn)
;;

let read ~host ~cli_path ~oauth_source =
  Runtime_cli_usage_command.in_temporary_folder
    ~purpose:"antigravity-usage"
    ~remove:remove_root
    (read_in ~host ~cli_path ~oauth_source)
;;
