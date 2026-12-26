(** Shared execution policy for shell-like tool frontends.

    This module owns the command/Shell IR policy substrate used by
    [tool_execute] and code-shell surfaces. Tool bundles should adapt to this
    policy layer instead of becoming the policy owner. *)

(** Filesystem path normalization and allowlist checks. Exposed so callers can
    reach [validate_path] via [Exec_policy.Paths] (e.g. test keepers). *)
module Paths = Exec_policy_paths

val validate_shell_ir_paths :
  ?workdir:string ->
  ?host_extra_roots:string list ->
  ?host_mount_aliases:Paths.host_mount_alias list ->
  extra_roots:string list ->
  Masc_exec.Shell_ir.t ->
  (unit, string) result
(** Validate the filesystem destinations a Shell IR can name: typed [cwd]
    and redirect targets — including those carried by the stages inside a
    [Shell_ir.Subst] child, which dispatch executes — plus (task-634 /
    #26289, operator: amend_closed_keys + cd_promote) the closed-table
    argv operands and the cd/operand targets of a re-opened [sh -c]
    subscript, judged by the same authority and message vocabulary
    (task-1565 pins this coupling, including the [workdir=None] plain argv
    path). What is judged is where a path leads. Whether anything is there is
    not asked, for a [cd] target either: an earlier step of the same line may
    make the folder. Positional argv outside the closed table stays opaque
    application data and is never classified from command names, flag
    strings, or token shapes; unnameable operands (variables, globs,
    substitutions) are left to the box's existing authority.
    [host_extra_roots] are additional host roots checked after symlink
    resolution; [host_mount_aliases] project container-namespace paths under
    a bind-mounted Keeper root into their host paths before validation and
    symlink resolution.
    [extra_roots] widens the boundary for every destination named above by
    roots declared for the machine the command runs on (an ssh endpoint's
    [allowed_paths], compared lexically); pass [[]] for the default boundary.
    Runtime sandbox containment remains authoritative for the process itself. *)

val sanitize_command_for_log_of_ir :
  fallback_cmd:string -> Masc_exec.Shell_ir.t -> string
val truncate_for_log : ?max_len:int -> string -> string
