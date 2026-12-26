(** {1 Path resolution} *)

val resolve_tool_read_cwd :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  (string, Keeper_alerting_path.path_refusal) result

val resolve_tool_execute_cwd :
  remote_workspace_root:string option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  write_enabled:bool ->
  args:Yojson.Safe.t ->
  (string, string) result
(** Resolve typed Execute cwd. A cwd that is not a string, or holds a NUL, is
    refused. A write-enabled Execute materializes the
    keeper's sandbox root and defaults an omitted cwd to it; read-only
    Execute creates nothing and defaults to the no-create playground root.
    The requested cwd itself is never created, and repo/worktree state is
    never changed. For a
    shared-mount tree (docker) a successful resolution also checks that the
    directory exists here and verifies the immutable allowed-root identity.
    For a tree the endpoint owns (microvm, remote_ssh) the host is not asked
    whether the directory exists: the confined host-form path is returned
    for the remote lane to map, and the endpoint answers ENOENT itself. *)

type execute_cwd_resolution_error

val resolve_tool_execute_cwd_typed :
  remote_workspace_root:string option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  write_enabled:bool ->
  args:Yojson.Safe.t ->
  (string, execute_cwd_resolution_error) result

val cwd_outside_sandbox_code : string
(** The code of a refused cwd that leads outside the Keeper's sandbox. *)

val execute_cwd_resolution_error_code : execute_cwd_resolution_error -> string
val execute_cwd_resolution_error_class : execute_cwd_resolution_error -> Tool_result.tool_failure_class
val execute_cwd_resolution_error_public_message : execute_cwd_resolution_error -> string
val execute_cwd_resolution_error_private_message : execute_cwd_resolution_error -> string

val requested_tool_execute_cwd :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  write_enabled:bool ->
  args:Yojson.Safe.t ->
  string
(** Return the host-side cwd candidate used by Execute resolution. This is
    exposed so response projection can describe a failed resolution without
    reconstructing relative-path anchoring separately. *)

val resolve_tool_read_path :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  (string, Keeper_alerting_path.path_refusal) result
(** Resolve the [path] arg exactly against the selected cwd and objective
    allowed-root containment. No path correction or rewriting is applied. *)
