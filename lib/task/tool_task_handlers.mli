(** Core task-tool handlers extracted from [Tool_task]. *)

type context =
  { config : Workspace_core.config
  ; agent_name : string
  ; sw : Eio.Switch.t option
  }

type task_owner_hooks =
  { is_keeper_agent_identity :
      Workspace_core.config -> agent_name:string -> bool
  ; sync_current_task_binding : Workspace_core.config -> agent_name:string -> unit
  }

val set_task_owner_hooks : task_owner_hooks -> unit
(** Formats [fmt] and emits it on [Log.Task] at warn level, prefixed with
    [task_id=<task_id> ]. *)
val task_log_warn : task_id:string -> ('a, unit, string, unit) format4 -> 'a

(** Formats [fmt] and emits it on [Log.Task] at error level, prefixed with
    [task_id=<task_id> ]. *)

include module type of Tool_task_payloads
include module type of Tool_task_args
include module type of Tool_task_completion_review

(** Failure of an individual claim or transition. I/O errors can also
    occur after a commit and do not establish whether the write ran. *)
val task_failure :
  Masc_domain.masc_error ->
  Tool_result.tool_failure_class * Tool_result.failure_effect_disposition

(** A request refused before anything was written: a [Workflow_rejection]
    that says so, with the message as its data. *)
val invalid_request :
  tool_name:string -> start_time:Tool_timing.started -> string -> Tool_result.result

val result_to_response :
  tool_name:string ->
  start_time:Tool_timing.started ->
  (string, Masc_domain.masc_error) result ->
  Tool_result.result

val log_task_transition_failed :
  agent_name:string -> Masc_domain.masc_error -> unit

val sync_planning_current_task_with_owned_task : context -> unit
val sync_owner_current_task_binding : context -> unit

val creation_priority : ?default:int -> Yojson.Safe.t -> (int, string) result
(** The [priority] of a Task to be created: an integer from 1 to 5. Arguments
    that name none get [default], from the single Task declaration unless
    the caller supplies its own (as the batch item decoder does). *)

val handle_add_task :
  ?created_by:string ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  context ->
  Yojson.Safe.t ->
  Tool_result.result

(** [masc_task_set_goal] — assign an existing goalless task to
    a goal. Thin adapter over {!Task_goal_assignment.set_task_goal}. *)
val handle_set_goal :
  tool_name:string -> start_time:Tool_timing.started -> context -> Yojson.Safe.t -> Tool_result.result

val handle_batch_add_tasks :
  ?created_by:string ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  context ->
  Yojson.Safe.t ->
  Tool_result.result

val handle_claim :
  tool_name:string -> start_time:Tool_timing.started -> context -> Yojson.Safe.t -> Tool_result.result

val handle_claim_next :
  tool_name:string -> start_time:Tool_timing.started -> context -> Yojson.Safe.t -> Tool_result.result

