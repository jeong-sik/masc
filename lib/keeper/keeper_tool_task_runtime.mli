(** Agent task tool runtime — claim, transition, list. *)

(** Which {!Tool_result.tool_failure_class} a {!Workspace_task.add_task_error}
    routes to when [keeper_task_create] surfaces it. [Unknown_goal],
    [Ambiguous_goal], [Goal_closed], [Unknown_predecessor], [Invalid_predecessor] and
    [Predecessor_not_terminal] are workflow violations
    ([Workflow_rejection]); Goal source and persistence errors are runtime failures
    ([Runtime_failure]) so they are not demoted to WARN by
    {!Tool_result.log_level_of_failure_class}. Exposed (like
    [validation_error_json] above) so the split can be tested directly
    against all variants: [keeper_task_create]'s live tool args never
    set [predecessor_task_id] (only [masc_add_task] takes that arg), so
    [Unknown_predecessor] / [Invalid_predecessor] / [Predecessor_not_terminal] cannot be produced
    end-to-end through this tool today. *)
type task_create_failure_route =
  | Task_create_workflow_rejection
  | Task_create_runtime_failure

val task_create_failure_route : Workspace_task.add_task_error -> task_create_failure_route

val sync_keeper_meta_current_task :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  task_id:string ->
  unit
(** Reconcile [meta.current_task_id] after a task claim against authoritative
    prepared-backlog ownership and revision. Rejects/rereads stale projections
    when a concurrent transition commits before the owner update, and preserves
    existing metadata rather than asserting [task_id] when the backlog cannot be
    read. *)

val handle_keeper_task_tool :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  name:string ->
  args:Yojson.Safe.t ->
  string

val evidence_artifact_reader :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  unit ->
  (worker:string ->
   relative:string ->
   Workspace_verification_store.artifact_read_result)
  option
(** The submit-boundary artifact read for a producer whose sandbox keeps its
    tree on the endpoint (microvm, remote-ssh): the guest's work volume,
    reached through the sandbox backend. [None] for a shared-mount (Docker)
    keeper -- its tree sits on the host playground the store reads directly --
    and for callers that want the store's default direct read. One reader
    serves one submission: an SSH endpoint that fails its readiness check fails
    it once, for every file the reader is asked for. *)

val handle_keeper_task_tool_with_outcome :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t

