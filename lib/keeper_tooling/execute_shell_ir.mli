val simple_bin :
  ?cwd_raw:string ->
  ?sandbox:Masc_exec.Sandbox_target.t ->
  Masc_exec.Exec_program.t ->
  string list ->
  Masc_exec.Shell_ir.t
(** Build a simple Shell IR command from an opaque executable name. *)

(** Why a structured command was refused.  Every arm carries what was refused,
    not just that something was.

    [Cannot_parse] and [Too_complex] were nullary while the typed gate could
    not produce them: [decide_typed] wrapped its own input as already-parsed,
    so those arms were unreachable and dropping the reason cost nothing.  The
    gate now checks the structural invariants a typed caller can violate, so
    the arms are reachable, and a caller told only "Command too complex"
    cannot tell a nested pipeline from a one-stage one. *)
type dispatch_error =
  | Gate_reject of string
  | Cannot_parse of Masc_exec_command_gate.Shell_command_gate.parse_reason
  | Too_complex of Masc_exec_command_gate.Shell_command_gate.too_complex_reason
  | Path_reject of string

val parse_reason_tag :
  Masc_exec_command_gate.Shell_command_gate.parse_reason -> string

val too_complex_reason_tag :
  Masc_exec_command_gate.Shell_command_gate.too_complex_reason -> string
(** Closed-vocabulary tags for the reasons {!Cannot_parse} and {!Too_complex}
    carry.  Re-exported so a caller that already matched the arm can render it
    without taking a direct dependency on the gate. *)

val validate_paths :
  ?requires_existing_dir:bool ->
  ?sandbox:Masc_exec.Sandbox_target.t ->
  ?host_extra_roots:string list ->
  ?host_mount_aliases:Exec_policy.Paths.host_mount_alias list ->
  workdir:string ->
  Masc_exec.Shell_ir.t ->
  (unit, string) result
(** Validate explicit Shell IR [cwd] and redirect targets against the keeper
    workspace boundary. Positional argv stays opaque to policy.
    [workdir] is the folder the command runs in, by the name it has on the
    machine that runs it: relative paths are read from it, and for a [Micro_vm]
    or [Ssh] target they are compared with names of that machine.
    When [requires_existing_dir] is false (or omitted and [sandbox] is an
    endpoint-owned target such as [Micro_vm] or [Ssh]), [cwd] is validated for
    lexical boundary containment without requiring the directory to physically
    exist on the host. When [sandbox] is a [Micro_vm] or [Ssh] target, a path
    within the Keeper's own root in the guest or on the endpoint
    ([workspace_root], where the command runs) is also accepted, and for
    [Ssh] so is a path within one of the endpoint's [allowed_paths]; callers
    may also supply [host_extra_roots] (verified after symlink resolution via
    {!Exec_policy.Paths.resolve_path}, e.g. the Keeper's own host sandbox root
    when [workdir] is a subdirectory inside it) and [host_mount_aliases] (for
    Docker bind mounts, projecting container-namespace paths under the
    Keeper's container root to its host root before host symlink resolution
    and existence checks). Every other target (and an omitted [sandbox]) keeps
    the default workdir + [/tmp] boundary. *)

val dispatch :
  ?allow_pipes:bool ->
  ?host_extra_roots:string list ->
  ?host_mount_aliases:Exec_policy.Paths.host_mount_alias list ->
  workdir:string ->
  sandbox:Masc_exec.Sandbox_target.t ->
  ?base_host_env:string array ->
  ?timeout_sec:float ->
  ?stdin_content:string ->
  ?on_output_chunk:([ `Stdout of string | `Stderr of string ] -> unit) ->
  Masc_exec.Shell_ir.t ->
  (Masc_exec.Exec_dispatch.dispatch_result, dispatch_error) result
(** Validate a structured command and dispatch it:
    typed gate -> path boundary -> sandbox-aware execution.  Authorization is
    an outer product concern and is deliberately absent from this adapter.
    The gate and the path boundary stat and realpath the command's paths, so
    they run through {!Systhread_host.run}, which chooses their thread's
    domain; the execution runs on the caller's fiber. [stdin_content] is the
    command's standard input ({!Masc_exec.Exec_dispatch.dispatch}). *)
