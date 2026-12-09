(** Explicit, validated task->goal assignment.

    Backend entry point of the MCP tool [masc_task_set_goal]. The link is
    persisted in the [goal_task_links] registry ([Workspace_goal_index]); the
    task record carries no goal_id field.

    Lives in the task domain: a task->goal reference is the allowed direction,
    whereas hosting it in the goal leaf domain would be a goal->task coupling
    the domain-boundary ratchet rejects. *)

type set_task_goal_error =
  | Goal_source_unavailable of Goal_store.unavailable
  | Goal_lock_failed of Masc_domain.masc_error
  | Backlog_read_failed of string
  | Unknown_task of string
  | Ambiguous_task of string
  | Unknown_goal of string
  | Ambiguous_goal of string
  | Goal_closed of { goal_id : string; phase : Goal_phase.t }
  | Task_finished of
      { task_id : string
      ; status : Masc_domain.task_status
      }
  | Already_assigned of
      { task_id : string
      ; existing_goal_ids : string list
      }
  | Link_write_failed of string

val set_task_goal_error_to_string : set_task_goal_error -> string

val set_task_goal :
  Workspace_utils.config ->
  task_id:string ->
  goal_id:string ->
  (unit, set_task_goal_error) result
(** [set_task_goal config ~task_id ~goal_id] links an existing, currently
    goalless task to an existing goal.

    - [Error (Unknown_task _)] — no task with [task_id] in the backlog.
    - [Error (Ambiguous_task _)] — duplicate rows or a whitespace alias prevent
      identifying the intended task.
    - [Error (Backlog_read_failed _)] — the authoritative backlog cannot be
      read; a recovery snapshot is never used to authorize this mutation.
    - [Error (Goal_source_unavailable _)] — the primary Goal store cannot be
      read; the value is the store's own [Goal_store.unavailable], which the
      tool reply turns into its error envelope.
    - [Error (Goal_lock_failed _)] — the Goal file lock was not taken; nothing
      was read.
    - [Error (Unknown_goal _)] — no goal with [goal_id] in the primary Goal store.
    - [Error (Ambiguous_goal _)] — duplicate rows or a whitespace alias prevent
      identifying the intended Goal.
    - [Error (Goal_closed _)] — the Goal is completed or dropped.
    - [Error (Task_finished _)] — the task is [Done] or [Cancelled]. A link
      carries no timestamp, so a task finished before it is linked could not
      be told apart from work done for the goal. This is checked before the
      link is read, so a finished task that already has a link is refused as
      finished, not as [Already_assigned].
    - [Error (Already_assigned _)] — the task already carries a link to a
      different goal or multiple goal links; this call only adds a link to a
      goalless task and never reassigns or unlinks.
    - [Error (Link_write_failed _)] — the task and goal are valid, but the
      registry update could not be durably written and verified.
    - [Ok ()] — Goal identity and open phase, task existence, and the unfinished
      precondition were held under Goal -> backlog -> links locks, and either
      [task_id] had no goal link (so [goal_id] was written) or [task_id]'s sole
      existing link was already [goal_id] (idempotent retry without rewrite).

    Neither an unknown task nor an unknown goal is silently tolerated: both
    are returned as typed errors rather than mapped to a permissive default. *)

(** Goal-bound creation validates each Goal's identity and open phase under
    the same Goal -> backlog -> links boundary as assignment. A batch checks
    every referenced Goal before writing any Task. Goalless creation never
    reads the Goal store. Task-creation observers hear of each new Task after
    the Goal lock is released. *)
val add_task_with_result :
  ?contract:Masc_domain.task_contract -> ?goal_id:string -> ?created_by:string ->
  ?creation_request_id:Masc_domain.task_creation_request_id ->
  ?predecessor_task_id:string ->
  Workspace_utils.config -> title:string -> priority:int -> description:string ->
  (Workspace_task.add_task_success, Workspace_task.add_task_error) result

val batch_add_tasks_with_contracts_result :
  ?created_by:string -> Workspace_utils.config ->
  (string * int * string * Masc_domain.task_contract option * string option) list ->
  (Workspace_task.batch_add_tasks_success, Workspace_task.batch_add_tasks_error) result
