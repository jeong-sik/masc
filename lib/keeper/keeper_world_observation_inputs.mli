(** Input query helpers for keeper world observation. *)

open Keeper_meta_contract

type current_task_observation =
  | No_current_task
  | Current_task of
      { task : Masc_domain.task
      ; other_held_ids : Keeper_id.Task_id.t list option
      }
  | Recovered_current_task of
      { task : Masc_domain.task
      ; recovery : Workspace.backlog_recovery
      }
  | Current_task_missing of
      { task_id : Keeper_id.Task_id.t
      ; recovery : Workspace.backlog_recovery option
      }
  | Current_task_unavailable of
      { task_id : Keeper_id.Task_id.t
      ; error : string
      }

(** How long ago a claimable Task was created, in whole days at the time of
    the backlog read; negative when the stored time is ahead of the reading
    clock. A stored [created_at] that is not a strict RFC 3339 timestamp is
    [Created_at_unreadable]; it is not replaced with zero. *)
type task_age =
  | Age_days of int
  | Created_at_unreadable

(** The in-progress Goals (Executing or Verifying) a claimable Task is linked
    to, as Goal ids in ascending order; [Active_goals []] when it is linked to
    none. [Goal_links_unread] means the Goal store or the primary link
    registry could not be read for this snapshot, which is not the same as no
    link. *)
type task_goal_links =
  | Active_goals of string list
  | Goal_links_unread

(** One claimable Task as typed values only: its id, the author's priority,
    its age, how many times a holder returned it to the pool ([cycle_count]),
    and the in-progress Goals it is linked to. The title, the description and
    the reason of the last return are free text and stay behind the task-tool
    boundary. *)
type claimable_task_identity =
  { task_id : Keeper_id.Task_id.t
  ; priority : int
  ; age : task_age
  ; returns : int
  ; goal_links : task_goal_links
  }

type assignment =
  | Held_claim
  | Working
  | Awaiting_review of string
  | Returned_for_correction of string
  | Return_unconfirmed
(** The strings are verification IDs. A return must still belong to this
    producer. Its delivery may be pending or already acknowledged. A
    conflicting return carries neither a reason nor a verification ID. *)

type assignments =
  | Assigned of (Keeper_id.Task_id.t * assignment) list
  | Conflicting_rows
(** All counts and review references come from this Keeper's unique
    assignments. A repeated ID invalidates the observation, even if the
    other row belongs to someone else or is terminal. *)

type backlog_revision =
  { version : int
  ; assignments : assignments
  }
(** This Keeper's assignments and the version of the same primary read. *)

type backlog_snapshot =
  { unclaimed_count : int
  ; claimable_tasks : claimable_task_identity list
  ; revision : backlog_revision option
  }

val in_progress_goal_ids
  :  config:Workspace.config
  -> (string list, Goal_store.unavailable) result
(** The ids of the Goals in progress (Executing or Verifying), from one Goal
    store read. An observation reads it once and uses the value twice: as its
    [active_goals] and for the Goal links of its claimable Task rows. *)

val read_backlog_snapshot
  :  config:Workspace.config
  -> meta:keeper_meta
  -> active_goals:(string list, Goal_store.unavailable) result
  -> backlog_snapshot
(** One source-preserving primary backlog read. [claimable_tasks] and its count,
    [unclaimed_count], the assignments and [revision] cannot describe different
    backlog revisions. Only typed task identities cross into prompt
    observation; task titles remain behind the task-tool boundary.

    [claimable_tasks] is in the order the rows are shown: Tasks linked to an
    in-progress Goal first, then priority, then newest, then id. That is not
    the order [Workspace.claim_next_r] picks in (priority, then oldest).
    [active_goals] is the caller's Goal read ({!in_progress_goal_ids}); the
    primary link registry is read here, only when a Task is claimable and a
    Goal is in progress. *)

type task_index = private
  { todo_count : int
  ; claim_candidates : (Masc_domain.task * Keeper_id.Task_id.t) list
  ; assignments_for : string -> assignments
  }

val tasks_with_identities_memoized
  :  Masc_domain.task list
  -> (task_index, string) result
(** Unambiguous candidates and assignments by exact owner, before checking
    the rejection outbox. Only the immutable Task list is shared. The
    snapshot resolves returns, times, Goal links and the version afresh. *)

val read_current_task
  :  config:Workspace.config
  -> meta:keeper_meta
  -> current_task_observation
(** Resolve [meta.current_task_id] without collapsing absence, recovery, and
    unreadability. When the primary snapshot confirms the Keeper holds the
    current task, [other_held_ids] is [Some ids] for its other uniquely
    identified claimed or in-progress tasks in stable ID order. [Some []]
    confirms a hold with no other IDs to show. [None] means the selected task
    is not actively held by this Keeper. An ambiguous current
    ID is unavailable. No other task text crosses this boundary.
    A primary task is authoritative; a recovery task is
    explicitly non-authoritative; a missing task id remains visible; and a
    typed read failure is counted and returned as [Current_task_unavailable]
    so an expected observation failure cannot crash the Keeper cycle.
    Cancellation and unexpected exceptions are re-raised. *)

val count_running_keeper_fibers : config:Workspace.config -> int
(** Count live keeper fibers for [config.base_path].

    This intentionally does not read the legacy [.masc/agents/] registry; that
    registry may be empty while keeper fibers are healthy and running. *)
val compute_idle_seconds : meta:keeper_meta -> int
