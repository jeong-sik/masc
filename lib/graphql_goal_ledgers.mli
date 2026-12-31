(** What the Goal and Task ledgers say about each Goal: criterion reviews, verification, linked Tasks and Keepers, activity, and proof timing. *)

type criterion_review_view =
  | Criterion_review_unavailable of string
  | Criterion_review_unchecked
  | Criterion_review_pending of string option
  | Criterion_review_dispatching
  | Criterion_review_execution_unknown of string
  | Criterion_review_judgment_pending
  | Criterion_review_deferred of string option
  | Criterion_review_superseded
  | Criterion_review_viable of string
  | Criterion_review_needs_revision of string

type awaiting_timing_view = {
  creation_to_proof_seconds : float option;
  proven_at : string option;
}

type confirmed_timing_view = {
  creation_to_proof_seconds : float option;
  proof_to_confirmation_seconds : float option;
}

type confirmation_timing_view =
  | Timing_awaiting_operator of awaiting_timing_view
  | Timing_confirmed of confirmed_timing_view

type proof_pending_view = {
  request_id : string;
  requested_at : string;
  criterion : Goal_store.criterion;
}

type proof_proven_view = {
  verdict : Goal_verification.verdict;
  timing : confirmation_timing_view option;
}

type proof_refuted_view = {
  verdict : Goal_verification.verdict;
  reason : string option;
}

type human_confirmed_view = {
  verdict : Goal_verification.verdict;
  operator_id : string;
  confirmed_at : string;
  timing : confirmation_timing_view option;
}

type verification_record_view = {
  goal : Goal_store.goal;
  record : Goal_verification.record;
}

type goal_linked_task_summary_view = {
  total : int;
  done_count : int;
  awaiting_verification : int;
  archived : int;
}

(** What the Tasks of a Goal say together. A finished Task moves from the
    backlog to the archive and keeps its link, so all of it is read from the two
    stores: no answer changes when a Task moves. *)
type linked_tasks_view = {
  summary : goal_linked_task_summary_view;
  last_transitions : string list;
  linked_keeper_names : string list;
      (** The Keepers that do or did a linked Task. *)
  responsible_keeper_names : string list;
      (** The Keepers that owe work on a linked Task now. *)
}

type goal_links_entry = {
  backlog_tasks : Masc_domain.task list;
  linked_tasks : (linked_tasks_view, string) result;
      (** [Error] when a linked Task could not be read. It says which one and
          why, and stands for this Goal alone. *)
  linked_approvals : Yojson.Safe.t list;
  pending_approval_count : int;
}

type goal_links_table = {
  (* Why the Keeper names could not be read. Every [linked_keeper_names] is
     empty then. *)
  keeper_names_unread : string option;
  entries : goal_links_entry Map.Make(String).t;
}

type goal_task_links_unavailable_view = {
  detail : string;
  goals : Goal_store.goal list;
}

type memoized_tasks = {
  mt_tasks : Masc_domain.task list;
  mt_by_id : Masc_domain.task Map.Make(String).t;
  mt_unanswered_by_task_id : Workspace.unanswered_rejection Map.Make(String).t;
}

val load_tasks_uncached : Workspace_utils.config -> (memoized_tasks, string) result

val project_criterion_review :
  (Goal_criterion_review.record list, Goal_criterion_review.error) result -> Goal_store.goal ->
  criterion_review_view

val project_verification :
  Workspace_utils.config -> Goal_store.goal -> (verification_record_view, string) result

val links_for_goal : goal_links_table -> string -> goal_links_entry

val project_goal_links :
  Workspace.config ->
  (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result Lazy.t ->
  (unit -> (memoized_tasks, string) result) -> (goal_links_table, string) result

val project_goal_activity :
  Workspace.config -> (goal_links_table, string) result Lazy.t ->
  (Goal_store.goal -> Graphql_goal_activity.goal_activity_view, 'a) result

val timing_for_proven :
  goal:Goal_store.goal -> Goal_verification.verdict -> confirmation_timing_view option

val timing_for_confirmed :
  goal:Goal_store.goal -> Goal_verification.verdict -> Goal_verification.confirmation ->
  confirmation_timing_view option
