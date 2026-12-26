(** Workspace_types — Shared types for workspace modules.

    Type-SSOT for the [tool_workspace] / [workspace_status_rendering] /
    [workspace_assertions] / [workspace_goals] cluster.  Consumers
    typically [open Workspace_types] (4 sites: [tool_workspace],
    [workspace_goals], [workspace_status_rendering], [workspace_assertions])
    so every type below is part of the cross-module contract.

    All records are concrete because callers construct +
    destructure them field-by-field at the dispatch site. *)

(** Per-call workspace context.  Carries the resolved
    {!Workspace.config} and the agent identifier. *)
type context =
  { config : Workspace.config
  ; agent_name : string
  }

(** How the planned task differs from the caller's first assigned task.

    - [No_owned]: the caller has no assigned task.
    - [Secondary_assignment]: the planned task is another task assigned to
      the caller.
    - [Stale_focus]: the planned task is not assigned to the caller, who has
      other tasks. *)
type drift_reason =
  | No_owned
  | Secondary_assignment
  | Stale_focus

(** Resolved binding between [current_task] and the assignee /
    planning state.

    - [assigned_task_ids]: tasks where the calling agent is the
      active assignee (Claimed / InProgress / AwaitingVerification).
    - [primary_owned]: single canonical task id (when
      unambiguous).
    - [planning_current]: task id resolved from planning state
      (may differ from [primary_owned] during drift).
    - [current_is_assigned]: whether the [current_task] workspace
      field is in [assigned_task_ids].
    - [effective_current]: post-reconciliation task id used by
      status rendering.
    - [drift_reason]: how planning and ownership disagree, when
      they do.
    - [current_task_set]: whether the workspace [current_task] field
      is non-empty.
    - [claim_first_suppressed]: whether the "claim_first"
      suggestion was suppressed (e.g. agent already owns a task). *)
type current_binding =
  { assigned_task_ids : string list
  ; primary_owned : string option
  ; planning_current : string option
  ; current_is_assigned : bool
  ; effective_current : string option
  ; drift_reason : drift_reason option
  ; current_task_set : bool
  ; claim_first_suppressed : bool
  }

