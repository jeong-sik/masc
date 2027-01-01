(** Server_dashboard_http_delete_actions — handlers for dashboard
    delete/sweep endpoints and the records they leave.

    Extracted from {!Server_routes_http_routes_dashboard}. Registers
    admin-only routes:
    - [/api/v1/dashboard/board/delete] — delete one board post
    - [/api/v1/dashboard/tasks/delete] — delete one task. The same request
      for a task that is already deleted finishes the cleanup it left behind.
      The body accepts one [task_id] and optional [expected_workspace].
      The server checks the workspace before looking up the task.
      A mismatched workspace returns 409 and malformed fields return 400.
      A successful response echoes the checked roots in [workspace] when
      supplied. [task_deleted] records absence. Only [status = deleted]
      means this request deleted the task. [cleanup_failed] reports the
      remaining cleanup after a committed deletion.
    - [/api/v1/dashboard/agents/purge] — delete an exact agent or accept a
      durable Keeper purge operation. Its optional [expected_workspace] body
      field contains the canonical [base_path] and [masc_root]: a mismatch
      returns 409 before looking up or starting a purge, and malformed values
      return 400. Omitting the field preserves existing client behavior. A
      person's Keeper is refused with 403. A request with
      [expected_target_kind = "keeper"] never falls through to plain
      agent cleanup when the Keeper is absent.
    - GET [/api/v1/dashboard/keepers/deletions] — the Keeper deletions on
      record: who asked for each, where its files lay and what failed.
    - [/api/v1/dashboard/keepers/deletions/retry] and
      [/api/v1/dashboard/keepers/configuration-deletions/retry] — retry a
      pending Keeper deletion operation, validating optional
      [expected_workspace] with the same 400/409 contract before lookup or
      retry. *)

(** [add_delete_action_routes router] returns [router] with the delete
    endpoints appended.
    Each route requires {!Masc_domain.CanAdmin} via
    [Server_auth.with_token_permission_auth]. *)
val add_delete_action_routes :
  Http_server_eio.Router.t -> Http_server_eio.Router.t

(** Process-boundary completion handler for durable Keeper lifecycle
    operations. Dashboard purge artifacts are removed strictly and
    repeat-safely; non-dashboard actions delegate to the supervisor cleanup
    handler. *)
val handle_keeper_lifecycle_completion :
  Workspace.config ->
  Keeper_shutdown_types.t ->
  Keeper_shutdown_types.completion_action ->
  (unit, string) result

module For_testing : sig
  val purge_keeper_artifacts :
    Workspace.config ->
    keeper_name:string ->
    remove_configuration:bool ->
    Keeper_shutdown_types.dashboard_purge_context ->
    (unit, string) result
end
