(** Which paths a turn may read and write: the full-shell boundary and the permission profile that states it. *)

val full_shell_boundary_missing : string

val permissions_profile_of_posture : full_shell_boundary:Runtime_codex_config.full_shell_boundary option -> Runtime_native_tools.posture -> (string, Runtime_codex_error.error) result

type resolved_full_boundary =
  { denied : string list
  ; reopened : string list
  }

val resolve_full_boundary : cli_path:string -> exec_folder:string -> codex_homes:string list -> Runtime_codex_config.full_shell_boundary -> (resolved_full_boundary, Runtime_codex_error.error) result

val permission_profile_overrides : resolved_full_boundary option -> string list
