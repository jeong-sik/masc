(** The keys of a Task row.

    The backlog stores a Task as a JSON object, and the execution payload
    sends that object with a few keys the projection adds. The server's view
    filter decides which keys each view keeps, and the TUI reads them back.
    Each of those names a key through this one list, so a key is spelled
    once, and a place that must decide about every key is told by the
    compiler when one is added.

    [all] is every key, once, in the order of the type. It is derived from
    the type, so a key added here is listed without a second edit. *)
type t =
  | Id
  | Title
  | Description
  | Status
  | Priority
  | Files
  | Created_at
  | Created_by
  | Predecessor_task_id
  | Released_rejection_verification_id
  | Contract
  | Execution_links
  | Handoff_context
  | Cycle_count
  | Flaw_rejections
  | Assignee
  | Claimed_at
  | Started_at
  | Submitted_at
  | Verification_id
  | Completed_at
  | Notes
  | Cancelled_by
  | Cancelled_at
  | Reason
  | Updated_at
  | Goal_id
  | Detail_level
  | Description_revision
  | Unanswered_rejection
[@@deriving enumerate]

val to_string : t -> string
val of_string : string -> t option
(** [None] for a name that is not a Task row key. *)
