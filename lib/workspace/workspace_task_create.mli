(** Workspace_task_create — add_task, batch_add_tasks.

    This module is [include]d by {!Workspace_task}; all bindings are part of
    the public Workspace interface.  Re-exports {!Workspace_utils} and
    {!Workspace_state}. *)

open! Workspace_utils

(** {1 Task creation} *)

type add_task_success =
  { task_id : string
  ; summary : string
  ; title : string
  ; priority : int
  ; description : string
  ; goal_id : string option
  }

type backlog_failure =
  | Backlog_lock_failed of Masc_domain.masc_error
  | Backlog_unreadable of string
  | Task_numbers_unavailable of string
      (** No safe range can be reserved from live, archived and historical ids. *)
  | Workspace_not_initialized

val backlog_failure_to_string : backlog_failure -> string

type add_task_error =
  | Goal_source_unavailable of Goal_store_unavailable.t
      (** The goal store this build cannot read, as its own value. *)
  | Goal_lock_failed of Masc_domain.masc_error
      (** The goal file lock could not be taken; no goal was read. *)
  | Unknown_goal of string
  | Ambiguous_goal of string
      (** Duplicate rows or a whitespace alias prevent identifying the Goal. *)
  | Goal_closed of string
      (** A completed or dropped Goal cannot receive new work. *)
  | Backlog_read_failed of backlog_failure
  | Goal_link_write_failed of string
  | Backlog_write_failed of string
  | Unexpected_error of string
  | Unknown_predecessor of string
      (** [predecessor_task_id] does not exist in the backlog *)
  | Invalid_predecessor of Masc_domain.masc_error
      (** The identity is invalid or does not select a single canonical row. *)
  | Predecessor_not_terminal of { predecessor_task_id : string; status : Masc_domain.Task_status_tag.t }
      (** A re-run link requires a terminal (Done/Cancelled)
          predecessor *)

type batch_add_tasks_success =
  { task_ids : string list
  ; summary : string
  ; count : int
  }

type batch_add_tasks_error =
  | Batch_goal_source_unavailable of Goal_store_unavailable.t
  | Batch_goal_lock_failed of Masc_domain.masc_error
  | Batch_unknown_goal of string
  | Batch_ambiguous_goal of string
  | Batch_goal_closed of string
  | Batch_backlog_read_failed of backlog_failure
  | Batch_goal_link_write_failed of string
  | Batch_backlog_write_failed of string
  | Batch_unexpected_error of string

val add_task_error_to_string : add_task_error -> string

val batch_add_tasks_error_to_string : batch_add_tasks_error -> string

type 'a unannounced
(** A creation's result, with the Tasks it committed that no observer has
    heard of yet. Only {!announce_created} opens it. *)

val announce_created : config -> 'a unannounced -> 'a
(** Calls {!Workspace_hooks.observe_task_created_fn} once for each Task the
    creation committed, in order, and returns the creation's result. A caller
    calls it after releasing every lock it created the Tasks under. An
    exception an observer raises is logged and the next Task is still
    announced; a cancellation propagates. *)

(** Creates one new task identity per successful call. Titles are opaque display
    content; equal titles are valid and receive distinct IDs. Semantic duplicate
    judgment belongs to an explicit LLM workflow before submission, not this
    storage boundary. [creation_request_id] records attribution atomically with
    the Task; it never deduplicates or makes replay safe. Its receipt survives
    Task archival/deletion and is not a statement about current Task status. *)
val add_task_with_result :
  ?contract:Masc_domain.task_contract ->
  ?goal_id:string ->
  ?created_by:string ->
  ?creation_request_id:Masc_domain.task_creation_request_id ->
  ?predecessor_task_id:string ->
  config ->
  title:string ->
  priority:int ->
  description:string ->
  (add_task_success, add_task_error) result

val add_task_unannounced_with_result :
  ?contract:Masc_domain.task_contract ->
  ?goal_id:string ->
  ?created_by:string ->
  ?creation_request_id:Masc_domain.task_creation_request_id ->
  ?predecessor_task_id:string ->
  config ->
  title:string ->
  priority:int ->
  description:string ->
  (add_task_success unannounced, add_task_error) result
(** {!add_task_with_result} for a caller that creates the Task under a lock of
    its own: the caller announces it with {!announce_created} after releasing
    that lock. *)

val add_task :
  ?contract:Masc_domain.task_contract ->
  ?goal_id:string ->
  ?created_by:string ->
  config -> title:string -> priority:int -> description:string -> string

val batch_add_tasks :
  ?created_by:string ->
  config -> (string * int * string * string option) list -> string

val batch_add_tasks_with_contracts_result :
  ?created_by:string ->
  config ->
  (string * int * string * Masc_domain.task_contract option * string option) list ->
  (batch_add_tasks_success, batch_add_tasks_error) result

val batch_add_tasks_unannounced_with_result :
  ?created_by:string ->
  config ->
  (string * int * string * Masc_domain.task_contract option * string option) list ->
  (batch_add_tasks_success unannounced, batch_add_tasks_error) result
(** {!batch_add_tasks_with_contracts_result} for a caller that creates the
    Tasks under a lock of its own: the caller announces them with
    {!announce_created} after releasing that lock. *)
