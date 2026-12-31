(** The branches of [Update_http.apply_http_reply] for the infra replies:
    sandboxes, repositories, system logs, activity events, the runtime trace,
    workspace files, git reads and LSP answers.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val sandbox_probe :
  now:Clock.Mono.t ->
  (Wire_sandbox_probe.receipt, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val sandboxes :
  now:Clock.Mono.t ->
  (Wire_infra.sandboxes_fleet_read, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_sandbox :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_infra.keeper_sandbox_read, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val repositories :
  now:Clock.Mono.t ->
  (Wire_infra.repository list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val repository_pulls :
  now:Clock.Mono.t ->
  (Wire_infra.repository_pulls_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val repository_detail :
  now:Clock.Mono.t ->
  repo_id:string ->
  (Wire_infra.repository_observation, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val repository_activity :
  now:Clock.Mono.t ->
  repo_id:string ->
  (Wire_infra.repository_activity, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val system_logs :
  now:Clock.Mono.t ->
  level:Wire_infra.log_level option ->
  (Wire_infra.system_log_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val activity_events :
  now:Clock.Mono.t ->
  (Wire_infra.activity_event_item list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_runtime_trace :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_infra.runtime_trace_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val workspace_children :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  dir:string ->
  (Wire_infra.workspace_tree_node list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val workspace_files :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  (Wire_infra.workspace_files_catalog, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val workspace_search :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  query:string ->
  generation:int ->
  (Wire_infra.workspace_search_result, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val workspace_file :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  (Wire_infra.workspace_file_content, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val git_branches :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  (Wire_infra.git_branch_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val git_worktrees :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  (Wire_infra.git_worktree_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val git_status :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  (Wire_infra.git_status_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val git_blame :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  (Wire_infra.git_blame_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lsp_question :
  now:Clock.Mono.t ->
  attempt:Wire_infra.lsp_attempt ->
  (Wire_infra.lsp_answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val git_log :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  (Wire_infra.git_log_commit list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val git_diff :
  now:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  (Wire_infra.git_diff_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
